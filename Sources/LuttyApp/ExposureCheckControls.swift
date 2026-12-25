import LuttyCore
import LuttyDesignSystem
import SwiftUI

// Check Exposure, in Adjustments › Light: where the finished picture has lost its bright or dark detail.

/// An answer, for as long as the file, its edit and the frame stay as they were measured.
struct ShownExposureCheck {
    let check: ExposureCheck
    /// The lost pixels are marked in the viewer.
    var showsArea = false
}

/// The same for every redraw, because the viewer draws again when its overlay changes.
private let lostDetailOverlayID = UUID()

extension Workspace {
    /// Why Check Exposure can't run now. Nil when it can.
    var exposureCheckProblem: String? {
        if exposureCheckTask != nil { return "The picture is being checked." }
        guard isVideo else { return nil }
        if playing { return "Pause to check this frame." }
        return showingTimelineGap ? "Move the playhead to a frame with a picture." : nil
    }

    func checkExposure() {
        guard let asset = selection, exposureCheckProblem == nil else { return }
        clearExposureCheck()
        let engine = previewEngine, grade = grade, time: Double? = isVideo ? playhead : nil
        exposureCheckTask = Task { [weak self] in
            let work = Task.detached(priority: .userInitiated) {
                try await engine.checkExposure(source: asset, grade: grade, editedTime: time)
            }
            let result = await withTaskCancellationHandler { await work.result } onCancel: { work.cancel() }
            // Another file, edit or frame has cancelled it.
            guard let self, !Task.isCancelled else { return }
            exposureCheckTask = nil
            switch result {
            case .success(let check):
                succeeded(doing: "check the exposure")
                exposureCheck = ShownExposureCheck(check: check)
                luttyAnnounce(check.summary)
            case .failure(let error):
                report(error, doing: "check the exposure", unaffected: "The picture is unchanged.")
            }
        }
    }

    /// Called when the file, its edit or the frame changes: the answer, or the one still being measured, is out of date.
    func clearExposureCheck() {
        if let task = exposureCheckTask {
            task.cancel()
            exposureCheckTask = nil
        }
        if exposureCheck != nil { exposureCheck = nil }
    }

    /// Makes the change that was tried, then checks what it left.
    func fixExposure() {
        guard let check = exposureCheck?.check, let fix = check.fix else { return }
        var next = grade
        next.picture[keyPath: fix.control.keyPath] = fix.value
        edit(check.side == .dark ? "Recover Dark Detail" : "Recover Bright Detail", scope: .styles, grade: next)
        checkExposure()
    }

    /// Marks the lost pixels in the viewer only.
    var lostDetailOverlay: StyleMaskOverlay? {
        guard let shown = exposureCheck, shown.showsArea, let side = shown.check.side,
              stylesDrilledMaskID == nil, showsPictureAsEdited else { return nil }
        return StyleMaskOverlay(layerID: lostDetailOverlayID, lostDetail: side)
    }
}

struct ExposureCheckControls: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LuttyChip("Check Exposure", icon: "sun.max",
                          detail: "Looks for large areas that have lost their bright or dark detail in the finished picture.") {
                    workspace.checkExposure()
                }
                .luttyDisabled(reason: workspace.exposureCheckProblem, title: "Check Exposure")
                .fixedSize()
                .accessibilityIdentifier("lutty.styles.checkExposure")
                if workspace.exposureCheckTask != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Checking")
                }
            }
            if let shown = workspace.exposureCheck { answer(shown) }
        }
        .onDisappear {
            // What switches it off is gone.
            if workspace.exposureCheck?.showsArea == true { workspace.exposureCheck?.showsArea = false }
        }
    }

    private func answer(_ shown: ShownExposureCheck) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyRowNote(shown.check.summary)
                .accessibilityIdentifier("lutty.styles.exposureResult")
            HStack(spacing: 6) {
                if shown.check.side != nil {
                    LuttyChip("Show Area", icon: "eye", detail: "Marks the lost pixels in the viewer, until you switch it off.",
                              isSelected: shown.showsArea) { workspace.exposureCheck?.showsArea.toggle() }
                        .accessibilityValue(shown.showsArea ? "On" : "Off")
                }
                if let fix = shown.check.fix {
                    LuttyChip("Fix", icon: "wand.and.stars", detail: "Sets \(fix.title). ⌘Z restores it.") {
                        workspace.fixExposure()
                    }
                }
                Spacer(minLength: 0)
                LuttyCloseButton(label: "Dismiss", detail: "Hides this result.") { workspace.clearExposureCheck() }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}
