"""Unified Core ML model manifest parser, HTTPS fetcher, compiler, and hash-stamped stager.

Consolidates `Scripts/fetch-models.sh` and `Scripts/bundle_models.py` into one module with
`.models-stamp` in-place caching so unchanged builds skip all 137 MB copying and hashing.
"""

from __future__ import annotations

import datetime
import fcntl
import hashlib
import json
import os
import re
import shutil
import ssl
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Sequence


ALLOWED_EXACT_HOSTS = {"huggingface.co", "github.com"}
ALLOWED_SUFFIX_HOSTS = (".hf.co", ".githubusercontent.com")
MAX_REDIRECTS = 5
MODELS_STAMP_FILENAME = ".models-stamp"
MODELS_STAGING_SCHEMA = "v1"


# ---------------------------------------------------------------------------
# Manifest & notices parsing (exact parity with fetch-models.sh & bundle_models.py)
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


def _find_matching(src: str, open_index: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    i = open_index
    n = len(src)
    while i < n:
        ch = src[i]
        if ch == '"':
            if src[i : i + 3] == '"""':
                end = src.find('"""', i + 3)
                if end == -1:
                    raise ValueError("Unterminated multiline string literal")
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
    raise ValueError(f"Unmatched {open_ch} at index {open_index}")


def _split_top_level(body: str) -> list[str]:
    items: list[str] = []
    cur: list[str] = []
    depth_paren = depth_brack = depth_brace = 0
    i = 0
    n = len(body)
    while i < n:
        ch = body[i]
        if ch == '"':
            if body[i : i + 3] == '"""':
                end = body.find('"""', i + 3)
                if end == -1:
                    raise ValueError("Unterminated multiline string literal")
                cur.append(body[i : end + 3])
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
            cur.append(body[i:j])
            i = j
            continue
        if ch == "(":
            depth_paren += 1
        elif ch == ")":
            depth_paren -= 1
        elif ch == "[":
            depth_brack += 1
        elif ch == "]":
            depth_brack -= 1
        elif ch == "{":
            depth_brace += 1
        elif ch == "}":
            depth_brace -= 1
        elif ch == "," and depth_paren == 0 and depth_brack == 0 and depth_brace == 0:
            item = "".join(cur).strip()
            if item:
                items.append(item)
            cur = []
            i += 1
            continue
        cur.append(ch)
        i += 1
    tail = "".join(cur).strip()
    if tail:
        items.append(tail)
    return items


def _parse_labeled_args(arg_body: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for entry in _split_top_level(arg_body):
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$", entry, re.DOTALL)
        if not m:
            raise ValueError(f"Expected labeled argument, got: {entry[:80]!r}")
        result[m.group(1)] = m.group(2).strip()
    return result


def _parse_swift_string(expr: str) -> str:
    expr = expr.strip()
    if expr.startswith('"""') and expr.endswith('"""') and len(expr) >= 6:
        inner = expr[3:-3]
    elif expr.startswith('"') and expr.endswith('"') and len(expr) >= 2:
        inner = expr[1:-1]
    else:
        raise ValueError(f"Expected Swift string literal, got: {expr!r}")

    out: list[str] = []
    i = 0
    n = len(inner)
    simple_escapes = {
        "\\": "\\",
        '"': '"',
        "'": "'",
        "0": "\0",
        "t": "\t",
        "n": "\n",
        "r": "\r",
    }
    while i < n:
        ch = inner[i]
        if ch != "\\":
            out.append(ch)
            i += 1
            continue
        if i + 1 >= n:
            raise ValueError(f"Unterminated escape in Swift string literal: {expr!r}")
        nxt = inner[i + 1]
        if nxt in simple_escapes:
            out.append(simple_escapes[nxt])
            i += 2
        elif nxt == "u":
            if i + 2 >= n or inner[i + 2] != "{":
                raise ValueError(f"Malformed \\u escape in Swift string literal: {expr!r}")
            end = inner.find("}", i + 3)
            if end == -1:
                raise ValueError(f"Unterminated \\u{{...}} escape in Swift string literal: {expr!r}")
            hex_digits = inner[i + 3 : end]
            if not (1 <= len(hex_digits) <= 8) or not re.fullmatch(r"[0-9A-Fa-f]+", hex_digits):
                raise ValueError(f"Invalid Unicode scalar in Swift string literal: {expr!r}")
            out.append(chr(int(hex_digits, 16)))
            i = end + 1
        else:
            raise ValueError(f"Unsupported escape \\{nxt} in Swift string literal: {expr!r}")
    return "".join(out)


def _parse_swift_int(expr: str) -> int:
    return int(expr.strip().replace("_", ""), 10)


def _unwrap_call(expr: str, prefix: str) -> str:
    expr = expr.strip()
    if not expr.startswith(prefix):
        raise ValueError(f"Expected {prefix}..., got: {expr[:80]!r}")
    open_idx = expr.find("(", len(prefix) - 1)
    close_idx = _find_matching(expr, open_idx, "(", ")")
    return expr[open_idx + 1 : close_idx]


def _unwrap_array(expr: str) -> list[str]:
    expr = expr.strip()
    if not expr.startswith("["):
        raise ValueError(f"Expected array literal, got: {expr[:80]!r}")
    close_idx = _find_matching(expr, 0, "[", "]")
    return _split_top_level(expr[1:close_idx])


def validate_url(url: str) -> None:
    parsed = urllib.parse.urlsplit(url)
    if parsed.scheme.lower() != "https":
        raise ValueError(f"Non-HTTPS URL rejected: {url}")
    if parsed.username or parsed.password or "@" in parsed.netloc:
        raise ValueError(f"URL with userinfo rejected: {url}")
    host = (parsed.hostname or "").lower()
    if not host:
        raise ValueError(f"URL missing host: {url}")
    if host in ALLOWED_EXACT_HOSTS:
        return
    if any(host.endswith(suffix) and len(host) > len(suffix) for suffix in ALLOWED_SUFFIX_HOSTS):
        return
    raise ValueError(f"Untrusted host '{host}' rejected in URL: {url}")


def validate_single_component(value: str, label: str) -> None:
    if not value or "/" in value or "\\" in value or "\0" in value or value in {".", ".."}:
        raise ValueError(f"Unsafe {label}: {value!r}")


def validate_relative_path(rel: str) -> None:
    if not rel or rel.startswith("/") or rel.startswith("~") or "\\" in rel or "\0" in rel:
        raise ValueError(f"Unsafe relativePath: {rel!r}")
    for part in rel.split("/"):
        if not part or part in {".", ".."}:
            raise ValueError(f"Unsafe relativePath: {rel!r}")


def parse_manifest(manifest_path: Path) -> tuple[int, list[dict[str, Any]]]:
    raw = manifest_path.read_text(encoding="utf-8")
    clean = _strip_swift_comments(raw)

    limit_match = re.search(r"bundledModelByteLimit\s*:\s*Int64\s*=\s*([0-9_]+)", clean)
    if not limit_match:
        raise ValueError(f"Could not find bundledModelByteLimit in {manifest_path}")
    byte_limit = _parse_swift_int(limit_match.group(1))

    models_match = re.search(r"static\s+let\s+models\s*:\s*\[ModelDescriptor\]\s*=\s*\[", clean)
    if not models_match:
        raise ValueError(f"Could not find ModelManifest.models array in {manifest_path}")
    arr_start = models_match.end() - 1
    arr_end = _find_matching(clean, arr_start, "[", "]")
    model_entries = _split_top_level(clean[arr_start + 1 : arr_end])

    download_models: list[dict[str, Any]] = []
    for entry in model_entries:
        args = _parse_labeled_args(_unwrap_call(entry, ".init("))
        model_id = _parse_swift_string(args["id"])
        display_name = _parse_swift_string(args["displayName"])
        delivery_expr = args["delivery"]
        if not delivery_expr.startswith(".download("):
            continue

        validate_single_component(model_id, "model ID")
        dl_inner = _unwrap_call(delivery_expr, ".download(")
        pkg_args = _parse_labeled_args(_unwrap_call(dl_inner, ".init("))
        version = _parse_swift_string(pkg_args["version"])
        validate_single_component(version, "version")

        lic_args = _parse_labeled_args(_unwrap_call(pkg_args["license"], ".init("))
        license_info = {
            "spdx": _parse_swift_string(lic_args["spdx"]),
            "upstreamURL": _parse_swift_string(lic_args["upstreamURL"]),
            "noticeFile": _parse_swift_string(lic_args["noticeFile"]),
            "copyright": _parse_swift_string(lic_args["copyright"]) if "copyright" in lic_args else "",
            "noticeID": _parse_swift_string(lic_args["noticeID"]) if "noticeID" in lic_args else model_id,
        }

        components: list[dict[str, Any]] = []
        total_bytes = 0
        for comp_expr in _unwrap_array(pkg_args["components"]):
            comp_args = _parse_labeled_args(_unwrap_call(comp_expr, ".init("))
            comp_name = _parse_swift_string(comp_args["name"])
            pkg_name = _parse_swift_string(comp_args["packageName"])
            validate_single_component(comp_name, "component name")
            validate_single_component(pkg_name, "package name")

            files: list[dict[str, Any]] = []
            comp_bytes = 0
            for file_expr in _unwrap_array(comp_args["files"]):
                file_expr = file_expr.strip()
                if file_expr.startswith("hfFile("):
                    f_args = _parse_labeled_args(_unwrap_call(file_expr, "hfFile("))
                    repo = _parse_swift_string(f_args["repo"])
                    revision = _parse_swift_string(f_args["revision"])
                    f_pkg = _parse_swift_string(f_args["packageName"])
                    rel_path = _parse_swift_string(f_args["relativePath"])
                    byte_count = _parse_swift_int(f_args["byteCount"])
                    sha256 = _parse_swift_string(f_args["sha256"])
                    url = f"https://huggingface.co/{repo}/resolve/{revision}/{f_pkg}/{rel_path}"
                elif file_expr.startswith(".init("):
                    f_args = _parse_labeled_args(_unwrap_call(file_expr, ".init("))
                    rel_path = _parse_swift_string(f_args["relativePath"])
                    url = _parse_swift_string(f_args["url"])
                    byte_count = _parse_swift_int(f_args["byteCount"])
                    sha256 = _parse_swift_string(f_args["sha256"])
                else:
                    raise ValueError(f"Unsupported file descriptor in {model_id}: {file_expr[:80]!r}")

                validate_relative_path(rel_path)
                validate_url(url)
                if byte_count <= 0:
                    raise ValueError(f"Invalid byteCount {byte_count} for {model_id}/{rel_path}")
                if not re.fullmatch(r"[0-9a-f]{64}", sha256):
                    raise ValueError(f"Invalid sha256 {sha256!r} for {model_id}/{rel_path}")

                files.append({
                    "relativePath": rel_path,
                    "url": url,
                    "byteCount": byte_count,
                    "sha256": sha256,
                })
                comp_bytes += byte_count

            components.append({
                "name": comp_name,
                "packageName": pkg_name,
                "downloadBytes": comp_bytes,
                "files": files,
            })
            total_bytes += comp_bytes

        download_models.append({
            "id": model_id,
            "displayName": display_name,
            "version": version,
            "downloadBytes": total_bytes,
            "isBundleEligible": total_bytes <= byte_limit,
            "license": license_info,
            "components": components,
        })

    return byte_limit, download_models


def parse_notices(notices_path: Path) -> dict[str, str]:
    src = notices_path.read_text(encoding="utf-8")

    def extract_multiline(var_name: str) -> str:
        m = re.search(rf'\blet\s+{re.escape(var_name)}\s*=\s*"""\n(.*?)\n([ \t]*)"""', src, re.DOTALL)
        if not m:
            raise ValueError(f"Could not extract multiline string '{var_name}' from {notices_path}")
        raw_body = m.group(1)
        indent = m.group(2)
        out_lines = []
        for line in raw_body.split("\n"):
            if line == "":
                out_lines.append("")
            elif line.startswith(indent):
                out_lines.append(line[len(indent) :])
            else:
                out_lines.append(line)
        return "\n".join(out_lines)

    apache2 = extract_multiline("apache2LicenseText")
    map_match = re.search(r"noticesByID\s*:\s*\[String\s*:\s*String\]\s*=\s*\[(.*?)\]", src, re.DOTALL)
    if not map_match:
        raise ValueError(f"Could not find noticesByID in {notices_path}")

    notices: dict[str, str] = {}
    for key, var_name in re.findall(r'"([^"]+)"\s*:\s*([A-Za-z_][A-Za-z0-9_]*)', map_match.group(1)):
        text = extract_multiline(var_name).replace(r"\(apache2LicenseText)", apache2)
        if not text.strip():
            raise ValueError(f"Extracted empty notice for '{key}'")
        notices[key] = text
    return notices


# ---------------------------------------------------------------------------
# Fetching & hashing
# ---------------------------------------------------------------------------

class AllowlistedRedirectHandler(urllib.request.HTTPRedirectHandler):
    def __init__(self, max_redirects: int = MAX_REDIRECTS) -> None:
        super().__init__()
        self.max_redirects = max_redirects

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        hops = getattr(req, "_lutty_redirect_hops", 0) + 1
        if hops > self.max_redirects:
            raise ValueError(f"Too many redirects (> {self.max_redirects}) while fetching {req.full_url}")
        target = urllib.parse.urljoin(req.full_url, newurl)
        validate_url(target)
        redirected = super().redirect_request(req, fp, code, msg, headers, target)
        if redirected is not None:
            redirected._lutty_redirect_hops = hops
        return redirected


def download_with_allowlist(
    url: str,
    dest_path: Path,
    *,
    expected_bytes: int | None = None,
    max_redirects: int = MAX_REDIRECTS,
    retries: int = 3,
    retry_delay: float = 2.0,
) -> None:
    validate_url(url)
    opener = urllib.request.build_opener(
        AllowlistedRedirectHandler(max_redirects=max_redirects),
        urllib.request.HTTPSHandler(context=ssl.create_default_context()),
    )
    last_error: Exception | None = None
    for attempt in range(retries + 1):
        try:
            req = urllib.request.Request(url, headers={"User-Agent": "LuttyModelFetcher/1.0"})
            req._lutty_redirect_hops = 0  # type: ignore[attr-defined]
            with opener.open(req, timeout=60) as resp:
                validate_url(resp.geturl())
                written = 0
                with open(dest_path, "wb") as out:
                    while True:
                        chunk = resp.read(1024 * 1024)
                        if not chunk:
                            break
                        written += len(chunk)
                        if expected_bytes is not None and written > expected_bytes:
                            raise RuntimeError(
                                f"Download exceeded expected size ({expected_bytes} bytes) for {url}"
                            )
                        out.write(chunk)
            return
        except ValueError:
            raise
        except urllib.error.HTTPError as exc:
            last_error = exc
            if 400 <= exc.code < 500 and exc.code != 429:
                raise
        except (urllib.error.URLError, TimeoutError, OSError) as exc:
            last_error = exc
        if attempt < retries:
            time.sleep(retry_delay)
    if last_error is not None:
        raise last_error


def sha256_regular_file(path: Path) -> tuple[str, int] | None:
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None
    if not stat.S_ISREG(st.st_mode):
        raise ValueError(f"Refusing non-regular file or symlink: {path}")
    h = hashlib.sha256()
    total = 0
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
            total += len(chunk)
    return h.hexdigest(), total


def select_bundle_models(
    manifest_path: Path,
    selected_ids: Sequence[str] | None = None,
) -> tuple[int, list[dict[str, Any]]]:
    byte_limit, all_download_models = parse_manifest(manifest_path)
    by_id = {m["id"]: m for m in all_download_models}
    if selected_ids:
        selected: list[dict[str, Any]] = []
        seen: set[str] = set()
        for mid in selected_ids:
            if mid not in by_id:
                raise ValueError(f"Unknown downloadable model ID '{mid}' in ModelManifest.swift")
            m = by_id[mid]
            if m["downloadBytes"] > byte_limit:
                raise ValueError(
                    f"Model '{mid}' payload ({m['downloadBytes']} bytes) exceeds the <= {byte_limit} byte bundling limit."
                )
            if mid not in seen:
                seen.add(mid)
                selected.append(m)
    else:
        selected = [m for m in all_download_models if m["downloadBytes"] <= byte_limit]

    for m in selected:
        if m["downloadBytes"] > byte_limit:
            raise ValueError(
                f"Model '{m['id']}' ({m['downloadBytes']} bytes) exceeds bundling limit ({byte_limit} bytes)."
            )
    return byte_limit, selected


def fetch_models(
    repo_root: Path,
    *,
    cache_root: Path | None = None,
    selected_ids: Sequence[str] | None = None,
    check_only: bool = False,
    print_json: bool = False,
) -> dict[str, Any]:
    """Fetch and SHA-256 verify bundle-eligible models into cache_root."""
    manifest_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelManifest.swift"
    resolved_cache = (
        cache_root
        or Path(os.environ.get("LUTTY_BUILD_MODELS_CACHE", "~/Library/Caches/Lutty/BuildModels"))
    ).expanduser().resolve()

    byte_limit, selected = select_bundle_models(manifest_path, selected_ids)
    payload: dict[str, Any] = {
        "cacheRoot": str(resolved_cache),
        "byteLimit": byte_limit,
        "models": selected,
    }
    if print_json:
        print(json.dumps(payload, indent=2, sort_keys=True))
        return payload

    reused_count = 0
    downloaded_count = 0
    downloaded_bytes = 0

    for m in selected:
        mid = m["id"]
        ver = m["version"]
        for comp in m["components"]:
            pkg_name = comp["packageName"]
            for f in comp["files"]:
                rel = f["relativePath"]
                url = f["url"]
                expected_bytes = f["byteCount"]
                expected_sha = f["sha256"]
                validate_url(url)
                validate_relative_path(rel)

                dest = resolved_cache / mid / ver / "packages" / pkg_name / rel
                existing = sha256_regular_file(dest)
                if existing is not None:
                    actual_sha, actual_bytes = existing
                    if actual_bytes == expected_bytes and actual_sha == expected_sha:
                        reused_count += 1
                        continue
                    if check_only:
                        raise RuntimeError(
                            f"Mismatch for cached file {dest}: size {actual_bytes}/{expected_bytes}, "
                            f"sha256 {actual_sha}/{expected_sha}"
                        )
                    print(f"[models] Re-downloading invalid cached file: {mid}/{pkg_name}/{rel}", file=sys.stderr)
                elif check_only:
                    raise RuntimeError(f"Missing cached file: {dest}")

                dest.parent.mkdir(parents=True, exist_ok=True)
                fd, tmp_name = tempfile.mkstemp(prefix=".download-", suffix=".tmp", dir=str(dest.parent))
                os.close(fd)
                tmp_path = Path(tmp_name)
                try:
                    print(
                        f"[models] Downloading {mid}/{pkg_name}/{rel} ({expected_bytes} bytes)…",
                        file=sys.stderr,
                    )
                    download_with_allowlist(url, tmp_path, expected_bytes=expected_bytes)
                    verified = sha256_regular_file(tmp_path)
                    if verified is None:
                        raise RuntimeError(f"Download produced no file for {url}")
                    actual_sha, actual_bytes = verified
                    if actual_bytes != expected_bytes:
                        raise RuntimeError(
                            f"Size mismatch for {mid}/{pkg_name}/{rel}: expected {expected_bytes}, got {actual_bytes}"
                        )
                    if actual_sha != expected_sha:
                        raise RuntimeError(
                            f"SHA-256 mismatch for {mid}/{pkg_name}/{rel}: expected {expected_sha}, got {actual_sha}"
                        )
                    os.chmod(tmp_path, 0o644)
                    os.replace(tmp_path, dest)
                    downloaded_count += 1
                    downloaded_bytes += actual_bytes
                except Exception:
                    try:
                        tmp_path.unlink()
                    except OSError:
                        pass
                    raise

    mode = "Verified offline" if check_only else "Ready"
    print(
        f"[models] {mode}: {len(selected)} model(s) in {resolved_cache} "
        f"(reused {reused_count} file(s), downloaded {downloaded_count} file(s) / {downloaded_bytes} bytes).",
        file=sys.stderr,
    )
    payload["reusedCount"] = reused_count
    payload["downloadedCount"] = downloaded_count
    payload["downloadedBytes"] = downloaded_bytes
    return payload


# ---------------------------------------------------------------------------
# Core ML compilation, deterministic receipts & .models-stamp in-place sync
# ---------------------------------------------------------------------------

def copy_clean_tree(src_dir: Path, dst_dir: Path) -> None:
    src_st = os.lstat(src_dir)
    if not stat.S_ISDIR(src_st.st_mode):
        raise ValueError(f"Refusing non-directory or symlink source: {src_dir}")
    dst_dir.mkdir(parents=True, exist_ok=True)
    os.chmod(dst_dir, 0o755)
    for name in sorted(os.listdir(src_dir)):
        if name == ".DS_Store":
            continue
        s = src_dir / name
        d = dst_dir / name
        st = os.lstat(s)
        if stat.S_ISLNK(st.st_mode):
            raise ValueError(f"Refusing symlink in bundled model tree: {s}")
        if stat.S_ISDIR(st.st_mode):
            copy_clean_tree(s, d)
        elif stat.S_ISREG(st.st_mode):
            shutil.copyfile(s, d)
            os.chmod(d, 0o644)
        else:
            raise ValueError(f"Refusing non-regular entry in bundled model tree: {s}")


def compute_installation_tree_digest(install_dir: Path) -> tuple[str, int]:
    entries: list[tuple[str, Path]] = []

    def walk(root: Path, prefix: str) -> None:
        st = os.lstat(root)
        if not stat.S_ISDIR(st.st_mode):
            raise ValueError(f"Expected regular directory: {root}")
        for name in sorted(os.listdir(root)):
            child = root / name
            cst = os.lstat(child)
            rel = f"{prefix}/{name}" if prefix else name
            if stat.S_ISREG(cst.st_mode):
                entries.append((rel, child))
            elif stat.S_ISDIR(cst.st_mode):
                walk(child, rel)
            else:
                raise ValueError(f"Unexpected non-regular entry in compiled tree: {rel}")

    walk(install_dir / "compiled", "")
    assets_dir = install_dir / "assets"
    if os.path.lexists(assets_dir):
        ast = os.lstat(assets_dir)
        if not stat.S_ISDIR(ast.st_mode):
            raise ValueError(f"assets/ is not a regular directory: {assets_dir}")
        walk(assets_dir, "assets")

    entries.sort(key=lambda item: item[0].encode("utf-8"))
    h = hashlib.sha256()
    total_bytes = 0
    for rel, path in entries:
        res = sha256_regular_file(path)
        assert res is not None
        digest, size = res
        h.update(rel.encode("utf-8"))
        h.update(b"\x00")
        h.update(digest.encode("utf-8"))
        h.update(b"\n")
        total_bytes += size
    return h.hexdigest(), total_bytes


def tree_regular_byte_count(root: Path) -> int:
    st = os.lstat(root)
    if stat.S_ISLNK(st.st_mode):
        raise ValueError(f"Refusing symlink in staged model directory: {root}")
    if stat.S_ISREG(st.st_mode):
        return st.st_size
    if not stat.S_ISDIR(st.st_mode):
        raise ValueError(f"Unexpected non-regular entry in staged model directory: {root}")
    total = 0
    for name in sorted(os.listdir(root)):
        total += tree_regular_byte_count(root / name)
    return total


def normalize_macos_version(raw: str) -> str:
    parts = raw.strip().split(".")
    while len(parts) < 3:
        parts.append("0")
    return ".".join(parts[:3])


def _host_macos_versions() -> tuple[str, str]:
    product_version = normalize_macos_version(
        subprocess.check_output(["/usr/bin/sw_vers", "-productVersion"], text=True)
    )
    build_version = subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip()
    return product_version, build_version


def compile_mlpackage(package_dir: Path, output_mlmodelc: Path, use_coremlcompiler: bool) -> None:
    if output_mlmodelc.exists():
        shutil.rmtree(output_mlmodelc)
    output_mlmodelc.parent.mkdir(parents=True, exist_ok=True)

    if use_coremlcompiler:
        with tempfile.TemporaryDirectory(dir=str(output_mlmodelc.parent)) as tmp_out:
            subprocess.run(
                ["/usr/bin/xcrun", "coremlcompiler", "compile", str(package_dir), tmp_out],
                check=True,
            )
            stem = package_dir.stem
            produced = Path(tmp_out) / f"{stem}.mlmodelc"
            if not produced.is_dir():
                matches = [p for p in Path(tmp_out).iterdir() if p.suffix == ".mlmodelc" and p.is_dir()]
                if len(matches) != 1:
                    raise RuntimeError(f"coremlcompiler produced unexpected output in {tmp_out}")
                produced = matches[0]
            copy_clean_tree(produced, output_mlmodelc)
    else:
        swift_code = (
            "import CoreML\n"
            "import Foundation\n"
            "let args = CommandLine.arguments\n"
            "guard args.count == 3 else {\n"
            "    FileHandle.standardError.write(Data(\"usage: <package> <dest>\\n\".utf8))\n"
            "    exit(2)\n"
            "}\n"
            "let src = URL(fileURLWithPath: args[1], isDirectory: true)\n"
            "let dst = URL(fileURLWithPath: args[2], isDirectory: true)\n"
            "let compiled = try MLModel.compileModel(at: src)\n"
            "defer { try? FileManager.default.removeItem(at: compiled) }\n"
            "if FileManager.default.fileExists(atPath: dst.path) {\n"
            "    try FileManager.default.removeItem(at: dst)\n"
            "}\n"
            "try FileManager.default.copyItem(at: compiled, to: dst)\n"
        )
        with tempfile.TemporaryDirectory(dir=str(output_mlmodelc.parent)) as tmp_out:
            raw_compiled = Path(tmp_out) / "compiled.mlmodelc"
            subprocess.run(
                ["/usr/bin/xcrun", "swift", "-", str(package_dir), str(raw_compiled)],
                input=swift_code,
                text=True,
                check=True,
            )
            copy_clean_tree(raw_compiled, output_mlmodelc)


def compute_models_stamp(
    repo_root: Path,
    *,
    product_version: str | None = None,
    build_version: str | None = None,
) -> str:
    """Compute a deterministic stamp over ModelManifest.swift, ModelNotices.swift, and macOS build."""
    if product_version is None or build_version is None:
        pv, bv = _host_macos_versions()
        product_version = product_version or pv
        build_version = build_version or bv

    manifest_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelManifest.swift"
    notices_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelNotices.swift"

    h = hashlib.sha256()
    h.update(f"lutty-models-{MODELS_STAGING_SCHEMA}\n".encode("utf-8"))
    h.update(f"{product_version}\n{build_version}\n".encode("utf-8"))
    for p in (manifest_path, notices_path):
        if not p.is_file():
            raise FileNotFoundError(f"Required model source file missing: {p}")
        h.update(p.name.encode("utf-8"))
        h.update(b"\x00")
        h.update(p.read_bytes())
        h.update(b"\n")
    return h.hexdigest()


def stage_models(
    repo_root: Path,
    staged_root: Path,
    *,
    cache_root: Path | None = None,
    selected_ids: Sequence[str] | None = None,
    fetch_first: bool = True,
) -> list[dict[str, Any]]:
    """Compile (with persistent cache) and stage bundled Core ML models into `staged_root`."""
    resolved_cache = (
        cache_root
        or Path(os.environ.get("LUTTY_BUILD_MODELS_CACHE", "~/Library/Caches/Lutty/BuildModels"))
    ).expanduser().resolve()

    if fetch_first:
        meta = fetch_models(repo_root, cache_root=resolved_cache, selected_ids=selected_ids)
        byte_limit = int(meta["byteLimit"])
        models = meta["models"]
    else:
        manifest_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelManifest.swift"
        byte_limit, models = select_bundle_models(manifest_path, selected_ids)

    notices = parse_notices(repo_root / "Sources" / "LuttyMLRuntime" / "ModelNotices.swift")
    product_version, build_version = _host_macos_versions()
    use_coremlcompiler = (
        subprocess.run(
            ["/usr/bin/xcrun", "--find", "coremlcompiler"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        ).returncode
        == 0
    )
    compiler_label = "coremlcompiler" if use_coremlcompiler else "swift-coreml"

    if staged_root.exists():
        shutil.rmtree(staged_root)
    staged_root.mkdir(parents=True, exist_ok=True)
    os.chmod(staged_root, 0o755)

    staged_summary: list[dict[str, Any]] = []

    for model in models:
        model_id = model["id"]
        version = model["version"]
        download_bytes = int(model["downloadBytes"])
        if download_bytes > byte_limit:
            raise RuntimeError(
                f"Model '{model_id}' manifest payload ({download_bytes} bytes) exceeds <= {byte_limit} byte limit."
            )

        file_digests: dict[str, str] = {}
        for comp in model["components"]:
            for f in comp["files"]:
                file_digests[f"{comp['packageName']}/{f['relativePath']}"] = f["sha256"]

        compiled_cache_dir = resolved_cache / "compiled" / model_id / version / f"{product_version}-{build_version}"
        key_file = compiled_cache_dir / ".compile-key.json"
        digest_cache_file = compiled_cache_dir / ".tree-digest.json"
        expected_key = {
            "compiler": compiler_label,
            "components": [c["name"] for c in model["components"]],
            "fileDigests": file_digests,
            "macOSBuild": build_version,
            "macOSVersion": product_version,
        }

        resolved_cache.mkdir(parents=True, exist_ok=True)
        lock_path = resolved_cache / f".compile-{model_id}-{version}.lock"
        cached_digest_meta: dict[str, Any] | None = None

        with open(lock_path, "a+", encoding="utf-8") as lock_file:
            fcntl.flock(lock_file.fileno(), fcntl.LOCK_EX)
            try:
                cache_hit = False
                if key_file.is_file():
                    try:
                        if json.loads(key_file.read_text(encoding="utf-8")) == expected_key:
                            cache_hit = all(
                                (compiled_cache_dir / f"{c['name']}.mlmodelc").is_dir()
                                and not (compiled_cache_dir / f"{c['name']}.mlmodelc").is_symlink()
                                for c in model["components"]
                            )
                    except Exception:
                        cache_hit = False

                if cache_hit:
                    print(f"[models] Reusing compiled Core ML cache for {model_id} ({version})", file=sys.stderr)
                    if digest_cache_file.is_file():
                        try:
                            cached_digest_meta = json.loads(digest_cache_file.read_text(encoding="utf-8"))
                        except Exception:
                            cached_digest_meta = None
                else:
                    print(
                        f"[models] Compiling Core ML model {model_id} ({version}) via {compiler_label}…",
                        file=sys.stderr,
                    )
                    compiled_cache_dir.parent.mkdir(parents=True, exist_ok=True)
                    tmp_cache = Path(
                        tempfile.mkdtemp(prefix=f".compile-{model_id}-", dir=str(compiled_cache_dir.parent))
                    )
                    try:
                        for comp in model["components"]:
                            pkg_dir = resolved_cache / model_id / version / "packages" / comp["packageName"]
                            if not pkg_dir.is_dir():
                                raise RuntimeError(f"Missing cached package directory: {pkg_dir}")
                            compile_mlpackage(pkg_dir, tmp_cache / f"{comp['name']}.mlmodelc", use_coremlcompiler)
                        (tmp_cache / ".compile-key.json").write_text(
                            json.dumps(expected_key, indent=2, sort_keys=True) + "\n",
                            encoding="utf-8",
                        )
                        os.chmod(tmp_cache / ".compile-key.json", 0o644)
                        if compiled_cache_dir.exists():
                            shutil.rmtree(compiled_cache_dir)
                        os.replace(tmp_cache, compiled_cache_dir)
                    except Exception:
                        shutil.rmtree(tmp_cache, ignore_errors=True)
                        raise

                model_stage_dir = staged_root / model_id
                install_stage_dir = model_stage_dir / version
                compiled_stage_dir = install_stage_dir / "compiled"
                compiled_stage_dir.mkdir(parents=True, exist_ok=True)
                os.chmod(model_stage_dir, 0o755)
                os.chmod(install_stage_dir, 0o755)
                os.chmod(compiled_stage_dir, 0o755)

                for comp in model["components"]:
                    copy_clean_tree(
                        compiled_cache_dir / f"{comp['name']}.mlmodelc",
                        compiled_stage_dir / f"{comp['name']}.mlmodelc",
                    )

                if cached_digest_meta and "treeDigest" in cached_digest_meta and "compiledBytes" in cached_digest_meta:
                    tree_digest = str(cached_digest_meta["treeDigest"])
                    compiled_bytes = int(cached_digest_meta["compiledBytes"])
                    installed_at = str(
                        cached_digest_meta.get(
                            "installedAt",
                            datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"),
                        )
                    )
                else:
                    tree_digest, compiled_bytes = compute_installation_tree_digest(install_stage_dir)
                    installed_at = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")
                    digest_cache_file.write_text(
                        json.dumps(
                            {
                                "treeDigest": tree_digest,
                                "compiledBytes": compiled_bytes,
                                "installedAt": installed_at,
                            },
                            indent=2,
                            sort_keys=True,
                        )
                        + "\n",
                        encoding="utf-8",
                    )
                    os.chmod(digest_cache_file, 0o644)
            finally:
                fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)

        notice_id = model["license"].get("noticeID") or model_id
        if notice_id not in notices:
            raise RuntimeError(f"Missing notice text for '{notice_id}' in ModelNotices.swift")
        notice_path = install_stage_dir / "NOTICE.txt"
        notice_bytes = notices[notice_id].encode("utf-8")
        notice_path.write_bytes(notice_bytes)
        os.chmod(notice_path, 0o644)

        installed_bytes = compiled_bytes + len(notice_bytes)
        receipt = {
            "architecture": "arm64",
            "fileDigests": file_digests,
            "installedAt": installed_at,
            "installedBytes": installed_bytes,
            "licenseSPDX": model["license"]["spdx"],
            "macOSVersion": product_version,
            "modelID": model_id,
            "schemaVersion": 1,
            "treeDigest": tree_digest,
            "version": version,
        }
        receipt_path = install_stage_dir / "receipt.json"
        receipt_path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        os.chmod(receipt_path, 0o644)

        active_path = model_stage_dir / "active.json"
        active_path.write_text(
            json.dumps({"directory": version, "version": version}, indent=2, sort_keys=True) + "\n",
            encoding="utf-8",
        )
        os.chmod(active_path, 0o644)

        packaged_bytes = tree_regular_byte_count(model_stage_dir)
        if packaged_bytes > byte_limit:
            raise RuntimeError(
                f"Packaged bundled model '{model_id}' ({packaged_bytes} bytes) exceeds <= {byte_limit} byte guard!"
            )
        print(
            f"[models] Staged bundled model {model_id} ({version}): "
            f"{packaged_bytes} bytes (<= {byte_limit})",
            file=sys.stderr,
        )
        staged_summary.append({
            "id": model_id,
            "version": version,
            "packagedBytes": packaged_bytes,
            "treeDigest": tree_digest,
        })

    return staged_summary


@dataclass(frozen=True)
class ModelsSyncResult:
    stamp: str
    cache_hit: bool
    model_ids: tuple[str, ...]


def _models_dir_matches_stamp(models_dir: Path, expected_stamp: str, expected_ids: Sequence[str]) -> bool:
    stamp_file = models_dir / MODELS_STAMP_FILENAME
    if not stamp_file.is_file():
        return False
    if stamp_file.read_text(encoding="utf-8").strip() != expected_stamp:
        return False
    return all((models_dir / mid / "active.json").is_file() for mid in expected_ids)


def sync_bundled_models(
    repo_root: Path,
    app_models_dir: Path,
    *,
    cli_models_bundle_dir: Path | None = None,
    cache_root: Path | None = None,
    use_cache: bool = True,
    write_stamp: bool = True,
    dry_run: bool = False,
    stager=stage_models,
    product_version: str | None = None,
    build_version: str | None = None,
) -> ModelsSyncResult:
    """Sync bundled Core ML models into `Lutty.app` (and optionally `Lutty_Models.bundle`) with `.models-stamp` caching."""
    manifest_path = repo_root / "Sources" / "LuttyMLRuntime" / "ModelManifest.swift"
    _, selected = select_bundle_models(manifest_path)
    model_ids = tuple(m["id"] for m in selected)
    stamp = compute_models_stamp(
        repo_root,
        product_version=product_version,
        build_version=build_version,
    )

    app_hit = use_cache and _models_dir_matches_stamp(app_models_dir, stamp, model_ids)
    cli_models_inner = (
        cli_models_bundle_dir / "Contents" / "Resources" / "Models"
        if cli_models_bundle_dir is not None
        else None
    )
    cli_hit = (
        True
        if cli_models_inner is None
        else (use_cache and _models_dir_matches_stamp(cli_models_inner, stamp, model_ids))
    )

    if app_hit and cli_hit:
        return ModelsSyncResult(stamp=stamp, cache_hit=True, model_ids=model_ids)

    if dry_run:
        return ModelsSyncResult(stamp=stamp, cache_hit=False, model_ids=model_ids)

    # If app_models_dir already matches and only cli_models_bundle_dir needs syncing, copy directly!
    if app_hit and cli_models_inner is not None and not cli_hit:
        assert cli_models_bundle_dir is not None
        if cli_models_bundle_dir.exists():
            shutil.rmtree(cli_models_bundle_dir)
        cli_models_inner.mkdir(parents=True, exist_ok=True)
        subprocess.run(["/usr/bin/ditto", str(app_models_dir), str(cli_models_inner)], check=True)
        if not write_stamp:
            (cli_models_inner / MODELS_STAMP_FILENAME).unlink(missing_ok=True)
        return ModelsSyncResult(stamp=stamp, cache_hit=True, model_ids=model_ids)

    with tempfile.TemporaryDirectory(prefix="lutty-models-stage-") as tmp:
        staged = Path(tmp) / "staged-models"
        stager(repo_root, staged, cache_root=cache_root)

        if app_models_dir.exists():
            shutil.rmtree(app_models_dir)
        app_models_dir.mkdir(parents=True, exist_ok=True)
        subprocess.run(["/usr/bin/ditto", str(staged), str(app_models_dir)], check=True)
        if write_stamp:
            stamp_file = app_models_dir / MODELS_STAMP_FILENAME
            stamp_file.write_text(f"{stamp}\n", encoding="utf-8")
            os.chmod(stamp_file, 0o644)

        if cli_models_bundle_dir is not None and cli_models_inner is not None:
            if cli_models_bundle_dir.exists():
                shutil.rmtree(cli_models_bundle_dir)
            cli_models_inner.mkdir(parents=True, exist_ok=True)
            subprocess.run(["/usr/bin/ditto", str(staged), str(cli_models_inner)], check=True)
            if write_stamp:
                c_stamp = cli_models_inner / MODELS_STAMP_FILENAME
                c_stamp.write_text(f"{stamp}\n", encoding="utf-8")
                os.chmod(c_stamp, 0o644)

    return ModelsSyncResult(stamp=stamp, cache_hit=False, model_ids=model_ids)
