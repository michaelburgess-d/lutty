#!/usr/bin/env python3
"""Inspect clip-version stacks and confirmed trim/duplicate matches in a local media folder.

Runs `lutty-cli media versions --confirm` inside a temporary workspace and prints each stack's
keeper, members, relation, confirmed source range, audio correlation, and 3-frame mean diff.
"""

import argparse
import json
from pathlib import Path
import subprocess
import sys
import tempfile


def format_time(seconds):
    tenths = max(0, int(round(seconds * 10)))
    whole, frac = divmod(tenths, 10)
    hours, rem = divmod(whole, 3600)
    minutes, secs = divmod(rem, 60)
    if hours > 0:
        return f"{hours}:{minutes:02d}:{secs:02d}.{frac}"
    return f"{minutes}:{secs:02d}.{frac}"


def resolve_cli_path(explicit):
    if explicit is not None:
        return explicit.expanduser().resolve()
    repo_root = Path(__file__).resolve().parent.parent
    candidates = [
        repo_root / ".build" / "debug" / "lutty-cli",
        repo_root / ".build" / "arm64-apple-macosx" / "debug" / "lutty-cli",
        repo_root / ".build" / "x86_64-apple-macosx" / "debug" / "lutty-cli",
        repo_root / ".build" / "apple" / "Products" / "Debug" / "lutty-cli",
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate.resolve()
    build_script = repo_root / "Scripts" / "build.sh"
    if build_script.is_file():
        proc = subprocess.run(
            [str(build_script), "cli", "--print-bin-path"],
            cwd=repo_root,
            capture_output=True,
            text=True,
            check=False,
        )
        if proc.returncode == 0:
            found = Path(proc.stdout.strip())
            if found.is_file():
                return found.resolve()
    return candidates[0]


def run_cli(cli_path, workspace, *args):
    cmd = [str(cli_path), "--workspace", str(workspace), *args]
    proc = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or f"exit {proc.returncode}"
        raise RuntimeError(f"lutty-cli {' '.join(args)} failed: {detail}")
    try:
        payload = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        detail = proc.stdout.strip() or proc.stderr.strip() or str(exc)
        raise RuntimeError(f"lutty-cli {' '.join(args)} returned invalid JSON: {detail}") from exc
    if not payload.get("ok"):
        err = payload.get("error", {})
        raise RuntimeError(f"{err.get('code', 'ERROR')}: {err.get('message', 'unknown error')}")
    return payload["result"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Folder of media clips to inspect.")
    parser.add_argument(
        "--cli",
        type=Path,
        default=None,
        help="Path to lutty-cli binary (defaults to probing .build and Scripts/build.sh).",
    )
    parser.add_argument("--recursive", action="store_true", help="Scan subfolders as well.")
    parser.add_argument("--json", action="store_true", dest="as_json", help="Print raw JSON result.")
    args = parser.parse_args()

    folder = args.folder.expanduser().resolve()
    if not folder.is_dir():
        parser.error(f"folder does not exist or is not a directory: {folder}")
    cli_path = resolve_cli_path(args.cli)
    if not cli_path.is_file():
        parser.error(f"lutty-cli binary not found: {cli_path}")

    with tempfile.TemporaryDirectory(prefix="lutty-versions-") as tmp:
        workspace = Path(tmp) / "session.json"
        run_cli(cli_path, workspace, "workspace", "init")
        open_args = ["media", "open", str(folder)]
        if args.recursive:
            open_args.append("--recursive")
        run_cli(cli_path, workspace, *open_args)
        result = run_cli(cli_path, workspace, "media", "versions", "--confirm")

    if args.as_json:
        print(json.dumps(result, indent=2))
        return 0

    stacks = result.get("stacks", [])
    if not stacks:
        print(f"No clip-version stacks found in {folder}")
        return 0

    print(f"Found {len(stacks)} clip-version stack(s) in {folder}:\n")
    for idx, stack in enumerate(stacks, 1):
        keeper = Path(stack["keeper"]).name
        evidence = stack.get("evidence", "metadata-only")
        print(f"[{idx}] Keeper: {keeper}  (evidence: {evidence})")
        for member in stack.get("members", []):
            name = Path(member["file"]).name
            relation = member.get("relation", "unknown")
            parts = [relation]
            rng = member.get("range")
            if isinstance(rng, dict) and "start" in rng and "end" in rng:
                parts.append(f"range={format_time(rng['start'])}–{format_time(rng['end'])}")
            corr = member.get("audioCorrelation")
            if corr is not None:
                parts.append(f"corr={corr:.3f}")
            diff = member.get("frameMeanDiff")
            if diff is not None:
                parts.append(f"frameDiff={diff:.2f}")
            ev = member.get("evidence")
            if ev:
                parts.append(f"evidence={ev}")
            print(f"    - {name}: {', '.join(parts)}")
        print()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except RuntimeError as exc:
        print(f"error: {exc}", file=sys.stderr)
        sys.exit(1)
