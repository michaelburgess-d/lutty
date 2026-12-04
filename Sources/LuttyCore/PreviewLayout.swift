import CoreGraphics

public enum PreviewMode: String, Codable, Sendable {
    case editor, fullscreen

    public var showsEditorChrome: Bool { self == .editor }
}

public enum PreviewGallery: String, Codable, CaseIterable, Sendable {
    case filmstrip, grid

    public var rowCount: Int { self == .grid ? 2 : 1 }
    public var thumbnailScale: CGFloat { self == .grid ? 0.5 : 1 }
}

/// The shared left-hand stage used by every editing tab: preview canvas, lower shelf and media selector.
///
/// The stage is laid out from the bottom up so the media selector and the video shelf keep the same
/// position on every tab. Only the canvas changes height. A still on the Media tab puts its style carousel in
/// the shelf slot that a video uses for transport and lanes, so switching between a still and a clip on
/// Media also keeps the selector in place. Other tabs give that slot back to the canvas for stills.
public struct PreviewLayout {
    /// Retained for callers that size their own strips. The shared stage uses `mediaSelectorHeight`.
    public static let minimumFilmstripHeight: CGFloat = 88
    public static let mediaSelectorHeight: CGFloat = 112
    public static let transportHeight: CGFloat = 34
    public static let videoLaneHeight: CGFloat = 40
    public static let audioLaneHeight: CGFloat = 58
    public static let videoShelfHeight = transportHeight + videoLaneHeight + audioLaneHeight

    public let canvasHeight: CGFloat
    public let filmstripHeight: CGFloat
    public let styleCarouselHeight: CGFloat
    /// Height of the transport and lanes for the current media, or zero for a still.
    public let videoControlsHeight: CGFloat

    /// Top of the lower shelf (transport or style carousel), measured from the top of the stage.
    public var shelfTop: CGFloat { canvasHeight }
    /// Top of the media selector, measured from the top of the stage.
    public var mediaSelectorTop: CGFloat { canvasHeight + videoControlsHeight + styleCarouselHeight }

    /// - Parameters:
    ///   - displaySize: Accepted for source compatibility. The stage no longer fits the canvas to the picture,
    ///     because that moved the shelf and selector whenever the picture or tab changed. The viewer letterboxes.
    ///   - hasPhotoStyles: The current tab shows the photo style carousel in the shelf slot.
    ///   - mediaGallery: The selector layout. It changes rows and thumbnail scale, never the selector height.
    public init(in bounds: CGSize, video: Bool, displaySize: CGSize = .zero, mode: PreviewMode,
                hasFilmstrip: Bool, hasPhotoStyles: Bool = false, mediaGallery: PreviewGallery? = nil) {
        videoControlsHeight = video ? Self.videoShelfHeight : 0
        let usable = max(1, bounds.height - videoControlsHeight)
        let showsFilmstrip = mode.showsEditorChrome && hasFilmstrip
        let reserve = hasPhotoStyles && !video ? Self.videoShelfHeight : 0
        let strip = showsFilmstrip ? min(Self.mediaSelectorHeight, max(0, usable - reserve - 1)) : 0
        styleCarouselHeight = mode.showsEditorChrome && hasPhotoStyles && !video ?
            max(0, min(Self.videoShelfHeight, usable - strip - 1)) : 0
        canvasHeight = max(1, usable - strip - styleCarouselHeight)
        filmstripHeight = strip
    }
}
