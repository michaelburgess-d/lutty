import CoreMedia
import LuttyCore
import SwiftUI

/// Text helpers shared by the Match Audio sheets.
enum AudioMatchText {
    /// "−23.4", with a true minus sign.
    static func number(_ value: Double, sign: Bool = false) -> String {
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        let text = sign ? value.formatted(style.sign(strategy: .always(includingZero: false)))
            : value.formatted(style)
        return text.replacingOccurrences(of: "-", with: "−")
    }

    static func lufs(_ value: Double?) -> String { value.map { number($0) + " LUFS" } ?? "—" }

    /// The text a dash stands for, for VoiceOver.
    static let notMeasured = "not measured"

    /// "80 Hz", or "Off" for no rumble filter.
    static func hertz(_ value: Double?) -> String { value.map { "\(Int($0.rounded())) Hz" } ?? "Off" }

    static func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }

    /// Visible text as VoiceOver should speak it: a dash is "not measured", an arrow is "to".
    static func spoken(_ text: String) -> String {
        text == "—" ? notMeasured : text.replacingOccurrences(of: " → ", with: " to ")
    }

    static func gain(_ value: Double) -> String { number(value, sign: true) + " dB" }

    static func clipClass(_ value: AudioMatchProfile.ClipClass) -> String {
        switch value {
        case .speech: "Speech"
        case .ambience: "Ambience"
        case .silent: "Silent"
        }
    }

    static func classSymbol(_ value: AudioMatchProfile.ClipClass) -> String {
        switch value {
        case .speech: "person.wave.2"
        case .ambience: "wind"
        case .silent: "speaker.slash"
        }
    }

    static func disposition(_ value: BatchAudioMatch.Disposition) -> String {
        switch value {
        case .matched: "Matched"
        case .referenceUnchanged: "Kept unchanged"
        case .skippedSilent: "Skipped, silent"
        case .skippedOff: "Off"
        }
    }

    /// The disposition as VoiceOver speaks it.
    static func spokenDisposition(_ value: BatchAudioMatch.Disposition) -> String {
        switch value {
        case .matched: "matched"
        case .referenceUnchanged: "reference kept unchanged"
        case .skippedSilent: "silent, left unchanged"
        case .skippedOff: "match off, left unchanged"
        }
    }

    /// The loudness a clip is matched on: speech-gated for speech, integrated otherwise.
    static func loudness(_ profile: AudioMatchProfile) -> Double? {
        profile.clipClass == .speech ? profile.speechLUFS ?? profile.integratedLUFS : profile.integratedLUFS
    }

    /// The tone changes a row makes, compactly: "HPF 80 · NR 12% · EQ".
    static func tone(_ row: BatchAudioMatch.PreviewRow) -> String? {
        let parts = toneParts(row)
        guard !parts.isEmpty else { return nil }
        return parts.map { part in
            switch part {
            case .highPass(let hz): "HPF \(Int(hz.rounded()))"
            case .denoise(let amount): "NR " + percent(amount)
            case .eq: "EQ"
            }
        }.joined(separator: " · ")
    }

    /// The tone changes a row makes, in words: "rumble filter 80 hertz, denoise 12 percent, equalizer adjusted".
    static func spokenTone(_ row: BatchAudioMatch.PreviewRow) -> String? {
        let parts = toneParts(row)
        guard !parts.isEmpty else { return nil }
        return parts.map { part in
            switch part {
            case .highPass(let hz): "rumble filter \(Int(hz.rounded())) hertz"
            case .denoise(let amount): "denoise \(Int((amount * 100).rounded())) percent"
            case .eq: "equalizer adjusted"
            }
        }.joined(separator: ", ")
    }

    private enum TonePart {
        case highPass(Double)
        case denoise(Double)
        case eq
    }

    private static func toneParts(_ row: BatchAudioMatch.PreviewRow) -> [TonePart] {
        guard row.disposition == .matched else { return [] }
        var parts: [TonePart] = []
        if let hz = row.after.highPassHz, row.after.highPassHz != row.before.highPassHz || row.adjustment.highPassHz != nil {
            parts.append(.highPass(hz))
        }
        if row.adjustment.noiseReduction > 0 { parts.append(.denoise(row.adjustment.noiseReduction)) }
        if !row.adjustment.eqDeltasDB.isNeutral { parts.append(.eq) }
        return parts
    }

    /// The EQ moves in words: "Bass +1.5 dB, Treble −2.0 dB".
    static func eq(_ deltas: AudioMatchBandValues) -> String {
        let moves = AudioEdits.EQBand.allCases.compactMap { band -> String? in
            let value = deltas[band]
            return abs(value) < 0.05 ? nil : "\(band.title) \(gain(value))"
        }
        return moves.isEmpty ? "None" : moves.joined(separator: ", ")
    }
}

/// A warning with a Re-measure button, for stale previews, measuring failures and track choices.
struct AudioMatchBanner: View {
    let message: String
    let canRemeasure: Bool
    let remeasure: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(message)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if canRemeasure {
                LuttyIconButton(title: "Re-measure", systemImage: "arrow.clockwise",
                                detail: "Measure the clips again and update the preview.", showsTitle: true,
                                action: remeasure)
                    .accessibilityIdentifier("lutty.audioMatch.banner.remeasure")
            }
        }
        .padding(10)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.audioMatch.banner")
    }
}

/// A hairline between a sheet's header, body and footer.
struct AudioMatchDivider: View {
    var body: some View {
        Rectangle().fill(LuttyTheme.divider).frame(height: 1)
    }
}

/// Track pickers for clips with more than one candidate mono or stereo track.
struct AudioMatchTrackChoices: View {
    let choices: [AudioMatchTrackChoice]
    let selected: [URL: CMPersistentTrackID]
    let title: @MainActor (URL) -> String
    let choose: @MainActor (CMPersistentTrackID, URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Audio Tracks")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(choices) { choice in
                let name = title(choice.clip)
                // The placeholder is offered only until a track is chosen; choosing it would do nothing.
                let placeholder: [LuttyChoice<CMPersistentTrackID?>] = selected[choice.clip] == nil
                    ? [LuttyChoice(nil, "Choose a Track…")] : []
                HStack(spacing: 8) {
                    Text(name)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(name)
                        // The picker's label names the clip.
                        .accessibilityHidden(true)
                    LuttyPicker("Track for \(name)",
                                selection: Binding<CMPersistentTrackID?>(
                                    get: { selected[choice.clip] },
                                    set: { if let id = $0 { choose(id, choice.clip) } }),
                                choices: placeholder
                                    + choice.candidates.map { LuttyChoice(Optional($0.trackID), $0.pickerTitle) },
                                showsTitle: false)
                        .frame(maxWidth: 300)
                        .accessibilityIdentifier("lutty.audioMatch.trackPicker.\(choice.clip.lastPathComponent)")
                }
                .font(LuttyTheme.secondaryFont)
            }
        }
    }
}

/// Batch › Audio › Match Audio: measures the selected videos, previews matched levels and tone, and applies them
/// as one undoable step.
struct BatchAudioMatchSheet: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: BatchAudioMatchController

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(16)
            AudioMatchDivider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    controls
                    if let message = bannerMessage {
                        AudioMatchBanner(message: message,
                                         canRemeasure: !controller.profiling
                                            && (controller.isStale || !controller.failedClips.isEmpty)) {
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
                    table
                }
                .padding(16)
            }
            AudioMatchDivider()
            footer
                .padding(16)
        }
        .luttyFormControls()
        .frame(minWidth: 700, idealWidth: 820, minHeight: 500, idealHeight: 560)
        .background(LuttyTheme.inspector)
        .foregroundStyle(LuttyTheme.primary)
        .onDisappear { controller.dismiss() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Match Audio").font(LuttyTheme.sectionFont)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            LuttyIconButton(title: "Close", systemImage: "xmark", detail: "Close without changing any clip.",
                            action: controller.dismiss)
        }
    }

    private var subtitle: String {
        let count = controller.orderedVideoClips.count
        var text = "\(count) selected \(count == 1 ? "video" : "videos")"
        let stills = controller.skippedStillCount
        if stills > 0 { text += " · \(stills) \(stills == 1 ? "photo" : "photos") skipped" }
        return text + ". Clips are measured as edited; the values become ordinary audio settings you can change later."
    }

    // MARK: Controls

    private var reference: Binding<URL?> {
        Binding(get: { controller.options.reference.clipURL },
                set: { controller.options.reference = $0.map(BatchAudioMatch.Reference.clip) ?? .setMedian })
    }

    private var usesClipReference: Bool { controller.options.reference.clipURL != nil }

    private var isOff: Bool { controller.options.mode == .off }

    private var controls: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                LuttyPicker("Match", selection: $controller.options.mode,
                            choices: AudioMatch.Mode.allCases.map { LuttyChoice($0, $0.title) })
                    .accessibilityIdentifier("lutty.audioMatch.mode")
                LuttyPicker("Reference", selection: reference,
                            choices: [LuttyChoice<URL?>(nil, "Set Median")]
                                + controller.audibleClips.map { LuttyChoice(Optional($0), workspace.mediaTitle($0)) })
                    .disabled(isOff)
                    .accessibilityIdentifier("lutty.audioMatch.reference")
                Toggle("Keep reference unchanged", isOn: $controller.options.keepReferenceUnchanged)
                    .disabled(!usesClipReference || isOff)
                    .accessibilityHint("The reference clip sets the baseline but keeps its own audio settings.")
                Text(isOff ? "Match is Off, so no clip changes."
                     : usesClipReference
                     ? "The chosen clip sets the level and tone the others move towards, so Speech Target is not used."
                     : "Clips move towards the set’s median tone, with speech at the Speech Target.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) {
                LuttySlider(title: "Speech Target", value: $controller.options.speechTargetLUFS,
                            range: AudioMatch.speechTargetRange, step: 0.5,
                            readout: AudioMatchText.number(controller.options.speechTargetLUFS) + " LUFS",
                            resetTo: AudioMatch.defaultSpeechTargetLUFS)
                    .disabled(usesClipReference || isOff)
                LuttySlider(title: "Ambience Level", value: $controller.options.ambienceOffsetDB,
                            range: AudioMatch.ambienceOffsetRange, step: 0.5,
                            readout: AudioMatchText.number(controller.options.ambienceOffsetDB) + " dB below speech",
                            resetTo: AudioMatch.defaultAmbienceOffsetDB)
                    .disabled(isOff)
                LuttySlider(title: "Maximum Boost", value: $controller.options.maxBoostDB,
                            range: AudioMatch.maxBoostRange, step: 0.5,
                            readout: AudioMatchText.gain(controller.options.maxBoostDB),
                            resetTo: AudioMatch.defaultMaxBoostDB)
                    .disabled(isOff)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Preview table

    private var bannerMessage: String? {
        if let message = controller.errorMessage { return message }
        if controller.isStale { return "The clips changed after they were measured. Re-measure to update the preview." }
        return controller.previewOutcome?.failure?.localizedDescription
    }

    private enum Column {
        static let type: CGFloat = 92
        static let loudness: CGFloat = 64
        static let floor: CGFloat = 64
        static let gain: CGFloat = 64
        static let status: CGFloat = 150
    }

    private var table: some View {
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
            Section {
                ForEach(Array(controller.orderedVideoClips.enumerated()), id: \.element) { index, clip in
                    row(clip, index: index)
                    Rectangle().fill(LuttyTheme.divider.opacity(0.5)).frame(height: 1)
                }
            } header: {
                tableHeader
            }
        }
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Match Audio preview")
        .accessibilityIdentifier("lutty.audioMatch.preview")
    }

    /// The column titles, pinned while the rows scroll. Units are in the titles so the values stay narrow.
    private var tableHeader: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 8) {
                Text("Clip").frame(maxWidth: .infinity, alignment: .leading)
                Text("Type").frame(width: Column.type, alignment: .leading)
                numericTitle("Loudness (LUFS)", width: Column.loudness)
                numericTitle("Floor (LUFS)", width: Column.floor)
                numericTitle("Gain (dB)", width: Column.gain)
                Text("Result").frame(width: Column.status, alignment: .leading)
            }
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            AudioMatchDivider()
        }
        .background(LuttyTheme.inspector)
        .accessibilityHidden(true)
    }

    private func numericTitle(_ title: String, width: CGFloat) -> some View {
        Text(title)
            .multilineTextAlignment(.trailing)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .trailing)
    }

    private func row(_ clip: URL, index: Int) -> some View {
        let result = controller.profileResults[clip]
        let previewRow = controller.preview?.row(for: clip)
        let isReference = previewRow?.isReference ?? (controller.options.reference.clipURL == clip)
        let clipClass = previewRow?.clipClass ?? result?.profile.clipClass
        let loudness = result.flatMap { AudioMatchText.loudness($0.profile) }
        let floor = result?.profile.noiseFloorLUFS
        let gainDB = previewRow.flatMap { $0.disposition == .matched ? $0.after.gainDB : nil }
        let status = status(clip, index: index, row: previewRow)
        let tone = previewRow.flatMap(AudioMatchText.tone)
        let title = workspace.mediaTitle(clip)
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                    .help(title)
                if isReference {
                    Text("Reference")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(LuttyTheme.accent)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                if let clipClass {
                    Image(systemName: AudioMatchText.classSymbol(clipClass)).foregroundStyle(LuttyTheme.secondary)
                    Text(AudioMatchText.clipClass(clipClass))
                } else {
                    Text("—").foregroundStyle(LuttyTheme.secondary)
                }
            }
            .frame(width: Column.type, alignment: .leading)
            Text(loudness.map { AudioMatchText.number($0) } ?? "—").monospacedDigit()
                .frame(width: Column.loudness, alignment: .trailing)
            Text(floor.map { AudioMatchText.number($0) } ?? "—").monospacedDigit().foregroundStyle(LuttyTheme.secondary)
                .frame(width: Column.floor, alignment: .trailing)
            Text(gainDB.map { AudioMatchText.number($0, sign: true) } ?? "—").monospacedDigit()
                .frame(width: Column.gain, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(status)
                    .foregroundStyle(previewRow?.disposition == .matched ? LuttyTheme.accent : LuttyTheme.secondary)
                if let tone {
                    Text(tone).font(.system(size: 11)).foregroundStyle(LuttyTheme.secondary).lineLimit(1)
                }
            }
            .frame(width: Column.status, alignment: .leading)
        }
        .font(LuttyTheme.secondaryFont)
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + (isReference ? ", reference" : ""))
        .accessibilityValue(result == nil && previewRow == nil
            ? (status == "—" ? AudioMatchText.notMeasured : status)
            : [
                clipClass.map(AudioMatchText.clipClass),
                "loudness " + (loudness.map { AudioMatchText.lufs($0) } ?? AudioMatchText.notMeasured),
                "noise floor " + (floor.map { AudioMatchText.lufs($0) } ?? AudioMatchText.notMeasured),
                gainDB.map { "gain " + AudioMatchText.gain($0) },
                previewRow.map { AudioMatchText.spokenDisposition($0.disposition) } ?? AudioMatchText.spoken(status),
                previewRow.flatMap(AudioMatchText.spokenTone),
            ].compactMap { $0 }.joined(separator: ", "))
    }

    private func status(_ clip: URL, index: Int, row: BatchAudioMatch.PreviewRow?) -> String {
        if controller.profiling {
            if index < controller.profiledCount { return "Measured" }
            return index == controller.profiledCount ? "Measuring…" : "Waiting"
        }
        if let row { return AudioMatchText.disposition(row.disposition) }
        if controller.ambiguousClips[clip] != nil { return "Choose a track" }
        if controller.failedClips[clip] != nil { return "Couldn’t measure" }
        return "—"
    }

    // MARK: Footer

    private var footer: some View {
        let reason = controller.applyUnavailableReason
        return HStack(spacing: 10) {
            if controller.profiling {
                ProgressView(value: Double(controller.profiledCount),
                             total: Double(max(controller.orderedVideoClips.count, 1)))
                    .frame(width: 100)
                    .accessibilityLabel("Measuring clips")
                    .accessibilityValue("\(controller.profiledCount) of \(controller.orderedVideoClips.count)")
                Text("Measuring \(min(controller.profiledCount + 1, controller.orderedVideoClips.count)) of "
                     + "\(controller.orderedVideoClips.count)…")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .monospacedDigit()
                    .accessibilityHidden(true)
            } else {
                // Why Apply is unavailable comes first, so Off or a stale preview says so here.
                Text(reason ?? controller.previewSummary ?? "")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.audioMatch.summary")
            }
            Spacer(minLength: 8)
            LuttyIconButton(title: "Re-measure", systemImage: "arrow.clockwise",
                            detail: "Measure the clips again. Clips measured before are read from the cache.",
                            showsTitle: true) {
                controller.remeasure(workspace: workspace)
            }
            .disabled(controller.profiling || controller.orderedVideoClips.isEmpty)
            .accessibilityIdentifier("lutty.audioMatch.remeasure")
            LuttyIconButton(title: "Cancel", systemImage: "xmark", role: .cancel, showsTitle: true,
                            action: controller.dismiss)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("lutty.audioMatch.cancel")
            LuttyIconButton(title: "Apply", systemImage: "checkmark.circle",
                            detail: reason ?? "Write the matched audio settings to every clip. One Undo restores them.",
                            prominent: true, showsTitle: true) {
                controller.apply(workspace: workspace)
            }
            .keyboardShortcut(.defaultAction)
            .disabled(reason != nil)
            .accessibilityIdentifier("lutty.audioMatch.apply")
        }
    }
}
