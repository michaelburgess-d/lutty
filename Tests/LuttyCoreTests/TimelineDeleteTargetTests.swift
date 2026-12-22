import CoreMedia
import Foundation
import LuttyCore
import Testing

@Suite("What Delete acts on", .timeLimit(.minutes(1)))
struct TimelineDeleteTargetTests {
    private static func segment(_ kind: TimelineSegment.Kind, from start: Double, to end: Double) -> TimelineSegment {
        let time = { CMTime(seconds: $0, preferredTimescale: 600) }
        return TimelineSegment(kind: kind, startTime: time(start), endTime: time(end),
                               sourceStartTime: time(start), sourceEndTime: time(end))
    }

    private let first = segment(.clip, from: 0, to: 1)
    private let second = segment(.clip, from: 1, to: 2)
    private let freeze = segment(.freeze, from: 2, to: 3)
    private let gap = segment(.gap, from: 3, to: 4)
    private var segments: [TimelineSegment] { [first, second, freeze, gap] }

    @Test func eachSelectionDeletesItself() {
        let title = UUID(), effect = UUID()
        func target(_ selection: TimelineSelection) -> TimelineDeleteTarget? {
            TimelineDeleteTarget.resolve(selection, segments: segments, titles: [title], effects: [effect])
        }
        #expect(target(TimelineSelection(shot: second.id)) == .shot(second.id))
        #expect(target(TimelineSelection(shot: freeze.id)) == .freeze(freeze.id))
        #expect(target(TimelineSelection(shot: gap.id)) == .gap(gap.id))
        #expect(target(TimelineSelection(title: title)) == .title(title))
        #expect(target(TimelineSelection(effect: effect)) == .effect(effect))
        #expect(target(TimelineSelection(cut: second.sectionID)) == .cut(second.sectionID))
    }

    @Test func aKeyframeIsDeletedInsteadOfItsEffect() {
        let effect = UUID()
        let selection = TimelineSelection(effect: effect, keyframe: "vfxkf:1")
        #expect(TimelineDeleteTarget.resolve(selection, segments: segments, effects: [effect]) == .keyframe("vfxkf:1"))
    }

    @Test func aTransitionGoesBeforeItsCut() {
        let selection = TimelineSelection(cut: second.sectionID)
        var transition = TimelineTransition(incomingSectionID: second.sectionID, kind: .dissolve)
        #expect(TimelineDeleteTarget.resolve(selection, segments: segments, transitions: [transition])
            == .transition(second.sectionID))
        transition.duration = 0
        #expect(TimelineDeleteTarget.resolve(selection, segments: segments, transitions: [transition])
            == .cut(second.sectionID))
    }

    @Test func nothingIsGuessed() {
        let title = UUID()
        #expect(TimelineDeleteTarget.resolve(TimelineSelection(), segments: segments) == nil)
        #expect(TimelineDeleteTarget.resolve(TimelineSelection(shot: second.id, title: title), segments: segments,
                                             titles: [title]) == nil)
        // Things that have gone, and the start of the clip, which has no cut.
        #expect(TimelineDeleteTarget.resolve(TimelineSelection(title: title), segments: segments) == nil)
        #expect(TimelineDeleteTarget.resolve(TimelineSelection(shot: UUID()), segments: segments) == nil)
        #expect(TimelineDeleteTarget.resolve(TimelineSelection(cut: first.sectionID), segments: segments) == nil)
    }

    @Test func theOnlyShotStays() {
        let selection = TimelineSelection(shot: first.id)
        #expect(TimelineDeleteTarget.resolve(selection, segments: [first, freeze]) == nil)
        #expect(TimelineDeleteTarget.unavailableReason(for: selection, segments: [first, freeze])
            == "Split the clip before deleting a shot.")
        #expect(TimelineDeleteTarget.unavailableReason(for: TimelineSelection(), segments: segments)
            == "Select a shot, cut, title or effect on the timeline first.")
    }

    /// A dissolve's drag writes the same values through one gesture, which the history keeps as one step.
    @Test func oneDragIsOneUndoStep() {
        var history = EditHistory()
        let file = URL(fileURLWithPath: "/tmp/clip.mov")
        var before = Grade()
        for step in 1...10 {
            var after = before
            after.clipMotion.scale.setKeyframe(at: 0, value: 1 + Double(step) / 10, easing: .smooth, tolerance: 0.05)
            let recorded = history.record([EditHistoryChange(media: file, before: before, after: after)],
                                          label: "Adjust Clip Motion", scope: .timeline,
                                          coalescingKey: "clipMotion.Scale", gesture: 1)
            #expect(recorded)
            before = after
        }
        #expect(history.entries.count == 1)
        let undone = history.perform(.undo, current: { _ in before }, currentMark: { _ in nil })
        #expect(undone?.grades[file]?.clipMotion == ClipMotion())
    }
}
