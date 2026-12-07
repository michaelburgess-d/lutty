import AVFoundation
import LuttyCore
import LuttyTimeline

/// Committed timeline speed, speed-ramp, high-FPS conform, and freeze-frame edits (Plan 42).
/// Review speed stays on the transport.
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
        SpeedPreset(numerator: 3, denominator: 4),
        SpeedPreset(numerator: 1, denominator: 1),
        SpeedPreset(numerator: 3, denominator: 2),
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
        guard selection != nil, isVideo else { return "Open a video to change speed or add a freeze frame." }
        guard sourceDurationTime.isNumeric, sourceDurationTime > .zero, duration > 0 else {
            return "Wait for the clip to finish loading."
        }
        if previewLoadFailed { return "This clip could not be prepared for playback." }
        return nil
    }

    /// Whether the open clip qualifies for contextual 1:1 High-FPS Conform in the UI (>= 95 fps).
    var isHighFPSConformEligible: Bool {
        retimeUnavailableReason == nil
            && nativeSourceFPS >= HighFPSConform.minimumSourceFPS
            && !HighFPSConform.targets(forSourceFPS: nativeSourceFPS, sourceFrameDuration: sourceFrameDuration).isEmpty
    }

    /// Effective output frame rate used to ensure a retimed section keeps at least 1 output frame.
    var effectiveTimelineFPS: Double {
        let fps = grade.timeline.conformedFrameRate?.value ?? nativeSourceFPS
        return fps.isFinite && fps > 0 ? fps : 30.0
    }

    /// Maximum constant speed rate that keeps `segment` at least 1 output frame long.
    func maxAllowedSpeedRate(for segment: TimelineSegment) -> Double {
        let sourceSeconds = max(0, segment.sourceEnd - segment.sourceStart)
        return min(SpeedRamp.maxRate, max(SpeedRamp.minRate, sourceSeconds * effectiveTimelineFPS))
    }

    /// Whether the open clip has timed text overlays that can be retimed with speed/freeze edits.
    var hasTimedTextOverlays: Bool {
        grade.textOverlays.contains { $0.start != nil || $0.end != nil }
    }

    /// The shot a speed change applies to: requires an explicit shot selection (`UX-082`)
    /// so Shot Speed never silently edits a shot under the playhead when nothing is selected.
    var speedTarget: TimelineSegment? {
        guard retimeUnavailableReason == nil,
              let selectedTimelineSegment,
              let selected = timelineSegments.first(where: { $0.id == selectedTimelineSegment }) else {
            return nil
        }
        return selected.isGap || selected.isFreeze ? nil : selected
    }

    /// Explains why Shot Speed cannot be set, for the button tooltip, menu and status line (`UX-082`).
    var speedUnavailableReason: String? {
        if let reason = retimeUnavailableReason { return reason }
        guard let selectedTimelineSegment,
              let selected = timelineSegments.first(where: { $0.id == selectedTimelineSegment }) else {
            return "Select a shot first."
        }
        if selected.isFreeze { return "A freeze holds one frame. Select a shot to change its speed." }
        if selected.isGap { return "A gap has no picture. Select a shot to change its speed." }
        return nil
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

    private func applyOverlayRetiming(from oldTimeline: TimelineEdits, to next: inout Grade, enabled: Bool) {
        guard enabled,
              next.textOverlays.contains(where: { $0.start != nil || $0.end != nil }),
              sourceDurationTime.isNumeric, sourceDurationTime > .zero else { return }
        let map = TimelineRetimingMap(from: oldTimeline, to: next.timeline, sourceDuration: sourceDurationTime)
        next.textOverlays = map.remap(next.textOverlays)
    }

    /// Set a constant speed preset on the selected section, or the section under the playhead.
    func setTimelineSpeed(_ preset: SpeedPreset, retimeOverlays: Bool = true) {
        guard let rate = preset.rate else { return }
        setTimelineSpeed(rate: rate, retimeOverlays: retimeOverlays)
    }

    /// Set constant speed, audio pitch mode, and/or slow-motion frame synthesis on the target section.
    func setTimelineSpeed(
        rate: RationalRate,
        audioMode: SegmentAudioSpeedMode? = nil,
        slowMotionMethod: SlowMotionMethod? = nil,
        retimeOverlays: Bool = true
    ) {
        guard let url = selection else { return }
        if let reason = speedUnavailableReason {
            status = "Speed not changed. " + reason
            return
        }
        guard let target = speedTarget else { return }
        let maxAllowed = maxAllowedSpeedRate(for: target)
        let effectiveRate: RationalRate
        if rate.value > maxAllowed + 1e-6 {
            let quantized = Int32(max(10, min(1600, (maxAllowed * 100).rounded(.down))))
            effectiveRate = RationalRate(numerator: quantized, denominator: 100) ?? rate
        } else {
            effectiveRate = rate
        }
        let currentRate = target.rationalRate ?? RationalRate(numerator: 1, denominator: 1)
        let targetAudio = audioMode ?? target.audioMode
        let targetMethod = slowMotionMethod ?? target.slowMotionMethod
        let segments = timelineSegments
        let shotName = SingleClipShotNaming.shotTitle(for: target, in: segments)
        guard currentRate != effectiveRate || target.ramp != nil || target.audioMode != targetAudio || target.slowMotionMethod != targetMethod else {
            status = "\(shotName) already plays at \(Self.speedTitle(effectiveRate.value))."
            return
        }
        stopTransport()
        let oldTimeline = grade.timeline
        let sourceTime = oldTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.setSpeed(
            segmentID: target.id,
            rate: effectiveRate,
            audioMode: audioMode,
            slowMotionMethod: slowMotionMethod,
            sourceDuration: sourceDurationTime
        ) else {
            status = "Could not set \(Self.speedTitle(effectiveRate.value)) on \(shotName). It may be too short for that speed."
            return
        }
        applyOverlayRetiming(from: oldTimeline, to: &next, enabled: retimeOverlays)
        edit("Set Shot Speed \(Self.speedTitle(effectiveRate.value)) · \(shotName)", scope: .timeline, grade: next)
        if tutorials.run?.source == url { tutorials.perform(.speed) }
        selectedTimelineSegment = target.id
        let resume = sourceTime.flatMap {
            next.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration)
        } ?? next.timeline.segments(sourceDuration: sourceDurationTime)
            .first(where: { $0.id == target.id })?.start ?? 0
        reloadTimeline(url, at: resume)
        let notice = "\(shotName) set to \(Self.speedTitle(effectiveRate.value)) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    /// Set or clear a variable speed ramp on the target section.
    func setTimelineSpeedRamp(
        _ ramp: SpeedRamp?,
        audioMode: SegmentAudioSpeedMode? = nil,
        slowMotionMethod: SlowMotionMethod? = nil,
        retimeOverlays: Bool = true
    ) {
        guard let url = selection else { return }
        if let reason = speedUnavailableReason {
            status = "Speed ramp not changed. " + reason
            return
        }
        guard let target = speedTarget else { return }
        stopTransport()
        let oldTimeline = grade.timeline
        let sourceTime = oldTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        let shotName = SingleClipShotNaming.shotTitle(for: target, in: timelineSegments)
        guard next.timeline.setSpeedRamp(
            segmentID: target.id,
            ramp: ramp,
            audioMode: audioMode,
            slowMotionMethod: slowMotionMethod,
            sourceDuration: sourceDurationTime
        ) else {
            status = "Could not apply speed ramp to \(shotName)."
            return
        }
        applyOverlayRetiming(from: oldTimeline, to: &next, enabled: retimeOverlays)
        let label = ramp == nil ? "Clear Speed Ramp · \(shotName)" : "Set Speed Ramp · \(shotName)"
        edit(label, scope: .timeline, grade: next)
        if tutorials.run?.source == url { tutorials.perform(.speed) }
        selectedTimelineSegment = target.id
        let resume = sourceTime.flatMap {
            next.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration)
        } ?? next.timeline.segments(sourceDuration: sourceDurationTime)
            .first(where: { $0.id == target.id })?.start ?? 0
        reloadTimeline(url, at: resume)
        let notice = ramp == nil
            ? "Speed ramp cleared on \(shotName)."
            : "Speed ramp applied to \(shotName) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    /// Resize a freeze frame's hold duration.
    func setFreezeFrameDuration(segmentID: UUID, seconds: Double, retimeOverlays: Bool = true) {
        guard let url = selection else { return }
        guard retimeUnavailableReason == nil else { return }
        stopTransport()
        let oldTimeline = grade.timeline
        var next = grade
        guard next.timeline.setFreezeDuration(
            segmentID: segmentID,
            duration: TimelineEdits.roundedTime(seconds),
            sourceDuration: sourceDurationTime
        ) else {
            status = "Could not change freeze frame duration."
            return
        }
        applyOverlayRetiming(from: oldTimeline, to: &next, enabled: retimeOverlays)
        // UX-086: remember the last-used hold length for subsequent Freeze Frame insertions.
        LuttySettings.shared.freezeFrameDefaultSeconds = seconds
        edit("Change Freeze Length", scope: .timeline, grade: next)
        let start = next.timeline.segments(sourceDuration: sourceDurationTime).first { $0.id == segmentID }?.start ?? playhead
        selectedTimelineSegment = segmentID
        reloadTimeline(url, at: start)
        let notice = "Freeze length set to \(Self.holdTitle(seconds)) — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    /// Conform high-frame-rate footage 1:1 to a lower delivery frame rate, or pass nil to restore original speed.
    func conformTimeline(to target: FrameRate?, retimeOverlays: Bool = true) {
        guard let url = selection else { return }
        if let reason = retimeUnavailableReason {
            status = "Conform unavailable. " + reason
            return
        }
        guard grade.timeline.conformedFrameRate != target else { return }
        stopTransport()
        let oldTimeline = grade.timeline
        let sourceTime = oldTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.conform(
            sourceFPS: nativeSourceFPS,
            sourceFrameDuration: sourceFrameDuration,
            to: target,
            sourceDuration: sourceDurationTime
        ) else {
            status = "Could not conform this clip to \(target?.title ?? "original") fps."
            return
        }
        applyOverlayRetiming(from: oldTimeline, to: &next, enabled: retimeOverlays)
        let label = target.map { "Conform to \($0.title) fps" } ?? "Restore Original Frame Rate"
        edit(label, scope: .timeline, grade: next)
        let resume = sourceTime.flatMap {
            next.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration)
        } ?? 0
        reloadTimeline(url, at: resume)
        if let target {
            let sourceInt = Int(nativeSourceFPS.rounded())
            status = "Conformed \(sourceInt) fps to \(target.title) fps (1:1 frames)."
        } else {
            status = "Restored original frame rate."
        }
    }

    /// Reset speed, ramp, pitch mode, and slow-motion method on the selected shot to 1× defaults (`UX-083`).
    func resetSelectedSegmentSpeed(retimeOverlays: Bool = true) {
        guard let url = selection, let target = speedTarget else { return }
        let shotName = SingleClipShotNaming.shotTitle(for: target, in: timelineSegments)
        stopTransport()
        let oldTimeline = grade.timeline
        let sourceTime = oldTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.resetSpeed(segmentID: target.id, sourceDuration: sourceDurationTime) else {
            status = "\(shotName) is already at 1× speed."
            return
        }
        applyOverlayRetiming(from: oldTimeline, to: &next, enabled: retimeOverlays)
        edit("Reset Shot Speed · \(shotName)", scope: .timeline, grade: next)
        selectedTimelineSegment = target.id
        let resume = sourceTime.flatMap {
            next.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration)
        } ?? next.timeline.segments(sourceDuration: sourceDurationTime)
            .first(where: { $0.id == target.id })?.start ?? 0
        reloadTimeline(url, at: resume)
        let notice = "\(shotName) speed reset to 1×."
        lastCommandNotice = notice
        status = notice
    }

    /// Hold the frame at the playhead. Shift-F is bound to the default length.
    func insertFreezeFrame() { insertFreezeFrame(seconds: LuttySettings.shared.freezeFrameDefaultSeconds) }

    func insertFreezeFrame(seconds: Double, retimeOverlays: Bool = true) {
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
            applyOverlayRetiming(from: cuts, to: &next, enabled: retimeOverlays)
            let updatedSegments = updated.segments(sourceDuration: sourceLength)
            let insertedFreeze = updatedSegments.first { $0.id == id }
            let afterShot = insertedFreeze.flatMap { SingleClipShotNaming.precedingShotNumber(before: $0, in: updatedSegments) }
            let historyLabel = afterShot.map { "Insert Freeze after Shot \($0)" } ?? "Insert Freeze"
            LuttySettings.shared.freezeFrameDefaultSeconds = seconds
            edit(historyLabel, scope: .timeline, grade: next)
            if tutorials.run?.source == selected { tutorials.perform(.freeze) }
            let start = insertedFreeze?.start ?? editedTime.seconds
            selectedTimelineSegment = id
            reloadTimeline(selected, at: start)
            let barLabel = SingleClipShotNaming.freezeBarLabel(duration: seconds)
            let positionPhrase = afterShot.map { " after Shot \($0)" } ?? ""
            let notice = "Added \(barLabel)\(positionPhrase) — double-click it to change its length or drag its edges; Delete removes it."
            lastCommandNotice = notice
            status = notice
        }
    }

    func removeSelectedFreezeFrame(retimeOverlays: Bool = true) {
        guard let url = selection, let freeze = selectedFreezeFrame else {
            status = "Select a freeze to remove it."
            return
        }
        stopTransport()
        let previousTimeline = grade.timeline
        var next = grade
        guard next.timeline.removeFreezeFrame(segmentID: freeze.id) else {
            status = "This freeze has already been removed."
            return
        }
        TimelineEdits.syncShotGrades(&next.shotGrades, from: previousTimeline, to: next.timeline)
        applyOverlayRetiming(from: previousTimeline, to: &next, enabled: retimeOverlays)
        edit("Remove Freeze", scope: .timeline, grade: next)
        selectedTimelineSegment = nil
        reloadTimeline(url, at: freeze.start)
        let notice = "Removed freeze — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    // MARK: - Cut-Boundary Transitions, Audio J/L Cuts, Clip Motion & Video FX (Plans 110 & 111)

    /// Sets or updates a cut-boundary transition on `transition.incomingSectionID` via EditHistory & Automation.
    func setTimelineTransition(_ transition: TimelineTransition) {
        guard let url = selection, isVideo, sourceDuration > 0 else { return }
        stopTransport()
        var next = grade
        next.timeline.setTransition(transition)
        guard next.timeline != grade.timeline else { return }
        let label = "Set \(transition.kind.displayName) Transition"
        edit(label, scope: .timeline, grade: next)
        selectedTransitionSectionID = transition.incomingSectionID
        videoEditDrillTarget = .transition(transition.incomingSectionID)
        transitionMailbox.clear()
        reloadTimeline(url, at: playhead)
        let notice = "\(transition.kind.displayName) applied — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    /// Removes any cut-boundary transition on `incomingSectionID` via EditHistory & Automation.
    func clearTimelineTransition(forIncomingSectionID sectionID: UUID) {
        guard let url = selection, isVideo, sourceDuration > 0 else { return }
        guard grade.timeline.transition(forIncomingSectionID: sectionID) != nil else { return }
        stopTransport()
        var next = grade
        next.timeline.clearTransition(forIncomingSectionID: sectionID)
        edit("Remove Transition", scope: .timeline, grade: next)
        transitionMailbox.clear()
        reloadTimeline(url, at: playhead)
        let notice = "Removed transition — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    /// Updates the audio J-Cut (negative) / L-Cut (positive) split offset at `incomingSectionID`.
    func setTimelineAudioSplitOffset(_ offset: Double, forIncomingSectionID sectionID: UUID) {
        guard let url = selection, isVideo, sourceDuration > 0 else { return }
        let hadTransitions = grade.timeline.hasTransitions
        var next = grade
        next.timeline.setAudioSplitOffset(offset, forIncomingSectionID: sectionID)
        guard next.timeline != grade.timeline else { return }
        let label: String = if abs(offset) <= TimelineTransition.activeSplitThreshold {
            "Reset Audio Split Offset"
        } else if offset < 0 {
            "Set J-Cut Audio Offset"
        } else {
            "Set L-Cut Audio Offset"
        }
        edit(label, scope: .timeline, grade: next)
        if next.timeline.hasTransitions != hadTransitions {
            stopTransport()
            transitionMailbox.clear()
            reloadTimeline(url, at: playhead)
        } else {
            refreshAudioMix()
        }
    }

    /// Commits a `ClipMotion` update through EditHistory & Automation and redraws the viewer.
    func setClipMotion(_ motion: ClipMotion, label: String = "Adjust Clip Motion") {
        guard selection != nil, isVideo else { return }
        guard grade.clipMotion != motion else { return }
        var next = grade
        next.clipMotion = motion
        edit(label, scope: .timeline, grade: next)
        requestViewerRedraw()
    }

    /// Applies a 1-click `ClipMotionPreset` as editable keyframes on the active clip.
    func applyClipMotionPreset(_ preset: ClipMotionPreset) {
        guard selection != nil, isVideo else { return }
        let motion = ClipMotion.makePreset(preset, duration: max(0.1, duration), playhead: playhead)
        let label = preset == .none ? "Reset Clip Motion" : "Apply \(preset.displayName)"
        setClipMotion(motion, label: label)
    }

    /// Appends a creative `VideoFXSpan` to the current video clip via EditHistory & Automation.
    func addVideoFXSpan(_ span: VideoFXSpan) {
        guard selection != nil, isVideo else { return }
        var next = grade
        next.videoFX.append(span)
        edit("Add \(span.kind.displayName)", scope: .timeline, grade: next)
        selectedVideoFXID = span.id
        requestViewerRedraw()
    }

    /// Updates an existing `VideoFXSpan` by ID via EditHistory & Automation.
    func updateVideoFXSpan(_ span: VideoFXSpan, label: String? = nil) {
        guard selection != nil, isVideo,
              let index = grade.videoFX.firstIndex(where: { $0.id == span.id }) else { return }
        guard grade.videoFX[index] != span else { return }
        var next = grade
        next.videoFX[index] = span
        edit(label ?? "Adjust \(span.kind.displayName)", scope: .timeline, grade: next)
        requestViewerRedraw()
    }

    /// Removes a `VideoFXSpan` by ID via EditHistory & Automation.
    func removeVideoFXSpan(id: UUID) {
        guard selection != nil, isVideo,
              let existing = grade.videoFX.first(where: { $0.id == id }) else { return }
        var next = grade
        next.videoFX.removeAll { $0.id == id }
        if selectedVideoFXID == id {
            selectedVideoFXID = next.videoFX.first?.id
        }
        edit("Remove \(existing.kind.displayName)", scope: .timeline, grade: next)
        requestViewerRedraw()
    }
}
