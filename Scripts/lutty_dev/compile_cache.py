"""Compiled Swift output shared by every worktree, through the compiler's content-addressed cache.

Each entry is keyed by a hash of the compiler, its flags and every input, so changed code always misses.
The cache lives in numbered generations. A build pins the newest one through a link in its own worktree, so a
full or damaged generation can be replaced at once and deleted when the last build using it ends.
"""

from __future__ import annotations

import fcntl
import os
import shutil
import subprocess
import sys
from pathlib import Path
from typing import IO

from .config import DevConfig

SOURCE_PLACEHOLDER = "/^src"


def cache_link(config: DevConfig) -> Path:
    """The fixed path this worktree passes to the compiler; changing it would recompile everything."""
    return config.repo_root.resolve() / ".swiftpm" / "compile-cache"


def compile_cache_flags(config: DevConfig) -> list[str]:
    swiftc = [
        "-explicit-module-build",
        "-cache-compile-job",
        "-cas-path",
        str(cache_link(config)),
        # Take this worktree's path out of the key.
        "-scanner-prefix-map-paths",
        str(config.repo_root.resolve()),
        SOURCE_PLACEHOLDER,
        "-scanner-prefix-map-sdk",
        "/^sdk",
        "-scanner-prefix-map-toolchain",
        "/^toolchain",
    ]
    return [arg for flag in swiftc for arg in ("-Xswiftc", flag)]


def _size_gb(directory: Path) -> float:
    """Allocated size: the cache's files are sparse and look far larger than they are."""
    total = 0
    for path in directory.rglob("*"):
        try:
            total += path.lstat().st_blocks * 512
        except FileNotFoundError:
            continue
    return total / 1e9


class CompileCache:
    """Pins one generation for the length of a build. Use inside the worktree's `BuildLock`."""

    def __init__(self, config: DevConfig) -> None:
        self.config = config
        self.root = Path(config.build.compile_cache_dir).expanduser()
        self._pin: IO[str] | None = None
        self.generation = 0

    def __enter__(self) -> "CompileCache":
        self.root.mkdir(parents=True, exist_ok=True)
        with self._registry():
            current = self._newest()
            if current and _size_gb(self._data(current)) > self.config.build.compile_cache_generation_gb:
                print("[lutty-dev] The compile cache is full; starting a new one.", file=sys.stderr, flush=True)
                current += 1
            self._use(max(1, current))
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        with self._registry():
            self._release()
            self._delete_unused()

    def replace_if_damaged(self) -> bool:
        """After a failed build: move to an empty generation if this one is damaged. True means build again."""
        tool = Path(self.config.toolchain.clt_path) / "usr/bin/llvm-cas"
        check = subprocess.run(
            [str(tool), "--cas", str(self._data(self.generation)), "--validate", "--check-hash"],
            capture_output=True,
        )
        if check.returncode == 0:
            return False
        print("[lutty-dev] The compile cache is damaged; building again with a new one.", file=sys.stderr, flush=True)
        with self._registry():
            damaged = self.generation
            self._release()
            self._use(max(damaged + 1, self._newest()))
        return True

    def _data(self, generation: int) -> Path:
        return self.root / f"gen-{generation}"

    def _registry(self) -> IO[str]:
        """Serialises changes to the list of generations. Held for moments, never for a build."""
        handle = open(self.root / "registry.lock", "a+", encoding="utf-8")
        fcntl.flock(handle.fileno(), fcntl.LOCK_EX)
        return handle

    def _generations(self) -> list[int]:
        return sorted(int(p.name[4:]) for p in self.root.glob("gen-*") if p.name[4:].isdigit())

    def _newest(self) -> int:
        return max(self._generations(), default=0)

    def _use(self, generation: int) -> None:
        self.generation = generation
        self._data(generation).mkdir(exist_ok=True)
        self._pin = open(self.root / f"gen-{generation}.lock", "a+", encoding="utf-8")
        fcntl.flock(self._pin.fileno(), fcntl.LOCK_SH)
        link = cache_link(self.config)
        link.parent.mkdir(parents=True, exist_ok=True)
        pending = link.with_name(f"compile-cache.{os.getpid()}")
        pending.unlink(missing_ok=True)
        pending.symlink_to(self._data(generation))
        pending.replace(link)

    def _release(self) -> None:
        if self._pin is not None:
            self._pin.close()
            self._pin = None

    def _delete_unused(self) -> None:
        for generation in self._generations()[:-1]:
            lock = self.root / f"gen-{generation}.lock"
            with open(lock, "a+", encoding="utf-8") as handle:
                try:
                    fcntl.flock(handle.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    continue
                shutil.rmtree(self._data(generation), ignore_errors=True)
                lock.unlink(missing_ok=True)
