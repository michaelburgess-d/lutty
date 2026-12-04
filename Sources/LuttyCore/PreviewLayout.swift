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

/// The shared left-hand column used by every tab: primary content on top and one tray at the bottom.
///
/// The column is laid out from the bottom up. The media selector is always the bottom strip and the transport
/// slot sits directly above it, so the selector keeps the same position on every tab and the transport keeps
/// its position for the same media. Only the primary content changes height.
///
/// The tray holds no tab-specific controls. The Media tab's photo style carousel belongs to that tab's primary
/// content: it sits at the bottom of the canvas area, directly above the tray, and is reported here only so the
/// canvas can give it room.
public struct PreviewLayout {
    /// Retained for callers that size their own strips. The shared tray uses `mediaSelectorHeight`.
    public static let minimumFilmstripHeight: CGFloat = 88
    public static let mediaSelectorHeight: CGFloat = 112
    public static let transportHeight: CGFloat = 34
    public static let videoLaneHeight: CGFloat = 40
    public static let momentLaneHeight: CGFloat = 24
    public static let audioLaneHeight: CGFloat = 58
    public static let videoShelfHeight = transportHeight + videoLaneHeight + audioLaneHeight

    /// Height of the primary content's canvas (or page) above any Media style carousel.
    public let canvasHeight: CGFloat
    public let filmstripHeight: CGFloat
    public let styleCarouselHeight: CGFloat
    /// What the tray's transport slot shows.
    public let transport: TrayTransport
    /// Height of the tray's transport slot: lanes for a clip, one row for the storyboard, zero otherwise.
    public let videoControlsHeight: CGFloat
    public let momentsLaneHeight: CGFloat

    /// Top of the shared tray, measured from the top of the column.
    public var trayTop: CGFloat { canvasHeight + styleCarouselHeight }
    /// Height of the shared tray: transport slot plus media selector.
    public var trayHeight: CGFloat { videoControlsHeight + filmstripHeight }
    /// Top of the lower shelf (transport, or the Media style carousel for a still), from the top of the column.
    public var shelfTop: CGFloat { canvasHeight }
    /// Top of the transport slot, from the top of the column.
    public var transportTop: CGFloat { trayTop }
    /// Top of the media selector, measured from the top of the column.
    public var mediaSelectorTop: CGFloat { trayTop + videoControlsHeight }

    /// - Parameters:
    ///   - displaySize: Accepted for source compatibility. The column no longer fits the canvas to the picture,
    ///     because that moved the tray whenever the picture or tab changed. The viewer letterboxes.
    ///   - hasPhotoStyles: The Media tab shows its photo style carousel above the tray (stills only).
    ///   - mediaGallery: The selector layout. It changes rows and thumbnail scale, never the selector height.
    public init(in bounds: CGSize, video: Bool, displaySize: CGSize = .zero, mode: PreviewMode,
                hasFilmstrip: Bool, hasPhotoStyles: Bool = false, mediaGallery: PreviewGallery? = nil,
                hasMoments: Bool = false) {
        self.init(in: bounds, transport: video ? .clip : .none, mode: mode, hasFilmstrip: hasFilmstrip,
                  hasPhotoStyles: hasPhotoStyles, mediaGallery: mediaGallery, hasMoments: hasMoments)
    }

    /// - Parameter transport: What the tray's transport slot controls on the current tab.
    public init(in bounds: CGSize, transport: TrayTransport, mode: PreviewMode,
                hasFilmstrip: Bool, hasPhotoStyles: Bool = false, mediaGallery: PreviewGallery? = nil,
                hasMoments: Bool = false) {
        self.transport = transport
        momentsLaneHeight = transport == .clip && hasMoments ? Self.momentLaneHeight : 0
        videoControlsHeight = transport.height + momentsLaneHeight
        let usable = max(1, bounds.height - videoControlsHeight)
        let showsFilmstrip = mode.showsEditorChrome && hasFilmstrip
        let carousel = mode.showsEditorChrome && hasPhotoStyles && transport == .none
        let reserve = carousel ? Self.videoShelfHeight : 0
        let strip = showsFilmstrip ? min(Self.mediaSelectorHeight, max(0, usable - reserve - 1)) : 0
        styleCarouselHeight = carousel ? max(0, min(Self.videoShelfHeight, usable - strip - 1)) : 0
        canvasHeight = max(1, usable - strip - styleCarouselHeight)
        filmstripHeight = strip
    }
}
