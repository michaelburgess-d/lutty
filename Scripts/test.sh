#!/usr/bin/env bash
set -euo pipefail

usage() {
    printf 'Usage: %s [fast|media|all] [test options...]\n' "${0##*/}"
    printf '%s\n' 'Builds and runs debug tests. Accepts test selection, runner and reporting options.'
    printf '%s\n' 'Set LUTTY_SERIAL_TESTS=1 to force a single serial pass for fast tests.'
}

tier=fast
case "${1-}" in
    fast|media|all) tier=$1; shift ;;
    -h|--help) usage; exit 0 ;;
    ""|-*) ;;
    *) usage >&2; exit 2 ;;
esac

can_split_fast=1
pass_no_parallel=1

# Only forward options that can run against the same prebuilt debug product.
# In particular do not forward a second configuration, build system or path.
validate_test_args() {
    while (( $# )); do
        case "$1" in
            --filter|--skip|-s|--specifier|--xunit-output)
                if [[ $# -lt 2 || $2 == -* ]]; then
                    printf 'Expected a value for %s.\n' "$1" >&2
                    exit 2
                fi
                can_split_fast=0
                shift
                ;;
            --attachments-path|--num-workers|--maximum-repetitions|--repeat-until)
                if [[ $# -lt 2 || $2 == -* ]]; then
                    printf 'Expected a value for %s.\n' "$1" >&2
                    exit 2
                fi
                shift
                ;;
            --filter=*|--skip=*|-s=*|--specifier=*|--xunit-output=*)
                can_split_fast=0
                ;;
            --attachments-path=*|--num-workers=*|--maximum-repetitions=*|--repeat-until=*) ;;
            --parallel|--no-parallel)
                can_split_fast=0
                pass_no_parallel=0
                ;;
            -l|--list-tests|list|last|-h|-help|--help|--version)
                can_split_fast=0
                pass_no_parallel=0
                ;;
            --enable-xctest|--disable-xctest|--enable-swift-testing|--disable-swift-testing|--debugger) ;;
            -v|--verbose|-vv|--very-verbose|-q|--quiet|--color-diagnostics|--no-color-diagnostics) ;;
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

# Suites and tests that touch AVFoundation, VideoToolbox, Core ML, ScreenCaptureKit, Vision,
# export/media pipelines, subprocesses/semaphores sensitive to cooperative-pool saturation,
# or process-global environment state (`setenv`) run serially in phase 2. Pure-CPU suites run
# in parallel in phase 1 (exact regex partition: `--skip` then `--filter`).
fast_serial_patterns=(
    BatchCullingTests
    ModelStoreTests
    ModelManifestTests
    SmartMaskTests
    RecordAVCaptureAdapterTests
    RecordLiveCaptureSync
    RecordScreenCaptureAdapterTests
    RecordCaptureWriterTests
    RecordPlanTests
    AudioInfrastructureTests
    AudioMatchProfilerTests
    AudioDeliveryMediaTests
    CameraLogDefaultsTests
    ExportPipelineTests
    ExportPublicationTests
    ExportJobOutcomeTests
    ExportSetsTests
    CarouselExportTests
    PhotoExportPresetsTests
    ReelCoverTests
    DepthEffectsTests
    RetouchBrushesTests
    StabilisationTests
    StyleControls
    EditorJobPoliciesTests
    FrameRateGeometryTests
    HDRColorTests
    HDRMediaTests
    DeliveryPolicyTests
    RetimedPictureCursorTests
    RetimedAudio
    RetimedVideo
    RetimedPlayback
    VideoDecodeRangeTests
    VideoTests
    ViewerParityTests
    ViewerPlaybackTests
    ShotDetectionTests
    ShotGradingMediaParityTests
    ShotMatchTests
    AutomationShotMatchTests
    PhotosImportTests
    RawFirstOpenProbeTests
    MediaMetadataTests
    MediaPlacesTests
    FolderAnalysisTests
    RecipeFidelityTests
    Unify
    unify
    gopass
    exportStreamStopsOnCancel
    cancellingFFmpeg
    openRouter
    generationPublication
    generationCleanup
    generatedMediaDownloads
    productionStillExport
    productionPresetEstimates
    customPNGPreservesAlpha
    textCanvasScaleIsRenderedByStillExport
    exportPreviewAtViewerSize
    complexityProbeDeadline
    autoFrame
)

IFS='|'
fast_serial_filter="(${fast_serial_patterns[*]})"
unset IFS

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export LUTTY_TEST_TIER="$tier"
# shellcheck disable=SC1091
source Scripts/build-common.sh
lutty_lock_build
if [[ ${LUTTY_NATIVE_DEBUG:-0} == 1 ]]; then
    lutty_swift build --target LuttyCoreTests
    if [[ $tier == fast && ${LUTTY_SERIAL_TESTS:-0} != 1 && $can_split_fast == 1 ]]; then
        lutty_swift test --skip-build --test-product LuttyCoreTests --parallel --skip "$fast_serial_filter" "$@"
        lutty_swift test --skip-build --test-product LuttyCoreTests --no-parallel --filter "$fast_serial_filter" "$@"
    elif [[ $pass_no_parallel == 1 ]]; then
        lutty_swift test --skip-build --test-product LuttyCoreTests --no-parallel "$@"
    else
        lutty_swift test --skip-build --test-product LuttyCoreTests "$@"
    fi
else
    for test_target in LuttyFoundationTests LuttyGenerationTests LuttyTimelineTests LuttyRecordTests LuttyCoreTests; do
        lutty_swift build --target "$test_target"
    done
    if [[ $tier == fast && ${LUTTY_SERIAL_TESTS:-0} != 1 && $can_split_fast == 1 ]]; then
        lutty_swift test --skip-build --parallel --skip "$fast_serial_filter" "$@"
        lutty_swift test --skip-build --no-parallel --filter "$fast_serial_filter" "$@"
    elif [[ $pass_no_parallel == 1 ]]; then
        lutty_swift test --skip-build --no-parallel "$@"
    else
        lutty_swift test --skip-build "$@"
    fi
fi
