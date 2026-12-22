"""Raw system error text in Lutty UI targets (findings F6 and F17).

`localizedDescription` is written by the system for developers ("The operation couldn’t be completed. (OSStatus
error -50.)"). In a UI target every error goes through `FailureText`, or `Workspace.report`, which say what failed,
what is unaffected and what to do, and keep the system's words for Activity's Details.

  * raw-error-text (HARD): any `localizedDescription` in a UI target, including inside string interpolation.
    Loggers and `FailureText(… details:)` may use it.
  * unmatched-success (HARD): `succeeded(doing: "…")` with words that no failure in the same file uses, so it could
    never clear one.

No build needed. Run it with `Scripts/dev check --only raw_errors`.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
import pathlib
import re
import tempfile

from .swift_lexer import APP, SwiftFileSnapshot, SwiftSourceCache, line_number

# File -> why it may show the system's words.
ALLOWED_FILES: dict[str, str] = {
    "Sources/LuttyApp/WorkspaceCapture.swift": "Capture harness receipts, read by developers only.",
}

_RAW_RE = re.compile(r"\blocalizedDescription\b")
_LOGGER_RE = re.compile(r"\b\w*[Ll]ogger\w*\.\w+\(|\bos_log\(")
_DETAILS_RE = re.compile(r"\bdetails:\s*[\w.?()]*$")
_SUCCESS_RE = re.compile(r'\b(?:succeeded\(doing:|onSuccess\?\()\s*"((?:[^"\\]|\\.)*)"')
_DOING_RE = re.compile(r'(?<!succeeded\()\bdoing:\s*"((?:[^"\\]|\\.)*)"')
# Helpers that take the words first, as in `failure("start recording", …)`.
_DOING_HELPER_RE = re.compile(r'\b(?:failure|failed|showFailure|onFailure)\??\(\s*"((?:[^"\\]|\\.)*)"')


@dataclass(frozen=True)
class Finding:
    severity: str
    kind: str
    rel_path: str
    line: int
    detail: str


@dataclass(frozen=True)
class ScanResult:
    files_scanned: int
    hard: list[Finding]
    candidates: list[Finding]
    allowlisted: Counter


def scan_snapshot(snap: SwiftFileSnapshot, hard: list[Finding], allowlisted: Counter) -> None:
    text = snap.text
    if "localizedDescription" in text:
        for m in _RAW_RE.finditer(text):
            if snap.masked[m.start()] == " ":
                continue  # inside a comment
            line_start = text.rfind("\n", 0, m.start()) + 1
            before = text[line_start:m.start()]
            if _LOGGER_RE.search(before):
                allowlisted["logger"] += 1
            elif _DETAILS_RE.search(before):
                allowlisted["technical_details"] += 1
            elif snap.rel_path in ALLOWED_FILES:
                allowlisted["allowed_file"] += 1
            else:
                line = line_number(snap.line_starts, m.start())
                hard.append(Finding("HARD", "raw-error-text", snap.rel_path, line,
                                    "system error text can reach the person; use FailureText or Workspace.report"))

    if "succeeded(doing:" in text or "onSuccess?(" in text:
        known = set(_DOING_RE.findall(text)) | set(_DOING_HELPER_RE.findall(text))
        for m in _SUCCESS_RE.finditer(text):
            if snap.masked[m.start()] == " " or m.group(1) in known:
                continue
            line = line_number(snap.line_starts, m.start())
            hard.append(Finding("HARD", "unmatched-success", snap.rel_path, line,
                                f'no failure in this file says doing: "{m.group(1)}"'))


def check(
    root: pathlib.Path,
    cache: SwiftSourceCache | None = None,
    *,
    changed_paths: set[str] | None = None,
) -> ScanResult:
    root = pathlib.Path(root)
    if cache is None:
        cache = SwiftSourceCache.from_repo(root, include_non_ui=False)
    hard: list[Finding] = []
    allowlisted: Counter = Counter()
    snaps = cache.ui_files(changed_paths=changed_paths)
    for snap in snaps:
        scan_snapshot(snap, hard, allowlisted)
    return ScanResult(len(snaps), hard, [], allowlisted)


# (name, source, expected kinds)
SELF_TEST_CASES: list[tuple[str, str, list[str]]] = [
    ("status set to system text", "func f() { status = error.localizedDescription }", ["raw-error-text"]),
    ("system text through a constant",
     "func f() { let reason = error.localizedDescription\n show(reason) }", ["raw-error-text"]),
    ("system text inside a sentence",
     'func f() { banner = "Couldn’t save: \\(error.localizedDescription)" }', ["raw-error-text"]),
    ("a comment", "// Never show localizedDescription.\nfunc f() {}", []),
    ("a logger", 'func f() { settingsLogger.error("Failed: \\(error.localizedDescription)") }', []),
    ("technical details",
     'func f() { report(FailureText(doing: "x", reason: "Y.", details: error.localizedDescription)) }', []),
    ("a matched success", 'func f() { report(error, doing: "save"); succeeded(doing: "save") }', []),
    ("an unmatched success",
     'func f() { report(error, doing: "save"); succeeded(doing: "saving") }', ["unmatched-success"]),
]


def self_test(*, quiet: bool = False) -> int:
    failures = 0
    for name, source, expected in SELF_TEST_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = pathlib.Path(tmp) / APP
            app_dir.mkdir(parents=True)
            (app_dir / "Fixture.swift").write_text(source, encoding="utf-8")
            kinds = [f.kind for f in check(pathlib.Path(tmp)).hard]
        ok = kinds == expected
        if not quiet:
            print(f"self-test: {name}: {'PASS' if ok else 'FAIL'}")
            if not ok:
                print(f"  expected {expected}; got {kinds}")
        failures += 0 if ok else 1
    return failures
