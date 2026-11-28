#!/usr/bin/env bash
set -euo pipefail

# Stravin Setup Node action implementation (ADR-0005).
# Installs pinned Node.js on demand inside the runner workspace/toolcache without
# baking Node.js into the base microVM image. Verifies SHASUMS256.txt before extract.

REQUESTED_VERSION="${INPUT_NODE_VERSION:-}"
VERSION_FILE="${INPUT_NODE_VERSION_FILE:-}"
PACKAGE_MANAGER="${INPUT_PACKAGE_MANAGER:-npm}"
ENABLE_CACHE="${INPUT_CACHE:-true}"
ARCH_OVERRIDE="${INPUT_ARCHITECTURE:-}"
TOOL_CACHE="${STRAVIN_TOOL_CACHE:-${HOME}/.stravin/toolcache}"

parse_version_file() {
  local file="$1"
  if [[ ! -f "${file}" ]]; then
    echo "error: node-version-file not found: ${file}" >&2
    exit 1
  fi
  case "$(basename "${file}")" in
    .tool-versions)
      awk '$1=="nodejs" || $1=="node"{print $2; exit}' "${file}"
      ;;
    package.json)
      python3 -c 'import json,re,sys; v=json.load(open(sys.argv[1])).get("engines",{}).get("node",""); m=re.search(r"(\d+(?:\.\d+){0,2})", v); print(m.group(1) if m else "")' "${file}"
      ;;
    *)
      head -n 1 "${file}" | tr -d '[:space:]' | sed 's/^v//'
      ;;
  esac
}

if [[ -z "${REQUESTED_VERSION}" && -n "${VERSION_FILE}" ]]; then
  REQUESTED_VERSION="$(parse_version_file "${VERSION_FILE}")"
elif [[ -z "${REQUESTED_VERSION}" ]]; then
  for candidate in ".node-version" ".nvmrc" ".tool-versions"; do
    if [[ -f "${candidate}" ]]; then
      REQUESTED_VERSION="$(parse_version_file "${candidate}" || true)"
      [[ -n "${REQUESTED_VERSION}" ]] && break
    fi
  done
fi

if [[ -z "${REQUESTED_VERSION}" ]]; then
  echo "error: unable to resolve Node.js version; specify node-version or node-version-file" >&2
  exit 1
fi
REQUESTED_VERSION="${REQUESTED_VERSION#v}"

OS_NAME="$(uname -s | tr '[:upper:]' '[:lower:]')"
case "${OS_NAME}" in
  linux|darwin) ;;
  *)
    echo "error: unsupported OS '${OS_NAME}'" >&2
    exit 1
    ;;
esac

RAW_ARCH="${ARCH_OVERRIDE:-$(uname -m)}"
case "${RAW_ARCH}" in
  x86_64|amd64|x64) ARCH="x64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *)
    echo "error: unsupported architecture '${RAW_ARCH}'" >&2
    exit 1
    ;;
esac

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stravin-setup-node.XXXXXX")"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

INDEX_JSON="${WORK_DIR}/index.json"
curl -sSL --fail-with-body "https://nodejs.org/dist/index.json" -o "${INDEX_JSON}"

RESOLVED_VERSION="$(python3 - "${INDEX_JSON}" "${REQUESTED_VERSION}" <<'PY'
import json
import sys

index_path, req = sys.argv[1:3]
entries = json.load(open(index_path))
exact = f"v{req}"
prefix = f"v{req}."

for e in entries:
    if e.get("version") == exact:
        print(e["version"][1:])
        sys.exit(0)

for e in entries:
    if e.get("version", "").startswith(prefix):
        print(e["version"][1:])
        sys.exit(0)

sys.stderr.write(f"error: Node.js version '{req}' not found in dist index\n")
sys.exit(1)
PY
)"

NODE_DIR="${TOOL_CACHE}/node/${RESOLVED_VERSION}/${OS_NAME}-${ARCH}"
if [[ ! -x "${NODE_DIR}/bin/node" ]]; then
  ARCHIVE_EXT="tar.xz"
  if [[ "${OS_NAME}" == "darwin" ]]; then
    ARCHIVE_EXT="tar.gz"
  fi
  FILENAME="node-v${RESOLVED_VERSION}-${OS_NAME}-${ARCH}.${ARCHIVE_EXT}"
  BASE_DIST="https://nodejs.org/dist/v${RESOLVED_VERSION}"

  curl -sSL --fail-with-body "${BASE_DIST}/SHASUMS256.txt" -o "${WORK_DIR}/SHASUMS256.txt"
  EXPECTED_SHA256="$(awk -v f="${FILENAME}" '$2==f {print $1; exit}' "${WORK_DIR}/SHASUMS256.txt")"
  if [[ -z "${EXPECTED_SHA256}" ]]; then
    echo "error: checksum entry for ${FILENAME} not found in SHASUMS256.txt" >&2
    exit 1
  fi

  TARBALL="${WORK_DIR}/${FILENAME}"
  curl -sSL --fail-with-body "${BASE_DIST}/${FILENAME}" -o "${TARBALL}"

  if command -v sha256sum >/dev/null 2>&1; then
    ACTUAL_SHA256="$(sha256sum "${TARBALL}" | awk '{print $1}')"
  else
    ACTUAL_SHA256="$(shasum -a 256 "${TARBALL}" | awk '{print $1}')"
  fi

  if [[ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]]; then
    echo "error: SHA-256 mismatch for ${FILENAME}: expected ${EXPECTED_SHA256}, got ${ACTUAL_SHA256}" >&2
    exit 1
  fi

  mkdir -p "${NODE_DIR}"
  if [[ "${ARCHIVE_EXT}" == "tar.xz" ]]; then
    tar -xJf "${TARBALL}" -C "${NODE_DIR}" --strip-components=1
  else
    tar -xzf "${TARBALL}" -C "${NODE_DIR}" --strip-components=1
  fi
fi

if [[ "${PACKAGE_MANAGER}" == "pnpm" || "${PACKAGE_MANAGER}" == "yarn" ]]; then
  if [[ -x "${NODE_DIR}/bin/corepack" ]]; then
    PATH="${NODE_DIR}/bin:${PATH}" "${NODE_DIR}/bin/corepack" enable "${PACKAGE_MANAGER}"
  fi
fi

if [[ -n "${STRAVIN_PATH:-}" ]]; then
  printf '%s/bin\n' "${NODE_DIR}" >> "${STRAVIN_PATH}"
fi

if [[ -n "${STRAVIN_ENV:-}" && "${ENABLE_CACHE}" == "true" ]]; then
  case "${PACKAGE_MANAGER}" in
    npm)
      printf 'npm_config_cache=%s\n' "${HOME}/.npm" >> "${STRAVIN_ENV}"
      ;;
    pnpm)
      printf 'PNPM_HOME=%s\n' "${HOME}/.local/share/pnpm" >> "${STRAVIN_ENV}"
      ;;
    yarn)
      printf 'YARN_CACHE_FOLDER=%s\n' "${HOME}/.cache/yarn" >> "${STRAVIN_ENV}"
      ;;
  esac
fi

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'node-version=%s\n' "${RESOLVED_VERSION}" >> "${STRAVIN_OUTPUT}"
  printf 'node-path=%s\n' "${NODE_DIR}" >> "${STRAVIN_OUTPUT}"
fi

echo "Configured Node.js ${RESOLVED_VERSION} (${PACKAGE_MANAGER}) at ${NODE_DIR}"
