"""Plan 57 section inventory: every inspector is a stack of `LuttyDisclosure` sections the registry knows.

No build needed. Reads UI target Swift sources via the shared `SwiftSourceCache` and checks that:
  * every `LuttyDisclosure` id in the app is in `LuttySectionRegistry`, at the same level, and every
    registered id is used (expanding computed enum ids dynamically);
  * each id's prefix matches its scope, every tab and Settings subsection has a section, and no
    disclosure opts out of the collapsed default with `defaultExpanded: true`;
  * every inspector's top-level views are sections;
  * every id a button or an Export blocker opens is registered.
"""

from __future__ import annotations

import argparse
import pathlib
import re

from .swift_lexer import (
    APP,
    DEFAULT_REPO_ROOT,
    SwiftFileSnapshot,
    SwiftSourceCache,
    UI_DIRS,
    line_number,
    mask,
    match as _raw_match,
)

# The id prefixes each scope owns. A new tab or Settings subsection fails the check until it is added here.
PREFIXES = {
    "page.media": ("media.",), "page.looks": ("styles.", "styleLayers."), "page.touchUp": ("picture.", "touchup."), "page.picture": ("picture.",),
    "page.video": ("video.", "media.moments"), "page.videoEffects": ("video.", "picture.stabilisation", "styles.controls.motion"),
    "page.audio": ("audio.",), "page.text": ("text.",), "page.export": ("export.",), "page.unify": ("unify.",),
    "page.batch": ("batch.",), "page.generation": ("generation.",), "page.automation": ("workflows.",),
    "page.help": ("help.",), "page.updates": ("updates.",), "page.record": ("record.",), "settings.shortcuts": ("settings.keys.", "settings.shortcuts."),
    "settings.interface": ("settings.ui.", "settings.interface."), "settings.editing": ("settings.editing.",),
    "settings.models": ("settings.models.",), "settings.ai": ("settings.ai.",),
    "settings.privacy": ("settings.privacy.",),
}
# Interpolated ids in panels, and the enum whose raw values fill them.
COMPUTED = {"settings.ai.": "GenerationShelf", "settings.shortcuts.": "ShortcutAction.Group"}
TRANSPARENT = {"VStack", "LazyVStack", "Group", "ForEach", "workspace.ignoringSliderTicks"}
HEADER_MARK = "section-inventory: header"

CONT_END = ("+", "&&", "||", ",", "?", ":", "=", "??", "(", "[", "{")
CONT_START = (".", "+", "&&", "||", "?", ":", "??", "else", ")", "]", "}")

_HEAD_IDENT_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_.]*")
_STRUCT_DECL_RE = re.compile(r"\bstruct\s+(\w+)[^{]*\{")
_REG_ENTRY_RE = re.compile(r'\.(section|group)\(\s*"([^"]*)"\s*,\s*\.(page|settings)\(\.(\w+)\)')
_REG_DYNAMIC_RE = re.compile(r'\.dynamicSection\(\s*prefix:\s*"([^"]*)"\s*,\s*\.(page|settings)\(\.(\w+)\)')
_REG_ALLCASES_RE = re.compile(
    r'([\w.]+)\.allCases\.map\s*\{\s*(?:LuttySectionEntry)?\.(section|group)\(\s*"([^"]*)"'
    r'\s*,\s*\.(page|settings)\(\.(\w+)\)'
)
_LITERAL_STR_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')
_CALL_IDENT_RE = re.compile(r"(?:Self\.)?(\w+)(\(.*\))?", re.S)
_DISCLOSURE_CALL_RE = re.compile(r"\bLuttyDisclosure\(")
_OPEN_SECTION_RE = re.compile(r"\bopenInspectorSection\(")
_DEFAULT_EXPANDED_RE = re.compile(r"defaultExpanded:\s*true")
_ID_ARG_RE = re.compile(r'\bid:\s*("(?:[^"\\]|\\.)*"|[^,\n]+)')
_LEVEL_GROUP_RE = re.compile(r"level:\s*\.group")
_SKIP_STMT_RE = re.compile(r"(let|var|guard)\b")
_CLOSURE_PARAM_RE = re.compile(r"[\w\s,()$]+\bin$")
_IF_ELSE_RE = re.compile(r"(if|else)\b")
_SWITCH_CASE_RE = re.compile(r"^\s*(case\b[^\n]*|default)\s*:", re.M)
_CASE_DECL_RE = re.compile(r"^ {4}case\s+(\w+)", re.M)
_ENUM_CASE_LINE_RE = re.compile(r"\s*case\s")
_ENUM_CASE_PART_RE = re.compile(r'\s*(\w+)(?:\s*=\s*"([^"]*)")?')


# MARK: Swift text helpers


def match(m: str, i: int) -> int:
    """Index of the bracket closing the one at `i` in masked text."""
    idx = _raw_match(m, i)
    if idx < 0:
        raise ValueError(f"unbalanced bracket at {i}")
    return idx


def statements(m: str, start: int, end: int) -> list[tuple[int, int]]:
    """Top-level statements of the block body m[start:end], as (start, end) spans."""
    spans: list[tuple[int, int]] = []
    depth = 0
    s: int | None = None
    i = start
    while i < end:
        c = m[i]
        if s is None and not c.isspace():
            s = i
        if c in "({[":
            depth += 1
        elif c in ")}]":
            depth -= 1
        if (c == "\n" or c == ";") and depth == 0 and s is not None:
            line = m[s:i].rstrip()
            rest = m[i + 1 : end].lstrip()
            if not line.endswith(CONT_END) and not rest.startswith(CONT_START):
                spans.append((s, i))
                s = None
        i += 1
    if s is not None and m[s:end].strip():
        spans.append((s, end))
    return spans


def head(m: str, s: int, e: int) -> tuple[str | None, tuple[int, int] | None, tuple[int, int] | None]:
    """The leading identifier, its argument span and its first trailing closure span, if any."""
    found = _HEAD_IDENT_RE.match(m, s, e)
    if not found:
        return None, None, None
    name, i = found.group(0), found.end()
    args = closure = None
    if i < e and m[i] == "(":
        args = (i, match(m, i))
        i = args[1] + 1
    while i < e and m[i] in " \t":
        i += 1
    if i < e and m[i] == "{":
        closure = (i, match(m, i))
    return name, args, closure


# MARK: Source index


class Source:
    def __init__(self, root: pathlib.Path | str, cache: SwiftSourceCache | None = None) -> None:
        self.root = pathlib.Path(root)
        if cache is None:
            cache = SwiftSourceCache.from_repo(self.root, include_non_ui=False)
        self._cache = cache
        self.snaps: dict[pathlib.Path, SwiftFileSnapshot] = {}
        self.files: dict[pathlib.Path, str] = {}
        self.masked: dict[pathlib.Path, str] = {}
        for snap in cache.ui_files():
            self.snaps[snap.path] = snap
            self.files[snap.path] = snap.text
            self.masked[snap.path] = snap.masked
        self.types: dict[str, tuple[pathlib.Path, int]] = {}
        for path, m in self.masked.items():
            for found in _STRUCT_DECL_RE.finditer(m):
                self.types.setdefault(found.group(1), (path, found.end() - 1))
        self._enum_cache: dict[str, list[str]] = {}

    def file(self, name: str) -> pathlib.Path:
        return self.root / APP / name

    def line_no(self, path: pathlib.Path, index: int) -> int:
        snap = self.snaps.get(path)
        if snap is not None:
            return snap.line_number(index)
        return line_number(self.files[path], index)

    def enum_cases(self, dotted: str) -> list[str]:
        """Raw values of an enum's cases, searched in the app and source targets."""
        cached = self._enum_cache.get(dotted)
        if cached is not None:
            return cached
        name = dotted.split(".")[-1]
        needle = f"enum {name}"
        enum_re = re.compile(rf"\benum\s+{re.escape(name)}\b[^{{]*\{{")

        # Build candidate paths in deterministic `Sources/*/*.swift` order.
        candidate_paths = sorted(self.root.glob("Sources/*/*.swift"))
        for path in candidate_paths:
            snap = self._cache.get(path)
            if snap is not None:
                text = snap.text
                if needle not in text:
                    continue
                m = snap.masked
            else:
                text = path.read_text(encoding="utf-8", errors="replace")
                if needle not in text:
                    continue
                m = mask(text)
            for found in enum_re.finditer(m):
                body_s, body_e = found.end() - 1, match(m, found.end() - 1)
                values: list[str] = []
                depth = 0
                for line_m, line_t in zip(
                    m[body_s + 1 : body_e].split("\n"),
                    text[body_s + 1 : body_e].split("\n"),
                ):
                    if depth == 0 and _ENUM_CASE_LINE_RE.match(line_m):
                        for part in line_t.strip()[4:].split(","):
                            raw = _ENUM_CASE_PART_RE.match(part)
                            if raw:
                                values.append(raw.group(2) if raw.group(2) is not None else raw.group(1))
                    depth += line_m.count("{") - line_m.count("}")
                if values:
                    self._enum_cache[dotted] = values
                    return values
        raise SystemExit(f"enum {dotted} not found")

    def member(self, path: pathlib.Path, owner: tuple[int, int], name: str) -> tuple[int, int] | None:
        """Body span of `var name: some View` or `func name(` inside the struct spanning `owner`."""
        m = self.masked[path]
        lo, hi = owner
        for found in re.finditer(rf"\b(?:var|func)\s+{re.escape(name)}\b[^{{=]*\{{", m[lo:hi]):
            i = lo + found.end() - 1
            return i, match(m, i)
        return None


# MARK: Inventory


def registry(src: Source, errors: list[str]) -> tuple[dict[str, tuple[str, str]], dict[str, tuple[str, str]]]:
    path = src.file("LuttySectionRegistry.swift")
    text = src.files[path]
    entries: dict[str, tuple[str, str]] = {}
    dynamic: dict[str, tuple[str, str]] = {}

    def add(ident: str, level: str, scope: str) -> None:
        if ident in entries or ident in dynamic:
            errors.append(f"registry: {ident} is registered twice")
        entries[ident] = (level, scope)

    for found in _REG_ENTRY_RE.finditer(text):
        if "\\(" not in found.group(2):
            add(found.group(2), found.group(1), f"{found.group(3)}.{found.group(4)}")
    for found in _REG_DYNAMIC_RE.finditer(text):
        prefix = found.group(1)
        scope = f"{found.group(2)}.{found.group(3)}"
        if prefix in entries or prefix in dynamic:
            errors.append(f"registry: {prefix} is registered twice")
        dynamic[prefix] = ("section", scope)
    for found in _REG_ALLCASES_RE.finditer(text):
        template = found.group(3)
        if "\\($0.rawValue)" not in template:
            errors.append(f"registry: cannot expand {template}")
            continue
        for raw in src.enum_cases(found.group(1)):
            add(template.replace("\\($0.rawValue)", raw), found.group(2), f"{found.group(4)}.{found.group(5)}")
    return entries, dynamic


def expand(
    src: Source,
    path: pathlib.Path,
    expr: str,
    where: str,
    dynamic_prefixes: list[str],
    errors: list[str],
) -> list[str]:
    """The ids a disclosure's `id:` argument can take."""
    expr = expr.strip()
    literal = _LITERAL_STR_RE.fullmatch(expr)
    if not literal:
        call = _CALL_IDENT_RE.fullmatch(expr)
        body = call and re.search(
            rf"(?:func|let|var)\s+{call.group(1)}\b[^\n]*?(?:\{{|=)\s*(\"(?:[^\"\\]|\\.)*\")",
            src.files[path],
            re.S,
        )
        if not body:
            errors.append(f"{where}: cannot resolve id {expr}")
            return []
        literal = _LITERAL_STR_RE.fullmatch(body.group(1))
    assert literal is not None
    ident = literal.group(1)
    if "\\(" not in ident:
        return [ident]
    for prefix in dynamic_prefixes:
        if re.fullmatch(re.escape(prefix) + r"\\\([^)]+\)", ident):
            return [prefix]
    for prefix, enum in COMPUTED.items():
        if re.fullmatch(re.escape(prefix) + r"\\\([^)]*\.rawValue\)", ident):
            return [prefix + raw for raw in src.enum_cases(enum)]
    errors.append(f"{where}: computed id {ident} has no known expansion")
    return []


def disclosures(
    src: Source,
    dynamic_prefixes: list[str],
    errors: list[str],
) -> dict[str, set[tuple[str, str]]]:
    """Every `LuttyDisclosure(...)` in the app: {id: {(level, where)}}."""
    used: dict[str, set[tuple[str, str]]] = {}
    for path, m in src.masked.items():
        if path.name == "LuttyDisclosure.swift":
            continue
        for found in _DISCLOSURE_CALL_RE.finditer(m):
            a, b = found.end() - 1, match(m, found.end() - 1)
            args = src.files[path][a + 1 : b]
            where = f"{path.name}:{src.line_no(path, a)}"
            if _DEFAULT_EXPANDED_RE.search(args):
                errors.append(f"{where}: defaultExpanded: true overrides the collapsed default")
            ident = _ID_ARG_RE.search(args)
            if not ident:
                errors.append(f"{where}: disclosure without an id")
                continue
            level = "group" if _LEVEL_GROUP_RE.search(args) else "section"
            for value in expand(src, path, ident.group(1), where, dynamic_prefixes, errors):
                used.setdefault(value, set()).add((level, where))
    return used


# `openInspectorSection` handles these itself: the timeline lanes, and the retired Deliver section.
OPENABLE = {"timeline", "export.deliver"}


def opened_sections(src: Source) -> list[tuple[str, str]]:
    """Every literal id passed to `openInspectorSection(...)` or returned by `exportHeaderBlockedReason`."""
    spans: list[tuple[pathlib.Path, int, int]] = []
    for path, m in src.masked.items():
        for found in _OPEN_SECTION_RE.finditer(m):
            if not m[: found.start()].endswith("func "):
                spans.append((path, found.end() - 1, match(m, found.end() - 1)))
    path = src.file("WorkspaceExport.swift")
    blocked = src.masked[path].find("var exportHeaderBlockedReason")
    if blocked >= 0:
        brace = src.masked[path].index("{", blocked)
        spans.append((path, brace, match(src.masked[path], brace)))
    found_ids: list[tuple[str, str]] = []
    for path, a, b in spans:
        for literal in _LITERAL_STR_RE.finditer(src.files[path], a, b):
            if re.fullmatch(r"[a-z]\w*(?:\.\w+)+|timeline", literal.group(1)):
                found_ids.append((literal.group(1), f"{path.name}:{src.line_no(path, literal.start())}"))
    return found_ids


def walk(
    src: Source,
    path: pathlib.Path,
    owner: tuple[int, int],
    span: tuple[int, int],
    where: str,
    errors: list[str],
    seen: set,
) -> None:
    """Reports every top-level view in the block span that is not a section."""
    m, text = src.masked[path], src.files[path]
    prev = span[0]
    for s, e in statements(m, span[0] + 1, span[1]):
        line = f"{path.name}:{src.line_no(path, s)}"
        marked = HEADER_MARK in text[prev:s]
        prev = e
        body = m[s:e].strip()
        if marked or _SKIP_STMT_RE.match(body) or _CLOSURE_PARAM_RE.match(body):
            continue
        if body.startswith("return "):
            s += m[s:e].index("return ") + 7
            body = m[s:e].strip()
        if _IF_ELSE_RE.match(body):
            i = s
            while i < e:
                if m[i] == "{":
                    j = match(m, i)
                    walk(src, path, owner, (i, j), where, errors, seen)
                    i = j
                i += 1
            continue
        if body.startswith("switch "):
            block = m.index("{", s)
            close = match(m, block)
            cases = list(_SWITCH_CASE_RE.finditer(m[block + 1 : close]))
            for k, case in enumerate(cases):
                cs = block + 1 + case.end() - 1
                ce = block + 1 + cases[k + 1].start() if k + 1 < len(cases) else close
                walk(src, path, owner, (cs, ce), where, errors, seen)
            continue
        name, args, closure = head(m, s, e)
        if name == "LuttyDisclosure":
            if args and _LEVEL_GROUP_RE.search(text[args[0] : args[1]]):
                errors.append(f"{line}: group-level disclosure at the top of {where}")
            continue
        if name in ("EmptyView",):
            continue
        if name in TRANSPARENT and closure:
            walk(src, path, owner, closure, where, errors, seen)
            continue
        if name and name[0].islower():
            span2 = src.member(path, owner, name)
            if span2 and (path, name, owner) not in seen:
                seen.add((path, name, owner))
                walk(src, path, owner, span2, where, errors, seen)
                continue
        if name and name in src.types and name not in seen:
            tpath, brace = src.types[name]
            towner = (brace, match(src.masked[tpath], brace))
            body_span = src.member(tpath, towner, "body")
            if body_span:
                seen.add(name)
                walk(src, tpath, towner, body_span, where, errors, seen)
                continue
        if name in seen or (path, name, owner) in seen:
            continue
        errors.append(f"{line}: `{body.splitlines()[0][:60]}` is outside any section in {where}")


def inspector_roots(src: Source) -> list[tuple[pathlib.Path, tuple[int, int], tuple[int, int], str]]:
    view = src.file("WorkspaceView.swift")
    owner_start = src.types["WorkspaceView"][1]
    owner = (owner_start, match(src.masked[view], owner_start))
    span = src.member(view, owner, "editorControls")
    assert span is not None
    return [(view, owner, span, "the tab inspectors")]


def case_names(src: Source, file: str, enum: str) -> list[str]:
    """The case names (not raw values) declared at the top level of an app enum."""
    m = src.masked[src.file(file)]
    brace = m.index("{", m.index(f"enum {enum}"))
    return _CASE_DECL_RE.findall(m[brace : match(m, brace)])


def check(
    root: pathlib.Path | str,
    cache: SwiftSourceCache | None = None,
) -> tuple[list[str], int, int]:
    src = Source(root, cache=cache)
    errors: list[str] = []
    entries, dynamic = registry(src, errors)
    used = disclosures(src, list(dynamic.keys()), errors)
    dynamic_used: set[str] = set()
    for ident, uses in sorted(used.items()):
        if ident in entries:
            for level, where in uses:
                if level != entries[ident][0]:
                    errors.append(f"{where}: {ident} is a {level} here but a {entries[ident][0]} in the registry")
            continue
        matched_prefix = next((prefix for prefix in dynamic if ident == prefix or ident.startswith(prefix)), None)
        if matched_prefix is None:
            errors.append(f"{sorted(uses)[0][1]}: {ident} is not in LuttySectionRegistry")
            continue
        dynamic_used.add(matched_prefix)
        for level, where in uses:
            if level != dynamic[matched_prefix][0]:
                errors.append(f"{where}: {ident} is a {level} here but a {dynamic[matched_prefix][0]} in the registry")
    for ident, (_level, scope) in sorted(entries.items()):
        if ident not in used:
            errors.append(f"registry: {ident} is registered but no LuttyDisclosure uses it")
        if scope not in PREFIXES:
            errors.append(f"registry: scope {scope} has no prefix in this script")
        elif not ident.startswith(PREFIXES[scope]):
            errors.append(f"registry: {ident} does not belong to scope {scope}")
    for prefix, (_level, scope) in sorted(dynamic.items()):
        if prefix not in dynamic_used:
            errors.append(f"registry: dynamic prefix {prefix} is registered but no LuttyDisclosure uses it")
        if scope not in PREFIXES:
            errors.append(f"registry: scope {scope} has no prefix in this script")
        elif not prefix.startswith(PREFIXES[scope]):
            errors.append(f"registry: {prefix} does not belong to scope {scope}")
    scopes = [f"page.{c}" for c in case_names(src, "Page.swift", "Page") if c != "settings"]
    scopes += [f"settings.{c}" for c in case_names(src, "LuttySettingsPanel.swift", "SettingsSection")]
    all_registered = list(entries.values()) + list(dynamic.values())
    for scope in scopes:
        if not any(s == scope and lvl == "section" for lvl, s in all_registered):
            errors.append(f"registry: scope {scope} has no section")
    for ident, where in opened_sections(src):
        if ident not in entries and ident not in OPENABLE and not ident.startswith(tuple(dynamic)):
            errors.append(f"{where}: opens {ident}, which is not in LuttySectionRegistry")
    for path, owner, span, where in inspector_roots(src):
        walk(src, path, owner, span, where, errors, set())
    return errors, len(entries) + len(dynamic), len(used)


# MARK: Self-test

MUTATIONS = [
    ("an unregistered id", "LuttySectionRegistry.swift", '        .section("export.queue", .page(.export)),\n', "",
     "export.queue is not in LuttySectionRegistry"),
    ("an unused registry id", "LuttySectionRegistry.swift", '.section("help.tutorials", .page(.help)),',
     '.section("help.tutorials", .page(.help)), .section("help.unused", .page(.help)),', "help.unused is registered"),
    ("a missing dynamic prefix in registry", "LuttySectionRegistry.swift",
     '        .dynamicSection(prefix: "updates.release.", .page(.updates)),\n', "",
     "updates.release.empty is not in LuttySectionRegistry"),
    ("a bare control in an inspector", "MediaPanel.swift", '    var body: some View {\n',
     '    var body: some View {\n        Text("Loose")\n', "is outside any section"),
    ("a bare control in a member", "AudioPanel.swift", '    private var cleanup: some View {\n',
     '    private var cleanup: some View {\n        Text("Loose")\n', "is outside any section"),
    ("a top-level group", "AudioPanel.swift", 'LuttyDisclosure("Waveform", id: "audio.waveform", systemImage: "waveform")',
     'LuttyDisclosure("Waveform", id: "audio.waveform", systemImage: "waveform", level: .group)', "group-level disclosure at the top"),
    ("an expanded default", "TextPanel.swift", 'id: "text.presets", systemImage: "textformat"',
     'id: "text.presets", systemImage: "textformat", defaultExpanded: true', "defaultExpanded: true"),
    ("an Export blocker for a section that doesn't exist", "WorkspaceExport.swift",
     'files.", "export.presets")', 'files.", "export.scope")', "opens export.scope, which is not in"),
    ("a computed id without an expansion", "LuttySettingsPanel.swift", '"settings.shortcuts.\\(group.rawValue)"',
     '"settings.keys.\\(group.rawValue)"', "has no known expansion"),
    ("a bare control in AI Generation", "GenerationPanel.swift",
     '                if model.section == .edit {\n                    cleanupControls\n',
     '                Text("Loose")\n                if model.section == .edit {\n                    cleanupControls\n',
     "is outside any section"),
]


def self_test(
    root: pathlib.Path | str,
    cache: SwiftSourceCache | None = None,
    *,
    quiet: bool = False,
) -> int:
    root_path = pathlib.Path(root)
    base_cache = cache if cache is not None else SwiftSourceCache.from_repo(root_path, include_non_ui=True)
    # Pre-warm masked text for UI files once so all 9 mutations reuse them with zero disk copies.
    for snap in base_cache.ui_files():
        _ = snap.masked

    failures = 0
    for name, file, old, new, expected in MUTATIONS:
        target = root_path / APP / file
        snap = base_cache.get(target)
        text = snap.text if snap is not None else target.read_text(encoding="utf-8", errors="replace")
        if old not in text:
            if not quiet:
                print(f"self-test: cannot seed {name}: text not found in {file}")
            failures += 1
            continue
        mutated_cache = base_cache.with_override(target, text.replace(old, new, 1))
        errors = check(root_path, cache=mutated_cache)[0]
        caught = any(expected in e for e in errors)
        if not quiet:
            print(f"self-test: {name}: {'caught' if caught else 'MISSED'}")
        failures += not caught
    return failures


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=pathlib.Path, default=DEFAULT_REPO_ROOT)
    parser.add_argument("--summary", action="store_true", help="Print summary counts only")
    parser.add_argument("--check", action="store_true", help="Fail (exit 1) on section inventory problems (default behavior)")
    parser.add_argument("--strict", action="store_true", help="Fail (exit 1) on section inventory problems (default behavior)")
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args(argv)
    cache = SwiftSourceCache.from_repo(options.root, include_non_ui=False)
    errors, registered, used = check(options.root, cache=cache)
    if not options.summary:
        for error in errors:
            print("FAIL", error)
    print(f"section inventory: {registered} registered ids, {used} used, {len(errors)} problems")
    failures = self_test(options.root, cache=cache) if options.self_test else 0
    return 1 if errors or failures else 0


__all__ = [
    "APP",
    "UI_DIRS",
    "PREFIXES",
    "COMPUTED",
    "TRANSPARENT",
    "HEADER_MARK",
    "mask",
    "match",
    "statements",
    "head",
    "Source",
    "registry",
    "expand",
    "disclosures",
    "walk",
    "inspector_roots",
    "case_names",
    "check",
    "MUTATIONS",
    "self_test",
    "main",
]
