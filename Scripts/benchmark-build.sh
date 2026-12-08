#!/bin/bash
set -euo pipefail
source "$(dirname "$0")/build-common.sh"
export LC_ALL=C

usage() {
    cat <<EOF
Usage: $0 [debug|release] [--clean] [--profile]

Time the first build and two unchanged repeats for each debug target, or for
the arm64 SwiftPM release graph (release-arm64 in the logs). --clean runs
swift package clean before each target and clears existing debug and release
artifacts. --profile requires debug --clean and replays type-checking with
timing diagnostics after each target's timed builds. LUTTY_NATIVE_DEBUG=1
selects the native backend for debug timings without --profile. Logs and
timings go under dist/build-bench.
EOF
}

mode=debug
case "${1:-}" in
    debug|release) mode=$1; shift ;;
esac
clean=false
profile=false
for arg in "$@"; do
    case "$arg" in
        --clean) clean=true ;;
        --profile) profile=true ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
if "$profile" && { [[ $mode != debug ]] || ! "$clean"; }; then
    usage >&2
    exit 2
fi
if "$profile" && [[ ${LUTTY_NATIVE_DEBUG:-0} == 1 ]]; then
    printf '%s\n' 'Using Swift Build for type-check profiling.' >&2
    export LUTTY_NATIVE_DEBUG=0
fi

cd "$lutty_root"
if [[ $mode == release ]]; then
    lutty_pin_release_toolchain
fi
lutty_lock_build
report_dir="$lutty_root/dist/build-bench/$(date -u +%Y%m%dT%H%M%SZ)-$$"
mkdir -p "$report_dir"
printf 'Build benchmark logs in %s\n' "$report_dir"
{
    git rev-parse HEAD
    /usr/bin/xcrun swift --version
    /usr/bin/xcrun --sdk macosx --show-sdk-build-version
} >"$report_dir/environment.log" 2>&1
printf 'build\tseconds\n' >"$report_dir/timings.tsv"

wait_for_load() {
    local load
    load=$(uptime)
    while ! awk -F 'load averages?: ' 'NF == 2 && $2 + 0 < 12 { ok = 1 } END { exit !ok }' <<<"$load"; do
        printf 'Waiting for the one-minute load to drop below 12. %s\n' "$load" >&2
        sleep 15
        load=$(uptime)
    done
    printf '%s\n' "$load"
}

measure() {
    local name=$1
    shift
    local log="$report_dir/$name.log"
    {
        wait_for_load
        printf '%q ' "$@"
        printf '\n'
    } >"$log"
    if ! { time -p "$@"; } >>"$log" 2>&1; then
        tail -n 35 "$log" >&2
        printf 'See %s for the build log.\n' "$log" >&2
        return 1
    fi
    if [[ $1 == lutty_swift && $2 == build &&
          ( $mode == release || ${LUTTY_NATIVE_DEBUG:-0} != 1 ) ]]; then
        # Swift Build 27.0 can switch toolchain aliases between identical
        # requests. Keep the selected alias alongside each timing.
        local build_data=".build/out/Intermediates.noindex/XCBuildData"
        local descriptions="$build_data/prior-build-descriptions.txt"
        if [[ -s $descriptions ]]; then
            local description
            description=$(tail -n 1 "$descriptions")
            local request="$build_data/$description.xcbuilddata/build-request.json"
            if [[ -f $request ]]; then
                cp "$request" "$report_dir/$name-request.json"
            fi
        fi
    fi
    awk -v name="$name" '$1 == "real" { print name "\t" $2 }' "$log" |
        tee -a "$report_dir/timings.tsv"
}

benchmark() {
    local name=$1
    shift
    local first=first
    if "$clean"; then
        measure "$name-cleanup" lutty_swift package clean
        first=clean
    fi
    measure "$name-$first" lutty_swift build -v "$@"
    measure "$name-repeat-1" lutty_swift build -v "$@"
    measure "$name-repeat-2" lutty_swift build -v "$@"
    if "$profile"; then
        measure "$name-typecheck" /usr/bin/python3 -I Scripts/profile-typecheck.py \
            "$report_dir/$name-$first.log" "$name"
    fi
}

if [[ $mode == release ]]; then
    benchmark release-arm64-app "${lutty_release_build_args[@]}" --product Lutty
    benchmark release-arm64-cli "${lutty_release_build_args[@]}" --product lutty-cli
else
    for target in LuttyFoundation LuttyCore LuttyGeneration LuttyTimeline LuttyRecord LuttyDesignSystem LuttyAppServices LuttyTimelineUI LuttyRecordCaptureUI LuttyWorkflowUI LuttyMLUI LuttyApp LuttyCLI LuttyCoreTests; do
        benchmark "$target" --target "$target"
    done
fi
