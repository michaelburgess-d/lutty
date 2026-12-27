"""Deterministic, independently downloadable tutorial media shared by the app and CLI."""

from __future__ import annotations

import hashlib
import tempfile
import zipfile
from pathlib import Path

ARCHIVE = "Lutty-Samples.zip"
BUNDLE = "Lutty_Samples.bundle"
MARKER = "Samples.sha256"

# Never walk Samples recursively. It also contains test fixtures and local files.
SAMPLE_FILES = (
    "README.md",
    "Looks/Cool.cube",
    "Looks/Warm.cube",
    "Media/SLog3-Cine-MovingChart.mp4",
    "Media/Sony-a7IV.ARW",
    "Extra/Lavender-Rec709.mp4",
    "Extra/Lavender-SLog3-Cine-Derived.mp4",
    "Extra/Lavender-Stereo-Demo.mp4",
    "Extra/Pacific-Arena-Cove-Stereo.mp4",
    "Extra/Sony-RX100V-Flower.ARW",
    "Extra/README.md",
)


def unavailable_samples(directory: Path) -> list[str]:
    """Missing files and pointer-only checkouts need the same LFS recovery."""
    missing = []
    for rel in SAMPLE_FILES:
        try:
            with (directory / rel).open("rb") as source:
                prefix = source.read(64)
            if not prefix or prefix.startswith(b"version https://git-lfs.github.com/spec/"):
                missing.append(rel)
        except OSError:
            missing.append(rel)
    return missing


def _sha256_file(path: Path) -> str:
    sha = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            sha.update(chunk)
    return sha.hexdigest()


def build_sample_pack(repo_root: Path, output_dir: Path, sample_files: tuple[str, ...] = SAMPLE_FILES) -> str:
    """Return the zip digest, independent of source timestamps, permissions and app version."""
    output_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output_dir, prefix=".samples-") as tmp:
        archive = Path(tmp) / ARCHIVE
        # Already compressed media. ZIP_STORED keeps bytes stable across zlib versions.
        hashes = {}
        with zipfile.ZipFile(archive, "w") as pack:
            for rel in sorted(sample_files):
                src = repo_root / "Samples" / rel
                if src.resolve(strict=True) != repo_root.resolve() / "Samples" / rel:
                    raise ValueError(f"Sample must not be a symlink: {src}")
                with src.open("rb") as source:
                    if source.read(64).startswith(b"version https://git-lfs.github.com/spec/"):
                        raise ValueError(f"Unresolved Git LFS pointer: {src}. Run git lfs pull.")
                    if source.tell() == 0:
                        raise ValueError(f"Empty sample: {src}")
                    source.seek(0)
                    info = zipfile.ZipInfo(f"Samples/{rel}")
                    info.external_attr = 0o100644 << 16
                    with pack.open(info, "w") as dest:
                        sha = hashlib.sha256()
                        for chunk in iter(lambda: source.read(1024 * 1024), b""):
                            sha.update(chunk)
                            dest.write(chunk)
                        hashes[rel] = sha.hexdigest()
            manifest = "".join(f"{value}  Samples/{rel}\n" for rel, value in hashes.items())
            pack.writestr(zipfile.ZipInfo("SHA256SUMS.txt"), manifest)
        digest = _sha256_file(archive)
        bundle = output_dir / BUNDLE
        marker = bundle / MARKER
        expected_paths = {"SHA256SUMS.txt", MARKER, *(f"Samples/{rel}" for rel in hashes)}
        present = {path.relative_to(bundle).as_posix() for path in bundle.rglob("*") if path.is_file()}
        if not (present == expected_paths and not bundle.is_symlink()
                and not any(path.is_symlink() for path in bundle.rglob("*"))
                and marker.read_text().strip() == digest
                and (bundle / "SHA256SUMS.txt").read_text() == manifest
                and all((bundle / "Samples" / rel).is_file()
                        and _sha256_file(bundle / "Samples" / rel) == value
                        for rel, value in hashes.items())):
            staged = Path(tmp) / BUNDLE
            with zipfile.ZipFile(archive) as pack:
                pack.extractall(staged)
            (staged / MARKER).write_text(digest + "\n")
            if bundle.exists():
                if not marker.is_file() or bundle.is_symlink():
                    raise ValueError(f"Refusing to replace an unrecognised sample folder: {bundle}")
                bundle.rename(Path(tmp) / "previous")
            try:
                staged.rename(bundle)
            except OSError:
                if (Path(tmp) / "previous").exists():
                    (Path(tmp) / "previous").rename(bundle)
                raise
        archive.replace(output_dir / ARCHIVE)
        (output_dir / (ARCHIVE + ".sha256")).write_text(f"{digest}  {ARCHIVE}\n")
        return digest
