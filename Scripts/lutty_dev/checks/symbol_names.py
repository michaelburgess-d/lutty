"""SF Symbol names in Lutty that macOS doesn't have.

`Image(systemName:)` draws nothing for a name it doesn't know, and nothing fails at build time or in tests.

  * unknown-symbol (HARD): a name that isn't in this Mac's own list of symbols.
  * newer-symbol (HARD): a name that came with a later macOS than the one `Package.swift` supports.

It reads names given to `systemName:`, `systemImage:`, `systemSymbolName:`, `symbol:` and `icon:`, and names returned
by properties called `…symbol`, `…icon` or `…systemImage`. Without the system's list it checks nothing and passes.

No build needed. Run it with `Scripts/dev check --only symbol_names`.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
import functools
import pathlib
import plistlib
import re
import tempfile

from .swift_lexer import APP, SwiftFileSnapshot, SwiftSourceCache, line_number, match

SYMBOL_LIST = pathlib.Path(
    "/System/Library/CoreServices/CoreGlyphs.bundle/Contents/Resources/name_availability.plist"
)

# (File, word) -> why it isn't a picture.
ALLOWED: dict[tuple[str, str], str] = {
    ("Sources/LuttyWorkflow/WorkflowCondition.swift", "in"): "An operator written in a condition.",
}

_QUICK_RE = re.compile(r"ymbol|con\b|systemImage|systemName|conName")
_ARGUMENT_RE = re.compile(r"\b(?:systemImage|systemName|systemSymbolName|symbol|icon)\s*(?::|\?\?)\s*")
_PROPERTY_RE = re.compile(r"\b(?:var|func)\s+(?:\w*(?:[sS]ymbol|[iI]con|[sS]ystemImage)(?:Name)?)\b[^{}\n=]*String\??\s*\{")
_NAME_RE = re.compile(r'"([a-z0-9]+(?:\.[a-z0-9]+)*)"')
_PLATFORM_RE = re.compile(r"\.macOS\(\.v(\d+)(?:_(\d+))?\)")
# What can come before a string that isn't the symbol itself: a comparison, a pattern or another argument.
_NOT_A_NAME_RE = re.compile(r"(?:==|!=|\bcase|\[|\b(?!systemImage|systemName|systemSymbolName|symbol|icon)\w+:(?<!\?:))\s*$")
# `case "x", "y": "symbol"`: the strings before the colon are patterns, the one after it is a name.
_PATTERN_RE = re.compile(r"^\s*case\b[^:]*$")
_CASE_VALUE_RE = re.compile(r"^\s*(?:case\b.*|default\s*):\s*(?:return\s+)?$")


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


@functools.lru_cache(maxsize=1)
def system_symbols() -> dict[str, tuple[int, ...]]:
    """Every symbol name and the macOS version it came with, or nothing when the list can't be read."""
    try:
        with SYMBOL_LIST.open("rb") as handle:
            data = plistlib.load(handle)
        versions = {
            year: tuple(int(part) for part in release["macOS"].split("."))
            for year, release in data["year_to_release"].items()
        }
        return {name: versions.get(str(year), (0,)) for name, year in data["symbols"].items()}
    except (OSError, KeyError, ValueError, AttributeError, plistlib.InvalidFileException):
        return {}


def deployment_target(root: pathlib.Path) -> tuple[int, ...]:
    try:
        found = _PLATFORM_RE.search((root / "Package.swift").read_text(encoding="utf-8"))
    except OSError:
        found = None
    return (int(found.group(1)), int(found.group(2) or 0)) if found else (14, 0)


def _argument_end(masked: str, start: int) -> int:
    """Where the expression that starts at `start` stops: its comma, closing bracket, brace or line end."""
    i, n = start, len(masked)
    while i < n:
        c = masked[i]
        if c in "([":
            close = match(masked, i)
            if close < 0:
                return n
            i = close
        elif c in ",)]{}":
            return i
        elif c == "\n" and not re.match(r"\s*[?:]", masked[i + 1:i + 80]):
            return i
        i += 1
    return n


def _names(text: str, start: int, end: int) -> list[tuple[int, str]]:
    found = []
    for m in _NAME_RE.finditer(text, start, end):
        before = text[max(start, m.start() - 160):m.start()]
        line = before[before.rfind("\n") + 1:]
        if _PATTERN_RE.search(line):
            continue
        # In `a ? "x" : "y"` the colon belongs to the choice, not to a label.
        choice = re.search(r'["\w)]\s+:\s*$', before) is not None
        if choice or _CASE_VALUE_RE.search(line) or not _NOT_A_NAME_RE.search(before):
            found.append((m.start(), m.group(1)))
    return found


def scan_snapshot(
    snap: SwiftFileSnapshot,
    symbols: dict[str, tuple[int, ...]],
    target: tuple[int, ...],
    hard: list[Finding],
    allowlisted: Counter,
) -> None:
    if not _QUICK_RE.search(snap.text):
        return
    text, masked = snap.text, snap.masked
    names: dict[int, str] = {}
    for m in _ARGUMENT_RE.finditer(masked):
        names.update(_names(text, m.end(), _argument_end(masked, m.end())))
    for m in _PROPERTY_RE.finditer(masked):
        close = match(masked, m.end() - 1)
        if close > 0:
            names.update(_names(text, m.end(), close))
    for index, name in sorted(names.items()):
        if masked[index] != '"':
            continue  # inside a comment
        if (snap.rel_path, name) in ALLOWED:
            allowlisted["allowed_word"] += 1
            continue
        since = symbols.get(name)
        if since is None:
            kind, detail = "unknown-symbol", f'macOS has no symbol called "{name}", so nothing is drawn'
        elif since > target:
            version = ".".join(map(str, since))
            kind, detail = "newer-symbol", f'"{name}" needs macOS {version}, so older ones draw nothing'
        else:
            continue
        hard.append(Finding("HARD", kind, snap.rel_path, line_number(snap.line_starts, index), detail))


def check(
    root: pathlib.Path,
    cache: SwiftSourceCache | None = None,
    *,
    changed_paths: set[str] | None = None,
    symbols: dict[str, tuple[int, ...]] | None = None,
) -> ScanResult:
    root = pathlib.Path(root)
    known = system_symbols() if symbols is None else symbols
    if not known:
        return ScanResult(0, [], [], Counter())
    if cache is None:
        cache = SwiftSourceCache.from_repo(root)
    hard: list[Finding] = []
    allowlisted: Counter = Counter()
    target = deployment_target(root)
    snaps = cache.all_files(changed_paths=changed_paths)
    for snap in snaps:
        scan_snapshot(snap, known, target, hard, allowlisted)
    return ScanResult(len(snaps), hard, [], allowlisted)


_TEST_SYMBOLS = {"plus": (11, 0), "eye": (11, 0), "eye.slash": (11, 0), "new.thing": (15, 0)}

# (name, source, expected kinds)
SELF_TEST_CASES: list[tuple[str, str, list[str]]] = [
    ("a known symbol", 'let a = Image(systemName: "plus")', []),
    ("an unknown symbol", 'let a = Image(systemName: "plus.nothing")', ["unknown-symbol"]),
    ("a symbol from a later macOS", 'let a = Label("New", systemImage: "new.thing")', ["newer-symbol"]),
    ("both sides of a choice", 'let a = Image(systemName: shown ? "eye" : "eye.nothing")', ["unknown-symbol"]),
    ("a comparison isn't a symbol", 'let a = Image(systemName: title == "caption" ? "eye" : "plus")', []),
    ("the next argument isn't a symbol", 'let a = Row(icon: "plus", id: "text.presets")', []),
    ("a property", 'var symbol: String {\n switch self {\n case .a: "plus"\n case .b: "nothing"\n }\n}',
     ["unknown-symbol"]),
    ("a comment", '// Image(systemName: "nothing")\nfunc f() {}', []),
]


def self_test(*, quiet: bool = False) -> int:
    failures = 0
    for name, source, expected in SELF_TEST_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = pathlib.Path(tmp) / APP
            app_dir.mkdir(parents=True)
            (app_dir / "Fixture.swift").write_text(source, encoding="utf-8")
            kinds = [f.kind for f in check(pathlib.Path(tmp), symbols=_TEST_SYMBOLS).hard]
        ok = kinds == expected
        if not quiet:
            print(f"self-test: {name}: {'PASS' if ok else 'FAIL'}")
            if not ok:
                print(f"  expected {expected}; got {kinds}")
        failures += 0 if ok else 1
    return failures
