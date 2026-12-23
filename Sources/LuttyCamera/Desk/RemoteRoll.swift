import Foundation
import os

/// The pictures on the card of a camera in Remote Shoot mode, read through its session.
///
/// The camera answers one request at a time. Previews therefore wait here, where a cancelled one costs nothing,
/// and file copies are cut into pieces that let buttons, live view and previews through.
public final class RemoteRoll: CameraRoll {
    private let session: CameraSession
    private let cache: RollFileCache
    private let index = OSAllocatedUnfairLock(initialState: RollIndex<CardContent>())
    /// Entries looked up for items that another roll listed. A cached file can then be copied without the camera.
    private let lookedUp = OSAllocatedUnfairLock(initialState: [RollItem.ID: CardContent]())
    private let gate = PreviewGate(slots: 1)
    private let previews = PreviewMemory()
    private let patience = RollPatience()

    /// The session must be open, and stays the caller's to close.
    public init(session: CameraSession, cache: RollFileCache = .standard) {
        self.session = session
        self.cache = cache
    }

    // MARK: Listing

    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { [self] in
                do {
                    var found = RollIndex<CardContent>()
                    for day in try await session.cardDays().reversed() {
                        found.add(Self.shots(try await session.cardContents(from: day, through: day)))
                        try Task.checkCancellation()
                        index.withLock { [found] in $0 = found }
                        continuation.yield(found.items)
                    }
                    if found.items.isEmpty {
                        index.withLock { $0 = RollIndex() }
                        continuation.yield([])
                    }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func shots(_ contents: [CardContent]) -> [(item: RollItem, shot: CardContent)] {
        contents.compactMap { content in item(content).map { ($0, content) } }
    }

    /// Nil for entries that are neither a photo nor a clip.
    static func item(_ content: CardContent) -> RollItem? {
        let files = content.files.filter(\.kind.isMedia)
        guard let first = files.first, content.kind == .still || content.kind == .clip else { return nil }
        return RollItem(id: RollItem.id(name: first.stem, taken: content.created), name: first.stem,
                        kind: content.kind == .clip ? .clip : .photo, taken: content.created,
                        rating: min(5, max(0, content.rating)), isProtected: content.isProtected, hasShotMarks: content.shotMarks > 0,
                        hasRAW: files.contains { $0.kind == .raw }, hasJPEG: files.contains { $0.kind == .jpeg || $0.kind == .heif },
                        isSLog3: files.contains { $0.video?.isSLog3 == true }, bytes: files.reduce(0) { $0 + $1.size })
    }

    /// The item's entry on the card, also when another roll object listed it.
    private func find(_ item: RollItem) async throws -> CardContent {
        if let content = index.withLock({ $0[item.id] }) ?? lookedUp.withLock({ $0[item.id] }) { return content }
        let day = Self.shots(try await session.cardContents(from: item.taken, through: item.taken))
        guard let content = day.first(where: { $0.item.id == item.id })?.shot else {
            throw CameraError.card("\(item.name) is no longer on the card.")
        }
        lookedUp.withLock { $0[item.id] = content }
        return content
    }

    // MARK: Pictures

    /// Clips only have a 160 by 120 preview on this route, so both sizes give that one.
    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        let size = item.kind == .clip ? .tile : size
        if let known = previews[item.id, size] { return known }
        return try await patience.during(item.id, urgency) { try await fetch(item, size, urgency) }
    }

    private func fetch(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        try await gate.run(size, urgency) {
            if let known = previews[item.id, size] { return known }
            let content = try await find(item)
            var picture = try await session.thumbnail(content, isLarge: size == .screen)
            if size == .tile {
                let shape = content.files.first { $0.width != nil }
                picture = CardPreview.withoutBars(picture, width: shape?.width, height: shape?.height)
            }
            previews[item.id, size] = picture
            return picture
        }
    }

    public func files(_ item: RollItem, _ which: RollFile,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await patience.during(item.id) {
            try await each(item, which, progress) { [self] content, file, name, progress in
                let session = session
                return try await cache.file(item.id, name: name, size: file.size) { folder in
                    try await session.pull(file, of: content, into: folder, progress: progress).url
                }
            }
        }
    }

    public func inPlace(_ item: RollItem) async -> URL? {
        guard let content = try? await find(item) else { return nil }
        return RollFile.best.choose(from: content.files, kind: \.kind).first.flatMap { file in
            file.safeName.flatMap { cache.existing(item.id, name: $0, size: file.size) }
        }
    }

    public func fetchAhead(_ item: RollItem, keeping: Set<RollItem.ID>) async throws -> Bool {
        try await patience.quiet(for: item.id)
        let content = try await find(item)
        for file in RollFile.all.choose(from: content.files, kind: \.kind) {
            guard let name = file.safeName else { continue }
            if cache.existing(item.id, name: name, size: file.size) != nil { continue }
            guard cache.makeRoom(for: file.size, keeping: keeping) else { return false }
            let session = session, patience = patience
            _ = try await cache.file(item.id, name: name, size: file.size, priority: .utility) { folder in
                try await session.pull(file, of: content, into: folder, yielding: { try await patience.quiet(for: item.id) }).url
            }
        }
        return true
    }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await patience.during(item.id) {
            try await each(item, which, progress) { [self] content, file, name, progress in
                // The camera may be gone by now, and a file that is already here does not need it.
                if let cached = cache.existing(item.id, name: name, size: file.size) {
                    var copy = try await VerifiedCopy(from: cached)
                    copy.modified = Date(timeIntervalSince1970: Double(content.createdUTC.milliseconds) / 1000)
                    copy.ready = cached
                    return try await copy.run(into: folder, progress: progress).url
                }
                return try await session.pull(file, of: content, into: folder, progress: progress).url
            }
        }
    }

    private func each(_ item: RollItem, _ which: RollFile, _ progress: @escaping @Sendable (Double) -> Void,
                      _ body: (CardContent, CardFile, String, @escaping @Sendable (PullProgress) -> Void) async throws -> URL) async throws -> [URL] {
        let content = try await find(item)
        let files = which.choose(from: content.files, kind: \.kind)
        let all = FileProgress(total: files.reduce(0) { $0 + $1.size }, report: progress)
        var urls: [URL] = [], done: UInt64 = 0
        for file in files {
            guard let name = file.safeName else { throw CameraError.card("The camera sent a file name Lutty cannot use.") }
            urls.append(try await body(content, file, name, all.reporter(after: done)))
            done += file.size
            all.reporter(after: done)(PullProgress(bytes: 0, total: 0))
        }
        return urls
    }
}
