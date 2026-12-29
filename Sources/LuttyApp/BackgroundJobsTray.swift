import AppKit
import Foundation
import LuttyCore
import SwiftUI

@MainActor
private final class ActivityPresentation: ObservableObject {
    /// Start Recent expanded when there are only a few rows, unless the person has chosen otherwise.
    static let autoExpandRecentLimit = 3

    @Published var visible = false
    @Published var selectedFilter: ActivityFilter = .all
    /// Explicit click choices made by the person, kept across popover opens.
    @Published var userRecentExpanded: [ActivityFilter: Bool] = [:]
    /// Open/closed choice decided once when the popover opens (or a filter is first visited while open); cleared on close.
    @Published var sessionRecentExpanded: [ActivityFilter: Bool] = [:]
    @Published var expandedPausedReasons: Set<AnalysisScheduler.PauseReason> = []
    @Published var openReportJobID: UUID? = nil

    func isRecentExpanded(for filter: ActivityFilter) -> Bool {
        if let choice = userRecentExpanded[filter] {
            return choice
        }
        if let decided = sessionRecentExpanded[filter] {
            return decided
        }
        return filter == .exports || filter == .cloudAI
    }

    func decideRecentExpandedIfNeeded(for filter: ActivityFilter, entries: [BackgroundJob]) {
        guard userRecentExpanded[filter] == nil, sessionRecentExpanded[filter] == nil else { return }
        let filtered = entries.filter { filter.matches($0) }
        let hasAbove = filtered.contains {
            ActivityTrayPopover.isActiveOrAttention($0) || ActivityTrayPopover.isRegularPaused($0)
        }
        let recent = filtered.filter { ActivityTrayPopover.isRecent($0) }
        if filter == .exports || filter == .cloudAI {
            sessionRecentExpanded[filter] = true
        } else if recent.count <= Self.autoExpandRecentLimit {
            sessionRecentExpanded[filter] = true
        } else if !hasAbove, recent.contains(where: { !$0.deliveries.isEmpty }) {
            sessionRecentExpanded[filter] = true
        } else {
            sessionRecentExpanded[filter] = false
        }
    }

    func toggleRecentExpanded(for filter: ActivityFilter) {
        let next = !isRecentExpanded(for: filter)
        userRecentExpanded[filter] = next
        sessionRecentExpanded[filter] = next
    }

    func selectFilter(_ filter: ActivityFilter, entries: [BackgroundJob]) {
        selectedFilter = filter
        decideRecentExpandedIfNeeded(for: filter, entries: entries)
    }

    func endPopoverSession() {
        sessionRecentExpanded.removeAll()
    }

    func openReport(for jobID: UUID, startFullScan: Bool, in jobs: BackgroundJobs) {
        openReportJobID = jobID
        jobs.visibleDeliveryReportJobID = jobID
        jobs.markDeliveryFindingsOpened(for: jobID)
        jobs.refreshDeliveryFileStates(for: jobID)
        if startFullScan {
            jobs.startFullDeliveryScan(for: jobID)
        }
    }
}

/// Unified Activity Centre status-bar item (Plan 117): opens the 400 pt Activity popover anchored above the
/// status bar with category filters (`All · Active · Exports · Cloud AI · Analysis`), aggregate progress header,
/// plain-language pause groups, contextual per-category row actions, and typed `SourceDestination` routing.
struct JobsStatusItem: View {
    @ObservedObject var jobs: BackgroundJobs
    var compact = false
    /// Legacy tab fallback retained until `WorkspaceView` switches to `openSource`.
    var open: (BackgroundJob.OpenTarget) -> Void = { _ in }
    /// Unified Settings › On-Device Models handler (`ShortcutAction.openModels`, `UX-284`).
    var openModels: (() -> Void)? = nil
    /// Preferred typed destination router (`UX-285`): opens exact owning tab, section, and optional file.
    var openSource: ((BackgroundJob.SourceDestination) -> Void)? = nil
    /// Pauses any active main preview playback before the report's inline player starts.
    var onPauseMainPlayback: (@MainActor () -> Void)? = nil
    @StateObject private var presentation = ActivityPresentation()

    /// With no room for a word, the symbol says what the number counts.
    static func compactSymbol(
        activeCount: Int,
        pausedCount: Int,
        failedCount: Int,
        readyCount: Int,
        toCheckCount: Int = 0
    ) -> String {
        if activeCount > 0 { return "list.bullet.clipboard" }
        if readyCount > 0 { return "arrow.down.circle" }
        if toCheckCount > 0 { return "exclamationmark.triangle" }
        if pausedCount > 0 { return "pause.circle" }
        return failedCount > 0 ? "exclamationmark.triangle" : "list.bullet.clipboard"
    }

    static func badgeNote(
        activeCount: Int,
        pausedCount: Int,
        failedCount: Int,
        readyCount: Int = 0,
        toCheckCount: Int = 0,
        compact: Bool
    ) -> String {
        if activeCount > 0 && readyCount > 0 {
            return compact ? "\(activeCount)" : "\(activeCount) · \(readyCount) ready"
        }
        if activeCount > 0 && toCheckCount > 0 {
            return compact ? "\(activeCount)" : "\(activeCount) · \(toCheckCount) to check"
        }
        if activeCount > 0 && pausedCount > 0 {
            return compact ? "\(activeCount)" : "\(activeCount) · \(pausedCount) paused"
        }
        if activeCount > 0 {
            return "\(activeCount)"
        }
        if readyCount > 0 {
            return compact ? "\(readyCount)" : "\(readyCount) ready"
        }
        if toCheckCount > 0 {
            return compact ? "\(toCheckCount)" : "\(toCheckCount) to check"
        }
        if pausedCount > 0 {
            return compact ? "\(pausedCount)" : "\(pausedCount) paused"
        }
        if failedCount > 0 {
            return compact ? "\(failedCount)" : (failedCount == 1 ? "1 failed" : "\(failedCount) failed")
        }
        return ""
    }

    var body: some View {
        let activeCount = jobs.activeCount
        let readyCount = jobs.readyDownloadCount
        let toCheckCount = jobs.toCheckCount
        let pausedCount = jobs.entries.count(where: { $0.state.isPaused && $0.attachment?.isReadyDownload != true })
        let failedCount = jobs.failedCount
        let note = Self.badgeNote(
            activeCount: activeCount,
            pausedCount: pausedCount,
            failedCount: failedCount,
            readyCount: readyCount,
            toCheckCount: toCheckCount,
            compact: compact
        )
        let symbolTint: Color? = if activeCount > 0 || readyCount > 0 || presentation.visible {
            LuttyTheme.accent
        } else if toCheckCount > 0 {
            LuttyTheme.warning
        } else if failedCount > 0 {
            LuttyTheme.error
        } else if pausedCount > 0 {
            LuttyTheme.warning
        } else {
            nil
        }
        let noteTint: Color? = if activeCount > 0 || readyCount > 0 {
            LuttyTheme.accent
        } else if toCheckCount > 0 {
            LuttyTheme.warning
        } else if failedCount > 0 {
            LuttyTheme.error
        } else if pausedCount > 0 {
            LuttyTheme.secondary
        } else {
            nil
        }
        let detail: String = if activeCount > 0 && readyCount > 0 {
            "\(activeCount) active · \(readyCount) ready to download · Click to open Activity."
        } else if activeCount > 0 && toCheckCount > 0 {
            "\(activeCount) active · \(toCheckCount) to check · Click to open Activity."
        } else if activeCount > 0 && pausedCount > 0 {
            "\(activeCount) active · \(pausedCount) paused · Click to open Activity."
        } else if activeCount > 0 {
            "\(activeCount) active · Click to open Activity."
        } else if readyCount > 0 {
            "\(readyCount) ready to download · Click to open Activity."
        } else if toCheckCount > 0 {
            "\(toCheckCount) to check · Click to open Activity."
        } else if pausedCount > 0 {
            "\(pausedCount) paused · Click to open Activity."
        } else if failedCount > 0 {
            "\(failedCount) recent \(failedCount == 1 ? "item" : "items") failed · Click to open Activity."
        } else {
            "View exports, Cloud AI jobs, and background activity."
        }
        let accessibilityValue: String = if activeCount > 0 && readyCount > 0 {
            "\(activeCount) active, \(readyCount) ready"
        } else if activeCount > 0 && toCheckCount > 0 {
            "\(activeCount) active, \(toCheckCount) to check"
        } else if activeCount > 0 && pausedCount > 0 {
            "\(activeCount) active, \(pausedCount) paused"
        } else if activeCount > 0 {
            "\(activeCount) active"
        } else if readyCount > 0 {
            "\(readyCount) ready"
        } else if toCheckCount > 0 {
            "\(toCheckCount) to check"
        } else if pausedCount > 0 {
            "\(pausedCount) paused"
        } else if failedCount > 0 {
            "\(failedCount) failed"
        } else {
            "No active items"
        }
        StatusItem(
            id: "jobs",
            symbol: compact ? Self.compactSymbol(activeCount: activeCount, pausedCount: pausedCount,
                                                 failedCount: failedCount, readyCount: readyCount,
                                                 toCheckCount: toCheckCount)
                : "list.bullet.clipboard",
            title: "Activity",
            note: note,
            active: true,
            symbolTint: symbolTint,
            noteTint: noteTint,
            accessibilityTitle: "Activity",
            tooltip: "Activity",
            detail: detail,
            value: accessibilityValue
        ) {
            OptionTooltips.dismissAll()
            if !presentation.visible {
                presentation.decideRecentExpandedIfNeeded(for: presentation.selectedFilter, entries: jobs.entries)
            }
            presentation.visible.toggle()
        }
        .popover(isPresented: $presentation.visible, arrowEdge: .top) {
            ActivityTrayPopover(
                jobs: jobs,
                presentation: presentation,
                onRouteToSource: { routeToSource($0) },
                onPauseMainPlayback: { onPauseMainPlayback?() }
            )
        }
        .onAppear {
            if let pending = jobs.pendingDeliveryReportRequest {
                jobs.pendingDeliveryReportRequest = nil
                Task { @MainActor in
                    handleDeliveryReportRequest(jobID: pending.jobID, startFullScan: pending.startFullScan)
                }
            }
        }
        .onChange(of: presentation.visible) { _, visible in
            if visible {
                presentation.decideRecentExpandedIfNeeded(for: presentation.selectedFilter, entries: jobs.entries)
                jobs.acknowledgeFailures()
                if let reportID = presentation.openReportJobID,
                   !jobs.entries.contains(where: { $0.id == reportID && !$0.deliveries.isEmpty }) {
                    presentation.openReportJobID = nil
                }
                jobs.visibleDeliveryReportJobID = presentation.openReportJobID
                jobs.refreshDeliveryFileStates()
            } else {
                presentation.endPopoverSession()
                jobs.visibleDeliveryReportJobID = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if presentation.visible {
                jobs.refreshDeliveryFileStates()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BackgroundJobs.showJobsRequestedNotification)) { note in
            OptionTooltips.dismissAll()
            presentation.openReportJobID = nil
            jobs.visibleDeliveryReportJobID = nil
            if let raw = note.userInfo?[BackgroundJobs.filterUserInfoKey] as? String,
               let requested = ActivityFilter(rawValue: raw) {
                presentation.selectFilter(requested, entries: jobs.entries)
            } else if !presentation.visible {
                presentation.selectFilter(.all, entries: jobs.entries)
            } else {
                presentation.decideRecentExpandedIfNeeded(for: presentation.selectedFilter, entries: jobs.entries)
            }
            presentation.visible = true
            jobs.acknowledgeFailures()
        }
        .onReceive(NotificationCenter.default.publisher(for: BackgroundJobs.showDeliveryReportRequestedNotification)) { note in
            jobs.pendingDeliveryReportRequest = nil
            guard let jobID = note.userInfo?[BackgroundJobs.reportJobIDUserInfoKey] as? UUID else {
                OptionTooltips.dismissAll()
                presentation.decideRecentExpandedIfNeeded(for: presentation.selectedFilter, entries: jobs.entries)
                presentation.visible = true
                jobs.acknowledgeFailures()
                return
            }
            let startFullScan = (note.userInfo?[BackgroundJobs.reportStartScanUserInfoKey] as? Bool) ?? false
            handleDeliveryReportRequest(jobID: jobID, startFullScan: startFullScan)
        }
    }

    private func handleDeliveryReportRequest(jobID: UUID, startFullScan: Bool) {
        OptionTooltips.dismissAll()
        presentation.decideRecentExpandedIfNeeded(for: presentation.selectedFilter, entries: jobs.entries)
        guard jobs.entries.contains(where: { $0.id == jobID && !$0.deliveries.isEmpty }) else {
            presentation.visible = true
            jobs.acknowledgeFailures()
            return
        }
        presentation.openReport(for: jobID, startFullScan: startFullScan, in: jobs)
        presentation.visible = true
        jobs.acknowledgeFailures()
    }

    private func routeToSource(_ destination: BackgroundJob.SourceDestination) {
        presentation.visible = false
        jobs.visibleDeliveryReportJobID = nil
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
}

/// Popover body hosted inside `JobsStatusItem`, observing `jobs` and `presentation` directly inside the popover window.
private struct ActivityTrayPopover: View {
    @ObservedObject var jobs: BackgroundJobs
    @ObservedObject var presentation: ActivityPresentation
    let onRouteToSource: @MainActor (BackgroundJob.SourceDestination) -> Void
    let onPauseMainPlayback: @MainActor () -> Void
    @FocusState private var focusedReportJobID: UUID?

    private func closeReport(returningFocusTo jobID: UUID) {
        let filter = presentation.selectedFilter
        let hiddenInCollapsedRecent = jobs.entries.first(where: { $0.id == jobID }).map { job in
            filter.matches(job) && Self.isRecent(job) && !presentation.isRecentExpanded(for: filter)
        } ?? false
        presentation.openReportJobID = nil
        jobs.visibleDeliveryReportJobID = nil
        if !hiddenInCollapsedRecent {
            Task { @MainActor in
                focusedReportJobID = jobID
            }
        }
    }

    private var aggregateActiveFraction: Double? {
        let active = jobs.entries.filter { $0.state.isActive }
        let fractions = active.compactMap { entry -> Double? in
            guard let f = entry.fraction, f.isFinite else { return nil }
            return min(1.0, max(0.0, f))
        }
        guard !fractions.isEmpty else { return nil }
        return fractions.reduce(0, +) / Double(fractions.count)
    }

    private var aggregateStatusLine: String? {
        let activeCount = jobs.activeCount
        let readyCount = jobs.readyDownloadCount
        let pausedCount = jobs.entries.count(where: { $0.state.isPaused && $0.attachment?.isReadyDownload != true })
        var parts: [String] = []
        if activeCount > 0 {
            if let fraction = aggregateActiveFraction {
                let percent = Int((fraction * 100.0).rounded())
                parts.append("\(activeCount) active · \(percent)%")
            } else {
                parts.append("\(activeCount) active")
            }
        }
        if readyCount > 0 {
            parts.append("\(readyCount) ready to download")
        }
        if pausedCount > 0 {
            parts.append("\(pausedCount) paused")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func hasClearableFinished(in filter: ActivityFilter) -> Bool {
        jobs.entries.contains { job in
            let protected = job.state.isInFlight
                || (job.attachment?.isReadyDownload == true)
                || (job.attachment?.isUnresolvedCharge == true)
                || job.hasUnopenedDeliveryFindings
                || jobs.activeDeliveryScans[job.id] != nil
            return !protected && filter.matches(job)
        }
    }

    private func filterBadgeCount(for filter: ActivityFilter) -> Int {
        jobs.entries.count(where: { filter.matches($0) })
    }

    private func emptyStateText(for filter: ActivityFilter) -> String {
        switch filter {
        case .all: "No activity yet."
        case .active: "Nothing running or waiting for attention."
        case .exports: "No exports yet."
        case .cloudAI: "No Cloud AI jobs yet."
        case .analysis: "No analysis or background tasks yet."
        }
    }

    var body: some View {
        if let reportID = presentation.openReportJobID,
           let reportJob = jobs.entries.first(where: { $0.id == reportID && !$0.deliveries.isEmpty }) {
            DeliveryReportView(
                entry: reportJob,
                jobs: jobs,
                isPopoverVisible: presentation.visible,
                onBack: { closeReport(returningFocusTo: reportID) },
                onShow: { onRouteToSource(reportJob.resolvedSourceDestination) },
                onPauseMainPlayback: onPauseMainPlayback
            )
            .id(reportID)
        } else {
            activityListTray
        }
    }

    private var activityListTray: some View {
        let selectedFilter = presentation.selectedFilter
        let filteredEntries = jobs.entries.filter { selectedFilter.matches($0) }
        let canClearFinished = hasClearableFinished(in: selectedFilter)

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: LuttyTheme.rowSpacing) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Activity")
                            .font(LuttyTheme.sectionFont)
                            .foregroundStyle(LuttyTheme.primary)
                            .accessibilityAddTraits(.isHeader)
                        if let summary = aggregateStatusLine {
                            Text(summary)
                                .font(LuttyTheme.captionFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: LuttyTheme.rowSpacing)
                    HStack(spacing: 6) {
                        if jobs.cancellableInFlightCount >= 2 {
                            Button {
                                jobs.cancelAll()
                            } label: {
                                Text("Cancel All")
                                    .font(LuttyTheme.captionFont.weight(.medium))
                                    .lineLimit(1)
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip("Cancel All", detail: "Cancel all active and paused background tasks.")
                            .accessibilityIdentifier("lutty.jobs.cancel-all")
                        }
                        if canClearFinished {
                            Button {
                                jobs.clearFinished(in: selectedFilter)
                            } label: {
                                Text("Clear Finished")
                                    .font(LuttyTheme.captionFont.weight(.medium))
                                    .lineLimit(1)
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip(
                                "Clear Finished",
                                detail: "Remove finished items from \(selectedFilter.title)."
                            )
                            .accessibilityIdentifier("lutty.activity.clear-finished")
                        }
                    }
                }

                if jobs.activeCount > 0, let fraction = aggregateActiveFraction {
                    ProgressView(value: fraction)
                        .tint(LuttyTheme.accent)
                        .accessibilityLabel("Overall activity progress")
                }

                filterBar
            }

            if filteredEntries.isEmpty {
                Text(emptyStateText(for: selectedFilter))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
                    .accessibilityIdentifier("lutty.activity.empty")
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        let attention = filteredEntries.filter { Self.isActiveOrAttention($0) }
                        let paused = filteredEntries.filter { Self.isRegularPaused($0) }
                        let recent = filteredEntries.filter { Self.isRecent($0) }

                        activeAttentionSection(attention)
                        pausedSection(paused)
                        recentSection(recent, filter: selectedFilter)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 420)
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .padding(LuttyTheme.controlSpacing)
        .frame(width: 400, alignment: .leading)
        .background(LuttyTheme.inspector)
    }

    private var filterBar: some View {
        HStack(spacing: 4) {
            ForEach(ActivityFilter.allCases) { filter in
                let isSelected = presentation.selectedFilter == filter
                let count = filterBadgeCount(for: filter)
                let slug = filter.rawValue.lowercased().replacingOccurrences(of: " ", with: "-")
                Button {
                    presentation.selectFilter(filter, entries: jobs.entries)
                } label: {
                    HStack(spacing: 4) {
                        Text(filter.title)
                            .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        if count > 0 {
                            Text("\(count)")
                                .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                                .lineLimit(1)
                        }
                    }
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.primary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .frame(minHeight: 24)
                    .background {
                        LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip(filter.title, detail: "Filter Activity by \(filter.title).")
                .accessibilityLabel(count > 0 ? "\(filter.title), \(count)" : filter.title)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityIdentifier("lutty.activity.filter.\(slug)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    static func isActiveOrAttention(_ job: BackgroundJob) -> Bool {
        job.state.isActive
            || (job.attachment?.isReadyDownload == true)
            || (job.attachment?.isUnresolvedCharge == true)
            || job.hasUnopenedDeliveryFindings
    }

    static func isRegularPaused(_ job: BackgroundJob) -> Bool {
        job.state.isPaused && !isActiveOrAttention(job)
    }

    static func isRecent(_ job: BackgroundJob) -> Bool {
        !job.state.isInFlight && !isActiveOrAttention(job)
    }

    @ViewBuilder
    private func activeAttentionSection(_ entries: [BackgroundJob]) -> some View {
        if !entries.isEmpty {
            let hasRunning = entries.contains { $0.state.isActive }
            let hasAttention = entries.contains {
                ($0.attachment?.isReadyDownload == true)
                    || ($0.attachment?.isUnresolvedCharge == true)
                    || $0.hasUnopenedDeliveryFindings
            }
            let heading = (hasRunning && hasAttention) ? "Active & Attention"
                : (hasAttention ? "Attention" : "Active")
            sectionHeader(heading)
            ForEach(entries) { entry in
                JobRow(
                    entry: entry,
                    jobs: jobs,
                    onShow: { onRouteToSource(entry.resolvedSourceDestination) },
                    onDismissPopover: { presentation.visible = false },
                    onOpenReport: { startScan in presentation.openReport(for: entry.id, startFullScan: startScan, in: jobs) },
                    focusedReportJobID: $focusedReportJobID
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
                                luttyWithAnimation(.easeInOut(duration: 0.16)) {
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
                                    onShow: { onRouteToSource(entry.resolvedSourceDestination) },
                                    onDismissPopover: { presentation.visible = false },
                                    onOpenReport: { startScan in presentation.openReport(for: entry.id, startFullScan: startScan, in: jobs) },
                                    focusedReportJobID: $focusedReportJobID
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
                    onShow: { onRouteToSource(entry.resolvedSourceDestination) },
                    onDismissPopover: { presentation.visible = false },
                    onOpenReport: { startScan in presentation.openReport(for: entry.id, startFullScan: startScan, in: jobs) },
                    focusedReportJobID: $focusedReportJobID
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

    private func toggleRecent(for filter: ActivityFilter) {
        luttyWithAnimation(.easeInOut(duration: 0.16)) {
            presentation.toggleRecentExpanded(for: filter)
        }
    }

    @ViewBuilder
    private func recentSection(_ entries: [BackgroundJob], filter: ActivityFilter) -> some View {
        if !entries.isEmpty {
            let isExpanded = presentation.isRecentExpanded(for: filter)
            Button {
                toggleRecent(for: filter)
            } label: {
                HStack(spacing: 6) {
                    Text("Recent · \(entries.count)")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .luttyPressFocus(cornerRadius: LuttyTheme.badgeCornerRadius)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recent, \(entries.count)")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction {
                toggleRecent(for: filter)
            }
            .optionTooltip("Recent", detail: isExpanded ? "Hides finished items." : "Shows finished items.")
            .accessibilityIdentifier("lutty.activity.recent.toggle")

            if isExpanded {
                LazyVStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    ForEach(entries) { entry in
                        JobRow(
                            entry: entry,
                            jobs: jobs,
                            onShow: { onRouteToSource(entry.resolvedSourceDestination) },
                            onDismissPopover: { presentation.visible = false },
                            onOpenReport: { startScan in presentation.openReport(for: entry.id, startFullScan: startScan, in: jobs) },
                            focusedReportJobID: $focusedReportJobID
                        )
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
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
                action: runAllNow,
                dismissal: .whileTrue("Clears when the jobs start.")
            )
            .accessibilityIdentifier("lutty.jobs.run-all.\(reason.cliSlug)")

            Button(isExpanded ? "Hide \(entries.count) paused" : "Show \(entries.count) paused", action: toggleExpanded)
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .padding(.leading, 4)
        }
    }
}

/// Unified scannable row across every job kind (`UX-208`, `UX-285`, Plan 117):
/// renders category-aware metadata pills (byte size, warnings, Cloud AI cost/count) and contextual actions.
private struct JobRow: View {
    let entry: BackgroundJob
    @ObservedObject var jobs: BackgroundJobs
    let onShow: () -> Void
    let onDismissPopover: () -> Void
    let onOpenReport: (_ startFullScan: Bool) -> Void
    let focusedReportJobID: FocusState<UUID?>.Binding
    @StateObject private var showsTechnical = BoolBox(false)

    private var attachment: ActivityAttachment? { entry.attachment }
    private var actions: ActivityRowActions? { jobs.actions(for: entry.id) }
    private var activeDeliveryScan: ActiveDeliveryScan? { jobs.activeDeliveryScans[entry.id] }
    private var effectiveStatusLine: String { entry.deliveryStatusSummaryLine(activeScan: activeDeliveryScan) }
    private var deliveryDisplayName: String {
        if entry.deliveries.count == 1, let only = entry.deliveries.first {
            return only.url.lastPathComponent
        }
        return entry.title
    }

    private var isExportCategory: Bool {
        switch entry.kind {
        case .export, .unify, .composite, .photos: true
        default: false
        }
    }

    private var isCloudAICategory: Bool {
        entry.kind == .generation
    }

    private var isReadyDownload: Bool {
        attachment?.isReadyDownload == true
    }

    private var isUnresolvedCharge: Bool {
        attachment?.isUnresolvedCharge == true
    }

    private var iconTint: Color {
        if entry.state == .failed {
            return LuttyTheme.error
        }
        if entry.state == .running || isReadyDownload {
            return LuttyTheme.accent
        }
        if entry.state == .paused || isUnresolvedCharge {
            return LuttyTheme.warning
        }
        return LuttyTheme.secondary
    }

    private var showsDeterminateProgressBar: Bool {
        (entry.state == .running || entry.state == .paused) && entry.fraction != nil && !isReadyDownload
    }

    private var formattedByteSize: String? {
        guard let bytes = attachment?.byteSize, bytes > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private var headerMetadataLine: String {
        var parts: [String] = []
        let scope = entry.resolvedScope
        if scope != entry.title {
            parts.append(scope)
        }
        if isExportCategory, let size = formattedByteSize {
            parts.append(size)
        }
        if isCloudAICategory, let count = attachment?.resultCount, count > 0 {
            parts.append("\(count) \(count == 1 ? "file" : "files")")
        }
        if !showsDeterminateProgressBar, !isReadyDownload, let progress = entry.progressPercentText {
            parts.append(progress)
        }
        return parts.joined(separator: " · ")
    }

    private var showsBottomActionBar: Bool {
        if isReadyDownload { return true }
        if entry.state == .paused { return true }
        if isExportCategory && !entry.state.isActive { return true }
        if isCloudAICategory && !entry.state.isActive { return true }
        if isCloudAICategory && entry.state.isActive && jobs.canCancel(entry) { return true }
        return false
    }

    private var isRowClickable: Bool {
        (entry.state == .completed || entry.state == .failed) && !isReadyDownload && !entry.isProblem
    }

    private var primaryResumeTitle: String {
        if isCloudAICategory {
            return "Resume Monitoring"
        }
        if entry.pauseReason?.isSystemCondition == true {
            return "Run Now"
        }
        if entry.kind == .modelDownload {
            return "Resume Download"
        }
        return "Resume"
    }

    private var primaryResumeDetail: String {
        if isCloudAICategory {
            return "Resume checking OpenRouter for \(entry.title)."
        }
        if let reason = entry.pauseReason, reason.isSystemCondition {
            return "Run \(entry.title) now, overriding \(reason.label)."
        }
        return "Resume \(entry.title)."
    }

    private var effectiveRevealAction: (() -> Void)? {
        if let onReveal = actions?.onReveal {
            return onReveal
        }
        if let url = entry.outputURL {
            return {
                if FileManager.default.fileExists(atPath: url.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
        return nil
    }

    private var effectiveCopyPathAction: (() -> Void)? {
        if let onCopyPath = actions?.onCopyPath {
            return onCopyPath
        }
        if let url = entry.outputURL {
            return {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.path, forType: .string)
            }
        }
        return nil
    }

    private var effectiveShowRemainingAction: (() -> Void)? {
        if let onShowRemaining = actions?.onShowRemaining {
            return onShowRemaining
        }
        if let remaining = attachment?.remainingFileURL {
            return { NSWorkspace.shared.activateFileViewerSelecting([remaining]) }
        }
        return nil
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
                    .accessibilityLabel("\(entry.title), \(effectiveStatusLine)")
                    .accessibilityHint("Open \(entry.resolvedSourceDestination.displayName)")
                } else {
                    rowInfoContent
                }

                if !showsBottomActionBar {
                    compactTrailingActions
                }
            }

            if showsBottomActionBar {
                bottomActionBar
            }

            if let technical = entry.technicalDetail {
                technicalDetails(technical)
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
    }

    /// The system's own words, kept out of the message and shown only when asked for.
    @ViewBuilder
    private func technicalDetails(_ text: String) -> some View {
        HStack(spacing: LuttyTheme.rowSpacing) {
            Button(showsTechnical.value ? "Hide Details" : "Details") { showsTechnical.value.toggle() }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .optionTooltip(showsTechnical.value ? "Hide Details" : "Details",
                               detail: "The technical reason for this failure, useful when asking for help.")
                .accessibilityLabel("\(showsTechnical.value ? "Hide" : "Show") technical details, \(entry.title)")
            if showsTechnical.value {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("\(entry.title)\n\(entry.statusSummaryLine)\n\(text)", forType: .string)
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .optionTooltip("Copy", detail: "Copies the message and its technical details.")
                .accessibilityLabel("Copy technical details, \(entry.title)")
            }
            Spacer(minLength: 0)
        }
        if showsTechnical.value {
            Text(text)
                .font(LuttyTheme.captionFont.monospaced())
                .foregroundStyle(LuttyTheme.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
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
                        .optionTooltip(entry.title, detail: effectiveStatusLine)
                    let meta = headerMetadataLine
                    if !meta.isEmpty {
                        Text("· \(meta)")
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    rowInlinePills
                }

                Text(effectiveStatusLine)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle((entry.state == .failed || (activeDeliveryScan == nil && entry.deliveryHasFault)) ? LuttyTheme.error : LuttyTheme.secondary)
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
                } else if entry.state == .paused, !isReadyDownload, let fraction = entry.fraction {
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
    private var rowInlinePills: some View {
        if isExportCategory {
            if !entry.state.isInFlight && !entry.deliveries.isEmpty {
                if activeDeliveryScan == nil && !entry.allDeliveredFilesMissing {
                    if entry.deliveryHasFault {
                        LuttyStatusPill(
                            "Faulty",
                            icon: "xmark.octagon",
                            tint: LuttyTheme.error,
                            style: .badge
                        )
                    } else if entry.deliveryWarningCount > 0 {
                        LuttyStatusPill(
                            "\(entry.deliveryWarningCount) to check",
                            icon: "exclamationmark.triangle",
                            tint: LuttyTheme.warning,
                            style: .badge
                        )
                    } else if !entry.hasReplacedDeliveredFile, let warnings = attachment?.warningCount, warnings > 0 {
                        LuttyStatusPill(
                            warnings == 1 ? "1 warning" : "\(warnings) warnings",
                            icon: "exclamationmark.triangle",
                            tint: LuttyTheme.warning,
                            style: .badge
                        )
                    }
                }
            } else if let warnings = attachment?.warningCount, warnings > 0 {
                LuttyStatusPill(
                    warnings == 1 ? "1 warning" : "\(warnings) warnings",
                    icon: "exclamationmark.triangle",
                    tint: LuttyTheme.warning,
                    style: .badge
                )
            }
        }
        if isCloudAICategory {
            if isReadyDownload {
                LuttyStatusPill("Ready", tint: LuttyTheme.accent, style: .badge)
            } else if isUnresolvedCharge {
                LuttyStatusPill("Check charge", icon: "exclamationmark.triangle", tint: LuttyTheme.warning, style: .badge)
            }
            if let costLabel = attachment?.costLabel, !costLabel.isEmpty {
                LuttyStatusPill(costLabel, tint: LuttyTheme.secondary, style: .badge)
            }
        }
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
            if entry.isProblem {
                dismissButton
            } else if case .spatial = entry.sourceDestination, let open = actions?.onPreview {
                LuttyIconButton(title: "Open Browser", systemImage: "safari", showsTitle: true, action: open)
                if let copy = actions?.onCopyPath {
                    LuttyIconButton(title: "Copy URL", systemImage: "doc.on.doc", action: copy)
                }
            } else {
                showButton
            }
            if jobs.canCancel(entry) {
                cancelButton
            }
        }
    }

    @ViewBuilder
    private var bottomActionBar: some View {
        if isCloudAICategory {
            cloudAIActionBar
        } else if isExportCategory && !entry.state.isActive && !entry.state.isPaused {
            exportFinishedActionBar
        } else {
            pausedActionBar
        }
    }

    private var exportFinishedActionBar: some View {
        HStack(spacing: 6) {
            if entry.state == .completed {
                let revealMissingReason = entry.allDeliveredFilesMissing ? "The file has been moved or deleted." : nil
                if let reveal = effectiveRevealAction {
                    Button {
                        if !entry.deliveries.isEmpty {
                            let existing = entry.deliveries.map(\.url).filter { FileManager.default.fileExists(atPath: $0.path) }
                            if existing.isEmpty {
                                jobs.refreshDeliveryFileStates(for: entry.id)
                                return
                            }
                        }
                        reveal()
                    } label: {
                        Label("Reveal", systemImage: "folder")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Reveal in Finder", detail: "Reveal \(entry.title) in Finder.")
                    .accessibilityLabel("Reveal in Finder")
                    .luttyDisabled(reason: revealMissingReason, title: "Reveal in Finder")
                }
                if let share = actions?.onShare {
                    Button(action: share) {
                        Label("Share…", systemImage: "square.and.arrow.up")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Share…", detail: "Share the exported file.")
                }
            } else if attachment?.canRetry == true, let onRetry = actions?.onRetry {
                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                .optionTooltip("Retry", detail: "Run \(entry.title) again.")
            }

            if !entry.deliveries.isEmpty {
                let startsScan = entry.showsInspectAction(activeScan: activeDeliveryScan)
                Button {
                    onOpenReport(startsScan)
                } label: {
                    Text(startsScan ? "Inspect" : "See Report")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .focused(focusedReportJobID, equals: entry.id)
                .optionTooltip(
                    startsScan ? "Inspect" : "See Report",
                    detail: startsScan
                        ? "Plays through the whole file to look for faults."
                        : "Shows what was checked."
                )
                .accessibilityLabel(
                    startsScan ? "Inspect \(deliveryDisplayName)" : "See report, \(deliveryDisplayName)"
                )
                .accessibilityValue(
                    startsScan ? "" : entry.deliveryReportAccessibilityValue(activeScan: activeDeliveryScan)
                )
                .accessibilityIdentifier(startsScan ? "lutty.activity.inspect" : "lutty.activity.report.open")
            }

            Spacer(minLength: 0)

            LuttyIconMenu(
                title: "More Export Actions",
                systemImage: "ellipsis",
                detail: "More actions for \(entry.title)."
            ) {
                if entry.state == .completed {
                    if attachment?.canSaveToPhotos == true, let saveToPhotos = actions?.onSaveToPhotos {
                        Button("Save to Photos", systemImage: "photo.badge.arrow.down", action: saveToPhotos)
                    }
                    if let copyPath = effectiveCopyPathAction {
                        Button("Copy Path", systemImage: "doc.on.doc", action: copyPath)
                    }
                    if attachment?.hasCaption == true, let copyCaption = actions?.onCopyCaption {
                        Button("Copy Caption", systemImage: "text.quote", action: copyCaption)
                    }
                } else if let showRemaining = effectiveShowRemainingAction {
                    Button("Show Remaining File", systemImage: "folder", action: showRemaining)
                }
                Button("Show in Export", systemImage: "arrow.up.right", action: onShow)
                Divider()
                Button("Dismiss", systemImage: "xmark") {
                    jobs.dismiss(entry.id)
                }
            }
        }
    }

    private var cloudAIActionBar: some View {
        HStack(spacing: 6) {
            if isReadyDownload {
                Button {
                    if let download = actions?.onDownload {
                        download()
                    } else {
                        jobs.resume(entry.id)
                    }
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .lineLimit(1)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                .optionTooltip("Download", detail: "Download the finished Cloud AI result.")
                Spacer(minLength: 0)
                if let preview = actions?.onPreview {
                    Button {
                        onDismissPopover()
                        preview()
                    } label: {
                        Text("Preview")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Preview", detail: "Open this job in Cloud AI.")
                } else {
                    showButton
                }
            } else if entry.state.isActive {
                Spacer(minLength: 0)
                showButton
                if jobs.canCancel(entry) {
                    Button {
                        jobs.cancel(entry.id)
                    } label: {
                        Text(entry.cancellationLabel)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip(entry.cancellationLabel, detail: entry.title)
                }
            } else if entry.state.isPaused {
                if jobs.canResume(entry) {
                    Button {
                        jobs.resume(entry.id)
                    } label: {
                        Label(primaryResumeTitle, systemImage: "play.fill")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true, compact: true))
                    .optionTooltip(primaryResumeTitle, detail: primaryResumeDetail)
                }
                Spacer(minLength: 0)
                showButton
                if jobs.canCancel(entry) {
                    cancelButton
                }
            } else if entry.state == .completed {
                if let preview = actions?.onPreview {
                    Button {
                        onDismissPopover()
                        preview()
                    } label: {
                        Label("Preview", systemImage: "eye")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Preview", detail: "Preview this result in Cloud AI.")
                }
                if let showInMedia = actions?.onShowInMedia {
                    Button {
                        onDismissPopover()
                        showInMedia()
                    } label: {
                        Text("Show in Media")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Show in Media", detail: "Open the generated files in Media.")
                }
                if let reveal = effectiveRevealAction {
                    Button(action: reveal) {
                        Label("Reveal", systemImage: "folder")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Reveal in Finder", detail: "Reveal the generated file in Finder.")
                    .accessibilityLabel("Reveal in Finder")
                }
                Spacer(minLength: 0)
                dismissButton
            } else {
                if let preview = actions?.onPreview {
                    Button {
                        onDismissPopover()
                        preview()
                    } label: {
                        Text("Open Cloud AI")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .lineLimit(1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Open Cloud AI", detail: "Inspect this job in Cloud AI.")
                } else {
                    showButton
                }
                Spacer(minLength: 0)
                if !isUnresolvedCharge {
                    dismissButton
                }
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

    private var dismissButton: some View {
        LuttyCloseButton(
            label: "Dismiss",
            detail: "Dismiss \(entry.title) from Activity."
        ) {
            jobs.dismiss(entry.id)
        }
    }
}
