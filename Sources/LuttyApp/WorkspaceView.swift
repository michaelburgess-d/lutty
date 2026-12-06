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

    /// In native full screen the rail's and inspector's backgrounds and dividers run under the top safe area to the
    /// top of the screen (plan 57); their buttons and masthead do not move. See `workspaceChromeBleed`.
    private var chromeBleed: Edge.Set { workspace.nativeFullscreen ? .top : [] }

    var body: some View {
        let regions = workspace.columnRegions
        VStack(spacing: 0) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    workspaceContent(regions: regions,
                                     inspectorWidth: LuttyTheme.inspectorWidth(windowWidth: geometry.size.width))
                    if regions.showsRail {
                        Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                            .ignoresSafeArea(.container, edges: chromeBleed)
                        NavigationRail(workspace: workspace)
                            .devLabel("NavigationRail")
                    }
                }
                .background {
                    if let profile = LuttyProfiler.active, let trace = workspace.profileTabRequest {
                        ProfileTabLayout(profiler: profile, page: workspace.page.automationName, trace: trace)
                            .allowsHitTesting(false)
                    }
                }
            }
            if regions.showsRail {
                AutomationRecordingBadge(automation: workspace.automation)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            let recovery = [workspace.libraryRecoveryMessage, workspace.workflow.recoveryMessage,
                            workspace.libraryWriteError].compactMap { $0 }
            // Both trays read from the one typed model (plan 65 UX-006): it owns the zone and slot inputs, the
            // precedence order and the rule that tool hints never print. Until the two-tray geometry lands (plan
            // 58), the status line keeps its three zones and consumes the model's centre text — which no longer
            // suppresses the current file's name, so an idle line names the file it describes.
            let statusTray = workspace.statusTrayModel(regions: regions, recovery: recovery)
            // The status line always shows outside full screen in three zones: tray region toggles on the far left,
            // centred status/recovery/export progress in the middle, and Reset Edits, Reset UI, Jobs, History, Undo
            // and Redo on the far right, so controls never shift.
            if regions.showsRail {
                Divider()
                StatusLine(status: statusTray.preview.centreStatusText,
                           recovery: recovery, exporting: workspace.exporting,
                           compositeReturnLabel: (workspace.page != .record && workspace.compositeReturn.isActive)
                               ? (workspace.compositeReturn.returnLabel ?? "Composite") : nil,
                           onReturnToComposite: workspace.returnToCompositeFromEditor,
                           onDismissCompositeReturn: workspace.dismissCompositeReturnBanner,
                           toggles: workspace.statusToggles(for: regions),
                           canResetEdits: workspace.selection != nil,
                           resetEdits: workspace.resetCurrentEdits,
                           resetUI: workspace.resetUI,
                           history: workspace.editHistory,
                           historyScope: workspace.currentEditScope,
                           historyCurrentMedia: workspace.selection,
                           historyReel: workspace.historyDocument == .reel ? workspace.unify : nil,
                           historyComposite: workspace.historyDocument == .composite ? workspace.record.composite : nil,
                           historyRecordCapture: workspace.historyDocument == .recordCapture ? workspace.record : nil,
                           historyWorkflowGraph: workspace.historyDocument == .workflowGraph ? workspace.automation : nil,
                           hasPendingAutoFrameUndo: workspace.cropEditing && workspace.autoFrameUndo != nil,
                           showHistory: $workspace.showEditHistory,
                           applyHistory: { direction, scope, target in
                               // Quick Undo/Redo pass no scope or target: they follow the tab, as the Edit menu and
                               // keyboard do. The history browser names a scope and target and always applies to edits.
                               if scope == nil, target == nil {
                                   workspace.performHistory(direction)
                               } else {
                                   workspace.applyHistory(direction, scope: scope, through: target)
                               }
                           },
                           jobs: workspace.jobs,
                           openJobTarget: { kind in
                               switch kind {
                               case .export: workspace.page = .export
                               case .generation: workspace.page = .generation
                               case .photos, .media: workspace.page = .media
                               case .automation: workspace.page = .automation
                               case .unify: workspace.page = .unify
                               case .recording: workspace.page = .record
                               case .composite:
                                   workspace.page = .record
                                   workspace.record.section = .composite
                               }
                           },
                           openModelSettings: { workspace.openModelSettings() })
                    .devLabel("StatusLine")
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
        })
        .dropDestination(for: URL.self) { urls, _ in workspace.dropFiles(urls) }
        .sheet(item: pasteSpecialRequest) { request in
            PasteSpecialSheet(workspace: workspace, request: request)
        }
    }

    /// Every tab has the same left-hand column: its own content on top and one shared tray at the bottom. The tray
    /// is created here, once, outside the per-tab content, so it is the same view on every tab and keeps its
    /// place, scroll position and the playhead. Each tab's `LuttyWorkspaceSplit` leaves the tray's space empty
    /// under its content; the inspector keeps the full height. Hiding the inspector (`LayoutPreferences.inspector`,
    /// Expand Preview below the preview) gives its width to the column on every tab; the rail stays.
    private func workspaceContent(regions: LuttyCore.PreviewLayout.Regions, inspectorWidth: CGFloat) -> some View {
        GeometryReader { geometry in
            let columnWidth = regions.columnWidth(in: geometry.size.width, inspectorWidth: inspectorWidth)
            let layout = regions.measured(in: CGSize(width: columnWidth, height: geometry.size.height))
            ZStack(alignment: .bottomLeading) {
                tabContent(layout: layout, inspectorWidth: inspectorWidth)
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

    private func tabContent(layout: LuttyCore.PreviewLayout, inspectorWidth: CGFloat) -> some View {
        LuttyWorkspaceSplit(width: inspectorWidth, page: workspace.page) {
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
                        // The Media tab's style shelf for stills. It is part of Media's content, directly above the tray.
                        PhotoStyleCarousel(workspace: workspace)
                            .frame(height: layout.styleCarouselHeight)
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

/// The column of tab buttons at the window's right edge. The rail never hides; it is how every tab is reached.
/// It holds tab navigation only (plan 58): Reset Edits, Reset UI, Background Jobs, History, Undo and Redo live at
/// the right end of `StatusLine`, and the inspector hides and shows from Expand Preview below the preview
/// (`PreviewControls`), the View menu and the Hide or Show Inspector shortcut.
@MainActor
struct NavigationRail: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.workspaceChromeBleed) private var chromeBleed

    /// Record leads the lower group (plan 82): Record, Unify, Batch.
    private static let editingTabs: [Page] = [.media, .looks, .picture, .audio, .text, .record, .unify, .batch, .export]

    var body: some View {
        GeometryReader { geometry in
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(Self.editingTabs, id: \.self) { tab($0) }
                        Divider().padding(.horizontal, 5)
                        tab(.settings)
                        tab(.help)
                        Spacer(minLength: 6)
                    }
                    // Top-anchored (plan 57): the tabs start at the rail's top on every tab.
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize)
                .tutorialViewport(.rail)
                .modifier(TutorialAutoScroll(tutorials: workspace.tutorials, area: .rail, proxy: scroll))
            }
        }
        .padding(.vertical, 9)
        .frame(width: LuttyTheme.railWidth)
        // Only the background runs under the top safe area in native full screen; the buttons stay below it.
        .background { LuttyTheme.rail.ignoresSafeArea(.container, edges: chromeBleed) }
    }

    private func tab(_ page: Page) -> some View {
        let active = workspace.page.railPage == page
        return Button {
            workspace.page = page
            workspace.tutorials.perform(.tab(page))
        } label: {
            RailIcon(symbol: page.icon, selected: active, edited: workspace.railPageEdited(page))
        }
        .buttonStyle(.plain)
        .optionTooltip(page.rawValue, detail: page.railDetail, placement: .left, action: page.shortcut)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("lutty.rail.\(page.automationName)")
        .tutorialRailTarget(page, current: workspace.page, tutorials: workspace.tutorials)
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
        let lanes = regions.preferences.lanes
        let supportsLanes = regions.transport.supportsLanes
        let timelineDetail: String = switch regions.transport {
        case .clip:
            lanes ? "Hide the clip's moments, video and audio lanes, so the preview grows."
                : "Show the clip's moments, video and audio lanes under the transport row."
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
            } else {
                "The moments, video and audio lanes show for a video clip."
            }
        case .storyboard:
            "The moments, video and audio lanes show for a video clip."
        }
        var toggles = [
            StatusToggle(id: "timeline", title: "Timeline", shown: lanes && supportsLanes, enabled: supportsLanes,
                         detail: timelineDetail,
                         shortcut: .toggleTimelineLanes) { [weak self] in self?.toggleLayoutRegion(.lanes) },
        ]
        let selectorShown = regions.selector != .hidden
        let count = trayMedia.count
        let files = count == 1 ? "1 file" : "\(count.formatted()) files"
        let mediaNote: String
        if !regions.selectorEligible {
            mediaNote = "Add"
        } else if regions.selectorCollapsed && regions.selectorRole == .compositeSources {
            let sourceCount = loadedRecord?.composite.project.sources.count ?? 0
            mediaNote = "\(sourceCount) in Composite · \(files)"
        } else if regions.selectorCollapsed && regions.selectorRole == .recordAttachments {
            let attachedCount = loadedRecord?.attachedURLCount ?? 0
            mediaNote = attachedCount > 0 ? "\(attachedCount) attached · \(files)" : files
        } else if regions.selectorCollapsed && page == .batch {
            mediaNote = "\(batchSelection.count) selected · \(files)"
        } else if regions.selectorCollapsed && page == .unify {
            let reelCount = unifyLoaded ? unify.selection.count : 0
            mediaNote = "\(reelCount) in reel · \(files)"
        } else {
            mediaNote = files + (libraryFiltersActive ? ", filtered" : "")
        }
        if !regions.selectorEligible {
            toggles.append(StatusToggle(
                id: "media", title: "Media",
                note: mediaNote,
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
            toggles.append(StatusToggle(
                id: "media", title: "Media",
                note: mediaNote,
                shown: regions.showsSelector, enabled: true,
                detail: selectorShown ? "Hide the media selector on every tab, so the preview grows."
                    : "Show the media selector again, as one row of thumbnails. Its icon column also offers two rows "
                        + "or a grid.",
                shortcut: .toggleMediaSelector) { [weak self] in
                    // As Hide or Show Media Selector does: a hidden selector comes back as the strip.
                    self?.toggleLayoutRegion(.selector)
                })
        }
        if !regions.showsPreviewControls {
            let inspector = regions.preferences.inspector
            toggles.append(StatusToggle(id: "inspector", title: "Inspector", shown: inspector,
                                        detail: inspector ? "Hide this tab's controls, so its content takes the width."
                                            : "Show this tab's controls beside its content again.",
                                        shortcut: .toggleInspector) { [weak self] in self?.toggleLayoutRegion(.inspector) })
        }
        return toggles
    }
}

/// The three-zone line under the window (plans 57 & 58):
/// - **Far left:** Show/Hide toggles (`Timeline`, `Media`, and `Inspector` on tabs without preview controls), always
///   in the same order.
/// - **Middle:** Centred export progress, workspace status and any recovery messages.
/// - **Far right:** `Reset Edits`, `Reset UI`, `Jobs`, `History`, `Undo` and `Redo`.
struct StatusLine: View {
    let status: String
    let recovery: [String]
    let exporting: Bool
    var compositeReturnLabel: String? = nil
    var onReturnToComposite: (() -> Void)? = nil
    var onDismissCompositeReturn: (() -> Void)? = nil
    var toggles: [StatusToggle] = []
    /// Whether Reset Edits can act on a selected media item.
    var canResetEdits = false
    /// Reset Edits (`Workspace.resetCurrentEdits`), first item on the right. Nil leaves it out.
    var resetEdits: (() -> Void)?
    /// Reset UI (`Workspace.resetUI`), second item on the right. Nil leaves it out.
    var resetUI: (() -> Void)?
    var history: EditHistory?
    var historyScope: EditScope?
    /// The file History's Current File scope filters on: the workspace's selection (UX-009).
    var historyCurrentMedia: URL?
    var historyReel: UnifyWorkspace?
    var historyComposite: CompositeWorkspace?
    var historyRecordCapture: RecordWorkspace?
    var historyWorkflowGraph: AutomationWorkspace? = nil
    var hasPendingAutoFrameUndo = false
    var showHistory: Binding<Bool> = .constant(false)
    var applyHistory: ((EditDirection, EditScope?, UUID?) -> Void)?
    var jobs: BackgroundJobs?
    var openJobTarget: ((BackgroundJob.OpenTarget) -> Void)?
    var openModelSettings: (() -> Void)?

    @StateObject private var metrics = Metrics()

    @MainActor private final class Metrics: ObservableObject {
        @Published var width: CGFloat = 1200
    }

    private var isCompact: Bool { metrics.width < 1040 }
    private var showsUndoRedoTitles: Bool { metrics.width >= 940 }

    var body: some View {
        let spacing: CGFloat = isCompact ? 8 : 11
        HStack(alignment: .center, spacing: spacing) {
            // Far left: Show/Hide toggles, always in the same order.
            HStack(alignment: .firstTextBaseline, spacing: spacing) {
                ForEach(toggles) { toggle in
                    StatusItem(id: toggle.id, symbol: toggle.symbol ?? (toggle.shown ? "eye" : "eye.slash"), title: toggle.title,
                               note: isCompact ? "" : toggle.note, active: toggle.shown, enabled: toggle.enabled,
                               tooltip: toggle.tooltipTitle ?? ((toggle.shown ? "Hide " : "Show ") + toggle.title),
                               detail: toggle.detail,
                               shortcut: toggle.shortcut, value: toggle.value, action: toggle.toggle)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            // Middle: centred export spinner, workspace status, recovery messages, and optional Back to Composite return pill.
            HStack(alignment: .center, spacing: 8) {
                if let returnLabel = compositeReturnLabel, let onReturnToComposite {
                    HStack(spacing: 4) {
                        Button {
                            onReturnToComposite()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "arrow.left")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Back to Composite")
                                    .font(.system(size: 11, weight: .semibold))
                            }
                            .foregroundStyle(LuttyTheme.accent)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .optionTooltip(
                            "Back to Composite",
                            detail: "Return to Record › Composite with updated edits for \(returnLabel).",
                            action: .returnToComposite
                        )
                        .accessibilityIdentifier("lutty.status.backToComposite")

                        if let onDismissCompositeReturn {
                            Button {
                                onDismissCompositeReturn()
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .padding(2)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss Back to Composite")
                            .help("Dismiss Back to Composite banner")
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                    .overlay { Capsule().strokeBorder(LuttyTheme.accent.opacity(0.45), lineWidth: 1) }
                    .fixedSize()
                }
                if exporting { ProgressView().controlSize(.small) }
                if !status.isEmpty || !recovery.isEmpty {
                    VStack(alignment: .center, spacing: 3) {
                        if !status.isEmpty {
                            Text(status).lineLimit(2)
                        }
                        ForEach(recovery, id: \.self) { message in
                            Text(message)
                        }
                    }
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .layoutPriority(-1)

            // Far right: Reset Edits, Reset UI, Jobs, History, Undo, Redo.
            HStack(alignment: .firstTextBaseline, spacing: spacing) {
                if let resetEdits {
                    StatusItem(id: "reset-edits", symbol: "arrow.uturn.backward.circle", title: "Reset Edits",
                               active: canResetEdits, enabled: canResetEdits,
                               tooltip: "Reset Edits",
                               detail: "Restore the original edit settings. Undo can restore your edits.",
                               shortcut: .resetEdits, action: resetEdits)
                }
                if let resetUI {
                    StatusItem(id: "reset-ui", symbol: "arrow.counterclockwise", title: "Reset UI",
                               tooltip: "Reset UI", detail: Workspace.resetUIDetail, shortcut: .resetUI, action: resetUI)
                }
                if let jobs, let openJobTarget {
                    JobsStatusItem(jobs: jobs, compact: isCompact, open: openJobTarget,
                                   openModels: openModelSettings ?? {})
                        .devLabel("JobsStatusItem")
                }
                if let history, let applyHistory {
                    HistoryStatusItem(history: history, scope: historyScope, currentMedia: historyCurrentMedia,
                                      reel: historyReel,
                                      composite: historyComposite, recordCapture: historyRecordCapture,
                                      workflowGraph: historyWorkflowGraph,
                                      showHistory: showHistory, apply: applyHistory)
                        .devLabel("HistoryStatusItem")
                    HistoryUndoRedoStatusItems(history: history, reel: historyReel,
                                               composite: historyComposite, recordCapture: historyRecordCapture,
                                               workflowGraph: historyWorkflowGraph,
                                               hasPendingAutoFrameUndo: hasPendingAutoFrameUndo,
                                               showsTitles: showsUndoRedoTitles) { direction in
                        applyHistory(direction, nil, nil)
                    }
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { metrics.width = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, width in metrics.width = width }
            }
        }
    }
}

/// The status line's one item style (plans 57 & 58), shared by the region toggles, Reset Edits, Reset UI, Jobs,
/// History, Undo and Redo: a 12 pt glyph in an 18 pt column, an optional medium-weight title and secondary note,
/// as a plain button with an Option tooltip. An inactive item (a hidden region) is drawn in the secondary colour;
/// a disabled one is dimmed but keeps its place.
struct StatusItem: View {
    /// Stable id, independent of the title: `lutty.status.<id>` for accessibility and tests.
    let id: String
    let symbol: String
    let title: String
    /// When false, renders only the glyph while keeping the accessibility label, tooltip and identifier.
    var showsTitle = true
    /// Extra detail after the title, such as the selector's file count or active job count.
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
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(symbolTint ?? baseColor)
                    .frame(width: 18)
                if showsTitle {
                    Text(title).fontWeight(.medium)
                    if !note.isEmpty {
                        Text("· " + note).foregroundStyle(noteTint ?? LuttyTheme.secondary)
                    }
                }
            }
            .foregroundStyle(baseColor)
            .lineLimit(1)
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
