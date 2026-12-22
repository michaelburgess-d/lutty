import Foundation

// The rules every value control shares: sliders, scrubber pills and the colour wheel (`LuttyValueInteraction` in
// LuttyDesignSystem). This file knows nothing about views, so each rule can be tested on its own.

// MARK: - Travel

/// How a control's travel maps to its value. Fractions run from 0 at the low end to 1 at the high end.
package struct ValueTrack: Equatable, Sendable {
    package enum Curve: Equatable, Sendable {
        case linear
        /// Equal travel multiplies the value by the same amount, as shot speed needs. Falls back to linear when the
        /// range reaches zero.
        case logarithmic
        /// Finer near neutral and faster toward the ends (`StyleControlScale`).
        case eased(neutralSlope: Double)
    }

    package let range: ClosedRange<Double>
    /// The value that steps are counted from, so keys can always land on the default.
    package let neutral: Double
    package let curve: Curve

    package init(range: ClosedRange<Double>, neutral: Double? = nil, curve: Curve = .linear) {
        self.range = range
        let wanted = neutral.flatMap { $0.isFinite ? $0 : nil } ?? range.lowerBound
        self.neutral = min(range.upperBound, max(range.lowerBound, wanted))
        self.curve = curve == .logarithmic && range.lowerBound <= 0 ? .linear : curve
    }

    package init(_ scale: StyleControlScale) {
        self.init(range: scale.range, neutral: scale.neutral, curve: .eased(neutralSlope: scale.neutralSlope))
    }

    package func clamped(_ value: Double) -> Double {
        let bounded = min(range.upperBound, max(range.lowerBound, value.isFinite ? value : neutral))
        return bounded == 0 ? 0 : bounded
    }

    package func fraction(for value: Double) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0 else { return 0 }
        let value = clamped(value)
        switch curve {
        case .linear:
            return (value - range.lowerBound) / span
        case .logarithmic:
            return log(value / range.lowerBound) / log(range.upperBound / range.lowerBound)
        case .eased:
            return (scale.position(forValue: value) - range.lowerBound) / span
        }
    }

    /// The value at a point along the track. The two ends are exact, whatever the curve.
    package func value(at fraction: Double) -> Double {
        guard fraction.isFinite else { return neutral }
        if fraction <= 0 { return range.lowerBound }
        if fraction >= 1 { return range.upperBound }
        let span = range.upperBound - range.lowerBound
        switch curve {
        case .linear:
            return clamped(range.lowerBound + fraction * span)
        case .logarithmic:
            return clamped(range.lowerBound * pow(range.upperBound / range.lowerBound, fraction))
        case .eased:
            return clamped(scale.value(forPosition: range.lowerBound + fraction * span))
        }
    }

    /// The nearest multiple of `step`, counted from neutral. Both ends stay reachable when the range isn't a whole
    /// number of steps. No step means no rounding.
    package func snapped(_ value: Double, step: Double?) -> Double {
        let value = clamped(value)
        guard let step, step > 0, step.isFinite,
              value > range.lowerBound, value < range.upperBound else { return value }
        let snapped = neutral + StyleControlScale.multiple(((value - neutral) / step).rounded(), of: step)
        // Scrub binary noise so grid values compare exactly.
        return clamped((snapped * 1e10).rounded() / 1e10)
    }

    private var scale: StyleControlScale {
        guard case .eased(let slope) = curve else {
            return StyleControlScale(range: range, neutral: neutral, neutralSlope: 1)
        }
        return StyleControlScale(range: range, neutral: neutral, neutralSlope: slope)
    }
}

// MARK: - Dragging

/// One drag along a track. Fine movement counts from the moment the key goes down, so pressing or releasing ⌥ or ⇧
/// in the middle of a drag never makes the value jump.
package struct ValueDrag: Equatable, Sendable {
    package static let fineFactor = 0.1

    private let track: ValueTrack
    private let start: Double
    private var mapper: SliderDragMapper

    package init(track: ValueTrack, from value: Double, fineFactor: Double = ValueDrag.fineFactor) {
        self.init(track: track, fromFraction: track.fraction(for: value), fineFactor: fineFactor)
    }

    package init(track: ValueTrack, fromFraction fraction: Double, fineFactor: Double = ValueDrag.fineFactor) {
        self.track = track
        start = min(1, max(0, fraction))
        mapper = SliderDragMapper(range: 0...1, fineFactor: fineFactor)
        mapper.begin(currentValue: start)
        _ = mapper.update(proposed: start, currentValue: start, optionHeld: false)
    }

    /// The value after the pointer has moved `travel` (a fraction of the track) from where it was pressed, unrounded.
    package mutating func move(to travel: Double, fine: Bool) -> Double {
        guard travel.isFinite else { return track.value(at: start) }
        return track.value(at: mapper.update(proposed: start + travel, currentValue: start, optionHeld: fine))
    }
}

/// Recognises a double click from two presses, so the first press can act at once.
package struct ValuePressTracker: Equatable, Sendable {
    private var last: (x: Double, y: Double, time: TimeInterval)?

    package init() {}

    /// Records a press and says whether it completes a double click. A third press starts again.
    package mutating func press(x: Double, y: Double, time: TimeInterval, interval: TimeInterval,
                                slop: Double = 5) -> Bool {
        if let last, time - last.time >= 0, time - last.time <= interval,
           hypot(x - last.x, y - last.y) <= slop {
            self.last = nil
            return true
        }
        last = (x, y, time)
        return false
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.last?.x == rhs.last?.x && lhs.last?.y == rhs.last?.y && lhs.last?.time == rhs.last?.time
    }
}

// MARK: - One gesture, one undo step

/// Keeps every "editing began" paired with one "editing ended". A burst of keys, scroll events or VoiceOver steps is
/// one gesture. A different kind of input ends the open gesture before it starts its own.
package struct ValueGestureGroup: Equatable, Sendable {
    package enum Source: Equatable, Sendable {
        case pointer, keyboard, scroll, assistive, entry, reset

        /// How long after its last event a burst ends. Zero for input that says when it is finished.
        package var pause: TimeInterval {
            switch self {
            case .keyboard: 0.5
            case .scroll: 0.3
            case .assistive: 0.8
            case .pointer, .entry, .reset: 0
            }
        }
    }

    package private(set) var open: Source?

    package init() {}

    /// The editing changes to report, in order, before applying a change from `source`.
    package mutating func begin(_ source: Source) -> [Bool] {
        guard open != source else { return [] }
        defer { open = source }
        return open == nil ? [true] : [false, true]
    }

    package mutating func end() -> [Bool] {
        guard open != nil else { return [] }
        open = nil
        return [false]
    }
}

// MARK: - Keys

package enum ValueKey: Equatable, Sendable {
    case left, right, up, down, home, end, returnKey
    case character(Character)
}

package enum ValueKeyCommand: Equatable, Sendable {
    case step(Int)
    case lowest
    case highest
    /// Open the value field. The text is what was typed, or empty to start from the current value.
    case type(String)

    /// Arrows move one step and ⇧ arrows ten, Home and End go to the limits, and Return or a digit opens the field.
    /// Anything else, Space included, is left for the app.
    package static func command(for key: ValueKey, shift: Bool, range: ClosedRange<Double>) -> Self? {
        switch key {
        case .right, .up: return .step(shift ? 10 : 1)
        case .left, .down: return .step(shift ? -10 : -1)
        case .home: return .lowest
        case .end: return .highest
        case .returnKey: return .type("")
        case .character(let character):
            if character.isASCII, character.isNumber { return .type(String(character)) }
            if character == "-", range.lowerBound < 0 { return .type("-") }
            return nil
        }
    }
}

// MARK: - Scrolling

package struct ValueScrollEvent: Equatable, Sendable {
    /// Trackpads report phases. An ordinary mouse wheel has none.
    package enum Phase: Equatable, Sendable {
        case none, began, changed, ended
    }

    package var deltaX: Double
    package var deltaY: Double
    package var isPrecise: Bool
    package var phase: Phase
    package var isMomentum: Bool
    package var isDirectionInverted: Bool
    package var optionHeld: Bool
    package var time: TimeInterval

    package init(deltaX: Double = 0, deltaY: Double = 0, isPrecise: Bool = true, phase: Phase = .changed,
                 isMomentum: Bool = false, isDirectionInverted: Bool = true, optionHeld: Bool = false,
                 time: TimeInterval = 0) {
        self.deltaX = deltaX
        self.deltaY = deltaY
        self.isPrecise = isPrecise
        self.phase = phase
        self.isMomentum = isMomentum
        self.isDirectionInverted = isDirectionInverted
        self.optionHeld = optionHeld
        self.time = time
    }
}

/// Decides whether a scroll over a value control moves the panel or the value.
///
/// Vertical scrolling moves the panel. The value changes only when scrolling sideways, when ⌥ is held, or when the
/// control has focus. A trackpad gesture is decided once, near its start, and its coasting never changes a value.
package struct ValueScrollRouter: Equatable, Sendable {
    package enum Outcome: Equatable, Sendable {
        case scrollsPanel
        /// The control takes the event and moves this many steps, which may be none.
        case changesValue(steps: Int)
    }

    private enum Owner: Equatable, Sendable { case undecided, panel, value }

    /// Travel needed before a trackpad gesture counts as sideways or vertical.
    private static let decisionTravel = 3.0
    /// Wheel events closer together than this belong to one scroll.
    private static let wheelPause: TimeInterval = 0.3

    private var owner = Owner.panel
    private var travelled = (x: 0.0, y: 0.0)
    private var panelSawBeginning = false
    private var lastPanelScroll: TimeInterval?
    private var accumulator = SliderScrollAccumulator(preciseThreshold: 6)

    package init() {}

    /// Call when the pointer comes to be over the control. If the panel is moving under a still pointer, the scroll
    /// that is under way stays with the panel.
    package mutating func pointerArrived(at time: TimeInterval) {
        owner = .panel
        lastPanelScroll = time
        accumulator.reset()
    }

    /// - Parameter overControl: the person's choice of what scrolling over a control does. Choosing the value treats
    ///   the control under the pointer as if it had focus, so a panel that is already moving still keeps moving.
    package mutating func route(
        _ event: ValueScrollEvent, focused: Bool, overControl: ValueScrollChoice = .standard
    ) -> Outcome {
        if event.isMomentum {
            return owner == .value ? .changesValue(steps: 0) : .scrollsPanel
        }
        let takesVertical = focused || overControl == .value
        return event.phase == .none
            ? routeWheel(event, focused: takesVertical) : routeTrackpad(event, focused: takesVertical)
    }

    private mutating func routeWheel(_ event: ValueScrollEvent, focused: Bool) -> Outcome {
        let sideways = abs(event.deltaX) > abs(event.deltaY)
        let panelIsMoving = lastPanelScroll.map { event.time - $0 <= Self.wheelPause } ?? false
        guard event.optionHeld || sideways || (focused && !panelIsMoving) else {
            owner = .panel
            lastPanelScroll = event.time
            return .scrollsPanel
        }
        owner = .value
        return .changesValue(steps: steps(for: event, sideways: sideways))
    }

    private mutating func routeTrackpad(_ event: ValueScrollEvent, focused: Bool) -> Outcome {
        if event.phase == .began {
            owner = event.optionHeld || focused ? .value : .undecided
            travelled = (0, 0)
            accumulator.reset()
            panelSawBeginning = owner == .undecided
        }
        if owner == .undecided {
            travelled.x += abs(event.deltaX)
            travelled.y += abs(event.deltaY)
            if event.optionHeld {
                owner = .value
            } else if max(travelled.x, travelled.y) >= Self.decisionTravel {
                owner = travelled.x > travelled.y ? .value : .panel
            }
        }
        guard owner == .value else { return .scrollsPanel }
        // A scroll view that saw the gesture begin must see it end.
        if event.phase == .ended, panelSawBeginning { return .scrollsPanel }
        let sideways = abs(event.deltaX) > abs(event.deltaY)
        return .changesValue(steps: steps(for: event, sideways: sideways))
    }

    private mutating func steps(for event: ValueScrollEvent, sideways: Bool) -> Int {
        // Sideways, the value follows the fingers whichever way the person has scrolling set.
        let along = sideways
            ? (event.isPrecise && !event.isDirectionInverted ? -event.deltaX : event.deltaX)
            : event.deltaY
        return accumulator.consume(deltaX: 0, deltaY: along, isPrecise: event.isPrecise, shiftHeld: false)
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.owner == rhs.owner && lhs.travelled == rhs.travelled && lhs.panelSawBeginning == rhs.panelSawBeginning
            && lhs.lastPanelScroll == rhs.lastPanelScroll && lhs.accumulator == rhs.accumulator
    }
}

// MARK: - Typing a value

package enum ValueEntryResult: Equatable, Sendable {
    case value(Double)
    /// Nothing was changed. The message says what can be typed.
    case rejected(message: String)
}

/// How a control's value is written and typed. Worked out from what the control already shows, so a person can type
/// a value the way they read it.
package struct ValueEntryFormat: Equatable, Sendable {
    package let unit: SliderValueUnit
    /// The control shows minutes and seconds, such as 1:23.4.
    package let isClock: Bool

    package init(unit: SliderValueUnit, isClock: Bool = false) {
        self.unit = unit
        self.isClock = isClock
    }

    /// Nil when the readout holds no number, such as "Off" or "Mixed".
    package static func infer(readout: String, value: Double, range: ClosedRange<Double>) -> ValueEntryFormat? {
        let text = plain(readout)
        if clockSeconds(text) != nil { return ValueEntryFormat(unit: .seconds, isClock: true) }
        guard let parts = split(text), let shown = Double(parts.digits.replacingOccurrences(of: ",", with: ".")) else {
            return nil
        }
        let suffix = parts.suffix.trimmingCharacters(in: .whitespaces)
        let ratio = abs(value) > 1e-6 && shown > 0 ? shown / abs(value) : nil
        if suffix.hasPrefix("%") {
            // 1.5 shown as "150%" and 50 shown as "50%" are told apart by the value itself.
            let isFraction = ratio.map { $0 > 10 } ?? (max(abs(range.lowerBound), abs(range.upperBound)) <= 10)
            return ValueEntryFormat(unit: .percent(displayScale: isFraction ? 100 : 1))
        }
        let known = SliderValueUnit.infer(fromSampleReadout: text, range: range)
        if known != .plain || suffix.isEmpty { return ValueEntryFormat(unit: known) }
        let scale = ratio.flatMap { ratio in [100.0, 1000.0].first { abs(ratio / $0 - 1) < 0.1 } } ?? 1
        return ValueEntryFormat(unit: .custom(suffix: parts.suffix, displayScale: scale))
    }

    /// The text a value field starts with: the number as shown, without its unit.
    package func startingText(readout: String, value: Double) -> String {
        let text = Self.plain(readout)
        if isClock, Self.clockSeconds(text) != nil { return text }
        if let parts = Self.split(text) { return parts.sign + parts.digits }
        return number(value)
    }

    /// Reads typed text. A value past either limit is refused rather than changed to one the person didn't type.
    package func parse(_ text: String, range: ClosedRange<Double>,
                       quantize: ((Double) -> Double)? = nil) -> ValueEntryResult {
        let refused = ValueEntryResult.rejected(message: rangeMessage(range))
        guard let typed = value(of: text, range: range) else { return refused }
        // The message rounds the limits, so typing a limit exactly as written must work.
        let slack = isClock ? 0.05 : 0.0005 / max(1e-9, unit.displayScale)
        guard typed >= range.lowerBound - slack - 1e-12, typed <= range.upperBound + slack + 1e-12 else { return refused }
        let track = ValueTrack(range: range)
        let bounded = track.clamped(typed)
        return .value(track.clamped(quantize?(bounded) ?? bounded))
    }

    /// "Enter a number from −100 to 100."
    package func rangeMessage(_ range: ClosedRange<Double>) -> String {
        if isClock {
            return "Enter a time from \(Self.clock(range.lowerBound)) to \(Self.clock(range.upperBound))."
        }
        let low = number(range.lowerBound), high = number(range.upperBound)
        let suffix = unit.suffix
        if case .percent = unit { return "Enter a number from \(low) to \(high)." }
        return suffix.hasPrefix(" ")
            ? "Enter a number from \(low) to \(high)\(suffix)."
            : "Enter a number from \(low)\(suffix) to \(high)\(suffix)."
    }

    private func number(_ value: Double) -> String {
        SliderBehavior.formatValue(value, unit: .custom(suffix: "", displayScale: unit.displayScale))
            .replacingOccurrences(of: "-", with: "\u{2212}")
    }

    private func value(of text: String, range: ClosedRange<Double>) -> Double? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("f/") { text = String(text.dropFirst(2)) }
        if text.contains(":") { return unit == .seconds ? Self.clockSeconds(text) : nil }
        if let value = SliderBehavior.parseRawValue(text, unit: unit, range: range) { return value }
        // "6 dB" for a control that reads "6 dB below speech".
        guard let parts = Self.split(text) else { return nil }
        let typedUnit = parts.suffix.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typedUnit.isEmpty,
              unit.suffix.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix(typedUnit) else { return nil }
        return SliderBehavior.parseRawValue(parts.sign + parts.digits, unit: unit, range: range)
    }

    /// The readout without a trailing note such as "(Start)", or an f-number's "f/".
    private static func plain(_ readout: String) -> String {
        var text = Substring(readout.trimmingCharacters(in: .whitespacesAndNewlines))
        if let note = text.firstIndex(of: "("), note != text.startIndex { text = text[..<note] }
        if text.lowercased().hasPrefix("f/") { text = text.dropFirst(2) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func split(_ text: String) -> (sign: String, digits: String, suffix: String)? {
        var rest = Substring(text)
        var sign = ""
        if let first = rest.first, "+-\u{2212}\u{2013}±".contains(first) {
            if first != "±" { sign = String(first) }
            rest = rest.dropFirst()
        }
        let digits = rest.prefix { ($0.isASCII && $0.isNumber) || $0 == "." || $0 == "," }
        guard digits.contains(where: \.isNumber) else { return nil }
        return (sign, String(digits), String(rest.dropFirst(digits.count)))
    }

    /// Seconds in "1:23.4" or "1:02:03". Nil for anything else.
    private static func clockSeconds(_ text: String) -> Double? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(parts.count) else { return nil }
        var total = 0.0
        for (index, part) in parts.enumerated() {
            let last = index == parts.count - 1
            guard !part.isEmpty, part.allSatisfy({ ($0.isASCII && $0.isNumber) || (last && $0 == ".") }),
                  let amount = Double(part), index == 0 || amount < 60 else { return nil }
            total = total * 60 + amount
        }
        return total
    }

    private static func clock(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        let whole = tenths / 10
        let base = "\(whole / 60):" + String(format: "%02d", whole % 60)
        return tenths % 10 == 0 ? base : base + ".\(tenths % 10)"
    }
}
