import Foundation
import LuttyFoundation

/// Top-level sections in the canonical Settings registry (Plan 96).
public enum SettingSection: String, CaseIterable, Codable, Identifiable, Sendable {
    case general
    case media
    case editing
    case audio
    case export
    case record
    case unify
    case models
    case ai
    case privacy
    case keyboard
    case tools
    case appearance
    case advanced

    public var id: Self { self }

    public var order: Int {
        switch self {
        case .general: 0
        case .media: 1
        case .editing: 2
        case .audio: 3
        case .export: 4
        case .record: 5
        case .unify: 6
        case .models: 7
        case .ai: 8
        case .privacy: 9
        case .keyboard: 10
        case .tools: 11
        case .appearance: 12
        case .advanced: 13
        }
    }

    public var title: String {
        switch self {
        case .general: "General"
        case .media: "Media"
        case .editing: "Editing"
        case .audio: "Audio"
        case .export: "Export"
        case .record: "Record"
        case .unify: "Unify"
        case .models: "Models"
        case .ai: "AI"
        case .privacy: "Privacy"
        case .keyboard: "Keyboard"
        case .tools: "Tools"
        case .appearance: "Appearance"
        case .advanced: "Advanced"
        }
    }

    public var summary: String {
        switch self {
        case .general: "Startup, recent folders, and general workspace behaviour."
        case .media: "Browsing, metadata, and optional place-name lookup."
        case .editing: "Enhance steps, style previews, brush defaults, framing guides, and edit history."
        case .audio: "Audio editing and loudness defaults."
        case .export: "Export presets, folders, and delivery defaults."
        case .record: "Recording devices, formats, and session defaults."
        case .unify: "Reel style, canvas, and pacing defaults."
        case .models: "On-device models and analysis cache."
        case .ai: "AI generation modes and provider credentials."
        case .privacy: "Everything that can use the network or a system permission."
        case .keyboard: "Keyboard shortcut profiles and bindings."
        case .tools: "External media tools, disk caches, and developer diagnostics."
        case .appearance: "Theme, artwork, tooltips, layout, and SDR viewing."
        case .advanced: "Low-level tuning values most people should leave at their defaults."
        }
    }

    public var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .media: "photo.on.rectangle"
        case .editing: "slider.horizontal.3"
        case .audio: "waveform"
        case .export: "square.and.arrow.up"
        case .record: "record.circle"
        case .unify: "film.stack"
        case .models: "cpu"
        case .ai: "sparkles"
        case .privacy: "hand.raised"
        case .keyboard: "keyboard"
        case .tools: "wrench.and.screwdriver"
        case .appearance: "circle.lefthalf.filled"
        case .advanced: "gearshape.2"
        }
    }
}

/// One allowed choice for a `.choice` setting.
public struct SettingChoice: Hashable, Codable, Sendable {
    public let value: String
    public let title: String
    public let summary: String?

    public init(value: String, title: String, summary: String? = nil) {
        self.value = value
        self.title = title
        self.summary = summary
    }
}

/// Schema and validation constraints for one setting's value.
public enum SettingValueKind: Equatable, Codable, Sendable {
    case bool
    case int(min: Int, max: Int, allowed: [Int]? = nil, unit: String? = nil)
    case double(min: Double, max: Double, step: Double? = nil, unit: String? = nil)
    case choice([SettingChoice])
    case string(maxBytes: Int = 4096, allowEmpty: Bool = true)
    case optionalString(maxBytes: Int = 4096)
    case stringList(allowedValues: [String]? = nil, maxItems: Int = 64)

    public var typeName: String {
        switch self {
        case .bool: "bool"
        case .int: "int"
        case .double: "double"
        case .choice: "choice"
        case .string: "string"
        case .optionalString: "optionalString"
        case .stringList: "stringList"
        }
    }
}

/// A typed setting value that encodes and decodes as a natural JSON primitive (not a tagged wrapper object).
public enum SettingValue: Equatable, Hashable, Codable, Sendable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case stringList([String])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
            return
        }
        if let value = try? container.decode(Bool.self) {
            self = .bool(value)
            return
        }
        if let value = try? container.decode(Int.self) {
            self = .int(value)
            return
        }
        if let value = try? container.decode(Double.self) {
            self = .double(value)
            return
        }
        if let value = try? container.decode(String.self) {
            self = .string(value)
            return
        }
        if let value = try? container.decode([String].self) {
            self = .stringList(value)
            return
        }
        throw DecodingError.dataCorruptedError(
            in: container,
            debugDescription: "Setting value must be a JSON boolean, number, string, string array, or null."
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .stringList(let value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }

    public var boolValue: Bool? {
        guard case .bool(let value) = self else { return nil }
        return value
    }

    public var intValue: Int? {
        guard case .int(let value) = self else { return nil }
        return value
    }

    public var doubleValue: Double? {
        switch self {
        case .double(let value): value
        case .int(let value): Double(value)
        default: nil
        }
    }

    public var stringValue: String? {
        guard case .string(let value) = self else { return nil }
        return value
    }

    public var optionalStringValue: String? {
        switch self {
        case .string(let value): value
        case .null: nil
        default: nil
        }
    }

    public var stringListValue: [String]? {
        guard case .stringList(let value) = self else { return nil }
        return value
    }

    public var isNull: Bool {
        if case .null = self { return true }
        return false
    }

    /// Foundation JSON object representation for `JSONSerialization`.
    public var jsonObject: Any {
        switch self {
        case .bool(let value): value
        case .int(let value): value
        case .double(let value): value
        case .string(let value): value
        case .stringList(let value): value
        case .null: NSNull()
        }
    }
}

/// Behavioural flags on a setting descriptor.
public struct SettingFlags: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let needsRestart = Self(rawValue: 1 << 0)
    public static let usesNetwork = Self(rawValue: 1 << 1)
    public static let requiresDownload = Self(rawValue: 1 << 2)
    public static let requiresPermission = Self(rawValue: 1 << 3)
    public static let advanced = Self(rawValue: 1 << 4)
    public static let appliesToNewEdits = Self(rawValue: 1 << 5)

    public var names: [String] {
        var result: [String] = []
        if contains(.needsRestart) { result.append("needsRestart") }
        if contains(.usesNetwork) { result.append("usesNetwork") }
        if contains(.requiresDownload) { result.append("requiresDownload") }
        if contains(.requiresPermission) { result.append("requiresPermission") }
        if contains(.advanced) { result.append("advanced") }
        if contains(.appliesToNewEdits) { result.append("appliesToNewEdits") }
        return result
    }
}

/// Records where a setting lived before the unified registry, for one-time migration and legacy mirroring.
public struct LegacySettingStorage: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        case preferencesV1(field: String)
        case userDefaults(key: String)
    }

    public let origin: Origin
    public let notes: String?

    public init(origin: Origin, notes: String? = nil) {
        self.origin = origin
        self.notes = notes
    }

    public static func preferencesV1(_ field: String, notes: String? = nil) -> Self {
        Self(origin: .preferencesV1(field: field), notes: notes)
    }

    public static func userDefaults(_ key: String, notes: String? = nil) -> Self {
        Self(origin: .userDefaults(key: key), notes: notes)
    }
}

/// One typed setting definition in `SettingsRegistry`.
public struct SettingDescriptor: Identifiable, Equatable, Sendable {
    public let key: String
    public let section: SettingSection
    public let order: Int
    public let title: String
    public let summary: String
    public let searchTerms: [String]
    public let kind: SettingValueKind
    public let defaultValue: SettingValue
    public let flags: SettingFlags
    public let affectsRendering: Bool
    public let legacyStorage: LegacySettingStorage?
    public let appliesToNote: String?
    /// A `.choice` setting also takes any value with this prefix that its list can't name, such as `user:` for an
    /// export preset the person saved.
    public let openChoicePrefix: String?

    public var id: String { key }

    public var effectiveAppliesToNote: String? {
        appliesToNote ?? (flags.contains(.appliesToNewEdits) ? "Applies to new edits — existing edits stay unchanged." : nil)
    }

    public init(
        key: String,
        section: SettingSection,
        order: Int,
        title: String,
        summary: String,
        searchTerms: [String],
        kind: SettingValueKind,
        defaultValue: SettingValue,
        flags: SettingFlags = [],
        affectsRendering: Bool = false,
        legacyStorage: LegacySettingStorage? = nil,
        appliesToNote: String? = nil,
        openChoicePrefix: String? = nil
    ) {
        self.key = key
        self.section = section
        self.order = order
        self.title = title
        self.summary = summary
        self.searchTerms = searchTerms
        self.kind = kind
        self.defaultValue = defaultValue
        self.flags = flags
        self.affectsRendering = affectsRendering
        self.legacyStorage = legacyStorage
        self.appliesToNote = appliesToNote
        self.openChoicePrefix = openChoicePrefix
    }

    private func isOpenChoice(_ value: String) -> Bool {
        guard let openChoicePrefix, value.hasPrefix(openChoicePrefix) else { return false }
        return value.count > openChoicePrefix.count && value.utf8.count <= 120
            && !value.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    private func choiceList(_ choices: [SettingChoice]) -> String {
        (choices.map(\.value) + (openChoicePrefix.map { ["\($0)<name>"] } ?? [])).joined(separator: ", ")
    }

    /// Validates and normalizes `value` against this descriptor's `kind`.
    public func validate(_ value: SettingValue) throws -> SettingValue {
        switch kind {
        case .bool:
            guard case .bool(let flag) = value else {
                throw LuttyError.message("Setting '\(key)' requires a boolean value (true or false).")
            }
            return .bool(flag)

        case .int(let minVal, let maxVal, let allowed, let unit):
            guard case .int(let number) = value else {
                throw LuttyError.message("Setting '\(key)' requires an integer value.")
            }
            if let allowed, !allowed.isEmpty {
                guard allowed.contains(number) else {
                    let list = allowed.map(String.init).joined(separator: ", ")
                    throw LuttyError.message("Setting '\(key)' must be one of: \(list).")
                }
            }
            guard (minVal...maxVal).contains(number) else {
                let suffix = unit.map { " \($0)" } ?? ""
                throw LuttyError.message("Setting '\(key)' must be between \(minVal)\(suffix) and \(maxVal)\(suffix).")
            }
            return .int(number)

        case .double(let minVal, let maxVal, _, let unit):
            let number: Double
            switch value {
            case .double(let raw): number = raw
            case .int(let raw): number = Double(raw)
            default:
                throw LuttyError.message("Setting '\(key)' requires a numeric value.")
            }
            guard number.isFinite else {
                throw LuttyError.message("Setting '\(key)' must be a finite number.")
            }
            guard (minVal...maxVal).contains(number) else {
                let suffix = unit.map { " \($0)" } ?? ""
                throw LuttyError.message("Setting '\(key)' must be between \(Self.formatNumber(minVal))\(suffix) and \(Self.formatNumber(maxVal))\(suffix).")
            }
            return .double(number == 0 ? 0 : number)

        case .choice(let choices):
            guard case .string(let raw) = value else {
                throw LuttyError.message("Setting '\(key)' requires one of: \(choiceList(choices)).")
            }
            if isOpenChoice(raw) { return .string(raw) }
            guard let matched = choices.first(where: { $0.value == raw }) else {
                throw LuttyError.message("Setting '\(key)' must be one of: \(choiceList(choices)).")
            }
            return .string(matched.value)

        case .string(let maxBytes, let allowEmpty):
            guard case .string(let text) = value else {
                throw LuttyError.message("Setting '\(key)' requires a string value.")
            }
            if !allowEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw LuttyError.message("Setting '\(key)' cannot be empty.")
            }
            guard text.utf8.count <= maxBytes else {
                throw LuttyError.message("Setting '\(key)' exceeds the \(maxBytes)-byte limit.")
            }
            return .string(text)

        case .optionalString(let maxBytes):
            switch value {
            case .null:
                return .null
            case .string(let raw):
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    return .null
                }
                guard trimmed.utf8.count <= maxBytes else {
                    throw LuttyError.message("Setting '\(key)' exceeds the \(maxBytes)-byte limit.")
                }
                return .string(trimmed)
            default:
                throw LuttyError.message("Setting '\(key)' requires a string or null (auto).")
            }

        case .stringList(let allowedValues, let maxItems):
            guard case .stringList(let rawItems) = value else {
                throw LuttyError.message("Setting '\(key)' requires a list of strings.")
            }
            guard rawItems.count <= max(maxItems * 4, 256) else {
                throw LuttyError.message("Setting '\(key)' allows at most \(maxItems) items.")
            }
            var trimmedItems: [String] = []
            trimmedItems.reserveCapacity(rawItems.count)
            for item in rawItems {
                let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else {
                    throw LuttyError.message("Setting '\(key)' cannot contain empty list items.")
                }
                trimmedItems.append(trimmed)
            }
            if let allowedValues {
                let allowedSet = Set(allowedValues)
                let isEnhanceStepList = key == "editing.enhance.stillSteps" || key == "editing.enhance.videoSteps"
                var normalizedItems: [String] = []
                normalizedItems.reserveCapacity(trimmedItems.count)
                for item in trimmedItems {
                    if allowedSet.contains(item) {
                        normalizedItems.append(item)
                    } else if isEnhanceStepList, let expanded = EnhanceStep.expandToken(item) {
                        // Preserve legacy saved overrides/imports containing "colour" or "frame".
                        for step in expanded where allowedSet.contains(step.rawValue) {
                            normalizedItems.append(step.rawValue)
                        }
                    } else {
                        throw LuttyError.message("Setting '\(key)' item '\(item)' is not allowed; valid items: \(allowedValues.joined(separator: ", ")).")
                    }
                }
                let chosen = Set(normalizedItems)
                let ordered = allowedValues.filter(chosen.contains)
                guard ordered.count <= maxItems else {
                    throw LuttyError.message("Setting '\(key)' allows at most \(maxItems) items.")
                }
                return .stringList(ordered)
            }
            var seen: Set<String> = []
            var deduped: [String] = []
            for item in trimmedItems where seen.insert(item).inserted {
                deduped.append(item)
            }
            guard deduped.count <= maxItems else {
                throw LuttyError.message("Setting '\(key)' allows at most \(maxItems) items.")
            }
            return .stringList(deduped)
        }
    }

    /// Parses a CLI string argument into a validated `SettingValue` for this descriptor.
    public func parseCLIValue(_ raw: String) throws -> SettingValue {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .bool:
            switch trimmed.lowercased() {
            case "true", "on", "yes", "1":
                return try validate(.bool(true))
            case "false", "off", "no", "0":
                return try validate(.bool(false))
            default:
                throw LuttyError.message("Setting '\(key)' expects true/false (or on/off), got '\(raw)'.")
            }

        case .int:
            guard let number = Int(trimmed) else {
                throw LuttyError.message("Setting '\(key)' expects an integer, got '\(raw)'.")
            }
            return try validate(.int(number))

        case .double:
            guard let number = Double(trimmed), number.isFinite else {
                throw LuttyError.message("Setting '\(key)' expects a finite number, got '\(raw)'.")
            }
            return try validate(.double(number))

        case .choice(let choices):
            if let exact = choices.first(where: { $0.value == trimmed }) {
                return try validate(.string(exact.value))
            }
            if let caseInsensitive = choices.first(where: { $0.value.caseInsensitiveCompare(trimmed) == .orderedSame }) {
                return try validate(.string(caseInsensitive.value))
            }
            if isOpenChoice(trimmed) { return try validate(.string(trimmed)) }
            throw LuttyError.message("Setting '\(key)' must be one of: \(choiceList(choices)).")

        case .string:
            return try validate(.string(raw))

        case .optionalString:
            let lowered = trimmed.lowercased()
            if trimmed.isEmpty || lowered == "auto" || lowered == "null" {
                return try validate(.null)
            }
            return try validate(.string(trimmed))

        case .stringList(let allowedValues, _):
            if trimmed.isEmpty || trimmed.lowercased() == "none" || trimmed == "[]" {
                return try validate(.stringList([]))
            }
            let rawItems: [String]
            if trimmed.hasPrefix("[") {
                do {
                    rawItems = try JSONDecoder().decode([String].self, from: Data(trimmed.utf8))
                } catch {
                    throw LuttyError.message("Setting '\(key)' expects a comma-separated list or JSON string array.")
                }
            } else {
                rawItems = trimmed.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
            }
            let pieces = rawItems.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let allowedValues {
                let normalized = try pieces.map { piece -> String in
                    guard !piece.isEmpty else {
                        throw LuttyError.message("Setting '\(key)' cannot contain empty list items.")
                    }
                    if let match = allowedValues.first(where: { $0.caseInsensitiveCompare(piece) == .orderedSame }) {
                        return match
                    }
                    throw LuttyError.message("Setting '\(key)' item '\(piece)' is not allowed; valid items: \(allowedValues.joined(separator: ", ")).")
                }
                return try validate(.stringList(normalized))
            }
            return try validate(.stringList(pieces))
        }
    }

    private static func formatNumber(_ value: Double) -> String {
        if value.rounded(.towardZero) == value, abs(value) < 1e9 {
            return String(Int(value))
        }
        return String(value)
    }
}

public extension SettingDescriptor {
    /// UI slider bounds, step, unit, and default derived from a `.double` setting descriptor.
    struct DoubleSliderSpec: Equatable, Sendable {
        public let range: ClosedRange<Double>
        public let step: Double?
        public let unit: String?
        public let defaultValue: Double

        public init(range: ClosedRange<Double>, step: Double?, unit: String?, defaultValue: Double) {
            self.range = range
            self.step = step
            self.unit = unit
            self.defaultValue = defaultValue
        }
    }

    /// Slider specification when this descriptor has a finite `.double` range, valid positive `step` (if set),
    /// and a finite numeric default.
    var doubleSliderSpec: DoubleSliderSpec? {
        guard case .double(let minVal, let maxVal, let step, let unit) = kind,
              minVal.isFinite, maxVal.isFinite, minVal < maxVal,
              let defaultDouble = defaultValue.doubleValue, defaultDouble.isFinite else { return nil }
        if let step, !(step.isFinite && step > 0) { return nil }
        return DoubleSliderSpec(range: minVal...maxVal, step: step, unit: unit, defaultValue: defaultDouble)
    }

    /// Discrete allowed integers when this descriptor defines a non-empty constrained `.int` list.
    var allowedIntChoices: [Int]? {
        guard case .int(_, _, let allowed, _) = kind, let allowed, !allowed.isEmpty else { return nil }
        return allowed
    }

    /// Choice list when this descriptor has a `.choice` value kind.
    var choices: [SettingChoice]? {
        guard case .choice(let options) = kind else { return nil }
        return options
    }
}
