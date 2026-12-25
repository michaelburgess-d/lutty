import CoreImage
import CoreMedia
import Foundation

public extension GradeEngine {
    func captureVideoFrame(from source: URL, at seconds: Double, with grade: Grade) async throws -> VideoPreviewFrame {
        let frame = try await editedVideoFrameWithHDR(from: source, at: seconds, with: grade)
        return try await renderCapturedFrame(frame, from: source, with: grade)
    }

    func captureVideoFrame(from source: URL, at time: CMTime, with grade: Grade) async throws -> VideoPreviewFrame {
        let frame = try await editedVideoFrameWithHDR(from: source, at: time, with: grade)
        return try await renderCapturedFrame(frame, from: source, with: grade)
    }

    /// `timeline` is a loaded timeline of `source`, so a batch of frames opens the file once.
    package func captureVideoFrame(from source: URL, at time: CMTime, with grade: Grade,
                                   timeline: VideoFrameTimeline) async throws -> VideoPreviewFrame {
        let frame = try await editedVideoFrameWithHDR(from: source, at: time, with: grade, timeline: timeline)
        return try await renderCapturedFrame(frame, from: source, with: grade)
    }

    private func renderCapturedFrame(
        _ frame: (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?, hasHDRTransfer: Bool),
        from source: URL,
        with grade: Grade
    ) async throws -> VideoPreviewFrame {
        let replacementSession = try await PictureReplacementRenderer.openForExport(
            of: grade, clipURL: source, clipHasHDRTransfer: frame.hasHDRTransfer
        )
        defer { replacementSession?.close() }

        var decision: Grade
        if frame.isGap {
            var gap = Grade()
            gap.crop = grade.crop
            gap.cropRectangle = grade.cropRectangle
            gap.customCropRatio = grade.customCropRatio
            gap.geometry = grade.geometry
            gap.stabilisation.enabled = false
            gap.stabilisationSolution = nil
            gap.textOverlays = grade.textOverlays
            gap.textTokenContext = grade.textTokenContext
            if gap.textTokenContext == nil,
               gap.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                let metadata = try? await MediaMetadataReader.read(source)
                try Task.checkCancellation()
                gap.textTokenContext = TextTokenContext(source: source, metadata: metadata)
            }
            decision = gap
        } else {
            decision = try await preparedGrade(for: source, with: grade)
            decision.pictureReplacementSession = replacementSession
        }
        let sourceIsHDR = !frame.isGap && ViewerSurface.isHighDynamicRange(
            sourceIsTaggedHDR: frame.hasHDRTransfer,
            input: decision.input
        )
        let rendered = render(
            frame.image,
            with: decision,
            at: frame.time,
            pictureOwner: frame.pictureOwner,
            sourceTime: frame.isGap ? .invalid : frame.sourceTime,
            sourceIsHDR: sourceIsHDR
        )
        try replacementSession?.checkFailure()
        return VideoPreviewFrame(image: rendered, time: frame.time)
    }

    /// Full-resolution source pixels and edited time, before grading or overlay compositing.
    func editedVideoFrame(from source: URL, at seconds: Double, with grade: Grade) async throws
        -> (image: CIImage, time: Double, isGap: Bool) {
        let frame = try await editedVideoFrameWithSourceTime(from: source, at: seconds, with: grade)
        return (frame.image, frame.time, frame.isGap)
    }

    /// Full-resolution source pixels, edited time, gap flag, and owning source `Section.id`.
    package func editedVideoFrameWithOwner(from source: URL, at seconds: Double, with grade: Grade) async throws
        -> (image: CIImage, time: Double, isGap: Bool, pictureOwner: UUID?) {
        let frame = try await editedVideoFrameWithSourceTime(from: source, at: seconds, with: grade)
        return (frame.image, frame.time, frame.isGap, frame.pictureOwner)
    }

    /// Full-resolution source pixels, edited time, gap flag, and owning source `Section.id` at an exact `CMTime`.
    package func editedVideoFrameWithOwner(from source: URL, at time: CMTime, with grade: Grade) async throws
        -> (image: CIImage, time: Double, isGap: Bool, pictureOwner: UUID?) {
        let frame = try await editedVideoFrameWithSourceTime(from: source, at: time, with: grade)
        return (frame.image, frame.time, frame.isGap, frame.pictureOwner)
    }

    /// Full-resolution source pixels, edited time, decoded source `CMTime`, gap flag, and owning source `Section.id`.
    package func editedVideoFrameWithSourceTime(from source: URL, at seconds: Double, with grade: Grade) async throws
        -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?) {
        let frame = try await editedVideoFrameWithHDR(from: source, at: seconds, with: grade)
        return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner)
    }

    package func editedVideoFrameWithHDR(from source: URL, at seconds: Double, with grade: Grade) async throws
        -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?, hasHDRTransfer: Bool) {
        guard Self.isVideo(source), seconds.isFinite else { throw LuttyError.message("Select a video frame.") }
        if grade.timeline.hasRetimeEdits {
            let timeline = try await VideoFrameTimeline.load(from: source)
            let segments = try await timeline.retimedSegments(for: grade.timeline)
            let frame = try await timeline.retimedFrameWithOwner(
                at: seconds, segments: segments, input: grade.input,
                conformedFrameRate: grade.timeline.conformedFrameRate
            )
            return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner, timeline.hasHDRTransfer)
        }
        let timeline = try await VideoFrameTimeline.load(from: source)
        let segments = try await timeline.snappedSegments(for: grade.timeline)
        if !grade.timeline.changesPlayback {
            let cursor = min(max(0, seconds), timeline.duration)
            let frame = try await timeline.frameWithTimestamp(at: cursor, input: grade.input)
            let owner = ShotFrameOwner.sectionID(at: frame.time, in: segments, mode: .point)
            return (frame.image, frame.time.seconds, frame.time, false, owner, timeline.hasHDRTransfer)
        }
        guard let end = segments.last?.endTime else { throw LuttyError.message("The video has no playable frame.") }
        let cursorSeconds = min(max(0, seconds), end.seconds)
        let index = segments.firstIndex { $0.start <= cursorSeconds && cursorSeconds < $0.end } ?? (segments.count - 1)
        let segment = segments[index]
        let cursorTime: CMTime
        if cursorSeconds == segment.start {
            cursorTime = segment.startTime
        } else if cursorSeconds == segment.end {
            cursorTime = segment.endTime
        } else {
            let rational = TimelineEdits.roundedTime(cursorSeconds)
            if rational.isNumeric, rational.seconds == cursorSeconds,
               segment.startTime <= rational, rational < segment.endTime {
                cursorTime = rational
            } else {
                let nano = TimelineEdits.roundedTime(cursorSeconds, scale: 1_000_000_000)
                    + CMTime(value: 1, timescale: 1_000_000_000)
                let upper = segment.endTime - CMTime(value: 1, timescale: 1_000_000_000)
                let bounded = upper > segment.startTime ? min(nano, upper) : segment.startTime
                cursorTime = max(segment.startTime, bounded)
            }
        }
        let frame = try await unretimedEditedVideoFrameWithSourceTime(
            timeline: timeline,
            segments: segments,
            cursor: cursorTime,
            reportedTime: cursorSeconds,
            input: grade.input
        )
        return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner, timeline.hasHDRTransfer)
    }

    /// Full-resolution source pixels, edited time, decoded source `CMTime`, gap flag, and owning source `Section.id` at an exact `CMTime`.
    package func editedVideoFrameWithSourceTime(from source: URL, at time: CMTime, with grade: Grade) async throws
        -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?) {
        let frame = try await editedVideoFrameWithHDR(from: source, at: time, with: grade)
        return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner)
    }

    package func editedVideoFrameWithHDR(from source: URL, at time: CMTime, with grade: Grade,
                                         timeline loaded: VideoFrameTimeline? = nil) async throws
        -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?, hasHDRTransfer: Bool) {
        guard Self.isVideo(source), TimelineTimeMath.isTimelineTime(time) else {
            throw LuttyError.message("Select a video frame.")
        }
        let timeline: VideoFrameTimeline
        if let loaded, !grade.timeline.hasRetimeEdits {
            timeline = loaded
        } else {
            // Retimed frames can depend on the ones a timeline synthesized before them, so each starts afresh.
            timeline = try await VideoFrameTimeline.load(from: source)
        }
        if grade.timeline.hasRetimeEdits {
            let segments = try await timeline.retimedSegments(for: grade.timeline)
            let frame = try await timeline.retimedFrameWithOwner(
                at: time, segments: segments, input: grade.input,
                conformedFrameRate: grade.timeline.conformedFrameRate
            )
            return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner, timeline.hasHDRTransfer)
        }
        let segments = try await timeline.snappedSegments(for: grade.timeline)
        if !grade.timeline.changesPlayback {
            let cursor = min(max(.zero, time), timeline.durationTime)
            let frame = try await timeline.frameWithTimestamp(at: cursor, input: grade.input)
            let owner = ShotFrameOwner.sectionID(at: frame.time, in: segments, mode: .point)
            return (frame.image, frame.time.seconds, frame.time, false, owner, timeline.hasHDRTransfer)
        }
        guard let end = segments.last?.endTime else { throw LuttyError.message("The video has no playable frame.") }
        let cursor = min(max(.zero, time), end)
        let frame = try await unretimedEditedVideoFrameWithSourceTime(
            timeline: timeline,
            segments: segments,
            cursor: cursor,
            reportedTime: cursor.seconds,
            input: grade.input
        )
        return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner, timeline.hasHDRTransfer)
    }

    private func unretimedEditedVideoFrameWithSourceTime(
        timeline: VideoFrameTimeline,
        segments: [TimelineSegment],
        cursor: CMTime,
        reportedTime: Double,
        input: InputProfile
    ) async throws -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?) {
        let index = segments.firstIndex { $0.startTime <= cursor && cursor < $0.endTime } ?? (segments.count - 1)
        let segment = segments[index]
        if !segment.isGap {
            let requestedTime: CMTime
            if cursor == segment.startTime {
                requestedTime = segment.sourceStartTime
            } else if cursor == segment.endTime {
                requestedTime = segment.sourceEndTime
            } else {
                requestedTime = segment.sourceTime(at: cursor)
            }
            let displayedTime = try await timeline.steppedTimestamp(from: requestedTime, by: 0)
            // The right edge is exclusive. At a trailing ripple cut, the frame at the
            // section's end can still exist in the source, but it is no longer visible.
            let sourceTime: CMTime
            if displayedTime >= segment.sourceEndTime {
                sourceTime = try await timeline.steppedTimestamp(from: displayedTime, by: -1)
            } else if displayedTime < segment.sourceStartTime,
                      index == 0 || segments[index - 1].isGap || segments[index - 1].sourceEndTime != segment.sourceStartTime {
                sourceTime = try await timeline.steppedTimestamp(from: displayedTime, by: 1)
            } else {
                sourceTime = displayedTime
            }
            let frame = try await timeline.frameWithTimestamp(at: sourceTime, input: input)
            let owner: UUID
            let ownerSegment: TimelineSegment
            if frame.time < segment.sourceStartTime, index > 0, !segments[index - 1].isGap,
               segments[index - 1].sourceEndTime == segment.sourceStartTime {
                ownerSegment = segments[index - 1]
                owner = ownerSegment.sectionID
            } else {
                ownerSegment = segment
                owner = segment.sectionID
            }
            return (frame.image, ownerSegment.editedTime(forSourceTime: frame.time).seconds, frame.time, false, owner)
        }

        let first = try await timeline.frame(at: 0, input: input)
        let black = CIImage(color: .black).cropped(to: first.image.extent)
        return (black, reportedTime, nil, true, nil)
    }

    func writeCapturedFrame(_ image: CIImage, to destination: URL) throws {
        let ext = destination.pathExtension.lowercased()
        guard ["png", "jpg", "jpeg"].contains(ext) else { throw LuttyError.message("Save the frame as PNG or JPEG.") }
        let folder = try ExportStaging(beside: destination)
        defer { folder.finish() }
        let staging = folder.url.appending(path: "frame.\(ext)")
        try folder.requireUnused(staging)
        let dithered = ExportDither.apply8Bit(image, seed: 0)
        if ext == "png" {
            try context.writePNGRepresentation(of: dithered.withoutFileDetails, to: staging, format: .RGBA8, colorSpace: Self.sRGB)
        } else {
            try context.writeJPEGRepresentation(of: dithered.withoutFileDetails, to: staging, colorSpace: Self.sRGB)
        }
        try folder.recordWritten(staging)
        try folder.publish(staging, to: destination)
    }
}
