#!/usr/bin/env python3
"""Backward-compatible shim for Unify Automation scenarios in cli_tests.test_unify."""

from __future__ import annotations

from pathlib import Path
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from cli_tests.test_unify import (  # noqa: E402, F401
    LIFT,
    NIGHT,
    NIGHT_OPTIONS,
    automation_scenarios as scenarios,
    recipe_options_and_errors,
    step,
    ui_undo,
    workflow,
    workflow_compatibility,
    workflow_grades_and_render,
    workflow_plan_parity,
)
