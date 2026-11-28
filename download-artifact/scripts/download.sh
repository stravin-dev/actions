#!/usr/bin/env bash
set -euo pipefail

# Stravin Download Artifact action implementation (run-artifacts-cache.md Section 5, 7 & 8.2).
# Lists artifacts for the current run, fetches presigned download URLs, verifies SHA-256
# digests, and safely extracts archives with path-traversal, symlink, and device checks.

NAME="${INPUT_NAME:-}"
PATTERN="${INPUT_PATTERN:-}"
DEST_PATH="${INPUT_PATH:-.}"
MERGE_MULTIPLE="${INPUT_MERGE_MULTIPLE:-false}"
VERIFY_DIGEST="${INPUT_VERIFY_DIGEST:-true}"

BASE_URL="${STRAVIN_RUNTIME_URL:-${STRAVIN_ARTIFACTS_URL:-}}"
TOKEN="${STRAVIN_RUNTIME_TOKEN:-${STRAVIN_JOB_TOKEN:-}}"
RUN_ID="${STRAVIN_RUN_ID:-}"

if [[ -z "${BASE_URL}" ]]; then
  echo "error: STRAVIN_RUNTIME_URL (or STRAVIN_ARTIFACTS_URL) must be set" >&2
  exit 1
fi
BASE_URL="${BASE_URL%/}"

if [[ -z "${TOKEN}" ]]; then
  echo "error: STRAVIN_RUNTIME_TOKEN (or STRAVIN_JOB_TOKEN) must be set" >&2
  exit 1
fi

if [[ -z "${RUN_ID}" ]]; then
  echo "error: STRAVIN_RUN_ID must be set" >&2
  exit 1
fi

mkdir -p "${DEST_PATH}"
ABS_DEST="$(cd "${DEST_PATH}" && pwd)"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stravin-download-artifact.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

LIST_URL="${BASE_URL}/v1/runs/${RUN_ID}/artifacts"
AUTH_HEADERS=(-H "Authorization: Bearer ${TOKEN}" -H "Accept: application/json")
if [[ -n "${TRACEPARENT:-}" ]]; then
  AUTH_HEADERS+=(-H "traceparent: ${TRACEPARENT}")
fi

LIST_JSON="${WORK_DIR}/list.json"
curl -sS --fail-with-body "${AUTH_HEADERS[@]}" "${LIST_URL}" -o "${LIST_JSON}"

COUNT="$(python3 - "${LIST_JSON}" "${NAME}" "${PATTERN}" "${BASE_URL}" "${TOKEN}" "${ABS_DEST}" "${MERGE_MULTIPLE}" "${VERIFY_DIGEST}" "${WORK_DIR}" "${TRACEPARENT:-}" <<'PY'
import fnmatch
import hashlib
import io
import json
import os
import subprocess
import sys
import tarfile

(
    list_path,
    exact_name,
    pattern,
    base_url,
    token,
    abs_dest,
    merge_multiple_str,
    verify_digest_str,
    work_dir,
    traceparent,
) = sys.argv[1:11]

merge_multiple = merge_multiple_str.lower() == "true"
verify_digest = verify_digest_str.lower() == "true"

artifacts = json.load(open(list_path)).get("artifacts", [])
matched = []
for art in artifacts:
    aname = art.get("name", "")
    if exact_name:
        if aname == exact_name:
            matched.append(art)
    elif pattern:
        if fnmatch.fnmatch(aname, pattern):
            matched.append(art)
    else:
        matched.append(art)

if exact_name and not matched:
    sys.stderr.write(f"error: artifact '{exact_name}' not found in run\n")
    sys.exit(1)

def sha256_file(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as fh:
        for chunk in iter(lambda: fh.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()

def safe_extract_tar(tar_path: str, target_root: str) -> None:
    os.makedirs(target_root, exist_ok=True)
    real_root = os.path.realpath(target_root)
    with tarfile.open(tar_path, "r:*") as tf:
        members = tf.getmembers()
        for m in members:
            if "\x00" in m.name:
                raise RuntimeError(f"unsafe archive entry containing NUL byte: {m.name!r}")
            if m.name.startswith("/") or m.name.startswith("\\"):
                raise RuntimeError(f"unsafe absolute archive entry: {m.name}")
            if len(m.name) >= 2 and m.name[1] == ":":
                raise RuntimeError(f"unsafe drive-prefixed archive entry: {m.name}")
            norm = os.path.normpath(m.name)
            if norm == ".." or norm.startswith("../") or "/../" in f"/{norm}/":
                raise RuntimeError(f"unsafe path traversal in archive entry: {m.name}")
            if m.ischr() or m.isblk() or m.isfifo():
                raise RuntimeError(f"unsafe special file entry in archive: {m.name}")
            dest = os.path.realpath(os.path.join(real_root, norm))
            if dest != real_root and not dest.startswith(real_root + os.sep):
                raise RuntimeError(f"archive entry escapes extraction root: {m.name}")
            if m.issym() or m.islnk():
                link_base = os.path.dirname(dest) if m.issym() else real_root
                link_target = os.path.realpath(os.path.join(link_base, m.linkname))
                if link_target != real_root and not link_target.startswith(real_root + os.sep):
                    raise RuntimeError(f"unsafe link target escapes extraction root: {m.name} -> {m.linkname}")
        for m in members:
            tf.extract(m, path=real_root)

multiple = len(matched) > 1 and not exact_name

for idx, art in enumerate(matched):
    artifact_id = art["artifact_id"]
    aname = art["name"]
    dl_meta_path = os.path.join(work_dir, f"dl_{idx}.json")
    cmd = [
        "curl", "-sS", "--fail-with-body",
        "-H", f"Authorization: Bearer {token}",
        "-H", "Accept: application/json",
    ]
    if traceparent:
        cmd += ["-H", f"traceparent: {traceparent}"]
    cmd += [f"{base_url}/v1/artifacts/{artifact_id}/download", "-o", dl_meta_path]
    subprocess.check_call(cmd)

    meta = json.load(open(dl_meta_path))
    download_url = meta["download_url"]
    archive_format = meta.get("archive_format", art.get("archive_format", "tar.zst"))
    expected_sha = meta.get("archive_sha256", art.get("archive_sha256", ""))
    manifest = meta.get("sha256_manifest", [])

    archive_path = os.path.join(work_dir, f"art_{idx}.{archive_format}")
    subprocess.check_call([
        "curl", "-sS", "--fail-with-body",
        download_url,
        "-o", archive_path,
    ])

    if verify_digest and expected_sha:
        actual_sha = sha256_file(archive_path)
        if actual_sha != expected_sha:
            raise RuntimeError(
                f"archive digest mismatch for '{aname}': expected {expected_sha}, got {actual_sha}"
            )

    tar_path = archive_path
    if archive_format == "tar.zst":
        tar_path = os.path.join(work_dir, f"art_{idx}.tar")
        subprocess.check_call(["zstd", "-d", "-q", "-f", archive_path, "-o", tar_path])

    extract_dir = abs_dest if (not multiple or merge_multiple) else os.path.join(abs_dest, aname)
    safe_extract_tar(tar_path, extract_dir)

    if verify_digest and manifest:
        for entry in manifest:
            rel = entry["path"]
            exp = entry["sha256"]
            fpath = os.path.join(extract_dir, rel)
            if not os.path.isfile(fpath):
                raise RuntimeError(f"manifest file missing after extraction: {rel}")
            act = sha256_file(fpath)
            if act != exp:
                raise RuntimeError(f"file digest mismatch for '{rel}': expected {exp}, got {act}")

print(len(matched))
PY
)"

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'download-path=%s\n' "${ABS_DEST}" >> "${STRAVIN_OUTPUT}"
  printf 'artifact-count=%s\n' "${COUNT}" >> "${STRAVIN_OUTPUT}"
fi

echo "Downloaded and verified ${COUNT} artifact(s) into ${ABS_DEST}"
