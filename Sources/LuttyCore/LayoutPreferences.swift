import CoreGraphics
import Foundation

/// How much of the left-hand column the tray's media selector takes.
public enum SelectorSize: String, Codable, CaseIterable, Sendable {
    /// Not shown: the tray gives its height to the preview. The window's status line offers Show Media while it is
    /// hidden (`PreviewLayout.selectorCollapsed`).
    case hidden
    /// One row of thumbnails (the former `PreviewGallery.filmstrip`).
    case strip
    /// Two compact rows (the former `PreviewGallery.grid`). Same height as the strip.
    case rows
    /// A vertical grid that takes `LayoutPreferences.gridFraction` of the column.
    case grid

    /// The selector size the legacy gallery setting stands for: filmstrip is a strip, grid is two rows.
    public init(gallery: PreviewGallery) {
        self = gallery == .grid ? .rows : .strip
    }

    /// The legacy gallery this size corresponds to, for the strip and rows only.
    public var gallery: PreviewGallery? {
        switch self {
        case .strip: .filmstrip
        case .rows: .grid
        case .hidden, .grid: nil
        }
    }

    /// Thumbnail rows: none when collapsed, one or two for the strip and rows. `nil` for the grid, whose rows fill
    /// its height and scroll.
    public var rowCount: Int? {
        switch self {
        case .hidden: 0
        case .strip: 1
        case .rows: 2
        case .grid: nil
        }
    }

    /// Thumbnail scale relative to the strip's thumbnails.
    public var thumbnailScale: CGFloat {
        switch self {
        case .hidden: 0
        case .strip, .grid: 1
        case .rows: 0.5
        }
    }

    /// Whether the selector has a fixed height (`PreviewLayout.mediaSelectorHeight`).
    public var hasFixedHeight: Bool { self == .strip || self == .rows }

    /// Selector sizes offered in the app UI (`UX-037`: `rows` is retired in the UI and migrates to `strip`).
    public static let appCases: [SelectorSize] = [.hidden, .strip, .grid]

    /// Migrates retired app UI sizes (`.rows` → `.strip`) while keeping `.rows` decodable for CLI/JSON compatibility (`UX-037`).
    public var resolvedAppSize: SelectorSize {
        self == .rows ? .strip : self
    }
}

/// What the shared preview shows: the current file, or a page of the selection.
public enum PreviewArrangement: String, Codable, CaseIterable, Sendable {
    case single, multi
}

/// Which side of the window holds the Inspector and outer navigation rail (`UX-134`).
///
/// - `.right` (default): `[ Preview + Tray ] | [ Inspector ] | [ Rail ]`
/// - `.left`: `[ Rail ] | [ Inspector ] | [ Preview + Tray ]`
public enum LayoutSide: String, Codable, CaseIterable, Sendable {
    case right, left
}

/// The nine points a preview overlay snaps to.
public enum OverlayAnchor: String, Codable, CaseIterable, Sendable {
    case topLeading, top, topTrailing
    case leading, center, trailing
    case bottomLeading, bottom, bottomTrailing

    /// The anchor as a unit point with the origin at the top left and Y pointing down (SwiftUI's `UnitPoint`).
    public var unitPoint: CGPoint {
        let index = Self.allCases.firstIndex(of: self)!
        return CGPoint(x: CGFloat(index % 3) / 2, y: CGFloat(index / 3) / 2)
    }

    /// The anchor's position in an area of `size`, from its top-left corner.
    public func point(in size: CGSize) -> CGPoint {
        CGPoint(x: unitPoint.x * size.width, y: unitPoint.y * size.height)
    }

}

/// Preview chrome that the user can move and hide. Text overlays and crop handles are edits, not these.
///
/// The preview's controls (Single | Multi, Enhance, Clean Up, Expand Preview and Full Screen) are not an overlay:
/// they sit in a row below the preview (`PreviewLayout.showsPreviewControls`). Preferences saved while they were the
/// `controls` overlay still decode; that key is ignored.
public enum PreviewOverlay: String, Codable, CaseIterable, Sendable {
    /// The current file's name, size, time code and style.
    case info

    public var defaultPlacement: PreviewOverlayPlacement {
        switch self {
        case .info: PreviewOverlayPlacement(anchor: .bottomLeading, hidden: true)
        }
    }
}

/// Where one overlay sits. A `locked` key from older preferences is ignored: overlays move only when asked, from
/// their context menu, Settings or the CLI, so there is nothing to lock.
public struct PreviewOverlayPlacement: Codable, Equatable, Sendable {
    public var anchor: OverlayAnchor
    public var hidden: Bool

    public init(anchor: OverlayAnchor, hidden: Bool = false) {
        self.anchor = anchor
        self.hidden = hidden
    }
}

/// The user's arrangement of the workspace: selector size, lanes, inspector, preview arrangement and overlays.
///
/// Layout is a setting, not an edit. It is not undoable, not recorded by Automation and not part of a
/// workspace's edits. Decoding is tolerant: a missing or invalid key takes its default, so old and hand-edited
/// preferences always load.
public struct LayoutPreferences: Codable, Equatable, Sendable {
    public static let gridFractionRange: ClosedRange<Double> = 0.2...0.8
    public static let defaultGridFraction = 0.45
    public static let multiPerPageChoices = [2, 4, 6, 9]
    public static let defaultMultiPerPage = 4
    /// Allowed draggable Inspector width range in points (`UX-288`).
    public static let inspectorWidthRange: ClosedRange<Double> = 300...520
    /// Narrow-window automatic Inspector width and first drag detent (`UX-288`, `IDEAS #6`).
    public static let automaticInspectorMinWidth: Double = 368
    /// Wide-window automatic Inspector width and second drag detent (`UX-288`, `IDEAS #6`).
    public static let automaticInspectorMaxWidth: Double = 396
    /// Light snap detents when dragging the Inspector divider (`UX-288`, `IDEAS #6`).
    public static let inspectorWidthDetents: [Double] = [368, 396]
    /// Default snap tolerance around each Inspector width detent in points (`UX-288`).
    public static let inspectorWidthDetentTolerance: Double = 6
    /// Minimum window width reserved for the preview column, rail, and dividers (`480 pt`),
    /// matching `LuttyTheme.inspectorWidth(windowWidth:) = min(396, max(368, windowWidth - 480))`.
    public static let minimumWindowNonInspectorWidth: Double = 480
    public static let defaultOverlays = Dictionary(uniqueKeysWithValues: PreviewOverlay.allCases.map {
        ($0, $0.defaultPlacement)
    })
    public static let defaults = LayoutPreferences()

    public var selector: SelectorSize
    /// The grid selector's share of the column, 0.2–0.8.
    public var gridFraction: Double
    /// Show the clip's moments, video and audio lanes below the transport row. While they are hidden the status line
    /// offers Show Timeline (`PreviewLayout.lanesCollapsed`).
    public var lanes: Bool
    /// Show the inspector. The rail always shows. Expand Preview, below the preview, turns it off and on.
    public var inspector: Bool
    public var arrangement: PreviewArrangement
    /// Cells per Multi page: 2, 4, 6 or 9.
    public var multiPerPage: Int
    /// Presentation mode when Multi preview is active: Compare or 3-column Profile Grid (plan 86).
    public var multiStyle: MultiPreviewStyle
    /// Tile crop aspect ratio in Profile Grid mode (plan 86).
    public var profileGridAspect: ProfileGridAspect
    /// Placement for each preview overlay. Encoded as an object keyed by the overlay's name.
    public var overlays: [PreviewOverlay: PreviewOverlayPlacement]
    /// Active view-only safe-zone framing guide (plan 84).
    public var safeZoneGuide: SafeZoneGuide
    /// Whether the Instagram Reel guide also draws the centred 3:4 profile-grid crop frame.
    public var showReelGridCrop: Bool
    /// Which side of the window holds the Inspector and outer navigation rail (`UX-134`).
    public var side: LayoutSide
    /// Custom dragged Inspector width in points (`300...520`), or `nil` for automatic sizing (`UX-288`).
    public var inspectorWidth: Double?

    public init(selector: SelectorSize = .strip, gridFraction: Double = Self.defaultGridFraction,
                lanes: Bool = true, inspector: Bool = true, arrangement: PreviewArrangement = .single,
                multiPerPage: Int = Self.defaultMultiPerPage,
                multiStyle: MultiPreviewStyle = .compare,
                profileGridAspect: ProfileGridAspect = .threeByFour,
                overlays: [PreviewOverlay: PreviewOverlayPlacement] = Self.defaultOverlays,
                safeZoneGuide: SafeZoneGuide = .off,
                showReelGridCrop: Bool = true,
                side: LayoutSide = .right,
                inspectorWidth: Double? = nil) {
        self.selector = selector
        self.gridFraction = gridFraction
        self.lanes = lanes
        self.inspector = inspector
        self.arrangement = arrangement
        self.multiPerPage = multiPerPage
        self.multiStyle = multiStyle
        self.profileGridAspect = profileGridAspect
        self.overlays = overlays
        self.safeZoneGuide = safeZoneGuide
        self.showReelGridCrop = showReelGridCrop
        self.side = side
        self.inspectorWidth = inspectorWidth
    }

    /// The defaults with the selector the legacy gallery setting stands for.
    public init(gallery: PreviewGallery?) {
        self.init(selector: gallery.map(SelectorSize.init(gallery:)) ?? .strip)
    }

    public func placement(for overlay: PreviewOverlay) -> PreviewOverlayPlacement {
        overlays[overlay] ?? overlay.defaultPlacement
    }

    public mutating func setPlacement(_ placement: PreviewOverlayPlacement, for overlay: PreviewOverlay) {
        overlays[overlay] = placement
    }

    /// Clamps the grid fraction and Inspector width, snaps the cells per page to an allowed count and fills in missing overlays.
    public func normalized() -> LayoutPreferences {
        var result = self
        result.gridFraction = Self.clampedGridFraction(gridFraction)
        result.multiPerPage = Self.allowedMultiPerPage(multiPerPage)
        result.inspectorWidth = inspectorWidth.flatMap(Self.clampedInspectorWidth)
        for overlay in PreviewOverlay.allCases where result.overlays[overlay] == nil {
            result.overlays[overlay] = overlay.defaultPlacement
        }
        return result
    }

    /// Normalises preferences for the app UI (`UX-037`): applies `normalized()` and migrates retired `.rows` to `.strip`
    /// while leaving `Codable` / CLI `.rows` round-trip compatibility intact.
    public func appNormalized() -> LayoutPreferences {
        var result = normalized()
        result.selector = result.selector.resolvedAppSize
        return result
    }

    public static func clampedGridFraction(_ value: Double) -> Double {
        value.isFinite ? min(gridFractionRange.upperBound, max(gridFractionRange.lowerBound, value)) : defaultGridFraction
    }

    /// Clamps a finite custom Inspector width to `inspectorWidthRange` (`300...520`), or returns `nil` for non-finite values (`UX-288`).
    public static func clampedInspectorWidth(_ value: Double) -> Double? {
        guard value.isFinite else { return nil }
        return min(inspectorWidthRange.upperBound, max(inspectorWidthRange.lowerBound, value))
    }

    /// Clamps `value` to `inspectorWidthRange` (`300...520`) and snaps to the nearest detent in
    /// `inspectorWidthDetents` (`368`, `396`) when within `tolerance` points (`UX-288`, `IDEAS #6`).
    /// Returns `nil` for non-finite inputs.
    public static func snappedInspectorWidth(
        _ value: Double,
        tolerance: Double = inspectorWidthDetentTolerance
    ) -> Double? {
        guard let clamped = clampedInspectorWidth(value) else { return nil }
        let safeTolerance = (tolerance.isFinite && tolerance >= 0) ? tolerance : 0
        if safeTolerance > 0,
           let nearest = inspectorWidthDetents.min(by: { abs($0 - clamped) < abs($1 - clamped) }),
           abs(nearest - clamped) <= safeTolerance {
            return nearest
        }
        return clamped
    }

    /// Automatic Inspector width for `windowWidth`, scaling between `368` and `396` pt while reserving
    /// `minimumWindowNonInspectorWidth` (`480 pt`) for the preview column, rail, and dividers (`UX-288`, `IDEAS #6`).
    public static func automaticInspectorWidth(windowWidth: CGFloat) -> CGFloat {
        guard windowWidth.isFinite else { return CGFloat(automaticInspectorMinWidth) }
        return min(
            CGFloat(automaticInspectorMaxWidth),
            max(CGFloat(automaticInspectorMinWidth), windowWidth - CGFloat(minimumWindowNonInspectorWidth))
        )
    }

    /// Effective Inspector width in `windowWidth` from an optional custom width (`UX-288`).
    ///
    /// Returns `automaticInspectorWidth(windowWidth:)` when `customWidth` is `nil`/non-finite or when the
    /// clamped custom width would leave less than `minimumWindowNonInspectorWidth` (`480 pt`) for the preview
    /// column, rail, and dividers — preserving the stored preference for when the window widens again.
    public static func effectiveInspectorWidth(
        for windowWidth: CGFloat,
        customWidth: Double?
    ) -> CGFloat {
        let automatic = automaticInspectorWidth(windowWidth: windowWidth)
        guard let customWidth, let clamped = clampedInspectorWidth(customWidth) else {
            return automatic
        }
        guard windowWidth.isFinite,
              Double(windowWidth) - clamped >= minimumWindowNonInspectorWidth else {
            return automatic
        }
        return CGFloat(clamped)
    }

    /// Effective Inspector width for this layout inside `windowWidth` (`UX-288`).
    public func effectiveInspectorWidth(in windowWidth: CGFloat) -> CGFloat {
        Self.effectiveInspectorWidth(for: windowWidth, customWidth: inspectorWidth)
    }

    /// The allowed cells-per-page count nearest `value` (ties go to the smaller page).
    public static func allowedMultiPerPage(_ value: Int) -> Int {
        multiPerPageChoices.min { abs($0 - value) < abs($1 - value) } ?? defaultMultiPerPage
    }

    private enum CodingKeys: String, CodingKey {
        case selector, gridFraction, lanes, inspector, arrangement, multiPerPage, multiStyle, profileGridAspect, overlays
        case safeZoneGuide, showReelGridCrop, side, inspectorWidth
    }

    private struct NameKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private enum PlacementKeys: String, CodingKey {
        case anchor, hidden
    }

    public init(from decoder: Decoder) throws {
        self.init()
        guard let container = try? decoder.container(keyedBy: CodingKeys.self) else { return }
        if let value = try? container.decodeIfPresent(SelectorSize.self, forKey: .selector) { selector = value }
        if let value = try? container.decodeIfPresent(Double.self, forKey: .gridFraction) {
            gridFraction = Self.clampedGridFraction(value)
        }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: .lanes) { lanes = value }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: .inspector) { inspector = value }
        if let value = try? container.decodeIfPresent(PreviewArrangement.self, forKey: .arrangement) { arrangement = value }
        if let value = try? container.decodeIfPresent(Int.self, forKey: .multiPerPage),
           Self.multiPerPageChoices.contains(value) {
            multiPerPage = value
        }
        if let value = try? container.decodeIfPresent(MultiPreviewStyle.self, forKey: .multiStyle) {
            multiStyle = value
        }
        if let value = try? container.decodeIfPresent(ProfileGridAspect.self, forKey: .profileGridAspect) {
            profileGridAspect = value
        }
        if let entries = try? container.nestedContainer(keyedBy: NameKey.self, forKey: .overlays) {
            for overlay in PreviewOverlay.allCases {
                guard let fields = try? entries.nestedContainer(keyedBy: PlacementKeys.self,
                                                                forKey: NameKey(stringValue: overlay.rawValue)) else {
                    continue
                }
                var placement = overlay.defaultPlacement
                if let anchor = try? fields.decodeIfPresent(OverlayAnchor.self, forKey: .anchor) { placement.anchor = anchor }
                if let hidden = try? fields.decodeIfPresent(Bool.self, forKey: .hidden) { placement.hidden = hidden }
                overlays[overlay] = placement
            }
        }
        if let value = try? container.decodeIfPresent(SafeZoneGuide.self, forKey: .safeZoneGuide) {
            safeZoneGuide = value
        }
        if let value = try? container.decodeIfPresent(Bool.self, forKey: .showReelGridCrop) {
            showReelGridCrop = value
        }
        if let value = try? container.decodeIfPresent(LayoutSide.self, forKey: .side) {
            side = value
        }
        if let value = try? container.decodeIfPresent(Double.self, forKey: .inspectorWidth) {
            inspectorWidth = Self.clampedInspectorWidth(value)
        }
    }

    public func encode(to encoder: Encoder) throws {
        let value = normalized()
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(value.selector, forKey: .selector)
        try container.encode(value.gridFraction, forKey: .gridFraction)
        try container.encode(value.lanes, forKey: .lanes)
        try container.encode(value.inspector, forKey: .inspector)
        try container.encode(value.arrangement, forKey: .arrangement)
        try container.encode(value.multiPerPage, forKey: .multiPerPage)
        try container.encode(value.multiStyle, forKey: .multiStyle)
        try container.encode(value.profileGridAspect, forKey: .profileGridAspect)
        var entries = container.nestedContainer(keyedBy: NameKey.self, forKey: .overlays)
        for overlay in PreviewOverlay.allCases {
            try entries.encode(value.placement(for: overlay), forKey: NameKey(stringValue: overlay.rawValue))
        }
        try container.encode(value.safeZoneGuide, forKey: .safeZoneGuide)
        try container.encode(value.showReelGridCrop, forKey: .showReelGridCrop)
        try container.encode(value.side, forKey: .side)
        try container.encodeIfPresent(value.inspectorWidth, forKey: .inspectorWidth)
    }
}

/// A region the person hides and shows. Raw values match LayoutPreferences' coding keys.
public enum LayoutRegion: String, CaseIterable, Sendable {
    case selector, lanes, inspector
}

extension LayoutPreferences {
    public static let gridFractionStep = 0.05

    public func isShown(_ region: LayoutRegion) -> Bool {
        switch region {
        case .selector: selector != .hidden
        case .lanes: lanes
        case .inspector: inspector
        }
    }

    public mutating func setShown(_ shown: Bool, _ region: LayoutRegion) {
        switch region {
        case .selector:
            if shown {
                if selector == .hidden { selector = .strip }
            } else {
                selector = .hidden
            }
        case .lanes: lanes = shown
        case .inspector: inspector = shown
        }
    }

    public mutating func toggle(_ region: LayoutRegion) {
        switch region {
        case .selector: selector = selector.toggledVisibility
        case .lanes: lanes.toggle()
        case .inspector: inspector.toggle()
        }
    }

    public mutating func setSelector(_ size: SelectorSize) {
        selector = size
    }

    public mutating func cycleSelector() {
        selector = selector.cycled
    }

    public mutating func setGridFraction(_ value: Double) {
        gridFraction = Self.clampedGridFraction(value)
    }

    /// The clamped grid fraction for a target selector height in a column, matching the grid drag rules.
    public static func gridFraction(forHeight height: CGFloat, columnHeight: CGFloat,
                                    maximumHeight: CGFloat) -> Double? {
        guard columnHeight > 0, height.isFinite, columnHeight.isFinite, maximumHeight.isFinite else { return nil }
        let ceiling = max(PreviewLayout.minimumGridSelectorHeight, maximumHeight)
        let clamped = min(ceiling, max(PreviewLayout.minimumGridSelectorHeight, height))
        return clampedGridFraction(Double(clamped / columnHeight))
    }

    public mutating func setGridHeight(_ height: CGFloat, columnHeight: CGFloat, maximumHeight: CGFloat) {
        guard let fraction = Self.gridFraction(forHeight: height, columnHeight: columnHeight,
                                               maximumHeight: maximumHeight),
              abs(fraction - gridFraction) > 0.001 else { return }
        gridFraction = fraction
    }

    /// Steps the grid height from `displayedHeight` by `steps` increments of `gridFractionStep` of the column.
    /// Leaves `gridFraction` unchanged when `steps` is zero, when the change is within the 0.001 threshold, or when
    /// clamping would move `gridFraction` against the requested direction.
    public mutating func stepGridHeight(by steps: Int, from displayedHeight: CGFloat,
                                        columnHeight: CGFloat, maximumHeight: CGFloat) {
        guard steps != 0 else { return }
        let targetHeight = displayedHeight + CGFloat(steps) * CGFloat(Self.gridFractionStep) * columnHeight
        guard let candidate = Self.gridFraction(forHeight: targetHeight, columnHeight: columnHeight,
                                                maximumHeight: maximumHeight),
              abs(candidate - gridFraction) > 0.001 else { return }
        let movesInDirection = (steps > 0 && candidate > gridFraction) || (steps < 0 && candidate < gridFraction)
        guard movesInDirection else { return }
        gridFraction = candidate
    }

    public mutating func setArrangement(_ arrangement: PreviewArrangement) {
        self.arrangement = arrangement
    }

    public mutating func setMultiPerPage(_ value: Int) {
        multiPerPage = Self.allowedMultiPerPage(value)
    }

    public mutating func setMultiStyle(_ style: MultiPreviewStyle) {
        multiStyle = style
    }

    public mutating func toggleProfileGrid() {
        multiStyle = multiStyle == .profileGrid ? .compare : .profileGrid
    }

    public mutating func setProfileGridAspect(_ aspect: ProfileGridAspect) {
        profileGridAspect = aspect
    }

    public mutating func moveOverlay(_ overlay: PreviewOverlay, to anchor: OverlayAnchor) {
        var current = placement(for: overlay)
        current.anchor = anchor
        setPlacement(current, for: overlay)
    }

    public mutating func setOverlayHidden(_ hidden: Bool, for overlay: PreviewOverlay) {
        var current = placement(for: overlay)
        current.hidden = hidden
        setPlacement(current, for: overlay)
    }

    public mutating func resetOverlayPosition(_ overlay: PreviewOverlay) {
        moveOverlay(overlay, to: overlay.defaultPlacement.anchor)
    }

    public mutating func resetOverlayPositions() {
        for overlay in PreviewOverlay.allCases {
            resetOverlayPosition(overlay)
        }
    }

    public mutating func setSafeZoneGuide(_ guide: SafeZoneGuide) {
        safeZoneGuide = guide
    }

    public mutating func setShowReelGridCrop(_ show: Bool) {
        showReelGridCrop = show
    }

    public mutating func cycleSafeZoneGuide() {
        safeZoneGuide = safeZoneGuide.cycled
    }

    public mutating func setSide(_ side: LayoutSide) {
        self.side = side
    }

    /// Sets a custom Inspector width (clamped to `inspectorWidthRange`), or `nil` for automatic sizing (`UX-288`).
    public mutating func setInspectorWidth(_ width: Double?) {
        inspectorWidth = width.flatMap(Self.clampedInspectorWidth)
    }

    public mutating func reset() {
        self = .defaults
    }
}
