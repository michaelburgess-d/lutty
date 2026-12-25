import LuttyCore
import LuttyDesignSystem
import LuttyTimeline
import SwiftUI

/// Shared per-shot volume slider and all-shots buttons used in `AudioShotAndJoinCard` and `SelectedShotControls`.
@MainActor
struct ShotVolumeControl: View {
    @ObservedObject var workspace: Workspace
    let segment: TimelineSegment
    var showsLevelDialogue: Bool = true

    var body: some View {
        let volume = workspace.shotVolume(for: segment.id)
        let formattedVolume = SingleClipShotNaming.formatVolume(volume)
        let shotName = SingleClipShotNaming.shotTitle(for: segment, in: workspace.timelineSegments)
        let sliderDisabledReason = workspace.shotVolumeDisabledReason(for: segment.id)
        let gainName = workspace.grade.audio.normalizeLoudness ? "Trim after normalising" : "Gain"
        let sliderTooltipDetail = "Changes this shot only. \(gainName) changes the whole video."

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttySlider(
                title: "Shot Volume",
                value: Binding(
                    get: { workspace.shotVolume(for: segment.id) },
                    set: { workspace.setShotVolume(segment.id, to: $0) }
                ),
                range: TimelineEdits.shotVolumeRange,
                step: 0.5,
                optionKeyStep: 0.1,
                unit: .decibels,
                marker: 0,
                readout: formattedVolume,
                resetTo: 0,
                accessibilityTitle: "\(shotName) volume",
                accessibilityValue: Workspace.spokenShotVolume(volume),
                defaultLabel: "0.0 dB",
                onEditingChanged: workspace.sliderEditing
            )
            .optionTooltip("Shot Volume", detail: sliderTooltipDetail)
            .accessibilityHint(sliderDisabledReason ?? "Changes this shot only.")
            .luttyDisabled(reason: sliderDisabledReason, title: "Shot Volume")
            .accessibilityIdentifier("lutty.shot.volume")

            if workspace.hasMultipleClipShots {
                let applyAllReason = workspace.applyShotVolumeToAllDisabledReason(from: segment.id)
                let resetAllReason = workspace.resetAllShotVolumesDisabledReason
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    Button("Apply to All Shots") {
                        workspace.applyShotVolumeToAll(from: segment.id)
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip(
                        "Apply to All Shots",
                        detail: "Sets every shot with sound to \(formattedVolume). Silent shots keep their volume."
                    )
                    .luttyDisabled(reason: applyAllReason, title: "Apply to All Shots")
                    .accessibilityIdentifier("lutty.shot.volume.applyAll")

                    Button("Reset All Shot Volumes") {
                        workspace.resetAllShotVolumes()
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .optionTooltip(
                        "Reset All Shot Volumes",
                        detail: "Sets every shot to 0 dB, including Silent shots."
                    )
                    .luttyDisabled(reason: resetAllReason, title: "Reset All Shot Volumes")
                    .accessibilityIdentifier("lutty.shot.volume.resetAll")

                    if showsLevelDialogue && workspace.showsLevelDialogue {
                        LevelDialogueButton(workspace: workspace)
                    }
                }
            }
        }
    }
}

/// Shared Level Dialogue / Cancel Levelling action shown whenever a video clip has more than one shot.
@MainActor
struct LevelDialogueButton: View {
    @ObservedObject var workspace: Workspace
    var fullWidth: Bool = false

    var body: some View {
        if workspace.isLevellingDialogue {
            Button {
                workspace.cancelDialogueLevelling()
            } label: {
                if fullWidth {
                    Label("Cancel Levelling", systemImage: "xmark.circle")
                        .frame(maxWidth: .infinity)
                } else {
                    Text("Cancel Levelling")
                }
            }
            .buttonStyle(LuttyButtonStyle(compact: !fullWidth))
            .optionTooltip(
                "Cancel Levelling",
                detail: "Stops measuring speech loudness. Shot volumes stay unchanged."
            )
            .accessibilityIdentifier("lutty.shot.volume.levelDialogue.cancel")
        } else {
            let levelDialogueReason = workspace.levelDialogueDisabledReason
            Button {
                workspace.levelDialogue()
            } label: {
                if fullWidth {
                    Label("Level Dialogue", systemImage: "waveform.badge.magnifyingglass")
                        .frame(maxWidth: .infinity)
                } else {
                    Text("Level Dialogue")
                }
            }
            .buttonStyle(LuttyButtonStyle(compact: !fullWidth))
            .optionTooltip(
                "Level Dialogue",
                detail: "Sets each speaking shot’s volume so speech stays at a similar level across shots."
            )
            .luttyDisabled(reason: levelDialogueReason, title: "Level Dialogue")
            .accessibilityIdentifier("lutty.shot.volume.levelDialogue")
        }
    }
}

/// Compact popover anchored to the transport timecode readout, opened from Command Palette's **Set Shot Volume…**.
@MainActor
struct ShotVolumePopover: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var input = ValueBox<String>("")
    @StateObject private var errorMessage = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    private var title: String {
        guard let target = workspace.shotVolumeTarget else { return "Shot Volume" }
        return "\(SingleClipShotNaming.shotTitle(for: target, in: workspace.timelineSegments)) Volume"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)

            TextField("+4.0 or −6.0", text: $input.value)
                .textFieldStyle(.plain)
                .font(LuttyTheme.secondaryFont.monospaced())
                .monospacedDigit()
                .focused($fieldFocused)
                .padding(.horizontal, 8)
                .frame(height: LuttyTheme.formControlHeight)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(LuttyTheme.canvas)
                }
                .onSubmit { applyVolume() }
                .onChange(of: input.value) { _, _ in
                    if errorMessage.value != nil { errorMessage.value = nil }
                }
                .accessibilityLabel("\(title) in decibels")
                .accessibilityIdentifier("lutty.transport.shotVolume.input")

            if let error = errorMessage.value {
                Text(error)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Type a number from −24 to 12 dB.")
                    .font(LuttyTheme.microFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }

            HStack(spacing: 6) {
                Spacer(minLength: 4)

                Button("Cancel") {
                    workspace.shotVolumePopoverPresented = false
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .keyboardShortcut(.cancelAction)
                .optionTooltip("Cancel", detail: "Closes this and leaves the shot’s volume unchanged.")

                Button("Set") {
                    applyVolume()
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                .optionTooltip("Set Shot Volume", detail: "Sets this shot’s volume to the typed value.")
            }
        }
        .padding(12)
        .frame(width: 260)
        .background(LuttyTheme.popoverSurface)
        .onExitCommand { workspace.shotVolumePopoverPresented = false }
        .onAppear {
            let current = workspace.shotVolumeTarget.map { workspace.shotVolume(for: $0.id) } ?? 0
            let readout = SingleClipShotNaming.formatVolume(current)
            input.value = ValueEntryFormat(unit: .decibels).startingText(readout: readout, value: current)
            errorMessage.value = nil
            fieldFocused = true
        }
    }

    private func applyVolume() {
        guard let target = workspace.shotVolumeTarget,
              workspace.shotVolumeDisabledReason(for: target.id) == nil else {
            workspace.shotVolumePopoverPresented = false
            return
        }
        let trimmed = input.value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch ValueEntryFormat(unit: .decibels).parse(trimmed, range: TimelineEdits.shotVolumeRange) {
        case .value(let dB):
            workspace.setShotVolume(target.id, to: dB)
            errorMessage.value = nil
            workspace.shotVolumePopoverPresented = false
        case .rejected(let message):
            errorMessage.value = message
            luttyAnnounce(message, urgent: true)
        }
    }
}
