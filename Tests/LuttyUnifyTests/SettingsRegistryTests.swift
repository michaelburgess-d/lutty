import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SettingsRegistryTests {
    private func makeTempDirectory(_ name: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-settings-test-\(name)-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeSuiteDefaults(_ name: String) -> (defaults: UserDefaults, suiteName: String) {
        let suiteName = "com.lutty.tests.settings.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    /// Nothing uses the network or asks for a permission until the person turns it on.
    @Test func privacyDefaultsAreOffOnFreshProfile() throws {
        let dir = try makeTempDirectory("privacy")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(directory: dir)
        let privacy = SettingsRegistry.privacyDescriptors
        // Privacy lists every setting that uses the network or needs a permission.
        #expect(Set(privacy.map(\.key)) == Set(SettingsRegistry.all.filter {
            $0.flags.contains(.usesNetwork) || $0.flags.contains(.requiresPermission)
        }.map(\.key)))
        #expect(privacy.contains { $0.flags.contains(.usesNetwork) })
        #expect(privacy.contains { $0.flags.contains(.requiresPermission) })

        for descriptor in privacy {
            let value = store.value(for: descriptor.key)
            switch descriptor.kind {
            case .bool:
                #expect(value == .bool(false), "Privacy boolean setting \(descriptor.key) must default to false")
            case .choice:
                #expect(value == .string("disconnected") || value == .string("off"),
                        "Privacy choice setting \(descriptor.key) must default to disconnected/off, got \(String(describing: value))")
            case .optionalString:
                #expect(value == .null,
                        "Privacy optional string setting \(descriptor.key) must default to null, got \(String(describing: value))")
            default:
                Issue.record("Unexpected privacy setting kind for \(descriptor.key)")
            }
        }

        // Return in the command palette moves a setting to its next value. These open their page instead, and any
        // setting that does change there stays valid and comes back to its default.
        for key in privacy.map(\.key) + ["ai.cloud.enabled", "ai.generation.defaultMode",
                                         "ai.generation.stripReferenceMetadata", "media.placeNames.enabled",
                                         "editing.history.coalesceMs", "tools.ffmpegPath"] {
            let descriptor = try #require(SettingsRegistry.descriptor(for: key))
            #expect(!descriptor.changesInPlace && descriptor.nextValue(after: descriptor.defaultValue) == nil, "\(key)")
        }
        #expect(SettingsRegistry.all.contains { $0.changesInPlace })
        for descriptor in SettingsRegistry.all where descriptor.changesInPlace {
            var value = descriptor.defaultValue
            var seen = 0
            repeat {
                value = try descriptor.validate(#require(descriptor.nextValue(after: value)))
                seen += 1
            } while value != descriptor.defaultValue && seen < 20
            #expect(value == descriptor.defaultValue, "\(descriptor.key) never comes back to its default")
        }
    }

    @Test func concurrentSettingsStoreTransactionsPreserveAllUpdates() async throws {
        let dir = try makeTempDirectory("concurrent")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(directory: dir)
        let descriptors = Array(SettingsRegistry.all.prefix(12))
        let expected: [String: SettingValue] = Dictionary(
            uniqueKeysWithValues: descriptors.map { ($0.key, nonDefaultValue(for: $0)) }
        )

        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, descriptor) in descriptors.enumerated() {
                let targetValue = expected[descriptor.key]!
                group.addTask {
                    if index % 3 == 0 {
                        _ = try store.setValues([descriptor.key: targetValue])
                    } else {
                        _ = try store.set(targetValue, for: descriptor.key)
                    }
                    _ = store.value(for: descriptor.key)
                    _ = store.allOverrides()
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    try store.reload()
                }
            }
            try await group.waitForAll()
        }

        let memoryOverrides = store.allOverrides()
        let diskStore = SettingsStore(directory: dir)
        let diskOverrides = diskStore.allOverrides()
        #expect(memoryOverrides == diskOverrides)
        for (key, value) in expected {
            #expect(memoryOverrides[key] == value, "Lost concurrent update for \(key)")
            #expect(diskOverrides[key] == value, "Disk missing concurrent update for \(key)")
        }
    }

    @Test func corruptOversizedInvalidVersionAndNonRegularDiskFilesRefuseWrites() throws {
        let (defaults, suiteName) = makeSuiteDefaults("corrupt-guard")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let cases: [(name: String, setup: (URL) throws -> Data?)] = [
            ("corrupt-json", { file in
                let raw = Data("{not valid json".utf8)
                try raw.write(to: file)
                return raw
            }),
            ("truncated-json", { file in
                let raw = Data(#"{"version":2,"overrides":{"appearance.theme":"#.utf8)
                try raw.write(to: file)
                return raw
            }),
            ("oversized", { file in
                let padding = String(repeating: "x", count: SettingsStore.maximumFileBytes + 64)
                let raw = Data(#"{"version":2,"overrides":{"tools.ffmpegPath":"\#(padding)"}}"#.utf8)
                try raw.write(to: file)
                return raw
            }),
            ("version-zero", { file in
                let raw = Data(#"{"version":0,"overrides":{"appearance.theme":"graphite"}}"#.utf8)
                try raw.write(to: file)
                return raw
            }),
            ("newer-version", { file in
                let raw = Data(#"{"version":99,"overrides":{}}"#.utf8)
                try raw.write(to: file)
                return raw
            }),
            ("directory", { file in
                try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
                return nil
            }),
            ("fifo", { file in
                let rc = mkfifo(file.path, 0o600)
                #expect(rc == 0, "mkfifo failed with errno \(errno)")
                return nil
            }),
        ]

        for (name, setup) in cases {
            let dir = try makeTempDirectory("fault-\(name)")
            defer { try? FileManager.default.removeItem(at: dir) }
            let file = dir.appending(path: "overrides.json")
            let expectedBytes = try setup(file)

            let store = SettingsStore(directory: dir)
            let problem = try #require(store.loadError, "Expected loadError for \(name)")
            #expect(problem.contains("uses the default settings and saves no changes"), "\(name): \(problem)")
            #expect(problem.contains(name == "newer-version" ? "Update Lutty" : "Trash"),
                    "\(name) doesn’t say what to do: \(problem)")
            #expect(throws: Error.self) { try store.checkReadable() }
            #expect(throws: Error.self) { _ = try store.set(.string("graphite"), for: "appearance.theme") }
            #expect(throws: Error.self) { _ = try store.setValues(["appearance.theme": .string("graphite")]) }
            #expect(throws: Error.self) { _ = try store.reset(key: "appearance.theme") }
            #expect(throws: Error.self) { _ = try store.reset(keys: ["appearance.theme"]) }
            #expect(throws: Error.self) { _ = try store.resetAll() }
            #expect(throws: Error.self) { _ = try store.exportData() }
            #expect(throws: Error.self) { _ = try SettingsMigration.migrateIfNeeded(from: defaults, into: store) }

            if let expectedBytes {
                #expect(try Data(contentsOf: file) == expectedBytes, "File was modified on \(name)")
            } else {
                #expect(throws: Error.self) { _ = try SettingsStore.readSettingsFile(at: file) }
            }

            // Moving the file away, as the message says, clears the problem.
            try FileManager.default.removeItem(at: file)
            try store.reload()
            #expect(store.loadError == nil, "\(name)")
        }
    }

    private func nonDefaultValue(for descriptor: SettingDescriptor) -> SettingValue {
        switch descriptor.kind {
        case .bool:
            return .bool(!(descriptor.defaultValue.boolValue ?? false))
        case .int(let minVal, let maxVal, let allowed, _):
            if let allowed, let other = allowed.first(where: { .int($0) != descriptor.defaultValue }) {
                return .int(other)
            }
            let current = descriptor.defaultValue.intValue ?? minVal
            return .int(current == maxVal ? minVal : min(maxVal, current + 1))
        case .double(let minVal, let maxVal, let step, _):
            let current = descriptor.defaultValue.doubleValue ?? minVal
            let delta = step ?? ((maxVal - minVal) / 10)
            let candidate = current + delta <= maxVal ? current + delta : max(minVal, current - delta)
            return .double(candidate)
        case .choice(let choices):
            let other = choices.first { .string($0.value) != descriptor.defaultValue }!
            return .string(other.value)
        case .string:
            return .string("custom-value")
        case .optionalString:
            return .string("/tmp/custom-tool-path")
        case .stringList(let allowedValues, _):
            if let allowedValues {
                let candidate = allowedValues
                return .stringList(candidate) == descriptor.defaultValue ? .stringList([]) : .stringList(candidate)
            }
            return .stringList(["custom"])
        }
    }

    // MARK: - 9. UI Pilot Metadata Helpers (Plan UI Foundation Slice F)
}
