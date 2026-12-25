import Foundation

/// An item's saved Personal Auto offset in Picture slider units.
public struct AutoBias: Codable, Equatable, Sendable {
    public enum Control: String, CaseIterable, Sendable {
        case exposure, contrast, brilliance, blackPoint, highlights, shadows, saturation, vibrance, warmth, tint

        fileprivate var keyPath: WritableKeyPath<PictureAdjustments, Double> {
            switch self {
            case .exposure: return \.exposure
            case .contrast: return \.contrast
            case .brilliance: return \.brilliance
            case .blackPoint: return \.blackPoint
            case .highlights: return \.highlights
            case .shadows: return \.shadows
            case .saturation: return \.saturation
            case .vibrance: return \.vibrance
            case .warmth: return \.warmth
            case .tint: return \.tint
            }
        }

        fileprivate var range: ClosedRange<Double> { self == .exposure ? -4...4 : -1...1 }

        fileprivate func accepts(_ offset: Double) -> Bool {
            let span = range.upperBound - range.lowerBound
            return offset.isFinite && (-span...span).contains(offset)
        }
    }

    public let offsets: [Control: Double]

    public init(offsets: [Control: Double]) throws {
        guard offsets.allSatisfy({ $0.key.accepts($0.value) }) else {
            throw LuttyError.message("Personal Auto offset exceeds the Picture control range.")
        }
        self.offsets = offsets.filter { $0.value != 0 }
    }

    public var isEmpty: Bool { offsets.isEmpty }

    public static func difference(from baseline: PictureAdjustments, to adjusted: PictureAdjustments) throws -> Self {
        try Self(offsets: Dictionary(uniqueKeysWithValues: Control.allCases.map { control in
            let keyPath = control.keyPath
            let before = PictureAdjustments.clamp(baseline[keyPath: keyPath], to: control.range)
            let after = PictureAdjustments.clamp(adjusted[keyPath: keyPath], to: control.range)
            return (control, after - before)
        }))
    }

    public func applying(to picture: PictureAdjustments) -> PictureAdjustments {
        var result = picture
        for (control, offset) in offsets {
            let keyPath = control.keyPath
            let base = PictureAdjustments.clamp(picture[keyPath: keyPath], to: control.range)
            result[keyPath: keyPath] = PictureAdjustments.clamp(base + offset, to: control.range)
        }
        return result
    }

    /// Resets every control that Personal Auto carries back to its clamped value in `baseline`, leaving
    /// unrelated Picture fields untouched.
    public static func resetControls(
        in picture: PictureAdjustments,
        to baseline: PictureAdjustments
    ) -> PictureAdjustments {
        var result = picture
        for control in Control.allCases {
            let keyPath = control.keyPath
            result[keyPath: keyPath] = PictureAdjustments.clamp(baseline[keyPath: keyPath], to: control.range)
        }
        return result
    }

    /// Returns true when any Picture slider covered by Personal Auto differs between `old` and `new`.
    public static func controlsChanged(from old: PictureAdjustments, to new: PictureAdjustments) -> Bool {
        for control in Control.allCases {
            let keyPath = control.keyPath
            if old[keyPath: keyPath] != new[keyPath: keyPath] {
                return true
            }
        }
        return false
    }

    /// Restricts this offset to the controls covered by `controls`, returning `nil` if none remain.
    public func filtered(to controls: Set<StyleAutoControl>) -> AutoBias? {
        guard !offsets.isEmpty, !controls.isEmpty else { return nil }
        var kept: [Control: Double] = [:]
        for styleControl in StyleAutoControl.allCases where controls.contains(styleControl) {
            let biasControl = Self.control(for: styleControl)
            if let offset = offsets[biasControl], offset != 0 {
                kept[biasControl] = offset
            }
        }
        guard !kept.isEmpty else { return nil }
        return try? AutoBias(offsets: kept)
    }

    /// Where a saved Personal Auto offset belongs for an Auto Adjust or Enhance run.
    public struct Placement: Equatable, Sendable {
        /// Offset to apply into the Picture sliders (always `nil` when Normalise Source is on).
        public let sliderBias: AutoBias?
        /// The `grade.autoBias` value the edit should carry.
        public let itemBias: AutoBias?

        public init(sliderBias: AutoBias?, itemBias: AutoBias?) {
            self.sliderBias = sliderBias
            self.itemBias = itemBias
        }
    }

    /// Decides where a saved Personal Auto offset lives so it is never counted twice.
    /// - Normalise Source on (`autoMode` resolves to anything but `.off`): the offset lives in `grade.autoBias` only
    ///   (`sliderBias == nil`). If the file has no `autoBias` yet, `itemBias` takes the saved offset for `controls`.
    ///   If it already has one, `itemBias` keeps it unchanged.
    /// - Normalise Source off: the offset goes into the sliders (`sliderBias`), and `grade.autoBias` is left alone.
    public static func placement(
        saved: AutoBias?,
        for grade: Grade,
        source: URL,
        controls: Set<StyleAutoControl>
    ) -> Placement {
        let input = grade.input.supported(for: source)
        let normaliseOn = grade.autoMode.resolved(for: source, input: input) != .off
        guard normaliseOn else {
            return Placement(sliderBias: saved?.filtered(to: controls), itemBias: grade.autoBias)
        }
        if let existing = grade.autoBias {
            return Placement(sliderBias: nil, itemBias: existing)
        }
        return Placement(sliderBias: nil, itemBias: saved?.filtered(to: controls))
    }

    /// Applies only the offsets belonging to `controls` (used by Auto Adjust and Enhance picture steps),
    /// clamping each shifted value to its legal slider range and rounding to `control.step` so sliders remain clean.
    public func applying(
        to picture: PictureAdjustments,
        onlyControls controls: Set<StyleAutoControl>
    ) -> PictureAdjustments {
        guard !offsets.isEmpty, !controls.isEmpty else { return picture }
        var result = picture
        for styleControl in StyleAutoControl.allCases where controls.contains(styleControl) {
            let biasControl = Self.control(for: styleControl)
            guard let offset = offsets[biasControl], offset != 0 else { continue }
            let keyPath = styleControl.keyPath
            let base = PictureAdjustments.clamp(result[keyPath: keyPath], to: biasControl.range)
            let shifted = PictureAdjustments.clamp(base + offset, to: biasControl.range)
            let rounded = StyleControlScale.multiple((shifted / styleControl.step).rounded(), of: styleControl.step)
            result[keyPath: keyPath] = PictureAdjustments.clamp(rounded, to: biasControl.range)
        }
        return result
    }

    public static func control(for styleControl: StyleAutoControl) -> Control {
        switch styleControl {
        case .exposure: .exposure
        case .brilliance: .brilliance
        case .contrast: .contrast
        case .highlights: .highlights
        case .shadows: .shadows
        case .blackPoint: .blackPoint
        case .vibrance: .vibrance
        case .warmth: .warmth
        case .tint: .tint
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let values = try container.decode([String: Double].self)
        var offsets: [Control: Double] = [:]
        for (key, value) in values {
            guard let control = Control(rawValue: key), control.accepts(value) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid Personal Auto control or offset.")
            }
            offsets[control] = value
        }
        try self.init(offsets: offsets)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: offsets.map { ($0.key.rawValue, $0.value) }))
    }
}

/// What Auto Adjust or Enhance left on the Picture sliders when remembered tweaks shifted them while
/// Normalise Source was off. A control counts as active only while its slider still holds `withBias`,
/// so Undo, Redo, resets and manual edits derive active state directly from the picture.
public struct AutoBiasSliderRecord: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let withoutBias: Double
        public let withBias: Double

        public init(withoutBias: Double, withBias: Double) {
            self.withoutBias = withoutBias
            self.withBias = withBias
        }
    }

    private static let matchTolerance = 1e-6

    public var entries: [AutoBias.Control: Entry]

    public init(entries: [AutoBias.Control: Entry] = [:]) {
        self.entries = entries.filter { abs($0.value.withBias - $0.value.withoutBias) > Self.matchTolerance }
    }

    public var isEmpty: Bool { entries.isEmpty }

    /// Replaces records only for `controls`, keeping records for other controls from earlier runs.
    public mutating func record(
        controls: Set<StyleAutoControl>,
        withoutBias raw: PictureAdjustments,
        withBias applied: PictureAdjustments
    ) {
        for styleControl in StyleAutoControl.allCases where controls.contains(styleControl) {
            let control = AutoBias.control(for: styleControl)
            let keyPath = control.keyPath
            let plain = PictureAdjustments.clamp(raw[keyPath: keyPath], to: control.range)
            let shifted = PictureAdjustments.clamp(applied[keyPath: keyPath], to: control.range)
            if abs(shifted - plain) > Self.matchTolerance {
                entries[control] = Entry(withoutBias: plain, withBias: shifted)
            } else {
                entries.removeValue(forKey: control)
            }
        }
    }

    /// Removes recorded entries for `controls`.
    public mutating func remove(controls: Set<StyleAutoControl>) {
        for styleControl in StyleAutoControl.allCases where controls.contains(styleControl) {
            entries.removeValue(forKey: AutoBias.control(for: styleControl))
        }
    }

    /// Returns the active slider offsets for controls still at the value Auto left, or `nil` if none match.
    public func activeBias(in picture: PictureAdjustments) -> AutoBias? {
        var offsets: [AutoBias.Control: Double] = [:]
        for (control, entry) in entries {
            let current = PictureAdjustments.clamp(picture[keyPath: control.keyPath], to: control.range)
            if abs(current - entry.withBias) <= Self.matchTolerance {
                offsets[control] = entry.withBias - entry.withoutBias
            }
        }
        guard !offsets.isEmpty else { return nil }
        return try? AutoBias(offsets: offsets)
    }

    /// Returns a copy of `picture` with every active control restored to `withoutBias`.
    /// Controls the person moved since Auto ran are left untouched.
    public func removingActive(from picture: PictureAdjustments) -> PictureAdjustments {
        var result = picture
        for (control, entry) in entries {
            let keyPath = control.keyPath
            let current = PictureAdjustments.clamp(result[keyPath: keyPath], to: control.range)
            if abs(current - entry.withBias) <= Self.matchTolerance {
                result[keyPath: keyPath] = entry.withoutBias
            }
        }
        return result
    }

    /// Returns active controls that overlap `newBias` to `withoutBias`, so turning Normalise Source on
    /// moves the tweak into `grade.autoBias` without counting it twice.
    public func removingActive(overlapping newBias: AutoBias, from picture: PictureAdjustments) -> PictureAdjustments {
        var result = picture
        for (control, entry) in entries where newBias.offsets[control] != nil {
            let keyPath = control.keyPath
            let current = PictureAdjustments.clamp(result[keyPath: keyPath], to: control.range)
            if abs(current - entry.withBias) <= Self.matchTolerance {
                result[keyPath: keyPath] = entry.withoutBias
            }
        }
        return result
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: Entry].self)
        var decoded: [AutoBias.Control: Entry] = [:]
        for (key, entry) in raw {
            guard let control = AutoBias.Control(rawValue: key),
                  entry.withoutBias.isFinite, entry.withBias.isFinite else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid Personal Auto slider record entry."
                )
            }
            if abs(entry.withBias - entry.withoutBias) > Self.matchTolerance {
                decoded[control] = entry
            }
        }
        self.entries = decoded
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: entries.map { ($0.key.rawValue, $0.value) }))
    }
}

/// Shared by workflows and recipes. An omitted field keeps the target offset, null clears it,
/// and a sparse slider object replaces it.
package struct AutoBiasChange: Encodable, Equatable, Sendable {
    package let value: AutoBias?

    package init(value: AutoBias?) {
        self.value = value
    }

    package init?<Key: CodingKey>(from fields: KeyedDecodingContainer<Key>, forKey key: Key) throws {
        guard fields.contains(key) else { return nil }
        value = try fields.decodeIfPresent(AutoBias.self, forKey: key)
    }

    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        if let value {
            try container.encode(value)
        } else {
            try container.encodeNil()
        }
    }
}
