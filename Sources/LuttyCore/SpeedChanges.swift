import CoreMedia
import CryptoKit
import Foundation

/// How audio behaves on a retimed timeline clip segment.
public enum SegmentAudioSpeedMode: String, Codable, CaseIterable, Hashable, Sendable {
    case keepPitch
    case varispeed
    case mute

    public var title: String {
        switch self {
        case .keepPitch: "Keep Pitch"
        case .varispeed: "Varispeed"
        case .mute: "Mute"
        }
    }

    /// Accepts CLI aliases (`keep`, `keep-pitch`, `keepPitch`, `varispeed`, `mute`).
    public static func parse(_ raw: String) -> Self? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "keep", "keep-pitch", "keeppitch": .keepPitch
        case "varispeed": .varispeed
        case "mute": .mute
        default: nil
        }
    }
}

/// How slow-motion intermediate frames are synthesized when a non-conformed clip plays below 1×.
public enum SlowMotionMethod: String, Codable, CaseIterable, Hashable, Sendable {
    case automatic
    case nearest
    case blend
    case opticalFlow

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .nearest: "Nearest"
        case .blend: "Blend"
        case .opticalFlow: "Optical Flow"
        }
    }

    /// Accepts CLI aliases (`auto`, `automatic`, `nearest`, `blend`, `optical-flow`, `opticalflow`).
    public static func parse(_ raw: String) -> Self? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto", "automatic": .automatic
        case "nearest": .nearest
        case "blend": .blend
        case "optical-flow", "opticalflow", "flow": .opticalFlow
        default: nil
        }
    }
}

/// One control point along a segment's normalized source span `[0, 1]`.
public struct SpeedRampPoint: Codable, Equatable, Hashable, Sendable {
    public var sourceFraction: Double
    public var rate: Double

    public init(sourceFraction: Double, rate: Double) {
        self.sourceFraction = sourceFraction
        self.rate = rate
    }
}

/// A smooth speed curve over a clip segment using Fritsch-Carlson monotone cubic Hermite interpolation
/// of slowness `s(u) = 1 / r(u)`. Monotonicity guarantees `s(u)` never overshoots outside `[1/16, 10]`
/// and has an exact closed-form polynomial integral `F(u) = ∫_0^u s(τ) dτ`.
public struct SpeedRamp: Codable, Equatable, Hashable, Sendable {
    public static let rateRange: ClosedRange<Double> = 0.1...16.0
    public static let minRate: Double = rateRange.lowerBound
    public static let maxRate: Double = rateRange.upperBound
    public static let minimumPointSpacing: Double = 1e-4
    public static let pointCountRange: ClosedRange<Int> = 2...6
    public static let maxPoints: Int = pointCountRange.upperBound

    public let points: [SpeedRampPoint]

    private let slowness: [Double]
    private let tangents: [Double]
    private let cumulativeIntegral: [Double]

    /// Total slowness integral `F(1) = ∫_0^1 (1 / r(τ)) dτ` (edited duration / source duration).
    public var totalIntegral: Double { cumulativeIntegral.last ?? 1.0 }

    /// Minimum speed rate among control points (monotone Hermite never goes below this).
    public var minRate: Double { points.map(\.rate).min() ?? 1.0 }

    /// Evaluates slowness `s(u) = 1 / r(u)` at source fraction `u ∈ [0, 1]`.
    public func slowness(atSourceFraction u: Double) -> Double {
        1.0 / rate(atSourceFraction: u)
    }

    /// Evaluates cumulative slowness integral `F(u) = ∫_0^u s(τ) dτ`.
    public func cumulativeSlowness(atSourceFraction u: Double) -> Double {
        editedFraction(forSourceFraction: u) * totalIntegral
    }

    /// Inverts `editedFraction(forSourceFraction:)` to return source fraction `u ∈ [0, 1]`.
    public func sourceFraction(forEditedFraction e: Double) -> Double {
        sourceFractionAndRate(atEditedFraction: e).sourceFraction
    }

    /// Effective average rate `sourceDuration / editedDuration = 1 / F(1)`.
    public var averageRate: Double {
        let total = totalIntegral
        guard total.isFinite, total > 0 else { return 1.0 }
        return min(Self.rateRange.upperBound, max(Self.rateRange.lowerBound, 1.0 / total))
    }

    public init?(points: [SpeedRampPoint]) {
        guard Self.pointCountRange.contains(points.count),
              let first = points.first, let last = points.last,
              first.sourceFraction == 0, last.sourceFraction == 1 else {
            return nil
        }
        for index in points.indices {
            let point = points[index]
            guard point.sourceFraction.isFinite, point.rate.isFinite,
                  (0.0...1.0).contains(point.sourceFraction),
                  Self.rateRange.contains(point.rate) else {
                return nil
            }
            if index > 0 {
                guard point.sourceFraction - points[index - 1].sourceFraction >= Self.minimumPointSpacing else {
                    return nil
                }
            }
        }
        let s = points.map { 1.0 / $0.rate }
        let m = Self.fritschCarlsonTangents(u: points.map(\.sourceFraction), s: s)
        var cumulative = [Double](repeating: 0, count: points.count)
        for i in 0..<(points.count - 1) {
            let h = points[i + 1].sourceFraction - points[i].sourceFraction
            let area = Self.subintervalIntegral(h: h, s0: s[i], s1: s[i + 1], m0: m[i], m1: m[i + 1], t: 1.0)
            guard area.isFinite, area > 0 else { return nil }
            cumulative[i + 1] = cumulative[i] + area
        }
        guard let total = cumulative.last, total.isFinite, total > 0 else { return nil }
        self.points = points
        self.slowness = s
        self.tangents = m
        self.cumulativeIntegral = cumulative
    }

    private enum CodingKeys: String, CodingKey {
        case points
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedPoints = try container.decode([SpeedRampPoint].self, forKey: .points)
        guard let validated = SpeedRamp(points: decodedPoints) else {
            throw DecodingError.dataCorruptedError(
                forKey: .points,
                in: container,
                debugDescription: "SpeedRamp requires 2...6 strictly increasing points from 0 to 1 with rates in 0.1...16.0."
            )
        }
        self = validated
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(points, forKey: .points)
    }

    public static func == (lhs: SpeedRamp, rhs: SpeedRamp) -> Bool {
        lhs.points == rhs.points
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(points)
    }

    /// Evaluates the instantaneous speed rate `r(u) = 1 / s(u)` at source fraction `u ∈ [0, 1]`.
    public func rate(atSourceFraction u: Double) -> Double {
        guard u.isFinite else { return points[0].rate }
        if u <= 0 { return points[0].rate }
        if u >= 1 { return points[points.count - 1].rate }
        let i = intervalIndex(forSourceFraction: u)
        let u0 = points[i].sourceFraction
        let u1 = points[i + 1].sourceFraction
        if u == u0 { return points[i].rate }
        if u == u1 { return points[i + 1].rate }
        let h = u1 - u0
        let t = (u - u0) / h
        let s = Self.evaluateCubic(h: h, s0: slowness[i], s1: slowness[i + 1],
                                   m0: tangents[i], m1: tangents[i + 1], t: t)
        let clampedS = min(1.0 / Self.rateRange.lowerBound, max(1.0 / Self.rateRange.upperBound, s))
        return min(Self.rateRange.upperBound, max(Self.rateRange.lowerBound, 1.0 / clampedS))
    }

    /// Evaluates the normalized edited fraction `F(u) / F(1) ∈ [0, 1]` for a source fraction `u ∈ [0, 1]`.
    public func editedFraction(forSourceFraction u: Double) -> Double {
        guard u.isFinite else { return 0 }
        if u <= 0 { return 0 }
        if u >= 1 { return 1 }
        let i = intervalIndex(forSourceFraction: u)
        let u0 = points[i].sourceFraction
        let u1 = points[i + 1].sourceFraction
        let h = u1 - u0
        let t = (u - u0) / h
        let partial = Self.subintervalIntegral(h: h, s0: slowness[i], s1: slowness[i + 1],
                                               m0: tangents[i], m1: tangents[i + 1], t: t)
        return min(1.0, max(0.0, (cumulativeIntegral[i] + partial) / totalIntegral))
    }

    /// Inverts `editedFraction(forSourceFraction:)` via binary search + safeguarded Newton-Raphson
    /// to `< 1e-12` tolerance, returning both the source fraction and instantaneous rate.
    public func sourceFractionAndRate(atEditedFraction e: Double) -> (sourceFraction: Double, rate: Double) {
        guard e.isFinite else { return (0, points[0].rate) }
        if e <= 0 { return (0, points[0].rate) }
        if e >= 1 { return (1, points[points.count - 1].rate) }

        let total = totalIntegral
        let target = e * total

        var loIdx = 0
        var hiIdx = points.count - 2
        while loIdx < hiIdx {
            let mid = loIdx + (hiIdx - loIdx) / 2
            if cumulativeIntegral[mid + 1] < target {
                loIdx = mid + 1
            } else {
                hiIdx = mid
            }
        }
        let i = loIdx
        let baseF = cumulativeIntegral[i]
        let spanF = cumulativeIntegral[i + 1] - baseF
        let localTarget = target - baseF
        let u0 = points[i].sourceFraction
        let u1 = points[i + 1].sourceFraction
        let h = u1 - u0
        let s0 = slowness[i]
        let s1 = slowness[i + 1]
        let m0 = tangents[i]
        let m1 = tangents[i + 1]

        var lo = 0.0
        var hi = 1.0
        var t = spanF > 0 ? min(1.0, max(0.0, localTarget / spanF)) : 0.0
        let tol = 1e-14 * max(1.0, total)

        for _ in 0..<32 {
            let fVal = Self.subintervalIntegral(h: h, s0: s0, s1: s1, m0: m0, m1: m1, t: t) - localTarget
            if abs(fVal) <= tol || (hi - lo) <= 1e-13 {
                break
            }
            if fVal < 0 {
                lo = t
            } else {
                hi = t
            }
            let deriv = h * Self.evaluateCubic(h: h, s0: s0, s1: s1, m0: m0, m1: m1, t: t)
            if deriv > 0 {
                let candidate = t - fVal / deriv
                if candidate > lo && candidate < hi {
                    t = candidate
                } else {
                    t = 0.5 * (lo + hi)
                }
            } else {
                t = 0.5 * (lo + hi)
            }
        }

        let u = min(1.0, max(0.0, u0 + t * h))
        let s = Self.evaluateCubic(h: h, s0: s0, s1: s1, m0: m0, m1: m1, t: t)
        let clampedS = min(1.0 / Self.rateRange.lowerBound, max(1.0 / Self.rateRange.upperBound, s))
        let instantaneousRate = min(Self.rateRange.upperBound, max(Self.rateRange.lowerBound, 1.0 / clampedS))
        return (u, instantaneousRate)
    }

    /// Exact edited duration quantized to `TimelineEdits.timeScale` (`120_000`) so joins stay exact.
    public func editedDuration(forSourceDuration sourceDuration: CMTime) -> CMTime {
        guard TimelineTimeMath.isTimelineTime(sourceDuration), sourceDuration > .zero else { return .invalid }
        let seconds = sourceDuration.seconds * totalIntegral
        guard seconds.isFinite, seconds > 0 else { return .invalid }
        let ticks = max(1.0, (seconds * Double(TimelineEdits.timeScale)).rounded())
        guard let value = CMTimeValue(exactly: ticks) else { return .invalid }
        return CMTime(value: value, timescale: TimelineEdits.timeScale)
    }

    /// Splits this ramp at source fraction `u ∈ (0, 1)`, rescaling both halves onto `[0, 1]`,
    /// preserving the split rate and minimizing integral drift on curved subintervals.
    public func split(atSourceFraction u: Double) -> (before: SpeedRamp, after: SpeedRamp)? {
        guard u.isFinite, u > Self.minimumPointSpacing, u < 1.0 - Self.minimumPointSpacing else { return nil }
        let splitRate = rate(atSourceFraction: u)

        func buildHalf(from startU: Double, to endU: Double, startRate: Double, endRate: Double) -> SpeedRamp? {
            let span = endU - startU
            guard span > Self.minimumPointSpacing else { return nil }
            var interior: [SpeedRampPoint] = points.compactMap { pt in
                guard pt.sourceFraction > startU + Self.minimumPointSpacing,
                      pt.sourceFraction < endU - Self.minimumPointSpacing else { return nil }
                return SpeedRampPoint(sourceFraction: (pt.sourceFraction - startU) / span, rate: pt.rate)
            }
            // If the split occurred inside a curved subinterval and we have room within the 6-point cap,
            // insert a midpoint sample on the cut subinterval so Fritsch-Carlson preserves the exact integral.
            let targetF = (editedFraction(forSourceFraction: endU) - editedFraction(forSourceFraction: startU)) * totalIntegral / span
            // Enforce maximum point count cleanly before adaptive refinement if the source half already had > 4 interior knots.
            while interior.count > Self.pointCountRange.upperBound - 2 {
                interior.remove(at: interior.count / 2)
            }
            // Adaptively insert midpoint samples in whichever subinterval has the largest integral error
            // against the original curve, preserving total edited duration and curvature within the 6-point cap.
            while interior.count < Self.pointCountRange.upperBound - 2 {
                let candidatePoints = [SpeedRampPoint(sourceFraction: 0, rate: startRate)] + interior
                    + [SpeedRampPoint(sourceFraction: 1, rate: endRate)]
                guard let candidate = SpeedRamp(points: candidatePoints),
                      abs(candidate.totalIntegral - targetF) > 1e-4 else { break }
                var worstMidLocal: Double?
                var worstError = 0.0
                for idx in 0..<(candidatePoints.count - 1) {
                    let a = candidatePoints[idx].sourceFraction
                    let b = candidatePoints[idx + 1].sourceFraction
                    guard b - a >= Self.minimumPointSpacing * 2 else { continue }
                    let candArea = (candidate.editedFraction(forSourceFraction: b) - candidate.editedFraction(forSourceFraction: a))
                        * candidate.totalIntegral
                    let origA = startU + a * span
                    let origB = startU + b * span
                    let origArea = (editedFraction(forSourceFraction: origB) - editedFraction(forSourceFraction: origA))
                        * totalIntegral / span
                    let err = abs(candArea - origArea)
                    if err > worstError {
                        worstError = err
                        worstMidLocal = 0.5 * (a + b)
                    }
                }
                guard let midLocal = worstMidLocal, worstError > 1e-5 else { break }
                let origU = startU + midLocal * span
                interior.append(SpeedRampPoint(sourceFraction: midLocal, rate: rate(atSourceFraction: origU)))
                interior.sort { $0.sourceFraction < $1.sourceFraction }
            }
            // Deduplicate overly close knots after rescaling.
            var assembled: [SpeedRampPoint] = [SpeedRampPoint(sourceFraction: 0, rate: startRate)]
            for pt in interior {
                if pt.sourceFraction - assembled.last!.sourceFraction >= Self.minimumPointSpacing,
                   1.0 - pt.sourceFraction >= Self.minimumPointSpacing {
                    assembled.append(pt)
                }
            }
            assembled.append(SpeedRampPoint(sourceFraction: 1, rate: endRate))
            return SpeedRamp(points: assembled)
        }

        guard let before = buildHalf(from: 0, to: u, startRate: points[0].rate, endRate: splitRate),
              let after = buildHalf(from: u, to: 1, startRate: splitRate, endRate: points[points.count - 1].rate) else {
            return nil
        }
        return (before, after)
    }

    /// Deterministic SHA-256 hex digest of normalized ramp points for `AnalysisCache` keys.
    public var contentHash: String {
        var payload = "v1:"
        for point in points {
            let uBits = point.sourceFraction.bitPattern
            let rBits = point.rate.bitPattern
            payload += "\(uBits),\(rBits);"
        }
        let digest = SHA256.hash(data: Data(payload.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Quick Shapes

    public static func easeIn(from startRate: Double = 1.0, to endRate: Double = 0.25) -> SpeedRamp {
        let r0 = min(rateRange.upperBound, max(rateRange.lowerBound, startRate))
        let r1 = min(rateRange.upperBound, max(rateRange.lowerBound, endRate))
        return SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: r0),
            SpeedRampPoint(sourceFraction: 1.0, rate: r1),
        ])!
    }

    public static func easeOut(from startRate: Double = 0.25, to endRate: Double = 1.0) -> SpeedRamp {
        let r0 = min(rateRange.upperBound, max(rateRange.lowerBound, startRate))
        let r1 = min(rateRange.upperBound, max(rateRange.lowerBound, endRate))
        return SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: r0),
            SpeedRampPoint(sourceFraction: 1.0, rate: r1),
        ])!
    }

    public static func pulseSlowMo(dipRate: Double = 0.25) -> SpeedRamp {
        let dip = min(rateRange.upperBound, max(rateRange.lowerBound, dipRate))
        return SpeedRamp(points: [
            SpeedRampPoint(sourceFraction: 0.0, rate: 1.0),
            SpeedRampPoint(sourceFraction: 0.25, rate: dip),
            SpeedRampPoint(sourceFraction: 0.75, rate: dip),
            SpeedRampPoint(sourceFraction: 1.0, rate: 1.0),
        ])!
    }

    // MARK: Fritsch-Carlson Monotone Cubic Hermite Math

    private func intervalIndex(forSourceFraction u: Double) -> Int {
        var lo = 0
        var hi = points.count - 2
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if points[mid + 1].sourceFraction <= u {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    private static func fritschCarlsonTangents(u: [Double], s: [Double]) -> [Double] {
        let n = u.count
        if n <= 1 { return [Double](repeating: 0, count: n) }
        var h = [Double](repeating: 0, count: n - 1)
        var delta = [Double](repeating: 0, count: n - 1)
        for i in 0..<(n - 1) {
            h[i] = u[i + 1] - u[i]
            delta[i] = (s[i + 1] - s[i]) / h[i]
        }
        if n == 2 {
            return [delta[0], delta[0]]
        }

        var m = [Double](repeating: 0, count: n)
        // Interior tangents via Fritsch-Butland / PCHIP weighted harmonic mean.
        for i in 1..<(n - 1) {
            if delta[i - 1] * delta[i] <= 0 {
                m[i] = 0
            } else {
                let w1 = 2.0 * h[i] + h[i - 1]
                let w2 = h[i] + 2.0 * h[i - 1]
                m[i] = (w1 + w2) / (w1 / delta[i - 1] + w2 / delta[i])
            }
        }

        // One-sided shape-preserving endpoint tangents (PCHIP).
        let d0 = ((2.0 * h[0] + h[1]) * delta[0] - h[0] * delta[1]) / (h[0] + h[1])
        m[0] = clampEndpointTangent(d0, secant: delta[0])

        let dn = ((2.0 * h[n - 2] + h[n - 3]) * delta[n - 2] - h[n - 2] * delta[n - 3]) / (h[n - 2] + h[n - 3])
        m[n - 1] = clampEndpointTangent(dn, secant: delta[n - 2])

        // Strict Fritsch-Carlson overshoot guard across every interval.
        for i in 0..<(n - 1) {
            if delta[i] == 0 {
                m[i] = 0
                m[i + 1] = 0
            } else {
                let alpha = m[i] / delta[i]
                let beta = m[i + 1] / delta[i]
                let normSq = alpha * alpha + beta * beta
                if normSq > 9.0 {
                    let tau = 3.0 / sqrt(normSq)
                    m[i] = tau * alpha * delta[i]
                    m[i + 1] = tau * beta * delta[i]
                }
            }
        }
        return m
    }

    private static func clampEndpointTangent(_ d: Double, secant: Double) -> Double {
        if secant == 0 { return 0 }
        if d * secant <= 0 { return 0 }
        if abs(d) > abs(3.0 * secant) {
            return 3.0 * secant
        }
        return d
    }

    private static func evaluateCubic(h: Double, s0: Double, s1: Double, m0: Double, m1: Double, t: Double) -> Double {
        let t2 = t * t
        let t3 = t2 * t
        let h00 = 2.0 * t3 - 3.0 * t2 + 1.0
        let h10 = t3 - 2.0 * t2 + t
        let h01 = -2.0 * t3 + 3.0 * t2
        let h11 = t3 - t2
        return h00 * s0 + h10 * h * m0 + h01 * s1 + h11 * h * m1
    }

    private static func subintervalIntegral(h: Double, s0: Double, s1: Double, m0: Double, m1: Double, t: Double) -> Double {
        let t2 = t * t
        let t3 = t2 * t
        let t4 = t3 * t
        let i00 = 0.5 * t4 - t3 + t
        let i10 = 0.25 * t4 - (2.0 / 3.0) * t3 + 0.5 * t2
        let i01 = -0.5 * t4 + t3
        let i11 = 0.25 * t4 - (1.0 / 3.0) * t3
        return h * (i00 * s0 + i10 * h * m0 + i01 * s1 + i11 * h * m1)
    }
}

/// High-FPS 1:1 camera conform helper (e.g. 120 fps → 30 fps at exact 1/4 rational cadence).
public enum HighFPSConform {
    public static let minimumSourceFPS: Double = 95.0
    public static let supportedTargets: [FrameRate] = [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30]
    public static var targets: [FrameRate] { supportedTargets }

    public enum BatchOption: String, Codable, CaseIterable, Hashable, Sendable {
        case off = "off"
        case fps23_976 = "23.976"
        case fps24 = "24"
        case fps25 = "25"
        case fps29_97 = "29.97"
        case fps30 = "30"

        public var frameRate: FrameRate? {
            switch self {
            case .off: nil
            case .fps23_976: .ntsc23_976
            case .fps24: .rate24
            case .fps25: .rate25
            case .fps29_97: .ntsc29_97
            case .fps30: .rate30
            }
        }

        public var title: String {
            switch self {
            case .off: "Keep Source"
            case .fps23_976: "Conform ≥100 fps to 23.976 fps"
            case .fps24: "Conform ≥100 fps to 24 fps"
            case .fps25: "Conform ≥100 fps to 25 fps"
            case .fps29_97: "Conform ≥100 fps to 29.97 fps"
            case .fps30: "Conform ≥100 fps to 30 fps"
            }
        }
    }

    public static func target(named raw: String) -> FrameRate? {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "23.976", "23.98": .ntsc23_976
        case "24", "24.0": .rate24
        case "25", "25.0": .rate25
        case "29.97": .ntsc29_97
        case "30", "30.0": .rate30
        default: nil
        }
    }

    public static func title(for rate: FrameRate) -> String {
        switch rate {
        case .ntsc23_976: "23.976"
        case .rate24: "24"
        case .rate25: "25"
        case .ntsc29_97: "29.97"
        case .rate30: "30"
        default: rate.value.formatted(.number.precision(.fractionLength(0...3)))
        }
    }

    /// Returns the supported delivery targets that can be conformed 1:1 from `sourceFPS` within `RationalRate` bounds.
    public static func targets(forSourceFPS sourceFPS: Double, sourceFrameDuration: CMTime? = nil) -> [FrameRate] {
        supportedTargets.filter { rate(from: sourceFPS, sourceFrameDuration: sourceFrameDuration, to: $0) != nil }
    }

    /// Computes the exact reduced rational speed ratio `target / source` within `0.1...16.0`.
    public static func rate(from sourceFPS: Double, sourceFrameDuration: CMTime? = nil, to target: FrameRate) -> RationalRate? {
        guard sourceFPS.isFinite, sourceFPS > 0 else { return nil }
        let sourceRate = FrameRate.resolve(sourceFPS: sourceFPS, acceptedRates: nil, frameDuration: sourceFrameDuration).rate
        // target / source = (target.numerator / target.denominator) / (source.numerator / source.denominator)
        //                 = (target.numerator * source.denominator) / (target.denominator * source.numerator)
        let rawNum = Int64(target.numerator) * Int64(sourceRate.denominator)
        let rawDen = Int64(target.denominator) * Int64(sourceRate.numerator)
        guard rawNum > 0, rawDen > 0 else { return nil }
        var a = rawNum
        var b = rawDen
        while b != 0 { (a, b) = (b, a % b) }
        guard let num = Int32(exactly: rawNum / a),
              let den = Int32(exactly: rawDen / a) else { return nil }
        return RationalRate(numerator: num, denominator: den)
    }
}

public extension FrameRate {
    var title: String { HighFPSConform.title(for: self) }
}

/// Remaps edited-time `TextOverlay` timestamps across timeline speed, freeze, cut, or conform edits.
public struct TimelineRetimingMap: Sendable {
    public let oldMap: TimelineTimeMap
    public let newMap: TimelineTimeMap

    public init(from oldTimeline: TimelineEdits, to newTimeline: TimelineEdits, sourceDuration: CMTime) {
        self.oldMap = oldTimeline.timeMap(sourceDuration: sourceDuration)
        self.newMap = newTimeline.timeMap(sourceDuration: sourceDuration)
    }

    public init(from oldMap: TimelineTimeMap, to newMap: TimelineTimeMap) {
        self.oldMap = oldMap
        self.newMap = newMap
    }

    /// Remaps timed overlays while leaving global untimed overlays (`start == nil && end == nil`) unchanged.
    public func remap(_ overlays: [TextOverlay]) -> [TextOverlay] {
        overlays.map(remapOverlay)
    }

    private func remapOverlay(_ overlay: TextOverlay) -> TextOverlay {
        guard overlay.start != nil || overlay.end != nil else { return overlay }
        var updated = overlay
        let newDuration = max(0, newMap.editedDuration.seconds)

        let remappedStart: Double? = overlay.start.map { remapBoundary($0, preferEnd: false) }
        var remappedEnd: Double? = overlay.end.map { remapBoundary($0, preferEnd: true) }

        if let s = remappedStart, let e = remappedEnd {
            if e <= s {
                // Preserve non-inversion when a cut collapsed an endpoint.
                let minSpan = min(0.1, max(1e-3, newDuration - s))
                if s + minSpan <= newDuration {
                    remappedEnd = s + minSpan
                } else {
                    let adjustedStart = max(0, newDuration - minSpan)
                    updated.start = adjustedStart
                    updated.end = max(adjustedStart + 1e-3, newDuration)
                    return updated
                }
            }
        }
        updated.start = remappedStart
        updated.end = remappedEnd
        return updated
    }

    private func remapBoundary(_ editedSeconds: Double, preferEnd: Bool) -> Double {
        guard editedSeconds.isFinite, editedSeconds >= 0 else { return 0 }
        let oldDuration = oldMap.editedDuration
        let newDuration = newMap.editedDuration
        guard oldDuration > .zero, newDuration > .zero else { return 0 }

        let oldTime = min(max(.zero, TimelineEdits.roundedTime(editedSeconds)), oldDuration)

        // Direct remap when the boundary sits on a surviving source sample.
        // `oldMap.remapEditedTime` preserves exact offsets inside existing freezes, keeps overlays
        // ending at a freeze's start at `freeze.startTime` (half-open `[start, end)`), and shifts
        // overlays whose endpoints lie after an inserted freeze by `+freezeDuration`.
        if let sample = oldMap.primarySample(atEditedTime: oldTime),
           TimelineTimeMath.isTimelineTime(sample.sourceTime) {
            if let mapped = oldMap.remapEditedTime(oldTime, to: newMap) {
                return mapped.seconds
            }
            // Source time was removed by a cut/delete: clamp to the nearest surviving boundary in source order.
            return nearestSurvivingEditedTime(forSourceTime: sample.sourceTime, preferEnd: preferEnd).seconds
        }

        // Old boundary was in a gap or past old end.
        if oldTime >= oldDuration {
            return newDuration.seconds
        }
        return min(editedSeconds, newDuration.seconds)
    }

    private func nearestSurvivingEditedTime(forSourceTime sourceTime: CMTime, preferEnd: Bool) -> CMTime {
        var preceding: CMTime?
        var following: CMTime?
        for segment in newMap.segments where segment.kind != .gap {
            if segment.sourceEndTime <= sourceTime {
                preceding = segment.endTime
            } else if segment.sourceStartTime >= sourceTime {
                following = segment.startTime
                break
            } else {
                // Inside a surviving clip
                if let mapped = newMap.editedTimes(forSourceTime: sourceTime).first {
                    return mapped
                }
            }
        }
        if preferEnd {
            return preceding ?? following ?? .zero
        }
        return following ?? preceding ?? newMap.editedDuration
    }
}
