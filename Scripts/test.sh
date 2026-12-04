#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [fast|media|all] [test options...]\n' "${0##*/}"
    printf '%s\n' 'Builds and runs debug tests. Accepts test selection, runner and reporting options.'
}

tier=fast
case "${1-}" in
    fast|media|all) tier=$1; shift ;;
    -h|--help) usage; exit 0 ;;
    ""|-*) ;;
    *) usage >&2; exit 2 ;;
esac

# Only forward options that can run against the same prebuilt debug product.
# In particular do not forward a second configuration, build system or path.
validate_test_args() {
    while (( $# )); do
        case "$1" in
            --filter|--skip|-s|--specifier|--attachments-path|--num-workers|--maximum-repetitions|--repeat-until|--xunit-output)
                if [[ $# -lt 2 || $2 == -* ]]; then
                    printf 'Expected a value for %s.\n' "$1" >&2
                    exit 2
                fi
                shift
                ;;
            --filter=*|--skip=*|-s=*|--specifier=*|--attachments-path=*|--num-workers=*|--maximum-repetitions=*|--repeat-until=*|--xunit-output=*) ;;
            --enable-xctest|--disable-xctest|--enable-swift-testing|--disable-swift-testing|--parallel|--no-parallel|--debugger) ;;
            -l|--list-tests|list|last|-v|--verbose|-vv|--very-verbose|-q|--quiet|--color-diagnostics|--no-color-diagnostics) ;;
            -h|-help|--help|--version) ;;
            *)
                printf 'Unsupported test argument %s. This wrapper builds and tests only the default debug product.\n' "$1" >&2
                usage >&2
                exit 2
                ;;
        esac
        shift
    done
}
validate_test_args "$@"

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export LUTTY_TEST_TIER="$tier"
source Scripts/build-common.sh
lutty_lock_build
lutty_swift build --target LuttyCoreTests
lutty_swift test --skip-build --test-product LuttyCoreTests --no-parallel "$@"
