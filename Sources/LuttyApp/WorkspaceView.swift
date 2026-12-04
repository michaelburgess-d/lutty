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
            if !workspace.previewFullscreen && (!recovery.isEmpty || workspace.exporting ||
                                                workspace.status != workspace.selection?.lastPathComponent) {
                Divider()
                StatusLine(status: workspace.status, recovery: recovery, exporting: workspace.exporting)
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
    /// under its content; the inspector keeps the full height. Hiding the inspector (`LayoutPreferences.inspector`)
    /// gives its width to the column on every tab, the full pages included; the rail stays.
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
/// rail never hides; it is how every tab is reached.
@MainActor
struct NavigationRail: View {
    @ObservedObject var workspace: Workspace

    private static let editingTabs: [Page] = [.media, .looks, .picture, .audio, .text, .unify, .batch, .export]

    var body: some View {
        VStack(spacing: 6) {
            inspectorButton
            Divider().padding(.horizontal, 5)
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

    /// Hides or shows the inspector on every tab (`LayoutPreferences.inspector`), as View ▸ Hide Inspector and
    /// the Hide or Show Inspector shortcut do.
    private var inspectorButton: some View {
        let shown = workspace.layout.inspector
        let title = shown ? "Hide Inspector" : "Show Inspector"
        return Button {
            workspace.layout.inspector.toggle()
        } label: {
            RailIcon(symbol: "sidebar.right", selected: false, compact: true)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .optionTooltip(title, detail: shown ? "Give the preview the inspector's width. The rail stays."
                       : "Show the current tab's controls beside the preview.", placement: .left,
                       action: .toggleInspector)
        .accessibilityLabel(title)
        .accessibilityIdentifier("lutty.rail.inspectorToggle")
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

/// The line under the window that reports what the workspace is doing, any recovery messages and export progress.
/// It shows only when there is something to say beyond the selected file's name.
struct StatusLine: View {
    let status: String
    let recovery: [String]
    let exporting: Bool

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(status).lineLimit(2)
                ForEach(recovery, id: \.self) { message in
                    Text(message)
                }
            }
            .textSelection(.enabled)
            Spacer()
            if exporting { ProgressView().controlSize(.small) }
        }
        .font(LuttyTheme.secondaryFont)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }
}
