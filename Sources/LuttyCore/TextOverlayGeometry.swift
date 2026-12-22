import CoreGraphics
import CoreText
import Foundation

/// Where a title's characters are drawn, for typing on the picture: the caret, the selection and the character under
/// the pointer. It is read from the same typesetting that draws the title, so the caret always sits on the drawn words.
///
/// Rectangles and points use the canvas's bottom-left coordinates, as `TextOverlayLayout` does. Positions count UTF-16
/// units of the words being typed, as `NSTextView` does.
public struct TextOverlayGeometry {
    /// A place between two characters. At a soft line wrap the same index is both the end of one line and the start of
    /// the next; `upstream` picks the end of the first.
    public struct Position: Equatable, Sendable {
        public var index: Int
        public var upstream: Bool

        public init(_ index: Int, upstream: Bool = false) {
            self.index = index
            self.upstream = upstream
        }
    }

    private struct Line {
        /// The typeset line. Nil for a line the renderer draws nothing for: after a final line break, or in a title
        /// with no words.
        let set: CTLine?
        let origin: CGPoint
        let ascent: CGFloat
        let descent: CGFloat
        /// The first character, the end of the line's words, and where the next line starts.
        let start: Int
        var end: Int
        var next: Int

        var wraps: Bool { end == next }
    }

    /// The title's frame, as `TextOverlayLayout.rect` gives it.
    public let bounds: CGRect
    /// The typed words' length in UTF-16 units.
    public let length: Int
    private let words: NSString
    private let raster: CGRect
    private let spaceWidth: CGFloat
    /// Where the typed words sit in the drawn text, and how much white space before them isn't drawn.
    private let offset: Int
    private let lead: Int
    private let core: Int
    private var lines: [Line] = []

    /// `words` drawn by `overlay` exactly as typed. `overlay.content` is ignored.
    public init?(overlay: TextOverlay, words: String, canvas: CGRect) {
        self.init(overlay: overlay, words: words, drawn: words, offset: 0, lead: 0,
                  core: (OverlayGlyphs.drawnText(words) as NSString).length, canvas: canvas)
    }

    /// `words` drawn without the white space around them, between `prefix` and `suffix`.
    public init?(overlay: TextOverlay, trimming words: String, prefix: String = "", suffix: String = "", canvas: CGRect) {
        let trimmed = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = trimmed.isEmpty ? 0 : (words as NSString).range(of: trimmed, options: .literal).location
        self.init(overlay: overlay, words: words, drawn: prefix + trimmed + suffix,
                  offset: (prefix as NSString).length, lead: lead == NSNotFound ? 0 : lead,
                  core: (trimmed as NSString).length, canvas: canvas)
    }

    private init?(overlay: TextOverlay, words: String, drawn: String, offset: Int, lead: Int, core: Int, canvas: CGRect) {
        guard !canvas.isEmpty, !canvas.isInfinite, overlay.fontScale.isFinite,
              overlay.position.x.isFinite, overlay.position.y.isFinite else { return nil }
        let blank = drawn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // A title with no words draws nothing, so a stand-in letter gives the caret its height and place.
        guard let set = OverlayGlyphs.typesetting(overlay, text: blank ? "x" : drawn, bounds: canvas),
              let first = set.lines.first, let firstOrigin = set.origins.first else { return nil }
        let scale = OverlayGlyphs.rasterScale(for: canvas)
        bounds = TextOverlayLayout(overlay: overlay, canvas: canvas, naturalSize: CGSize(
            width: set.raster.width * scale, height: set.raster.height * scale)).rect
        raster = set.raster
        self.words = words as NSString
        length = self.words.length
        self.offset = offset
        self.lead = lead
        self.core = blank ? 0 : core

        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(first, &ascent, &descent, &leading)
        spaceWidth = max(1, (ascent + descent) * 0.22)
        let lineHeight = ascent + descent + leading
        let alignedX: CGFloat
        switch blank ? .center : overlay.alignment {
        case .left: alignedX = 0
        case .center: alignedX = set.frameSize.width / 2
        case .right: alignedX = set.frameSize.width
        }

        var lines: [Line] = []
        if blank {
            lines.append(Line(set: nil, origin: CGPoint(x: alignedX, y: firstOrigin.y), ascent: ascent,
                              descent: descent, start: 0, end: 0, next: 0))
        } else {
            for (index, line) in set.lines.enumerated() {
                let origin = set.origins[index]
                let range = CTLineGetStringRange(line)
                let drawnStart = range.location, drawnNext = range.location + range.length
                // A line that holds only the text before or after the typed words has no place for the caret.
                let holdsWords = core > 0
                    ? drawnNext > offset && drawnStart < offset + core
                    : drawnStart <= offset && (offset < drawnNext || index == set.lines.count - 1)
                guard holdsWords else { continue }
                let start = lines.isEmpty ? 0 : lead + max(0, drawnStart - offset)
                let next = lead + min(core, max(0, drawnNext - offset))
                var end = next
                while end > max(start, lead), Self.isLineBreak(self.words.character(at: end - 1)) { end -= 1 }
                var ascent: CGFloat = 0, descent: CGFloat = 0
                _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
                lines.append(Line(set: line, origin: origin, ascent: ascent, descent: descent,
                                  start: start, end: end, next: next))
            }
        }
        guard !lines.isEmpty else { return nil }

        // What follows the drawn words: white space the renderer leaves out, and the empty line after a final break.
        let undrawn = self.words.substring(from: min(length, lead + self.core))
        let drawsAll = lines[lines.count - 1].next == lead + self.core
            && undrawn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        func addLine(at index: Int) {
            let above = lines[lines.count - 1]
            lines.append(Line(set: nil, origin: CGPoint(x: alignedX, y: above.origin.y - lineHeight), ascent: ascent,
                              descent: descent, start: index, end: index, next: index))
        }
        if drawsAll {
            var index = lead + self.core
            if !lines[lines.count - 1].wraps { addLine(at: index) }
            while index < length {
                let unit = self.words.character(at: index)
                index += 1
                if Self.isLineBreak(unit) {
                    if unit == 0x0D, index < length, self.words.character(at: index) == 0x0A { index += 1 }
                    lines[lines.count - 1].next = index
                    addLine(at: index)
                } else {
                    lines[lines.count - 1].end = index
                    lines[lines.count - 1].next = index
                }
            }
        }
        self.lines = lines
    }

    public var lineCount: Int { lines.count }

    /// The caret, from the bottom of its letters to the top. It has no width.
    public func caret(at position: Position) -> CGRect {
        let line = lines[lineIndex(of: position)]
        let x = canvasX(self.x(of: position.index, in: line))
        let low = canvasY(line.origin.y - line.descent), high = canvasY(line.origin.y + line.ascent)
        return CGRect(x: x, y: low, width: 0, height: high - low)
    }

    /// The area behind the characters in `range`, one rectangle for each line.
    public func rects(for range: NSRange) -> [CGRect] {
        let lower = min(length, max(0, range.location)), upper = min(length, max(lower, range.location + range.length))
        guard upper > lower else { return [] }
        return lines.compactMap { line in
            guard lower < max(line.next, line.start + 1), upper > line.start, line.next > line.start else { return nil }
            let start = x(of: max(lower, line.start), in: line)
            var end = x(of: min(upper, line.end), in: line)
            // A selected line break shows as a sliver after the line's words.
            if upper > line.end, !line.wraps { end += spaceWidth }
            let low = canvasY(line.origin.y - line.descent), high = canvasY(line.origin.y + line.ascent)
            let left = canvasX(min(start, end)), right = canvasX(max(start, end))
            return CGRect(x: left, y: low, width: right - left, height: high - low)
        }
    }

    /// The place between characters nearest to `point`.
    public func position(at point: CGPoint) -> Position {
        let x = rasterX(point.x), y = rasterY(point.y)
        let index = lines.firstIndex { y >= $0.origin.y - $0.descent } ?? lines.count - 1
        return position(atX: x, in: index)
    }

    /// The place one line above or below `position`, as near as it can be to `x`, a canvas coordinate. Nil past the
    /// first or last line.
    public func position(from position: Position, lines count: Int, nearX x: CGFloat) -> Position? {
        let target = lineIndex(of: position) + count
        guard lines.indices.contains(target) else { return nil }
        return self.position(atX: rasterX(x), in: target)
    }

    /// The start and end of the line that `position` is on, without its line break.
    public func line(at position: Position) -> (start: Position, end: Position) {
        let line = lines[lineIndex(of: position)]
        return (Position(line.start), Position(line.end, upstream: line.wraps && line.end < length))
    }

    // MARK: - Lines

    private func lineIndex(of position: Position) -> Int {
        let index = min(length, max(0, position.index))
        let found = lines.lastIndex { $0.start <= index } ?? 0
        if position.upstream, found > 0, lines[found].start == index, lines[found - 1].wraps { return found - 1 }
        return found
    }

    private func position(atX x: CGFloat, in lineIndex: Int) -> Position {
        let line = lines[lineIndex]
        var index = line.start
        let drawnEnd = min(line.end, lead + core)
        if let set = line.set {
            let hit = CTLineGetStringIndexForPosition(set, CGPoint(x: x - line.origin.x, y: 0))
            index = hit == kCFNotFound ? line.start : hit - offset + lead
            index = min(drawnEnd, max(line.start, index))
        }
        if index == drawnEnd || line.set == nil, line.end > drawnEnd {
            let beyond = Int(((x - self.x(of: drawnEnd, in: line)) / spaceWidth).rounded())
            if beyond > 0 { index = min(line.end, max(drawnEnd, line.start) + beyond) }
        }
        // Never between the parts of one character, such as an emoji.
        if index > line.start, index < line.end {
            let character = words.rangeOfComposedCharacterSequence(at: index)
            if character.location < index { index = character.location }
        }
        return Position(index, upstream: line.wraps && index == line.end && lineIndex < lines.count - 1)
    }

    /// The x of a character's leading edge, in the typesetting's coordinates.
    private func x(of index: Int, in line: Line) -> CGFloat {
        let index = min(line.end, max(line.start, index))
        let drawnEnd = lead + core
        var x = line.origin.x
        if let set = line.set {
            x += CTLineGetOffsetForStringIndex(set, offset + min(core, max(0, index - lead)), nil)
        }
        let undrawn = index - max(drawnEnd, line.start)
        // A title with no words keeps its caret still, because its first letter will be centred there.
        if undrawn > 0, core > 0 { x += CGFloat(undrawn) * spaceWidth }
        return x
    }

    private static func isLineBreak(_ unit: unichar) -> Bool {
        (0x0A...0x0D).contains(unit) || unit == 0x85 || unit == 0x2028 || unit == 0x2029
    }

    // MARK: - Canvas coordinates

    private func canvasX(_ x: CGFloat) -> CGFloat { bounds.minX + (x - raster.minX) * bounds.width / raster.width }
    private func canvasY(_ y: CGFloat) -> CGFloat { bounds.minY + (y - raster.minY) * bounds.height / raster.height }
    private func rasterX(_ x: CGFloat) -> CGFloat { raster.minX + (x - bounds.minX) * raster.width / max(bounds.width, 0.001) }
    private func rasterY(_ y: CGFloat) -> CGFloat { raster.minY + (y - bounds.minY) * raster.height / max(bounds.height, 0.001) }
}
