import CoreImage
import Foundation
import simd

/// A Style Control that Auto can set. Noise Reduction, Sharpness, Definition, Saturation and Vignette are
/// creative or content-dependent, so Auto leaves them as they are.
public enum StyleAutoControl: String, CaseIterable, Codable, Identifiable, Sendable {
    case exposure, brilliance, contrast, highlights, shadows, blackPoint, vibrance, warmth, tint

    public var id: Self { self }

    public var title: String {
        switch self {
        case .exposure: "Exposure"
        case .brilliance: "Brilliance"
        case .contrast: "Contrast"
        case .highlights: "Highlights"
        case .shadows: "Shadows"
        case .blackPoint: "Black Point"
        case .vibrance: "Vibrance"
        case .warmth: "Warmth"
        case .tint: "Tint"
        }
    }

    public var keyPath: WritableKeyPath<PictureAdjustments, Double> {
        switch self {
        case .exposure: \.exposure
        case .brilliance: \.brilliance
        case .contrast: \.contrast
        case .highlights: \.highlights
        case .shadows: \.shadows
        case .blackPoint: \.blackPoint
        case .vibrance: \.vibrance
        case .warmth: \.warmth
        case .tint: \.tint
        }
    }

    /// The increment the control's slider saves, which Auto rounds to so its results edit cleanly.
    public var step: Double { self == .exposure ? 0.05 : 0.01 }

    public static let tone: Set<Self> = [.exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint]
    /// White balance: Warmth (temperature) and Tint.
    public static let temperature: Set<Self> = [.warmth, .tint]
    public static let color: Set<Self> = temperature.union([.vibrance])
    public static let all = Set(allCases)

    /// Parses a comma-separated list of control names or the groups `all`, `tone`, `color` and `temperature`.
    public static func parse(_ list: String) throws -> Set<Self> {
        var result: Set<Self> = []
        for raw in list.split(separator: ",") {
            let name = raw.trimmingCharacters(in: .whitespaces)
            switch name.lowercased() {
            case "all": result.formUnion(all)
            case "tone": result.formUnion(tone)
            case "color", "colour": result.formUnion(color)
            case "temperature", "white-balance", "whitebalance": result.formUnion(temperature)
            case "black-point", "blackpoint": result.insert(.blackPoint)
            default:
                guard let control = allCases.first(where: { $0.rawValue.lowercased() == name.lowercased() }) else {
                    throw LuttyError.message("Unknown Style Control \(name). Use all, tone, color, temperature or "
                        + allCases.map(\.rawValue).joined(separator: ", ") + ".")
                }
                result.insert(control)
            }
        }
        guard !result.isEmpty else { throw LuttyError.message("Choose at least one Style Control.") }
        return result
    }
}

/// How Auto estimates Style Controls. Each method is a plain, documented heuristic over the picture's measured
/// brightness and colour. None of them reproduces any camera maker's or other application's proprietary tuning.
public enum StyleAutoMethod: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Key-aware exposure, gray-world white balance over near-neutral areas, and tone repair from percentiles.
    case balanced
    /// Balanced at half strength, for pictures that only need a nudge.
    case subtle
    /// Histogram levels: median to middle gray, black and white stretch, and white balance from the brightest
    /// unclipped areas (white patch).
    case levels

    public static let standard: Self = .balanced

    public var id: Self { self }

    public var title: String {
        switch self {
        case .balanced: "Balanced"
        case .subtle: "Subtle"
        case .levels: "Levels"
        }
    }

    public var summary: String {
        switch self {
        case .balanced:
            "Brings the average brightness toward middle gray while keeping dark and bright scenes in character, "
                + "removes part of a colour cast measured on near-neutral areas, and recovers clipped highlights "
                + "and blocked shadows."
        case .subtle:
            "The Balanced estimate at half strength."
        case .levels:
            "Moves the median to middle gray, stretches the darkest and brightest tones toward black and white, "
                + "and balances colour on the brightest areas that are not clipped."
        }
    }

    /// The controls the method estimates. Others keep their current values.
    public var controls: Set<StyleAutoControl> {
        switch self {
        case .balanced, .subtle: StyleAutoControl.all
        case .levels: [.exposure, .contrast, .highlights, .blackPoint, .warmth, .tint]
        }
    }
}

/// An Auto result: editable Style Control values and the measurement behind each.
public struct StyleAutoEstimate: Codable, Equatable, Sendable {
    public struct Note: Codable, Equatable, Sendable {
        public let control: StyleAutoControl
        public let value: Double
        public let reason: String

        public init(control: StyleAutoControl, value: Double, reason: String) {
            self.control = control
            self.value = value
            self.reason = reason
        }
    }

    public struct Measurement: Codable, Equatable, Sendable {
        public var sampleCount = 0
        /// Linear luminance, 0...1 for diffuse white.
        public var logAverage = 0.0
        public var median = 0.0
        /// Encoded (Rec.709) luminance percentiles after the estimated exposure.
        public var darkest = 0.0
        public var shadows = 0.0
        public var midtones = 0.0
        public var brightest = 0.0
        public var clipped = 0.0
        /// The share of the frame that looked neutral enough to judge white balance on.
        public var neutralShare = 0.0
        /// The average colour of those areas, normalized to green.
        public var neutralBalance: [Double] = [1, 1, 1]
        public var saturation = 0.0

        public init(
            sampleCount: Int = 0,
            logAverage: Double = 0.0,
            median: Double = 0.0,
            darkest: Double = 0.0,
            shadows: Double = 0.0,
            midtones: Double = 0.0,
            brightest: Double = 0.0,
            clipped: Double = 0.0,
            neutralShare: Double = 0.0,
            neutralBalance: [Double] = [1, 1, 1],
            saturation: Double = 0.0
        ) {
            self.sampleCount = sampleCount
            self.logAverage = logAverage
            self.median = median
            self.darkest = darkest
            self.shadows = shadows
            self.midtones = midtones
            self.brightest = brightest
            self.clipped = clipped
            self.neutralShare = neutralShare
            self.neutralBalance = neutralBalance
            self.saturation = saturation
        }
    }

    public let method: StyleAutoMethod
    public let controls: Set<StyleAutoControl>
    public let adjustments: PictureAdjustments
    public let notes: [Note]
    public let measurement: Measurement

    public init(
        method: StyleAutoMethod,
        controls: Set<StyleAutoControl>,
        adjustments: PictureAdjustments,
        notes: [Note],
        measurement: Measurement
    ) {
        self.method = method
        self.controls = controls
        self.adjustments = adjustments
        self.notes = notes
        self.measurement = measurement
    }

    /// The controls' current values with the requested ones replaced by this estimate, optionally shifted by
    /// `autoBias` for those estimated controls only. Controls the method did not estimate, and every control
    /// outside `requested`, keep their current values.
    public func applying(to current: PictureAdjustments,
                         controls requested: Set<StyleAutoControl> = StyleAutoControl.all,
                         autoBias: AutoBias? = nil) -> PictureAdjustments {
        var result = current
        let appliedControls = requested.intersection(controls)
        for control in StyleAutoControl.allCases where appliedControls.contains(control) {
            result[keyPath: control.keyPath] = adjustments[keyPath: control.keyPath]
        }
        let plain = result
        if let autoBias, !autoBias.isEmpty {
            result = autoBias.applying(to: result, onlyControls: appliedControls)
        }
        result.autoTweaks.record(controls: appliedControls, withoutBias: plain, withBias: result)
        return result
    }

    public func note(for control: StyleAutoControl) -> Note? {
        notes.first { $0.control == control }
    }
}

public enum StyleAutoEstimator {
    private static let weights = SIMD3<Double>(0.2126, 0.7152, 0.0722)

    /// Estimates Style Controls from linear Rec.709 samples of the picture as it reaches the controls (after
    /// input normalization, Auto and crop, before looks and style layers).
    public static func estimate(samples: [SIMD3<Float>], method: StyleAutoMethod = .standard) -> StyleAutoEstimate {
        let pixels = samples.compactMap { sample -> SIMD3<Double>? in
            let value = SIMD3<Double>(sample)
            guard value.x.isFinite, value.y.isFinite, value.z.isFinite else { return nil }
            return simd_max(value, .zero)
        }
        var measurement = StyleAutoEstimate.Measurement()
        measurement.sampleCount = pixels.count
        let luma = pixels.map { dot($0, weights) }.sorted()
        guard !luma.isEmpty, percentile(luma, 0.99) > 0.003 else {
            return StyleAutoEstimate(method: method, controls: method.controls, adjustments: PictureAdjustments(),
                                     notes: [], measurement: measurement)
        }
        measurement.logAverage = exp(luma.reduce(0.0) { $0 + log(max($1, 0.001)) } / Double(luma.count))
        measurement.median = percentile(luma, 0.5)

        var values = PictureAdjustments()
        var notes: [StyleAutoEstimate.Note] = []
        func set(_ control: StyleAutoControl, _ value: Double, _ reason: String) {
            let rounded = StyleControlScale.multiple((value / control.step).rounded(), of: control.step)
            let kept = abs(rounded) < control.step * 1.5 ? 0 : rounded
            values[keyPath: control.keyPath] = kept
            notes.append(.init(control: control, value: kept, reason: reason))
        }

        switch method {
        case .balanced, .subtle:
            balanced(pixels, luma: luma, measurement: &measurement, set: set)
        case .levels:
            levels(pixels, luma: luma, measurement: &measurement, set: set)
        }

        if method == .subtle {
            let full = values
            values = PictureAdjustments()
            notes = notes.map { note in
                let control = note.control
                let half = StyleControlScale.multiple((full[keyPath: control.keyPath] / 2 / control.step).rounded(),
                                                      of: control.step)
                values[keyPath: control.keyPath] = half
                return .init(control: control, value: half, reason: note.reason + " Subtle applies half.")
            }
        }
        return StyleAutoEstimate(method: method, controls: method.controls, adjustments: values,
                                 notes: notes.sorted { order($0.control) < order($1.control) },
                                 measurement: measurement)
    }

    // MARK: Balanced

    private static func balanced(_ pixels: [SIMD3<Double>], luma: [Double],
                                 measurement: inout StyleAutoEstimate.Measurement,
                                 set: (StyleAutoControl, Double, String) -> Void) {
        // White balance: average the near-neutral, well-exposed areas (gray world restricted to plausible
        // neutrals) and remove part of the cast, so sunsets and tungsten interiors keep some of their mood.
        // Neutrality is judged after removing the frame's overall cast, so a strong uniform cast still counts
        // as neutral while genuinely colourful objects are left out.
        let low = percentile(luma, 0.05), high = percentile(luma, 0.97)
        func usable(_ pixel: SIMD3<Double>, _ y: Double) -> Bool {
            let peak = pixel.max()
            return y >= max(low, 0.004) && y <= high && peak < 0.95 && peak > 0
        }
        var overall = SIMD3<Double>.zero, overallCount = 0.0
        for pixel in pixels {
            let y = dot(pixel, weights)
            guard usable(pixel, y) else { continue }
            overall += pixel / max(y, 0.001)
            overallCount += 1
        }
        let cast = simd_max(overall / max(overallCount, 1), SIMD3(repeating: 1e-4))
        var sum = SIMD3<Double>.zero, total = 0.0
        for pixel in pixels {
            let y = dot(pixel, weights)
            guard usable(pixel, y) else { continue }
            let balanced = pixel / cast
            let peak = balanced.max()
            guard peak > 0 else { continue }
            let chroma = (peak - balanced.min()) / peak
            let weight = 1 - smoothstep(0.10, 0.35, chroma)
            guard weight > 0 else { continue }
            sum += pixel / max(y, 0.001) * weight
            total += weight
        }
        let share = total / Double(pixels.count)
        measurement.neutralShare = share
        if total > 1e-6 {
            let average = sum / total
            measurement.neutralBalance = [average.x / average.y, 1, average.z / average.y]
            let confidence = smoothstep(0.03, 0.35, share)
            let strength = 0.6 * confidence
            temperature(average: average, strength: strength, limit: (0.5, 0.3),
                        source: "Near-neutral areas (\(percent(share)) of the frame)", set: set)
        } else {
            set(.warmth, 0, "No near-neutral areas to judge white balance on.")
            set(.tint, 0, "No near-neutral areas to judge white balance on.")
        }

        // Exposure: move the log-average toward a key-aware target. A low-key (night) scene keeps a darker
        // target and a high-key (snow) scene a brighter one, so neither is pulled to gray.
        // A dark frame only counts as low key when it also holds real highlights (lamps, a lit window); a dark
        // frame without them is underexposed and is brightened.
        let logAverage = measurement.logAverage
        let p99 = percentile(luma, 0.99)
        let key = (logAverage * max(measurement.median, 0.002)).squareRoot()
        let lowKey = (1 - smoothstep(0.005, 0.05, key)) * smoothstep(0.3, 0.7, p99)
        let highKey = smoothstep(0.28, 0.65, key)
        let target = 0.18 * exp2(-2.5 * lowKey + 1.0 * highKey)
        var stops = min(2, max(-2, log2(target / max(logAverage, 0.001)) * 0.7))
        var exposureReason = "The average brightness is \(stopsText(log2(logAverage / 0.18))) from middle gray"
        if lowKey > 0.5 { exposureReason += "; it reads as a dark scene, so it stays dark" }
        if highKey > 0.5 { exposureReason += "; it reads as a bright scene, so it stays bright" }
        if stops > 0, p99 > 0.01 {
            // Allow a quarter stop of overshoot for Highlights to recover; beyond that brightening would clip.
            let limit = max(0, log2(0.98 / p99) + 0.25)
            if limit < stops {
                stops = limit
                exposureReason += ", limited to protect the brightest areas; Shadows lifts the darker subject"
            }
        }
        set(.exposure, stops, exposureReason + ".")

        let gain = exp2(StyleControlScale.multiple((stops / 0.05).rounded(), of: 0.05))
        let encoded = luma.map { encode($0 * gain) }
        let darkest = percentile(encoded, 0.01), shadows = percentile(encoded, 0.10)
        let floor5 = percentile(encoded, 0.05), median = percentile(encoded, 0.5)
        let ceiling95 = percentile(encoded, 0.95), brightest = percentile(encoded, 0.98)
        let clipped = Double(encoded.filter { $0 >= 0.98 }.count) / Double(encoded.count)
        measurement.darkest = darkest
        measurement.shadows = shadows
        measurement.midtones = median
        measurement.brightest = brightest
        measurement.clipped = clipped

        let highlightNeed = max(min(1, max(0, (brightest - 0.86) / 0.14)), min(1, clipped * 4))
        set(.highlights, -0.55 * highlightNeed, highlightNeed > 0
            ? "The brightest 2% reach \(percent(brightest)) of white and \(percent(clipped)) of the frame is clipped."
            : "Highlights have headroom.")

        let shadowNeed = min(1, max(0, (0.16 - shadows) / 0.16)) * (1 - 0.7 * lowKey)
        set(.shadows, 0.5 * shadowNeed, shadowNeed > 0
            ? "The darkest 10% sit at \(percent(shadows)) or below."
            : "Shadows are open.")

        let veil = min(1, max(0, (darkest - 0.05) / 0.15))
        set(.blackPoint, 0.5 * veil, veil > 0
            ? "The darkest tones only reach \(percent(darkest)), which looks hazy."
            : "Blacks are already deep.")

        let spread = ceiling95 - floor5
        let flat = min(1, max(0, (0.6 - spread) / 0.4))
        set(.contrast, 0.35 * flat, flat > 0
            ? "Tones span only \(percent(spread)) of the range between the 5th and 95th percentiles."
            : "Tonal range is already wide.")

        var brilliance = 0.3 * (0.45 - median) / 0.25
        if spread > 0.8 { brilliance += 0.1 * min(1, (spread - 0.8) / 0.2) }
        brilliance = min(0.35, max(-0.15, brilliance))
        set(.brilliance, brilliance, brilliance > 0
            ? "Midtones sit at \(percent(median)) after exposure" + (spread > 0.8 ? " in a high-contrast frame." : ".")
            : "Midtones are bright enough.")

        var chroma = 0.0, counted = 0.0
        for pixel in pixels {
            guard (0.15...0.9).contains(encode(dot(pixel, weights) * gain)) else { continue }
            let peak = pixel.max()
            guard peak > 0 else { continue }
            chroma += (peak - pixel.min()) / peak
            counted += 1
        }
        let saturation = counted > 0 ? chroma / counted : 0
        measurement.saturation = saturation
        let muted = min(1, max(0, (0.25 - saturation) / 0.25))
        set(.vibrance, 0.25 * muted, muted > 0
            ? "Colours are muted (average saturation \(percent(saturation)))."
            : "Colours are already lively.")
    }

    // MARK: Levels

    private static func levels(_ pixels: [SIMD3<Double>], luma: [Double],
                               measurement: inout StyleAutoEstimate.Measurement,
                               set: (StyleAutoControl, Double, String) -> Void) {
        // White patch: the brightest areas that are not clipped are assumed to be white or light gray.
        let threshold = percentile(luma, 0.97)
        var sum = SIMD3<Double>.zero, total = 0.0
        for pixel in pixels {
            let y = dot(pixel, weights)
            let peak = pixel.max()
            guard y >= threshold, peak < 0.98, peak > 0, y > 0.01 else { continue }
            let chroma = (peak - pixel.min()) / peak
            let weight = 1 - smoothstep(0.25, 0.5, chroma)
            guard weight > 0 else { continue }
            sum += pixel / max(y, 0.001) * weight
            total += weight
        }
        let share = total / Double(pixels.count)
        measurement.neutralShare = share
        if total > 1e-6 {
            let average = sum / total
            measurement.neutralBalance = [average.x / average.y, 1, average.z / average.y]
            temperature(average: average, strength: 0.8 * smoothstep(0.002, 0.02, share), limit: (0.6, 0.35),
                        source: "The brightest unclipped areas", set: set)
        } else {
            set(.warmth, 0, "The brightest areas are clipped or strongly coloured.")
            set(.tint, 0, "The brightest areas are clipped or strongly coloured.")
        }

        let median = max(measurement.median, 0.001)
        var stops = min(2, max(-2, log2(0.18 / median)))
        var reason = "The median brightness is \(stopsText(log2(median / 0.18))) from middle gray"
        let p99 = percentile(luma, 0.99)
        if stops > 0, p99 > 0.01 {
            let limit = max(0, log2(0.98 / p99) + 0.25)
            if limit < stops {
                stops = limit
                reason += ", limited so the brightest areas do not clip"
            }
        }
        set(.exposure, stops, reason + ".")

        let gain = exp2(StyleControlScale.multiple((stops / 0.05).rounded(), of: 0.05))
        let encoded = luma.map { encode($0 * gain) }
        let darkest = percentile(encoded, 0.01), floor5 = percentile(encoded, 0.05)
        let ceiling95 = percentile(encoded, 0.95), brightest = percentile(encoded, 0.99)
        let clipped = Double(encoded.filter { $0 >= 0.98 }.count) / Double(encoded.count)
        measurement.darkest = darkest
        measurement.shadows = percentile(encoded, 0.10)
        measurement.midtones = percentile(encoded, 0.5)
        measurement.brightest = brightest
        measurement.clipped = clipped

        let lift = min(1, max(0, (darkest - 0.02) / 0.15))
        set(.blackPoint, 0.7 * lift, lift > 0 ? "The black level sits at \(percent(darkest)); set it to black."
                                             : "Black already reaches black.")
        let spread = ceiling95 - floor5
        let stretch = min(1, max(0, (0.8 - spread) / 0.5))
        set(.contrast, 0.5 * stretch, stretch > 0 ? "Stretch \(percent(spread)) of tonal range toward full range."
                                                 : "Tones already fill the range.")
        let over = min(1, max(0, (brightest - 0.97) / 0.03))
        set(.highlights, -0.4 * over, over > 0 ? "The brightest 1% are at \(percent(brightest)) of white."
                                              : "Highlights have headroom.")
    }

    // MARK: Shared

    /// Converts a measured neutral (normalized to luminance) into Warmth and Tint using the picture kernel's own
    /// white-balance gains, so the slider values cancel the measured cast by `strength`.
    private static func temperature(average: SIMD3<Double>, strength: Double, limit: (warmth: Double, tint: Double),
                                    source: String, set: (StyleAutoControl, Double, String) -> Void) {
        guard strength >= 0.05 else {
            set(.warmth, 0, "Too little of the frame looks neutral to judge white balance.")
            set(.tint, 0, "Too little of the frame looks neutral to judge white balance.")
            return
        }
        let safe = simd_max(average, SIMD3(repeating: 1e-4))
        // Gains that would make the average neutral, as ratios.
        let redOverBlue = pow(safe.z / safe.x, strength)
        let greenOverMagenta = pow((safe.x * safe.z).squareRoot() / safe.y, strength)
        // Warmth: (1 + 0.20 w) / (1 - 0.22 w) = redOverBlue.
        let warmth = (redOverBlue - 1) / (0.20 + 0.22 * redOverBlue)
        // Tint: (1 - 0.08 m) / (1 + 0.20 m) = greenOverMagenta.
        let tint = (1 - greenOverMagenta) / (0.08 + 0.20 * greenOverMagenta)
        let warm = min(limit.warmth, max(-limit.warmth, warmth))
        let magenta = min(limit.tint, max(-limit.tint, tint))
        let cast = safe.x > safe.z ? "warm" : "cool"
        set(.warmth, warm, abs(warm) >= 0.015
            ? "\(source) lean \(cast) (red to blue \(ratio(safe.x / safe.z))); \(percent(strength)) of the cast is removed."
            : "\(source) are close to neutral.")
        let green = safe.y > (safe.x * safe.z).squareRoot()
        set(.tint, magenta, abs(magenta) >= 0.015
            ? "\(source) lean \(green ? "green" : "magenta"); \(percent(strength)) of the cast is removed."
            : "\(source) show no green or magenta cast.")
    }

    /// Rec.709 encoding, matching the working space the controls act in.
    static func encode(_ linear: Double) -> Double {
        let x = max(0, linear)
        return x < 0.018 ? 4.5 * x : 1.099 * pow(x, 0.45) - 0.099
    }

    static func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let index = Double(sorted.count - 1) * min(1, max(0, fraction))
        let lower = Int(index)
        let upper = min(sorted.count - 1, lower + 1)
        return sorted[lower] + (index - Double(lower)) * (sorted[upper] - sorted[lower])
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(1, max(0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3 - 2 * t)
    }

    private static func order(_ control: StyleAutoControl) -> Int {
        StyleAutoControl.allCases.firstIndex(of: control) ?? 0
    }

    private static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }

    private static func ratio(_ value: Double) -> String {
        String(format: "%.2f", value)
    }

    private static func stopsText(_ stops: Double) -> String {
        let rounded = (stops * 10).rounded() / 10
        if abs(rounded) < 0.05 { return "within 0.1 stop" }
        return String(format: "%.1f stops %@", abs(rounded), rounded < 0 ? "below" : "above")
    }
}

public extension GradeEngine {
    /// The grade the controls are measured under: the current input, Auto, geometry and crop, with the Style
    /// Controls at neutral and without looks, style layers or text. Measuring at neutral makes Auto repeatable:
    /// running it twice gives the same values.
    static func styleControlMeasurementGrade(_ grade: Grade) -> Grade {
        var measured = grade
        measured.picture = PictureAdjustments()
        measured.autoBias = nil
        measured.look = nil
        measured.styleLayers = []
        measured.textOverlays = []
        return measured
    }

    /// Estimates Style Controls for an image already rendered with `styleControlMeasurementGrade`.
    func estimateStyleControls(in image: CIImage, method: StyleAutoMethod = .standard) -> StyleAutoEstimate {
        StyleAutoEstimator.estimate(samples: styleControlSamples(image), method: method)
    }

    /// Estimates Style Controls for a still or a video frame. `editedTime` picks the video frame on the edited
    /// timeline; without it the middle of the edited timeline is used, so cuts and gaps move the default frame.
    func estimateStyleControls(source: URL, grade: Grade, method: StyleAutoMethod = .standard,
                               editedTime: Double? = nil) async throws -> StyleAutoEstimate {
        try await estimateStyleControls(source: source, grade: grade, method: method, editedTime: editedTime, stills: HeldStills())
    }

    internal func estimateStyleControls(source: URL, grade: Grade, method: StyleAutoMethod, editedTime: Double? = nil,
                                        stills: HeldStills) async throws -> StyleAutoEstimate {
        let image = try await gradedImage(source: source, grade: Self.styleControlMeasurementGrade(grade),
                                          editedTime: editedTime, stills: stills)
        try Task.checkCancellation()
        return estimateStyleControls(in: image, method: method)
    }

    /// The picture under `grade` without its text: a still, or the video frame at `editedTime` (the middle without one).
    internal func gradedImage(source: URL, grade: Grade, editedTime: Double?, stills: HeldStills) async throws -> CIImage {
        var grade = grade
        grade.textOverlays = []
        if Self.isVideo(source) {
            let time: Double
            if let editedTime, editedTime.isFinite {
                time = max(0, editedTime)
            } else {
                let sourceDuration = try await Self.videoInfo(source).duration
                time = grade.timeline.duration(sourceDuration: sourceDuration) * 0.5
            }
            return try await captureVideoFrame(from: source, at: time, with: grade).image
        }
        // Develop the RAW for the measured input, as the viewer and Auto do: scene RAW develops linear.
        let input = grade.input.supported(for: source)
        if input != grade.input { grade.autoAdjustment = nil }
        grade.input = input
        let still = try stills.open(source, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input, engine: self)
        let mode = grade.autoMode.resolved(for: source, input: grade.input)
        if mode != .off, grade.autoAdjustment?.mode != mode {
            grade.technicalLook = nil
            grade.autoAdjustment = measureAuto(still, with: grade, mode: mode, scope: .still)
        }
        return render(still, with: try await preparedGrade(for: source, with: grade), includeText: false)
    }

    internal func styleControlSamples(_ image: CIImage) -> [SIMD3<Float>] {
        let extent = image.extent
        guard !extent.isInfinite, extent.width >= 1, extent.height >= 1,
              extent.width.isFinite, extent.height.isFinite else { return [] }
        let scale = min(1, 256 / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        var proxy = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        if scale < 1 {
            proxy = proxy.applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": Double(height) / extent.height,
                "inputAspectRatio": (Double(width) / extent.width) / (Double(height) / extent.height),
            ])
        }
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { samples in
            context.render(proxy, toBitmap: samples.baseAddress!, rowBytes: width * 4 * MemoryLayout<Float>.size,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: Self.rec709)
        }
        return Self.linearSamples(from: pixels)
    }
}
