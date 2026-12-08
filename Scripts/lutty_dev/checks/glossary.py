"""Plan 65 glossary lint: retired display terms and US spellings must not reappear in display strings.

No build needed. Extracts Swift string literals across ALL Swift source modules discovered
dynamically from `Package.swift` (in a single parse pass via `SwiftSourceCache`) and flags
retired glossary terms (Plan 65, Glossary / UX-001, UX-002) or US spellings where en-GB is
required (O-12).
"""

from __future__ import annotations

import argparse
import pathlib
import re
import tempfile

from .swift_lexer import (
    ALL_SOURCE_DIRS,
    DEFAULT_REPO_ROOT,
    INTERPOLATION,
    SwiftFileSnapshot,
    SwiftSourceCache,
    literals,
)

SCAN_DIRS = ALL_SOURCE_DIRS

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


# MARK: Checks


def is_machine_text(content: str, line_text: str) -> bool:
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


def problems_in_literals(relpath: str, file_literals: list[tuple[int, str, str]]) -> list[str]:
    """Glossary problems from pre-extracted string literals (single parse pass)."""
    problems: list[str] = []
    for line_no, content, line_text in file_literals:
        stripped = content.strip()
        if (
            not stripped
            or (relpath, content) in ALLOWLIST
            or (relpath, stripped) in ALLOWLIST
            or any(relpath == p and stripped.startswith(prefix) for p, prefix in ALLOWLIST_PREFIXES)
        ):
            continue
        where = f"{relpath}:{line_no}"
        shown = content.replace(INTERPOLATION, "…")
        if len(shown) > 90:
            shown = shown[:87].rstrip() + "…"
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


def problems_in_file(relpath: str, text: str) -> list[str]:
    """Glossary problems in one Swift source text, as `path:line: message` strings."""
    return problems_in_literals(relpath, literals(text))


def scan_snapshot(snap: SwiftFileSnapshot) -> tuple[list[str], int]:
    """Scan one cached Swift snapshot once, returning (problems, literal_count)."""
    file_lits = snap.literals
    return problems_in_literals(snap.rel_path, file_lits), len(file_lits)


def check(
    root: pathlib.Path | str,
    cache: SwiftSourceCache | None = None,
    *,
    changed_paths: set[str] | None = None,
) -> tuple[list[str], int, int]:
    root_path = pathlib.Path(root)
    if cache is None:
        cache = SwiftSourceCache.from_repo(root_path, include_non_ui=True)
    problems: list[str] = []
    files = 0
    scanned = 0
    for snap in cache.all_files(changed_paths=changed_paths):
        files += 1
        file_problems, count = scan_snapshot(snap)
        scanned += count
        problems.extend(file_problems)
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


def self_test(root: pathlib.Path | str | None = None, *, quiet: bool = False) -> int:
    del root
    failures = 0
    fixture = "Sources/LuttyApp/Fixture.swift"
    for name, snippet, expected in FIXTURES:
        problems = problems_in_file(fixture, snippet)
        caught = (expected is None and not problems) or (
            expected is not None and any(expected in p for p in problems)
        )
        if not quiet:
            print(f"self-test: {name}: {'caught' if caught and expected else 'clean' if caught else 'MISSED'}")
        failures += not caught
    ALLOWLIST.add((fixture, "Source Auto"))
    try:
        allowed = problems_in_file(fixture, 'let title = "Source Auto"')
    finally:
        ALLOWLIST.discard((fixture, "Source Auto"))
    if not quiet:
        print(f"self-test: an allowlisted literal: {'clean' if not allowed else 'MISSED'}")
    failures += bool(allowed)
    with tempfile.TemporaryDirectory() as tmp:
        app = pathlib.Path(tmp) / "Sources/LuttyApp"
        core = pathlib.Path(tmp) / "Sources/LuttyCore"
        app.mkdir(parents=True)
        core.mkdir(parents=True)
        (app / "A.swift").write_text('Text("Grab Frame")', encoding="utf-8")
        (core / "B.swift").write_text('Text("Save Frame")', encoding="utf-8")
        problems, files, _ = check(tmp)
        caught = files == 2 and len(problems) == 1 and "Grab Frame" in problems[0]
        if not quiet:
            print(f"self-test: a whole-tree scan: {'caught' if caught else 'MISSED'}")
        failures += not caught
    return failures


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--root", type=pathlib.Path, default=DEFAULT_REPO_ROOT)
    parser.add_argument("--summary", action="store_true", help="Print summary counts only")
    parser.add_argument("--check", action="store_true", help="Fail (exit 1) on glossary problems (default behavior)")
    parser.add_argument("--strict", action="store_true", help="Fail (exit 1) on glossary problems (default behavior)")
    parser.add_argument("--self-test", action="store_true")
    options = parser.parse_args(argv)
    problems, files, scanned = check(options.root)
    if not options.summary:
        for problem in problems:
            print("FAIL", problem)
    print(f"glossary: {files} files, {scanned} string literals, {len(problems)} problems")
    failures = self_test(options.root) if options.self_test else 0
    return 1 if problems or failures else 0


__all__ = [
    "SCAN_DIRS",
    "RETIRED",
    "BARE",
    "US_SPELLING",
    "IDENTIFIER_LIKE",
    "SEARCH_LABELS",
    "SHADER_MARKERS",
    "INTERPOLATION",
    "ALLOWLIST",
    "ALLOWLIST_PREFIXES",
    "literals",
    "is_machine_text",
    "problems_in_literals",
    "problems_in_file",
    "scan_snapshot",
    "check",
    "FIXTURES",
    "self_test",
    "main",
]
