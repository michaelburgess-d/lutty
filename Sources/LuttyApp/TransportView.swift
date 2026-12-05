import LuttyCore
import SwiftUI

/// The clip's transport: Play, the scrub bar, the time and the playback speed. It fills the row up to the frame
/// actions and the preview's controls at the right (`WorkspaceTray`).
struct TransportView: View {
    @ObservedObject var workspace: Workspace
    /// For a narrow column: the time shows the playhead alone and the speed becomes a menu, so the scrub bar and
    /// the preview's controls keep their room.
    var compact = false

    static let playWidth: CGFloat = LuttyTheme.playButtonSize.width

    var body: some View {
        HStack(spacing: 6) {
            TrayIconButton(title: workspace.playing ? "Pause" : "Play",
                           systemImage: workspace.playing ? "pause.fill" : "play.fill",
                           detail: workspace.playing ? "Pause playback." : "Play the current clip.",
                           shortcut: .playPause,
                           size: LuttyTheme.playButtonSize,
                           action: workspace.togglePlayback)
                .tutorialTarget(.play)
            if !compact && workspace.columnRegions.selectorCollapsed, let file = workspace.selection {
                MaxWidthLayout(maxWidth: 130) {
                    Text(file.lastPathComponent)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .layoutPriority(-1)
                .help(file.lastPathComponent)
            }
            TimelineControl(workspace: workspace, minimumWidth: compact ? 44 : 65)
                .tutorialTarget(.scrub)
                .sliderReset("Playhead", value: Binding(get: { workspace.playhead },
                    set: { workspace.scrub(to: $0, precise: true) }), to: 0)
            Text(compact ? timecode(workspace.playhead)
                 : "\(timecode(workspace.playhead)) / \(timecode(workspace.duration))")
                .font(.system(size: 11, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityLabel("Playhead \(timecode(workspace.playhead)) of \(timecode(workspace.duration))")
            if compact {
                SpeedMenu(speed: $workspace.speed)
            } else {
                Divider().frame(height: 16)
                SpeedControl(speed: $workspace.speed)
                    .sliderReset("Playback Speed", value: $workspace.speed, to: 1)
                    .frame(height: 27)
            }
            TransportMomentsMenu(workspace: workspace)
        }
        .padding(.leading, 8)
        .padding(.trailing, compact ? 2 : 8)
        .frame(height: PreviewLayout.transportHeight)
    }

    private func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}

/// Sizes a single child to its natural width up to `maxWidth` without greedily expanding short labels.
private struct MaxWidthLayout: Layout {
    let maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cap = proposal.width.map { min($0, maxWidth) } ?? maxWidth
        let size = subview.sizeThatFits(ProposedViewSize(width: cap, height: proposal.height))
        return CGSize(width: min(size.width, cap), height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let subview = subviews.first else { return }
        subview.place(
            at: CGPoint(x: bounds.minX, y: bounds.midY),
            anchor: .leading,
            proposal: ProposedViewSize(width: bounds.width, height: bounds.height)
        )
    }
}

private struct TimelineControl: View {
    @ObservedObject var workspace: Workspace
    var minimumWidth: CGFloat = 65
    /// The width the scrub bar asks for when the row chooses how much else to show (`WorkspaceTray`'s
    /// `ViewThatFits`): the row drops detail before the bar gets shorter than this.
    static let comfortableWidth: CGFloat = 120

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 8)
            let time = workspace.duration > 0 ? workspace.playhead / workspace.duration : 0
            let position = width * min(1, max(0, time))
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.16))
                    .frame(width: width, height: 3)
                Capsule().fill(Color.accentColor)
                    .frame(width: position, height: 3)
                Circle().fill(workspace.scrubbing ? Color.accentColor : .white)
                    .frame(width: 7, height: 7)
                    .offset(x: position - 3.5)
            }
            .padding(.leading, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    if !workspace.scrubbing { workspace.beginScrubbing() }
                    workspace.scrub(to: seconds(at: value.location.x, width: width))
                }
                .onEnded { value in
                    workspace.endScrubbing(at: seconds(at: value.location.x, width: width))
                })

        }
        .frame(minWidth: minimumWidth, idealWidth: max(minimumWidth, Self.comfortableWidth), maxWidth: .infinity)
        .frame(height: 25)
        .accessibilityLabel("Playhead")
        .accessibilityValue("\(workspace.playhead.formatted(.number.precision(.fractionLength(2)))) seconds")
        .accessibilityAdjustableAction { direction in
            let increment = max(0.1, workspace.duration / 100)
            let next = workspace.playhead + (direction == .increment ? increment : -increment)
            if direction == .increment || direction == .decrement { workspace.scrub(to: next, precise: true) }
        }
        .help("Drag or click to scrub")
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        min(1, max(0, (x - 4) / width)) * workspace.duration
    }
}

/// The playback speed as a menu of the same rates, for a narrow transport row.
private struct SpeedMenu: View {
    @Binding var speed: Double

    var body: some View {
        let speedText = speed.formatted(.number.precision(.fractionLength(0...2)))
        Menu {
            ForEach(PlaybackRates.forward, id: \.self) { rate in
                let title = rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
                Button {
                    speed = rate
                } label: {
                    if rate == speed { Label(title, systemImage: "checkmark") } else { Text(title) }
                }
            }
        } label: {
            Text("\(speedText)×")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Playback speed")
        .accessibilityValue("\(speedText) times")
        .help("Preview playback speed (not exported). Use the timeline Speed control to retime the clip.")
    }
}

private struct SpeedControl: View {
    @Binding var speed: Double
    private let rates = PlaybackRates.forward

    var body: some View {
        let speedText = speed.formatted(.number.precision(.fractionLength(0...2)))
        let trackWidth = 76.0
        let inset = 4.0
        let lineWidth = trackWidth - 2 * inset
        let step = lineWidth / Double(rates.count - 1)
        let selected = rates.firstIndex(of: speed)
        HStack(spacing: 6) {
            ZStack {
                Capsule().fill(.white.opacity(0.18))
                    .frame(width: lineWidth, height: 2)
                ForEach(rates.indices, id: \.self) { index in
                    Circle().fill(index == selected ? Color.white : Color.secondary)
                        .frame(width: index == selected ? 8 : 3, height: index == selected ? 8 : 3)
                        .position(x: inset + Double(index) * step, y: 13.5)
                }
            }
            .frame(width: trackWidth, height: 27)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let index = Int(((value.location.x - inset) / step).rounded())
                    let rate = rates[min(rates.count - 1, max(0, index))]
                    if speed != rate { speed = rate }
                })
            Text("\(speedText)×")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.9)
                .frame(width: 36, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Playback speed")
        .accessibilityValue("\(speedText) times")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: speed = PlaybackRates.forwardStep(from: speed, by: 1)
            case .decrement: speed = PlaybackRates.forwardStep(from: speed, by: -1)
            @unknown default: break
            }
        }
        .help("Preview playback speed (not exported). Use the timeline Speed control to retime the clip.")
    }
}
