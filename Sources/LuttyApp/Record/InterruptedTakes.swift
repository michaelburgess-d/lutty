import AppKit
import LuttyRecord
import SwiftUI

/// Recordings that a crash or power cut interrupted, looked for once at launch so they are easy to find before Record
/// is ever opened. `RecordWorkspace` takes over once it exists.
@MainActor
final class InterruptedTakes: ObservableObject {
    static let shared = InterruptedTakes()

    @Published private(set) var takes: [RecordUnfinishedTake] = []
    private var hasScanned = false

    private init() {}

    func scanAtLaunch() {
        guard !hasScanned else { return }
        hasScanned = true
        Task { [weak self] in
            let found = await RecordWorkspace.unfinishedTakesInSavedFolder()
            self?.takes = found
        }
    }

    /// The notice to show while Record hasn't been opened. Recovering opens Record's workspace, but no camera.
    func notice(workspace: Workspace) -> RecordNotice? {
        guard let latest = takes.max(by: { ($0.startedAt ?? .distantPast) < ($1.startedAt ?? .distantPast) }) else {
            return nil
        }
        return RecordNotice(
            id: "unfinished", severity: .warning, title: UnfinishedTakeText.title(count: takes.count),
            message: UnfinishedTakeText.message(name: latest.name, takeNumber: latest.takeNumber, count: takes.count),
            symbol: "clock.arrow.circlepath",
            actions: [
                .init(title: "Recover", isProminent: true) { [weak self] in
                    workspace.record.recoverUnfinishedTake(latest)
                    self?.takes = []
                },
                .init(title: "Show in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([latest.takeDirectory])
                },
                .init(title: "Not Now") { [weak self] in self?.takes = [] },
            ])
    }
}

/// The interrupted-recordings notice above the Project Hub. Shows nothing when there is nothing to recover.
struct InterruptedTakesBanner: View {
    let workspace: Workspace
    @ObservedObject private var link = LiveRecordLink.shared
    @ObservedObject private var interrupted = InterruptedTakes.shared

    var body: some View {
        if let record = link.record {
            LoadedInterruptedTakes(record: record)
        } else if let notice = interrupted.notice(workspace: workspace) {
            RecordNoticeBanner(notice: notice)
                .modifier(HubNoticeFrame())
        }
    }
}

private struct LoadedInterruptedTakes: View {
    @ObservedObject var record: RecordWorkspace

    var body: some View {
        let notices = record.recoveryNotices(showRecord: { MenuBarCompanion.shared.showRecordInLutty(then: $0) })
        if !notices.isEmpty {
            RecordNoticeList(notices: notices)
                .modifier(HubNoticeFrame())
        }
    }
}

private struct HubNoticeFrame: ViewModifier {
    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 640)
            .padding(.horizontal, 20)
            .padding(.top, 12)
            .frame(maxWidth: .infinity)
    }
}
