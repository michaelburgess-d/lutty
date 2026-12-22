import Foundation

/// The preset of the last finished export of each kind, shared by the app and the command line, so a new project
/// can start with it when the person asks for "Last used". It sits beside the settings and holds nothing else.
public struct LastExportPresets: Codable, Equatable, Sendable {
    public static let fileName = "last-export-presets.json"

    public var photo: String?
    public var video: String?

    public init(photo: String? = nil, video: String? = nil) {
        self.photo = photo
        self.video = video
    }

    public subscript(kind: ExportMediaKind) -> String? {
        get {
            switch kind {
            case .photo: photo
            case .video: video
            }
        }
        set {
            switch kind {
            case .photo: photo = newValue
            case .video: video = newValue
            }
        }
    }

    /// The recorded presets. Nothing recorded, or a file that can't be read, means no last preset.
    public static func load(from directory: URL = SettingsStore.shared.directory) -> Self {
        guard let data = try? Data(contentsOf: directory.appending(path: fileName)),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }

    /// Records a finished export. A failure to write is not worth failing the export for, so it is ignored.
    public static func record(
        _ presetID: String, kind: ExportMediaKind, in directory: URL = SettingsStore.shared.directory
    ) {
        let id = ExportPresetCatalog.canonicalID(for: presetID, isVideo: kind == .video)
        guard id.hasPrefix(UserExportPreset.idPrefix)
                || ExportPresetCatalog.presets(for: kind).contains(where: { $0.id == id }) else { return }
        var saved = load(from: directory)
        guard saved[kind] != id else { return }
        saved[kind] = id
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appending(path: fileName), options: .atomic)
    }
}
