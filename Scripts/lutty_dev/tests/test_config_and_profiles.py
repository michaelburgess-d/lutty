"""Unit tests for layered config, build profiles, dynamic Package.swift parsing, and `--changed` DAG."""

from __future__ import annotations

import sys
import tempfile
import unittest
from dataclasses import replace
from pathlib import Path
from unittest import mock

_SCRIPTS_DIR = str(Path(__file__).resolve().parent.parent.parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from lutty_dev import find_repo_root, toolchain
from lutty_dev.config import (
    _parse_toml_fallback,
    detect_native_debug_marker,
    latest_changelog_dev_version,
    latest_changelog_release_version,
    load_config,
    load_toml_text,
)
from lutty_dev.bundle import package_app
from lutty_dev.profiles import resolve_profile
from lutty_dev.swiftpm import build_swift_command, parse_package_manifest
from lutty_dev.test import FAST_SERIAL_PATTERNS, TestUsageError, validate_swift_test_args


class TestReleaseToolchain(unittest.TestCase):
    def _verify(self, compiler: str, sdk_build: str) -> tuple[bool, str]:
        info = replace(
            toolchain.detect_toolchain(self.config),
            swift_version=f"Apple Swift version 6.4 ({compiler})",
            sdk_build=sdk_build,
        )
        with mock.patch.object(toolchain, "detect_toolchain", return_value=info):
            ok, msg, _ = toolchain.verify_release_toolchain(self.config)
        return ok, msg

    def setUp(self) -> None:
        self.config = load_config(find_repo_root(), env={})

    def test_each_approved_pair_is_accepted(self) -> None:
        approved = self.config.toolchain.release_toolchains
        self.assertEqual([tc.clt for tc in approved], ["27.0", "27.2"])
        for tc in approved:
            self.assertTrue(self._verify(tc.compiler, tc.sdk_build)[0], tc.clt)

    def test_mixed_and_unknown_toolchains_are_refused(self) -> None:
        old, new = self.config.toolchain.release_toolchains
        for compiler, sdk in ((old.compiler, new.sdk_build), (new.compiler, old.sdk_build),
                              ("swiftlang-9.9.9 clang-9999", old.sdk_build), (old.compiler, "")):
            ok, msg = self._verify(compiler, sdk)
            self.assertFalse(ok)
            self.assertIn("CLT 27.0", msg)
            self.assertIn("CLT 27.2", msg)


class TestConfigAndToml(unittest.TestCase):
    def test_fallback_toml_parser_matches_repo_config(self) -> None:
        repo_root = find_repo_root()
        toml_text = (repo_root / "Scripts" / "lutty-dev.toml").read_text(encoding="utf-8")
        parsed_stdlib = load_toml_text(toml_text)
        parsed_fallback = _parse_toml_fallback(toml_text)
        self.assertEqual(parsed_stdlib, parsed_fallback)
        self.assertEqual(parsed_fallback["build"]["profile"], "fast")
        self.assertEqual(parsed_fallback["release"]["keep_releases"], 3)
        self.assertAlmostEqual(parsed_fallback["build"]["load_limit"], 12.0)

    def test_layered_config_precedence(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "lutty-dev.toml").write_text(
                '[build]\nprofile = "fast"\njobs = 6\nsign_identity = "repo-id"\nbundle_models = true\n'
                '[release]\nkeep_releases = 4\n',
                encoding="utf-8",
            )
            (root / ".lutty-dev.local.toml").write_text(
                '[build]\njobs = 8\nsign_identity = "local-id"\nbundle_models = false\n',
                encoding="utf-8",
            )

            # Layer 2 + 3: local overrides repo
            cfg_local = load_config(root, env={})
            self.assertEqual(cfg_local.build.jobs, 8)
            self.assertEqual(cfg_local.build.sign_identity, "local-id")
            self.assertFalse(cfg_local.build.bundle_models)
            self.assertEqual(cfg_local.release.keep_releases, 4)

            # Layer 4: env overrides local
            cfg_env = load_config(
                root,
                env={
                    "LUTTY_BUILD_JOBS": "10",
                    "LUTTY_CODESIGN_IDENTITY": "env-id",
                    "LUTTY_BUNDLE_MODELS": "1",
                },
            )
            self.assertEqual(cfg_env.build.jobs, 10)
            self.assertEqual(cfg_env.build.sign_identity, "env-id")
            self.assertTrue(cfg_env.build.bundle_models)

            # Layer 5: CLI overrides env
            cfg_cli = load_config(
                root,
                env={"LUTTY_BUILD_JOBS": "10", "LUTTY_CODESIGN_IDENTITY": "env-id"},
                cli_overrides={"jobs": 2, "sign_identity": "cli-id"},
            )
            self.assertEqual(cfg_cli.build.jobs, 2)
            self.assertEqual(cfg_cli.build.sign_identity, "cli-id")

    def test_native_debug_marker_detection_and_env_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            marker = root / ".build" / ".buildSystem_debug"
            marker.parent.mkdir(parents=True)
            marker.write_text("native\n", encoding="utf-8")
            self.assertTrue(detect_native_debug_marker(root))

            cfg_auto = load_config(root, env={})
            self.assertTrue(cfg_auto.build.native_debug)

            cfg_forced_off = load_config(root, env={"LUTTY_NATIVE_DEBUG": "0"})
            self.assertFalse(cfg_forced_off.build.native_debug)
            self.assertEqual(cfg_forced_off.build.backend, "swiftbuild")

    def test_latest_changelog_dev_version(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "CHANGELOG.md").write_text("## v2.0.0-rc3 — 2026-12-08\n- Item\n", encoding="utf-8")
            self.assertEqual(latest_changelog_dev_version(root), "2.0.0-rc3.dev")

            (root / "CHANGELOG.md").write_text("## v1.3.0 — 2026-12-07\n- Item\n", encoding="utf-8")
            self.assertEqual(latest_changelog_dev_version(root), "1.3.0-dev")
            self.assertEqual(latest_changelog_release_version(root), "1.3.0")

            (root / "CHANGELOG.md").write_text("# Changelog\n", encoding="utf-8")
            self.assertIsNone(latest_changelog_release_version(root))
            self.assertEqual(latest_changelog_dev_version(root), "0.1.0-dev")

    def test_complete_changelog_preflight_uses_latest_release_for_dev_version(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            changelog = root / "CHANGELOG.md"
            changelog.write_text("## v2.0.0 — 2026-12-09\n- Item\n", encoding="utf-8")
            cfg = load_config(root, env={})
            prof = resolve_profile("complete", cfg)

            result = package_app(root, cfg, prof, dry_run=True)
            self.assertEqual(result.version, "2.0.0-dev")

            with self.assertRaisesRegex(RuntimeError, "2.1.0"):
                package_app(root, cfg, prof, version="2.1.0", dry_run=True)

            changelog.write_text("## v2.0.0 — 2026-12-09\n\n## v1.0.0\n- Item\n", encoding="utf-8")
            with self.assertRaisesRegex(RuntimeError, "no populated section"):
                package_app(root, cfg, prof, dry_run=True)


class TestBuildProfiles(unittest.TestCase):
    def setUp(self) -> None:
        self.repo_root = find_repo_root()
        self.cfg = load_config(self.repo_root, env={})

    def test_fast_default_omits_lutty_cli(self) -> None:
        prof = resolve_profile(None, self.cfg)
        self.assertEqual(prof.name, "fast")
        self.assertEqual(prof.products, ("Lutty",))
        self.assertFalse(prof.include_cli)
        self.assertNotIn("lutty-cli", prof.products)
        self.assertTrue(prof.package_app)
        self.assertTrue(prof.bundle_models)
        self.assertFalse(prof.copy_cli_models_bundle)
        self.assertFalse(prof.verify_codesign)
        self.assertTrue(prof.use_cache_stamps)
        self.assertFalse(prof.check_changelog)

    def test_fast_overrides(self) -> None:
        prof = resolve_profile("fast", self.cfg, overrides={"bundle_models": False, "configuration": "debug"})
        self.assertFalse(prof.bundle_models)
        self.assertEqual(prof.configuration, "debug")
        self.assertFalse(prof.strip_symbols)
        self.assertEqual(prof.debug_info, "dwarf")

        prof_cli = resolve_profile("fast", self.cfg, overrides={"with_cli": True})
        self.assertTrue(prof_cli.include_cli)
        self.assertEqual(prof_cli.products, ("Lutty", "lutty-cli"))
        self.assertTrue(prof_cli.copy_cli_models_bundle)

    def test_complete_and_shared_include_cli_and_verify(self) -> None:
        for name in ("complete", "shared"):
            prof = resolve_profile(name, self.cfg)
            self.assertEqual(prof.products, ("Lutty", "lutty-cli"))
            self.assertTrue(prof.include_cli)
            self.assertTrue(prof.copy_cli_models_bundle)
            self.assertTrue(prof.verify_codesign)
            self.assertTrue(prof.pin_release_toolchain)

    def test_release_and_github_omit_cli_by_default(self) -> None:
        for name in ("release", "github"):
            prof = resolve_profile(name, self.cfg)
            self.assertEqual(prof.products, ("Lutty",))
            self.assertFalse(prof.include_cli)
            self.assertTrue(prof.clean_stage)
            self.assertTrue(prof.check_changelog)
            self.assertTrue(prof.verify_codesign)

            prof_with_cli = resolve_profile(name, self.cfg, overrides={"with_cli": True})
            self.assertEqual(prof_with_cli.products, ("Lutty", "lutty-cli"))
            self.assertTrue(prof_with_cli.include_cli)


class TestPackageGraphAndChanged(unittest.TestCase):
    def setUp(self) -> None:
        self.repo_root = find_repo_root()
        self.graph = parse_package_manifest(self.repo_root)

    def test_dynamic_package_swift_parsing(self) -> None:
        # Must dynamically discover both products and all 22 source targets (CRNNoise + 21 Swift targets)
        self.assertEqual(set(self.graph.products.keys()), {"Lutty", "lutty-cli"})
        expected_modules = {
            "CRNNoise",
            "LuttyFoundation",
            "LuttyAudio",
            "LuttySettings",
            "LuttyMLRuntime",
            "LuttyCore",
            "LuttySemantic",
            "LuttyUnify",
            "LuttyComposite",
            "LuttyProject",
            "LuttyWorkflow",
            "LuttyGeneration",
            "LuttyTimeline",
            "LuttyRecord",
            "LuttyDesignSystem",
            "LuttyAppServices",
            "LuttyTimelineUI",
            "LuttyRecordCaptureUI",
            "LuttyWorkflowUI",
            "LuttyMLUI",
            "LuttyApp",
            "LuttyCLI",
        }
        self.assertTrue(expected_modules.issubset(set(self.graph.source_targets)))
        self.assertGreaterEqual(len(self.graph.source_targets), 22)
        self.assertIn("LuttyCoreTests", self.graph.test_targets)
        self.assertIn("LuttyFoundationTests", self.graph.test_targets)

    def test_target_alias_resolution(self) -> None:
        self.assertEqual(self.graph.resolve_target_or_product("core"), ("target", "LuttyCore"))
        self.assertEqual(self.graph.resolve_target_or_product("cli"), ("product", "lutty-cli"))
        self.assertEqual(self.graph.resolve_target_or_product("timelineui"), ("target", "LuttyTimelineUI"))
        self.assertEqual(self.graph.resolve_target_or_product("LuttyDesignSystem"), ("target", "LuttyDesignSystem"))
        self.assertEqual(self.graph.resolve_target_or_product("mlruntime"), ("target", "LuttyMLRuntime"))
        self.assertEqual(self.graph.resolve_target_or_product("core-tests"), ("target", "LuttyCoreTests"))
        with self.assertRaises(ValueError):
            self.graph.resolve_target_or_product("NonExistentModuleXYZ")

    def test_changed_ui_leaf_does_not_affect_cli_or_core_tests(self) -> None:
        affected = self.graph.affected_targets(["Sources/LuttyRecordCaptureUI/RecordHUD.swift"])
        self.assertEqual(affected.directly_changed_targets, ("LuttyRecordCaptureUI",))
        self.assertIn("LuttyRecordCaptureUI", affected.affected_targets)
        self.assertIn("LuttyApp", affected.affected_targets)
        self.assertNotIn("LuttyCLI", affected.affected_targets)
        self.assertEqual(affected.affected_products, ("Lutty",))
        self.assertEqual(affected.affected_test_targets, ())

    def test_changed_layer2_propagates_reverse_dag(self) -> None:
        affected = self.graph.affected_targets(["Sources/LuttyTimeline/TimelineEngine.swift"])
        self.assertIn("LuttyTimeline", affected.affected_targets)
        self.assertIn("LuttyTimelineUI", affected.affected_targets)
        self.assertIn("LuttyApp", affected.affected_targets)
        self.assertIn("LuttyCLI", affected.affected_targets)
        self.assertIn("LuttyTimelineTests", affected.affected_test_targets)
        self.assertIn("LuttyWorkflowTests", affected.affected_test_targets)
        # Plan 139 Stage 3: LuttyCoreTests dropped all Layer-2 dependencies.
        self.assertNotIn("LuttyCoreTests", affected.affected_test_targets)
        self.assertNotIn("LuttyFoundationTests", affected.affected_test_targets)

    def test_changed_package_manifest_affects_everything(self) -> None:
        affected = self.graph.affected_targets(["Package.swift"])
        self.assertTrue(affected.manifest_changed)
        self.assertEqual(set(affected.affected_products), {"Lutty", "lutty-cli"})
        self.assertIn("LuttyCoreTests", affected.affected_test_targets)

    def test_swift_command_maps_native_test_product(self) -> None:
        cfg = load_config(self.repo_root, env={"LUTTY_NATIVE_DEBUG": "1", "LUTTY_BUILD_JOBS": "4"})
        cmd = build_swift_command("build", ["--target", "LuttyCoreTests"], cfg, configuration="debug", backend="native")
        self.assertIn("--build-system", cmd)
        self.assertIn("LuttyPackageTests", cmd)
        self.assertNotIn("LuttyCoreTests", cmd)

    def test_swift_test_arg_validation(self) -> None:
        can_split, no_par = validate_swift_test_args([])
        self.assertTrue(can_split)
        self.assertTrue(no_par)

        can_split, no_par = validate_swift_test_args(["--filter", "GeometryTests"])
        self.assertFalse(can_split)
        self.assertTrue(no_par)

        can_split, no_par = validate_swift_test_args(["--parallel"])
        self.assertFalse(can_split)
        self.assertFalse(no_par)

        with self.assertRaises(TestUsageError):
            validate_swift_test_args(["--configuration", "release"])

        self.assertIn("ObjectTrackTests", FAST_SERIAL_PATTERNS)
        self.assertIn("SemanticSearchTests", FAST_SERIAL_PATTERNS)


if __name__ == "__main__":
    unittest.main()
