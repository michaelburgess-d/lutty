import AppKit
import LuttyCore
import SwiftUI

/// Single unified export queue rendered inside `Export › Export Queue` (`export.queue`, Plan 103 §4.1).
///
/// Surfaces active and finished outputs across Media (`workspace.exportJobs`), Reel (`unify.exports`),
/// and Talk & Composite (`record.composite`), giving every finished output consistent
/// `Reveal in Finder`, `Share…`, `Save to Photos`, and `Copy Caption` actions.
struct UnifiedExportQueueView: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let projectKind = workspace.activeProject?.kind ?? .mediaEdit
        let hasMediaJobs = !workspace.exportJobs.isEmpty
        let hasUnifyJobs = projectKind == .reel && workspace.unifyLoaded && !workspace.unify.exports.isEmpty
        let composite = projectKind == .composite ? workspace.loadedRecord?.composite : nil
        let hasCompositeJob = composite.map { $0.isExporting || $0.lastExportURL != nil || $0.exportError != nil } ?? false

        if !hasMediaJobs && !hasUnifyJobs && !hasCompositeJob {
            LuttyRowNote("No exports in the queue yet.")
                .accessibilityIdentifier("lutty.export.queue.empty")
        } else {
            LazyVStack(alignment: .leading, spacing: 14) {
                if hasUnifyJobs {
                    UnifiedUnifyQueueSection(workspace: workspace, unify: workspace.unify)
                }

                if let composite, hasCompositeJob {
                    UnifiedCompositeQueueRow(workspace: workspace, composite: composite)
                }

                ForEach(mediaQueueEntries) { entry in
                    switch entry {
                    case .single(let job):
                        ExportJobRowView(job: job, workspace: workspace)
                    case let .carouselGroup(id, title, directory, jobs):
                        CarouselQueueGroupRow(
                            workspace: workspace,
                            groupID: id,
                            title: title,
                            directory: directory,
                            jobs: jobs
                        )
                    case let .exportSetGroup(id, jobs):
                        if let summary = workspace.exportGroupSummary(for: id) {
                            ExportGroupQueueCard(summary: summary, jobs: jobs, workspace: workspace)
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.export.queue.list")
        }
    }

    private enum MediaQueueEntry: Identifiable {
        case single(AppExportJob)
        case carouselGroup(id: UUID, title: String, directory: URL?, jobs: [AppExportJob])
        case exportSetGroup(id: UUID, jobs: [AppExportJob])

        var id: UUID {
            switch self {
            case .single(let job): job.id
            case let .carouselGroup(id, _, _, _): id
            case let .exportSetGroup(id, _): id
            }
        }
    }

    private var mediaQueueEntries: [MediaQueueEntry] {
        var entries: [MediaQueueEntry] = []
        var groupedIndices: [UUID: Int] = [:]
        for job in workspace.exportJobs {
            guard let groupID = job.groupID else {
                entries.append(.single(job))
                continue
            }
            if let existing = groupedIndices[groupID] {
                switch entries[existing] {
                case let .carouselGroup(id, title, directory, jobs):
                    entries[existing] = .carouselGroup(
                        id: id,
                        title: title,
                        directory: directory ?? job.groupDirectory,
                        jobs: jobs + [job]
                    )
                case let .exportSetGroup(id, jobs):
                    entries[existing] = .exportSetGroup(id: id, jobs: jobs + [job])
                case .single:
                    break
                }
            } else {
                groupedIndices[groupID] = entries.count
                if job.isExportSetGroup {
                    entries.append(.exportSetGroup(id: groupID, jobs: [job]))
                } else {
                    entries.append(.carouselGroup(
                        id: groupID,
                        title: job.groupTitle ?? job.destination.lastPathComponent,
                        directory: job.groupDirectory,
                        jobs: [job]
                    ))
                }
            }
        }
        return entries
    }
}

/// Observes `UnifyWorkspace` directly so Reel export progress and completion rows stay live.
private struct UnifiedUnifyQueueSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    private var hasReelCaption: Bool {
        let caption = workspace.activeProject?.exportConfiguration.reel.postCaption ?? ""
        return !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ForEach(unify.exports) { export in
            unifyExportRow(export)
        }
    }

    private func unifyExportRow(_ export: UnifyWorkspace.Export) -> some View {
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
                    .font(LuttyTheme.bodyFont.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                if !export.state.isActive {
                    LuttyIconButton(
                        title: "Dismiss",
                        systemImage: "xmark",
                        detail: "Remove this Reel export from the queue list."
                    ) {
                        unify.dismissExport(export.id)
                    }
                    .accessibilityIdentifier("lutty.export.queue.reel.dismiss")
                }
            }

            switch export.state {
            case .preparing:
                Text("Reel · Preparing…")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Preparing Reel export")
                LuttyIconButton(
                    title: "Cancel Export",
                    systemImage: "xmark",
                    detail: "Stop this Reel export.",
                    showsTitle: true
                ) {
                    unify.cancelExport(export.id)
                }
                .accessibilityIdentifier("lutty.export.queue.reel.cancel")

            case .rendering:
                Text("Reel · Rendering \(Int((export.fraction * 100).rounded()))%")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                ProgressView(value: export.fraction)
                    .accessibilityLabel("Reel export progress")
                LuttyIconButton(
                    title: "Cancel Export",
                    systemImage: "xmark",
                    detail: "Stop this Reel export.",
                    showsTitle: true
                ) {
                    unify.cancelExport(export.id)
                }
                .accessibilityIdentifier("lutty.export.queue.reel.cancel")

            case .completed:
                Text(export.summary.map { "Reel · \($0)" } ?? "Reel · Done")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                if let notice = export.notice {
                    LuttyBanner(severity: .warning, message: notice, systemImage: "arrow.turn.down.right")
                }
                PhotosExportActions(
                    photos: workspace.photos,
                    url: outputURL,
                    exportID: export.id,
                    jobs: workspace.jobs
                ) {
                    LuttyIconButton(
                        title: "Reveal in Finder",
                        systemImage: "folder",
                        detail: "Show \(outputURL.lastPathComponent) in Finder.",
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
                if hasReelCaption {
                    LuttyIconButton(
                        title: "Copy Caption",
                        systemImage: "doc.on.doc",
                        detail: "Copy the Reel caption from Post Notes to the clipboard.",
                        showsTitle: true
                    ) {
                        _ = workspace.copyProjectPostNotesToPasteboard(for: .reel)
                    }
                    .accessibilityIdentifier("lutty.export.queue.reel.copyCaption")
                }

            case .cancelled:
                Text("Reel · Cancelled")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)

            case .failed(let message):
                LuttyBanner(
                    severity: .warning,
                    message: message,
                    actionTitle: export.remaining != nil ? "Reveal in Finder" : nil,
                    action: export.remaining.map { remaining in
                        { NSWorkspace.shared.activateFileViewerSelecting([remaining]) }
                    }
                )
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
        .help(outputURL.path)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.queue.reel")
    }
}

/// Observes `CompositeWorkspace` directly so active and finished Composite exports stay live in the unified queue.
private struct UnifiedCompositeQueueRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var composite: CompositeWorkspace
    @StateObject private var photosKey = CompositePhotosSaveKey()

    @MainActor
    private final class CompositePhotosSaveKey: ObservableObject {
        var lastURL: URL?
        var exportID = UUID()

        func id(for url: URL) -> UUID {
            if lastURL != url {
                lastURL = url
                exportID = UUID()
            }
            return exportID
        }
    }

    private var hasCompositeNotes: Bool {
        let settings = workspace.activeProject?.exportConfiguration.composite ?? CompositeExportSettings()
        return !workspace.compositePostNotesExportText(for: composite.project, settings: settings).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if composite.isExporting {
                HStack(spacing: 6) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text(composite.project.name)
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(Int((composite.exportProgress * 100).rounded()))%")
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
                ProgressView(value: composite.exportProgress)
                    .accessibilityLabel("Composite export progress")
                LuttyIconButton(
                    title: "Cancel Export",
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
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Dismiss",
                        systemImage: "xmark",
                        detail: "Remove this Composite export error from the queue list."
                    ) {
                        composite.dismissLastExportStatus()
                        workspace.objectWillChange.send()
                    }
                    .accessibilityIdentifier("lutty.export.queue.composite.dismiss")
                }
                LuttyBanner(severity: .warning, message: error)
                    .accessibilityIdentifier("lutty.export.queue.composite.error")
                LuttyIconButton(
                    title: "Retry Export",
                    systemImage: "arrow.clockwise",
                    detail: "Run the Composite video export again.",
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
                        .font(LuttyTheme.bodyFont.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Dismiss",
                        systemImage: "xmark",
                        detail: "Remove this Composite export from the queue list."
                    ) {
                        composite.dismissLastExportStatus()
                        workspace.objectWillChange.send()
                    }
                    .accessibilityIdentifier("lutty.export.queue.composite.dismiss")
                }
                Text(statusLine)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)

                PhotosExportActions(
                    photos: workspace.photos,
                    url: url,
                    exportID: photosKey.id(for: url),
                    jobs: workspace.jobs
                ) {
                    LuttyIconButton(
                        title: "Reveal in Finder",
                        systemImage: "folder",
                        detail: "Show \(url.lastPathComponent) in Finder.",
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

                if hasCompositeNotes {
                    LuttyIconButton(
                        title: "Copy Description",
                        systemImage: "doc.on.doc",
                        detail: "Copy the Composite description and chapter timestamps to the clipboard.",
                        showsTitle: true
                    ) {
                        _ = workspace.copyProjectPostNotesToPasteboard(for: .composite)
                    }
                    .accessibilityIdentifier("lutty.export.queue.composite.copyDescription")
                }
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius) }
        .help(composite.lastExportURL?.path ?? composite.project.name)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.export.queue.composite")
    }
}
