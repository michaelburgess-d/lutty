import CoreGraphics
import Foundation

/// How much of the left-hand column the tray's media selector takes.
public enum SelectorSize: String, Codable, CaseIterable, Sendable {
    /// No selector. The preview's controls overlay offers Show Media instead.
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

    /// Thumbnail rows: none when hidden, one or two for the strip and rows. `nil` for the grid, whose rows fill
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
}

/// What the shared preview shows: the current file, or a page of the selection.
public enum PreviewArrangement: String, Codable, CaseIterable, Sendable {
    case single, multi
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

    /// The anchor nearest to `point` in an area of `size` (top-left origin, Y down). Points outside the area snap
    /// to its nearest edge or corner, and an empty area snaps to the centre.
    public static func nearest(to point: CGPoint, in size: CGSize) -> OverlayAnchor {
        func step(_ value: CGFloat, _ length: CGFloat) -> Int {
            guard length > 0, value.isFinite else { return 1 }
            let unit = min(1, max(0, value / length))
            return unit < 0.25 ? 0 : (unit <= 0.75 ? 1 : 2)
        }
        return allCases[step(point.y, size.height) * 3 + step(point.x, size.width)]
    }
}

/// Preview chrome that the user can move, lock and hide. Text overlays and crop handles are edits, not these.
public enum PreviewOverlay: String, Codable, CaseIterable, Sendable {
    /// Clean Up, Full Screen, Single | Multi, Multi paging and Show Media.
    case controls
    /// The current file's name, size, time code and style.
    case info

    public var defaultPlacement: PreviewOverlayPlacement {
        switch self {
        case .controls: PreviewOverlayPlacement(anchor: .topTrailing)
        case .info: PreviewOverlayPlacement(anchor: .bottomLeading, hidden: true)
        }
    }
}

public struct PreviewOverlayPlacement: Codable, Equatable, Sendable {
    public var anchor: OverlayAnchor
    public var hidden: Bool
    /// A locked overlay cannot be dragged.
    public var locked: Bool

    public init(anchor: OverlayAnchor, hidden: Bool = false, locked: Bool = false) {
        self.anchor = anchor
        self.hidden = hidden
        self.locked = locked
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
    public static let defaultOverlays = Dictionary(uniqueKeysWithValues: PreviewOverlay.allCases.map {
        ($0, $0.defaultPlacement)
    })
    public static let defaults = LayoutPreferences()

    public var selector: SelectorSize
    /// The grid selector's share of the column, 0.2–0.8.
    public var gridFraction: Double
    /// Show the clip's moments, video and audio lanes below the transport row.
    public var lanes: Bool
    /// Show the inspector. The rail always shows.
    public var inspector: Bool
    public var arrangement: PreviewArrangement
    /// Cells per Multi page: 2, 4, 6 or 9.
    public var multiPerPage: Int
    /// Placement for each preview overlay. Encoded as an object keyed by the overlay's name.
    public var overlays: [PreviewOverlay: PreviewOverlayPlacement]

    public init(selector: SelectorSize = .strip, gridFraction: Double = Self.defaultGridFraction,
                lanes: Bool = true, inspector: Bool = true, arrangement: PreviewArrangement = .single,
                multiPerPage: Int = Self.defaultMultiPerPage,
                overlays: [PreviewOverlay: PreviewOverlayPlacement] = Self.defaultOverlays) {
        self.selector = selector
        self.gridFraction = gridFraction
        self.lanes = lanes
        self.inspector = inspector
        self.arrangement = arrangement
        self.multiPerPage = multiPerPage
        self.overlays = overlays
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

    /// Clamps the grid fraction, snaps the cells per page to an allowed count and fills in missing overlays.
    public func normalized() -> LayoutPreferences {
        var result = self
        result.gridFraction = Self.clampedGridFraction(gridFraction)
        result.multiPerPage = Self.allowedMultiPerPage(multiPerPage)
        for overlay in PreviewOverlay.allCases where result.overlays[overlay] == nil {
            result.overlays[overlay] = overlay.defaultPlacement
        }
        return result
    }

    public static func clampedGridFraction(_ value: Double) -> Double {
        value.isFinite ? min(gridFractionRange.upperBound, max(gridFractionRange.lowerBound, value)) : defaultGridFraction
    }

    /// The allowed cells-per-page count nearest `value` (ties go to the smaller page).
    public static func allowedMultiPerPage(_ value: Int) -> Int {
        multiPerPageChoices.min { abs($0 - value) < abs($1 - value) } ?? defaultMultiPerPage
    }

    private enum CodingKeys: String, CodingKey {
        case selector, gridFraction, lanes, inspector, arrangement, multiPerPage, overlays
    }

    private struct NameKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    private enum PlacementKeys: String, CodingKey {
        case anchor, hidden, locked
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
        if let entries = try? container.nestedContainer(keyedBy: NameKey.self, forKey: .overlays) {
            for overlay in PreviewOverlay.allCases {
                guard let fields = try? entries.nestedContainer(keyedBy: PlacementKeys.self,
                                                                forKey: NameKey(stringValue: overlay.rawValue)) else {
                    continue
                }
                var placement = overlay.defaultPlacement
                if let anchor = try? fields.decodeIfPresent(OverlayAnchor.self, forKey: .anchor) { placement.anchor = anchor }
                if let hidden = try? fields.decodeIfPresent(Bool.self, forKey: .hidden) { placement.hidden = hidden }
                if let locked = try? fields.decodeIfPresent(Bool.self, forKey: .locked) { placement.locked = locked }
                overlays[overlay] = placement
            }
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
        var entries = container.nestedContainer(keyedBy: NameKey.self, forKey: .overlays)
        for overlay in PreviewOverlay.allCases {
            try entries.encode(value.placement(for: overlay), forKey: NameKey(stringValue: overlay.rawValue))
        }
    }
}
