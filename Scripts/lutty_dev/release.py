"""Unified release pipeline (`local`, `shared`, `github`, `prune`) with fail-fast preflight."""

from __future__ import annotations

import os
import platform
import re
import shutil
import subprocess
import sys
import tempfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable, Sequence

from .bundle import BundleResult, package_app, run_changelog_check
from .config import (
    DevConfig,
    default_git_build_number,
    latest_changelog_dev_version,
    resolve_changelog_path,
)
from .lock import BoundedResult, run_bounded
from .models import select_bundle_models
from .profiles import resolve_profile
from .sample_pack import ARCHIVE
from .shared import SharedPublishResult, format_sha256sums, publish_shared_artifacts, sha256_file
from .test import run_cli_tests, run_swift_tests
from .toolchain import check_required_tools, detect_toolchain, verify_release_toolchain


TAG_RE = re.compile(r"^v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$")


def validate_release_tag(tag: str) -> str:
    """Validate `vMAJOR.MINOR.PATCH[-PRERELEASE]` and return the bare semver string."""
    if not TAG_RE.fullmatch(tag):
        raise ValueError(
            f"Invalid release tag {tag!r}. Expected format: vMAJOR.MINOR.PATCH[-PRERELEASE]"
        )
    return tag[1:]


def is_prerelease_tag(tag: str) -> bool:
    return "-" in tag


def generate_release_notes(tag: str, repo: str, bullets: Sequence[str]) -> str:
    """Generate changelog-driven GitHub release notes preserving the `install.sh` instructions."""
    lines: list[str] = [
        "Lutty for Apple silicon Macs running macOS 14 or later.",
        "",
    ]
    if bullets:
        lines.append("### What's New")
        lines.append("")
        for bullet in bullets:
            lines.append(f"- {bullet}")
        lines.append("")

    lines.extend([
        "### Install or update",
        "",
        "Quit Lutty before updating.",
        "",
        "```sh",
        f"curl -fsSL https://github.com/{repo}/releases/latest/download/install.sh | sudo bash",
        "```",
        "",
        f"To install exactly {tag}:",
        "",
        "```sh",
        f"curl -fsSL https://github.com/{repo}/releases/download/{tag}/install.sh | sudo bash -s -- {tag}",
        "```",
        "",
        (
            "The installer checks for Apple silicon and macOS 14 or later. "
            "It verifies the archive SHA-256 checksum and requires an executable Lutty file, "
            "the expected bundle identifier, and an app version matching the release tag. "
            "It signs Lutty ad hoc and verifies the staged signature before installing it in `/Applications`. "
            "The optional sample ZIP downloads separately into `/Library/Application Support/Lutty`. "
            "Unchanged samples are reused. Rerun the installer to retry a failed download."
        ),
        "",
    ])
    return "\n".join(lines)


def build_gh_release_command(
    *,
    tag: str,
    repo: str,
    commit: str,
    notes_file: Path,
    assets: Sequence[Path],
    prerelease: bool,
    draft: bool = False,
) -> list[str]:
    """Build atomic `gh release create --target <commit>` command (zero orphan tag risk)."""
    cmd = [
        "gh",
        "release",
        "create",
        tag,
        "--repo",
        repo,
        "--target",
        commit,
        "--title",
        f"Lutty {tag}",
        "--notes-file",
        str(notes_file),
    ]
    if draft:
        cmd.append("--draft")
    if prerelease:
        cmd.extend(["--prerelease", "--latest=false"])
    else:
        cmd.append("--latest")
    cmd.extend(str(a) for a in assets)
    return cmd


@dataclass
class PreflightResult:
    mode: str  # "local", "shared", "github"
    version: str
    tag: str | None
    build_number: str
    branch: str
    commit: str
    short_sha: str
    dirty: bool
    prerelease: bool
    compiler: str
    sdk_build: str
    changelog_bullets: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)


def _git_info(repo_root: Path, runner: Callable[..., BoundedResult]) -> tuple[str, str, str, bool]:
    commit = runner(["git", "rev-parse", "HEAD"], cwd=repo_root, capture_output=True, check=True).stdout.strip()
    short_sha = commit[:7]
    branch_res = runner(
        ["git", "rev-parse", "--abbrev-ref", "HEAD"],
        cwd=repo_root,
        capture_output=True,
        check=False,
    )
    branch = branch_res.stdout.strip() if branch_res.returncode == 0 else "HEAD"
    porcelain = runner(
        ["git", "status", "--porcelain"],
        cwd=repo_root,
        capture_output=True,
        check=True,
    ).stdout.strip()
    dirty = bool(porcelain)
    return commit, short_sha, branch, dirty


def _run_static_checks_gate(repo_root: Path, *, strict: bool = False) -> int:
    try:
        from .checks import run_checks  # type: ignore[attr-defined]

        return run_checks(
            repo_root,
            only=["accessibility", "icon_only", "theme_literals", "section_inventory", "code_hygiene", "raw_errors",
                  "symbol_names"],
            strict=strict,
            summary=True,
        )
    except (ImportError, AttributeError):
        print(
            "[release] Note: lutty_dev.checks not yet present; skipping unified static checks gate.",
            file=sys.stderr,
        )
        return 0


def run_preflight(
    repo_root: Path,
    config: DevConfig,
    *,
    mode: str,
    tag: str | None = None,
    version: str | None = None,
    prerelease_override: bool | None = None,
    clean_only: bool = False,
    skip_checks: bool = False,
    skip_tests: bool = False,
    dry_run: bool = False,
    runner: Callable[..., BoundedResult] = run_bounded,
    toolchain_verifier=verify_release_toolchain,
    checks_runner=_run_static_checks_gate,
    swift_tests_runner=run_swift_tests,
    cli_tests_runner=run_cli_tests,
) -> PreflightResult:
    """Run ordered fail-fast preflight gates BEFORE compiling any Swift."""
    warnings: list[str] = []

    # Gate 1: Host & tools check
    if platform.system() != "Darwin":
        raise RuntimeError("Build releases on macOS.")
    if platform.machine() != "arm64":
        raise RuntimeError(f"Lutty releases require Apple silicon (arm64); detected {platform.machine()}.")

    required_tools = ["rsvg-convert", "iconutil", "codesign", "ditto", "plutil", "lipo", "strip"]
    if mode == "github":
        required_tools.append("gh")
    missing = check_required_tools(tuple(required_tools))
    if missing:
        raise RuntimeError(f"Missing required release tool(s): {', '.join(missing)}")

    if mode == "github":
        auth = runner(["gh", "auth", "status"], cwd=repo_root, capture_output=True, check=False)
        if auth.returncode != 0:
            raise RuntimeError("Install and authenticate the GitHub CLI first (`gh auth login`).")

    # Gate 2: Pinned release toolchain check
    tc_ok, tc_msg, tc_info = toolchain_verifier(config)
    if not tc_ok:
        raise RuntimeError(tc_msg)

    # Gate 3: Version, tag & CHANGELOG.md check (fail-fast in ~40ms!)
    if mode in {"local", "github"}:
        if not tag:
            raise ValueError(f"`release {mode}` requires a semver tag such as v2.0.0-rc4.")
        resolved_version = validate_release_tag(tag)
        prerelease = is_prerelease_tag(tag) if prerelease_override is None else prerelease_override
    else:
        raw_v = version or config.build.version or latest_changelog_dev_version(repo_root)
        resolved_version = raw_v[1:] if raw_v.startswith("v") and len(raw_v) >= 2 and raw_v[1].isdigit() else raw_v
        tag = f"v{resolved_version}"
        prerelease = is_prerelease_tag(resolved_version) if prerelease_override is None else prerelease_override

    cl_ok, cl_bullets, cl_msg = run_changelog_check(
        repo_root,
        version=resolved_version,
        changelog_path=resolve_changelog_path(repo_root),
    )
    if not cl_ok:
        if mode in {"local", "github"}:
            raise RuntimeError(f"Changelog preflight failed: {cl_msg}")
        warnings.append(f"Changelog section not found for {resolved_version}: {cl_msg}")
        cl_bullets = []

    # Gate 4: Git hygiene check
    commit, short_sha, branch, dirty = _git_info(repo_root, runner)
    build_number = config.build.build_number or default_git_build_number(repo_root)

    if dirty:
        if mode == "github" or clean_only:
            raise RuntimeError("Commit all release sources before building (working tree is dirty).")
        warnings.append("Working tree has uncommitted changes (allowed for local/shared; tagged -dirty).")

    if mode == "github":
        repo = config.release.repo
        # Ensure HEAD commit exists on GitHub
        remote_commit = runner(
            ["gh", "api", f"repos/{repo}/commits/{commit}", "--silent"],
            cwd=repo_root,
            capture_output=True,
            check=False,
        )
        if remote_commit.returncode != 0:
            raise RuntimeError(f"Push commit {commit} to {repo} before releasing.")

        # Ensure tag does not already exist locally
        local_tag = runner(
            ["git", "rev-parse", "-q", "--verify", f"refs/tags/{tag}"],
            cwd=repo_root,
            capture_output=True,
            check=False,
        )
        if local_tag.returncode == 0:
            raise RuntimeError(f"Git tag {tag} already exists locally.")

        # Ensure tag does not already exist on GitHub (release or ref)
        existing_rel = runner(
            ["gh", "release", "view", tag, "--repo", repo],
            cwd=repo_root,
            capture_output=True,
            check=False,
        )
        if existing_rel.returncode == 0:
            raise RuntimeError(f"Release {tag} already exists on {repo}.")

        existing_ref = runner(
            ["gh", "api", f"repos/{repo}/git/ref/tags/{tag}", "--silent"],
            cwd=repo_root,
            capture_output=True,
            check=False,
        )
        if existing_ref.returncode == 0:
            raise RuntimeError(f"Git tag {tag} already exists on {repo}.")

    # Gate 5: Static checks gate
    if not skip_checks and not dry_run:
        rc = checks_runner(repo_root, strict=False)
        if rc != 0:
            raise RuntimeError(f"Static checks failed with exit code {rc}.")

    # Gate 6: Every test (skippable only via explicit --skip-tests). The Swift suite is small because the full
    # command-line tier covers the whole program, so a release needs both.
    if not skip_tests and not dry_run:
        for tier in ("fast", "media"):
            rc = swift_tests_runner(repo_root, config, tier=tier)
            if rc != 0:
                raise RuntimeError(f"The {tier} Swift tests failed with exit code {rc}.")
        rc = cli_tests_runner(repo_root, config, tier="full")
        if rc != 0:
            raise RuntimeError(f"The command-line tests failed with exit code {rc}.")

    return PreflightResult(
        mode=mode,
        version=resolved_version,
        tag=tag,
        build_number=build_number,
        branch=branch,
        commit=commit,
        short_sha=short_sha,
        dirty=dirty,
        prerelease=prerelease,
        compiler=tc_info.swift_version.splitlines()[0] if tc_info.swift_version else "unknown",
        sdk_build=tc_info.sdk_build or "unknown",
        changelog_bullets=cl_bullets,
        warnings=warnings,
    )


@dataclass
class LocalReleaseResult:
    tag: str
    version: str
    build_number: str
    commit: str
    output_dir: Path
    app_path: Path
    zip_path: Path
    zip_sha256_path: Path
    zip_sha256: str
    notes_path: Path
    cli_path: Path | None
    sha256sums_path: Path | None
    prerelease: bool
    dry_run: bool

    def to_dict(self) -> dict[str, Any]:
        return {
            "tag": self.tag,
            "version": self.version,
            "buildNumber": self.build_number,
            "commit": self.commit,
            "outputDir": str(self.output_dir),
            "sampleZipPath": str(self.output_dir / ARCHIVE),
            "appPath": str(self.app_path),
            "zipPath": str(self.zip_path),
            "zipSha256Path": str(self.zip_sha256_path),
            "zipSha256": self.zip_sha256,
            "notesPath": str(self.notes_path),
            "cliPath": str(self.cli_path) if self.cli_path else None,
            "sha256sumsPath": str(self.sha256sums_path) if self.sha256sums_path else None,
            "prerelease": self.prerelease,
            "dryRun": self.dry_run,
        }


def release_local(
    repo_root: Path,
    config: DevConfig,
    *,
    tag: str,
    with_cli: bool = False,
    prerelease_override: bool | None = None,
    clean_only: bool = False,
    skip_checks: bool = False,
    skip_tests: bool = False,
    dry_run: bool = False,
    preflight_override: PreflightResult | None = None,
    runner: Callable[..., BoundedResult] = run_bounded,
) -> LocalReleaseResult:
    """Build, sign, archive, unpack-verify, and generate changelog-driven notes locally."""
    pre = preflight_override or run_preflight(
        repo_root,
        config,
        mode="local",
        tag=tag,
        prerelease_override=prerelease_override,
        clean_only=clean_only,
        skip_checks=skip_checks,
        skip_tests=skip_tests,
        dry_run=dry_run,
        runner=runner,
    )

    releases_root = repo_root / "dist" / "releases"
    output_dir = releases_root / f"{tag}.{pre.short_sha}"
    app_path = output_dir / "Lutty.app"
    zip_path = output_dir / "Lutty.app.zip"
    zip_sha_path = output_dir / "Lutty.app.zip.sha256"
    notes_path = output_dir / "release-notes.md"
    cli_path = (output_dir / "lutty-cli") if with_cli else None
    sums_path = (output_dir / "SHA256SUMS.txt") if with_cli else None

    notes_text = generate_release_notes(tag, config.release.repo, pre.changelog_bullets)

    if dry_run:
        print(f"[dry-run] Local release plan for {tag} (commit {pre.short_sha}):")
        print(f"  Output dir : {output_dir}")
        print(f"  Products   : {'Lutty, lutty-cli' if with_cli else 'Lutty (only)'}")
        print(f"  Version    : {pre.version} (build {pre.build_number})")
        print(f"  Prerelease : {pre.prerelease}")
        print(f"  Toolchain  : {pre.compiler} / SDK {pre.sdk_build}")
        print(f"  Changelog  : {len(pre.changelog_bullets)} bullet(s)")
        for w in pre.warnings:
            print(f"  Warning    : {w}")
        return LocalReleaseResult(
            tag=tag,
            version=pre.version,
            build_number=pre.build_number,
            commit=pre.commit,
            output_dir=output_dir,
            app_path=app_path,
            zip_path=zip_path,
            zip_sha256_path=zip_sha_path,
            zip_sha256="(dry-run)",
            notes_path=notes_path,
            cli_path=cli_path,
            sha256sums_path=sums_path,
            prerelease=pre.prerelease,
            dry_run=True,
        )

    old_umask = os.umask(0o022)
    try:
        output_dir.mkdir(parents=True, exist_ok=True)
        profile = resolve_profile(
            "release",
            config,
            overrides={"with_cli": with_cli, "check_changelog": False},
        )
        package_app(
            repo_root,
            config,
            profile,
            version=pre.version,
            build_number=pre.build_number,
            output_dir=output_dir,
            release_commit=pre.commit if not pre.dirty else None,
            skip_changelog_check=True,
            dry_run=False,
        )

        # Verify architecture and bundle signature
        archs = runner(
            ["/usr/bin/lipo", "-archs", str(app_path / "Contents" / "MacOS" / "Lutty")],
            capture_output=True,
            check=True,
        ).stdout.strip()
        if archs != "arm64":
            raise RuntimeError(f"Expected an arm64-only Lutty executable (got {archs!r}).")

        runner(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app_path)], check=True)

        # Archive Lutty.app -> Lutty.app.zip, write SHA-256, unpack & verify
        if zip_path.exists():
            zip_path.unlink()
        runner(
            ["/usr/bin/ditto", "-c", "-k", "--norsrc", "--keepParent", "Lutty.app", "Lutty.app.zip"],
            cwd=output_dir,
            check=True,
        )
        zip_sha = sha256_file(zip_path)
        zip_sha_path.write_text(f"{zip_sha}  Lutty.app.zip\n", encoding="utf-8")

        with tempfile.TemporaryDirectory(prefix="lutty-release-verify-") as tmp:
            unpacked = Path(tmp) / "unpacked"
            runner(["/usr/bin/ditto", "-x", "-k", str(zip_path), str(unpacked)], check=True)
            runner(
                ["/usr/bin/codesign", "--verify", "--deep", "--strict", str(unpacked / "Lutty.app")],
                check=True,
            )

        notes_path.write_text(notes_text, encoding="utf-8")

        if with_cli and cli_path is not None and sums_path is not None:
            cli_sha = sha256_file(cli_path)
            sums_path.write_text(
                format_sha256sums([("Lutty.app.zip", zip_sha), ("lutty-cli", cli_sha), (ARCHIVE, sha256_file(output_dir / ARCHIVE))]),
                encoding="utf-8",
            )
    finally:
        os.umask(old_umask)

    print(f"Local app: {app_path}")
    print(f"Archive  : {zip_path} (sha256: {zip_sha})")
    print(f"Samples  : {output_dir / ARCHIVE}")
    print(f"Notes    : {notes_path}")
    print(f"Open with: open {app_path}")

    return LocalReleaseResult(
        tag=tag,
        version=pre.version,
        build_number=pre.build_number,
        commit=pre.commit,
        output_dir=output_dir,
        app_path=app_path,
        zip_path=zip_path,
        zip_sha256_path=zip_sha_path,
        zip_sha256=zip_sha,
        notes_path=notes_path,
        cli_path=cli_path,
        sha256sums_path=sums_path,
        prerelease=pre.prerelease,
        dry_run=False,
    )


def release_shared(
    repo_root: Path,
    config: DevConfig,
    *,
    version: str | None = None,
    shared_dir: Path | None = None,
    clean_only: bool = False,
    skip_checks: bool = False,
    skip_tests: bool = False,
    dry_run: bool = False,
    runner: Callable[..., BoundedResult] = run_bounded,
) -> SharedPublishResult:
    """Build Lutty.app + lutty-cli + Lutty_Models.bundle and publish atomically to `~/Shared/lutty`."""
    pre = run_preflight(
        repo_root,
        config,
        mode="shared",
        version=version,
        clean_only=clean_only,
        skip_checks=skip_checks,
        skip_tests=skip_tests,
        dry_run=dry_run,
        runner=runner,
    )
    target_dir = config.resolve_shared_dir(shared_dir)
    manifest_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelManifest.swift"
    bundled_models: list[str] = []
    if manifest_path.is_file():
        _, selected = select_bundle_models(manifest_path)
        bundled_models = [m["id"] for m in selected]

    if dry_run:
        print(f"[dry-run] Shared publish plan -> {target_dir}:")
        print(f"  Version    : {pre.version} (build {pre.build_number})")
        print(f"  Commit     : {pre.commit}{'-dirty' if pre.dirty else ''} ({pre.branch})")
        print(f"  Products   : Lutty, lutty-cli, Lutty_CRNNoise.bundle, Lutty_Models.bundle, Lutty_Samples.bundle")
        print(f"  Models     : {', '.join(bundled_models) if bundled_models else 'none'}")
        for w in pre.warnings:
            print(f"  Warning    : {w}")
        return publish_shared_artifacts(
            repo_root,
            config,
            shared_dir=target_dir,
            app_bundle=repo_root / "dist" / "Lutty.app",
            cli_binary=repo_root / "dist" / "lutty-cli",
            crnnoise_bundle=repo_root / "dist" / "Lutty_CRNNoise.bundle",
            models_bundle=repo_root / "dist" / "Lutty_Models.bundle",
            version=pre.version,
            build_number=pre.build_number,
            branch=pre.branch,
            commit=pre.commit,
            dirty=pre.dirty,
            compiler=pre.compiler,
            sdk_build=pre.sdk_build,
            bundled_models=bundled_models,
            changelog_bullets=pre.changelog_bullets,
            verify=False,
            dry_run=True,
            runner=runner,
        )

    profile = resolve_profile("shared", config, overrides={"with_cli": True})
    bundle_res: BundleResult = package_app(
        repo_root,
        config,
        profile,
        version=pre.version,
        build_number=pre.build_number,
        release_commit=pre.commit if not pre.dirty else None,
        skip_changelog_check=True,
        dry_run=False,
    )
    assert bundle_res.cli_path is not None
    return publish_shared_artifacts(
        repo_root,
        config,
        shared_dir=target_dir,
        app_bundle=bundle_res.app_path,
        cli_binary=bundle_res.cli_path,
        crnnoise_bundle=bundle_res.output_dir / "Lutty_CRNNoise.bundle",
        models_bundle=bundle_res.models_bundle_path,
        version=pre.version,
        build_number=pre.build_number,
        branch=pre.branch,
        commit=pre.commit,
        dirty=pre.dirty,
        compiler=pre.compiler,
        sdk_build=pre.sdk_build,
        bundled_models=bundled_models if profile.bundle_models else (),
        changelog_bullets=pre.changelog_bullets,
        verify=True,
        dry_run=False,
        runner=runner,
    )


def release_github(
    repo_root: Path,
    config: DevConfig,
    *,
    tag: str,
    with_cli: bool = False,
    prerelease_override: bool | None = None,
    draft: bool = False,
    also_shared: bool = False,
    shared_dir: Path | None = None,
    skip_checks: bool = False,
    skip_tests: bool = False,
    dry_run: bool = False,
    runner: Callable[..., BoundedResult] = run_bounded,
    toolchain_verifier=verify_release_toolchain,
    checks_runner=_run_static_checks_gate,
    swift_tests_runner=run_swift_tests,
    cli_tests_runner=run_cli_tests,
) -> dict[str, Any]:
    """Run fail-fast preflight, build locally, and atomically create a GitHub release via `gh`."""
    pre = run_preflight(
        repo_root,
        config,
        mode="github",
        tag=tag,
        prerelease_override=prerelease_override,
        clean_only=True,
        skip_checks=skip_checks,
        skip_tests=skip_tests,
        dry_run=dry_run,
        runner=runner,
        toolchain_verifier=toolchain_verifier,
        checks_runner=checks_runner,
        swift_tests_runner=swift_tests_runner,
        cli_tests_runner=cli_tests_runner,
    )

    local_res = release_local(
        repo_root,
        config,
        tag=tag,
        with_cli=with_cli,
        prerelease_override=pre.prerelease,
        clean_only=True,
        skip_checks=True,
        skip_tests=True,
        dry_run=dry_run,
        preflight_override=pre,
        runner=runner,
    )

    install_sh = repo_root / "Scripts" / "install.sh"
    if not install_sh.is_file():
        install_sh = repo_root / "install.sh"
    assets: list[Path] = [local_res.zip_path, local_res.zip_sha256_path, install_sh,
                          local_res.output_dir / ARCHIVE, local_res.output_dir / (ARCHIVE + ".sha256")]
    if with_cli and local_res.cli_path is not None and local_res.sha256sums_path is not None:
        assets.extend([local_res.cli_path, local_res.sha256sums_path])

    gh_cmd = build_gh_release_command(
        tag=tag,
        repo=config.release.repo,
        commit=pre.commit,
        notes_file=local_res.notes_path,
        assets=assets,
        prerelease=pre.prerelease,
        draft=draft,
    )

    if dry_run:
        print(f"[dry-run] GitHub command: {' '.join(gh_cmd)}")
        if also_shared:
            print(f"[dry-run] Would also publish to {config.resolve_shared_dir(shared_dir)}")
        return {
            "local": local_res.to_dict(),
            "ghCommand": gh_cmd,
            "published": False,
            "alsoShared": also_shared,
        }

    runner(gh_cmd, cwd=repo_root, check=True)

    shared_res: SharedPublishResult | None = None
    if also_shared:
        shared_res = release_shared(
            repo_root,
            config,
            version=pre.version,
            shared_dir=shared_dir,
            clean_only=True,
            skip_checks=True,
            skip_tests=True,
            dry_run=False,
            runner=runner,
        )

    return {
        "local": local_res.to_dict(),
        "ghCommand": gh_cmd,
        "published": True,
        "shared": shared_res.to_dict() if shared_res else None,
    }


def _dir_size_bytes(path: Path) -> int:
    total = 0
    for root, _, files in os.walk(path):
        for fname in files:
            try:
                total += os.lstat(os.path.join(root, fname)).st_size
            except OSError:
                pass
    return total


@dataclass
class PruneResult:
    kept: list[Path]
    removed: list[Path]
    reclaimed_bytes: int
    dry_run: bool


def prune_releases(repo_root: Path, *, keep: int = 3, dry_run: bool = False) -> PruneResult:
    """Remove older directories under `dist/releases/`, keeping the newest `keep` by mtime."""
    if keep < 0:
        raise ValueError("--keep must be >= 0")
    releases_root = repo_root / "dist" / "releases"
    if not releases_root.is_dir():
        return PruneResult(kept=[], removed=[], reclaimed_bytes=0, dry_run=dry_run)

    dirs = [p for p in releases_root.iterdir() if p.is_dir()]
    dirs.sort(key=lambda p: (p.stat().st_mtime_ns, p.name), reverse=True)

    kept = dirs[:keep]
    to_remove = dirs[keep:]
    reclaimed = sum(_dir_size_bytes(d) for d in to_remove)

    if not dry_run:
        for d in to_remove:
            shutil.rmtree(d)

    return PruneResult(kept=kept, removed=to_remove, reclaimed_bytes=reclaimed, dry_run=dry_run)
