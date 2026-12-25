import Foundation
import LuttyCore
import LuttySettings

/// What a new project's exports start with, from the person's settings. Projects already saved never read this.
public struct NewProjectExportDefaults: Equatable, Sendable {
    /// A preset that exists and suits its kind.
    public struct Preset: Equatable, Sendable {
        public var id: String
        /// Set when the person saved this preset, which then also carries its own choices.
        public var saved: UserExportPreset?

        public static let original = Preset(id: ExportPresetCatalog.originalID, saved: nil)
    }

    public var includesLocation: Bool
    public var photo: Preset
    public var video: Preset

    public init(includesLocation: Bool = false, photo: Preset = .original, video: Preset = .original) {
        self.includesLocation = includesLocation
        self.photo = photo
        self.video = video
    }

    /// The original shape and size, and no location.
    public static let standard = NewProjectExportDefaults()

    public static func current(
        store: SettingsStore = .shared,
        savedPresets: UserExportPresetStore = .shared
    ) -> Self {
        let lastUsed = LastExportPresets.load(from: store.directory)
        func preset(_ choice: FirstExportPreset, kind: ExportMediaKind) -> Preset {
            resolve(choice, kind: kind, lastUsed: lastUsed) { savedPresets.preset(id: $0) }
        }
        return Self(
            includesLocation: ExportLocationChoice.current(in: store).includesLocation,
            photo: preset(.photo(in: store), kind: .photo),
            video: preset(.video(in: store), kind: .video)
        )
    }

    /// Turns the setting into a preset that can be used. One that was deleted, or that is for the other kind,
    /// becomes Original.
    static func resolve(
        _ choice: FirstExportPreset, kind: ExportMediaKind, lastUsed: LastExportPresets,
        savedPreset: (String) -> UserExportPreset?
    ) -> Preset {
        let chosen: String? = switch choice {
        case .original: nil
        case .lastUsed: lastUsed[kind]
        case .preset(let id): id
        }
        guard let chosen else { return .original }
        if chosen.hasPrefix(UserExportPreset.idPrefix) {
            guard let saved = savedPreset(chosen), saved.mediaKind == kind else { return .original }
            return Preset(id: saved.id, saved: saved)
        }
        let id = ExportPresetCatalog.canonicalID(for: chosen, isVideo: kind == .video)
        guard ExportPresetCatalog.presets(for: kind).contains(where: { $0.id == id }) else { return .original }
        return Preset(id: id, saved: nil)
    }
}

public extension ProjectExportConfiguration {
    /// Starting configuration for a project being created now: `defaultConfiguration(for:)` with the person's
    /// settings for location and the first presets.
    static func newProject(
        _ kind: ProjectKind, defaults: NewProjectExportDefaults = .current()
    ) -> ProjectExportConfiguration {
        var configuration = defaultConfiguration(for: kind)
        configuration.mediaEdit.photoPresetID = defaults.photo.id
        configuration.mediaEdit.videoPresetID = defaults.video.id
        let active = kind == .reel ? defaults.video : defaults.photo
        configuration.mediaEdit.activePresetID = active.id
        configuration.mediaEdit.stripGPS = !defaults.includesLocation
        if let saved = active.saved {
            configuration.mediaEdit.aspect = saved.aspect
            configuration.mediaEdit.includeMetadata = saved.includeMetadata
            configuration.mediaEdit.stripGPS = !saved.includeLocation
            configuration.mediaEdit.dpi = saved.settings["dpi"].flatMap(Int.init)
        } else if kind != .reel, ExportPresetCatalog.defaultsToFillFrameForPhoto(active.id) {
            configuration.mediaEdit.aspect = "set"
        }
        return configuration
    }
}
