"""UX-202 / UX-003 static accessibility and tooltip audit for Lutty UI targets.

No build needed. Reads UI target Swift sources via the shared `SwiftSourceCache` and flags:
  1. Interactive controls likely missing an accessibility label or help text.
  2. Statically visible empty tooltip bodies, empty accessibility labels/hints,
     and generic section-header tooltip boilerplate ("Expands/Collapses this section").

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
import sys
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

# Wrapper definition files where internal forwarding (e.g. `detail ?? ""` inside LuttyIconButton)
# is expected; call sites across UI targets are audited instead.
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

_MODIFIER_NAME_RE = re.compile(r"\.[A-Za-z_][A-Za-z0-9_]*")
_CLOSURE_LABEL_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*\s*:")
_MENU_DECL_RE = re.compile(r"\b(Menu|CommandMenu|CommandGroup)\b")
_CONTEXT_MENU_RE = re.compile(r"\.contextMenu\b")
_WRAPPER_MENU_RE = re.compile(r"\b(?:LuttyIconMenu|TrayIconMenu)\s*\(")
_EMPTY_STR_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')
_EMPTY_CLOSURE_RE = re.compile(r'\{\s*(?:[A-Za-z0-9_,()\s]+\bin\s+)?(?:return\s+)?"\s*"\s*\}')
_AX_LABEL_RE = re.compile(r"\.accessibilityLabel\s*\(")
_AX_HIDDEN_RE = re.compile(r"\.accessibilityHidden\s*\(\s*true\s*\)")
_HELP_OR_TOOLTIP_RE = re.compile(r"\.(optionTooltip|help|accessibilityHint)\s*\(")
_CUSTOM_CALL_RE = re.compile(r"(?<![.\w])([A-Za-z_][A-Za-z0-9_]*)\s*(?:\(|\{)")
_LOWER_PROP_RE = re.compile(r"(?:self\.)?[a-z_][A-Za-z0-9_]*")
_OPTION_TOOLTIP_RE = re.compile(r"\.optionTooltip\s*\(")
_HELP_AX_MOD_RE = re.compile(r"\.(help|accessibilityLabel|accessibilityHint)\s*\(")
_GENERIC_DISCLOSURE_RE = re.compile(r'"([^"\n]*(?:Expands|Collapses)\s+this\s+section[^"\n]*)"')
_TOOLTIP_WRAPPERS = (
    "LuttyIconButton",
    "LuttyIconMenu",
    "TrayIconButton",
    "TrayIconMenu",
    "LuttySegments",
)
_TOOLTIP_WRAPPER_RE = re.compile(r"\b(" + "|".join(_TOOLTIP_WRAPPERS) + r")\s*\(")
_BUTTON_MENU_RE = re.compile(r"\b(Button|Menu)\b")
_ACTION_CONTENT_RE = re.compile(r"\b(action|content)\s*:")
_INLINE_TEXT_RE = re.compile(r"\b(Text|Label)\s*\(")
_EMPTY_TITLE_CONTROL_RE = re.compile(r"\b(Picker|Toggle|Stepper|TextField|SecureField|ColorPicker)\s*\(")
_SLIDER_RE = re.compile(r"\bSlider\s*\(")
_TEXT_EDITOR_RE = re.compile(r"\bTextEditor\s*\(")
_TAP_GESTURE_RE = re.compile(r"\.onTapGesture\b")
_TAP_AX_RE = re.compile(r"\.(accessibilityLabel|accessibilityAddTraits|accessibilityAction|accessibilityElement)\s*\(")
_SWIFT_KEYWORDS = frozenset({"if", "else", "switch", "case", "let", "var", "for", "while", "return", "in"})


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
    allowlisted: Counter


# MARK: Helpers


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
        m = _MODIFIER_NAME_RE.match(masked, p)
        if not m:
            break
        p = m.end()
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
                lbl = _CLOSURE_LABEL_RE.match(masked, r)
                if lbl:
                    s = lbl.end()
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
    n = len(masked)
    if "Menu" in masked or "CommandGroup" in masked:
        for m in _MENU_DECL_RE.finditer(masked):
            if m.start() > 0 and masked[m.start() - 1] == ".":
                continue
            p = m.end()
            while p < n and masked[p] in " \t\n":
                p += 1
            if p < n and masked[p] == "(":
                close = match(masked, p)
                if close < 0:
                    continue
                args_m = masked[p + 1 : close]
                if "content:" in args_m:
                    spans.append((p + 1, close))
                    continue
                p = close + 1
                while p < n and masked[p] in " \t\n":
                    p += 1
            if p < n and masked[p] == "{":
                close = match(masked, p)
                if close > 0:
                    spans.append((p + 1, close))

    if ".contextMenu" in masked:
        for m in _CONTEXT_MENU_RE.finditer(masked):
            p = m.end()
            while p < n and masked[p] in " \t\n":
                p += 1
            if p < n and masked[p] == "(":
                close = match(masked, p)
                if close > 0:
                    spans.append((p + 1, close))
                    p = close + 1
                    while p < n and masked[p] in " \t\n":
                        p += 1
            if p < n and masked[p] == "{":
                close = match(masked, p)
                if close > 0:
                    spans.append((p + 1, close))

    if "IconMenu" in masked:
        for m in _WRAPPER_MENU_RE.finditer(masked):
            close = match(masked, m.end() - 1)
            if close < 0:
                continue
            p = close + 1
            while p < n and masked[p] in " \t\n":
                p += 1
            if p < n and masked[p] == "{":
                c2 = match(masked, p)
                if c2 > 0:
                    spans.append((p + 1, c2))
    return spans


def in_any_span(index: int, spans: list[tuple[int, int]]) -> bool:
    return any(lo <= index < hi for lo, hi in spans)


def is_empty_string_literal(raw: str) -> bool:
    s = raw.strip()
    m = _EMPTY_STR_RE.fullmatch(s)
    return m is not None and m.group(1).strip() == ""


def is_empty_closure_literal(raw: str) -> bool:
    """True for `{ _ in "" }` or `{ "" }` style empty detail closures."""
    s = " ".join(raw.strip().split())
    return bool(_EMPTY_CLOSURE_RE.fullmatch(s))


def _compact(text: str, limit: int = 72) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= limit else flat[: limit - 1] + "…"


def site_allowlisted(rel_path: str, snippet: str) -> str | None:
    for rule in SITE_ALLOWLIST:
        if rel_path.endswith(rule.path_suffix) and rule.match_substring in snippet:
            return rule.reason
    return None


def has_ax_label(chain_m: str) -> bool:
    return bool(_AX_LABEL_RE.search(chain_m))


def is_ax_hidden(chain_m: str, chain_r: str) -> bool:
    return bool(_AX_HIDDEN_RE.search(chain_r))


def has_help_or_tooltip(chain_m: str) -> bool:
    return bool(_HELP_OR_TOOLTIP_RE.search(chain_m))


def label_closure_has_custom_subview(label_m: str) -> bool:
    """True if the label closure calls a capitalized view type or helper function not in PURE_VISUAL_PRIMITIVES."""
    for m in _CUSTOM_CALL_RE.finditer(label_m):
        name = m.group(1)
        if name in _SWIFT_KEYWORDS or name in PURE_VISUAL_PRIMITIVES:
            continue
        return True
    for ln in label_m.splitlines():
        s = ln.strip()
        if not s or s.startswith(".") or s.startswith("}") or s.startswith("{"):
            continue
        if _LOWER_PROP_RE.fullmatch(s):
            return True
    return False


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
    n = len(masked)
    file_name = snap.path.name
    in_wrapper_def = file_name in WRAPPER_DEF_FILES
    menus = menu_content_spans(masked)

    # 1. Empty .optionTooltip(..., detail: ""), .help(""), .accessibilityLabel(""), .accessibilityHint("")
    if not in_wrapper_def:
        if ".optionTooltip" in masked:
            for m in _OPTION_TOOLTIP_RE.finditer(masked):
                ps = m.end() - 1
                pe = match(masked, ps)
                if pe < 0:
                    continue
                args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
                arg_map = {k: r for k, r, _ in args if k is not None}
                ln = ln_at(m.start())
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

        if ".help" in masked or ".accessibility" in masked:
            for m in _HELP_AX_MOD_RE.finditer(masked):
                mod = m.group(1)
                ps = m.end() - 1
                pe = match(masked, ps)
                if pe < 0:
                    continue
                raw_arg = text[ps + 1 : pe].strip()
                if is_empty_string_literal(raw_arg):
                    ln = ln_at(m.start())
                    kind = {
                        "help": "empty-help",
                        "accessibilityLabel": "empty-ax-label",
                        "accessibilityHint": "empty-ax-hint",
                    }[mod]
                    hard.append(Finding("HARD", kind, rel_path, ln, f'.{mod}("") is empty'))

    # 2. Generic UX-003 disclosure tooltip boilerplate ("Expands this section" / "Collapses this section")
    if "Expands" in text or "Collapses" in text:
        for m in _GENERIC_DISCLOSURE_RE.finditer(text):
            if masked[m.start()] != '"':
                continue
            ln = ln_at(m.start())
            hard.append(Finding(
                "HARD",
                "generic-disclosure-tooltip",
                rel_path,
                ln,
                f'generic section tooltip "{_compact(m.group(1), 56)}" (UX-003)',
            ))

    # 3. Lutty tooltip-emitting wrappers: empty title / empty detail / omitted detail
    if not in_wrapper_def and ("IconButton" in masked or "IconMenu" in masked or "LuttySegments" in masked):
        for m in _TOOLTIP_WRAPPER_RE.finditer(masked):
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
                while q < n and masked[q] in " \t\n":
                    q += 1
                if q < n and masked[q] == "{":
                    c2 = match(masked, q)
                    if c2 < 0:
                        break
                    end_expr = c2 + 1
                    continue
                break
            chain_end = consume_modifier_chain(masked, end_expr)
            chain_m = masked[end_expr:chain_end]
            chain_r = text[end_expr:chain_end]
            ln = ln_at(m.start())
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
    if not in_wrapper_def and ("Button" in masked or "Menu" in masked):
        for m in _BUTTON_MENU_RE.finditer(masked):
            if m.start() > 0 and masked[m.start() - 1] == ".":
                continue
            kind = m.group(1)
            pos = m.end()
            while pos < n and masked[pos] in " \t\n":
                pos += 1
            if pos >= n:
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
                while p2 < n and masked[p2] in " \t\n":
                    p2 += 1
                if p2 < n and masked[p2] == "{":
                    end_c = match(masked, p2)
                    if end_c < 0:
                        continue
                    expr_end = end_c + 1
                    args_m = masked[pos + 1 : end_p]
                    if _ACTION_CONTENT_RE.search(args_m) and first_pos_arg is None:
                        label_span = (p2 + 1, end_c)
                    elif first_pos_arg is None:
                        # Button(role: .destructive) { action } label: { label }
                        p3 = end_c + 1
                        while p3 < n and masked[p3] in " \t\n":
                            p3 += 1
                        if masked.startswith("label:", p3):
                            p3 += 6
                            while p3 < n and masked[p3] in " \t\n":
                                p3 += 1
                            if p3 < n and masked[p3] == "{":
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
                while p2 < n and masked[p2] in " \t\n":
                    p2 += 1
                if masked.startswith("label:", p2):
                    p2 += 6
                    while p2 < n and masked[p2] in " \t\n":
                        p2 += 1
                    if p2 < n and masked[p2] == "{":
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

            ln = ln_at(m.start())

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

            has_inline_text = bool(_INLINE_TEXT_RE.search(lm)) or "configuration.label" in lm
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
    if not in_wrapper_def and (
        "Picker" in masked or "Toggle" in masked or "Stepper" in masked or "Field" in masked
    ):
        for m in _EMPTY_TITLE_CONTROL_RE.finditer(masked):
            comp = m.group(1)
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
            end_expr = pe + 1
            while True:
                q = end_expr
                while q < n and masked[q] in " \t\n":
                    q += 1
                if q < n and masked[q] == "{":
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
                ln = ln_at(m.start())
                hard.append(Finding(
                    "HARD",
                    "empty-title-missing-ax-label",
                    rel_path,
                    ln,
                    f'{comp}("") has empty title and no .accessibilityLabel',
                ))

    # 6. Slider without label: argument / trailing label closure AND without .accessibilityLabel
    if not in_wrapper_def and "Slider" in masked:
        for m in _SLIDER_RE.finditer(masked):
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
            while q < n and masked[q] in " \t\n":
                q += 1
            if q < n and masked[q] == "{":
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
                ln = ln_at(m.start())
                hard.append(Finding(
                    "HARD",
                    "slider-missing-ax-label",
                    rel_path,
                    ln,
                    f"Slider({_compact(text[ps + 1 : pe], 48)}) has no label closure and no .accessibilityLabel",
                ))

    # 7. TextEditor without .accessibilityLabel
    if not in_wrapper_def and "TextEditor" in masked:
        for m in _TEXT_EDITOR_RE.finditer(masked):
            ps = m.end() - 1
            pe = match(masked, ps)
            if pe < 0:
                continue
            chain_end = consume_modifier_chain(masked, pe + 1)
            chain_m = masked[pe + 1 : chain_end]
            chain_r = text[pe + 1 : chain_end]
            if is_ax_hidden(chain_m, chain_r) or has_ax_label(chain_m):
                continue
            ln = ln_at(m.start())
            hard.append(Finding(
                "HARD",
                "text-editor-missing-ax-label",
                rel_path,
                ln,
                f"TextEditor({_compact(text[ps + 1 : pe], 44)}) has no .accessibilityLabel",
            ))

    # 8. .onTapGesture without accessibilityLabel / isButton / accessibilityAction on same chain
    if not in_wrapper_def and ".onTapGesture" in masked:
        for m in _TAP_GESTURE_RE.finditer(masked):
            p = m.end()
            while p < n and masked[p] in " \t":
                p += 1
            if p < n and masked[p] == "(":
                c = match(masked, p)
                if c > 0:
                    p = c + 1
            while p < n and masked[p] in " \t":
                p += 1
            if p < n and masked[p] == "{":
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
            if _TAP_AX_RE.search(chain_m):
                continue
            if site_allowlisted(rel_path, chain_r):
                allowlisted["site_allowlist"] += 1
                continue
            ln = ln_at(m.start())
            candidates.append(Finding(
                "CANDIDATE",
                "tap-gesture-missing-ax",
                rel_path,
                ln,
                ".onTapGesture has no .accessibilityLabel, .accessibilityAddTraits, or .accessibilityAction on chain",
            ))


def scan_file(
    rel_path: str,
    text: str,
    hard: list[Finding],
    candidates: list[Finding],
    allowlisted: Counter,
) -> None:
    snap = SwiftFileSnapshot(pathlib.Path(rel_path), rel_path, text)
    scan_snapshot(snap, hard, candidates, allowlisted)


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
    return ScanResult(len(snaps), hard, candidates, allowlisted)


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
        'empty .help("") caught as HARD',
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


def self_test(*, quiet: bool = False) -> int:
    failures = 0
    for name, source, exp_hard, exp_cand, exp_kind in SELF_TEST_CASES:
        with tempfile.TemporaryDirectory() as tmp:
            app_dir = pathlib.Path(tmp) / APP
            app_dir.mkdir(parents=True)
            (app_dir / "Fixture.swift").write_text(source, encoding="utf-8")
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
    "WRAPPER_DEF_FILES",
    "PURE_VISUAL_PRIMITIVES",
    "AllowlistRule",
    "SITE_ALLOWLIST",
    "Finding",
    "ScanResult",
    "mask",
    "match",
    "line_number",
    "split_top_level_args",
    "consume_modifier_chain",
    "menu_content_spans",
    "scan_snapshot",
    "scan_file",
    "check",
    "SELF_TEST_CASES",
    "self_test",
    "print_report",
    "main",
]
