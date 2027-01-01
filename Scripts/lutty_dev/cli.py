"""Unified `Scripts/dev` command-line interface."""

from __future__ import annotations

import argparse
import json
import shutil
import sys
from pathlib import Path
from typing import Any, Sequence

from . import find_repo_root
from .bundle import package_app
from .config import DevConfig, load_config
from .lock import run_bounded
from .models import fetch_models, select_bundle_models, stage_models
from .probes import discover_benchmarks, discover_probes, run_script
from .profiles import ALL_PROFILE_NAMES, BUILD_PROFILE_NAMES, resolve_profile
from .release import prune_releases, release_github, release_local, release_shared
from .swiftpm import (
    build_cli_binary,
    git_changed_files,
    parse_package_manifest,
    resolve_bin_path,
    run_swift,
)
from .test import TestUsageError, run_cli_tests, run_parity_tests, run_swift_tests, run_ui_tests
from .toolchain import doctor_report


CHECK_ALIASES: dict[str, str] = {
    "ax": "accessibility",
    "a11y": "accessibility",
    "icon": "icon_only",
    "icons": "icon_only",
    "theme": "theme_literals",
    "themes": "theme_literals",
    "sections": "section_inventory",
    "inventory": "section_inventory",
    "hygiene": "code_hygiene",
    "errors": "raw_errors",
    "symbols": "symbol_names",
}


def _normalize_check_names(raw_items: Sequence[str]) -> list[str]:
    out: list[str] = []
    for item in raw_items:
        for part in item.split(","):
            name = part.strip()
            if not name:
                continue
            resolved = CHECK_ALIASES.get(name, name)
            if resolved not in out:
                out.append(resolved)
    return out


# ---------------------------------------------------------------------------
# Subcommand handlers
# ---------------------------------------------------------------------------

def _cmd_build(args: argparse.Namespace, repo_root: Path, base_config: DevConfig) -> int:
    cli_overrides: dict[str, Any] = {}
    if args.jobs is not None:
        cli_overrides["jobs"] = args.jobs
    if args.backend is not None:
        cli_overrides["backend"] = args.backend
        cli_overrides["native_debug"] = args.backend == "native"
    if args.out is not None:
        cli_overrides["output_dir"] = str(args.out)
    if args.sign_identity is not None:
        cli_overrides["sign_identity"] = args.sign_identity
    if args.entitlements is not None:
        cli_overrides["entitlements"] = str(args.entitlements)
    if args.timestamp:
        cli_overrides["codesign_timestamp"] = True
    if args.version is not None:
        cli_overrides["version"] = args.version
    if args.build_number is not None:
        cli_overrides["build_number"] = args.build_number
    if args.release_commit is not None:
        cli_overrides["release_commit"] = args.release_commit

    config = load_config(repo_root, cli_overrides=cli_overrides)

    profile_name = args.profile or args.positional_profile or config.build.profile or "fast"
    profile_overrides: dict[str, Any] = {}
    if args.config:
        profile_overrides["configuration"] = args.config
    if args.backend:
        profile_overrides["backend"] = args.backend
    if args.with_cli is not None:
        profile_overrides["with_cli"] = args.with_cli
    if args.models is not None:
        profile_overrides["bundle_models"] = args.models
    if args.strip is not None:
        profile_overrides["strip"] = args.strip
    if args.debug_info is not None:
        profile_overrides["debug_info"] = args.debug_info
    if args.verify_sign is not None:
        profile_overrides["verify_sign"] = args.verify_sign
    if args.check_changelog is not None:
        profile_overrides["check_changelog"] = args.check_changelog
    if args.clean:
        profile_overrides["clean_stage"] = True

    profile = resolve_profile(profile_name, config, overrides=profile_overrides)

    # Non-app-packaging builds (`dev`, `cli`, `core`, `--target`, `--changed`, `--build-tests`, `--print-bin-path`)
    has_explicit_targets = bool(args.target or args.product or args.changed or args.build_tests)
    if not profile.package_app or has_explicit_targets or args.print_bin_path:
        if args.print_bin_path and (profile.name == "cli" or "lutty-cli" in (args.product or [])):
            binary = build_cli_binary(
                repo_root,
                config,
                configuration=profile.configuration,
                backend=profile.backend,
                dry_run=args.dry_run,
            )
            print(str(binary))
            return 0

        graph = parse_package_manifest(repo_root)
        swift_invocations: list[list[str]] = []

        if args.build_tests:
            swift_invocations.append(["--build-tests"])
        elif args.changed:
            changed_files = git_changed_files(repo_root, base_ref=args.base_ref)
            affected = graph.affected_targets(changed_files)
            if not affected.affected_targets:
                print("[build] No Swift targets affected by current changes.", file=sys.stderr)
                return 0
            print(
                f"[build] --changed affected {len(affected.affected_targets)} target(s): "
                f"{', '.join(affected.affected_targets)}",
                file=sys.stderr,
            )
            # Build directly changed source targets (or affected products if app/cli touched)
            for tgt in affected.directly_changed_targets:
                swift_invocations.append(["--target", tgt])
        elif args.target or args.product:
            for prod in args.product or []:
                swift_invocations.append(["--product", prod])
            for raw_tgt in args.target or []:
                kind, resolved = graph.resolve_target_or_product(raw_tgt)
                if kind == "all":
                    swift_invocations.append([])
                elif kind == "tests":
                    swift_invocations.append(["--build-tests"])
                elif kind == "product":
                    swift_invocations.append(["--product", resolved])
                else:
                    swift_invocations.append(["--target", resolved])
        elif profile.products:
            for prod in profile.products:
                swift_invocations.append(["--product", prod])
        elif profile.default_targets:
            for tgt in profile.default_targets:
                swift_invocations.append(["--target", tgt])
        else:
            swift_invocations.append([])

        arch = "arm64" if profile.configuration == "release" else None
        debug_info = profile.debug_info if profile.configuration == "release" else None
        built_cmds: list[str] = []
        for extra in swift_invocations:
            res = run_swift(
                "build",
                extra,
                repo_root,
                config,
                configuration=profile.configuration,
                backend=profile.backend,
                debug_info=debug_info,
                arch=arch,
                stdout_to_stderr=args.print_bin_path,
                check=False,
                dry_run=args.dry_run,
            )
            if args.dry_run:
                built_cmds.append(res.stdout)
                if not args.json:
                    print(res.stdout)
            elif res.returncode != 0:
                return res.returncode

        if args.print_bin_path:
            bin_dir = resolve_bin_path(
                repo_root,
                config,
                configuration=profile.configuration,
                backend=profile.backend,
                debug_info=debug_info,
                arch=arch,
                allow_swiftpm_query=not args.dry_run,
            )
            print(str(bin_dir))
            return 0

        if args.json:
            print(
                json.dumps(
                    {
                        "profile": profile.name,
                        "configuration": profile.configuration,
                        "backend": profile.backend,
                        "invocations": swift_invocations,
                        "commands": built_cmds,
                        "dryRun": args.dry_run,
                    },
                    indent=2,
                )
            )
        return 0

    # App packaging path (`fast` default, `complete`, `release`, `shared`, `github`)
    result = package_app(
        repo_root,
        config,
        profile,
        version=args.version,
        build_number=args.build_number,
        output_dir=args.out,
        release_commit=args.release_commit,
        skip_changelog_check=(args.check_changelog is False),
        dry_run=args.dry_run,
        open_app=args.open,
    )
    if args.json:
        print(json.dumps(result.to_dict(), indent=2))
    else:
        print(str(result.app_path))
    return 0


def _cmd_check(args: argparse.Namespace, repo_root: Path, _config: DevConfig) -> int:
    try:
        from .checks import CHECK_NAMES, run_checks  # type: ignore[attr-defined]
    except ImportError as exc:
        print(f"Error: static checkers module `lutty_dev.checks` is unavailable: {exc}", file=sys.stderr)
        return 1

    raw_only: list[str] = []
    if args.only:
        raw_only.extend(args.only)
    if args.names:
        raw_only.extend(args.names)
    only = _normalize_check_names(raw_only) if raw_only else None
    if only:
        unknown = [n for n in only if n not in CHECK_NAMES]
        if unknown:
            print(
                f"Unknown check(s): {', '.join(unknown)}. Available: {', '.join(CHECK_NAMES)}",
                file=sys.stderr,
            )
            return 2

    return run_checks(
        repo_root,
        only=only,
        strict=args.strict,
        changed_only=args.changed,
        self_test=args.self_test,
        json_output=args.json,
        summary=args.summary,
    )


def _cmd_test(args: argparse.Namespace, repo_root: Path, base_config: DevConfig) -> int:
    overrides: dict[str, Any] = {}
    if args.serial:
        overrides["serial_tests"] = True
    if args.timeout is not None:
        overrides["timeout_seconds"] = args.timeout
    if args.jobs is not None:
        overrides["cli_jobs"] = args.jobs
    config = load_config(repo_root, cli_overrides=overrides)

    mode = args.mode or config.test.default_tier or "fast"
    extra: list[str] = list(args.extra or [])
    if extra and extra[0] == "--":
        extra = extra[1:]

    if mode in {"fast", "media", "all"}:
        if args.filter:
            extra = ["--filter", args.filter, *extra]
        if args.skip:
            extra = ["--skip", args.skip, *extra]
        return run_swift_tests(
            repo_root,
            config,
            tier=mode,
            changed=args.changed,
            base_ref=args.base_ref,
            serial=args.serial,
            extra_args=extra,
            backend=args.backend,
            timeout=args.timeout,
            dry_run=args.dry_run,
        )

    if mode == "cli":
        return run_cli_tests(
            repo_root,
            config,
            tier=args.tier or config.test.cli_default_tier,
            jobs=args.jobs,
            match=args.match or args.filter,
            cli_path=args.cli,
            app_path=args.app,
            with_ui=args.with_ui,
            extra_args=extra,
            dry_run=args.dry_run,
        )

    if mode == "parity":
        return run_parity_tests(repo_root, config, cli_path=args.cli, dry_run=args.dry_run)

    if mode == "ui":
        return run_ui_tests(repo_root, extra_args=extra, dry_run=args.dry_run)

    print(f"Unknown test mode: {mode}", file=sys.stderr)
    return 2


def _cmd_release(args: argparse.Namespace, repo_root: Path, base_config: DevConfig) -> int:
    overrides: dict[str, Any] = {}
    if getattr(args, "sign_identity", None) is not None:
        overrides["sign_identity"] = args.sign_identity
    if getattr(args, "entitlements", None) is not None:
        overrides["entitlements"] = str(args.entitlements)
    if getattr(args, "timestamp", False):
        overrides["codesign_timestamp"] = True
    if getattr(args, "shared_dir", None) is not None:
        overrides["shared_dir"] = str(args.shared_dir)
    config = load_config(repo_root, cli_overrides=overrides)

    sub = args.release_cmd
    if sub == "local":
        prerelease_ov = True if args.prerelease else (False if args.stable else None)
        res = release_local(
            repo_root,
            config,
            tag=args.tag,
            with_cli=args.with_cli,
            prerelease_override=prerelease_ov,
            clean_only=args.clean_only,
            skip_checks=args.skip_checks,
            skip_tests=args.skip_tests,
            dry_run=args.dry_run,
        )
        if args.json:
            print(json.dumps(res.to_dict(), indent=2))
        return 0

    if sub == "shared":
        res = release_shared(
            repo_root,
            config,
            version=args.version,
            shared_dir=args.dir,
            clean_only=args.clean_only,
            skip_checks=args.skip_checks,
            skip_tests=args.skip_tests,
            dry_run=args.dry_run,
        )
        if args.json:
            print(json.dumps(res.to_dict(), indent=2))
        else:
            print(f"Published to {res.shared_dir} ({res.version}, build {res.build_number})")
        return 0

    if sub == "github":
        prerelease_ov = True if args.prerelease else (False if args.stable else None)
        res = release_github(
            repo_root,
            config,
            tag=args.tag,
            with_cli=args.with_cli,
            prerelease_override=prerelease_ov,
            draft=args.draft,
            also_shared=args.also_shared,
            shared_dir=args.shared_dir,
            skip_checks=args.skip_checks,
            skip_tests=args.skip_tests,
            dry_run=args.dry_run,
        )
        if args.json:
            print(json.dumps(res, indent=2))
        return 0

    if sub == "prune":
        keep = args.keep if args.keep is not None else config.release.keep_releases
        res = prune_releases(repo_root, keep=keep, dry_run=args.dry_run)
        mb = res.reclaimed_bytes / (1024 * 1024)
        action = "Would remove" if res.dry_run else "Removed"
        print(
            f"{action} {len(res.removed)} release staging dir(s) "
            f"(kept {len(res.kept)}, {mb:.1f} MiB reclaimed)."
        )
        for p in res.removed:
            print(f"  - {p}")
        return 0

    print(f"Unknown release subcommand: {sub}", file=sys.stderr)
    return 2


def _cmd_models(args: argparse.Namespace, repo_root: Path, config: DevConfig) -> int:
    cache_dir = args.cache_dir or config.resolve_models_cache_dir()
    sub = args.models_cmd or "fetch"
    if sub == "fetch":
        fetch_models(
            repo_root,
            cache_root=cache_dir,
            selected_ids=args.model or None,
            check_only=args.check_only,
            print_json=args.print_json,
        )
        return 0
    if sub == "bundle":
        if not args.out:
            print("Error: --out DIR is required for `models bundle`.", file=sys.stderr)
            return 2
        stage_models(
            repo_root,
            args.out.resolve(),
            cache_root=cache_dir,
            selected_ids=args.model or None,
            fetch_first=not args.no_fetch,
        )
        return 0
    if sub == "info":
        manifest_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelManifest.swift"
        byte_limit, models = select_bundle_models(manifest_path, args.model or None)
        print(
            json.dumps(
                {"cacheRoot": str(cache_dir), "byteLimit": byte_limit, "models": models},
                indent=2,
                sort_keys=True,
            )
        )
        return 0
    return 2


def _cmd_clean(args: argparse.Namespace, repo_root: Path, config: DevConfig) -> int:
    targets: list[Path] = []
    if args.all or args.artwork or not (args.probes or args.releases or args.swift):
        targets.append(repo_root / ".build" / "artwork-cache")
    if args.all or args.probes:
        targets.append(repo_root / ".build" / "probes")
    if args.all or args.releases:
        targets.append(repo_root / "dist" / "releases")
    if args.all or args.swift:
        targets.append(repo_root / ".build")

    for path in targets:
        if not path.exists():
            continue
        if args.dry_run:
            print(f"[dry-run] Would remove {path}")
        else:
            shutil.rmtree(path)
            print(f"Removed {path}")
    return 0


def _cmd_docs(args: argparse.Namespace, repo_root: Path, config: DevConfig) -> int:
    effective_cli = args.cli
    if effective_cli is None:
        effective_cli = build_cli_binary(repo_root, config, configuration="debug", dry_run=args.dry_run)
    output_path = repo_root / "Docs" / "commands.md"
    cmd = [str(effective_cli), "docs", "generate", "commands", str(output_path)]
    if args.dry_run:
        print(" ".join(cmd))
        return 0
    res = run_bounded(cmd, cwd=repo_root, capture_output=True, check=False)
    if res.returncode != 0:
        if res.stderr:
            print(res.stderr, end="", file=sys.stderr)
        if res.stdout:
            print(res.stdout, end="", file=sys.stderr)
        return res.returncode
    print(f"Wrote {output_path.relative_to(repo_root)}")
    return 0


def _cmd_doctor(args: argparse.Namespace, repo_root: Path, config: DevConfig) -> int:
    report = doctor_report(repo_root, config)
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(f"Lutty Doctor ({report['repoRoot']})")
        for item in report["checks"]:
            badge = item["status"].upper().ljust(4)
            print(f"  [{badge}] {item['name']:<20} {item['detail']}")
    return 0 if report["ok"] else 1


def _cmd_probe_or_bench(args: argparse.Namespace, repo_root: Path, kind: str) -> int:
    registry = discover_probes(repo_root) if kind == "probe" else discover_benchmarks(repo_root)
    if not args.name or args.name == "list":
        if not registry:
            print(f"No {kind} scripts found.")
            return 0
        for key, path in sorted(registry.items()):
            rel = path.relative_to(repo_root)
            print(f"  {key:<24} {rel}")
        return 0

    script = registry.get(args.name)
    if script is None:
        avail = ", ".join(sorted(registry.keys())) or "(none)"
        print(f"Unknown {kind} {args.name!r}. Available: {avail}", file=sys.stderr)
        return 2

    extra = list(args.extra or [])
    if extra and extra[0] == "--":
        extra = extra[1:]
    return run_script(repo_root, script, extra, timeout=args.timeout, dry_run=args.dry_run)


# ---------------------------------------------------------------------------
# Argparse tree
# ---------------------------------------------------------------------------

def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="Scripts/dev",
        description="Unified Lutty developer CLI (setup, build, check, test, docs, release, models, clean, doctor, bench, probe).",
    )
    parser.add_argument("--repo-root", type=Path, help="Override detected repository root.")
    sub = parser.add_subparsers(dest="command", required=True)

    # --- build ---
    p_build = sub.add_parser("build", help="Build Lutty.app (default: fast Lutty-only) or SwiftPM targets.")
    p_build.add_argument(
        "positional_profile",
        nargs="?",
        choices=ALL_PROFILE_NAMES,
        help="Optional positional build profile (default: fast).",
    )
    p_build.add_argument("--profile", choices=ALL_PROFILE_NAMES, help="Named build profile (default: fast).")
    p_build.add_argument("--config", choices=("release", "debug"), help="Override profile configuration.")
    p_build.add_argument("--target", action="append", help="Build specific SwiftPM target (repeatable; supports all Package.swift targets and aliases).")
    p_build.add_argument("--product", action="append", help="Build specific SwiftPM product (repeatable).")
    p_build.add_argument("--changed", action="store_true", help="Build only targets affected by git diff.")
    p_build.add_argument("--base-ref", help="Git base ref for --changed (default: working tree status).")
    p_build.add_argument("--build-tests", action="store_true", help="Pass --build-tests to SwiftPM.")

    g_cli = p_build.add_mutually_exclusive_group()
    g_cli.add_argument("--with-cli", dest="with_cli", action="store_true", default=None, help="Include lutty-cli + Lutty_Models.bundle.")
    g_cli.add_argument("--no-cli", dest="with_cli", action="store_false", help="Omit lutty-cli (default in fast).")

    g_models = p_build.add_mutually_exclusive_group()
    g_models.add_argument("--models", dest="models", action="store_true", default=None, help="Bundle Core ML models (cached in-place).")
    g_models.add_argument("--no-models", dest="models", action="store_false", help="Omit Core ML models from Lutty.app.")

    g_strip = p_build.add_mutually_exclusive_group()
    g_strip.add_argument("--strip", dest="strip", action="store_true", default=None, help="Strip local symbols.")
    g_strip.add_argument("--no-strip", dest="strip", action="store_false", help="Skip strip -x.")

    p_build.add_argument("--debug-info", choices=("none", "dwarf"), help="Debug info format for release builds.")
    p_build.add_argument("--jobs", type=int, help="SwiftPM --jobs count.")
    p_build.add_argument("--backend", choices=("native", "swiftbuild"), help="SwiftPM build backend.")
    p_build.add_argument("--sign-identity", help="Code signing identity (default: '-').")
    p_build.add_argument("--entitlements", type=Path, help="Entitlements plist path.")
    p_build.add_argument("--timestamp", action="store_true", help="Pass --timestamp when signing with a non-adhoc identity.")

    g_vsign = p_build.add_mutually_exclusive_group()
    g_vsign.add_argument("--verify-sign", dest="verify_sign", action="store_true", default=None, help="Run codesign --verify --deep --strict.")
    g_vsign.add_argument("--no-verify-sign", dest="verify_sign", action="store_false", help="Skip second-pass codesign verify.")

    g_cl = p_build.add_mutually_exclusive_group()
    g_cl.add_argument("--check-changelog", dest="check_changelog", action="store_true", default=None, help="Verify CHANGELOG.md entry before building.")
    g_cl.add_argument("--no-check-changelog", dest="check_changelog", action="store_false", help="Skip CHANGELOG.md check.")

    p_build.add_argument("--version", help="CFBundleShortVersionString semver.")
    p_build.add_argument("--build-number", help="CFBundleVersion positive integer.")
    p_build.add_argument("--release-commit", help="Pinned release commit for verified binary reuse.")
    p_build.add_argument("--out", type=Path, help="Output directory (default: dist).")
    p_build.add_argument("--open", action="store_true", help="Launch Lutty.app after packaging.")
    p_build.add_argument("--print-bin-path", action="store_true", help="Print built executable or bin-dir path to stdout.")
    p_build.add_argument("--clean", action="store_true", help="Force clean bundle staging (ignore resource stamps).")
    p_build.add_argument("--dry-run", action="store_true", help="Print plan without building.")
    p_build.add_argument("--json", action="store_true", help="Emit JSON output.")

    # --- check ---
    p_check = sub.add_parser("check", help="Run unified single-pass static checks.")
    p_check.add_argument("names", nargs="*", help="Optional check names or aliases (e.g. theme, ax, sections).")
    p_check.add_argument("--only", action="append", help="Comma-separated or repeatable check subset.")
    p_check.add_argument("--strict", action="store_true", help="Treat warnings/candidates as failures.")
    p_check.add_argument("--changed", action="store_true", help="Scan only git-modified Swift files.")
    p_check.add_argument("--self-test", action="store_true", help="Run every checker's built-in unit self-test suite.")
    p_check.add_argument("--json", action="store_true", help="Emit JSON output.")
    p_check.add_argument("--summary", action="store_true", help="Emit concise summary output.")

    # --- test ---
    p_test = sub.add_parser("test", help="Run Swift tests (fast/media/all), CLI tests, parity, or UI tests.")
    p_test.add_argument(
        "mode",
        nargs="?",
        choices=("fast", "media", "all", "cli", "parity", "ui"),
        default="fast",
        help="Test mode (default: fast).",
    )
    p_test.add_argument("--changed", action="store_true", help="Build and test only Swift targets affected by git diff.")
    p_test.add_argument("--base-ref", help="Git base ref for --changed.")
    p_test.add_argument("--filter", help="Swift test --filter regex (or CLI --match).")
    p_test.add_argument("--skip", help="Swift test --skip regex.")
    p_test.add_argument("--serial", action="store_true", help="Force single serial pass for fast tests.")
    p_test.add_argument("--backend", choices=("native", "swiftbuild"), help="SwiftPM backend.")
    p_test.add_argument("--tier", choices=("smoke", "prototype", "full", "visual"), help="CLI test tier (default: smoke).")
    p_test.add_argument("--jobs", type=int, help="Parallel worker count for CLI tests.")
    p_test.add_argument("--match", help="CLI test scenario regex filter.")
    p_test.add_argument("--cli", type=Path, help="Prebuilt lutty-cli binary path.")
    p_test.add_argument("--app", type=Path, help="Lutty.app path for visual CLI tests.")
    p_test.add_argument("--with-ui", action="store_true", help="Include GUI tests in full CLI suite.")
    p_test.add_argument("--timeout", type=int, help="Timeout in seconds (default: 300).")
    p_test.add_argument("--dry-run", action="store_true", help="Print commands without running tests.")
    # No REMAINDER here: it would swallow every flag after the mode, such as `test fast --changed`.
    p_test.epilog = "Unknown flags, and everything after `--`, go to the test runner."

    # --- release ---
    p_rel = sub.add_parser("release", help="Verified local, ~/Shared/lutty, and GitHub release pipeline.")
    rel_sub = p_rel.add_subparsers(dest="release_cmd", required=True)

    def _add_common_release_flags(sp: argparse.ArgumentParser) -> None:
        sp.add_argument("--skip-tests", action="store_true", help="Skip preflight fast tests.")
        sp.add_argument("--skip-checks", action="store_true", help="Skip preflight static checks.")
        sp.add_argument("--sign-identity", help="Code signing identity.")
        sp.add_argument("--entitlements", type=Path, help="Entitlements plist path.")
        sp.add_argument("--timestamp", action="store_true", help="Pass --timestamp for Developer ID signing.")
        sp.add_argument("--dry-run", action="store_true", help="Run preflight and print plan without building or publishing.")
        sp.add_argument("--json", action="store_true", help="Emit JSON output.")

    p_rel_local = rel_sub.add_parser("local", help="Build and verify a local release archive under dist/releases/.")
    p_rel_local.add_argument("tag", help="Release tag (e.g. v2.0.0-rc4).")
    p_rel_local.add_argument("--with-cli", action="store_true", help="Also build lutty-cli + Lutty_Models.bundle.")
    p_rel_local.add_argument("--clean-only", action="store_true", help="Fail if working tree is dirty.")
    g_lp = p_rel_local.add_mutually_exclusive_group()
    g_lp.add_argument("--prerelease", action="store_true", help="Force prerelease metadata.")
    g_lp.add_argument("--stable", action="store_true", help="Force stable metadata.")
    _add_common_release_flags(p_rel_local)

    p_rel_shared = rel_sub.add_parser("shared", help="Build and atomically publish to ~/Shared/lutty.")
    p_rel_shared.add_argument("--version", help="Version string (default: latest CHANGELOG + -dev).")
    p_rel_shared.add_argument("--dir", type=Path, help="Target shared directory (default: ~/Shared/lutty).")
    p_rel_shared.add_argument("--clean-only", action="store_true", help="Fail if working tree is dirty.")
    _add_common_release_flags(p_rel_shared)

    p_rel_gh = rel_sub.add_parser("github", help="Build locally and atomically publish a GitHub Release via `gh`.")
    p_rel_gh.add_argument("tag", help="Release tag (e.g. v2.0.0-rc4).")
    p_rel_gh.add_argument("--with-cli", action="store_true", help="Also build and attach lutty-cli + SHA256SUMS.txt.")
    p_rel_gh.add_argument("--draft", action="store_true", help="Create the GitHub release as a draft.")
    p_rel_gh.add_argument("--also-shared", action="store_true", help="Also publish this verified build to ~/Shared/lutty.")
    p_rel_gh.add_argument("--shared-dir", type=Path, help="Override ~/Shared/lutty target when using --also-shared.")
    g_gp = p_rel_gh.add_mutually_exclusive_group()
    g_gp.add_argument("--prerelease", action="store_true", help="Mark as GitHub prerelease.")
    g_gp.add_argument("--stable", action="store_true", help="Mark as latest stable GitHub release.")
    _add_common_release_flags(p_rel_gh)

    p_rel_prune = rel_sub.add_parser("prune", help="Prune old local staging directories under dist/releases/.")
    p_rel_prune.add_argument("--keep", type=int, help="Number of newest release directories to keep (default: 3).")
    p_rel_prune.add_argument("--dry-run", action="store_true", help="Preview reclaimed space without deleting.")

    # --- models ---
    p_mod = sub.add_parser("models", help="Fetch, compile, stage, or inspect bundled Core ML models.")
    mod_sub = p_mod.add_subparsers(dest="models_cmd")

    for name, help_text in (
        ("fetch", "Download and SHA-256 verify bundle-eligible models."),
        ("bundle", "Compile and stage models into a target directory."),
        ("info", "Print model manifest JSON metadata."),
    ):
        sp = mod_sub.add_parser(name, help=help_text)
        sp.add_argument("--model", action="append", help="Restrict to specific model ID (repeatable).")
        sp.add_argument("--cache-dir", type=Path, help="Override build models cache directory.")
        if name == "fetch":
            sp.add_argument("--print-json", action="store_true", help="Print resolved model manifest JSON.")
            sp.add_argument("--check-only", action="store_true", help="Verify cache offline without downloading.")
        elif name == "bundle":
            sp.add_argument("--out", type=Path, required=True, help="Destination staging directory.")
            sp.add_argument("--no-fetch", action="store_true", help="Skip fetch step (assume cache populated).")

    # --- clean ---
    p_clean = sub.add_parser("clean", help="Remove local caches and staging directories.")
    p_clean.add_argument("--all", action="store_true", help="Remove artwork cache, probes, dist/releases, and .build.")
    p_clean.add_argument("--artwork", action="store_true", help="Remove .build/artwork-cache.")
    p_clean.add_argument("--probes", action="store_true", help="Remove .build/probes.")
    p_clean.add_argument("--releases", action="store_true", help="Remove dist/releases.")
    p_clean.add_argument("--swift", action="store_true", help="Remove .build.")
    p_clean.add_argument("--dry-run", action="store_true", help="Show what would be removed.")

    # --- docs ---
    p_docs = sub.add_parser("docs", help="Build debug lutty-cli and regenerate Docs/commands.md.")
    p_docs.add_argument("--cli", type=Path, help="Prebuilt lutty-cli binary path.")
    p_docs.add_argument("--dry-run", action="store_true", help="Print command without building or writing.")

    p_setup = sub.add_parser("setup", help="Install missing developer tools, fetch media and check this Mac.")
    p_setup.add_argument("--build", action="store_true", help="Also build the app, CLI and models.")
    p_setup.add_argument("--with-laz", action="store_true", help="Also install LASzip for compressed point clouds.")
    p_setup.add_argument("--dry-run", action="store_true", help="Show the steps without installing or building.")

    # --- doctor ---
    p_doc = sub.add_parser("doctor", help="Check toolchain, required tools, gh auth, Samples, and .build state.")
    p_doc.add_argument("--json", action="store_true", help="Emit JSON report.")

    # --- probe & bench ---
    for kind, desc in (
        ("probe", "List or run platform/metrics probe scripts."),
        ("bench", "List or run benchmark scripts."),
    ):
        sp = sub.add_parser(kind, help=desc)
        sp.add_argument("name", nargs="?", help=f"{kind.title()} name or 'list'.")
        sp.add_argument("--timeout", type=float, help="Optional timeout in seconds.")
        sp.add_argument("--dry-run", action="store_true", help="Print command without executing.")
        sp.add_argument("extra", nargs=argparse.REMAINDER, help="Arguments passed to the script.")

    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    passthrough: list[str] = []
    if "test" in raw_argv and "--" in raw_argv:
        split = raw_argv.index("--")
        raw_argv, passthrough = raw_argv[:split], raw_argv[split + 1 :]
    args, unknown = parser.parse_known_args(raw_argv)
    if args.command == "test":
        args.extra = [*unknown, *passthrough]
    elif unknown:
        if args.command in {"probe", "bench"}:
            args.extra = [*unknown, *(args.extra or [])]
        else:
            parser.error(f"unrecognized arguments: {' '.join(unknown)}")
    repo_root = (args.repo_root or find_repo_root()).resolve()
    config = load_config(repo_root)

    try:
        if args.command == "build":
            return _cmd_build(args, repo_root, config)
        if args.command == "check":
            return _cmd_check(args, repo_root, config)
        if args.command == "test":
            return _cmd_test(args, repo_root, config)
        if args.command == "release":
            return _cmd_release(args, repo_root, config)
        if args.command == "models":
            return _cmd_models(args, repo_root, config)
        if args.command == "clean":
            return _cmd_clean(args, repo_root, config)
        if args.command == "docs":
            return _cmd_docs(args, repo_root, config)
        if args.command == "setup":
            from .setup import setup
            return setup(repo_root, build=args.build, dry_run=args.dry_run, with_laz=args.with_laz)
        if args.command == "doctor":
            return _cmd_doctor(args, repo_root, config)
        if args.command in {"probe", "bench"}:
            return _cmd_probe_or_bench(args, repo_root, args.command)
        parser.error(f"Unknown command: {args.command}")
    except TestUsageError as exc:
        print(f"[lutty-dev] Error: {exc}", file=sys.stderr)
        return 2
    except (ValueError, FileNotFoundError, RuntimeError) as exc:
        print(f"[lutty-dev] Error: {exc}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("\n[lutty-dev] Interrupted.", file=sys.stderr)
        return 130
    return 0
