#!/usr/bin/env bash
# Backward-compatible shim delegating to `Scripts/dev test`.
set -euo pipefail

script_dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)

usage() {
    printf 'Usage: %s [fast|media|all] [test options...]\n' "${0##*/}"
    printf '%s\n' 'Builds and runs debug tests. Accepts test selection, runner and reporting options.'
    printf '%s\n' 'Set LUTTY_SERIAL_TESTS=1 to force a single serial pass for fast tests.'
}

tier=fast
case "${1-}" in
    fast|media|all)
        tier=$1
        shift
        ;;
    -h|--help)
        usage
        exit 0
        ;;
    ""|-*)
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac

if [[ $# -gt 0 ]]; then
    exec "$script_dir/dev" test "$tier" -- "$@"
else
    exec "$script_dir/dev" test "$tier"
fi
