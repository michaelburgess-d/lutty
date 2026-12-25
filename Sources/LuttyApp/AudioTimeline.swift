import LuttyCore
import SwiftUI

/// The timeline's leading audio control (`UX-075`, `UX-089`, `A1-13`).
///
/// Uses `LuttyRailCell` (`26 × 24` minimum target) inside the LHS rail:
/// - When the clip has no audio track, renders a quiet dimmed speaker-slash icon.
/// - Otherwise renders one stable three-state **Mute Audio** cell (plain speaker, speaker + accent
///   dot when audio processing or channel mutes are active, slashed speaker when muted/removed).
struct AudioTimelineLeadingControls: View {
    @ObservedObject var workspace: Workspace
    var compact = false

    init(workspace: Workspace, compact: Bool = false) {
        self.workspace = workspace
        self.compact = compact
    }

    private var hasAudioProcessing: Bool {
        let edits = workspace.ignoringSliderTicks { workspace.grade.audio }
        return edits.leftMuted || edits.rightMuted || edits.normalizeLoudness
            || abs(edits.gainDB) > 0.05 || edits.hasCleanupAdjustments || edits.hasEQAdjustments
            || edits.hasVoiceReplacements
    }

    var body: some View {
        let edits = workspace.ignoringSliderTicks { workspace.grade.audio }
        if workspace.audioChannelCount == 0 {
            Image(systemName: "speaker.slash")
                .font(LuttyTheme.iconSmallFont)
                .foregroundStyle(LuttyTheme.muted)
                .frame(minWidth: 26, minHeight: 24)
                .accessibilityLabel("No audio track")
                .optionTooltip("No Audio Track", detail: "This clip has no audio track.")
        } else {
            let isSilent = edits.muted || edits.removed || (edits.leftMuted && edits.rightMuted)
            let showEditedDot = !isSilent && hasAudioProcessing
            let title = edits.removed ? "Restore Audio Track" : (isSilent ? "Unmute Audio" : "Mute Audio")
            let detail = edits.removed
                ? "Audio track is removed from preview and export. Click to restore it."
                : (isSilent
                    ? "Unmutes this clip's audio in preview and export."
                    : (showEditedDot
                        ? "Mutes this clip's audio in preview and export. Audio edits are active."
                        : "Mutes this clip's audio in preview and export."))
            LuttyRailCell(
                title: title,
                detail: detail,
                tint: isSilent ? LuttyTheme.secondary : LuttyTheme.primary
            ) {
                var next = workspace.grade
                if next.audio.removed {
                    next.audio.removed = false
                    workspace.edit("Restore Audio Track", scope: .audio, grade: next)
                } else if next.audio.muted {
                    next.audio.muted = false
                    workspace.edit("Unmute Audio", scope: .audio, grade: next)
                } else if next.audio.leftMuted && next.audio.rightMuted {
                    next.audio.leftMuted = false
                    next.audio.rightMuted = false
                    workspace.edit("Unmute Audio", scope: .audio, grade: next)
                } else {
                    next.audio.muted = true
                    workspace.edit("Mute Audio", scope: .audio, grade: next)
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: isSilent ? "speaker.slash" : "speaker.wave.2")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    if showEditedDot {
                        Circle()
                            .fill(LuttyTheme.accent)
                            .frame(width: 5, height: 5)
                            .offset(x: 3, y: -2)
                    }
                }
            }
            .accessibilityValue(isSilent ? "Muted" : (showEditedDot ? "Active with edits" : "Active"))
        }
    }
}
