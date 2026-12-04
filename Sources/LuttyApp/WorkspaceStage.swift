import AppKit
import LuttyCore
import SwiftUI

/// The shared preview canvas: the primary content of every editing tab and of Batch. It sits above the shared
/// tray (`WorkspaceTray`), which `WorkspaceView` draws once for every tab. Because every editing tab and Batch
/// use this one view in the same place, switching between them keeps the Viewer, selection and playhead.
///
/// Tab-specific content stays here rather than in the tray. On Batch the stage is the work surface: the filters,
/// a shorter preview of the current asset and the thumbnail browser (`BatchBrowser`) for choosing the files that
/// Batch exports or runs a workflow on. The Media tab's photo style carousel for stills sits below the canvas.
/// `WorkspaceSurface` lists which tabs use the stage.
@MainActor
struct WorkspaceStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.workspaceStyleShelfHeight) private var styleShelfHeight

    var body: some View {
        GeometryReader { geometry in
            let browsing = workspace.page == .batch && !workspace.previewFullscreen
            VStack(spacing: 0) {
                if browsing {
                    BatchToolbar(workspace: workspace, compact: geometry.size.width < BatchToolbar.compactWidth)
                        .devLabel("BatchToolbar", row: 1)
                }
                // The canvas keeps its place in the hierarchy on every tab, so the Viewer survives tab switches.
                // Batch shows it only for a current asset, at a height that leaves the browser most of the room.
                if !browsing || workspace.selection != nil {
                    previewCanvas
                        .frame(maxWidth: .infinity,
                               maxHeight: browsing ? Self.batchPreviewHeight(geometry.size.height) : .infinity)
                        .accessibilityIdentifier("lutty.stage.preview")
                }
                if browsing {
                    Rectangle().fill(LuttyTheme.divider).frame(height: 1).accessibilityHidden(true)
                    BatchBrowser(workspace: workspace)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .devLabel("BatchBrowser")
                }
                if styleShelfHeight > 0 {
                    // The Media tab's style shelf for stills. It is part of Media's content, directly above the tray.
                    PhotoStyleCarousel(workspace: workspace)
                        .frame(height: styleShelfHeight)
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

    /// The current asset's preview on Batch: about a third of the stage, so several rows of thumbnails stay in view.
    private static func batchPreviewHeight(_ stage: CGFloat) -> CGFloat {
        min(320, max(130, stage * 0.34))
    }

    private var previewCanvas: some View {
        ZStack {
            Color.black
            if workspace.selection != nil {
                // A content capture keeps the live Viewer: it paints the rendered frame inside the canvas, under
                // the AppKit text selection, so the capture shows the same outline and handles as the window.
                Viewer(workspace: workspace)
                    .devLabel("Viewer", row: 1)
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
                        .devLabel("TransportView", row: 1)
                    VideoFrameActions(workspace: workspace).padding(.trailing, 8)
                }
                .frame(height: LuttyCore.PreviewLayout.transportHeight)
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.transport")
                VStack(spacing: 0) {
                    if layout.momentsLaneHeight > 0 {
                        MomentsLane(entries: workspace.momentLaneEntries, selectedID: workspace.selectedMomentID,
                                    duration: workspace.duration, playhead: workspace.playhead,
                                    actions: .init(select: workspace.selectMoment,
                                                   seek: { workspace.scrub(to: $0, precise: true) },
                                                   add: workspace.addMoment, setBounds: workspace.setMomentBounds,
                                                   remove: workspace.removeMoment, dismiss: workspace.dismissMoment,
                                                   markerFocusChanged: { workspace.momentMarkerFocused = $0 }),
                                    addShortcut: .addMoment, previousShortcut: .previousMoment, nextShortcut: .nextMoment,
                                    allowsAdd: workspace.canAddMoment)
                        .devLabel("MomentsLane")
                    }
                    TimelineEditor(workspace: workspace)
                        .devLabel("TimelineEditor")
                    AudioTimeline(workspace: workspace)
                        .devLabel("AudioTimeline")
                }
                .frame(height: layout.videoControlsHeight - LuttyCore.PreviewLayout.transportHeight, alignment: .top)
                .clipped()
                .background(LuttyTheme.rail)
                .accessibilityIdentifier("lutty.tray.timeline")
            case .storyboard:
                UnifyTransport(unify: workspace.unify)
                    .accessibilityIdentifier("lutty.tray.transport")
                    .devLabel("UnifyTransport", row: 1)
            case .none:
                EmptyView()
            }
            if layout.filmstripHeight > 0 {
                Filmstrip(workspace: workspace)
                    .frame(height: layout.filmstripHeight)
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.tray.mediaSelector")
                    .devLabel("Filmstrip", row: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Transport and media")
        .accessibilityIdentifier("lutty.tray")
    }
}
