import CoreMedia
import Foundation
import LuttyCore
import LuttyTimeline

/// Per-shot volume edits on the single-clip timeline (Plan 140).
/// Every edit updates the playing audio tap in place through `gradeDidChange` and never reloads playback.
@MainActor
extension Workspace {
    /// Rounds a shot volume to 0.1 dB within `TimelineEdits.shotVolumeRange` and removes signed zero.
    nonisolated static func roundedShotVolume(_ dB: Double) -> Double {
        guard dB.isFinite else { return 0 }
        let clamped = min(TimelineEdits.shotVolumeRange.upperBound,
                          max(TimelineEdits.shotVolumeRange.lowerBound, dB))
        let rounded = (clamped * 10).rounded() / 10
        return rounded == 0 ? 0 : rounded
    }

    /// VoiceOver reading for a shot volume: `"plus 4 decibels"`, `"minus 2.5 decibels"`, `"0 decibels"`.
    nonisolated static func spokenShotVolume(_ dB: Double) -> String {
        let rounded = roundedShotVolume(dB)
        if rounded == 0 { return "0 decibels" }
        let magnitude = abs(rounded)
        let number = magnitude == magnitude.rounded()
            ? String(Int(magnitude.rounded()))
            : String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), magnitude)
        let unit = magnitude == 1 ? "decibel" : "decibels"
        return rounded > 0 ? "plus \(number) \(unit)" : "minus \(number) \(unit)"
    }

    /// The shot a volume command targets: the selected shot, or the clip's only shot when nothing is selected.
    var shotVolumeTarget: TimelineSegment? { speedTarget }

    /// The named shot, so an inspector control edits the shot it shows, or else `shotVolumeTarget`.
    func shotVolumeTarget(_ segmentID: UUID?) -> TimelineSegment? { speedTarget(segmentID) }

    /// Stored volume in dB for `segmentID`, read from the grade because cached snapped segments keep older gains.
    func shotVolume(for segmentID: UUID) -> Double {
        grade.timeline.shotVolume(segmentID: segmentID) ?? 0
    }

    /// Whether the clip has more than one playing shot, and so shows the all-shots buttons under the slider.
    var hasMultipleClipShots: Bool {
        timelineSegments.count(where: { $0.kind == .clip }) > 1
    }

    /// Clip-level reason shot volume controls cannot run. Missing audio outranks Silent.
    private var shotVolumeClipUnavailableReason: String? {
        if !hasActiveProject { return "Open or start a project first" }
        guard selection != nil, isVideo else { return "Needs a selected video clip" }
        guard sourceDurationTime.isNumeric, sourceDurationTime > .zero, duration > 0 else {
            return "Wait for the clip to finish loading."
        }
        if previewLoadFailed { return "This clip could not be prepared for playback." }
        if !hasAudioTrack { return "This clip has no audio track." }
        return nil
    }

    /// Why Shot Volume is disabled for `segmentID` (or the current target shot), or nil when it can be changed.
    func shotVolumeDisabledReason(for segmentID: UUID? = nil) -> String? {
        if let reason = shotVolumeClipUnavailableReason { return reason }
        guard let target = speedTarget(segmentID) else { return "Select a shot first." }
        if target.audioMode == .mute {
            return "This shot is Silent. Choose Keep Pitch or Change Pitch to change its volume."
        }
        return nil
    }

    /// Why Apply to All Shots is disabled from `segmentID` (or the current target shot), or nil when it can run.
    func applyShotVolumeToAllDisabledReason(from segmentID: UUID? = nil) -> String? {
        if let reason = shotVolumeDisabledReason(for: segmentID) { return reason }
        guard let target = speedTarget(segmentID) else { return "Select a shot first." }
        let volume = Self.roundedShotVolume(shotVolume(for: target.id))
        let audibleShots = timelineSegments.filter { $0.kind == .clip && $0.audioMode != .mute }
        if audibleShots.allSatisfy({ abs(shotVolume(for: $0.id) - volume) < 1e-6 }) {
            return "Every shot with sound is already at \(SingleClipShotNaming.formatVolume(volume))."
        }
        return nil
    }

    /// Why Reset All Shot Volumes is disabled, or nil when at least one shot has a non-zero volume.
    /// Stays available on a Silent shot unless the clip has no audio track.
    var resetAllShotVolumesDisabledReason: String? {
        if let reason = shotVolumeClipUnavailableReason { return reason }
        if !grade.timeline.hasShotVolumes { return "Every shot is already at 0 dB." }
        return nil
    }

    /// Sets a shot's volume in dB, rounded to 0.1 dB, coalescing one drag or key burst into one undo step.
    func setShotVolume(_ segmentID: UUID? = nil, to gainDB: Double) {
        guard hasAudioTrack, let target = speedTarget(segmentID), target.audioMode != .mute else { return }
        let rounded = Self.roundedShotVolume(gainDB)
        var next = grade
        guard next.timeline.setShotVolume(segmentID: target.id, gainDB: rounded, sourceDuration: sourceDurationTime),
              next.timeline != grade.timeline else { return }
        let label = rounded == 0 ? "Reset Shot Volume" : "Set Shot Volume"
        edit(label, scope: .timeline, grade: next, mergeKey: "shotVolume.\(target.id.uuidString)")
    }

    /// Copies the source shot's volume to every shot with sound, leaving Silent shots' stored volumes untouched.
    func applyShotVolumeToAll(from segmentID: UUID? = nil) {
        guard hasAudioTrack, let target = speedTarget(segmentID), target.audioMode != .mute else { return }
        let volume = Self.roundedShotVolume(shotVolume(for: target.id))
        let audibleShots = timelineSegments.filter { $0.kind == .clip && $0.audioMode != .mute }
        var next = grade
        for shot in audibleShots {
            next.timeline.setShotVolume(segmentID: shot.id, gainDB: volume, sourceDuration: sourceDurationTime)
        }
        guard next.timeline != grade.timeline else { return }
        edit("Set Volume of All Shots", scope: .timeline, grade: next)
    }

    /// Resets every shot's volume to 0 dB, including Silent shots.
    func resetAllShotVolumes() {
        guard retimeUnavailableReason == nil, hasAudioTrack, grade.timeline.hasShotVolumes else { return }
        var next = grade
        guard next.timeline.setAllShotVolumes(gainDB: 0, sourceDuration: sourceDurationTime),
              next.timeline != grade.timeline else { return }
        edit("Reset All Shot Volumes", scope: .timeline, grade: next)
    }

    /// Opens the transport Shot Volume popover for the target shot, or reports why it cannot open.
    func openShotVolumePopover() {
        if let reason = shotVolumeDisabledReason() {
            reportWorkflowStatus(reason)
            return
        }
        if goToTimePresented { goToTimePresented = false }
        shotVolumePopoverPresented = true
    }
}
