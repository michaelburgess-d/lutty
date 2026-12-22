import Foundation
import os

/// The pictures on a mounted card: the camera in Mass Storage mode, or its card in a reader. It only ever reads.
///
/// Photos come from `DCIM` and clips from `PRIVATE/M4ROOT/CLIP`. The proxies in `SUB` and the pictures in `THMBNL`
/// belong to clips, so they are not items.
public final class VolumeRoll: CameraRoll {
    struct File: Sendable {
        var url: URL
        var kind: CardFile.Kind
        var size: UInt64
        var modified: Date
        var isLocked: Bool
    }

    /// Files in one folder with the same name apart from the extension.
    struct Group: Sendable {
        var stem: String
        var files: [File]
        var sidecar: URL?
        var modified: Date { files.map(\.modified).max() ?? .distantPast }
    }

    typealias Found = (item: RollItem, shot: [File])

    private static let firstBatch = 64
    private static let largestBatch = 1024
    /// A camera writes the two files of a RAW+JPEG shot within this time.
    private static let pairGap: TimeInterval = 10

    public let volume: URL
    private let index = OSAllocatedUnfairLock(initialState: RollIndex<[File]>())
    private let gate = PreviewGate(slots: 4)
    private let previews = PreviewMemory()

    public init(volume: URL) { self.volume = volume }

    // MARK: Listing

    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { [self] in
                do {
                    // File dates only decide what is read first. The order shown comes from the pictures themselves.
                    var groups = try await offThread { try self.groups() }.sorted { ($0.modified, $0.stem) > ($1.modified, $1.stem) }[...]
                    var found = RollIndex<[File]>(), size = Self.firstBatch
                    while !groups.isEmpty {
                        let batch = Array(groups.prefix(size))
                        groups = groups.dropFirst(size)
                        found.add(try await offThread { try self.read(batch) })
                        try Task.checkCancellation()
                        index.withLock { [found] in $0 = found }
                        continuation.yield(found.items)
                        size = min(size * 4, Self.largestBatch)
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

    /// Every photo and clip by folder and name. Reads folders only.
    func groups(named stem: String? = nil) throws -> [Group] {
        var groups: [Group] = []
        var folders = try CardFolder.entries(volume.appending(path: "DCIM"), on: volume).filter(\.isFolder).map(\.url)
        folders.append(volume.appending(path: "PRIVATE/M4ROOT/CLIP"))
        for folder in folders {
            var byStem: [String: [File]] = [:], sidecars: [String: URL] = [:]
            for entry in try CardFolder.entries(folder, on: volume) where !entry.isFolder {
                let name = entry.url.deletingPathExtension().lastPathComponent
                if entry.url.pathExtension.uppercased() == "XML" {
                    // `C0001M01.XML` belongs to `C0001.MP4`.
                    if name.count > 3 { sidecars[String(name.dropLast(3))] = entry.url }
                } else if let kind = CardFile.Kind(fileExtension: entry.url.pathExtension), stem == nil || stem == name {
                    byStem[name, default: []].append(File(url: entry.url, kind: kind, size: entry.size, modified: entry.modified,
                                                          isLocked: entry.isLocked))
                }
            }
            groups += byStem.map { Group(stem: $0.key, files: $0.value.sorted { $0.url.path < $1.url.path }, sidecar: sidecars[$0.key]) }
        }
        return groups
    }

    /// Reads the headers of a batch, several at once.
    func read(_ groups: [Group]) throws -> [Found] {
        let results = OSAllocatedUnfairLock(initialState: [Int: [(RollItem, [File])]]())
        DispatchQueue.concurrentPerform(iterations: groups.count) { index in
            let found = Self.read(groups[index])
            results.withLock { $0[index] = found }
        }
        // One damaged photo is normal and is still listed. A card that went away is not.
        try CardFolder.requireVolume(volume)
        return results.withLock { $0 }.sorted { $0.key < $1.key }.flatMap(\.value).map { (item: $0.0, shot: $0.1) }
    }

    static func read(_ group: Group) -> [(RollItem, [File])] {
        let clips = group.files.filter { $0.kind == .movie }
        let raw = group.files.first { $0.kind == .raw }, photos = group.files.filter { $0.kind != .movie }
        var found = clips.map { clip -> (RollItem, [File]) in
            let header = (try? ClipHeader.read(clip: clip.url, sidecar: group.sidecar)) ?? ClipHeader(xml: "")
            var item = item(group.stem, .clip, taken: header.taken, [clip])
            item.isSLog3 = header.isSLog3
            item.hasShotMarks = header.hasShotMarks
            return (item, [clip])
        }
        guard let main = photos.first(where: { $0.kind != .raw }) ?? raw else { return found }
        let header = Self.header(main)
        var pair = photos
        // The JPEG answers for both files. When their dates are far apart, two shots may share a name, so both are read.
        if let raw, main.kind != .raw, abs(raw.modified.timeIntervalSince(main.modified)) > pairGap {
            let other = Self.header(raw)
            if let first = header.taken, let second = other.taken, first.milliseconds / 1000 != second.milliseconds / 1000 {
                pair = photos.filter { $0.kind != .raw }
                var item = item(group.stem, .photo, taken: second, [raw])
                item.rating = other.rating
                found.append((item, [raw]))
            }
        }
        var item = item(group.stem, .photo, taken: header.taken, pair)
        item.rating = header.rating
        found.append((item, pair))
        return found
    }

    private static func header(_ file: File) -> PhotoHeader {
        guard let reader = try? CardFileReader(file.url) else { return PhotoHeader() }
        // HEIF is the one kind the small reader does not know.
        return file.kind == .heif ? PhotoHeader(imageIO: reader) : (try? PhotoHeader(reader)) ?? PhotoHeader()
    }

    private static func item(_ stem: String, _ kind: RollItem.Kind, taken: CameraClock?, _ files: [File]) -> RollItem {
        let taken = taken ?? CameraClock(fileDate: files.map(\.modified).min() ?? .distantPast)
        return RollItem(id: RollItem.id(name: stem, taken: taken), name: stem, kind: kind, taken: taken,
                        isProtected: files.contains(where: \.isLocked), hasRAW: files.contains { $0.kind == .raw },
                        hasJPEG: files.contains { $0.kind == .jpeg || $0.kind == .heif }, bytes: files.reduce(0) { $0 + $1.size })
    }

    /// The item's files, also when another roll object listed it.
    private func find(_ item: RollItem) async throws -> [File] {
        if let files = index.withLock({ $0[item.id] }) { return files }
        let found = try await offThread { try self.read(try self.groups(named: item.name)) }
        guard let files = found.first(where: { $0.item.id == item.id })?.shot else {
            throw CameraError.card("\(item.name) is no longer on the card.")
        }
        return files
    }

    // MARK: Pictures

    public func preview(_ item: RollItem, _ size: RollPreview) async throws -> Data {
        if let known = previews[item.id, size] { return known }
        return try await gate.run(size) {
            if let known = previews[item.id, size] { return known }
            let screen = try await screen(item)
            guard size == .tile else { return screen }
            let tile = try await offThread { try CardPreview.reduce(screen, to: CardPreview.tileSize, name: item.name) }
            previews[item.id, .tile] = tile
            return tile
        }
    }

    private func screen(_ item: RollItem) async throws -> Data {
        if let known = previews[item.id, .screen] { return known }
        guard let file = RollFile.quick.choose(from: try await find(item), kind: \.kind).first else {
            throw CameraError.card("\(item.name) has no picture.")
        }
        let picture = file.kind == .movie ? try await CardPreview.screen(clip: file.url)
            : try await offThread { try CardPreview.screen(photo: file.url) }
        previews[item.id, .screen] = picture
        return picture
    }

    public func files(_ item: RollItem, _ which: RollFile,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let files = which.choose(from: try await find(item), kind: \.kind)
        try await offThread {
            for file in files { _ = try CardFileReader(file.url) }
        }
        progress(1)
        return files.map(\.url)
    }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let files = which.choose(from: try await find(item), kind: \.kind)
        let all = FileProgress(total: files.reduce(0) { $0 + $1.size }, report: progress)
        var copied: [URL] = [], done: UInt64 = 0
        for file in files {
            copied.append(try await VerifiedCopy(from: file.url).run(into: folder, progress: all.reporter(after: done)).url)
            done += file.size
            all.reporter(after: done)(PullProgress(bytes: 0, total: 0))
        }
        return copied
    }
}

extension VerifiedCopy {
    /// Copies a file that is on this Mac or on a mounted card.
    init(from source: URL) async throws {
        let (reader, modified) = try await offThread {
            (try CardFileReader(source), try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date())
        }
        self.init(name: source.lastPathComponent, size: UInt64(reader.size),
                  key: String(format: "%llx-%llx", UInt64(reader.size), UInt64(max(0, modified.timeIntervalSince1970) * 1000)),
                  modified: modified, piece: { 8 << 20 },
                  read: { offset, count in try await offThread { try reader.bytes(at: Int(offset), count: count) } })
    }
}
