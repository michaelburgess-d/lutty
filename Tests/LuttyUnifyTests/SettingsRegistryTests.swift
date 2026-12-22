import CoreGraphics
import CoreImage
import Darwin
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyUnify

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

    // MARK: - 4. Overrides-Only Persistence, Resets & Export/Import Round-Trip

    /// Return in the command palette moves a setting to its next value. Every value it can reach must be valid, and
    /// anything that costs money, shares data or needs a permission opens its page instead.
    @Test func quickChangesStayValidAndLeaveSensitiveSettingsAlone() throws {
        for descriptor in SettingsRegistry.all where descriptor.changesInPlace {
            var value = descriptor.defaultValue
            var seen = 0
            repeat {
                value = try descriptor.validate(#require(descriptor.nextValue(after: value)))
                seen += 1
            } while value != descriptor.defaultValue && seen < 20
            #expect(value == descriptor.defaultValue, "\(descriptor.key) never comes back to its default")
        }
        let tips = try #require(SettingsRegistry.descriptor(for: "appearance.tips.enabled"))
        #expect(tips.nextValue(after: .bool(true)) == .bool(false))
        for key in ["ai.cloud.enabled", "ai.generation.defaultMode", "ai.generation.stripReferenceMetadata",
                    "media.placeNames.enabled", "editing.history.coalesceMs", "tools.ffmpegPath"] {
            let descriptor = try #require(SettingsRegistry.descriptor(for: key))
            #expect(!descriptor.changesInPlace && descriptor.nextValue(after: descriptor.defaultValue) == nil)
        }
    }

    // MARK: - 6. Privacy Defaults

    @Test func privacyDefaultsAreOffOnFreshProfile() throws {
        let dir = try makeTempDirectory("privacy")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(directory: dir)
        let privacy = SettingsRegistry.privacyDescriptors
        #expect(!privacy.isEmpty)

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
    }

    // MARK: - 8. Concurrency, Fault Tolerance, Unknown Keys, Fallbacks & Batch Ops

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
            #expect(problem.contains("Trash"), "\(name) doesn’t say what to do: \(problem)")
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
        }
    }

    @Test func aSettingsFileFromANewerVersionAsksForAnUpdate() throws {
        let dir = try makeTempDirectory("newer-version")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "overrides.json")
        try Data(#"{"version":99,"overrides":{}}"#.utf8).write(to: file)
        let store = SettingsStore(directory: dir)
        #expect(store.loadError?.contains("Update Lutty") == true)

        // Moving the file away, as the message says, clears the problem.
        try FileManager.default.removeItem(at: file)
        try store.reload()
        #expect(store.loadError == nil)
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

    private func makeSyntheticImage(width: Int, height: Int) throws -> CIImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let idx = (y * width + x) * 4
                bytes[idx + 0] = UInt8((x * 255) / max(1, width - 1))
                bytes[idx + 1] = UInt8((y * 255) / max(1, height - 1))
                bytes[idx + 2] = UInt8(((x + y) * 127) / max(1, width + height - 2))
                bytes[idx + 3] = 255
            }
        }
        let data = Data(bytes)
        let provider = try #require(CGDataProvider(data: data as CFData))
        let cgImage = try #require(CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: GradeEngine.sRGB,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        ))
        return CIImage(cgImage: cgImage)
    }

    // MARK: - 9. UI Pilot Metadata Helpers (Plan UI Foundation Slice F)

    @Test func wave5NewDescriptorsAppliesToNewEditsAndSectionAliases() throws {
        // 1. New descriptors: startup, on-device models performance/cleanup, and timely tips.
        let reopenLastProject = try #require(SettingsRegistry.descriptor(for: "interface.reopenLastProject"))
        #expect(reopenLastProject.section == .general && reopenLastProject.defaultValue == .bool(true))

        // Start Page and Reopen Last Folder did nothing and are gone. Backups that hold them still import
        // (see `unknownV2KeysWithStructuredValuesSurviveWritesAndImports`).
        #expect(SettingsRegistry.descriptor(for: "general.startPage") == nil)
        #expect(SettingsRegistry.descriptor(for: "general.reopenLastFolder") == nil)

        let computeUnits = try #require(SettingsRegistry.descriptor(for: "models.computeUnits"))
        #expect(computeUnits.section == .models && computeUnits.defaultValue == .string("automatic"))
        #expect(computeUnits.choices?.map(\.value) == ["automatic", "cpuAndNeuralEngine", "cpuAndGPU", "cpuOnly"])
        #expect(try SettingsRegistry.parseCLIValue("cpuOnly", for: "models.computeUnits") == .string("cpuOnly"))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("tpu", for: "models.computeUnits")
        }

        let pauseLowPower = try #require(SettingsRegistry.descriptor(for: "models.pauseOnLowPowerMode"))
        #expect(pauseLowPower.section == .models && pauseLowPower.defaultValue == .bool(true))

        let removeOlder = try #require(SettingsRegistry.descriptor(for: "models.removeOlderVersionsAfterUpdate"))
        #expect(removeOlder.section == .models && removeOlder.defaultValue == .bool(true))

        let tipsEnabled = try #require(SettingsRegistry.descriptor(for: "appearance.tips.enabled"))
        #expect(tipsEnabled.section == .appearance && tipsEnabled.title == "Show tips in the status bar" && tipsEnabled.defaultValue == .bool(true))

        // Reel previews are prepared while idle unless the person turns that off.
        let reelPreviews = try #require(SettingsRegistry.descriptor(for: UnifyIdlePreview.settingKey))
        #expect(reelPreviews.section == .editing && reelPreviews.defaultValue == .bool(true))
        #expect(SettingsRegistry.uiSectionID(forKey: reelPreviews.key) == "editing")

        // 2. `.appliesToNewEdits` flag & effectiveAppliesToNote (UX-255).
        #expect(SettingFlags.appliesToNewEdits.names == ["appliesToNewEdits"])
        let expectedEditSeedingKeys = [
            "editing.enhance.stillSteps",
            "editing.enhance.videoSteps",
            "editing.brush.defaultSize",
            "editing.brush.defaultHardness",
            "editing.brush.defaultFeather",
            "editing.styleAuto.method",
            "timeline.freezeFrame.defaultSeconds",
            "text.title.defaultDurationSeconds",
            "editing.retouch.heal.size",
            "editing.retouch.heal.hardness",
            "editing.retouch.heal.opacity",
            "editing.retouch.tone.size",
            "editing.retouch.tone.hardness",
            "editing.retouch.tone.opacity",
            "editing.retouch.detail.size",
            "editing.retouch.detail.hardness",
            "editing.retouch.detail.opacity",
            "editing.shotMatch.defaultMode",
            "editing.shotMatch.skinAwareWhenFacesFound",
        ]
        for key in expectedEditSeedingKeys {
            let descriptor = try #require(SettingsRegistry.descriptor(for: key), "Missing \(key)")
            #expect(descriptor.flags.contains(.appliesToNewEdits), "\(key) should carry .appliesToNewEdits")
            #expect(descriptor.flags.names.contains("appliesToNewEdits"))
            let note = try #require(descriptor.effectiveAppliesToNote, "\(key) should expose effectiveAppliesToNote")
            #expect(note.hasPrefix("Applies to new "))
        }
        // View-only settings do not carry `.appliesToNewEdits`.
        let theme = try #require(SettingsRegistry.descriptor(for: "appearance.theme"))
        #expect(!theme.flags.contains(.appliesToNewEdits))
        #expect(theme.effectiveAppliesToNote == nil)

        // Default fallback note when `appliesToNote` is omitted on an `.appliesToNewEdits` descriptor.
        let syntheticEditSetting = SettingDescriptor(
            key: "test.editSeed",
            section: .editing,
            order: 0,
            title: "Synthetic Edit Seed",
            summary: "Test descriptor.",
            searchTerms: ["test"],
            kind: .bool,
            defaultValue: .bool(false),
            flags: [.appliesToNewEdits]
        )
        #expect(syntheticEditSetting.effectiveAppliesToNote == "Applies to new edits — existing edits stay unchanged.")

        // 3. Canonical section aliases cover both raw SettingSection names and visible UI tabs.
        #expect(SettingsRegistry.section(matchingAlias: "interface") == .appearance)
        #expect(SettingsRegistry.section(matchingAlias: "ui") == .appearance)
        #expect(SettingsRegistry.section(matchingAlias: "edit") == .editing)
        #expect(SettingsRegistry.section(matchingAlias: "plugins") == .models)
        #expect(SettingsRegistry.section(matchingAlias: "on-device-models") == .models)
        #expect(SettingsRegistry.section(matchingAlias: "ai-generation") == .ai)
        #expect(SettingsRegistry.section(matchingAlias: "shortcuts") == .keyboard)
        #expect(SettingsRegistry.section(matchingAlias: "keys") == .keyboard)
        #expect(SettingsRegistry.section(matchingAlias: "privacy") == .privacy)
        #expect(SettingsRegistry.section(matchingAlias: "nonexistent") == nil)

        #expect(SettingsRegistry.descriptors(matchingSectionName: "interface")?.map(\.key)
            == SettingsRegistry.descriptors(inUISection: "interface")?.map(\.key))
        #expect(SettingsRegistry.descriptors(matchingSectionName: "ui")?.map(\.key)
            == SettingsRegistry.descriptors(inUISection: "interface")?.map(\.key))
        #expect(SettingsRegistry.descriptors(matchingSectionName: "edit")?.map(\.key)
            == SettingsRegistry.descriptors(inUISection: "editing")?.map(\.key))
        #expect(SettingsRegistry.descriptors(matchingSectionName: "plugins")?.map(\.key)
            == SettingsRegistry.entries(in: .models).map(\.key))
        #expect(SettingsRegistry.descriptors(matchingSectionName: "privacy")?.map(\.key)
            == SettingsRegistry.privacyDescriptors.map(\.key))
        #expect(SettingsRegistry.descriptors(matchingSectionName: "nonexistent") == nil)

        // 4. Analysis cache `0` = No limit validation & byteLimit parity.
        #expect(try SettingsRegistry.validate(.int(0), for: "cache.analysis.maxMB") == .int(0))
        #expect(try SettingsRegistry.parseCLIValue("0", for: "cache.analysis.maxMB") == .int(0))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.int(-1), for: "cache.analysis.maxMB")
        }
        #expect(AnalysisCache.byteLimit(forMaxMB: 0) == .max)
        #expect(AnalysisCache.byteLimit(forMaxMB: 4096) == 4096 * 1024 * 1024)

        // 5. Shared `uiSectionID` & `uiSectionTitle` parity across all 61 keys (including UX-121 moves & glossary polish).
        let validUISections: Set<String> = ["interface", "editing", "models", "ai", "privacy", "shortcuts"]
        for descriptor in SettingsRegistry.all {
            let sectionID = SettingsRegistry.uiSectionID(forKey: descriptor.key, descriptor: descriptor)
            #expect(validUISections.contains(sectionID), "Unexpected uiSectionID '\(sectionID)' for \(descriptor.key)")
            #expect(SettingsRegistry.uiSectionTitle(forID: sectionID) != sectionID)
        }
        #expect(SettingsRegistry.uiSectionID(forKey: "interface.reopenLastProject") == "interface")
        #expect(SettingsRegistry.uiSectionID(forKey: DontSaveChoice.settingKey) == "interface")
        #expect(SettingsRegistry.uiSectionID(forKey: ExportLocationChoice.settingKey) == "editing")
        #expect(SettingsRegistry.uiSectionID(forKey: StopCueChoice.settingKey) == "shortcuts")
        #expect(SettingsRegistry.uiSectionID(forKey: "appearance.tips.enabled") == "interface")
        #expect(SettingsRegistry.uiSectionID(forKey: "appearance.viewer.surface") == "interface")
        #expect(SettingsRegistry.uiSectionID(forKey: "cache.preview.maxMB") == "interface")
        #expect(SettingsRegistry.uiSectionID(forKey: "cache.mkv.maxMB") == "interface")
        #expect(SettingsRegistry.uiSectionID(forKey: "tools.developerMode") == "editing")
        #expect(SettingsRegistry.uiSectionID(forKey: "media.placeNames.enabled") == "privacy")
        #expect(SettingsRegistry.uiSectionID(forKey: "export.photosAlbum") == "editing")
        #expect(SettingsRegistry.uiSectionID(forKey: "tools.ffmpegPath") == "editing")
        #expect(SettingsRegistry.uiSectionID(forKey: "editing.history.coalesceMs") == "editing")
        #expect(SettingsRegistry.uiSectionID(forKey: "cache.analysis.maxMB") == "models")
        #expect(SettingsRegistry.uiSectionID(forKey: "models.computeUnits") == "models")
        #expect(SettingsRegistry.uiSectionID(forKey: "ai.cloud.enabled") == "ai")
        #expect(SettingsRegistry.uiSectionID(forKey: "ai.generation.defaultMode") == "ai")
        #expect(SettingsRegistry.uiSectionID(forKey: "ai.generation.stripReferenceMetadata") == "ai")
        #expect(SettingsRegistry.uiSectionTitle(forID: "ai") == "Cloud AI")

        let menuBarKeys = [
            "record.menuBar.enabled",
            "record.menuBar.afterCapture",
            "record.menuBar.countdown",
            "record.menuBar.dropAction",
            "record.menuBar.optionClickAction",
        ]
        for key in menuBarKeys {
            let descriptor = try #require(SettingsRegistry.descriptor(for: key), "Missing menu bar setting \(key)")
            #expect(descriptor.section == .record)
            #expect(!descriptor.affectsRendering)
            #expect(SettingsRegistry.uiSectionID(forKey: key, descriptor: descriptor) == "interface")
            #expect(SettingsRegistry.uiSectionID(forKey: key) == "interface")
        }

        let interfaceKeys = Set(SettingsRegistry.descriptors(matchingSectionName: "interface")?.map(\.key) ?? [])
        #expect(interfaceKeys.contains("interface.reopenLastProject"))
        #expect(interfaceKeys.contains("appearance.viewer.surface"))
        #expect(interfaceKeys.contains("cache.preview.maxMB"))
        #expect(!interfaceKeys.contains("tools.developerMode"))

        let closeGap = try #require(SettingsRegistry.descriptor(for: "editing.timeline.rippleDelete"))
        #expect(closeGap.title == "Close Gap")
        #expect(closeGap.summary.contains("timeline range"))
        #expect(SettingsRegistry.search("ripple delete").contains { $0.key == "editing.timeline.rippleDelete" })

        // 6. Privacy completeness invariant (UX-124): every `.usesNetwork` or `.requiresPermission`
        //    descriptor in `SettingsRegistry.all` must appear in `privacyDescriptors`, and fresh-profile
        //    network defaults must stay off/disconnected.
        let expectedPrivacyKeys = Set(
            SettingsRegistry.all
                .filter { $0.flags.contains(.usesNetwork) || $0.flags.contains(.requiresPermission) }
                .map(\.key)
        )
        #expect(Set(SettingsRegistry.privacyDescriptors.map(\.key)) == expectedPrivacyKeys)
        let networkDescriptors = SettingsRegistry.all.filter { $0.flags.contains(.usesNetwork) }
        #expect(!networkDescriptors.isEmpty)
        for descriptor in networkDescriptors {
            switch descriptor.defaultValue {
            case .bool(let flag):
                #expect(flag == false, "Network descriptor \(descriptor.key) must default to false")
            case .string(let raw):
                #expect(raw == "disconnected" || raw == "off",
                        "Network descriptor \(descriptor.key) must default to disconnected/off")
            default:
                Issue.record("Unexpected default for network descriptor \(descriptor.key)")
            }
        }
    }
}
