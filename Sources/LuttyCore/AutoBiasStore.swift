import Darwin
import Foundation

public struct AutoBiasKey: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case still, video

        public init(source: URL) {
            self = GradeEngine.isVideo(source) ? .video : .still
        }
    }

    public let camera: AutoBiasCameraIdentity?
    public let profile: InputProfile?
    public let kind: Kind?

    public init(profile: InputProfile? = nil, kind: Kind? = nil) {
        self.camera = nil
        self.profile = profile
        self.kind = kind
    }

    public init(camera: AutoBiasCameraIdentity?, profile: InputProfile? = nil, kind: Kind? = nil) {
        self.camera = camera
        self.profile = profile
        self.kind = kind
    }

    /// Default save key for an item: camera + kind when capture metadata identifies a camera,
    /// otherwise input profile + kind.
    public static func preferred(camera: AutoBiasCameraIdentity?, profile: InputProfile, kind: Kind) -> Self {
        if let camera {
            return Self(camera: camera, kind: kind)
        }
        return Self(profile: profile, kind: kind)
    }

    /// Default save key derived from Plan 53 capture metadata.
    public static func preferred(metadata: MediaMetadata?, profile: InputProfile, kind: Kind) -> Self {
        preferred(camera: AutoBiasCameraIdentity(metadata: metadata), profile: profile, kind: kind)
    }

    private enum CodingKeys: String, CodingKey {
        case camera, profile, kind
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: AutoBiasDynamicCodingKey.self)
        if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
            throw DecodingError.dataCorrupted(.init(
                codingPath: raw.codingPath + [unknown],
                debugDescription: "Unknown Personal Auto key field \(unknown.stringValue)."
            ))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.camera = try container.decodeIfPresent(AutoBiasCameraIdentity.self, forKey: .camera)
        self.profile = try container.decodeIfPresent(InputProfile.self, forKey: .profile)
        self.kind = try container.decodeIfPresent(Kind.self, forKey: .kind)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(camera, forKey: .camera)
        try container.encodeIfPresent(profile, forKey: .profile)
        try container.encodeIfPresent(kind, forKey: .kind)
    }
}

/// Shared Personal Auto preferences. Grades hold their own copy of the resolved offset.
public struct AutoBiasStore: Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let key: AutoBiasKey
        public let offset: AutoBias
        public let strength: Double

        public init(key: AutoBiasKey, offset: AutoBias, strength: Double = 1) {
            self.key = key
            self.offset = offset
            self.strength = strength
        }

        public func resolvedOffset() throws -> AutoBias? {
            guard strength.isFinite, (0...1).contains(strength) else {
                throw LuttyError.message("Personal Auto strength must be between zero and one.")
            }
            let resolved = try AutoBias(offsets: offset.offsets.mapValues { $0 * strength })
            return resolved.isEmpty ? nil : resolved
        }
    }

    private struct Settings: Codable {
        static let legacyVersion = 1
        static let currentVersion = 2

        let version: Int
        let entries: [Entry]

        private enum CodingKeys: String, CodingKey {
            case version, entries
        }

        init(version: Int, entries: [Entry]) {
            self.version = version
            self.entries = entries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            // Defer version refusal to `read(from:)` so future key fields report a version mismatch cleanly.
            guard (Self.legacyVersion...Self.currentVersion).contains(version) else {
                entries = []
                return
            }
            entries = try container.decode([Entry].self, forKey: .entries)
        }
    }

    private struct SuggestionSettings: Codable {
        static let currentVersion = 1

        let version: Int
        let evidence: AutoBiasSuggestionEvidence

        private enum CodingKeys: String, CodingKey {
            case version, evidence
        }

        init(version: Int, evidence: AutoBiasSuggestionEvidence) {
            self.version = version
            self.evidence = evidence
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            guard version == Self.currentVersion else {
                evidence = AutoBiasSuggestionEvidence()
                return
            }
            evidence = try container.decode(AutoBiasSuggestionEvidence.self, forKey: .evidence)
        }
    }

    private enum SuggestionsRead {
        case loaded(AutoBiasSuggestionEvidence)
        case damaged
        case newerVersion
    }

    private static let maximumSize = 64 * 1024
    public let directory: URL
    private var settings: URL { directory.appending(path: "offsets.json") }
    private var suggestionsFile: URL { directory.appending(path: "suggestions.json") }

    public init(directory: URL) { self.directory = directory }

    public static var shared: Self {
        if let override = ProcessInfo.processInfo.environment["LUTTY_AUTO_BIAS_DIR"], !override.isEmpty {
            return Self(directory: URL(fileURLWithPath: override, isDirectory: true))
        }
        return Self(directory: URL.applicationSupportDirectory.appending(path: "Lutty/Auto Bias", directoryHint: .isDirectory))
    }

    public func entries() throws -> [Entry] {
        do {
            return try Self.read(from: settings)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return []
        }
    }

    public func importPreferences(from url: URL) throws {
        try set(Self.read(from: url))
    }

    public func exportPreferences(to url: URL) throws {
        try Self.data(for: entries()).write(to: url, options: .atomic)
    }

    private static func read(from url: URL) throws -> [Entry] {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let bytes = try handle.read(upToCount: Self.maximumSize + 1) ?? Data()
        guard bytes.count <= Self.maximumSize else { throw LuttyError.message("The Personal Auto preferences are too large.") }
        let stored = try JSONDecoder().decode(Settings.self, from: bytes)
        if stored.version > Settings.currentVersion {
            throw LuttyError.message("The Personal Auto preferences need a newer Lutty.")
        }
        guard stored.version >= Settings.legacyVersion else {
            throw LuttyError.message("The Personal Auto preferences version is not supported.")
        }
        guard stored.version >= Settings.currentVersion || stored.entries.allSatisfy({ $0.key.camera == nil }) else {
            throw LuttyError.message("Camera-specific Personal Auto preferences need version 2.")
        }
        guard Set(stored.entries.map(\.key)).count == stored.entries.count else {
            throw LuttyError.message("The Personal Auto preferences contain duplicate entries.")
        }
        for entry in stored.entries { _ = try entry.resolvedOffset() }
        return stored.entries
    }

    /// Deterministic lookup order from most specific to global fallback:
    /// camera keys (`camera+profile+kind`, `camera+kind`, `camera+profile`, `camera`) when a camera is known,
    /// followed by `profile+kind`, `profile`, `kind`, and the global fallback.
    public static func lookupKeys(camera: AutoBiasCameraIdentity? = nil, profile: InputProfile,
                                  kind: AutoBiasKey.Kind) -> [AutoBiasKey] {
        var keys: [AutoBiasKey] = []
        if let camera {
            keys.append(AutoBiasKey(camera: camera, profile: profile, kind: kind))
            keys.append(AutoBiasKey(camera: camera, kind: kind))
            keys.append(AutoBiasKey(camera: camera, profile: profile))
            keys.append(AutoBiasKey(camera: camera))
        }
        keys.append(AutoBiasKey(profile: profile, kind: kind))
        keys.append(AutoBiasKey(profile: profile))
        keys.append(AutoBiasKey(kind: kind))
        keys.append(AutoBiasKey())
        return keys
    }

    public static func resolve(_ available: [Entry], profile: InputProfile, kind: AutoBiasKey.Kind) -> Entry? {
        resolve(available, camera: nil, profile: profile, kind: kind)
    }

    public static func resolve(_ available: [Entry], camera: AutoBiasCameraIdentity?, profile: InputProfile,
                               kind: AutoBiasKey.Kind) -> Entry? {
        for key in lookupKeys(camera: camera, profile: profile, kind: kind) {
            if let entry = available.first(where: { $0.key == key }) { return entry }
        }
        return nil
    }

    public static func resolve(_ available: [Entry], metadata: MediaMetadata?, profile: InputProfile,
                               kind: AutoBiasKey.Kind) -> Entry? {
        resolve(available, camera: AutoBiasCameraIdentity(metadata: metadata), profile: profile, kind: kind)
    }

    public func set(_ entry: Entry) throws { try set([entry]) }

    public func set(_ updates: [Entry]) throws {
        guard !updates.isEmpty else { return }
        let keys = Set(updates.map(\.key))
        guard keys.count == updates.count else {
            throw LuttyError.message("The Personal Auto preferences contain duplicate entries.")
        }
        for entry in updates { _ = try entry.resolvedOffset() }
        try withLock {
            try Task.checkCancellation()
            var latest = try entries()
            latest.removeAll { keys.contains($0.key) }
            latest.append(contentsOf: updates)
            try Task.checkCancellation()
            try Self.data(for: latest).write(to: settings, options: .atomic)
            var keysToClear: [AutoBiasSuggestionKey] = []
            for entry in updates where entry.key.profile == nil {
                if let camera = entry.key.camera, let kind = entry.key.kind {
                    keysToClear.append(AutoBiasSuggestionKey(camera: camera, kind: kind))
                }
            }
            cleanupSuggestionsBestEffort(clearing: keysToClear)
        }
    }

    public func changeStrength(_ strength: Double, for entry: Entry) throws {
        try change { current in
            guard let index = current.firstIndex(where: { $0.key == entry.key && $0.offset == entry.offset }) else { return }
            let updated = Entry(key: current[index].key, offset: current[index].offset, strength: strength)
            _ = try updated.resolvedOffset()
            current[index] = updated
        }
    }

    public func remove(_ key: AutoBiasKey) throws {
        try change { $0.removeAll { $0.key == key } }
    }

    // MARK: - Stage 2 Local Suggestions

    /// Reads local suggestion evidence from `suggestions.json`. Kept on this Mac and omitted from JSON export.
    public func suggestionEvidence() throws -> AutoBiasSuggestionEvidence {
        switch try readSuggestionsState() {
        case .loaded(let evidence):
            return evidence
        case .damaged:
            return AutoBiasSuggestionEvidence()
        case .newerVersion:
            throw LuttyError.message("The Personal Auto suggestions need a newer Lutty.")
        }
    }

    /// Returns a suggestion for `key` when the local evidence meets the threshold and no camera+kind offset is saved.
    public func suggestion(for key: AutoBiasSuggestionKey) throws -> AutoBiasSuggestion? {
        let currentEntries = try entries()
        let evidence = try suggestionEvidence()
        return evidence.suggestion(for: key, existingEntries: currentEntries)
    }

    /// Records or removes one file's post-Auto manual observation and returns any resulting suggestion for `key`.
    @discardableResult
    public func recordObservation(
        fileID: String,
        key: AutoBiasSuggestionKey,
        offset: AutoBias?
    ) throws -> AutoBiasSuggestion? {
        try withLock {
            let currentEntries = try entries()
            var evidence: AutoBiasSuggestionEvidence
            let forceWrite: Bool
            switch try readSuggestionsState() {
            case .loaded(let loaded):
                evidence = loaded
                forceWrite = false
            case .damaged:
                evidence = AutoBiasSuggestionEvidence()
                forceWrite = true
            case .newerVersion:
                throw LuttyError.message("The Personal Auto suggestions need a newer Lutty.")
            }
            let changed = evidence.record(
                fileID: fileID,
                key: key,
                offset: offset,
                existingEntries: currentEntries
            )
            if changed || forceWrite {
                try writeSuggestions(evidence)
            }
            return evidence.suggestion(for: key, existingEntries: currentEntries)
        }
    }

    /// Removes every observation recorded for `fileID` (for example after Undo).
    public func removeObservedFile(fileID: String) throws {
        try removeObservedFiles([fileID])
    }

    /// Removes every observation recorded for any file in `fileIDs` in one locked write.
    public func removeObservedFiles(_ fileIDs: Set<String>) throws {
        guard !fileIDs.isEmpty, FileManager.default.fileExists(atPath: suggestionsFile.path) else { return }
        try withLock {
            switch try readSuggestionsState() {
            case .loaded(var evidence):
                if evidence.removeFiles(fileIDs) {
                    try writeSuggestions(evidence)
                }
            case .damaged:
                try writeSuggestions(AutoBiasSuggestionEvidence())
            case .newerVersion:
                throw LuttyError.message("The Personal Auto suggestions need a newer Lutty.")
            }
        }
    }

    /// Permanently dismisses suggestions for `key`.
    public func dismissSuggestion(for key: AutoBiasSuggestionKey) throws {
        try withLock {
            var evidence: AutoBiasSuggestionEvidence
            let forceWrite: Bool
            switch try readSuggestionsState() {
            case .loaded(let loaded):
                evidence = loaded
                forceWrite = false
            case .damaged:
                evidence = AutoBiasSuggestionEvidence()
                forceWrite = true
            case .newerVersion:
                throw LuttyError.message("The Personal Auto suggestions need a newer Lutty.")
            }
            if evidence.dismiss(key) || forceWrite {
                try writeSuggestions(evidence)
            }
        }
    }

    /// Saves the suggested average offset for `suggestion.key` and clears its accumulated evidence in one locked step.
    public func acceptSuggestion(_ suggestion: AutoBiasSuggestion) throws {
        let entry = Entry(key: suggestion.key.autoBiasKey, offset: suggestion.offset)
        _ = try entry.resolvedOffset()
        try withLock {
            try Task.checkCancellation()
            var latest = try entries()
            latest.removeAll { $0.key == entry.key }
            latest.append(entry)
            try Task.checkCancellation()
            try Self.data(for: latest).write(to: settings, options: .atomic)
            cleanupSuggestionsBestEffort(clearing: [suggestion.key])
        }
    }

    private func cleanupSuggestionsBestEffort(clearing keys: [AutoBiasSuggestionKey]) {
        guard let state = try? readSuggestionsState() else { return }
        switch state {
        case .newerVersion:
            return
        case .damaged:
            try? writeSuggestions(AutoBiasSuggestionEvidence())
        case .loaded(var evidence):
            var cleared = false
            for key in keys {
                if evidence.clearGroup(key) {
                    cleared = true
                }
            }
            if cleared {
                try? writeSuggestions(evidence)
            }
        }
    }

    private func readSuggestionsState() throws -> SuggestionsRead {
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: suggestionsFile)
            defer { try? handle.close() }
            data = try handle.read(upToCount: Self.maximumSize + 1) ?? Data()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .loaded(AutoBiasSuggestionEvidence())
        }
        guard data.count <= Self.maximumSize else {
            return .damaged
        }
        let stored: SuggestionSettings
        do {
            stored = try JSONDecoder().decode(SuggestionSettings.self, from: data)
        } catch {
            return .damaged
        }
        if stored.version > SuggestionSettings.currentVersion {
            return .newerVersion
        }
        guard stored.version == SuggestionSettings.currentVersion else {
            return .damaged
        }
        return .loaded(stored.evidence)
    }

    private func writeSuggestions(_ evidence: AutoBiasSuggestionEvidence) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        let payload = try encoder.encode(SuggestionSettings(version: SuggestionSettings.currentVersion, evidence: evidence))
        try payload.write(to: suggestionsFile, options: .atomic)
    }

    private func change(_ update: (inout [Entry]) throws -> Void) throws {
        try withLock {
            try Task.checkCancellation()
            var latest = try entries()
            try update(&latest)
            try Task.checkCancellation()
            try Self.data(for: latest).write(to: settings, options: .atomic)
        }
    }

    private func withLock<Value>(_ body: () throws -> Value) throws -> Value {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockURL = directory.appending(path: ".lock")
        var bodyResult: Result<Value, Error>?
        do {
            try POSIXFileLock.withExclusiveLock(
                at: lockURL,
                createParentDirectory: false,
                timeout: .seconds(1),
                checkCancellation: true
            ) {
                bodyResult = Result { try body() }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch is POSIXError {
            throw LuttyError.message("Could not lock the Personal Auto preferences.")
        }
        switch bodyResult {
        case .success(let value): return value
        case .failure(let error): throw error
        case nil: throw LuttyError.message("Could not lock the Personal Auto preferences.")
        }
    }

    private static func data(for entries: [Entry]) throws -> Data {
        let sorted = entries.sorted { left, right in
            let leftCamera = left.key.camera?.sortKey ?? ("", "")
            let rightCamera = right.key.camera?.sortKey ?? ("", "")
            return (leftCamera.0, leftCamera.1, left.key.profile?.rawValue ?? "", left.key.kind?.rawValue ?? "") <
                (rightCamera.0, rightCamera.1, right.key.profile?.rawValue ?? "", right.key.kind?.rawValue ?? "")
        }
        let version = sorted.contains { $0.key.camera != nil } ? Settings.currentVersion : Settings.legacyVersion
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(Settings(version: version, entries: sorted))
    }
}
