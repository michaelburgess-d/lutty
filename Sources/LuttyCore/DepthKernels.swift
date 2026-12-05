import CoreGraphics
import CoreImage
import Foundation
import Metal
import os
import simd

// MARK: - Runtime-Compiled Metal Compute Pipeline Cache (Zero .metal files, Zero CIKL)

private final class DepthMetalLibrary: @unchecked Sendable {
    static let shared = DepthMetalLibrary()

    struct Pipelines {
        let transfer: MTLComputePipelineState
        let scenePrep: MTLComputePipelineState
        let haze: MTLComputePipelineState
        let fgTileMax: MTLComputePipelineState
        let fgTileDilate: MTLComputePipelineState
        let lensBlur: MTLComputePipelineState
        let rangeMask: MTLComputePipelineState
        let overlay: MTLComputePipelineState
    }

    private let lock = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Pipelines]())

    func pipelines(for device: MTLDevice) -> Pipelines? {
        let id = ObjectIdentifier(device)
        if let cached = lock.withLock({ $0[id] }) {
            return cached
        }
        guard let library = try? device.makeLibrary(source: Self.metalSource, options: nil),
              let fTransfer = library.makeFunction(name: "depth_rec709_transfer"),
              let fScenePrep = library.makeFunction(name: "depth_scene_linear_prep"),
              let fHaze = library.makeFunction(name: "depth_atmospheric_haze"),
              let fFgTileMax = library.makeFunction(name: "depth_fg_tile_max"),
              let fFgTileDilate = library.makeFunction(name: "depth_fg_tile_dilate"),
              let fLensBlur = library.makeFunction(name: "depth_lens_blur"),
              let fRangeMask = library.makeFunction(name: "depth_range_mask"),
              let fOverlay = library.makeFunction(name: "depth_overlay"),
              let pTransfer = try? device.makeComputePipelineState(function: fTransfer),
              let pScenePrep = try? device.makeComputePipelineState(function: fScenePrep),
              let pHaze = try? device.makeComputePipelineState(function: fHaze),
              let pFgTileMax = try? device.makeComputePipelineState(function: fFgTileMax),
              let pFgTileDilate = try? device.makeComputePipelineState(function: fFgTileDilate),
              let pLensBlur = try? device.makeComputePipelineState(function: fLensBlur),
              let pRangeMask = try? device.makeComputePipelineState(function: fRangeMask),
              let pOverlay = try? device.makeComputePipelineState(function: fOverlay) else {
            return nil
        }
        let built = Pipelines(
            transfer: pTransfer,
            scenePrep: pScenePrep,
            haze: pHaze,
            fgTileMax: pFgTileMax,
            fgTileDilate: pFgTileDilate,
            lensBlur: pLensBlur,
            rangeMask: pRangeMask,
            overlay: pOverlay
        )
        lock.withLock { $0[id] = built }
        return built
    }

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct TransferParams {
        int toLinear; // 1 = from709 (Rec.709 -> linear), 0 = to709 (linear -> Rec.709)
        int offsetX;
        int offsetY;
        int srcWidth;
        int srcHeight;
        int outWidth;
        int outHeight;
    };

    struct ScenePrepParams {
        float4 rowR;        // xyz = matrix row R, w = decodesLinearLight (1 or 0)
        float4 rowG;        // xyz = matrix row G, w = black
        float4 rowB;        // xyz = matrix row B, w = gamutStart
        float4 autoGains;   // xyz = autoGains
        float4 pictureGains;// xyz = pictureGains
        float4 gamutScale;  // xyz = gamut.scale
        int offsetX;
        int offsetY;
        int srcWidth;
        int srcHeight;
        int outWidth;
        int outHeight;
    };

    struct HazeParams {
        float amount;
        float startDistance;
        float falloff;
        float tint;
        float airlightScale;
        int colorOffsetX;
        int colorOffsetY;
        int depthOffsetX;
        int depthOffsetY;
        int colorWidth;
        int colorHeight;
        int depthWidth;
        int depthHeight;
        int outWidth;
        int outHeight;
    };

    struct FgTileParams {
        float maxRadiusPx;
        float focus;
        float focusRange;
        int depthWidth;
        int depthHeight;
        int tileWidth;
        int tileHeight;
        int dilateTiles;
    };

    struct LensBlurParams {
        float maxRadiusPx;
        float focus;
        float focusRange;
        float highlightBoost;
        float edgeProtect;
        int aperture;        // 0 = circular, 1 = 7-blade, 2 = 9-blade, 3 = oval
        int tapCount;        // 16 interactive, 48/64 full
        int swapAnamorphic;  // 1 when quarterTurns is odd (90/270 deg) so oval renders vertically
        int hasSoftMip;      // 1 when prefiltered softColor/softDepth mip textures are provided
        int colorOffsetX;
        int colorOffsetY;
        int depthOffsetX;
        int depthOffsetY;
        int softColorOffsetX;
        int softColorOffsetY;
        int softDepthOffsetX;
        int softDepthOffsetY;
        int colorWidth;
        int colorHeight;
        int depthWidth;
        int depthHeight;
        int softColorWidth;
        int softColorHeight;
        int softDepthWidth;
        int softDepthHeight;
        int outWidth;
        int outHeight;
        int tileWidth;
        int tileHeight;
    };

    struct RangeMaskParams {
        float nearBound;
        float farBound;
        float falloff;
        int depthOffsetX;
        int depthOffsetY;
        int depthWidth;
        int depthHeight;
        int outWidth;
        int outHeight;
    };

    struct OverlayParams {
        int mode;           // 1 = focusBand, 2 = depthMap
        float focusDepth;
        float focusRange;
        int colorOffsetX;
        int colorOffsetY;
        int depthOffsetX;
        int depthOffsetY;
        int colorWidth;
        int colorHeight;
        int depthWidth;
        int depthHeight;
        int outWidth;
        int outHeight;
    };

    inline float from709_scalar(float x) {
        if (x < 0.0f) { return x / 4.5f; }
        return x < 0.081f ? x / 4.5f : max(0.018f, pow((x + 0.099f) / 1.099f, 1.0f / 0.45f));
    }

    inline float to709_scalar(float x) {
        if (x < 0.0f) { return 4.5f * x; }
        return x < 0.018f ? 4.5f * x : 1.099f * pow(x, 0.45f) - 0.099f;
    }

    inline float slog3_decode(float value) {
        float code = value * 1023.0f;
        return code >= 171.2102947f
            ? pow(10.0f, (code - 420.0f) / 261.5f) * 0.19f - 0.01f
            : (code - 95.0f) * 0.01125f / (171.2102947f - 95.0f);
    }

    inline float3 compress_gamut(float3 rgb, float3 scale, float start) {
        float peak = max(rgb.r, max(rgb.g, rgb.b));
        if (peak <= 0.0f) { return float3(0.0f); }
        float3 dist = (float3(peak) - rgb) / peak;
        float3 over = max(float3(0.0f), dist - float3(start)) / max(scale, float3(1e-5f));
        float3 comp = float3(start) + scale * over / pow(float3(1.0f) + pow(over, float3(1.2f)), float3(1.0f / 1.2f));
        dist = mix(dist, comp, step(float3(start), dist));
        return max(float3(0.0f), float3(peak) - dist * peak);
    }

    inline float rec709_luma(float3 rgb) {
        return dot(rgb, float3(0.2126f, 0.7152f, 0.0722f));
    }

    inline float specular_weight(float luma, float highlightBoost) {
        float sdrKnee = smoothstep(0.65f, 1.0f, luma) * 0.6f;
        float hdrExcess = max(0.0f, luma - 1.0f) * 1.5f;
        return 1.0f + highlightBoost * (sdrKnee + hdrExcess);
    }

    inline float4 unpremul(float4 p) {
        if (p.a <= 1e-5f) { return float4(0.0f, 0.0f, 0.0f, 0.0f); }
        return float4(p.rgb / p.a, p.a);
    }

    inline float4 premul(float4 p) {
        return float4(p.rgb * p.a, p.a);
    }

    inline float signed_coc(float d, float focus, float focusRange, float maxRadiusPx) {
        float halfBand = max(0.0f, focusRange) * 0.5f;
        float delta = d - focus;
        float absDelta = abs(delta);
        if (absDelta <= halfBand) { return 0.0f; }
        float signVal = delta >= 0.0f ? 1.0f : -1.0f;
        float denom = max(0.05f, 1.0f - focusRange);
        float norm = clamp((absDelta - halfBand) / denom, 0.0f, 1.0f);
        return signVal * norm * maxRadiusPx;
    }

    inline float2 aperture_offset(float r, float theta, int aperture, int swapAnamorphic) {
        if (aperture == 1 || aperture == 2) {
            float sides = (aperture == 1) ? 7.0f : 9.0f;
            float sector = (2.0f * M_PI_F) / sides;
            float localAngle = fmod(theta, sector);
            if (localAngle < 0.0f) { localAngle += sector; }
            localAngle -= sector * 0.5f;
            float polyScale = cos(M_PI_F / sides) / max(0.2f, cos(localAngle));
            float pr = r * polyScale;
            return float2(cos(theta) * pr, sin(theta) * pr);
        }
        if (aperture == 3) {
            // Anamorphic 1.6:1 vertical oval bokeh squeeze (rotated into source coordinates when quarterTurns is odd).
            if (swapAnamorphic != 0) {
                return float2(cos(theta) * r, sin(theta) * r / 1.6f);
            }
            return float2(cos(theta) * r / 1.6f, sin(theta) * r);
        }
        return float2(cos(theta) * r, sin(theta) * r);
    }

    inline float3 turbo_colormap(float x) {
        float t = clamp(x, 0.0f, 1.0f);
        const float4 kRedVec4 = float4(0.13572138f, 4.61539260f, -42.66032258f, 132.13108234f);
        const float4 kGreenVec4 = float4(0.09140261f, 2.19418839f, 4.84296658f, -14.18503333f);
        const float4 kBlueVec4 = float4(0.10667330f, 12.64194608f, -60.58204836f, 110.36276771f);
        const float2 kRedVec2 = float2(-152.94239396f, 59.28637943f);
        const float2 kGreenVec2 = float2(4.27729857f, 2.82956604f);
        const float2 kBlueVec2 = float2(-89.90310912f, 27.34824973f);
        float4 v4 = float4(1.0f, t, t * t, t * t * t);
        float2 v2 = v4.zw * v4.z;
        return clamp(float3(
            dot(v4, kRedVec4) + dot(v2, kRedVec2),
            dot(v4, kGreenVec4) + dot(v2, kGreenVec2),
            dot(v4, kBlueVec4) + dot(v2, kBlueVec2)
        ), 0.0f, 1.0f);
    }

    kernel void depth_rec709_transfer(
        texture2d<float, access::read> src [[texture(0)]],
        texture2d<float, access::write> dst [[texture(1)]],
        constant TransferParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.outWidth || int(gid.y) >= params.outHeight) { return; }
        int sx = clamp(int(gid.x) + params.offsetX, 0, params.srcWidth - 1);
        int sy = clamp(int(gid.y) + params.offsetY, 0, params.srcHeight - 1);
        float4 p = unpremul(src.read(uint2(sx, sy)));
        float3 rgb;
        if (params.toLinear != 0) {
            rgb = float3(from709_scalar(p.r), from709_scalar(p.g), from709_scalar(p.b));
        } else {
            rgb = float3(to709_scalar(p.r), to709_scalar(p.g), to709_scalar(p.b));
        }
        rgb = select(rgb, float3(0.0f), isnan(rgb) || isinf(rgb));
        dst.write(premul(float4(rgb, p.a)), gid);
    }

    kernel void depth_scene_linear_prep(
        texture2d<float, access::read> src [[texture(0)]],
        texture2d<float, access::write> dst [[texture(1)]],
        constant ScenePrepParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.outWidth || int(gid.y) >= params.outHeight) { return; }
        int sx = clamp(int(gid.x) + params.offsetX, 0, params.srcWidth - 1);
        int sy = clamp(int(gid.y) + params.offsetY, 0, params.srcHeight - 1);
        float4 p = unpremul(src.read(uint2(sx, sy)));
        float3 code = params.rowR.w > 0.5f
            ? max(float3(0.0f), p.rgb)
            : float3(slog3_decode(p.r), slog3_decode(p.g), slog3_decode(p.b));
        float3 cam = float3(dot(params.rowR.xyz, code), dot(params.rowG.xyz, code), dot(params.rowB.xyz, code));
        float3 rgb = compress_gamut(cam * params.autoGains.xyz, params.gamutScale.xyz, params.rowB.w);
        float3 shadow = max(float3(0.0f), float3(1.0f) - rgb / 0.18f);
        rgb = max(float3(0.0f), rgb - params.rowG.w * shadow * shadow);
        rgb = max(float3(0.0f), rgb * params.pictureGains.xyz);
        rgb = select(rgb, float3(0.0f), isnan(rgb) || isinf(rgb));
        dst.write(premul(float4(rgb, p.a)), gid);
    }

    kernel void depth_atmospheric_haze(
        texture2d<float, access::read> colorTex [[texture(0)]],
        texture2d<float, access::read> depthTex [[texture(1)]],
        texture2d<float, access::write> dst [[texture(2)]],
        constant HazeParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.outWidth || int(gid.y) >= params.outHeight) { return; }
        int cx = clamp(int(gid.x) + params.colorOffsetX, 0, params.colorWidth - 1);
        int cy = clamp(int(gid.y) + params.colorOffsetY, 0, params.colorHeight - 1);
        int dx = clamp(int(gid.x) + params.depthOffsetX, 0, params.depthWidth - 1);
        int dy = clamp(int(gid.y) + params.depthOffsetY, 0, params.depthHeight - 1);

        float4 p = unpremul(colorTex.read(uint2(cx, cy)));
        float d = clamp(depthTex.read(uint2(dx, dy)).r, 0.0f, 1.0f);
        if (params.amount <= 0.0f || d <= params.startDistance) {
            dst.write(premul(p), gid);
            return;
        }
        float dEff = clamp((d - params.startDistance) / max(0.05f, 1.0f - params.startDistance), 0.0f, 1.0f);
        float exponent = mix(0.65f, 2.5f, clamp(params.falloff, 0.0f, 1.0f));
        float beta = clamp(params.amount, 0.0f, 1.0f) * 3.2f;
        float transmittance = exp(-beta * pow(dEff, exponent));

        float t = clamp(params.tint, -1.0f, 1.0f);
        float3 tintColor = (t >= 0.0f)
            ? float3(1.0f + 0.30f * t, 1.0f + 0.05f * t, 1.0f - 0.35f * t)
            : float3(1.0f + 0.25f * t, 1.0f + 0.05f * t, 1.0f - 0.30f * t);
        float3 airlight = max(float3(0.0f), tintColor) * params.airlightScale;
        float3 outRGB = max(float3(0.0f), p.rgb * transmittance + airlight * (1.0f - transmittance));
        outRGB = select(outRGB, float3(0.0f), isnan(outRGB) || isinf(outRGB));
        dst.write(premul(float4(outRGB, p.a)), gid);
    }

    kernel void depth_fg_tile_max(
        texture2d<float, access::read> depthTex [[texture(0)]],
        texture2d<float, access::write> tileRaw [[texture(1)]],
        constant FgTileParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.tileWidth || int(gid.y) >= params.tileHeight) { return; }
        int x0 = int(gid.x) * 16;
        int y0 = int(gid.y) * 16;
        int x1 = min(params.depthWidth, x0 + 16);
        int y1 = min(params.depthHeight, y0 + 16);
        float maxFg = 0.0f;
        for (int y = y0; y < y1; ++y) {
            for (int x = x0; x < x1; ++x) {
                float d = clamp(depthTex.read(uint2(x, y)).r, 0.0f, 1.0f);
                float coc = signed_coc(d, params.focus, params.focusRange, params.maxRadiusPx);
                if (coc < -0.5f) {
                    maxFg = max(maxFg, -coc);
                }
            }
        }
        tileRaw.write(float4(maxFg, 0.0f, 0.0f, 1.0f), gid);
    }

    kernel void depth_fg_tile_dilate(
        texture2d<float, access::read> tileRaw [[texture(0)]],
        texture2d<float, access::write> tileDilated [[texture(1)]],
        constant FgTileParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.tileWidth || int(gid.y) >= params.tileHeight) { return; }
        int r = max(1, params.dilateTiles);
        int tx = int(gid.x);
        int ty = int(gid.y);
        int minX = max(0, tx - r);
        int maxX = min(params.tileWidth - 1, tx + r);
        int minY = max(0, ty - r);
        int maxY = min(params.tileHeight - 1, ty + r);
        float best = 0.0f;
        for (int ny = minY; ny <= maxY; ++ny) {
            for (int nx = minX; nx <= maxX; ++nx) {
                best = max(best, tileRaw.read(uint2(nx, ny)).r);
            }
        }
        tileDilated.write(float4(best, 0.0f, 0.0f, 1.0f), gid);
    }

    kernel void depth_lens_blur(
        texture2d<float, access::read> colorTex [[texture(0)]],
        texture2d<float, access::read> depthTex [[texture(1)]],
        texture2d<float, access::read> tileFgTex [[texture(2)]],
        texture2d<float, access::read> softColorTex [[texture(3)]],
        texture2d<float, access::read> softDepthTex [[texture(4)]],
        texture2d<float, access::write> dst [[texture(5)]],
        constant LensBlurParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.outWidth || int(gid.y) >= params.outHeight) { return; }
        int cW = params.colorWidth;
        int cH = params.colorHeight;
        int dW = params.depthWidth;
        int dH = params.depthHeight;
        int cx = clamp(int(gid.x) + params.colorOffsetX, 0, cW - 1);
        int cy = clamp(int(gid.y) + params.colorOffsetY, 0, cH - 1);
        int dx = clamp(int(gid.x) + params.depthOffsetX, 0, dW - 1);
        int dy = clamp(int(gid.y) + params.depthOffsetY, 0, dH - 1);

        float4 centerP = unpremul(colorTex.read(uint2(cx, cy)));
        float centerD = clamp(depthTex.read(uint2(dx, dy)).r, 0.0f, 1.0f);
        float maxR = params.maxRadiusPx;
        if (maxR < 0.35f) {
            dst.write(premul(centerP), gid);
            return;
        }
        float centerCoC = signed_coc(centerD, params.focus, params.focusRange, maxR);
        float absCenterCoC = abs(centerCoC);
        float edgeProtect = clamp(params.edgeProtect, 0.0f, 1.0f);
        float highlightBoost = clamp(params.highlightBoost, 0.0f, 1.0f);

        // Two-layer Vogel-disk gather:
        // (A) Same-plane / background gather sampled directly at `absCenterCoC` so mid-ground planes get 100% tap density.
        // (B) Near-field foreground scatter bounded by the tile-dilated max foreground CoC.
        float centerLuma = rec709_luma(max(float3(0.0f), centerP.rgb));
        float centerSpec = specular_weight(centerLuma, highlightBoost);
        float3 baseSum = centerP.rgb * centerSpec;
        float baseWeight = centerSpec;

        const float goldenAngle = 2.39996323f;
        int taps = max(8, params.tapCount);
        float invTaps = 1.0f / float(taps);
        float invSqrtTaps = 1.0f / sqrt(float(taps));

        // Layer A: Same-plane / background gather at exact `absCenterCoC`.
        if (absCenterCoC >= 0.35f) {
            float gatherR = absCenterCoC;
            float tapSpacing = gatherR * invSqrtTaps;
            float baseSoftMix = (params.hasSoftMip != 0) ? smoothstep(1.2f, 3.0f, tapSpacing) : 0.0f;

            for (int i = 0; i < taps; ++i) {
                float rNorm = sqrt((float(i) + 0.5f) * invTaps);
                float theta = float(i) * goldenAngle;
                float2 pixOff = aperture_offset(rNorm, theta, params.aperture, params.swapAnamorphic) * gatherR;
                float dist = length(pixOff);

                int ox = int(round(pixOff.x));
                int oy = int(round(pixOff.y));
                int scx = clamp(cx + ox, 0, cW - 1);
                int scy = clamp(cy + oy, 0, cH - 1);
                int sdx = clamp(dx + ox, 0, dW - 1);
                int sdy = clamp(dy + oy, 0, dH - 1);

                float sampleD = clamp(depthTex.read(uint2(sdx, sdy)).r, 0.0f, 1.0f);
                float sampleCoC = signed_coc(sampleD, params.focus, params.focusRange, maxR);
                float absSampleCoC = abs(sampleCoC);

                // Near-field foreground scatter is accumulated in Layer B.
                if (sampleCoC < -0.5f && sampleD + 0.02f < centerD) {
                    continue;
                }

                // Occlusion guard:
                // - Closer sample: suppress sharp foreground bleeding into background blur via edgeProtect.
                // - Farther sample: apply `(1 - edgeProtect)` ONLY when center is foreground/in-focus (`centerCoC <= 0`);
                //   out-of-focus background pixels (`centerCoC > 0`) gather farther background unattenuated by edgeProtect.
                float occlWeight = 1.0f;
                if (sampleD + 0.04f < centerD) {
                    float blurRatio = clamp(absSampleCoC / max(0.5f, absCenterCoC), 0.0f, 1.0f);
                    occlWeight = mix(1.0f, blurRatio, edgeProtect);
                } else if (centerD + 0.04f < sampleD) {
                    float reach = smoothstep(dist - 0.75f, dist + 0.75f, absSampleCoC);
                    occlWeight = (centerCoC <= 0.0f) ? (reach * (1.0f - edgeProtect)) : reach;
                }
                if (occlWeight <= 0.001f) { continue; }

                float3 sRGB = unpremul(colorTex.read(uint2(scx, scy))).rgb;
                if (baseSoftMix > 0.001f) {
                    int ssx = clamp(int(gid.x) + params.softColorOffsetX + ox, 0, params.softColorWidth - 1);
                    int ssy = clamp(int(gid.y) + params.softColorOffsetY + oy, 0, params.softColorHeight - 1);
                    int sdsx = clamp(int(gid.x) + params.softDepthOffsetX + ox, 0, params.softDepthWidth - 1);
                    int sdsy = clamp(int(gid.y) + params.softDepthOffsetY + oy, 0, params.softDepthHeight - 1);
                    float softD = clamp(softDepthTex.read(uint2(sdsx, sdsy)).r, 0.0f, 1.0f);
                    float localSoftMix = baseSoftMix * (1.0f - smoothstep(0.02f, 0.05f, abs(softD - sampleD)));
                    if (localSoftMix > 0.001f) {
                        float3 softRGB = unpremul(softColorTex.read(uint2(ssx, ssy))).rgb;
                        sRGB = mix(sRGB, softRGB, localSoftMix);
                    }
                }
                float sLuma = rec709_luma(max(float3(0.0f), sRGB));
                float spec = specular_weight(sLuma, highlightBoost);
                float w = occlWeight * spec;
                baseSum += sRGB * w;
                baseWeight += w;
            }
        }

        // Layer B: Near-field foreground scatter bounded by tile-dilated max foreground CoC.
        float3 fgSum = float3(0.0f);
        float fgWeight = 0.0f;
        float fgAlphaAcc = 0.0f;
        int tx = clamp(dx / 16, 0, params.tileWidth - 1);
        int ty = clamp(dy / 16, 0, params.tileHeight - 1);
        float tileMaxFgR = tileFgTex.read(uint2(tx, ty)).r;

        if (tileMaxFgR > 0.5f) {
            float fgTapSpacing = tileMaxFgR * invSqrtTaps;
            float fgSoftMix = (params.hasSoftMip != 0) ? smoothstep(1.2f, 3.0f, fgTapSpacing) : 0.0f;

            for (int i = 0; i < taps; ++i) {
                float rNorm = sqrt((float(i) + 0.5f) * invTaps);
                float theta = float(i) * goldenAngle;
                float2 pixOff = aperture_offset(rNorm, theta, params.aperture, params.swapAnamorphic) * tileMaxFgR;
                float dist = length(pixOff);

                int ox = int(round(pixOff.x));
                int oy = int(round(pixOff.y));
                int sdx = clamp(dx + ox, 0, dW - 1);
                int sdy = clamp(dy + oy, 0, dH - 1);

                float sampleD = clamp(depthTex.read(uint2(sdx, sdy)).r, 0.0f, 1.0f);
                float sampleCoC = signed_coc(sampleD, params.focus, params.focusRange, maxR);
                if (sampleCoC < -0.5f && sampleD + 0.02f < centerD) {
                    float absSampleCoC = -sampleCoC;
                    float reach = smoothstep(dist - 0.75f, dist + 0.75f, absSampleCoC);
                    if (reach > 0.001f) {
                        int scx = clamp(cx + ox, 0, cW - 1);
                        int scy = clamp(cy + oy, 0, cH - 1);
                        float3 sRGB = unpremul(colorTex.read(uint2(scx, scy))).rgb;
                        if (fgSoftMix > 0.001f) {
                            int ssx = clamp(int(gid.x) + params.softColorOffsetX + ox, 0, params.softColorWidth - 1);
                            int ssy = clamp(int(gid.y) + params.softColorOffsetY + oy, 0, params.softColorHeight - 1);
                            int sdsx = clamp(int(gid.x) + params.softDepthOffsetX + ox, 0, params.softDepthWidth - 1);
                            int sdsy = clamp(int(gid.y) + params.softDepthOffsetY + oy, 0, params.softDepthHeight - 1);
                            float softD = clamp(softDepthTex.read(uint2(sdsx, sdsy)).r, 0.0f, 1.0f);
                            float localSoftMix = fgSoftMix * (1.0f - smoothstep(0.02f, 0.05f, abs(softD - sampleD)));
                            if (localSoftMix > 0.001f) {
                                float3 softRGB = unpremul(softColorTex.read(uint2(ssx, ssy))).rgb;
                                sRGB = mix(sRGB, softRGB, localSoftMix);
                            }
                        }
                        float sLuma = rec709_luma(max(float3(0.0f), sRGB));
                        float spec = specular_weight(sLuma, highlightBoost);
                        float w = reach * spec;
                        fgSum += sRGB * w;
                        fgWeight += w;
                        fgAlphaAcc += reach;
                    }
                }
            }
        }

        float3 result = baseSum / max(1e-5f, baseWeight);
        if (fgWeight > 1e-5f) {
            float fgBlend = clamp((fgAlphaAcc * invTaps) * 2.0f, 0.0f, 1.0f);
            result = mix(result, fgSum / fgWeight, fgBlend);
        }
        result = max(float3(0.0f), select(result, float3(0.0f), isnan(result) || isinf(result)));
        dst.write(premul(float4(result, centerP.a)), gid);
    }

    kernel void depth_range_mask(
        texture2d<float, access::read> depthTex [[texture(0)]],
        texture2d<float, access::write> dst [[texture(1)]],
        constant RangeMaskParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.outWidth || int(gid.y) >= params.outHeight) { return; }
        int dx = clamp(int(gid.x) + params.depthOffsetX, 0, params.depthWidth - 1);
        int dy = clamp(int(gid.y) + params.depthOffsetY, 0, params.depthHeight - 1);
        float d = clamp(depthTex.read(uint2(dx, dy)).r, 0.0f, 1.0f);
        float halfF = max(0.0f, params.falloff) * 0.5f;
        float nearF;
        if (params.nearBound <= 1e-5f) {
            nearF = 1.0f;
        } else if (halfF <= 1e-5f) {
            nearF = d >= params.nearBound ? 1.0f : 0.0f;
        } else {
            nearF = smoothstep(params.nearBound - halfF, params.nearBound + halfF, d);
        }
        float farF;
        if (params.farBound >= 1.0f - 1e-5f) {
            farF = 1.0f;
        } else if (halfF <= 1e-5f) {
            farF = d <= params.farBound ? 1.0f : 0.0f;
        } else {
            farF = 1.0f - smoothstep(params.farBound - halfF, params.farBound + halfF, d);
        }
        float m = clamp(nearF * farF, 0.0f, 1.0f);
        dst.write(float4(m, m, m, 1.0f), gid);
    }

    kernel void depth_overlay(
        texture2d<float, access::read> colorTex [[texture(0)]],
        texture2d<float, access::read> depthTex [[texture(1)]],
        texture2d<float, access::write> dst [[texture(2)]],
        constant OverlayParams& params [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= params.outWidth || int(gid.y) >= params.outHeight) { return; }
        int cx = clamp(int(gid.x) + params.colorOffsetX, 0, params.colorWidth - 1);
        int cy = clamp(int(gid.y) + params.colorOffsetY, 0, params.colorHeight - 1);
        int dx = clamp(int(gid.x) + params.depthOffsetX, 0, params.depthWidth - 1);
        int dy = clamp(int(gid.y) + params.depthOffsetY, 0, params.depthHeight - 1);

        float4 p = unpremul(colorTex.read(uint2(cx, cy)));
        float d = clamp(depthTex.read(uint2(dx, dy)).r, 0.0f, 1.0f);
        float3 outRGB = p.rgb;
        if (params.mode == 2) {
            // Smooth perceptual Turbo depth map overlay (near = warm/bright, far = deep blue).
            float3 turbo = turbo_colormap(1.0f - d);
            outRGB = mix(p.rgb, turbo, 0.85f);
        } else if (params.mode == 1) {
            // Soft cyan focus-plane contour band.
            float halfBand = max(0.02f, params.focusRange * 0.5f);
            float dist = abs(d - params.focusDepth);
            float inside = 1.0f - smoothstep(halfBand * 0.65f, halfBand * 1.15f, dist);
            outRGB = mix(p.rgb, float3(0.05f, 0.88f, 1.0f), inside * 0.45f);
        }
        dst.write(premul(float4(outRGB, p.a)), gid);
    }
    """
}

// MARK: - Shared Metal Struct Layouts & Dispatch Helper

private struct DepthTransferParams {
    var toLinear: Int32
    var offsetX: Int32
    var offsetY: Int32
    var srcWidth: Int32
    var srcHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
}

private struct DepthScenePrepConfig {
    var rowR: SIMD4<Float>
    var rowG: SIMD4<Float>
    var rowB: SIMD4<Float>
    var autoGains: SIMD4<Float>
    var pictureGains: SIMD4<Float>
    var gamutScale: SIMD4<Float>
}

private struct DepthScenePrepParams {
    var rowR: SIMD4<Float>
    var rowG: SIMD4<Float>
    var rowB: SIMD4<Float>
    var autoGains: SIMD4<Float>
    var pictureGains: SIMD4<Float>
    var gamutScale: SIMD4<Float>
    var offsetX: Int32
    var offsetY: Int32
    var srcWidth: Int32
    var srcHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
}

private struct DepthHazeParams {
    var amount: Float
    var startDistance: Float
    var falloff: Float
    var tint: Float
    var airlightScale: Float
    var colorOffsetX: Int32
    var colorOffsetY: Int32
    var depthOffsetX: Int32
    var depthOffsetY: Int32
    var colorWidth: Int32
    var colorHeight: Int32
    var depthWidth: Int32
    var depthHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
}

private struct DepthFgTileParams {
    var maxRadiusPx: Float
    var focus: Float
    var focusRange: Float
    var depthWidth: Int32
    var depthHeight: Int32
    var tileWidth: Int32
    var tileHeight: Int32
    var dilateTiles: Int32
}

private struct DepthLensBlurParams {
    var maxRadiusPx: Float
    var focus: Float
    var focusRange: Float
    var highlightBoost: Float
    var edgeProtect: Float
    var aperture: Int32
    var tapCount: Int32
    var swapAnamorphic: Int32
    var hasSoftMip: Int32
    var colorOffsetX: Int32
    var colorOffsetY: Int32
    var depthOffsetX: Int32
    var depthOffsetY: Int32
    var softColorOffsetX: Int32
    var softColorOffsetY: Int32
    var softDepthOffsetX: Int32
    var softDepthOffsetY: Int32
    var colorWidth: Int32
    var colorHeight: Int32
    var depthWidth: Int32
    var depthHeight: Int32
    var softColorWidth: Int32
    var softColorHeight: Int32
    var softDepthWidth: Int32
    var softDepthHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
    var tileWidth: Int32
    var tileHeight: Int32
}

private struct DepthRangeMaskParams {
    var nearBound: Float
    var farBound: Float
    var falloff: Float
    var depthOffsetX: Int32
    var depthOffsetY: Int32
    var depthWidth: Int32
    var depthHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
}

private struct DepthOverlayParams {
    var mode: Int32
    var focusDepth: Float
    var focusRange: Float
    var colorOffsetX: Int32
    var colorOffsetY: Int32
    var depthOffsetX: Int32
    var depthOffsetY: Int32
    var colorWidth: Int32
    var colorHeight: Int32
    var depthWidth: Int32
    var depthHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
}

private func dispatchCompute(
    pipeline: MTLComputePipelineState,
    commandBuffer: MTLCommandBuffer,
    textures: [MTLTexture],
    params: UnsafeRawPointer,
    paramsLength: Int,
    width: Int,
    height: Int
) {
    guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
    encoder.setComputePipelineState(pipeline)
    for (idx, tex) in textures.enumerated() {
        encoder.setTexture(tex, index: idx)
    }
    encoder.setBytes(params, length: paramsLength, index: 0)
    let w = max(1, min(pipeline.threadExecutionWidth, width))
    let h = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / w, height))
    encoder.dispatchThreads(
        MTLSize(width: width, height: height, depth: 1),
        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1)
    )
    encoder.endEncoding()
}

/// Texture offset between `output.region` and `input.region` accounting for top-left Metal texture origin vs y-up CI origin.
private func regionOffsets(input: CGRect, output: CGRect) -> (x: Int32, y: Int32) {
    let ox = Int32((output.minX - input.minX).rounded())
    let oy = Int32((input.maxY - output.maxY).rounded())
    return (ox, oy)
}

// MARK: - CPU RGBAh Helpers (Deterministic Fallback)

@inline(__always)
private func readRGBAh(_ base: UnsafeRawPointer, rowBytes: Int, x: Int, y: Int) -> SIMD4<Float> {
    let ptr = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float16.self)
    let off = x * 4
    return SIMD4(Float(ptr[off]), Float(ptr[off + 1]), Float(ptr[off + 2]), Float(ptr[off + 3]))
}

@inline(__always)
private func writeRGBAh(_ base: UnsafeMutableRawPointer, rowBytes: Int, x: Int, y: Int, value: SIMD4<Float>) {
    let ptr = base.advanced(by: y * rowBytes).assumingMemoryBound(to: Float16.self)
    let off = x * 4
    ptr[off] = Float16(value.x)
    ptr[off + 1] = Float16(value.y)
    ptr[off + 2] = Float16(value.z)
    ptr[off + 3] = Float16(value.w)
}

@inline(__always)
private func cpuUnpremul(_ p: SIMD4<Float>) -> SIMD4<Float> {
    guard p.w > 1e-5 else { return .zero }
    return SIMD4(p.x / p.w, p.y / p.w, p.z / p.w, p.w)
}

@inline(__always)
private func cpuPremul(_ p: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(p.x * p.w, p.y * p.w, p.z * p.w, p.w)
}

@inline(__always)
private func cpuFrom709(_ x: Float) -> Float {
    if x < 0 { return x / 4.5 }
    return x < 0.081 ? x / 4.5 : max(0.018, pow((x + 0.099) / 1.099, 1.0 / 0.45))
}

@inline(__always)
private func cpuTo709(_ x: Float) -> Float {
    if x < 0 { return 4.5 * x }
    return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099
}

@inline(__always)
private func cpuSmoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
    let span = edge1 - edge0
    if abs(span) < 1e-6 { return x >= edge1 ? 1.0 : 0.0 }
    let t = min(1.0, max(0.0, (x - edge0) / span))
    return t * t * (3.0 - 2.0 * t)
}

@inline(__always)
private func cpuSignedCoC(d: Float, focus: Float, focusRange: Float, maxRadiusPx: Float) -> Float {
    let halfBand = max(0, focusRange) * 0.5
    let delta = d - focus
    let absDelta = abs(delta)
    if absDelta <= halfBand { return 0 }
    let signVal: Float = delta >= 0 ? 1 : -1
    let denom = max(0.05, 1.0 - focusRange)
    let norm = min(1.0, max(0.0, (absDelta - halfBand) / denom))
    return signVal * norm * maxRadiusPx
}

@inline(__always)
private func cpuSpecularWeight(luma: Float, highlightBoost: Float) -> Float {
    let sdrKnee = cpuSmoothstep(0.65, 1.0, luma) * 0.6
    let hdrExcess = max(0, luma - 1.0) * 1.5
    return 1.0 + highlightBoost * (sdrKnee + hdrExcess)
}

@inline(__always)
private func cpuApertureOffset(r: Float, theta: Float, aperture: Int32, swapAnamorphic: Bool) -> SIMD2<Float> {
    if aperture == 1 || aperture == 2 {
        let sides: Float = (aperture == 1) ? 7.0 : 9.0
        let sector = (2.0 * Float.pi) / sides
        var localAngle = theta.truncatingRemainder(dividingBy: sector)
        if localAngle < 0 { localAngle += sector }
        localAngle -= sector * 0.5
        let polyScale = cos(Float.pi / sides) / max(0.2, cos(localAngle))
        let pr = r * polyScale
        return SIMD2(cos(theta) * pr, sin(theta) * pr)
    }
    if aperture == 3 {
        if swapAnamorphic {
            return SIMD2(cos(theta) * r, sin(theta) * r / 1.6)
        }
        return SIMD2(cos(theta) * r / 1.6, sin(theta) * r)
    }
    return SIMD2(cos(theta) * r, sin(theta) * r)
}

@inline(__always)
private func cpuTurboColormap(_ x: Float) -> SIMD3<Float> {
    let t = min(1.0, max(0.0, x))
    let kRedVec4 = SIMD4<Float>(0.13572138, 4.61539260, -42.66032258, 132.13108234)
    let kGreenVec4 = SIMD4<Float>(0.09140261, 2.19418839, 4.84296658, -14.18503333)
    let kBlueVec4 = SIMD4<Float>(0.10667330, 12.64194608, -60.58204836, 110.36276771)
    let kRedVec2 = SIMD2<Float>(-152.94239396, 59.28637943)
    let kGreenVec2 = SIMD2<Float>(4.27729857, 2.82956604)
    let kBlueVec2 = SIMD2<Float>(-89.90310912, 27.34824973)
    let t2 = t * t
    let v4 = SIMD4<Float>(1.0, t, t2, t2 * t)
    let v2 = SIMD2<Float>(t2 * t2, t2 * t2 * t)
    return simd_clamp(
        SIMD3<Float>(
            dot(v4, kRedVec4) + dot(v2, kRedVec2),
            dot(v4, kGreenVec4) + dot(v2, kGreenVec2),
            dot(v4, kBlueVec4) + dot(v2, kBlueVec2)
        ),
        .zero,
        .one
    )
}

@inline(__always)
private func cpuSanitize(_ v: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(
        v.x.isFinite ? v.x : 0,
        v.y.isFinite ? v.y : 0,
        v.z.isFinite ? v.z : 0
    )
}

// MARK: - CIImageProcessorKernel Subclasses

private final class DepthTransferProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let src = inputs?.first else { return }
        let toLinear: Int32 = ((arguments?["toLinear"] as? Bool) ?? true) ? 1 : 0
        let off = regionOffsets(input: src.region, output: output.region)
        let w = Int(output.region.width)
        let h = Int(output.region.height)
        let inW = Int(src.region.width)
        let inH = Int(src.region.height)
        guard w > 0, h > 0, inW > 0, inH > 0 else { return }

        if let cb = output.metalCommandBuffer,
           let srcTex = src.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = DepthMetalLibrary.shared.pipelines(for: cb.device) {
            var params = DepthTransferParams(
                toLinear: toLinear,
                offsetX: off.x,
                offsetY: off.y,
                srcWidth: Int32(inW),
                srcHeight: Int32(inH),
                outWidth: Int32(w),
                outHeight: Int32(h)
            )
            dispatchCompute(
                pipeline: pipes.transfer, commandBuffer: cb,
                textures: [srcTex, dstTex],
                params: &params, paramsLength: MemoryLayout<DepthTransferParams>.stride,
                width: w, height: h
            )
            return
        }

        for y in 0..<h {
            let sy = max(0, min(inH - 1, y + Int(off.y)))
            for x in 0..<w {
                let sx = max(0, min(inW - 1, x + Int(off.x)))
                let p = cpuUnpremul(readRGBAh(src.baseAddress, rowBytes: src.bytesPerRow, x: sx, y: sy))
                let rgb: SIMD3<Float> = toLinear != 0
                    ? SIMD3(cpuFrom709(p.x), cpuFrom709(p.y), cpuFrom709(p.z))
                    : SIMD3(cpuTo709(p.x), cpuTo709(p.y), cpuTo709(p.z))
                let clean = cpuSanitize(rgb)
                writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y,
                           value: cpuPremul(SIMD4(clean.x, clean.y, clean.z, p.w)))
            }
        }
    }
}

private final class DepthScenePrepProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let src = inputs?.first,
              let configData = arguments?["config"] as? Data,
              configData.count == MemoryLayout<DepthScenePrepConfig>.stride else { return }
        let config = configData.withUnsafeBytes { $0.load(as: DepthScenePrepConfig.self) }
        let off = regionOffsets(input: src.region, output: output.region)
        let w = Int(output.region.width)
        let h = Int(output.region.height)
        let inW = Int(src.region.width)
        let inH = Int(src.region.height)
        guard w > 0, h > 0, inW > 0, inH > 0 else { return }

        var params = DepthScenePrepParams(
            rowR: config.rowR,
            rowG: config.rowG,
            rowB: config.rowB,
            autoGains: config.autoGains,
            pictureGains: config.pictureGains,
            gamutScale: config.gamutScale,
            offsetX: off.x,
            offsetY: off.y,
            srcWidth: Int32(inW),
            srcHeight: Int32(inH),
            outWidth: Int32(w),
            outHeight: Int32(h)
        )

        if let cb = output.metalCommandBuffer,
           let srcTex = src.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = DepthMetalLibrary.shared.pipelines(for: cb.device) {
            dispatchCompute(
                pipeline: pipes.scenePrep, commandBuffer: cb,
                textures: [srcTex, dstTex],
                params: &params, paramsLength: MemoryLayout<DepthScenePrepParams>.stride,
                width: w, height: h
            )
            return
        }

        let rRow = SIMD3(params.rowR.x, params.rowR.y, params.rowR.z)
        let gRow = SIMD3(params.rowG.x, params.rowG.y, params.rowG.z)
        let bRow = SIMD3(params.rowB.x, params.rowB.y, params.rowB.z)
        let autoG = SIMD3(params.autoGains.x, params.autoGains.y, params.autoGains.z)
        let picG = SIMD3(params.pictureGains.x, params.pictureGains.y, params.pictureGains.z)
        let gScale = SIMD3(params.gamutScale.x, params.gamutScale.y, params.gamutScale.z)
        let gStart = params.rowB.w
        let decodesLinear = params.rowR.w > 0.5
        let black = params.rowG.w

        for y in 0..<h {
            let sy = max(0, min(inH - 1, y + Int(off.y)))
            for x in 0..<w {
                let sx = max(0, min(inW - 1, x + Int(off.x)))
                let p = cpuUnpremul(readRGBAh(src.baseAddress, rowBytes: src.bytesPerRow, x: sx, y: sy))
                let code: SIMD3<Float> = decodesLinear
                    ? simd_max(.zero, SIMD3(p.x, p.y, p.z))
                    : SIMD3(SonyColor.decode(p.x), SonyColor.decode(p.y), SonyColor.decode(p.z))
                var rgb = SIMD3(dot(rRow, code), dot(gRow, code), dot(bRow, code)) * autoG
                let peak = rgb.max()
                if peak > 0 {
                    var dist = (SIMD3(repeating: peak) - rgb) / peak
                    for c in 0..<3 where dist[c] > gStart {
                        let over = (dist[c] - gStart) / max(1e-5, gScale[c])
                        dist[c] = gStart + gScale[c] * over / pow(1 + pow(over, 1.2), 1.0 / 1.2)
                    }
                    rgb = simd_max(.zero, SIMD3(repeating: peak) - dist * peak)
                } else {
                    rgb = .zero
                }
                let shadow = simd_max(.zero, SIMD3(repeating: 1) - rgb / 0.18)
                rgb = simd_max(.zero, rgb - black * shadow * shadow)
                rgb = simd_max(.zero, cpuSanitize(rgb * picG))
                writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y,
                           value: cpuPremul(SIMD4(rgb.x, rgb.y, rgb.z, p.w)))
            }
        }
    }
}

private final class DepthHazeProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2 else { return }
        let colorIn = inputs[0]
        let depthIn = inputs[1]
        let amount = Float((arguments?["amount"] as? Double) ?? 0)
        let startDistance = Float((arguments?["startDistance"] as? Double) ?? 0.3)
        let falloff = Float((arguments?["falloff"] as? Double) ?? 0.5)
        let tint = Float((arguments?["tint"] as? Double) ?? 0)
        let airlightScale = Float((arguments?["airlightScale"] as? Double) ?? 1.0)
        let cOff = regionOffsets(input: colorIn.region, output: output.region)
        let dOff = regionOffsets(input: depthIn.region, output: output.region)
        let w = Int(output.region.width)
        let h = Int(output.region.height)
        let cW = Int(colorIn.region.width)
        let cH = Int(colorIn.region.height)
        let dW = Int(depthIn.region.width)
        let dH = Int(depthIn.region.height)
        guard w > 0, h > 0, cW > 0, cH > 0, dW > 0, dH > 0 else { return }

        if let cb = output.metalCommandBuffer,
           let colorTex = colorIn.metalTexture,
           let depthTex = depthIn.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = DepthMetalLibrary.shared.pipelines(for: cb.device) {
            var params = DepthHazeParams(
                amount: amount,
                startDistance: startDistance,
                falloff: falloff,
                tint: tint,
                airlightScale: airlightScale,
                colorOffsetX: cOff.x,
                colorOffsetY: cOff.y,
                depthOffsetX: dOff.x,
                depthOffsetY: dOff.y,
                colorWidth: Int32(cW),
                colorHeight: Int32(cH),
                depthWidth: Int32(dW),
                depthHeight: Int32(dH),
                outWidth: Int32(w),
                outHeight: Int32(h)
            )
            dispatchCompute(
                pipeline: pipes.haze, commandBuffer: cb,
                textures: [colorTex, depthTex, dstTex],
                params: &params, paramsLength: MemoryLayout<DepthHazeParams>.stride,
                width: w, height: h
            )
            return
        }

        let t = min(1, max(-1, tint))
        let tintColor: SIMD3<Float> = t >= 0
            ? SIMD3(1 + 0.30 * t, 1 + 0.05 * t, 1 - 0.35 * t)
            : SIMD3(1 + 0.25 * t, 1 + 0.05 * t, 1 - 0.30 * t)
        let airlight = simd_max(.zero, tintColor) * airlightScale
        let exponent: Float = 0.65 + (2.5 - 0.65) * min(1, max(0, falloff))
        let beta = min(1, max(0, amount)) * 3.2

        for y in 0..<h {
            let cy = max(0, min(cH - 1, y + Int(cOff.y)))
            let dy = max(0, min(dH - 1, y + Int(dOff.y)))
            for x in 0..<w {
                let cx = max(0, min(cW - 1, x + Int(cOff.x)))
                let dx = max(0, min(dW - 1, x + Int(dOff.x)))
                let p = cpuUnpremul(readRGBAh(colorIn.baseAddress, rowBytes: colorIn.bytesPerRow, x: cx, y: cy))
                let d = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: dx, y: dy).x))
                if amount <= 0 || d <= startDistance {
                    writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y, value: cpuPremul(p))
                    continue
                }
                let dEff = min(1, max(0, (d - startDistance) / max(0.05, 1.0 - startDistance)))
                let trans = exp(-beta * pow(dEff, exponent))
                let rgb = simd_max(.zero, cpuSanitize(SIMD3(p.x, p.y, p.z) * trans + airlight * (1 - trans)))
                writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y,
                           value: cpuPremul(SIMD4(rgb.x, rgb.y, rgb.z, p.w)))
            }
        }
    }
}

private final class DepthLensBlurProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let maxR = CGFloat((arguments?["maxRadiusPx"] as? Double) ?? 0)
        let pad = ceil(max(0, maxR)) + 2
        return outputRect.insetBy(dx: -pad, dy: -pad)
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2 else { return }
        let colorIn = inputs[0]
        let depthIn = inputs[1]
        let maxR = Float((arguments?["maxRadiusPx"] as? Double) ?? 0)
        let focus = Float((arguments?["focus"] as? Double) ?? 0.25)
        let focusRange = Float((arguments?["focusRange"] as? Double) ?? 0.15)
        let highlightBoost = Float((arguments?["highlightBoost"] as? Double) ?? 0.25)
        let edgeProtect = Float((arguments?["edgeProtect"] as? Double) ?? 0.80)
        let aperture = Int32((arguments?["aperture"] as? Int) ?? 0)
        let tapCount = Int32((arguments?["tapCount"] as? Int) ?? 48)
        let swapAnamorphic = (arguments?["swapAnamorphic"] as? Bool) ?? false
        let hasSoftMip = ((arguments?["hasSoftMip"] as? Bool) ?? false) && inputs.count >= 4
        let softColorIn = hasSoftMip ? inputs[2] : colorIn
        let softDepthIn = hasSoftMip ? inputs[3] : depthIn
        let cOff = regionOffsets(input: colorIn.region, output: output.region)
        let dOff = regionOffsets(input: depthIn.region, output: output.region)
        let scOff = regionOffsets(input: softColorIn.region, output: output.region)
        let sdOff = regionOffsets(input: softDepthIn.region, output: output.region)
        let w = Int(output.region.width)
        let h = Int(output.region.height)
        let cW = Int(colorIn.region.width)
        let cH = Int(colorIn.region.height)
        let dW = Int(depthIn.region.width)
        let dH = Int(depthIn.region.height)
        let scW = Int(softColorIn.region.width)
        let scH = Int(softColorIn.region.height)
        let sdW = Int(softDepthIn.region.width)
        let sdH = Int(softDepthIn.region.height)
        guard w > 0, h > 0, cW > 0, cH > 0, dW > 0, dH > 0, scW > 0, scH > 0, sdW > 0, sdH > 0 else { return }

        let tileW = max(1, (dW + 15) / 16)
        let tileH = max(1, (dH + 15) / 16)
        let dilateTiles = max(1, min(16, Int(ceil(max(0, maxR) / 16.0))))

        if let cb = output.metalCommandBuffer,
           let colorTex = colorIn.metalTexture,
           let depthTex = depthIn.metalTexture,
           let softColorTex = softColorIn.metalTexture,
           let softDepthTex = softDepthIn.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = DepthMetalLibrary.shared.pipelines(for: cb.device) {
            let tileDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float,
                width: tileW,
                height: tileH,
                mipmapped: false
            )
            tileDesc.usage = [.shaderRead, .shaderWrite]
            tileDesc.storageMode = .private
            if let tileRawTex = cb.device.makeTexture(descriptor: tileDesc),
               let tileDilatedTex = cb.device.makeTexture(descriptor: tileDesc) {
                var tileParams = DepthFgTileParams(
                    maxRadiusPx: maxR,
                    focus: focus,
                    focusRange: focusRange,
                    depthWidth: Int32(dW),
                    depthHeight: Int32(dH),
                    tileWidth: Int32(tileW),
                    tileHeight: Int32(tileH),
                    dilateTiles: Int32(dilateTiles)
                )
                dispatchCompute(
                    pipeline: pipes.fgTileMax, commandBuffer: cb,
                    textures: [depthTex, tileRawTex],
                    params: &tileParams, paramsLength: MemoryLayout<DepthFgTileParams>.stride,
                    width: tileW, height: tileH
                )
                dispatchCompute(
                    pipeline: pipes.fgTileDilate, commandBuffer: cb,
                    textures: [tileRawTex, tileDilatedTex],
                    params: &tileParams, paramsLength: MemoryLayout<DepthFgTileParams>.stride,
                    width: tileW, height: tileH
                )
                var params = DepthLensBlurParams(
                    maxRadiusPx: maxR,
                    focus: focus,
                    focusRange: focusRange,
                    highlightBoost: highlightBoost,
                    edgeProtect: edgeProtect,
                    aperture: aperture,
                    tapCount: tapCount,
                    swapAnamorphic: swapAnamorphic ? 1 : 0,
                    hasSoftMip: hasSoftMip ? 1 : 0,
                    colorOffsetX: cOff.x,
                    colorOffsetY: cOff.y,
                    depthOffsetX: dOff.x,
                    depthOffsetY: dOff.y,
                    softColorOffsetX: scOff.x,
                    softColorOffsetY: scOff.y,
                    softDepthOffsetX: sdOff.x,
                    softDepthOffsetY: sdOff.y,
                    colorWidth: Int32(cW),
                    colorHeight: Int32(cH),
                    depthWidth: Int32(dW),
                    depthHeight: Int32(dH),
                    softColorWidth: Int32(scW),
                    softColorHeight: Int32(scH),
                    softDepthWidth: Int32(sdW),
                    softDepthHeight: Int32(sdH),
                    outWidth: Int32(w),
                    outHeight: Int32(h),
                    tileWidth: Int32(tileW),
                    tileHeight: Int32(tileH)
                )
                dispatchCompute(
                    pipeline: pipes.lensBlur, commandBuffer: cb,
                    textures: [colorTex, depthTex, tileDilatedTex, softColorTex, softDepthTex, dstTex],
                    params: &params, paramsLength: MemoryLayout<DepthLensBlurParams>.stride,
                    width: w, height: h
                )
                return
            }
        }

        // Deterministic CPU fallback matching the Metal compute shader (two-layer gather + dilated FG tiles + soft mip).
        let taps = max(8, Int(tapCount))
        let invTaps = Float(1.0) / Float(taps)
        let invSqrtTaps = Float(1.0) / sqrt(Float(taps))
        let goldenAngle: Float = 2.39996323
        let clampedEP = min(1, max(0, edgeProtect))
        let clampedHB = min(1, max(0, highlightBoost))
        let lumaWeights = SIMD3<Float>(0.2126, 0.7152, 0.0722)

        // Pass 1 & 2: Compute 16x16 tile-dilated max foreground CoC across depthIn.
        var tileRaw = [Float](repeating: 0, count: tileW * tileH)
        if maxR >= 0.35 {
            for ty in 0..<tileH {
                let y0 = ty * 16
                let y1 = min(dH, y0 + 16)
                for tx in 0..<tileW {
                    let x0 = tx * 16
                    let x1 = min(dW, x0 + 16)
                    var maxFg: Float = 0
                    for py in y0..<y1 {
                        for px in x0..<x1 {
                            let d = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: px, y: py).x))
                            let coc = cpuSignedCoC(d: d, focus: focus, focusRange: focusRange, maxRadiusPx: maxR)
                            if coc < -0.5 {
                                maxFg = max(maxFg, -coc)
                            }
                        }
                    }
                    tileRaw[ty * tileW + tx] = maxFg
                }
            }
        }
        var tileDilated = [Float](repeating: 0, count: tileW * tileH)
        for ty in 0..<tileH {
            let minY = max(0, ty - dilateTiles)
            let maxY = min(tileH - 1, ty + dilateTiles)
            for tx in 0..<tileW {
                let minX = max(0, tx - dilateTiles)
                let maxX = min(tileW - 1, tx + dilateTiles)
                var best: Float = 0
                for ny in minY...maxY {
                    let row = ny * tileW
                    for nx in minX...maxX {
                        best = max(best, tileRaw[row + nx])
                    }
                }
                tileDilated[ty * tileW + tx] = best
            }
        }

        for y in 0..<h {
            let cy = max(0, min(cH - 1, y + Int(cOff.y)))
            let dy = max(0, min(dH - 1, y + Int(dOff.y)))
            for x in 0..<w {
                let cx = max(0, min(cW - 1, x + Int(cOff.x)))
                let dx = max(0, min(dW - 1, x + Int(dOff.x)))
                let centerP = cpuUnpremul(readRGBAh(colorIn.baseAddress, rowBytes: colorIn.bytesPerRow, x: cx, y: cy))
                let centerD = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: dx, y: dy).x))
                if maxR < 0.35 {
                    writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y, value: cpuPremul(centerP))
                    continue
                }
                let centerCoC = cpuSignedCoC(d: centerD, focus: focus, focusRange: focusRange, maxRadiusPx: maxR)
                let absCenterCoC = abs(centerCoC)
                let centerRGB = SIMD3(centerP.x, centerP.y, centerP.z)
                let centerLuma = dot(simd_max(.zero, centerRGB), lumaWeights)
                let centerSpec = cpuSpecularWeight(luma: centerLuma, highlightBoost: clampedHB)
                var baseSum = centerRGB * centerSpec
                var baseWeight = centerSpec

                // Layer A: Same-plane / background gather at exact `absCenterCoC`.
                if absCenterCoC >= 0.35 {
                    let gatherR = absCenterCoC
                    let tapSpacing = gatherR * invSqrtTaps
                    let baseSoftMix: Float = hasSoftMip ? cpuSmoothstep(1.2, 3.0, tapSpacing) : 0

                    for i in 0..<taps {
                        let rNorm = sqrt((Float(i) + 0.5) * invTaps)
                        let theta = Float(i) * goldenAngle
                        let pixOff = cpuApertureOffset(r: rNorm, theta: theta, aperture: aperture, swapAnamorphic: swapAnamorphic) * gatherR
                        let dist = hypot(pixOff.x, pixOff.y)
                        let ox = Int(pixOff.x.rounded())
                        let oy = Int(pixOff.y.rounded())
                        let scx = max(0, min(cW - 1, cx + ox))
                        let scy = max(0, min(cH - 1, cy + oy))
                        let sdx = max(0, min(dW - 1, dx + ox))
                        let sdy = max(0, min(dH - 1, dy + oy))
                        let sampleD = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: sdx, y: sdy).x))
                        let sampleCoC = cpuSignedCoC(d: sampleD, focus: focus, focusRange: focusRange, maxRadiusPx: maxR)
                        let absSampleCoC = abs(sampleCoC)

                        if sampleCoC < -0.5 && sampleD + 0.02 < centerD {
                            continue
                        }

                        var occlWeight: Float = 1.0
                        if sampleD + 0.04 < centerD {
                            let blurRatio = min(1, max(0, absSampleCoC / max(0.5, absCenterCoC)))
                            occlWeight = 1.0 + (blurRatio - 1.0) * clampedEP
                        } else if centerD + 0.04 < sampleD {
                            let reach = cpuSmoothstep(dist - 0.75, dist + 0.75, absSampleCoC)
                            occlWeight = centerCoC <= 0 ? (reach * (1.0 - clampedEP)) : reach
                        }
                        if occlWeight <= 0.001 { continue }

                        let sp = cpuUnpremul(readRGBAh(colorIn.baseAddress, rowBytes: colorIn.bytesPerRow, x: scx, y: scy))
                        var sRGB = SIMD3(sp.x, sp.y, sp.z)
                        if baseSoftMix > 0.001 {
                            let ssx = max(0, min(scW - 1, x + Int(scOff.x) + ox))
                            let ssy = max(0, min(scH - 1, y + Int(scOff.y) + oy))
                            let sdsx = max(0, min(sdW - 1, x + Int(sdOff.x) + ox))
                            let sdsy = max(0, min(sdH - 1, y + Int(sdOff.y) + oy))
                            let softD = min(1, max(0, readRGBAh(softDepthIn.baseAddress, rowBytes: softDepthIn.bytesPerRow, x: sdsx, y: sdsy).x))
                            let localSoftMix = baseSoftMix * (1.0 - cpuSmoothstep(0.02, 0.05, abs(softD - sampleD)))
                            if localSoftMix > 0.001 {
                                let softP = cpuUnpremul(readRGBAh(softColorIn.baseAddress, rowBytes: softColorIn.bytesPerRow, x: ssx, y: ssy))
                                let softRGB = SIMD3(softP.x, softP.y, softP.z)
                                sRGB = sRGB + (softRGB - sRGB) * localSoftMix
                            }
                        }
                        let sLuma = dot(simd_max(.zero, sRGB), lumaWeights)
                        let spec = cpuSpecularWeight(luma: sLuma, highlightBoost: clampedHB)
                        let wVal = occlWeight * spec
                        baseSum += sRGB * wVal
                        baseWeight += wVal
                    }
                }

                // Layer B: Near-field foreground scatter bounded by tile-dilated max foreground CoC.
                var fgSum = SIMD3<Float>.zero
                var fgWeight: Float = 0
                var fgAlphaAcc: Float = 0
                let tx = max(0, min(tileW - 1, dx / 16))
                let ty = max(0, min(tileH - 1, dy / 16))
                let tileMaxFgR = tileDilated[ty * tileW + tx]

                if tileMaxFgR > 0.5 {
                    let fgTapSpacing = tileMaxFgR * invSqrtTaps
                    let fgSoftMix: Float = hasSoftMip ? cpuSmoothstep(1.2, 3.0, fgTapSpacing) : 0

                    for i in 0..<taps {
                        let rNorm = sqrt((Float(i) + 0.5) * invTaps)
                        let theta = Float(i) * goldenAngle
                        let pixOff = cpuApertureOffset(r: rNorm, theta: theta, aperture: aperture, swapAnamorphic: swapAnamorphic) * tileMaxFgR
                        let dist = hypot(pixOff.x, pixOff.y)
                        let ox = Int(pixOff.x.rounded())
                        let oy = Int(pixOff.y.rounded())
                        let sdx = max(0, min(dW - 1, dx + ox))
                        let sdy = max(0, min(dH - 1, dy + oy))
                        let sampleD = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: sdx, y: sdy).x))
                        let sampleCoC = cpuSignedCoC(d: sampleD, focus: focus, focusRange: focusRange, maxRadiusPx: maxR)
                        if sampleCoC < -0.5 && sampleD + 0.02 < centerD {
                            let absSampleCoC = -sampleCoC
                            let reach = cpuSmoothstep(dist - 0.75, dist + 0.75, absSampleCoC)
                            if reach > 0.001 {
                                let scx = max(0, min(cW - 1, cx + ox))
                                let scy = max(0, min(cH - 1, cy + oy))
                                let sp = cpuUnpremul(readRGBAh(colorIn.baseAddress, rowBytes: colorIn.bytesPerRow, x: scx, y: scy))
                                var sRGB = SIMD3(sp.x, sp.y, sp.z)
                                if fgSoftMix > 0.001 {
                                    let ssx = max(0, min(scW - 1, x + Int(scOff.x) + ox))
                                    let ssy = max(0, min(scH - 1, y + Int(scOff.y) + oy))
                                    let sdsx = max(0, min(sdW - 1, x + Int(sdOff.x) + ox))
                                    let sdsy = max(0, min(sdH - 1, y + Int(sdOff.y) + oy))
                                    let softD = min(1, max(0, readRGBAh(softDepthIn.baseAddress, rowBytes: softDepthIn.bytesPerRow, x: sdsx, y: sdsy).x))
                                    let localSoftMix = fgSoftMix * (1.0 - cpuSmoothstep(0.02, 0.05, abs(softD - sampleD)))
                                    if localSoftMix > 0.001 {
                                        let softP = cpuUnpremul(readRGBAh(softColorIn.baseAddress, rowBytes: softColorIn.bytesPerRow, x: ssx, y: ssy))
                                        let softRGB = SIMD3(softP.x, softP.y, softP.z)
                                        sRGB = sRGB + (softRGB - sRGB) * localSoftMix
                                    }
                                }
                                let sLuma = dot(simd_max(.zero, sRGB), lumaWeights)
                                let spec = cpuSpecularWeight(luma: sLuma, highlightBoost: clampedHB)
                                let wVal = reach * spec
                                fgSum += sRGB * wVal
                                fgWeight += wVal
                                fgAlphaAcc += reach
                            }
                        }
                    }
                }

                var result = baseSum / max(1e-5, baseWeight)
                if fgWeight > 1e-5 {
                    let fgBlend = min(1, max(0, (fgAlphaAcc * invTaps) * 2.0))
                    let fgColor = fgSum / fgWeight
                    result = result + (fgColor - result) * fgBlend
                }
                result = simd_max(.zero, cpuSanitize(result))
                writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y,
                           value: cpuPremul(SIMD4(result.x, result.y, result.z, centerP.w)))
            }
        }
    }
}

private final class DepthRangeMaskProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let depthIn = inputs?.first else { return }
        let nearBound = Float((arguments?["near"] as? Double) ?? 0.0)
        let farBound = Float((arguments?["far"] as? Double) ?? 0.45)
        let falloff = Float((arguments?["falloff"] as? Double) ?? 0.18)
        let dOff = regionOffsets(input: depthIn.region, output: output.region)
        let w = Int(output.region.width)
        let h = Int(output.region.height)
        let dW = Int(depthIn.region.width)
        let dH = Int(depthIn.region.height)
        guard w > 0, h > 0, dW > 0, dH > 0 else { return }

        if let cb = output.metalCommandBuffer,
           let depthTex = depthIn.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = DepthMetalLibrary.shared.pipelines(for: cb.device) {
            var params = DepthRangeMaskParams(
                nearBound: nearBound,
                farBound: farBound,
                falloff: falloff,
                depthOffsetX: dOff.x,
                depthOffsetY: dOff.y,
                depthWidth: Int32(dW),
                depthHeight: Int32(dH),
                outWidth: Int32(w),
                outHeight: Int32(h)
            )
            dispatchCompute(
                pipeline: pipes.rangeMask, commandBuffer: cb,
                textures: [depthTex, dstTex],
                params: &params, paramsLength: MemoryLayout<DepthRangeMaskParams>.stride,
                width: w, height: h
            )
            return
        }

        let halfF = max(0, falloff) * 0.5
        for y in 0..<h {
            let dy = max(0, min(dH - 1, y + Int(dOff.y)))
            for x in 0..<w {
                let dx = max(0, min(dW - 1, x + Int(dOff.x)))
                let d = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: dx, y: dy).x))
                let m = DepthKernels.evaluateRangeMaskScalar(d: d, near: nearBound, far: farBound, halfFalloff: halfF)
                writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y, value: SIMD4(m, m, m, 1))
            }
        }
    }
}

private final class DepthOverlayProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }
    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        outputRect
    }

    override class func process(with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput) throws {
        guard let inputs, inputs.count >= 2 else { return }
        let colorIn = inputs[0]
        let depthIn = inputs[1]
        let mode = Int32((arguments?["mode"] as? Int) ?? 0)
        let focusDepth = Float((arguments?["focusDepth"] as? Double) ?? 0.25)
        let focusRange = Float((arguments?["focusRange"] as? Double) ?? 0.15)
        let cOff = regionOffsets(input: colorIn.region, output: output.region)
        let dOff = regionOffsets(input: depthIn.region, output: output.region)
        let w = Int(output.region.width)
        let h = Int(output.region.height)
        let cW = Int(colorIn.region.width)
        let cH = Int(colorIn.region.height)
        let dW = Int(depthIn.region.width)
        let dH = Int(depthIn.region.height)
        guard w > 0, h > 0, cW > 0, cH > 0, dW > 0, dH > 0 else { return }

        if let cb = output.metalCommandBuffer,
           let colorTex = colorIn.metalTexture,
           let depthTex = depthIn.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = DepthMetalLibrary.shared.pipelines(for: cb.device) {
            var params = DepthOverlayParams(
                mode: mode,
                focusDepth: focusDepth,
                focusRange: focusRange,
                colorOffsetX: cOff.x,
                colorOffsetY: cOff.y,
                depthOffsetX: dOff.x,
                depthOffsetY: dOff.y,
                colorWidth: Int32(cW),
                colorHeight: Int32(cH),
                depthWidth: Int32(dW),
                depthHeight: Int32(dH),
                outWidth: Int32(w),
                outHeight: Int32(h)
            )
            dispatchCompute(
                pipeline: pipes.overlay, commandBuffer: cb,
                textures: [colorTex, depthTex, dstTex],
                params: &params, paramsLength: MemoryLayout<DepthOverlayParams>.stride,
                width: w, height: h
            )
            return
        }

        for y in 0..<h {
            let cy = max(0, min(cH - 1, y + Int(cOff.y)))
            let dy = max(0, min(dH - 1, y + Int(dOff.y)))
            for x in 0..<w {
                let cx = max(0, min(cW - 1, x + Int(cOff.x)))
                let dx = max(0, min(dW - 1, x + Int(dOff.x)))
                let p = cpuUnpremul(readRGBAh(colorIn.baseAddress, rowBytes: colorIn.bytesPerRow, x: cx, y: cy))
                let d = min(1, max(0, readRGBAh(depthIn.baseAddress, rowBytes: depthIn.bytesPerRow, x: dx, y: dy).x))
                var rgb = SIMD3(p.x, p.y, p.z)
                if mode == 2 {
                    let turbo = cpuTurboColormap(1.0 - d)
                    rgb = rgb + (turbo - rgb) * 0.85
                } else if mode == 1 {
                    let halfBand = max(0.02, focusRange * 0.5)
                    let inside = 1.0 - cpuSmoothstep(halfBand * 0.65, halfBand * 1.15, abs(d - focusDepth))
                    let cyan = SIMD3<Float>(0.05, 0.88, 1.0)
                    rgb = rgb + (cyan - rgb) * (inside * 0.45)
                }
                writeRGBAh(output.baseAddress, rowBytes: output.bytesPerRow, x: x, y: y,
                           value: cpuPremul(SIMD4(rgb.x, rgb.y, rgb.z, p.w)))
            }
        }
    }
}

// MARK: - Public Depth Kernels API

/// Scene-linear optical depth effects, depth-range mask evaluation, and preview overlays.
public enum DepthKernels {
    /// Plan 11 resolution-invariant maximum blur radius fraction (`0.045 * min(width, height)`).
    public static let maxBlurRadiusFraction: Double = 0.045

    private final class RangeMaskCacheStorage: @unchecked Sendable {
        let cache = NSCache<NSString, CGImage>()
        init() {
            cache.totalCostLimit = 16 * 1024 * 1024
            cache.countLimit = 32
        }
    }

    private static let rangeMaskCache = RangeMaskCacheStorage()

    /// Places a 16-bit depth `CGImage` into `extent` (exact source-coordinate alignment, zero color management).
    public static func placeDepthImage(_ bitmap: CGImage, in extent: CGRect) -> CIImage? {
        guard !extent.isInfinite, !extent.isEmpty,
              extent.width.isFinite, extent.height.isFinite,
              bitmap.width > 0, bitmap.height > 0 else { return nil }
        return CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            .clampedToExtent()
            .transformed(by: CGAffineTransform(
                a: extent.width / CGFloat(bitmap.width), b: 0,
                c: 0, d: extent.height / CGFloat(bitmap.height),
                tx: extent.minX, ty: extent.minY
            ))
            .cropped(to: extent)
    }

    /// Converts Display Rec.709 working image into linear `RGBAh` light (or back via `toLinear: false`).
    public static func convertRec709(_ image: CIImage, toLinear: Bool) -> CIImage {
        let extent = image.extent
        guard !extent.isInfinite, !extent.isEmpty else { return image }
        return (try? DepthTransferProcessorKernel.apply(
            withExtent: extent,
            inputs: [image.clampedToExtent()],
            arguments: ["toLinear": toLinear]
        )) ?? image
    }

    /// Evaluates pre-curve scene-linear light (S-Log3/RAW decode + gamut compression + Auto/Picture/Match gains),
    /// matching `SceneDevelopment` pixel-for-pixel before Atmospheric Haze and Lens Blur run.
    static func prepareSceneLinear(_ sceneInput: CIImage, development: SceneDevelopment) -> CIImage {
        let extent = sceneInput.extent
        guard !extent.isInfinite, !extent.isEmpty else { return sceneInput }
        let (r, g, b) = development.rows
        var config = DepthScenePrepConfig(
            rowR: SIMD4(r.x, r.y, r.z, development.decodesLinearLight ? 1.0 : 0.0),
            rowG: SIMD4(g.x, g.y, g.z, development.black),
            rowB: SIMD4(b.x, b.y, b.z, development.gamut.start),
            autoGains: SIMD4(development.autoGains.x, development.autoGains.y, development.autoGains.z, 0),
            pictureGains: SIMD4(development.pictureGains.x, development.pictureGains.y, development.pictureGains.z, 0),
            gamutScale: SIMD4(development.gamut.scale.x, development.gamut.scale.y, development.gamut.scale.z, 0)
        )
        let configData = withUnsafeBytes(of: &config) { Data($0) }
        return (try? DepthScenePrepProcessorKernel.apply(
            withExtent: extent,
            inputs: [sceneInput.clampedToExtent()],
            arguments: ["config": configData]
        )) ?? sceneInput
    }

    /// Applies Beer-Lambert Atmospheric Haze in scene-linear `RGBAh` light.
    public static func applyAtmosphericHaze(
        to linearImage: CIImage,
        depthImage: CIImage,
        settings: AtmosphericHazeSettings,
        airlightScale: Double = 1.0
    ) -> CIImage {
        let amount = PictureAdjustments.clamp(settings.amount, to: 0...1)
        let extent = linearImage.extent
        guard amount > 0, !extent.isInfinite, !extent.isEmpty else { return linearImage }
        return (try? DepthHazeProcessorKernel.apply(
            withExtent: extent,
            inputs: [linearImage.clampedToExtent(), depthImage.clampedToExtent()],
            arguments: [
                "amount": amount,
                "startDistance": PictureAdjustments.clamp(settings.startDistance, to: 0...1),
                "falloff": PictureAdjustments.clamp(settings.falloff, to: 0...1),
                "tint": PictureAdjustments.clamp(settings.tint, to: -1...1),
                "airlightScale": max(0.05, airlightScale),
            ]
        )) ?? linearImage
    }

    /// Applies optical Lens Blur / Bokeh in scene-linear `RGBAh` light with resolution-invariant radius scaling.
    public static func applyLensBlur(
        to linearImage: CIImage,
        depthImage: CIImage,
        settings: LensBlurSettings,
        focusDepth: Double,
        referenceBounds: CGRect? = nil,
        interactive: Bool = false,
        swapAnamorphicAxis: Bool = false
    ) -> CIImage {
        let amount = PictureAdjustments.clamp(settings.amount, to: 0...1)
        let extent = linearImage.extent
        guard amount > 0, !extent.isInfinite, !extent.isEmpty else { return linearImage }
        let ref = (referenceBounds.flatMap { !$0.isEmpty && !$0.isInfinite ? $0 : nil }) ?? extent
        let shortEdge = max(1.0, Double(min(ref.width, ref.height)))
        let maxRadiusPx = amount * maxBlurRadiusFraction * shortEdge
        guard maxRadiusPx >= 0.35 else { return linearImage }
        let apertureCode: Int = switch settings.aperture {
        case .circular: 0
        case .sevenBlade: 1
        case .nineBlade: 2
        case .oval: 3
        }
        let tapCount = interactive ? 16 : (maxRadiusPx > 24.0 ? 64 : 48)
        let prefilterSigma = min(8.0, (maxRadiusPx / sqrt(Double(tapCount))) * 0.55)
        let useSoftMip = maxRadiusPx > 7.0 && prefilterSigma >= 0.6
        var inputs: [CIImage] = [linearImage.clampedToExtent(), depthImage.clampedToExtent()]
        if useSoftMip {
            let softColor = linearImage.clampedToExtent()
                .applyingGaussianBlur(sigma: prefilterSigma)
                .cropped(to: extent)
                .clampedToExtent()
            let softDepth = depthImage.clampedToExtent()
                .applyingGaussianBlur(sigma: prefilterSigma)
                .cropped(to: extent)
                .clampedToExtent()
            inputs.append(softColor)
            inputs.append(softDepth)
        }
        return (try? DepthLensBlurProcessorKernel.apply(
            withExtent: extent,
            inputs: inputs,
            arguments: [
                "maxRadiusPx": maxRadiusPx,
                "focus": PictureAdjustments.clamp(focusDepth, to: 0...1),
                "focusRange": PictureAdjustments.clamp(settings.focusRange, to: 0...1),
                "highlightBoost": PictureAdjustments.clamp(settings.highlightBoost, to: 0...1),
                "edgeProtect": PictureAdjustments.clamp(settings.edgeProtect, to: 0...1),
                "aperture": apertureCode,
                "tapCount": tapCount,
                "swapAnamorphic": swapAnamorphicAxis,
                "hasSoftMip": useSoftMip,
            ]
        )) ?? linearImage
    }

    /// Applies Atmospheric Haze then Lens Blur in linear `RGBAh` light.
    public static func applyOpticalDepthEffects(
        to linearImage: CIImage,
        depthImage: CIImage,
        settings: DepthAdjustments,
        focusDepth: Double,
        referenceBounds: CGRect? = nil,
        airlightScale: Double = 1.0,
        interactive: Bool = false,
        swapAnamorphicAxis: Bool = false
    ) -> CIImage {
        var result = linearImage
        if !settings.haze.isIdentity {
            result = applyAtmosphericHaze(to: result, depthImage: depthImage, settings: settings.haze, airlightScale: airlightScale)
        }
        if !settings.blur.isIdentity {
            result = applyLensBlur(
                to: result,
                depthImage: depthImage,
                settings: settings.blur,
                focusDepth: focusDepth,
                referenceBounds: referenceBounds,
                interactive: interactive,
                swapAnamorphicAxis: swapAnamorphicAxis
            )
        }
        return result
    }

    /// GPU-accelerated depth range mask (`CIImage` in `[0, 1]`).
    public static func applyDepthRangeMask(to depthImage: CIImage, range: DepthMaskRange) -> CIImage {
        let extent = depthImage.extent
        guard !extent.isInfinite, !extent.isEmpty else { return depthImage }
        return (try? DepthRangeMaskProcessorKernel.apply(
            withExtent: extent,
            inputs: [depthImage.clampedToExtent()],
            arguments: [
                "near": PictureAdjustments.clamp(range.near, to: 0...1),
                "far": PictureAdjustments.clamp(range.far, to: 0...1),
                "falloff": PictureAdjustments.clamp(range.falloff, to: 0...1),
            ]
        )) ?? depthImage
    }

    /// Evaluates `DepthMaskRange` on a 16-bit depth `CGImage`, producing a cached 8-bit grayscale matte `CGImage`
    /// that feeds straight into `MaskEdgeRefinement` (Guided Filter, Expand, Feather, Invert, Brush).
    public static func evaluateDepthRangeMask(
        depthImage: CGImage,
        cacheTag: String,
        range: DepthMaskRange
    ) -> (image: CGImage, cacheTag: String)? {
        let fullTag = "\(cacheTag)|dr:\(range.cacheFragment)"
        let key = fullTag as NSString
        if let cached = rangeMaskCache.cache.object(forKey: key) {
            return (cached, fullTag)
        }
        guard let pixels = DepthMap.extractGray16(from: depthImage) else { return nil }
        let near = Float(PictureAdjustments.clamp(range.near, to: 0...1))
        let far = Float(PictureAdjustments.clamp(range.far, to: 0...1))
        let halfFalloff = Float(PictureAdjustments.clamp(range.falloff, to: 0...1)) * 0.5
        let inv65535: Float = 1.0 / 65535.0

        var gray8 = [UInt8](repeating: 0, count: pixels.count)
        for i in 0..<pixels.count {
            let d = Float(pixels[i]) * inv65535
            let m = evaluateRangeMaskScalar(d: d, near: near, far: far, halfFalloff: halfFalloff)
            gray8[i] = UInt8((m * 255.0).rounded())
        }
        guard let cg = SmartMatteResult.makeGray8Image(pixels: gray8, width: depthImage.width, height: depthImage.height) else {
            return nil
        }
        rangeMaskCache.cache.setObject(cg, forKey: key, cost: gray8.count)
        return (cg, fullTag)
    }

    @inline(__always)
    static func evaluateRangeMaskScalar(d: Float, near: Float, far: Float, halfFalloff: Float) -> Float {
        let nearF: Float
        if near <= 1e-5 {
            nearF = 1.0
        } else if halfFalloff <= 1e-5 {
            nearF = d >= near ? 1.0 : 0.0
        } else {
            nearF = cpuSmoothstep(near - halfFalloff, near + halfFalloff, d)
        }
        let farF: Float
        if far >= 1.0 - 1e-5 {
            farF = 1.0
        } else if halfFalloff <= 1e-5 {
            farF = d <= far ? 1.0 : 0.0
        } else {
            farF = 1.0 - cpuSmoothstep(far - halfFalloff, far + halfFalloff, d)
        }
        return min(1.0, max(0.0, nearF * farF))
    }

    /// Applies the preview-only Depth Overlay (`Depth Map` Turbo colormap or `Focus Band` cyan contour).
    public static func applyDepthOverlay(
        _ overlay: DepthOverlay,
        depthImage: CIImage,
        to image: CIImage
    ) -> CIImage {
        let extent = image.extent
        guard overlay.mode != .off, !extent.isInfinite, !extent.isEmpty else { return image }
        let modeInt: Int = switch overlay.mode {
        case .off: 0
        case .focusBand: 1
        case .depthMap: 2
        }
        return (try? DepthOverlayProcessorKernel.apply(
            withExtent: extent,
            inputs: [image.clampedToExtent(), depthImage.clampedToExtent()],
            arguments: [
                "mode": modeInt,
                "focusDepth": PictureAdjustments.clamp(overlay.focusDepth, to: 0...1),
                "focusRange": PictureAdjustments.clamp(overlay.focusRange, to: 0...1),
            ]
        )) ?? image
    }
}
