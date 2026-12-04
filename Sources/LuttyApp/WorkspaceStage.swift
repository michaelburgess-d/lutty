import AppKit
import LuttyCore
import SwiftUI

/// The shared preview canvas: the primary content of every editing tab and of Batch. It sits above the shared
/// tray (`WorkspaceTray`), which `WorkspaceView` draws once for every tab. Because every editing tab and Batch
/// use this one view in the same place, switching between them keeps the Viewer, selection and playhead.
///
/// Tab-specific content stays here rather than in the tray: Batch's filters above the canvas, and the Media tab's
/// photo style carousel for stills below it. `WorkspaceSurface` lists which tabs use the stage.
@MainActor
struct WorkspaceStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.workspaceStyleShelfHeight) private var styleShelfHeight

    var body: some View {
        VStack(spacing: 0) {
            if workspace.page == .batch && !workspace.previewFullscreen {
                BatchToolbar(workspace: workspace)
            }
            previewCanvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityIdentifier("lutty.stage.preview")
            if styleShelfHeight > 0 {
                // The Media tab's style shelf for stills. It is part of Media's content, directly above the tray.
                PhotoStyleCarousel(workspace: workspace)
                    .frame(height: styleShelfHeight)
                    .accessibilityIdentifier("lutty.stage.styleShelf")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview")
        .accessibilityIdentifier("lutty.stage")
    }

    private var previewCanvas: some View {
        ZStack {
            Color.black
            if workspace.selection != nil {
                // A content capture keeps the live Viewer: it paints the rendered frame inside the canvas, under
                // the AppKit text selection, so the capture shows the same outline and handles as the window.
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
                emptyStage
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
            // Hidden while cropping: the crop's corner handles reach the picture's corners, where these buttons
            // sit. Apply or Cancel in the inspector, Return or Escape end the crop and bring them back.
            if workspace.selection != nil, !workspace.cropEditing {
                HStack(spacing: 6) {
                    if !workspace.previewFullscreen {
                        LuttyIconButton(title: "Clean Up", systemImage: "wand.and.stars",
                                        detail: "Open AI cleanup for the selected media.",
                                        action: workspace.openCleanup)
                    }
                    if WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                        PreviewFullscreenButton(workspace: workspace)
                    }
                }
                .padding(9)
            }
        }
    }

    /// The canvas before anything is selected, the same on every stage tab and Batch: what to do, and labelled
    /// buttons that do it. With nothing open it offers the same Open Folder and Add Media Files as the Media
    /// inspector and the File menu, plus Go to Media away from Media, matching Unify's empty library. With media
    /// open but none selected it points at the selector in the tray instead.
    private var emptyStage: some View {
        let nothingOpen = workspace.media.isEmpty
        return VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 34)).accessibilityHidden(true)
            Text(nothingOpen ? "Open a folder or add photos and videos. You can also drop files, folders or style files here."
                 : "Choose a photo or video in the media selector below.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            HStack(spacing: 8) {
                if nothingOpen {
                    LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, showsTitle: true,
                                    action: workspace.openFolder)
                    LuttyIconButton(title: "Add Media Files", systemImage: "plus", detail: "Choose photos or videos from disk.",
                                    shortcut: .importMedia, showsTitle: true, action: workspace.importMedia)
                }
                if workspace.page != .media {
                    LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon, shortcut: .mediaTab, showsTitle: true) {
                        workspace.page = .media
                    }
                }
            }
        }
        .padding(16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(nothingOpen ? "No media open" : "No media selected")
        .accessibilityIdentifier("lutty.stage.empty")
    }

    private static let backdrop = Bundle.main.url(forResource: "ViewerBackdrop", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))
}

/// The one tray at the bottom of the left-hand column on every tab: transport and lanes, then the media selector.
/// `WorkspaceView` creates it once, outside the per-tab content, so its identity, scroll position and the
/// playhead it shows survive every tab switch. Its transport drives the selected clip, or the Unify storyboard
/// while Unify is open; its selector's click follows `TraySelectorRole`.
@MainActor
struct WorkspaceTray: View {
    @ObservedObject var workspace: Workspace
    let layout: LuttyCore.PreviewLayout

    var body: some View {
        VStack(spacing: 0) {
            switch layout.transport {
            case .clip:
                HStack(spacing: 4) {
                    TransportView(workspace: workspace)
                    VideoFrameActions(workspace: workspace).padding(.trailing, 8)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                VStack(spacing: 0) {
                    TimelineEditor(workspace: workspace)
                    AudioTimeline(workspace: workspace)
                }
                .frame(height: LuttyCore.PreviewLayout.videoLaneHeight + LuttyCore.PreviewLayout.audioLaneHeight, alignment: .top)
                .clipped()
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.timeline")
            case .storyboard:
                UnifyTransport(unify: workspace.unify)
                    .accessibilityIdentifier("lutty.tray.transport")
            case .none:
                EmptyView()
            }
            if layout.filmstripHeight > 0 {
                Filmstrip(workspace: workspace)
                    .frame(height: layout.filmstripHeight)
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.mediaSelector")
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transport and media")
        .accessibilityIdentifier("lutty.tray")
    }
}
