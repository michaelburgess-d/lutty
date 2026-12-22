import AVFoundation
import CoreImage
import Foundation
import LuttyTestSupport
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
