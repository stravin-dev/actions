#!/usr/bin/env bash
set -euo pipefail

# Stravin Cache restore (main phase) per run-artifacts-cache.md Section 6 & 8.3.
# Computes deterministic version hash, calls POST /v1/cache/lookup, verifies SHA-256,
# safe-extracts tar.zst (or tar.gz), writes STRAVIN_OUTPUT and STRAVIN_STATE.

RAW_PATHS="${INPUT_PATH:-}"
PRIMARY_KEY="${INPUT_KEY:-}"
RESTORE_KEYS="${INPUT_RESTORE_KEYS:-}"
LOOKUP_ONLY="${INPUT_LOOKUP_ONLY:-false}"
FAIL_ON_MISS="${INPUT_FAIL_ON_CACHE_MISS:-false}"
COMPRESSION_LEVEL="${INPUT_COMPRESSION_LEVEL:-3}"

CACHE_URL="${STRAVIN_CACHE_URL:-}"
TOKEN="${STRAVIN_RUNTIME_TOKEN:-${STRAVIN_JOB_TOKEN:-}}"

if [[ -z "${PRIMARY_KEY}" ]]; then
  echo "error: input 'key' is required" >&2
  exit 1
fi

if [[ "${#PRIMARY_KEY}" -gt 512 ]] || [[ "${PRIMARY_KEY}" == *","* ]]; then
  echo "error: cache key must be <= 512 bytes and must not contain commas" >&2
  exit 1
fi

if [[ -z "${RAW_PATHS}" ]]; then
  echo "error: input 'path' is required" >&2
  exit 1
fi

if [[ -z "${CACHE_URL}" ]]; then
  echo "error: STRAVIN_CACHE_URL must be set" >&2
  exit 1
fi
CACHE_URL="${CACHE_URL%/}"

if [[ -z "${TOKEN}" ]]; then
  echo "error: STRAVIN_RUNTIME_TOKEN (or STRAVIN_JOB_TOKEN) must be set" >&2
  exit 1
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stravin-cache-restore.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

COMPRESSION="zstd"
if ! command -v zstd >/dev/null 2>&1; then
  COMPRESSION="gzip"
fi

OS_NAME="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH_NAME="$(uname -m)"

META_JSON="${WORK_DIR}/meta.json"
python3 - "${RAW_PATHS}" "${PRIMARY_KEY}" "${RESTORE_KEYS}" "${COMPRESSION}" "${OS_NAME}" "${ARCH_NAME}" "${META_JSON}" <<'PY'
import hashlib
import json
import sys

raw_paths, primary_key, raw_restore_keys, compression, os_name, arch_name, out_path = sys.argv[1:8]
paths = sorted({line.strip() for line in raw_paths.splitlines() if line.strip()})
restore_keys = [line.strip() for line in raw_restore_keys.splitlines() if line.strip()]

# Deterministic version digest: SHA-256(sorted_paths[] || 0x00 || compression || 0x00 || os || 0x00 || arch)
h = hashlib.sha256()
for idx, p in enumerate(paths):
    if idx > 0:
        h.update(b"\n")
    h.update(p.encode("utf-8"))
h.update(b"\x00")
h.update(compression.encode("utf-8"))
h.update(b"\x00")
h.update(os_name.encode("utf-8"))
h.update(b"\x00")
h.update(arch_name.encode("utf-8"))
version = h.hexdigest()

with open(out_path, "w", encoding="utf-8") as fh:
    json.dump({
        "paths": paths,
        "version": version,
        "lookup_payload": {
            "primary_key": primary_key,
            "restore_keys": restore_keys,
            "version": version,
        },
    }, fh)
PY

VERSION="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["version"])' "${META_JSON}")"
PATHS_JSON="$(python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["paths"]))' "${META_JSON}")"
LOOKUP_PAYLOAD="$(python3 -c 'import json,sys; print(json.dumps(json.load(open(sys.argv[1]))["lookup_payload"]))' "${META_JSON}")"

AUTH_HEADERS=(-H "Authorization: Bearer ${TOKEN}" -H "Content-Type: application/json")
if [[ -n "${TRACEPARENT:-}" ]]; then
  AUTH_HEADERS+=(-H "traceparent: ${TRACEPARENT}")
fi

LOOKUP_RESP="${WORK_DIR}/lookup.json"
curl -sS --fail-with-body -X POST "${CACHE_URL}/v1/cache/lookup" \
  "${AUTH_HEADERS[@]}" \
  -d "${LOOKUP_PAYLOAD}" \
  -o "${LOOKUP_RESP}"

HIT_TIER="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("cache_hit","miss"))' "${LOOKUP_RESP}")"
MATCHED_KEY="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("matched_key",""))' "${LOOKUP_RESP}")"
DOWNLOAD_URL="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("download_url",""))' "${LOOKUP_RESP}")"
ARCHIVE_FORMAT="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("archive_format","tar.zst"))' "${LOOKUP_RESP}")"
EXPECTED_SHA="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("archive_sha256",""))' "${LOOKUP_RESP}")"

CACHE_HIT_BOOL="false"
if [[ "${HIT_TIER}" == "exact" ]]; then
  CACHE_HIT_BOOL="true"
fi

if [[ "${HIT_TIER}" == "exact" || "${HIT_TIER}" == "restore" ]] && [[ "${LOOKUP_ONLY}" != "true" ]]; then
  if [[ -z "${DOWNLOAD_URL}" ]]; then
    echo "error: cache lookup returned hit '${HIT_TIER}' without download_url" >&2
    exit 1
  fi
  ARCHIVE_PATH="${WORK_DIR}/cache.${ARCHIVE_FORMAT}"
  curl -sS --fail-with-body "${DOWNLOAD_URL}" -o "${ARCHIVE_PATH}"

  python3 - "${ARCHIVE_PATH}" "${ARCHIVE_FORMAT}" "${EXPECTED_SHA}" "${WORK_DIR}" <<'PY'
import hashlib
import os
import subprocess
import sys
import tarfile

archive_path, fmt, expected_sha, work_dir = sys.argv[1:5]

if expected_sha:
    h = hashlib.sha256()
    with open(archive_path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    actual = h.hexdigest()
    if actual != expected_sha:
        raise RuntimeError(f"cache archive digest mismatch: expected {expected_sha}, got {actual}")

tar_path = archive_path
if fmt == "tar.zst":
    tar_path = os.path.join(work_dir, "cache.tar")
    subprocess.check_call(["zstd", "-d", "-q", "-f", archive_path, "-o", tar_path])

real_root = os.path.realpath(".")
with tarfile.open(tar_path, "r:*") as tf:
    members = tf.getmembers()
    for m in members:
        if "\x00" in m.name or m.name.startswith("/") or m.name.startswith("\\"):
            raise RuntimeError(f"unsafe cache archive entry: {m.name!r}")
        norm = os.path.normpath(m.name)
        if norm == ".." or norm.startswith("../") or "/../" in f"/{norm}/":
            raise RuntimeError(f"unsafe path traversal in cache archive: {m.name}")
        if m.ischr() or m.isblk() or m.isfifo():
            raise RuntimeError(f"unsafe special file in cache archive: {m.name}")
        dest = os.path.realpath(os.path.join(real_root, norm))
        if dest != real_root and not dest.startswith(real_root + os.sep):
            raise RuntimeError(f"cache archive entry escapes workspace: {m.name}")
        if m.issym() or m.islnk():
            link_base = os.path.dirname(dest) if m.issym() else real_root
            link_target = os.path.realpath(os.path.join(link_base, m.linkname))
            if link_target != real_root and not link_target.startswith(real_root + os.sep):
                raise RuntimeError(f"unsafe link in cache archive: {m.name} -> {m.linkname}")
    for m in members:
        tf.extract(m, path=real_root)
PY
  echo "Cache restored (${HIT_TIER}): ${MATCHED_KEY}"
elif [[ "${HIT_TIER}" == "miss" ]]; then
  echo "Cache miss for key '${PRIMARY_KEY}'"
  if [[ "${FAIL_ON_MISS}" == "true" ]]; then
    echo "error: fail-on-cache-miss is true and no cache entry matched" >&2
    exit 1
  fi
fi

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'cache-hit=%s\n' "${CACHE_HIT_BOOL}" >> "${STRAVIN_OUTPUT}"
  printf 'cache-matched-key=%s\n' "${MATCHED_KEY}" >> "${STRAVIN_OUTPUT}"
fi

if [[ -n "${STRAVIN_STATE:-}" ]]; then
  printf 'CACHE_PRIMARY_KEY=%s\n' "${PRIMARY_KEY}" >> "${STRAVIN_STATE}"
  printf 'CACHE_VERSION=%s\n' "${VERSION}" >> "${STRAVIN_STATE}"
  printf 'CACHE_MATCHED_KEY=%s\n' "${MATCHED_KEY}" >> "${STRAVIN_STATE}"
  printf 'CACHE_HIT_TIER=%s\n' "${HIT_TIER}" >> "${STRAVIN_STATE}"
  printf 'CACHE_PATHS_JSON=%s\n' "${PATHS_JSON}" >> "${STRAVIN_STATE}"
  printf 'CACHE_LOOKUP_ONLY=%s\n' "${LOOKUP_ONLY}" >> "${STRAVIN_STATE}"
  printf 'CACHE_COMPRESSION_LEVEL=%s\n' "${COMPRESSION_LEVEL}" >> "${STRAVIN_STATE}"
fi
