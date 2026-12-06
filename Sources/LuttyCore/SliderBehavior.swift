import Foundation

/// Display unit and scaling for a linear value slider (`UX-203`).
public enum SliderValueUnit: Equatable, Sendable {
    /// Percentage readout. `displayScale` is `100` for fraction-backed ranges (such as `0...1` or `0.005...0.2`)
    /// and `1` for ranges already expressed in `0...100`.
    case percent(displayScale: Double = 100)
    case decibels
    case degrees
    case seconds
    case ev
    case pixels
    case multiplier
    case plain
    case custom(suffix: String, displayScale: Double = 1)

    /// Factor multiplying a stored model value to produce the displayed numeric value.
    public var displayScale: Double {
        switch self {
        case .percent(let scale): scale
        case .custom(_, let scale): scale
        case .decibels, .degrees, .seconds, .ev, .pixels, .multiplier, .plain: 1
        }
    }

    /// Canonical suffix appended when formatting numbers for this unit.
    public var suffix: String {
        switch self {
        case .percent: "%"
        case .decibels: " dB"
        case .degrees: "°"
        case .seconds: " s"
        case .ev: " EV"
        case .pixels: " px"
        case .multiplier: "×"
        case .plain: ""
        case .custom(let suffix, _): suffix
        }
    }

    /// Infers a unit from a sample formatted readout (such as `readout(resetTo)`) and the slider's value range.
    public static func infer(fromSampleReadout sample: String, range: ClosedRange<Double>) -> SliderValueUnit {
        let trimmed = sample.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .plain }
        let lowered = trimmed.lowercased()

        if trimmed.contains("%") {
            let isFractionBacked = abs(range.lowerBound) <= 2.0 && abs(range.upperBound) <= 2.0
            return .percent(displayScale: isFractionBacked ? 100 : 1)
        }
        if lowered.hasSuffix("db") {
            return .decibels
        }
        if trimmed.hasSuffix("°") || lowered.hasSuffix("deg") {
            return .degrees
        }
        if lowered.hasSuffix("ev") {
            return .ev
        }
        if lowered.hasSuffix("px") {
            return .pixels
        }
        if trimmed.hasSuffix("×") || lowered.hasSuffix("x") {
            return .multiplier
        }
        if !lowered.hasSuffix("ms"), lowered.hasSuffix(" s") || Self.hasTrailingSecondsUnit(lowered) {
            return .seconds
        }
        return .plain
    }

    private static func hasTrailingSecondsUnit(_ lowered: String) -> Bool {
        guard lowered.hasSuffix("s"), lowered.count >= 2 else { return false }
        let before = lowered[lowered.index(lowered.endIndex, offsetBy: -2)]
        return before.isNumber || before.isWhitespace
    }
}

/// Which bound clamped an out-of-range typed slider entry.
public enum SliderClampBound: Equatable, Sendable {
    case lower
    case upper
}

/// Outcome of parsing a direct numeric entry on a slider (`UX-203` rule 3).
public enum SliderParseResult: Equatable, Sendable {
    case exact(Double)
    case clamped(value: Double, bound: SliderClampBound)
    case invalid
}

/// Pure Option-drag fine-precision state machine (`UX-203` rule 6).
///
/// Tracks unquantized drag progress so holding `⌥` scales pointer travel by `fineFactor` (default `0.1`, i.e. 10×
/// finer) without jumping on initial Option-press or mid-drag toggle, and without quantizer deadlock on coarse steps.
public struct SliderDragMapper: Equatable, Sendable {
    public let range: ClosedRange<Double>
    public let fineFactor: Double
    public private(set) var isDragging = false
    private var lastProposed: Double?
    private var accumulatedValue: Double = 0
    private var usedFineMode = false

    public init(range: ClosedRange<Double>, fineFactor: Double = 0.1) {
        self.range = range
        self.fineFactor = fineFactor > 0 && fineFactor.isFinite ? fineFactor : 0.1
    }

    public mutating func begin(currentValue: Double) {
        isDragging = true
        lastProposed = nil
        accumulatedValue = clamp(currentValue)
        usedFineMode = false
    }

    public mutating func update(proposed: Double, currentValue: Double, optionHeld: Bool) -> Double {
        guard proposed.isFinite else { return clamp(currentValue) }
        if !isDragging {
            begin(currentValue: currentValue)
        }
        let clampedProposed = clamp(proposed)
        guard let previous = lastProposed else {
            lastProposed = clampedProposed
            if optionHeld {
                usedFineMode = true
                accumulatedValue = clamp(currentValue)
            } else {
                accumulatedValue = clampedProposed
            }
            return accumulatedValue
        }

        let delta = clampedProposed - previous
        lastProposed = clampedProposed

        if optionHeld {
            usedFineMode = true
            accumulatedValue = clamp(accumulatedValue + delta * fineFactor)
        } else if usedFineMode {
            // Continue 1:1 from the fine-adjusted position so releasing Option mid-drag never jumps.
            accumulatedValue = clamp(accumulatedValue + delta)
        } else {
            accumulatedValue = clampedProposed
        }
        return accumulatedValue
    }

    public mutating func end() {
        isDragging = false
        lastProposed = nil
        usedFineMode = false
    }

    private func clamp(_ value: Double) -> Double {
        let bounded = min(range.upperBound, max(range.lowerBound, value.isFinite ? value : range.lowerBound))
        return bounded == 0 ? 0 : bounded
    }
}

/// Accumulates smooth trackpad and discrete mouse-wheel scroll deltas into integer slider step counts (`UX-203` rule 2).
///
/// Inspects both `deltaY` and `deltaX` because macOS converts `Shift + scroll wheel` into horizontal scroll deltas.
public struct SliderScrollAccumulator: Equatable, Sendable {
    public let preciseThreshold: Double
    private var remainder: Double = 0

    public init(preciseThreshold: Double = 10.0) {
        self.preciseThreshold = preciseThreshold > 0 && preciseThreshold.isFinite ? preciseThreshold : 10.0
    }

    public mutating func reset() {
        remainder = 0
    }

    /// Returns the number of slider steps to nudge (`+` increases, `-` decreases), already scaled by `10` when `shiftHeld`.
    public mutating func consume(deltaX: Double, deltaY: Double, isPrecise: Bool, shiftHeld: Bool) -> Int {
        let primary = abs(deltaY) >= abs(deltaX) ? deltaY : deltaX
        guard primary != 0, primary.isFinite else { return 0 }

        let multiplier = shiftHeld ? 10 : 1
        if !isPrecise {
            remainder = 0
            let notches = primary > 0 ? max(1, Int(primary.rounded())) : min(-1, Int(primary.rounded()))
            return notches * multiplier
        }

        if remainder != 0 && (remainder > 0) != (primary > 0) {
            remainder = 0
        }
        remainder += primary
        let steps = Int((remainder / preciseThreshold).rounded(.towardZero))
        if steps != 0 {
            remainder -= Double(steps) * preciseThreshold
        }
        return steps * multiplier
    }
}

/// Pure UX-203 slider rules shared across `LuttyInlineSliderRow` and unit tests:
/// step resolution, grid nudging, honest readout precision, numeric entry with units and clamping, and knob hit-testing.
public enum SliderBehavior: Sendable {
    private static let candidateQuantizeSteps: [Double] = [
        0.0005, 0.001, 0.002, 0.005, 0.01, 0.02, 0.025, 0.05, 0.1, 0.2, 0.25, 0.5, 1.0, 2.0, 5.0, 10.0,
    ]

    /// Resolves the canonical single-step increment for keyboard and scroll nudges.
    /// Precedence: explicit `step`, then step inferred from `quantize`, then a clean `~span / 100` step.
    public static func resolveStep(
        explicit: Double?,
        range: ClosedRange<Double>,
        resetTo: Double,
        quantize: ((Double) -> Double)? = nil
    ) -> Double {
        if let explicit, explicit > 0, explicit.isFinite {
            return explicit
        }
        let span = range.upperBound - range.lowerBound
        guard span > 0, span.isFinite else { return 1 }

        if let quantize {
            let anchor = min(range.upperBound, max(range.lowerBound, resetTo.isFinite ? resetTo : range.lowerBound))
            let base = quantize(anchor)
            let roomUp = range.upperBound - base
            let roomDown = base - range.lowerBound
            let dir: Double = roomUp >= roomDown ? 1 : -1

            for candidate in candidateQuantizeSteps where candidate <= span {
                let probe = base + dir * candidate
                guard range.contains(probe) else { continue }
                let snapped = quantize(probe)
                let diff = abs(snapped - base)
                guard diff > 1e-9 else { continue }
                // Confirm `quantize` actually collapses sub-step perturbations rather than acting as identity.
                let subProbe = base + dir * (diff * 0.1)
                if abs(quantize(subProbe) - base) < 1e-9 {
                    return cleanStep(diff)
                }
            }
        }

        return niceLinearStep(forSpan: span)
    }

    /// Moves `value` by `steps` increments along a grid anchored at `anchor` (the slider's default), avoiding
    /// floating-point accumulation drift and ensuring keyboard/scroll stepping can always land on the exact default.
    public static func nudge(
        _ value: Double,
        by steps: Int,
        step: Double,
        in range: ClosedRange<Double>,
        anchor: Double,
        quantize: ((Double) -> Double)? = nil
    ) -> Double {
        guard steps != 0, step > 0, step.isFinite else { return value }
        let safeAnchor = min(range.upperBound, max(range.lowerBound, anchor.isFinite ? anchor : range.lowerBound))
        let current = value.isFinite ? min(range.upperBound, max(range.lowerBound, value)) : safeAnchor
        let index = (current - safeAnchor) / step
        let tolerance = 1e-7
        let base = steps > 0 ? (index + tolerance).rounded(.down) : (index - tolerance).rounded(.up)
        let rawStepped = safeAnchor + StyleControlScale.multiple(base + Double(steps), of: step)
        // Scrub binary floating-point noise so grid values compare exactly (0.045 + 0.005 == 0.05).
        let stepped = (rawStepped * 1e10).rounded() / 1e10
        let bounded = min(range.upperBound, max(range.lowerBound, stepped))
        let finalValue = quantize?(bounded) ?? bounded
        let clamped = min(range.upperBound, max(range.lowerBound, finalValue))
        return clamped == 0 ? 0 : clamped
    }

    /// Smallest number of fractional digits (`0...maxDigits`) required to represent `displayValue` without loss.
    public static func minimumFractionDigits(forDisplayValue displayValue: Double, maxDigits: Int = 3) -> Int {
        guard displayValue.isFinite else { return 0 }
        let limit = max(0, maxDigits)
        for digits in 0...limit {
            let factor = pow(10.0, Double(digits))
            let rounded = (displayValue * factor).rounded() / factor
            if abs(displayValue - rounded) < 1e-6 {
                return digits
            }
        }
        return limit
    }

    /// Minimum fractional digits needed so a slider's readout can represent its configured default, step, and bounds
    /// honestly (`UX-203` rule 5: e.g. `4.5%` never rounds to `5%`).
    public static func requiredFractionDigits(
        resetTo: Double,
        step: Double,
        range: ClosedRange<Double>,
        unit: SliderValueUnit,
        maxDigits: Int = 3
    ) -> Int {
        let scale = unit.displayScale
        let forDefault = minimumFractionDigits(forDisplayValue: resetTo * scale, maxDigits: maxDigits)
        let forStep = minimumFractionDigits(forDisplayValue: step * scale, maxDigits: maxDigits)
        let forLower = minimumFractionDigits(forDisplayValue: range.lowerBound * scale, maxDigits: maxDigits)
        let forUpper = minimumFractionDigits(forDisplayValue: range.upperBound * scale, maxDigits: maxDigits)
        return max(forDefault, forStep, forLower, forUpper)
    }

    /// Formats a stored model value in `unit` with `minFractionDigits` (at least enough to keep `value` exact up to
    /// `maxFractionDigits`).
    public static func formatValue(
        _ value: Double,
        unit: SliderValueUnit,
        minFractionDigits: Int = 0,
        maxFractionDigits: Int = 3,
        alwaysShowPlus: Bool = false
    ) -> String {
        let displayRaw = value.isFinite ? value * unit.displayScale : 0
        let digitsLimit = max(minFractionDigits, maxFractionDigits)
        let factor = pow(10.0, Double(digitsLimit))
        let rounded = ((displayRaw * factor).rounded() / factor)
        let normalized = rounded == 0 ? 0 : rounded
        let needed = max(minFractionDigits, minimumFractionDigits(forDisplayValue: normalized, maxDigits: digitsLimit))
        let formatted: String
        if alwaysShowPlus {
            formatted = normalized.formatted(
                .number
                    .sign(strategy: .always(includingZero: false))
                    .precision(.fractionLength(needed))
                    .grouping(.never)
            )
        } else {
            formatted = normalized.formatted(
                .number
                    .precision(.fractionLength(needed))
                    .grouping(.never)
            )
        }
        return formatted + unit.suffix
    }

    /// Guarantees `UX-203` rule 5 on top of any caller-supplied readout closure:
    /// - Non-numeric readouts (such as `"Mixed"` or `"Off"`) pass through untouched.
    /// - When `callerReadout` already matches `value` at the slider's required precision, it passes through untouched
    ///   (preserving caller styling like `"0.0 dB"` or `"5%"`).
    /// - When `callerReadout` rounds away required precision (such as `"5%"` for `4.5%`), it is reformatted with
    ///   enough decimal places to display the true value honestly.
    public static func honestReadout(
        value: Double,
        callerReadout: String,
        unit: SliderValueUnit,
        resetTo: Double,
        step: Double,
        range: ClosedRange<Double>,
        extraFractionDigits: Int = 0,
        maxFractionDigits: Int = 3
    ) -> String {
        guard value.isFinite,
              let parsedCaller = parseRawValue(callerReadout, unit: unit, range: range) else {
            return callerReadout
        }

        let required = max(
            requiredFractionDigits(resetTo: resetTo, step: step, range: range, unit: unit, maxDigits: maxFractionDigits),
            min(maxFractionDigits, max(0, extraFractionDigits))
        )
        let displayValue = value * unit.displayScale
        let factor = pow(10.0, Double(required))
        let roundedTargetDisplay = (displayValue * factor).rounded() / factor
        let normalizedTargetDisplay = roundedTargetDisplay == 0 ? 0 : roundedTargetDisplay
        let parsedCallerDisplay = parsedCaller * unit.displayScale

        if abs(parsedCallerDisplay - normalizedTargetDisplay) <= 1e-4 {
            return callerReadout
        }

        let needed = minimumFractionDigits(forDisplayValue: normalizedTargetDisplay, maxDigits: required)
        let trimmed = callerReadout.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLeadingPlus = trimmed.hasPrefix("+")
        let targetModelValue = normalizedTargetDisplay / unit.displayScale
        return formatValue(
            targetModelValue,
            unit: unit,
            minFractionDigits: needed,
            maxFractionDigits: required,
            alwaysShowPlus: hasLeadingPlus
        )
    }

    /// Parses a user-typed numeric entry (with optional unit suffix), clamping to `range` and reporting when clamped.
    public static func parse(
        _ input: String,
        unit: SliderValueUnit,
        range: ClosedRange<Double>,
        quantize: ((Double) -> Double)? = nil
    ) -> SliderParseResult {
        guard let raw = parseRawValue(input, unit: unit, range: range) else {
            return .invalid
        }

        let epsilon = 1e-12
        let clampBound: SliderClampBound?
        if raw < range.lowerBound - epsilon {
            clampBound = .lower
        } else if raw > range.upperBound + epsilon {
            clampBound = .upper
        } else {
            clampBound = nil
        }

        let bounded = min(range.upperBound, max(range.lowerBound, raw))
        let quantized = quantize?(bounded) ?? bounded
        let finalValue = min(range.upperBound, max(range.lowerBound, quantized))
        let normalized = finalValue == 0 ? 0 : finalValue

        if let clampBound {
            return .clamped(value: normalized, bound: clampBound)
        }
        return .exact(normalized)
    }

    /// Plain-language inline cue shown when a typed numeric entry is clamped to the slider's bounds (`UX-203` rule 3).
    public static func clampCueMessage(bound: SliderClampBound, formattedLimit: String) -> String {
        switch bound {
        case .lower: "Clamped to minimum \(formattedLimit)"
        case .upper: "Clamped to maximum \(formattedLimit)"
        }
    }

    /// Returns whether a track-local horizontal coordinate `x` falls on the slider's knob (`UX-203` rule 4).
    public static func isPointOnKnob(
        x: Double,
        trackWidth: Double,
        value: Double,
        range: ClosedRange<Double>,
        isRightToLeft: Bool = false,
        knobInset: Double = 9,
        hitRadius: Double = 14
    ) -> Bool {
        guard trackWidth > 0,
              range.upperBound > range.lowerBound,
              x.isFinite,
              value.isFinite else {
            return false
        }
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        let rawFraction = (clamped - range.lowerBound) / (range.upperBound - range.lowerBound)
        let fraction = isRightToLeft ? (1 - rawFraction) : rawFraction
        let inset = min(knobInset, trackWidth / 2)
        let usable = max(0, trackWidth - 2 * inset)
        let knobCenterX = inset + fraction * usable
        return abs(x - knobCenterX) <= hitRadius
    }

    // MARK: - Private helpers

    private static func parseRawValue(_ text: String, unit: SliderValueUnit, range: ClosedRange<Double>) -> Double? {
        var working = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !working.isEmpty else { return nil }

        // Normalise Unicode minus / en-dash signs to ASCII hyphen-minus.
        working = working
            .replacingOccurrences(of: "\u{2212}", with: "-")
            .replacingOccurrences(of: "\u{2013}", with: "-")

        var divisor = unit.displayScale
        if case .custom(let customSuffix, let customScale) = unit {
            let cleanSuffix = customSuffix.trimmingCharacters(in: .whitespaces)
            if !cleanSuffix.isEmpty, working.lowercased().hasSuffix(cleanSuffix.lowercased()) {
                working = String(working.dropLast(cleanSuffix.count))
                divisor = customScale
            }
        } else {
            let lowered = working.lowercased()
            let recognized: [(suffix: String, divisor: Double)] = [
                ("%", percentDivisor(for: unit, range: range)),
                ("stops", 1),
                ("db", 1),
                ("ev", 1),
                ("deg", 1),
                ("°", 1),
                ("ms", unit == .seconds ? 1000 : 1),
                ("sec", 1),
                ("px", 1),
                ("×", 1),
                ("x", 1),
                ("s", 1),
            ]
            for entry in recognized where lowered.hasSuffix(entry.suffix) {
                working = String(working.dropLast(entry.suffix.count))
                divisor = entry.divisor
                break
            }
        }

        // Remove whitespace and non-breaking grouping spaces.
        working = working
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")

        guard !working.isEmpty else { return nil }

        if working.contains(",") {
            if working.contains(".") {
                working = working.replacingOccurrences(of: ",", with: "")
            } else {
                let commaCount = working.filter { $0 == "," }.count
                guard commaCount == 1 else { return nil }
                working = working.replacingOccurrences(of: ",", with: ".")
            }
        }

        guard isSimpleDecimalLiteral(working), let number = Double(working), number.isFinite else {
            return nil
        }

        let value = divisor == 1 ? number : (number / divisor)
        guard value.isFinite else { return nil }
        return value == 0 ? 0 : value
    }

    private static func percentDivisor(for unit: SliderValueUnit, range: ClosedRange<Double>) -> Double {
        if case .percent(let scale) = unit {
            return scale
        }
        return (abs(range.lowerBound) <= 2.0 && abs(range.upperBound) <= 2.0) ? 100 : 1
    }

    private static func isSimpleDecimalLiteral(_ text: String) -> Bool {
        var sawDigit = false
        var sawDot = false
        for (index, ch) in text.enumerated() {
            if ch == "+" || ch == "-" {
                if index != 0 { return false }
            } else if ch == "." {
                if sawDot { return false }
                sawDot = true
            } else if ch >= "0" && ch <= "9" {
                sawDigit = true
            } else {
                return false
            }
        }
        return sawDigit
    }

    private static func niceLinearStep(forSpan span: Double) -> Double {
        let raw = span / 100.0
        guard raw > 0, raw.isFinite else { return 0.01 }
        let exponent = floor(log10(raw))
        let base = pow(10.0, exponent)
        let mantissa = raw / base
        let nice: Double
        if mantissa <= 1.5 {
            nice = 1
        } else if mantissa <= 3.5 {
            nice = 2
        } else if mantissa <= 7.5 {
            nice = 5
        } else {
            nice = 10
        }
        return cleanStep(nice * base)
    }

    private static func cleanStep(_ value: Double) -> Double {
        let divisions = 1.0 / value
        let whole = divisions.rounded()
        if whole >= 1 && abs(divisions - whole) < 1e-9 {
            return 1.0 / whole
        }
        return value
    }
}
