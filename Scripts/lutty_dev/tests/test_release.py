"""Unit tests for release preflight, atomic gh commands, release notes, prune, and shared staging."""

from __future__ import annotations

import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_SCRIPTS_DIR = str(Path(__file__).resolve().parent.parent.parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from lutty_dev.config import load_config
from lutty_dev.lock import BoundedResult
from lutty_dev.release import (
    build_gh_release_command,
    generate_release_notes,
    prune_releases,
    release_github,
    run_preflight,
    validate_release_tag,
)
from lutty_dev.shared import format_build_info, format_sha256sums, publish_shared_artifacts
from lutty_dev.toolchain import ToolchainInfo


def _fake_toolchain_ok(_config):
    info = ToolchainInfo(
        clt_path=Path("/Library/Developer/CommandLineTools"),
        swift_path=Path("/Library/Developer/CommandLineTools/usr/bin/swift"),
        swift_version="Apple Swift version 6.4 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)",
        sdk_build="26B118",
        macos_version="15.2",
        macos_build="24C101",
        arch="arm64",
        testing_plugins_dir=Path("/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"),
        frameworks_dir=Path("/Library/Developer/CommandLineTools/Library/Developer/Frameworks"),
        has_testing_framework=True,
        has_coremlcompiler=True,
    )
    return True, "Pinned CLT OK", info


class TestReleasePreflightAndGh(unittest.TestCase):
    def _make_fake_repo(self, tmp: str, changelog_text: str) -> Path:
        root = Path(tmp) / "repo"
        root.mkdir(parents=True)
        (root / "Package.swift").write_text("// swift-tools-version: 6.0\n", encoding="utf-8")
        (root / "CHANGELOG.md").write_text(changelog_text, encoding="utf-8")
        (root / "install.sh").write_text("#!/bin/bash\n", encoding="utf-8")
        return root

    def test_validate_release_tag(self) -> None:
        self.assertEqual(validate_release_tag("v2.0.0-rc4"), "2.0.0-rc4")
        self.assertEqual(validate_release_tag("v1.3.0"), "1.3.0")
        with self.assertRaises(ValueError):
            validate_release_tag("2.0.0")
        with self.assertRaises(ValueError):
            validate_release_tag("v2.0")

    def test_preflight_fails_fast_on_missing_changelog(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_fake_repo(tmp, "## v2.0.0-rc3 — 2026-12-08\n\n- **Feature** — Description.\n")
            cfg = load_config(root, env={})
            calls: list[list[str]] = []

            def fake_runner(cmd, **kwargs):
                calls.append(list(cmd))
                return BoundedResult(returncode=0, stdout="", stderr="", elapsed_seconds=0.0)

            with (
                mock.patch("lutty_dev.release.check_required_tools", return_value=[]),
                mock.patch("lutty_dev.release.platform.system", return_value="Darwin"),
                mock.patch("lutty_dev.release.platform.machine", return_value="arm64"),
            ):
                with self.assertRaises(RuntimeError) as ctx:
                    run_preflight(
                        root,
                        cfg,
                        mode="github",
                        tag="v9.9.9",
                        runner=fake_runner,
                        toolchain_verifier=_fake_toolchain_ok,
                    )
            self.assertIn("Changelog preflight failed", str(ctx.exception))
            # Never invoked git status / swift build / gh release
            self.assertFalse(any(c[:2] == ["git", "status"] for c in calls))

    def test_preflight_fails_fast_on_dirty_tree_for_github(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_fake_repo(tmp, "## v2.0.0-rc4 — 2026-12-08\n\n- **Feature** — Description.\n")
            cfg = load_config(root, env={})

            def fake_runner(cmd, **kwargs):
                if cmd[:2] == ["git", "rev-parse"] and "--abbrev-ref" not in cmd:
                    return BoundedResult(0, "abc1234567890\n", "", 0.0)
                if cmd[:2] == ["git", "rev-parse"]:
                    return BoundedResult(0, "main\n", "", 0.0)
                if cmd[:2] == ["git", "status"]:
                    return BoundedResult(0, " M Sources/LuttyApp/App.swift\n", "", 0.0)
                return BoundedResult(0, "", "", 0.0)

            with (
                mock.patch("lutty_dev.release.check_required_tools", return_value=[]),
                mock.patch("lutty_dev.release.platform.system", return_value="Darwin"),
                mock.patch("lutty_dev.release.platform.machine", return_value="arm64"),
            ):
                with self.assertRaises(RuntimeError) as ctx:
                    run_preflight(
                        root,
                        cfg,
                        mode="github",
                        tag="v2.0.0-rc4",
                        runner=fake_runner,
                        toolchain_verifier=_fake_toolchain_ok,
                    )
            self.assertIn("working tree is dirty", str(ctx.exception))

    def test_atomic_gh_release_command_no_orphan_tag_push(self) -> None:
        notes = Path("/tmp/release-notes.md")
        assets = [Path("/tmp/Lutty.app.zip"), Path("/tmp/Lutty.app.zip.sha256"), Path("/tmp/install.sh")]

        # Prerelease
        cmd_pre = build_gh_release_command(
            tag="v2.0.0-rc4",
            repo="michaelburgess-d/lutty",
            commit="deadbeef1234",
            notes_file=notes,
            assets=assets,
            prerelease=True,
            draft=False,
        )
        self.assertEqual(cmd_pre[:4], ["gh", "release", "create", "v2.0.0-rc4"])
        self.assertIn("--target", cmd_pre)
        self.assertEqual(cmd_pre[cmd_pre.index("--target") + 1], "deadbeef1234")
        self.assertIn("--prerelease", cmd_pre)
        self.assertIn("--latest=false", cmd_pre)
        self.assertNotIn("--verify-tag", cmd_pre)
        self.assertNotIn("--draft", cmd_pre)

        # Stable + draft
        cmd_stable = build_gh_release_command(
            tag="v2.0.0",
            repo="michaelburgess-d/lutty",
            commit="deadbeef1234",
            notes_file=notes,
            assets=assets,
            prerelease=False,
            draft=True,
        )
        self.assertIn("--latest", cmd_stable)
        self.assertIn("--draft", cmd_stable)
        self.assertNotIn("--prerelease", cmd_stable)

    def test_release_github_dry_run_never_pushes_bare_tag(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = self._make_fake_repo(
                tmp,
                "## v2.0.0-rc4 — 2026-12-08\n\n"
                "- **Fast Packager** — Incremental Lutty.app-only default build.\n"
                "- **Atomic Releases** — Single gh release create call.\n",
            )
            cfg = load_config(root, env={})
            recorded_cmds: list[list[str]] = []

            def fake_runner(cmd, **kwargs):
                recorded_cmds.append(list(cmd))
                if cmd[:3] == ["gh", "auth", "status"]:
                    return BoundedResult(0, "Logged in", "", 0.0)
                if cmd[:2] == ["git", "rev-parse"] and "--abbrev-ref" in cmd:
                    return BoundedResult(0, "main\n", "", 0.0)
                if cmd[:2] == ["git", "rev-parse"] and "--verify" in cmd:
                    return BoundedResult(1, "", "", 0.0)  # tag does not exist locally
                if cmd[:2] == ["git", "rev-parse"]:
                    return BoundedResult(0, "cafebabe1234567890\n", "", 0.0)
                if cmd[:2] == ["git", "status"]:
                    return BoundedResult(0, "", "", 0.0)
                if cmd[:2] == ["gh", "api"] and "/commits/" in cmd[2]:
                    return BoundedResult(0, "", "", 0.0)  # commit is pushed
                if cmd[:2] == ["gh", "api"] and "/git/ref/tags/" in cmd[2]:
                    return BoundedResult(1, "", "", 0.0)  # remote tag doesn't exist
                if cmd[:3] == ["gh", "release", "view"]:
                    return BoundedResult(1, "", "", 0.0)  # release doesn't exist
                return BoundedResult(0, "", "", 0.0)

            with (
                mock.patch("lutty_dev.release.check_required_tools", return_value=[]),
                mock.patch("lutty_dev.release.platform.system", return_value="Darwin"),
                mock.patch("lutty_dev.release.platform.machine", return_value="arm64"),
            ):
                res = release_github(
                    root,
                    cfg,
                    tag="v2.0.0-rc4",
                    draft=True,
                    dry_run=True,
                    runner=fake_runner,
                    toolchain_verifier=_fake_toolchain_ok,
                    checks_runner=lambda *a, **kw: 0,
                    swift_tests_runner=lambda *a, **kw: 0,
                )

            self.assertFalse(res["published"])
            gh_cmd = res["ghCommand"]
            self.assertIn("--target", gh_cmd)
            self.assertIn("cafebabe1234567890", gh_cmd)
            self.assertIn("--draft", gh_cmd)
            self.assertIn("--prerelease", gh_cmd)
            # Default GitHub release omits lutty-cli!
            self.assertFalse(any(str(a).endswith("lutty-cli") for a in gh_cmd))
            # Never runs `git push`!
            self.assertFalse(any(c[:2] == ["git", "push"] for c in recorded_cmds))

    def test_release_runs_every_test_and_stops_at_the_first_failure(self) -> None:
        def tiers_run(failing: str | None) -> list[str]:
            ran: list[str] = []

            def tests(*_, tier: str) -> int:
                ran.append(tier)
                return int(tier == failing)

            with (
                tempfile.TemporaryDirectory() as tmp,
                mock.patch("lutty_dev.release.check_required_tools", return_value=[]),
                mock.patch("lutty_dev.release.platform.system", return_value="Darwin"),
                mock.patch("lutty_dev.release.platform.machine", return_value="arm64"),
            ):
                root = self._make_fake_repo(tmp, "## v2.0.0 — 2026-12-08\n\n- **One** — Change.\n")
                args = dict(
                    mode="local",
                    tag="v2.0.0",
                    runner=lambda *a, **kw: BoundedResult(0, "", "", 0.0),
                    toolchain_verifier=_fake_toolchain_ok,
                    checks_runner=lambda *a, **kw: 0,
                    swift_tests_runner=tests,
                    cli_tests_runner=tests,
                )
                if failing is None:
                    run_preflight(root, load_config(root, env={}), **args)
                else:
                    with self.assertRaises(RuntimeError):
                        run_preflight(root, load_config(root, env={}), **args)
            return ran

        self.assertEqual(tiers_run(None), ["fast", "media", "full"])
        self.assertEqual(tiers_run("media"), ["fast", "media"])
        self.assertEqual(tiers_run("full"), ["fast", "media", "full"])

    def test_release_notes_embeds_changelog_bullets(self) -> None:
        notes = generate_release_notes(
            "v2.0.0-rc4",
            "michaelburgess-d/lutty",
            [
                "**Fast Packager** — Cuts rebuilds to 4s.",
                "**Unified Checks** — Single-pass lexer.",
            ],
        )
        self.assertIn("### What's New", notes)
        self.assertIn("- **Fast Packager** — Cuts rebuilds to 4s.", notes)
        self.assertIn("- **Unified Checks** — Single-pass lexer.", notes)
        self.assertIn(
            "https://github.com/michaelburgess-d/lutty/releases/download/v2.0.0-rc4/install.sh",
            notes,
        )


class TestPruneAndSharedStaging(unittest.TestCase):
    def test_prune_keeps_newest_n_by_mtime(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            rel_dir = root / "dist" / "releases"
            rel_dir.mkdir(parents=True)
            names = ["v1.0.0.aaa", "v1.1.0.bbb", "v1.2.0.ccc", "v1.3.0.ddd", "v2.0.0.eee"]
            for idx, name in enumerate(names):
                d = rel_dir / name
                d.mkdir()
                f = d / "payload.bin"
                f.write_bytes(b"x" * 1024)
                mtime = 1_700_000_000 + idx * 100
                os.utime(d, (mtime, mtime))

            # Dry run does not delete anything
            dry = prune_releases(root, keep=2, dry_run=True)
            self.assertEqual([p.name for p in dry.kept], ["v2.0.0.eee", "v1.3.0.ddd"])
            self.assertEqual([p.name for p in dry.removed], ["v1.2.0.ccc", "v1.1.0.bbb", "v1.0.0.aaa"])
            self.assertEqual(dry.reclaimed_bytes, 3072)
            self.assertTrue((rel_dir / "v1.0.0.aaa").is_dir())

            # Real prune deletes older 3
            real = prune_releases(root, keep=2, dry_run=False)
            self.assertEqual(len(real.removed), 3)
            self.assertEqual(sorted(p.name for p in rel_dir.iterdir()), ["v1.3.0.ddd", "v2.0.0.eee"])

    def test_shared_staging_layout_and_verification(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            repo = base / "repo"
            (repo / "Docs").mkdir(parents=True)
            (repo / "Docs" / "CHANGELOG.md").write_text("## v2.0.0-rc4 — 2026-12-08\n- **Item** — Good.\n", encoding="utf-8")

            dist = base / "dist"
            app = dist / "Lutty.app"
            (app / "Contents" / "MacOS").mkdir(parents=True)
            (app / "Contents" / "MacOS" / "Lutty").write_bytes(b"APPBIN")
            (dist / "Lutty_Samples.bundle" / "Samples").mkdir(parents=True)
            cli = dist / "lutty-cli"
            cli.write_bytes(b"CLIBIN")
            os.chmod(cli, 0o755)
            crn = dist / "Lutty_CRNNoise.bundle"
            crn.mkdir()
            (crn / "rnnoise-model.lzfse").write_bytes(b"RNN")
            models = dist / "Lutty_Models.bundle"
            (models / "Contents" / "Resources" / "Models").mkdir(parents=True)
            (models / "Contents" / "Resources" / "Models" / "active.json").write_text("{}\n", encoding="utf-8")

            shared_dir = base / "Shared" / "lutty"
            shared_dir.mkdir(parents=True)
            # Pre-existing user README must be preserved untouched
            (shared_dir / "README-local.txt").write_text("keep me\n", encoding="utf-8")

            cfg = load_config(repo, env={})
            ran_cmds: list[list[str]] = []

            def fake_runner(cmd, cwd=None, **kwargs):
                ran_cmds.append(list(cmd))
                if cmd and cmd[0] == "/usr/bin/ditto" and "-c" in cmd:
                    # Create fake Lutty.app.zip inside cwd
                    assert cwd is not None
                    (Path(cwd) / "Lutty.app.zip").write_bytes(b"ZIPARCHIVEBYTES")
                elif cmd and cmd[0] == "/usr/bin/ditto" and "-x" in cmd:
                    # Unpack fake Lutty.app binary into target temp dir
                    unpack_dir = Path(cmd[-1])
                    (unpack_dir / "Lutty.app" / "Contents" / "MacOS").mkdir(parents=True, exist_ok=True)
                    (unpack_dir / "Lutty.app" / "Contents" / "MacOS" / "Lutty").write_bytes(b"APPBIN")
                return BoundedResult(0, "ok\n", "", 0.0)

            with mock.patch("lutty_dev.shared.subprocess.run") as mock_sub:
                def fake_ditto_copy(cmd, check=False, **kwargs):
                    src, dst = Path(cmd[1]), Path(cmd[2])
                    dst.mkdir(parents=True, exist_ok=True)
                    for item in src.rglob("*"):
                        rel = item.relative_to(src)
                        out = dst / rel
                        if item.is_dir():
                            out.mkdir(parents=True, exist_ok=True)
                        else:
                            out.parent.mkdir(parents=True, exist_ok=True)
                            out.write_bytes(item.read_bytes())
                    return mock.Mock(returncode=0)

                mock_sub.side_effect = fake_ditto_copy
                res = publish_shared_artifacts(
                    repo,
                    cfg,
                    shared_dir=shared_dir,
                    app_bundle=app,
                    cli_binary=cli,
                    crnnoise_bundle=crn,
                    models_bundle=models,
                    version="2.0.0-rc4",
                    build_number="420",
                    branch="main",
                    commit="abcdef123456",
                    dirty=True,
                    compiler="swiftlang-6.4.2.1.9",
                    sdk_build="26B118",
                    bundled_models=("sam2.1-small", "depth-anything-v2-small"),
                    changelog_bullets=("**Fast** — Faster builds.",),
                    verify=True,
                    dry_run=False,
                    runner=fake_runner,
                )

            self.assertTrue(res.verified)
            self.assertEqual((shared_dir / "README-local.txt").read_text(encoding="utf-8"), "keep me\n")
            for expected in (
                "Lutty.app",
                "Lutty.app.zip",
                "Lutty.app.zip.sha256",
                "lutty-cli",
                "Lutty_CRNNoise.bundle",
                "Lutty_Samples.bundle",
                "Lutty_Models.bundle",
                "CHANGELOG.md",
                "SHA256SUMS.txt",
                "BUILD_INFO.txt",
            ):
                self.assertTrue((shared_dir / expected).exists(), f"Missing {expected} in shared dir")

            sums_text = (shared_dir / "SHA256SUMS.txt").read_text(encoding="utf-8")
            self.assertIn("  Lutty.app.zip\n", sums_text)
            self.assertIn("  lutty-cli\n", sums_text)

            info_text = (shared_dir / "BUILD_INFO.txt").read_text(encoding="utf-8")
            self.assertIn("version: 2.0.0-rc4\n", info_text)
            self.assertIn("commit: abcdef123456-dirty\n", info_text)
            self.assertIn("bundled_models: sam2.1-small, depth-anything-v2-small\n", info_text)

            # Verify native archive unpack check and lutty-cli smoke checks were executed
            self.assertTrue(any("-x" in c and "-k" in c for c in ran_cmds))
            self.assertTrue(any(c[-1] == "capabilities" for c in ran_cmds))
            self.assertTrue(any(c[-3:] == ["record", "quick", "status"] for c in ran_cmds))

    def test_formatters(self) -> None:
        self.assertEqual(format_sha256sums([("a", "123"), ("b", "456")]), "123  a\n456  b\n")
        info = format_build_info(
            version="2.0.0",
            build_number="10",
            branch="main",
            commit="abc",
            dirty=False,
            compiler="swift",
            sdk_build="26B118",
            bundled_models=(),
            changelog_bullets=(),
            built_at="2026-12-08T00:00:00Z",
        )
        self.assertIn("commit: abc\n", info)
        self.assertIn("dirty: false\n", info)
        self.assertIn("bundled_models: none\n", info)


if __name__ == "__main__":
    unittest.main()
