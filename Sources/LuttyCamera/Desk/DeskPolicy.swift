import Foundation
import LuttyFoundation

// What the Camera Desk decides: what opens, what is shown first and what each key does. Values in, values out,
// so all of it is tested without a camera or a window. The app's `CameraDesk` carries the decisions out.

// MARK: - Connecting

/// The part of the desk that suits a connection.
public enum DeskScreen: Equatable, Sendable {
    /// Nothing is connected: what to check, and it carries on by itself.
    case connect
    case pick
    case shoot
    /// Shoot was asked for, but the card is all Lutty can reach.
    case needsRemote
    /// The camera is a webcam now.
    case webcam(deviceID: String)
    /// Connected in a mode Lutty can do nothing with.
    case transferOnly

    public var showsPictures: Bool { self == .pick || self == .shoot }
}

/// Follows connections and says when the desk may open by itself.
public struct DeskArrivals: Equatable, Sendable {
    /// The `camera.onConnect` setting.
    public enum Preference: String, CaseIterable, Sendable { case open, notice, nothing }

    public struct Surroundings: Equatable, Sendable {
        /// False when a capture, command-line, tutorial or `--project` route started Lutty.
        public var isNormalLaunch: Bool
        /// Lutty has just started and the person has not opened anything yet.
        public var isStarting: Bool
        public var hasProject: Bool
        /// Recording, streaming, exporting or in a full-screen preview.
        public var isBusy: Bool
        public var isDeskOpen: Bool

        public init(isNormalLaunch: Bool = true, isStarting: Bool = false, hasProject: Bool = false,
                    isBusy: Bool = false, isDeskOpen: Bool = false) {
            self.isNormalLaunch = isNormalLaunch
            self.isStarting = isStarting
            self.hasProject = hasProject
            self.isBusy = isBusy
            self.isDeskOpen = isDeskOpen
        }
    }

    public enum Reaction: Equatable, Sendable {
        case none
        case open(CameraPresence)
        case notice(CameraPresence)
    }

    public private(set) var presences: [CameraPresence] = []
    /// Connections already answered. One connection never opens the desk twice.
    private var answered: Set<UUID> = []
    /// Connections that arrived while Lutty was busy. They get the notice, never the desk.
    private var postponed: Set<UUID> = []

    public init() {}

    /// The connection worth using when there are several: control first, then pictures.
    public static func best(_ presences: [CameraPresence]) -> CameraPresence? {
        presences.min { rank($0.link) < rank($1.link) }
    }

    private static func rank(_ link: CameraLink) -> Int {
        switch link {
        case .remote: 0
        case .storage: 1
        case .streaming: 2
        case .transferOnly: 3
        }
    }

    public mutating func update(_ presences: [CameraPresence]) {
        self.presences = presences
        let ids = Set(presences.map(\.id))
        answered.formIntersection(ids)
        postponed.formIntersection(ids)
    }

    /// Everything connected now has been seen, for instance because the desk was opened or left by hand.
    public mutating func markAnswered() { answered.formUnion(presences.map(\.id)) }

    /// Call after `update` and whenever the surroundings change.
    public mutating func react(_ preference: Preference, _ around: Surroundings) -> Reaction {
        let new = presences.filter { !answered.contains($0.id) }
        guard let presence = Self.best(new) else { return .none }
        guard around.isNormalLaunch, preference != .nothing, !around.isDeskOpen else {
            markAnswered()
            return .none
        }
        guard !around.isBusy else {
            postponed.formUnion(new.map(\.id))
            return .none
        }
        let wasPostponed = postponed.contains(presence.id)
        markAnswered()
        guard preference == .open, !wasPostponed, around.isStarting || !around.hasProject else { return .notice(presence) }
        return .open(presence)
    }
}

public extension CameraPresence {
    /// The first screen for this connection, or the screen for a tab the person chose.
    func screen(shooting: Bool? = nil) -> DeskScreen {
        switch link {
        case .remote: shooting == false ? .pick : .shoot
        case .storage: shooting == true && capabilities.canShoot ? .needsRemote : .pick
        case .streaming(let id): .webcam(deviceID: id)
        case .transferOnly: .transferOnly
        }
    }

    /// "Sony A7C II · 14 new · 3 starred". Counts that are zero or unknown are left out.
    func notice(new: Int?, starred: Int?) -> String {
        var parts = [name]
        if let new, new > 0 { parts.append("\(new) new") }
        if let starred, starred > 0 { parts.append("\(starred) starred") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - What is on the card

/// What scoring found out about a picture.
public struct RollScore: Equatable, Sendable {
    /// Higher is better. For choosing the best of a burst, and never shown.
    public var value: Float
    /// Blurred, badly exposed or not really a photo.
    public var isWeak: Bool
    /// What is wrong, in a word or two. Nil when nothing is.
    public var problem: String?
    /// Where to look closely, from 0 to 1 with the origin at the lower left: the focus point or the eyes.
    public var closeUp: CGPoint?

    public init(value: Float, isWeak: Bool = false, problem: String? = nil, closeUp: CGPoint? = nil) {
        self.value = value
        self.isWeak = isWeak
        self.problem = problem
        self.closeUp = closeUp
    }
}

/// The card's pictures with what was decided about them, sorted into what matters first.
public struct DeskRoll: Equatable, Sendable {
    public typealias Row = PickRow<RollItem.ID>

    /// Pictures taken close together, newest first.
    public struct Session: Equatable, Identifiable, Sendable {
        public var items: [RollItem]
        public var id: RollItem.ID { items.last?.id ?? "" }
        public var began: CameraClock { items.last?.taken ?? CameraClock(milliseconds: 0) }
    }

    /// A pause this long starts a new session.
    static let pause: UInt64 = 3 * 3_600_000

    /// Newest first.
    public private(set) var items: [RollItem] = []
    /// What counted as new when it was first seen. It stays in view for this visit after it is delivered.
    public private(set) var new: Set<RollItem.ID> = []
    public private(set) var done: Set<RollItem.ID> = []
    /// Marks given in Lutty. The camera's stars count for the rest.
    public private(set) var chosen: [RollItem.ID: MediaMark] = [:]
    public private(set) var scores: [RollItem.ID: RollScore] = [:]
    /// The burst each picture belongs to, when it has more than one.
    public private(set) var bursts: [RollItem.ID: String] = [:]
    private var places: [RollItem.ID: Int] = [:]

    public init() {}

    public mutating func replace(_ items: [RollItem], new: Set<RollItem.ID>) {
        self.items = items.sorted { ($0.taken, $0.name) > ($1.taken, $1.name) }
        places = Dictionary(self.items.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.new.formUnion(new)
        self.new = self.new.filter { places[$0] != nil }
    }

    /// Marks pictures that were copied or imported.
    public mutating func markDone(_ ids: some Sequence<RollItem.ID>) { done.formUnion(ids) }

    /// Nothing to decide about these any more.
    public mutating func markSeen(_ ids: some Sequence<RollItem.ID>) {
        done.formUnion(ids)
        new.subtract(ids)
    }

    /// A picture dealt with before that gets five stars now is wanted again.
    public mutating func markNew(_ ids: some Sequence<RollItem.ID>) { new.formUnion(ids) }

    /// Nil forgets the choice, so the camera's stars count again.
    public mutating func choose(_ changes: [RollItem.ID: MediaMark?]) {
        for (id, mark) in changes { chosen[id] = mark }
    }

    public mutating func score(_ scores: [RollItem.ID: RollScore], bursts: [RollItem.ID: String]) {
        self.scores = scores
        self.bursts = bursts
    }

    // MARK: Asking

    public subscript(_ id: RollItem.ID) -> RollItem? { places[id].map { items[$0] } }
    public func place(_ id: RollItem.ID) -> Int { places[id] ?? .max }

    public func mark(_ item: RollItem) -> MediaMark { MediaMark(chosen: chosen[item.id], cameraStars: item.rating) }
    public func mark(_ id: RollItem.ID) -> MediaMark { self[id].map(mark) ?? .unmarked }

    /// All pictures of its burst, newest first, or just itself.
    public func burst(of id: RollItem.ID) -> [RollItem.ID] {
        guard let burst = bursts[id] else { return [id] }
        return items.lazy.map(\.id).filter { bursts[$0] == burst }
    }

    /// The five-star pictures of this visit: the new ones, or the older ones when none are new.
    public var fiveStars: [RollItem] {
        let all = items.filter { mark($0) == .pick }, fresh = all.filter { new.contains($0.id) }
        return fresh.isEmpty ? all : fresh
    }

    public var newCount: Int { new.count }
    public var newFiveStarCount: Int { items.count { new.contains($0.id) && mark($0) == .pick } }

    /// The rows of a pile. With what is `shown` and the picture in view, nothing moves under the person's hands: see
    /// `PickOrder`. The picture in view stays in its place until the person moves on, also when it left the pile.
    public func rows(_ pile: PickPile, shown: [Row] = [], current: RollItem.ID? = nil) -> [Row] {
        let candidates = (pile == .picks ? fiveStars : items).map { item in
            let score = scores[item.id]
            return PickCandidate(item.id, mark: mark(item), cameraStars: item.rating, burst: bursts[item.id], score: score?.value,
                                 isWeak: score?.isWeak ?? false, isHandled: !new.contains(item.id))
        }
        var rows = PickOrder.rows(pile, of: candidates, shown: shown, current: current)
        guard let current, places[current] != nil, let was = shown.firstIndex(where: { $0.members.contains(current) }) else { return rows }
        if let now = rows.firstIndex(where: { $0.members.contains(current) }) {
            // A better picture of the burst may be known by now, but this is the one on screen.
            rows[now].members = [current] + rows[now].members.filter { $0 != current }
            rows[now].id = current
        } else {
            let places = Dictionary(rows.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            let before = shown[..<was].last { places[$0.id] != nil }.flatMap { places[$0.id] }
            var row = shown[was]
            row.id = current
            row.members = [current]
            rows.insert(row, at: before.map { $0 + 1 } ?? 0)
        }
        return rows
    }

    /// The new five-star pictures if there are any, else what is still to review, else the whole card.
    public var firstPile: PickPile {
        if newFiveStarCount > 0 { return .picks }
        return rows(.review).isEmpty ? .all : .review
    }

    public static func sessions(_ items: [RollItem]) -> [Session] {
        var sessions: [Session] = []
        for item in items {
            if let last = sessions.last?.items.last,
               max(last.taken, item.taken).milliseconds - min(last.taken, item.taken).milliseconds < pause {
                sessions[sessions.count - 1].items.append(item)
            } else {
                sessions.append(Session(items: [item]))
            }
        }
        return sessions
    }

    /// "Today 14:02", "Yesterday 09:30" or "12 Dec 18:45", in the camera's own time.
    public static func title(_ clock: CameraClock, now: CameraClock) -> String {
        let time = clock.description.dropFirst(11).prefix(5)
        let days = Int64(clamping: now.startOfDay.milliseconds) - Int64(clamping: clock.startOfDay.milliseconds)
        switch days {
        case 0: return "Today \(time)"
        case 86_400_000: return "Yesterday \(time)"
        default:
            let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
            let parts = clock.dayDescription.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3, months.indices.contains(parts[1] - 1) else { return clock.dayDescription }
            let year = now.dayDescription.hasPrefix(String(parts[0])) ? "" : " \(parts[0])"
            return "\(parts[2]) \(months[parts[1] - 1])\(year) \(time)"
        }
    }
}

/// Where the files of each picture come from. One that the camera sent over the network and one on its card can be the
/// same shot, but the camera may have sent only the JPEG of a RAW+JPEG pair.
public struct DeskSources: Sendable {
    public private(set) var card: (any CameraRoll)?
    private var listed: Set<RollItem.ID> = []
    private var received: [RollItem.ID: (item: RollItem, roll: any CameraRoll)] = [:]

    public init() {}

    public mutating func use(card: (any CameraRoll)?) {
        self.card = card
        listed = []
    }

    /// What the card lists. Until the list is complete, what an earlier reading found still counts.
    public mutating func list(_ items: [RollItem], isComplete: Bool) {
        let ids = Set(items.map(\.id))
        listed = isComplete ? ids : listed.union(ids)
    }

    public mutating func receive(_ items: [RollItem], in roll: any CameraRoll) {
        for item in items { received[item.id] = (item, roll) }
    }

    /// Received pictures that are not in `items`.
    public func received(without items: [RollItem]) -> [RollItem] {
        let ids = Set(items.map(\.id))
        return received.values.map(\.item).filter { !ids.contains($0.id) }
    }

    public func isReceived(_ id: RollItem.ID) -> Bool { received[id] != nil }

    /// For previews and quick delivery: the copy on this Mac when there is one.
    public func quick(_ id: RollItem.ID) -> (any CameraRoll)? { received[id]?.roll ?? card }

    /// For importing: the card whenever it lists the picture, because only the card surely has all its files.
    public func originals(_ id: RollItem.ID) -> (any CameraRoll)? { listed.contains(id) ? card : received[id]?.roll ?? card }

    /// Importing copies nothing, because the received files are all there is.
    public func isInPlace(_ id: RollItem.ID) -> Bool { !listed.contains(id) && received[id] != nil }
}

/// The pile on screen: its rows in order, and the bursts that were opened.
public struct DeskPile: Equatable, Sendable {
    /// One place in the filmstrip.
    public struct Picture: Equatable, Identifiable, Sendable {
        public var id: RollItem.ID
        /// How many pictures it stands for: more than one for a burst nobody opened.
        public var count: Int
    }

    public private(set) var rows: [DeskRoll.Row] = []
    public private(set) var pictures: [Picture] = []
    private var opened: Set<RollItem.ID> = []
    /// The row of every picture, also of the ones a closed burst keeps out of sight.
    private var row: [RollItem.ID: Int] = [:]
    private var place: [RollItem.ID: Int] = [:]

    public init() {}

    public mutating func show(_ rows: [DeskRoll.Row], in roll: DeskRoll) {
        self.rows = rows
        pictures = rows.flatMap { row in
            guard isOpen(row) else { return [Picture(id: row.id, count: row.members.count)] }
            return row.members.sorted { roll.place($0) < roll.place($1) }.map { Picture(id: $0, count: 1) }
        }
        row = [:]
        for (index, entry) in rows.enumerated() { for member in entry.members { row[member] = index } }
        place = Dictionary(pictures.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    public mutating func open(_ burst: [RollItem.ID]) { opened.formUnion(burst) }

    public func isOpen(_ row: DeskRoll.Row) -> Bool { row.members.count > 1 && !opened.isDisjoint(with: row.members) }
    public func row(of id: RollItem.ID) -> DeskRoll.Row? { row[id].map { rows[$0] } }
    public func contains(_ id: RollItem.ID) -> Bool { place[id] != nil }

    /// The picture `step` rows away, or the last one there is.
    public func moved(from id: RollItem.ID?, by step: Int) -> RollItem.ID? {
        guard !rows.isEmpty else { return nil }
        guard let now = id.flatMap({ row[$0] }) else { return rows.first?.id }
        let next = min(rows.count - 1, max(0, now + step))
        return next == now ? id : rows[next].id
    }

    /// The next place in the filmstrip, also inside an opened burst.
    public func neighbour(of id: RollItem.ID, by step: Int) -> RollItem.ID? {
        place[id].map { $0 + step }.flatMap { pictures.indices.contains($0) ? pictures[$0].id : nil }
    }

    /// Where to go once `ids` are decided: the next picture after them, or the last one before them.
    public func next(after ids: Set<RollItem.ID>) -> RollItem.ID? {
        guard let last = ids.compactMap({ place[$0] }).max() else { return nil }
        return pictures[(last + 1)...].first { !ids.contains($0.id) }?.id ?? pictures[..<last].last { !ids.contains($0.id) }?.id
    }

    /// The pictures to have ready: several ahead in the direction of travel and one behind, nearest first.
    public func near(_ id: RollItem.ID, going direction: Int, ahead: Int = 6) -> [RollItem.ID] {
        guard let now = place[id] else { return [] }
        let step = direction < 0 ? -1 : 1
        return ((1...ahead).map { now + $0 * step } + [now - step]).filter(pictures.indices.contains).map { pictures[$0].id }
    }

    /// Everything from one picture to another, in the order of the filmstrip.
    public func between(_ one: RollItem.ID, _ other: RollItem.ID) -> [RollItem.ID] {
        guard let from = place[one], let to = place[other] else { return [] }
        return pictures[min(from, to)...max(from, to)].map(\.id)
    }
}

/// The marks of this visit, for undo.
public struct DeskMarkHistory: Sendable {
    public struct Step: Equatable, Sendable {
        /// Nil: nothing was chosen in Lutty.
        public var before: [RollItem.ID: MediaMark?]
        public var after: [RollItem.ID: MediaMark?]
        /// Dealt with on an earlier visit, and wanted again since this step.
        public var returned: Set<RollItem.ID>
        public var current: RollItem.ID
        public var pile: PickPile
    }

    private static let limit = 500
    private var done: [Step] = [], undone: [Step] = []

    public init() {}

    public var canUndo: Bool { !done.isEmpty }
    public var canRedo: Bool { !undone.isEmpty }

    /// Nil when nothing changes.
    public mutating func record(_ mark: MediaMark, on ids: [RollItem.ID], in roll: DeskRoll, current: RollItem.ID, pile: PickPile) -> Step? {
        let changed = ids.filter { roll.mark($0) != mark }
        guard !changed.isEmpty else { return nil }
        let step = Step(before: Dictionary(uniqueKeysWithValues: changed.map { ($0, roll.chosen[$0]) }),
                        after: Dictionary(uniqueKeysWithValues: changed.map { ($0, .some(mark)) }),
                        returned: mark == .pick ? Set(changed).subtracting(roll.new) : [], current: current, pile: pile)
        done.append(step)
        done.removeFirst(max(0, done.count - Self.limit))
        undone = []
        return step
    }

    public mutating func undo() -> Step? {
        guard let step = done.popLast() else { return nil }
        undone.append(step)
        return step
    }

    public mutating func redo() -> Step? {
        guard let step = undone.popLast() else { return nil }
        done.append(step)
        return step
    }
}

/// When to try again to have the camera report new photos.
public struct DeskCaptureRetry: Sendable {
    public struct Conditions: Equatable, Sendable {
        public var hasCard: Bool, isSending: Bool
        public init(hasCard: Bool, isSending: Bool) {
            self.hasCard = hasCard
            self.isSending = isSending
        }

        /// Without a card, or while the camera sends over the network, only a change can help.
        var isHopeful: Bool { hasCard && !isSending }
    }

    private static let waits = [Duration.seconds(3), .seconds(10)]
    private var conditions: Conditions?
    private var failures = 0
    public private(set) var hasFailed = false

    public init() {}

    /// Whether this failure is news, and how long to wait before trying again without any change. Nil stops trying.
    public mutating func failed() -> (isNews: Bool, wait: Duration?) {
        let isNews = !hasFailed
        hasFailed = true
        failures += 1
        guard conditions?.isHopeful == true, failures <= Self.waits.count else { return (isNews, nil) }
        return (isNews, Self.waits[failures - 1])
    }

    /// True when the camera's state has changed so that trying again makes sense now.
    public mutating func changed(to new: Conditions) -> Bool {
        guard new != conditions else { return false }
        conditions = new
        failures = 0
        return hasFailed && new.isHopeful
    }

    public mutating func started() {
        hasFailed = false
        failures = 0
    }
}

/// Settings that one session could not put back on the camera, kept until a later one does.
public struct DeskLeftovers: Sendable {
    public private(set) var settings: UnrestoredSettings?

    public init() {}

    /// Takes over what a closed session left. Returns what to tell the person: nothing while another session is about
    /// to put it right.
    public mutating func closed(_ left: UnrestoredSettings, isNextOpening: Bool) -> [String]? {
        settings = left.isEmpty ? nil : left
        return isNextOpening ? nil : settings?.descriptions
    }

    /// The next session has them now, and reports them itself if it fails as well.
    public mutating func handOver() { settings = nil }
}

/// The picture in view, and the ones a Shift selection adds to it. Every key acts on both.
public struct DeskSelection: Equatable, Sendable {
    public private(set) var current: RollItem.ID?
    /// Empty unless more than one picture is selected.
    public private(set) var range: Set<RollItem.ID> = []
    /// Where the Shift selection began.
    private var anchor: RollItem.ID?

    public init() {}

    public mutating func show(_ id: RollItem.ID?) {
        current = id
        anchor = id
        range = []
    }

    /// Selects everything from the anchor to `id`.
    public mutating func extend(to id: RollItem.ID, in pile: DeskPile) {
        let start = anchor.flatMap { pile.contains($0) ? $0 : nil } ?? current ?? id
        let between = pile.between(start, id)
        guard !between.isEmpty else { return show(id) }
        current = id
        anchor = start
        range = between.count > 1 ? Set(between) : []
    }

    /// Drops what left the pile and keeps a picture in view.
    public mutating func settle(in pile: DeskPile) {
        range = range.filter(pile.contains)
        if range.count < 2 { range = [] }
        guard let current, pile.contains(current) else { return show(pile.pictures.first?.id) }
    }

    /// A picture that just arrived comes into view only when that takes nothing out of the person's hands: Return
    /// must never copy another picture than the one they were looking at.
    public func givesWay(done: Set<RollItem.ID>) -> Bool { range.isEmpty && (current.map(done.contains) ?? true) }

    /// The selected pictures, or the one in view.
    public var targets: Set<RollItem.ID> { range.isEmpty ? current.map { [$0] } ?? [] : range }
}

// MARK: - Delivery

/// Where a picture can go. The last one used is the main button.
public enum DeskDestination: String, CaseIterable, Identifiable, Sendable {
    case whatsApp = "whatsapp"
    case whatsAppHD = "whatsapp-hd"
    case instagramPost = "instagram-post"
    case instagramStory = "instagram-story"
    case share
    case photos
    case importFiles = "import"
    case openInLutty = "open"

    public var id: Self { self }

    /// The button's words. More than one picture is always counted.
    public func title(count: Int) -> String {
        let number = count > 1 ? "\(count) " : ""
        switch self {
        case .whatsApp: return "Copy \(number)for WhatsApp"
        case .whatsAppHD: return "Copy \(number)for WhatsApp HD"
        case .instagramPost: return "Copy \(number)for Instagram"
        case .instagramStory: return "Copy \(number)for Instagram Story"
        case .share: return count > 1 ? "Share \(count)…" : "Share…"
        case .photos: return "Save \(number)to Photos"
        case .importFiles: return count > 1 ? "Import \(count)" : "Import"
        case .openInLutty: return "Open \(number)in Lutty"
        }
    }

    public var detail: String {
        switch self {
        case .whatsApp: "A clean 1600 px photo on the clipboard, ready to paste into a chat."
        case .whatsAppHD: "The same at 4096 px, for WhatsApp's HD option."
        case .instagramPost: "1080 px wide and cropped to 4:5. The crop is shown first."
        case .instagramStory: "1080 px wide and cropped to 9:16. The crop is shown first."
        case .share: "AirDrop, Messages, Mail and the other apps in the share menu."
        case .photos: "Full size into Photos, so iCloud takes it to your iPhone."
        case .importFiles: "A checked copy of the original files on this Mac."
        case .openInLutty: "Import, then a project with this look and crop already set."
        }
    }

    public var symbol: String {
        switch self {
        case .whatsApp, .whatsAppHD, .instagramPost, .instagramStory: "doc.on.clipboard"
        case .share: "square.and.arrow.up"
        case .photos: "photo.on.rectangle"
        case .importFiles: "square.and.arrow.down"
        case .openInLutty: "slider.horizontal.3"
        }
    }

    /// The crop this destination needs, which is shown before anything is copied.
    public var crop: DeskCrop? {
        switch self {
        case .instagramPost: .portrait
        case .instagramStory: .story
        default: nil
        }
    }

    /// Takes the original files instead of a finished picture.
    public var takesOriginals: Bool { self == .importFiles || self == .openInLutty }

    /// The destination Return runs for `targets` on a source with `capabilities`.
    /// On a drone (`opensClipsInLutty`), Return on clips copies and checks the original and opens it in Lutty.
    public static func primary(chosen: DeskDestination, targets: [RollItem], capabilities: SourceCapabilities) -> DeskDestination {
        guard capabilities.opensClipsInLutty, !targets.isEmpty, targets.allSatisfy({ $0.kind == .clip }) else { return chosen }
        return .openInLutty
    }
}

public enum DeskCrop: String, CaseIterable, Identifiable, Sendable {
    case none, portrait = "4:5", story = "9:16"
    public var id: Self { self }
}

public extension RollItem {
    /// Auto is measured for RAW and log. A camera JPEG already has the camera's own correction.
    var startsWithAuto: Bool { kind == .clip ? isSLog3 : !hasJPEG }
}

// MARK: - Keys

public enum DeskCommand: Equatable, Sendable {
    case move(Int, extending: Bool)
    /// To another picture of the same burst.
    case step(Int)
    /// Marks and, except for clearing, moves on.
    case mark(MediaMark)
    /// Switches five stars and stays.
    case toggleStars
    case undo
    case redo
    /// Until the key is let go.
    case closeLook
    case look(Int)
    case auto
    case pile(PickPile)
    /// The one solid button on the screen.
    case main
    case deliver(DeskDestination)
    case switchScreen
    case shutter
    case record
    /// The window itself, not the project's Full Screen Preview, which has the same key.
    case fullScreen
    case leave
}

public struct DeskKey: Equatable, Sendable {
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

    /// What the key does on this screen. Nil: the desk has no use for it.
    public func command(on screen: DeskScreen) -> DeskCommand? {
        if command, control, !option, !shift, character == "f" { return .fullScreen }
        guard !control else { return nil }
        if option {
            guard screen == .pick, !command, !shift else { return nil }
            return code == 123 ? .step(-1) : code == 124 ? .step(1) : nil
        }
        if command {
            if screen == .pick, character == "z" { return shift ? .redo : .undo }
            guard !shift else { return nil }
            // It closes what is in front, which is the desk and not the project under it.
            if character == "w" { return .leave }
            guard screen.showsPictures else { return nil }
            switch character {
            case "c": return .deliver(.whatsApp)
            case "s": return .deliver(.importFiles)
            case "o": return .deliver(.openInLutty)
            default: return nil
            }
        }
        switch code {
        case 53: return .leave
        case 36, 76: return .main
        case 48: return screen.showsPictures || screen == .needsRemote ? .switchScreen : nil
        default: break
        }
        guard screen.showsPictures else { return nil }
        switch code {
        case 126: return .look(-1)
        case 125: return .look(1)
        case 123 where screen == .pick: return .move(-1, extending: shift)
        case 124 where screen == .pick: return .move(1, extending: shift)
        case 49: return screen == .pick ? .toggleStars : .shutter
        default: break
        }
        switch character {
        case "a": return .auto
        case "r" where screen == .shoot: return .record
        default: break
        }
        guard screen == .pick else { return nil }
        switch character {
        case "p", "5": return .mark(.pick)
        case "x": return .mark(.reject)
        case "u", "0": return .mark(.unmarked)
        case "z": return .closeLook
        case "1", "2", "3": return Int(character).flatMap(PickPile.init(rawValue:)).map(DeskCommand.pile)
        default: return nil
        }
    }

    /// ⌘ keys that still belong to macOS while the desk covers a project: quit, hide, hide others, minimise and the
    /// other windows. Every other one could change the project underneath, unseen, so the modifiers count too:
    /// ⇧⌘H and ⇧⌘M are Lutty's own.
    public var isForSystem: Bool {
        guard command, !control else { return false }
        if option { return !shift && character == "h" }
        return shift ? ["`", "~"].contains(character) : ["q", "h", "m", "`"].contains(character)
    }
}

/// The desk's keys as a list, for the shortcut guide and for the controls that name their key. A screen lists only the
/// keys that `command(on:)` really answers there, so the list cannot promise anything else.
extension DeskKey {
    public enum Group: String, Sendable {
        case shoot = "Shoot"
        case choose = "Choose Pictures"
        case send = "Look and Send"
        case page = "Camera Page"
    }

    public struct Entry: Equatable, Sendable {
        /// The control that does the same has it too.
        public var id: String
        public var title: String
        public var group: Group
        public var command: DeskCommand
        public var keys: [DeskKey]
        /// What it is called together with the ones beside it that have the same row.
        public var row: String?
        /// It works only while it is held.
        public var holds = false
    }

    /// For a key known by its character, wherever the keyboard has it.
    private init(_ character: String, command: Bool = false, shift: Bool = false, control: Bool = false) {
        self.init(code: .max, character: character, command: command, shift: shift, control: control)
    }

    static let table: [Entry] = [
        .init(id: "camera.photo", title: "Take Photo", group: .shoot, command: .shutter, keys: [.init(code: 49)]),
        .init(id: "camera.record", title: "Record", group: .shoot, command: .record, keys: [.init("r")]),

        .init(id: "camera.star", title: "Five Stars and Move On", group: .choose, command: .mark(.pick),
              keys: [.init("p"), .init("5")]),
        .init(id: "camera.reject", title: "Reject and Move On", group: .choose, command: .mark(.reject), keys: [.init("x")]),
        .init(id: "camera.clear", title: "Clear Stars or Reject", group: .choose, command: .mark(.unmarked),
              keys: [.init("u"), .init("0")]),
        .init(id: "camera.toggleStars", title: "Five Stars On or Off", group: .choose, command: .toggleStars, keys: [.init(code: 49)]),
        .init(id: "camera.closeLook", title: "Look Closely (Hold)", group: .choose, command: .closeLook, keys: [.init("z")], holds: true),
        .init(id: "camera.previous", title: "Previous Picture", group: .choose, command: .move(-1, extending: false),
              keys: [.init(code: 123)], row: "Previous or Next Picture"),
        .init(id: "camera.next", title: "Next Picture", group: .choose, command: .move(1, extending: false),
              keys: [.init(code: 124)], row: "Previous or Next Picture"),
        .init(id: "camera.extendPrevious", title: "Extend Selection to Previous", group: .choose, command: .move(-1, extending: true),
              keys: [.init(code: 123, shift: true)], row: "Extend Selection to Previous or Next"),
        .init(id: "camera.extendNext", title: "Extend Selection to Next", group: .choose, command: .move(1, extending: true),
              keys: [.init(code: 124, shift: true)], row: "Extend Selection to Previous or Next"),
        .init(id: "camera.previousInBurst", title: "Previous in Burst", group: .choose, command: .step(-1),
              keys: [.init(code: 123, option: true)], row: "Previous or Next in Burst"),
        .init(id: "camera.nextInBurst", title: "Next in Burst", group: .choose, command: .step(1),
              keys: [.init(code: 124, option: true)], row: "Previous or Next in Burst"),
        .init(id: "camera.pile.fiveStar", title: "Show Five-Star Pictures", group: .choose, command: .pile(.picks),
              keys: [.init("1")], row: "Show Five-Star, to Review or All Pictures"),
        .init(id: "camera.pile.review", title: "Show Pictures to Review", group: .choose, command: .pile(.review),
              keys: [.init("2")], row: "Show Five-Star, to Review or All Pictures"),
        .init(id: "camera.pile.all", title: "Show All Pictures", group: .choose, command: .pile(.all),
              keys: [.init("3")], row: "Show Five-Star, to Review or All Pictures"),
        .init(id: "camera.undo", title: "Undo", group: .choose, command: .undo, keys: [.init("z", command: true)], row: "Undo or Redo"),
        .init(id: "camera.redo", title: "Redo", group: .choose, command: .redo, keys: [.init("z", command: true, shift: true)],
              row: "Undo or Redo"),

        .init(id: "camera.previousLook", title: "Previous Look", group: .send, command: .look(-1), keys: [.init(code: 126)],
              row: "Previous or Next Look"),
        .init(id: "camera.nextLook", title: "Next Look", group: .send, command: .look(1), keys: [.init(code: 125)],
              row: "Previous or Next Look"),
        .init(id: "camera.auto", title: "Auto Adjust On or Off", group: .send, command: .auto, keys: [.init("a")]),
        .init(id: "camera.main", title: "Press the Solid Button", group: .send, command: .main, keys: [.init(code: 36)]),
        .init(id: "camera.whatsApp", title: "Copy for WhatsApp", group: .send, command: .deliver(.whatsApp),
              keys: [.init("c", command: true)]),
        .init(id: "camera.import", title: "Import", group: .send, command: .deliver(.importFiles), keys: [.init("s", command: true)]),
        .init(id: "camera.openInLutty", title: "Open in Lutty", group: .send, command: .deliver(.openInLutty),
              keys: [.init("o", command: true)]),

        .init(id: "camera.switchScreen", title: "Pick or Shoot", group: .page, command: .switchScreen, keys: [.init(code: 48)]),
        .init(id: "camera.leave", title: "Leave Camera", group: .page, command: .leave, keys: [.init(code: 53), .init("w", command: true)]),
        .init(id: "camera.fullScreen", title: "Full Screen", group: .page, command: .fullScreen,
              keys: [.init("f", command: true, control: true)]),
    ]

    /// Every key that does something on this screen.
    public static func list(on screen: DeskScreen) -> [Entry] {
        table.compactMap { entry in
            let keys = entry.keys.filter { $0.command(on: screen) == entry.command }
            guard !keys.isEmpty else { return nil }
            var listed = entry
            listed.keys = keys
            return listed
        }
    }

    /// Nil: only a control does this.
    public static func entry(for command: DeskCommand) -> Entry? { table.first { $0.command == command } }
}

// MARK: - Exposure

/// Turns the camera's own list of values into short words for the exposure row.
public enum DeskReadout {
    public static func value(_ setting: CameraSetting, _ value: String) -> String {
        guard !value.isEmpty else { return "–" }
        switch setting {
        case .iso: return value == "auto" ? "Auto ISO" : value
        case .shutter, .aperture: return value == "bulb" ? "Bulb" : value
        case .exposureCompensation: return value == "0" ? "±0" : value.replacingOccurrences(of: "-", with: "−")
        case .whiteBalance:
            let names = ["auto": "Auto WB", "temperature": "Kelvin", "fluorescent-warm": "Fluorescent warm",
                         "fluorescent-cool": "Fluorescent cool", "fluorescent-day": "Fluorescent day",
                         "fluorescent-daylight": "Fluorescent daylight"]
            return names[value] ?? plain(value)
        default: return plain(value)
        }
    }

    private static func plain(_ value: String) -> String {
        let words = value.replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// "1 h 12 min" or "48 min" of movie space.
    public static func movieSpace(_ seconds: Int) -> String {
        let minutes = max(0, seconds) / 60
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min" : "\(minutes) min"
    }

    public static func recordingTime(_ seconds: Int) -> String {
        let seconds = max(0, seconds)
        let clock = String(format: "%02d:%02d", seconds / 60 % 60, seconds % 60)
        return seconds >= 3600 ? "\(seconds / 3600):\(clock)" : clock
    }
}

extension CapturedShot {
    /// The shot as the card lists it, or nil until it does.
    public var item: RollItem? { content.flatMap(RemoteRoll.item) }
}
