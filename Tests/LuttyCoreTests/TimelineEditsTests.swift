import AVFoundation
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Test(.fastTest, .timeLimit(.minutes(1))) func timelineSplitsMapToSourceAfterRippleDeletion() throws {
    let sourceDuration = 12.0
    var edits = TimelineEdits()
    #expect(edits.rippleDelete)
    let splitAtThree = edits.split(at: 3, sourceDuration: sourceDuration)
    let middle = try #require(splitAtThree)
    let splitAtSeven = edits.split(at: 7, sourceDuration: sourceDuration)
    let last = try #require(splitAtSeven)

    let deleted = edits.delete(segmentID: middle, sourceDuration: sourceDuration)
    #expect(deleted)
    #expect(edits.segments(sourceDuration: sourceDuration).last?.id == last)
    #expect(edits.duration(sourceDuration: sourceDuration) == 8)
    #expect(edits.sourceTime(at: 3, sourceDuration: sourceDuration) == 7)
    #expect(edits.sourceTime(at: 8, sourceDuration: sourceDuration) == 12)
    #expect(edits.editedTime(forSourceTime: 8, sourceDuration: sourceDuration) == 4)
    #expect(edits.editedTime(forSourceTime: 4, sourceDuration: sourceDuration) == nil)
    let existingCut = edits.split(at: 3, sourceDuration: sourceDuration)
    #expect(existingCut == nil)

    let splitAfterRipple = edits.split(at: 4, sourceDuration: sourceDuration)
    let next = try #require(splitAfterRipple)
    #expect(edits.segments(sourceDuration: sourceDuration).last?.sourceStart == 8)
    #expect(edits.segments(sourceDuration: sourceDuration).last?.id == next)
    let encoded = try JSONEncoder().encode(edits)
    #expect(try JSONDecoder().decode(TimelineEdits.self, from: encoded) == edits)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func timelineCanKeepAndThenCloseAGap() throws {
    let sourceDuration = 12.0
    var edits = TimelineEdits()
    let splitAtThree = edits.split(at: 3, sourceDuration: sourceDuration)
    let middle = try #require(splitAtThree)
    edits.split(at: 7, sourceDuration: sourceDuration)
    edits.rippleDelete = false

    let gapCreated = edits.delete(segmentID: middle, sourceDuration: sourceDuration)
    #expect(gapCreated)
    #expect(edits.duration(sourceDuration: sourceDuration) == 12)
    #expect(edits.isGap(at: 3, sourceDuration: sourceDuration))
    #expect(edits.sourceTime(at: 5, sourceDuration: sourceDuration) == nil)
    #expect(edits.sourceTime(at: 7, sourceDuration: sourceDuration) == 7)
    let splitInGap = edits.split(at: 5, sourceDuration: sourceDuration)
    #expect(splitInGap == nil)
    let gapDeletedWithoutRipple = edits.delete(segmentID: middle, sourceDuration: sourceDuration)
    #expect(!gapDeletedWithoutRipple)

    edits.rippleDelete = true
    let gapClosed = edits.delete(segmentID: middle, sourceDuration: sourceDuration)
    #expect(gapClosed)
    #expect(edits.duration(sourceDuration: sourceDuration) == 8)
    edits.reset()
    #expect(edits == TimelineEdits())
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1))) func composedVideoKeepsNonRippleTrailingGap() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "trailing-gap.mp4")
    try await writeTestVideo(to: file)
    let original = AVURLAsset(url: file)
    let sourceDuration = try await original.load(.duration).seconds
    var edits = TimelineEdits()
    edits.rippleDelete = false
    let split = edits.split(at: sourceDuration / 2, sourceDuration: sourceDuration)
    let last = try #require(split)
    let gapCreated = edits.delete(segmentID: last, sourceDuration: sourceDuration)
    #expect(gapCreated)
    #expect(edits.isGap(at: sourceDuration, sourceDuration: sourceDuration))

    let withGap = try await edits.asset(from: file)
    let gapDuration = try await withGap.load(.duration).seconds
    #expect(abs(gapDuration - sourceDuration) < 0.001)

    edits.rippleDelete = true
    let gapClosed = edits.delete(segmentID: last, sourceDuration: sourceDuration)
    #expect(gapClosed)
    let shortened = try await edits.asset(from: file)
    let shortenedDuration = try await shortened.load(.duration).seconds
    #expect(abs(shortenedDuration - sourceDuration / 2) < 0.001)
}

@Test(.fastTest, .timeLimit(.minutes(1))) func cachedSegmentLookupPreservesCutAndEndBoundaries() {
    var edits = TimelineEdits()
    for time in [1.0, 2, 3, 4] {
        let split = edits.split(at: time, sourceDuration: 5)
        #expect(split != nil)
    }
    let original = edits.segments(sourceDuration: 5)
    let removed = edits.delete(segmentID: original[1].id, sourceDuration: 5)
    #expect(removed)
    edits.rippleDelete = false
    let createdGap = edits.delete(segmentID: original[3].id, sourceDuration: 5)
    #expect(createdGap)
    let segments = edits.segments(sourceDuration: 5)
    for segment in segments {
        #expect(TimelineSegment.containing(segment.start, in: segments) == segment)
        #expect(TimelineSegment.containing(segment.end.nextDown, in: segments) == segment)
    }
    #expect(segments.last?.id == original.last?.id)
    #expect(TimelineSegment.containing(4, in: segments) == segments.last)
    for time in [-1.0, 4.nextUp, .infinity, .nan] {
        #expect(TimelineSegment.containing(time, in: segments) == nil)
    }
    #expect(TimelineSegment.containing(0, in: []) == nil)
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func trailingRippleBoundaryIsExclusiveInFrameCapture() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let source = directory.appending(path: "ripple-capture.mp4")
    // Keep frames 3 through 5. Only the last kept frame is white.
    try await writeTestVideo(to: source, frameRate: .rate24, frameCount: 9) { frame in
        frame == 5 ? (255, 255, 255) : (0, 0, 0)
    }

    let sourceDuration = 9.0 / 24
    var grade = Grade()
    let firstCut = grade.timeline.split(at: 3.0 / 24, sourceDuration: sourceDuration)
    try #require(firstCut != nil)
    let secondCut = grade.timeline.split(at: 6.0 / 24, sourceDuration: sourceDuration)
    let trailing = try #require(secondCut)
    let leading = try #require(grade.timeline.segments(sourceDuration: sourceDuration).first?.id)
    let removedLeading = grade.timeline.delete(segmentID: leading, sourceDuration: sourceDuration)
    let removedTrailing = grade.timeline.delete(segmentID: trailing, sourceDuration: sourceDuration)
    try #require(removedLeading && removedTrailing)

    let engine = GradeEngine()
    let end = 3.0 / 24
    #expect(grade.timeline.sourceTime(at: end, sourceDuration: sourceDuration) == 6.0 / 24)
    let frame = try await engine.editedVideoFrame(from: source, at: end, with: grade)
    #expect(frame.time == end)
    var pixel = [UInt8](repeating: 0, count: 4)
    pixel.withUnsafeMutableBytes { buffer in
        engine.context.render(frame.image, toBitmap: buffer.baseAddress!, rowBytes: 4,
                              bounds: CGRect(x: 32, y: 18, width: 1, height: 1),
                              format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    #expect(pixel[0] > 220)
}
