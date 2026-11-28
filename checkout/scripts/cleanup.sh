#!/usr/bin/env bash
set -euo pipefail

# Post-step credential cleanup for Stravin Checkout.
CHECKOUT_PATH="${STATE_CHECKOUT_PATH:-${STRAVIN_WORKSPACE:-$PWD}}"

if [[ -d "${CHECKOUT_PATH}/.git" ]]; then
  git -C "${CHECKOUT_PATH}" config --local --unset-all http.extraHeader >/dev/null 2>&1 || true
fi
