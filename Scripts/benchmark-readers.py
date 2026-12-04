#!/usr/bin/env python3
"""Run four AVFoundation reader cases in parallel using an existing debug test product."""

import argparse
from collections import Counter
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]
CASES = (
    "loudnessNormalizationMeasuresAfterEQAndHandlesIsolatedPeak",
    "unifyBeatSyncFallsBackEndToEndAndStillRenders",
    "unifyBeatSyncRenderFollowsTheClickTrack",
    "unifyRendersPhotosAndLogClipsTogether",
)
TIMEOUT = 180
TERMINATION_GRACE = 5


def signal_group(process, sig):
    try:
        os.killpg(process.pid, sig)
    except ProcessLookupError:
        pass


def wait_for_tests(process):
    try:
        status = process.wait(timeout=TIMEOUT)
        return status if status >= 0 else 128 - status
    except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
        signal_group(process, signal.SIGTERM)
        try:
            process.wait(timeout=TERMINATION_GRACE)
        except subprocess.TimeoutExpired:
            pass
        finally:
            signal_group(process, signal.SIGKILL)
            process.wait()
        if isinstance(error, KeyboardInterrupt):
            return 130
        print(f"Reader probe timed out after {TIMEOUT} seconds (including lock wait).", file=sys.stderr)
        return 124


def main():
    parser = argparse.ArgumentParser(description=__doc__, epilog=(
        "First run Scripts/build.sh core-tests with the same LUTTY_NATIVE_DEBUG setting. "
        "The probe skips compilation and enforces a 180-second timeout."
    ))
    parser.add_argument("log", type=Path, help="Path to a new log file.")
    args = parser.parse_args()

    case_filter = "(" + "|".join(map(re.escape, CASES)) + ")"
    command = [
        "/bin/bash", "-euo", "pipefail", "-c",
        'source Scripts/build-common.sh; lutty_lock_build; lutty_swift test "$@"',
        "benchmark-readers", "--skip-build", "--test-product", "LuttyCoreTests",
        "--parallel", "--filter", case_filter,
    ]
    env = dict(os.environ, LUTTY_TEST_TIER="media")
    backend = "native" if env.get("LUTTY_NATIVE_DEBUG") == "1" else "Swift Build"
    try:
        with args.log.open("x") as log:
            print(f"Testing {len(CASES)} reader cases ({backend}). Log at {args.log}", flush=True)
            start = time.monotonic()
            process = subprocess.Popen(command, cwd=ROOT, env=env, stdout=log,
                                       stderr=subprocess.STDOUT, start_new_session=True)
            status = wait_for_tests(process)
    except OSError as error:
        print(error, file=sys.stderr)
        return 1

    with args.log.open(errors="replace") as log:
        report = log.read()
    test_name = r"([^\n]+?\([^\n]*\))"
    started = Counter(re.findall(rf"^◇ Test {test_name} started\.$", report, re.MULTILINE))
    passed = Counter(re.findall(rf"^✔ Test {test_name} passed after ", report, re.MULTILINE))
    expected = Counter(f"{case}()" for case in CASES)
    expected_passes = sum((passed & expected).values())
    elapsed = time.monotonic() - start
    print(f"{expected_passes}/{len(CASES)} expected cases passed in {elapsed:.1f} seconds "
          f"({sum(started.values())} test starts).")
    if started != expected or passed != expected:
        print(f"Expected one start and one pass per reader case. See {args.log}.", file=sys.stderr)
        return status or 1
    return status


if __name__ == "__main__":
    sys.exit(main())
