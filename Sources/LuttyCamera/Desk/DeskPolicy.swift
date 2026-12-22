import Foundation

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
        case .storage: shooting == true ? .needsRemote : .pick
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

public enum RollFilter: Int, CaseIterable, Identifiable, Sendable {
    case new = 1, starred, all
    public var id: Self { self }
}

/// The card's pictures, sorted into what matters first.
public struct DeskRoll: Equatable, Sendable {
    /// Pictures taken close together, newest first.
    public struct Session: Equatable, Identifiable, Sendable {
        public var items: [RollItem]
        public var id: RollItem.ID { items.last?.id ?? "" }
        public var began: CameraClock { items.last?.taken ?? CameraClock(milliseconds: 0) }
    }

    /// A pause this long starts a new session.
    static let pause: UInt64 = 3 * 3_600_000

    public private(set) var items: [RollItem] = []
    /// What counted as new when it was first seen. It stays in view for this visit after it is delivered.
    public private(set) var new: Set<RollItem.ID> = []
    public private(set) var done: Set<RollItem.ID> = []

    public init() {}

    public mutating func replace(_ items: [RollItem], new: Set<RollItem.ID>) {
        self.items = items.sorted { ($0.taken, $0.name) > ($1.taken, $1.name) }
        self.new.formUnion(new)
        self.new.formIntersection(items.map(\.id))
    }

    /// Marks pictures that were copied, imported or dismissed.
    public mutating func markDone(_ ids: some Sequence<RollItem.ID>) { done.formUnion(ids) }

    public subscript(_ filter: RollFilter) -> [RollItem] {
        switch filter {
        case .new: return items.filter { new.contains($0.id) }
        case .starred:
            // New five-star pictures are what the camera's owner meant. Older ones show when none are new.
            let starred = items.filter { $0.rating == 5 }
            let fresh = starred.filter { new.contains($0.id) }
            return fresh.isEmpty ? starred : fresh
        case .all: return items
        }
    }

    public var newCount: Int { new.count }
    public var newStarredCount: Int { items.count { $0.rating == 5 && new.contains($0.id) } }

    /// New five-star pictures if there are any, else everything new, else the whole card with the latest session first.
    public var firstFilter: RollFilter {
        if newStarredCount > 0 { return .starred }
        return new.isEmpty ? .all : .new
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

/// The picture in view and the ones picked for delivery.
public struct DeskSelection: Equatable, Sendable {
    public private(set) var current: RollItem.ID?
    public private(set) var picked: Set<RollItem.ID> = []
    /// Where a Shift selection began.
    private var anchor: RollItem.ID?

    public init() {}

    public mutating func show(_ id: RollItem.ID?) {
        current = id
        anchor = id
    }

    public mutating func toggle(_ id: RollItem.ID) {
        if picked.remove(id) == nil { picked.insert(id) }
        show(id)
    }

    /// Picks everything from the anchor to `id`.
    public mutating func extend(to id: RollItem.ID, in items: [RollItem]) {
        let start = anchor ?? current ?? id
        guard let from = items.firstIndex(where: { $0.id == start }), let to = items.firstIndex(where: { $0.id == id }) else {
            return show(id)
        }
        picked.formUnion(items[min(from, to)...max(from, to)].map(\.id))
        current = id
        anchor = start
    }

    public mutating func move(_ step: Int, extending: Bool = false, in items: [RollItem]) {
        guard !items.isEmpty else { return }
        let now = items.firstIndex { $0.id == current }
        let next = items[min(items.count - 1, max(0, (now ?? (step > 0 ? -1 : 1)) + step))].id
        if extending { extend(to: next, in: items) } else { show(next) }
    }

    /// Drops what left the card and keeps a picture in view.
    public mutating func settle(in items: [RollItem], card: [RollItem]) {
        picked.formIntersection(card.map(\.id))
        if current == nil || !items.contains(where: { $0.id == current }) { show(items.first?.id) }
    }

    public mutating func clear() { picked = [] }

    /// A picture that just arrived comes into view only when that takes nothing out of the person's hands: Return
    /// must never copy another picture than the one they were looking at.
    public func givesWay(done: Set<RollItem.ID>) -> Bool {
        picked.isEmpty && (current.map(done.contains) ?? true)
    }

    /// What the main button acts on: the picked pictures in card order, or the one in view.
    public func targets(in card: [RollItem]) -> [RollItem] {
        card.filter { picked.isEmpty ? $0.id == current : picked.contains($0.id) }
    }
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
    case pick
    case look(Int)
    case auto
    case filter(RollFilter)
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
        guard !option, !control else { return nil }
        if command {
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
        case 49: return screen == .pick ? .pick : .shutter
        default: break
        }
        switch character {
        case "a": return .auto
        case "r" where screen == .shoot: return .record
        case "1", "2", "3":
            guard screen == .pick else { return nil }
            return Int(character).flatMap(RollFilter.init(rawValue:)).map(DeskCommand.filter)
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
