"""Prepare a Lutty developer checkout without changing global Git settings."""

from __future__ import annotations

import os
import platform
import shlex
import shutil
import subprocess
from pathlib import Path

from .sample_pack import unavailable_samples
from .shared import sha256_file


def _verify_media(root: Path, env: dict[str, str]) -> None:
    # Check actual working files, including the fixtures outside the installer pack.
    result = subprocess.run(["git", "lfs", "ls-files", "--long", "HEAD"], cwd=root, env=env,
                            capture_output=True, text=True)
    if result.returncode or not result.stdout.strip():
        raise RuntimeError(result.stderr.strip() or "No Git LFS files found in HEAD.")
    bad = {"Samples/" + name for name in unavailable_samples(root / "Samples")}
    files = result.stdout.splitlines()
    for line in files:
        oid, _, name = line.split(" ", 2)
        path = root / name
        if not path.is_file() or sha256_file(path) != oid:
            bad.add(name)
    if bad:
        raise RuntimeError("Missing or modified media. Check git status and preserve edits before retrying. "
                           + ", ".join(sorted(bad)))
    print(f"Verified {len(files)} Git LFS files.", flush=True)


def setup(root: Path, *, build: bool, dry_run: bool, with_laz: bool) -> int:
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("Run setup on an Apple silicon Mac in a native terminal.")
    if not (root / ".git").exists():
        raise RuntimeError("Use a Git clone of Lutty so Git LFS can fetch the media.")
    if subprocess.run(["xcrun", "--find", "swift"], cwd=root, stdout=subprocess.DEVNULL).returncode:
        raise RuntimeError("Install Apple Command Line Tools with xcode-select --install, then retry.")

    env = os.environ.copy()
    # A fresh shell may not have loaded Homebrew's shellenv yet.
    env["PATH"] = env.get("PATH", "") + ":/opt/homebrew/bin"

    def available(tool: str) -> bool:
        return bool(shutil.which(tool, path=env["PATH"]))

    def run(*command: str) -> None:
        print("+", shlex.join(command), flush=True)
        if not dry_run and subprocess.run(command, cwd=root, env=env).returncode:
            raise RuntimeError(f"Setup stopped at {shlex.join(command)}. Fix the error above and rerun setup.")

    tools = {"git-lfs": ["git-lfs"], "librsvg": ["rsvg-convert"], "ffmpeg": ["ffmpeg", "ffprobe"], "gh": ["gh"]}
    missing = [formula for formula, commands in tools.items() if not all(map(available, commands))]
    if with_laz and not any((Path(prefix) / "opt/laszip/lib/liblaszip.8.dylib").is_file()
                            for prefix in ("/opt/homebrew", "/usr/local")):
        missing.append("laszip")
    if missing:
        if not available("brew") and not dry_run:
            raise RuntimeError("Install Homebrew from https://brew.sh and rerun setup. Missing " + ", ".join(missing))
        run("brew", "install", *missing)
        if not dry_run:
            absent = [cmd for commands in tools.values() for cmd in commands if not available(cmd)]
            if absent:
                raise RuntimeError("Check your Homebrew PATH. Still missing " + ", ".join(absent))

    run("git", "lfs", "install", "--local")
    run("git", "lfs", "pull")
    if dry_run:
        print("Verify checked-out media against Git LFS hashes.")
    else:
        _verify_media(root, env)
    run("Scripts/dev", "doctor")
    run("Scripts/dev", "check")
    if build:
        run("Scripts/dev", "build", "--profile", "complete")
    elif not dry_run:
        print("Setup complete. Run Scripts/dev build --profile complete to package the app and CLI.")
    return 0
