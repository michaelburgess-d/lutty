import Darwin
import Foundation

public struct AutoBiasKey: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case still, video

        public init(source: URL) {
            self = GradeEngine.isVideo(source) ? .video : .still
        }
    }

    public let profile: InputProfile?
    public let kind: Kind?

    public init(profile: InputProfile? = nil, kind: Kind? = nil) {
        self.profile = profile
        self.kind = kind
    }
}

/// Shared Personal Auto preferences. Grades hold their own copy of the resolved offset.
public struct AutoBiasStore: Sendable {
    public struct Entry: Codable, Sendable {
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
        let version: Int
        let entries: [Entry]
    }

    private static let maximumSize = 64 * 1024
    public let directory: URL
    private var settings: URL { directory.appending(path: "offsets.json") }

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
        guard stored.version == 1 else { throw LuttyError.message("The Personal Auto preferences need a newer Lutty.") }
        guard Set(stored.entries.map(\.key)).count == stored.entries.count else {
            throw LuttyError.message("The Personal Auto preferences contain duplicate entries.")
        }
        for entry in stored.entries { _ = try entry.resolvedOffset() }
        return stored.entries
    }

    public static func resolve(_ available: [Entry], profile: InputProfile, kind: AutoBiasKey.Kind) -> Entry? {
        for key in [AutoBiasKey(profile: profile, kind: kind), .init(profile: profile), .init(kind: kind), .init()] {
            if let entry = available.first(where: { $0.key == key }) { return entry }
        }
        return nil
    }

    public func set(_ entry: Entry) throws { try set([entry]) }

    public func set(_ updates: [Entry]) throws {
        guard !updates.isEmpty else { return }
        let keys = Set(updates.map(\.key))
        guard keys.count == updates.count else {
            throw LuttyError.message("The Personal Auto preferences contain duplicate entries.")
        }
        for entry in updates { _ = try entry.resolvedOffset() }
        try change { current in
            current.removeAll { keys.contains($0.key) }
            current.append(contentsOf: updates)
        }
    }

    public func changeStrength(_ strength: Double, for entry: Entry) throws {
        try change { current in
            guard let index = current.firstIndex(where: { $0.key == entry.key && $0.offset == entry.offset }) else { return }
            let updated = Entry(key: entry.key, offset: entry.offset, strength: strength)
            _ = try updated.resolvedOffset()
            current[index] = updated
        }
    }

    public func remove(_ key: AutoBiasKey) throws {
        try change { $0.removeAll { $0.key == key } }
    }

    private func change(_ update: (inout [Entry]) throws -> Void) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lock = directory.appending(path: ".lock")
        let descriptor = lock.withUnsafeFileSystemRepresentation { path in
            guard let path else { return Int32(-1) }
            return open(path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
        }
        guard descriptor >= 0 else { throw LuttyError.message("Could not open the Personal Auto preferences lock.") }
        defer { close(descriptor) }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(1))
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            guard code == EWOULDBLOCK, clock.now < deadline else {
                throw LuttyError.message("Could not lock the Personal Auto preferences.")
            }
            try Task.checkCancellation()
            usleep(10_000)
        }
        try Task.checkCancellation()
        var latest = try entries()
        try update(&latest)
        try Task.checkCancellation()
        try Self.data(for: latest).write(to: settings, options: .atomic)
    }

    private static func data(for entries: [Entry]) throws -> Data {
        let sorted = entries.sorted {
            ($0.key.profile?.rawValue ?? "", $0.key.kind?.rawValue ?? "") <
                ($1.key.profile?.rawValue ?? "", $1.key.kind?.rawValue ?? "")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(Settings(version: 1, entries: sorted))
    }
}
