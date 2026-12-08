"""Shared cached Swift probe compiler and launcher for `Scripts/dev probe` and `Scripts/dev bench`."""

from __future__ import annotations

import hashlib
import os
import platform
import subprocess
import sys
from pathlib import Path
from typing import Sequence

from .lock import run_bounded


def compile_cached_swift_helper(
    repo_root: Path,
    *,
    name: str,
    swift_source: str,
    extra_swiftc_flags: Sequence[str] = (),
    timeout: float = 120.0,
) -> Path:
    """Compile and cache a standalone Swift probe helper under `.build/probes/` keyed by source + SDK."""
    sdk_build = ""
    try:
        sdk_build = subprocess.check_output(
            ["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-build-version"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
    except Exception:
        pass

    h = hashlib.sha256()
    h.update(f"{name}\0{platform.mac_ver()[0]}\0{sdk_build}\0".encode("utf-8"))
    h.update("\0".join(extra_swiftc_flags).encode("utf-8"))
    h.update(b"\0")
    h.update(swift_source.encode("utf-8"))
    digest = h.hexdigest()[:16]

    cache_dir = repo_root / ".build" / "probes"
    cache_dir.mkdir(parents=True, exist_ok=True)
    binary = cache_dir / f"{name}-{digest}"
    if binary.is_file() and os.access(binary, os.X_OK):
        return binary

    src_path = cache_dir / f"{name}-{digest}.swift"
    tmp_bin = cache_dir / f".{name}-{digest}.{os.getpid()}.tmp"
    src_path.write_text(swift_source, encoding="utf-8")
    try:
        cmd = [
            "/usr/bin/xcrun",
            "swiftc",
            "-O",
            *extra_swiftc_flags,
            str(src_path),
            "-o",
            str(tmp_bin),
        ]
        res = run_bounded(cmd, cwd=repo_root, timeout=timeout, capture_output=True, check=False)
        if res.returncode != 0:
            raise RuntimeError(f"Failed to compile probe helper {name}: {res.stderr.strip()}")
        os.chmod(tmp_bin, 0o755)
        os.replace(tmp_bin, binary)
    finally:
        if tmp_bin.exists():
            try:
                tmp_bin.unlink()
            except OSError:
                pass
    return binary


def discover_probes(repo_root: Path) -> dict[str, Path]:
    """Discover probe scripts in `Scripts/` and `Scripts/probes/`."""
    scripts_dir = repo_root / "Scripts"
    found: dict[str, Path] = {}
    search_dirs = [scripts_dir, scripts_dir / "probes"]
    for d in search_dirs:
        if not d.is_dir():
            continue
        for path in sorted(d.iterdir()):
            if not path.is_file():
                continue
            name = path.name
            stem = path.stem
            if (
                name.startswith("probe_")
                or stem.endswith("_probe")
                or stem.endswith("-probe")
                or d.name == "probes"
            ) and path.suffix in {".py", ".sh", ".swift"}:
                key = stem
                if key.startswith("probe_"):
                    key = key[6:]
                found[key] = path
    return found


def discover_benchmarks(repo_root: Path) -> dict[str, Path]:
    """Discover benchmark scripts in `Scripts/` and `Scripts/benchmarks/`."""
    scripts_dir = repo_root / "Scripts"
    found: dict[str, Path] = {}
    search_dirs = [scripts_dir, scripts_dir / "benchmarks"]
    for d in search_dirs:
        if not d.is_dir():
            continue
        for path in sorted(d.iterdir()):
            if not path.is_file():
                continue
            name = path.name
            stem = path.stem
            if (
                name.startswith("benchmark")
                or "benchmark" in stem
                or stem == "profile-typecheck"
                or d.name == "benchmarks"
            ) and path.suffix in {".py", ".sh", ".swift"}:
                key = stem
                for prefix in ("benchmark_", "benchmark-"):
                    if key.startswith(prefix):
                        key = key[len(prefix) :]
                found[key] = path
    return found


def run_script(
    repo_root: Path,
    script: Path,
    extra_args: Sequence[str] = (),
    *,
    timeout: float | None = None,
    dry_run: bool = False,
) -> int:
    """Execute a discovered `.py`, `.sh`, or `.swift` probe/benchmark script."""
    if script.suffix == ".py":
        cmd = [sys.executable, str(script), *extra_args]
    elif script.suffix == ".sh":
        cmd = ["/bin/bash", str(script), *extra_args]
    elif script.suffix == ".swift":
        cmd = ["/usr/bin/xcrun", "swift", str(script), *extra_args]
    else:
        cmd = [str(script), *extra_args]

    if dry_run:
        print(" ".join(cmd))
        return 0
    res = run_bounded(cmd, cwd=repo_root, timeout=timeout, check=False)
    return res.returncode
