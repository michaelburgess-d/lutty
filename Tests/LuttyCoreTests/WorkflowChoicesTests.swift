import Foundation
import LuttyCore
import Testing

/// The settings for choices that change how Lutty behaves. The rules that obey them have their own tests.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct WorkflowChoicesTests {
    private func withFolder(_ body: (URL) throws -> Void) throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "lutty-choices-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try body(folder)
    }

    private func check<Choice: WorkflowChoice>(_ type: Choice.Type, standard: Choice, values: [String]) throws {
        let descriptor = try #require(SettingsRegistry.descriptor(for: Choice.settingKey))
        #expect(Choice.standard == standard && Choice.allCases.first == standard)
        #expect(descriptor.defaultValue == .string(standard.rawValue))
        #expect(descriptor.choices?.map(\.value) == values)
        #expect(!SettingsRegistry.search(descriptor.title).isEmpty)

        try withFolder { folder in
            let store = SettingsStore(directory: folder)
            #expect(Choice.current(in: store) == standard)
            for choice in Choice.allCases {
                #expect(!choice.title.isEmpty && !choice.summary.isEmpty)
                let parsed = try SettingsRegistry.parseCLIValue(choice.rawValue, for: Choice.settingKey)
                _ = try store.set(parsed, for: Choice.settingKey)
                #expect(Choice.current(in: store) == choice)
                #expect(Choice.current(in: SettingsStore(directory: folder)) == choice)
            }
            #expect(throws: (any Error).self) { _ = try store.set(.string("sideways"), for: Choice.settingKey) }
            _ = try store.reset(key: Choice.settingKey)
            #expect(Choice.current(in: store) == standard)
        }

        // A value from another version of Lutty means the default, and leaves the other settings alone.
        try withFolder { folder in
            let json = #"{"version": 2, "overrides": {"\#(Choice.settingKey)": "sideways", "appearance.showArt": false}}"#
            try Data(json.utf8).write(to: folder.appending(path: "overrides.json"))
            let store = SettingsStore(directory: folder)
            #expect(store.loadError == nil)
            #expect(Choice.current(in: store) == standard)
            #expect(!store.bool(for: "appearance.showArt"))
        }
    }

    @Test func everyChoiceHasItsApprovedDefaultAndReadsBack() throws {
        try check(DontSaveChoice.self, standard: .moveToTrash, values: ["trash", "keepCopy"])
        try check(MediaOpeningZoom.self, standard: .fit, values: ["fit", "actualSize"])
        try check(ExportLocationChoice.self, standard: .omit, values: ["omit", "include"])
        try check(ValueScrollChoice.self, standard: .panel, values: ["panel", "value"])
        try check(StopCueChoice.self, standard: .recording, values: ["recording", "recordingAndBroadcast"])
        try check(ExpandPreviewChoice.self, standard: .everything, values: ["everything", "inspector"])
    }

    @Test func firstPresetsOfferEveryPresetOfTheirKind() throws {
        for (key, kind) in [(FirstExportPreset.photoSettingKey, ExportMediaKind.photo),
                            (FirstExportPreset.videoSettingKey, .video)] {
            let descriptor = try #require(SettingsRegistry.descriptor(for: key))
            #expect(descriptor.defaultValue == .string("original"))
            let choices = try #require(descriptor.choices)
            // The list is written out in the settings module, which can't see the presets. This keeps them the same.
            #expect(choices.map(\.value).prefix(2) == ["original", "lastUsed"])
            let presets = ExportPresetCatalog.presets(for: kind).filter { $0.id != ExportPresetCatalog.originalID }
            #expect(choices.dropFirst(2).map(\.value) == presets.map(\.id))
            #expect(choices.dropFirst(2).map(\.title) == presets.map(\.title))

            // A preset the person saved is accepted by its ID. Anything else is refused.
            #expect(try SettingsRegistry.parseCLIValue("user:client-web", for: key) == .string("user:client-web"))
            for value in ["user:", "user:two words", "no-such-preset"] {
                #expect(throws: (any Error).self) { _ = try SettingsRegistry.validate(.string(value), for: key) }
            }
        }
        #expect(throws: (any Error).self) {
            _ = try SettingsRegistry.validate(.string("user:client-web"), for: ExportLocationChoice.settingKey)
        }
    }

    @Test func firstPresetReadsEveryKindOfValue() throws {
        try withFolder { folder in
            let store = SettingsStore(directory: folder)
            #expect(FirstExportPreset.photo(in: store) == .original && FirstExportPreset.video(in: store) == .original)
            for value in [FirstExportPreset.lastUsed, .preset("whatsapp"), .preset("user:client-web"), .original] {
                _ = try store.set(.string(value.settingValue), for: FirstExportPreset.videoSettingKey)
                #expect(FirstExportPreset.video(in: store) == value)
                #expect(FirstExportPreset.photo(in: store) == .original)
            }
        }
    }

    @Test func lastExportPresetsAreKeptPerKind() throws {
        try withFolder { folder in
            #expect(LastExportPresets.load(from: folder) == LastExportPresets())
            LastExportPresets.record("custom", kind: .photo, in: folder)
            LastExportPresets.record("user:client-reel", kind: .video, in: folder)
            #expect(LastExportPresets.load(from: folder)
                == LastExportPresets(photo: "custom-photo", video: "user:client-reel"))
            // Presets a new project can't start with are not recorded.
            LastExportPresets.record("prototype", kind: .photo, in: folder)
            LastExportPresets.record("print-4x6", kind: .video, in: folder)
            #expect(LastExportPresets.load(from: folder)
                == LastExportPresets(photo: "custom-photo", video: "user:client-reel"))

            try Data("{broken".utf8).write(to: folder.appending(path: LastExportPresets.fileName))
            #expect(LastExportPresets.load(from: folder) == LastExportPresets())
        }
    }
}
