import Foundation

public enum TutorialExampleKind: String, Sendable {
    case video, photo

    public func preferred(in examples: [URL]) -> URL? {
        let name = self == .video ? "Lavender-Rec709" : "Sony-RX100V-Flower"
        return examples.first { $0.deletingPathExtension().lastPathComponent == name }
            ?? examples.first { self == .video ? GradeEngine.isVideo($0) : GradeEngine.isStill($0) }
    }
}

public struct TutorialAction: Hashable, Sendable {
    public enum Kind: String, Sendable {
        case tab, example, play, scrub, split, style, crop, preset, export
        case applyCrop = "apply-crop"
        case exportScope = "export-scope"
    }

    public let kind: Kind
    public let value: String?
    public var id: String { value.map { kind.rawValue + ":" + $0 } ?? kind.rawValue }

    public init(_ kind: Kind, _ value: String? = nil) {
        self.kind = kind
        self.value = value
    }
}

public struct TutorialStep: Sendable {
    public let action: TutorialAction
    public let requiredPage: String?
    public let title: String
    public let detail: String

    init(_ action: TutorialAction, on page: String? = nil, _ title: String, _ detail: String) {
        self.action = action
        requiredPage = page
        self.title = title
        self.detail = detail
    }
}

public enum TutorialGuide: String, CaseIterable, Identifiable, Sendable {
    case video, photo

    public var id: Self { self }
    public var title: String { self == .video ? "Edit a Video" : "Style a Photo" }
    public var symbol: String { self == .video ? "film.stack" : "photo.on.rectangle.angled" }
    public var subtitle: String { self == .video ? "Cut, color, crop, and export" : "Work from a camera RAW" }
    public var recap: String {
        switch self {
        case .video: "You opened a sample clip, found a frame with the playhead, split the timeline, added a creative style, applied a square crop, and exported a compact copy."
        case .photo: "You opened a Sony RAW, applied a creative style and a square crop, and exported a copy using the photo preset."
        }
    }

    public var steps: [TutorialStep] { self == .video ? Self.videoSteps : Self.photoSteps }

    private static let videoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a sample video."),
        .init(.init(.example, TutorialExampleKind.video.rawValue), on: "media", "Load the sample video", "Click the highlighted sample to open it in the viewer."),
        .init(.init(.play), on: "media", "Play the clip", "Press Play to see the source in motion."),
        .init(.init(.scrub), on: "media", "Find a cut point", "Click inside the playback line or drag the playhead to a point between the beginning and end."),
        .init(.init(.split), on: "media", "Split the clip", "Click the scissors to divide the timeline at the current frame. If there’s already a cut here, choose another point."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the creative looks."),
        .init(.init(.style, StockLook.warm.rawValue), on: "looks", "Apply Warm", "Click Warm once to give the clip warmer colors."),
        .init(.init(.tab, "picture"), "Open Picture", "Click Picture to see the crop handles and aspect presets."),
        .init(.init(.crop, FrameCrop.square.rawValue), on: "picture", "Choose a square crop", "Click Square to set a 1:1 frame."),
        .init(.init(.applyCrop), on: "picture", "Apply the crop", "Click the checkmark to keep the new framing."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "whatsapp-480p"), on: "export", "Choose a compact preset", "Click WhatsApp 480p to prepare a smaller, shareable video."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Media scope and choose Current Media."),
        .init(.init(.export), on: "export", "Export your video", "Click Export to render the sample. This writes a separate file.")
    ]

    private static let photoSteps: [TutorialStep] = [
        .init(.init(.tab, "media"), "Open Media", "Click the Media icon to find a camera RAW sample."),
        .init(.init(.example, TutorialExampleKind.photo.rawValue), on: "media", "Load the RAW sample", "Click the highlighted photo to open it in the viewer."),
        .init(.init(.tab, "looks"), "Open Styles", "Click Styles to browse the creative looks."),
        .init(.init(.style, StockLook.richContrast.rawValue), on: "looks", "Apply Rich Contrast", "Click Rich Contrast once. The preview updates as the style is applied."),
        .init(.init(.tab, "picture"), "Open Picture", "Click Picture to see the crop handles and aspect presets."),
        .init(.init(.crop, FrameCrop.square.rawValue), on: "picture", "Choose a square crop", "Click Square to set a 1:1 frame."),
        .init(.init(.applyCrop), on: "picture", "Apply the crop", "Click the checkmark to keep the new framing."),
        .init(.init(.tab, "export"), "Open Export", "Click Export in the sidebar to choose how to save your copy."),
        .init(.init(.preset, "instagram-feed"), on: "export", "Choose a photo preset", "Click Feed for a shareable JPEG."),
        .init(.init(.exportScope), on: "export", "Export only the sample", "Open Media scope and choose Current Media."),
        .init(.init(.export), on: "export", "Export your photo", "Click Export to render the sample. This writes a separate file.")
    ]

    /// Counts a matching event once and leaves unrelated events untouched.
    public func index(after current: Int, event: TutorialAction) -> Int {
        let sequence = steps
        guard sequence.indices.contains(current), sequence[current].action == event else { return current }
        return current + 1
    }
}
