"""CLT, Swift compiler, macOS SDK, Testing.framework, and `doctor` diagnostics."""

from __future__ import annotations

import os
import platform
import shutil
import subprocess
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Mapping

from .config import DevConfig, detect_native_debug_marker


RELEASE_UNSET_ENV_VARS = (
    "TOOLCHAINS",
    "SDKROOT",
    "MACOSX_DEPLOYMENT_TARGET",
    "SWIFT_EXEC",
    "SWIFT_EXEC_MANIFEST",
    "CC",
    "CXX",
    "SWIFT_DRIVER_SWIFT_FRONTEND_EXEC",
    "SWIFTPM_CUSTOM_BIN_DIR",
    "SWIFTPM_SDKROOT_MACOSX",
)


@dataclass(frozen=True)
class ToolchainInfo:
    clt_path: Path
    swift_path: Path | None
    swift_version: str
    sdk_build: str
    macos_version: str
    macos_build: str
    arch: str
    testing_plugins_dir: Path
    frameworks_dir: Path
    has_testing_framework: bool
    has_coremlcompiler: bool


def clt_path(config: DevConfig) -> Path:
    return Path(config.toolchain.clt_path)


def testing_plugins_dir(config: DevConfig) -> Path:
    return clt_path(config) / "usr" / "lib" / "swift" / "host" / "plugins" / "testing"


def frameworks_dir(config: DevConfig) -> Path:
    return clt_path(config) / "Library" / "Developer" / "Frameworks"


def pin_release_env(config: DevConfig, base_env: Mapping[str, str] | None = None) -> dict[str, str]:
    """Return a copy of the environment pinned to CLT, matching `lutty_pin_release_toolchain`."""
    env = dict(os.environ if base_env is None else base_env)
    env["DEVELOPER_DIR"] = str(clt_path(config))
    for var in RELEASE_UNSET_ENV_VARS:
        env.pop(var, None)
    return env


def _run_text(cmd: list[str], env: Mapping[str, str] | None = None) -> tuple[int, str]:
    try:
        proc = subprocess.run(
            cmd,
            env=dict(env) if env is not None else None,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=15,
        )
        return proc.returncode, proc.stdout.strip()
    except (OSError, subprocess.TimeoutExpired) as exc:
        return 1, str(exc)


def detect_toolchain(config: DevConfig, *, pinned: bool = False) -> ToolchainInfo:
    clt = clt_path(config)
    env = pin_release_env(config) if pinned else dict(os.environ)

    rc_find, swift_out = _run_text(["/usr/bin/xcrun", "--find", "swift"], env=env)
    swift_bin = Path(swift_out) if rc_find == 0 and swift_out else None

    rc_ver, swift_ver = _run_text(["/usr/bin/xcrun", "swift", "--version"], env=env)
    if rc_ver != 0:
        swift_ver = ""

    rc_sdk, sdk_build = _run_text(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-build-version"], env=env)
    if rc_sdk != 0:
        sdk_build = ""

    _, macos_ver = _run_text(["/usr/bin/sw_vers", "-productVersion"])
    _, macos_build = _run_text(["/usr/bin/sw_vers", "-buildVersion"])

    rc_cml, _ = _run_text(["/usr/bin/xcrun", "--find", "coremlcompiler"], env=env)

    fw_dir = frameworks_dir(config)
    return ToolchainInfo(
        clt_path=clt,
        swift_path=swift_bin,
        swift_version=swift_ver,
        sdk_build=sdk_build,
        macos_version=macos_ver,
        macos_build=macos_build,
        arch=platform.machine(),
        testing_plugins_dir=testing_plugins_dir(config),
        frameworks_dir=fw_dir,
        has_testing_framework=(fw_dir / "Testing.framework").is_dir(),
        has_coremlcompiler=(rc_cml == 0),
    )


def verify_release_toolchain(config: DevConfig) -> tuple[bool, str, ToolchainInfo]:
    """Verify that the pinned CLT compiler and macOS SDK are one of the approved release pairs."""
    info = detect_toolchain(config, pinned=True)

    if not info.swift_version:
        return False, "Failed to query `xcrun swift --version` under pinned Command Line Tools.", info
    for tc in config.toolchain.release_toolchains:
        if f"({tc.compiler})" in info.swift_version and info.sdk_build == tc.sdk_build:
            return True, f"Pinned CLT {tc.clt} OK ({tc.compiler}, SDK {tc.sdk_build})", info
    approved = " or ".join(
        f"CLT {tc.clt} ({tc.compiler}, macOS SDK build {tc.sdk_build})" for tc in config.toolchain.release_toolchains
    )
    msg = (
        f"Lutty release builds require {approved or 'an approved toolchain, and none is configured'}.\n"
        f"{info.swift_version}\n"
        f"Selected SDK build: {info.sdk_build or '(unknown)'}"
    )
    return False, msg, info


def verify_native_debug_toolchain(config: DevConfig) -> tuple[bool, str]:
    """Verify CLT swift and Testing.framework for native debug builds/tests."""
    clt = clt_path(config)
    expected_swift = clt / "usr" / "bin" / "swift"
    fw = frameworks_dir(config) / "Testing.framework"
    rc, found = _run_text(["/usr/bin/xcrun", "--find", "swift"])
    if rc != 0 or Path(found) != expected_swift or not fw.is_dir():
        return False, "LUTTY_NATIVE_DEBUG=1 requires the Command Line Tools with Testing.framework."
    return True, f"Native debug CLT OK ({expected_swift})"


def check_required_tools(tools: tuple[str, ...]) -> list[str]:
    """Return list of missing executable names on PATH (or /usr/bin)."""
    missing: list[str] = []
    for tool in tools:
        if shutil.which(tool) is None and not (Path("/usr/bin") / tool).is_file():
            missing.append(tool)
    return missing


def doctor_report(repo_root: Path, config: DevConfig) -> dict[str, Any]:
    """Inspect developer environment health for `Scripts/dev doctor`."""
    checks: list[dict[str, Any]] = []

    def add(name: str, status: str, detail: str) -> None:
        checks.append({"name": name, "status": status, "detail": detail})

    # Host OS / architecture
    sys_name = platform.system()
    arch = platform.machine()
    if sys_name == "Darwin" and arch == "arm64":
        add("host", "ok", f"macOS {arch}")
    else:
        add("host", "warn", f"{sys_name} {arch} (Lutty targets macOS arm64)")

    # Toolchain
    tc = detect_toolchain(config, pinned=False)
    rel_ok, rel_msg, _ = verify_release_toolchain(config)
    add("clt_swift", "ok" if tc.swift_version else "fail", tc.swift_version.splitlines()[0] if tc.swift_version else "swift not found")
    add("release_toolchain", "ok" if rel_ok else "warn", rel_msg.splitlines()[0])
    add(
        "testing_framework",
        "ok" if tc.has_testing_framework else "warn",
        str(tc.frameworks_dir / "Testing.framework") if tc.has_testing_framework else "missing Testing.framework",
    )
    add(
        "coremlcompiler",
        "ok" if tc.has_coremlcompiler else "info",
        "xcrun coremlcompiler available" if tc.has_coremlcompiler else "will fall back to swift-coreml",
    )

    # Required & optional tools
    for tool, required in (
        ("rsvg-convert", True),
        ("iconutil", True),
        ("codesign", True),
        ("ditto", True),
        ("plutil", True),
        ("ffmpeg", False),
        ("ffprobe", False),
        ("gh", False),
    ):
        found = shutil.which(tool) or (str(Path("/usr/bin") / tool) if (Path("/usr/bin") / tool).is_file() else None)
        if found:
            add(f"tool:{tool}", "ok", found)
        else:
            add(f"tool:{tool}", "fail" if required else "warn", f"{tool} not found on PATH")

    # gh auth status
    if shutil.which("gh"):
        rc_gh, gh_out = _run_text(["gh", "auth", "status"])
        first = gh_out.splitlines()[0] if gh_out else ""
        add("gh_auth", "ok" if rc_gh == 0 else "warn", first or ("authenticated" if rc_gh == 0 else "not authenticated"))

    # Samples presence
    samples_dir = repo_root / "Samples"
    expected_samples = (
        "Looks/Cool.cube",
        "Looks/Warm.cube",
        "Media/SLog3-Cine-MovingChart.mp4",
        "Extra/Sony-RX100V-Flower.ARW",
    )
    missing_samples = [s for s in expected_samples if not (samples_dir / s).is_file()]
    if not missing_samples:
        add("samples", "ok", f"{samples_dir} present")
    else:
        add("samples", "warn", f"missing {len(missing_samples)} sample(s): {', '.join(missing_samples)}")

    # .build state & debug backend marker
    build_dir = repo_root / ".build"
    marker = detect_native_debug_marker(repo_root)
    if build_dir.is_dir():
        add(
            "build_dir",
            "ok",
            f".build exists (native_debug_marker={'yes' if marker else 'no'}, jobs={config.build.jobs})",
        )
    else:
        add("build_dir", "info", f".build not created yet (jobs={config.build.jobs})")

    # Config files
    add(
        "config",
        "ok",
        ", ".join(config.loaded_files) if config.loaded_files else "built-in defaults only",
    )

    overall_ok = all(item["status"] != "fail" for item in checks)
    return {
        "ok": overall_ok,
        "repoRoot": str(repo_root),
        "checks": checks,
    }
