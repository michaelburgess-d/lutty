import AppKit
import LuttyCore
import SwiftUI

/// The floating controls shown while recording (plan 82): a small non-activating strip with the elapsed
/// time, Mark and Stop. Left out of every screen capture (`sharingType = .none`), so it never appears in
/// the recording and clicking it does not bring Lutty forward. Menu-bar status and controls are unified in
/// `MenuBarCompanion` (plan 118) so there is never a duplicate status item.
@MainActor
final class RecordControlStrip: NSObject {
    private weak var record: RecordWorkspace?
    private var panel: RecordControlPanel?
    private var hosting: NSHostingView<RecordControlStripView>?

    init(record: RecordWorkspace) {
        self.record = record
    }

    func show() {
        guard let record else { return }
        if panel == nil {
            let hosting = NSHostingView(rootView: RecordControlStripView(record: record))
            let size = hosting.fittingSize
            let panel = RecordControlPanel(contentRect: NSRect(origin: .zero, size: size),
                                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
                                           defer: false)
            panel.contentView = hosting
            panel.isFloatingPanel = true
            panel.level = .floating
            panel.hidesOnDeactivate = false
            panel.isMovableByWindowBackground = true
            panel.backgroundColor = .clear
            panel.isOpaque = false
            panel.hasShadow = true
            panel.becomesKeyOnlyIfNeeded = true
            panel.sharingType = .none
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.setAccessibilityLabel("Recording controls")
            if let screen = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: screen.midX - size.width / 2, y: screen.maxY - size.height - 12))
            }
            self.panel = panel
            self.hosting = hosting
        }
        panel?.orderFrontRegardless()
        refresh()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
        MenuBarCompanion.shared.refreshFromRecord()
    }

    /// Re-fits the floating strip to its content and keeps `MenuBarCompanion` in sync.
    func refresh() {
        // SwiftUI applies the model's change on the next pass, so measure after it.
        Task { @MainActor [weak self] in self?.fitPanel() }
        MenuBarCompanion.shared.refreshFromRecord()
    }

    /// Resizes the strip to fit a fault or the mark count, keeping its top centre where it is.
    private func fitPanel() {
        guard let panel, let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let frame = panel.frame
        guard size.width > 0, size.height > 0,
              abs(size.width - frame.width) >= 0.5 || abs(size.height - frame.height) >= 0.5 else { return }
        var fitted = NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height,
                            width: size.width, height: size.height)
        // Keep the strip on its screen when it grows.
        if let visible = (panel.screen ?? NSScreen.main)?.visibleFrame {
            fitted.origin.x = min(max(fitted.minX, visible.minX), max(visible.minX, visible.maxX - fitted.width))
            fitted.origin.y = min(max(fitted.minY, visible.minY), max(visible.minY, visible.maxY - fitted.height))
        }
        panel.setFrame(fitted, display: true)
    }
}

/// The strip's panel. It can become key without activating Lutty, so VoiceOver and Full Keyboard Access can reach
/// its buttons. Clicking a button does not make it key (`becomesKeyOnlyIfNeeded`), so the app being presented keeps
/// the keyboard; it never becomes main.
final class RecordControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The floating strip's content: what is live, then Mark and Stop. A lost source or a muted microphone gets a line of
/// its own in words, because this is what people look at while they talk.
struct RecordControlStripView: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        let live = record.liveState
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.panelCornerRadius)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "record.circle.fill")
                    .foregroundStyle(LuttyTheme.live)
                    .accessibilityHidden(true)
                RecordControlStripElapsedText(meters: record.meters)
                if live.isOnAir {
                    LuttyStatusPill("On Air", icon: "dot.radiowaves.left.and.right", tint: LuttyTheme.live, style: .capsule)
                        .optionTooltip("On Air", detail: "You are on air too. Stop ends the recording only.")
                }
                if record.cueCount > 0 {
                    let badge = record.lastCueFeedback.map { "\($0) (\(record.cueCount))" }
                        ?? "\(record.cueCount) \(record.cueCount == 1 ? "cue" : "cues")"
                    Text(badge)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                } else if !record.marks.isEmpty {
                    Text("\(record.marks.count) \(record.marks.count == 1 ? "mark" : "marks")")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Button {
                    record.addMark()
                } label: {
                    Label("Mark", systemImage: "bookmark")
                }
                .optionTooltip("Mark", detail: "Mark this moment, so you can find it when you edit.")
                .accessibilityLabel("Mark")
                Button {
                    Task { await record.stopRecording() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "stop.fill").foregroundStyle(LuttyTheme.live)
                        Text("Stop")
                    }
                }
                .optionTooltip("Stop Recording", detail: live.isOnAir
                    ? "Save the take’s files. You stay on air."
                    : "Save the take’s files.", action: .startRecording)
                .accessibilityLabel("Stop recording")
                .disabled(record.phase != .recording)
            }
            if let fault = record.openFault {
                strip(symbol: "exclamationmark.triangle.fill", tint: LuttyTheme.error, text: fault.message) {
                    Button("Keep Recording") { record.keepRecordingDespiteFaults() }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .optionTooltip("Keep Recording", detail: "Carry on with the sources that are left.")
                }
            }
            if record.isRecording, let notice = live.mutedRecordingNotice {
                strip(symbol: "mic.slash.fill", tint: LuttyTheme.warning,
                      text: record.isSpeakingWhileMuted ? "You’re muted. \(notice)" : notice) {
                    Button("Unmute") { record.setMicrophoneMuted(false) }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .optionTooltip("Unmute", detail: "Record your voice again.", action: .toggleRecordMicrophoneMute)
                }
            }
        }
        .buttonStyle(LuttyButtonStyle())
        .foregroundStyle(LuttyTheme.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LuttyTheme.inspector, in: shape)
        .overlay { shape.strokeBorder(LuttyTheme.divider) }
        .padding(6)
        .fixedSize()
        .preferredColorScheme(.dark)
    }

    private func strip<Action: View>(symbol: String, tint: Color, text: String,
                                     @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(text)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 280, alignment: .leading)
            action()
        }
        .accessibilityElement(children: .contain)
    }
}

/// Isolated 1 Hz elapsed readout inside the floating recording control strip.
private struct RecordControlStripElapsedText: View {
    let meters: RecordMeterStore

    var body: some View {
        let text = RecordWorkspace.timeText(meters.elapsed)
        Text(text)
            .font(LuttyTheme.bodyFont.monospacedDigit().weight(.semibold))
            .accessibilityLabel("Elapsed")
            .accessibilityValue(text)
    }
}
