import CoreImage
import Foundation
import Vision

public enum AutoFrameMode: String, CaseIterable, Sendable {
    case auto, level, frame, compose
}

public struct FrameSuggestion: Sendable {
    public var geometry: PictureGeometry
    public var rectangle: CGRect
    public var reason: String
}

/// Measures long, consistently signed luminance steps across the middle of the image.
/// Positions and slopes use Core Image's lower-left coordinate system.
private struct FrameLine {
    let horizontal: Bool
    let offset: Double
    let slope: Double
    let strength: Double

    func point(_ fraction: Double, size: CGSize) -> CGPoint {
        if horizontal {
            return CGPoint(x: fraction, y: offset + slope * (fraction - 0.5) * size.width / size.height)
        }
        return CGPoint(x: offset + slope * (fraction - 0.5) * size.height / size.width, y: fraction)
    }
}

private struct FramingSample {
    let width: Int
    let height: Int
    let luminance: [Int]

    init(image: CIImage, context: CIContext) {
        let sample = PreviewMedia.scaled(image, longEdge: 144)
        width = Int(sample.extent.width)
        height = Int(sample.extent.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(sample, toBitmap: &pixels, rowBytes: width * 4, bounds: sample.extent,
                       format: .RGBA8, colorSpace: GradeEngine.sRGB)
        var values = [Int]()
        values.reserveCapacity(width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = ((height - 1 - y) * width + x) * 4
                values.append((54 * Int(pixels[i]) + 183 * Int(pixels[i+1]) + 19 * Int(pixels[i+2])) / 256)
            }
        }
        luminance = values
    }

    func lines(horizontal: Bool) -> [FrameLine] {
        let across = horizontal ? width : height
        let depth = horizontal ? height : width
        var best: [FrameLine?] = [nil, nil]
        for degree in stride(from: -10, through: 10, by: 1) {
            if Task.isCancelled { return [] }
            let slope = tan(Double(degree) * .pi / 180)
            for offset in 2..<(depth - 2) {
                let fraction = Double(offset) / Double(depth)
                guard abs(fraction - 0.5) > 0.12 else { continue }
                var positive = 0, negative = 0, count = 0
                for u in stride(from: across / 4, to: across * 3 / 4, by: 2) {
                    let v = offset + Int((slope * Double(u - across / 2)).rounded())
                    guard v > 0, v < depth - 1 else { continue }
                    let index = horizontal ? v * width + u : u * width + v
                    let delta = luminance[index] - luminance[index - (horizontal ? width : 1)]
                    positive += min(64, max(0, delta))
                    negative += min(64, max(0, -delta))
                    count += 1
                }
                guard count >= across / 5 else { continue }
                let strength = Double(max(positive, negative)) / Double(count) - 0.08 * Double(abs(degree))
                let side = fraction < 0.5 ? 0 : 1
                if strength > max(20, best[side]?.strength ?? 0) {
                    best[side] = FrameLine(horizontal: horizontal, offset: fraction, slope: slope, strength: strength)
                }
            }
        }
        return best.compactMap { $0 }
    }

    /// Search for a modest trim which retains almost all detail and brings its centre near a third.
    func composition(aspect: Double, faces: [CGRect], current: CGRect) -> CGRect? {
        var mass = 0.0, momentX = 0.0, momentY = 0.0
        var points = [(CGPoint, Double)]()
        for y in stride(from: 1, to: height, by: 2) {
            for x in stride(from: 1, to: width, by: 2) {
                let i = y * width + x
                let detail = abs(luminance[i] - luminance[i-1]) + abs(luminance[i] - luminance[i-width])
                guard detail > 8 else { continue }
                let weight = Double(min(detail, 96))
                let p = CGPoint(x: (Double(x)+0.5)/Double(width), y: (Double(y)+0.5)/Double(height))
                points.append((p, weight))
                mass += weight
                momentX += p.x * weight
                momentY += p.y * weight
            }
        }
        guard points.count >= 8 else { return nil }
        let cx = momentX / mass, cy = momentY / mass
        func distance(_ p: Double) -> Double { min(abs(p-1/3), abs(p-0.5), abs(p-2/3)) }
        let ratio = aspect / (Double(width) / Double(height))
        func score(_ rect: CGRect) -> Double {
            guard faces.allSatisfy({ rect.contains($0) }) else { return -.infinity }
            let kept = points.reduce(0.0) { $0 + (rect.contains($1.0) ? $1.1 : 0) } / mass
            let placement = distance((cx - rect.minX) / rect.width) + distance((cy - rect.minY) / rect.height)
            return 4 * kept - placement + 0.12 * rect.width * rect.height
        }
        var bestScore = score(current)
        var best: CGRect?
        for scale in [1.0, 0.92, 0.84, 0.76] {
            let w = min(1, ratio) * scale, h = min(1, 1/ratio) * scale
            for i in 0...4 {
                for j in 0...4 {
                    let rect = CGRect(x: (1-w)*Double(i)/4, y: (1-h)*Double(j)/4, width: w, height: h)
                    let value = score(rect)
                    if value > bestScore + 0.012 {
                        best = rect
                        bestScore = value
                    }
                }
            }
        }
        return best
    }
}

public extension GradeEngine {
    func suggestFrame(for image: CIImage, grade: Grade, mode: AutoFrameMode = .auto) -> FrameSuggestion? {
        let source = PreviewMedia.scaled(image, longEdge: 320)
        guard min(source.extent.width, source.extent.height) >= 16 else { return nil }
        let old = grade.framing(in: source.extent)
        let corrected = old.applyLensCorrections(to: source, removeVignetting: grade.geometry.removeVignetting,
                                                 removeFringing: grade.geometry.removeFringing)
        let canvas = old.apply(to: corrected)
        let sample = FramingSample(image: canvas, context: context)
        guard min(sample.width, sample.height) >= 12 else { return nil }
        let lines = mode == .compose ? [] : (sample.lines(horizontal: true) + sample.lines(horizontal: false)).filter { line in
            [0.25, 0.5, 0.75].allSatisfy {
                let p = old.normalizedSourcePoint(for: line.point($0, size: old.canvas.size))
                return CGRect(x: 0.015, y: 0.015, width: 0.97, height: 0.97).contains(p)
            }
        }
        if Task.isCancelled { return nil }
        let facesRequest = VNDetectFaceRectanglesRequest()
        try? VNImageRequestHandler(ciImage: canvas).perform([facesRequest])
        let faces = (facesRequest.results ?? []).map { observation in
            let box = observation.boundingBox
            return box.insetBy(dx: -0.12 * box.width, dy: -0.18 * box.height).intersection(CropGeometry.full)
        }
        var geometry = grade.geometry
        var rect = CGRect(x: 0, y: 0, width: 1, height: 1)
        let reason: String
        if !lines.isEmpty {
            // Fit the visible geometry controls to the measured lines, keeping weakly constrained axes unchanged.
            let segments = lines.map { line in
                (line, [0.25, 0.75].map { old.normalizedSourcePoint(for: line.point($0, size: old.canvas.size)) })
            }
            func cost(_ trial: PictureGeometry) -> Double {
                let model = PictureFraming(source: source.extent, geometry: trial)
                return segments.reduce(0.0) { sum, segment in
                    let a = model.normalizedPoint(forSource: segment.1[0])
                    let b = model.normalizedPoint(forSource: segment.1[1])
                    let dx = (b.x-a.x)*model.canvas.width, dy = (b.y-a.y)*model.canvas.height
                    let deviation = (segment.0.horizontal ? dy : dx) / max(1, hypot(dx,dy))
                    return sum + deviation*deviation*segment.0.strength
                }
            }
            var fields: [WritableKeyPath<PictureGeometry, Double>] = [\.straighten]
            if mode != .level, lines.filter({ !$0.horizontal }).count == 2 { fields.append(\.vertical) }
            if mode != .level, lines.filter({ $0.horizontal }).count == 2 { fields.append(\.horizontal) }
            for step in [4.0, 2, 1, 0.5, 0.25] {
                for field in fields {
                    var best = cost(geometry)
                    let start = geometry
                    for delta in [-2.0, -1, 1, 2] {
                        var trial = start
                        trial[keyPath: field] += delta * step
                        let score = cost(trial)
                        if trial.isValid && score < best - 0.00001 { geometry = trial; best = score }
                    }
                }
            }
            let model = PictureFraming(source: source.extent, geometry: geometry)
            var x0 = 0.0, y0 = 0.0, x1 = 1.0, y1 = 1.0
            for (line, points) in segments {
                let coords = points.map { model.normalizedPoint(forSource: $0) }.map { line.horizontal ? $0.y : $0.x }
                let low = line.offset < 0.5
                let boundary = low ? coords.max()! + 0.003 : coords.min()! - 0.003
                if line.horizontal { if low { y0 = boundary } else { y1 = boundary } }
                else if low { x0 = boundary } else { x1 = boundary }
            }
            rect = CGRect(x: x0, y: y0, width: x1-x0, height: y1-y0)
            if mode == .level {
                guard geometry.straighten != grade.geometry.straighten else { return nil }
                rect = model.largest(aspect: grade.effectiveCropRatio ?? model.baseAspect)
                reason = "Levelled interior edges"
            } else {
                reason = lines.count == 4 ? "Internal frame" : "Aligned to interior edge"
            }
        } else {
            guard mode != .frame, mode != .level,
                  let proposal = sample.composition(aspect: grade.effectiveCropRatio ?? old.baseAspect, faces: faces,
                                                         current: grade.normalizedCrop(for: source.extent.size)) else { return nil }
            rect = proposal
            reason = "Composition"
        }
        let model = PictureFraming(source: source.extent, geometry: geometry)
        if let aspect = grade.effectiveCropRatio {
            let ratio = aspect * model.canvas.height / model.canvas.width
            let w = min(rect.width, rect.height * ratio), h = min(rect.height, rect.width / ratio)
            rect = CGRect(x: rect.midX-w/2, y: rect.midY-h/2, width: w, height: h)
        }
        rect = model.fit(rect)
        for face in faces {
            let corners = [CGPoint(x: face.minX, y: face.minY), CGPoint(x: face.maxX, y: face.minY),
                           CGPoint(x: face.minX, y: face.maxY), CGPoint(x: face.maxX, y: face.maxY)]
            guard corners.allSatisfy({ rect.contains(model.normalizedPoint(forSource: old.normalizedSourcePoint(for: $0))) }) else {
                return mode == .auto ? suggestFrame(for: image, grade: grade, mode: .compose) : nil
            }
        }
        let current = grade.normalizedCrop(for: source.extent.size)
        guard rect.width * rect.height >= 0.12, geometry != grade.geometry ||
            [rect.minX-current.minX, rect.minY-current.minY, rect.width-current.width, rect.height-current.height]
            .contains(where: { abs($0) > 0.008 }) else { return nil }
        return FrameSuggestion(geometry: geometry, rectangle: rect, reason: reason)
    }
}

public extension GradeEngine {
    func autoFramed(_ grade: Grade, source: URL, mode: AutoFrameMode = .auto) async throws -> Grade {
        guard let proposal = try await suggestFrame(for: source, grade: grade, mode: mode) else { return grade }
        var result = grade
        result.geometry = proposal.geometry
        result.cropRectangle = proposal.rectangle
        return result
    }

    /// For video, require agreement in at least four fifths of the sampled retained footage.
    func suggestFrame(for source: URL, grade: Grade, mode: AutoFrameMode = .auto) async throws -> FrameSuggestion? {
        guard Self.isVideo(source) else {
            let image = try openStill(source, preview: true, lensCorrection: grade.geometry.rawLensCorrection)
            return suggestFrame(for: image, grade: grade, mode: mode)
        }
        let info = try await Self.videoInfo(source)
        let sections = grade.timeline.segments(sourceDuration: info.duration).filter { !$0.isGap }
        let length = sections.reduce(0.0) { $0 + $1.sourceEnd - $1.sourceStart }
        guard length > 0 else { return nil }
        let scrubber = VideoScrubber(source: source, longEdge: 320, input: grade.input)
        var proposals = [FrameSuggestion]()
        var times = Set<Double>()
        for fraction in [0.1, 0.3, 0.5, 0.7, 0.9] {
            try Task.checkCancellation()
            var offset = length * fraction
            for section in sections {
                let duration = section.sourceEnd - section.sourceStart
                if offset >= duration { offset -= duration; continue }
                let frame = try await scrubber.frame(at: section.sourceStart + offset, precision: .exact)
                if times.insert(frame.time).inserted, let proposal = suggestFrame(for: frame.image, grade: grade, mode: mode) {
                    proposals.append(proposal)
                }
                break
            }
        }
        for candidate in proposals {
            let matches = proposals.filter { other in
                let a = candidate.rectangle, b = other.rectangle
                return candidate.reason == other.reason &&
                    abs(candidate.geometry.straighten - other.geometry.straighten) <= 1 &&
                    abs(candidate.geometry.horizontal - other.geometry.horizontal) <= 2 &&
                    abs(candidate.geometry.vertical - other.geometry.vertical) <= 2 &&
                    [a.minX-b.minX, a.minY-b.minY, a.maxX-b.maxX, a.maxY-b.maxY].allSatisfy { abs($0) < 0.025 }
            }
            if matches.count * 5 >= times.count * 4 { return candidate }
        }
        return nil
    }
}
