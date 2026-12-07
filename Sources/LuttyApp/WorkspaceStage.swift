import AppKit
import LuttyCore
import SwiftUI

/// The shared preview canvas: the primary content of every editing tab, Batch, AI Generation, Workflows, Settings
/// and Help. It sits inside `WorkspaceColumnHost` above any standalone controls row, the Media photo style shelf,
/// and the shared tray (`WorkspaceTray`). Because those tabs share this one view in the same place, switching
/// between them keeps the Viewer, selection and playhead.
///
/// Batch shows the same full preview as the editing tabs: its files are chosen in the tray's media selector, which
/// grows into a grid with the library filter in its header (`MediaSelector`). `WorkspaceSurface` lists which tabs
/// use the stage.
@MainActor
struct WorkspaceStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        previewCanvas
    }

    private var previewCanvas: some View {
        let multi = workspace.multiPreviewEffective
        let multiNeedsSelection = !multi && workspace.showsMultiNeedsSelectionScreen
        let hideSingleOverlays = multi || multiNeedsSelection
        let generationJob = hideSingleOverlays ? nil : workspace.activeGenerationPreviewJob
        return ZStack {
            Color.black
            if multi {
                // Multi replaces the Viewer, which is rebuilt when Single returns (plan 56, MultiPreview.swift).
                MultiPreview(workspace: workspace)
                    .devLabel("MultiPreview", row: 1)
            } else if multiNeedsSelection {
                // Explicit black instructional screen when Multi is chosen with < 2 selected items (`IDEAS #7`).
                MultiNeedsSelectionView(workspace: workspace)
                    .devLabel("MultiNeedsSelection", row: 1)
            } else if let generationJob {
                GenerationStagePreview(workspace: workspace, model: workspace.generation, job: generationJob)
                    .id(generationJob.id)
                    .devLabel("GenerationStagePreview", row: 1)
            } else if workspace.selection != nil {
                // A content capture keeps the live Viewer: it paints the rendered frame inside the canvas, under
                // the AppKit text selection, so the capture shows the same outline and handles as the window.
                Viewer(workspace: workspace)
                    .devLabel("Viewer", row: 1)
            } else {
                LuttyTheme.canvas
                    .overlay {
                        if settings.showArt, let artwork = Self.backdrop {
                            Image(nsImage: artwork)
                                .resizable()
                                .scaledToFill()
                                .accessibilityHidden(true)
                        }
                    }
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                emptyStage
            }
            if !hideSingleOverlays, generationJob == nil, workspace.matchReferenceSession != nil { ViewerReferenceOverlay(workspace: workspace) }
            if !hideSingleOverlays, generationJob == nil, workspace.selection != nil, !workspace.cropEditing, workspace.viewerReferenceComparison == nil,
               !(workspace.page == .export && (workspace.isCarouselSplitActive || workspace.exportPreviewPlan?.carouselSplit != nil)) {
                SafeZoneOverlayView(workspace: workspace)
            }
            if !hideSingleOverlays, generationJob == nil, workspace.page == .export, workspace.selection != nil, !workspace.cropEditing,
               workspace.viewerReferenceComparison == nil, workspace.exportPreviewPlan?.carouselSplit != nil {
                CarouselSplitOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, generationJob == nil,
               (workspace.page == .export || workspace.batchExportPreviewActive),
               workspace.selection != nil, !workspace.cropEditing,
               workspace.viewerReferenceComparison == nil,
               !(workspace.page == .export && (workspace.isCarouselSplitActive || workspace.exportPreviewPlan?.carouselSplit != nil)) {
                ExportFramingLegendOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, workspace.cropEditing { CropOverlay(workspace: workspace) }
            if !hideSingleOverlays, workspace.retouchEditing, !workspace.cropEditing, workspace.page == .picture, workspace.selection != nil {
                RetouchCanvas(workspace: workspace)
            }
            if !hideSingleOverlays, let mask = workspace.activeBrushMask {
                let deliveredCrop = brushDeliveredCrop
                GeometryReader { proxy in
                    StyleBrushCanvas(pictureFrame: workspace.fittedCanvasFrame(in: proxy.size,
                                                                               displayScale: displayScale),
                                     framing: workspace.currentFraming,
                                     transformStack: { workspace.currentBrushTransformStack },
                                     stabilisationSession: workspace.stabilisationSession,
                                     redrawPublisher: workspace.viewerRedraw.eraseToAnyPublisher(),
                                     brush: workspace.styleBrush, mask: mask,
                                     deliveredCropRect: deliveredCrop.rect,
                                     deliveredCropLabel: deliveredCrop.label,
                                     pendingStickyStrokes: { workspace.pendingStickyStrokesForActiveLayer },
                                     onStrokeBegan: { workspace.pausePendingStickyCommit() },
                                     onStroke: workspace.addStroke)
                }
            }
            if !hideSingleOverlays, generationJob == nil, workspace.page == .looks, workspace.selection != nil {
                SmartMaskOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, generationJob == nil, (workspace.page == .picture || workspace.page == .looks), workspace.selection != nil {
                DepthFocusOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, generationJob == nil,
               workspace.page == .export,
               workspace.activeProject?.kind == .mediaEdit,
               workspace.selection != nil,
               !workspace.cropEditing,
               !workspace.previewFullscreen,
               workspace.compareMode == nil,
               workspace.canvasModeBarModel == nil,
               !(workspace.exportPreviewSource == workspace.selection && workspace.exportPreviewStageLabel != nil) {
                VStack(spacing: 0) {
                    CanvasModeBar(model: .passive(
                        "Export preview · \(workspace.activeExportPresetTitle)",
                        systemImage: Page.export.icon
                    ))
                    .padding(.top, 12)
                    Spacer(minLength: 0)
                }
                .allowsHitTesting(false)
            }
        }
        // The Info overlay, at the anchor the person chose. It hides while cropping, so it never covers the crop's
        // corner handles. The preview's controls are below the canvas, not over it.
        .previewOverlays(workspace)
    }

    /// Delivered crop outline and ratio label passed to `StyleBrushCanvas` while brushing on a cropped file (`UX-057`).
    private var brushDeliveredCrop: (rect: CGRect?, label: String?) {
        let rect = workspace.grade.normalizedCrop(for: workspace.sourceSize)
        guard CropGeometry.isValid(rect), rect != CropGeometry.full else { return (nil, nil) }
        let label: String = switch workspace.grade.crop {
        case .original: "Crop"
        case .custom:
            workspace.grade.effectiveCropRatio.map { "\(FrameCrop.formatRatio($0)) crop" } ?? "Custom crop"
        default:
            "\(workspace.grade.crop.rawValue) crop"
        }
        return (rect, label)
    }

    /// The canvas before anything is selected inside an active project, the same on every stage tab and Batch:
    /// what to do, and labelled buttons that do it. With no media in the project it offers Open Folder, Add Media
    /// Files, Load Examples and Switch Project… (plus Show Media Selector / Go to Media). With media open but none
    /// selected it points at the selector in the tray instead.
    private var emptyStage: some View {
        let nothingOpen = workspace.media.isEmpty
        let batch = workspace.page == .batch
        let project = workspace.activeProject
        let isStreamProject = project?.kind == .stream
        let message: String = switch (nothingOpen, batch) {
        case (true, false):
            if let project, isStreamProject {
                "Add backgrounds, slides, or overlays for ‘\(project.displayName)’, or open Stream to go On Air."
            } else if let project {
                "Open a folder or add photos and videos to ‘\(project.displayName)’. You can also drop files, folders or style files here."
            } else {
                "Open a folder or add photos and videos. You can also drop files, folders or style files here."
            }
        case (true, true):
            if let project {
                "Open a folder or add photos and videos to ‘\(project.displayName)’, then select the files to apply edits to and export."
            } else {
                "Open a folder or add photos and videos, then select the files to apply edits to and export."
            }
        case (false, false):
            "Choose a photo or video in the media selector below."
        case (false, true):
            "Click a file in the media selector below to preview it. Command-click or its check adds it "
                + "to the selection that Batch applies edits to and exports."
        }
        let emptySymbol = batch ? Page.batch.icon : (project?.kind.symbolName ?? "photo.on.rectangle.angled")
        return VStack(spacing: LuttyTheme.controlSpacing) {
            Image(systemName: emptySymbol).font(LuttyTheme.emptyStateGlyphFont)
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            LuttyFlowLayout(spacing: LuttyTheme.rowSpacing, rowSpacing: LuttyTheme.rowSpacing, alignment: .center) {
                if nothingOpen {
                    if isStreamProject {
                        LuttyIconButton(
                            title: "Open Stream",
                            systemImage: ProjectKind.stream.symbolName,
                            detail: "Switch to the Stream tab to configure your layout and go On Air.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            workspace.record.section = .stream
                            workspace.page = .record
                        }
                        .accessibilityIdentifier("lutty.stage.empty.openStream")
                    }
                    LuttyIconButton(
                        title: "Open Folder…",
                        systemImage: "folder",
                        detail: "Open a folder of photos or videos from disk.",
                        shortcut: .openFolder,
                        showsTitle: true,
                        action: workspace.openFolder
                    )
                    if !isStreamProject && workspace.hasBundledExamples && workspace.examples.isEmpty {
                        LuttyIconButton(
                            title: "Load Examples",
                            systemImage: "sparkles.rectangle.stack",
                            detail: "Try Lutty with bundled sample photos and videos.",
                            showsTitle: true
                        ) {
                            Task { await workspace.loadExamples() }
                        }
                    }
                    LuttyIconButton(
                        title: "Add Media Files…",
                        systemImage: "plus",
                        detail: "Choose photos or videos from disk.",
                        shortcut: .importMedia,
                        showsTitle: true,
                        action: workspace.importMedia
                    )
                }
                if workspace.columnRegions.selectorCollapsed {
                    LuttyIconButton(
                        title: "Show Media Selector",
                        systemImage: MediaSelector.symbol(.strip),
                        detail: "Show the media selector in the tray, as Show Media in the status line "
                            + "does. Applies on every tab.",
                        shortcut: .toggleMediaSelector,
                        showsTitle: true
                    ) {
                        workspace.showLayoutRegion(.selector)
                    }
                }
                if workspace.page != .media && !batch {
                    LuttyIconButton(
                        title: "Go to Media",
                        systemImage: Page.media.icon,
                        detail: "Switch to the Media tab to browse and filter your library.",
                        shortcut: .mediaTab,
                        showsTitle: true
                    ) {
                        workspace.page = .media
                    }
                }
                if nothingOpen && project != nil {
                    LuttyIconButton(
                        title: "Switch Project…",
                        systemImage: "square.grid.2x2",
                        detail: "Return to the Project Hub to start or open another project.",
                        showsTitle: true
                    ) {
                        workspace.presentNewProjectHub()
                    }
                    .accessibilityIdentifier("lutty.stage.empty.switchProject")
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
