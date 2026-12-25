@preconcurrency import AVFoundation
import Foundation

/// The native preview carrier uses the guarded writer's source cuts and edited clock.
package struct RetimedPlaybackCarrier: @unchecked Sendable {
    // Playback clients install the replacing mix via `replacingAudio` whenever the carrier is audible.
    package let composition: AVComposition
    let original: AVURLAsset
    package let playbackSource: AudioEditing.PlaybackSource
    package let duration: CMTime
    package let snappedSegments: [TimelineSegment]

    private let audioTrackIDs: Set<CMPersistentTrackID>
    private let frameStep: CMTime
    private let pictureRanges: [CMTimeRange]

    package init(_ url: URL, timeline: TimelineEdits) async throws {
        let original = try await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
        try await self.init(original: original, timeline: timeline)
    }

    package init(original: AVURLAsset, timeline: TimelineEdits) async throws {
        try Task.checkCancellation()
        guard let video = try await original.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let sourceDuration = try await original.load(.duration)
        let (nominalRate, minimum, scale) = try await video.load(.nominalFrameRate, .minFrameDuration, .naturalTimeScale)
        let fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
        let nativeStep = ExportVideoSource.resolvedFrameDuration(minFrameDuration: minimum, timeScale: scale, fps: fps)
        frameStep = timeline.conformedFrameRate?.frameDuration
            ?? FrameRate.resolve(sourceFPS: fps, acceptedRates: nil, frameDuration: nativeStep).rate.frameDuration
        let segments = try await timeline.snappedSegments(sourceDuration: sourceDuration, track: video)
        guard let end = segments.last?.endTime, end > .zero else {
            throw LuttyError.message("The retimed playback timeline is empty.")
        }
        guard segments.allSatisfy({ segment in
            [segment.startTime, segment.endTime, segment.sourceStartTime, segment.sourceEndTime]
                .allSatisfy { TimelineTimeMath.isTimelineTime($0) && !$0.hasBeenRounded }
        }) else {
            throw LuttyError.message("The native playback carrier requires exact timeline boundaries.")
        }

        let transitions = timeline.resolvedTransitions(segments: segments, sourceDuration: sourceDuration)
        let carrier = AVMutableComposition()
        pictureRanges = try await Self.insertPicture(from: video, segments: segments, into: carrier)
        var originalTracks: [CMPersistentTrackID: AVAssetTrack] = [:]
        for audio in try await original.loadTracks(withMediaType: .audio) {
            try Task.checkCancellation()
            if let track = try await Self.insertAudio(from: audio, segments: segments, transitions: transitions, end: end,
                                                         into: carrier) {
                originalTracks[track.trackID] = audio
            }
        }
        guard let composition = carrier.copy() as? AVComposition, try await composition.load(.duration) == end else {
            throw LuttyError.message("The native composition could not preserve the retimed playback duration.")
        }
        try Task.checkCancellation()
        MediaFormats.retainVideoLease(from: original, in: composition)
        self.composition = composition
        self.original = original
        duration = end
        snappedSegments = segments
        audioTrackIDs = Set(originalTracks.keys)
        playbackSource = AudioEditing.PlaybackSource(retimedCarrier: composition, original: original,
                                                     snappedSegments: segments, transitions: transitions,
                                                     originalTracksByCarrierID: originalTracks)
    }

    /// One track's edited sound on its own, for a player that shows its picture elsewhere. `end` is where the sound
    /// stops. Nil when none of the track is heard.
    package static func sound(of audio: AVAssetTrack, in original: AVURLAsset, timeMap: TimelineTimeMap)
        async throws -> (composition: AVComposition, source: AudioEditing.PlaybackSource, end: CMTime)? {
        let carrier = AVMutableComposition()
        guard let track = try await insertAudio(from: audio, segments: timeMap.segments, transitions: timeMap.transitions,
                                                end: timeMap.editedDuration, into: carrier) else { return nil }
        guard let composition = carrier.copy() as? AVComposition,
              let end = track.segments.last(where: { !$0.isEmpty })?.timeMapping.target.end else {
            throw LuttyError.message("Could not create a native playback carrier track.")
        }
        MediaFormats.retainVideoLease(from: original, in: composition)
        let source = AudioEditing.PlaybackSource(retimedCarrier: composition, original: original,
                                                 snappedSegments: timeMap.segments, transitions: timeMap.transitions,
                                                 originalTracksByCarrierID: [track.trackID: audio])
        return (composition, source, end)
    }

    package func steppedTime(from time: CMTime, by frames: Int) -> CMTime? {
        TimelineTimeMath.steppedOutputTime(from: time, by: frames, end: duration, step: frameStep)
    }

    package func isPictureGap(at seconds: Double) -> Bool {
        let time = min(max(0, seconds), duration.seconds)
        if TimelineSegment.containing(time, in: snappedSegments)?.isGap == true { return true }
        return !pictureRanges.contains {
            $0.start.seconds <= time && (time < $0.end.seconds || time == duration.seconds && $0.end == duration)
        }
    }

    package func isPictureGap(at time: CMTime) -> Bool {
        guard TimelineTimeMath.isTimelineTime(time) else { return true }
        let clamped = min(max(.zero, time), duration)
        if TimelineSegment.containing(clamped, in: snappedSegments)?.isGap == true { return true }
        return !pictureRanges.contains {
            $0.start <= clamped && (clamped < $0.end || (clamped == duration && $0.end == duration))
        }
    }

    /// Attach this item to the player only after assembly returns. Keep the session for DSP updates.
    @MainActor
    package func makePlayerItem(edits: AudioEdits, analysis: AudioEditing.LoudnessAnalysis? = nil,
                                startingAt: CMTime = .zero)
        async throws -> (item: AVPlayerItem, audioSession: AudioEditing.PlaybackSession?) {
        let audio = try await replacingAudio(edits: edits, analysis: analysis, startingAt: startingAt)
        try Task.checkCancellation()
        let item = AVPlayerItem(asset: composition)
        item.audioMix = audio?.mix
        return (item, audio?.session)
    }

    /// `levels` are the shots' volumes when they changed since the carrier was built.
    package func replacingAudio(edits: AudioEdits, levels: ShotLevels? = nil, analysis: AudioEditing.LoudnessAnalysis? = nil,
                        waitsForRenderer: Bool = false, startingAt: CMTime = .zero)
        async throws -> (mix: AVAudioMix, session: AudioEditing.PlaybackSession)? {
        try Task.checkCancellation()
        let audio = try await AudioEditing.playbackSession(for: playbackSource, edits: edits,
                                                           levels: levels ?? ShotLevels(segments: snappedSegments),
                                                           analysis: analysis,
                                                           waitsForRenderer: waitsForRenderer, startingAt: startingAt)
        try Task.checkCancellation()
        let parameters = audio?.mix.inputParameters ?? []
        guard Set(parameters.map(\.trackID)) == audioTrackIDs,
              parameters.allSatisfy({ $0.audioTapProcessor != nil }) else {
            throw LuttyError.message("The retimed playback item requires a replacing tap on every carrier audio track.")
        }
        return audio
    }

    private static func insertPicture(from source: AVAssetTrack, segments: [TimelineSegment],
                                      into carrier: AVMutableComposition) async throws -> [CMTimeRange] {
        let (range, nativeEdits, transform, minFrameDuration, nominalFrameRate) = try await source.load(
            .timeRange, .segments, .preferredTransform, .minFrameDuration, .nominalFrameRate)
        let media = nativeEdits.isEmpty ? [CMTimeMapping(source: range, target: range)]
            : nativeEdits.filter { !$0.isEmpty }.map(\.timeMapping)
        let leadingSpan = LeadingPicture.span(
            of: source,
            timeRange: range,
            segments: nativeEdits,
            minFrameDuration: minFrameDuration,
            nominalFrameRate: nominalFrameRate
        )
        let track = try await addTrack(like: source, to: carrier)
        track.preferredTransform = transform

        var mediaIndex = media.startIndex
        var anchorSource: CMTimeRange?
        for segment in segments {
            try Task.checkCancellation()
            guard !segment.isGap else { continue }
            while mediaIndex < media.endIndex, media[mediaIndex].target.end <= segment.sourceStartTime {
                mediaIndex += 1
            }
            if segment.kind == .freeze {
                let held: CMTimeRange
                if segment.sourceStartTime == .zero, let leadingSpan {
                    held = CMTimeRange(start: leadingSpan.firstStart, end: leadingSpan.firstEnd)
                } else {
                    let edit = mediaIndex < media.endIndex ? media[mediaIndex] : nil
                    held = try holdRange(at: segment.sourceStartTime, in: edit, of: source)
                }
                try insertPicture(held, from: source, at: segment.startTime, endingAt: segment.endTime, on: track)
                if anchorSource == nil { anchorSource = held }
            } else {
                let cut = CMTimeRange(start: segment.sourceStartTime, end: segment.sourceEndTime)
                for edit in media[mediaIndex...] {
                    try Task.checkCancellation()
                    guard edit.target.start < cut.end else { break }
                    let available = cut.intersection(edit.target).intersection(range)
                    guard available.isValid, available.duration > .zero else { continue }
                    var remainder = available
                    if segment.sourceStartTime == .zero,
                       let leadingSpan,
                       available.start <= leadingSpan.firstStart,
                       leadingSpan.firstStart < available.end,
                       (track.segments.last?.timeMapping.target.end ?? .zero) <= segment.startTime {
                        let firstEnd = min(leadingSpan.firstEnd, available.end)
                        let firstEditedEnd = segment.editedTime(forSourceTime: firstEnd)
                        if firstEnd > leadingSpan.firstStart,
                           TimelineTimeMath.isExactTime(firstEditedEnd),
                           firstEditedEnd > segment.startTime {
                            let firstRange = CMTimeRange(start: leadingSpan.firstStart, end: firstEnd)
                            try insertPicture(firstRange, from: source, at: segment.startTime,
                                              endingAt: firstEditedEnd, on: track)
                            if anchorSource == nil { anchorSource = firstRange }
                            remainder = CMTimeRange(start: firstEnd, end: available.end)
                        }
                    }
                    guard remainder.isValid, remainder.duration > .zero else { continue }
                    if segment.ramp != nil {
                        try insertRampedPicture(remainder, in: segment, from: source, on: track)
                    } else {
                        try insertPicture(remainder, from: source, at: segment.editedTime(forSourceTime: remainder.start),
                                          endingAt: segment.editedTime(forSourceTime: remainder.end), on: track)
                    }
                    if anchorSource == nil { anchorSource = remainder }
                }
            }
        }
        guard let pictureEnd = track.segments.last?.timeMapping.target.end else {
            throw LuttyError.message("The native playback carrier has no picture samples.")
        }
        let pictureRanges = track.segments.filter { !$0.isEmpty }.map(\.timeMapping.target)
        guard let end = segments.last?.endTime, pictureEnd < end, let anchorSource else { return pictureRanges }
        // AVFoundation stops at the last nonempty edit. The viewer paints the full edited gap
        // black from the original picture ranges, which exclude this picture-only clock anchor.
        let gapDuration = TimelineTimeMath.offset(.zero, from: pictureEnd, to: end)
        let length = min(CMTime(value: 1, timescale: 30), gapDuration, anchorSource.duration)
        let anchorStart = TimelineTimeMath.offset(end, from: length, to: .zero)
        let anchor = CMTimeRange(start: anchorSource.start, duration: length)
        try insertPicture(anchor, from: source, at: anchorStart, endingAt: end, on: track)
        return pictureRanges
    }

    private static func insertRampedPicture(_ available: CMTimeRange, in segment: TimelineSegment,
                                            from source: AVAssetTrack, on track: AVMutableCompositionTrack) throws {
        let editedStart = segment.editedTime(forSourceTime: available.start)
        let editedEnd = segment.editedTime(forSourceTime: available.end)
        let editedSpan = (editedEnd - editedStart).seconds
        let sliceCount = min(120, max(2, Int((editedSpan * 24.0).rounded(.up))))
        let sourceSpan = available.duration.seconds
        var currentSource = available.start
        var currentEdited = editedStart
        for step in 1...sliceCount {
            let nextSource: CMTime
            let nextEdited: CMTime
            if step == sliceCount {
                nextSource = available.end
                nextEdited = editedEnd
            } else {
                let frac = Double(step) / Double(sliceCount)
                let candidateSource = TimelineTimeMath.add(available.start, TimelineEdits.roundedTime(frac * sourceSpan))
                let candidateEdited = segment.editedTime(forSourceTime: candidateSource)
                guard TimelineTimeMath.isExactTime(candidateSource), TimelineTimeMath.isExactTime(candidateEdited),
                      candidateSource > currentSource, candidateSource < available.end,
                      candidateEdited > currentEdited, candidateEdited < editedEnd else {
                    continue
                }
                nextSource = candidateSource
                nextEdited = candidateEdited
            }
            let sliceSource = CMTimeRange(start: currentSource, end: nextSource)
            guard sliceSource.duration > .zero, nextEdited > currentEdited else { continue }
            try insertPicture(sliceSource, from: source, at: currentEdited, endingAt: nextEdited, on: track)
            currentSource = nextSource
            currentEdited = nextEdited
        }
    }

    private static func insertPicture(_ range: CMTimeRange, from source: AVAssetTrack, at start: CMTime,
                                      endingAt end: CMTime, on track: AVMutableCompositionTrack) throws {
        let duration = TimelineTimeMath.offset(.zero, from: start, to: end)
        guard duration.isNumeric, !duration.hasBeenRounded, duration > .zero,
              start >= (track.segments.last?.timeMapping.target.end ?? .zero) else {
            throw LuttyError.message("A native playback picture range cannot be represented exactly.")
        }
        try track.insertTimeRange(range, of: source, at: start)
        if duration != range.duration {
            track.scaleTimeRange(CMTimeRange(start: start, duration: range.duration), toDuration: duration)
        }
        guard track.segments.last?.timeMapping.target.end == end else {
            throw LuttyError.message("The native composition changed a retimed picture boundary.")
        }
    }

    private static func holdRange(at start: CMTime, in edit: CMTimeMapping?, of track: AVAssetTrack) throws -> CMTimeRange {
        let unavailable = LuttyError.message("The native playback carrier could not identify one original sample for the hold at \(start.seconds) s.")
        guard let edit, edit.target.containsTime(start) else { throw unavailable }
        let mediaTime = CMTimeMapTimeFromRangeToRange(start, fromRange: edit.target, toRange: edit.source)
        guard let cursor = track.makeSampleCursor(presentationTimeStamp: mediaTime),
              edit.source.containsTime(cursor.presentationTimeStamp) else { throw unavailable }
        let pts = cursor.presentationTimeStamp
        guard CMTimeMapTimeFromRangeToRange(pts, fromRange: edit.source, toRange: edit.target) == start else {
            throw unavailable
        }

        // The next presentation timestamp defines the range even when decode order differs.
        // At the end of the source, the edit end is bounded by the final sample's own duration.
        let mediaEnd: CMTime
        if cursor.stepInPresentationOrder(byCount: 1) == 1 {
            mediaEnd = min(cursor.presentationTimeStamp, edit.source.end)
        } else {
            let sampleEnd = TimelineTimeMath.add(pts, cursor.currentSampleDuration)
            guard sampleEnd.isNumeric, !sampleEnd.hasBeenRounded else { throw unavailable }
            mediaEnd = min(sampleEnd, edit.source.end)
        }
        let end = CMTimeMapTimeFromRangeToRange(mediaEnd, fromRange: edit.source, toRange: edit.target)
        guard end.isNumeric, !end.hasBeenRounded, end > start, end <= edit.target.end else { throw unavailable }
        return CMTimeRange(start: start, end: end)
    }

    private static func insertAudio(from source: AVAssetTrack, segments: [TimelineSegment],
                                    transitions: [ResolvedTransitionSpan], end: CMTime,
                                    into carrier: AVMutableComposition) async throws -> AVMutableCompositionTrack? {
        let (range, descriptions) = try await source.load(.timeRange, .formatDescriptions)
        guard let description = descriptions.first, let format = AudioDeliveryFormat.preview(of: description) else {
            throw LuttyError.message("The native playback carrier requires a supported source audio format.")
        }
        let plan = try RetimedAudioPlan(segments: segments, trackRange: range, sampleRate: format.sampleRate,
                                        transitions: transitions)
        let audible = plan.audible
        guard plan.runs.contains(where: { $0.sourceFrames != nil }) else { return nil }

        let track = try await addTrack(like: source, to: carrier)
        func time(_ frame: Int64) -> CMTime { CMTime(value: frame, timescale: plan.sampleRate) }

        for (editedFrames, sourceFrames) in audible {
            let sourceCount = sourceFrames.upperBound - sourceFrames.lowerBound
            var start = editedFrames.lowerBound
            let runEnd = editedFrames.upperBound
            // Fill with the longest available 1× slice. The repetition count follows the
            // rate ratio, regardless of clip length. Allow extra slices for rounding at both edges.
            guard (runEnd - start - 1) / sourceCount < 32 else {
                throw LuttyError.message("A native playback audio run needs too many carrier edits.")
            }
            while start < runEnd {
                try Task.checkCancellation()
                let count = min(sourceCount, runEnd - start)
                let sliceEnd = min(end, time(start + count))
                let duration = TimelineTimeMath.offset(.zero, from: time(start), to: sliceEnd)
                guard duration.isNumeric, !duration.hasBeenRounded, duration > .zero else {
                    throw LuttyError.message("A native playback audio range cannot be represented exactly.")
                }
                let sourceRange = CMTimeRange(start: time(sourceFrames.lowerBound), duration: duration)
                try track.insertTimeRange(sourceRange, of: source, at: time(start))
                start += count
            }
        }

        // An input with an internal native edit may introduce an empty or scaled slice.
        // Require continuous 1× coverage wherever the replacement can emit PCM.
        let media = track.segments.filter { !$0.isEmpty }.map(\.timeMapping)
        var index = media.startIndex
        for (editedFrames, _) in audible {
            try Task.checkCancellation()
            var cursor = time(editedFrames.lowerBound)
            let runEnd = min(end, time(editedFrames.upperBound))
            while cursor < runEnd {
                while index < media.endIndex, media[index].target.end <= cursor { index += 1 }
                guard index < media.endIndex, media[index].target.start <= cursor,
                      media[index].source.duration == media[index].target.duration else {
                    throw LuttyError.message("Native audio edits interrupted a retimed playback carrier run.")
                }
                cursor = media[index].target.end
            }
        }
        let audioEnd = track.segments.last?.timeMapping.target.end ?? .zero
        try pad(track, from: audioEnd, to: end)
        return track
    }

    private static func addTrack(like source: AVAssetTrack, to carrier: AVMutableComposition)
        async throws -> AVMutableCompositionTrack {
        let (scale, enabled, language, extendedLanguage) = try await source.load(
            .naturalTimeScale, .isEnabled, .languageCode, .extendedLanguageTag)
        try Task.checkCancellation()
        guard let track = carrier.addMutableTrack(withMediaType: source.mediaType,
                                                   preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw LuttyError.message("Could not create a native playback carrier track.")
        }
        track.naturalTimeScale = scale
        track.isEnabled = enabled
        track.languageCode = language
        track.extendedLanguageTag = extendedLanguage
        return track
    }

    private static func pad(_ track: AVMutableCompositionTrack, from start: CMTime, to end: CMTime) throws {
        guard start < end else { return }
        let segments = track.segments + [AVCompositionTrackSegment(timeRange: CMTimeRange(start: start, end: end))]
        try track.validateSegments(segments)
        track.segments = segments
    }
}
