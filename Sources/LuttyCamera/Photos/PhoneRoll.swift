import Foundation
@preconcurrency import ImageCaptureCore
import LuttyFoundation
import os

/// The photos and clips on an iPhone that is connected with a cable. It only lists and copies.
///
/// They are the originals, HEIC and HEVC, and the edited version where there is one. What iCloud has moved off the phone
/// is not on it, so it is not listed.
public final class PhoneRoll: CameraRoll {
    private let connector: ImageCaptureConnector
    private let cache: RollFileCache
    private let index = OSAllocatedUnfairLock(initialState: RollIndex<[PhoneFile]>())
    private let held = OSAllocatedUnfairLock<PhoneLink?>(initialState: nil)
    /// A phone answers one request at a time.
    private let gate = PreviewGate(slots: 2)
    private let previews = PreviewMemory()

    public convenience init(cache: RollFileCache = .standard) { self.init(connector: .shared, cache: cache) }

    /// `connector` must be the one the camera uses, because macOS serves one device browser per process well.
    init(connector: ImageCaptureConnector, cache: RollFileCache) {
        self.connector = connector
        self.cache = cache
    }

    deinit { held.withLock { $0 }?.endUse() }

    // MARK: Listing

    /// One complete list, because a part of it would not show which picture is the newest.
    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { [self] in
                do {
                    continuation.yield(try await load())
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func load() async throws -> [RollItem] {
        let files = try await connect().files()
        let list = try await offThread {
            var list = RollIndex<[PhoneFile]>()
            list.add(Self.shots(files))
            return list
        }
        index.withLock { $0 = list }
        return list.items
    }

    /// The phone in use, or the one that was connected since.
    private func connect() async throws -> PhoneLink {
        if let link = held.withLock({ $0 }), !link.isGone { return link }
        let found = try await connector.phone(within: .seconds(4))
        found.beginUse()
        let old = held.withLock { held -> PhoneLink? in
            defer { held = found }
            return held
        }
        old?.endUse()
        return found
    }

    /// Screen recordings, by the names iOS has given them.
    private static let recordings = ["RPReplay", "ScreenRecording"]
    /// A camera/phone writes paired files (RAW+JPEG or Live Photo still+clip) within this window.
    private static let pairGap: TimeInterval = 2

    private struct StemKey: Hashable {
        var folder: String
        var stem: String
    }

    private struct StillCluster {
        var original: PhoneFile?
        var edited: PhoneFile?
        var raw: PhoneFile?
        var motion: PhoneFile?

        var anchor: PhoneFile? { original ?? raw ?? edited }
        var current: PhoneFile? { edited ?? original ?? raw }
        var date: Date { anchor?.date ?? .distantPast }
        var stemKey: StemKey? { anchor.map { StemKey(folder: $0.folder, stem: $0.baseStem) } }
    }

    private struct MoviePair {
        var anchor: PhoneFile
        var current: PhoneFile

        var stemKey: StemKey { StemKey(folder: anchor.folder, stem: anchor.baseStem) }
    }

    /// Puts the files of one shot together as one pure pass over plain file metadata.
    /// When in doubt, keeps both pictures rather than dropping one.
    /// The short clip of a Live Photo belongs to its still, when the group or capture time identifies one still.
    static func shots(_ files: [PhoneFile]) -> [(item: RollItem, shot: [PhoneFile])] {
        let kept = files.filter { file in !recordings.contains(where: { file.baseStem.hasPrefix($0) }) }
        guard !kept.isEmpty else { return [] }

        // Unite files linked by an explicit ImageCaptureCore group UUID or pairedRawImage reference.
        var parent = Array(0..<kept.count)
        func root(_ index: Int) -> Int {
            var current = index
            while parent[current] != current {
                parent[current] = parent[parent[current]]
                current = parent[current]
            }
            return current
        }
        func unite(_ a: Int, _ b: Int) {
            let ra = root(a), rb = root(b)
            if ra != rb { parent[rb] = ra }
        }

        var indexByFileID: [String: Int] = [:]
        var indexByGroupID: [String: Int] = [:]
        for (index, file) in kept.enumerated() {
            if let fileID = file.fileID, !fileID.isEmpty, indexByFileID[fileID] == nil {
                indexByFileID[fileID] = index
            }
            if let groupID = file.groupID, !groupID.isEmpty {
                if let first = indexByGroupID[groupID] {
                    unite(first, index)
                } else {
                    indexByGroupID[groupID] = index
                }
            }
        }
        for (index, file) in kept.enumerated() {
            if let rawID = file.pairedRawID, let pairedIndex = indexByFileID[rawID] {
                unite(index, pairedIndex)
            }
        }

        var components: [Int: [PhoneFile]] = [:]
        var componentOrder: [Int] = []
        for (index, file) in kept.enumerated() {
            let groupRoot = root(index)
            if components[groupRoot] == nil { componentOrder.append(groupRoot) }
            components[groupRoot, default: []].append(file)
        }

        var groupedStills: [StillCluster] = []
        var groupedMovies: [MoviePair] = []
        var byStem: [StemKey: [PhoneFile]] = [:]
        var stemOrder: [StemKey] = []

        for groupRoot in componentOrder {
            guard let bucket = components[groupRoot] else { continue }
            if bucket.count == 1, let single = bucket.first {
                // A 1-file explicit bucket (e.g. a lone relatedUUID to a skipped .AAE, or one half of a Live Photo)
                // falls back to (folder, baseStem) pairing with its companions.
                let key = StemKey(folder: single.folder, stem: single.baseStem)
                if byStem[key] == nil { stemOrder.append(key) }
                byStem[key, default: []].append(single)
            } else {
                let (stills, movies) = clusterGrouped(bucket)
                groupedStills += stills
                groupedMovies += movies
            }
        }

        var ungroupedStills: [StillCluster] = []
        var ungroupedMovies: [MoviePair] = []
        for key in stemOrder {
            guard let bucket = byStem[key] else { continue }
            let stills = bucket.filter { $0.kind != .movie }
            let movies = bucket.filter { $0.kind == .movie }
            var clusters: [StillCluster] = []

            for file in stills where !file.isEdited && file.kind != .raw {
                clusters.append(StillCluster(original: file))
            }
            for file in stills where file.kind == .raw {
                if let idx = clusters.firstIndex(where: { $0.raw == nil && abs($0.date.timeIntervalSince(file.date)) <= pairGap }) {
                    clusters[idx].raw = file
                } else if clusters.isEmpty,
                          let idx = uniqueGroupedStill(for: key, in: groupedStills),
                          groupedStills[idx].raw == nil,
                          abs(groupedStills[idx].date.timeIntervalSince(file.date)) <= pairGap {
                    groupedStills[idx].raw = file
                } else {
                    clusters.append(StillCluster(raw: file))
                }
            }
            for file in stills where file.isEdited && file.kind != .raw {
                if let idx = clusters.firstIndex(where: { $0.edited == nil && abs($0.date.timeIntervalSince(file.date)) <= pairGap }) {
                    clusters[idx].edited = file
                } else if file.baseStem.hasPrefix("IMG_"), clusters.count == 1, clusters[0].edited == nil {
                    clusters[0].edited = file
                } else if clusters.isEmpty,
                          let idx = uniqueGroupedStill(for: key, in: groupedStills),
                          groupedStills[idx].edited == nil,
                          abs(groupedStills[idx].date.timeIntervalSince(file.date)) <= pairGap || file.baseStem.hasPrefix("IMG_") {
                    groupedStills[idx].edited = file
                } else {
                    clusters.append(StillCluster(edited: file))
                }
            }
            // Only a unique match may take a clip out of the standalone movie list.
            var standaloneMovies: [PhoneFile] = []
            for pair in pairMovies(movies, allowSinglePair: false) {
                func matches(_ cluster: StillCluster) -> Bool {
                    if let a = cluster.anchor?.groupID, let b = pair.anchor.groupID, a != b { return false }
                    return abs(cluster.date.timeIntervalSince(pair.anchor.date)) <= pairGap
                }
                let local = clusters.indices.filter { matches(clusters[$0]) }
                let grouped = groupedStills.indices.filter {
                    groupedStills[$0].stemKey == key && matches(groupedStills[$0])
                }
                if local.count == 1, grouped.isEmpty, let i = local.first, clusters[i].motion == nil {
                    clusters[i].motion = pair.current
                } else if grouped.count == 1, local.isEmpty, let i = grouped.first, groupedStills[i].motion == nil {
                    groupedStills[i].motion = pair.current
                } else {
                    standaloneMovies.append(pair.current)
                }
            }
            ungroupedStills += clusters
            let originalMovies = standaloneMovies.filter { !$0.isEdited }
            let editedMovies = standaloneMovies.filter { $0.isEdited }
            if originalMovies.isEmpty, editedMovies.count == 1, let edit = editedMovies.first,
               let idx = uniqueGroupedMovie(for: key, in: groupedMovies),
               !groupedMovies[idx].current.isEdited,
               abs(groupedMovies[idx].anchor.date.timeIntervalSince(edit.date)) <= pairGap || edit.baseStem.hasPrefix("IMG_") {
                groupedMovies[idx].current = edit
            } else {
                ungroupedMovies += pairMovies(standaloneMovies, allowSinglePair: false)
            }
        }

        var result: [(item: RollItem, shot: [PhoneFile])] = []
        result += groupedStills.compactMap(makeStillShot)
        result += groupedMovies.map(makeMovieShot)
        result += ungroupedStills.compactMap(makeStillShot)
        result += ungroupedMovies.map(makeMovieShot)
        return result
    }

    private static func uniqueGroupedStill(for key: StemKey, in clusters: [StillCluster]) -> Int? {
        let matches = clusters.indices.filter { clusters[$0].stemKey == key }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func uniqueGroupedMovie(for key: StemKey, in pairs: [MoviePair]) -> Int? {
        let matches = pairs.indices.filter { pairs[$0].stemKey == key }
        return matches.count == 1 ? matches[0] : nil
    }

    /// Files sharing an explicit ImageCaptureCore group UUID or paired RAW reference.
    private static func clusterGrouped(_ bucket: [PhoneFile]) -> (stills: [StillCluster], movies: [MoviePair]) {
        let stills = bucket.filter { $0.kind != .movie }
        let movies = bucket.filter { $0.kind == .movie }
        guard !stills.isEmpty else {
            return ([], pairMovies(movies, allowSinglePair: true))
        }
        var clusters: [StillCluster] = []
        let unedited = stills.filter { !$0.isEdited && $0.kind != .raw }
        let raws = stills.filter { $0.kind == .raw }
        let edited = stills.filter { $0.isEdited && $0.kind != .raw }
        for file in unedited {
            clusters.append(StillCluster(original: file))
        }
        for file in raws {
            if let idx = clusters.firstIndex(where: { $0.raw == nil }) {
                clusters[idx].raw = file
            } else {
                clusters.append(StillCluster(raw: file))
            }
        }
        for file in edited {
            if let idx = clusters.firstIndex(where: { $0.edited == nil }) {
                clusters[idx].edited = file
            } else {
                clusters.append(StillCluster(edited: file))
            }
        }
        let pairs = pairMovies(movies, allowSinglePair: true)
        if clusters.count == 1, pairs.count == 1 {
            clusters[0].motion = pairs[0].current
            return (clusters, [])
        }
        return (clusters, pairs)
    }

    private static func pairMovies(_ movies: [PhoneFile], allowSinglePair: Bool) -> [MoviePair] {
        let originals = movies.filter { !$0.isEdited }
        let edited = movies.filter { $0.isEdited }
        var pairs = originals.map { MoviePair(anchor: $0, current: $0) }
        for edit in edited {
            if let idx = pairs.firstIndex(where: { !$0.current.isEdited && abs($0.anchor.date.timeIntervalSince(edit.date)) <= pairGap }) {
                pairs[idx].current = edit
            } else if (allowSinglePair || edit.baseStem.hasPrefix("IMG_")), pairs.count == 1, !pairs[0].current.isEdited {
                pairs[0].current = edit
            } else {
                pairs.append(MoviePair(anchor: edit, current: edit))
            }
        }
        return pairs
    }

    private static func makeMovieShot(_ pair: MoviePair) -> (item: RollItem, shot: [PhoneFile]) {
        let taken = CameraClock(photoDate: pair.anchor.date)
        let name = pair.anchor.baseStem
        var current = pair.current
        if current.isEdited, current.baseStem != name {
            let ext = (current.savedName as NSString).pathExtension
            current.savedName = ext.isEmpty ? name : "\(name).\(ext)"
        }
        let item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: .clip, taken: taken,
                            hasRAW: false, hasJPEG: false, bytes: current.size, canOpen: true, createdAt: pair.anchor.date)
        return (item: item, shot: [current])
    }

    private static func makeStillShot(_ cluster: StillCluster) -> (item: RollItem, shot: [PhoneFile])? {
        guard var current = cluster.current, let anchor = cluster.anchor else { return nil }
        let name = anchor.baseStem
        if current.isEdited, current.baseStem != name {
            let ext = (current.savedName as NSString).pathExtension
            current.savedName = ext.isEmpty ? name : "\(name).\(ext)"
        }
        var shot = [current]
        if let raw = cluster.raw, current.kind != .raw { shot.append(raw) }
        if var motion = cluster.motion {
            motion.savedName = name + "." + (motion.savedName as NSString).pathExtension
            shot.append(motion)
        }
        let taken = CameraClock(photoDate: anchor.date)
        let hasRAW = cluster.raw != nil
        let hasJPEG = current.kind != .raw
        let canOpen = hasJPEG || shot.contains { $0.isSonyRaw }
        var item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: .photo, taken: taken,
                            hasRAW: hasRAW, hasJPEG: hasJPEG, bytes: shot.reduce(0) { $0 + $1.size }, canOpen: canOpen, createdAt: anchor.date)
        item.hasMotion = cluster.motion != nil
        return (item: item, shot: shot)
    }

    private static func choose(_ which: RollFile, from files: [PhoneFile]) -> [PhoneFile] {
        switch which {
        case .quick:
            return RollFile.quick.choose(from: files, kind: { $0.kind })
        case .best:
            // Prefer Sony ARW when present, else HEIC/JPEG, else other RAW, else movie.
            if let arw = files.first(where: { $0.isSonyRaw }) { return [arw] }
            if let still = files.first(where: { $0.kind == .jpeg || $0.kind == .heif }) { return [still] }
            if let raw = files.first(where: { $0.kind == .raw }) { return [raw] }
            return files.first.map { [$0] } ?? []
        case .all:
            return files.filter { $0.kind.isMedia }
        }
    }

    // MARK: Pictures

    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        if let known = previews[item.id, size] { return known }
        return try await gate.run(size, urgency) {
            if let known = previews[item.id, size] { return known }
            let (link, files) = try await find(item)
            guard let file = Self.choose(.quick, from: files).first else { throw PhotosError.missing(item.name) }
            let side = size == .tile ? CardPreview.tileSize : CardPreview.screenSize
            let small = try await link.thumbnail(of: file, side: side)
            let picture = try await offThread { try CardPreview.reduce(small, to: side, name: item.name) }
            if urgency != .background { previews[item.id, size] = picture }
            return picture
        }
    }

    // MARK: Files

    private func find(_ item: RollItem) async throws -> (link: PhoneLink, files: [PhoneFile]) {
        if let link = held.withLock({ $0 }), link.isReady, let files = index.withLock({ $0[item.id] }) { return (link, files) }
        // The iPhone was away, locked, or asleep and is back, so its session and files have to be listed again.
        _ = try await load()
        guard let link = held.withLock({ $0 }), link.isReady, let files = index.withLock({ $0[item.id] }) else {
            throw PhotosError.phone("\(item.name) is no longer on the iPhone.")
        }
        return (link, files)
    }

    public func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        try await fetch(item, which, progress: progress).map { $0.url }
    }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL,
                     progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        var copies: [URL] = []
        for file in try await fetch(item, which, progress: progress) {
            copies.append(try await VerifiedCopy.keep(file.url, modified: file.date, into: folder))
        }
        return copies
    }

    private func fetch(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [(url: URL, date: Date)] {
        if let known = index.withLock({ $0[item.id] }) {
            let wanted = Self.choose(which, from: known)
            let cached = wanted.compactMap { file in cache.existing(item.id, name: file.savedName, size: file.size).map { (url: $0, date: file.date) } }
            if !wanted.isEmpty, cached.count == wanted.count {
                progress(1)
                return cached
            }
        }
        let (link, files) = try await find(item)
        let wanted = Self.choose(which, from: files)
        let all = FileProgress(total: wanted.reduce(0) { $0 + $1.size }, report: progress)
        var fetched: [(url: URL, date: Date)] = [], done: UInt64 = 0
        for file in wanted {
            let report = all.reporter(after: done)
            let url = try await cache.file(item.id, name: file.savedName, size: file.size) { folder in
                try await VerifiedCopy(name: file.savedName, size: file.size,
                                       key: String(format: "%llx-%llx", file.size, UInt64(max(0, file.date.timeIntervalSince1970) * 1000)),
                                       modified: file.date, piece: { 4 << 20 },
                                       read: { try await link.read(file, at: $0, count: $1) }).run(into: folder, progress: report).url
            }
            fetched.append((url, file.date))
            done += file.size
        }
        progress(1)
        return fetched
    }
}

/// A photo or clip on the phone.
struct PhoneFile: @unchecked Sendable {
    /// Nil only where a file is made up.
    var source: ICCameraFile?
    /// Identity of this file within a listing, for matching `pairedRawID`.
    var fileID: String?
    /// The `fileID` of this file's paired RAW image, when ImageCaptureCore links a JPEG/HEIC to its RAW.
    var pairedRawID: String?
    var folder: String
    /// The file's own name on the phone (e.g. `IMG_E1234.JPG`).
    var name: String
    /// The name to use on this Mac (`IMG_1234.JPG` for `IMG_E1234.JPG`), matching Apple Photos.
    var savedName: String
    /// The base stem without extension or `IMG_E` prefix.
    var baseStem: String
    /// ImageCaptureCore group identifier when present.
    var groupID: String?
    /// True for an iOS edited render (`IMG_E...` or `FullSizeRender`).
    var isEdited: Bool
    var kind: CardFile.Kind
    var size: UInt64
    var date: Date
    var isSonyRaw: Bool

    /// Nil for what Lutty leaves out: folders, sound, the notes of an edit, and screenshots, which are the only PNGs.
    init?(
        folder: String = "",
        name ptpName: String,
        originalName origName: String = "",
        size: Int64,
        date: Date,
        groupID: String? = nil,
        fileID: String? = nil,
        pairedRawID: String? = nil,
        source: ICCameraFile? = nil
    ) {
        guard size > 0 else { return nil }
        let rawName = !ptpName.isEmpty ? ptpName : origName
        guard !rawName.isEmpty else { return nil }

        let ptpExt = (ptpName as NSString).pathExtension
        let origExt = (origName as NSString).pathExtension
        let suffix = ptpExt.isEmpty ? origExt : ptpExt
        let upper = suffix.uppercased()
        guard let kind = upper == "DNG" ? CardFile.Kind.raw : CardFile.Kind(fileExtension: suffix), kind.isMedia else { return nil }

        let ptpStem = (ptpName as NSString).deletingPathExtension
        let origStem = (origName as NSString).deletingPathExtension
        let isFullSizeRender = ptpStem.caseInsensitiveCompare("FullSizeRender") == .orderedSame
        let isEdited = isFullSizeRender || ptpStem.hasPrefix("IMG_E") || origStem.hasPrefix("IMG_E")
        let preferredStem = !origStem.isEmpty ? origStem : ptpStem
        let cleaned = PhotoSources.cleanStem(preferredStem)
        let baseStem = cleaned.isEmpty ? "Photo" : cleaned

        self.source = source
        self.fileID = fileID.flatMap { $0.isEmpty ? nil : $0 }
        self.pairedRawID = pairedRawID.flatMap { $0.isEmpty ? nil : $0 }
        self.folder = folder
        self.name = rawName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        self.baseStem = baseStem
        savedName = suffix.isEmpty ? baseStem : "\(baseStem).\(suffix)"
        self.groupID = groupID.flatMap { $0.isEmpty ? nil : $0 }
        self.isEdited = isEdited
        self.kind = kind
        self.size = UInt64(size)
        self.date = date
        isSonyRaw = upper == "ARW"
    }

    init?(_ item: ICCameraItem) {
        guard let file = item as? ICCameraFile else { return nil }
        // Leave out `originatingAssetID`: ICCameraFile.h documents it as nil for non-HEIF/HEVC files such as JPEG renders.
        let groupID = [file.groupUUID, file.relatedUUID].compactMap { $0 }.first { !$0.isEmpty }
        let fileID = String(UInt(bitPattern: ObjectIdentifier(file)))
        let pairedRawID = file.pairedRawImage.map { String(UInt(bitPattern: ObjectIdentifier($0))) }
        self.init(
            folder: file.parentFolder?.name ?? "",
            name: file.name ?? "",
            originalName: file.originalFilename ?? "",
            size: Int64(file.fileSize),
            date: file.exifCreationDate ?? file.fileCreationDate ?? file.creationDate ?? .distantPast,
            groupID: groupID,
            fileID: fileID,
            pairedRawID: pairedRawID,
            source: file
        )
    }
}

/// A connected iPhone. It never gets a camera command: nothing here can send one, change a file or delete one.
final class PhoneLink: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    private enum SessionState {
        case closed
        case opening
        case open
        case closing
    }

    private struct State {
        var users = 0
        var session = SessionState.closed
        var closeGeneration: UInt64 = 0
        /// The phone has listed everything it holds.
        var isListed = false
        var isGone = false
        /// Callers waiting for the single in-flight `requestOpenSession`.
        var openWaiters: [UUID: CancellableContinuationGate<Void>] = [:]
        /// Callers waiting for an in-flight `requestCloseSession` to finish before reopening.
        var closeWaiters: [UUID: CancellableContinuationGate<Void>] = [:]
        /// Pending read/thumbnail operations failed immediately if the cable is pulled, locked, or the session closes.
        var ioWaiters: [UUID: @Sendable (PhotosError) -> Void] = [:]
    }

    private struct RawItems: @unchecked Sendable {
        let items: [ICCameraItem]
    }

    private final class FileCollector: @unchecked Sendable {
        var files: [PhoneFile] = []
        var seen: Set<ObjectIdentifier> = []
    }

    private let device: ICCameraDevice
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(_ device: ICCameraDevice) {
        self.device = device
        super.init()
    }

    deinit {
        let (openWaiters, closeWaiters, ioWaiters) = state.withLockUnchecked { state
            -> ([CancellableContinuationGate<Void>], [CancellableContinuationGate<Void>], [@Sendable (PhotosError) -> Void]) in
            let open = Array(state.openWaiters.values)
            let close = Array(state.closeWaiters.values)
            let io = Array(state.ioWaiters.values)
            state.openWaiters = [:]
            state.closeWaiters = [:]
            state.ioWaiters = [:]
            return (open, close, io)
        }
        openWaiters.forEach { $0.resolve(.failure(PhotosError.phoneGone)) }
        closeWaiters.forEach { $0.resolve(.failure(PhotosError.phoneGone)) }
        ioWaiters.forEach { $0(.phoneGone) }
    }

    var isGone: Bool { state.withLockUnchecked { $0.isGone } }
    var isReady: Bool { state.withLockUnchecked { !$0.isGone && $0.session == .open && $0.isListed } }
    func isFor(_ other: ICDevice) -> Bool { device === other }

    private func registerIO<T: Sendable>(_ gate: CancellableContinuationGate<T>) throws -> UUID {
        let token = UUID()
        let failure = state.withLockUnchecked { state -> PhotosError? in
            if state.isGone { return .phoneGone }
            guard state.session == .open, state.isListed else { return .phoneLocked }
            state.ioWaiters[token] = { gate.resolve(.failure($0)) }
            return nil
        }
        if let failure { throw failure }
        return token
    }

    private func unregisterIO(_ token: UUID) {
        state.withLockUnchecked { _ = $0.ioWaiters.removeValue(forKey: token) }
    }

    /// It was unplugged. Called on the main queue, where macOS also calls the delegate.
    func markGone() {
        let (openWaiters, closeWaiters, ioWaiters) = state.withLockUnchecked { state
            -> ([CancellableContinuationGate<Void>], [CancellableContinuationGate<Void>], [@Sendable (PhotosError) -> Void]) in
            state.isGone = true
            state.session = .closed
            state.isListed = false
            let open = Array(state.openWaiters.values)
            let close = Array(state.closeWaiters.values)
            let io = Array(state.ioWaiters.values)
            state.openWaiters = [:]
            state.closeWaiters = [:]
            state.ioWaiters = [:]
            return (open, close, io)
        }
        device.delegate = nil
        openWaiters.forEach { $0.resolve(.failure(PhotosError.phoneGone)) }
        closeWaiters.forEach { $0.resolve(.failure(PhotosError.phoneGone)) }
        ioWaiters.forEach { $0(.phoneGone) }
    }

    // MARK: Session

    func beginUse() { state.withLockUnchecked { $0.users += 1 } }

    /// Closes the session once nobody uses it, so that Lutty holds no phone that is only charging.
    func endUse() {
        let (closeGeneration, ioWaiters) = state.withLockUnchecked { state -> (UInt64?, [@Sendable (PhotosError) -> Void]) in
            if state.users > 0 { state.users -= 1 }
            guard state.users == 0, !state.isGone, state.session == .open else { return (nil, []) }
            state.isListed = false
            state.closeGeneration &+= 1
            state.session = .closing
            let io = Array(state.ioWaiters.values)
            state.ioWaiters = [:]
            return (state.closeGeneration, io)
        }
        ioWaiters.forEach { $0(.phoneLocked) }
        if let closeGeneration { startClose(generation: closeGeneration) }
    }

    private func startClose(generation: UInt64) {
        DispatchQueue.main.async { [self] in
            let shouldClose = state.withLockUnchecked { !$0.isGone && $0.session == .closing && $0.closeGeneration == generation }
            guard shouldClose else {
                finishClose(generation: generation)
                return
            }
            let gate = CancellableContinuationGate<Void>()
            device.requestCloseSession(options: nil) { _ in gate.resolve(.success(())) }
            Task { [self] in
                try? await gate.wait(within: .seconds(5), or: PhotosError.phoneGone)
                finishClose(generation: generation)
            }
        }
    }

    private func finishClose(generation: UInt64) {
        let (waiters, gone) = state.withLockUnchecked { state -> ([CancellableContinuationGate<Void>], Bool) in
            guard state.session == .closing, state.closeGeneration == generation else { return ([], state.isGone) }
            state.session = .closed
            let waiting = Array(state.closeWaiters.values)
            state.closeWaiters = [:]
            return (waiting, state.isGone)
        }
        let result: Result<Void, any Error> = gone ? .failure(PhotosError.phoneGone) : .success(())
        waiters.forEach { $0.resolve(result) }
    }

    private func startOpen() {
        DispatchQueue.main.async { [self] in
            enum Kickoff {
                case request
                case abort([CancellableContinuationGate<Void>], any Error)
                case ignore
            }
            let kickoff = state.withLockUnchecked { state -> Kickoff in
                guard state.session == .opening else { return .ignore }
                if state.isGone {
                    state.session = .closed
                    let waiters = Array(state.openWaiters.values)
                    state.openWaiters = [:]
                    return .abort(waiters, PhotosError.phoneGone)
                }
                if state.users == 0 {
                    state.session = .closed
                    let waiters = Array(state.openWaiters.values)
                    state.openWaiters = [:]
                    return .abort(waiters, CancellationError())
                }
                return .request
            }
            switch kickoff {
            case .ignore:
                return
            case .abort(let waiters, let error):
                waiters.forEach { $0.resolve(.failure(error)) }
                return
            case .request:
                device.delegate = self
                device.mediaPresentation = .originalAssets
                device.requestOpenSession(options: nil) { [self] error in
                    finishOpen(error: error)
                }
            }
        }
    }

    private func finishOpen(error: (any Error)?) {
        enum Action {
            case fail([CancellableContinuationGate<Void>], any Error)
            case succeed([CancellableContinuationGate<Void>])
            case closeAbandoned([CancellableContinuationGate<Void>], UInt64)
            case ignore
        }
        let action = state.withLockUnchecked { state -> Action in
            guard state.session == .opening else { return .ignore }
            let waiters = Array(state.openWaiters.values)
            state.openWaiters = [:]
            guard !state.isGone else {
                state.session = .closed
                return .fail(waiters, PhotosError.phoneGone)
            }
            if let error, (error as NSError).code != Self.alreadyOpen {
                state.session = .closed
                return .fail(waiters, Self.failure(error))
            }
            if state.users == 0 {
                state.isListed = false
                state.closeGeneration &+= 1
                state.session = .closing
                return .closeAbandoned(waiters, state.closeGeneration)
            }
            state.session = .open
            return .succeed(waiters)
        }
        switch action {
        case .ignore:
            break
        case .fail(let waiters, let error):
            waiters.forEach { $0.resolve(.failure(error)) }
        case .succeed(let waiters):
            waiters.forEach { $0.resolve(.success(())) }
        case .closeAbandoned(let waiters, let generation):
            waiters.forEach { $0.resolve(.failure(CancellationError())) }
            startClose(generation: generation)
        }
    }

    private func open() async throws {
        enum Step {
            case gone
            case abandoned
            case ready
            case waitClose(CancellableContinuationGate<Void>, UUID)
            case waitOpen(CancellableContinuationGate<Void>, UUID, startRequest: Bool)
        }
        while true {
            try Task.checkCancellation()
            let step = state.withLockUnchecked { state -> Step in
                if state.isGone { return .gone }
                if state.users == 0 { return .abandoned }
                switch state.session {
                case .open:
                    return .ready
                case .closing:
                    let gate = CancellableContinuationGate<Void>()
                    let token = UUID()
                    state.closeWaiters[token] = gate
                    return .waitClose(gate, token)
                case .opening:
                    let gate = CancellableContinuationGate<Void>()
                    let token = UUID()
                    state.openWaiters[token] = gate
                    return .waitOpen(gate, token, startRequest: false)
                case .closed:
                    state.session = .opening
                    let gate = CancellableContinuationGate<Void>()
                    let token = UUID()
                    state.openWaiters[token] = gate
                    return .waitOpen(gate, token, startRequest: true)
                }
            }
            switch step {
            case .gone:
                throw PhotosError.phoneGone
            case .abandoned:
                throw CancellationError()
            case .ready:
                return
            case .waitClose(let gate, let token):
                defer { state.withLockUnchecked { _ = $0.closeWaiters.removeValue(forKey: token) } }
                try await withTaskCancellationHandler { try await gate.wait() } onCancel: { gate.cancel() }
            case .waitOpen(let gate, let token, let startRequest):
                if startRequest { startOpen() }
                defer { state.withLockUnchecked { _ = $0.openWaiters.removeValue(forKey: token) } }
                // It stays silent while it waits for the person to trust this Mac.
                try await gate.wait(within: .seconds(15), or: PhotosError.phoneLocked)
                return
            }
        }
    }

    private static let alreadyOpen = -21347

    private static func failure(_ error: any Error) -> PhotosError {
        let code = (error as NSError).code
        LuttyLog.record.error("iPhone session failed to open: \(code, privacy: .public)")
        // Locked with a passcode, and not authorised to open the device.
        if code == -9943 || code == -21343 { return .phoneLocked }
        return .phone("macOS could not open the iPhone. Unlock it, close Photos and Image Capture, then try again.")
    }

    // MARK: Listing and reading

    /// Every photo and clip on the phone, once the phone has listed them all.
    func files() async throws -> [PhoneFile] {
        try await open()
        var known = -1, changed = ContinuousClock.now
        while true {
            try Task.checkCancellation()
            let (isListed, isGone, isOpen) = state.withLockUnchecked { ($0.isListed, $0.isGone, $0.session == .open) }
            if isGone { throw PhotosError.phoneGone }
            if !isOpen { throw PhotosError.phoneLocked }
            let (isRestricted, percent, count) = await MainActor.run { [self] in
                (device.isAccessRestrictedAppleDevice, device.contentCatalogPercentCompleted, device.mediaFiles?.count ?? 0)
            }
            if isRestricted {
                state.withLockUnchecked { $0.isListed = false }
                throw PhotosError.phoneLocked
            }
            if count != known {
                known = count
                changed = .now
            }
            let quiet = ContinuousClock.now - changed
            // After it was unlocked, a phone may list its files without firing the complete-catalog callback again.
            // With files arriving, 1s of quiet at 100% suffices; an empty / iCloud-only phone settles after 3s.
            if isListed || (percent >= 100 && quiet > (count > 0 ? .seconds(1) : .seconds(3))) {
                let failure = state.withLockUnchecked { state -> PhotosError? in
                    if state.isGone { return .phoneGone }
                    guard state.session == .open else { return .phoneLocked }
                    state.isListed = true
                    return nil
                }
                if let failure { throw failure }
                break
            }
            guard quiet < .seconds(30) else {
                throw PhotosError.phone("The iPhone did not list its photos. Unlock it, unplug it and plug it in again.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        // Convert in small slices on MainActor so large libraries never stall the UI.
        let raw = await MainActor.run { [self] in RawItems(items: device.mediaFiles ?? []) }
        let collector = FileCollector()
        let chunkSize = 256
        for start in stride(from: 0, to: raw.items.count, by: chunkSize) {
            try Task.checkCancellation()
            if isGone { throw PhotosError.phoneGone }
            let end = min(raw.items.count, start + chunkSize)
            await MainActor.run {
                for item in raw.items[start..<end] {
                    guard let file = item as? ICCameraFile else { continue }
                    if collector.seen.insert(ObjectIdentifier(file)).inserted, let parsed = PhoneFile(file) {
                        collector.files.append(parsed)
                    }
                    if let paired = file.pairedRawImage,
                       collector.seen.insert(ObjectIdentifier(paired)).inserted,
                       let parsed = PhoneFile(paired) {
                        collector.files.append(parsed)
                    }
                }
            }
            await Task.yield()
        }
        return collector.files
    }

    func thumbnail(of file: PhoneFile, side: Int) async throws -> Data {
        try await answer(file) { source, done in
            source.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: side], completion: done)
        }
    }

    func read(_ file: PhoneFile, at offset: UInt64, count: Int) async throws -> Data {
        try await answer(file) { source, done in
            source.requestReadData(atOffset: off_t(offset), length: off_t(count), completion: done)
        }
    }

    private func answer(_ file: PhoneFile, _ ask: (ICCameraFile, @escaping @Sendable (Data?, (any Error)?) -> Void) -> Void) async throws -> Data {
        guard let source = file.source else { throw PhotosError.phoneGone }
        let gate = CancellableContinuationGate<Data>()
        let token = try registerIO(gate)
        defer { unregisterIO(token) }
        let problem = PhotosError.phone("\(file.name) could not be read from the iPhone. Keep it unlocked, then try again.")
        ask(source) { data, _ in
            if let data, !data.isEmpty { gate.resolve(.success(data)) } else { gate.resolve(.failure(problem)) }
        }
        do { return try await gate.wait(within: .seconds(30), or: problem) } catch {
            // The error of a pulled cable or locked screen can arrive before the delegate callback.
            guard (error as? PhotosError) == problem else { throw error }
            try await Task.sleep(for: .milliseconds(300))
            if isGone { throw PhotosError.phoneGone }
            if !isReady { throw PhotosError.phoneLocked }
            throw problem
        }
    }

    // MARK: Device delegate

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        // A locked iPhone reports an empty catalog as complete before it is unlocked.
        guard !device.isAccessRestrictedAppleDevice else { return }
        state.withLockUnchecked {
            if !$0.isGone && $0.session == .open { $0.isListed = true }
        }
    }

    /// What it listed while it was locked was nothing.
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { state.withLockUnchecked { $0.isListed = false } }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        let ioWaiters = state.withLockUnchecked { state -> [@Sendable (PhotosError) -> Void] in
            state.isListed = false
            defer { state.ioWaiters = [:] }
            return Array(state.ioWaiters.values)
        }
        ioWaiters.forEach { $0(.phoneLocked) }
    }

    func didRemove(_ device: ICDevice) { markGone() }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        let (ioWaiters, gone) = state.withLockUnchecked { state -> ([@Sendable (PhotosError) -> Void], Bool) in
            if state.session == .open { state.session = .closed }
            state.isListed = false
            let io = Array(state.ioWaiters.values)
            state.ioWaiters = [:]
            return (io, state.isGone)
        }
        let failure: PhotosError = gone ? .phoneGone : .phoneLocked
        ioWaiters.forEach { $0(failure) }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {}
    func device(_ device: ICDevice, didEncounterError error: (any Error)?) {}
    func deviceDidBecomeReady(_ device: ICDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
}
