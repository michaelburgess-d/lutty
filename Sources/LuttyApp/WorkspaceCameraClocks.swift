import Foundation
import LuttyCore
import LuttyProject

/// Per-camera clock corrections in the active project, with one-step undo and background metadata reads.
@MainActor
extension Workspace {
    /// Current per-camera clock offsets for the active project.
    var cameraClocks: CameraClocks {
        CameraClocks(libraryGlobal.cameraClocks)
    }

    var hasCameraClockCorrections: Bool {
        !cameraClocks.isEmpty
    }

    /// Confirmed native metadata already held in memory for `url`, excluding provisional Spotlight entries.
    func cachedMetadata(for url: URL) -> MediaMetadata? {
        mediaCatalog.confirmedMetadata(for: url) ?? FinishScreen.loaded?.metadata(for: url)
    }

    /// Returns `(reference, other)` when exactly two files are selected.
    /// The reference is the current file if it is selected, otherwise the lead (in Style & Send) or first path.
    func clockMatchPair(targets: Set<URL>? = nil, preferredReference: URL? = nil) -> (reference: URL, other: URL)? {
        let chosen: Set<URL>
        let candidate: URL?
        if let targets {
            chosen = targets
            candidate = preferredReference.flatMap { chosen.contains($0) ? $0 : nil }
                ?? selection.flatMap { chosen.contains($0) ? $0 : nil }
        } else if FinishScreen.coversWindow, let screen = FinishScreen.loaded {
            chosen = screen.selection.selected
            candidate = screen.selection.current.flatMap { chosen.contains($0) ? $0 : nil }
                ?? screen.selection.lead
        } else {
            chosen = editPasteTargets
            candidate = selection
        }
        guard chosen.count == 2 else { return nil }
        let ordered = chosen.sorted { $0.path < $1.path }
        let reference = candidate.flatMap { chosen.contains($0) ? $0 : nil } ?? ordered[0]
        guard let other = ordered.first(where: { $0 != reference }) else { return nil }
        return (reference, other)
    }

    /// True when exactly two files are selected and they are not already known to be from the same camera.
    ///
    /// When metadata has not been read yet, the command is still offered and validates off the main actor
    /// when invoked so it can explain why if matching is not possible.
    func canOfferMatchCameraClocks(targets: Set<URL>? = nil, preferredReference: URL? = nil) -> Bool {
        guard hasActiveProject, let pair = clockMatchPair(targets: targets, preferredReference: preferredReference) else {
            return false
        }
        if let refMeta = cachedMetadata(for: pair.reference),
           let otherMeta = cachedMetadata(for: pair.other),
           let refKey = CameraClocks.cameraKey(make: refMeta.make, model: refMeta.model),
           let otherKey = CameraClocks.cameraKey(make: otherMeta.make, model: otherMeta.model),
           refKey == otherKey {
            return false
        }
        return true
    }

    /// Disabled reason for the Command Palette's Match Camera Clocks entry.
    func matchCameraClocksUnavailableReason(targets: Set<URL>? = nil, preferredReference: URL? = nil) -> String? {
        guard hasActiveProject else { return "Open or start a project first" }
        guard let pair = clockMatchPair(targets: targets, preferredReference: preferredReference) else {
            return "Select two files from different cameras"
        }
        if let refMeta = cachedMetadata(for: pair.reference),
           let otherMeta = cachedMetadata(for: pair.other),
           let refKey = CameraClocks.cameraKey(make: refMeta.make, model: refMeta.model),
           let otherKey = CameraClocks.cameraKey(make: otherMeta.make, model: otherMeta.model),
           refKey == otherKey {
            return "Both selected files are from the same camera"
        }
        return nil
    }

    /// Matches the other camera's clock to the reference file's camera, reading any missing
    /// metadata off the main actor. Records one undo step and persists to the project library.
    func matchCameraClocks(targets: Set<URL>? = nil, preferredReference: URL? = nil) {
        guard hasActiveProject else {
            reportClockResult("Open or start a project first.")
            return
        }
        guard let pair = clockMatchPair(targets: targets, preferredReference: preferredReference) else {
            reportClockResult("Select two files from different cameras to match their clocks.")
            return
        }
        let mountID = projectSession.mountID
        let knownRef = cachedMetadata(for: pair.reference)
        let knownOther = cachedMetadata(for: pair.other)

        Task { @MainActor [weak self] in
            guard let self else { return }
            let refMeta: MediaMetadata
            let otherMeta: MediaMetadata
            do {
                if let knownRef {
                    refMeta = knownRef
                } else {
                    refMeta = try await Task.detached(priority: .userInitiated) {
                        try await MediaMetadataReader.read(pair.reference)
                    }.value
                }
                if let knownOther {
                    otherMeta = knownOther
                } else {
                    otherMeta = try await Task.detached(priority: .userInitiated) {
                        try await MediaMetadataReader.read(pair.other)
                    }.value
                }
            } catch {
                guard self.projectSession.mountID == mountID else { return }
                self.reportClockResult("Couldn’t read camera details. \(FailureText.plainReason(for: error))")
                return
            }

            guard self.projectSession.mountID == mountID else { return }
            let before = self.cameraClocks
            do {
                let result = try before.matching(reference: .init(refMeta), other: .init(otherMeta))
                if result.clocks != before {
                    guard self.editHistory.record(
                        EditHistoryClockChange(before: before, after: result.clocks),
                        label: "Match Camera Clocks"
                    ) else { return }
                    self.saveCameraClocks(result.clocks)
                    self.scheduleLibraryWrite()
                }
                self.reportClockResult(result.message)
            } catch let error as CameraClocks.MatchError {
                self.reportClockResult(error.reason)
            } catch {
                self.reportClockResult(FailureText.plainReason(for: error))
            }
        }
    }

    /// Clears all camera clock corrections in the active project as one undo step.
    func resetCameraClocks() {
        let before = cameraClocks
        guard !before.isEmpty else { return }
        let after = CameraClocks()
        guard editHistory.record(
            EditHistoryClockChange(before: before, after: after),
            label: "Reset Camera Clocks"
        ) else { return }
        saveCameraClocks(after)
        scheduleLibraryWrite()
        reportClockResult("Camera clock corrections cleared.")
    }

    private func reportClockResult(_ message: String) {
        reportWorkflowStatus(message)
        if FinishScreen.coversWindow {
            FinishScreen.loaded?.say(message)
        }
    }

    /// Persists `clocks` to the library global state and refreshes all views that depend on capture times.
    func saveCameraClocks(_ clocks: CameraClocks) {
        let stored = clocks.stored
        libraryGlobal.cameraClocks = stored
        pendingLibraryMutations.cameraClocks = .some(stored)
        cameraClocksDidChange()
    }

    /// Invalidates sort/section caches, tooltips, Media Info, Style & Send, and Reel plans after offsets change.
    func cameraClocksDidChange(notifyReel: Bool = true) {
        cameraClocksRevision += 1
        mediaCatalog.setCameraClocks(cameraClocks)
        invalidateMediaLists()
        if notifyReel, unifyLoaded {
            unify.cameraClocksChanged()
        }
    }
}
