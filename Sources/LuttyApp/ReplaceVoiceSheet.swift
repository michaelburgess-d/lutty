import LuttyCore
import LuttyDesignSystem
import LuttyRecord
import SwiftUI

/// Sheet for Audio › Replace Voice…: choose a passage range, record a take or pick an audio file,
/// listen in place, review any length difference, and Keep, Retry or Cancel.
struct ReplaceVoiceSheet: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: ReplaceVoiceController

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(16)
            LuttyDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = controller.errorMessage {
                        LuttyBanner(
                            severity: .error,
                            message: error,
                            dismissal: .dismiss { controller.dismissError() }
                        )
                    }
                    rangeSection
                    sourceSection
                    if controller.candidateURL != nil {
                        reviewSection
                    }
                }
                .padding(16)
            }
            LuttyDivider()
            footer
                .padding(16)
        }
        .luttyFormControls()
        .frame(minWidth: 500, idealWidth: 560, minHeight: 430, idealHeight: 500)
        .background(LuttyTheme.inspector)
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear {
            if controller.isPresented {
                controller.cancel(workspace: workspace)
            }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Replace Voice")
                    .font(LuttyTheme.sectionFont)
                    .accessibilityAddTraits(.isHeader)
                Text("Replace the sound of one passage without changing the clip’s length. Both joins fade smoothly.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LuttyCloseButton(label: "Close", detail: "Close without changing the clip’s sound.") {
                controller.cancel(workspace: workspace)
            }
        }
    }

    // MARK: - Passage Range

    private var startBinding: Binding<Double> {
        Binding(
            get: { controller.rangeStart },
            set: { controller.updateRangeStart($0, workspace: workspace) }
        )
    }

    private var endBinding: Binding<Double> {
        Binding(
            get: { controller.rangeEnd },
            set: { controller.updateRangeEnd($0, workspace: workspace) }
        )
    }

    private var rangeSection: some View {
        let clipMax = max(controller.clipDuration, VoiceReplacement.minimumDurationSeconds)
        let hasSelectedShot = workspace.selectedTimelineSegment.flatMap { id in
            workspace.timelineSegments.first { $0.id == id && !$0.isGap }
        } != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Passage")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                Text("\(Self.formatTime(controller.rangeStart)) – \(Self.formatTime(controller.rangeEnd)) (\(Self.formatSeconds(controller.rangeDuration)))")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
            }

            LuttySlider(
                title: "Start",
                value: startBinding,
                range: 0...max(0, clipMax - VoiceReplacement.minimumDurationSeconds),
                step: 0.05,
                readout: Self.formatTime(controller.rangeStart),
                accessibilityTitle: "Passage start"
            )
            .disabled(controller.isRecording)

            LuttySlider(
                title: "End",
                value: endBinding,
                range: VoiceReplacement.minimumDurationSeconds...clipMax,
                step: 0.05,
                readout: Self.formatTime(controller.rangeEnd),
                accessibilityTitle: "Passage end"
            )
            .disabled(controller.isRecording)

            HStack(spacing: 8) {
                Button("Start at Playhead") {
                    controller.setStartToPlayhead(workspace: workspace)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(controller.isRecording)
                .accessibilityLabel("Set passage start to playhead")
                .optionTooltip("Start at Playhead", detail: "Sets the passage start to the current playhead time.")

                Button("End at Playhead") {
                    controller.setEndToPlayhead(workspace: workspace)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(controller.isRecording)
                .accessibilityLabel("Set passage end to playhead")
                .optionTooltip("End at Playhead", detail: "Sets the passage end to the current playhead time.")

                if hasSelectedShot {
                    Button("Use Selected Shot") {
                        controller.useSelectedShot(workspace: workspace)
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .disabled(controller.isRecording)
                    .accessibilityLabel("Use selected shot range")
                    .optionTooltip("Use Selected Shot", detail: "Sets the passage to the selected timeline shot.")
                }
            }
        }
        .padding(12)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    // MARK: - Source (Record or Choose File)

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttySegments(
                title: "Source",
                selection: $controller.sourceMode,
                choices: ReplaceVoiceController.SourceMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                symbol: \.symbol,
                detail: \.detail
            )
            .disabled(controller.isRecording)
            .accessibilityLabel("Replacement voice source")

            if controller.sourceMode == .record {
                recordControls
            } else {
                fileControls
            }
        }
        .padding(12)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    private var recordControls: some View {
        let micChoices = controller.microphones.map { LuttyChoice<String?>($0.id, $0.name) }
        return VStack(alignment: .leading, spacing: 10) {
            LuttyPicker(
                "Microphone",
                selection: $controller.selectedMicrophoneID,
                choices: micChoices,
                placeholder: controller.microphones.isEmpty ? "No microphone found" : "Choose Microphone…"
            )
            .disabled(controller.isRecording || controller.microphones.isEmpty)
            .accessibilityLabel("Microphone")

            if controller.micPermission == .denied || controller.micPermission == .restricted {
                LuttyBanner(
                    severity: .warning,
                    message: "Microphone access is turned off. Allow Lutty in System Settings › Privacy & Security › Microphone.",
                    dismissal: .whileTrue("Clears once microphone access is allowed.")
                )
            }

            HStack(spacing: 10) {
                Button {
                    controller.toggleRecording(workspace: workspace)
                } label: {
                    Label(
                        controller.isRecording ? "Stop Recording" : "Record Take",
                        systemImage: controller.isRecording ? "stop.fill" : "record.circle"
                    )
                }
                .buttonStyle(LuttyButtonStyle(prominent: controller.isRecording, tint: controller.isRecording ? LuttyTheme.live : nil))
                .disabled(controller.microphones.isEmpty)
                .accessibilityLabel(controller.isRecording ? "Stop recording take" : "Record voice take")
                .optionTooltip(
                    controller.isRecording ? "Stop Recording" : "Record Take",
                    detail: "Records a voice take into this project’s takes folder without playing the microphone through the speakers."
                )

                if controller.isRecording {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(LuttyTheme.live)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(Self.formatSeconds(controller.recordedSeconds))
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.primary)
                        levelBar
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Recording \(Self.formatSeconds(controller.recordedSeconds))")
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
                RoundedRectangle(cornerRadius: 2)
                    .fill(LuttyTheme.elevated)
                RoundedRectangle(cornerRadius: 2)
                    .fill(controller.livePeakDBFS >= -2 ? LuttyTheme.live : LuttyTheme.accent)
                    .frame(width: max(2, proxy.size.width * normalised))
            }
        }
        .frame(width: 84, height: 6)
        .accessibilityHidden(true)
    }

    private var fileControls: some View {
        HStack(spacing: 10) {
            Button {
                controller.chooseAudioFile(workspace: workspace)
            } label: {
                Label(controller.candidateURL == nil ? "Choose Audio File…" : "Change Audio File…", systemImage: "folder")
            }
            .buttonStyle(LuttyButtonStyle())
            .accessibilityLabel("Choose replacement audio file")
            .optionTooltip("Choose Audio File", detail: "Pick a WAV, M4A, AIFF, MP3 or other audio file.")

            if let url = controller.candidateURL {
                VStack(alignment: .leading, spacing: 2) {
                    Text(url.lastPathComponent)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if let duration = controller.candidateDuration {
                        Text("Length \(Self.formatSeconds(duration))")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
            } else {
                LuttyRowNote("Pick an existing recording to place in this range.", font: LuttyTheme.captionFont)
            }
        }
    }

    // MARK: - Review & Audition

    private var sourceStartBinding: Binding<Double> {
        Binding(
            get: { controller.sourceStart },
            set: { controller.updateSourceStart($0, workspace: workspace) }
        )
    }

    private var gainBinding: Binding<Double> {
        Binding(
            get: { controller.gainDB },
            set: { controller.updateGainDB($0, workspace: workspace) }
        )
    }

    private var reviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Preview in Place")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                if let url = controller.candidateURL {
                    Text(url.lastPathComponent)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let notice = controller.currentFit?.notice {
                LuttyBanner(
                    severity: .warning,
                    message: notice,
                    dismissal: .whileTrue("Shown while the take length differs from the selected range.")
                )
            }

            HStack(spacing: 10) {
                Button {
                    controller.toggleAudition(workspace: workspace)
                } label: {
                    Label(
                        controller.isAuditioning ? "Stop Preview" : "Listen in Place",
                        systemImage: controller.isAuditioning ? "stop.fill" : "play.fill"
                    )
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(!controller.canKeep)
                .accessibilityLabel(controller.isAuditioning ? "Stop in-place preview" : "Listen to replacement in place")
                .optionTooltip("Listen in Place", detail: "Plays the clip from 1 second before the passage through the replacement.")

                LuttyRowNote("Plays 1 s before to 0.5 s after the passage.", font: LuttyTheme.captionFont)
            }

            if controller.maxSourceStart > 0.05 {
                LuttySlider(
                    title: "Start Inside Take",
                    value: sourceStartBinding,
                    range: 0...controller.maxSourceStart,
                    step: 0.05,
                    readout: Self.formatSeconds(controller.sourceStart),
                    resetTo: 0,
                    accessibilityTitle: "Start offset inside take"
                )
                .disabled(controller.isRecording)
            }

            LuttySlider(
                title: "Replacement Gain",
                value: gainBinding,
                range: VoiceReplacement.gainRange,
                step: 0.5,
                readout: Self.formatGain(controller.gainDB),
                resetTo: 0,
                accessibilityTitle: "Replacement voice gain"
            )
            .disabled(controller.isRecording)
        }
        .padding(12)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button("Cancel") {
                controller.cancel(workspace: workspace)
            }
            .buttonStyle(LuttyButtonStyle())
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Cancel replacing voice")
            .optionTooltip("Cancel", detail: "Discard any unkept take and leave the clip’s sound unchanged.")

            if controller.candidateURL != nil {
                Button("Retry") {
                    controller.retry(workspace: workspace)
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(controller.isRecording)
                .accessibilityLabel("Retry voice take")
                .optionTooltip("Retry", detail: "Discard this take and record or choose another.")
            }

            Spacer(minLength: 0)

            Button("Keep") {
                controller.keep(workspace: workspace)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(!controller.canKeep)
            .keyboardShortcut(.defaultAction)
            .accessibilityLabel("Keep voice replacement")
            .optionTooltip("Keep", detail: "Save this replacement into the clip’s edits in one Undo step.")
        }
    }

    // MARK: - Formatting

    private static func formatTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, secs)
    }

    private static func formatSeconds(_ seconds: Double) -> String {
        VoiceReplacement.Fit.formatSeconds(seconds)
    }

    private static func formatGain(_ db: Double) -> String {
        let absText = abs(db).formatted(.number.precision(.fractionLength(1)))
        if db < -0.05 { return "−\(absText) dB" }
        if db > 0.05 { return "+\(absText) dB" }
        return "0.0 dB"
    }
}
