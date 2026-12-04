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
/// On the tabs that show the shared preview, its controls (Single | Multi, Enhance, Clean Up, Expand Preview and
/// Full Screen) sit directly below the canvas at the right: at the end of a clip's transport row, or in a row of
/// their own (`controlsRowHeight`) for a still or no media.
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
    /// The selector size the layout was made for. `filmstripHeight` is 0 when the selector is hidden, when there is
    /// no media and when the preview is full screen.
    public let selector: SelectorSize
    /// The clip's moments, video and audio lanes show below the transport row. False for every transport but
    /// `.clip`, and for a clip whose lanes the user collapsed.
    public let showsLanes: Bool
    /// The media selector is hidden by preference while there is media to show. It takes no room; the window's
    /// status line offers Show Media.
    public let selectorCollapsed: Bool
    /// The preview's controls are on screen: in the clip's transport row, or in their own row (`controlsRowHeight`).
    public let showsPreviewControls: Bool
    /// Height of the preview's own controls row, directly below the canvas and above any Media style carousel: one
    /// transport row for a still or no media on a tab that shows the preview, and 0 otherwise. A clip's controls
    /// share its transport row, which is part of the tray.
    public let controlsRowHeight: CGFloat

    /// Top of the shared tray, measured from the top of the column.
    public var trayTop: CGFloat { canvasHeight + controlsRowHeight + styleCarouselHeight }
    /// Top of the Media style carousel, when it shows.
    public var styleCarouselTop: CGFloat { canvasHeight + controlsRowHeight }
    /// Top of the row that holds the preview's controls, when they show: the clip's transport row, or their own row.
    public var previewControlsTop: CGFloat? {
        showsPreviewControls ? (transport == .clip ? transportTop : canvasHeight) : nil
    }
    /// The clip's lanes are hidden by preference. The transport row stays; the status line offers Show Timeline.
    public var lanesCollapsed: Bool { transport == .clip && !showsLanes }
    /// Height of the shared tray: transport slot plus media selector.
    public var trayHeight: CGFloat { videoControlsHeight + filmstripHeight }
    /// Top of whatever sits directly below the canvas (the transport, the preview's controls row or the Media style
    /// carousel), from the top of the column.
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
        self.init(in: bounds, preferences: LayoutPreferences(gallery: mediaGallery), transport: transport, mode: mode,
                  hasFilmstrip: hasFilmstrip, hasPhotoStyles: hasPhotoStyles, hasMoments: hasMoments)
    }

    /// Smallest height of the grid selector.
    public static let minimumGridSelectorHeight: CGFloat = 160
    /// Height the primary content keeps when the grid selector grows.
    public static let minimumCanvasHeightWithGrid: CGFloat = 120

    /// The column for the user's layout preferences.
    ///
    /// - The selector takes no room when hidden, `mediaSelectorHeight` for the strip and rows, and `gridFraction` of
    ///   the column for the grid: at least `minimumGridSelectorHeight`, leaving the canvas (and any Media style shelf)
    ///   at least `minimumCanvasHeightWithGrid`, and never smaller than the strip would be. The grid keeps its
    ///   place across tabs and media types unless the canvas minimum shrinks it in a short window.
    /// - Lanes off leaves only the transport row for a clip.
    /// - Full-screen preview hides the selector and the style shelf, whatever the preferences.
    /// - `previewControls` says the tab shows the shared preview (`WorkspaceSurface.showsStage`). A still or no
    ///   media then gets a controls row below the canvas, in full screen too, so Exit Full Screen stays in reach.
    public init(in bounds: CGSize, preferences: LayoutPreferences, transport: TrayTransport, mode: PreviewMode,
                hasFilmstrip: Bool, hasPhotoStyles: Bool = false, hasMoments: Bool = false,
                previewControls: Bool = false) {
        let preferences = preferences.normalized()
        self.transport = transport
        selector = preferences.selector
        showsLanes = transport == .clip && preferences.lanes
        momentsLaneHeight = showsLanes && hasMoments ? Self.momentLaneHeight : 0
        videoControlsHeight = transport == .clip && !showsLanes ? Self.transportHeight
            : transport.height + momentsLaneHeight
        showsPreviewControls = previewControls && transport != .storyboard
        controlsRowHeight = previewControls && transport == .none ? Self.transportHeight : 0
        let usable = max(1, bounds.height - videoControlsHeight - controlsRowHeight)
        let showsFilmstrip = mode.showsEditorChrome && hasFilmstrip
        selectorCollapsed = showsFilmstrip && preferences.selector == .hidden
        let carousel = mode.showsEditorChrome && hasPhotoStyles && transport == .none
        let reserve = carousel ? Self.videoShelfHeight : 0
        let fixed = min(Self.mediaSelectorHeight, max(0, usable - reserve - 1))
        let strip: CGFloat
        if !showsFilmstrip || preferences.selector == .hidden {
            strip = 0
        } else if preferences.selector == .grid {
            // A share of the whole column, not of the room left by the transport slot, so the grid's top edge
            // stays put between stills and clips and on Unify, as the strip's does.
            let share = max(Self.minimumGridSelectorHeight, CGFloat(preferences.gridFraction) * bounds.height)
            strip = max(fixed, min(share, usable - reserve - Self.minimumCanvasHeightWithGrid))
        } else {
            strip = fixed
        }
        styleCarouselHeight = carousel ? max(0, min(Self.videoShelfHeight, usable - strip - 1)) : 0
        canvasHeight = max(1, usable - strip - styleCarouselHeight)
        filmstripHeight = strip
    }

    /// The media selector's thumbnails are on screen.
    public var showsSelector: Bool { filmstripHeight > 0 }
    /// Top of the clip's lanes (moments, then video, then audio), when they show.
    public var lanesTop: CGFloat? { showsLanes ? transportTop + Self.transportHeight : nil }
}

extension PreviewLayout: Equatable {}
