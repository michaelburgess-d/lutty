import Accelerate
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Metal
import MetalPerformanceShaders
import os
import simd

// MARK: - Runtime-Compiled Metal Prep/Finish Library for GPU Guided Filter

private final class GuidedFilterMetalLibrary: @unchecked Sendable {
    static let shared = GuidedFilterMetalLibrary()

    struct Pipelines {
        let prep: MTLComputePipelineState
        let finish: MTLComputePipelineState
    }

    private let lock = OSAllocatedUnfairLock(initialState: [ObjectIdentifier: Pipelines]())

    func pipelines(for device: MTLDevice) -> Pipelines? {
        let id = ObjectIdentifier(device)
        if let cached = lock.withLock({ $0[id] }) {
            return cached
        }
        guard let library = try? device.makeLibrary(source: Self.metalSource, options: nil),
              let fPrep = library.makeFunction(name: "mask_guided_prep"),
              let fFinish = library.makeFunction(name: "mask_guided_finish"),
              let pPrep = try? device.makeComputePipelineState(function: fPrep),
              let pFinish = try? device.makeComputePipelineState(function: fFinish) else {
            return nil
        }
        let built = Pipelines(prep: pPrep, finish: pFinish)
        lock.withLock { $0[id] = built }
        return built
    }

    private static let metalSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct GuidedPrepParams {
        int matteOffsetX;
        int matteOffsetY;
        int guideOffsetX;
        int guideOffsetY;
        int matteWidth;
        int matteHeight;
        int guideWidth;
        int guideHeight;
        int workWidth;
        int workHeight;
    };

    struct GuidedFinishParams {
        int offsetX;
        int offsetY;
        int workWidth;
        int workHeight;
        int outWidth;
        int outHeight;
    };

    kernel void mask_guided_prep(
        texture2d<half, access::read> matteTex [[texture(0)]],
        texture2d<half, access::read> guideTex [[texture(1)]],
        texture2d<half, access::write> outSrc [[texture(2)]],
        texture2d<half, access::write> outGuide [[texture(3)]],
        constant GuidedPrepParams &p [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= p.workWidth || int(gid.y) >= p.workHeight) { return; }
        int mx = clamp(int(gid.x) + p.matteOffsetX, 0, p.matteWidth - 1);
        int my = clamp(int(gid.y) + p.matteOffsetY, 0, p.matteHeight - 1);
        int gx = clamp(int(gid.x) + p.guideOffsetX, 0, p.guideWidth - 1);
        int gy = clamp(int(gid.y) + p.guideOffsetY, 0, p.guideHeight - 1);

        float m = float(matteTex.read(uint2(mx, my)).r);
        if (!isfinite(m)) { m = 0.0f; }
        m = clamp(m, 0.0f, 1.0f);

        float4 g = float4(guideTex.read(uint2(gx, gy)));
        float3 rgb = (g.a > 1e-5f) ? (g.rgb / g.a) : g.rgb;
        rgb = select(float3(0.0f), rgb, isfinite(rgb));
        rgb = clamp(rgb, 0.0f, 1.0f);

        outSrc.write(half4(half(m), 0.0h, 0.0h, 1.0h), gid);
        outGuide.write(half4(half3(rgb), 1.0h), gid);
    }

    kernel void mask_guided_finish(
        texture2d<half, access::read> filteredTex [[texture(0)]],
        texture2d<half, access::write> dstTex [[texture(1)]],
        constant GuidedFinishParams &p [[buffer(0)]],
        uint2 gid [[thread_position_in_grid]]
    ) {
        if (int(gid.x) >= p.outWidth || int(gid.y) >= p.outHeight) { return; }
        int wx = clamp(int(gid.x) + p.offsetX, 0, p.workWidth - 1);
        int wy = clamp(int(gid.y) + p.offsetY, 0, p.workHeight - 1);
        float v = float(filteredTex.read(uint2(wx, wy)).r);
        if (!isfinite(v)) { v = 0.0f; }
        v = clamp(v, 0.0f, 1.0f);
        half hv = half(v);
        dstTex.write(half4(hv, hv, hv, 1.0h), gid);
    }
    """
}

private struct GuidedPrepParams {
    var matteOffsetX: Int32
    var matteOffsetY: Int32
    var guideOffsetX: Int32
    var guideOffsetY: Int32
    var matteWidth: Int32
    var matteHeight: Int32
    var guideWidth: Int32
    var guideHeight: Int32
    var workWidth: Int32
    var workHeight: Int32
}

private struct GuidedFinishParams {
    var offsetX: Int32
    var offsetY: Int32
    var workWidth: Int32
    var workHeight: Int32
    var outWidth: Int32
    var outHeight: Int32
}

private func guidedRegionOffsets(input: CGRect, output: CGRect) -> (x: Int32, y: Int32) {
    let ox = Int32((output.minX - input.minX).rounded())
    let oy = Int32((input.maxY - output.maxY).rounded())
    return (ox, oy)
}

private func dispatchGuidedCompute(
    pipeline: MTLComputePipelineState,
    commandBuffer: MTLCommandBuffer,
    textures: [MTLTexture],
    params: UnsafeRawPointer,
    paramsLength: Int,
    width: Int,
    height: Int
) {
    guard width > 0, height > 0, let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
    encoder.setComputePipelineState(pipeline)
    for (index, tex) in textures.enumerated() {
        encoder.setTexture(tex, index: index)
    }
    encoder.setBytes(params, length: paramsLength, index: 0)
    let w = min(pipeline.threadExecutionWidth, max(1, width))
    let h = max(1, min(pipeline.maxTotalThreadsPerThreadgroup / max(1, w), height))
    encoder.dispatchThreads(
        MTLSize(width: width, height: height, depth: 1),
        threadsPerThreadgroup: MTLSize(width: w, height: h, depth: 1)
    )
    encoder.endEncoding()
}

// MARK: - GPU-Native 3-Channel RGB Guided Filter Processor Kernel

private final class GuidedFilterProcessorKernel: CIImageProcessorKernel {
    override class var outputFormat: CIFormat { .RGBAh }
    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
    override class var synchronizeInputs: Bool { false }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        let radius = max(1, (arguments?["radius"] as? Int) ?? 4)
        let pad = CGFloat(radius * 2)
        return outputRect.insetBy(dx: -pad, dy: -pad)
    }

    override class func process(
        with inputs: [CIImageProcessorInput]?,
        arguments: [String: Any]?,
        output: CIImageProcessorOutput
    ) throws {
        guard let inputs, inputs.count >= 2 else { return }
        let matteIn = inputs[0]
        let guideIn = inputs[1]
        let requestedRadius = max(1, (arguments?["radius"] as? Int) ?? 4)
        let epsilon = max(1e-6, Float((arguments?["epsilon"] as? Double) ?? 1e-3))

        let outW = Int(output.region.width)
        let outH = Int(output.region.height)
        let matteW = Int(matteIn.region.width)
        let matteH = Int(matteIn.region.height)
        let guideW = Int(guideIn.region.width)
        let guideH = Int(guideIn.region.height)
        guard outW > 0, outH > 0, matteW > 0, matteH > 0, guideW > 0, guideH > 0 else { return }

        let pad = CGFloat(requestedRadius * 2)
        let desiredWork = output.region.insetBy(dx: -pad, dy: -pad)
        let intersected = desiredWork.intersection(matteIn.region).intersection(guideIn.region).integral
        let workRect = intersected.contains(output.region) ? intersected : output.region
        let workW = Int(workRect.width)
        let workH = Int(workRect.height)
        guard workW > 0, workH > 0 else { return }

        let effectiveRadius = max(1, min(requestedRadius, max(1, min(workW, workH) / 2)))

        let matteOff = guidedRegionOffsets(input: matteIn.region, output: workRect)
        let guideOff = guidedRegionOffsets(input: guideIn.region, output: workRect)
        let outOff = guidedRegionOffsets(input: workRect, output: output.region)

        // Primary GPU path: MPSImageGuidedFilter inside the active Core Image Metal command buffer (zero readback).
        if let cb = output.metalCommandBuffer,
           let matteTex = matteIn.metalTexture,
           let guideTex = guideIn.metalTexture,
           let dstTex = output.metalTexture,
           let pipes = GuidedFilterMetalLibrary.shared.pipelines(for: cb.device) {
            let r16Desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r16Float, width: workW, height: workH, mipmapped: false
            )
            r16Desc.usage = [.shaderRead, .shaderWrite]
            r16Desc.storageMode = .private

            let rgba16Desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float, width: workW, height: workH, mipmapped: false
            )
            rgba16Desc.usage = [.shaderRead, .shaderWrite]
            rgba16Desc.storageMode = .private

            let coeffDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba32Float, width: workW, height: workH, mipmapped: false
            )
            coeffDesc.usage = [.shaderRead, .shaderWrite]
            coeffDesc.storageMode = .private

            if let srcR16 = cb.device.makeTexture(descriptor: r16Desc),
               let guideRGBA16 = cb.device.makeTexture(descriptor: rgba16Desc),
               let coeffRGBA32 = cb.device.makeTexture(descriptor: coeffDesc),
               let dstR16 = cb.device.makeTexture(descriptor: r16Desc) {
                var prepParams = GuidedPrepParams(
                    matteOffsetX: matteOff.x,
                    matteOffsetY: matteOff.y,
                    guideOffsetX: guideOff.x,
                    guideOffsetY: guideOff.y,
                    matteWidth: Int32(matteW),
                    matteHeight: Int32(matteH),
                    guideWidth: Int32(guideW),
                    guideHeight: Int32(guideH),
                    workWidth: Int32(workW),
                    workHeight: Int32(workH)
                )
                dispatchGuidedCompute(
                    pipeline: pipes.prep,
                    commandBuffer: cb,
                    textures: [matteTex, guideTex, srcR16, guideRGBA16],
                    params: &prepParams,
                    paramsLength: MemoryLayout<GuidedPrepParams>.stride,
                    width: workW,
                    height: workH
                )

                let diameter = max(3, 2 * effectiveRadius + 1)
                let mps = MPSImageGuidedFilter(device: cb.device, kernelDiameter: diameter)
                mps.epsilon = epsilon
                mps.encodeRegression(
                    to: cb,
                    sourceTexture: srcR16,
                    guidanceTexture: guideRGBA16,
                    weightsTexture: nil,
                    destinationCoefficientsTexture: coeffRGBA32
                )
                mps.encodeReconstruction(
                    to: cb,
                    guidanceTexture: guideRGBA16,
                    coefficientsTexture: coeffRGBA32,
                    destinationTexture: dstR16
                )

                var finishParams = GuidedFinishParams(
                    offsetX: outOff.x,
                    offsetY: outOff.y,
                    workWidth: Int32(workW),
                    workHeight: Int32(workH),
                    outWidth: Int32(outW),
                    outHeight: Int32(outH)
                )
                dispatchGuidedCompute(
                    pipeline: pipes.finish,
                    commandBuffer: cb,
                    textures: [dstR16, dstTex],
                    params: &finishParams,
                    paramsLength: MemoryLayout<GuidedFinishParams>.stride,
                    width: outW,
                    height: outH
                )
                return
            }
        }

        // Software / CPU fallback (when Metal command buffer is unavailable): exact 3-channel RGB CPU guided filter.
        let workCount = workW * workH
        var p = [Float](repeating: 0, count: workCount)
        var r = [Float](repeating: 0, count: workCount)
        var g = [Float](repeating: 0, count: workCount)
        var b = [Float](repeating: 0, count: workCount)

        let mBase = matteIn.baseAddress
        let gBase = guideIn.baseAddress
        let mRowBytes = matteIn.bytesPerRow
        let gRowBytes = guideIn.bytesPerRow

        for y in 0..<workH {
            let my = max(0, min(matteH - 1, y + Int(matteOff.y)))
            let gy = max(0, min(guideH - 1, y + Int(guideOff.y)))
            let mRow = mBase.advanced(by: my * mRowBytes).assumingMemoryBound(to: Float16.self)
            let gRow = gBase.advanced(by: gy * gRowBytes).assumingMemoryBound(to: Float16.self)
            let dstRow = y * workW
            for x in 0..<workW {
                let mx = max(0, min(matteW - 1, x + Int(matteOff.x)))
                let gx = max(0, min(guideW - 1, x + Int(guideOff.x)))
                let mv = Float(mRow[mx * 4])
                p[dstRow + x] = mv.isFinite ? min(1, max(0, mv)) : 0
                let go = gx * 4
                let ga = Float(gRow[go + 3])
                var gr = Float(gRow[go])
                var gg = Float(gRow[go + 1])
                var gb = Float(gRow[go + 2])
                if ga > 1e-5 {
                    gr /= ga
                    gg /= ga
                    gb /= ga
                }
                r[dstRow + x] = gr.isFinite ? min(1, max(0, gr)) : 0
                g[dstRow + x] = gg.isFinite ? min(1, max(0, gg)) : 0
                b[dstRow + x] = gb.isFinite ? min(1, max(0, gb)) : 0
            }
        }

        let filtered = MaskEdgeRefinement.applyColorGuidedFilterFloat(
            matte: p, guideR: r, guideG: g, guideB: b,
            width: workW, height: workH, radius: effectiveRadius, epsilon: epsilon
        )

        let oBase = output.baseAddress
        let oRowBytes = output.bytesPerRow
        for y in 0..<outH {
            let wy = max(0, min(workH - 1, y + Int(outOff.y)))
            let oRow = oBase.advanced(by: y * oRowBytes).assumingMemoryBound(to: Float16.self)
            for x in 0..<outW {
                let wx = max(0, min(workW - 1, x + Int(outOff.x)))
                let v = Float16(filtered[wy * workW + wx])
                let off = x * 4
                oRow[off] = v
                oRow[off + 1] = v
                oRow[off + 2] = v
                oRow[off + 3] = 1
            }
        }
    }
}

// MARK: - MaskEdgeRefinement

/// Stage 2–3 smart-mask edge refinement (GPU MPS / CPU 3-channel RGB Guided Filter) and
/// 16-bit brush-over-smart-mask compositing.
public enum MaskEdgeRefinement {
    private final class Storage: @unchecked Sendable {
        let refinedCache = NSCache<NSString, CGImage>()
        let compositeCache = NSCache<NSString, BrushRasterEntry>()
        let brushAffineCache = NSCache<NSString, BrushRasterEntry>()

        init() {
            refinedCache.totalCostLimit = 24 * 1024 * 1024
            refinedCache.countLimit = 48
            compositeCache.totalCostLimit = 48 * 1024 * 1024
            compositeCache.countLimit = 32
            brushAffineCache.totalCostLimit = 48 * 1024 * 1024
            brushAffineCache.countLimit = 32
            ModelRuntime.addMemoryPressureObserver { [weak self] _ in
                self?.refinedCache.removeAllObjects()
                self?.compositeCache.removeAllObjects()
                self?.brushAffineCache.removeAllObjects()
            }
        }
    }

    private static let storage = Storage()
    private static let guideContext = CIContext(options: [
        .workingColorSpace: GradeEngine.sRGB,
        .outputColorSpace: GradeEngine.sRGB,
        .cacheIntermediates: false,
    ])

    /// Clears all refinement and brush-compositing caches (also triggered automatically on memory pressure).
    public static func clearCaches() {
        storage.refinedCache.removeAllObjects()
        storage.compositeCache.removeAllObjects()
        storage.brushAffineCache.removeAllObjects()
    }

    /// Resolution-invariant guided filter radius strictly proportional to `shortEdge` (1% of short edge, min 2 px).
    public static func guidedFilterRadius(forWidth width: Int, height: Int) -> Int {
        let shortEdge = min(width, height)
        guard shortEdge > 2 else { return 1 }
        let proportional = Int((Double(shortEdge) * 0.01).rounded())
        return max(2, min(max(2, shortEdge / 2), proportional))
    }

    /// Fast deterministic 64-bit FNV-1a content digest for cache-keying guide pixels.
    public static func contentDigest(of bytes: [UInt8]) -> UInt64 {
        var hash: UInt64 = 14695981039346656037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }

    /// Applies the GPU-resident 3-channel RGB guided filter (`MPSImageGuidedFilter` via `CIImageProcessorKernel`)
    /// directly inside the active Metal command buffer with zero synchronous GPU→CPU readback.
    public static func applyGPUGuidedFilter(
        matte: CIImage,
        guide: CIImage,
        radius overrideRadius: Int? = nil,
        epsilon: Float = 1e-3
    ) -> CIImage {
        let extent = matte.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0 else { return matte }
        let w = max(1, Int(extent.width.rounded()))
        let h = max(1, Int(extent.height.rounded()))
        let radius = max(1, min(overrideRadius ?? guidedFilterRadius(forWidth: w, height: h), max(1, min(w, h) / 2)))
        return (try? GuidedFilterProcessorKernel.apply(
            withExtent: extent,
            inputs: [matte.clampedToExtent(), guide.clampedToExtent()],
            arguments: [
                "radius": radius,
                "epsilon": Double(max(1e-6, epsilon)),
            ]
        )) ?? matte
    }

    /// Applies the reordered CPU refinement pipeline:
    /// `Expand/Contract → Fine Edges (3-channel RGB) → Clean Black/White → Feather → Invert`.
    /// Returns both the refined matte and a cache tag incorporating the guide content digest when `fineEdges == true`.
    public static func refinedWithTag(
        _ matteImage: CGImage,
        cacheKey: String,
        refinement: SmartMaskRefinement,
        guide: CGImage? = nil
    ) -> (image: CGImage, cacheTag: String)? {
        if refinement.isIdentity { return (matteImage, cacheKey) }

        if !refinement.fineEdges || guide == nil {
            let synthetic = SmartMatte(key: cacheKey, image: matteImage, instanceCount: 1, coverage: 0.5, isEmpty: false)
            guard let out = SmartMatteRefinement.refined(synthetic, refinement) else { return nil }
            return (out, "\(cacheKey)|v\(SmartMaskRefinement.algorithmVersion)|\(refinement.cacheFragment)")
        }

        guard let guide,
              let guideRGBA = extractRGBA8(from: guide, width: matteImage.width, height: matteImage.height) else {
            return nil
        }
        let digestHex = String(contentDigest(of: guideRGBA), radix: 16)
        let fullTag = "\(cacheKey)|v\(SmartMaskRefinement.algorithmVersion)|\(refinement.cacheFragment)|g:\(matteImage.width)x\(matteImage.height):\(digestHex)"
        let key = fullTag as NSString
        if let cached = storage.refinedCache.object(forKey: key) {
            return (cached, fullTag)
        }

        // 1. Expand / Contract (circular EDT) runs BEFORE Fine Edges so recovered hair strands are not smeared.
        let stage1: CGImage
        if refinement.expand != 0 {
            guard let expanded = SmartMatteRefinement.refinedExpandOnly(
                matteImage, cacheKey: cacheKey, expand: refinement.expand
            ) else { return nil }
            stage1 = expanded
        } else {
            stage1 = matteImage
        }

        // 2. Fine Edges (3-channel RGB guided filter).
        guard let guided = applyGuidedFilter(to: stage1, guideRGBA: guideRGBA) else { return nil }

        // 3. Clean Black/White → 4. Feather → 6. Invert.
        guard let output = SmartMatteRefinement.refinePostGuided(
            guided,
            cacheKey: "\(cacheKey)|guided:\(digestHex)|e:\(refinement.expand.bitPattern)",
            cleanBlack: refinement.cleanBlack,
            cleanWhite: refinement.cleanWhite,
            feather: refinement.feather,
            invert: refinement.invert
        ) else { return nil }

        let bytesPerPixel = max(1, output.bitsPerPixel / 8)
        storage.refinedCache.setObject(output, forKey: key, cost: output.width * output.height * bytesPerPixel)
        return (output, fullTag)
    }

    /// Applies the refinement pipeline:
    /// `Expand/Contract → Fine Edges → Clean Black/White → Feather → Invert`.
    public static func refined(
        _ matteImage: CGImage,
        cacheKey: String,
        refinement: SmartMaskRefinement,
        guide: CGImage? = nil
    ) -> CGImage? {
        refinedWithTag(matteImage, cacheKey: cacheKey, refinement: refinement, guide: guide)?.image
    }

    /// Convenience overload taking a `SmartMatte`.
    public static func refined(
        _ matte: SmartMatte,
        _ refinement: SmartMaskRefinement,
        guide: CGImage? = nil
    ) -> CGImage? {
        refined(matte.image, cacheKey: matte.key, refinement: refinement, guide: guide)
    }

    /// Lanczos-downscales a `CIImage` guide to exact `(width, height)` on GPU (origin `(0, 0)`) so
    /// 2400 px preview and 6000 px full-resolution export produce identical non-aliased guide pixels.
    internal static func scaledGuideCIImage(from source: CIImage, width: Int, height: Int) -> CIImage? {
        let extent = source.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0,
              width > 0, height > 0 else { return nil }
        let aligned = extent.origin == .zero
            ? source
            : source.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let targetRect = CGRect(x: 0, y: 0, width: width, height: height)
        if abs(extent.width - CGFloat(width)) < 0.5 && abs(extent.height - CGFloat(height)) < 0.5 {
            return aligned.cropped(to: targetRect)
        }
        let scaleY = Double(height) / Double(extent.height)
        let aspect = (Double(width) / Double(extent.width)) / max(1e-9, scaleY)
        return aligned.clampedToExtent()
            .applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": scaleY,
                "inputAspectRatio": aspect,
            ])
            .cropped(to: targetRect)
    }

    /// Renders a deterministic Lanczos-downscaled 3-channel RGB guide `CGImage` matching `(width, height)`
    /// for CPU/CLI mask export parity.
    public static func makeGuideImage(from source: CIImage, width: Int, height: Int) -> CGImage? {
        guard let sized = scaledGuideCIImage(from: source, width: width, height: height) else { return nil }
        return guideContext.createCGImage(
            sized,
            from: CGRect(x: 0, y: 0, width: width, height: height),
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        )
    }

    /// Fast O(N) 3-channel RGB CPU Guided Filter (He et al.) snapping edges across both luminance and
    /// isoluminant chroma boundaries. Radius scales proportionally with `shortEdge` (`epsilon = 1e-3`).
    public static func applyGuidedFilter(
        to matte: CGImage,
        guide: CGImage,
        radius overrideRadius: Int? = nil,
        epsilon: Float = 1e-3
    ) -> CGImage? {
        let width = matte.width
        let height = matte.height
        guard width > 0, height > 0,
              let guideRGBA = extractRGBA8(from: guide, width: width, height: height) else {
            return nil
        }
        return applyGuidedFilter(to: matte, guideRGBA: guideRGBA, radius: overrideRadius, epsilon: epsilon)
    }

    private static func applyGuidedFilter(
        to matte: CGImage,
        guideRGBA: [UInt8],
        radius overrideRadius: Int? = nil,
        epsilon: Float = 1e-3
    ) -> CGImage? {
        let width = matte.width
        let height = matte.height
        let count = width * height
        guard width > 0, height > 0,
              guideRGBA.count == count * 4,
              let p = SmartMatteRefinement.extractGrayFloat(from: matte) else {
            return nil
        }
        let defaultRadius = guidedFilterRadius(forWidth: width, height: height)
        let radius = max(1, min(overrideRadius ?? defaultRadius, max(1, min(width, height) / 2)))
        let inv255: Float = 1.0 / 255.0

        var r = [Float](repeating: 0, count: count)
        var g = [Float](repeating: 0, count: count)
        var b = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let off = i * 4
            r[i] = Float(guideRGBA[off]) * inv255
            g[i] = Float(guideRGBA[off + 1]) * inv255
            b[i] = Float(guideRGBA[off + 2]) * inv255
        }

        let filtered = applyColorGuidedFilterFloat(
            matte: p, guideR: r, guideG: g, guideB: b,
            width: width, height: height, radius: radius, epsilon: epsilon
        )
        return SmartMatteRefinement.makeGray16Image(floats: filtered, width: width, height: height)
    }

    /// Exact O(N) 3-channel color guided filter (3×3 symmetric positive-definite linear solve per pixel).
    internal static func applyColorGuidedFilterFloat(
        matte p: [Float],
        guideR r: [Float],
        guideG g: [Float],
        guideB b: [Float],
        width: Int,
        height: Int,
        radius: Int,
        epsilon: Float
    ) -> [Float] {
        let count = width * height
        guard count > 0, p.count == count, r.count == count, g.count == count, b.count == count else {
            return p
        }
        var scratch = [Float](repeating: 0, count: count)

        let meanR = boxMean(r, width: width, height: height, radius: radius, scratch: &scratch)
        let meanG = boxMean(g, width: width, height: height, radius: radius, scratch: &scratch)
        let meanB = boxMean(b, width: width, height: height, radius: radius, scratch: &scratch)
        let meanP = boxMean(p, width: width, height: height, radius: radius, scratch: &scratch)

        var prod = [Float](repeating: 0, count: count)
        let n = vDSP_Length(count)

        vDSP_vmul(r, 1, r, 1, &prod, 1, n)
        let corrRR = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(r, 1, g, 1, &prod, 1, n)
        let corrRG = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(r, 1, b, 1, &prod, 1, n)
        let corrRB = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(g, 1, g, 1, &prod, 1, n)
        let corrGG = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(g, 1, b, 1, &prod, 1, n)
        let corrGB = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(b, 1, b, 1, &prod, 1, n)
        let corrBB = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)

        vDSP_vmul(r, 1, p, 1, &prod, 1, n)
        let corrRP = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(g, 1, p, 1, &prod, 1, n)
        let corrGP = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)
        vDSP_vmul(b, 1, p, 1, &prod, 1, n)
        let corrBP = boxMean(prod, width: width, height: height, radius: radius, scratch: &scratch)

        var aR = [Float](repeating: 0, count: count)
        var aG = [Float](repeating: 0, count: count)
        var aB = [Float](repeating: 0, count: count)
        var bCoeff = [Float](repeating: 0, count: count)
        let eps = max(1e-6, epsilon)

        for i in 0..<count {
            let mR = meanR[i]
            let mG = meanG[i]
            let mB = meanB[i]
            let mP = meanP[i]

            let sRR = max(0, corrRR[i] - mR * mR) + eps
            let sRG = corrRG[i] - mR * mG
            let sRB = corrRB[i] - mR * mB
            let sGG = max(0, corrGG[i] - mG * mG) + eps
            let sGB = corrGB[i] - mG * mB
            let sBB = max(0, corrBB[i] - mB * mB) + eps

            let covR = corrRP[i] - mR * mP
            let covG = corrGP[i] - mG * mP
            let covB = corrBP[i] - mB * mP

            let c00 = sGG * sBB - sGB * sGB
            let c01 = sRB * sGB - sRG * sBB
            let c02 = sRG * sGB - sRB * sGG
            let c11 = sRR * sBB - sRB * sRB
            let c12 = sRG * sRB - sRR * sGB
            let c22 = sRR * sGG - sRG * sRG
            let det = sRR * c00 + sRG * c01 + sRB * c02

            let ar: Float
            let ag: Float
            let ab: Float
            if det > 1e-12 {
                let invDet = 1.0 / det
                ar = (c00 * covR + c01 * covG + c02 * covB) * invDet
                ag = (c01 * covR + c11 * covG + c12 * covB) * invDet
                ab = (c02 * covR + c12 * covG + c22 * covB) * invDet
            } else {
                ar = 0
                ag = 0
                ab = 0
            }
            aR[i] = ar
            aG[i] = ag
            aB[i] = ab
            bCoeff[i] = mP - (ar * mR + ag * mG + ab * mB)
        }

        let meanAR = boxMean(aR, width: width, height: height, radius: radius, scratch: &scratch)
        let meanAG = boxMean(aG, width: width, height: height, radius: radius, scratch: &scratch)
        let meanAB = boxMean(aB, width: width, height: height, radius: radius, scratch: &scratch)
        let meanBC = boxMean(bCoeff, width: width, height: height, radius: radius, scratch: &scratch)

        var output = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let q = meanAR[i] * r[i] + meanAG[i] * g[i] + meanAB[i] * b[i] + meanBC[i]
            output[i] = q.isFinite ? min(1.0, max(0.0, q)) : 0.0
        }
        return output
    }

    /// Replays brush refinement strokes in authoring order over a smart matte in 16-bit grayscale precision:
    /// - Paint (`erases == false`): `m' = m + c * (1 - m)`
    /// - Erase (`erases == true`):  `m' = m * (1 - c)`
    /// Untouched pixels are preserved verbatim. Outputs 16-bit grayscale `CGImage` matching standalone brush masks.
    public static func compositeBrushStrokes(
        _ strokes: [StyleBrushStroke],
        over baseMatte: CGImage,
        cacheKey: String
    ) -> CGImage? {
        guard !strokes.isEmpty else { return baseMatte }
        let width = baseMatte.width
        let height = baseMatte.height
        guard width > 0, height > 0 else { return nil }

        let key = "\(cacheKey)/\(width)x\(height)/16" as NSString
        let cached = storage.compositeCache.object(forKey: key)
        if let bitmap = cached?.bitmap(for: strokes) { return bitmap }

        // `cacheKey` identifies the matte, so strokes added to a stored result continue from it.
        let start = cached?.start(for: strokes)
        guard var mask = start?.accumulators[0] ?? SmartMatteRefinement.extractGrayFloat(from: baseMatte) else {
            return nil
        }

        for stroke in strokes.dropFirst(start?.strokeCount ?? 0) {
            guard let field = BrushStrokeRasterizer.distanceField(for: stroke, width: width, height: height) else {
                continue
            }
            field.forEachCoveredPixel { row, column, coverage in
                let index = row * width + column
                let current = mask[index]
                if stroke.erases {
                    mask[index] = current * (1.0 - coverage)
                } else {
                    mask[index] = current + coverage * (1.0 - current)
                }
            }
        }

        guard let result = SmartMatteRefinement.makeGray16Image(floats: mask, width: width, height: height) else {
            return nil
        }
        let entry = BrushRasterEntry(strokes: strokes, bitmap: result, accumulators: [mask], replacing: cached)
        storage.compositeCache.setObject(entry, forKey: key, cost: entry.cost)
        return result
    }

    /// Pre-computes the exact per-pixel affine operator `(R = add, G = keep)` for a sequence of paint/erase strokes
    /// such that `m_final = clamp(keep * m_base + add, 0, 1)` matches `compositeBrushStrokes` identically.
    /// Cached independently of video frames so GPU-refined masks composite strokes with zero readback.
    internal static func brushAffineRaster(
        for strokes: [StyleBrushStroke],
        layerID: UUID,
        width: Int,
        height: Int
    ) -> CGImage? {
        guard !strokes.isEmpty, width > 0, height > 0 else { return nil }
        let key = "\(layerID.uuidString)|affine|\(width)x\(height)" as NSString
        let cached = storage.brushAffineCache.object(forKey: key)
        if let bitmap = cached?.bitmap(for: strokes) { return bitmap }

        let count = width * height
        let start = cached?.start(for: strokes)
        var keep = start?.accumulators[0] ?? [Float](repeating: 1.0, count: count)
        var add = start?.accumulators[1] ?? [Float](repeating: 0.0, count: count)

        for stroke in strokes.dropFirst(start?.strokeCount ?? 0) {
            guard let field = BrushStrokeRasterizer.distanceField(for: stroke, width: width, height: height) else {
                continue
            }
            field.forEachCoveredPixel { row, column, coverage in
                let idx = row * width + column
                let oneMinusC = 1.0 - coverage
                keep[idx] *= oneMinusC
                if stroke.erases {
                    add[idx] *= oneMinusC
                } else {
                    add[idx] = add[idx] * oneMinusC + coverage
                }
            }
        }

        var rgba16 = [UInt16](repeating: 0, count: count * 4)
        for i in 0..<count {
            let off = i * 4
            rgba16[off] = UInt16((min(1.0, max(0.0, add[i])) * 65535.0).rounded())
            rgba16[off + 1] = UInt16((min(1.0, max(0.0, keep[i])) * 65535.0).rounded())
            rgba16[off + 2] = 0
            rgba16[off + 3] = 65535
        }

        let data = rgba16.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let byteOrder: CGBitmapInfo = (Int(CFByteOrderGetCurrent()) == Int(CFByteOrderLittleEndian.rawValue))
            ? .byteOrder16Little : .byteOrder16Big
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | byteOrder.rawValue)
        guard let bitmap = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 64,
            bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride,
            space: GradeEngine.sRGB,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        ) else { return nil }

        let entry = BrushRasterEntry(strokes: strokes, bitmap: bitmap, accumulators: [keep, add], replacing: cached)
        storage.brushAffineCache.setObject(entry, forKey: key, cost: entry.cost)
        return bitmap
    }

    // MARK: - GPU Mask Finishing Kernels

    internal static let cleanLevelsKernel = CIColorKernel(source: """
        kernel vec4 cleanMaskLevels(__sample mask, vec2 bounds) {
            float m = clamp(mask.r, 0.0, 1.0);
            float lo = bounds.x;
            float hi = bounds.y;
            float span = hi - lo;
            float outVal = (span <= 0.0001)
                ? (m >= 0.5 * (lo + hi) ? 1.0 : 0.0)
                : clamp((m - lo) / span, 0.0, 1.0);
            return vec4(outVal, outVal, outVal, 1.0);
        }
        """)!

    internal static let brushAffineKernel = CIColorKernel(source: """
        kernel vec4 applyBrushAffine(__sample mask, __sample affine) {
            float m = clamp(mask.r, 0.0, 1.0);
            float outVal = clamp(m * affine.g + affine.r, 0.0, 1.0);
            return vec4(outVal, outVal, outVal, 1.0);
        }
        """)!

    internal static let invertMaskKernel = CIColorKernel(source: """
        kernel vec4 invertMask(__sample mask) {
            float m = 1.0 - clamp(mask.r, 0.0, 1.0);
            return vec4(m, m, m, 1.0);
        }
        """)!

    internal static let scaleMaskOpacityKernel = CIColorKernel(source: """
        kernel vec4 scaleMaskOpacity(__sample mask, float opacity) {
            float m = clamp(mask.r, 0.0, 1.0) * clamp(opacity, 0.0, 1.0);
            return vec4(m, m, m, 1.0);
        }
        """)!

    // MARK: - Separable O(N) Box Filter & RGB Guide Extraction

    private static func extractRGBA8(from image: CGImage, width: Int, height: Int) -> [UInt8]? {
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let ok = pixels.withUnsafeMutableBytes { dst -> Bool in
            guard let context = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    /// Separable O(N) box mean with edge-clamp boundary handling.
    private static func boxMean(_ input: [Float], width: Int, height: Int, radius: Int, scratch: inout [Float]) -> [Float] {
        var output = [Float](repeating: 0, count: width * height)
        let window = Float(2 * radius + 1)
        let invWindow = 1.0 / window

        // Horizontal pass: input -> scratch
        for y in 0..<height {
            let row = y * width
            var acc: Float = 0
            for dx in -radius...radius {
                let x = min(width - 1, max(0, dx))
                acc += input[row + x]
            }
            scratch[row] = acc * invWindow
            if width > 1 {
                for x in 1..<width {
                    let removeX = max(0, x - radius - 1)
                    let addX = min(width - 1, x + radius)
                    acc += input[row + addX] - input[row + removeX]
                    scratch[row + x] = acc * invWindow
                }
            }
        }

        // Vertical pass: scratch -> output
        for x in 0..<width {
            var acc: Float = 0
            for dy in -radius...radius {
                let y = min(height - 1, max(0, dy))
                acc += scratch[y * width + x]
            }
            output[x] = acc * invWindow
            if height > 1 {
                for y in 1..<height {
                    let removeY = max(0, y - radius - 1)
                    let addY = min(height - 1, y + radius)
                    acc += scratch[addY * width + x] - scratch[removeY * width + x]
                    output[y * width + x] = acc * invWindow
                }
            }
        }

        return output
    }
}

// MARK: - Shared SmartMaskEvaluator (Single Source of Truth for Render & CLI)

/// Shared evaluation pipeline unifying `GradeEngine.coverage` (`StyleLayers.swift`) and `lutty-cli mask export`
/// (`MaskCommands.swift`) so preview, video export, and CLI mask export never diverge on order of operations,
/// uncovered tracked frames, empty tracked frames with `invert == true`, or pre-invert brush compositing.
///
/// Exact pipeline order:
/// **`Expand/Contract → Fine Edges → Clean Black/White → Feather → Brush Strokes (pre-invert) → Invert → Cut Fade`**
public enum SmartMaskEvaluator {
    /// Raw matte state distinguishing uncovered/gap frames from covered all-zero frames.
    public enum Resolution: @unchecked Sendable {
        /// No matte is available or the frame lies outside tracked coverage / inside a timeline gap.
        /// Static brush strokes are NEVER composited onto uncovered frames.
        case uncovered
        /// The frame is covered (or static), and the raw matte is all-zero.
        /// Returns `nil` when `strokes.isEmpty` (even when `refinement.invert == true`).
        case empty(width: Int, height: Int, cacheTag: String)
        /// Non-empty raw matte ready for refinement, brush compositing, invert, and optional cut fade.
        case matte(image: CGImage, cacheTag: String, cutFadeOpacity: Double)
    }

    /// Resolves raw matte state for a smart-mask config at `(editedTime, sourceTime)` across tracked/static/depth masks.
    public static func resolveRaw(
        config: SmartMaskConfig,
        mattes: SmartMatteSet,
        depthMap: DepthMap? = nil,
        editedTime: Double? = nil,
        sourceTime: CMTime? = nil,
        timeline: TimelineEdits = TimelineEdits()
    ) -> Resolution {
        guard config.kind.isSupported else { return .uncovered }
        if config.kind == .depth {
            let effectiveDepth = depthMap ?? mattes.matte(for: config)?.depthMap
            guard let effectiveDepth else { return .uncovered }
            let depthFrame: (image: CGImage, cacheTag: String)?
            if let sourceTime {
                guard sourceTime.isNumeric else { return .uncovered }
                if let depthTrack = effectiveDepth.track {
                    depthFrame = depthTrack.frameWithTag(atSourceTime: sourceTime)
                        ?? (effectiveDepth.image, effectiveDepth.key)
                } else {
                    depthFrame = (effectiveDepth.image, effectiveDepth.key)
                }
            } else {
                depthFrame = effectiveDepth.resolvedImage(atEditedTime: editedTime, timeline: timeline)
            }
            guard let depthFrame,
                  let evaluated = DepthKernels.evaluateDepthRangeMask(
                      depthImage: depthFrame.image,
                      cacheTag: depthFrame.cacheTag,
                      range: config.depthRange ?? DepthMaskRange()
                  ) else {
                return .uncovered
            }
            if SmartMatteRefinement.isAllZero(evaluated.image) {
                return .empty(width: evaluated.image.width, height: evaluated.image.height, cacheTag: evaluated.cacheTag)
            }
            return .matte(image: evaluated.image, cacheTag: evaluated.cacheTag, cutFadeOpacity: 1.0)
        }

        guard let matte = mattes.matte(for: config) else { return .uncovered }
        if matte.track != nil {
            guard let resolved = matte.resolvedImage(atEditedTime: editedTime, sourceTime: sourceTime, timeline: timeline) else {
                return .uncovered
            }
            if SmartMatteRefinement.isAllZero(resolved.image) {
                return .empty(width: resolved.image.width, height: resolved.image.height, cacheTag: resolved.cacheTag)
            }
            let fade = matte.cutFadeOpacity(
                atEditedTime: editedTime,
                sourceTime: sourceTime,
                timeline: timeline,
                cutFadeFrames: config.refinement.cutFadeFrames
            )
            return .matte(image: resolved.image, cacheTag: resolved.cacheTag, cutFadeOpacity: fade)
        }

        if let sourceTime, !sourceTime.isNumeric {
            return .uncovered
        }
        if matte.isEmpty {
            return .empty(width: matte.image.width, height: matte.image.height, cacheTag: matte.key)
        }
        guard let resolved = matte.resolvedImage(atEditedTime: editedTime, sourceTime: sourceTime, timeline: timeline) else {
            return .uncovered
        }
        return .matte(image: resolved.image, cacheTag: resolved.cacheTag, cutFadeOpacity: 1.0)
    }

    /// Evaluates a smart-mask layer on CPU (`CGImage`, 16-bit when refined/brushed) using the canonical pipeline order.
    public static func evaluateCGImage(
        layer: StyleLayerDecision,
        mattes: SmartMatteSet,
        depthMap: DepthMap? = nil,
        editedTime: Double? = nil,
        sourceTime: CMTime? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        guide: CGImage? = nil
    ) -> (image: CGImage, cacheTag: String)? {
        guard layer.mask == .smart, let config = layer.smartMask, config.kind.isSupported else { return nil }
        switch resolveRaw(
            config: config, mattes: mattes, depthMap: depthMap,
            editedTime: editedTime, sourceTime: sourceTime, timeline: timeline
        ) {
        case .uncovered:
            return nil
        case .empty(let width, let height, let tag):
            return evaluateEmptyCGImage(
                width: width, height: height, cacheTag: tag,
                refinement: config.refinement, strokes: layer.strokes, layerID: layer.id
            )
        case .matte(let rawImage, let rawTag, let fade):
            return evaluateNonEmptyCGImage(
                rawMatte: rawImage, cacheTag: rawTag,
                refinement: config.refinement, strokes: layer.strokes,
                layerID: layer.id, guide: guide, cutFadeOpacity: fade
            )
        }
    }

    /// Evaluates an already-resolved raw matte on CPU (`CGImage`) for CLI `mask export` parity.
    /// Returns `nil` when uncovered or when empty with no brush strokes (even if `invert == true`).
    public static func evaluateCGImage(
        rawMatte: CGImage,
        cacheTag: String,
        isEmpty: Bool,
        isTrackedUncovered: Bool = false,
        refinement: SmartMaskRefinement,
        strokes: [StyleBrushStroke],
        layerID: UUID,
        guide: CGImage? = nil,
        cutFadeOpacity: Double = 1.0
    ) -> (image: CGImage, cacheTag: String)? {
        if isTrackedUncovered { return nil }
        if isEmpty {
            return evaluateEmptyCGImage(
                width: rawMatte.width, height: rawMatte.height, cacheTag: cacheTag,
                refinement: refinement, strokes: strokes, layerID: layerID
            )
        }
        return evaluateNonEmptyCGImage(
            rawMatte: rawMatte, cacheTag: cacheTag,
            refinement: refinement, strokes: strokes,
            layerID: layerID, guide: guide, cutFadeOpacity: cutFadeOpacity
        )
    }

    /// Evaluates a smart-mask layer as a GPU-resident `CIImage` placed in `extent`.
    /// When `fineEdges == true` and `guideSource != nil`, runs `MPSImageGuidedFilter` + Clean Levels + Feather +
    /// Brush Strokes + Invert entirely on GPU with zero synchronous GPU→CPU readback!
    public static func evaluateCIImage(
        layer: StyleLayerDecision,
        extent: CGRect,
        mattes: SmartMatteSet,
        depthMap: DepthMap? = nil,
        editedTime: Double? = nil,
        sourceTime: CMTime? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        guideSource: CIImage? = nil
    ) -> CIImage? {
        guard layer.mask == .smart, let config = layer.smartMask, config.kind.isSupported,
              !extent.isEmpty, !extent.isInfinite, extent.width > 0, extent.height > 0 else {
            return nil
        }
        switch resolveRaw(
            config: config, mattes: mattes, depthMap: depthMap,
            editedTime: editedTime, sourceTime: sourceTime, timeline: timeline
        ) {
        case .uncovered:
            return nil

        case .empty(let width, let height, let tag):
            guard !layer.strokes.isEmpty else { return nil }
            guard let evaluated = evaluateEmptyCGImage(
                width: width, height: height, cacheTag: tag,
                refinement: config.refinement, strokes: layer.strokes, layerID: layer.id
            ) else { return nil }
            return StyleMaskCache.place(evaluated.image, in: extent)

        case .matte(let rawImage, let rawTag, let fade):
            let refinement = config.refinement
            let width = rawImage.width
            let height = rawImage.height
            guard width > 0, height > 0 else { return nil }

            // GPU-native path when `fineEdges` is active and a GPU `guideSource` is available (zero GPU→CPU readback!).
            if refinement.fineEdges, let guideSource,
               let scaledGuide = MaskEdgeRefinement.scaledGuideCIImage(from: guideSource, width: width, height: height) {
                let stage1CG: CGImage
                if refinement.expand != 0 {
                    guard let expanded = SmartMatteRefinement.refinedExpandOnly(
                        rawImage, cacheKey: rawTag, expand: refinement.expand
                    ) else { return nil }
                    stage1CG = expanded
                } else {
                    stage1CG = rawImage
                }
                let matteRect = CGRect(x: 0, y: 0, width: width, height: height)
                var maskCI = CIImage(cgImage: stage1CG, options: [.colorSpace: NSNull()])

                // Stage 2: GPU 3-channel RGB Guided Filter (MPSImageGuidedFilter).
                maskCI = MaskEdgeRefinement.applyGPUGuidedFilter(matte: maskCI, guide: scaledGuide)

                // Stage 3: Clean Black / Clean White matte levels.
                let cBlack = refinement.cleanBlack.isFinite
                    ? PictureAdjustments.clamp(refinement.cleanBlack, to: 0...0.999) : 0
                let cWhite = refinement.cleanWhite.isFinite
                    ? PictureAdjustments.clamp(refinement.cleanWhite, to: 0...0.999) : 0
                if cBlack > 0 || cWhite > 0 {
                    maskCI = MaskEdgeRefinement.cleanLevelsKernel.apply(
                        extent: matteRect,
                        arguments: [maskCI, CIVector(x: cBlack, y: 1.0 - cWhite)]
                    ) ?? maskCI
                }

                // Stage 4: Feather (Gaussian blur in matte coordinates).
                let feather = refinement.feather.isFinite
                    ? PictureAdjustments.clamp(refinement.feather, to: SmartMaskRefinement.featherRange) : 0
                if feather > 0 {
                    let sigma = max(0.35, feather * 0.03 * Double(min(width, height)))
                    maskCI = maskCI.clampedToExtent()
                        .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": sigma])
                        .cropped(to: matteRect)
                }

                // Stage 5: Brush Strokes (pre-invert!) via cached 16-bit affine operator `(add, keep)`.
                if !layer.strokes.isEmpty,
                   let affineCG = MaskEdgeRefinement.brushAffineRaster(
                       for: layer.strokes, layerID: layer.id, width: width, height: height
                   ) {
                    let affineCI = CIImage(cgImage: affineCG, options: [.colorSpace: NSNull()])
                    maskCI = MaskEdgeRefinement.brushAffineKernel.apply(
                        extent: matteRect,
                        arguments: [maskCI, affineCI]
                    ) ?? maskCI
                }

                // Stage 6: Invert (FINAL stage so `Duplicate Layer with Inverted Mask` satisfies Mask1 + Mask2 == 1).
                if refinement.invert {
                    maskCI = MaskEdgeRefinement.invertMaskKernel.apply(
                        extent: matteRect,
                        arguments: [maskCI]
                    ) ?? maskCI
                }

                if fade < 0.9999 {
                    maskCI = MaskEdgeRefinement.scaleMaskOpacityKernel.apply(
                        extent: matteRect,
                        arguments: [maskCI, fade]
                    ) ?? maskCI
                }

                return maskCI.clampedToExtent()
                    .transformed(by: CGAffineTransform(
                        a: extent.width / CGFloat(width), b: 0, c: 0,
                        d: extent.height / CGFloat(height), tx: extent.minX, ty: extent.minY
                    ))
                    .cropped(to: extent)
            }

            // Fast CPU-cached pre-invert path (shares pre-invert cache between a layer and its inverted duplicate!).
            var preInvert = refinement
            preInvert.invert = false
            guard let refined = MaskEdgeRefinement.refinedWithTag(
                rawImage, cacheKey: rawTag, refinement: preInvert, guide: nil
            ) else { return nil }

            let preInvertCG: CGImage
            if !layer.strokes.isEmpty {
                let strokeKey = "\(layer.id.uuidString)|preinv|\(refined.cacheTag)"
                guard let composited = MaskEdgeRefinement.compositeBrushStrokes(
                    layer.strokes, over: refined.image, cacheKey: strokeKey
                ) else { return nil }
                preInvertCG = composited
            } else {
                preInvertCG = refined.image
            }

            guard var placed = StyleMaskCache.place(preInvertCG, in: extent) else { return nil }
            if refinement.invert {
                placed = MaskEdgeRefinement.invertMaskKernel.apply(
                    extent: extent,
                    arguments: [placed]
                ) ?? placed
            }
            if fade < 0.9999 {
                placed = MaskEdgeRefinement.scaleMaskOpacityKernel.apply(
                    extent: extent,
                    arguments: [placed, fade]
                ) ?? placed
            }
            return placed
        }
    }

    // MARK: - Private CPU Evaluation Helpers

    private static func evaluateEmptyCGImage(
        width: Int,
        height: Int,
        cacheTag: String,
        refinement: SmartMaskRefinement,
        strokes: [StyleBrushStroke],
        layerID: UUID
    ) -> (image: CGImage, cacheTag: String)? {
        guard !strokes.isEmpty, width > 0, height > 0 else { return nil }
        guard let zeroBase = SmartMatteResult.makeGray8Image(
            pixels: [UInt8](repeating: 0, count: width * height),
            width: width,
            height: height
        ) else { return nil }
        let strokeKey = "\(layerID.uuidString)|empty|\(cacheTag)|\(width)x\(height)"
        guard var composited = MaskEdgeRefinement.compositeBrushStrokes(
            strokes, over: zeroBase, cacheKey: strokeKey
        ) else { return nil }
        var tag = strokeKey
        if refinement.invert {
            guard let inverted = invertAndFadeCGImage(composited, invert: true, opacity: 1.0) else { return nil }
            composited = inverted
            tag += "|inv"
        }
        return (composited, tag)
    }

    private static func evaluateNonEmptyCGImage(
        rawMatte: CGImage,
        cacheTag: String,
        refinement: SmartMaskRefinement,
        strokes: [StyleBrushStroke],
        layerID: UUID,
        guide: CGImage?,
        cutFadeOpacity: Double
    ) -> (image: CGImage, cacheTag: String)? {
        var preInvert = refinement
        preInvert.invert = false
        guard let refined = MaskEdgeRefinement.refinedWithTag(
            rawMatte, cacheKey: cacheTag, refinement: preInvert, guide: guide
        ) else { return nil }

        var resultImage = refined.image
        var resultTag = refined.cacheTag

        if !strokes.isEmpty {
            let strokeKey = "\(layerID.uuidString)|preinv|\(refined.cacheTag)"
            guard let composited = MaskEdgeRefinement.compositeBrushStrokes(
                strokes, over: resultImage, cacheKey: strokeKey
            ) else { return nil }
            resultImage = composited
            resultTag = strokeKey
        }

        if refinement.invert || cutFadeOpacity < 0.9999 {
            guard let finished = invertAndFadeCGImage(
                resultImage, invert: refinement.invert, opacity: cutFadeOpacity
            ) else { return nil }
            resultImage = finished
            resultTag += "|inv:\(refinement.invert ? 1 : 0)|fade:\(cutFadeOpacity.bitPattern)"
        }
        return (resultImage, resultTag)
    }

    private static func invertAndFadeCGImage(
        _ image: CGImage,
        invert: Bool,
        opacity: Double
    ) -> CGImage? {
        guard var floats = SmartMatteRefinement.extractGrayFloat(from: image) else { return nil }
        let op = Float(max(0.0, min(1.0, opacity)))
        for i in floats.indices {
            var v = floats[i]
            if invert { v = 1.0 - v }
            if op < 0.9999 { v *= op }
            floats[i] = min(1.0, max(0.0, v))
        }
        return SmartMatteRefinement.makeGray16Image(floats: floats, width: image.width, height: image.height)
    }
}
