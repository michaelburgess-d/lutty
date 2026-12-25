"""Unified SwiftPM driver, dynamic `Package.swift` parser, and `--changed` affected-target graph."""

from __future__ import annotations

import os
import re
import subprocess
from dataclasses import dataclass, field
from pathlib import Path
from typing import Iterable, Mapping, Sequence

from .compile_cache import CompileCache, compile_cache_flags
from .config import DevConfig
from .lock import BoundedResult, BuildLock, run_bounded, wait_for_load
from .toolchain import (
    clt_path,
    frameworks_dir,
    pin_release_env,
    testing_plugins_dir,
    verify_native_debug_toolchain,
    verify_release_toolchain,
)


# ---------------------------------------------------------------------------
# Dynamic Package.swift parser (single source of truth for all targets)
# ---------------------------------------------------------------------------

def _strip_swift_comments(src: str) -> str:
    out: list[str] = []
    i = 0
    n = len(src)
    while i < n:
        ch = src[i]
        if ch == '"':
            if src[i : i + 3] == '"""':
                end = src.find('"""', i + 3)
                if end == -1:
                    out.append(src[i:])
                    break
                out.append(src[i : end + 3])
                i = end + 3
            else:
                j = i + 1
                while j < n:
                    if src[j] == "\\":
                        j += 2
                    elif src[j] == '"':
                        j += 1
                        break
                    else:
                        j += 1
                out.append(src[i:j])
                i = j
        elif src[i : i + 2] == "//":
            nl = src.find("\n", i)
            if nl == -1:
                break
            out.append("\n")
            i = nl + 1
        elif src[i : i + 2] == "/*":
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if src[j : j + 2] == "/*":
                    depth += 1
                    j += 2
                elif src[j : j + 2] == "*/":
                    depth -= 1
                    j += 2
                else:
                    j += 1
            i = j
        else:
            out.append(ch)
            i += 1
    return "".join(out)


def _find_matching(src: str, open_idx: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    i = open_idx
    n = len(src)
    while i < n:
        ch = src[i]
        if ch == '"':
            if src[i : i + 3] == '"""':
                end = src.find('"""', i + 3)
                if end == -1:
                    raise ValueError("Unterminated multiline string in Package.swift")
                i = end + 3
                continue
            j = i + 1
            while j < n:
                if src[j] == "\\":
                    j += 2
                elif src[j] == '"':
                    j += 1
                    break
                else:
                    j += 1
            i = j
            continue
        if ch == open_ch:
            depth += 1
        elif ch == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError(f"Unmatched {open_ch!r} in Package.swift at index {open_idx}")


def _split_top_level(body: str) -> list[str]:
    items: list[str] = []
    buf: list[str] = []
    dp = db = dc = 0
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if ch == '"':
            if body[i : i + 3] == '"""':
                end = body.find('"""', i + 3)
                if end == -1:
                    buf.append(body[i:])
                    break
                buf.append(body[i : end + 3])
                i = end + 3
                continue
            j = i + 1
            while j < n:
                if body[j] == "\\":
                    j += 2
                elif body[j] == '"':
                    j += 1
                    break
                else:
                    j += 1
            buf.append(body[i:j])
            i = j
            continue
        if ch == "(":
            dp += 1
        elif ch == ")":
            dp -= 1
        elif ch == "[":
            db += 1
        elif ch == "]":
            db -= 1
        elif ch == "{":
            dc += 1
        elif ch == "}":
            dc -= 1
        elif ch == "," and dp == 0 and db == 0 and dc == 0:
            item = "".join(buf).strip()
            if item:
                items.append(item)
            buf = []
            i += 1
            continue
        buf.append(ch)
        i += 1
    tail = "".join(buf).strip()
    if tail:
        items.append(tail)
    return items


def _extract_string(expr: str) -> str | None:
    expr = expr.strip()
    if expr.startswith('"') and expr.endswith('"') and len(expr) >= 2:
        return expr[1:-1]
    return None


def _extract_string_array(expr: str) -> list[str]:
    expr = expr.strip()
    if not expr.startswith("["):
        return []
    end = _find_matching(expr, 0, "[", "]")
    result: list[str] = []
    for item in _split_top_level(expr[1:end]):
        s = _extract_string(item)
        if s is not None:
            result.append(s)
        else:
            m = re.search(r'name\s*:\s*"([^"]+)"', item)
            if m:
                result.append(m.group(1))
    return result


def _parse_labeled_args(body: str) -> dict[str, str]:
    args: dict[str, str] = {}
    for entry in _split_top_level(body):
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$", entry, re.DOTALL)
        if m:
            args[m.group(1)] = m.group(2).strip()
    return args


@dataclass(frozen=True)
class ProductSpec:
    name: str
    kind: str  # "executable" or "library"
    targets: tuple[str, ...]


@dataclass(frozen=True)
class TargetSpec:
    name: str
    kind: str  # "target", "executableTarget", "testTarget"
    dependencies: tuple[str, ...]
    source_path: str  # repo-relative path e.g. "Sources/LuttyCore" or "Tests/LuttyTestSupport"

    @property
    def is_test(self) -> bool:
        return self.kind == "testTarget"

    @property
    def is_test_support(self) -> bool:
        return self.source_path.startswith("Tests/") and not self.is_test


@dataclass(frozen=True)
class AffectedGraph:
    directly_changed_targets: tuple[str, ...]
    affected_targets: tuple[str, ...]
    affected_test_targets: tuple[str, ...]
    affected_products: tuple[str, ...]
    manifest_changed: bool = False


@dataclass
class PackageGraph:
    products: dict[str, ProductSpec] = field(default_factory=dict)
    targets: dict[str, TargetSpec] = field(default_factory=dict)

    @property
    def target_order(self) -> tuple[str, ...]:
        return tuple(self.targets.keys())

    @property
    def source_targets(self) -> tuple[str, ...]:
        return tuple(
            name for name, spec in self.targets.items() if not spec.is_test and not spec.is_test_support
        )

    @property
    def test_targets(self) -> tuple[str, ...]:
        return tuple(name for name, spec in self.targets.items() if spec.is_test)

    def reverse_adjacency(self) -> dict[str, list[str]]:
        rev: dict[str, list[str]] = {name: [] for name in self.targets}
        for name, spec in self.targets.items():
            for dep in spec.dependencies:
                if dep in rev:
                    rev[dep].append(name)
        return rev

    def resolve_target_or_product(self, name: str) -> tuple[str, str]:
        """Resolve a CLI target/product name or short alias.

        Returns `(kind, resolved_name)` where kind is `"product"`, `"target"`, `"all"`, or `"tests"`.
        """
        raw = name.strip()
        low = raw.lower()
        if low == "all":
            return ("all", "all")
        if low == "tests":
            return ("tests", "tests")
        if raw in self.products:
            return ("product", raw)
        if raw in self.targets:
            return ("target", raw)

        # Common short aliases
        alias_map: dict[str, tuple[str, str]] = {
            "cli": ("product", "lutty-cli"),
            "lutty-cli": ("product", "lutty-cli"),
            "lutty": ("product", "Lutty"),
            "app": ("target", "LuttyApp"),
            "core-tests": ("target", "LuttyCoreTests"),
        }
        if low in alias_map:
            kind, target = alias_map[low]
            if (kind == "product" and target in self.products) or (kind == "target" and target in self.targets):
                return (kind, target)

        # Case-insensitive or Lutty-prefix-stripped matching across all dynamic Package.swift targets
        normalized = low.replace("-", "").replace("_", "")
        for prod_name in self.products:
            if prod_name.lower().replace("-", "").replace("_", "") == normalized:
                return ("product", prod_name)
        for tgt_name in self.targets:
            tgt_norm = tgt_name.lower()
            if tgt_norm == normalized:
                return ("target", tgt_name)
            if tgt_norm.startswith("lutty") and tgt_norm[5:] == normalized:
                return ("target", tgt_name)

        valid_targets = ", ".join(self.target_order)
        raise ValueError(f"Unknown target or product {name!r}. Known targets: {valid_targets}")

    def affected_targets(self, changed_files: Iterable[str]) -> AffectedGraph:
        """Compute transitive reverse-dependency closure from changed repo-relative file paths."""
        manifest_changed = False
        direct: set[str] = set()

        # Match longest source_path prefix first
        sorted_specs = sorted(
            self.targets.values(),
            key=lambda spec: len(spec.source_path),
            reverse=True,
        )

        for raw_path in changed_files:
            rel = raw_path.strip().replace("\\", "/")
            while rel.startswith("./"):
                rel = rel[2:]
            if not rel:
                continue
            if rel in {"Package.swift", "Package.resolved"}:
                manifest_changed = True
                continue
            for spec in sorted_specs:
                prefix = spec.source_path.rstrip("/") + "/"
                if rel.startswith(prefix) or rel == spec.source_path:
                    direct.add(spec.name)
                    break

        if manifest_changed:
            all_targets = tuple(self.targets.keys())
            all_tests = self.test_targets
            all_products = tuple(self.products.keys())
            return AffectedGraph(
                directly_changed_targets=all_targets,
                affected_targets=all_targets,
                affected_test_targets=all_tests,
                affected_products=all_products,
                manifest_changed=True,
            )

        rev = self.reverse_adjacency()
        visited: set[str] = set(direct)
        stack = list(direct)
        while stack:
            cur = stack.pop()
            for dependent in rev.get(cur, ()):
                if dependent not in visited:
                    visited.add(dependent)
                    stack.append(dependent)

        ordered_direct = tuple(n for n in self.targets if n in direct)
        ordered_affected = tuple(n for n in self.targets if n in visited)
        ordered_tests = tuple(
            n for n in self.test_targets if n in visited
        )
        affected_products = tuple(
            pname
            for pname, pspec in self.products.items()
            if any(t in visited for t in pspec.targets)
        )
        return AffectedGraph(
            directly_changed_targets=ordered_direct,
            affected_targets=ordered_affected,
            affected_test_targets=ordered_tests,
            affected_products=affected_products,
            manifest_changed=False,
        )


def parse_package_manifest(repo_root: Path) -> PackageGraph:
    """Dynamically parse `Package.swift` into products, targets, and dependency edges."""
    manifest = repo_root / "Package.swift"
    if not manifest.is_file():
        raise FileNotFoundError(f"Package.swift not found at {manifest}")
    clean = _strip_swift_comments(manifest.read_text(encoding="utf-8"))
    graph = PackageGraph()

    pkg_match = re.search(r"\bPackage\s*\(", clean)
    if not pkg_match:
        raise ValueError(f"Could not locate Package(...) declaration in {manifest}")
    pkg_open = pkg_match.end() - 1
    pkg_close = _find_matching(clean, pkg_open, "(", ")")
    pkg_args = _parse_labeled_args(clean[pkg_open + 1 : pkg_close])

    # Parse top-level products: [...]
    products_expr = pkg_args.get("products", "").strip()
    if products_expr.startswith("["):
        end = _find_matching(products_expr, 0, "[", "]")
        for entry in _split_top_level(products_expr[1:end]):
            m = re.match(r"^\.(executable|library)\s*\(", entry)
            if not m:
                continue
            kind = m.group(1)
            open_idx = entry.find("(")
            close_idx = _find_matching(entry, open_idx, "(", ")")
            args = _parse_labeled_args(entry[open_idx + 1 : close_idx])
            name = _extract_string(args.get("name", ""))
            targets = _extract_string_array(args.get("targets", ""))
            if name:
                graph.products[name] = ProductSpec(name=name, kind=kind, targets=tuple(targets))

    # Parse top-level targets: [...]
    targets_expr = pkg_args.get("targets", "").strip()
    if targets_expr.startswith("["):
        end = _find_matching(targets_expr, 0, "[", "]")
        for entry in _split_top_level(targets_expr[1:end]):
            m = re.match(r"^\.(target|executableTarget|testTarget)\s*\(", entry)
            if not m:
                continue
            kind = m.group(1)
            open_idx = entry.find("(")
            close_idx = _find_matching(entry, open_idx, "(", ")")
            args = _parse_labeled_args(entry[open_idx + 1 : close_idx])
            name = _extract_string(args.get("name", ""))
            if not name:
                continue
            deps = tuple(_extract_string_array(args.get("dependencies", "")))
            custom_path = _extract_string(args.get("path", ""))
            if custom_path:
                src_path = custom_path
            elif kind == "testTarget":
                src_path = f"Tests/{name}"
            else:
                src_path = f"Sources/{name}"
            graph.targets[name] = TargetSpec(
                name=name,
                kind=kind,
                dependencies=deps,
                source_path=src_path,
            )

    return graph


def git_changed_files(repo_root: Path, *, base_ref: str | None = None) -> list[str]:
    """Return repo-relative changed/untracked paths via git."""
    files: set[str] = set()
    if base_ref:
        out = subprocess.check_output(
            ["git", "diff", "--name-only", base_ref],
            cwd=str(repo_root),
            text=True,
        )
        for line in out.splitlines():
            if line.strip():
                files.add(line.strip())
    else:
        out = subprocess.check_output(
            ["git", "status", "--porcelain", "--untracked-files=all"],
            cwd=str(repo_root),
            text=True,
        )
        for line in out.splitlines():
            if len(line) < 4:
                continue
            path_part = line[3:].strip()
            if " -> " in path_part:
                path_part = path_part.split(" -> ", 1)[1].strip()
            if path_part.startswith('"') and path_part.endswith('"'):
                path_part = path_part[1:-1]
            if path_part:
                files.add(path_part)
    return sorted(files)


# ---------------------------------------------------------------------------
# SwiftPM command construction, warning filter & deterministic bin-path lookup
# ---------------------------------------------------------------------------

def make_ld_warning_filter(config: DevConfig):
    """Drop ONLY the two benign CLT missing-platform-path ld warnings."""
    clt = str(clt_path(config))
    pattern = re.compile(
        rf"ld: warning: search path '{re.escape(clt)}/Developer/(Library/Frameworks|usr/lib)' not found\r?\n?$"
    )
    return lambda line: bool(pattern.search(line))


def _use_native_for_invocation(config: DevConfig, configuration: str, backend_override: str | None) -> bool:
    if backend_override is not None:
        return backend_override == "native"
    if configuration == "release":
        return config.build.backend == "native"
    return config.build.native_debug or config.build.backend == "native"


def build_swift_command(
    subcommand: str,
    extra_args: Sequence[str],
    config: DevConfig,
    *,
    configuration: str = "debug",
    backend: str | None = None,
    debug_info: str | None = None,
    arch: str | None = None,
) -> list[str]:
    """Build the full `/usr/bin/xcrun swift <subcommand> ...` argv list."""
    flags: list[str] = [
        "--jobs",
        str(config.build.jobs),
        "-Xswiftc",
        "-plugin-path",
        "-Xswiftc",
        str(testing_plugins_dir(config)),
    ]
    args = list(extra_args)

    use_native = _use_native_for_invocation(config, configuration, backend)
    if configuration == "release":
        if use_native:
            flags.extend(["--build-system", "native"])
        flags.extend(["-c", "release"])
        if arch:
            flags.extend(["--arch", arch])
        if debug_info:
            flags.extend(["-debug-info-format", debug_info])
    elif use_native and subcommand in {"build", "test"}:
        fw = str(frameworks_dir(config))
        flags.extend([
            "--build-system",
            "native",
            "-Xswiftc",
            "-F",
            "-Xswiftc",
            fw,
            "-Xlinker",
            "-rpath",
            "-Xlinker",
            fw,
        ])
        if config.build.compile_cache:
            flags.extend(compile_cache_flags(config))
        # Native SwiftPM links all test targets into LuttyPackageTests.
        i = 0
        while i + 1 < len(args):
            if subcommand == "build" and args[i] == "--target" and re.fullmatch(r"Lutty.*Tests", args[i + 1]):
                args[i] = "--product"
                args[i + 1] = "LuttyPackageTests"
                i += 2
                continue
            if subcommand == "test" and args[i] == "--test-product" and re.fullmatch(r"Lutty.*Tests", args[i + 1]):
                args[i + 1] = "LuttyPackageTests"
                i += 2
                continue
            i += 1

    return ["/usr/bin/xcrun", "swift", subcommand, *flags, *args]


def resolve_bin_path(
    repo_root: Path,
    config: DevConfig,
    *,
    configuration: str = "debug",
    backend: str | None = None,
    debug_info: str | None = None,
    arch: str | None = None,
    pin_release: bool = False,
    expected_product: str | None = None,
    allow_swiftpm_query: bool = True,
) -> Path:
    """Resolve SwiftPM's binary output directory deterministically without spawning SwiftPM when possible."""
    candidates = [
        repo_root / ".build" / "arm64-apple-macosx" / configuration,
        repo_root / ".build" / configuration,
    ]
    for candidate in candidates:
        if candidate.is_dir():
            if expected_product is None or (candidate / expected_product).is_file():
                return candidate.resolve()

    if not allow_swiftpm_query:
        return candidates[0]

    env = pin_release_env(config) if pin_release else dict(os.environ)
    env.pop("SWIFTPM_BUILD_DIR", None)
    extra: list[str] = ["--show-bin-path"]
    if expected_product:
        extra = ["--product", expected_product, "--show-bin-path"]
    cmd = build_swift_command(
        "build",
        extra,
        config,
        configuration=configuration,
        backend=backend,
        debug_info=debug_info,
        arch=arch,
    )
    res = run_bounded(
        cmd,
        cwd=repo_root,
        env=env,
        capture_output=True,
        check=True,
        stderr_line_drop=make_ld_warning_filter(config),
    )
    return Path(res.stdout.strip()).resolve()


def run_swift(
    subcommand: str,
    extra_args: Sequence[str],
    repo_root: Path,
    config: DevConfig,
    *,
    configuration: str = "debug",
    backend: str | None = None,
    debug_info: str | None = None,
    arch: str | None = None,
    pin_release: bool = False,
    env_extra: Mapping[str, str] | None = None,
    timeout: float | None = None,
    capture_output: bool = False,
    stdout_to_stderr: bool = False,
    check: bool = True,
    dry_run: bool = False,
    acquire_lock: bool = True,
    check_load: bool = True,
) -> BoundedResult:
    """Execute a locked, load-guarded, warning-filtered SwiftPM command."""
    use_native = _use_native_for_invocation(config, configuration, backend)
    if not dry_run:
        if pin_release:
            ok, msg, _ = verify_release_toolchain(config)
            if not ok:
                raise RuntimeError(msg)
        elif configuration == "debug" and use_native and subcommand in {"build", "test"}:
            ok, msg = verify_native_debug_toolchain(config)
            if not ok:
                raise RuntimeError(msg)

    cmd = build_swift_command(
        subcommand,
        extra_args,
        config,
        configuration=configuration,
        backend=backend,
        debug_info=debug_info,
        arch=arch,
    )
    if dry_run:
        return BoundedResult(returncode=0, stdout=" ".join(cmd), stderr="", elapsed_seconds=0.0)

    env = pin_release_env(config) if pin_release else dict(os.environ)
    env.pop("SWIFTPM_BUILD_DIR", None)
    if env_extra:
        env.update(env_extra)

    if check_load:
        wait_for_load(config.build.load_limit)

    def _exec() -> BoundedResult:
        return run_bounded(
            cmd,
            cwd=repo_root,
            env=env,
            timeout=timeout,
            capture_output=capture_output,
            stdout_to_stderr=stdout_to_stderr,
            check=check,
            stderr_line_drop=make_ld_warning_filter(config),
        )

    def _exec_with_cache() -> BoundedResult:
        if not (config.build.compile_cache and configuration == "debug" and use_native):
            return _exec()
        with CompileCache(config) as cache:
            try:
                result = _exec()
            except subprocess.CalledProcessError:
                if cache.replace_if_damaged():
                    return _exec()
                raise
            if result.returncode != 0 and cache.replace_if_damaged():
                return _exec()
            return result

    if acquire_lock:
        with BuildLock(repo_root):
            return _exec_with_cache()
    return _exec_with_cache()


def build_cli_binary(
    repo_root: Path,
    config: DevConfig,
    *,
    configuration: str = "debug",
    backend: str | None = None,
    dry_run: bool = False,
) -> Path:
    """Build `lutty-cli` (locked) and return its absolute executable path."""
    arch = "arm64" if configuration == "release" else None
    debug_info = config.build.debug_info if configuration == "release" else None

    if dry_run:
        bin_dir = resolve_bin_path(
            repo_root,
            config,
            configuration=configuration,
            backend=backend,
            debug_info=debug_info,
            arch=arch,
            expected_product="lutty-cli",
            allow_swiftpm_query=False,
        )
        return bin_dir / "lutty-cli"

    with BuildLock(repo_root):
        run_swift(
            "build",
            ["--product", "lutty-cli"],
            repo_root,
            config,
            configuration=configuration,
            backend=backend,
            debug_info=debug_info,
            arch=arch,
            stdout_to_stderr=True,
            acquire_lock=False,
        )
        bin_dir = resolve_bin_path(
            repo_root,
            config,
            configuration=configuration,
            backend=backend,
            debug_info=debug_info,
            arch=arch,
            expected_product="lutty-cli",
            allow_swiftpm_query=True,
        )
    binary = bin_dir / "lutty-cli"
    if not os.access(binary, os.X_OK):
        raise FileNotFoundError(f"Missing executable {binary}")
    return binary
