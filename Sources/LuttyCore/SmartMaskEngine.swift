import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import Vision

package struct SmartMatteResult: Sendable {
    /// 8-bit grayscale, oriented, matching the input image size.
    package let image: CGImage
    package let instanceCount: Int
    package let coverage: Double
    package let isEmpty: Bool
    package let origin: SmartMaskOrigin

    package init(image: CGImage, instanceCount: Int, coverage: Double, isEmpty: Bool,
                 origin: SmartMaskOrigin = .model) {
        self.image = image
        self.instanceCount = instanceCount
        self.coverage = coverage
        self.isEmpty = isEmpty
        self.origin = origin
    }

    package static func measure(gray8 pixels: [UInt8]) -> (coverage: Double, isEmpty: Bool) {
        guard !pixels.isEmpty else { return (0, true) }
        var sum: UInt64 = 0
        var maxVal: UInt8 = 0
        for value in pixels {
            sum += UInt64(value)
            if value > maxVal { maxVal = value }
        }
        let coverage = Double(sum) / (Double(pixels.count) * 255.0)
        // Meaningful-foreground support check: near-zero SAM background bleed
        // (`sigmoid(-5) * 255 ≈ 2`) must still report empty; only a real foreground
        // peak (`>= 128`, i.e. a non-negative logit region) counts as non-empty.
        return (coverage, maxVal < 128)
    }

    package static func makeGray8Image(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        let data = Data(pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    package static func empty(width: Int, height: Int, instanceCount: Int = 0) throws -> SmartMatteResult {
        let pixels = [UInt8](repeating: 0, count: max(1, width) * max(1, height))
        guard let image = makeGray8Image(pixels: pixels, width: max(1, width), height: max(1, height)) else {
            throw LuttyError.message("Could not allocate empty smart matte.")
        }
        return SmartMatteResult(image: image, instanceCount: instanceCount, coverage: 0, isEmpty: true)
    }
}

/// Person-segmentation quality for stills (`.accurate`) vs video tracking (`.balanced`).
package enum MatteQuality: String, Sendable {
    case accurate
    case balanced
}

/// One candidate person-instance L8 mask at analysis resolution (for cross-frame association).
package struct PersonInstanceMask: Sendable {
    package let index: Int
    package let pixels: [UInt8]
    package let width: Int
    package let height: Int

    package init(index: Int, pixels: [UInt8], width: Int, height: Int) {
        self.index = index
        self.pixels = pixels
        self.width = width
        self.height = height
    }
}

package protocol SmartMatteProvider: Sendable {
    func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage) throws -> SmartMatteResult
    func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage,
               includeInstanceCount: Bool, quality: MatteQuality) throws -> SmartMatteResult
    func personInstanceMasks(image: CGImage) throws -> [PersonInstanceMask]
    func modelID(kind: SmartMaskKind, instances: [Int]?) -> String
    func modelVersion(kind: SmartMaskKind, instances: [Int]?) -> String
}

extension SmartMatteProvider {
    package func modelVersion(kind: SmartMaskKind) -> String {
        modelVersion(kind: kind, instances: nil)
    }

    /// Default: quality / instance-count hints ignored (stubs and non-Vision providers).
    package func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage,
                       includeInstanceCount: Bool, quality: MatteQuality) throws -> SmartMatteResult {
        try matte(kind: kind, instances: instances, image: image)
    }

    package func personInstanceMasks(image: CGImage) throws -> [PersonInstanceMask] {
        []
    }
}

package struct VisionMatteProvider: SmartMatteProvider {
    package init() {}

    package func modelID(kind: SmartMaskKind, instances: [Int]?) -> String {
        switch kind {
        case .subject:
            return "apple.vision.foreground-instance-mask"
        case .person:
            if let instances, !instances.isEmpty {
                return "apple.vision.person-instance-mask"
            }
            return "apple.vision.person-segmentation"
        default:
            return "apple.vision.unsupported"
        }
    }

    package func modelVersion(kind: SmartMaskKind, instances: [Int]? = nil) -> String {
        let revision: Int
        switch kind {
        case .subject:
            revision = VNGenerateForegroundInstanceMaskRequest.currentRevision
        case .person:
            if let instances, !instances.isEmpty {
                revision = VNGeneratePersonInstanceMaskRequest.currentRevision
            } else {
                revision = VNGeneratePersonSegmentationRequest.currentRevision
            }
        default:
            revision = 0
        }
        return "r\(revision)-\(Self.osVersion)"
    }

    package func matte(kind: SmartMaskKind, instances: [Int]?, image: CGImage) throws -> SmartMatteResult {
        try matte(
            kind: kind, instances: instances, image: image,
            includeInstanceCount: true, quality: .accurate
        )
    }

    package func matte(
        kind: SmartMaskKind,
        instances: [Int]?,
        image: CGImage,
        includeInstanceCount: Bool,
        quality: MatteQuality
    ) throws -> SmartMatteResult {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Smart mask input image has zero dimensions.")
        }
        try Task.checkCancellation()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])

        switch kind {
        case .subject:
            let request = VNGenerateForegroundInstanceMaskRequest()
            try handler.perform([request])
            try Task.checkCancellation()
            guard let observation = request.results?.first else {
                return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
            }
            let all = observation.allInstances
            let chosen: IndexSet
            if let instances, !instances.isEmpty {
                chosen = IndexSet(instances.filter { all.contains($0) })
            } else {
                chosen = all
            }
            guard !chosen.isEmpty else {
                return try SmartMatteResult.empty(width: width, height: height, instanceCount: all.count)
            }
            let buffer = try observation.generateScaledMaskForImage(forInstances: chosen, from: handler)
            return try Self.result(from: buffer, targetWidth: width, targetHeight: height, instanceCount: all.count)

        case .person:
            if let instances, !instances.isEmpty {
                let instanceRequest = VNGeneratePersonInstanceMaskRequest()
                try handler.perform([instanceRequest])
                try Task.checkCancellation()
                guard let observation = instanceRequest.results?.first else {
                    return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
                }
                let all = observation.allInstances
                let chosen = IndexSet(instances.filter { all.contains($0) })
                guard !chosen.isEmpty else {
                    return try SmartMatteResult.empty(width: width, height: height, instanceCount: all.count)
                }
                let buffer = try observation.generateScaledMaskForImage(forInstances: chosen, from: handler)
                return try Self.result(from: buffer, targetWidth: width, targetHeight: height, instanceCount: all.count)
            } else {
                let segmentationRequest = VNGeneratePersonSegmentationRequest()
                segmentationRequest.qualityLevel = quality == .balanced ? .balanced : .accurate
                segmentationRequest.outputPixelFormat = kCVPixelFormatType_OneComponent8
                try handler.perform([segmentationRequest])
                try Task.checkCancellation()
                // Isolated: a >4-person (or otherwise failing) instance request must never
                // abort the segmentation matte. Skipped entirely for video `All People`
                // tracking, which discards the count (halves Vision work per frame).
                var instanceCount = 0
                if includeInstanceCount {
                    let instanceRequest = VNGeneratePersonInstanceMaskRequest()
                    do {
                        try handler.perform([instanceRequest])
                        instanceCount = instanceRequest.results?.first?.allInstances.count ?? 0
                    } catch {
                        instanceCount = 0
                    }
                    try Task.checkCancellation()
                }
                guard let observation = segmentationRequest.results?.first else {
                    return try SmartMatteResult.empty(width: width, height: height, instanceCount: instanceCount)
                }
                return try Self.result(from: observation.pixelBuffer, targetWidth: width, targetHeight: height,
                                       instanceCount: instanceCount)
            }

        default:
            return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
        }
    }

    /// Extracts every `VNGeneratePersonInstanceMaskRequest` candidate as L8 pixels at
    /// `image` resolution for cross-frame IoU association. Returns `[]` (never throws for
    /// Vision instance failures such as >4-person scenes) so callers can fall back cleanly.
    package func personInstanceMasks(image: CGImage) throws -> [PersonInstanceMask] {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return [] }
        try Task.checkCancellation()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let request = VNGeneratePersonInstanceMaskRequest()
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        try Task.checkCancellation()
        guard let observation = request.results?.first else { return [] }
        var masks: [PersonInstanceMask] = []
        for index in observation.allInstances.sorted() {
            guard let buffer = try? observation.generateScaledMaskForImage(
                forInstances: IndexSet(integer: index), from: handler
            ), let result = try? Self.result(
                from: buffer, targetWidth: width, targetHeight: height, instanceCount: observation.allInstances.count
            ), let pixels = SmartMatteRefinement.extractGray8(from: result.image) else {
                continue
            }
            masks.append(PersonInstanceMask(index: index, pixels: pixels, width: width, height: height))
        }
        return masks
    }

    /// Greedy best-IoU association of `candidates` against the backward-warped previous
    /// person mask. Returns the winning candidate `index`, or `nil` when no candidate
    /// overlaps meaningfully (person occluded/exited or Vision order already stable).
    package static func bestMatchingPersonInstance(
        previousWarped: [UInt8],
        candidates: [PersonInstanceMask],
        minimumIoU: Double = 0.05
    ) -> Int? {
        var bestIndex: Int?
        var bestIoU = minimumIoU
        for candidate in candidates {
            let iou = Self.binaryIoU(previousWarped, candidate.pixels)
            if iou > bestIoU {
                bestIoU = iou
                bestIndex = candidate.index
            }
        }
        return bestIndex
    }

    /// Greedy multi-match: ranks candidates by IoU against `previousWarped` (descending),
    /// keeping those at or above `minimumIoU`. Used when tracking a multi-person subset.
    package static func rankedPersonInstances(
        previousWarped: [UInt8],
        candidates: [PersonInstanceMask],
        minimumIoU: Double = 0.05
    ) -> [(index: Int, iou: Double, pixels: [UInt8])] {
        candidates
            .map { (index: $0.index, iou: Self.binaryIoU(previousWarped, $0.pixels), pixels: $0.pixels) }
            .filter { $0.iou >= minimumIoU }
            .sorted { $0.iou > $1.iou }
    }

    package static func binaryIoU(_ a: [UInt8], _ b: [UInt8]) -> Double {
        let count = min(a.count, b.count)
        var inter = 0
        var union = 0
        for i in 0..<count {
            let fa = a[i] >= 128
            let fb = b[i] >= 128
            if fa && fb { inter += 1 }
            if fa || fb { union += 1 }
        }
        guard union > 0 else { return 1.0 }
        return Double(inter) / Double(union)
    }

    private static let osVersion: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS-\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }()

    /// Converts a single-channel Vision `CVPixelBuffer` (`OneComponent8` or `OneComponent32Float`)
    /// into an exact 8-bit grayscale `CGImage` at `(targetWidth, targetHeight)` on CPU.
    private static func result(from pixelBuffer: CVPixelBuffer, targetWidth: Int, targetHeight: Int,
                               instanceCount: Int) throws -> SmartMatteResult {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
        let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard srcWidth > 0, srcHeight > 0, let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return try SmartMatteResult.empty(width: targetWidth, height: targetHeight, instanceCount: instanceCount)
        }

        var sourceGray = [UInt8](repeating: 0, count: srcWidth * srcHeight)
        switch format {
        case kCVPixelFormatType_OneComponent8:
            let src = baseAddress.assumingMemoryBound(to: UInt8.self)
            for y in 0..<srcHeight {
                let row = src.advanced(by: y * bytesPerRow)
                sourceGray.withUnsafeMutableBufferPointer { dst in
                    dst.baseAddress!.advanced(by: y * srcWidth).update(from: row, count: srcWidth)
                }
            }
        case kCVPixelFormatType_OneComponent32Float:
            for y in 0..<srcHeight {
                let row = baseAddress.advanced(by: y * bytesPerRow).assumingMemoryBound(to: Float.self)
                let dstOffset = y * srcWidth
                for x in 0..<srcWidth {
                    let v = row[x]
                    let clamped = v.isFinite ? min(1, max(0, v)) : 0
                    sourceGray[dstOffset + x] = UInt8((clamped * 255).rounded())
                }
            }
        default:
            throw LuttyError.message("Unsupported Vision mask pixel format \(format).")
        }

        let finalPixels: [UInt8]
        if srcWidth == targetWidth && srcHeight == targetHeight {
            finalPixels = sourceGray
        } else {
            var scaled = [UInt8](repeating: 0, count: targetWidth * targetHeight)
            let err = sourceGray.withUnsafeMutableBytes { srcBytes in
                scaled.withUnsafeMutableBytes { dstBytes -> vImage_Error in
                    var srcBuf = vImage_Buffer(
                        data: srcBytes.baseAddress!,
                        height: vImagePixelCount(srcHeight),
                        width: vImagePixelCount(srcWidth),
                        rowBytes: srcWidth
                    )
                    var dstBuf = vImage_Buffer(
                        data: dstBytes.baseAddress!,
                        height: vImagePixelCount(targetHeight),
                        width: vImagePixelCount(targetWidth),
                        rowBytes: targetWidth
                    )
                    return vImageScale_Planar8(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
                }
            }
            guard err == kvImageNoError else {
                throw LuttyError.message("Failed to scale Vision matte (vImage error \(err)).")
            }
            finalPixels = scaled
        }

        let stats = SmartMatteResult.measure(gray8: finalPixels)
        guard let cgImage = SmartMatteResult.makeGray8Image(pixels: finalPixels, width: targetWidth, height: targetHeight) else {
            throw LuttyError.message("Could not build smart matte image.")
        }
        return SmartMatteResult(image: cgImage, instanceCount: instanceCount,
                                coverage: stats.coverage, isEmpty: stats.isEmpty)
    }

    package static func scaleGray8(_ source: [UInt8], srcWidth: Int, srcHeight: Int,
                                   targetWidth: Int, targetHeight: Int) throws -> [UInt8] {
        guard srcWidth > 0, srcHeight > 0, targetWidth > 0, targetHeight > 0,
              source.count == srcWidth * srcHeight else {
            throw LuttyError.message("Invalid dimensions for matte scaling.")
        }
        if srcWidth == targetWidth && srcHeight == targetHeight {
            return source
        }
        var mutableSource = source
        var scaled = [UInt8](repeating: 0, count: targetWidth * targetHeight)
        let err = mutableSource.withUnsafeMutableBytes { srcBytes in
            scaled.withUnsafeMutableBytes { dstBytes -> vImage_Error in
                var srcBuf = vImage_Buffer(
                    data: srcBytes.baseAddress!,
                    height: vImagePixelCount(srcHeight),
                    width: vImagePixelCount(srcWidth),
                    rowBytes: srcWidth
                )
                var dstBuf = vImage_Buffer(
                    data: dstBytes.baseAddress!,
                    height: vImagePixelCount(targetHeight),
                    width: vImagePixelCount(targetWidth),
                    rowBytes: targetWidth
                )
                return vImageScale_Planar8(&srcBuf, &dstBuf, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        guard err == kvImageNoError else {
            throw LuttyError.message("Failed to scale matte (vImage error \(err)).")
        }
        return scaled
    }
}
