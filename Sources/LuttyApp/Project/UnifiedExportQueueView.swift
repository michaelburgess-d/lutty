import AppKit
import LuttyCore
import SwiftUI
import LuttyProject

/// Calm "Latest Export" summary strip rendered inside `Export › Export Queue` (`export.queue`, `export.reel.queue`,
/// `export.composite.queue`, Plan 121).
///
/// Consumes `workspace.recentExportDeliveries` (Plan 117 §2.5 boundary) to surface any active in-progress export OR
/// the single most recent completed/failed export with inline `Reveal in Finder`, `Share…`, or `Retry` actions, and
/// links straight to `Activity › Exports` as the single full queue.
struct UnifiedExportQueueView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        UnifiedExportQueueContent(workspace: workspace, jobs: workspace.jobs)
    }
}

private struct UnifiedExportQueueContent: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var jobs: BackgroundJobs

    private var projectKind: ProjectKind {
        workspace.activeProject?.kind ?? .mediaEdit
    }

    private var activityExportCount: Int {
        max(
            jobs.entries.count(where: { ActivityFilter.exports.matches($0) }),
            workspace.unifiedExportQueueCount
        )
    }

    var body: some View {
        if projectKind == .reel, workspace.unifyLoaded {
            ReelLatestExportStrip(
                workspace: workspace,
                unify: workspace.unify,
                jobs: jobs,
                activityExportCount: activityExportCount
            )
        } else if projectKind == .composite, let composite = workspace.loadedRecord?.composite {
            CompositeLatestExportStrip(
                workspace: workspace,
                composite: composite,
                jobs: jobs,
                activityExportCount: activityExportCount
            )
        } else {
            MediaLatestExportStrip(
                workspace: workspace,
                jobs: jobs,
                activityExportCount: activityExportCount
            )
        }
    }
}

// MARK: - Media Exports Summary Strip

private struct MediaLatestExportStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var jobs: BackgroundJobs
    let activityExportCount: Int

    var body: some View {
        let entries = workspace.recentExportDeliveries
        let activeEntries = entries.filter(\.isActive)

        if activeEntries.isEmpty, entries.isEmpty {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyRowNote("Nothing exported yet.")
                    .accessibilityIdentifier("lutty.export.queue.empty")
                if activityExportCount > 0 {
                    OpenActivityExportsButton(count: activityExportCount) {
                        workspace.jobs.requestShowActivity(filter: .exports)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if !activeEntries.isEmpty {
                    ForEach(activeEntries) { entry in
                        MediaExportSummaryCard(entry: entry, workspace: workspace, jobs: jobs)
                    }
                } else if let latest = entries.last {
                    MediaExportSummaryCard(entry: latest, workspace: workspace, jobs: jobs)
                }

                OpenActivityExportsButton(count: activityExportCount) {
                    workspace.jobs.requestShowActivity(filter: .exports)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.export.queue.list")
        }
    }
}

private struct MediaExportSummaryCard: View {
    let entry: Workspace.ExportDeliveryEntry
    @ObservedObject var workspace: Workspace
    @ObservedObject var jobs: BackgroundJobs

    var body: some View {
        switch entry {
        case .single(let job):
            singleJobCard(job)
        case let .group(id, jobs):
            groupCard(groupID: id, jobs: jobs)
        }
    }

    private func singleJobCard(_ job: AppExportJob) -> some View {
        let title = (!job.carouselSplitOutputs.isEmpty ? job.groupTitle : nil) ?? job.destination.lastPathComponent
        let outputs = workspace.exportActivityShareableOutputs(for: job)
        let primaryURL = workspace.exportActivityPrimaryURL(for: job)
        let progress = workspace.exportJobProgress[job.id]

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if job.status == .rendering, let progress {
                    Text("\(Int((min(1, max(0, progress)) * 100).rounded()))%")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }

            switch job.status {
            case .waiting, .rendering:
                Text(job.effectivePresetTitle)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                if let progress {
                    ProgressView(value: min(1, max(0, progress)))
                        .accessibilityLabel("Export progress")
                } else {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Export in progress")
                }
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Stop this export job.",
                    showsTitle: true
                ) {
                    workspace.cancelExport(job.id)
                }

            case .done:
                let activityJob = jobs.entries.first(where: { $0.id == job.id })
                let shareable = ShareButton.shareableOutputs(finished: true, outputs: outputs) {
                    activityJob?.cachedDeliveredFileExists($0) ?? FileManager.default.fileExists(atPath: $0.path)
                }
                let hasOutput = !shareable.isEmpty
                let findingsCount = activityJob?.deliveryWarningCount
                    ?? job.deliveries.reduce(0) { $0 + $1.warningCount }
                let hasFault = activityJob?.deliveryHasFault
                    ?? job.deliveries.contains(where: \.hasFault)
                let hasTrackedDeliveries = !(activityJob?.deliveries.isEmpty ?? true)
                let isMissing = hasTrackedDeliveries ? (activityJob?.allDeliveredFilesMissing ?? false) : !hasOutput
                let anyMissing = hasTrackedDeliveries
                    ? (activityJob?.deliveries.contains(where: { $0.fileState == .missing }) ?? false)
                    : !hasOutput
                let anyReplaced = activityJob?.hasReplacedDeliveredFile ?? false
                let baseStatus = job.actualBytes.map { "Done · \($0.formatted(.byteCount(style: .file)))" } ?? "Done"
                let statusLine: String = if anyMissing {
                    "File moved or deleted"
                } else if anyReplaced {
                    "File changed since it was checked"
                } else if hasFault {
                    "The file has a fault. Export it again."
                } else if findingsCount > 0 {
                    "\(baseStatus) · \(DeliveredFile.thingsToCheckPhrase(findingsCount))"
                } else {
                    baseStatus
                }
                HStack(spacing: 6) {
                    Text(statusLine)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(hasFault && !anyMissing && !anyReplaced ? LuttyTheme.error : LuttyTheme.secondary)
                        .lineLimit(2)
                    if !anyMissing && !anyReplaced {
                        if hasFault {
                            LuttyStatusPill("Faulty", icon: "xmark.octagon", tint: LuttyTheme.error, style: .badge)
                        } else if findingsCount > 0 {
                            LuttyStatusPill(
                                "\(findingsCount) to check",
                                icon: "exclamationmark.triangle",
                                tint: LuttyTheme.warning,
                                style: .badge
                            )
                        } else if !job.warnings.isEmpty {
                            LuttyStatusPill(
                                job.warnings.count == 1 ? "1 warning" : "\(job.warnings.count) warnings",
                                icon: "exclamationmark.triangle",
                                tint: LuttyTheme.warning,
                                style: .badge
                            )
                        }
                    }
                }
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    LuttyIconButton(
                        title: "Show in Finder",
                        systemImage: "folder",
                        detail: "Reveal \(title) in Finder.",
                        showsTitle: true
                    ) {
                        if !job.carouselSplitOutputs.isEmpty {
                            let existing = job.carouselSplitOutputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                            if !existing.isEmpty {
                                NSWorkspace.shared.activateFileViewerSelecting(existing)
                            } else if FileManager.default.fileExists(atPath: primaryURL.path) {
                                NSWorkspace.shared.activateFileViewerSelecting([primaryURL])
                            } else {
                                jobs.refreshDeliveryFileStates(for: job.id)
                            }
                        } else if FileManager.default.fileExists(atPath: job.destination.path) {
                            NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                        } else {
                            jobs.refreshDeliveryFileStates(for: job.id)
                        }
                    }
                    .luttyDisabled(reason: isMissing ? "The file has been moved or deleted." : nil, title: "Show in Finder")
                    if hasOutput {
                        ShareButton(urls: shareable)
                    }
                    if (hasFault || findingsCount > 0 || anyReplaced), let activityJob, !activityJob.deliveries.isEmpty {
                        LuttyIconButton(
                            title: "See Report",
                            systemImage: "doc.text.magnifyingglass",
                            detail: "Shows what was checked.",
                            showsTitle: true
                        ) {
                            jobs.requestShowDeliveryReport(for: job.id)
                        }
                    }
                }

            case .failed, .cancelled:
                Text(job.error ?? (job.status == .cancelled ? "Cancelled" : "Export failed"))
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(job.status == .failed ? LuttyTheme.error : LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    if job.grade != nil {
                        LuttyIconButton(
                            title: "Retry",
                            systemImage: "arrow.clockwise",
                            detail: "Run this export job again with its saved settings.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            workspace.retryExport(job.id)
                        }
                    }
                    if let remaining = job.remaining, job.status == .failed {
                        LuttyIconButton(
                            title: "Show in Finder",
                            systemImage: "folder",
                            detail: "Reveal the remaining file in Finder.",
                            showsTitle: true
                        ) {
                            NSWorkspace.shared.activateFileViewerSelecting([remaining])
                        }
                    }
                }
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
        .optionTooltip(title, detail: job.remaining?.path ?? primaryURL.path)
    }

    private func groupCard(groupID: UUID, jobs: [AppExportJob]) -> some View {
        let summary = workspace.exportGroupSummary(for: groupID)
        let title = summary?.name ?? jobs.first?.groupName ?? "Export"
        let isFinished = summary?.isFinished ?? jobs.allSatisfy { $0.status != .waiting && $0.status != .rendering }
        let doneJobs = jobs.filter { $0.status == .done }
        let failedJobs = jobs.filter { $0.status == .failed }
        let outputs = doneJobs.flatMap(workspace.exportActivityShareableOutputs)
        let hasRetryable = jobs.contains { ($0.status == .failed || $0.status == .cancelled) && $0.grade != nil }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if let summary {
                    Text(summary.statusText)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(summary.failedCount > 0 ? LuttyTheme.warning : LuttyTheme.secondary)
                }
            }

            if !isFinished {
                ProgressView(value: summary?.fraction ?? 0)
                    .accessibilityLabel("\(title) progress")
                LuttyIconButton(
                    title: "Cancel All",
                    systemImage: "xmark",
                    detail: "Stops every file not finished yet. Finished files stay.",
                    showsTitle: true
                ) {
                    workspace.cancelExportGroup(groupID)
                }
            } else {
                let activityJob = self.jobs.entries.first(where: { $0.id == groupID })
                let shareable = ShareButton.shareableOutputs(finished: !outputs.isEmpty, outputs: outputs) {
                    activityJob?.cachedDeliveredFileExists($0) ?? FileManager.default.fileExists(atPath: $0.path)
                }
                let hasOutput = !shareable.isEmpty
                let findingsCount = activityJob?.deliveryWarningCount
                    ?? doneJobs.flatMap(\.deliveries).reduce(0) { $0 + $1.warningCount }
                let hasFault = activityJob?.deliveryHasFault
                    ?? doneJobs.flatMap(\.deliveries).contains(where: \.hasFault)
                let hasTrackedDeliveries = !(activityJob?.deliveries.isEmpty ?? true)
                let isMissing = hasTrackedDeliveries ? (activityJob?.allDeliveredFilesMissing ?? false) : !hasOutput
                let anyMissing = hasTrackedDeliveries
                    ? (activityJob?.deliveries.contains(where: { $0.fileState == .missing }) ?? false)
                    : (!outputs.isEmpty && !hasOutput)
                let anyReplaced = activityJob?.hasReplacedDeliveredFile ?? false
                let totalBytes = doneJobs.compactMap(\.actualBytes).reduce(Int64(0), +)
                let groupSummaryLine: String? = {
                    var parts: [String] = []
                    if totalBytes > 0 {
                        parts.append("\(outputs.count) \(outputs.count == 1 ? "file" : "files") · \(totalBytes.formatted(.byteCount(style: .file)))")
                    }
                    if anyMissing {
                        parts.append("File moved or deleted")
                    } else if anyReplaced {
                        parts.append("File changed since it was checked")
                    } else if hasFault {
                        parts.append("The file has a fault. Export it again.")
                    } else if findingsCount > 0 {
                        parts.append(DeliveredFile.thingsToCheckPhrase(findingsCount))
                    }
                    return parts.isEmpty ? nil : parts.joined(separator: " · ")
                }()
                if let groupSummaryLine {
                    Text(groupSummaryLine)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(hasFault && !anyMissing && !anyReplaced ? LuttyTheme.error : LuttyTheme.secondary)
                }
                // The first few say enough; the rest are in Activity.
                ForEach(failedJobs.prefix(3)) { job in
                    Text("\(job.destination.lastPathComponent): \(job.error ?? "The export failed.")")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.error)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                if failedJobs.count > 3 {
                    Text("and \(failedJobs.count - 3) more")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    if !outputs.isEmpty {
                        LuttyIconButton(
                            title: "Show in Finder",
                            systemImage: "folder",
                            detail: "Selects the exported files.",
                            showsTitle: true
                        ) {
                            let existing = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                            if !existing.isEmpty {
                                NSWorkspace.shared.activateFileViewerSelecting(existing)
                            } else {
                                self.jobs.refreshDeliveryFileStates(for: groupID)
                            }
                        }
                        .luttyDisabled(reason: isMissing ? "The file has been moved or deleted." : nil, title: "Show in Finder")
                    }
                    if hasOutput {
                        ShareButton(urls: shareable)
                    }
                    if (hasFault || findingsCount > 0 || anyReplaced), let activityJob, !activityJob.deliveries.isEmpty {
                        LuttyIconButton(
                            title: "See Report",
                            systemImage: "doc.text.magnifyingglass",
                            detail: "Shows what was checked.",
                            showsTitle: true
                        ) {
                            self.jobs.requestShowDeliveryReport(for: groupID)
                        }
                    }
                    if hasRetryable {
                        LuttyIconButton(
                            title: "Retry",
                            systemImage: "arrow.clockwise",
                            detail: "Exports only the files that failed or were cancelled.",
                            prominent: !hasOutput,
                            showsTitle: true
                        ) {
                            workspace.retryFailedInExportGroup(groupID)
                        }
                    }
                }
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
    }
}

// MARK: - Reel Exports Summary Strip

private struct ReelLatestExportStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject var jobs: BackgroundJobs
    let activityExportCount: Int

    var body: some View {
        let activeReel = unify.exports.filter { $0.state.isActive }
        let mediaEntries = workspace.recentExportDeliveries
        let activeMedia = mediaEntries.filter(\.isActive)

        if activeReel.isEmpty && activeMedia.isEmpty && unify.exports.isEmpty && mediaEntries.isEmpty {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyRowNote("No exports in the queue yet.")
                    .accessibilityIdentifier("lutty.export.queue.empty")
                if activityExportCount > 0 {
                    OpenActivityExportsButton(count: activityExportCount) {
                        workspace.jobs.requestShowActivity(filter: .exports)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if !activeReel.isEmpty || !activeMedia.isEmpty {
                    ForEach(activeReel) { export in
                        reelExportCard(export)
                    }
                    ForEach(activeMedia) { entry in
                        MediaExportSummaryCard(entry: entry, workspace: workspace, jobs: jobs)
                    }
                } else if let latestReel = unify.exports.first {
                    reelExportCard(latestReel)
                } else if let latestMedia = mediaEntries.last {
                    MediaExportSummaryCard(entry: latestMedia, workspace: workspace, jobs: jobs)
                }

                OpenActivityExportsButton(count: activityExportCount) {
                    workspace.jobs.requestShowActivity(filter: .exports)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.export.queue.list")
        }
    }

    private func reelExportCard(_ export: UnifyWorkspace.Export) -> some View {
        let outputURL = export.output

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "film.stack")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text(outputURL.lastPathComponent)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if case .rendering = export.state {
                    Text("\(Int((export.fraction * 100).rounded()))%")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }

            switch export.state {
            case .preparing:
                Text("Reel · Preparing…")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Preparing Reel export")
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Stop this Reel export.",
                    showsTitle: true
                ) {
                    unify.cancelExport(export.id)
                }
                .accessibilityIdentifier("lutty.export.queue.reel.cancel")

            case .rendering:
                ProgressView(value: export.fraction)
                    .accessibilityLabel("Reel export progress")
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Stop this Reel export.",
                    showsTitle: true
                ) {
                    unify.cancelExport(export.id)
                }
                .accessibilityIdentifier("lutty.export.queue.reel.cancel")

            case .completed:
                let activityJob = jobs.entries.first(where: { $0.id == export.job })
                let shareable = ShareButton.shareableOutputs(finished: true, outputs: [outputURL]) {
                    activityJob?.cachedDeliveredFileExists($0) ?? FileManager.default.fileExists(atPath: $0.path)
                }
                let hasOutput = !shareable.isEmpty
                let findingsCount = activityJob?.deliveryWarningCount ?? (export.delivery?.warningCount ?? 0)
                let hasFault = activityJob?.deliveryHasFault ?? (export.delivery?.hasFault ?? false)
                let hasTrackedDeliveries = !(activityJob?.deliveries.isEmpty ?? true)
                let isMissing = hasTrackedDeliveries ? (activityJob?.allDeliveredFilesMissing ?? false) : !hasOutput
                let isReplaced = activityJob?.hasReplacedDeliveredFile ?? (export.delivery?.fileState == .replaced)
                let baseSummary = export.summary.map { "Reel · \($0)" } ?? "Reel · Done"
                let lineText: String = if isMissing {
                    "Reel · File moved or deleted"
                } else if isReplaced {
                    "Reel · File changed since it was checked"
                } else if hasFault {
                    "Reel · The file has a fault. Export it again."
                } else if findingsCount > 0 {
                    "\(baseSummary) · \(DeliveredFile.thingsToCheckPhrase(findingsCount))"
                } else {
                    baseSummary
                }
                Text(lineText)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(hasFault && !isMissing && !isReplaced ? LuttyTheme.error : LuttyTheme.secondary)
                    .lineLimit(2)
                if let notice = export.notice {
                    LuttyBanner(severity: .warning, message: notice, systemImage: "arrow.turn.down.right",
                                dismissal: .whileTrue("Goes when the export leaves the list."))
                }
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    LuttyIconButton(
                        title: "Show in Finder",
                        systemImage: "folder",
                        detail: "Reveal \(outputURL.lastPathComponent) in Finder.",
                        showsTitle: true
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                    }
                    .luttyDisabled(reason: isMissing ? "The file has been moved or deleted." : nil, title: "Show in Finder")
                    .accessibilityIdentifier("lutty.export.queue.reel.reveal")

                    if hasOutput {
                        ShareButton(urls: shareable)
                            .accessibilityIdentifier("lutty.export.queue.reel.share")
                    }
                    if (hasFault || findingsCount > 0 || isReplaced), let activityJob, !activityJob.deliveries.isEmpty {
                        LuttyIconButton(
                            title: "See Report",
                            systemImage: "doc.text.magnifyingglass",
                            detail: "Shows what was checked.",
                            showsTitle: true
                        ) {
                            jobs.requestShowDeliveryReport(for: export.job)
                        }
                    }
                }

            case .cancelled:
                Text("Reel · Cancelled")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)

            case .failed:
                // The banner beside Export says why and what to do.
                Text("Reel · Failed")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
        .optionTooltip(outputURL.lastPathComponent, detail: outputURL.path)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.queue.reel")
    }
}

// MARK: - Composite Exports Summary Strip

private struct CompositeLatestExportStrip: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject var jobs: BackgroundJobs
    let activityExportCount: Int

    var body: some View {
        let hasCompositeStatus = composite.isExporting || composite.lastExportURL != nil || composite.exportError != nil
        let mediaEntries = workspace.recentExportDeliveries
        let activeMedia = mediaEntries.filter(\.isActive)

        if !hasCompositeStatus && mediaEntries.isEmpty {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                LuttyRowNote("No exports in the queue yet.")
                    .accessibilityIdentifier("lutty.export.queue.empty")
                if activityExportCount > 0 {
                    OpenActivityExportsButton(count: activityExportCount) {
                        workspace.jobs.requestShowActivity(filter: .exports)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                if composite.isExporting || !activeMedia.isEmpty {
                    if composite.isExporting {
                        compositeCard
                    }
                    ForEach(activeMedia) { entry in
                        MediaExportSummaryCard(entry: entry, workspace: workspace, jobs: jobs)
                    }
                } else if hasCompositeStatus {
                    compositeCard
                } else if let latestMedia = mediaEntries.last {
                    MediaExportSummaryCard(entry: latestMedia, workspace: workspace, jobs: jobs)
                }

                OpenActivityExportsButton(count: activityExportCount) {
                    workspace.jobs.requestShowActivity(filter: .exports)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.export.queue.list")
        }
    }

    private var compositeCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            if composite.isExporting {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(composite.project.name)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(Int((composite.exportProgress * 100).rounded()))%")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
                ProgressView(value: composite.exportProgress)
                    .accessibilityLabel("Composite export progress")
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Stop the running Composite video export.",
                    showsTitle: true
                ) {
                    composite.cancelExport()
                }
                .accessibilityIdentifier("lutty.export.queue.composite.cancel")
            } else if composite.exportError != nil {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(composite.project.name)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                // The banner beside Export says why and what to do.
                Text("Composite · Failed")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .accessibilityIdentifier("lutty.export.queue.composite.error")
            } else if let url = composite.lastExportURL {
                let activityJob = composite.lastCompletedExportJobID.flatMap { id in
                    jobs.entries.first(where: { $0.id == id })
                }
                let shareable = ShareButton.shareableOutputs(finished: true, outputs: [url]) {
                    activityJob?.cachedDeliveredFileExists($0) ?? FileManager.default.fileExists(atPath: $0.path)
                }
                let hasOutput = !shareable.isEmpty
                let findingsCount = activityJob?.deliveryWarningCount ?? (composite.lastExportDelivery?.warningCount ?? 0)
                let hasFault = activityJob?.deliveryHasFault ?? (composite.lastExportDelivery?.hasFault ?? false)
                let hasTrackedDeliveries = !(activityJob?.deliveries.isEmpty ?? true)
                let isMissing = hasTrackedDeliveries ? (activityJob?.allDeliveredFilesMissing ?? false) : !hasOutput
                let isReplaced = activityJob?.hasReplacedDeliveredFile ?? (composite.lastExportDelivery?.fileState == .replaced)
                let fileBytes = activityJob?.attachment?.byteSize
                    ?? composite.lastExportDelivery?.record.report.bytes
                let baseLine = fileBytes.map { "Composite · Done · \($0.formatted(.byteCount(style: .file)))" } ?? "Composite · Done"
                let statusLine: String = if isMissing {
                    "Composite · File moved or deleted"
                } else if isReplaced {
                    "Composite · File changed since it was checked"
                } else if hasFault {
                    "Composite · The file has a fault. Export it again."
                } else if findingsCount > 0 {
                    "\(baseLine) · \(DeliveredFile.thingsToCheckPhrase(findingsCount))"
                } else {
                    baseLine
                }

                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(url.lastPathComponent)
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Text(statusLine)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(hasFault && !isMissing && !isReplaced ? LuttyTheme.error : LuttyTheme.secondary)

                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    LuttyIconButton(
                        title: "Show in Finder",
                        systemImage: "folder",
                        detail: "Reveal \(url.lastPathComponent) in Finder.",
                        showsTitle: true
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .luttyDisabled(reason: isMissing ? "The file has been moved or deleted." : nil, title: "Show in Finder")
                    .accessibilityIdentifier("lutty.export.queue.composite.reveal")

                    if hasOutput {
                        ShareButton(urls: shareable)
                            .accessibilityIdentifier("lutty.export.queue.composite.share")
                    }
                    if (hasFault || findingsCount > 0 || isReplaced),
                       let jobID = composite.lastCompletedExportJobID,
                       let activityJob,
                       !activityJob.deliveries.isEmpty {
                        LuttyIconButton(
                            title: "See Report",
                            systemImage: "doc.text.magnifyingglass",
                            detail: "Shows what was checked.",
                            showsTitle: true
                        ) {
                            jobs.requestShowDeliveryReport(for: jobID)
                        }
                    }
                }
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
        .optionTooltip(composite.project.name, detail: composite.lastExportURL?.path ?? "")
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.queue.composite")
    }
}

// MARK: - Open Activity Link

private struct OpenActivityExportsButton: View {
    let count: Int
    let action: () -> Void

    private var label: String {
        count > 0 ? "All Exports (\(count)) →" : "Open Activity →"
    }

    var body: some View {
        Button(label, action: action)
            .buttonStyle(LuttyLinkButtonStyle())
            .optionTooltip("Open Activity", detail: "View all active and finished exports in Activity.")
            .accessibilityIdentifier("lutty.export.queue.open-activity")
    }
}
