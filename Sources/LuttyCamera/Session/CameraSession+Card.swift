import Foundation

public struct PullProgress: Equatable, Sendable {
    public var bytes: UInt64
    public var total: UInt64
}

public struct PulledFile: Equatable, Sendable {
    public enum Outcome: String, Sendable {
        case copied
        /// Continued from an earlier, interrupted copy.
        case resumed
        /// The same file was already in the folder, so nothing was written.
        case alreadyThere
    }

    public var url: URL
    public var bytes: UInt64
    /// Nil only for `alreadyThere`, which is recognised by comparing parts of the file.
    public var sha256: String?
    public var seconds: Double
    public var outcome: Outcome
}

extension CameraSession {
    /// Sony's own app reads 3 MiB at a time. While live view runs, smaller pieces let its frames through.
    static let chunk = 3 << 20
    static let chunkDuringLiveView = 1 << 20

    // MARK: Listing

    /// The days that have pictures, oldest first.
    public func cardDays() async throws -> [CameraClock] {
        guard raw(PropertyCode.cardListReady) == 1 else {
            if raw(PropertyCode.sending) == 2 {
                throw CameraError.card("The camera is set to send photos over the network. While that is on, its card cannot be "
                    + "read by USB. Turn sending off first.")
            }
            throw CameraError.card("The card cannot be read now. Check that a card is in the camera and no menu is open.")
        }
        let reply = try await require(.captureDates, [1], step: "the card's dates", attempts: 30)
        return try CardListing.dates(reply.data).map(\.startOfDay).sorted()
    }

    /// Everything shot from the start of `first` to the end of `last`, oldest first.
    public func cardContents(from first: CameraClock, through last: CameraClock) async throws -> [CardContent] {
        let end = last.nextDay
        return try await contents(since: first.startOfDay, usesUTC: false, before: end)
            .filter { $0.created >= first.startOfDay && $0.created < end }
            .sorted { ($0.created, $0.id) < ($1.created, $1.id) }
    }

    /// Reads the list in pages of 100. The next page starts at the last entry's time, so entries that share a
    /// millisecond arrive twice and are removed by ID.
    func contents(since start: CameraClock, usesUTC: Bool, before end: CameraClock? = nil) async throws -> [CardContent] {
        // Asking an empty card for its contents left another Sony body without an answer, so the dates come first.
        if !cardHasContents { cardHasContents = try await !cardDays().isEmpty }
        guard cardHasContents else { return [] }
        var found: [CardContent] = []
        var seen: Set<UInt32> = []
        var from = start
        while true {
            let parameters = [UInt32(truncatingIfNeeded: from.milliseconds), UInt32(truncatingIfNeeded: from.milliseconds >> 32),
                              UInt32(CardListing.pageLimit), 1, usesUTC ? 0 : 1]
            let page = try CardListing.decode(try await require(.contents, parameters, step: "the card's contents", attempts: 30).data)
            let fresh = page.filter { seen.insert($0.id).inserted }
            found += fresh
            guard page.count >= CardListing.pageLimit, !fresh.isEmpty,
                  let next = page.map({ usesUTC ? $0.createdUTC : $0.created }).max(), next > from,
                  end.map({ next < $0 }) ?? true else { return found }
            from = next
            try Task.checkCancellation()
        }
    }

    /// A JPEG made by the camera: a small thumbnail, or a screen-sized picture.
    public func thumbnail(_ content: CardContent, isLarge: Bool = false) async throws -> Data {
        guard let file = content.files.first else { throw CameraError.card("The entry has no file.") }
        let image = try await require(.previewImage, [content.id, Self.handle(file), isLarge ? 2 : 1],
                                      step: "a thumbnail", priority: .bulk).data
        guard image.starts(with: [0xFF, 0xD8]) else { throw CameraError.badReply("A thumbnail is not a JPEG.") }
        return image
    }

    private static func handle(_ file: CardFile) -> UInt32 { 1 << 24 | UInt32(file.id) }

    private func read(_ file: CardFile, of content: CardContent, at offset: UInt64, count: Int) async throws -> Data {
        // Bit 31 marks the read that reaches the end of the file.
        let isLast = offset + UInt64(count) >= file.size
        let parameters = [content.id, Self.handle(file), UInt32(truncatingIfNeeded: offset),
                          UInt32(truncatingIfNeeded: offset >> 32), UInt32(count) | (isLast ? 0x8000_0000 : 0)]
        let data = try await require(.readFile, parameters, step: "reading \(file.name)", priority: .bulk, attempts: 40).data
        guard data.count == count else {
            throw CameraError.verification("\(file.name): the camera sent \(data.count) of \(count) bytes.")
        }
        return data
    }

    // MARK: Copying

    /// Copies one file into `folder` and checks it. See `VerifiedCopy` for what is promised.
    public func pull(_ file: CardFile, of content: CardContent, into folder: URL,
                     progress: (@Sendable (PullProgress) -> Void)? = nil) async throws -> PulledFile {
        try await pull(file, of: content, into: folder, yielding: nil, progress: progress)
    }

    /// With `yielding` it goes in small pieces, and calls it before each.
    func pull(_ file: CardFile, of content: CardContent, into folder: URL, yielding: (@Sendable () async throws -> Void)?,
              progress: (@Sendable (PullProgress) -> Void)? = nil) async throws -> PulledFile {
        guard let name = file.safeName else { throw CameraError.card("The camera sent a file name Lutty cannot use.") }
        let copy = VerifiedCopy(
            name: name, size: file.size,
            key: String(format: "%x-%x-%llx", content.id, Int(file.id), content.createdUTC.milliseconds),
            modified: Date(timeIntervalSince1970: Double(content.createdUTC.milliseconds) / 1000),
            piece: {
                if yielding != nil { return Self.chunkDuringLiveView }
                return await self.isLiveViewRunning ? Self.chunkDuringLiveView : Self.chunk
            },
            read: { offset, count in
                try await yielding?()
                return try await self.read(file, of: content, at: offset, count: count)
            })
        return try await copy.run(into: folder, progress: progress)
    }

    private var isLiveViewRunning: Bool { !liveSubscribers.isEmpty }
}
