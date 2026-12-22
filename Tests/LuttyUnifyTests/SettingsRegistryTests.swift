import CoreGraphics
import CoreImage
import Darwin
import Foundation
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

    // MARK: - 1. Schema & Completeness Guard (Plan 96 closing pass)

    @Test func schemaAndLegacyCompletenessGuard() throws {
        let all = SettingsRegistry.all
        #expect(all.count >= 60)

        var seenKeys: Set<String> = []
        for descriptor in all {
            #expect(seenKeys.insert(descriptor.key).inserted, "Duplicate key: \(descriptor.key)")
            let parts = descriptor.key.split(separator: ".")
            #expect(parts.count >= 2, "Key must be dot-namespaced: \(descriptor.key)")
            #expect(parts.allSatisfy { !$0.isEmpty }, "Key has empty segment: \(descriptor.key)")
            #expect(!descriptor.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    "Empty title for \(descriptor.key)")
            let summary = descriptor.summary.trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(!summary.isEmpty, "Empty summary for \(descriptor.key)")
            #expect(!summary.contains("\n"), "Summary must be a single sentence for \(descriptor.key)")
            #expect(!descriptor.searchTerms.isEmpty, "Empty searchTerms for \(descriptor.key)")
            #expect(!descriptor.affectsRendering, "All current settings must have affectsRendering == false: \(descriptor.key)")

            // Default value must satisfy its own schema validator identically.
            let validatedDefault = try descriptor.validate(descriptor.defaultValue)
            #expect(validatedDefault == descriptor.defaultValue,
                    "Default value for \(descriptor.key) must be in canonical form")

            // Type-specific schema invariants.
            switch descriptor.kind {
            case .bool:
                break
            case .int(let minVal, let maxVal, let allowed, _):
                #expect(minVal <= maxVal, "Invalid int range for \(descriptor.key)")
                if let allowed {
                    #expect(!allowed.isEmpty, "Empty allowed ints for \(descriptor.key)")
                    #expect(allowed.allSatisfy { (minVal...maxVal).contains($0) },
                            "Allowed ints out of range for \(descriptor.key)")
                }
            case .double(let minVal, let maxVal, let step, _):
                #expect(minVal.isFinite && maxVal.isFinite && minVal <= maxVal,
                        "Invalid double range for \(descriptor.key)")
                if let step {
                    #expect(step.isFinite && step > 0, "Invalid step for \(descriptor.key)")
                }
            case .choice(let choices):
                #expect(!choices.isEmpty, "Empty choices for \(descriptor.key)")
                let values = choices.map(\.value)
                #expect(Set(values).count == values.count, "Duplicate choices for \(descriptor.key)")
            case .string(let maxBytes, _), .optionalString(let maxBytes):
                #expect(maxBytes > 0, "Invalid maxBytes for \(descriptor.key)")
            case .stringList(let allowedValues, let maxItems):
                #expect(maxItems > 0, "Invalid maxItems for \(descriptor.key)")
                if let allowedValues {
                    #expect(!allowedValues.isEmpty, "Empty allowedValues for \(descriptor.key)")
                }
            }
        }

        // Partition check: every descriptor appears once in `entries(in:)`.
        let partitioned = SettingSection.allCases.flatMap { SettingsRegistry.entries(in: $0) }
        #expect(partitioned.count == all.count)
        #expect(Set(partitioned.map(\.key)) == seenKeys)

        // Every standalone & legacy UserDefaults key from Plan 96 lines 143-160 must be accounted for.
        let plan96StandaloneAndLegacyKeys: Set<String> = [
            "LuttyEnhanceStepsStill",
            "LuttyEnhanceStepsVideo",
            "LuttyEnhanceFramingOptIn",
            "LuttyGenerationModelShelves.v1",
            "LuttyOpenRouterCredentialSource",
            "LuttyGenerationMode",
            "LuttyStyleAutoMethod",
            "LuttyCropGuide",
            "rippleDelete",
            "LuttyViewerSurface",
            "LuttyViewingTransform",
            "LuttyStyleLayerSettingsExpanded",
            "LuttyCommandPaletteUsage",
            "lutty.workflow.v1",
            "LuttyPreviewGallery",
            "LuttyStylesShowLayers", "LuttyStylesShowPresets", "LuttyStylesShowControls", "LuttyStylesShowAdjustments",
            "LuttyPictureShowPresets", "LuttyPictureShowGeometry", "LuttyPictureShowPerspective", "LuttyPictureShowAdjustments",
            "LuttyTextShowPresets", "LuttyTextShowAdjustments",
            "LuttyExportShowPresets", "LuttyExportShowSettings",
        ]
        let registeredDefaultsKeys = Set(all.compactMap { descriptor -> String? in
            guard case .userDefaults(let key)? = descriptor.legacyStorage?.origin else { return nil }
            return key
        })
        let accounted = registeredDefaultsKeys.union(SettingsMigration.nonSettingLegacyKeys)
        #expect(plan96StandaloneAndLegacyKeys.isSubset(of: accounted),
                "Unaccounted Plan 96 legacy keys: \(plan96StandaloneAndLegacyKeys.subtracting(accounted).sorted())")
        #expect(registeredDefaultsKeys.isDisjoint(with: SettingsMigration.nonSettingLegacyKeys),
                "Key appears in both SettingsRegistry and nonSettingLegacyKeys")

        // Restart-scoped settings must advertise `.needsRestart`.
        for restartKey in ["cache.analysis.maxMB", "editing.history.maxEntries", "editing.history.coalesceMs"] {
            let descriptor = try #require(SettingsRegistry.descriptor(for: restartKey))
            #expect(descriptor.flags.contains(.needsRestart), "\(restartKey) should carry .needsRestart")
        }
    }

    // MARK: - 2. Search & Section Indexing

    @Test func searchAndSectionIndexing() {
        let appearanceEntries = SettingsRegistry.entries(in: .appearance)
        #expect(!appearanceEntries.isEmpty)
        let orders = appearanceEntries.map(\.order)
        #expect(orders == orders.sorted())

        // Exact/prefix key match ranks first.
        let themeMatches = SettingsRegistry.search("appearance.theme")
        #expect(themeMatches.first?.key == "appearance.theme")

        // Title and term matching.
        let tooltipMatches = SettingsRegistry.search("tooltip")
        #expect(tooltipMatches.count >= 3)
        #expect(tooltipMatches.allSatisfy { $0.key.contains("tooltips") })

        // Summary/choice matching.
        let bt1886Matches = SettingsRegistry.search("bt1886")
        #expect(bt1886Matches.contains { $0.key == "appearance.viewer.sdrViewingTransform" })

        // Section filtering & includeAdvanced toggle.
        let withoutAdvanced = SettingsRegistry.search("", includeAdvanced: false)
        #expect(!withoutAdvanced.contains { $0.flags.contains(.advanced) })
        let advancedOnly = SettingsRegistry.entries(in: .advanced)
        #expect(advancedOnly.contains { $0.key == "appearance.viewer.surface" })
        #expect(advancedOnly.contains { $0.key == "editing.history.coalesceMs" })

        // Privacy descriptors list all network/permission settings.
        let privacy = SettingsRegistry.privacyDescriptors
        let privacyKeys = Set(privacy.map(\.key))
        #expect(privacyKeys == ["media.placeNames.enabled", "ai.cloud.enabled", "ai.openRouter.credentialSource", "export.photosAlbum"])
        let privacySearch = SettingsRegistry.search("", section: .privacy)
        #expect(Set(privacySearch.map(\.key)) == privacyKeys)
    }

    @Test func brushDefaultsSearchOrderingAndPaletteDestinations() throws {
        let brushMatches = SettingsRegistry.search("brush")
        let brushKeys = Set(brushMatches.map(\.key))
        #expect(Set(StyleBrushDefaults.allKeys).isSubset(of: brushKeys))

        let editingEntries = SettingsRegistry.entries(in: .editing)
        let previewDelayOrder = try #require(editingEntries.first { $0.key == "editing.stylePreviewDelay" }?.order)
        let styleAutoOrder = try #require(editingEntries.first { $0.key == "editing.styleAuto.method" }?.order)
        #expect(previewDelayOrder < styleAutoOrder)
        for key in StyleBrushDefaults.allKeys {
            let order = try #require(editingEntries.first { $0.key == key }?.order)
            #expect(order > previewDelayOrder && order < styleAutoOrder,
                    "Expected \(key) order \(order) to sit strictly between \(previewDelayOrder) and \(styleAutoOrder)")
        }

        let paletteIndex = PaletteIndex(
            entries: PaletteDestination.allCases.map { $0.entry(hasSelection: true, isVideo: true) }
        )
        #expect(paletteIndex.search("brush").contains { $0.id == PaletteDestination.toolSettings.entryID })
        #expect(paletteIndex.search("brush defaults").contains { $0.id == PaletteDestination.toolSettings.entryID })
        let adjustmentsMatches = Set(paletteIndex.search("adjustments").map(\.id))
        #expect(adjustmentsMatches.contains(PaletteDestination.exposure.entryID))
        #expect(adjustmentsMatches.contains(PaletteDestination.tonalRGB.entryID))
    }

    // MARK: - 3. Validation & CLI Parsing

    @Test func validationAndCLIParsing() throws {
        // Bool
        #expect(try SettingsRegistry.parseCLIValue("true", for: "tools.developerMode") == .bool(true))
        #expect(try SettingsRegistry.parseCLIValue("off", for: "tools.developerMode") == .bool(false))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("maybe", for: "tools.developerMode")
        }
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.int(1), for: "tools.developerMode")
        }

        // Int with allowed set {2, 4, 6, 9}
        #expect(try SettingsRegistry.parseCLIValue("6", for: "appearance.layout.multiPerPage") == .int(6))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("5", for: "appearance.layout.multiPerPage")
        }
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.int(12), for: "appearance.layout.multiPerPage")
        }

        // Int range
        #expect(try SettingsRegistry.parseCLIValue("512", for: "cache.preview.maxMB") == .int(512))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("128", for: "cache.preview.maxMB")
        }

        // Double bounds, int coercion, and NaN/Inf rejection
        #expect(try SettingsRegistry.validate(.int(1), for: "editing.stylePreviewDelay") == .double(1.0))
        #expect(try SettingsRegistry.parseCLIValue("0.75", for: "editing.stylePreviewDelay") == .double(0.75))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.double(.nan), for: "editing.stylePreviewDelay")
        }
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.double(.infinity), for: "editing.stylePreviewDelay")
        }
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.double(2.5), for: "editing.stylePreviewDelay")
        }

        // Choice
        #expect(try SettingsRegistry.parseCLIValue("NEON", for: "appearance.theme") == .string("neon"))
        #expect(try SettingsRegistry.parseCLIValue("GRAPHITE", for: "appearance.theme") == .string("graphite"))
        #expect(try SettingsRegistry.parseCLIValue("NEARBLACK", for: "appearance.theme") == .string("nearBlack"))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("magenta", for: "appearance.theme")
        }

        // Optional string normalization: validate clears ""/whitespace; CLI parse also coerces "auto"/"null" -> .null
        #expect(try SettingsRegistry.validate(.string(""), for: "tools.ffmpegPath") == .null)
        #expect(try SettingsRegistry.validate(.string("   "), for: "tools.ffmpegPath") == .null)
        #expect(try SettingsRegistry.validate(.string("auto"), for: "tools.ffmpegPath") == .string("auto"))
        #expect(try SettingsRegistry.parseCLIValue("auto", for: "tools.ffmpegPath") == .null)
        #expect(try SettingsRegistry.parseCLIValue("NULL", for: "tools.ffmpegPath") == .null)
        #expect(try SettingsRegistry.parseCLIValue("", for: "tools.ffmpegPath") == .null)
        #expect(try SettingsRegistry.parseCLIValue("/usr/local/bin/ffmpeg", for: "tools.ffmpegPath") == .string("/usr/local/bin/ffmpeg"))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.validate(.string(String(repeating: "a", count: 5000)), for: "tools.ffmpegPath")
        }

        // StringList normalization & validation (CSV and JSON array share case-insensitive normalization & errors)
        #expect(try SettingsRegistry.parseCLIValue("level,tone,level", for: "editing.enhance.stillSteps") == .stringList(["tone", "level"]))
        #expect(try SettingsRegistry.parseCLIValue(#"["TONE","Level"]"#, for: "editing.enhance.stillSteps") == .stringList(["tone", "level"]))
        #expect(try SettingsRegistry.parseCLIValue("none", for: "editing.enhance.stillSteps") == .stringList([]))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("tone,audio", for: "editing.enhance.stillSteps")
        }
        do {
            _ = try SettingsRegistry.parseCLIValue(#"["tone","audio"]"#, for: "editing.enhance.stillSteps")
            Issue.record("Expected invalid JSON array item to throw")
        } catch {
            #expect(error.localizedDescription.contains("item 'audio' is not allowed; valid items:"),
                    "Unexpected error: \(error.localizedDescription)")
        }

        // JSON primitive round-trip for SettingValue (ensuring bool != int)
        let values: [SettingValue] = [.bool(true), .bool(false), .int(0), .int(1), .double(0.5), .string("graphite"), .stringList(["tone"]), .null]
        let encoded = try JSONEncoder().encode(values)
        let decoded = try JSONDecoder().decode([SettingValue].self, from: encoded)
        #expect(decoded == values)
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

    @Test func overridesPersistenceResetAndExportImport() throws {
        let dir = try makeTempDirectory("roundtrip")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(directory: dir)
        #expect(store.allOverrides().isEmpty)

        // Setting a non-default records override; setting back to default removes override.
        let r1 = try store.set(.string("graphite"), for: "appearance.theme")
        #expect(r1.old == .string("neon") && r1.new == .string("graphite") && r1.changed)
        #expect(store.isOverridden("appearance.theme"))

        let r2 = try store.set(.string("neon"), for: "appearance.theme")
        #expect(r2.changed && !store.isOverridden("appearance.theme"))
        #expect(store.allOverrides().isEmpty)

        // Populate multiple overrides across sections.
        try store.set(.string("graphite"), for: "appearance.theme")
        try store.set(.int(6), for: "appearance.layout.multiPerPage")
        try store.set(.double(1.25), for: "editing.stylePreviewDelay")
        try store.set(.stringList(["tone", "level"]), for: "editing.enhance.stillSteps")
        try store.set(.string("/opt/bin/ffmpeg"), for: "tools.ffmpegPath")

        // Reload in a fresh SettingsStore instance from the same directory.
        let reopened = SettingsStore(directory: dir)
        #expect(reopened.string(for: "appearance.theme") == "graphite")
        #expect(reopened.int(for: "appearance.layout.multiPerPage") == 6)
        #expect(reopened.double(for: "editing.stylePreviewDelay") == 1.25)
        #expect(reopened.stringList(for: "editing.enhance.stillSteps") == ["tone", "level"])
        #expect(reopened.optionalString(for: "tools.ffmpegPath") == "/opt/bin/ffmpeg")

        // Export overrides-only JSON, reset everything, then dry-run & import back.
        let exported = try reopened.exportData()
        let resetKey = try reopened.reset(key: "tools.ffmpegPath")
        #expect(resetKey && !reopened.isOverridden("tools.ffmpegPath"))

        let resetEditing = try reopened.resetSection(.editing)
        #expect(Set(resetEditing) == ["editing.enhance.stillSteps", "editing.stylePreviewDelay"])

        let resetRest = try reopened.resetAll()
        #expect(Set(resetRest) == ["appearance.layout.multiPerPage", "appearance.theme"])
        #expect(reopened.allOverrides().isEmpty)

        // Dry-run import with an extra unknown key must not mutate the store.
        var jsonObj = try #require(JSONSerialization.jsonObject(with: exported) as? [String: Any])
        var overridesObj = try #require(jsonObj["overrides"] as? [String: Any])
        overridesObj["future.newToggle"] = true
        jsonObj["overrides"] = overridesObj
        let dataWithUnknown = try JSONSerialization.data(withJSONObject: jsonObj)

        let plan = try reopened.importPlan(from: dataWithUnknown)
        #expect(plan.changes.count == 5)
        #expect(plan.unknownKeys == ["future.newToggle"])
        #expect(reopened.allOverrides().isEmpty)

        // Apply import restores exact values and ignores unknown key.
        try reopened.applyImport(plan)
        #expect(reopened.string(for: "appearance.theme") == "graphite")
        #expect(reopened.int(for: "appearance.layout.multiPerPage") == 6)
        #expect(reopened.double(for: "editing.stylePreviewDelay") == 1.25)
        #expect(reopened.stringList(for: "editing.enhance.stillSteps") == ["tone", "level"])
        #expect(reopened.optionalString(for: "tools.ffmpegPath") == "/opt/bin/ffmpeg")
        #expect(reopened.allOverrides().count == 5)

        // Invalid known key in import fails without mutating anything.
        let badImport = Data("""
        {"version":2,"overrides":{"appearance.theme":"nearBlack","appearance.layout.multiPerPage":7}}
        """.utf8)
        #expect(throws: Error.self) {
            _ = try reopened.importPlan(from: badImport)
        }
        #expect(reopened.string(for: "appearance.theme") == "graphite")

        // Future version on import is refused.
        let futureImport = Data(#"{"version":99,"overrides":{"appearance.theme":"nearBlack"}}"#.utf8)
        #expect(throws: Error.self) {
            _ = try reopened.importPlan(from: futureImport)
        }

        // Future version on disk refuses writes without overwriting.
        let futureDir = try makeTempDirectory("future-disk")
        defer { try? FileManager.default.removeItem(at: futureDir) }
        let futureFile = futureDir.appending(path: "overrides.json")
        let futureContents = Data(#"{"version":99,"overrides":{"appearance.theme":"graphite"}}"#.utf8)
        try futureContents.write(to: futureFile)
        let futureStore = SettingsStore(directory: futureDir)
        #expect(throws: Error.self) {
            _ = try futureStore.set(.string("graphite"), for: "appearance.theme")
        }
        #expect(try Data(contentsOf: futureFile) == futureContents)
    }

    // MARK: - 5. Legacy Migration (Non-Destructive & One-Time)

    @Test func legacyMigrationAllFieldsAndEdgeCases() throws {
        let dir = try makeTempDirectory("migration")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suiteName) = makeSuiteDefaults("migration")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Populate legacy LuttyPreferences.v1 WITHOUT tooltipTimingVersion and WITHOUT layout
        // (so duration 0.5 normalizes to 1.0 default, and LuttyPreviewGallery = "grid" becomes selector = "rows").
        let v1JSON: [String: Any] = [
            "tooltips": ["visibility": "whileHovered", "delay": 0.8, "duration": 0.5],
            "appearance": "graphite",
            "showArt": false,
            "stylePreviewDelay": 1.4,
            "ffmpegPath": "  /opt/homebrew/bin/ffmpeg  ",
            "ffprobePath": "/opt/homebrew/bin/ffprobe",
            "developerMode": true,
            "lookUpPlaceNames": true,
        ]
        let v1Data = try JSONSerialization.data(withJSONObject: v1JSON)
        defaults.set(v1Data, forKey: SettingsMigration.preferencesV1Key)
        defaults.set("grid", forKey: "LuttyPreviewGallery")

        // Populate all bridged standalone keys, including edge cases:
        // - LuttyEnhanceFramingOptIn missing/false strips "frame" once
        // - LuttyGenerationMode == "svg" normalizes to "image" (default -> not overridden)
        // - LuttyCropGuide uses legacy display string "Rule of Thirds" / "Grid (4×4)"
        defaults.set("colour,frame", forKey: "LuttyEnhanceStepsStill")
        defaults.set("colour,frame,audio", forKey: "LuttyEnhanceStepsVideo")
        defaults.set(false, forKey: "LuttyEnhanceFramingOptIn")
        defaults.set("keychain", forKey: "LuttyOpenRouterCredentialSource")
        defaults.set("svg", forKey: "LuttyGenerationMode")
        defaults.set("levels", forKey: "LuttyStyleAutoMethod")
        defaults.set("Grid (4×4)", forKey: "LuttyCropGuide")
        defaults.set(false, forKey: "rippleDelete")
        defaults.set("10BIT", forKey: "LuttyViewerSurface")
        defaults.set("BT1886", forKey: "LuttyViewingTransform")

        let store = SettingsStore(directory: dir)
        let report = try SettingsMigration.migrateIfNeeded(from: defaults, into: store)
        #expect(report.didMigrate)
        #expect(store.hasMigratedLegacyDefaults)

        // Verify migrated values
        #expect(store.string(for: "appearance.theme") == "graphite")
        #expect(store.bool(for: "appearance.showArt") == false)
        #expect(store.string(for: "appearance.tooltips.visibility") == "whileHovered")
        #expect(store.double(for: "appearance.tooltips.delay") == 0.8)
        // Legacy tooltipTimingVersion == nil && duration == 0.5 normalized to default 3.0 (not overridden!)
        #expect(store.double(for: "appearance.tooltips.duration") == 3.0)
        #expect(!store.isOverridden("appearance.tooltips.duration"))
        // Legacy LuttyPreviewGallery == "grid" migrated to selector == "rows"
        #expect(store.string(for: "appearance.layout.selector") == "rows")
        #expect(store.double(for: "editing.stylePreviewDelay") == 1.4)
        #expect(store.optionalString(for: "tools.ffmpegPath") == "/opt/homebrew/bin/ffmpeg")
        #expect(store.optionalString(for: "tools.ffprobePath") == "/opt/homebrew/bin/ffprobe")
        #expect(store.bool(for: "tools.developerMode") == true)
        #expect(store.bool(for: "media.placeNames.enabled") == true)

        // Enhance framing opt-in false stripped "frame", expanding legacy "colour" to disjoint defaults
        #expect(store.stringList(for: "editing.enhance.stillSteps") == ["tone", "whiteBalance", "vibrance"])
        #expect(!store.isOverridden("editing.enhance.stillSteps"))
        #expect(store.stringList(for: "editing.enhance.videoSteps") == ["tone", "whiteBalance", "vibrance", "audio"])
        #expect(!store.isOverridden("editing.enhance.videoSteps"))

        // Standalone keys
        #expect(store.string(for: "ai.openRouter.credentialSource") == "keychain")
        #expect(store.string(for: "ai.generation.defaultMode") == "image")
        #expect(!store.isOverridden("ai.generation.defaultMode"))
        #expect(store.string(for: "editing.styleAuto.method") == "levels")
        #expect(store.string(for: "editing.crop.guide") == "grid")
        #expect(store.bool(for: "editing.timeline.rippleDelete") == false)
        #expect(store.string(for: "appearance.viewer.surface") == "10bit")
        #expect(store.string(for: "appearance.viewer.sdrViewingTransform") == "bt1886")

        // Non-destructive: legacy UserDefaults keys are STILL intact!
        #expect(defaults.data(forKey: SettingsMigration.preferencesV1Key) != nil)
        #expect(defaults.string(forKey: "LuttyCropGuide") == "Grid (4×4)")
        #expect(defaults.string(forKey: "LuttyViewerSurface") == "10BIT")

        // One-time: after resetAll(), re-running migration MUST NOT re-import legacy keys!
        try store.resetAll()
        #expect(store.allOverrides().isEmpty)
        let reopened = SettingsStore(directory: dir)
        let second = try SettingsMigration.migrateIfNeeded(from: defaults, into: reopened)
        #expect(!second.didMigrate && second.migratedKeys.isEmpty)
        #expect(reopened.allOverrides().isEmpty)
        #expect(reopened.string(for: "appearance.theme") == "neon")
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

    // MARK: - 7. No Effect on Saved Edits (Plan 96 render-parity guarantee)

    @Test func changingEverySettingHasNoEffectOnSavedEditRender() throws {
        let dir = try makeTempDirectory("render-parity")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(directory: dir)
        let engine = GradeEngine()

        // Synthesize a tiny 64x36 colour gradient image so the test runs in milliseconds.
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 36)
        let source = try makeSyntheticImage(width: 64, height: 36)

        var grade = Grade()
        grade.picture.exposure = 0.35
        grade.picture.warmth = 0.22
        grade.picture.saturation = 0.18
        grade.picture.contrast = 0.12
        var brushedAdjustments = PictureAdjustments()
        brushedAdjustments.exposure = 0.45
        brushedAdjustments.saturation = 0.25
        grade.styleLayers = [
            StyleLayerDecision(
                name: "Brushed Lift",
                mask: .brush,
                strokes: [
                    StyleBrushStroke(
                        points: [StyleMaskPoint(x: 0.5, y: 0.5)],
                        radius: 0.25,
                        hardness: 0.75,
                        feather: 0.20
                    )
                ],
                adjustments: brushedAdjustments
            )
        ]

        let baseline = renderBitmap(engine.render(source, with: grade, at: nil), bounds: bounds, engine: engine)

        // Mutate every single setting in the registry to a valid non-default override.
        for descriptor in SettingsRegistry.all {
            let alternate = nonDefaultValue(for: descriptor)
            try store.set(alternate, for: descriptor.key)
            #expect(store.isOverridden(descriptor.key), "Expected override for \(descriptor.key)")
        }
        #expect(store.allOverrides().count == SettingsRegistry.all.count)

        let afterMutations = renderBitmap(engine.render(source, with: grade, at: nil), bounds: bounds, engine: engine)
        #expect(baseline == afterMutations, "Mutating user settings must never alter how a saved Grade renders")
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

    @Test func unknownV2KeysWithStructuredValuesSurviveWritesAndImports() throws {
        let dir = try makeTempDirectory("unknown-keys")
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "overrides.json")
        let initialJSON = Data("""
        {
          "migratedLegacyDefaults": true,
          "overrides": {
            "appearance.theme": "graphite",
            "future.feature": {
              "enabled": true,
              "nested": [1, 2, "three"]
            }
          },
          "version": 2
        }
        """.utf8)
        try initialJSON.write(to: file)

        let store = SettingsStore(directory: dir)
        #expect(store.loadError == nil)
        #expect(store.string(for: "appearance.theme") == "graphite")
        #expect(store.hasMigratedLegacyDefaults)

        // Mutating and resetting known keys must keep unknown structured keys intact on disk.
        try store.set(.double(1.25), for: "editing.stylePreviewDelay")
        try store.reset(key: "appearance.theme")

        let persisted = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let overrides = try #require(persisted["overrides"] as? [String: Any])
        let futureObj = try #require(overrides["future.feature"] as? [String: Any])
        #expect(futureObj["enabled"] as? Bool == true)
        #expect(overrides["appearance.theme"] == nil)
        #expect(overrides["editing.stylePreviewDelay"] as? Double == 1.25)

        // Import plan tolerates unknown keys with structured values, but rejects known keys with wrong JSON type.
        let importWithStructuredUnknown = Data("""
        {"version":2,"overrides":{"appearance.theme":"graphite","future.feature":{"nested":[1,2]}}}
        """.utf8)
        let plan = try store.importPlan(from: importWithStructuredUnknown)
        #expect(plan.unknownKeys == ["future.feature"])
        #expect(plan.changes.count == 1 && plan.changes[0].key == "appearance.theme")

        let importBadKnownType = Data("""
        {"version":2,"overrides":{"appearance.theme":{"nested":true}}}
        """.utf8)
        #expect(throws: Error.self) {
            _ = try store.importPlan(from: importBadKnownType)
        }
    }

    @Test func viewerPreferencesDoNotFallBackToStaleUserDefaultsAfterMigrationAndReset() throws {
        let dir = try makeTempDirectory("viewer-reset-fallback")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suiteName) = makeSuiteDefaults("viewer-reset-fallback")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("8bit", forKey: ViewerSurface.preferenceKey)
        defaults.set("bt1886", forKey: ViewerSurface.viewingTransformKey)

        let store = SettingsStore(directory: dir)
        // Before migration, legacy defaults are still honored.
        #expect(ViewerSurface.preference(defaults: defaults, store: store) == "8bit")
        #expect(ViewingTransform.viewerSetting(defaults, store: store) == .bt1886)

        // Migrate and then reset both keys in store while leaving stale UserDefaults behind.
        _ = try SettingsMigration.migrateIfNeeded(from: defaults, into: store)
        #expect(ViewerSurface.preference(defaults: defaults, store: store) == "8bit")
        #expect(ViewingTransform.viewerSetting(defaults, store: store) == .bt1886)

        _ = try store.reset(keys: ["appearance.viewer.surface", "appearance.viewer.sdrViewingTransform"])
        #expect(defaults.string(forKey: ViewerSurface.preferenceKey) == "8bit")
        #expect(defaults.string(forKey: ViewerSurface.viewingTransformKey) == "bt1886")

        // Store is authoritative once migrated: defaults win instead of stale legacy UserDefaults.
        #expect(ViewerSurface.preference(defaults: defaults, store: store) == "auto")
        #expect(ViewingTransform.viewerSetting(defaults, store: store) == .standard)
    }

    @Test func migrationPreservesFramingOptInFullLayoutTooltipVersionAndExistingOverrides() throws {
        let dir = try makeTempDirectory("migration-edge-cases")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suiteName) = makeSuiteDefaults("migration-edge-cases")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        // Pre-populate store with an explicit override BEFORE migration (must not be clobbered).
        let store = SettingsStore(directory: dir)
        try store.set(.double(0.2), for: "editing.stylePreviewDelay")

        var customLayout = LayoutPreferences()
        customLayout.selector = .grid
        customLayout.gridFraction = 0.65
        customLayout.lanes = false
        customLayout.inspector = false
        customLayout.arrangement = .multi
        customLayout.multiPerPage = 9
        customLayout.setPlacement(PreviewOverlayPlacement(anchor: .topTrailing, hidden: false), for: .info)
        let layoutJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(customLayout))

        let v1JSON: [String: Any] = [
            "tooltips": ["visibility": "off", "delay": 0.6, "duration": 0.5],
            "tooltipTimingVersion": 1,
            "stylePreviewDelay": 1.8,
            "layout": layoutJSON,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: v1JSON), forKey: SettingsMigration.preferencesV1Key)
        defaults.set(true, forKey: "LuttyEnhanceFramingOptIn")
        defaults.set("colour,frame", forKey: "LuttyEnhanceStepsStill")
        defaults.set("colour,frame,audio", forKey: "LuttyEnhanceStepsVideo")

        let report = try SettingsMigration.migrateIfNeeded(from: defaults, into: store)
        #expect(report.didMigrate)

        // Pre-existing override kept untouched.
        #expect(store.double(for: "editing.stylePreviewDelay") == 0.2)
        // tooltipTimingVersion == 1 preserves duration == 0.5.
        #expect(store.double(for: "appearance.tooltips.duration") == 0.5)
        // LuttyEnhanceFramingOptIn == true migrates legacy "colour,frame" -> ["tone", "whiteBalance", "vibrance", "level"].
        #expect(store.stringList(for: "editing.enhance.stillSteps") == ["tone", "whiteBalance", "vibrance", "level"])
        #expect(store.stringList(for: "editing.enhance.videoSteps") == ["tone", "whiteBalance", "vibrance", "level", "audio"])
        // All 8 layout keys migrated.
        #expect(store.string(for: "appearance.layout.selector") == "grid")
        #expect(store.double(for: "appearance.layout.gridFraction") == 0.65)
        #expect(store.bool(for: "appearance.layout.showLanes") == false)
        #expect(store.bool(for: "appearance.layout.showInspector") == false)
        #expect(store.string(for: "appearance.layout.previewArrangement") == "multi")
        #expect(store.int(for: "appearance.layout.multiPerPage") == 9)
        #expect(store.string(for: "appearance.layout.infoOverlayAnchor") == OverlayAnchor.topTrailing.rawValue)
        #expect(store.bool(for: "appearance.layout.infoOverlayHidden") == false)

        // Mirroring enhance steps with "level" sets LuttyEnhanceFramingOptIn = true for older builds.
        let (mirrorDefaults, mirrorSuite) = makeSuiteDefaults("mirror-framing-optin")
        defer { mirrorDefaults.removePersistentDomain(forName: mirrorSuite) }
        #expect(!mirrorDefaults.bool(forKey: "LuttyEnhanceFramingOptIn"))
        SettingsMigration.mirrorToLegacyDefaults(
            .stringList(["tone", "level"]),
            for: "editing.enhance.stillSteps",
            defaults: mirrorDefaults
        )
        #expect(mirrorDefaults.bool(forKey: "LuttyEnhanceFramingOptIn"))
        #expect(mirrorDefaults.string(forKey: "LuttyEnhanceStepsStill") == "tone,level")
    }

    @Test func migrationPreservesInstagramExportAndProfileGridPreferences() throws {
        let dir = try makeTempDirectory("migration-instagram-prefs")
        defer { try? FileManager.default.removeItem(at: dir) }
        let (defaults, suiteName) = makeSuiteDefaults("migration-instagram-prefs")
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var customLayout = LayoutPreferences()
        customLayout.setArrangement(.multi)
        customLayout.setMultiStyle(.profileGrid)
        customLayout.setProfileGridAspect(.fourByFive)
        let layoutJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(customLayout))

        let v1JSON: [String: Any] = [
            "photosDestinationAlbum": "  Lutty Exports  ",
            "copyCaptionAfterExport": true,
            "layout": layoutJSON,
        ]
        defaults.set(try JSONSerialization.data(withJSONObject: v1JSON), forKey: SettingsMigration.preferencesV1Key)

        let store = SettingsStore(directory: dir)
        let report = try SettingsMigration.migrateIfNeeded(from: defaults, into: store)
        #expect(report.didMigrate)
        #expect(store.optionalString(for: "export.photosAlbum") == "Lutty Exports")
        #expect(store.bool(for: "export.copyCaptionAfterExport") == true)
        #expect(store.string(for: "appearance.layout.multiStyle") == MultiPreviewStyle.profileGrid.rawValue)
        #expect(store.string(for: "appearance.layout.profileGridAspect") == ProfileGridAspect.fourByFive.rawValue)
    }

    @Test func reloadPrivacySectionResetImportResetToDefaultAndBatchAtomicity() throws {
        let dir = try makeTempDirectory("batch-and-reload")
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SettingsStore(directory: dir)
        // Atomic batch setValues: invalid entry aborts entire batch without partial writes.
        #expect(throws: Error.self) {
            _ = try store.setValues([
                "appearance.theme": .string("graphite"),
                "appearance.layout.multiPerPage": .int(5),
            ])
        }
        #expect(store.allOverrides().isEmpty)

        // Valid batch setValues writes once.
        let batch = try store.setValues([
            "appearance.theme": .string("graphite"),
            "media.placeNames.enabled": .bool(true),
            "ai.openRouter.credentialSource": .string("keychain"),
            "editing.stylePreviewDelay": .double(1.5),
        ])
        #expect(batch.count == 4 && store.allOverrides().count == 4)

        // resetSection(.privacy) resets network/permission keys across sections only.
        let privacyReset = try store.resetSection(.privacy)
        #expect(Set(privacyReset) == ["ai.openRouter.credentialSource", "media.placeNames.enabled"])
        #expect(store.isOverridden("appearance.theme"))
        #expect(store.isOverridden("editing.stylePreviewDelay"))

        // applyImport setting an overridden key back to its default clears the override.
        let resetImportData = Data(#"{"version":2,"overrides":{"appearance.theme":"neon"}}"#.utf8)
        let resetPlan = try store.importPlan(from: resetImportData)
        #expect(resetPlan.changes.count == 1 && resetPlan.changes[0].newValue == .string("neon"))
        try store.applyImport(resetPlan)
        #expect(!store.isOverridden("appearance.theme"))
        #expect(store.string(for: "appearance.theme") == "neon")

        // Batch reset(keys:) atomicity: unknown key aborts without resetting valid keys.
        #expect(throws: Error.self) {
            _ = try store.reset(keys: ["editing.stylePreviewDelay", "unknown.key"])
        }
        #expect(store.isOverridden("editing.stylePreviewDelay"))

        // reload() picks up external file updates and surfaces corrupt file errors.
        let externalStore = SettingsStore(directory: dir)
        try externalStore.set(.string("graphite"), for: "appearance.theme")
        #expect(store.string(for: "appearance.theme") == "neon")
        try store.reload()
        #expect(store.string(for: "appearance.theme") == "graphite")

        try Data("{corrupt".utf8).write(to: store.fileURL)
        #expect(throws: Error.self) { try store.reload() }
        #expect(store.loadError != nil)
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

    private func renderBitmap(_ image: CIImage, bounds: CGRect, engine: GradeEngine) -> [UInt8] {
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            engine.context.render(
                image,
                toBitmap: buffer.baseAddress!,
                rowBytes: width * 4,
                bounds: bounds,
                format: .RGBA8,
                colorSpace: GradeEngine.sRGB
            )
        }
        return bytes
    }

    // MARK: - 9. UI Pilot Metadata Helpers (Plan UI Foundation Slice F)

    @Test func uiPilotMetadataHelpersMatchRegistryKeys() throws {
        let pilotKeys = [
            "appearance.theme",
            "appearance.showArt",
            "appearance.tooltips.visibility",
            "appearance.tooltips.delay",
            "appearance.tooltips.duration",
            "appearance.layout.selector",
            "appearance.layout.fullStripForVideo",
            "appearance.layout.gridFraction",
            "appearance.layout.showLanes",
            "appearance.layout.showInspector",
            "appearance.layout.side",
            "appearance.layout.previewArrangement",
            "appearance.layout.multiPerPage",
            "appearance.layout.infoOverlayAnchor",
            "appearance.layout.infoOverlayHidden",
            "editing.stylePreviewDelay",
            "editing.brush.defaultSize",
            "editing.brush.defaultHardness",
            "editing.brush.defaultFeather",
            "media.placeNames.enabled",
            "tools.developerMode",
        ]

        for key in pilotKeys {
            let descriptor = try #require(SettingsRegistry.descriptor(for: key), "Missing pilot key \(key)")
            #expect(!descriptor.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!descriptor.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            switch descriptor.kind {
            case .double:
                #expect(descriptor.doubleSliderSpec != nil, "Expected doubleSliderSpec for \(key)")
                #expect(descriptor.allowedIntChoices == nil)
                #expect(descriptor.choices == nil)
            case .int(_, _, let allowed, _):
                #expect(descriptor.allowedIntChoices == allowed, "Expected allowedIntChoices for \(key)")
                #expect(descriptor.doubleSliderSpec == nil)
                #expect(descriptor.choices == nil)
            case .choice(let expectedChoices):
                #expect(descriptor.choices == expectedChoices, "Expected choices for \(key)")
                #expect(descriptor.doubleSliderSpec == nil)
                #expect(descriptor.allowedIntChoices == nil)
            case .bool, .string, .optionalString, .stringList:
                #expect(descriptor.doubleSliderSpec == nil)
                #expect(descriptor.allowedIntChoices == nil)
                #expect(descriptor.choices == nil)
            }
        }

        let hoverDelay = try #require(SettingsRegistry.descriptor(for: "appearance.tooltips.delay")?.doubleSliderSpec)
        #expect(hoverDelay == SettingDescriptor.DoubleSliderSpec(range: 0...2, step: 0.1, unit: "s", defaultValue: 0.3))

        let duration = try #require(SettingsRegistry.descriptor(for: "appearance.tooltips.duration")?.doubleSliderSpec)
        #expect(duration == SettingDescriptor.DoubleSliderSpec(range: 0.5...5, step: 0.1, unit: "s", defaultValue: 3.0))

        let gridShare = try #require(SettingsRegistry.descriptor(for: "appearance.layout.gridFraction")?.doubleSliderSpec)
        #expect(gridShare == SettingDescriptor.DoubleSliderSpec(
            range: LayoutPreferences.gridFractionRange,
            step: 0.05,
            unit: nil,
            defaultValue: LayoutPreferences.defaultGridFraction
        ))

        let styleDelay = try #require(SettingsRegistry.descriptor(for: "editing.stylePreviewDelay")?.doubleSliderSpec)
        #expect(styleDelay == SettingDescriptor.DoubleSliderSpec(range: 0...2, step: 0.1, unit: "s", defaultValue: 0.5))

        let brushSize = try #require(SettingsRegistry.descriptor(for: StyleBrushDefaults.sizeKey)?.doubleSliderSpec)
        #expect(brushSize == SettingDescriptor.DoubleSliderSpec(
            range: StyleBrushDefaults.sizeRange,
            step: 0.005,
            unit: nil,
            defaultValue: StyleBrushDefaults.factory.size
        ))

        let brushHardness = try #require(SettingsRegistry.descriptor(for: StyleBrushDefaults.hardnessKey)?.doubleSliderSpec)
        #expect(brushHardness == SettingDescriptor.DoubleSliderSpec(
            range: StyleBrushDefaults.hardnessRange,
            step: 0.05,
            unit: nil,
            defaultValue: StyleBrushDefaults.factory.hardness
        ))

        let brushFeather = try #require(SettingsRegistry.descriptor(for: StyleBrushDefaults.featherKey)?.doubleSliderSpec)
        #expect(brushFeather == SettingDescriptor.DoubleSliderSpec(
            range: StyleBrushDefaults.featherRange,
            step: 0.05,
            unit: nil,
            defaultValue: StyleBrushDefaults.factory.feather
        ))

        let multiPerPage = SettingsRegistry.descriptor(for: "appearance.layout.multiPerPage")?.allowedIntChoices
        #expect(multiPerPage == LayoutPreferences.multiPerPageChoices)

        let themeChoices = SettingsRegistry.descriptor(for: "appearance.theme")?.choices?.map(\.value)
        #expect(themeChoices == ["neon", "nearBlack", "graphite"])

        let anchorChoices = SettingsRegistry.descriptor(for: "appearance.layout.infoOverlayAnchor")?.choices?.map(\.value)
        #expect(anchorChoices == OverlayAnchor.allCases.map(\.rawValue))

        let sideDescriptor = try #require(SettingsRegistry.descriptor(for: "appearance.layout.side"))
        #expect(sideDescriptor.defaultValue == .string(LayoutSide.left.rawValue))
        #expect(sideDescriptor.choices?.map(\.value) == LayoutSide.allCases.map(\.rawValue))
        let parsedLeft = try SettingsRegistry.parseCLIValue("LEFT", for: "appearance.layout.side")
        #expect(parsedLeft == .string("left"))
        let parsedRight = try SettingsRegistry.parseCLIValue("right", for: "appearance.layout.side")
        #expect(parsedRight == .string("right"))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("center", for: "appearance.layout.side")
        }
    }

    @Test func allDoubleDescriptorsHaveValidSliderSpecs() throws {
        for descriptor in SettingsRegistry.all {
            guard case .double = descriptor.kind else { continue }
            let spec = try #require(descriptor.doubleSliderSpec, "Invalid doubleSliderSpec on \(descriptor.key)")
            #expect(spec.range.contains(spec.defaultValue), "Default outside range on \(descriptor.key)")
            if let step = spec.step {
                #expect(step.isFinite && step > 0, "Non-positive or non-finite step on \(descriptor.key)")
            }
        }
    }

    @Test func uiMetadataHelperEdgeCases() {
        func makeDescriptor(kind: SettingValueKind, defaultValue: SettingValue) -> SettingDescriptor {
            SettingDescriptor(
                key: "test.synthetic",
                section: .appearance,
                order: 0,
                title: "Synthetic",
                summary: "Synthetic test descriptor.",
                searchTerms: [],
                kind: kind,
                defaultValue: defaultValue
            )
        }

        // Inverted, zero-width, and non-finite bounds or defaults must be rejected.
        #expect(makeDescriptor(kind: .double(min: 2, max: 1, step: 0.1, unit: nil), defaultValue: .double(1)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 1, max: 1, step: 0.1, unit: nil), defaultValue: .double(1)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: .nan, max: 1, step: 0.1, unit: nil), defaultValue: .double(0)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 0, max: .infinity, step: 0.1, unit: nil), defaultValue: .double(0)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 0, max: 1, step: 0.1, unit: nil), defaultValue: .double(.nan)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 0, max: 1, step: 0.1, unit: nil), defaultValue: .double(-.infinity)).doubleSliderSpec == nil)

        // Non-positive or non-finite steps must be rejected (SwiftUI Slider(value:in:step:) traps otherwise).
        #expect(makeDescriptor(kind: .double(min: 0, max: 1, step: 0, unit: nil), defaultValue: .double(0.5)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 0, max: 1, step: -0.1, unit: nil), defaultValue: .double(0.5)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 0, max: 1, step: .nan, unit: nil), defaultValue: .double(0.5)).doubleSliderSpec == nil)
        #expect(makeDescriptor(kind: .double(min: 0, max: 1, step: .infinity, unit: nil), defaultValue: .double(0.5)).doubleSliderSpec == nil)

        // Non-numeric defaults must be rejected; integer defaults on `.double` are coerced cleanly.
        #expect(makeDescriptor(kind: .double(min: 0, max: 10, step: nil, unit: nil), defaultValue: .string("1")).doubleSliderSpec == nil)
        let coerced = makeDescriptor(kind: .double(min: 0, max: 10, step: nil, unit: "px"), defaultValue: .int(4)).doubleSliderSpec
        #expect(coerced == SettingDescriptor.DoubleSliderSpec(range: 0...10, step: nil, unit: "px", defaultValue: 4))

        // `allowedIntChoices` treats empty or nil `allowed` as unconstrained (`nil`), and returns non-empty lists verbatim.
        #expect(makeDescriptor(kind: .int(min: 1, max: 9, allowed: [], unit: nil), defaultValue: .int(2)).allowedIntChoices == nil)
        #expect(makeDescriptor(kind: .int(min: 1, max: 9, allowed: nil, unit: nil), defaultValue: .int(2)).allowedIntChoices == nil)
        #expect(makeDescriptor(kind: .bool, defaultValue: .bool(true)).allowedIntChoices == nil)
        #expect(makeDescriptor(kind: .int(min: 1, max: 4, allowed: [1, 2, 4], unit: nil), defaultValue: .int(2)).allowedIntChoices == [1, 2, 4])

        // `choices` only extracts `.choice` descriptors.
        #expect(makeDescriptor(kind: .int(min: 1, max: 4, allowed: [1, 2, 4], unit: nil), defaultValue: .int(2)).choices == nil)
    }

    @Test func retouchBrushAndShotMatchDescriptorsAndRetiredSectionMigration() throws {
        let retouchExpected: [(key: String, defaultValue: Double, range: ClosedRange<Double>, step: Double)] = [
            ("editing.retouch.heal.size", 0.05, 0.005...0.30, 0.005),
            ("editing.retouch.heal.hardness", 0.60, 0...1, 0.05),
            ("editing.retouch.heal.opacity", 1.0, 0.05...1, 0.05),
            ("editing.retouch.tone.size", 0.08, 0.005...0.30, 0.005),
            ("editing.retouch.tone.hardness", 0.35, 0...1, 0.05),
            ("editing.retouch.tone.opacity", 0.60, 0.05...1, 0.05),
            ("editing.retouch.detail.size", 0.06, 0.005...0.30, 0.005),
            ("editing.retouch.detail.hardness", 0.50, 0...1, 0.05),
            ("editing.retouch.detail.opacity", 0.80, 0.05...1, 0.05),
        ]
        for expected in retouchExpected {
            let descriptor = try #require(SettingsRegistry.descriptor(for: expected.key), "Missing \(expected.key)")
            #expect(descriptor.section == .editing)
            #expect(!descriptor.affectsRendering)
            #expect(descriptor.doubleSliderSpec == SettingDescriptor.DoubleSliderSpec(
                range: expected.range,
                step: expected.step,
                unit: nil,
                defaultValue: expected.defaultValue
            ))
        }
        let retouchSearchKeys = Set(SettingsRegistry.search("retouch").map(\.key))
        #expect(Set(retouchExpected.map(\.key)).isSubset(of: retouchSearchKeys))

        let modeDescriptor = try #require(SettingsRegistry.descriptor(for: "editing.shotMatch.defaultMode"))
        #expect(modeDescriptor.section == .editing && !modeDescriptor.affectsRendering)
        #expect(modeDescriptor.defaultValue == .string("graded"))
        #expect(modeDescriptor.choices?.map(\.value) == ["graded", "source"])
        #expect(try SettingsRegistry.parseCLIValue("SOURCE", for: "editing.shotMatch.defaultMode") == .string("source"))
        #expect(throws: Error.self) {
            _ = try SettingsRegistry.parseCLIValue("invalid", for: "editing.shotMatch.defaultMode")
        }

        let skinDescriptor = try #require(SettingsRegistry.descriptor(for: "editing.shotMatch.skinAwareWhenFacesFound"))
        #expect(skinDescriptor.section == .editing && !skinDescriptor.affectsRendering)
        #expect(skinDescriptor.defaultValue == .bool(true))
        #expect(try SettingsRegistry.parseCLIValue("off", for: "editing.shotMatch.skinAwareWhenFacesFound") == .bool(false))

        let matchSearchKeys = Set(SettingsRegistry.search("match").map(\.key))
        #expect(matchSearchKeys.contains("editing.shotMatch.defaultMode"))
        #expect(matchSearchKeys.contains("editing.shotMatch.skinAwareWhenFacesFound"))
        #expect(SettingsRegistry.search("skin").contains { $0.key == "editing.shotMatch.skinAwareWhenFacesFound" })

        // Retired Picture section ID migration (`UX-060`, `UX-061`).
        let migratedExpanded = SettingsMigration.migrateRetiredSectionIDs(
            collapsed: ["picture.viewer", "styles.source"],
            expanded: ["picture.geometry", "picture.crop"]
        )
        #expect(migratedExpanded.changed)
        #expect(migratedExpanded.collapsed == ["styles.source"])
        #expect(migratedExpanded.expanded == ["picture.crop", "picture.perspective"])

        let migratedCollapsed = SettingsMigration.migrateRetiredSectionIDs(
            collapsed: ["picture.geometry"],
            expanded: ["picture.viewer"]
        )
        #expect(migratedCollapsed.changed)
        #expect(migratedCollapsed.collapsed == ["picture.perspective"])
        #expect(migratedCollapsed.expanded.isEmpty)

        // Explicit saved choice for `picture.perspective` is never overwritten by retired `picture.geometry`.
        let preserved = SettingsMigration.migrateRetiredSectionIDs(
            collapsed: ["picture.perspective"],
            expanded: ["picture.geometry"]
        )
        #expect(preserved.changed)
        #expect(preserved.collapsed == ["picture.perspective"])
        #expect(preserved.expanded.isEmpty)

        let unchanged = SettingsMigration.migrateRetiredSectionIDs(
            collapsed: ["styles.source"],
            expanded: ["picture.crop"]
        )
        #expect(!unchanged.changed)
        #expect(unchanged.collapsed == ["styles.source"])
        #expect(unchanged.expanded == ["picture.crop"])
    }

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
