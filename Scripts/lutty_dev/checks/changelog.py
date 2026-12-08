"""Verify that a Lutty release version has a populated section in CHANGELOG.md.

Exposes `check_changelog(repo_root, *, version=None, app_path=None, changelog_path=None)`
returning `(ok, bullets, message)` so release automation can fail-fast and embed the
verified release bullets into `release-notes.md` and `BUILD_INFO.txt`.
"""

from __future__ import annotations

import argparse
import plistlib
import re
import sys
import tempfile
from pathlib import Path

from .swift_lexer import DEFAULT_REPO_ROOT


_HEADING_SEPARATORS = (" — ", " – ", " - ")
_ISO_DATE_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")


def normalize_version(raw: str) -> str:
    lower = raw.strip().lower()
    if len(lower) >= 2 and lower.startswith("v") and lower[1].isdigit():
        return lower[1:]
    return lower


def _extract_heading_version(heading: str) -> str | None:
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


def parse_changelog_releases(markdown: str) -> dict[str, list[str]]:
    """Return a map of normalized version -> list of non-empty bullet strings.

    Mirrors `ReleaseChangelog.parse(_:)` in LuttyCore: strips HTML comments,
    omits empty sections, and excludes `Unreleased` from released versions.
    """
    normalized = markdown.replace("\r\n", "\n").replace("\r", "\n")
    cleaned = re.sub(r"<!--.*?-->", "", normalized, flags=re.DOTALL)

    releases: dict[str, list[str]] = {}
    current_version: str | None = None
    bullets: list[str] = []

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
    plist_path = Path(app_path) / "Contents" / "Info.plist"
    if not plist_path.is_file():
        raise FileNotFoundError(f"Info.plist not found at {plist_path}")
    with plist_path.open("rb") as handle:
        plist = plistlib.load(handle)
    version = plist.get("CFBundleShortVersionString")
    if not isinstance(version, str) or not version.strip():
        raise ValueError(f"CFBundleShortVersionString is missing or empty in {plist_path}")
    return version.strip()


def default_changelog_path(repo_root: Path) -> Path:
    docs = repo_root / "Docs" / "CHANGELOG.md"
    if docs.is_file():
        return docs
    return repo_root / "CHANGELOG.md"


def check_changelog(
    repo_root: Path,
    *,
    version: str | None = None,
    app_path: Path | None = None,
    changelog_path: Path | None = None,
) -> tuple[bool, list[str], str]:
    """Validate `CHANGELOG.md` for `version` or `app_path`, returning `(ok, bullets, message)`."""
    root = Path(repo_root)
    if changelog_path is None:
        effective_changelog = default_changelog_path(root)
    else:
        cp = Path(changelog_path)
        effective_changelog = cp if cp.is_absolute() or cp.is_file() else (root / cp)

    if version is not None:
        resolved_version = version
    elif app_path is not None:
        try:
            resolved_version = read_app_short_version(Path(app_path))
        except (OSError, ValueError, plistlib.InvalidFileException) as exc:
            return False, [], f"ERROR: {exc}"
    else:
        return False, [], "Provide either version or app_path."

    target = normalize_version(resolved_version)
    if not target or target == "unreleased":
        return False, [], f"Invalid release version '{resolved_version}'."
    if not effective_changelog.is_file():
        return False, [], f"Changelog file not found: {effective_changelog}"

    markdown = effective_changelog.read_text(encoding="utf-8")
    releases = parse_changelog_releases(markdown)
    if target not in releases:
        available = ", ".join(releases.keys()) if releases else "(none)"
        return (
            False,
            [],
            f"Release version '{resolved_version}' (normalized '{target}') has no populated section in "
            f"{effective_changelog}. Available releases: {available}",
        )

    bullets = list(releases[target])
    count = len(bullets)
    noun = "item" if count == 1 else "items"
    return True, bullets, f"OK: Found release '{target}' in {effective_changelog} ({count} {noun})."


def check_version_in_changelog(version: str, changelog_path: Path) -> tuple[bool, str]:
    ok, _bullets, msg = check_changelog(
        changelog_path.parent if changelog_path.is_absolute() else DEFAULT_REPO_ROOT,
        version=version,
        changelog_path=changelog_path,
    )
    return ok, msg


def run_self_test(
    changelog_path: Path | None = None,
    *,
    repo_root: Path | None = None,
    quiet: bool = False,
) -> int:
    root = Path(repo_root) if repo_root is not None else DEFAULT_REPO_ROOT
    if changelog_path is not None and Path(changelog_path).is_file():
        effective_changelog = Path(changelog_path)
    else:
        effective_changelog = default_changelog_path(root)

    if not effective_changelog.is_file():
        if not quiet:
            print(f"SELF-TEST FAIL: Could not find CHANGELOG.md at {effective_changelog}", file=sys.stderr)
        return 1

    releases = parse_changelog_releases(effective_changelog.read_text(encoding="utf-8"))
    if not releases:
        if not quiet:
            print(f"SELF-TEST FAIL: No releases parsed from {effective_changelog}", file=sys.stderr)
        return 1

    existing_version = next(iter(releases.keys()))
    ok, bullets, msg = check_changelog(root, version=existing_version, changelog_path=effective_changelog)
    if not ok or not bullets:
        if not quiet:
            print(f"SELF-TEST FAIL (existing version {existing_version}): {msg}", file=sys.stderr)
        return 1

    ok_v_prefix, bullets_v, msg_v_prefix = check_changelog(
        root, version=f"v{existing_version}", changelog_path=effective_changelog
    )
    if not ok_v_prefix or bullets_v != bullets:
        if not quiet:
            print(f"SELF-TEST FAIL (v-prefixed version): {msg_v_prefix}", file=sys.stderr)
        return 1

    ok_missing, bullets_missing, msg_missing = check_changelog(
        root, version="9.9.9", changelog_path=effective_changelog
    )
    if ok_missing or bullets_missing:
        if not quiet:
            print("SELF-TEST FAIL: Expected missing version 9.9.9 to fail, but it passed.", file=sys.stderr)
        return 1

    ok_unreleased, _, _ = check_changelog(root, version="Unreleased", changelog_path=effective_changelog)
    if ok_unreleased:
        if not quiet:
            print("SELF-TEST FAIL: Expected 'Unreleased' to fail release check.", file=sys.stderr)
        return 1

    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        good_app = tmp / "LuttyGood.app"
        (good_app / "Contents").mkdir(parents=True)
        with (good_app / "Contents" / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleShortVersionString": existing_version}, handle)
        ok_app, app_bullets, msg_app = check_changelog(root, app_path=good_app, changelog_path=effective_changelog)
        if not ok_app or app_bullets != bullets:
            if not quiet:
                print(f"SELF-TEST FAIL (--app existing): {msg_app}", file=sys.stderr)
            return 1

        bad_app = tmp / "LuttyMissing.app"
        (bad_app / "Contents").mkdir(parents=True)
        with (bad_app / "Contents" / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleShortVersionString": "9.9.9"}, handle)
        ok_bad_app, _, _ = check_changelog(root, app_path=bad_app, changelog_path=effective_changelog)
        if ok_bad_app:
            if not quiet:
                print("SELF-TEST FAIL: Expected --app with version 9.9.9 to fail.", file=sys.stderr)
            return 1

    if not quiet:
        print(
            f"SELF-TEST PASS: verified '{existing_version}' (and 'v{existing_version}' / --app Info.plist) "
            f"present, and confirmed '9.9.9' & 'Unreleased' fail deterministically ({msg_missing})."
        )
    return 0


def self_test(repo_root: Path | None = None, *, quiet: bool = False) -> int:
    return run_self_test(repo_root=repo_root, quiet=quiet)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Verify that a Lutty release version has a matching section in CHANGELOG.md."
    )
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--version", help="Release version string (e.g. 0.10.0 or v0.10.0)")
    source.add_argument("--app", type=Path, help="Path to Lutty.app bundle (reads CFBundleShortVersionString)")
    parser.add_argument("--self-test", action="store_true", help="Run built-in verification self-test")
    parser.add_argument(
        "--changelog",
        type=Path,
        default=None,
        help="Path to CHANGELOG.md (default: Docs/CHANGELOG.md)",
    )
    args = parser.parse_args(argv)

    if not args.version and not args.app and not args.self_test:
        parser.error("Provide one of --version, --app, or --self-test.")

    rc = 0
    if args.version or args.app:
        try:
            resolved_version = args.version if args.version else read_app_short_version(args.app)
        except (OSError, ValueError, plistlib.InvalidFileException) as exc:
            print(f"ERROR: {exc}", file=sys.stderr)
            return 2

        ok, _bullets, message = check_changelog(
            DEFAULT_REPO_ROOT,
            version=resolved_version,
            changelog_path=args.changelog,
        )
        stream = sys.stdout if ok else sys.stderr
        print(message, file=stream)
        if not ok:
            rc = 1

    if args.self_test:
        st_rc = run_self_test(args.changelog)
        if st_rc != 0:
            rc = 1

    return rc


__all__ = [
    "normalize_version",
    "parse_changelog_releases",
    "read_app_short_version",
    "check_changelog",
    "check_version_in_changelog",
    "run_self_test",
    "self_test",
    "main",
]
