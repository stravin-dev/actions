#!/usr/bin/env bash
set -euo pipefail

# Stravin Upload Artifact action implementation (run-artifacts-cache.md Section 5 & 8.1).
# Collects files deterministically, creates tar.zst (with tar.gz fallback), computes
# archive SHA-256 + per-file manifest, and uploads via presigned/loopback multipart PUT.

NAME="${INPUT_NAME:-}"
RAW_PATHS="${INPUT_PATH:-}"
IF_NO_FILES="${INPUT_IF_NO_FILES_FOUND:-warn}"
RETENTION_DAYS="${INPUT_RETENTION_DAYS:-90}"
COMPRESSION_LEVEL="${INPUT_COMPRESSION_LEVEL:-3}"
INCLUDE_HIDDEN="${INPUT_INCLUDE_HIDDEN_FILES:-false}"
OVERWRITE="${INPUT_OVERWRITE:-false}"

BASE_URL="${STRAVIN_RUNTIME_URL:-${STRAVIN_ARTIFACTS_URL:-}}"
TOKEN="${STRAVIN_RUNTIME_TOKEN:-${STRAVIN_JOB_TOKEN:-}}"

if [[ -z "${NAME}" ]]; then
  echo "error: input 'name' is required" >&2
  exit 1
fi

if [[ ! "${NAME}" =~ ^[A-Za-z0-9._-]{1,128}$ ]]; then
  echo "error: artifact name '${NAME}' must match ^[A-Za-z0-9._-]{1,128}$" >&2
  exit 1
fi

if [[ -z "${RAW_PATHS}" ]]; then
  echo "error: input 'path' is required" >&2
  exit 1
fi

if [[ -z "${BASE_URL}" ]]; then
  echo "error: STRAVIN_RUNTIME_URL (or STRAVIN_ARTIFACTS_URL) must be set" >&2
  exit 1
fi
BASE_URL="${BASE_URL%/}"

if [[ -z "${TOKEN}" ]]; then
  echo "error: STRAVIN_RUNTIME_TOKEN (or STRAVIN_JOB_TOKEN) must be set" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stravin-upload-artifact.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

FILE_LIST="${WORK_DIR}/files.txt"
MANIFEST_JSON="${WORK_DIR}/manifest.json"

# Collect matching files deterministically using Python stdlib (supports globs, ! exclusions, dotfiles).
python3 - "${RAW_PATHS}" "${INCLUDE_HIDDEN}" "${FILE_LIST}" "${MANIFEST_JSON}" <<'PY'
import glob
import hashlib
import json
import os
import stat
import sys

raw_paths, include_hidden_str, file_list_out, manifest_out = sys.argv[1:5]
include_hidden = include_hidden_str.lower() == "true"

includes = []
excludes = []
for line in raw_paths.splitlines():
    entry = line.strip()
    if not entry:
        continue
    if entry.startswith("!"):
        excludes.append(entry[1:].strip())
    else:
        includes.append(entry)

def is_hidden(rel_path: str) -> bool:
    parts = rel_path.replace("\\", "/").split("/")
    return any(p.startswith(".") and p not in (".", "..") for p in parts)

def expand_pattern(pattern: str) -> set[str]:
    matched = set()
    for match in glob.glob(pattern, recursive=True):
        if os.path.isdir(match):
            for root, dirs, files in os.walk(match):
                if not include_hidden:
                    dirs[:] = [d for d in dirs if not d.startswith(".")]
                for fname in files:
                    fpath = os.path.join(root, fname)
                    rel = os.path.relpath(fpath, ".")
                    if not include_hidden and is_hidden(rel):
                        continue
                    matched.add(rel.replace("\\", "/"))
        elif os.path.isfile(match):
            rel = os.path.relpath(match, ".")
            if not include_hidden and is_hidden(rel):
                continue
            matched.add(rel.replace("\\", "/"))
    return matched

selected = set()
for pat in includes:
    selected |= expand_pattern(pat)

for pat in excludes:
    selected -= expand_pattern(pat)

sorted_files = sorted(selected)
manifest = []
uncompressed_bytes = 0

for rel in sorted_files:
    st = os.stat(rel)
    h = hashlib.sha256()
    with open(rel, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    uncompressed_bytes += st.st_size
    manifest.append({
        "path": rel,
        "sha256": h.hexdigest(),
        "size_bytes": st.st_size,
        "mode": f"{stat.S_IMODE(st.st_mode):04o}",
    })

with open(file_list_out, "w", encoding="utf-8") as fh:
    for rel in sorted_files:
        fh.write(rel + "\n")

with open(manifest_out, "w", encoding="utf-8") as fh:
    json.dump({"files": manifest, "uncompressed_bytes": uncompressed_bytes}, fh)
PY

FILE_COUNT="$(wc -l < "${FILE_LIST}" | tr -d ' ')"

if [[ "${FILE_COUNT}" -eq 0 ]]; then
  case "${IF_NO_FILES}" in
    error)
      echo "error: no files matched path patterns for artifact '${NAME}'" >&2
      exit 1
      ;;
    warn)
      echo "warn: no files matched path patterns for artifact '${NAME}'; skipping upload" >&2
      exit 0
      ;;
    ignore)
      exit 0
      ;;
    *)
      echo "error: invalid if-no-files-found value '${IF_NO_FILES}' (expected warn|error|ignore)" >&2
      exit 1
      ;;
  esac
fi

ARCHIVE_FILE="${WORK_DIR}/artifact.tar"
if command -v zstd >/dev/null 2>&1 && [[ "${COMPRESSION_LEVEL}" != "0" ]]; then
  ARCHIVE_FORMAT="tar.zst"
  ARCHIVE_FILE="${WORK_DIR}/artifact.tar.zst"
  tar -cf - -T "${FILE_LIST}" | zstd "-${COMPRESSION_LEVEL}" -q -o "${ARCHIVE_FILE}"
elif [[ "${COMPRESSION_LEVEL}" == "0" ]]; then
  ARCHIVE_FORMAT="tar"
  tar -cf "${ARCHIVE_FILE}" -T "${FILE_LIST}"
else
  ARCHIVE_FORMAT="tar.gz"
  ARCHIVE_FILE="${WORK_DIR}/artifact.tar.gz"
  tar -czf "${ARCHIVE_FILE}" -T "${FILE_LIST}"
fi

TOTAL_BYTES="$(wc -c < "${ARCHIVE_FILE}" | tr -d ' ')"
if command -v sha256sum >/dev/null 2>&1; then
  ARCHIVE_SHA256="$(sha256sum "${ARCHIVE_FILE}" | awk '{print $1}')"
else
  ARCHIVE_SHA256="$(shasum -a 256 "${ARCHIVE_FILE}" | awk '{print $1}')"
fi

UNCOMPRESSED_BYTES="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["uncompressed_bytes"])' "${MANIFEST_JSON}")"

CURL_COMMON=(curl -sS --fail-with-body)
AUTH_HEADERS=(-H "Authorization: Bearer ${TOKEN}" -H "Content-Type: application/json")
if [[ -n "${TRACEPARENT:-}" ]]; then
  AUTH_HEADERS+=(-H "traceparent: ${TRACEPARENT}")
fi

CREATE_PAYLOAD="$(python3 - "${NAME}" "${ARCHIVE_FORMAT}" "${RETENTION_DAYS}" "${TOTAL_BYTES}" "${OVERWRITE}" <<'PY'
import json, sys
name, fmt, retention, total_bytes, overwrite = sys.argv[1:6]
print(json.dumps({
    "name": name,
    "archive_format": fmt,
    "retention_days": int(retention),
    "estimated_bytes": int(total_bytes),
    "initial_part_count": 1,
    "overwrite": overwrite.lower() == "true",
}))
PY
)"

CREATE_RESP="${WORK_DIR}/create.json"
"${CURL_COMMON[@]}" -X POST "${BASE_URL}/v1/artifacts" \
  "${AUTH_HEADERS[@]}" \
  -d "${CREATE_PAYLOAD}" \
  -o "${CREATE_RESP}"

ARTIFACT_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["artifact_id"])' "${CREATE_RESP}")"
UPLOAD_ID="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("upload_id",""))' "${CREATE_RESP}")"
PART_SIZE="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("part_size_bytes", 33554432))' "${CREATE_RESP}")"

# Upload parts to presigned/loopback URLs (never forwarding STRAVIN_RUNTIME_TOKEN to blob URLs).
ETAGS_JSON="${WORK_DIR}/etags.json"
python3 - "${ARCHIVE_FILE}" "${CREATE_RESP}" "${BASE_URL}" "${TOKEN}" "${ARTIFACT_ID}" "${UPLOAD_ID}" "${PART_SIZE}" "${ETAGS_JSON}" <<'PY'
import json
import math
import os
import subprocess
import sys

archive_file, create_resp_path, base_url, token, artifact_id, upload_id, part_size_str, etags_out = sys.argv[1:9]
part_size = max(1, int(part_size_str))
create_resp = json.load(open(create_resp_path))
parts = {p["part_number"]: p["upload_url"] for p in create_resp.get("parts", [])}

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
        f"{base_url}/v1/artifacts/{artifact_id}/parts",
        "-H", f"Authorization: Bearer {token}",
        "-H", "Content-Type: application/json",
        "-d", payload,
    ])
    resp = json.loads(out)
    for p in resp.get("parts", []):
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

FINALIZE_PAYLOAD="$(python3 - "${UPLOAD_ID}" "${ARCHIVE_SHA256}" "${TOTAL_BYTES}" "${UNCOMPRESSED_BYTES}" "${FILE_COUNT}" "${ETAGS_JSON}" "${MANIFEST_JSON}" <<'PY'
import json, sys
upload_id, sha, total, uncompressed, count, etags_path, manifest_path = sys.argv[1:8]
print(json.dumps({
    "upload_id": upload_id,
    "archive_sha256": sha,
    "total_bytes": int(total),
    "uncompressed_bytes": int(uncompressed),
    "file_count": int(count),
    "etags": json.load(open(etags_path)),
    "sha256_manifest": json.load(open(manifest_path))["files"],
}))
PY
)"

FINALIZE_RESP="${WORK_DIR}/finalize.json"
"${CURL_COMMON[@]}" -X POST "${BASE_URL}/v1/artifacts/${ARTIFACT_ID}/finalize" \
  "${AUTH_HEADERS[@]}" \
  -d "${FINALIZE_PAYLOAD}" \
  -o "${FINALIZE_RESP}"

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'artifact-id=%s\n' "${ARTIFACT_ID}" >> "${STRAVIN_OUTPUT}"
  printf 'artifact-digest=sha256:%s\n' "${ARCHIVE_SHA256}" >> "${STRAVIN_OUTPUT}"
  printf 'artifact-bytes=%s\n' "${TOTAL_BYTES}" >> "${STRAVIN_OUTPUT}"
fi

echo "Uploaded artifact '${NAME}' (${ARTIFACT_ID}, ${FILE_COUNT} files, ${TOTAL_BYTES} bytes, ${ARCHIVE_FORMAT})"
