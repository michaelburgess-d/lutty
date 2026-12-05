import CoreImage
import CoreMedia
import Foundation

public extension GradeEngine {
    func captureVideoFrame(from source: URL, at seconds: Double, with grade: Grade) async throws -> VideoPreviewFrame {
        let frame = try await editedVideoFrameWithOwner(from: source, at: seconds, with: grade)
        let decision: Grade
        if frame.isGap {
            var gap = Grade()
            gap.crop = grade.crop
            gap.cropRectangle = grade.cropRectangle
            gap.customCropRatio = grade.customCropRatio
            gap.geometry = grade.geometry
            gap.textOverlays = grade.textOverlays
            decision = gap
        } else {
            decision = try await preparedGrade(for: source, with: grade)
        }
        return VideoPreviewFrame(
            image: render(frame.image, with: decision, at: frame.time, pictureOwner: frame.pictureOwner),
            time: frame.time
        )
    }

    /// Full-resolution source pixels and edited time, before grading or overlay compositing.
    func editedVideoFrame(from source: URL, at seconds: Double, with grade: Grade) async throws
        -> (image: CIImage, time: Double, isGap: Bool) {
        let frame = try await editedVideoFrameWithOwner(from: source, at: seconds, with: grade)
        return (frame.image, frame.time, frame.isGap)
    }

    /// Full-resolution source pixels, edited time, gap flag, and owning source `Section.id`.
    package func editedVideoFrameWithOwner(from source: URL, at seconds: Double, with grade: Grade) async throws
        -> (image: CIImage, time: Double, isGap: Bool, pictureOwner: UUID?) {
        guard Self.isVideo(source), seconds.isFinite else { throw LuttyError.message("Select a video frame.") }
        if grade.timeline.hasRetimeEdits {
            guard !MediaFormats.isMatroska(source) else {
                throw LuttyError.message("Retimed frame capture does not support MKV input.")
            }
            let timeline = try await VideoFrameTimeline.load(from: source)
            let segments = try await timeline.retimedSegments(for: grade.timeline)
            return try await timeline.retimedFrameWithOwner(at: seconds, segments: segments, input: grade.input)
        }
        let timeline = try await VideoFrameTimeline.load(from: source)
        let segments = try await timeline.snappedSegments(for: grade.timeline)
        if !grade.timeline.changesPlayback {
            let cursor = min(max(0, seconds), timeline.duration)
            let frame = try await timeline.frameWithTimestamp(at: cursor, input: grade.input)
            let owner = ShotFrameOwner.sectionID(at: frame.time, in: segments, mode: .point)
            return (frame.image, cursor, false, owner)
        }
        guard let end = segments.last?.end else { throw LuttyError.message("The video has no playable frame.") }
        let cursor = min(max(0, seconds), end)
        let index = segments.firstIndex { $0.start <= cursor && cursor < $0.end } ?? (segments.count - 1)
        let segment = segments[index]
        if !segment.isGap {
            let requestedTime = segment.sourceTime(at: cursor)
            let displayedTime = try await timeline.steppedTime(from: requestedTime, by: 0)
            // The right edge is exclusive. At a trailing ripple cut, the frame at the
            // section's end can still exist in the source, but it is no longer visible.
            let sourceTime: Double
            if displayedTime >= segment.sourceEnd {
                sourceTime = try await timeline.steppedTime(from: displayedTime, by: -1)
            } else if displayedTime < segment.sourceStart,
                      index == 0 || segments[index - 1].isGap || segments[index - 1].sourceEnd != segment.sourceStart {
                sourceTime = try await timeline.steppedTime(from: displayedTime, by: 1)
            } else {
                sourceTime = displayedTime
            }
            let frame = try await timeline.frameWithTimestamp(at: sourceTime, input: grade.input)
            let owner: UUID
            if frame.time < segment.sourceStartTime, index > 0, !segments[index - 1].isGap,
               segments[index - 1].sourceEndTime == segment.sourceStartTime {
                owner = segments[index - 1].sectionID
            } else {
                owner = segment.sectionID
            }
            return (frame.image, cursor, false, owner)
        }

        let first = try await timeline.frame(at: 0, input: grade.input)
        let black = CIImage(color: .black).cropped(to: first.image.extent)
        return (black, cursor, true, nil)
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
            try context.writePNGRepresentation(of: dithered, to: staging, format: .RGBA8, colorSpace: Self.sRGB)
        } else {
            try context.writeJPEGRepresentation(of: dithered, to: staging, colorSpace: Self.sRGB)
        }
        try folder.recordWritten(staging)
        try folder.publish(staging, to: destination)
    }
}
