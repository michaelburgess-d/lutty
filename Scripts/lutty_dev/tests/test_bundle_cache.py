"""Unit tests for incremental artwork/samples/models stamp caching and Info.plist generation."""

from __future__ import annotations

import os
import plistlib
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

_SCRIPTS_DIR = str(Path(__file__).resolve().parent.parent.parent)
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

from lutty_dev.artwork import compute_artwork_digest, sync_artwork
from lutty_dev.bundle import render_info_plist, sync_samples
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


class TestSamplesStamp(unittest.TestCase):
    def test_samples_stamp_hit_and_invalidation(self) -> None:
        sample_list = ("Looks/Cool.cube", "Media/clip.mp4")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "repo"
            (root / "Samples" / "Looks").mkdir(parents=True)
            (root / "Samples" / "Media").mkdir(parents=True)
            (root / "Samples" / "Looks" / "Cool.cube").write_text("LUT1", encoding="utf-8")
            (root / "Samples" / "Media" / "clip.mp4").write_bytes(b"MP4DATA")
            dest = Path(tmp) / "Lutty.app" / "Contents" / "Resources" / "Samples"

            # Cold sync copies both files
            s1 = sync_samples(root, dest, sample_files=sample_list)
            self.assertFalse(s1.cache_hit)
            self.assertEqual(s1.files_copied, 2)

            # Warm sync hits stamp and copies 0 files
            s2 = sync_samples(root, dest, sample_files=sample_list)
            self.assertTrue(s2.cache_hit)
            self.assertEqual(s2.files_copied, 0)

            # Modifying one file invalidates stamp and copies only the 1 changed file
            clip = root / "Samples" / "Media" / "clip.mp4"
            clip.write_bytes(b"MP4DATA-UPDATED")
            st = clip.stat()
            os.utime(clip, ns=(st.st_atime_ns, st.st_mtime_ns + 1_000_000_000))
            s3 = sync_samples(root, dest, sample_files=sample_list)
            self.assertFalse(s3.cache_hit)
            self.assertEqual(s3.files_copied, 1)
            self.assertEqual((dest / "Media" / "clip.mp4").read_bytes(), b"MP4DATA-UPDATED")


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
