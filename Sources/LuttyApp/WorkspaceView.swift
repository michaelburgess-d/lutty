import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var navigation = Navigation()
    @ObservedObject private var clipboard = EditClipboard.shared

    @MainActor private final class Navigation: ObservableObject {
        @Published var settingsSection = SettingsSection.interface
        @Published var windowNumber: Int?
        /// True only when the hosting window uses `.fullSizeContentView` outside native full screen,
        /// so left-bias traffic-light clearance is applied only when traffic lights actually overlap the content view.
        @Published var usesFullSizeContentView = false
        /// The last palette jump whose Settings section was applied, so a resubscription does not reapply it.
        var appliedJump: Int?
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

    /// Top clearance above the rail's first icon in windowed left-bias mode so macOS traffic-light buttons stay clear (`UX-134`).
    private static let leftBiasTrafficLightInset: CGFloat = 28

    /// In native full screen the rail's and inspector's backgrounds and dividers run under the top safe area to the
    /// top of the screen (plan 57); their buttons and masthead do not move. See `workspaceChromeBleed`.
    private var chromeBleed: Edge.Set { workspace.nativeFullscreen ? .top : [] }

    var body: some View {
        let regions = workspace.columnRegions
        let isLeft = regions.side == .left
        let railSide: NavigationRail.Side = isLeft ? .left : .right
        let railTopInset: CGFloat = (isLeft && !workspace.nativeFullscreen && navigation.usesFullSizeContentView)
            ? Self.leftBiasTrafficLightInset : 0
        let recovery = [workspace.libraryRecoveryMessage, workspace.workflow.recoveryMessage,
                        workspace.libraryWriteError].compactMap { $0 }
        let statusTray = workspace.statusTrayModel(regions: regions, recovery: recovery)
        GeometryReader { geometry in
            let inspectorWidth = regions.effectiveInspectorWidth(in: geometry.size.width)
            VStack(spacing: 0) {
                WorkspaceOuterLayout(side: regions.side, railWidth: LuttyTheme.railWidth) {
                    workspaceContent(regions: regions,
                                     inspectorWidth: inspectorWidth,
                                     windowWidth: geometry.size.width)
                    if regions.showsRail {
                        Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                            .ignoresSafeArea(.container, edges: chromeBleed)
                        NavigationRail(workspace: workspace, side: railSide, topInset: railTopInset)
                            .devLabel("NavigationRail")
                            .zIndex(1)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    if let profile = LuttyProfiler.active, let trace = workspace.profileTabRequest {
                        ProfileTabLayout(profiler: profile, page: workspace.page.automationName, trace: trace)
                            .allowsHitTesting(false)
                    }
                }
                // Split bottom trays (`UX-131`, `UX-132`, `OA-1`, `OA-2`, `OA-4`): PreviewTray ends flush at the
                // preview/inspector divider and InfoTray sits under Inspector + Rail, swapping columns with `side`.
                if regions.showsRail {
                    Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                    bottomTrays(regions: regions,
                                statusTray: statusTray,
                                inspectorWidth: inspectorWidth,
                                windowWidth: geometry.size.width)
                }
            }
        }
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
                                 inspectorShown: regions.showsInspector)
            }
        }
        .overlay { CommandPaletteOverlay(workspace: workspace, palette: workspace.commandPalette) }
        .environmentObject(workspace)
        .environment(\.guidedTutorials, workspace.tutorials)
        // Captures never show developer labels.
        .environment(\.luttyCaptureSession, workspace.isCaptureSession)
        .environment(\.luttyStartingSectionState, workspace.startingSectionState)
        .environment(\.paletteJump, workspace.paletteJump)
        .environment(\.workspaceChromeBleed, chromeBleed)
        .environment(\.inspectorPopoverEdge, isLeft ? .trailing : .leading)
        .onChange(of: navigation.settingsSection, initial: true) { _, next in
            workspace.activeSettingsSection = next
        }
        .onReceive(workspace.paletteJump.$request) { request in
            // A palette jump to a Settings entry opens that section, as choosing it in Settings does.
            guard let request, request.id != navigation.appliedJump else { return }
            navigation.appliedJump = request.id
            if let section = request.destination.settingsSection, navigation.settingsSection != section {
                navigation.settingsSection = section
            }
        }
        .onChange(of: workspace.requestedSettingsSection) { _, target in
            guard let target else { return }
            if navigation.settingsSection != target { navigation.settingsSection = target }
            workspace.requestedSettingsSection = nil
        }
        // A transient tool hint belongs to the tab that posted it; none survives onto the next tab (UX-006).
        .onChange(of: workspace.page) { _, _ in workspace.clearTransientToolHintForTabSwitch() }
        .ignoresSafeArea(.container, edges: workspace.nativeFullscreen ? .top : [])
        .background(PreviewWindowProbe(workspace: workspace) { window in
            navigation.windowNumber = window.windowNumber
            let fullSize = window.styleMask.contains(.fullSizeContentView)
                && !window.styleMask.contains(.fullScreen)
            if navigation.usesFullSizeContentView != fullSize {
                navigation.usesFullSizeContentView = fullSize
            }
        })
        .dropDestination(for: URL.self) { urls, _ in workspace.dropFiles(urls) }
        .sheet(item: pasteSpecialRequest) { request in
            PasteSpecialSheet(workspace: workspace, request: request)
        }
    }

    @ViewBuilder
    private func bottomTrays(
        regions: LuttyCore.PreviewLayout.Regions,
        statusTray: StatusTrayModel,
        inspectorWidth: CGFloat,
        windowWidth: CGFloat
    ) -> some View {
        if regions.showsInspector {
            let safeInspector = inspectorWidth.isFinite ? max(0, inspectorWidth) : 0
            let safeWindow = windowWidth.isFinite ? max(0, windowWidth) : (safeInspector + 1 + LuttyTheme.railWidth)
            let infoColumnWidth = min(max(0, safeWindow - 1), safeInspector + 1 + LuttyTheme.railWidth)
            HStack(spacing: 0) {
                if regions.side == .left {
                    infoTrayView(statusTray: statusTray)
                        .frame(width: infoColumnWidth)
                    Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                    previewTrayView(regions: regions, statusTray: statusTray, foldedInfo: nil)
                        .frame(maxWidth: .infinity)
                } else {
                    previewTrayView(regions: regions, statusTray: statusTray, foldedInfo: nil)
                        .frame(maxWidth: .infinity)
                    Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                    infoTrayView(statusTray: statusTray)
                        .frame(width: infoColumnWidth)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            // OA-2: when Inspector is hidden, PreviewTray spans full width with folded Identity · Mode / Recovery.
            previewTrayView(regions: regions, statusTray: statusTray, foldedInfo: statusTray.info.foldedSummary)
                .frame(maxWidth: .infinity)
        }
    }

    private func previewTrayView(
        regions: LuttyCore.PreviewLayout.Regions,
        statusTray: StatusTrayModel,
        foldedInfo: InfoAreaModel.FoldedSummary?
    ) -> some View {
        PreviewTray(
            model: statusTray.preview,
            foldedInfo: foldedInfo,
            onToggleTimeline: { workspace.toggleLayoutRegion(.lanes) },
            onToggleMedia: {
                if regions.selectorEligible {
                    workspace.toggleLayoutRegion(.selector)
                } else {
                    workspace.openFolder()
                }
            },
            onShowInspector: { workspace.toggleLayoutRegion(.inspector) },
            onUndo: { workspace.performHistory(.undo) },
            onRedo: { workspace.performHistory(.redo) },
            onResetUI: workspace.resetUI,
            onRevertEdits: workspace.resetCurrentEdits,
            onReturnToComposite: workspace.returnToCompositeFromEditor,
            onDismissCompositeReturn: workspace.dismissCompositeReturnBanner,
            onTapRecording: { workspace.pauseWorkflowRecording() },
            onRecoveryAction: handleRecoveryTap,
            jobsItem: { tier in
                JobsStatusItem(
                    jobs: workspace.jobs,
                    compact: tier.compactJobsNote,
                    openSource: openJobSource
                )
                .devLabel("JobsStatusItem")
            },
            historyItem: {
                HistoryStatusItem(
                    history: workspace.editHistory,
                    scope: workspace.currentEditScope,
                    currentMedia: workspace.selection,
                    reel: workspace.historyDocument == .reel ? workspace.unify : nil,
                    composite: workspace.historyDocument == .composite ? workspace.record.composite : nil,
                    recordCapture: workspace.historyDocument == .recordCapture ? workspace.record : nil,
                    workflowGraph: workspace.historyDocument == .workflowGraph ? workspace.automation : nil,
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

    private func infoTrayView(statusTray: StatusTrayModel) -> some View {
        InfoTray(
            model: statusTray.info,
            onTapIdentity: { workspace.openInspectorSection("media.info") },
            onClearFilters: { workspace.clearLibraryFilters() },
            onOpenSection: { sectionID in workspace.openInspectorSection(sectionID) },
            onTapMode: handleInfoModeTap,
            onTapRecording: { workspace.pauseWorkflowRecording() },
            onTapProgress: {
                NotificationCenter.default.post(name: BackgroundJobs.showJobsRequestedNotification, object: nil)
            },
            onRecoveryAction: handleRecoveryTap,
            onTapVersion: {
                workspace.page = .updates
                workspace.showLayoutRegion(.inspector)
            }
        )
        .devLabel("InfoTray")
    }

    private func handleInfoModeTap() {
        if workspace.retouchEditing {
            workspace.endRetouch(resumeCrop: true)
        } else if workspace.brushEditing {
            workspace.styleBrush.enabled = false
            workspace.requestViewerRedraw()
        } else if workspace.cropEditing {
            workspace.openInspectorSection("picture.crop")
        }
    }

    private func handleRecoveryTap() {
        if workspace.libraryRecoveryMessage != nil || workspace.libraryWriteError != nil {
            workspace.openInspectorSection(workspace.missingFiles.isEmpty ? "media.library" : "media.missing")
        } else if workspace.workflow.recoveryMessage != nil {
            workspace.openInspectorSection("workflows.library")
        }
    }

    /// Routes every `BackgroundJob.SourceDestination` to its exact owning tab, section, and optional file (`UX-285`).
    private func openJobSource(_ destination: BackgroundJob.SourceDestination) {
        switch destination {
        case .models:
            workspace.openModelSettings()
            workspace.showLayoutRegion(.inspector)
        case .workflowLastRun:
            workspace.openInspectorSection("workflows.lastRun")
        case .batchApply:
            workspace.openInspectorSection("batch.apply")
        case .mediaMoments:
            workspace.openInspectorSection("media.moments")
        case .mediaCull:
            workspace.setCullMode(true)
            workspace.openInspectorSection("media.cull")
        case .media, .photos:
            workspace.openInspectorSection("media.library")
        case .exportQueue:
            workspace.openInspectorSection("export.queue")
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
                        workspace.openInspectorSection("picture.retouch")
                    case "depth":
                        workspace.openInspectorSection("picture.depth")
                    case "stabilisation", "stabilization":
                        workspace.openInspectorSection("picture.stabilisation")
                    case "crop":
                        workspace.openInspectorSection("picture.crop")
                    case "geometry":
                        workspace.openInspectorSection("picture.geometry")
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
            workspace.record.section = .composite
            workspace.openInspectorSection("record.composite.output")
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
        inspectorWidth: CGFloat,
        windowWidth: CGFloat
    ) -> some View {
        GeometryReader { geometry in
            let columnWidth = regions.columnWidth(in: geometry.size.width, inspectorWidth: inspectorWidth)
            let layout = regions.measured(in: CGSize(width: columnWidth, height: geometry.size.height))
            ZStack(alignment: regions.side == .left ? .bottomTrailing : .bottomLeading) {
                tabContent(layout: layout, inspectorWidth: inspectorWidth, windowWidth: windowWidth)
                    .environment(\.workspaceLayoutContext, WorkspaceLayoutContext(layout: layout))
                    .frame(width: geometry.size.width, height: geometry.size.height)
                if layout.showsTray {
                    WorkspaceTray(workspace: workspace, layout: layout)
                        .frame(width: columnWidth, height: layout.trayHeight)
                        .devLabel("WorkspaceTray")
                }
            }
        }
    }

    private func tabContent(
        layout: LuttyCore.PreviewLayout,
        inspectorWidth: CGFloat,
        windowWidth: CGFloat
    ) -> some View {
        LuttyWorkspaceSplit(width: inspectorWidth, page: workspace.page, windowWidth: windowWidth) {
            WorkspaceColumnHost(workspace: workspace, automation: workspace.automation, layout: layout)
        } inspector: {
            editorControls
        }
        .background {
            // Settings, Help, Record, Batch, AI Generation and Workflows may have no live Viewer or MultiPreview to
            // signal capture readiness (Record's own stage, empty selection, a generation job preview, or Graph view);
            // mount the probe only in those cases so `--backend window` never finishes before Viewer renders its first frame.
            let needsCaptureProbe = workspace.page == .record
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
        case .picture:
            PicturePanel(workspace: workspace).devLabel("PicturePanel", .above)
        case .audio:
            AudioPanel(workspace: workspace).devLabel("AudioPanel", .above)
        case .text:
            TextPanel(workspace: workspace).devLabel("TextPanel", .above)
        case .export:
            ExportPanel(workspace: workspace).devLabel("ExportPanel", .above)
        case .unify:
            UnifyPanel(workspace: workspace, unify: workspace.unify).devLabel("UnifyPanel", .above)
        case .batch:
            BatchPanel(workspace: workspace).devLabel("BatchPanel", .above)
        case .generation:
            GenerationPanel(workspace: workspace, model: workspace.generation) {
                // Choose Models opens Settings ▸ AI.
                navigation.settingsSection = .ai
                workspace.page = .settings
            }
            .devLabel("GenerationPanel", .above)
        case .automation:
            AutomationPanel(workspace: workspace, automation: workspace.automation)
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
            UpdatesPanel().devLabel("UpdatesPanel", .above)
        case .record:
            RecordPanel(workspace: workspace, record: workspace.record).devLabel("RecordPanel", .above)
        }
    }
}

/// The single owner of the left-hand column above the persistent tray for `.stage` and `.storyboard` surfaces:
/// primary content (`WorkspaceStage`, `UnifyBrowser`, or `RecordStage`), the optional standalone preview controls
/// row for stills or empty selection, and the Media tab's photo style shelf.
@MainActor
struct WorkspaceColumnHost: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let layout: LuttyCore.PreviewLayout

    private enum PrimarySlot { case stage, storyboard, record, workflowGraph }

    private var slot: PrimarySlot {
        if layout.surface == .storyboard { return .storyboard }
        if workspace.page == .record { return .record }
        if workspace.isWorkflowGraphCanvasActive { return .workflowGraph }
        return .stage
    }

    var body: some View {
        switch slot {
        case .storyboard:
            UnifyBrowser(workspace: workspace, unify: workspace.unify)
                .devLabel("UnifyBrowser")
        case .record:
            RecordStage(workspace: workspace, record: workspace.record)
                .devLabel("RecordStage")
        case .workflowGraph:
            WorkflowNodeCanvas(workspace: workspace, automation: automation)
                .devLabel("WorkflowNodeCanvas")
        case .stage:
            // Editing tabs, Batch, AI Generation, Workflows, Settings and Help share one structural branch, so
            // switching between them keeps WorkspaceStage and Viewer identity alive.
            GeometryReader { geometry in
                VStack(spacing: 0) {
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
    @StateObject private var hover = HoverState()

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isHovered = false
    }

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

/// The column of tab buttons at the window's outer edge (`UX-133`, `UX-017`, `UX-134`). The rail never hides; it is
/// how every tab is reached. Upper Edit and Make tabs sit in a top-anchored scroll area separated only by a plain
/// spacing gap (no divider line); Settings and Help are pinned to the bottom outside the scroll area. At rest the
/// selected tab shows its short caption beneath its icon; hovering anywhere over the rail widens an overlay inward
/// over the adjacent Inspector edge showing all 11 tab labels plus Edit and Make group captions without resizing
/// the Inspector or reflowing the preview.
@MainActor
struct NavigationRail: View {
    /// Which outer window edge hosts the rail (`UX-134` hook for Batch 2). Default is right-biased.
    enum Side: Equatable, Sendable {
        case right
        case left
    }

    @ObservedObject var workspace: Workspace
    /// Window edge hosting the rail; right-biased extends the hover overlay left, left-biased extends it right.
    var side: Side = .right
    /// Extra top inset above the first icon (e.g. left-bias windowed traffic-light clearance for `UX-134`).
    var topInset: CGFloat = 0

    @Environment(\.workspaceChromeBleed) private var chromeBleed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var hover = HoverState()

    private static let editTabs: [Page] = [.media, .looks, .picture, .audio, .text]
    /// Record leads the Make group (plan 82): Record, Unify, Batch, Export.
    private static let makeTabs: [Page] = [.record, .unify, .batch, .export]
    private static let appTabs: [Page] = [.settings, .help]
    private static let expandedWidth: CGFloat = 136
    private static let tabSpacing: CGFloat = 6
    private static let groupGap: CGFloat = 15
    private static let topCaptionHeight: CGFloat = 16
    private static let topPadding: CGFloat = 2
    private static let verticalPadding: CGFloat = 9

    @MainActor
    private final class HoverState: ObservableObject {
        @Published var isExpanded = false
        @Published var hoveredPage: Page?
        private var baseHovered = false
        private var overlayHovered = false
        private var retractTask: Task<Void, Never>?

        func setBaseHovered(_ inside: Bool, reduceMotion: Bool) {
            baseHovered = inside
            update(reduceMotion: reduceMotion)
        }

        func setOverlayHovered(_ inside: Bool, reduceMotion: Bool) {
            overlayHovered = inside
            if !inside { hoveredPage = nil }
            update(reduceMotion: reduceMotion)
        }

        func reset() {
            retractTask?.cancel()
            retractTask = nil
            baseHovered = false
            overlayHovered = false
            hoveredPage = nil
            isExpanded = false
        }

        private func update(reduceMotion: Bool) {
            if baseHovered || overlayHovered {
                retractTask?.cancel()
                retractTask = nil
                guard !isExpanded else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) {
                    isExpanded = true
                }
            } else {
                retractTask?.cancel()
                retractTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(75))
                    guard !Task.isCancelled, let self, !self.baseHovered, !self.overlayHovered else { return }
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) {
                        self.isExpanded = false
                        self.hoveredPage = nil
                    }
                }
            }
        }
    }

    private var tooltipPlacement: TooltipPlacement {
        // Right-bias opens rail tooltips left; left-bias opens rail tooltips right toward the preview (`UX-134`).
        side == .right ? .left : .right
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top-anchored ScrollView holding Edit and Make tabs with a plain spacing gap (no divider line).
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: Self.topCaptionHeight).accessibilityHidden(true)
                            VStack(spacing: Self.tabSpacing) {
                                ForEach(Self.editTabs, id: \.self) { restingTab($0) }
                            }
                            Color.clear.frame(height: Self.groupGap).accessibilityHidden(true)
                            VStack(spacing: Self.tabSpacing) {
                                ForEach(Self.makeTabs, id: \.self) { restingTab($0) }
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
                ForEach(Self.appTabs, id: \.self) { restingTab($0) }
            }
            .padding(.top, Self.tabSpacing)
            .padding(.bottom, Self.verticalPadding)
        }
        // Encompasses both the scroll area and bottom-pinned Settings/Help so TutorialCoach spotlights all 11 tabs.
        .tutorialViewport(.rail)
        .frame(width: LuttyTheme.railWidth)
        // Only the background runs under the top safe area in native full screen; the buttons stay below it.
        .background { LuttyTheme.rail.ignoresSafeArea(.container, edges: chromeBleed) }
        .onHover { hover.setBaseHovered($0, reduceMotion: reduceMotion) }
        .overlay(alignment: side == .right ? .trailing : .leading) {
            if hover.isExpanded {
                hoverOverlay
                    .transition(reduceMotion ? .identity : .opacity)
            }
        }
        .zIndex(hover.isExpanded ? 20 : 1)
        .onDisappear { hover.reset() }
    }

    private func restingTab(_ page: Page) -> some View {
        let active = workspace.page.railPage == page
        return Button {
            workspace.page = page
            workspace.tutorials.perform(.tab(page))
        } label: {
            RailIcon(symbol: page.icon, selected: active, edited: workspace.railPageEdited(page),
                     label: active ? page.rawValue : nil)
        }
        .buttonStyle(.plain)
        .optionTooltip(page.railTooltipTitle, detail: page.railDetail, placement: tooltipPlacement, action: page.shortcut)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("lutty.rail.\(page.automationName)")
        .tutorialRailTarget(page, current: workspace.page, tutorials: workspace.tutorials)
    }

    /// Hover-only expanded overlay (`UX-017`): widens inward over the adjacent Inspector edge without resizing
    /// the Inspector or reflowing the preview, revealing all 11 tab labels plus Edit and Make group captions.
    private var hoverOverlay: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    groupCaption("Edit")
                        .frame(height: Self.topCaptionHeight, alignment: .bottomLeading)
                    VStack(spacing: Self.tabSpacing) {
                        ForEach(Self.editTabs, id: \.self) { expandedTab($0) }
                    }
                    groupCaption("Make")
                        .frame(height: Self.groupGap, alignment: .bottomLeading)
                    VStack(spacing: Self.tabSpacing) {
                        ForEach(Self.makeTabs, id: \.self) { expandedTab($0) }
                    }
                    Spacer(minLength: Self.tabSpacing)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .padding(.top, Self.topPadding + topInset)

            VStack(spacing: Self.tabSpacing) {
                ForEach(Self.appTabs, id: \.self) { expandedTab($0) }
            }
            .padding(.top, Self.tabSpacing)
            .padding(.bottom, Self.verticalPadding)
        }
        .frame(width: Self.expandedWidth)
        .frame(maxHeight: .infinity)
        .background { LuttyTheme.rail.ignoresSafeArea(.container, edges: chromeBleed) }
        .overlay(alignment: side == .right ? .leading : .trailing) {
            Rectangle()
                .fill(LuttyTheme.divider)
                .frame(width: 1)
                .ignoresSafeArea(.container, edges: chromeBleed)
        }
        .shadow(color: .black.opacity(0.35), radius: 10, x: side == .right ? -4 : 4, y: 0)
        .onHover { hover.setOverlayHovered($0, reduceMotion: reduceMotion) }
        // Resting buttons own all `lutty.rail.*` AX nodes and tutorial anchors; keep the pointer overlay decorative.
        .accessibilityHidden(true)
    }

    private func groupCaption(_ title: String) -> some View {
        let iconInset = (LuttyTheme.railWidth - RailIcon.size.width) / 2
        let leadingInset: CGFloat = side == .right ? 12 : (iconInset + RailIcon.size.width + 8)
        return Text(title)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, leadingInset)
            .padding(.trailing, 8)
            .padding(.bottom, 1)
    }

    private func expandedTab(_ page: Page) -> some View {
        let active = workspace.page.railPage == page
        let hovered = hover.hoveredPage == page
        let iconInset = (LuttyTheme.railWidth - RailIcon.size.width) / 2
        let rowContent = HStack(spacing: 8) {
            if side == .left {
                RailIcon(symbol: page.icon, selected: active, edited: workspace.railPageEdited(page))
                Text(page.rawValue)
                    .font(LuttyTheme.secondaryFont.weight(active ? .semibold : .medium))
                    .foregroundStyle(active ? LuttyTheme.accent : (hovered ? LuttyTheme.primary : LuttyTheme.secondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
            } else {
                Text(page.rawValue)
                    .font(LuttyTheme.secondaryFont.weight(active ? .semibold : .medium))
                    .foregroundStyle(active ? LuttyTheme.accent : (hovered ? LuttyTheme.primary : LuttyTheme.secondary))
                    .lineLimit(1)
                Spacer(minLength: 0)
                RailIcon(symbol: page.icon, selected: active, edited: workspace.railPageEdited(page))
            }
        }
        .padding(.leading, side == .left ? iconInset : 12)
        .padding(.trailing, side == .right ? iconInset : 12)
        .frame(maxWidth: .infinity, minHeight: RailIcon.size.height)
        .background {
            if hovered && !active {
                LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
                    .padding(.horizontal, 4)
            }
        }
        .contentShape(Rectangle())

        return Button {
            workspace.page = page
            workspace.tutorials.perform(.tab(page))
        } label: {
            if active {
                // Match the resting active tab's caption height so sibling icons never shift vertically on hover.
                VStack(alignment: .leading, spacing: 2) {
                    rowContent
                    Text(page.rawValue)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .lineLimit(1)
                        .hidden()
                        .accessibilityHidden(true)
                }
            } else {
                rowContent
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside { hover.hoveredPage = page }
            else if hover.hoveredPage == page { hover.hoveredPage = nil }
        }
        .optionTooltip(page.railTooltipTitle, detail: page.railDetail, placement: tooltipPlacement, action: page.shortcut)
        .accessibilityLabel(page.rawValue)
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
    /// The status line's toggles, always in the same order at its left end, so the place to hide or show a region
    /// never moves: Timeline, then Media, then Inspector on the tabs that have no preview controls (elsewhere
    /// Expand Preview, beside Full Screen, does that). A hidden region takes no room of its own.
    var statusToggles: [StatusToggle] { statusToggles(for: columnRegions) }

    func statusToggles(for regions: LuttyCore.PreviewLayout.Regions) -> [StatusToggle] {
        guard regions.showsRail else { return [] }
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
            "Timeline — cuts, speed and moments of the current file."
        }
        var toggles = [
            StatusToggle(id: "timeline", title: "Timeline", shown: lanes && supportsLanes, enabled: supportsLanes,
                         detail: timelineDetail,
                         shortcut: .toggleTimelineLanes) { [weak self] in self?.toggleLayoutRegion(.lanes) },
        ]
        if !regions.selectorEligible {
            toggles.append(StatusToggle(
                id: "media", title: "Media",
                note: "Add",
                shown: false, enabled: true,
                symbol: "folder.badge.plus",
                value: nil,
                usesToggleValue: false,
                tooltipTitle: "Add Media",
                detail: "Open a folder of photos or videos to show the media selector.",
                shortcut: .openFolder) { [weak self] in
                    self?.openFolder()
                })
        } else {
            let mediaDetail = page == .unify
                ? "Click to add to the reel; click again to remove."
                : "Media Selector — choose the current file; filters apply on every tab."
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
        if !regions.showsPreviewControls {
            let inspector = regions.preferences.inspector
            toggles.append(StatusToggle(id: "inspector", title: "Inspector", shown: inspector,
                                        detail: inspector ? "Hide the Inspector so the preview takes the width."
                                            : "Show the Inspector beside the preview again.",
                                        shortcut: .toggleInspector) { [weak self] in self?.toggleLayoutRegion(.inspector) })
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
                        Text("· " + note)
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(noteTint ?? LuttyTheme.secondary)
                    }
                }
            }
            .foregroundStyle(baseColor)
            .lineLimit(1)
            .frame(minWidth: showsTitle ? nil : 24, minHeight: 24)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .optionTooltip(tooltip, detail: detail, action: shortcut)
        .accessibilityLabel(accessibilityTitle ?? title)
        .accessibilityValue(value ?? "")
        .accessibilityHint(detail)
        .accessibilityIdentifier("lutty.status.\(id)")
    }
}
