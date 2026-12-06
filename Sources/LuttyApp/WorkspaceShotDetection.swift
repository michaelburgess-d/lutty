import AppKit
import AVFoundation
import LuttyCore
import SwiftUI

/// Detected shot changes for one source, kept in exact source time so cuts, deletes and speed
/// changes never move them. Session-only: nothing here is saved, recorded or exported until accepted.
struct ShotSuggestions {
    struct CutID: Hashable {
        let value: Int64
        let timescale: Int32
    }

    struct Cut {
        let sourceTime: CMTime
        let score: Double
        var id: CutID { CutID(value: sourceTime.value, timescale: sourceTime.timescale) }
    }

    let source: URL
    let fingerprint: SourceFingerprint
    /// Ascending source order.
    var cuts: [Cut]
}

/// A suggestion that lies inside playing footage and away from a committed cut, placed on the edited clock.
struct VisibleShotSuggestion: Identifiable {
    let cut: ShotSuggestions.Cut
    let editedTime: Double
    var id: ShotSuggestions.CutID { cut.id }
}

@MainActor
struct ShotSuggestionState {
    enum Phase: Equatable {
        case idle, detecting, accepting
    }

    var suggestions: ShotSuggestions?
    var selected: ShotSuggestions.CutID?
    var phase = Phase.idle
    /// The Background Jobs handle, shown only once detection has run for 500 ms.
    var delayedJob: DelayedBackgroundJob?
    var job: UUID? { delayedJob?.jobID }
}

/// Shot detection: opt-in, native video only, using the on-device heuristic detector with no model download.
@MainActor
extension Workspace {
    var canDetectShots: Bool {
        guard let selection, isVideo, !MediaFormats.isMatroska(selection), sourceDuration > 0 else { return false }
        return shots.phase == .idle
    }

    var shotDetectionUnavailableReason: String? {
        guard let selection, isVideo else { return "Open a video to detect its shots." }
        if MediaFormats.isMatroska(selection) { return "Shot detection needs a native video file. MKV isn’t supported." }
        if sourceDuration <= 0 { return "Wait for the video to finish loading." }
        return switch shots.phase {
        case .idle: nil
        case .detecting: "Detecting shots…"
        case .accepting: "Adding suggested cuts…"
        }
    }

    /// Suggestions on the edited clock, excluding committed cuts and nonplaying footage.
    var visibleShotSuggestions: [VisibleShotSuggestion] {
        guard let suggestions = shots.suggestions, suggestions.source == selection, isVideo,
              !suggestions.cuts.isEmpty else { return [] }
        let clips = timelineSegments
            .filter { !$0.isGap && !$0.isFreeze && $0.sourceEnd > $0.sourceStart && $0.end > $0.start }
        guard !clips.isEmpty else { return [] }
        var visible: [VisibleShotSuggestion] = []
        for cut in suggestions.cuts {
            let source = cut.sourceTime
            // The last clip whose source range starts before this time.
            var lower = 0
            var upper = clips.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if clips[middle].sourceStartTime < source { lower = middle + 1 } else { upper = middle }
            }
            guard lower > 0 else { continue }
            let clip = clips[lower - 1]
            guard source < clip.sourceEndTime else { continue }
            let edited = clip.editedTime(forSourceTime: source).seconds
            guard edited.isFinite, edited > 0, edited < duration else { continue }
            visible.append(VisibleShotSuggestion(cut: cut, editedTime: edited))
        }
        return visible
    }

    var selectedShotSuggestion: VisibleShotSuggestion? {
        guard let id = shots.selected else { return nil }
        return visibleShotSuggestions.first { $0.id == id }
    }

    /// Finds shot changes in the selected video and shows them as suggested cuts. Nothing is edited.
    func detectShots() {
        guard let source = selection, canDetectShots else {
            if let reason = shotDetectionUnavailableReason { status = reason }
            return
        }
        guard let fingerprint = SourceFingerprint(source) else {
            status = "The video file is missing or unreadable."
            return
        }
        cancelShotWork(detail: nil)
        shotRequest += 1
        let request = shotRequest
        let name = source.lastPathComponent
        shots.phase = .detecting
        status = "Detecting shots in \(name)…"
        // The detector reports no progress, so the job row stays indeterminate.
        shots.delayedJob = jobs.startDelayed(
            after: .milliseconds(500),
            "Detect Shots",
            kind: .media,
            detail: name,
            isStillValid: { [weak self] in
                guard let self else { return false }
                return self.shotRequest == request && self.shots.phase == .detecting
            },
            cancellation: { [weak self] in
                self?.cancelShotDetection()
            }
        )
        shotTask = Task { [weak self] in
            let outcome: Result<ShotDetection.Result, Error>
            do {
                outcome = .success(try await ShotDetection.detect(source))
            } catch {
                outcome = .failure(error)
            }
            // A newer request, a selection change or a cancel already cleaned up; this result belongs to nobody.
            guard let self, self.shotRequest == request, !Task.isCancelled else { return }
            self.finishShotDetection(outcome, source: source, fingerprint: fingerprint)
        }
    }

    /// Stops a running detection. Suggestions from an earlier run stay.
    func cancelShotDetection() {
        guard shots.phase == .detecting else { return }
        cancelShotWork(detail: "Stopped. Nothing was changed.")
        status = "Shot detection stopped."
    }

    func selectShotSuggestion(_ suggestion: VisibleShotSuggestion) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        // Delete stays with sections: a selected suggestion never leaves a section selected underneath it.
        selectedTimelineSegment = nil
        selectedMomentID = nil
        shots.selected = suggestion.id
        scrub(to: suggestion.editedTime, precise: true)
    }

    func acceptSelectedShotSuggestion() {
        guard let suggestion = selectedShotSuggestion else {
            status = "Select a suggested cut to accept it."
            return
        }
        acceptShotSuggestion(suggestion)
    }

    func acceptShotSuggestion(_ suggestion: VisibleShotSuggestion) {
        acceptShotSuggestions([suggestion.cut])
    }

    func acceptAllShotSuggestions() {
        acceptShotSuggestions(visibleShotSuggestions.map(\.cut))
    }

    func dismissSelectedShotSuggestion() {
        guard let id = shots.selected else { return }
        dismissShotSuggestion(id)
    }

    func dismissShotSuggestion(_ id: ShotSuggestions.CutID) {
        guard shots.phase == .idle, shots.suggestions != nil else { return }
        shots.suggestions?.cuts.removeAll { $0.id == id }
        if shots.selected == id { shots.selected = nil }
        status = "Suggested cut dismissed."
    }

    func dismissShotSuggestions() {
        guard shots.suggestions != nil else { return }
        shots.suggestions = nil
        shots.selected = nil
        status = "Suggested cuts dismissed."
    }

    /// Called from `selection`'s didSet: any run for the previous file is cancelled and never lands.
    func shotSelectionChanged() {
        cancelShotWork(detail: "Stopped because another file was opened.")
        shots.suggestions = nil
        shots.selected = nil
        shotPictureSelectionChanged()
    }

    private func cancelShotWork(detail: String?) {
        shotRequest += 1
        shotTask?.cancel()
        shotTask = nil
        shots.phase = .idle
        let job = shots.delayedJob
        shots.delayedJob = nil
        job?.finish(state: .cancelled, detail: detail)
    }

    private func finishShotDetection(_ outcome: Result<ShotDetection.Result, Error>, source: URL,
                                     fingerprint: SourceFingerprint) {
        shotTask = nil
        shots.phase = .idle
        let job = shots.delayedJob
        shots.delayedJob = nil
        let result: ShotDetection.Result
        switch outcome {
        case .failure(let error):
            if error is CancellationError {
                job?.finish(state: .cancelled)
                return
            }
            let message = "Shot detection couldn’t finish: \(error.localizedDescription)"
            job?.finish(state: .failed, detail: error.localizedDescription)
            reportShots(message)
            return
        case .success(let value):
            result = value
        }
        guard selection == source else {
            job?.finish(state: .cancelled)
            return
        }
        guard SourceFingerprint(source) == fingerprint else {
            job?.finish(state: .failed, detail: "The video changed on disk.")
            reportShots("The video changed on disk during shot detection. Detect shots again.")
            return
        }
        let cuts = result.boundaries
            .filter { $0.sourceTime.isNumeric && $0.sourceTime > .zero }
            .sorted { $0.sourceTime < $1.sourceTime }
            .map { ShotSuggestions.Cut(sourceTime: $0.sourceTime, score: $0.score) }
        shots.suggestions = ShotSuggestions(source: source, fingerprint: fingerprint, cuts: cuts)
        shots.selected = nil
        let visible = visibleShotSuggestions.count
        let message = if cuts.isEmpty {
            "No shot changes found."
        } else if visible == 0 {
            "Found \(Self.cutCount(cuts.count)), all already cut or outside the kept footage."
        } else {
            "Found \(Self.cutCount(visible)). Review them from Timeline Sections."
        }
        job?.finish(detail: visible == 0 ? "No new cuts" : Self.cutCount(visible))
        reportShots(message)
    }

    /// One `.timeline` edit for every accepted cut, keeping the playhead, speeds and freeze frames.
    private func acceptShotSuggestions(_ accepted: [ShotSuggestions.Cut]) {
        guard let selected = selection, let suggestions = shots.suggestions, suggestions.source == selected,
              shots.phase == .idle else { return }
        guard !accepted.isEmpty else {
            status = "There are no suggested cuts to accept."
            return
        }
        let cuts = grade.timeline
        let revision = navigationRevision
        let times = accepted.map(\.sourceTime)
        shotRequest += 1
        let request = shotRequest
        shots.phase = .accepting
        status = accepted.count == 1 ? "Adding the suggested cut…" : "Adding \(accepted.count) suggested cuts…"
        shotTask = Task { [weak self] in
            guard let self else { return }
            var updated = cuts
            let splits: [TimelineEdits.SourceSplit]
            let snapped: [TimelineSegment]?
            do {
                let frames = try await timelineLoad.value {
                    try await VideoFrameTimeline.load(from: selected)
                }
                splits = try await updated.applySplits(atSourceTimes: times, using: frames)
                snapped = cuts.hasRetimeEdits ? nil : try? await frames.snappedSegments(for: updated)
            } catch {
                guard shotRequest == request else { return }
                shotTask = nil
                shots.phase = .idle
                if !(error is CancellationError) {
                    status = "Could not add the suggested cuts: \(error.localizedDescription) Try again."
                }
                return
            }
            guard shotRequest == request, !Task.isCancelled else { return }
            shotTask = nil
            shots.phase = .idle
            guard selection == selected, grade.timeline == cuts, navigationRevision == revision else {
                if selection == selected {
                    status = "No cuts added because the timeline changed meanwhile. Try again."
                }
                return
            }
            guard SourceFingerprint(selected) == suggestions.fingerprint else {
                shots.suggestions = nil
                shots.selected = nil
                reportShots("The video changed on disk, so its suggested cuts were cleared. Detect shots again.")
                return
            }
            let added = splits.count(where: { $0.sectionID != nil })
            guard added > 0 else {
                status = "No cuts added. Those positions are already cut or outside the kept footage."
                return
            }
            let currentTime = queuedSeek?.time ?? activeSeek ?? player.currentTime()
            let resume = currentTime.isNumeric ? currentTime.seconds : playhead
            var next = grade
            next.timeline = updated
            TimelineEdits.syncShotGrades(&next.shotGrades, from: cuts, to: next.timeline)
            if let snapped { cacheSnappedShotSegments(snapped, for: selected, timeline: next.timeline) }
            edit(added == 1 ? "Accept Shot Split" : "Accept \(added) Shot Splits", scope: .timeline, grade: next)
            shots.selected = nil
            // Splits keep the edited clock. A retimed carrier is rebuilt once for its new section boundaries.
            if cuts.hasRetimeEdits { reloadTimeline(selected, at: resume) }
            let skipped = splits.count - added
            let summary = added == 1 ? "Added 1 cut. Undo to remove it." : "Added \(added) cuts in one edit. Undo to remove them."
            reportShots(skipped > 0 ? summary + " \(skipped) other suggestions could not be added."
                        : summary)
        }
    }

    private func reportShots(_ message: String) {
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    static func cutCount(_ count: Int) -> String {
        count == 1 ? "1 suggested cut" : "\(count) suggested cuts"
    }
}
