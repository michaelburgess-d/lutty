import Darwin
import Foundation
import LuttyFoundation

public extension FrameSampling {
    /// Computes requested sample timestamps in seconds for a point or clipped half-open range target.
    ///
    /// - Point targets (`start == nil && end == nil`) return `[target.time]`.
    /// - Range targets (`start != nil && end != nil`) return `options.count` timestamps in `[start, end)`
    ///   in ascending time order, without snapping to video presentation timestamps.
    /// - When `options.seed` is `nil`, picks are deterministic quantiles (`(i + 0.5) / N`).
    /// - When `options.seed` is set, picks are deterministic seeded random draws from the chosen distribution.
    static func times(target: FrameTarget, options: FrameOptions) throws -> [Double] {
        guard target.time.isFinite else {
            throw LuttyError.message("Target time must be finite.")
        }

        switch (target.start, target.end) {
        case (nil, nil):
            return [target.time]
        case (nil, _), (_, nil):
            throw LuttyError.message("Target range must specify both start and end times.")
        case let (start?, end?):
            return try sampleRange(targetTime: target.time, start: start, end: end, options: options)
        }
    }
}

private extension FrameSampling {
    enum Distribution {
        case uniform
        case normal

        init(parsing raw: String) throws {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "uniform":
                self = .uniform
            case "normal":
                self = .normal
            default:
                throw LuttyError.message(
                    "Unsupported sampling distribution '\(raw)'. Expected 'uniform' or 'normal'."
                )
            }
        }
    }

    struct SplitMix64: Sendable {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        mutating func nextOpenUnit() -> Double {
            let bits = next() >> 11
            return (Double(bits) + 0.5) * (1.0 / 9_007_199_254_740_992.0)
        }
    }

    static let invSqrt2 = 1.0 / 2.0.squareRoot()
    static let sqrt2Pi = (2.0 * Double.pi).squareRoot()

    static func sampleRange(
        targetTime: Double,
        start: Double,
        end: Double,
        options: FrameOptions
    ) throws -> [Double] {
        guard start.isFinite && end.isFinite else {
            throw LuttyError.message("Target range bounds must be finite.")
        }
        guard end > start else {
            throw LuttyError.message("Target range end must be after start.")
        }
        guard options.count >= 1 else {
            throw LuttyError.message("Frame count must be at least 1.")
        }
        let distribution = try Distribution(parsing: options.distribution)
        if let sigma = options.sigma {
            guard sigma.isFinite && sigma > 0 else {
                throw LuttyError.message("Sampling sigma must be a positive finite number.")
            }
        }

        let width = end - start
        let upperBound = start < end.nextDown ? end.nextDown : start
        let centre = (targetTime >= start && targetTime <= end) ? targetTime : (start + width * 0.5)
        let sigma = options.sigma ?? (width / 6.0)

        var probabilities: [Double] = []
        probabilities.reserveCapacity(options.count)
        if let seed = options.seed {
            var rng = SplitMix64(seed: seed)
            for _ in 0..<options.count {
                probabilities.append(rng.nextOpenUnit())
            }
        } else {
            let denominator = Double(options.count)
            for index in 0..<options.count {
                probabilities.append((Double(index) + 0.5) / denominator)
            }
        }

        var samples: [Double]
        switch distribution {
        case .uniform:
            samples = probabilities.map { u in
                clamp(start + u * width, lower: start, upper: upperBound)
            }
        case .normal:
            samples = truncatedNormalQuantiles(
                probabilities: probabilities,
                start: start,
                end: end,
                upperBound: upperBound,
                centre: centre,
                sigma: sigma
            )
        }

        if options.seed != nil {
            samples.sort()
        }
        return samples
    }

    static func truncatedNormalQuantiles(
        probabilities: [Double],
        start: Double,
        end: Double,
        upperBound: Double,
        centre: Double,
        sigma: Double
    ) -> [Double] {
        let width = end - start
        let alpha = (start - centre) / sigma
        let beta = (end - centre) / sigma
        let isSymmetric = abs(alpha + beta) <= 1e-12

        // When sigma is huge relative to the interval, the truncated normal converges to Uniform(start, end).
        if !alpha.isFinite || !beta.isFinite || (beta - alpha) < 1e-7 {
            return probabilities.map { u in
                clamp(start + u * width, lower: start, upper: upperBound)
            }
        }

        let cdfAlpha = standardNormalCDF(alpha)
        let cdfBeta = standardNormalCDF(beta)
        let cdfSpan = cdfBeta - cdfAlpha
        guard cdfSpan > 0 && cdfSpan.isFinite else {
            return probabilities.map { u in
                clamp(start + u * width, lower: start, upper: upperBound)
            }
        }

        return probabilities.map { u in
            if isSymmetric && u == 0.5 {
                return clamp(centre, lower: start, upper: upperBound)
            }
            let p = cdfAlpha + u * cdfSpan
            let z = inverseStandardNormalCDF(p)
            let sample = centre + sigma * z
            guard sample.isFinite else {
                return clamp(start + u * width, lower: start, upper: upperBound)
            }
            return clamp(sample, lower: start, upper: upperBound)
        }
    }

    static func clamp(_ value: Double, lower: Double, upper: Double) -> Double {
        min(max(value, lower), upper)
    }

    /// Standard normal CDF: Phi(z) = 0.5 * erfc(-z / sqrt(2)).
    static func standardNormalCDF(_ z: Double) -> Double {
        0.5 * erfc(-z * invSqrt2)
    }

    /// Inverse standard normal CDF (Acklam's minimax rational approximation + one Halley refinement step).
    static func inverseStandardNormalCDF(_ rawProbability: Double) -> Double {
        if rawProbability == 0.5 { return 0.0 }
        let p = min(max(rawProbability, 1e-300), 1.0 - 1e-16)

        let a1 = -3.969683028665376e+01
        let a2 = 2.209460984245205e+02
        let a3 = -2.759285104469687e+02
        let a4 = 1.383577518672690e+02
        let a5 = -3.066479806614716e+01
        let a6 = 2.506628277459239e+00

        let b1 = -5.447609879822406e+01
        let b2 = 1.615858368580409e+02
        let b3 = -1.556989798598866e+02
        let b4 = 6.680131188771972e+01
        let b5 = -1.328068155288572e+01

        let c1 = -7.784894002430293e-03
        let c2 = -3.223964580411365e-01
        let c3 = -2.400758277161838e+00
        let c4 = -2.549732539343734e+00
        let c5 = 4.374664141464968e+00
        let c6 = 2.938163982698783e+00

        let d1 = 7.784695709041462e-03
        let d2 = 3.224671290700398e-01
        let d3 = 2.445134137142996e+00
        let d4 = 3.754408661907416e+00

        let pLow = 0.02425
        let pHigh = 1.0 - pLow

        var x: Double
        if p < pLow {
            let q = (-2.0 * log(p)).squareRoot()
            let num = (((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6)
            let den = ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0)
            x = num / den
        } else if p <= pHigh {
            let q = p - 0.5
            let r = q * q
            let num = (((((a1 * r + a2) * r + a3) * r + a4) * r + a5) * r + a6) * q
            let den = (((((b1 * r + b2) * r + b3) * r + b4) * r + b5) * r + 1.0)
            x = num / den
        } else {
            let q = (-2.0 * log(1.0 - p)).squareRoot()
            let num = (((((c1 * q + c2) * q + c3) * q + c4) * q + c5) * q + c6)
            let den = ((((d1 * q + d2) * q + d3) * q + d4) * q + 1.0)
            x = -(num / den)
        }

        // Single Halley step refines Acklam's ~1e-9 approximation to full IEEE-754 Double precision.
        let cdfError: Double
        if x > 0 {
            cdfError = (1.0 - p) - 0.5 * erfc(x * invSqrt2)
        } else {
            cdfError = standardNormalCDF(x) - p
        }
        let expTerm = exp(0.5 * x * x)
        if expTerm.isFinite {
            let u = cdfError * sqrt2Pi * expTerm
            let denom = 1.0 + 0.5 * x * u
            if u.isFinite && denom.isFinite && denom != 0 {
                let refined = x - u / denom
                if refined.isFinite {
                    x = refined
                }
            }
        }
        return x
    }
}
