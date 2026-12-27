import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyComposite
import LuttyProject

/// Main stage for `Record › Composite` (Plan 80 Stage 1 & Plan 64):
/// Full-width live Metal `CompositeCanvasView` (Route A `CompositeRenderer.compose`) + Studio toolbar +
/// direct-manipulation `RecordLayoutEditorCanvas` slot drop targets. Transport, timeline lanes, and
/// media browsing live in the shared `WorkspaceTray`, while source management lives in `Inspector › Sources`.
struct CompositeStage: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace
    var isExportPreview: Bool = false

    @ObservedObject private var typing = TextCanvasTyping.shared
    @StateObject private var dropState = DropState()
    @StateObject private var toolbarWidthBox = ValueBox<CGFloat>(720)

    @MainActor private final class DropState: ObservableObject {
        @Published var isTargeted = false
    }

    var body: some View {
        viewerColumn
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(LuttyTheme.canvas)
            .overlay {
                if !isExportPreview && dropState.isTargeted {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropState.isTargeted) { providers in
                handleDrop(providers)
            }
            .onChange(of: composite.pendingFixInEditorRequest) { _, request in
                guard let request else { return }
                composite.pendingFixInEditorRequest = nil
                workspace.openSourceInEditorFromComposite(request.sourceURL, targetPage: request.targetPage)
            }
            // Comparing belongs to Compose, so leaving it goes back to the edited project.
            .onChange(of: isExportPreview) { _, _ in composite.setCompareOriginal(false) }
            .onDisappear { composite.setCompareOriginal(false) }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.composite.stage")
    }

    // MARK: - Full-Width Studio Viewer

    private var exportPreviewToolbar: some View {
        let compactProject = toolbarWidthBox.value < 760
        return PreviewTopStripBar(showsProjectDivider: true, compactProjectPill: compactProject) {
            PreviewTopStripButton(
                "Back to Composite",
                systemImage: "arrow.left",
                isSelected: true,
                tint: ProjectKind.composite.accentColor,
                accessibilityLabel: "Back to Composite"
            ) {
                workspace.openCompositeTab()
            }
            .fixedSize()
            .accessibilityIdentifier("lutty.composite.exportPreview.backToComposite")
            .optionTooltip(
                "Back to Composite",
                detail: "Return to Composite to edit scenes, layouts, sources, titles, or audio.",
                action: .recordCompositeTab
            )
        } trailing: {
            EmptyView()
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        if abs(toolbarWidthBox.value - proxy.size.width) > 1 {
                            toolbarWidthBox.value = proxy.size.width
                        }
                    }
                    .onChange(of: proxy.size.width) { _, next in
                        if abs(toolbarWidthBox.value - next) > 1 {
                            toolbarWidthBox.value = next
                        }
                    }
            }
        }
    }

    private var viewerColumn: some View {
        let studio = record.compositeStudioAdapter()
        let logicalW = CGFloat(max(2, composite.project.output.width))
        let logicalH = CGFloat(max(2, composite.project.output.height))
        let hasContent = composite.hasContent
        let titleTyping = isExportPreview ? nil : composite.titleTyping

        return VStack(spacing: 0) {
            if isExportPreview {
                exportPreviewToolbar
            } else if !composite.isEditingRegions && hasContent {
                RecordLayoutStudioToolbar(
                    studio: studio,
                    showsLayoutMenu: false,
                    compositeDraft: composite,
                    onAddAnnotation: { kind in
                        composite.addAnnotation(kind: kind)
                    }
                )
            }

            ZStack {
                CompositeCanvasView(playback: composite.playback)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Composite preview canvas")
                    .accessibilityIdentifier("lutty.composite.canvas")

                // Direct-manipulation Layout Studio overlay aligned to the letterboxed Metal canvas rect.
                // Hidden while playing, editing single-recording Regions, or drawing a Focus Region.
                // In Export preview mode (`isExportPreview`), interactivity is disabled so only passive guides show.
                if hasContent && !composite.isPlaying && !composite.isEditingRegions && !composite.isEditingFocusRegion && !composite.isComparingOriginal {
                    GeometryReader { geo in
                        let fitted = CGSize(width: logicalW, height: logicalH).aspectFit(in: geo.size)
                        let fittedSize = CGSize(width: max(1, fitted.width), height: max(1, fitted.height))
                        RecordLayoutEditorCanvas(
                            studio: studio,
                            canvasSize: fittedSize,
                            interactive: !isExportPreview && titleTyping == nil,
                            onInspectPart: { partID in
                                composite.selectedStudioPartID = partID
                                LuttySectionRegistry.open("record.composite.layoutParts")
                                workspace.showLayoutRegion(.inspector)
                            },
                            onTypeOnCard: { slotID, point in
                                composite.typeOnTitleCard(slotID: slotID, at: CGPoint(
                                    x: point.x * logicalW / fittedSize.width,
                                    y: (fittedSize.height - point.y) * logicalH / fittedSize.height
                                ))
                            }
                        )
                        .frame(width: fittedSize.width, height: fittedSize.height)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)

                        if !isExportPreview && titleTyping == nil && !composite.project.annotations.isEmpty {
                            CompositeAnnotationsOverlay(
                                composite: composite,
                                playback: composite.playback,
                                canvasSize: fittedSize,
                                interactive: true
                            )
                            .frame(width: fittedSize.width, height: fittedSize.height)
                            .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                        }

                        if let titleTyping {
                            CompositeTitleTypingView(composite: composite, typing: titleTyping)
                                .id(titleTyping.id)
                                .frame(width: fittedSize.width, height: fittedSize.height)
                                .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                        }
                    }
                }

                if !isExportPreview && composite.isEditingFocusRegion {
                    GeometryReader { geo in
                        let fitted = CGSize(width: logicalW, height: logicalH).aspectFit(in: geo.size)
                        let fittedSize = CGSize(width: max(1, fitted.width), height: max(1, fitted.height))
                        CompositeFocusRegionOverlay(
                            composite: composite,
                            canvasSize: fittedSize
                        )
                        .frame(width: fittedSize.width, height: fittedSize.height)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                    }
                }

                if !isExportPreview {
                    VStack {
                        CanvasModeBar(model: typing.isActive ? .typing() : nil)
                        Spacer()
                    }
                    .padding(.top, 10)
                }

                if isExportPreview && hasContent {
                    ExportSafeZoneOverlay(workspace: workspace, canvas: CGSize(width: logicalW, height: logicalH))
                }

                if !hasContent && !composite.isEditingRegions {
                    if isExportPreview {
                        emptyExport
                    } else {
                        emptyStage
                    }
                }

                if !isExportPreview && composite.isEditingRegions {
                    CompositeRegionsCanvasOverlay(composite: composite)
                }

                if hasContent && !composite.isEditingRegions && !composite.isEditingFocusRegion && !composite.isComparingOriginal && titleTyping == nil {
                    CompositeUncheckedNotice(workspace: workspace, composite: composite)
                }

                if !composite.isEditingRegions, let error = composite.planError ?? composite.playback.loadError {
                    VStack {
                        Spacer()
                        LuttyBanner(severity: .warning, message: error,
                                    dismissal: .whileTrue("Clears when the project can be shown."))
                            .frame(maxWidth: 460)
                            .padding(10)
                    }
                } else if !isExportPreview, !composite.isEditingRegions, composite.playback.isPreparingSound {
                    VStack {
                        Spacer()
                        LuttyBanner(message: "Preparing the sound. You’ll hear the original until it’s ready.",
                                    dismissal: .whileTrue("Clears when the edited sound is ready."))
                            .frame(maxWidth: 460)
                            .padding(10)
                    }
                } else if !isExportPreview, !composite.isEditingRegions, composite.isComparingOriginal {
                    VStack {
                        Spacer()
                        LuttyBanner(
                            message: "Comparing original — preview and sound only. Exports always use your edited project.",
                            systemImage: "arrow.left.arrow.right",
                            actionTitle: "Back to Draft",
                            action: { composite.setCompareOriginal(false) },
                            dismissal: .whileTrue("Clears when you stop comparing the original.")
                        )
                        .frame(maxWidth: 480)
                        .padding(10)
                        .accessibilityIdentifier("lutty.composite.draft.comparingBanner")
                    }
                } else if !isExportPreview, !composite.isEditingRegions, let draftNotice = composite.draftAnalysisNotice {
                    VStack {
                        Spacer()
                        LuttyBanner(
                            severity: composite.draftAnalysisDidFail ? .warning : .info,
                            message: draftNotice,
                            actionTitle: "Try Again",
                            action: { composite.improveDraft() },
                            dismissal: .dismiss { composite.dismissDraftAnalysisNotice() }
                        )
                        .frame(maxWidth: 480)
                        .padding(10)
                        .accessibilityIdentifier("lutty.composite.draft.noticeBanner")
                    }
                } else if !isExportPreview, !composite.isEditingRegions, let warning = composite.videoTimingMismatchWarning {
                    VStack {
                        Spacer()
                        LuttyBanner(severity: .warning, message: warning,
                                    dismissal: .whileTrue("Clears when every recording has the same cuts."))
                            .frame(maxWidth: 520)
                            .padding(10)
                            .accessibilityIdentifier("lutty.composite.videoTimingWarning")
                    }
                }
            }
        }
    }

    // MARK: - Nothing Added Yet

    private var emptyExport: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.split.2x1")
                .font(LuttyTheme.emptyStateGlyphFont)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text("Nothing to export yet.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
            Button("Add Sources…") {
                workspace.openCompositeTab()
                LuttySectionRegistry.open("record.composite.sources")
                composite.presentAddSourcesPanel()
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .accessibilityIdentifier("lutty.composite.exportPreview.openSources")
            .optionTooltip("Add Sources", detail: "Choose recordings, videos, photos or sound files.")
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.exportPreview.emptyState")
    }

    private var emptyStage: some View {
        VStack(spacing: 10) {
            Image(systemName: "rectangle.3.group")
                .font(LuttyTheme.emptyStateGlyphFont)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text("Record a talk, or add a camera, screen or video file to start.")
                .font(LuttyTheme.bodyFont)
                .foregroundStyle(LuttyTheme.secondary)
            Button("Record a Talk") {
                record.section = .capture
                workspace.page = .record
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .accessibilityIdentifier("lutty.composite.empty.record")
            .optionTooltip("Record a Talk", detail: "Opens Record, where you film your camera and screen together.")
            HStack(spacing: 8) {
                Button("Add Sources…", action: composite.presentAddSourcesPanel)
                    .accessibilityIdentifier("lutty.composite.empty.addSources")
                    .optionTooltip("Add Sources", detail: "Choose recordings, videos, photos or sound files.")
                Button("Split One Recording…", action: composite.presentNewFromSingleRecordingPanel)
                    .accessibilityIdentifier("lutty.composite.empty.splitRecording")
                    .optionTooltip(
                        "Split One Recording",
                        detail: "For a video that shows the screen and the camera together. Lutty finds each part so you can lay them out again."
                    )
            }
            .buttonStyle(LuttyButtonStyle())
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.empty")
    }

    // MARK: - Fallback Stage Drag & Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isExportPreview else { return false }
        let matching = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !matching.isEmpty else { return false }
        let comp = composite
        Task { @MainActor in
            var urls: [URL] = []
            for provider in matching {
                if let url = await Self.loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else { return }
            comp.addSourceFilesWithSmartRoles(urls, fitStarterLayout: comp.project.sources.isEmpty)
        }
        return true
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let direct = item as? URL {
                    url = direct
                } else {
                    url = nil
                }
                continuation.resume(returning: (url?.isFileURL == true) ? url : nil)
            }
        }
    }
}

// MARK: - Direct Focus Region Drawing Overlay (UX-249)

/// Preview-only Focus Region drawing overlay mounted above `CompositeCanvasView` while `composite.isEditingFocusRegion`
/// is active. Shows the UXP-4 mode bar (`"Focus Region: Scene N · Screen — [Presets ▾] [Apply] [Cancel] (Esc)"`),
/// live enlargement / 1.5× softness readout, and draggable 8-point handles aspect-locked to the slot by default
/// (holding `⇧` toggles free aspect). Never renders into exports.
private struct CompositeFocusRegionOverlay: View {
    @ObservedObject var composite: CompositeWorkspace
    let canvasSize: CGSize

    @StateObject private var drag = DragState()

    @MainActor private final class DragState: ObservableObject {
        @Published var startRect: CompositeRect?
        @Published var activeHandle: CompositeResizeHandle?
        @Published var isMoving = false
    }

    var body: some View {
        let slotNorm = composite.focusSlotNormalizedFrame
        let slotRect = CGRect(
            x: CGFloat(slotNorm.x) * canvasSize.width,
            y: CGFloat(slotNorm.y) * canvasSize.height,
            width: max(1, CGFloat(slotNorm.width) * canvasSize.width),
            height: max(1, CGFloat(slotNorm.height) * canvasSize.height)
        )
        let draft = composite.focusRegionDraft
        let focusRect = CGRect(
            x: slotRect.minX + CGFloat(draft.x) * slotRect.width,
            y: slotRect.minY + CGFloat(draft.y) * slotRect.height,
            width: max(12, CGFloat(draft.width) * slotRect.width),
            height: max(12, CGFloat(draft.height) * slotRect.height)
        )

        ZStack(alignment: .topLeading) {
            // Dim scrim outside the focus rectangle within the slot bounds
            Path { path in
                path.addRect(slotRect)
                path.addRect(focusRect)
            }
            .fill(Color.black.opacity(0.45), style: FillStyle(eoFill: true))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        guard slotRect.width > 1, slotRect.height > 1 else { return }
                        let startX = Double((value.startLocation.x - slotRect.minX) / slotRect.width)
                        let startY = Double((value.startLocation.y - slotRect.minY) / slotRect.height)
                        let curX = Double((value.location.x - slotRect.minX) / slotRect.width)
                        let curY = Double((value.location.y - slotRect.minY) / slotRect.height)
                        let freeAspect = NSEvent.modifierFlags.contains(.shift)
                        var w = max(0.08, abs(curX - startX))
                        var h = max(0.08, abs(curY - startY))
                        if !freeAspect {
                            let side = max(w, h)
                            w = side
                            h = side
                        }
                        let x = curX >= startX ? startX : (startX - w)
                        let y = curY >= startY ? startY : (startY - h)
                        composite.focusRegionDraft = clampRect(CompositeRect(x: x, y: y, width: w, height: h))
                    }
            )

            // Draggable interior move box + outline
            ZStack(alignment: .bottomLeading) {
                Rectangle()
                    .fill(Color.clear)
                    .contentShape(Rectangle())
                Rectangle()
                    .strokeBorder(composite.focusRegionIsSoft ? LuttyTheme.warning : LuttyTheme.accent, lineWidth: 2)
                LuttyStatusPill(
                    composite.focusRegionEnlargementReadout,
                    tint: composite.focusRegionIsSoft ? LuttyTheme.warning : LuttyTheme.primary,
                    style: .capsule
                )
                .background(Color.black.opacity(0.65), in: Capsule())
                .padding(6)
                .allowsHitTesting(false)
            }
            .frame(width: focusRect.width, height: focusRect.height)
            .offset(x: focusRect.minX, y: focusRect.minY)
            .gesture(
                DragGesture(minimumDistance: 2)
                    .onChanged { value in
                        if !drag.isMoving {
                            drag.isMoving = true
                            drag.startRect = composite.focusRegionDraft
                        }
                        guard let start = drag.startRect, slotRect.width > 1, slotRect.height > 1 else { return }
                        let dx = Double(value.translation.width / slotRect.width)
                        let dy = Double(value.translation.height / slotRect.height)
                        let nextX = min(max(0, start.x + dx), max(0, 1.0 - start.width))
                        let nextY = min(max(0, start.y + dy), max(0, 1.0 - start.height))
                        composite.focusRegionDraft = CompositeRect(x: nextX, y: nextY, width: start.width, height: start.height)
                    }
                    .onEnded { _ in
                        drag.isMoving = false
                        drag.startRect = nil
                    }
            )

            // 8-point resize handles (aspect-locked by default, ⇧ toggles free)
            LuttyResizeHandles(
                rect: focusRect,
                tint: LuttyTheme.accent,
                onDragChanged: { handle, value in
                    if drag.activeHandle != handle {
                        drag.activeHandle = handle
                        drag.startRect = composite.focusRegionDraft
                    }
                    guard let start = drag.startRect, slotRect.width > 1, slotRect.height > 1 else { return }
                    let dx = Double(value.translation.width / slotRect.width)
                    let dy = Double(value.translation.height / slotRect.height)
                    let lockAspect = !NSEvent.modifierFlags.contains(.shift)
                    let resized = CompositeLayoutGeometry.resize(
                        frame: start,
                        handle: handle,
                        deltaX: dx,
                        deltaY: dy,
                        canvasSize: slotRect.size,
                        lockAspect: lockAspect,
                        symmetricAroundCenter: NSEvent.modifierFlags.contains(.option)
                    )
                    composite.focusRegionDraft = clampRect(resized)
                },
                onDragEnded: { _, _ in
                    drag.activeHandle = nil
                    drag.startRect = nil
                },
                onDragCancelled: {
                    guard drag.activeHandle != nil else { return }
                    drag.activeHandle = nil
                    drag.startRect = nil
                },
                sizeText: composite.focusRegionEnlargementReadout,
                onNudge: { handle, right, down in
                    composite.focusRegionDraft = clampRect(CompositeLayoutGeometry.resize(
                        frame: composite.focusRegionDraft,
                        handle: handle,
                        deltaX: Double(right) * 0.005,
                        deltaY: Double(down) * 0.005,
                        canvasSize: slotRect.size,
                        lockAspect: true
                    ))
                }
            )

            // Shared UXP-4 Mode Bar + Presets menu
            HStack(spacing: 6) {
                CanvasModeBar(model: modeBarModel)
                Menu {
                    ForEach(CompositeFocusRegionPreset.allCases) { preset in
                        Button(preset.rawValue) {
                            composite.applyFocusRegionPresetToDraft(preset)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("Presets")
                        Image(systemName: "chevron.down")
                            .font(LuttyTheme.miniGlyphFont)
                    }
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 30)
                    .background(.black.opacity(0.75), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 1) }
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .accessibilityIdentifier("lutty.composite.focusRegion.presets")
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
        }
        .frame(width: canvasSize.width, height: canvasSize.height)
        .onExitCommand {
            composite.cancelFocusRegionEditing()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.focusRegion.overlay")
    }

    private var modeBarModel: CanvasModeBarModel {
        CanvasModeBarModel(
            kind: .pickFocus,
            title: "Focus Region",
            target: "Scene \(composite.selectedSceneIndexNumber) · Screen",
            state: composite.focusRegionEnlargementReadout,
            isDirty: true,
            systemImage: "viewfinder",
            cancelAction: .init("Cancel", hint: "Discard this focus region and keep the scene unchanged.") {
                composite.cancelFocusRegionEditing()
            },
            doneAction: .init("Apply", systemImage: "checkmark", hint: "Apply this focus region to the selected scene.") {
                composite.applyFocusRegionDraft()
            },
            keyHint: "Esc",
            onEscape: { composite.cancelFocusRegionEditing() }
        )
    }

    private func clampRect(_ r: CompositeRect) -> CompositeRect {
        let w = min(1.0, max(0.08, r.width))
        let h = min(1.0, max(0.08, r.height))
        let x = min(max(0.0, r.x), 1.0 - w)
        let y = min(max(0.0, r.y), 1.0 - h)
        return CompositeRect(x: x, y: y, width: w, height: h)
    }
}

/// Says why the preview is black where Hide Participants covers a part nobody has checked. It is a view over the preview,
/// so no export or saved picture has it. Apart from the stage, because it follows the playhead.
private struct CompositeUncheckedNotice: View {
    let workspace: Workspace
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        if composite.project.hideIgnoredRegions, !composite.privacyIssues.isEmpty, let plan = composite.plan,
           let issue = CompositeRegions.issueCoveringPicture(
               of: plan,
               atMasterSeconds: composite.currentTime,
               issues: composite.privacyIssues,
               baseDirectory: composite.baseDirectory
           ) {
            LuttyBanner(
                message: "Covered until you check this part",
                systemImage: "eye.slash",
                actionTitle: "Check",
                action: { workspace.showPrivacyIssue(issue) },
                dismissal: .whileTrue("Clears when you choose what to show or keep covered.")
            )
            .frame(maxWidth: 380)
            .padding(10)
            .accessibilityIdentifier("lutty.composite.uncheckedNotice")
        }
    }
}
