#!/bin/bash
# Backward-compatible shim delegating to `Scripts/dev release github`.
set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd -P)

if [[ $# -lt 1 ]]; then
    printf 'Lutty release: Usage: Scripts/release.sh vMAJOR.MINOR.PATCH[-PRERELEASE] [options...]\n' >&2
    exit 1
fi

exec "$repo_root/Scripts/dev" release github "$@"
