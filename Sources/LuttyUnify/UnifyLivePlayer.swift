@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation

/// Plays a reel from its source shots while the export's own renderer draws it.
///
/// Sound sets the pace. When drawing can't keep up, pictures are skipped and `skipsFrames` says so; the clock waits
/// only when sound itself isn't ready. A changed reel is prepared while the old one keeps playing.
@MainActor
public final class UnifyLivePlayer {
    public enum Phase: Equatable, Sendable {
        /// Nothing is playing. A run may be prepared, ready for Play.
        case idle
        /// Waiting for the first pictures, or for sound.
        case preparing
        case playing
        case paused
    }

    /// Shows the pictures. Keep it in one view at a time.
    public let layer = AVSampleBufferDisplayLayer()
    public private(set) var phase = Phase.idle {
        didSet { if phase != oldValue { onChange?() } }
    }
    /// Drawing has been slower than playback for the last couple of seconds.
    public private(set) var skipsFrames = false {
        didSet { if skipsFrames != oldValue { onChange?() } }
    }
    /// Told when `phase` or `skipsFrames` changes.
    public var onChange: (() -> Void)?
    /// Told the time about 15 times a second while playing.
    public var onTime: ((Double) -> Void)?
    /// A run has begun and its first picture is on `layer`.
    public var onStart: (() -> Void)?
    /// The reel played to its end and stopped.
    public var onEnd: (() -> Void)?
    /// Playback stopped because something couldn't be read or drawn.
    public var onFailure: ((String) -> Void)?
    /// Start again at the end instead of stopping.
    public var loops = false
    public var rate = 1.0 {
        didSet {
            guard rate != oldValue else { return }
            current?.setRate(rate)
            next?.setRate(rate)
            if phase == .playing { synchronizer.rate = Float(rate) }
        }
    }

    private let synchronizer = AVSampleBufferRenderSynchronizer()
    private let sound = AVSampleBufferAudioRenderer()
    private let photos = UnifyPhotoCache.Store()
    private let levels = UnifyLiveLevels()
    private var current: UnifyLiveRun?
    /// The run that takes over once it is ready: a changed reel, or the start again when looping.
    private var next: UnifyLiveRun?
    private var nextWaitsForEnd = false
    /// `current`'s clock has been set, so its pictures and sound are on their way to the renderers.
    private var hasBegun = false
    private var wantsToPlay = false
    /// The end of the last sound handed to the renderer.
    private var soundEnd = 0.0
    private var feeder: Task<Void, Never>?
    private var ticks = 0
    private var slowSeconds = 0
    /// Ticks spent at the end waiting for the last picture, one second at most.
    private var endWait = 0
    private var flushObserver: UncheckedBox<any NSObjectProtocol>?

    private static let interval = Duration.milliseconds(20)

    public init() {
        layer.videoGravity = .resizeAspect
        sound.audioTimePitchAlgorithm = .timeDomain
        synchronizer.delaysRateChangeUntilHasSufficientMediaData = false
        synchronizer.addRenderer(layer.sampleBufferRenderer)
        synchronizer.addRenderer(sound)
        // Changing the output device can drop sound that was already queued, so render it again from here.
        let observer = NotificationCenter.default.addObserver(
            forName: .AVSampleBufferAudioRendererWasFlushedAutomatically, object: sound, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restart() }
        }
        flushObserver = UncheckedBox(observer)
    }

    deinit {
        feeder?.cancel()
        current?.cancel()
        next?.cancel()
        if let flushObserver { NotificationCenter.default.removeObserver(flushObserver.value) }
    }

    /// The reel now on `layer`, or prepared for it.
    public var reel: UnifyLiveReel? { current?.reel }

    /// Seconds into `reel`.
    public var time: Double {
        guard let current else { return 0 }
        guard hasBegun else { return current.start }
        let seconds = synchronizer.currentTime().seconds
        return seconds.isFinite ? min(max(0, seconds), current.reel.plan.duration) : current.start
    }

    /// Playing, or about to.
    public var isActive: Bool { wantsToPlay }

    /// A changed reel, or another place in this one, is about to take over.
    public var isChanging: Bool { next != nil && !nextWaitsForEnd }

    // MARK: Control

    /// Get the first pictures and sound ready without playing, so Play starts at once.
    public func prepare(_ reel: UnifyLiveReel, at seconds: Double) {
        guard !wantsToPlay, !isPrepared(reel, at: seconds) else { return }
        replaceCurrent(with: reel, from: seconds)
        phase = .idle
    }

    /// Play `reel` from `seconds`. If something is playing, it carries on until this is ready.
    public func play(_ reel: UnifyLiveReel, from seconds: Double) {
        if wantsToPlay, hasBegun {
            next?.cancel()
            let run = UnifyLiveRun(reel, from: seconds, rate: rate)
            run.begin(photos: photos, levels: levels)
            next = run
            nextWaitsForEnd = false
        } else {
            if !isPrepared(reel, at: seconds) { replaceCurrent(with: reel, from: seconds) }
            wantsToPlay = true
            phase = .preparing
        }
        feed()
    }

    /// Carry on from where `pause()` stopped.
    public func resume() {
        guard let current, !wantsToPlay else { return }
        wantsToPlay = true
        if hasBegun, holdsEnoughSound(current) {
            synchronizer.rate = Float(rate)
            phase = .playing
        } else {
            phase = .preparing
        }
        feed()
    }

    public func pause() {
        next?.cancel()
        next = nil
        guard wantsToPlay else { return }
        wantsToPlay = false
        synchronizer.rate = 0
        phase = hasBegun ? .paused : .idle
    }

    /// Stop, forget the reel and clear the picture.
    public func stop() {
        wantsToPlay = false
        next?.cancel()
        next = nil
        current?.cancel()
        current = nil
        hasBegun = false
        feeder?.cancel()
        feeder = nil
        synchronizer.rate = 0
        sound.flush()
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        slowSeconds = 0
        skipsFrames = false
        phase = .idle
    }

    /// Drop the photos graded for this reel, when it is closed.
    public func removeCachedPhotos() { photos.removeAll() }

    private func isPrepared(_ reel: UnifyLiveReel, at seconds: Double) -> Bool {
        guard let current, current.failure == nil, current.reel.id == reel.id else { return false }
        // A run that hasn't begun starts exactly where it was asked to; one that has can only carry on.
        return !hasBegun && abs(current.start - seconds) < 0.5 / Double(reel.plan.fps)
    }

    private func replaceCurrent(with reel: UnifyLiveReel, from seconds: Double) {
        next?.cancel()
        next = nil
        current?.cancel()
        hasBegun = false
        synchronizer.rate = 0
        let run = UnifyLiveRun(reel, from: seconds, rate: rate)
        run.begin(photos: photos, levels: levels)
        current = run
    }

    private func restart() {
        guard let current, hasBegun else { return }
        if wantsToPlay {
            // A changed reel, or another place, that was about to take over still does.
            let pending = isChanging ? next.map { ($0.reel, $0.start) } : nil
            let (reel, start) = Self.restartPoint(playing: (current.reel, time), changingTo: pending)
            play(reel, from: start)
        } else {
            prepare(current.reel, at: time)
        }
    }

    /// What to play again when the sound output changes: what was about to take over, or else what is playing.
    nonisolated static func restartPoint<Reel>(playing: (Reel, Double), changingTo pending: (Reel, Double)?) -> (Reel, Double) {
        pending ?? playing
    }

    // MARK: Feeding the renderers

    private func feed() {
        guard feeder == nil else { return }
        feeder = Task { [weak self] in
            while !Task.isCancelled {
                guard self?.tick() == true else { break }
                try? await Task.sleep(for: Self.interval)
            }
            if !Task.isCancelled { self?.feeder = nil }
        }
    }

    /// Move what is ready to the renderers. False once there is nothing to do until the next command.
    private func tick() -> Bool {
        if let failure = next?.failure ?? current?.failure ?? rendererFailure {
            guard wantsToPlay else { return false }
            stop()
            onFailure?(failure)
            return false
        }
        guard wantsToPlay, let playing = current else { return false }
        if let next, !nextWaitsForEnd, next.isReady {
            switchTo(next)
            return true
        }
        guard hasBegun else {
            if playing.isReady { begin(playing) }
            return true
        }
        enqueue(playing)
        let now = time
        let duration = playing.reel.plan.duration
        if now >= duration - 0.001 {
            // On a busy Mac the last picture can still be on its way. Give it a moment, so playback ends on it.
            if next == nil, !playing.pictures.isFinished, endWait < 50 {
                synchronizer.rate = 0
                endWait += 1
                return true
            }
            return reachEnd(playing)
        }
        if loops, next == nil, duration - now < 1.5 * rate {
            let run = UnifyLiveRun(playing.reel, from: 0, rate: rate)
            run.begin(photos: photos, levels: levels)
            next = run
            nextWaitsForEnd = true
        }
        if phase == .playing, !playing.sounds.hasEnded, soundEnd < now + 0.06 * rate {
            // Hold rather than leave a hole in the sound.
            synchronizer.rate = 0
            phase = .preparing
        } else if phase == .preparing, holdsEnoughSound(playing) {
            synchronizer.rate = Float(rate)
            phase = .playing
        }
        ticks += 1
        if ticks.isMultiple(of: 3) { onTime?(now) }
        if ticks.isMultiple(of: 50) { notePace(of: playing) }
        return true
    }

    private var rendererFailure: String? {
        let picture = layer.sampleBufferRenderer
        guard picture.status == .failed || sound.status == .failed else { return nil }
        return (picture.error ?? sound.error).map { FailureText.plainReason(for: $0) } ?? "The preview stopped."
    }

    private func holdsEnoughSound(_ run: UnifyLiveRun) -> Bool {
        run.sounds.hasEnded || !sound.isReadyForMoreMediaData || soundEnd >= time + 0.4 * max(1, rate)
    }

    private func begin(_ run: UnifyLiveRun) {
        let picture = layer.sampleBufferRenderer
        let start = CMTime(seconds: run.start, preferredTimescale: 48_000)
        synchronizer.setRate(0, time: start)
        sound.flush()
        // The last picture stays until the first new one replaces it.
        picture.flush()
        hasBegun = true
        soundEnd = run.start
        ticks = 0
        endWait = 0
        enqueue(run)
        run.follow { [synchronizer, start = run.start] in
            let seconds = synchronizer.currentTime().seconds
            return seconds.isFinite ? seconds : start
        }
        _ = run.takeCounts()
        synchronizer.setRate(Float(rate), time: start)
        phase = .playing
        onStart?()
    }

    private func switchTo(_ run: UnifyLiveRun) {
        current?.cancel()
        current = run
        next = nil
        nextWaitsForEnd = false
        begin(run)
    }

    private func enqueue(_ run: UnifyLiveRun) {
        let picture = layer.sampleBufferRenderer
        if picture.requiresFlushToResumeDecoding { picture.flush() }
        let pictureLimit = time + 0.6 * max(1, rate)
        while picture.isReadyForMoreMediaData, let next = run.pictures.pop(if: { $0.time <= pictureLimit }) {
            picture.enqueue(next.sample.value)
        }
        let soundLimit = time + 2 * max(1, rate)
        while sound.isReadyForMoreMediaData, let next = run.sounds.pop(if: { $0.start <= soundLimit }) {
            sound.enqueue(next.sample.value)
            soundEnd = next.end
        }
    }

    private func reachEnd(_ run: UnifyLiveRun) -> Bool {
        if loops, let next, nextWaitsForEnd {
            if next.isReady {
                switchTo(next)
            } else {
                synchronizer.rate = 0
                nextWaitsForEnd = false
                phase = .preparing
            }
            return true
        }
        if next != nil, !nextWaitsForEnd {
            // A changed reel is on its way. Wait for it on the last picture.
            synchronizer.rate = 0
            phase = .preparing
            return true
        }
        pause()
        onEnd?()
        // The listener may have started something else.
        return wantsToPlay
    }

    /// Once a second: two slow seconds in a row are worth mentioning, and two good ones end it.
    private func notePace(of run: UnifyLiveRun) {
        let counts = run.takeCounts()
        let isSlow = counts.skipped * 6 > counts.drawn + counts.skipped
        slowSeconds = isSlow ? min(2, slowSeconds + 1) : max(0, slowSeconds - 1)
        if slowSeconds == 2 { skipsFrames = true } else if slowSeconds == 0 { skipsFrames = false }
    }
}
