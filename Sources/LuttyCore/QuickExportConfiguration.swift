import Foundation

public struct QuickExportConfiguration: Codable, Equatable, Sendable {
    public var preset: String
    public var aspect: String
    public var location: Bool
    public var settings: [String: String]
    public var destination: URL?
    public var stillSettings: [String: String]?
    public var videoSettings: [String: String]?

    public init(
        preset: String,
        aspect: String,
        location: Bool,
        settings: [String: String],
        destination: URL? = nil,
        stillSettings: [String: String]? = nil,
        videoSettings: [String: String]? = nil
    ) {
        self.preset = preset
        self.aspect = aspect
        self.location = location
        self.settings = settings
        self.destination = destination
        self.stillSettings = stillSettings
        self.videoSettings = videoSettings
    }

    public func settings(for source: URL) -> [String: String] {
        (GradeEngine.isVideo(source) ? videoSettings : stillSettings) ?? settings
    }
}
