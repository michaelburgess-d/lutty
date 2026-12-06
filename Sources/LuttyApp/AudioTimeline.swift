import LuttyCore
import SwiftUI

struct AudioTimeline: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let edits = workspace.grade.audio
        let hasCuts = workspace.timelineSegments.count > 1
        HStack(spacing: 8) {
            AudioTimelineLeadingControls(workspace: workspace)
                .frame(width: TimelineLaneLayout.leadingWidth(hasCuts: hasCuts), alignment: .leading)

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
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.canvas.opacity(0.75))
                if let waveform = workspace.audioWaveform, !edits.removed {
                    VStack(spacing: 1) {
                        AudioWaveformLane(samples: waveform.left, name: waveform.channelCount == 1 ? "M" : "L",
                                          muted: edits.muted || edits.leftMuted)
                        if waveform.channelCount > 1 {
                            AudioWaveformLane(samples: waveform.right, name: "R", muted: edits.muted || edits.rightMuted)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        AudioSourceWaveformTag()
                            .padding(.top, 2)
                            .padding(.trailing, 4)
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
            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { event in
                    if !workspace.scrubbing { workspace.beginScrubbing() }
                    workspace.scrub(to: time(at: event.location.x, width: proxy.size.width))
                }
                .onEnded { event in
                    workspace.endScrubbing(at: time(at: event.location.x, width: proxy.size.width))
                })
            .contextMenu {
                AudioLaneContextMenuItems(workspace: workspace)
            }
        }
        .padding(.vertical, 4)
        .accessibilityLabel("Audio waveform")
        .accessibilityHint("Source waveform: the original recording, before Gain, Normalise and Cleanup.")
        .help("Click or drag to scrub the edited timeline. Right-click for audio track options.")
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
                    // UX-076: log-scaled -48 dB floor so speech and quiet dialogue read clearly.
                    let level = CGFloat(AudioVisualizerCanvas.display(sample))
                    guard level > 0 else { continue }
                    let x = (CGFloat(index) + 0.5) * scale
                    let halfHeight = level * max(1, center - 1)
                    path.move(to: CGPoint(x: x, y: center - halfHeight))
                    path.addLine(to: CGPoint(x: x, y: center + halfHeight))
                }
            }
            context.stroke(peaks, with: .color(muted ? .secondary.opacity(0.5) : .mint.opacity(0.8)),
                           lineWidth: max(1, scale * 0.67))
        }
        .overlay(alignment: .leading) {
            Text(name)
                .font(LuttyTheme.captionFont.weight(.semibold).monospaced())
                .padding(3)
                .background(LuttyTheme.canvas.opacity(0.82), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                .padding(.leading, 4)
        }
    }
}

/// Subtle caption tag explaining that the tray waveform shows the original source recording (`UX-076`).
struct AudioSourceWaveformTag: View {
    var body: some View {
        Text("Source")
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(LuttyTheme.canvas.opacity(0.75), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .help("Source waveform: the original recording, before Gain, Normalise and Cleanup.")
            .accessibilityLabel("Source waveform")
            .accessibilityHint("Shows the original recording, before Gain, Normalise and Cleanup.")
    }
}

/// Right-click context menu for the Audio lane (`UX-075`): hosts `Remove Audio Track` out of the prime tray bar.
struct AudioLaneContextMenuItems: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let edits = workspace.grade.audio
        let hasAudio = workspace.audioChannelCount > 0
        Button(edits.muted ? "Unmute Audio" : "Mute Audio") {
            var next = workspace.grade
            next.audio.muted.toggle()
            workspace.edit(next.audio.muted ? "Mute Audio" : "Unmute Audio", scope: .audio, grade: next)
        }
        .disabled(!hasAudio || edits.removed)
        Divider()
        Button(
            edits.removed ? "Restore Audio Track" : "Remove Audio Track",
            role: edits.removed ? nil : .destructive
        ) {
            var next = workspace.grade
            next.audio.removed.toggle()
            workspace.edit(next.audio.removed ? "Remove Audio Track" : "Restore Audio Track", scope: .audio, grade: next)
        }
        .disabled(!hasAudio)
        .help("Exports without an audio track. ⌘Z restores it.")
        Divider()
        Button("Open Audio…", action: workspace.openAudioTools)
    }
}

/// File-scope hover state for the compact audio rail button (avoids `@State` under CLT).
@MainActor
private final class AudioRailHoverState: ObservableObject {
    @Published var isHovered = false
}

/// Leading audio controls shared by `AudioTimeline` and `WorkspaceTray` (`UX-075`, `UX-089`).
///
/// Sized for the narrow vertical LHS icon rail (`~54 pt`):
/// - When the clip has no audio track, renders a quiet dimmed speaker-slash icon (the `"No audio track"` text
///   is already shown inside the empty audio lane, so no wide LHS label steals timeline width).
/// - Otherwise renders one stable-size three-state **Mute Audio** icon button (plain speaker, speaker + accent
///   dot when audio processing or channel mutes are active, slashed speaker when muted/removed).
struct AudioTimelineLeadingControls: View {
    @ObservedObject var workspace: Workspace
    var compact = false
    @StateObject private var hover = AudioRailHoverState()

    init(workspace: Workspace, compact: Bool = false) {
        self.workspace = workspace
        self.compact = compact
    }

    private var hasAudioProcessing: Bool {
        let edits = workspace.grade.audio
        return edits.leftMuted || edits.rightMuted || edits.normalizeLoudness
            || abs(edits.gainDB) > 0.05 || edits.hasCleanupAdjustments || edits.hasEQAdjustments
    }

    var body: some View {
        let edits = workspace.grade.audio
        if workspace.audioChannelCount == 0 {
            Image(systemName: "speaker.slash")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(LuttyTheme.secondary.opacity(0.45))
                .frame(width: 28, height: 24)
                .accessibilityLabel("No audio track")
                .optionTooltip("No Audio Track", detail: "This clip has no audio track.")
        } else {
            let isSilent = edits.muted || edits.removed || (edits.leftMuted && edits.rightMuted)
            let showEditedDot = !isSilent && hasAudioProcessing
            let title = edits.removed ? "Restore Audio Track" : (isSilent ? "Unmute Audio" : "Mute Audio")
            let detail = edits.removed
                ? "Audio track is removed from preview and export. Click to restore it."
                : (isSilent
                    ? "Unmutes this clip's audio in preview and export."
                    : (showEditedDot
                        ? "Mutes this clip's audio in preview and export. Audio edits are active."
                        : "Mutes this clip's audio in preview and export."))
            Button {
                var next = workspace.grade
                if next.audio.removed {
                    next.audio.removed = false
                    workspace.edit("Restore Audio Track", scope: .audio, grade: next)
                } else if next.audio.muted {
                    next.audio.muted = false
                    workspace.edit("Unmute Audio", scope: .audio, grade: next)
                } else if next.audio.leftMuted && next.audio.rightMuted {
                    next.audio.leftMuted = false
                    next.audio.rightMuted = false
                    workspace.edit("Unmute Audio", scope: .audio, grade: next)
                } else {
                    next.audio.muted = true
                    workspace.edit("Mute Audio", scope: .audio, grade: next)
                }
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: isSilent ? "speaker.slash" : "speaker.wave.2")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(isSilent ? LuttyTheme.secondary : LuttyTheme.primary)
                    if showEditedDot {
                        Circle()
                            .fill(LuttyTheme.accent)
                            .frame(width: 5, height: 5)
                            .offset(x: 3, y: -2)
                    }
                }
                .frame(width: 28, height: 24)
                .background {
                    if hover.isHovered {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(LuttyTheme.raised.opacity(0.85))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover.isHovered = $0 }
            .accessibilityLabel(title)
            .accessibilityValue(isSilent ? "Muted" : (showEditedDot ? "Active with edits" : "Active"))
            .optionTooltip(title, detail: detail)
        }
    }
}

/// Trailing audio controls (`Open Audio` button, stable standard size) shared by `AudioTimeline` and `WorkspaceTray`
/// (`UX-075`, `UX-089`).
struct AudioTimelineTrailingControls: View {
    @ObservedObject var workspace: Workspace
    var compact = false

    var body: some View {
        HStack(spacing: 6) {
            LuttyIconButton(
                title: "Open Audio",
                systemImage: "slider.horizontal.3",
                detail: "Set loudness, equaliser, noise reduction and voice processing.",
                shortcut: .audioTab,
                action: workspace.openAudioTools
            )
        }
    }
}
