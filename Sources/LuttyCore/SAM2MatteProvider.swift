import Accelerate
import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import os

/// Single tokenized SAM 2.1 prompt coordinate in `1024×1024` top-left pixel space.
/// Labels: `1.0` = positive point, `0.0` = negative point, `2.0` = box top-left, `3.0` = box bottom-right.
package struct SAM2PromptToken: Equatable, Sendable {
    package let x: Float
    package let y: Float
    package let label: Float

    package init(x: Float, y: Float, label: Float) {
        self.x = x
        self.y = y
        self.label = label
    }
}

/// Cached output of `ImageEncoder` for one analysis frame.
package struct SAM2EncodedImage: @unchecked Sendable {
    package let imageWidth: Int
    package let imageHeight: Int
    package let modelVersion: String
    package let featsS0: MLMultiArray?
    package let featsS1: MLMultiArray?
    package let imageEmbedding: MLMultiArray?
    package let customTag: String?

    package init(
        imageWidth: Int,
        imageHeight: Int,
        modelVersion: String,
        featsS0: MLMultiArray? = nil,
        featsS1: MLMultiArray? = nil,
        imageEmbedding: MLMultiArray? = nil,
        customTag: String? = nil
    ) {
        self.imageWidth = imageWidth
        self.imageHeight = imageHeight
        self.modelVersion = modelVersion
        self.featsS0 = featsS0
        self.featsS1 = featsS1
        self.imageEmbedding = imageEmbedding
        self.customTag = customTag
    }
}

/// Abstraction over SAM 2.1 Core ML inference so unit tests can verify prompt encoding,
/// 14-token capping, 4-frame LRU caching, coordinate mapping, argmax IoU selection, and
/// sigmoid scaling deterministically without loading 94 MB model weights.
package protocol SAM2InferenceBackend: Sendable {
    var modelID: String { get }
    func currentModelVersion() async -> String
    func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage
    func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult
}

/// Production Core ML backend running `apple/coreml-sam2.1-small` (`ImageEncoder`, `PromptEncoder`, `MaskDecoder`)
/// via `ModelRuntime`, or from an explicit compiled model directory for local benchmark/probe tests.
package struct CoreMLSAM2Backend: SAM2InferenceBackend {
    package static let manifestModelID = "sam2.1-small"
    package static let encoderSide = 1024
    package static let lowResSide = 256

    package var modelID: String { Self.manifestModelID }

    private let runtime: ModelRuntime
    private let compiledDirectory: URL?
    private let directModelVersion: String

    package init(runtime: ModelRuntime = .shared, compiledDirectory: URL? = nil,
                 directModelVersion: String = "2.1-apple-883f578") {
        self.runtime = runtime
        self.compiledDirectory = compiledDirectory
        self.directModelVersion = directModelVersion
    }

    package func currentModelVersion() async -> String {
        if compiledDirectory != nil { return directModelVersion }
        if let info = await runtime.residentSummary().first(where: { $0.modelID == Self.manifestModelID }) {
            return info.version
        }
        if case .download(let pkg) = ModelManifest.model(id: Self.manifestModelID)?.delivery {
            return pkg.version
        }
        return directModelVersion
    }

    private func loadDirectModels(from dir: URL) throws -> (encoder: MLModel, promptEncoder: MLModel, decoder: MLModel) {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .all
        let enc = try MLModel(contentsOf: dir.appending(path: "ImageEncoder.mlmodelc"), configuration: cfg)
        let prompt = try MLModel(contentsOf: dir.appending(path: "PromptEncoder.mlmodelc"), configuration: cfg)
        let dec = try MLModel(contentsOf: dir.appending(path: "MaskDecoder.mlmodelc"), configuration: cfg)
        return (enc, prompt, dec)
    }

    package func encodeImage(_ image: CGImage) async throws -> SAM2EncodedImage {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else {
            throw LuttyError.message("SAM 2.1 input image has zero dimensions.")
        }
        let pixelBuffer = try Self.makeEncoderPixelBuffer(from: image)
        try Task.checkCancellation()

        if let dir = compiledDirectory {
            let models = try loadDirectModels(from: dir)
            return try await Self.runImageEncoder(models.encoder, pixelBuffer: pixelBuffer,
                                                  imageWidth: image.width, imageHeight: image.height,
                                                  version: directModelVersion)
        }

        let lease = try await runtime.acquire(id: Self.manifestModelID, weightClass: .heavy)
        defer { lease.release() }
        guard let encoder = lease.models["ImageEncoder"] else {
            throw ModelStoreError.missingModel("SAM 2.1 ImageEncoder component is missing.")
        }
        return try await Self.runImageEncoder(encoder, pixelBuffer: pixelBuffer,
                                              imageWidth: image.width, imageHeight: image.height,
                                              version: lease.version)
    }

    package func decodeMask(
        encoding: SAM2EncodedImage,
        tokens: [SAM2PromptToken],
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> SmartMatteResult {
        try Task.checkCancellation()
        guard !tokens.isEmpty, tokens.count <= SmartMaskPrompt.maximumTokens else {
            throw LuttyError.message("SAM 2.1 requires 1 to \(SmartMaskPrompt.maximumTokens) prompt tokens.")
        }
        guard let featsS0 = encoding.featsS0,
              let featsS1 = encoding.featsS1,
              let imageEmbedding = encoding.imageEmbedding else {
            throw LuttyError.message("SAM 2.1 image encoding tensors are missing.")
        }

        let (pointsArray, labelsArray) = try Self.makePromptMultiArrays(tokens: tokens)
        let promptInput = try MLDictionaryFeatureProvider(dictionary: [
            "points": MLFeatureValue(multiArray: pointsArray),
            "labels": MLFeatureValue(multiArray: labelsArray),
        ])

        let promptEncoder: MLModel
        let maskDecoder: MLModel
        let lease: ModelLease?
        if let dir = compiledDirectory {
            let models = try loadDirectModels(from: dir)
            promptEncoder = models.promptEncoder
            maskDecoder = models.decoder
            lease = nil
        } else {
            let acquired = try await runtime.acquire(id: Self.manifestModelID, weightClass: .heavy)
            guard let pe = acquired.models["PromptEncoder"],
                  let md = acquired.models["MaskDecoder"] else {
                acquired.release()
                throw ModelStoreError.missingModel("SAM 2.1 PromptEncoder or MaskDecoder component is missing.")
            }
            promptEncoder = pe
            maskDecoder = md
            lease = acquired
        }
        defer { lease?.release() }

        let promptOut = try await promptEncoder.prediction(from: promptInput)
        try Task.checkCancellation()
        guard let denseEmbeddings = promptOut.featureValue(for: "dense_embeddings"),
              let sparseEmbeddings = promptOut.featureValue(for: "sparse_embeddings") else {
            throw LuttyError.message("SAM 2.1 PromptEncoder did not return expected embeddings.")
        }

        // Note exact verified schema: PromptEncoder outputs PLURAL names (`dense_embeddings`, `sparse_embeddings`)
        // while MaskDecoder inputs use SINGULAR names (`dense_embedding`, `sparse_embedding`).
        let decoderInput = try MLDictionaryFeatureProvider(dictionary: [
            "dense_embedding": denseEmbeddings,
            "sparse_embedding": sparseEmbeddings,
            "feats_s0": MLFeatureValue(multiArray: featsS0),
            "feats_s1": MLFeatureValue(multiArray: featsS1),
            "image_embedding": MLFeatureValue(multiArray: imageEmbedding),
        ])
        let decoderOut = try await maskDecoder.prediction(from: decoderInput)
        try Task.checkCancellation()
        guard let lowResMasks = decoderOut.featureValue(for: "low_res_masks")?.multiArrayValue,
              let scores = decoderOut.featureValue(for: "scores")?.multiArrayValue else {
            throw LuttyError.message("SAM 2.1 MaskDecoder did not return expected low_res_masks and scores.")
        }

        return try Self.decodeLowResResult(
            lowResMasks: lowResMasks,
            scores: scores,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
    }

    // MARK: - Core ML Tensor Helpers

    private static func runImageEncoder(
        _ encoder: MLModel,
        pixelBuffer: CVPixelBuffer,
        imageWidth: Int,
        imageHeight: Int,
        version: String
    ) async throws -> SAM2EncodedImage {
        let input = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: pixelBuffer),
        ])
        let output = try await encoder.prediction(from: input)
        guard let featsS0 = output.featureValue(for: "feats_s0")?.multiArrayValue,
              let featsS1 = output.featureValue(for: "feats_s1")?.multiArrayValue,
              let imageEmbedding = output.featureValue(for: "image_embedding")?.multiArrayValue else {
            throw LuttyError.message("SAM 2.1 ImageEncoder did not return expected feature tensors.")
        }
        return SAM2EncodedImage(
            imageWidth: imageWidth,
            imageHeight: imageHeight,
            modelVersion: version,
            featsS0: featsS0,
            featsS1: featsS1,
            imageEmbedding: imageEmbedding
        )
    }

    /// Renders `image` stretched into a `1024×1024` BGRA `CVPixelBuffer` matching Apple's `coreml-sam2.1-small`
    /// `ImageEncoder` input convention (top-left origin, full `1024×1024` stretch).
    package static func makeEncoderPixelBuffer(from image: CGImage) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            encoderSide,
            encoderSide,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw LuttyError.message("Could not allocate 1024×1024 pixel buffer for SAM 2.1.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            throw LuttyError.message("SAM 2.1 pixel buffer has no base address.")
        }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: baseAddress,
            width: encoderSide,
            height: encoderSide,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: GradeEngine.sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            throw LuttyError.message("Could not create CGContext for SAM 2.1 encoder input.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: encoderSide, height: encoderSide))
        return buffer
    }

    /// Builds `Float16` `MLMultiArray` tensors for `PromptEncoder`: `points [1, N, 2]` and `labels [1, N]`.
    package static func makePromptMultiArrays(tokens: [SAM2PromptToken]) throws -> (points: MLMultiArray, labels: MLMultiArray) {
        let count = tokens.count
        let points = try MLMultiArray(shape: [1, NSNumber(value: count), 2], dataType: .float16)
        let labels = try MLMultiArray(shape: [1, NSNumber(value: count)], dataType: .float16)
        for (i, token) in tokens.enumerated() {
            let idx = NSNumber(value: i)
            points[[0, idx, 0]] = NSNumber(value: token.x)
            points[[0, idx, 1]] = NSNumber(value: token.y)
            labels[[0, idx]] = NSNumber(value: token.label)
        }
        return (points, labels)
    }

    /// Selects the highest-IoU candidate among the 3 `low_res_masks` logits (`[1, 3, 256, 256]`),
    /// applies sigmoid -> `[0, 255]`, and resizes cleanly to `(targetWidth, targetHeight)`.
    package static func decodeLowResResult(
        lowResMasks: MLMultiArray,
        scores: MLMultiArray,
        targetWidth: Int,
        targetHeight: Int
    ) throws -> SmartMatteResult {
        let scoreCandidates = scores.shape.last?.intValue ?? 3
        let maskCandidates = lowResMasks.shape.count >= 4 ? lowResMasks.shape[1].intValue : 3
        let candidateCount = max(1, min(3, min(scoreCandidates, maskCandidates)))
        var bestCandidate = 0
        var bestScore = -Float.infinity
        for idx in 0..<candidateCount {
            let score = scores[[0, NSNumber(value: idx)]].floatValue
            if score.isFinite && score > bestScore {
                bestScore = score
                bestCandidate = idx
            }
        }

        let maskHeight = lowResMasks.shape.count >= 4 ? lowResMasks.shape[2].intValue : lowResSide
        let maskWidth = lowResMasks.shape.count >= 4 ? lowResMasks.shape[3].intValue : lowResSide
        let stride0 = lowResMasks.strides.count >= 4 ? lowResMasks.strides[1].intValue : maskHeight * maskWidth
        let strideY = lowResMasks.strides.count >= 4 ? lowResMasks.strides[2].intValue : maskWidth
        let strideX = lowResMasks.strides.count >= 4 ? lowResMasks.strides[3].intValue : 1

        var lowResGray = [UInt8](repeating: 0, count: maskWidth * maskHeight)
        if lowResMasks.dataType == .float16 {
            let ptr = lowResMasks.dataPointer.assumingMemoryBound(to: Float16.self)
            let base = bestCandidate * stride0
            for y in 0..<maskHeight {
                let rowBase = base + y * strideY
                let dstRow = y * maskWidth
                for x in 0..<maskWidth {
                    let logit = Float(ptr[rowBase + x * strideX])
                    lowResGray[dstRow + x] = Self.sigmoidByte(logit)
                }
            }
        } else if lowResMasks.dataType == .float32 {
            let ptr = lowResMasks.dataPointer.assumingMemoryBound(to: Float.self)
            let base = bestCandidate * stride0
            for y in 0..<maskHeight {
                let rowBase = base + y * strideY
                let dstRow = y * maskWidth
                for x in 0..<maskWidth {
                    let logit = ptr[rowBase + x * strideX]
                    lowResGray[dstRow + x] = Self.sigmoidByte(logit)
                }
            }
        } else {
            let bestNum = NSNumber(value: bestCandidate)
            for y in 0..<maskHeight {
                let yNum = NSNumber(value: y)
                let dstRow = y * maskWidth
                for x in 0..<maskWidth {
                    let logit = lowResMasks[[0, bestNum, yNum, NSNumber(value: x)]].floatValue
                    lowResGray[dstRow + x] = Self.sigmoidByte(logit)
                }
            }
        }

        let scaled = try VisionMatteProvider.scaleGray8(
            lowResGray,
            srcWidth: maskWidth,
            srcHeight: maskHeight,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
        let stats = SmartMatteResult.measure(gray8: scaled)
        guard let cgImage = SmartMatteResult.makeGray8Image(pixels: scaled, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build SAM 2.1 matte image.")
        }
        return SmartMatteResult(
            image: cgImage,
            instanceCount: stats.isEmpty ? 0 : 1,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty,
            origin: .model
        )
    }

    @inline(__always)
    package static func sigmoidByte(_ logit: Float) -> UInt8 {
        guard logit.isFinite else { return 0 }
        // Clamp extreme logits to prevent exp overflow while preserving crisp 0/255 saturation.
        if logit >= 12 { return 255 }
        if logit <= -12 { return 0 }
        let p = 1.0 / (1.0 + exp(-logit))
        return UInt8(min(255, max(0, Int((p * 255.0).rounded()))))
    }
}

/// Interactive SAM 2.1 Small click/box mask provider with a 4-frame `ImageEncoder` embedding LRU cache.
package actor SAM2MatteProvider {
    package static let live = SAM2MatteProvider()
    package static let embeddingCacheCapacity = 4

    private struct CacheEntry {
        let key: String
        let encoding: SAM2EncodedImage
    }

    private struct InFlightEncode {
        let id: UUID
        let task: Task<SAM2EncodedImage, Error>
        var waiters: Int
    }

    private let backend: any SAM2InferenceBackend
    private var embeddingLRU: [CacheEntry] = []
    private var inFlightEncodes: [String: InFlightEncode] = [:]

    package init(backend: any SAM2InferenceBackend = CoreMLSAM2Backend()) {
        self.backend = backend
    }

    package nonisolated var modelID: String { backend.modelID }

    package func modelVersion() async -> String {
        await backend.currentModelVersion()
    }

    package func cachedEmbeddingCount() -> Int {
        embeddingLRU.count
    }

    package func clearEmbeddingCache() {
        embeddingLRU.removeAll()
    }

    /// Converts validated `SmartMaskPrompt` entries (normalized `[0, 1]^2` top-left origin) into
    /// SAM 2.1 `1024×1024` pixel tokens, enforcing `1...14` total tokens.
    package static func encodeTokens(from prompts: [SmartMaskPrompt]) throws -> [SAM2PromptToken] {
        var tokens: [SAM2PromptToken] = []
        let side = Float(CoreMLSAM2Backend.encoderSide)
        for prompt in prompts {
            guard prompt.isValid else {
                throw LuttyError.message("Smart mask prompt coordinates must be within 0...1 with positive box size.")
            }
            switch prompt.kind {
            case let .point(x, y, positive):
                tokens.append(SAM2PromptToken(
                    x: Float(x) * side,
                    y: Float(y) * side,
                    label: positive ? 1.0 : 0.0
                ))
            case let .box(x, y, width, height):
                tokens.append(SAM2PromptToken(
                    x: Float(x) * side,
                    y: Float(y) * side,
                    label: 2.0
                ))
                tokens.append(SAM2PromptToken(
                    x: Float(min(1.0, x + width)) * side,
                    y: Float(min(1.0, y + height)) * side,
                    label: 3.0
                ))
            }
        }
        guard !tokens.isEmpty else {
            throw LuttyError.message("Click mask requires at least one point or box prompt.")
        }
        guard tokens.count <= SmartMaskPrompt.maximumTokens else {
            throw LuttyError.message("Click mask supports at most \(SmartMaskPrompt.maximumTokens) prompt tokens (1 per point, 2 per box).")
        }
        return tokens
    }

    /// Runs committed click/box mask inference, reusing the cached `ImageEncoder` embedding for `imageCacheKey`.
    package func matte(
        prompts: [SmartMaskPrompt],
        image: CGImage,
        imageCacheKey: String
    ) async throws -> SmartMatteResult {
        try Task.checkCancellation()
        let tokens = try Self.encodeTokens(from: prompts)
        let encoding = try await cachedOrEncode(image: image, key: imageCacheKey)
        try Task.checkCancellation()
        return try await backend.decodeMask(
            encoding: encoding,
            tokens: tokens,
            targetWidth: image.width,
            targetHeight: image.height
        )
    }

    /// Runs lightweight hover-preview inference at `hoverPoint` (normalized `[0, 1]^2`, top-left origin),
    /// reusing the cached `ImageEncoder` embedding so hover runs only `PromptEncoder` + `MaskDecoder`.
    package func previewMatte(
        hoverPoint: CGPoint,
        existingPrompts: [SmartMaskPrompt] = [],
        image: CGImage,
        imageCacheKey: String
    ) async throws -> SmartMatteResult {
        try Task.checkCancellation()
        guard hoverPoint.x.isFinite, hoverPoint.y.isFinite,
              (0.0...1.0).contains(hoverPoint.x), (0.0...1.0).contains(hoverPoint.y) else {
            throw LuttyError.message("Hover point coordinates must be within 0...1.")
        }
        var combined = existingPrompts
        let hoverPrompt = SmartMaskPrompt(kind: .point(x: Double(hoverPoint.x), y: Double(hoverPoint.y), positive: true))
        let existingTokens = combined.reduce(0) { $0 + $1.tokenCount }
        if existingTokens + hoverPrompt.tokenCount <= SmartMaskPrompt.maximumTokens {
            combined.append(hoverPrompt)
        } else if !combined.isEmpty {
            // Keep within the 14-token cap by previewing only the hover point if committed prompts already fill the budget.
            combined = [hoverPrompt]
        }
        return try await matte(prompts: combined, image: image, imageCacheKey: imageCacheKey)
    }

    private func cachedOrEncode(image: CGImage, key: String) async throws -> SAM2EncodedImage {
        let fullKey = "\(key)|\(image.width)x\(image.height)"
        if let idx = embeddingLRU.firstIndex(where: { $0.key == fullKey }) {
            let entry = embeddingLRU.remove(at: idx)
            embeddingLRU.append(entry)
            return entry.encoding
        }

        if var existing = inFlightEncodes[fullKey] {
            existing.waiters += 1
            inFlightEncodes[fullKey] = existing
            return try await awaitInFlightEncode(fullKey: fullKey, entryID: existing.id, task: existing.task)
        }

        let backend = self.backend
        let entryID = UUID()
        let task = Task { () throws -> SAM2EncodedImage in
            try await backend.encodeImage(image)
        }
        inFlightEncodes[fullKey] = InFlightEncode(id: entryID, task: task, waiters: 1)

        let encoding = try await awaitInFlightEncode(fullKey: fullKey, entryID: entryID, task: task)
        embeddingLRU.removeAll { $0.key == fullKey }
        embeddingLRU.append(CacheEntry(key: fullKey, encoding: encoding))
        if embeddingLRU.count > Self.embeddingCacheCapacity {
            embeddingLRU.removeFirst(embeddingLRU.count - Self.embeddingCacheCapacity)
        }
        return encoding
    }

    private func awaitInFlightEncode(
        fullKey: String,
        entryID: UUID,
        task: Task<SAM2EncodedImage, Error>
    ) async throws -> SAM2EncodedImage {
        let released = OSAllocatedUnfairLock(initialState: false)
        func claimRelease() -> Bool {
            released.withLock { already in
                if already { return false }
                already = true
                return true
            }
        }
        do {
            let encoding = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                if claimRelease() {
                    Task { await self.releaseEncodeWaiter(fullKey: fullKey, entryID: entryID) }
                }
            }
            if claimRelease() {
                releaseEncodeWaiter(fullKey: fullKey, entryID: entryID)
            }
            try Task.checkCancellation()
            return encoding
        } catch {
            if claimRelease() {
                releaseEncodeWaiter(fullKey: fullKey, entryID: entryID)
            }
            throw error
        }
    }

    private func releaseEncodeWaiter(fullKey: String, entryID: UUID) {
        guard var entry = inFlightEncodes[fullKey], entry.id == entryID else { return }
        entry.waiters -= 1
        if entry.waiters <= 0 {
            inFlightEncodes[fullKey] = nil
            entry.task.cancel()
        } else {
            inFlightEncodes[fullKey] = entry
        }
    }
}
