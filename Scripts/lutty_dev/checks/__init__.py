"""Unified single-pass static checkers for Lutty (`Scripts/lutty_dev/checks/`).

Public API:
  - `CHECK_NAMES`: tuple of canonical check names.
  - `run_checks(repo_root, *, only=None, strict=False, changed_only=False, self_test=False, json_output=False, summary=False) -> int`
  - `check_changelog(repo_root, *, version=None, app_path=None, changelog_path=None) -> tuple[bool, list[str], str]`
"""

from __future__ import annotations

from collections import Counter
import json
from pathlib import Path
import subprocess
import sys
import time
from typing import Any

from . import (
    accessibility,
    changelog,
    code_hygiene,
    glossary,
    icon_only,
    raw_errors,
    section_inventory,
    symbol_names,
    theme_literals,
)
from .changelog import check_changelog
from .swift_lexer import (
    ALL_SOURCE_DIRS,
    SwiftFileSnapshot,
    SwiftSourceCache,
    UI_DIRS,
    discover_source_dirs,
    discover_ui_dirs,
)

CHECK_NAMES: tuple[str, ...] = (
    "accessibility",
    "icon_only",
    "theme_literals",
    "glossary",
    "section_inventory",
    "code_hygiene",
    "raw_errors",
    "symbol_names",
)

CHECK_ALIASES: dict[str, str] = {
    "ax": "accessibility",
    "a11y": "accessibility",
    "accessibility": "accessibility",
    "icon": "icon_only",
    "icons": "icon_only",
    "icon-only": "icon_only",
    "icon_only": "icon_only",
    "theme": "theme_literals",
    "theme-literals": "theme_literals",
    "theme_literals": "theme_literals",
    "glossary": "glossary",
    "sections": "section_inventory",
    "section-inventory": "section_inventory",
    "section_inventory": "section_inventory",
    "hygiene": "code_hygiene",
    "code-hygiene": "code_hygiene",
    "code_hygiene": "code_hygiene",
    "errors": "raw_errors",
    "raw-errors": "raw_errors",
    "raw_errors": "raw_errors",
    "symbols": "symbol_names",
    "symbol-names": "symbol_names",
    "symbol_names": "symbol_names",
}


def resolve_check_names(only: list[str] | None) -> list[str]:
    """Resolve user-supplied `--only` check names / aliases into canonical `CHECK_NAMES`."""
    if not only:
        return list(CHECK_NAMES)
    selected: list[str] = []
    seen: set[str] = set()
    unknown: list[str] = []
    for raw_item in only:
        for token in raw_item.split(","):
            key = token.strip().lower()
            if not key:
                continue
            canonical = CHECK_ALIASES.get(key)
            if canonical is None:
                unknown.append(token.strip())
                continue
            if canonical not in seen:
                seen.add(canonical)
                selected.append(canonical)
    if unknown:
        valid = ", ".join(CHECK_NAMES)
        raise ValueError(f"Unknown check name(s): {', '.join(unknown)}. Valid checks: {valid}")
    return selected or list(CHECK_NAMES)


def discover_changed_swift_files(repo_root: Path) -> set[str]:
    """Return git-modified, staged, renamed, or untracked `.swift` paths relative to `repo_root`."""
    root = Path(repo_root)
    changed: set[str] = set()

    # 1. Tracked changes relative to HEAD (staged + unstaged).
    proc_diff = subprocess.run(
        ["git", "-C", str(root), "diff", "--name-only", "HEAD"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc_diff.returncode == 0:
        for line in proc_diff.stdout.splitlines():
            rel = line.strip()
            if rel.endswith(".swift") and (root / rel).is_file():
                changed.add(rel)

    # 2. Porcelain status captures untracked files (-uall) and renames even before first commit.
    proc_status = subprocess.run(
        ["git", "-C", str(root), "status", "--porcelain", "-uall"],
        capture_output=True,
        text=True,
        check=False,
    )
    if proc_status.returncode == 0:
        for raw_line in proc_status.stdout.splitlines():
            if len(raw_line) < 4:
                continue
            status = raw_line[:2]
            if "D" in status:
                continue
            path_part = raw_line[3:].strip()
            if " -> " in path_part:
                path_part = path_part.split(" -> ", 1)[1].strip()
            if path_part.startswith('"') and path_part.endswith('"'):
                path_part = path_part[1:-1]
            if path_part.endswith(".swift") and (root / path_part).is_file():
                changed.add(path_part)

    return changed


def _format_duration(seconds: float) -> str:
    if seconds < 1.0:
        return f"{seconds * 1000:.0f}ms"
    return f"{seconds:.2f}s"


def _finding_to_dict(f: Any) -> dict[str, Any]:
    return {
        "severity": f.severity,
        "kind": f.kind,
        "path": f.rel_path,
        "line": f.line,
        "detail": f.detail,
    }


def run_checks(
    repo_root: Path,
    *,
    only: list[str] | None = None,
    strict: bool = False,
    changed_only: bool = False,
    self_test: bool = False,
    json_output: bool = False,
    summary: bool = False,
) -> int:
    """Walk repo Swift sources ONCE, run all requested static checks against a shared cache.

    Returns 0 on pass, 1 on hard failure (or any candidate/glossary warning under `strict=True`,
    or any self-test failure when `self_test=True`).
    """
    t_total_start = time.perf_counter()
    root = Path(repo_root)

    try:
        selected = resolve_check_names(only)
    except ValueError as exc:
        if json_output:
            print(json.dumps({"ok": False, "error": str(exc)}, indent=2))
        else:
            print(f"error: {exc}", file=sys.stderr)
        return 1

    changed_paths: set[str] | None = None
    changed_source_paths: set[str] = set()
    if changed_only:
        changed_paths = discover_changed_swift_files(root)
        changed_source_paths = {p for p in changed_paths if p.startswith("Sources/")}

    needs_all_sources = "glossary" in selected or "symbol_names" in selected
    needs_sections = "section_inventory" in selected

    # Single-walk SwiftSourceCache build:
    # - Under changed_only=True, if no Sources/ Swift files changed, skip reading the tree.
    # - Under changed_only=True with section_inventory active and >=1 changed Sources/ file, load full UI tree
    #   so section_inventory always has full registry + inspector context (zero false positives).
    t_cache_start = time.perf_counter()
    if changed_only and changed_paths is not None:
        if not changed_source_paths:
            cache = SwiftSourceCache(root)
        elif needs_sections:
            cache = SwiftSourceCache.from_repo(root, include_non_ui=needs_all_sources)
        else:
            cache = SwiftSourceCache.from_repo(
                root,
                include_non_ui=needs_all_sources,
                only_rel_paths=changed_source_paths,
            )
    else:
        cache = SwiftSourceCache.from_repo(root, include_non_ui=needs_all_sources)
    cache_seconds = time.perf_counter() - t_cache_start

    results_json: dict[str, dict[str, Any]] = {}
    overall_hard_failed = False
    overall_strict_failed = False
    lines_out: list[str] = []

    for name in selected:
        t0 = time.perf_counter()

        if name in ("accessibility", "icon_only", "theme_literals", "raw_errors", "symbol_names"):
            mod = {
                "accessibility": accessibility,
                "icon_only": icon_only,
                "theme_literals": theme_literals,
                "raw_errors": raw_errors,
                "symbol_names": symbol_names,
            }[name]
            res = mod.check(root, cache=cache, changed_paths=changed_paths)
            elapsed = time.perf_counter() - t0
            hard_n = len(res.hard)
            cand_n = len(res.candidates)
            allow_n = sum(res.allowlisted.values())
            check_ok = (hard_n == 0) and (not strict or cand_n == 0)
            if hard_n > 0:
                overall_hard_failed = True
            if cand_n > 0:
                overall_strict_failed = True

            entry: dict[str, Any] = {
                "ok": check_ok,
                "files_scanned": res.files_scanned,
                "hard_count": hard_n,
                "candidate_count": cand_n,
                "allowlisted_count": allow_n,
                "seconds": round(elapsed, 4),
            }
            if not summary:
                entry["hard"] = [_finding_to_dict(f) for f in res.hard]
                entry["candidates"] = [_finding_to_dict(f) for f in res.candidates]
            else:
                entry["hard_breakdown"] = dict(sorted(Counter(f.kind for f in res.hard).items()))
                entry["candidate_breakdown"] = dict(sorted(Counter(f.kind for f in res.candidates).items()))
            results_json[name] = entry

            if not json_output:
                if not summary:
                    for f in res.hard:
                        lines_out.append(f"HARD      {f.rel_path}:{f.line}: [{f.kind}] {f.detail}")
                    if strict:
                        for f in res.candidates:
                            lines_out.append(f"CANDIDATE {f.rel_path}:{f.line}: [{f.kind}] {f.detail}")
                status_tag = "PASS" if check_ok else "FAIL"
                lines_out.append(
                    f"[{status_tag}] {name:<18} ({res.files_scanned} files, {_format_duration(elapsed)}): "
                    f"{hard_n} hard, {cand_n} candidates, {allow_n} allowlisted"
                )

        elif name == "glossary":
            problems, files_scanned, lits_scanned = glossary.check(
                root, cache=cache, changed_paths=changed_paths
            )
            elapsed = time.perf_counter() - t0
            warn_n = len(problems)
            check_ok = (not strict) or (warn_n == 0)
            if warn_n > 0:
                overall_strict_failed = True

            entry = {
                "ok": check_ok,
                "files_scanned": files_scanned,
                "literals_scanned": lits_scanned,
                "warning_count": warn_n,
                "seconds": round(elapsed, 4),
            }
            if not summary:
                entry["warnings"] = list(problems)
            results_json[name] = entry

            if not json_output:
                if not summary and (strict or selected == ["glossary"]):
                    for p in problems:
                        lines_out.append(f"WARN      {p}")
                status_tag = "FAIL" if (strict and warn_n > 0) else ("WARN" if warn_n > 0 else "PASS")
                lines_out.append(
                    f"[{status_tag}] {name:<18} ({files_scanned} files, {lits_scanned} literals, "
                    f"{_format_duration(elapsed)}): {warn_n} warnings"
                )

        elif name == "section_inventory":
            # Under changed_only with zero changed Sources/ Swift files, skip cleanly;
            # whenever any Sources/ Swift file changed, run with FULL registry + inspector context!
            if changed_only and not changed_source_paths:
                elapsed = time.perf_counter() - t0
                results_json[name] = {
                    "ok": True,
                    "skipped": True,
                    "registered_count": 0,
                    "used_count": 0,
                    "hard_count": 0,
                    "seconds": round(elapsed, 4),
                }
                if not json_output:
                    lines_out.append(
                        f"[PASS] {name:<18} (0 changed files, {_format_duration(elapsed)}): skipped"
                    )
            else:
                errors, registered, used = section_inventory.check(root, cache=cache)
                elapsed = time.perf_counter() - t0
                hard_n = len(errors)
                check_ok = hard_n == 0
                if hard_n > 0:
                    overall_hard_failed = True

                entry = {
                    "ok": check_ok,
                    "registered_count": registered,
                    "used_count": used,
                    "hard_count": hard_n,
                    "seconds": round(elapsed, 4),
                }
                if not summary:
                    entry["hard"] = list(errors)
                results_json[name] = entry

                if not json_output:
                    if not summary:
                        for err in errors:
                            lines_out.append(f"HARD      section_inventory: {err}")
                    status_tag = "PASS" if check_ok else "FAIL"
                    lines_out.append(
                        f"[{status_tag}] {name:<18} ({registered} registered, {used} used, "
                        f"{_format_duration(elapsed)}): {hard_n} hard"
                    )

        elif name == "code_hygiene":
            res_hyg = code_hygiene.check(
                root,
                cache=cache,
                changed_paths=changed_paths,
                check_info_plist=not changed_only,
            )
            elapsed = time.perf_counter() - t0
            hard_n = len(res_hyg.hard)
            check_ok = hard_n == 0
            if hard_n > 0:
                overall_hard_failed = True

            entry = {
                "ok": check_ok,
                "files_scanned": res_hyg.files_scanned,
                "info_plist_checked": res_hyg.info_plist_checked,
                "hard_count": hard_n,
                "seconds": round(elapsed, 4),
            }
            if not summary:
                entry["hard"] = [_finding_to_dict(f) for f in res_hyg.hard]
            results_json[name] = entry

            if not json_output:
                if not summary:
                    for f in res_hyg.hard:
                        lines_out.append(f"HARD      {f.rel_path}:{f.line}: [{f.kind}] {f.detail}")
                status_tag = "PASS" if check_ok else "FAIL"
                plist_suffix = ", Info.plist" if res_hyg.info_plist_checked else ""
                lines_out.append(
                    f"[{status_tag}] {name:<18} ({res_hyg.files_scanned} files{plist_suffix}, "
                    f"{_format_duration(elapsed)}): {hard_n} hard"
                )

    # Optional self-test suite across all requested checks (plus changelog when running full suite).
    self_test_results: dict[str, dict[str, Any]] = {}
    self_test_failed = False
    if self_test:
        st_targets = list(selected)
        if not only:
            st_targets.append("changelog")
        for st_name in st_targets:
            t_st = time.perf_counter()
            if st_name == "accessibility":
                fails = accessibility.self_test(quiet=json_output)
            elif st_name == "icon_only":
                fails = icon_only.self_test(quiet=json_output)
            elif st_name == "theme_literals":
                fails = theme_literals.self_test(quiet=json_output)
            elif st_name == "glossary":
                fails = glossary.self_test(root, quiet=json_output)
            elif st_name == "section_inventory":
                st_cache = cache if len(cache) > 0 else SwiftSourceCache.from_repo(root, include_non_ui=True)
                fails = section_inventory.self_test(root, cache=st_cache, quiet=json_output)
            elif st_name == "code_hygiene":
                fails = code_hygiene.self_test(quiet=json_output)
            elif st_name == "raw_errors":
                fails = raw_errors.self_test(quiet=json_output)
            elif st_name == "symbol_names":
                fails = symbol_names.self_test(quiet=json_output)
            elif st_name == "changelog":
                fails = changelog.self_test(repo_root=root, quiet=json_output)
            else:
                fails = 0
            st_elapsed = time.perf_counter() - t_st
            if fails:
                self_test_failed = True
            self_test_results[st_name] = {
                "ok": fails == 0,
                "failures": fails,
                "seconds": round(st_elapsed, 4),
            }
            if not json_output:
                tag = "PASS" if fails == 0 else "FAIL"
                lines_out.append(f"[SELF-TEST {tag}] {st_name:<18} ({_format_duration(st_elapsed)}): {fails} failures")

    total_seconds = time.perf_counter() - t_total_start
    passed = (not overall_hard_failed) and (not strict or not overall_strict_failed) and (not self_test_failed)

    if json_output:
        payload: dict[str, Any] = {
            "ok": passed,
            "strict": strict,
            "changed_only": changed_only,
            "files_cached": len(cache),
            "cache_seconds": round(cache_seconds, 4),
            "total_seconds": round(total_seconds, 4),
            "checks": results_json,
        }
        if changed_only and changed_paths is not None:
            payload["changed_files"] = sorted(changed_paths)
        if self_test:
            payload["self_test"] = self_test_results
        print(json.dumps(payload, indent=2))
    else:
        for line in lines_out:
            print(line)
        mode_label = "strict" if strict else "check"
        scope_label = f"changed ({len(changed_paths or ())} files)" if changed_only else f"{len(cache)} cached files"
        overall_tag = "PASS" if passed else "FAIL"
        print(
            f"checks {overall_tag} ({mode_label}, {scope_label}, "
            f"cache {_format_duration(cache_seconds)}, total {_format_duration(total_seconds)})"
        )
        if not strict and overall_strict_failed and passed:
            print("  note: non-blocking candidates/glossary warnings present (pass --strict to fail on them)")

    return 0 if passed else 1


__all__ = [
    "CHECK_NAMES",
    "CHECK_ALIASES",
    "ALL_SOURCE_DIRS",
    "UI_DIRS",
    "SwiftFileSnapshot",
    "SwiftSourceCache",
    "discover_source_dirs",
    "discover_ui_dirs",
    "discover_changed_swift_files",
    "resolve_check_names",
    "run_checks",
    "check_changelog",
]
