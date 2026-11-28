#!/usr/bin/env bash
set -euo pipefail

# Stravin Cache save (post phase) per run-artifacts-cache.md Section 6 & 8.3.
# Reads STRAVIN_STATE, skips on exact hit or lookup-only, reserves key (409 is a
# benign no-op), uploads tar.zst/tar.gz parts, and commits the cache entry.

if [[ -n "${STRAVIN_STATE:-}" && -f "${STRAVIN_STATE}" ]]; then
  while IFS='=' read -r k v; do
    [[ -z "${k}" ]] && continue
    export "STATE_${k}=${v}"
  done < "${STRAVIN_STATE}"
fi

PRIMARY_KEY="${STATE_CACHE_PRIMARY_KEY:-${INPUT_KEY:-}}"
VERSION="${STATE_CACHE_VERSION:-}"
HIT_TIER="${STATE_CACHE_HIT_TIER:-miss}"
PATHS_JSON="${STATE_CACHE_PATHS_JSON:-}"
LOOKUP_ONLY="${STATE_CACHE_LOOKUP_ONLY:-false}"
COMPRESSION_LEVEL="${STATE_CACHE_COMPRESSION_LEVEL:-${INPUT_COMPRESSION_LEVEL:-3}}"

CACHE_URL="${STRAVIN_CACHE_URL:-}"
TOKEN="${STRAVIN_RUNTIME_TOKEN:-${STRAVIN_JOB_TOKEN:-}}"

if [[ "${HIT_TIER}" == "exact" ]]; then
  echo "Cache hit was exact for '${PRIMARY_KEY}'; skipping save"
  exit 0
fi

if [[ "${LOOKUP_ONLY}" == "true" ]]; then
  echo "Cache lookup-only enabled; skipping save"
  exit 0
fi

if [[ -z "${PRIMARY_KEY}" || -z "${VERSION}" || -z "${PATHS_JSON}" ]]; then
  echo "error: missing cache state (CACHE_PRIMARY_KEY, CACHE_VERSION, CACHE_PATHS_JSON)" >&2
  exit 1
fi

if [[ -z "${CACHE_URL}" || -z "${TOKEN}" ]]; then
  echo "error: STRAVIN_CACHE_URL and STRAVIN_RUNTIME_TOKEN must be set" >&2
  exit 1
fi
CACHE_URL="${CACHE_URL%/}"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stravin-cache-save.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

FILE_LIST="${WORK_DIR}/files.txt"
python3 - "${PATHS_JSON}" "${FILE_LIST}" <<'PY'
import glob
import json
import os
import sys

paths = json.loads(sys.argv[1])
out_path = sys.argv[2]
selected = set()

for pat in paths:
    expanded = os.path.expanduser(pat)
    for match in glob.glob(expanded, recursive=True):
        if os.path.isdir(match):
            for root, _, files in os.walk(match):
                for fname in files:
                    selected.add(os.path.relpath(os.path.join(root, fname), ".").replace("\\", "/"))
        elif os.path.isfile(match):
            selected.add(os.path.relpath(match, ".").replace("\\", "/"))

with open(out_path, "w", encoding="utf-8") as fh:
    for rel in sorted(selected):
        fh.write(rel + "\n")
PY

if [[ ! -s "${FILE_LIST}" ]]; then
  echo "warn: no cache files matched for key '${PRIMARY_KEY}'; skipping save" >&2
  exit 0
fi

if command -v zstd >/dev/null 2>&1; then
  ARCHIVE_FORMAT="tar.zst"
  ARCHIVE_FILE="${WORK_DIR}/cache.tar.zst"
  tar -cf - -T "${FILE_LIST}" | zstd "-${COMPRESSION_LEVEL}" -q -o "${ARCHIVE_FILE}"
else
  ARCHIVE_FORMAT="tar.gz"
  ARCHIVE_FILE="${WORK_DIR}/cache.tar.gz"
  tar -czf "${ARCHIVE_FILE}" -T "${FILE_LIST}"
fi

TOTAL_BYTES="$(wc -c < "${ARCHIVE_FILE}" | tr -d ' ')"
if command -v sha256sum >/dev/null 2>&1; then
  ARCHIVE_SHA256="$(sha256sum "${ARCHIVE_FILE}" | awk '{print $1}')"
else
  ARCHIVE_SHA256="$(shasum -a 256 "${ARCHIVE_FILE}" | awk '{print $1}')"
fi

AUTH_HEADERS=(-H "Authorization: Bearer ${TOKEN}" -H "Content-Type: application/json")
if [[ -n "${TRACEPARENT:-}" ]]; then
  AUTH_HEADERS+=(-H "traceparent: ${TRACEPARENT}")
fi

RESERVE_PAYLOAD="$(python3 - "${PRIMARY_KEY}" "${VERSION}" "${ARCHIVE_FORMAT}" "${TOTAL_BYTES}" <<'PY'
import json, sys
key, version, fmt, total = sys.argv[1:5]
print(json.dumps({
    "primary_key": key,
    "version": version,
    "archive_format": fmt,
    "estimated_bytes": int(total),
    "initial_part_count": 1,
}))
PY
)"

RESERVE_RESP="${WORK_DIR}/reserve.json"
HTTP_CODE="$(curl -sS -w '%{http_code}' -X POST "${CACHE_URL}/v1/cache/reserve" \
  "${AUTH_HEADERS[@]}" \
  -d "${RESERVE_PAYLOAD}" \
  -o "${RESERVE_RESP}")"

if [[ "${HTTP_CODE}" == "409" ]]; then
  echo "Notice: cache key '${PRIMARY_KEY}' already exists or is in-flight; skipping save"
  exit 0
fi

if [[ "${HTTP_CODE}" -lt 200 || "${HTTP_CODE}" -ge 300 ]]; then
  echo "error: cache reserve failed with HTTP ${HTTP_CODE}: $(cat "${RESERVE_RESP}")" >&2
  exit 1
fi

CACHE_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["cache_id"])' "${RESERVE_RESP}")"
UPLOAD_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("upload_id",""))' "${RESERVE_RESP}")"
PART_SIZE="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("part_size_bytes", 33554432))' "${RESERVE_RESP}")"

ETAGS_JSON="${WORK_DIR}/etags.json"
python3 - "${ARCHIVE_FILE}" "${RESERVE_RESP}" "${CACHE_URL}" "${TOKEN}" "${CACHE_ID}" "${UPLOAD_ID}" "${PART_SIZE}" "${ETAGS_JSON}" <<'PY'
import json
import math
import os
import subprocess
import sys

archive_file, resp_path, base_url, token, cache_id, upload_id, part_size_str, etags_out = sys.argv[1:9]
part_size = max(1, int(part_size_str))
resp = json.load(open(resp_path))
parts = {p["part_number"]: p["upload_url"] for p in resp.get("parts", [])}

total_size = os.path.getsize(archive_file)
num_parts = max(1, math.ceil(total_size / part_size))

def mint_more_parts(start_num: int, count: int) -> None:
    payload = json.dumps({
        "upload_id": upload_id,
        "start_part_number": start_num,
        "count": count,
    })
    out = subprocess.check_output([
        "curl", "-sS", "--fail-with-body", "-X", "POST",
        f"{base_url}/v1/cache/{cache_id}/parts",
        "-H", f"Authorization: Bearer {token}",
        "-H", "Content-Type: application/json",
        "-d", payload,
    ])
    for p in json.loads(out).get("parts", []):
        parts[p["part_number"]] = p["upload_url"]

etags = []
with open(archive_file, "rb") as fh:
    for part_num in range(1, num_parts + 1):
        if part_num not in parts:
            mint_more_parts(part_num, num_parts - part_num + 1)
        url = parts[part_num]
        chunk = fh.read(part_size)
        chunk_file = f"{archive_file}.part{part_num}"
        hdr_file = f"{archive_file}.hdr{part_num}"
        with open(chunk_file, "wb") as cfh:
            cfh.write(chunk)
        subprocess.check_call([
            "curl", "-sS", "--fail-with-body", "-X", "PUT",
            "-H", "Content-Type: application/octet-stream",
            "--data-binary", f"@{chunk_file}",
            "-D", hdr_file,
            "-o", "/dev/null",
            url,
        ])
        etag = f"\"part-{part_num}\""
        with open(hdr_file, "r", encoding="utf-8", errors="ignore") as hfh:
            for line in hfh:
                if line.lower().startswith("etag:"):
                    etag = line.split(":", 1)[1].strip()
                    break
        etags.append({"part_number": part_num, "etag": etag})
        os.remove(chunk_file)
        os.remove(hdr_file)

with open(etags_out, "w", encoding="utf-8") as fh:
    json.dump(etags, fh)
PY

COMMIT_PAYLOAD="$(python3 - "${UPLOAD_ID}" "${ARCHIVE_SHA256}" "${TOTAL_BYTES}" "${ETAGS_JSON}" <<'PY'
import json, sys
upload_id, sha, total, etags_path = sys.argv[1:5]
print(json.dumps({
    "upload_id": upload_id,
    "archive_sha256": sha,
    "total_bytes": int(total),
    "etags": json.load(open(etags_path)),
}))
PY
)"

curl -sS --fail-with-body -X POST "${CACHE_URL}/v1/cache/${CACHE_ID}/commit" \
  "${AUTH_HEADERS[@]}" \
  -d "${COMMIT_PAYLOAD}" \
  -o /dev/null

echo "Saved cache '${PRIMARY_KEY}' (${CACHE_ID}, ${TOTAL_BYTES} bytes, ${ARCHIVE_FORMAT})"
