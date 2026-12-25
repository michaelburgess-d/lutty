import AVFoundation
import CoreImage
import Dispatch
import Foundation

public actor VideoFrameTimeline {
    public let duration: Double
    public let fps: Double
    public let frameSize: CGSize
    package let durationTime: CMTime
    package let sourceFrameDuration: CMTime
    package let hasHDRTransfer: Bool
    package let matchesSDRVideo: Bool
    private let outputFrameDuration: CMTime
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let range: CMTimeRange
    private let videoScale: CMTimeScale
    private let nominalFrameRate: Float
    private let edits: [CMTimeMapping]
    private let sourceGaps: [CMTimeRange]
    /// Clean aperture, orientation and natural size, placed as export and the viewer place them.
    private let geometry: VideoFrameGeometry
    private let pixelSettings: [String: NSNumber]
    private let readerQueue = DispatchSerialQueue(label: "lutty.reader.video.timeline", qos: .userInitiated)
    private let opticalFlowSession = OpticalFlowSession()
    private var lastOpticalFlowSegmentID: UUID?
    private var lastOpticalFlowTick: CMTime?

    // Keep cursor selection and the corresponding decode in one serialized operation.
    public nonisolated var unownedExecutor: UnownedSerialExecutor { readerQueue.asUnownedSerialExecutor() }

    init(asset: AVURLAsset) async throws {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let duration = try await asset.load(.duration)
        let (nominalRate, range, segments, transform, minimum, scale) = try await track.load(
            .nominalFrameRate, .timeRange, .segments, .preferredTransform, .minFrameDuration, .naturalTimeScale
        )
        guard duration.isNumeric, duration > .zero, range.isValid, !range.isEmpty,
              range.start.isNumeric, range.end.isNumeric else {
            throw LuttyError.message("Video duration is unavailable.")
        }
        let descriptions = try await track.load(.formatDescriptions)
        let pixelSettings = GradeEngine.videoPixelSettings(for: descriptions)
        let hasHDRTransfer = VideoTransfer.of(descriptions).isHDR
        let naturalSize = try await track.load(.naturalSize)
        let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: transform)
        self.asset = asset
        self.track = track
        self.range = range
        self.videoScale = scale
        self.nominalFrameRate = nominalRate
        self.edits = segments.filter { !$0.isEmpty }.map(\.timeMapping)
        self.sourceGaps = segments.filter(\.isEmpty).map(\.timeMapping.target).filter { !$0.isEmpty }
        self.geometry = geometry
        self.frameSize = geometry.bounds.size
        self.pixelSettings = pixelSettings
        self.hasHDRTransfer = hasHDRTransfer
        self.matchesSDRVideo = !hasHDRTransfer && descriptions.allSatisfy { format in
            let primaries = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_ColorPrimaries) as? String
            let transfer = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
            return (primaries == nil || primaries == kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
                && (transfer == nil || transfer == kCVImageBufferTransferFunction_ITU_R_709_2 as String)
        }
        self.duration = duration.seconds
        self.durationTime = duration
        let fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
        self.fps = fps
        let nativeStep = ExportVideoSource.resolvedFrameDuration(minFrameDuration: minimum, timeScale: scale, fps: fps)
        self.sourceFrameDuration = nativeStep
        self.outputFrameDuration = FrameRate.resolve(sourceFPS: fps, acceptedRates: nil, frameDuration: nativeStep).rate.frameDuration
    }

    public static func load(from source: URL) async throws -> VideoFrameTimeline {
        let asset = try await MediaFormats.prepareVideoAsset(source, preciseTiming: true)
        return try await VideoFrameTimeline(asset: asset)
    }

    /// Steps from the sample displayed at the supplied time, pinning at the first or last frame.
    /// Tracks without sample cursors use the nominal frame interval.
    public func steppedTime(from seconds: Double, by frames: Int) throws -> Double {
        try steppedTimestamp(from: seconds, by: frames).seconds
    }

    public func steppedTimestamp(from seconds: Double, by frames: Int) throws -> CMTime {
        try sampleTime(from: seconds, by: frames)
    }

    /// Steps from the sample displayed at an exact rational `CMTime`, pinning at the first or last frame.
    package func steppedTimestamp(from time: CMTime, by frames: Int) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(time) else {
            throw LuttyError.message("Video time must be finite.")
        }
        let clamped = min(max(time, range.start), range.end)
        if !edits.isEmpty, let exact = sampleInEdits(at: clamped, by: frames) {
            return exact
        }
        return try sampleTime(from: clamped.seconds, by: frames)
    }

    /// Returns an actual video presentation sample boundary at or adjacent to `time`,
    /// including `durationTime` as an exclusive track-end endpoint when rounding up.
    /// Throws when exact presentation sample boundaries cannot be read for this clip.
    package func frameBoundary(at time: CMTime, roundingUp: Bool) throws -> CMTime {
        guard TimelineTimeMath.isTimelineTime(time) else {
            throw LuttyError.message("Video time must be finite.")
        }
        guard !edits.isEmpty else {
            throw LuttyError.message("Could not read exact video frame boundaries for this clip.")
        }
        if time <= range.start { return range.start }
        if time >= durationTime { return durationTime }
        guard let earlier = sampleInEdits(at: time, by: 0) else {
            throw LuttyError.message("Could not read exact video frame boundaries for this clip.")
        }
        if !roundingUp {
            if earlier > time { return range.start }
            return min(max(range.start, earlier), durationTime)
        }
        if earlier >= time {
            return min(earlier, durationTime)
        }
        let probe = min(earlier + CMTime(value: 1, timescale: 1_000_000_000), durationTime)
        if let later = sampleInEdits(at: probe, by: 1, exactStep: true), later > earlier {
            return min(later, durationTime)
        }
        return durationTime
    }

    /// Exact video presentation frame count spanning a source range `[lowerBound, upperBound)`.
    package func frameCount(in span: Range<CMTime>) -> Int {
        guard TimelineTimeMath.isTimelineTime(span.lowerBound),
              TimelineTimeMath.isTimelineTime(span.upperBound),
              span.lowerBound < span.upperBound else { return 0 }
        if !edits.isEmpty, var cursor = sampleInEdits(at: span.lowerBound, by: 0) {
            if cursor < span.lowerBound {
                let probe = min(cursor + CMTime(value: 1, timescale: 1_000_000_000), durationTime)
                guard let next = sampleInEdits(at: probe, by: 1, exactStep: true), next > cursor else { return 0 }
                cursor = next
            }
            if cursor < span.upperBound {
                var count = 0
                let maxExactSteps = 10_000
                while cursor < span.upperBound && count < maxExactSteps {
                    count += 1
                    let probe = min(cursor + CMTime(value: 1, timescale: 1_000_000_000), durationTime)
                    guard let next = sampleInEdits(at: probe, by: 1, exactStep: true), next > cursor else { break }
                    cursor = next
                }
                if cursor >= span.upperBound || count < maxExactSteps {
                    return count
                }
                let remainingSeconds = max(0, (span.upperBound - cursor).seconds)
                let frameStep = max(sourceFrameDuration.seconds, 1.0 / max(fps, 1.0))
                return count + (frameStep > 0 ? Int((remainingSeconds / frameStep).rounded()) : 0)
            }
            return 0
        }
        let seconds = (span.upperBound - span.lowerBound).seconds
        let frameStep = max(sourceFrameDuration.seconds, 1.0 / max(fps, 1.0))
        guard seconds.isFinite, seconds > 0, frameStep.isFinite, frameStep > 0 else { return 0 }
        return max(1, Int((seconds / frameStep).rounded()))
    }

    public func nearestCut(to editedTime: Double, edits: TimelineEdits, sourceDuration: Double) throws -> Double? {
        guard let sourceTime = edits.sourceTime(at: editedTime, sourceDuration: sourceDuration) else { return nil }
        let earlier = try steppedTime(from: sourceTime, by: 0)
        let later = try steppedTime(from: sourceTime, by: 1)
        let sample = abs(earlier - sourceTime) <= abs(later - sourceTime) ? earlier : later
        return edits.editedTime(forSourceTime: sample, sourceDuration: sourceDuration)
    }

    public func frame(at seconds: Double, input: InputProfile, longEdge: Int = .max) async throws -> VideoPreviewFrame {
        let decoded = try frameWithTimestamp(at: seconds, input: input, longEdge: longEdge)
        return VideoPreviewFrame(image: decoded.image, time: decoded.time.seconds)
    }

    package func frameWithTimestamp(at seconds: Double, input: InputProfile,
                                    longEdge: Int = .max) throws -> (image: CIImage, time: CMTime) {
        let time = try sampleTime(from: seconds, by: 0)
        return try decodeFrameWithTimestamp(at: time, input: input, longEdge: longEdge)
    }

    package func frameWithTimestamp(at time: CMTime, input: InputProfile,
                                    longEdge: Int = .max) throws -> (image: CIImage, time: CMTime) {
        let resolved = try steppedTimestamp(from: time, by: 0)
        return try decodeFrameWithTimestamp(at: resolved, input: input, longEdge: longEdge)
    }

    package func snappedSegments(for timeline: TimelineEdits) throws -> [TimelineSegment] {
        try Task.checkCancellation()
        return timeline.snappedSegments(sourceDuration: durationTime, track: track,
                                        videoScale: videoScale, nominalFrameRate: nominalFrameRate,
                                        edits: edits)
    }

    package func retimedSegments(for timeline: TimelineEdits) throws -> [TimelineSegment] {
        let segments = try snappedSegments(for: timeline)
        guard let end = segments.last?.endTime, end > .zero, !end.hasBeenRounded else {
            throw LuttyError.message("The video has no exact retimed duration.")
        }
        return segments
    }

    package func retimedTime(from seconds: Double, by frames: Int, end: CMTime,
                             frameDuration: CMTime? = nil) -> CMTime? {
        guard seconds.isFinite else { return nil }
        let cursor = min(max(seconds, 0), end.seconds)
        let time = TimelineEdits.roundedTime(cursor, scale: 1_000_000_000) + CMTime(value: 1, timescale: 1_000_000_000)
        return retimedTime(from: time, by: frames, end: end, frameDuration: frameDuration)
    }

    func retimedTime(from time: CMTime, by frames: Int, end: CMTime,
                     frameDuration: CMTime? = nil) -> CMTime? {
        return TimelineTimeMath.steppedOutputTime(from: time, by: frames, end: end,
                                                  step: frameDuration ?? outputFrameDuration)
    }

    /// Snaps an edited timeline time to the nearest frame time of this clip's edited timeline.
    public func snapEditedTime(_ seconds: Double, for timeline: TimelineEdits, allowEnd: Bool = false) throws -> Double {
        guard seconds.isFinite else { return 0 }
        let segments = timeline.hasRetimeEdits ? try retimedSegments(for: timeline) : try snappedSegments(for: timeline)
        let end = segments.last?.endTime ?? durationTime
        let clamped = min(max(0, seconds), end.seconds)
        var candidates: [CMTime] = allowEnd ? [end] : []
        if timeline.hasRetimeEdits {
            let step = timeline.conformedFrameRate?.frameDuration
            if let a = retimedTime(from: clamped, by: 0, end: end, frameDuration: step) {
                candidates.append(a)
                if let b = retimedTime(from: a, by: 1, end: end, frameDuration: step) { candidates.append(b) }
            }
        } else if !timeline.changesPlayback {
            if let a = try? steppedTimestamp(from: clamped, by: 0) {
                candidates.append(a)
                if let b = try? steppedTimestamp(from: a, by: 1) { candidates.append(b) }
            }
        } else if let seg = TimelineSegment.containing(clamped, in: segments) ?? segments.last {
            candidates.append(seg.startTime)
            if allowEnd || seg.endTime < end { candidates.append(seg.endTime) }
            if !seg.isGap, let a = try? steppedTimestamp(from: seg.sourceTime(at: TimelineEdits.roundedTime(clamped)), by: 0) {
                for s in [a, try? steppedTimestamp(from: a, by: 1)].compactMap({ $0 })
                where s >= seg.sourceStartTime && s < seg.sourceEndTime {
                    candidates.append(seg.editedTime(forSourceTime: s))
                }
            }
        }
        return candidates.min(by: { abs($0.seconds - clamped) < abs($1.seconds - clamped) })?.seconds ?? clamped
    }

    package func retimedFrame(at seconds: Double, segments: [TimelineSegment], input: InputProfile,
                              longEdge: Int = .max, conformedFrameRate: FrameRate? = nil)
        throws -> (image: CIImage, time: Double, isGap: Bool) {
        let frame = try retimedFrameWithOwner(at: seconds, segments: segments, input: input,
                                              longEdge: longEdge, conformedFrameRate: conformedFrameRate)
        return (frame.image, frame.time, frame.isGap)
    }

    package func retimedFrameWithOwner(at seconds: Double, segments: [TimelineSegment], input: InputProfile,
                                       longEdge: Int = .max, conformedFrameRate: FrameRate? = nil)
        throws -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?) {
        guard let end = segments.last?.endTime,
              let tick = retimedTime(from: seconds, by: 0, end: end, frameDuration: conformedFrameRate?.frameDuration) else {
            throw LuttyError.message("The video has no retimed frame at this time.")
        }
        return try retimedFrameWithOwner(atTick: tick, segments: segments, input: input, longEdge: longEdge)
    }

    package func retimedFrameWithOwner(at time: CMTime, segments: [TimelineSegment], input: InputProfile,
                                       longEdge: Int = .max, conformedFrameRate: FrameRate? = nil)
        throws -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?) {
        guard TimelineTimeMath.isTimelineTime(time),
              let end = segments.last?.endTime else {
            throw LuttyError.message("The video has no retimed frame at this time.")
        }
        let clamped = min(max(.zero, time), end)
        guard let tick = retimedTime(from: clamped, by: 0, end: end, frameDuration: conformedFrameRate?.frameDuration) else {
            throw LuttyError.message("The video has no retimed frame at this time.")
        }
        return try retimedFrameWithOwner(atTick: tick, segments: segments, input: input, longEdge: longEdge)
    }

    private func retimedFrameWithOwner(atTick tick: CMTime, segments: [TimelineSegment], input: InputProfile,
                                       longEdge: Int) throws -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?) {
        guard let segment = TimelineSegment.containing(tick, in: segments) else {
            throw LuttyError.message("The video has no retimed frame at this time.")
        }
        let black = CIImage(color: .black).cropped(to: geometry.bounds)
        let requested = segment.sourceTime(at: tick)
        guard !segment.isGap, let sample = try displayedSample(at: requested),
              sample >= segment.sourceStartTime else { return (black, tick.seconds, nil, true, nil) }

        if let (nextTime, phase, effectiveMethod) = interpolation(at: tick, in: segment, sample: sample, requested: requested) {
            let prevDecoded = try decodeRawBuffer(at: sample)
            let nextDecoded = try decodeRawBuffer(at: nextTime)
            let prevCI = geometry.present(prevDecoded.pixels, using: Self.engine, input: input)
            let nextCI = geometry.present(nextDecoded.pixels, using: Self.engine, input: input)
            let isDiscontinuity = lastOpticalFlowSegmentID != segment.id
                || lastOpticalFlowTick.map { tick <= $0 } ?? true
            let image: CIImage
            if (effectiveMethod == .opticalFlow || effectiveMethod == .automatic),
               let synthesized = opticalFlowSession.interpolate(
                   previous: prevCI, previousTime: prevDecoded.time,
                   next: nextCI, nextTime: nextDecoded.time,
                   phase: phase, isDiscontinuity: isDiscontinuity,
                   context: Self.engine.context
               ) {
                lastOpticalFlowSegmentID = segment.id
                lastOpticalFlowTick = tick
                image = synthesized
            } else {
                image = SlowMotionSynthesizer.blendLinear(previous: prevCI, next: nextCI, phase: phase)
            }
            return (PreviewMedia.scaled(image, longEdge: longEdge), tick.seconds, requested, false, segment.sectionID)
        }
        let frame = try decodeFrameWithTimestamp(at: sample, input: input, longEdge: longEdge)
        return (frame.image, tick.seconds, frame.time, false, segment.sectionID)
    }

    /// Keep planning and capture in agreement about whether a tick blends two samples.
    private func interpolation(at tick: CMTime, in segment: TimelineSegment, sample: CMTime,
                               requested: CMTime) -> (CMTime, Double, SlowMotionMethod)? {
        let instantaneousRate = segment.instantaneousRate(at: tick)
        let effectiveMethod = SlowMotionSynthesizer.effectiveMethod(for: segment, instantaneousRate: instantaneousRate)
        if effectiveMethod != .nearest, sample < requested,
           let nextTime = try? steppedTimestamp(from: sample, by: 1),
           nextTime > sample, nextTime < segment.sourceEndTime,
           !sourceGapOverlaps(from: sample, to: nextTime) {
            let span = (nextTime - sample).seconds
            if span > 0 {
                let phase = (requested - sample).seconds / span
                if phase > 1e-4 && phase < 1.0 - 1e-4 {
                    return (nextTime, phase, effectiveMethod)
                }
            }
        }
        return nil
    }

    package func frameMap(for edits: TimelineEdits) throws -> TimelineTimeMap {
        let segments = try snappedSegments(for: edits)
        return TimelineTimeMap(segments: segments, sourceDuration: durationTime,
                               conformedFrameRate: edits.conformedFrameRate,
                               transitions: edits.resolvedTransitions(segments: segments, sourceDuration: durationTime))
    }

    package func resolvedTick(at seconds: Double, map: TimelineTimeMap) throws -> (time: CMTime, source: CMTime)? {
        guard let tick = retimedTime(from: seconds, by: 0, end: map.editedDuration,
                                     frameDuration: map.conformedFrameRate?.frameDuration),
              let segment = TimelineSegment.containing(tick, in: map.segments), !segment.isGap else { return nil }
        let requested = segment.sourceTime(at: tick)
        guard let sample = try displayedSample(at: requested), sample >= segment.sourceStartTime else { return nil }
        let blend = interpolation(at: tick, in: segment, sample: sample, requested: requested)
        return (tick, blend == nil ? sample : requested)
    }

    private func sourceGapOverlaps(from start: CMTime, to end: CMTime) -> Bool {
        sourceGaps.contains { $0.start < end && $0.end > start }
    }

    func displayedSample(at source: CMTime) throws -> CMTime? {
        guard range.containsTime(source), edits.isEmpty || edits.contains(where: { $0.target.containsTime(source) }) else {
            return nil
        }
        let sample: CMTime
        if let exact = sampleInEdits(at: source, by: 0) {
            sample = exact
        } else {
            sample = try sampleTime(from: source.seconds, by: 0)
        }
        return sample <= source ? sample : nil
    }

    private func sampleTime(from seconds: Double, by frames: Int) throws -> CMTime {
        guard seconds.isFinite else { throw LuttyError.message("Video time must be finite.") }
        let first = range.start.seconds
        let end = range.end.seconds
        let target = min(max(seconds, first), end)
        // Round toward the next tick so a Double converted from a sample time stays on that sample.
        let time = CMTime(seconds: target, preferredTimescale: 1_000_000_000) + CMTime(value: 1, timescale: 1_000_000_000)
        if let exact = sampleInEdits(at: time, by: frames) { return exact }

        let last = max(first, end - 1 / fps)
        let stepped = min(max(target + Double(frames) / fps, first), last)
        return CMTime(seconds: stepped, preferredTimescale: 1_000_000_000)
    }

    /// A sequence must stop on a short stride. Playback's nominal-rate fallback and
    /// pinning to the final sample would each invent a pick at the end of a clip.
    package func frameSequence(at seconds: Double, step: Int, count: Int) throws -> [CMTime] {
        guard seconds.isFinite, step > 0, (1...200).contains(count) else {
            throw LuttyError.message("Invalid source frame sequence.")
        }
        let start = min(max(seconds, range.start.seconds), range.end.seconds)
        let time = CMTime(seconds: start, preferredTimescale: 1_000_000_000) + CMTime(value: 1, timescale: 1_000_000_000)
        guard var sample = sampleInEdits(at: time, by: 0) else {
            throw LuttyError.message("Frame sequences require a track with readable presentation timestamps.")
        }
        if let next = sampleInEdits(at: time, by: 1, exactStep: true),
           next.seconds - seconds + 1e-10 < seconds - sample.seconds {
            sample = next
        }
        var samples = [sample]
        while samples.count < count {
            try Task.checkCancellation()
            guard let next = sampleInEdits(at: sample, by: step, exactStep: true),
                  next > sample, next < durationTime else { break }
            samples.append(next)
            sample = next
        }
        try Task.checkCancellation()
        return samples
    }

    private func sampleInEdits(at time: CMTime, by frames: Int, exactStep: Bool = false) -> CMTime? {
        guard !edits.isEmpty else { return nil }
        // AVSampleCursor reads the media timeline. Edit lists move those samples onto the
        // asset timeline used by the player and image generator, including B-frame offsets.
        var index = edits.lastIndex { $0.target.start <= time } ?? 0
        var edit = edits[index]
        let clamped = min(max(time, edit.target.start), edit.target.end)
        let mediaTime = CMTimeMapTimeFromRangeToRange(clamped, fromRange: edit.target, toRange: edit.source)
        guard var cursor = cursor(at: mediaTime, in: edit.source) else { return nil }

        if edits.count == 1 {
            let moved = cursor.stepInPresentationOrder(byCount: Int64(frames))
            if exactStep && moved != Int64(frames) { return nil }
            var sample = cursor.presentationTimeStamp
            if !edit.source.containsTime(sample) {
                if exactStep { return nil }
                let edge = min(max(sample, edit.source.start), edit.source.end)
                guard let bounded = self.cursor(at: edge, in: edit.source) else { return nil }
                sample = bounded.presentationTimeStamp
            }
            return CMTimeMapTimeFromRangeToRange(sample, fromRange: edit.source, toRange: edit.target)
        }

        let direction = frames < 0 ? -1 : 1
        var previous = cursor.presentationTimeStamp
        for _ in 0..<frames.magnitude {
            if exactStep && Task.isCancelled { return nil }
            if cursor.stepInPresentationOrder(byCount: Int64(direction)) == 0 ||
                !edit.source.containsTime(cursor.presentationTimeStamp) {
                let adjacent = index + direction
                guard edits.indices.contains(adjacent) else {
                    if exactStep { return nil }
                    break
                }
                index = adjacent
                edit = edits[index]
                let edge = direction > 0 ? edit.source.start : edit.source.end
                guard let next = self.cursor(at: edge, in: edit.source) else { return nil }
                cursor = next
            }
            previous = cursor.presentationTimeStamp
        }
        return CMTimeMapTimeFromRangeToRange(previous, fromRange: edit.source, toRange: edit.target)
    }

    private func cursor(at time: CMTime, in range: CMTimeRange) -> AVSampleCursor? {
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: time) else { return nil }
        if cursor.presentationTimeStamp < range.start {
            _ = cursor.stepInPresentationOrder(byCount: 1)
        } else if cursor.presentationTimeStamp >= range.end {
            _ = cursor.stepInPresentationOrder(byCount: -1)
        }
        return range.containsTime(cursor.presentationTimeStamp) ? cursor : nil
    }

    // Find Frames requests are sorted. Keep a reader for adjacent picks only,
    // isolated on this timeline's serial executor. Ordinary playback is unaffected.
    private var batchReader: (reader: AVAssetReader, output: AVAssetReaderTrackOutput, last: CMTime)?

    package func batchFrame(at time: CMTime, input: InputProfile, longEdge: Int = .max) throws -> VideoPreviewFrame {
        try Task.checkCancellation()
        if let batchReader, time <= batchReader.last || (time - batchReader.last).seconds > 1.25 {
            batchReader.reader.cancelReading()
            self.batchReader = nil
        }
        if batchReader == nil {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: pixelSettings)
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw LuttyError.message("Could not set up batch decoding.") }
            reader.add(output)
            reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
            guard reader.startReading() else { throw reader.error ?? LuttyError.message("Could not start batch decoding.") }
            batchReader = (reader, output, time)
        }
        guard let batch = batchReader else { throw LuttyError.message("No batch decoder.") }
        do {
            while let buffer = batch.output.copyNextSampleBuffer() {
                try Task.checkCancellation()
                let pts = buffer.presentationTimeStamp
                guard pts.isNumeric else { continue }
                if pts < time { continue }
                guard pts == time, let pixels = buffer.imageBuffer else { break }
                batchReader?.last = pts
                let image = geometry.present(pixels, using: Self.engine, input: input)
                return VideoPreviewFrame(image: PreviewMedia.scaled(image, longEdge: longEdge), time: pts.seconds)
            }
            throw batch.reader.error ?? LuttyError.message("Could not resolve the exact saved frame.")
        } catch {
            batch.reader.cancelReading()
            batchReader = nil
            throw error
        }
    }

    private func decodeRawBuffer(at time: CMTime) throws -> (pixels: CVPixelBuffer, time: CMTime) {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: pixelSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(output)
        reader.timeRange = CMTimeRange(start: time, duration: .positiveInfinity)
        try Task.checkCancellation()
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start video decoding.")
        }
        defer { reader.cancelReading() }
        guard let sample = output.copyNextSampleBuffer(), let pixels = sample.imageBuffer,
              sample.presentationTimeStamp.isNumeric else {
            throw reader.error ?? LuttyError.message("Could not decode the requested frame.")
        }
        try Task.checkCancellation()
        return (pixels, sample.presentationTimeStamp)
    }

    private func decodeFrameWithTimestamp(at time: CMTime, input: InputProfile, longEdge: Int) throws
        -> (image: CIImage, time: CMTime) {
        let decoded = try decodeRawBuffer(at: time)
        let image = geometry.present(decoded.pixels, using: Self.engine, input: input)
        return (PreviewMedia.scaled(image, longEdge: longEdge), decoded.time)
    }

    private static let engine = GradeEngine()
}

public struct VideoPreviewFrame: Sendable {
    public let image: CIImage
    public let time: Double
}

public actor VideoScrubber {
    public enum Precision: Sendable {
        case exact
        case precise
        case fast
    }

    private let source: URL
    private let longEdge: Int
    private let input: InputProfile?
    private var timeline: VideoFrameTimeline?

    public init(source: URL, longEdge: Int = 2048, input: InputProfile? = nil) {
        self.source = source
        self.longEdge = longEdge
        self.input = input
    }

    /// Returns the decoded frame's presentation time alongside its preview pixels.
    /// Every precision mode selects the frame displayed at the requested time.
    public func frame(at seconds: Double, precision: Precision = .precise) async throws -> VideoPreviewFrame {
        let result = try await frameWithHDR(at: seconds, precision: precision)
        return VideoPreviewFrame(image: result.image, time: result.time)
    }

    package func frameWithHDR(at seconds: Double, precision _: Precision = .precise) async throws
        -> (image: CIImage, time: Double, hasHDRTransfer: Bool) {
        guard longEdge > 0 else { throw LuttyError.message("Preview size must be positive.") }
        guard seconds.isFinite else { throw LuttyError.message("Video time must be finite.") }
        let timeline: VideoFrameTimeline
        if let loaded = self.timeline {
            timeline = loaded
        } else {
            timeline = try await VideoFrameTimeline.load(from: source)
            self.timeline = timeline
        }
        let frame = try await timeline.frame(at: seconds, input: input ?? .display, longEdge: longEdge)
        return (frame.image, frame.time, timeline.hasHDRTransfer)
    }
}
