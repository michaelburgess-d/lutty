import Foundation
import SwiftUI

/// Background Jobs status-bar item (plan 58): opens the Background Jobs tray popover anchored above the status bar.
struct JobsStatusItem: View {
    @ObservedObject var jobs: BackgroundJobs
    var compact = false
    var open: (BackgroundJob.OpenTarget) -> Void
    /// Model downloads open Settings › Models.
    var openModels: () -> Void = {}
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var visible = false
    }

    var body: some View {
        let count = jobs.activeCount
        let failedCount = jobs.entries.count(where: { $0.state == .failed })
        let note: String = if compact {
            ""
        } else if count > 0 {
            "\(count) active"
        } else if failedCount > 0 {
            failedCount == 1 ? "1 failed" : "\(failedCount) failed"
        } else {
            ""
        }
        let symbolTint: Color? = if count > 0 || presentation.visible {
            LuttyTheme.accent
        } else if failedCount > 0 {
            .orange
        } else {
            nil
        }
        let noteTint: Color? = if count > 0 {
            LuttyTheme.accent
        } else if failedCount > 0 {
            .orange
        } else {
            nil
        }
        let detail: String = if count > 0 {
            "\(count) active · Click to view jobs."
        } else if failedCount > 0 {
            "\(failedCount) recent job\(failedCount == 1 ? "" : "s") failed · Click to view jobs."
        } else {
            "View active and recent background jobs."
        }
        StatusItem(id: "jobs", symbol: "list.bullet.clipboard", title: "Jobs", note: note,
                   active: true, symbolTint: symbolTint, noteTint: noteTint,
                   accessibilityTitle: "Background Jobs",
                   tooltip: "Background Jobs", detail: detail,
                   value: count > 0 ? "\(count) active" : (failedCount > 0 ? "\(failedCount) failed" : "No active jobs")) {
            OptionTooltips.dismissAll()
            presentation.visible.toggle()
        }
        .popover(isPresented: $presentation.visible, arrowEdge: .top) { tray }
        .onChange(of: presentation.visible) { _, visible in
            if visible {
                jobs.acknowledgeFailures()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BackgroundJobs.showJobsRequestedNotification)) { _ in
            OptionTooltips.dismissAll()
            presentation.visible = true
            jobs.acknowledgeFailures()
        }
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Background Jobs").font(.headline).accessibilityAddTraits(.isHeader)
            if jobs.entries.isEmpty {
                Text("No background jobs yet.").font(.callout).foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        let active = jobs.entries.filter { $0.state.isActive }
                        let recent = jobs.entries.filter { !$0.state.isActive }
                        rows(active, title: "Active")
                        rows(recent, title: "Recent")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 340)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(13)
        .frame(width: 322, alignment: .leading)
        .background(LuttyTheme.inspector)
    }

    @ViewBuilder
    private func rows(_ entries: [BackgroundJob], title: String) -> some View {
        if !entries.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                .accessibilityAddTraits(.isHeader)
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: entry.kind.symbol)
                            .foregroundStyle(entry.state == .failed ? Color.orange : LuttyTheme.secondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).font(.callout.weight(.medium)).lineLimit(1)
                                .help(entry.title)
                            Text(entry.state.rawValue + (entry.detail.map { " · \($0)" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(entry.state == .failed ? Color.orange : LuttyTheme.secondary)
                                .lineLimit(2)
                            if entry.state == .running {
                                if let fraction = entry.fraction {
                                    ProgressView(value: fraction).accessibilityLabel("Progress")
                                } else {
                                    ProgressView().controlSize(.small).accessibilityLabel("In progress")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if jobs.canCancel(entry) {
                            LuttyIconButton(title: entry.cancellationLabel, systemImage: "xmark", detail: entry.title) {
                                jobs.cancel(entry.id)
                            }
                                .accessibilityHint(entry.title)
                        } else if !entry.state.isActive {
                            LuttyIconButton(title: entry.kind.openTarget == nil ? "Open Settings › Models"
                                                : "Open \(entry.kind.rawValue)", systemImage: "arrow.up.right") {
                                presentation.visible = false
                                if let target = entry.kind.openTarget {
                                    open(target)
                                } else {
                                    openModels()
                                }
                            }
                        }
                    }
                }
                .padding(7)
                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }
}
