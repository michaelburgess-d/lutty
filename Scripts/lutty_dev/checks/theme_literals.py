"""UX-205 static theme-literal drift check for Lutty UI targets.

No build needed. Reads UI target Swift sources via the shared `SwiftSourceCache` and flags
un-tokenised visual literals outside `enum LuttyTheme` and an explicit, documented domain
allowlist.

Exit codes (CLI):
  * Default (report-only inventory mode): always exits 0 after reporting findings
    and baseline counts (exits 1 only on invalid --root or --self-test failure).
  * --check:  exits 1 if any HARD violation is found, else 0.
  * --strict: exits 1 if any HARD violation or CANDIDATE is found, else 0.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
import pathlib
import re
import tempfile

from .swift_lexer import (
    APP,
    DEFAULT_REPO_ROOT,
    SwiftFileSnapshot,
    SwiftSourceCache,
    UI_DIRS,
    line_number,
    mask,
    match,
    split_top_level_args,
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
        path_suffix="Sources/LuttyDesignSystem/LuttyAccessibilityKit.swift",
        categories=frozenset({"bare-animation"}),
        bucket="reduce_motion_wrapper",
        reason="`luttyWithAnimation` itself, which reads Reduce Motion before calling withAnimation.",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyTimelineUI/AudioVisualizerCanvas.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="semantic_plot",
        reason="Semantic audio waveform and dB loudness meter plot palette (panel/peak/body/safe/warm/hot).",
    ),
    AllowlistEntry(
        path_suffix="Sources/LuttyApp/ColourChangeControls.swift",
        categories=frozenset({"raw-color-literal"}),
        bucket="semantic_plot",
        reason="The swatch is the colour picked in the picture.",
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

_THEME_BLOCK_RE = re.compile(r"\b(?:enum|extension)\s+LuttyTheme\b[^{]*\{")
_NUMERIC_LIT_RE = re.compile(r"(?<![A-Za-z0-9_])[0-9]+(?:\.[0-9]+)?(?![A-Za-z0-9_])")
_FONT_SYS_RE = re.compile(r"(?:\.font\s*\(\s*(?:Font)?\.system|\bFont\.system)\s*\(")
_COLOR_CALL_RE = re.compile(r"\bColor\s*\(")
_HEX_INT_RE = re.compile(r"\b0x[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?\b")
_OSTYPE_RE = re.compile(r"\bOSType\b")
_HEX_STR_RE = re.compile(r'"(#[0-9A-Fa-f]{6}(?:[0-9A-Fa-f]{2})?)"')
_NSCOLOR_RE = re.compile(r"\bNSColor\s*\(")
_HALF_HEIGHT_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_.]*\s*/\s*2(?:\.0)?\b")
_RADIUS_PATTERNS = (
    (re.compile(r"\.cornerRadius\s*\("), None, ".cornerRadius"),
    (re.compile(r"\bRoundedRectangle\s*\("), "cornerRadius", "RoundedRectangle"),
    (re.compile(r"\.rect\s*\("), "cornerRadius", ".rect"),
    (re.compile(r"\bPath\s*\("), "cornerRadius", "Path"),
    (re.compile(r"\bUnevenRoundedRectangle\s*\("), "multi", "UnevenRoundedRectangle"),
)
_COLOR_ARG_LABELS = frozenset({"red", "white", "hue"})

# Readable text and Reduce Motion (F14, F15, F16 in Plans/ux-overhaul/audits/F-foundations.md)
_SMALL_FONT_RE = re.compile(r"\.font\s*\(\s*LuttyTheme\.(eyebrowFont|miniGlyphFont)\b")
_FOREGROUND_RE = re.compile(r"\.foreground(?:Style|Color)\s*\(")
_DIMMED_TEXT_COLOR_RE = re.compile(r"\.(?:secondary|muted)\s*\.opacity\s*\(")
_BARE_ANIMATION_RE = re.compile(r"(?<![A-Za-z0-9_])withAnimation\s*[({]")
_REDUCE_MOTION_RE = re.compile(r"reduceMotion", re.IGNORECASE)
_WORDS_RE = re.compile(r"\b(?:Text|Label|TextField)\s*\(")
_UPPERCASE_RE = re.compile(r"\.textCase\s*\(\s*\.uppercase\s*\)|\.uppercased\s*\(")
# System hues ignore Graphite and Neon (F22). Black, white, clear, primary and secondary stay allowed.
_HUES = "red|orange|yellow|green|mint|teal|cyan|blue|indigo|purple|pink|brown"
_SYSTEM_COLOR_RE = re.compile(
    rf"\bColor\.(?:accentColor|{_HUES})\b"
    rf"|(?:\.(?:foregroundStyle|foregroundColor|fill|stroke|strokeBorder|tint|background|color)\s*\(\s*)\.(?:{_HUES})\b"
)
_IDENT_TAIL_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_.]*$")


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
    allowlisted: Counter


# MARK: Helpers


def lutty_theme_spans(masked: str) -> list[tuple[int, int]]:
    """Return spans of `enum LuttyTheme { ... }` and `extension LuttyTheme { ... }` blocks."""
    if "LuttyTheme" not in masked:
        return []
    spans: list[tuple[int, int]] = []
    for m in _THEME_BLOCK_RE.finditer(masked):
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
    return bool(_NUMERIC_LIT_RE.search(expr))


def _match_back(masked: str, i: int) -> int:
    """Index of the bracket opening `masked[i]`, or -1 if unbalanced."""
    depth = 0
    for j in range(i, -1, -1):
        c = masked[j]
        if c in ")}]":
            depth += 1
        elif c in "({[":
            depth -= 1
            if depth == 0:
                return j
    return -1


def modified_view(masked: str, dot: int) -> tuple[str, int]:
    """The view a modifier at `masked[dot]` applies to: its name and where it starts.

    Walks back over the modifiers before it, so `Text("a").bold().font(…)` gives `Text`. A container gives the
    container's name, and its contents lie between the returned index and `dot`. Returns ("", dot) when unknown.
    """
    i = dot
    while True:
        i = len(masked[:i].rstrip()) - 1 if masked[i - 1 : i].isspace() else i - 1
        start = i
        while i >= 0 and masked[i] in ")}]":
            start = _match_back(masked, i)
            if start < 0:
                return "", dot
            i = start - 1
            while i >= 0 and masked[i] in " \t\n":
                i -= 1
        tail = _IDENT_TAIL_RE.search(masked, max(0, i - 80), i + 1)
        if tail is None:
            return "", dot
        name = tail.group(0)
        begin = tail.start()
        if begin > 0 and masked[begin - 1] == ".":
            i = begin - 1
            continue
        return name, begin


def _applies_to_words(masked: str, dot: int) -> bool:
    """True when the modifier at `dot` styles text: on a text view, or on a container that holds one."""
    name, begin = modified_view(masked, dot)
    if name in ("Text", "Label", "TextField"):
        return True
    return begin < dot and bool(_WORDS_RE.search(masked, begin, dot))


def _statement_end(masked: str, i: int) -> int:
    """Where the modifier chain running through `i` ends."""
    while True:
        while i < len(masked) and masked[i] in " \t\n":
            i += 1
        if i >= len(masked) or masked[i] != ".":
            return i
        i += 1
        while i < len(masked) and (masked[i].isalnum() or masked[i] == "_"):
            i += 1
        while i < len(masked) and masked[i] in "({":
            close = match(masked, i)
            if close < 0:
                return len(masked)
            i = close + 1
            while i < len(masked) and masked[i] == " ":
                i += 1


# MARK: Scanner


def scan_snapshot(
    snap: SwiftFileSnapshot,
    hard: list[Finding],
    candidates: list[Finding],
    allowlisted: Counter,
) -> None:
    rel_path = snap.rel_path
    text = snap.text
    masked = snap.masked
    ln_at = snap.line_number
    theme_spans = lutty_theme_spans(masked)
    file_name = snap.path.name

    # 1. Raw font sizes: .font(.system(size: ...)) or Font.system(size: ...)
    if ".system" in masked:
        for m in _FONT_SYS_RE.finditer(masked):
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
            ln = ln_at(m.start())
            end_idx = pe + 1
            if text.startswith(".font", m.start()) and end_idx < len(text) and text[end_idx] == ")":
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
    if "Color" in masked:
        for m in _COLOR_CALL_RE.finditer(masked):
            if in_spans(m.start(), theme_spans):
                allowlisted["lutty_theme_def"] += 1
                continue
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            labels = {k for k, _, _ in args if k is not None}
            if not (labels & _COLOR_ARG_LABELS):
                continue
            ln = ln_at(m.start())
            raw_call = text[m.start() : pe + 1]
            entry = match_allowlist(rel_path, "raw-color-literal", raw_call)
            if entry:
                allowlisted[entry.bucket] += 1
                continue
            hard.append(Finding("HARD", "raw-color-literal", rel_path, ln, _compact(raw_call)))

    # 3. Hex colour literals: 0xRRGGBB / 0xRRGGBBAA (outside strings/comments) and "#RRGGBB" / "#RRGGBBAA"
    if "0x" in masked:
        for m in _HEX_INT_RE.finditer(masked):
            if in_spans(m.start(), theme_spans):
                allowlisted["lutty_theme_def"] += 1
                continue
            ln = ln_at(m.start())
            line_text = snap.line_text(ln).strip()
            # Skip macOS Carbon FourCC / OSType signatures (e.g. `OSType = 0x4C545243`), which are 4-byte ASCII tags.
            if _OSTYPE_RE.search(line_text):
                continue
            entry = match_allowlist(rel_path, "raw-color-literal", line_text)
            if entry:
                allowlisted[entry.bucket] += 1
                continue
            hard.append(Finding("HARD", "raw-color-literal", rel_path, ln, f"hex colour {m.group(0)}: {_compact(line_text, 56)}"))

    if '"#' in text:
        for m in _HEX_STR_RE.finditer(text):
            if masked[m.start()] != '"':
                continue  # inside comment
            if in_spans(m.start(), theme_spans):
                allowlisted["lutty_theme_def"] += 1
                continue
            ln = ln_at(m.start())
            line_text = snap.line_text(ln).strip()
            entry = match_allowlist(rel_path, "raw-color-literal", line_text)
            if entry:
                allowlisted[entry.bucket] += 1
                continue
            hard.append(Finding("HARD", "raw-color-literal", rel_path, ln, f'hex string "{m.group(1)}": {_compact(line_text, 52)}'))

    # 4. Raw NSColor(...)
    if "NSColor" in masked:
        for m in _NSCOLOR_RE.finditer(masked):
            if in_spans(m.start(), theme_spans):
                allowlisted["lutty_theme_def"] += 1
                continue
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            ln = ln_at(m.start())
            raw_call = text[m.start() : pe + 1]
            entry = match_allowlist(rel_path, "raw-nscolor", raw_call)
            if entry:
                allowlisted[entry.bucket] += 1
                continue
            hard.append(Finding("HARD", "raw-nscolor", rel_path, ln, _compact(raw_call)))

    # 5. Un-tokenised corner radii
    for pat, mode, needle in _RADIUS_PATTERNS:
        if needle not in masked:
            continue
        for m in pat.finditer(masked):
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

            ln = ln_at(m.start())
            raw_call = text[m.start() : pe + 1]
            for expr in radius_exprs:
                e_s = expr.strip()
                if "LuttyTheme." in e_s:
                    continue
                if file_name in FORWARDED_RADIUS_FILES and e_s == "cornerRadius":
                    continue
                is_lit = contains_numeric_literal(e_s)
                # Geometric half-height pill/capsule (`height / 2`) counts as dynamic so allowlist matches cleanly
                if _HALF_HEIGHT_RE.search(e_s):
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


def scan_text_and_motion(
    snap: SwiftFileSnapshot,
    hard: list[Finding],
    candidates: list[Finding],
    allowlisted: Counter,
) -> None:
    """Words are at least 11 pt and never dimmed, and state changes respect Reduce Motion."""
    text, masked, rel_path = snap.text, snap.masked, snap.rel_path

    def add(index: int, kind: str, snippet: str, advice: str) -> None:
        entry = match_allowlist(rel_path, kind, snippet)
        if entry:
            allowlisted[entry.bucket] += 1
            return
        hard.append(Finding("HARD", kind, rel_path, snap.line_number(index), f"{_compact(snippet)} ({advice})"))

    for m in _SMALL_FONT_RE.finditer(masked):
        close = match(masked, masked.index("(", m.start()))
        if close < 0 or not _applies_to_words(masked, m.start()):
            continue
        if m.group(1) == "eyebrowFont":
            _, begin = modified_view(masked, m.start())
            chain = text[begin : _statement_end(masked, close + 1)]
            words = [w for w in re.findall(r'"([^"\\]*)"', chain) if re.search(r"[A-Za-z]", w)]
            if _UPPERCASE_RE.search(chain) or (words and all(w == w.upper() for w in words)):
                continue
            advice = "eyebrowFont is for uppercase group labels; use microFont"
        else:
            advice = "miniGlyphFont is for symbols; use microFont for words"
        add(m.start(), "small-font-text", text[m.start() : close + 1], advice)

    if ".opacity" in masked:
        for m in _FOREGROUND_RE.finditer(masked):
            close = match(masked, m.end() - 1)
            if close < 0 or not _DIMMED_TEXT_COLOR_RE.search(masked, m.end(), close):
                continue
            if _applies_to_words(masked, m.start()):
                add(m.start(), "dimmed-text", text[m.start() : close + 1],
                    "dimmed text fails contrast; use secondary or muted at full strength")

    theme_spans = lutty_theme_spans(masked)
    for m in _SYSTEM_COLOR_RE.finditer(masked):
        if not in_spans(m.start(), theme_spans):
            add(m.start(), "system-colour", text[m.start() : m.end()],
                "use a LuttyTheme colour: accent, warning, error, success, live, guide or marker")

    for m in _BARE_ANIMATION_RE.finditer(masked):
        close = match(masked, m.end() - 1)
        argument = masked[m.end() : close] if close > 0 and masked[m.end() - 1] == "(" else ""
        if not _REDUCE_MOTION_RE.search(argument):
            add(m.start(), "bare-animation", text[m.start() : max(close + 1, m.end())],
                "use luttyWithAnimation, which respects Reduce Motion")


def scan_file(
    rel_path: str,
    text: str,
    hard: list[Finding],
    candidates: list[Finding],
    allowlisted: Counter,
) -> None:
    snap = SwiftFileSnapshot(pathlib.Path(rel_path), rel_path, text)
    scan_snapshot(snap, hard, candidates, allowlisted)
    scan_text_and_motion(snap, hard, candidates, allowlisted)


def check(
    root: pathlib.Path,
    cache: SwiftSourceCache | None = None,
    *,
    changed_paths: set[str] | None = None,
) -> ScanResult:
    root = pathlib.Path(root)
    if cache is None:
        app_dir = root / APP
        if not app_dir.is_dir():
            raise SystemExit(f"error: {app_dir} not found")
        cache = SwiftSourceCache.from_repo(root, include_non_ui=False)

    hard: list[Finding] = []
    candidates: list[Finding] = []
    allowlisted: Counter = Counter()
    snaps = cache.ui_files(changed_paths=changed_paths)
    for snap in snaps:
        scan_snapshot(snap, hard, candidates, allowlisted)
        scan_text_and_motion(snap, hard, candidates, allowlisted)
    return ScanResult(len(snaps), hard, candidates, allowlisted)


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
    (
        "symbol font on words, even through a container, is caught",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Text("Hi").bold().font(LuttyTheme.miniGlyphFont)
                HStack { Image(systemName: "x"); Text(name) }.font(LuttyTheme.miniGlyphFont)
                Image(systemName: "x").font(LuttyTheme.miniGlyphFont)
            }
        }
        """,
        2,
        0,
        "small-font-text",
    ),
    (
        "eyebrow font passes on uppercase labels only",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Text("ON AIR").font(LuttyTheme.eyebrowFont)
                Text(group).font(LuttyTheme.eyebrowFont).textCase(.uppercase)
                Text("Ready").font(LuttyTheme.eyebrowFont)
            }
        }
        """,
        1,
        0,
        "small-font-text",
    ),
    (
        "dimmed text caught; dimmed symbols and full-strength text pass",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Text("Hi")
                    .foregroundStyle(on ? LuttyTheme.primary : LuttyTheme.secondary.opacity(0.65))
                Image(systemName: "x").foregroundStyle(LuttyTheme.secondary.opacity(0.65))
                Text("Hi").foregroundStyle(LuttyTheme.muted)
            }
        }
        """,
        1,
        0,
        "dimmed-text",
    ),
    (
        "bare withAnimation caught; Reduce Motion forms pass",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button("A") { withAnimation(.easeOut) { open = true } }
                Button("B") { withAnimation { open = true } }
                Button("C") { withAnimation(reduceMotion ? nil : .easeOut) { open = true } }
                Button("D") { luttyWithAnimation(.easeOut) { open = true } }
            }
        }
        """,
        2,
        0,
        "bare-animation",
    ),
    (
        "system hues caught; theme, black and white pass",
        "Sample.swift",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Text("A").foregroundStyle(.orange)
                Circle().fill(Color.cyan.opacity(0.5))
                Text("B").foregroundStyle(Color.accentColor)
                Text("C").foregroundStyle(LuttyTheme.warning)
                Text("D").foregroundStyle(.white)
                Button("E") { perform(.redo) }
            }
        }
        """,
        3,
        0,
        "system-colour",
    ),
]


def self_test(*, quiet: bool = False) -> int:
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
            target.write_text(source, encoding="utf-8")
            res = check(pathlib.Path(tmp))
            ok = len(res.hard) == exp_hard and len(res.candidates) == exp_cand
            if ok and exp_kind is not None:
                all_kinds = [f.kind for f in res.hard + res.candidates]
                ok = exp_kind in all_kinds
            status = "PASS" if ok else "FAIL"
            if not quiet:
                print(f"self-test: {name}: {status}")
            if not ok:
                if not quiet:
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


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--root",
        type=pathlib.Path,
        default=DEFAULT_REPO_ROOT,
        help="Repository root containing Sources/LuttyApp (default: repository root)",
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
    options = parser.parse_args(argv)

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


__all__ = [
    "APP",
    "UI_DIRS",
    "AllowlistEntry",
    "ALLOWLIST",
    "FORWARDED_RADIUS_FILES",
    "Finding",
    "ScanResult",
    "mask",
    "match",
    "line_number",
    "split_top_level_args",
    "lutty_theme_spans",
    "in_spans",
    "match_allowlist",
    "contains_numeric_literal",
    "scan_snapshot",
    "scan_file",
    "check",
    "SELF_TEST_CASES",
    "self_test",
    "print_report",
    "main",
]
