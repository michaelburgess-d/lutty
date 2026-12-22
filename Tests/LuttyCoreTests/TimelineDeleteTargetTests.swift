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
}
