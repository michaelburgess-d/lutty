#!/bin/bash
# Backward-compatible shim delegating to `Scripts/dev models fetch`.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
exec "$script_dir/dev" models fetch "$@"
