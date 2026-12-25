import CryptoKit
import Foundation
import os

/// The pictures and clips on a mounted card or device: by cable in Mass Storage mode, or in a reader. It only ever reads.
///
/// One device may mount more than one volume (for example a drone's internal storage and microSD card); all of them are
/// presented as a single list. Photos come from `DCIM` and Sony clips from `PRIVATE/M4ROOT/CLIP`. The proxies in `SUB`
/// and the pictures in `THMBNL` belong to clips, so they are not items.
public final class VolumeRoll: CameraRoll {
    struct File: Sendable {
        var url: URL
        var kind: CardFile.Kind
        var size: UInt64
        var modified: Date
        var isLocked: Bool
        /// Optional companion `.LRF` beside a DJI clip; used only as a preview fallback and never listed or copied.
        var lrf: URL? = nil
    }

    /// Files in one folder with the same name apart from the extension.
    struct Group: Sendable {
        var stem: String
        var files: [File]
        var sidecar: URL?
        var lrf: URL? = nil
        /// The mounted volume this group came from, used to drop stale items if one volume disappears mid-listing.
        var volume: URL? = nil
        /// Non-nil for DJI rolls so same-named files on two drone storages never share an ID.
        var volumeTag: String?
        /// False when the maker does not store camera-side star ratings.
        var hasCameraStars = true
        var isDJI = false
        var modified: Date { files.map(\.modified).max() ?? .distantPast }
    }

    typealias Found = (item: RollItem, shot: [File])

    private static let firstBatch = 64
    private static let largestBatch = 1024
    /// A camera writes the two files of a RAW+JPEG shot within this time.
    private static let pairGap: TimeInterval = 10

    public let volumes: [URL]
    private let index = OSAllocatedUnfairLock(initialState: RollIndex<[File]>())
    private let gate = PreviewGate(slots: 4)
    private let previews = PreviewMemory()
    private let patience = RollPatience()
    private let cache: RollFileCache

    public convenience init(volume: URL, cache: RollFileCache = .standard) {
        self.init(volumes: [volume], cache: cache)
    }

    public init(volumes: [URL], cache: RollFileCache = .standard) {
        self.volumes = volumes
        self.cache = cache
    }

    // MARK: Listing

    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { [self] in
                do {
                    _ = try await loadIndex { continuation.yield($0.items) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Canonical group scan order: newest file date first, then name and path, so `items()`, `cardEntries()` and
    /// `find(_:)` assign identical `#2` IDs when two shots share a name and second.
    func orderedGroups(named stem: String? = nil) throws -> [Group] {
        try groups(named: stem).sorted {
            ($0.modified, $0.stem, $0.files.first?.url.path ?? "") > ($1.modified, $1.stem, $1.files.first?.url.path ?? "")
        }
    }

    /// Scans all groups in cancellable batches, keeping `index` updated and invoking `onBatch` after each batch.
    func loadIndex(onBatch: (@Sendable (RollIndex<[File]>) -> Void)? = nil) async throws -> RollIndex<[File]> {
        // File dates only decide what is read first. The order shown comes from the pictures themselves.
        var pending = try await offThread { try self.orderedGroups() }[...]
        var found = RollIndex<[File]>(), size = Self.firstBatch
        while !pending.isEmpty {
            try Task.checkCancellation()
            let batch = Array(pending.prefix(size))
            pending = pending.dropFirst(size)
            found.add(try await offThread { try self.read(batch) })
            try Task.checkCancellation()
            index.withLock { [found] in $0 = found }
            onBatch?(found)
            size = min(size * 4, Self.largestBatch)
        }
        if found.items.isEmpty {
            index.withLock { $0 = RollIndex() }
            onBatch?(found)
        }
        return found
    }

    /// Short, stable tag for a volume so files with the same name on two volumes stay distinct even if one disappears.
    static func volumeTag(for volume: URL) -> String {
        let values = try? volume.resourceValues(forKeys: [.isVolumeKey, .volumeUUIDStringKey])
        let key: String
        if values?.isVolume == true, let uuid = values?.volumeUUIDString, !uuid.isEmpty,
           uuid != "00000000-0000-0000-0000-000000000000" {
            key = uuid
        } else {
            var path = volume.standardizedFileURL.path(percentEncoded: false)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            key = path
        }
        return SHA256.hash(data: Data(key.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    /// Every photo and clip by folder and name across all mounted volumes. Reads folders only.
    func groups(named stem: String? = nil) throws -> [Group] {
        var groups: [Group] = []
        var readableVolumes = 0
        var lastError: (any Error)?
        for volume in volumes {
            do {
                let maker = CardMaker.recognise(volume)
                let tag = maker == .dji ? Self.volumeTag(for: volume) : nil
                let hasCameraStars = maker?.capabilities.hasCameraStars ?? true
                var folders = try CardFolder.entries(volume.appending(path: "DCIM"), on: volume).filter(\.isFolder).map(\.url)
                if maker != .dji {
                    folders.append(volume.appending(path: "PRIVATE/M4ROOT/CLIP"))
                }
                var volumeGroups: [Group] = []
                for folder in folders {
                    var byStem: [String: [File]] = [:], sidecars: [String: URL] = [:], lrfs: [String: URL] = [:]
                    for entry in try CardFolder.entries(folder, on: volume) where !entry.isFolder {
                        let name = entry.url.deletingPathExtension().lastPathComponent
                        let ext = entry.url.pathExtension.uppercased()
                        if ext == "XML" {
                            // `C0001M01.XML` belongs to `C0001.MP4`.
                            if name.count > 3 { sidecars[String(name.dropLast(3))] = entry.url }
                        } else if ext == "LRF" {
                            // Low-resolution preview beside a DJI clip; never listed, counted, copied or imported.
                            lrfs[name] = entry.url
                        } else if let kind = CardFile.Kind(fileExtension: entry.url.pathExtension), stem == nil || stem == name {
                            byStem[name, default: []].append(File(url: entry.url, kind: kind, size: entry.size, modified: entry.modified,
                                                                  isLocked: entry.isLocked))
                        }
                    }
                    volumeGroups += byStem.map {
                        Group(stem: $0.key, files: $0.value.sorted { $0.url.path < $1.url.path }, sidecar: sidecars[$0.key],
                              lrf: lrfs[$0.key], volume: volume, volumeTag: tag, hasCameraStars: hasCameraStars, isDJI: maker == .dji)
                    }
                }
                readableVolumes += 1
                groups += volumeGroups
            } catch {
                lastError = error
            }
        }
        guard readableVolumes > 0 else { throw lastError ?? CameraError.card(CardAccess.removed) }
        return groups
    }

    /// Reads the headers of a batch, several at once.
    func read(_ groups: [Group]) throws -> [Found] {
        let results = OSAllocatedUnfairLock(initialState: [Int: [(RollItem, [File])]]())
        DispatchQueue.concurrentPerform(iterations: groups.count) { index in
            let found = Self.read(groups[index])
            results.withLock { $0[index] = found }
        }
        // One damaged file is normal and is still listed. A volume going away discards its items; all volumes going away is an error.
        var present: Set<URL> = []
        var lastError: (any Error)?
        for volume in volumes {
            do {
                try CardFolder.requireVolume(volume)
                present.insert(volume)
            } catch {
                lastError = error
            }
        }
        guard !present.isEmpty else { throw lastError ?? CameraError.card(CardAccess.removed) }
        return results.withLock { $0 }.sorted { $0.key < $1.key }.flatMap { index, found -> [(RollItem, [File])] in
            guard let volume = groups[index].volume else { return found }
            return present.contains(volume) ? found : []
        }.map { (item: $0.0, shot: $0.1) }
    }

    static func read(_ group: Group) -> [(RollItem, [File])] {
        let clips = group.files.filter { $0.kind == .movie }
        let raw = group.files.first { $0.kind == .raw }, photos = group.files.filter { $0.kind != .movie }
        var found = clips.map { clip -> (RollItem, [File]) in
            var clip = clip
            clip.lrf = group.lrf
            let header = (try? ClipHeader.read(clip: clip.url, sidecar: group.sidecar, preferMP4: group.isDJI)) ?? ClipHeader(xml: "")
            var item = item(group.stem, .clip, taken: header.taken, [clip], volumeTag: group.volumeTag)
            item.durationSeconds = header.durationSeconds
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
                var item = item(group.stem, .photo, taken: second, [raw], volumeTag: group.volumeTag)
                if group.hasCameraStars { item.rating = other.rating }
                found.append((item, [raw]))
            }
        }
        var item = item(group.stem, .photo, taken: header.taken, pair, volumeTag: group.volumeTag)
        if group.hasCameraStars { item.rating = header.rating }
        found.append((item, pair))
        return found
    }

    private static func header(_ file: File) -> PhotoHeader {
        guard let reader = try? CardFileReader(file.url) else { return PhotoHeader() }
        // HEIF is the one kind the small reader does not know.
        return file.kind == .heif ? PhotoHeader(imageIO: reader) : (try? PhotoHeader(reader)) ?? PhotoHeader()
    }

    private static func item(_ stem: String, _ kind: RollItem.Kind, taken: CameraClock?, _ files: [File], volumeTag: String?) -> RollItem {
        let taken = taken ?? CameraClock(fileDate: files.map(\.modified).min() ?? .distantPast)
        let baseID = RollItem.id(name: stem, taken: taken)
        let id = volumeTag.map { "\(baseID)-\($0)" } ?? baseID
        return RollItem(id: id, name: stem, kind: kind, taken: taken,
                        isProtected: files.contains(where: \.isLocked), hasRAW: files.contains { $0.kind == .raw },
                        hasJPEG: files.contains { $0.kind == .jpeg || $0.kind == .heif }, bytes: files.reduce(0) { $0 + $1.size })
    }

    /// The item's files, also when another roll object listed it.
    private func find(_ item: RollItem) async throws -> [File] {
        if let files = index.withLock({ $0[item.id] }) { return files }
        let found = try await offThread {
            var list = RollIndex<[File]>()
            list.add(try self.read(try self.orderedGroups(named: item.name)))
            return list
        }
        guard let files = found[item.id] else {
            throw CameraError.card("\(item.name) is no longer on the card.")
        }
        return files
    }

    // MARK: Pictures

    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        if let known = previews[item.id, size] { return known }
        return try await patience.during(item.id, urgency) { try await read(item, size, urgency) }
    }

    private func read(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        try await gate.run(size, urgency) {
            if let known = previews[item.id, size] { return known }
            let screen = try await screen(item, isKept: urgency != .background)
            guard size == .tile else { return screen }
            let tile = try await offThread { try CardPreview.reduce(screen, to: CardPreview.tileSize, name: item.name) }
            previews[item.id, .tile] = tile
            return tile
        }
    }

    /// Scoring goes through the whole card, and keeping those would push out what the person is looking at.
    private func screen(_ item: RollItem, isKept: Bool) async throws -> Data {
        if let known = previews[item.id, .screen] { return known }
        guard let file = RollFile.quick.choose(from: try await find(item), kind: \.kind).first else {
            throw CameraError.card("\(item.name) has no picture.")
        }
        let picture = file.kind == .movie ? try await CardPreview.screen(clip: file.url, fallback: file.lrf)
            : try await offThread { try CardPreview.screen(photo: file.url) }
        if isKept { previews[item.id, .screen] = picture }
        return picture
    }

    public func files(_ item: RollItem, _ which: RollFile,
                      progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await patience.during(item.id) {
            let files = which.choose(from: try await find(item), kind: \.kind)
            do {
                try await offThread {
                    for file in files { _ = try CardFileReader(file.url) }
                }
            } catch {
                // The card is gone, but its files may have been fetched before.
                let cached = files.compactMap { cache.existing(item.id, name: $0.url.lastPathComponent, size: $0.size) }
                guard !files.isEmpty, cached.count == files.count else { throw error }
                progress(1)
                return cached
            }
            progress(1)
            return files.map(\.url)
        }
    }

    public func inPlace(_ item: RollItem) async -> URL? {
        (try? await find(item)).flatMap { RollFile.best.choose(from: $0, kind: \.kind).first?.url }
    }

    public func fetchAhead(_ item: RollItem, keeping: Set<RollItem.ID>) async throws -> Bool {
        try await patience.quiet(for: item.id)
        for file in try await find(item) where file.kind.isMedia {
            let name = file.url.lastPathComponent
            if cache.existing(item.id, name: name, size: file.size) != nil { continue }
            guard cache.makeRoom(for: file.size, keeping: keeping) else { return false }
            let patience = patience
            _ = try await cache.file(item.id, name: name, size: file.size, priority: .utility) { folder in
                try await VerifiedCopy(from: file.url, yielding: { try await patience.quiet(for: item.id) }).run(into: folder).url
            }
        }
        return true
    }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await patience.during(item.id) {
            let files = which.choose(from: try await find(item), kind: \.kind)
            let all = FileProgress(total: files.reduce(0) { $0 + $1.size }, report: progress)
            var copied: [URL] = [], done: UInt64 = 0
            for file in files {
                let cached = cache.existing(item.id, name: file.url.lastPathComponent, size: file.size)
                var copy: VerifiedCopy
                do { copy = try await VerifiedCopy(from: file.url) } catch {
                    // The card is gone, and a file that is already here does not need it.
                    guard let cached else { throw error }
                    copy = try await VerifiedCopy(from: cached)
                    copy.modified = file.modified
                }
                copy.ready = cached
                copied.append(try await copy.run(into: folder, progress: all.reporter(after: done)).url)
                done += file.size
                all.reporter(after: done)(PullProgress(bytes: 0, total: 0))
            }
            return copied
        }
    }
}

extension VerifiedCopy {
    /// Copies a file that is on this Mac or on a mounted card. With `yielding` it goes in small pieces, and calls
    /// it before each.
    init(from source: URL, yielding: (@Sendable () async throws -> Void)? = nil) async throws {
        let (reader, modified) = try await offThread {
            (try CardFileReader(source), try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date())
        }
        self.init(name: source.lastPathComponent, size: UInt64(reader.size),
                  key: String(format: "%llx-%llx", UInt64(reader.size), UInt64(max(0, modified.timeIntervalSince1970) * 1000)),
                  modified: modified, piece: { yielding == nil ? 8 << 20 : 2 << 20 },
                  read: { offset, count in
                      try await yielding?()
                      return try await offThread(yielding == nil ? .userInitiated : .utility) { try reader.bytes(at: Int(offset), count: count) }
                  })
    }
}
