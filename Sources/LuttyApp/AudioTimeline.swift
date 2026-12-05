import LuttyCore
import SwiftUI

struct AudioTimeline: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let edits = workspace.grade.audio
        HStack(spacing: 8) {
            AudioTimelineLeadingControls(workspace: workspace)
                .frame(width: TimelineLaneLayout.leading, alignment: .leading)

            lane(edits)

            AudioTimelineTrailingControls(workspace: workspace)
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

/// Leading audio controls (Mute / Remove Track) shared by `AudioTimeline` and `WorkspaceTray`.
struct AudioTimelineLeadingControls: View {
    @ObservedObject var workspace: Workspace
    var compact = false

    var body: some View {
        let edits = workspace.grade.audio
        HStack(spacing: 6) {
            if compact {
                AudioCompactIconButton(
                    title: edits.muted ? "Unmute Audio" : "Mute Audio",
                    systemImage: edits.muted || edits.removed ? "speaker.slash" : "speaker.wave.2",
                    detail: ""
                ) {
                    workspace.grade.audio.muted.toggle()
                }
                .disabled(workspace.audioChannelCount == 0 || edits.removed)
                AudioCompactIconButton(
                    title: edits.removed ? "Restore Audio Track" : "Remove Audio Track",
                    systemImage: edits.removed ? "arrow.uturn.backward" : "trash",
                    detail: "Remove audio from preview and export. The source is preserved."
                ) {
                    workspace.grade.audio.removed.toggle()
                }
                .disabled(workspace.audioChannelCount == 0)
            } else {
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
        }
    }
}

/// Trailing audio controls (`Mono`/`Audio` label + `Open Audio` button) shared by `AudioTimeline` and `WorkspaceTray`.
struct AudioTimelineTrailingControls: View {
    @ObservedObject var workspace: Workspace
    var compact = false

    var body: some View {
        HStack(spacing: 7) {
            Text(workspace.audioChannelCount == 1 ? "Mono" : "Audio")
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
            if compact {
                AudioCompactIconButton(
                    title: "Open Audio",
                    systemImage: "slider.horizontal.3",
                    detail: "Set loudness, equalizer, noise reduction and voice processing.",
                    shortcut: .audioTab,
                    action: workspace.openAudioTools
                )
            } else {
                LuttyIconButton(title: "Open Audio", systemImage: "slider.horizontal.3",
                                detail: "Set loudness, equalizer, noise reduction and voice processing.",
                                shortcut: .audioTab, action: workspace.openAudioTools)
            }
        }
    }
}

private struct AudioCompactIconButton: View {
    let title: String
    let systemImage: String
    let detail: String
    var shortcut: ShortcutAction? = nil
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(LuttyTheme.primary)
                .frame(width: 26, height: 24)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.42)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail, action: shortcut)
    }
}
