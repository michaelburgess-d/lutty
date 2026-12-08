# Plan 138 · Unified Release, `~/Shared/lutty` Staging & GitHub (`gh`) Publishing Pipeline

Bring `release.sh`, `~/Shared/lutty` Air/SMB staging, and GitHub Releases (`gh`) under `Scripts/dev release` (inside [Plan 137](137-unified-scripts-package-build-profiles-and-fast-app-pipeline-NEXT.md)'s `Scripts/lutty_dev/` package), adding fail-fast preflight gates, atomic tag+release creation, changelog-driven release notes, reproducible `~/Shared/lutty` publishing, and `--dry-run` support.

---

## Why (Measured Gaps & Risks in `release.sh` & `~/Shared/lutty` Today)

Audit of `release.sh` (63 LOC), `install.sh` (304 LOC), `Scripts/build-app.sh` (211 LOC), and `/Users/remote/Shared/lutty/install-and-run-on-air.sh` (123 LOC):

1. **Late changelog failure:** `check_release_changelog.py` only runs at line 183 of `build-app.sh` — *after* compiling both `Lutty` and `lutty-cli`, staging 137 MB of Core ML models + 34 MB of samples, and rendering 25 SVGs. A missing or malformed `CHANGELOG.md` entry wastes minutes instead of failing in 40 ms.
2. **Orphan git tag hazard:** `release.sh:56` pushes the remote tag (`git push ... $commit:refs/tags/$tag`) *before* `gh release create` uploads ~175 MB of assets (line 61). If `gh` auth, network, or upload fails, the tag is stranded on GitHub without a release.
3. **Zero pre-release quality gates:** `release.sh` runs no static checks (`check_*.py`, `test_section_inventory.py`), no fast unit tests, and no `plutil -lint` on `Info.plist`.
4. **Generic release notes ignore `CHANGELOG.md`:** `release.sh:46-54` uploads boilerplate install instructions without including the actual per-version highlights already maintained in `CHANGELOG.md`.
5. **Wasted `lutty-cli` + `Lutty_Models.bundle` work during GitHub releases:** `release.sh` invokes `build-app.sh` which compiles `lutty-cli` (27–47 MB) and copies 137 MB `Lutty_Models.bundle`, yet `release.sh` never uploads `lutty-cli` or `Lutty_Models.bundle` to GitHub — wasting build time and ~650 MB per `dist/releases/$tag.XXXXXX/` folder (which is never pruned).
6. **Manual, ad-hoc `~/Shared/lutty` publishing:** Staging builds to `~/Shared/lutty` (used by `install-and-run-on-air.sh` on mjb-air and by `Scripts/ui-capture/lutty_ui.py` at `/Volumes/Shared/lutty/Lutty.app`) has no repo script at all — every build requires manually copying bundles, zipping, writing `SHA256SUMS.txt` and `BUILD_INFO.txt`, and invoking `--verify-only`. Also `install-and-run-on-air.sh` currently does not copy `Lutty_Models.bundle` into `~/Applications/Lutty-CLI/`.

---

## Command Design (`Scripts/dev release`)

```sh
# 1. Local verified release build (no upload, no tag)
Scripts/dev release local v2.0.0-rc4 [--dry-run] [--with-cli] [--skip-tests]

# 2. Build & atomically publish to ~/Shared/lutty (for mjb-air + ui-capture)
Scripts/dev release shared [--version 2.0.0-rc4] [--dir ~/Shared/lutty] [--dry-run] [--skip-tests]

# 3. Full GitHub Release via `gh` (and optionally also update ~/Shared/lutty with `--also-shared`)
Scripts/dev release github v2.0.0-rc4 [--prerelease|--stable] [--also-shared] [--draft] [--dry-run] [--with-cli]

# 4. Prune old local staging directories under dist/releases/
Scripts/dev release prune [--keep 3]
```

*(Repo-root `release.sh` becomes a thin 10-line shim forwarding `release.sh vX.Y.Z` → `Scripts/dev release github vX.Y.Z` so existing docs and muscle memory keep working.)*

---

## Fail-Fast Preflight Pipeline (Runs Before Compiling Any Swift)

Every `Scripts/dev release` subcommand runs a fast, ordered preflight (~2–5 s total) before touching SwiftPM:

| # | Preflight Gate | `local` | `shared` | `github` | Time |
|---:|---|:-:|:-:|:-:|---:|
| 1 | **Host & tools check:** macOS arm64, `rsvg-convert`, `iconutil`, `codesign`, `ditto`, `plutil`; `gh` + `gh auth status` for `github` | Yes | Yes | Yes | < 0.1 s |
| 2 | **Pinned release toolchain check:** verifies CLT / Swift compiler & macOS SDK build (`toolchain.py`) | Yes | Yes | Yes | < 0.1 s |
| 3 | **Version & tag validation:** strict semver `vMAJOR.MINOR.PATCH[-prerelease]`; auto-detects prerelease when `-` present; verifies `CHANGELOG.md` has a populated section via `checks/changelog.py` | Yes | Warn / optional | **Required** | 0.04 s |
| 4 | **Git hygiene check:** clean working tree (for `github` & strict `local`; allowed with `-dirty` suffix in `BUILD_INFO.txt` for `shared` unless `--clean-only`), `HEAD` pushed to `origin` (`gh api repos/$repo/commits/$commit`), tag does not already exist locally or on GitHub | Warn | Optional | **Required** | 0.4 s |
| 5 | **Static checks gate:** runs unified `Scripts/dev check` (`accessibility`, `icon_only`, `theme_literals`, `section_inventory`, `code_hygiene`) | Yes | Yes | **Required** | ~1.5 s |
| 6 | **Fast test gate:** runs `Scripts/dev test fast` (and `Scripts/dev test cli --tier smoke` when `--with-cli` or `shared`); overridable only with explicit `--skip-tests` | Default on | Default on | **Default on** | ~3–5 s *(after Plan 139)* |

---

## Target-Specific Behaviour

### A. `Scripts/dev release local <tag>`
- Builds **`Lutty` ONLY** by default (`--with-cli` adds `lutty-cli` + `Lutty_Models.bundle`) into `dist/releases/<tag>.<shortsha>/`.
- Bundles verified Core ML models (`sam2.1-small`, `depth-anything-v2-small`), `Lutty_CRNNoise.bundle`, `Samples/`, rendered artwork, and `CHANGELOG.md`.
- Runs `plutil -lint` on `Info.plist`, checks `lipo -archs == arm64`, strips local symbols (`strip -x`), signs (`LUTTY_CODESIGN_IDENTITY` or `-`), and runs `codesign --verify --deep --strict`.
- Archives `Lutty.app.zip` (`ditto -c -k --norsrc --keepParent` for GitHub, `--sequesterRsrc` or `--norsrc` consistently verified), computes `Lutty.app.zip.sha256`, unpacks into a scratch directory, and runs `codesign --verify --deep --strict` on the unpacked bundle.
- Generates `release-notes.md` combining the parsed `CHANGELOG.md` bullets for `<tag>` with the `curl ... install.sh` install command.
- Prints a clean artifact summary (paths, sizes, SHA-256, `open` command).

### B. `Scripts/dev release shared` (New Repo-Managed `~/Shared/lutty` Publisher)
- Builds **`Lutty` + `lutty-cli`** (ad-hoc signed, **never** hardened runtime so `Scripts/ui-capture/lutty_ui.py` `DYLD_INSERT_LIBRARIES` continues working).
- Stages cleanly into a temporary staging dir inside `~/Shared/lutty/.staging.<pid>/` (under `~/Shared/lutty/.publish.lock`), then atomically swaps into `~/Shared/lutty/`:
  - `Lutty.app` (unpacked, for `/Volumes/Shared/lutty/Lutty.app` & `lutty_ui.py`)
  - `Lutty.app.zip` + `Lutty.app.zip.sha256`
  - `lutty-cli` + `Lutty_CRNNoise.bundle` + `Lutty_Models.bundle`
  - `CHANGELOG.md`, `SHA256SUMS.txt` (`Lutty.app.zip` + `lutty-cli`), and structured `BUILD_INFO.txt` (version, build number, branch, commit SHA, dirty status, toolchain, bundled models, changelog bullets)
  - Preserves existing `README-mjb-air.txt` and `install-and-run-on-air.sh` (and checks in a canonical `Scripts/install-and-run-on-air.sh` template that also syncs `Lutty_Models.bundle` into `~/Applications/Lutty-CLI/` and uses atomic swap).
- Automatically runs `~/Shared/lutty/install-and-run-on-air.sh --verify-only` AND a quick `~/Shared/lutty/lutty-cli capabilities` + `record quick status` smoke test before declaring success.

### C. `Scripts/dev release github <tag>`
- Runs `local` release stage first (building **`Lutty` ONLY** unless `--with-cli` is explicitly requested — saving ~26 s compile + 137 MB model copy).
- **Atomic tag + release publication (no orphan tags):**
  - Instead of pre-pushing a bare tag before uploading assets, uses `gh release create "$tag" --target "$commit" --title "Lutty $tag" --notes-file release-notes.md [--draft] [--prerelease --latest=false | --latest]` with assets `Lutty.app.zip`, `Lutty.app.zip.sha256`, and `install.sh` (plus `lutty-cli` + `SHA256SUMS.txt` only if `--with-cli`).
  - Optional `--draft` flag lets the owner inspect the uploaded GitHub release page before clicking Publish (or `gh release edit "$tag" --draft=false`).
- Optional `--also-shared` immediately publishes the same verified commit to `~/Shared/lutty` in one command.
- Optional future signing/notarization hooks: `--sign-identity ID`, `--entitlements PATH`, `--timestamp`, `--notarize` (cleanly gated on Developer ID availability per [Plan 94](94-macos-platform-apis-NEXT.md)).

### D. `Scripts/dev release prune [--keep N]`
- Cleans older `dist/releases/*` directories (default `--keep 3`, keeping newest N by mtime; `--dry-run` previews reclaimed MB).

---

## Implementation Stages

1. **Stage 1 (`lutty_dev/release.py` preflight + `local`):** Preflight gate runner, changelog bullet extractor for `release-notes.md`, `plutil -lint`, zip/unpack/verify, `--dry-run`, and `prune`.
2. **Stage 2 (`lutty_dev/shared.py`):** Locked atomic publisher to `~/Shared/lutty` with `BUILD_INFO.txt` / `SHA256SUMS.txt` generation, automatic `--verify-only` + CLI smoke test, and checked-in `install-and-run-on-air.sh` template (with `Lutty_Models.bundle` support).
3. **Stage 3 (`github` + `release.sh` shim):** Atomic `gh release create --target "$commit"`, changelog-driven notes, `--draft`, `--also-shared`, and thin `release.sh` shim.

## Verification

- `Scripts/dev release github v9.9.9 --dry-run` fails in **< 0.5 s** on missing `CHANGELOG.md` entry without starting any Swift compile.
- `Scripts/dev release local v2.0.0-rc3 --dry-run` prints the complete preflight, build, signing, archive, and release-notes plan cleanly.
- `Scripts/dev release shared` stages `~/Shared/lutty` atomically and passes `install-and-run-on-air.sh --verify-only` + `lutty-cli record quick status` with zero manual steps.
- Unit tests in `Scripts/lutty_dev/tests/test_release.py` mock `gh` and git to verify: orphan-tag prevention, prerelease vs stable flag selection, changelog bullet extraction, `BUILD_INFO.txt` & `SHA256SUMS.txt` formatting, and `prune --keep N`.

---

## Measured Results (`plan-137-139-dev-and-tests`, 8 Dec 2026)

- **Fail-fast preflight (`./Scripts/dev release github v9.9.9 --dry-run`):** fails in **`0.57 s`** on missing `CHANGELOG.md` entry before any Swift compilation.
- **Local release dry-run (`./Scripts/dev release local v2.0.0-rc3 --dry-run`):** selects `Products: Lutty (only)`, resolves pinned CLT 27.2 / SDK `26B118`, and extracts 3 `CHANGELOG.md` bullets.
- **Unit tests (`test_release.py`):** `9/9` pass covering atomic `gh release create --target` (zero bare tag pushes), changelog-driven `release-notes.md`, dirty-tree preflight, locked atomic `~/Shared/lutty` staging with `install-and-run-on-air.sh --verify-only` + `lutty-cli` smoke check, and release pruning.
