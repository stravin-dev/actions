#!/usr/bin/env bash
set -euo pipefail

# Stravin Setup Go action implementation (ADR-0005).
# Resolves Go version from input or go.mod / go.work / .tool-versions / .go-version,
# downloads official archive, verifies SHA-256 from go.dev/dl/?mode=json, and exports
# PATH and GOROOT via STRAVIN_PATH and STRAVIN_ENV.

REQUESTED_VERSION="${INPUT_GO_VERSION:-}"
VERSION_FILE="${INPUT_GO_VERSION_FILE:-}"
ENABLE_CACHE="${INPUT_CACHE:-true}"
ARCH_OVERRIDE="${INPUT_ARCHITECTURE:-}"
TOOL_CACHE="${STRAVIN_TOOL_CACHE:-${HOME}/.stravin/toolcache}"

parse_version_file() {
  local file="$1"
  if [[ ! -f "${file}" ]]; then
    echo "error: go-version-file not found: ${file}" >&2
    exit 1
  fi
  case "$(basename "${file}")" in
    go.mod|go.work)
      awk '/^toolchain[[:space:]]+go/{sub(/^go/, "", $2); print $2; found=1; exit} /^go[[:space:]]+[0-9]/{v=$2} END{if (!found && v) print v}' "${file}"
      ;;
    .tool-versions)
      awk '$1=="golang" || $1=="go"{print $2; exit}' "${file}"
      ;;
    *)
      head -n 1 "${file}" | tr -d '[:space:]' | sed 's/^go//'
      ;;
  esac
}

if [[ -z "${REQUESTED_VERSION}" && -n "${VERSION_FILE}" ]]; then
  REQUESTED_VERSION="$(parse_version_file "${VERSION_FILE}")"
elif [[ -z "${REQUESTED_VERSION}" ]]; then
  if [[ -f ".tool-versions" ]]; then
    REQUESTED_VERSION="$(parse_version_file ".tool-versions" || true)"
  fi
  if [[ -z "${REQUESTED_VERSION}" && -f "go.mod" ]]; then
    REQUESTED_VERSION="$(parse_version_file "go.mod" || true)"
  fi
fi

if [[ -z "${REQUESTED_VERSION}" ]]; then
  echo "error: unable to resolve Go version; specify go-version or go-version-file" >&2
  exit 1
fi
REQUESTED_VERSION="${REQUESTED_VERSION#go}"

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
  x86_64|amd64) ARCH="amd64" ;;
  aarch64|arm64) ARCH="arm64" ;;
  *)
    echo "error: unsupported architecture '${RAW_ARCH}'" >&2
    exit 1
    ;;
esac

# Check if exact version already exists in tool cache.
CACHE_DIR="${TOOL_CACHE}/go/${REQUESTED_VERSION}/${OS_NAME}-${ARCH}"
if [[ -x "${CACHE_DIR}/bin/go" ]]; then
  RESOLVED_VERSION="${REQUESTED_VERSION}"
  GOROOT_DIR="${CACHE_DIR}"
else
  WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/stravin-setup-go.XXXXXX")"
  cleanup() {
    rm -rf "${WORK_DIR}"
  }
  trap cleanup EXIT

  RELEASES_JSON="${WORK_DIR}/releases.json"
  curl -sS --fail-with-body "https://go.dev/dl/?mode=json&include=all" -o "${RELEASES_JSON}"

  RESOLVED_INFO="$(python3 - "${RELEASES_JSON}" "${REQUESTED_VERSION}" "${OS_NAME}" "${ARCH}" <<'PY'
import json
import sys

releases_path, req, os_name, arch = sys.argv[1:5]
releases = json.load(open(releases_path))
req_tag = f"go{req}"
req_prefix = f"go{req}."

def find_file(rel):
    for f in rel.get("files", []):
        if f.get("os") == os_name and f.get("arch") == arch and f.get("kind") == "archive":
            return f
    return None

selected = None
for rel in releases:
    ver = rel.get("version", "")
    if ver == req_tag:
        f = find_file(rel)
        if f:
            selected = (ver[2:], f["filename"], f["sha256"])
            break

if not selected:
    for rel in releases:
        ver = rel.get("version", "")
        if ver.startswith(req_prefix):
            f = find_file(rel)
            if f:
                selected = (ver[2:], f["filename"], f["sha256"])
                break

if not selected:
    sys.stderr.write(f"error: Go version '{req}' for {os_name}/{arch} not found\n")
    sys.exit(1)

print("\t".join(selected))
PY
  )"

  IFS=$'\t' read -r RESOLVED_VERSION FILENAME EXPECTED_SHA256 <<< "${RESOLVED_INFO}"
  GOROOT_DIR="${TOOL_CACHE}/go/${RESOLVED_VERSION}/${OS_NAME}-${ARCH}"

  if [[ ! -x "${GOROOT_DIR}/bin/go" ]]; then
    TARBALL="${WORK_DIR}/${FILENAME}"
    curl -sSL --fail-with-body "https://go.dev/dl/${FILENAME}" -o "${TARBALL}"

    if command -v sha256sum >/dev/null 2>&1; then
      ACTUAL_SHA256="$(sha256sum "${TARBALL}" | awk '{print $1}')"
    else
      ACTUAL_SHA256="$(shasum -a 256 "${TARBALL}" | awk '{print $1}')"
    fi

    if [[ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]]; then
      echo "error: SHA-256 mismatch for ${FILENAME}: expected ${EXPECTED_SHA256}, got ${ACTUAL_SHA256}" >&2
      exit 1
    fi

    mkdir -p "${GOROOT_DIR}"
    tar -xzf "${TARBALL}" -C "${GOROOT_DIR}" --strip-components=1
  fi
fi

GOPATH_DIR="${GOPATH:-${HOME}/go}"
mkdir -p "${GOPATH_DIR}/bin"

if [[ -n "${STRAVIN_PATH:-}" ]]; then
  printf '%s/bin\n' "${GOROOT_DIR}" >> "${STRAVIN_PATH}"
  printf '%s/bin\n' "${GOPATH_DIR}" >> "${STRAVIN_PATH}"
fi

if [[ -n "${STRAVIN_ENV:-}" ]]; then
  printf 'GOROOT=%s\n' "${GOROOT_DIR}" >> "${STRAVIN_ENV}"
  printf 'GOPATH=%s\n' "${GOPATH_DIR}" >> "${STRAVIN_ENV}"
  if [[ "${ENABLE_CACHE}" == "true" ]]; then
    printf 'GOCACHE=%s\n' "${GOCACHE:-${HOME}/.cache/go-build}" >> "${STRAVIN_ENV}"
    printf 'GOMODCACHE=%s\n' "${GOMODCACHE:-${GOPATH_DIR}/pkg/mod}" >> "${STRAVIN_ENV}"
  fi
fi

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'go-version=%s\n' "${RESOLVED_VERSION}" >> "${STRAVIN_OUTPUT}"
  printf 'goroot=%s\n' "${GOROOT_DIR}" >> "${STRAVIN_OUTPUT}"
fi

echo "Configured Go ${RESOLVED_VERSION} at ${GOROOT_DIR}"
