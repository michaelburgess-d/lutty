# CRNNoise

Vendored [Xiph RNNoise](https://github.com/xiph/rnnoise) (BSD-3-Clause, see `COPYING`) compiled directly into Lutty with its trained neural model embedded so denoising requires no runtime downloads.

## Provenance

- **Upstream repository:** `https://github.com/xiph/rnnoise`
- **Upstream commit:** `70f1d256acd4b34a572f999a05c87bf00b67730d` (`v0.2-22-g70f1d25`, 2025-02-22)
- **Model archive:** `https://media.xiph.org/rnnoise/models/rnnoise_data-0a8755f8e2d834eff6a54714ecc7d75f9932e845df35f8b59bc52a7cfe6e8b37.tar.gz`
- **Model archive SHA-256:** `0a8755f8e2d834eff6a54714ecc7d75f9932e845df35f8b59bc52a7cfe6e8b37`

## Local packaging notes

- SwiftPM builds the upstream library sources and embeds only the default model. The smaller alternate model and the training checkpoints from the archive are omitted.
- macOS builds use NEON on arm64 and baseline SSE2 on x86_64. The optional x86 runtime dispatch and its SSE4.1 and AVX2 sources are omitted. The local `nnet.h` removes the upstream advisory about opting into newer x86 instructions.
- `denoise.c` checks file lengths before converting them to the model API's integer size and handles file and allocation failures.
- `DISABLE_DEBUG_FLOAT=1` matches the upstream default. Stripping the excluded debug float weights reduced `rnnoise_data.c` from 78,003,012 bytes to 15,832,750 bytes. The remaining arrays contain the default model's quantized weights, required float layers, and metadata.
