"""Hash-cached SVG artwork renderer (`.build/artwork-cache/<sha256>/`) and in-place stamp sync."""

from __future__ import annotations

import hashlib
import os
import shutil
import subprocess
import tempfile
from dataclasses import dataclass
from pathlib import Path


ARTWORK_PIPELINE_VERSION = "v1"
ICON_SIZES = (16, 32, 128, 256, 512)
STAMP_FILENAME = ".artwork-stamp"


@dataclass(frozen=True)
class ArtworkSyncResult:
    digest: str
    cache_hit: bool
    bundle_hit: bool
    cache_dir: Path
    files_copied: int


def artwork_source_dir(repo_root: Path) -> Path:
    return repo_root / "Sources" / "LuttyApp" / "Resources"


def list_artwork_svgs(repo_root: Path) -> list[Path]:
    src_dir = artwork_source_dir(repo_root)
    if not src_dir.is_dir():
        raise FileNotFoundError(f"Artwork source directory not found: {src_dir}")
    svgs = sorted(p for p in src_dir.glob("*.svg") if p.is_file())
    if not svgs:
        raise FileNotFoundError(f"No .svg files found in {src_dir}")
    return svgs


def compute_artwork_digest(repo_root: Path) -> str:
    """Compute SHA-256 over sorted `(filename, bytes)` of `Sources/LuttyApp/Resources/*.svg`."""
    h = hashlib.sha256()
    h.update(f"lutty-artwork-{ARTWORK_PIPELINE_VERSION}\n".encode("utf-8"))
    for svg in list_artwork_svgs(repo_root):
        h.update(svg.name.encode("utf-8"))
        h.update(b"\x00")
        h.update(svg.read_bytes())
        h.update(b"\n")
    return h.hexdigest()


def expected_rendered_filenames(repo_root: Path) -> list[str]:
    """Return all filenames that should exist in the rendered artwork cache & bundle Resources."""
    src_dir = artwork_source_dir(repo_root)
    names: list[str] = [
        "Lutty-Wordmark.icns",
        "ViewerBackdrop.png",
        "LuttyIcon.svg",
        "ViewerBackdrop.svg",
    ]
    tab_and_wordmark = sorted(src_dir.glob("Tab*.svg"))
    wordmark = src_dir / "LuttyWordmark.svg"
    if wordmark.is_file():
        tab_and_wordmark.append(wordmark)
    for svg in tab_and_wordmark:
        names.append(f"{svg.stem}.png")
        names.append(svg.name)
    return sorted(set(names))


def _render_artwork_into_dir(repo_root: Path, dest_dir: Path) -> None:
    """Render all bundled SVG artwork & icns matching `Scripts/build-app.sh` lines 111–129."""
    src_dir = artwork_source_dir(repo_root)
    dest_dir.mkdir(parents=True, exist_ok=True)

    rsvg = shutil.which("rsvg-convert")
    if not rsvg:
        raise RuntimeError("Install librsvg (rsvg-convert) to render the bundled SVG artwork.")

    with tempfile.TemporaryDirectory(prefix="lutty-iconset-") as tmp:
        iconset = Path(tmp) / "Lutty.iconset"
        iconset.mkdir(parents=True, exist_ok=True)
        icon_svg = src_dir / "LuttyIcon.svg"
        for size in ICON_SIZES:
            subprocess.run(
                [rsvg, "-w", str(size), "-h", str(size), str(icon_svg), "-o", str(iconset / f"icon_{size}x{size}.png")],
                check=True,
            )
            size2x = size * 2
            subprocess.run(
                [
                    rsvg,
                    "-w",
                    str(size2x),
                    "-h",
                    str(size2x),
                    str(icon_svg),
                    "-o",
                    str(iconset / f"icon_{size}x{size}@2x.png"),
                ],
                check=True,
            )
        subprocess.run(
            ["/usr/bin/iconutil", "-c", "icns", str(iconset), "-o", str(dest_dir / "Lutty-Wordmark.icns")],
            check=True,
        )

    backdrop_svg = src_dir / "ViewerBackdrop.svg"
    subprocess.run(
        [rsvg, str(backdrop_svg), "-o", str(dest_dir / "ViewerBackdrop.png")],
        check=True,
    )
    for static_svg in (src_dir / "LuttyIcon.svg", backdrop_svg):
        dst = dest_dir / static_svg.name
        shutil.copyfile(static_svg, dst)
        os.chmod(dst, 0o644)

    tab_svgs = sorted(src_dir.glob("Tab*.svg"))
    wordmark_svg = src_dir / "LuttyWordmark.svg"
    if wordmark_svg.is_file():
        tab_svgs.append(wordmark_svg)
    for svg_path in tab_svgs:
        png_dst = dest_dir / f"{svg_path.stem}.png"
        subprocess.run(
            [rsvg, "-w", "760", str(svg_path), "-o", str(png_dst)],
            check=True,
        )
        os.chmod(png_dst, 0o644)
        svg_dst = dest_dir / svg_path.name
        shutil.copyfile(svg_path, svg_dst)
        os.chmod(svg_dst, 0o644)


def ensure_artwork_cache(
    repo_root: Path,
    *,
    cache_root: Path | None = None,
    use_cache: bool = True,
    renderer=_render_artwork_into_dir,
) -> tuple[str, Path, bool]:
    """Ensure `.build/artwork-cache/<sha256>/` exists and is complete.

    Returns `(digest, cache_dir, was_cache_hit)`.
    """
    digest = compute_artwork_digest(repo_root)
    base = cache_root or (repo_root / ".build" / "artwork-cache")
    entry_dir = base / digest
    expected = expected_rendered_filenames(repo_root)

    if use_cache and entry_dir.is_dir():
        if all((entry_dir / name).is_file() for name in expected):
            return digest, entry_dir, True

    base.mkdir(parents=True, exist_ok=True)
    tmp_dir = Path(tempfile.mkdtemp(prefix=f".render-{digest[:12]}-", dir=str(base)))
    try:
        renderer(repo_root, tmp_dir)
        if entry_dir.exists():
            shutil.rmtree(entry_dir)
        os.replace(tmp_dir, entry_dir)
    except Exception:
        shutil.rmtree(tmp_dir, ignore_errors=True)
        raise

    return digest, entry_dir, False


def sync_artwork(
    repo_root: Path,
    resources_dir: Path,
    *,
    cache_root: Path | None = None,
    use_cache: bool = True,
    write_stamp: bool = True,
    dry_run: bool = False,
    renderer=_render_artwork_into_dir,
) -> ArtworkSyncResult:
    """Sync rendered artwork into `Lutty.app/Contents/Resources` using content-hash stamps."""
    digest = compute_artwork_digest(repo_root)
    base = cache_root or (repo_root / ".build" / "artwork-cache")
    cache_dir = base / digest
    stamp_path = resources_dir / STAMP_FILENAME
    expected = expected_rendered_filenames(repo_root)

    if (
        use_cache
        and stamp_path.is_file()
        and stamp_path.read_text(encoding="utf-8").strip() == digest
        and all((resources_dir / name).is_file() for name in expected)
    ):
        return ArtworkSyncResult(
            digest=digest,
            cache_hit=True,
            bundle_hit=True,
            cache_dir=cache_dir,
            files_copied=0,
        )

    if dry_run:
        cache_hit = cache_dir.is_dir() and all((cache_dir / name).is_file() for name in expected)
        return ArtworkSyncResult(
            digest=digest,
            cache_hit=cache_hit,
            bundle_hit=False,
            cache_dir=cache_dir,
            files_copied=len(expected),
        )

    digest, cache_dir, cache_hit = ensure_artwork_cache(
        repo_root,
        cache_root=cache_root,
        use_cache=use_cache,
        renderer=renderer,
    )
    resources_dir.mkdir(parents=True, exist_ok=True)

    # Remove legacy Lutty.icns if left from an older build
    legacy_icns = resources_dir / "Lutty.icns"
    if legacy_icns.exists():
        legacy_icns.unlink()

    copied = 0
    for item in sorted(cache_dir.iterdir()):
        if not item.is_file() or item.name.startswith("."):
            continue
        dst = resources_dir / item.name
        shutil.copyfile(item, dst)
        os.chmod(dst, 0o644)
        copied += 1

    if write_stamp:
        stamp_path.write_text(f"{digest}\n", encoding="utf-8")
        os.chmod(stamp_path, 0o644)
    elif stamp_path.exists():
        stamp_path.unlink()

    return ArtworkSyncResult(
        digest=digest,
        cache_hit=cache_hit,
        bundle_hit=False,
        cache_dir=cache_dir,
        files_copied=copied,
    )
