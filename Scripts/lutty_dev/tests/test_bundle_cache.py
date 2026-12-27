"""Unit tests for incremental artwork/samples/models stamp caching and Info.plist generation."""

from __future__ import annotations

import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_SCRIPTS_DIR = str(Path(__file__).resolve().parent.parent.parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from lutty_dev.artwork import compute_artwork_digest, sync_artwork
from lutty_dev.bundle import render_info_plist
from lutty_dev.sample_pack import ARCHIVE, BUNDLE, build_sample_pack
from lutty_dev.models import compute_models_stamp, sync_bundled_models


class TestInfoPlist(unittest.TestCase):
    def test_render_info_plist_parses_and_preserves_uttypes(self) -> None:
        xml = render_info_plist("2.0.0-rc4", "420")
        plist = plistlib.loads(xml.encode("utf-8"))
        self.assertEqual(plist["CFBundleExecutable"], "Lutty")
        self.assertEqual(plist["CFBundleIdentifier"], "com.michaelburgess-d.lutty")
        self.assertEqual(plist["CFBundleName"], "Lutty")
        self.assertEqual(plist["CFBundleIconFile"], "Lutty-Wordmark.icns")
        self.assertEqual(plist["CFBundlePackageType"], "APPL")
        self.assertEqual(plist["CFBundleShortVersionString"], "2.0.0-rc4")
        self.assertEqual(plist["CFBundleVersion"], "420")
        self.assertEqual(plist["LSMinimumSystemVersion"], "14.0")
        self.assertTrue(plist["NSHighResolutionCapable"])
        self.assertIn("NSPhotoLibraryAddUsageDescription", plist)
        self.assertIn("NSPhotoLibraryUsageDescription", plist)
        self.assertIn("NSCameraUsageDescription", plist)
        self.assertIn("NSMicrophoneUsageDescription", plist)
        self.assertIn("NSLocalNetworkUsageDescription", plist)
        self.assertIn("NSRemovableVolumesUsageDescription", plist)

        doc_types = plist["CFBundleDocumentTypes"]
        self.assertEqual(len(doc_types), 1)
        self.assertEqual(doc_types[0]["LSItemContentTypes"], ["com.michaelburgess-d.lutty.project"])
        self.assertTrue(doc_types[0]["LSTypeIsPackage"])

        ut_decls = plist["UTExportedTypeDeclarations"]
        self.assertEqual(len(ut_decls), 1)
        self.assertEqual(ut_decls[0]["UTTypeIdentifier"], "com.michaelburgess-d.lutty.project")
        self.assertEqual(ut_decls[0]["UTTypeTagSpecification"]["public.filename-extension"], ["luttyproj"])


class TestArtworkCache(unittest.TestCase):
    def _make_repo(self, root: Path) -> None:
        res = root / "Sources" / "LuttyApp" / "Resources"
        res.mkdir(parents=True)
        for name in ("LuttyIcon.svg", "ViewerBackdrop.svg", "LuttyWordmark.svg", "TabLooks.svg"):
            (res / name).write_text(f"<svg id='{name}'/>", encoding="utf-8")

    def _fake_renderer(self, calls: list[int]):
        def _render(repo_root: Path, dest_dir: Path) -> None:
            calls.append(1)
            dest_dir.mkdir(parents=True, exist_ok=True)
            for fname in (
                "Lutty-Wordmark.icns",
                "ViewerBackdrop.png",
                "LuttyIcon.svg",
                "ViewerBackdrop.svg",
                "LuttyWordmark.png",
                "LuttyWordmark.svg",
                "TabLooks.png",
                "TabLooks.svg",
            ):
                (dest_dir / fname).write_bytes(b"rendered-" + fname.encode("utf-8"))

        return _render

    def test_artwork_cache_hit_bundle_hit_and_invalidation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            self._make_repo(root)
            resources = Path(tmp) / "Lutty.app" / "Contents" / "Resources"
            calls: list[int] = []
            renderer = self._fake_renderer(calls)

            # 1. Cold build: renders once and copies into bundle
            r1 = sync_artwork(root, resources, renderer=renderer)
            self.assertFalse(r1.cache_hit)
            self.assertFalse(r1.bundle_hit)
            self.assertEqual(len(calls), 1)
            self.assertGreater(r1.files_copied, 0)
            self.assertTrue((resources / ".artwork-stamp").is_file())

            # 2. Warm rebuild: bundle stamp hit -> 0 renders, 0 copies
            r2 = sync_artwork(root, resources, renderer=renderer)
            self.assertTrue(r2.cache_hit)
            self.assertTrue(r2.bundle_hit)
            self.assertEqual(r2.files_copied, 0)
            self.assertEqual(len(calls), 1)

            # 3. Clean bundle dir with warm .build/artwork-cache -> cache hit, 0 renders, copies files
            fresh_resources = Path(tmp) / "LuttyClean.app" / "Contents" / "Resources"
            r3 = sync_artwork(root, fresh_resources, renderer=renderer)
            self.assertTrue(r3.cache_hit)
            self.assertFalse(r3.bundle_hit)
            self.assertEqual(len(calls), 1)
            self.assertGreater(r3.files_copied, 0)

            # 4. Modify SVG -> digest changes -> cache miss, re-renders!
            old_digest = compute_artwork_digest(root)
            (root / "Sources" / "LuttyApp" / "Resources" / "TabLooks.svg").write_text(
                "<svg id='TabLooks-v2'/>", encoding="utf-8"
            )
            new_digest = compute_artwork_digest(root)
            self.assertNotEqual(old_digest, new_digest)

            r4 = sync_artwork(root, resources, renderer=renderer)
            self.assertFalse(r4.cache_hit)
            self.assertFalse(r4.bundle_hit)
            self.assertEqual(len(calls), 2)
            self.assertEqual((resources / ".artwork-stamp").read_text(encoding="utf-8").strip(), new_digest)


class TestSamplePack(unittest.TestCase):
    def test_repeatable_archive_and_pointer_rejection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            samples = root / "Samples"
            samples.mkdir()
            src = samples / "example.mp4"
            src.write_bytes(b"MP4DATA")
            (samples / "private.mp4").write_bytes(b"PRIVATE")
            output = root / "dist"
            def build():
                return build_sample_pack(root, output, (src.name,))

            digest = build()
            copy = output / BUNDLE / "Samples" / src.name
            self.assertFalse((copy.parent / "private.mp4").exists())
            os.utime(src, (0, 0))
            copy.write_bytes(b"damage!")
            self.assertEqual(build(), digest)
            self.assertEqual(copy.read_bytes(), b"MP4DATA")
            src.write_bytes(b"version https://git-lfs.github.com/spec/v1\n")
            with self.assertRaisesRegex(ValueError, "Git LFS"):
                build()
            self.assertEqual(copy.read_bytes(), b"MP4DATA")
            src.write_bytes(b"changed")
            self.assertNotEqual(build(), digest)

    @unittest.skipUnless(sys.platform == "darwin", "macOS installer")
    def test_install_reuse_offline_and_repair(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "Samples").mkdir()
            (root / "Samples" / "test.mp4").write_bytes(b"video")
            digest = build_sample_pack(root, root, ("test.mp4",))
            resources = root / "app" / "Contents" / "Resources"
            resources.mkdir(parents=True)
            (resources / "Samples.sha256").write_text(digest + "\n")
            (resources / "Samples.files.sha256").write_bytes((root / BUNDLE / "SHA256SUMS.txt").read_bytes())
            installer = (Path(_SCRIPTS_DIR) / "install.sh").read_text().split("# Bash parses this whole block")[0]
            script = installer + r'''
bundle="$PWD/app"
assets="$PWD"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
umask 077
download() { cp "$3" "$2"; }
install_samples "$PWD/Application Support"
'''
            def install():
                return subprocess.run(["/bin/bash", "-c", script], cwd=root, capture_output=True, text=True)

            first = install()
            self.assertEqual(first.returncode, 0, first.stderr)
            media = root / "Application Support" / digest / "Samples" / "test.mp4"
            self.assertEqual(media.read_bytes(), b"video")
            self.assertEqual(media.stat().st_mode & 0o444, 0o444)
            original = (root / ARCHIVE).read_bytes()
            (root / ARCHIVE).unlink()
            self.assertEqual(install().returncode, 0)
            sums = media.parent.parent / "SHA256SUMS.txt"
            sums.write_text("bad\n")
            self.assertNotEqual(install().returncode, 0)
            media.unlink()
            (root / ARCHIVE).write_bytes(b"corrupt")
            self.assertNotEqual(install().returncode, 0)
            (root / ARCHIVE).write_bytes(original)
            repaired = install()
            self.assertEqual(repaired.returncode, 0, repaired.stderr)
            self.assertEqual(media.read_bytes(), b"video")


class TestModelsStamp(unittest.TestCase):
    SAMPLE_MANIFEST = '''
    enum ModelManifest {
        static let bundledModelByteLimit: Int64 = 100_000_000
        static let models: [ModelDescriptor] = [
            .init(
                id: "demo-model",
                displayName: "Demo Model",
                delivery: .download(.init(
                    version: "1.0.0",
                    license: .init(spdx: "Apache-2.0", upstreamURL: "https://github.com/org/repo", noticeFile: "NOTICE.txt"),
                    components: [
                        .init(
                            name: "DemoComp",
                            packageName: "DemoComp.mlpackage",
                            files: [
                                .init(
                                    relativePath: "Manifest.json",
                                    url: "https://huggingface.co/org/repo/resolve/main/DemoComp.mlpackage/Manifest.json",
                                    byteCount: 128,
                                    sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
                                )
                            ]
                        )
                    ]
                ))
            )
        ]
    }
    '''

    def test_models_stamp_hit_and_invalidation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            ml_dir = root / "Sources" / "LuttyMLRuntime"
            ml_dir.mkdir(parents=True)
            (ml_dir / "ModelManifest.swift").write_text(self.SAMPLE_MANIFEST, encoding="utf-8")
            (ml_dir / "ModelNotices.swift").write_text("let apache2LicenseText = \"\"\"\nApache\n\"\"\"\n", encoding="utf-8")

            app_models = Path(tmp) / "Lutty.app" / "Contents" / "Resources" / "Models"
            stage_calls: list[int] = []

            def fake_stager(repo_root: Path, staged_root: Path, cache_root=None):
                stage_calls.append(1)
                (staged_root / "demo-model" / "1.0.0").mkdir(parents=True)
                (staged_root / "demo-model" / "active.json").write_text('{"version":"1.0.0"}\n', encoding="utf-8")
                return []

            def fake_run(cmd, check=False, **kwargs):
                # Mock `/usr/bin/ditto src dst` with Python shutil.copytree
                if cmd and cmd[0] == "/usr/bin/ditto":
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

            with mock.patch("lutty_dev.models.subprocess.run", side_effect=fake_run):
                # 1. Cold sync stages models
                m1 = sync_bundled_models(
                    root,
                    app_models,
                    stager=fake_stager,
                    product_version="15.2.0",
                    build_version="24C101",
                )
                self.assertFalse(m1.cache_hit)
                self.assertEqual(len(stage_calls), 1)
                self.assertEqual(m1.model_ids, ("demo-model",))

                # 2. Warm sync hits `.models-stamp` -> stager NOT called!
                m2 = sync_bundled_models(
                    root,
                    app_models,
                    stager=fake_stager,
                    product_version="15.2.0",
                    build_version="24C101",
                )
                self.assertTrue(m2.cache_hit)
                self.assertEqual(len(stage_calls), 1)

                # 3. Updating ModelManifest.swift invalidates stamp -> stager runs again
                old_stamp = compute_models_stamp(root, product_version="15.2.0", build_version="24C101")
                (ml_dir / "ModelManifest.swift").write_text(
                    self.SAMPLE_MANIFEST.replace('"1.0.0"', '"1.0.1"'),
                    encoding="utf-8",
                )
                new_stamp = compute_models_stamp(root, product_version="15.2.0", build_version="24C101")
                self.assertNotEqual(old_stamp, new_stamp)

                m3 = sync_bundled_models(
                    root,
                    app_models,
                    stager=fake_stager,
                    product_version="15.2.0",
                    build_version="24C101",
                )
                self.assertFalse(m3.cache_hit)
                self.assertEqual(len(stage_calls), 2)


if __name__ == "__main__":
    unittest.main()
