import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify
import LuttyProject

@MainActor
struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var navigation = Navigation()
    @ObservedObject private var clipboard = EditClipboard.shared

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    @MainActor fileprivate final class Navigation: ObservableObject {
        @Published var settingsSection: SettingsSection
        @Published var windowNumber: Int?
        /// True only when the hosting window uses `.fullSizeContentView` outside native full screen,
        /// so left-bias traffic-light clearance is applied only when traffic lights actually overlap the content view.
        @Published var usesFullSizeContentView = false
        /// The last palette jump whose Settings section was applied, so a resubscription does not reapply it.
        var appliedJump: Int?

        init() {
            self.settingsSection = Self.restoredSettingsSection()
        }

        static func restoredSettingsSection() -> SettingsSection {
            guard let saved = LuttySettings.shared.lastSettingsSection else {
                return .interface
            }
            return SettingsSection.allCases.first {
                $0.identifierKey == saved || $0.rawValue == saved
            } ?? .interface
        }
    }

    private var pasteSpecialRequest: Binding<EditClipboard.SpecialRequest?> {
        Binding {
            guard let request = clipboard.special, request.windowNumber == navigation.windowNumber else { return nil }
            return request
        } set: { request in
            if request == nil, clipboard.special?.windowNumber == navigation.windowNumber {
                clipboard.special = nil
            }
        }
    }

    private var projectSettingsBinding: Binding<Bool> {
        Binding {
            workspace.projectSession.showingProjectSettings
        } set: { presented in
            workspace.projectSession.showingProjectSettings = presented
        }
    }

    /// Top clearance above the rail's first icon in windowed left-bias mode so macOS traffic-light buttons stay clear (`UX-134`).
    private static let leftBiasTrafficLightInset: CGFloat = 28

    /// In native full screen the rail's and inspector's backgrounds and dividers run under the top safe area to the
    /// top of the screen (plan 57); their buttons and masthead do not move. See `workspaceChromeBleed`.
    private var chromeBleed: Edge.Set { workspace.nativeFullscreen ? .top : [] }

    var body: some View {
        let _ = BodyCounts.note("WorkspaceView")
        let regions = workspace.columnRegions
        let showsHub = !workspace.hasActiveProject
        let isHubUtility = workspace.page == .settings || workspace.page == .help || workspace.page == .updates
        let effectiveShowsInspector = showsHub ? (isHubUtility && regions.showsInspector) : regions.showsInspector
        let isLeft = regions.side == .left
        let railSide: NavigationRail.Side = isLeft ? .left : .right
        let railTopInset: CGFloat = (isLeft && !workspace.nativeFullscreen && chromeBleed.contains(.top) && navigation.usesFullSizeContentView)
            ? Self.leftBiasTrafficLightInset : 0
        let recovery = [workspace.libraryRecoveryMessage].compactMap { $0 }
        let previewTray = workspace.ignoringSliderTicks { workspace.previewTrayModel(regions: regions) }
        // `InfoTrayHost` builds its own model; only a hidden Inspector folds the info into the Preview tray.
        let foldedInfo = (regions.showsRail && !effectiveShowsInspector && !showsHub)
            ? adjustedFoldedSummary(workspace.ignoringSliderTicks {
                workspace.infoTrayModel(recovery: recovery)
            }.foldedSummary) : nil
        GeometryReader { geometry in
            let inspectorWidth = regions.effectiveInspectorWidth(in: geometry.size.width)
            VStack(alignment: .leading, spacing: 0) {
                WorkspaceOuterLayout(side: regions.side, railWidth: LuttyTheme.railWidth) {
                    workspaceContent(regions: regions,
                                     showsHub: showsHub,
                                     isHubUtility: isHubUtility,
                                     effectiveShowsInspector: effectiveShowsInspector,
                                     inspectorWidth: inspectorWidth,
                                     windowWidth: geometry.size.width,
                                     windowHeight: geometry.size.height)
                    if regions.showsRail {
                        LuttyDivider(vertical: true)
                            .ignoresSafeArea(.container, edges: chromeBleed)
                        NavigationRail(workspace: workspace, side: railSide, topInset: railTopInset)
                            .devLabel("NavigationRail")
                            .zIndex(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    VStack(spacing: 8) {
                        OriginalLocationNoticeBanner(center: workspace.originalLocationNotices)
                        ExportSuccessBanner()
                    }
                }
                .overlay(alignment: isLeft ? .topLeading : .topTrailing) {
                    // With no inspector to cover, the guide lies over the edge where it would be.
                    if !effectiveShowsInspector {
                        ShortcutGuideFloat(model: workspace.shortcutGuide, place: .workspace)
                            .padding(isLeft ? .leading : .trailing, regions.showsRail ? LuttyTheme.railWidth + 1 : 0)
                    }
                }
                .overlay(alignment: .bottom) {
                    if !regions.showsRail {
                        FullScreenFailureNotice(notices: workspace.notices, onDismiss: workspace.dismissFailure)
                    }
                }
                .background {
                    if let profile = LuttyProfiler.active, let trace = workspace.profileTabRequest {
                        ProfileTabLayout(profiler: profile, page: workspace.page.automationName, trace: trace)
                            .allowsHitTesting(false)
                    }
                }
                // Split bottom trays (Plan 131): PreviewTray sits under Inspector + Rail and InfoTray sits under
                // Preview, swapping columns with `regions.side`.
                if regions.showsRail {
                    LuttyDivider()
                    bottomTrays(regions: regions,
                                showsHub: showsHub,
                                effectiveShowsInspector: effectiveShowsInspector,
                                previewTray: previewTray,
                                foldedInfo: foldedInfo,
                                recovery: recovery,
                                inspectorWidth: inspectorWidth,
                                windowWidth: geometry.size.width)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
        .overlay {
            if let reason = workspace.projectSession.editingPauseReason { ProjectEditingPause(reason: reason) }
        }
        .modifier(WorkspaceEnvironmentModifier(
            workspace: workspace,
            tutorials: workspace.tutorials,
            effectiveShowsInspector: effectiveShowsInspector,
            chromeBleed: chromeBleed,
            isLeft: isLeft
        ))
        .modifier(WorkspaceLifecycleModifier(
            workspace: workspace,
            navigation: navigation,
            settings: settings,
            pasteSpecialRequest: pasteSpecialRequest,
            projectSettingsBinding: projectSettingsBinding
        ))
    }

    @ViewBuilder
    private func bottomTrays(
        regions: LuttyCore.PreviewLayout.Regions,
        showsHub: Bool,
        effectiveShowsInspector: Bool,
        previewTray: PreviewTrayModel,
        foldedInfo: InfoAreaModel.FoldedSummary?,
        recovery: [String],
        inspectorWidth: CGFloat,
        windowWidth: CGFloat
    ) -> some View {
        if effectiveShowsInspector {
            let safeInspector = inspectorWidth.isFinite ? max(0, inspectorWidth) : 0
            let safeWindow = windowWidth.isFinite ? max(0, windowWidth) : (safeInspector + 1 + LuttyTheme.railWidth)
            let infoColumnWidth = min(max(0, safeWindow - 1), safeInspector + 1 + LuttyTheme.railWidth)
            let previewColumnWidth = max(0, safeWindow - infoColumnWidth - 1)
            HStack(spacing: 0) {
                if regions.side == .left {
                    previewTrayView(
                        regions: regions,
                        model: previewTray,
                        foldedInfo: nil,
                        availableWidth: infoColumnWidth,
                        isProjectHub: showsHub
                    )
                    .frame(width: infoColumnWidth)
                    .clipped()
                    LuttyDivider(vertical: true)
                    InfoTrayHost(
                        workspace: workspace,
                        recovery: recovery,
                        onTapMode: handleInfoModeTap,
                        onTapRecording: handleRecordingTap,
                        onRecoveryAction: handleRecoveryTap
                    )
                    .frame(width: previewColumnWidth)
                    .clipped()
                } else {
                    InfoTrayHost(
                        workspace: workspace,
                        recovery: recovery,
                        onTapMode: handleInfoModeTap,
                        onTapRecording: handleRecordingTap,
                        onRecoveryAction: handleRecoveryTap
                    )
                    .frame(width: previewColumnWidth)
                    .clipped()
                    LuttyDivider(vertical: true)
                    previewTrayView(
                        regions: regions,
                        model: previewTray,
                        foldedInfo: nil,
                        availableWidth: infoColumnWidth,
                        isProjectHub: showsHub
                    )
                    .frame(width: infoColumnWidth)
                    .clipped()
                }
            }
            .frame(width: safeWindow, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } else if showsHub {
            // Project Hub Home (Decision D-6, HCI-A12): render one unified full-width footer bar spanning
            // the window with "No project open" leading and the version trailing, inserting JobsStatusItem
            // right before the version whenever background jobs are active.
            let safeWindow = windowWidth.isFinite ? max(0, windowWidth) : 0
            HubFooterHost(
                workspace: workspace,
                jobs: workspace.jobs,
                recovery: recovery,
                availableWidth: safeWindow,
                onTapMode: handleInfoModeTap,
                onTapRecording: handleRecordingTap,
                onRecoveryAction: handleRecoveryTap,
                openJobSource: openJobSource
            )
            .frame(width: safeWindow, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
        } else {
            // OA-2: when Inspector is hidden, PreviewTray spans full width with folded Identity · Mode / Recovery.
            let safeWindow = windowWidth.isFinite ? max(0, windowWidth) : 0
            previewTrayView(
                regions: regions,
                model: previewTray,
                foldedInfo: foldedInfo,
                availableWidth: safeWindow,
                isProjectHub: false
            )
            .frame(width: safeWindow)
            .clipped()
        }
    }

    private func adjustedFoldedSummary(_ summary: InfoAreaModel.FoldedSummary) -> InfoAreaModel.FoldedSummary {
        guard let project = workspace.activeProject,
              project.kind == .reel || project.kind == .composite,
              [.media, .looks, .touchUp, .picture, .video, .videoEffects, .audio, .text].contains(workspace.page),
              !workspace.cullActive,
              let fileName = summary.identityName, !fileName.isEmpty else {
            return summary
        }
        var adjusted = summary
        adjusted.identityName = "\(project.displayName) (\(project.kind.displayName)) · Editing source clip: \(fileName)"
        return adjusted
    }

    private func previewTrayView(
        regions: LuttyCore.PreviewLayout.Regions,
        model: PreviewTrayModel,
        foldedInfo: InfoAreaModel.FoldedSummary?,
        availableWidth: CGFloat,
        isProjectHub: Bool
    ) -> some View {
        PreviewTrayHost(
            workspace: workspace,
            notices: workspace.notices,
            jobs: workspace.jobs,
            regions: regions,
            model: model,
            foldedInfo: foldedInfo,
            availableWidth: availableWidth,
            isProjectHub: isProjectHub,
            onTapRecording: handleRecordingTap,
            onRecoveryAction: handleRecoveryTap,
            openJobSource: openJobSource
        )
    }

    private func handleInfoModeTap() {
        if workspace.retouchEditing {
            workspace.endRetouch(resumeCrop: true)
        } else if workspace.brushEditing {
            workspace.endBrushing()
        } else if workspace.cropEditing {
            workspace.openInspectorSection("picture.crop")
        } else if workspace.isWorkflowGraphCanvasActive {
            workspace.exitWorkflowGraphMode()
        }
    }

    private func handleRecordingTap() {
        if workspace.loadedRecord?.statusTrayActiveRecordingStatus != nil {
            workspace.page = .record
            workspace.record.section = .capture
        } else if workspace.automation.isRecording {
            workspace.pauseWorkflowRecording()
        }
    }

    private func handleRecoveryTap() {
        if workspace.libraryRecoveryMessage != nil {
            workspace.openInspectorSection(workspace.missingFiles.isEmpty ? "media.library" : "media.missing")
        }
    }

    /// Routes every `BackgroundJob.SourceDestination` to its exact owning tab, section, and optional file (`UX-285`).
    private func openJobSource(_ destination: BackgroundJob.SourceDestination) {
        switch destination {
        case .models:
            workspace.perform(.openModels)
        case .workflowLastRun:
            workspace.openInspectorSection("workflows.lastRun")
        case .batchApply:
            workspace.openInspectorSection("batch.apply")
        case .mediaMoments:
            if let selection = workspace.selection, GradeEngine.isVideo(selection),
               workspace.activeTabPolicy.isVisible(.video) {
                workspace.openInspectorSection("media.moments")
            } else {
                workspace.openInspectorSection("media.library")
            }
        case .spatial(let projectID):
            guard workspace.activeProject?.id == projectID else { return }
            let selected = workspace.spatial.project == workspace.activeProject?.packageURL
                ? workspace.spatial.selected : nil
            workspace.showProject3D([])
            if let selected { workspace.spatial.select(selected) }
        case .mediaCull:
            workspace.setCullMode(true)
            workspace.openInspectorSection("media.cull")
        case .media, .photos:
            workspace.openInspectorSection("media.library")
        case .exportQueue:
            let queueSectionID: String = switch workspace.activeProject?.kind {
            case .reel: "export.reel.queue"
            case .composite: "export.composite.queue"
            case .mediaEdit, .stream, nil: "export.queue"
            }
            workspace.openInspectorSection(queueSectionID)
        case .picture(let file, let section):
            if let file, workspace.selection != file {
                workspace.chooseMedia(file, modifiers: [])
            }
            if let section, !section.isEmpty {
                if LuttySectionRegistry.entry(section) != nil {
                    workspace.openInspectorSection(section)
                } else {
                    switch section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                    case "mask", "smartmask", "smart mask", "masks":
                        workspace.openInspectorSection("styles.mask")
                    case "retouch":
                        workspace.page = .touchUp
                        workspace.openInspectorSection("picture.retouch")
                    case "depth":
                        workspace.page = .touchUp
                        workspace.openInspectorSection("picture.depth")
                    case "stabilisation", "stabilization":
                        workspace.page = .videoEffects
                        workspace.openInspectorSection("picture.stabilisation")
                    case "motion":
                        workspace.page = .videoEffects
                        workspace.openInspectorSection("video.frameProcessing")
                    case "moments":
                        workspace.page = .video
                        workspace.openInspectorSection("media.moments")
                    case "crop":
                        workspace.page = .picture
                        workspace.openInspectorSection("picture.crop")
                    case "geometry", "perspective":
                        workspace.page = .picture
                        workspace.openInspectorSection("picture.perspective")
                    default:
                        workspace.page = .picture
                        workspace.showLayoutRegion(.inspector)
                    }
                }
            } else {
                workspace.page = .picture
                workspace.showLayoutRegion(.inspector)
            }
        case .unify:
            workspace.openInspectorSection("unify.reel")
        case .recordCapture:
            workspace.record.section = .capture
            workspace.openInspectorSection("record.recording")
        case .recordComposite:
            workspace.openCompositeTab()
            LuttySectionRegistry.open("record.composite.output")
            workspace.showLayoutRegion(.inspector)
        case .generation:
            workspace.openInspectorSection("generation.jobs")
        }
    }

    /// Every tab has the same preview column: its own content on top and one shared tray at the bottom. The tray
    /// is created here, once, outside the per-tab content, so it is the same view on every tab and keeps its
    /// place, scroll position and the playhead. Each tab's `LuttyWorkspaceSplit` leaves the tray's space empty
    /// under its content; the inspector keeps the full height. Hiding the inspector (`LayoutPreferences.inspector`,
    /// Expand Preview below the preview) gives its width to the column on every tab; the rail stays.
    private func workspaceContent(
        regions: LuttyCore.PreviewLayout.Regions,
        showsHub: Bool,
        isHubUtility: Bool,
        effectiveShowsInspector: Bool,
        inspectorWidth: CGFloat,
        windowWidth: CGFloat,
        windowHeight: CGFloat
    ) -> some View {
        GeometryReader { geometry in
            let columnWidth: CGFloat = if showsHub && !effectiveShowsInspector {
                geometry.size.width
            } else {
                regions.columnWidth(in: geometry.size.width, inspectorWidth: inspectorWidth)
            }
            let timelineLanesHeight: CGFloat? = if !showsHub && regions.showsLanes {
                switch regions.transport {
                case .clip:
                    workspace.ignoringSliderTicks {
                        WorkspaceTray.requiredTimelineLanesHeight(
                            for: workspace,
                            windowHeight: windowHeight,
                            showsMoments: regions.showsMomentsLane
                        )
                    }
                case .storyboard:
                    UnifyNLETimelineView.measuredLanesHeight(for: workspace.unify)
                default:
                    nil
                }
            } else {
                nil
            }
            let extraTrayHeight: CGFloat = showsHub ? 0 : workspace.ignoringSliderTicks {
                WorkspaceTray.requiredExtraTrayHeight(for: workspace, showsLanes: regions.showsLanes)
            }
            let layout = regions.measured(
                in: CGSize(width: columnWidth, height: geometry.size.height),
                timelineLanesHeight: timelineLanesHeight,
                extraTrayHeight: extraTrayHeight
            )
            ZStack(alignment: regions.side == .left ? .bottomTrailing : .bottomLeading) {
                tabContent(layout: layout,
                           showsHub: showsHub,
                           isHubUtility: isHubUtility,
                           inspectorWidth: inspectorWidth,
                           windowWidth: windowWidth)
                    .environment(\.workspaceLayoutContext, WorkspaceLayoutContext(layout: layout, trayReserved: showsHub))
                    .frame(width: geometry.size.width, height: geometry.size.height)
                if !showsHub && layout.showsTray {
                    WorkspaceTray(
                        workspace: workspace,
                        layout: layout,
                        columnWidth: columnWidth,
                        windowHeight: windowHeight
                    )
                    .frame(width: columnWidth, height: layout.trayHeight)
                    .devLabel("WorkspaceTray")
                }
            }
        }
    }

    private func tabContent(
        layout: LuttyCore.PreviewLayout,
        showsHub: Bool,
        isHubUtility: Bool,
        inspectorWidth: CGFloat,
        windowWidth: CGFloat
    ) -> some View {
        LuttyWorkspaceSplit(
            width: inspectorWidth,
            page: workspace.page,
            windowWidth: windowWidth,
            showsInspector: showsHub ? isHubUtility : nil
        ) {
            WorkspaceColumnHost(workspace: workspace, automation: workspace.automation, layout: layout)
                .undoNoticeBanner(LayoutUndoNotices.shared)
        } inspector: {
            editorControls
        }
        .background {
            // Project Hub, Settings, Help, Record, Batch, AI Generation, Workflows, and Reel/Composite Export may
            // have no live Viewer or MultiPreview to signal capture readiness; mount the probe only in those cases
            // so `--backend window` never finishes before Viewer renders its first frame.
            let isCompositionExport = workspace.page == .export
                && (workspace.activeProject?.kind == .reel || workspace.activeProject?.kind == .composite)
            let needsCaptureProbe = showsHub
                || workspace.page == .record
                || workspace.isCompositeActive
                || isCompositionExport
                || workspace.collectionsActive
                || workspace.clipsActive
                || workspace.isWorkflowGraphCanvasActive
                || (!workspace.multiPreviewEffective
                    && [.settings, .help, .updates, .batch, .generation, .automation].contains(workspace.page)
                    && (workspace.selection == nil || workspace.showingGenerationJobPreview))
            if workspace.awaitingCapture && needsCaptureProbe {
                SettingsCaptureProbe(workspace: workspace)
            }
        }
    }

    /// The inspector's content for the current tab. Each panel's developer label sits just above it, in the gap
    /// under the masthead, so it does not cover the panel's first row.
    @ViewBuilder private var editorControls: some View {
        switch workspace.page {
        case .media:
            MediaPanel(workspace: workspace).devLabel("MediaPanel", .above)
        case .looks:
            StylesPanel(workspace: workspace).devLabel("StylesPanel", .above)
        case .touchUp:
            TouchUpPanel(workspace: workspace).devLabel("TouchUpPanel", .above)
        case .picture:
            PicturePanel(workspace: workspace).devLabel("PicturePanel", .above)
        case .video:
            VideoEditPanel(workspace: workspace).devLabel("VideoEditPanel", .above)
        case .videoEffects:
            VideoEffectsPanel(workspace: workspace).devLabel("VideoEffectsPanel", .above)
        case .audio:
            AudioPanel(workspace: workspace).devLabel("AudioPanel", .above)
        case .text:
            TextPanel(workspace: workspace).devLabel("TextPanel", .above)
        case .export:
            ExportPanel(workspace: workspace).devLabel("ExportPanel", .above)
        case .unify:
            if workspace.composeSection == .composite {
                CompositePanel(workspace: workspace, record: workspace.record, composite: workspace.record.composite)
                    .devLabel("CompositePanel", .above)
            } else {
                UnifyPanel(workspace: workspace, unify: workspace.unify).devLabel("UnifyPanel", .above)
            }
        case .batch:
            BatchPanel(workspace: workspace).devLabel("BatchPanel", .above)
        case .generation:
            GenerationPanel(workspace: workspace, model: workspace.generation) {
                // Choose Models opens Settings ▸ AI.
                LuttySettingsFocusBus.shared.clearSearchFilter()
                navigation.settingsSection = .ai
                workspace.page = .settings
            }
            .devLabel("GenerationPanel", .above)
        case .automation:
            AutomationPanel(workspace: workspace, automation: workspace.automation, showsPinnedHeader: false)
                .devLabel("AutomationPanel", .above)
        case .settings:
            LuttySettingsPanel(section: $navigation.settingsSection, generation: workspace.generation,
                               placeNames: workspace.placeNames,
                               loadsModels: !workspace.isCaptureSession,
                               layout: workspace.layoutAdapter,
                               models: workspace.models)
                .devLabel("LuttySettingsPanel", .above)
        case .help:
            // Help's left-hand column is the shared preview and tray; the tutorials and their feedback are here.
            TutorialPanel(workspace: workspace).devLabel("TutorialPanel", .above)
        case .updates:
            UpdatesPanel(workspace: workspace).devLabel("UpdatesPanel", .above)
        case .record:
            RecordPanel(workspace: workspace, record: workspace.record).devLabel("RecordPanel", .above)
        }
    }
}

/// Theme styling, tutorial/palette overlays, and environment values for `WorkspaceView`.
@MainActor
private struct WorkspaceEnvironmentModifier: ViewModifier {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    let effectiveShowsInspector: Bool
    let chromeBleed: Edge.Set
    let isLeft: Bool

    func body(content: Content) -> some View {
        content
            .background(LuttyTheme.canvas)
            .tint(LuttyTheme.accent)
            .foregroundStyle(LuttyTheme.primary)
            .font(LuttyTheme.bodyFont)
            .luttyFormControls()
            .overlayPreferenceValue(TutorialTargetPreference.self) { targets in
                ZStack {
                    TutorialCoach(workspace: workspace, anchors: targets)
                    PaletteHighlight(jump: workspace.paletteJump, anchors: targets, page: workspace.page,
                                     selection: workspace.selection,
                                     inspectorShown: effectiveShowsInspector)
                }
            }
            .overlay { CommandPaletteOverlay(workspace: workspace, palette: workspace.commandPalette) }
            .environmentObject(workspace)
            .environment(\.guidedTutorials, workspace.tutorials)
            .environment(\.luttyTooltipsSuppressed, tutorials.run != nil)
            // Captures never show developer labels.
            .environment(\.luttyCaptureSession, workspace.isCaptureSession)
            .environment(\.luttyStartingSectionState, workspace.startingSectionState)
            .environment(\.paletteJump, workspace.paletteJump)
            .environment(\.workspaceChromeBleed, chromeBleed)
            .environment(\.inspectorPopoverEdge, isLeft ? .trailing : .leading)
    }
}

/// Lifecycle observers, drop destination, window probes, and root sheets for `WorkspaceView`.
@MainActor
private struct WorkspaceLifecycleModifier: ViewModifier {
    @ObservedObject var workspace: Workspace
    @ObservedObject var navigation: WorkspaceView.Navigation
    @ObservedObject var settings: LuttySettings
    let pasteSpecialRequest: Binding<EditClipboard.SpecialRequest?>
    let projectSettingsBinding: Binding<Bool>

    func body(content: Content) -> some View {
        content
            .onChange(of: navigation.settingsSection, initial: true) { _, next in
                workspace.activeSettingsSection = next
            }
            .onChange(of: navigation.settingsSection) { _, next in
                guard !workspace.isCaptureSession else { return }
                if LuttySettings.shared.lastSettingsSection == nil && next == .interface { return }
                LuttySettings.shared.lastSettingsSection = next.identifierKey
            }
            .onReceive(LuttySettings.shared.$sectionCommand) { command in
                guard command?.action == .reset else { return }
                if navigation.settingsSection != .interface {
                    navigation.settingsSection = .interface
                }
            }
            .onReceive(LuttySettingsFocusBus.shared.$pendingSettingJumpSerial) { _ in
                guard let key = LuttySettingsFocusBus.shared.pendingSettingKey else { return }
                if workspace.paletteJump.highlightedSettingKey != key {
                    workspace.beginSettingJump(key)
                }
            }
            .onReceive(workspace.paletteJump.$request) { request in
                // A palette jump to a Settings entry opens that section, as choosing it in Settings does.
                guard let request, request.id != navigation.appliedJump else { return }
                navigation.appliedJump = request.id
                if let section = request.destination.settingsSection {
                    LuttySettingsFocusBus.shared.clearSearchFilter()
                    if navigation.settingsSection != section {
                        navigation.settingsSection = section
                    }
                }
            }
            .onChange(of: workspace.requestedSettingsSection) { _, target in
                guard let target else { return }
                LuttySettingsFocusBus.shared.clearSearchFilter()
                if navigation.settingsSection != target { navigation.settingsSection = target }
                workspace.requestedSettingsSection = nil
            }
            // A transient tool hint belongs to the tab that posted it; none survives onto the next tab (UX-006, UX-115).
            .onChange(of: workspace.page) { _, next in
                workspace.clearTransientToolHintForTabSwitch()
                workspace.recordLastUsedPage(next)
                if next == .record, !workspace.isCaptureSession {
                    LuttySettings.shared.markRecordUsed()
                }
            }
            // HCI-A19: hiding the Inspector while on a Hub utility tab (Settings/Help/Updates) returns to Projects
            // so the rail never shows a dead highlighted Settings tab above the Project Hub.
            .onChange(of: workspace.layout.inspector) { _, shown in
                if !shown, !workspace.hasActiveProject,
                   workspace.page == .settings || workspace.page == .help || workspace.page == .updates {
                    workspace.page = .media
                }
            }
            .ignoresSafeArea(.container, edges: workspace.nativeFullscreen ? .top : [])
            .onAppear {
                if !workspace.isCaptureSession,
                   AppVersion.current.isPackagedRelease,
                   settings.lastSeenWhatsNewVersion == nil {
                    settings.markWhatsNewSeen(AppVersion.current.rawVersion)
                }
            }
            .background(TimelyTipObserver(workspace: workspace))
            .background(PreviewWindowProbe(workspace: workspace) { window in
                navigation.windowNumber = window.windowNumber
                // HCI-A9: only reserve traffic-light clearance when content actually overlaps a transparent hidden titlebar.
                let fullSize = window.styleMask.contains(.fullSizeContentView)
                    && window.titlebarAppearsTransparent
                    && window.titleVisibility == .hidden
                    && !window.styleMask.contains(.fullScreen)
                if navigation.usesFullSizeContentView != fullSize {
                    navigation.usesFullSizeContentView = fullSize
                }
            })
            .dropDestination(for: URL.self) { urls, _ in
                workspace.originalLocationNotices.clearActiveDrag()
                return workspace.dropFiles(urls)
            } isTargeted: { targeted in
                workspace.originalLocationNotices.handleWindowDragTargeting(targeted)
            }
            .background { Project3DHost(workspace: workspace, controller: workspace.spatial) }
            .sheet(item: pasteSpecialRequest) { request in
                PasteSpecialSheet(workspace: workspace, request: request)
            }
            .sheet(isPresented: projectSettingsBinding) {
                ProjectSettingsSheet(workspace: workspace)
            }
            .sheet(item: Binding(
                get: { workspace.collectionsLoaded ? workspace.collections.nameSheet : nil },
                set: { if workspace.collectionsLoaded { workspace.collections.nameSheet = $0 } }
            )) { sheet in
                CollectionNameSheet(collections: workspace.collections, sheet: sheet)
            }
    }
}

/// Thin host view for `PreviewTray` that observes `BackgroundJobs` directly so the Project Hub shows or hides
/// the `Jobs` slot live as downloads or background tasks run without invalidating the whole window shell.
@MainActor
private struct PreviewTrayHost: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var notices: WorkspaceNotices
    @ObservedObject var jobs: BackgroundJobs
    let regions: LuttyCore.PreviewLayout.Regions
    let model: PreviewTrayModel
    let foldedInfo: InfoAreaModel.FoldedSummary?
    let availableWidth: CGFloat
    let isProjectHub: Bool
    let onTapRecording: () -> Void
    let onRecoveryAction: () -> Void
    let openJobSource: (BackgroundJob.SourceDestination) -> Void

    var body: some View {
        let hasActiveJobs = jobs.activeCount > 0 || jobs.pausedCount > 0 || jobs.failedCount > 0 || jobs.readyDownloadCount > 0
            || jobs.toCheckCount > 0
        let enhanceNotice = EnhancePresentation.confirmation(in: workspace.lastCommandNotice)
        let notice = enhanceNotice ?? notices.result
        var model = self.model
        // The info area shows it beside this tray, so the same words aren't shown twice.
        if let notice, model.inspectorShown, notice == workspace.lastCommandNotice { model.middle.readout = nil }
        return PreviewTray(
            model: model,
            foldedInfo: foldedInfo,
            availableWidth: availableWidth,
            isProjectHub: isProjectHub,
            hasActiveJobs: hasActiveJobs,
            onToggleTimeline: { workspace.toggleLayoutRegion(.lanes) },
            onToggleMedia: {
                if regions.selectorEligible {
                    workspace.toggleLayoutRegion(.selector)
                }
            },
            onShowInspector: { workspace.toggleLayoutRegion(.inspector) },
            onShowShortcuts: workspace.toggleShortcutGuide,
            onUndo: { workspace.performHistory(.undo) },
            onRedo: { workspace.performHistory(.redo) },
            onReturnToComposite: workspace.completeReturnToCompositeFromEditor,
            onDismissCompositeReturn: workspace.dismissCompositeEditorReturnContext,
            onTapRecording: onTapRecording,
            onRecoveryAction: onRecoveryAction,
            notice: notice,
            onNoticeDetails: enhanceNotice == nil ? nil : workspace.showEnhanceDetails,
            problem: FailureLine(workspace),
            jobsItem: { tier in
                JobsStatusItem(
                    jobs: jobs,
                    compact: tier.compactJobsNote,
                    openModels: { workspace.perform(.openModels) },
                    openSource: openJobSource,
                    onPauseMainPlayback: { workspace.pausePlaybackForDeliveryPlayer() }
                )
                .devLabel("JobsStatusItem")
            },
            historyItem: {
                HistoryStatusItem(
                    history: workspace.editHistory,
                    scope: workspace.currentEditScope,
                    currentMedia: workspace.selection,
                    reel: (workspace.historyDocument == .reel && !workspace.isCompositeActive) ? workspace.unify : nil,
                    composite: (workspace.historyDocument == .composite || workspace.isCompositeActive) ? workspace.record.composite : nil,
                    recordCapture: workspace.historyDocument == .recordCapture ? workspace.record : nil,
                    workflowGraph: workspace.historyDocument == .workflowGraph ? workspace.automation : nil,
                    collections: workspace.historyDocument == .collections ? workspace.collections : nil,
                    clips: workspace.clipsActive ? workspace.clips : nil,
                    showHistory: $workspace.showEditHistory,
                    apply: { direction, scope, target in
                        if scope == nil, target == nil {
                            workspace.performHistory(direction)
                        } else {
                            workspace.applyHistory(direction, scope: scope, through: target)
                        }
                    }
                )
                .devLabel("HistoryStatusItem")
            }
        )
        .devLabel("PreviewTray")
    }
}

/// Compact host view for `InfoTray` that observes `DepthSession`, `AutomationWorkspace`, `GuidedTutorials`,
/// and `LuttySettings` directly so entering depth/cinematic focus picking or workflow graph mode immediately
/// updates the tray and suppresses active tips without forcing window-wide redraws (`UX-129`, `UX-132`).
@MainActor
private struct InfoTrayHost: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var depthSession: DepthSession
    @ObservedObject private var automation: AutomationWorkspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var notices: WorkspaceNotices
    /// For the number left to review, which changes while pictures are being checked.
    @ObservedObject private var cull: CullController
    @ObservedObject private var settings = LuttySettings.shared
    let recovery: [String]
    let hideHubVersion: Bool
    let onTapMode: () -> Void
    let onTapRecording: () -> Void
    let onRecoveryAction: () -> Void

    init(
        workspace: Workspace,
        recovery: [String],
        hideHubVersion: Bool = false,
        onTapMode: @escaping () -> Void,
        onTapRecording: @escaping () -> Void,
        onRecoveryAction: @escaping () -> Void
    ) {
        self.workspace = workspace
        _depthSession = ObservedObject(wrappedValue: workspace.depthSession)
        _automation = ObservedObject(wrappedValue: workspace.automation)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _notices = ObservedObject(wrappedValue: workspace.notices)
        _cull = ObservedObject(wrappedValue: workspace.cull)
        self.recovery = recovery
        self.hideHubVersion = hideHubVersion
        self.onTapMode = onTapMode
        self.onTapRecording = onTapRecording
        self.onRecoveryAction = onRecoveryAction
    }

    var body: some View {
        let _ = BodyCounts.note("InfoTrayHost")
        let activeProject = workspace.projectSession.activeProject
        let isProjectHub = activeProject == nil
        let isSourceClipTab: Bool = [.media, .looks, .touchUp, .picture, .video, .videoEffects, .audio, .text].contains(workspace.page)
        let projectContext: InfoTrayProjectContext? = if let project = activeProject,
            project.kind == .reel || project.kind == .composite,
            isSourceClipTab,
            !workspace.cullActive,
            !workspace.collectionsActive,
            !workspace.clipsActive,
            workspace.selection != nil {
            InfoTrayProjectContext(
                projectName: project.displayName,
                kindDisplayName: project.kind.displayName
            )
        } else {
            nil
        }
        let _ = (
            depthSession.isPickingFocus,
            depthSession.depthMaskPickLayerID,
            depthSession.cinematicFocus.isPickingSubject,
            automation.viewMode,
            automation.isRecording,
            tutorials.run != nil,
            settings.showTimelyTips
        )
        var info = workspace.ignoringSliderTicks { workspace.infoTrayModel(recovery: recovery) }
        if isProjectHub && hideHubVersion {
            info.versionLabel = ""
        }
        let enhanceNotice = isProjectHub ? nil : EnhancePresentation.confirmation(in: workspace.lastCommandNotice)
        info.notice = enhanceNotice ?? notices.result
        let problem = FailureLine(workspace)
        return InfoTray(
            model: info,
            isProjectHub: isProjectHub,
            projectContext: projectContext,
            onTapIdentity: isProjectHub ? nil : { workspace.openInspectorSection("media.info") },
            onClearFilters: { workspace.clearLibraryFilters() },
            onOpenSection: { sectionID in workspace.openInspectorSection(sectionID) },
            onTapMode: onTapMode,
            onTapRecording: onTapRecording,
            onRecoveryAction: onRecoveryAction,
            onNoticeDetails: enhanceNotice == nil ? nil : workspace.showEnhanceDetails,
            problem: problem,
            onTapVersion: {
                workspace.openInspectorSection("updates.whatsNew")
            },
            onTapTip: { tip in
                TimelyTipEngine.performAction(for: tip, in: workspace)
            },
            onDismissTip: {
                if let tip = info.activeTip {
                    TimelyTipEngine.dismiss(tip)
                }
            },
            showsHints: settings.showTimelyTips && tutorials.run == nil,
            isSettled: problem == nil && enhanceNotice == nil
        )
        .equatable()
        .devLabel("InfoTray")
    }
}

/// Unified full-width Project Hub footer bar (`HCI-A12`): spans the window with `"No project open"` leading
/// and the version token trailing, placing `JobsStatusItem` right before the version when background jobs run.
@MainActor
private struct HubFooterHost: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var jobs: BackgroundJobs
    let recovery: [String]
    let availableWidth: CGFloat
    let onTapMode: () -> Void
    let onTapRecording: () -> Void
    let onRecoveryAction: () -> Void
    let openJobSource: (BackgroundJob.SourceDestination) -> Void

    var body: some View {
        let hasActiveJobs = jobs.activeCount > 0 || jobs.pausedCount > 0 || jobs.failedCount > 0 || jobs.readyDownloadCount > 0
            || jobs.toCheckCount > 0
        let version = AppVersion.current
        HStack(alignment: .center, spacing: 0) {
            InfoTrayHost(
                workspace: workspace,
                recovery: recovery,
                hideHubVersion: hasActiveJobs,
                onTapMode: onTapMode,
                onTapRecording: onTapRecording,
                onRecoveryAction: onRecoveryAction
            )
            .frame(maxWidth: .infinity, alignment: .leading)
            if hasActiveJobs {
                HStack(alignment: .center, spacing: LuttyTheme.controlSpacing) {
                    JobsStatusItem(
                        jobs: jobs,
                        compact: availableWidth < 680,
                        openModels: { workspace.perform(.openModels) },
                        openSource: openJobSource,
                        onPauseMainPlayback: { workspace.pausePlaybackForDeliveryPlayer() }
                    )
                    .devLabel("JobsStatusItem")
                    .fixedSize(horizontal: true, vertical: false)

                    Button {
                        workspace.openInspectorSection("updates.whatsNew")
                    } label: {
                        Text(version.displayLabel)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .optionTooltip(version.displayLabel, detail: version.detailTooltip)
                    .accessibilityLabel("Lutty \(version.displayLabel)")
                    .accessibilityIdentifier("lutty.status.version")
                }
                .padding(.trailing, LuttyTheme.controlSpacing)
                .padding(.vertical, 5)
            }
            ShortcutsStatusItem(action: workspace.toggleShortcutGuide)
                .padding(.trailing, LuttyTheme.controlSpacing)
        }
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
    }
}

/// The single owner of the left-hand column above the persistent tray for `.stage` and `.storyboard` surfaces:
/// primary content (`ProjectHubView`, `WorkspaceStage`, `UnifyBrowser`, `CompositeStage`, or `RecordStage`),
/// the optional standalone preview controls row for stills or empty selection, and the Media tab's photo style shelf.
@MainActor
struct WorkspaceColumnHost: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let layout: LuttyCore.PreviewLayout

    private enum PrimarySlot { case hub, stage, storyboard, composite, record, workflowGraph, collections, clips }

    private var slot: PrimarySlot {
        if !workspace.hasActiveProject { return .hub }
        if workspace.collectionsActive { return .collections }
        if workspace.clipsActive { return .clips }
        if workspace.page == .export {
            switch workspace.activeProject?.kind {
            case .reel: return .storyboard
            case .composite: return .composite
            case .mediaEdit, .stream, nil: return .stage
            }
        }
        if workspace.isCompositeActive { return .composite }
        if layout.surface == .storyboard { return .storyboard }
        if workspace.page == .record { return .record }
        if workspace.isWorkflowGraphCanvasActive { return .workflowGraph }
        return .stage
    }

    var body: some View {
        switch slot {
        case .hub:
            ProjectHubView(workspace: workspace)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) {
                    VStack(alignment: .trailing, spacing: 0) {
                        LiveIndicators(workspace: workspace, margin: 10)
                        InterruptedTakesBanner(workspace: workspace)
                    }
                }
                .overlay {
                    if layout.showsRail && !layout.showsInspector && workspace.page == .settings {
                        SettingsInspectorRecoveryView(obscuresEmptyStage: false) {
                            workspace.showLayoutRegion(.inspector)
                        }
                    }
                }
                .devLabel("ProjectHubView")
        case .storyboard:
            UnifyBrowser(
                workspace: workspace,
                unify: workspace.unify,
                isExportPreview: workspace.page == .export
            )
            .devLabel("UnifyBrowser")
        case .composite:
            CompositeStage(
                workspace: workspace,
                record: workspace.record,
                composite: workspace.record.composite,
                isExportPreview: workspace.page == .export
            )
            .devLabel("CompositeStage")
        case .record:
            RecordStage(workspace: workspace, record: workspace.record)
                .onAppear {
                    if !workspace.isCaptureSession {
                        LuttySettings.shared.markRecordUsed()
                    }
                }
                .devLabel("RecordStage")
        case .workflowGraph:
            WorkflowNodeCanvas(workspace: workspace, automation: automation)
                .safeAreaInset(edge: .top, alignment: .trailing, spacing: 0) {
                    LiveIndicators(workspace: workspace, margin: 8)
                }
                .devLabel("WorkflowNodeCanvas")
        case .collections:
            CollectionsPageView(collections: workspace.collections)
                .devLabel("CollectionsPageView")
        case .clips:
            ClipSequencePageView(clips: workspace.clips)
                .devLabel("ClipSequencePageView")
        case .stage:
            // Editing tabs, Batch, AI Generation, Workflows, Settings and Help share one structural branch, so
            // switching between them keeps WorkspaceStage and Viewer identity alive.
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if layout.showsRail && !workspace.previewFullscreen {
                        StagePreviewTopStrip(workspace: workspace)
                            .devLabel("StagePreviewTopStrip")
                        PersonalAutoSuggestionBanner(workspace: workspace)
                    }
                    WorkspaceStage(workspace: workspace)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            // UX-289: if the user explicitly hides the Inspector while on Settings, show a
                            // centred clickable recovery line instead of leaving Settings unreachable.
                            if layout.showsRail && !layout.showsInspector && workspace.page == .settings {
                                SettingsInspectorRecoveryView(obscuresEmptyStage: workspace.selection == nil) {
                                    workspace.showLayoutRegion(.inspector)
                                }
                            }
                        }
                        .accessibilityIdentifier("lutty.stage.preview")
                        .devLabel("WorkspaceStage")
                    if layout.controlsPlacement == .standaloneRow, layout.controlsRowHeight > 0 {
                        // A still or no media has no transport row, so the preview's controls get this row instead
                        // and keep their place below the preview, at its right.
                        PreviewControlsRow(workspace: workspace)
                            .frame(height: layout.controlsRowHeight)
                            .devLabel("PreviewControlsRow")
                    }
                    if layout.showsStyleCarousel {
                        // Still style shelf shown on Media and Styles in Single preview (`UX-020`), directly above the tray.
                        PhotoStyleCarousel(workspace: workspace)
                            .frame(height: layout.styleCarouselHeight)
                            .optionTooltip("Preview Styles",
                                           detail: "Try styles on this photo. Shown on Media and Styles.")
                            .devLabel("PhotoStyleCarousel")
                            .accessibilityIdentifier("lutty.stage.styleShelf")
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(workspace.page == .batch ? "Batch" : "Preview")
            .accessibilityIdentifier("lutty.stage")
        }
    }
}

/// Centred clickable recovery button shown in the stage area when the user hides the Inspector while on Settings
/// (`UX-289`), so Settings never appears as an unreachable blank void.
@MainActor
private struct SettingsInspectorRecoveryView: View {
    let obscuresEmptyStage: Bool
    let showInspector: () -> Void
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var hover = LuttyHoverBox()

    var body: some View {
        let shortcut = settings.shortcuts.bindings(for: .toggleInspector).first?.display ?? "⌥⌘I"
        let fullLabel = "Settings is shown in the Inspector — Show Inspector (\(shortcut))"
        ZStack {
            if obscuresEmptyStage {
                LuttyTheme.canvas
            }
            Button(action: showInspector) {
                (Text("Settings is shown in the Inspector — ")
                    .foregroundStyle(LuttyTheme.secondary)
                    + Text("Show Inspector (\(shortcut))")
                        .foregroundStyle(LuttyTheme.accent))
                .font(LuttyTheme.bodyFont.weight(.medium))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background {
                    ZStack {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.raised)
                        LuttyTheme.optionSurface(selected: hover.isHovered, cornerRadius: LuttyTheme.controlCornerRadius)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover.isHovered = $0 }
            .optionTooltip("Show Inspector",
                           detail: "Show the Inspector so Settings controls are visible.",
                           action: .toggleInspector)
            .accessibilityLabel(fullLabel)
            .accessibilityIdentifier("lutty.stage.settingsInspectorRecovery")
            .padding(16)
        }
    }
}

/// The column of tab buttons at the window's outer edge (`UX-133`, `UX-134`, `IDEAS #2`). The rail never hides
/// and never widens on hover; every one of its 11 tabs permanently draws its per-tab artwork-tinted icon with its
/// short label directly underneath. Upper Edit and Make tabs sit in a top-anchored scroll area separated only by a
/// plain spacing gap (no divider line); Settings and Help are pinned to the bottom outside the scroll area.
@MainActor
struct NavigationRail: View {
    /// Which outer window edge hosts the rail (`UX-134`). Default is right-biased.
    enum Side: Equatable, Sendable {
        case right
        case left
    }

    @ObservedObject var workspace: Workspace
    /// Window edge hosting the rail; determines tooltip placement (`UX-134`).
    var side: Side = .right
    /// Extra top inset above the first icon (e.g. left-bias windowed traffic-light clearance for `UX-134`).
    var topInset: CGFloat = 0

    @Environment(\.workspaceChromeBleed) private var chromeBleed
    @StateObject private var pointer = PointerState()

    private static let editTabs: [Page] = [.media, .looks, .video, .text]
    /// Record leads the Make group (plan 82); Cloud AI sits beside Batch and Export (plan 118/120).
    private static let makeTabs: [Page] = [.record, .unify, .batch, .generation, .export]
    private static let appTabs: [Page] = [.settings, .help]
    private static let tabSpacing: CGFloat = 5
    private static let groupGap: CGFloat = 14
    private static let topPadding: CGFloat = 10
    private static let verticalPadding: CGFloat = 10

    @MainActor
    private final class PointerState: ObservableObject {
        @Published var hoveredPage: Page?
        @Published var hoveredProjects = false
    }

    private var tooltipPlacement: TooltipPlacement {
        // Right-bias opens rail tooltips left; left-bias opens rail tooltips right toward the preview (`UX-134`).
        side == .right ? .left : .right
    }

    var body: some View {
        let _ = BodyCounts.note("NavigationRail")
        let hasProject = workspace.hasActiveProject
        let policy = workspace.activeTabPolicy
        let visibleRail = Set(policy.visibleRailPages)
        let visibleEditTabs = Self.editTabs.filter { visibleRail.contains($0.automationName) }
        let visibleMakeTabs = Self.makeTabs.filter { visibleRail.contains($0.automationName) }
        let editedScopes = hasProject ? workspace.editedScopesForCurrentFile : []
        VStack(spacing: 0) {
            // Top-anchored ScrollView holding Edit and Make tabs (or the Hub Projects item when no project is open).
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            if hasProject {
                                if !visibleEditTabs.isEmpty {
                                    VStack(spacing: Self.tabSpacing) {
                                        ForEach(visibleEditTabs, id: \.self) { railTab($0, policy: policy, editedScopes: editedScopes) }
                                    }
                                }
                                if !visibleEditTabs.isEmpty && !visibleMakeTabs.isEmpty {
                                    Color.clear.frame(height: Self.groupGap).accessibilityHidden(true)
                                }
                                if !visibleMakeTabs.isEmpty {
                                    VStack(spacing: Self.tabSpacing) {
                                        ForEach(visibleMakeTabs, id: \.self) { railTab($0, policy: policy, editedScopes: editedScopes) }
                                    }
                                }
                            } else {
                                projectsHubRailTab
                            }
                            Spacer(minLength: Self.tabSpacing)
                        }
                        // Top-anchored (plan 57): the first tab icon's y stays invariant across tabs and heights.
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                    }
                    .scrollIndicators(.automatic)
                    .scrollBounceBehavior(.basedOnSize)
                    .modifier(RailTutorialAutoScroll(tutorials: workspace.tutorials,
                                                     proxy: scroll,
                                                     pinnedPages: Self.appTabs))
                }
            }
            .padding(.top, Self.topPadding + topInset)

            // Bottom-pinned App group outside the ScrollView (`UX-133`): always reachable at a fixed bottom edge.
            VStack(spacing: Self.tabSpacing) {
                CameraRailButton(desk: workspace.cameraDesk, tooltipPlacement: tooltipPlacement)
                ForEach(Self.appTabs, id: \.self) { railTab($0, policy: policy, editedScopes: editedScopes) }
            }
            .padding(.top, Self.tabSpacing)
            .padding(.bottom, Self.verticalPadding)
        }
        // Encompasses both the scroll area and bottom-pinned Settings/Help so TutorialCoach spotlights all rail tabs.
        .tutorialViewport(.rail)
        .frame(width: LuttyTheme.railWidth)
        // Only the background runs under the top safe area in native full screen; the buttons stay below it.
        .background { LuttyTheme.rail.ignoresSafeArea(.container, edges: chromeBleed) }
        .onDisappear {
            pointer.hoveredPage = nil
            pointer.hoveredProjects = false
        }
    }

    private var projectsHubRailTab: some View {
        let active = workspace.page != .settings && workspace.page != .help && workspace.page != .updates
        return Button {
            if workspace.page != .media {
                workspace.page = .media
            }
        } label: {
            RailIcon(symbol: "square.grid.2x2",
                     selected: active,
                     hovered: pointer.hoveredProjects,
                     edited: false,
                     tint: LuttyTheme.accent,
                     label: "Projects")
        }
        .buttonStyle(.plain)
        .onHover { pointer.hoveredProjects = $0 }
        .optionTooltip("Projects",
                       detail: "Choose a project type, open a saved project, or browse recent projects.",
                       placement: tooltipPlacement)
        .accessibilityLabel("Projects")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("lutty.rail.projects")
    }

    private func railTab(_ page: Page, policy: ProjectTabPolicy, editedScopes: Set<EditScope>) -> some View {
        let isAppTab = Self.appTabs.contains(page)
        let active = workspace.page.railPage == page
            && (workspace.hasActiveProject || isAppTab)
        let label = page.railLabel(for: policy)
        let tooltipTitle = page.railTooltipTitle(for: policy)
        let tooltipDetail = page.railDetail(for: policy)
        return Button {
            if !workspace.hasActiveProject, isAppTab {
                workspace.page = page
                workspace.showLayoutRegion(.inspector)
                workspace.tutorials.perform(.tab(page))
                return
            }
            switch page {
            case .looks:
                let destination: Page = (!policy.isVisible(.styles) && policy.isVisible(.picture))
                    ? .picture : .looks
                workspace.page = destination
                workspace.tutorials.perform(.tab(destination))
            case .video:
                let destination: Page = if policy.isVisible(.video) {
                    .video
                } else if policy.isVisible(.videoEffects) {
                    .videoEffects
                } else if policy.isVisible(.audio) {
                    .audio
                } else {
                    .video
                }
                workspace.page = destination
                workspace.tutorials.perform(.tab(destination))
            case .unify:
                if policy.isVisible(.composite) && !policy.isVisible(.unify) {
                    workspace.openCompositeTab()
                } else if policy.isVisible(.unify) && !policy.isVisible(.composite) {
                    workspace.openUnifyTab()
                } else {
                    workspace.page = .unify
                }
                workspace.tutorials.perform(.tab(.unify))
            case .record:
                if policy.isVisible(.recordStream) && !policy.isVisible(.recordCapture) {
                    workspace.record.section = .stream
                } else if policy.isVisible(.recordCapture) && !policy.isVisible(.recordStream) {
                    workspace.record.section = .capture
                }
                workspace.page = .record
                workspace.tutorials.perform(.tab(.record))
            case .batch:
                let destination: Page = (!policy.isVisible(.batch) && policy.isVisible(.workflows))
                    ? .automation : .batch
                workspace.page = destination
                workspace.tutorials.perform(.tab(destination))
            default:
                if page == .media, workspace.clipsActive { workspace.clips.close() }
                workspace.page = page
                workspace.tutorials.perform(.tab(page))
            }
        } label: {
            RailIcon(symbol: page.railIcon(for: policy),
                     selected: active,
                     hovered: pointer.hoveredPage == page,
                     edited: workspace.railPageEdited(page, scopes: editedScopes),
                     tint: page.railAccentColor,
                     label: label)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                pointer.hoveredPage = page
            } else if pointer.hoveredPage == page {
                pointer.hoveredPage = nil
            }
        }
        .optionTooltip(tooltipTitle, detail: tooltipDetail, placement: tooltipPlacement, action: page.shortcut)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("lutty.rail.\(page.automationName)")
        .tutorialRailTarget(page, current: workspace.page, tutorials: workspace.tutorials)
    }
}

/// Rail-specific tutorial auto-scroll: skips bottom-pinned App tabs (`Settings`, `Help`) that live outside the
/// upper `ScrollView` so `ScrollViewProxy.scrollTo` never attempts to scroll to an unmounted ID.
private struct RailTutorialAutoScroll: ViewModifier {
    @ObservedObject var tutorials: GuidedTutorials
    let proxy: ScrollViewProxy
    let pinnedPages: [Page]

    private func shouldScroll(to target: TutorialTarget?) -> Bool {
        guard let target, target.area == .rail else { return false }
        if case .tab(let page) = target, pinnedPages.contains(page.railPage) {
            return false
        }
        return true
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: tutorials.expected, initial: true) { _, target in
                if shouldScroll(to: target), let target { proxy.scrollTo(target, anchor: .center) }
            }
            .onChange(of: tutorials.scrollRequest) { _, _ in
                if shouldScroll(to: tutorials.expected), let target = tutorials.expected {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
    }
}

/// A tray region the status line hides and shows: the timeline lanes, the media selector or, on the tabs with no
/// preview controls, the inspector. Its eye shows whether the region is on screen.
struct StatusToggle: Identifiable {
    let id: String
    let title: String
    /// Extra detail after the title, such as the selector's file count.
    var note = ""
    let shown: Bool
    /// False where the region has nothing to show, such as the lanes for a still. The toggle keeps its place.
    var enabled = true
    /// Optional SF Symbol override; defaults to "eye" / "eye.slash" when nil.
    var symbol: String? = nil
    /// Optional VoiceOver value override; defaults to "Shown" / "Hidden" for toggle items.
    var value: String? = nil
    /// Optional tooltip title override when the toggle acts as an add/open prompt (e.g. "Add Media").
    var tooltipTitle: String? = nil
    let detail: String
    let shortcut: ShortcutAction?
    let toggle: () -> Void

    init(id: String, title: String, note: String = "", shown: Bool, enabled: Bool = true,
         symbol: String? = nil, value: String? = nil, usesToggleValue: Bool = true,
         tooltipTitle: String? = nil, detail: String, shortcut: ShortcutAction?,
         toggle: @escaping () -> Void) {
        self.id = id
        self.title = title
        self.note = note
        self.shown = shown
        self.enabled = enabled
        self.symbol = symbol
        self.value = value ?? (usesToggleValue ? (shown ? "Shown" : "Hidden") : nil)
        self.tooltipTitle = tooltipTitle
        self.detail = detail
        self.shortcut = shortcut
        self.toggle = toggle
    }
}

extension Workspace {
    /// The status line's toggles, always in the same order at its left end on every tab, so the place to hide or
    /// show a region never moves: Inspector, then Timeline, then Media. A hidden region takes no room of its own.
    var statusToggles: [StatusToggle] { statusToggles(for: columnRegions) }

    func statusToggles(for regions: LuttyCore.PreviewLayout.Regions) -> [StatusToggle] {
        guard regions.showsRail else { return [] }
        let inspector = regions.preferences.inspector
        let lanes = regions.effectiveLanes
        let supportsLanes = regions.transport.supportsLanes
        let timelineDetail: String = switch regions.transport {
        case .clip:
            "Timeline — cuts, speed and moments of the current file."
        case .composite:
            lanes ? "Hide the Composite scenes and source tracks timeline."
                : "Show the Composite scenes and source tracks timeline."
        case .recordReview:
            lanes ? "Hide the take's mark and cue strip."
                : "Show the take's mark and cue strip."
        case .none:
            if page == .record {
                loadedRecord?.section == .stream
                    ? "Not used while streaming."
                    : "Not used while setting up Capture."
            } else if selection.map(GradeEngine.isStill) == true {
                "No timeline for photos"
            } else {
                "Timeline — cuts, speed and moments of the current file."
            }
        case .storyboard:
            lanes ? "Hide the reel's timeline, transitions and soundtrack."
                : "Show the reel's timeline, transitions and soundtrack."
        }
        var toggles = [
            StatusToggle(id: "inspector", title: "Inspector", shown: inspector,
                         detail: inspector ? "Hide the Inspector so the preview takes the width."
                             : "Show the Inspector beside the preview again.",
                         shortcut: .toggleInspector) { [weak self] in self?.toggleLayoutRegion(.inspector) },
            StatusToggle(id: "timeline", title: "Timeline", shown: lanes && supportsLanes, enabled: supportsLanes,
                         detail: timelineDetail,
                         shortcut: .toggleTimelineLanes) { [weak self] in self?.toggleLayoutRegion(.lanes) },
        ]
        if page == .record {
            toggles.append(StatusToggle(
                id: "media", title: "Media",
                note: "",
                shown: false, enabled: false,
                detail: "Media Tray is not used on Record.",
                shortcut: .toggleMediaSelector) {})
        } else if !regions.selectorEligible {
            toggles.append(StatusToggle(
                id: "media", title: "Media",
                note: "",
                shown: false, enabled: false,
                detail: "Open a folder or add media to show the Media Tray.",
                shortcut: .toggleMediaSelector) {})
        } else {
            let mediaDetail: String = if isCompositeActive || isCompositeExportActive {
                "Media Tray — click to add sources to Composite."
            } else if page == .unify || isReelExportActive {
                "Click to add to the reel; click again to remove."
            } else {
                "Media Tray — choose the current file; filters apply on every tab."
            }
            toggles.append(StatusToggle(
                id: "media", title: "Media",
                note: "",
                shown: regions.showsSelector, enabled: true,
                detail: mediaDetail,
                shortcut: .toggleMediaSelector) { [weak self] in
                    // As Hide or Show Media Selector does: a hidden selector comes back as the strip.
                    self?.toggleLayoutRegion(.selector)
                })
        }
        return toggles
    }
}

/// Arranges `workspaceContent` and the outer `NavigationRail` + 1 pt divider while preserving `workspaceContent`'s
/// SwiftUI view identity when `side` switches between `.right` and `.left` (`UX-134`, `OA-4`).
private struct WorkspaceOuterLayout: Layout {
    let side: LayoutSide
    let railWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width: CGFloat = if let proposed = proposal.width, proposed.isFinite {
            max(0, proposed)
        } else {
            max(0, railWidth)
        }
        let height: CGFloat = if let proposed = proposal.height, proposed.isFinite {
            max(0, proposed)
        } else {
            0
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard !subviews.isEmpty,
              bounds.width.isFinite, bounds.height.isFinite,
              bounds.width >= 0, bounds.height >= 0 else { return }
        if subviews.count < 3 {
            subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: ProposedViewSize(bounds.size))
            return
        }
        let dividerWidth: CGFloat = 1
        let safeRail = railWidth.isFinite ? max(0, railWidth) : 0
        let clampedRail = min(bounds.width, safeRail)
        let contentWidth = max(0, bounds.width - clampedRail - dividerWidth)
        let contentProposal = ProposedViewSize(width: contentWidth, height: bounds.height)
        let dividerProposal = ProposedViewSize(width: dividerWidth, height: bounds.height)
        let railProposal = ProposedViewSize(width: clampedRail, height: bounds.height)
        if side == .left {
            subviews[2].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                              anchor: .topLeading, proposal: railProposal)
            subviews[1].place(at: CGPoint(x: bounds.minX + clampedRail, y: bounds.minY),
                              anchor: .topLeading, proposal: dividerProposal)
            subviews[0].place(at: CGPoint(x: bounds.minX + clampedRail + dividerWidth, y: bounds.minY),
                              anchor: .topLeading, proposal: contentProposal)
        } else {
            subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                              anchor: .topLeading, proposal: contentProposal)
            subviews[1].place(at: CGPoint(x: bounds.minX + contentWidth, y: bounds.minY),
                              anchor: .topLeading, proposal: dividerProposal)
            subviews[2].place(at: CGPoint(x: bounds.minX + contentWidth + dividerWidth, y: bounds.minY),
                              anchor: .topLeading, proposal: railProposal)
        }
    }
}

/// The bottom tray's shared item style (plans 57 & 58), used by Jobs, History, and status actions: a glyph in an
/// 18 pt column, an optional medium-weight title and secondary note, as a plain button with an Option tooltip.
/// An inactive item (a hidden region) is drawn in the secondary colour; a disabled one is dimmed but keeps its place.
struct StatusItem: View {
    /// Stable id, independent of the title: `lutty.status.<id>` for accessibility and tests.
    let id: String
    let symbol: String
    let title: String
    /// When false, renders only the glyph while keeping the accessibility label, tooltip and identifier.
    var showsTitle = true
    /// Extra detail after the title, such as active or paused job count.
    var note = ""
    var active = true
    var enabled = true
    /// Least width and height. The bar is on every screen and holds the controls used most.
    var minimumSize: CGFloat = 28
    /// Optional accent or status highlight on the symbol (e.g. open popover, active or failed jobs).
    var symbolTint: Color? = nil
    /// Optional tint on the trailing note (e.g. active or failed jobs).
    var noteTint: Color? = nil
    /// Optional explicit accessibility label when it differs from the short visible title (e.g. "Background Jobs").
    var accessibilityTitle: String? = nil
    let tooltip: String
    let detail: String
    var shortcut: ShortcutAction?
    /// The accessibility value, such as Shown or Hidden for a toggle. Nil for an action.
    var value: String?
    let action: () -> Void

    var body: some View {
        let baseColor = active ? LuttyTheme.primary : LuttyTheme.secondary
        Button(action: action) {
            HStack(spacing: showsTitle ? 5 : 0) {
                Image(systemName: symbol)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(symbolTint ?? baseColor)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                if showsTitle {
                    Text(title)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                    if !note.isEmpty {
                        LuttyMiddleDot(font: LuttyTheme.secondaryFont)
                        Text(note)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(noteTint ?? LuttyTheme.secondary)
                    }
                }
            }
            .foregroundStyle(baseColor)
            .lineLimit(1)
            .frame(minWidth: showsTitle ? nil : minimumSize, minHeight: minimumSize)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : LuttyTheme.disabledOpacity)
        .optionTooltip(tooltip, detail: detail, action: shortcut)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(value ?? "")
        .accessibilityIdentifier("lutty.status.\(id)")
    }
}
