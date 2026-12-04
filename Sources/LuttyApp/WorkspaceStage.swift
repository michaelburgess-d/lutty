import AppKit
import LuttyCore
import SwiftUI

/// The shared preview canvas: the primary content of every editing tab, Batch and Settings. It sits above the
/// shared tray (`WorkspaceTray`), which `WorkspaceView` draws once for every tab. Because these tabs use this one
/// view in the same place, switching between them keeps the Viewer, selection and playhead.
///
/// Batch shows the same full preview as the editing tabs: its files are chosen in the tray's media selector, which
/// grows into a grid with the library filter in its header (`MediaSelector`). The Media tab's photo style carousel
/// for stills sits below the canvas. `WorkspaceSurface` lists which tabs use the stage.
@MainActor
struct WorkspaceStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.workspaceStyleShelfHeight) private var styleShelfHeight

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // The canvas keeps its place in the hierarchy on every tab, so the Viewer survives tab switches.
                previewCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lutty.stage.preview")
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
        .background {
            // With nothing selected Batch's canvas shows the empty stage, so nothing on it reports readiness; this
            // probe does, as Settings' does. With media selected the Viewer's frame finishes the capture.
            if workspace.page == .batch && workspace.awaitingCapture {
                SettingsCaptureProbe(workspace: workspace)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(workspace.page == .batch ? "Batch" : "Preview")
        .accessibilityIdentifier("lutty.stage")
    }

    private var previewCanvas: some View {
        let multi = workspace.multiPreviewEffective
        return ZStack {
            Color.black
            if multi {
                // Multi replaces the Viewer, which is rebuilt when Single returns (plan 56, MultiPreview.swift).
                MultiPreview(workspace: workspace)
                    .devLabel("MultiPreview", row: 1)
            } else if workspace.selection != nil {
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
            if workspace.selection != nil || multi, !workspace.cropEditing {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack(spacing: 6) {
                        // Temporary Single | Multi control until the controls overlay arrives (plan 56, stage 4).
                        LuttyIconButton(title: workspace.layout.arrangement == .multi ? "Single Preview" : "Multi Preview",
                                        systemImage: workspace.layout.arrangement == .multi ? "rectangle" : "square.grid.2x2",
                                        detail: workspace.layout.arrangement == .multi
                                            ? "Show only the current file."
                                            : "Show the selected files side by side, with their edits.") {
                            workspace.layout.arrangement = workspace.layout.arrangement == .multi ? .single : .multi
                        }
                        if workspace.selection != nil, !workspace.previewFullscreen {
                            LuttyIconButton(title: "Clean Up", systemImage: "wand.and.stars",
                                            detail: "Open AI cleanup for the selected media.",
                                            action: workspace.openCleanup)
                        }
                        if WorkspaceSurface.stagePages.contains(workspace.page.automationName) {
                            PreviewFullscreenButton(workspace: workspace)
                        }
                    }
                    if workspace.layout.arrangement == .multi, !multi {
                        Text(workspace.batchSelection.count < 2 ? "Select two or more files for Multi"
                             : "Single while editing on one canvas")
                            .font(.caption)
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.black.opacity(0.6), in: Capsule())
                            .accessibilityIdentifier("lutty.stage.multiPreview.note")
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
        let batch = workspace.page == .batch
        let message = switch (nothingOpen, batch) {
        case (true, false): "Open a folder or add photos and videos. You can also drop files, folders or style files here."
        case (true, true): "Open a folder or add photos and videos, then select the files to apply edits to and export."
        case (false, false): "Choose a photo or video in the media selector below."
        case (false, true): "Click a file in the media selector below to preview it. Command-click or its check adds it "
            + "to the selection that Batch applies edits to and exports."
        }
        return VStack(spacing: 14) {
            Image(systemName: batch ? Page.batch.icon : "photo.on.rectangle.angled").font(.system(size: 34))
                .accessibilityHidden(true)
            Text(message)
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
                if !nothingOpen && workspace.layout.selector == .hidden {
                    LuttyIconButton(title: "Show Media Selector", systemImage: MediaSelector.symbol(.strip),
                                    detail: "Show the media selector in the tray. Applies on every tab.",
                                    shortcut: .toggleMediaSelector, showsTitle: true) {
                        workspace.layout.selector = .strip
                    }
                }
                if workspace.page != .media && !batch {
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
