@preconcurrency import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import LuttyCore
import LuttyFoundation
import os

/// A short queue from a producer on its own thread to the player. The producer waits while it is full.
final class UnifyLiveQueue<Item: Sendable>: Sendable {
    private struct State: Sendable {
        var items: [Item] = []
        var hasEnded = false
        var isClosed = false
        var waiter: CheckedContinuation<Void, Never>?
    }

    private let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) { self.capacity = capacity }

    var count: Int { state.withLock { $0.items.count } }
    /// Nothing more is coming, though items may still be waiting.
    var hasEnded: Bool { state.withLock { $0.hasEnded } }
    /// Nothing more is coming and nothing is waiting.
    var isFinished: Bool { state.withLock { $0.hasEnded && $0.items.isEmpty } }

    func append(_ item: Item) { state.withLock { if !$0.isClosed { $0.items.append(item) } } }

    func end() { state.withLock { $0.hasEnded = true } }

    /// The first item, if there is one and `condition` accepts it.
    func pop(if condition: (Item) -> Bool = { _ in true }) -> Item? {
        let (item, waiter) = state.withLockUnchecked { state -> (Item?, CheckedContinuation<Void, Never>?) in
            guard let first = state.items.first, condition(first) else { return (nil, nil) }
            state.items.removeFirst()
            defer { state.waiter = nil }
            return (first, state.waiter)
        }
        waiter?.resume()
        return item
    }

    /// Returns when there is room, or at once after the queue is closed or the task cancelled. One producer only.
    func waitForRoom(isolation: isolated (any Actor)? = #isolation) async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let isReady = state.withLock { state in
                    if state.isClosed || state.items.count < capacity { return true }
                    state.waiter = continuation
                    return false
                }
                if isReady { continuation.resume() }
            }
        } onCancel: {
            close()
        }
    }

    func close() {
        let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
            state.isClosed = true
            state.items = []
            defer { state.waiter = nil }
            return state.waiter
        }
        waiter?.resume()
    }
}

/// One pass over a live reel from a starting time. Pictures and sound come from the export's compositor and mixer,
/// each on its own thread. Sound is never dropped; pictures that would arrive too late are.
final class UnifyLiveRun: Sendable {
    struct Picture: Sendable {
        let sample: UncheckedBox<CMSampleBuffer>
        let time: Double
    }

    struct Sound: Sendable {
        let sample: UncheckedBox<CMSampleBuffer>
        let start: Double
        let end: Double
    }

    private struct State: Sendable {
        /// Reads the player's clock once this run is the one playing.
        var clock: (@Sendable () -> Double)?
        var rate = 1.0
        var failure: String?
        var drawn = 0
        var skipped = 0
        var tasks: [Task<Void, Never>] = []
    }

    let reel: UnifyLiveReel
    let start: Double
    let pictures = UnifyLiveQueue<Picture>(capacity: 12)
    let sounds = UnifyLiveQueue<Sound>(capacity: 24)
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(_ reel: UnifyLiveReel, from start: Double, rate: Double) {
        self.reel = reel
        let plan = reel.plan
        self.start = min(max(0, start), max(0, plan.duration - 1 / Double(plan.fps)))
        state.withLock { $0.rate = rate }
    }

    /// Enough is ready for playback to begin without stopping straight away.
    var isReady: Bool {
        (pictures.count >= 3 || pictures.hasEnded) && (sounds.count >= 6 || sounds.hasEnded)
    }

    var failure: String? { state.withLock { $0.failure } }

    /// Once this run plays, pictures its clock has already passed are skipped.
    func follow(_ clock: @escaping @Sendable () -> Double) { state.withLock { $0.clock = clock } }

    func setRate(_ rate: Double) { state.withLock { $0.rate = rate } }

    /// The pictures drawn and skipped since the last call.
    func takeCounts() -> (drawn: Int, skipped: Int) {
        state.withLock { state in
            defer { (state.drawn, state.skipped) = (0, 0) }
            return (state.drawn, state.skipped)
        }
    }

    func begin(photos: UnifyPhotoCache.Store, levels: UnifyLiveLevels) {
        let cache = UnifyPhotoCache(photos, for: reel)
        let tasks: [Task<Void, Never>] = [
            Task(priority: .userInitiated) {
                await self.reportingFailure {
                    try await self.makePictures(photos: cache, on: MediaReaderQueue("unify.live.pictures"))
                }
            },
            Task(priority: .userInitiated) {
                await self.reportingFailure {
                    try await self.makeSound(levels: levels, on: MediaReaderQueue("unify.live.sound"))
                }
            },
            // Work done early so that later shots are ready. The tasks above report anything that goes wrong.
            Task(priority: .utility) {
                let limit = UnifyPhotoCache.capacity(of: photos, for: self.reel.plan)
                try? await self.warmPhotos(cache, limit: limit, on: MediaReaderQueue("unify.live.photos"))
            },
            Task(priority: .utility) {
                for segment in self.reel.plan.segments where segment.playsAudio && segment.end > self.start {
                    if Task.isCancelled { return }
                    _ = try? await levels.gain(of: segment, in: self.reel)
                }
            },
        ]
        state.withLock { $0.tasks = tasks }
    }

    func cancel() {
        let tasks = state.withLock { state in
            defer { state.tasks = [] }
            return state.tasks
        }
        for task in tasks { task.cancel() }
        pictures.close()
        sounds.close()
    }

    private func reportingFailure(_ work: @Sendable () async throws -> Void) async {
        do {
            try await work()
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            state.withLock { if $0.failure == nil { $0.failure = FailureText.plainReason(for: error) } }
        }
    }

    // MARK: Pictures

    private func makePictures(photos: UnifyPhotoCache, on queue: isolated MediaReaderQueue) async throws {
        let compositor = UnifyCompositor(configuration: reel.configuration)
        compositor.photos = photos
        let plan = reel.plan
        let fps = Double(plan.fps)
        let pool = try Self.pool(width: plan.width, height: plan.height)
        var frame = Int(start * fps + 1e-6)
        /// How long a picture has taken lately, in seconds.
        var cost = 0.0
        while frame < plan.frameCount {
            await pictures.waitForRoom()
            try Task.checkCancellation()
            let (clock, rate) = state.withLock { ($0.clock, $0.rate) }
            if let clock {
                let next = Self.frameOnTime(from: frame, clock: clock() + cost * rate, fps: fps, frameCount: plan.frameCount)
                let late = next - frame
                if late > 0 {
                    state.withLock { $0.skipped += late }
                    frame = next
                    continue
                }
            }
            let began = ContinuousClock.now
            try await compositor.prepare(at: Double(frame) / fps, on: queue)
            try Task.checkCancellation()
            let sample = try autoreleasepool { try Self.picture(compositor, frame: frame, from: pool) }
            pictures.append(Picture(sample: UncheckedBox(sample), time: Double(frame) / fps))
            state.withLock { $0.drawn += 1 }
            let spent = (ContinuousClock.now - began) / Duration.seconds(1)
            cost += (spent - cost) * 0.3
            frame = Self.frame(after: frame, rate: rate, frameCount: plan.frameCount)
        }
        pictures.end()
    }

    /// `frame`, or the first later one a picture finished at `clock` can still be on time for. The last picture is
    /// never skipped, however far behind drawing is: playback stops on it.
    static func frameOnTime(from frame: Int, clock: Double, fps: Double, frameCount: Int) -> Int {
        max(frame, min(frameCount - 1, Int((clock * fps).rounded(.up))))
    }

    /// Faster playback shows every second or third frame rather than more than the screen can, and still ends on the
    /// last one. `frameCount` after that.
    static func frame(after frame: Int, rate: Double, frameCount: Int) -> Int {
        guard frame < frameCount - 1 else { return frameCount }
        return min(frameCount - 1, frame + max(1, Int(rate)))
    }

    private func warmPhotos(_ photos: UnifyPhotoCache, limit: Int, on queue: isolated MediaReaderQueue) async throws {
        let compositor = UnifyCompositor(configuration: reel.configuration)
        compositor.photos = photos
        let upcoming = reel.plan.segments.filter { $0.kind == .photo && $0.start > start }
        for (index, segment) in upcoming.enumerated() {
            // More photos than fit are graded as they come near.
            while index >= limit, segment.start > (state.withLock { $0.clock }?() ?? start) + 20 {
                try await Task.sleep(for: .seconds(1))
            }
            try Task.checkCancellation()
            try await compositor.warmPhoto(segment, on: queue)
        }
    }

    static func pool(width: Int, height: Int) throws -> CVPixelBufferPool {
        var pool: CVPixelBufferPool?
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool) == kCVReturnSuccess, let pool else {
            throw LuttyError.message("Could not set up the preview.")
        }
        return pool
    }

    /// The frame the export's writer would encode, before compression. Call the compositor's `prepare(at:on:)` first.
    static func picture(_ compositor: UnifyCompositor, frame: Int, from pool: CVPixelBufferPool) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else {
            throw LuttyError.message("Could not allocate a video frame.")
        }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        let fps = compositor.plan.fps
        let image = ExportDither.apply8Bit(try compositor.image(at: Double(frame) / Double(fps)), in: GradeEngine.rec709,
                                           seed: frame)
        compositor.engine.context.render(image, to: buffer, bounds: compositor.canvas, colorSpace: GradeEngine.rec709)
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format)
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(fps)),
                                        presentationTimeStamp: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps)),
                                        decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard let format, CMSampleBufferCreateReadyWithImageBuffer(
            allocator: nil, imageBuffer: buffer, formatDescription: format, sampleTiming: &timing,
            sampleBufferOut: &sample) == noErr, let sample else {
            throw LuttyError.message("Could not prepare a video frame.")
        }
        return sample
    }

    // MARK: Sound

    /// A reel without sound plays silence, so its clock runs the same way.
    private func makeSound(levels: UnifyLiveLevels, on queue: isolated MediaReaderQueue) async throws {
        let configuration = reel.configuration
        let mixer = try await UnifyAudioMixer(live: configuration.sources, plan: configuration.plan,
                                              options: configuration.options, from: start, isolation: queue)
        let format = try UnifyWriter.pcmFormat()
        let first = Int(start * UnifyAudioMixer.rate)
        while true {
            await sounds.waitForRoom()
            try Task.checkCancellation()
            for segment in mixer.unopenedVoices(before: mixer.position + UnifyAudioMixer.chunkFrames) {
                guard let item = segment.item else { continue }
                let source = configuration.sources[item]
                let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
                let gain = clip.audio.isEmpty ? 1 : try await levels.gain(of: segment, in: reel)
                mixer.openVoice(segment, clip: clip.audio.isEmpty ? nil : clip, gain: gain)
            }
            let position = mixer.position
            guard let samples = try autoreleasepool(invoking: { try mixer.next() }) else { break }
            let end = position + samples.count / 2
            // Before the start, the mixer is only settling.
            guard end > first else { continue }
            let sample = try UnifyWriter.sampleBuffer(samples, at: position, format: format)
            sounds.append(Sound(sample: UncheckedBox(sample), start: Double(position) / UnifyAudioMixer.rate,
                                end: Double(end) / UnifyAudioMixer.rate))
        }
        sounds.end()
    }
}
