import AppKit
import LuttyCore
import SwiftUI

/// Pinned UXP-2 primary action header for `.reel` projects, mounted directly above the inspector's scroll view.
struct ReelExportPinnedHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    init(workspace: Workspace, unify: UnifyWorkspace) {
        self.workspace = workspace
        self.unify = unify
    }

    private var reelSettings: ReelExportSettings {
        workspace.activeProject?.exportConfiguration.reel ?? ReelExportSettings()
    }

    private var lastCompletedOutput: [URL] {
        guard let latest = unify.exports.first(where: { $0.state == .completed }) else { return [] }
        return ShareButton.shareableOutputs(finished: true, outputs: [latest.output])
    }

    var body: some View {
        let plan = workspace.reelExportPlan()
        let blocked: PrimaryActionHeader.BlockedReason? = {
            if unify.isUpdating {
                let message: String = if case let .analyzing(done, total) = unify.status {
                    "Analysing \(min(done + 1, total)) of \(total)…"
                } else {
                    "Updating storyboard…"
                }
                return PrimaryActionHeader.BlockedReason(
                    message: message,
                    detail: "Wait for storyboard analysis to finish before exporting."
                )
            }
            if let reason = plan.blockedReason {
                return PrimaryActionHeader.BlockedReason(
                    message: reason,
                    detail: "Open Reel to add media or fix clip issues."
                ) {
                    workspace.openUnifyTab()
                    workspace.openInspectorSection("unify.reel")
                }
            }
            if !unify.canRender {
                return PrimaryActionHeader.BlockedReason(
                    message: "Add media in Reel to export",
                    detail: "Open Reel to build the Reel before exporting."
                ) {
                    workspace.openUnifyTab()
                    workspace.openInspectorSection("unify.reel")
                }
            }
            return nil
        }()

        let buttonTitle = reelSettings.askDestinationEachTime ? "\(plan.actionTitle)…" : plan.actionTitle
        let shareable = lastCompletedOutput
        let hasSourceClip = workspace.selection != nil

        PrimaryActionHeader(
            title: buttonTitle,
            systemImage: "square.and.arrow.up",
            consequence: plan.consequenceLine,
            blockedReason: blocked,
            identifier: "lutty.export.primaryAction",
            isBusy: unify.hasActiveExport || unify.isUpdating
        ) {
            workspace.exportCurrentProject()
        }
        .trailingActions {
            HStack(spacing: 6) {
                if !shareable.isEmpty {
                    ShareButton(urls: shareable, showsTitle: false)
                        .accessibilityIdentifier("lutty.export.reel.shareLast")
                }
                LuttyIconMenu(
                    title: "More Export Actions",
                    systemImage: "ellipsis",
                    detail: "Additional export actions for this Reel project."
                ) {
                    Button("Export Current Source Clip Only", systemImage: "doc.badge.arrow.up") {
                        _ = workspace.export(scope: .current)
                    }
                    .disabled(!hasSourceClip)
                    .accessibilityIdentifier("lutty.export.reel.exportCurrentClipOnly")
                }
                .accessibilityIdentifier("lutty.export.reel.moreActions")
            }
        }
    }
}

/// Dedicated Export inspector view for `.reel` (Unify) projects (Plan 103 §3.2).
///
/// Edits `unify.options` and `activeProject.exportConfiguration.reel` as one source of truth,
/// synchronised with `UnifyPanel` and the unified `Export Queue`.
struct ReelExportView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @StateObject private var feedback = CopyFeedback()

    @MainActor
    private final class CopyFeedback: ObservableObject {
        @Published var copiedCaption = false
        @Published var copiedAltText = false
        private var captionTask: Task<Void, Never>?
        private var altTask: Task<Void, Never>?

        func flashCaption() {
            captionTask?.cancel()
            copiedCaption = true
            captionTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                self?.copiedCaption = false
            }
        }

        func flashAltText() {
            altTask?.cancel()
            copiedAltText = true
            altTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                self?.copiedAltText = false
            }
        }
    }

    private var reelSettings: ReelExportSettings {
        workspace.activeProject?.exportConfiguration.reel ?? ReelExportSettings()
    }

    private var destinationChoice: DestinationChoice {
        switch workspace.activeProject?.exportConfiguration.destination ?? .projectExportsFolder {
        case .projectExportsFolder, .besideSource: .projectFolder
        case .customFolder: .customFolder
        }
    }

    private enum DestinationChoice: String, CaseIterable, Hashable {
        case projectFolder = "Project Exports Folder"
        case customFolder = "Custom Folder"
    }

    private var isReelFormatDefault: Bool {
        let defaults = UnifyOptions()
        return unify.options.canvas == defaults.canvas
            && unify.options.framing == defaults.framing
            && unify.options.fps == defaults.fps
            && unify.options.codec == defaults.codec
    }

    var body: some View {
        let plan = workspace.reelExportPlan()

        LuttyDisclosure(
            "Reel Format",
            id: "export.reel.format",
            systemImage: "film",
            detail: formatDetail
        ) {
            reelFormatSection
        }
        .resetAction(
            title: "Reset Reel Format",
            detail: "Restore default canvas, framing, frame rate and codec.",
            disabled: unify.hasActiveExport || isReelFormatDefault
        ) {
            let defaults = UnifyOptions()
            var next = unify.options
            next.canvas = defaults.canvas
            next.framing = defaults.framing
            next.fps = defaults.fps
            next.codec = defaults.codec
            unify.options = next
        }

        LuttyDisclosure(
            "Output & Destination",
            id: "export.reel.destination",
            systemImage: "folder",
            detail: plan.destinationLabel
        ) {
            destinationSection(plan: plan)
        }

        LuttyDisclosure(
            "Preflight & Summary",
            id: "export.reel.preflight",
            systemImage: "checkmark.shield",
            detail: preflightDetail
        ) {
            preflightSection
        }

        LuttyDisclosure(
            "Post Notes",
            id: "export.reel.notes",
            systemImage: "text.quote",
            detail: notesDetail
        ) {
            postNotesSection
        }
        .resetAction(
            title: "Clear Post Notes",
            detail: "Clear the Reel caption and alt text.",
            disabled: reelSettings.postCaption.isEmpty && reelSettings.postAltText.isEmpty
        ) {
            workspace.updateActiveProjectExportConfiguration { config in
                config.reel.postCaption = ""
                config.reel.postAltText = ""
            }
        }

        if workspace.hasUnifiedExportQueueItems || unify.hasActiveExport {
            LuttyDisclosure(
                "Export Queue",
                id: "export.reel.queue",
                systemImage: "tray.full",
                detail: queueDetail,
                revealed: unify.hasActiveExport
            ) {
                UnifiedExportQueueView(workspace: workspace)
            }
            .paletteTarget(.exportQueue)
        }
    }

    // MARK: - Reel Format

    private var compactCanvasTitle: String {
        switch unify.options.canvas {
        case .landscape1080: "16:9 1080p"
        case .landscape4K: "16:9 4K"
        case .portrait1080: "9:16 1080p"
        case .square1080: "1:1 1080p"
        case .portrait4x5: "4:5"
        }
    }

    private var formatDetail: String {
        let codec = unify.options.codec == .hevc ? "HEVC" : "H.264"
        return "\(compactCanvasTitle) · \(unify.options.fps) fps · \(codec)"
    }

    @ViewBuilder
    private var reelFormatSection: some View {
        LuttyPicker(
            "Canvas",
            selection: $unify.options.canvas,
            choices: UnifyOptions.Canvas.allCases.map { .init($0, $0.destinationTitle) }
        )
        .optionTooltip("Canvas", detail: "Choose the output aspect ratio and resolution for the exported Reel.")
        .accessibilityIdentifier("lutty.export.reel.canvas")

        LuttyPicker(
            "Framing",
            selection: $unify.options.framing,
            choices: [
                .init(.blurFill, "Blurred backdrop"),
                .init(.fill, "Fill and crop"),
                .init(.fit, "Black bars"),
            ]
        )
        .optionTooltip("Framing", detail: "How photos and clips with another aspect ratio fit the Reel canvas.")
        .accessibilityIdentifier("lutty.export.reel.framing")

        LuttyPicker(
            "Frame rate",
            selection: $unify.options.fps,
            choices: UnifyOptions.frameRates.map { .init($0, "\($0) fps") }
        )
        .optionTooltip("Frame Rate", detail: "Output frame rate for motion, transitions, and encoding (24, 25, 30 or 60 fps).")
        .accessibilityIdentifier("lutty.export.reel.fps")

        LuttyPicker(
            "Codec",
            selection: $unify.options.codec,
            choices: [.init(.h264, "H.264"), .init(.hevc, "HEVC")]
        )
        .optionTooltip("Codec", detail: "H.264 plays everywhere; HEVC produces smaller files at similar quality.")
        .accessibilityIdentifier("lutty.export.reel.codec")

        LuttyValueRow("Dynamic range", value: "SDR (Rec. 709)")
            .optionTooltip("Dynamic Range", detail: "Unify Reels export in standard Rec. 709 SDR for broad device compatibility.")

        if unify.options.recipe.letterbox {
            LuttyRowNote("Cinematic adds 2.39:1 widescreen bars on landscape canvases.")
        }
    }

    // MARK: - Output & Destination

    @ViewBuilder
    private func destinationSection(plan: ProjectExportPlan) -> some View {
        let projectName = workspace.activeProject?.displayName ?? "Reel"
        let folderURL = workspace.projectExportDestinationURL()

        LuttyFormRow("Filename", field: true) {
            TextField(
                "Filename stem",
                text: Binding(
                    get: { reelSettings.filenameStem ?? "" },
                    set: { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        workspace.updateActiveProjectExportConfiguration { config in
                            config.reel.filenameStem = trimmed.isEmpty ? nil : value
                        }
                    }
                ),
                prompt: Text(projectName)
            )
            .labelsHidden()
            .accessibilityLabel("Reel filename")
            .accessibilityIdentifier("lutty.export.reel.filenameStem")
            .optionTooltip("Reel Filename", detail: "Base name for the exported MP4 file. Leave blank to use the project name.")
        }

        LuttyPicker(
            "Destination",
            selection: Binding(
                get: { destinationChoice },
                set: { choice in
                    switch choice {
                    case .projectFolder:
                        workspace.setProjectExportDestination(.projectExportsFolder)
                    case .customFolder:
                        workspace.chooseExportFolder()
                    }
                }
            ),
            choices: [
                .init(.projectFolder, "Project Exports Folder"),
                .init(.customFolder, "Custom Folder"),
            ]
        )
        .optionTooltip("Destination", detail: "Choose whether the Reel writes to this project’s Exports folder or a custom folder.")
        .accessibilityIdentifier("lutty.export.reel.destinationPicker")

        Text(plan.destinationLabel)
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .foregroundStyle(LuttyTheme.primary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .help(folderURL.path)
            .accessibilityIdentifier("lutty.export.reel.destinationLabel")

        if let example = plan.exampleFilename {
            Text("e.g. \(example)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("lutty.export.reel.exampleFilename")
        }

        Toggle("Ask where to save each time", isOn: Binding(
            get: { reelSettings.askDestinationEachTime },
            set: { value in
                workspace.updateActiveProjectExportConfiguration { $0.reel.askDestinationEachTime = value }
            }
        ))
        .optionTooltip(
            "Ask Where to Save Each Time",
            detail: "Open a Save dialog before every Reel export instead of writing straight to the configured destination folder."
        )
        .accessibilityIdentifier("lutty.export.reel.askDestination")

        Text(Workspace.exportCollisionRuleDescription)
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 8) {
            LuttyIconButton(
                title: "Choose Folder…",
                systemImage: "folder",
                detail: "Pick a custom destination folder for this Reel project.",
                showsTitle: true,
                action: workspace.chooseExportFolder
            )
            .accessibilityIdentifier("lutty.export.reel.chooseFolder")

            if destinationChoice == .customFolder {
                LuttyIconButton(
                    title: "Use Project Default",
                    systemImage: "arrow.counterclockwise",
                    detail: "Return to the project’s default Exports folder.",
                    showsTitle: true
                ) {
                    workspace.setProjectExportDestination(.projectExportsFolder)
                }
                .accessibilityIdentifier("lutty.export.reel.resetDestination")
            }
        }
    }

    // MARK: - Preflight & Summary

    /// Matches `ProjectExportPlan`'s whole-second `m:ss` (or `h:mm:ss`) formatting so the pinned header
    /// consequence line and `Preflight & Summary` always display the exact same duration.
    private static func formattedDuration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = max(0, Int(seconds.rounded()))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let remainder = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }

    private var preflightDetail: String {
        let issueCount = unify.issues.count + (unify.soundtrackIssue != nil ? 1 : 0) + (unify.statusError != nil ? 1 : 0)
        if issueCount > 0 {
            return "\(issueCount) \(issueCount == 1 ? "issue" : "issues")"
        }
        if let plan = unify.plan {
            let shots = UnifyFormat.shotCount(in: plan)
            return "\(UnifyFormat.count(shots, "shot")) · \(Self.formattedDuration(plan.duration))"
        }
        return unify.selection.isEmpty ? "Empty" : "\(unify.selection.count) items"
    }

    @ViewBuilder
    private var preflightSection: some View {
        let shotCount = unify.plan.map(UnifyFormat.shotCount(in:)) ?? unify.selection.count
        let duration = unify.plan?.duration ?? 0
        let size = unify.options.canvas.size
        let soundtrackLabel: String = {
            if let issue = unify.soundtrackIssue { return "Issue: \(issue)" }
            if let track = unify.options.audio.soundtrack {
                return unify.options.audio.duck ? "\(track.lastPathComponent) (ducked)" : track.lastPathComponent
            }
            return "None"
        }()

        VStack(alignment: .leading, spacing: 4) {
            LuttyValueRow("Shots", value: UnifyFormat.count(shotCount, "shot")).monospacedDigit()
            LuttyValueRow("Total duration", value: Self.formattedDuration(duration)).monospacedDigit()
            LuttyValueRow("Canvas", value: "\(Int(size.width)) × \(Int(size.height)) · \(unify.options.fps) fps").monospacedDigit()
            LuttyValueRow("Soundtrack", value: soundtrackLabel)
        }
        .font(LuttyTheme.secondaryFont)

        if unify.options.canvas == .portrait1080 && duration > 90 {
            LuttyBanner(
                severity: .info,
                message: "This 9:16 Reel is over 90 seconds (\(Self.formattedDuration(duration))). Instagram Reels above 90 s may have reduced reach.",
                systemImage: "info.circle"
            )
            .accessibilityIdentifier("lutty.export.reel.preflight.durationHint")
        }

        if let mismatch = unify.activeOrientationMismatch {
            LuttyBanner(
                severity: .warning,
                message: "\(mismatch.mismatchedCount) of \(mismatch.totalCount) clips match \(mismatch.suggestedLabel) better than \(unify.options.canvas.shortDestinationTitle).",
                systemImage: "rectangle.portrait.rotate",
                actionTitle: "Switch Canvas",
                action: { unify.acceptOrientationMismatch(mismatch.suggestedCanvas) }
            )
            .accessibilityIdentifier("lutty.export.reel.preflight.orientation")
        }

        if let error = unify.statusError {
            LuttyBanner(
                severity: .warning,
                message: error,
                actionTitle: "Retry",
                action: { unify.retry() }
            )
            .accessibilityIdentifier("lutty.export.reel.preflight.statusError")
        }

        if !unify.issues.isEmpty {
            let count = unify.issues.count
            LuttyBanner(
                severity: .warning,
                message: "\(count) \(count == 1 ? "clip could" : "clips could") not be read. Retry or remove unreadable clips in Compose.",
                actionTitle: "Open Compose",
                action: {
                    workspace.openUnifyTab()
                    workspace.openInspectorSection("unify.reel")
                }
            )
            .accessibilityIdentifier("lutty.export.reel.preflight.missingClips")
        }

        if let soundtrackIssue = unify.soundtrackIssue {
            LuttyBanner(
                severity: .warning,
                message: soundtrackIssue,
                actionTitle: "Retry Soundtrack",
                action: unify.retrySoundtrack
            )
            .accessibilityIdentifier("lutty.export.reel.preflight.soundtrackIssue")
        }
    }

    // MARK: - Post Notes

    private var notesDetail: String? {
        let hasCaption = !reelSettings.postCaption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasAlt = !reelSettings.postAltText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch (hasCaption, hasAlt) {
        case (true, true): return "Caption · Alt text"
        case (true, false): return "Caption"
        case (false, true): return "Alt text"
        case (false, false): return nil
        }
    }

    @ViewBuilder
    private var postNotesSection: some View {
        let notes = PostNotes(caption: reelSettings.postCaption, altText: reelSettings.postAltText)
        let metrics = notes.metrics

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Caption")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    Spacer(minLength: 4)
                    Text("\(metrics.characterCount.formatted()) / 2,200 · \(metrics.hashtagCount) #")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(metrics.exceedsCaptionLimit || metrics.exceedsHashtagGuidance ? LuttyTheme.error : LuttyTheme.secondary)
                        .optionTooltip("Caption Limits", detail: "Instagram limit: 2,200 characters · 3–5 hashtags recommended (30 max).")
                }
                TextEditor(text: Binding(
                    get: { reelSettings.postCaption },
                    set: { value in
                        workspace.updateActiveProjectExportConfiguration { $0.reel.postCaption = value }
                    }
                ))
                .font(LuttyTheme.bodyFont)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 74, maxHeight: 140)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .accessibilityLabel("Reel caption")
                .accessibilityIdentifier("lutty.export.reel.caption")
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Alt Text")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    Spacer(minLength: 4)
                    Text("\(metrics.altTextCount.formatted()) / 1,000")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(metrics.exceedsAltTextLimit ? LuttyTheme.error : LuttyTheme.secondary)
                        .optionTooltip("Alt Text Limits", detail: "Keep alt text concise (~100 characters recommended; 1,000 max).")
                }
                TextEditor(text: Binding(
                    get: { reelSettings.postAltText },
                    set: { value in
                        workspace.updateActiveProjectExportConfiguration { $0.reel.postAltText = value }
                    }
                ))
                .font(LuttyTheme.bodyFont)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 48, maxHeight: 96)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .accessibilityLabel("Reel alt text")
                .accessibilityIdentifier("lutty.export.reel.altText")
            }

            HStack(spacing: 6) {
                LuttyIconButton(
                    title: feedback.copiedCaption ? "Copied" : "Copy Caption",
                    systemImage: feedback.copiedCaption ? "checkmark" : "doc.on.doc",
                    detail: "Copy the Reel caption to the clipboard.",
                    shortcut: .copyCaption,
                    showsTitle: true
                ) {
                    if workspace.copyProjectPostNotesToPasteboard(for: .reel) {
                        feedback.flashCaption()
                    }
                }
                .disabled(reelSettings.postCaption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("lutty.export.reel.copyCaption")

                LuttyIconButton(
                    title: feedback.copiedAltText ? "Copied" : "Copy Alt Text",
                    systemImage: feedback.copiedAltText ? "checkmark" : "text.bubble",
                    detail: "Copy the Reel alt text to the clipboard.",
                    showsTitle: true
                ) {
                    let trimmed = reelSettings.postAltText.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(trimmed, forType: .string)
                    workspace.status = "Alt text copied to clipboard."
                    feedback.flashAltText()
                }
                .disabled(reelSettings.postAltText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("lutty.export.reel.copyAltText")
            }

            Toggle("Write caption .txt sidecar", isOn: Binding(
                get: { reelSettings.writeCaptionSidecar },
                set: { value in
                    workspace.updateActiveProjectExportConfiguration { $0.reel.writeCaptionSidecar = value }
                }
            ))
            .optionTooltip(
                "Write Caption Sidecar",
                detail: "Writes a UTF-8 <stem>.txt sidecar file beside the exported Reel when caption or alt text is non-empty."
            )
            .accessibilityIdentifier("lutty.export.reel.writeCaptionSidecar")
        }
    }

    private var queueDetail: String? {
        let count = workspace.unifiedExportQueueCount
        return count > 0 ? "\(count)" : nil
    }
}
