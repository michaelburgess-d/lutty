"""Pure-Python self-checks for the CLI test harness, @scenario registry, env isolation, and fixtures."""

from __future__ import annotations

import errno
from pathlib import Path
import sys
import tempfile
import threading
import time
import unittest
import wave

_SCRIPTS_DIR = str(Path(__file__).resolve().parents[1])
if _SCRIPTS_DIR not in sys.path:
    sys.path.insert(0, _SCRIPTS_DIR)

import cli_tests  # noqa: E402
from cli_tests.fixtures import (  # noqa: E402
    image_size,
    inspect_still_metadata,
    tiny_png,
    write_click_track_wav,
    write_jpeg_with_exif,
)
from cli_tests.harness import (  # noqa: E402
    CLI,
    SCENARIO_REGISTRY,
    VALID_TIERS,
    ScenarioSpec,
    _delete_case_folder,
    get_scenarios,
    run_scenarios,
)


class ScenarioRegistryMetaTests(unittest.TestCase):
    def test_registry_populated_and_valid_tiers(self):
        self.assertGreaterEqual(len(SCENARIO_REGISTRY), 100)
        seen = set()
        for name, spec in SCENARIO_REGISTRY.items():
            self.assertEqual(name, spec.name)
            self.assertNotIn(name, seen)
            seen.add(name)
            self.assertIn(spec.tier, VALID_TIERS)
            self.assertTrue(callable(spec.fn))
            if spec.needs_extra_samples:
                self.assertTrue(spec.needs_samples, f"{name}: needs_extra_samples implies needs_samples")

    def test_smoke_tier_has_zero_samples_and_zero_ffmpeg(self):
        smoke = get_scenarios(tier="smoke")
        self.assertGreaterEqual(len(smoke), 10)
        self.assertLessEqual(len(smoke), 16)
        for spec in smoke:
            self.assertFalse(spec.needs_samples, f"smoke scenario {spec.name} requires Samples/")
            self.assertFalse(spec.needs_extra_samples, f"smoke scenario {spec.name} requires Samples/Extra")
            self.assertFalse(spec.needs_ffmpeg, f"smoke scenario {spec.name} requires ffmpeg")
            self.assertFalse(spec.needs_ffprobe, f"smoke scenario {spec.name} requires ffprobe")

    def test_cli_parity_in_smoke_and_matched(self):
        matched = get_scenarios(tier="smoke", match=r"^cli_parity$")
        self.assertEqual([s.name for s in matched], ["cli_parity"])

    def test_full_tier_includes_smoke_and_excludes_visual_by_default(self):
        smoke_names = {s.name for s in get_scenarios(tier="smoke")}
        full_names = {s.name for s in get_scenarios(tier="full")}
        visual_names = {s.name for s in get_scenarios(tier="visual")}
        self.assertTrue(smoke_names.issubset(full_names))
        self.assertEqual(visual_names, {"visual"})
        self.assertTrue(full_names.isdisjoint(visual_names))
        full_with_ui = {s.name for s in get_scenarios(tier="full", with_ui=True)}
        self.assertIn("visual", full_with_ui)

    def test_visual_is_serial(self):
        [vis] = get_scenarios(tier="visual")
        self.assertTrue(vis.serial)

    def test_cli_env_isolation(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            cli = CLI(Path("/bin/true"), root / "workspace.json")
            env = cli.env()
            self.assertEqual(env["LUTTY_MODELS_DIR"], str(root / "models"))
            self.assertEqual(env["LUTTY_BUNDLED_MODELS_DIR"], "none")
            self.assertEqual(env["LUTTY_GENERATION_DIR"], str(root / "generation"))
            self.assertEqual(env["LUTTY_SETTINGS_DIR"], str(root / "settings"))
            self.assertEqual(env["LUTTY_PREFERENCES_DIR"], str(root / "preferences"))
            self.assertEqual(env["LUTTY_STATE_DIR"], str(root / "state"))
            self.assertEqual(env["XDG_CONFIG_HOME"], str(root / "xdg-config"))
            self.assertEqual(env["XDG_CACHE_HOME"], str(root / "xdg-cache"))
            overridden = cli.env({"LUTTY_BUNDLED_MODELS_DIR": "/custom/bundled"})
            self.assertEqual(overridden["LUTTY_BUNDLED_MODELS_DIR"], "/custom/bundled")

    def test_a_file_written_during_cleanup_does_not_stop_the_run(self):
        class BusyFolder:
            attempts = 0

            def cleanup(self):
                self.attempts += 1
                if self.attempts < 3:
                    raise OSError(errno.ENOTEMPTY, "Directory not empty")

        folder = BusyFolder()
        _delete_case_folder(folder)
        self.assertEqual(folder.attempts, 3)
        folder = BusyFolder()
        with self.assertRaises(OSError):
            _delete_case_folder(folder, patience=-1)

    def test_pure_python_image_size_and_exif_inspection(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            png = root / "sample.png"
            tiny_png(png, width=64, height=43)
            self.assertEqual(image_size(png), {"width": 64, "height": 43})

            jpg = root / "sample.jpg"
            write_jpeg_with_exif(
                jpg,
                width=120,
                height=80,
                make="LuttyCam",
                model="Lutty M1",
                date_original="2026:12:05 10:30:00",
                latitude=37.7749,
                longitude=-122.4194,
            )
            self.assertEqual(image_size(jpg), {"width": 120, "height": 80})
            meta = inspect_still_metadata([png, jpg])
            self.assertEqual(meta[str(png)]["width"], 64)
            self.assertEqual(meta[str(png)]["height"], 43)
            self.assertEqual(meta[str(jpg)]["width"], 120)
            self.assertEqual(meta[str(jpg)]["height"], 80)
            self.assertEqual(meta[str(jpg)]["model"], "Lutty M1")
            self.assertEqual(meta[str(jpg)]["dateTimeOriginal"], "2026:12:05 10:30:00")
            self.assertTrue(meta[str(jpg)]["hasGPS"])

    def test_click_track_wav_generation(self):
        with tempfile.TemporaryDirectory() as tmp:
            wav_path = Path(tmp) / "click.wav"
            write_click_track_wav(wav_path, bpm=120, seconds=1.0, rate=44_100)
            with wave.open(str(wav_path), "rb") as stream:
                self.assertEqual(stream.getnchannels(), 1)
                self.assertEqual(stream.getsampwidth(), 2)
                self.assertEqual(stream.getframerate(), 44_100)
                self.assertEqual(stream.getnframes(), 44_100)

    def test_run_scenarios_respects_serial_partitioning(self):
        lock = threading.Lock()
        active_serial = 0
        max_serial = 0
        events: list[str] = []

        def parallel_fn(cli, root):
            time.sleep(0.02)
            with lock:
                events.append("p")

        def serial_fn(cli, root):
            nonlocal active_serial, max_serial
            with lock:
                active_serial += 1
                max_serial = max(max_serial, active_serial)
                events.append("s_start")
            time.sleep(0.02)
            with lock:
                active_serial -= 1
                events.append("s_end")

        specs = [
            ScenarioSpec(name="p1", fn=parallel_fn, tier="smoke", serial=False),
            ScenarioSpec(name="p2", fn=parallel_fn, tier="smoke", serial=False),
            ScenarioSpec(name="s1", fn=serial_fn, tier="smoke", serial=True),
            ScenarioSpec(name="s2", fn=serial_fn, tier="smoke", serial=True),
        ]
        passed, pending, failures = run_scenarios(specs, Path("/bin/true"), jobs=2)
        self.assertEqual((passed, pending, failures), (4, 0, 0))
        self.assertEqual(max_serial, 1)
        # Parallel cases finish before serial cases begin.
        self.assertEqual(events[:2], ["p", "p"])
        self.assertEqual(events[2:], ["s_start", "s_end", "s_start", "s_end"])


if __name__ == "__main__":
    unittest.main()
