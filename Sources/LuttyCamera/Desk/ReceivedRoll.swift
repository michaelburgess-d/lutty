import Foundation
import os

/// The photos a camera sent into a folder on this Mac, listed as its card would list them. It only ever reads.
public final class ReceivedRoll: CameraRoll {
    private struct Shot: Sendable {
        var item: RollItem
        var files: [VolumeRoll.File]
    }

    public let folder: URL
    private let shots = OSAllocatedUnfairLock(initialState: [RollItem.ID: Shot]())
    private let gate = PreviewGate(slots: 4)
    private let previews = PreviewMemory()

    public init(folder: URL) { self.folder = folder }

    /// Adds a file and returns its item. The RAW and the JPEG of one shot arrive one after the other and share an
    /// item. Nil for other kinds of file.
    public func add(_ url: URL) async throws -> RollItem? {
        let found = try await offThread { () -> Shot? in
            guard let item = RollItem(received: url), let kind = CardFile.Kind(fileExtension: url.pathExtension) else { return nil }
            return Shot(item: item, files: [.init(url: url, kind: kind, size: item.bytes, modified: .distantPast, isLocked: false)])
        }
        guard let found, let file = found.files.first else { return nil }
        return shots.withLock { shots in
            var item = found.item, copy = 1
            while let known = shots[item.id] {
                if known.files.contains(where: { $0.url == url }) { return known.item }
                if !known.files.contains(where: { $0.kind == file.kind }), known.item.kind == item.kind {
                    var shot = known
                    shot.files.append(file)
                    shot.item.hasRAW = known.item.hasRAW || item.hasRAW
                    shot.item.hasJPEG = known.item.hasJPEG || item.hasJPEG
                    shot.item.rating = max(known.item.rating, item.rating)
                    shot.item.bytes += item.bytes
                    shots[item.id] = shot
                    return shot.item
                }
                // Another picture with the same name from the same second.
                copy += 1
                item.id = "\(found.item.id)#\(copy)"
            }
            shots[item.id] = Shot(item: item, files: [file])
            return item
        }
    }

    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { [self] in
                do {
                    let files = try await offThread { [folder] in
                        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
                            .sorted { $0.path < $1.path }
                    }
                    for file in files { _ = try await add(file) }
                    continuation.yield(shots.withLock { $0.values.map(\.item) }.sorted { ($0.taken, $0.name) > ($1.taken, $1.name) })
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func find(_ item: RollItem, _ which: RollFile) throws -> [VolumeRoll.File] {
        guard let shot = shots.withLock({ $0[item.id] }) else { throw CameraError.card("\(item.name) has not been received.") }
        return which.choose(from: shot.files, kind: \.kind)
    }

    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        if let known = previews[item.id, size] { return known }
        return try await gate.run(size, urgency) {
            guard let file = try find(item, .quick).first else { throw CameraError.card("\(item.name) has no picture.") }
            let screen = file.kind == .movie ? try await CardPreview.screen(clip: file.url)
                : try await offThread { try CardPreview.screen(photo: file.url) }
            let picture = size == .screen ? screen
                : try await offThread { try CardPreview.reduce(screen, to: CardPreview.tileSize, name: item.name) }
            if urgency != .background { previews[item.id, size] = picture }
            return picture
        }
    }

    public func files(_ item: RollItem, _ which: RollFile,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let files = try find(item, which)
        try await offThread {
            for file in files { _ = try CardFileReader(file.url) }
        }
        progress(1)
        return files.map(\.url)
    }

    public func inPlace(_ item: RollItem) async -> URL? { try? find(item, .best).first?.url }

    /// The files are on this Mac already, so they stay where they are and nothing is kept twice.
    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await files(item, which, progress: progress)
    }
}
