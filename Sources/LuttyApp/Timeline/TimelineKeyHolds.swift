import AppKit
import LuttyCore
import LuttyTimelineUI

/// What a held timeline key is doing: the cutting tool, or a run of one-frame trims.
@MainActor
final class TimelineKeyHolds {
    /// The Split key as it was pressed. A tap cuts at `playhead`, wherever it has got to since.
    struct Cut {
        var tap: TapOrHold
        let playhead: Double
        let selection: URL?
    }

    var cut: Cut?
    /// The gesture that joins the run into one undo step.
    var trimRun: UInt64?
    var trimRunEnding: Task<Void, Never>?

    private static let all = NSMapTable<AnyObject, TimelineKeyHolds>.weakToStrongObjects()

    static func holds(for workspace: Workspace) -> TimelineKeyHolds {
        if let existing = all.object(forKey: workspace) { return existing }
        let created = TimelineKeyHolds()
        all.setObject(created, forKey: workspace)
        return created
    }
}

@MainActor
extension Workspace {
    /// Handles the press of a key whose release matters here. Returns false when the action should just run.
    func holdTimelineKey(_ action: ShortcutAction, at time: TimeInterval) -> Bool {
        if action == .split {
            // Without the lanes there is nowhere to click, so the key cuts straight away.
            guard columnRegions.transport == .clip, columnRegions.showsLanes, isVideo else { return false }
            let holds = TimelineKeyHolds.holds(for: self)
            holds.cut = .init(tap: TapOrHold(pressedAt: time), playhead: playhead, selection: selection)
            nleTimelineState.cutTool.show { [weak holds] in holds?.cut?.tap.useTool() }
            return true
        }
        if action.trimsByFrame { continueTrimRun(for: 2.5) }
        return false
    }

    /// Handles letting go of the key. Returns false when the key was not one of the timeline's.
    func releaseTimelineKey(_ action: ShortcutAction, at time: TimeInterval) -> Bool {
        if action == .split {
            let holds = TimelineKeyHolds.holds(for: self)
            nleTimelineState.cutTool.hide()
            if let cut = holds.cut, cut.tap.isTap(releasedAt: time), cut.selection == selection {
                splitShot(at: cut.playhead)
            }
            holds.cut = nil
            return true
        }
        guard action.trimsByFrame else { return false }
        continueTrimRun(for: 0.5)
        return true
    }

    func splitShot(at time: Double) {
        if time > 0, time < duration {
            splitTimeline(at: time)
        } else {
            status = "Nothing split. Move the playhead inside a shot first."
        }
    }

    /// Whether the pointer is dragging something on a timeline.
    var isDraggingOnTimeline: Bool {
        NSEvent.pressedMouseButtons & 1 != 0
            && [nleTimelineState, unifyNLETimelineState, compositeNLETimelineState].contains { $0.drag.isActive }
    }

    /// Escape. Returns whether there was a drag or a cutting tool to put back.
    func cancelTimelineDrag() -> Bool {
        var cancelled = false
        for state in [nleTimelineState, unifyNLETimelineState, compositeNLETimelineState] where state.drag.cancel() {
            cancelled = true
        }
        if nleTimelineState.cutTool.isActive {
            nleTimelineState.cutTool.hide()
            TimelineKeyHolds.holds(for: self).cut = nil
            cancelled = true
        }
        return cancelled
    }

    /// The release will never arrive: the window lost the keyboard, or a menu or the command palette took it.
    func endHeldTimelineKeys() {
        TimelineKeyHolds.holds(for: self).cut = nil
        nleTimelineState.cutTool.hide()
        endTrimRun()
    }

    /// Keeps the run open for `seconds`: long enough for a held key to start repeating, or for another press after
    /// letting go.
    private func continueTrimRun(for seconds: Double) {
        let holds = TimelineKeyHolds.holds(for: self)
        if holds.trimRun == nil || holds.trimRun != sliderGesture {
            sliderEditing(true)
            holds.trimRun = sliderGesture
        }
        holds.trimRunEnding?.cancel()
        holds.trimRunEnding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.endTrimRun() }
        }
    }

    private func endTrimRun() {
        let holds = TimelineKeyHolds.holds(for: self)
        holds.trimRunEnding?.cancel()
        holds.trimRunEnding = nil
        guard let run = holds.trimRun else { return }
        holds.trimRun = nil
        // A slider drag begun since has its own gesture.
        if sliderGesture == run { sliderEditing(false) }
    }
}
