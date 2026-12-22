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
                activityExportCount: activityExportCount
            )
        } else if projectKind == .composite, let composite = workspace.loadedRecord?.composite {
            CompositeLatestExportStrip(
                workspace: workspace,
                composite: composite,
                activityExportCount: activityExportCount
            )
        } else {
            MediaLatestExportStrip(
                workspace: workspace,
                activityExportCount: activityExportCount
            )
        }
    }
}

// MARK: - Media Exports Summary Strip

private struct MediaLatestExportStrip: View {
    @ObservedObject var workspace: Workspace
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
                        MediaExportSummaryCard(entry: entry, workspace: workspace)
                    }
                } else if let latest = entries.last {
                    MediaExportSummaryCard(entry: latest, workspace: workspace)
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
        let shareable = ShareButton.shareableOutputs(finished: job.status == .done, outputs: outputs)
        let hasOutput = !shareable.isEmpty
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
                let sizeText = job.actualBytes.map { "Done · \($0.formatted(.byteCount(style: .file)))" } ?? "Done"
                HStack(spacing: 6) {
                    Text(sizeText)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    if !job.warnings.isEmpty {
                        LuttyStatusPill(
                            job.warnings.count == 1 ? "1 warning" : "\(job.warnings.count) warnings",
                            icon: "exclamationmark.triangle",
                            tint: LuttyTheme.warning,
                            style: .badge
                        )
                    }
                }
                HStack(spacing: 6) {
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
                            } else {
                                NSWorkspace.shared.activateFileViewerSelecting([primaryURL])
                            }
                        } else {
                            NSWorkspace.shared.activateFileViewerSelecting([job.destination])
                        }
                    }
                    .disabled(!hasOutput)
                    if hasOutput {
                        ShareButton(urls: shareable)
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
        let shareable = ShareButton.shareableOutputs(finished: isFinished && !outputs.isEmpty, outputs: outputs)
        let hasOutput = !shareable.isEmpty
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
                let totalBytes = doneJobs.compactMap(\.actualBytes).reduce(Int64(0), +)
                if totalBytes > 0 {
                    Text("\(outputs.count) \(outputs.count == 1 ? "file" : "files") · \(totalBytes.formatted(.byteCount(style: .file)))")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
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
                    if hasOutput {
                        LuttyIconButton(
                            title: "Show in Finder",
                            systemImage: "folder",
                            detail: "Selects the exported files.",
                            showsTitle: true
                        ) {
                            NSWorkspace.shared.activateFileViewerSelecting(shareable)
                        }
                        ShareButton(urls: shareable)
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
                        MediaExportSummaryCard(entry: entry, workspace: workspace)
                    }
                } else if let latestReel = unify.exports.first {
                    reelExportCard(latestReel)
                } else if let latestMedia = mediaEntries.last {
                    MediaExportSummaryCard(entry: latestMedia, workspace: workspace)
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
        let shareable = ShareButton.shareableOutputs(finished: export.state == .completed, outputs: [outputURL])
        let hasOutput = !shareable.isEmpty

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
                Text(export.summary.map { "Reel · \($0)" } ?? "Reel · Done")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(2)
                if let notice = export.notice {
                    LuttyBanner(severity: .warning, message: notice, systemImage: "arrow.turn.down.right")
                }
                HStack(spacing: 6) {
                    LuttyIconButton(
                        title: "Show in Finder",
                        systemImage: "folder",
                        detail: "Reveal \(outputURL.lastPathComponent) in Finder.",
                        showsTitle: true
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([outputURL])
                    }
                    .disabled(!hasOutput)
                    .accessibilityIdentifier("lutty.export.queue.reel.reveal")

                    if hasOutput {
                        ShareButton(urls: shareable)
                            .accessibilityIdentifier("lutty.export.queue.reel.share")
                    }
                }

            case .cancelled:
                Text("Reel · Cancelled")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)

            case .failed(let message):
                LuttyBanner(
                    severity: .warning,
                    message: message,
                    actionTitle: export.remaining != nil ? "Show in Finder" : nil,
                    action: export.remaining.map { remaining in
                        { NSWorkspace.shared.activateFileViewerSelecting([remaining]) }
                    }
                )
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
                        MediaExportSummaryCard(entry: entry, workspace: workspace)
                    }
                } else if hasCompositeStatus {
                    compositeCard
                } else if let latestMedia = mediaEntries.last {
                    MediaExportSummaryCard(entry: latestMedia, workspace: workspace)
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
            } else if let error = composite.exportError {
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
                LuttyBanner(severity: .warning, message: error)
                    .accessibilityIdentifier("lutty.export.queue.composite.error")
                LuttyIconButton(
                    title: "Retry",
                    systemImage: "arrow.clockwise",
                    detail: "Run the Composite video export again.",
                    prominent: true,
                    showsTitle: true
                ) {
                    workspace.exportCurrentProject()
                }
                .accessibilityIdentifier("lutty.export.queue.composite.retry")
            } else if let url = composite.lastExportURL {
                let shareable = ShareButton.shareableOutputs(finished: true, outputs: [url])
                let hasOutput = !shareable.isEmpty
                let fileBytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
                let statusLine = fileBytes.map { "Composite · Done · \($0.formatted(.byteCount(style: .file)))" } ?? "Composite · Done"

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
                    .foregroundStyle(LuttyTheme.secondary)

                HStack(spacing: 6) {
                    LuttyIconButton(
                        title: "Show in Finder",
                        systemImage: "folder",
                        detail: "Reveal \(url.lastPathComponent) in Finder.",
                        showsTitle: true
                    ) {
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    .disabled(!hasOutput)
                    .accessibilityIdentifier("lutty.export.queue.composite.reveal")

                    if hasOutput {
                        ShareButton(urls: shareable)
                            .accessibilityIdentifier("lutty.export.queue.composite.share")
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
