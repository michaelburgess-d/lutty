import AVFoundation
import LuttyCore
import SwiftUI

struct AudioPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var matchRumbleTracker = AudioMatchRumbleTracker.shared
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var controls = Controls()
    @StateObject private var loudnessProbe = LoudnessProbe()
    @StateObject private var matchTo = AudioMatchToController()
    @StateObject private var batchMatch = BatchAudioMatchController()
    @StateObject private var replaceVoice = ReplaceVoiceController()
    @StateObject private var replaceScreen = ReplaceScreenController()
    @ObservedObject private var tutorials: GuidedTutorials

    @MainActor
    private final class Controls: ObservableObject {
        @Published var separateChannels = false
        @Published var channel = AudioEdits.EQChannel.left
    }

    /// Background, cancellable, per-clip-cached loudness probe so Loudness shows source LUFS
    /// and projected normalisation gain even while Normalise Loudness is off (`UX-071`).
    @MainActor
    private final class LoudnessProbe: ObservableObject {
        struct Key: Hashable {
            let selection: URL?
            let itemID: ObjectIdentifier?
            let target: AudioEdits.LoudnessTarget
            let leftMuted: Bool
            let rightMuted: Bool
            let bassDB: Double
            let lowMidDB: Double?
            let midDB: Double
            let highMidDB: Double?
            let trebleDB: Double
            let leftEQ: AudioEdits.ChannelEQ?
            let rightEQ: AudioEdits.ChannelEQ?
            let highPassHz: Double?
            let noiseReduction: Double
            let voiceMode: AudioEdits.VoiceMode
            let voiceReplacements: [VoiceReplacement]
            let silenced: Bool
            let transitions: [ResolvedTransitionSpan]
            let levels: ShotLevels

            func hash(into hasher: inout Hasher) {
                hasher.combine(selection)
                hasher.combine(itemID)
                hasher.combine(target)
                hasher.combine(leftMuted)
                hasher.combine(rightMuted)
                hasher.combine(bassDB)
                hasher.combine(lowMidDB)
                hasher.combine(midDB)
                hasher.combine(highMidDB)
                hasher.combine(trebleDB)
                hasher.combine(leftEQ?.bassDB)
                hasher.combine(leftEQ?.lowMidDB)
                hasher.combine(leftEQ?.midDB)
                hasher.combine(leftEQ?.highMidDB)
                hasher.combine(leftEQ?.trebleDB)
                hasher.combine(rightEQ?.bassDB)
                hasher.combine(rightEQ?.lowMidDB)
                hasher.combine(rightEQ?.midDB)
                hasher.combine(rightEQ?.highMidDB)
                hasher.combine(rightEQ?.trebleDB)
                hasher.combine(highPassHz)
                hasher.combine(noiseReduction)
                hasher.combine(voiceMode)
                hasher.combine(voiceReplacements)
                hasher.combine(silenced)
                hasher.combine(transitions)
            }
        }

        @Published private(set) var measuring = false
        @Published private(set) var analysis: AudioEditing.LoudnessAnalysis?
        @Published private(set) var analysisKey: Key?
        private var cache: [Key: AudioEditing.LoudnessAnalysis] = [:]
        private var activeRequestID: UInt64 = 0

        func cachedAnalysis(for key: Key) -> AudioEditing.LoudnessAnalysis? {
            if analysisKey == key, let analysis { return analysis }
            return cache[key]
        }

        func measureIfNeeded(key: Key, workspace: Workspace) async {
            activeRequestID &+= 1
            let currentID = activeRequestID
            if key.silenced || key.selection == nil {
                measuring = false
                return
            }
            if let cached = cache[key] {
                analysis = cached
                analysisKey = key
                measuring = false
                return
            }
            guard let item = workspace.player.currentItem else {
                measuring = false
                return
            }
            let source = workspace.retimedCarrier?.playbackSource ?? AudioEditing.PlaybackSource(item.asset)
            let edits = workspace.grade.audio.resolvingLoudnessTarget(key.target)
            if let existing = workspace.loudnessAnalysis, existing.matches(source, edits: edits, levels: key.levels, transitions: key.transitions) {
                cache[key] = existing
                analysis = existing
                analysisKey = key
                measuring = false
                return
            }
            measuring = true
            defer {
                if currentID == self.activeRequestID {
                    measuring = false
                }
            }
            do {
                try await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled, currentID == activeRequestID, workspace.player.currentItem === item else { return }
                let measured = try await AudioEditing.measureLoudness(for: source, edits: edits, levels: key.levels,
                                                                      transitions: key.transitions)
                guard !Task.isCancelled, currentID == activeRequestID, workspace.player.currentItem === item, let measured else { return }
                if cache.count >= 24 { cache.removeAll() }
                cache[key] = measured
                analysis = measured
                analysisKey = key
            } catch {
                // Read-only background measurement; ignore cancellations and transient player swaps.
            }
        }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        // section-inventory: header
        AudioContextHeader(workspace: workspace)
        // Reels and composites name the clip in the card above.
        if !AudioContextScopeCard.isRelevant(for: workspace) {
            // section-inventory: header
            EditingScopeLine(workspace: workspace)
        }
        if workspace.isVideo, workspace.selection != nil {
            // section-inventory: header
            clearerSpeech
        }
        Group {
            if !workspace.isVideo || workspace.selection == nil {
                // section-inventory: header
                LuttyEmptyState("Audio works on the sound of a video.", title: "Audio", systemImage: "waveform") {
                    VideoNeededActions(workspace: workspace)
                }
                .accessibilityIdentifier("lutty.audio.emptyState")
            } else if workspace.audioChannelCount > 0 {
                if workspace.grade.audio.removed {
                    replaceScreenSection
                    track
                } else {
                    // Task-frequency order (UX-071): Loudness (starting section), Cleanup, Equaliser, Track, Match, Waveform.
                    // A palette jump to Audio Gain or Normalise Loudness opens Loudness ("audio.level") in `PaletteJumpModel.begin`.
                    levels
                    replaceVoiceSection
                    replaceScreenSection
                    cleanup
                    equalizer
                    track
                    matchSection
                    LuttyDisclosure("Waveform", id: "audio.waveform", systemImage: "waveform") {
                        AudioVisualizer(workspace: workspace)
                    }
                    .accessibilityHint("View the source waveform and live post-processing output meters.")
                }
            } else {
                replaceScreenSection
                LuttyDisclosure("Audio Track", id: "audio.track", systemImage: "hifispeaker") {
                    LuttyRowNote(workspace.audioLaneStatus, font: LuttyTheme.secondaryFont)
                }
                .accessibilityHint("Shows audio track status for the selected clip.")
            }
        }
        .onChange(of: workspace.selection) {
            controls.separateChannels = false
        }
    }

    // MARK: - Clearer Speech

    /// The usual fix for someone talking, in one press and one undo step. The sections below show what it set.
    private var clearerSpeech: some View {
        let audio = workspace.grade.audio
        let isSet = audio.hasClearerSpeech
        let reason: String? = if workspace.audioChannelCount == 0 {
            "This clip has no sound to clear up."
        } else if audio.removed {
            "Restore the audio track first, under Track."
        } else if isSet {
            "Clearer Speech is already on. Change any part of it below."
        } else {
            nil
        }
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                workspace.applyClearerSpeech()
            } label: {
                Label("Clearer Speech", systemImage: isSet ? "checkmark" : "person.wave.2")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle())
            .optionTooltip("Clearer Speech",
                           detail: "For a clip of someone talking: evens the loudness, keeps the voice and lifts the words.")
            .luttyDisabled(reason: reason, title: "Clearer Speech")
            .accessibilityIdentifier("lutty.audio.clearerSpeech")
            if isSet {
                LuttyRowNote("Set Normalise Loudness, Voice to Isolate, and the Speech equaliser curve.", font: LuttyTheme.captionFont)
            } else if workspace.audioChannelCount == 0 {
                LuttyRowNote("This clip has no sound.", font: LuttyTheme.captionFont)
            }
        }
    }

    // MARK: - Collapsed Header Summaries (UX-070, blank at default)

    private static let minusSign = "−"

    private static func formatSignedDB(_ value: Double) -> String {
        let absText = abs(value).formatted(.number.precision(.fractionLength(1)))
        if value < -0.0001 { return "\(minusSign)\(absText) dB" }
        if value > 0.0001 { return "+\(absText) dB" }
        return "0.0 dB"
    }

    private var loudnessHeaderDetail: String? {
        let audio = workspace.grade.audio
        if audio.normalizeLoudness {
            let target = audio.loudnessTarget ?? ProductionExport.defaultLoudnessTarget(forPreset: workspace.activeExportPresetID)
            let lufs = "\(Self.minusSign)\(Int(abs(target.lufs).rounded())) LUFS"
            var parts = ["Normalised", "\(target.title) \(lufs)"]
            if abs(audio.gainDB) >= 0.05 {
                parts.append("Trim \(Self.formatSignedDB(audio.gainDB))")
            }
            return parts.joined(separator: " · ")
        }
        if abs(audio.gainDB) >= 0.05 {
            return "Gain \(Self.formatSignedDB(audio.gainDB))"
        }
        return nil
    }

    private var cleanupHeaderDetail: String? {
        let audio = workspace.grade.audio
        var parts: [String] = []
        if audio.noiseReduction > 0 {
            let pct = Int((audio.noiseReduction * 100).rounded())
            parts.append("Denoise \(pct)%")
        }
        if audio.voiceMode != .off {
            parts.append(audio.voiceMode.title)
        }
        if let hz = audio.highPassHz {
            parts.append("Rumble \(Int(hz.rounded())) Hz")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var equaliserHeaderDetail: String? {
        switch AudioEQPreset.provenance(for: workspace.grade.audio) {
        case .flat: nil
        case .exact(let preset): preset.taskTitle
        case .modified(let origin): "\(origin.taskTitle) · Modified"
        case .custom: "Custom"
        }
    }

    private var trackHeaderDetail: String? {
        let audio = workspace.grade.audio
        if audio.removed { return "Removed" }
        if audio.muted || (audio.leftMuted && audio.rightMuted) { return "Muted" }
        if audio.leftMuted { return "Left muted" }
        if audio.rightMuted { return "Right muted" }
        switch workspace.audioChannelCount {
        case 1: return "Mono"
        case 2: return "Stereo"
        case let count where count > 2: return "\(count)-Channel"
        default: return nil
        }
    }

    // MARK: - Loudness (UX-071, UX-076)

    private var loudnessProbeKey: LoudnessProbe.Key {
        let audio = workspace.grade.audio
        return LoudnessProbe.Key(
            selection: workspace.selection,
            itemID: workspace.player.currentItem.map(ObjectIdentifier.init),
            target: workspace.previewLoudnessTarget,
            leftMuted: audio.leftMuted,
            rightMuted: audio.rightMuted,
            bassDB: audio.bassDB,
            lowMidDB: audio.lowMidDB,
            midDB: audio.midDB,
            highMidDB: audio.highMidDB,
            trebleDB: audio.trebleDB,
            leftEQ: audio.leftEQ,
            rightEQ: audio.rightEQ,
            highPassHz: audio.highPassHz,
            noiseReduction: audio.noiseReduction,
            voiceMode: audio.voiceMode,
            voiceReplacements: audio.voiceReplacements,
            silenced: audio.muted || audio.removed || (audio.leftMuted && audio.rightMuted),
            transitions: workspace.playbackTransitions,
            levels: workspace.playbackLevels
        )
    }

    private var levels: some View {
        let normaliseOn = workspace.grade.audio.normalizeLoudness
        let automatic = ProductionExport.defaultLoudnessTarget(forPreset: workspace.activeExportPresetID)
        let gainLabel = normaliseOn ? "Trim after normalising" : "Gain"
        return LuttyDisclosure("Loudness", id: "audio.level", systemImage: "speaker.wave.2", detail: loudnessHeaderDetail,
                               revealed: tutorials.expected == .audioNormalize) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Normalise Loudness", isOn: $workspace.grade.audio.normalizeLoudness)
                    .paletteTarget(.normalizeLoudness)
                    .tutorialTarget(.audioNormalize)
                    .optionTooltip("Normalise Loudness",
                                   detail: "Makes this clip as loud as the target platform expects. Turn off to return to the source level.")
                if workspace.enhanceEnabledLoudness {
                    LuttyRowNote("Turned on by Enhance", font: LuttyTheme.captionFont)
                        .accessibilityIdentifier("lutty.audio.enhanceLoudnessNote")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                LuttyPicker("Target", selection: loudnessTarget,
                            choices: AudioEdits.LoudnessTargetSetting.allCases.map { setting in
                                let target = setting.target ?? automatic
                                let lufs = "\(Self.minusSign)\(Int(abs(target.lufs).rounded())) LUFS"
                                return LuttyChoice(setting, setting == .automatic
                                    ? "Automatic · \(target.title) · \(lufs)" : "\(target.title) · \(lufs)")
                            },
                            disabledReason: normaliseOn ? nil : "Turn on Normalise Loudness to choose a target.")
                if normaliseOn {
                    LuttyRowNote(loudnessTargetNote(automatic: automatic), font: LuttyTheme.captionFont)
                }
            }

            if let reading = loudnessReading {
                Text(reading)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityLabel("Loudness. " + reading)
            }

            HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
                adjustment(gainLabel,
                           value: $workspace.grade.audio.gainDB,
                           range: AudioEdits.gainRange,
                           labelWidth: normaliseOn ? 88 : 65,
                           readoutWidth: 54)
                    .paletteTarget(.audioGain)
                    .optionTooltip(gainLabel,
                                   detail: "Makes the whole clip louder or quieter. With Normalise on, this nudges the normalised result. Exported audio is checked after encoding to peak below −1 dBTP (−2 dBTP for AAC at 48 kbps/ch or less).")
                CompactAudioOutputMeter(workspace: workspace)
            }
            .task(id: loudnessProbeKey) {
                await loudnessProbe.measureIfNeeded(key: loudnessProbeKey, workspace: workspace)
            }
        }
        .resetAction(title: "Reset Loudness",
                     detail: "Reset Loudness: Gain to 0 dB and Normalise off. ⌘Z restores it.",
                     disabled: !workspace.grade.audio.hasLevelAdjustments) {
            workspace.resetAudioLevel()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .audioLoudness,
            disabled: !workspace.grade.audio.hasLevelAdjustments,
            help: "Toggle Before/After for Loudness during playback."
        ) {
            workspace.toggleSectionCompare(.audioLoudness)
        }
        .accessibilityHint("Normalise clip loudness to a platform target and adjust overall gain.")
    }

    private func loudnessTargetNote(automatic: AudioEdits.LoudnessTarget) -> String {
        if workspace.grade.audio.loudnessTarget == nil {
            return "Automatic follows your export preset: \(workspace.activeExportPresetTitle) uses \(automatic.title)."
        }
        return workspace.previewLoudnessTarget.detail
    }

    /// The measured source loudness and the gain that reaches the target, available even with Normalise off (`UX-071`).
    private var loudnessReading: String? {
        let key = loudnessProbeKey
        if key.silenced { return nil }
        let analysis: AudioEditing.LoudnessAnalysis? = {
            if let existing = workspace.loudnessAnalysis,
               let item = workspace.player.currentItem {
                let source = workspace.retimedCarrier?.playbackSource ?? AudioEditing.PlaybackSource(item.asset)
                let edits = workspace.grade.audio.resolvingLoudnessTarget(key.target)
                if existing.matches(source, edits: edits, levels: key.levels, transitions: key.transitions) {
                    return existing
                }
            }
            return loudnessProbe.cachedAnalysis(for: key)
        }()
        if let analysis, let lufs = analysis.integratedLUFS, let gain = analysis.gainDB {
            let levelAbs = abs(lufs).formatted(.number.precision(.fractionLength(1)))
            let level = lufs < 0 ? "\(Self.minusSign)\(levelAbs)" : levelAbs
            let change = Self.formatSignedDB(gain)
            let verb = workspace.grade.audio.normalizeLoudness ? "normalising" : "would normalise"
            return "Source \(level) LUFS · \(verb) \(change)"
        }
        if workspace.measuringLoudness || loudnessProbe.measuring {
            return "Measuring…"
        }
        return nil
    }

    private var loudnessTarget: Binding<AudioEdits.LoudnessTargetSetting> {
        Binding {
            AudioEdits.LoudnessTargetSetting(workspace.grade.audio.loudnessTarget)
        } set: { setting in
            var audio = workspace.grade.audio
            audio.loudnessTarget = setting.target
            if audio != workspace.grade.audio { workspace.grade.audio = audio }
        }
    }

    // MARK: - Cleanup (UX-073, UX-074)

    /// The engines each stage runs: the prepared chain's while the stage is in use, otherwise
    /// what this Mac would use. Nil until the background probe finishes.
    private var engines: AudioCleanupEngines? {
        guard let available = workspace.audioEngines else { return nil }
        let prepared = workspace.audioPlaybackSession?.engines
        let audio = workspace.grade.audio
        return AudioCleanupEngines(
            neuralDenoise: audio.noiseReduction > 0 ? prepared?.neuralDenoise ?? available.neuralDenoise
                : available.neuralDenoise,
            voiceIsolation: audio.voiceMode != .off ? prepared?.voiceIsolation ?? available.voiceIsolation
                : available.voiceIsolation)
    }

    private var cleanup: some View {
        let denoiseEngineNote = engines.map { " Engine: \($0.denoiseTitle)." } ?? ""
        let voiceEngineNote = engines.map { " Engine: \($0.voiceTitle)." } ?? ""
        return LuttyDisclosure("Cleanup", id: "audio.cleanup", systemImage: "waveform.badge.minus", detail: cleanupHeaderDetail,
                               revealed: [.audioDenoise, .audioRumble].contains(tutorials.expected)) {
            VStack(alignment: .leading, spacing: 3) {
                adjustment("Denoise", value: $workspace.grade.audio.noiseReduction, range: AudioEdits.noiseRange, percent: true)
                    .paletteTarget(.audioDenoise)
                    .tutorialTarget(.audioDenoise)
                    .optionTooltip("Denoise", detail: "Reduces steady background noise. Start around 50%; higher can make speech sound watery.\(denoiseEngineNote)")
                if workspace.grade.audio.noiseReduction > 0 {
                    denoiseReferenceAnchors
                    LuttyRowNote("Start around 50%. Higher can make speech sound watery.", font: LuttyTheme.captionFont)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                LuttyGroupLabel("Voice")
                LuttySegments(
                    title: "Voice",
                    selection: $workspace.grade.audio.voiceMode,
                    choices: [LuttyChoice(.off, "Off"), LuttyChoice(.isolate, "Isolate"), LuttyChoice(.reduce, "Reduce")],
                    showsTitle: true,
                    symbol: { mode in
                        switch mode {
                        case .off: "circle.slash"
                        case .isolate: "person.wave.2"
                        case .reduce: "person.fill.xmark"
                        }
                    },
                    detail: { mode in
                        switch mode {
                        case .off: "Leaves speech and background untouched.\(voiceEngineNote)"
                        case .isolate: "Keeps speech and removes steady background noise. Try it for talking in a noisy room.\(voiceEngineNote)"
                        case .reduce: "Lowers speech and keeps the surroundings.\(voiceEngineNote)"
                        }
                    }
                )
                .paletteTarget(.voiceIsolation)
            }

            reduceRumbleControl

            if workspace.grade.audio.hasCleanupAdjustments {
                cleanupActiveEngineCaption
            }
        }
        .resetAction(title: "Reset Cleanup",
                     detail: "Reset Cleanup: Denoise 0%, Voice off and Reduce Rumble off. ⌘Z restores it.",
                     disabled: !workspace.grade.audio.hasCleanupAdjustments) {
            matchRumbleTracker.clear(for: workspace.selection)
            workspace.resetAudioCleanup()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .audioCleanup,
            disabled: !workspace.grade.audio.hasCleanupAdjustments,
            help: "Toggle Before/After for Audio Cleanup during playback."
        ) {
            workspace.toggleSectionCompare(.audioCleanup)
        }
        .accessibilityHint(cleanupHeaderHint)
    }

    @ViewBuilder
    private var cleanupActiveEngineCaption: some View {
        let latencyPart: String? = (workspace.audioPlaybackSession?.latencySeconds).flatMap { latency in
            latency >= 0.005 ? "\(Int((latency * 1_000).rounded())) ms preview delay (synced)" : nil
        }
        let enginePart: String? = engines.map { "Denoise: \($0.denoiseTitle) · Voice: \($0.voiceTitle)" }
        let parts = [enginePart, latencyPart].compactMap { $0 }
        if !parts.isEmpty {
            LuttyRowNote(parts.joined(separator: " · "), font: LuttyTheme.captionFont)
        }
    }

    private var cleanupHeaderHint: String {
        if let engines {
            return "Reduce background noise, isolate or lower speech, and cut rumble. Denoise uses \(engines.denoiseTitle). Voice uses \(engines.voiceTitle)."
        }
        return "Reduce background noise, isolate or lower speech, and cut wind or handling rumble."
    }

    /// Reference anchors aligned roughly at 25% / 50% / 75% under the Denoise slider track (`UX-073`).
    private var denoiseReferenceAnchors: some View {
        HStack(spacing: 0) {
            Spacer(minLength: 0)
            Text("Gentle")
            Spacer(minLength: 0)
            Text("Balanced")
            Spacer(minLength: 0)
            Text("Strong")
            Spacer(minLength: 0)
        }
        .font(LuttyTheme.captionFont)
        .foregroundStyle(LuttyTheme.secondary)
        .opacity(0.78)
        .padding(.leading, 65 + LuttyTheme.rowSpacing)
        .padding(.trailing, 88)
        .accessibilityHidden(true)
    }

    /// Permanent Reduce Rumble toggle + conditional Cutoff slider (`UX-074`).
    private var reduceRumbleControl: some View {
        let currentHz = workspace.grade.audio.highPassHz
        let isOn = currentHz != nil
        let setByMatch = matchRumbleTracker.isSetByMatch(currentHz: currentHz, for: workspace.selection)
        let toggleBinding = Binding<Bool>(
            get: { workspace.grade.audio.highPassHz != nil },
            set: { enabled in
                var next = workspace.grade
                next.audio.highPassHz = enabled ? AudioEdits.defaultHighPassHz : nil
                guard next.audio != workspace.grade.audio else { return }
                matchRumbleTracker.clear(for: workspace.selection)
                workspace.edit(enabled ? "Reduce Rumble" : "Clear Rumble Filter", scope: .audio, grade: next)
            }
        )
        let cutoffBinding = Binding<Double>(
            get: { workspace.grade.audio.highPassHz ?? AudioEdits.defaultHighPassHz },
            set: { newValue in
                let clamped = min(AudioEdits.highPassRangeHz.upperBound,
                                  max(AudioEdits.highPassRangeHz.lowerBound, newValue.rounded()))
                guard workspace.grade.audio.highPassHz != clamped else { return }
                matchRumbleTracker.clear(for: workspace.selection)
                var audio = workspace.grade.audio
                audio.highPassHz = clamped
                workspace.grade.audio = audio
            }
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Toggle("Reduce Rumble", isOn: toggleBinding)
                    .optionTooltip("Reduce Rumble",
                                   detail: "Cuts wind, handling and traffic rumble below the cutoff. Turn off or ⌘Z to restore.")
                    .accessibilityIdentifier("lutty.audio.reduceRumble")
                    .tutorialTarget(.audioRumble)
                Spacer(minLength: 4)
                if setByMatch {
                    Text("Set by Match")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            if isOn {
                LuttyInlineSliderRow(
                    title: "Cutoff",
                    value: cutoffBinding,
                    range: AudioEdits.highPassRangeHz,
                    resetTo: AudioEdits.defaultHighPassHz,
                    step: 5,
                    unit: .custom(suffix: " Hz"),
                    quantize: { $0.rounded() },
                    readout: { "\(Int($0.rounded())) Hz" },
                    onEditingChanged: workspace.sliderEditing
                )
                .optionTooltip("Rumble Cutoff",
                               detail: "Rolls off low frequencies below this cutoff to cut wind, handling and traffic rumble.")
                .accessibilityIdentifier("lutty.audio.rumbleCutoff")
            }
        }
    }

    // MARK: - Equaliser (UX-072)

    private var bandsExpanded: Bool {
        settings.isSectionExpanded("audio.equalizer.bands", default: LuttySectionRegistry.defaultExpanded)
    }

    private var activeEQChannel: AudioEdits.EQChannel {
        if workspace.audioChannelCount > 1 && bandsExpanded && controls.separateChannels {
            return controls.channel == .right ? .right : .left
        }
        return .both
    }

    private var equalizer: some View {
        let eqChannel = activeEQChannel
        let provenance = AudioEQPreset.provenance(for: workspace.grade.audio, channel: eqChannel)
        return LuttyDisclosure("Equaliser", id: "audio.equalizer", systemImage: "slider.vertical.3", detail: equaliserHeaderDetail) {
            eqTaskPresets(provenance: provenance, channel: eqChannel)
            if case .modified(let origin) = provenance {
                Text("Custom (from \(origin.taskTitle))")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            } else if case .exact(let preset) = provenance,
                      !AudioEQPreset.taskPresets.contains(preset),
                      !bandsExpanded {
                Text("Active curve: \(preset.taskTitle)")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }

            showBandsDisclosure(provenance: provenance, channel: eqChannel)
        }
        .resetAction(title: "Reset Equaliser",
                     detail: "Reset Equaliser: all bands to 0 dB (Flat). ⌘Z restores it.",
                     disabled: !workspace.grade.audio.hasEQAdjustments) {
            workspace.resetAudioEqualizer()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .audioEqualizer,
            disabled: !workspace.grade.audio.hasEQAdjustments,
            help: "Toggle Before/After for Equaliser during playback."
        ) {
            workspace.toggleSectionCompare(.audioEqualizer)
        }
        .accessibilityHint("Shape the clip's tone with task curves or five frequency bands.")
        .paletteTarget(.audioEqualizer)
    }

    private func eqTaskPresets(provenance: AudioEQPreset.Provenance, channel: AudioEdits.EQChannel) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 4), spacing: 4) {
            ForEach(AudioEQPreset.taskPresets) { preset in
                let isExact: Bool = switch provenance {
                case .flat: preset == .flat
                case .exact(let active): active == preset
                case .modified, .custom: false
                }
                let isOrigin: Bool = {
                    if case .modified(let origin) = provenance { return origin == preset }
                    return false
                }()
                Button {
                    applyEQPreset(preset, channel: channel)
                } label: {
                    VStack(spacing: 2) {
                        CurveGlyph(gains: preset.gains)
                            .stroke(isExact || isOrigin ? LuttyTheme.accent : LuttyTheme.secondary,
                                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                            .frame(width: 24, height: 13)
                        Text(preset.taskTitle)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 2)
                    .frame(maxWidth: .infinity, minHeight: 38)
                    .background { eqTileSurface(selected: isExact, originOutlined: isOrigin) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.taskTitle)
                .accessibilityValue(isOrigin ? "Modified" : "")
                .accessibilityAddTraits(isExact ? .isSelected : [])
                .optionTooltip(preset.taskTitle, detail: preset.tooltipDetail)
            }
        }
        .accessibilityLabel("Equaliser task curves")
    }

    @ViewBuilder
    private func eqTileSurface(selected: Bool, originOutlined: Bool) -> some View {
        if selected {
            LuttyTheme.optionSurface(selected: true)
        } else if originOutlined {
            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                .strokeBorder(LuttyTheme.accent.opacity(0.75), style: StrokeStyle(lineWidth: 1.25, dash: [4, 2]))
        } else {
            LuttyTheme.optionSurface(selected: false)
        }
    }

    private func showBandsDisclosure(provenance: AudioEQPreset.Provenance, channel: AudioEdits.EQChannel) -> some View {
        let bandsDetail: String? = {
            if workspace.audioChannelCount > 1 && controls.separateChannels {
                return "L/R"
            }
            return workspace.grade.audio.hasEQAdjustments ? "Adjusted" : nil
        }()
        return LuttyDisclosure("Bands", id: "audio.equalizer.bands", detail: bandsDetail, level: .group) {
            moreCurvesMenu(provenance: provenance, channel: channel)

            if workspace.audioChannelCount > 1 {
                Toggle("Edit Channels Separately", isOn: $controls.separateChannels)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip("Edit Channels Separately",
                                   detail: "Adjust the left and right stereo channels independently.")
                if controls.separateChannels {
                    LuttySegments(
                        title: "Equaliser channels",
                        selection: $controls.channel,
                        choices: [
                            LuttyChoice(.left, "Left"),
                            LuttyChoice(.right, "Right"),
                        ],
                        showsTitle: true,
                        detail: { item in
                            "Adjust frequency bands for the \(item.rawValue) channel only."
                        }
                    )
                }
            }

            ForEach(AudioEdits.EQBand.allCases) { band in
                bandControl(band, channel: channel)
            }
        }
        .accessibilityIdentifier("lutty.audio.equaliser.showBands")
        .optionTooltip("Bands",
                       detail: "Reveal five frequency sliders, additional tone curves and per-channel controls.")
    }

    private func moreCurvesMenu(provenance: AudioEQPreset.Provenance, channel: AudioEdits.EQChannel) -> some View {
        let activeCurve: AudioEQPreset? = {
            if case .exact(let preset) = provenance, AudioEQPreset.moreCurves.contains(preset) {
                return preset
            }
            return nil
        }()
        return LuttyPicker(
            "More Curves",
            selection: Binding<AudioEQPreset?>(
                get: { activeCurve },
                set: { curve in
                    if let curve { applyEQPreset(curve, channel: channel) }
                }
            ),
            choices: AudioEQPreset.moreCurves.map { LuttyChoice($0, $0.taskTitle) },
            placeholder: "Choose…",
            isActive: activeCurve != nil
        )
        .optionTooltip("More Curves", detail: "Apply Speech Boost, Bass Boost or genre tone curves.")
    }

    private func applyEQPreset(_ preset: AudioEQPreset, channel: AudioEdits.EQChannel) {
        var audio = workspace.grade.audio
        preset.apply(to: &audio, channel: channel)
        if audio != workspace.grade.audio {
            workspace.grade.audio = audio
        }
    }

    private func bandControl(_ band: AudioEdits.EQBand, channel: AudioEdits.EQChannel) -> some View {
        let left = workspace.grade.audio.eqGain(for: band, channel: .left)
        let right = workspace.grade.audio.eqGain(for: band, channel: .right)
        let mixed = channel == .both && left != right
        let value = Binding<Double> {
            let audio = workspace.grade.audio
            if channel == .both {
                return (audio.eqGain(for: band, channel: .left) + audio.eqGain(for: band, channel: .right)) / 2
            }
            return audio.eqGain(for: band, channel: channel)
        } set: { gain in
            var audio = workspace.grade.audio
            audio.setEQGain(gain, for: band, channel: channel)
            if !audio.hasEQAdjustments {
                audio.eqPresetID = nil
            }
            if audio != workspace.grade.audio { workspace.grade.audio = audio }
        }
        let hz = band.frequencyHz
        let frequency = hz < 1_000 ? "\(Int(hz)) Hz" :
            (hz / 1_000).formatted(.number.precision(.fractionLength(0...2))) + " kHz"
        return adjustment(band.title, subtitle: frequency, value: value, range: AudioEdits.eqRange, mixed: mixed)
    }

    // MARK: - Track (UX-070, UX-075, UX-079)

    /// The track and its mutes, or Restore when the track is removed. Reset sits in the section's title row.
    private var track: some View {
        LuttyDisclosure("Track", id: "audio.track", systemImage: "hifispeaker", detail: trackHeaderDetail) {
            if workspace.grade.audio.removed {
                LuttyIconButton(title: "Restore Audio Track", systemImage: "arrow.uturn.backward",
                                detail: "Restores the clip's audio track in preview and export. ⌘Z undoes it.",
                                showsTitle: true) {
                    workspace.grade.audio.removed = false
                }
            } else {
                channels
            }
        }
        .resetAction(title: "Reset Track",
                     detail: "Reset Track: unmutes audio and both channels. ⌘Z restores it.",
                     disabled: !workspace.grade.audio.hasTrackAdjustments) {
            workspace.resetAudioTrack()
        }
        .accessibilityHint("Mute the clip's audio or individual channels, or restore a removed track.")
    }

    private var channels: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            Toggle("Mute Audio", isOn: $workspace.grade.audio.muted)
                .optionTooltip("Mute Audio",
                               detail: "Silences this clip in preview and export. The source file keeps its audio.")
            if workspace.audioChannelCount > 1 {
                VStack(alignment: .leading, spacing: 4) {
                    LuttyGroupLabel("Channels")
                    HStack(spacing: 12) {
                        Toggle("Mute Left", isOn: $workspace.grade.audio.leftMuted)
                            .optionTooltip("Mute Left",
                                           detail: "Silences the left channel only in preview and export.")
                        Toggle("Mute Right", isOn: $workspace.grade.audio.rightMuted)
                            .optionTooltip("Mute Right",
                                           detail: "Silences the right channel only in preview and export.")
                    }
                }
            }
        }
        .font(LuttyTheme.secondaryFont)
    }

    // MARK: - Replace Voice

    private var replaceVoiceHeaderDetail: String? {
        let count = workspace.grade.audio.voiceReplacements.count
        guard count > 0 else { return nil }
        let missingCount = workspace.missingVoiceReplacements.count
        if missingCount > 0 {
            return missingCount == 1 ? "1 missing" : "\(missingCount) missing"
        }
        return count == 1 ? "1 passage" : "\(count) passages"
    }

    private var replaceVoiceSection: some View {
        let replacements = workspace.grade.audio.voiceReplacements
        let missingIDs = Set(workspace.missingVoiceReplacements.map(\.id))
        return LuttyDisclosure(
            "Replace Voice",
            id: "audio.replaceVoice",
            systemImage: "mic",
            detail: replaceVoiceHeaderDetail
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if !missingIDs.isEmpty {
                    LuttyBanner(
                        severity: .warning,
                        message: missingIDs.count == 1
                            ? "A replacement voice file is missing. Relink or remove it before exporting."
                            : "\(missingIDs.count) replacement voice files are missing. Relink or remove them before exporting.",
                        dismissal: .whileTrue("Clears once every replacement voice file is found or removed.")
                    )
                }

                LuttyIconButton(
                    title: "Replace Voice…",
                    systemImage: "mic.badge.plus",
                    detail: "Replace the sound of a passage by recording a new take or choosing an audio file.",
                    showsTitle: true
                ) {
                    replaceVoice.open(workspace: workspace)
                }
                .accessibilityIdentifier("lutty.audio.replaceVoice")

                if !replacements.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(replacements) { item in
                            replaceVoiceRow(item, isMissing: missingIDs.contains(item.id))
                        }
                    }
                }
            }
        }
        .resetAction(
            title: "Clear Voice Replacements",
            detail: "Remove all voice replacements on this clip. ⌘Z restores them.",
            disabled: replacements.isEmpty
        ) {
            workspace.clearVoiceReplacements()
        }
        .accessibilityHint("Replace the sound of one passage with a recorded take or chosen audio file.")
        .sheet(isPresented: $replaceVoice.isPresented) {
            ReplaceVoiceSheet(workspace: workspace, controller: replaceVoice)
        }
    }

    private func replaceVoiceRow(_ item: VoiceReplacement, isMissing: Bool) -> some View {
        let rangeText = "\(Self.formatPassageTime(item.start)) – \(Self.formatPassageTime(item.end))"
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.sourceFileName)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(isMissing ? LuttyTheme.warning : LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(isMissing ? "\(rangeText) · Missing file" : "\(rangeText) · \(Self.formatSignedDB(item.gainDB))")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(isMissing ? LuttyTheme.warning : LuttyTheme.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isMissing {
                    Button("Relink…") {
                        workspace.relinkVoiceReplacement(id: item.id)
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel("Relink missing replacement voice \(item.sourceFileName)")
                    .optionTooltip("Relink File", detail: "Locate the missing replacement voice file on disk.")
                } else {
                    Button("Edit…") {
                        replaceVoice.open(workspace: workspace, editing: item)
                    }
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .accessibilityLabel("Edit voice replacement \(item.sourceFileName)")
                    .optionTooltip("Edit Replacement", detail: "Adjust this replacement’s range, start offset or gain.")
                }

                Button("Remove") {
                    workspace.removeVoiceReplacement(id: item.id)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Remove voice replacement \(item.sourceFileName)")
                .optionTooltip("Remove Replacement", detail: "Restore the original sound for this passage. ⌘Z undoes it.")
            }
        }
        .padding(8)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
    }

    // MARK: - Replace Screen

    private var replaceScreenHeaderDetail: String? {
        let count = workspace.grade.pictureReplacements.count
        guard count > 0 else { return nil }
        let missingCount = workspace.missingPictureReplacements.count
        if missingCount > 0 {
            return missingCount == 1 ? "1 missing" : "\(missingCount) missing"
        }
        return count == 1 ? "1 passage" : "\(count) passages"
    }

    private var replaceScreenSection: some View {
        let replacements = workspace.grade.pictureReplacements
        let missingIDs = Set(workspace.missingPictureReplacements.map(\.id))
        return LuttyDisclosure(
            "Replace Screen",
            id: "audio.replaceScreen",
            systemImage: "film",
            detail: replaceScreenHeaderDetail
        ) {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if !missingIDs.isEmpty {
                    LuttyBanner(
                        severity: .warning,
                        message: missingIDs.count == 1
                            ? "A replacement video is missing. Relink or remove it before exporting."
                            : "\(missingIDs.count) replacement videos are missing. Relink or remove them before exporting.",
                        dismissal: .whileTrue("Clears once every replacement video is found or removed.")
                    )
                }

                LuttyIconButton(
                    title: "Replace Screen…",
                    systemImage: "video.badge.plus",
                    detail: "Replace the picture of a passage with a chosen video file while keeping the original sound.",
                    showsTitle: true
                ) {
                    replaceScreen.open(workspace: workspace)
                }
                .accessibilityIdentifier("lutty.audio.replaceScreen")

                if !replacements.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(replacements) { item in
                            replaceScreenRow(item, isMissing: missingIDs.contains(item.id))
                        }
                    }
                }
            }
        }
        .resetAction(
            title: "Clear Screen Replacements",
            detail: "Remove all screen replacements on this clip. ⌘Z restores them.",
            disabled: replacements.isEmpty
        ) {
            workspace.clearPictureReplacements()
        }
        .accessibilityHint("Replace the picture of one passage with another video file while keeping the clip’s sound.")
        .sheet(isPresented: $replaceScreen.isPresented) {
            ReplaceScreenSheet(workspace: workspace, controller: replaceScreen)
        }
    }

    private func replaceScreenRow(_ item: PictureReplacement, isMissing: Bool) -> some View {
        let rangeText = "\(Self.formatPassageTime(item.start)) – \(Self.formatPassageTime(item.end))"
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.sourceFileName)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(isMissing ? LuttyTheme.warning : LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(isMissing ? "\(rangeText) · Missing file" : rangeText)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(isMissing ? LuttyTheme.warning : LuttyTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isMissing {
                Button("Relink…") {
                    workspace.relinkPictureReplacement(id: item.id)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Relink missing replacement video \(item.sourceFileName)")
                .optionTooltip("Relink File", detail: "Locate the missing replacement video file on disk.")
            } else {
                Button("Edit…") {
                    replaceScreen.open(workspace: workspace, editing: item)
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Edit screen replacement \(item.sourceFileName)")
                .optionTooltip("Edit Replacement", detail: "Adjust this replacement’s range or start offset.")
            }

            Button("Remove") {
                workspace.removePictureReplacement(id: item.id)
            }
            .buttonStyle(LuttyButtonStyle(compact: true))
            .accessibilityLabel("Remove screen replacement \(item.sourceFileName)")
            .optionTooltip("Remove Replacement", detail: "Restore the original picture for this passage. ⌘Z undoes it.")
        }
        .padding(8)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
    }

    private static func formatPassageTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let mins = Int(clamped) / 60
        let secs = clamped - Double(mins * 60)
        return String(format: "%d:%04.1f", mins, secs)
    }

    // MARK: - Match Audio (UX-070, Plan 113)

    /// Unified Match Audio entry point: match this clip to one reference, or match multiple clips together.
    private var matchSection: some View {
        LuttyDisclosure("Match Audio", id: "audio.match", systemImage: "equal.circle") { matchControls }
            .accessibilityHint("Match this clip to a reference or match multiple video clips together.")
            .paletteTarget(.audioMatch)
            .sheet(isPresented: $matchTo.isPresented) {
                AudioMatchToSheet(workspace: workspace, controller: matchTo)
            }
            .sheet(isPresented: $batchMatch.isPresented) {
                BatchAudioMatchSheet(workspace: workspace, controller: batchMatch)
            }
    }

    @ViewBuilder private var matchControls: some View {
        let current = workspace.selection
        let libraryVideos = workspace.media.filter(GradeEngine.isVideo)
        let hasOtherVideo = libraryVideos.contains { $0 != current }
        let singleReason: String? = current.map(GradeEngine.isVideo) != true
            ? "Show a video in the preview first."
            : !hasOtherVideo ? "Add another video to the library to use as the reference." : nil

        let selectedVideos = LibrarySelection.ordered(
            workspace.batchSelection,
            shown: workspace.visibleMedia,
            library: workspace.media
        ).filter(GradeEngine.isVideo)
        let batchBusyReason: String? = workspace.batchEnhance.running
            ? "Wait for Enhance to finish."
            : workspace.automation.running ? "Wait for the running workflow to finish." : nil
        let multiReason: String? = batchBusyReason
            ?? (libraryVideos.count < 2 ? "Add at least two videos to the library to match multiple clips." : nil)
        let multiCount = selectedVideos.count >= 2 ? selectedVideos.count : libraryVideos.count

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyIconButton(
                title: "Match This Clip to Reference…",
                systemImage: "waveform",
                detail: singleReason ?? "Choose a reference clip and preview the level and tone match before applying it.",
                showsTitle: true
            ) {
                matchTo.open(workspace: workspace)
            }
            .disabled(singleReason != nil)
            .accessibilityIdentifier("lutty.audio.matchTo")

            LuttyIconButton(
                title: "Match Multiple Clips…",
                systemImage: "waveform.badge.magnifyingglass",
                detail: multiReason ?? "Measure \(multiCount) videos together and align loudness, rumble filter, denoise, and equaliser in one undoable step.",
                showsTitle: true
            ) {
                if selectedVideos.count < 2 {
                    workspace.batchSelection = Set(libraryVideos)
                }
                batchMatch.open(workspace: workspace)
            }
            .disabled(multiReason != nil)
            .accessibilityIdentifier("lutty.audio.matchMultiple")

            if let reason = singleReason ?? multiReason {
                LuttyRowNote(reason, font: LuttyTheme.captionFont)
            }
            if let summary = batchMatch.lastSummary {
                LuttyRowNote("Last match: " + summary, font: LuttyTheme.captionFont)
                    .accessibilityIdentifier("lutty.audio.matchMultipleSummary")
            }
        }
    }

    // MARK: - Shared Slider Helper

    private func adjustment(_ title: String, subtitle: String? = nil, value: Binding<Double>,
                            range: ClosedRange<Double>, percent: Bool = false, mixed: Bool = false,
                            labelWidth: CGFloat = 65, readoutWidth: CGFloat = 60) -> some View {
        let precision = percent ? 100.0 : 2.0
        return LuttyInlineSliderRow(
            title: title,
            subtitle: subtitle,
            value: value,
            range: range,
            resetTo: 0,
            unit: percent ? .percent() : .decibels,
            quantize: { ($0 * precision).rounded() / precision },
            mixed: mixed,
            readout: { current in
                if mixed { return "Mixed" }
                if percent { return current.formatted(.percent.precision(.fractionLength(0))) }
                return current.formatted(.number.precision(.fractionLength(1))) + " dB"
            },
            labelWidth: labelWidth,
            readoutWidth: readoutWidth,
            onEditingChanged: workspace.sliderEditing
        )
    }

    private struct CurveGlyph: Shape {
        let gains: [Double]

        func path(in rect: CGRect) -> Path {
            Path { path in
                for (index, gain) in gains.enumerated() {
                    let x = rect.minX + rect.width * Double(index) / Double(gains.count - 1)
                    let y = rect.midY - rect.height * gain / 13
                    let point = CGPoint(x: x, y: y)
                    if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
                }
            }
        }
    }
}
