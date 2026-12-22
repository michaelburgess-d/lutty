import LuttyCore
import SwiftUI

/// Audio › Match to Another Clip › Match to…: matches the current clip's level and tone to a reference clip,
/// which stays exactly as it is. The change is one undoable step on the current clip.
struct AudioMatchToSheet: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: AudioMatchToController

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(16)
            LuttyDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    controls
                    if let message = bannerMessage {
                        AudioMatchBanner(message: message,
                                         canRemeasure: !controller.profiling
                                            && (controller.isStale || !controller.failedClips.isEmpty),
                                         dismissal: bannerDismissal) {
                            controller.remeasure(workspace: workspace)
                        }
                    }
                    // Kept while a chosen track is measured, so the picker and VoiceOver focus stay put.
                    if !controller.trackChoices.isEmpty {
                        AudioMatchTrackChoices(choices: controller.trackChoices, selected: controller.preferredTrackIDs,
                                               title: workspace.mediaTitle) { id, clip in
                            controller.setPreferredTrack(id, for: clip, workspace: workspace)
                        }
                        .disabled(controller.profiling)
                    }
                    comparison
                }
                .padding(16)
            }
            LuttyDivider()
            footer
                .padding(16)
        }
        .luttyFormControls()
        .frame(minWidth: 540, idealWidth: 600, minHeight: 440, idealHeight: 500)
        .background(LuttyTheme.inspector)
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear { controller.dismiss() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Match Audio to Reference").font(LuttyTheme.sectionFont)
                    .accessibilityAddTraits(.isHeader)
                Text(controller.currentClip.map { "Sets the level and tone of \(workspace.mediaTitle($0)) to match "
                    + "the reference. The reference clip keeps its audio settings exactly as they are." }
                     ?? "Show a video in the preview first.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LuttyCloseButton(label: "Close", detail: "Close without changing the clip.",
                             action: controller.dismiss)
        }
    }

    // MARK: Controls

    private var reference: Binding<URL?> {
        Binding(get: { controller.referenceClip },
                set: { controller.selectReference($0, workspace: workspace) })
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Reference", selection: reference,
                        choices: controller.availableReferences.map { LuttyChoice($0, workspace.mediaTitle($0)) },
                        placeholder: "Choose a Clip…")
                .disabled(controller.profiling)
                .accessibilityIdentifier("lutty.audioMatchTo.reference")
            LuttyPicker("Match", selection: $controller.mode,
                        choices: AudioMatchToController.modes.map { LuttyChoice($0, $0.title) })
                .accessibilityIdentifier("lutty.audioMatchTo.mode")
            HStack(alignment: .top, spacing: 24) {
                LuttySlider(title: "Ambience Level", value: $controller.ambienceOffsetDB,
                            range: AudioMatch.ambienceOffsetRange, step: 0.5,
                            readout: AudioMatchText.number(controller.ambienceOffsetDB) + " dB below speech",
                            resetTo: AudioMatch.defaultAmbienceOffsetDB)
                LuttySlider(title: "Maximum Boost", value: $controller.maxBoostDB,
                            range: AudioMatch.maxBoostRange, step: 0.5,
                            readout: AudioMatchText.gain(controller.maxBoostDB),
                            resetTo: AudioMatch.defaultMaxBoostDB)
            }
        }
    }

    private var bannerDismissal: LuttyBannerDismissal {
        controller.errorMessage == nil ? .whileTrue("Clears when the clips are measured again.")
            : .dismiss { controller.dismissError() }
    }

    private var bannerMessage: String? {
        if let message = controller.errorMessage { return message }
        if controller.isStale { return "The clips changed after they were measured. Re-measure to update the preview." }
        return controller.previewOutcome?.failure.map { FailureText.plainReason(for: $0) }
    }

    // MARK: Comparison

    @ViewBuilder private var comparison: some View {
        if let current = controller.currentClip, let reference = controller.referenceClip {
            // Each card fills the row's height, so the two line up whatever their values.
            HStack(alignment: .top, spacing: 12) {
                card(reference, heading: "Reference")
                card(current, heading: "This Clip")
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// "80 Hz → 100 Hz" when matching changes a value, otherwise the value it ends with.
    private func change<Value: Equatable>(_ before: Value, _ after: Value, matched: Bool,
                                          _ text: (Value) -> String) -> String {
        matched && before != after ? text(before) + " → " + text(after) : text(after)
    }

    private func card(_ clip: URL, heading: String) -> some View {
        let result = controller.profileResults[clip]
        let row = controller.preview?.row(for: clip)
        let profile = result?.profile
        let matched = row?.disposition == .matched
        let measuring = controller.profiling && result == nil
        let title = workspace.mediaTitle(clip)
        let status = row.map { AudioMatchText.disposition($0.disposition) }
        let values: [(String, String)] = [
            ("Type", profile.map { AudioMatchText.clipClass($0.clipClass) } ?? (measuring ? "Measuring…" : "—")),
            ("Loudness", AudioMatchText.lufs(profile.flatMap(AudioMatchText.loudness))),
            ("Noise Floor", AudioMatchText.lufs(profile?.noiseFloorLUFS)),
            ("Gain", row.map { change($0.before.gainDB, $0.after.gainDB, matched: matched, AudioMatchText.gain) }
                ?? "—"),
            ("Rumble Filter", row.map { change($0.before.highPassHz, $0.after.highPassHz, matched: matched,
                                              AudioMatchText.hertz) } ?? "—"),
            ("Denoise", row.map { change($0.before.noiseReduction, $0.after.noiseReduction, matched: matched,
                                        AudioMatchText.percent) } ?? "—"),
            ("EQ Change", row.map { matched ? AudioMatchText.eq($0.adjustment.eqDeltasDB) : "None" } ?? "—"),
        ]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(heading)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                if let status {
                    Text(status)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(matched ? LuttyTheme.accent : LuttyTheme.secondary)
                }
            }
            Text(title)
                .font(LuttyTheme.bodyFont.weight(.medium))
                .lineLimit(1).truncationMode(.middle)
                .optionTooltip("File Name", detail: title)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                ForEach(values.indices, id: \.self) { index in
                    GridRow {
                        Text(values[index].0).foregroundStyle(LuttyTheme.secondary)
                        Text(values[index].1).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(LuttyTheme.secondaryFont)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(heading), \(title)")
        .accessibilityValue((values.map { "\($0.0) \(AudioMatchText.spoken($0.1))" }
                             + [row.map { AudioMatchText.spokenDisposition($0.disposition) }
                                ?? (measuring ? "measuring" : AudioMatchText.notMeasured)])
            .joined(separator: ", "))
    }

    // MARK: Footer

    private var footer: some View {
        let reason = controller.applyUnavailableReason
        return HStack(spacing: 10) {
            if controller.profiling {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Measuring clips")
                Text("Measuring…").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
            } else if let text = reason ?? controller.previewSummary {
                Text(text)
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.audioMatchTo.summary")
            }
            Spacer(minLength: 8)
            LuttyIconButton(title: "Re-measure", systemImage: "arrow.clockwise",
                            detail: "Measure both clips again. Clips measured before are read from the cache.",
                            showsTitle: true) {
                controller.remeasure(workspace: workspace)
            }
            .disabled(controller.profiling || controller.scope.isEmpty)
            .accessibilityIdentifier("lutty.audioMatchTo.remeasure")
            LuttyIconButton(title: "Cancel", systemImage: "xmark",
                            detail: "Close without changing this clip's audio settings.",
                            role: .cancel, showsTitle: true,
                            action: controller.dismiss)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("lutty.audioMatchTo.cancel")
            LuttyIconButton(title: "Apply", systemImage: "checkmark.circle",
                            detail: reason ?? "Write the matched audio settings to this clip. Undo restores them.",
                            prominent: true, showsTitle: true) {
                controller.apply(workspace: workspace)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(reason != nil)
            .accessibilityIdentifier("lutty.audioMatchTo.apply")
        }
    }
}
