import LuttyCore
import SwiftUI

/// The Clip / Shot scope switch at the top of Style Controls (Plan 30). It appears only for a video with more than
/// one kept shot, or one that already has per-shot overrides. In Shot scope the sliders below edit additive offsets
/// for the shot under the playhead, on top of the clip's own Style Controls.
///
/// The layout is compact so it fits the inspector width (332–360 pt inside) without wrapping a
/// button or shifting the sliders underneath when overrides change.
struct ShotPictureScopeHeader: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.showsShotPictureScope {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    LuttySegments(
                        title: "Adjustments Scope",
                        selection: Binding(
                            get: { workspace.pictureEditScope },
                            set: { if workspace.pictureEditScope != $0 { workspace.pictureEditScope = $0 } }
                        ),
                        choices: [
                            LuttyChoice(.clip, "Clip"),
                            LuttyChoice(.shot, shotTitle),
                        ],
                        showsTitle: true,
                        detail: { scope in
                            switch scope {
                            case .clip:
                                "Edit Adjustments for the whole clip. Per-shot overrides stay on top."
                            case .shot:
                                "Edit offsets for the shot under the playhead. They layer on the clip's Adjustments."
                            }
                        }
                    )
                    LuttyIconButton(title: "Previous Shot", systemImage: "chevron.left",
                                    detail: "Step to the start of the previous shot.") {
                        stepShot(workspace.selectPreviousShot)
                    }
                    .disabled(!workspace.canSelectPreviousShot)
                    LuttyIconButton(title: "Next Shot", systemImage: "chevron.right",
                                    detail: "Step to the start of the next shot.") {
                        stepShot(workspace.selectNextShot)
                    }
                    .disabled(!workspace.canSelectNextShot)
                }
                status
                if workspace.isEditingShotPicture || workspace.hasAnyShotPictureOverride {
                    resetRow
                }
            }
            .padding(.bottom, 2)
        }
    }

    // MARK: Scope

    private var isResolvingBoundaries: Bool {
        workspace.isSnappedShotSegmentsLoading
    }

    private var boundariesUnavailable: Bool {
        !isResolvingBoundaries && (workspace.previewLoadFailed || workspace.snappedShotSegments == nil)
    }

    private var shotTitle: String {
        workspace.activeShotPictureShot.map { "Shot \($0.index)" } ?? "Shot"
    }

    private func stepShot(_ action: () -> Void) {
        action()
        guard let shot = workspace.activeShotPictureShot else { return }
        let state = workspace.activeShotHasPictureOverride ? "has overrides" : "no overrides"
        luttyAnnounce("Shot \(shot.index) of \(workspace.shotPictureShots.count), \(state)", group: "shot")
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        if workspace.isEditingShotPicture {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    LuttyStatusPill(
                        "Editing \(shotTitle) offsets",
                        icon: "slider.horizontal.3",
                        tint: LuttyTheme.accent
                    )
                    if let shot = workspace.activeShotPictureShot, !isResolvingBoundaries, !boundariesUnavailable {
                        Text("\(shot.index) of \(workspace.shotPictureShots.count)")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    Spacer(minLength: 0)
                }

                if isResolvingBoundaries {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                            .accessibilityHidden(true)
                        caption("Finding shot boundaries…")
                    }
                    .accessibilityElement(children: .combine)
                } else if boundariesUnavailable {
                    caption(workspace.previewLoadFailed
                            ? "Video preview unavailable."
                            : "Shot boundaries unavailable.")
                } else if workspace.activeShotPictureOwner == nil {
                    caption("In a gap. Use arrows to step to a shot.")
                } else if workspace.activeShotPictureShot != nil {
                    caption(workspace.activeShotHasPictureOverride
                            ? "Has overrides · layers on Clip Adjustments."
                            : "No overrides yet · layers on Clip Adjustments.")
                } else {
                    caption("Offsets layer on Clip Adjustments.")
                }
            }
        } else if workspace.hasAnyShotPictureOverride {
            let count = workspace.shotPictureOverrideCount
            caption(count == 1 ? "1 shot has overrides." : "\(count) shots have overrides.")
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 16, alignment: .topLeading)
    }

    // MARK: Reset

    private var resetRow: some View {
        let count = workspace.shotPictureOverrideCount
        return HStack(spacing: 8) {
            if workspace.isEditingShotPicture {
                LuttyIconButton(title: "Reset Shot", systemImage: "arrow.counterclockwise",
                                detail: "Remove this shot's overrides so it shows the clip's Adjustments.",
                                shortcut: .resetPicture,
                                showsTitle: true, action: workspace.resetActiveShotPicture)
                    .disabled(!workspace.activeShotHasPictureOverride || !workspace.canEditActiveShotPicture)
                    .accessibilityValue(workspace.activeShotPictureShot.map { "Shot \($0.index)" } ?? "")
                Spacer(minLength: 8)
            }
            LuttyIconButton(title: count > 0 ? "Reset All (\(count))" : "Reset All",
                            systemImage: "xmark.circle",
                            detail: "Remove the per-shot overrides from every shot in this clip. Undo restores them.",
                            showsTitle: true, action: workspace.resetAllShotPictures)
                .disabled(!workspace.hasAnyShotPictureOverride)
                .accessibilityLabel("Reset All Shots")
                .accessibilityValue(count == 0 ? ""
                    : (count == 1 ? "1 shot with overrides" : "\(count) shots with overrides"))
            if !workspace.isEditingShotPicture {
                Spacer(minLength: 0)
            }
        }
    }
}
