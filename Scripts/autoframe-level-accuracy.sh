#!/usr/bin/env bash
# Measures Auto Frame's level accuracy at known tilts on generated scenes, one scene per process, each under its
# own deadline, and prints a summary. This is a measurement, not a test: it never fails on accuracy.
#
#   Scripts/autoframe-level-accuracy.sh [output-folder]
#
# Settings (environment):
#   LUTTY_AUTOFRAME_SCENES          comma-separated scenes (default: all nine)
#   LUTTY_AUTOFRAME_TILTS           comma-separated degrees (default: 0,0.5,-0.5,1,-2,3,5,-8,-12)
#   LUTTY_AUTOFRAME_SCENE_DEADLINE  seconds before a scene's process is killed (default: 150)
#   LUTTY_AUTOFRAME_CUES            "vision" (default) or "none" for measured lines only
#   LUTTY_AUTOFRAME_TOLERANCE       accuracy target in degrees (default: 0.3)
#
# Follows AGENTS.md: the shared .build folder, the shared flag set, a load check, and serial runs.
set -uo pipefail
cd "$(dirname "$0")/.."

OUT=${1:-dist/autoframe-level/$(date -u +%Y%m%dT%H%M%SZ)}
SCENES=${LUTTY_AUTOFRAME_SCENES:-horizon,hazyHorizon,lowHorizon,lake,building,interior,portrait,texture,stripes}
TILTS=${LUTTY_AUTOFRAME_TILTS:-0,0.5,-0.5,1,-2,3,5,-8,-12}
DEADLINE=${LUTTY_AUTOFRAME_SCENE_DEADLINE:-150}
CUES=${LUTTY_AUTOFRAME_CUES:-vision}
TOLERANCE=${LUTTY_AUTOFRAME_TOLERANCE:-0.3}
BUILD_DEADLINE=${LUTTY_AUTOFRAME_BUILD_DEADLINE:-900}
mkdir -p "$OUT"

load=$(sysctl -n vm.loadavg | awk '{print int($2)}')
if [ "$load" -ge 12 ]; then
    echo "Load average is $load. Wait until it is below 12 (AGENTS.md)." >&2
    exit 2
fi

# Runs a command, and stops it and its children after a number of seconds. Returns 124 on timeout.
run_with_deadline() {
    python3 -I - "$@" <<'TIMER'
import os, signal, subprocess, sys
child = subprocess.Popen(sys.argv[2:], start_new_session=True)
try:
    status = child.wait(timeout=float(sys.argv[1]))
except (subprocess.TimeoutExpired, KeyboardInterrupt) as exc:
    os.killpg(child.pid, signal.SIGKILL)
    child.wait()
    sys.exit(124 if isinstance(exc, subprocess.TimeoutExpired) else 130)
sys.exit(status)
TIMER
}

# Build once. With LUTTY_AUTOFRAME_LEVEL unset the measurement is skipped, so this only builds and discovers it.
echo "Building tests (deadline ${BUILD_DEADLINE} s)…"
run_with_deadline "$BUILD_DEADLINE" Scripts/build.sh core-tests > "$OUT/build.log" 2>&1
status=$?
if [ "$status" -ne 0 ]; then
    echo "The test build failed or timed out (status $status). See $OUT/build.log." >&2
    exit "$status"
fi

incomplete=0
for scene in ${SCENES//,/ }; do
    started=$(date +%s)
    LUTTY_TEST_TIER=all LUTTY_AUTOFRAME_LEVEL="$OUT/$scene.tsv" LUTTY_AUTOFRAME_ONLY="$scene" \
    LUTTY_AUTOFRAME_TILTS="$TILTS" LUTTY_AUTOFRAME_CUES="$CUES" LUTTY_AUTOFRAME_LIMIT=$((DEADLINE > 40 ? DEADLINE - 30 : 10)) \
        run_with_deadline "$DEADLINE" Scripts/test.sh media --filter autoFrameLevelAccuracy > "$OUT/$scene.log" 2>&1
    status=$?
    elapsed=$(( $(date +%s) - started ))
    if [ "$status" -ne 0 ] || [ ! -s "$OUT/$scene.tsv" ]; then incomplete=1; fi
    if [ "$status" -eq 124 ]; then
        echo "$scene: killed at the ${DEADLINE} s deadline" | tee -a "$OUT/runs.txt"
    elif [ ! -s "$OUT/$scene.tsv" ]; then
        echo "$scene: no rows (status $status); see $OUT/$scene.log" | tee -a "$OUT/runs.txt"
    else
        echo "$scene: ${elapsed} s (status $status)" | tee -a "$OUT/runs.txt"
    fi
done

python3 -I - "$OUT" "$TOLERANCE" "$CUES" <<'PY'
import json, math, pathlib, statistics, sys

folder, tolerance, cues = pathlib.Path(sys.argv[1]), float(sys.argv[2]), sys.argv[3]
directionless = {"texture", "stripes"}
rows, stopped = [], []
for path in sorted(folder.glob("*.tsv")):
    lines = path.read_text().splitlines()
    for line in lines[1:]:
        if line.startswith("#"):
            stopped.append(path.stem)
            continue
        scene, tilt, suggested, error, outcome, ms, summary = line.split("\t", 6)
        rows.append(dict(scene=scene, tilt=float(tilt), suggested=float(suggested), error=float(error),
                         outcome=outcome, ms=float(ms), summary=summary))

def summarise(group):
    detected = [r for r in group if r["outcome"] in ("levelled", "claimedLevel")]
    errors = [abs(r["error"]) for r in detected if not math.isnan(r["error"])]
    return {
        "analyses": len(group),
        "detections": len(detected),
        "abstentions": sum(r["outcome"] == "abstained" for r in group),
        "meanAbsError": round(statistics.fmean(errors), 3) if errors else None,
        "maxAbsError": round(max(errors), 3) if errors else None,
        "withinTolerance": sum(e <= tolerance for e in errors),
        "within0.5": sum(e <= 0.5 for e in errors),
        "beyondTolerance": [(r["tilt"], round(r["error"], 2)) for r in detected if abs(r["error"]) > tolerance],
        "medianMs": round(statistics.median(r["ms"] for r in group)) if group else None,
        "maxMs": round(max(r["ms"] for r in group)) if group else None,
    }

report = {"cues": cues, "tolerance": tolerance, "scenes": {}, "stoppedEarly": stopped}
print(f"\nAuto Frame level accuracy ({cues} cues), target ±{tolerance}°")
print(f"{'scene':<12} {'n':>3} {'det':>4} {'abst':>4} {'mean|e|':>8} {'max|e|':>7} {'≤tol':>5} {'≤0.5':>5} {'med ms':>7}")
for scene in sorted({r["scene"] for r in rows}):
    stats = summarise([r for r in rows if r["scene"] == scene])
    report["scenes"][scene] = stats
    fmt = lambda v: "—" if v is None else v
    print(f"{scene:<12} {stats['analyses']:>3} {stats['detections']:>4} {stats['abstentions']:>4} {fmt(stats['meanAbsError']):>8} "
          f"{fmt(stats['maxAbsError']):>7} {stats['withinTolerance']:>5} {stats['within0.5']:>5} {fmt(stats['medianMs']):>7}")
lined = [r for r in rows if r["scene"] not in directionless]
report["overall"] = summarise(lined)
# A directionless scene has no true level, so any correction there is a false one.
false_corrections = [(r["scene"], r["tilt"], r["suggested"]) for r in rows
                     if r["scene"] in directionless and r["outcome"] == "levelled"]
# On an upright scene, a correction of 0.3° or more is a false one too.
false_corrections += [(r["scene"], r["tilt"], r["suggested"]) for r in rows
                      if r["scene"] not in directionless and r["tilt"] == 0 and r["outcome"] == "levelled"
                      and abs(r["suggested"]) >= tolerance]
report["falseCorrections"] = false_corrections
overall = report["overall"]
print(f"\nScenes with a reference line: {overall['detections']} detections in {overall['analyses']} analyses, "
      f"{overall['abstentions']} abstentions, mean |error| {overall['meanAbsError']}°, max {overall['maxAbsError']}°, "
      f"{overall['withinTolerance']} within ±{tolerance}°.")
print(f"False corrections (directionless scenes, or upright scenes moved ≥{tolerance}°): {len(false_corrections)}")
for item in false_corrections:
    print(f"  {item[0]} at tilt {item[1]:g}: straighten {item[2]:+.2f}°")
if stopped:
    print(f"Stopped early at the internal limit: {', '.join(stopped)}")
(folder / "summary.json").write_text(json.dumps(report, indent=2) + "\n")
print(f"\nRows: {folder}/*.tsv  Summary: {folder}/summary.json")
PY

exit "$incomplete"
