import SwiftUI

struct BackgroundJobsButton: View {
    @ObservedObject var jobs: BackgroundJobs
    var open: (BackgroundJob.OpenTarget) -> Void
    /// Model downloads open Settings › Models.
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var visible = false
    }

    var body: some View {
        let count = jobs.activeCount
        Button {
            OptionTooltips.dismissAll()
            presentation.visible.toggle()
        } label: {
            RailIcon(symbol: "list.bullet.clipboard", selected: presentation.visible || count > 0)
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text(count > 99 ? "99+" : count.formatted())
                            .font(.system(size: 9, weight: .semibold, design: .rounded))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 14, minHeight: 14)
                            .background(LuttyTheme.accent, in: Capsule())
                            .accessibilityHidden(true)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Background Jobs")
        .accessibilityValue(count == 0 ? "No active jobs" : "\(count) active")
        .optionTooltip("Background Jobs", detail: count == 0 ? "View recent jobs." : "\(count) active · Click to view jobs.",
                       placement: .left)
        .popover(isPresented: $presentation.visible, arrowEdge: .leading) { tray }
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
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 16)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.title).font(.callout.weight(.medium)).lineLimit(1)
                                .help(entry.title)
                            Text(entry.state.rawValue + (entry.detail.map { " · \($0)" } ?? ""))
                                .font(.caption)
                                .foregroundStyle(LuttyTheme.secondary)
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
                                    workspace.openModelSettings()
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
