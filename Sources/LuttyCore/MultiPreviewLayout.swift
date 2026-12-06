import CoreGraphics

/// The Multi preview's grid: one page of the selection, in library order, as cells in the preview area.
///
/// The grid is chosen for the page size (`perPage`, or fewer files when the selection is smaller), so the last
/// page keeps the same cell size as the others and only shows fewer cells. Cell frames are in the area's
/// coordinates, top-left origin with Y down, row by row.
public struct MultiPreviewLayout: Equatable, Sendable {
    public static let defaultGap: CGFloat = 4

    public let columns: Int
    public let rows: Int
    /// Cells per page, after snapping to an allowed count.
    public let perPage: Int
    public let fileCount: Int
    /// Number of pages; 0 when there are no files.
    public let pageCount: Int
    /// The page shown, zero-based and clamped to the pages that exist.
    public let page: Int
    /// Frames of the cells on this page, one per file shown.
    public let cells: [CGRect]

    /// Number of cells on this page.
    public var visibleCount: Int { cells.count }
    /// Indices into the ordered file list for the files on this page.
    public var visibleRange: Range<Int> { page * perPage ..< page * perPage + cells.count }

    /// - Parameters:
    ///   - size: The preview area.
    ///   - fileCount: Files in the selection.
    ///   - perPage: Cells per page; snapped to 2, 4, 6 or 9.
    ///   - page: The requested zero-based page; clamped.
    ///   - gap: Space between cells.
    ///   - contentAspect: Width over height of the content the cells will show; 1 favours square cells.
    ///   - cellChromeHeight: Vertical points reserved inside each cell below the picture (caption bar and any
    ///     dedicated video playback bar), accounted for when choosing columns and rows (`IDEAS #8`).
    public init(in size: CGSize, fileCount: Int, perPage: Int, page: Int, gap: CGFloat = Self.defaultGap,
                contentAspect: CGFloat = 1, cellChromeHeight: CGFloat = 0) {
        let perPage = LayoutPreferences.allowedMultiPerPage(perPage)
        let fileCount = max(0, fileCount)
        self.perPage = perPage
        self.fileCount = fileCount
        pageCount = (fileCount + perPage - 1) / perPage
        self.page = min(max(0, page), max(0, pageCount - 1))
        let slots = min(perPage, fileCount)
        let grid = Self.grid(for: slots, in: size, gap: gap, contentAspect: contentAspect,
                             cellChromeHeight: cellChromeHeight)
        columns = grid.columns
        rows = grid.rows
        let visible = max(0, min(perPage, fileCount - self.page * perPage))
        guard visible > 0 else {
            cells = []
            return
        }
        let width = max(0, (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns))
        let height = max(0, (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
        cells = (0..<visible).map { index in
            let column = index % grid.columns
            let row = index / grid.columns
            return CGRect(x: CGFloat(column) * (width + gap), y: CGFloat(row) * (height + gap),
                          width: width, height: height)
        }
    }

    /// Columns and rows for `count` cells that show the largest content of `contentAspect` in `size`. Ties go to
    /// the grid with fewer empty cells, then to more columns in a wide area or more rows in a tall one.
    public static func grid(for count: Int, in size: CGSize, gap: CGFloat = defaultGap,
                            contentAspect: CGFloat = 1, cellChromeHeight: CGFloat = 0) -> (columns: Int, rows: Int) {
        guard count > 0 else { return (0, 0) }
        let aspect = contentAspect > 0 && contentAspect.isFinite ? contentAspect : 1
        let chrome = cellChromeHeight.isFinite ? max(0, cellChromeHeight) : 0
        let wide = size.width >= size.height
        var best = (columns: 1, rows: count)
        var bestScore = (area: -CGFloat.infinity, empty: Int.max, lean: Int.min)
        for columns in 1...count {
            let rows = (count + columns - 1) / columns
            // Skip grids with a whole empty row or column.
            if (columns - 1) * rows >= count && columns > 1 { continue }
            let width = max(0, (size.width - gap * CGFloat(columns - 1)) / CGFloat(columns))
            let height = max(0, (size.height - gap * CGFloat(rows - 1)) / CGFloat(rows))
            let pictureHeight = max(0, height - chrome)
            let fitted = min(width, pictureHeight * aspect)
            let area = (fitted * fitted / aspect * 1000).rounded() / 1000
            let empty = columns * rows - count
            let lean = wide ? columns - rows : rows - columns
            let better = area > bestScore.area
                || (area == bestScore.area && empty < bestScore.empty)
                || (area == bestScore.area && empty == bestScore.empty && lean > bestScore.lean)
            if better {
                best = (columns, rows)
                bestScore = (area, empty, lean)
            }
        }
        return best
    }

    /// Computes the dominant cell aspect ratio for a Multi preview page (`UX-032`).
    ///
    /// - When all known items share the same orientation (e.g. 16:9 landscape clips), returns their
    ///   median aspect so `grid(for:in:contentAspect:)` stacks landscape clips 2-high instead of
    ///   squeezing them into tall black columns.
    /// - When a page mixes landscape and portrait items, defaults to the Profile Grid ratio
    ///   (e.g. `3:4` or `4:5`) so cells fit cleanly without extreme letterboxing.
    public static func dominantAspect(
        for aspects: [CGFloat],
        profileGridFallback: CGFloat = 3.0 / 4.0
    ) -> CGFloat {
        let valid = aspects.filter { $0.isFinite && $0 > 0.1 && $0 < 10.0 }
        guard !valid.isEmpty else { return 1 }
        let hasLandscape = valid.contains { $0 > 1.12 }
        let hasPortrait = valid.contains { $0 < 0.89 }
        if hasLandscape && hasPortrait {
            return profileGridFallback.isFinite && profileGridFallback > 0 ? profileGridFallback : 3.0 / 4.0
        }
        let sorted = valid.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[mid]
        }
        return (sorted[mid - 1] + sorted[mid]) * 0.5
    }

    /// Multi shows only when chosen, with at least two files selected, while no tool that needs one canvas
    /// (Picture, crop, brush or text editing) is active, and while the current file, if any, is one of the selected
    /// files: a current file outside the selection would otherwise be missing from the preview. Otherwise the
    /// preview shows Single.
    public static func isEffective(arrangement: PreviewArrangement, fileCount: Int,
                                   singleCanvasToolActive: Bool, currentIsSelected: Bool = true) -> Bool {
        arrangement == .multi && fileCount >= 2 && !singleCanvasToolActive && currentIsSelected
    }

    /// True when Multi Preview is chosen with fewer than two selected files and no single-canvas tool is active,
    /// so the stage displays an explicit instructional screen instead of silently falling back to Single (`IDEAS #7`).
    public static func needsSelectionScreen(arrangement: PreviewArrangement, fileCount: Int,
                                            singleCanvasToolActive: Bool) -> Bool {
        arrangement == .multi && fileCount < 2 && !singleCanvasToolActive
    }
}
