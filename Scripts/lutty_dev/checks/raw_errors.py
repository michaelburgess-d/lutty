"""Raw system error text in Lutty UI targets (findings F6 and F17).

`localizedDescription` is written by the system for developers ("The operation couldn’t be completed. (OSStatus
error -50.)"). In a UI target every error goes through `FailureText`, or `Workspace.report`, which say what failed,
what is unaffected and what to do, and keep the system's words for Activity's Details.

  * raw-error-text (HARD): any `localizedDescription` in a UI target, including inside string interpolation.
    Loggers and `FailureText(… details:)` may use it.
  * unmatched-success (HARD): `succeeded(doing: …)` with words that no failure in the same file uses, so it could
    never clear one.
  * missing-success (HARD): a failure whose words no `succeeded(doing: …)` in the same file repeats. It would stay in
    the status bar, and keep counting in Activity, after the action works. `onSuccess?(…)` and
    `settleFailure(doing: …)` count too. A failure read straight away with `.text` belongs to its own view and is
    exempt.

No build needed. Run it with `Scripts/dev check --only raw_errors`.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
import pathlib
import re
import tempfile

from .swift_lexer import APP, SwiftFileSnapshot, SwiftSourceCache, line_number, match

# File -> why it may show the system's words.
ALLOWED_FILES: dict[str, str] = {
    "Sources/LuttyApp/WorkspaceCapture.swift": "Capture harness receipts, read by developers only.",
}

_RAW_RE = re.compile(r"\blocalizedDescription\b")
_LOGGER_RE = re.compile(r"\b\w*[Ll]ogger\w*\.\w+\(|\bos_log\(")
_DETAILS_RE = re.compile(r"\bdetails:\s*[\w.?()]*$")
# The words themselves, or the constant that holds them, as in `Self.savingChanges`.
_WORDS = r'("(?:[^"\\]|\\.)*"|[A-Za-z_][\w.]*)'
_DOING_RE = re.compile(r"(?<!_ )\bdoing:\s*" + _WORDS)
# Calls that take the words first, as in `failure("start recording", …)`.
_FIRST_ARGUMENT_RE = re.compile(r'\b(failure|showFailure)\??\(\s*("(?:[^"\\]|\\.)*")')
_SUCCESS_RE = re.compile(r"\b(onSuccess)\??\(\s*" + _WORDS)
_CALLEE_RE = re.compile(r"(\w+)[?!]?\s*$")
_FUNC_RE = re.compile(r"\b(?:func\s+\w+|init)[?!]?\s*$")
_SUCCESS_CALLS = {"succeeded", "onSuccess", "settleFailure", "clearError"}
# These hand the words back to the caller instead of reporting them.
_NOT_REPORTED_CALLS = {"loggedReason", "cameraReason"}
# The same inside a string, where the masked text hides the call.
_NOT_REPORTED_RE = re.compile(r"\b(?:" + "|".join(sorted(_NOT_REPORTED_CALLS)) + r")\(for:\s*[\w.$]+,\s*$")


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

    failures, successes = _actions(snap)
    named = {words for words, _, _ in failures}
    for words, index in successes:
        # A mistyped constant doesn't compile, and the failure it clears may be reported in another file.
        if words.startswith('"') and words not in named:
            hard.append(Finding("HARD", "unmatched-success", snap.rel_path, line_number(snap.line_starts, index),
                                f"no failure in this file says doing: {words}"))
    cleared = {words for words, _ in successes}
    for words, index, is_local in failures:
        if not is_local and words not in cleared:
            hard.append(Finding("HARD", "missing-success", snap.rel_path, line_number(snap.line_starts, index),
                                f"call succeeded(doing: {words}) where this works, or the failure never goes away"))


def _opening_paren(masked: str, index: int) -> int:
    """Index of the parenthesis that the argument at `index` belongs to, or -1."""
    depth = 0
    for i in range(index - 1, -1, -1):
        c = masked[i]
        if c in ")]}":
            depth += 1
        elif c in "([{":
            if depth == 0:
                return i if c == "(" else -1
            depth -= 1
    return -1


def _actions(snap: SwiftFileSnapshot) -> tuple[list[tuple[str, int, bool]], list[tuple[str, int]]]:
    """The actions a file reports as failed (words, index, whether only its own view shows it) and as working."""
    text, masked = snap.text, snap.masked
    failures: list[tuple[str, int, bool]] = []
    successes: list[tuple[str, int]] = []

    def add(words: str, index: int, opening: int, callee: str) -> None:
        if callee in _SUCCESS_CALLS:
            successes.append((words, index))
        elif callee not in _NOT_REPORTED_CALLS:
            closing = match(masked, opening)
            is_local = closing >= 0 and masked[closing + 1:].lstrip().startswith(".text")
            failures.append((words, index, is_local))

    if "doing:" in text:
        for m in _DOING_RE.finditer(text):
            if masked[m.start()] == " ":
                continue  # inside a comment
            words = m.group(1)
            opening = _opening_paren(masked, m.start())
            before = masked[max(0, opening - 80):max(0, opening)]
            # A declaration, or a helper passing on the words it was given.
            if opening < 0 or _FUNC_RE.search(before) or words == "doing" or words.endswith(".doing"):
                continue
            if _NOT_REPORTED_RE.search(text[max(0, m.start() - 80):m.start()]):
                continue
            callee = _CALLEE_RE.search(before)
            add(words, m.start(), opening, callee.group(1) if callee else "")
    if "ailure(" in text or "onSuccess?(" in text:
        for m in (*_FIRST_ARGUMENT_RE.finditer(text), *_SUCCESS_RE.finditer(text)):
            if masked[m.start()] != " " and not _FUNC_RE.search(masked[max(0, m.start() - 80):m.end(1)]):
                add(m.group(2), m.start(), text.index("(", m.end(1)), m.group(1))
    return failures, successes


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
     'func f() { report(FailureText(doing: "x", reason: "Y.", details: error.localizedDescription)); succeeded(doing: "x") }', []),
    ("a matched success", 'func f() { report(error, doing: "save"); succeeded(doing: "save") }', []),
    ("an unmatched success",
     'func f() { report(error, doing: "save"); succeeded(doing: "saving") }',
     ["unmatched-success", "missing-success"]),
    ("a failure nothing clears", 'func f() { report(error, doing: "save", unaffected: "Fine.") }', ["missing-success"]),
    ("a failure reported through a helper",
     'func f() { onFailure?(Self.failure("add the font", error)) }', ["missing-success"]),
    ("a helper and its success",
     'func f() { onFailure?(Self.failure("add the font", error)); onSuccess?("add the font") }', []),
    ("a success named by the thing that ran",
     "func f() { onFailure?(FailureText(doing: export.action, reason: r)); onSuccess?(export.action) }", []),
    ("words in a constant", "func f() { report(error, doing: Self.saving) }", ["missing-success"]),
    ("a constant and its success",
     "func f() { report(error, doing: Self.saving); succeeded(doing: Self.saving) }", []),
    ("words with a name in them",
     'func f() { report(error, doing: "add \\(url.name)"); succeeded(doing: "add \\(url.name)") }', []),
    ("an Activity row and its success",
     'func f() { jobs.fail(id, with: FailureText(doing: "save", error: error)); jobs.settleFailure(doing: "save") }', []),
    ("a failure only its own view shows",
     'func f() { model.error = FailureText(doing: "read it", error: g(error)).text }', []),
    ("a camera failure only its own view shows",
     'func f() { state = .failed(FailureText.cameraReason(for: error, doing: "read the card")) }', []),
    ("a camera failure inside a sentence",
     'func f() { message = .problem("No photos. \\(FailureText.cameraReason(for: error, doing: "wait"))") }', []),
    ("a closure that takes the words", "var onSuccess: ((_ doing: String) -> Void)?", []),
    ("a helper that passes the words on",
     "func show(_ error: any Error, doing: String) { report(error, doing: doing) }", []),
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
