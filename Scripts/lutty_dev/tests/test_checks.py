"""Unit tests for `Scripts/lutty_dev/checks/` (Plan 137 Stage 3)."""

from __future__ import annotations

import contextlib
import io
import json
import pathlib
import plistlib
import sys
import tempfile
import unittest

_SCRIPTS_DIR = pathlib.Path(__file__).resolve().parents[2]
if str(_SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(_SCRIPTS_DIR))

_REPO_ROOT = _SCRIPTS_DIR.parent

from lutty_dev.checks import (  # noqa: E402
    CHECK_NAMES,
    accessibility,
    changelog,
    check_changelog,
    code_hygiene,
    glossary,
    icon_only,
    raw_errors,
    resolve_check_names,
    run_checks,
    section_inventory,
    swift_lexer,
    symbol_names,
    theme_literals,
)


class SwiftLexerTests(unittest.TestCase):
    def test_mask_preserves_length_and_newlines(self) -> None:
        sample = (
            'let a = "hello \\(foo("bar")) world" // comment with "quote"\n'
            "/* outer /* nested */ comment\n"
            "   still comment */\n"
            'let multi = """\n'
            'line one \\"quoted\\"\n'
            'line two\n'
            '"""\n'
            "let ok = 42\n"
        )
        masked = swift_lexer.mask(sample)
        self.assertEqual(len(masked), len(sample))
        self.assertEqual(masked.count("\n"), sample.count("\n"))
        self.assertNotIn("comment", masked)
        self.assertNotIn("hello", masked)
        self.assertNotIn("line one", masked)
        self.assertIn("let ok = 42", masked)

    def test_match_brackets_and_unbalanced(self) -> None:
        m = swift_lexer.mask('call(a: [1, (2 + 3)], b: { return "})" })')
        open_p = m.index("(")
        close_p = swift_lexer.match(m, open_p)
        self.assertEqual(close_p, len(m) - 1)
        self.assertEqual(swift_lexer.match("((unclosed", 0), -1)
        self.assertEqual(swift_lexer.match("abc", 0), -1)

    def test_split_top_level_args(self) -> None:
        raw = 'title: "Hi, there", action: { foo(1, 2) }, flag: true'
        masked = swift_lexer.mask(raw)
        args = swift_lexer.split_top_level_args(masked, raw)
        self.assertEqual([a[0] for a in args], ["title", "action", "flag"])
        self.assertEqual(args[0][1], '"Hi, there"')
        self.assertEqual(args[1][1], "{ foo(1, 2) }")
        self.assertEqual(args[2][1], "true")

    def test_literals_extraction_edge_cases(self) -> None:
        sample = (
            '// "ignored in line comment"\n'
            '/* /* "ignored in nested block" */ */\n'
            'let a = "Hello\\nWorld"\n'
            'let b = "Val \\(x + (1 + 2)) end"\n'
            'let raw = #"raw\\n"inner"end"#\n'
            'let multi = """\n'
            "Line1\n"
            "Line2\n"
            '"""\n'
        )
        lits = swift_lexer.literals(sample)
        self.assertEqual(len(lits), 4)
        self.assertEqual(lits[0][0], 3)
        self.assertEqual(lits[0][1], "Hello World")
        self.assertEqual(lits[1][0], 4)
        self.assertEqual(lits[1][1], f"Val {swift_lexer.INTERPOLATION} end")
        self.assertEqual(lits[2][0], 5)
        self.assertEqual(lits[2][1], 'raw\\n"inner"end')
        self.assertEqual(lits[3][0], 6)
        self.assertIn("Line1\nLine2", lits[3][1])

    def test_line_number_parity(self) -> None:
        sample = "alpha\nbeta\n\ngamma"
        starts = swift_lexer.compute_line_starts(sample)
        for idx in range(len(sample) + 1):
            self.assertEqual(
                swift_lexer.line_number(starts, idx),
                swift_lexer.line_number(sample, idx),
            )

    def test_dynamic_package_swift_target_discovery(self) -> None:
        all_dirs = swift_lexer.discover_source_dirs(_REPO_ROOT)
        ui_dirs = swift_lexer.discover_ui_dirs(_REPO_ROOT)
        # All 21 Swift source modules (excluding CRNNoise C target and Tests/* support libs).
        self.assertEqual(len(all_dirs), 22)
        self.assertIn("Sources/LuttyCLI", all_dirs)
        self.assertIn("Sources/LuttyMLRuntime", all_dirs)
        self.assertIn("Sources/LuttyWorkflow", all_dirs)
        self.assertNotIn("Sources/CRNNoise", all_dirs)
        self.assertEqual(len(ui_dirs), 7)
        self.assertEqual(ui_dirs[0], "Sources/LuttyApp")
        self.assertIn("Sources/LuttyDesignSystem", ui_dirs)
        self.assertIn("Sources/LuttyAppServices", ui_dirs)
        self.assertNotIn("Sources/LuttyCore", ui_dirs)

        # Synthetic Package.swift with a brand-new UI target is picked up automatically.
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "Package.swift").write_text(
                """
                let package = Package(
                    name: "Demo",
                    targets: [
                        .target(name: "CoreLib"),
                        .target(name: "LuttyDesignSystem", dependencies: ["CoreLib"]),
                        .target(name: "BrandNewFeatureUI", dependencies: ["LuttyDesignSystem"]),
                        .executableTarget(name: "LuttyApp", dependencies: ["BrandNewFeatureUI"]),
                        .target(name: "TestSupport", path: "Tests/TestSupport"),
                    ]
                )
                """,
                encoding="utf-8",
            )
            discovered_all = swift_lexer.discover_source_dirs(root)
            discovered_ui = swift_lexer.discover_ui_dirs(root)
            self.assertEqual(
                discovered_all,
                ("Sources/CoreLib", "Sources/LuttyDesignSystem", "Sources/BrandNewFeatureUI", "Sources/LuttyApp"),
            )
            self.assertEqual(
                discovered_ui,
                ("Sources/LuttyApp", "Sources/LuttyDesignSystem", "Sources/BrandNewFeatureUI"),
            )

    def test_snapshot_lazy_caching_and_override(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            app_dir = root / "Sources" / "LuttyApp"
            app_dir.mkdir(parents=True)
            f = app_dir / "Demo.swift"
            f.write_text('let x = "Hello"\n', encoding="utf-8")

            cache = swift_lexer.SwiftSourceCache.from_repo(root)
            self.assertIsInstance(cache, dict)
            snap = cache[f]
            self.assertIsNone(snap._masked)
            self.assertIsNone(snap._literals)
            masked_1 = snap.masked
            self.assertIs(snap.masked, masked_1)
            lits_1 = snap.literals
            self.assertIs(snap.literals, lits_1)

            overridden = cache.with_override(f, 'let x = "Changed"\n')
            self.assertEqual(cache[f].text, 'let x = "Hello"\n')
            self.assertEqual(overridden[f].text, 'let x = "Changed"\n')


class CodeHygieneTests(unittest.TestCase):
    def test_self_test_passes(self) -> None:
        self.assertEqual(code_hygiene.self_test(quiet=True), 0)

    def test_repo_has_zero_hygiene_violations(self) -> None:
        res = code_hygiene.check(_REPO_ROOT)
        self.assertEqual(res.hard, [])


class ChangelogTests(unittest.TestCase):
    def test_repo_changelog_returns_bullets(self) -> None:
        ok, bullets, msg = check_changelog(_REPO_ROOT, version="2.0.0-rc3")
        self.assertTrue(ok, msg)
        self.assertGreaterEqual(len(bullets), 1)
        self.assertIn("OK:", msg)

        ok_v, bullets_v, _ = check_changelog(_REPO_ROOT, version="v2.0.0-rc3")
        self.assertTrue(ok_v)
        self.assertEqual(bullets_v, bullets)

    def test_synthetic_changelog_and_app_plist(self) -> None:
        md = (
            "# Changelog\n\n"
            "## Unreleased\n\n"
            "- Pending work\n\n"
            "## v1.2.3 (2026-12-08)\n\n"
            "- **Feature A** — First bullet. <!-- whats-new try:page:looks -->\n"
            "* **Feature B** — Second bullet.\n"
        )
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            (root / "CHANGELOG.md").write_text(md, encoding="utf-8")
            ok, bullets, _ = check_changelog(root, version="1.2.3")
            self.assertTrue(ok)
            self.assertEqual(
                bullets,
                ["**Feature A** — First bullet.", "**Feature B** — Second bullet."],
            )

            ok_unrel, bullets_unrel, _ = check_changelog(root, version="Unreleased")
            self.assertFalse(ok_unrel)
            self.assertEqual(bullets_unrel, [])

            app = root / "Lutty.app"
            (app / "Contents").mkdir(parents=True)
            with (app / "Contents" / "Info.plist").open("wb") as handle:
                plistlib.dump({"CFBundleShortVersionString": "1.2.3"}, handle)
            ok_app, bullets_app, _ = check_changelog(root, app_path=app)
            self.assertTrue(ok_app)
            self.assertEqual(bullets_app, bullets)

    def test_changelog_self_test(self) -> None:
        self.assertEqual(changelog.self_test(repo_root=_REPO_ROOT, quiet=True), 0)


class RunChecksTests(unittest.TestCase):
    def test_check_names_contract(self) -> None:
        self.assertEqual(
            CHECK_NAMES,
            (
                "accessibility",
                "icon_only",
                "theme_literals",
                "glossary",
                "section_inventory",
                "code_hygiene",
                "raw_errors",
                "symbol_names",
            ),
        )

    def test_resolve_aliases(self) -> None:
        self.assertEqual(
            resolve_check_names(["theme,ax", "sections", "hygiene"]),
            ["theme_literals", "accessibility", "section_inventory", "code_hygiene"],
        )
        with self.assertRaises(ValueError):
            resolve_check_names(["nonexistent_check"])

    def test_run_checks_synthetic_pass_and_fail(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = pathlib.Path(tmp)
            app = root / "Sources" / "LuttyApp"
            app.mkdir(parents=True)
            (app / "Clean.swift").write_text(
                'import SwiftUI\nstruct Clean: View {\n    var body: some View { Text("Colour") }\n}\n',
                encoding="utf-8",
            )
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = run_checks(
                    root,
                    only=["accessibility", "icon_only", "theme_literals", "glossary", "code_hygiene"],
                    strict=True,
                    json_output=True,
                )
            self.assertEqual(rc, 0)
            data = json.loads(buf.getvalue())
            self.assertTrue(data["ok"])
            self.assertEqual(set(data["checks"].keys()), {"accessibility", "icon_only", "theme_literals", "glossary", "code_hygiene"})

            # Inject a hard violation (@State + raw font size + US spelling)
            (app / "Bad.swift").write_text(
                'import SwiftUI\n'
                'struct Bad: View {\n'
                '    @State var x = 0\n'
                '    var body: some View { Text("Color").font(.system(size: 12)) }\n'
                '}\n',
                encoding="utf-8",
            )
            buf2 = io.StringIO()
            with contextlib.redirect_stdout(buf2):
                rc_bad = run_checks(
                    root,
                    only=["theme_literals", "code_hygiene", "glossary"],
                    strict=False,
                    json_output=True,
                )
            self.assertEqual(rc_bad, 1)
            data2 = json.loads(buf2.getvalue())
            self.assertFalse(data2["ok"])
            self.assertEqual(data2["checks"]["code_hygiene"]["hard_count"], 1)
            self.assertEqual(data2["checks"]["theme_literals"]["hard_count"], 1)
            self.assertEqual(data2["checks"]["glossary"]["warning_count"], 1)

    def test_run_checks_repo_json_and_self_tests(self) -> None:
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = run_checks(_REPO_ROOT, strict=False, self_test=True, json_output=True, summary=True)
        self.assertEqual(rc, 0, buf.getvalue())
        data = json.loads(buf.getvalue())
        self.assertTrue(data["ok"])
        self.assertEqual(data["checks"]["accessibility"]["hard_count"], 0)
        self.assertEqual(data["checks"]["icon_only"]["hard_count"], 0)
        self.assertEqual(data["checks"]["theme_literals"]["hard_count"], 0)
        self.assertEqual(data["checks"]["section_inventory"]["hard_count"], 0)
        self.assertEqual(data["checks"]["code_hygiene"]["hard_count"], 0)
        self.assertEqual(data["checks"]["raw_errors"]["hard_count"], 0)
        self.assertEqual(data["checks"]["symbol_names"]["hard_count"], 0)
        for st_name, st_info in data["self_test"].items():
            self.assertTrue(st_info["ok"], f"self_test failed for {st_name}: {st_info}")

    def test_individual_self_tests(self) -> None:
        self.assertEqual(accessibility.self_test(quiet=True), 0)
        self.assertEqual(icon_only.self_test(quiet=True), 0)
        self.assertEqual(theme_literals.self_test(quiet=True), 0)
        self.assertEqual(raw_errors.self_test(quiet=True), 0)
        self.assertEqual(symbol_names.self_test(quiet=True), 0)
        self.assertEqual(glossary.self_test(_REPO_ROOT, quiet=True), 0)
        self.assertEqual(section_inventory.self_test(_REPO_ROOT, quiet=True), 0)


if __name__ == "__main__":
    unittest.main()
