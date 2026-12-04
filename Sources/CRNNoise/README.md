# CRNNoise

Vendored [Xiph RNNoise](https://github.com/xiph/rnnoise) (BSD-3-Clause, see `COPYING`) compiled directly into Lutty with its trained neural model bundled so denoising requires no runtime downloads.

## Provenance

- **Upstream repository:** `https://github.com/xiph/rnnoise`
- **Upstream commit:** `70f1d256acd4b34a572f999a05c87bf00b67730d` (`v0.2-22-g70f1d25`, 2025-02-22)
- **Model archive:** `https://media.xiph.org/rnnoise/models/rnnoise_data-0a8755f8e2d834eff6a54714ecc7d75f9932e845df35f8b59bc52a7cfe6e8b37.tar.gz`
- **Model archive SHA-256:** `0a8755f8e2d834eff6a54714ecc7d75f9932e845df35f8b59bc52a7cfe6e8b37`

## Local packaging notes

- SwiftPM builds the upstream library sources and packages the default model and COPYING in Lutty_CRNNoise.bundle. The app carries this bundle in Contents/Resources. A standalone CLI finds it beside the executable. The loader validates the decompressed weights and initializes the model once per process. If initialization fails, the Swift denoiser uses its latency-aligned dry signal and reports zero voice activity. The smaller alternate model and the training checkpoints from the archive are omitted.
- macOS builds use NEON on arm64 and the compiler-selected SIMD baseline on x86_64. The optional x86 runtime dispatch and its SSE4.1 and AVX2 sources are omitted. The local `nnet.h` removes the upstream advisory about opting into newer x86 instructions.
- `denoise.c` checks file lengths before converting them to the model API's integer size and handles file and allocation failures.
- `DISABLE_DEBUG_FLOAT=1` matches the upstream default. Both architectures use the same 2,849,789-byte LZFSE resource containing the quantized weights, required float layers and metadata.
