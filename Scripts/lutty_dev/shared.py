"""Locked atomic publisher for `~/Shared/lutty` (mjb-air Air/SMB + `lutty_ui.py`)."""

from __future__ import annotations

import datetime
import hashlib
import os
import shutil
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Sequence

from .config import DevConfig
from .lock import BuildLock, run_bounded


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def format_sha256sums(entries: Sequence[tuple[str, str]]) -> str:
    """Format `shasum -a 256 -c` compatible checksum manifest."""
    return "".join(f"{digest}  {name}\n" for name, digest in entries)


def format_build_info(
    *,
    version: str,
    build_number: str,
    branch: str,
    commit: str,
    dirty: bool,
    compiler: str,
    sdk_build: str,
    bundled_models: Sequence[str],
    changelog_bullets: Sequence[str],
    built_at: str | None = None,
) -> str:
    ts = built_at or datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    commit_display = f"{commit}-dirty" if dirty else commit
    lines = [
        f"version: {version}",
        f"build_number: {build_number}",
        f"branch: {branch}",
        f"commit: {commit_display}",
        f"dirty: {'true' if dirty else 'false'}",
        f"built_at_utc: {ts}",
        f"compiler: {compiler}",
        f"sdk_build: {sdk_build}",
        f"bundled_models: {', '.join(bundled_models) if bundled_models else 'none'}",
    ]
    if changelog_bullets:
        lines.append("")
        lines.append("changelog:")
        for bullet in changelog_bullets:
            lines.append(f"- {bullet}")
    return "\n".join(lines) + "\n"


def _copy_entry(src: Path, dst: Path) -> None:
    if dst.exists() or dst.is_symlink():
        if dst.is_dir() and not dst.is_symlink():
            shutil.rmtree(dst)
        else:
            dst.unlink()
    if src.is_dir():
        subprocess.run(["/usr/bin/ditto", str(src), str(dst)], check=True)
    else:
        shutil.copyfile(src, dst)
        shutil.copymode(src, dst)


def _atomic_swap_items(staging_dir: Path, target_dir: Path, names: Sequence[str]) -> None:
    """Swap staged files/dirs into `target_dir` with backup-and-rollback safety."""
    pid = os.getpid()
    backups: list[tuple[Path, Path]] = []
    swapped: list[Path] = []
    try:
        for name in names:
            src = staging_dir / name
            if not src.exists():
                continue
            dst = target_dir / name
            if dst.exists() or dst.is_symlink():
                backup = target_dir / f".{name}.prev.{pid}"
                if backup.exists() or backup.is_symlink():
                    if backup.is_dir() and not backup.is_symlink():
                        shutil.rmtree(backup)
                    else:
                        backup.unlink()
                os.replace(dst, backup)
                backups.append((dst, backup))
            os.replace(src, dst)
            swapped.append(dst)
    except Exception:
        # Roll back swapped entries and restore backups
        for dst in reversed(swapped):
            try:
                if dst.is_dir() and not dst.is_symlink():
                    shutil.rmtree(dst)
                elif dst.exists():
                    dst.unlink()
            except OSError:
                pass
        for dst, backup in reversed(backups):
            try:
                if backup.exists():
                    os.replace(backup, dst)
            except OSError:
                pass
        raise
    else:
        for _, backup in backups:
            try:
                if backup.is_dir() and not backup.is_symlink():
                    shutil.rmtree(backup)
                elif backup.exists():
                    backup.unlink()
            except OSError:
                pass


@dataclass
class SharedPublishResult:
    shared_dir: Path
    version: str
    build_number: str
    commit: str
    dirty: bool
    app_zip_sha256: str
    cli_sha256: str
    items_published: tuple[str, ...]
    verified: bool

    def to_dict(self) -> dict[str, Any]:
        return {
            "sharedDir": str(self.shared_dir),
            "version": self.version,
            "buildNumber": self.build_number,
            "commit": self.commit,
            "dirty": self.dirty,
            "appZipSha256": self.app_zip_sha256,
            "cliSha256": self.cli_sha256,
            "itemsPublished": list(self.items_published),
            "verified": self.verified,
        }


def publish_shared_artifacts(
    repo_root: Path,
    config: DevConfig,
    *,
    shared_dir: Path,
    app_bundle: Path,
    cli_binary: Path,
    crnnoise_bundle: Path,
    models_bundle: Path | None,
    version: str,
    build_number: str,
    branch: str,
    commit: str,
    dirty: bool,
    compiler: str,
    sdk_build: str,
    bundled_models: Sequence[str],
    changelog_bullets: Sequence[str],
    verify: bool = True,
    dry_run: bool = False,
    runner=run_bounded,
) -> SharedPublishResult:
    """Atomically stage and publish built artifacts into `shared_dir` (default `~/Shared/lutty`)."""
    target_dir = shared_dir.expanduser().resolve()
    managed_names = [
        "Lutty.app",
        "Lutty.app.zip",
        "Lutty.app.zip.sha256",
        "lutty-cli",
        "Lutty_CRNNoise.bundle",
        "CHANGELOG.md",
        "SHA256SUMS.txt",
        "BUILD_INFO.txt",
    ]
    if models_bundle is not None and models_bundle.is_dir():
        managed_names.append("Lutty_Models.bundle")

    installer_template = repo_root / "Scripts" / "install-and-run-on-air.sh"
    if installer_template.is_file():
        managed_names.append("install-and-run-on-air.sh")

    if dry_run:
        return SharedPublishResult(
            shared_dir=target_dir,
            version=version,
            build_number=build_number,
            commit=commit,
            dirty=dirty,
            app_zip_sha256="(dry-run)",
            cli_sha256="(dry-run)",
            items_published=tuple(managed_names),
            verified=False,
        )

    target_dir.mkdir(parents=True, exist_ok=True)
    lock_path = target_dir / ".publish.lock"

    with BuildLock(repo_root, lock_path=lock_path, label=f"shared publish lock ({lock_path})"):
        staging_dir = target_dir / f".staging.{os.getpid()}"
        if staging_dir.exists():
            shutil.rmtree(staging_dir)
        staging_dir.mkdir(parents=True, exist_ok=True)
        try:
            # Stage Lutty.app & create Lutty.app.zip
            staged_app = staging_dir / "Lutty.app"
            _copy_entry(app_bundle, staged_app)

            staged_zip = staging_dir / "Lutty.app.zip"
            runner(
                [
                    "/usr/bin/ditto",
                    "-c",
                    "-k",
                    "--norsrc",
                    "--keepParent",
                    "Lutty.app",
                    "Lutty.app.zip",
                ],
                cwd=staging_dir,
                check=True,
            )
            zip_sha = sha256_file(staged_zip)
            (staging_dir / "Lutty.app.zip.sha256").write_text(
                f"{zip_sha}  Lutty.app.zip\n", encoding="utf-8"
            )

            # Stage lutty-cli, CRNNoise, optional Models, CHANGELOG
            staged_cli = staging_dir / "lutty-cli"
            _copy_entry(cli_binary, staged_cli)
            os.chmod(staged_cli, 0o755)
            cli_sha = sha256_file(staged_cli)

            _copy_entry(crnnoise_bundle, staging_dir / "Lutty_CRNNoise.bundle")
            if models_bundle is not None and models_bundle.is_dir():
                _copy_entry(models_bundle, staging_dir / "Lutty_Models.bundle")

            changelog_src = repo_root / "CHANGELOG.md"
            if changelog_src.is_file():
                _copy_entry(changelog_src, staging_dir / "CHANGELOG.md")

            if installer_template.is_file():
                staged_inst = staging_dir / "install-and-run-on-air.sh"
                _copy_entry(installer_template, staged_inst)
                os.chmod(staged_inst, 0o755)

            # Write SHA256SUMS.txt & BUILD_INFO.txt
            (staging_dir / "SHA256SUMS.txt").write_text(
                format_sha256sums([("Lutty.app.zip", zip_sha), ("lutty-cli", cli_sha)]),
                encoding="utf-8",
            )
            (staging_dir / "BUILD_INFO.txt").write_text(
                format_build_info(
                    version=version,
                    build_number=build_number,
                    branch=branch,
                    commit=commit,
                    dirty=dirty,
                    compiler=compiler,
                    sdk_build=sdk_build,
                    bundled_models=bundled_models,
                    changelog_bullets=changelog_bullets,
                ),
                encoding="utf-8",
            )

            # Atomic swap into target_dir (preserves README-mjb-air.txt and any other existing files)
            _atomic_swap_items(staging_dir, target_dir, managed_names)
        finally:
            if staging_dir.exists():
                shutil.rmtree(staging_dir, ignore_errors=True)

        verified = False
        if verify:
            installer = target_dir / "install-and-run-on-air.sh"
            if installer.is_file():
                print(f"[shared] Verifying via {installer} --verify-only…", file=sys.stderr)
                runner([str(installer), "--verify-only"], cwd=target_dir, check=True)
            published_cli = target_dir / "lutty-cli"
            print(f"[shared] Running lutty-cli smoke checks ({published_cli})…", file=sys.stderr)
            runner([str(published_cli), "capabilities"], cwd=target_dir, capture_output=True, check=True)
            runner([str(published_cli), "record", "quick", "status"], cwd=target_dir, capture_output=True, check=True)
            verified = True

    return SharedPublishResult(
        shared_dir=target_dir,
        version=version,
        build_number=build_number,
        commit=commit,
        dirty=dirty,
        app_zip_sha256=zip_sha,
        cli_sha256=cli_sha,
        items_published=tuple(managed_names),
        verified=verified,
    )
