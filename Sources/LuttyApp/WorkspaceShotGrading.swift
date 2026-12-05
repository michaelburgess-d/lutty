import Foundation
import LuttyCore

/// Dormant Plan 30 manual per-shot Picture grading helpers on `Workspace`.
/// Kept unmounted from inspector UI until read-only shell/playback callers (`Workspace.swift`,
/// `WorkspacePlayback.swift`, `WorkspaceLoading.swift`) are wired to preserve shot overrides everywhere.
@MainActor
extension Workspace {
    /// Owning timeline `Section.id` at the current playhead / displayed frame, or nil when not on a kept video frame.
    var activeShotPictureOwner: UUID? {
        guard isVideo, !showingTimelineGap else { return nil }
        let segments = retimedCarrier?.snappedSegments ?? timelineSegments
        return ShotFrameOwner.sectionID(at: lastFrameTime ?? playhead, in: segments, mode: .point)
    }

    /// Manual Picture delta stored on `sectionID`, if any.
    func shotPictureDelta(for sectionID: UUID?) -> ShotPictureDelta? {
        grade.shotGrades.pictureDelta(for: sectionID)
    }

    /// Sets or clears one manual Picture delta slider on `sectionID` and commits through edit history.
    func setShotPictureDelta(_ value: Double?, for control: ShotPictureDelta.Control,
                             on sectionID: UUID) throws {
        guard isVideo, grade.timeline.keptSectionIDs.contains(sectionID) else {
            throw LuttyError.message("Select a kept video shot before adjusting shot Picture.")
        }
        var next = grade
        var delta = next.shotGrades.pictureDelta(for: sectionID) ?? ShotPictureDelta()
        try delta.set(value, for: control)
        try next.shotGrades.setPictureDelta(delta.isEmpty ? nil : delta, for: sectionID)
        guard next.shotGrades != grade.shotGrades else { return }
        edit("Adjust Shot Picture", scope: .styles, grade: next)
    }

    /// Resets the manual Picture override for one shot section.
    func resetShotPicture(for sectionID: UUID) {
        guard grade.shotGrades[sectionID] != nil else { return }
        var next = grade
        next.shotGrades.reset(sectionID: sectionID)
        edit("Reset Shot Picture", scope: .styles, grade: next)
    }

    /// Resets all manual per-shot Picture overrides on the open clip.
    func resetAllShotPictures() {
        guard !grade.shotGrades.isEmpty else { return }
        var next = grade
        next.shotGrades.resetAll()
        edit("Reset All Shot Pictures", scope: .styles, grade: next)
    }
}
