"""Fast built-in code hygiene checks across Lutty UI targets and packaged Info.plist.

Checks:
  1. Zero SwiftUI `@State` property-wrapper declarations across all UI targets
     (CLT builds omit Xcode's SwiftUIMacros plugin; `@StateObject` and state boxes are fine).
  2. Zero `defaultExpanded: true` on `LuttyDisclosure(...)` calls across all UI targets.
  3. Optional `plutil -lint` validation of `dist/Lutty.app/Contents/Info.plist` when present.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
import pathlib
import plistlib
import re
import shutil
import subprocess
import tempfile

from .swift_lexer import (
    APP,
    DEFAULT_REPO_ROOT,
    SwiftFileSnapshot,
    SwiftSourceCache,
    match,
)

_STATE_ATTR_RE = re.compile(r"@State\b")
_DISCLOSURE_CALL_RE = re.compile(r"\bLuttyDisclosure\s*\(")
_DEFAULT_EXPANDED_TRUE_RE = re.compile(r"\bdefaultExpanded\s*:\s*true\b")


@dataclass(frozen=True)
class Finding:
    severity: str  # "HARD"
    kind: str
    rel_path: str
    line: int
    detail: str


@dataclass(frozen=True)
class ScanResult:
    files_scanned: int
    hard: list[Finding]
    info_plist_checked: bool = False


def scan_snapshot(snap: SwiftFileSnapshot, hard: list[Finding]) -> None:
    masked = snap.masked
    rel_path = snap.rel_path
    ln_at = snap.line_number

    # 1. Forbidden `@State` property wrapper (comments and strings are already masked out).
    if "@State" in masked:
        for m in _STATE_ATTR_RE.finditer(masked):
            ln = ln_at(m.start())
            hard.append(
                Finding(
                    "HARD",
                    "forbidden-state-wrapper",
                    rel_path,
                    ln,
                    "SwiftUI @State breaks CLT builds without SwiftUIMacros (use @StateObject or a state box)",
                )
            )

    # 2. Forbidden `defaultExpanded: true` on LuttyDisclosure calls.
    if snap.path.name != "LuttyDisclosure.swift" and "defaultExpanded" in masked and "LuttyDisclosure" in masked:
        for m in _DISCLOSURE_CALL_RE.finditer(masked):
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            if _DEFAULT_EXPANDED_TRUE_RE.search(masked[ps + 1 : pe]):
                ln = ln_at(m.start())
                hard.append(
                    Finding(
                        "HARD",
                        "disclosure-default-expanded",
                        rel_path,
                        ln,
                        "LuttyDisclosure sets defaultExpanded: true (sections must default to collapsed)",
                    )
                )


def lint_info_plist(root: pathlib.Path, hard: list[Finding]) -> bool:
    """Lint `dist/Lutty.app/Contents/Info.plist` with `plutil -lint` when present.

    Returns True if an Info.plist file existed and was checked.
    """
    plist_path = pathlib.Path(root) / "dist" / "Lutty.app" / "Contents" / "Info.plist"
    if not plist_path.is_file():
        return False

    rel = "dist/Lutty.app/Contents/Info.plist"
    plutil = shutil.which("plutil")
    if plutil:
        proc = subprocess.run(
            [plutil, "-lint", str(plist_path)],
            capture_output=True,
            text=True,
            timeout=10,
            check=False,
        )
        if proc.returncode != 0:
            msg = (proc.stderr or proc.stdout or "plutil -lint failed").strip()
            hard.append(Finding("HARD", "invalid-info-plist", rel, 1, msg))
    else:
        try:
            with plist_path.open("rb") as handle:
                plistlib.load(handle)
        except (OSError, ValueError, plistlib.InvalidFileException) as exc:
            hard.append(Finding("HARD", "invalid-info-plist", rel, 1, str(exc)))
    return True


def check(
    root: pathlib.Path,
    cache: SwiftSourceCache | None = None,
    *,
    changed_paths: set[str] | None = None,
    check_info_plist: bool = True,
) -> ScanResult:
    root_path = pathlib.Path(root)
    if cache is None:
        cache = SwiftSourceCache.from_repo(root_path, include_non_ui=False)

    hard: list[Finding] = []
    snaps = cache.ui_files(changed_paths=changed_paths)
    for snap in snaps:
        scan_snapshot(snap, hard)

    plist_checked = lint_info_plist(root_path, hard) if check_info_plist else False
    return ScanResult(files_scanned=len(snaps), hard=hard, info_plist_checked=plist_checked)


# MARK: Self-test


SELF_TEST_CASES: list[tuple[str, str, int, str | None]] = [
    (
        "@State declaration caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            @State private var open = false
            var body: some View { EmptyView() }
        }
        """,
        1,
        "forbidden-state-wrapper",
    ),
    (
        "@State(initialValue:) declaration caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            @State(initialValue: 1) var count: Int
            var body: some View { EmptyView() }
        }
        """,
        1,
        "forbidden-state-wrapper",
    ),
    (
        "@StateObject and comments/strings mentioning @State pass clean",
        """
        import SwiftUI
        /// Avoids @State for CLT compatibility.
        struct Demo: View {
            @StateObject private var box = ViewStateBox(0)
            let note = "No @State here"
            var body: some View { Text(note) }
        }
        """,
        0,
        None,
    ),
    (
        "LuttyDisclosure with defaultExpanded: true caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                LuttyDisclosure("Section", id: "demo.sec", defaultExpanded: true) {
                    EmptyView()
                }
            }
        }
        """,
        1,
        "disclosure-default-expanded",
    ),
    (
        "LuttyDisclosure without defaultExpanded or with false passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                VStack {
                    LuttyDisclosure("A", id: "demo.a") { EmptyView() }
                    LuttyDisclosure("B", id: "demo.b", defaultExpanded: false) { EmptyView() }
                }
            }
        }
        """,
        0,
        None,
    ),
]


def self_test(*, quiet: bool = False) -> int:
    failures = 0
    for name, source, exp_hard, exp_kind in SELF_TEST_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = pathlib.Path(tmp) / APP
            app_dir.mkdir(parents=True)
            (app_dir / "Fixture.swift").write_text(source, encoding="utf-8")
            res = check(pathlib.Path(tmp))
            ok = len(res.hard) == exp_hard and (exp_kind is None or any(f.kind == exp_kind for f in res.hard))
            if not quiet:
                print(f"self-test: {name}: {'PASS' if ok else 'FAIL'}")
            if not ok:
                failures += 1

    # Info.plist valid & corrupt tests
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = pathlib.Path(tmp)
        (tmp_path / APP).mkdir(parents=True)
        plist_dir = tmp_path / "dist" / "Lutty.app" / "Contents"
        plist_dir.mkdir(parents=True)
        with (plist_dir / "Info.plist").open("wb") as handle:
            plistlib.dump({"CFBundleIdentifier": "com.lutty.app", "CFBundleShortVersionString": "2.0.0"}, handle)
        res_valid = check(tmp_path)
        ok_valid = res_valid.info_plist_checked and len(res_valid.hard) == 0
        if not quiet:
            print(f"self-test: valid Info.plist passes plutil -lint: {'PASS' if ok_valid else 'FAIL'}")
        if not ok_valid:
            failures += 1

        (plist_dir / "Info.plist").write_text("<plist><dict><broken>", encoding="utf-8")
        res_bad = check(tmp_path)
        ok_bad = res_bad.info_plist_checked and any(f.kind == "invalid-info-plist" for f in res_bad.hard)
        if not quiet:
            print(f"self-test: corrupt Info.plist caught as HARD: {'PASS' if ok_bad else 'FAIL'}")
        if not ok_bad:
            failures += 1

    return failures


def print_report(result: ScanResult, summary_only: bool) -> None:
    if not summary_only:
        for f in result.hard:
            print(f"HARD      {f.rel_path}:{f.line}: [{f.kind}] {f.detail}")
    plist_note = ", Info.plist checked" if result.info_plist_checked else ""
    print(f"code-hygiene ({result.files_scanned} files{plist_note}): {len(result.hard)} hard")
    hard_by_kind = Counter(f.kind for f in result.hard)
    if hard_by_kind:
        print("  hard breakdown: " + ", ".join(f"{k}={v}" for k, v in sorted(hard_by_kind.items())))


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=pathlib.Path, default=DEFAULT_REPO_ROOT)
    parser.add_argument("--summary", action="store_true")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--strict", action="store_true")
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args(argv)

    result = check(options.root)
    print_report(result, summary_only=options.summary)
    st_failures = self_test() if options.self_test else 0
    if st_failures or result.hard:
        return 1
    return 0


__all__ = [
    "Finding",
    "ScanResult",
    "scan_snapshot",
    "lint_info_plist",
    "check",
    "SELF_TEST_CASES",
    "self_test",
    "print_report",
    "main",
]
