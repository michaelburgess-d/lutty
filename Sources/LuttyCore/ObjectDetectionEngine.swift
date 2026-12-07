import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// On-device single-frame object discovery and Vision instance-matte extraction (Plan 15 Stage 1).
/// Uses macOS 14 system Vision requests with zero additional bundled model bytes; SAM 2.1 refinement
/// is owned by `SmartMaskResolver`.
package actor ObjectDetectionEngine {
    package static let live = ObjectDetectionEngine()
    package static let fallbackModelID = "apple.vision.foreground-instance-mask"
    package static let maximumDetections = 32
    package static let matchIoUThreshold = 0.5

    /// Ranking-hint confidence constants for Vision instance-mask requests, which do not expose
    /// per-instance scores. These serve only as merge/ordering hints until a labelled detector is
    /// evaluated (Plan 15 Stage 4 gate).
    package static let personInstanceConfidenceHint: Double = 0.85
    package static let foregroundInstanceConfidenceHint: Double = 0.75
    private static let fallbackBoxConfidenceHint: Double = 0.80

    package init() {}

    /// Enumerates candidate objects on a single oriented frame using Vision foreground-instance,
    /// person-instance, face, and animal requests, merged by IoU and capped to `maximumDetections`
    /// sorted by area descending. Returns `[]` on an empty scene.
    package func detect(in image: CGImage, at sourceTime: Double? = nil) throws -> [DetectedObject] {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Object detection input image has zero dimensions.")
        }
        try Task.checkCancellation()

        let validSourceTime: Double? = sourceTime.flatMap { ($0.isFinite && $0 >= 0) ? $0 : nil }
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])

        let (foregroundObservation, personObservation, faceObservations, animalObservations) =
            try Self.performDetectionRequests(on: handler)
        try Task.checkCancellation()

        var candidates: [DetectedObject] = []

        if let personObservation {
            let confidence = Self.instanceConfidence(
                from: personObservation,
                fallback: Self.personInstanceConfidenceHint
            )
            var personOrdinal = 0
            for index in personObservation.allInstances {
                try Task.checkCancellation()
                guard let buffer = try? personObservation.generateScaledMaskForImage(
                    forInstances: IndexSet(integer: index),
                    from: handler
                ),
                      let gray = try? Self.extractGray8(from: buffer),
                      let box = Self.boundingBox(
                          ofGray8: gray.pixels,
                          width: gray.width,
                          height: gray.height,
                          threshold: 1
                      ) else {
                    continue
                }
                personOrdinal += 1
                // Keep `instanceIndex` exclusively for foreground instances (where `DetectedObject.isValid`
                // requires `>= 0`); person instances re-match by box in `segment(object:in:)`.
                candidates.append(DetectedObject(
                    label: "Person \(personOrdinal)",
                    confidence: confidence,
                    bounds: box,
                    sourceTime: validSourceTime,
                    instanceIndex: nil
                ))
            }
        }

        if let foregroundObservation {
            let confidence = Self.instanceConfidence(
                from: foregroundObservation,
                fallback: Self.foregroundInstanceConfidenceHint
            )
            var foregroundOrdinal = 0
            for index in foregroundObservation.allInstances {
                try Task.checkCancellation()
                guard index >= 1,
                      let buffer = try? foregroundObservation.generateScaledMaskForImage(
                          forInstances: IndexSet(integer: index),
                          from: handler
                      ),
                      let gray = try? Self.extractGray8(from: buffer),
                      let box = Self.boundingBox(
                          ofGray8: gray.pixels,
                          width: gray.width,
                          height: gray.height,
                          threshold: 1
                      ) else {
                    continue
                }
                foregroundOrdinal += 1
                candidates.append(DetectedObject(
                    label: "Object \(foregroundOrdinal)",
                    confidence: confidence,
                    bounds: box,
                    sourceTime: validSourceTime,
                    instanceIndex: index
                ))
            }
        }

        for face in faceObservations {
            try Task.checkCancellation()
            guard let box = Self.topLeftBox(fromVisionBoundingBox: face.boundingBox) else { continue }
            let rawConfidence = Double(face.confidence)
            let confidence = (rawConfidence.isFinite && rawConfidence > 0)
                ? min(1.0, rawConfidence)
                : Self.fallbackBoxConfidenceHint
            candidates.append(DetectedObject(
                label: "Face",
                confidence: confidence,
                bounds: box,
                sourceTime: validSourceTime,
                instanceIndex: nil
            ))
        }

        for animal in animalObservations {
            try Task.checkCancellation()
            guard let box = Self.topLeftBox(fromVisionBoundingBox: animal.boundingBox) else { continue }
            let topLabel = animal.labels.first
            let rawIdentifier = topLabel?.identifier.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label: String
            if rawIdentifier.isEmpty {
                label = "Animal"
            } else {
                label = rawIdentifier.prefix(1).uppercased() + rawIdentifier.dropFirst()
            }
            let rawConfidence = Double(topLabel?.confidence ?? animal.confidence)
            let confidence = (rawConfidence.isFinite && rawConfidence > 0)
                ? min(1.0, rawConfidence)
                : Self.fallbackBoxConfidenceHint
            candidates.append(DetectedObject(
                label: label,
                confidence: confidence,
                bounds: box,
                sourceTime: validSourceTime,
                instanceIndex: nil
            ))
        }

        let merged = ObjectDetectionMerge.merge(candidates)
        return Array(merged.prefix(Self.maximumDetections))
    }

    /// Extracts a Vision instance matte for `object` without calling SAM.
    /// - When `object.instanceIndex` is present (`>= 1`), fetches that foreground instance directly.
    /// - Otherwise re-matches the best person (for `"Person…"` labels) or foreground instance with
    ///   box IoU `>= 0.5`.
    /// - Returns `SmartMatteResult.empty` (never a filled-box matte) when no Vision instance matches
    ///   so callers can refine with SAM or treat the frame as empty.
    package func segment(object: DetectedObject, in image: CGImage) throws -> SmartMatteResult {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Object segmentation input image has zero dimensions.")
        }
        try Task.checkCancellation()
        guard object.bounds.isValid else {
            return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
        }

        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])

        if let instanceIndex = object.instanceIndex, instanceIndex >= 1 {
            let request = VNGenerateForegroundInstanceMaskRequest()
            do {
                try handler.perform([request])
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
            }
            try Task.checkCancellation()
            guard let observation = request.results?.first,
                  observation.allInstances.contains(instanceIndex) else {
                return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
            }
            let buffer = try observation.generateScaledMaskForImage(
                forInstances: IndexSet(integer: instanceIndex),
                from: handler
            )
            return try Self.matteResult(
                from: buffer,
                targetWidth: width,
                targetHeight: height,
                instanceCount: max(1, observation.allInstances.count)
            )
        }

        if Self.isPersonLabel(object.label) {
            let personRequest = VNGeneratePersonInstanceMaskRequest()
            if Self.performQuietly(personRequest, on: handler),
               let observation = personRequest.results?.first,
               let matched = try Self.bestMatchingInstanceMatte(
                   in: observation,
                   handler: handler,
                   targetBox: object.bounds,
                   targetWidth: width,
                   targetHeight: height
               ) {
                return matched
            }
            try Task.checkCancellation()
        }

        let foregroundRequest = VNGenerateForegroundInstanceMaskRequest()
        if Self.performQuietly(foregroundRequest, on: handler),
           let observation = foregroundRequest.results?.first,
           let matched = try Self.bestMatchingInstanceMatte(
               in: observation,
               handler: handler,
               targetBox: object.bounds,
               targetWidth: width,
               targetHeight: height
           ) {
            return matched
        }
        try Task.checkCancellation()

        return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
    }

    // MARK: - Pure Geometry Helpers

    /// Computes the tight normalized bounding box (`[0, 1]^2`, top-left origin) of all pixels in
    /// `pixels` (`width × height` 8-bit grayscale) with value `>= max(1, threshold)`.
    /// Returns `nil` when dimensions are invalid or no pixel meets the threshold.
    package static func boundingBox(
        ofGray8 pixels: [UInt8],
        width: Int,
        height: Int,
        threshold: UInt8 = 1
    ) -> ObjectBox? {
        guard width > 0, height > 0, pixels.count >= width * height else { return nil }
        let effectiveThreshold = max(UInt8(1), threshold)
        var minX = width
        var maxX = -1
        var minY = height
        var maxY = -1

        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                if pixels[row + x] >= effectiveThreshold {
                    if x < minX { minX = x }
                    if x > maxX { maxX = x }
                    if y < minY { minY = y }
                    if y > maxY { maxY = y }
                }
            }
        }

        guard maxX >= minX, maxY >= minY else { return nil }
        let x = Double(minX) / Double(width)
        let y = Double(minY) / Double(height)
        let boxWidth = min(1.0 - x, Double(maxX - minX + 1) / Double(width))
        let boxHeight = min(1.0 - y, Double(maxY - minY + 1) / Double(height))
        let box = ObjectBox(x: x, y: y, width: boxWidth, height: boxHeight)
        return box.isValid ? box : nil
    }

    /// Converts a Vision bottom-left normalized bounding box into a clamped top-left `ObjectBox`.
    package static func topLeftBox(fromVisionBoundingBox rect: CGRect) -> ObjectBox? {
        guard rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.size.width.isFinite, rect.size.height.isFinite,
              rect.size.width > 0, rect.size.height > 0 else {
            return nil
        }
        let minX = min(1.0, max(0.0, Double(rect.origin.x)))
        let maxX = min(1.0, max(minX, Double(rect.origin.x + rect.size.width)))
        let minY = min(1.0, max(0.0, 1.0 - Double(rect.origin.y + rect.size.height)))
        let maxY = min(1.0, max(minY, 1.0 - Double(rect.origin.y)))
        let width = maxX - minX
        let height = maxY - minY
        guard width > 0, height > 0 else { return nil }
        let box = ObjectBox(x: minX, y: minY, width: width, height: height)
        return box.isValid ? box : nil
    }

    // MARK: - Vision Request & Pixel Buffer Helpers

    private static func performDetectionRequests(
        on handler: VNImageRequestHandler
    ) throws -> (
        foreground: VNInstanceMaskObservation?,
        person: VNInstanceMaskObservation?,
        faces: [VNFaceObservation],
        animals: [VNRecognizedObjectObservation]
    ) {
        let foregroundRequest = VNGenerateForegroundInstanceMaskRequest()
        let personRequest = VNGeneratePersonInstanceMaskRequest()
        let faceRequest = VNDetectFaceRectanglesRequest()
        let animalRequest = VNRecognizeAnimalsRequest()

        do {
            try handler.perform([foregroundRequest, personRequest, faceRequest, animalRequest])
            return (
                foregroundRequest.results?.first,
                personRequest.results?.first,
                faceRequest.results ?? [],
                animalRequest.results ?? []
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A single request (e.g. foreground instance mask on a uniform or tiny frame) can fail
            // in Vision while others succeed; retry each independently on the same handler.
            try Task.checkCancellation()
            let retryForeground = VNGenerateForegroundInstanceMaskRequest()
            let retryPerson = VNGeneratePersonInstanceMaskRequest()
            let retryFace = VNDetectFaceRectanglesRequest()
            let retryAnimal = VNRecognizeAnimalsRequest()

            _ = performQuietly(retryForeground, on: handler)
            try Task.checkCancellation()
            _ = performQuietly(retryPerson, on: handler)
            try Task.checkCancellation()
            _ = performQuietly(retryFace, on: handler)
            try Task.checkCancellation()
            _ = performQuietly(retryAnimal, on: handler)
            try Task.checkCancellation()

            return (
                retryForeground.results?.first,
                retryPerson.results?.first,
                retryFace.results ?? [],
                retryAnimal.results ?? []
            )
        }
    }

    private static func performQuietly(_ request: VNRequest, on handler: VNImageRequestHandler) -> Bool {
        do {
            try handler.perform([request])
            return true
        } catch {
            return false
        }
    }

    private static func instanceConfidence(from observation: VNInstanceMaskObservation, fallback: Double) -> Double {
        let raw = Double(observation.confidence)
        // `VNInstanceMaskObservation` inherits `VNObservation.confidence` (typically constant 1.0)
        // and does not expose per-instance confidence; fall back to the ranking hint unless a
        // strictly interior score is provided.
        if raw.isFinite, raw > 0, raw < 1 {
            return raw
        }
        return fallback
    }

    private static func isPersonLabel(_ label: String) -> Bool {
        label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("person")
    }

    private static func bestMatchingInstanceMatte(
        in observation: VNInstanceMaskObservation,
        handler: VNImageRequestHandler,
        targetBox: ObjectBox,
        targetWidth: Int,
        targetHeight: Int
    ) throws -> SmartMatteResult? {
        var bestIoU = 0.0
        var bestGray: (pixels: [UInt8], width: Int, height: Int)?

        for index in observation.allInstances {
            try Task.checkCancellation()
            guard let buffer = try? observation.generateScaledMaskForImage(
                forInstances: IndexSet(integer: index),
                from: handler
            ),
                  let gray = try? extractGray8(from: buffer),
                  let box = boundingBox(ofGray8: gray.pixels, width: gray.width, height: gray.height, threshold: 1) else {
                continue
            }
            let overlap = ObjectDetectionMerge.iou(box, targetBox)
            if overlap >= matchIoUThreshold, overlap > bestIoU {
                bestIoU = overlap
                bestGray = gray
            }
        }

        guard let bestGray else { return nil }
        return try makeResult(
            fromGray8: bestGray.pixels,
            srcWidth: bestGray.width,
            srcHeight: bestGray.height,
            targetWidth: targetWidth,
            targetHeight: targetHeight,
            instanceCount: max(1, observation.allInstances.count)
        )
    }

    /// Local single-channel Vision `CVPixelBuffer` (`OneComponent8` / `OneComponent32Float`) reader
    /// mirroring `VisionMatteProvider.result(from:)` (which is `private` in `SmartMaskEngine.swift`).
    private static func extractGray8(from pixelBuffer: CVPixelBuffer) throws -> (pixels: [UInt8], width: Int, height: Int)? {
        CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }

        let srcWidth = CVPixelBufferGetWidth(pixelBuffer)
        let srcHeight = CVPixelBufferGetHeight(pixelBuffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        guard srcWidth > 0, srcHeight > 0, let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        var gray = [UInt8](repeating: 0, count: srcWidth * srcHeight)
        switch format {
        case kCVPixelFormatType_OneComponent8:
            let src = baseAddress.assumingMemoryBound(to: UInt8.self)
            for y in 0..<srcHeight {
                let row = src.advanced(by: y * bytesPerRow)
                gray.withUnsafeMutableBufferPointer { dst in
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
                    gray[dstOffset + x] = UInt8((clamped * 255).rounded())
                }
            }
        default:
            throw LuttyError.message("Unsupported Vision mask pixel format \(format).")
        }
        return (gray, srcWidth, srcHeight)
    }

    private static func matteResult(
        from pixelBuffer: CVPixelBuffer,
        targetWidth: Int,
        targetHeight: Int,
        instanceCount: Int
    ) throws -> SmartMatteResult {
        guard let gray = try extractGray8(from: pixelBuffer) else {
            return try SmartMatteResult.empty(width: targetWidth, height: targetHeight, instanceCount: instanceCount)
        }
        return try makeResult(
            fromGray8: gray.pixels,
            srcWidth: gray.width,
            srcHeight: gray.height,
            targetWidth: targetWidth,
            targetHeight: targetHeight,
            instanceCount: instanceCount
        )
    }

    private static func makeResult(
        fromGray8 pixels: [UInt8],
        srcWidth: Int,
        srcHeight: Int,
        targetWidth: Int,
        targetHeight: Int,
        instanceCount: Int
    ) throws -> SmartMatteResult {
        let finalPixels = try VisionMatteProvider.scaleGray8(
            pixels,
            srcWidth: srcWidth,
            srcHeight: srcHeight,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
        let stats = SmartMatteResult.measure(gray8: finalPixels)
        guard let cgImage = SmartMatteResult.makeGray8Image(
            pixels: finalPixels,
            width: targetWidth,
            height: targetHeight
        ) else {
            throw LuttyError.message("Could not build object matte image.")
        }
        return SmartMatteResult(
            image: cgImage,
            instanceCount: instanceCount,
            coverage: stats.coverage,
            isEmpty: stats.isEmpty
        )
    }
}
