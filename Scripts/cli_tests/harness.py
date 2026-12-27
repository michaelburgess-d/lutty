"""Shared test harness, declarative @scenario registry, isolated CLI wrapper, and parallel runner."""

from __future__ import annotations

import atexit
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
import errno
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Callable, Iterable, Sequence

_IO_LOCK = threading.Lock()
_SETUP_CACHE_LOCK = threading.Lock()
_SETUP_TEMPLATE_CACHE: dict[tuple[str, str], Path] = {}
_SETUP_SESSION_DIRS: list[Path] = []

ROOT = Path(__file__).resolve().parents[2]
SAMPLES = ROOT / "Samples"
PHOTO = SAMPLES / "Media/Sony-a7IV.ARW"
CHART = SAMPLES / "Media/SLog3-Cine-MovingChart.mp4"
WARM = SAMPLES / "Looks/Warm.cube"
COOL = SAMPLES / "Looks/Cool.cube"

VALID_TIERS = ("smoke", "full", "visual")


def _cleanup_setup_dirs() -> None:
    for directory in list(_SETUP_SESSION_DIRS):
        shutil.rmtree(directory, ignore_errors=True)
    _SETUP_SESSION_DIRS.clear()


atexit.register(_cleanup_setup_dirs)


@dataclass(frozen=True)
class ScenarioSpec:
    """Declarative metadata for a CLI test scenario."""

    name: str
    fn: Callable[..., Any]
    tier: str = "full"
    needs_samples: bool = False
    needs_extra_samples: bool = False
    needs_ffmpeg: bool = False
    needs_ffprobe: bool = False
    serial: bool = False
    tags: tuple[str, ...] = ()
    legacy_suite: str = "prototype"

    @property
    def needs_any_ffmpeg_tool(self) -> bool:
        return self.needs_ffmpeg or self.needs_ffprobe


SCENARIO_REGISTRY: dict[str, ScenarioSpec] = {}


def register_scenario(
    fn: Callable[..., Any],
    *,
    name: str | None = None,
    tier: str = "full",
    needs_samples: bool = False,
    needs_extra_samples: bool = False,
    needs_ffmpeg: bool = False,
    needs_ffprobe: bool = False,
    serial: bool = False,
    tags: Sequence[str] = (),
    legacy_suite: str = "prototype",
) -> ScenarioSpec:
    """Register a scenario function with declarative tier and dependency metadata."""
    resolved_name = name or fn.__name__
    if tier not in VALID_TIERS:
        raise ValueError(f"Scenario {resolved_name!r} has invalid tier {tier!r}; expected one of {VALID_TIERS}")
    if needs_extra_samples and not needs_samples:
        needs_samples = True
    if tier == "visual":
        serial = True
    spec = ScenarioSpec(
        name=resolved_name,
        fn=fn,
        tier=tier,
        needs_samples=bool(needs_samples),
        needs_extra_samples=bool(needs_extra_samples),
        needs_ffmpeg=bool(needs_ffmpeg),
        needs_ffprobe=bool(needs_ffprobe),
        serial=bool(serial),
        tags=tuple(tags),
        legacy_suite=legacy_suite,
    )
    existing = SCENARIO_REGISTRY.get(resolved_name)
    if existing is not None and existing.fn is not fn:
        raise ValueError(f"Duplicate scenario name registered: {resolved_name!r}")
    SCENARIO_REGISTRY[resolved_name] = spec
    return spec


def scenario(
    *,
    name: str | None = None,
    tier: str = "full",
    needs_samples: bool = False,
    needs_extra_samples: bool = False,
    needs_ffmpeg: bool = False,
    needs_ffprobe: bool = False,
    serial: bool = False,
    tags: Sequence[str] = (),
    legacy_suite: str = "prototype",
) -> Callable[[Callable[..., Any]], Callable[..., Any]]:
    """Decorator registering a CLI scenario in SCENARIO_REGISTRY."""

    def decorator(fn: Callable[..., Any]) -> Callable[..., Any]:
        spec = register_scenario(
            fn,
            name=name,
            tier=tier,
            needs_samples=needs_samples,
            needs_extra_samples=needs_extra_samples,
            needs_ffmpeg=needs_ffmpeg,
            needs_ffprobe=needs_ffprobe,
            serial=serial,
            tags=tags,
            legacy_suite=legacy_suite,
        )
        setattr(fn, "_scenario_spec", spec)
        return fn

    return decorator


def get_scenarios(
    *,
    tier: str | None = None,
    suite: str | None = None,
    match: str | None = None,
    with_ui: bool = False,
) -> list[ScenarioSpec]:
    """Select registered scenarios for a given tier or legacy suite and optional regex match."""
    specs = list(SCENARIO_REGISTRY.values())
    if tier is not None:
        if tier == "smoke":
            selected = [s for s in specs if s.tier == "smoke"]
        elif tier == "full":
            selected = [s for s in specs if s.tier in ("smoke", "full")]
            if with_ui:
                selected += [s for s in specs if s.tier == "visual"]
        elif tier == "visual":
            selected = [s for s in specs if s.tier == "visual"]
        else:
            raise ValueError(f"Unknown tier: {tier!r}")
    elif suite is not None:
        if suite == "prototype":
            selected = [s for s in specs if s.legacy_suite == "prototype" and s.tier != "visual"]
        elif suite == "full":
            selected = [s for s in specs if s.tier in ("smoke", "full")]
            if with_ui:
                selected += [s for s in specs if s.tier == "visual"]
        elif suite == "visual":
            selected = [s for s in specs if s.tier == "visual"]
        else:
            raise ValueError(f"Unknown suite: {suite!r}")
    else:
        selected = [s for s in specs if s.tier == "smoke"]

    if match:
        pattern = re.compile(match)
        selected = [s for s in selected if pattern.search(s.name)]
    return selected


def derived_dependency_sets() -> tuple[set[str], set[str], set[str]]:
    """Compute backward-compatible (NO_SAMPLES, NO_FFMPEG_TOOLS, NEEDS_FFMPEG) sets from registry."""
    no_samples = {name for name, spec in SCENARIO_REGISTRY.items() if not spec.needs_samples}
    no_ffmpeg_tools = {name for name, spec in SCENARIO_REGISTRY.items() if not spec.needs_any_ffmpeg_tool}
    needs_ffmpeg = {name for name, spec in SCENARIO_REGISTRY.items() if spec.needs_ffmpeg}
    return no_samples, no_ffmpeg_tools, needs_ffmpeg


NO_SAMPLES_SCENARIOS: set[str] = set()
NO_FFMPEG_TOOLS_SCENARIOS: set[str] = set()
NEEDS_FFMPEG_SCENARIOS: set[str] = set()


def refresh_dependency_sets() -> None:
    """Refresh backward-compatible scenario sets from SCENARIO_REGISTRY."""
    no_samples, no_ffmpeg_tools, needs_ffmpeg = derived_dependency_sets()
    NO_SAMPLES_SCENARIOS.clear()
    NO_SAMPLES_SCENARIOS.update(no_samples)
    NO_FFMPEG_TOOLS_SCENARIOS.clear()
    NO_FFMPEG_TOOLS_SCENARIOS.update(no_ffmpeg_tools)
    NEEDS_FFMPEG_SCENARIOS.clear()
    NEEDS_FFMPEG_SCENARIOS.update(needs_ffmpeg)


class Pending(Exception):
    pass


class CLI:
    def __init__(self, binary, workspace):
        self.binary = binary
        self.workspace = Path(workspace)

    def env(self, env_overrides: dict[str, str] | None = None) -> dict[str, str]:
        """Build a fully isolated per-scenario environment for parallel-safe CLI execution."""
        base = self.workspace.parent
        environment = dict(
            os.environ,
            LUTTY_CACHE_DIR=str(base / "previews"),
            LUTTY_ANALYSIS_CACHE_DIR=str(base / "analysis"),
            LUTTY_AUTO_BIAS_DIR=str(base / "auto-bias"),
            LUTTY_SETTINGS_DIR=str(base / "settings"),
            LUTTY_EXPORT_SETS_DIR=str(base / "export-sets"),
            LUTTY_EXPORT_PRESETS_DIR=str(base / "export-presets"),
            LUTTY_EXPORT_PRESETS_PATH=str(base / "ExportPresets.json"),
            LUTTY_PAGE_STYLES_DIR=str(base / "page-styles"),
            LUTTY_PAGE_STYLES_PATH=str(base / "CollectionPageStyles.json"),
            LUTTY_LESSON_THEMES_DIR=str(base / "lesson-themes"),
            LUTTY_LESSON_THEMES_PATH=str(base / "LessonThemes.json"),
            LUTTY_CUSTOM_STYLES_DIR=str(base / "custom-styles"),
            LUTTY_RECIPES_DIR=str(base / "recipes"),
            LUTTY_SEMANTIC_INDEX_DIR=str(base / "semantic-index"),
            LUTTY_SEMANTIC_MODEL_DIR=str(base / "semantic-models"),
            LUTTY_MODELS_DIR=str(base / "models"),
            LUTTY_BUNDLED_MODELS_DIR="none",
            LUTTY_GENERATION_DIR=str(base / "generation"),
            LUTTY_PREFERENCES_DIR=str(base / "preferences"),
            LUTTY_STATE_DIR=str(base / "state"),
            LUTTY_PROJECTS_DIR=str(base / "projects"),
            LUTTY_TRASH_DIR=str(base / "trash"),
            XDG_CONFIG_HOME=str(base / "xdg-config"),
            XDG_CACHE_HOME=str(base / "xdg-cache"),
        )
        if env_overrides:
            environment.update(env_overrides)
        return environment

    def call(self, *args, expected=None, without_workspace=False, stdin=None, env_overrides=None, return_envelope=False):
        prefix = [self.binary, "--json"]
        if not without_workspace:
            prefix += ["--workspace", self.workspace]
        environment = self.env(env_overrides)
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
            return envelope if return_envelope else envelope["error"]["message"]
        if process.returncode == 3 and envelope.get("error", {}).get("code") == "E_NOT_IMPLEMENTED":
            raise Pending(envelope["error"]["message"])
        assert process.returncode == 0 and envelope["ok"], (args, envelope, process.stderr)
        return envelope if return_envelope else envelope["result"]


def build_cli() -> Path:
    binary = subprocess.check_output(
        [ROOT / "Scripts/dev", "build", "--profile", "cli", "--print-bin-path"],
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


def cli_path(path) -> str:
    """Spell `path` as lutty-cli reports it. Foundation drops the /private prefix of /var, /tmp and /etc,
    which `Path.resolve()` adds, so the two never match as text inside a macOS temporary folder."""
    resolved = str(Path(path).resolve())
    return re.sub(r"^/private(?=/(?:var|tmp|etc)/)", "", resolved)


def digest(path) -> bytes:
    return hashlib.sha256(Path(path).read_bytes()).digest()


def _get_setup_template(cli_binary: Path) -> Path:
    """Create the 4-spawn Samples/ workspace snapshot once per session and return its workspace.json path."""
    key = (str(Path(cli_binary).resolve()), str(SAMPLES.resolve()))
    with _SETUP_CACHE_LOCK:
        cached = _SETUP_TEMPLATE_CACHE.get(key)
        if cached is not None and cached.is_file():
            return cached
        session_dir = Path(tempfile.mkdtemp(prefix="lutty-setup-template-"))
        _SETUP_SESSION_DIRS.append(session_dir)
        template_ws = session_dir / "workspace.json"
        template_cli = CLI(cli_binary, template_ws)
        template_cli.call("workspace", "init")
        template_cli.call("media", "open", SAMPLES / "Media")
        template_cli.call("look", "import", SAMPLES / "Looks")
        template_cli.call("media", "select", CHART)
        _SETUP_TEMPLATE_CACHE[key] = template_ws
        return template_ws


def setup(cli: CLI) -> None:
    """Populate `cli.workspace` from the session-cached Samples/ workspace snapshot."""
    template_ws = _get_setup_template(Path(cli.binary))
    cli.workspace.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(template_ws, cli.workspace)


@scenario(
    name="visual",
    tier="visual",
    needs_samples=True,
    needs_extra_samples=True,
    needs_ffprobe=True,
    serial=True,
    tags=("ui",),
    legacy_suite="visual",
)
def visual(cli, root, app=None):
    if app is None:
        app = (ROOT / "dist/Lutty.app").resolve()
    outputs = {}
    bundled = app.parent / "Lutty_Samples.bundle/Samples"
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
                      "--time", 1.5, "--look", bundled / "Looks/Warm.cube", "--backend", "content",
                      without_workspace=True)
    assert result["page"] == "generation" and digest(gen_media) != outputs["generation"]
    auto_media = root / "automation-media.png"
    result = cli.call("ui", "screenshot", auto_media, "--app", app, "--page", "automation", "--file", files["media"],
                      "--time", 1.5, "--look", bundled / "Looks/Warm.cube", "--backend", "content",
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


def _delete_case_folder(folder, patience=20.0):
    """Deletes a scenario's folder. `lutty-cli` copies shared originals in a process that outlives the
    command, so a file can appear while the folder is being deleted: then try again."""
    deadline = time.monotonic() + patience
    while True:
        try:
            return folder.cleanup()
        except OSError as error:
            if error.errno != errno.ENOTEMPTY or time.monotonic() > deadline:
                raise
        time.sleep(0.05)


def _execute_case(name, case, cli_binary, output_dir, keep_temp=False):
    if keep_temp:
        root = Path(tempfile.mkdtemp(prefix=f"lutty-cli-test-{name}-"))
        cleanup = False
    else:
        tmp_ctx = tempfile.TemporaryDirectory(prefix="lutty-cli-test-")
        root = Path(tmp_ctx.name)
        cleanup = True
    try:
        cli = CLI(cli_binary, root / "workspace.json")
        try:
            notes = case(cli, root)
            extra_parts = []
            if isinstance(notes, str) and notes:
                extra_parts.append(notes)
            if keep_temp:
                extra_parts.append(f"  temp: {root}")
            extra = "\n".join(extra_parts) if extra_parts else None
            if name == "visual" and output_dir is not None:
                output_dir.mkdir(parents=True, exist_ok=True)
                for image in root.glob("*.png"):
                    shutil.copy(image, output_dir / image.name)
            return name, "PASS", None, extra
        except Pending as error:
            return name, "PENDING", str(error), f"  temp: {root}" if keep_temp else None
        except (AssertionError, KeyError, IndexError, OSError, subprocess.SubprocessError) as error:
            return name, "FAIL", str(error), f"  temp: {root}" if keep_temp else None
    finally:
        if cleanup:
            _delete_case_folder(tmp_ctx)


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


def _normalize_case(entry: ScenarioSpec | tuple[str, Callable[..., Any]], app_path: Path | None = None) -> tuple[str, Callable[..., Any], bool]:
    if isinstance(entry, ScenarioSpec):
        fn = entry.fn
        if entry.name == "visual" and app_path is not None:
            resolved_app = app_path.resolve()
            fn = lambda cli, root, _fn=entry.fn, _app=resolved_app: _fn(cli, root, _app)
        return entry.name, fn, entry.serial
    name, fn = entry
    spec = SCENARIO_REGISTRY.get(name)
    is_serial = spec.serial if spec is not None else (name == "visual")
    return name, fn, is_serial


def run_scenarios(
    cases: Iterable[ScenarioSpec | tuple[str, Callable[..., Any]]],
    cli_binary,
    *,
    jobs: int = 1,
    output_dir: Path | None = None,
    keep_temp: bool = False,
    app_path: Path | None = None,
) -> tuple[int, int, int]:
    resolved_cli = Path(cli_binary).resolve()
    normalized = [_normalize_case(entry, app_path=app_path) for entry in cases]
    parallel_cases = [(name, fn) for name, fn, is_serial in normalized if not is_serial]
    serial_cases = [(name, fn) for name, fn, is_serial in normalized if is_serial]

    failures = pending = 0
    worker_count = max(1, int(jobs))

    def record(outcome):
        nonlocal failures, pending
        name, status, detail, extra = outcome
        if status == "PENDING":
            pending += 1
        elif status == "FAIL":
            failures += 1
        _report_outcome(name, status, detail, extra)

    if worker_count == 1 or len(parallel_cases) <= 1:
        for name, case in parallel_cases:
            record(_execute_case(name, case, resolved_cli, output_dir, keep_temp=keep_temp))
    else:
        pool = ThreadPoolExecutor(max_workers=worker_count)
        try:
            futures = [
                pool.submit(_execute_case, name, case, resolved_cli, output_dir, keep_temp)
                for name, case in parallel_cases
            ]
            for future in futures:
                record(future.result())
        except BaseException:
            pool.shutdown(wait=False, cancel_futures=True)
            raise
        else:
            pool.shutdown(wait=True)

    # Always run serial scenarios with concurrency 1.
    for name, case in serial_cases:
        record(_execute_case(name, case, resolved_cli, output_dir, keep_temp=keep_temp))

    passed = len(normalized) - pending - failures
    print(f"{passed} passed, {pending} pending, {failures} failed")
    return passed, pending, failures
