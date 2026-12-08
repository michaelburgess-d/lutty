"""Backward-compatible shim for cli_tests.test_storage."""

from __future__ import annotations

from pathlib import Path
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from cli_tests.test_storage import (  # noqa: E402, F401
    auxiliary_publications,
    fault,
    fault_library,
    fixture,
    hold_lock,
    queue_recovery,
    queue_staging_space,
    queue_wait_during_write,
    state,
    worker,
)
