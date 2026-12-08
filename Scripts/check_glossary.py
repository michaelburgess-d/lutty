#!/usr/bin/env python3
"""Plan 65 glossary lint: retired display terms and US spellings must not reappear in display strings.

No build needed. It extracts Swift string literals from `Sources/LuttyApp` and `Sources/LuttyCore`
(comments are ignored; triple-quoted and raw literals are understood) and fails when a literal that reads
as display text contains a retired glossary term (Plan 65, Glossary / UX-001, UX-002) or a US spelling
where en-GB is required (O-12).

A literal is treated as machine text, not display text, when any of these hold. They are the explicit
allowlist for API identifiers, JSON keys, CLI flags and search indexes:

  * it has no uppercase letter (raw values, JSON keys, `lutty.*` accessibility IDs, SF Symbol names,
    lowercase search synonyms such as `"grab frame"`);
  * it is a single identifier-like token containing `.` or `_`, or starting with a lowercase letter
    (`"normalizeLoudness"`, `"tooltips.duration"`, `"--color"`-style flags);
  * it sits on a `searchTerms:` / `keywords:` line (search indexes may keep retired and US terms so
    searching old words still finds the renamed control);
  * it is embedded shader source (a multiline literal holding Metal or Core Image kernel code);
  * it is listed verbatim in `ALLOWLIST` below, with the reason it is not display text.

Known limits: string fragments that are entirely lowercase (continuations of a concatenated sentence)
are skipped by the first rule, literals nested inside `\\(...)` interpolation are not scanned, and
titles supplied by variables or enums in another file are only seen where the literal is written.
Case fixes that depend on a string being a title (for example `Aspect Ratio`) are not judged here.

  python3 Scripts/check_glossary.py              # check this checkout
  python3 Scripts/check_glossary.py --self-test  # also prove it catches seeded mistakes, on fixtures
"""
import argparse
import pathlib
import re
import sys
import tempfile

SCAN_DIRS = (
    "Sources/LuttyApp",
    "Sources/LuttyDesignSystem",
    "Sources/LuttyAppServices",
    "Sources/LuttyTimelineUI",
    "Sources/LuttyRecordCaptureUI",
    "Sources/LuttyWorkflowUI",
    "Sources/LuttyMLUI",
    "Sources/LuttyFoundation",
    "Sources/LuttyCore",
    "Sources/LuttyGeneration",
    "Sources/LuttyTimeline",
    "Sources/LuttyRecord",
)

# Retired display phrases from the Plan 65 glossary (case-sensitive: lowercase copies are search synonyms).
RETIRED = [
    "Source Auto", "Auto Color", "Auto Tone", "Make This My Auto", "My Auto", "+ mine",
    "All Supported Controls", "Style Controls", "Grab Frame", "Input Style", "Log Rendering",
    "Segment Speed", "Selected Media", "Filtered Media", "Picked Media", "Current Media",
    "Entire Folder", "Current Item", "look adjustments", "color temperature",
    "Temperature (Warmth", "Auto Options", "Text Presets", "Reset Edits", "UI Settings",
]
# Whole-literal display terms retired because they do not say which tool they mean (UX-002).
BARE = {"Auto": 'bare "Auto" (use Auto Adjust)', "Input": 'bare "Input" (use Input Profile)'}
# US spellings where en-GB is required (O-12): Colour, Normalise, Equaliser, Centre, Stabilisation,
# Analyse, Licences (noun). Singular "License" is left alone: licence names ("MIT License") are proper nouns.
US_SPELLING = re.compile(
    r"\b(Colors?|Colored|colors?|colored"
    r"|Normalize[ds]?|Normalizing|normalize[ds]?|normalizing"
    r"|Equalizer|equalizer"
    r"|Center(?:ed|s)?|center(?:ed|s)?"
    r"|Stabilization|Stabilize[ds]?|stabilization|stabilize[ds]?"
    r"|Analyze[ds]?|Analyzing|analyze[ds]?|analyzing"
    r"|Licenses|licenses)\b"
)
IDENTIFIER_LIKE = re.compile(r"[A-Za-z][A-Za-z0-9._-]*\Z")
SEARCH_LABELS = ("searchTerms:", "keywords:")

# Multiline literals containing one of these markers are embedded shader programs, not display text.
SHADER_MARKERS = ("#include", "kernel vec", "kernel void", "using namespace", "__sample", "texture2d<")
# Placeholder substituted for `\(...)` interpolation while scanning; shown as `…` in messages.
INTERPOLATION = "\ue000"

# (path relative to the checkout, exact literal) pairs that look like display text but are not.
# Add an entry only with a reason: an API string, a file-format key, or a proper noun.
ALLOWLIST = {
    ("Sources/LuttyCore/StylePresets.swift", "Auto"),  # darktable/XMP preset field key, read as data
    ("Sources/LuttyCore/StylePresets.swift", "Color Grading"),  # verbatim Adobe Lightroom XMP feature name
    ("Sources/LuttyCore/StylePresets.swift", "Color Grading (inferred zone masks; Adobe's equations are unpublished)"),  # verbatim Adobe Lightroom XMP feature name
    ("Sources/LuttyCore/StylePresets.swift", "Color grading"),  # verbatim Adobe Lightroom XMP feature group name
    ("Sources/LuttyCore/StylePresets.swift", "Point Color"),  # verbatim Adobe Lightroom XMP feature name
    ("Sources/LuttyCore/StyleControlsAuto.swift", f"Unknown Style Control {INTERPOLATION}. Use all, tone, color, temperature or "),  # CLI option token list (`color`)
    ("Sources/LuttyCore/ProductionExport.swift", "Export fill must be color, blur, or matte."),  # CLI option token list (`color`)
    ("Sources/LuttyApp/WorkspaceWorkflowGraph.swift", "Input"),  # workflow graph input node, not Input Profile
    ("Sources/LuttyGeneration/GenerationTypes.swift", "Correct unwanted color casts and gently recover washed-out shadows and highlights. Preserve natural skin tones and lighting."),  # LLM API prompt sent to cloud provider, not user-facing UI
}

# (path relative to the checkout, stripped-literal prefix) pairs for large verbatim multiline blocks
# (embedded HTML/CSS templates or third-party legal notices).
ALLOWLIST_PREFIXES = (
    ("Sources/LuttyApp/ShortcutCheatSheetExporter.swift", "<!doctype html>\n"),  # embedded HTML/CSS (`color-scheme`, `color:`)
    ("Sources/LuttyMLRuntime/ModelNotices.swift", "Apache License\n"),  # verbatim Apache 2.0 legal notice
)


# MARK: Swift string-literal extraction

def literals(text):
    """(start line, literal content, start-line text) for every Swift string literal in `text`.

    Comments are skipped (Swift block comments nest). Interpolation `\\(...)` is replaced by the
    `INTERPOLATION` placeholder, `\\n`-style escapes by a space, and other escapes by the escaped character.
    """
    found = []
    lines = text.split("\n")
    i, n, line = 0, len(text), 1

    def advance(span):
        nonlocal i, line
        line += span.count("\n")
        i += len(span)

    while i < n:
        if text.startswith("//", i):
            end = text.find("\n", i)
            advance(text[i:n if end < 0 else end])
        elif text.startswith("/*", i):
            depth, j = 0, i
            while j < n:
                if text.startswith("/*", j):
                    depth, j = depth + 1, j + 2
                elif text.startswith("*/", j):
                    depth, j = depth - 1, j + 2
                    if depth == 0:
                        break
                else:
                    j += 1
            advance(text[i:j])
        elif text[i] in '"#' :
            hashes = 0
            j = i
            while j < n and text[j] == "#":
                hashes, j = hashes + 1, j + 1
            if j >= n or text[j] != '"':
                advance(text[i:i + 1])
                continue
            start_line = line
            triple = text.startswith('"""', j)
            closer = '"""' if triple else '"'
            j += 3 if triple else 1
            content = []
            while j < n:
                if hashes == 0 and text[j] == "\\" and j + 1 < n:
                    nxt = text[j + 1]
                    if nxt == "(":
                        depth, k = 0, j + 1
                        while k < n:
                            if text[k] == "(":
                                depth += 1
                            elif text[k] == ")":
                                depth -= 1
                                if depth == 0:
                                    break
                            k += 1
                        content.append(INTERPOLATION)
                        j = k + 1
                    else:
                        content.append(" " if nxt in "nrt0" else nxt)
                        j += 2
                    continue
                if text.startswith(closer, j) and text.startswith("#" * hashes, j + len(closer)):
                    j += len(closer) + hashes
                    break
                if not triple and text[j] == "\n":
                    break
                content.append(text[j])
                j += 1
            found.append((start_line, "".join(content), lines[start_line - 1] if start_line <= len(lines) else ""))
            advance(text[i:j])
        else:
            advance(text[i:i + 1])
    return found


# MARK: Checks

def is_machine_text(content, line_text):
    """True when a literal is an identifier, key, flag, search term or shader rather than display text."""
    if any(label in line_text for label in SEARCH_LABELS):
        return True
    if "\n" in content and any(marker in content for marker in SHADER_MARKERS):
        return True
    if not any(c.isupper() for c in content):
        return True
    if IDENTIFIER_LIKE.fullmatch(content) and ("." in content or "_" in content or content[0].islower()):
        return True
    return False


def problems_in_file(relpath, text):
    """Glossary problems in one Swift source text, as `path:line: message` strings."""
    problems = []
    for line_number, content, line_text in literals(text):
        where = f"{relpath}:{line_number}"
        shown = content.replace(INTERPOLATION, "…")
        if len(shown) > 90:
            shown = shown[:87].rstrip() + "…"
        stripped = content.strip()
        if (
            not stripped
            or (relpath, content) in ALLOWLIST
            or (relpath, stripped) in ALLOWLIST
            or any(relpath == p and stripped.startswith(prefix) for p, prefix in ALLOWLIST_PREFIXES)
        ):
            continue
        # A fragment of a concatenated or interpolated title ("Auto " + name, "Auto \(name)") is not bare.
        fragment = INTERPOLATION in content or (content != stripped and "+" in line_text)
        if stripped in BARE and not fragment:
            problems.append(f"{where}: {BARE[stripped]} in display string {shown!r}")
            continue
        if is_machine_text(content, line_text):
            continue
        for term in RETIRED:
            if term in content:
                problems.append(f"{where}: retired term {term!r} in display string {shown!r}")
        for spelling in sorted({m.group(0) for m in US_SPELLING.finditer(content)}):
            problems.append(f"{where}: US spelling {spelling!r} in display string {shown!r} (use en-GB)")
    return problems


def check(root):
    root = pathlib.Path(root)
    problems, files, scanned = [], 0, 0
    for sub in SCAN_DIRS:
        for path in sorted((root / sub).rglob("*.swift")):
            files += 1
            text = path.read_text(errors="replace")
            scanned += len(literals(text))
            problems.extend(problems_in_file(str(path.relative_to(root)), text))
    return problems, files, scanned


# MARK: Self-test

FIXTURES = [
    ("a retired term", 'let title = "Source Auto"', "Source Auto"),
    ("a US spelling", 'Text("Audio Equalizer")', "Equalizer"),
    ("a US spelling in a sentence", 'Text("Normalize the source color.")', "Normalize"),
    ("bare Auto", 'Button("Auto") { }', 'bare "Auto"'),
    ("bare Input", 'LuttyPicker("Input", selection: value)', 'bare "Input"'),
    ("retired term in a multiline string", 'let s = """\nMake This My Auto\n"""', "Make This My Auto"),
    ("clean en-GB copy", 'Text("Normalise Source keeps the Colour. Auto Adjust sets sliders.")', None),
    ("a retired term in a comment", '// Source Auto lives here\nText("Fine")', None),
    ("search synonyms stay searchable", 'searchTerms: ["color", "source auto", "grab frame"]', None),
    ("an accessibility identifier", '.accessibilityIdentifier("lutty.styles.sourceAuto")', None),
    ("a camelCase machine value", 'case .normalizeLoudness: key = "normalizeLoudness"', None),
    ("an interpolated value", 'Text("Exposure \\(value) EV")', None),
    ("an interpolated Auto title", 'Button("Auto \\(name)") { }', None),
    ("a concatenated Auto title", 'return "Auto " + name', None),
    ("a regex raw string", 'let pattern = #"^index=[0-9]+$"#, title = "Fine"', None),
    ("embedded shader source", 'let src = """\n#include <metal_stdlib>\nvec2 center;\n"""', None),
]


def self_test(root):
    failures = 0
    fixture = "Sources/LuttyApp/Fixture.swift"
    for name, snippet, expected in FIXTURES:
        problems = problems_in_file(fixture, snippet)
        caught = (expected is None and not problems) or \
            (expected is not None and any(expected in p for p in problems))
        print(f"self-test: {name}: {'caught' if caught and expected else 'clean' if caught else 'MISSED'}")
        failures += not caught
    ALLOWLIST.add((fixture, "Source Auto"))
    try:
        allowed = problems_in_file(fixture, 'let title = "Source Auto"')
    finally:
        ALLOWLIST.discard((fixture, "Source Auto"))
    print(f"self-test: an allowlisted literal: {'clean' if not allowed else 'MISSED'}")
    failures += bool(allowed)
    with tempfile.TemporaryDirectory() as tmp:
        app = pathlib.Path(tmp) / "Sources/LuttyApp"
        core = pathlib.Path(tmp) / "Sources/LuttyCore"
        app.mkdir(parents=True)
        core.mkdir(parents=True)
        (app / "A.swift").write_text('Text("Grab Frame")')
        (core / "B.swift").write_text('Text("Save Frame")')
        problems, files, _ = check(tmp)
        caught = files == 2 and len(problems) == 1 and "Grab Frame" in problems[0]
        print(f"self-test: a whole-tree scan: {'caught' if caught else 'MISSED'}")
        failures += not caught
    return failures


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", default=pathlib.Path(__file__).resolve().parent.parent)
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args()
    problems, files, scanned = check(options.root)
    for problem in problems:
        print("FAIL", problem)
    print(f"glossary: {files} files, {scanned} string literals, {len(problems)} problems")
    failures = self_test(options.root) if options.self_test else 0
    return 1 if problems or failures else 0


if __name__ == "__main__":
    sys.exit(main())
