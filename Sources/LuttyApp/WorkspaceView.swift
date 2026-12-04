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
