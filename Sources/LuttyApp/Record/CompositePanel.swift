import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyComposite

/// Pinned UXP-2 export readiness header for `CompositePanel`, mounted above the inspector scroll container by
/// `WorkspaceInspectorHost` so Export Composite and its consequence line survive every expanded state (`HCI-B7`).
@MainActor
struct CompositePrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace

    init(workspace: Workspace, record: RecordWorkspace, composite: CompositeWorkspace) {
        self.workspace = workspace
        self.record = record
        self.composite = composite
    }

    var body: some View {
        let plan = workspace.compositeExportPlan()
        let askEachTime = workspace.activeProject?.exportConfiguration.composite.askDestinationEachTime ?? false
        PrimaryActionHeader(
            title: askEachTime ? "\(plan.actionTitle)…" : plan.actionTitle,
            systemImage: "square.and.arrow.up",
            consequence: plan.consequenceLine,
            blockedReason: composite.exportBlockedReason(
                missingFiles: composite.missingSourceCount,
                openSources: { LuttySectionRegistry.open("record.composite.sources") },
                openPrivacyIssue: { workspace.showPrivacyIssue($0) }
            ),
            identifier: "lutty.composite.export",
            running: composite.headerRunning
        ) {
            workspace.exportCurrentProject()
        }
        .banner {
            CompositeExportResultBanner(composite: composite)
            if let notice = composite.notice {
                LuttyBanner(severity: composite.noticeSeverity, message: notice, dismissal: .dismiss(composite.dismissNotice))
                    .accessibilityIdentifier("lutty.composite.notice")
            }
        }
        .accessibilityIdentifier("lutty.composite.readinessHeader")
    }
}

extension CompositeWorkspace {
    var missingSourceCount: Int {
        project.sources.count { !FileManager.default.fileExists(atPath: resolvedURL(for: $0).path) }
    }

    /// Why the talk can't be exported yet, in the same words on Compose and Export. Nil when it can.
    func exportBlockedReason(
        missingFiles: Int,
        openSources: @escaping () -> Void,
        openPrivacyIssue: @escaping (CompositePrivacyIssue) -> Void
    ) -> PrimaryActionHeader.BlockedReason? {
        if missingFiles > 0 {
            return .init(
                message: missingFiles == 1 ? "1 source file is missing" : "\(missingFiles) source files are missing",
                detail: "Opens Sources. Select the missing source and choose Find File…, or remove it.",
                openFixingSection: openSources
            )
        }
        if project.sources.isEmpty {
            return .init(message: "Add sources to export", detail: "Opens Sources, where you add recordings, photos and sound.",
                         openFixingSection: openSources)
        }
        if plan == nil || duration <= 0 {
            return .init(message: planError == nil ? "Getting the timeline ready" : "Fix the problem under the preview to export")
        }
        if let blocker = exportPrivacyBlocker {
            return .init(
                message: blocker.message,
                detail: "Goes to the first part that needs checking.",
                openFixingSection: { openPrivacyIssue(blocker.firstIssue) }
            )
        }
        return nil
    }
}

/// How the last export went, under the button that started it. Compose and Export both use it.
@MainActor
struct CompositeExportResultBanner: View {
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        if composite.isExporting {
            EmptyView()
        } else if let error = composite.exportError {
            LuttyBanner(
                severity: .error,
                title: "Export stopped",
                message: "\(error) Your project is unchanged.",
                actionTitle: composite.retryLastExport == nil ? nil : "Try Again",
                action: composite.retryLastExport,
                dismissal: .dismiss(composite.dismissLastExportStatus)
            )
            .accessibilityIdentifier("lutty.composite.export.failed")
            .onAppear { composite.exportFailureShown() }
            Button("Choose Another Folder…", action: composite.presentExportVideoPanel)
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip("Choose Another Folder", detail: "Exports again to a folder and name you pick now.")
                .accessibilityIdentifier("lutty.composite.export.chooseFolder")
        } else if let output = composite.lastExportURL {
            LuttyBanner(
                title: "Exported \(output.lastPathComponent)",
                message: "In “\(output.deletingLastPathComponent().lastPathComponent)”.",
                systemImage: "checkmark.circle",
                actionTitle: "Show in Finder",
                action: composite.revealLastExport,
                dismissal: .dismiss(composite.dismissLastExportStatus)
            )
            .accessibilityIdentifier("lutty.composite.export.done")
        }
    }
}

/// Inspector sections for `Record › Composite` (Plan 80 Stage 1).
/// Every `LuttyDisclosure` ID uses the `"record.composite.*"` prefix registered in `LuttySectionRegistry`.
struct CompositePanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace

    @StateObject private var cardDraft = TitleCardDraft()

    @MainActor private final class TitleCardDraft: ObservableObject {
        @Published var card = CompositeTitleCard(title: "Title", date: "{date}")
        @Published var seconds = 3.0
        @Published var pushesRestLater = true
        @Published var editingExisting = true

        /// An empty title would add a card nobody can see.
        var finished: CompositeTitleCard {
            var copy = card
            if copy.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { copy.title = "Title" }
            return copy
        }
    }

    var body: some View {
        LuttyDisclosure("Sources", id: "record.composite.sources", systemImage: "tray.full",
                        detail: "\(composite.project.sources.count)") {
            sourcesContent
        }
        // Before there is anything to watch, the other sections would only show controls that do nothing.
        if composite.hasContent {
            LuttyDisclosure("Scene", id: "record.composite.scene", systemImage: "film.stack",
                            detail: composite.selectedScene.map { $0.name ?? composite.project.layout(forID: $0.layoutID)?.name ?? $0.layoutID } ?? "None") {
                sceneContent
            }
            .resetAction(title: "Reset Scene Layout",
                         detail: "Puts this scene’s layout back to how it started. Its sources and timing stay.",
                         disabled: composite.isPlaying || !composite.hasCustomizedActiveLayout) {
                composite.resetStudioLayoutToTemplate()
            }
            .sheet(item: $composite.lessonThemeSheet) { sheet in
                CompositeLessonThemeSheetHost(composite: composite, sheet: sheet)
            }
        }
        if composite.hasContent || composite.isEditingRegions || composite.isDetectingRegions {
            LuttyDisclosure("Regions", id: "record.composite.regions", systemImage: "viewfinder.rectangular",
                            detail: regionsSectionDetail,
                            busy: composite.isDetectingRegions,
                            revealed: composite.isEditingRegions) {
                CompositeRegionsSectionContent(composite: composite)
            }
            .paletteTarget(.compositeRegions)
        }
        LuttyDisclosure("Titles", id: "record.composite.titles", systemImage: "textformat",
                        detail: titlesSectionDetail) {
            titlesContent
        }
        if composite.hasContent {
            LuttyDisclosure("Chapters", id: "record.composite.chapters", systemImage: "bookmark",
                            detail: chaptersSectionDetail) {
                CompositeChaptersPanelContent(composite: composite)
            }
            LuttyDisclosure("Annotations", id: "record.composite.annotations", systemImage: "highlighter",
                            detail: annotationsSectionDetail) {
                CompositeAnnotationsPanelContent(composite: composite)
            }
            LuttyDisclosure("Audio", id: "record.composite.audio", systemImage: "waveform",
                            detail: audioSectionDetail) {
                audioContent
            }
            .resetAction(title: "Reset Composite Audio",
                         detail: "Restore default primary voice, levels, ducking and fades.",
                         disabled: composite.project.audio == CompositeAudioSettings()) {
                composite.resetAudioSettings()
            }
            LuttyDisclosure("Output", id: "record.composite.output", systemImage: "square.and.arrow.up",
                            detail: outputSectionDetail) {
                outputContent
            }
            .resetAction(title: "Reset Composite Output",
                         detail: "Restore default canvas size, frame rate, format, dynamic range and preview settings.",
                         disabled: composite.isExporting || composite.project.output == CompositeOutputSettings()) {
                composite.resetOutputSettings()
            }
            LuttyDisclosure("Layout Parts", id: "record.composite.layoutParts", systemImage: "square.3.layers.3d",
                            detail: selectedPartDetail) {
                layoutPartsContent
            }
            .resetAction(title: "Reset Part",
                         detail: "Puts the selected part back to how the layout started.",
                         disabled: composite.isPlaying
                             || !(composite.selectedStudioPartID.map { composite.hasCustomizedStudioPart($0) } ?? false)) {
                if let part = composite.selectedStudioPartID {
                    composite.resetStudioPartToTemplate(part)
                }
            }
        }
    }

    private var layoutPartsContent: some View {
        let studio = record.compositeStudioAdapter()
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            RecordLayoutPartsContent(studio: studio)
            LuttyDivider()
            LuttyGroupLabel("Style", detail: composite.selectedStudioPartID.map { studio.partName(for: $0) })
            RecordStylesContent(studio: studio)
        }
    }

    private var titlesSectionDetail: String {
        let count = composite.project.scenes.filter { $0.titleCard != nil || $0.layoutID == "title-card" }.count
        return count == 0 ? "None" : "\(count) \(count == 1 ? "card" : "cards")"
    }

    private var chaptersSectionDetail: String {
        let count = composite.project.marks.count
        return count == 0 ? "None" : "\(count)"
    }

    private var annotationsSectionDetail: String {
        let count = composite.project.annotations.count
        return count == 0 ? "None" : "\(count)"
    }

    private var audioSectionDetail: String {
        let duck = Int(composite.project.audio.musicDuckDB.rounded())
        return "Duck \(duck) dB"
    }

    private var outputSectionDetail: String {
        let out = composite.project.output
        return "\(out.width)×\(out.height) · \(out.frameRate.title) fps"
    }

    // MARK: - 1. Layouts, inside Scene

    private var layoutGrid: some View {
        let studio = record.compositeStudioAdapter()
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(CompositeLayout.builtIn, id: \.id) { layout in
                    layoutTile(layout)
                }
            }
            if !studio.userLayouts.isEmpty {
                LuttyTitleMenu(
                    "Saved Layouts",
                    systemImage: "rectangle.3.group",
                    fillsWidth: true,
                    detail: "Uses a layout you saved from Layout Parts."
                ) {
                    ForEach(studio.userLayouts, id: \.id) { saved in
                        Button {
                            studio.onSelectNamedLayout(saved)
                        } label: {
                            if studio.layout.id == saved.id {
                                Label(saved.name, systemImage: "checkmark")
                            } else {
                                Text(saved.name)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("lutty.composite.scene.savedLayouts")
            }
            lessonThemeControls
            LuttyRowNote("Pick a layout, or press its number, to switch at the playhead.")
        }
    }

    @ViewBuilder
    private var lessonThemeControls: some View {
        let savedThemes = composite.savedLessonThemes

        if let loadError = composite.lessonThemesLoadError {
            LuttyBanner(
                severity: .warning,
                title: "Saved themes can’t be read",
                message: FailureText.plain(loadError),
                dismissal: .whileTrue("Clears when the saved themes file can be read.")
            )
            .accessibilityIdentifier("lutty.composite.scene.lessonThemeError")
        }

        LuttyFormRow("Lesson theme", field: true) {
            LuttyTitleMenu(
                "Apply Theme",
                systemImage: "paintpalette",
                fillsWidth: true,
                detail: "Apply a saved lesson theme, or save this lesson’s look for future lessons without keeping recordings or words.",
                accessibilityLabel: "Lesson theme"
            ) {
                if !savedThemes.isEmpty {
                    Section("Apply Theme") {
                        ForEach(savedThemes) { saved in
                            Button {
                                composite.requestApplyLessonTheme(saved)
                            } label: {
                                Text("\(saved.name) — \(saved.theme.summary)")
                            }
                        }
                    }
                    Divider()
                }

                Button("Save as Theme…", systemImage: "square.and.arrow.down") {
                    composite.promptSaveLessonTheme()
                }
                .disabled(composite.lessonThemesLoadError != nil)

                if savedThemes.count == 1, let only = savedThemes.first {
                    Button("Rename…", systemImage: "pencil") {
                        composite.promptRenameLessonTheme(only)
                    }
                    .disabled(composite.lessonThemesLoadError != nil)

                    Button("Remove…", systemImage: "trash", role: .destructive) {
                        composite.promptRemoveLessonTheme(only)
                    }
                    .disabled(composite.lessonThemesLoadError != nil)
                } else if savedThemes.count > 1 {
                    Menu("Rename…") {
                        ForEach(savedThemes) { saved in
                            Button(saved.name) {
                                composite.promptRenameLessonTheme(saved)
                            }
                        }
                    }
                    .disabled(composite.lessonThemesLoadError != nil)

                    Menu("Remove…") {
                        ForEach(savedThemes) { saved in
                            Button(saved.name, role: .destructive) {
                                composite.promptRemoveLessonTheme(saved)
                            }
                        }
                    }
                    .disabled(composite.lessonThemesLoadError != nil)
                }
            }
            .accessibilityIdentifier("lutty.composite.scene.lessonTheme")
        }
        .onAppear { composite.refreshSavedLessonThemes() }
    }

    private func layoutTile(_ layout: CompositeLayout) -> some View {
        let isSelected = composite.activeLayoutID == layout.id
        return Button {
            composite.switchLayout(id: layout.id)
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topLeading) {
                    CompositeLayoutTileImage(
                        playback: composite.playback,
                        layout: layout,
                        scene: composite.selectedScene,
                        hasSources: !composite.project.sources.isEmpty
                    ) {
                        schematicPreview(for: layout)
                    }
                    Text("\(layout.number)")
                        .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                        .padding(3)
                }
                .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                Text(layout.name)
                    .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(4)
            .background { LuttyTheme.optionSurface(selected: isSelected, cornerRadius: LuttyTheme.fieldCornerRadius) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(layout.number). \(layout.name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .optionTooltip(layout.name, detail: "Uses this layout from the playhead on. At the start of a scene, it changes that whole scene.",
                       action: ShortcutAction(rawValue: "compositeLayout\(layout.number)"))
    }

    private var selectedPartDetail: String {
        guard let targetID = composite.selectedStudioPartID else {
            return "\(composite.activeEditableLayout.unifiedLayerOrder().count)"
        }
        return record.compositeStudioAdapter().partName(for: targetID)
    }

    private var regionsSectionDetail: String {
        if composite.isDetectingRegions {
            return "\(Int((composite.regionDetectionProgress * 100).rounded()))%"
        }
        if composite.regionsSectionBadgeCount > 0 {
            return "⚠ \(composite.regionsSectionBadgeCount)"
        }
        let count = composite.project.sources.filter { $0.region != nil }.count + composite.project.ignoreRegions.count
        return count > 0 ? "\(count)" : "None"
    }

    private func schematicPreview(for layout: CompositeLayout) -> some View {
        GeometryReader { geo in
            let frames = layout.resolvedFrames(
                canvasWidth: Double(geo.size.width),
                canvasHeight: Double(geo.size.height),
                origin: .topLeft,
                snapToPixels: false
            )
            ZStack(alignment: .topLeading) {
                Rectangle().fill(LuttyTheme.canvas)
                ForEach(Array(frames.enumerated()), id: \.offset) { _, entry in
                    let (slot, rect) = entry
                    let fillColor: Color = switch slot.role {
                    case .background: LuttyTheme.inspector
                    case .focus: LuttyTheme.accent.opacity(0.28)
                    case .secondary: LuttyTheme.accent.opacity(0.16)
                    case .camera: LuttyTheme.primary.opacity(0.32)
                    case .card: LuttyTheme.raised
                    }
                    RecordSlotShape(shape: slot.shape)
                        .fill(fillColor)
                        .overlay { RecordSlotShape(shape: slot.shape).stroke(LuttyTheme.divider, lineWidth: 0.75) }
                        .frame(width: max(2, rect.width), height: max(2, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
    }

    // MARK: - 2. Scene

    @ViewBuilder private var sceneContent: some View {
        if let scene = composite.selectedScene {
            let visualSources = allowedPickerVisualSources(preserving: [scene.focusSourceID, scene.secondarySourceID])
            let sourceChoices: [LuttyChoice<String>] = [LuttyChoice("", "Automatic")] + visualSources.map {
                LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0))
            }
            VStack(alignment: .leading, spacing: 10) {
                LuttyFormRow("Name", field: true) {
                    TextField("Scene name", text: Binding(
                        get: { scene.name ?? "" },
                        set: { value in
                            composite.updateSelectedScene("Rename Scene", joining: "sceneName") { s in
                                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                s.name = trimmed.isEmpty ? nil : trimmed
                            }
                        }
                    ))
                }
                layoutGrid

                LuttyPicker("Focus", selection: Binding(
                    get: { scene.focusSourceID ?? "" },
                    set: { id in
                        composite.updateSelectedScene("Set Focus Source") { s in
                            s.focusSourceID = id.isEmpty ? nil : id
                        }
                    }
                ), choices: sourceChoices)
                .optionTooltip("Focus", detail: "The recording shown largest in this scene. Automatic follows the layout.")

                LuttyPicker("Content", selection: Binding(
                    get: { scene.secondarySourceID ?? "" },
                    set: { id in
                        composite.updateSelectedScene("Set Content Source") { s in
                            s.secondarySourceID = id.isEmpty ? nil : id
                        }
                    }
                ), choices: sourceChoices)
                .optionTooltip("Content", detail: "The recording shown beside or behind the focus, such as your slides.")

                HStack(spacing: 6) {
                    LuttyPicker("Focus region", selection: Binding(
                        get: { CompositeFocusRegionPreset.matching(scene.focusRegion) },
                        set: { preset in
                            composite.updateSelectedScene("Set Focus Region") { s in
                                s.focusRegion = preset.rect
                            }
                        }
                    ), choices: CompositeFocusRegionPreset.allCases.map { LuttyChoice($0, $0.rawValue) })
                    .optionTooltip("Focus Region", detail: "Zooms into one part of the focus recording. Draw your own with the button beside this.")

                    LuttyIconButton(
                        title: "Zoom to Focus Region…",
                        systemImage: "viewfinder",
                        detail: "Draw the part to zoom into on the preview.",
                        prominent: composite.isEditingFocusRegion
                    ) {
                        if composite.isEditingFocusRegion {
                            composite.cancelFocusRegionEditing()
                        } else {
                            composite.enterFocusRegionEditing()
                        }
                    }
                    .accessibilityIdentifier("lutty.composite.scene.drawFocusRegion")
                }

                LuttyIconButton(
                    title: "Suggest Scenes",
                    systemImage: "sparkles",
                    detail: "Shows possible scene changes on the timeline. Nothing changes until you accept them.",
                    showsTitle: true
                ) {
                    composite.runSuggestScenes()
                }
                .disabled(composite.duration <= 0)
                .accessibilityIdentifier("lutty.composite.scene.suggestScenes")

                LuttyPicker("Transition in", selection: Binding(
                    get: {
                        if case .crossfade = scene.transitionIn { return "crossfade" }
                        return "cut"
                    },
                    set: { mode in
                        composite.updateSelectedScene("Change Scene Transition") { s in
                            s.transitionIn = mode == "crossfade" ? .crossfade(durationSeconds: 0.35) : .cut
                        }
                    }
                ), choices: [LuttyChoice("cut", "Cut"), LuttyChoice("crossfade", "Crossfade (0.35 s)")])
                .optionTooltip("Transition In", detail: "How this scene starts: at once, or by fading from the one before.")

                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: "Cut at Playhead",
                        systemImage: "scissors",
                        detail: "Split the current scene at the playhead.",
                        shortcut: .compositeCutScene,
                        showsTitle: true
                    ) {
                        composite.cutSceneAtPlayhead()
                    }
                    .disabled(composite.duration <= 0)

                    if composite.project.scenes.count > 1 {
                        LuttyIconButton(
                            title: "Delete",
                            systemImage: "trash",
                            detail: "Remove the selected scene from the timeline.",
                            role: .destructive,
                            showsTitle: true
                        ) {
                            composite.deleteScene(id: scene.id)
                        }
                    }
                }
            }
        } else {
            Text("No scene selected.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    // MARK: - 3. Sources

    private var sourcesContent: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                LuttyIconButton(
                    title: "Add Sources…",
                    systemImage: "plus",
                    detail: "Choose recordings, videos, photos or sound files.",
                    showsTitle: true
                ) {
                    composite.presentAddSourcesPanel()
                }
                LuttyIconButton(
                    title: "Split One Recording…",
                    systemImage: "viewfinder.rectangular",
                    detail: "For a video that shows the screen and the camera together. Lutty finds each part so you can lay them out again.",
                    showsTitle: true
                ) {
                    composite.presentNewFromSingleRecordingPanel()
                }
                if composite.isProbingSources || composite.isSyncingAudio {
                    ProgressView().controlSize(.small)
                }
            }

            if composite.project.sources.count >= 2 || !composite.suggestedRoleSourceIDs.isEmpty {
                LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                    if !composite.suggestedRoleSourceIDs.isEmpty {
                        LuttyIconButton(
                            title: "Accept All Roles",
                            systemImage: "checkmark.circle",
                            detail: "Lutty guessed what each file is. This keeps every guess.",
                            showsTitle: true
                        ) {
                            composite.acceptAllSuggestedRoles()
                        }
                        .accessibilityIdentifier("lutty.composite.sources.acceptAllRoles")
                    }
                    if composite.project.sources.count >= 2 {
                        LuttyIconButton(
                            title: composite.isSyncingAudio ? "Syncing…" : "Sync by Sound",
                            systemImage: "waveform.badge.magnifyingglass",
                            detail: "Align sources by matching shared sound. Sources without shared sound stay untouched.",
                            showsTitle: true
                        ) {
                            composite.runAudioSync()
                        }
                        .disabled(composite.isSyncingAudio)
                        .accessibilityIdentifier("lutty.composite.sources.syncAudio")
                    }
                }
            }

            if !composite.project.sources.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(composite.project.sources) { source in
                        sourceListRow(source)
                    }
                }
            }

            if let source = composite.selectedSource {
                LuttyDivider()
                LuttyValueRow("Selected", value: CompositeWorkspace.displayLabel(for: source))

                if !FileManager.default.fileExists(atPath: composite.resolvedURL(for: source).path) {
                    LuttyIconButton(
                        title: "Find File…",
                        systemImage: "magnifyingglass",
                        detail: "This file isn’t where it was. Choose where it is now, and your scenes stay as they are.",
                        showsTitle: true
                    ) {
                        workspace.findFile(of: source, in: composite)
                    }
                    .accessibilityIdentifier("lutty.composite.sources.findFile")
                }

                LuttyPicker("Role", selection: Binding(
                    get: { source.role },
                    set: { composite.setSourceRole(id: source.id, role: $0) }
                ), choices: CompositeSourceRole.allCases.map { LuttyChoice($0, CompositeWorkspace.roleTitle($0)) })
                .optionTooltip("Role", detail: "Tells Lutty what this recording shows, so each layout puts it in the right place.")

                LuttyValueRow("Offset", value: CompositeWorkspace.offsetText(source.offsetSeconds))

                let frameStep = composite.project.output.frameRate.frameDuration.seconds
                LuttyFlowLayout(spacing: 4, rowSpacing: 4) {
                    nudgeButton("−1 s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: -1.0) }
                    nudgeButton("−0.1 s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: -0.1) }
                    nudgeButton("−1 frame") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: -frameStep) }
                    nudgeButton("+1 frame") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: frameStep) }
                    nudgeButton("+0.1 s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: 0.1) }
                    nudgeButton("+1 s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: 1.0) }
                }

                HStack(spacing: 8) {
                    Button("Reset Offset") { composite.resetSourceOffset(id: source.id) }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(abs(source.offsetSeconds) < 0.0005)
                        .optionTooltip("Reset Offset", detail: "Starts this recording at the beginning again, with the offset at zero.")
                    Spacer(minLength: 0)
                    LuttyIconButton(
                        title: "Remove",
                        systemImage: "trash",
                        detail: "Takes this recording out of the project. The file stays where it is.",
                        role: .destructive,
                        showsTitle: true
                    ) {
                        composite.removeSource(id: source.id)
                    }
                }

                let sourceURL = composite.resolvedURL(for: source)
                let isVideoSource = MediaFormats.isVideo(sourceURL)
                let hasAudioTrack = isVideoSource || source.role.isAudioOnly
                if isVideoSource || MediaFormats.isStill(sourceURL) || source.role.isAudioOnly {
                    LuttyTitleMenu(
                        "Fix in Editor…",
                        systemImage: "slider.horizontal.3",
                        fillsWidth: true,
                        detail: "Opens this recording in Styles or Video. Back to Composite brings you here again."
                    ) {
                        Button("Styles › Look") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .looks)
                        }
                        Button("Styles › TouchUp") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .touchUp)
                        }
                        Button("Styles › Frame") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .picture)
                        }
                        Divider()
                        Button("Video › Edit") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .video)
                        }
                        .disabled(!isVideoSource)
                        Button("Video › Effects") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .videoEffects)
                        }
                        .disabled(!isVideoSource)
                        Button("Video › Audio") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .audio)
                        }
                        .disabled(!hasAudioTrack)
                    }
                    .accessibilityIdentifier("lutty.composite.sources.fixInEditor")
                }

                if source.role.isVisual && !source.isStillImage {
                    let profileChoices: [LuttyChoice<String>] = [LuttyChoice("auto", "Automatic")]
                        + InputProfile.videoProfiles.map { LuttyChoice($0.rawValue, $0.title) }
                    LuttyPicker("Colour profile", selection: Binding(
                        get: { source.inputProfile?.rawValue ?? "auto" },
                        set: { raw in
                            composite.setSourceInputProfile(
                                id: source.id,
                                profile: raw == "auto" ? nil : InputProfile(rawValue: raw)
                            )
                        }
                    ), choices: profileChoices)
                    .optionTooltip("Colour Profile", detail: "How this recording’s colours were captured. Change it if they look flat or too strong.")
                }

                if let pointerPath = source.pointerLogPath {
                    Label("Pointer log: \(URL(fileURLWithPath: pointerPath).lastPathComponent)",
                          systemImage: "cursorarrow.motionlines")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                }
            } else {
                LuttyRowNote("Click or drag camera, screen, slides, background, voice, or music files from the Media Tray below.")
            }
        }
    }

    private func sourceListRow(_ source: CompositeSource) -> some View {
        let selected = composite.selectedSource?.id == source.id
        let isMuted = composite.project.audio.sourceMuted[source.id] ?? source.audioMuted
        let isSuggestedRole = composite.isRoleSuggested(for: source.id)
        let roleTitle = CompositeWorkspace.roleTitle(source.role)
        let syncOutcome = composite.audioSyncOutcomes[source.id]
        let warning = source.region != nil ? composite.resolutionWarning(for: source.id) : nil

        return LuttyListRow(isSelected: selected, horizontalPadding: 8, verticalPadding: 6) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Button {
                        composite.selectedSourceID = source.id
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: CompositeWorkspace.roleSymbol(source.role))
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(CompositeWorkspace.displayLabel(for: source))
                                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .medium))
                                    .foregroundStyle(LuttyTheme.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(isSuggestedRole ? "\(roleTitle) · Suggested" : roleTitle)
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(isSuggestedRole ? LuttyTheme.accent : LuttyTheme.secondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    if isSuggestedRole {
                        Button("Accept") {
                            composite.acceptSuggestedRole(for: source.id)
                        }
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .accessibilityLabel("Accept \(roleTitle) for \(CompositeWorkspace.displayLabel(for: source))")
                        .optionTooltip("Accept \(roleTitle)", detail: "Lutty guessed this from the file. Choose another role below if it’s wrong.")
                    }

                    if let warning {
                        LuttyStatusPill(
                            String(format: "%.1f×", warning.scaleFactor),
                            icon: "exclamationmark.triangle.fill",
                            tint: LuttyTheme.warning
                        )
                        .optionTooltip("Shown Larger Than It Was Recorded", detail: warning.message)
                    }

                    if source.hasAudio || source.role.isAudioOnly {
                        Button {
                            composite.setSourceAudioEnabled(id: source.id, enabled: isMuted)
                        } label: {
                            Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(isMuted ? LuttyTheme.warning : LuttyTheme.secondary)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .optionTooltip(
                            isMuted ? "Unmute Source Audio" : "Mute Source Audio",
                            detail: isMuted ? "Restore this source’s audio in the composite." : "Silence this source’s audio in the composite."
                        )
                        .accessibilityLabel(isMuted ? "Unmute \(CompositeWorkspace.displayLabel(for: source))" : "Mute \(CompositeWorkspace.displayLabel(for: source))")
                    }
                }

                if let syncOutcome {
                    let isFailure = syncOutcome == .noSharedSound
                    Text(syncOutcome.displayText)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(isFailure ? LuttyTheme.warning : LuttyTheme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func nudgeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
            .buttonStyle(LuttyButtonStyle(compact: true))
            .optionTooltip("Move by \(label)", detail: "Moves this recording against the others, to bring picture and sound together.")
    }

    // MARK: - 4. Titles

    /// Visual sources selectable in scene Focus/Content and title-card pickers.
    /// When Hide Participants is on, excludes unconfirmed cameras and unapproved regions while keeping any currently selected ID.
    private func allowedPickerVisualSources(preserving selectedIDs: [String?]) -> [CompositeSource] {
        let kept = Set(selectedIDs.compactMap { $0 })
        return composite.project.sources.filter { source in
            guard source.role.isVisual else { return false }
            if kept.contains(source.id) { return true }
            if composite.project.hideIgnoredRegions {
                return CompositeRegions.isSourceAllowedWhenHidingOthers(
                    source,
                    in: composite.project,
                    baseDirectory: composite.baseDirectory
                )
            }
            return true
        }
    }

    private var titlesContent: some View {
        let selectedCard = composite.selectedScene?.titleCard
        let selectedBlurredID: String? = {
            if case let .blurredSource(id) = selectedCard?.background { return id }
            if case let .blurredSource(id) = cardDraft.card.background { return id }
            return nil
        }()
        let visualSources = allowedPickerVisualSources(preserving: [selectedBlurredID])

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if selectedCard != nil {
                LuttySegments(
                    title: "Title Card",
                    selection: $cardDraft.editingExisting,
                    choices: [
                        LuttyChoice(true, "This Card"),
                        LuttyChoice(false, "New Card"),
                    ],
                    showsTitle: true,
                    detail: { $0 ? "Changes the title card selected on the timeline." : "Sets up another title card to add." }
                )
            }

            if let selectedCard, cardDraft.editingExisting {
                CompositeTitleCardEditor(
                    card: Binding(
                        get: { composite.selectedScene?.titleCard ?? selectedCard },
                        set: { next in composite.updateSelectedTitleCard { $0 = next } }
                    ),
                    seconds: Binding(
                        get: { composite.selectedTitleCardSeconds ?? 3 },
                        set: composite.setSelectedTitleCardSeconds
                    ),
                    sources: visualSources
                )
            } else {
                CompositeTitleCardEditor(card: $cardDraft.card, seconds: $cardDraft.seconds, sources: visualSources)

                Toggle("Start everything else after it", isOn: $cardDraft.pushesRestLater)
                    .optionTooltip(
                        "Start Everything Else After It",
                        detail: "For a card added at the start. Turn this off to lay the card over the beginning of the recording instead."
                    )

                LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                    LuttyIconButton(
                        title: "Add at Start",
                        systemImage: "text.badge.plus",
                        detail: "Opens your talk with this card.",
                        showsTitle: true
                    ) {
                        addCard(atStart: true)
                    }
                    LuttyIconButton(
                        title: "Add at Playhead",
                        systemImage: "plus.rectangle",
                        detail: "Covers the recording with this card from the playhead. The sound carries on.",
                        showsTitle: true
                    ) {
                        addCard(atStart: false)
                    }
                }
            }

            LuttyRowNote("{date} becomes the date and {name} the project’s name.", font: LuttyTheme.captionFont)
        }
    }

    private func addCard(atStart: Bool) {
        composite.insertTitleCard(
            cardDraft.finished,
            atStart: atStart,
            durationSeconds: cardDraft.seconds,
            shiftTimeline: atStart && cardDraft.pushesRestLater
        )
    }

    // MARK: - 5. Audio (`Plan 113`)

    private var audioContent: some View {
        let audioSources = composite.project.sources.filter {
            ($0.hasAudio || $0.role == .voice || $0.role == .music) && !$0.isStillImage
        }
        let nonDuplicateVoiceCandidates = audioSources.filter {
            $0.role != .music && $0.audioDuplicateOfSourceID == nil
        }
        let primaryChoices: [LuttyChoice<String>] = [LuttyChoice("", "Automatic")]
            + nonDuplicateVoiceCandidates.map { LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0)) }

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel("Voice & Mix")
            LuttyPicker("Primary voice", selection: Binding(
                get: { composite.project.audio.primaryVoiceSourceID ?? "" },
                set: { composite.setPrimaryVoice(sourceID: $0.isEmpty ? nil : $0) }
            ), choices: primaryChoices)
            .optionTooltip(
                "Primary Voice",
                detail: "Choose the main speaking source used to drive automatic music ducking."
            )

            LuttyDivider()

            AudioDuckingAndFadesGroup(
                title: "Music Ducking & Fades",
                ducking: .decibels(
                    value: Binding(
                        get: { composite.project.audio.musicDuckDB },
                        set: { composite.setMusicDuckDB($0) }
                    ),
                    range: -30.0...0.0,
                    resetTo: -12.0,
                    tooltipDetail: "Automatically lower music sources by this amount while the primary voice is speaking."
                ),
                fadeIn: .init(
                    value: Binding(
                        get: { composite.project.audio.fadeInSeconds },
                        set: { composite.setFadeInSeconds($0) }
                    ),
                    range: 0.0...5.0,
                    resetTo: 0.0,
                    tooltipDetail: "Smoothly fade composite audio in at the start of the timeline (0–5 s)."
                ),
                fadeOut: .init(
                    value: Binding(
                        get: { composite.project.audio.fadeOutSeconds },
                        set: { composite.setFadeOutSeconds($0) }
                    ),
                    range: 0.0...5.0,
                    resetTo: 0.0,
                    tooltipDetail: "Smoothly fade composite audio out at the end of the timeline (0–5 s)."
                )
            )

            LuttyDivider()

            if audioSources.isEmpty {
                LuttyRowNote("No audio sources in this project.")
            } else {
                LuttyGroupLabel("Sources", detail: "\(audioSources.count)")
                ForEach(audioSources) { source in
                    audioSourceRow(source)
                }
            }
        }
    }

    private func audioSourceRow(_ source: CompositeSource) -> some View {
        let sourceName = CompositeWorkspace.displayLabel(for: source)
        let isDuplicate = source.audioDuplicateOfSourceID != nil
            && composite.project.source(forID: source.audioDuplicateOfSourceID!) != nil
        let isActiveVoice = composite.plan?.audioVoices.contains(where: { $0.sourceID == source.id }) == true
        let isSelected = composite.selectedSource?.id == source.id
        let level = composite.project.audio.sourceLevels[source.id] ?? source.audioGain

        return LuttyListRow(isSelected: isSelected, horizontalPadding: 8, verticalPadding: 6) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Toggle(sourceName, isOn: Binding(
                        get: { isActiveVoice },
                        set: { composite.setSourceAudioEnabled(id: source.id, enabled: $0) }
                    ))
                    .disabled(isDuplicate)
                    .optionTooltip(isActiveVoice ? "Leave Out This Sound" : "Use This Sound", detail: isDuplicate
                        ? "This is the same sound as another recording, so it’s left out to avoid an echo."
                        : "Chooses whether the finished video includes the sound of \(sourceName).")
                    Spacer(minLength: 4)
                    if isDuplicate {
                        LuttyStatusPill("Duplicate", tint: LuttyTheme.secondary)
                    } else {
                        if !isSelected && isActiveVoice {
                            Text("\(Int((level * 100).rounded()))%")
                                .font(LuttyTheme.captionFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        if source.role != .music {
                            Button("Clean Up") {
                                composite.requestFixSourceInEditor(source: source, targetPage: .audio)
                            }
                            .buttonStyle(LuttyButtonStyle(compact: true))
                            .accessibilityLabel("Clean up \(sourceName) in Video Audio")
                            .accessibilityIdentifier("lutty.composite.audio.cleanUp.\(source.id)")
                            .optionTooltip(
                                "Clean Up in Video › Audio",
                                detail: "Opens \(sourceName) in Video › Audio, where you can reduce noise and even out the volume. Back to Composite brings you here again."
                            )
                        }
                    }
                }
                if isSelected && isActiveVoice && !isDuplicate {
                    LuttySlider(
                        title: "Level",
                        value: Binding(
                            get: { level },
                            set: { composite.setSourceAudioLevel(id: source.id, level: $0) }
                        ),
                        range: 0.0...2.0,
                        step: 0.05,
                        readout: "\(Int((level * 100).rounded()))%",
                        resetTo: 1.0
                    )
                }
            }
        }
        .onTapGesture {
            composite.selectedSourceID = source.id
        }
        .accessibilityLabel(sourceName)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text("Select \(sourceName)")) {
            composite.selectedSourceID = source.id
        }
    }

    // MARK: - 6. Output (Plan 103 Decision D-10: concise canvas + synced Export link)

    private var outputContent: some View {
        let out = composite.project.output
        let formatLabel = CompositeFormatPreset.matching(container: out.container, codec: out.codec).rawValue

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyPicker("Canvas", selection: Binding(
                get: { CompositeCanvasPreset.matching(width: out.width, height: out.height) },
                set: { composite.setCanvasPreset($0) }
            ), choices: CompositeCanvasPreset.allCases.map { LuttyChoice($0, $0.rawValue) })
            .optionTooltip("Canvas", detail: "Switch canvas aspect ratio and resolution while composing scenes.")
            .accessibilityIdentifier("lutty.composite.output.canvas")

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(out.frameRate.title) fps · \(formatLabel) · \(out.dynamicRange.title)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.composite.output.summary")
                Spacer(minLength: 0)
                Button("Change in Export") {
                    workspace.page = .export
                    LuttySectionRegistry.open("export.composite.output")
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip("Change in Export", detail: "Opens Export, where you set frame rate, format, dynamic range, name and folder.")
                .accessibilityIdentifier("lutty.composite.output.fullExportSettings")
            }

            Toggle("Half-scale live preview", isOn: Binding(
                get: { out.halfScalePreview },
                set: { composite.setHalfScalePreview($0) }
            ))
            .optionTooltip("Half-Scale Preview",
                           detail: "Preview at half resolution while playing to keep frame rate smooth on 8 GB Macs. Paused frames and exports remain full resolution.")
            .accessibilityIdentifier("lutty.composite.output.halfScalePreview")
        }
    }
}

/// A layout tile's picture. A view of its own, so a new thumbnail doesn't re-evaluate the whole panel.
private struct CompositeLayoutTileImage<Schematic: View>: View {
    let playback: CompositePlaybackEngine
    let layout: CompositeLayout
    let scene: CompositeScene?
    let hasSources: Bool
    @ViewBuilder let schematic: Schematic

    var body: some View {
        if hasSources, let image = playback.layoutThumbnail(
            for: layout,
            size: CGSize(width: 128, height: 72),
            focusSourceID: scene?.focusSourceID,
            secondarySourceID: scene?.secondarySourceID,
            cameraSourceID: scene?.cameraSourceID,
            titleCard: scene?.titleCard
        ) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(16.0 / 9.0, contentMode: .fill)
                .frame(height: 48)
                .clipped()
        } else {
            schematic
                .frame(height: 48)
        }
    }
}
