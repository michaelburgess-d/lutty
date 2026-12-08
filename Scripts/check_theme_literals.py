#!/usr/bin/env python3
"""Backward-compatible shim delegating to `lutty_dev.checks.theme_literals`."""
from __future__ import annotations

import pathlib
import sys

_SCRIPTS_DIR = str(pathlib.Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from lutty_dev.checks.theme_literals import *  # noqa: E402, F401, F403
from lutty_dev.checks.theme_literals import main  # noqa: E402

if __name__ == "__main__":
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(0)
