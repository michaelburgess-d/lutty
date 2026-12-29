#!/usr/bin/env python3
"""Fetch opt-in viewer parity, spatial or RAW burst development fixtures."""

import argparse
import hashlib
from http.client import HTTPException
import json
from pathlib import Path
import struct
import tempfile
from urllib.request import Request, urlopen
import zlib


def download_original(download):
    size = download["size"]
    archive = download.get("archiveRange")
    request = Request(download["url"])
    transfer_size = size
    expected_status = 200
    if archive:
        first, last = archive["firstByte"], archive["lastByte"]
        request.add_header("Range", f"bytes={first}-{last}")
        expected_range = f"bytes {first}-{last}/{archive['archiveSize']}"
        transfer_size = last - first + 1
        expected_status = 206

    with urlopen(request, timeout=30) as response:
        if response.status != expected_status or (
            archive and response.headers.get("Content-Range") != expected_range
        ):
            raise ValueError("Unexpected response to the pinned download")
        payload = response.read(transfer_size + 1)
    if len(payload) != transfer_size:
        raise ValueError(f"Expected {transfer_size} download bytes, got {len(payload)}")
    if not archive:
        return payload

    # The range starts at the local ZIP header and ends after one deflated member.
    header = struct.Struct("<4s5H3I2H")
    signature, _, flags, method, _, _, _, compressed, original, name, extra = header.unpack_from(payload)
    member = payload[header.size:header.size + name]
    data_offset = header.size + name + extra
    if (
        signature != b"PK\x03\x04" or flags != 0 or method != 8
        or member != archive["member"].encode("ascii")
        or original != size or compressed != len(payload) - data_offset
    ):
        raise ValueError("Unexpected ZIP member header")
    inflater = zlib.decompressobj(-zlib.MAX_WBITS)
    original_bytes = inflater.decompress(payload[data_offset:], size + 1)
    if len(original_bytes) != size or not inflater.eof or inflater.unused_data:
        raise ValueError("ZIP member did not decompress to the pinned size")
    return original_bytes


def main():
    root = Path(__file__).resolve().parents[2]
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    parser.set_defaults(dataset="reference")
    group.add_argument("--spatial", dest="dataset", action="store_const", const="spatial",
                       help="Fetch only the open spatial set (about 87 MB)")
    group.add_argument("--bursts", dest="dataset", action="store_const", const="burst",
                       help="Fetch only the HDR+ DNG test bursts (145 MB)")
    args = parser.parse_args()
    manifest = root / "Samples" / f"{args.dataset}-fixtures.json"
    fixtures = json.loads(manifest.read_text(encoding="utf-8"))["fixtures"]
    for fixture in fixtures:
        if "download" not in fixture:
            continue
        target = (manifest.parent / fixture["file"]).resolve()
        target.parent.mkdir(parents=True, exist_ok=True)
        expected = fixture["sha256"]
        if target.is_file() and target.stat().st_size == fixture["download"]["size"]:
            digest = hashlib.sha256()
            with target.open("rb") as existing:
                for chunk in iter(lambda: existing.read(1024 * 1024), b""):
                    digest.update(chunk)
            if digest.hexdigest() == expected:
                print(f"{target.name}: verified existing file")
                continue

        print(f"{target.name}: downloading for local testing", flush=True)
        try:
            payload = download_original(fixture["download"])
            if hashlib.sha256(payload).hexdigest() != expected:
                raise ValueError("SHA-256 does not match the fixture manifest")
        except (OSError, HTTPException, ValueError, struct.error, zlib.error) as error:
            raise SystemExit(f"{target.name}: {error}") from error

        # Stage verified bytes on the same filesystem for atomic publication.
        with tempfile.NamedTemporaryFile(dir=target.parent, delete=False) as staging:
            staged_path = Path(staging.name)
            try:
                staging.write(payload)
                staging.close()
                staged_path.replace(target)
            finally:
                staged_path.unlink(missing_ok=True)
        print(f"{target.name}: verified {len(payload)} bytes")


if __name__ == "__main__":
    main()
