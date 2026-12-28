import Darwin
import Foundation
import LuttyFoundation

public enum ArrivalSelectionReason: String, Codable, Equatable, Sendable {
    case shoot, fiveStars = "five-stars", newest, alreadyHandled = "already-handled", alreadySent = "already-sent", noPhotos = "no-photos", tooOld = "too-old", growing
}

public struct ArrivalPlan: Equatable, Sendable {
    public var chosen: [RollItem]
    public var passedOver: [RollItem]
    public var reason: ArrivalSelectionReason
    public var skippedGrowingCount: Int
    public var skippedUnsupportedCount: Int
    public var skippedAlreadySentCount: Int
    public var skippedTooOldCount: Int

    public init(
        chosen: [RollItem], passedOver: [RollItem], reason: ArrivalSelectionReason,
        skippedGrowingCount: Int = 0, skippedUnsupportedCount: Int = 0,
        skippedAlreadySentCount: Int = 0, skippedTooOldCount: Int = 0
    ) {
        self.chosen = chosen; self.passedOver = passedOver; self.reason = reason
        self.skippedGrowingCount = skippedGrowingCount; self.skippedUnsupportedCount = skippedUnsupportedCount
        self.skippedAlreadySentCount = skippedAlreadySentCount; self.skippedTooOldCount = skippedTooOldCount
    }

    public func emptyMessage(for source: ArrivalSourceKind) -> String {
        switch reason {
        case .growing:
            skippedGrowingCount == 1
                ? "1 photo in \(source.phrase) is still being written."
                : "\(skippedGrowingCount) photos in \(source.phrase) are still being written."
        case .tooOld:
            source == .card
                ? "No photos from the last seven days were found on \(source.phrase)."
                : "No new photos taken since watching began were found in \(source.phrase)."
        case .alreadySent: "Every new photo from \(source.phrase) was already sent."
        case .alreadyHandled: "Every photo from \(source.phrase) has already been handled."
        case .noPhotos: "No usable photos were found in \(source.phrase)."
        case .shoot, .fiveStars, .newest: ""
        }
    }
}

/// Pure selection rules and source keys for turning an arrival's items into at most one draft.
public enum ArrivalDraftPlanner: Sendable {
    public static let maximumPhotosPerDraft = 10
    public static let newCardWindowDays = 7

    /// Camera wall-clock time `days` before `now` (used only the first time a card is seen).
    public static func cutoffClock(
        days: Int = newCardWindowDays, before now: Date = Date(), zone: TimeZone = .current
    ) -> CameraClock {
        CameraClock(fileDate: now.addingTimeInterval(-TimeInterval(max(0, days)) * 86_400), zone: zone)
    }

    public static func defaultVolumeUUID(for volume: URL) -> String? {
        guard let values = try? volume.standardizedFileURL.resourceValues(forKeys: [.isVolumeKey, .volumeUUIDStringKey]),
              values.isVolume == true,
              let uuid = values.volumeUUIDString?.trimmingCharacters(in: .whitespacesAndNewlines),
              !uuid.isEmpty else { return nil }
        return uuid
    }

    /// Stable key for a camera card: its volume UUID when mounted, or its canonical path for a plain test folder.
    public static func cardSourceKey(
        for volume: URL, volumeUUID: @Sendable (URL) -> String? = defaultVolumeUUID
    ) -> String {
        let standardized = volume.standardizedFileURL
        if let uuid = volumeUUID(standardized)?.trimmingCharacters(in: .whitespacesAndNewlines), !uuid.isEmpty {
            return "card:uuid:\(uuid)"
        }
        return "card:path:\(standardized.resolvingSymlinksInPath().standardizedFileURL.path)"
    }

    public static func folderSourceKey(for folder: URL) -> String {
        "folder:\(folder.resolvingSymlinksInPath().standardizedFileURL.path)"
    }

    /// A whole shoot keeps all eligible captures for later ranking. Quick preparation takes
    /// only the newest five-star photos, or one recent photo when none has five stars.
    public static func plan(
        items: [RollItem], marks: [RollItem.ID: MediaMark],
        handled: Set<RollItem.ID>, alreadySent: Set<RollItem.ID>,
        limit: Int = maximumPhotosPerDraft,
        sinceDate: Date? = nil, firstCardCutoff: CameraClock? = nil, cardEvictedThrough: CameraClock? = nil,
        growingCount: Int = 0, ignoreGrowing: Bool = false, wholeShoot: Bool = false
    ) -> ArrivalPlan {
        let photos = wholeShoot ? items : items.filter { $0.kind == .photo }
        var usable: [RollItem] = [], oldPassedOver: [RollItem] = []
        var sawHandled = false, skippedSent = 0, skippedUnsupported = 0, skippedOld = 0

        var seen = Set<RollItem.ID>()
        for item in photos where seen.insert(item.id).inserted {
            if handled.contains(item.id) { sawHandled = true; continue }
            if let evicted = cardEvictedThrough, item.taken <= evicted { sawHandled = true; continue }
            if alreadySent.contains(item.id) { skippedSent += 1; continue }
            if MediaMark(chosen: marks[item.id], cameraStars: item.rating) == .reject { continue }
            if !item.canOpen { skippedUnsupported += 1; continue }
            if let sinceDate, let created = item.createdAt, created < sinceDate { skippedOld += 1; continue }
            if let firstCardCutoff, item.taken < firstCardCutoff { skippedOld += 1; oldPassedOver.append(item); continue }
            usable.append(item)
        }

        func empty(_ reason: ArrivalSelectionReason, passed: [RollItem] = []) -> ArrivalPlan {
            ArrivalPlan(
                chosen: [], passedOver: passed, reason: reason,
                skippedGrowingCount: growingCount, skippedUnsupportedCount: skippedUnsupported,
                skippedAlreadySentCount: skippedSent, skippedTooOldCount: skippedOld
            )
        }
        if growingCount > 0 && !ignoreGrowing { return empty(.growing) }

        usable.sort { ($0.taken, $0.name) > ($1.taken, $1.name) }
        guard !usable.isEmpty else {
            let reason: ArrivalSelectionReason = growingCount > 0 ? .growing : photos.isEmpty ? .noPhotos :
                sawHandled ? .alreadyHandled : skippedSent > 0 ? .alreadySent : skippedOld > 0 ? .tooOld : .noPhotos
            return empty(reason, passed: oldPassedOver)
        }

        let maxCount = max(1, min(maximumPhotosPerDraft, limit))
        let starred = usable.filter { MediaMark(chosen: marks[$0.id], cameraStars: $0.rating) == .pick }
        let chosen = wholeShoot ? usable : starred.isEmpty ? [usable[0]] : Array(starred.prefix(maxCount))
        let chosenIDs = Set(chosen.map(\.id))
        return ArrivalPlan(
            chosen: chosen, passedOver: usable.filter { !chosenIDs.contains($0.id) } + oldPassedOver,
            reason: wholeShoot ? .shoot : starred.isEmpty ? .newest : .fiveStars,
            skippedGrowingCount: growingCount, skippedUnsupportedCount: skippedUnsupported,
            skippedAlreadySentCount: skippedSent, skippedTooOldCount: skippedOld
        )
    }

    /// Returns `true` when `volume` looks like a drone card (folder layout only; never reads USB names).
    public static func looksLikeDroneCard(_ volume: URL) -> Bool {
        if let maker = CardMaker.recognise(volume) { return maker.id == .dji }
        let dcim = volume.appending(path: "DCIM", directoryHint: .isDirectory)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: dcim, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return false }
        return entries.contains {
            let name = $0.lastPathComponent.uppercased()
            return name.hasPrefix("DJI_") || name == "HYPERLAPSE" || name == "PANORAMA"
        }
    }
}

public struct FolderSettledScan: Equatable, Sendable {
    public var settled: [URL]
    public var growing: [URL]
    public init(settled: [URL], growing: [URL]) { self.settled = settled; self.growing = growing }
}

/// Scans a local folder for photos and clips, pairing RAW+JPEG like `ReceivedRoll`, computing content fingerprints
/// on demand off the main actor, and skipping files still being written. Never writes to the folder.
public final class FolderArrivalRoll: CameraRoll {
    private struct Shot: Sendable {
        var item: RollItem
        var files: [(url: URL, kind: CardFile.Kind)]
    }

    private static let mediaExtensions: Set<String> = ["mov", "mp4", "m4v", "jpg", "jpeg", "hif", "heif", "heic", "arw", "png", "tif", "tiff"]
    private static let fingerprintEdgeBytes = 64 * 1024

    public let folder: URL
    public let settledFiles: [URL]
    public let growingFiles: [URL]
    private let itemsList: [RollItem]
    private let shotsByID: [RollItem.ID: Shot]

    public init(folder: URL, settledFiles: [URL], growingFiles: [URL] = []) {
        self.folder = folder.standardizedFileURL
        self.settledFiles = settledFiles.map(\.standardizedFileURL)
        self.growingFiles = growingFiles.map(\.standardizedFileURL)
        var shots: [RollItem.ID: Shot] = [:]
        for url in self.settledFiles {
            guard let built = Self.makeEntry(for: url) else { continue }
            var item = built.item, copy = 1, merged = false
            let file = (url: url, kind: built.kind), baseID = item.id
            while let known = shots[item.id] {
                if known.files.contains(where: { $0.url == url }) { merged = true; break }
                if !known.files.contains(where: { $0.kind == file.kind }), known.item.kind == item.kind {
                    var updated = known
                    updated.files.append(file)
                    updated.item.hasRAW = known.item.hasRAW || item.hasRAW
                    updated.item.hasJPEG = known.item.hasJPEG || item.hasJPEG
                    updated.item.rating = max(known.item.rating, item.rating)
                    updated.item.bytes += item.bytes
                    shots[item.id] = updated; merged = true; break
                }
                copy += 1; item.id = "\(baseID)#\(copy)"
            }
            if !merged { shots[item.id] = Shot(item: item, files: [file]) }
        }
        self.shotsByID = shots
        self.itemsList = shots.values.map(\.item).sorted { ($0.taken, $0.name) > ($1.taken, $1.name) }
    }

    /// Content fingerprint (`fp:<size>:<sha256 of head 64 KB + tail 64 KB>`). Read off `@MainActor` only when needed.
    public static func contentFingerprint(for url: URL) -> String? {
        guard let info = FileStatIdentity.stat(at: url), (info.mode & S_IFMT) == S_IFREG, info.size >= 0 else { return nil }
        let fd = url.withUnsafeFileSystemRepresentation { p -> Int32 in
            guard let p else { return -1 }
            return Darwin.open(p, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return nil }
        defer { _ = Darwin.close(fd) }

        let size = Int(info.size)
        func readSlice(offset: Int, count: Int) -> Data? {
            guard count > 0 else { return Data() }
            var buffer = Data(count: count), done = 0
            while done < count {
                let n = buffer.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return -1 }
                    return Darwin.pread(fd, base.advanced(by: done), count - done, off_t(offset + done))
                }
                if n < 0, errno == EINTR { continue }
                guard n > 0 else { return nil }
                done += n
            }
            return buffer
        }

        var sample = Data()
        if size <= fingerprintEdgeBytes * 2 {
            guard let whole = readSlice(offset: 0, count: size) else { return nil }
            sample.append(whole)
        } else {
            guard let head = readSlice(offset: 0, count: fingerprintEdgeBytes),
                  let tail = readSlice(offset: size - fingerprintEdgeBytes, count: fingerprintEdgeBytes) else { return nil }
            sample.append(head); sample.append(tail)
        }
        return "fp:\(size):\(SHA256Hex.hash(sample))"
    }

    public func contentFingerprints(for id: RollItem.ID) -> [String] {
        (shotsByID[id]?.files ?? []).compactMap { Self.contentFingerprint(for: $0.url) }
    }

    public var allItemFingerprints: [(id: RollItem.ID, fileKeys: [String])] {
        itemsList.map { ($0.id, contentFingerprints(for: $0.id)) }
    }

    public static func scan(
        folder: URL, settleInterval: Duration = .milliseconds(150), checkWholeFile: Bool = true
    ) async throws -> FolderArrivalRoll {
        let std = folder.standardizedFileURL
        guard let st = FileStatIdentity.stat(at: std) else { throw CameraError.card("‘\(std.lastPathComponent)’ could not be found.") }
        guard (st.mode & S_IFMT) != S_IFLNK else { throw CameraError.card("Symbolic links are not supported as a watched folder.") }
        guard (st.mode & S_IFMT) == S_IFDIR else { throw CameraError.card("‘\(std.lastPathComponent)’ is not a folder.") }
        let res = try await scanSettled(in: std, settleInterval: settleInterval, checkWholeFile: checkWholeFile)
        return FolderArrivalRoll(folder: std, settledFiles: res.settled, growingFiles: res.growing)
    }

    public static func scanSettled(
        in folder: URL, settleInterval: Duration = .milliseconds(150), checkWholeFile: Bool = true
    ) async throws -> FolderSettledScan {
        let children = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ).map(\.standardizedFileURL).sorted { $0.path < $1.path }

        let firstPass: [(URL, FileStatIdentity)] = children.compactMap { url in
            guard mediaExtensions.contains(url.pathExtension.lowercased()),
                  let info = FileStatIdentity.stat(at: url), (info.mode & S_IFMT) == S_IFREG else { return nil }
            return (url, info)
        }
        guard !firstPass.isEmpty else { return FolderSettledScan(settled: [], growing: []) }
        if settleInterval > .zero { try await Task.sleep(for: settleInterval) }

        var settled: [URL] = [], growing: [URL] = []
        for (url, before) in firstPass {
            guard let after = FileStatIdentity.stat(at: url), (after.mode & S_IFMT) == S_IFREG else { continue }
            let stable = before.size > 0 && before.size == after.size
                && before.mtimeSeconds == after.mtimeSeconds && before.mtimeNanoseconds == after.mtimeNanoseconds
            guard stable else { growing.append(url); continue }
            if checkWholeFile, let kind = CardFile.Kind(fileExtension: url.pathExtension),
               WholeFile.canCheck(kind, extension: url.pathExtension), !WholeFile.isWhole(url, kind) {
                growing.append(url); continue
            }
            settled.append(url)
        }
        return FolderSettledScan(settled: settled, growing: growing)
    }

    private static func makeEntry(for url: URL) -> (item: RollItem, kind: CardFile.Kind)? {
        if let received = RollItem(received: url), let kind = CardFile.Kind(fileExtension: url.pathExtension) {
            return (received, kind)
        }
        guard let info = FileStatIdentity.stat(at: url), (info.mode & S_IFMT) == S_IFREG else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        let taken = CameraClock(fileDate: Date(timeIntervalSince1970: Double(info.mtimeSeconds) + Double(info.mtimeNanoseconds) / 1e9))
        let clip = ["mov", "mp4", "m4v"].contains(url.pathExtension.lowercased())
        return (RollItem(
            id: RollItem.id(name: stem, taken: taken), name: stem, kind: clip ? .clip : .photo, taken: taken,
            hasRAW: false, hasJPEG: !clip, bytes: UInt64(max(0, info.size)), canOpen: true
        ), clip ? .movie : .jpeg)
    }

    private func chosenFiles(_ item: RollItem, _ which: RollFile) throws -> [(url: URL, kind: CardFile.Kind)] {
        guard let shot = shotsByID[item.id] else { throw CameraError.card("\(item.name) is no longer in the folder.") }
        return which.choose(from: shot.files, kind: \.kind)
    }

    public func items() -> AsyncThrowingStream<[RollItem], any Error> {
        let list = itemsList; return AsyncThrowingStream { $0.yield(list); $0.finish() }
    }

    public func preview(_ item: RollItem, _ size: RollPreview, _ urgency: RollUrgency) async throws -> Data {
        guard let file = try chosenFiles(item, .quick).first else { throw CameraError.card("\(item.name) is no longer in the folder.") }
        let screen = try await offThread { try CardPreview.screen(photo: file.url) }
        return size == .tile ? try await offThread { try CardPreview.reduce(screen, to: CardPreview.tileSize, name: item.name) } : screen
    }

    public func files(_ item: RollItem, _ which: RollFile, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        let files = try chosenFiles(item, which)
        for file in files where FileStatIdentity.stat(at: file.url) == nil {
            throw CameraError.card("\(item.name) is no longer in the folder.")
        }
        progress(1)
        return files.map(\.url)
    }

    public func inPlace(_ item: RollItem) async -> URL? { try? chosenFiles(item, .best).first?.url }

    public func copy(_ item: RollItem, _ which: RollFile, into folder: URL, progress: @escaping @Sendable (Double) -> Void) async throws -> [URL] {
        var copied: [URL] = []
        for url in try await files(item, which, progress: progress) { copied.append(try await VerifiedCopy.keep(url, into: folder)) }
        return copied
    }
}

public enum ArrivalDraftError: LocalizedError, Equatable, Sendable {
    case droneNotSupported
    case simulatedStopAfterDraft(URL)

    public var errorDescription: String? {
        switch self {
        case .droneNotSupported: "Drone cards are not a source for drafts yet."
        case .simulatedStopAfterDraft(let url): "Stopped after saving draft at \(url.path) before updating the arrival record."
        }
    }
}

public struct ArrivalRollScan: Sendable {
    public var roll: any CameraRoll
    public var growingCount: Int
    public init(roll: any CameraRoll, growingCount: Int = 0) { self.roll = roll; self.growingCount = growingCount }
}

public struct ArrivalDraftRequest: Sendable {
    public var source: ArrivalSourceKind
    public var sourceKey: String
    public var items: [RollItem]
    public var files: [URL]
    public var companions: [URL] = []
    public var offsets: [Int] = []
    public var sourceTitles: [String] = []
    public var suggestionLimit = ArrivalDraftPlanner.maximumPhotosPerDraft
    public var projectID: UUID
    public var reason: ArrivalSelectionReason
    public var skippedGrowingCount: Int
    public var now: Date

    public init(
        source: ArrivalSourceKind, sourceKey: String, items: [RollItem], files: [URL],
        projectID: UUID, reason: ArrivalSelectionReason, skippedGrowingCount: Int = 0, now: Date = Date()
    ) {
        self.source = source; self.sourceKey = sourceKey; self.items = items; self.files = files
        self.projectID = projectID; self.reason = reason; self.skippedGrowingCount = skippedGrowingCount; self.now = now
    }
}

public struct ArrivalCreatedDraft: Equatable, Sendable {
    public var projectID: UUID
    public var name: String
    public var packageURL: URL
    public var asked: String
    public var decided: String
    public var ready: Bool
    public var look: String?
    public var target: String?
    public var missing: [String]

    public init(
        projectID: UUID, name: String, packageURL: URL, asked: String, decided: String,
        ready: Bool, look: String? = nil, target: String? = nil, missing: [String] = []
    ) {
        self.projectID = projectID; self.name = name; self.packageURL = packageURL.standardizedFileURL
        self.asked = asked; self.decided = decided; self.ready = ready
        self.look = look; self.target = target; self.missing = missing
    }
}

public struct ArrivalPrepareResult: Equatable, Sendable {
    public var source: ArrivalSourceKind
    public var sourceKey: String
    public var dryRun: Bool
    public var created: Bool
    public var draft: ArrivalCreatedDraft?
    public var plan: ArrivalPlan
    public var reconciledDraftIDs: [UUID]

    public init(
        source: ArrivalSourceKind, sourceKey: String, dryRun: Bool, created: Bool,
        draft: ArrivalCreatedDraft? = nil, plan: ArrivalPlan, reconciledDraftIDs: [UUID] = []
    ) {
        self.source = source; self.sourceKey = sourceKey; self.dryRun = dryRun; self.created = created
        self.draft = draft; self.plan = plan; self.reconciledDraftIDs = reconciledDraftIDs
    }
}

/// Orchestrates one arrival under the cross-process lock. Never writes to the source.
public enum ArrivalDraftRunner: Sendable {
    public static func listAll(from roll: any CameraRoll) async throws -> [RollItem] {
        var latest: [RollItem] = []
        for try await batch in roll.items() { latest = batch }
        return latest
    }

    public static func isCancellation(_ error: any Error) -> Bool {
        if Task.isCancelled || error is CancellationError { return true }
        let ns = error as NSError
        return (ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError)
            || (ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled)
            || (ns.domain == NSPOSIXErrorDomain && ns.code == Int(ECANCELED))
    }

    public static func prepare(
        source: ArrivalSourceKind, sourceKey: String,
        store: ArrivalDraftStore = .standard,
        history: any RollHistory = RollHistoryStore.standard,
        marks: any RollMarks = RollMarkStore.standard,
        limit: Int = ArrivalDraftPlanner.maximumPhotosPerDraft,
        sinceDate: Date? = nil, firstCardCutoff: CameraClock? = nil,
        ignoreGrowing: Bool = false, dryRun: Bool = false, now: Date = Date(),
        canOpenFile: @escaping @Sendable (URL) -> Bool = { _ in true },
        describeError: @escaping @Sendable (any Error) -> String = { $0.localizedDescription },
        wholeShoot: Bool = false, additional: [ArrivalInput] = [],
        makeRoll: @escaping @Sendable () async throws -> ArrivalRollScan,
        draftExists: @escaping @Sendable (UUID) async -> Bool,
        createDraft: @escaping @Sendable (ArrivalDraftRequest) async throws -> ArrivalCreatedDraft
    ) async throws -> ArrivalPrepareResult {
        if wholeShoot || !additional.isEmpty {
            let first = ArrivalInput(kind: source, key: sourceKey, since: sinceDate, scan: makeRoll)
            do {
                return try await prepareShoot([first] + additional, store: store, history: history, marks: marks,
                    limit: limit, cutoff: firstCardCutoff, ignoreGrowing: ignoreGrowing, dryRun: dryRun, now: now,
                    canOpenFile: canOpenFile, draftExists: draftExists, createDraft: createDraft)
            } catch {
                if !dryRun {
                    recordFailure(error, source: source, sourceKey: sourceKey, store: store, describeError: describeError, now: now)
                }
                throw error
            }
        }
        if dryRun {
            let scan = try await makeRoll(), items = try await listAll(from: scan.roll), snap = store.snapshot()
            let cardCutoff = (source == .card && !snap.seenCards.contains(sourceKey))
                ? (firstCardCutoff ?? ArrivalDraftPlanner.cutoffClock(before: now)) : nil
            let plan = await buildPlan(
                items: items, roll: scan.roll, snapshot: snap, history: history, marks: marks, limit: limit,
                sinceDate: sinceDate ?? snap.photoSince[sourceKey], firstCardCutoff: cardCutoff,
                cardEvictedThrough: source == .card ? snap.cardEvictedThrough[sourceKey] : nil,
                growingCount: scan.growingCount, ignoreGrowing: ignoreGrowing
            )
            return ArrivalPrepareResult(source: source, sourceKey: sourceKey, dryRun: true, created: false, plan: plan)
        }

        return try await store.withPrepareLock {
            let reconciled = try await store.reconcilePending(draftExists: draftExists, now: now)
            let scan: ArrivalRollScan, items: [RollItem]
            do {
                try Task.checkCancellation(); scan = try await makeRoll()
                try Task.checkCancellation(); items = try await listAll(from: scan.roll)
            } catch {
                recordFailure(error, source: source, sourceKey: sourceKey, store: store, describeError: describeError, now: now)
                throw error
            }

            let snap = store.snapshot()
            let isNewCard = source == .card && !snap.seenCards.contains(sourceKey)
            let plan = await buildPlan(
                items: items, roll: scan.roll, snapshot: snap, history: history, marks: marks, limit: limit,
                sinceDate: sinceDate ?? snap.photoSince[sourceKey],
                firstCardCutoff: isNewCard ? (firstCardCutoff ?? ArrivalDraftPlanner.cutoffClock(before: now)) : nil,
                cardEvictedThrough: source == .card ? snap.cardEvictedThrough[sourceKey] : nil,
                growingCount: scan.growingCount, ignoreGrowing: ignoreGrowing
            )

            guard !plan.chosen.isEmpty else {
                if isNewCard {
                    try store.markCardSeen(sourceKey, passedOver: plan.passedOver.map { ($0.id, $0.taken.milliseconds) }, now: now)
                }
                try? store.clearSourceFailure(sourceKey: sourceKey)
                return ArrivalPrepareResult(
                    source: source, sourceKey: sourceKey, dryRun: false, created: false, plan: plan, reconciledDraftIDs: reconciled
                )
            }

            let fetchedFiles: [URL]
            do {
                var urls: [URL] = []
                for item in plan.chosen {
                    try Task.checkCancellation()
                    var file = try await scan.roll.files(item, .best, progress: { _ in }).first
                    if let f = file, !canOpenFile(f) { file = try await scan.roll.files(item, .quick, progress: { _ in }).first }
                    guard let file, canOpenFile(file) else { throw CameraError.card("\(item.name) has no photo file Lutty can open.") }
                    urls.append(file)
                }
                fetchedFiles = urls
            } catch {
                recordFailure(error, source: source, sourceKey: sourceKey, store: store, describeError: describeError, now: now)
                throw error
            }

            try Task.checkCancellation()
            let allHandled = plan.chosen + plan.passedOver
            let fileKeysMap: [RollItem.ID: [String]]? = (scan.roll as? FolderArrivalRoll).flatMap { folderRoll in
                let pairs = allHandled.compactMap { item -> (RollItem.ID, [String])? in
                    let keys = folderRoll.contentFingerprints(for: item.id)
                    return keys.isEmpty ? nil : (item.id, keys)
                }
                return pairs.isEmpty ? nil : Dictionary(uniqueKeysWithValues: pairs)
            }
            let takenMsMap: [RollItem.ID: UInt64]? = source == .card
                ? Dictionary(uniqueKeysWithValues: allHandled.map { ($0.id, $0.taken.milliseconds) }) : nil

            let projectID = UUID()
            try store.beginPending(PendingArrivalDraft(
                projectID: projectID, source: source, sourceKey: sourceKey,
                itemIDs: plan.chosen.map(\.id), passedOverIDs: plan.passedOver.map(\.id),
                itemFileKeys: fileKeysMap, itemTakenMs: takenMsMap, startedAt: now
            ))

            let created: ArrivalCreatedDraft
            do {
                created = try await createDraft(ArrivalDraftRequest(
                    source: source, sourceKey: sourceKey, items: plan.chosen, files: fetchedFiles,
                    projectID: projectID, reason: plan.reason, skippedGrowingCount: plan.skippedGrowingCount, now: now
                ))
            } catch {
                if !(await draftExists(projectID)) { try? store.abortPending(projectID: projectID) }
                recordFailure(error, source: source, sourceKey: sourceKey, store: store, describeError: describeError, now: now)
                throw error
            }

            #if DEBUG
            if ProcessInfo.processInfo.environment["LUTTY_TEST_ARRIVAL_STOP_BEFORE_RECORD"] == "1" {
                throw ArrivalDraftError.simulatedStopAfterDraft(created.packageURL)
            }
            #endif

            try store.completePending(projectID: projectID, now: now)
            return ArrivalPrepareResult(
                source: source, sourceKey: sourceKey, dryRun: false, created: true,
                draft: created, plan: plan, reconciledDraftIDs: reconciled
            )
        }
    }

    static func buildPlan(
        items: [RollItem], roll: any CameraRoll, snapshot: ArrivalRecordSnapshot,
        history: any RollHistory, marks: any RollMarks, limit: Int,
        sinceDate: Date?, firstCardCutoff: CameraClock?, cardEvictedThrough: CameraClock?,
        growingCount: Int, ignoreGrowing: Bool, wholeShoot: Bool = false
    ) async -> ArrivalPlan {
        let savedMarks = await marks.all()
        let alreadySent = Set(items.map(\.id)).subtracting(await history.isNew(items))
        var handled = snapshot.handledIDs
        if let folderRoll = roll as? FolderArrivalRoll, !snapshot.handledFileKeys.isEmpty {
            let keys = snapshot.handledFileKeys
            for item in items where !handled.contains(item.id) {
                if folderRoll.contentFingerprints(for: item.id).contains(where: { keys.contains($0) }) {
                    handled.insert(item.id)
                }
            }
        }
        return ArrivalDraftPlanner.plan(
            items: items, marks: savedMarks, handled: handled, alreadySent: alreadySent,
            limit: limit, sinceDate: sinceDate, firstCardCutoff: firstCardCutoff,
            cardEvictedThrough: cardEvictedThrough, growingCount: growingCount, ignoreGrowing: ignoreGrowing, wholeShoot: wholeShoot
        )
    }

    private static func recordFailure(
        _ error: any Error, source: ArrivalSourceKind, sourceKey: String,
        store: ArrivalDraftStore, describeError: (any Error) -> String, now: Date
    ) {
        guard !isCancellation(error) else { return }
        _ = try? store.recordSourceFailure(source: source, sourceKey: sourceKey, reason: describeError(error), now: now)
    }
}
