#!/usr/bin/env python3
"""Backward-compatible shim for cli_tests.test_unify and the `fixture` subcommand.

Build the parity fixture and record its exact commands and results with:

    python3 Scripts/cli_unify.py fixture DIRECTORY [--cli PATH]
"""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import sys

_SCRIPTS_DIR = str(Path(__file__).resolve().parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from cli_tests.harness import ROOT  # noqa: E402
from cli_tests.test_unify import (  # noqa: E402, F401
    OPTIONS,
    ORDER,
    STYLES,
    beat_sync,
    build_parity_fixture as fixture,
    cancel,
    cancel_during_analysis,
    cancel_during_tag_read,
    check_movie,
    click_track,
    decode_frames,
    ffmpeg,
    ffprobe_movie,
    frame,
    invalid_options,
    media,
    named_preparation_inputs,
    plan_order_and_options,
    rgb,
    run_with_audio,
    save_grades,
    saved_grades,
    scenarios,
    styles,
)


def main(argv=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("action", choices=["fixture"])
    parser.add_argument("directory", type=Path)
    parser.add_argument("--cli", type=Path)
    options = parser.parse_args(argv)
    binary = options.cli
    if binary is None:
        binary = Path(subprocess.check_output(
            [ROOT / "Scripts/build.sh", "cli", "--print-bin-path"], cwd=ROOT, text=True
        ).rstrip("\n"))
    fixture(options.directory, binary.resolve())
    return 0


if __name__ == "__main__":
    sys.exit(main())
