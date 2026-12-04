#!/usr/bin/env python3
"""Compare uncached, cold-cache and warm-cache native shot detection."""

import argparse
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import tempfile
import time


def scan(cli, path, cache, *, cached):
    command = ["/usr/bin/time", "-l", str(cli), "shots", "detect", str(path)]
    if not cached:
        command.append("--no-cache")
    env = dict(os.environ, LUTTY_ANALYSIS_CACHE_DIR=str(cache))
    start = time.perf_counter()
    process = subprocess.run(command, env=env, text=True, capture_output=True, timeout=135, check=True)
    elapsed = time.perf_counter() - start
    rss = re.search(r"^\s*(\d+)\s+maximum resident set size$", process.stderr, re.MULTILINE)
    return json.loads(process.stdout)["result"], elapsed, int(rss[1]) if rss else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cli", required=True, type=Path)
    parser.add_argument("--runs", type=int, default=3)
    parser.add_argument("sources", type=Path, nargs="+")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    with tempfile.TemporaryDirectory(prefix="lutty-shot-benchmark-") as directory:
        for index, source in enumerate(args.sources):
            cache = Path(directory) / str(index)
            uncached = [scan(args.cli.resolve(), source, cache, cached=False) for _ in range(args.runs)]
            cold = scan(args.cli.resolve(), source, cache, cached=True)
            warm = [scan(args.cli.resolve(), source, cache, cached=True) for _ in range(args.runs)]
            result = cold[0]
            samples = [*uncached, cold, *warm]
            if any(sample[0] != result for sample in samples):
                raise RuntimeError(f"Shot results differ across runs for {source}")
            print(json.dumps({
                "file": str(source),
                "durationSeconds": result["durationSeconds"],
                "cuts": [boundary["sourceTimeSeconds"] for boundary in result["boundaries"]],
                "medianUncachedSeconds": statistics.median(sample[1] for sample in uncached),
                "coldCacheSeconds": cold[1],
                "medianWarmSeconds": statistics.median(sample[1] for sample in warm),
                "peakRSSBytes": max(sample[2] for sample in samples) or None,
            }, sort_keys=True), flush=True)


if __name__ == "__main__":
    main()
