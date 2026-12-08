#!/bin/bash
# Backward-compatible shim delegating to `Scripts/dev build --profile complete`.
# Preserves legacy default LUTTY_VERSION=0.1.0, LUTTY_BUILD_NUMBER=2, and all LUTTY_* env vars.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
repo_root=$(cd "$script_dir/.." && pwd -P)

export LUTTY_VERSION="${LUTTY_VERSION:-0.1.0}"
export LUTTY_BUILD_NUMBER="${LUTTY_BUILD_NUMBER:-2}"
export LUTTY_OUTPUT_DIR="${LUTTY_OUTPUT_DIR:-$repo_root/dist}"
export LUTTY_BUNDLE_MODELS="${LUTTY_BUNDLE_MODELS:-1}"

exec "$script_dir/dev" build --profile complete "$@"
