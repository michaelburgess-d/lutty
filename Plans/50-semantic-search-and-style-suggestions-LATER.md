# Semantic Search and Style Suggestions

Search stills and video clips in Media and Batch by plain-English description ("sunset beach", "people laughing"), find visually similar shots in one click, and get a "Suggested for this shot" row in Styles ranked by scene content and the looks the user previously chose on similar shots. Everything runs on-device using a permissively licensed OpenCLIP model managed by `ModelStore` (see `Plans/00-ml-foundation-NEXT.md`); media never leaves the Mac.

## Experience

Media Search stays shared with Browse and Cull. In Cull, keep the active search as a filter and group or score the underlying folder by plan 51. Similarity changes result order only when requested. In Styles, put suggestions in the Style Library; keep Match to… alongside Auto and the Clip/Shot selector above the adjustment content.

### Where it lives and why

- **Media inspector (`Sources/LuttyApp/MediaPanel.swift`) and Batch toolbar (`Sources/LuttyApp/BatchBrowser.swift`):** The existing search field (`workspace.mediaSearch` / `workspace.workflow.batchQuery`) is already the single place users reach for with `⌘F`. Extending it to return filename matches first and visual semantic matches directly beneath avoids adding a second search box or mode switch.
- **Media tile & Filmstrip context menus (`MediaPanel.swift`, `Filmstrip.swift`, `BatchBrowser.swift`):** Right-clicking any tile offers **Find Similar**, and an inline sparkles/magnifying-glass button beside the search bar runs **Find Similar** for the current selection.
- **Styles inspector (`Sources/LuttyApp/StylesPanel.swift`) and Media style carousel (`Sources/LuttyApp/PhotoStyleCarousel.swift`):** A single-row **Suggested for this shot** strip sits at the top of the `Style Library` section (and optionally leads `PhotoStyleCarousel` for stills in Media), reusing `StyleTile` so hover-preview, single-click replace, double-click stack, scroll-wheel strength, and Undo behave identically to every other style tile.
- **Jobs tray (`Sources/LuttyApp/BackgroundJobsTray.swift`) and Settings › Models (`Sources/LuttyApp/LuttySettingsPanel.swift`, per `Plans/00-ml-foundation-NEXT.md`):** Background folder indexing appears as one coalesced cancellable job; model download/removal, index size, Clear Index, and Reset Style Suggestions live in Settings › Models.

### Primary workflow (first click to export)

1. User opens a folder of 200 photos and video clips in **Media** (`⌘1`).
2. User presses `⌘F` (`.focusSearch`) and types `"sunset beach"`.
3. **First use (model not yet installed):** Filename search runs immediately (0 matches). Directly beneath the search field an inline card appears: `"Search by scene on this Mac"` with `"Download Semantic Search model · 155 MB"` and a **Download** button, plus a quiet caption `"Runs on-device — media is never uploaded."`
4. User clicks **Download**. Progress shows inline and in the **Jobs** tray (`BackgroundJobs`). Once verified by SHA-256 and compiled (`ModelStore`), indexing of the open folder begins automatically in the background (progress chip inside the search bar: `Indexing 48/200…`).
5. Results stream in live as files finish indexing (within < 1 s for the first matches). Filename matches appear under the standard grid; semantic hits appear under a **Visual matches** subheading ranked by similarity. Matching video tiles show a compact timestamp pill (e.g. `0:14`) for the best-matching sampled frame.
6. User clicks a sunset clip; the viewer selects the clip and seeks the playhead directly to `0:14`.
7. User switches to **Styles** (`⌘2`). At the top of `Style Library`, **Suggested for this shot** shows 5 tiles (e.g., `Amber`, `Warm`, `Rose Gold`, `Teal & Amber`, plus an imported sunset LUT used previously). Hovering previews each look on the frame; clicking `Amber` commits the edit through the standard edit transaction path.
8. User exports in **Export** (`⌘5`) or presses `⌘E` (**Quick Export**). Committing `Amber` also updates the local style-preference history so future golden-hour shots rank `Amber` higher.

### Secondary workflows

- **Find Similar for consistency across a shoot:** User selects a hero portrait in Media or Batch, opens the tile context menu and chooses **Find Similar** (or presses `⇧⌘F`). The search field displays a removable chip `Similar to DSC04218 ×` and orders the grid by visual similarity. User selects the top 12 matching shots, clicks **Apply to Other Media › Selected Media** in Styles (or sends them to Batch), and grades the whole sequence consistently.
- **Batch semantic filtering:** In **Batch** (`⌘6`), typing `"indoor stage"` in `BatchBrowser`'s search field filters the grid by filename + semantic matches so the user can click **Select Visible** and run a shared recipe or automation workflow on only those shots.
- **Power user / keyboard-only search:** `⌘F` focuses search, `Return` selects the first visual match, `Escape` clears the query or similarity chip and restores the full folder order.
- **CLI-driven pipeline:** An automation script runs `lutty-cli --workspace session.json media search "sunset beach" --select` followed by `lutty-cli --workspace session.json style suggest` and `lutty-cli --workspace session.json export batch --scope selection`.

### Exact controls, states, shortcuts, and mockups

#### Media inspector (`MediaPanel.swift`, ~378 pt wide)

```
┌────────────────────────────────────────────────────────┐
│ [📁] [+] [🕒]                      [⤢] [⚡] [↺]        │
│ ┌──────────────────────────────────────────┬────┬────┐ │
│ │ 🔍 sunset beach                          │ ≈  │ ✕  │ │
│ └──────────────────────────────────────────┴────┴────┘ │
│  ● On-device index · 200 items ready      [Indexing…]  │
│  (First use, before download):                         │
│  ┌──────────────────────────────────────────────────┐  │
│  │ Search by scene on this Mac                      │  │
│  │ Runs on-device — media is never uploaded.        │  │
│  │ [ Download Semantic Search · 155 MB ]            │  │
│  └──────────────────────────────────────────────────┘  │
│ [ All | Stills | Video ]   Sort: Relevance ▾  Mark: All│
│                                                        │
│ Filename matches (1)                                   │
│ ┌──────────────────────┐                               │
│ │ [thumb]              │                               │
│ │ sunset_notes.jpg     │                               │
│ └──────────────────────┘                               │
│ Visual matches (14)                                    │
│ ┌──────────────────────┐ ┌──────────────────────┐      │
│ │ [thumb]       [0:14] │ │ [thumb]              │      │
│ │ C0042.MP4            │ │ DSC04190.ARW         │      │
│ └──────────────────────┘ └──────────────────────┘      │
└────────────────────────────────────────────────────────┘
```

#### Styles inspector (`StylesPanel.swift`, ~378 pt wide)

```
┌────────────────────────────────────────────────────────┐
│ ▾ Style Library                                        │
│ ┌───────────────────────────────┐ [⬇] [⧉]              │
│ │ Search styles                 │                      │
│ └───────────────────────────────┘                      │
│ Collection: All Styles ▾                               │
│                                                        │
│ ▾ Suggested for this shot              [On-device]     │
│ ┌────────┐ ┌────────┐ ┌────────┐ ┌────────┐ ┌────────┐ │
│ │[thumb] │ │[thumb] │ │[thumb] │ │[thumb] │ │[thumb] │ │
│ │ Amber  │ │ Warm   │ │Rose Gld│ │Teal/Amb│ │Kodak238│ │
│ └────────┘ └────────┘ └────────┘ └────────┘ └────────┘ │
│                                                        │
│ ┌──────────┐ ┌──────────┐ ┌──────────┐                 │
│ │ Original │ │ Natural  │ │ Warm     │ ...             │
│ └──────────┘ └──────────┘ └──────────┘                 │
└────────────────────────────────────────────────────────┘
```

| Control | Placement | Default | States | Shortcut | Tooltip (`OptionTooltip`) | Accessibility Name |
|---|---|---|---|---|---|---|
| Search field | `MediaPanel` & `BatchBrowser` | `""` (placeholder `"Search media or describe a scene"`) | Idle, typing (150 ms debounce), filename-only, hybrid results, similarity chip active | `⌘F` (`.focusSearch`) | `"Search Media"` · `"Filter by filename or describe a scene on this Mac."` | `"Search media or describe a scene"` |
| Find Similar button | Trailing icon inside Media search bar + tile context menu | Disabled when `workspace.selection == nil` | Idle, active (accent tint), analysing (spinner) | `⇧⌘F` (`.findSimilar`, scope `.browser`) | `"Find Similar"` · `"Show photos and clips visually similar to the selected item."` | `"Find similar media"` |
| First-use download card | Inline under search field / inside `Suggested for this shot` | Shown only when semantic query or Suggestions needs uninstalled model | Not installed, downloading (`%` bar + Cancel), verifying, failed (`Retry`) | — | — | `"Download Semantic Search model"` |
| Index status line | Compact 1-line caption under search field when query active or indexing | Hidden when idle & ready | Indexing (`"Indexing 48/200 · Pause"`), paused, stale (`"12 new files — updating"`), failed (`"Index paused · Retry"`) | — | `"On-Device Search Index"` · `"Embeddings stay on this Mac. Manage in Settings › Models."` | `"Semantic index status"` |
| Suggested for this shot | Top of `Style Library` in `StylesPanel` (horizontal 5-tile shelf, collapsible) | Expanded when selection exists and `styleSearch.isEmpty` | Idle (no selection: hidden), not downloaded (compact 1-line prompt), analysing (< 20 ms), ready (5 tiles), failed (hidden gracefully) | — | Per tile: style title + reason (`"Suggested · Warm golden light"` or `"Used on 3 similar shots"`) | `"Suggested styles for this shot"` |
| Sort mode `Relevance` | Auto-selected in `MediaSort` while a semantic query or Find Similar is active | Reverts to user's prior `MediaSort` (`Name` or `Modified`) when query clears | Active only during search/similarity | — | — | `"Sort by relevance"` |

### Integration across Lutty

- **History (`EditHistory`):** Search and Find Similar are non-destructive browsing views and do not add history entries. Clicking any tile in **Suggested for this shot** goes through the existing `StyleTile` click transaction (`applyStyle` / `selectStyle`), so it is undoable and appears in History identically to any other style click.
- **Automation (`AutomationWorkflow`):** Clicking a suggested style records the exact concrete style step (`look` / `styleLayers`), not "pick top suggestion", so replaying a recorded workflow is 100% deterministic.
- **Batch (`BatchBrowser`, `BatchPanel`):** `BatchBrowser`'s search bar shares the exact same `SemanticSearchEngine` and supports both text queries and `Find Similar` from tile context menus. `Select Visible` works directly on semantic search results.
- **Export:** Unchanged; video frame timestamp jumps from search only move the viewer playhead (`workspace.seek(to:)`), never altering `TimelineEdits`.
- **Help tutorials (`TutorialGuide`):** Add a short optional tutorial tile `Semantic Search` (or extend the photo guide notes) gated on model availability; if the model is not yet installed, the first step anchors on the inline Download button.
- **Settings (`LuttySettingsPanel.swift`):** Under **Settings › Models** (defined in `Plans/00-ml-foundation-NEXT.md`), list `Semantic Search (OpenCLIP ViT-B/32)` with size, MIT licence link, status, Download/Remove, plus three local controls:
  - Toggle: **Index opened folders automatically** (default `On` once model is downloaded; `Off` lets users trigger indexing manually from the search bar).
  - Readout + button: **Search index cache** (`14.2 MB · 1,840 items`) + **Clear Index**.
  - Button: **Reset Style Suggestions** (clears learned per-style preference embeddings without touching edits or recipes).

### Empty, failure, slow-machine states and "great" latency

- **Empty folder / no matches:** If filename + semantic search returns 0 items above threshold (`cosine < 0.22`), show `"No matching filenames or scenes"` with a `Clear Search` button; if indexing is still in progress, show `"Still indexing (64/200)…"` instead of a premature empty state.
- **Model not downloaded, offline, or failed download:** Filename search never degrades. **Find Similar** automatically falls back to Apple Vision `VNGenerateImageFeaturePrintRequest` (zero download, macOS 14+) and displays a subtle note `"Visual similarity via Apple Vision · Download Semantic Search for text search"`. Download errors show an inline `Retry` button without blocking editing.
- **Slow / Intel / battery machines:** Indexer runs at `.utility` QoS with concurrency 1 (2 on M-series with ≥ 16 GB RAM), automatically pauses while `workspace.playing == true` or `workspace.exporting == true`, and yields immediately to interactive query encoding (`.userInitiated`).
- **What "great" feels like:**
  - Filename matches: **< 5 ms** (synchronous on cached list).
  - Text query embedding + cosine scan over 5,000 items: **< 25 ms** end-to-end (feels instantaneous after 150 ms typing debounce).
  - Style suggestion ranking on photo switch: **< 15 ms** when embedding is cached, **< 40 ms** cold on Apple silicon.
  - Background indexing throughput: **≥ 25 stills/sec** (including 320 px thumbnail decode) on M1/M2/M3/M4, zero main-thread stalls (`frame drop = 0`).

## Model and platform

Resolve the model by the plan 00 manifest ID. Use `ModelActionButton` and `InlineModelDownloadPrompt` for install through `ModelStore` and obtain inference leases through `ModelRuntime`. Derive the display name and exact bytes from the active manifest. Headless analysis uses installed assets unless the caller explicitly opts into a download.

### MobileCLIP licence verification (rejected for shipping weights)

We verified the code and weights licences of `apple/ml-mobileclip` separately from primary sources:

| Component | Source | Licence | Verdict |
|---|---|---|---|
| MobileCLIP / MobileCLIP2 code | `https://github.com/apple/ml-mobileclip/blob/main/LICENSE` | **MIT** (`ml-mobileclip-dr` uses Apple Sample Code License) | Permissive |
| MobileCLIP & MobileCLIP2 model weights | `https://github.com/apple/ml-mobileclip/blob/main/LICENSE_MODELS` and Hugging Face `apple/MobileCLIP2-*`, `apple/MobileCLIP-S0`..`B-LT` | **Apple Machine Learning Research Model License Agreement (`apple-amlr`)** — non-commercial, scientific research only, revocable, prohibits use in products/services | **Rejected** |
| MobileCLIP DataCompDR dataset | `https://github.com/apple/ml-mobileclip/blob/main/LICENSE_DATA` | **CC-BY-NC-ND** | Non-commercial |

*Note:* Although the initial 2024 MobileCLIP v1 release used `apple-ascl` (`LICENSE_weights_data`) and the older untouched `apple/coreml-mobileclip` Hugging Face repo still shows that legacy metadata, Apple replaced the upstream weight licence with `apple-amlr` in 2025 across both MobileCLIP v1 and MobileCLIP2 repos. Lutty will **not** ship MobileCLIP weights.

### Selected model: OpenCLIP `ViT-B-32` (`laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K`)

**Release gate.** LAION’s checkpoint metadata says MIT, matching the OpenCLIP code grant. The card also describes deployed use as out of scope and advises in-domain evaluation. Record those separately and obtain owner approval before enabling the model. The maintained OpenCLIP code and the LAION research checkpoint are separate provenance records. Use filename and Vision similarity until approval and evaluation. If the owner wants a publisher-supported retrieval model, evaluate Google SigLIP 2 instead as a replacement, with larger tokenizer and encoder packaging and a new embedding version. [LAION primary model card](https://huggingface.co/laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K) · [Model file tree](https://huggingface.co/laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K/tree/main) · [OpenCLIP MIT](https://github.com/mlfoundations/open_clip/blob/main/LICENSE) · [Google’s retrieval model](https://huggingface.co/google/siglip2-base-patch16-256)

| Property | Value |
|---|---|
| **Model** | OpenCLIP `ViT-B-32`, pretrained tag `datacomp_xl_s13b_b90k` |
| **Primary source URLs** | Weights: `https://huggingface.co/laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K` · Code: `https://github.com/mlfoundations/open_clip` |
| **Code licence** | **MIT** (`https://github.com/mlfoundations/open_clip/blob/main/LICENSE`) |
| **Weights licence** | **MIT** (verified in HF model card metadata `license: mit`) |
| **Parameters** | 151.3M total (Vision ViT-B/32: 87.85M, 12 layers, 768 width, 32×32 patches; Text: 63.43M, 12 layers, 512 width, vocab 49,408, context length 77) |
| **Embedding space** | 512-dimensional L2-normalized vectors (`Float16` on disk = 1,024 bytes/vector) |
| **Zero-shot accuracy** | 72.7% ImageNet-1k Top-1 (matches MobileCLIP-S2; +6.1 pp over LAION-2B ViT-B-32) |
| **Disk / download size** | Upstream safetensors is 605,143,284 bytes. Target **~155 MB** with 8-bit k-means weight palettization (Vision ~90 MB + Text ~65 MB + BPE `vocab.json`/`merges.txt` 1.5 MB). FP16 fallback: **~305 MB** (Vision 176 MB + Text 127 MB + tokenizer 1.5 MB). Hosted via `ModelStore` on first use. |
| **Format & Core ML conversion** | Two `.mlpackage` (`mlprogram`, `minimum_deployment_target=ct.target.macOS14`) built by a reproducible script `Scripts/convert-openclip-coreml.py` using `open_clip_torch` + `coremltools`:<br>1. `clip-vit-b32-image.mlpackage`: `ct.ImageType(shape=(1, 3, 224, 224), scale=1/255)` with CLIP `(mean=[0.4815, 0.4578, 0.4082], std=[0.2686, 0.2613, 0.2758])` and L2-normalization fused into the graph; outputs `(1, 512)` `Float16`.<br>2. `clip-vit-b32-text.mlpackage`: `Int32` `input_ids` `(1, 77)` → L2-normalized `(1, 512)` `Float16`. Patch `nn.MultiheadAttention` to explicit matmul attention if `coremltools` rejects fused `_native_multi_head_attention`.<br>Apply 8-bit palettization (`ct.optimize.coreml.palettize_weights`, `nbits=8`, `mode="kmeans"`) and assert cosine similarity ≥ 0.995 vs PyTorch FP32 on 100 test pairs; ship FP16 if any drift exceeds threshold. |
| **Tokenizer** | Pure-Swift CLIP byte-level BPE tokenizer (`CLIPTokenizer.swift`, ~180 LOC) reading `vocab.json` (961 KB) and `merges.txt` (525 KB) from the model folder; SOT `49406`, EOT `49407`, pad `0`, max 77 tokens. |
| **Compute units** | `MLComputeUnits.all` (ANE + GPU) on Apple silicon; `.cpuAndGPU` on Intel Macs. |
| **Speed estimate (Apple silicon)** | **Vision:** ~4–8 ms/image (49 patches) on M1–M4 ANE (*estimate; verify with benchmark test on M-series hardware*). **Text:** ~3–6 ms/query. **Cosine search (Accelerate `vDSP_mmul`):** < 1 ms for 10,000 × 512 vectors. |
| **Minimum macOS** | macOS 14.0+ (matches `Package.swift`). |
| **Fallback** | Filename search works with zero models. **Find Similar** falls back to `VNGenerateImageFeaturePrintRequest` (`VNGenerateImageFeaturePrintRequestRevision2`, macOS 14.0+, zero download). Style suggestions hide when no semantic model is installed. |

Keep one semantic model ID. If the owner chooses Google’s SigLIP 2 Base retrieval checkpoint, qualify its Apple-silicon Core ML path and download size before revising the catalogue. Replace the embedding index instead of mixing model vectors. [Google model card](https://huggingface.co/google/siglip2-base-patch16-256)

## Implementation

Use plan 00’s `AnalysisCacheKey` with `SourceFingerprint`, feature IDs media.embedding and media.feature-print, the backend ID and version, and parameters covering source representative PTS, orientation, preprocessing and model/revision; keep style history and queries outside source embedding keys. Feature wrappers use `AnalysisCache` for persistent payloads and `AnalysisScheduler` for cancellable analysis through `workspace.ml`, with Jobs progress after 500 ms.

### New files to add

**`Sources/LuttyCore/ML/Semantic/`:**
- `CLIPTokenizer.swift` — Pure-Swift byte-level BPE tokenizer matching OpenCLIP (`vocab.json` + `merges.txt`).
- `SemanticModel.swift` — Actor wrapping `ModelStore` manifest entry `openclip-vit-b32` with image encoder, text encoder and tokenizer artifacts, lazy Core ML model loading, idle unload after 120 s of inactivity (frees ~200 MB RAM), and `embed(image: CGImage) async throws -> [Float16]` / `embed(text: String) async throws -> [Float16]`.
- `SemanticIndexStore.swift` — SQLite store at `~/Library/Caches/Lutty/SemanticIndex/index.sqlite` (`0o600` permissions, `NSURLIsExcludedFromBackupKey = true`). Tables:
  - `items(identity_hash TEXT PRIMARY KEY, path TEXT, model_id TEXT, model_version TEXT, mean_embedding BLOB, updated_at REAL)`
  - `frames(identity_hash TEXT, time_seconds REAL, embedding BLOB, PRIMARY KEY(identity_hash, time_seconds))`
  - Keyed by `SourceFingerprint` (device, inode, size, mtime — same fields as `PreviewCache.Key` in `Sources/LuttyCore/PreviewCache.swift`), using the shared embedding key above.
  - Enforces configurable disk cap (default 256 MB) with LRU eviction by `updated_at`.
- `SemanticIndexer.swift` — Background actor for incremental folder indexing. Decodes stills via `PreviewMedia.poster(from:longEdge: 320)` (fast embedded EXIF thumbnail for RAW/JPEG) and samples video frames uniformly (1 frame / 2.0 s, clamped to 3…24 frames, decoded at 320 px via `AVAssetImageGenerator`, with base S-Log3 normalization for log clips so flat log footage embeds accurately!). Emits progress updates for `BackgroundJobs` and honours cooperative cancellation and pause tokens.
- `SemanticSearch.swift` — Hybrid search & Find Similar engine:
  - Loads resident `Float16` matrix for the active folder into a contiguous `[Float]` buffer (`N × 512`, e.g., 5,000 items = 10 MB RAM) and computes cosine similarity via Accelerate `cblas_sgemv` / `vDSP_mmul`.
  - Query expansion: encodes both the raw query and `"a photo of <query>"` (averaged and re-normalized) to improve zero-shot CLIP calibration; applies threshold `τ = 0.22` (configurable) and returns `SemanticMatch(url, score, bestTime: Double?, source: .filename | .semantic | .both)`.
  - Vision FeaturePrint fallback for `findSimilar` when OpenCLIP is not downloaded (`VNGenerateImageFeaturePrintRequestRevision2`).
- `StyleSuggestionEngine.swift` — Ranks styles for a target image embedding:
  - Ships a small bundled resource `StyleScenePrototypes.json` (~60 KB, generated offline by the conversion script using the exact OpenCLIP text encoder) containing 24 scene prototype vectors (e.g., `golden_hour_sunset`, `ocean_beach`, `portrait_studio`, `night_neon`, `monochrome_architecture`, `forest_botanical`, `snow_overcast`, `warm_interior`, `high_contrast_street`, `pastel_floral`, etc.) and an explicit weight matrix mapping each scene to `StockLook` cases from `Sources/LuttyCore/CreativeLooks.swift`.
  - Reads `StyleUsageHistory` (stored in `LibrarySnapshot` / `library.sqlite`, capped at 5,000 entries of `(embeddingSpaceID: String, embedding: [Float16], styleToken: String, timestamp: TimeInterval)` — ~5 MB max at cap).
  - Tag history and prototypes with the same model, preprocessing and normalization version as the active encoder. Ignore incompatible vectors even if their dimensions match. Test switching between two 512-dimensional encoders.
  - Computes `sceneScore` (dot product with prototypes → top-3 softmax → style affinity) and `historyScore` (top-12 k-NN with cosine ≥ 0.65, exponential recency decay half-life 90 days), blending `score = (1 - α) * sceneScore + α * historyScore` where `α = min(0.75, Double(similarCount) / 6.0 * 0.75)`.
  - Returns top 5 `StyleSuggestion(styleToken, title, score, reason: String)` filtered to currently available stock + imported styles (excluding styles already active at top of stack if desired, or marking active ones normally via `StyleTile`).

**`Sources/LuttyApp/`:**
- `SemanticSearchController.swift` — `@MainActor` observable controller owned by `Workspace`, holding debounced query task, active `similarAnchor: URL?`, `semanticMatches: [URL: SemanticMatch]`, `indexStatus`, `suggestedStyles: [StyleSuggestion]`, and `BackgroundJobs` registration.
- `SuggestedStylesRow.swift` — Horizontal single-row shelf of 5 `StyleTile` cards for `StylesPanel` (and optional leading items in `PhotoStyleCarousel`), with inline download prompt and collapsible header.

### Existing files to change

| File | Changes |
|---|---|
| `Sources/LuttyApp/LuttyApp.swift` | Add `semantic: SemanticSearchController` on `Workspace`; add `.relevance` to `MediaSort` (auto-engaged during semantic/similar queries); update `visibleMedia` / `filteredMedia(_:)` to merge filename matches + `semantic.matches` and sort by relevance; seek to `match.bestTime` when selecting a video from semantic search; record committed style selections to `StyleUsageHistory` inside `applyStyle` / `selectStyle`; pause `semantic.indexer` during `playing` and `exporting`. |
| `Sources/LuttyApp/MediaPanel.swift` | Update `TextField` placeholder to `"Search media or describe a scene"`, add trailing `Find Similar` button + clear button, render inline download card / index status line, split grid into `Filename matches` and `Visual matches` (with video timestamp pill on `MediaTile`), add `Find Similar` to `MediaTile` `.contextMenu`. |
| `Sources/LuttyApp/Filmstrip.swift` | Add `Find Similar` to tile `.contextMenu` and show timestamp pill when matching a semantic video query. |
| `Sources/LuttyApp/BatchBrowser.swift` | Wire `workspace.workflow.batchQuery` through `workspace.semantic` (hybrid filename + semantic filtering) and add `Find Similar` to `AssetTile` `.contextMenu`. |
| `Sources/LuttyApp/StylesPanel.swift` | Insert `SuggestedStylesRow(workspace: workspace)` above the `StyleTile` grid inside `Style Library` when `workspace.selection != nil && workspace.styleSearch.isEmpty`. |
| `Sources/LuttyApp/LibraryStore.swift` | Add optional `styleUsageHistory: [StyleUsageRecord]?` to `LibrarySnapshot` (or a dedicated `style_history` SQLite table in `library.sqlite`). |
| `Sources/LuttyCore/Shortcuts.swift` | Add `case findSimilar` in `.browser` scope (group `.media`, default `⇧⌘F`, title `"Find Similar Media"`), guarded in `ShortcutProfile.init(from:)` for older user profiles. |
| `Sources/LuttyApp/LuttySettings.swift` & `LuttySettingsPanel.swift` | Add `autoIndexOpenedFolders: Bool` (default `true`) and wire Semantic Search model row + the shared cache’s feature-level controls + `Reset Style Suggestions` under Settings › Models (from `Plans/00-ml-foundation-NEXT.md`). |
| `Sources/LuttyCLI/Contract.swift`, `WorkspaceOperation.swift`, `UIActions.swift` | Register `media index`, `media search`, `media similar`, `style suggest` commands and `find-similar` UI action. |

### Pipeline, caching, concurrency, and memory budgets

- **Data model & persistence:**
  - Embeddings payloads live in `AnalysisCache`. The SQLite search index is a rebuildable projection, cleared with the associated analysis cache/model and never synced.
  - Style preference history: `style_history` table in `~/Library/Application Support/Lutty/library.sqlite` (schema v2 migration; stores the model and preprocessing version with each 512-dim `Float16` embedding + `style_token` + `timestamp`, never raw image pixels or paths).
  - `EditHistory`, `AutomationStep`, `PortableEditRecipe`: unchanged — applying a suggested style produces a normal style transaction.
- **Concurrency:**
  - `SemanticIndexer` is a dedicated Swift actor; decodes thumbnails in bounded `TaskGroup` (max concurrency 1–2), yields when `Task.isCancelled` or paused by playback/export.
  - Text queries run on `SemanticModel` actor at `.userInitiated` priority and preempt batch indexing via a simple priority gate so search never waits behind folder indexing.
- **Memory budget:**
  - Vision + Text Core ML models resident: ~220 MB combined (unloaded after 120 s idle).
  - In-memory folder embedding matrix: 10,000 items × 512 × 4 B (`Float32` for `cblas_sgemv`) = **20 MB**.
  - Total steady-state overhead when idle: **< 25 MB**.

## CLI contract

Consistent with `CLI.md` (`version: 1`, `ok`, `result`/`error`, exit codes `0`/`1`/`2`/`3`; model lifecycle via `lutty-cli models fetch openclip-vit-b32` from `Plans/00-ml-foundation-NEXT.md`):

```sh
lutty-cli --workspace "$session" media index [--force] [--status]
lutty-cli --workspace "$session" media search "sunset beach" [--mode hybrid|filename|semantic] [--threshold 0.22] [--limit 50] [--select]
lutty-cli --workspace "$session" media similar Samples/Extra/Sony-RX100V-Flower.ARW [--limit 20] [--backend auto|openclip|vision] [--select]
lutty-cli --workspace "$session" style suggest [--file PATH] [--limit 5]
```

**JSON output (`media search`):**
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "query": "sunset beach",
    "mode": "hybrid",
    "model": "openclip-vit-b32@1.0",
    "indexedCount": 200,
    "totalCount": 200,
    "matches": [
      {
        "file": "/abs/path/C0042.MP4",
        "source": "semantic",
        "score": 0.314,
        "bestTime": 14.0
      }
    ]
  }
}
```

**JSON output (`style suggest`):**
```json
{
  "version": 1,
  "ok": true,
  "result": {
    "file": "/abs/path/Sony-RX100V-Flower.ARW",
    "suggestions": [
      { "styleKey": "vibrant", "title": "Vibrant", "score": 0.84, "reason": "Botanical / colorful subject" },
      { "styleKey": "luminous", "title": "Luminous", "score": 0.79, "reason": "Used on 2 similar shots" }
    ]
  }
}
```

If `--mode semantic` is requested and the model is not installed, returns exit `1` with error code `E_MODEL_MISSING` and hint `"Run: lutty-cli models fetch openclip-vit-b32"`. `media similar` with `--backend auto` falls back to `vision` and reports `"backend": "vision-featureprint"`.

## Verification

- **Unit tests (`Tests/LuttyCoreTests/SemanticSearchTests.swift`):**
  - `CLIPTokenizer`: verify exact token IDs against OpenCLIP reference vectors for ASCII, punctuation, casing, Unicode/emoji, and 77-token truncation.
  - `SemanticIndexStore`: verify `SourceFingerprint` cache hits/misses on mtime change, incremental updates, LRU eviction at byte limit, and `0o600` file permissions.
  - `SemanticSearch`: deterministic cosine ranking with synthetic normalized vectors, hybrid filename-first ordering, threshold filtering, and video best-frame timestamp extraction.
  - `StyleSuggestionEngine`: verify cold-start scene ranking, k-NN personalization boost after recording 3 style applications on similar embeddings, recency decay, and filtering out missing imported styles.
- **Fixture tests (bundled `Samples/` + `Samples/Extra/`):**
  - Index `Samples/Media/Sony-a7IV.ARW`, `Samples/Extra/Sony-RX100V-Flower.ARW`, `Samples/Extra/Lavender-Rec709.mp4`, `Samples/Extra/Pacific-Arena-Cove-Stereo.mp4`, `Samples/Media/SLog3-Cine-MovingChart.mp4` (when model is present in CI/dev cache; gated with an env flag for offline CI).
  - Acceptance thresholds:
    - Query `"purple lavender field"` ranks `Lavender-Rec709.mp4` #1 (cosine ≥ 0.25).
    - Query `"ocean coastline waves"` ranks `Pacific-Arena-Cove-Stereo.mp4` #1 (cosine ≥ 0.25).
    - Query `"close up flower"` ranks `Sony-RX100V-Flower.ARW` #1 (cosine ≥ 0.25).
    - `media similar Lavender-Rec709.mp4` ranks `Lavender-SLog3-Cine-Derived.mp4` and `Lavender-Stereo-Demo.mp4` ahead of `Pacific-Arena-Cove-Stereo.mp4` (both OpenCLIP and Vision FeaturePrint fallback).
- **Performance measurements:**
  - Indexing 100 mixed stills: ≥ 20 stills/sec on M-series; main-thread hitch = 0 ms.
  - Query latency (text embed + scan 5,000 vectors): p95 < 30 ms.
  - Core ML 8-bit palettized vs PyTorch FP32: mean cosine similarity ≥ 0.995 across 100 test images/prompts.
- **UI & CLI checks:**
  - `lutty-cli ui screenshot --page media` with active semantic search results (filename + visual sections and video timestamp pill).
  - `lutty-cli ui screenshot --page looks` showing the `Suggested for this shot` row.
  - `lutty-cli ui action find-similar` headless state check and `view layout` verification.

## Stages

1. **Stage 1 — Filename and Vision similarity.** Wire `Find Similar` and shared search into Media, Filmstrip and Batch. Cache compatible Vision prints through plan 00 and add the baseline CLI.
2. **Stage 2 — Optional checkpoint and index evaluation.** Build the pinned conversion, tokenizer, `SemanticModel` and index projection. Check parity, intended-use and deployment gates on the local query corpus.
3. **Stage 3 — Semantic results and indexing UI.** If qualified, enable the one manifest ID, first-use download, video representative sampling and hybrid ranking. Ship dynamic status and compatible model removal.
4. **Stage 4 — Style Suggestions.** Add the `style_history` table, `StyleScenePrototypes.json` and `StyleSuggestionEngine`. Wire the shelf into Styles, add reset in Settings and document CLI parity.

## Risks and open questions

- **English bias of DataComp-XL CLIP:** `laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K` is predominantly English. Non-English queries will have weaker recall until a multilingual replacement is qualified.
- **8-bit palettization drift on text encoder:** Verify during Stage 2 conversion that 8-bit palettization on `clip-vit-b32-text.mlpackage` preserves retrieval Recall@5 within 0.5% of FP16; if text quantization degrades short queries, keep Text at FP16 (127 MB) and palettize only Vision (90 MB) for a ~218 MB total package.
- **S-Log3 / ungraded RAW embedding quality:** Video clips in S-Log3 look washed-out unless converted through `GradeEngine`'s built-in `.standard` log rendering before embedding. `SemanticIndexer` must apply `MediaFiles.input(for:)` default log rendering during frame extraction so S-Log3 clips match normal color queries (e.g., `"purple lavender"`).
- **Similarity threshold calibration:** Cosine scores in OpenCLIP DataComp-XL cluster roughly in `0.18–0.36`; threshold `τ = 0.22` should be validated on a 50-query benchmark set (including negative/absent queries like `"snowy mountain"` against a beach folder) to ensure false-positive rate stays below 5%.
