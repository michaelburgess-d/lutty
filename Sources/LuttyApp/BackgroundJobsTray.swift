import Foundation
import LuttyCore
import SwiftUI

/// Background Jobs status-bar item (plan 58 `UX-208`, `UX-285`): opens the Background Jobs tray popover
/// anchored above the status bar with unified `name · scope · progress · actions` rows, plain-language
/// pause reasons, grouped `Run All Now`, `Cancel All`, and typed `SourceDestination` routing.
struct JobsStatusItem: View {
    @ObservedObject var jobs: BackgroundJobs
    var compact = false
    /// Legacy tab fallback retained until `WorkspaceView` switches to `openSource`.
    var open: (BackgroundJob.OpenTarget) -> Void = { _ in }
    /// Unified Settings › On-Device Models handler (`ShortcutAction.openModels`, `UX-284`).
    var openModels: (() -> Void)? = nil
    /// Preferred typed destination router (`UX-285`): opens exact owning tab, section, and optional file.
    var openSource: ((BackgroundJob.SourceDestination) -> Void)? = nil
    @StateObject private var presentation = Presentation()

    @MainActor private final class Presentation: ObservableObject {
        @Published var visible = false
        @Published var recentExpanded = false
        @Published var expandedPausedReasons: Set<AnalysisScheduler.PauseReason> = []
    }

    static func badgeNote(
        activeCount: Int,
        pausedCount: Int,
        failedCount: Int,
        compact: Bool
    ) -> String {
        if activeCount > 0 && pausedCount > 0 {
            return compact ? "\(activeCount)·\(pausedCount)" : "\(activeCount) · \(pausedCount) paused"
        }
        if activeCount > 0 {
            return "\(activeCount)"
        }
        if pausedCount > 0 {
            return compact ? "\(pausedCount)p" : "\(pausedCount) paused"
        }
        if failedCount > 0 {
            return compact ? "" : (failedCount == 1 ? "1 failed" : "\(failedCount) failed")
        }
        return ""
    }

    var body: some View {
        let activeCount = jobs.activeCount
        let pausedCount = jobs.pausedCount
        let failedCount = jobs.failedCount
        let note = Self.badgeNote(
            activeCount: activeCount,
            pausedCount: pausedCount,
            failedCount: failedCount,
            compact: compact
        )
        let symbolTint: Color? = if activeCount > 0 || presentation.visible {
            LuttyTheme.accent
        } else if failedCount > 0 {
            LuttyTheme.error
        } else if pausedCount > 0 {
            LuttyTheme.warning
        } else {
            nil
        }
        let noteTint: Color? = if activeCount > 0 {
            LuttyTheme.accent
        } else if failedCount > 0 {
            LuttyTheme.error
        } else if pausedCount > 0 {
            LuttyTheme.secondary
        } else {
            nil
        }
        let detail: String = if activeCount > 0 && pausedCount > 0 {
            "\(activeCount) active · \(pausedCount) paused · Click to view jobs."
        } else if activeCount > 0 {
            "\(activeCount) active · Click to view jobs."
        } else if pausedCount > 0 {
            "\(pausedCount) paused · Click to view jobs."
        } else if failedCount > 0 {
            "\(failedCount) recent job\(failedCount == 1 ? "" : "s") failed · Click to view jobs."
        } else {
            "View active and recent background jobs."
        }
        let accessibilityValue: String = if activeCount > 0 && pausedCount > 0 {
            "\(activeCount) active, \(pausedCount) paused"
        } else if activeCount > 0 {
            "\(activeCount) active"
        } else if pausedCount > 0 {
            "\(pausedCount) paused"
        } else if failedCount > 0 {
            "\(failedCount) failed"
        } else {
            "No active jobs"
        }
        StatusItem(
            id: "jobs",
            symbol: "list.bullet.clipboard",
            title: "Jobs",
            note: note,
            active: true,
            symbolTint: symbolTint,
            noteTint: noteTint,
            accessibilityTitle: "Background Jobs",
            tooltip: "Background Jobs",
            detail: detail,
            value: accessibilityValue
        ) {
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

    private func routeToSource(_ destination: BackgroundJob.SourceDestination) {
        presentation.visible = false
        if case .models = destination, let openModels {
            openModels()
        } else if let openSource {
            openSource(destination)
        } else if let legacyTarget = destination.openTarget {
            open(legacyTarget)
        } else {
            openModels?()
        }
    }

    private var tray: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
                Text("Background Jobs")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: LuttyTheme.rowSpacing)
                if jobs.cancellableInFlightCount >= 2 {
                    Button {
                        jobs.cancelAll()
                    } label: {
                        Text("Cancel All")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false))
                    .optionTooltip("Cancel All", detail: "Cancel all active and paused background jobs.")
                    .accessibilityIdentifier("lutty.jobs.cancel-all")
                }
            }

            if jobs.entries.isEmpty {
                Text("No background jobs yet.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        let active = jobs.entries.filter { $0.state.isActive }
                        let paused = jobs.entries.filter { $0.state.isPaused }
                        let recent = jobs.entries.filter { !$0.state.isInFlight }

                        activeSection(active)
                        pausedSection(paused)
                        recentSection(recent)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 380)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(LuttyTheme.controlSpacing)
        .frame(width: 380, alignment: .leading)
        .background(LuttyTheme.inspector)
    }

    @ViewBuilder
    private func activeSection(_ entries: [BackgroundJob]) -> some View {
        if !entries.isEmpty {
            sectionHeader("Active")
            ForEach(entries) { entry in
                JobRow(
                    entry: entry,
                    jobs: jobs,
                    onShow: { routeToSource(entry.resolvedSourceDestination) }
                )
            }
        }
    }

    @ViewBuilder
    private func pausedSection(_ entries: [BackgroundJob]) -> some View {
        if !entries.isEmpty {
            sectionHeader("Paused")

            let systemReasons: [AnalysisScheduler.PauseReason] = [.lowPowerMode, .thermalState, .memoryPressure, .playbackActive]
            let groupedIDs = Self.groupedPausedIDs(in: entries, reasons: systemReasons)

            ForEach(systemReasons, id: \.self) { reason in
                let matching = entries.filter { $0.pauseReason == reason }
                if matching.count >= 2 {
                    let isExpanded = presentation.expandedPausedReasons.contains(reason)
                    VStack(alignment: .leading, spacing: 6) {
                        PausedGroupBanner(
                            reason: reason,
                            entries: matching,
                            isExpanded: isExpanded,
                            toggleExpanded: {
                                withAnimation(.easeInOut(duration: 0.16)) {
                                    if isExpanded {
                                        presentation.expandedPausedReasons.remove(reason)
                                    } else {
                                        presentation.expandedPausedReasons.insert(reason)
                                    }
                                }
                            },
                            runAllNow: {
                                jobs.runAllPausedNow(reason: reason)
                            }
                        )
                        if isExpanded {
                            ForEach(matching) { entry in
                                JobRow(
                                    entry: entry,
                                    jobs: jobs,
                                    onShow: { routeToSource(entry.resolvedSourceDestination) }
                                )
                            }
                        }
                    }
                }
            }

            let ungrouped = entries.filter { !groupedIDs.contains($0.id) }
            ForEach(ungrouped) { entry in
                JobRow(
                    entry: entry,
                    jobs: jobs,
                    onShow: { routeToSource(entry.resolvedSourceDestination) }
                )
            }
        }
    }

    private static func groupedPausedIDs(
        in entries: [BackgroundJob],
        reasons: [AnalysisScheduler.PauseReason]
    ) -> Set<UUID> {
        var ids: Set<UUID> = []
        for reason in reasons {
            let matching = entries.filter { $0.pauseReason == reason }
            if matching.count >= 2 {
                ids.formUnion(matching.map(\.id))
            }
        }
        return ids
    }

    @ViewBuilder
    private func recentSection(_ entries: [BackgroundJob]) -> some View {
        if !entries.isEmpty {
            Button {
                withAnimation(.easeInOut(duration: 0.16)) {
                    presentation.recentExpanded.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text("Recent · \(entries.count)")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .rotationEffect(.degrees(presentation.recentExpanded ? 90 : 0))
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Recent, \(entries.count)")
            .accessibilityValue(presentation.recentExpanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isHeader)

            if presentation.recentExpanded {
                ForEach(entries) { entry in
                    JobRow(
                        entry: entry,
                        jobs: jobs,
                        onShow: { routeToSource(entry.resolvedSourceDestination) }
                    )
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        LuttyGroupLabel(title)
    }
}

/// Group header displayed when 2 or more jobs wait on the same system condition (`UX-208`).
private struct PausedGroupBanner: View {
    let reason: AnalysisScheduler.PauseReason
    let entries: [BackgroundJob]
    let isExpanded: Bool
    let toggleExpanded: () -> Void
    let runAllNow: () -> Void

    private var titleText: String {
        let noun = entries.allSatisfy { $0.kind == .analysis } ? "analyses" : "jobs"
        return "\(entries.count) \(noun) paused — \(reason.label)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LuttyBanner(
                severity: .warning,
                message: titleText,
                systemImage: "pause.circle.fill",
                actionTitle: "Run All Now",
                action: runAllNow
            )
            .accessibilityIdentifier("lutty.jobs.run-all.\(reason.cliSlug)")

            Button(isExpanded ? "Hide \(entries.count) paused" : "Show \(entries.count) paused", action: toggleExpanded)
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .padding(.leading, 4)
        }
    }
}

/// Unified scannable row across every job kind (`UX-208`, `UX-285`): `name · scope · progress · actions`.
private struct JobRow: View {
    let entry: BackgroundJob
    @ObservedObject var jobs: BackgroundJobs
    let onShow: () -> Void

    private var iconTint: Color {
        if entry.state == .failed {
            return LuttyTheme.error
        }
        if entry.state == .running {
            return LuttyTheme.accent
        }
        if entry.state == .paused {
            return LuttyTheme.warning
        }
        return LuttyTheme.secondary
    }

    private var showsDeterminateProgressBar: Bool {
        (entry.state == .running || entry.state == .paused) && entry.fraction != nil
    }

    private var headerMetadataLine: String {
        var parts: [String] = []
        let scope = entry.resolvedScope
        if scope != entry.title {
            parts.append(scope)
        }
        if !showsDeterminateProgressBar, let progress = entry.progressPercentText {
            parts.append(progress)
        }
        return parts.joined(separator: " · ")
    }

    private var showsPausedActionBar: Bool {
        entry.state == .paused
    }

    private var isRowClickable: Bool {
        entry.state == .completed || entry.state == .failed
    }

    private var primaryResumeTitle: String {
        if entry.pauseReason?.isSystemCondition == true {
            return "Run Now"
        }
        if entry.kind == .modelDownload {
            return "Resume Download"
        }
        return "Resume"
    }

    private var primaryResumeDetail: String {
        if let reason = entry.pauseReason, reason.isSystemCondition {
            return "Run \(entry.title) now, overriding \(reason.label)."
        }
        return "Resume \(entry.title)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
                if isRowClickable {
                    Button(action: onShow) {
                        rowInfoContent
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(entry.title, detail: "Open \(entry.resolvedSourceDestination.displayName)")
                    .accessibilityLabel("\(entry.title), \(entry.statusSummaryLine)")
                    .accessibilityHint("Open \(entry.resolvedSourceDestination.displayName)")
                } else {
                    rowInfoContent
                }

                if !showsPausedActionBar {
                    compactTrailingActions
                }
            }

            if showsPausedActionBar {
                pausedActionBar
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
    }

    private var rowInfoContent: some View {
        HStack(alignment: .top, spacing: LuttyTheme.rowSpacing) {
            Image(systemName: entry.kind.symbol)
                .foregroundStyle(iconTint)
                .frame(width: 16)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(entry.title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .help(entry.title)
                    let meta = headerMetadataLine
                    if !meta.isEmpty {
                        Text("· \(meta)")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                }

                Text(entry.statusSummaryLine)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(entry.state == .failed ? LuttyTheme.error : LuttyTheme.secondary)
                    .lineLimit(2)

                if entry.state == .running {
                    if let fraction = entry.fraction {
                        ProgressView(value: fraction)
                            .accessibilityLabel("Progress")
                    } else {
                        ProgressView()
                            .controlSize(.small)
                            .accessibilityLabel("In progress")
                    }
                } else if entry.state == .paused, let fraction = entry.fraction {
                    ProgressView(value: fraction)
                        .tint(LuttyTheme.secondary)
                        .accessibilityLabel("Paused progress")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var compactTrailingActions: some View {
        HStack(spacing: 4) {
            if jobs.canPause(entry) {
                LuttyIconButton(
                    title: "Pause",
                    systemImage: "pause.fill",
                    detail: "Pause \(entry.title)"
                ) {
                    jobs.pause(entry.id)
                }
            }
            showButton
            if jobs.canCancel(entry) {
                cancelButton
            }
        }
    }

    private var pausedActionBar: some View {
        HStack(spacing: LuttyTheme.rowSpacing) {
            Spacer(minLength: 0)
            if jobs.canResume(entry) {
                Button {
                    if entry.pauseReason?.isSystemCondition == true {
                        jobs.runNow(entry.id)
                    } else {
                        jobs.resume(entry.id)
                    }
                } label: {
                    Label(primaryResumeTitle, systemImage: "play.fill")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .optionTooltip(primaryResumeTitle, detail: primaryResumeDetail)
            }
            showButton
            if jobs.canCancel(entry) {
                cancelButton
            }
        }
    }

    private var showButton: some View {
        let destination = entry.resolvedSourceDestination
        return LuttyIconButton(
            title: "Show",
            systemImage: "arrow.up.right",
            detail: "Open \(destination.displayName)",
            showsTitle: true
        ) {
            onShow()
        }
        .accessibilityLabel("Show \(destination.displayName)")
    }

    private var cancelButton: some View {
        LuttyIconButton(
            title: entry.cancellationLabel,
            systemImage: "xmark",
            detail: entry.title
        ) {
            jobs.cancel(entry.id)
        }
        .accessibilityHint(entry.title)
    }
}
