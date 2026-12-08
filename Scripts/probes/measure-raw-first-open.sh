#!/usr/bin/env bash
# Measures RAW time to first image with and without the developed-RAW preview cache, and the
# first full-resolution region at 100%. Prints `raw-first-open` lines; compare `direct` (the path
# before the cache) with `cache-fill` (today's first open).
#
# Usage: Scripts/measure-raw-first-open.sh [file.ARW] [runs]
# Builds the test bundle through Scripts/test.sh, so check `uptime` first (load below about 12).
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."

file=${1:-Samples/Media/Sony-a7IV.ARW}
runs=${2:-3}
[[ -f $file ]] || { printf 'No such file: %s\n' "$file" >&2; exit 2; }
absolute="$(cd -- "$(dirname -- "$file")" && pwd)/$(basename -- "$file")"

output=$(LUTTY_RAW_FIRST_OPEN_PROBE=1 LUTTY_RAW_FIRST_OPEN_FILE="$absolute" LUTTY_RAW_FIRST_OPEN_RUNS="$runs" \
    Scripts/test.sh media --filter RawFirstOpenProbeTests 2>&1) || { printf '%s\n' "$output" >&2; exit 1; }
printf '%s\n' "$output" | grep -E '^raw-first-open' || {
    printf 'The probe printed no measurements.\n%s\n' "$output" >&2
    exit 1
}
