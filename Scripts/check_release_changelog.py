#!/usr/bin/env python3
"""Verify that a Lutty release version has a populated section in CHANGELOG.md.

Usage:
  Scripts/check_release_changelog.py --version 0.10.0 [--changelog CHANGELOG.md]
  Scripts/check_release_changelog.py --app /path/to/Lutty.app [--changelog CHANGELOG.md]
  Scripts/check_release_changelog.py --self-test
"""

from __future__ import annotations

import argparse
import plistlib
import re
import sys
import tempfile
from pathlib import Path
from typing import Dict, List, Optional


_HEADING_SEPARATORS = (" — ", " – ", " - ")
_ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def normalize_version(raw: str) -> str:
    lower = raw.strip().lower()
    if len(lower) >= 2 and lower.startswith("v") and lower[1].isdigit():
        return lower[1:]
    return lower


def _extract_heading_version(heading: str) -> Optional[str]:
    trimmed = heading.strip()
    if not trimmed:
        return None
    head = trimmed
    for sep in _HEADING_SEPARATORS:
        if sep in head:
            head = head.split(sep, 1)[0].strip()
    if head.endswith(")") and "(" in head:
        open_idx = head.rfind("(")
        inside = head[open_idx + 1 : -1].strip()
        if _ISO_DATE_RE.match(inside):
            before = head[:open_idx].strip()
            if before:
                head = before
    return head or None


def parse_changelog_releases(markdown: str) -> Dict[str, List[str]]:
    """Return a map of normalized version -> list of non-empty bullet strings.

    Mirrors `ReleaseChangelog.parse(_:)` in LuttyCore: strips HTML comments,
    omits empty sections, and excludes `Unreleased` from released versions.
    """
    normalized = markdown.replace("\r\n", "\n").replace("\r", "\n")
    cleaned = re.sub(r"<!--.*?-->", "", normalized, flags=re.DOTALL)

    releases: Dict[str, List[str]] = {}
    current_version: Optional[str] = None
    bullets: List[str] = []

    def flush() -> None:
        nonlocal current_version, bullets
        if current_version is not None and bullets:
            norm = normalize_version(current_version)
            if norm and norm != "unreleased":
                releases[norm] = list(bullets)
        current_version = None
        bullets = []

    for raw_line in cleaned.split("\n"):
        line = raw_line
        trimmed = line.strip()

        if line.startswith("## ") and not line.startswith("### "):
            flush()
            current_version = _extract_heading_version(line[3:])
            continue

        if line.startswith("#"):
            continue

        if current_version is None or not trimmed:
            continue

        if trimmed.startswith("- ") or trimmed.startswith("* "):
            bullet_text = trimmed[2:].strip()
            if bullet_text:
                bullets.append(bullet_text)

    flush()
    return releases


def read_app_short_version(app_path: Path) -> str:
    plist_path = app_path / "Contents" / "Info.plist"
    if not plist_path.is_file():
        raise FileNotFoundError(f"Info.plist not found at {plist_path}")
    with plist_path.open("rb") as handle:
        plist = plistlib.load(handle)
    version = plist.get("CFBundleShortVersionString")
    if not isinstance(version, str) or not version.strip():
        raise ValueError(f"CFBundleShortVersionString is missing or empty in {plist_path}")
    return version.strip()


def check_version_in_changelog(version: str, changelog_path: Path) -> tuple[bool, str]:
    target = normalize_version(version)
    if not target or target == "unreleased":
        return False, f"Invalid release version '{version}'."
    if not changelog_path.is_file():
        return False, f"Changelog file not found: {changelog_path}"
    markdown = changelog_path.read_text(encoding="utf-8")
    releases = parse_changelog_releases(markdown)
    if target not in releases:
        available = ", ".join(releases.keys()) if releases else "(none)"
        return (
            False,
            f"Release version '{version}' (normalized '{target}') has no populated section in "
            f"{changelog_path}. Available releases: {available}",
        )
    count = len(releases[target])
    noun = "item" if count == 1 else "items"
    return True, f"OK: Found release '{target}' in {changelog_path} ({count} {noun})."


def run_self_test(changelog_path: Path) -> int:
    repo_root = Path(__file__).resolve().parent.parent
    effective_changelog = changelog_path if changelog_path.is_file() else repo_root / "CHANGELOG.md"
    if not effective_changelog.is_file():
        print(f"SELF-TEST FAIL: Could not find CHANGELOG.md at {effective_changelog}", file=sys.stderr)
        return 1

    releases = parse_changelog_releases(effective_changelog.read_text(encoding="utf-8"))
    if not releases:
        print(f"SELF-TEST FAIL: No releases parsed from {effective_changelog}", file=sys.stderr)
        return 1

    existing_version = next(iter(releases.keys()))
    ok, msg = check_version_in_changelog(existing_version, effective_changelog)
    if not ok:
        print(f"SELF-TEST FAIL (existing version {existing_version}): {msg}", file=sys.stderr)
        return 1

    ok_v_prefix, msg_v_prefix = check_version_in_changelog(f"v{existing_version}", effective_changelog)
    if not ok_v_prefix:
        print(f"SELF-TEST FAIL (v-prefixed version): {msg_v_prefix}", file=sys.stderr)
        return 1

    ok_missing, msg_missing = check_version_in_changelog("9.9.9", effective_changelog)
    if ok_missing:
        print("SELF-TEST FAIL: Expected missing version 9.9.9 to fail, but it passed.", file=sys.stderr)
        return 1

    ok_unreleased, _ = check_version_in_changelog("Unreleased", effective_changelog)
    if ok_unreleased:
        print("SELF-TEST FAIL: Expected 'Unreleased' to fail release check.", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        good_app = tmp / "LuttyGood.app"
        (good_app / "Contents").mkdir(parents=True)
        with (good_app / "Contents" / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleShortVersionString": existing_version}, handle)
        read_ver = read_app_short_version(good_app)
        ok_app, msg_app = check_version_in_changelog(read_ver, effective_changelog)
        if not ok_app:
            print(f"SELF-TEST FAIL (--app existing): {msg_app}", file=sys.stderr)
            return 1

        bad_app = tmp / "LuttyMissing.app"
        (bad_app / "Contents").mkdir(parents=True)
        with (bad_app / "Contents" / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleShortVersionString": "9.9.9"}, handle)
        bad_ver = read_app_short_version(bad_app)
        ok_bad_app, _ = check_version_in_changelog(bad_ver, effective_changelog)
        if ok_bad_app:
            print("SELF-TEST FAIL: Expected --app with version 9.9.9 to fail.", file=sys.stderr)
            return 1

    print(
        f"SELF-TEST PASS: verified '{existing_version}' (and 'v{existing_version}' / --app Info.plist) "
        f"present, and confirmed '9.9.9' & 'Unreleased' fail deterministically ({msg_missing})."
    )
    return 0


def main(argv: Optional[List[str]] = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify that a Lutty release version has a matching section in CHANGELOG.md."
    )
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--version", help="Release version string (e.g. 0.10.0 or v0.10.0)")
    source.add_argument("--app", type=Path, help="Path to Lutty.app bundle (reads CFBundleShortVersionString)")
    source.add_argument("--self-test", action="store_true", help="Run built-in verification self-test")
    parser.add_argument(
        "--changelog",
        type=Path,
        default=Path("CHANGELOG.md"),
        help="Path to CHANGELOG.md (default: CHANGELOG.md)",
    )
    args = parser.parse_args(argv)

    if args.self_test:
        return run_self_test(args.changelog)

    if not args.version and not args.app:
        parser.error("Provide one of --version, --app, or --self-test.")

    try:
        version = args.version if args.version else read_app_short_version(args.app)
    except (OSError, ValueError, plistlib.InvalidFileException) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 2

    ok, message = check_version_in_changelog(version, args.changelog)
    stream = sys.stdout if ok else sys.stderr
    print(message, file=stream)
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
