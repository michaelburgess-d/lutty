import AVFoundation
import Foundation
import os

// Preview rendering ahead of the player.
//
// An `MTAudioProcessingTap` sees one slice per callback and nothing after it. A request for more
// frames than the callback asked for is either capped at the slice or, on a post-effects tap that
// converts the rate, fails with kAudioUnitErr_TooManyFramesToProcess and returns no audio; a second
// request in the same callback returns the same slice again. A chain with look-ahead therefore
// cannot produce aligned output from the tap's own input. Preview instead runs the export renderer
// on a separate reader of the same asset, on its own thread, a bounded distance ahead of the
// player, and the tap copies the processed frames of each slice's exact timeline interval.

/// Interleaved Float32 source audio for the preview renderer.
package protocol AudioPreviewFeed: AnyObject {
    /// Starts reading at timeline frame `frame`. Called on the renderer's thread.
    func start(at frame: Int64) throws -> AudioPreviewFeedReader
}

package protocol AudioPreviewFeedReader: AnyObject {
    /// Hands the next decoded buffer and its first timeline frame to `body`. False at a clean end.
    func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool
    /// Releases state that belongs to the renderer's thread after its last read.
    func prepareToRetire()
    /// Stops reading. Called once, on another thread, after the renderer's last read.
    func cancel()
}

package extension AudioPreviewFeedReader {
    func prepareToRetire() {}
}

/// Processed output: interleaved frames, the timeline frame of the first, and the meter reading of
/// the block that produced them, if any.
package typealias AudioPreviewSink = (UnsafeBufferPointer<Float>, Int64, AudioMeterReading?) throws -> Void

/// The audio chain the preview renderer runs: the export renderer in Lutty.
package protocol AudioPreviewChain: AnyObject {
    var channels: Int { get }
    var latencyFrames: Int { get }
    /// Clears the chain and its latency accounting for a new run.
    func restart()
    /// Applies parameter changes. Called on the renderer's thread before each buffer.
    func refreshParameters()
    func render(_ samples: UnsafeBufferPointer<Float>, at start: Int64, into sink: AudioPreviewSink) throws
    /// Drains the chain's delayed tail after a clean end of the source.
    func finish(into sink: AudioPreviewSink) throws
}

/// Renders processed audio a bounded distance ahead of the tap into a ring of timeline frames.
///
/// The tap is the only consumer and calls `read` on the real-time thread; it never blocks there,
/// takes the ring lock only with a try-lock, and allocates nothing. A slice the ring cannot supply
/// is reported as missing so the tap can play its own source for those frames. Every run starts at
/// a timeline frame the tap requests: the first slice after a start or seek, or a slice outside the
/// current run. Runs are numbered, and frames from an older run are never served.
package final class AudioPreviewRenderer: @unchecked Sendable {
    private struct MeterEntry {
        var frame: Int64 = 0
        var reading = AudioMeterReading()
    }

    private struct State {
        /// Run the tap asked for, and its first frame.
        var requested: UInt64 = 0
        var requestedFrame: Int64 = 0
        /// Run the ring holds.
        var active: UInt64 = 0
        var origin: Int64 = 0
        /// One past the last frame written.
        var end: Int64 = 0
        /// The source ended in this run: frames from `end` on are silence.
        var ended = false
        /// Whether this run failed; the tap plays its own source.
        var failed = false
        /// First frame of the slice the tap read last.
        var readPosition: Int64 = 0
        var stopped = false
        var meters: [MeterEntry]
        var meterHead = 0
        var meterCount = 0
    }

    /// Producer/ring state box separated from `AudioPreviewRenderer` so the background `Thread`
    /// never retains `AudioPreviewRenderer`. If the owner drops `AudioPreviewRenderer` without
    /// calling `stop()`, `AudioPreviewRenderer.deinit` signals `core.stop()`, waking the producer
    /// thread so it exits cleanly before `Core.deinit` frees `ring`.
    private final class Core: @unchecked Sendable {
        let channels: Int
        let capacity: Int
        let lead: Int
        let ring: UnsafeMutablePointer<Float>
        let state: OSAllocatedUnfairLock<State>
        let wake = DispatchSemaphore(value: 0)
        let readyCondition = NSCondition()
        let issueLock = OSAllocatedUnfairLock<String?>(initialState: nil)
        let statsLock = OSAllocatedUnfairLock(initialState: Stats())

        init(channels: Int, capacity: Int, lead: Int) {
            self.channels = channels
            self.capacity = capacity
            self.lead = lead
            ring = .allocate(capacity: capacity * channels)
            ring.initialize(repeating: 0, count: capacity * channels)
            state = OSAllocatedUnfairLock(initialState: State(meters: Array(repeating: MeterEntry(),
                                                                             count: AudioPreviewRenderer.meterCapacity)))
        }

        deinit {
            ring.deinitialize(count: capacity * channels)
            ring.deallocate()
        }

        func signalReady() {
            readyCondition.lock()
            readyCondition.broadcast()
            readyCondition.unlock()
        }

        func stop() {
            state.withLock { $0.stopped = true }
            wake.signal()
            signalReady()
        }

        func waitUntilReady(frames: Int, stallLimit: Double) -> Bool {
            let requiredFrames = Int64(frames)
            var deadline = Date(timeIntervalSinceNow: max(0, stallLimit))
            var progress: (run: UInt64, end: Int64)?
            var timedOut = false
            readyCondition.lock()
            defer { readyCondition.unlock() }
            while true {
                let check = state.withLock { state -> (ready: Bool, stopped: Bool, run: UInt64, end: Int64) in
                    let ready = state.active == state.requested
                        && (state.ended || state.failed || state.end - state.origin >= requiredFrames)
                    return (ready, state.stopped, state.active, state.end)
                }
                if check.ready { return true }
                if check.stopped { return false }
                if let progress, progress == (check.run, check.end) {
                    if timedOut { return false }
                } else {
                    progress = (check.run, check.end)
                    deadline = Date(timeIntervalSinceNow: max(0, stallLimit))
                }
                timedOut = !readyCondition.wait(until: deadline)
            }
        }

        func waitForProgress(until deadline: Date, afterEnd targetEnd: Int64) -> Bool {
            readyCondition.lock()
            defer { readyCondition.unlock() }
            let check = state.withLock { state -> (changed: Bool, stopped: Bool) in
                let changed = state.active == state.requested
                    && (state.ended || state.failed || state.end > targetEnd)
                return (changed, state.stopped)
            }
            if check.changed { return true }
            if check.stopped { return false }
            return readyCondition.wait(until: deadline)
        }

        func produce(feed: AudioPreviewFeed, chain: AudioPreviewChain) {
            var reader: AudioPreviewFeedReader?
            var generation: UInt64 = 0
            var requestTime = 0.0
            var firstReady = true
            // Processed frames not yet in the ring, interleaved, starting at `pendingStart`.
            var pending: [Float] = []
            var pendingRead = 0
            var pendingStart: Int64 = 0
            var sourceDone = false
            let channels = self.channels

            func pendingFrames() -> Int { (pending.count / channels) - pendingRead }

            while true {
                let snapshot = state.withLock { state in
                    (stopped: state.stopped, requested: state.requested, frame: state.requestedFrame,
                     end: state.end, read: max(state.readPosition, state.origin), ended: state.ended)
                }
                if snapshot.stopped { break }

                if snapshot.requested != generation {
                    AudioPreviewRenderer.retire(reader)
                    reader = nil
                    pending.removeAll(keepingCapacity: true)
                    pendingRead = 0
                    pendingStart = snapshot.frame
                    sourceDone = false
                    generation = snapshot.requested
                    requestTime = CACurrentMediaTime()
                    firstReady = false
                    chain.restart()
                    var failed = false
                    do {
                        reader = try feed.start(at: snapshot.frame)
                    } catch {
                        failed = true
                        issueLock.withLock { $0 = "Preview could not read audio ahead: \(error.localizedDescription)" }
                    }
                    let run = generation
                    let startFailed = failed
                    state.withLock { state in
                        guard state.requested == run else { return }
                        state.active = run
                        state.origin = snapshot.frame
                        state.end = snapshot.frame
                        state.ended = false
                        state.failed = startFailed
                        state.meterCount = 0
                    }
                    signalReady()
                    statsLock.withLock { $0.runs += 1 }
                    continue
                }

                // Move pending frames into the ring while there is room.
                if pendingFrames() > 0 {
                    let room = Int(snapshot.read + Int64(capacity) - snapshot.end)
                    let count = min(room, pendingFrames())
                    if count > 0 {
                        let target = pendingStart + Int64(pendingRead)
                        pending.withUnsafeBufferPointer { buffer in
                            write(buffer.baseAddress! + pendingRead * channels, frames: count, at: target)
                        }
                        pendingRead += count
                        let run = generation
                        let published = state.withLock { state -> Bool in
                            guard state.active == run, state.requested == run else { return false }
                            state.end = target + Int64(count)
                            return true
                        }
                        if published {
                            signalReady()
                            if !firstReady {
                                firstReady = true
                                let elapsed = CACurrentMediaTime() - requestTime
                                statsLock.withLock { $0.slowestStart = max($0.slowestStart, elapsed) }
                            }
                        }
                        if pendingFrames() == 0 {
                            pendingStart += Int64(pending.count / channels)
                            pending.removeAll(keepingCapacity: true)
                            pendingRead = 0
                        }
                        continue
                    }
                    _ = wake.wait(timeout: .now() + .milliseconds(4))
                    continue
                }

                if sourceDone {
                    if !snapshot.ended {
                        let run = generation
                        state.withLock { state in
                            if state.active == run, state.requested == run { state.ended = true }
                        }
                        signalReady()
                    }
                    _ = wake.wait(timeout: .now() + .milliseconds(20))
                    continue
                }

                // Render only as far ahead as `lead`.
                guard snapshot.end < snapshot.read + Int64(lead), let current = reader else {
                    _ = wake.wait(timeout: .now() + .milliseconds(4))
                    continue
                }

                let sink: AudioPreviewSink = { [self] samples, start, reading in
                    let frames = samples.count / channels
                    guard frames > 0 else { return }
                    let expected = pendingStart + Int64(pending.count / channels)
                    var skip = 0
                    if start > expected {
                        // A hole the chain did not fill plays as silence.
                        pending.append(contentsOf: repeatElement(0, count: Int(start - expected) * channels))
                    } else if start < expected {
                        skip = Int(min(Int64(frames), expected - start))
                    }
                    guard skip < frames else { return }
                    pending.append(contentsOf: samples[(skip * channels)...])
                    if let reading {
                        publishMeter(reading, at: start + Int64(skip), generation: generation)
                    }
                }
                do {
                    chain.refreshParameters()
                    let more = try current.next { samples, start in
                        try chain.render(samples, at: start, into: sink)
                    }
                    if !more {
                        try chain.finish(into: sink)
                        AudioPreviewRenderer.retire(current)
                        reader = nil
                        sourceDone = true
                    }
                } catch {
                    issueLock.withLock { $0 = "Preview could not render processed audio: \(error.localizedDescription)" }
                    AudioPreviewRenderer.retire(current)
                    reader = nil
                    let run = generation
                    state.withLock { state in
                        if state.active == run { state.failed = true }
                    }
                    signalReady()
                }
            }
            AudioPreviewRenderer.retire(reader)
            reader = nil
            signalReady()
            withExtendedLifetime((feed, chain)) {}
        }

        private func write(_ source: UnsafePointer<Float>, frames: Int, at start: Int64) {
            var written = 0
            while written < frames {
                let slot = Int((start + Int64(written)) % Int64(capacity))
                let count = min(frames - written, capacity - slot)
                (ring + slot * channels).update(from: source + written * channels, count: count * channels)
                written += count
            }
        }

        private func publishMeter(_ reading: AudioMeterReading, at frame: Int64, generation: UInt64) {
            state.withLock { state in
                guard state.active == generation else { return }
                let capacity = AudioPreviewRenderer.meterCapacity
                if state.meterCount == capacity {
                    state.meterHead = (state.meterHead + 1) % capacity
                    state.meterCount -= 1
                }
                state.meters[(state.meterHead + state.meterCount) % capacity] = MeterEntry(frame: frame, reading: reading)
                state.meterCount += 1
            }
        }
    }

    package static let meterCapacity = 64

    package let channels: Int
    package let capacity: Int
    /// Frames the renderer keeps ready beyond the slice the tap read last.
    package let lead: Int
    private let core: Core

    package struct Stats: Sendable, Equatable {
        /// Runs started: the first slice, and each seek or jump outside the ring.
        package var runs = 0
        /// Frames the tap had to play from its own source because the ring was behind.
        package var missingFrames = 0
        package var missingSlices = 0
        /// Longest time from a run request to its first frames being ready, in seconds.
        package var slowestStart = 0.0

        package init(runs: Int = 0, missingFrames: Int = 0, missingSlices: Int = 0, slowestStart: Double = 0.0) {
            self.runs = runs
            self.missingFrames = missingFrames
            self.missingSlices = missingSlices
            self.slowestStart = slowestStart
        }
    }

    /// `maxFrames` is the largest slice the tap will ask for.
    package init(channels: Int, maxFrames: Int, latencyFrames: Int, minimumLead: Int = 0) {
        let resolvedChannels = max(1, channels)
        let resolvedLead = max(minimumLead, 2 * max(1, maxFrames) + 2_048)
        let resolvedCapacity = resolvedLead + 2 * max(1, maxFrames) + max(0, latencyFrames) + 8_192
        self.channels = resolvedChannels
        self.lead = resolvedLead
        self.capacity = resolvedCapacity
        self.core = Core(channels: resolvedChannels, capacity: resolvedCapacity, lead: resolvedLead)
    }

    deinit {
        core.stop()
    }

    package var issue: String? { core.issueLock.withLock { $0 } }
    package var stats: Stats { core.statsLock.withLock { $0 } }

    // MARK: Producer

    /// Starts the renderer's thread. It runs until `stop`, then releases `feed` and `chain` on that thread.
    package func start(feed: AudioPreviewFeed, chain: AudioPreviewChain, initialFrame: Int64) {
        request(initialFrame)
        // The thread owns the feed and the chain from here on, and retains only `core`
        // so `AudioPreviewRenderer` can always deallocate and stop the thread if unprepare is skipped.
        let owned = Owned(feed: feed, chain: chain)
        let core = self.core
        let thread = Thread {
            core.produce(feed: owned.feed, chain: owned.chain)
        }
        thread.name = "Lutty audio preview"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    /// Waits, off the real-time thread, until the current run holds `frames` from its start, has
    /// ended or has failed. For readers that drive a tap faster than real time: they bypass a tap
    /// whose callback takes longer than its slice lasts. A busy Mac can take longer to render the
    /// frames than they last, so this gives up only when no new frames arrive for `stallLimit` seconds.
    @discardableResult
    package func waitUntilReady(frames: Int, stallLimit: Double) -> Bool {
        core.waitUntilReady(frames: frames, stallLimit: stallLimit)
    }

    /// Asks the thread to finish. Never blocks.
    package func stop() {
        core.stop()
    }

    private final class Owned: @unchecked Sendable {
        let feed: AudioPreviewFeed
        let chain: AudioPreviewChain
        init(feed: AudioPreviewFeed, chain: AudioPreviewChain) {
            self.feed = feed
            self.chain = chain
        }
    }

    private final class Retired: @unchecked Sendable {
        let reader: AudioPreviewFeedReader
        init(_ reader: AudioPreviewFeedReader) { self.reader = reader }
    }

    /// Cancelling an asset reader can take about 100 ms, so a reader this thread no longer reads
    /// is cancelled and released on another queue instead of delaying the next frames.
    private static func retire(_ reader: AudioPreviewFeedReader?) {
        guard let reader else { return }
        reader.prepareToRetire()
        let retired = Retired(reader)
        DispatchQueue.global(qos: .utility).async { retired.reader.cancel() }
    }

    // MARK: Consumer (real-time thread)

    /// Starts a new run at `frame` unless the current run can serve it. Never blocks.
    @discardableResult
    package func request(_ frame: Int64) -> Bool {
        let started = core.state.withLockIfAvailable { state -> Bool in
            state.requested &+= 1
            state.requestedFrame = frame
            state.readPosition = frame
            state.meterCount = 0
            return true
        } ?? false
        core.wake.signal()
        return started
    }

    /// The outcome of one read.
    package struct Read {
        /// Leading frames of the slice copied from the ring.
        package var frames = 0
        /// Whether frames after `frames` are silence because the source ended in this run.
        package var silentAfter = false
        /// Whether the renderer cannot serve this run and the tap should play its source.
        package var failed = false
        /// Meter readings of the processed blocks this slice reached.
        package var reading: AudioMeterReading?

        package init(frames: Int = 0, silentAfter: Bool = false, failed: Bool = false, reading: AudioMeterReading? = nil) {
            self.frames = frames
            self.silentAfter = silentAfter
            self.failed = failed
            self.reading = reading
        }
    }

    /// Copies processed frames for timeline frames `start ..< start + frames` into `destination`
    /// (interleaved, `channels` per frame). Starts a new run when `newStream` is set or `start`
    /// lies outside the current one; `meter` receives readings of blocks up to the slice's end.
    package func read(start: Int64, frames: Int, newStream: Bool, into destination: UnsafeMutablePointer<Float>,
              meter: (AudioMeterReading) -> Void) -> Read {
        var result = Read()
        guard frames > 0 else { return result }
        var lockFailures = 0
        while true {
            let attempt = core.state.withLockIfAvailable { state -> (Read, Bool)? in
                // Can the requested run serve this slice? Reads move forward only, and a new stream
                // is served only by a run that starts exactly at its first frame and has not been read.
                var usable = state.requestedFrame <= start && state.readPosition <= start
                    && start <= max(state.end, state.readPosition) + Int64(capacity / 2)
                if newStream { usable = usable && state.requestedFrame == start && state.readPosition == start }
                if !usable { return nil }
                state.readPosition = start
                guard state.active == state.requested else { return (Read(), false) }
                if state.failed { return (Read(frames: 0, silentAfter: false, failed: true), false) }
                let available = Int(max(0, min(Int64(frames), state.end - start)))
                // Readings of blocks before the end of this slice, combined.
                var reading: AudioMeterReading?
                while state.meterCount > 0, state.meters[state.meterHead].frame < start + Int64(frames) {
                    let entry = state.meters[state.meterHead].reading
                    if reading == nil { reading = entry } else { reading!.absorb(entry) }
                    state.meterHead = (state.meterHead + 1) % Self.meterCapacity
                    state.meterCount -= 1
                }
                return (Read(frames: available, silentAfter: state.ended, failed: false, reading: reading), true)
            }
            guard let attempt else {
                lockFailures += 1
                if lockFailures < 4 { continue }
                return result
            }
            guard let (read, copy) = attempt else {
                // Outside the current run, or a new stream: start one here.
                request(start)
                return result
            }
            result = read
            if let reading = read.reading { meter(reading) }
            if copy, read.frames > 0 {
                var copied = 0
                while copied < read.frames {
                    let slot = Int((start + Int64(copied)) % Int64(capacity))
                    let count = min(read.frames - copied, capacity - slot)
                    (destination + copied * channels).update(from: core.ring + slot * channels, count: count * channels)
                    copied += count
                }
            }
            break
        }
        core.wake.signal()
        return result
    }

    /// The tap's slice storage: planar with `channelStride` frames per channel, or interleaved.
    package struct SliceStorage {
        package let base: UnsafeMutablePointer<Float>
        package let planar: Bool
        package let channels: Int
        package let channelStride: Int

        package init(base: UnsafeMutablePointer<Float>, planar: Bool, channels: Int, channelStride: Int) {
            self.base = base
            self.planar = planar
            self.channels = channels
            self.channelStride = channelStride
        }

        @inline(__always)
        package func pointer(_ frame: Int, _ channel: Int) -> UnsafeMutablePointer<Float> {
            planar ? base + channel * channelStride + frame : base + frame * channels + channel
        }
    }

    /// Frames over which preview crossfades between processed audio and the tap's own source.
    package static let rampFrames = 64

    /// Replaces the tap's source slice in `storage`, timeline frames `start ..< start + frames`, with
    /// processed audio. Frames the ring cannot supply keep the source after `treatSource` (the
    /// cut fades, gain and a safety clamp) and are crossfaded with the processed frames beside them.
    /// With `deadline`, waits for the renderer until then: for readers, which allow a callback at
    /// most its slice's duration. Never on the player's thread.
    /// Returns the frames that came from the tap's source.
    @discardableResult
    package func fill(_ storage: SliceStorage, frames: Int, start: Int64, newStream: Bool,
              scratch: UnsafeMutablePointer<Float>, sourceWasLast: inout Bool, deadline: Double?,
              treatSource: (_ offset: Int, _ count: Int) -> Void,
              meter: (AudioMeterReading) -> Void) -> Int {
        guard frames > 0 else { return 0 }
        var result = read(start: start, frames: frames, newStream: newStream, into: scratch, meter: meter)
        if let deadline {
            while result.frames < frames, !result.silentAfter, !result.failed {
                let remaining = deadline - CACurrentMediaTime()
                if remaining <= 0 { break }
                let progressed = core.waitForProgress(
                    until: Date(timeIntervalSinceNow: remaining),
                    afterEnd: start + Int64(result.frames)
                )
                result = read(start: start, frames: frames, newStream: false, into: scratch, meter: meter)
                if !progressed { break }
            }
        }
        let processed = result.failed ? 0 : (result.silentAfter ? frames : result.frames)
        let usesSource = processed < frames
        if usesSource {
            // Count frames actually delivered from the fallback after any reader-side retry.
            core.statsLock.withLockIfAvailable { stats in
                stats.missingFrames += frames - processed
                stats.missingSlices += 1
            }
        }
        if usesSource || sourceWasLast { treatSource(0, frames) }
        let ramp = Self.rampFrames
        let channels = min(storage.channels, self.channels)
        for frame in 0..<processed {
            // Fade in from the source after a slice that used it, and out to it before the frames it supplies.
            var weight: Float = 1
            if sourceWasLast, frame < ramp { weight = Float(frame + 1) / Float(ramp + 1) }
            if usesSource, frame >= processed - ramp {
                weight = min(weight, Float(processed - frame) / Float(ramp + 1))
            }
            for channel in 0..<channels {
                let wet = frame < result.frames ? scratch[frame * self.channels + channel] : 0
                let target = storage.pointer(frame, channel)
                target.pointee = weight == 1 ? wet : target.pointee * (1 - weight) + wet * weight
            }
        }
        sourceWasLast = usesSource
        return frames - processed
    }

    /// Notes a slice that carries no timeline audio but announces where the next one starts,
    /// as the player does while it completes a seek.
    /// The renderer moves on to that frame now, so the first slice after the seek is ready.
    package func expect(_ frame: Int64) {
        let usable = core.state.withLockIfAvailable { state -> Bool in
            let usable = state.requestedFrame <= frame && state.readPosition <= frame
                && frame <= max(state.end, state.readPosition) + Int64(capacity / 2)
            if usable { state.readPosition = frame }
            return usable
        } ?? true
        if usable { core.wake.signal() } else { request(frame) }
    }
}

/// Reads one track of an asset from a timeline frame on, as interleaved Float32 in the tap's
/// format, with the timeline's fades and crossfades applied by the export's boundary tap.
package final class AudioPreviewAssetFeed: AudioPreviewFeed {
    private let asset: AVAsset
    private let track: AVAssetTrack
    private let settings: [String: Any]
    private let makeMix: () throws -> (AVAudioMix, () throws -> Void)?
    private let rate: Double
    private let channels: Int

    private let duration: CMTime

    /// `duration` is the asset's: the end of the timeline the player plays.
    package init(asset: AVAsset, track: AVAssetTrack, duration: CMTime, rate: Double, channels: Int, layout: Data?,
         makeMix: @escaping () throws -> (AVAudioMix, () throws -> Void)?) {
        self.asset = asset
        self.duration = duration
        self.track = track
        self.rate = rate
        self.channels = channels
        self.makeMix = makeMix
        var settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: 1, AVLinearPCMIsBigEndianKey: 0, AVLinearPCMIsNonInterleaved: 0,
            AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
        ]
        if let layout { settings[AVChannelLayoutKey] = layout }
        self.settings = settings
    }

    package func start(at frame: Int64) throws -> AudioPreviewFeedReader {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        let mix = try makeMix()
        output.audioMix = mix?.0
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw AudioPreviewFeedError.cannotDecode }
        reader.add(output)
        // A finite range: with an open end the reader takes about 100 ms to report the end.
        if frame > 0 {
            let start = rate == rate.rounded() ? CMTime(value: frame, timescale: CMTimeScale(rate.rounded()))
                : CMTime(seconds: Double(frame) / rate, preferredTimescale: 1_000_000_000)
            guard start < duration else { throw AudioPreviewFeedError.pastEnd }
            reader.timeRange = CMTimeRange(start: start, end: duration)
        }
        guard reader.startReading() else { throw reader.error ?? AudioPreviewFeedError.cannotDecode }
        let endFrame = duration.isNumeric ? Int64((duration.seconds * rate).rounded()) : nil
        return Reader(reader: reader, output: output, rate: rate, channels: channels, endFrame: endFrame, check: mix?.1)
    }

    private final class Reader: AudioPreviewFeedReader {
        let reader: AVAssetReader
        let output: AVAssetReaderAudioMixOutput
        let rate: Double
        let channels: Int
        let check: (() throws -> Void)?
        /// The timeline's end. The reader takes up to about 100 ms to report its end, so reaching
        /// this frame ends the feed without asking it again.
        let endFrame: Int64?
        var scratch: [Float] = []
        var next: Int64?

        init(reader: AVAssetReader, output: AVAssetReaderAudioMixOutput, rate: Double, channels: Int,
             endFrame: Int64?, check: (() throws -> Void)?) {
            self.reader = reader
            self.output = output
            self.rate = rate
            self.channels = channels
            self.endFrame = endFrame
            self.check = check
        }

        func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
            if let endFrame, let next, next >= endFrame {
                try check?()
                return false
            }
            return try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else {
                    if reader.status == .failed { throw reader.error ?? AudioPreviewFeedError.cannotDecode }
                    try check?()
                    return false
                }
                let frames = sample.numSamples
                guard frames > 0 else { return true }
                let pts = sample.presentationTimeStamp
                let start = pts.isNumeric ? Int64((pts.seconds * rate).rounded()) : (next ?? 0)
                if scratch.count < frames * channels { scratch = [Float](repeating: 0, count: frames * channels) }
                try sample.withAudioBufferList { buffers, _ in
                    guard buffers.count == 1, Int(buffers[0].mNumberChannels) == channels,
                          let data = buffers[0].mData?.assumingMemoryBound(to: Float.self),
                          Int(buffers[0].mDataByteSize) >= frames * channels * 4 else {
                        throw AudioPreviewFeedError.unexpectedLayout
                    }
                    scratch.withUnsafeMutableBufferPointer { $0.baseAddress!.update(from: data, count: frames * channels) }
                }
                next = start + Int64(frames)
                try scratch.withUnsafeBufferPointer {
                    try body(UnsafeBufferPointer(rebasing: $0[0..<(frames * channels)]), start)
                }
                return true
            }
        }

        func cancel() {
            if reader.status == .reading { reader.cancelReading() }
        }
    }
}

package enum AudioPreviewFeedError: LocalizedError {
    case cannotDecode
    case unexpectedLayout
    case pastEnd

    package var errorDescription: String? {
        switch self {
        case .cannotDecode: "the audio track could not be decoded"
        case .unexpectedLayout: "decoded audio did not match the preview format"
        case .pastEnd: "the position is after the end of the audio"
        }
    }
}

extension AudioMeterReading {
    /// Combines a later block's reading: peaks and flags accumulate, levels and time follow the later block.
    package mutating func absorb(_ later: AudioMeterReading) {
        leftPeak = max(leftPeak, later.leftPeak)
        rightPeak = max(rightPeak, later.rightPeak)
        leftRMS = later.leftRMS
        rightRMS = later.rightRMS
        clipped = clipped || later.clipped
        limiting = limiting || later.limiting
        channelCount = later.channelCount
        timestamp = later.timestamp
    }
}
