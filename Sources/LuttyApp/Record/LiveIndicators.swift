import LuttyCore
import LuttyRecord
import SwiftUI

/// "Recording 03:12" and "On Air 12:04", for the top strip of every page and the Project Hub. Each opens a menu that
/// goes to its tab or ends it, so a stray click never drops a meeting. Shows nothing while nothing is live.
struct LiveIndicators: View {
    let workspace: Workspace
    /// Leaves out the words that a narrow strip has no room for.
    var compact = false
    /// Capture shows its own recording state, so only On Air is needed there.
    var showsRecording = true
    /// Space around the pills, which takes no room while nothing is live.
    var margin: CGFloat = 0

    @ObservedObject private var link = LiveRecordLink.shared

    var body: some View {
        if let record = link.record {
            LiveIndicatorPills(workspace: workspace, record: record, stream: record.stream, compact: compact,
                               showsRecording: showsRecording, margin: margin)
        }
    }
}

private struct LiveIndicatorPills: View {
    let workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var stream: StreamWorkspace
    let compact: Bool
    let showsRecording: Bool
    let margin: CGFloat

    var body: some View {
        let indicators = record.liveState.indicators.filter { showsRecording || $0.kind != .recording }
        if !indicators.isEmpty {
            HStack(spacing: 6) {
                ForEach(indicators) { pill($0) }
            }
            .fixedSize()
            .padding(margin)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.live.indicators")
        }
    }

    private func pill(_ indicator: LiveState.Indicator) -> some View {
        let isOnAir = indicator.kind == .onAir
        let tab: ShortcutAction = isOnAir ? .recordStreamTab : .recordCaptureTab
        // Stream shows a take too, for a Live Stream project, which has no Capture.
        let canOpenTab = workspace.hasActiveProject && workspace.tabShortcutBlockedReason(for: tab) == nil
        let place = isOnAir ? "Stream" : "Capture"
        return Menu {
            if canOpenTab {
                Button("Show \(place)", systemImage: isOnAir ? "dot.radiowaves.left.and.right" : "record.circle") {
                    record.section = isOnAir ? .stream : .capture
                    if workspace.page != .record { workspace.page = .record }
                }
            }
            if let stopTitle = indicator.stopTitle {
                if canOpenTab { Divider() }
                Button(stopTitle, systemImage: "stop.fill") { stop(indicator.kind) }
            }
        } label: {
            LuttyStatusPill(
                compact ? indicator.shortText : indicator.text,
                icon: indicator.isWarning
                    ? "exclamationmark.triangle.fill"
                    : (isOnAir ? "dot.radiowaves.left.and.right" : "record.circle.fill"),
                tint: indicator.isWarning ? LuttyTheme.warning : LuttyTheme.live,
                style: .capsule)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: 12)
        .accessibilityLabel(indicator.spoken)
        .accessibilityIdentifier(isOnAir ? "lutty.live.onAir" : "lutty.live.recording")
        .optionTooltip(
            indicator.spoken,
            detail: indicator.stopTitle.map { canOpenTab ? "Click to show \(place) or \($0.lowercased())."
                                                         : "Click to \($0.lowercased())." }
                ?? "Lutty is finishing this by itself.")
    }

    private func stop(_ kind: LiveState.Indicator.Kind) {
        switch kind {
        case .onAir:
            stream.goOffAir()
        case .recording:
            Task { await record.stopOrCancelRecordingForStream() }
        }
    }
}
