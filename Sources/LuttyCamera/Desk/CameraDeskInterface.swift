import Foundation

/// How a connected camera, or its card, can be used right now. The camera's USB mode decides this.
public enum CameraLink: Hashable, Sendable {
    /// Remote Shoot: Lutty can control the camera and read its card.
    case remote
    /// Mass Storage, or the card in a reader. The URL is the volume.
    case storage(URL)
    /// A webcam. The ID is the capture device's unique ID.
    case streaming(deviceID: String)
    /// MTP: connected, but Lutty can do nothing useful until another USB mode is chosen.
    case transferOnly
}

/// A camera or card that is connected now. Finding it opens no session and sends no command.
public struct CameraPresence: Hashable, Identifiable, Sendable {
    /// Lasts as long as this connection. A new connection gets a new ID. Never a serial number.
    public var id: UUID
    /// A name to show, such as "Sony A7C II" or the volume's name.
    public var name: String
    public var link: CameraLink

    public init(id: UUID = UUID(), name: String, link: CameraLink) {
        self.id = id
        self.name = name
        self.link = link
    }
}

/// Reports cameras and cards as they come and go.
public protocol CameraWatching: Sendable {
    /// The current list at once, then every change. More than one reader is allowed.
    func presences() -> AsyncStream<[CameraPresence]>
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
    public var isSLog3: Bool
    public var bytes: UInt64

    public init(id: String, name: String, kind: Kind, taken: CameraClock, rating: Int = 0, isProtected: Bool = false,
                hasShotMarks: Bool = false, hasRAW: Bool = false, hasJPEG: Bool = false, isSLog3: Bool = false,
                bytes: UInt64 = 0) {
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
    }
}

public enum RollPreview: Sendable { case tile, screen }

/// Which file of an item is wanted.
public enum RollFile: Sendable {
    /// The quickest file that gives a good picture: the JPEG when there is one, else the RAW or the clip.
    case quick
    /// The best file: the RAW when there is one, else the JPEG or the clip.
    case best
    case all
}

/// The pictures on a card, however the card is reached. Nothing here can change the card.
public protocol CameraRoll: Sendable {
    /// Newest first. Yields the latest day quickly, then older days, each time as the complete list so far.
    func items() -> AsyncThrowingStream<[RollItem], any Error>
    /// An encoded picture, upright once its own orientation tag is applied.
    func preview(_ item: RollItem, _ size: RollPreview) async throws -> Data
    /// Files ready to read on this Mac. A mounted card gives its own files. A remote camera copies into a
    /// private cache first, and a second request for the same file is immediate.
    func files(_ item: RollItem, _ which: RollFile,
               progress: @escaping @Sendable (Double) -> Void) async throws -> [URL]
    /// Copies and checks files. Never overwrites, and the same file again is recognised.
    func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
              progress: @escaping @Sendable (Double) -> Void) async throws -> [URL]
}

/// Remembers on this Mac which pictures were already dealt with, so "New" means something.
public protocol RollHistory: Sendable {
    func isNew(_ items: [RollItem]) async -> Set<RollItem.ID>
    func markHandled(_ ids: [RollItem.ID]) async
}
