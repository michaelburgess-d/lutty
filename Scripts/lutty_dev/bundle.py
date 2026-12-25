"""Incremental in-place `Lutty.app` packager with content-hashed resource stamps and exact Info.plist."""

from __future__ import annotations

import hashlib
import os
import re
import shutil
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from xml.sax.saxutils import escape as xml_escape

from .artwork import sync_artwork
from .config import (
    DevConfig,
    default_git_build_number,
    latest_changelog_dev_version,
    latest_changelog_release_version,
    resolve_changelog_path,
)
from .lock import BuildLock, wait_for_load
from .models import sync_bundled_models
from .profiles import BuildProfile
from .swiftpm import resolve_bin_path, run_swift
from .toolchain import check_required_tools, detect_toolchain, verify_release_toolchain


SEMVER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$")
BUILD_NUMBER_RE = re.compile(r"^[1-9][0-9]*$")

BUNDLED_SAMPLE_FILES: tuple[str, ...] = (
    "Looks/Cool.cube",
    "Looks/Warm.cube",
    "Media/SLog3-Cine-MovingChart.mp4",
    "Extra/Lavender-Rec709.mp4",
    "Extra/Lavender-SLog3-Cine-Derived.mp4",
    "Extra/Lavender-Stereo-Demo.mp4",
    "Extra/Pacific-Arena-Cove-Stereo.mp4",
    "Extra/Sony-RX100V-Flower.ARW",
    "Extra/README.md",
)

SAMPLES_STAMP_FILENAME = ".samples-stamp"
RNNOISE_STAMP_FILENAME = ".rnnoise-stamp"


def validate_version(version: str) -> None:
    if not SEMVER_RE.fullmatch(version):
        raise ValueError(
            "Use a version such as 0.1.0 or 1.0.0-rc1 and a positive integer build number."
        )


def validate_build_number(build_number: str) -> None:
    if not BUILD_NUMBER_RE.fullmatch(build_number):
        raise ValueError(
            "Use a version such as 0.1.0 or 1.0.0-rc1 and a positive integer build number."
        )


def render_info_plist(version: str, build_number: str) -> str:
    """Render exact Info.plist XML matching `Scripts/build-app.sh` (incl. UTType declarations)."""
    v = xml_escape(version)
    b = xml_escape(build_number)
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n'
        '<plist version="1.0">\n'
        "<dict>\n"
        "    <key>CFBundleExecutable</key><string>Lutty</string>\n"
        "    <key>CFBundleIdentifier</key><string>com.michaelburgess-d.lutty</string>\n"
        "    <key>CFBundleName</key><string>Lutty</string>\n"
        "    <key>CFBundleIconFile</key><string>Lutty-Wordmark.icns</string>\n"
        "    <key>CFBundlePackageType</key><string>APPL</string>\n"
        f"    <key>CFBundleShortVersionString</key><string>{v}</string>\n"
        f"    <key>CFBundleVersion</key><string>{b}</string>\n"
        "    <key>LSMinimumSystemVersion</key><string>14.0</string>\n"
        "    <key>NSHighResolutionCapable</key><true/>\n"
        "    <key>NSPhotoLibraryAddUsageDescription</key><string>Save the files you choose from Lutty’s export queue as new items in Photos.</string>\n"
        "    <key>NSPhotoLibraryUsageDescription</key><string>Show your newest photos and clips on Lutty’s Camera page, copy the ones you choose, and save exports into a Photos album you name. Lutty never changes or deletes existing items.</string>\n"
        "    <key>NSCameraUsageDescription</key><string>Record camera video and preview your layout in Lutty’s Record tab.</string>\n"
        "    <key>NSMicrophoneUsageDescription</key><string>Record microphone audio in Lutty’s Record tab.</string>\n"
        "    <key>NSSpeechRecognitionUsageDescription</key><string>Transcribe speech on this Mac so you can edit a video from its transcript.</string>\n"
        "    <key>NSLocalNetworkUsageDescription</key><string>Receive the photos your camera sends over Wi-Fi.</string>\n"
        "    <key>NSRemovableVolumesUsageDescription</key><string>Use your camera over USB, and import photos and clips from its memory card.</string>\n"
        "    <key>CFBundleDocumentTypes</key>\n"
        "    <array>\n"
        "        <dict>\n"
        "            <key>CFBundleTypeName</key><string>Lutty Project</string>\n"
        "            <key>CFBundleTypeRole</key><string>Editor</string>\n"
        "            <key>LSHandlerRank</key><string>Owner</string>\n"
        "            <key>LSTypeIsPackage</key><true/>\n"
        "            <key>LSItemContentTypes</key>\n"
        "            <array>\n"
        "                <string>com.michaelburgess-d.lutty.project</string>\n"
        "            </array>\n"
        "        </dict>\n"
        "    </array>\n"
        "    <key>UTExportedTypeDeclarations</key>\n"
        "    <array>\n"
        "        <dict>\n"
        "            <key>UTTypeIdentifier</key><string>com.michaelburgess-d.lutty.project</string>\n"
        "            <key>UTTypeDescription</key><string>Lutty Project</string>\n"
        "            <key>UTTypeConformsTo</key>\n"
        "            <array>\n"
        "                <string>com.apple.package</string>\n"
        "                <string>public.directory</string>\n"
        "            </array>\n"
        "            <key>UTTypeTagSpecification</key>\n"
        "            <dict>\n"
        "                <key>public.filename-extension</key>\n"
        "                <array>\n"
        "                    <string>luttyproj</string>\n"
        "                </array>\n"
        "            </dict>\n"
        "        </dict>\n"
        "    </array>\n"
        "</dict>\n"
        "</plist>\n"
    )


@dataclass(frozen=True)
class SamplesSyncResult:
    stamp: str
    cache_hit: bool
    files_copied: int


def compute_samples_stamp(repo_root: Path, sample_files: tuple[str, ...] = BUNDLED_SAMPLE_FILES) -> str:
    h = hashlib.sha256()
    for rel in sample_files:
        src = repo_root / "Samples" / rel
        if not src.is_file():
            raise FileNotFoundError(f"Bundled sample file missing: {src}")
        st = src.stat()
        h.update(f"{rel}\0{st.st_size}\0{st.st_mtime_ns}\n".encode("utf-8"))
    return h.hexdigest()


def sync_samples(
    repo_root: Path,
    dest_samples_dir: Path,
    *,
    sample_files: tuple[str, ...] = BUNDLED_SAMPLE_FILES,
    use_cache: bool = True,
    write_stamp: bool = True,
    dry_run: bool = False,
) -> SamplesSyncResult:
    """Incrementally sync the 9 bundled `Samples/` files using `.samples-stamp`."""
    stamp = compute_samples_stamp(repo_root, sample_files)
    stamp_path = dest_samples_dir / SAMPLES_STAMP_FILENAME

    if use_cache and stamp_path.is_file() and stamp_path.read_text(encoding="utf-8").strip() == stamp:
        all_match = True
        for rel in sample_files:
            src = repo_root / "Samples" / rel
            dst = dest_samples_dir / rel
            if not dst.is_file() or dst.stat().st_size != src.stat().st_size:
                all_match = False
                break
        if all_match:
            return SamplesSyncResult(stamp=stamp, cache_hit=True, files_copied=0)

    if dry_run:
        return SamplesSyncResult(stamp=stamp, cache_hit=False, files_copied=len(sample_files))

    if not use_cache and dest_samples_dir.exists():
        shutil.rmtree(dest_samples_dir)

    copied = 0
    for rel in sample_files:
        src = repo_root / "Samples" / rel
        dst = dest_samples_dir / rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        src_st = src.stat()
        if use_cache and dst.is_file():
            dst_st = dst.stat()
            if dst_st.st_size == src_st.st_size and dst_st.st_mtime_ns == src_st.st_mtime_ns:
                continue
        shutil.copy2(src, dst)
        os.chmod(dst, 0o644)
        copied += 1

    if write_stamp:
        dest_samples_dir.mkdir(parents=True, exist_ok=True)
        stamp_path.write_text(f"{stamp}\n", encoding="utf-8")
        os.chmod(stamp_path, 0o644)
    elif stamp_path.exists():
        stamp_path.unlink()

    return SamplesSyncResult(stamp=stamp, cache_hit=False, files_copied=copied)


def _rnnoise_resources_dir(bundle_dir: Path) -> Path:
    res = bundle_dir / "Contents" / "Resources"
    if (res / "rnnoise-model.lzfse").is_file():
        return res
    return bundle_dir


def _sync_rnnoise_bundle(
    src_bundle: Path,
    dst_bundle: Path,
    *,
    use_cache: bool,
    write_stamp: bool,
) -> bool:
    """Copy `Lutty_CRNNoise.bundle`, returning True on stamp cache hit."""
    src_res = _rnnoise_resources_dir(src_bundle)
    h = hashlib.sha256()
    for fname in ("rnnoise-model.lzfse", "COPYING"):
        p = src_res / fname
        if p.is_file():
            st = p.stat()
            h.update(f"{fname}\0{st.st_size}\0{st.st_mtime_ns}\n".encode("utf-8"))
    stamp = h.hexdigest()
    stamp_file = dst_bundle / RNNOISE_STAMP_FILENAME

    if use_cache and dst_bundle.is_dir() and stamp_file.is_file():
        if stamp_file.read_text(encoding="utf-8").strip() == stamp:
            return True

    if dst_bundle.exists():
        shutil.rmtree(dst_bundle)
    subprocess.run(["/usr/bin/ditto", str(src_bundle), str(dst_bundle)], check=True)
    if write_stamp:
        stamp_file.write_text(f"{stamp}\n", encoding="utf-8")
        os.chmod(stamp_file, 0o644)
    elif stamp_file.exists():
        stamp_file.unlink()
    return False


def _release_cache_entry(
    repo_root: Path,
    config: DevConfig,
    binaries_dir: Path,
    products: tuple[str, ...],
    release_commit: str | None,
) -> str | None:
    """Preserve `Scripts/build-app.sh` verified binary reuse for identical clean commits."""
    if not release_commit:
        return None
    try:
        head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=str(repo_root), text=True
        ).strip()
        if head != release_commit:
            return None
        changes = subprocess.check_output(
            [
                "git",
                "--no-optional-locks",
                "status",
                "--porcelain",
                "--ignored",
                "--untracked-files=all",
                "--",
                "Package*.swift",
                "Package.resolved",
                "Sources",
            ],
            cwd=str(repo_root),
            text=True,
        ).strip()
        if changes:
            return None
    except Exception:
        return None

    for prod in products:
        if not os.access(binaries_dir / prod, os.X_OK):
            return None

    model_bundle = binaries_dir / "Lutty_CRNNoise.bundle"
    model_res = _rnnoise_resources_dir(model_bundle)
    hash_targets = [binaries_dir / prod for prod in products] + [
        model_res / "rnnoise-model.lzfse",
        model_res / "COPYING",
    ]
    if not all(p.is_file() for p in hash_targets):
        return None

    shasum_out = subprocess.check_output(
        ["/usr/bin/shasum", "-a", "256", *[str(p) for p in hash_targets]],
        text=True,
    )
    # Key on the toolchain in use: more than one is approved for releases.
    toolchain = detect_toolchain(config, pinned=True)
    header = "\n".join([
        release_commit,
        toolchain.swift_version,
        toolchain.sdk_build,
        ",".join(products),
        str(config.build.jobs),
    ])
    return f"{header}\n{shasum_out}"


def run_changelog_check(
    repo_root: Path,
    *,
    version: str | None = None,
    app_path: Path | None = None,
    changelog_path: Path | None = None,
) -> tuple[bool, list[str], str]:
    """Call `lutty_dev.checks.check_changelog` with a safe fallback to `check_release_changelog.py`."""
    try:
        from .checks import check_changelog  # type: ignore[attr-defined]

        return check_changelog(
            repo_root,
            version=version,
            app_path=app_path,
            changelog_path=changelog_path,
        )
    except (ImportError, AttributeError):
        # Fallback if checks subpackage is unavailable
        import importlib.util

        cl_path = changelog_path or resolve_changelog_path(repo_root)
        legacy = repo_root / "Scripts" / "check_release_changelog.py"
        if not legacy.is_file():
            return False, [], f"Changelog checker not available and {legacy} missing."
        spec = importlib.util.spec_from_file_location("_legacy_changelog", legacy)
        assert spec is not None and spec.loader is not None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        ver = version
        if not ver and app_path is not None:
            ver = mod.read_app_short_version(app_path)
        if not ver:
            return False, [], "No version provided for changelog check."
        ok, msg = mod.check_version_in_changelog(ver, cl_path)
        bullets: list[str] = []
        if ok:
            releases = mod.parse_changelog_releases(cl_path.read_text(encoding="utf-8"))
            bullets = releases.get(mod.normalize_version(ver), [])
        return ok, bullets, msg


@dataclass
class BundleResult:
    app_path: Path
    output_dir: Path
    cli_path: Path | None
    models_bundle_path: Path | None
    crnnoise_bundle_path: Path
    version: str
    build_number: str
    profile: str
    artwork_cache_hit: bool
    samples_cache_hit: bool
    models_cache_hit: bool
    reused_binaries: bool
    elapsed_seconds: float

    def to_dict(self) -> dict[str, Any]:
        return {
            "appPath": str(self.app_path),
            "outputDir": str(self.output_dir),
            "cliPath": str(self.cli_path) if self.cli_path else None,
            "modelsBundlePath": str(self.models_bundle_path) if self.models_bundle_path else None,
            "crnnoiseBundlePath": str(self.crnnoise_bundle_path),
            "version": self.version,
            "buildNumber": self.build_number,
            "profile": self.profile,
            "artworkCacheHit": self.artwork_cache_hit,
            "samplesCacheHit": self.samples_cache_hit,
            "modelsCacheHit": self.models_cache_hit,
            "reusedBinaries": self.reused_binaries,
            "elapsedSeconds": round(self.elapsed_seconds, 3),
        }


def package_app(
    repo_root: Path,
    config: DevConfig,
    profile: BuildProfile,
    *,
    version: str | None = None,
    build_number: str | None = None,
    output_dir: Path | None = None,
    release_commit: str | None = None,
    skip_changelog_check: bool = False,
    dry_run: bool = False,
    open_app: bool = False,
) -> BundleResult:
    """Build and package `Lutty.app` (and optionally `lutty-cli` + `Lutty_Models.bundle`)."""
    start = time.monotonic()

    explicit_version = version or config.build.version
    resolved_version = explicit_version or latest_changelog_dev_version(repo_root)
    resolved_build_number = build_number or config.build.build_number or default_git_build_number(repo_root)
    validate_version(resolved_version)
    validate_build_number(resolved_build_number)

    out_dir = config.resolve_output_dir(output_dir)
    bundle_dir = out_dir / "Lutty.app"
    contents_dir = bundle_dir / "Contents"
    macos_dir = contents_dir / "MacOS"
    resources_dir = contents_dir / "Resources"

    # 1. Fail-fast tool & toolchain & changelog checks BEFORE compiling anything!
    required_tools = ("rsvg-convert", "iconutil", "codesign", "ditto", "plutil", "lipo")
    if profile.strip_symbols:
        required_tools = (*required_tools, "strip")
    if not dry_run:
        missing = check_required_tools(required_tools)
        if missing:
            if "rsvg-convert" in missing:
                raise RuntimeError("Install librsvg (rsvg-convert) to render the bundled SVG artwork.")
            raise RuntimeError(f"Missing required build tool(s): {', '.join(missing)}")

    if profile.pin_release_toolchain and not dry_run:
        ok, msg, _ = verify_release_toolchain(config)
        if not ok:
            raise RuntimeError(msg)

    if profile.check_changelog and not skip_changelog_check and not config.build.skip_changelog_check:
        # An auto-derived `<latest>-dev` version never has its own section, so
        # verify the newest release section it derives from instead.
        changelog_version = explicit_version or latest_changelog_release_version(repo_root) or resolved_version
        ok, _, msg = run_changelog_check(
            repo_root,
            version=changelog_version,
            changelog_path=resolve_changelog_path(repo_root),
        )
        if not ok:
            raise RuntimeError(msg)

    entitlements_path = config.build.entitlements
    if entitlements_path and not Path(entitlements_path).is_file():
        raise FileNotFoundError(f"Entitlements plist not found: {entitlements_path}")

    if dry_run:
        return BundleResult(
            app_path=bundle_dir,
            output_dir=out_dir,
            cli_path=(out_dir / "lutty-cli") if profile.include_cli else None,
            models_bundle_path=(out_dir / "Lutty_Models.bundle") if profile.copy_cli_models_bundle else None,
            crnnoise_bundle_path=resources_dir / "Lutty_CRNNoise.bundle",
            version=resolved_version,
            build_number=resolved_build_number,
            profile=profile.name,
            artwork_cache_hit=False,
            samples_cache_hit=False,
            models_cache_hit=False,
            reused_binaries=False,
            elapsed_seconds=time.monotonic() - start,
        )

    wait_for_load(config.build.load_limit)

    arch = "arm64" if profile.configuration == "release" else None
    debug_info = profile.debug_info if profile.configuration == "release" else None
    effective_commit = release_commit or config.build.release_commit
    reused_binaries = False

    with BuildLock(repo_root):
        binaries_dir = resolve_bin_path(
            repo_root,
            config,
            configuration=profile.configuration,
            backend=profile.backend,
            debug_info=debug_info,
            arch=arch,
            pin_release=profile.pin_release_toolchain,
            allow_swiftpm_query=True,
        )

        # Preserve verified release binary reuse when commit & sources are clean
        cache_record = repo_root / ".build" / "lutty-release-products"
        cache_entry = (
            _release_cache_entry(repo_root, config, binaries_dir, profile.products, effective_commit)
            if profile.configuration == "release"
            else None
        )
        if cache_entry and cache_record.is_file() and cache_record.read_text(encoding="utf-8") == cache_entry:
            reused_binaries = True
            print(f"[build] Reusing {', '.join(profile.products)} release binaries.", file=sys.stderr)
        else:
            for prod in profile.products:
                run_swift(
                    "build",
                    ["--product", prod],
                    repo_root,
                    config,
                    configuration=profile.configuration,
                    backend=profile.backend,
                    debug_info=debug_info,
                    arch=arch,
                    pin_release=profile.pin_release_toolchain,
                    acquire_lock=False,
                    check_load=False,
                )
            # Re-resolve in case .build was freshly created
            binaries_dir = resolve_bin_path(
                repo_root,
                config,
                configuration=profile.configuration,
                backend=profile.backend,
                debug_info=debug_info,
                arch=arch,
                pin_release=profile.pin_release_toolchain,
                expected_product=profile.products[0],
                allow_swiftpm_query=True,
            )
            new_entry = (
                _release_cache_entry(repo_root, config, binaries_dir, profile.products, effective_commit)
                if profile.configuration == "release"
                else None
            )
            if new_entry:
                cache_record.parent.mkdir(parents=True, exist_ok=True)
                cache_record.write_text(new_entry, encoding="utf-8")

        # Verify arm64-only executables for release builds
        if profile.configuration == "release":
            for prod in profile.products:
                exe = binaries_dir / prod
                archs = subprocess.check_output(["/usr/bin/lipo", "-archs", str(exe)], text=True).strip()
                if archs != "arm64":
                    raise RuntimeError(f"Expected an arm64-only executable at {exe} (got {archs!r})")

        # Clean stage when requested (e.g. release/github or --clean)
        if profile.clean_stage and bundle_dir.exists():
            shutil.rmtree(bundle_dir)

        macos_dir.mkdir(parents=True, exist_ok=True)
        resources_dir.mkdir(parents=True, exist_ok=True)

        # Install Lutty executable
        app_exe = macos_dir / "Lutty"
        shutil.copyfile(binaries_dir / "Lutty", app_exe)
        os.chmod(app_exe, 0o755)
        if profile.strip_symbols:
            subprocess.run(["/usr/bin/strip", "-x", str(app_exe)], check=True)

        # Optional lutty-cli executable & companion files
        cli_dest: Path | None = None
        if profile.include_cli:
            cli_dest = out_dir / "lutty-cli"
            shutil.copyfile(binaries_dir / "lutty-cli", cli_dest)
            os.chmod(cli_dest, 0o755)
            if profile.strip_symbols:
                subprocess.run(["/usr/bin/strip", "-x", str(cli_dest)], check=True)

        # Sync Lutty_CRNNoise.bundle
        src_rnnoise = binaries_dir / "Lutty_CRNNoise.bundle"
        app_rnnoise = resources_dir / "Lutty_CRNNoise.bundle"
        _sync_rnnoise_bundle(
            src_rnnoise,
            app_rnnoise,
            use_cache=profile.use_cache_stamps,
            write_stamp=profile.use_cache_stamps,
        )
        if profile.include_cli:
            _sync_rnnoise_bundle(
                src_rnnoise,
                out_dir / "Lutty_CRNNoise.bundle",
                use_cache=profile.use_cache_stamps,
                write_stamp=profile.use_cache_stamps,
            )

        # Install CHANGELOG.md
        changelog_src = resolve_changelog_path(repo_root)
        if changelog_src.is_file():
            shutil.copyfile(changelog_src, resources_dir / "CHANGELOG.md")
            os.chmod(resources_dir / "CHANGELOG.md", 0o644)
            if profile.include_cli:
                shutil.copyfile(changelog_src, out_dir / "CHANGELOG.md")
                os.chmod(out_dir / "CHANGELOG.md", 0o644)

        # Sync Core ML models (cached in-place via .models-stamp)
        app_models_dir = resources_dir / "Models"
        cli_models_bundle: Path | None = (
            out_dir / "Lutty_Models.bundle" if profile.copy_cli_models_bundle else None
        )
        models_hit = False
        if profile.bundle_models:
            mres = sync_bundled_models(
                repo_root,
                app_models_dir,
                cli_models_bundle_dir=cli_models_bundle,
                cache_root=config.resolve_models_cache_dir(),
                use_cache=profile.use_cache_stamps,
                write_stamp=profile.use_cache_stamps,
            )
            models_hit = mres.cache_hit
        else:
            if app_models_dir.exists():
                shutil.rmtree(app_models_dir)
            stale_cli_models = out_dir / "Lutty_Models.bundle"
            if stale_cli_models.exists():
                shutil.rmtree(stale_cli_models)

        # Sync Samples (cached in-place via .samples-stamp)
        sres = sync_samples(
            repo_root,
            resources_dir / "Samples",
            use_cache=profile.use_cache_stamps,
            write_stamp=profile.use_cache_stamps,
        )

        # Sync SVG Artwork (hash-cached in .build/artwork-cache/<sha256>/ + .artwork-stamp)
        ares = sync_artwork(
            repo_root,
            resources_dir,
            use_cache=True,
            write_stamp=profile.use_cache_stamps,
        )

        # Write Info.plist (skip rewrite if identical) and lint when changed or in release/complete
        plist_path = contents_dir / "Info.plist"
        plist_xml = render_info_plist(resolved_version, resolved_build_number)
        plist_changed = (
            not plist_path.is_file() or plist_path.read_text(encoding="utf-8") != plist_xml
        )
        if plist_changed:
            plist_path.write_text(plist_xml, encoding="utf-8")
            os.chmod(plist_path, 0o644)
        if plist_changed or profile.verify_codesign:
            subprocess.run(["/usr/bin/plutil", "-lint", "-s", str(plist_path)], check=True)

        # Code signing: clear previous signature before signing cleanly
        codesig_dir = contents_dir / "_CodeSignature"
        if codesig_dir.exists():
            shutil.rmtree(codesig_dir)
        subprocess.run(["/usr/bin/codesign", "--remove-signature", str(app_exe)], check=True)

        identity = config.build.sign_identity or "-"
        # Shared builds must stay ad-hoc signed without hardened runtime for lutty_ui.py DYLD injection
        if profile.name == "shared" and identity != "-":
            print(
                "[build] Note: shared profile uses ad-hoc signing ('-') without hardened runtime for ui-capture compatibility.",
                file=sys.stderr,
            )
            identity = "-"

        codesign_cmd = ["/usr/bin/codesign", "--force", "--sign", identity]
        if identity != "-":
            codesign_cmd.extend(["--options", "runtime"])
            if config.build.codesign_timestamp:
                codesign_cmd.append("--timestamp")
        if entitlements_path:
            codesign_cmd.extend(["--entitlements", entitlements_path])
        codesign_cmd.append(str(bundle_dir))
        subprocess.run(codesign_cmd, check=True)

        if profile.verify_codesign:
            subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(bundle_dir)], check=True)

        if identity == "-" and profile.name in {"complete", "release", "github"}:
            print(
                f'Note: {bundle_dir} is ad-hoc signed ("-"); macOS TCC may require re-approving Screen Recording '
                f"after rebuilds (set LUTTY_CODESIGN_IDENTITY to a stable signing identity, or run Scripts/record-tcc-check.sh).",
                file=sys.stderr,
            )

        os.utime(bundle_dir, None)

    if open_app:
        subprocess.run(["/usr/bin/open", str(bundle_dir)], check=False)

    return BundleResult(
        app_path=bundle_dir,
        output_dir=out_dir,
        cli_path=cli_dest,
        models_bundle_path=cli_models_bundle,
        crnnoise_bundle_path=app_rnnoise,
        version=resolved_version,
        build_number=resolved_build_number,
        profile=profile.name,
        artwork_cache_hit=ares.bundle_hit or ares.cache_hit,
        samples_cache_hit=sres.cache_hit,
        models_cache_hit=models_hit,
        reused_binaries=reused_binaries,
        elapsed_seconds=time.monotonic() - start,
    )
