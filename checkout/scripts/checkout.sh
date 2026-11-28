#!/usr/bin/env bash
set -euo pipefail

# Stravin Checkout action implementation (ADR-0005 / Core <-> Run contract).
# Uses Git Protocol v2, deterministic fetch flags, traceparent propagation,
# safe.directory configuration, and zero persisted credentials in .git/config.

WORKSPACE="${STRAVIN_WORKSPACE:-$PWD}"
REPO="${INPUT_REPOSITORY:-${STRAVIN_REPOSITORY:-}}"
REF="${INPUT_REF:-${STRAVIN_SHA:-}}"
TOKEN="${INPUT_TOKEN:-${STRAVIN_TOKEN:-}}"
SERVER_URL="${INPUT_SERVER_URL:-${STRAVIN_SERVER_URL:-}}"
FETCH_DEPTH="${INPUT_FETCH_DEPTH:-1}"
SUBMODULES="${INPUT_SUBMODULES:-false}"
CLEAN="${INPUT_CLEAN:-true}"
REL_PATH="${INPUT_PATH:-}"
BUNDLE_URI="${INPUT_BUNDLE_URI:-true}"

if [[ -z "${REPO}" ]]; then
  echo "error: repository input (or STRAVIN_REPOSITORY) is required" >&2
  exit 1
fi

if [[ "${REL_PATH}" = /* ]] || [[ "${REL_PATH}" == *".."* ]]; then
  echo "error: path must be relative to workspace without '..': ${REL_PATH}" >&2
  exit 1
fi

if [[ -n "${REL_PATH}" ]]; then
  TARGET_DIR="${WORKSPACE}/${REL_PATH}"
else
  TARGET_DIR="${WORKSPACE}"
fi

mkdir -p "${TARGET_DIR}"
TARGET_DIR="$(cd "${TARGET_DIR}" && pwd)"

# Determine clone URL (supports local paths/file:// URLs for local testing as well as HTTPS).
if [[ "${REPO}" == http://* ]] || [[ "${REPO}" == https://* ]] || [[ "${REPO}" == file://* ]] || [[ "${REPO}" == /* ]]; then
  CLONE_URL="${REPO}"
else
  if [[ -z "${SERVER_URL}" ]]; then
    echo "error: server-url input (or STRAVIN_SERVER_URL) is required for repository '${REPO}'" >&2
    exit 1
  fi
  SERVER_URL="${SERVER_URL%/}"
  CLONE_URL="${SERVER_URL}/${REPO%.git}.git"
fi

# Configure safe.directory for ephemeral runner containers.
git config --global --add safe.directory "${TARGET_DIR}"

# Build per-invocation Git config flags (never persisted in .git/config).
GIT_AUTH_ARGS=(
  -c "protocol.version=2"
  -c "gc.auto=0"
)

if [[ "${BUNDLE_URI}" == "true" ]]; then
  GIT_AUTH_ARGS+=(-c "transfer.bundleURI=true")
else
  GIT_AUTH_ARGS+=(-c "transfer.bundleURI=false")
fi

if [[ -n "${TRACEPARENT:-}" ]]; then
  GIT_AUTH_ARGS+=(-c "http.extraHeader=traceparent: ${TRACEPARENT}")
fi

# Pass bearer token via temporary askpass/header config so it never appears in
# .git/config or process argv if using askpass, and clean up unconditionally.
AUTH_CONFIG_FILE=""
cleanup_auth() {
  if [[ -n "${AUTH_CONFIG_FILE}" && -f "${AUTH_CONFIG_FILE}" ]]; then
    rm -f "${AUTH_CONFIG_FILE}"
  fi
}
trap cleanup_auth EXIT

if [[ -n "${TOKEN}" ]]; then
  AUTH_CONFIG_FILE="$(mktemp "${TMPDIR:-/tmp}/stravin-git-auth.XXXXXX")"
  chmod 600 "${AUTH_CONFIG_FILE}"
  printf '[http]\n\textraHeader = Authorization: Bearer %s\n' "${TOKEN}" > "${AUTH_CONFIG_FILE}"
  export GIT_CONFIG_COUNT=1
  export GIT_CONFIG_KEY_0="include.path"
  export GIT_CONFIG_VALUE_0="${AUTH_CONFIG_FILE}"
fi

cd "${TARGET_DIR}"

if [[ ! -d ".git" ]]; then
  git init --quiet .
fi

if git remote get-url origin >/dev/null 2>&1; then
  git remote set-url origin "${CLONE_URL}"
else
  git remote add origin "${CLONE_URL}"
fi

# Strip any stale auth headers from local .git/config before fetching.
git config --local --unset-all http.extraHeader >/dev/null 2>&1 || true

if [[ "${CLEAN}" == "true" ]] && git rev-parse --verify HEAD >/dev/null 2>&1; then
  git reset --hard --quiet
  git clean -ffdx --quiet
fi

# Build canonical cache-friendly fetch flags per Core <-> Run contract.
FETCH_ARGS=(fetch --no-tags --prune --no-recurse-submodules)
if [[ "${FETCH_DEPTH}" != "0" ]]; then
  FETCH_ARGS+=("--depth=${FETCH_DEPTH}")
  GIT_AUTH_ARGS+=(-c "fetch.negotiationAlgorithm=noop")
fi

TARGET_REF="${REF:-HEAD}"

# Retry transient transport failures (429/5xx) with bounded exponential backoff.
attempt=1
max_attempts=4
delay=1
while true; do
  if git "${GIT_AUTH_ARGS[@]}" "${FETCH_ARGS[@]}" origin "${TARGET_REF}"; then
    break
  fi
  if [[ "${attempt}" -ge "${max_attempts}" ]]; then
    echo "error: git fetch failed after ${max_attempts} attempts for ref '${TARGET_REF}'" >&2
    exit 1
  fi
  echo "warn: git fetch attempt ${attempt} failed; retrying in ${delay}s" >&2
  sleep "${delay}"
  attempt=$((attempt + 1))
  delay=$((delay * 2))
done

git checkout --force --quiet FETCH_HEAD

if [[ "${CLEAN}" == "true" ]]; then
  git clean -ffdx --quiet
fi

if [[ "${SUBMODULES}" == "true" ]]; then
  git "${GIT_AUTH_ARGS[@]}" submodule sync
  git "${GIT_AUTH_ARGS[@]}" submodule update --init --force
elif [[ "${SUBMODULES}" == "recursive" ]]; then
  git "${GIT_AUTH_ARGS[@]}" submodule sync --recursive
  git "${GIT_AUTH_ARGS[@]}" submodule update --init --recursive --force
fi

RESOLVED_COMMIT="$(git rev-parse HEAD)"

# Strip credentials and record state for post-step cleanup.
git config --local --unset-all http.extraHeader >/dev/null 2>&1 || true

if [[ -n "${STRAVIN_STATE:-}" ]]; then
  printf 'CHECKOUT_PATH=%s\n' "${TARGET_DIR}" >> "${STRAVIN_STATE}"
fi

if [[ -n "${STRAVIN_OUTPUT:-}" ]]; then
  printf 'ref=%s\n' "${TARGET_REF}" >> "${STRAVIN_OUTPUT}"
  printf 'commit=%s\n' "${RESOLVED_COMMIT}" >> "${STRAVIN_OUTPUT}"
fi

echo "Checked out ${REPO} at ${RESOLVED_COMMIT} into ${TARGET_DIR}"
