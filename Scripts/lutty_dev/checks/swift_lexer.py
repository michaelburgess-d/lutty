"""Shared single-pass Swift lexer, source cache, and Package.swift target discovery.

Single source of truth for:
  - `mask(text)` — same-length comment-blanked, string-body-masked Swift source.
  - `match(masked, i)` — balanced bracket matcher returning closing index or -1.
  - `literals(text)` — Swift string-literal extractor (comments skipped; raw, multiline,
    and interpolated strings supported).
  - `split_top_level_args(masked_args, raw_args)` — top-level argument splitter.
  - `line_number(source, index)` — 1-based line number from text or precomputed `line_starts`.
  - `SwiftFileSnapshot` & `SwiftSourceCache` — read-once, mask-once, lazy-literals cache.
  - `discover_source_dirs(repo_root)` / `discover_ui_dirs(repo_root)` — dynamic target
    discovery directly from `Package.swift` so new modules never drift.
"""

from __future__ import annotations

from bisect import bisect_right
from dataclasses import dataclass
from pathlib import Path
import re
from typing import Iterable

APP = "Sources/LuttyApp"

# Placeholder substituted for `\(...)` interpolation while scanning string literals.
INTERPOLATION = "\ue000"

# Repository root inferred from Scripts/lutty_dev/checks/swift_lexer.py.
DEFAULT_REPO_ROOT = Path(__file__).resolve().parents[3]

# Fallbacks used only for synthetic temp directories without a Package.swift.
DEFAULT_UI_DIRS: tuple[str, ...] = (
    "Sources/LuttyApp",
    "Sources/LuttyDesignSystem",
    "Sources/LuttyAppServices",
    "Sources/LuttyTimelineUI",
    "Sources/LuttyRecordCaptureUI",
    "Sources/LuttyWorkflowUI",
    "Sources/LuttyMLUI",
)

DEFAULT_SOURCE_DIRS: tuple[str, ...] = (
    "Sources/LuttyFoundation",
    "Sources/LuttyAudio",
    "Sources/LuttySettings",
    "Sources/LuttyMLRuntime",
    "Sources/LuttyCore",
    "Sources/LuttySemantic",
    "Sources/LuttyCollection",
    "Sources/LuttyUnify",
    "Sources/LuttyComposite",
    "Sources/LuttyProject",
    "Sources/LuttyWorkflow",
    "Sources/LuttyGeneration",
    "Sources/LuttyTimeline",
    "Sources/LuttyRecord",
    "Sources/LuttyDesignSystem",
    "Sources/LuttyAppServices",
    "Sources/LuttyTimelineUI",
    "Sources/LuttyRecordCaptureUI",
    "Sources/LuttyWorkflowUI",
    "Sources/LuttyMLUI",
    "Sources/LuttyApp",
    "Sources/LuttyCLI",
)

# Compiled regexes for C-speed scanning.
_MASK_TOKEN_RE = re.compile(r'//|/\*|"')
_BLOCK_COMMENT_RE = re.compile(r"/\*|\*/")
_STR_SINGLE_RE = re.compile(r'["\\\n]')
_STR_TRIPLE_RE = re.compile(r'"""|[\\\n]')
_BRACKET_RE = re.compile(r"[({\[)}\]]")
_ARG_LABEL_RE = re.compile(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*")
_LIT_TOKEN_RE = re.compile(r'//|/\*|#*"')
_LIT_SINGLE_RE = re.compile(r'["\\\n]')
_LIT_TRIPLE_RE = re.compile(r'"""|\\')
_PAREN_RE = re.compile(r"[()]")
_TARGET_CALL_RE = re.compile(r"\.(target|executableTarget)\s*\(")
_STRING_LITERAL_RE = re.compile(r'"((?:[^"\\]|\\.)*)"')


# MARK: Line indexing


def compute_line_starts(text: str) -> list[int]:
    """Return sorted 0-based byte/char start offsets for every 1-based line in `text`."""
    starts = [0]
    pos = 0
    find = text.find
    while True:
        nl = find("\n", pos)
        if nl < 0:
            break
        pos = nl + 1
        starts.append(pos)
    return starts


def line_number(source: str | list[int], index: int) -> int:
    """Return 1-based line number for `index`, given raw text or precomputed `line_starts`."""
    if isinstance(source, list):
        return bisect_right(source, index)
    return source.count("\n", 0, index) + 1


# MARK: Swift masking & bracket matching


def mask(text: str) -> str:
    """Same-length copy with comments blanked and string bodies replaced, preserving newlines."""
    n = len(text)
    chunks: list[str] = []
    append = chunks.append

    def mask_string(start: int) -> int:
        triple = text.startswith('"""', start)
        if triple:
            append('"""')
            j = start + 3
            pattern = _STR_TRIPLE_RE
        else:
            append('"')
            j = start + 1
            pattern = _STR_SINGLE_RE

        while j < n:
            m = pattern.search(text, j)
            if m is None:
                append("_" * (n - j))
                return n
            pos = m.start()
            if pos > j:
                append("_" * (pos - j))
            tok = m.group(0)
            if tok == "\\":
                if pos + 1 < n and text[pos + 1] == "(":
                    append("__")
                    k = pos + 2
                    depth = 1
                    while k < n and depth > 0:
                        c = text[k]
                        if c == '"':
                            k = mask_string(k)
                            continue
                        if c == "(":
                            depth += 1
                        elif c == ")":
                            depth -= 1
                        append("\n" if c == "\n" else "_")
                        k += 1
                    j = k
                    continue
                append("_")
                if pos + 1 < n:
                    append("\n" if text[pos + 1] == "\n" else "_")
                    j = pos + 2
                else:
                    j = n
                continue
            if triple:
                if tok == '"""':
                    append('"""')
                    return pos + 3
                # tok == "\n"
                append("\n")
                j = pos + 1
                continue
            # Single-line string: tok is '"' or '\n'.
            append(tok)
            return pos + 1
        return n

    i = 0
    while i < n:
        m = _MASK_TOKEN_RE.search(text, i)
        if m is None:
            append(text[i:])
            break
        start = m.start()
        if start > i:
            append(text[i:start])
        tok = m.group(0)
        if tok == "//":
            j = text.find("\n", start + 2)
            if j < 0:
                j = n
            append(" " * (j - start))
            i = j
        elif tok == "/*":
            depth = 1
            pos = start + 2
            j = n
            while depth > 0:
                bm = _BLOCK_COMMENT_RE.search(text, pos)
                if bm is None:
                    j = n
                    break
                if bm.group(0) == "/*":
                    depth += 1
                else:
                    depth -= 1
                pos = bm.end()
                j = pos
            seg = text[start:j]
            if "\n" in seg:
                append("\n".join(" " * len(part) for part in seg.split("\n")))
            else:
                append(" " * len(seg))
            i = j
        else:
            i = mask_string(start)
    return "".join(chunks)


def match(masked: str, i: int) -> int:
    """Index of the bracket closing `masked[i]`, or -1 if unbalanced."""
    if i < 0 or i >= len(masked) or masked[i] not in "({[":
        return -1
    depth = 0
    for m in _BRACKET_RE.finditer(masked, i):
        c = m.group(0)
        if c in "({[":
            depth += 1
        else:
            depth -= 1
            if depth == 0:
                return m.start()
    return -1


# MARK: Argument splitting


def _parse_arg(m_piece: str, r_piece: str) -> tuple[str | None, str, str]:
    lead = len(m_piece) - len(m_piece.lstrip())
    m_s = m_piece[lead:]
    r_s = r_piece[lead:]
    lbl = _ARG_LABEL_RE.match(m_s)
    if lbl:
        return lbl.group(1), r_s[lbl.end() :].strip(), m_s[lbl.end() :].strip()
    return None, r_s.strip(), m_s.strip()


def split_top_level_args(masked_args: str, raw_args: str) -> list[tuple[str | None, str, str]]:
    """Split a Swift argument list at top-level commas into (label, raw_value, masked_value)."""
    parts: list[tuple[str | None, str, str]] = []
    depth = 0
    start = 0
    for i, c in enumerate(masked_args):
        if c in "({[":
            depth += 1
        elif c in ")}]":
            depth -= 1
        elif c == "," and depth == 0:
            parts.append(_parse_arg(masked_args[start:i], raw_args[start:i]))
            start = i + 1
    if masked_args[start:].strip():
        parts.append(_parse_arg(masked_args[start:], raw_args[start:]))
    return parts


# MARK: Swift string-literal extraction


def literals(
    text: str,
    line_starts: list[int] | None = None,
    lines: list[str] | None = None,
) -> list[tuple[int, str, str]]:
    """(start line, literal content, start-line text) for every Swift string literal in `text`.

    Comments are skipped (Swift block comments nest). Interpolation `\\(...)` is replaced by the
    `INTERPOLATION` placeholder, `\\n`-style escapes by a space, and other escapes by the escaped
    character. Raw literals (`#"..."#`, `#\"\"\"...\"\"\"#`) are supported.
    """
    if line_starts is None:
        line_starts = compute_line_starts(text)
    if lines is None:
        lines = text.split("\n")
    line_count = len(lines)

    found: list[tuple[int, str, str]] = []
    append_found = found.append
    n = len(text)
    i = 0

    while i < n:
        m = _LIT_TOKEN_RE.search(text, i)
        if m is None:
            break
        start = m.start()
        tok = m.group(0)
        if tok == "//":
            nl = text.find("\n", start + 2)
            i = n if nl < 0 else nl
            continue
        if tok == "/*":
            depth = 1
            pos = start + 2
            j = n
            while depth > 0:
                bm = _BLOCK_COMMENT_RE.search(text, pos)
                if bm is None:
                    j = n
                    break
                if bm.group(0) == "/*":
                    depth += 1
                else:
                    depth -= 1
                pos = bm.end()
                j = pos
            i = j
            continue

        # String literal starting at `start` with `hashes` leading `#` characters.
        hashes = len(tok) - 1
        quote_pos = m.end() - 1
        start_line = bisect_right(line_starts, start)
        triple = text.startswith('"""', quote_pos)
        closer = ('"""' if triple else '"') + ("#" * hashes)
        j = quote_pos + (3 if triple else 1)

        if hashes > 0:
            if triple:
                c_idx = text.find(closer, j)
                if c_idx < 0:
                    content_str = text[j:]
                    j = n
                else:
                    content_str = text[j:c_idx]
                    j = c_idx + len(closer)
            else:
                c_idx = text.find(closer, j)
                nl_idx = text.find("\n", j)
                if c_idx >= 0 and (nl_idx < 0 or c_idx < nl_idx):
                    content_str = text[j:c_idx]
                    j = c_idx + len(closer)
                elif nl_idx >= 0:
                    content_str = text[j:nl_idx]
                    j = nl_idx
                else:
                    content_str = text[j:]
                    j = n
        else:
            pattern = _LIT_TRIPLE_RE if triple else _LIT_SINGLE_RE
            first_m = pattern.search(text, j)
            if first_m is None:
                content_str = text[j:]
                j = n
            elif first_m.group(0) == closer:
                content_str = text[j : first_m.start()]
                j = first_m.end()
            elif not triple and first_m.group(0) == "\n":
                content_str = text[j : first_m.start()]
                j = first_m.start()
            else:
                parts: list[str] = []
                cur = j
                cur_m = first_m
                while cur_m is not None:
                    pos = cur_m.start()
                    if pos > cur:
                        parts.append(text[cur:pos])
                    ctok = cur_m.group(0)
                    if ctok == "\\":
                        if pos + 1 < n:
                            nxt = text[pos + 1]
                            if nxt == "(":
                                depth = 0
                                k = pos + 1
                                for pm in _PAREN_RE.finditer(text, k):
                                    if pm.group(0) == "(":
                                        depth += 1
                                    else:
                                        depth -= 1
                                        if depth == 0:
                                            k = pm.start()
                                            break
                                else:
                                    k = n
                                parts.append(INTERPOLATION)
                                cur = k + 1
                            else:
                                parts.append(" " if nxt in "nrt0" else nxt)
                                cur = pos + 2
                            if cur >= n:
                                j = cur
                                break
                            cur_m = pattern.search(text, cur)
                            continue
                        parts.append("\\")
                        cur = n
                        j = n
                        break
                    if ctok == closer:
                        j = cur_m.end()
                        break
                    # Non-triple newline terminates the literal without consuming '\n'.
                    j = pos
                    break
                else:
                    parts.append(text[cur:])
                    j = n
                content_str = "".join(parts)

        line_txt = lines[start_line - 1] if start_line <= line_count else ""
        append_found((start_line, content_str, line_txt))
        i = j

    return found


# MARK: Package.swift dynamic target discovery


@dataclass(frozen=True)
class PackageTarget:
    name: str
    path: str
    kind: str  # "target" or "executableTarget"
    dependencies: tuple[str, ...]
    has_c_settings: bool = False


def parse_package_targets(package_swift: Path) -> list[PackageTarget]:
    """Parse `.target(...)` and `.executableTarget(...)` declarations from `Package.swift`."""
    text = package_swift.read_text(encoding="utf-8", errors="replace")
    masked = mask(text)
    targets: list[PackageTarget] = []

    for m in _TARGET_CALL_RE.finditer(masked):
        kind = m.group(1)
        ps = m.end() - 1
        pe = match(masked, ps)
        if pe < 0:
            continue
        args = split_top_level_args(masked[ps + 1 : pe], text[ps + 1 : pe])
        arg_map = {k: r for k, r, _ in args if k is not None}
        name_raw = arg_map.get("name", "")
        name_m = _STRING_LITERAL_RE.fullmatch(name_raw.strip())
        if not name_m:
            continue
        name = name_m.group(1)

        path_raw = arg_map.get("path", "")
        path_m = _STRING_LITERAL_RE.fullmatch(path_raw.strip()) if path_raw else None
        rel_path = path_m.group(1) if path_m else f"Sources/{name}"

        deps_raw = arg_map.get("dependencies", "")
        deps = tuple(_STRING_LITERAL_RE.findall(deps_raw)) if deps_raw else ()
        has_c = "cSettings" in arg_map or "cxxSettings" in arg_map
        targets.append(PackageTarget(name=name, path=rel_path, kind=kind, dependencies=deps, has_c_settings=has_c))

    return targets


def _ui_target_names(targets: list[PackageTarget]) -> set[str]:
    """Identify UI targets dynamically: LuttyApp, LuttyDesignSystem, *UI, or transitive dependents of LuttyDesignSystem."""
    deps_by_name = {t.name: set(t.dependencies) for t in targets}
    ui_names: set[str] = set()

    def depends_on_design_system(name: str, seen: set[str]) -> bool:
        if name in seen:
            return False
        seen.add(name)
        deps = deps_by_name.get(name, set())
        if "LuttyDesignSystem" in deps:
            return True
        return any(depends_on_design_system(d, seen) for d in deps)

    for t in targets:
        if not t.path.startswith("Sources/"):
            continue
        if (
            t.name in ("LuttyApp", "LuttyDesignSystem")
            or t.name.endswith("UI")
            or depends_on_design_system(t.name, set())
        ):
            ui_names.add(t.name)
    return ui_names


def discover_source_dirs(repo_root: Path) -> tuple[str, ...]:
    """Return all Swift source target directories under `Sources/`, derived from `Package.swift`."""
    pkg = Path(repo_root) / "Package.swift"
    if pkg.is_file():
        targets = parse_package_targets(pkg)
        dirs: list[str] = []
        for t in targets:
            if not t.path.startswith("Sources/"):
                continue
            target_dir = Path(repo_root) / t.path
            if t.has_c_settings and (not target_dir.is_dir() or not any(target_dir.rglob("*.swift"))):
                continue
            if t.path not in dirs:
                dirs.append(t.path)
        if dirs:
            return tuple(dirs)

    # Synthetic fixture fallback (no Package.swift): include any existing Sources/* dirs.
    sources_dir = Path(repo_root) / "Sources"
    if sources_dir.is_dir():
        found = [f"Sources/{p.name}" for p in sorted(sources_dir.iterdir()) if p.is_dir()]
        if found:
            return tuple(found)
    return DEFAULT_SOURCE_DIRS


def discover_ui_dirs(repo_root: Path) -> tuple[str, ...]:
    """Return all UI Swift target directories under `Sources/`, derived from `Package.swift`."""
    pkg = Path(repo_root) / "Package.swift"
    if pkg.is_file():
        targets = parse_package_targets(pkg)
        ui_names = _ui_target_names(targets)
        dirs: list[str] = []
        # Keep Sources/LuttyApp first for deterministic scan output matching legacy scripts.
        for t in targets:
            if t.name == "LuttyApp" and t.name in ui_names and t.path not in dirs:
                dirs.append(t.path)
        for t in targets:
            if t.name in ui_names and t.path not in dirs:
                dirs.append(t.path)
        if dirs:
            return tuple(dirs)

    # Synthetic fixture fallback (no Package.swift).
    dirs_fallback = list(DEFAULT_UI_DIRS)
    sources_dir = Path(repo_root) / "Sources"
    if sources_dir.is_dir():
        for p in sorted(sources_dir.iterdir()):
            rel = f"Sources/{p.name}"
            if p.is_dir() and p.name.endswith("UI") and rel not in dirs_fallback:
                dirs_fallback.append(rel)
    return tuple(dirs_fallback)


ALL_SOURCE_DIRS: tuple[str, ...] = discover_source_dirs(DEFAULT_REPO_ROOT)
UI_DIRS: tuple[str, ...] = discover_ui_dirs(DEFAULT_REPO_ROOT)


# MARK: Shared in-memory source cache


class SwiftFileSnapshot:
    """In-memory snapshot of one Swift source file with lazy `masked`, `literals`, and `line_starts`."""

    __slots__ = ("path", "rel_path", "text", "_masked", "_literals", "_line_starts", "_lines")

    def __init__(self, path: Path, rel_path: str, text: str) -> None:
        self.path = path
        self.rel_path = rel_path
        self.text = text
        self._masked: str | None = None
        self._literals: list[tuple[int, str, str]] | None = None
        self._line_starts: list[int] | None = None
        self._lines: list[str] | None = None

    @property
    def line_starts(self) -> list[int]:
        starts = self._line_starts
        if starts is None:
            starts = compute_line_starts(self.text)
            self._line_starts = starts
        return starts

    @property
    def lines(self) -> list[str]:
        lines = self._lines
        if lines is None:
            lines = self.text.split("\n")
            self._lines = lines
        return lines

    @property
    def masked(self) -> str:
        masked = self._masked
        if masked is None:
            masked = mask(self.text)
            self._masked = masked
        return masked

    @property
    def literals(self) -> list[tuple[int, str, str]]:
        lits = self._literals
        if lits is None:
            lits = literals(self.text, self.line_starts, self.lines)
            self._literals = lits
        return lits

    def line_number(self, index: int) -> int:
        return bisect_right(self.line_starts, index)

    def line_text(self, line_no: int) -> str:
        lines = self.lines
        if 1 <= line_no <= len(lines):
            return lines[line_no - 1]
        return ""


class SwiftSourceCache(dict):  # dict[Path, SwiftFileSnapshot]
    """Single-walk in-memory cache mapping `Path -> SwiftFileSnapshot` across repository Swift sources."""

    def __init__(
        self,
        repo_root: Path,
        ui_dirs: tuple[str, ...] | None = None,
        all_source_dirs: tuple[str, ...] | None = None,
    ) -> None:
        super().__init__()
        self.repo_root = Path(repo_root)
        self.ui_dirs = ui_dirs if ui_dirs is not None else discover_ui_dirs(self.repo_root)
        self.all_source_dirs = all_source_dirs if all_source_dirs is not None else discover_source_dirs(self.repo_root)
        self._rel_index: dict[str, SwiftFileSnapshot] = {}
        self._ui_order: list[Path] = []
        self._all_order: list[Path] = []

    def add_snapshot(self, snap: SwiftFileSnapshot, *, is_ui: bool = False) -> None:
        self[snap.path] = snap
        self._rel_index[snap.rel_path] = snap
        self._all_order.append(snap.path)
        if is_ui:
            self._ui_order.append(snap.path)

    def by_rel_path(self, rel_path: str) -> SwiftFileSnapshot | None:
        return self._rel_index.get(rel_path)

    def ui_files(self, changed_paths: set[str] | None = None) -> list[SwiftFileSnapshot]:
        snaps = [self[p] for p in self._ui_order if p in self]
        if changed_paths is not None:
            return [s for s in snaps if s.rel_path in changed_paths]
        return snaps

    def all_files(self, changed_paths: set[str] | None = None) -> list[SwiftFileSnapshot]:
        snaps = [self[p] for p in self._all_order if p in self]
        if changed_paths is not None:
            return [s for s in snaps if s.rel_path in changed_paths]
        return snaps

    def with_override(self, path: Path, new_text: str) -> SwiftSourceCache:
        """Return a shallow clone of this cache with one file's text replaced in-memory."""
        clone = SwiftSourceCache(self.repo_root, self.ui_dirs, self.all_source_dirs)
        clone.update(self)
        clone._rel_index = dict(self._rel_index)
        clone._ui_order = list(self._ui_order)
        clone._all_order = list(self._all_order)
        existing = self.get(path)
        rel_path = existing.rel_path if existing is not None else path.relative_to(self.repo_root).as_posix()
        snap = SwiftFileSnapshot(path, rel_path, new_text)
        clone[path] = snap
        clone._rel_index[rel_path] = snap
        return clone

    @classmethod
    def from_repo(
        cls,
        repo_root: Path,
        *,
        include_non_ui: bool = True,
        only_rel_paths: Iterable[str] | None = None,
    ) -> SwiftSourceCache:
        """Walk the repository Swift source tree ONCE and load snapshots into memory."""
        root = Path(repo_root)
        ui_dirs = discover_ui_dirs(root)
        all_dirs = discover_source_dirs(root) if include_non_ui else ui_dirs
        cache = cls(root, ui_dirs=ui_dirs, all_source_dirs=all_dirs)
        ui_prefixes = tuple(d.rstrip("/") + "/" for d in ui_dirs)
        all_prefixes = tuple(d.rstrip("/") + "/" for d in all_dirs)

        if only_rel_paths is not None:
            seen: set[Path] = set()
            for rel in sorted(set(only_rel_paths)):
                rel_posix = rel.replace("\\", "/")
                if not rel_posix.endswith(".swift"):
                    continue
                if not any(rel_posix.startswith(p) for p in all_prefixes):
                    continue
                path = root / rel_posix
                if not path.is_file() or path in seen:
                    continue
                seen.add(path)
                is_ui = any(rel_posix.startswith(p) for p in ui_prefixes)
                text = path.read_text(encoding="utf-8", errors="replace")
                cache.add_snapshot(SwiftFileSnapshot(path, rel_posix, text), is_ui=is_ui)
            return cache

        # Single walk: traverse UI dirs first (preserving legacy order), then any remaining source dirs.
        visited_dirs: set[str] = set()
        seen_paths: set[Path] = set()
        ordered_dirs: list[tuple[str, bool]] = []
        for d in ui_dirs:
            if d not in visited_dirs:
                visited_dirs.add(d)
                ordered_dirs.append((d, True))
        if include_non_ui:
            for d in all_dirs:
                if d not in visited_dirs:
                    visited_dirs.add(d)
                    ordered_dirs.append((d, False))

        for sub, is_ui in ordered_dirs:
            sub_dir = root / sub
            if not sub_dir.is_dir():
                continue
            for path in sorted(sub_dir.rglob("*.swift")):
                if path in seen_paths:
                    continue
                seen_paths.add(path)
                rel = path.relative_to(root).as_posix()
                text = path.read_text(encoding="utf-8", errors="replace")
                cache.add_snapshot(SwiftFileSnapshot(path, rel, text), is_ui=is_ui)
        return cache
