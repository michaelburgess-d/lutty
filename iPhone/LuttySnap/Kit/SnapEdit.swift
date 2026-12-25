import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore

/// Every choice made about one photo or clip. It is saved with what was sent, so the item can be made again from its
/// original.
struct SnapEdit: Codable, Equatable, Sendable {
    enum Shape: String, Codable, CaseIterable, Identifiable, Sendable {
        case original, portrait, story

        var id: Self { self }
        var title: String {
            switch self {
            case .original: "Original"
            case .portrait: "4:5"
            case .story: "9:16"
            }
        }
        var crop: FinishCrop {
            switch self {
            case .original: .full
            case .portrait: .portrait
            case .story: .story
            }
        }
    }

    /// One of Lutty's looks by its saved name. Nil is no look.
    var look: String?
    var strength = 1.0
    var auto = false
    var shape = Shape.original
    /// Where the crop sits in the room it has, from 0 to 1 with the origin at the lower left. Nil places it around
    /// the people in the picture.
    var place: CGPoint?
    /// Seconds of the original. Nil is its own start or end.
    var trimStart: Double?
    var trimEnd: Double?
    var isMuted = false

    /// A clip is never trimmed to less than this.
    static let shortestClip = 0.5

    var stockLook: StockLook? { look.flatMap(StockLook.init(rawValue:)) }

    // MARK: Looks

    /// No look first, then Lutty's own in their usual order.
    static let looks: [StockLook?] = [nil] + StockLook.allCases

    /// The look after or before this one. The list goes round.
    func stepped(by step: Int) -> SnapEdit {
        let count = Self.looks.count
        let index = Self.looks.firstIndex(of: stockLook) ?? 0
        var next = self
        next.look = Self.looks[((index + step) % count + count) % count]?.rawValue
        return next
    }

    // MARK: Crop

    /// The part of the upright picture that is kept, from 0 to 1 with the origin at the lower left.
    func area(_ subjects: CropSubjects) -> CGRect? {
        guard let aspect = shape.crop.shape.ratio else { return nil }
        let own = subjects.crop(aspect: aspect)
        guard let place else { return own }
        func start(_ wanted: Double, _ size: Double) -> Double { min(1, max(0, wanted)) * max(0, 1 - size) }
        return CGRect(x: start(place.x, own.width), y: start(place.y, own.height), width: own.width, height: own.height)
    }

    /// The crop moved by a share of the whole picture, right and up being positive.
    func moved(by offset: CGSize, subjects: CropSubjects) -> SnapEdit {
        guard let area = area(subjects) else { return self }
        func place(_ start: Double, _ size: Double, _ offset: Double) -> Double {
            size < 1 ? min(1, max(0, (start + offset) / (1 - size))) : 0.5
        }
        var next = self
        next.place = CGPoint(x: place(area.minX, area.width, offset.width), y: place(area.minY, area.height, offset.height))
        return next
    }

    // MARK: Trim

    func kept(of duration: Double) -> ClosedRange<Double> {
        let start = min(max(0, trimStart ?? 0), max(0, duration - Self.shortestClip))
        let end = min(duration, max(trimEnd ?? duration, start + Self.shortestClip))
        return start...max(start, end)
    }

    func trimmed(start: Double, duration: Double) -> SnapEdit {
        var next = self
        let latest = kept(of: duration).upperBound - Self.shortestClip
        next.trimStart = start <= 0 ? nil : max(0, min(start, latest))
        return next
    }

    func trimmed(end: Double, duration: Double) -> SnapEdit {
        var next = self
        let earliest = kept(of: duration).lowerBound + Self.shortestClip
        next.trimEnd = end >= duration ? nil : min(duration, max(end, earliest))
        return next
    }

    // MARK: Lutty's edits

    /// These choices as Lutty saves them. The preview and the finished file both use this.
    func grade(for source: SnapSource, trims: Bool = true) -> Grade {
        var grade = Grade()
        grade.look = stockLook.map { Cube(stock: $0) }
        grade.strength = min(1, max(0, strength))
        grade.autoMode = auto ? .auto : .off
        grade.crop = shape.crop.shape
        grade.cropRectangle = area(source.subjects)
        guard let duration = source.duration else { return grade }
        grade.audio.removed = isMuted
        guard trims, trimStart != nil || trimEnd != nil else { return grade }
        let kept = kept(of: duration.seconds)
        let start = trimStart == nil ? CMTime.zero : TimelineEdits.roundedTime(kept.lowerBound)
        let end = trimEnd == nil ? duration : TimelineEdits.roundedTime(kept.upperBound)
        if start < end { grade.timeline.keepOnly(sourceRanges: [start..<min(end, duration)], sourceDuration: duration) }
        return grade
    }
}

/// The last look, strength and Auto, separately for photos and clips. The rest belongs to one item.
struct SnapHabits: Codable, Equatable, Sendable {
    private struct Habit: Codable, Equatable, Sendable {
        var look: String?
        var strength = 1.0
        var auto = false
    }

    private var photo = Habit()
    private var clip = Habit()

    func edit(isVideo: Bool) -> SnapEdit {
        let habit = isVideo ? clip : photo
        return SnapEdit(look: habit.look, strength: habit.strength, auto: habit.auto)
    }

    mutating func learn(_ edit: SnapEdit, isVideo: Bool) {
        let habit = Habit(look: edit.look, strength: edit.strength, auto: edit.auto)
        if isVideo { clip = habit } else { photo = habit }
    }
}

/// Undo and redo for the item on screen.
struct SnapHistory: Equatable, Sendable {
    private(set) var edit: SnapEdit
    private var past: [SnapEdit] = []
    private var future: [SnapEdit] = []
    /// The edit before a drag that is still going on.
    private var before: SnapEdit?

    init(_ edit: SnapEdit) { self.edit = edit }

    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    /// `isDragging` changes the picture now and leaves one step to undo once the finger lifts.
    mutating func change(to next: SnapEdit, isDragging: Bool = false) {
        if isDragging {
            before = before ?? edit
            edit = next
            return
        }
        let start = before ?? edit
        before = nil
        edit = next
        guard start != next else { return }
        past.append(start)
        if past.count > 100 { past.removeFirst() }
        future = []
    }

    mutating func undo() {
        endDrag()
        guard let last = past.popLast() else { return }
        future.append(edit)
        edit = last
    }

    mutating func redo() {
        endDrag()
        guard let next = future.popLast() else { return }
        past.append(edit)
        edit = next
    }

    private mutating func endDrag() {
        if before != nil { change(to: edit) }
    }
}
