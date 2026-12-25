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
    /// When the export was asked for, in seconds since the reference date. Exports can finish in another order.
    public var requestedAt: TimeInterval?

    public init(
        preset: String,
        aspect: String,
        location: Bool,
        settings: [String: String],
        destination: URL? = nil,
        stillSettings: [String: String]? = nil,
        videoSettings: [String: String]? = nil,
        exportSetName: String? = nil,
        exportSetMembers: [ExportSetMember]? = nil,
        requestedAt: TimeInterval? = nil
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
        self.requestedAt = requestedAt
    }

    /// Whether an export asked for at `requested` is older than the one already saved. A saved time in the future comes
    /// from a clock that was wrong, so it doesn't count.
    public static func isOutdated(_ requested: TimeInterval?, by saved: TimeInterval?) -> Bool {
        guard let requested, let saved, saved <= Date().timeIntervalSinceReferenceDate else { return false }
        return requested < saved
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
