#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/build-common.sh"

usage() {
    printf 'Usage: %s [all|foundation|core|generation|timeline|record|app|cli|core-tests|tests]\n' "$0"
    printf '       %s cli --print-bin-path\n' "$0"
    printf '%s\n' 'core-tests and tests build the test targets and their dependencies.' \
        'cli --print-bin-path builds lutty-cli and prints its absolute path to stdout.'
}

if [[ $# == 2 && $1 == cli && $2 == --print-bin-path ]]; then
    lutty_lock_build
    lutty_swift build --product lutty-cli >&2
    if [[ -d "$lutty_root/.build/debug" && -x "$lutty_root/.build/debug/lutty-cli" ]]; then
        bin_dir=$(cd "$lutty_root/.build/debug" && pwd -P)
    else
        bin_dir=$(lutty_swift build --product lutty-cli --show-bin-path)
    fi
    binary="$bin_dir/lutty-cli"
    if [[ ! -x $binary ]]; then
        printf 'Missing executable %s\n' "$binary" >&2
        exit 1
    fi
    printf '%s\n' "$binary"
    exit
fi

[[ $# -le 1 ]] || { usage >&2; exit 2; }
case "${1:-all}" in
    all) set -- ;;
    foundation) set -- --target LuttyFoundation ;;
    core) set -- --target LuttyCore ;;
    generation) set -- --target LuttyGeneration ;;
    timeline) set -- --target LuttyTimeline ;;
    record) set -- --target LuttyRecord ;;
    app) set -- --target LuttyApp ;;
    cli) set -- --product lutty-cli ;;
    core-tests) set -- --target LuttyCoreTests ;;
    tests) set -- --build-tests ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

lutty_lock_build
lutty_swift build "$@"
