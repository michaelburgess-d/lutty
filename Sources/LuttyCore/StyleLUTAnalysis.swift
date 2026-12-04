import Foundation
import simd

/// What a LUT does to a neutral ramp of code values from 0 to 1, measured at import.
/// The classification only describes the ramp; it never claims a camera or a vendor.
public struct LUTAnalysis: Sendable, Equatable, Codable {
    public enum Character: String, Sendable, Codable {
        /// The neutral axis is nearly unchanged: a colour-only or subtle look.
        case nearIdentity = "near-identity"
        /// A tonal change that is not a log conversion.
        case creative
        /// Log black maps near 0, log mid grey near display mid grey, with a steep midtone slope and
        /// highlight codes reaching display white: the shape of a camera log to display transform.
        case logToDisplay = "log-to-display"
        /// Black lifts, white drops and the slope stays shallow: the shape of a display to log transform.
        case displayToLog = "display-to-log"

        public var title: String {
            switch self {
            case .nearIdentity: "Neutral ramp nearly unchanged"
            case .creative: "Creative tone change"
            case .logToDisplay: "Log to display transform"
            case .displayToLog: "Display to log transform"
            }
        }
    }

    public static let sampleCount = 65
    /// S-Log3 black (95/1023) and 18% grey (420/1023) code values, from Sony's S-Log3 definition.
    static let sLog3Black: Float = 95.0 / 1023.0
    static let sLog3Grey: Float = 420.0 / 1023.0
    /// Rec.709 display code of 18% grey.
    static let displayGrey: Float = 0.409

    public let character: Character
    /// The ramp maps S-Log3's black code near 0 and its grey code near display grey.
    /// Logs with similar codes (for example ARRI LogC3 at low contrast) can also fit.
    public let consistentWithSLog3: Bool
    /// Largest |mean output - input| over the ramp.
    public let maxIdentityDeviation: Float
    /// Largest spread between channels on the ramp (colour cast on neutrals).
    public let maxNeutralTint: Float
    public let nonMonotonic: Bool
    public let clipsShadows: Bool
    public let clipsHighlights: Bool
    public let exceedsDisplayRange: Bool
    /// Mean output at inputs 0, 1/16, ..., 1 for reports.
    public let ramp: [Float]

    public var suggestsInputTransform: Bool { character == .logToDisplay }

    public var summary: String {
        var text = character.title
        if character == .logToDisplay && consistentWithSLog3 { text += " (consistent with S-Log3)" }
        return text
    }

    public var warnings: [String] {
        var result: [String] = []
        if nonMonotonic { result.append("The neutral ramp reverses, which can band or posterise gradients.") }
        // A log-to-display transform is expected to clip sub-black codes and over-range highlights.
        if character != .logToDisplay {
            if clipsShadows { result.append("Shadows clip to black on the neutral ramp.") }
            if clipsHighlights { result.append("Highlights clip to white on the neutral ramp.") }
        }
        if exceedsDisplayRange { result.append("The neutral ramp leaves the 0-1 display range.") }
        return result
    }

    public init(character: Character, consistentWithSLog3: Bool, maxIdentityDeviation: Float, maxNeutralTint: Float,
                nonMonotonic: Bool, clipsShadows: Bool, clipsHighlights: Bool, exceedsDisplayRange: Bool,
                ramp: [Float]) {
        self.character = character
        self.consistentWithSLog3 = consistentWithSLog3
        self.maxIdentityDeviation = maxIdentityDeviation
        self.maxNeutralTint = maxNeutralTint
        self.nonMonotonic = nonMonotonic
        self.clipsShadows = clipsShadows
        self.clipsHighlights = clipsHighlights
        self.exceedsDisplayRange = exceedsDisplayRange
        self.ramp = ramp
    }

    /// Probes `transform` with neutral inputs (t, t, t) for t from 0 to 1.
    init(ramp transform: (SIMD3<Float>) -> SIMD3<Float>) {
        let count = Self.sampleCount
        let last = Float(count - 1)
        let outputs = (0..<count).map { transform(SIMD3(repeating: Float($0) / last)) }
        let means = outputs.map { ($0.x + $0.y + $0.z) / 3 }
        func mean(at t: Float) -> Float {
            let output = transform(SIMD3(repeating: t))
            return (output.x + output.y + output.z) / 3
        }

        var deviation: Float = 0
        var tint: Float = 0
        var outside = false
        for (index, output) in outputs.enumerated() {
            deviation = max(deviation, abs(means[index] - Float(index) / last))
            tint = max(tint, output.max() - output.min())
            if output.min() < -0.002 || output.max() > 1.002 || !output.x.isFinite || !output.y.isFinite
                || !output.z.isFinite { outside = true }
        }
        var reverses = false
        for index in 1..<count {
            let step = outputs[index] - outputs[index - 1]
            if step.min() < -0.002 { reverses = true }
        }
        let flatShadows = means.prefix { $0 <= means[0] + 0.001 }.count
        let flatHighlights = means.reversed().prefix { $0 >= means[count - 1] - 0.001 }.count
        let shadowsClip = means[0] <= 0.02 && flatShadows >= 3
        let highlightsClip = means[count - 1] >= 0.98 && flatHighlights >= 3

        // Input code where the output reaches display mid grey, by linear search on a fine ramp.
        var midInput: Float?
        var previous = mean(at: 0)
        for step in 1...256 {
            let t = Float(step) / 256
            let value = mean(at: t)
            if previous < Self.displayGrey && value >= Self.displayGrey {
                let fraction = (Self.displayGrey - previous) / max(1e-6, value - previous)
                midInput = (Float(step - 1) + fraction) / 256
                break
            }
            previous = value
        }
        // Thresholds were checked against Lutty's own S-Log3 renderings (Neutral, Standard, Punchy), an
        // ARRI LogC3 rendering and pivoted S-curves up to slope 2.5, which must stay creative.
        var character: Character
        if deviation < 0.02 {
            character = .nearIdentity
        } else if let mid = midInput, (0.3...0.6).contains(mid), mean(at: 0.06) <= 0.02,
                  mean(at: 0.6) >= 0.8, mean(at: 0.75) >= 0.95,
                  (mean(at: min(1, mid + 0.04)) - mean(at: max(0, mid - 0.04))) / 0.08 >= 1.6 {
            character = .logToDisplay
        } else if means[0] >= 0.05, means[count - 1] <= 0.8, means[count - 1] - means[0] <= 0.75 {
            character = .displayToLog
        } else {
            character = .creative
        }
        if reverses && character == .nearIdentity { character = .creative }
        let fitsSLog3 = character == .logToDisplay && mean(at: Self.sLog3Black) <= 0.03
            && abs(mean(at: Self.sLog3Grey) - Self.displayGrey) <= 0.05
        self.init(character: character, consistentWithSLog3: fitsSLog3, maxIdentityDeviation: deviation,
                  maxNeutralTint: tint, nonMonotonic: reverses, clipsShadows: shadowsClip,
                  clipsHighlights: highlightsClip, exceedsDisplayRange: outside,
                  ramp: stride(from: 0, to: count, by: 4).map { means[$0] })
    }
}

extension Grade {
    /// Plain-language warnings about how the chosen LUTs combine with the input profile.
    /// They are derived from the stored analyses, so they cost nothing to recompute.
    public var lutWarnings: [String] {
        var warnings: [String] = []
        if input.isLog, let technical = technicalLook, technical.canBeTechnical, let analysis = technical.analysis,
           !analysis.suggestsInputTransform {
            warnings.append("Input Style “\(technical.title)” does not look like a log-to-display transform "
                + "(\(analysis.summary.lowercased())), so the picture may stay flat or look wrong.")
        }
        if let look, look.analysis?.suggestsInputTransform == true {
            if input.isLog && rendersScene {
                warnings.append("“\(look.title)” looks like a log-to-display transform, and Lutty's built-in rendering "
                    + "already converts the log input. Using both doubles the log transform: choose it under "
                    + "Input Style instead, or choose a creative style.")
            } else if input.isLog {
                warnings.append("The Input Style and “\(look.title)” both look like log-to-display transforms, "
                    + "so the log conversion is applied twice.")
            } else {
                warnings.append("“\(look.title)” looks like a log-to-display transform, but the input is display "
                    + "Rec.709. For log footage, set Input to the camera log profile and use it as the Input Style.")
            }
        }
        return warnings
    }
}
