import Foundation

/// What a waiting export still has to read from its file. Everything a person chose (edits, settings, folder and
/// order) is captured when they press Export; only what the file says about itself may be filled in afterwards.
public struct ExportFacts: Sendable {
    /// A video nobody has opened takes its input from its camera's log tag.
    public let needsCameraTag: Bool
    /// Text tokens such as `{date}` and `{camera}` need the capture details.
    public let needsCaptureDetails: Bool
    /// Captured with the grade: a rename or a different sort order afterwards doesn't change the export.
    private let savedPlaces: MediaPlaces.SavedNames?
    private let index: Int?

    /// Nil when nothing is missing, so the export can start at once.
    public init?(needsCameraTag: Bool, needsCaptureDetails: Bool,
                 savedPlaces: MediaPlaces.SavedNames? = nil, index: Int? = nil) {
        guard needsCameraTag || needsCaptureDetails else { return nil }
        self.needsCameraTag = needsCameraTag
        self.needsCaptureDetails = needsCaptureDetails
        self.savedPlaces = savedPlaces
        self.index = index
    }

    /// `grade` as captured, with the facts read from `source` added and nothing else changed.
    public func filling(_ grade: Grade, source: URL, cameraTag: InputProfile?, metadata: MediaMetadata?) -> Grade {
        var filled = grade
        if needsCameraTag {
            filled.input = PreviewMedia.defaultInput(for: source, inherited: nil, detected: .some(cameraTag))
        }
        if needsCaptureDetails {
            filled.textTokenContext = TextTokenContext(source: source, metadata: metadata,
                                                       savedPlaces: savedPlaces, index: index)
        }
        return filled
    }
}

extension UserExportPreset {
    /// Settings that make `basePreset` export exactly what this preset does now, so an export already asked for isn't
    /// changed by saving over the preset or deleting it. `overrides` win, as they do when the preset itself is used.
    public func capturedSettings(overriding overrides: [String: String]) -> [String: String] {
        var captured = settings
        captured["includeMetadata"] = includeMetadata ? "true" : "false"
        captured["stripGPS"] = includeLocation ? "false" : "true"
        return captured.merging(overrides) { _, override in override }
    }
}
