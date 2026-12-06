import AppKit
import LuttyCore
import SwiftUI

/// The controls shown while recording (plan 82): a small floating strip and a menu-bar item, both with the elapsed
/// time, Mark and Stop. The strip is a non-activating panel left out of every screen capture (`sharingType = .none`),
/// so it never appears in the recording and clicking it does not bring Lutty forward. Neither needs a permission.
@MainActor
final class RecordControlStrip: NSObject {
    private weak var record: RecordWorkspace?
    private var panel: RecordControlPanel?
    private var hosting: NSHostingView<RecordControlStripView>?
    private var statusItem: NSStatusItem?
    private var headerItem: NSMenuItem?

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
        if statusItem == nil { makeStatusItem() }
        refresh()
    }

    func hide() {
        panel?.orderOut(nil)
        panel = nil
        hosting = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        headerItem = nil
    }

    /// Updates the menu-bar item's time and fault mark, and re-fits the strip to its content. The strip's content
    /// follows the model itself.
    func refresh() {
        // SwiftUI applies the model's change on the next pass, so measure after it.
        Task { @MainActor [weak self] in self?.fitPanel() }
        guard let record, let button = statusItem?.button else { return }
        let fault = !record.faults.isEmpty
        button.title = " " + record.elapsedText
        button.image = NSImage(systemSymbolName: fault ? "exclamationmark.triangle" : "record.circle",
                               accessibilityDescription: fault ? "Recording, with a problem" : "Recording")
        button.setAccessibilityLabel("Lutty recording, \(record.elapsedText)" + (fault ? ", with a problem" : ""))
        headerItem?.title = fault ? "Recording \(record.elapsedText) — \(record.faults.last?.message ?? "")"
            : "Recording \(record.elapsedText)"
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

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let menu = NSMenu()
        let header = NSMenuItem(title: "Recording", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        let mark = NSMenuItem(title: "Mark", action: #selector(markPressed(_:)), keyEquivalent: "")
        mark.target = self
        menu.addItem(mark)
        let stop = NSMenuItem(title: "Stop Recording", action: #selector(stopPressed(_:)), keyEquivalent: "")
        stop.target = self
        menu.addItem(stop)
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Show Lutty", action: #selector(showLutty(_:)), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        item.menu = menu
        headerItem = header
        statusItem = item
    }

    @objc private func markPressed(_ sender: Any?) { record?.addMark() }

    @objc private func stopPressed(_ sender: Any?) {
        Task { @MainActor [weak self] in await self?.record?.stopRecording() }
    }

    @objc private func showLutty(_ sender: Any?) {
        NSApp.activate()
        NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
    }
}

/// The strip's panel. It can become key without activating Lutty, so VoiceOver and Full Keyboard Access can reach
/// its buttons. Clicking a button does not make it key (`becomesKeyOnlyIfNeeded`), so the app being presented keeps
/// the keyboard; it never becomes main.
final class RecordControlPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// The floating strip's content: a red dot and the elapsed time, the latest fault, Mark and Stop.
struct RecordControlStripView: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "record.circle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            RecordControlStripElapsedText(meters: record.meters)
            if let fault = record.faults.last {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.yellow)
                    .help(fault.message)
                    .accessibilityLabel(fault.message)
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
            .help("Mark this moment in the take.")
            .accessibilityLabel("Mark")
            Button(role: .destructive) {
                Task { await record.stopRecording() }
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
            .help("Stop recording and finish the take’s files.")
            .accessibilityLabel("Stop recording")
            .disabled(record.phase != .recording)
        }
        .buttonStyle(LuttyButtonStyle())
        .foregroundStyle(LuttyTheme.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LuttyTheme.inspector, in: Capsule())
        .overlay { Capsule().strokeBorder(LuttyTheme.divider) }
        .padding(6)
        .fixedSize()
        .preferredColorScheme(.dark)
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
