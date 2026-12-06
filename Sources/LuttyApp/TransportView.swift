import LuttyCore
import SwiftUI

/// The clip's Playback group (`UX-025`, `UX-027`): Play/Pause, coarse progress/scrubber, single clickable
/// timecode, and **Preview Speed**. Sits at the leading end of the transport row in `WorkspaceTray`,
/// separated from the Preview (view-only) and Act-on-file groups by consequence.
struct TransportView: View {
    @ObservedObject var workspace: Workspace
    /// Compact tier (`UX-025`): drops total duration from timecode and collapses Preview Speed to a menu.
    var compact = false
    /// When timeline lanes are visible (`UX-027`), demotes the transport bar to a thin progress bar with
    /// coarse click-to-seek (no competing circular thumb). Hiding lanes restores full scrubber styling.
    var lanesShown = false
    /// Minimum width for the progress/scrub bar.
    var minimumScrubWidth: CGFloat? = nil

    static let playWidth: CGFloat = LuttyTheme.playButtonSize.width

    var body: some View {
        let isEditedDuration = workspace.sourceDuration > 0 && abs(workspace.duration - workspace.sourceDuration) > 0.05
        let timeLabel: String = if compact {
            timecode(workspace.playhead)
        } else if isEditedDuration {
            "\(timecode(workspace.playhead)) / \(timecode(workspace.duration)) edited"
        } else {
            "\(timecode(workspace.playhead)) / \(timecode(workspace.duration))"
        }
        let timeTooltip: String = {
            var parts: [String] = []
            if workspace.multiPreviewEffective, let currentName = workspace.selection?.lastPathComponent {
                parts.append("Times are for \(currentName); Play plays the page.")
            }
            if isEditedDuration {
                parts.append("\(timecode(workspace.sourceDuration)) source.")
            }
            parts.append("Click to return to start (Home).")
            return parts.joined(separator: " ")
        }()
        let scrubMin = minimumScrubWidth ?? (compact ? 44 : TimelineControl.comfortableWidth)

        HStack(spacing: 6) {
            TrayIconButton(title: workspace.playing ? "Pause" : "Play",
                           systemImage: workspace.playing ? "pause.fill" : "play.fill",
                           detail: workspace.playing ? "Pause playback." : "Play the current clip.",
                           shortcut: .playPause,
                           size: LuttyTheme.playButtonSize,
                           action: workspace.togglePlayback)
                .tutorialTarget(.play)

            TimelineControl(
                workspace: workspace,
                minimumWidth: scrubMin,
                isDemoted: lanesShown
            )
            .tutorialTarget(.scrub)

            Button {
                workspace.scrub(to: 0, precise: true)
            } label: {
                Text(timeLabel)
                    .font(LuttyTheme.captionFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .frame(minHeight: TrayIconButton.rowSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Playhead \(timecode(workspace.playhead)) of \(timecode(workspace.duration))")
            .accessibilityHint("Click to return to start.")
            .optionTooltip("Timecode", detail: timeTooltip)

            if compact {
                SpeedMenu(speed: $workspace.speed)
            } else {
                Divider().frame(height: 16)
                SpeedControl(speed: $workspace.speed)
                    .frame(height: TrayIconButton.rowSize.height)
            }
        }
        .padding(.leading, 8)
        .padding(.trailing, compact ? 2 : 6)
        .frame(height: PreviewLayout.transportHeight)
    }

    private func timecode(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds.isFinite ? seconds : 0) * 10).rounded(.down))
        return "\(tenths / 600):" + String(format: "%02d.%d", tenths / 10 % 60, tenths % 10)
    }
}

/// Transport progress / scrub bar (`UX-027`).
/// When timeline lanes are visible (`isDemoted == true`), renders as a clean thin progress bar with
/// coarse click-to-seek (no competing thumb). When lanes are hidden, restores the circular scrubber thumb.
struct TimelineControl: View {
    @ObservedObject var workspace: Workspace
    var minimumWidth: CGFloat = 65
    var isDemoted: Bool = false
    /// The width the scrub bar asks for when the row chooses how much else to show (`WorkspaceTray`'s
    /// `ViewThatFits`): the row drops detail before the bar gets shorter than this (`UX-025`).
    static let comfortableWidth: CGFloat = 120

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 8)
            let time = workspace.duration > 0 ? workspace.playhead / workspace.duration : 0
            let position = width * min(1, max(0, time))
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.primary.opacity(0.16))
                    .frame(width: width, height: 3)
                Capsule().fill(LuttyTheme.accent)
                    .frame(width: position, height: 3)
                if !isDemoted {
                    Circle().fill(workspace.scrubbing ? LuttyTheme.accent : LuttyTheme.primary)
                        .frame(width: 7, height: 7)
                        .offset(x: position - 3.5)
                }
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
        .accessibilityLabel(isDemoted ? "Playback progress" : "Playhead")
        .accessibilityValue("\(workspace.playhead.formatted(.number.precision(.fractionLength(2)))) seconds")
        .accessibilityAdjustableAction { direction in
            let increment = max(0.1, workspace.duration / 100)
            let next = workspace.playhead + (direction == .increment ? increment : -increment)
            if direction == .increment || direction == .decrement { workspace.scrub(to: next, precise: true) }
        }
        .accessibilityAction(named: "Reset Playhead") {
            workspace.scrub(to: 0, precise: true)
        }
        .optionTooltip(
            isDemoted ? "Playback Progress" : "Playhead",
            detail: isDemoted
                ? "Shows playback position. Click to jump coarsely; use the timeline ruler below for precise scrubbing."
                : "Drag or click to scrub the current clip."
        )
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        min(1, max(0, (x - 4) / width)) * workspace.duration
    }
}

/// Preview Speed as a compact menu of the same rates for narrow transport widths (`UX-027`).
private struct SpeedMenu: View {
    @Binding var speed: Double

    static let tooltipDetail = "How fast the preview plays. Never exported; Shot Speed on the timeline changes the video."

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
            Divider()
            Button("Reset to 1×") { speed = 1 }
                .disabled(speed == 1)
        } label: {
            Text("\(speedText)×")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .monospacedDigit()
                .foregroundStyle(speed == 1 ? LuttyTheme.secondary : LuttyTheme.accent)
                .lineLimit(1)
                .padding(.horizontal, 4)
                .frame(minHeight: TrayIconButton.rowSize.height)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Preview Speed")
        .accessibilityValue("\(speedText) times")
        .optionTooltip("Preview Speed", detail: Self.tooltipDetail)
    }
}

/// Full-width **Preview Speed** dotted-stop control (`UX-027`): shows hovered/dragged rate under the pointer,
/// labels the readout `"1× preview"`, and resets to `1×` when the readout is clicked (removing the standalone reset icon).
private struct SpeedControl: View {
    @Binding var speed: Double
    private let rates = PlaybackRates.forward
    @StateObject private var interaction = SpeedInteractionState()

    @MainActor
    private final class SpeedInteractionState: ObservableObject {
        @Published var hoveredIndex: Int? = nil
        @Published var draggingIndex: Int? = nil
    }

    var body: some View {
        let speedText = speed.formatted(.number.precision(.fractionLength(0...2)))
        let trackWidth = 76.0
        let inset = 4.0
        let lineWidth = trackWidth - 2 * inset
        let step = lineWidth / Double(max(1, rates.count - 1))
        let selected = rates.firstIndex(of: speed)
        let activeStop = interaction.draggingIndex ?? interaction.hoveredIndex

        HStack(spacing: 5) {
            ZStack {
                Capsule().fill(LuttyTheme.primary.opacity(0.18))
                    .frame(width: lineWidth, height: 2)
                ForEach(rates.indices, id: \.self) { index in
                    let isSelected = index == selected
                    let isHovered = index == activeStop
                    Circle()
                        .fill(isSelected ? LuttyTheme.primary : (isHovered ? LuttyTheme.accent : LuttyTheme.secondary))
                        .frame(width: isSelected ? 8 : (isHovered ? 5.5 : 3), height: isSelected ? 8 : (isHovered ? 5.5 : 3))
                        .position(x: inset + Double(index) * step, y: 14)
                }
            }
            .frame(width: trackWidth, height: TrayIconButton.rowSize.height)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if let activeStop, rates.indices.contains(activeStop) {
                    let rate = rates[activeStop]
                    let rateText = rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
                    let x = inset + Double(activeStop) * step
                    Text(rateText)
                        .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                .strokeBorder(LuttyTheme.divider, lineWidth: 1)
                        }
                        .fixedSize()
                        .offset(x: max(0, min(trackWidth - 28, x - 14)), y: -16)
                        .allowsHitTesting(false)
                }
            }
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    let idx = Int(((location.x - inset) / step).rounded())
                    interaction.hoveredIndex = min(rates.count - 1, max(0, idx))
                case .ended:
                    interaction.hoveredIndex = nil
                }
            }
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let idx = min(rates.count - 1, max(0, Int(((value.location.x - inset) / step).rounded())))
                    interaction.draggingIndex = idx
                    let rate = rates[idx]
                    if speed != rate { speed = rate }
                }
                .onEnded { _ in
                    interaction.draggingIndex = nil
                })
            .contextMenu {
                Button("Reset Preview Speed to 1×") { speed = 1 }
                    .disabled(speed == 1)
            }

            Button {
                speed = 1
            } label: {
                Text("\(speedText)× preview")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(speed == 1 ? LuttyTheme.secondary : LuttyTheme.accent)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 2)
                    .frame(minHeight: TrayIconButton.rowSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Reset Preview Speed to 1×")
            .optionTooltip(
                "Preview Speed",
                detail: speed == 1
                    ? SpeedMenu.tooltipDetail
                    : "Click to reset Preview Speed to 1×. " + SpeedMenu.tooltipDetail
            )
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview Speed")
        .accessibilityValue("\(speedText) times preview")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: speed = PlaybackRates.forwardStep(from: speed, by: 1)
            case .decrement: speed = PlaybackRates.forwardStep(from: speed, by: -1)
            @unknown default: break
            }
        }
        .accessibilityAction(named: "Reset Preview Speed") {
            speed = 1
        }
        .optionTooltip("Preview Speed", detail: SpeedMenu.tooltipDetail)
    }
}
