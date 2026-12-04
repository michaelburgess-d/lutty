#!/usr/bin/env python3
"""Measure which metadata Spotlight can supply for a local media folder."""

import argparse
from collections import Counter
import json
from pathlib import Path
import plistlib
import subprocess
from time import perf_counter


MEDIA_EXTENSIONS = {
    ".arw", ".avi", ".cr2", ".cr3", ".dng", ".heic", ".heif", ".jpeg", ".jpg",
    ".m2ts", ".m4v", ".mkv", ".mov", ".mp4", ".mts", ".mxf", ".nef", ".png",
    ".raf", ".rw2", ".tif", ".tiff", ".webm",
}
FIELDS = {
    "contentCreationDate": ("kMDItemContentCreationDate",),
    "coordinates": ("kMDItemLatitude", "kMDItemLongitude"),
    "duration": ("kMDItemDurationSeconds",),
    "fileSize": ("kMDItemFSSize",),
    "codecs": ("kMDItemCodecs",),
    "pixelDimensions": ("kMDItemPixelWidth", "kMDItemPixelHeight"),
    "camera": ("kMDItemAcquisitionMake", "kMDItemAcquisitionModel"),
}


def spotlight_fields(file):
    result = subprocess.run(["/usr/bin/mdls", "-plist", "-", str(file)],
                            capture_output=True, check=False, timeout=10)
    if result.returncode != 0 or not result.stdout:
        return None
    try:
        metadata = plistlib.loads(result.stdout)
    except (ValueError, TypeError, plistlib.InvalidFileException):
        return None
    if not isinstance(metadata, dict):
        return None
    return [name for name, keys in FIELDS.items() if all(metadata.get(key) is not None for key in keys)]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path, help="Read top-level media files only.")
    args = parser.parse_args()
    root = args.folder.expanduser().resolve()
    if not root.is_dir():
        parser.error("the media folder must be an existing directory")
    files = sorted(file for file in root.iterdir()
                   if file.suffix.lower() in MEDIA_EXTENSIONS and not file.is_symlink() and file.is_file())
    if not files:
        parser.error("no supported media found in the folder")

    start = perf_counter()
    items = []
    counts = Counter()
    for index, file in enumerate(files, 1):
        try:
            fields = spotlight_fields(file)
        except subprocess.TimeoutExpired:
            fields = None
        items.append({"id": f"clip-{index}", "fields": fields or [], "querySucceeded": fields is not None})
        counts.update(fields or [])

    print(json.dumps({
        "files": len(items),
        "filesMissingAllFields": sum(not item["fields"] for item in items),
        "queriesFailed": sum(not item["querySucceeded"] for item in items),
        "fields": {field: counts[field] for field in FIELDS},
        "seconds": round(perf_counter() - start, 3),
        "items": items,
    }, indent=2))


if __name__ == "__main__":
    main()
