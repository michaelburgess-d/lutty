#!/usr/bin/env python3
"""UX-012 / UXP-11 static icon-only control inventory for Sources/LuttyApp/.

No build needed. Reads Sources/LuttyApp/**/*.swift and inventories icon-only
buttons, menus, and segmented controls against the closed UX-012 allowlist:
  * play/pause transport glyphs (`play`, `pause`, `playpause`, and `.fill`/`.circle` variants)
  * eye visibility toggles (`eye`, `eye.slash`, and `.fill` variants)
  * row overflow ellipsis (`ellipsis`, `ellipsis.circle`, `ellipsis.circle.fill`)
  * reset-to-default arrow (`arrow.counterclockwise`, `arrow.counterclockwise.circle`)
  * close / dismiss (`xmark`, `xmark.circle`, `xmark.circle.fill`)
  * navigation rail icons (`RailIcon`)

Distinguishes hard violations from heuristic candidates:
  * HARD violations (unconditional UX-012 / O-15 rules):
      - `segments-icon-only`: `LuttySegments` using its icon-only initializer or
        `showsTitle: false` with a symbol (O-15 requires titled segments).
      - `labelstyle-icon-only`: explicit `.labelStyle(.iconOnly)` on a control
        whose resolved SF Symbol is not in the closed allowlist.
  * CANDIDATE findings (needs human judgement):
      - `lutty-icon-button`, `tray-icon-button`, `lutty-icon-menu`, `tray-icon-menu`:
        unallowlisted or dynamically resolved `systemImage:` on an icon-only wrapper.
        File-acting / mode-entering controls must add `showsTitle: true` (O-9);
        grouped distinct view-only controls may be documented in `SITE_ALLOWLIST`
        (UXP-11 rule 3).
      - `segments-dynamic-title` / `icon-button-dynamic-title`: `showsTitle:` is a
        runtime expression rather than a boolean literal.
      - `raw-icon-control`: SwiftUI `Button` or `Menu` whose label closure contains
        `Image(systemName:)` without `Text(` or `Label(` and not in the allowlist.

Heuristic limits (static Swift scanning without swiftc / SwiftSyntax):
  * Does not type-check or evaluate Swift expressions; variables, enum properties
    (e.g. `Page.media.icon`), and helper return values cannot be resolved against
    the symbol allowlist and are flagged as CANDIDATE (`dynamic-symbol`).
  * Private helper functions wrapping `LuttyIconButton` or `Button` are reported at
    the helper definition rather than each call site.
  * Raw `Button`/`Menu` labels delegating to a custom subview (e.g. `MyBadgeView()`)
    without an inline `Image(systemName:)` are not followed across type boundaries;
    conversely, a label combining `Image(systemName:)` with a custom text-rendering
    subview may be over-flagged as a candidate.
  * Cannot statically prove whether an unallowlisted icon button is file-acting /
    mode-entering (forbidden under O-9) vs a grouped view-only control (allowed
    under UXP-11 rule 3); human triage is required before adding `SITE_ALLOWLIST`
    entries.

Exit codes:
  * Default (report-only inventory mode): always exits 0 after reporting findings
    and baseline counts (exits 1 only on invalid --root or --self-test failure).
  * --check:  exits 1 if any HARD violation is found, else 0.
  * --strict: exits 1 if any HARD violation or CANDIDATE is found, else 0.

Usage:
  python3 Scripts/check_icon_only.py                # report-only baseline inventory (exit 0)
  python3 Scripts/check_icon_only.py --summary      # baseline counts only (exit 0)
  python3 Scripts/check_icon_only.py --check        # fail (exit 1) on HARD violations
  python3 Scripts/check_icon_only.py --strict       # fail (exit 1) on HARD or CANDIDATE
  python3 Scripts/check_icon_only.py --self-test    # verify detection on synthetic fixtures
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

# MARK: Allowlist (UX-012 / UXP-11 — extensible by future waves)

# Closed universal icon-only SF Symbol allowlist: category -> (reason, symbols)
ALLOWED_SYMBOLS: dict[str, tuple[str, frozenset[str]]] = {
    "play_pause": (
        "Universal playback transport play/pause glyph",
        frozenset({
            "play",
            "play.fill",
            "pause",
            "pause.fill",
            "playpause",
            "playpause.fill",
            "play.circle",
            "play.circle.fill",
            "pause.circle",
            "pause.circle.fill",
        }),
    ),
    "eye_toggle": (
        "Universal layer/part visibility eye toggle",
        frozenset({"eye", "eye.fill", "eye.slash", "eye.slash.fill"}),
    ),
    "row_ellipsis": (
        "Universal row overflow menu ('⋯')",
        frozenset({"ellipsis", "ellipsis.circle", "ellipsis.circle.fill"}),
    ),
    "reset_arrow": (
        "Universal reset-to-default arrow ('↺'; O-21 / UX-008)",
        frozenset({"arrow.counterclockwise", "arrow.counterclockwise.circle"}),
    ),
    "close": (
        "Universal close / dismiss ('×')",
        frozenset({"xmark", "xmark.circle", "xmark.circle.fill"}),
    ),
}

SYMBOL_TO_CATEGORY: dict[str, str] = {
    sym: cat for cat, (_reason, syms) in ALLOWED_SYMBOLS.items() for sym in syms
}

# Allowed icon-only view components (checked inside Button/Menu label closures).
ALLOWED_COMPONENTS: dict[str, str] = {
    "RailIcon": "Navigation rail icon (UX-012 closed allowlist; hover/selected labels in UX-017/UX-133)",
}

# Primitive wrapper definition files whose internal implementations are skipped
# (their call sites across Sources/LuttyApp/ are audited instead).
PRIMITIVE_DEF_FILES: frozenset[str] = frozenset({
    "EditorControls.swift",
    "RailIcon.swift",
})


@dataclass(frozen=True)
class SiteAllowlistRule:
    """Explicit per-site exception for future waves (e.g. audited grouped view-only icons)."""

    path_suffix: str
    match_substring: str
    reason: str


# Seeded empty for honest baseline counts. Future waves may add audited view-only
# exceptions here with a one-line UXP-11 justification.
SITE_ALLOWLIST: tuple[SiteAllowlistRule, ...] = ()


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


def classify_symbol_expr(expr: str) -> tuple[str, list[str]]:
    """Classify a `systemImage:` expression against ALLOWED_SYMBOLS.

    Returns (status, details):
      * ("allowed", [category, ...]) when every branch resolves to an allowlisted literal
      * ("unallowlisted", [symbol, ...]) when literal symbol(s) exist outside the allowlist
      * ("dynamic", [expr_snippet]) when the symbol cannot be resolved statically
    """
    literals = re.findall(r'"((?:[^"\\]|\\.)*)"', expr)
    if not literals:
        return "dynamic", [_compact(expr)]
    if any("\\(" in lit for lit in literals):
        return "dynamic", [_compact(expr)]
    allowed_cats: list[str] = []
    unallowed: list[str] = []
    for lit in literals:
        cat = SYMBOL_TO_CATEGORY.get(lit)
        if cat:
            allowed_cats.append(cat)
        else:
            unallowed.append(lit)
    if unallowed:
        return "unallowlisted", unallowed
    stripped = expr.strip()
    if re.fullmatch(r'"(?:[^"\\]|\\.)*"', stripped):
        return "allowed", allowed_cats
    if "?" in stripped and ":" in stripped and len(literals) >= 2:
        after_q = stripped.split("?", 1)[1]
        branches = [b.strip().strip("()") for b in re.split(r"[:?]", after_q)]
        if all(
            re.fullmatch(r'"(?:[^"\\]|\\.)*"', b) or b in ("nil",)
            for b in (branches[0], branches[-1])
        ):
            return "allowed", allowed_cats
    return "dynamic", [_compact(expr)]


def _compact(text: str, limit: int = 72) -> str:
    flat = " ".join(text.split())
    return flat if len(flat) <= limit else flat[: limit - 1] + "…"


def site_allowlisted(rel_path: str, snippet: str) -> str | None:
    for rule in SITE_ALLOWLIST:
        if rel_path.endswith(rule.path_suffix) and rule.match_substring in snippet:
            return rule.reason
    return None


# MARK: Scanner


def scan_file(rel_path: str, text: str, hard: list[Finding], candidates: list[Finding],
              allowlisted: Counter[str]) -> None:
    masked = mask(text)
    if pathlib.Path(rel_path).name in PRIMITIVE_DEF_FILES:
        return

    # 1. LuttySegments(...)
    for m in re.finditer(r"\bLuttySegments\s*\(", masked):
        paren_s = m.end() - 1
        paren_e = match(masked, paren_s)
        if paren_e < 0:
            continue
        args = split_top_level_args(masked[paren_s + 1 : paren_e], text[paren_s + 1 : paren_e])
        arg_map = {k: (r, mk) for k, r, mk in args if k is not None}
        after = paren_e + 1
        while after < len(masked) and masked[after] in " \t\n":
            after += 1
        has_trailing = after < len(masked) and masked[after] == "{"
        title_raw = arg_map.get("title", ("", ""))[0]
        ln = line_number(text, m.start())
        raw_call = text[m.start() : paren_e + 1]
        if site_allowlisted(rel_path, raw_call):
            allowlisted["site_allowlist"] += 1
            continue

        if "showsTitle" in arg_map:
            st_val = arg_map["showsTitle"][0]
            if st_val == "true":
                continue
            if st_val == "false":
                if "symbol" in arg_map or has_trailing:
                    hard.append(Finding(
                        "HARD",
                        "segments-icon-only",
                        rel_path,
                        ln,
                        f"LuttySegments(title: {_compact(title_raw, 40)}) sets showsTitle: false with icons (O-15 requires titled segments)",
                    ))
                continue
            candidates.append(Finding(
                "CANDIDATE",
                "segments-dynamic-title",
                rel_path,
                ln,
                f"LuttySegments(title: {_compact(title_raw, 40)}) has dynamic showsTitle: {_compact(st_val, 32)}",
            ))
        else:
            hard.append(Finding(
                "HARD",
                "segments-icon-only",
                rel_path,
                ln,
                f"LuttySegments(title: {_compact(title_raw, 40)}) uses icon-only initializer (add showsTitle: true per O-15)",
            ))

    # 2. LuttyIconButton / TrayIconButton / LuttyIconMenu / TrayIconMenu
    wrapper_kinds = {
        "LuttyIconButton": "lutty-icon-button",
        "TrayIconButton": "tray-icon-button",
        "LuttyIconMenu": "lutty-icon-menu",
        "TrayIconMenu": "tray-icon-menu",
    }
    for m in re.finditer(r"\b(LuttyIconButton|TrayIconButton|LuttyIconMenu|TrayIconMenu)\s*\(", masked):
        comp = m.group(1)
        paren_s = m.end() - 1
        paren_e = match(masked, paren_s)
        if paren_e < 0:
            continue
        args = split_top_level_args(masked[paren_s + 1 : paren_e], text[paren_s + 1 : paren_e])
        arg_map = {k: (r, mk) for k, r, mk in args if k is not None}
        ln = line_number(text, m.start())
        raw_call = text[m.start() : paren_e + 1]

        if comp == "LuttyIconButton" and "showsTitle" in arg_map:
            st_val = arg_map["showsTitle"][0]
            if st_val == "true":
                continue
            if st_val != "false":
                title_raw = arg_map.get("title", ("", ""))[0]
                candidates.append(Finding(
                    "CANDIDATE",
                    "icon-button-dynamic-title",
                    rel_path,
                    ln,
                    f"LuttyIconButton(title: {_compact(title_raw, 36)}) has dynamic showsTitle: {_compact(st_val, 32)}",
                ))
                continue

        if site_allowlisted(rel_path, raw_call):
            allowlisted["site_allowlist"] += 1
            continue

        sym_expr = arg_map.get("systemImage", ("", ""))[0]
        title_raw = arg_map.get("title", ("", ""))[0]
        status, details = classify_symbol_expr(sym_expr)
        if status == "allowed":
            allowlisted[details[0]] += 1
        elif status == "unallowlisted":
            syms = ", ".join(f'"{s}"' for s in details)
            candidates.append(Finding(
                "CANDIDATE",
                wrapper_kinds[comp],
                rel_path,
                ln,
                f"{comp}(title: {_compact(title_raw, 36)}, systemImage: {syms}) [literal-symbol]",
            ))
        else:
            candidates.append(Finding(
                "CANDIDATE",
                wrapper_kinds[comp],
                rel_path,
                ln,
                f"{comp}(title: {_compact(title_raw, 36)}, systemImage: {details[0]}) [dynamic-symbol]",
            ))

    # 3. Explicit .labelStyle(.iconOnly)
    for m in re.finditer(r"\.labelStyle\s*\(\s*\.iconOnly\s*\)", masked):
        ln = line_number(text, m.start())
        window_start = max(0, m.start() - 320)
        window = text[window_start : m.start()]
        if site_allowlisted(rel_path, window):
            allowlisted["site_allowlist"] += 1
            continue
        sym_matches = re.findall(r"(?:systemImage|systemName)\s*:\s*([^,\)\n]+)", window)
        if sym_matches:
            status, details = classify_symbol_expr(sym_matches[-1])
            if status == "allowed":
                allowlisted[details[0]] += 1
                continue
            desc = ", ".join(f'"{s}"' for s in details) if status == "unallowlisted" else details[0]
            if status == "unallowlisted":
                hard.append(Finding(
                    "HARD",
                    "labelstyle-icon-only",
                    rel_path,
                    ln,
                    f".labelStyle(.iconOnly) with unallowlisted symbol {desc}",
                ))
            else:
                candidates.append(Finding(
                    "CANDIDATE",
                    "labelstyle-icon-only",
                    rel_path,
                    ln,
                    f".labelStyle(.iconOnly) with dynamic symbol {desc}",
                ))
        else:
            hard.append(Finding(
                "HARD",
                "labelstyle-icon-only",
                rel_path,
                ln,
                ".labelStyle(.iconOnly) hides text label without an allowlisted symbol",
            ))

    # 4. Raw SwiftUI Button / Menu with Image(systemName:) and no Text / Label
    for m in re.finditer(r"\b(Button|Menu)\b", masked):
        if m.start() > 0 and masked[m.start() - 1] == ".":
            continue
        kind = m.group(1)
        pos = m.end()
        while pos < len(masked) and masked[pos] in " \t\n":
            pos += 1
        if pos >= len(masked):
            continue

        label_span: tuple[int, int] | None = None
        if masked[pos] == "(":
            end_p = match(masked, pos)
            if end_p < 0:
                continue
            args_m = masked[pos + 1 : end_p]
            p2 = end_p + 1
            while p2 < len(masked) and masked[p2] in " \t\n":
                p2 += 1
            if p2 < len(masked) and masked[p2] == "{":
                end_c = match(masked, p2)
                if end_c > 0:
                    if re.search(r"\b(action|content)\s*:", args_m):
                        # Button(action: ...) { label } or Button(role: ..., action: ...) { label }
                        label_span = (p2 + 1, end_c)
                    else:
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
                                if end_l > 0:
                                    label_span = (p3 + 1, end_l)
        elif masked[pos] == "{":
            end_c = match(masked, pos)
            if end_c < 0:
                continue
            p2 = end_c + 1
            while p2 < len(masked) and masked[p2] in " \t\n":
                p2 += 1
            if masked.startswith("label:", p2):
                p2 += 6
                while p2 < len(masked) and masked[p2] in " \t\n":
                    p2 += 1
                if p2 < len(masked) and masked[p2] == "{":
                    end_l = match(masked, p2)
                    if end_l > 0:
                        label_span = (p2 + 1, end_l)

        if label_span is None:
            continue

        lm = masked[label_span[0] : label_span[1]]
        lt = text[label_span[0] : label_span[1]]

        matched_comp = next((c for c in ALLOWED_COMPONENTS if re.search(rf"\b{re.escape(c)}\s*\(", lm)), None)
        if matched_comp:
            allowlisted["rail_icon"] += 1
            continue

        if "Image(" not in lm:
            continue
        if re.search(r"\b(Text|Label)\s*\(", lm):
            continue

        img_exprs: list[str] = []
        for im in re.finditer(r"\bImage\s*\(", lm):
            ip_s = im.end() - 1
            ip_e = match(lm, ip_s)
            if ip_e < 0:
                continue
            img_args = split_top_level_args(lm[ip_s + 1 : ip_e], lt[ip_s + 1 : ip_e])
            img_map = {k: r for k, r, _ in img_args if k is not None}
            if "systemName" in img_map:
                img_exprs.append(img_map["systemName"])

        if not img_exprs:
            continue

        ln = line_number(text, m.start())
        if site_allowlisted(rel_path, lt):
            allowlisted["site_allowlist"] += 1
            continue

        statuses = [classify_symbol_expr(e) for e in img_exprs]
        if all(st == "allowed" for st, _ in statuses):
            allowlisted[statuses[0][1][0]] += 1
            continue

        unallowed_syms = [s for st, det in statuses if st == "unallowlisted" for s in det]
        dyn_exprs = [d for st, det in statuses if st == "dynamic" for d in det]
        if unallowed_syms:
            syms = ", ".join(f'"{s}"' for s in unallowed_syms)
            candidates.append(Finding(
                "CANDIDATE",
                "raw-icon-control",
                rel_path,
                ln,
                f"raw {kind} label uses Image(systemName: {syms}) with no Text/Label [literal-symbol]",
            ))
        else:
            candidates.append(Finding(
                "CANDIDATE",
                "raw-icon-control",
                rel_path,
                ln,
                f"raw {kind} label uses Image(systemName: {dyn_exprs[0]}) with no Text/Label [dynamic-symbol]",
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
        "icon-only LuttySegments caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            @State var x = 0
            var body: some View {
                LuttySegments(title: "Voice", selection: $x, choices: []) { _ in "waveform" }
            }
        }
        """,
        1,
        0,
        "segments-icon-only",
    ),
    (
        "titled LuttySegments passes clean",
        """
        import SwiftUI
        struct Demo: View {
            @State var x = 0
            var body: some View {
                LuttySegments(title: "Voice", selection: $x, choices: [], showsTitle: true, symbol: { _ in "waveform" })
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "labelStyle(.iconOnly) unallowlisted caught as HARD",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button("Enhance", systemImage: "sparkles") {}
                    .labelStyle(.iconOnly)
            }
        }
        """,
        1,
        0,
        "labelstyle-icon-only",
    ),
    (
        "labelStyle(.iconOnly) with allowlisted close glyph passes",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button("Close", systemImage: "xmark") {}
                    .labelStyle(.iconOnly)
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "unallowlisted LuttyIconButton caught as CANDIDATE",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                LuttyIconButton(title: "Enhance", systemImage: "sparkles") {}
            }
        }
        """,
        0,
        1,
        "lutty-icon-button",
    ),
    (
        "titled LuttyIconButton passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                LuttyIconButton(title: "Enhance", systemImage: "sparkles", showsTitle: true) {}
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "closed allowlist symbols (play/pause, eye, ellipsis, reset, close, RailIcon) pass clean",
        """
        import SwiftUI
        struct Demo: View {
            var playing = false
            var hidden = false
            var body: some View {
                VStack {
                    LuttyIconButton(title: "Play", systemImage: playing ? "pause.fill" : "play.fill") {}
                    LuttyIconButton(title: "Hide", systemImage: hidden ? "eye.slash" : "eye") {}
                    LuttyIconMenu(title: "More", systemImage: "ellipsis.circle") { Button("A") {} }
                    LuttyIconButton(title: "Reset", systemImage: "arrow.counterclockwise") {}
                    LuttyIconButton(title: "Close", systemImage: "xmark") {}
                    Button {} label: { RailIcon(symbol: "sparkles", selected: true) }
                }
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "raw Button with unallowlisted Image(systemName:) caught as CANDIDATE",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button { } label: { Image(systemName: "wand.and.stars") }
            }
        }
        """,
        0,
        1,
        "raw-icon-control",
    ),
    (
        "Button(role: .destructive) with icon-only label caught as CANDIDATE",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button(role: .destructive) {
                    deleteItem()
                } label: {
                    Image(systemName: "trash")
                }
            }
        }
        """,
        0,
        1,
        "raw-icon-control",
    ),
    (
        "raw Button with Image + Text passes clean",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                Button { } label: {
                    HStack { Image(systemName: "wand.and.stars"); Text("Enhance") }
                }
            }
        }
        """,
        0,
        0,
        None,
    ),
    (
        "commented-out icon button is ignored",
        """
        import SwiftUI
        struct Demo: View {
            var body: some View {
                // LuttyIconButton(title: "Old", systemImage: "sparkles") {}
                /* LuttySegments(title: "Old", selection: $x, choices: []) { _ in "a" } */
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
        f"icon-only inventory ({result.files_scanned} files): "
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
