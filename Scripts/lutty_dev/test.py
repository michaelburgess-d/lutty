"""Unified Swift Testing, Python CLI, parity, UI capture, and probe test orchestrator."""

from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path
from typing import Sequence

from .config import DevConfig
from .lock import BuildLock, run_bounded, wait_for_load
from .swiftpm import (
    build_cli_binary,
    git_changed_files,
    parse_package_manifest,
    run_swift,
)


# Suites and tests that touch AVFoundation, VideoToolbox, Core ML, ScreenCaptureKit, Vision,
# export/media pipelines, subprocesses/semaphores sensitive to cooperative-pool saturation,
# or process-global environment state (`setenv`) run serially in phase 2. Pure-CPU suites run
# in parallel in phase 1 (exact regex partition: `--skip` then `--filter`).
FAST_SERIAL_PATTERNS: tuple[str, ...] = (
    "BatchCullingTests",
    "ModelRuntimeTests",
    "ModelStoreTests",
    "ModelManifestTests",
    "SmartMaskTests",
    "RecordAVCaptureAdapterTests",
    "RecordLiveCaptureSync",
    "RecordScreenCaptureAdapterTests",
    "RecordCaptureWriterTests",
    "RecordPlanTests",
    "AudioInfrastructureTests",
    "AudioMatchProfilerTests",
    "AudioDeliveryMediaTests",
    "CameraLogDefaultsTests",
    "ExportPipelineTests",
    "ExportPublicationTests",
    "ExportJobOutcomeTests",
    "ExportSetsTests",
    "ExportFillTests",
    "CarouselExportTests",
    "PhotoExportPresetsTests",
    "ReelCoverTests",
    "DepthEffectsTests",
    "RetouchBrushesTests",
    "StabilisationTests",
    "StyleControls",
    "EditorJobPoliciesTests",
    "FrameRateGeometryTests",
    "HDRColorTests",
    "HDRMediaTests",
    "DeliveryPolicyTests",
    "RetimedPictureCursorTests",
    "RetimedAudio",
    "RetimedVideo",
    "RetimedPlayback",
    "VideoDecodeRangeTests",
    "VideoTests",
    "ViewerParityTests",
    "ViewerPlaybackTests",
    "ShotDetectionTests",
    "ShotGradingMediaParityTests",
    "ShotMatchTests",
    "AutomationShotMatchTests",
    "PhotosImportTests",
    "RawFirstOpenProbeTests",
    "MediaMetadataTests",
    "MediaPlacesTests",
    "FolderAnalysisTests",
    "RecipeFidelityTests",
    "ObjectTrackTests",
    "SemanticSearchTests",
    "CompositeRegionsTests",
    "UnifyRenderTests",
    "UnifyParityTests",
    "UnifyExportSafetyTests",
    "UnifySoundtrackLoopTests",
    "UnifyDeterminismTests",
    "UnifyDraftStoreTests",
    "UnifyReleaseWriterTests",
    "UnifyReleaseTimelineTests",
    "UnifyReleaseRecipeTests",
    "gopass",
    "exportStreamStopsOnCancel",
    "cancellingFFmpeg",
    "openRouter",
    "generationPublication",
    "generationCleanup",
    "generatedMediaDownloads",
    "productionStillExport",
    "productionPresetEstimates",
    "customPNGPreservesAlpha",
    "textCanvasScaleIsRenderedByStillExport",
    "exportPreviewAtViewerSize",
    "complexityProbeDeadline",
    "autoFrame",
    "LookBakeTests",
    # The simulated camera answers against real deadlines, which a full parallel pass starves.
    "CameraSessionTests",
    "CameraCaptureTests",
    "CardPullTests",
)

FAST_SERIAL_FILTER = "(" + "|".join(FAST_SERIAL_PATTERNS) + ")"

_VALUE_FLAGS_NO_SPLIT = {"--filter", "--skip", "-s", "--specifier", "--xunit-output"}
_VALUE_FLAGS_ALLOW_SPLIT = {
    "--attachments-path",
    "--num-workers",
    "--maximum-repetitions",
    "--repeat-until",
}
_NO_SPLIT_PREFIXES = ("--filter=", "--skip=", "-s=", "--specifier=", "--xunit-output=")
_ALLOW_SPLIT_PREFIXES = (
    "--attachments-path=",
    "--num-workers=",
    "--maximum-repetitions=",
    "--repeat-until=",
)
_PARALLEL_FLAGS = {"--parallel", "--no-parallel"}
_META_FLAGS = {"-l", "--list-tests", "list", "last", "-h", "-help", "--help", "--version"}
_PASSTHROUGH_BOOL_FLAGS = {
    "--enable-xctest",
    "--disable-xctest",
    "--enable-swift-testing",
    "--disable-swift-testing",
    "--debugger",
    "-v",
    "--verbose",
    "-vv",
    "--very-verbose",
    "-q",
    "--quiet",
    "--color-diagnostics",
    "--no-color-diagnostics",
}


class TestUsageError(ValueError):
    """Invalid test CLI option (exits with status 2)."""


def validate_swift_test_args(args: Sequence[str]) -> tuple[bool, bool]:
    """Validate pass-through `swift test` options matching `Scripts/test.sh`.

    Returns `(can_split_fast, pass_no_parallel)`.
    """
    can_split_fast = True
    pass_no_parallel = True
    i = 0
    n = len(args)
    while i < n:
        arg = args[i]
        if arg in _VALUE_FLAGS_NO_SPLIT:
            if i + 1 >= n or args[i + 1].startswith("-"):
                raise TestUsageError(f"Expected a value for {arg}.")
            can_split_fast = False
            i += 2
            continue
        if arg in _VALUE_FLAGS_ALLOW_SPLIT:
            if i + 1 >= n or args[i + 1].startswith("-"):
                raise TestUsageError(f"Expected a value for {arg}.")
            i += 2
            continue
        if any(arg.startswith(p) for p in _NO_SPLIT_PREFIXES):
            can_split_fast = False
        elif any(arg.startswith(p) for p in _ALLOW_SPLIT_PREFIXES):
            pass
        elif arg in _PARALLEL_FLAGS:
            can_split_fast = False
            pass_no_parallel = False
        elif arg in _META_FLAGS:
            can_split_fast = False
            pass_no_parallel = False
        elif arg in _PASSTHROUGH_BOOL_FLAGS:
            pass
        else:
            raise TestUsageError(
                f"Unsupported test argument {arg}. This wrapper builds and tests only the default debug product."
            )
        i += 1
    return can_split_fast, pass_no_parallel


def _is_native_debug(config: DevConfig, backend_override: str | None) -> bool:
    if backend_override is not None:
        return backend_override == "native"
    return config.build.native_debug or config.build.backend == "native"


def run_swift_tests(
    repo_root: Path,
    config: DevConfig,
    *,
    tier: str = "fast",
    changed: bool = False,
    base_ref: str | None = None,
    serial: bool = False,
    extra_args: Sequence[str] = (),
    backend: str | None = None,
    timeout: float | None = None,
    dry_run: bool = False,
) -> int:
    """Build and run Swift Testing targets for `fast`, `media`, `all`, or `probes`."""
    if tier not in {"fast", "media", "all", "probes"}:
        raise ValueError(f"Unsupported Swift test tier {tier!r}")

    can_split_fast, pass_no_parallel = validate_swift_test_args(extra_args)
    force_serial = serial or config.test.serial_tests
    graph = parse_package_manifest(repo_root)

    env_extra = {"LUTTY_TEST_TIER": tier}
    manifest_flags: list[str] = []

    if tier == "probes":
        if (repo_root / "Tests" / "LuttyProbesTests").is_dir() or "LuttyProbesTests" in graph.targets:
            targets_to_build = ("LuttyProbesTests",)
            probe_args = list(extra_args)
            if not any(a == "--filter" or a.startswith("--filter=") for a in probe_args):
                probe_args = ["--filter", r"^LuttyProbesTests\.", *probe_args]
            env_extra["LUTTY_INCLUDE_PROBES"] = "1"
            manifest_flags = ["--manifest-cache", "none"]
        else:
            targets_to_build = graph.non_probe_test_targets
            probe_args = list(extra_args)
            if not any(a == "--filter" or a.startswith("--filter=") for a in probe_args):
                probe_args = ["--filter", "ProbeTests|SpikeTests", *probe_args]
        can_split_fast = False
        effective_extra = probe_args
        env_extra["LUTTY_TEST_TIER"] = "all"
    else:
        if changed:
            changed_files = git_changed_files(repo_root, base_ref=base_ref)
            affected = graph.affected_targets(changed_files)
            targets_to_build = affected.affected_test_targets
            if not targets_to_build:
                print("[test] No Swift test targets affected by current changes.", file=sys.stderr)
                return 0
            print(
                f"[test] --changed selected {len(targets_to_build)} test target(s): {', '.join(targets_to_build)}",
                file=sys.stderr,
            )
        else:
            targets_to_build = graph.non_probe_test_targets
        effective_extra = list(extra_args)

    use_native = _is_native_debug(config, backend)
    effective_timeout = float(timeout if timeout is not None else config.test.timeout_seconds)

    if not dry_run:
        wait_for_load(config.build.load_limit)

    def _run_phases() -> int:
        # Step 1: Build ONLY the selected test targets (NEVER lutty-cli!)
        if use_native:
            # Native SwiftPM links all test targets into LuttyPackageTests.
            build_target = targets_to_build[0] if targets_to_build else "LuttyCoreTests"
            res = run_swift(
                "build",
                [*manifest_flags, "--target", build_target],
                repo_root,
                config,
                configuration="debug",
                backend="native",
                env_extra=env_extra,
                timeout=effective_timeout,
                check=False,
                dry_run=dry_run,
                acquire_lock=False,
                check_load=False,
            )
            if dry_run:
                print(res.stdout)
            elif res.returncode != 0:
                return res.returncode
            test_product_args = [*manifest_flags, "--test-product", build_target]
        else:
            for tgt in targets_to_build:
                res = run_swift(
                    "build",
                    [*manifest_flags, "--target", tgt],
                    repo_root,
                    config,
                    configuration="debug",
                    backend="swiftbuild",
                    env_extra=env_extra,
                    timeout=effective_timeout,
                    check=False,
                    dry_run=dry_run,
                    acquire_lock=False,
                    check_load=False,
                )
                if dry_run:
                    print(res.stdout)
                elif res.returncode != 0:
                    return res.returncode
            test_product_args = list(manifest_flags)

        # If `--changed` selected a strict subset under native SwiftPM, narrow with `--filter`
        extra_with_scope = list(effective_extra)
        if changed and not any(a == "--filter" or a.startswith("--filter=") for a in extra_with_scope):
            if set(targets_to_build) != set(graph.non_probe_test_targets):
                pattern = "^(" + "|".join(re.escape(t) for t in targets_to_build) + ")\\."
                extra_with_scope = ["--filter", pattern, *extra_with_scope]
                can_split_local = False
            else:
                can_split_local = can_split_fast
        else:
            can_split_local = can_split_fast

        # Step 2: Run test phases
        if tier == "fast" and not force_serial and can_split_local:
            # Phase 1: pure-CPU suites in parallel
            p1 = run_swift(
                "test",
                ["--skip-build", *test_product_args, "--parallel", "--skip", FAST_SERIAL_FILTER, *extra_with_scope],
                repo_root,
                config,
                configuration="debug",
                backend="native" if use_native else "swiftbuild",
                env_extra=env_extra,
                timeout=effective_timeout,
                check=False,
                dry_run=dry_run,
                acquire_lock=False,
                check_load=False,
            )
            if dry_run:
                print(p1.stdout)
            elif p1.returncode != 0:
                return p1.returncode

            # Phase 2: AVFoundation / media / serial suites serially
            p2 = run_swift(
                "test",
                ["--skip-build", *test_product_args, "--no-parallel", "--filter", FAST_SERIAL_FILTER, *extra_with_scope],
                repo_root,
                config,
                configuration="debug",
                backend="native" if use_native else "swiftbuild",
                env_extra=env_extra,
                timeout=effective_timeout,
                check=False,
                dry_run=dry_run,
                acquire_lock=False,
                check_load=False,
            )
            if dry_run:
                print(p2.stdout)
            return p2.returncode

        mode_args = ["--no-parallel"] if pass_no_parallel else []
        res = run_swift(
            "test",
            ["--skip-build", *test_product_args, *mode_args, *extra_with_scope],
            repo_root,
            config,
            configuration="debug",
            backend="native" if use_native else "swiftbuild",
            env_extra=env_extra,
            timeout=effective_timeout,
            check=False,
            dry_run=dry_run,
            acquire_lock=False,
            check_load=False,
        )
        if dry_run:
            print(res.stdout)
        return res.returncode

    if dry_run:
        return _run_phases()
    with BuildLock(repo_root):
        return _run_phases()


def _detect_test_cli_tier_support(test_cli_script: Path) -> bool:
    """Return True if Scripts/test_cli.py supports `--tier` (Plan 139 Stage 5)."""
    try:
        text = test_cli_script.read_text(encoding="utf-8")
        return '"--tier"' in text or "'--tier'" in text
    except OSError:
        return False


def run_cli_tests(
    repo_root: Path,
    config: DevConfig,
    *,
    tier: str = "smoke",
    jobs: int | None = None,
    match: str | None = None,
    cli_path: Path | None = None,
    app_path: Path | None = None,
    with_ui: bool = False,
    extra_args: Sequence[str] = (),
    env_extra: dict[str, str] | None = None,
    dry_run: bool = False,
) -> int:
    """Build `lutty-cli` on demand and run Python CLI test suite (`smoke|full|visual`)."""
    test_cli_script = repo_root / "Scripts" / "test_cli.py"
    if not test_cli_script.is_file():
        raise FileNotFoundError(f"CLI test runner not found: {test_cli_script}")

    effective_cli = cli_path
    if effective_cli is None:
        effective_cli = build_cli_binary(repo_root, config, configuration="debug", dry_run=dry_run)

    cmd = [sys.executable, str(test_cli_script)]
    if _detect_test_cli_tier_support(test_cli_script):
        cmd.extend(["--tier", tier])
    else:
        suite_map = {"smoke": "prototype", "prototype": "prototype", "full": "full", "visual": "visual"}
        cmd.extend(["--suite", suite_map.get(tier, tier)])

    cmd.extend(["--cli", str(effective_cli)])
    effective_jobs = jobs if jobs is not None else (1 if tier == "visual" or with_ui else config.test.cli_jobs)
    cmd.extend(["--jobs", str(effective_jobs)])
    if match:
        cmd.extend(["--match", match])
    if app_path is not None:
        cmd.extend(["--app", str(app_path)])
    if with_ui:
        cmd.append("--with-ui")
    cmd.extend(extra_args)

    if dry_run:
        prefix = " ".join(f"{k}={v}" for k, v in (env_extra or {}).items())
        print((prefix + " " if prefix else "") + " ".join(cmd))
        return 0

    env = dict(os.environ)
    if env_extra:
        env.update(env_extra)
    res = run_bounded(cmd, cwd=repo_root, env=env, check=False)
    return res.returncode


def run_parity_tests(
    repo_root: Path,
    config: DevConfig,
    *,
    cli_path: Path | None = None,
    dry_run: bool = False,
) -> int:
    """Run strict `cli_parity` check (building `lutty-cli` on demand)."""
    return run_cli_tests(
        repo_root,
        config,
        tier="smoke",
        jobs=1,
        match=r"^cli_parity$",
        cli_path=cli_path,
        env_extra={"LUTTY_PARITY_STRICT": "1"},
        dry_run=dry_run,
    )


def run_ui_tests(
    repo_root: Path,
    *,
    extra_args: Sequence[str] = (),
    dry_run: bool = False,
) -> int:
    """Invoke `Scripts/ui-capture/lutty_ui.py` wrapper."""
    script = repo_root / "Scripts" / "ui-capture" / "lutty_ui.py"
    if not script.is_file():
        raise FileNotFoundError(f"UI capture script not found: {script}")
    cmd = [sys.executable, str(script), *extra_args]
    if dry_run:
        print(" ".join(cmd))
        return 0
    res = run_bounded(cmd, cwd=repo_root, check=False)
    return res.returncode
