#!/usr/bin/env bash
set -euo pipefail

# Validation and local loopback contract test suite for stravin-dev/actions.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${REPO_ROOT}"

echo "==> 1. Validating YAML syntax and action.yml contracts"
ACTION_DIRS=(
  checkout
  upload-artifact
  download-artifact
  cache
  setup-go
  setup-node
  setup-python
)

parse_yaml_file() {
  local file="$1"
  if python3 -c "import yaml" >/dev/null 2>&1; then
    python3 -c 'import sys, yaml; data = yaml.safe_load(open(sys.argv[1], encoding="utf-8")); assert isinstance(data, dict), "root must be mapping"' "${file}"
  elif command -v ruby >/dev/null 2>&1; then
    ruby -ryaml -e 'data = YAML.safe_load(File.read(ARGV[0])); raise "root must be mapping" unless data.is_a?(Hash)' "${file}"
  else
    echo "error: neither python3 PyYAML nor ruby is available to parse YAML" >&2
    exit 1
  fi
}

validate_action_schema() {
  local file="$1"
  if python3 -c "import yaml" >/dev/null 2>&1; then
    python3 - "${file}" <<'PY'
import sys, yaml
path = sys.argv[1]
doc = yaml.safe_load(open(path, encoding="utf-8"))
for key in ("name", "description", "runs"):
    assert key in doc and doc[key], f"{path}: missing required key '{key}'"
using = doc["runs"].get("using")
assert using in ("composite", "oci", "wasm"), f"{path}: invalid runs.using '{using}' (must be composite|oci|wasm)"
if using == "composite":
    steps = doc["runs"].get("steps")
    assert isinstance(steps, list) and len(steps) > 0, f"{path}: composite action must have non-empty runs.steps"
PY
  else
    ruby -ryaml -e '
      path = ARGV[0]
      doc = YAML.safe_load(File.read(path))
      %w[name description runs].each { |k| raise "#{path}: missing #{k}" unless doc[k] }
      using = doc["runs"]["using"]
      raise "#{path}: invalid runs.using #{using}" unless %w[composite oci wasm].include?(using)
      if using == "composite"
        steps = doc["runs"]["steps"]
        raise "#{path}: empty steps" unless steps.is_a?(Array) && !steps.empty?
      end
    ' "${file}"
  fi
}

for dir in "${ACTION_DIRS[@]}"; do
  if [[ ! -f "${dir}/action.yml" ]]; then
    echo "error: missing ${dir}/action.yml" >&2
    exit 1
  fi
  if [[ ! -f "${dir}/README.md" ]]; then
    echo "error: missing ${dir}/README.md" >&2
    exit 1
  fi
  validate_action_schema "${dir}/action.yml"
  echo "  OK ${dir}/action.yml"
done

for yml in templates/*.yml .stravin/workflows/*.yml; do
  [[ -f "${yml}" ]] || continue
  parse_yaml_file "${yml}"
  echo "  OK ${yml}"
done

if [[ ! -f "templates/README.md" ]]; then
  echo "error: missing templates/README.md" >&2
  exit 1
fi

for tmpl in go-ci node-ci python-ci oci-build release; do
  [[ -f "templates/${tmpl}.yml" ]] || { echo "error: missing templates/${tmpl}.yml" >&2; exit 1; }
  [[ -f "templates/${tmpl}.cue" ]] || { echo "error: missing templates/${tmpl}.cue" >&2; exit 1; }
done

echo "==> 2. Checking zero 'using: node' across repository"
if grep -rnE "using:[[:space:]]*['\"]?node" \
  --exclude-dir=.git \
  --exclude="validate.sh" \
  --exclude="README.md" \
  . ; then
  echo "error: forbidden 'using: node' runtime detected!" >&2
  exit 1
fi
echo "  OK zero 'using: node' references"

echo "==> 3. Checking zero third-party brand names in actions, templates, and docs"
BRAND_RE="git""hub|git""lab|bit""bucket|circle""ci|travis""ci"
if grep -rniE "${BRAND_RE}" \
  README.md checkout upload-artifact download-artifact cache setup-go setup-node setup-python templates .stravin ; then
  echo "error: third-party brand reference detected in action/template/workflow files!" >&2
  exit 1
fi
echo "  OK zero third-party brand names"

echo "==> 4. Syntax-checking all shell scripts (bash -n)"
while IFS= read -r script; do
  bash -n "${script}"
  echo "  OK ${script}"
done < <(find checkout upload-artifact download-artifact cache setup-go setup-node setup-python scripts -type f -name '*.sh' | sort)

echo "==> 5. Running local loopback behavioral tests"
TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/stravin-actions-test.XXXXXX")"
SERVER_PID=""
cleanup() {
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" >/dev/null 2>&1 || true
    wait "${SERVER_PID}" >/dev/null 2>&1 || true
  fi
  rm -rf "${TEST_TMP}"
}
trap cleanup EXIT

# 5a. Test checkout/scripts/checkout.sh against a local bare Git repository
echo "  -> Testing checkout action against local Git repository"
BARE_REPO="${TEST_TMP}/origin.git"
SEED_REPO="${TEST_TMP}/seed"
CHECKOUT_WS="${TEST_TMP}/workspace"
CHECKOUT_OUT="${TEST_TMP}/checkout.out"
CHECKOUT_STATE="${TEST_TMP}/checkout.state"

git init --bare --quiet "${BARE_REPO}"
git init --quiet "${SEED_REPO}"
git -C "${SEED_REPO}" config user.email "test@stravin.local"
git -C "${SEED_REPO}" config user.name "Stravin Test"
printf 'hello stravin\n' > "${SEED_REPO}/hello.txt"
git -C "${SEED_REPO}" add hello.txt
git -C "${SEED_REPO}" commit --quiet -m "seed commit"
SEED_SHA="$(git -C "${SEED_REPO}" rev-parse HEAD)"
git -C "${SEED_REPO}" remote add origin "${BARE_REPO}"
git -C "${SEED_REPO}" push --quiet origin HEAD:refs/heads/main

STRAVIN_WORKSPACE="${CHECKOUT_WS}" \
STRAVIN_OUTPUT="${CHECKOUT_OUT}" \
STRAVIN_STATE="${CHECKOUT_STATE}" \
INPUT_REPOSITORY="${BARE_REPO}" \
INPUT_REF="${SEED_SHA}" \
INPUT_FETCH_DEPTH="1" \
INPUT_CLEAN="true" \
INPUT_SUBMODULES="false" \
  bash "${REPO_ROOT}/checkout/scripts/checkout.sh"

grep -q "^commit=${SEED_SHA}$" "${CHECKOUT_OUT}"
[[ "$(cat "${CHECKOUT_WS}/hello.txt")" == "hello stravin" ]]
if git -C "${CHECKOUT_WS}" config --local --get-all http.extraHeader >/dev/null 2>&1; then
  echo "error: http.extraHeader leaked into .git/config" >&2
  exit 1
fi
bash "${REPO_ROOT}/checkout/scripts/cleanup.sh"
echo "  OK checkout loopback test passed"

# 5b. Start local loopback HTTP mock server for Artifacts & Cache API (run-artifacts-cache.md)
echo "  -> Starting loopback Artifacts & Cache server"
PORT_FILE="${TEST_TMP}/server.port"
STORAGE_DIR="${TEST_TMP}/storage"
mkdir -p "${STORAGE_DIR}"

python3 - "${PORT_FILE}" "${STORAGE_DIR}" <<'PY' &
import http.server
import json
import os
import re
import socketserver
import sys
import urllib.parse

port_file, storage_dir = sys.argv[1:3]
artifacts = {}
artifact_parts = {}
caches = {}
cache_parts = {}
seq = 0

def next_id(prefix: str) -> str:
    global seq
    seq += 1
    return f"{prefix}_{seq:06d}"

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        pass

    def _send_json(self, code: int, obj: dict):
        body = json.dumps(obj).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def _read_body(self) -> bytes:
        length = int(self.headers.get("Content-Length", "0"))
        return self.rfile.read(length) if length > 0 else b""

    def _base(self) -> str:
        return f"http://127.0.0.1:{self.server.server_address[1]}"

    def _check_auth(self) -> bool:
        auth = self.headers.get("Authorization", "")
        if auth != "Bearer test-runtime-token":
            self._send_json(401, {"code": "UNAUTHENTICATED", "message": "bad token"})
            return False
        return True

    def do_POST(self):
        path = urllib.parse.urlparse(self.path).path
        if not self._check_auth():
            return
        body = json.loads(self._read_body() or b"{}")

        if path == "/v1/artifacts":
            art_id = next_id("art")
            upload_id = next_id("mpu")
            artifacts[art_id] = {
                "artifact_id": art_id,
                "upload_id": upload_id,
                "name": body["name"],
                "archive_format": body["archive_format"],
                "status": "PENDING",
            }
            artifact_parts[art_id] = {}
            self._send_json(201, {
                "artifact_id": art_id,
                "upload_id": upload_id,
                "mode": "loopback_put",
                "part_size_bytes": 33554432,
                "parts": [{
                    "part_number": 1,
                    "upload_url": f"{self._base()}/blob/artifacts/{art_id}/1",
                }],
            })
            return

        m = re.match(r"^/v1/artifacts/([^/]+)/finalize$", path)
        if m:
            art_id = m.group(1)
            art = artifacts[art_id]
            blob_path = os.path.join(storage_dir, f"{art_id}.blob")
            with open(blob_path, "wb") as fh:
                for pnum in sorted(artifact_parts[art_id]):
                    fh.write(artifact_parts[art_id][pnum])
            art.update({
                "status": "READY",
                "archive_sha256": body["archive_sha256"],
                "total_bytes": body["total_bytes"],
                "file_count": body["file_count"],
                "sha256_manifest": body.get("sha256_manifest", []),
                "blob_path": blob_path,
            })
            self._send_json(200, {
                "artifact_id": art_id,
                "name": art["name"],
                "status": "READY",
                "total_bytes": art["total_bytes"],
                "file_count": art["file_count"],
                "archive_sha256": art["archive_sha256"],
            })
            return

        if path == "/v1/cache/lookup":
            pkey = body["primary_key"]
            ver = body["version"]
            rkeys = body.get("restore_keys", [])
            for cid, entry in caches.items():
                if entry["status"] == "COMMITTED" and entry["version"] == ver and entry["primary_key"] == pkey:
                    self._send_json(200, {
                        "cache_hit": "exact",
                        "matched_key": entry["primary_key"],
                        "cache_id": cid,
                        "archive_format": entry["archive_format"],
                        "total_bytes": entry["total_bytes"],
                        "archive_sha256": entry["archive_sha256"],
                        "download_url": f"{self._base()}/blob/cache/{cid}",
                    })
                    return
            for rk in rkeys:
                for cid, entry in caches.items():
                    if entry["status"] == "COMMITTED" and entry["version"] == ver and entry["primary_key"].startswith(rk):
                        self._send_json(200, {
                            "cache_hit": "restore",
                            "matched_key": entry["primary_key"],
                            "cache_id": cid,
                            "archive_format": entry["archive_format"],
                            "total_bytes": entry["total_bytes"],
                            "archive_sha256": entry["archive_sha256"],
                            "download_url": f"{self._base()}/blob/cache/{cid}",
                        })
                        return
            self._send_json(200, {"cache_hit": "miss"})
            return

        if path == "/v1/cache/reserve":
            pkey = body["primary_key"]
            ver = body["version"]
            for entry in caches.values():
                if entry["primary_key"] == pkey and entry["version"] == ver:
                    self._send_json(409, {"code": "CACHE_ALREADY_EXISTS", "message": "already exists"})
                    return
            cid = next_id("cch")
            uid = next_id("mpu")
            caches[cid] = {
                "cache_id": cid,
                "upload_id": uid,
                "primary_key": pkey,
                "version": ver,
                "archive_format": body["archive_format"],
                "status": "PENDING",
            }
            cache_parts[cid] = {}
            self._send_json(201, {
                "cache_id": cid,
                "upload_id": uid,
                "part_size_bytes": 33554432,
                "parts": [{
                    "part_number": 1,
                    "upload_url": f"{self._base()}/blob/cache/{cid}/1",
                }],
            })
            return

        m = re.match(r"^/v1/cache/([^/]+)/commit$", path)
        if m:
            cid = m.group(1)
            entry = caches[cid]
            blob_path = os.path.join(storage_dir, f"{cid}.blob")
            with open(blob_path, "wb") as fh:
                for pnum in sorted(cache_parts[cid]):
                    fh.write(cache_parts[cid][pnum])
            entry.update({
                "status": "COMMITTED",
                "archive_sha256": body["archive_sha256"],
                "total_bytes": body["total_bytes"],
                "blob_path": blob_path,
            })
            self._send_json(200, {
                "cache_id": cid,
                "primary_key": entry["primary_key"],
                "status": "COMMITTED",
                "total_bytes": entry["total_bytes"],
            })
            return

        self._send_json(404, {"code": "NOT_FOUND"})

    def do_PUT(self):
        path = urllib.parse.urlparse(self.path).path
        data = self._read_body()
        m = re.match(r"^/blob/artifacts/([^/]+)/(\d+)$", path)
        if m:
            artifact_parts[m.group(1)][int(m.group(2))] = data
            self.send_response(200)
            self.send_header("ETag", f"\"etag-{m.group(2)}\"")
            self.end_headers()
            return
        m = re.match(r"^/blob/cache/([^/]+)/(\d+)$", path)
        if m:
            cache_parts[m.group(1)][int(m.group(2))] = data
            self.send_response(200)
            self.send_header("ETag", f"\"etag-{m.group(2)}\"")
            self.end_headers()
            return
        self.send_response(404)
        self.end_headers()

    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        m = re.match(r"^/v1/runs/[^/]+/artifacts$", path)
        if m:
            if not self._check_auth():
                return
            ready = [a for a in artifacts.values() if a["status"] == "READY"]
            self._send_json(200, {"artifacts": ready, "next_page_token": ""})
            return

        m = re.match(r"^/v1/artifacts/([^/]+)/download$", path)
        if m:
            if not self._check_auth():
                return
            art = artifacts[m.group(1)]
            self._send_json(200, {
                "artifact_id": art["artifact_id"],
                "name": art["name"],
                "archive_format": art["archive_format"],
                "download_url": f"{self._base()}/blob/artifacts/{art['artifact_id']}",
                "total_bytes": art["total_bytes"],
                "archive_sha256": art["archive_sha256"],
                "sha256_manifest": art["sha256_manifest"],
            })
            return

        m = re.match(r"^/blob/artifacts/([^/]+)$", path)
        if m:
            art = artifacts[m.group(1)]
            with open(art["blob_path"], "rb") as fh:
                data = fh.read()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        m = re.match(r"^/blob/cache/([^/]+)$", path)
        if m:
            entry = caches[m.group(1)]
            with open(entry["blob_path"], "rb") as fh:
                data = fh.read()
            self.send_response(200)
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        self._send_json(404, {"code": "NOT_FOUND"})

with socketserver.TCPServer(("127.0.0.1", 0), Handler) as httpd:
    with open(port_file, "w", encoding="utf-8") as fh:
        fh.write(str(httpd.server_address[1]))
    httpd.serve_forever()
PY
SERVER_PID=$!

for _ in $(seq 1 50); do
  [[ -s "${PORT_FILE}" ]] && break
  sleep 0.1
done
PORT="$(cat "${PORT_FILE}")"
LOOPBACK_URL="http://127.0.0.1:${PORT}"

# 5c. Test upload-artifact + download-artifact roundtrip
echo "  -> Testing upload-artifact and download-artifact roundtrip"
ART_SRC="${TEST_TMP}/art-src"
ART_DST="${TEST_TMP}/art-dst"
mkdir -p "${ART_SRC}/dist"
printf 'binary-payload-v1\n' > "${ART_SRC}/dist/app.bin"
printf 'ignored-temp\n' > "${ART_SRC}/dist/temp.tmp"

UPLOAD_OUT="${TEST_TMP}/upload.out"
(
  cd "${ART_SRC}"
  STRAVIN_RUNTIME_URL="${LOOPBACK_URL}" \
  STRAVIN_RUNTIME_TOKEN="test-runtime-token" \
  STRAVIN_OUTPUT="${UPLOAD_OUT}" \
  INPUT_NAME="test-dist" \
  INPUT_PATH=$'dist/**\n!dist/**/*.tmp' \
  INPUT_RETENTION_DAYS="30" \
  INPUT_COMPRESSION_LEVEL="3" \
    bash "${REPO_ROOT}/upload-artifact/scripts/upload.sh"
)
grep -q "^artifact-id=art_" "${UPLOAD_OUT}"
grep -q "^artifact-digest=sha256:" "${UPLOAD_OUT}"

DOWNLOAD_OUT="${TEST_TMP}/download.out"
STRAVIN_RUNTIME_URL="${LOOPBACK_URL}" \
STRAVIN_RUNTIME_TOKEN="test-runtime-token" \
STRAVIN_RUN_ID="run_test_001" \
STRAVIN_OUTPUT="${DOWNLOAD_OUT}" \
INPUT_NAME="test-dist" \
INPUT_PATH="${ART_DST}" \
INPUT_VERIFY_DIGEST="true" \
  bash "${REPO_ROOT}/download-artifact/scripts/download.sh"

grep -q "^artifact-count=1$" "${DOWNLOAD_OUT}"
[[ "$(cat "${ART_DST}/dist/app.bin")" == "binary-payload-v1" ]]
[[ ! -e "${ART_DST}/dist/temp.tmp" ]]
echo "  OK upload-artifact and download-artifact loopback roundtrip passed"

# 5d. Test cache miss -> save -> exact hit -> 409 conflict no-op
echo "  -> Testing cache restore/save loopback roundtrip"
CACHE_WS="${TEST_TMP}/cache-ws"
mkdir -p "${CACHE_WS}/.build-cache"
printf 'cached-object-1\n' > "${CACHE_WS}/.build-cache/obj.o"

CACHE_OUT_1="${TEST_TMP}/cache1.out"
CACHE_STATE_1="${TEST_TMP}/cache1.state"
(
  cd "${CACHE_WS}"
  STRAVIN_CACHE_URL="${LOOPBACK_URL}" \
  STRAVIN_RUNTIME_TOKEN="test-runtime-token" \
  STRAVIN_OUTPUT="${CACHE_OUT_1}" \
  STRAVIN_STATE="${CACHE_STATE_1}" \
  INPUT_PATH=".build-cache" \
  INPUT_KEY="build-linux-abc123" \
  INPUT_RESTORE_KEYS="build-linux-" \
    bash "${REPO_ROOT}/cache/scripts/restore.sh"
)
grep -q "^cache-hit=false$" "${CACHE_OUT_1}"

(
  cd "${CACHE_WS}"
  STRAVIN_CACHE_URL="${LOOPBACK_URL}" \
  STRAVIN_RUNTIME_TOKEN="test-runtime-token" \
  STRAVIN_STATE="${CACHE_STATE_1}" \
    bash "${REPO_ROOT}/cache/scripts/save.sh"
)

# Duplicate reserve returns 409 Conflict -> must succeed as benign no-op
(
  cd "${CACHE_WS}"
  STRAVIN_CACHE_URL="${LOOPBACK_URL}" \
  STRAVIN_RUNTIME_TOKEN="test-runtime-token" \
  STRAVIN_STATE="${CACHE_STATE_1}" \
    bash "${REPO_ROOT}/cache/scripts/save.sh"
)

rm -rf "${CACHE_WS}/.build-cache"
CACHE_OUT_2="${TEST_TMP}/cache2.out"
CACHE_STATE_2="${TEST_TMP}/cache2.state"
(
  cd "${CACHE_WS}"
  STRAVIN_CACHE_URL="${LOOPBACK_URL}" \
  STRAVIN_RUNTIME_TOKEN="test-runtime-token" \
  STRAVIN_OUTPUT="${CACHE_OUT_2}" \
  STRAVIN_STATE="${CACHE_STATE_2}" \
  INPUT_PATH=".build-cache" \
  INPUT_KEY="build-linux-abc123" \
  INPUT_RESTORE_KEYS="build-linux-" \
    bash "${REPO_ROOT}/cache/scripts/restore.sh"
)
grep -q "^cache-hit=true$" "${CACHE_OUT_2}"
grep -q "^cache-matched-key=build-linux-abc123$" "${CACHE_OUT_2}"
[[ "$(cat "${CACHE_WS}/.build-cache/obj.o")" == "cached-object-1" ]]
echo "  OK cache loopback roundtrip passed"

echo "All Stravin Standard Actions validation checks passed!"
