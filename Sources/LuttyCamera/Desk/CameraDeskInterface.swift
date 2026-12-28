import Foundation
import LuttyFoundation

/// How a connected camera, or its card, can be used right now. The camera's USB mode decides this.
public enum CameraLink: Hashable, Sendable {
    /// Remote Shoot: Lutty can control the camera and read its card.
    case remote
    /// Mass Storage, or the card in a reader. One device may mount more than one volume (such as internal storage and a card).
    case storage([URL])
    /// A webcam. The ID is the capture device's unique ID.
    case streaming(deviceID: String)
    /// MTP: connected, but Lutty can do nothing useful until another USB mode is chosen.
    case transferOnly

    public var storageVolumes: [URL] {
        if case let .storage(urls) = self { return urls }
        return []
    }
}

/// What a picture source can do, and the plain words used for it on screen.
public struct SourceCapabilities: Hashable, Sendable {
    /// Can switch to Shoot (live view, shutter, remote control), or show how to choose Remote Shoot.
    public var canShoot: Bool
    /// The device itself keeps star ratings on its files or card.
    public var hasCameraStars: Bool
    /// Lutty can change settings on the device (and puts them back on leave), or set up Wi-Fi sending.
    public var hasCameraSettings: Bool
    /// Uses Sony connection guidance (Remote Shoot, Imaging Edge, Wi-Fi receiving).
    public var hasConnectionHelp: Bool
    /// Pressing Return on a clip copies and verifies the original and opens it in Lutty so it can be trimmed.
    public var opensClipsInLutty: Bool
    /// Plain name in a sentence, such as "the camera", "the drone", "Photos" or "the iPhone".
    public var subject: String
    /// Where the files live, for "Nothing changes <place>." or "Everything <place>.".
    public var place: String
    /// Capitalised short name for headings and buttons, such as "Camera", "Drone", "Photos" or "iPhone".
    public var title: String

    public init(canShoot: Bool, hasCameraStars: Bool, hasCameraSettings: Bool, hasConnectionHelp: Bool,
                opensClipsInLutty: Bool = false, subject: String, place: String, title: String) {
        self.canShoot = canShoot
        self.hasCameraStars = hasCameraStars
        self.hasCameraSettings = hasCameraSettings
        self.hasConnectionHelp = hasConnectionHelp
        self.opensClipsInLutty = opensClipsInLutty
        self.subject = subject
        self.place = place
        self.title = title
    }

    /// `subject` at the start of a sentence, such as "The camera" or "The iPhone".
    public var sentenceSubject: String { subject.prefix(1).uppercased() + subject.dropFirst() }

    /// The target in a title-cased button, such as "the Camera", "the iPhone" or "Photos".
    public var waitingTarget: String { subject.hasPrefix("the ") ? "the \(title)" : title }

    public static let sony = SourceCapabilities(
        canShoot: true, hasCameraStars: true, hasCameraSettings: true, hasConnectionHelp: true,
        subject: "the camera", place: "on the card", title: "Camera"
    )

    public static let photos = SourceCapabilities(
        canShoot: false, hasCameraStars: false, hasCameraSettings: false, hasConnectionHelp: false,
        subject: "Photos", place: "in Photos", title: "Photos"
    )

    public static let iPhone = SourceCapabilities(
        canShoot: false, hasCameraStars: false, hasCameraSettings: false, hasConnectionHelp: false,
        subject: "the iPhone", place: "on the iPhone", title: "iPhone"
    )

    public static let dji = SourceCapabilities(
        canShoot: false, hasCameraStars: false, hasCameraSettings: false, hasConnectionHelp: false,
        opensClipsInLutty: true, subject: "the drone", place: "on the drone", title: "Drone"
    )
}

/// A camera or card that is connected now. Finding it opens no session and sends no command.
public struct CameraPresence: Hashable, Identifiable, Sendable {
    /// Lasts as long as this connection. A new connection gets a new ID. Never a serial number.
    public var id: UUID
    /// A name to show, such as "Sony A7C II" or the volume's name.
    public var name: String
    public var link: CameraLink
    public var capabilities: SourceCapabilities

    public init(id: UUID = UUID(), name: String, link: CameraLink, capabilities: SourceCapabilities = .sony) {
        self.id = id
        self.name = name
        self.link = link
        self.capabilities = capabilities
    }
}

/// Reports cameras and cards as they come and go.
public protocol CameraWatching: Sendable {
    /// The current list at once, then every change. More than one reader is allowed.
    func presences() -> AsyncStream<[CameraPresence]>
    /// True while a cabled device's volume is still being read or retried.
    var isCheckingVolumes: Bool { get }
}

public extension CameraWatching {
    var isCheckingVolumes: Bool { false }
}

/// One shot or clip, from either kind of source. RAW+JPEG is one item.
public struct RollItem: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case photo, clip }

    /// Made from the name and capture time, so the same picture keeps its ID when the USB mode changes.
    public var id: String
    /// The file name without its extension.
    public var name: String
    public var kind: Kind
    public var taken: CameraClock
    public var rating: Int
    public var isProtected: Bool
    public var hasShotMarks: Bool
    public var hasRAW: Bool
    public var hasJPEG: Bool
    public var hasMotion = false
    public var isSLog3: Bool
    public var bytes: UInt64
    /// Clip length in seconds when read from the file header without opening AVFoundation.
    public var durationSeconds: Double?
    /// False when the item's only file is a RAW format Lutty cannot open (such as DNG).
    public var canOpen: Bool
    /// Real UTC capture date when the source knows it (Apple Photos and iPhone).
    public var createdAt: Date?

    public init(id: String, name: String, kind: Kind, taken: CameraClock, rating: Int = 0, isProtected: Bool = false,
                hasShotMarks: Bool = false, hasRAW: Bool = false, hasJPEG: Bool = false, isSLog3: Bool = false,
                bytes: UInt64 = 0, durationSeconds: Double? = nil, canOpen: Bool = true, createdAt: Date? = nil) {
        self.id = id
        self.name = name
        self.kind = kind
        self.taken = taken
        self.rating = rating
        self.isProtected = isProtected
        self.hasShotMarks = hasShotMarks
        self.hasRAW = hasRAW
        self.hasJPEG = hasJPEG
        self.isSLog3 = isSLog3
        self.bytes = bytes
        self.durationSeconds = durationSeconds
        self.canOpen = canOpen
        self.createdAt = createdAt
    }
}

public enum RollPreview: Sendable { case tile, screen }

/// Who a preview is for. What the person waits for always goes first.
public enum RollUrgency: Sendable {
    /// The person is looking at the place where it belongs.
    case now
    /// The person is about to come to it.
    case ahead
    /// Nobody waits, as for scoring. It starts only while nothing else is wanted.
    case background
}

/// Which file of an item is wanted.
public enum RollFile: Sendable {
    /// The quickest file that gives a good picture: the JPEG when there is one, else the RAW or the clip.
    case quick
    /// The best file: the RAW when there is one, else the JPEG or the clip.
    case best
    case all
}

/// The pictures on a card, however the card is reached, or those in Photos or on an iPhone. Nothing here can change them.
public protocol CameraRoll: Sendable {
    /// Newest first. Yields the latest day quickly, then older days, each time as the complete list so far.
    func items() -> AsyncThrowingStream<[RollItem], any Error>
    /// An encoded picture, upright once its own orientation tag is applied.
    func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data
    /// Files ready to read on this Mac. A mounted card gives its own files. A remote camera copies into a
    /// private cache first, and a second request for the same file is immediate.
    func files(_ item: RollItem, _ which: RollFile,
               progress: @escaping @Sendable (Double) -> Void) async throws -> [URL]
    /// Copies and checks files. Never overwrites, and the same file again is recognised.
    func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
              progress: @escaping @Sendable (Double) -> Void) async throws -> [URL]
    /// Fetches all files of an item into the private cache before anyone asks, giving way to everything else. A copy
    /// is then immediate. False when the cache has no room left, even without everything that is not in `keeping`.
    func fetchAhead(_ item: RollItem, keeping: Set<RollItem.ID>) async throws -> Bool
    /// The best file of an item when it can be read where it is, without waiting for a copy. Only for reading at once.
    func inPlace(_ item: RollItem) async -> URL?
    /// Its files are only in iCloud. They are downloaded once the person uses the item, and not just to look at it.
    func needsDownload(_ item: RollItem) async -> Bool
}

public extension CameraRoll {
    func inPlace(_ item: RollItem) async -> URL? { nil }
    func needsDownload(_ item: RollItem) async -> Bool { false }
    func preview(_ item: RollItem, _ size: RollPreview) async throws -> Data { try await preview(item, size, .now) }
    /// Pictures that are on this Mac already need no fetching.
    func fetchAhead(_ item: RollItem, keeping: Set<RollItem.ID>) async throws -> Bool { true }
}

/// Remembers on this Mac which pictures were already dealt with, so "new" means something.
public protocol RollHistory: Sendable {
    func isNew(_ items: [RollItem]) async -> Set<RollItem.ID>
    func markHandled(_ ids: [RollItem.ID]) async
    /// Asks about them again.
    func forget(_ ids: [RollItem.ID]) async
}

/// Remembers on this Mac the marks a person gave in Lutty. They win over the camera's stars, and the card is left alone.
public protocol RollMarks: Sendable {
    /// Every mark that was chosen, also "No Stars" for a picture the camera gave five.
    func all() async -> [RollItem.ID: MediaMark]
    /// Returns at once. Nil forgets a choice, so the camera's stars count again. Later calls are saved later. `ended`
    /// hears nil once they are saved, or why they are not. They are tried again until they are.
    func save(_ changes: [RollItem.ID: MediaMark?], ended: @escaping @Sendable ((any Error)?) -> Void)
    /// Waits until everything is saved, or cannot be. For quitting.
    func finish()
}
