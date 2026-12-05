import LuttyCore
import SwiftUI

/// The Clip / Shot scope switch at the top of Style Controls (Plan 30). It appears only for a video with more than
/// one kept shot, or one that already has per-shot overrides. In Shot scope the sliders below edit additive offsets
/// for the shot under the playhead, on top of the clip's own Style Controls.
///
/// The layout is three compact rows so it fits the narrowest inspector (about 304 pt inside) without wrapping a
/// button or shifting the sliders underneath when overrides change.
struct ShotPictureScopeHeader: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        if workspace.showsShotPictureScope {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    HStack(spacing: 2) {
                        segment(.clip, title: "Clip",
                                detail: "Edit Style Controls for the whole clip. Per-shot overrides stay on top.")
                        segment(.shot, title: shotTitle,
                                detail: "Edit offsets for the shot under the playhead. "
                                    + "They layer on the clip's Style Controls.")
                    }
                    .padding(2)
                    .background { LuttyTheme.optionSurface(selected: false) }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Style Controls Scope")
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

    private var shotAccessibilityValue: String {
        if isResolvingBoundaries { return "Finding shot boundaries" }
        if boundariesUnavailable {
            return workspace.previewLoadFailed ? "Video preview unavailable" : "Shot boundaries unavailable"
        }
        guard let shot = workspace.activeShotPictureShot else { return "Playhead in a gap" }
        return "Shot \(shot.index) of \(workspace.shotPictureShots.count)"
    }

    private func segment(_ scope: PictureEditScope, title: String, detail: String) -> some View {
        let selected = workspace.pictureEditScope == scope
        let spokenLabel = scope == .clip ? "Clip" : "Shot"
        return Button {
            // The scope's didSet ends any pinned slider gesture.
            if workspace.pictureEditScope != scope { workspace.pictureEditScope = scope }
        } label: {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background { if selected { LuttyTheme.optionSurface(selected: true, cornerRadius: 6) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(spokenLabel)
        .accessibilityValue(scope == .shot ? shotAccessibilityValue : "")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(spokenLabel, detail: detail)
    }

    private func stepShot(_ action: () -> Void) {
        action()
        guard let shot = workspace.activeShotPictureShot else { return }
        let state = workspace.activeShotHasPictureOverride ? "has overrides" : "no overrides"
        AccessibilityNotification.Announcement("Shot \(shot.index) of \(workspace.shotPictureShots.count), \(state)")
            .post()
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        if workspace.isEditingShotPicture {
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
            } else if let shot = workspace.activeShotPictureShot {
                let count = workspace.shotPictureShots.count
                caption("Shot \(shot.index) of \(count) · "
                        + (workspace.activeShotHasPictureOverride ? "Has overrides" : "No overrides"))
            } else {
                caption("Offsets layer on Clip Style Controls.")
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
                                detail: "Remove this shot's overrides so it shows the clip's Style Controls.",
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
