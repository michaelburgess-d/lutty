import Foundation
import LuttyCamera
import LuttyFoundationTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MotionSelectionTests {
    @Test func reopeningAndChangingKeyKeepsPlaybackAndOtherSources() throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        func store(_ burst: Bool) -> MotionSelection.Store {
            MotionSelection.Store(ids: burst ? ["roll/first", "second", "third"] : ["roll/first"], directory: folder)
        }
        var movie = try store(false).read()
        movie.seconds = 0.25
        movie.playback = .bounce
        try store(false).save(movie)
        var burst = try store(true).read()
        burst.frame = 2
        burst.playback = .loop
        try store(true).save(burst)
        var reopened = try store(false).read()
        #expect(reopened.seconds == 0.25)
        reopened.seconds = 0.75
        try store(false).save(reopened)
        let changed = try store(false).read()
        #expect(changed.seconds == 0.75 && changed.playback == .bounce)
        #expect(try store(true).read() == burst)
        let regrouped = MotionSelection.Store(ids: ["roll/first", "third", "fourth"], directory: folder)
        #expect(try regrouped.read().frame == nil)
    }
}
