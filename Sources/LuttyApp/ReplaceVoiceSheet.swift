import LuttyCore
import LuttyDesignSystem
import LuttyRecord
import SwiftUI

/// Sheet for Audio › Replace Voice…: choose a passage range, record a take or pick an audio file,
/// listen in place, review any length difference, and Keep, Retry or Cancel.
struct ReplaceVoiceSheet: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: ReplaceVoiceController

    private static let meta = PassageSheetMeta(
        title: "Replace Voice",
        subtitle: "Replace the sound of one passage without changing the clip’s length. Both joins fade smoothly.",
        closeDetail: "Close without changing the clip’s sound.",
        cancelLabel: "Cancel replacing voice",
        cancelDetail: "Discard any unkept take and leave the clip’s sound unchanged.",
        keepLabel: "Keep voice replacement",
        keepDetail: "Save this replacement into the clip’s edits in one Undo step.",
        keepDisabledReason: nil,
        minDuration: VoiceReplacement.minimumDurationSeconds,
        minHeight: 430, idealHeight: 500
    )

    var body: some View {
        PassageReplacementSheet(
            workspace: workspace, meta: Self.meta, isPresented: controller.isPresented,
            errorMessage: controller.errorMessage, dismissError: { controller.errorMessage = nil },
            start: controller.rangeStart, end: controller.rangeEnd, clipDuration: controller.clipDuration,
            rangeDisabled: controller.isRecording || controller.isValidating, keepEnabled: controller.canKeep,
            onRange: { controller.setRange($0, workspace: workspace) },
            onCancel: { controller.cancel(workspace: workspace) }, onKeep: { controller.keep(workspace: workspace) }
        ) {
            sourceSection
            if controller.candidateURL != nil { reviewSection }
        } extraFooter: {
            if controller.candidateURL != nil {
                Button("Retry") { controller.retry(workspace: workspace) }
                    .buttonStyle(LuttyButtonStyle()).disabled(controller.isRecording)
                    .accessibilityLabel("Retry voice take")
                    .optionTooltip("Retry", detail: "Discard this take and record or choose another.")
            }
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttySegments(
                title: "Source", selection: $controller.sourceMode,
                choices: ReplaceVoiceController.SourceMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true, symbol: \.symbol, detail: \.detail
            ).disabled(controller.isRecording).accessibilityLabel("Replacement voice source")

            if controller.sourceMode == .record {
                recordControls
            } else {
                PassageFileRow(
                    title: controller.candidateURL == nil ? "Choose Audio File…" : "Change Audio File…",
                    accessibilityLabel: "Choose replacement audio file",
                    tooltipTitle: "Choose Audio File", tooltipDetail: "Pick a WAV, M4A, AIFF, MP3 or other audio file.",
                    emptyNote: "Pick an existing recording to place in this range.",
                    url: controller.candidateURL,
                    detail: controller.candidateDuration.map { "Length \(VoiceReplacement.Fit.formatSeconds($0))" },
                    onChoose: { controller.chooseAudioFile(workspace: workspace) }
                )
            }
        }.padding(12).background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    private var recordControls: some View {
        let micChoices = controller.microphones.map { LuttyChoice($0.id, $0.name) }
        let hasProject = workspace.activeProject != nil
        return VStack(alignment: .leading, spacing: 10) {
            if !hasProject {
                LuttyBanner(severity: .info,
                            message: "Open or save a project to record a voice take. You can still choose an existing sound file.",
                            dismissal: .whileTrue("Clears once a project is open."))
            }
            LuttyPicker("Microphone", selection: $controller.selectedMicrophoneID, choices: micChoices,
                        placeholder: controller.microphones.isEmpty ? "No microphone found" : "Choose Microphone…")
                .disabled(controller.isRecording || controller.microphones.isEmpty || !hasProject).accessibilityLabel("Microphone")

            if controller.micPermission == .denied || controller.micPermission == .restricted {
                LuttyBanner(severity: .warning,
                            message: "Microphone access is turned off. Allow Lutty in System Settings › Privacy & Security › Microphone.",
                            dismissal: .whileTrue("Clears once microphone access is allowed."))
            }

            HStack(spacing: 10) {
                Button { controller.toggleRecording(workspace: workspace) } label: {
                    Label(controller.isRecording ? "Stop Recording" : "Record Take",
                          systemImage: controller.isRecording ? "stop.fill" : "record.circle")
                }
                .buttonStyle(LuttyButtonStyle(prominent: controller.isRecording, tint: controller.isRecording ? LuttyTheme.live : nil))
                .disabled(controller.microphones.isEmpty || !hasProject)
                .accessibilityLabel(controller.isRecording ? "Stop recording take" : "Record voice take")
                .optionTooltip(controller.isRecording ? "Stop Recording" : "Record Take",
                               detail: "Records a voice take into this project’s takes folder without playing the microphone through the speakers.")

                if controller.isRecording {
                    HStack(spacing: 8) {
                        Circle().fill(LuttyTheme.live).frame(width: 8, height: 8).accessibilityHidden(true)
                        Text(VoiceReplacement.Fit.formatSeconds(controller.recordedSeconds))
                            .font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(LuttyTheme.primary)
                        levelBar
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Recording \(VoiceReplacement.Fit.formatSeconds(controller.recordedSeconds))")
                } else {
                    LuttyRowNote("Saved to the project’s takes folder. Mic is not monitored through speakers.", font: LuttyTheme.captionFont)
                }
            }
        }
    }

    private var levelBar: some View {
        let normalised = Double(max(0, min(1, (controller.livePeakDBFS + 60) / 60)))
        return GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.elevated)
                Capsule().fill(controller.livePeakDBFS >= -2 ? LuttyTheme.live : LuttyTheme.accent)
                    .frame(width: max(2, proxy.size.width * normalised))
            }
        }.frame(width: 84, height: 6).accessibilityHidden(true)
    }

    private var reviewSection: some View {
        PassagePreviewCard(
            headerTrailing: controller.candidateURL?.lastPathComponent,
            notice: controller.currentFit?.notice,
            noticeDismiss: "Shown while the take length differs from the selected range.",
            isPreviewing: controller.isAuditioning, playLabel: "Listen in Place",
            playAccessibility: "Listen to replacement in place", stopAccessibility: "Stop in-place preview",
            playTooltipTitle: "Listen in Place", playTooltipDetail: "Plays the clip from 1 second before the passage through the replacement.",
            canPlay: controller.canKeep, onTogglePlay: { controller.toggleAudition(workspace: workspace) },
            maxSourceStart: controller.maxSourceStart,
            sourceStart: Binding(get: { controller.sourceStart }, set: { controller.updateSourceStart($0, workspace: workspace) }),
            sourceStartTitle: "Start Inside Take", sourceStartAccessibility: "Start offset inside take",
            controlsDisabled: controller.isRecording
        ) {
            LuttySlider(title: "Replacement Gain",
                        value: Binding(get: { controller.gainDB }, set: { controller.updateGainDB($0, workspace: workspace) }),
                        range: VoiceReplacement.gainRange, step: 0.5, readout: Self.formatGain(controller.gainDB),
                        resetTo: 0, accessibilityTitle: "Replacement voice gain").disabled(controller.isRecording)
        }
    }

    private static func formatGain(_ db: Double) -> String {
        let absText = abs(db).formatted(.number.precision(.fractionLength(1)))
        if db < -0.05 { return "−\(absText) dB" }
        if db > 0.05 { return "+\(absText) dB" }
        return "0.0 dB"
    }
}
