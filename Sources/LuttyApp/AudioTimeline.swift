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
                LuttyIconButton(title: "Open Audio", systemImage: "slider.horizontal.3",
                                detail: "Set loudness, equalizer, noise reduction and voice processing.",
                                shortcut: .audioTab, action: workspace.openAudioTools)
            }
            .frame(width: TimelineLaneLayout.trailingWidth(showingConformChip: workspace.isHighFPSConformEligible),
                   alignment: .trailing)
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
