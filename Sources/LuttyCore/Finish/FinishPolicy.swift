import Foundation

// What the finishing screen decides: what a choice changes, what counts as a problem, what is drawn first and what each
// key does. Values in, values out, so all of it is tested without a window. The app's `FinishScreen` carries it out.

// MARK: - Choices

/// The shapes a set of photos is usually sent in.
public enum FinishCrop: String, CaseIterable, Identifiable, Sendable {
    case full, portrait, square, story
    public var id: Self { self }

    public var title: String {
        switch self {
        case .full: "Full"
        case .portrait: "4:5"
        case .square: "1:1"
        case .story: "9:16"
        }
    }

    public var detail: String {
        switch self {
        case .full: "The whole frame."
        case .portrait: "An Instagram post. People stay in the frame."
        case .square: "A square. People stay in the frame."
        case .story: "A story, or a phone screen. People stay in the frame."
        }
    }

    public var shape: FrameCrop {
        switch self {
        case .full: .original
        case .portrait: .portrait
        case .square: .square
        case .story: .vertical
        }
    }
}

/// A few plain places to send photos to. Export has everything else.
public enum FinishDestination: String, CaseIterable, Identifiable, Sendable {
    case web, whatsApp = "whatsapp", instagram, fullSize = "full-size"
    public var id: Self { self }

    public var title: String {
        switch self {
        case .web: "Good Quality, 2048 px"
        case .whatsApp: "WhatsApp"
        case .instagram: "Instagram"
        case .fullSize: "Full Size"
        }
    }

    public var detail: String {
        switch self {
        case .web: "Sharp on any screen, and small enough to send."
        case .whatsApp: "1600 px photos and 720p video, sized for WhatsApp."
        case .instagram: "1080 px wide in the crop you chose. Files without one keep their shape."
        case .fullSize: "Every pixel: JPEG for photos, MP4 for video."
        }
    }

    /// With several destinations each has its own folder, so it is plain what goes where.
    public var folderName: String { self == .web ? "Good Quality" : title }

    /// "Instagram + Full Size", in the order of the menu.
    public static func title(of chosen: Set<FinishDestination>) -> String {
        allCases.filter(chosen.contains).map(\.folderName).joined(separator: " + ")
    }

    /// An export preset and its settings for one destination and media kind.
    public struct Preset: Equatable, Sendable {
        public var id: String
        public var settings: [String: String]
        /// The crop has the shape of the post, so it fills the frame. A crop lands on whole pixels, so without this it
        /// could leave a black line one pixel wide.
        public var fills: Bool

        public init(id: String, settings: [String: String] = [:], fills: Bool = false) {
            self.id = id
            self.settings = settings
            self.fills = fills
        }
    }

    /// The ordinary export preset for a photo or video with this crop. Nil is a crop the person drew.
    public func preset(for crop: FinishCrop?, isVideo: Bool) -> Preset {
        if !isVideo {
            switch self {
            case .web: return Preset(id: "web-2048")
            case .whatsApp: return Preset(id: "whatsapp")
            case .fullSize: return Preset(id: ExportPresetCatalog.originalID)
            case .instagram:
                switch crop {
                case .portrait: return Preset(id: "instagram-feed", fills: true)
                case .square: return Preset(id: "instagram-square", fills: true)
                case .story: return Preset(id: "instagram-story", fills: true)
                case .full, nil: return Preset(id: "web-2048")
                }
            }
        }
        let webVideo = Preset(id: "custom-video", settings: [
            "aspect": "original",
            "maxLongEdge": "2048",
            "container": "mp4",
            "codec": "h264",
        ])
        switch self {
        case .web: return webVideo
        case .whatsApp: return Preset(id: "whatsapp")
        case .fullSize: return Preset(id: ExportPresetCatalog.originalID)
        case .instagram:
            switch crop {
            case .portrait: return Preset(id: "instagram-feed", fills: true)
            case .story: return Preset(id: "instagram-reel", fills: true)
            case .square:
                return Preset(id: "custom-video", settings: [
                    "aspect": "1:1",
                    "longEdge": "1080",
                    "container": "mp4",
                    "codec": "h264",
                    "bitrate": "8000000",
                ], fills: true)
            case .full, nil: return webVideo
            }
        }
    }
}

/// The look on a photo, as the row of looks shows it.
public enum FinishLook: Equatable, Sendable {
    case none
    /// One look on the whole photo, by its saved name or file.
    case one(String)
    /// Something the row cannot show, such as two looks together.
    case own
}

/// What one press changes. Everything it does not name stays as it was.
public struct FinishEdit: Sendable {
    public struct Look: Sendable {
        /// Nil is the photo as shot.
        public var style: (cube: Cube, token: String)?
        public init(_ style: (cube: Cube, token: String)?) { self.style = style }
    }

    public var look: Look?
    public var auto: Bool?
    public var crop: FinishCrop?

    public init(look: Look? = nil, auto: Bool? = nil, crop: FinishCrop? = nil) {
        self.look = look
        self.auto = auto
        self.crop = crop
    }

    public var isEmpty: Bool { look == nil && auto == nil && crop == nil }
    /// The crop goes around the people, so they have to be found first.
    public var needsSubjects: Bool { crop.map { $0 != .full } ?? false }

    /// What `other`, chosen later, says wins.
    public func merging(_ other: FinishEdit) -> FinishEdit {
        FinishEdit(look: other.look ?? look, auto: other.auto ?? auto, crop: other.crop ?? crop)
    }

    /// A look replaces the look and nothing else: masks, retouching, light and text that the person made stay.
    public func applied(to grade: Grade, subjects: CropSubjects?) -> Grade {
        var grade = grade
        if let look {
            let masks = grade.styleLayers.filter(\.isLocalMask)
            grade.look = nil
            grade.unresolvedCreativeStyle = nil
            grade.strength = 1
            grade.styleLayers = masks
            if let (cube, token) = look.style {
                grade.styleLayers.insert(StyleLayerDecision(name: cube.title, styleKey: token, strength: 1, enabled: true, mask: .whole), at: 0)
                if cube.kind != .stock { grade.layerStyles[token] = cube }
            }
        }
        if let auto, !auto || grade.autoMode == .off || grade.autoMode == .folderDefault {
            // Auto Colour and Auto Tone, chosen in the editor, are Auto already.
            grade.autoMode = auto ? .auto : .off
            grade.autoAdjustment = nil
        }
        if let crop {
            grade.crop = crop.shape
            grade.customCropRatio = nil
            grade.cropRectangle = Self.area(of: grade, subjects: subjects)
        }
        return grade
    }

    /// A crop of this shape that the person saved for the photo comes first.
    public static func area(of grade: Grade, subjects: CropSubjects?) -> CGRect? {
        guard let aspect = grade.effectiveCropRatio else { return nil }
        if let saved = grade.cropVariant(matchingAspect: aspect) {
            guard let subjects, !grade.geometry.isSpatialIdentity else { return saved }
            return PictureFraming(source: CGRect(origin: .zero, size: subjects.size), geometry: grade.geometry).fit(saved)
        }
        return subjects?.crop(aspect: aspect)
    }
}

public extension Grade {
    /// `token` names a style as projects save it.
    func finishLook(token: (Cube) -> String?) -> FinishLook {
        let layers = styleLayers.filter { !$0.isLocalMask }
        let single = look.flatMap(token) ?? unresolvedCreativeStyle
        switch (single, layers.count) {
        case (nil, 0): return look == nil ? .none : .own
        case (let key?, 0): return .one(key)
        case (nil, 1) where look == nil: return layers[0].styleKey.map { layers[0].enabled ? .one($0) : .own } ?? .own
        default: return .own
        }
    }

    /// Nil for a crop the row cannot show.
    var finishCrop: FinishCrop? {
        guard let crop = FinishCrop.allCases.first(where: { $0.shape == crop }) else { return nil }
        guard crop == .full, let cropRectangle else { return crop }
        return cropRectangle == CropGeometry.full ? .full : nil
    }

    /// Whether Lutty's own crop loses a face. A crop the person moved is as they want it.
    func cropCutsFace(_ subjects: CropSubjects) -> Bool {
        guard let crop = finishCrop, let aspect = crop.shape.ratio else { return false }
        let area = normalizedCrop(for: subjects.size), own = subjects.crop(aspect: aspect)
        let isOwn = cropRectangle == nil || [area.minX - own.minX, area.minY - own.minY, area.width - own.width, area.height - own.height]
            .allSatisfy { abs($0) < 0.002 }
        return isOwn && subjects.cutsFace(in: area)
    }
}

// MARK: - Problems

/// Something worth a second look before a photo is sent.
public enum FinishProblem: String, CaseIterable, Sendable {
    case missing, unreadable, cutFace, blownHighlights, tooDark

    public var title: String {
        switch self {
        case .missing: "File is missing"
        case .unreadable: "Can’t be read"
        case .cutFace: "Crop cuts a face"
        case .blownHighlights: "Highlights are lost"
        case .tooDark: "Very dark"
        }
    }

    /// The photo cannot be sent at all.
    public var preventsExport: Bool { self == .missing || self == .unreadable }
}

// MARK: - Which photos

/// The selected photos. Without a selection a choice applies to all of them.
public struct FinishSelection<ID: Hashable & Sendable>: Equatable, Sendable {
    public private(set) var selected: Set<ID> = []
    /// Where the arrow keys go on from, and the photo shown large.
    public private(set) var current: ID?
    private var anchor: ID?
    /// The first one that was selected. The light of the others is matched to it.
    public private(set) var lead: ID?

    public init() {}

    public mutating func select(_ id: ID) {
        selected = [id]
        lead = id
        current = id
        anchor = id
    }

    public mutating func toggle(_ id: ID) {
        if selected.isEmpty { lead = id }
        if selected.remove(id) == nil { selected.insert(id) }
        if lead == id, !selected.contains(id) { lead = nil }
        current = id
        anchor = id
    }

    /// Everything from the last plain click to `id`.
    public mutating func extend(to id: ID, in shown: [ID]) {
        guard let from = shown.firstIndex(where: { $0 == anchor ?? current }), let to = shown.firstIndex(of: id) else { return select(id) }
        selected = Set(shown[min(from, to)...max(from, to)])
        if lead.map(selected.contains) != true { lead = shown[from] }
        current = id
    }

    public mutating func selectAll(_ shown: [ID]) {
        if selected.isEmpty { lead = nil }
        selected = Set(shown)
        current = current ?? shown.first
    }

    public mutating func clear() {
        selected = []
        anchor = nil
        lead = nil
    }

    /// One place on, or a row up or down when `step` is a row. Past the last full row it goes to the last photo.
    public mutating func move(_ step: Int, extending: Bool = false, in shown: [ID]) {
        guard !shown.isEmpty else { return }
        guard let now = shown.firstIndex(where: { $0 == current }) else { return select(shown[0]) }
        // After Escape the first press shows where the person was.
        if selected.isEmpty { return select(shown[now]) }
        var next = now + step
        if abs(step) > 1, !shown.indices.contains(next) {
            let hasRowBelow = step > 0 && now / step < (shown.count - 1) / step
            next = hasRowBelow ? shown.count - 1 : now
        }
        next = min(shown.count - 1, max(0, next))
        if extending {
            if anchor == nil { anchor = shown[now] }
            extend(to: shown[next], in: shown)
        } else {
            select(shown[next])
        }
    }

    /// Drops what is no longer there. When that takes the current photo, the one after it comes next.
    public mutating func settle(in shown: [ID], before: [ID]) {
        let here = Set(shown), hadSelection = !selected.isEmpty
        selected.formIntersection(here)
        if let lead, !selected.contains(lead) { self.lead = nil }
        if let anchor, !here.contains(anchor) { self.anchor = nil }
        guard let old = current, !here.contains(old) else { return }
        let place = before.firstIndex(of: old) ?? 0
        current = before[min(place, before.count)...].first(where: here.contains) ?? before[..<min(place, before.count)].last(where: here.contains)
        if hadSelection, selected.isEmpty, let current { select(current) }
    }

    /// What a look, Auto or a crop changes.
    public func targets(in shown: [ID]) -> [ID] {
        selected.isEmpty ? shown : shown.filter(selected.contains)
    }
}

/// Another place for the selected files in the order they are sent in. Files that are apart come together.
public enum FinishReorder: Sendable {
    case earlier, later, first

    public func applied<ID: Hashable>(to list: [ID], moving ids: Set<ID>) -> [ID] {
        guard let first = list.firstIndex(where: ids.contains), let last = list.lastIndex(where: ids.contains) else { return list }
        let count = list.count(where: ids.contains)
        let place = switch self {
        case .earlier: first - 1
        case .later: last - count + 2
        case .first: 0
        }
        return Self.placed(ids, at: place, in: list)
    }

    /// Dropped on `target`, which they take the place of: it makes room towards where they came from.
    public static func dropping<ID: Hashable>(_ ids: Set<ID>, on target: ID, in list: [ID]) -> [ID] {
        guard !ids.contains(target), let to = list.firstIndex(of: target), let from = list.firstIndex(where: ids.contains) else { return list }
        let before = list[..<to].count { !ids.contains($0) }
        return placed(ids, at: from < to ? before + 1 : before, in: list)
    }

    private static func placed<ID: Hashable>(_ ids: Set<ID>, at place: Int, in list: [ID]) -> [ID] {
        var rest = list.filter { !ids.contains($0) }
        rest.insert(contentsOf: list.filter(ids.contains), at: min(rest.count, max(0, place)))
        return rest
    }
}

/// What the finishing screen calls the set: photos, videos, or both together.
public enum FinishNoun: Equatable, Sendable {
    case photos, videos, files

    public static func of(photos: Int, videos: Int) -> FinishNoun {
        if photos > 0, videos > 0 { return .files }
        return videos > 0 ? .videos : .photos
    }

    /// "1 photo", "42 files".
    public func counted(_ count: Int) -> String { "\(count) \(word(for: count))" }

    /// "Photo" for one, "Files" for more.
    public func title(for count: Int) -> String {
        let word = word(for: count)
        return word.prefix(1).uppercased() + word.dropFirst()
    }

    fileprivate func titled(_ count: Int) -> String { "\(count) \(title(for: count))" }

    private func word(for count: Int) -> String {
        switch self {
        case .photos: count == 1 ? "photo" : "photos"
        case .videos: count == 1 ? "video" : "videos"
        case .files: count == 1 ? "file" : "files"
        }
    }
}

/// The words that say what a press will do.
public enum FinishWords {
    /// "All 42 photos" or "3 selected".
    public static func scope(selected: Int, shown: Int, isChecking: Bool, noun: FinishNoun = .photos) -> String {
        if selected > 0 { return "\(selected) selected" }
        if shown == 1 { return noun.counted(1) }
        let items = noun.counted(shown)
        return isChecking ? "These \(items)" : "All \(items)"
    }

    /// For the undo list: "Film on 42 Photos".
    public static func label(_ what: String, _ count: Int, noun: FinishNoun = .photos) -> String {
        "\(what) on \(noun.titled(count))"
    }

    /// One value when every photo has it. Nil when they differ or there are none.
    public static func common<Value: Equatable>(_ values: some Sequence<Value>) -> Value? {
        var values = values.makeIterator()
        guard let first = values.next() else { return nil }
        while let next = values.next() { if next != first { return nil } }
        return first
    }
}

/// How many photos stand beside each other.
public enum FinishGrid {
    public static let spacing: CGFloat = 12
    static let tile: CGFloat = 200

    public static func columns(width: CGFloat) -> Int {
        guard width.isFinite else { return 2 }
        return max(2, Int((width + spacing) / (tile + spacing)))
    }
}

// MARK: - What is drawn first

/// Work on one photo of the grid.
public enum FinishWork: Int, Sendable {
    /// The camera's small picture, and who is in it.
    case quick
    /// New edits on a photo that is developed already.
    case redraw
    /// Developing the photo, and drawing it as it will be exported.
    case exact
    /// Whether the finished picture is too light or too dark.
    case check

    /// It develops the photo, which is slow, so only a few run at once.
    public var isHeavy: Bool { self == .exact || self == .check }
}

/// The order of the work: what is on screen, then crops that wait for it, then the next rows, then the rest. On screen
/// each tile is drawn as soon as it can be, so that none waits until all of them have been looked at.
public enum FinishQueue {
    public struct Need<ID: Sendable>: Sendable {
        public var id: ID
        public var work: FinishWork
        /// Its crop cannot be saved before the people in it are found.
        public var isAwaited: Bool
        /// Its tile has no picture yet.
        public var isBlank: Bool

        public init(_ id: ID, _ work: FinishWork, isAwaited: Bool = false, isBlank: Bool = false) {
            self.id = id
            self.work = work
            self.isAwaited = isAwaited
            self.isBlank = isBlank
        }
    }

    /// How many photos after the last one on screen are made ready.
    public static let ahead = 12

    /// The next one of `needs`, which are in the order of the grid. `heavy` allows work that develops a photo.
    public static func next<ID: Hashable>(_ needs: [Need<ID>], visible: Set<ID>, near: Set<ID>, heavy: Bool) -> Need<ID>? {
        var best: Need<ID>?, bestRank = Int.max
        for need in needs {
            guard heavy || !need.work.isHeavy else { continue }
            let rank = rank(need, isVisible: visible.contains(need.id), isNear: near.contains(need.id))
            if rank < bestRank { (best, bestRank) = (need, rank) }
        }
        return best
    }

    private static func rank<ID>(_ need: Need<ID>, isVisible: Bool, isNear: Bool) -> Int {
        if isVisible {
            switch need.work {
            case .redraw: return 0
            case .quick: return 1
            case .exact: return need.isBlank ? 1 : 3
            case .check: break
            }
        }
        if need.isAwaited, need.work == .quick { return 2 }
        return (isNear ? 4 : 8) + need.work.rawValue
    }

    /// The photos just after those on screen, and the ones just before them.
    public static func near<ID: Hashable>(_ visible: Set<ID>, in shown: [ID]) -> Set<ID> {
        guard let first = shown.firstIndex(where: visible.contains), let last = shown.lastIndex(where: visible.contains) else { return [] }
        return Set(shown[max(0, first - ahead / 2)..<first]).union(shown[(last + 1)..<min(shown.count, last + 1 + ahead)])
    }
}

// MARK: - Keys

public enum FinishCommand: Equatable, Sendable {
    public enum Direction: Sendable { case left, right, up, down }

    case move(Direction, extending: Bool)
    case reorder(FinishReorder)
    /// The solid button: Export in the grid, and the next photo in the large view.
    case main
    /// Shows the photo large, or goes back to the grid.
    case large
    case openInEditor
    /// Clears the stars, so the photo leaves the set.
    case remove
    case auto
    /// Matches the light of the others to one.
    case matchLight
    /// Switches files, the carousel or the Reel on or off.
    case make(FinishMake)
    case exportSelected
    case openReel
    case selectAll
    case undo, redo
    /// Out of the large view, then out of the selection, then out of the screen.
    case back
    case leave
    case fullScreen
}

/// A key press on the finishing screen. `list` is the one table of them, for the keys and for any guide to them.
public struct FinishKey: Equatable, Sendable {
    public var code: UInt16
    /// The character without modifiers, in lower case.
    public var character: String
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(code: UInt16, character: String = "", command: Bool = false, shift: Bool = false, option: Bool = false,
                control: Bool = false) {
        self.code = code
        self.character = character
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public enum Group: String, Sendable {
        case photos = "Photos"
        case send = "Style & Send"
        case screen = "This Screen"
    }

    public struct Entry: Sendable {
        /// The control that does the same has it too.
        public var id: String
        public var title: String
        public var group: Group
        public var action: FinishCommand
        public var chords: [ShortcutChord]
        /// What it is called together with the ones beside it that have the same row.
        public var row: String?
    }

    public static let list: [Entry] = [
        .init(id: "finish.previous", title: "Previous", group: .photos, action: .move(.left, extending: false),
              chords: [.init("left")], row: "Previous or Next"),
        .init(id: "finish.next", title: "Next", group: .photos, action: .move(.right, extending: false),
              chords: [.init("right")], row: "Previous or Next"),
        .init(id: "finish.rowAbove", title: "Row Above", group: .photos, action: .move(.up, extending: false),
              chords: [.init("up")], row: "Row Above or Below"),
        .init(id: "finish.rowBelow", title: "Row Below", group: .photos, action: .move(.down, extending: false),
              chords: [.init("down")], row: "Row Above or Below"),
        .init(id: "finish.extendLeft", title: "Extend Selection to the Left", group: .photos, action: .move(.left, extending: true),
              chords: [.init("left", .shift)], row: "Extend Selection"),
        .init(id: "finish.extendRight", title: "Extend Selection to the Right", group: .photos, action: .move(.right, extending: true),
              chords: [.init("right", .shift)], row: "Extend Selection"),
        .init(id: "finish.extendUp", title: "Extend Selection to the Row Above", group: .photos, action: .move(.up, extending: true),
              chords: [.init("up", .shift)], row: "Extend Selection"),
        .init(id: "finish.extendDown", title: "Extend Selection to the Row Below", group: .photos, action: .move(.down, extending: true),
              chords: [.init("down", .shift)], row: "Extend Selection"),
        .init(id: "finish.moveEarlier", title: "Move Earlier", group: .photos, action: .reorder(.earlier),
              chords: [.init("left", .option)], row: "Move Earlier or Later"),
        .init(id: "finish.moveLater", title: "Move Later", group: .photos, action: .reorder(.later),
              chords: [.init("right", .option)], row: "Move Earlier or Later"),
        .init(id: "finish.moveFirst", title: "Move to Front", group: .photos, action: .reorder(.first),
              chords: [.init("left", [.option, .shift])]),
        .init(id: "finish.selectAll", title: "Select All", group: .photos, action: .selectAll, chords: [.init("a", .command)]),
        .init(id: "finish.large", title: "Show Large", group: .photos, action: .large, chords: [.init("space")]),
        .init(id: "finish.edit", title: "Open in Editor", group: .photos, action: .openInEditor, chords: [.init("e")]),
        .init(id: "finish.remove", title: "Clear Stars and Leave Out", group: .photos, action: .remove, chords: [.init("x")]),

        .init(id: "finish.auto", title: "Auto On or Off", group: .send, action: .auto, chords: [.init("a")]),
        .init(id: "finish.matchLight", title: "Match Light", group: .send, action: .matchLight, chords: [.init("m")]),
        .init(id: "finish.main", title: "Press the Solid Button", group: .send, action: .main, chords: [.init("return")]),
        .init(id: "finish.makeFiles", title: "Files On or Off", group: .send, action: .make(.files), chords: [.init("1")],
              row: "Make Files, Carousel or Reel"),
        .init(id: "finish.makeCarousel", title: "Carousel On or Off", group: .send, action: .make(.carousel), chords: [.init("2")],
              row: "Make Files, Carousel or Reel"),
        .init(id: "finish.makeReel", title: "Reel On or Off", group: .send, action: .make(.reel), chords: [.init("3")],
              row: "Make Files, Carousel or Reel"),
        .init(id: "finish.exportSelected", title: "Export Only the Selected", group: .send, action: .exportSelected,
              chords: [.init("return", .shift)]),
        .init(id: "finish.openReel", title: "Open Reel in Compose", group: .send, action: .openReel, chords: [.init("r")]),
        .init(id: "finish.undo", title: "Undo", group: .send, action: .undo, chords: [.init("z", .command)], row: "Undo or Redo"),
        .init(id: "finish.redo", title: "Redo", group: .send, action: .redo, chords: [.init("z", [.command, .shift])],
              row: "Undo or Redo"),

        .init(id: "finish.back", title: "Back", group: .screen, action: .back, chords: [.init("escape")]),
        .init(id: "finish.leave", title: "Leave Style & Send", group: .screen, action: .leave, chords: [.init("w", .command)]),
        .init(id: "finish.fullScreen", title: "Full Screen", group: .screen, action: .fullScreen,
              chords: [.init("f", [.command, .control])]),
    ]

    public static func entry(for action: FinishCommand) -> Entry? { list.first { $0.action == action } }

    /// Nil: the screen has no use for the key.
    public var action: FinishCommand? {
        let chord = ShortcutChord(code: code, character: character, command: command, shift: shift, option: option, control: control)
        return Self.list.first { $0.chords.contains(chord) }?.action
    }

    /// ⌘ keys that still belong to macOS while the screen covers a project, as on the Camera page. Every other one could
    /// change the project underneath, unseen.
    public var isForSystem: Bool {
        guard command, !control else { return false }
        if option { return !shift && character == "h" }
        return shift ? ["`", "~"].contains(character) : ["q", "h", "m", "`"].contains(character)
    }
}

public extension ShortcutChord {
    /// A press on a screen that handles its own keys, such as the Camera page. `character` is without modifiers.
    init(code: UInt16, character: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) {
        let names: [UInt16: String] = [
            36: "return", 76: "return", 48: "tab", 49: "space", 53: "escape", 123: "left", 124: "right", 125: "down", 126: "up",
        ]
        var modifiers: ShortcutModifiers = []
        if command { modifiers.insert(.command) }
        if shift { modifiers.insert(.shift) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        self.init(names[code] ?? character, modifiers)
    }
}
