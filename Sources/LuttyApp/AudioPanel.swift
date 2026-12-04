import LuttyCore
import SwiftUI

struct AudioPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var paletteJump: PaletteJumpModel
    @StateObject private var controls = Controls()

    private static let levelSection = "audio.level"

    private final class Controls: ObservableObject {
        @Published var channel = AudioEdits.EQChannel.both
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _paletteJump = ObservedObject(wrappedValue: workspace.paletteJump)
    }

    var body: some View {
        if workspace.audioChannelCount > 0 {
            track
            if !workspace.grade.audio.removed {
                equalizer
                levels
                    // A palette jump to Audio Gain or Normalize Loudness opens Level before the inspector scrolls.
                    .onChange(of: paletteJump.request?.id, initial: true) { _, _ in
                        let destination = paletteJump.request?.destination
                        if destination == .audioGain || destination == .normalizeLoudness {
                            LuttySettings.shared.setSections([Self.levelSection], expanded: true)
                        }
                    }
                cleanup
                AudioVisualizer(workspace: workspace)
            }
        } else {
            Label(workspace.isVideo ? workspace.audioLaneStatus : "Select a video with audio.", systemImage: "waveform")
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    /// The track and its mutes, or Restore when the track is removed. Reset sits in the section's title row.
    private var track: some View {
        LuttyDisclosure(trackStatus, id: "audio.track") {
            if workspace.grade.audio.removed {
                LuttyIconButton(title: "Restore Audio Track", systemImage: "arrow.uturn.backward", showsTitle: true) {
                    workspace.grade.audio.removed = false
                }
            } else {
                channels
            }
        }
        .accessory {
            LuttyIconButton(title: "Reset Audio", systemImage: "arrow.counterclockwise",
                            detail: "Restore the track and reset its audio adjustments.") {
                workspace.grade.audio = AudioEdits()
            }
            .disabled(workspace.grade.audio.isNeutral)
        }
    }

    private var trackStatus: String {
        if workspace.grade.audio.removed { return "Audio Removed" }
        switch workspace.audioChannelCount {
        case 1: return "Mono Track"
        case 2: return "Stereo Track"
        default: return "\(workspace.audioChannelCount)-Channel Track"
        }
    }

    private var channels: some View {
        HStack(spacing: 12) {
            Toggle("Mute Track", isOn: $workspace.grade.audio.muted)
            if workspace.audioChannelCount > 1 {
                Toggle("Mute Left", isOn: $workspace.grade.audio.leftMuted)
                Toggle("Mute Right", isOn: $workspace.grade.audio.rightMuted)
            }
        }
        .font(LuttyTheme.secondaryFont)
    }

    private var selectedChannel: AudioEdits.EQChannel {
        workspace.audioChannelCount > 1 ? controls.channel : .left
    }

    private var equalizer: some View {
        LuttyDisclosure("Equalizer", id: "audio.equalizer") {
            if workspace.audioChannelCount > 1 {
                HStack(spacing: 4) {
                    ForEach(AudioEdits.EQChannel.allCases) { channel in
                        Button {
                            controls.channel = channel
                        } label: {
                            Text(channel.rawValue.capitalized)
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(channel == selectedChannel ? LuttyTheme.accent : LuttyTheme.primary)
                                .frame(maxWidth: .infinity, minHeight: 29)
                                .background { LuttyTheme.optionSurface(selected: channel == selectedChannel) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(channel == selectedChannel ? .isSelected : [])
                        .optionTooltip(channel.rawValue.capitalized + " EQ", detail: "Set bands for " + channelDescription(channel) + ".")
                    }
                }
                .accessibilityLabel("Equalizer channels")
            }
            eqPresets
            ForEach(AudioEdits.EQBand.allCases) { band in
                bandControl(band)
            }
        }
    }

    private var eqPresets: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 47), spacing: 4)], spacing: 4) {
            ForEach(AudioEQPreset.allCases) { preset in
                let active = preset.matches(workspace.grade.audio, channel: selectedChannel)
                Button {
                    var audio = workspace.grade.audio
                    preset.apply(to: &audio, channel: selectedChannel)
                    if audio != workspace.grade.audio { workspace.grade.audio = audio }
                } label: {
                    VStack(spacing: 1) {
                        CurveGlyph(gains: preset.gains)
                            .stroke(active ? LuttyTheme.accent : LuttyTheme.secondary,
                                    style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
                            .frame(width: 24, height: 13)
                        Text(preset == .voice ? "Voice" : preset.title)
                            .font(.system(size: 10, weight: .medium))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, minHeight: 33)
                    .background { LuttyTheme.optionSurface(selected: active) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.title)
                .accessibilityAddTraits(active ? .isSelected : [])
                .optionTooltip(preset.title, detail: "Apply this curve to " + channelDescription(selectedChannel) + ".")
            }
        }
        .accessibilityLabel("Equalizer presets")
    }

    private func channelDescription(_ channel: AudioEdits.EQChannel) -> String {
        channel == .both ? "both channels together" : "the \(channel.rawValue) channel"
    }

    private func bandControl(_ band: AudioEdits.EQBand) -> some View {
        let channel = selectedChannel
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
            if audio != workspace.grade.audio { workspace.grade.audio = audio }
        }
        let hz = band.frequencyHz
        let frequency = hz < 1_000 ? "\(Int(hz)) Hz" :
            (hz / 1_000).formatted(.number.precision(.fractionLength(0...2))) + " kHz"
        return adjustment(band.title, subtitle: frequency, value: value, range: AudioEdits.eqRange, mixed: mixed)
    }

    private var levels: some View {
        LuttyDisclosure("Level", id: Self.levelSection) {
            adjustment("Gain", value: $workspace.grade.audio.gainDB, range: AudioEdits.gainRange)
                .paletteTarget(.audioGain)
            Toggle("Normalize Loudness", isOn: $workspace.grade.audio.normalizeLoudness)
                .paletteTarget(.normalizeLoudness)
            if workspace.grade.audio.normalizeLoudness {
                let automatic = ProductionExport.defaultLoudnessTarget(forPreset: workspace.exportTarget.rawValue)
                LuttyPicker("Target", selection: loudnessTarget,
                            choices: AudioEdits.LoudnessTargetSetting.allCases.map { setting in
                                let target = setting.target ?? automatic
                                let lufs = target.lufs.formatted(.number.precision(.fractionLength(0))) + " LUFS"
                                return LuttyChoice(setting, setting == .automatic
                                    ? "Automatic · \(target.title) · \(lufs)" : "\(target.title) · \(lufs)")
                            })
                Text(loudnessDetail(automatic: automatic))
                    .font(.system(size: 11))
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let reading = loudnessReading {
                    Text(reading)
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityLabel("Loudness. " + reading)
                }
            }
        }
    }

    private func loudnessDetail(automatic: AudioEdits.LoudnessTarget) -> String {
        let target = workspace.previewLoudnessTarget
        var detail = target.detail
        if workspace.grade.audio.loudnessTarget == nil {
            detail = "Automatic follows the export preset: Social for YouTube, Instagram and WhatsApp, "
                + "Podcast otherwise. \(workspace.exportTarget.title) uses \(automatic.title)."
        }
        return detail + " Exported audio is checked after encoding to peak below −1 dBTP, "
            + "or −2 dBTP for AAC at 48 kbps per channel or less."
    }

    /// The measured source loudness and the gain that reaches the target, once analysis finishes.
    private var loudnessReading: String? {
        if workspace.measuringLoudness { return "Measuring loudness…" }
        guard let analysis = workspace.loudnessAnalysis, analysis.target == workspace.previewLoudnessTarget,
              let lufs = analysis.integratedLUFS, let gain = analysis.gainDB else { return nil }
        let level = lufs.formatted(.number.precision(.fractionLength(1)))
        let change = gain.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))
        return "Source \(level) LUFS · normalizing \(change) dB"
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
        LuttyDisclosure("Cleanup", id: "audio.cleanup") {
            adjustment("Denoise", value: $workspace.grade.audio.noiseReduction, range: AudioEdits.noiseRange, percent: true)
            LuttySegments(title: "Voice", selection: $workspace.grade.audio.voiceMode,
                          choices: AudioEdits.VoiceMode.allCases.map { LuttyChoice($0, $0 == .off ? "Voice Off" : $0.title) },
                          symbol: { mode in
                              switch mode {
                              case .off: "circle.slash"
                              case .isolate: "person.wave.2"
                              case .reduce: "person.fill.xmark"
                              }
                          })
            if let engines {
                Text("Denoise: \(engines.denoiseTitle) · Voice: \(engines.voiceTitle)")
                    .font(.system(size: 11))
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityLabel("Denoise uses \(engines.denoiseTitle). Voice uses \(engines.voiceTitle).")
            } else {
                Text("Checking cleanup engines…")
                    .font(.system(size: 11))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            if let latency = workspace.audioPlaybackSession?.latencySeconds, latency >= 0.005 {
                Text("Cleanup delays sound by \(Int((latency * 1_000).rounded())) ms. Preview processes it ahead of playback, so it stays in sync.")
                    .font(.system(size: 11))
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func adjustment(_ title: String, subtitle: String? = nil, value: Binding<Double>,
                            range: ClosedRange<Double>, percent: Bool = false, mixed: Bool = false) -> some View {
        let rounded = Binding(get: { value.wrappedValue }, set: { next in
            let precision = percent ? 100.0 : 2.0
            let gain = (next * precision).rounded() / precision
            if mixed || gain != value.wrappedValue { value.wrappedValue = gain }
        })
        let reading = if mixed { "Mixed" } else if percent {
            value.wrappedValue.formatted(.percent.precision(.fractionLength(0)))
        } else { value.wrappedValue.formatted(.number.precision(.fractionLength(1))) + " dB" }
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(LuttyTheme.secondaryFont.weight(.medium))
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(LuttyTheme.secondary)
                }
            }
            .frame(width: 65, alignment: .leading)
            .accessibilityHidden(true)
            HStack(spacing: 6) {
                Slider(value: rounded, in: range) { Text(title) }
                    .labelsHidden()
                    .accessibilityValue(reading)
                Text(reading)
                    .monospacedDigit()
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(mixed ? LuttyTheme.accent : LuttyTheme.secondary)
                    .frame(width: 60, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .sliderReset(title, value: value, to: 0, isAtDefault: !mixed && value.wrappedValue == 0)
        }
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
