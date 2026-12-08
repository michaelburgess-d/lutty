#!/bin/bash
# Backward-compatible shim delegating to `Scripts/dev build --profile dev`.
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)

usage() {
    printf 'Usage: %s [all|<target-or-alias>|cli|core-tests|tests]\n' "$0"
    printf '       %s cli --print-bin-path\n' "$0"
    printf '%s\n' 'Supports all Package.swift targets (e.g. foundation, core, audio, settings, mlruntime,' \
        'semantic, unify, composite, project, workflow, generation, timeline, record,' \
        'designsystem, appservices, timelineui, recordcaptureui, workflowui, mlui, app, cli).' \
        'core-tests and tests build the test targets and their dependencies.' \
        'cli --print-bin-path builds lutty-cli and prints its absolute path to stdout.'
}

if [[ $# == 2 && $1 == cli && $2 == --print-bin-path ]]; then
    exec "$script_dir/dev" build --profile cli --print-bin-path
fi

if [[ $# -gt 1 ]]; then
    usage >&2
    exit 2
fi

case "${1:-all}" in
    -h|--help)
        usage
        exit 0
        ;;
    all)
        exec "$script_dir/dev" build --profile dev --target all
        ;;
    tests)
        exec "$script_dir/dev" build --profile dev --build-tests
        ;;
    cli)
        exec "$script_dir/dev" build --profile cli
        ;;
    *)
        exec "$script_dir/dev" build --profile dev --target "$1"
        ;;
esac
