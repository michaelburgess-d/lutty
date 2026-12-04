import CoreImage
import Foundation
import Vision

public enum AutoFrameMode: String, CaseIterable, Sendable {
    case auto, level, frame, compose
}

public struct FrameSuggestion: Sendable {
    public enum Step: String, Sendable {
        case level, frame, compose
    }

    public var geometry: PictureGeometry
    public var rectangle: CGRect
    public var reason: String
    /// What the suggestion did, in the order it was done.
    public var steps: [Step] = []
}

/// The outcome of an Auto Frame analysis: a suggestion, or the reason there is none.
public struct FrameAdvice: Sendable {
    public var suggestion: FrameSuggestion?
    /// What the suggestion does, or why nothing is suggested.
    public var summary: String
    /// Size of the analysed frame. Only its proportions are meaningful.
    var sourceSize = CGSize.zero
}

/// What Vision reports about a frame, in coordinates normalized to it from the lower left.
/// Tests supply their own so results do not depend on the system's models.
struct FrameCues: Sendable {
    /// Counter-clockwise tilt of the scene in degrees. Nil when Vision reports none.
    var horizonTilt: Double?
    var faces: [CGRect] = []
    var people: [CGRect] = []
    /// Attention saliency, row 0 at the bottom. Empty when unavailable.
    var saliency: [Float] = []
    var saliencyWidth = 0
    var saliencyHeight = 0

    static let none = FrameCues()

    static func detect(in image: CIImage, mode: AutoFrameMode, context: CIContext) -> FrameCues {
        let horizon = VNDetectHorizonRequest()
        let faces = VNDetectFaceRectanglesRequest()
        let people = VNDetectHumanRectanglesRequest()
        people.upperBodyOnly = false
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        var requests: [VNRequest] = mode == .level ? [horizon, faces] : [faces, people]
        if mode == .auto { requests.append(horizon) }
        if mode == .auto || mode == .compose { requests.append(saliency) }
        try? VNImageRequestHandler(ciImage: image, options: [.ciContext: context]).perform(requests)
        var cues = FrameCues()
        // Vision reports the rotation that levels the picture, so the scene's tilt is its opposite.
        cues.horizonTilt = horizon.results?.first.map { -Double($0.angle) * 180 / .pi }
        cues.faces = (faces.results ?? []).map(\.boundingBox)
        cues.people = (people.results ?? []).map(\.boundingBox)
        if let buffer = saliency.results?.first?.pixelBuffer,
           CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float {
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
            if let base = CVPixelBufferGetBaseAddress(buffer), width > 0, height > 0 {
                let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
                var values = [Float](repeating: 0, count: width * height)
                for y in 0..<height {
                    let row = (base + y * rowBytes).assumingMemoryBound(to: Float32.self)
                    for x in 0..<width { values[(height - 1 - y) * width + x] = row[x] }
                }
                cues.saliency = values
                cues.saliencyWidth = width
                cues.saliencyHeight = height
            }
        }
        return cues
    }
}

/// One sample on an edge. `tilt` is the edge's counter-clockwise angle from its axis in degrees, and
/// `rising` its polarity. Positions are sample pixels from the frame centre, in Core Image's orientation.
private struct EdgePixel {
    var x: Float
    var y: Float
    var weight: Float
    var tilt: Float
    var rising: Bool
}

/// A straight edge near one side of the frame with nothing but a flat band beyond it.
private struct FrameLine {
    let horizontal: Bool
    /// True for the bottom or left side.
    let low: Bool
    let tilt: Double
    /// Signed distance of the line from the frame centre in sample pixels.
    let rho: Double
    let strength: Double
    /// Mean luma of the band beyond the line, 0...255.
    let band: Double
    /// True for a black, level bar that can be trusted as a border with no other side to confirm it.
    let standsAlone: Bool

    /// A point on the line, normalized to the measured canvas, at a fraction of the way along it.
    func point(_ fraction: Double, width: Int, height: Int) -> CGPoint {
        let s = sin(tilt * .pi / 180), c = cos(tilt * .pi / 180)
        let w = Double(width), h = Double(height)
        if horizontal {
            let x = (fraction - 0.5) * w
            return CGPoint(x: fraction, y: ((rho + x * s) / c + h / 2) / h)
        }
        let y = (fraction - 0.5) * h
        return CGPoint(x: ((rho - y * s) / c + w / 2) / w, y: fraction)
    }
}

/// How well the edges of one orientation agree on a tilt.
private struct LevelEvidence {
    var tilt = 0.0
    /// Energy at the best tilt over the typical energy away from it.
    var ratio = 0.0
    /// Share of the strongest line's length that carries an edge of one polarity.
    var support = 0.0
    var atLimit = true

    var quality: Double { atLimit ? 0 : max(0, ratio - 1) * support }
}

/// All edges of one orientation, and the projections that find straight lines among them.
private struct EdgeField {
    static let range = 20.0
    static let step = 0.5
    static let gate: Float = 10

    let pixels: [EdgePixel]
    let horizontal: Bool
    let width: Int
    let height: Int
    let radius: Int
    let bins: Int

    init(pixels: [EdgePixel], horizontal: Bool, width: Int, height: Int) {
        // Ordered by tilt, so the edges that can lie on a line of one tilt are a single run.
        self.pixels = pixels.sorted { $0.tilt < $1.tilt }
        self.horizontal = horizontal
        self.width = width
        self.height = height
        radius = Int(hypot(Double(width), Double(height)) / 2) + 3
        bins = 2 * radius + 1
    }

    /// The run of edges whose own tilt is within the gate of a line's tilt.
    private func run(near tilt: Float) -> Range<Int> {
        func firstIndex(notBelow value: Float) -> Int {
            var low = 0, high = pixels.count
            while low < high {
                let middle = (low + high) / 2
                if pixels[middle].tilt < value { low = middle + 1 } else { high = middle }
            }
            return low
        }
        let start = firstIndex(notBelow: tilt - Self.gate)
        return start..<max(start, firstIndex(notBelow: (tilt + Self.gate).nextUp))
    }

    /// Frame length along the lines, and across them.
    private var along: Int { horizontal ? width : height }
    private var depth: Int { horizontal ? height : width }

    /// Sums edge weight on every line of one tilt: falling edges in the first half of `profile`, rising in the second.
    func project(tilt: Double, into profile: inout [Float]) {
        let s = Float(sin(tilt * .pi / 180)), c = Float(cos(tilt * .pi / 180)), t = Float(tilt)
        let offset = Float(radius), bins = bins, horizontal = horizontal
        profile.withUnsafeMutableBufferPointer { profile in
            for index in profile.indices { profile[index] = 0 }
            let run = run(near: t)
            pixels.withUnsafeBufferPointer { pixels in
                for index in run {
                    let pixel = pixels[index]
                    let rho = horizontal ? (pixel.y * c - pixel.x * s) : (pixel.x * c + pixel.y * s)
                    profile[Int((rho + offset).rounded()) + (pixel.rising ? bins : 0)] += pixel.weight
                }
            }
        }
    }

    private static func smoothed(_ profile: [Float], _ index: Int) -> Float {
        (profile[index - 1] + 2 * profile[index] + profile[index + 1]) / 4
    }

    /// Lines that share a tilt pile their weight into few bins, so squared bins peak at the tilt most edges agree on.
    private func energy(_ profile: [Float]) -> Double {
        var sum = 0.0
        for half in 0..<2 {
            for index in (half * bins + 1)..<(half * bins + bins - 1) {
                let value = Double(Self.smoothed(profile, index))
                sum += value * value
            }
        }
        return sum
    }

    /// The share of a line inside the frame that carries an edge of its polarity, over its whole length
    /// and over its middle half, with the line's measured distance from the centre.
    func coverage(tilt: Double, rho: Double, rising: Bool) -> (whole: Double, middle: Double, rho: Double) {
        let s = Float(sin(tilt * .pi / 180)), c = Float(cos(tilt * .pi / 180)), t = Float(tilt), target = Float(rho)
        var covered = [Bool](repeating: false, count: bins)
        var weight = 0.0, moment = 0.0
        for pixel in pixels[run(near: t)] where pixel.rising == rising {
            let distance = horizontal ? (pixel.y * c - pixel.x * s) : (pixel.x * c + pixel.y * s)
            guard abs(distance - target) <= 1.25 else { continue }
            let position = horizontal ? (pixel.x * c + pixel.y * s) : (pixel.y * c - pixel.x * s)
            covered[Int((position + Float(radius)).rounded())] = true
            weight += Double(pixel.weight)
            moment += Double(pixel.weight * distance)
        }
        var chord = [Bool]()
        chord.reserveCapacity(bins)
        for index in -radius...radius {
            let a = Float(index)
            let x = horizontal ? (a * c - target * s) : (target * c - a * s)
            let y = horizontal ? (a * s + target * c) : (target * s + a * c)
            // Edges are not measured in the outermost two pixels.
            if abs(x) <= Float(width) / 2 - 2, abs(y) <= Float(height) / 2 - 2 { chord.append(covered[index + radius]) }
        }
        // A line that only clips a corner is no reference for the whole picture.
        guard chord.count * 2 >= along else { return (0, 0, rho) }
        let middle = chord[(chord.count / 4)..<(chord.count * 3 / 4)]
        return (Double(chord.filter { $0 }.count) / Double(chord.count),
                Double(middle.filter { $0 }.count) / Double(max(1, middle.count)),
                weight > 0 ? moment / weight : rho)
    }

    /// The tilt most edges agree on, and up to three candidate lines on each side of the frame.
    func scan(findBorders: Bool) -> (level: LevelEvidence, low: [(tilt: Double, rho: Double, rising: Bool)],
                                     high: [(tilt: Double, rho: Double, rising: Bool)]) {
        var level = LevelEvidence()
        guard pixels.count >= 24 else { return (level, [], []) }
        var profile = [Float](repeating: 0, count: 2 * bins)
        let count = Int(2 * Self.range / Self.step) + 1
        let tilts = (0..<count).map { -Self.range + Double($0) * Self.step }
        var energies = [Double]()
        var strongest = [Float](repeating: 0, count: 2 * bins)
        var strongestTilt = [Double](repeating: 0, count: 2 * bins)
        for tilt in tilts {
            if Task.isCancelled { return (level, [], []) }
            project(tilt: tilt, into: &profile)
            energies.append(energy(profile))
            guard findBorders, abs(tilt) <= 15 else { continue }
            for half in 0..<2 {
                for index in (half * bins + 1)..<(half * bins + bins - 1) {
                    let value = Self.smoothed(profile, index)
                    if value > strongest[index] {
                        strongest[index] = value
                        strongestTilt[index] = tilt
                    }
                }
            }
        }
        if let best = energies.indices.max(by: { energies[$0] < energies[$1] }), energies[best] > 0 {
            level.atLimit = best <= 1 || best >= count - 2
            var peak = tilts[best], peakEnergy = energies[best]
            var fine = [(tilt: Double, energy: Double)]()
            for index in -14...14 {
                let tilt = tilts[best] + Double(index) * 0.05
                project(tilt: tilt, into: &profile)
                let value = energy(profile)
                fine.append((tilt, value))
                if value > peakEnergy { (peak, peakEnergy) = (tilt, value) }
            }
            // The centroid of the top of the peak is steadier than its single highest sample.
            let floor = peakEnergy * 0.8
            var mass = 0.0, moment = 0.0
            for sample in fine where sample.energy > floor && abs(sample.tilt - peak) <= 0.35 {
                mass += sample.energy - floor
                moment += (sample.energy - floor) * sample.tilt
            }
            level.tilt = mass > 0 ? moment / mass : peak
            let away = energies.indices.filter { abs(tilts[$0] - tilts[best]) >= 2.5 }.map { energies[$0] }.sorted()
            level.ratio = peakEnergy / max(away.isEmpty ? peakEnergy : away[away.count / 2], 1e-9)
            project(tilt: level.tilt, into: &profile)
            var line = 1
            for half in 0..<2 {
                for index in (half * bins + 1)..<(half * bins + bins - 1)
                where Self.smoothed(profile, index) > Self.smoothed(profile, line) { line = index }
            }
            let rising = line >= bins
            level.support = coverage(tilt: level.tilt, rho: Double((rising ? line - bins : line) - radius), rising: rising).whole
        }
        guard findBorders else { return (level, [], []) }
        // Lines in the outer 45% of the frame on each side, strongest first.
        func candidates(low: Bool) -> [(tilt: Double, rho: Double, rising: Bool)] {
            let reach = Int((0.05 * Double(depth)).rounded()), edge = depth / 2
            let range = low ? (radius - edge)...(radius - reach) : (radius + reach)...(radius + edge)
            var picks = [Int]()
            let order = (0..<2).flatMap { half in range.map { $0 + half * bins } }
                .filter { $0 % bins >= 1 && $0 % bins < bins - 1 && strongest[$0] >= 6 }
                .sorted { strongest[$0] > strongest[$1] }
            for index in order where picks.count < 3 {
                if picks.allSatisfy({ abs($0 % bins - index % bins) >= 4 }) { picks.append(index) }
            }
            return picks.map { (strongestTilt[$0], Double($0 % bins - radius), $0 >= bins) }
        }
        return (level, candidates(low: true), candidates(low: false))
    }

    /// Sharpens a candidate line's tilt and distance.
    func refined(_ line: (tilt: Double, rho: Double, rising: Bool)) -> (tilt: Double, rho: Double, rising: Bool) {
        var profile = [Float](repeating: 0, count: 2 * bins)
        var best = line, bestValue: Float = 0
        let centre = Int(line.rho.rounded()) + radius + (line.rising ? bins : 0)
        for index in -10...10 {
            let tilt = line.tilt + Double(index) * 0.05
            project(tilt: tilt, into: &profile)
            for bin in (centre - 2)...(centre + 2) where bin % bins >= 1 && bin % bins < bins - 1 {
                let value = Self.smoothed(profile, bin)
                if value > bestValue {
                    bestValue = value
                    best = (tilt, Double(bin % bins - radius), line.rising)
                }
            }
        }
        return best
    }
}

/// A small luma copy of the canvas, with the measurements Auto Frame takes from it.
private struct FramingSample {
    let width: Int
    let height: Int
    /// Rec. 709 luma of sRGB-encoded pixels, 0...255. Row 0 is the bottom row.
    let luma: [Float]
    /// False where the canvas holds no picture, as in the corners left by a perspective correction.
    let valid: [Bool]
    let hasGaps: Bool

    init?(image: CIImage, context: CIContext) {
        let sample = PreviewMedia.scaled(image, longEdge: 256)
        let width = Int(sample.extent.width), height = Int(sample.extent.height)
        guard min(width, height) >= 12 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(sample, toBitmap: &pixels, rowBytes: width * 4, bounds: sample.extent,
                       format: .RGBA8, colorSpace: GradeEngine.sRGB)
        var luma = [Float](repeating: 0, count: width * height)
        var valid = [Bool](repeating: true, count: width * height)
        var gaps = false
        for y in 0..<height {
            for x in 0..<width {
                let source = ((height - 1 - y) * width + x) * 4
                luma[y * width + x] = 0.2126 * Float(pixels[source]) + 0.7152 * Float(pixels[source + 1])
                    + 0.0722 * Float(pixels[source + 2])
                // Resampling can dip the alpha of a solid picture at a hard edge, so only clearly empty pixels count.
                if pixels[source + 3] < 128 {
                    valid[y * width + x] = false
                    gaps = true
                }
            }
        }
        self.width = width
        self.height = height
        self.luma = luma
        self.valid = valid
        hasGaps = gaps
    }

    /// Flat footage such as an undeveloped log frame is stretched so its edges register like any other picture's.
    private var contrastGain: Float {
        var histogram = [Int](repeating: 0, count: 256)
        var total = 0
        for index in luma.indices where valid[index] {
            histogram[min(255, max(0, Int(luma[index])))] += 1
            total += 1
        }
        guard total > 0 else { return 1 }
        var low = 0, high = 255, seen = 0
        for value in 0..<256 {
            seen += histogram[value]
            if seen * 50 >= total { low = value; break }
        }
        seen = 0
        for value in stride(from: 255, through: 0, by: -1) {
            seen += histogram[value]
            if seen * 50 >= total { high = value; break }
        }
        return min(4, max(1, 150 / Float(max(1, high - low))))
    }

    func edges() -> (horizontal: EdgeField, vertical: EdgeField) {
        var horizontal = [EdgePixel](), vertical = [EdgePixel]()
        let centreX = Float(width - 1) / 2, centreY = Float(height - 1) / 2
        let gain = contrastGain / 4, limit = Float(EdgeField.range) + EdgeField.gate
        luma.withUnsafeBufferPointer { p in
            for y in 2..<(height - 2) {
                for x in 2..<(width - 2) {
                    let i = y * width + x
                    if hasGaps {
                        // Skip the rim of the picture, which is an edge of the canvas and not of the scene.
                        var whole = true
                        for dy in -2...2 { for dx in -2...2 where !valid[i + dy * width + dx] { whole = false } }
                        if !whole { continue }
                    }
                    let gx = (p[i + 1 - width] + 2 * p[i + 1] + p[i + 1 + width]
                        - p[i - 1 - width] - 2 * p[i - 1] - p[i - 1 + width]) * gain
                    let gy = (p[i + width - 1] + 2 * p[i + width] + p[i + width + 1]
                        - p[i - width - 1] - 2 * p[i - width] - p[i - width + 1]) * gain
                    let magnitude = (gx * gx + gy * gy).squareRoot()
                    guard magnitude >= 4 else { continue }
                    let weight = min(magnitude, 48)
                    if abs(gy) > abs(gx) {
                        let tilt = atan(-gx / gy) * 180 / .pi
                        if abs(tilt) <= limit {
                            horizontal.append(EdgePixel(x: Float(x) - centreX, y: Float(y) - centreY, weight: weight,
                                                        tilt: tilt, rising: gy > 0))
                        }
                    } else {
                        let tilt = atan(gy / gx) * 180 / .pi
                        if abs(tilt) <= limit {
                            vertical.append(EdgePixel(x: Float(x) - centreX, y: Float(y) - centreY, weight: weight,
                                                      tilt: tilt, rising: gx > 0))
                        }
                    }
                }
            }
        }
        return (EdgeField(pixels: horizontal, horizontal: true, width: width, height: height),
                EdgeField(pixels: vertical, horizontal: false, width: width, height: height))
    }

    /// Luma beyond a line, toward the nearer side of the frame, and in the strip just inside it.
    private func band(horizontal: Bool, tilt: Double, rho: Double, low: Bool)
        -> (share: Double, mean: Double, deviation: Double, inner: Double, whole: Bool) {
        let s = Float(sin(tilt * .pi / 180)), c = Float(cos(tilt * .pi / 180)), target = Float(rho)
        let centreX = Float(width - 1) / 2, centreY = Float(height - 1) / 2
        var count = 0.0, sum = 0.0, squares = 0.0, innerCount = 0.0, innerSum = 0.0
        var whole = true
        for y in 0..<height {
            for x in 0..<width {
                let px = Float(x) - centreX, py = Float(y) - centreY
                var distance = (horizontal ? (py * c - px * s) : (px * c + py * s)) - target
                if low { distance = -distance }
                let value = Double(luma[y * width + x])
                if distance > 1.5 {
                    if !valid[y * width + x] { whole = false }
                    count += 1
                    sum += value
                    squares += value * value
                } else if distance < -1.5, distance >= -6 {
                    innerCount += 1
                    innerSum += value
                }
            }
        }
        guard count > 0, innerCount > 0 else { return (0, 0, .infinity, 0, false) }
        let mean = sum / count
        return (count / Double(width * height), mean, max(0, squares / count - mean * mean).squareRoot(),
                innerSum / innerCount, whole)
    }

    /// Letterbox bars, scan margins, mats and frames: straight edges with a flat band between them and the frame's side.
    func borders(horizontal: EdgeField, vertical: EdgeField,
                 candidates: (bottom: [(tilt: Double, rho: Double, rising: Bool)], top: [(tilt: Double, rho: Double, rising: Bool)],
                              left: [(tilt: Double, rho: Double, rising: Bool)], right: [(tilt: Double, rho: Double, rising: Bool)]))
        -> [FrameLine] {
        var found = [FrameLine]()
        for (field, low, lines) in [(horizontal, true, candidates.bottom), (horizontal, false, candidates.top),
                                    (vertical, true, candidates.left), (vertical, false, candidates.right)] {
            var best: FrameLine?
            for candidate in lines {
                if Task.isCancelled { return [] }
                guard field.coverage(tilt: candidate.tilt, rho: candidate.rho, rising: candidate.rising).middle >= 0.6 else { continue }
                let line = field.refined(candidate)
                let cover = field.coverage(tilt: line.tilt, rho: line.rho, rising: line.rising)
                guard cover.middle >= 0.85, cover.whole >= 0.5, abs(line.tilt) <= 15 else { continue }
                let beyond = band(horizontal: field.horizontal, tilt: line.tilt, rho: cover.rho, low: low)
                // A border is uniform right out to the side of the frame, and the picture starts with a clear step.
                guard beyond.whole, beyond.share >= 0.008, beyond.deviation <= 4, abs(beyond.inner - beyond.mean) >= 8 else { continue }
                // Everything beyond a border is flat, so the innermost one bounds the picture.
                if best == nil || abs(cover.rho) < abs(best!.rho) {
                    let step = abs(beyond.inner - beyond.mean)
                    best = FrameLine(horizontal: field.horizontal, low: low, tilt: line.tilt, rho: cover.rho,
                                     strength: step, band: beyond.mean,
                                     standsAlone: beyond.mean <= 16 && beyond.deviation <= 2.5 && beyond.share >= 0.02
                                         && step >= 20 && cover.whole >= 0.9 && abs(line.tilt) <= 0.3)
                }
            }
            if let best { found.append(best) }
        }
        // One flat side on its own is as likely to be a clear sky, a wall or a post as a border,
        // unless it is a black bar lying square to the frame. Two or more sides of one tone confirm each other.
        let alone = found.filter(\.standsAlone)
        guard found.count >= 2 else { return alone }
        let tones = found.map(\.band).sorted()
        let typical = tones[tones.count / 2]
        let alike = found.filter { abs($0.band - typical) <= 24 }
        return alike.count >= 2 ? found.filter { abs($0.band - typical) <= 24 || $0.standsAlone } : alone
    }

    /// Points of visible detail, used to weigh a crop when there is no saliency map.
    func detail() -> [(point: CGPoint, weight: Double)] {
        var points = [(CGPoint, Double)]()
        for y in stride(from: 1, to: height, by: 2) {
            for x in stride(from: 1, to: width, by: 2) {
                let i = y * width + x
                guard valid[i], valid[i - 1], valid[i - width] else { continue }
                let detail = Double(abs(luma[i] - luma[i - 1]) + abs(luma[i] - luma[i - width]))
                guard detail > 8 else { continue }
                points.append((CGPoint(x: (Double(x) + 0.5) / Double(width), y: (Double(y) + 0.5) / Double(height)),
                               min(detail, 96)))
            }
        }
        return points
    }
}

/// The straightening a frame calls for, from its measured lines and Vision's horizon.
private struct LevelFinding {
    enum Reference {
        case horizontal, vertical, both
    }

    var tilt: Double
    var reference: Reference

    /// Measured lines give the angle. Vision's horizon, which is less exact but knows which way is up, confirms it.
    /// Without Vision's agreement a line has to be long and clean, and longer and cleaner the larger its tilt.
    static func find(horizontal h: LevelEvidence, vertical v: LevelEvidence, vision: Double?) -> LevelFinding? {
        func usable(_ evidence: LevelEvidence) -> Bool { !evidence.atLimit && abs(evidence.tilt) <= 15 && evidence.support > 0 }
        func weight(_ evidence: LevelEvidence) -> Double { max(evidence.quality, 1e-6) }
        func blend() -> Double { (h.tilt * weight(h) + v.tilt * weight(v)) / (weight(h) + weight(v)) }
        let both = usable(h) && usable(v) && h.ratio >= 2.5 && v.ratio >= 2.5 && h.support >= 0.5 && v.support >= 0.5
            && abs(h.tilt - v.tilt) <= 0.6
        if let vision {
            let tolerance = 1.25 + 0.08 * abs(vision)
            let hAgrees = usable(h) && h.quality >= 0.6 && abs(h.tilt - vision) <= tolerance
            let vAgrees = usable(v) && v.quality >= 0.6 && abs(v.tilt - vision) <= tolerance
            if hAgrees && vAgrees { return LevelFinding(tilt: blend(), reference: .both) }
            if hAgrees { return LevelFinding(tilt: h.tilt, reference: .horizontal) }
            if vAgrees { return LevelFinding(tilt: v.tilt, reference: .vertical) }
            // Walls and frames that agree with each other outvote a horizon Vision may have guessed from the content.
            return both && h.quality >= 1.5 && v.quality >= 1.5 ? LevelFinding(tilt: blend(), reference: .both) : nil
        }
        if both { return LevelFinding(tilt: blend(), reference: .both) }
        func strong(_ evidence: LevelEvidence) -> Bool {
            guard usable(evidence) else { return false }
            let size = abs(evidence.tilt)
            if size <= 1.5 { return evidence.ratio >= 2.5 && evidence.support >= 0.6 }
            if size <= 8 { return evidence.ratio >= 5 && evidence.support >= 0.85 }
            return evidence.ratio >= 8 && evidence.support >= 0.9
        }
        switch (strong(h), strong(v)) {
        case (true, true):
            return h.quality >= v.quality ? LevelFinding(tilt: h.tilt, reference: .horizontal)
                : LevelFinding(tilt: v.tilt, reference: .vertical)
        case (true, false): return LevelFinding(tilt: h.tilt, reference: .horizontal)
        case (false, true): return LevelFinding(tilt: v.tilt, reference: .vertical)
        case (false, false): return nil
        }
    }
}

private func degrees(_ value: Double) -> String {
    String(format: "%.1f°", abs(value))
}

private func corners(_ rect: CGRect) -> [CGPoint] {
    [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
     CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
}

/// Tries smaller crops of one shape and returns the one that best keeps the picture's weight and sets its
/// focus near the centre or a third, when it beats the current crop by `margin`. Rectangles are normalized
/// to the model's canvas. Heads must stay inside.
private func composedCrop(points: [(point: CGPoint, weight: Double)], heads: [CGRect], focus: CGPoint?, eyes: Bool,
                          model: PictureFraming, aspect: Double, current: CGRect, scales: [Double],
                          areaWeight: Double, margin: Double) -> CGRect? {
    let mass = points.reduce(0.0) { $0 + $1.weight }
    guard mass > 0 else { return nil }
    let centre = focus ?? CGPoint(x: points.reduce(0.0) { $0 + $1.point.x * $1.weight } / mass,
                                  y: points.reduce(0.0) { $0 + $1.point.y * $1.weight } / mass)
    func third(_ p: Double) -> Double { min(abs(p - 1.0 / 3), abs(p - 0.5), abs(p - 2.0 / 3)) }
    func score(_ rect: CGRect) -> Double {
        guard heads.allSatisfy({ rect.insetBy(dx: -1e-6, dy: -1e-6).contains($0) }) else { return -.infinity }
        var kept = 0.0
        for (point, weight) in points where rect.contains(point) { kept += weight }
        kept /= mass
        let x = (centre.x - rect.minX) / rect.width, y = (centre.y - rect.minY) / rect.height
        // Eyes sit best on the upper third. Anything else may rest on either third or the middle.
        let placement = third(x) + (eyes ? abs(y - 0.64) : third(y))
        // Picture given up has to be paid for by a clearly better placement.
        return 4 * kept - placement + areaWeight * rect.width * rect.height
    }
    let largest = model.largest(aspect: aspect)
    var bestScore = score(current) + margin
    var best: CGRect?
    for scale in scales {
        let w = largest.width * scale, h = largest.height * scale
        for i in 0...8 {
            for j in 0...8 {
                let rect = CGRect(x: (1 - w) * Double(i) / 8, y: (1 - h) * Double(j) / 8, width: w, height: h)
                guard model.isRectilinear || model.contains(rect, tolerance: -1) else { continue }
                let value = score(rect)
                if value > bestScore {
                    best = rect
                    bestScore = value
                }
            }
        }
    }
    return best
}

public extension GradeEngine {
    func suggestFrame(for image: CIImage, grade: Grade, mode: AutoFrameMode = .auto) -> FrameSuggestion? {
        frameAdvice(for: image, grade: grade, mode: mode).suggestion
    }

    /// Looks for a border to trim, a tilt to level and a subject to compose around, and says what it found.
    func frameAdvice(for image: CIImage, grade: Grade, mode: AutoFrameMode = .auto) -> FrameAdvice {
        frameAdvice(for: image, grade: grade, mode: mode, cues: nil)
    }

    internal func frameAdvice(for image: CIImage, grade: Grade, mode: AutoFrameMode, cues supplied: FrameCues?) -> FrameAdvice {
        let source = PreviewMedia.scaled(image, longEdge: 512)
        var advice = FrameAdvice(suggestion: nil, summary: "This picture is too small to frame.", sourceSize: source.extent.size)
        guard !source.extent.isInfinite, min(source.extent.width, source.extent.height) >= 16 else { return advice }

        // Measure the picture as it has been turned, flipped, stretched and corrected, before any straightening,
        // so a measured tilt is the whole of the straightening it needs.
        let current = grade.geometry.normalized
        var base = current
        base.straighten = 0
        let measured = PictureFraming(source: source.extent, geometry: base)
        let corrected = measured.applyLensCorrections(to: source, removeVignetting: base.removeVignetting,
                                                      removeFringing: base.removeFringing)
        let canvas = measured.apply(to: corrected).cropped(to: measured.canvas)
            .composited(over: CIImage(color: .clear).cropped(to: measured.canvas))
        guard let sample = FramingSample(image: canvas, context: context) else { return advice }
        let cues = supplied ?? FrameCues.detect(in: canvas, mode: mode, context: context)
        advice.summary = ""
        if Task.isCancelled { return advice }

        let lockedAspect = grade.effectiveCropRatio
        let before = grade.framing(in: source.extent)
        let currentCrop = grade.normalizedCrop(in: before)
        /// A point of the measured canvas on the canvas of another geometry.
        func moved(_ point: CGPoint, to model: PictureFraming) -> CGPoint {
            model.normalizedPoint(forSource: measured.normalizedSourcePoint(for: point))
        }
        func moved(_ rect: CGRect, to model: PictureFraming) -> CGRect {
            let points = corners(rect).map { moved($0, to: model) }
            let xs = points.map(\.x), ys = points.map(\.y)
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
                .intersection(CropGeometry.full)
        }
        // A face box runs from brow to chin, so the head reaches well above it.
        let heads = cues.faces.map { face in
            CGRect(x: face.minX - 0.15 * face.width, y: face.minY - 0.15 * face.height,
                   width: 1.3 * face.width, height: 1.6 * face.height).intersection(CropGeometry.full)
        } + cues.people.filter { person in !cues.faces.contains { person.intersects($0) } }.map { person in
            // Someone facing away still has a head: the top of their figure.
            CGRect(x: person.minX + 0.2 * person.width, y: person.maxY - 0.22 * person.height,
                   width: 0.6 * person.width, height: 0.22 * person.height).intersection(CropGeometry.full)
        }

        var geometry = current
        var rect: CGRect?
        var steps = [FrameSuggestion.Step]()
        var reasons = [String]()
        var declined = [String]()
        let edges = sample.edges()
        let wantsFrame = mode == .auto || mode == .frame
        let across = edges.horizontal.scan(findBorders: wantsFrame)
        let down = edges.vertical.scan(findBorders: wantsFrame)
        if Task.isCancelled { return advice }
        if ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_DEBUG"] != nil { // DEBUGPROBE
            func f(_ e: LevelEvidence) -> String { String(format: "t=%+.2f r=%.1f sup=%.2f%@", e.tilt, e.ratio, e.support, e.atLimit ? " L" : "") } // DEBUGPROBE
            print("  [\(mode)] H[\(f(across.level))] V[\(f(down.level))] vision=\(cues.horizonTilt.map { String(format: "%+.2f", $0) } ?? "nil") n=\(edges.horizontal.pixels.count)/\(edges.vertical.pixels.count) \(sample.width)x\(sample.height)") // DEBUGPROBE
            var rows = [Int: (Int, Int, Float)]() // DEBUGPROBE
            for pixel in edges.horizontal.pixels where abs(pixel.tilt) < 3 { let k = Int(pixel.y.rounded()); let o = rows[k] ?? (0, 0, 0); rows[k] = (o.0 + (pixel.rising ? 1 : 0), o.1 + (pixel.rising ? 0 : 1), o.2 + pixel.weight) } // DEBUGPROBE
            print("   rows:", rows.sorted { $0.value.2 > $1.value.2 }.prefix(4).map { "y=\($0.key) up=\($0.value.0) down=\($0.value.1) w=\(Int($0.value.2))" }) // DEBUGPROBE
            let c0 = edges.horizontal.coverage(tilt: across.level.tilt, rho: Double(rows.max { $0.value.2 < $1.value.2 }?.key ?? 0), rising: true) // DEBUGPROBE
            print("   coverage at top row rising:", c0) // DEBUGPROBE
            print("   column:", (40..<60).map { Int(sample.luma[$0 * sample.width + sample.width / 2]) }, "gaps", sample.hasGaps) // DEBUGPROBE
            print("   alpha rows 46-49:", (46..<50).map { y in (0..<4).map { x in "\(sample.luma[y * sample.width + x * 60])" } }) // DEBUGPROBE
            print("   invalid:", sample.valid.filter { !$0 }.count, "rows", Set(sample.valid.indices.filter { !sample.valid[$0] }.map { $0 / sample.width }).sorted().prefix(12)) // DEBUGPROBE
            print("   near:", edges.horizontal.pixels.filter { abs($0.x) < 1 && $0.y > -45 && $0.y < -30 }.map { "y=\($0.y) w=\($0.weight) t=\($0.tilt)" }) // DEBUGPROBE
            if let dump = ProcessInfo.processInfo.environment["LUTTY_AUTOFRAME_DUMP"] { // DEBUGPROBE
                var data = Data("P5\n\(sample.width) \(sample.height)\n255\n".utf8) // DEBUGPROBE
                for y in stride(from: sample.height - 1, through: 0, by: -1) { for x in 0..<sample.width { data.append(UInt8(max(0, min(255, sample.luma[y * sample.width + x])))) } } // DEBUGPROBE
                try? data.write(to: URL(fileURLWithPath: dump)) // DEBUGPROBE
            } // DEBUGPROBE
        } // DEBUGPROBE

        // 1. A border or frame inside the picture decides both the straightening and the crop.
        if wantsFrame {
            let lines = sample.borders(horizontal: edges.horizontal, vertical: edges.vertical,
                                       candidates: (across.low, across.high, down.low, down.high))
            if Task.isCancelled { return advice }
            if lines.isEmpty {
                // In a full pass this is the usual case and not worth reporting.
                if mode == .frame { declined.append("no border or frame inside the picture") }
            } else {
                let segments = lines.map { line in
                    (line, [0.25, 0.75].map { measured.normalizedSourcePoint(for: line.point($0, width: sample.width, height: sample.height)) })
                }
                func cost(_ trial: PictureGeometry) -> Double {
                    let model = PictureFraming(source: source.extent, geometry: trial)
                    return segments.reduce(0.0) { sum, segment in
                        let a = model.normalizedPoint(forSource: segment.1[0])
                        let b = model.normalizedPoint(forSource: segment.1[1])
                        let dx = (b.x - a.x) * model.canvas.width, dy = (b.y - a.y) * model.canvas.height
                        let deviation = (segment.0.horizontal ? dy : dx) / max(1, hypot(dx, dy))
                        return sum + deviation * deviation * segment.0.strength
                    }
                }
                // Fit the visible controls to the border. Perspective is only solved from two opposite sides that converge.
                func converging(_ horizontal: Bool) -> Bool {
                    let pair = lines.filter { $0.horizontal == horizontal }
                    return pair.count == 2 && abs(pair[0].tilt - pair[1].tilt) >= 0.5
                }
                var fields: [WritableKeyPath<PictureGeometry, Double>] = [\.straighten]
                if converging(false) { fields.append(\.vertical) }
                if converging(true) { fields.append(\.horizontal) }
                var fitted = base
                for step in [4.0, 2, 1, 0.5, 0.25, 0.1] {
                    for field in fields {
                        var best = cost(fitted)
                        let start = fitted
                        for delta in [-2.0, -1, 1, 2] {
                            var trial = start
                            trial[keyPath: field] += delta * step
                            let score = cost(trial)
                            if trial.isValid && score < best - 0.00001 { fitted = trial; best = score }
                        }
                    }
                }
                for field in fields { fitted[keyPath: field] = (fitted[keyPath: field] * 10).rounded() / 10 }
                if abs(fitted.straighten) < 0.15 { fitted.straighten = 0 }
                if fitted.hasPerspective, fitted.focalLength35 == nil { fitted.focalLength35 = current.focalLength35 }
                let model = PictureFraming(source: source.extent, geometry: fitted)
                var x0 = 0.0, y0 = 0.0, x1 = 1.0, y1 = 1.0
                for (line, points) in segments {
                    let coords = points.map { model.normalizedPoint(forSource: $0) }.map { line.horizontal ? $0.y : $0.x }
                    // Stay just inside the edge so no sliver of the border survives.
                    let boundary = line.low ? coords.max()! + 0.004 : coords.min()! - 0.004
                    if line.horizontal { if line.low { y0 = boundary } else { y1 = boundary } }
                    else if line.low { x0 = boundary } else { x1 = boundary }
                }
                var framed = CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
                if let lockedAspect {
                    let ratio = lockedAspect * model.canvas.height / model.canvas.width
                    let w = min(framed.width, framed.height * ratio), h = min(framed.height, framed.width / ratio)
                    framed = CGRect(x: framed.midX - w / 2, y: framed.midY - h / 2, width: w, height: h)
                }
                framed = model.fit(framed)
                if framed.width <= 0 || framed.height <= 0 || framed.width * framed.height < 0.15 {
                    declined.append("the frame inside the picture is too small to crop to")
                } else if !heads.allSatisfy({ framed.insetBy(dx: -1e-6, dy: -1e-6).contains(moved($0, to: model)) }) {
                    declined.append("cropping to the frame would cut off a face")
                } else {
                    geometry = fitted.normalized
                    rect = framed
                    steps.append(.frame)
                    let squared = geometry.straighten != 0 || geometry.vertical != base.vertical || geometry.horizontal != base.horizontal
                    reasons.append(lines.count == 4 ? "Cropped to the frame inside the picture" + (squared ? " and squared it up" : "")
                        : "Trimmed the border" + (squared ? " and squared it up" : ""))
                }
            }
        }

        // 2. Otherwise level the picture on its own lines.
        if rect == nil, mode == .auto || mode == .level {
            if let finding = LevelFinding.find(horizontal: across.level, vertical: down.level, vision: cues.horizonTilt) {
                let straighten = (-finding.tilt * 10).rounded() / 10
                if abs(straighten) < 0.3, abs(current.straighten) < 0.3 {
                    declined.append("it is already level")
                } else if abs(straighten - current.straighten) < 0.05 {
                    declined.append("it is already level")
                } else {
                    var trial = current
                    trial.straighten = abs(straighten) < 0.3 ? 0 : straighten
                    let model = PictureFraming(source: source.extent, geometry: trial)
                    var crop: CGRect
                    if let existing = grade.cropRectangle, CropGeometry.isValid(existing) {
                        // Keep the crop on the same part of the picture and shrink it only as far as the turn requires.
                        let middle = model.normalizedPoint(forSource: before.normalizedSourcePoint(for: CGPoint(x: currentCrop.midX, y: currentCrop.midY)))
                        let w = currentCrop.width * before.canvas.width / model.canvas.width
                        let h = currentCrop.height * before.canvas.height / model.canvas.height
                        crop = model.fit(CGRect(x: middle.x - w / 2, y: middle.y - h / 2, width: w, height: h))
                    } else {
                        crop = model.largest(aspect: lockedAspect ?? model.baseAspect)
                    }
                    let kept = heads.map { moved($0, to: model) }
                    if !kept.allSatisfy({ crop.insetBy(dx: -1e-6, dy: -1e-6).contains($0) }) {
                        // Slide and shrink the crop until every head is back inside.
                        let pixelAspect = crop.width * model.canvas.width / max(1e-9, crop.height * model.canvas.height)
                        crop = composedCrop(points: [(CGPoint(x: 0.5, y: 0.5), 1)], heads: kept, focus: nil, eyes: false, model: model,
                                            aspect: pixelAspect, current: crop, scales: [1, 0.95, 0.9, 0.85, 0.8, 0.75, 0.7],
                                            areaWeight: 1, margin: 0) ?? .null
                    }
                    if crop.isNull || crop.width <= 0 || crop.height <= 0 {
                        declined.append("levelling it would cut off a face")
                    } else {
                        geometry = trial
                        rect = crop
                        steps.append(.level)
                        let turn = degrees(trial.straighten - current.straighten)
                        switch finding.reference {
                        case .horizontal: reasons.append("Levelled \(turn) to the strongest horizontal line")
                        case .vertical: reasons.append("Straightened \(turn) to the vertical lines")
                        case .both: reasons.append("Straightened \(turn) to the horizontal and vertical lines")
                        }
                    }
                }
            } else {
                declined.append("no clear horizon or straight lines to level against")
            }
        }
        if Task.isCancelled { return advice }

        // 3. Compose around the subject, in the levelled picture when it was levelled.
        if !steps.contains(.frame), mode == .auto || mode == .compose {
            let model = PictureFraming(source: source.extent, geometry: geometry)
            let start = rect ?? currentCrop
            var points = [(point: CGPoint, weight: Double)]()
            if cues.saliency.isEmpty || cues.saliencyWidth <= 0 || cues.saliencyHeight <= 0 {
                points = sample.detail().map { (moved($0.point, to: model), $0.weight) }
            } else {
                for y in 0..<cues.saliencyHeight {
                    for x in 0..<cues.saliencyWidth {
                        let weight = Double(cues.saliency[y * cues.saliencyWidth + x])
                        guard weight > 0.05 else { continue }
                        let point = CGPoint(x: (Double(x) + 0.5) / Double(cues.saliencyWidth), y: (Double(y) + 0.5) / Double(cues.saliencyHeight))
                        guard measured.isRectilinear || sample.valid[min(sample.height - 1, Int(point.y * Double(sample.height))) * sample.width
                            + min(sample.width - 1, Int(point.x * Double(sample.width)))] else { continue }
                        points.append((moved(point, to: model), weight))
                    }
                }
            }
            let kept = heads.map { moved($0, to: model) }
            let faces = cues.faces.map { moved($0, to: model) }
            let faceArea = faces.reduce(0.0) { $0 + $1.width * $1.height }
            let focus = faceArea > 0 ? CGPoint(x: faces.reduce(0.0) { $0 + $1.midX * $1.width * $1.height } / faceArea,
                                               y: faces.reduce(0.0) { $0 + ($1.minY + 0.7 * $1.height) * $1.width * $1.height } / faceArea) : nil
            // A subject is a face, or attention gathered in one part of the picture. Attention spread across
            // the frame, as in most landscapes, gives a crop nothing to favour.
            let mass = points.reduce(0.0) { $0 + $1.weight }
            let middle = CGPoint(x: points.reduce(0.0) { $0 + $1.point.x * $1.weight } / max(mass, 1e-9),
                                 y: points.reduce(0.0) { $0 + $1.point.y * $1.weight } / max(mass, 1e-9))
            let spreadX = (points.reduce(0.0) { $0 + pow($1.point.x - middle.x, 2) * $1.weight } / max(mass, 1e-9)).squareRoot()
            let spreadY = (points.reduce(0.0) { $0 + pow($1.point.y - middle.y, 2) * $1.weight } / max(mass, 1e-9)).squareRoot()
            if points.count < 8 || (focus == nil && (spreadX > 0.2 || spreadY > 0.2)) {
                declined.append("no single subject to compose around")
            } else {
                let pixelAspect = lockedAspect ?? (start.width * model.canvas.width / max(1e-9, start.height * model.canvas.height))
                let proposal = composedCrop(points: points, heads: kept, focus: focus, eyes: focus != nil, model: model,
                                            aspect: lockedAspect == nil && rect == nil && grade.cropRectangle == nil ? model.baseAspect : pixelAspect,
                                            current: start,
                                            scales: mode == .compose ? [1, 0.92, 0.84, 0.76, 0.68, 0.6] : [1, 0.92, 0.84, 0.76],
                                            areaWeight: mode == .compose ? 0.35 : 1, margin: mode == .compose ? 0.012 : 0.03)
                if let proposal {
                    rect = proposal
                    steps.append(.compose)
                    reasons.append(focus != nil ? "recomposed around the face" : "recomposed around the subject")
                } else {
                    declined.append("the subject is already well placed")
                }
            }
        }

        let none = "No change: " + (declined.isEmpty ? "the framing already looks good" : declined.joined(separator: ", and ")) + "."
        guard var rect, !steps.isEmpty else {
            advice.summary = none
            return advice
        }
        let model = PictureFraming(source: source.extent, geometry: geometry)
        if let lockedAspect {
            let ratio = lockedAspect * model.canvas.height / model.canvas.width
            let w = min(rect.width, rect.height * ratio), h = min(rect.height, rect.width / ratio)
            rect = CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        }
        rect = model.fit(rect)
        let changed = geometry != current ||
            [rect.minX - currentCrop.minX, rect.minY - currentCrop.minY, rect.width - currentCrop.width, rect.height - currentCrop.height]
            .contains { abs($0) > 0.008 }
        guard rect.width > 0, rect.height > 0, changed else {
            advice.summary = "No change: the framing already looks good."
            return advice
        }
        var summary = reasons[0]
        for extra in reasons.dropFirst() { summary += " and " + extra }
        advice.suggestion = FrameSuggestion(geometry: geometry, rectangle: rect, reason: summary, steps: steps)
        advice.summary = summary + "."
        return advice
    }
}

public extension GradeEngine {
    /// Applies an Auto Frame suggestion to a copy of the edit. Used by recipes and workflows, which analyse each target.
    func autoFramed(_ grade: Grade, source: URL, mode: AutoFrameMode = .auto) async throws -> Grade {
        let advice = try await frameAdvice(for: source, grade: grade, mode: mode)
        var result = grade
        if let proposal = advice.suggestion {
            result.geometry = proposal.geometry
            result.cropRectangle = proposal.rectangle
        } else if let ratio = grade.effectiveCropRatio, let rect = grade.cropRectangle, CropGeometry.isValid(rect),
                  advice.sourceSize.width > 0, advice.sourceSize.height > 0 {
            // A recipe may have changed the aspect under a rectangle drawn for another one. Bring the rectangle into line.
            let framing = grade.framing(in: CGRect(origin: .zero, size: advice.sourceSize))
            let shape = ratio * framing.canvas.height / framing.canvas.width
            if abs(rect.width / rect.height / shape - 1) > 0.01 {
                let w = min(rect.width, rect.height * shape), h = min(rect.height, rect.width / shape)
                result.cropRectangle = framing.fit(CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
            }
        }
        return result
    }

    func suggestFrame(for source: URL, grade: Grade, mode: AutoFrameMode = .auto) async throws -> FrameSuggestion? {
        try await frameAdvice(for: source, grade: grade, mode: mode).suggestion
    }

    /// For video, analyse five frames spread over the retained footage and require four fifths of them to agree.
    func frameAdvice(for source: URL, grade: Grade, mode: AutoFrameMode = .auto) async throws -> FrameAdvice {
        guard Self.isVideo(source) else {
            let image = try openStill(source, preview: true, lensCorrection: grade.geometry.rawLensCorrection)
            return frameAdvice(for: image, grade: grade, mode: mode)
        }
        let info = try await Self.videoInfo(source)
        let sections = grade.timeline.segments(sourceDuration: info.duration).filter { !$0.isGap }
        let length = sections.reduce(0.0) { $0 + $1.sourceEnd - $1.sourceStart }
        guard length > 0 else { return FrameAdvice(suggestion: nil, summary: "No change: the clip has no footage left to frame.") }
        let scrubber = VideoScrubber(source: source, longEdge: 512, input: grade.input)
        var frames = [CIImage]()
        var times = Set<Double>()
        for fraction in [0.1, 0.3, 0.5, 0.7, 0.9] {
            try Task.checkCancellation()
            var offset = length * fraction
            for section in sections {
                let duration = section.sourceEnd - section.sourceStart
                if offset >= duration { offset -= duration; continue }
                let frame = try await scrubber.frame(at: section.sourceStart + offset, precision: .exact)
                if times.insert(frame.time).inserted {
                    // Measure the developed picture, and hold it as a small bitmap so the decoded frame can go.
                    let developed = normalize(frame.image, with: grade)
                    if let bitmap = context.createCGImage(developed, from: developed.extent, format: .RGBA8, colorSpace: Self.sRGB) {
                        frames.append(CIImage(cgImage: bitmap))
                    }
                }
                break
            }
        }
        guard let first = frames.first else { return FrameAdvice(suggestion: nil, summary: "No change: the clip could not be read.") }
        let size = first.extent.size

        /// The suggestion most sampled frames agree on, taken from the frame in the middle of those that agree.
        func consensus(_ mode: AutoFrameMode) throws -> (FrameSuggestion?, [FrameAdvice]) {
            var advice = [FrameAdvice]()
            for frame in frames {
                try Task.checkCancellation()
                advice.append(frameAdvice(for: frame, grade: grade, mode: mode))
            }
            let proposals = advice.compactMap(\.suggestion)
            var best = [FrameSuggestion]()
            for candidate in proposals {
                let matches = proposals.filter { other in
                    let a = candidate.rectangle, b = other.rectangle
                    return candidate.steps == other.steps &&
                        abs(candidate.geometry.straighten - other.geometry.straighten) <= 1 &&
                        abs(candidate.geometry.horizontal - other.geometry.horizontal) <= 2 &&
                        abs(candidate.geometry.vertical - other.geometry.vertical) <= 2 &&
                        [a.minX - b.minX, a.minY - b.minY, a.maxX - b.maxX, a.maxY - b.maxY].allSatisfy { abs($0) < 0.025 }
                }
                if matches.count * 5 >= frames.count * 4, matches.count > best.count { best = matches }
            }
            let ordered = best.sorted { $0.geometry.straighten < $1.geometry.straighten }
            return (ordered.isEmpty ? nil : ordered[ordered.count / 2], advice)
        }

        var (proposal, advice) = try consensus(mode)
        if proposal == nil, mode == .auto, advice.contains(where: { $0.suggestion != nil }) {
            // A moving subject pulls each frame's composition somewhere else. The level can still hold for the whole clip.
            (proposal, _) = try consensus(.level)
        }
        if let proposal {
            let count = frames.count
            return FrameAdvice(suggestion: proposal, summary: proposal.reason + (count > 1 ? ", agreed across \(count) frames." : "."),
                               sourceSize: size)
        }
        if advice.contains(where: { $0.suggestion != nil }) {
            return FrameAdvice(suggestion: nil, summary: "No change: the frames sampled across the clip do not agree on a framing.",
                               sourceSize: size)
        }
        return FrameAdvice(suggestion: nil, summary: advice.first?.summary ?? "No change: the framing already looks good.", sourceSize: size)
    }
}
