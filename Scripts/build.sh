#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/build-common.sh"

usage() {
    printf 'Usage: %s [all|core|app|cli|core-tests]\n' "$0"
    printf '%s\n' 'core-tests builds the test bundle and its dependencies.'
}

[[ $# -le 1 ]] || { usage >&2; exit 2; }
case "${1:-all}" in
    all) set -- ;;
    core) set -- --target LuttyCore ;;
    app) set -- --target LuttyApp ;;
    cli) set -- --target LuttyCLI ;;
    core-tests) set -- --target LuttyCoreTests ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

lutty_lock_build
lutty_swift build "$@"
