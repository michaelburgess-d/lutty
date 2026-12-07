# Plan 50 Stage 2 — OpenCLIP evaluation spike results (EVALUATION ONLY)

**Status: STOPPED at the owner gate.** Nothing here ships. No manifest entry was
added, no model is downloadable or bundled, and no weights are in git. The
checkpoint and converted artifacts live only in the spike cache
(`~/Library/Caches/Lutty/spike-openclip/`) on the machine that ran this.

Run date: 7 Dec 2026 · Machine: Apple M4 Pro, macOS 26.6.2 · Workstream:
`ws4/plan-50-semantic-search`

## Provenance (verified from primary sources during the spike)

- Checkpoint: `laion/CLIP-ViT-B-32-DataComp.XL-s13B-b90K`
  (`open_clip_model.safetensors`, 605,143,284 B — exactly the size Plan 50 states)
- Weights SHA-256: `3c00043509d2e3f35ec62bd85a643a393883dcda624d8208d034cc390c708297`
- HF API `cardData.license`: `mit` (checkpoint card). OpenCLIP code: MIT.
  The card's "deployed use out of scope / evaluate in-domain" language remains
  an **owner decision item** per Plan 50's release gate — licence metadata and
  intended-use posture are separate records.
- Tokenizer assets: `vocab.json` 862,328 B, `merges.txt` 524,657 B
  (Plan 50's 961 KB vocab figure is stale; measured 862,328 B).
- MobileCLIP weights: **rejected** (Apple AMLR, non-commercial) — not used anywhere.

## Toolchain (reproducibility)

Python 3.13.18 · torch 2.15.0 · coremltools 9.0 · open_clip_torch 4.2.2 ·
scikit-learn 1.9.1 · numpy 2.5.5 · pillow 13.0.0 · safetensors 0.8.0
(coremltools warns torch 2.15 is untested; 2.7 is its tested ceiling —
conversion and prediction both worked.)

Scripts: `Scripts/convert-openclip-coreml.py`, `Scripts/eval-openclip.py`
(seed 0; conversion took 3 iterations: batch-first text wrapper via
`encode_text`, scikit-learn install, causal-mask `-inf`→`-10000` clamp so
k-means palettization doesn't try to cluster the mask constant).

## Artifact sizes (exact bytes)

| Artifact | Bytes | MiB |
|---|---:|---:|
| `clip-vit-b32-image.mlpackage` (FP16) | 175,839,679 | 167.69 |
| `clip-vit-b32-text.mlpackage` (FP16) | 127,006,972 | 121.12 |
| `clip-vit-b32-image-palettized.mlpackage` (8-bit k-means) | 88,168,643 | 84.08 |
| `clip-vit-b32-text-palettized.mlpackage` (8-bit k-means) | 63,709,800 | 60.76 |
| tokenizer (`vocab.json` + `merges.txt`) | 1,386,985 | 1.32 |

Package totals: FP16 ≈ **304.2 MB** · fully palettized ≈ **153.3 MB** ·
image-FP16 + text-palettized ≈ **240.9 MB**. All > 100 MB, so Plan 00's
download-on-demand class applies in every variant.

## Parity vs PyTorch FP32 (gate: mean cosine ≥ 0.995, Plan 50)

32 seeded synthetic images + 16 fixed prompts, Core ML vs FP32 reference:

| Backend | Image mean (min) | Text mean (min) | Verdict |
|---|---|---|---|
| FP16 | 0.999998 (0.999994) | 1.000000 (0.999999) | **PASS** |
| Palettized 8-bit | 0.993443 (0.937198) | 0.999933 (0.999906) | **FAIL (image)** |

By Plan 50's own rule ("ship FP16 if any drift exceeds threshold"), the
palettized **image** encoder does not qualify as-is. The palettized **text**
encoder passes easily — the opposite split from Plan 50's risk note, which
feared text drift. Corpus rankings under palettized were identical to FP16
(synthetic patterns are adversarial for k-means); a real-image parity set and
per-layer exclusion (patch embedding / final blocks) are the follow-up if the
owner wants the 153 MB package.

## Latency (Core ML via coremltools predict, median of 20, M4 Pro)

| Backend | Text embed | Image embed |
|---|---:|---:|
| FP16 | 3.44 ms | 4.62 ms |
| Palettized | 4.16 ms | 5.64 ms |

Both inside Plan 50 targets (< 25 ms query path; ≥ 25 stills/s indexing
budget). Palettized was slightly *slower* here (dequantization overhead).

## Local query corpus (bundled Samples; one ffmpeg poster frame per video)

Corpus: 7–8 files (Lavender ×3, Pacific, MovingChart ×2, Portrait jpg,
Flower via `sips`-decoded PNG from the ARW for the palettized run).
FP16 and palettized rankings were identical; cosines from the FP16 run:

| Query | Expected | Result |
|---|---|---|
| "purple lavender field" | `Lavender-Rec709.mp4` #1, ≥ 0.25 | **#3 (0.2062)** — top 3 are all Lavender variants of the same footage (S-Log3-Derived 0.2241, Stereo 0.2082); family recall perfect, exact-file #1 missed, scores straddle τ=0.22 |
| "ocean coastline waves" | `Pacific-Arena-Cove-Stereo.mp4` #1, ≥ 0.25 | **#1 (0.2302)**, 2.6× over #2; rank passes, 0.25 score hope missed |
| "close up flower" | `Sony-RX100V-Flower.ARW` #1, ≥ 0.25 | **#4 (0.1664)** behind all three Lavender (flower) videos — semantic near-miss; fails plan acceptance on this corpus/method |
| "snowy mountain" (negative) | no false positives | max cosine **0.1009** — cleanly below any τ in 0.15–0.22 |

Find Similar (image→image, anchor `Lavender-Rec709.mp4`): both Lavender
relatives (0.9870 / 0.8717) outrank Pacific (0.3578) — **PASS** in both backends.

Calibration findings for the owner gate:
- Plan thresholds (τ=0.22, acceptance ≥ 0.25) are optimistic for this
  checkpoint on Lutty's own footage: true positives cluster at 0.17–0.23.
  τ ≈ 0.15–0.18 separates positives from the negative query here.
- Single poster frames under-represent video content; Plan 50 Stage 3 samples
  3–24 frames/clip, which should help the lavender/flower cases.
- Query expansion (`"a photo of …"` averaging, in the Stage 3 design) was not
  evaluated; raw queries only.
- The S-Log3-derived lavender clip outscored its Rec.709 sibling for the
  lavender query — log-footage embedding degradation was not observed on this
  sample, contrary to the plan's risk note (single data point).

## Tokenizer parity (Swift `CLIPTokenizer` vs `open_clip.get_tokenizer`)

Byte-exact token IDs on 7 probes with the real vocab/merges: ASCII,
contractions (`"Don't stop!"` → `[49406, 847, 713, 1691, 256, 49407]`),
casing/whitespace/digits, Unicode+emoji (`"Café — naïve résumé 🌅 beach"`),
empty string, and 77-token truncation with EOT preserved as final non-pad
token. Known deviation: no `ftfy`/HTML-unescape cleaning (documented in the
Swift source); normal search queries unaffected.

## Owner decision needed (gate)

1. Accept the LAION DataComp-XL checkpoint's MIT-metadata + out-of-scope-card
   posture for a shipped download, or redirect to an alternative
   (e.g. SigLIP 2 evaluation) per Plan 50.
2. Package choice if accepted: FP16 ≈304 MB (parity-clean), mixed
   image-FP16 + text-palettized ≈241 MB (parity-clean per-encoder), or fund a
   palettization-quality follow-up for the ≈153 MB package.
3. Threshold τ: adopt a calibrated value (~0.16) with a 50-query benchmark
   before Stage 3 ships, per Plan 50's risk section.
