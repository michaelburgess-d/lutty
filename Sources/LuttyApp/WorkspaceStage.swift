import AppKit
import LuttyCore
import LuttyDesignSystem
import SwiftUI
import LuttyProject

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
        // The picture itself redraws through `Viewer`; nothing this view chooses depends on a slider's value.
        workspace.ignoringSliderTicks { previewCanvas }
    }

    private var previewCanvas: some View {
        let panoramaProfileGrid = workspace.showsPanoramaSplitProfileGrid
        let multi = workspace.multiPreviewEffective
        let multiNeedsSelection = !multi && !panoramaProfileGrid && workspace.showsMultiNeedsSelectionScreen
        let hideSingleOverlays = multi || multiNeedsSelection || panoramaProfileGrid
        let generationJob = hideSingleOverlays ? nil : workspace.activeGenerationPreviewJob
        return ZStack {
            Color.black
            if panoramaProfileGrid {
                ProfileGridView(workspace: workspace)
                    .devLabel("ProfileGridView", row: 1)
            } else if multi {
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
                    .luttyHint("viewer") {
                        HoverHints.line(LuttySettings.shared.shortcuts.bindings(for: .compareNormalized).first
                            .map { "Hold \($0.display) to see the original" })
                    }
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
               workspace.page == .export,
               workspace.selection != nil, !workspace.cropEditing,
               workspace.viewerReferenceComparison == nil,
               !(workspace.isCarouselSplitActive || workspace.exportPreviewPlan?.carouselSplit != nil) {
                ExportFramingLegendOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, workspace.cropEditing { CropOverlay(workspace: workspace) }
            if !hideSingleOverlays, workspace.retouchEditing, !workspace.cropEditing, workspace.page == .touchUp, workspace.selection != nil {
                RetouchCanvas(workspace: workspace)
            }
            if !hideSingleOverlays, let mask = workspace.activeBrushMask {
                GeometryReader { proxy in
                    StyleBrushCanvas(pictureFrame: workspace.fittedCanvasFrame(in: proxy.size,
                                                                               displayScale: displayScale),
                                     framing: workspace.ignoringSliderTicks { workspace.currentFraming },
                                     transformStack: { workspace.currentBrushTransformStack },
                                     viewportMapping: {
                                         workspace.smartMaskTransformStack(in: proxy.size, displayScale: displayScale)
                                     },
                                     stabilisationSession: workspace.stabilisationSession,
                                     redrawPublisher: workspace.viewerRedraw.eraseToAnyPublisher(),
                                     brush: workspace.styleBrush, mask: mask,
                                     pendingStickyStrokes: { workspace.pendingStickyStrokesForActiveLayer },
                                     onStrokeBegan: { workspace.pausePendingStickyCommit() },
                                     onPanDelta: { delta in
                                         workspace.panViewer(by: delta)
                                     },
                                     canSpacePan: { workspace.zoom > 1 || !workspace.isVideo },
                                     onStroke: workspace.addStroke)
                }
            }
            if !hideSingleOverlays, generationJob == nil, workspace.page == .looks, workspace.selection != nil {
                SmartMaskOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, generationJob == nil, (workspace.page == .touchUp || workspace.page == .looks), workspace.selection != nil {
                DepthFocusOverlay(workspace: workspace)
            }
            if !hideSingleOverlays, generationJob == nil { ColourPickOverlay(workspace: workspace) }
        }
        // The Info overlay, at the anchor the person chose. It hides while cropping, so it never covers the crop's
        // corner handles. The preview's controls are below the canvas, not over it.
        .previewOverlays(workspace)
        .overlay(alignment: .top) {
            VStack(spacing: 8) {
                SectionCompareBadge(workspace: workspace)
                if !hideSingleOverlays, generationJob == nil, workspace.isVideo,
                   let missing = workspace.activeMissingPictureReplacement {
                    LuttyBanner(
                        severity: .warning,
                        message: "Replacement video “\(missing.sourceFileName)” is missing. Relink or remove it before exporting.",
                        actionTitle: "Relink…",
                        action: { workspace.relinkPictureReplacement(id: missing.id) },
                        dismissal: .whileTrue("Clears once the replacement video is relinked or removed.")
                    )
                    .frame(maxWidth: 520)
                    .padding(.top, 8)
                    .padding(.horizontal, 16)
                }
            }
        }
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
            "Choose a photo or video in the Media Tray below."
        case (false, true):
            "Click a file in the Media Tray below to preview it. Command-click or its check adds it "
                + "to the selection that Batch applies edits to and exports."
        }
        let emptySymbol = batch ? Page.batch.icon : (project?.kind.symbolName ?? "photo.on.rectangle.angled")
        let accent = batch ? LuttyTheme.railAccent(for: .batch) : (project?.kind.accentColor ?? LuttyTheme.railAccent(for: .media))
        let heading: String = if nothingOpen {
            isStreamProject ? "Add stream media or go On Air" : "Add photos or videos to begin"
        } else {
            "Choose media below"
        }
        let contextLabel: String? = project.map { "\($0.kind.displayName) · \($0.displayName)" }

        return VStack(spacing: 14) {
            if let contextLabel {
                HStack(spacing: 6) {
                    Image(systemName: emptySymbol)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Text(contextLabel)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background {
                    Capsule().fill(LuttyTheme.surface)
                }
            } else {
                Image(systemName: emptySymbol)
                    .font(LuttyTheme.emptyStateGlyphFont)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
            }

            VStack(spacing: 6) {
                Text(heading)
                    .font(LuttyTheme.emptyStateHeadingFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 420)
            }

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
                        prominent: !isStreamProject,
                        showsTitle: true,
                        action: workspace.openFolder
                    )
                    LuttyIconButton(
                        title: "Add Files…",
                        systemImage: "plus",
                        detail: "Choose photos or videos from disk.",
                        shortcut: .importMedia,
                        showsTitle: true,
                        action: workspace.importMedia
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
                }
                if workspace.columnRegions.selectorCollapsed {
                    LuttyIconButton(
                        title: "Show Media Tray",
                        systemImage: MediaSelector.symbol(.strip),
                        detail: "Show the Media Tray, as Show Media in the status line "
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
            }
            .padding(.top, 4)

            if nothingOpen && project != nil {
                Button {
                    workspace.presentNewProjectHub()
                } label: {
                    Label("Switch Project", systemImage: "square.grid.2x2")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                }
                .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                .accessibilityLabel("Switch Project…")
                .accessibilityIdentifier("lutty.stage.empty.switchProject")
                .optionTooltip("Switch Project…", detail: "Return to the Project Hub to start or open another project.",
                               action: .newProject)
            }
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 28)
        .frame(maxWidth: 540)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.heroCornerRadius)
                .fill(LuttyTheme.panel)
        }
        .padding(20)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(nothingOpen ? "No media open" : "No media selected")
        .accessibilityIdentifier("lutty.stage.empty")
    }

    private static let backdrop = Bundle.main.url(forResource: "ViewerBackdrop", withExtension: "png")
        .flatMap(NSImage.init(contentsOf:))
}
