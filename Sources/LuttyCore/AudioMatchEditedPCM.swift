import AudioToolbox
@preconcurrency import AVFoundation
@preconcurrency import CoreMedia
import Foundation
import LuttyAudio

/// Pre-user-DSP adapter from LuttyCore's edited and retimed PCM paths to `AudioMatchProfile`.
///
/// ### Track ownership and DSP boundary
/// - Every entry point profiles **one explicitly caller-selected audio track** (or one caller-selected
///   PCM route). Authoritative primary-track selection belongs outside this adapter with the Unify owner.
///   Companion tracks are never summed and a different track is never silently substituted.
/// - Measurements run on the **pre-user-DSP** edited PCM stream (native preview rate, channels and
///   BS.1770-4 layout weights, with the timeline's boundary fades and transitions only) so user gain, EQ,
///   denoise, voice isolation, limiter, or a prior Match Audio adjustment cannot bias a future match.
/// - Replaced voices (`voiceReplacements`) are mixed in as the export mixes them, so the words measured are the
///   words heard.
///
/// ### Picture and timing contract
/// - Edited ranges are **half-open** `[start, end)` converted to the shared absolute sample grid
///   `startFrame ..< endFrame` using checked half-away-from-zero rational arithmetic matching
///   `RetimedAudioPlan` and `AudioExportRenderer.frameIndex(of:rate:)`. There is no exact-end
///   playback pin in PCM.
/// - Gaps open no source branch and contribute exact silence on the edited sample grid.
/// - Freeze holds (which retain the held picture's `sectionID` in `TimelineSegment`) carry silent audio
///   and open no source branch.
/// - Track start offsets (`track.timeRange.start > .zero`) and trailing gaps contribute exact silence
///   within the measured edited range.
/// - Transitions count as the export plays them: overlapped sound, crossfades, and sound that starts before or runs
///   past its picture. Pass the ones resolved against the same segments.
///
/// ### Memory scaling
/// - Decoding and profiling run in bounded `4,096`-frame streaming chunks inside `autoreleasepool`
///   iterations. Raw PCM is never accumulated across chunks; `AudioMatchProfile.Accumulator` retains
///   only constant per-channel filter state plus compact 20 ms / 50 ms / 100 ms power summaries
///   (~1.44 KB/s, independent of sample rate and channel count).
public enum AudioMatchEditedPCM {
    private static let chunkFrames = 4_096
    private static let readerRangeMargin = CMTime(value: 1, timescale: 10)

    /// Converts an optional half-open rational edited range `[start, end)` within `[.zero, duration]`
    /// onto the shared absolute sample grid `startFrame ..< endFrame`.
    ///
    /// - Parameters:
    ///   - editedRange: Half-open edited time range to measure, or `nil` for `[.zero, duration)`.
    ///   - duration: Full rational edited duration (must be numeric, finite, epoch 0, and `>= .zero`).
    ///   - sampleRate: Positive finite PCM sample rate in Hz.
    /// - Returns: Half-open absolute sample-frame range `startFrame ..< endFrame`.
    ///   Empty ranges (including `[duration, duration)`) return an empty `Range<Int64>` with no
    ///   exact-end playback pin.
    public static func sampleGridRange(
        for editedRange: CMTimeRange?,
        duration: CMTime,
        sampleRate: Double
    ) throws -> Range<Int64> {
        try resolveEditedRange(editedRange, duration: duration, sampleRate: sampleRate).frameRange
    }

    /// Profiles one **explicitly caller-selected** audio track from an original `AVAsset` or an
    /// unretimed edited `AVComposition` (such as `TimelineEdits.asset(from:)`).
    ///
    /// Uses the track's native pre-user-DSP preview format (`AudioDeliveryFormat.preview(of:)`),
    /// applying only shot volumes, boundary fades, crossfades and `transitions` (`AudioEditing.boundaryPlan` and
    /// `AudioEditing.boundaryMix(for:plan:)`). Never sums companion tracks or substitutes another track.
    package static func measure(
        asset: AVAsset,
        track: AVAssetTrack,
        transitions: [ResolvedTransitionSpan] = [],
        levels: ShotLevels,
        voiceReplacements: [VoiceReplacement] = [],
        editedRange: CMTimeRange? = nil
    ) async throws -> AudioMatchProfile {
        try Task.checkCancellation()
        try validateSelectedTrack(track, in: asset)

        let descriptions = try await track.load(.formatDescriptions)
        guard let description = descriptions.first,
              let delivery = AudioDeliveryFormat.preview(of: description) else {
            throw LuttyError.message("Selected audio track format is unavailable.")
        }

        let assetDuration = try await asset.load(.duration)
        let resolved = try resolveEditedRange(editedRange, duration: assetDuration, sampleRate: delivery.sampleRate)
        if resolved.frameRange.isEmpty {
            return silentProfile(delivery: delivery, frameCount: 0)
        }

        let trackRange = try await track.load(.timeRange)
        if !hasAudioOverlap(for: track, trackRange: trackRange, rangeStart: resolved.start, rangeEnd: resolved.end) {
            return silentProfile(delivery: delivery, frameCount: Int(resolved.frameRange.upperBound - resolved.frameRange.lowerBound))
        }

        try Task.checkCancellation()
        let boundaries = try await AudioEditing.boundaryPlan(for: track, transitions: transitions, levels: levels)
        let weights = AudioMatchProfile.channelWeights(
            forLayoutData: delivery.sourceLayout,
            channelCount: delivery.sourceChannels
        )

        let readerRange: CMTimeRange?
        if resolved.start > .zero || resolved.end < resolved.duration {
            let readStart = max(.zero, resolved.start - readerRangeMargin)
            let readEnd = min(resolved.duration, resolved.end + readerRangeMargin)
            readerRange = CMTimeRange(start: readStart, end: readEnd)
        } else {
            readerRange = nil
        }

        let request = TrackReadRequest(
            asset: asset,
            track: track,
            delivery: delivery,
            boundaries: boundaries,
            channelWeights: weights,
            readerTimeRange: readerRange,
            frameRange: resolved.frameRange,
            voiceReplacements: try await loadReplacements(voiceReplacements, in: resolved),
            clipEndFrame: resolved.totalFrames
        )
        return try await streamAssetTrack(request)
    }

    /// Profiles one **explicitly caller-selected** original audio track over exact rational
    /// `TimelineSegment`s (kept clips, `.gap` silence, `.freeze` holds, track start/end offsets,
    /// and constant-rate retime via `RetimedAudioPlan`).
    ///
    /// Uses the track's native pre-user-DSP preview format (`AudioDeliveryFormat.preview(of:)`) with
    /// `RetimedAudioPlan`'s 8 ms equal-power boundary fades (original start plays straight in), `transitions`, and no
    /// user DSP or limiter. Never sums companion tracks or substitutes another track.
    ///
    /// - Note: Sub-ranges starting strictly inside a non-unit retimed run (`rate != 1`) use
    ///   `RetimedAudioPreviewFeed`'s bounded 200 ms rational pre-roll (matching preview seek). Ranges
    ///   starting at `0`, at any run boundary, or anywhere inside a unit/silence run match export PCM
    ///   with zero pre-roll discrepancy.
    public static func measure(
        asset: AVAsset,
        track: AVAssetTrack,
        segments: [TimelineSegment],
        transitions: [ResolvedTransitionSpan] = [],
        voiceReplacements: [VoiceReplacement] = [],
        editedRange: CMTimeRange? = nil
    ) async throws -> AudioMatchProfile {
        try Task.checkCancellation()
        try validateSelectedTrack(track, in: asset)

        let (descriptions, trackRange) = try await track.load(.formatDescriptions, .timeRange)
        guard let description = descriptions.first,
              let delivery = AudioDeliveryFormat.preview(of: description) else {
            throw LuttyError.message("Selected audio track format is unavailable.")
        }

        let input = try RetimedAudioExportInput(
            asset: asset,
            track: track,
            segments: segments,
            trackRange: trackRange,
            sampleRate: delivery.sampleRate,
            transitions: transitions
        )
        return try await measure(retimed: input, delivery: delivery, voiceReplacements: voiceReplacements,
                                 editedRange: editedRange)
    }

    // MARK: - Internal Core PCM route adapters

    /// Profiles a pre-built `RetimedAudioExportInput` on `MediaReaderQueue` without user DSP.
    static func measure(
        retimed input: RetimedAudioExportInput,
        delivery: AudioDeliveryFormat,
        voiceReplacements: [VoiceReplacement] = [],
        editedRange: CMTimeRange? = nil
    ) async throws -> AudioMatchProfile {
        try Task.checkCancellation()
        guard delivery.sampleRate == Double(input.plan.sampleRate), delivery.sourceChannels > 0 else {
            throw LuttyError.message("Audio delivery format does not match the retimed audio plan.")
        }
        let resolved = try resolveEditedRange(editedRange, duration: input.duration, sampleRate: delivery.sampleRate)
        guard resolved.totalFrames == input.plan.totalFrames else {
            throw LuttyError.message("Retimed audio plan length does not match timeline duration.")
        }
        if resolved.frameRange.isEmpty {
            return silentProfile(delivery: delivery, frameCount: 0)
        }
        let request = RetimedReadRequest(input: input, delivery: delivery, frameRange: resolved.frameRange,
                                         voiceReplacements: try await loadReplacements(voiceReplacements, in: resolved))
        return try await streamRetimedRequest(request)
    }

    /// Profiles a `RetimedAudioPlan` from a caller-supplied `RetimedAudioReaderFactory` (e.g. Core
    /// PCM routes and deterministic unit fixtures). Silence runs (`.gap`, `.freeze`, track leads/tails)
    /// never invoke `makeReader`.
    static func measure(
        plan: RetimedAudioPlan,
        delivery: AudioDeliveryFormat,
        editedRange: CMTimeRange? = nil,
        timelineDuration: CMTime? = nil,
        makeReader: @escaping RetimedAudioReaderFactory
    ) throws -> AudioMatchProfile {
        try Task.checkCancellation()
        guard delivery.sampleRate == Double(plan.sampleRate), delivery.sourceChannels > 0 else {
            throw LuttyError.message("Audio delivery format does not match the retimed audio plan.")
        }
        let duration = timelineDuration ?? CMTime(value: plan.totalFrames, timescale: plan.sampleRate)
        let resolved = try resolveEditedRange(editedRange, duration: duration, sampleRate: delivery.sampleRate)
        guard resolved.totalFrames == plan.totalFrames else {
            throw LuttyError.message("Retimed audio plan length does not match timeline duration.")
        }
        if resolved.frameRange.isEmpty {
            return silentProfile(delivery: delivery, frameCount: 0)
        }
        let feed = try RetimedAudioPreviewFeed(
            plan: plan,
            delivery: delivery,
            sourceSampleRate: delivery.sampleRate,
            makeReader: makeReader
        )
        return try streamRetimed(plan: plan, delivery: delivery, feed: feed, frameRange: resolved.frameRange)
    }

    /// Profiles one caller-selected interleaved Float32 `AudioSampleSource` on the half-open absolute
    /// sample grid `frameRange` (`startFrame ..< endFrame`).
    ///
    /// Trims frames preceding `frameRange.lowerBound` and overlapping decoded frames, inserts exact
    /// silence for leading offsets, interior gaps, and trailing silence up to `frameRange.upperBound`,
    /// and stops strictly before `frameRange.upperBound`.
    static func measure(
        source: AudioSampleSource,
        sampleRate: Double,
        channels: Int,
        channelWeights: [Double]? = nil,
        frameRange: Range<Int64>,
        boundaryMonitor: AudioEditing.BoundaryTapMonitor? = nil
    ) throws -> AudioMatchProfile {
        try Task.checkCancellation()
        guard sampleRate.isFinite, sampleRate > 0, channels > 0 else {
            throw LuttyError.message("Match Audio requires a positive sample rate and channel count.")
        }
        guard frameRange.lowerBound >= 0, frameRange.lowerBound <= frameRange.upperBound else {
            throw LuttyError.message("Match Audio sample-frame range must be non-negative.")
        }
        let expectedFrames = frameRange.upperBound - frameRange.lowerBound
        guard expectedFrames <= Int64(Int.max) else {
            throw LuttyError.message("Match Audio edited range exceeds representable frame count.")
        }
        if expectedFrames == 0 {
            return AudioMatchProfile(
                sampleRate: sampleRate,
                channelCount: channels,
                frameCount: 0,
                clipClass: .silent
            )
        }

        var accumulator = AudioMatchProfile.Accumulator(
            sampleRate: sampleRate,
            channels: channels,
            channelWeights: channelWeights
        )
        var cursor = frameRange.lowerBound
        var reachedEnd = false

        defer { source.cancel() }
        try source.start()

        while !reachedEnd {
            let shouldContinue = try autoreleasepool { () throws -> Bool in
                try Task.checkCancellation()
                guard let sample = source.next() else { return false }
                try Task.checkCancellation()

                guard let description = sample.formatDescription,
                      let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else {
                    throw LuttyError.message("Decoded audio buffer is missing its format description.")
                }
                try validateFloatInterleavedFormat(format, expectedRate: sampleRate, expectedChannels: channels)

                let bufferStart = try frameIndex(of: sample.presentationTimeStamp, sampleRate: sampleRate)
                try sample.withAudioBufferList { buffers, _ in
                    guard buffers.count == 1,
                          let first = buffers.first,
                          Int(first.mNumberChannels) == channels else {
                        throw LuttyError.message("Expected interleaved Float32 PCM during Match Audio profiling.")
                    }
                    let bytesPerFrame = channels * MemoryLayout<Float>.size
                    let availableFrames = min(sample.numSamples, Int(first.mDataByteSize) / bytesPerFrame)
                    guard availableFrames > 0, let rawData = first.mData else { return }

                    if bufferStart >= frameRange.upperBound {
                        reachedEnd = true
                        return
                    }
                    let bufferEnd = bufferStart + Int64(availableFrames)
                    if bufferEnd <= cursor { return }
                    if bufferStart > cursor {
                        let gapFrames = Int(min(bufferStart, frameRange.upperBound) - cursor)
                        try accumulator.appendSilence(frames: gapFrames)
                        cursor += Int64(gapFrames)
                        if cursor >= frameRange.upperBound {
                            reachedEnd = true
                            return
                        }
                    }

                    let skip = Int(cursor - bufferStart)
                    let take = Int(min(Int64(availableFrames - skip), frameRange.upperBound - cursor))
                    guard take > 0 else { return }

                    let floats = rawData.assumingMemoryBound(to: Float.self)
                    var offset = skip
                    var remaining = take
                    while remaining > 0 {
                        try Task.checkCancellation()
                        let chunk = min(remaining, Self.chunkFrames)
                        let slice = UnsafeBufferPointer(start: floats + offset * channels, count: chunk * channels)
                        accumulator.append(interleaved: slice)
                        offset += chunk
                        remaining -= chunk
                        cursor += Int64(chunk)
                    }
                    if cursor >= frameRange.upperBound {
                        reachedEnd = true
                    }
                }
                return !reachedEnd
            }
            if !shouldContinue { break }
        }

        try Task.checkCancellation()
        if let error = source.error { throw error }
        if !reachedEnd, !source.completed {
            throw LuttyError.message("Audio decoding stopped before reaching the end of the edited range.")
        }
        try boundaryMonitor?.check()

        if cursor < frameRange.upperBound {
            try accumulator.appendSilence(frames: Int(frameRange.upperBound - cursor))
        }
        return accumulator.finish()
    }

    // MARK: - Private streaming workers

    private struct TrackReadRequest: @unchecked Sendable {
        let asset: AVAsset
        let track: AVAssetTrack
        let delivery: AudioDeliveryFormat
        let boundaries: AudioEditing.BoundaryPlan
        let channelWeights: [Double]
        let readerTimeRange: CMTimeRange?
        let frameRange: Range<Int64>
        let voiceReplacements: [VoiceReplacementMixer.LoadedSource]
        let clipEndFrame: Int64
    }

    private struct RetimedReadRequest: @unchecked Sendable {
        let input: RetimedAudioExportInput
        let delivery: AudioDeliveryFormat
        let frameRange: Range<Int64>
        let voiceReplacements: [VoiceReplacementMixer.LoadedSource]
    }

    /// The takes heard in `range`, and those that meet its edges, which decide how the edges fade.
    private static func loadReplacements(_ replacements: [VoiceReplacement], in range: ResolvedEditedRange) async throws
        -> [VoiceReplacementMixer.LoadedSource] {
        try await VoiceReplacementMixer.load(replacements.filter {
            $0.start <= range.end.seconds && $0.end >= range.start.seconds
        })
    }

    private static func streamAssetTrack(
        _ request: TrackReadRequest,
        on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.match.profile")
    ) throws -> AudioMatchProfile {
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: request.asset)
        if let timeRange = request.readerTimeRange {
            reader.timeRange = timeRange
        }
        let output = AVAssetReaderAudioMixOutput(
            audioTracks: [request.track],
            audioSettings: request.delivery.decodeSettings
        )
        let boundaryMix = try AudioEditing.boundaryMix(for: request.track, plan: request.boundaries)
        output.audioMix = boundaryMix?.mix
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else {
            throw LuttyError.message("Could not decode the selected audio track.")
        }
        reader.add(output)
        var source: AudioSampleSource = AssetReaderAudioSource(reader: reader, output: output)
        if !request.voiceReplacements.isEmpty {
            let mixer = try VoiceReplacementMixer.prepare(request.voiceReplacements, rate: request.delivery.sampleRate,
                                                          channels: request.delivery.sourceChannels,
                                                          clipEndFrame: request.clipEndFrame)
            source = try VoiceReplacementSampleSource(inner: source, mixer: mixer, levels: request.boundaries.levels,
                                                      delivery: request.delivery)
        }
        return try measure(
            source: source,
            sampleRate: request.delivery.sampleRate,
            channels: request.delivery.sourceChannels,
            channelWeights: request.channelWeights,
            frameRange: request.frameRange,
            boundaryMonitor: boundaryMix?.monitor
        )
    }

    private static func streamRetimedRequest(
        _ request: RetimedReadRequest,
        on queue: isolated MediaReaderQueue = MediaReaderQueue("audio.match.profile")
    ) throws -> AudioMatchProfile {
        try Task.checkCancellation()
        var feed: AudioPreviewFeed = try request.input.makePlaybackFeed(delivery: request.delivery)
        if !request.voiceReplacements.isEmpty {
            let mixer = try VoiceReplacementMixer.prepare(request.voiceReplacements, rate: request.delivery.sampleRate,
                                                          channels: request.delivery.sourceChannels,
                                                          clipEndFrame: request.input.plan.totalFrames)
            feed = VoiceReplacementPreviewFeed(feed, mixer: mixer,
                                               levels: ShotLevelGain(request.input.plan.levels, rate: request.delivery.sampleRate),
                                               channels: request.delivery.sourceChannels)
        }
        return try streamRetimed(
            plan: request.input.plan,
            delivery: request.delivery,
            feed: feed,
            frameRange: request.frameRange
        )
    }

    /// The edited frames with sound, in order. Sound that transitions carry across a cut plays on from one shot into
    /// the next, so it is read in one go.
    private static func heardFrames(of plan: RetimedAudioPlan) -> [Range<Int64>] {
        let audible = plan.audible.map(\.edited)
        guard plan.voices != nil else { return audible }
        return audible.reduce(into: []) { spans, next in
            if let last = spans.last, last.upperBound == next.lowerBound {
                spans[spans.count - 1] = last.lowerBound..<next.upperBound
            } else {
                spans.append(next)
            }
        }
    }

    private static func streamRetimed(
        plan: RetimedAudioPlan,
        delivery: AudioDeliveryFormat,
        feed: AudioPreviewFeed,
        frameRange: Range<Int64>
    ) throws -> AudioMatchProfile {
        let weights = AudioMatchProfile.channelWeights(
            forLayoutData: delivery.sourceLayout,
            channelCount: delivery.sourceChannels
        )
        var accumulator = AudioMatchProfile.Accumulator(
            sampleRate: delivery.sampleRate,
            channels: delivery.sourceChannels,
            channelWeights: weights
        )
        var cursor = frameRange.lowerBound
        let channels = delivery.sourceChannels

        for heard in heardFrames(of: plan) {
            try Task.checkCancellation()
            if heard.upperBound <= cursor { continue }
            if heard.lowerBound >= frameRange.upperBound { break }
            // Gaps, freeze holds, and uncovered track leads/tails carry silence with no source branch.
            if heard.lowerBound > cursor {
                let leadingSilence = Int(min(heard.lowerBound, frameRange.upperBound) - cursor)
                try accumulator.appendSilence(frames: leadingSilence)
                cursor += Int64(leadingSilence)
                if cursor >= frameRange.upperBound { break }
            }

            let targetStart = max(cursor, heard.lowerBound)
            let targetEnd = min(frameRange.upperBound, heard.upperBound)
            guard targetStart < targetEnd else { continue }

            let reader = try feed.start(at: targetStart)
            defer {
                reader.prepareToRetire()
                reader.cancel()
            }

            while cursor < targetEnd {
                try Task.checkCancellation()
                var received = false
                let hasMore = try autoreleasepool {
                    try reader.next { samples, blockStart in
                        received = true
                        let available = samples.count / channels
                        guard available > 0, let base = samples.baseAddress else { return }
                        guard blockStart <= cursor else {
                            throw LuttyError.message("Retimed audio skipped frames inside an active run.")
                        }
                        let skip = Int(cursor - blockStart)
                        guard skip < available else { return }
                        let take = Int(min(Int64(available - skip), targetEnd - cursor))
                        guard take > 0 else { return }
                        let slice = UnsafeBufferPointer(start: base + skip * channels, count: take * channels)
                        accumulator.append(interleaved: slice)
                        cursor += Int64(take)
                    }
                }
                if !hasMore {
                    if cursor < targetEnd {
                        throw LuttyError.message("Retimed audio stopped before the edited end.")
                    }
                    break
                }
                if !received {
                    throw LuttyError.message("Retimed audio stopped before the edited end.")
                }
            }
        }

        if cursor < frameRange.upperBound {
            try accumulator.appendSilence(frames: Int(frameRange.upperBound - cursor))
        }
        return accumulator.finish()
    }

    // MARK: - Validation & rational sample-grid conversion

    private struct ResolvedEditedRange {
        let start: CMTime
        let end: CMTime
        let duration: CMTime
        let frameRange: Range<Int64>
        let totalFrames: Int64
    }

    private static func validateSelectedTrack(_ track: AVAssetTrack, in asset: AVAsset) throws {
        guard track.mediaType == .audio else {
            throw LuttyError.message("Match Audio requires an explicitly selected audio track.")
        }
        if let owner = track.asset, owner !== asset {
            throw LuttyError.message("Selected audio track does not belong to the provided asset.")
        }
    }

    private static func resolveEditedRange(
        _ editedRange: CMTimeRange?,
        duration: CMTime,
        sampleRate: Double
    ) throws -> ResolvedEditedRange {
        guard sampleRate.isFinite, sampleRate > 0 else {
            throw LuttyError.message("Match Audio requires a positive finite sample rate.")
        }
        guard TimelineTimeMath.isTimelineTime(duration), duration >= .zero else {
            throw LuttyError.message("Match Audio requires a valid, non-negative edited duration.")
        }
        let cleanDuration = CMTime(value: duration.value, timescale: duration.timescale)
        let totalFrames = try frameIndex(of: cleanDuration, sampleRate: sampleRate)
        guard totalFrames >= 0 else {
            throw LuttyError.message("Match Audio requires a non-negative edited duration.")
        }

        let start: CMTime
        let end: CMTime
        if let editedRange {
            guard editedRange.isValid,
                  !editedRange.isIndefinite,
                  TimelineTimeMath.isTimelineTime(editedRange.start),
                  TimelineTimeMath.isTimelineTime(editedRange.duration) else {
                throw LuttyError.message("Match Audio requires a valid, finite rational edited range.")
            }
            guard editedRange.start >= .zero, editedRange.duration >= .zero else {
                throw LuttyError.message("Match Audio edited range must be non-negative.")
            }
            let cleanStart = CMTime(value: editedRange.start.value, timescale: editedRange.start.timescale)
            let cleanSpan = CMTime(value: editedRange.duration.value, timescale: editedRange.duration.timescale)
            let computedEnd = TimelineTimeMath.add(cleanStart, cleanSpan)
            guard TimelineTimeMath.isExactTime(computedEnd) else {
                throw LuttyError.message("Match Audio edited range end is not exactly representable.")
            }
            guard cleanStart <= cleanDuration, computedEnd <= cleanDuration else {
                throw LuttyError.message("Match Audio edited range extends beyond the edited timeline duration.")
            }
            start = cleanStart
            end = computedEnd
        } else {
            start = .zero
            end = cleanDuration
        }

        let startFrame = try frameIndex(of: start, sampleRate: sampleRate)
        let endFrame = try frameIndex(of: end, sampleRate: sampleRate)
        guard startFrame >= 0, startFrame <= endFrame, endFrame <= totalFrames else {
            throw LuttyError.message("Match Audio edited range is outside the representable sample grid.")
        }
        guard endFrame - startFrame <= Int64(Int.max) else {
            throw LuttyError.message("Match Audio edited range exceeds representable frame count.")
        }

        return ResolvedEditedRange(
            start: start,
            end: end,
            duration: cleanDuration,
            frameRange: startFrame..<endFrame,
            totalFrames: totalFrames
        )
    }

    /// Half-away-from-zero conversion onto the absolute sample grid matching `RetimedAudioPlan`
    /// (for integer rates) and `AudioExportRenderer.frameIndex(of:rate:)` (with overflow checks).
    private static func frameIndex(of time: CMTime, sampleRate: Double) throws -> Int64 {
        guard TimelineTimeMath.isTimelineTime(time), sampleRate.isFinite, sampleRate > 0 else {
            throw LuttyError.message("Edited audio timestamp is not a valid finite timeline time.")
        }
        if let scale = Int32(exactly: sampleRate), scale > 0 {
            let timescale = Int64(time.timescale)
            let (whole, overflow) = (time.value / timescale).multipliedReportingOverflow(by: Int64(scale))
            guard !overflow else {
                throw LuttyError.message("Edited audio timestamp exceeds representable sample-grid bounds.")
            }
            // Both operands are smaller than 2^31, so the product fits safely in Int64.
            let fraction = (time.value % timescale) * Int64(scale)
            let remainder = fraction % timescale
            let adjustment: Int64 = abs(remainder) * 2 >= timescale ? remainder.signum() : 0
            let (sum, sumOverflow) = whole.addingReportingOverflow(fraction / timescale + adjustment)
            guard !sumOverflow else {
                throw LuttyError.message("Edited audio timestamp exceeds representable sample-grid bounds.")
            }
            return sum
        }
        let scaled = time.seconds * sampleRate
        guard scaled.isFinite,
              scaled >= Double(Int64.min / 2),
              scaled <= Double(Int64.max / 2) else {
            throw LuttyError.message("Edited audio timestamp exceeds representable sample-grid bounds.")
        }
        return Int64(scaled.rounded())
    }

    private static func validateFloatInterleavedFormat(
        _ format: AudioStreamBasicDescription,
        expectedRate: Double,
        expectedChannels: Int
    ) throws {
        let isFloat = (format.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isNonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let isBigEndian = (format.mFormatFlags & kAudioFormatFlagIsBigEndian) != 0
        guard format.mFormatID == kAudioFormatLinearPCM,
              isFloat,
              !isNonInterleaved,
              !isBigEndian,
              format.mBitsPerChannel == 32,
              format.mSampleRate == expectedRate,
              Int(format.mChannelsPerFrame) == expectedChannels else {
            throw LuttyError.message("Unexpected decoded PCM format during Match Audio profiling.")
        }
    }

    private static func hasAudioOverlap(
        for track: AVAssetTrack,
        trackRange: CMTimeRange,
        rangeStart: CMTime,
        rangeEnd: CMTime
    ) -> Bool {
        guard rangeStart < rangeEnd else { return false }
        if let compositionTrack = track as? AVCompositionTrack {
            return compositionTrack.segments.contains { segment in
                guard !segment.isEmpty else { return false }
                let target = segment.timeMapping.target
                return target.duration > .zero && target.end > rangeStart && target.start < rangeEnd
            }
        }
        if TimelineTimeMath.isTimelineTime(trackRange.start),
           TimelineTimeMath.isTimelineTime(trackRange.duration),
           trackRange.duration >= .zero {
            if trackRange.duration == .zero { return false }
            let trackEnd = TimelineTimeMath.add(trackRange.start, trackRange.duration)
            if TimelineTimeMath.isExactTime(trackEnd) {
                return trackEnd > rangeStart && trackRange.start < rangeEnd
            }
        }
        return true
    }

    private static func silentProfile(delivery: AudioDeliveryFormat, frameCount: Int) -> AudioMatchProfile {
        AudioMatchProfile(
            sampleRate: delivery.sampleRate,
            channelCount: delivery.sourceChannels,
            frameCount: frameCount,
            clipClass: .silent
        )
    }
}
