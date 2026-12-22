import Foundation

public struct CaptureOptions: Sendable {
    /// Which files to copy from the card. When a shot lacks the wanted kind, the other is copied instead, so a
    /// shot never goes missing because of a format setting.
    public enum Originals: String, CaseIterable, Sendable { case none, raw, jpeg, all }

    public var folder: URL?
    public var originals: Originals
    public var includesClips: Bool

    public init(folder: URL?, originals: Originals = .all, includesClips: Bool = false) {
        self.folder = folder
        self.originals = originals
        self.includesClips = includesClips
    }

    func wanted(_ files: [CardFile], of content: CardContent) -> [CardFile] {
        guard folder != nil, originals != .none else { return [] }
        if content.kind != .still { return includesClips ? files : [] }
        func isWanted(_ file: CardFile) -> Bool {
            switch originals {
            case .raw: file.kind == .raw
            case .jpeg: file.kind == .jpeg || file.kind == .heif
            case .all: true
            case .none: false
            }
        }
        return content.files.contains(where: isWanted) ? files.filter(isWanted) : files
    }
}

public enum CaptureEvent: Sendable {
    /// A 2 megapixel JPEG, moments after the shutter.
    case proof(CapturedShot, jpeg: Data)
    /// The shot is on the card, with its files, rating and dimensions.
    case listed(CapturedShot)
    /// A full file has been copied and checked.
    case original(CapturedShot, CardFile, PulledFile)
    case failed(CapturedShot, file: String, CameraError)
}

public struct CaptureSummary: Equatable, Sendable {
    public var shots: [CapturedShot]
    public var originals: Int
    public var failures: Int
    /// Shots that sent a proof but never appeared on the card.
    public var missing: [String]
}

struct CaptureState {
    struct Job {
        var shot: CapturedShot
        var content: CardContent
        var file: CardFile
    }

    var options: CaptureOptions
    var continuation: AsyncStream<CaptureEvent>.Continuation
    var ledger = ShotLedger()
    /// Listing starts here. It moves forward with a margin, so late entries still appear.
    var floor: CameraClock
    /// Clips are dated by their start, so the floor waits until a running clip has been listed.
    var clipFloor: CameraClock?
    var jobs: [Job] = []
    var proofs: Task<Void, Never>?
    var listing: Task<Void, Never>?
    var listAgain = false
    var pulling: Task<Void, Never>?
    var originals = 0
    var failures = 0
    /// Shutter events seen. The body sends one per frame, so this catches a shot that nothing else reports.
    var fired = 0

    var isIdle: Bool { proofs == nil && listing == nil && pulling == nil && jobs.isEmpty }
}

extension CameraSession {
    private static let floorMargin: UInt64 = 120_000

    // MARK: Start and finish

    /// Delivers every shot from now on, from Lutty's shutter or the camera's own button: first a proof, then
    /// its card entry, then the full files, copied in the background while live view keeps running.
    /// One capture runs at a time.
    public func startCapture(_ options: CaptureOptions) async throws -> AsyncStream<CaptureEvent> {
        try await exclusively {
            guard capture == nil else { throw CameraError.unsupported("A capture is already running.") }
            // Small transfers make the camera send a proof in 0.2 s. Movie mode has no such setting.
            if properties[PropertyCode.transferSize]?.isWritable == true { try await write(PropertyCode.transferSize, 2) }
            try await discardPendingImages()
            let recorded = raw(PropertyCode.recordingState) == 1 ? (raw(PropertyCode.recordedSeconds) ?? 0) * 1000 : 0
            let listTime = raw(PropertyCode.cardListTime) ?? 0
            let floor = CameraClock(milliseconds: listTime - min(listTime, Self.floorMargin + recorded))
            let existing = try await contents(since: floor, usesUTC: true)
            // Unbounded on purpose: a dropped event would be a lost shot.
            let (stream, continuation) = AsyncStream<CaptureEvent>.makeStream()
            var state = CaptureState(options: options, continuation: continuation, floor: floor)
            state.ledger.ignore(existing)
            if recorded > 0 { state.clipFloor = floor }
            // Whoever gave up meanwhile has already called `stopCapture()`, so nobody would end this one.
            try Task.checkCancellation()
            capture = state
            return stream
        }
    }

    /// Waits until every shot so far has its proof, its card entry and its files, then ends the capture.
    public func finishCapture() async throws -> CaptureSummary {
        var quietSince: ContinuousClock.Instant?
        collectNewContents()
        var lastProgress = clock.now
        var progress = (-1, -1)
        while let state = capture {
            if case .failed(let error) = connection {
                endCapture()
                throw error
            }
            try await Task.sleep(for: .milliseconds(20))
            let now = (state.ledger.shots.count, state.originals + state.failures)
            if now != progress || state.pulling != nil || lane == nil { (progress, lastProgress) = (now, clock.now) }
            let awaitsClip = state.clipFloor != nil && state.options.includesClips
            let isWaiting = !state.isIdle || lane == nil || awaitsClip || (raw(PropertyCode.pendingImages) ?? 0) != 0
                || raw(PropertyCode.cardWriting) == 2 || state.ledger.incomplete(expecting: filesPerStill)
                || state.ledger.stills < state.fired
            guard !isWaiting else {
                quietSince = nil
                if clock.now - lastProgress > timing.cardWrite { break }
                continue
            }
            let since = quietSince ?? clock.now
            quietSince = since
            guard clock.now - since > timing.retry * 3 else { continue }
            // One last look, because the camera may list a shot after it reports itself idle.
            try await refresh()
            await listNewContents()
            if let last = capture, last.isIdle, last.ledger.shots.count == now.0, !pendingImageIsReady { break }
            quietSince = nil
        }
        guard let state = capture else { throw CameraError.closed }
        endCapture()
        return CaptureSummary(shots: state.ledger.shots, originals: state.originals, failures: state.failures,
                              missing: state.ledger.awaitingFiles.map(\.name))
    }

    /// Ends the capture at once. Files still being copied are abandoned. They remain on the card.
    public func stopCapture() { endCapture() }

    func endCapture() {
        guard let state = capture else { return }
        capture = nil
        [state.proofs, state.listing, state.pulling].forEach { $0?.cancel() }
        state.continuation.finish()
    }

    /// Picks up after a reconnect: shots taken while unplugged are on the card and are listed now.
    func resumeCapture() {
        guard capture != nil else { return }
        if pendingImageIsReady { collectProofs() }
        collectNewContents()
        pullOriginals()
    }

    func captureSawRecordingStart() {
        guard let state = capture, state.clipFloor == nil else { return }
        capture?.clipFloor = state.floor
    }

    private var filesPerStill: Int {
        [2, 4].contains(raw(CameraSetting.fileFormat.code) ?? 0) ? 2 : 1
    }

    // MARK: Proofs

    /// Bit 15 says an image may be fetched. The low bits count images still coming. Reading the handle before
    /// bit 15 is set has hung other Sony bodies.
    var pendingImageIsReady: Bool { (raw(PropertyCode.pendingImages) ?? 0) & 0x8000 != 0 }

    func collectProofs() {
        guard capture != nil, capture?.proofs == nil else { return }
        capture?.proofs = Task {
            await fetchProofs()
            capture?.proofs = nil
            collectNewContents()
            if capture != nil, lane != nil, pendingImageIsReady, !Task.isCancelled { collectProofs() }
        }
    }

    private func fetchProofs() async {
        var failures = 0
        while capture != nil, lane != nil, !Task.isCancelled, pendingImageIsReady {
            do {
                let (info, image) = try await fetchPendingImage()
                failures = 0
                if let shot = capture?.ledger.addProof(named: info.name) {
                    capture?.continuation.yield(.proof(shot, jpeg: image))
                }
                try await refresh()
            } catch {
                failures += 1
                // The full file still comes from the card, so a stubborn proof is given up, not chased.
                guard failures < 6 else { return }
                try? await Task.sleep(for: timing.retry)
                try? await refresh()
            }
        }
    }

    private func fetchPendingImage() async throws -> (PendingImageInfo, Data) {
        let info = try PendingImageInfo(try await require(.objectInfo, [CameraObject.pendingImage], step: "a new photo").data)
        let image = try await require(.object, [CameraObject.pendingImage], step: "a new photo",
                                      priority: info.size > 1 << 20 ? .bulk : .control).data
        guard image.count == info.size else {
            throw CameraError.badReply("A proof has \(image.count) of \(info.size) bytes.")
        }
        return (info, image)
    }

    /// Clears images left over from before this capture, so they are not mistaken for new shots.
    func discardPendingImages() async throws {
        for _ in 0..<50 where pendingImageIsReady {
            _ = try await fetchPendingImage()
            try await refresh()
        }
    }

    // MARK: Card entries

    func collectNewContents() {
        guard capture != nil else { return }
        capture?.listAgain = true
        guard capture?.listing == nil else { return }
        capture?.listing = Task {
            while capture?.listAgain == true, lane != nil, !Task.isCancelled {
                // The camera stalls the whole link when it lists while it writes, so a burst's proofs go first.
                _ = try? await wait(timing.cardPause) { raw(PropertyCode.pendingImages) ?? 0 == 0 }
                capture?.listAgain = false
                await listNewContents()
                // The card entry trails the proof, and a RAW+JPEG shot can gain its second file later.
                if capture?.ledger.incomplete(expecting: filesPerStill) == true, raw(PropertyCode.cardWriting) == 2 {
                    try? await Task.sleep(for: timing.retry * 2)
                    capture?.listAgain = true
                }
            }
            capture?.listing = nil
        }
    }

    private func listNewContents() async {
        guard let state = capture, let contents = try? await contents(since: state.floor, usesUTC: true),
              let options = capture?.options else { return }
        if let clip = capture?.clipFloor,
           contents.contains(where: { $0.kind == .clip && $0.createdUTC >= clip && capture?.ledger.isNew($0) == true }) {
            capture?.clipFloor = nil
        }
        for (shot, files) in capture?.ledger.add(contents) ?? [] {
            capture?.continuation.yield(.listed(shot))
            guard let content = shot.content else { continue }
            capture?.jobs += options.wanted(files, of: content).map { .init(shot: shot, content: content, file: $0) }
        }
        if capture?.clipFloor == nil, raw(PropertyCode.recordingState) != 1, let latest = contents.map(\.createdUTC).max() {
            let candidate = CameraClock(milliseconds: latest.milliseconds - min(latest.milliseconds, Self.floorMargin))
            capture?.floor = max(state.floor, candidate)
        }
        pullOriginals()
    }

    // MARK: Originals

    private func pullOriginals() {
        guard let state = capture, state.pulling == nil, !state.jobs.isEmpty, let folder = state.options.folder else { return }
        capture?.pulling = Task {
            while let job = capture?.jobs.first, !Task.isCancelled {
                do {
                    // Reading a file while the card is being written holds up live view and proofs by half a
                    // second a time. The wait is limited, so steady shooting cannot stop copies for ever.
                    _ = try await wait(timing.cardPause) {
                        raw(PropertyCode.cardWriting) != 2 && raw(PropertyCode.pendingImages) ?? 0 == 0
                    }
                    let pulled = try await pull(job.file, of: job.content, into: folder)
                    guard capture != nil else { break }
                    capture?.originals += 1
                    capture?.continuation.yield(.original(job.shot, job.file, pulled))
                } catch CameraError.disconnected, CameraError.timedOut, CameraError.closed {
                    // The job stays queued. A reconnect resumes it from the bytes already on disk.
                    break
                } catch is CancellationError {
                    break
                } catch {
                    capture?.failures += 1
                    capture?.continuation.yield(.failed(job.shot, file: job.file.name,
                                                        error as? CameraError ?? .card(error.localizedDescription)))
                }
                capture?.jobs.removeFirst()
            }
            capture?.pulling = nil
        }
    }
}
