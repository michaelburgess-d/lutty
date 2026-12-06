"""Shared test harness, sample paths, CLI wrapper, and scenario runner."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading

_IO_LOCK = threading.Lock()

ROOT = Path(__file__).resolve().parents[2]
SAMPLES = ROOT / "Samples"
PHOTO = SAMPLES / "Media/Sony-a7IV.ARW"
CHART = SAMPLES / "Media/SLog3-Cine-MovingChart.mp4"
WARM = SAMPLES / "Looks/Warm.cube"
COOL = SAMPLES / "Looks/Cool.cube"

NO_SAMPLES_SCENARIOS = {
    "contract", "cull", "media_versions", "settings", "cli_parity",
    "instagram_workflow", "instagram_carousel", "instagram_grid_cover_notes",
    "updates_cli", "export_quick", "export_sets", "photo_export_presets",
    "auto_moments", "media_missing", "analyse_on_open",
    "record_layout_studio_cli", "record_tray_integration", "stream_cli",
    "speed_ramps_conform", "depth_effects", "composite_regions_cli",
    "retouch_brushes", "automation_workflow_graph", "nle_timeline",
}

NO_FFMPEG_TOOLS_SCENARIOS = {
    "contract", "cull", "settings", "cli_parity", "updates_cli",
    "media_missing", "analyse_on_open", "record_layout_studio_cli",
    "stream_cli", "depth_effects", "retouch_brushes",
    "automation_workflow_graph",
}

NEEDS_FFMPEG_SCENARIOS = {
    "media_versions", "instagram_workflow", "instagram_carousel",
    "instagram_grid_cover_notes", "export_sets", "photo_export_presets",
    "auto_moments", "speed_ramps_conform", "composite_regions_cli",
    "record_tray_integration", "nle_timeline",
}


class Pending(Exception):
    pass


class CLI:
    def __init__(self, binary, workspace):
        self.binary = binary
        self.workspace = workspace

    def call(self, *args, expected=None, without_workspace=False, stdin=None, env_overrides=None):
        prefix = [self.binary, "--json"]
        if not without_workspace:
            prefix += ["--workspace", self.workspace]
        environment = dict(
            os.environ,
            LUTTY_CACHE_DIR=str(self.workspace.parent / "previews"),
            LUTTY_ANALYSIS_CACHE_DIR=str(self.workspace.parent / "analysis"),
            LUTTY_AUTO_BIAS_DIR=str(self.workspace.parent / "auto-bias"),
            LUTTY_SETTINGS_DIR=str(self.workspace.parent / "settings"),
            LUTTY_EXPORT_SETS_DIR=str(self.workspace.parent / "export-sets"),
            LUTTY_EXPORT_PRESETS_PATH=str(self.workspace.parent / "ExportPresets.json"),
        )
        if env_overrides:
            environment.update(env_overrides)
        process = subprocess.run(
            [*prefix, *map(str, args)],
            input=stdin,
            capture_output=True,
            text=True,
            timeout=90,
            env=environment,
        )
        try:
            envelope = json.loads(process.stdout)
        except ValueError as error:
            raise AssertionError(f"{args}: invalid JSON: {process.stdout} {process.stderr}") from error
        assert envelope["version"] == 1, envelope
        if expected:
            code, status = expected
            assert process.returncode == status and not envelope["ok"], (args, process.returncode, envelope)
            assert envelope["error"]["code"] == code, envelope
            return envelope["error"]["message"]
        if process.returncode == 3 and envelope.get("error", {}).get("code") == "E_NOT_IMPLEMENTED":
            raise Pending(envelope["error"]["message"])
        assert process.returncode == 0 and envelope["ok"], (args, envelope, process.stderr)
        return envelope["result"]


def build_cli():
    binary = subprocess.check_output(
        [ROOT / "Scripts/build.sh", "cli", "--print-bin-path"],
        cwd=ROOT,
        text=True,
    )
    return Path(binary.rstrip("\n"))


def probe(path):
    result = subprocess.check_output(
        ["ffprobe", "-v", "error", "-select_streams", "v:0",
         "-show_streams", "-of", "json", str(path)],
        timeout=20,
    )
    return json.loads(result)["streams"][0]


def ffprobe_movie(path):
    result = subprocess.check_output(
        ["ffprobe", "-v", "error", "-show_streams", "-show_format",
         "-of", "json", str(path)],
        timeout=20,
    )
    return json.loads(result)


def digest(path):
    return hashlib.sha256(path.read_bytes()).digest()


def setup(cli):
    cli.call("workspace", "init")
    cli.call("media", "open", SAMPLES / "Media")
    cli.call("look", "import", SAMPLES / "Looks")
    cli.call("media", "select", CHART)


def visual(cli, root, app):
    outputs = {}
    bundled = app / "Contents/Resources/Samples"
    files = {
        "media": bundled / "Extra/Pacific-Arena-Cove-Stereo.mp4",
        "looks": bundled / "Extra/Sony-RX100V-Flower.ARW",
        "picture": bundled / "Extra/Lavender-SLog3-Cine-Derived.mp4",
        "audio": bundled / "Extra/Pacific-Arena-Cove-Stereo.mp4",
        "text": bundled / "Extra/Lavender-Rec709.mp4",
        "export": bundled / "Extra/Lavender-Rec709.mp4",
        "batch": bundled / "Extra/Lavender-Rec709.mp4",
        "generation": None,
        "automation": None,
        "settings": bundled / "Extra/Lavender-Rec709.mp4",
        "help": None,
        "updates": None,
    }
    for page, source in files.items():
        png = root / f"{page}.png"
        arguments = ["--app", app, "--page", page, "--backend", "content"]
        if source:
            arguments += ["--file", source, "--look", bundled / "Looks/Warm.cube"]
        if source and page not in ("looks", "settings"):
            arguments += ["--time", "1.5"]
        result = cli.call("ui", "screenshot", png, *arguments, without_workspace=True)
        assert result["page"] == page and png.is_file()
        size = probe(png)
        assert size["width"] >= 820 and size["height"] >= 570, (page, size)
        outputs[page] = digest(png)
    assert len(set(outputs.values())) == len(files)
    photo = root / "media-photo-style-carousel.png"
    result = cli.call("ui", "screenshot", photo, "--app", app, "--page", "media", "--file", files["looks"],
                      "--backend", "content", without_workspace=True)
    assert result["page"] == "media" and digest(photo) != outputs["media"]
    cool = root / "looks-cool.png"
    cli.call("ui", "screenshot", cool, "--app", app, "--page", "looks", "--file", files["looks"],
             "--look", bundled / "Looks/Cool.cube", "--backend", "content", without_workspace=True)
    assert digest(cool) != outputs["looks"]
    preview = root / "full-screen-preview.png"
    result = cli.call("ui", "screenshot", preview, "--app", app, "--file", files["media"],
                      "--preview-fullscreen", "--backend", "content", without_workspace=True)
    assert result["previewMode"] == "fullscreen" and digest(preview) != outputs["media"]
    cleanup = root / "cleanup.png"
    result = cli.call("ui", "screenshot", cleanup, "--app", app, "--file", files["media"], "--time", 1.5,
                      "--cleanup", "--backend", "content", without_workspace=True)
    assert result["page"] == "generation" and result["cleanup"] and digest(cleanup) != outputs["generation"]
    gen_media = root / "generation-media.png"
    result = cli.call("ui", "screenshot", gen_media, "--app", app, "--page", "generation", "--file", files["media"],
                      "--time", "1.5", "--look", bundled / "Looks/Warm.cube", "--backend", "content",
                      without_workspace=True)
    assert result["page"] == "generation" and digest(gen_media) != outputs["generation"]
    auto_media = root / "automation-media.png"
    result = cli.call("ui", "screenshot", auto_media, "--app", app, "--page", "automation", "--file", files["media"],
                      "--time", "1.5", "--look", bundled / "Looks/Warm.cube", "--backend", "content",
                      without_workspace=True)
    assert result["page"] == "automation" and digest(auto_media) != outputs["automation"]
    cleanup_photo = root / "cleanup-photo.png"
    result = cli.call("ui", "screenshot", cleanup_photo, "--app", app, "--file", files["looks"], "--cleanup",
                      "--backend", "content", without_workspace=True)
    assert result["page"] == "generation" and result["cleanup"]
    assert digest(cleanup_photo) != outputs["generation"] and digest(cleanup_photo) != digest(cleanup)
    tutorial = root / "tutorial.png"
    result = cli.call("ui", "screenshot", tutorial, "--app", app, "--tutorial", "video",
                      "--backend", "content", without_workspace=True)
    assert result["page"] == "help" and result["tutorial"] == "video" and digest(tutorial) != outputs["help"]


def _execute_case(name, case, cli_binary, output_dir):
    with tempfile.TemporaryDirectory(prefix="lutty-cli-test-") as work:
        root = Path(work)
        cli = CLI(cli_binary, root / "workspace.json")
        try:
            notes = case(cli, root)
            extra = notes if isinstance(notes, str) and notes else None
            if name == "visual" and output_dir is not None:
                output_dir.mkdir(parents=True, exist_ok=True)
                for image in root.glob("*.png"):
                    shutil.copy(image, output_dir / image.name)
            return name, "PASS", None, extra
        except Pending as error:
            return name, "PENDING", str(error), None
        except (AssertionError, KeyError, IndexError, OSError, subprocess.SubprocessError) as error:
            return name, "FAIL", str(error), None


def _report_outcome(name, status, detail, extra=None):
    with _IO_LOCK:
        if extra:
            print(extra, flush=True)
        if status == "PASS":
            print(f"PASS {name}", flush=True)
        elif status == "PENDING":
            print(f"PENDING {name} ({detail})", flush=True)
        else:
            print(f"FAIL {name} ({detail})", file=sys.stderr, flush=True)


def run_scenarios(cases, cli_binary, *, jobs=1, output_dir=None):
    resolved_cli = Path(cli_binary).resolve()
    failures = pending = 0
    worker_count = max(1, int(jobs))
    if worker_count == 1 or len(cases) <= 1:
        for name, case in cases:
            _, status, detail, extra = _execute_case(name, case, resolved_cli, output_dir)
            if status == "PENDING":
                pending += 1
            elif status == "FAIL":
                failures += 1
            _report_outcome(name, status, detail, extra)
    else:
        pool = ThreadPoolExecutor(max_workers=worker_count)
        try:
            futures = [
                pool.submit(_execute_case, name, case, resolved_cli, output_dir)
                for name, case in cases
            ]
            for future in futures:
                name, status, detail, extra = future.result()
                if status == "PENDING":
                    pending += 1
                elif status == "FAIL":
                    failures += 1
                _report_outcome(name, status, detail, extra)
        except BaseException:
            pool.shutdown(wait=False, cancel_futures=True)
            raise
        else:
            pool.shutdown(wait=True)
    passed = len(cases) - pending - failures
    print(f"{passed} passed, {pending} pending, {failures} failed")
    return passed, pending, failures
