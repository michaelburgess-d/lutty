import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

@main
struct LuttyApp: App {
    @StateObject private var workspace = Workspace()
    @NSApplicationDelegateAdaptor(ExportAppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            Group {
                if workspace.loadedExamples {
                    WorkspaceView(workspace: workspace)
                        .task(id: workspace.autoTaskKey) { await workspace.refreshAuto() }
                        .task(id: workspace.exportPreviewKey) { await workspace.refreshExportPreview() }
                } else {
                    Color.clear
                }
            }
            .frame(minWidth: 820, minHeight: 570)
            .preferredColorScheme(.dark)
            .task {
                LuttyProfiler.active?.monitorMainThread()
                await workspace.loadExamples()
                appDelegate.workspace = workspace
                await workspace.automation.load()
            }
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandMenu("Lutty Tools") {
                Button("Empty Preview Cache", action: workspace.clearPreviewCache)
                Button("Copy Debug Info", action: workspace.copyDebugInfo)
                    .disabled(!workspace.loadedExamples)
                if let profile = LuttyProfiler.active {
                    Button("Reveal Profiling Log") { NSWorkspace.shared.activateFileViewerSelecting([profile.url]) }
                }
                Divider()
                Button("Quick Export", action: workspace.quickExport)
                    .disabled(!workspace.loadedExamples)
                Button("AI Generation") { workspace.page = .generation }
                Button("Automation") { workspace.page = .automation }
                Button("Workflows") { workspace.page = .workflows }
                Button("Settings…") { workspace.page = .settings }
            }
            CommandGroup(replacing: .help) {
                Button("Lutty Tutorials") { workspace.page = .help }
            }
            CommandGroup(after: .undoRedo) {
                Button("Undo Edit") { workspace.applyHistory(.undo) }
                    .disabled(!workspace.editHistory.availability(.undo).canApply)
                Button("Redo Edit") { workspace.applyHistory(.redo) }
                    .disabled(!workspace.editHistory.availability(.redo).canApply)
                Button("Edit History", action: workspace.openHistory)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Folder…", action: workspace.openFolder)
                    .disabled(!workspace.loadedExamples)
                Button("Add Media Files…", action: workspace.importMedia)
                    .disabled(!workspace.loadedExamples)
                Button("Import Styles…", action: workspace.importLooks)
                    .disabled(!workspace.loadedExamples)
            }
        }
    }
}

enum Page: String, CaseIterable {
    case media = "Media"
    case looks = "Styles"
    case picture = "Picture"
    case audio = "Audio"
    case text = "Text"
    case export = "Export"
    case unify = "Unify"
    case batch = "Batch"
    case generation = "AI Generation"
    case automation = "Automation"
    case workflows = "Workflows"
    case settings = "Settings"
    case help = "Help"

    var icon: String {
        switch self {
        case .media: "photo.on.rectangle.angled"
        case .looks: "camera.filters"
        case .picture: "crop"
        case .audio: "waveform"
        case .text: "textformat"
        case .export: "square.and.arrow.up"
        case .unify: "film.stack"
        case .batch: "square.stack"
        case .generation: "sparkles.rectangle.stack"
        case .automation: "flowchart"
        case .workflows: "folder"
        case .settings: "gearshape"
        case .help: "questionmark.circle"
        }
    }

    var detail: String {
        switch self {
        case .media: "Open folders and browse photos, videos, and examples."
        case .looks: "Import, browse, and apply styles and color transforms."
        case .picture: "Crop the selected picture or clip and adjust the viewer zoom."
        case .audio: "Adjust stereo EQ, levels, loudness and voice cleanup."
        case .text: "Add titles, text overlays, and watermarks."
        case .export: "Choose an output preset, framing, and destination."
        case .unify: "Turn many photos and videos into one finished video with a chosen style."
        case .batch: "Apply shared picture settings and export multiple files."
        case .generation: "Generate images, videos, and vector artwork with OpenRouter."
        case .automation: "Record edits and build a workflow."
        case .workflows: "Browse saved workflows and send them to Batch."
        case .settings: "Configure keyboard shortcuts, tooltips and appearance."
        case .help: "Learn Lutty with step-by-step tutorials."
        }
    }

    var automationName: String {
        switch self {
        case .looks: "looks"
        case .generation: "generation"
        default: rawValue.lowercased()
        }
    }

    var shortcut: ShortcutAction? {
        switch self {
        case .media: .mediaTab
        case .looks: .stylesTab
        case .picture: .pictureTab
        case .audio: .audioTab
        case .text: .textTab
        case .export: .exportTab
        case .unify: .unifyTab
        case .batch: .batchTab
        case .generation: .generationTab
        case .automation: .automationTab
        case .workflows: .workflowsTab
        case .settings: .settingsTab
        case .help: nil
        }
    }
}

@MainActor
struct WorkspaceView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var navigation = Navigation()

    @MainActor private final class Navigation: ObservableObject {
        @Published var settingsSection = SettingsSection.keyboard
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    workspaceContent(inspectorWidth: LuttyTheme.inspectorWidth(windowWidth: geometry.size.width))
                    if !workspace.previewFullscreen {
                        Rectangle().fill(LuttyTheme.divider).frame(width: 1)
                        navigationRail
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
            if !workspace.previewFullscreen && (workspace.exporting || workspace.status != workspace.selection?.lastPathComponent) {
                Divider()
                HStack {
                    Text(workspace.status)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer()
                    if workspace.exporting { ProgressView().controlSize(.small) }
                }
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
            }
        }
        .background(LuttyTheme.canvas)
        .tint(LuttyTheme.accent)
        .foregroundStyle(LuttyTheme.primary)
        .font(LuttyTheme.bodyFont)
        .luttyFormControls()
        .overlayPreferenceValue(TutorialTargetPreference.self) { targets in
            TutorialCoach(workspace: workspace, anchors: targets)
        }
        .environment(\.guidedTutorials, workspace.tutorials)
        .ignoresSafeArea(.container, edges: workspace.nativeFullscreen ? .top : [])
        .background(PreviewWindowProbe(workspace: workspace))
        .dropDestination(for: URL.self) { urls, _ in workspace.dropFiles(urls) }
    }

    @ViewBuilder
    private func workspaceContent(inspectorWidth: CGFloat) -> some View {
        switch workspace.page {
        case .settings:
            fullPage(LuttySettingsPanel(section: $navigation.settingsSection, paneWidth: inspectorWidth))
        case .generation:
            fullPage(GenerationPanel(workspace: workspace, model: workspace.generation, paneWidth: inspectorWidth))
        case .automation:
            fullPage(AutomationPanel(workspace: workspace, automation: workspace.automation, paneWidth: inspectorWidth))
        case .workflows:
            fullPage(WorkflowsPanel(workspace: workspace, automation: workspace.automation, paneWidth: inspectorWidth))
        case .help:
            fullPage(TutorialPanel(workspace: workspace, paneWidth: inspectorWidth))
        default:
            LuttyWorkspaceSplit(width: inspectorWidth, page: workspace.page, showsInspector: !workspace.previewFullscreen) {
                if workspace.page == .batch {
                    BatchBrowser(workspace: workspace)
                } else if workspace.page == .unify {
                    UnifyBrowser(workspace: workspace, unify: workspace.unify)
                } else {
                    editor
                }
            } inspector: {
                editorControls
            }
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

    private var editor: some View {
        GeometryReader { geometry in
            let layout = workspace.previewLayout(in: geometry.size)
            VStack(spacing: 0) {
                previewCanvas
                    .frame(height: layout.canvasHeight)
                if workspace.isVideo {
                    HStack(spacing: 4) {
                        TransportView(workspace: workspace)
                        VideoFrameActions(workspace: workspace).padding(.trailing, 8)
                    }
                    .background(LuttyTheme.rail)
                    VStack(spacing: 0) {
                        TimelineEditor(workspace: workspace)
                        AudioTimeline(workspace: workspace)
                    }
                    .background(LuttyTheme.rail)
                }
                if layout.styleCarouselHeight > 0 {
                    PhotoStyleCarousel(workspace: workspace)
                        .frame(height: layout.styleCarouselHeight)
                }
                if layout.filmstripHeight > 0 {
                    Filmstrip(workspace: workspace)
                        .frame(height: layout.filmstripHeight)
                        .background(LuttyTheme.rail)
                }
            }
        }
    }

    private var previewCanvas: some View {
        ZStack {
            Color.black
            if let snapshot = workspace.captureImage {
                Image(nsImage: snapshot)
                    .resizable()
                    .accessibilityHidden(true)
            } else if workspace.selection != nil {
                Viewer(workspace: workspace)
            } else {
                GeometryReader { geometry in
                    if settings.showArt, let artwork = Self.backdrop {
                        Image(nsImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .accessibilityHidden(true)
                    }
                }
                VStack(spacing: 14) {
                    Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34))
                    Text("Drop photos, videos, folders, or style files")
                        .foregroundStyle(.secondary)
                    LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon, shortcut: .mediaTab) {
                        workspace.page = .media
                    }
                }
            }
            if workspace.cropEditing { CropOverlay(workspace: workspace) }
            if let mask = workspace.activeBrushMask {
                GeometryReader { proxy in
                    StyleBrushCanvas(pictureFrame: workspace.fittedCanvasFrame(in: proxy.size),
                                     framing: workspace.currentFraming,
                                     brush: workspace.styleBrush, mask: mask, onStroke: workspace.addStroke)
                }
            }
        }
        .overlay(alignment: .topTrailing) {
            if workspace.selection != nil {
                HStack(spacing: 6) {
                    if !workspace.previewFullscreen {
                        LuttyIconButton(title: "Clean Up", systemImage: "wand.and.stars",
                                        detail: "Open AI cleanup for the selected media.",
                                        action: workspace.openCleanup)
                    }
                    PreviewFullscreenButton(workspace: workspace)
                }
                .padding(9)
            }
        }
    }

    private static let backdrop = Bundle.main.url(forResource: "ViewerBackdrop", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))

    private static let editingTabs: [Page] = [.media, .looks, .picture, .audio, .text, .export]
    private static let utilityTabs: [Page] = [.unify, .batch, .generation]

    private var navigationRail: some View {
        VStack(spacing: 6) {
            GeometryReader { geometry in
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(Self.editingTabs, id: \.self) { tab($0) }
                            Divider().padding(.horizontal, 5)
                            ForEach(Self.utilityTabs, id: \.self) { tab($0) }
                            tab(.automation)
                            tab(.workflows)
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
                       showHistory: $workspace.showEditHistory,
                       canReset: workspace.selection != nil, reset: workspace.resetCurrentEdits) { direction, scope, target in
                workspace.applyHistory(direction, scope: scope, through: target)
            }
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
        let active = workspace.page == page
        return Button {
            workspace.page = page
            workspace.tutorials.perform(.tab(page))
        } label: {
            RailIcon(symbol: page.icon, selected: active)
        }
        .buttonStyle(.plain)
        .optionTooltip(page.rawValue, detail: page.detail, placement: .left, action: page.shortcut)
        .accessibilityLabel(page.rawValue)
        .accessibilityAddTraits(active ? .isSelected : [])
        .tutorialTarget(.tab(page))
    }

    @ViewBuilder private var editorControls: some View {
        switch workspace.page {
        case .media:
            MediaPanel(workspace: workspace)
        case .looks:
            StylesPanel(workspace: workspace)
        case .picture:
            PicturePanel(workspace: workspace)
        case .audio:
            AudioPanel(workspace: workspace)
        case .text:
            TextPanel(workspace: workspace)
        case .export:
            ExportPanel(workspace: workspace)
        case .unify:
            UnifyPanel(workspace: workspace, unify: workspace.unify)
        case .batch:
            BatchPanel(workspace: workspace)
        case .generation, .automation, .workflows, .settings, .help:
            EmptyView()
        }
    }
}

@Observable @MainActor
private final class PlaybackPosition {
    var seconds = 0.0
}

@MainActor
final class Workspace: ObservableObject {
    let jobs = BackgroundJobs()
    lazy var generation = GenerationWorkspace(jobMonitor: jobs)
    let automation = AutomationWorkspace()
    let photos = PhotosWorkspace()
    private(set) lazy var unify: UnifyWorkspace = {
        unifyLoaded = true
        let model = UnifyWorkspace(jobs: jobs)
        model.grades = { [weak self] files in self?.unifyGrades(for: files) ?? [] }
        return model
    }()
    /// Set once `unify` exists, so quitting can ask about its work without creating it.
    private var unifyLoaded = false
    let tutorials = GuidedTutorials()
    @Published private(set) var nativeFullscreen = false
    @Published private(set) var previewMode = PreviewMode.editor
    @Published var previewGallery = UserDefaults.standard.string(forKey: "LuttyPreviewGallery")
        .flatMap(PreviewGallery.init(rawValue:)) ?? .filmstrip {
        didSet { UserDefaults.standard.set(previewGallery.rawValue, forKey: "LuttyPreviewGallery") }
    }
    var previewFullscreen: Bool { !previewMode.showsEditorChrome }
    private weak var previewWindow: NSWindow?
    private var requestedNativeFullscreen = false
    private var previewTransition: PreviewTransition?
    private var previewTransitionTimeout: Task<Void, Never>?

    private enum PreviewTransition { case entering, leaving }

    func connectPreviewWindow(_ window: NSWindow) {
        previewWindow = window
        let active = window.styleMask.contains(.fullScreen)
        if nativeFullscreen != active { updateNativeFullscreen(active, window: window) }
    }

    func updateNativeFullscreen(_ active: Bool, window: NSWindow) {
        guard previewWindow === window else { return }
        if nativeFullscreen != active { nativeFullscreen = active }
        if active, previewTransition == .entering {
            previewTransitionTimeout?.cancel()
            previewTransition = nil
            if requestedNativeFullscreen { previewMode = .fullscreen }
        } else if !active {
            previewTransitionTimeout?.cancel()
            previewTransition = nil
            requestedNativeFullscreen = false
            if previewFullscreen { previewMode = .editor }
        }
    }

    func togglePreviewFullscreen() {
        guard previewTransition == nil else { return }
        if previewFullscreen {
            leavePreviewFullscreen()
        } else if selection != nil {
            cancelStylePreview()
            if let window = previewWindow, window.isVisible, !nativeFullscreen {
                requestedNativeFullscreen = true
                transitionNativePreview(.entering, in: window)
            } else {
                previewMode = .fullscreen
            }
        }
    }

    private func leavePreviewFullscreen() {
        if previewTransition == .entering { requestedNativeFullscreen = false }
        guard previewFullscreen else { return }
        if requestedNativeFullscreen, let window = previewWindow, window.isVisible {
            requestedNativeFullscreen = false
            transitionNativePreview(.leaving, in: window)
        } else {
            previewMode = .editor
        }
    }

    private func transitionNativePreview(_ direction: PreviewTransition, in window: NSWindow) {
        previewTransition = direction
        window.toggleFullScreen(nil)
        // AppKit can reject a transition. Restore a usable layout if no completion arrives.
        previewTransitionTimeout?.cancel()
        previewTransitionTimeout = Task { [weak self, weak window] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, let window, window === previewWindow,
                  previewTransition == direction else { return }
            nativeFullscreen = window.styleMask.contains(.fullScreen)
            previewTransition = nil
            if direction == .entering, requestedNativeFullscreen, selection != nil {
                requestedNativeFullscreen = nativeFullscreen
                previewMode = .fullscreen
            } else {
                requestedNativeFullscreen = false
                previewMode = .editor
            }
        }
    }

    var hasPhotoStyles: Bool { page == .media && selection != nil && !isVideo && !previewFullscreen }

    func previewLayout(in size: CGSize) -> LuttyCore.PreviewLayout {
        let displaySize: CGSize
        if page == .export, let plan = exportPreviewPlan {
            displaySize = CGSize(width: plan.width, height: plan.height)
        } else if cropEditing {
            displaySize = activeFraming.canvas.size
        } else if brushEditing {
            displaySize = currentFraming.canvas.size
        } else {
            displaySize = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
        }
        return LuttyCore.PreviewLayout(in: size, video: isVideo, displaySize: displaySize, mode: previewMode,
                                       hasFilmstrip: !visibleMedia.isEmpty, hasPhotoStyles: hasPhotoStyles,
                                       mediaGallery: page == .media ? previewGallery : nil)
    }

    func doubleClickPreview() {
        guard page == .media, selection != nil else { return }
        togglePreviewFullscreen()
    }

    func openCleanup() { openCleanup(at: playhead) }

    private func openCleanup(at editedTime: Double) {
        guard let selection else { return }
        let sourceTime = if isVideo && isCaptureSession && sourceDuration == 0 {
            editedTime
        } else if isVideo {
            grade.timeline.sourceTime(at: editedTime, sourceDuration: sourceDuration)
        } else {
            nil as Double?
        }
        generation.openCleanup(source: selection, playhead: sourceTime, input: grade.input, rendering: grade.rendering,
                               technicalLUT: grade.input.isLog ? grade.technicalLook.flatMap { styleFiles[$0.id] } : nil,
                               exposure: grade.picture.exposure, warmth: grade.picture.warmth)
        page = .generation
    }
    @Published private(set) var selection: URL?
    @Published private(set) var media: [URL] = [] { didSet { invalidateMediaLists() } }
    @Published private(set) var examples: [URL] = [] { didSet { cachedExamples = nil } }
    @Published var showExamples = true
    @Published private(set) var mediaSelection: Set<URL> = []
    @Published var mediaSearch = "" { didSet { invalidateMediaLists() } }
    @Published var mediaKind = MediaKind.all { didSet { invalidateMediaLists() } }
    @Published var mediaSort = MediaSort.name { didSet { invalidateMediaLists() } }
    @Published var includeSubfolders = false
    @Published var styleSearch = ""
    @Published var searchFocusRequest = 0
    @Published var styleCollection: StyleCollection?
    let workflow = WorkflowStore()
    @Published private(set) var editHistory = EditHistory()
    @Published var showEditHistory = false
    private var applyingEditHistory = false
    private var editIntent: (label: String, scope: EditScope, resetCuts: Bool)?
    let posters = MediaPosters()
    private var posterCache = PinnedLRUCache<URL>()
    private let rawPreviewCache = PreviewMedia.RawPreviewCache()
    private(set) var currentFolder: URL?
    private var mediaDates: [URL: Date] = [:]
    private var pendingPosters: Set<URL> = []
    private var selectionAnchor: URL?
    private var cachedMedia: [URL]?
    private var cachedMarkedMedia: (revision: Int, urls: [URL])?
    private var cachedExamples: [URL]?

    private func invalidateMediaLists() {
        cachedMedia = nil
        cachedMarkedMedia = nil
        cachedExamples = nil
    }

    var visibleMedia: [URL] {
        let sorted: [URL]
        if let cachedMedia {
            sorted = cachedMedia
        } else {
            sorted = filteredMedia(media)
            cachedMedia = sorted
        }
        guard workflow.mediaMarkFilter != nil else { return sorted }
        let revision = workflow.markRevision
        if let cachedMarkedMedia, cachedMarkedMedia.revision == revision { return cachedMarkedMedia.urls }
        let marked = workflow.visibleMarkedMedia(sorted)
        cachedMarkedMedia = (revision, marked)
        return marked
    }

    private func filteredMedia(_ urls: [URL]) -> [URL] {
        let filtered = urls.filter { url in
            let kind = GradeEngine.isVideo(url) ? MediaKind.video : .still
            return (mediaKind == .all || mediaKind == kind) &&
                (mediaSearch.isEmpty || url.lastPathComponent.localizedCaseInsensitiveContains(mediaSearch))
        }
        return filtered.sorted { left, right in
            if mediaSort == .modified {
                let a = mediaDates[left] ?? .distantPast
                let b = mediaDates[right] ?? .distantPast
                if a != b { return a > b }
            }
            return left.lastPathComponent.localizedStandardCompare(right.lastPathComponent) == .orderedAscending
        }
    }

    var visibleExamples: [URL] {
        if let cachedExamples { return cachedExamples }
        let result = filteredMedia(examples)
        cachedExamples = result
        return result
    }

    func mediaTitle(_ url: URL) -> String {
        let name = url.deletingPathExtension().lastPathComponent
        guard examples.contains(url) else { return name }
        return switch name {
        case "Lavender-Rec709": "Lavender · Rec.709"
        case "Lavender-Stereo-Demo": "Lavender · Stereo"
        case "Pacific-Arena-Cove-Stereo": "Pacific Ocean · Stereo"
        case "Lavender-SLog3-Cine-Derived": "Lavender · S-Log3"
        case "SLog3-Cine-MovingChart": "Moving color chart"
        case "Sony-a7IV": "Sony a7 IV · RAW"
        case "Sony-RX100V-Flower": "Sony RX100 V · RAW"
        default: url.deletingPathExtension().lastPathComponent
        }
    }

    @Published private(set) var looks: [Cube] = []
    @Published private(set) var unsupportedStyles: [URL: String] = [:]
    let stockStyles = StockLook.allCases.filter { $0 != .natural }.map { Cube(stock: $0) }
    let originalStyleID = UUID()
    private struct StyleHoverPreview {
        let id: UUID
        let look: Cube?
    }

    @Published private var styleHoverPreview: StyleHoverPreview?
    private var pendingStylePreviewID: UUID?
    private var styleHoverTask: Task<Void, Never>?
    @Published var selectedStyleLayer: UUID?
    @Published var selectedTextOverlay: UUID?
    @Published var styleBrush = StyleBrushSettings()

    var activeBrushMask: StyleMaskMode? {
        guard page == .looks, styleBrush.enabled, sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        return grade.styleLayers.first {
            $0.id == selectedStyleLayer && $0.mask.usesBrush && $0.enabled && $0.styleKey != nil
        }?.mask
    }

    var brushEditing: Bool { activeBrushMask != nil }

    var styleLayerChoices: [StyleLayerChoice] {
        (stockStyles + looks).compactMap { cube in
            styleToken(cube).map { StyleLayerChoice(id: $0, title: cube.title) }
        }
    }

    private var importedLayerStyles: [String: Cube] {
        Dictionary(uniqueKeysWithValues: looks.compactMap { cube in
            styleFiles[cube.id].map { ($0.path, cube) }
        })
    }

    var currentFraming: PictureFraming {
        PictureFraming(source: CGRect(origin: .zero, size: sourceSize), geometry: grade.geometry)
    }

    var activeFraming: PictureFraming {
        PictureFraming(source: CGRect(origin: .zero, size: sourceSize), geometry: activeGeometry)
    }

    func fittedSourceFrame(in size: CGSize) -> CGRect {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return .zero }
        let scale = min(size.width / sourceSize.width, size.height / sourceSize.height)
        let fitted = CGSize(width: sourceSize.width * scale, height: sourceSize.height * scale)
        return CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    func fittedCanvasFrame(in size: CGSize) -> CGRect {
        let canvas = (cropEditing ? activeFraming : currentFraming).canvas.size
        guard canvas.width > 0, canvas.height > 0 else { return .zero }
        let scale = min(size.width / canvas.width, size.height / canvas.height)
        let fitted = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        return CGRect(x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
                      width: fitted.width, height: fitted.height)
    }

    func addStroke(_ stroke: StyleBrushStroke) {
        guard brushEditing, let index = grade.styleLayers.firstIndex(where: { $0.id == selectedStyleLayer }) else { return }
        grade.styleLayers[index].strokes.append(stroke)
    }
    @Published var copyStyleInput = false
    @Published private(set) var styleNotice: String?
    let styleThumbnails = StyleThumbnailRenderer()
    @Published private(set) var styleThumbnailGeneration = 0
    @Published private(set) var exportPreviewPlan: ProductionExport.Plan?
    private let previewEngine = GradeEngine()
    private(set) var frameRevision = 0
    struct AutoAnalysisKey: Hashable {
        let source: URL?
        let modified: Date?
        let input: InputProfile
        let mode: AutoMode
        let technical: UUID?
    }
    struct AutoTaskKey: Equatable {
        let analysis: AutoAnalysisKey
        let needsAdjustment: Bool
    }
    private var autoResults: [AutoAnalysisKey: AutoAdjustment] = [:]
    private var loadedAutoKey: AutoAnalysisKey?
    @Published var compareMode: String?
    var applyingCreativeStyles: Bool {
        grade.look != nil || grade.styleLayers.contains { $0.enabled && $0.styleKey != nil }
    }

    func tileStyle(_ look: Cube) -> StyleLayerDecision? {
        guard let key = styleToken(look) else { return nil }
        if let layer = grade.styleLayers.first(where: { $0.styleKey == key && $0.mask == .whole }) { return layer }
        guard styleToken(grade.look) == key else { return nil }
        return StyleLayerDecision(id: originalStyleID, name: look.title, styleKey: key, strength: grade.strength)
    }

    private func promoteLegacyStyle(in settings: inout Grade) {
        guard let old = settings.look, let key = styleToken(old) else { return }
        settings.styleLayers.insert(.init(name: old.title, styleKey: key, strength: settings.strength), at: 0)
        settings.look = nil
    }

    func activateStyleTile(_ look: Cube?, mode: StyleTileSelection = .only) {
        cancelStylePreview()
        if styleBrush.enabled { styleBrush.enabled = false }
        var settings = grade
        if let look {
            guard let key = styleToken(look) else { return }
            promoteLegacyStyle(in: &settings)
            settings.look = nil
            selectedStyleLayer = mode.apply(key: key, name: look.title, to: &settings.styleLayers)
            if settings.styleLayers != grade.styleLayers || grade.look != nil {
                let enabled = settings.styleLayers.first { $0.id == selectedStyleLayer }?.enabled ?? false
                let label = mode == .only ? "Choose " : (enabled ? "Enable " : "Disable ")
                edit(label + look.title, scope: .styles, grade: settings)
            }
        } else if mode == .only, settings.look != nil || !settings.styleLayers.isEmpty {
            settings.look = nil
            mode.apply(key: nil, name: "", to: &settings.styleLayers)
            selectedStyleLayer = nil
            edit("Clear Style Layers", scope: .styles, grade: settings)
        }
    }

    func scheduleStylePreview(_ look: Cube?) {
        guard page == .looks || hasPhotoStyles, let source = selection else { return }
        cancelStylePreview()
        let id = look?.id ?? originalStyleID
        pendingStylePreviewID = id
        let delay = LuttySettings.shared.stylePreviewDelay
        styleHoverTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
            guard let self, self.page == .looks || self.hasPhotoStyles, self.selection == source,
                  self.pendingStylePreviewID == id, !Task.isCancelled else { return }
            self.styleHoverPreview = StyleHoverPreview(id: id, look: look)
            self.styleHoverTask = nil
        }
    }

    func endStylePreview(_ look: Cube?) {
        let id = look?.id ?? originalStyleID
        if pendingStylePreviewID == id || styleHoverPreview?.id == id { cancelStylePreview() }
    }

    private func cancelStylePreview() {
        styleHoverTask?.cancel()
        styleHoverTask = nil
        pendingStylePreviewID = nil
        if styleHoverPreview != nil { styleHoverPreview = nil }
    }

    func scrollStyleStrength(_ look: Cube, by amount: Double) {
        guard let key = styleToken(look) else { return }
        var settings = grade
        promoteLegacyStyle(in: &settings)
        guard let index = settings.styleLayers.firstIndex(where: { $0.styleKey == key && $0.mask == .whole }) else { return }
        let current = settings.styleLayers[index].strength
        let strength = min(1, max(0, current + amount))
        if strength != current || grade.look != nil {
            settings.styleLayers[index].strength = strength
            grade = settings
        }
        let id = settings.styleLayers[index].id
        if selectedStyleLayer != id { selectedStyleLayer = id }
    }

    func applyHoverStyle(to settings: inout Grade) {
        guard let preview = styleHoverPreview else { return }
        settings.look = nil
        settings.styleLayers = []
        guard let look = preview.look, let key = styleToken(look) else { return }
        var layer = tileStyle(look) ?? StyleLayerDecision(id: preview.id, name: look.title, styleKey: key)
        layer.enabled = true
        settings.styleLayers = [layer]
    }

    var visibleStyles: [Cube] {
        let available = styleCollection.map { collection in
            stockStyles.filter { $0.stockLook?.collection == collection }
        } ?? (stockStyles + looks)
        return available.filter { styleSearch.isEmpty || $0.title.localizedCaseInsensitiveContains(styleSearch) }
    }
    private var autoKey: AutoAnalysisKey {
        AutoAnalysisKey(source: selection, modified: selection.flatMap { mediaDates[$0] },
                        input: isVideo ? grade.input : .display, mode: grade.autoMode,
                        technical: isVideo ? grade.technicalLook?.id : nil)
    }
    private var hasCurrentAuto: Bool { loadedAutoKey == autoKey }
    var currentAutoAdjustment: AutoAdjustment? {
        if hasCurrentAuto, let adjustment = grade.autoAdjustment { return adjustment }
        return autoResults[autoKey]
    }
    private var needsAutoAnalysis: Bool {
        guard let selection else { return false }
        return grade.autoMode.resolved(for: selection, input: autoKey.input) != .off
    }
    var autoTaskKey: AutoTaskKey {
        AutoTaskKey(analysis: autoKey,
                    needsAdjustment: needsAutoAnalysis && (!hasCurrentAuto || grade.autoAdjustment == nil))
    }
    var exportPreviewKey: String {
        guard page == .export, let selection else { return "" }
        return [selection.path, exportTarget.rawValue, exportAspect.rawValue, exportFill.rawValue,
                String(exportMatteWidth), exportMatteColor, grade.crop.rawValue,
                String(describing: grade.cropRectangle), String(describing: grade.customCropRatio),
                String(describing: grade.cropVariants), String(describing: grade.geometry),
                String(duration), String(describing: grade.timeline),
                exportSettings(for: selection).sorted { $0.key < $1.key }.description]
            .joined(separator: "|")
    }

    @Published private(set) var status = "Open a folder or drop files to start."
    @Published private(set) var previewLoadFailed = false
    @Published private(set) var matroskaOpenFailed = false
    @Published private(set) var exporting = false
    @Published var exportTarget = ExportTarget.instagramFeed {
        didSet { exportLocation = [.highDefImage, .highDefVideo].contains(exportTarget) }
    }
    @Published var exportAspect = ExportAspect.keep
    @Published var exportFill = ProductionExport.FillMode.color
    @Published var exportMatteWidth = 0.04
    @Published var exportMatteColor = "ffffff"
    @Published var exportDirectory: URL?
    @Published var deliveryBudget = DeliveryBudget()
    @Published var batchSelection: Set<URL> = []
    @Published var batchTarget = ExportTarget.custom
    @Published var batchCustomExport = CustomExportSettings()
    @Published var batchStyle = ""
    @Published var batchStyleStrength = 1.0
    @Published var batchApplyPicture = false
    @Published var batchPicture = PictureAdjustments()
    @Published var exportScope = AppExportScope.current
    @Published var exportLocation = false
    @Published var highDefCodec = "prores"
    @Published var customExport = CustomExportSettings(longEdge: "1920")
    @Published private(set) var exportJobs: [AppExportJob] = []
    private var exportTasks: [UUID: Task<Void, Never>] = [:]
    private var pausedExportVolumes: Set<String> = []
    @Published private(set) var duration = 0.0
    @Published private(set) var sourceDuration = 0.0 {
        didSet { refreshTimelineSegments() }
    }
    @Published private(set) var audioWaveform: StereoWaveform?
    @Published private(set) var audioChannelCount = 0
    @Published private(set) var audioLaneStatus = "Reading audio…"
    private var waveformTask: Task<Void, Never>?
    private var audioMixTask: Task<Void, Never>?
    private var loudnessAnalysis: AudioEditing.LoudnessAnalysis?
    @Published private(set) var audioPlaybackSession: AudioEditing.PlaybackSession?
    private weak var audioPlaybackItem: AVPlayerItem?

    func openAudioTools() {
        guard isVideo else { return }
        page = .audio
    }

    private func resetAudioPreview() {
        waveformTask?.cancel()
        audioMixTask?.cancel()
        loudnessAnalysis = nil
        audioPlaybackSession = nil
        audioPlaybackItem = nil
        audioWaveform = nil
        audioChannelCount = 0
        audioLaneStatus = "Reading audio…"
    }

    private func loadAudioWaveform(for item: AVPlayerItem) {
        waveformTask?.cancel()
        waveformTask = Task { [weak self, weak item] in
            guard let self, let item else { return }
            do {
                let channels = try await AudioEditing.channelCount(for: item.asset)
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioChannelCount = channels
                if channels == 0 {
                    audioLaneStatus = "No audio track"
                    return
                }
                let waveform = try await AudioEditing.waveform(for: item.asset, bins: 360)
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioWaveform = waveform
                audioLaneStatus = waveform == nil ? "Waveform unavailable" : ""
            } catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioLaneStatus = "Waveform unavailable"
            }
        }
    }

    private func updatePlayerMute() {
        player.isMuted = grade.audio.muted || grade.audio.removed || !(speed > 0 && speed <= 3)
    }

    private func refreshAudioMix() {
        updatePlayerMute()
        audioMixTask?.cancel()
        guard let item = player.currentItem else { return }
        let asset = item.asset
        let source = AudioEditing.PlaybackSource(asset)
        let edits = grade.audio
        let cachedAnalysis = edits.normalizeLoudness
            ? loudnessAnalysis.flatMap { $0.matches(asset, edits: edits) ? $0 : nil }
            : nil

        let existingSession = audioPlaybackItem === item ? audioPlaybackSession : nil
        let needsAnalysis = edits.normalizeLoudness && !edits.silencesTrack && cachedAnalysis == nil
        existingSession?.update(edits: edits, analysis: cachedAnalysis)
        guard existingSession == nil || needsAnalysis else { return }

        audioMixTask = Task { [weak self, weak item] in
            guard let self, let item else { return }
            do {
                let session: AudioEditing.PlaybackSession
                if let existingSession {
                    session = existingSession
                } else {
                    // Attach the tap and the cut fades before starting a potentially long analysis.
                    var initialEdits = edits
                    if needsAnalysis { initialEdits.normalizeLoudness = false }
                    let built = try await AudioEditing.playbackSession(
                        for: source, edits: initialEdits, analysis: cachedAnalysis
                    )
                    guard !Task.isCancelled, player.currentItem === item else { return }
                    item.audioMix = built?.mix
                    audioPlaybackItem = item
                    audioPlaybackSession = built?.session
                    guard let built else { return }
                    session = built.session
                }
                guard needsAnalysis else { return }
                try await Task.sleep(for: .milliseconds(80))
                let analysis = try await AudioEditing.measureLoudness(for: source, edits: edits)
                guard !Task.isCancelled, player.currentItem === item else { return }
                loudnessAnalysis = analysis
                session.update(edits: edits, analysis: analysis)
            } catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                status = "Audio preview: \(error.localizedDescription)"
            }
        }
    }
    @Published var selectedTimelineSegment: UUID?
    private var gapFrame = false
    var showingTimelineGap: Bool { gapFrame }

    func gapGrade(from grade: Grade) -> Grade {
        var result = Grade()
        result.crop = grade.crop
        result.cropRectangle = grade.cropRectangle
        result.customCropRatio = grade.customCropRatio
        result.geometry = grade.geometry
        result.textOverlays = grade.textOverlays
        return result
    }

    private(set) var timelineSegments: [TimelineSegment] = []

    private func refreshTimelineSegments() {
        timelineSegments = grade.timeline.segments(sourceDuration: sourceDuration)
    }

    var canDeleteTimelineSegment: Bool {
        let segments = timelineSegments
        guard let selected = segments.first(where: { $0.id == selectedTimelineSegment }) else { return false }
        return selected.isGap ? rippleDelete : segments.filter { !$0.isGap }.count > 1
    }

    var rippleDelete: Bool {
        get { UserDefaults.standard.object(forKey: "rippleDelete") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "rippleDelete")
            grade.timeline.rippleDelete = newValue
        }
    }

    func selectTimelineSegment(_ segment: TimelineSegment) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        selectedTimelineSegment = segment.id
        scrub(to: segment.start, precise: true)
    }

    func splitTimeline() { splitTimeline(at: playhead) }

    func splitTimeline(at seconds: Double) {
        guard let selected = selection, isVideo, seconds > 0, seconds < duration else { return }
        let cuts = grade.timeline
        let revision = navigationRevision
        Task { [weak self] in
            guard let self else { return }
            var updatedCuts = cuts
            guard let frames = try? await videoTimeline(),
                  let split = try? await updatedCuts.split(at: seconds, using: frames),
                  selection == selected, grade.timeline == cuts, navigationRevision == revision else { return }
            var next = grade
            next.timeline = updatedCuts
            edit("Split Section", scope: .timeline, grade: next)
            if tutorials.run?.source == selected { tutorials.perform(.split) }
            selectedTimelineSegment = split.id
            playhead = split.time.seconds
            queueSeek(to: split.time, precise: true)
        }
    }

    func deleteTimelineSegment() {
        if let selectedTimelineSegment { deleteTimelineSegment(selectedTimelineSegment) }
    }

    func deleteTimelineSegment(_ id: UUID) {
        guard let url = selection, let segment = timelineSegments.first(where: { $0.id == id }) else { return }
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.delete(segmentID: id, sourceDuration: sourceDuration) else { return }
        edit(segment.isGap ? "Close Gap" : "Delete Section", scope: .timeline, grade: next)
        selectedTimelineSegment = nil
        let currentTime = queuedSeek?.time ?? activeSeek ?? player.currentTime()
        let resumeTime = rippleDelete ? segment.startTime :
            (currentTime.isNumeric ? currentTime : TimelineEdits.roundedTime(playhead))
        reloadTimeline(url, at: resumeTime)
    }

    func resetTimeline() {
        guard let url = selection, grade.timeline.hasEdits else { return }
        let originalTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) ?? playhead
        var next = grade
        next.timeline.reset()
        edit("Reset All Cuts", scope: .timeline, grade: next, resetCuts: true)
        selectedTimelineSegment = nil
        reloadTimeline(url, at: originalTime)
    }

    func beginTextPreviewEdit(_ id: UUID) {
        if playing {
            let displayedTime = overlayTime
            stopTransport()
            invalidateNavigation()
            if let displayedTime { playhead = displayedTime }
        }
        selectedTextOverlay = id
    }

    func commitTextPreviewEdit(_ overlay: TextOverlay, replacing original: TextOverlay, on asset: URL, resized: Bool) {
        guard page == .text, selection == asset, overlay != original,
              let index = grade.textOverlays.firstIndex(of: original) else { return }
        var next = grade
        next.textOverlays[index] = overlay
        edit(resized ? "Resize Text Overlay" : "Move Text Overlay", scope: .text, grade: next)
    }

    func deleteTextOverlay(_ id: UUID) {
        guard let index = grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        var next = grade
        next.textOverlays.remove(at: index)
        edit("Delete Overlay", scope: .text, grade: next)
        if selectedTextOverlay == id {
            selectedTextOverlay = next.textOverlays.isEmpty ? nil :
                next.textOverlays[min(index, next.textOverlays.count - 1)].id
        }
    }

    func resetCurrentEdits() {
        guard let source = selection else { return }
        let originalTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) ?? playhead
        let wasEditedTimeline = grade.timeline.hasEdits
        let wasCropping = cropEditing
        cancelCrop()
        var reset = Grade()
        reset.input = PreviewMedia.defaultInput(
            for: source,
            inherited: snapshot.inheritedDefaults?[source.path]?.input.flatMap(InputProfile.init(rawValue:))
        )
        reset.autoMode = .off
        reset.layerStyles = importedLayerStyles
        reset.timeline.rippleDelete = rippleDelete
        cancelStylePreview()
        selectedStyleLayer = nil
        selectedTextOverlay = nil
        selectedTimelineSegment = nil
        styleBrush.enabled = false
        edit("Reset Edits", scope: .media, grade: reset, resetCuts: true)
        if wasEditedTimeline, isVideo { reloadTimeline(source, at: originalTime) }
        if wasCropping { beginCrop() }
    }

    private func reloadTimeline(_ url: URL, at time: Double) {
        reloadTimeline(url, at: TimelineEdits.roundedTime(time))
    }

    private func reloadTimeline(_ url: URL, at time: CMTime) {
        loadTask?.cancel()
        stopTransport()
        invalidateNavigation()
        timelineTask?.cancel()
        timelineTask = nil
        queuedSeek = nil
        activeSeek = nil
        if let endObservation {
            NotificationCenter.default.removeObserver(endObservation)
            self.endObservation = nil
        }
        itemStatusObservation = nil
        player.replaceCurrentItem(with: nil)
        videoOutput = nil
        lastPixels = nil
        lastFrameTime = nil
        gapFrame = false
        frameRevision += 1
        duration = grade.timeline.duration(sourceDuration: sourceDuration)
        playhead = min(time.seconds, duration)
        loadVideo(url, startingAt: time)
    }
    @Published private(set) var playing = false

    private(set) var profileTabRequest: UInt64?
    private(set) var profilePreviewRequest: UInt64?
    private var profileSeekWaitingForFrame: UInt64?
    private var profileLastSeek: UInt64 = 0
    private var profileScrub: UInt64?

    @Published var page = Page.media {
        didSet {
            guard oldValue != page else { return }
            leavePreviewFullscreen()
            let profile = LuttyProfiler.active
            let pageName = page.automationName
            let trace = profile?.begin("tab.request", page: pageName, outcome: oldValue.automationName)
            profileTabRequest = trace
            profilePreviewRequest = trace
            defer {
                if let trace {
                    profile?.record("tab.state", trace: trace, since: trace, page: pageName)
                }
            }
            shortcuts.cancelHeld()
            OptionTooltips.dismissAll()
            compareMode = nil
            if oldValue == .picture, cropEditing { finishCrop() }
            if oldValue == .looks || oldValue == .media { cancelStylePreview() }
            if page == .picture { beginCrop() }
            if [.unify, .batch, .generation, .automation, .workflows, .settings, .help].contains(page), playing {
                stopTransport()
                invalidateNavigation()
            }
            if oldValue == .unify { unify.pausePlayback() }
            if page == .unify { unify.refresh() }
        }
    }
    @Published var grade = Grade() {
        didSet {
            if oldValue.timeline != grade.timeline { refreshTimelineSegments() }
            if oldValue.audio != grade.audio, !switchingMedia, isVideo { refreshAudioMix() }
            if oldValue.geometry.rawLensCorrection != grade.geometry.rawLensCorrection,
               !switchingMedia, !isVideo, let selection, selection.pathExtension.lowercased() == "arw" {
                loadStill(selection)
            }
            if oldValue.input != grade.input || oldValue.rendering != grade.rendering ||
                oldValue.look?.id != grade.look?.id ||
                oldValue.technicalLook?.id != grade.technicalLook?.id || oldValue.strength != grade.strength ||
                oldValue.crop != grade.crop || oldValue.cropRectangle != grade.cropRectangle ||
                oldValue.customCropRatio != grade.customCropRatio || oldValue.cropVariants != grade.cropVariants ||
                oldValue.geometry != grade.geometry ||
                oldValue.autoMode != grade.autoMode || oldValue.picture != grade.picture ||
                oldValue.styleLayers != grade.styleLayers || oldValue.textOverlays != grade.textOverlays ||
                oldValue.timeline != grade.timeline || oldValue.audio != grade.audio {
                if !switchingMedia, !applyingEditHistory, let selection {
                    let intent = editIntent.map { (label: $0.label, scope: $0.scope) } ?? labelEdit(from: oldValue)
                    let merge = editIntent == nil ? continuousEditKey(from: oldValue) : nil
                    if editHistory.record([EditHistoryChange(media: selection, before: oldValue, after: grade)],
                                          label: intent.label, scope: intent.scope, coalescingKey: merge) {
                        automation.capture(asset: selection, before: oldValue, after: grade,
                                           title: intent.label, mergeKey: merge,
                                           resetCuts: editIntent?.resetCuts ?? false)
                    }
                }
                updateSavedDecision()
            }
        }
    }
    @Published var zoom = 1.0
    private let playbackPosition = PlaybackPosition()
    var playhead: Double {
        get { playbackPosition.seconds }
        set { playbackPosition.seconds = newValue }
    }
    @Published private(set) var sourceSize = CGSize.zero {
        didSet {
            if page == .picture && oldValue == .zero { beginCrop() }
        }
    }
    @Published private(set) var cropEditing = false
    @Published private(set) var cropPreset = FrameCrop.original
    @Published var cropGuide = CropGuideOverlay(rawValue: UserDefaults.standard.string(forKey: "LuttyCropGuide") ?? "") ?? .thirds {
        didSet { UserDefaults.standard.set(cropGuide.rawValue, forKey: "LuttyCropGuide") }
    }
    @Published var geometryDragging = false
    let cropRegion = CropDraft()
    var activeCropPreset: FrameCrop { cropEditing ? cropPreset : grade.crop }
    var activeGeometry: PictureGeometry { cropEditing ? cropRegion.geometry : grade.geometry }
    var activeCustomCropRatio: Double? { cropEditing ? cropRegion.customRatio : grade.customCropRatio }
    var cropDragStart: CGRect?
    private var detectedFocalLength35: Double?
    @Published var speed = 1.0 {
        didSet {
            updatePlayerMute()
            if playing {
                invalidateNavigation()
                startTransport()
            }
        }
    }
    private var steppedPlayback: Task<Void, Never>?
    private var keyMonitor: Any?
    private let shortcuts = ShortcutRouter()
    private var shortcutFocusObserver: NSObjectProtocol?
    var viewportSize = CGSize.zero
    @Published private(set) var scrubbing = false
    private var queuedSeek: (time: CMTime, precise: Bool)?
    private var timelineTask: Task<VideoFrameTimeline, Error>?
    private var stepTask: Task<Void, Never>?
    private var stepPosition: CMTime?
    private var accumulatedSteps = 0
    private var navigationRevision = 0
    private var activeSeek: CMTime?
    private var seeking: Bool { activeSeek != nil }
    var pan = CGSize.zero

    let player = AVPlayer()
    let viewerRedraw = PassthroughSubject<Void, Never>()
    private var videoOutput: AVPlayerItemVideoOutput?
    private var videoOutputDelegate: VideoOutputPullDelegate?
    private var itemStatusObservation: NSKeyValueObservation?
    private var lastPixels: CVPixelBuffer? {
        didSet { decodedFrame = nil }
    }
    private var decodedFrame: (input: InputProfile, image: CIImage)?
    private(set) var stillImage: CIImage?
    private var orientation = CGAffineTransform.identity
    private var videoFrameRate = 30.0
    @Published private(set) var loadedExamples = false
    private var loadExamplesTask: Task<Void, Never>?
    private var captureReceipt: URL?
    private var captureContent: URL?
    var needsContentSnapshot: Bool { captureContent != nil }
    private var captureTargetTime: Double?
    private var lastFrameTime: Double?
    var overlayTime: Double? { isVideo ? (playing ? lastFrameTime ?? playhead : playhead) : nil }
    private var captureComplete = false
    @Published private(set) var captureImage: NSImage?
    private var decisions: [URL: Grade] = [:]
    private var importedLooks: Set<URL> = []
    private var styleImportTask: Task<Void, Never>?
    private var pendingStyleImports = 0
    private var styleFiles: [UUID: URL] = [:]
    @Published private(set) var recentFolders: [URL] = []
    @Published private(set) var missingFiles: [URL] = []
    private var snapshot = LibrarySnapshot()
    private var writeLibraryTask: Task<Void, Never>?
    private var saveEnabled = false
    private var switchingMedia = false
    private var loadTask: Task<Void, Never>?
    private var playerObservation: Any?
    private var playerRateObservation: NSKeyValueObservation?
    private var endObservation: NSObjectProtocol?
    var isVideo: Bool { selection.map(GradeEngine.isVideo) ?? false }
    var viewerPlaysContinuously: Bool { isVideo && (player.rate != 0 || seeking) }

    func requestViewerRedraw() {
        viewerRedraw.send()
    }

    private final class VideoOutputPullDelegate: NSObject, AVPlayerItemOutputPullDelegate, Sendable {
        let onMediaDataWillChange: @Sendable () -> Void

        nonisolated init(_ onMediaDataWillChange: @escaping @Sendable () -> Void) {
            self.onMediaDataWillChange = onMediaDataWillChange
        }

        nonisolated func outputMediaDataWillChange(_ sender: AVPlayerItemOutput) {
            onMediaDataWillChange()
        }
    }

    init() {
        profileTabRequest = LuttyProfiler.active?.begin("tab.request", page: page.automationName, outcome: "launch")
        profilePreviewRequest = profileTabRequest
        playerRateObservation = player.observe(\.rate, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.requestViewerRedraw() }
        }
        playerObservation = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15),
                                                           queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self, self.isVideo, !self.scrubbing, !self.seeking, time.seconds.isFinite else { return }
                let position = min(self.duration, max(0, time.seconds))
                if self.playhead != position { self.playhead = position }
            }
        }
    }

    func loadExamples() async {
        guard !loadedExamples else { return }
        if let loadExamplesTask {
            await loadExamplesTask.value
            return
        }
        let task = Task {
            await restoreLibraryAndExamples()
            installKeyboardControls()
            loadedExamples = true
        }
        loadExamplesTask = task
        await task.value
        loadExamplesTask = nil
    }

    private func restoreLibraryAndExamples() async {
        let arguments = CommandLine.arguments
        func value(_ name: String) -> String? {
            guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        captureReceipt = value("--capture-receipt").map { URL(fileURLWithPath: $0) }
        captureContent = value("--capture-content").map { URL(fileURLWithPath: $0) }
        captureTargetTime = value("--capture-time").flatMap(Double.init)
        if captureReceipt == nil {
            await loadLibrary()
            saveEnabled = true
        }
        if let pageName = value("--capture-page"),
           let requestedPage = Page.allCases.first(where: { $0.automationName == pageName || $0.rawValue.lowercased() == pageName }) {
            page = requestedPage
        }
        let samples = if let index = arguments.firstIndex(of: "--samples"), arguments.indices.contains(index + 1) {
            URL(fileURLWithPath: arguments[index + 1], isDirectory: true)
        } else {
            Bundle.main.resourceURL?.appending(path: "Samples")
        }
        if let samples, FileManager.default.fileExists(atPath: samples.path) {
            let exampleFolders = [samples.appending(path: "Media"), samples.appending(path: "Extra")]
            examples = exampleFolders.flatMap { (try? MediaFiles.scan($0, recursive: true)) ?? [] }
            await addAndWait([samples.appending(path: "Looks")] + examples)
        }
        if let filePath = value("--capture-file") {
            let file = URL(fileURLWithPath: filePath).standardizedFileURL
            if !media.contains(file) { await addAndWait([file]) }
            if media.contains(file) { select(file) }
        }
        if let lookPath = value("--capture-look") {
            let file = URL(fileURLWithPath: lookPath).standardizedFileURL
            if let look = try? await Cube.load(file: file) {
                if !importedLooks.contains(file) {
                    looks.append(look)
                    importedLooks.insert(file)
                }
                grade.look = looks.first { $0.title == look.title } ?? look
            }
        }
        if isCaptureSession && selection != nil {
            if arguments.contains("--capture-preview-fullscreen") { previewMode = .fullscreen }
            if arguments.contains("--capture-cleanup") { openCleanup(at: captureTargetTime ?? 0) }
        }
        if isCaptureSession, let name = value("--capture-tutorial"), let guide = TutorialGuide(rawValue: name) {
            page = .help
            tutorials.begin(guide)
        }
    }

    func openExample(_ url: URL) {
        if !media.contains(url) { add([url]) }
        select(url)
    }

    func openFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { openFolder(url) }
    }

    func openFolder(_ url: URL) {
        do {
            let files = try MediaFiles.scan(url, recursive: includeSubfolders)
            let styles = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                     options: .skipsHiddenFiles)
                .filter { Cube.supportedExtensions.subtracting(["png"]).contains($0.pathExtension.lowercased()) }
            add(files + styles, replaceMedia: true, prepareMedia: { [self] in
                currentFolder = url
                recentFolders.removeAll { $0 == url }
                recentFolders.insert(url, at: 0)
                recentFolders = Array(recentFolders.prefix(10))
                snapshot.recentFolders = recentFolders.map(\.path)
                scheduleLibraryWrite()
                mediaSelection = []
                mediaDates = [:]
                posterCache.clearEntries()
                posters.reset()
            }, completion: { [self] in
                if let selection { mediaSelection = [selection] }
            })
        } catch {
            status = error.localizedDescription
        }
    }

    func rescanFolder() {
        if let currentFolder { openFolder(currentFolder) }
    }

    func dropFiles(_ urls: [URL]) -> Bool {
        guard !urls.isEmpty else { return false }
        let dropSelection = selection
        let folder = urls.first { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        if let folder { openFolder(folder) }
        add(urls.filter { $0 != folder }, completion: { [self] in
            let canonical = urls.map(\.standardizedFileURL)
            let file = canonical.first { media.contains($0) }
            if let file { select(file) }
            if let style = canonical.last(where: {
                Cube.supportedExtensions.subtracting(["png"]).contains($0.pathExtension.lowercased())
            }), let imported = looks.last(where: { styleFiles[$0.id] == style }) {
                let target = file ?? (folder == nil ? dropSelection : selection)
                if target == selection {
                    grade.look = imported
                } else if let target {
                    let original = resolvedGrade(for: target)
                    var updated = original
                    updated.look = imported
                    applyGradeChanges([EditHistoryChange(media: target, before: original, after: updated)],
                                      grades: [target: updated], label: "Edit Style Layers", scope: .styles)
                }
            }
        })
        return true
    }

    func chooseMedia(_ url: URL, modifiers: NSEvent.ModifierFlags) {
        let visible = visibleMedia
        if modifiers.contains(.shift), let anchor = selectionAnchor,
           let start = visible.firstIndex(of: anchor), let end = visible.firstIndex(of: url) {
            mediaSelection.formUnion(visible[min(start, end)...max(start, end)])
            select(url, keepSelection: true)
        } else if modifiers.contains(.command) {
            if mediaSelection.contains(url) {
                mediaSelection.remove(url)
                if selection == url { select(visible.first(where: { mediaSelection.contains($0) }), keepSelection: true) }
            } else {
                mediaSelection.insert(url)
                selectionAnchor = url
                select(url, keepSelection: true)
            }
        } else {
            select(url)
        }
    }

    func isEdited(_ url: URL) -> Bool {
        guard let settings = url == selection ? grade : decisions[url] else { return false }
        return settings.look != nil || settings.styleLayers.contains(where: { $0.enabled && $0.styleKey != nil }) ||
            settings.crop != .original || settings.cropRectangle != nil || settings.customCropRatio != nil ||
            !settings.cropVariants.isEmpty || !settings.geometry.isIdentity ||
            settings.picture != PictureAdjustments() ||
            !settings.textOverlays.isEmpty || settings.timeline.hasEdits || !settings.audio.isNeutral
    }

    // Each tile runs this in a SwiftUI task, which cancels when the tile disappears.
    func loadMediaThumbnail(_ url: URL, allowsUnregistered: Bool = false) async {
        guard !Task.isCancelled else { return }
        posterCache.pin(url)
        defer {
            for evicted in posterCache.unpin(url) {
                posters.images[evicted] = nil
            }
        }
        await fetchMediaThumbnail(url, allowsUnregistered: allowsUnregistered)
        let (lifetime, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        var iterator = lifetime.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func fetchMediaThumbnail(_ url: URL, allowsUnregistered: Bool) async {
        let revision = posters.revision
        if posters.images[url] != nil { return }
        while pendingPosters.count >= 3 || pendingPosters.contains(url) {
            if posters.images[url] != nil { return }
            guard !Task.isCancelled else { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
        guard !Task.isCancelled, posters.images[url] == nil, pendingPosters.insert(url).inserted else { return }
        defer { pendingPosters.remove(url) }
        let engine = previewEngine
        let request = Task.detached(priority: .utility) { () -> CGImage? in
            let cache = PreviewCache()
            let key = try? PreviewCache.Key(source: url, variant: "media-poster-v2", longEdge: 160)
            if let key, let data = try? cache.get(key),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let picture = CGImageSourceCreateImageAtIndex(source, 0, nil) { return picture }
            guard let poster = try? await PreviewMedia.poster(from: url, longEdge: 160) else { return nil }
            guard !Task.isCancelled else { return nil }
            let thumbnail = engine.context.createCGImage(poster.image, from: poster.image.extent.integral,
                                                         format: .RGBA8, colorSpace: GradeEngine.sRGB)
            if let key, let thumbnail {
                let bytes = NSMutableData()
                if let encoder = CGImageDestinationCreateWithData(bytes, "public.png" as CFString, 1, nil) {
                    CGImageDestinationAddImage(encoder, thumbnail, nil)
                    if CGImageDestinationFinalize(encoder) { _ = try? cache.put(bytes as Data, for: key) }
                }
            }
            return thumbnail
        }
        let thumbnail = await withTaskCancellationHandler(operation: { await request.value }, onCancel: { request.cancel() })
        if let thumbnail, !Task.isCancelled, revision == posters.revision,
           allowsUnregistered || media.contains(url) || examples.contains(url) {
            for evicted in posterCache.insert(url) {
                posters.images[evicted] = nil
            }
            posters.images[url] = thumbnail
        }
    }

    func importLooks() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Cube.supportedExtensions.map { UTType(filenameExtension: $0) ?? .data }
        if panel.runModal() == .OK { add(panel.urls, styleOnly: true) }
    }

    func importMedia() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = MediaFormats.stillExtensions.union(MediaFormats.videoExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        let files = panel.urls.filter(MediaFiles.isMedia)
        guard !files.isEmpty else { return }
        page = .media
        add(files)
        select(files[0].standardizedFileURL)
    }

    private func addAndWait(_ urls: [URL], styleOnly: Bool = false) async {
        await withCheckedContinuation { continuation in
            add(urls, styleOnly: styleOnly, completion: { continuation.resume() })
        }
    }

    func add(_ urls: [URL], replaceMedia: Bool = false, styleOnly: Bool = false, preservingOrder: Bool = false,
             prepareMedia: (() -> Void)? = nil, completion: (() -> Void)? = nil) {
        var additions: [URL] = []
        var messages: [String] = []
        for url in urls {
            do {
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                    additions += try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                             options: .skipsHiddenFiles)
                } else {
                    additions.append(url)
                }
            } catch { messages.append(error.localizedDescription) }
        }
        let canonical = additions.map(\.standardizedFileURL)
        let ordered = preservingOrder ? canonical : canonical.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        func finish(_ parsed: [(URL, Result<Cube, any Error>)]) {
            prepareMedia?()
            finishAdd(ordered, parsed: parsed, messages: messages, replaceMedia: replaceMedia, styleOnly: styleOnly)
            completion?()
        }

        let styles = ordered.filter {
            Cube.supportedExtensions.contains($0.pathExtension.lowercased()) &&
                ($0.pathExtension.lowercased() != "png" || styleOnly)
        }
        let previousImport = styleImportTask
        let followsStyleImport = previousImport != nil && (!styles.isEmpty || completion != nil)
        guard followsStyleImport || styles.contains(where: { !importedLooks.contains($0) }) else {
            finish([])
            return
        }
        // Preserve request order while the file parsing runs away from the main actor.
        pendingStyleImports += 1
        styleImportTask = Task {
            await previousImport?.value
            var knownStyles = importedLooks
            let library = Array(knownStyles) + ordered
            var parsed: [(URL, Result<Cube, any Error>)] = []
            for url in styles where !knownStyles.contains(url) {
                do {
                    let cube = try await Cube.load(file: url, library: library)
                    knownStyles.insert(url)
                    parsed.append((url, .success(cube)))
                } catch {
                    parsed.append((url, .failure(error)))
                }
            }
            pendingStyleImports -= 1
            if pendingStyleImports == 0 { styleImportTask = nil }
            finish(parsed)
        }
    }
    private func finishAdd(_ ordered: [URL], parsed: [(URL, Result<Cube, any Error>)], messages: [String],
                           replaceMedia: Bool, styleOnly: Bool) {
        var messages = messages
        for (url, result) in parsed {
            switch result {
            case .success(let cube):
                unsupportedStyles.removeValue(forKey: url)
                looks.append(cube)
                styleFiles[cube.id] = url
                let name = url.lastPathComponent.lowercased()
                if name.contains("s-log3") && name.contains("709") {
                    styleNotice = "This style may normalize S-Log3. To use it as an input transform, choose it under Input Style."
                }
                importedLooks.insert(url)
            case .failure(let error):
                unsupportedStyles[url] = error.localizedDescription
                messages.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        grade.layerStyles = importedLayerStyles
        var known = Set(replaceMedia ? [] : media)
        let imported = ordered.filter {
            !styleOnly && (GradeEngine.isStill($0) || GradeEngine.isVideo($0)) && known.insert($0).inserted
        }
        for file in imported {
            mediaDates[file] = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            if saveEnabled {
                if snapshot.inheritedDefaults == nil { snapshot.inheritedDefaults = [:] }
                if snapshot.inheritedDefaults?[file.path] == nil {
                    snapshot.inheritedDefaults?[file.path] = currentFolder.flatMap { snapshot.defaults[$0.path] }
                        ?? LibrarySnapshot.FolderSettings()
                }
            }
        }
        media = (replaceMedia ? [] : media) + imported
        batchSelection.formIntersection(media)
        if replaceMedia || selection == nil {
            select(media.first)
        }
        if styleOnly || !importedLooks.isEmpty {
            snapshot.styles = importedLooks.filter { !$0.path.contains("/Contents/Resources/Samples/") }.map(\.path).sorted()
            scheduleLibraryWrite()
        }
        if let message = messages.first {
            status = message
        } else {
            status = "\(media.count) media files · \(looks.count) styles"
        }
    }

    func select(_ url: URL?, keepSelection: Bool = false) {
        if !keepSelection {
            mediaSelection = url.map { [$0] } ?? []
            selectionAnchor = url
        }
        guard selection != url else { return }
        if let profile = LuttyProfiler.active {
            let kind = url.map { GradeEngine.isVideo($0) ? "video" : "still" } ?? "none"
            profilePreviewRequest = profile.begin("media.select", page: page.automationName, outcome: kind)
            profileSeekWaitingForFrame = nil
            profileScrub = nil
        }
        updateSavedDecision()
        switchingMedia = true
        defer { switchingMedia = false }
        cancelCrop()
        cancelStylePreview()
        selectedStyleLayer = nil
        selectedTextOverlay = nil
        selectedTimelineSegment = nil
        styleBrush.enabled = false
        frameRevision += 1
        loadedAutoKey = nil
        if let selection { decisions[selection] = grade }
        loadTask?.cancel()
        resetAudioPreview()
        player.pause()
        player.replaceCurrentItem(with: nil)
        queuedSeek = nil
        invalidateNavigation()
        timelineTask?.cancel()
        timelineTask = nil
        steppedPlayback?.cancel()
        steppedPlayback = nil
        activeSeek = nil
        scrubbing = false
        sourceSize = .zero
        if let endObservation {
            NotificationCenter.default.removeObserver(endObservation)
            self.endObservation = nil
        }
        itemStatusObservation = nil
        videoOutput = nil
        lastPixels = nil
        lastFrameTime = nil
        stillImage = nil
        detectedFocalLength35 = nil
        orientation = .identity
        playing = false
        duration = 0
        sourceDuration = 0
        gapFrame = false
        playhead = 0
        fit()
        selection = url
        grade = Grade()
        matroskaOpenFailed = false
        previewLoadFailed = false
        guard let url else { leavePreviewFullscreen(); return }
        grade = resolvedGrade(for: url, includingSelection: false)
        status = url.lastPathComponent
        if isVideo { loadVideo(url) } else { loadStill(url) }
    }

    private func loadStill(_ url: URL) {
        let profile = LuttyProfiler.active
        let trace = profile?.begin("media.decode.start", page: page.automationName, outcome: "still")
        let lensCorrection = grade.geometry.rawLensCorrection
        loadTask = Task {
            var outcome = "cancelled"
            defer { profile?.record("media.decode.end", trace: trace, since: trace, outcome: outcome) }
            do {
                let engine = previewEngine
                let cache = rawPreviewCache
                let request = Task.detached {
                    let opened = try cache.openStill(url, using: engine, lensCorrection: lensCorrection)
                    return (opened, PictureMetadata.focalLength35(for: url))
                }
                let (image, focal) = try await withTaskCancellationHandler(
                    operation: { try await request.value }, onCancel: { request.cancel() }
                )
                try Task.checkCancellation()
                detectedFocalLength35 = focal
                stillImage = image
                frameRevision += 1
                sourceSize = image.extent.size
                requestViewerRedraw()
                outcome = "ready"
            } catch where !Task.isCancelled {
                previewLoadFailed = true
                status = error.localizedDescription
                outcome = "failed"
            } catch {}
        }
    }

    private func loadVideo(_ url: URL, startingAt: CMTime? = nil) {
        resetAudioPreview()
        previewLoadFailed = false
        let profile = LuttyProfiler.active
        let trace = profile?.begin("media.decode.start", page: page.automationName, outcome: "video")
        let preparingMatroska = MediaFormats.isMatroska(url)
        matroskaOpenFailed = false
        if preparingMatroska { status = "Preparing \(url.lastPathComponent)…" }
        let background = preparingMatroska ? jobs.start(url.lastPathComponent, kind: .media, detail: "Preparing MKV") : nil
        let task = Task { [self] in
            var outcome = "cancelled"
            defer { profile?.record("media.decode.end", trace: trace, since: trace, outcome: outcome) }
            do {
                let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
                try Task.checkCancellation()
                let playable = prepared.url
                let asset = AVURLAsset(url: playable)
                guard let track = try await asset.loadTracks(withMediaType: .video).first else {
                    throw LuttyError.message("This file has no video track.")
                }
                let transform = try await track.load(.preferredTransform)
                let size = try await track.load(.naturalSize)
                let sourceLength = try await asset.load(.duration)
                let length = sourceLength.seconds
                let rate = Double(try await track.load(.nominalFrameRate))
                let timeline = grade.timeline
                let editedAsset = try await timeline.asset(from: playable)
                let playbackEnd = if startingAt != nil, timeline.changesPlayback {
                    try await editedAsset.load(.duration)
                } else {
                    sourceLength
                }
                let descriptions = try await track.load(.formatDescriptions)
                let pixelSettings = GradeEngine.videoPixelSettings(for: descriptions)
                try Task.checkCancellation()
                orientation = transform
                videoFrameRate = rate.isFinite && rate > 0 ? rate : 30
                sourceSize = CGRect(origin: .zero, size: size).applying(transform).size
                sourceDuration = length.isFinite ? max(0, length) : 0
                duration = grade.timeline.duration(sourceDuration: sourceDuration)
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelSettings)
                let item = AVPlayerItem(asset: editedAsset)
                item.audioTimePitchAlgorithm = .spectral
                item.add(output)
                let pullDelegate = VideoOutputPullDelegate { [weak self] in
                    Task { @MainActor in self?.requestViewerRedraw() }
                }
                videoOutputDelegate = pullDelegate
                output.setDelegate(pullDelegate, queue: .main)
                output.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                videoOutput = output
                itemStatusObservation = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
                    guard observed.status == .readyToPlay else { return }
                    Task { @MainActor in
                        guard let self, self.player.currentItem === observed else { return }
                        self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                        self.requestViewerRedraw()
                    }
                }
                player.replaceCurrentItem(with: item)
                requestViewerRedraw()
                outcome = "ready"
                if preparingMatroska {
                    status = prepared.warnings.isEmpty ? url.lastPathComponent : prepared.warnings.joined(separator: " ")
                }
                if let background { jobs.finish(background, detail: prepared.warnings.first) }
                refreshAudioMix()
                loadAudioWaveform(for: item)
                if queuedSeek != nil {
                    processSeek()
                } else if let startingAt, startingAt.isNumeric {
                    let time = playbackEnd.isNumeric && startingAt >= playbackEnd
                        ? playbackEnd - CMTime(value: 1, timescale: 200) : startingAt
                    queueSeek(to: max(.zero, time), precise: true)
                } else if let captureTargetTime {
                    seek(to: captureTargetTime)
                }
                endObservation = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.player.currentItem === item else { return }
                        self.playing = false
                        self.playhead = self.duration
                        self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                        self.requestViewerRedraw()
                    }
                }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                if let background {
                    jobs.finish(background, state: cancelled ? .cancelled : .failed,
                                detail: cancelled ? nil : error.localizedDescription)
                }
                if !cancelled {
                    outcome = "failed"
                    matroskaOpenFailed = preparingMatroska
                    previewLoadFailed = true
                    status = error.localizedDescription
                }
            }
        }
        loadTask = task
        if let background {
            jobs.setCancellation(background) { [weak self] in
                task.cancel()
                if self?.selection == url {
                    self?.matroskaOpenFailed = true
                    self?.previewLoadFailed = true
                    self?.status = "MKV preparation cancelled."
                }
            }
        }
    }

    func retryMatroska() {
        guard let selection, matroskaOpenFailed, MediaFormats.isMatroska(selection) else { return }
        loadVideo(selection, startingAt: TimelineEdits.roundedTime(playhead))
    }

    func frame(using engine: GradeEngine) -> CIImage? {
        guard let videoOutput else { return stillImage }
        let previousRevision = frameRevision
        let time = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
        let itemTime = time.isNumeric ? time : player.currentTime()
        let previousGap = gapFrame
        let playbackTime = itemTime.isNumeric ? itemTime.seconds : playhead
        let cursor = playing ? playbackTime : playhead
        gapFrame = TimelineSegment.containing(cursor, in: timelineSegments)?.isGap == true
        if previousGap != gapFrame {
            lastPixels = nil
            frameRevision += 1
        }
        var displayTime = CMTime.invalid
        if gapFrame {
            lastFrameTime = cursor
        } else if videoOutput.hasNewPixelBuffer(forItemTime: itemTime),
           let pixels = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) {
            lastPixels = pixels
            frameRevision += 1
            if displayTime.isNumeric { lastFrameTime = displayTime.seconds }
        }
        if (gapFrame || frameRevision != previousRevision), let trace = profileSeekWaitingForFrame {
            profileSeekWaitingForFrame = nil
            profilePreviewRequest = max(trace, profilePreviewRequest ?? 0)
            LuttyProfiler.active?.record("seek.frame", trace: trace, since: trace, page: page.automationName)
        }
        let input = grade.input
        if let decodedFrame, decodedFrame.input == input { return decodedFrame.image }
        let image: CIImage
        if gapFrame {
            image = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: sourceSize))
        } else if let lastPixels {
            image = engine.videoFrame(lastPixels, orientation: orientation, input: input)
        } else {
            return nil
        }
        decodedFrame = (input, image)
        return image
    }

    var isCaptureSession: Bool { captureReceipt != nil }

    var awaitingCapture: Bool {
        guard captureReceipt != nil, !captureComplete else { return false }
        if page == .export && exportPreviewPlan == nil { return false }
        if page == .settings || page == .generation || page == .unify { return true }
        if page == .batch {
            return media.isEmpty || posters.images.count >= min(3, media.count)
        }
        if let target = captureTargetTime {
            return lastFrameTime.map { abs($0 - target) < 0.12 } ?? false
        }
        return true
    }

    func recordCaptureWindow(_ window: NSWindow?, image: CGImage?) {
        guard let captureReceipt, awaitingCapture, let window, window.windowNumber > 0 else { return }
        if page == .audio, isVideo, audioChannelCount == 0, audioLaneStatus == "Reading audio…" { return }
        if let captureContent {
            guard image != nil || [.unify, .batch, .settings, .generation, .automation, .workflows, .help].contains(page) else { return }
            captureComplete = true
            if let image {
                // Replace the Metal surface before AppKit captures the hosting view.
                captureImage = NSImage(cgImage: image, size: .zero)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(180)) { [weak self, weak window] in
                guard let self, let window, let content = window.contentView else { return }
                content.layoutSubtreeIfNeeded()
                let bounds = content.bounds
                guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                content.cacheDisplay(in: bounds, to: bitmap)
                guard let data = bitmap.representation(using: .png, properties: [:]) else { return }
                do {
                    try Self.writeCaptureOutput(data, to: captureContent)
                    try Self.writeCaptureOutput(Data(String(window.windowNumber).utf8), to: captureReceipt)
                } catch {
                    self.status = error.localizedDescription
                }
            }
        } else {
            do {
                try Self.writeCaptureOutput(Data(String(window.windowNumber).utf8), to: captureReceipt)
                captureComplete = true
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private static func writeCaptureOutput(_ data: Data, to destination: URL) throws {
        let staging = destination.deletingLastPathComponent()
            .appending(path: ".lutty-capture-\(UUID().uuidString)")
        try data.write(to: staging, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: staging) }
        let code: Int32 = try staging.withUnsafeFileSystemRepresentation { stagedPath in
            try destination.withUnsafeFileSystemRepresentation { outputPath in
                guard let stagedPath, let outputPath else {
                    throw LuttyError.message("Invalid capture output path.")
                }
                return renamex_np(stagedPath, outputPath, UInt32(RENAME_EXCL)) == 0 ? 0 : errno
            }
        }
        if code != 0 {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [NSFilePathErrorKey: destination.path])
        }
    }

    func changePreviewSpeed(by steps: Int) {
        let updated = PlaybackRates.forwardStep(from: speed, by: steps)
        if updated != speed { speed = updated }
    }

    func togglePlayback() {
        guard player.currentItem != nil else { return }
        if playing {
            stopTransport()
            invalidateNavigation()
            return
        }
        invalidateNavigation()
        playing = true
        if tutorials.run?.source == selection { tutorials.perform(.play) }
        if speed > 0 && playhead >= duration - 0.04 || speed < 0 && playhead <= 0.04 {
            let target = speed > 0 ? 0 : duration
            let revision = navigationRevision
            Task { [weak self] in
                guard let self else { return }
                let boundary = self.grade.timeline.changesPlayback ? nil :
                    try? await self.videoTimeline().steppedTimestamp(from: target, by: 0)
                guard self.playing, self.navigationRevision == revision else { return }
                let time = boundary ?? CMTime(seconds: max(0, target - 1 / self.videoFrameRate), preferredTimescale: 60_000)
                self.playhead = time.seconds
                self.queueSeek(to: time, precise: true)
            }
        } else {
            startTransport()
        }
    }

    private func stopTransport() {
        playing = false
        steppedPlayback?.cancel()
        steppedPlayback = nil
        player.pause()
        videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
        requestViewerRedraw()
    }

    private func startTransport() {
        steppedPlayback?.cancel()
        steppedPlayback = nil
        guard !scrubbing, !seeking, queuedSeek == nil else { return }
        if speed > 0 && speed <= 3 {
            player.playImmediately(atRate: Float(speed))
            return
        }
        player.pause()
        let start = playhead
        let rate = speed
        steppedPlayback = Task { [weak self] in
            let clock = ContinuousClock()
            let began = clock.now
            while let self, !Task.isCancelled, self.playing, !self.scrubbing {
                let elapsed = began.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1.0e18
                let next = start + rate * seconds
                self.scrub(to: next)
                if next <= 0 && rate < 0 || next >= self.duration && rate > 0 {
                    self.stopTransport()
                    break
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func scrub(to seconds: Double, precise: Bool = false) {
        playhead = min(duration, max(0, seconds))
        seek(to: playhead, precise: precise)
        if !playing { requestViewerRedraw() }
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let bounded = min(max(0, seconds), max(0, duration - 0.005))
        queueSeek(to: TimelineEdits.roundedTime(bounded), precise: precise)
    }

    private func queueSeek(to time: CMTime, precise: Bool) {
        guard time.isNumeric else { return }
        queuedSeek = (time, precise)
        processSeek()
    }

    private func processSeek() {
        guard !seeking, let target = queuedSeek, let item = player.currentItem else { return }
        queuedSeek = nil
        activeSeek = target.time
        requestViewerRedraw()
        let profile = LuttyProfiler.active
        var sampledTrace: UInt64?
        if let profile {
            let now = DispatchTime.now().uptimeNanoseconds
            if target.precise || now - profileLastSeek >= 250_000_000 {
                profileLastSeek = now
                sampledTrace = profile.begin("seek.start", page: page.automationName,
                                             outcome: target.precise ? "precise" : "approximate")
            }
        }
        let profileTrace = sampledTrace
        let tolerance: CMTime = target.precise ? .zero : CMTime(value: 1, timescale: 20)
        item.seek(to: target.time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] landed in
            if let profileTrace {
                profile?.record("seek.callback", trace: profileTrace, since: profileTrace,
                                outcome: landed ? "landed" : "interrupted")
            }
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.activeSeek = nil
                if landed {
                    self.profileSeekWaitingForFrame = profileTrace
                }
                self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                self.requestViewerRedraw()
                if self.queuedSeek != nil {
                    self.processSeek()
                } else if landed && self.playing && !self.scrubbing && self.steppedPlayback == nil {
                    self.startTransport()
                }
            }
        }
    }

    func beginScrubbing() {
        profileScrub = LuttyProfiler.active?.begin("scrub.press", page: page.automationName)
        invalidateNavigation()
        scrubbing = true
        steppedPlayback?.cancel()
        steppedPlayback = nil
        player.pause()
    }

    func endScrubbing(at seconds: Double) {
        if let trace = profileScrub {
            LuttyProfiler.active?.record("scrub.release", trace: trace, since: trace, page: page.automationName)
            profileScrub = nil
        }
        scrubbing = false
        scrub(to: seconds, precise: true)
        if seconds > 0, seconds < duration, tutorials.run?.source == selection { tutorials.perform(.scrub) }
    }

    private func invalidateNavigation() {
        navigationRevision += 1
        stepTask?.cancel()
        stepTask = nil
        accumulatedSteps = 0
        stepPosition = nil
    }

    private func videoTimeline() async throws -> VideoFrameTimeline {
        if let timelineTask { return try await timelineTask.value }
        guard let selection else { throw LuttyError.message("No video is selected.") }
        let request = Task { try await VideoFrameTimeline.load(from: selection) }
        timelineTask = request
        return try await request.value
    }

    private func step(_ count: Int) {
        let start = stepPosition ?? TimelineEdits.roundedTime(lastFrameTime ?? playhead, scale: 1_000_000_000)
        stopTransport()
        accumulatedSteps += count
        guard stepTask == nil else { return }
        let revision = navigationRevision
        stepTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.navigationRevision == revision { self.stepTask = nil }
            }
            guard let timeline = try? await self.videoTimeline(), !Task.isCancelled else { return }
            var position = start
            while self.accumulatedSteps != 0, !Task.isCancelled {
                let count = self.accumulatedSteps
                self.accumulatedSteps = 0
                let sample: CMTime?
                if self.grade.timeline.changesPlayback {
                    sample = try? await self.grade.timeline.steppedEditedTime(
                        from: position, by: count, using: timeline
                    )
                } else {
                    sample = try? await timeline.steppedTimestamp(from: position.seconds, by: count)
                }
                guard let sample, !Task.isCancelled, self.navigationRevision == revision else { return }
                position = sample
                self.stepPosition = sample
                self.playhead = sample.seconds
                self.queueSeek(to: sample, precise: true)
            }
        }
    }

    func beginCrop() {
        guard !cropEditing, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let rectangle = grade.normalizedCrop(for: sourceSize)
        if cropPreset != grade.crop { cropPreset = grade.crop }
        cropRegion.geometry = grade.geometry
        cropRegion.customRatio = grade.customCropRatio
        if cropRegion.rect != rectangle { cropRegion.rect = rectangle }
        cropDragStart = nil
        cropRegion.endInteraction()
        autoFrameUndo = nil
        if playing { togglePlayback() }
        cropEditing = true
    }

    /// Whether the draft differs from the saved framing in a way Apply would record.
    private var cropDraftChanged: Bool {
        guard cropEditing else { return false }
        let draftRatio = cropPreset == .custom ? cropRegion.customRatio : nil
        let savedRatio = grade.crop == .custom ? grade.customCropRatio : nil
        return cropPreset != grade.crop || draftRatio != savedRatio ||
            cropRegion.rect != grade.normalizedCrop(for: sourceSize) ||
            cropRegion.geometry.normalized != grade.geometry.normalized
    }

    /// Whether resizing the draft keeps its aspect ratio.
    var cropAspectLocked: Bool {
        cropPreset != .original && (cropPreset != .custom || cropRegion.customRatio != nil)
    }

    func setCropPreset(_ preset: FrameCrop) {
        if !cropEditing { beginCrop() }
        if cropEditing {
            cropPreset = preset
            if preset == .custom, cropRegion.customRatio == nil {
                cropRegion.customRatio = grade.customCropRatio ?? 1.6
            }
            let variantKey = preset == .custom
                ? cropRegion.customRatio.map(FrameCrop.formatRatio) : preset.rawValue
            if let key = variantKey, let saved = grade.cropVariants[key], CropGeometry.isValid(saved) {
                cropRegion.rect = activeFraming.fit(saved)
            } else {
                var centered = Grade()
                centered.crop = preset
                centered.customCropRatio = preset == .custom ? cropRegion.customRatio : nil
                centered.geometry = cropRegion.geometry
                cropRegion.rect = centered.normalizedCrop(for: sourceSize)
            }
        } else {
            grade.crop = preset
            if preset == .custom, grade.customCropRatio == nil { grade.customCropRatio = 1.6 }
            grade.cropRectangle = nil
        }
    }

    func setCustomCropRatio(_ ratio: Double) {
        guard ratio.isFinite, FrameCrop.customRatioRange.contains(ratio) else { return }
        if !cropEditing { beginCrop() }
        if cropEditing {
            cropPreset = .custom
            cropRegion.customRatio = ratio
            var centered = Grade()
            centered.crop = .custom
            centered.customCropRatio = ratio
            centered.geometry = cropRegion.geometry
            cropRegion.rect = centered.normalizedCrop(for: sourceSize)
        } else {
            var settings = grade
            settings.crop = .custom
            settings.customCropRatio = ratio
            settings.cropRectangle = nil
            grade = settings
        }
    }

    func finishCrop() {
        guard cropEditing else { return }
        let normalizedGeometry = cropRegion.geometry.normalized
        if cropDraftChanged {
            var settings = grade
            settings.crop = cropPreset
            settings.customCropRatio = cropPreset == .custom ? cropRegion.customRatio : nil
            settings.geometry = normalizedGeometry
            settings.cropRectangle = cropRegion.rect
            grade = settings
        }
        cancelCrop()
    }

    func cancelCrop() {
        stopAutoFrame()
        autoFrameUndo = nil
        cropDragStart = nil
        cropRegion.endInteraction()
        geometryDragging = false
        cropEditing = false
    }

    func saveCurrentCropVariant() {
        guard selection != nil else { return }
        let preset = activeCropPreset
        guard preset != .original else { return }
        let key: String
        if preset == .custom, let ratio = activeCustomCropRatio {
            key = FrameCrop.formatRatio(ratio)
        } else {
            key = preset.rawValue
        }
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        guard CropGeometry.isValid(rect) else { return }
        var settings = grade
        settings.cropVariants[key] = rect
        edit("Save \(key) Crop Variant", scope: .picture, grade: settings)
    }

    func selectCropVariant(_ key: String) {
        guard let rect = grade.cropVariants[key], CropGeometry.isValid(rect) else { return }
        if !cropEditing { beginCrop() }
        if let preset = FrameCrop(rawValue: key) {
            cropPreset = preset
            cropRegion.customRatio = nil
        } else if let ratio = FrameCrop.parseRatio(key) {
            cropPreset = .custom
            cropRegion.customRatio = ratio
        }
        cropRegion.rect = activeFraming.fit(rect)
    }

    func turnPicture(clockwise: Bool) {
        guard selection != nil, sourceSize.width > 0, sourceSize.height > 0 else { return }
        var settings = currentDraftGrade()
        settings.turnPicture(clockwise: clockwise, sourceSize: sourceSize)
        applyFramingMutation(settings, label: clockwise ? "Rotate Right" : "Rotate Left")
    }

    func flipPicture(horizontal: Bool) {
        guard selection != nil else { return }
        var settings = currentDraftGrade()
        settings.flipPicture(horizontal: horizontal)
        applyFramingMutation(settings, label: horizontal ? "Flip Horizontal" : "Flip Vertical")
    }

    func swapCropOrientation() {
        guard selection != nil, sourceSize.width > 0, sourceSize.height > 0 else { return }
        var settings = currentDraftGrade()
        settings.swapCropOrientation(sourceSize: sourceSize)
        applyFramingMutation(settings, label: "Swap Crop Orientation")
    }

    func resetGeometry() {
        guard selection != nil else { return }
        var settings = currentDraftGrade()
        guard !settings.geometry.isIdentity else { return }
        settings.geometry = PictureGeometry()
        settings.cropRectangle = nil
        applyFramingMutation(settings, label: "Reset Geometry")
    }

    private var scaleReference: CGRect {
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        let canvas = activeFraming.canvas
        let aspect = rect.width * canvas.width / max(1e-9, rect.height * canvas.height)
        return activeFraming.largest(aspect: aspect)
    }

    var cropScale: Double {
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        return max(1, scaleReference.width / max(1e-9, rect.width))
    }

    func setCropScale(_ scale: Double) {
        beginCrop()
        guard cropEditing, scale >= 1 else { return }
        let rect = cropRegion.rect
        let reference = scaleReference
        cropRegion.rect = activeFraming.place(size: CGSize(width: reference.width / scale, height: reference.height / scale),
                                              near: CGPoint(x: rect.midX, y: rect.midY))
    }

    func geometryBinding(_ keyPath: WritableKeyPath<PictureGeometry, Double>) -> Binding<Double> {
        Binding(
            get: { self.activeGeometry[keyPath: keyPath] },
            set: { self.setGeometryField(keyPath, to: $0) }
        )
    }

    func geometryBoolBinding(_ keyPath: WritableKeyPath<PictureGeometry, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.activeGeometry[keyPath: keyPath] },
            set: { value in
                var settings = self.currentDraftGrade()
                settings.geometry[keyPath: keyPath] = value
                self.applyFramingMutation(settings, label: "Adjust Lens Correction")
            }
        )
    }

    func setGeometryField(_ keyPath: WritableKeyPath<PictureGeometry, Double>, to value: Double) {
        guard selection != nil else { return }
        var settings = currentDraftGrade()
        settings.geometry[keyPath: keyPath] = value
        if settings.geometry.hasPerspective, settings.geometry.focalLength35 == nil, let detectedFocalLength35 {
            settings.geometry.focalLength35 = detectedFocalLength35
        }
        settings.geometry = settings.geometry.normalized
        if sourceSize.width > 0, sourceSize.height > 0 {
            let framing = settings.framing(in: CGRect(origin: .zero, size: sourceSize))
            if let existing = settings.cropRectangle {
                settings.cropRectangle = framing.fit(existing)
            } else if !framing.isRectilinear {
                settings.cropRectangle = framing.largest(aspect: settings.effectiveCropRatio ?? framing.baseAspect)
            }
        }
        if cropEditing {
            objectWillChange.send()
            cropRegion.geometry = settings.geometry
            if let rect = settings.cropRectangle { cropRegion.rect = rect }
        } else {
            grade = settings
        }
    }

    private var autoFrameTask: Task<Void, Never>?
    private var autoFrameRequest = 0
    /// The draft from before the last applied suggestion, so Undo can step back without discarding the whole crop.
    private var autoFrameUndo: Grade?
    @Published private(set) var autoFraming = false
    private static let autoFrameSearching = "Looking for a frame…"

    func runAutoFrame(mode: AutoFrameMode = .auto) {
        guard let asset = selection, sourceSize != .zero else {
            status = "Waiting for a picture to frame."
            return
        }
        beginCrop()
        guard cropEditing else { return }
        stopAutoFrame()
        let settings = currentDraftGrade()
        let engine = previewEngine
        autoFrameRequest += 1
        let request = autoFrameRequest
        autoFraming = true
        status = Self.autoFrameSearching
        autoFrameTask = Task {
            let analysis = Task.detached(priority: .userInitiated) {
                try await engine.suggestFrame(for: asset, grade: settings, mode: mode)
            }
            let outcome: Result<FrameSuggestion?, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler { try await analysis.value } onCancel: { analysis.cancel() })
            } catch {
                outcome = .failure(error)
            }
            // A newer request or a cancel already cleaned up; this result belongs to nobody.
            guard autoFrameRequest == request, autoFraming, !Task.isCancelled else { return }
            autoFrameTask = nil
            autoFraming = false
            guard selection == asset, cropEditing else {
                if status == Self.autoFrameSearching { status = selection?.lastPathComponent ?? "" }
                return
            }
            let suggestion: FrameSuggestion?
            switch outcome {
            case .success(let value): suggestion = value
            case .failure(let error):
                reportCrop(error.localizedDescription)
                return
            }
            // A held handle, pinch or slider is an edit in progress even before it has moved anything.
            guard cropDragStart == nil, cropRegion.pinchStart == nil, !geometryDragging,
                  settings.geometry == activeGeometry, settings.cropRectangle == cropRegion.rect,
                  settings.crop == cropPreset, settings.customCropRatio == currentDraftGrade().customCropRatio else {
                reportCrop("Kept your newer crop edit.")
                return
            }
            guard let suggestion else { reportCrop("Framing already looks good."); return }
            autoFrameUndo = settings
            cropRegion.geometry = suggestion.geometry
            cropRegion.rect = activeFraming.fit(suggestion.rectangle)
            reportCrop("\(suggestion.reason). Apply to keep it, or Undo to go back.")
        }
    }

    /// Cancels a pending Auto Frame and clears its progress state so nothing reads as still working.
    private func stopAutoFrame() {
        guard autoFraming || autoFrameTask != nil else { return }
        autoFrameTask?.cancel()
        autoFrameTask = nil
        autoFrameRequest += 1
        autoFraming = false
        if status == Self.autoFrameSearching { status = selection?.lastPathComponent ?? "" }
    }

    /// Steps the draft back to how it was before the last Auto Frame suggestion.
    private func revertAutoFrameSuggestion() -> Bool {
        guard cropEditing, let before = autoFrameUndo else { return false }
        autoFrameUndo = nil
        stopAutoFrame()
        cropDragStart = nil
        cropRegion.endInteraction()
        cropPreset = before.crop
        cropRegion.customRatio = before.customCropRatio
        cropRegion.geometry = before.geometry
        cropRegion.rect = activeFraming.fit(before.cropRectangle ?? before.normalizedCrop(for: sourceSize))
        reportCrop("Restored the crop from before Auto Frame.")
        return true
    }

    private func reportCrop(_ message: String) {
        status = message
        AccessibilityNotification.Announcement(message).post()
    }

    private func currentDraftGrade() -> Grade {
        var settings = grade
        if cropEditing {
            settings.crop = cropPreset
            settings.customCropRatio = cropPreset == .custom ? cropRegion.customRatio : nil
            settings.geometry = cropRegion.geometry
            settings.cropRectangle = cropRegion.rect
        }
        return settings
    }

    private func applyFramingMutation(_ settings: Grade, label: String) {
        if cropEditing {
            cropPreset = settings.crop
            cropRegion.customRatio = settings.customCropRatio
            cropRegion.geometry = settings.geometry
            cropRegion.rect = settings.normalizedCrop(for: sourceSize)
            return
        }
        edit(label, scope: .picture, grade: settings)
    }

    private func installKeyboardControls() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }
        shortcutFocusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.shortcuts.cancelHeld()
                self?.compareMode = nil
                self?.cancelStylePreview()
            }
        }
    }

    private var shortcutScopes: Set<ShortcutScope> {
        var scopes: Set<ShortcutScope> = [.global]
        switch page {
        case .media: scopes.insert(.media)
        case .looks: scopes.insert(.styles)
        case .picture: scopes.insert(.picture)
        case .audio: scopes.insert(.audio)
        case .text: scopes.insert(.text)
        case .export: scopes.insert(.export)
        case .batch: scopes.insert(.batch)
        case .unify: scopes.insert(.browser); return scopes
        case .generation: scopes.insert(.generation); return scopes
        case .automation, .workflows, .settings, .help: return scopes
        }
        if page == .media || page == .batch { scopes.insert(.browser) }
        if selection != nil { scopes.insert(.asset) }
        if cropEditing { scopes.insert(.crop) }
        if isVideo && page != .batch {
            scopes.insert(.video)
            if selectedTimelineSegment != nil && page != .text { scopes.insert(.timelineSelection) }
        }
        if page == .text && selectedTextOverlay != nil { scopes.insert(.overlaySelection) }
        return scopes
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        if event.type == .keyDown, event.keyCode == 53 {
            if previewFullscreen { leavePreviewFullscreen(); return true }
            if tutorials.expected != nil, NSApp.modalWindow == nil {
                cancelCrop()
                tutorials.cancel()
                page = .help
                return true
            }
        }
        guard let match = shortcuts.match(event, scopes: shortcutScopes, accepting: canPerformShortcut) else { return false }
        if match.phase == .suppressedRepeat { return true }
        if match.phase == .released {
            compareMode = nil
            return true
        }
        performShortcut(match.action)
        return true
    }

    private func canPerformShortcut(_ action: ShortcutAction) -> Bool {
        switch action {
        case .focusSearch: [.media, .looks, .batch].contains(page)
        case .previousMedia, .nextMedia, .extendPreviousMedia, .extendNextMedia, .openInPicture:
            page == .media && selection != nil
        case .deleteSection: canDeleteTimelineSegment
        case .disableStyle, .toggleBrush, .undoStroke, .moveStyleUp, .moveStyleDown:
            grade.styleLayers.contains { $0.id == selectedStyleLayer }
        case .addTitle, .addText, .addWatermark, .crop, .rotateLeft, .rotateRight, .flipHorizontal, .flipVertical,
             .resetGeometry, .autoFrame, .resetPicture, .resetEdits:
            selection != nil
        case .undo: editHistory.availability(.undo).canApply || cropDraftChanged || (cropEditing && autoFrameUndo != nil)
        case .redo: editHistory.availability(.redo).canApply
        case .revealOutput: exportJobs.contains { $0.status == .done }
        case .addGenerationReference: selection.map(GradeEngine.isStill) == true
        case .reviewGeneration: generation.canReview
        default: true
        }
    }

    private func performShortcut(_ action: ShortcutAction) {
        switch action {
        case .openFolder: openFolder()
        case .importMedia: importMedia()
        case .importStyles: importLooks()
        case .mediaTab: page = .media
        case .stylesTab: page = .looks
        case .pictureTab, .openInPicture: page = .picture
        case .audioTab: page = .audio
        case .textTab: page = .text
        case .exportTab: page = .export
        case .unifyTab: page = .unify
        case .batchTab: page = .batch
        case .generationTab: page = .generation
        case .automationTab: page = .automation
        case .workflowsTab: page = .workflows
        case .settingsTab: page = .settings
        case .focusGenerationPrompt: generation.focusPrompt()
        case .addGenerationReference:
            if let selection { generation.addReferences([selection]) }
        case .reviewGeneration:
            generation.review(folder: currentFolder)
        case .previousMedia: navigateMedia(by: -1, extending: false)
        case .nextMedia: navigateMedia(by: 1, extending: false)
        case .extendPreviousMedia: navigateMedia(by: -1, extending: true)
        case .extendNextMedia: navigateMedia(by: 1, extending: true)
        case .focusSearch: searchFocusRequest += 1
        case .selectVisible:
            if page == .batch { batchSelection.formUnion(workflow.visibleBatchMedia(media)) }
            else if page == .unify { unify.add(unifyVisibleMedia) }
            else { mediaSelection = Set(visibleMedia) }
        case .clearSelection:
            if page == .batch { batchSelection = [] }
            else if page == .unify { unify.clear() }
            else { mediaSelection = [] }
        case .markPick: markCurrent(.pick)
        case .markReject: markCurrent(.reject)
        case .clearMark: markCurrent(.unmarked)
        case .playPause: togglePlayback()
        case .stop: stopTransport(); invalidateNavigation()
        case .previousFrame: step(-1)
        case .nextFrame: step(1)
        case .slower: changePreviewSpeed(by: -1)
        case .faster: changePreviewSpeed(by: 1)
        case .shuttleReverse: shuttle(direction: -1, fast: false)
        case .shuttleForward: shuttle(direction: 1, fast: false)
        case .fastReverse: shuttle(direction: -1, fast: true)
        case .fastForward: shuttle(direction: 1, fast: true)
        case .zoomFit: fit()
        case .zoomActual: zoomToActual()
        case .toggleZoom: if zoom == 1 { zoomToActual() } else { fit() }
        case .compareCreative: compareMode = "creative"
        case .compareNormalized: compareMode = "normalized"
        case .split: splitTimeline()
        case .deleteSection: deleteTimelineSegment()
        case .rippleDelete: rippleDelete.toggle()
        case .resetCuts: resetTimeline()
        case .crop: if cropEditing { finishCrop() } else { beginCrop() }
        case .commitCrop: finishCrop()
        case .cancelCrop: cancelCrop()
        case .cropLeft: nudgeCrop(x: -1, y: 0)
        case .cropRight: nudgeCrop(x: 1, y: 0)
        case .cropUp: nudgeCrop(x: 0, y: 1)
        case .cropDown: nudgeCrop(x: 0, y: -1)
        case .nudgeLeft: nudgeCrop(x: -10, y: 0)
        case .nudgeRight: nudgeCrop(x: 10, y: 0)
        case .nudgeUp: nudgeCrop(x: 0, y: 10)
        case .nudgeDown: nudgeCrop(x: 0, y: -10)
        case .rotateLeft: turnPicture(clockwise: false)
        case .rotateRight: turnPicture(clockwise: true)
        case .flipHorizontal: flipPicture(horizontal: true)
        case .flipVertical: flipPicture(horizontal: false)
        case .resetGeometry: resetGeometry()
        case .autoFrame: runAutoFrame()
        case .resetPicture: grade.picture = PictureAdjustments()
        case .disableStyle: changeSelectedLayer { $0.enabled = false }; styleBrush.enabled = false
        case .toggleBrush:
            if let layer = grade.styleLayers.first(where: { $0.id == selectedStyleLayer }),
               layer.enabled && layer.styleKey != nil {
                if !layer.mask.usesBrush {
                    changeSelectedLayer { $0.mask = .brush }
                    styleBrush.erases = false
                }
                styleBrush.enabled.toggle()
            }
        case .undoStroke: changeSelectedLayer { _ = $0.strokes.popLast() }
        case .moveStyleUp: moveSelectedLayer(by: 1)
        case .moveStyleDown: moveSelectedLayer(by: -1)
        case .addTitle: addTextOverlay(.openingTitle)
        case .addText: addTextOverlay(.centeredCaption)
        case .addWatermark: addTextOverlay(.signature)
        case .deleteOverlay: if let selectedTextOverlay { deleteTextOverlay(selectedTextOverlay) }
        case .quickExport: quickExport()
        case .exportBatch: exportBatch()
        case .grabFrame: saveCurrentFrame()
        case .copyFrame: copyCurrentFrame()
        case .revealOutput:
            if let url = exportJobs.last(where: { $0.status == .done })?.destination {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
        case .undo: applyHistory(.undo)
        case .redo: applyHistory(.redo)
        case .showHistory: openHistory()
        case .resetEdits: resetCurrentEdits()
        }
    }

    func openHistory() {
        showEditHistory = true
    }

    private func navigateMedia(by direction: Int, extending: Bool) {
        let items = visibleMedia
        guard let selection, let index = items.firstIndex(of: selection) else { return }
        let next = items[min(items.count - 1, max(0, index + direction))]
        chooseMedia(next, modifiers: extending ? .shift : [])
    }

    private func shuttle(direction: Double, fast: Bool) {
        let rates = fast ? [4.0, 8] : [1.0, 1.5, 2, 3]
        let current = speed * direction
        speed = direction * (rates.first { $0 > current } ?? rates[0])
        if !playing { togglePlayback() }
    }

    private func nudgeCrop(x: Double, y: Double) {
        // A held drag or pinch keeps its own starting rectangle and would snap a nudge straight back.
        guard cropEditing, cropDragStart == nil, cropRegion.pinchStart == nil else { return }
        let framing = activeFraming
        let canvas = framing.canvas.size
        guard canvas.width > 0, canvas.height > 0 else { return }
        let start = cropRegion.rect
        let proposed = CropGeometry.adjust(start, edges: [],
            delta: CGSize(width: x / canvas.width, height: y / canvas.height),
            minimum: CGSize(width: 1 / canvas.width, height: 1 / canvas.height))
        let moved = framing.constrain(from: start, to: proposed)
        if moved != start { cropRegion.rect = moved }
        cropRegion.noteEdit(blocked: moved == start, holding: false)
    }

    private func changeSelectedLayer(_ modify: (inout StyleLayerDecision) -> Void) {
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == selectedStyleLayer }) else { return }
        modify(&grade.styleLayers[index])
    }

    private func moveSelectedLayer(by offset: Int) {
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == selectedStyleLayer }),
              grade.styleLayers.indices.contains(index + offset) else { return }
        grade.styleLayers.swapAt(index, index + offset)
    }

    func addTextOverlay(_ preset: TextPreset) {
        guard selection != nil else { return }
        var overlay = preset.overlay()
        if preset.kind == .title, isVideo, duration > 0 {
            let start = min(playhead, max(0, duration - 0.05))
            overlay.start = start
            overlay.end = min(duration, start + 3)
        }
        var next = grade
        next.textOverlays.append(overlay)
        edit("Add " + preset.kind.title, scope: .text, grade: next)
        selectedTextOverlay = overlay.id
    }

    private func zoomToActual() {
        guard !cropEditing, viewportSize.width > 0, viewportSize.height > 0, sourceSize.width > 0 else { return }
        let crop = grade.normalizedCrop(for: sourceSize)
        zoom = min(8, max(0.15, max(crop.width * sourceSize.width / viewportSize.width,
                                     crop.height * sourceSize.height / viewportSize.height)))
        pan = .zero
        requestViewerRedraw()
    }

    func fit() {
        pan = .zero
        zoom = 1
        requestViewerRedraw()
    }

    private func edit(_ label: String, scope: EditScope, grade next: Grade, resetCuts: Bool = false) {
        editIntent = (label, scope, resetCuts)
        grade = next
        editIntent = nil
    }

    var currentEditScope: EditScope? {
        switch page {
        case .media: .media
        case .looks: .styles
        case .picture: .picture
        case .audio: .audio
        case .text: .text
        case .batch: .batch
        default: nil
        }
    }

    private func labelEdit(from original: Grade) -> (label: String, scope: EditScope) {
        if original.timeline != grade.timeline { return ("Edit Timeline", .timeline) }
        if original.audio != grade.audio { return ("Adjust Audio", .audio) }
        if original.textOverlays != grade.textOverlays { return ("Edit Text Overlays", .text) }
        if original.geometry.normalized != grade.geometry.normalized {
            if original.geometry.straighten != grade.geometry.straighten { return ("Straighten", .picture) }
            if original.geometry.vertical != grade.geometry.vertical || original.geometry.horizontal != grade.geometry.horizontal {
                return ("Adjust Perspective", .picture)
            }
            if original.geometry.distortion != grade.geometry.distortion { return ("Adjust Lens Distortion", .picture) }
            if original.geometry.stretch != grade.geometry.stretch { return ("Adjust Stretch", .picture) }
            return ("Change Geometry", .picture)
        }
        if original.crop != grade.crop || original.cropRectangle != grade.cropRectangle ||
            original.customCropRatio != grade.customCropRatio || original.cropVariants != grade.cropVariants {
            return ("Change Crop", .picture)
        }
        if original.picture != grade.picture { return ("Adjust Picture", .picture) }
        if original.input != grade.input || original.technicalLook?.id != grade.technicalLook?.id {
            return ("Change Input Style", .styles)
        }
        if original.rendering != grade.rendering {
            return ("Change Log Rendering", .styles)
        }
        if original.autoMode != grade.autoMode { return ("Change Auto", .styles) }
        return ("Edit Style Layers", .styles)
    }

    private func continuousEditKey(from original: Grade) -> String? {
        if original.geometry.normalized != grade.geometry.normalized {
            let before = original.geometry.normalized
            let after = grade.geometry.normalized
            let controls: [(String, KeyPath<PictureGeometry, Double>)] = [
                ("straighten", \.straighten), ("vertical", \.vertical),
                ("horizontal", \.horizontal), ("stretch", \.stretch), ("distortion", \.distortion),
            ]
            let changed = controls.filter { before[keyPath: $0.1] != after[keyPath: $0.1] }
            if changed.count == 1, before.quarterTurns == after.quarterTurns,
               before.flipHorizontal == after.flipHorizontal, before.flipVertical == after.flipVertical {
                return "geometry." + changed[0].0
            }
        }
        if original.audio != grade.audio {
            let before = original.audio
            let after = grade.audio
            if before.gainDB != after.gainDB, before.noiseReduction == after.noiseReduction { return "audio.gain" }
            if before.noiseReduction != after.noiseReduction, before.gainDB == after.gainDB { return "audio.noise" }
            let changed = AudioEdits.EQBand.allCases.filter { band in
                AudioEdits.EQChannel.allCases.contains { channel in
                    before.eqGain(for: band, channel: channel) != after.eqGain(for: band, channel: channel)
                }
            }
            if changed.count == 1, let band = changed.first { return "audio.eq.\(band.rawValue)" }
        }
        if original.picture != grade.picture {
            let controls: [(String, KeyPath<PictureAdjustments, Double>)] = [
                ("exposure", \.exposure), ("contrast", \.contrast), ("brilliance", \.brilliance),
                ("blackPoint", \.blackPoint), ("saturation", \.saturation), ("vibrance", \.vibrance),
                ("highlights", \.highlights), ("shadows", \.shadows), ("warmth", \.warmth),
                ("tint", \.tint), ("definition", \.definition), ("noise", \.noiseReduction),
                ("sharpness", \.sharpness), ("vignette", \.vignette),
            ]
            let changed = controls.filter { original.picture[keyPath: $0.1] != grade.picture[keyPath: $0.1] }
            return changed.count == 1 ? "picture." + changed[0].0 : nil
        }
        if original.styleLayers != grade.styleLayers,
           original.styleLayers.map(\.id) == grade.styleLayers.map(\.id) {
            let changes = zip(original.styleLayers, grade.styleLayers).filter(!=)
            guard changes.count == 1, let (old, next) = changes.first else { return nil }
            var comparable = old
            comparable.strength = next.strength
            if comparable == next { return "strength." + next.id.uuidString }
            comparable = old
            comparable.texture = next.texture
            if comparable == next {
                let oldTexture = old.texture ?? StyleTexture()
                let texture = next.texture ?? StyleTexture()
                if oldTexture.glow != texture.glow, oldTexture.grain == texture.grain {
                    return "glow." + next.id.uuidString
                }
                if oldTexture.grain != texture.grain, oldTexture.glow == texture.glow {
                    return "grain." + next.id.uuidString
                }
            }
        }
        if original.textOverlays != grade.textOverlays,
           original.textOverlays.map(\.id) == grade.textOverlays.map(\.id) {
            let changes = zip(original.textOverlays, grade.textOverlays).filter(!=)
            guard changes.count == 1, let (old, next) = changes.first else { return nil }
            var comparable = old
            comparable.content = next.content
            if comparable == next { return "text." + next.id.uuidString }
            comparable = old
            comparable.position = next.position
            if comparable == next { return "text-position." + next.id.uuidString }
            comparable = old
            comparable.fontScale = next.fontScale
            if comparable == next { return "text-size." + next.id.uuidString }
            comparable = old
            comparable.opacity = next.opacity
            if comparable == next { return "text-opacity." + next.id.uuidString }
            comparable = old
            comparable.start = next.start
            if comparable == next { return "text-start." + next.id.uuidString }
            comparable = old
            comparable.end = next.end
            if comparable == next { return "text-end." + next.id.uuidString }
        }
        return nil
    }

    func applyHistory(_ direction: EditDirection, scope: EditScope? = nil, through target: UUID? = nil) {
        if direction == .undo, scope == nil, target == nil, revertAutoFrameSuggestion() { return }
        let resumeCrop = cropEditing
        if resumeCrop { finishCrop() }
        defer { if resumeCrop, page == .picture { beginCrop() } }
        var history = editHistory
        guard let application = history.perform(direction, scope: scope, through: target, current: { [self] url in
            resolvedGrade(for: url)
        }) else { return }
        editHistory = history
        if let target = automation.recordingAsset, let after = application.grades[target] {
            automation.capture(asset: target, before: resolvedGrade(for: target), after: after,
                               title: direction.title + " Edit", mergeKey: nil)
        }
        let currentSelection = selection
        let originalTimeline = grade.timeline
        let originalTime = originalTimeline.sourceTime(at: playhead, sourceDuration: sourceDuration)
        applyingEditHistory = true
        defer { applyingEditHistory = false }
        for (url, decision) in application.grades {
            decisions[url] = decision
            if url == currentSelection {
                grade = decision
                repairEditSelection()
            } else {
                saveDecision(decision, for: url)
            }
        }
        if let currentSelection, application.grades[currentSelection] != nil,
           isVideo, grade.timeline != originalTimeline {
            let time = originalTime.flatMap { grade.timeline.editedTime(forSourceTime: $0, sourceDuration: sourceDuration) }
            reloadTimeline(currentSelection, at: time ?? playhead)
        } else if application.grades.count == 1, let target = application.grades.keys.first,
                  target != currentSelection, media.contains(target) {
            select(target)
        }
        scheduleLibraryWrite()
        status = direction == .undo ? "Edit undone." : "Edit redone."
    }

    private func repairEditSelection() {
        if !grade.styleLayers.contains(where: { $0.id == selectedStyleLayer }) {
            selectedStyleLayer = nil
            styleBrush.enabled = false
        }
        if !grade.textOverlays.contains(where: { $0.id == selectedTextOverlay }) { selectedTextOverlay = nil }
        if !timelineSegments.contains(where: { $0.id == selectedTimelineSegment }) { selectedTimelineSegment = nil }
    }

    private func applyGradeChanges(_ changes: [EditHistoryChange], grades: [URL: Grade], label: String, scope: EditScope) {
        guard editHistory.record(changes, label: label, scope: scope) else { return }
        if let target = automation.recordingAsset, let change = changes.first(where: { $0.media == target }) {
            automation.capture(asset: target, before: change.before, after: change.after, title: label, mergeKey: nil)
        }
        applyingEditHistory = true
        defer { applyingEditHistory = false }
        for (url, decision) in grades {
            decisions[url] = decision
            if url == selection {
                grade = decision
                repairEditSelection()
            } else {
                saveDecision(decision, for: url)
            }
        }
        scheduleLibraryWrite()
    }

    func applyLookToFolder() { applyStyle(to: Set(media)) }

    func applyStyle(to targets: Set<URL>) {
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        for url in targets where url != selection {
            let original = resolvedGrade(for: url)
            var decision = original
            decision.look = grade.look
            decision.strength = grade.strength
            decision.styleLayers = grade.styleLayers
            decision.autoMode = grade.autoMode
            decision.autoAdjustment = nil
            if copyStyleInput && GradeEngine.isVideo(url) {
                decision.input = grade.input
                decision.rendering = grade.rendering
                decision.technicalLook = grade.technicalLook
            }
            changes.append(.init(media: url, before: original, after: decision))
            grades[url] = decision
        }
        applyGradeChanges(changes, grades: grades, label: "Apply Styles to Media", scope: .styles)
        status = "Applied the current style to \(grades.count) files."
    }

    func applySavedRecipe(_ recipe: PortableEditRecipe, groups: Set<RecipeGroup>, targets: Set<URL>) async {
        do {
            let prepared = try recipe.prepared(groups: groups, availableStyles: importedLayerStyles)
            var changes: [EditHistoryChange] = []
            var grades: [URL: Grade] = [:]
            for url in targets {
                let original = resolvedGrade(for: url)
                var next = prepared.applying(to: original)
                if prepared.runsAutoFrame { next = try await GradeEngine().autoFramed(next, source: url) }
                changes.append(.init(media: url, before: original, after: next))
                grades[url] = next
            }
            for change in changes {
                guard media.contains(change.media),
                      EditHistoryChange(media: change.media, before: change.before,
                                        after: resolvedGrade(for: change.media)).inferredScope == nil else {
                    throw LuttyError.message("An asset changed while the recipe was running.")
                }
            }
            applyGradeChanges(changes, grades: grades, label: "Apply " + recipe.name, scope: .batch)
            status = "Applied \(recipe.name) to \(grades.count) files."
        } catch {
            status = error.localizedDescription
        }
    }

    func reportWorkflowStatus(_ message: String) { status = message }

    func runAutomation(_ workflow: AutomationWorkflow, on urls: [URL], purpose: AutomationRunPurpose) {
        guard !urls.isEmpty, !automation.running, automation.canEdit else { return }
        let originals = urls.map { ($0, resolvedGrade(for: $0)) }
        let styles = importedLayerStyles
        let preset = batchTarget
        let custom = batchCustomExport
        let monitor = jobs
        let job = monitor.start(workflow.name, kind: .automation)
        monitor.update(job, completed: 0, total: originals.count)
        automation.startRun()
        let work = Task.detached(priority: .userInitiated) {
            let prepared = try workflow.prepared(availableStyles: styles)
            var assessments: [AutomationRunItem] = []
            var grades: [URL: Grade] = [:]
            let interval = max(1, originals.count / 100)
            for (offset, entry) in originals.enumerated() {
                try Task.checkCancellation()
                let (url, grade) = entry
                do {
                    guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                          FileManager.default.isReadableFile(atPath: url.path) else {
                        throw LuttyError.message("The source file is missing or unreadable.")
                    }
                    let video = GradeEngine.isVideo(url)
                    if purpose == .export || purpose == .batchPreview {
                        let settings = preset == .custom ? custom.settings(video: video) : [:]
                        guard try !ProductionExport.outputExtensions(source: url, preset: preset.rawValue, settings: settings).isEmpty else {
                            throw LuttyError.message("The Batch export preset does not support this asset.")
                        }
                    }
                    let duration: Double? = if workflow.requiresSourceDuration && video {
                        try await GradeEngine.videoInfo(url).duration
                    } else { nil }
                    grades[url] = try await prepared.apply(to: grade, source: url, sourceDuration: duration)
                    assessments.append(.init(id: url, error: nil))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    assessments.append(.init(id: url, error: error.localizedDescription))
                }
                let done = offset + 1
                if done == originals.count || done % interval == 0 {
                    await monitor.update(job, completed: done, total: originals.count)
                }
            }
            return (assessments, grades)
        }
        monitor.setCancellation(job) { work.cancel() }
        Task { [weak self] in
            guard let self else { return }
            do {
                var (items, grades) = try await work.value
                if work.isCancelled { throw CancellationError() }
                if purpose == .apply {
                    let currentMedia = Set(self.media)
                    var changes: [EditHistoryChange] = []
                    for (index, entry) in originals.enumerated() {
                        let (url, original) = entry
                        guard var next = grades[url] else { continue }
                        let current = self.resolvedGrade(for: url)
                        guard currentMedia.contains(url),
                              EditHistoryChange(media: url, before: original, after: current).inferredScope == nil else {
                            grades[url] = nil
                            items[index] = .init(id: url, error: "The asset changed while the workflow was running.")
                            continue
                        }
                        if next.input == current.input, next.autoMode == current.autoMode,
                           next.technicalLook?.id == current.technicalLook?.id {
                            next.autoAdjustment = current.autoAdjustment
                        }
                        grades[url] = next
                        changes.append(.init(media: url, before: current, after: next))
                    }
                    if grades.count == originals.count {
                        let oldTimeline = self.grade.timeline
                        let oldTime = oldTimeline.sourceTime(at: self.playhead, sourceDuration: self.sourceDuration)
                        self.applyGradeChanges(changes, grades: grades, label: "Apply " + workflow.name, scope: .batch)
                        if let selected = self.selection, grades[selected] != nil,
                           self.isVideo, oldTimeline != self.grade.timeline {
                            let time = oldTime.flatMap {
                                self.grade.timeline.editedTime(forSourceTime: $0, sourceDuration: self.sourceDuration)
                            }
                            self.reloadTimeline(selected, at: time ?? self.playhead)
                        }
                    }
                }
                var message = "\(grades.count) of \(urls.count) assets can run this workflow."
                var failed = grades.isEmpty
                if purpose == .apply {
                    failed = grades.count != urls.count
                    message = failed ? "Choose compatible assets to apply this workflow." :
                        "Applied workflow to \(grades.count) assets."
                }
                if purpose == .export, !grades.isEmpty {
                    let eligible = urls.filter { grades[$0] != nil }
                    let count = self.exportJobs.count
                    failed = !self.enqueueExports(eligible, preset: preset, aspect: .keep,
                        location: [.highDefImage, .highDefVideo].contains(preset), batch: true,
                        workflowGrades: grades, workflowExportSettings: custom)
                    message = failed ? self.status : "Queued \(self.exportJobs.count - count) exports using \(workflow.name)."
                }
                self.automation.endRun(items, message: message)
                monitor.finish(job, state: failed ? .failed : .completed, detail: message)
            } catch is CancellationError {
                self.automation.endRun([], message: "Workflow cancelled.")
                monitor.finish(job, state: .cancelled)
            } catch {
                self.automation.endRun([], message: error.localizedDescription)
                monitor.finish(job, state: .failed, detail: error.localizedDescription)
            }
        }
    }

    private func loadLibrary() async {
        do {
            snapshot = try LibraryStore.load()
            recentFolders = snapshot.recentFolders.map { URL(fileURLWithPath: $0) }
            for (path, settings) in snapshot.edits where !FileManager.default.fileExists(atPath: path) {
                var stale = false
                if let bookmark = settings.bookmark,
                   let moved = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
                                        relativeTo: nil, bookmarkDataIsStale: &stale),
                   FileManager.default.fileExists(atPath: moved.path) {
                    snapshot.edits.removeValue(forKey: path)
                    snapshot.edits[moved.path] = settings
                    moveMediaPreferences(from: URL(fileURLWithPath: path), to: moved)
                } else {
                    missingFiles.append(URL(fileURLWithPath: path))
                }
            }
            await addAndWait(snapshot.styles.map { URL(fileURLWithPath: $0) }, styleOnly: true)
        } catch {
            status = error.localizedDescription
        }
    }

    private func resolvedGrade(for file: URL, includingSelection: Bool = true) -> Grade {
        if includingSelection && file == selection { return grade }
        if var existing = decisions[file] ?? savedGrade(for: file) {
            existing.layerStyles = importedLayerStyles
            return existing
        }
        let defaults = snapshot.inheritedDefaults?[file.path] ?? currentFolder.flatMap { snapshot.defaults[$0.path] }
        var result = Grade()
        result.layerStyles = importedLayerStyles
        result.input = PreviewMedia.defaultInput(
            for: file,
            inherited: defaults?.input.flatMap(InputProfile.init(rawValue:))
        )
        result.autoMode = defaults?.auto.flatMap(AutoMode.init(rawValue:)) ?? .folderDefault
        return result
    }

    private func savedGrade(for file: URL) -> Grade? {
        guard let edit = snapshot.edits[file.path] else { return nil }
        func style(_ key: String?) -> Cube? {
            guard let key else { return nil }
            if let stock = StockLook(rawValue: key) { return Cube(stock: stock) }
            return looks.first { styleFiles[$0.id]?.path == key }
        }
        var restored = Grade()
        if GradeEngine.isVideo(file) {
            restored.input = InputProfile(rawValue: edit.input) ?? .display
            restored.technicalLook = style(edit.technical)
        }
        restored.rendering = edit.rendering.flatMap(LogRendering.init(rawValue:)) ?? .standard
        restored.look = style(edit.look)
        restored.strength = edit.strength
        restored.crop = FrameCrop(rawValue: edit.crop) ?? .original
        restored.cropRectangle = edit.rectangle
        restored.customCropRatio = edit.customCropRatio
        restored.cropVariants = edit.cropVariants ?? [:]
        restored.geometry = edit.geometry ?? PictureGeometry()
        restored.autoMode = AutoMode(rawValue: edit.auto) ?? .folderDefault
        restored.picture = edit.picture ?? PictureAdjustments()
        restored.styleLayers = edit.styleLayers ?? []
        restored.textOverlays = edit.textOverlays ?? []
        restored.timeline = edit.timeline ?? TimelineEdits()
        restored.audio = edit.audio ?? AudioEdits()
        return restored
    }

    private func styleToken(_ look: Cube?) -> String? {
        guard let look else { return nil }
        if look.kind == .stock { return look.stockLook?.rawValue }
        return styleFiles[look.id]?.path
    }

    private func saveDecision(_ decision: Grade, for file: URL) {
        guard saveEnabled else { return }
        let bookmark = snapshot.edits[file.path]?.bookmark ?? (try? file.bookmarkData(options: .minimalBookmark))
        snapshot.edits[file.path] = libraryEdit(decision, bookmark: bookmark)
    }

    /// Each file's grade as the editor would use it now, with a fingerprint that changes when its edits change.
    func unifyGrades(for files: [URL]) -> [(grade: Grade, fingerprint: Data)] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return files.map { file in
            let grade = resolvedGrade(for: file)
            var fingerprint = (try? encoder.encode(libraryEdit(grade, bookmark: nil))) ?? Data()
            fingerprint += Data(grade.styleLayers.compactMap(\.styleKey).compactMap { importedLayerStyles[$0]?.id.uuidString }
                .joined(separator: "|").utf8)
            return (grade, fingerprint)
        }
    }

    private func libraryEdit(_ decision: Grade, bookmark: Data?) -> LibrarySnapshot.Edit {
        .init(bookmark: bookmark, input: decision.input.rawValue, look: styleToken(decision.look),
            technical: styleToken(decision.technicalLook), strength: decision.strength, crop: decision.crop.rawValue,
            rectangle: decision.cropRectangle, customCropRatio: decision.customCropRatio,
            cropVariants: decision.cropVariants.isEmpty ? nil : decision.cropVariants,
            geometry: decision.geometry.isIdentity ? nil : decision.geometry.normalized,
            auto: decision.autoMode.rawValue, picture: decision.picture,
            styleLayers: decision.styleLayers, textOverlays: decision.textOverlays, timeline: decision.timeline,
            audio: decision.audio.isNeutral ? nil : decision.audio,
            rendering: decision.rendering == .standard ? nil : decision.rendering.rawValue)
    }

    private func updateSavedDecision() {
        guard saveEnabled, !switchingMedia, let selection else { return }
        saveDecision(grade, for: selection)
        scheduleLibraryWrite()
    }

    private func scheduleLibraryWrite() {
        guard saveEnabled else { return }
        writeLibraryTask?.cancel()
        writeLibraryTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self else { return }
            do { try await LibraryStore.shared.save(self.snapshot) }
            catch where !Task.isCancelled { self.status = error.localizedDescription }
            catch {}
        }
    }

    func saveFolderDefaults() {
        guard let currentFolder else { return }
        snapshot.defaults[currentFolder.path] = .init(input: grade.input.rawValue, auto: grade.autoMode.rawValue)
        scheduleLibraryWrite()
        status = "Saved input and Auto defaults for new media."
    }

    func relink(_ missing: URL) {
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let replacement = panel.url,
              MediaFiles.isMedia(replacement), GradeEngine.isVideo(missing) == GradeEngine.isVideo(replacement) else { return }
        if var edit = snapshot.edits.removeValue(forKey: missing.path) {
            edit.bookmark = try? replacement.bookmarkData(options: .minimalBookmark)
            snapshot.edits[replacement.path] = edit
        }
        missingFiles.removeAll { $0 == missing }
        moveMediaPreferences(from: missing, to: replacement)
        add([replacement])
        select(replacement)
        scheduleLibraryWrite()
    }

    private func moveMediaPreferences(from old: URL, to replacement: URL) {
        workflow.relink(from: old, to: replacement)
        if let inherited = snapshot.inheritedDefaults?.removeValue(forKey: old.path),
           snapshot.inheritedDefaults?[replacement.path] == nil {
            snapshot.inheritedDefaults?[replacement.path] = inherited
        }
    }

    func clearPreviewCache() {
        posterCache.clearEntries()
        rawPreviewCache.clear()
        posters.reset()
        styleThumbnailGeneration += 1
        let generation = styleThumbnailGeneration
        Task { [styleThumbnails] in await styleThumbnails.reset(to: generation) }
        do { _ = try PreviewCache().clear(); status = "Preview cache cleared." }
        catch { status = error.localizedDescription }
    }

    func copyDebugInfo() {
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        let info = "Lutty · \(os)\nMedia: \(media.count)\nStyles: \(looks.count)\nExport jobs: \(exportJobs.count)"
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(info, forType: .string)
        status = "Copied debug info."
    }

    func styleTooltip(_ title: String, look: Cube?) -> String {
        guard let look else { return "Show the image with its input and Auto adjustments, without a creative style." }
        if let stock = look.stockLook {
            if let detail = stock.detail { return detail }
            switch stock {
            case .warm: return "Built-in style. Warms the overall color balance."
            case .cool: return "Built-in style. Cools the overall color balance."
            case .mono: return "Built-in style. Renders the image in black and white."
            case .richContrast: return "Built-in style. Deepens shadows and strengthens contrast."
            case .vibrant: return "Built-in style. Boosts color intensity."
            default: return "Built-in creative style."
            }
        }
        let source = styleFiles[look.id]?.lastPathComponent ?? title
        if look.partial {
            return [source, "Applied " + look.applied.joined(separator: ", "),
                    look.skipped.isEmpty ? "" : "Skipped " + look.skipped.joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return "Imported style · " + source
    }

    func refreshAuto() async {
        guard let selection else { return }
        let key = autoKey
        if !needsAutoAnalysis {
            loadedAutoKey = key
            if grade.autoAdjustment != nil { grade.autoAdjustment = nil }
            return
        }
        if hasCurrentAuto, grade.autoAdjustment != nil { return }
        if let cached = autoResults[key] {
            loadedAutoKey = key
            grade.autoAdjustment = cached
            return
        }
        let profile = LuttyProfiler.active
        let trace = profile?.begin("auto.start", page: page.automationName)
        defer { profile?.record("auto.end", trace: trace, since: trace, outcome: Task.isCancelled ? "cancelled" : nil) }
        var settings = grade
        settings.autoAdjustment = nil
        if grade.autoAdjustment != nil { grade.autoAdjustment = nil }
        let engine = previewEngine
        let task = Task.detached(priority: .utility) {
            try await engine.preparedGrade(for: selection, with: settings).autoAdjustment
        }
        do {
            let adjustment = try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
            guard !Task.isCancelled, key == autoKey else { return }
            if let adjustment {
                if autoResults.count >= 64, let first = autoResults.keys.first { autoResults[first] = nil }
                autoResults[key] = adjustment
            }
            loadedAutoKey = key
            grade.autoAdjustment = adjustment
        } catch where !Task.isCancelled {
            status = error.localizedDescription
        } catch {}
    }

    func refreshExportPreview() async {
        let key = exportPreviewKey
        exportPreviewPlan = nil
        guard !key.isEmpty, let selection else { return }
        let settings = exportSettings(for: selection)
        let profile = exportTarget
        do {
            let options = try ProductionExport.outputExtensions(source: selection, preset: profile.rawValue, settings: settings)
            guard let ext = options.first else { return }
            let plan = try await ProductionExport.plan(source: selection, grade: grade,
                destination: URL(fileURLWithPath: "/preview").appendingPathExtension(ext),
                preset: profile.rawValue, aspect: exportAspect.rawValue, settings: settings)
            if !Task.isCancelled, exportPreviewKey == key { exportPreviewPlan = plan }
        } catch where !Task.isCancelled {
            status = error.localizedDescription
        } catch {}
    }

    var mainExportDestination: URL? {
        exportDirectory ?? selection.map { defaultExportDirectory(for: $0, batch: false) }
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = exportDirectory ?? currentFolder ?? selection?.deletingLastPathComponent()
        if panel.runModal() == .OK { exportDirectory = panel.url }
    }

    private func defaultExportDirectory(for source: URL, batch: Bool) -> URL {
        let parent = source.deletingLastPathComponent()
        if source.path.hasPrefix((Bundle.main.resourceURL?.path ?? "\u{0}") + "/") {
            return URL.documentsDirectory.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
        }
        return parent.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
    }

    func export() {
        guard let selection else { return }
        let sources: [URL]
        switch exportScope {
        case .current: sources = [selection]
        case .selected: sources = media.filter { mediaSelection.contains($0) }
        case .filtered: sources = visibleMedia
        }
        enqueueExports(sources, preset: exportTarget, aspect: exportAspect, location: exportLocation, batch: false)
    }

    func enqueueQuickExport(source: URL, configuration: QuickExportConfiguration) -> Bool {
        guard let preset = ExportTarget(rawValue: configuration.preset),
              let aspect = ExportAspect(rawValue: configuration.aspect) else { return false }
        let outputFolder = configuration.destination ?? defaultExportDirectory(for: source, batch: false)
        if let destination = configuration.destination,
           !FileManager.default.isWritableFile(atPath: destination.path) { return false }
        let queued = enqueueExports([source], preset: preset, aspect: aspect, location: configuration.location,
                                    batch: false, quick: configuration)
        if queued { status = "Queued \(preset.title) · \(outputFolder.lastPathComponent)" }
        return queued
    }

    func exportBatch() {
        let sources = media.filter { batchSelection.contains($0) }
        if let automationWorkflow = automation.batchWorkflow {
            runAutomation(automationWorkflow, on: sources, purpose: .export)
            return
        }
        enqueueExports(sources, preset: batchTarget, aspect: .keep,
                       location: [.highDefImage, .highDefVideo].contains(batchTarget), batch: true)
    }

    private var reservedExportDestinations: [URL] {
        exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.destination)
    }

    @discardableResult
    private func enqueueExports(_ sources: [URL], preset: ExportTarget, aspect: ExportAspect,
                                location: Bool, batch: Bool, quick: QuickExportConfiguration? = nil,
                                workflowGrades: [URL: Grade]? = nil, workflowExportSettings: CustomExportSettings? = nil) -> Bool {
        let batchRecipe: PortableEditRecipe.Prepared?
        do {
            batchRecipe = batch && workflowGrades == nil ? try workflow.batchRecipe?.prepared(groups: workflow.batchRecipeGroups,
                                                                      availableStyles: importedLayerStyles) : nil
        } catch {
            status = error.localizedDescription
            return false
        }
        if let batchRecipe, batchRecipe.runsAutoFrame {
            let inputs = sources.map { ($0, batchRecipe.applying(to: resolvedGrade(for: $0))) }
            Task {
                do {
                    var framed = [URL: Grade]()
                    for (url, input) in inputs {
                        framed[url] = try await GradeEngine().autoFramed(input, source: url)
                    }
                    enqueueExports(sources, preset: preset, aspect: aspect, location: location,
                                   batch: true, workflowGrades: framed, workflowExportSettings: workflowExportSettings)
                } catch { status = error.localizedDescription }
            }
            return true
        }
        let overrideDirectory = batch ? nil : (quick == nil ? exportDirectory : quick?.destination)
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []
        for source in sources {
            do {
                let directory = overrideDirectory ?? defaultExportDirectory(for: source, batch: batch)
                let settings = batch
                    ? (preset == .custom ? (workflowExportSettings ?? batchCustomExport).settings(video: GradeEngine.isVideo(source)) : [:])
                    : (quick?.settings(for: source) ?? exportSettings(for: source))
                let formats = try ProductionExport.outputExtensions(source: source, preset: preset.rawValue, settings: settings)
                guard !formats.isEmpty else {
                    skipped.append("\(source.lastPathComponent) is incompatible with this preset.")
                    continue
                }
                if !preparedFolders.contains(directory) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    preparedFolders.insert(directory)
                }
                var decision = workflowGrades?[source] ?? resolvedGrade(for: source)
                if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
                if let batchRecipe {
                    decision = batchRecipe.applying(to: decision)
                } else if batch, workflowGrades == nil {
                    if batchStyle == "current" {
                        decision.look = grade.look
                        decision.strength = grade.strength
                        decision.styleLayers = grade.styleLayers
                    } else if batchStyle != "" {
                        decision.look = StockLook(rawValue: batchStyle).map(Cube.init(stock:)) ?? importedLayerStyles[batchStyle]
                        decision.strength = batchStyleStrength
                        decision.styleLayers = []
                    }
                    if batchApplyPicture { decision.picture = batchPicture }
                }
                for ext in formats {
                    let stem = source.deletingPathExtension().lastPathComponent + "__" + preset.rawValue
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    pending.append(AppExportJob(source: source, destination: destination, grade: decision, preset: preset,
                                                aspect: aspect, location: location, settings: settings))
                }
            } catch {
                skipped.append("\(source.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        guard let firstJob = pending.first else {
            status = skipped.first ?? "Select media to export."
            return false
        }
        if !batch && quick == nil {
            workflow.lastExport = QuickExportConfiguration(preset: preset.rawValue, aspect: aspect.rawValue,
                location: location, settings: firstJob.settings, destination: overrideDirectory,
                stillSettings: exportSettings(video: false), videoSettings: exportSettings(video: true))
        }
        exportJobs += pending
        trackQueuedExports(pending)
        scheduleExports()
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        }
        return true
    }

    func exportSettings(for source: URL) -> [String: String] {
        exportSettings(video: GradeEngine.isVideo(source))
    }

    private func exportSettings(video: Bool) -> [String: String] {
        var settings = deliveryBudget.settings(forVideo: video)
        if exportAspect == .keep && exportFill != .color {
            settings["fill"] = exportFill.rawValue
            if exportFill == .matte {
                settings["matteWidth"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), exportMatteWidth)
                settings["matteColor"] = exportMatteColor
            }
        }
        if exportTarget == .highDefVideo && highDefCodec != "prores" { settings["codec"] = highDefCodec }
        guard exportTarget == .custom else { return settings }
        settings.merge(customExport.settings(video: video, targetSize: deliveryBudget.enabled)) { _, custom in custom }
        return settings
    }

    private func scheduleExports() {
        let active = exportJobs.filter { exportTasks[$0.id] != nil }
        var stills = active.filter { !GradeEngine.isVideo($0.source) }.count
        var video = active.contains { GradeEngine.isVideo($0.source) }
        for index in exportJobs.indices where exportJobs[index].status == .waiting {
            if video && stills >= 2 { break }
            let job = exportJobs[index]
            if pausedExportVolumes.contains(ExportFailure.volume(for: job.destination)) {
                jobs.update(job.id, detail: "Waiting for storage space")
                continue
            }
            if GradeEngine.isVideo(job.source) {
                if video { continue }
                video = true
            } else {
                if stills >= 2 { continue }
                stills += 1
            }
            exportJobs[index].status = .rendering
            jobs.run(job.id, detail: "Preparing export")
            let profile = LuttyProfiler.active
            let trace = profile?.begin("export.start", page: page.automationName, outcome: job.preset.rawValue)
            exportTasks[job.id] = Task.detached(priority: .userInitiated) { [weak self] in
                var outcome = "cancelled"
                defer { profile?.record("export.end", trace: trace, since: trace, outcome: outcome) }
                do {
                    try await ProductionExport.run(source: job.source, grade: job.grade, destination: job.destination,
                        preset: job.preset.rawValue, aspect: job.aspect.rawValue, includeLocation: job.location,
                        settings: job.settings) { [weak self] progress in
                            await self?.reportExportProgress(progress, id: job.id)
                        }
                    await self?.finishExport(job.id, status: .done, error: nil)
                    outcome = "done"
                } catch is CancellationError {
                    await self?.finishExport(job.id, status: .cancelled, error: nil)
                } catch {
                    if Task.isCancelled {
                        await self?.finishExport(job.id, status: .cancelled, error: nil)
                    } else {
                        outcome = "failed"
                        await self?.finishExport(job.id, status: .failed, error: error.localizedDescription,
                                                 diskFull: ExportFailure.isDiskFull(error))
                    }
                }
            }
        }
        exporting = !exportTasks.isEmpty
    }

    private func trackQueuedExports(_ exports: [AppExportJob]) {
        jobs.queue(exports.map {
            BackgroundJob(id: $0.id, title: $0.destination.lastPathComponent,
                          kind: .export, state: .queued, detail: $0.preset.title)
        }) { [weak self] id in
            self?.cancelExport(id)
        }
    }

    private func reportExportProgress(_ progress: ProductionExport.Progress, id: UUID) {
        switch progress {
        case let .encoding(fraction): jobs.updateFraction(id, fraction: fraction, detail: "Encoding video")
        case .finalizing: jobs.run(id, detail: "Finishing video")
        case .remuxing: jobs.run(id, detail: "Packaging MKV")
        case .retrying: jobs.run(id, detail: "Adjusting export to fit target size")
        }
    }

    func cancelExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        if exportJobs[index].status == .waiting {
            exportJobs[index].status = .cancelled
            jobs.finish(id, state: .cancelled)
        } else if let task = exportTasks[id] {
            jobs.markCancelRequested(id)
            task.cancel()
        }
    }

    func retryExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(exportJobs[index].status) else { return }
        var names = ExportNames(reserving: reservedExportDestinations)
        let path = names.allocate(exportJobs[index].destination)
        exportJobs[index].destination = path
        pausedExportVolumes.remove(ExportFailure.volume(for: path))
        exportJobs[index].status = .waiting
        exportJobs[index].error = nil
        trackQueuedExports([exportJobs[index]])
        scheduleExports()
    }

    var hasPendingExports: Bool {
        !exportTasks.isEmpty || exportJobs.contains { $0.status == .waiting } || (unifyLoaded && unify.hasActiveWork)
    }

    func cancelAllExports() async {
        let active = Array(exportTasks.values)
        let pending = exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.id)
        for id in pending { cancelExport(id) }
        if unifyLoaded { await unify.cancelAllWork() }
        for task in active { await task.value }
    }

    private func finishExport(_ id: UUID, status result: AppExportJob.Status, error: String?, diskFull: Bool = false) {
        exportTasks[id] = nil
        switch result {
        case .done: jobs.finish(id)
        case .failed: jobs.finish(id, state: .failed, detail: error)
        case .cancelled: jobs.finish(id, state: .cancelled)
        case .waiting, .rendering: break
        }
        if let index = exportJobs.firstIndex(where: { $0.id == id }) {
            exportJobs[index].status = result
            exportJobs[index].error = error
            if result == .done,
               let bytes = try? exportJobs[index].destination.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                exportJobs[index].actualBytes = Int64(bytes)
            }
            if diskFull { pausedExportVolumes.insert(ExportFailure.volume(for: exportJobs[index].destination)) }
            status = error ?? "\(result.rawValue.capitalized) · \(exportJobs[index].destination.lastPathComponent)"
        }
        scheduleExports()
    }
}
