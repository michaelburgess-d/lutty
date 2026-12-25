import CryptoKit
import Foundation

/// Camera and media kind grouped for Stage 2 Personal Auto suggestions.
public struct AutoBiasSuggestionKey: Codable, Hashable, Sendable {
    public let camera: AutoBiasCameraIdentity
    public let kind: AutoBiasKey.Kind

    public init(camera: AutoBiasCameraIdentity, kind: AutoBiasKey.Kind) {
        self.camera = camera
        self.kind = kind
    }

    /// Matching preference key saved when the suggestion is accepted.
    public var autoBiasKey: AutoBiasKey {
        AutoBiasKey(camera: camera, kind: kind)
    }
}

/// Origin of a post-Auto Picture change. Only direct manual adjustments count toward suggestions.
public enum AutoBiasObservationSource: Sendable {
    case manual
    case undone
    case pasted
    case recipe
    case automation
    case linkedLook
}

/// A one-time Personal Auto suggestion derived from repeated same-sign tweaks on five or more distinct files
/// from the same camera and kind.
public struct AutoBiasSuggestion: Equatable, Sendable {
    /// Minimum number of distinct files with the same slider and same sign before suggesting.
    public static let threshold = 5

    public let key: AutoBiasSuggestionKey
    public let offset: AutoBias
    public let controls: [AutoBias.Control]
    public let fileCount: Int

    public init(key: AutoBiasSuggestionKey, offset: AutoBias, controls: [AutoBias.Control], fileCount: Int) {
        self.key = key
        self.offset = offset
        self.controls = controls
        self.fileCount = fileCount
    }

    /// Plain British-English suggestion note shown in the Enhance bar.
    public var prompt: String {
        let phrases = controls.compactMap { control -> String? in
            guard let value = offset.offsets[control], value != 0 else { return nil }
            return Self.actionPhrase(for: control, positive: value > 0)
        }
        let summary: String
        switch phrases.count {
        case 0:
            summary = "tweak Adjustments"
        case 1:
            summary = phrases[0]
        case 2:
            summary = "\(phrases[0]) and \(phrases[1])"
        default:
            let extra = phrases.count - 2
            summary = "\(phrases[0]), \(phrases[1]) and \(extra) other \(extra == 1 ? "tweak" : "tweaks")"
        }
        return "You usually \(summary) after Auto Adjust. Remember these tweaks?"
    }

    private static func actionPhrase(for control: AutoBias.Control, positive: Bool) -> String {
        switch control {
        case .exposure: positive ? "raise exposure" : "lower exposure"
        case .contrast: positive ? "add contrast" : "reduce contrast"
        case .brilliance: positive ? "add brilliance" : "reduce brilliance"
        case .blackPoint: positive ? "deepen black point" : "lift black point"
        case .highlights: positive ? "raise highlights" : "lower highlights"
        case .shadows: positive ? "lift shadows" : "darken shadows"
        case .saturation: positive ? "add saturation" : "reduce saturation"
        case .vibrance: positive ? "add vibrance" : "reduce vibrance"
        case .warmth: positive ? "add warmth" : "cool the picture"
        case .tint: positive ? "add magenta tint" : "add green tint"
        }
    }
}

/// Bounded local evidence for Stage 2 Personal Auto suggestions, kept on this Mac beside `offsets.json`.
public struct AutoBiasSuggestionEvidence: Codable, Equatable, Sendable {
    public struct Observation: Codable, Equatable, Sendable {
        public let fileID: String
        public let offset: AutoBias

        public init(fileID: String, offset: AutoBias) {
            self.fileID = fileID
            self.offset = offset
        }
    }

    public struct Group: Codable, Equatable, Sendable {
        public let key: AutoBiasSuggestionKey
        public var observations: [Observation]

        public init(key: AutoBiasSuggestionKey, observations: [Observation]) {
            self.key = key
            self.observations = observations
        }
    }

    private static let maxObservationsPerGroup = 16
    private static let maxGroups = 32
    private static let maxDismissed = 128

    public var groups: [Group]
    public var dismissed: [AutoBiasSuggestionKey]

    public init(groups: [Group] = [], dismissed: [AutoBiasSuggestionKey] = []) {
        self.groups = groups
        self.dismissed = dismissed
    }

    /// Compact, path-free file identifier derived from the standardised file path.
    public static func fileIdentifier(for url: URL) -> String {
        let path = url.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// Records a post-Auto change for one file, or removes/ignores it according to `source`.
    /// Returns `true` if the stored evidence changed.
    @discardableResult
    public mutating func record(
        fileID: String,
        key: AutoBiasSuggestionKey,
        offset: AutoBias?,
        source: AutoBiasObservationSource,
        existingEntries: [AutoBiasStore.Entry] = []
    ) -> Bool {
        guard !fileID.isEmpty else { return false }
        switch source {
        case .undone, .pasted, .recipe, .automation, .linkedLook:
            return removeObservation(fileID: fileID, in: key)
        case .manual:
            break
        }
        guard !dismissed.contains(key) else { return false }
        guard !existingEntries.contains(where: { $0.key == key.autoBiasKey }) else { return false }
        guard let offset, !offset.isEmpty else {
            return removeObservation(fileID: fileID, in: key)
        }
        let observation = Observation(fileID: fileID, offset: offset)
        if let index = groups.firstIndex(where: { $0.key == key }) {
            var group = groups.remove(at: index)
            if group.observations.last == observation {
                groups.append(group)
                return false
            }
            group.observations.removeAll { $0.fileID == fileID }
            group.observations.append(observation)
            if group.observations.count > Self.maxObservationsPerGroup {
                group.observations.removeFirst(group.observations.count - Self.maxObservationsPerGroup)
            }
            groups.append(group)
            return true
        }
        groups.append(Group(key: key, observations: [observation]))
        if groups.count > Self.maxGroups {
            groups.removeFirst(groups.count - Self.maxGroups)
        }
        return true
    }

    /// Removes every recorded observation for `fileID` across all camera/kind groups (used on Undo).
    @discardableResult
    public mutating func removeFile(fileID: String) -> Bool {
        var changed = false
        for index in groups.indices.reversed() {
            let before = groups[index].observations.count
            groups[index].observations.removeAll { $0.fileID == fileID }
            if groups[index].observations.count != before {
                changed = true
                if groups[index].observations.isEmpty {
                    groups.remove(at: index)
                }
            }
        }
        return changed
    }

    /// Permanently dismisses suggestions for `key` and drops its accumulated evidence.
    @discardableResult
    public mutating func dismiss(_ key: AutoBiasSuggestionKey) -> Bool {
        var changed = clearGroup(key)
        if !dismissed.contains(key) {
            dismissed.append(key)
            if dismissed.count > Self.maxDismissed {
                dismissed.removeFirst(dismissed.count - Self.maxDismissed)
            }
            changed = true
        }
        return changed
    }

    /// Drops accumulated observations for `key` without marking it dismissed (used when an offset is saved).
    @discardableResult
    public mutating func clearGroup(_ key: AutoBiasSuggestionKey) -> Bool {
        let before = groups.count
        groups.removeAll { $0.key == key }
        return groups.count != before
    }

    /// Returns a suggestion when `key` has no saved camera+kind offset, has not been dismissed, and at least
    /// `AutoBiasSuggestion.threshold` distinct files share the same sign on one or more controls.
    public func suggestion(
        for key: AutoBiasSuggestionKey,
        existingEntries: [AutoBiasStore.Entry]
    ) -> AutoBiasSuggestion? {
        guard !dismissed.contains(key) else { return nil }
        guard !existingEntries.contains(where: { $0.key == key.autoBiasKey }) else { return nil }
        guard let group = groups.first(where: { $0.key == key }),
              group.observations.count >= AutoBiasSuggestion.threshold else { return nil }

        var averaged: [AutoBias.Control: Double] = [:]
        var controls: [AutoBias.Control] = []
        var maxCount = 0

        for control in AutoBias.Control.allCases {
            let values = group.observations.compactMap { $0.offset.offsets[control] }.filter { $0 != 0 }
            guard let last = values.last else { continue }
            let positive = last > 0
            var streak: [Double] = []
            for value in values.reversed() {
                if (value > 0) == positive {
                    streak.append(value)
                } else {
                    break
                }
            }
            guard streak.count >= AutoBiasSuggestion.threshold else { continue }
            let rawMean = streak.reduce(0, +) / Double(streak.count)
            let rounded = (rawMean * 10_000).rounded() / 10_000
            guard rounded != 0, (rounded > 0) == positive else { continue }
            averaged[control] = rounded
            controls.append(control)
            maxCount = max(maxCount, streak.count)
        }

        guard !averaged.isEmpty,
              let offset = try? AutoBias(offsets: averaged),
              !offset.isEmpty else { return nil }
        return AutoBiasSuggestion(key: key, offset: offset, controls: controls, fileCount: maxCount)
    }

    private mutating func removeObservation(fileID: String, in key: AutoBiasSuggestionKey) -> Bool {
        guard let index = groups.firstIndex(where: { $0.key == key }) else { return false }
        let before = groups[index].observations.count
        groups[index].observations.removeAll { $0.fileID == fileID }
        guard groups[index].observations.count != before else { return false }
        if groups[index].observations.isEmpty {
            groups.remove(at: index)
        }
        return true
    }
}
