import AppKit
import LuttyCore
import SwiftUI

/// The shared left-hand stage for every editing tab: preview canvas, video transport and lanes, the tab's shelf
/// accessory and the media selector. `PreviewLayout` places them from the bottom up, so switching tabs keeps the
/// selector and transport where they were, along with the selection and playhead held by `Workspace`.
///
/// Tabs with their own working surface (Unify, Batch) and full pages (AI Generation, Automation, Workflows,
/// Settings, Help) do not use the stage; `WorkspaceSurface` lists which is which.
@MainActor
struct WorkspaceStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        GeometryReader { geometry in
            let layout = workspace.previewLayout(in: geometry.size)
            VStack(spacing: 0) {
                previewCanvas
                    .frame(height: layout.canvasHeight)
                    .accessibilityIdentifier("lutty.stage.preview")
                if workspace.isVideo {
                    HStack(spacing: 4) {
                        TransportView(workspace: workspace)
                        VideoFrameActions(workspace: workspace).padding(.trailing, 8)
                    }
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.stage.transport")
                    VStack(spacing: 0) {
                        TimelineEditor(workspace: workspace)
                        AudioTimeline(workspace: workspace)
                    }
                    .background(LuttyTheme.rail)
                    .accessibilityIdentifier("lutty.stage.timeline")
                }
                if layout.styleCarouselHeight > 0 {
                    // The Media tab's shelf accessory for stills. It uses the slot a clip gives to its transport.
                    PhotoStyleCarousel(workspace: workspace)
                        .frame(height: layout.styleCarouselHeight)
                        .accessibilityIdentifier("lutty.stage.styleShelf")
                }
                if layout.filmstripHeight > 0 {
                    Filmstrip(workspace: workspace)
                        .frame(height: layout.filmstripHeight)
                        .background(LuttyTheme.rail)
                        .accessibilityIdentifier("lutty.stage.mediaSelector")
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview")
        .accessibilityIdentifier("lutty.stage")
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
                    if workspace.page != .media {
                        LuttyIconButton(title: "Go to Media", systemImage: Page.media.icon, shortcut: .mediaTab) {
                            workspace.page = .media
                        }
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
}
