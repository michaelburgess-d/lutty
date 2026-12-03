import LuttyCore
import SwiftUI

struct AudioTimeline: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let edits = workspace.grade.audio
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                LuttyIconButton(title: edits.muted ? "Unmute Audio" : "Mute Audio",
                                systemImage: edits.muted || edits.removed ? "speaker.slash" : "speaker.wave.2") {
                    workspace.grade.audio.muted.toggle()
                }
                .disabled(workspace.audioChannelCount == 0 || edits.removed)
                LuttyIconButton(title: edits.removed ? "Restore Audio Track" : "Remove Audio Track",
                                systemImage: edits.removed ? "arrow.uturn.backward" : "trash",
                                detail: "Remove audio from preview and export. The source is preserved.") {
                    workspace.grade.audio.removed.toggle()
                }
                .disabled(workspace.audioChannelCount == 0)
            }
            .frame(width: TimelineLaneLayout.leading, alignment: .leading)

            lane(edits)

            HStack(spacing: 7) {
                Text(workspace.audioChannelCount == 1 ? "Mono" : "Audio")
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                LuttyIconButton(title: "Audio Adjustments", systemImage: "slider.horizontal.3",
                                detail: "Set loudness, equalizer, noise reduction and voice processing.") {
                    workspace.showAudioTools.toggle()
                }
                .popover(isPresented: $workspace.showAudioTools, arrowEdge: .top) {
                    AudioAdjustmentsPanel(workspace: workspace)
                }
            }
            .frame(width: TimelineLaneLayout.trailing, alignment: .trailing)
        }
        .font(LuttyTheme.secondaryFont)
        .padding(.horizontal, TimelineLaneLayout.inset)
        .frame(height: PreviewLayout.audioLaneHeight)
    }

    private func lane(_ edits: AudioEdits) -> some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 4).fill(.black.opacity(0.45))
                if let waveform = workspace.audioWaveform, !edits.removed {
                    VStack(spacing: 1) {
                        AudioWaveformLane(samples: waveform.left, name: waveform.channelCount == 1 ? "M" : "L",
                                          muted: edits.muted || edits.leftMuted)
                        if waveform.channelCount > 1 {
                            AudioWaveformLane(samples: waveform.right, name: "R", muted: edits.muted || edits.rightMuted)
                        }
                    }
                } else {
                    Text(edits.removed ? "Audio removed" : workspace.audioLaneStatus)
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if workspace.duration > 0 {
                    TimelineMarker(workspace: workspace, width: proxy.size.width,
                                   scale: proxy.size.width / workspace.duration)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    if !workspace.scrubbing { workspace.beginScrubbing() }
                    workspace.scrub(to: time(at: event.location.x, width: proxy.size.width))
                }
                .onEnded { event in
                    workspace.endScrubbing(at: time(at: event.location.x, width: proxy.size.width))
                })
        }
        .padding(.vertical, 4)
        .accessibilityLabel("Audio waveform")
        .help("Click or drag to scrub the edited timeline.")
    }

    private func time(at x: CGFloat, width: CGFloat) -> Double {
        guard width > 0 else { return 0 }
        return workspace.duration * min(1, max(0, x / width))
    }
}

private struct AudioWaveformLane: View {
    let samples: [Float]
    let name: String
    let muted: Bool

    var body: some View {
        Canvas { context, size in
            guard !samples.isEmpty else { return }
            let center = size.height / 2
            let scale = size.width / CGFloat(samples.count)
            let baseline = Path { path in
                path.move(to: CGPoint(x: 0, y: center))
                path.addLine(to: CGPoint(x: size.width, y: center))
            }
            context.stroke(baseline, with: .color(.secondary.opacity(0.3)), lineWidth: 1)
            let peaks = Path { path in
                for (index, sample) in samples.enumerated() where sample > 0 {
                    let x = (CGFloat(index) + 0.5) * scale
                    let halfHeight = min(1, CGFloat(sample)) * max(1, center - 1)
                    path.move(to: CGPoint(x: x, y: center - halfHeight))
                    path.addLine(to: CGPoint(x: x, y: center + halfHeight))
                }
            }
            context.stroke(peaks, with: .color(muted ? .secondary.opacity(0.5) : .mint.opacity(0.8)),
                           lineWidth: max(1, scale * 0.67))
        }
        .overlay(alignment: .leading) {
            Text(name)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(3)
                .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 3))
                .padding(.leading, 4)
        }
    }
}

private struct AudioAdjustmentsPanel: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Audio").font(LuttyTheme.sectionFont)
            LuttyPicker("Playback speed", selection: $workspace.speed, choices: PlaybackRates.forward.map { rate in
                LuttyChoice(rate, rate.formatted(.number.precision(.fractionLength(0...2))) + "×")
            })
            if workspace.audioChannelCount > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    if workspace.audioChannelCount > 1 {
                        HStack(spacing: 14) {
                            Toggle("Mute left", isOn: $workspace.grade.audio.leftMuted)
                            Toggle("Mute right", isOn: $workspace.grade.audio.rightMuted)
                        }
                    }
                    Toggle("Normalize loudness", isOn: $workspace.grade.audio.normalizeLoudness)
                    LuttyPicker("Voice", selection: $workspace.grade.audio.voiceMode,
                                choices: AudioEdits.VoiceMode.allCases.map { LuttyChoice($0, $0.title) })
                    adjustment("Noise reduction", value: $workspace.grade.audio.noiseReduction, range: AudioEdits.noiseRange, percent: true)
                    adjustment("Gain", value: $workspace.grade.audio.gainDB, range: AudioEdits.gainRange)
                    Text("Equalizer").font(LuttyTheme.sectionFont)
                    adjustment("Bass", value: $workspace.grade.audio.bassDB, range: AudioEdits.eqRange)
                    adjustment("Mid", value: $workspace.grade.audio.midDB, range: AudioEdits.eqRange)
                    adjustment("Treble", value: $workspace.grade.audio.trebleDB, range: AudioEdits.eqRange)
                    LuttyIconButton(title: "Reset Audio", systemImage: "arrow.counterclockwise", showsTitle: true) {
                        workspace.grade.audio = AudioEdits()
                    }
                    .disabled(workspace.grade.audio.isNeutral)
                }
                .disabled(workspace.grade.audio.removed)
            } else {
                Text(workspace.audioLaneStatus).foregroundStyle(LuttyTheme.secondary)
            }
        }
        .padding(16)
        .frame(width: 310)
        .background(LuttyTheme.inspector)
        .luttyFormControls()
    }

    private func adjustment(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, percent: Bool = false) -> some View {
        let rounded = Binding(get: { value.wrappedValue }, set: { newValue in
            let precision = percent ? 100.0 : 2.0
            let next = (newValue * precision).rounded() / precision
            if next != value.wrappedValue { value.wrappedValue = next }
        })
        return VStack(alignment: .leading, spacing: 3) {
            LabeledContent(title) {
                Text(percent ? value.wrappedValue.formatted(.percent.precision(.fractionLength(0))) :
                        value.wrappedValue.formatted(.number.precision(.fractionLength(1))) + " dB")
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
            }
            Slider(value: rounded, in: range) { Text(title) }
                .sliderReset(title, value: value, to: 0)
        }
    }
}
