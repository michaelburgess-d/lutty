#!/usr/bin/env python3
"""Plan 57 section inventory: every inspector is a stack of `LuttyDisclosure` sections the registry knows.

No build needed. It reads Sources/LuttyApp and checks that:
  * every `LuttyDisclosure` id in the app is in `LuttySectionRegistry`, at the same level, and every registered id is
    used. Computed ids (`"settings.ai.\\(shelf.rawValue)"`, `Self.shortcutGroupID(group)`, `X.allCases.map`) are
    expanded from the enums they come from, so a new enum case needs no edit here;
  * each id's prefix matches its scope, every tab and Settings subsection has a section, and no disclosure opts out
    of the collapsed default with `defaultExpanded: true`;
  * every inspector's top-level views are sections: it walks `WorkspaceView.editorControls` through
    if/switch/ForEach/VStack/Group and into the members and View types they name, and reports anything else,
    such as a bare control or note, or a group-level disclosure, at the top. A statement marked
    `// section-inventory: header` above it is a deliberate exception.

  python3 Scripts/test_section_inventory.py            # check this checkout
  python3 Scripts/test_section_inventory.py --self-test   # also prove it catches seeded mistakes, on a temp copy
"""
import argparse
import pathlib
import re
import shutil
import sys
import tempfile

APP = "Sources/LuttyApp"
UI_DIRS = (
    "Sources/LuttyApp",
    "Sources/LuttyDesignSystem",
    "Sources/LuttyAppServices",
    "Sources/LuttyTimelineUI",
    "Sources/LuttyRecordCaptureUI",
    "Sources/LuttyWorkflowUI",
    "Sources/LuttyMLUI",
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
TRANSPARENT = {"VStack", "LazyVStack", "Group", "ForEach"}
HEADER_MARK = "section-inventory: header"


# MARK: Swift text helpers

def mask(text):
    """Same-length copy with comments blanked and string contents replaced, so brackets can be matched."""
    out, i, n = list(text), 0, len(text)
    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            out[i:j] = " " * (j - i)
            i = j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            j = n if j < 0 else j + 2
            out[i:j] = [c if c == "\n" else " " for c in text[i:j]]
            i = j
        elif text[i] == '"':
            triple = text.startswith('"""', i)
            j = i + (3 if triple else 1)
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if triple and text.startswith('"""', j):
                    j += 3
                    break
                if not triple and text[j] in '"\n':
                    j += 1
                    break
                j += 1
            out[i + 1:j - 1] = [c if c == "\n" else "_" for c in text[i + 1:j - 1]]
            i = j
        else:
            i += 1
    return "".join(out)


def match(m, i):
    """Index of the bracket closing the one at `i` in masked text."""
    pairs = {"(": ")", "{": "}", "[": "]"}
    depth = 0
    for j in range(i, len(m)):
        if m[j] in pairs:
            depth += 1
        elif m[j] in ")}]":
            depth -= 1
            if depth == 0:
                return j
    raise ValueError(f"unbalanced bracket at {i}")


CONT_END = ("+", "&&", "||", ",", "?", ":", "=", "??", "(", "[", "{")
CONT_START = (".", "+", "&&", "||", "?", ":", "??", "else", ")", "]", "}")


def statements(m, start, end):
    """Top-level statements of the block body m[start:end], as (start, end) spans."""
    spans, depth, s, i = [], 0, None, start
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
            rest = m[i + 1:end].lstrip()
            if not line.endswith(CONT_END) and not rest.startswith(CONT_START):
                spans.append((s, i))
                s = None
        i += 1
    if s is not None and m[s:end].strip():
        spans.append((s, end))
    return spans


def head(m, s, e):
    """The leading identifier, its argument span and its first trailing closure span, if any."""
    found = re.match(r"[A-Za-z_][A-Za-z0-9_.]*", m[s:e])
    if not found:
        return None, None, None
    name, i = found.group(0), s + found.end()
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
    def __init__(self, root):
        self.root = pathlib.Path(root)
        # Recursive: scan LuttyApp and all extracted UI library targets.
        self.files = {}
        for sub in UI_DIRS:
            sub_dir = self.root / sub
            if sub_dir.is_dir():
                for p in sorted(sub_dir.rglob("*.swift")):
                    self.files[p] = p.read_text()
        self.masked = {p: mask(t) for p, t in self.files.items()}
        self.types = {}
        for path, m in self.masked.items():
            for found in re.finditer(r"\bstruct\s+(\w+)[^{]*\{", m):
                self.types.setdefault(found.group(1), (path, found.end() - 1))

    def file(self, name):
        return self.root / APP / name

    def enum_cases(self, dotted):
        """Raw values of an enum's cases, searched in the app and LuttyCore."""
        name = dotted.split(".")[-1]
        for path in sorted(self.root.glob("Sources/*/*.swift")):
            text = path.read_text()
            m = mask(text)
            for found in re.finditer(rf"\benum\s+{name}\b[^{{]*\{{", m):
                body_s, body_e = found.end() - 1, match(m, found.end() - 1)
                values, depth = [], 0
                for line_m, line_t in zip(m[body_s + 1:body_e].split("\n"), text[body_s + 1:body_e].split("\n")):
                    if depth == 0 and re.match(r"\s*case\s", line_m):
                        for part in line_t.strip()[4:].split(","):
                            raw = re.match(r'\s*(\w+)(?:\s*=\s*"([^"]*)")?', part)
                            values.append(raw.group(2) if raw.group(2) is not None else raw.group(1))
                    depth += line_m.count("{") - line_m.count("}")
                if values:
                    return values
        raise SystemExit(f"enum {dotted} not found")

    def member(self, path, owner, name):
        """Body span of `var name: some View` or `func name(` inside the struct spanning `owner`."""
        m = self.masked[path]
        lo, hi = owner
        for found in re.finditer(rf"\b(?:var|func)\s+{re.escape(name)}\b[^{{=]*\{{", m[lo:hi]):
            i = lo + found.end() - 1
            return i, match(m, i)
        return None


# MARK: Inventory

def registry(src, errors):
    path = src.file("LuttySectionRegistry.swift")
    text = src.files[path]
    entries = {}
    dynamic = {}

    def add(ident, level, scope):
        if ident in entries or ident in dynamic:
            errors.append(f"registry: {ident} is registered twice")
        entries[ident] = (level, scope)

    for found in re.finditer(r'\.(section|group)\(\s*"([^"]*)"\s*,\s*\.(page|settings)\(\.(\w+)\)', text):
        if "\\(" not in found.group(2):
            add(found.group(2), found.group(1), f"{found.group(3)}.{found.group(4)}")
    for found in re.finditer(r'\.dynamicSection\(\s*prefix:\s*"([^"]*)"\s*,\s*\.(page|settings)\(\.(\w+)\)', text):
        prefix = found.group(1)
        scope = f"{found.group(2)}.{found.group(3)}"
        if prefix in entries or prefix in dynamic:
            errors.append(f"registry: {prefix} is registered twice")
        dynamic[prefix] = ("section", scope)
    for found in re.finditer(r'([\w.]+)\.allCases\.map\s*\{\s*(?:LuttySectionEntry)?\.(section|group)\(\s*"([^"]*)"'
                             r'\s*,\s*\.(page|settings)\(\.(\w+)\)', text):
        template = found.group(3)
        if "\\($0.rawValue)" not in template:
            errors.append(f"registry: cannot expand {template}")
            continue
        for raw in src.enum_cases(found.group(1)):
            add(template.replace("\\($0.rawValue)", raw), found.group(2), f"{found.group(4)}.{found.group(5)}")
    return entries, dynamic


def expand(src, path, expr, where, dynamic_prefixes, errors):
    """The ids a disclosure's `id:` argument can take."""
    expr = expr.strip()
    literal = re.fullmatch(r'"((?:[^"\\]|\\.)*)"', expr)
    if not literal:
        call = re.fullmatch(r"(?:Self\.)?(\w+)(\(.*\))?", expr, re.S)
        body = call and re.search(rf"(?:func|let|var)\s+{call.group(1)}\b[^\n]*?(?:\{{|=)\s*(\"(?:[^\"\\]|\\.)*\")",
                                  src.files[path], re.S)
        if not body:
            errors.append(f"{where}: cannot resolve id {expr}")
            return []
        literal = re.fullmatch(r'"((?:[^"\\]|\\.)*)"', body.group(1))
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


def disclosures(src, dynamic_prefixes, errors):
    """Every `LuttyDisclosure(...)` in the app: {id: {levels}}."""
    used = {}
    for path, m in src.masked.items():
        if path.name == "LuttyDisclosure.swift":
            continue
        for found in re.finditer(r"\bLuttyDisclosure\(", m):
            a, b = found.end() - 1, match(m, found.end() - 1)
            args, where = src.files[path][a + 1:b], f"{path.name}:{m.count(chr(10), 0, a) + 1}"
            if re.search(r"defaultExpanded:\s*true", args):
                errors.append(f"{where}: defaultExpanded: true overrides the collapsed default")
            ident = re.search(r'\bid:\s*("(?:[^"\\]|\\.)*"|[^,\n]+)', args)
            if not ident:
                errors.append(f"{where}: disclosure without an id")
                continue
            level = "group" if re.search(r"level:\s*\.group", args) else "section"
            for value in expand(src, path, ident.group(1), where, dynamic_prefixes, errors):
                used.setdefault(value, set()).add((level, where))
    return used


def walk(src, path, owner, span, where, errors, seen):
    """Reports every top-level view in the block span that is not a section."""
    m, text = src.masked[path], src.files[path]
    prev = span[0]
    for s, e in statements(m, span[0] + 1, span[1]):
        line = f"{path.name}:{m.count(chr(10), 0, s) + 1}"
        marked = HEADER_MARK in text[prev:s]
        prev = e
        body = m[s:e].strip()
        if marked or re.match(r"(let|var|guard)\b", body) or re.match(r"[\w\s,()$]+\bin$", body):
            continue
        if body.startswith("return "):
            s += m[s:e].index("return ") + 7
            body = m[s:e].strip()
        if re.match(r"(if|else)\b", body):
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
            cases = [x for x in re.finditer(r"^\s*(case\b[^\n]*|default)\s*:", m[block + 1:close], re.M)]
            for k, case in enumerate(cases):
                cs = block + 1 + case.end() - 1
                ce = block + 1 + cases[k + 1].start() if k + 1 < len(cases) else close
                walk(src, path, owner, (cs, ce), where, errors, seen)
            continue
        name, args, closure = head(m, s, e)
        if name == "LuttyDisclosure":
            if args and re.search(r"level:\s*\.group", text[args[0]:args[1]]):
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


def inspector_roots(src):
    view = src.file("WorkspaceView.swift")
    owner = src.types["WorkspaceView"]
    owner = (owner[1], match(src.masked[view], owner[1]))
    return [(view, owner, src.member(view, owner, "editorControls"), "the tab inspectors")]


def case_names(src, file, enum):
    """The case names (not raw values) declared at the top level of an app enum."""
    m = src.masked[src.file(file)]
    brace = m.index("{", m.index(f"enum {enum}"))
    return re.findall(r"^ {4}case\s+(\w+)", m[brace:match(m, brace)], re.M)


def check(root):
    src, errors = Source(root), []
    entries, dynamic = registry(src, errors)
    used = disclosures(src, list(dynamic.keys()), errors)
    dynamic_used = set()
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
    for ident, (level, scope) in sorted(entries.items()):
        if ident not in used:
            errors.append(f"registry: {ident} is registered but no LuttyDisclosure uses it")
        if scope not in PREFIXES:
            errors.append(f"registry: scope {scope} has no prefix in this script")
        elif not ident.startswith(PREFIXES[scope]):
            errors.append(f"registry: {ident} does not belong to scope {scope}")
    for prefix, (level, scope) in sorted(dynamic.items()):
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
    ("a top-level group", "AudioPanel.swift", 'LuttyDisclosure("Waveform", id: "audio.waveform")',
     'LuttyDisclosure("Waveform", id: "audio.waveform", level: .group)', "group-level disclosure at the top"),
    ("an expanded default", "TextPanel.swift", 'id: "text.presets", systemImage: "textformat"',
     'id: "text.presets", systemImage: "textformat", defaultExpanded: true', "defaultExpanded: true"),
    ("a computed id without an expansion", "LuttySettingsPanel.swift", '"settings.shortcuts.\\(group.rawValue)"',
     '"settings.keys.\\(group.rawValue)"', "has no known expansion"),
    ("a bare control in AI Generation", "GenerationPanel.swift",
     '                if model.activeDraft.cleanup {\n                    cleanupControls\n',
     '                Text("Loose")\n                if model.activeDraft.cleanup {\n                    cleanupControls\n',
     "is outside any section"),
]


def self_test(root):
    failures = 0
    for name, file, old, new, expected in MUTATIONS:
        with tempfile.TemporaryDirectory() as tmp:
            for sub in (
                *UI_DIRS,
                "Sources/LuttyFoundation",
                "Sources/LuttyCore",
                "Sources/LuttyGeneration",
                "Sources/LuttyTimeline",
                "Sources/LuttyRecord",
            ):
                src_sub = pathlib.Path(root) / sub
                if src_sub.exists():
                    shutil.copytree(src_sub, pathlib.Path(tmp) / sub)
            target = pathlib.Path(tmp) / APP / file
            text = target.read_text()
            if old not in text:
                print(f"self-test: cannot seed {name}: text not found in {file}")
                failures += 1
                continue
            target.write_text(text.replace(old, new, 1))
            errors = check(tmp)[0]
            caught = any(expected in e for e in errors)
            print(f"self-test: {name}: {'caught' if caught else 'MISSED'}")
            failures += not caught
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=pathlib.Path(__file__).resolve().parent.parent)
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args()
    errors, registered, used = check(options.root)
    for error in errors:
        print("FAIL", error)
    print(f"section inventory: {registered} registered ids, {used} used, {len(errors)} problems")
    failures = self_test(options.root) if options.self_test else 0
    return 1 if errors or failures else 0


if __name__ == "__main__":
    sys.exit(main())
