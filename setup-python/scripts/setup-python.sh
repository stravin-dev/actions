#!/usr/bin/env bash
set -euo pipefail

# Stravin Setup Python action implementation (ADR-0005).
# Resolves Python version from input or .python-version / .tool-versions / pyproject.toml,
# selects a matching cached or uv-managed Python interpreter, and exports STRAVIN_PATH / STRAVIN_ENV.

REQUESTED_VERSION="${INPUT_PYTHON_VERSION:-}"
VERSION_FILE="${INPUT_PYTHON_VERSION_FILE:-}"
ENABLE_CACHE="${INPUT_CACHE:-true}"
ARCH_OVERRIDE="${INPUT_ARCHITECTURE:-}"
TOOL_CACHE="${STRAVIN_TOOL_CACHE:-${HOME}/.stravin/toolcache}"

parse_version_file() {
  local file="$1"
  if [[ ! -f "${file}" ]]; then
    echo "error: python-version-file not found: ${file}" >&2
    exit 1
  fi
  case "$(basename "${file}")" in
    .tool-versions)
      awk '$1=="python"{print $2; exit}' "${file}"
      ;;
    pyproject.toml)
      awk -F'"' '/requires-python/{gsub(/[^0-9.]/, "", $2); print $2; exit}' "${file}"
      ;;
    *)
      head -n 1 "${file}" | tr -d '[:space:]'
      ;;
  esac
}

if [[ -z "${REQUESTED_VERSION}" && -n "${VERSION_FILE}" ]]; then
  REQUESTED_VERSION="$(parse_version_file "${VERSION_FILE}")"
elif [[ -z "${REQUESTED_VERSION}" ]]; then
  for candidate in ".python-version" ".tool-versions"; do
    if [[ -f "${candidate}" ]]; then
      REQUESTED_VERSION="$(parse_version_file "${candidate}" || true)"
      [[ -n "${REQUESTED_VERSION}" ]] && break
    fi
  done
fi

if [[ -z "${REQUESTED_VERSION}" ]]; then
  echo "error: unable to resolve Python version; specify python-version or python-version-file" >&2
  exit 1
fi

OS_NAME="$(uname -s | tr '[:upper:]' '[:lower:]')"
RAW_ARCH="${ARCH_OVERRIDE:-$(uname -m)}"
case "${RAW_ARCH}" in
  x86_64|amd64) ARCH="x86_64" ;;
  aarch64|arm64) ARCH="aarch64" ;;
  *)
    echo "error: unsupported architecture '${RAW_ARCH}'" >&2
    exit 1
    ;;
esac

PYTHON_BIN=""
PYTHON_DIR="${TOOL_CACHE}/python/${REQUESTED_VERSION}/${OS_NAME}-${ARCH}"

# 1. Check toolcache first.
if [[ -x "${PYTHON_DIR}/bin/python3" ]]; then
  PYTHON_BIN="${PYTHON_DIR}/bin/python3"
fi

# 2. Check existing system python3 if it matches the requested prefix.
if [[ -z "${PYTHON_BIN}" ]] && command -v python3 >/dev/null 2>&1; then
  SYS_VER="$(python3 -c 'import sys; print(".".join(map(str, sys.version_info[:3])))')"
  if [[ "${SYS_VER}" == "${REQUESTED_VERSION}" || "${SYS_VER}" == "${REQUESTED_VERSION}."* ]]; then
    PYTHON_BIN="$(command -v python3)"
  fi
fi

# 3. Install via uv python install if available.
if [[ -z "${PYTHON_BIN}" ]]; then
  if command -v uv >/dev/null 2>&1; then
    UV_PYTHON_INSTALL_DIR="${TOOL_CACHE}/python-uv" uv python install "${REQUESTED_VERSION}"
    PYTHON_BIN="$(UV_PYTHON_INSTALL_DIR="${TOOL_CACHE}/python-uv" uv python find "${REQUESTED_VERSION}")"
  else
    echo "error: Python ${REQUESTED_VERSION} not found in toolcache or PATH, and 'uv' is not installed" >&2
    exit 1
  fi
fi

RESOLVED_VERSION="$("${PYTHON_BIN}" -c 'import sys; print(".".join(map(str, sys.version_info[:3])))')"
PYTHON_BIN_DIR="$(dirname "${PYTHON_BIN}")"
PYTHON_HOME_DIR="$(dirname "${PYTHON_BIN_DIR}")"

if [[ -n "${STRAVIN_PATH:-}" ]]; then
  printf '%s\n' "${PYTHON_BIN_DIR}" >> "${STRAVIN_PATH}"
fi

if [[ -n "${STRAVIN_ENV:-}" ]]; then
  printf 'pythonLocation=%s\n' "${PYTHON_HOME_DIR}" >> "${STRAVIN_ENV}"
  if [[ "${ENABLE_CACHE}" == "true" ]]; then
    printf 'PIP_CACHE_DIR=%s\n' "${PIP_CACHE_DIR:-${HOME}/.cache/pip}" >> "${STRAVIN_ENV}"
    printf 'UV_CACHE_DIR=%s\n' "${UV_CACHE_DIR:-${HOME}/.cache/uv}" >> "${STRAVIN_ENV}"
  fi
fi

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'python-version=%s\n' "${RESOLVED_VERSION}" >> "${STRAVIN_OUTPUT}"
  printf 'python-path=%s\n' "${PYTHON_BIN}" >> "${STRAVIN_OUTPUT}"
fi

echo "Configured Python ${RESOLVED_VERSION} at ${PYTHON_BIN}"
