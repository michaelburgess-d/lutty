#!/usr/bin/env python3
"""UX-202 / UX-003 static accessibility and tooltip audit for Sources/LuttyApp/.

No build needed. Reads Sources/LuttyApp/**/*.swift and flags:
  1. Interactive controls likely missing an accessibility label or help text.
  2. Statically visible empty tooltip bodies, empty accessibility labels/hints,
     and generic section-header tooltip boilerplate ("Expands/Collapses this section").

Distinguishes hard violations from heuristic candidates:
  * HARD violations (statically certain gaps):
      - `empty-option-tooltip`: `.optionTooltip(..., detail: "")` (or whitespace-only).
      - `empty-help`: `.help("")` (or whitespace-only).
      - `empty-ax-label` / `empty-ax-hint`: `.accessibilityLabel("")` or `.accessibilityHint("")`.
      - `empty-wrapper-detail`: `LuttyIconButton`, `LuttyIconMenu`, `TrayIconButton`,
        `TrayIconMenu`, or `LuttySegments` passing an explicit empty/nil `detail:`.
      - `empty-wrapper-title`: Lutty control wrapper given an empty literal title `""`.
      - `generic-disclosure-tooltip`: literal "Expands this section" / "Collapses this section"
        copy targeted for removal by UX-003.
      - `icon-control-missing-ax-label`: raw `Button` or `Menu` whose label closure
        renders only `Image(...)` / shapes / `RailIcon` / `TrayIconGlyph` (no `Text`,
        `Label`, or custom subview) with no `.accessibilityLabel(...)` on its modifier chain.
      - `empty-title-missing-ax-label`: `Button`/`Menu`/`Picker`/`Toggle`/`Stepper`/
        `TextField`/`SecureField`/`ColorPicker` initialized with `""` and no `.accessibilityLabel`.
      - `slider-missing-ax-label`: `Slider(...)` with no `label:` argument/closure (or empty
        label) and no `.accessibilityLabel(...)`.
      - `text-editor-missing-ax-label`: `TextEditor(...)` (which has no SwiftUI title parameter)
        with no `.accessibilityLabel(...)` on its modifier chain.
  * CANDIDATE findings (needs human judgement):
      - `omitted-tooltip-detail`: `LuttyIconButton`, `LuttyIconMenu`, `TrayIconButton`,
        `TrayIconMenu`, or `LuttySegments` omitting `detail:` (defaults to `""` in
        `EditorControls.swift`) with no outer `.optionTooltip`/`.help`/`.accessibilityHint`.
        Modal Cancel/OK buttons, helper forwarders, or UX-003 allowlisted items (colour
        swatches, font names) may be intentional.
      - `custom-control-missing-ax-label`: raw `Button` or `Menu` whose label closure invokes
        a helper/custom view (no inline `Text`/`Label`) and has no `.accessibilityLabel` on
        the outer modifier chain; the custom view may provide text or AX labels internally.
      - `icon-control-missing-help`: non-menu raw `Button` or `Menu` with an `Image(...)`-only
        label and no `.optionTooltip`, `.help`, or `.accessibilityHint` on its modifier chain.
      - `tap-gesture-missing-ax`: `.onTapGesture` whose modifier chain has neither
        `.accessibilityLabel`, `.accessibilityAddTraits`, nor `.accessibilityAction`
        (canvas/backdrop taps vs interactive tiles need human judgement).

Heuristic limits (static Swift scanning without swiftc / SwiftSyntax):
  * Does not resolve types, view-modifier extensions, or child view bodies across files:
    a custom modifier (e.g. `.myCardChrome()`) or custom subview inside a `Button` label
    may supply `.accessibilityLabel`, `Text`, or `.optionTooltip` internally.
  * Dynamic tooltip expressions (e.g. `detail: item.summary` or `detail: detail ?? ""`)
    cannot be checked for runtime emptiness; pair this static pass with the UI-capture
    AX dump check (`Scripts/ui-capture/lutty_ui.py`).
  * SwiftUI `Button("Title")` / `Toggle("Title")` / `Picker("Title")` derive AX labels from
    their title argument; this script does not evaluate whether a dynamic string variable
    could be empty at runtime.
  * Chained modifiers broken across conditional helper functions (e.g. `applyTooltip(button)`)
    are not traced back to the underlying control.

Exit codes:
  * Default (report-only inventory mode): always exits 0 after reporting findings
    and baseline counts (exits 1 only on invalid --root or --self-test failure).
  * --check:  exits 1 if any HARD violation is found, else 0.
  * --strict: exits 1 if any HARD violation or CANDIDATE is found, else 0.

Usage:
  python3 Scripts/check_accessibility.py              # report-only baseline inventory (exit 0)
  python3 Scripts/check_accessibility.py --summary    # baseline counts only (exit 0)
  python3 Scripts/check_accessibility.py --check      # fail (exit 1) on HARD violations
  python3 Scripts/check_accessibility.py --strict     # fail (exit 1) on HARD or CANDIDATE
  python3 Scripts/check_accessibility.py --self-test  # verify detection on synthetic fixtures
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

# Wrapper definition files where internal forwarding (e.g. `detail ?? ""` inside LuttyIconButton)
# is expected; call sites across Sources/LuttyApp/ are audited instead.
WRAPPER_DEF_FILES: frozenset[str] = frozenset({
    "EditorControls.swift",
    "LuttyChromeKit.swift",
    "LuttySettingsRows.swift",
    "LuttySliders.swift",
    "OptionTooltip.swift",
})

# Built-in non-text visual primitives allowed inside a purely graphical label closure
# (used to distinguish pure icon/shape labels from custom subviews that may contain Text).
PURE_VISUAL_PRIMITIVES: frozenset[str] = frozenset({
    "Image",
    "Circle",
    "Ellipse",
    "Rectangle",
    "RoundedRectangle",
    "UnevenRoundedRectangle",
    "Capsule",
    "Color",
    "Divider",
    "Spacer",
    "Path",
    "ZStack",
    "HStack",
    "VStack",
    "Group",
    "EmptyView",
    "LinearGradient",
    "RadialGradient",
    "AngularGradient",
    "RailIcon",
    "TrayIconGlyph",
})


@dataclass(frozen=True)
class AllowlistRule:
    """Explicit per-site exception for future waves (e.g. colour swatches, canvas backdrops)."""

    path_suffix: str
    match_substring: str
    reason: str


# Kept empty in baseline for honest counts. Future waves can record audited UX-003/UX-202
# exceptions (such as colour swatches or font-name pickers) with a one-line justification.
SITE_ALLOWLIST: tuple[AllowlistRule, ...] = ()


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
    """Split a Swift argument list at top-level commas into (label, raw_value, masked_value)."""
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


def consume_modifier_chain(masked: str, pos: int) -> int:
    """Starting just after a SwiftUI view expression, return end index of its chained `.modifier(...)` calls."""
    n = len(masked)
    end = pos
    while True:
        p = end
        while p < n and masked[p] in " \t\n":
            p += 1
        if p >= n or masked[p] != ".":
            break
        m = re.match(r"\.[A-Za-z_][A-Za-z0-9_]*", masked[p:])
        if not m:
            break
        p += m.end()
        while p < n and masked[p] in " \t":
            p += 1
        if p < n and masked[p] == "(":
            close = match(masked, p)
            if close < 0:
                break
            p = close + 1
        while True:
            q = p
            while q < n and masked[q] in " \t":
                q += 1
            if q < n and masked[q] == "{":
                close = match(masked, q)
                if close < 0:
                    break
                p = close + 1
                r = p
                while r < n and masked[r] in " \t\n":
                    r += 1
                lbl = re.match(r"[A-Za-z_][A-Za-z0-9_]*\s*:", masked[r:])
                if lbl:
                    s = r + lbl.end()
                    while s < n and masked[s] in " \t\n":
                        s += 1
                    if s < n and masked[s] == "{":
                        p = s
                        continue
            break
        end = p
    return end


def menu_content_spans(masked: str) -> list[tuple[int, int]]:
    """Return (start, end) spans of Menu/contextMenu/CommandMenu/CommandGroup content closures."""
    spans: list[tuple[int, int]] = []
    for m in re.finditer(r"\b(Menu|CommandMenu|CommandGroup)\b", masked):
        if m.start() > 0 and masked[m.start() - 1] == ".":
            continue
        p = m.end()
        while p < len(masked) and masked[p] in " \t\n":
            p += 1
        if p < len(masked) and masked[p] == "(":
            close = match(masked, p)
            if close < 0:
                continue
            args_m = masked[p + 1 : close]
            if "content:" in args_m:
                spans.append((p + 1, close))
                continue
            p = close + 1
            while p < len(masked) and masked[p] in " \t\n":
                p += 1
        if p < len(masked) and masked[p] == "{":
            close = match(masked, p)
            if close > 0:
                spans.append((p + 1, close))

    for m in re.finditer(r"\.contextMenu\b", masked):
        p = m.end()
        while p < len(masked) and masked[p] in " \t\n":
            p += 1
        if p < len(masked) and masked[p] == "(":
            close = match(masked, p)
            if close > 0:
                spans.append((p + 1, close))
                p = close + 1
                while p < len(masked) and masked[p] in " \t\n":
                    p += 1
        if p < len(masked) and masked[p] == "{":
            close = match(masked, p)
            if close > 0:
                spans.append((p + 1, close))

    for m in re.finditer(r"\b(?:LuttyIconMenu|TrayIconMenu)\s*\(", masked):
        close = match(masked, m.end() - 1)
        if close < 0:
            continue
        p = close + 1
        while p < len(masked) and masked[p] in " \t\n":
            p += 1
        if p < len(masked) and masked[p] == "{":
            c2 = match(masked, p)
            if c2 > 0:
                spans.append((p + 1, c2))
    return spans


def in_any_span(index: int, spans: list[tuple[int, int]]) -> bool:
    return any(lo <= index < hi for lo, hi in spans)


def is_empty_string_literal(raw: str) -> bool:
    s = raw.strip()
    m = re.fullmatch(r'"((?:[^"\\]|\\.)*)"', s)
    return m is not None and m.group(1).strip() == ""


def is_empty_closure_literal(raw: str) -> bool:
    """True for `{ _ in "" }` or `{ "" }` style empty detail closures."""
    s = " ".join(raw.strip().split())
    return bool(re.fullmatch(r'\{\s*(?:[A-Za-z0-9_,()\s]+\bin\s+)?(?:return\s+)?"\s*"\s*\}', s))


def _compact(text: str, limit: int = 72) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= limit else flat[: limit - 1] + "…"


def site_allowlisted(rel_path: str, snippet: str) -> str | None:
    for rule in SITE_ALLOWLIST:
        if rel_path.endswith(rule.path_suffix) and rule.match_substring in snippet:
            return rule.reason
    return None


def has_ax_label(chain_m: str) -> bool:
    return bool(re.search(r"\.accessibilityLabel\s*\(", chain_m))


def is_ax_hidden(chain_m: str, chain_r: str) -> bool:
    return bool(re.search(r"\.accessibilityHidden\s*\(\s*true\s*\)", chain_r))


def has_help_or_tooltip(chain_m: str) -> bool:
    return bool(re.search(r"\.(optionTooltip|help|accessibilityHint)\s*\(", chain_m))


def label_closure_has_custom_subview(label_m: str) -> bool:
    """True if the label closure calls a capitalized view type or helper function not in PURE_VISUAL_PRIMITIVES."""
    for m in re.finditer(r"(?<![.\w])([A-Za-z_][A-Za-z0-9_]*)\s*(?:\(|\{)", label_m):
        name = m.group(1)
        if name in ("if", "else", "switch", "case", "let", "var", "for", "while", "return", "in"):
            continue
        if name in PURE_VISUAL_PRIMITIVES:
            continue
        return True
    for ln in label_m.splitlines():
        s = ln.strip()
        if not s or s.startswith(".") or s.startswith("}") or s.startswith("{"):
            continue
        if re.fullmatch(r"(?:self\.)?[a-z_][A-Za-z0-9_]*", s):
            return True
    return False


# MARK: Scanner


def scan_file(rel_path: str, text: str, hard: list[Finding], candidates: list[Finding],
              allowlisted: Counter[str]) -> None:
    masked = mask(text)
    file_name = pathlib.Path(rel_path).name
    in_wrapper_def = file_name in WRAPPER_DEF_FILES
    menus = menu_content_spans(masked)

    # 1. Empty .optionTooltip(..., detail: ""), .help(""), .accessibilityLabel(""), .accessibilityHint("")
    if not in_wrapper_def:
        for m in re.finditer(r"\.optionTooltip\s*\(", masked):
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            arg_map = {k: r for k, r, _ in args if k is not None}
            ln = line_number(text, m.start())
            raw_call = text[m.start() : pe + 1]
            if site_allowlisted(rel_path, raw_call):
                allowlisted["site_allowlist"] += 1
                continue
            if "detail" in arg_map and is_empty_string_literal(arg_map["detail"]):
                hard.append(Finding(
                    "HARD",
                    "empty-option-tooltip",
                    rel_path,
                    ln,
                    f".optionTooltip({_compact(raw_call[15:-1], 56)}) has empty detail body",
                ))
            if args and args[0][0] is None and is_empty_string_literal(args[0][1]):
                hard.append(Finding(
                    "HARD",
                    "empty-option-tooltip",
                    rel_path,
                    ln,
                    ".optionTooltip has empty title",
                ))

        for m in re.finditer(r"\.(help|accessibilityLabel|accessibilityHint)\s*\(", masked):
            mod = m.group(1)
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            raw_arg = text[ps + 1 : pe].strip()
            if is_empty_string_literal(raw_arg):
                ln = line_number(text, m.start())
                kind = {
                    "help": "empty-help",
                    "accessibilityLabel": "empty-ax-label",
                    "accessibilityHint": "empty-ax-hint",
                }[mod]
                hard.append(Finding("HARD", kind, rel_path, ln, f'.{mod}("") is empty'))

    # 2. Generic UX-003 disclosure tooltip boilerplate ("Expands this section" / "Collapses this section")
    for m in re.finditer(r'"([^"\n]*(?:Expands|Collapses)\s+this\s+section[^"\n]*)"', text):
        if masked[m.start()] != '"':
            continue
        ln = line_number(text, m.start())
        hard.append(Finding(
            "HARD",
            "generic-disclosure-tooltip",
            rel_path,
            ln,
            f'generic section tooltip "{_compact(m.group(1), 56)}" (UX-003)',
        ))

    # 3. Lutty tooltip-emitting wrappers: empty title / empty detail / omitted detail
    if not in_wrapper_def:
        tooltip_wrappers = (
            "LuttyIconButton",
            "LuttyIconMenu",
            "TrayIconButton",
            "TrayIconMenu",
            "LuttySegments",
        )
        for m in re.finditer(r"\b(" + "|".join(tooltip_wrappers) + r")\s*\(", masked):
            comp = m.group(1)
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            arg_map = {k: r for k, r, _ in args if k is not None}
            end_expr = pe + 1
            while True:
                q = end_expr
                while q < len(masked) and masked[q] in " \t\n":
                    q += 1
                if q < len(masked) and masked[q] == "{":
                    c2 = match(masked, q)
                    if c2 < 0:
                        break
                    end_expr = c2 + 1
                    continue
                break
            chain_end = consume_modifier_chain(masked, end_expr)
            chain_m = masked[end_expr:chain_end]
            chain_r = text[end_expr:chain_end]
            ln = line_number(text, m.start())
            raw_call = text[m.start() : pe + 1]

            if site_allowlisted(rel_path, raw_call):
                allowlisted["site_allowlist"] += 1
                continue

            title_raw = arg_map.get("title", args[0][1] if args and args[0][0] is None else "")
            if is_empty_string_literal(title_raw) and not has_ax_label(chain_m):
                hard.append(Finding(
                    "HARD",
                    "empty-wrapper-title",
                    rel_path,
                    ln,
                    f'{comp} has empty title "" and no .accessibilityLabel',
                ))

            if "detail" in arg_map:
                det_raw = arg_map["detail"].strip()
                is_empty = (
                    is_empty_string_literal(det_raw)
                    or det_raw == "nil"
                    or (comp == "LuttySegments" and is_empty_closure_literal(det_raw))
                )
                if is_empty and not has_help_or_tooltip(chain_m):
                    hard.append(Finding(
                        "HARD",
                        "empty-wrapper-detail",
                        rel_path,
                        ln,
                        f"{comp}(title: {_compact(title_raw, 36)}) passes empty detail: {det_raw}",
                    ))
            else:
                if not has_help_or_tooltip(chain_m) and not is_ax_hidden(chain_m, chain_r):
                    candidates.append(Finding(
                        "CANDIDATE",
                        "omitted-tooltip-detail",
                        rel_path,
                        ln,
                        f"{comp}(title: {_compact(title_raw, 36)}) omits detail: (empty tooltip body at runtime)",
                    ))

    # 4. Raw SwiftUI Button / Menu
    if not in_wrapper_def:
        for m in re.finditer(r"\b(Button|Menu)\b", masked):
            if m.start() > 0 and masked[m.start() - 1] == ".":
                continue
            kind = m.group(1)
            pos = m.end()
            while pos < len(masked) and masked[pos] in " \t\n":
                pos += 1
            if pos >= len(masked):
                continue

            is_in_menu = in_any_span(m.start(), menus)
            label_span: tuple[int, int] | None = None
            first_pos_arg: str | None = None
            expr_end = -1

            if masked[pos] == "(":
                end_p = match(masked, pos)
                if end_p < 0:
                    continue
                args = split_top_level_args(masked[pos + 1 : end_p], text[pos + 1 : end_p])
                if args and args[0][0] is None:
                    first_pos_arg = args[0][1]
                expr_end = end_p + 1
                p2 = expr_end
                while p2 < len(masked) and masked[p2] in " \t\n":
                    p2 += 1
                if p2 < len(masked) and masked[p2] == "{":
                    end_c = match(masked, p2)
                    if end_c < 0:
                        continue
                    expr_end = end_c + 1
                    args_m = masked[pos + 1 : end_p]
                    if re.search(r"\b(action|content)\s*:", args_m) and first_pos_arg is None:
                        label_span = (p2 + 1, end_c)
                    elif first_pos_arg is None:
                        # Button(role: .destructive) { action } label: { label }
                        p3 = end_c + 1
                        while p3 < len(masked) and masked[p3] in " \t\n":
                            p3 += 1
                        if masked.startswith("label:", p3):
                            p3 += 6
                            while p3 < len(masked) and masked[p3] in " \t\n":
                                p3 += 1
                            if p3 < len(masked) and masked[p3] == "{":
                                end_l = match(masked, p3)
                                if end_l < 0:
                                    continue
                                label_span = (p3 + 1, end_l)
                                expr_end = end_l + 1
            elif masked[pos] == "{":
                end_c = match(masked, pos)
                if end_c < 0:
                    continue
                expr_end = end_c + 1
                p2 = expr_end
                while p2 < len(masked) and masked[p2] in " \t\n":
                    p2 += 1
                if masked.startswith("label:", p2):
                    p2 += 6
                    while p2 < len(masked) and masked[p2] in " \t\n":
                        p2 += 1
                    if p2 < len(masked) and masked[p2] == "{":
                        end_l = match(masked, p2)
                        if end_l < 0:
                            continue
                        label_span = (p2 + 1, end_l)
                        expr_end = end_l + 1

            if expr_end < 0:
                continue

            chain_end = consume_modifier_chain(masked, expr_end)
            chain_m = masked[expr_end:chain_end]
            chain_r = text[expr_end:chain_end]
            if is_ax_hidden(chain_m, chain_r):
                continue

            ln = line_number(text, m.start())

            if first_pos_arg is not None and is_empty_string_literal(first_pos_arg):
                if not has_ax_label(chain_m):
                    hard.append(Finding(
                        "HARD",
                        "empty-title-missing-ax-label",
                        rel_path,
                        ln,
                        f'{kind}("") has empty title and no .accessibilityLabel',
                    ))
                continue

            if label_span is None:
                continue

            lm = masked[label_span[0] : label_span[1]]
            lt = text[label_span[0] : label_span[1]]
            if site_allowlisted(rel_path, lt):
                allowlisted["site_allowlist"] += 1
                continue

            has_inline_text = bool(re.search(r"\b(Text|Label)\s*\(", lm)) or "configuration.label" in lm
            if has_inline_text:
                continue

            is_custom = label_closure_has_custom_subview(lm)
            if not has_ax_label(chain_m):
                if not is_custom:
                    hard.append(Finding(
                        "HARD",
                        "icon-control-missing-ax-label",
                        rel_path,
                        ln,
                        f"raw {kind} label has no Text/Label (`{_compact(lt, 48)}`) and no .accessibilityLabel",
                    ))
                else:
                    candidates.append(Finding(
                        "CANDIDATE",
                        "custom-control-missing-ax-label",
                        rel_path,
                        ln,
                        f"raw {kind} delegates label (`{_compact(lt, 48)}`) with no outer .accessibilityLabel",
                    ))

            if not is_in_menu and not is_custom and "Image(" in lm and not has_help_or_tooltip(chain_m):
                candidates.append(Finding(
                    "CANDIDATE",
                    "icon-control-missing-help",
                    rel_path,
                    ln,
                    f"raw icon {kind} (`{_compact(lt, 48)}`) has no .optionTooltip, .help, or .accessibilityHint",
                ))

    # 5. Empty-title Picker / Toggle / Stepper / TextField / SecureField / ColorPicker
    if not in_wrapper_def:
        for m in re.finditer(r"\b(Picker|Toggle|Stepper|TextField|SecureField|ColorPicker)\s*\(", masked):
            comp = m.group(1)
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            end_expr = pe + 1
            while True:
                q = end_expr
                while q < len(masked) and masked[q] in " \t\n":
                    q += 1
                if q < len(masked) and masked[q] == "{":
                    c2 = match(masked, q)
                    if c2 < 0:
                        break
                    end_expr = c2 + 1
                    continue
                break
            chain_end = consume_modifier_chain(masked, end_expr)
            chain_m = masked[end_expr:chain_end]
            chain_r = text[end_expr:chain_end]
            if is_ax_hidden(chain_m, chain_r):
                continue
            if args and args[0][0] is None and is_empty_string_literal(args[0][1]) and not has_ax_label(chain_m):
                ln = line_number(text, m.start())
                hard.append(Finding(
                    "HARD",
                    "empty-title-missing-ax-label",
                    rel_path,
                    ln,
                    f'{comp}("") has empty title and no .accessibilityLabel',
                ))

    # 6. Slider without label: argument / trailing label closure AND without .accessibilityLabel
    if not in_wrapper_def:
        for m in re.finditer(r"\bSlider\s*\(", masked):
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            arg_map = {k: (r, mk) for k, r, mk in args if k is not None}
            end_expr = pe + 1
            has_trailing_label = False
            trailing_m = ""
            q = end_expr
            while q < len(masked) and masked[q] in " \t\n":
                q += 1
            if q < len(masked) and masked[q] == "{":
                c2 = match(masked, q)
                if c2 > 0:
                    has_trailing_label = True
                    trailing_m = masked[q + 1 : c2]
                    end_expr = c2 + 1
            chain_end = consume_modifier_chain(masked, end_expr)
            chain_m = masked[end_expr:chain_end]
            chain_r = text[end_expr:chain_end]
            if is_ax_hidden(chain_m, chain_r) or has_ax_label(chain_m):
                continue
            has_nonempty_label = False
            if "label" in arg_map:
                if "EmptyView" not in arg_map["label"][1]:
                    has_nonempty_label = True
            elif has_trailing_label:
                if "EmptyView" not in trailing_m and trailing_m.strip():
                    has_nonempty_label = True
            if not has_nonempty_label:
                ln = line_number(text, m.start())
                hard.append(Finding(
                    "HARD",
                    "slider-missing-ax-label",
                    rel_path,
                    ln,
                    f"Slider({_compact(text[ps + 1 : pe], 48)}) has no label closure and no .accessibilityLabel",
                ))

    # 7. TextEditor without .accessibilityLabel
    if not in_wrapper_def:
        for m in re.finditer(r"\bTextEditor\s*\(", masked):
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            chain_end = consume_modifier_chain(masked, pe + 1)
            chain_m = masked[pe + 1 : chain_end]
            chain_r = text[pe + 1 : chain_end]
            if is_ax_hidden(chain_m, chain_r) or has_ax_label(chain_m):
                continue
            ln = line_number(text, m.start())
            hard.append(Finding(
                "HARD",
                "text-editor-missing-ax-label",
                rel_path,
                ln,
                f"TextEditor({_compact(text[ps + 1 : pe], 44)}) has no .accessibilityLabel",
            ))

    # 8. .onTapGesture without accessibilityLabel / isButton / accessibilityAction on same chain
    if not in_wrapper_def:
        for m in re.finditer(r"\.onTapGesture\b", masked):
            p = m.end()
            while p < len(masked) and masked[p] in " \t":
                p += 1
            if p < len(masked) and masked[p] == "(":
                c = match(masked, p)
                if c > 0:
                    p = c + 1
            while p < len(masked) and masked[p] in " \t":
                p += 1
            if p < len(masked) and masked[p] == "{":
                c = match(masked, p)
                if c > 0:
                    p = c + 1
            after_end = consume_modifier_chain(masked, p)
            back_start = max(0, m.start() - 350)
            depth = 0
            for idx in range(m.start() - 1, back_start - 1, -1):
                c = masked[idx]
                if c in ")}]":
                    depth += 1
                elif c in "({[":
                    if depth == 0:
                        back_start = idx + 1
                        break
                    depth -= 1
            chain_m = masked[back_start:after_end]
            chain_r = text[back_start:after_end]
            if is_ax_hidden(chain_m, chain_r):
                continue
            if re.search(r"\.(accessibilityLabel|accessibilityAddTraits|accessibilityAction|accessibilityElement)\s*\(", chain_m):
                continue
            if site_allowlisted(rel_path, chain_r):
                allowlisted["site_allowlist"] += 1
                continue
            ln = line_number(text, m.start())
            candidates.append(Finding(
                "CANDIDATE",
                "tap-gesture-missing-ax",
                rel_path,
                ln,
                ".onTapGesture has no .accessibilityLabel, .accessibilityAddTraits, or .accessibilityAction on chain",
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


SELF_TEST_CASES: list[tuple[str, str, int, int, str | None]] = [
    (
        "empty .optionTooltip detail caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Text("Hi").optionTooltip("Title", detail: "")
            }
        }
        """,
        1,
        0,
        "empty-option-tooltip",
    ),
    (
        "empty .help(\"\") caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button("Save") {}.help("   ")
            }
        }
        """,
        1,
        0,
        "empty-help",
    ),
    (
        "generic section tooltip boilerplate caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            let s = "Expands this section."
            var body: some View { Text(s) }
        }
        """,
        1,
        0,
        "generic-disclosure-tooltip",
    ),
    (
        "raw icon Button missing accessibilityLabel and help",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button { } label: { Image(systemName: "sparkles") }
            }
        }
        """,
        1,
        1,
        "icon-control-missing-ax-label",
    ),
    (
        "raw icon Button with accessibilityLabel + optionTooltip passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button { } label: { Image(systemName: "sparkles") }
                    .accessibilityLabel("Enhance")
                    .optionTooltip("Enhance", detail: "Improves exposure and colour.")
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "Button(role: .destructive) with labeled icon passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button(role: .destructive) {
                    deleteItem()
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete item")
                .help("Removes the selected item.")
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "Button(role: .destructive) with unlabeled icon caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button(role: .destructive) {
                    deleteItem()
                } label: {
                    Image(systemName: "trash")
                }
                .help("Removes the selected item.")
            }
        }
        """,
        1,
        0,
        "icon-control-missing-ax-label",
    ),
    (
        "Slider missing label and accessibilityLabel caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            @State var v = 0.5
            var body: some View {
                Slider(value: $v, in: 0...1)
            }
        }
        """,
        1,
        0,
        "slider-missing-ax-label",
    ),
    (
        "Slider with trailing Text label passes clean",
        """
        import SwiftUI
        struct Demo: View {
            @State var v = 0.5
            var body: some View {
                Slider(value: $v, in: 0...1) { Text("Exposure") }.labelsHidden()
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "TextEditor missing accessibilityLabel caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            @State var t = ""
            var body: some View {
                TextEditor(text: $t).frame(height: 80)
            }
        }
        """,
        1,
        0,
        "text-editor-missing-ax-label",
    ),
    (
        "LuttyIconButton omitting detail caught as CANDIDATE",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                LuttyIconButton(title: "Mute Audio", systemImage: "speaker.slash") {}
            }
        }
        """,
        0,
        1,
        "omitted-tooltip-detail",
    ),
    (
        "LuttyIconButton with non-empty detail passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                LuttyIconButton(title: "Mute Audio", systemImage: "speaker.slash",
                                detail: "Mutes this clip in the export.") {}
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "LuttyIconButton with explicit empty detail caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                LuttyIconButton(title: "Mute Audio", systemImage: "speaker.slash", detail: "") {}
            }
        }
        """,
        1,
        0,
        "empty-wrapper-detail",
    ),
    (
        ".onTapGesture without AX modifiers caught as CANDIDATE",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                RoundedRectangle(cornerRadius: 6)
                    .onTapGesture { }
            }
        }
        """,
        0,
        1,
        "tap-gesture-missing-ax",
    ),
    (
        ".onTapGesture with accessibilityLabel passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                RoundedRectangle(cornerRadius: 6)
                    .accessibilityLabel("Select tile")
                    .onTapGesture { }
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
    for name, source, exp_hard, exp_cand, exp_kind in SELF_TEST_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = pathlib.Path(tmp) / APP
            app_dir.mkdir(parents=True)
            (app_dir / "Fixture.swift").write_text(source)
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
        f"accessibility inventory ({result.files_scanned} files): "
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
