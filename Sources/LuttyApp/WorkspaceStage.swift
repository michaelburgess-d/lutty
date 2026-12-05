import AppKit
import LuttyCore
import SwiftUI

/// The shared preview canvas: the primary content of every editing tab, Batch and Settings. It sits above the
/// shared tray (`WorkspaceTray`), which `WorkspaceView` draws once for every tab. Because these tabs use this one
/// view in the same place, switching between them keeps the Viewer, selection and playhead.
///
/// Batch shows the same full preview as the editing tabs: its files are chosen in the tray's media selector, which
/// grows into a grid with the library filter in its header (`MediaSelector`). Directly below the canvas sit the
/// preview's controls: in a row drawn here for a still or no media (`PreviewControlsRow`), or at the end of the
/// tray's transport row for a clip. The Media tab's photo style carousel for stills sits below that row.
/// `WorkspaceSurface` lists which tabs use the stage.
@MainActor
struct WorkspaceStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.workspaceStyleShelfHeight) private var styleShelfHeight
    @Environment(\.workspacePreviewControlsHeight) private var controlsRowHeight
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                // The canvas keeps its place in the hierarchy on every tab, so the Viewer survives tab switches.
                previewCanvas
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("lutty.stage.preview")
                if controlsRowHeight > 0 {
                    // A still or no media has no transport row, so the preview's controls get this row instead and
                    // keep their place below the preview, at its right.
                    PreviewControlsRow(workspace: workspace)
                        .frame(height: controlsRowHeight)
                        .devLabel("PreviewControlsRow")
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
            if !multi, workspace.matchReferenceSession != nil { ViewerReferenceOverlay(workspace: workspace) }
            if workspace.cropEditing { CropOverlay(workspace: workspace) }
            if workspace.retouchEditing, !workspace.cropEditing, workspace.page == .picture, workspace.selection != nil {
                RetouchCanvas(workspace: workspace)
            }
            if let mask = workspace.activeBrushMask {
                GeometryReader { proxy in
                    StyleBrushCanvas(pictureFrame: workspace.fittedCanvasFrame(in: proxy.size,
                                                                               displayScale: displayScale),
                                     framing: workspace.currentFraming,
                                     brush: workspace.styleBrush, mask: mask, onStroke: workspace.addStroke)
                }
            }
        }
        // The Info overlay, at the anchor the person chose. It hides while cropping, so it never covers the crop's
        // corner handles. The preview's controls are below the canvas, not over it.
        .previewOverlays(workspace)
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
                if workspace.columnRegions.selectorCollapsed {
                    LuttyIconButton(title: "Show Media Selector", systemImage: MediaSelector.symbol(.strip),
                                    detail: "Show the media selector in the tray, as Show Media in the status line "
                                        + "does. Applies on every tab.",
                                    shortcut: .toggleMediaSelector, showsTitle: true) {
                        workspace.showLayoutRegion(.selector)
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

/// Height of the preview's own controls row (`PreviewLayout.controlsRowHeight`): one transport row for a still or
/// no media on a tab that shows the preview, and 0 for a clip, whose transport row holds the controls.
/// `WorkspaceView` sets it from the same layout that sizes the tray.
private struct WorkspacePreviewControlsKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    var workspacePreviewControlsHeight: CGFloat {
        get { self[WorkspacePreviewControlsKey.self] }
        set { self[WorkspacePreviewControlsKey.self] = newValue }
    }
}
