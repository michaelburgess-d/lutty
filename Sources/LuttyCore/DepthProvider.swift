import CoreGraphics
import CoreML
import CoreVideo
import Foundation

/// Output of one depth inference pass (model or camera auxiliary).
package struct DepthInferenceResult: Sendable {
    private let suppliedPixels: [UInt16]?
    /// 16-bit normalized depth (`0 = near`, `65535 = far`), row-major top-left origin. Quantized from
    /// `rawInverseDepth` on every read when the backend supplied none, so read it once.
    package var pixels: [UInt16] { suppliedPixels ?? CoreMLDepthBackend.quantizeInverseDepth(rawInverseDepth) }
    /// Raw relative inverse depth (higher = closer) prior to per-shot video affine alignment.
    package let rawInverseDepth: [Float]
    package let width: Int
    package let height: Int
    package let origin: DepthOrigin
    package let modelID: String

    package init(
        pixels: [UInt16]? = nil,
        rawInverseDepth: [Float],
        width: Int,
        height: Int,
        origin: DepthOrigin = .model,
        modelID: String = CoreMLDepthBackend.manifestModelID
    ) {
        suppliedPixels = pixels
        self.rawInverseDepth = rawInverseDepth
        self.width = width
        self.height = height
        self.origin = origin
        self.modelID = modelID
    }
}

/// Narrow abstraction over monocular depth inference so tests run deterministically without
/// 50 MB model weights and another Apache-2.0/MIT depth model can be swapped cleanly.
package protocol DepthInferenceBackend: Sendable {
    var modelID: String { get }
    func currentModelVersion() async -> String
    func estimateDepth(_ image: CGImage) async throws -> DepthInferenceResult
}

/// Production Core ML backend running `apple/coreml-depth-anything-v2-small` (`DepthAnythingV2SmallF16`)
/// via `ModelRuntime`, dynamically inspecting `modelDescription` input/output constraints.
package struct CoreMLDepthBackend: DepthInferenceBackend {
    package static let manifestModelID = "depth-anything-v2-small"
    package static let componentName = "DepthAnythingV2SmallF16"
    package static let defaultInputWidth = 518
    package static let defaultInputHeight = 392

    package var modelID: String { Self.manifestModelID }

    private let runtime: ModelRuntime
    private let compiledDirectory: URL?
    private let directModelVersion: String

    package init(
        runtime: ModelRuntime = .shared,
        compiledDirectory: URL? = nil,
        directModelVersion: String = "2.0-apple-cfef6f6"
    ) {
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

    package func estimateDepth(_ image: CGImage) async throws -> DepthInferenceResult {
        try Task.checkCancellation()
        guard image.width > 0, image.height > 0 else {
            throw LuttyError.message("Depth inference input image has zero dimensions.")
        }

        let model: MLModel
        let lease: ModelLease?
        if let dir = compiledDirectory {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = .all
            let candidate = dir.appending(path: "\(Self.componentName).mlmodelc")
            let fallback = dir.appending(path: "\(Self.componentName).mlpackage")
            if FileManager.default.fileExists(atPath: candidate.path) {
                model = try MLModel(contentsOf: candidate, configuration: cfg)
            } else {
                let compiled = try await MLModel.compileModel(at: fallback)
                model = try MLModel(contentsOf: compiled, configuration: cfg)
            }
            lease = nil
        } else {
            let acquired = try await runtime.acquire(id: Self.manifestModelID, weightClass: .heavy)
            guard let loaded = acquired.models[Self.componentName] ?? acquired.models.values.first else {
                acquired.release()
                throw ModelStoreError.missingModel("Depth Anything V2 Small component is missing.")
            }
            model = loaded
            lease = acquired
        }
        defer { lease?.release() }

        let inputSpec = Self.discoverInputSpec(from: model.modelDescription)
        let pixelBuffer = try Self.makeInputPixelBuffer(
            from: image,
            width: inputSpec.width,
            height: inputSpec.height
        )
        try Task.checkCancellation()

        let inputProvider = try MLDictionaryFeatureProvider(dictionary: [
            inputSpec.featureName: MLFeatureValue(pixelBuffer: pixelBuffer),
        ])
        let output = try await model.prediction(from: inputProvider)
        try Task.checkCancellation()

        let raw = try Self.extractInverseDepth(from: output, description: model.modelDescription)
        return DepthInferenceResult(
            rawInverseDepth: raw.values,
            width: raw.width,
            height: raw.height,
            origin: .model,
            modelID: Self.manifestModelID
        )
    }

    // MARK: - Dynamic Model Description Inspection

    package struct InputSpec: Equatable, Sendable {
        package let featureName: String
        package let width: Int
        package let height: Int
    }

    package static func discoverInputSpec(from description: MLModelDescription) -> InputSpec {
        if let imageEntry = description.inputDescriptionsByName["image"]
            ?? description.inputDescriptionsByName.values.first(where: { $0.type == .image }) {
            let constraint = imageEntry.imageConstraint
            let w = (constraint?.pixelsWide ?? 0) > 0 ? constraint!.pixelsWide : defaultInputWidth
            let h = (constraint?.pixelsHigh ?? 0) > 0 ? constraint!.pixelsHigh : defaultInputHeight
            return InputSpec(featureName: imageEntry.name, width: w, height: h)
        }
        return InputSpec(featureName: "image", width: defaultInputWidth, height: defaultInputHeight)
    }

    /// Renders `image` into a BGRA `CVPixelBuffer` matching the model's declared input dimensions.
    package static func makeInputPixelBuffer(from image: CGImage, width: Int, height: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
            kCVPixelBufferIOSurfacePropertiesKey: [:],
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw LuttyError.message("Could not allocate \(width)×\(height) pixel buffer for Depth Anything V2.")
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let baseAddress = CVPixelBufferGetBaseAddress(buffer) else {
            throw LuttyError.message("Depth input pixel buffer has no base address.")
        }
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context = CGContext(
            data: baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: GradeEngine.sRGB,
            bitmapInfo: bitmapInfo
        ) else {
            throw LuttyError.message("Could not create CGContext for depth model input.")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }

    private static func extractInverseDepth(
        from output: MLFeatureProvider,
        description: MLModelDescription
    ) throws -> (values: [Float], width: Int, height: Int) {
        let preferredNames = ["depth", "predicted_depth", "disparity"]
        let candidateNames = preferredNames + description.outputDescriptionsByName.keys.sorted()
        var chosenValue: MLFeatureValue?
        for name in candidateNames {
            if let value = output.featureValue(for: name),
               value.imageBufferValue != nil || value.multiArrayValue != nil {
                chosenValue = value
                break
            }
        }
        guard let feature = chosenValue else {
            throw LuttyError.message("Depth model did not return a depth image or tensor output.")
        }
        if let pb = feature.imageBufferValue {
            return try extractFromPixelBuffer(pb)
        }
        if let arr = feature.multiArrayValue {
            return try extractFromMultiArray(arr)
        }
        throw LuttyError.message("Unsupported depth model output type.")
    }

    package static func extractFromPixelBuffer(_ pb: CVPixelBuffer) throws -> (values: [Float], width: Int, height: Int) {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        let width = CVPixelBufferGetWidth(pb)
        let height = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let format = CVPixelBufferGetPixelFormatType(pb)
        guard width > 0, height > 0, let base = CVPixelBufferGetBaseAddress(pb) else {
            throw LuttyError.message("Depth output pixel buffer is empty.")
        }
        var values = [Float](repeating: 0, count: width * height)
        switch format {
        case kCVPixelFormatType_OneComponent16Half,
             kCVPixelFormatType_DisparityFloat16,
             kCVPixelFormatType_DepthFloat16:
            for y in 0..<height {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float16.self)
                let dst = y * width
                for x in 0..<width {
                    let v = Float(row[x])
                    values[dst + x] = v.isFinite ? v : 0
                }
            }
        case kCVPixelFormatType_OneComponent32Float,
             kCVPixelFormatType_DisparityFloat32,
             kCVPixelFormatType_DepthFloat32:
            for y in 0..<height {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: Float.self)
                let dst = y * width
                for x in 0..<width {
                    let v = row[x]
                    values[dst + x] = v.isFinite ? v : 0
                }
            }
        case kCVPixelFormatType_OneComponent16:
            for y in 0..<height {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt16.self)
                let dst = y * width
                for x in 0..<width {
                    values[dst + x] = Float(row[x]) / 65535.0
                }
            }
        case kCVPixelFormatType_OneComponent8:
            for y in 0..<height {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
                let dst = y * width
                for x in 0..<width {
                    values[dst + x] = Float(row[x]) / 255.0
                }
            }
        case kCVPixelFormatType_32BGRA:
            for y in 0..<height {
                let row = base.advanced(by: y * bpr).assumingMemoryBound(to: UInt8.self)
                let dst = y * width
                for x in 0..<width {
                    values[dst + x] = Float(row[x * 4 + 2]) / 255.0
                }
            }
        default:
            throw LuttyError.message("Unsupported depth output pixel format: \(format).")
        }
        return (values, width, height)
    }

    package static func extractFromMultiArray(_ array: MLMultiArray) throws -> (values: [Float], width: Int, height: Int) {
        let shape = array.shape.map(\.intValue)
        guard shape.count >= 2 else {
            throw LuttyError.message("Depth output tensor has invalid shape \(shape).")
        }
        let height = shape[shape.count - 2]
        let width = shape[shape.count - 1]
        guard width > 0, height > 0 else {
            throw LuttyError.message("Depth output tensor has zero dimensions.")
        }
        let strides = array.strides.map(\.intValue)
        let strideY = strides[strides.count - 2]
        let strideX = strides[strides.count - 1]
        var values = [Float](repeating: 0, count: width * height)

        if array.dataType == .float16 {
            let ptr = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for y in 0..<height {
                let srcRow = y * strideY
                let dstRow = y * width
                for x in 0..<width {
                    let v = Float(ptr[srcRow + x * strideX])
                    values[dstRow + x] = v.isFinite ? v : 0
                }
            }
        } else if array.dataType == .float32 {
            let ptr = array.dataPointer.assumingMemoryBound(to: Float.self)
            for y in 0..<height {
                let srcRow = y * strideY
                let dstRow = y * width
                for x in 0..<width {
                    let v = ptr[srcRow + x * strideX]
                    values[dstRow + x] = v.isFinite ? v : 0
                }
            }
        } else {
            let prefix = [NSNumber](repeating: 0, count: shape.count - 2)
            for y in 0..<height {
                let dstRow = y * width
                for x in 0..<width {
                    let idx = prefix + [NSNumber(value: y), NSNumber(value: x)]
                    let v = array[idx].floatValue
                    values[dstRow + x] = v.isFinite ? v : 0
                }
            }
        }
        return (values, width, height)
    }

    /// Normalizes Depth Anything V2 inverse depth (higher = closer) via robust `[p2, p98]` percentiles
    /// into Plan 11's `UInt16` near-to-far range (`0 = near`, `65535 = far`).
    package static func quantizeInverseDepth(_ inverseDepth: [Float]) -> [UInt16] {
        let count = inverseDepth.count
        guard count > 0 else { return [] }
        let finite = inverseDepth.filter(\.isFinite)
        guard !finite.isEmpty else { return [UInt16](repeating: 32768, count: count) }
        let sorted = finite.sorted()
        let p02 = sorted[max(0, min(sorted.count - 1, Int((Float(sorted.count - 1) * 0.02).rounded())))]
        let p98 = sorted[max(0, min(sorted.count - 1, Int((Float(sorted.count - 1) * 0.98).rounded())))]
        let span = max(1e-6, p98 - p02)
        let invSpan = 1.0 / span

        var pixels = [UInt16](repeating: 0, count: count)
        for i in 0..<count {
            let v = inverseDepth[i].isFinite ? inverseDepth[i] : p02
            let invNorm = min(1.0, max(0.0, (v - p02) * invSpan))
            let d = 1.0 - invNorm
            pixels[i] = UInt16((d * 65535.0).rounded())
        }
        return pixels
    }
}

/// Actor wrapping monocular depth inference (`DepthAnythingV2SmallF16` by default, or test double).
package actor DepthEngine {
    package static let live = DepthEngine()

    private let backend: any DepthInferenceBackend

    package init(backend: any DepthInferenceBackend = CoreMLDepthBackend()) {
        self.backend = backend
    }

    package nonisolated var modelID: String { backend.modelID }

    package func modelVersion() async -> String {
        await backend.currentModelVersion()
    }

    package func estimateDepth(_ image: CGImage) async throws -> DepthInferenceResult {
        try await backend.estimateDepth(image)
    }
}
