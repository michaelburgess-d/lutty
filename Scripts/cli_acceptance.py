"""Backward-compatible shim for consolidated acceptance scenarios in cli_tests."""

from __future__ import annotations

from pathlib import Path
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from cli_tests.harness import SCENARIO_REGISTRY  # noqa: E402
from cli_tests.test_acceptance import (  # noqa: E402, F401
    PRESETS,
    auto_modes_and_analysis,
    automation_library_and_run,
    automation_workflow,
    batch_file_manifest,
    batch_manifest_apple_log,
    bundled_model_inventory,
    cache_commands,
    capture_metadata_info,
    capture_metadata_order,
    copy_edits_between_items,
    crop_and_nudge,
    custom_pixel_budget,
    edit_inverse_brush_and_feather,
    edit_picture,
    edit_regional_style_layers,
    explicit_hdr_input,
    export_aspect,
    export_audio,
    export_target_photo,
    export_target_video,
    fast_play_rates,
    flat_fixture,
    format_stills,
    format_video,
    high_def_hevc,
    high_def_still_and_metadata,
    native_shot_detection,
    picture_retouch,
    poster,
    preset,
    queue_lifecycle,
    relink,
    retimed_timeline,
    rgb_frame,
    sampled_colors,
    shared_batch_recipe,
    shared_capture_analysis_cache,
    shared_selection_shortcuts,
    solid_color_fixture,
    stacked_style_strengths,
    stock_looks,
    style_formats,
    technical_lut,
    text_and_titles,
    thumbnails,
    timeline_cuts,
    tone_power,
    ui_basic_actions,
    ui_edit_gestures,
    ui_reset_ui,
    ui_shortcut_profile,
    variable_frame_step,
    whatsapp_480p,
    workflow_creative_catalog,
    workflow_frame_capture,
    workflow_marks_and_reset,
    workflow_portable_recipe,
    workflow_shortcut_profile,
    workspace_misc_contracts,
)
from cli_tests.test_storage import (  # noqa: E402, F401
    auxiliary_publications,
    queue_recovery,
    queue_staging_space,
    queue_wait_during_write,
)


def scenarios():
    """Return legacy (name, fn) pairs for consolidated acceptance and storage scenarios."""
    return [
        (spec.name, spec.fn)
        for spec in SCENARIO_REGISTRY.values()
        if spec.legacy_suite == "extension"
        and not spec.name.startswith("unify-")
        and not spec.name.startswith("recipe-fidelity-")
    ]
