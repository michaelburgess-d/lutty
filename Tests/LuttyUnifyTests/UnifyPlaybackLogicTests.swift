import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyUnify

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct UnifyPlaybackLogicTests {
    @Test func theLastPictureIsNeverSkipped() {
        // On time: the first picture not yet passed.
        #expect(UnifyLiveRun.frameOnTime(from: 3, clock: 0.5, fps: 30, frameCount: 60) == 15)
        #expect(UnifyLiveRun.frameOnTime(from: 20, clock: 0.5, fps: 30, frameCount: 60) == 20)
        // Too late for anything: the last picture, not past it.
        #expect(UnifyLiveRun.frameOnTime(from: 40, clock: 5, fps: 30, frameCount: 60) == 59)
        #expect(UnifyLiveRun.frameOnTime(from: 59, clock: 5, fps: 30, frameCount: 60) == 59)
    }

    @Test func fasterPlaybackStillEndsOnTheLastPicture() {
        func drawn(_ rate: Double, _ count: Int) -> [Int] {
            var frames: [Int] = []
            var frame = 0
            while frame < count {
                frames.append(frame)
                frame = UnifyLiveRun.frame(after: frame, rate: rate, frameCount: count)
            }
            return frames
        }
        #expect(drawn(1, 4) == [0, 1, 2, 3])
        #expect(drawn(0.5, 3) == [0, 1, 2])
        #expect(drawn(2, 6) == [0, 2, 4, 5])
        #expect(drawn(8, 10) == [0, 8, 9])
        #expect(drawn(2, 1) == [0])
    }

    @Test func aNewSoundOutputKeepsTheChangeThatWasOnItsWay() {
        let unchanged = UnifyLivePlayer.restartPoint(playing: ("old", 4), changingTo: nil)
        #expect(unchanged.0 == "old" && unchanged.1 == 4)
        let changing = UnifyLivePlayer.restartPoint(playing: ("old", 4), changingTo: ("new", 4.5))
        #expect(changing.0 == "new" && changing.1 == 4.5)
    }

    @Test func playStartsWhereItFailed() {
        var position = UnifyPlaybackPosition()
        func next(_ time: Double) -> Double {
            position.start(showingDraft: false, time: time, duration: 10, selectedStart: 2)
        }
        // Playing, then stopped by a failure at 6.5 s: from there, not from the selected shot.
        position.navigate()
        #expect(next(6.5) == 2)
        position.navigate(inPlace: true)
        #expect(next(6.5) == 6.5)
        #expect(next(9.99) == 0)
        position.reachEnd()
        #expect(next(6.5) == 0)
    }

    @Test func aCoverIsDrawnAgainWheneverItsPictureCouldChange() throws {
        var options = UnifyOptions(style: .slideshow)
        options.photoSeconds = 1
        let items = [UnifyItem(url: URL(fileURLWithPath: "/a.jpg"), kind: .photo, width: 64, height: 36)]
        func key(_ options: UnifyOptions, stamp: UInt8 = 1, seconds: Double = 0.5, offset: Double = 0) throws -> UnifyCoverKey {
            UnifyCoverKey(plan: try Unify.plan(items: items, options: options), options: options,
                          sourceFingerprints: [Data([stamp])], seconds: seconds, gridOffset: offset)
        }
        let cover = try key(options)
        let same = try key(options)
        #expect(cover == same)
        // A new grade or file keeps the length and shape of the reel.
        let regraded = try key(options, stamp: 2)
        #expect(cover != regraded)
        var softer = options
        softer.vibeStrength = 0.4
        let restyled = try key(softer)
        #expect(cover != restyled)
        let later = try key(options, seconds: 0.6)
        let moved = try key(options, offset: 0.2)
        #expect(cover != later && cover != moved)
    }
}
