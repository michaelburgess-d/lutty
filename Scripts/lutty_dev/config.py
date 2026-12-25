"""Layered configuration loader for `Scripts/dev` with Python 3.9+ stdlib TOML support."""

from __future__ import annotations

import os
import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Mapping

try:
    import tomllib as _stdlib_tomllib  # type: ignore[import-not-found]
except ModuleNotFoundError:  # Python < 3.11 (e.g. macOS /usr/bin/python3 3.9)
    _stdlib_tomllib = None


# ---------------------------------------------------------------------------
# Pure-stdlib TOML fallback parser (Python 3.9 / 3.10)
# ---------------------------------------------------------------------------

def _strip_toml_comment(line: str) -> str:
    in_double = False
    in_single = False
    escaped = False
    for idx, ch in enumerate(line):
        if escaped:
            escaped = False
            continue
        if in_double:
            if ch == "\\":
                escaped = True
            elif ch == '"':
                in_double = False
        elif in_single:
            if ch == "'":
                in_single = False
        else:
            if ch == '"':
                in_double = True
            elif ch == "'":
                in_single = True
            elif ch == "#":
                return line[:idx]
    return line


def _split_top_level(text: str, sep: str = ",") -> list[str]:
    parts: list[str] = []
    buf: list[str] = []
    depth_brack = 0
    depth_brace = 0
    in_double = False
    in_single = False
    escaped = False
    for ch in text:
        if escaped:
            buf.append(ch)
            escaped = False
            continue
        if in_double:
            buf.append(ch)
            if ch == "\\":
                escaped = True
            elif ch == '"':
                in_double = False
            continue
        if in_single:
            buf.append(ch)
            if ch == "'":
                in_single = False
            continue
        if ch == '"':
            in_double = True
            buf.append(ch)
        elif ch == "'":
            in_single = True
            buf.append(ch)
        elif ch == "[":
            depth_brack += 1
            buf.append(ch)
        elif ch == "]":
            depth_brack -= 1
            buf.append(ch)
        elif ch == "{":
            depth_brace += 1
            buf.append(ch)
        elif ch == "}":
            depth_brace -= 1
            buf.append(ch)
        elif ch == sep and depth_brack == 0 and depth_brace == 0:
            item = "".join(buf).strip()
            if item:
                parts.append(item)
            buf = []
        else:
            buf.append(ch)
    tail = "".join(buf).strip()
    if tail:
        parts.append(tail)
    return parts


def _parse_toml_string(raw: str) -> str:
    if raw.startswith("'") and raw.endswith("'") and len(raw) >= 2:
        return raw[1:-1]
    if not (raw.startswith('"') and raw.endswith('"') and len(raw) >= 2):
        raise ValueError(f"Invalid TOML string: {raw!r}")
    inner = raw[1:-1]
    out: list[str] = []
    i = 0
    n = len(inner)
    escapes = {
        "b": "\b",
        "t": "\t",
        "n": "\n",
        "f": "\f",
        "r": "\r",
        '"': '"',
        "\\": "\\",
    }
    while i < n:
        ch = inner[i]
        if ch != "\\":
            out.append(ch)
            i += 1
            continue
        if i + 1 >= n:
            raise ValueError(f"Unterminated escape in TOML string: {raw!r}")
        nxt = inner[i + 1]
        if nxt in escapes:
            out.append(escapes[nxt])
            i += 2
        elif nxt == "u" and i + 6 <= n:
            out.append(chr(int(inner[i + 2 : i + 6], 16)))
            i += 6
        elif nxt == "U" and i + 10 <= n:
            out.append(chr(int(inner[i + 2 : i + 10], 16)))
            i += 10
        else:
            raise ValueError(f"Unsupported TOML escape \\{nxt} in {raw!r}")
    return "".join(out)


def _parse_toml_value(raw: str) -> Any:
    val = raw.strip()
    if not val:
        raise ValueError("Empty TOML value")
    if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
        return _parse_toml_string(val)
    if val == "true":
        return True
    if val == "false":
        return False
    if val.startswith("[") and val.endswith("]"):
        inner = val[1:-1].strip()
        if not inner:
            return []
        return [_parse_toml_value(item) for item in _split_top_level(inner, ",")]
    if val.startswith("{") and val.endswith("}"):
        inner = val[1:-1].strip()
        table: dict[str, Any] = {}
        if not inner:
            return table
        for pair in _split_top_level(inner, ","):
            if "=" not in pair:
                raise ValueError(f"Malformed inline table entry: {pair!r}")
            k, v = pair.split("=", 1)
            table[_parse_toml_key(k.strip())] = _parse_toml_value(v.strip())
        return table
    cleaned = val.replace("_", "")
    if re.fullmatch(r"[+-]?[0-9]+", cleaned):
        return int(cleaned, 10)
    if re.fullmatch(r"[+-]?([0-9]+\.[0-9]*|\.[0-9]+)([eE][+-]?[0-9]+)?", cleaned) or re.fullmatch(
        r"[+-]?[0-9]+[eE][+-]?[0-9]+", cleaned
    ):
        return float(cleaned)
    raise ValueError(f"Unsupported TOML value: {raw!r}")


def _parse_toml_key(raw: str) -> str:
    raw = raw.strip()
    if (raw.startswith('"') and raw.endswith('"')) or (raw.startswith("'") and raw.endswith("'")):
        return _parse_toml_string(raw)
    if not re.fullmatch(r"[A-Za-z0-9_-]+", raw):
        raise ValueError(f"Invalid TOML bare key: {raw!r}")
    return raw


def _parse_toml_fallback(text: str) -> dict[str, Any]:
    root: dict[str, Any] = {}
    current = root
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    idx = 0
    total = len(lines)
    while idx < total:
        line = _strip_toml_comment(lines[idx]).strip()
        idx += 1
        if not line:
            continue
        if line.startswith("[") and line.endswith("]") and not line.startswith("[["):
            section_path = [_parse_toml_key(part) for part in line[1:-1].split(".")]
            target = root
            for key in section_path:
                nxt = target.setdefault(key, {})
                if not isinstance(nxt, dict):
                    raise ValueError(f"Section conflict at {key!r}")
                target = nxt
            current = target
            continue
        if "=" not in line:
            raise ValueError(f"Invalid TOML line: {line!r}")
        raw_key, raw_val = line.split("=", 1)
        key_parts = [_parse_toml_key(p) for p in raw_key.strip().split(".")]
        val_str = raw_val.strip()
        # Support multi-line arrays
        while val_str.startswith("[") and not val_str.endswith("]") and idx < total:
            nxt_line = _strip_toml_comment(lines[idx]).strip()
            idx += 1
            if nxt_line:
                val_str = f"{val_str} {nxt_line}"
        target = current
        for k in key_parts[:-1]:
            nxt = target.setdefault(k, {})
            if not isinstance(nxt, dict):
                raise ValueError(f"Key conflict at {k!r}")
            target = nxt
        target[key_parts[-1]] = _parse_toml_value(val_str)
    return root


def load_toml_text(text: str) -> dict[str, Any]:
    """Parse TOML text using stdlib tomllib (3.11+) or built-in fallback (3.9+)."""
    if _stdlib_tomllib is not None:
        return _stdlib_tomllib.loads(text)
    return _parse_toml_fallback(text)


def load_toml_file(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    return load_toml_text(path.read_text(encoding="utf-8"))


# ---------------------------------------------------------------------------
# Typed configuration dataclasses
# ---------------------------------------------------------------------------

def default_build_jobs() -> int:
    """Scale build parallelism to Apple Silicon core count: 10 on >=12 cores, 4 on <=8 cores."""
    ncpu: int | None = None
    try:
        out = subprocess.check_output(
            ["/usr/sbin/sysctl", "-n", "hw.ncpu"],
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        ncpu = int(out)
    except Exception:
        ncpu = os.cpu_count()
    if ncpu is not None and ncpu >= 12:
        return 10
    return 4


def detect_native_debug_marker(repo_root: Path) -> bool:
    """Mirror Scripts/build-common.sh: preserve native debug backend when marker is present."""
    marker = repo_root / ".build" / ".buildSystem_debug"
    try:
        if marker.is_file():
            first_line = marker.read_text(encoding="utf-8").splitlines()
            if first_line and first_line[0].strip() == "native":
                return True
    except OSError:
        pass
    return False


def _parse_bool(value: Any, *, default: bool = False) -> bool:
    if isinstance(value, bool):
        return value
    if isinstance(value, int):
        return value != 0
    if isinstance(value, str):
        low = value.strip().lower()
        if low in {"1", "true", "yes", "on"}:
            return True
        if low in {"0", "false", "no", "off", ""}:
            return False
    return default


def _parse_int(value: Any, *, default: int) -> int:
    if value is None or value == "":
        return default
    return int(value)


def _parse_float(value: Any, *, default: float) -> float:
    if value is None or value == "":
        return default
    return float(value)


@dataclass
class BuildConfig:
    profile: str = "fast"
    backend: str = "native"
    native_debug: bool = False
    jobs: int = field(default_factory=default_build_jobs)
    output_dir: str = "dist"
    bundle_models: bool = True
    strip: bool = True
    debug_info: str = "none"
    sign_identity: str = "-"
    codesign_timestamp: bool = False
    entitlements: str | None = None
    verify_sign_in_fast: bool = False
    load_limit: float = 12.0
    version: str | None = None
    build_number: str | None = None
    release_commit: str | None = None
    skip_changelog_check: bool = False
    models_cache_dir: str = "~/Library/Caches/Lutty/BuildModels"
    # Content-addressed Swift compile cache shared by every worktree (native debug builds only).
    compile_cache: bool = False
    compile_cache_dir: str = "~/Library/Caches/lutty-dev/compile-cache"
    # A build that finds the cache above this size starts a new one, and the old one goes when unused.
    # One build adds up to 1.3 GB, so with two build slots the total stays near 5 GB.
    compile_cache_generation_gb: float = 2.5


@dataclass(frozen=True)
class ReleaseToolchain:
    clt: str
    compiler: str
    sdk_build: str


@dataclass
class ToolchainConfig:
    clt_path: str = "/Library/Developer/CommandLineTools"
    release_toolchains: tuple[ReleaseToolchain, ...] = (
        ReleaseToolchain("27.0", "swiftlang-6.4.0.34.1 clang-2100.3.34.1", "26A425"),
        ReleaseToolchain("27.2", "swiftlang-6.4.2.1.9 clang-2100.4.1.1", "26B118"),
    )


@dataclass
class ReleaseConfig:
    repo: str = "michaelburgess-d/lutty"
    shared_dir: str = "~/Shared/lutty"
    keep_releases: int = 3
    default_with_cli: bool = False


@dataclass
class TestConfig:
    default_tier: str = "fast"
    cli_default_tier: str = "smoke"
    cli_jobs: int = 4
    serial_tests: bool = False
    timeout_seconds: int = 300
    fast_limit_seconds: int = 0


@dataclass
class DevConfig:
    repo_root: Path
    build: BuildConfig = field(default_factory=BuildConfig)
    toolchain: ToolchainConfig = field(default_factory=ToolchainConfig)
    release: ReleaseConfig = field(default_factory=ReleaseConfig)
    test: TestConfig = field(default_factory=TestConfig)
    loaded_files: list[str] = field(default_factory=list)

    def resolve_output_dir(self, override: Path | str | None = None) -> Path:
        raw = str(override) if override is not None else self.build.output_dir
        path = Path(raw).expanduser()
        if not path.is_absolute():
            path = self.repo_root / path
        return path.resolve()

    def resolve_shared_dir(self, override: Path | str | None = None) -> Path:
        raw = str(override) if override is not None else self.release.shared_dir
        return Path(raw).expanduser().resolve()

    def resolve_models_cache_dir(self, override: Path | str | None = None) -> Path:
        raw = str(override) if override is not None else self.build.models_cache_dir
        return Path(raw).expanduser().resolve()


def _apply_toml_layer(cfg: DevConfig, data: Mapping[str, Any]) -> None:
    build = data.get("build")
    if isinstance(build, Mapping):
        if "profile" in build:
            cfg.build.profile = str(build["profile"])
        if "backend" in build:
            cfg.build.backend = str(build["backend"])
        if "native_debug" in build:
            cfg.build.native_debug = _parse_bool(build["native_debug"], default=cfg.build.native_debug)
        if "jobs" in build:
            cfg.build.jobs = _parse_int(build["jobs"], default=cfg.build.jobs)
        if "output_dir" in build:
            cfg.build.output_dir = str(build["output_dir"])
        if "bundle_models" in build:
            cfg.build.bundle_models = _parse_bool(build["bundle_models"], default=cfg.build.bundle_models)
        if "strip" in build:
            cfg.build.strip = _parse_bool(build["strip"], default=cfg.build.strip)
        if "debug_info" in build:
            cfg.build.debug_info = str(build["debug_info"])
        if "sign_identity" in build:
            cfg.build.sign_identity = str(build["sign_identity"])
        if "codesign_timestamp" in build:
            cfg.build.codesign_timestamp = _parse_bool(
                build["codesign_timestamp"], default=cfg.build.codesign_timestamp
            )
        if "entitlements" in build and build["entitlements"]:
            cfg.build.entitlements = str(build["entitlements"])
        if "verify_sign_in_fast" in build:
            cfg.build.verify_sign_in_fast = _parse_bool(
                build["verify_sign_in_fast"], default=cfg.build.verify_sign_in_fast
            )
        if "load_limit" in build:
            cfg.build.load_limit = _parse_float(build["load_limit"], default=cfg.build.load_limit)
        if "models_cache_dir" in build:
            cfg.build.models_cache_dir = str(build["models_cache_dir"])
        if "compile_cache" in build:
            cfg.build.compile_cache = _parse_bool(build["compile_cache"], default=cfg.build.compile_cache)
        if "compile_cache_dir" in build:
            cfg.build.compile_cache_dir = str(build["compile_cache_dir"])
        if "compile_cache_generation_gb" in build:
            cfg.build.compile_cache_generation_gb = _parse_float(
                build["compile_cache_generation_gb"], default=cfg.build.compile_cache_generation_gb
            )

    tc = data.get("toolchain")
    if isinstance(tc, Mapping):
        if "clt_path" in tc:
            cfg.toolchain.clt_path = str(tc["clt_path"])
        if "release_toolchains" in tc:
            cfg.toolchain.release_toolchains = tuple(
                ReleaseToolchain(str(item["clt"]), str(item["compiler"]), str(item["sdk_build"]))
                for item in tc["release_toolchains"]
            )

    rel = data.get("release")
    if isinstance(rel, Mapping):
        if "repo" in rel:
            cfg.release.repo = str(rel["repo"])
        if "shared_dir" in rel:
            cfg.release.shared_dir = str(rel["shared_dir"])
        if "keep_releases" in rel:
            cfg.release.keep_releases = _parse_int(rel["keep_releases"], default=cfg.release.keep_releases)
        if "default_with_cli" in rel:
            cfg.release.default_with_cli = _parse_bool(
                rel["default_with_cli"], default=cfg.release.default_with_cli
            )

    tst = data.get("test")
    if isinstance(tst, Mapping):
        if "default_tier" in tst:
            cfg.test.default_tier = str(tst["default_tier"])
        if "cli_default_tier" in tst:
            cfg.test.cli_default_tier = str(tst["cli_default_tier"])
        if "cli_jobs" in tst:
            cfg.test.cli_jobs = _parse_int(tst["cli_jobs"], default=cfg.test.cli_jobs)
        if "serial_tests" in tst:
            cfg.test.serial_tests = _parse_bool(tst["serial_tests"], default=cfg.test.serial_tests)
        if "timeout_seconds" in tst:
            cfg.test.timeout_seconds = _parse_int(tst["timeout_seconds"], default=cfg.test.timeout_seconds)
        if "fast_limit_seconds" in tst:
            cfg.test.fast_limit_seconds = _parse_int(tst["fast_limit_seconds"], default=cfg.test.fast_limit_seconds)


def _apply_env_layer(cfg: DevConfig, env: Mapping[str, str], repo_root: Path) -> None:
    if "LUTTY_BUILD_JOBS" in env and env["LUTTY_BUILD_JOBS"].strip():
        cfg.build.jobs = int(env["LUTTY_BUILD_JOBS"].strip())
    if "LUTTY_BUNDLE_MODELS" in env:
        raw = env["LUTTY_BUNDLE_MODELS"].strip()
        if raw not in {"0", "1", "true", "false", "True", "False"}:
            raise ValueError("Set LUTTY_BUNDLE_MODELS to 0 or 1.")
        cfg.build.bundle_models = _parse_bool(raw, default=cfg.build.bundle_models)
    if "LUTTY_CODESIGN_IDENTITY" in env and env["LUTTY_CODESIGN_IDENTITY"]:
        cfg.build.sign_identity = env["LUTTY_CODESIGN_IDENTITY"]
    if "LUTTY_CODESIGN_TIMESTAMP" in env:
        cfg.build.codesign_timestamp = _parse_bool(env["LUTTY_CODESIGN_TIMESTAMP"], default=False)
    if "LUTTY_ENTITLEMENTS" in env and env["LUTTY_ENTITLEMENTS"]:
        cfg.build.entitlements = env["LUTTY_ENTITLEMENTS"]
    if "LUTTY_VERSION" in env and env["LUTTY_VERSION"]:
        cfg.build.version = env["LUTTY_VERSION"]
    if "LUTTY_BUILD_NUMBER" in env and env["LUTTY_BUILD_NUMBER"]:
        cfg.build.build_number = env["LUTTY_BUILD_NUMBER"]
    if "LUTTY_OUTPUT_DIR" in env and env["LUTTY_OUTPUT_DIR"]:
        cfg.build.output_dir = env["LUTTY_OUTPUT_DIR"]
    if "LUTTY_RELEASE_COMMIT" in env and env["LUTTY_RELEASE_COMMIT"]:
        cfg.build.release_commit = env["LUTTY_RELEASE_COMMIT"]
    if "LUTTY_SKIP_CHANGELOG_CHECK" in env:
        cfg.build.skip_changelog_check = _parse_bool(env["LUTTY_SKIP_CHANGELOG_CHECK"], default=False)
    if "LUTTY_BUILD_MODELS_CACHE" in env and env["LUTTY_BUILD_MODELS_CACHE"]:
        cfg.build.models_cache_dir = env["LUTTY_BUILD_MODELS_CACHE"]
    if "LUTTY_COMPILE_CACHE" in env:
        cfg.build.compile_cache = _parse_bool(env["LUTTY_COMPILE_CACHE"], default=cfg.build.compile_cache)
    if "LUTTY_COMPILE_CACHE_DIR" in env and env["LUTTY_COMPILE_CACHE_DIR"]:
        cfg.build.compile_cache_dir = env["LUTTY_COMPILE_CACHE_DIR"]
    if "LUTTY_COMPILE_CACHE_GENERATION_GB" in env and env["LUTTY_COMPILE_CACHE_GENERATION_GB"]:
        cfg.build.compile_cache_generation_gb = float(env["LUTTY_COMPILE_CACHE_GENERATION_GB"])
    if "LUTTY_SHARED_DIR" in env and env["LUTTY_SHARED_DIR"]:
        cfg.release.shared_dir = env["LUTTY_SHARED_DIR"]
    if "LUTTY_LOAD_LIMIT" in env and env["LUTTY_LOAD_LIMIT"]:
        cfg.build.load_limit = float(env["LUTTY_LOAD_LIMIT"])
    if "LUTTY_SERIAL_TESTS" in env:
        cfg.test.serial_tests = _parse_bool(env["LUTTY_SERIAL_TESTS"], default=cfg.test.serial_tests)

    # LUTTY_NATIVE_DEBUG: explicit env always wins; otherwise inspect .build/.buildSystem_debug marker.
    if "LUTTY_NATIVE_DEBUG" in env:
        cfg.build.native_debug = _parse_bool(env["LUTTY_NATIVE_DEBUG"], default=False)
        cfg.build.backend = "native" if cfg.build.native_debug else "swiftbuild"
    elif detect_native_debug_marker(repo_root):
        cfg.build.native_debug = True


def _apply_cli_overrides(cfg: DevConfig, overrides: Mapping[str, Any] | None) -> None:
    if not overrides:
        return
    mapping_build = (
        "profile",
        "backend",
        "native_debug",
        "jobs",
        "output_dir",
        "bundle_models",
        "strip",
        "debug_info",
        "sign_identity",
        "codesign_timestamp",
        "entitlements",
        "verify_sign_in_fast",
        "load_limit",
        "version",
        "build_number",
        "release_commit",
        "skip_changelog_check",
        "models_cache_dir",
    )
    for key in mapping_build:
        if key in overrides and overrides[key] is not None:
            setattr(cfg.build, key, overrides[key])

    if "shared_dir" in overrides and overrides["shared_dir"] is not None:
        cfg.release.shared_dir = str(overrides["shared_dir"])
    if "repo" in overrides and overrides["repo"] is not None:
        cfg.release.repo = str(overrides["repo"])
    if "keep_releases" in overrides and overrides["keep_releases"] is not None:
        cfg.release.keep_releases = int(overrides["keep_releases"])
    if "serial_tests" in overrides and overrides["serial_tests"] is not None:
        cfg.test.serial_tests = bool(overrides["serial_tests"])
    if "timeout_seconds" in overrides and overrides["timeout_seconds"] is not None:
        cfg.test.timeout_seconds = int(overrides["timeout_seconds"])
    if "cli_jobs" in overrides and overrides["cli_jobs"] is not None:
        cfg.test.cli_jobs = int(overrides["cli_jobs"])


def load_config(
    repo_root: Path,
    *,
    env: Mapping[str, str] | None = None,
    cli_overrides: Mapping[str, Any] | None = None,
) -> DevConfig:
    """Load layered configuration: defaults -> lutty-dev.toml -> .lutty-dev.local.toml -> env -> CLI."""
    root = repo_root.resolve()
    cfg = DevConfig(repo_root=root)

    for rel_name in ("Scripts/lutty-dev.toml", "lutty-dev.toml", ".lutty-dev.local.toml"):
        path = root / rel_name
        if path.is_file():
            data = load_toml_file(path)
            _apply_toml_layer(cfg, data)
            cfg.loaded_files.append(str(path))

    effective_env = os.environ if env is None else env
    _apply_env_layer(cfg, effective_env, root)
    _apply_cli_overrides(cfg, cli_overrides)
    return cfg


def resolve_changelog_path(repo_root: Path) -> Path:
    """Resolve Lutty's CHANGELOG.md (`Docs/CHANGELOG.md` preferred, falling back to root `CHANGELOG.md`)."""
    docs_path = repo_root / "Docs" / "CHANGELOG.md"
    if docs_path.is_file():
        return docs_path
    return repo_root / "CHANGELOG.md"


def latest_changelog_release_version(repo_root: Path) -> str | None:
    """Return the newest semver release heading in CHANGELOG.md (without `v`), or None."""
    changelog = resolve_changelog_path(repo_root)
    if changelog.is_file():
        text = changelog.read_text(encoding="utf-8")
        for line in text.splitlines():
            if line.startswith("## ") and not line.startswith("### "):
                head = line[3:].strip()
                for sep in (" — ", " – ", " - "):
                    if sep in head:
                        head = head.split(sep, 1)[0].strip()
                if head.lower().startswith("v") and len(head) >= 2 and head[1].isdigit():
                    head = head[1:]
                if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?", head):
                    return head
    return None


def latest_changelog_dev_version(repo_root: Path) -> str:
    """Derive a sensible semver `-dev` version from the top CHANGELOG.md heading."""
    head = latest_changelog_release_version(repo_root)
    if head is None:
        return "0.1.0-dev"
    if "-" in head:
        return f"{head}.dev"
    return f"{head}-dev"


def default_git_build_number(repo_root: Path, fallback: str = "2") -> str:
    """Return `git rev-list --count HEAD` as a positive integer string, or fallback."""
    try:
        out = subprocess.check_output(
            ["git", "rev-list", "--count", "HEAD"],
            cwd=str(repo_root),
            stderr=subprocess.DEVNULL,
            text=True,
        ).strip()
        if re.fullmatch(r"[1-9][0-9]*", out):
            return out
    except Exception:
        pass
    return fallback
