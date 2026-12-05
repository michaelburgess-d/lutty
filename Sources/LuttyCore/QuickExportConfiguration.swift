import Foundation

public struct QuickExportConfiguration: Codable, Equatable, Sendable {
    public var preset: String
    public var aspect: String
    public var location: Bool
    public var settings: [String: String]
    public var destination: URL?
    public var stillSettings: [String: String]?
    public var videoSettings: [String: String]?
    public var exportSetName: String?
    public var exportSetMembers: [ExportSetMember]?

    public init(
        preset: String,
        aspect: String,
        location: Bool,
        settings: [String: String],
        destination: URL? = nil,
        stillSettings: [String: String]? = nil,
        videoSettings: [String: String]? = nil,
        exportSetName: String? = nil,
        exportSetMembers: [ExportSetMember]? = nil
    ) {
        self.preset = preset
        self.aspect = aspect
        self.location = location
        self.settings = settings
        self.destination = destination
        self.stillSettings = stillSettings
        self.videoSettings = videoSettings
        self.exportSetName = exportSetName
        self.exportSetMembers = exportSetMembers
    }

    public var isExportSet: Bool {
        !(exportSetMembers?.isEmpty ?? true)
    }

    public var displayTitle: String {
        if isExportSet {
            if let name = exportSetName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                return name
            }
            return "Export Set"
        }
        return ExportSet.presetTitle(for: preset)
    }

    public func settings(for source: URL) -> [String: String] {
        (GradeEngine.isVideo(source) ? videoSettings : stillSettings) ?? settings
    }
}
