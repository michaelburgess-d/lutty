#!/usr/bin/env python3
"""Black-box tests for the versioned Lutty command contract."""

from __future__ import annotations

import argparse
from pathlib import Path
import shutil
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from cli_tests import (  # noqa: E402, F401
    CHART,
    CLI,
    COOL,
    NEEDS_FFMPEG_SCENARIOS,
    NO_FFMPEG_TOOLS_SCENARIOS,
    NO_SAMPLES_SCENARIOS,
    PHOTO,
    PROTOTYPE,
    ROOT,
    SAMPLES,
    SCENARIO_REGISTRY,
    VALID_TIERS,
    WARM,
    Pending,
    ScenarioSpec,
    adjustment_brushes,
    analyse_on_open,
    audio_editing,
    audio_match,
    auto_moments,
    automation_enhance,
    automation_moments,
    automation_workflow_graph,
    batch_apply,
    build_cli,
    bundled_examples,
    camera_stars,
    cleanup_quotes,
    cli_parity,
    command_palette,
    composite_cli,
    composite_regions_cli,
    concurrent,
    contract,
    crop_geometry_history,
    cull,
    custom_layout,
    decode_rgba_pixels,
    depth_effects,
    digest,
    drafts_lifecycle,
    export_inspect,
    export_quick,
    export_sets,
    exports,
    ffprobe_movie,
    generation_contract,
    get_scenarios,
    grade_and_view,
    hardening,
    history_compound,
    instagram_carousel,
    instagram_grid_cover_notes,
    instagram_workflow,
    make_video,
    manual_moments,
    media,
    media_missing,
    media_places,
    media_preview_layout,
    media_versions,
    models_store,
    nle_timeline,
    one_press_enhance,
    personal_auto_camera_tags,
    personal_auto_preferences,
    photo_export_presets,
    preview_and_tutorial,
    probe,
    project_lifecycle,
    record_cli,
    record_layout_studio_cli,
    record_tray_integration,
    retouch_brushes,
    run_scenarios,
    settings,
    setup,
    shot_match,
    smart_masks,
    speed_ramps_conform,
    stabilization,
    stream_cli,
    text_tokens,
    tiny_png,
    transport,
    updates_cli,
    visual,
    write_jpeg_with_camera,
    write_jpeg_with_exif,
    write_jpeg_with_gps,
    write_png,
    write_solid_png,
    write_tone_wav,
)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--tier",
        choices=VALID_TIERS,
        default=None,
        help="Scenario tier to run: smoke (<15s, no Samples/ffmpeg), full (all headless), or visual (GUI, serial).",
    )
    parser.add_argument(
        "--suite",
        choices=("prototype", "full", "visual"),
        default=None,
        help="Legacy suite selector (use --tier smoke|full|visual instead).",
    )
    parser.add_argument(
        "--with-ui",
        action="store_true",
        help="Include the native GUI visual tests in the full tier/suite. Forces --jobs 1.",
    )
    parser.add_argument("--match", help="Run scenarios whose name matches this regex.")
    parser.add_argument("--cli", type=Path, help="Path to lutty-cli binary (built on demand if omitted).")
    parser.add_argument("--app", type=Path, default=ROOT / "dist/Lutty.app")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/cli-visual")
    parser.add_argument(
        "--jobs",
        type=int,
        default=None,
        help="Number of parallel scenarios (default: 4 for smoke/full/prototype; 1 for visual or --with-ui).",
    )
    parser.add_argument(
        "--list",
        action="store_true",
        dest="list_only",
        help="List selected scenarios with their tier and dependency metadata without executing them.",
    )
    parser.add_argument(
        "--keep-temp",
        action="store_true",
        help="Keep per-scenario temporary directories on disk and print their paths.",
    )
    return parser


def _format_scenario_row(spec: ScenarioSpec) -> str:
    return (
        f"{spec.name:<44} "
        f"tier={spec.tier:<6} "
        f"needs_samples={str(spec.needs_samples):<5} "
        f"needs_extra={str(spec.needs_extra_samples):<5} "
        f"needs_ffmpeg={str(spec.needs_ffmpeg):<5} "
        f"needs_ffprobe={str(spec.needs_ffprobe):<5} "
        f"serial={str(spec.serial):<5}"
    )


def main(argv=None) -> int:
    parser = build_parser()
    options = parser.parse_args(argv)
    if options.tier is not None and options.suite is not None:
        parser.error("Pass either --tier or --suite, not both.")
    if options.jobs is not None and options.jobs < 1:
        parser.error("--jobs must be >= 1.")

    tier = options.tier
    suite = options.suite
    if tier is None and suite is None:
        # A named scenario may live in any tier.
        tier = "full" if options.match else "smoke"

    selected = get_scenarios(tier=tier, suite=suite, match=options.match, with_ui=options.with_ui)
    if not selected:
        parser.error("No test scenarios matched.")

    if options.list_only:
        for spec in selected:
            print(_format_scenario_row(spec))
        print(f"Total: {len(selected)} scenarios")
        return 0

    if not PHOTO.is_file() and any(spec.needs_samples for spec in selected):
        parser.error("Run Scripts/samples/fetch-samples.sh to download and verify the CC0 RAW fixture.")
    if any(spec.needs_extra_samples for spec in selected) and not (SAMPLES / "Extra").is_dir():
        parser.error("Run Scripts/fetch-extra-samples.sh to download the extra media fixtures.")
    needs_ffmpeg = any(spec.needs_ffmpeg for spec in selected)
    needs_ffprobe = any(spec.needs_any_ffmpeg_tool for spec in selected)
    if (needs_ffprobe and not shutil.which("ffprobe")) or (needs_ffmpeg and not shutil.which("ffmpeg")):
        parser.error("Install ffprobe and FFmpeg to inspect outputs and generate the required fixtures.")

    if options.cli is None:
        options.cli = build_cli()

    is_visual_run = (
        tier == "visual"
        or suite == "visual"
        or options.with_ui
        or any(spec.tier == "visual" for spec in selected)
    )
    if is_visual_run:
        jobs = 1
    else:
        jobs = options.jobs if options.jobs is not None else 4

    _, pending, failures = run_scenarios(
        selected,
        options.cli,
        jobs=jobs,
        output_dir=options.output,
        keep_temp=options.keep_temp,
        app_path=options.app,
    )
    return 1 if failures or pending else 0


if __name__ == "__main__":
    sys.exit(main())
