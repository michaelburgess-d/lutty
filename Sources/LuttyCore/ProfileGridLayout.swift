import CoreGraphics
import Foundation

/// Presentation mode when Multi preview is active (plan 86).
public enum MultiPreviewStyle: String, CaseIterable, Codable, Identifiable, Sendable {
    case compare
    case profileGrid

    public var id: Self { self }

    public var title: String {
        switch self {
        case .compare: "Compare"
        case .profileGrid: "Profile Grid"
        }
    }
}

/// Tile crop aspect ratio for the 3-column Instagram Profile Grid preview (plan 86).
public enum ProfileGridAspect: String, CaseIterable, Codable, Identifiable, Sendable {
    case threeByFour = "3:4"
    case fourByFive = "4:5"
    case square = "1:1"

    public var id: Self { self }

    public var ratio: Double {
        switch self {
        case .threeByFour: 3.0 / 4.0
        case .fourByFive: 4.0 / 5.0
        case .square: 1.0
        }
    }

    public var title: String { rawValue }
}

/// Pure 3-column Instagram Profile Grid geometry and deterministic ordering helpers (plan 86).
public struct ProfileGridLayout: Equatable, Sendable {
    public static let columnCount = 3
    public static let defaultGutter: CGFloat = 2
    public static let maxColumnWidth: CGFloat = 240

    public let columns: Int
    public let rows: Int
    public let aspect: ProfileGridAspect
    public let gutter: CGFloat
    public let gridFrame: CGRect
    public let cellSize: CGSize
    public let cells: [CGRect]
    public let contentHeight: CGFloat

    public init(
        in availableSize: CGSize,
        itemCount: Int,
        aspect: ProfileGridAspect = .threeByFour,
        gutter: CGFloat = Self.defaultGutter,
        maxColumnWidth: CGFloat = Self.maxColumnWidth
    ) {
        let safeGutter = gutter.isFinite ? max(0, gutter) : Self.defaultGutter
        let safeMaxColumn = maxColumnWidth.isFinite && maxColumnWidth > 0 ? maxColumnWidth : Self.maxColumnWidth
        let count = max(0, itemCount)
        let columns = Self.columnCount
        guard availableSize.width.isFinite, availableSize.height.isFinite,
              availableSize.width > 0, availableSize.height >= 0, count > 0 else {
            let validWidth = availableSize.width.isFinite ? max(0, availableSize.width) : 0
            let totalHorizontalGutter = safeGutter * CGFloat(columns - 1)
            let maxGridWidth = CGFloat(columns) * safeMaxColumn + totalHorizontalGutter
            let gridWidth = min(validWidth, maxGridWidth)
            let cellWidth = max(0, (gridWidth - totalHorizontalGutter) / CGFloat(columns))
            let cellHeight = cellWidth > 0 ? cellWidth / CGFloat(aspect.ratio) : 0
            let originX = max(0, (validWidth - gridWidth) / 2)
            self.columns = columns
            self.rows = 0
            self.aspect = aspect
            self.gutter = safeGutter
            self.gridFrame = validWidth > 0 ? CGRect(x: originX, y: 0, width: gridWidth, height: 0) : .zero
            self.cellSize = validWidth > 0 ? CGSize(width: cellWidth, height: cellHeight) : .zero
            self.contentHeight = 0
            self.cells = []
            return
        }
        let availableWidth = availableSize.width
        let rows = (count + columns - 1) / columns

        let totalHorizontalGutter = safeGutter * CGFloat(columns - 1)
        let maxGridWidth = CGFloat(columns) * safeMaxColumn + totalHorizontalGutter
        let gridWidth = min(availableWidth, maxGridWidth)
        let cellWidth = max(0, (gridWidth - totalHorizontalGutter) / CGFloat(columns))
        let cellHeight = cellWidth / CGFloat(aspect.ratio)
        let contentHeight = rows == 0 ? 0 : CGFloat(rows) * cellHeight + CGFloat(rows - 1) * safeGutter
        let originX = max(0, (availableWidth - gridWidth) / 2)

        self.columns = columns
        self.rows = rows
        self.aspect = aspect
        self.gutter = safeGutter
        self.gridFrame = CGRect(x: originX, y: 0, width: gridWidth, height: contentHeight)
        self.cellSize = CGSize(width: cellWidth, height: cellHeight)
        self.contentHeight = contentHeight
        self.cells = (0..<count).map { index in
            let col = index % columns
            let row = index / columns
            return CGRect(
                x: originX + CGFloat(col) * (cellWidth + safeGutter),
                y: CGFloat(row) * (cellHeight + safeGutter),
                width: cellWidth,
                height: cellHeight
            )
        }
    }

    /// Orders `files` according to `customOrder` (matching standardized file path strings),
    /// keeping newly added files at the end in library order and dropping missing files cleanly.
    public static func ordered(_ files: [URL], customOrder: [String]?) -> [URL] {
        guard let customOrder, !customOrder.isEmpty, !files.isEmpty else { return files }
        var byPath: [String: URL] = [:]
        byPath.reserveCapacity(files.count)
        for file in files {
            let key = file.standardizedFileURL.path
            if byPath[key] == nil {
                byPath[key] = file
            }
        }
        var result: [URL] = []
        result.reserveCapacity(files.count)
        var placed: Set<String> = []
        for rawPath in customOrder {
            let key = URL(fileURLWithPath: rawPath).standardizedFileURL.path
            guard let url = byPath[key], placed.insert(key).inserted else { continue }
            result.append(url)
        }
        for file in files {
            let key = file.standardizedFileURL.path
            if placed.insert(key).inserted {
                result.append(file)
            }
        }
        return result
    }

    /// Pure deterministic reorder helper: moves `source` immediately before `destination`.
    public static func reorder(_ files: [URL], moving source: URL, before destination: URL) -> [URL] {
        let sourceKey = source.standardizedFileURL.path
        let destKey = destination.standardizedFileURL.path
        guard sourceKey != destKey,
              let sourceIndex = files.firstIndex(where: { $0.standardizedFileURL.path == sourceKey }),
              files.contains(where: { $0.standardizedFileURL.path == destKey }) else {
            return files
        }
        var updated = files
        let moved = updated.remove(at: sourceIndex)
        guard let destIndex = updated.firstIndex(where: { $0.standardizedFileURL.path == destKey }) else {
            return files
        }
        updated.insert(moved, at: destIndex)
        return updated
    }

    /// Moves `source` to `destination`'s slot: inserts before `destination` when moving backward
    /// and after `destination` when moving forward, allowing any tile to reach the last slot.
    public static func move(_ files: [URL], from source: URL, to destination: URL) -> [URL] {
        let sourceKey = source.standardizedFileURL.path
        let destKey = destination.standardizedFileURL.path
        guard sourceKey != destKey,
              let sourceIndex = files.firstIndex(where: { $0.standardizedFileURL.path == sourceKey }),
              let destIndex = files.firstIndex(where: { $0.standardizedFileURL.path == destKey }) else {
            return files
        }
        var updated = files
        let moved = updated.remove(at: sourceIndex)
        updated.insert(moved, at: destIndex)
        return updated
    }
}
