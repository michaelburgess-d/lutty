#!/usr/bin/env bash
# Runs the env-gated Batch Culling numerical metrics probe (CullMetricsProbeTests) and prints its calibrated tables.
#
#   Scripts/cull-metrics-probe.sh
#
# Settings (environment):
#   LUTTY_NATIVE_DEBUG              1 (default) for stable incremental debug builds on CLT 27.0 (AGENTS.md)
#   LUTTY_CULL_PROBE_DEADLINE       seconds before the probe run is killed (default: 300)
#
# Follows AGENTS.md: the shared .build folder, the shared flag set, a load check, and serial runs.
set -uo pipefail
cd "$(dirname "$0")/.."

export LUTTY_NATIVE_DEBUG=${LUTTY_NATIVE_DEBUG:-1}
DEADLINE=${LUTTY_CULL_PROBE_DEADLINE:-300}

load=$(sysctl -n vm.loadavg | awk '{print int($2)}')
if [ "$load" -ge 12 ]; then
    echo "Load average is $load. Wait until it is below 12 (AGENTS.md)." >&2
    exit 2
fi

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

LUTTY_CULL_METRICS_PROBE=1 LUTTY_NATIVE_DEBUG="$LUTTY_NATIVE_DEBUG" \
    run_with_deadline "$DEADLINE" Scripts/test.sh fast --filter CullMetricsProbeTests
status=$?
if [ "$status" -eq 124 ]; then
    echo "Cull metrics probe timed out after ${DEADLINE} s." >&2
fi
exit "$status"
