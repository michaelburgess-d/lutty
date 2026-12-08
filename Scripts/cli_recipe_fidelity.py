#!/usr/bin/env python3
"""Backward-compatible shim for cli_tests.test_recipe_fidelity."""

from __future__ import annotations

from pathlib import Path
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from cli_tests.test_recipe_fidelity import (  # noqa: E402, F401
    FILM_PRESET,
    INVERT_CUBE,
    SWAP_CUBE,
    auto_frame_json,
    creative_slot_scene_exposure,
    exposure_style,
    fingerprint,
    halves,
    largest_difference,
    pixels,
    preset_library,
    preset_lut_content,
    ramp_clip,
    scenarios,
    target_crop_variants,
    workspace,
)
