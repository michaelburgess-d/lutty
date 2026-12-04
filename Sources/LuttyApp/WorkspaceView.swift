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
        @Published var settingsSection = SettingsSection.shortcuts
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

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    workspaceContent(inspectorWidth: LuttyTheme.inspectorWidth(windowWidth: geometry.size.width))
                    if !workspace.previewFullscreen {
                        Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                        // The rail is narrower than its label, which reaches over the inspector's top corner; the
                        // full pages' labels step down a row to clear it.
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
            if !workspace.previewFullscreen {
                AutomationRecordingBadge(automation: workspace.automation)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            let recovery = [workspace.libraryRecoveryMessage, workspace.workflow.recoveryMessage,
                            workspace.libraryWriteError].compactMap { $0 }
            // Hidden parts of the layout come back from the status line, so it stays while any is hidden.
            let restores = workspace.statusRestores
            if !workspace.previewFullscreen && (!recovery.isEmpty || workspace.exporting || !restores.isEmpty ||
                                                workspace.status != workspace.selection?.lastPathComponent) {
                Divider()
                StatusLine(status: workspace.status, recovery: recovery, exporting: workspace.exporting,
                           restores: restores)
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
                                 selection: workspace.selection)
            }
        }
        .overlay { CommandPaletteOverlay(workspace: workspace, palette: workspace.commandPalette) }
        .environmentObject(workspace)
        .environment(\.guidedTutorials, workspace.tutorials)
        // Captures never show developer labels.
        .environment(\.luttyCaptureSession, workspace.isCaptureSession)
        .environment(\.paletteJump, workspace.paletteJump)
        .onReceive(workspace.paletteJump.$request) { request in
            // A palette jump to a Settings entry opens that section, as choosing it in Settings does.
            guard let request, request.id != navigation.appliedJump else { return }
            navigation.appliedJump = request.id
            if let section = request.destination.settingsSection, navigation.settingsSection != section {
                navigation.settingsSection = section
            }
        }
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
    /// Expand Preview below the preview) gives its width to the column on every tab, the full pages included; the
    /// rail stays.
    private func workspaceContent(inspectorWidth: CGFloat) -> some View {
        GeometryReader { geometry in
            let showsInspector = !workspace.previewFullscreen && workspace.layout.inspector
            let columnWidth = max(1, geometry.size.width - (showsInspector ? inspectorWidth + 1 : 0))
            let layout = workspace.previewLayout(in: CGSize(width: columnWidth, height: geometry.size.height))
            ZStack(alignment: .bottomLeading) {
                tabContent(inspectorWidth: inspectorWidth, showsInspector: showsInspector)
                    .environment(\.workspaceTrayInset, layout.trayHeight)
                    .environment(\.workspaceShowsInspector, showsInspector)
                    .environment(\.workspaceStyleShelfHeight, layout.styleCarouselHeight)
                    .environment(\.workspacePreviewControlsHeight, layout.controlsRowHeight)
                    .frame(width: geometry.size.width, height: geometry.size.height)
                if layout.trayHeight > 0 {
                    WorkspaceTray(workspace: workspace, layout: layout)
                        .frame(width: columnWidth, height: layout.trayHeight)
                        .devLabel("WorkspaceTray")
                }
            }
        }
    }

    @ViewBuilder
    private func tabContent(inspectorWidth: CGFloat, showsInspector: Bool) -> some View {
        switch workspace.page.surface {
        case .page:
            fullPage(fullPageContent(inspectorWidth: inspectorWidth))
        case .stage, .storyboard:
            LuttyWorkspaceSplit(width: inspectorWidth, page: workspace.page, showsInspector: showsInspector) {
                // Editing tabs, Batch and Settings share one canvas view, so switching between them keeps the Viewer.
                if workspace.page == .unify {
                    UnifyBrowser(workspace: workspace, unify: workspace.unify)
                        .devLabel("UnifyBrowser")
                } else {
                    WorkspaceStage(workspace: workspace)
                        .devLabel("WorkspaceStage")
                }
            } inspector: {
                editorControls
            }
            .background {
                // Settings keeps every control in the inspector. With no media selected nothing on the canvas
                // reports readiness, so this probe does; with media selected the Viewer's frame finishes it.
                if workspace.page == .settings && workspace.awaitingCapture {
                    SettingsCaptureProbe(workspace: workspace)
                }
            }
        }
    }

    @ViewBuilder
    private func fullPageContent(inspectorWidth: CGFloat) -> some View {
        // The full pages draw their own inspector; their labels sit a row down, under the rail's.
        switch workspace.page {
        case .generation:
            GenerationPanel(workspace: workspace, model: workspace.generation, paneWidth: inspectorWidth) {
                // Choose Models opens Settings ▸ AI.
                navigation.settingsSection = .ai
                workspace.page = .settings
            }
            .devLabel("GenerationPanel", row: 1)
        case .automation:
            AutomationPanel(workspace: workspace, automation: workspace.automation, paneWidth: inspectorWidth)
                .devLabel("AutomationPanel", row: 1)
        case .help:
            TutorialPanel(workspace: workspace, paneWidth: inspectorWidth)
                .devLabel("TutorialPanel", row: 1)
        default:
            EmptyView()
        }
    }

    private func fullPage<Content: View>(_ content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(LuttyTheme.canvas)
            .background {
                if workspace.awaitingCapture { SettingsCaptureProbe(workspace: workspace) }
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
        case .settings:
            LuttySettingsPanel(section: $navigation.settingsSection, generation: workspace.generation,
                               loadsModels: !workspace.isCaptureSession,
                               layoutPreferences: Binding(get: { workspace.layout }, set: { workspace.layout = $0 }))
                .devLabel("LuttySettingsPanel", .above)
        case .generation, .automation, .help:
            EmptyView()
        }
    }
}

/// The column of tab buttons at the window's right edge, with background jobs and edit history at its foot. The
/// rail never hides; it is how every tab is reached. It holds navigation only: the inspector hides and shows from
/// Expand Preview below the preview (`PreviewControls`), the View menu and the Hide or Show Inspector shortcut.
@MainActor
struct NavigationRail: View {
    @ObservedObject var workspace: Workspace

    private static let editingTabs: [Page] = [.media, .looks, .picture, .audio, .text, .unify, .batch, .export]

    var body: some View {
        VStack(spacing: 6) {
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
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                    }
                    .scrollIndicators(.automatic)
                    .scrollBounceBehavior(.basedOnSize)
                    .tutorialViewport(.rail)
                    .modifier(TutorialAutoScroll(tutorials: workspace.tutorials, area: .rail, proxy: scroll))
                }
            }
            backgroundJobsButton
            Divider().padding(.horizontal, 5)
            HistoryBar(history: workspace.editHistory, scope: workspace.currentEditScope,
                       reel: workspace.historyDocument == .reel ? workspace.unify : nil,
                       showHistory: $workspace.showEditHistory,
                       canReset: workspace.selection != nil, reset: workspace.resetCurrentEdits) { direction, scope, target in
                // The arrows pass no scope or target: they follow the tab, as the Edit menu and keyboard do.
                // The history browser names a scope and target and always applies to edits.
                if scope == nil, target == nil {
                    workspace.performHistory(direction)
                } else {
                    workspace.applyHistory(direction, scope: scope, through: target)
                }
            }
            .devLabel("HistoryBar")
        }
        .padding(.vertical, 9)
        .frame(width: LuttyTheme.railWidth)
        .background(LuttyTheme.rail)
    }

    private var backgroundJobsButton: some View {
        BackgroundJobsButton(jobs: workspace.jobs) { kind in
            switch kind {
            case .export: workspace.page = .export
            case .generation: workspace.page = .generation
            case .photos, .media: workspace.page = .media
            case .automation: workspace.page = .automation
            case .unify: workspace.page = .unify
            }
        }
    }

    private func tab(_ page: Page) -> some View {
        let active = workspace.page.railPage == page
        return Button {
            workspace.page = page
            workspace.tutorials.perform(.tab(page))
        } label: {
            RailIcon(symbol: page.icon, selected: active)
        }
        .buttonStyle(.plain)
        .optionTooltip(page.rawValue, detail: page.railDetail, placement: .left, action: page.shortcut)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(active ? .isSelected : [])
        .tutorialRailTarget(page, current: workspace.page, tutorials: workspace.tutorials)
    }
}

/// Something hidden by a layout preference that the status line brings back: the timeline lanes, the media
/// selector or, on the tabs with no preview controls, the inspector.
struct StatusRestore: Identifiable {
    let id: String
    let title: String
    /// What comes back, such as the selector's file count. Shown after the title.
    var note = ""
    let detail: String
    let shortcut: ShortcutAction
    let action: () -> Void
}

extension Workspace {
    /// What the status line offers to show again. The timeline lanes and the media selector hide from the same
    /// place (the hide icon at the top of each one's edge column in the tray) and both come back from here, so
    /// there is one way to hide and one way to show. A hidden region takes no room of its own.
    ///
    /// The inspector comes back from Expand Preview below the preview. Unify and the full pages have no preview
    /// controls, so there the status line offers Show Inspector as well.
    var statusRestores: [StatusRestore] {
        guard !previewFullscreen else { return [] }
        var restores: [StatusRestore] = []
        if trayTransport == .clip, !layout.lanes {
            restores.append(StatusRestore(id: "showTimeline", title: "Show Timeline",
                                          detail: "Show the clip's moments, video and audio lanes under the "
                                              + "transport row again.",
                                          shortcut: .toggleTimelineLanes) { [weak self] in self?.layout.lanes = true })
        }
        if layout.selector == .hidden, showsTraySelector {
            let count = trayMedia.count
            let files = count == 1 ? "1 file" : "\(count.formatted()) files"
            restores.append(StatusRestore(id: "showMedia", title: "Show Media",
                                          note: files + (libraryFiltersActive ? ", filtered" : ""),
                                          detail: "Bring back the media selector as one row of thumbnails. Its size "
                                              + "toggle also offers two rows or a grid. Applies on every tab.",
                                          shortcut: .toggleMediaSelector) { [weak self] in
                self?.layout.selector = .strip
            })
        }
        if !layout.inspector, !page.surface.showsStage {
            restores.append(StatusRestore(id: "showInspector", title: "Show Inspector",
                                          detail: "Show this tab's controls beside its content again.",
                                          shortcut: .toggleInspector) { [weak self] in self?.layout.inspector = true })
        }
        return restores
    }
}

/// The line under the window that reports what the workspace is doing, any recovery messages and export progress.
/// It shows when there is something to say beyond the selected file's name, and while part of the layout is hidden:
/// its trailing end then offers Show Timeline and Show Media (`Workspace.statusRestores`), each in the same style.
struct StatusLine: View {
    let status: String
    let recovery: [String]
    let exporting: Bool
    var restores: [StatusRestore] = []

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(status).lineLimit(2)
                ForEach(recovery, id: \.self) { message in
                    Text(message)
                }
            }
            .textSelection(.enabled)
            Spacer(minLength: 0)
            if exporting { ProgressView().controlSize(.small) }
            ForEach(restores) { restore in
                Button(action: restore.action) {
                    HStack(spacing: 4) {
                        Image(systemName: "eye").font(.system(size: 11, weight: .medium))
                        Text(restore.title).fontWeight(.medium)
                        if !restore.note.isEmpty {
                            Text("· " + restore.note).foregroundStyle(LuttyTheme.secondary)
                        }
                    }
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .fixedSize()
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip(restore.title, detail: restore.detail, action: restore.shortcut)
                .accessibilityLabel(restore.title)
                .accessibilityValue(restore.note)
                .accessibilityIdentifier("lutty.status.\(restore.id)")
            }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}
