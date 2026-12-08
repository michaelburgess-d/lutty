#!/bin/bash
set -euo pipefail

script_dir=$(cd "$(dirname "$0")" && pwd -P)
repo_root=$(cd "$script_dir/.." && pwd -P)
manifest_path="$repo_root/Sources/LuttyMLRuntime/ModelManifest.swift"
cache_root=${LUTTY_BUILD_MODELS_CACHE:-"$HOME/Library/Caches/Lutty/BuildModels"}

exec /usr/bin/python3 -I - "$manifest_path" "$cache_root" "$@" <<'PY'
from __future__ import annotations
import hashlib
import json
import os
import re
import ssl
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

ALLOWED_EXACT_HOSTS = {"huggingface.co", "github.com"}
ALLOWED_SUFFIX_HOSTS = (".hf.co", ".githubusercontent.com")
MAX_REDIRECTS = 5


def usage():
    print(
        "Usage: Scripts/fetch-models.sh [--model <id>]... [--print-json] [--check-only]\n"
        "\n"
        "Downloads and SHA-256-verifies all <= 100 MB Core ML models declared in\n"
        "Sources/LuttyMLRuntime/ModelManifest.swift into:\n"
        "  ${LUTTY_BUILD_MODELS_CACHE:-$HOME/Library/Caches/Lutty/BuildModels}\n",
        file=sys.stderr,
    )


def strip_swift_comments(src: str) -> str:
    """Strip // and /* */ comments while preserving string literals."""
    out = []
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


def find_matching(src: str, open_index: int, open_ch: str, close_ch: str) -> int:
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


def split_top_level(body: str) -> list[str]:
    items = []
    cur = []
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


def parse_labeled_args(arg_body: str) -> dict[str, str]:
    result: dict[str, str] = {}
    for entry in split_top_level(arg_body):
        m = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)\s*:\s*(.*)$", entry, re.DOTALL)
        if not m:
            raise ValueError(f"Expected labeled argument, got: {entry[:80]!r}")
        result[m.group(1)] = m.group(2).strip()
    return result


def parse_swift_string(expr: str) -> str:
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


def parse_swift_int(expr: str) -> int:
    cleaned = expr.strip().replace("_", "")
    return int(cleaned, 10)


def unwrap_call(expr: str, prefix: str) -> str:
    expr = expr.strip()
    if not expr.startswith(prefix):
        raise ValueError(f"Expected {prefix}..., got: {expr[:80]!r}")
    open_idx = expr.find("(", len(prefix) - 1)
    close_idx = find_matching(expr, open_idx, "(", ")")
    return expr[open_idx + 1 : close_idx]


def unwrap_array(expr: str) -> list[str]:
    expr = expr.strip()
    if not expr.startswith("["):
        raise ValueError(f"Expected array literal, got: {expr[:80]!r}")
    close_idx = find_matching(expr, 0, "[", "]")
    return split_top_level(expr[1:close_idx])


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
            req._lutty_redirect_hops = 0
            with opener.open(req, timeout=60) as resp:
                final_url = resp.geturl()
                validate_url(final_url)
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


def validate_single_component(value: str, label: str) -> None:
    if not value or "/" in value or "\\" in value or "\0" in value or value in {".", ".."}:
        raise ValueError(f"Unsafe {label}: {value!r}")


def validate_relative_path(rel: str) -> None:
    if not rel or rel.startswith("/") or rel.startswith("~") or "\\" in rel or "\0" in rel:
        raise ValueError(f"Unsafe relativePath: {rel!r}")
    parts = rel.split("/")
    for part in parts:
        if not part or part in {".", ".."}:
            raise ValueError(f"Unsafe relativePath: {rel!r}")


def parse_manifest(manifest_path: Path) -> tuple[int, list[dict]]:
    raw = manifest_path.read_text(encoding="utf-8")
    clean = strip_swift_comments(raw)

    limit_match = re.search(
        r"bundledModelByteLimit\s*:\s*Int64\s*=\s*([0-9_]+)", clean
    )
    if not limit_match:
        raise ValueError(f"Could not find bundledModelByteLimit in {manifest_path}")
    byte_limit = parse_swift_int(limit_match.group(1))

    models_match = re.search(r"static\s+let\s+models\s*:\s*\[ModelDescriptor\]\s*=\s*\[", clean)
    if not models_match:
        raise ValueError(f"Could not find ModelManifest.models array in {manifest_path}")
    arr_start = models_match.end() - 1
    arr_end = find_matching(clean, arr_start, "[", "]")
    model_entries = split_top_level(clean[arr_start + 1 : arr_end])

    download_models = []
    for entry in model_entries:
        args = parse_labeled_args(unwrap_call(entry, ".init("))
        model_id = parse_swift_string(args["id"])
        display_name = parse_swift_string(args["displayName"])
        delivery_expr = args["delivery"]
        if not delivery_expr.startswith(".download("):
            continue

        validate_single_component(model_id, "model ID")
        dl_inner = unwrap_call(delivery_expr, ".download(")
        pkg_args = parse_labeled_args(unwrap_call(dl_inner, ".init("))
        version = parse_swift_string(pkg_args["version"])
        validate_single_component(version, "version")

        lic_args = parse_labeled_args(unwrap_call(pkg_args["license"], ".init("))
        license_info = {
            "spdx": parse_swift_string(lic_args["spdx"]),
            "upstreamURL": parse_swift_string(lic_args["upstreamURL"]),
            "noticeFile": parse_swift_string(lic_args["noticeFile"]),
            "copyright": parse_swift_string(lic_args["copyright"]) if "copyright" in lic_args else "",
            "noticeID": parse_swift_string(lic_args["noticeID"]) if "noticeID" in lic_args else model_id,
        }

        components = []
        total_bytes = 0
        for comp_expr in unwrap_array(pkg_args["components"]):
            comp_args = parse_labeled_args(unwrap_call(comp_expr, ".init("))
            comp_name = parse_swift_string(comp_args["name"])
            pkg_name = parse_swift_string(comp_args["packageName"])
            validate_single_component(comp_name, "component name")
            validate_single_component(pkg_name, "package name")

            files = []
            comp_bytes = 0
            for file_expr in unwrap_array(comp_args["files"]):
                file_expr = file_expr.strip()
                if file_expr.startswith("hfFile("):
                    f_args = parse_labeled_args(unwrap_call(file_expr, "hfFile("))
                    repo = parse_swift_string(f_args["repo"])
                    revision = parse_swift_string(f_args["revision"])
                    f_pkg = parse_swift_string(f_args["packageName"])
                    rel_path = parse_swift_string(f_args["relativePath"])
                    byte_count = parse_swift_int(f_args["byteCount"])
                    sha256 = parse_swift_string(f_args["sha256"])
                    url = f"https://huggingface.co/{repo}/resolve/{revision}/{f_pkg}/{rel_path}"
                elif file_expr.startswith(".init("):
                    f_args = parse_labeled_args(unwrap_call(file_expr, ".init("))
                    rel_path = parse_swift_string(f_args["relativePath"])
                    url = parse_swift_string(f_args["url"])
                    byte_count = parse_swift_int(f_args["byteCount"])
                    sha256 = parse_swift_string(f_args["sha256"])
                else:
                    raise ValueError(f"Unsupported file descriptor in {model_id}: {file_expr[:80]!r}")

                validate_relative_path(rel_path)
                validate_url(url)
                if byte_count <= 0:
                    raise ValueError(f"Invalid byteCount {byte_count} for {model_id}/{rel_path}")
                if not re.fullmatch(r"[0-9a-f]{64}", sha256):
                    raise ValueError(f"Invalid sha256 {sha256!r} for {model_id}/{rel_path}")

                files.append(
                    {
                        "relativePath": rel_path,
                        "url": url,
                        "byteCount": byte_count,
                        "sha256": sha256,
                    }
                )
                comp_bytes += byte_count

            components.append(
                {
                    "name": comp_name,
                    "packageName": pkg_name,
                    "downloadBytes": comp_bytes,
                    "files": files,
                }
            )
            total_bytes += comp_bytes

        download_models.append(
            {
                "id": model_id,
                "displayName": display_name,
                "version": version,
                "downloadBytes": total_bytes,
                "isBundleEligible": total_bytes <= byte_limit,
                "license": license_info,
                "components": components,
            }
        )

    return byte_limit, download_models


def hash_regular_file(path: Path) -> tuple[str, int] | None:
    try:
        st = os.lstat(path)
    except FileNotFoundError:
        return None
    if not os.path.isfile(path) or os.path.islink(path):
        raise ValueError(f"Refusing non-regular file or symlink in cache: {path}")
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


def main(argv: list[str]) -> int:
    manifest_path = Path(argv[0])
    cache_root = Path(argv[1]).expanduser().resolve()
    args = argv[2:]

    selected_ids: list[str] = []
    print_json = False
    check_only = False

    i = 0
    while i < len(args):
        arg = args[i]
        if arg in {"-h", "--help"}:
            usage()
            return 0
        elif arg == "--print-json":
            print_json = True
        elif arg == "--check-only":
            check_only = True
        elif arg == "--model":
            if i + 1 >= len(args):
                print("Missing argument for --model", file=sys.stderr)
                return 2
            selected_ids.append(args[i + 1])
            i += 1
        elif arg.startswith("--model="):
            selected_ids.append(arg.split("=", 1)[1])
        else:
            print(f"Unknown option: {arg}", file=sys.stderr)
            usage()
            return 2
        i += 1

    byte_limit, all_download_models = parse_manifest(manifest_path)
    by_id = {m["id"]: m for m in all_download_models}

    if selected_ids:
        selected = []
        seen = set()
        for mid in selected_ids:
            if mid not in by_id:
                print(f"Error: unknown downloadable model ID '{mid}' in ModelManifest.swift", file=sys.stderr)
                return 1
            m = by_id[mid]
            if m["downloadBytes"] > byte_limit:
                print(
                    f"Error: model '{mid}' payload ({m['downloadBytes']} bytes) exceeds the "
                    f"<= {byte_limit} byte bundling limit.",
                    file=sys.stderr,
                )
                return 1
            if mid not in seen:
                seen.add(mid)
                selected.append(m)
    else:
        selected = [m for m in all_download_models if m["downloadBytes"] <= byte_limit]

    # Enforce per-model <= 100 MB guard on every selected model.
    for m in selected:
        if m["downloadBytes"] > byte_limit:
            print(
                f"Error: model '{m['id']}' ({m['downloadBytes']} bytes) exceeds bundling limit ({byte_limit} bytes).",
                file=sys.stderr,
            )
            return 1

    if print_json:
        print(
            json.dumps(
                {
                    "cacheRoot": str(cache_root),
                    "byteLimit": byte_limit,
                    "models": selected,
                },
                indent=2,
                sort_keys=True,
            )
        )
        return 0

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

                dest = cache_root / mid / ver / "packages" / pkg_name / rel
                existing = hash_regular_file(dest)
                if existing is not None:
                    actual_sha, actual_bytes = existing
                    if actual_bytes == expected_bytes and actual_sha == expected_sha:
                        reused_count += 1
                        continue
                    if check_only:
                        print(
                            f"Mismatch for cached file {dest}: size {actual_bytes}/{expected_bytes}, "
                            f"sha256 {actual_sha}/{expected_sha}",
                            file=sys.stderr,
                        )
                        return 1
                    print(f"[fetch-models] Re-downloading invalid cached file: {mid}/{pkg_name}/{rel}", file=sys.stderr)
                elif check_only:
                    print(f"Missing cached file: {dest}", file=sys.stderr)
                    return 1

                dest.parent.mkdir(parents=True, exist_ok=True)
                fd, tmp_name = tempfile.mkstemp(prefix=".download-", suffix=".tmp", dir=str(dest.parent))
                os.close(fd)
                tmp_path = Path(tmp_name)
                try:
                    print(
                        f"[fetch-models] Downloading {mid}/{pkg_name}/{rel} ({expected_bytes} bytes)…",
                        file=sys.stderr,
                    )
                    download_with_allowlist(url, tmp_path, expected_bytes=expected_bytes)
                    verified = hash_regular_file(tmp_path)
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
                        tmp_path.unlink(missing_ok=True)
                    except OSError:
                        pass
                    raise

    mode = "Verified offline" if check_only else "Ready"
    print(
        f"[fetch-models] {mode}: {len(selected)} model(s) in {cache_root} "
        f"(reused {reused_count} file(s), downloaded {downloaded_count} file(s) / {downloaded_bytes} bytes).",
        file=sys.stderr,
    )
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except Exception as exc:
        print(f"[fetch-models] Error: {exc}", file=sys.stderr)
        sys.exit(1)
PY
