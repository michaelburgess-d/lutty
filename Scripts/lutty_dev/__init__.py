"""Unified Lutty developer tooling package (`Scripts/dev`)."""

from __future__ import annotations

from pathlib import Path

__version__ = "1.0.0"


def find_repo_root(start: Path | None = None) -> Path:
    """Locate the Lutty repository root containing Package.swift."""
    origin = (start or Path(__file__).resolve()).resolve()
    if origin.is_file():
        origin = origin.parent
    for candidate in (origin, *origin.parents):
        if (candidate / "Package.swift").is_file():
            return candidate
    # Fallback relative to Scripts/lutty_dev/__init__.py
    return Path(__file__).resolve().parent.parent.parent
