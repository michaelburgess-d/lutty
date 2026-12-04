#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [fast|media|all] [swift test arguments...]\n' "${0##*/}"
}

tier=fast
case "${1-}" in
    fast|media|all) tier=$1; shift ;;
    -h|--help) usage; exit 0 ;;
    ""|-*) ;;
    *) usage >&2; exit 2 ;;
esac

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export LUTTY_TEST_TIER="$tier"
source Scripts/build-common.sh
lutty_lock_build
lutty_swift build --target LuttyCoreTests
lutty_swift test --skip-build --test-product LuttyCoreTests --no-parallel "$@"
