"""UX-012 / UXP-11 static icon-only control inventory for Lutty UI targets.

No build needed. Reads UI target Swift sources via the shared `SwiftSourceCache` and
inventories icon-only buttons, menus, and segmented controls against the closed UX-012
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
# (their call sites across UI targets are audited instead).
PRIMITIVE_DEF_FILES: frozenset[str] = frozenset({
    "EditorControls.swift",
    "RailIcon.swift",
})

_STRING_LIT_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')
_FULL_STRING_RE = re.compile(r'"(?:[^"\\]|\\.)*"')
_TERNARY_SPLIT_RE = re.compile(r"[:?]")
_SEGMENTS_RE = re.compile(r"\bLuttySegments\s*\(")
_ICON_WRAPPER_RE = re.compile(r"\b(LuttyIconButton|TrayIconButton|LuttyIconMenu|TrayIconMenu)\s*\(")
_LABELSTYLE_ICON_ONLY_RE = re.compile(r"\.labelStyle\s*\(\s*\.iconOnly\s*\)")
_SYS_IMG_ARG_RE = re.compile(r"(?:systemImage|systemName)\s*:\s*([^,\)\n]+)")
_BUTTON_MENU_RE = re.compile(r"\b(Button|Menu)\b")
_ACTION_CONTENT_RE = re.compile(r"\b(action|content)\s*:")
_INLINE_TEXT_RE = re.compile(r"\b(Text|Label)\s*\(")
_IMAGE_CALL_RE = re.compile(r"\bImage\s*\(")
_ALLOWED_COMP_RES = tuple((c, re.compile(rf"\b{re.escape(c)}\s*\(")) for c in ALLOWED_COMPONENTS)

_WRAPPER_KINDS = {
    "LuttyIconButton": "lutty-icon-button",
    "TrayIconButton": "tray-icon-button",
    "LuttyIconMenu": "lutty-icon-menu",
    "TrayIconMenu": "tray-icon-menu",
}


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
    allowlisted: Counter


# MARK: Helpers


def classify_symbol_expr(expr: str) -> tuple[str, list[str]]:
    """Classify a `systemImage:` expression against ALLOWED_SYMBOLS.

    Returns (status, details):
      * ("allowed", [category, ...]) when every branch resolves to an allowlisted literal
      * ("unallowlisted", [symbol, ...]) when literal symbol(s) exist outside the allowlist
      * ("dynamic", [expr_snippet]) when the symbol cannot be resolved statically
    """
    lits = _STRING_LIT_RE.findall(expr)
    if not lits:
        return "dynamic", [_compact(expr)]
    if any("\\(" in lit for lit in lits):
        return "dynamic", [_compact(expr)]
    allowed_cats: list[str] = []
    unallowed: list[str] = []
    for lit in lits:
        cat = SYMBOL_TO_CATEGORY.get(lit)
        if cat:
            allowed_cats.append(cat)
        else:
            unallowed.append(lit)
    if unallowed:
        return "unallowlisted", unallowed
    stripped = expr.strip()
    if _FULL_STRING_RE.fullmatch(stripped):
        return "allowed", allowed_cats
    if "?" in stripped and ":" in stripped and len(lits) >= 2:
        after_q = stripped.split("?", 1)[1]
        branches = [b.strip().strip("()") for b in _TERNARY_SPLIT_RE.split(after_q)]
        if all(
            _FULL_STRING_RE.fullmatch(b) or b in ("nil",)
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


def scan_snapshot(
    snap: SwiftFileSnapshot,
    hard: list[Finding],
    candidates: list[Finding],
    allowlisted: Counter,
) -> None:
    if snap.path.name in PRIMITIVE_DEF_FILES:
        return

    rel_path = snap.rel_path
    text = snap.text
    masked = snap.masked
    ln_at = snap.line_number
    n = len(masked)

    # 1. LuttySegments(...)
    if "LuttySegments" in masked:
        for m in _SEGMENTS_RE.finditer(masked):
            paren_s = m.end() - 1
            paren_e = match(masked, paren_s)
            if paren_e < 0:
                continue
            args = split_top_level_args(masked[paren_s + 1 : paren_e], text[paren_s + 1 : paren_e])
            arg_map = {k: (r, mk) for k, r, mk in args if k is not None}
            after = paren_e + 1
            while after < n and masked[after] in " \t\n":
                after += 1
            has_trailing = after < n and masked[after] == "{"
            title_raw = arg_map.get("title", ("", ""))[0]
            ln = ln_at(m.start())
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
    if "IconButton" in masked or "IconMenu" in masked:
        for m in _ICON_WRAPPER_RE.finditer(masked):
            comp = m.group(1)
            paren_s = m.end() - 1
            paren_e = match(masked, paren_s)
            if paren_e < 0:
                continue
            args = split_top_level_args(masked[paren_s + 1 : paren_e], text[paren_s + 1 : paren_e])
            arg_map = {k: (r, mk) for k, r, mk in args if k is not None}
            ln = ln_at(m.start())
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
                    _WRAPPER_KINDS[comp],
                    rel_path,
                    ln,
                    f"{comp}(title: {_compact(title_raw, 36)}, systemImage: {syms}) [literal-symbol]",
                ))
            else:
                candidates.append(Finding(
                    "CANDIDATE",
                    _WRAPPER_KINDS[comp],
                    rel_path,
                    ln,
                    f"{comp}(title: {_compact(title_raw, 36)}, systemImage: {details[0]}) [dynamic-symbol]",
                ))

    # 3. Explicit .labelStyle(.iconOnly)
    if ".labelStyle" in masked:
        for m in _LABELSTYLE_ICON_ONLY_RE.finditer(masked):
            ln = ln_at(m.start())
            window_start = max(0, m.start() - 320)
            window = text[window_start : m.start()]
            if site_allowlisted(rel_path, window):
                allowlisted["site_allowlist"] += 1
                continue
            sym_matches = _SYS_IMG_ARG_RE.findall(window)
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
    if "Button" in masked or "Menu" in masked:
        for m in _BUTTON_MENU_RE.finditer(masked):
            if m.start() > 0 and masked[m.start() - 1] == ".":
                continue
            kind = m.group(1)
            pos = m.end()
            while pos < n and masked[pos] in " \t\n":
                pos += 1
            if pos >= n:
                continue

            label_span: tuple[int, int] | None = None
            if masked[pos] == "(":
                end_p = match(masked, pos)
                if end_p < 0:
                    continue
                args_m = masked[pos + 1 : end_p]
                p2 = end_p + 1
                while p2 < n and masked[p2] in " \t\n":
                    p2 += 1
                if p2 < n and masked[p2] == "{":
                    end_c = match(masked, p2)
                    if end_c > 0:
                        if _ACTION_CONTENT_RE.search(args_m):
                            label_span = (p2 + 1, end_c)
                        else:
                            p3 = end_c + 1
                            while p3 < n and masked[p3] in " \t\n":
                                p3 += 1
                            if masked.startswith("label:", p3):
                                p3 += 6
                                while p3 < n and masked[p3] in " \t\n":
                                    p3 += 1
                                if p3 < n and masked[p3] == "{":
                                    end_l = match(masked, p3)
                                    if end_l > 0:
                                        label_span = (p3 + 1, end_l)
            elif masked[pos] == "{":
                end_c = match(masked, pos)
                if end_c < 0:
                    continue
                p2 = end_c + 1
                while p2 < n and masked[p2] in " \t\n":
                    p2 += 1
                if masked.startswith("label:", p2):
                    p2 += 6
                    while p2 < n and masked[p2] in " \t\n":
                        p2 += 1
                    if p2 < n and masked[p2] == "{":
                        end_l = match(masked, p2)
                        if end_l > 0:
                            label_span = (p2 + 1, end_l)

            if label_span is None:
                continue

            lm = masked[label_span[0] : label_span[1]]
            lt = text[label_span[0] : label_span[1]]

            matched_comp = next((c for c, rx in _ALLOWED_COMP_RES if rx.search(lm)), None)
            if matched_comp:
                allowlisted["rail_icon"] += 1
                continue

            if "Image(" not in lm:
                continue
            if _INLINE_TEXT_RE.search(lm):
                continue

            img_exprs: list[str] = []
            for im in _IMAGE_CALL_RE.finditer(lm):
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

            ln = ln_at(m.start())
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
    "ALLOWED_SYMBOLS",
    "SYMBOL_TO_CATEGORY",
    "ALLOWED_COMPONENTS",
    "PRIMITIVE_DEF_FILES",
    "SiteAllowlistRule",
    "SITE_ALLOWLIST",
    "Finding",
    "ScanResult",
    "mask",
    "match",
    "line_number",
    "split_top_level_args",
    "classify_symbol_expr",
    "scan_snapshot",
    "scan_file",
    "check",
    "SELF_TEST_CASES",
    "self_test",
    "print_report",
    "main",
]
