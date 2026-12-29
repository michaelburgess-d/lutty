"""Modular CLI black-box test suite for Lutty with declarative @scenario metadata."""

from __future__ import annotations

from .fixtures import (
    cached_apple_log_clips,
    cached_depth_aux_jpeg,
    cached_fault_library,
    cached_unify_media,
    copy_unify_media,
    decode_rgba_pixels,
    dms_rationals,
    encode_png_bytes,
    image_size,
    inspect_still_metadata,
    make_noisy_jpeg,
    make_video,
    tiny_png,
    write_alpha_cutout_ring_png,
    write_click_track_wav,
    write_jpeg_with_camera,
    write_jpeg_with_exif,
    write_jpeg_with_gps,
    write_png,
    write_solid_gray_png,
    write_solid_png,
    write_solid_rgba_png,
    write_tone_wav,
)
from .harness import (
    CHART,
    CLI,
    COOL,
    NEEDS_FFMPEG_SCENARIOS,
    NO_FFMPEG_TOOLS_SCENARIOS,
    NO_SAMPLES_SCENARIOS,
    PHOTO,
    ROOT,
    SAMPLES,
    SCENARIO_REGISTRY,
    VALID_TIERS,
    WARM,
    Pending,
    ScenarioSpec,
    build_cli,
    digest,
    ffprobe_movie,
    get_scenarios,
    probe,
    refresh_dependency_sets,
    register_scenario,
    run_scenarios,
    scenario,
    setup,
    visual,
)
# Import all scenario modules so their @scenario decorators populate SCENARIO_REGISTRY.
from . import test_acceptance  # noqa: F401
from . import test_recipe_fidelity  # noqa: F401
from . import test_storage  # noqa: F401
from . import test_unify  # noqa: F401
from .test_automation_gen import (
    automation_enhance,
    automation_moments,
    automation_workflow_graph,
    cleanup_quotes,
    generation_contract,
    preview_and_tutorial,
)
from .test_camera import (
    camera_capture,
    camera_card_and_looks,
    camera_desk,
    camera_receive,
    camera_settings,
    draft_prepare,
    photos_and_iphone,
)
from .test_clips import clip_replacements, clips
from .test_collections import collections
from .test_contract import (
    cli_parity,
    command_palette,
    contract,
    hardening,
    models_store,
    settings,
    updates_cli,
)
from .test_frames import frames_delivery, frames_help
from .test_export import (
    export_course,
    export_inspect,
    bundled_examples,
    export_quick,
    export_sets,
    exports,
    instagram_carousel,
    instagram_grid_cover_notes,
    instagram_workflow,
    photo_export_presets,
)
from .test_grading import (
    adjustment_brushes,
    batch_apply,
    crop_geometry_history,
    depth_effects,
    grade_and_view,
    history_compound,
    one_press_enhance,
    personal_auto_camera_tags,
    personal_auto_preferences,
    retouch_brushes,
    shot_match,
    smart_masks,
    stabilization,
    text_tokens,
)
from .test_media import (
    analyse_on_open,
    camera_stars,
    concurrent,
    cull,
    custom_layout,
    media,
    media_missing,
    media_places,
    media_preview_layout,
    media_versions,
)
from .test_project import (
    draft_shoot_replay, drafts_lifecycle, project_lifecycle, project_relink_folder,
    spatial_sample_room, spatial_session_replay, spatial_video_replay,
)
from .test_record_composite import (
    composite_cli,
    composite_regions_cli,
    record_cli,
    record_layout_studio_cli,
    record_tray_integration,
    stream_cli,
)
from .test_timeline_audio import (
    audio_editing,
    audio_match,
    auto_moments,
    manual_moments,
    nle_timeline,
    speed_ramps_conform,
    transport,
)

refresh_dependency_sets()

PROTOTYPE = [
    contract, frames_help, frames_delivery, collections, clips, clip_replacements, media, concurrent, grade_and_view, batch_apply, transport, exports, bundled_examples,
    generation_contract, audio_editing, audio_match, shot_match, preview_and_tutorial, media_preview_layout,
    custom_layout, cleanup_quotes, hardening, command_palette, analyse_on_open, manual_moments,
    automation_moments, auto_moments, speed_ramps_conform, one_press_enhance, personal_auto_preferences,
    personal_auto_camera_tags, automation_enhance, automation_workflow_graph, crop_geometry_history,
    history_compound, media_places, media_versions, cli_parity, export_quick, export_sets,
    photo_export_presets, cull, camera_stars, record_cli, record_tray_integration, composite_cli, composite_regions_cli,
    record_layout_studio_cli, stream_cli, models_store, text_tokens, smart_masks, depth_effects, settings,
    instagram_workflow, instagram_carousel, instagram_grid_cover_notes, adjustment_brushes, updates_cli,
    media_missing, stabilization, retouch_brushes, nle_timeline, project_lifecycle, project_relink_folder, drafts_lifecycle, draft_shoot_replay,
    spatial_sample_room, spatial_session_replay, spatial_video_replay,
]

__all__ = [
    "CHART", "CLI", "COOL", "NEEDS_FFMPEG_SCENARIOS", "NO_FFMPEG_TOOLS_SCENARIOS",
    "NO_SAMPLES_SCENARIOS", "PHOTO", "PROTOTYPE", "ROOT", "SAMPLES", "SCENARIO_REGISTRY",
    "VALID_TIERS", "WARM", "Pending", "ScenarioSpec", "build_cli", "cached_apple_log_clips",
    "cached_depth_aux_jpeg", "cached_fault_library", "cached_unify_media", "copy_unify_media",
    "decode_rgba_pixels", "digest", "dms_rationals", "encode_png_bytes", "ffprobe_movie",
    "get_scenarios", "image_size", "inspect_still_metadata", "make_noisy_jpeg", "make_video",
    "probe", "refresh_dependency_sets", "register_scenario", "run_scenarios", "scenario",
    "setup", "tiny_png", "visual", "write_alpha_cutout_ring_png", "write_click_track_wav",
    "write_jpeg_with_camera", "write_jpeg_with_exif", "write_jpeg_with_gps",
    "write_png", "write_solid_gray_png", "write_solid_png",
    "write_solid_rgba_png", "write_tone_wav",
    *(fn.__name__ for fn in PROTOTYPE),
]
