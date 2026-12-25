import AppKit
import LuttyCore
import SwiftUI
import LuttyComposite
import LuttyProject

/// Pinned UXP-2 primary action header for `.composite` projects, mounted directly above the inspector's scroll view.
struct CompositeExportPinnedHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var composite: CompositeWorkspace

    init(workspace: Workspace, composite: CompositeWorkspace) {
        self.workspace = workspace
        self.composite = composite
    }

    private var compositeSettings: CompositeExportSettings {
        workspace.activeProject?.exportConfiguration.composite ?? CompositeExportSettings()
    }

    private var lastShareableOutput: [URL] {
        guard let url = composite.lastExportURL else { return [] }
        return ShareButton.shareableOutputs(finished: true, outputs: [url])
    }

    var body: some View {
        let plan = workspace.compositeExportPlan()
        let shareable = lastShareableOutput
        let hasNotes = !workspace.compositePostNotesExportText(for: composite.project, settings: compositeSettings).isEmpty

        PrimaryActionHeader(
            title: compositeSettings.askDestinationEachTime ? "\(plan.actionTitle)…" : plan.actionTitle,
            systemImage: "square.and.arrow.up",
            shortcut: .quickExport,
            consequence: plan.consequenceLine,
            blockedReason: composite.exportBlockedReason(
                missingFiles: composite.missingSourceCount,
                openSources: {
                    workspace.openCompositeTab()
                    LuttySectionRegistry.open("record.composite.sources")
                },
                openPrivacyIssue: { issue in
                    workspace.openCompositeTab()
                    LuttySectionRegistry.open("record.composite.regions")
                    composite.goToPrivacyIssue(issue)
                }
            ),
            identifier: "lutty.export.primaryAction",
            running: composite.headerRunning
        ) {
            workspace.exportCurrentProject()
        }
        .banner { CompositeExportResultBanner(composite: composite) }
        .trailingActions {
            if !shareable.isEmpty {
                ExportLastDeliveryMenu(
                    workspace: workspace,
                    urls: shareable,
                    captionTitle: "Copy Description",
                    hasCaption: hasNotes,
                    onCopyCaption: { _ = workspace.copyProjectPostNotesToPasteboard(for: .composite) },
                    identifier: "lutty.export.composite.shareLast"
                )
            }
        }
    }
}

/// Dedicated Export inspector view for `.composite` (Talk & Composite) projects (Plan 103 §3.3).
///
/// Edits `composite.project.output` and `activeProject.exportConfiguration.composite` as one source of truth,
/// synchronised with `CompositePanel` and the unified `Export Queue`.
struct CompositeExportView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace
    @ObservedObject private var models: ModelStoreController
    @StateObject private var feedback = CopyFeedback()

    init(workspace: Workspace, record: RecordWorkspace, composite: CompositeWorkspace) {
        self.workspace = workspace
        self.record = record
        self.composite = composite
        _models = ObservedObject(wrappedValue: workspace.models)
    }

    @MainActor
    private final class CopyFeedback: ObservableObject {
        @Published var copiedDescription = false
        private var task: Task<Void, Never>?

        func flashDescription() {
            task?.cancel()
            copiedDescription = true
            task = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled else { return }
                self?.copiedDescription = false
            }
        }
    }

    private var compositeSettings: CompositeExportSettings {
        workspace.activeProject?.exportConfiguration.composite ?? CompositeExportSettings()
    }

    private enum DestinationChoice: String, CaseIterable, Hashable {
        case projectFolder = "Project Exports Folder"
        case customFolder = "Custom Folder"
    }

    private var destinationChoice: DestinationChoice {
        switch workspace.activeProject?.exportConfiguration.destination ?? .projectExportsFolder {
        case .projectExportsFolder, .besideSource: .projectFolder
        case .customFolder: .customFolder
        }
    }

    private var sourceURLs: [URL] {
        composite.project.sources.map { composite.resolvedURL(for: $0) }
    }

    private var missingSources: [CompositeSource] {
        composite.project.sources.filter { source in
            !FileManager.default.fileExists(atPath: composite.resolvedURL(for: source).path)
        }
    }

    var body: some View {
        let plan = workspace.compositeExportPlan()

        LuttyDisclosure(
            "Output Format",
            id: "export.composite.output",
            systemImage: "slider.horizontal.3",
            detail: outputDetail
        ) {
            outputSection
        }
        .resetAction(
            title: "Reset Composite Output",
            detail: "Puts canvas, frame rate, format, dynamic range and end of source back to how they started.",
            disabled: composite.isExporting || composite.project.output == CompositeOutputSettings()
        ) {
            composite.resetOutputSettings()
        }
        .task {
            await models.refreshIfNeeded()
        }

        LuttyDisclosure(
            "Name and Folder",
            id: "export.composite.destination",
            systemImage: "folder",
            detail: plan.destinationLabel
        ) {
            destinationSection(plan: plan)
        }

        LuttyDisclosure(
            "Before You Export",
            id: "export.composite.preflight",
            systemImage: "checkmark.shield",
            detail: preflightDetail,
            revealed: !composite.privacyIssues.isEmpty
        ) {
            preflightSection
        }

        LuttyDisclosure(
            "Post Notes",
            id: "export.composite.notes",
            systemImage: "text.quote",
            detail: notesDetail
        ) {
            postNotesSection
        }
        .resetAction(
            title: "Clear Post Notes",
            detail: "Clear the Composite video description.",
            disabled: compositeSettings.postDescription.isEmpty
        ) {
            workspace.updateActiveProjectExportConfiguration { config in
                config.composite.postDescription = ""
            }
        }

        if workspace.hasUnifiedExportQueueItems || composite.isExporting {
            LuttyDisclosure(
                "Recent Exports",
                id: "export.composite.queue",
                systemImage: "tray.full",
                detail: queueDetail,
                revealed: composite.isExporting
            ) {
                UnifiedExportQueueView(workspace: workspace)
            }
            .paletteTarget(.exportQueue)
        }
    }

    // MARK: - Video & Audio Output

    private var outputDetail: String {
        let out = composite.project.output
        let shortCodec: String = switch out.codec {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .hevc10: "HEVC 10-bit"
        case .proRes: "ProRes 422"
        case .proResHQ: "ProRes HQ"
        }
        return "\(out.height)p · \(out.frameRate.title) fps · \(shortCodec)"
    }

    private var audioMixSummary: String {
        let duck = Int(composite.project.audio.musicDuckDB.rounded())
        let audioCodec = composite.project.output.audioCodec == .pcm24 ? "PCM 24-bit" : "AAC \(composite.project.output.audioBitrate / 1000) kbps"
        return "\(audioCodec) · music \(duck) dB under speech"
    }

    @ViewBuilder
    private var outputSection: some View {
        LuttyPicker(
            "Canvas",
            selection: Binding(
                get: { CompositeCanvasPreset.matching(width: composite.project.output.width, height: composite.project.output.height) },
                set: { composite.setCanvasPreset($0) }
            ),
            choices: CompositeCanvasPreset.allCases.map { LuttyChoice($0, $0.rawValue) }
        )
        .optionTooltip("Canvas", detail: "The shape and size of the finished video. Your layouts rearrange to fit it.")
        .accessibilityIdentifier("lutty.export.composite.canvas")

        LuttyPicker(
            "Frame rate",
            selection: Binding(
                get: { composite.project.output.frameRate },
                set: { composite.setFrameRate($0) }
            ),
            choices: [
                LuttyChoice(FrameRate.rate24, "24 fps"),
                LuttyChoice(FrameRate.rate30, "30 fps"),
                LuttyChoice(FrameRate.rate60, "60 fps"),
            ]
        )
        .optionTooltip("Frame Rate", detail: "How smooth movement looks. Meetings and talks rarely need more than 30 fps, and 60 makes a larger file.")
        .accessibilityIdentifier("lutty.export.composite.fps")

        LuttyPicker(
            "Format",
            selection: Binding(
                get: { CompositeFormatPreset.matching(container: composite.project.output.container, codec: composite.project.output.codec) },
                set: { composite.setFormatPreset($0) }
            ),
            choices: CompositeFormatPreset.allCases.map { LuttyChoice($0, $0.rawValue) }
        )
        .optionTooltip("Format", detail: "MP4 suits sharing: H.264 plays on nearly everything, and HEVC makes a smaller file. ProRes is a large file for editing elsewhere.")
        .accessibilityIdentifier("lutty.export.composite.format")

        LuttyPicker(
            "Dynamic range",
            selection: Binding(
                get: { composite.project.output.dynamicRange },
                set: { composite.setDynamicRange($0) }
            ),
            choices: DynamicRange.allCases.map { LuttyChoice($0, $0.title) }
        )
        .optionTooltip("Dynamic Range", detail: "SDR looks the same on every screen. HLG keeps brighter highlights on HDR screens.")
        .accessibilityIdentifier("lutty.export.composite.dynamicRange")

        LuttyPicker(
            "End of source",
            selection: Binding(
                get: { composite.project.output.endPolicy },
                set: { composite.setEndPolicy($0) }
            ),
            choices: [
                LuttyChoice(SourceEndPolicy.holdLastFrame, "Hold Last Frame"),
                LuttyChoice(SourceEndPolicy.showBackground, "Show Background"),
            ]
        )
        .optionTooltip("End of Source", detail: "What shows when one recording ends before the others.")
        .accessibilityIdentifier("lutty.export.composite.endPolicy")

        LuttyValueRow("Audio mix", value: audioMixSummary)
            .optionTooltip("Audio Mix", detail: "How sound is saved, and how much music drops while someone speaks. Change the mix under Audio in Composite.")

        // The guides mark Instagram’s buttons on an upright picture, so other shapes have no use for them.
        if ExportSafeZoneOverlay.applies(to: CGSize(width: composite.project.output.width,
                                                    height: composite.project.output.height)) {
            LuttyDivider()
            ExportSafeZoneGuideControls(workspace: workspace, exportPreset: ExportSafeZoneOverlay.preset)
        }
    }

    // MARK: - Name and Folder

    @ViewBuilder
    private func destinationSection(plan: ProjectExportPlan) -> some View {
        let projectName = workspace.activeProject?.displayName ?? composite.project.name
        let folderURL = workspace.projectExportDestinationURL()

        LuttyFormRow("File name", field: true) {
            TextField(
                "File name",
                text: Binding(
                    get: { compositeSettings.filenameStem ?? "" },
                    set: { value in
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        workspace.updateActiveProjectExportConfiguration { config in
                            config.composite.filenameStem = trimmed.isEmpty ? nil : value
                        }
                    }
                ),
                prompt: Text(projectName)
            )
            .labelsHidden()
            .accessibilityLabel("Composite file name")
            .accessibilityIdentifier("lutty.export.composite.filenameStem")
            .optionTooltip("File Name", detail: "Lutty adds .\(composite.project.output.container == .mov ? "mov" : "mp4"). Leave it empty to use the project’s name.")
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
        .optionTooltip("Destination", detail: "Choose whether the Composite video writes to this project’s Exports folder or a custom folder.")
        .accessibilityIdentifier("lutty.export.composite.destinationPicker")

        Text(plan.destinationLabel)
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .foregroundStyle(LuttyTheme.primary)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .optionTooltip("Folder", detail: folderURL.path)
            .accessibilityIdentifier("lutty.export.composite.destinationLabel")

        if let example = plan.exampleFilename {
            Text("e.g. \(example)")
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .accessibilityIdentifier("lutty.export.composite.exampleFilename")
        }

        Toggle("Ask where to save each time", isOn: Binding(
            get: { compositeSettings.askDestinationEachTime },
            set: { value in
                workspace.updateActiveProjectExportConfiguration { $0.composite.askDestinationEachTime = value }
            }
        ))
        .optionTooltip(
            "Ask Where to Save Each Time",
            detail: "Open a Save dialog before every Composite export instead of writing straight to the configured destination folder."
        )
        .accessibilityIdentifier("lutty.export.composite.askDestination")

        Text(Workspace.exportCollisionRuleDescription)
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)

        HStack(spacing: 8) {
            LuttyIconButton(
                title: "Choose Folder…",
                systemImage: "folder",
                detail: "Pick a custom destination folder for this Composite project.",
                showsTitle: true,
                action: workspace.chooseExportFolder
            )
            .accessibilityIdentifier("lutty.export.composite.chooseFolder")

            if destinationChoice == .customFolder {
                LuttyIconButton(
                    title: "Use Project Default",
                    systemImage: "arrow.counterclockwise",
                    detail: "Return to the project’s default Exports folder.",
                    showsTitle: true
                ) {
                    workspace.setProjectExportDestination(.projectExportsFolder)
                }
                .accessibilityIdentifier("lutty.export.composite.resetDestination")
            }
        }
    }

    // MARK: - Before You Export

    private var preflightDetail: String {
        let missingCount = missingSources.count
        if missingCount > 0 {
            return "\(missingCount) missing"
        }
        let privacyCount = composite.privacyIssues.count
        if privacyCount > 0 {
            return "\(privacyCount) to check"
        }
        let scenes = composite.project.scenes.count
        return "\(scenes) \(scenes == 1 ? "scene" : "scenes") · \(CompositeWorkspace.shortTime(composite.duration))"
    }

    @ViewBuilder
    private var preflightSection: some View {
        let missing = missingSources
        let syncedCount = composite.audioSyncOutcomes.values.count { outcome in
            if case .synced = outcome { return true }
            return false
        }
        let syncStatus: String = {
            if !missing.isEmpty { return "\(missing.count) missing" }
            if syncedCount > 0 { return "\(syncedCount) synced by sound" }
            return composite.project.sources.isEmpty ? "No sources" : "Ready"
        }()
        let modelReport = workspace.modelPreflightReport(for: sourceURLs)

        VStack(alignment: .leading, spacing: 4) {
            LuttyValueRow("Scenes", value: "\(composite.project.scenes.count)").monospacedDigit()
            LuttyValueRow("Sources", value: "\(composite.project.sources.count)").monospacedDigit()
            LuttyValueRow("Files and sync", value: syncStatus)
            LuttyValueRow("Length", value: CompositeWorkspace.shortTime(composite.duration)).monospacedDigit()
        }
        .font(LuttyTheme.secondaryFont)

        if !missing.isEmpty {
            LuttyBanner(
                severity: .warning,
                message: missing.count == 1
                    ? "1 source file is missing. Find it in Sources, or remove that source."
                    : "\(missing.count) source files are missing. Find them in Sources, or remove those sources.",
                actionTitle: "Open Sources",
                action: {
                    workspace.openCompositeTab()
                    LuttySectionRegistry.open("record.composite.sources")
                },
                dismissal: .whileTrue("Clears when no source file is missing.")
            )
            .accessibilityIdentifier("lutty.export.composite.preflight.missingSources")
        }

        if let planError = composite.planError {
            LuttyBanner(severity: .warning, message: planError,
                        dismissal: .whileTrue("Clears when the project can be exported."))
                .accessibilityIdentifier("lutty.export.composite.preflight.planError")
        }

        if !composite.privacyIssues.isEmpty {
            let isEditing = composite.isEditingRegions
            let hasReviewable = composite.privacyIssues.contains { $0.kind == .needsReview || $0.kind == .uncheckedRange }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    LuttyGroupLabel("Privacy Check", detail: "\(composite.privacyIssues.count)")
                    Spacer(minLength: 0)
                    if !isEditing && hasReviewable {
                        Button("Keep All Covered") {
                            composite.keepAllPrivacyIssuesCovered()
                        }
                        .buttonStyle(LuttyButtonStyle())
                        .optionTooltip("Keep All Covered", detail: "Keeps every unchecked part covered. Never shows anything new.")
                    }
                }
                if isEditing {
                    Text("Finish editing regions to check privacy.")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                } else {
                    ForEach(composite.privacyIssues) { issue in
                        CompositePrivacyIssueRow(
                            issue: issue,
                            onGoTo: {
                                workspace.openCompositeTab()
                                LuttySectionRegistry.open("record.composite.regions")
                                composite.goToPrivacyIssue(issue)
                            },
                            onKeepCovered: (issue.kind == .needsReview || issue.kind == .uncheckedRange) ? {
                                composite.reviewPrivacyIssue(issue, action: .keepCovered)
                            } : nil,
                            onShowScreen: (issue.kind == .needsReview && issue.canShowScreen) ? {
                                composite.reviewPrivacyIssue(issue, action: .showScreen)
                            } : nil,
                            onConfirmCamera: (issue.kind == .needsReview && !issue.cameraOptions.isEmpty) ? { camID in
                                composite.confirmPrivacyIssueCamera(sourceID: camID, issue: issue)
                            } : nil,
                            onLookAgain: (issue.kind == .uncheckedRange || issue.kind == .missingRegions) ? {
                                workspace.openCompositeTab()
                                LuttySectionRegistry.open("record.composite.regions")
                                composite.lookAgainForPrivacyIssue(issue)
                            } : nil
                        )
                    }
                }
            }
            .accessibilityIdentifier("lutty.export.composite.preflight.privacyIssues")
        }

        if !modelReport.isReady {
            ModelPreflightHeaderBanner(report: modelReport) {
                workspace.downloadRequiredModels(from: modelReport)
            }
        }
    }

    // MARK: - Post Notes

    private var notesDetail: String? {
        let hasDesc = !compositeSettings.postDescription.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch (hasDesc, compositeSettings.includeChapterMarkers) {
        case (true, true): return "Description · Chapters"
        case (true, false): return "Description"
        case (false, true): return "Chapters"
        case (false, false): return nil
        }
    }

    @ViewBuilder
    private var postNotesSection: some View {
        let chaptersText = workspace.compositeChapterTimestampsText(for: composite.project)
        let combinedText = workspace.compositePostNotesExportText(for: composite.project, settings: compositeSettings)

        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Video description")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                TextEditor(text: Binding(
                    get: { compositeSettings.postDescription },
                    set: { value in
                        workspace.updateActiveProjectExportConfiguration { $0.composite.postDescription = value }
                    }
                ))
                .font(LuttyTheme.bodyFont)
                .scrollContentBackground(.hidden)
                .padding(6)
                .frame(minHeight: 74, maxHeight: 140)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .accessibilityLabel("Video description")
                .accessibilityIdentifier("lutty.export.composite.description")
            }

            Toggle("Include chapter timestamps from scene titles", isOn: Binding(
                get: { compositeSettings.includeChapterMarkers },
                set: { value in
                    workspace.updateActiveProjectExportConfiguration { $0.composite.includeChapterMarkers = value }
                }
            ))
            .optionTooltip(
                "Include Chapter Timestamps",
                detail: "Adds each scene’s start time and title, such as 0:00 Presenter, to the description."
            )
            .accessibilityIdentifier("lutty.export.composite.includeChapters")

            if compositeSettings.includeChapterMarkers && !chaptersText.isEmpty {
                Text(chaptersText)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                    .accessibilityIdentifier("lutty.export.composite.chaptersPreview")
            }

            LuttyIconButton(
                title: feedback.copiedDescription ? "Copied" : "Copy Description",
                systemImage: feedback.copiedDescription ? "checkmark" : "doc.on.doc",
                detail: "Copy the video description and chapter timestamps to the clipboard.",
                showsTitle: true
            ) {
                if workspace.copyProjectPostNotesToPasteboard(for: .composite) {
                    feedback.flashDescription()
                }
            }
            .disabled(combinedText.isEmpty)
            .accessibilityIdentifier("lutty.export.composite.copyDescription")

            Toggle("Save caption as a text file", isOn: Binding(
                get: { compositeSettings.writeCaptionSidecar },
                set: { value in
                    workspace.updateActiveProjectExportConfiguration { $0.composite.writeCaptionSidecar = value }
                }
            ))
            .optionTooltip(
                "Save Caption as a Text File",
                detail: "Puts the caption and alt text beside the exported file, with the same name and .txt at the end."
            )
            .accessibilityIdentifier("lutty.export.composite.writeCaptionSidecar")

            LuttyDivider()

            ExportPhoneAndPhotosHandoffStrip()
        }
    }

    private var queueDetail: String? {
        let count = workspace.unifiedExportQueueCount
        return count > 0 ? "\(count)" : nil
    }
}
