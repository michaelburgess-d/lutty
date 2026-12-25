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

    /// Metadata already held in memory for `url`, without reading disk on the main actor.
    func cachedMetadata(for url: URL) -> MediaMetadata? {
        mediaCatalog.metadata(for: url) ?? FinishScreen.loaded?.metadata(for: url)
    }

    /// Returns `(reference, other)` when exactly two files are selected. The current file is the reference.
    func clockMatchPair(targets: Set<URL>? = nil, preferredReference: URL? = nil) -> (reference: URL, other: URL)? {
        let chosen: Set<URL>
        let current: URL?
        if let targets {
            chosen = targets
            current = preferredReference ?? selection
        } else if FinishScreen.coversWindow, let screen = FinishScreen.loaded {
            chosen = screen.selection.selected
            current = screen.selection.current ?? screen.selection.lead
        } else {
            chosen = editPasteTargets
            current = selection
        }
        guard chosen.count == 2 else { return nil }
        let ordered = chosen.sorted { $0.path < $1.path }
        let reference = current.flatMap { chosen.contains($0) ? $0 : nil } ?? ordered[0]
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

    /// Matches the other camera's clock to the reference (current) file's camera, reading any missing
    /// metadata off the main actor. Records one undo step and persists to the project library.
    func matchCameraClocks(
        targets: Set<URL>? = nil,
        preferredReference: URL? = nil,
        onResult: (@MainActor (String) -> Void)? = nil
    ) {
        guard hasActiveProject else {
            let message = "Open or start a project first."
            reportWorkflowStatus(message)
            onResult?(message)
            return
        }
        guard let pair = clockMatchPair(targets: targets, preferredReference: preferredReference) else {
            let message = "Select two files from different cameras to match their clocks."
            reportWorkflowStatus(message)
            onResult?(message)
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
                let message = "Couldn’t read camera details. \(FailureText.plainReason(for: error))"
                self.reportWorkflowStatus(message)
                onResult?(message)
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
                self.reportWorkflowStatus(result.message)
                if let onResult {
                    onResult(result.message)
                } else if FinishScreen.coversWindow {
                    FinishScreen.loaded?.say(result.message)
                }
            } catch let error as CameraClocks.MatchError {
                self.reportWorkflowStatus(error.reason)
                if let onResult {
                    onResult(error.reason)
                } else if FinishScreen.coversWindow {
                    FinishScreen.loaded?.say(error.reason)
                }
            } catch {
                let message = FailureText.plainReason(for: error)
                self.reportWorkflowStatus(message)
                if let onResult {
                    onResult(message)
                } else if FinishScreen.coversWindow {
                    FinishScreen.loaded?.say(message)
                }
            }
        }
    }

    /// Clears all camera clock corrections in the active project as one undo step.
    func resetCameraClocks(onResult: (@MainActor (String) -> Void)? = nil) {
        let before = cameraClocks
        guard !before.isEmpty else { return }
        let after = CameraClocks()
        guard editHistory.record(
            EditHistoryClockChange(before: before, after: after),
            label: "Reset Camera Clocks"
        ) else { return }
        saveCameraClocks(after)
        scheduleLibraryWrite()
        let message = "Camera clock corrections cleared."
        reportWorkflowStatus(message)
        if let onResult {
            onResult(message)
        } else if FinishScreen.coversWindow {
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
    func cameraClocksDidChange() {
        cameraClocksRevision += 1
        mediaCatalog.setCameraClocks(cameraClocks)
        invalidateMediaLists()
        objectWillChange.send()
        if unifyLoaded {
            unify.cameraClocksChanged()
        }
        FinishScreen.loaded?.reelIfLoaded?.cameraClocksChanged()
    }
}
