"""Named build profiles for `Scripts/dev build` and `Scripts/dev release`."""

from __future__ import annotations

from dataclasses import dataclass, replace
from typing import Any, Mapping

from .config import DevConfig


@dataclass(frozen=True)
class BuildProfile:
    name: str
    description: str
    configuration: str  # "release" or "debug"
    backend: str  # "native" or "swiftbuild"
    products: tuple[str, ...]
    default_targets: tuple[str, ...]
    package_app: bool
    include_cli: bool
    bundle_models: bool
    copy_cli_models_bundle: bool
    strip_symbols: bool
    debug_info: str  # "none" or "dwarf"
    check_changelog: bool
    verify_codesign: bool
    pin_release_toolchain: bool
    clean_stage: bool
    use_cache_stamps: bool


PROFILES: dict[str, BuildProfile] = {
    "fast": BuildProfile(
        name="fast",
        description="Default incremental Lutty.app-only build (NO lutty-cli, cached resources, fast ad-hoc sign).",
        configuration="release",
        backend="native",
        products=("Lutty",),
        default_targets=(),
        package_app=True,
        include_cli=False,
        bundle_models=True,
        copy_cli_models_bundle=False,
        strip_symbols=True,
        debug_info="none",
        check_changelog=False,
        verify_codesign=False,
        pin_release_toolchain=False,
        clean_stage=False,
        use_cache_stamps=True,
    ),
    "dev": BuildProfile(
        name="dev",
        description="Fast native debug SwiftPM build for individual targets (default: LuttyApp).",
        configuration="debug",
        backend="native",
        products=(),
        default_targets=("LuttyApp",),
        package_app=False,
        include_cli=False,
        bundle_models=False,
        copy_cli_models_bundle=False,
        strip_symbols=False,
        debug_info="dwarf",
        check_changelog=False,
        verify_codesign=False,
        pin_release_toolchain=False,
        clean_stage=False,
        use_cache_stamps=False,
    ),
    "complete": BuildProfile(
        name="complete",
        description="Full Lutty.app + lutty-cli + Lutty_Models.bundle release build with strict verification.",
        configuration="release",
        backend="native",
        products=("Lutty", "lutty-cli"),
        default_targets=(),
        package_app=True,
        include_cli=True,
        bundle_models=True,
        copy_cli_models_bundle=True,
        strip_symbols=True,
        debug_info="none",
        check_changelog=True,
        verify_codesign=True,
        pin_release_toolchain=True,
        clean_stage=False,
        use_cache_stamps=True,
    ),
    "cli": BuildProfile(
        name="cli",
        description="Build lutty-cli ONLY (debug by default for CLI tests; pass --config release for release).",
        configuration="debug",
        backend="native",
        products=("lutty-cli",),
        default_targets=(),
        package_app=False,
        include_cli=True,
        bundle_models=False,
        copy_cli_models_bundle=False,
        strip_symbols=False,
        debug_info="dwarf",
        check_changelog=False,
        verify_codesign=False,
        pin_release_toolchain=False,
        clean_stage=False,
        use_cache_stamps=False,
    ),
    "core": BuildProfile(
        name="core",
        description="Build LuttyCore (and its Layer 0/0.5 dependencies) in native debug mode.",
        configuration="debug",
        backend="native",
        products=(),
        default_targets=("LuttyCore",),
        package_app=False,
        include_cli=False,
        bundle_models=False,
        copy_cli_models_bundle=False,
        strip_symbols=False,
        debug_info="dwarf",
        check_changelog=False,
        verify_codesign=False,
        pin_release_toolchain=False,
        clean_stage=False,
        use_cache_stamps=False,
    ),
    "release": BuildProfile(
        name="release",
        description="Clean, pinned-toolchain local verified Lutty.app release build (Lutty-only unless --with-cli).",
        configuration="release",
        backend="native",
        products=("Lutty",),
        default_targets=(),
        package_app=True,
        include_cli=False,
        bundle_models=True,
        copy_cli_models_bundle=False,
        strip_symbols=True,
        debug_info="none",
        check_changelog=True,
        verify_codesign=True,
        pin_release_toolchain=True,
        clean_stage=True,
        use_cache_stamps=False,
    ),
    "shared": BuildProfile(
        name="shared",
        description="Verified Lutty.app + lutty-cli + Lutty_Models.bundle build for ~/Shared/lutty publishing.",
        configuration="release",
        backend="native",
        products=("Lutty", "lutty-cli"),
        default_targets=(),
        package_app=True,
        include_cli=True,
        bundle_models=True,
        copy_cli_models_bundle=True,
        strip_symbols=True,
        debug_info="none",
        check_changelog=False,
        verify_codesign=True,
        pin_release_toolchain=True,
        clean_stage=False,
        use_cache_stamps=True,
    ),
    "github": BuildProfile(
        name="github",
        description="Clean, pinned-toolchain GitHub release build (Lutty-only unless --with-cli).",
        configuration="release",
        backend="native",
        products=("Lutty",),
        default_targets=(),
        package_app=True,
        include_cli=False,
        bundle_models=True,
        copy_cli_models_bundle=False,
        strip_symbols=True,
        debug_info="none",
        check_changelog=True,
        verify_codesign=True,
        pin_release_toolchain=True,
        clean_stage=True,
        use_cache_stamps=False,
    ),
}

BUILD_PROFILE_NAMES = ("fast", "dev", "complete", "cli", "core")
ALL_PROFILE_NAMES = tuple(PROFILES.keys())


def resolve_profile(
    name: str | None,
    config: DevConfig,
    overrides: Mapping[str, Any] | None = None,
) -> BuildProfile:
    """Resolve a BuildProfile applying DevConfig defaults and explicit CLI overrides."""
    profile_name = name or config.build.profile or "fast"
    if profile_name not in PROFILES:
        valid = ", ".join(ALL_PROFILE_NAMES)
        raise ValueError(f"Unknown build profile {profile_name!r}. Choose from: {valid}")

    prof = PROFILES[profile_name]
    ov = overrides or {}

    configuration = ov.get("configuration") or prof.configuration
    if configuration not in {"release", "debug"}:
        raise ValueError(f"Unsupported configuration {configuration!r}. Expected 'release' or 'debug'.")

    # Backend resolution: explicit override > config.build.backend > profile default
    backend = ov.get("backend") or config.build.backend or prof.backend
    if backend not in {"native", "swiftbuild"}:
        raise ValueError(f"Unsupported backend {backend!r}. Expected 'native' or 'swiftbuild'.")

    # CLI inclusion: explicit override > profile default
    if ov.get("with_cli") is not None:
        include_cli = bool(ov["with_cli"])
    elif profile_name in {"release", "github"} and config.release.default_with_cli:
        include_cli = True
    else:
        include_cli = prof.include_cli

    # Products list follows include_cli for app-packaging profiles
    products = prof.products
    if prof.package_app:
        products = ("Lutty", "lutty-cli") if include_cli else ("Lutty",)
    elif ov.get("products"):
        products = tuple(ov["products"])

    # Models bundling: explicit override > config (for packaging profiles) > profile default
    if ov.get("bundle_models") is not None:
        bundle_models = bool(ov["bundle_models"])
    elif prof.package_app:
        bundle_models = config.build.bundle_models
    else:
        bundle_models = prof.bundle_models

    copy_cli_models_bundle = bundle_models and include_cli and prof.package_app

    # Strip symbols: explicit override > default (True for release, False for debug)
    if ov.get("strip") is not None:
        strip_symbols = bool(ov["strip"])
    elif configuration == "debug":
        strip_symbols = False
    else:
        strip_symbols = config.build.strip and prof.strip_symbols

    # Debug info format
    if ov.get("debug_info") is not None:
        debug_info = str(ov["debug_info"])
    elif configuration == "debug":
        debug_info = "dwarf"
    else:
        debug_info = config.build.debug_info or prof.debug_info

    # Verify codesign
    if ov.get("verify_sign") is not None:
        verify_codesign = bool(ov["verify_sign"])
    elif profile_name == "fast" and config.build.verify_sign_in_fast:
        verify_codesign = True
    else:
        verify_codesign = prof.verify_codesign

    # Changelog check
    if ov.get("check_changelog") is not None:
        check_changelog = bool(ov["check_changelog"])
    elif config.build.skip_changelog_check:
        check_changelog = False
    else:
        check_changelog = prof.check_changelog

    # Clean stage override (--clean forces clean staging / skips cache stamps)
    clean_stage = bool(ov.get("clean_stage")) or prof.clean_stage
    use_cache_stamps = False if clean_stage else prof.use_cache_stamps

    return replace(
        prof,
        configuration=configuration,
        backend=backend,
        products=products,
        include_cli=include_cli,
        bundle_models=bundle_models,
        copy_cli_models_bundle=copy_cli_models_bundle,
        strip_symbols=strip_symbols,
        debug_info=debug_info,
        check_changelog=check_changelog,
        verify_codesign=verify_codesign,
        clean_stage=clean_stage,
        use_cache_stamps=use_cache_stamps,
    )
