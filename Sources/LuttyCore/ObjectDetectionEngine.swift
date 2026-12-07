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
    /// Lower Vision foreground-instance IoU threshold for sticky-stroke fallback: a sticky
    /// scribble often marks only part of an object, so its 25%-grown bounding box can overlap
    /// the whole-object Vision instance with lower IoU than a full detected box (`0.5`).
    package static let stickyMatchIoUThreshold = 0.3

    private static let stickyMaxPositivePrompts = 8
    private static let stickyMaxNegativePrompts = 4
    private static let stickyBoxGrowthFraction = 0.25
    private static let stickyMinimumBoxExtent = 0.02
    private static let stickyPointDedupeDistance = 0.01
    private static let stickyNegativeRingOffset = 0.03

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

    /// Vision-only fallback segmentation for sticky brush strokes (Plan 15 Stage 2).
    /// Derives the 25%-grown bounding box via `stickyPrompts(strokes:eraseStrokes:)` and returns
    /// the best-matching Vision foreground instance matte with box IoU `>= stickyMatchIoUThreshold`
    /// (`0.3`), or `SmartMatteResult.empty` when no instance matches or no finite positive stroke
    /// points are supplied. Deliberately does not run full-frame `detect()` or SAM (owned by
    /// `SmartMaskResolver`).
    package func segmentSticky(
        strokes: [StyleBrushStroke],
        eraseStrokes: [StyleBrushStroke],
        in image: CGImage
    ) throws -> SmartMatteResult {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else {
            throw LuttyError.message("Sticky object segmentation input image has zero dimensions.")
        }
        try Task.checkCancellation()
        guard let derived = Self.stickyPrompts(strokes: strokes, eraseStrokes: eraseStrokes),
              derived.box.isValid else {
            return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
        }

        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        let foregroundRequest = VNGenerateForegroundInstanceMaskRequest()
        if Self.performQuietly(foregroundRequest, on: handler),
           let observation = foregroundRequest.results?.first,
           let matched = try Self.bestMatchingInstanceMatte(
               in: observation,
               handler: handler,
               targetBox: derived.box,
               targetWidth: width,
               targetHeight: height,
               iouThreshold: Self.stickyMatchIoUThreshold
           ) {
            return matched
        }
        try Task.checkCancellation()

        return try SmartMatteResult.empty(width: width, height: height, instanceCount: 0)
    }

    // MARK: - Pure Geometry Helpers

    /// Pure, deterministic prompt derivation for Sticky Object strokes in normalized `[0, 1]^2`
    /// oriented source space (top-left origin, matching `SmartMaskPrompt` and `ObjectBox`).
    ///
    /// Rules:
    /// - Non-finite points (`NaN`, `±infinity`) are ignored; finite coordinates are clamped to `0...1`.
    ///   Returns `nil` when `strokes` contains no finite points.
    /// - `box` is the union bounding box of all finite positive stroke points grown by 25% of its
    ///   width/height on each side, clamped to `0...1`. Any zero-extent axis (e.g. single-point or
    ///   axis-aligned stroke) receives a minimum `0.02` extent around that coordinate so `box.isValid`
    ///   always holds.
    /// - Positives: up to 8 points sampled along positive stroke centrelines spread by combined arc
    ///   length (including first and last; points closer than `0.01` are deduplicated).
    /// - Negatives: up to 4 points — erase-stroke centreline samples first (arc-length spread, `0.01`
    ///   dedupe), then ring points at the 4 side midpoints of the grown box pushed `0.03` outward and
    ///   clamped to `0...1`, skipping any that land inside the un-grown positive stroke bounding box
    ///   or within `0.01` of an existing negative point.
    /// - Final prompt list is `[box] + positives + negatives`, hard-capped to
    ///   `SmartMaskPrompt.maximumTokens` (box = 2 tokens; trims negatives from the end first, then
    ///   positives from the end). Every returned prompt satisfies `isValid`.
    package static func stickyPrompts(
        strokes: [StyleBrushStroke],
        eraseStrokes: [StyleBrushStroke]
    ) -> (prompts: [SmartMaskPrompt], box: ObjectBox)? {
        let positivePolylines = sanitizedPolylines(from: strokes)
        guard !positivePolylines.isEmpty else { return nil }

        var rawMinX = Double.infinity
        var rawMinY = Double.infinity
        var rawMaxX = -Double.infinity
        var rawMaxY = -Double.infinity
        for polyline in positivePolylines {
            for point in polyline {
                if point.x < rawMinX { rawMinX = point.x }
                if point.y < rawMinY { rawMinY = point.y }
                if point.x > rawMaxX { rawMaxX = point.x }
                if point.y > rawMaxY { rawMaxY = point.y }
            }
        }
        guard rawMinX.isFinite, rawMinY.isFinite, rawMaxX.isFinite, rawMaxY.isFinite else {
            return nil
        }

        let grownX = grownRange(
            minValue: rawMinX,
            maxValue: rawMaxX,
            growthFraction: stickyBoxGrowthFraction,
            minimumSpan: stickyMinimumBoxExtent
        )
        let grownY = grownRange(
            minValue: rawMinY,
            maxValue: rawMaxY,
            growthFraction: stickyBoxGrowthFraction,
            minimumSpan: stickyMinimumBoxExtent
        )
        let grownBox = ObjectBox(
            x: grownX.min,
            y: grownY.min,
            width: min(1.0 - grownX.min, grownX.max - grownX.min),
            height: min(1.0 - grownY.min, grownY.max - grownY.min)
        )
        let boxPrompt = SmartMaskPrompt(
            kind: .box(x: grownBox.x, y: grownBox.y, width: grownBox.width, height: grownBox.height)
        )
        guard grownBox.isValid, boxPrompt.isValid else { return nil }

        let positivePoints = sampleCenterlinePoints(
            from: positivePolylines,
            maxCount: stickyMaxPositivePrompts,
            minDistance: stickyPointDedupeDistance
        )

        let erasePolylines = sanitizedPolylines(from: eraseStrokes)
        var negativePoints = sampleCenterlinePoints(
            from: erasePolylines,
            maxCount: stickyMaxNegativePrompts,
            minDistance: stickyPointDedupeDistance
        )

        if negativePoints.count < stickyMaxNegativePrompts {
            let midX = min(1.0, max(0.0, grownBox.x + grownBox.width * 0.5))
            let midY = min(1.0, max(0.0, grownBox.y + grownBox.height * 0.5))
            let ringCandidates: [(x: Double, y: Double)] = [
                (midX, max(0.0, grownBox.minY - stickyNegativeRingOffset)),
                (midX, min(1.0, grownBox.maxY + stickyNegativeRingOffset)),
                (max(0.0, grownBox.minX - stickyNegativeRingOffset), midY),
                (min(1.0, grownBox.maxX + stickyNegativeRingOffset), midY),
            ]
            for candidate in ringCandidates {
                guard negativePoints.count < stickyMaxNegativePrompts else { break }
                let insideRawBBox =
                    candidate.x >= rawMinX && candidate.x <= rawMaxX &&
                    candidate.y >= rawMinY && candidate.y <= rawMaxY
                guard !insideRawBBox else { continue }
                guard isFarEnough(candidate, from: negativePoints, minDistance: stickyPointDedupeDistance) else {
                    continue
                }
                negativePoints.append(candidate)
            }
        }

        var positivePrompts = positivePoints.compactMap { point -> SmartMaskPrompt? in
            let prompt = SmartMaskPrompt(kind: .point(x: point.x, y: point.y, positive: true))
            return prompt.isValid ? prompt : nil
        }
        var negativePrompts = negativePoints.compactMap { point -> SmartMaskPrompt? in
            let prompt = SmartMaskPrompt(kind: .point(x: point.x, y: point.y, positive: false))
            return prompt.isValid ? prompt : nil
        }

        // Hard-cap to SmartMaskPrompt.maximumTokens (box = 2 tokens): trim negatives first,
        // then positives from the end.
        let pointTokenBudget = max(0, SmartMaskPrompt.maximumTokens - boxPrompt.tokenCount)
        while positivePrompts.count + negativePrompts.count > pointTokenBudget {
            if !negativePrompts.isEmpty {
                negativePrompts.removeLast()
            } else if !positivePrompts.isEmpty {
                positivePrompts.removeLast()
            } else {
                break
            }
        }

        var prompts: [SmartMaskPrompt] = [boxPrompt]
        prompts.reserveCapacity(1 + positivePrompts.count + negativePrompts.count)
        prompts.append(contentsOf: positivePrompts)
        prompts.append(contentsOf: negativePrompts)
        return (prompts, grownBox)
    }

    private static func sanitizedPolylines(from strokes: [StyleBrushStroke]) -> [[(x: Double, y: Double)]] {
        strokes.compactMap { stroke in
            let finite: [(x: Double, y: Double)] = stroke.points.compactMap { point in
                guard point.x.isFinite, point.y.isFinite else { return nil }
                return (
                    x: min(1.0, max(0.0, point.x)),
                    y: min(1.0, max(0.0, point.y))
                )
            }
            return finite.isEmpty ? nil : finite
        }
    }

    private static func grownRange(
        minValue: Double,
        maxValue: Double,
        growthFraction: Double,
        minimumSpan: Double
    ) -> (min: Double, max: Double) {
        let span = max(0.0, maxValue - minValue)
        var lower: Double
        var upper: Double
        if span > 0 {
            let pad = span * growthFraction
            lower = minValue - pad
            upper = maxValue + pad
        } else {
            let half = minimumSpan * 0.5
            lower = minValue - half
            upper = minValue + half
        }
        lower = min(1.0, max(0.0, lower))
        upper = min(1.0, max(0.0, upper))
        if span == 0, upper - lower < minimumSpan {
            if lower <= 0.0 {
                lower = 0.0
                upper = min(1.0, minimumSpan)
            } else if upper >= 1.0 {
                upper = 1.0
                lower = max(0.0, 1.0 - minimumSpan)
            }
        }
        if upper <= lower {
            if lower >= 1.0 - minimumSpan {
                upper = 1.0
                lower = max(0.0, 1.0 - minimumSpan)
            } else {
                upper = min(1.0, lower + minimumSpan)
            }
        }
        return (lower, upper)
    }

    private static func sampleCenterlinePoints(
        from polylines: [[(x: Double, y: Double)]],
        maxCount: Int,
        minDistance: Double
    ) -> [(x: Double, y: Double)] {
        guard maxCount > 0, !polylines.isEmpty else { return [] }
        let lengths = polylines.map(polylineLength)
        let totalLength = lengths.reduce(0.0, +)

        if totalLength <= 0 {
            var distinct: [(x: Double, y: Double)] = []
            for polyline in polylines {
                guard let first = polyline.first else { continue }
                if isFarEnough(first, from: distinct, minDistance: minDistance) {
                    distinct.append(first)
                }
            }
            guard distinct.count > maxCount else { return distinct }
            guard maxCount > 1 else { return [distinct[0]] }
            var selected: [(x: Double, y: Double)] = []
            selected.reserveCapacity(maxCount)
            for i in 0..<maxCount {
                let idx = Int((Double(i) * Double(distinct.count - 1) / Double(maxCount - 1)).rounded())
                selected.append(distinct[idx])
            }
            return selected
        }

        let first = polylines[0][0]
        let last = polylines[polylines.count - 1][polylines[polylines.count - 1].count - 1]
        guard maxCount > 1 else { return [first] }

        let maxSpacingCount = max(2, Int(floor(totalLength / minDistance)) + 1)
        let sampleCount = min(maxCount, maxSpacingCount)
        let keepLast = hypot(last.x - first.x, last.y - first.y) >= minDistance

        var kept: [(x: Double, y: Double)] = [first]
        var reserved: [(x: Double, y: Double)] = keepLast ? [first, last] : [first]

        if sampleCount > 2 {
            for i in 1..<(sampleCount - 1) {
                let distance = totalLength * Double(i) / Double(sampleCount - 1)
                let candidate = point(
                    atArcLength: distance,
                    along: polylines,
                    lengths: lengths,
                    totalLength: totalLength
                )
                if isFarEnough(candidate, from: reserved, minDistance: minDistance) {
                    kept.append(candidate)
                    reserved.append(candidate)
                }
            }
        }

        if keepLast {
            kept.append(last)
        }
        return kept
    }

    private static func polylineLength(_ polyline: [(x: Double, y: Double)]) -> Double {
        guard polyline.count >= 2 else { return 0.0 }
        var total = 0.0
        for i in 1..<polyline.count {
            total += hypot(polyline[i].x - polyline[i - 1].x, polyline[i].y - polyline[i - 1].y)
        }
        return total
    }

    private static func point(
        atArcLength distance: Double,
        along polylines: [[(x: Double, y: Double)]],
        lengths: [Double],
        totalLength: Double
    ) -> (x: Double, y: Double) {
        if distance <= 0 {
            return polylines[0][0]
        }
        if distance >= totalLength {
            let lastPoly = polylines[polylines.count - 1]
            return lastPoly[lastPoly.count - 1]
        }
        var remaining = distance
        for i in 0..<polylines.count {
            let length = lengths[i]
            if length > 0 && remaining <= length {
                return point(atArcLength: remaining, alongPolyline: polylines[i])
            }
            remaining -= length
        }
        let lastPoly = polylines[polylines.count - 1]
        return lastPoly[lastPoly.count - 1]
    }

    private static func point(
        atArcLength distance: Double,
        alongPolyline polyline: [(x: Double, y: Double)]
    ) -> (x: Double, y: Double) {
        guard polyline.count >= 2, distance > 0 else {
            return polyline[0]
        }
        var remaining = distance
        for i in 1..<polyline.count {
            let start = polyline[i - 1]
            let end = polyline[i]
            let segLength = hypot(end.x - start.x, end.y - start.y)
            if segLength > 0 && remaining <= segLength {
                let t = remaining / segLength
                return (
                    x: start.x + (end.x - start.x) * t,
                    y: start.y + (end.y - start.y) * t
                )
            }
            remaining -= segLength
        }
        return polyline[polyline.count - 1]
    }

    private static func isFarEnough(
        _ candidate: (x: Double, y: Double),
        from existing: [(x: Double, y: Double)],
        minDistance: Double
    ) -> Bool {
        for other in existing {
            if hypot(candidate.x - other.x, candidate.y - other.y) < minDistance {
                return false
            }
        }
        return true
    }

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
        targetHeight: Int,
        iouThreshold: Double = matchIoUThreshold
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
            if overlap >= iouThreshold, overlap > bestIoU {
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
