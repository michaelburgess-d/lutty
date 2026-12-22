import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyComposite

@Suite(.timeLimit(.minutes(1)))
struct CompositeTitleCardEditingTests {
    private let talk = CompositeProject(
        id: "talk",
        name: "Talk",
        sources: [
            CompositeSource(id: "scr", path: "/scr.mov", role: .screen, offsetSeconds: 0, durationSeconds: 20),
            // Lined up by sound, so it starts a little before the screen.
            CompositeSource(id: "cam", path: "/cam.mov", role: .camera, offsetSeconds: -0.2, durationSeconds: 20),
        ],
        scenes: [
            CompositeScene(id: "a", startSeconds: 0, layoutID: "presenter", focusSourceID: "scr"),
            CompositeScene(id: "b", startSeconds: 10, layoutID: "presenter", focusSourceID: "cam"),
        ],
        marks: [CompositeMark(id: "m", timeSeconds: 5)]
    )
    private let card = CompositeTitleCard(title: "Hello")

    @Test func openingCardPushesEverythingAlong() throws {
        let opened = talk.insertingTitleCard(card, at: 0, durationSeconds: 3, sceneID: "card", shiftTimeline: true)
        let longer = opened.settingTitleCardSeconds(5, sceneID: "card")
        try longer.validate()
        #expect(longer.shownSeconds(ofScene: "card") == 5)
        #expect(longer.scenes.first { $0.id == "a" }?.startSeconds == 5)
        #expect(longer.scenes.first { $0.id == "b" }?.startSeconds == 15)
        #expect(longer.source(forID: "scr")?.offsetSeconds == 5)
        #expect(abs((longer.source(forID: "cam")?.offsetSeconds ?? 0) - 4.8) < 1e-9)
        #expect(longer.marks.first?.timeSeconds == 10)
        // Going back gives the project it started from.
        let back = longer.settingTitleCardSeconds(3, sceneID: "card")
        #expect(back.scenes.map(\.startSeconds) == opened.scenes.map(\.startSeconds))
        #expect(back.source(forID: "scr")?.offsetSeconds == 3)
    }

    @Test func cardOverARecordingKeepsTheRecordingAndLaterScenesInPlace() throws {
        let covered = talk.insertingTitleCard(card, at: 10, durationSeconds: 2, sceneID: "card", shiftTimeline: false)
        let longer = covered.settingTitleCardSeconds(4, sceneID: "card")
        try longer.validate()
        #expect(longer.shownSeconds(ofScene: "card") == 4)
        #expect(longer.scenes.first { $0.id == "b" }?.startSeconds == 14)
        #expect(longer.scenes.first { $0.id == "a" }?.startSeconds == 0)
        #expect(longer.sources == covered.sources)
        #expect(longer.marks == covered.marks)
    }

    @Test func cardNeverSwallowsTheNextScene() throws {
        let covered = talk.insertingTitleCard(card, at: 5, durationSeconds: 2, sceneID: "card", shiftTimeline: false)
        let longest = covered.settingTitleCardSeconds(30, sceneID: "card")
        try longest.validate()
        #expect(longest.scenes.count == covered.scenes.count)
        #expect(longest.shownSeconds(ofScene: "card") == 4.5)
        #expect(longest.scenes.first { $0.id == "b" }?.startSeconds == 10)
    }

    @Test func otherScenesAndBadLengthsChangeNothing() {
        let opened = talk.insertingTitleCard(card, at: 0, durationSeconds: 3, sceneID: "card", shiftTimeline: true)
        #expect(opened.settingTitleCardSeconds(5, sceneID: "a") == opened)
        #expect(opened.settingTitleCardSeconds(5, sceneID: "missing") == opened)
        #expect(opened.settingTitleCardSeconds(.nan, sceneID: "card") == opened)
        #expect(opened.settingTitleCardSeconds(0, sceneID: "card").shownSeconds(ofScene: "card") == 0.5)
    }
}
