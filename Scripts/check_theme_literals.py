#!/usr/bin/env python3
"""UX-205 static theme-literal drift check for Sources/LuttyApp/.

No build needed. Reads Sources/LuttyApp/**/*.swift and flags un-tokenised visual
literals outside `enum LuttyTheme` (in LuttyTheme.swift) and an explicit,
documented domain allowlist:
  1. Raw font sizes: `.font(.system(size: ...))` and `Font.system(size: ...)` not
     referencing `LuttyTheme.*`.
  2. Literal colours: `Color(red:/white:/hue:/colorSpace, ...)`, 6/8-digit hex
     colour literals (`0xRRGGBB`, `"#RRGGBB"`), outside `LuttyTheme` and the allowlist.
  3. Raw `NSColor(...)` calls outside the allowlist.
  4. Un-tokenised corner radii: `.cornerRadius(...)`, `RoundedRectangle(cornerRadius: ...)`,
     `.rect(cornerRadius: ...)`, `Path(roundedRect: ..., cornerRadius: ...)`, and
     `UnevenRoundedRectangle(...Radius: ...)` not referencing `LuttyTheme.*`.

Distinguishes hard violations from heuristic candidates:
  * HARD violations (direct un-tokenised style literals):
      - `raw-font-size`: `.font(.system(size: ...))` / `Font.system(size: ...)` with a
        numeric literal (including scaled/ternary literals like `11 * Self.scale` or
        `compact ? 9 : 10`).
      - `raw-color-literal`: literal `Color(red:/white:/hue:...)` or hex colour (`0x...` /
        `"#RRGGBB"`) outside `LuttyTheme` and the allowlist.
      - `raw-nscolor`: `NSColor(...)` outside the allowlist.
      - `raw-corner-radius`: corner radius using a numeric literal (including scaled/ternary
        literals like `4 * Self.scale`) outside `LuttyTheme` and the allowlist.
  * CANDIDATE findings (needs human judgement):
      - `dynamic-font-size`: `.font(.system(size: expr))` where `expr` is a non-numeric
        variable/property (e.g. `fit.size`, `Self.glyphSize`, `fontSize`) not referencing
        `LuttyTheme.*` — may be a dynamic layout fit or a local constant to promote.
      - `dynamic-corner-radius`: corner radius using a non-numeric, non-`LuttyTheme`
        property (e.g. `Self.cornerRadius`) — may be a local constant to promote or a
        forwarded parameter.

Heuristic limits (static Swift scanning without swiftc / SwiftSyntax):
  * Does not resolve Swift types or trace `let` constants defined on earlier lines;
    a local `let radius: CGFloat = 6` used in `RoundedRectangle(cornerRadius: radius)`
    appears as `dynamic-corner-radius` (`CANDIDATE`) rather than `HARD`.
  * Does not flag SwiftUI system colour shorthands (`.white`, `.black`, `.red`, `.yellow`,
    `.secondary`, `.clear`) — UX-205 specifically targets raw `Color(red:/white:/hex)`,
    `NSColor(`, `.font(.system(size:))`, and corner-radius literals.
  * Allowlist matching is scoped by relative file path + category + optional line/scope
    pattern; refactoring an allowlisted helper into a new file requires updating
    `ALLOWLIST` below.

Exit codes:
  * Default (report-only inventory mode): always exits 0 after reporting findings
    and baseline counts (exits 1 only on invalid --root or --self-test failure).
  * --check:  exits 1 if any HARD violation is found, else 0.
  * --strict: exits 1 if any HARD violation or CANDIDATE is found, else 0.

Usage:
  python3 Scripts/check_theme_literals.py              # report-only baseline inventory (exit 0)
  python3 Scripts/check_theme_literals.py --summary    # baseline counts only (exit 0)
  python3 Scripts/check_theme_literals.py --check      # fail (exit 1) on HARD violations
  python3 Scripts/check_theme_literals.py --strict     # fail (exit 1) on HARD or CANDIDATE
  python3 Scripts/check_theme_literals.py --self-test  # verify detection on synthetic fixtures
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
import pathlib
import re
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


# MARK: Explicit domain allowlist (seeded from audited LuttyApp hits)


@dataclass(frozen=True)
class AllowlistEntry:
    path_suffix: str
    categories: frozenset[str]  # e.g. {"raw-color-literal", "raw-nscolor", "raw-corner-radius"}
    bucket: str  # summary bucket label
    reason: str
    line_regex: str | None = None  # optional regex matched against the source line/snippet


ALLOWLIST: tuple[AllowlistEntry, ...] = (
    AllowlistEntry(
        path_suffix="Sources/LuttyTimelineUI/AudioVisualizerCanvas.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="semantic_plot",
        reason="Semantic audio waveform and dB loudness meter plot palette (panel/peak/body/safe/warm/hot).",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyDesignSystem/TonalRGBControls.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="semantic_plot",
        reason="Semantic RGB colour-grading channel indicator colours (red/green/blue).",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyTimelineUI/NLETimelineView.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="semantic_plot",
        reason="Semantic timeline effect-badge and overlay-lane category plot colours.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyAppServices/StyleThumbnailRenderer.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="lut_sample_scene",
        reason="Synthetic fallback landscape sample scene rendered as CIImage input for LUT/style tiles.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyAppServices/UnifyTemplateArtwork.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="lut_sample_scene",
        reason="Expressive template palette swatches and stylised miniature scene artwork for Unify template cards.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/SafeZoneOverlayView.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="overlay_guide",
        reason="Broadcast/social safe-zone exclusion overlay tint rendered over preview media.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Record/RecordStage.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="stage_render",
        reason="Live Record stage composite backdrop colours (frostedGlass/darkCard) matching CompositeRenderer output.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/CarouselExportControls.swift",
        categories=frozenset({"raw-color-literal", "raw-nscolor"}),
        bucket="color_picker_bridge",
        reason="SwiftUI Color <-> NSColor / hex sRGB bridge for user-chosen carousel fill and matte colour pickers.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyAppServices/CustomExportControls.swift",
        categories=frozenset({"raw-color-literal", "raw-nscolor"}),
        bucket="color_picker_bridge",
        reason="SwiftUI Color <-> NSColor / hex sRGB bridge for user-chosen JPEG matte background colour picker.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/ExportPanel.swift",
        categories=frozenset({"raw-color-literal", "raw-nscolor"}),
        bucket="color_picker_bridge",
        reason="SwiftUI Color <-> NSColor / hex sRGB bridge for user-chosen export fill and matte colour pickers.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/TextOverlayMenu.swift",
        categories=frozenset({"raw-nscolor"}),
        bucket="color_picker_bridge",
        reason="NSColor sRGB component extraction for user-chosen text overlay colour picker.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Record/RecordStylesSection.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="user_swatch_preset",
        reason="User-editable Record border/text hex parser and swatch colour presets (output content, not chrome).",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Record/CompositePanel.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="user_swatch_preset",
        reason="Default hex colours and TextField placeholders for user-editable Composite title-card backgrounds.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Record/CompositeWorkspace.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="user_swatch_preset",
        reason="Default hex colours for user-editable Composite title cards and text overlays.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Record/RecordLayoutEditorCanvas.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="user_swatch_preset",
        reason="Quick-apply border colour presets for user-editable Record layout slots.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Record/RecordWorkspace.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="user_swatch_preset",
        reason="Default text-overlay hex colour for Record scenes (output content, not app chrome).",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyDesignSystem/LuttyChromeKit.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="user_swatch_preset",
        reason="Default hex placeholder and sRGB hex parser in shared LuttyColorSwatchRow (output content, not chrome).",
        line_regex=r"hexPlaceholder|Color\(\.sRGB, red: r",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/CarouselSplitOverlay.swift",
        categories=frozenset({"dynamic-corner-radius"}),
        bucket="capsule_geometry",
        reason="Canvas pill path uses geometric half-height capsule radius (`pillHeight / 2`).",
        line_regex=r"/\s*2\b",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/RetouchOverlayCursor.swift",
        categories=frozenset({"dynamic-corner-radius"}),
        bucket="capsule_geometry",
        reason="Canvas pill path uses geometric half-height capsule radius (`pillSize.height / 2`).",
        line_regex=r"/\s*2\b",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/SafeZoneOverlayView.swift",
        categories=frozenset({"dynamic-corner-radius"}),
        bucket="capsule_geometry",
        reason="Canvas pill path uses geometric half-height capsule radius (`pillHeight / 2` / `pillSize.height / 2`).",
        line_regex=r"/\s*2\b",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyAppServices/DockProgressReporter.swift",
        categories=frozenset({"raw-nscolor"}),
        bucket="appkit_dock_tile",
        reason="AppKit NSView dockTile progress bar draws directly with NSColor outside SwiftUI.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/Workflows/WorkflowNodeCanvas.swift",
        categories=frozenset({"raw-corner-radius"}),
        bucket="minimap_geometry",
        reason="Canvas minimap draws 2pt-radius miniature node and viewport rectangles scaled to 3–8pt height.",
        line_regex=r"Path\(roundedRect:\s*(?:rect|viewRect),\s*cornerRadius:\s*2\)",
    ),
)

# Forwarding parameter names inside shared surface primitives (not un-tokenised magic numbers).
FORWARDED_RADIUS_FILES: frozenset[str] = frozenset({
    "LuttySettings.swift",
    "LuttyTheme.swift",
})


@dataclass(frozen=True)
class Finding:
    severity: str  # "HARD" or "CANDIDATE"
    kind: str
    rel_path: str
    line: int
    detail: str


@dataclass(frozen=True)
class ScanResult:
    files_scanned: int
    hard: list[Finding]
    candidates: list[Finding]
    allowlisted: Counter[str]


# MARK: Swift text helpers


def mask(text: str) -> str:
    """Same-length copy with comments blanked and string bodies replaced, preserving newlines."""
    out = list(text)
    i, n = 0, len(text)

    def mask_string(start: int) -> int:
        triple = text.startswith('"""', start)
        j = start + (3 if triple else 1)
        while j < n:
            if text[j] == "\\":
                if j + 1 < n and text[j + 1] == "(":
                    out[j] = "_"
                    out[j + 1] = "_"
                    j += 2
                    depth = 1
                    while j < n and depth > 0:
                        if text[j] == '"':
                            j = mask_string(j)
                            continue
                        if text[j] == "(":
                            depth += 1
                        elif text[j] == ")":
                            depth -= 1
                        if text[j] != "\n":
                            out[j] = "_"
                        j += 1
                    continue
                if text[j] != "\n":
                    out[j] = "_"
                if j + 1 < n and text[j + 1] != "\n":
                    out[j + 1] = "_"
                j += 2
                continue
            if triple and text.startswith('"""', j):
                return j + 3
            if not triple and text[j] == '"':
                return j + 1
            if not triple and text[j] == "\n":
                return j + 1
            if text[j] != "\n":
                out[j] = "_"
            j += 1
        return j

    while i < n:
        if text.startswith("//", i):
            j = text.find("\n", i)
            j = n if j < 0 else j
            out[i:j] = [" "] * (j - i)
            i = j
        elif text.startswith("/*", i):
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if text.startswith("/*", j):
                    depth += 1
                    j += 2
                elif text.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            out[i:j] = [c if c == "\n" else " " for c in text[i:j]]
            i = j
        elif text[i] == '"':
            i = mask_string(i)
        else:
            i += 1
    return "".join(out)


def match(masked: str, i: int) -> int:
    """Index of the bracket closing `masked[i]`, or -1 if unbalanced."""
    depth = 0
    for j in range(i, len(masked)):
        c = masked[j]
        if c in "({[":
            depth += 1
        elif c in ")}]":
            depth -= 1
            if depth == 0:
                return j
    return -1


def line_number(text: str, index: int) -> int:
    return text.count("\n", 0, index) + 1


def split_top_level_args(masked_args: str, raw_args: str) -> list[tuple[str | None, str, str]]:
    parts: list[tuple[str | None, str, str]] = []
    depth = 0
    start = 0
    for i, c in enumerate(masked_args):
        if c in "({[":
            depth += 1
        elif c in ")}]":
            depth -= 1
        elif c == "," and depth == 0:
            parts.append(_parse_arg(masked_args[start:i], raw_args[start:i]))
            start = i + 1
    if masked_args[start:].strip():
        parts.append(_parse_arg(masked_args[start:], raw_args[start:]))
    return parts


def _parse_arg(m_piece: str, r_piece: str) -> tuple[str | None, str, str]:
    lead = len(m_piece) - len(m_piece.lstrip())
    m_s = m_piece[lead:]
    r_s = r_piece[lead:]
    lbl = re.match(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*", m_s)
    if lbl:
        return lbl.group(1), r_s[lbl.end():].strip(), m_s[lbl.end():].strip()
    return None, r_s.strip(), m_s.strip()


def lutty_theme_spans(masked: str) -> list[tuple[int, int]]:
    """Return spans of `enum LuttyTheme { ... }` and `extension LuttyTheme { ... }` blocks."""
    spans: list[tuple[int, int]] = []
    for m in re.finditer(r"\b(?:enum|extension)\s+LuttyTheme\b[^{]*\{", masked):
        open_b = m.end() - 1
        close_b = match(masked, open_b)
        if close_b > 0:
            spans.append((m.start(), close_b + 1))
    return spans


def in_spans(index: int, spans: list[tuple[int, int]]) -> bool:
    return any(lo <= index < hi for lo, hi in spans)


def _compact(text: str, limit: int = 72) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= limit else flat[: limit - 1] + "…"


def match_allowlist(rel_path: str, kind: str, snippet: str) -> AllowlistEntry | None:
    for entry in ALLOWLIST:
        if not rel_path.endswith(entry.path_suffix):
            continue
        if kind not in entry.categories:
            continue
        if entry.line_regex is not None and not re.search(entry.line_regex, snippet):
            continue
        return entry
    return None


def contains_numeric_literal(expr: str) -> bool:
    return bool(re.search(r"(?<![A-Za-z0-9_])[0-9]+(?:\.[0-9]+)?(?![A-Za-z0-9_])", expr))


# MARK: Scanner


def scan_file(rel_path: str, text: str, hard: list[Finding], candidates: list[Finding],
              allowlisted: Counter[str]) -> None:
    masked = mask(text)
    theme_spans = lutty_theme_spans(masked)
    file_name = pathlib.Path(rel_path).name

    # 1. Raw font sizes: .font(.system(size: ...)) or Font.system(size: ...)
    for m in re.finditer(r"(?:\.font\s*\(\s*(?:Font)?\.system|\bFont\.system)\s*\(", masked):
        if in_spans(m.start(), theme_spans):
            allowlisted["lutty_theme_def"] += 1
            continue
        ps = m.end() - 1
        pe = match(masked, ps)
        if pe < 0:
            continue
        args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
        arg_map = {k: r for k, r, _ in args if k is not None}
        if "size" not in arg_map:
            continue
        size_expr = arg_map["size"].strip()
        if "LuttyTheme." in size_expr:
            continue
        ln = line_number(text, m.start())
        end_idx = pe + 1
        if text[m.start():].startswith(".font") and end_idx < len(text) and text[end_idx] == ")":
            end_idx += 1
        raw_call = text[m.start() : end_idx]
        is_lit = contains_numeric_literal(size_expr)
        kind = "raw-font-size" if is_lit else "dynamic-font-size"
        entry = match_allowlist(rel_path, kind, raw_call)
        if entry:
            allowlisted[entry.bucket] += 1
            continue
        if is_lit:
            hard.append(Finding("HARD", kind, rel_path, ln, f"{_compact(raw_call)}"))
        else:
            candidates.append(Finding(
                "CANDIDATE",
                kind,
                rel_path,
                ln,
                f"{_compact(raw_call)} (non-literal size; verify if layout-computed or tokenisable)",
            ))

    # 2. Literal Color(red:/white:/hue:/colorSpace, ...)
    for m in re.finditer(r"\bColor\s*\(", masked):
        if in_spans(m.start(), theme_spans):
            allowlisted["lutty_theme_def"] += 1
            continue
        ps = m.end() - 1
        pe = match(masked, ps)
        if pe < 0:
            continue
        args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
        labels = {k for k, _, _ in args if k is not None}
        if not (labels & {"red", "white", "hue"}):
            continue
        ln = line_number(text, m.start())
        raw_call = text[m.start() : pe + 1]
        entry = match_allowlist(rel_path, "raw-color-literal", raw_call)
        if entry:
            allowlisted[entry.bucket] += 1
            continue
        hard.append(Finding("HARD", "raw-color-literal", rel_path, ln, _compact(raw_call)))

    # 3. Hex colour literals: 0xRRGGBB / 0xRRGGBBAA (outside strings/comments) and "#RRGGBB" / "#RRGGBBAA"
    for m in re.finditer(r"\b0x[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?\b", masked):
        if in_spans(m.start(), theme_spans):
            allowlisted["lutty_theme_def"] += 1
            continue
        ln = line_number(text, m.start())
        line_text = text.splitlines()[ln - 1].strip()
        # Skip macOS Carbon FourCC / OSType signatures (e.g. `OSType = 0x4C545243`), which are 4-byte ASCII tags.
        if re.search(r"\bOSType\b", line_text):
            continue
        entry = match_allowlist(rel_path, "raw-color-literal", line_text)
        if entry:
            allowlisted[entry.bucket] += 1
            continue
        hard.append(Finding("HARD", "raw-color-literal", rel_path, ln, f"hex colour {m.group(0)}: {_compact(line_text, 56)}"))

    for m in re.finditer(r'"(#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?)"', text):
        if masked[m.start()] != '"':
            continue  # inside comment
        if in_spans(m.start(), theme_spans):
            allowlisted["lutty_theme_def"] += 1
            continue
        ln = line_number(text, m.start())
        line_text = text.splitlines()[ln - 1].strip()
        entry = match_allowlist(rel_path, "raw-color-literal", line_text)
        if entry:
            allowlisted[entry.bucket] += 1
            continue
        hard.append(Finding("HARD", "raw-color-literal", rel_path, ln, f'hex string "{m.group(1)}": {_compact(line_text, 52)}'))

    # 4. Raw NSColor(...)
    for m in re.finditer(r"\bNSColor\s*\(", masked):
        if in_spans(m.start(), theme_spans):
            allowlisted["lutty_theme_def"] += 1
            continue
        ps = m.end() - 1
        pe = match(masked, ps)
        if pe < 0:
            continue
        ln = line_number(text, m.start())
        raw_call = text[m.start() : pe + 1]
        entry = match_allowlist(rel_path, "raw-nscolor", raw_call)
        if entry:
            allowlisted[entry.bucket] += 1
            continue
        hard.append(Finding("HARD", "raw-nscolor", rel_path, ln, _compact(raw_call)))

    # 5. Un-tokenised corner radii: .cornerRadius(...), RoundedRectangle(cornerRadius:),
    #    .rect(cornerRadius:), Path(roundedRect:..., cornerRadius:), UnevenRoundedRectangle(...Radius:)
    radius_patterns = (
        (r"\.cornerRadius\s*\(", None),
        (r"\bRoundedRectangle\s*\(", "cornerRadius"),
        (r"\.rect\s*\(", "cornerRadius"),
        (r"\bPath\s*\(", "cornerRadius"),
        (r"\bUnevenRoundedRectangle\s*\(", "multi"),
    )
    for pat, mode in radius_patterns:
        for m in re.finditer(pat, masked):
            if in_spans(m.start(), theme_spans):
                allowlisted["lutty_theme_def"] += 1
                continue
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            radius_exprs: list[str] = []
            if mode is None:
                if args:
                    radius_exprs.append(args[0][1])
            elif mode == "cornerRadius":
                for k, r, _ in args:
                    if k == "cornerRadius":
                        radius_exprs.append(r)
            else:
                for k, r, _ in args:
                    if k and k.endswith("Radius"):
                        radius_exprs.append(r)
            if not radius_exprs:
                continue

            ln = line_number(text, m.start())
            raw_call = text[m.start() : pe + 1]
            for expr in radius_exprs:
                e_s = expr.strip()
                if "LuttyTheme." in e_s:
                    continue
                if file_name in FORWARDED_RADIUS_FILES and e_s == "cornerRadius":
                    continue
                is_lit = contains_numeric_literal(e_s)
                # Geometric half-height pill/capsule (`height / 2`) counts as dynamic so allowlist matches cleanly
                if re.search(r"[A-Za-z_][A-Za-z0-9_.]*\s*/\s*2(?:\.0)?\b", e_s):
                    is_lit = False
                kind = "raw-corner-radius" if is_lit else "dynamic-corner-radius"
                entry = match_allowlist(rel_path, kind, raw_call)
                if entry:
                    allowlisted[entry.bucket] += 1
                    continue
                if is_lit:
                    hard.append(Finding("HARD", kind, rel_path, ln, _compact(raw_call)))
                else:
                    candidates.append(Finding(
                        "CANDIDATE",
                        kind,
                        rel_path,
                        ln,
                        f"{_compact(raw_call)} (non-literal radius; verify if forwarded or tokenisable)",
                    ))


def check(root: pathlib.Path) -> ScanResult:
    app_dir = root / APP
    if not app_dir.is_dir():
        raise SystemExit(f"error: {app_dir} not found")
    hard: list[Finding] = []
    candidates: list[Finding] = []
    allowlisted: Counter[str] = Counter()
    swift_files: list[pathlib.Path] = []
    for sub in UI_DIRS:
        sub_dir = root / sub
        if sub_dir.is_dir():
            swift_files.extend(sorted(sub_dir.rglob("*.swift")))
    for path in swift_files:
        rel = path.relative_to(root).as_posix()
        scan_file(rel, path.read_text(), hard, candidates, allowlisted)
    return ScanResult(len(swift_files), hard, candidates, allowlisted)


# MARK: Self-test


SELF_TEST_CASES: list[tuple[str, str, str, int, int, str | None]] = [
    (
        "raw .font(.system(size: 10)) caught as HARD",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View { Text("Hi").font(.system(size: 10, weight: .medium)) }
        }
        """,
        1,
        0,
        "raw-font-size",
    ),
    (
        "LuttyTheme tokenised font passes clean",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                VStack {
                    Text("Hi").font(LuttyTheme.captionFont)
                    Image(systemName: "play").font(.system(size: LuttyTheme.trayGlyphSize, weight: .medium))
                }
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "raw Color(red:) and Color(white:) caught as HARD",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                VStack {
                    Color(white: 0.08)
                    Color(red: 0.2, green: 0.3, blue: 0.4)
                }
            }
        }
        """,
        2,
        0,
        "raw-color-literal",
    ),
    (
        "raw hex colour and NSColor caught as HARD",
        "Sample.swift",
        """
        import AppKit
        struct Demo {
            let h = 0x112233
            let s = "#AABBCC"
            let c = NSColor(calibratedWhite: 0.2, alpha: 1)
        }
        """,
        3,
        0,
        "raw-nscolor",
    ),
    (
        "un-tokenised .cornerRadius(6) and RoundedRectangle(cornerRadius: 4) caught as HARD",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                VStack {
                    Text("A").cornerRadius(6)
                    RoundedRectangle(cornerRadius: 4)
                    Color.clear.clipShape(.rect(cornerRadius: 8 * Self.scale))
                }
            }
        }
        """,
        3,
        0,
        "raw-corner-radius",
    ),
    (
        "LuttyTheme corner radius passes clean",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                    .cornerRadius(LuttyTheme.badgeCornerRadius)
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "literals inside enum LuttyTheme are exempt",
        "LuttySettings.swift",
        """
        import SwiftUI
        enum LuttyTheme {
            static let bodyFont: Font = .system(size: 15)
            static let primary = Color(.sRGB, red: 0.9, green: 0.9, blue: 0.9)
            static let hex = 0x72A6FF
            static func card() -> some View { RoundedRectangle(cornerRadius: 8) }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "literals outside enum LuttyTheme in LuttySettings.swift are still caught",
        "LuttySettings.swift",
        """
        import SwiftUI
        enum LuttyTheme {
            static let primary = Color(.sRGB, red: 0.9, green: 0.9, blue: 0.9)
        }
        struct OtherView: View {
            var body: some View { Text("X").font(.system(size: 14)) }
        }
        """,
        1,
        0,
        "raw-font-size",
    ),
    (
        "allowlisted semantic plot colours in AudioVisualizerCanvas.swift pass clean",
        "Sources/LuttyTimelineUI/AudioVisualizerCanvas.swift",
        """
        import SwiftUI
        enum Palette {
            static let safe = Color(.sRGB, red: 0.33, green: 0.80, blue: 0.56)
            static let hot = Color(.sRGB, red: 1.0, green: 0.36, blue: 0.32)
        }
        """,
        0,
        0,
        None,
    ),
    (
        "non-literal dynamic font size caught as CANDIDATE",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            let fitSize: CGFloat = 12
            var body: some View { Text("X").font(.system(size: fitSize)) }
        }
        """,
        0,
        1,
        "dynamic-font-size",
    ),
    (
        "OSType FourCC hex signature is not flagged as a colour",
        "Sample.swift",
        """
        import Carbon
        struct HotKeys {
            static let signature: OSType = 0x4C545243
        }
        """,
        0,
        0,
        None,
    ),
    (
        "commented-out theme literals are ignored",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                // Text("Old").font(.system(size: 10)).cornerRadius(4)
                /* Color(white: 0.1) NSColor(red: 1, green: 0, blue: 0, alpha: 1) */
                EmptyView()
            }
        }
        """,
        0,
        0,
        None,
    ),
]


def self_test() -> int:
    failures = 0
    for name, rel_name, source, exp_hard, exp_cand, exp_kind in SELF_TEST_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            (pathlib.Path(tmp) / APP).mkdir(parents=True, exist_ok=True)
            target = (
                pathlib.Path(tmp) / rel_name
                if rel_name.startswith("Sources/")
                else pathlib.Path(tmp) / APP / rel_name
            )
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_text(source)
            res = check(pathlib.Path(tmp))
            ok = len(res.hard) == exp_hard and len(res.candidates) == exp_cand
            if ok and exp_kind is not None:
                all_kinds = [f.kind for f in res.hard + res.candidates]
                ok = exp_kind in all_kinds
            status = "PASS" if ok else "FAIL"
            print(f"self-test: {name}: {status}")
            if not ok:
                print(
                    f"  expected hard={exp_hard} cand={exp_cand} kind={exp_kind}; "
                    f"got hard={len(res.hard)} cand={len(res.candidates)} "
                    f"findings={[(f.severity, f.kind, f.detail) for f in res.hard + res.candidates]}"
                )
                failures += 1
    return failures


# MARK: CLI


def print_report(result: ScanResult, summary_only: bool, mode: str) -> None:
    if not summary_only:
        for f in result.hard:
            print(f"HARD      {f.rel_path}:{f.line}: [{f.kind}] {f.detail}")
        for f in result.candidates:
            print(f"CANDIDATE {f.rel_path}:{f.line}: [{f.kind}] {f.detail}")

    hard_by_kind = Counter(f.kind for f in result.hard)
    cand_by_kind = Counter(f.kind for f in result.candidates)
    allow_total = sum(result.allowlisted.values())

    print(
        f"theme-literal inventory ({result.files_scanned} files): "
        f"{len(result.hard)} hard, {len(result.candidates)} candidates, {allow_total} allowlisted"
    )
    if hard_by_kind:
        print("  hard breakdown:      " + ", ".join(f"{k}={v}" for k, v in sorted(hard_by_kind.items())))
    if cand_by_kind:
        print("  candidate breakdown: " + ", ".join(f"{k}={v}" for k, v in sorted(cand_by_kind.items())))
    if result.allowlisted:
        print("  allowlisted:         " + ", ".join(f"{k}={v}" for k, v in sorted(result.allowlisted.items())))
    if mode == "report":
        print("  mode: report-only (exit 0; pass --check to fail on HARD or --strict to fail on HARD+CANDIDATE)")


def main() -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--root",
        type=pathlib.Path,
        default=pathlib.Path(__file__).resolve().parent.parent,
        help="Repository root containing Sources/LuttyApp (default: parent of Scripts/)",
    )
    parser.add_argument(
        "--summary",
        action="store_true",
        help="Print summary counts only without per-file:line findings",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Exit 1 if any HARD violation is found",
    )
    parser.add_argument(
        "--strict",
        action="store_true",
        help="Exit 1 if any HARD violation or CANDIDATE is found",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run self-test suite on synthetic Swift fixtures",
    )
    options = parser.parse_args()

    mode = "strict" if options.strict else ("check" if options.check else "report")
    result = check(options.root)
    print_report(result, summary_only=options.summary, mode=mode)

    st_failures = self_test() if options.self_test else 0
    if st_failures:
        return 1
    if options.strict and (result.hard or result.candidates):
        return 1
    if options.check and result.hard:
        return 1
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except BrokenPipeError:
        sys.exit(0)
