import CoreGraphics
import Foundation

public enum PreviewMode: String, Codable, Sendable {
    case editor, fullscreen

    public var showsEditorChrome: Bool { self == .editor }
}

public enum PreviewGallery: String, Codable, CaseIterable, Sendable {
    case filmstrip, grid

    public var rowCount: Int { self == .grid ? 2 : 1 }
    public var thumbnailScale: CGFloat { self == .grid ? 0.5 : 1 }
}

/// What kind of file is currently selected for preview.
public enum PreviewMediaKind: String, Codable, CaseIterable, Sendable {
    /// No file selected, or an unrecognized file type.
    case none
    /// A supported still image (`GradeEngine.isStill`).
    case still
    /// A supported video clip (`GradeEngine.isVideo`).
    case video

    public init(url: URL?) {
        guard let url else {
            self = .none
            return
        }
        if GradeEngine.isVideo(url) {
            self = .video
        } else if GradeEngine.isStill(url) {
            self = .still
        } else {
            self = .none
        }
    }
}

/// Where the shared preview's controls (Single | Multi, Enhance, Clean Up, Expand Preview and Full Screen) sit.
public enum PreviewControlsPlacement: String, Codable, CaseIterable, Sendable {
    /// Not shown (storyboard and legacy non-stage surfaces).
    case none
    /// In a row of their own directly below the canvas (`PreviewLayout.controlsRowHeight`), for a still or no media.
    case standaloneRow
    /// At the trailing end of the clip's transport row in the tray (`controlsRowHeight == 0`).
    case clipTransport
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
    /// The single row of small thumbnails a clip gets instead of the strip, so the picture keeps the room.
    public static let mediaRowHeight: CGFloat = 48
    public static let transportHeight: CGFloat = 34
    public static let videoLaneHeight: CGFloat = 40
    public static let momentLaneHeight: CGFloat = 24
    public static let audioLaneHeight: CGFloat = 58
    public static let unifyLanesHeight: CGFloat = 122
    public static let compositeLanesHeight: CGFloat = 122
    public static let reviewCueStripHeight: CGFloat = 44
    public static let videoShelfHeight = transportHeight + videoLaneHeight + audioLaneHeight

    /// Bounds-independent region eligibility, control placement and picture anchor used to measure this layout.
    public let regions: Regions
    /// Height of the primary content's canvas (or page) above any Media style carousel.
    public let canvasHeight: CGFloat
    public let filmstripHeight: CGFloat
    public let styleCarouselHeight: CGFloat
    /// Extra vertical height reserved inside the shared tray for transient banners/pills/traces above the media selector.
    public let extraTrayHeight: CGFloat
    /// Optional explicit lanes height override supplied by the live timeline stack (single-clip or Unify NLE).
    private let customLanesHeight: CGFloat?

    /// Surface resolved for the active page.
    public var surface: WorkspaceSurface { regions.surface }
    /// Editor chrome vs full-screen preview.
    public var mode: PreviewMode { regions.mode }
    /// Normalized layout preferences used to resolve this layout.
    public var preferences: LayoutPreferences { regions.preferences }
    /// What a click in the shared media selector does on the active page.
    public var selectorRole: TraySelectorRole { regions.selectorRole }
    /// Where the shared preview's controls sit on the active page and media.
    public var controlsPlacement: PreviewControlsPlacement { regions.controlsPlacement }
    /// Navigation rail and status line show (outside full-screen preview).
    public var showsRail: Bool { regions.showsRail }
    /// Inspector shows (`showsRail && preferences.inspector`).
    public var showsInspector: Bool { regions.showsInspector }
    /// Clip has ready moments (`media == .video && hasStoredMoments && durationReady`), independent of `lanes`
    /// preference and surface.
    public var momentsReady: Bool { regions.momentsReady }
    /// What the tray's transport slot shows.
    public var transport: TrayTransport { regions.transport }
    /// Height of the tray's transport slot: transport row plus any visible lanes, or zero when unused.
    public var videoControlsHeight: CGFloat {
        switch regions.transport {
        case .none: 0
        case .clip, .storyboard, .composite, .recordReview: Self.transportHeight + lanesHeight
        }
    }
    public var momentsLaneHeight: CGFloat { regions.momentsLaneHeight }
    /// The selector size the layout was made for. `filmstripHeight` is 0 when the selector is hidden, when there is
    /// no media and when the preview is full screen.
    public var selector: SelectorSize { regions.selector }
    /// Which side of the window holds the Inspector and outer navigation rail (`UX-134`).
    public var side: LayoutSide { regions.side }
    /// Stored custom Inspector width preference (`nil` = automatic, `UX-288`).
    public var inspectorWidth: Double? { regions.inspectorWidth }
    /// Effective lanes visibility for the active surface (`UX-020`), accounting for per-surface starting state on
    /// `settings` and `help` without mutating `preferences.lanes`.
    public var effectiveLanes: Bool { regions.effectiveLanes }
    /// The transport's collapsible lanes/cue region shows below the transport row (`transport.supportsLanes && effectiveLanes`):
    /// moments/video/audio lanes for `.clip`, Composite scenes/sources for `.composite`, or cue strip for `.recordReview`.
    public var showsLanes: Bool { regions.showsLanes }
    /// The transport's collapsible lanes/cue region is hidden by preference (`transport.supportsLanes && !showsLanes`).
    /// The transport row stays; the status line offers Show Timeline.
    public var lanesCollapsed: Bool { regions.lanesCollapsed }
    /// Height of the transport's collapsible lanes/cue stack below the transport row (0 when hidden or `!transport.supportsLanes`).
    public var lanesHeight: CGFloat {
        if (regions.transport == .clip || regions.transport == .storyboard) && regions.showsLanes,
           let customLanesHeight {
            return customLanesHeight
        }
        return regions.lanesHeight
    }
    /// Selector is eligible in this mode (`showsRail && hasLibraryMedia`).
    public var selectorEligible: Bool { regions.selectorEligible }
    /// The media selector is hidden by preference while there is media to show. It takes no room; the window's
    /// status line offers Show Media.
    public var selectorCollapsed: Bool { regions.selectorCollapsed }
    /// The strip is one slim row, because a clip is open (`Regions.usesMediaRow`).
    public var usesMediaRow: Bool { regions.usesMediaRow }
    /// The preview's controls are on screen: in the clip's transport row, or in their own row (`controlsRowHeight`).
    public var showsPreviewControls: Bool { regions.showsPreviewControls }
    /// Height of the preview's own controls row, directly below the canvas and above any Media style carousel: one
    /// transport row for a still or no media on a tab that shows the preview, and 0 otherwise. A clip's controls
    /// share its transport row, which is part of the tray.
    public var controlsRowHeight: CGFloat { regions.controlsRowHeight }
    /// Tray transport slot is active (`transport != .none`).
    public var showsTransport: Bool { regions.showsTransport }
    /// Clip's moments lane is on screen (`momentsLaneHeight > 0`).
    public var showsMomentsLane: Bool { regions.showsMomentsLane }
    /// Where a fitted picture shorter than the canvas sits (plan 57): on the canvas's bottom edge while the tray
    /// below it shows a region, and centred otherwise. Every fit of the preview's picture uses it (`PictureFit`).
    public var pictureAnchor: PictureAnchor { regions.pictureAnchor }

    /// Top of the shared tray, measured from the top of the column.
    public var trayTop: CGFloat { canvasHeight + controlsRowHeight + styleCarouselHeight }
    /// Top of the Media style carousel, when it shows.
    public var styleCarouselTop: CGFloat { canvasHeight + controlsRowHeight }
    /// Top of the row that holds the preview's controls, when they show: the clip's transport row, or their own row.
    public var previewControlsTop: CGFloat? {
        switch controlsPlacement {
        case .none: nil
        case .clipTransport: transportTop
        case .standaloneRow: canvasHeight
        }
    }
    /// Height of the shared tray: transport slot, any transient tray banners/pills, plus media selector.
    public var trayHeight: CGFloat { videoControlsHeight + extraTrayHeight + filmstripHeight }
    /// Shared tray has non-zero height (`trayHeight > 0`).
    public var showsTray: Bool { trayHeight > 0 }
    /// Top of whatever sits directly below the canvas (the transport, the preview's controls row or the Media style
    /// carousel), from the top of the column.
    public var shelfTop: CGFloat { canvasHeight }
    /// Top of the transport slot, from the top of the column.
    public var transportTop: CGFloat { trayTop }
    /// Top of the media selector, measured from the top of the column.
    public var mediaSelectorTop: CGFloat { trayTop + videoControlsHeight + extraTrayHeight }
    /// Media tab's still style shelf fits on screen (`styleCarouselHeight > 0`). This is the measured-fit flag;
    /// `regions.showsStyleCarousel` holds the bounds-independent policy flag.
    public var showsStyleCarousel: Bool { styleCarouselHeight > 0 }
    /// Top of the clip's moments lane, when it shows.
    public var momentsLaneTop: CGFloat? { showsMomentsLane ? lanesTop : nil }
    /// Top of the clip's video timeline lane, when clip lanes show.
    public var timelineTop: CGFloat? { transport == .clip ? lanesTop.map { $0 + momentsLaneHeight } : nil }
    /// Top of the clip's audio lane, when clip lanes show.
    public var audioLaneTop: CGFloat? { transport == .clip ? lanesTop.map { $0 + momentsLaneHeight + Self.videoLaneHeight } : nil }
    /// Total height of the measured column (`trayTop + trayHeight`).
    public var columnHeight: CGFloat { trayTop + trayHeight }
    /// Maximum height the grid selector can drag to while keeping `minimumCanvasHeightWithGrid`.
    public var maximumGridHeight: CGFloat { filmstripHeight + canvasHeight - Self.minimumCanvasHeightWithGrid }

    /// Effective Inspector width in a window of `windowWidth`, applying clamping and small-window automatic fallback (`UX-288`).
    public func effectiveInspectorWidth(in windowWidth: CGFloat) -> CGFloat {
        regions.effectiveInspectorWidth(in: windowWidth)
    }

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

    /// Resolves bounds-independent regions from `inputs` and measures the column inside `bounds`.
    public init(in bounds: CGSize, inputs: Inputs, timelineLanesHeight: CGFloat? = nil, extraTrayHeight: CGFloat = 0) {
        self.init(
            in: bounds,
            regions: Regions(inputs: inputs),
            timelineLanesHeight: timelineLanesHeight,
            extraTrayHeight: extraTrayHeight
        )
    }

    /// Measures heights and vertical offsets in a column of `bounds` for already-resolved `regions`.
    public init(in bounds: CGSize, regions: Regions, timelineLanesHeight: CGFloat? = nil, extraTrayHeight: CGFloat = 0) {
        self.regions = regions
        let resolvedCustomLanes: CGFloat? = if (regions.transport == .clip || regions.transport == .storyboard)
            && regions.showsLanes,
            let timelineLanesHeight,
            timelineLanesHeight.isFinite {
            max(0, timelineLanesHeight)
        } else {
            nil
        }
        let resolvedExtra: CGFloat = (extraTrayHeight.isFinite && extraTrayHeight > 0) ? extraTrayHeight : 0
        self.customLanesHeight = resolvedCustomLanes
        self.extraTrayHeight = resolvedExtra

        let resolvedVideoControlsHeight: CGFloat = switch regions.transport {
        case .none: 0
        case .clip, .storyboard, .composite, .recordReview:
            Self.transportHeight + (resolvedCustomLanes ?? regions.lanesHeight)
        }

        let usable = max(1, bounds.height - resolvedVideoControlsHeight - resolvedExtra - regions.controlsRowHeight)
        let reserve = regions.showsStyleCarousel ? Self.videoShelfHeight : 0
        let fixed = min(regions.usesMediaRow ? Self.mediaRowHeight : Self.mediaSelectorHeight, max(0, usable - reserve - 1))
        let strip: CGFloat
        if !regions.showsSelector {
            strip = 0
        } else if regions.preferences.selector == .grid {
            // A share of the whole column, not of the room left by the transport slot, so the grid's top edge
            // stays put between stills and clips and on Unify, as the strip's does.
            let share = max(Self.minimumGridSelectorHeight, CGFloat(regions.preferences.gridFraction) * bounds.height)
            strip = max(fixed, min(share, usable - reserve - Self.minimumCanvasHeightWithGrid))
        } else {
            strip = fixed
        }
        styleCarouselHeight = regions.showsStyleCarousel ? max(0, min(Self.videoShelfHeight, usable - strip - 1)) : 0
        canvasHeight = max(1, usable - strip - styleCarouselHeight)
        filmstripHeight = strip
    }

    /// The column for the user's layout preferences.
    ///
    /// - The selector takes no room when hidden, `mediaSelectorHeight` for the strip and rows (`mediaRowHeight` for the
    ///   strip while a clip is open, unless `fullStripForVideo`), and `gridFraction` of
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
        let normalized = preferences.normalized()
        let showsRail = mode.showsEditorChrome
        let showsLanes = transport.supportsLanes && normalized.lanes
        let selectorEligible = showsRail && hasFilmstrip
        let selectorRole: TraySelectorRole = switch transport {
        case .composite: .compositeSources
        case .recordReview: .recordAttachments
        case .storyboard: .storyboardMembership
        case .none, .clip: .choose
        }
        let regions = Regions(
            surface: transport == .storyboard ? .storyboard : (previewControls ? .stage : .page),
            mode: mode,
            preferences: normalized,
            selectorRole: selectorRole,
            transport: transport,
            controlsPlacement: Regions.controlsPlacement(showsStage: previewControls, transport: transport),
            effectiveLanes: normalized.lanes,
            showsLanes: showsLanes,
            momentsReady: transport == .clip && hasMoments,
            selectorEligible: selectorEligible,
            showsSelector: selectorEligible && normalized.selector != .hidden,
            showsStyleCarousel: showsRail && hasPhotoStyles && transport == .none
        )
        self.init(in: bounds, regions: regions)
    }

    /// The media selector's thumbnails fit on screen (`filmstripHeight > 0`). This is the measured-fit flag;
    /// `regions.showsSelector` holds the bounds-independent policy flag.
    public var showsSelector: Bool { filmstripHeight > 0 }
    /// Top of the transport's lanes/cue region below the transport row, when shown.
    public var lanesTop: CGFloat? { showsLanes ? transportTop + Self.transportHeight : nil }

    /// The picture placement rule, for callers that need it without measuring a column (the viewer and its
    /// overlays, and the CLI's `view render`). A layout made from the same facts reports the same anchor.
    ///
    /// - Bottom when the tray shows a region: the clip/composite/review lanes, or the media selector at
    ///   any size but Hidden.
    /// - Centred otherwise: lanes and selector both hidden (a bare transport row is not a region), no media,
    ///   a still with the selector hidden, and full-screen preview, which hides the selector and puts the picture
    ///   in the middle of the screen even while lanes show.
    ///
    /// The selector counts as shown from the preference rather than the measured height. They differ only in a
    /// column too short to give the canvas more than a point, where placement cannot be seen.
    public static func pictureAnchor(preferences: LayoutPreferences, transport: TrayTransport, mode: PreviewMode,
                                     hasFilmstrip: Bool, effectiveLanes: Bool? = nil) -> PictureAnchor {
        let normalized = preferences.normalized()
        let showsRail = mode.showsEditorChrome
        let lanesShown = effectiveLanes ?? normalized.lanes
        return Regions.resolvedPictureAnchor(
            showsRail: showsRail,
            showsLanes: transport.supportsLanes && lanesShown,
            showsSelector: showsRail && hasFilmstrip && normalized.selector != .hidden
        )
    }

    /// Resolves bounds-independent region eligibility, control placement, and picture anchor from `inputs`.
    public static func resolve(_ inputs: Inputs) -> Regions {
        Regions(inputs: inputs)
    }
}

extension PreviewLayout: Equatable, Sendable {}

extension PreviewLayout {
    /// Explicit workspace facts from which column regions, control placement, picture anchor, measured heights,
    /// and lane offsets are resolved.
    public struct Inputs: Equatable, Sendable {
        /// Canonical automation page name (`WorkspaceSurface.allPages`).
        public var page: String
        /// User layout preferences (normalized during resolution).
        public var preferences: LayoutPreferences
        /// Editor chrome vs full-screen preview.
        public var mode: PreviewMode
        /// Currently selected media kind (`.none`, `.still`, or `.video`).
        public var media: PreviewMediaKind
        /// Whether the library has media for the selector to represent (independent of active filters;
        /// on Unify in the app this includes shown bundled examples).
        public var hasLibraryMedia: Bool
        /// Whether the selected file has at least one non-dismissed stored moment.
        public var hasStoredMoments: Bool
        /// Whether the clip's source duration is loaded and positive. Defaults to `true` for callers without
        /// async asset loading (such as the CLI); the app supplies `sourceDurationTime.isNumeric && sourceDurationTime > .zero`.
        public var durationReady: Bool
        /// Active Record subtab when `page == "record"` (`.capture`, `.composite`, or `.stream`).
        public var recordSection: RecordSection?
        /// Active Capture session phase when `page == "record"` and `recordSection` is `.capture` (or `nil`).
        public var recordPhase: RecordPhaseKind?
        /// Optional explicit per-visit lanes override (`UX-020`). When `nil`, surfaces whose lanes start hidden
        /// (`settings`, `help`) resolve `effectiveLanes` to `false` without mutating `preferences.lanes`.
        public var lanesOverride: Bool?
        /// Optional temporary per-visit selector size override (Plan 115 Decision 2A): lets `Media` auto-reveal
        /// Strip/Grid while `preferences.selector == .hidden` without mutating the saved preference on other tabs.
        public var selectorOverride: SelectorSize?
        /// True while `Media › Cull` is active; suppresses `PhotoStyleCarousel` on stills (Plan 115).
        public var cullActive: Bool
        /// True while something else borrows the selector's place and needs its full height, such as Find Frames.
        public var needsFullStrip: Bool

        public init(page: String,
                    preferences: LayoutPreferences = .defaults,
                    mode: PreviewMode = .editor,
                    media: PreviewMediaKind = .none,
                    hasLibraryMedia: Bool = false,
                    hasStoredMoments: Bool = false,
                    durationReady: Bool = true,
                    recordSection: RecordSection? = nil,
                    recordPhase: RecordPhaseKind? = nil,
                    lanesOverride: Bool? = nil,
                    selectorOverride: SelectorSize? = nil,
                    cullActive: Bool = false,
                    needsFullStrip: Bool = false) {
            self.page = page
            self.preferences = preferences
            self.mode = mode
            self.media = media
            self.hasLibraryMedia = hasLibraryMedia
            self.hasStoredMoments = hasStoredMoments
            self.durationReady = durationReady
            self.recordSection = recordSection
            self.recordPhase = recordPhase
            self.lanesOverride = lanesOverride
            self.selectorOverride = selectorOverride
            self.cullActive = cullActive
            self.needsFullStrip = needsFullStrip
        }
    }

    /// Bounds-independent region eligibility, control placement, and picture anchor resolved from `Inputs`.
    public struct Regions: Equatable, Sendable {
        public let surface: WorkspaceSurface
        public let mode: PreviewMode
        public let preferences: LayoutPreferences
        public let selectorRole: TraySelectorRole
        public let transport: TrayTransport
        public let controlsPlacement: PreviewControlsPlacement

        /// Rail and status line show (true outside full-screen preview).
        public let showsRail: Bool
        /// Inspector shows (`showsRail && preferences.inspector`).
        public let showsInspector: Bool
        /// Tray transport slot is active (`transport != .none`).
        public let showsTransport: Bool
        /// Effective lanes preference for the active surface (`UX-020`), without mutating `preferences.lanes`.
        public let effectiveLanes: Bool
        /// Collapsible lanes/cue region shows below the transport row (`transport.supportsLanes && effectiveLanes`).
        public let showsLanes: Bool
        /// Collapsible lanes/cue region is hidden by preference or surface starting state (`transport.supportsLanes && !showsLanes`).
        public let lanesCollapsed: Bool
        /// Clip has ready moments (`media == .video && hasStoredMoments && durationReady`), independent of `lanes`
        /// preference and surface (used by moment navigation and lane eligibility).
        public let momentsReady: Bool
        /// Moments lane mounts inside the clip lanes stack (`showsLanes && momentsReady`).
        public let showsMomentsLane: Bool
        /// Selector is eligible in this mode (`showsRail && hasLibraryMedia`).
        public let selectorEligible: Bool
        /// Selector is hidden by preference while eligible (`selectorEligible && selector == .hidden`).
        public let selectorCollapsed: Bool
        /// Selector wants to show by policy (`selectorEligible && selector != .hidden`).
        /// Measured `PreviewLayout.showsSelector` (`filmstripHeight > 0`) matches this at all normal heights and
        /// only drops to false in a degenerate column too short to leave 1 pt for the canvas.
        public let showsSelector: Bool
        /// The strip shows as one slim row of small thumbnails (`mediaRowHeight`), because a clip with its transport
        /// and timeline is open and the person hasn't asked for the full strip. Photos, Cull, Find Frames, Reel,
        /// Composite and recordings keep the full strip.
        public let usesMediaRow: Bool
        /// The slim row is one of the selector's sizes here, whichever one is showing.
        public let offersMediaRow: Bool
        /// Media/Styles still style shelf wants to show (`showsRail && hasPhotoStyleShelf && media == .still && arrangement == .single && transport == .none`, `UX-020`).
        /// Measured `PreviewLayout.showsStyleCarousel` (`styleCarouselHeight > 0`) matches this at all normal heights.
        public let showsStyleCarousel: Bool
        /// Vertical anchor for a fitted picture shorter than the canvas (plan 57).
        public let pictureAnchor: PictureAnchor

        public var selector: SelectorSize { preferences.selector }
        /// Which side of the window holds the Inspector and outer navigation rail (`UX-134`).
        public var side: LayoutSide { preferences.side }
        /// Stored custom Inspector width preference (`nil` = automatic, `UX-288`).
        public var inspectorWidth: Double? { preferences.inspectorWidth }
        public var showsPreviewControls: Bool { controlsPlacement != .none }
        public var controlsRowHeight: CGFloat {
            controlsPlacement == .standaloneRow ? PreviewLayout.transportHeight : 0
        }
        public var momentsLaneHeight: CGFloat {
            showsMomentsLane ? PreviewLayout.momentLaneHeight : 0
        }
        /// Height of the transport's collapsible lanes/cue stack below the transport row (0 when hidden or unsupported).
        public var lanesHeight: CGFloat {
            guard showsLanes else { return 0 }
            switch transport {
            case .clip:
                return PreviewLayout.videoLaneHeight + PreviewLayout.audioLaneHeight + momentsLaneHeight
            case .storyboard:
                return PreviewLayout.unifyLanesHeight
            case .composite:
                return PreviewLayout.compositeLanesHeight
            case .recordReview:
                return PreviewLayout.reviewCueStripHeight
            case .none:
                return 0
            }
        }
        /// Height of the tray's transport slot (hidden lanes stay out of this height).
        public var videoControlsHeight: CGFloat {
            switch transport {
            case .none: 0
            case .clip, .storyboard, .composite, .recordReview: PreviewLayout.transportHeight + lanesHeight
            }
        }

        public init(inputs: Inputs) {
            var normalized = inputs.preferences.normalized()
            if let selectorOverride = inputs.selectorOverride {
                normalized.selector = selectorOverride
                normalized = normalized.normalized()
            }
            let surface = WorkspaceSurface.resolved(page: inputs.page)
            let transport = surface.transport(
                video: inputs.media == .video,
                page: inputs.page,
                recordSection: inputs.recordSection,
                recordPhase: inputs.recordPhase
            )
            let selectorRole = TraySelectorRole(page: inputs.page, recordSection: inputs.recordSection)
            let showsRail = inputs.mode.showsEditorChrome
            let effectiveLanes = WorkspaceSurface.effectiveLanes(
                for: inputs.page,
                storedLanes: normalized.lanes,
                lanesOverride: inputs.lanesOverride
            )
            let showsLanes = transport.supportsLanes && effectiveLanes
            let momentsReady = inputs.media == .video && inputs.hasStoredMoments && inputs.durationReady
            let selectorEligible = showsRail && inputs.hasLibraryMedia
            let showsSelector = selectorEligible && normalized.selector != .hidden
            let showsStyleCarousel = showsRail
                && WorkspaceSurface.hasPhotoStyleShelf(
                    page: inputs.page,
                    media: inputs.media,
                    arrangement: normalized.arrangement,
                    cullActive: inputs.cullActive
                )
                && transport == .none
            let controlsPlacement = Self.controlsPlacement(
                showsStage: surface.showsStage,
                page: inputs.page,
                transport: transport
            )
            self.init(surface: surface, mode: inputs.mode, preferences: normalized,
                      selectorRole: selectorRole, transport: transport,
                      controlsPlacement: controlsPlacement, effectiveLanes: effectiveLanes,
                      showsLanes: showsLanes,
                      momentsReady: momentsReady, selectorEligible: selectorEligible,
                      showsSelector: showsSelector, showsStyleCarousel: showsStyleCarousel,
                      keepsFullStrip: inputs.cullActive || inputs.needsFullStrip)
        }

        /// Internal memberwise init shared by `init(inputs:)` and legacy `PreviewLayout` initializers so there is
        /// only one measurement implementation.
        init(surface: WorkspaceSurface, mode: PreviewMode, preferences: LayoutPreferences,
             selectorRole: TraySelectorRole, transport: TrayTransport,
             controlsPlacement: PreviewControlsPlacement, effectiveLanes: Bool, showsLanes: Bool,
             momentsReady: Bool, selectorEligible: Bool, showsSelector: Bool, showsStyleCarousel: Bool,
             keepsFullStrip: Bool = false) {
            let showsRail = mode.showsEditorChrome
            self.surface = surface
            self.mode = mode
            self.preferences = preferences
            self.selectorRole = selectorRole
            self.transport = transport
            self.controlsPlacement = controlsPlacement
            self.showsRail = showsRail
            self.showsInspector = showsRail && preferences.inspector
            self.showsTransport = transport != .none
            self.effectiveLanes = effectiveLanes
            self.showsLanes = showsLanes
            self.lanesCollapsed = transport.supportsLanes && !showsLanes
            self.momentsReady = momentsReady
            self.showsMomentsLane = (transport == .clip) && showsLanes && momentsReady
            self.selectorEligible = selectorEligible
            self.selectorCollapsed = selectorEligible && preferences.selector == .hidden
            self.showsSelector = showsSelector
            let offersMediaRow = selectorEligible && transport == .clip && !keepsFullStrip
            self.offersMediaRow = offersMediaRow
            self.usesMediaRow = showsSelector && offersMediaRow && preferences.selector == .strip
                && !preferences.fullStripForVideo
            self.showsStyleCarousel = showsStyleCarousel
            self.pictureAnchor = Self.resolvedPictureAnchor(showsRail: showsRail, showsLanes: showsLanes,
                                                            showsSelector: showsSelector)
        }

        static func controlsPlacement(
            showsStage: Bool,
            page: String? = nil,
            transport: TrayTransport
        ) -> PreviewControlsPlacement {
            guard showsStage,
                  page != "record",
                  transport != .storyboard,
                  transport != .composite,
                  transport != .recordReview else {
                return .none
            }
            return transport == .clip ? .clipTransport : .standaloneRow
        }

        static func resolvedPictureAnchor(showsRail: Bool, showsLanes: Bool, showsSelector: Bool) -> PictureAnchor {
            // Plan 129/130 (DESIGN-GUIDE §5.4): always optically centre the media in the viewport.
            let _ = (showsRail, showsLanes, showsSelector)
            return .center
        }

        /// Effective Inspector width in a window of `windowWidth`, applying clamping and small-window automatic fallback (`UX-288`).
        public func effectiveInspectorWidth(in windowWidth: CGFloat) -> CGFloat {
            preferences.effectiveInspectorWidth(in: windowWidth)
        }

        /// Left-hand column width inside a window content area that also holds the optional inspector and its
        /// divider. Used by the app; the CLI treats `--width` as the column width directly.
        public func columnWidth(in availableWidth: CGFloat, inspectorWidth: CGFloat,
                                dividerWidth: CGFloat = 1) -> CGFloat {
            max(1, availableWidth - (showsInspector ? inspectorWidth + dividerWidth : 0))
        }

        /// Measures heights and vertical offsets in a column of `bounds`.
        public func measured(
            in bounds: CGSize,
            timelineLanesHeight: CGFloat? = nil,
            extraTrayHeight: CGFloat = 0
        ) -> PreviewLayout {
            PreviewLayout(
                in: bounds,
                regions: self,
                timelineLanesHeight: timelineLanesHeight,
                extraTrayHeight: extraTrayHeight
            )
        }
    }
}

/// Where a fitted picture sits vertically in a view taller than it. Horizontal placement is always centred, and a
/// picture zoomed past the view is centred and panned whatever the anchor.
public enum PictureAnchor: String, Codable, CaseIterable, Sendable {
    /// On the view's bottom edge, against the transport or preview controls row below the canvas.
    case bottom
    /// In the middle of the view.
    case center
}

/// The one aspect fit for the preview's picture: the viewer's viewport (`GradeEngine.viewportTransform`), the crop,
/// brush, text and Retouch overlays, the CLI's `view render`, and (through `deliveryFrame`) the Export frame.
///
/// Coordinates: `extent` is in picture units (pixels of the graded image, wherever its origin is). `PictureFit`
/// snaps fitted frames to whole device pixels in `size` (raster dimensions floored to integers `>= 1`), with a
/// lower-left origin (y up) as Core Image and the Metal drawable use. `flippedFrame` is the same frame with a
/// top-left origin. Point-space callers project a device-pixel fit into logical points via `projected(to:)`.
public struct PictureFit: Equatable, Sendable {
    /// A device-pixel `PictureFit` projected into logical view points (`bounds / drawableSize`).
    public struct Projected: Equatable, Sendable {
        public let viewSize: CGSize
        public let frame: CGRect
        public let flippedFrame: CGRect
        public let transform: CGAffineTransform
    }

    /// The picture's extent the fit was made for.
    public let extent: CGRect
    /// The floored integer raster size the picture is fitted into.
    public let viewSize: CGSize
    /// Nominal isotropic view pixels per picture unit, zoom included.
    public let scale: CGFloat
    /// Exact horizontal scale (`frame.width / extent.width`) from the pixel-snapped frame.
    public var scaleX: CGFloat { transform.a }
    /// Exact vertical scale (`frame.height / extent.height`) from the pixel-snapped frame.
    public var scaleY: CGFloat { transform.d }
    /// Picture units to device pixels, y up: the scaled extent's corner lands on `frame`'s, wherever the extent's
    /// origin is.
    public let transform: CGAffineTransform
    /// Where the extent lands in device pixels, y up (always exact integers). Part of it is outside the view when
    /// zoomed past it.
    public let frame: CGRect

    /// - Parameters:
    ///   - zoom: 1 fits the whole extent; larger values magnify about the centre.
    ///   - pan: Offset in device pixels, clamped so a zoomed picture still covers the view. No effect at a fit.
    ///   - anchor: Vertical placement of a picture shorter than the view.
    /// - Returns: nil for an empty, null, infinite, sub-pixel or non-finite extent or view, or an unusable zoom.
    public init?(extent: CGRect, in size: CGSize, zoom: Double, pan: CGSize, anchor: PictureAnchor) {
        guard !extent.isNull, !extent.isInfinite,
              extent.minX.isFinite, extent.minY.isFinite,
              extent.width.isFinite, extent.height.isFinite,
              extent.width > 0, extent.height > 0,
              size.width.isFinite, size.height.isFinite,
              size.width > 0, size.height > 0,
              zoom.isFinite, zoom > 0 else { return nil }
        let raster = CGSize(width: size.width.rounded(.down), height: size.height.rounded(.down))
        guard raster.width >= 1, raster.height >= 1 else { return nil }
        let widthScale = raster.width / extent.width
        let heightScale = raster.height / extent.height
        guard widthScale.isFinite, heightScale.isFinite else { return nil }
        let fit = min(widthScale, heightScale) * zoom
        guard fit.isFinite, fit > 0 else { return nil }
        let fitted: CGSize
        if zoom == 1 {
            if widthScale <= heightScale {
                fitted = CGSize(width: raster.width,
                                height: min(raster.height, max(1, (extent.height * widthScale).rounded())))
            } else {
                fitted = CGSize(width: min(raster.width, max(1, (extent.width * heightScale).rounded())),
                                height: raster.height)
            }
        } else {
            fitted = CGSize(width: max(1, (extent.width * fit).rounded()),
                            height: max(1, (extent.height * fit).rounded()))
        }
        guard fitted.width.isFinite, fitted.height.isFinite else { return nil }
        let safePanX = pan.width.isFinite ? pan.width : 0
        let safePanY = pan.height.isFinite ? pan.height : 0
        let x: CGFloat
        if fitted.width <= raster.width {
            x = ((raster.width - fitted.width) / 2).rounded(.down)
        } else {
            let rawX = (raster.width - fitted.width) / 2 + safePanX
            x = min(0, max(raster.width - fitted.width, rawX.rounded()))
        }
        let y: CGFloat
        if fitted.height <= raster.height {
            y = anchor == .bottom ? 0 : ((raster.height - fitted.height) / 2).rounded(.down)
        } else {
            let rawY = (raster.height - fitted.height) / 2 + safePanY
            y = min(0, max(raster.height - fitted.height, rawY.rounded()))
        }
        guard x.isFinite, y.isFinite else { return nil }
        let frame = CGRect(x: x, y: y, width: fitted.width, height: fitted.height)
        let scaleX = frame.width / extent.width
        let scaleY = frame.height / extent.height
        guard scaleX.isFinite, scaleY.isFinite, scaleX > 0, scaleY > 0 else { return nil }
        let transform = CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
                                          tx: frame.minX - extent.minX * scaleX,
                                          ty: frame.minY - extent.minY * scaleY)
        guard transform.tx.isFinite, transform.ty.isFinite else { return nil }
        self.extent = extent
        viewSize = raster
        scale = fit
        self.transform = transform
        self.frame = frame
    }

    /// `frame` with a top-left origin.
    public var flippedFrame: CGRect { Self.flipped(frame, height: viewSize.height) }

    /// Projects this device-pixel fit into logical points of `pointSize` using the exact
    /// `pointSize / viewSize` ratios (`bounds / drawableSize`), matching Metal's texture presentation.
    public func projected(to pointSize: CGSize) -> Projected? {
        guard pointSize.width.isFinite, pointSize.height.isFinite,
              pointSize.width > 0, pointSize.height > 0 else { return nil }
        let sx = pointSize.width / viewSize.width
        let sy = pointSize.height / viewSize.height
        let pFrame = CGRect(x: frame.minX * sx, y: frame.minY * sy,
                            width: frame.width * sx, height: frame.height * sy)
        let pFlipped = Self.flipped(pFrame, height: pointSize.height)
        let pTransform = transform.concatenating(CGAffineTransform(scaleX: sx, y: sy))
        return Projected(viewSize: pointSize, frame: pFrame, flippedFrame: pFlipped, transform: pTransform)
    }

    /// Where a box of `fitted` size goes in `size`, y up, before any pan: centred across; vertically by `anchor`
    /// while it is shorter than the view, and centred once it is as tall or taller. Snapped to whole pixels.
    public static func origin(of fitted: CGSize, in size: CGSize, anchor: PictureAnchor) -> CGPoint {
        let slackY = size.height - fitted.height
        let y: CGFloat = switch anchor {
        case .bottom: slackY > 0 ? 0 : (slackY / 2).rounded(.down)
        case .center: (slackY / 2).rounded(.down)
        }
        return CGPoint(x: ((size.width - fitted.width) / 2).rounded(.down), y: y)
    }

    /// The Export frame: the delivery's `width` × `height` aspect at its largest in `size` (zoom 1, no pan), placed
    /// by `anchor`, y up, snapped to whole device pixels. Nil for an empty delivery or view.
    public static func deliveryFrame(width: Int, height: Int, in size: CGSize, anchor: PictureAnchor) -> CGRect? {
        guard width > 0, height > 0 else { return nil }
        return PictureFit(extent: CGRect(x: 0, y: 0, width: width, height: height), in: size,
                          zoom: 1, pan: .zero, anchor: anchor)?.frame
    }

    /// Converts a rect between lower-left and top-left origins in a view `height` tall. It is its own inverse.
    public static func flipped(_ rect: CGRect, height: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Converts a point between lower-left and top-left origins in a view `height` tall. It is its own inverse.
    public static func flipped(_ point: CGPoint, height: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: height - point.y)
    }
}
