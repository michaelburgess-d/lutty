import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify

/// Stable lifetime owner for `Workspace` with zero `@Published` properties so `LuttyApp.body`
/// (its `WindowGroup` scene and `.commands` hierarchy) never re-evaluates on `Workspace.objectWillChange`.
@MainActor
private final class AppWorkspaceOwner: ObservableObject {
    let workspace: Workspace

    init() {
        LaunchProfile.recordProcessStart()
        let start = LaunchProfile.begin()
        LuttyBuiltInPlugins.registerAll()
        self.workspace = Workspace()
        LaunchProfile.end("launch.workspace", since: start)
    }
}

@main
struct LuttyApp: App {
    @StateObject private var owner = AppWorkspaceOwner()
    @NSApplicationDelegateAdaptor(ExportAppDelegate.self) private var appDelegate

    var body: some Scene {
        let workspace = owner.workspace
        WindowGroup(id: "main") {
            LuttyWindowRoot(workspace: workspace, appDelegate: appDelegate)
                .frame(minWidth: 820, minHeight: 570)
                .preferredColorScheme(.dark)
        }
        // The size a new window opens at. macOS keeps a window's own size once someone has changed it.
        .defaultSize(DefaultWindowSize.forMainScreen)
        .commands {
            CommandGroup(replacing: .appSettings) {
                AppSettingsMenuCommands(workspace: workspace)
            }
            CommandGroup(replacing: .newItem) {
                FileMenuCommands(workspace: workspace, refresh: workspace.menuRefresh)
            }
            CommandGroup(replacing: .saveItem) {
                FileSaveMenuCommands(workspace: workspace, refresh: workspace.menuRefresh, automation: workspace.automation)
            }
            CommandGroup(replacing: .undoRedo) {
                // The Edit menu's one Undo/Redo pair (plan 65 UX-009, plan 57 UX-023): one label convention,
                // routing to media edits, the Unify reel, Composite, the Capture Layout Studio or Workflows ›
                // Graph, and to the focused text field's own undo while typing, followed by Edit History and
                // Revert Edits.
                UnifiedHistoryMenuCommands(workspace: workspace)
            }
            CommandGroup(after: .pasteboard) {
                EditClipboardCommands(workspace: workspace)
            }
            CommandGroup(after: .toolbar) {
                ViewingTransformMenu()
                Divider()
                // View ▸ Media Tray (Hidden, Strip, Grid; retired Rows omitted per UX-037).
                AppMediaSelectorCommands(workspace: workspace)
                Divider()
                SafeZoneGuideCommands(workspace: workspace)
                Divider()
                // Inspector, timeline lanes, Single | Multi, preview overlays (PreviewOverlays.swift).
                LayoutCommands(workspace: workspace)
                ViewSectionCommands(workspace: workspace, refresh: workspace.menuRefresh)
            }
            CommandMenu("Go") {
                GoMenuCommands(workspace: workspace, refresh: workspace.menuRefresh)
            }
            CommandMenu("Media") {
                MediaMenuCommands(workspace: workspace, refresh: workspace.menuRefresh, cull: workspace.cull)
            }
            CommandMenu("Clip") {
                ClipMenuCommands(workspace: workspace, refresh: workspace.menuRefresh)
            }
            CommandGroup(replacing: .help) {
                HelpMenuCommands(workspace: workspace, refresh: workspace.menuRefresh)
            }
        }
    }
}

/// 1440 × 900, or the part of the screen that is free of the menu bar and the Dock when that is smaller.
private enum DefaultWindowSize {
    @MainActor static var forMainScreen: CGSize {
        guard let visible = NSScreen.main?.visibleFrame.size else { return CGSize(width: 1440, height: 900) }
        return CGSize(width: min(1440, visible.width), height: min(900, visible.height))
    }
}

/// Root window container that observes only `WorkspaceStartupStore.loadedExamples` via `@Observable`,
/// mounting `WorkspaceView`, window title bridge, and isolated background task watchers once startup completes.
/// Kept `internal` (not `private`) so AppKit's persistent window identifier stays stable across builds/ASLR.
struct LuttyWindowRoot: View {
    let workspace: Workspace
    let appDelegate: ExportAppDelegate
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if workspace.loadedExamples {
                WorkspaceView(workspace: workspace)
                    .background(WorkspaceBackgroundWatchers(workspace: workspace))
                    .modifier(CameraDeskHost(workspace: workspace))
                    .modifier(FinishHost(workspace: workspace))
            } else {
                Color.clear
            }
        }
        .background(ProjectWindowTitleBridge(projectSession: workspace.projectSession))
        .task {
            LuttyProfiler.active?.monitorMainThread()
            if CommandLine.arguments.contains("--capture-receipt") {
                let arguments = CommandLine.arguments
                let explicitSide: LayoutSide? = arguments.firstIndex(of: "--capture-side")
                    .flatMap { index in arguments.indices.contains(index + 1) ? arguments[index + 1] : nil }
                    .flatMap(LayoutSide.init(rawValue:))
                let resolvedSide = explicitSide
                    ?? SettingsStore.shared.string(for: "appearance.layout.side").flatMap(LayoutSide.init(rawValue:))
                if let resolvedSide {
                    workspace.changeLayout {
                        $0.setSide(resolvedSide)
                        $0.setInspectorWidth(nil)
                    }
                }
            }
            let start = LaunchProfile.begin()
            await workspace.loadStartup()
            LaunchProfile.end("launch.ready", since: start)
            if workspace.layout.selector == .rows {
                workspace.changeLayout { $0 = $0.appNormalized() }
            }
            appDelegate.openMainWindowHandler = { [openWindow] in
                openWindow(id: "main")
            }
            appDelegate.workspace = workspace
            appDelegate.drainPendingOpenURLs()
            let automationStart = LaunchProfile.begin()
            await workspace.automation.load()
            LaunchProfile.end("launch.automation", since: automationStart)
            await workspace.prepareSuperResolutionAssetStatus()
        }
    }
}

/// Synchronises the host `NSWindow`'s title, subtitle, Finder proxy icon (`representedURL`),
/// and unsaved-changes dot (`isDocumentEdited`) from `ProjectSessionStore` (Plan 101.3).
private struct ProjectWindowTitleBridge: View {
    let projectSession: ProjectSessionStore

    var body: some View {
        ProjectWindowTitleRepresentable(
            title: projectSession.windowTitle,
            subtitle: projectSession.windowSubtitle,
            representedURL: projectSession.representedURL,
            isDocumentEdited: projectSession.hasUnsavedScratchProject
        )
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ProjectWindowTitleRepresentable: NSViewRepresentable {
    let title: String
    let subtitle: String
    let representedURL: URL?
    let isDocumentEdited: Bool

    func makeNSView(context: Context) -> TitleBridgeNSView {
        let view = TitleBridgeNSView()
        view.apply(
            title: title,
            subtitle: subtitle,
            representedURL: representedURL,
            isDocumentEdited: isDocumentEdited
        )
        return view
    }

    func updateNSView(_ nsView: TitleBridgeNSView, context: Context) {
        nsView.apply(
            title: title,
            subtitle: subtitle,
            representedURL: representedURL,
            isDocumentEdited: isDocumentEdited
        )
    }

    final class TitleBridgeNSView: NSView {
        private var pendingTitle = ""
        private var pendingSubtitle = ""
        private var pendingRepresentedURL: URL?
        private var pendingIsDocumentEdited = false

        func apply(title: String, subtitle: String, representedURL: URL?, isDocumentEdited: Bool) {
            pendingTitle = title
            pendingSubtitle = subtitle
            pendingRepresentedURL = representedURL
            pendingIsDocumentEdited = isDocumentEdited
            syncToWindow()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // Otherwise a window that opens straight into a project gives its first text field the focus, and a layout
            // key such as 2 renames the scene.
            window?.initialFirstResponder = self
            syncToWindow()
        }

        override var acceptsFirstResponder: Bool { true }

        private func syncToWindow() {
            guard let window else { return }
            if window.representedURL != pendingRepresentedURL {
                window.representedURL = pendingRepresentedURL
            }
            if window.title != pendingTitle {
                window.title = pendingTitle
            }
            if window.subtitle != pendingSubtitle {
                window.subtitle = pendingSubtitle
            }
            if window.isDocumentEdited != pendingIsDocumentEdited {
                window.isDocumentEdited = pendingIsDocumentEdited
            }
        }
    }
}

/// Isolates background `.task(id:)` watchers on lightweight zero-size leaf views instead of wrapping
/// `WorkspaceView` inside `LuttyApp.body`.
private struct WorkspaceBackgroundWatchers: View {
    let workspace: Workspace

    var body: some View {
        ZStack {
            WorkspaceAutoTaskWatcher(workspace: workspace)
            WorkspaceSmartMaskTaskWatcher(workspace: workspace)
            WorkspaceDepthTaskWatcher(workspace: workspace)
            WorkspaceSelectionTaskWatcher(workspace: workspace)
            WorkspaceStabilisationTaskWatcher(workspace: workspace)
            WorkspaceExportPreviewTaskWatcher(workspace: workspace)
            WorkspaceProjectExportHandoffWatcher(workspace: workspace)
        }
        .frame(width: 0, height: 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct WorkspaceAutoTaskWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Color.clear
            .task(id: workspace.autoTaskKey) { await workspace.refreshAutoWhenSettled() }
    }
}

private struct WorkspaceSmartMaskTaskWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Color.clear
            .task(id: workspace.smartMaskTaskKey) { await workspace.refreshSmartMattes() }
            .task(id: workspace.maskGapsKey) { await workspace.findMaskGaps() }
    }
}

private struct WorkspaceDepthTaskWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Color.clear
            .task(id: workspace.depthTaskKey) { await workspace.refreshDepthMap() }
    }
}

private struct WorkspaceSelectionTaskWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Color.clear
            .task(id: workspace.selection) { await workspace.refreshAvailableCameraMattes() }
            .task(id: workspace.selection) { await workspace.refreshCameraAuxiliaryDepth() }
    }
}

private struct WorkspaceStabilisationTaskWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Color.clear
            .task(id: workspace.stabilisationTaskKey) { await workspace.refreshStabilisation() }
    }
}

private struct WorkspaceExportPreviewTaskWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Color.clear
            .task(id: workspace.exportPreviewKey) { await workspace.refreshExportPreview() }
    }
}

/// Observes `.reel` and `.composite` export completions even when the user switches away from the Export tab,
/// routing them through `Workspace`'s unified post-export handoff helper (sidecar, Reel Cover JPEG,
/// `lastCompletedExportOutputs`, and `copyCaptionAfterExport`, Plan 117 §2.5).
private struct WorkspaceProjectExportHandoffWatcher: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        ZStack {
            if workspace.unifyLoaded {
                UnifyExportCompletionObserver(workspace: workspace, unify: workspace.unify)
            }
            if let composite = workspace.loadedRecord?.composite {
                CompositeExportCompletionObserver(workspace: workspace, composite: composite)
            }
        }
    }
}

private struct UnifyExportCompletionObserver: View {
    let workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @StateObject private var tracker = HandledSet()

    @MainActor
    private final class HandledSet: ObservableObject {
        var ids: Set<UUID> = []
    }

    var body: some View {
        let completedIDs = unify.exports.compactMap { $0.state == .completed ? $0.id : nil }
        Color.clear
            .onChange(of: completedIDs) { _, _ in
                for item in unify.exports where item.state == .completed {
                    if tracker.ids.insert(item.id).inserted {
                        workspace.handleCompletedReelExport(
                            output: item.output,
                            delivery: item.delivery,
                            jobID: item.job
                        )
                    }
                }
            }
    }
}

private struct CompositeExportCompletionObserver: View {
    let workspace: Workspace
    @ObservedObject var composite: CompositeWorkspace
    @StateObject private var tracker = LastURLBox()

    @MainActor
    private final class LastURLBox: ObservableObject {
        var handledURL: URL?
    }

    var body: some View {
        Color.clear
            .onChange(of: composite.lastExportURL) { _, nextURL in
                guard let nextURL, !composite.isExporting, tracker.handledURL != nextURL else { return }
                tracker.handledURL = nextURL
                workspace.handleCompletedCompositeExport(
                    output: nextURL,
                    delivery: composite.lastExportDelivery,
                    jobID: composite.lastCompletedExportJobID
                )
            }
    }
}

/// Converts a `ShortcutAction`'s primary binding from `ShortcutProfile` into a SwiftUI `KeyboardShortcut`
/// for macOS menus (`UX-023`, `UX-024`). Non-Command shortcuts (unmodified single-key shortcuts such as
/// `P`, `X`, `U`, `C`, `1`, `2`, `E` and Option-only chords such as `⌥C`) are never attached via
/// `.keyboardShortcut` so they cannot hijack `ShortcutRouter` or focused text fields; they render as
/// trailing label text via `singleKeyTitle(_:action:in:)`.
enum MenuShortcutHelper {
    static func keyboardShortcut(
        for action: ShortcutAction?,
        in profile: ShortcutProfile,
        fallback: KeyboardShortcut? = nil
    ) -> KeyboardShortcut? {
        guard let action else { return fallback }
        guard let chord = profile.bindings(for: action).first else { return nil }
        guard chord.modifiers.contains(.command),
              let key = keyEquivalent(for: chord.key) else {
            return fallback
        }
        var modifiers: EventModifiers = []
        if chord.modifiers.contains(.command) { modifiers.insert(.command) }
        if chord.modifiers.contains(.option) { modifiers.insert(.option) }
        if chord.modifiers.contains(.control) { modifiers.insert(.control) }
        if chord.modifiers.contains(.shift) { modifiers.insert(.shift) }
        return KeyboardShortcut(key, modifiers: modifiers)
    }

    static func historyShortcut(
        for action: ShortcutAction,
        in profile: ShortcutProfile,
        standard: KeyboardShortcut
    ) -> KeyboardShortcut {
        keyboardShortcut(for: action, in: profile, fallback: standard) ?? standard
    }

    /// Appends the binding as trailing label text when the primary binding has no Command modifier
    /// (unmodified single-key, Shift-only, Option-only, or Control-only) so it stays routed by
    /// `ShortcutRouter` instead of `.keyboardShortcut`.
    static func singleKeyTitle(_ title: String, action: ShortcutAction, in profile: ShortcutProfile) -> String {
        guard let chord = profile.bindings(for: action).first,
              !chord.modifiers.contains(.command) else {
            return title
        }
        return "\(title)   \(chord.display)"
    }

    static func keyEquivalent(for key: String) -> KeyEquivalent? {
        switch key {
        case "space": KeyEquivalent.space
        case "return": KeyEquivalent.return
        case "escape": KeyEquivalent.escape
        case "delete": KeyEquivalent.delete
        case "forward-delete": KeyEquivalent.deleteForward
        case "tab": KeyEquivalent.tab
        case "left": KeyEquivalent.leftArrow
        case "right": KeyEquivalent.rightArrow
        case "up": KeyEquivalent.upArrow
        case "down": KeyEquivalent.downArrow
        case "home": KeyEquivalent.home
        case "end": KeyEquivalent.end
        case "page-up": KeyEquivalent.pageUp
        case "page-down": KeyEquivalent.pageDown
        default: key.count == 1 ? KeyEquivalent(Character(key)) : nil
        }
    }
}

extension View {
    @ViewBuilder
    func menuShortcut(
        _ action: ShortcutAction?,
        in profile: ShortcutProfile,
        fallback: KeyboardShortcut? = nil
    ) -> some View {
        if let shortcut = MenuShortcutHelper.keyboardShortcut(
            for: action, in: profile, fallback: fallback
        ) {
            self.keyboardShortcut(shortcut)
        } else {
            self
        }
    }
}

/// Lutty app menu (`UX-023`): Settings…, Model Licences…, preview/analysis caches, and profiling log.
private struct AppSettingsMenuCommands: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        Button("Settings…") {
            workspace.page = .settings
            workspace.showLayoutRegion(.inspector)
        }
            .menuShortcut(.settingsTab, in: settings.shortcuts,
                          fallback: KeyboardShortcut(",", modifiers: .command))
            .disabled(!workspace.loadedExamples)
            .help(workspace.loadedExamples
                  ? "Configure interface, editing tools, on-device models, Cloud AI, privacy, and keyboard shortcuts."
                  : "Library is still loading.")
        Button("On-Device Models…") { workspace.perform(.openModels) }
            .menuShortcut(.openModels, in: settings.shortcuts)
            .disabled(!workspace.loadedExamples)
            .help(workspace.loadedExamples
                  ? "Manage downloaded on-device models, storage, compute units, and licences."
                  : "Library is still loading.")
        Divider()
        Button("Model Licences…") { workspace.openModelSettings(showingLicences: true) }
            .disabled(!workspace.loadedExamples)
            .help(workspace.loadedExamples
                  ? "View licences and acknowledgements for on-device models."
                  : "Library is still loading.")
        Button("Empty Preview Cache", action: workspace.clearPreviewCache)
            .help("Clears cached preview thumbnails and frames. Media files and edits are untouched.")
        let analysisAvailability = ActionAvailability.when(
            !workspace.clearingAnalysisCache,
            disabledReason: "Analysis cache is currently being cleared."
        )
        Button("Empty Analysis Cache", action: workspace.clearAnalysisCache)
            .disabled(analysisAvailability.isDisabled)
            .help(analysisAvailability.tooltip(
                whenEnabled: "Deletes saved on-device analysis results. Results already on screen stay; media is re-analysed only when a feature next needs it."
            ))
        if let profile = LuttyProfiler.active {
            Button("Reveal Profiling Log") { NSWorkspace.shared.activateFileViewerSelecting([profile.url]) }
                .help("Show the active profiling log file in Finder.")
        }
    }
}

/// The first part of the File menu (`UX-023`, `O-19`, Plan 101.3): new, open and recent projects, and opening or
/// importing media and styles.
private struct FileMenuCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("FileMenuCommands")
        let session = workspace.projectSession
        let hasActiveProject = session.hasActiveProject
        let recentProjects = session.recentProjects

        let loaded = ActionAvailability.when(workspace.loadedExamples, disabledReason: "Library is still loading.")
        let projectOpen = ActionAvailability.when(hasActiveProject, disabledReason: "Open or create a project first.")
        let projectReady = ActionAvailability.firstBlocker([loaded, projectOpen])

        Group {
            Button("New Project…") { workspace.presentNewProjectHub() }
                .menuShortcut(.newProject, in: settings.shortcuts)
                .disabled(loaded.isDisabled)
                .help(loaded.tooltip(whenEnabled: "Create a new Lutty project or open the Project Hub."))

            Button("Open Project…") { workspace.openProjectPanel() }
                .menuShortcut(.openProject, in: settings.shortcuts)
                .disabled(loaded.isDisabled)
                .help(loaded.tooltip(whenEnabled: "Open an existing .luttyproj project or Composite file."))

            Menu("Open Recent") {
                if recentProjects.isEmpty {
                    Text("No Recent Projects")
                } else {
                    ForEach(recentProjects) { resolved in
                        let entry = resolved.entry
                        let label = "\(entry.name)  (\(entry.kind.displayName))"
                        Button(label) {
                            let targetURL = resolved.resolvedURL ?? URL(fileURLWithPath: entry.packagePath)
                            Task { await workspace.openProject(at: targetURL) }
                        }
                        .disabled(loaded.isDisabled || !resolved.isAvailable)
                        .help(resolved.isAvailable
                              ? entry.packagePath
                              : (resolved.isUnmountedVolume
                                 ? "The volume containing this project is not mounted."
                                 : "This project could not be found at its last known location."))
                    }
                }
                Divider()
                Button("Clear Menu") { workspace.clearRecentProjects() }
                    .disabled(recentProjects.isEmpty)
                    .help(recentProjects.isEmpty
                          ? "No recent projects to clear."
                          : "Remove all entries from the Recent Projects list. Project files on disk are untouched.")
            }
            .disabled(loaded.isDisabled)

            Button("Open Folder…") { workspace.openFolder() }
                .menuShortcut(.openFolder, in: settings.shortcuts)
                .disabled(loaded.isDisabled)
                .help(loaded.tooltip(whenEnabled: hasActiveProject
                    ? "Add a folder of photos and videos to this project."
                    : "Start a project from a folder of photos and videos."))

            Button("Open Folder as New Project…") { workspace.openFolderAsProject() }
                .disabled(loaded.isDisabled)
                .help(loaded.tooltip(whenEnabled: "Close this project and start another from a folder of photos and videos."))

            Button("Add Media Files…", action: workspace.importMedia)
                .menuShortcut(.importMedia, in: settings.shortcuts)
                .disabled(loaded.isDisabled)
                .help(loaded.tooltip(whenEnabled: "Add photos or videos from disk to the current project."))

            Button("Import Styles…", action: workspace.importLooks)
                .menuShortcut(.importStyles, in: settings.shortcuts)
                .disabled(projectReady.isDisabled)
                .help(projectReady.tooltip(whenEnabled: "Import .cube LUT style files into your style library."))
        }

    }
}

/// The rest of the File menu: saving and closing the project, Quick Export, and recording. It replaces the system's
/// Save group, whose Close item would otherwise take ⌘W from Close Project.
private struct FileSaveMenuCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject var automation: AutomationWorkspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("FileSaveMenuCommands")
        let session = workspace.projectSession
        let hasActiveProject = session.hasActiveProject
        let isScratch = session.activeProject?.isScratch == true

        let loaded = ActionAvailability.when(workspace.loadedExamples, disabledReason: "Library is still loading.")
        let projectOpen = ActionAvailability.when(hasActiveProject, disabledReason: "Open or create a project first.")
        let projectReady = ActionAvailability.firstBlocker([loaded, projectOpen])
        let savedProjectReady = ActionAvailability.firstBlocker([
            loaded,
            projectOpen,
            .when(!isScratch, disabledReason: "Save this project first."),
        ])

        Group {
            Button("Save Project") {
                Task { await workspace.saveProject() }
            }
            .menuShortcut(.saveProject, in: settings.shortcuts)
            .disabled(projectReady.isDisabled)
            .help(projectReady.tooltip(
                whenEnabled: isScratch
                    ? "Choose a name and a folder for this project."
                    : "Save this project now."
            ))

            Button("Save Project As…") { workspace.saveProjectAsPanel() }
                .menuShortcut(.saveProjectAs, in: settings.shortcuts)
                .disabled(projectReady.isDisabled)
                .help(projectReady.tooltip(whenEnabled: "Save a copy of the current project to a new .luttyproj location and switch to it."))

            Button("Duplicate Project…") { workspace.duplicateProjectPanel() }
                .disabled(savedProjectReady.isDisabled)
                .help(savedProjectReady.tooltip(whenEnabled: "Create an independent copy of this project on disk."))

            let consolidateAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.consolidateProjectMediaDisabledReason),
            ])
            Button("Consolidate Media into Project…") { workspace.consolidateProjectMediaPanel() }
                .disabled(consolidateAvailability.isDisabled)
                .help(consolidateAvailability.tooltip(whenEnabled: "Copy this project's photos and clips into it, so you can move it to another Mac or disk."))

            Button("Project Settings…") { workspace.presentProjectSettings() }
                .menuShortcut(.projectSettings, in: settings.shortcuts)
                .disabled(projectReady.isDisabled)
                .help(projectReady.tooltip(whenEnabled: "Rename the project, change its type, configure optional tabs, and inspect storage."))

            if hasActiveProject {
                Button("Close Project") {
                    // ⌘W still closes a panel that is in front of the project.
                    if let key = NSApp.keyWindow, key !== NSApp.mainWindow {
                        key.performClose(nil)
                    } else {
                        Task { _ = await workspace.closeCurrentProject(confirmUnsaved: true) }
                    }
                }
                .menuShortcut(.closeProject, in: settings.shortcuts)
                .disabled(projectReady.isDisabled)
                .help(projectReady.tooltip(whenEnabled: "Save pending changes, close the current project, and return to the Project Hub."))

                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                    .help("Close the current Lutty window.")
            } else {
                Button("Close Window") {
                    NSApp.keyWindow?.performClose(nil)
                }
                .keyboardShortcut("w", modifiers: .command)
                .help("Close the current Lutty window.")
            }
        }

        Divider()

        Group {
            let projectKind = session.activeProject?.kind ?? .mediaEdit
            let quickExportLabels = workspace.quickExportLabels
            let quickExportTitle: String = quickExportLabels.title ?? {
                switch projectKind {
                case .mediaEdit:
                    "Quick Export: \(workspace.exportPresetTitle(for: workspace.activeExportPresetID))"
                case .reel:
                    "Quick Export: Reel (\(session.activeProject?.displayName ?? "Reel"))"
                case .composite:
                    "Quick Export: Composite (\(session.activeProject?.displayName ?? "Composite"))"
                case .stream:
                    "Quick Export"
                }
            }()
            let quickExportKindBlocker: ActionAvailability = switch projectKind {
            case .mediaEdit:
                .from(disabledReason: workspace.exportHeaderBlockedReason?.detail)
            case .reel:
                .when(workspace.unifyLoaded && workspace.unify.canRender,
                      disabledReason: "Add photos or clips in Reel before exporting.")
            case .composite:
                if let blocker = workspace.loadedRecord?.composite.exportPrivacyBlocker {
                    ActionAvailability.disabled(blocker.message)
                } else {
                    ActionAvailability.when(workspace.loadedRecord?.composite.plan != nil
                          && (workspace.loadedRecord?.composite.duration ?? 0) > 0,
                          disabledReason: "Add sources in Composite before exporting.")
                }
            case .stream:
                .when(false, disabledReason: "Live Stream projects present On Air rather than exporting files.")
            }
            let quickExportAvailability = ActionAvailability.firstBlocker([
                loaded,
                projectOpen,
                .when(!workspace.clipsActive, disabledReason: "Use Export Clips on this page instead."),
                quickExportKindBlocker,
            ])
            let quickExportEnabledDetail: String = switch projectKind {
            case .mediaEdit:
                "Export using this project’s live Export settings · \(quickExportLabels.destination)."
            case .reel:
                "Export the active Reel using this project’s saved Export settings."
            case .composite:
                "Export the active Composite video using this project’s saved Export settings."
            case .stream:
                "Live Stream projects present On Air."
            }
            Button(quickExportTitle, action: workspace.quickExport)
                .menuShortcut(.quickExport, in: settings.shortcuts)
                .disabled(quickExportAvailability.isDisabled)
                .help(quickExportAvailability.tooltip(whenEnabled: quickExportEnabledDetail))

            let lastExportReportAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.lastExportReportUnavailableReason),
            ])
            Button("Show Last Export Report", action: workspace.showLastExportReport)
                .disabled(lastExportReportAvailability.isDisabled)
                .help(lastExportReportAvailability.tooltip(whenEnabled: "Open the check report for the latest export in Activity."))

            let copyWhatsAppAvailability = ActionAvailability.firstBlocker([
                loaded,
                projectOpen,
                .from(disabledReason: workspace.copyForWhatsAppUnavailableReason),
            ])
            Button("Copy for WhatsApp") {
                workspace.copyForWhatsApp()
            }
            .menuShortcut(.copyForWhatsApp, in: settings.shortcuts)
            .disabled(copyWhatsAppAvailability.isDisabled)
            .help(copyWhatsAppAvailability.tooltip(
                whenEnabled: "Export the current or selected files for WhatsApp and copy them to paste with ⌘V."
            ))

            if hasActiveProject && projectKind == .composite {
                let compositeBusy = workspace.loadedRecord?.composite.isExporting == true
                let compositeFileAvailability = ActionAvailability.firstBlocker([
                    loaded,
                    .when(!compositeBusy, disabledReason: "Wait for the Composite export to finish."),
                ])
                Button("Export Composite JSON…") {
                    workspace.record.composite.presentSaveProjectJSON()
                }
                .disabled(compositeFileAvailability.isDisabled)
                .help(compositeFileAvailability.tooltip(whenEnabled: "Export this Composite project as a standalone .composite.json file for lutty-cli."))

                Button("Import Composite JSON…") {
                    workspace.record.composite.presentLoadProjectJSON()
                }
                .disabled(compositeFileAvailability.isDisabled)
                .help(compositeFileAvailability.tooltip(whenEnabled: "Import a standalone .composite.json file into this Composite project."))
            }

            Divider()

            RecordingMenuCommand(workspace: workspace, settings: settings, hasActiveProject: hasActiveProject)

            let recordStepsTitle: String = switch workspace.workflowRecordingCommand {
            case .pause: "Pause Recording Steps"
            case .recordCurrentFile: "Record Steps"
            case .recordUnify: "Record Reel Steps"
            case .recordComposite: "Record Composite Steps"
            }
            let recordStepsAvailability = ActionAvailability.firstBlocker([
                loaded,
                projectOpen,
                .from(disabledReason: workspace.workflowRecordingUnavailableReason),
            ])
            Button(recordStepsTitle, action: workspace.performWorkflowRecordingCommand)
                .disabled(recordStepsAvailability.isDisabled)
                .help(recordStepsAvailability.tooltip(
                    whenEnabled: workspace.workflowRecordingCommand == .pause
                        ? "Pause recording workflow steps."
                        : "Record edits as reusable workflow steps."
                ))
        }
    }
}

/// File ▸ Start Recording / Stop Recording (`⌘↩`) without eagerly instantiating `RecordWorkspace` on launch.
private struct RecordingMenuCommand: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings
    let hasActiveProject: Bool

    var body: some View {
        let onRecordPage = workspace.page == .record
        if let record = workspace.loadedRecord {
            LoadedRecordingMenuCommand(
                record: record,
                settings: settings,
                onRecordPage: onRecordPage,
                hasActiveProject: hasActiveProject
            )
        } else {
            let reason = hasActiveProject
                ? ActionAvailability.reason(
                    item: "Start Recording",
                    requirement: "open Record and enable a camera, microphone, or screen source first"
                )
                : "Open or create a project first."
            Button("Start Recording") { workspace.page = .record }
                .disabled(true)
                .menuShortcut((hasActiveProject && onRecordPage) ? .startRecording : nil, in: settings.shortcuts)
                .help(reason)
        }
    }
}

private struct LoadedRecordingMenuCommand: View {
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var settings: LuttySettings
    let onRecordPage: Bool
    let hasActiveProject: Bool

    var body: some View {
        let isActive = record.isRecording || record.phase.kind == .countdown
        let inRecordScope = isActive || (hasActiveProject && onRecordPage)
        let title = isActive ? "Stop Recording" : "Start Recording"
        let availability = ActionAvailability.firstBlocker([
            .when(isActive || hasActiveProject, disabledReason: "Open or create a project first."),
            .when(inRecordScope, item: title, requirement: "open Record first"),
            .when(
                record.canToggleRecording,
                disabledReason: record.recordUnavailableReason
                    ?? ActionAvailability.reason(item: title, requirement: "choose a source in Record first")
            ),
        ])
        Button(title, action: record.toggleRecording)
            .disabled(availability.isDisabled)
            .menuShortcut(inRecordScope ? .startRecording : nil, in: settings.shortcuts)
            .help(availability.tooltip(
                whenEnabled: isActive
                    ? "Stop the active recording."
                    : "Start recording the configured sources in Record."
            ))
    }
}

/// View ▸ Media Tray (`UX-019`, `UX-023`, `UX-037`): checkmarked selector size choices (`Hidden`, `Strip`,
/// `Grid`). Retired `Rows` is omitted from the menu and migrates to `Strip`.
private struct AppMediaSelectorCommands: View {
    let workspace: Workspace

    var body: some View {
        let selectorSize = workspace.layout.selector.resolvedAppSize
        Picker("Media Tray", selection: Binding(
            get: { selectorSize },
            set: { workspace.setSelectorSize($0) }
        )) {
            ForEach(SelectorSize.appCases, id: \.self) { size in
                Text(MediaSelector.title(size)).tag(size)
            }
        }
        Toggle("Full Strip for Video", isOn: Binding(
            get: { workspace.layout.fullStripForVideo },
            set: { workspace.setVideoStrip(full: $0) }
        ))
        .help("Off: a video gets one slim row of thumbnails and a larger picture. On: it keeps the full strip with names.")
    }
}

/// View menu additions (`UX-134`, `UX-022`): Inspector side toggle and Collapse All / Expand All Sections.
private struct ViewSectionCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("ViewSectionCommands")
        let _ = (settings.expandedSections, settings.collapsedSections)
        let layout = workspace.layout
        Button(layout.side == .right ? "Inspector on Left" : "Inspector on Right") {
            let nextSide: LayoutSide = layout.side == .right ? .left : .right
            workspace.changeLayout { $0.setSide(nextSide) }
        }
        .help(layout.side == .right
              ? "Move the navigation rail and Inspector to the left side of the window."
              : "Move the navigation rail and Inspector to the right side of the window.")

        let anyOpen = workspace.hasAnyExpandedSectionInCurrentScope
        let inspectorVisible = layout.inspector
        Button(anyOpen ? "Collapse All Sections" : "Expand All Sections") {
            for scope in [workspace.currentSectionScope] {
                workspace.setAllSections(!anyOpen, in: scope)
            }
        }
        .disabled(!inspectorVisible)
        .help(!inspectorVisible
              ? "Inspector is hidden."
              : (anyOpen
                 ? "Close every section on this tab. Reset UI reopens the starting section."
                 : "Open every section on this tab."))

        Button("Reset UI", action: workspace.resetUI)
            .help(workspace.resetUIDetail)
    }
}

/// Go menu (`UX-023`, `UX-024`): Command Palette… (`⌘K`), then every destination generated from `Page`, with each
/// sub-page under its tab.
private struct GoMenuCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("GoMenuCommands")
        let loaded = ActionAvailability.when(workspace.loadedExamples, disabledReason: "Library is still loading.")
        Button("Command Palette…", action: workspace.openCommandPalette)
            .menuShortcut(.commandPalette, in: settings.shortcuts)
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "Search commands, tabs, styles, and files."))

        let goToTimeAvailability = ActionAvailability.firstBlocker([
            loaded,
            .when(workspace.selection != nil && workspace.isVideo && workspace.duration > 0,
                  disabledReason: "Needs a selected video clip."),
        ])
        Button("Go to Time…", action: workspace.openGoToTime)
            .disabled(goToTimeAvailability.isDisabled)
            .help(goToTimeAvailability.tooltip(whenEnabled: "Jump the playhead to an exact timestamp or timecode."))

        Button("Camera") { workspace.perform(.openCamera) }
            .menuShortcut(.openCamera, in: settings.shortcuts)
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "Pick, finish and copy pictures from a connected Sony camera, or shoot from here."))

        let finish = ActionAvailability.firstBlocker([
            loaded, .when(workspace.finishUnavailableReason == nil, disabledReason: (workspace.finishUnavailableReason ?? "") + "."),
        ])
        Button("Style & Send") { workspace.perform(.styleAndSend) }
            .menuShortcut(.styleAndSend, in: settings.shortcuts)
            .disabled(finish.isDisabled)
            .help(finish.tooltip(whenEnabled: "Put one look, Auto and crop on every five-star photo, then export them."))

        Divider()

        let policy = workspace.activeTabPolicy
        let hasProject = workspace.projectSession.hasActiveProject
        ForEach(Array(Page.goMenuGroups.enumerated()), id: \.offset) { index, group in
            let visibleGroup = group.filter { destination in
                if destination == .settings || destination == .help || destination == .updates { return true }
                guard hasProject else { return false }
                return policy.isPageAllowed(destination.automationName)
            }
            if !visibleGroup.isEmpty {
                if index > 0 {
                    Divider()
                }
                ForEach(visibleGroup, id: \.self) { destination in
                    let title = destination.goMenuTitle(for: policy)
                    Button(title) {
                        if destination == .unify {
                            if policy.isVisible(.composite) && !policy.isVisible(.unify) {
                                workspace.openCompositeTab()
                            } else {
                                workspace.openUnifyTab()
                            }
                        } else if destination == .record, let section = policy.recordSectionForKind {
                            workspace.record.section = section
                            workspace.page = .record
                        } else if destination == .batch && !policy.isVisible(.batch) && policy.isVisible(.workflows) {
                            workspace.page = .automation
                        } else {
                            workspace.page = destination
                            if !hasProject && (destination == .settings || destination == .help || destination == .updates) {
                                workspace.showLayoutRegion(.inspector)
                            }
                        }
                    }
                    .menuShortcut(destination.shortcut, in: settings.shortcuts)
                    .disabled(loaded.isDisabled)
                    .help(loaded.tooltip(whenEnabled: destination.railDetail(for: policy)))

                    if destination == .media && workspace.supportsCollections {
                        Button("Collections") {
                            workspace.open(.collections)
                        }
                        .disabled(loaded.isDisabled)
                        .help(loaded.tooltip(whenEnabled: "Open Collections on Media to build ordered sets of photos and film frames."))
                    }
                }
            }
        }
    }
}

/// Media menu (`UX-023`): triage marks, Cull Mode (`⌥C`), crop/zoom, frame capture and Enhance.
/// Unmodified single-key shortcuts (`P`, `X`, `U`, `C`, `1`, `2`, `E`) render as trailing label text so they
/// never hijack `ShortcutRouter` or focused text fields.
private struct MediaMenuCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject var cull: CullController
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("MediaMenuCommands")
        let loaded = ActionAvailability.when(workspace.loadedExamples, disabledReason: "Library is still loading.")

        Group {
            let markAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.shortcutContext.markUnavailableReason),
            ])
            Button(MenuShortcutHelper.singleKeyTitle("Five Stars", action: .markPick, in: settings.shortcuts)) {
                workspace.markCurrent(.pick)
            }
            .menuShortcut(.markPick, in: settings.shortcuts)
            .disabled(markAvailability.isDisabled)
            .help(markAvailability.tooltip(whenEnabled: "Give the current file or selection five stars."))

            let rejectAvailability = ActionAvailability.firstBlocker([
                markAvailability,
                .when(!workspace.collectionsActive && !workspace.clipsActive, disabledReason: "Reject isn’t used here."),
            ])
            Button(MenuShortcutHelper.singleKeyTitle("Reject", action: .markReject, in: settings.shortcuts)) {
                workspace.markCurrent(.reject)
            }
            .menuShortcut(.markReject, in: settings.shortcuts)
            .disabled(rejectAvailability.isDisabled)
            .help(rejectAvailability.tooltip(whenEnabled: "Reject the current file or selection."))

            Button(MenuShortcutHelper.singleKeyTitle("Clear Stars", action: .clearMark, in: settings.shortcuts)) {
                workspace.markCurrent(.unmarked)
            }
            .menuShortcut(.clearMark, in: settings.shortcuts)
            .disabled(markAvailability.isDisabled)
            .help(markAvailability.tooltip(whenEnabled: "Remove the five stars or reject from the current file or selection."))

            let cullAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.paletteUnavailableReason(.toggleCullMode)),
            ])
            Toggle(MenuShortcutHelper.singleKeyTitle("Cull Mode", action: .toggleCullMode, in: settings.shortcuts), isOn: Binding(
                get: { cull.isCullMode },
                set: { workspace.setCullMode($0) }
            ))
            .menuShortcut(.toggleCullMode, in: settings.shortcuts)
            .disabled(cullAvailability.isDisabled)
            .help(cullAvailability.tooltip(whenEnabled: "Toggle Cull mode on Media for burst grouping and triage."))
        }

        Divider()

        Group {
            let cropAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.paletteUnavailableReason(.crop)),
            ])
            let cropBaseTitle = workspace.cropEditing ? "Apply Crop" : "Edit Crop"
            Button(MenuShortcutHelper.singleKeyTitle(cropBaseTitle, action: .crop, in: settings.shortcuts)) {
                if workspace.cropEditing {
                    workspace.finishCrop()
                } else {
                    workspace.beginCrop()
                }
            }
            .menuShortcut(.crop, in: settings.shortcuts)
            .disabled(cropAvailability.isDisabled)
            .help(cropAvailability.tooltip(
                whenEnabled: workspace.cropEditing
                    ? "Apply the current crop to this file."
                    : "Open the interactive crop frame on the current file."
            ))

            ViewerZoomChoices(workspace: workspace)
        }

        Divider()

        Group {
            let saveFrameAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.paletteUnavailableReason(.grabFrame)),
                .from(disabledReason: workspace.rawPictureUnavailableReason(for: workspace.selection)),
                .when(workspace.selection != nil && workspace.isVideo && workspace.duration > 0,
                      disabledReason: "Needs a selected video clip."),
            ])
            Button("Save Frame to Exports", action: workspace.saveCurrentFrameToExports)
                .menuShortcut(.grabFrame, in: settings.shortcuts)
                .disabled(saveFrameAvailability.isDisabled)
                .help(saveFrameAvailability.tooltip(whenEnabled: "Save the current graded video frame directly to the project's Exports folder."))

            Button("Save Frame As…", action: workspace.saveCurrentFrame)
                .disabled(saveFrameAvailability.isDisabled)
                .help(saveFrameAvailability.tooltip(whenEnabled: "Save the current graded video frame to a chosen location at full resolution."))

            let copyFrameAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.paletteUnavailableReason(.copyFrame)),
                .from(disabledReason: workspace.rawPictureUnavailableReason(for: workspace.selection)),
                .when(workspace.selection != nil && workspace.isVideo && workspace.duration > 0,
                      disabledReason: "Needs a selected video clip."),
            ])
            Button("Copy Graded Frame", action: workspace.copyCurrentFrame)
                .menuShortcut(.copyFrame, in: settings.shortcuts)
                .disabled(copyFrameAvailability.isDisabled)
                .help(copyFrameAvailability.tooltip(whenEnabled: "Copy the current graded video frame to the clipboard at full resolution."))

            Button("Set Playhead as Reel Cover", action: workspace.setReelCoverToPlayhead)
                .menuShortcut(.setReelCover, in: settings.shortcuts)
                .disabled(saveFrameAvailability.isDisabled)
                .help(saveFrameAvailability.tooltip(whenEnabled: "Use the current playhead frame as this clip's Instagram Reel Cover image."))

            Button("Find Frames…", action: workspace.openFrameFinder)
                .disabled(saveFrameAvailability.isDisabled)
                .help(saveFrameAvailability.tooltip(whenEnabled: "Find still pictures in this video by what is said, by time or by moment, and export them."))

            if workspace.supportsCollections {
                let targets = Array(workspace.selectedTargets)
                let addAvailability = ActionAvailability.firstBlocker([
                    loaded,
                    .when(!workspace.collectionsActive && !workspace.clipsActive, disabledReason: "Select photos or a video in Media first."),
                    .when(!targets.isEmpty, disabledReason: "Select a photo or video first."),
                ])
                Menu("Add to Collection") {
                    CollectionAddMenuItems(
                        collections: workspace.collections,
                        onChooseExisting: { id in
                            workspace.collections.addFromMedia(files: targets, to: id)
                        },
                        onNewCollection: {
                            workspace.collections.promptNewCollection(pendingMedia: targets)
                        }
                    )
                }
                .disabled(addAvailability.isDisabled)
                .help(addAvailability.tooltip(whenEnabled: "Add the selected photos or the shown video frame to a collection."))

                let clipsVideo = workspace.singleSelectedVideoForClips
                let clipsAvailability = ActionAvailability.firstBlocker([
                    loaded,
                    .when(clipsVideo != nil, disabledReason: "Select a single video first."),
                ])
                Button("Make Clip Sequence…") {
                    if let video = clipsVideo { workspace.clips.open(film: video) }
                }
                .disabled(clipsAvailability.isDisabled)
                .help(clipsAvailability.tooltip(whenEnabled: "Split this video into a numbered sequence of short clips to review and export."))
            }

            let enhanceAvailability = ActionAvailability.firstBlocker([
                loaded,
                .from(disabledReason: workspace.paletteUnavailableReason(.enhance)),
            ])
            Button(MenuShortcutHelper.singleKeyTitle("Enhance", action: .enhance, in: settings.shortcuts),
                   action: workspace.triggerEnhanceShortcut)
                .menuShortcut(.enhance, in: settings.shortcuts)
                .disabled(enhanceAvailability.isDisabled)
                .help(enhanceAvailability.tooltip(whenEnabled: "Run automatic colour and tone enhancement on the current file."))
        }
    }
}

/// Clip menu: the cutting commands for the clip on the timeline, with their keys. Keys without Command are shown in
/// the title, as in the Media menu.
///
/// Nothing here may read the playhead: the menu would then be rebuilt on every frame of playback. Commands that need
/// it at the right place say so in the status bar instead.
private struct ClipMenuCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject private var settings = LuttySettings.shared

    private var clipReady: ActionAvailability {
        .firstBlocker([
            .when(workspace.loadedExamples, disabledReason: "Library is still loading."),
            .when(workspace.selection != nil && workspace.isVideo && workspace.duration > 0,
                  disabledReason: "Select a video first."),
            .when(workspace.columnRegions.transport == .clip,
                  disabledReason: "Open the video on an editing tab first."),
        ])
    }

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("ClipMenuCommands")
        let ready = clipReady
        Group {
            item(.split, "Cut the shot in two at the playhead.", ready)
            item(.trimStartToPlayhead, "Remove the part of the shot before the playhead.", ready)
            item(.trimEndToPlayhead, "Remove the part of the shot after the playhead.", ready)
            item(.deleteSection, title: workspace.timelineDeleteTitle,
                 "Delete what is selected on the timeline. Undo restores it.",
                 .firstBlocker([ready, .from(disabledReason: workspace.timelineDeleteUnavailableReason)]))
        }

        Divider()

        Group {
            item(.openSegmentSpeed, title: "Shot Speed…",
                 "Change the speed of the selected shot, or of the shot at the playhead.", ready)
            item(.freezeFrame, "Hold the frame at the playhead as a still.", ready)
            let transitionReady = ActionAvailability.firstBlocker([
                ready,
                .when(!TimelineCutJoin.adjacentCutJoins(in: workspace.timelineSegments, transitions: []).isEmpty,
                      disabledReason: "Split the clip first. A transition needs a cut between two shots."),
            ])
            Menu("Add Transition") {
                ForEach(TimelineTransitionKind.allCases, id: \.self) { kind in
                    Button(kind.displayName) { workspace.addTransitionAtCurrentCut(kind) }
                }
            }
            .disabled(transitionReady.isDisabled)
            .help(transitionReady.tooltip(whenEnabled: "Add a transition at the selected cut, or at the cut nearest the playhead."))
        }

        Divider()

        Group {
            item(.addTitle, "Add a title at the playhead and type its words on the picture.", ready)
            item(.addMoment, "Mark the frame at the playhead as a moment.", ready)
            item(.findMoments, "Look through the clip for its best moments.",
                 .firstBlocker([ready, .when(!workspace.moments.running,
                                             disabledReason: "Wait for the current analysis to finish.")]))
            item(.detectShots, "Find the places where the picture changes, and suggest cuts there.",
                 .firstBlocker([ready, .from(disabledReason: workspace.paletteUnavailableReason(.detectShots))]))
        }

        Divider()

        Group {
            let timelineReady = ActionAvailability.from(
                disabledReason: workspace.timelineViewUnavailableReason(.toggleSnapping))
            Toggle(title(.toggleSnapping, "Snapping"), isOn: Binding(
                get: { workspace.timelineSnappingEnabled },
                set: { _ in workspace.toggleTimelineSnapping() }
            ))
            .menuShortcut(.toggleSnapping, in: settings.shortcuts)
            .disabled(timelineReady.isDisabled)
            .help(timelineReady.tooltip(whenEnabled: "Pull a dragged edge to nearby cuts, moments and the playhead."))

            Toggle(title(.rippleDelete, "Close Gap After Delete"), isOn: Binding(
                get: { settings.rippleDelete },
                set: { workspace.rippleDelete = $0 }
            ))
            .menuShortcut(.rippleDelete, in: settings.shortcuts)
            .disabled(ready.isDisabled)
            .help(ready.tooltip(whenEnabled: "Move later shots up when you delete one. Turn it off to leave a gap."))

            item(.timelineZoomIn, "Show less time, with more detail.", timelineReady)
            item(.timelineZoomOut, "Show more of the timeline.", timelineReady)
            item(.timelineFit, "Show the whole timeline.", timelineReady)
            item(.resetCuts, "Remove every cut, speed change and freeze from this clip. Undo restores them.",
                 .firstBlocker([ready, .when(workspace.grade.timeline.hasEdits,
                                             disabledReason: "This clip has no cuts to reset.")]))
        }
    }

    private func title(_ action: ShortcutAction, _ name: String) -> String {
        MenuShortcutHelper.singleKeyTitle(name, action: action, in: settings.shortcuts)
    }

    /// A menu item that runs `action`. `showsKey` is false where the action's key means something else.
    private func item(_ action: ShortcutAction, title name: String? = nil, _ detail: String,
                      _ availability: ActionAvailability, showsKey: Bool = true) -> some View {
        Button(showsKey ? title(action, name ?? action.title) : name ?? action.title) { workspace.perform(action) }
            .menuShortcut(showsKey ? action : nil, in: settings.shortcuts)
            .disabled(availability.isDisabled)
            .help(availability.tooltip(whenEnabled: detail))
    }
}

/// The Edit menu's Revert Edits (`⌥⇧⌘R`), its only menu item (`UX-023`, `UXP-9`).
private struct RevertEditsMenuButton: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var settings: LuttySettings

    var body: some View {
        let availability = ActionAvailability.firstBlocker([
            .when(workspace.loadedExamples, disabledReason: "Library is still loading."),
            .when(!workspace.clipsActive, disabledReason: "Revert Edits isn’t used in Clip Sequences."),
            .when(workspace.selection != nil, item: "Revert Edits", requirement: "select media first"),
            .when(workspace.selection.map { workspace.isEdited($0) } ?? false, disabledReason: "No edits to revert."),
        ])
        let fileName = workspace.selection?.itemName ?? "this file"
        Button("Revert Edits", action: workspace.resetCurrentEdits)
            .menuShortcut(.resetEdits, in: settings.shortcuts)
            .disabled(availability.isDisabled)
            .help(availability.tooltip(
                whenEnabled: "Revert edits on \(fileName) to its original look. Undo (⌘Z) restores them."
            ))
    }
}

/// Help menu (`UX-023`, `UX-127`): replaces SwiftUI’s default Help item so there is one working Lutty Help (`⌘?`)
/// item below macOS AppKit’s automatic Help search field.
private struct HelpMenuCommands: View {
    let workspace: Workspace
    @ObservedObject var refresh: MenuRefresh
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View { workspace.ignoringSliderTicks { items } }

    @ViewBuilder private var items: some View {
        let _ = BodyCounts.note("HelpMenuCommands")
        let loaded = ActionAvailability.when(workspace.loadedExamples, disabledReason: "Library is still loading.")
        Button("Lutty Help") {
            workspace.openHelp()
        }
            .menuShortcut(.helpTab, in: settings.shortcuts,
                          fallback: KeyboardShortcut("?", modifiers: .command))
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "Open Lutty Help and guided tutorials."))
        Button("Tutorials") {
            workspace.openInspectorSection("help.tutorials")
        }
        .disabled(loaded.isDisabled)
        .help(loaded.tooltip(whenEnabled: "Open step-by-step guided tutorials on bundled media."))
        Button("What’s New") {
            workspace.openInspectorSection("updates.whatsNew")
        }
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "See what is new in each Lutty release."))
        Button(MenuShortcutHelper.singleKeyTitle("Keyboard Shortcuts", action: .showShortcuts, in: settings.shortcuts),
               action: workspace.toggleShortcutGuide)
            .menuShortcut(.showShortcuts, in: settings.shortcuts)
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "See every key that works on this screen."))
        Button("Customise Shortcuts…", action: workspace.customiseShortcuts)
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "Change keyboard shortcuts in Settings."))
        Button("Command Palette…", action: workspace.openCommandPalette)
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "Search commands, tabs, styles, and files."))

        Divider()

        Button("Copy Debug Info", action: workspace.copyDebugInfo)
            .disabled(loaded.isDisabled)
            .help(loaded.tooltip(whenEnabled: "Copy app version, system details, and workspace diagnostics to the clipboard."))
    }
}

private struct SafeZoneGuideCommands: View {
    // Observes `workspace.layoutStore` via Swift Observation when the guide changes elsewhere (plan 65 UX-011).
    let workspace: Workspace

    var body: some View {
        let layout = workspace.layout
        Menu("Safe-Zone Guides") {
            // Toggles rather than an inline Picker, which draws its own separators above and below.
            ForEach(SafeZoneGuide.allCases) { guide in
                Toggle(guide.title, isOn: Binding(
                    get: { layout.safeZoneGuide == guide },
                    set: { if $0 { workspace.setSafeZoneGuide(guide) } }
                ))
            }
            Divider()
            Toggle("Show 3:4 Grid Crop on Reel", isOn: Binding(
                get: { layout.showReelGridCrop },
                set: { workspace.setShowReelGridCrop($0) }
            ))
        }
    }
}

/// Watches window focus and text editing so the Edit menu's Undo/Redo pair re-renders when the focused
/// field's undo state changes (plan 65 UX-009). The pair observes `Workspace` for document titles, but
/// typing never touches `Workspace`, so without this the rendered item keeps whatever title and enabled
/// state the document had — and a disabled `⌘Z` item swallows the key equivalent before AppKit can reach
/// the field editor's undo manager, breaking text undo outright. The tracker caches no undo state for the
/// menu to read: `UnifiedHistoryMenuCommands` re-resolves the live first responder on every render and
/// again when an item fires; this object only bumps `revision` when that resolution may have changed.
@MainActor
private final class TextUndoMenuTracker: ObservableObject {
    static let shared = TextUndoMenuTracker()

    @Published private(set) var revision = 0

    private var tokens: [NSObjectProtocol] = []
    private var snapshot: Snapshot?

    private struct Snapshot: Equatable {
        var managerID: ObjectIdentifier?
        var canUndo: Bool
        var canRedo: Bool
        var undoTitle: String
        var redoTitle: String
    }

    private init() { start() }

    /// The undo manager of the key window's focused editable text, mirroring `ShortcutRouter`'s text check
    /// (editable or field editor, no marked IME text) so the menu and `⌘Z` always agree. Non-nil whenever
    /// such a field is editing, even with empty stacks: the field owns Undo while editing, so an empty
    /// stack shows a disabled "Undo" rather than falling back to the document's next edit.
    static func currentTextUndoManager() -> UndoManager? {
        guard let textView = NSApp.keyWindow?.firstResponder as? NSTextView,
              textView.isEditable || textView.isFieldEditor,
              !textView.hasMarkedText()
        else { return nil }
        return textView.undoManager
    }

    private func start() {
        snapshot = Self.makeSnapshot()
        // Undo-manager notes arrive for every manager in the app; `refresh()` re-snapshots only the key
        // window's focused field, so unrelated managers never bump `revision`.
        let names: [NSNotification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSText.didBeginEditingNotification,
            NSText.didChangeNotification,
            NSText.didEndEditingNotification,
            NSControl.textDidBeginEditingNotification,
            NSControl.textDidChangeNotification,
            NSControl.textDidEndEditingNotification,
            .NSUndoManagerDidCloseUndoGroup,
            .NSUndoManagerDidUndoChange,
            .NSUndoManagerDidRedoChange,
        ]
        for name in names {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
    }

    private func refresh() {
        let next = Self.makeSnapshot()
        guard next != snapshot else { return }
        snapshot = next
        revision &+= 1
    }

    private static func makeSnapshot() -> Snapshot {
        guard let manager = currentTextUndoManager() else {
            return Snapshot(managerID: nil, canUndo: false, canRedo: false, undoTitle: "", redoTitle: "")
        }
        return Snapshot(managerID: ObjectIdentifier(manager), canUndo: manager.canUndo,
                        canRedo: manager.canRedo, undoTitle: manager.undoMenuItemTitle,
                        redoTitle: manager.redoMenuItemTitle)
    }
}

/// The Edit menu's single Undo/Redo pair with `History…` below it (plan 65 UX-009, UXP-7), replacing the
/// system `.undoRedo` group. Titles name the next step and its target: media edits use
/// `EditHistoryLabelFormatter` so the menu matches the preview tray and History, and the reel, Composite,
/// Capture Layout Studio and Workflows › Graph stacks use their own step titles. While an editable text field
/// is first responder, the pair names and performs that field's undo instead (`"Undo Typing"`), enabled from
/// the field's own stacks; `TextUndoMenuTracker` re-renders the pair as focus and typing change, and the
/// manager is re-resolved again when an item fires. Each document branch touches its lazily created
/// workspace (`unify`, `record`) only while that history document is active, exactly as the retired
/// per-document items did.
struct UnifiedHistoryMenuCommands: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var textUndo = TextUndoMenuTracker.shared
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        pair
        Button("History…", action: workspace.openHistory)
            .menuShortcut(.showHistory, in: settings.shortcuts)
            .disabled(!workspace.loadedExamples)
            .help(workspace.loadedExamples
                  ? "Browse and step through the edit history for the current file."
                  : "Library is still loading.")
        RevertEditsMenuButton(workspace: workspace, settings: settings)
        let copyProblem = workspace.virtualCopyProblem(workspace.selection)
        Button(Workspace.createVirtualCopyLabel) {
            if let file = workspace.selection { workspace.askForVirtualCopy(of: file) }
        }
            .disabled(copyProblem != nil)
            .help(copyProblem ?? Workspace.createVirtualCopyDetail)
        if workspace.activeProject?.kind == .mediaEdit {
            let renameProblem = workspace.renameVirtualCopyProblem(workspace.selection)
            Button(Workspace.renameVirtualCopyLabel) {
                if let file = workspace.selection { workspace.askToRenameVirtualCopy(file) }
            }
                .disabled(renameProblem != nil)
                .help(renameProblem ?? Workspace.renameVirtualCopyDetail)
        }
    }

    @ViewBuilder private var pair: some View {
        // Consumed only so a tracker bump re-renders the pair; the manager below is re-resolved live.
        let _ = textUndo.revision
        if let manager = TextUndoMenuTracker.currentTextUndoManager() {
            HistoryMenuPair(undoTitle: manager.undoMenuItemTitle, redoTitle: manager.redoMenuItemTitle,
                            canUndo: manager.canUndo, canRedo: manager.canRedo,
                            undo: performUndo, redo: performRedo)
        } else if workspace.clipsActive {
            UnifiedClipsHistoryMenuItems(workspace: workspace, clips: workspace.clips,
                                         undo: performUndo, redo: performRedo)
        } else {
            switch workspace.historyDocument {
            case .edits:
                UnifiedEditsHistoryMenuItems(workspace: workspace, undo: performUndo, redo: performRedo)
            case .reel:
                UnifiedReelHistoryMenuItems(workspace: workspace, unify: workspace.unify,
                                            undo: performUndo, redo: performRedo)
            case .composite:
                UnifiedCompositeHistoryMenuItems(workspace: workspace, composite: workspace.record.composite,
                                                 undo: performUndo, redo: performRedo)
            case .recordCapture:
                UnifiedRecordCaptureHistoryMenuItems(workspace: workspace, record: workspace.record,
                                                     undo: performUndo, redo: performRedo)
            case .workflowGraph:
                UnifiedWorkflowGraphHistoryMenuItems(workspace: workspace, automation: workspace.automation,
                                                     undo: performUndo, redo: performRedo)
            case .collections:
                UnifiedCollectionsHistoryMenuItems(workspace: workspace, collections: workspace.collections,
                                                   undo: performUndo, redo: performRedo)
            }
        }
    }

    // Resolved again when the item fires, so the keyboard path stays correct even if focus changed after
    // the menu last rendered. While a text field is editing it owns the step (an empty stack is a no-op,
    // never a document undo); document steps go through the one router, `Workspace.performHistory(_:)`.
    private func performUndo() {
        if let manager = TextUndoMenuTracker.currentTextUndoManager() {
            if manager.canUndo { manager.undo() }
        } else {
            workspace.performHistory(.undo)
        }
    }

    private func performRedo() {
        if let manager = TextUndoMenuTracker.currentTextUndoManager() {
            if manager.canRedo { manager.redo() }
        } else {
            workspace.performHistory(.redo)
        }
    }
}

/// One titled Undo/Redo pair. Key equivalents follow the effective `ShortcutAction.undo`/`.redo` bindings
/// (plan 65 UX-011) when a binding can be a real menu equivalent: Command-modified, with a key SwiftUI can
/// express. Anything else — an unmodified or ⌃/⌥-only chord (AppKit menus only match Command-modified
/// equivalents), a function or physical `code-` key (no `KeyEquivalent`), or no binding at all — keeps the
/// standard `⌘Z`/`⇧⌘Z` here and stays routed by `ShortcutRouter`, whose keys the modified menu equivalents
/// never intercept.
private struct HistoryMenuPair: View {
    @ObservedObject private var settings = LuttySettings.shared
    let undoTitle: String
    let redoTitle: String
    let canUndo: Bool
    let canRedo: Bool
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        Button(undoTitle, action: undo)
            .disabled(!canUndo)
            .keyboardShortcut(MenuShortcutHelper.historyShortcut(
                for: .undo, in: settings.shortcuts,
                standard: KeyboardShortcut("z", modifiers: .command)
            ))
            .help(canUndo ? "Undo the last action." : "Nothing to undo.")
        Button(redoTitle, action: redo)
            .disabled(!canRedo)
            .keyboardShortcut(MenuShortcutHelper.historyShortcut(
                for: .redo, in: settings.shortcuts,
                standard: KeyboardShortcut("z", modifiers: [.command, .shift])
            ))
            .help(canRedo ? "Redo the last undone action." : "Nothing to redo.")
    }
}

private struct UnifiedEditsHistoryMenuItems: View {
    @ObservedObject var workspace: Workspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let undoTitle = workspace.formattedHistoryTitle(for: .undo, document: .edits)
        let redoTitle = workspace.formattedHistoryTitle(for: .redo, document: .edits)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: undoTitle != nil,
            canRedo: redoTitle != nil,
            undo: undo, redo: redo)
    }
}

private struct UnifiedReelHistoryMenuItems: View {
    let workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let _ = (unify.canUndo, unify.canRedo, unify.undoTitle, unify.redoTitle)
        let undoTitle = workspace.formattedHistoryTitle(for: .undo, document: .reel)
        let redoTitle = workspace.formattedHistoryTitle(for: .redo, document: .reel)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: unify.canUndo,
            canRedo: unify.canRedo,
            undo: undo, redo: redo)
    }
}

private struct UnifiedCompositeHistoryMenuItems: View {
    let workspace: Workspace
    @ObservedObject var composite: CompositeWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let _ = (composite.canUndo, composite.canRedo, composite.undoTitle, composite.redoTitle)
        let undoTitle = workspace.formattedHistoryTitle(for: .undo, document: .composite)
        let redoTitle = workspace.formattedHistoryTitle(for: .redo, document: .composite)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: composite.canUndo,
            canRedo: composite.canRedo,
            undo: undo, redo: redo)
    }
}

private struct UnifiedRecordCaptureHistoryMenuItems: View {
    let workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let _ = (record.canUndoLayout, record.canRedoLayout, record.undoLayoutTitle, record.redoLayoutTitle)
        let undoTitle = workspace.formattedHistoryTitle(for: .undo, document: .recordCapture)
        let redoTitle = workspace.formattedHistoryTitle(for: .redo, document: .recordCapture)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: record.canUndoLayout,
            canRedo: record.canRedoLayout,
            undo: undo, redo: redo)
    }
}

private struct UnifiedWorkflowGraphHistoryMenuItems: View {
    let workspace: Workspace
    @ObservedObject var automation: AutomationWorkspace
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let _ = (automation.canUndoGraph, automation.canRedoGraph, automation.undoGraphTitle, automation.redoGraphTitle)
        let undoTitle = workspace.formattedHistoryTitle(for: .undo, document: .workflowGraph)
        let redoTitle = workspace.formattedHistoryTitle(for: .redo, document: .workflowGraph)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: automation.canUndoGraph,
            canRedo: automation.canRedoGraph,
            undo: undo, redo: redo)
    }
}

private struct UnifiedCollectionsHistoryMenuItems: View {
    let workspace: Workspace
    @ObservedObject var collections: CollectionsController
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let _ = (collections.canUndo, collections.canRedo, collections.undoTitle, collections.redoTitle)
        let undoTitle = workspace.formattedHistoryTitle(for: .undo, document: .collections)
        let redoTitle = workspace.formattedHistoryTitle(for: .redo, document: .collections)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: collections.canUndo,
            canRedo: collections.canRedo,
            undo: undo, redo: redo)
    }
}

private struct UnifiedClipsHistoryMenuItems: View {
    let workspace: Workspace
    @ObservedObject var clips: ClipSequenceController
    let undo: () -> Void
    let redo: () -> Void

    var body: some View {
        let _ = (clips.canUndo, clips.canRedo, clips.undoTitle, clips.redoTitle)
        let undoTitle = workspace.formattedClipsHistoryTitle(for: .undo)
        let redoTitle = workspace.formattedClipsHistoryTitle(for: .redo)
        HistoryMenuPair(
            undoTitle: undoTitle ?? "Undo",
            redoTitle: redoTitle ?? "Redo",
            canUndo: clips.canUndo,
            canRedo: clips.canRedo,
            undo: undo, redo: redo)
    }
}
