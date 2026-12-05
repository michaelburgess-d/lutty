#!/usr/bin/env python3
"""Driver for Plan 80 Stage 0 Composite playback spike (Route A vs Route B).

Runs the env-gated Swift Testing harness `CompositePlaybackSpikeTests` under a
strict overall timeout (default 90 s), kills the entire process group if it
overruns, and prints both the structured JSON report and a human-readable
pass/fail table.

Usage:
    Scripts/composite_playback.py
    Scripts/composite_playback.py --bundled
    Scripts/composite_playback.py --json-out /tmp/spike-run1.json
"""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time


REPO_ROOT = Path(__file__).resolve().parent.parent


def detect_native_debug_default(env: dict[str, str]) -> None:
    if "LUTTY_NATIVE_DEBUG" in env:
        return
    marker = REPO_ROOT / ".build" / ".buildSystem_debug"
    if marker.is_file():
        try:
            if marker.read_text(encoding="utf-8").strip() == "native":
                env["LUTTY_NATIVE_DEBUG"] = "1"
        except OSError:
            pass


def fmt_opt(value: float | None, fmt: str = "{:.2f}") -> str:
    if value is None:
        return "n/a"
    return fmt.format(value)


def render_table(report: dict) -> str:
    host = report.get("host", {})
    load_before = host.get("loadBefore", [0, 0, 0])
    load_after = host.get("loadAfter", [0, 0, 0])
    lines = [
        "=== Plan 80 Stage 0 Composite Playback Spike ===",
        (
            f"Host: {host.get('model', 'unknown')} | "
            f"{host.get('cpuCores', '?')} cores | "
            f"{host.get('memoryGB', '?')} GB RAM | "
            f"{host.get('osVersion', '')}"
        ),
        (
            f"Load (1/5/15m): before={load_before} after={load_after} | "
            f"media={report.get('mediaMode')} | "
            f"fixtures={report.get('fixtureGenerationMs', 0):.0f} ms | "
            f"total={report.get('totalElapsedSeconds', 0):.2f} s"
        ),
        "",
        (
            f"{'Route':<6} {'Cell':<14} {'FPS':>6} {'Drop%':>6} "
            f"{'CPU mean/p95':>14} {'GPU mean/p95':>15} "
            f"{'Switch mean/p95':>17} {'Obs':>5} {'SkewMax':>8} {'Result':<16}"
        ),
        "-" * 116,
    ]

    for c in report.get("cells", []):
        cpu_str = f"{c['cpuMeanPct']:.1f}/{c['cpuP95Pct']:.1f}%"
        gpu_str = f"{fmt_opt(c.get('gpuMeanMs'))}/{fmt_opt(c.get('gpuP95Ms'))}ms"
        sw_str = f"{fmt_opt(c.get('switchMeanMs'), '{:.1f}')}/{fmt_opt(c.get('switchP95Ms'), '{:.1f}')}ms"
        obs_str = f"{c['switchesObserved']}/{c['switchesExpected']}"
        skew_str = f"{c['syncSkewMaxMs']:.2f}ms"
        if c.get("pass"):
            status = "PASS"
        else:
            reasons = []
            if c.get("timedOut"):
                reasons.append("timeout")
            if c.get("error"):
                reasons.append("err")
            if not c.get("passFpsAndDrops"):
                reasons.append("fps/drop")
            if not c.get("passSwitchLatency"):
                reasons.append("switch")
            if not c.get("passSyncSkew"):
                reasons.append("skew")
            status = "FAIL(" + ",".join(reasons) + ")"
        lines.append(
            f"{c['route']:<6} {c['cell']:<14} {c['effectiveFps']:>6.2f} {c['droppedPct']:>5.2f}% "
            f"{cpu_str:>14} {gpu_str:>15} {sw_str:>17} {obs_str:>5} {skew_str:>8} {status:<16}"
        )
        if c.get("switchLatenciesMs"):
            per_sw = ", ".join(f"{v:.1f}" for v in c["switchLatenciesMs"])
            assign = c.get("switchAssignMs") or []
            assign_note = (
                f" (videoComposition assign ms: {', '.join(f'{v:.1f}' for v in assign)})"
                if assign
                else ""
            )
            lines.append(f"       switches ms: [{per_sw}]{assign_note}")
        if c.get("error"):
            lines.append(f"       error: {c['error']}")

    p = report.get("parity", {})
    lines.extend(
        [
            "",
            "--- Preview vs Offline Export Parity (1080p, presenter, t=1.0s) ---",
            (
                f"Pre-encode RGB8 delta:  mean={p.get('preEncodeMeanRGB8Delta', -1):.4f} "
                f"max={p.get('preEncodeMaxRGB8Delta', -1)} "
                f"(threshold: 0) -> {'PASS' if p.get('passPreEncode') else 'FAIL'}"
            ),
            (
                f"Post-encode full delta: mean={p.get('postEncodeFullMeanRGB8Delta', -1):.4f} "
                f"max={p.get('postEncodeFullMaxRGB8Delta', -1)} "
                f"(threshold: mean <= 2.0) -> {'PASS' if p.get('passPostEncode') else 'FAIL'}"
            ),
            (
                f"Post-encode probes:     mean={p.get('postEncodeProbesMeanRGB8Delta', -1):.4f} "
                f"max={p.get('postEncodeProbesMaxRGB8Delta', -1)} | "
                f"previewPTS={p.get('previewPTS')} exportPTS={p.get('exportPTS')}"
            ),
            "",
            "Thresholds: 1080p30 >= 29 fps & <= 2% drop | 4K30 >= 28 fps & <= 5% drop | "
            "Switch p95 <= 33 ms | Skew <= 33 ms | Parity pre=0, post mean<=2.0",
        ]
    )
    return "\n".join(lines)


def kill_process_group(proc: subprocess.Popen) -> None:
    try:
        pgid = os.getpgid(proc.pid)
        os.killpg(pgid, signal.SIGTERM)
        try:
            proc.wait(timeout=3.0)
        except subprocess.TimeoutExpired:
            os.killpg(pgid, signal.SIGKILL)
            proc.wait(timeout=2.0)
    except ProcessLookupError:
        pass


def main() -> int:
    parser = argparse.ArgumentParser(description="Run Plan 80 Stage 0 Composite playback spike.")
    parser.add_argument("--bundled", action="store_true", help="Use Samples/Extra clips instead of generated fixtures.")
    parser.add_argument("--media-dir", type=str, default=None, help="Directory to write or reuse fixtures.")
    parser.add_argument("--keep-fixtures", action="store_true", help="Keep generated synthetic fixtures on disk.")
    parser.add_argument("--timeout", type=float, default=90.0, help="Hard wall-clock timeout in seconds (default: 90).")
    parser.add_argument("--json-out", type=str, default=None, help="Optional path to write pretty JSON report.")
    parser.add_argument("--table-only", action="store_true", help="Omit raw JSON block from stdout.")
    args = parser.parse_args()

    env = os.environ.copy()
    detect_native_debug_default(env)
    env["LUTTY_COMPOSITE_SPIKE"] = "1"
    if args.bundled:
        env["LUTTY_COMPOSITE_SPIKE_BUNDLED"] = "1"
    if args.media_dir:
        env["LUTTY_COMPOSITE_SPIKE_MEDIA_DIR"] = str(Path(args.media_dir).resolve())
    if args.keep_fixtures:
        env["LUTTY_COMPOSITE_SPIKE_KEEP"] = "1"

    with tempfile.NamedTemporaryFile(prefix="lutty-composite-spike-", suffix=".json", delete=False) as tf:
        temp_json = Path(tf.name)
    env["LUTTY_COMPOSITE_SPIKE_OUT"] = str(temp_json)

    cmd = [
        str(REPO_ROOT / "Scripts" / "test.sh"),
        "media",
        "--filter",
        "CompositePlaybackSpike",
    ]

    started = time.monotonic()
    proc = subprocess.Popen(
        cmd,
        cwd=str(REPO_ROOT),
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        start_new_session=True,
    )

    try:
        stdout, _ = proc.communicate(timeout=args.timeout)
    except subprocess.TimeoutExpired:
        kill_process_group(proc)
        print(
            f"ERROR: Composite playback spike exceeded hard timeout of {args.timeout:.1f}s and was killed.",
            file=sys.stderr,
        )
        try:
            temp_json.unlink(missing_ok=True)
        except OSError:
            pass
        return 124

    wall_elapsed = time.monotonic() - started
    report = None
    if temp_json.is_file() and temp_json.stat().st_size > 0:
        try:
            report = json.loads(temp_json.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            report = None

    if report is None:
        for line in stdout.splitlines():
            if line.startswith("COMPOSITE_SPIKE_JSON:"):
                report = json.loads(line.split("COMPOSITE_SPIKE_JSON:", 1)[1])
                break

    try:
        temp_json.unlink(missing_ok=True)
    except OSError:
        pass

    if report is None:
        print(f"ERROR: Spike exited with code {proc.returncode} after {wall_elapsed:.1f}s without JSON output.", file=sys.stderr)
        print(stdout, file=sys.stderr)
        return proc.returncode or 1

    if args.json_out:
        out_path = Path(args.json_out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        out_path.write_text(json.dumps(report, indent=2, sort_keys=True) + "\n", encoding="utf-8")

    if not args.table_only:
        print(json.dumps(report, indent=2, sort_keys=True))
        print()
    print(render_table(report))
    return proc.returncode


if __name__ == "__main__":
    raise SystemExit(main())
