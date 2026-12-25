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

    private struct StillCluster {
        var original: PhoneFile?
        var edited: PhoneFile?
        var raw: PhoneFile?

        var anchor: PhoneFile? { original ?? raw ?? edited }
        var current: PhoneFile? { edited ?? original ?? raw }
        var date: Date { anchor?.date ?? .distantPast }
    }

    /// Puts the files of one shot together. When in doubt, keeps both pictures rather than dropping one.
    /// The short clip of a Live Photo belongs to its still, and is left out only when paired by group ID or capture time.
    static func shots(_ files: [PhoneFile]) -> [(item: RollItem, shot: [PhoneFile])] {
        var byGroupID: [String: [PhoneFile]] = [:]
        var groupOrder: [String] = []
        var byStem: [String: [PhoneFile]] = [:]
        var stemOrder: [String] = []

        for file in files {
            guard !recordings.contains(where: { file.baseStem.hasPrefix($0) }) else { continue }
            if let groupID = file.groupID {
                if byGroupID[groupID] == nil { groupOrder.append(groupID) }
                byGroupID[groupID, default: []].append(file)
            } else {
                let key = "\(file.folder)/\(file.baseStem)"
                if byStem[key] == nil { stemOrder.append(key) }
                byStem[key, default: []].append(file)
            }
        }

        var result: [(item: RollItem, shot: [PhoneFile])] = []
        for groupID in groupOrder {
            if let bucket = byGroupID[groupID] {
                result += emitGrouped(bucket)
            }
        }
        for key in stemOrder {
            if let bucket = byStem[key] {
                result += emitUngrouped(bucket)
            }
        }
        return result
    }

    /// Files sharing an explicit ImageCaptureCore group/related/originating UUID.
    private static func emitGrouped(_ bucket: [PhoneFile]) -> [(item: RollItem, shot: [PhoneFile])] {
        let stills = bucket.filter { $0.kind != .movie }
        let movies = bucket.filter { $0.kind == .movie }
        guard !stills.isEmpty else {
            return emitMovies(movies, allowSinglePair: true)
        }
        // In an explicit group with a still, the paired movie is a Live Photo clip and stays out.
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
        return clusters.compactMap(makeStillShot)
    }

    /// Files without a group UUID that share folder and base stem: pair only unambiguous edit, RAW, or Live Photo pairs.
    private static func emitUngrouped(_ bucket: [PhoneFile]) -> [(item: RollItem, shot: [PhoneFile])] {
        let stills = bucket.filter { $0.kind != .movie }
        let movies = bucket.filter { $0.kind == .movie }
        var clusters: [StillCluster] = []

        for file in stills where !file.isEdited && file.kind != .raw {
            clusters.append(StillCluster(original: file))
        }
        for file in stills where file.kind == .raw {
            if let idx = clusters.firstIndex(where: { $0.raw == nil && abs($0.date.timeIntervalSince(file.date)) <= pairGap }) {
                clusters[idx].raw = file
            } else {
                clusters.append(StillCluster(raw: file))
            }
        }
        for file in stills where file.isEdited && file.kind != .raw {
            if let idx = clusters.firstIndex(where: { $0.edited == nil && abs($0.date.timeIntervalSince(file.date)) <= pairGap }) {
                clusters[idx].edited = file
            } else if file.baseStem.hasPrefix("IMG_"), clusters.count == 1, clusters[0].edited == nil {
                clusters[0].edited = file
            } else {
                clusters.append(StillCluster(edited: file))
            }
        }

        var result = clusters.compactMap(makeStillShot)
        // A movie is only a Live Photo sidecar when it matches a still's capture time; unrelated clips stay.
        let standaloneMovies = movies.filter { movie in
            !clusters.contains { abs($0.date.timeIntervalSince(movie.date)) <= pairGap }
        }
        result += emitMovies(standaloneMovies, allowSinglePair: false)
        return result
    }

    private static func emitMovies(_ movies: [PhoneFile], allowSinglePair: Bool) -> [(item: RollItem, shot: [PhoneFile])] {
        let originals = movies.filter { !$0.isEdited }
        let edited = movies.filter { $0.isEdited }
        var pairs: [(anchor: PhoneFile, current: PhoneFile)] = originals.map { ($0, $0) }
        for edit in edited {
            if let idx = pairs.firstIndex(where: { !$0.current.isEdited && abs($0.anchor.date.timeIntervalSince(edit.date)) <= pairGap }) {
                pairs[idx].current = edit
            } else if (allowSinglePair || edit.baseStem.hasPrefix("IMG_")), pairs.count == 1, !pairs[0].current.isEdited {
                pairs[0].current = edit
            } else {
                pairs.append((edit, edit))
            }
        }
        return pairs.map { pair in
            let taken = CameraClock(photoDate: pair.anchor.date)
            let name = pair.anchor.baseStem
            let item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: .clip, taken: taken,
                                hasRAW: false, hasJPEG: false, bytes: pair.current.size, canOpen: true)
            return (item: item, shot: [pair.current])
        }
    }

    private static func makeStillShot(_ cluster: StillCluster) -> (item: RollItem, shot: [PhoneFile])? {
        guard let current = cluster.current, let anchor = cluster.anchor else { return nil }
        var shot = [current]
        if let raw = cluster.raw, current.kind != .raw { shot.append(raw) }
        let taken = CameraClock(photoDate: anchor.date)
        let name = anchor.baseStem
        let hasRAW = cluster.raw != nil
        let hasJPEG = current.kind != .raw
        let canOpen = hasJPEG || shot.contains { $0.isSonyRaw }
        let item = RollItem(id: RollItem.id(name: name, taken: taken), name: name, kind: .photo, taken: taken,
                            hasRAW: hasRAW, hasJPEG: hasJPEG, bytes: shot.reduce(0) { $0 + $1.size }, canOpen: canOpen)
        return (item: item, shot: shot)
    }

    private static func choose(_ which: RollFile, from files: [PhoneFile]) -> [PhoneFile] {
        switch which {
        case .quick:
            return RollFile.quick.choose(from: files, kind: { $0.kind })
        case .best:
            // Prefer Sony ARW when present, else HEIC/JPEG, else movie, else other RAW.
            if let arw = files.first(where: { $0.isSonyRaw }) { return [arw] }
            if let still = files.first(where: { $0.kind == .jpeg || $0.kind == .heif }) { return [still] }
            if let movie = files.first(where: { $0.kind == .movie }) { return [movie] }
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
    init?(_ item: ICCameraItem, groupHint: String? = nil) {
        guard let file = item as? ICCameraFile, file.fileSize > 0 else { return nil }
        let ptpName = file.name ?? ""
        let origName = file.originalFilename ?? ""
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

        source = file
        folder = file.parentFolder?.name ?? ""
        name = rawName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        self.baseStem = baseStem
        savedName = suffix.isEmpty ? baseStem : "\(baseStem).\(suffix)"
        groupID = [groupHint, file.groupUUID, file.relatedUUID, file.originatingAssetID]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        self.isEdited = isEdited
        self.kind = kind
        size = UInt64(file.fileSize)
        date = file.exifCreationDate ?? file.fileCreationDate ?? file.creationDate ?? .distantPast
        isSonyRaw = upper == "ARW"
    }
}

/// A connected iPhone. It never gets a camera command: nothing here can send one, change a file or delete one.
final class PhoneLink: NSObject, ICCameraDeviceDelegate, @unchecked Sendable {
    private struct State {
        var users = 0
        var isOpen = false
        /// The phone has listed everything it holds.
        var isListed = false
        var isGone = false
        var closing: Task<Void, Never>?
        /// Pending operations failed immediately if the cable is pulled or the session closes.
        var waiters: [UUID: @Sendable (PhotosError) -> Void] = [:]
    }

    private struct RawItems: @unchecked Sendable {
        let items: [ICCameraItem]
    }

    private final class FileCollector: @unchecked Sendable {
        var files: [PhoneFile] = []
        var seen: Set<ObjectIdentifier> = []
        var hints: [ObjectIdentifier: String] = [:]
    }

    private let device: ICCameraDevice
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let opening = SingleFlightGroup<String, Bool>()

    init(_ device: ICCameraDevice) {
        self.device = device
        super.init()
    }

    var isGone: Bool { state.withLockUnchecked { $0.isGone } }
    var isReady: Bool { state.withLockUnchecked { !$0.isGone && $0.isOpen && $0.isListed } }
    func isFor(_ other: ICDevice) -> Bool { device === other }

    private func register<T: Sendable>(_ gate: CancellableContinuationGate<T>) throws -> UUID {
        let token = UUID()
        let gone = state.withLockUnchecked { state -> Bool in
            if state.isGone { return true }
            state.waiters[token] = { gate.resolve(.failure($0)) }
            return false
        }
        if gone { throw PhotosError.phoneGone }
        return token
    }

    private func unregister(_ token: UUID) {
        state.withLockUnchecked { _ = $0.waiters.removeValue(forKey: token) }
    }

    private func failWaiters(with error: PhotosError) {
        let waiters = state.withLockUnchecked { state -> [@Sendable (PhotosError) -> Void] in
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        waiters.forEach { $0(error) }
    }

    /// It was unplugged. Called on the main queue, where macOS also calls the delegate.
    func markGone() {
        state.withLockUnchecked {
            $0.isGone = true
            $0.isOpen = false
            $0.isListed = false
        }
        device.delegate = nil
        failWaiters(with: .phoneGone)
    }

    // MARK: Session

    func beginUse() { state.withLockUnchecked { $0.users += 1 } }

    /// Closes the session once nobody uses it, so that Lutty holds no phone that is only charging.
    func endUse() {
        let isLast = state.withLockUnchecked { state in
            if state.users > 0 { state.users -= 1 }
            guard state.users == 0, state.isOpen else { return false }
            state.isOpen = false
            state.isListed = false
            return true
        }
        guard isLast else { return }
        closeSession()
    }

    private func closeSession() {
        let closing = Task { [self] in
            let gate = CancellableContinuationGate<Void>()
            device.requestCloseSession(options: nil) { _ in gate.resolve(.success(())) }
            try? await gate.wait(within: .seconds(5), or: PhotosError.phoneGone)
        }
        state.withLockUnchecked { $0.closing = closing }
    }

    private func open() async throws {
        _ = try await opening.run(key: "open") { [self] in
            let (isOpen, isGone, closing) = state.withLockUnchecked { ($0.isOpen, $0.isGone, $0.closing) }
            if isGone { throw PhotosError.phoneGone }
            if isOpen { return true }
            await closing?.value
            try await MainActor.run { [self] in
                guard !isGone else { throw PhotosError.phoneGone }
                device.delegate = self
                device.mediaPresentation = .originalAssets
            }
            let gate = CancellableContinuationGate<Void>()
            let token = try register(gate)
            defer { unregister(token) }
            device.requestOpenSession(options: nil) { [self] error in
                if let error, (error as NSError).code != Self.alreadyOpen {
                    gate.resolve(.failure(Self.failure(error)))
                } else {
                    // If the caller stopped waiting and released the link before open finished, close immediately.
                    let abandoned = state.withLockUnchecked { $0.users == 0 && !$0.isGone }
                    if abandoned {
                        closeSession()
                        gate.cancel()
                    } else {
                        gate.resolve(.success(()))
                    }
                }
            }
            // It stays silent while it waits for the person to trust this Mac.
            try await gate.wait(within: .seconds(15), or: PhotosError.phoneLocked)
            let outcome = state.withLockUnchecked { state -> PhotosError? in
                if state.isGone { return .phoneGone }
                if state.users == 0 { return nil }
                state.isOpen = true
                return nil
            }
            if let outcome { throw outcome }
            if state.withLockUnchecked({ $0.users == 0 }) {
                closeSession()
                throw CancellationError()
            }
            return true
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
            let (isListed, isGone, isOpen) = state.withLockUnchecked { ($0.isListed, $0.isGone, $0.isOpen) }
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
                state.withLockUnchecked { $0.isListed = true }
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
                    let fileID = ObjectIdentifier(file)
                    var hint = collector.hints[fileID]
                    if let paired = file.pairedRawImage {
                        let pairedID = ObjectIdentifier(paired)
                        let shared = [hint, collector.hints[pairedID], file.groupUUID, paired.groupUUID, file.relatedUUID, paired.relatedUUID]
                            .compactMap { $0 }.first { !$0.isEmpty } ?? "pair-\(UInt(bitPattern: fileID))"
                        hint = shared
                        collector.hints[fileID] = shared
                        collector.hints[pairedID] = shared
                        if collector.seen.insert(pairedID).inserted, let parsed = PhoneFile(paired, groupHint: shared) {
                            collector.files.append(parsed)
                        }
                    }
                    if collector.seen.insert(fileID).inserted, let parsed = PhoneFile(file, groupHint: hint) {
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
        guard !isGone, let source = file.source else { throw PhotosError.phoneGone }
        guard state.withLockUnchecked({ $0.isOpen }) else { throw PhotosError.phoneLocked }
        let gate = CancellableContinuationGate<Data>()
        let token = try register(gate)
        defer { unregister(token) }
        let problem = PhotosError.phone("\(file.name) could not be read from the iPhone. Keep it unlocked, then try again.")
        ask(source) { data, _ in
            if let data, !data.isEmpty { gate.resolve(.success(data)) } else { gate.resolve(.failure(problem)) }
        }
        do { return try await gate.wait(within: .seconds(30), or: problem) } catch {
            // The error of a pulled cable can arrive before the news that it was pulled.
            guard (error as? PhotosError) == problem else { throw error }
            try await Task.sleep(for: .milliseconds(300))
            if isGone { throw PhotosError.phoneGone }
            if !state.withLockUnchecked({ $0.isOpen }) { throw PhotosError.phoneLocked }
            throw problem
        }
    }

    // MARK: Device delegate

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
        // A locked iPhone reports an empty catalog as complete before it is unlocked.
        guard !device.isAccessRestrictedAppleDevice else { return }
        state.withLockUnchecked { $0.isListed = true }
    }

    /// What it listed while it was locked was nothing.
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { state.withLockUnchecked { $0.isListed = false } }

    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
        state.withLockUnchecked { $0.isListed = false }
        failWaiters(with: .phoneLocked)
    }

    func didRemove(_ device: ICDevice) { markGone() }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        let gone = state.withLockUnchecked { state -> Bool in
            state.isOpen = false
            state.isListed = false
            return state.isGone
        }
        failWaiters(with: gone ? .phoneGone : .phoneLocked)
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
