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

    /// Puts the files of one shot together. The short clip of a Live Photo belongs to its still, and is left out.
    static func shots(_ files: [PhoneFile]) -> [(item: RollItem, shot: [PhoneFile])] {
        var groups: [String: [(file: PhoneFile, stem: String, isEdited: Bool)]] = [:]
        for file in files {
            let stem = (file.name as NSString).deletingPathExtension
            guard !recordings.contains(where: stem.hasPrefix) else { continue }
            // iOS calls the edited version of IMG_1234 IMG_E1234.
            let isEdited = stem.hasPrefix("IMG_E")
            let name = isEdited ? "IMG_\(stem.dropFirst(5))" : stem
            groups["\(file.folder)/\(name)", default: []].append((file, name, isEdited))
        }
        return groups.values.compactMap { group in
            let stills = group.filter { $0.file.kind != .movie }, shown = stills.isEmpty ? group : stills
            let raw = shown.first { $0.file.kind == .raw }, pictures = shown.filter { $0.file.kind != .raw }
            let original = pictures.first { !$0.isEdited } ?? raw
            guard let current = pictures.first(where: { $0.isEdited }) ?? original, let first = original ?? pictures.first else { return nil }
            var shot = [current.file]
            if let raw, current.file.kind != .raw { shot.append(raw.file) }
            // The original says when it was taken, as Photos does.
            let taken = CameraClock(fileDate: first.file.date)
            let item = RollItem(id: RollItem.id(name: first.stem, taken: taken), name: first.stem, kind: stills.isEmpty ? .clip : .photo,
                                taken: taken, hasRAW: raw != nil, hasJPEG: !stills.isEmpty && current.file.kind != .raw,
                                bytes: shot.reduce(0) { $0 + $1.size })
            return (item: item, shot: shot)
        }
    }

    // MARK: Pictures

    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        if let known = previews[item.id, size] { return known }
        return try await gate.run(size, urgency) {
            if let known = previews[item.id, size] { return known }
            let (link, files) = try await find(item)
            guard let file = RollFile.quick.choose(from: files, kind: { $0.kind }).first else { throw PhotosError.missing(item.name) }
            let side = size == .tile ? CardPreview.tileSize : CardPreview.screenSize
            let small = try await link.thumbnail(of: file, side: side)
            let picture = try await offThread { try CardPreview.reduce(small, to: side, name: item.name) }
            if urgency != .background { previews[item.id, size] = picture }
            return picture
        }
    }

    // MARK: Files

    private func find(_ item: RollItem) async throws -> (link: PhoneLink, files: [PhoneFile]) {
        if let link = held.withLock({ $0 }), !link.isGone, let files = index.withLock({ $0[item.id] }) { return (link, files) }
        // The iPhone was away and is back, so its files have to be listed again.
        _ = try await load()
        guard let link = held.withLock({ $0 }), let files = index.withLock({ $0[item.id] }) else {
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
            let wanted = which.choose(from: known, kind: { $0.kind })
            let cached = wanted.compactMap { file in cache.existing(item.id, name: file.name, size: file.size).map { (url: $0, date: file.date) } }
            if !wanted.isEmpty, cached.count == wanted.count {
                progress(1)
                return cached
            }
        }
        let (link, files) = try await find(item)
        let wanted = which.choose(from: files, kind: { $0.kind })
        let all = FileProgress(total: wanted.reduce(0) { $0 + $1.size }, report: progress)
        var fetched: [(url: URL, date: Date)] = [], done: UInt64 = 0
        for file in wanted {
            let report = all.reporter(after: done)
            let url = try await cache.file(item.id, name: file.name, size: file.size) { folder in
                try await VerifiedCopy(name: file.name, size: file.size,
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
    var name: String
    var kind: CardFile.Kind
    var size: UInt64
    var date: Date

    /// Nil for what Lutty leaves out: folders, sound, the notes of an edit, and screenshots, which are the only PNGs.
    init?(_ item: ICCameraItem) {
        guard let file = item as? ICCameraFile, let name = file.originalFilename ?? file.name, file.fileSize > 0 else { return nil }
        let suffix = (name as NSString).pathExtension
        guard let kind = suffix.uppercased() == "DNG" ? CardFile.Kind.raw : CardFile.Kind(fileExtension: suffix), kind.isMedia else { return nil }
        source = file
        folder = file.parentFolder?.name ?? ""
        self.name = name.replacingOccurrences(of: "/", with: "-")
        self.kind = kind
        size = UInt64(file.fileSize)
        date = file.exifCreationDate ?? file.fileCreationDate ?? file.creationDate ?? .distantPast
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
    }

    private let device: ICCameraDevice
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let opening = SingleFlightGroup<String, Bool>()

    init(_ device: ICCameraDevice) {
        self.device = device
        super.init()
    }

    var isGone: Bool { state.withLockUnchecked { $0.isGone } }
    func isFor(_ other: ICDevice) -> Bool { device === other }

    /// It was unplugged. Called on the main queue, where macOS also calls the delegate.
    func markGone() {
        state.withLockUnchecked {
            $0.isGone = true
            $0.isOpen = false
        }
        device.delegate = nil
    }

    // MARK: Session

    func beginUse() { state.withLockUnchecked { $0.users += 1 } }

    /// Closes the session once nobody uses it, so that Lutty holds no phone that is only charging.
    func endUse() {
        let isLast = state.withLockUnchecked { state in
            state.users -= 1
            guard state.users == 0, state.isOpen else { return false }
            state.isOpen = false
            state.isListed = false
            return true
        }
        guard isLast else { return }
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
            device.delegate = self
            device.mediaPresentation = .originalAssets
            let gate = CancellableContinuationGate<Void>()
            device.requestOpenSession(options: nil) { error in
                if let error, (error as NSError).code != Self.alreadyOpen { gate.resolve(.failure(Self.failure(error))) } else {
                    gate.resolve(.success(()))
                }
            }
            // It stays silent while it waits for the person to trust this Mac.
            try await gate.wait(within: .seconds(15), or: PhotosError.phoneLocked)
            state.withLockUnchecked { $0.isOpen = !$0.isGone }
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
            let (isListed, isGone) = state.withLockUnchecked { ($0.isListed, $0.isGone) }
            if isGone { throw PhotosError.phoneGone }
            let (isRestricted, percent, count) = await MainActor.run { [self] in
                (device.isAccessRestrictedAppleDevice, device.contentCatalogPercentCompleted, device.mediaFiles?.count ?? 0)
            }
            if isRestricted { throw PhotosError.phoneLocked }
            if count != known {
                known = count
                changed = .now
            }
            let quiet = ContinuousClock.now - changed
            // After it was unlocked, a phone lists its files without saying when it is done.
            if isListed || (percent >= 100 && count > 0 && quiet > .seconds(1)) { break }
            guard quiet < .seconds(30) else {
                throw PhotosError.phone("The iPhone did not list its photos. Unlock it, unplug it and plug it in again.")
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return await MainActor.run { [self] in (device.mediaFiles ?? []).compactMap(PhoneFile.init) }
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
        let gate = CancellableContinuationGate<Data>()
        let problem = PhotosError.phone("\(file.name) could not be read from the iPhone. Keep it unlocked, then try again.")
        ask(source) { data, _ in
            if let data, !data.isEmpty { gate.resolve(.success(data)) } else { gate.resolve(.failure(problem)) }
        }
        do { return try await gate.wait(within: .seconds(30), or: problem) } catch {
            // The error of a pulled cable can arrive before the news that it was pulled.
            guard (error as? PhotosError) == problem else { throw error }
            try await Task.sleep(for: .milliseconds(300))
            throw isGone ? PhotosError.phoneGone : problem
        }
    }

    // MARK: Device delegate

    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) { state.withLockUnchecked { $0.isListed = true } }
    /// What it listed while it was locked was nothing.
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) { state.withLockUnchecked { $0.isListed = false } }
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
    func didRemove(_ device: ICDevice) { markGone() }
    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {
        state.withLockUnchecked {
            $0.isOpen = false
            $0.isListed = false
        }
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
