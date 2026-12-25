import AppKit
import LuttyCore
import SwiftUI

/// Draws a control that depends on the playhead. Playback and scrubbing redraw only this, not the view around it.
struct PlayheadScope<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { content() }
}

/// The clip's Playback group (`UX-025`, `UX-027`): Play/Pause, a scrubber or Go to Start, the timecode, and
/// **Preview Speed**. Sits at the leading end of the transport row in `WorkspaceTray`,
/// separated from the Preview (view-only) and Act-on-file groups by consequence.
struct TransportView: View {
    @ObservedObject var workspace: Workspace
    /// Compact tier (`UX-025`): drops total duration from timecode and collapses Preview Speed to a menu.
    var compact = false
    /// While the timeline lanes show, their ruler scrubs, so the bar goes and Go to Start takes its place.
    var lanesShown = false
    /// Minimum width for the progress/scrub bar.
    var minimumScrubWidth: CGFloat? = nil

    static let playWidth: CGFloat = LuttyTheme.playButtonSize.width

    var body: some View {
        let _ = BodyCounts.note("TransportView")
        let isEditedDuration = workspace.sourceDuration > 0 && abs(workspace.duration - workspace.sourceDuration) > 0.05
        let durationLabel = timecode(workspace.duration)
        let timeTooltip: String = {
            var parts: [String] = []
            if workspace.multiPreviewEffective, let currentName = workspace.selection?.lastPathComponent {
                parts.append("Times are for \(currentName); Play plays the page.")
            }
            if isEditedDuration {
                parts.append("\(timecode(workspace.sourceDuration)) source.")
            }
            let startKey = LuttySettings.shared.shortcuts.bindings(for: .goToStart).first
            parts.append("Click to type a time to go to. "
                + (startKey.map { "\($0.display) goes to the start." } ?? "Control-click for more."))
            return parts.joined(separator: " ")
        }()
        let scrubMin = minimumScrubWidth ?? (compact ? 44 : TimelineControl.comfortableWidth)

        HStack(spacing: WorkspaceTray.sharedLeadingSpacing) {
            TrayIconButton(title: workspace.playing ? "Pause" : "Play",
                           systemImage: workspace.playing ? "pause.fill" : "play.fill",
                           detail: workspace.playing ? "Pause playback." : "Play the current clip.",
                           shortcut: .playPause,
                           size: LuttyTheme.playButtonSize,
                           action: workspace.togglePlayback)
                .frame(width: WorkspaceTray.sharedLeadingColumnWidth, alignment: .center)
                .tutorialTarget(.play)

            if lanesShown {
                TrayIconButton(title: "Go to Start",
                               systemImage: "backward.end.fill",
                               detail: "Move the playhead to the start of the clip.",
                               shortcut: .goToStart,
                               action: { workspace.scrub(to: 0, precise: true) })
                    .accessibilityIdentifier("lutty.transport.goToStart")
            } else {
                TimelineControl(workspace: workspace, minimumWidth: scrubMin)
                    .tutorialTarget(.scrub)
            }

            PlayheadScope {
                let playheadLabel = timecode(workspace.playhead)
                let timeLabel = compact ? playheadLabel
                    : "\(playheadLabel) / \(durationLabel)\(isEditedDuration ? " edited" : "")"
                Button {
                    workspace.openGoToTime()
                } label: {
                    // The font is monospaced, so the hidden text has the label's width. It changes only when the
                    // label's length does, so a playback tick does not measure the whole transport row again.
                    timeText(String(timeLabel.map { $0.isNumber ? "0" : $0 }))
                        .hidden()
                        .overlay { timeText(timeLabel) }
                        .padding(.horizontal, 3)
                        .frame(minHeight: TrayIconButton.rowSize.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playhead \(playheadLabel) of \(durationLabel)")
                .accessibilityHint("Opens Go to Time, where you can type a time or a frame.")
                .optionTooltip("Timecode", detail: timeTooltip)
                .contextMenu {
                    Button("Go to Start", systemImage: "backward.end") {
                        workspace.scrub(to: 0, precise: true)
                    }
                    Button("Go to Time…", systemImage: "clock.arrow.2.circlepath") {
                        workspace.openGoToTime()
                    }
                    .disabled(!workspace.isVideo || workspace.duration <= 0)
                    Button("Find Frames…", systemImage: "film.stack") {
                        workspace.openFrameFinder()
                    }
                    .disabled(!workspace.isVideo || workspace.duration <= 0)
                    Divider()
                    Button("Add Moment at Playhead", systemImage: "bookmark") {
                        workspace.addMoment(at: workspace.playhead)
                    }
                    .disabled(!workspace.canAddMoment)
                }
            }
            .popover(isPresented: $workspace.goToTimePresented, arrowEdge: .top) {
                GoToTimePopover(workspace: workspace)
            }
            .background {
                Color.clear
                    .popover(isPresented: $workspace.shotVolumePopoverPresented, arrowEdge: .top) {
                        ShotVolumePopover(workspace: workspace)
                    }
            }

            if workspace.isVideo, workspace.duration > 0 {
                TrayIconButton(title: workspace.frameFinderOpen ? "Close Find Frames" : "Find Frames",
                               systemImage: "film.stack",
                               detail: workspace.frameFinderOpen
                                   ? "Go back to what you were doing."
                                   : "Find still pictures in this video by what is said, by time or by moment, and export them.",
                               active: workspace.frameFinderOpen,
                               action: {
                                   if workspace.frameFinderOpen {
                                       workspace.closeFrameFinder()
                                   } else {
                                       workspace.openFrameFinder()
                                   }
                               })
                    .accessibilityIdentifier("lutty.transport.findFrames")
            }

            Spacer().frame(width: 4)
            SpeedMenu(speed: $workspace.speed)
        }
        .padding(.leading, WorkspaceTray.sharedLeadingInset)
        .padding(.trailing, compact ? 2 : 6)
        .frame(height: PreviewLayout.transportHeight)
    }

    private func timeText(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.captionFont.monospaced())
            .monospacedDigit()
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(1)
            .fixedSize()
    }

    private func timecode(_ seconds: Double) -> String {
        LuttyTimeFormat.tenths(seconds, rounding: .down)
    }
}

/// Spoken playhead position, applied outside the scrub bar so a tick does not rebuild the bar's other modifiers.
@MainActor
private struct PlayheadAccessibilityValue: ViewModifier {
    let workspace: Workspace

    func body(content: Content) -> some View {
        content
            .accessibilityValue("\(workspace.playhead.formatted(.number.precision(.fractionLength(2)))) seconds")
    }
}

/// The transport's scrub bar, shown while the timeline lanes are hidden.
struct TimelineControl: View {
    @ObservedObject var workspace: Workspace
    var minimumWidth: CGFloat = 65
    /// The width the scrub bar asks for when the row chooses how much else to show (`WorkspaceTray`'s
    /// `ViewThatFits`): the row drops detail before the bar gets shorter than this (`UX-025`).
    static let comfortableWidth: CGFloat = 120

    var body: some View {
        GeometryReader { geometry in
            let width = max(1, geometry.size.width - 4)
            let time = workspace.duration > 0 ? workspace.playhead / workspace.duration : 0
            let position = width * min(1, max(0, time))
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.primary.opacity(0.16))
                    .frame(width: width, height: 3)
                Capsule().fill(LuttyTheme.accent)
                    .frame(width: position, height: 3)
                    .shadow(color: LuttyTheme.isNeon ? LuttyTheme.accent.opacity(0.50) : .clear, radius: 5, y: 0)
                Circle().fill(workspace.scrubbing ? LuttyTheme.accent : LuttyTheme.primary)
                    .frame(width: 7, height: 7)
                    .offset(x: position - 3.5)
            }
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
        .modifier(PlayheadAccessibilityValue(workspace: workspace))
        .accessibilityAdjustableAction { direction in
            let increment = max(0.1, workspace.duration / 100)
            let next = workspace.playhead + (direction == .increment ? increment : -increment)
            if direction == .increment || direction == .decrement { workspace.scrub(to: next, precise: true) }
        }
        .accessibilityAction(named: "Reset Playhead") {
            workspace.scrub(to: 0, precise: true)
        }
        .optionTooltip("Playhead", detail: "Drag or click to scrub the current clip.")
    }

    private func seconds(at x: CGFloat, width: CGFloat) -> Double {
        min(1, max(0, x / width)) * workspace.duration
    }
}

/// Labelled **Preview Speed** menu (`1× ▾`) used at all transport widths (`A1-11`), replacing the dotted speed
/// rail so Play/Pause, scrubber, and timecode breathe cleanly.
private struct SpeedMenu: View {
    @Binding var speed: Double

    static let tooltipDetail = "How fast the preview plays. Never exported; Shot Speed on the timeline changes the video."

    var body: some View {
        let speedText = speed.formatted(.number.precision(.fractionLength(0...2)))
        let isCustom = speed != 1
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
                .disabled(!isCustom)
        } label: {
            HStack(spacing: 3) {
                Text("\(speedText)×")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(isCustom ? LuttyTheme.accent : LuttyTheme.secondary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.microFont.weight(.semibold))
                    .foregroundStyle(isCustom ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .frame(minHeight: TrayIconButton.rowSize.height)
            .background {
                if isCustom {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.surface)
                }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
        .fixedSize()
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
        .optionTooltip("Preview Speed", detail: Self.tooltipDetail, action: .slower, also: .faster)
    }
}
