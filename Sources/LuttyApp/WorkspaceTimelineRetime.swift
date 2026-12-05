import AVFoundation
import LuttyCore

/// Committed timeline speed and freeze-frame edits (Plan 42). Review speed stays on the transport.
extension Workspace {
    struct SpeedPreset: Identifiable, Hashable {
        let numerator: Int32
        let denominator: Int32

        var id: String { "\(numerator)/\(denominator)" }
        var rate: RationalRate? { RationalRate(numerator: numerator, denominator: denominator) }
        var value: Double { Double(numerator) / Double(denominator) }
        var title: String { Workspace.speedTitle(value) }
        var spokenTitle: String { Workspace.spokenSpeed(value) }
    }

    static let speedPresets = [
        SpeedPreset(numerator: 1, denominator: 4),
        SpeedPreset(numerator: 1, denominator: 2),
        SpeedPreset(numerator: 1, denominator: 1),
        SpeedPreset(numerator: 2, denominator: 1),
        SpeedPreset(numerator: 4, denominator: 1),
    ]

    static let defaultFreezeSeconds = 2.0
    static let freezeLengths = [0.5, 1.0, 2.0, 3.0, 5.0]

    nonisolated static func speedTitle(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    nonisolated static func spokenSpeed(_ value: Double) -> String {
        switch value {
        case 1: "normal speed"
        case 0.5: "half speed"
        case 0.25: "quarter speed"
        default: value.formatted(.number.precision(.fractionLength(0...2))) + " times speed"
        }
    }

    static func holdTitle(_ seconds: Double) -> String {
        seconds.formatted(.number.precision(.fractionLength(1))) + " s"
    }

    /// Why speed and freeze edits are unavailable for the open clip, or nil when they can be used.
    var retimeUnavailableReason: String? {
        guard let selection, isVideo else { return "Open a video to change speed or add a freeze frame." }
        if MediaFormats.isMatroska(selection) {
            return "Speed and Freeze Frame are not available for MKV clips. Convert the clip to MOV or MP4 first."
        }
        guard sourceDurationTime.isNumeric, sourceDurationTime > .zero, duration > 0 else {
            return "Wait for the clip to finish loading."
        }
        if previewLoadFailed { return "This clip could not be prepared for playback." }
        return nil
    }

    /// The section a speed change applies to: the selected section, else the one under the playhead.
    var speedTarget: TimelineSegment? {
        guard retimeUnavailableReason == nil else { return nil }
        if let selectedTimelineSegment,
           let selected = timelineSegments.first(where: { $0.id == selectedTimelineSegment }) {
            return selected.isGap || selected.isFreeze ? nil : selected
        }
        guard let segment = TimelineSegment.containing(playhead, in: timelineSegments),
              !segment.isGap, !segment.isFreeze else { return nil }
        return segment
    }

    /// Explains why Speed cannot be set, for the menu and status line.
    var speedUnavailableReason: String? {
        if let reason = retimeUnavailableReason { return reason }
        if let selectedTimelineSegment,
           let selected = timelineSegments.first(where: { $0.id == selectedTimelineSegment }) {
            if selected.isFreeze { return "A freeze frame holds one frame. Select a playing section to change its speed." }
            if selected.isGap { return "A gap has no picture. Select a playing section to change its speed." }
        }
        return speedTarget == nil ? "Move the playhead onto a playing section, or select one." : nil
    }

    /// The rate of the current speed target, for checkmarks and badges.
    var speedTargetRate: Double? {
        speedTarget.map { $0.rationalRate?.value ?? 1 }
    }

    var canInsertFreezeFrame: Bool {
        guard retimeUnavailableReason == nil, playhead < duration,
              let segment = TimelineSegment.containing(playhead, in: timelineSegments) else { return false }
        return !segment.isGap && !segment.isFreeze
    }

    var freezeUnavailableReason: String? {
        if let reason = retimeUnavailableReason { return reason }
        return canInsertFreezeFrame ? nil : "Move the playhead onto a playing frame to freeze it."
    }

    /// The selected freeze frame, when one is selected.
    var selectedFreezeFrame: TimelineSegment? {
        timelineSegments.first { $0.id == selectedTimelineSegment && $0.isFreeze }
    }

    /// Set a constant speed on the selected section, or the section under the playhead.
    func setTimelineSpeed(_ preset: SpeedPreset) {
        guard let url = selection else { return }
        if let reason = speedUnavailableReason {
            status = "Speed not changed. " + reason
            return
        }
        guard let target = speedTarget, let rate = preset.rate else { return }
        let current = target.rationalRate ?? RationalRate(numerator: 1, denominator: 1)
        guard current != rate else {
            status = "This section already plays at \(preset.title)."
            return
        }
        stopTransport()
        let sourceTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.setSpeed(segmentID: target.id, rate: rate, sourceDuration: sourceDurationTime) else {
            status = "Could not set \(preset.title) on this section. It may be too short for that speed."
            return
        }
        edit("Set Speed (\(preset.title))", scope: .timeline, grade: next)
        selectedTimelineSegment = target.id
        let resume = sourceTime.flatMap {
            next.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration)
        } ?? next.timeline.segments(sourceDuration: sourceDurationTime)
            .first(where: { $0.id == target.id })?.start ?? 0
        reloadTimeline(url, at: resume)
        status = "Section set to \(preset.title). Undo to restore its previous speed."
    }

    /// Hold the frame at the playhead. Shift-F is bound to the default length.
    func insertFreezeFrame() { insertFreezeFrame(seconds: LuttySettings.shared.freezeFrameDefaultSeconds) }

    func insertFreezeFrame(seconds: Double) {
        guard let selected = selection else { return }
        if let reason = freezeUnavailableReason {
            status = "No freeze frame added. " + reason
            return
        }
        stopTransport()
        let cuts = grade.timeline
        let sourceLength = sourceDurationTime
        let revision = navigationRevision
        let currentTime = queuedSeek?.time ?? activeSeek ?? player.currentTime()
        let editedTime = currentTime.isNumeric ? currentTime : TimelineEdits.roundedTime(playhead)
        let hold = TimelineEdits.roundedTime(seconds)
        status = "Adding a freeze frame…"
        Task { [weak self] in
            guard let self else { return }
            var updated = cuts
            let id: UUID?
            do {
                let frames = try await timelineLoad.value {
                    try await VideoFrameTimeline.load(from: selected)
                }
                id = try await updated.insertFreezeFrame(atEditedTime: editedTime, duration: hold,
                                                         sourceDuration: sourceLength, using: frames)
            } catch is CancellationError {
                return
            } catch {
                if selection == selected, navigationRevision == revision {
                    status = "Could not read this clip's frames: \(error.localizedDescription) Try again."
                }
                return
            }
            guard selection == selected, grade.timeline == cuts, navigationRevision == revision else {
                if selection == selected {
                    status = "No freeze frame added because the timeline changed meanwhile. Try again."
                }
                return
            }
            guard let id else {
                status = "Could not freeze this frame. It may already be held, or sit on a section boundary that has one."
                return
            }
            var next = grade
            next.timeline = updated
            next.timeline.rippleDelete = rippleDelete
            TimelineEdits.syncShotGrades(&next.shotGrades, from: cuts, to: next.timeline)
            edit("Insert Freeze Frame", scope: .timeline, grade: next)
            let start = updated.segments(sourceDuration: sourceLength).first { $0.id == id }?.start
                ?? editedTime.seconds
            selectedTimelineSegment = id
            reloadTimeline(selected, at: start)
            status = "Added a \(Self.holdTitle(seconds)) freeze frame. Undo to remove it."
        }
    }

    func removeSelectedFreezeFrame() {
        guard let url = selection, let freeze = selectedFreezeFrame else {
            status = "Select a freeze frame to remove it."
            return
        }
        stopTransport()
        let previousTimeline = grade.timeline
        var next = grade
        guard next.timeline.removeFreezeFrame(segmentID: freeze.id) else {
            status = "This freeze frame has already been removed."
            return
        }
        TimelineEdits.syncShotGrades(&next.shotGrades, from: previousTimeline, to: next.timeline)
        edit("Remove Freeze Frame", scope: .timeline, grade: next)
        selectedTimelineSegment = nil
        reloadTimeline(url, at: freeze.start)
        status = "Freeze frame removed."
    }
}
