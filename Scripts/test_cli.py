#!/usr/bin/env python3
"""Black-box tests for the versioned Lutty command contract."""

import argparse
from pathlib import Path
import re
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
    WARM,
    Pending,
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
    export_quick,
    export_sets,
    exports,
    ffprobe_movie,
    generation_contract,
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


def build_parser():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", choices=("prototype", "full", "visual"), default="prototype")
    parser.add_argument(
        "--with-ui",
        action="store_true",
        help="Include the native GUI tests in the full suite. Opens app windows.",
    )
    parser.add_argument("--match", help="Run scenarios whose name contains this string.")
    parser.add_argument("--cli", type=Path)
    parser.add_argument("--app", type=Path, default=ROOT / "dist/Lutty.app")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/cli-visual")
    parser.add_argument(
        "--jobs",
        type=int,
        default=1,
        help="Number of isolated scenarios to run concurrently (default: 1; forced to 1 with --with-ui or --suite visual).",
    )
    return parser


def main(argv=None):
    parser = build_parser()
    options = parser.parse_args(argv)
    if options.jobs < 1:
        parser.error("--jobs must be >= 1.")
    if options.cli is None:
        options.cli = build_cli()

    cases = [(case.__name__, case) for case in PROTOTYPE]
    if options.suite == "full":
        from cli_acceptance import scenarios
        from cli_unify import scenarios as unify_scenarios
        from cli_unify_automation import scenarios as unify_automation_scenarios
        from cli_recipe_fidelity import scenarios as recipe_fidelity_scenarios

        cases += scenarios() + unify_scenarios() + unify_automation_scenarios() + recipe_fidelity_scenarios()
        if options.with_ui:
            cases.append(("visual", lambda cli, root: visual(cli, root, options.app.resolve())))
    if options.suite == "visual":
        cases = [("visual", lambda cli, root: visual(cli, root, options.app.resolve()))]

    if options.match:
        pattern = re.compile(options.match)
        cases = [(name, case) for name, case in cases if pattern.search(name)]
        if not cases:
            parser.error("No test scenarios matched.")

    if not PHOTO.is_file() and any(name not in NO_SAMPLES_SCENARIOS for name, _ in cases):
        parser.error("Run Scripts/fetch-samples.sh to download and verify the CC0 RAW fixture.")
    needs_ffprobe = any(name not in NO_FFMPEG_TOOLS_SCENARIOS for name, _ in cases)
    needs_ffmpeg = options.suite == "full" or any(name in NEEDS_FFMPEG_SCENARIOS for name, _ in cases)
    if (needs_ffprobe and not shutil.which("ffprobe")) or (needs_ffmpeg and not shutil.which("ffmpeg")):
        parser.error("Install ffprobe and FFmpeg to inspect outputs and generate the required fixtures.")

    jobs = 1 if (options.with_ui or options.suite == "visual" or any(name == "visual" for name, _ in cases)) else options.jobs
    _, pending, failures = run_scenarios(cases, options.cli, jobs=jobs, output_dir=options.output)
    return 1 if failures or pending else 0


if __name__ == "__main__":
    sys.exit(main())
