import AppKit
import LuttyCore
import SwiftUI
import LuttyComposite

// MARK: - Interactive Regions Canvas Overlay (Plan 81)

/// Interactive single-recording region editor mounted over the `CompositeStage` viewer while
/// `composite.isEditingRegions == true`.
///
/// Displays the source frame at the active stretch's midpoint or playhead with colored labeled
/// rectangles for every detected or hand-drawn region (`Screen`, `Camera`, `Content`, `Ignore`),
/// pixel-size badges, Presenter star badges, drag-to-move, 8-point corner/edge resize handles,
/// drag-on-empty-canvas to draw a new custom region, stretch switcher pills, and keyboard delete/nudge
/// with strict `NSControl` / `NSTextField` / `NSTextView` responder hygiene.
struct CompositeRegionsCanvasOverlay: View {
    @ObservedObject var composite: CompositeWorkspace

    @MainActor
    private final class InteractionState: ObservableObject {
        @Published var draggingRegionID: String?
        @Published var dragStartRect: CompositeRect?
        @Published var resizingHandle: CompositeResizeHandle?
        @Published var drawingStart: CGPoint?
        @Published var drawingCurrent: CGPoint?

        func resetAll() {
            draggingRegionID = nil
            dragStartRect = nil
            resizingHandle = nil
            drawingStart = nil
            drawingCurrent = nil
        }

        func resetDragAndResize() {
            draggingRegionID = nil
            dragStartRect = nil
            resizingHandle = nil
        }

        func resetDrawing() {
            drawingStart = nil
            drawingCurrent = nil
        }
    }

    @StateObject private var interaction = InteractionState()
    @GestureState private var isMovingRegion = false
    @GestureState private var isDrawingRegion = false

    var body: some View {
        VStack(spacing: 0) {
            topBar

            ZStack {
                Color.black.opacity(0.92)

                GeometryReader { geo in
                    let frameAspect = max(0.1, composite.regionDraftNaturalSize.width / max(1, composite.regionDraftNaturalSize.height))
                    let rawFit = CGSize.aspectFit(aspectRatio: frameAspect, in: geo.size)
                    let fitted = CGSize(width: max(1, rawFit.width), height: max(1, rawFit.height))

                    ZStack(alignment: .topLeading) {
                        frameBackdrop(size: fitted)
                        drawOnEmptyCanvasLayer(canvasSize: fitted)

                        if let stretch = composite.activeDraftStretch {
                            ForEach(stretch.regions) { region in
                                regionOverlayBox(region: region, canvasSize: fitted)
                            }
                            if let selectedID = composite.selectedRegionID,
                               let selected = stretch.regions.first(where: { $0.id == selectedID }) {
                                resizeHandlesOverlay(for: selected, canvasSize: fitted)
                            }
                        }

                        if let draftDrawRect = activeDrawingPixelRect(in: fitted) {
                            Rectangle()
                                .fill(LuttyTheme.accent.opacity(0.18))
                                .overlay {
                                    Rectangle()
                                        .stroke(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                                }
                                .frame(width: draftDrawRect.width, height: draftDrawRect.height)
                                .offset(x: draftDrawRect.minX, y: draftDrawRect.minY)
                                .allowsHitTesting(false)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                }
                .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            LuttyDivider()
            bottomActionBar
        }
        .background(LuttyTheme.canvas)
        .onChange(of: isMovingRegion) { _, active in
            if !active && interaction.resizingHandle == nil {
                interaction.resetDragAndResize()
            }
        }
        .onChange(of: isDrawingRegion) { _, active in
            if !active {
                interaction.resetDrawing()
            }
        }
        .onChange(of: composite.selectedStretchIndex) { _, _ in
            interaction.resetAll()
        }
        .onChange(of: composite.isEditingRegions) { _, editing in
            if !editing {
                interaction.resetAll()
            }
        }
        .onDisappear {
            interaction.resetAll()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.regions.overlay")
    }

    // MARK: - Top Bar & Stretch Switcher

    private var topBar: some View {
        PreviewTopStripBar {
            HStack(spacing: 6) {
                Image(systemName: "viewfinder.rectangular")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
                Text("Regions")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize()
                if let url = composite.regionDraftRecordingURL {
                    Text(url.lastPathComponent)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(-1)
                }
                if composite.regionDraftNaturalSize.width > 0 && composite.regionDraftNaturalSize.height > 0 {
                    Text("\(Int(composite.regionDraftNaturalSize.width.rounded()))×\(Int(composite.regionDraftNaturalSize.height.rounded()))")
                        .font(LuttyTheme.microFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize()
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
            }

            if composite.regionDraftStretches.count > 1 {
                PreviewTopStripDivider()
                stretchSwitcher
            }
            if composite.activeDraftStretch?.isUnsure == true {
                LuttyStatusPill("Covered until set", tint: LuttyTheme.warning)
                    .optionTooltip("Covered Section", detail: "Lutty is unsure here. It stays covered until you set its regions or pick This Is Me.")
            }
        } trailing: {
            if composite.isDetectingRegions {
                HStack(spacing: 6) {
                    ProgressView(value: composite.regionDetectionProgress)
                        .frame(width: 72)
                    Text("Detecting… \(Int((composite.regionDetectionProgress * 100).rounded()))%")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize()
                    PreviewTopStripButton("Stop", isDestructive: true) {
                        composite.cancelRegionDetection()
                    }
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder
    private var stretchSwitcher: some View {
        let stretches = composite.regionDraftStretches
        if stretches.count > 3 {
            stretchSwitcherMenu(stretches: stretches)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
                    ForEach(Array(stretches.enumerated()), id: \.element.id) { idx, stretch in
                        let selected = idx == composite.selectedStretchIndex
                        PreviewTopStripButton(
                            "Stretch \(idx + 1) (\(LuttyTimeFormat.clock(stretch.startSeconds, rounding: .toNearestOrAwayFromZero))–\(LuttyTimeFormat.clock(stretch.endSeconds, rounding: .toNearestOrAwayFromZero)))",
                            isSelected: selected
                        ) {
                            composite.selectRegionStretch(index: idx)
                        }
                        .fixedSize()
                    }
                }
                stretchSwitcherMenu(stretches: stretches)
            }
        }
    }

    private func stretchSwitcherMenu(stretches: [CompositeRegionStretch]) -> some View {
        let activeIndex = min(max(0, composite.selectedStretchIndex), stretches.count - 1)
        let active = stretches[activeIndex]
        let activeTitle = "Stretch \(activeIndex + 1) (\(LuttyTimeFormat.clock(active.startSeconds, rounding: .toNearestOrAwayFromZero))–\(LuttyTimeFormat.clock(active.endSeconds, rounding: .toNearestOrAwayFromZero)))"
        return Menu {
            ForEach(Array(stretches.enumerated()), id: \.element.id) { idx, stretch in
                let label = "Stretch \(idx + 1) (\(LuttyTimeFormat.clock(stretch.startSeconds, rounding: .toNearestOrAwayFromZero))–\(LuttyTimeFormat.clock(stretch.endSeconds, rounding: .toNearestOrAwayFromZero)))"
                Button {
                    composite.selectRegionStretch(index: idx)
                } label: {
                    if idx == composite.selectedStretchIndex {
                        Label(label, systemImage: "checkmark")
                    } else {
                        Text(label)
                    }
                }
            }
        } label: {
            PreviewTopStripMenuLabel(title: activeTitle, systemImage: nil)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Region Stretch")
        .accessibilityValue(activeTitle)
    }

    // MARK: - Frame Backdrop & Draw Gesture

    @ViewBuilder
    private func frameBackdrop(size: CGSize) -> some View {
        ZStack {
            Rectangle().fill(Color.black)
            if let frameImage = composite.regionDraftFrameImage {
                Image(nsImage: frameImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: size.width, height: size.height)
                    .clipped()
            } else {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(composite.isDetectingRegions ? "Analysing recording frames…" : "Loading preview frame…")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .overlay {
            Rectangle().strokeBorder(LuttyTheme.divider, lineWidth: 1)
        }
        .allowsHitTesting(false)
    }

    private func drawOnEmptyCanvasLayer(canvasSize: CGSize) -> some View {
        Color.clear
            .frame(width: canvasSize.width, height: canvasSize.height)
            .contentShape(Rectangle())
            .onTapGesture {
                composite.selectedRegionID = nil
            }
            .gesture(
                DragGesture(minimumDistance: 6, coordinateSpace: .local)
                    .updating($isDrawingRegion) { _, state, _ in
                        state = true
                    }
                    .onChanged { value in
                        guard interaction.draggingRegionID == nil, interaction.resizingHandle == nil else { return }
                        if interaction.drawingStart == nil {
                            interaction.drawingStart = value.startLocation
                        }
                        interaction.drawingCurrent = value.location
                    }
                    .onEnded { value in
                        defer {
                            interaction.resetDrawing()
                        }
                        guard let start = interaction.drawingStart,
                              canvasSize.width > 1, canvasSize.height > 1 else { return }
                        let end = value.location
                        let minX = max(0, min(canvasSize.width, min(start.x, end.x)))
                        let maxX = max(0, min(canvasSize.width, max(start.x, end.x)))
                        let minY = max(0, min(canvasSize.height, min(start.y, end.y)))
                        let maxY = max(0, min(canvasSize.height, max(start.y, end.y)))
                        let w = (maxX - minX) / canvasSize.width
                        let h = (maxY - minY) / canvasSize.height
                        guard w >= 0.025, h >= 0.025 else { return }

                        let hasScreen = composite.activeDraftStretch?.regions.contains(where: { $0.role == .screen }) == true
                        let role: CompositeRegionRole = hasScreen ? .camera : .screen
                        let rect = CompositeRect(
                            x: Double(minX / canvasSize.width),
                            y: Double(minY / canvasSize.height),
                            width: Double(w),
                            height: Double(h)
                        )
                        composite.addDraftRegion(rect: rect, role: role)
                    }
            )
    }

    private func activeDrawingPixelRect(in canvasSize: CGSize) -> CGRect? {
        guard let start = interaction.drawingStart, let current = interaction.drawingCurrent else { return nil }
        let minX = max(0, min(canvasSize.width, min(start.x, current.x)))
        let maxX = max(0, min(canvasSize.width, max(start.x, current.x)))
        let minY = max(0, min(canvasSize.height, min(start.y, current.y)))
        let maxY = max(0, min(canvasSize.height, max(start.y, current.y)))
        let w = maxX - minX
        let h = maxY - minY
        guard w >= 2, h >= 2 else { return nil }
        return CGRect(x: minX, y: minY, width: w, height: h)
    }

    // MARK: - Region Rectangle & 8-Point Resize Handles

    private func regionOverlayBox(region: CompositeDetectedRegion, canvasSize: CGSize) -> some View {
        let isSelected = composite.selectedRegionID == region.id
        let color = Self.roleColor(region.role)
        let pixelRect = CGRect(
            x: CGFloat(region.rect.x) * canvasSize.width,
            y: CGFloat(region.rect.y) * canvasSize.height,
            width: max(12, CGFloat(region.rect.width) * canvasSize.width),
            height: max(12, CGFloat(region.rect.height) * canvasSize.height)
        )
        let pxSize = region.pixelSize.width > 0
            ? region.pixelSize
            : CompositeWorkspace.pixelSize(for: region.rect, frameSize: composite.regionDraftNaturalSize)
        let title = region.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? region.label!
            : CompositeWorkspace.regionRoleTitle(region.role)

        return ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(color.opacity(region.role == .ignore ? 0.24 : (isSelected ? 0.18 : 0.10)))
                .overlay {
                    Rectangle()
                        .stroke(
                            color,
                            style: StrokeStyle(
                                lineWidth: isSelected ? 2.5 : 1.5,
                                dash: region.role == .ignore ? [6, 4] : []
                            )
                        )
                }
                .contentShape(Rectangle())

            // Label + Presenter star + pixel-size badge
            HStack(spacing: 4) {
                if region.role == .camera && region.isPresenter {
                    Image(systemName: "star.fill")
                        .font(LuttyTheme.microFont)
                        .foregroundStyle(LuttyTheme.warning)
                }
                Text(title)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .lineLimit(1)
                Text("\(pxSize.width)×\(pxSize.height) px")
                    .font(LuttyTheme.microFont.weight(.medium).monospacedDigit())
                    .opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.90), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
            .padding(4)
            .allowsHitTesting(false)

            // Quick delete button in the top-right corner when selected
            if isSelected {
                HStack {
                    Spacer(minLength: 0)
                    LuttyCloseButton(label: "Delete \(title)", detail: "Removes this region. Press ⌫ to do the same.") {
                        composite.removeDraftRegion(id: region.id)
                    }
                    .background(LuttyTheme.panel.opacity(0.9), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
            }
        }
        .frame(width: pixelRect.width, height: pixelRect.height)
        .offset(x: pixelRect.minX, y: pixelRect.minY)
        .onTapGesture {
            composite.selectedRegionID = region.id
        }
        .gesture(
            DragGesture(minimumDistance: 3)
                .updating($isMovingRegion) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    guard interaction.resizingHandle == nil else { return }
                    if interaction.draggingRegionID != region.id {
                        composite.selectedRegionID = region.id
                        interaction.draggingRegionID = region.id
                        interaction.dragStartRect = region.rect
                    }
                    guard let start = interaction.dragStartRect,
                          canvasSize.width > 1, canvasSize.height > 1 else { return }
                    let dx = Double(value.translation.width / canvasSize.width)
                    let dy = Double(value.translation.height / canvasSize.height)
                    let moved = CompositeWorkspace.clampedDraftRect(CompositeRect(
                        x: start.x + dx,
                        y: start.y + dy,
                        width: start.width,
                        height: start.height
                    ))
                    composite.updateDraftRegion(id: region.id, rect: moved)
                }
                .onEnded { _ in
                    if interaction.draggingRegionID == region.id && interaction.resizingHandle == nil {
                        interaction.resetDragAndResize()
                    }
                }
        )
        .contextMenu {
            ForEach(CompositeRegionRole.allCases, id: \.self) { role in
                Button {
                    composite.updateDraftRegion(id: region.id, role: role)
                } label: {
                    if region.role == role {
                        Label(CompositeWorkspace.regionRoleTitle(role), systemImage: "checkmark")
                    } else {
                        Text(CompositeWorkspace.regionRoleTitle(role))
                    }
                }
            }
            if region.role == .camera {
                Divider()
                Button {
                    composite.setPresenterRegion(id: region.id)
                } label: {
                    Label("This Is Me", systemImage: region.isPresenter ? "star.fill" : "star")
                }
            }
            Divider()
            Button("Delete Region", role: .destructive) {
                composite.removeDraftRegion(id: region.id)
            }
        }
    }

    private func resizeHandlesOverlay(for region: CompositeDetectedRegion, canvasSize: CGSize) -> some View {
        let pixelRect = CGRect(
            x: CGFloat(region.rect.x) * canvasSize.width,
            y: CGFloat(region.rect.y) * canvasSize.height,
            width: max(12, CGFloat(region.rect.width) * canvasSize.width),
            height: max(12, CGFloat(region.rect.height) * canvasSize.height)
        )
        let accentColor = Self.roleColor(region.role)

        return LuttyResizeHandles(
            rect: pixelRect,
            tint: accentColor,
            onDragChanged: { handle, value in
                guard interaction.draggingRegionID == nil || interaction.resizingHandle != nil else { return }
                if interaction.resizingHandle != handle || interaction.draggingRegionID != region.id {
                    interaction.draggingRegionID = region.id
                    interaction.resizingHandle = handle
                    interaction.dragStartRect = region.rect
                }
                guard let start = interaction.dragStartRect,
                      canvasSize.width > 1, canvasSize.height > 1 else { return }
                let dx = Double(value.translation.width / canvasSize.width)
                let dy = Double(value.translation.height / canvasSize.height)
                let resized = Self.resizedRect(start: start, handle: handle, dx: dx, dy: dy)
                composite.updateDraftRegion(id: region.id, rect: resized)
            },
            onDragEnded: { _, _ in
                if interaction.draggingRegionID == region.id {
                    interaction.resetDragAndResize()
                }
            },
            onDragCancelled: { interaction.resetDragAndResize() },
            sizeText: "\(Int((region.rect.width * 100).rounded()))% wide, \(Int((region.rect.height * 100).rounded()))% high",
            onNudge: { handle, right, down in
                // The region as it is now: a held key sends steps faster than this view redraws.
                guard let current = composite.activeDraftStretch?.regions.first(where: { $0.id == region.id }) else { return }
                composite.updateDraftRegion(id: region.id, rect: Self.resizedRect(
                    start: current.rect,
                    handle: handle,
                    dx: Double(right) / max(1, Double(composite.regionDraftNaturalSize.width)),
                    dy: Double(down) / max(1, Double(composite.regionDraftNaturalSize.height))
                ))
            }
        )
    }

    // MARK: - Bottom Action Bar

    private var bottomActionBar: some View {
        HStack(spacing: 8) {
            Button {
                composite.redetectRegions()
            } label: {
                Label("Detect Again", systemImage: "arrow.clockwise")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(composite.isDetectingRegions)
            .optionTooltip("Detect Again", detail: "Looks for the screen and camera again. It replaces the regions shown now.")

            LuttyTitleMenu(
                "Add Region",
                systemImage: "plus.rectangle.on.rectangle",
                detail: "Add a Screen, Camera, Content, or Ignore region box."
            ) {
                Button("Screen Region") {
                    composite.addDraftRegion(rect: CompositeRect(x: 0.04, y: 0.06, width: 0.68, height: 0.80), role: .screen)
                }
                Button("Camera Region") {
                    composite.addDraftRegion(rect: CompositeRect(x: 0.74, y: 0.12, width: 0.22, height: 0.28), role: .camera)
                }
                Button("Content Region") {
                    composite.addDraftRegion(rect: CompositeRect(x: 0.10, y: 0.10, width: 0.50, height: 0.60), role: .content)
                }
                Button("Ignore Region") {
                    composite.addDraftRegion(rect: CompositeRect(x: 0.74, y: 0.44, width: 0.22, height: 0.28), role: .ignore)
                }
            }

            CompositeAddSectionButton(composite: composite)

            if let selectedID = composite.selectedRegionID {
                LuttyIconButton(
                    title: "Delete Selected Region",
                    systemImage: "trash",
                    detail: "Delete the selected region (⌫).",
                    role: .destructive
                ) {
                    composite.removeDraftRegion(id: selectedID)
                }
            }

            if let error = composite.regionDetectionError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .optionTooltip("Region Detection", detail: error)
                LuttyCloseButton(label: "Dismiss", detail: "Hide this notice.") { composite.dismissRegionDetectionError() }
            } else {
                Text("Drag on empty frame to draw · Drag handles to resize · ⌫ to delete")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 0)

            Button("Cancel") {
                composite.cancelRegionEditing()
            }
            .buttonStyle(LuttyButtonStyle())
            .optionTooltip("Cancel", detail: "Goes back without using these regions.")

            Button {
                composite.commitRegionEdits()
            } label: {
                Label("Use These Regions", systemImage: "checkmark")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(composite.isDetectingRegions)
            .accessibilityIdentifier("lutty.composite.regions.apply")
            .optionTooltip("Use These Regions", detail: "Makes a separate source from each region, so layouts can move them around.")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(LuttyTheme.inspector)
    }

    // MARK: - Pure Geometry & Colors

    @MainActor
    static func roleColor(_ role: CompositeRegionRole) -> Color {
        switch role {
        case .screen: LuttyTheme.accent
        case .camera: LuttyTheme.success
        case .content: LuttyTheme.railAccent(for: .looks)
        case .ignore: LuttyTheme.warning
        }
    }

    private static func resizedRect(
        start: CompositeRect,
        handle: CompositeResizeHandle,
        dx: Double,
        dy: Double,
        minSize: Double = 0.02
    ) -> CompositeRect {
        var left = start.x
        var right = start.x + start.width
        var top = start.y
        var bottom = start.y + start.height

        switch handle {
        case .topLeft:
            left = min(right - minSize, max(0, start.x + dx))
            top = min(bottom - minSize, max(0, start.y + dy))
        case .top:
            top = min(bottom - minSize, max(0, start.y + dy))
        case .topRight:
            right = max(left + minSize, min(1, start.x + start.width + dx))
            top = min(bottom - minSize, max(0, start.y + dy))
        case .right:
            right = max(left + minSize, min(1, start.x + start.width + dx))
        case .bottomRight:
            right = max(left + minSize, min(1, start.x + start.width + dx))
            bottom = max(top + minSize, min(1, start.y + start.height + dy))
        case .bottom:
            bottom = max(top + minSize, min(1, start.y + start.height + dy))
        case .bottomLeft:
            left = min(right - minSize, max(0, start.x + dx))
            bottom = max(top + minSize, min(1, start.y + start.height + dy))
        case .left:
            left = min(right - minSize, max(0, start.x + dx))
        }

        return CompositeRect(
            x: left,
            y: top,
            width: max(minSize, right - left),
            height: max(minSize, bottom - top)
        )
    }
}

// MARK: - Inspector Section Content (`record.composite.regions`)

/// Inspector content mounted inside `LuttyDisclosure("Regions", id: "record.composite.regions", ...)`
/// in `CompositePanel.swift` (Plan 81 / Plan 100 A4-08).
struct CompositeRegionsSectionContent: View {
    @ObservedObject var composite: CompositeWorkspace

    var body: some View {
        let hasRegions = composite.isEditingRegions || composite.hasSingleRecordingRegions
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if !composite.isEditingRegions && !composite.isDetectingRegions {
                CompositeCoverPanel(composite: composite)
            }
            primaryActionRow

            if composite.isDetectingRegions {
                detectionProgressRow
            }

            if let error = composite.regionDetectionError {
                LuttyBanner(severity: .warning, message: error,
                            dismissal: .dismiss { composite.dismissRegionDetectionError() })
            }

            if composite.project.hideIgnoredRegions || !composite.privacyIssues.isEmpty {
                privacyCheckSection
            }

            if hasRegions {
                if composite.isEditingRegions {
                    stretchAndApplyToControls
                    draftRegionList
                } else {
                    committedRegionList
                }

                LuttyDisclosure(
                    "Quick Layouts",
                    id: "record.composite.regions.presets",
                    level: .group
                ) {
                    cleanupPresetsSection
                }

                if !composite.resolutionWarnings.isEmpty {
                    LuttyDisclosure(
                        "Resolution Warnings",
                        id: "record.composite.regions.warnings",
                        detail: "\(composite.resolutionWarnings.count)",
                        level: .group
                    ) {
                        resolutionWarningsBanner
                    }
                }

                LuttyDisclosure(
                    "Hide Participants",
                    id: "record.composite.regions.hideOthers",
                    detail: composite.project.hideIgnoredRegions ? "On" : "Off",
                    level: .group
                ) {
                    hideOthersSection
                }
            } else {
                LuttyRowNote("For a Zoom, Teams or Meet recording, or any video with the screen and camera together. Lutty splits it into Screen and Camera.")
            }
        }
    }

    // MARK: - Top Buttons & Detection Progress

    private var primaryActionRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            LuttyIconButton(
                title: "Split One Recording…",
                systemImage: "viewfinder.rectangular",
                detail: "Choose a video that shows the screen and the camera together. Lutty finds each part so you can lay them out again.",
                showsTitle: true
            ) {
                composite.presentNewFromSingleRecordingPanel()
            }
            .accessibilityIdentifier("lutty.composite.regions.newFromRecording")

            // Wraps, because the three buttons don't fit one row of a narrow inspector.
            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                if composite.isEditingRegions {
                    LuttyIconButton(
                        title: "Detect Regions",
                        systemImage: "arrow.clockwise",
                        detail: "Run region detection again on the current recording.",
                        showsTitle: true
                    ) {
                        composite.redetectRegions()
                    }
                    .disabled(composite.isDetectingRegions)

                    LuttyIconButton(
                        title: "Use Regions",
                        systemImage: "checkmark",
                        detail: "Apply the proposed regions as synced virtual sources.",
                        prominent: true,
                        showsTitle: true
                    ) {
                        composite.commitRegionEdits()
                    }
                    .disabled(composite.isDetectingRegions)
                } else if composite.hasSingleRecordingRegions || composite.primarySingleRecordingURL != nil {
                    LuttyIconButton(
                        title: "Edit Regions",
                        systemImage: "slider.horizontal.below.rectangle",
                        detail: "Adjust region boxes, roles, presenter, and stretches on the recording frame.",
                        showsTitle: true
                    ) {
                        composite.beginEditingExistingRegions()
                    }

                    LuttyIconButton(
                        title: "Detect Regions",
                        systemImage: "arrow.clockwise",
                        detail: "Analyse the recording again to propose Screen, Camera, and Ignore regions.",
                        showsTitle: true
                    ) {
                        composite.redetectRegions()
                    }
                    .disabled(composite.isDetectingRegions)

                    CompositeAddSectionButton(composite: composite)
                }
            }
        }
    }

    private var detectionProgressRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            ProgressView(value: composite.regionDetectionProgress)
            HStack {
                Text("Detecting regions… \(Int((composite.regionDetectionProgress * 100).rounded()))%")
                    .font(LuttyTheme.secondaryFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                Button("Cancel") {
                    composite.cancelRegionDetection()
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Cancel", detail: "Stops looking. You can still draw regions yourself.")
            }
        }
    }

    // MARK: - Clean-up Presets & Low-Resolution Warnings

    private var cleanupPresetsSection: some View {
        let disabled = composite.project.sources.isEmpty && !composite.isEditingRegions

        return LargeIconMenu(columns: 2, spacing: 6) {
            ForEach(CompositeCleanupPreset.allCases) { preset in
                LargeIconButton(
                    title: preset.displayName,
                    systemImage: Self.presetSymbol(preset),
                    size: .compact
                ) {
                    composite.applyCleanupPreset(preset)
                }
                .disabled(disabled)
                .optionTooltip(preset.displayName, detail: preset.summary)
            }
        }
    }

    private var resolutionWarningsBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(composite.resolutionWarnings) { warning in
                LuttyBanner(
                    severity: .warning,
                    title: "Low-Resolution Enlargement (> 1.5×)",
                    message: warning.message,
                    dismissal: .whileTrue("Clears when the region is large enough.")
                )
            }
        }
    }

    // MARK: - Stretch & Apply To

    private var stretchAndApplyToControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if composite.regionDraftStretches.count > 1 {
                let choices: [LuttyChoice<Int>] = composite.regionDraftStretches.enumerated().map { idx, stretch in
                    LuttyChoice(
                        idx,
                        "Stretch \(idx + 1) (\(LuttyTimeFormat.clock(stretch.startSeconds, rounding: .toNearestOrAwayFromZero))–\(LuttyTimeFormat.clock(stretch.endSeconds, rounding: .toNearestOrAwayFromZero)))"
                    )
                }
                LuttyPicker("Stretch", selection: Binding(
                    get: { composite.selectedStretchIndex },
                    set: { composite.selectRegionStretch(index: $0) }
                ), choices: choices)
                .optionTooltip("Stretch", detail: "The picture was arranged differently in each stretch, so each has its own regions.")
            }

            LuttyPicker(
                "Apply to",
                selection: $composite.regionApplyScope,
                choices: CompositeRegionApplyScope.allCases.map { LuttyChoice($0, $0.rawValue) }
            )
            .optionTooltip(
                "Apply To",
                detail: "Choose whether region edits apply only to the current layout stretch or across the whole recording."
            )
        }
    }

    // MARK: - Draft Region List (While Editing)

    private var draftRegionList: some View {
        let stretch = composite.activeDraftStretch
        let regions = stretch?.regions ?? []
        let rangeText = stretch.map {
            "\(LuttyTimeFormat.clock($0.startSeconds, rounding: .toNearestOrAwayFromZero))–\(LuttyTimeFormat.clock($0.endSeconds, rounding: .toNearestOrAwayFromZero))"
        } ?? "0:00–0:00"

        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Regions (\(regions.count))")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 0)
                Button {
                    let hasScreen = regions.contains(where: { $0.role == .screen })
                    composite.addDraftRegion(
                        rect: hasScreen
                            ? CompositeRect(x: 0.74, y: 0.14, width: 0.22, height: 0.28)
                            : CompositeRect(x: 0.04, y: 0.06, width: 0.68, height: 0.80),
                        role: hasScreen ? .camera : .screen
                    )
                } label: {
                    Label("Add", systemImage: "plus")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
                .buttonStyle(LuttyButtonStyle())
                .optionTooltip("Add Region", detail: "Adds a box you can move and resize on the recording.")
            }

            if regions.isEmpty {
                Text("No regions yet. Drag on the recording frame or click Add to draw one.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(regions) { region in
                    draftRegionRow(region, rangeText: rangeText)
                }
            }
        }
    }

    private func regionCardRow(
        title: String,
        role: CompositeRegionRole,
        isSelected: Bool,
        px: (width: Int, height: Int)?,
        lowResScale: Double?,
        lowResHelp: String?,
        rangeText: String,
        showPresenter: Bool,
        isPresenter: Bool,
        onSelect: @escaping () -> Void,
        onChangeRole: @escaping (CompositeRegionRole) -> Void,
        onSetPresenter: (() -> Void)?,
        onDelete: @escaping () -> Void
    ) -> some View {
        let color = CompositeRegionsCanvasOverlay.roleColor(role)
        return LuttyListRow(isSelected: isSelected, horizontalPadding: 8, verticalPadding: 6) {
            VStack(alignment: .leading, spacing: 6) {
                Button(action: onSelect) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(color)
                            .frame(width: 8, height: 8)
                        Text(title)
                            .font(LuttyTheme.secondaryFont.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 0)
                        if let px {
                            Text("\(px.width)×\(px.height) px")
                                .font(LuttyTheme.captionFont.monospacedDigit())
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        if let scale = lowResScale {
                            LuttyStatusPill(String(format: "%.1f×", scale), tint: LuttyTheme.warning)
                                .optionTooltip("May Look Soft", detail: lowResHelp ?? "This region is shown more than 1.5 times larger than it was recorded.")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isSelected {
                    HStack(spacing: 6) {
                        LuttyTitleMenu(
                            CompositeWorkspace.regionRoleTitle(role),
                            detail: "Change the role assigned to this region."
                        ) {
                            ForEach(CompositeRegionRole.allCases, id: \.self) { candidate in
                                Button {
                                    onChangeRole(candidate)
                                } label: {
                                    if role == candidate {
                                        Label(CompositeWorkspace.regionRoleTitle(candidate), systemImage: "checkmark")
                                    } else {
                                        Text(CompositeWorkspace.regionRoleTitle(candidate))
                                    }
                                }
                            }
                        }

                        Text(rangeText)
                            .font(LuttyTheme.captionFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 0)

                        if showPresenter, let onSetPresenter {
                            Button(action: onSetPresenter) {
                                HStack(spacing: 3) {
                                    Image(systemName: isPresenter ? "star.fill" : "star")
                                        .font(LuttyTheme.captionFont)
                                    Text(isPresenter ? "Me" : "This Is Me")
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                }
                                .foregroundStyle(isPresenter ? LuttyTheme.warning : LuttyTheme.secondary)
                            }
                            .buttonStyle(.plain)
                            .optionTooltip(
                                "This Is Me",
                                detail: "Confirm this camera is you in this part. Each other part is asked about on its own."
                            )
                        }

                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.error)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete \(title)")
                        .optionTooltip("Delete Region", detail: "Remove this detected region from the draft.")
                    }
                }
            }
        }
    }

    private func draftRegionRow(_ region: CompositeDetectedRegion, rangeText: String) -> some View {
        let px = region.pixelSize.width > 0
            ? region.pixelSize
            : CompositeWorkspace.pixelSize(for: region.rect, frameSize: composite.regionDraftNaturalSize)
        let title = region.label?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? region.label!
            : CompositeWorkspace.regionRoleTitle(region.role)

        return regionCardRow(
            title: title,
            role: region.role,
            isSelected: composite.selectedRegionID == region.id,
            px: (px.width, px.height),
            lowResScale: composite.draftResolutionScale(for: region),
            lowResHelp: "Region is small for the output canvas and enlarges > 1.5×.",
            rangeText: rangeText,
            showPresenter: region.role == .camera,
            isPresenter: region.isPresenter,
            onSelect: { composite.selectedRegionID = region.id },
            onChangeRole: { composite.updateDraftRegion(id: region.id, role: $0) },
            onSetPresenter: { composite.setPresenterRegion(id: region.id) },
            onDelete: { composite.removeDraftRegion(id: region.id) }
        )
    }

    // MARK: - Committed Region List (When Not Editing Canvas)

    private var committedRegionList: some View {
        let regionalSources = composite.project.sources.filter { $0.region != nil }
        let visibleIgnores = composite.project.ignoreRegions

        return VStack(alignment: .leading, spacing: 6) {
            LuttyGroupLabel("Active Regions", detail: "\(regionalSources.count + visibleIgnores.count)")

            ForEach(regionalSources) { source in
                committedSourceRow(source)
            }
            ForEach(visibleIgnores) { ignore in
                committedIgnoreRow(ignore)
            }
        }
    }

    private func committedSourceRow(_ source: CompositeSource) -> some View {
        let regionRole: CompositeRegionRole = switch source.role {
        case .screen: .screen
        case .camera: .camera
        default: .content
        }
        let px = composite.pixelSize(for: source)
        let warning = composite.resolutionWarning(for: source.id)
        let rangeText = Self.regionTimeRangeText(
            start: source.region?.startSeconds,
            end: source.region?.endSeconds,
            fallbackDuration: source.durationSeconds ?? composite.duration
        )

        return regionCardRow(
            title: CompositeWorkspace.displayLabel(for: source),
            role: regionRole,
            isSelected: composite.selectedSource?.id == source.id,
            px: px.map { ($0.width, $0.height) },
            lowResScale: warning?.scaleFactor,
            lowResHelp: warning?.message,
            rangeText: rangeText,
            showPresenter: source.role == .camera,
            isPresenter: CompositeRegions.isConfirmedPresenter(source, in: composite.project, baseDirectory: composite.baseDirectory),
            onSelect: { composite.selectedSourceID = source.id },
            onChangeRole: { composite.setCommittedRegionRole(sourceID: source.id, role: $0) },
            onSetPresenter: { composite.setCommittedPresenter(sourceID: source.id) },
            onDelete: { composite.removeSource(id: source.id) }
        )
    }

    private func committedIgnoreRow(_ ignore: CompositeIgnoreRegion) -> some View {
        let rangeText = Self.regionTimeRangeText(
            start: ignore.startSeconds,
            end: ignore.endSeconds,
            fallbackDuration: composite.duration
        )
        return LuttyListRow(isSelected: false, horizontalPadding: 8, verticalPadding: 6) {
            HStack(spacing: 6) {
                Circle().fill(LuttyTheme.warning).frame(width: 8, height: 8)
                Text(ignore.label ?? "Ignore")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                LuttyStatusPill("Ignore", tint: LuttyTheme.warning)
                Text(rangeText)
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                Button(role: .destructive) {
                    composite.removeCommittedIgnoreRegion(id: ignore.id)
                } label: {
                    Image(systemName: "trash")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.error)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete \(ignore.label ?? "Ignore")")
                .optionTooltip("Remove Ignored Region", detail: "Stop ignoring this region in the recording.")
            }
        }
    }

    // MARK: - Privacy Check & Hide Participants

    private var privacyCheckSection: some View {
        CompositePrivacyCheckSection(
            composite: composite,
            showTurnOnHideOthers: true,
            accessibilityID: "lutty.composite.regions.privacyCheck"
        )
        .id(CompositePrivacyCheckSection.scrollID)
    }

    private var hideOthersSection: some View {
        Toggle("Hide Participants", isOn: Binding(
            get: { composite.project.hideIgnoredRegions },
            set: { composite.setHideIgnoredRegions($0) }
        ))
        .optionTooltip(
            "Hide Participants",
            detail: "Covers areas outside the screen and camera regions you approve. Review the result before sharing."
        )
    }

    private static func presetSymbol(_ preset: CompositeCleanupPreset) -> String {
        switch preset {
        case .tidy: "sparkles"
        case .presenter: "person.crop.rectangle"
        case .screenOnly: "display"
        case .talkingHead: "person.fill"
        }
    }

    private static func regionTimeRangeText(start: Double?, end: Double?, fallbackDuration: Double) -> String {
        if start == nil && end == nil {
            return "Whole clip"
        }
        let s = max(0, start ?? 0)
        let e = max(s, end ?? fallbackDuration)
        return "\(LuttyTimeFormat.clock(s, rounding: .toNearestOrAwayFromZero))–\(LuttyTimeFormat.clock(e, rounding: .toNearestOrAwayFromZero))"
    }
}

// MARK: - Shared Privacy Check Section, Issue Row & Add Section Action

/// Shared Privacy Check list used in both `CompositeRegionsEditor` and `CompositeExportView`.
struct CompositePrivacyCheckSection: View {
    /// Marks the list in Regions, for `Workspace.revealPrivacyCheck()`.
    static let scrollID = "lutty.composite.regions.privacyCheck.scroll"

    @ObservedObject var composite: CompositeWorkspace
    var showTurnOnHideOthers: Bool = true
    var accessibilityID: String
    var onBeforeJump: (() -> Void)? = nil

    var body: some View {
        let issues = composite.privacyIssues
        let isEditing = composite.isEditingRegions
        let hasReviewable = issues.contains { $0.kind == .needsReview || $0.kind == .uncheckedRange }
        VStack(alignment: .leading, spacing: 6) {
            if let note = composite.project.privacyReviewNote {
                LuttyBanner(severity: .warning, message: note,
                            dismissal: .whileTrue("Shown while Hide Participants is on."))
            }
            if !issues.isEmpty {
                HStack(spacing: 6) {
                    LuttyGroupLabel("Privacy Check", detail: "\(issues.count)")
                    Spacer(minLength: 0)
                    if !isEditing {
                        if showTurnOnHideOthers,
                           !composite.project.hideIgnoredRegions,
                           issues.contains(where: { $0.kind == .visibleRegion }) {
                            Button("Turn On Hide Participants") {
                                composite.setHideIgnoredRegions(true)
                            }
                            .buttonStyle(LuttyButtonStyle())
                            .optionTooltip("Turn On Hide Participants", detail: "Covers areas outside the screen and camera regions you approve. Review the result before sharing.")
                        } else if hasReviewable {
                            Button("Keep All Covered") {
                                composite.keepAllPrivacyIssuesCovered()
                            }
                            .buttonStyle(LuttyButtonStyle())
                            .accessibilityIdentifier("lutty.composite.regions.keepAllCovered")
                            .optionTooltip("Keep All Covered", detail: "Keeps every unchecked part covered. Never shows anything new.")
                        }
                    }
                }
            }

            if isEditing {
                Text("Finish editing regions to check privacy.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            } else {
                ForEach(issues) { issue in
                    CompositePrivacyIssueRow(
                        issue: issue,
                        onGoTo: {
                            onBeforeJump?()
                            composite.goToPrivacyIssue(issue)
                        },
                        onKeepCovered: (issue.kind == .needsReview || issue.kind == .uncheckedRange) ? {
                            composite.reviewPrivacyIssue(issue, action: .keepCovered)
                        } : nil,
                        onShowScreen: (issue.kind == .needsReview && issue.canShowScreen) ? {
                            composite.reviewPrivacyIssue(issue, action: .showScreen)
                        } : nil,
                        onConfirmCamera: (issue.kind == .needsReview && !issue.cameraOptions.isEmpty) ? { camID, showingScreen in
                            composite.confirmPrivacyIssueCamera(sourceID: camID, issue: issue, showingScreen: showingScreen)
                        } : nil,
                        onLookAgain: (issue.kind == .uncheckedRange || issue.kind == .missingRegions) ? {
                            onBeforeJump?()
                            composite.lookAgainForPrivacyIssue(issue)
                        } : nil
                    )
                }
            }
        }
        .accessibilityIdentifier(accessibilityID)
    }
}

/// Compact row showing one `CompositePrivacyIssue` with its time range, plain summary, Go To button,
/// and explicit checking actions (`Keep Covered`, `Show Screen`, `Show Screen and Me`, `This Is Me`, or `Look Again` / `Find Regions`).
struct CompositePrivacyIssueRow: View {
    let issue: CompositePrivacyIssue
    let onGoTo: () -> Void
    var onKeepCovered: (() -> Void)? = nil
    var onShowScreen: (() -> Void)? = nil
    var onConfirmCamera: ((_ sourceID: String, _ showingScreen: Bool) -> Void)? = nil
    var onLookAgain: (() -> Void)? = nil

    private var rangeText: String? {
        if issue.kind == .missingRegions && issue.endSeconds == nil {
            return nil
        }
        let start = LuttyTimeFormat.clock(max(0, issue.startSeconds), rounding: .toNearestOrAwayFromZero)
        if let end = issue.endSeconds, end > issue.startSeconds + 0.5 {
            return "\(start)–\(LuttyTimeFormat.clock(end, rounding: .toNearestOrAwayFromZero))"
        }
        return start
    }

    private var hasActions: Bool {
        onKeepCovered != nil
            || onShowScreen != nil
            || (onConfirmCamera != nil && !issue.cameraOptions.isEmpty)
            || onLookAgain != nil
    }

    var body: some View {
        LuttyListRow(isSelected: false, horizontalPadding: 8, verticalPadding: 6) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 6) {
                    Image(systemName: issue.kind == .visibleRegion ? "eye.slash" : "exclamationmark.triangle")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        if let rangeText {
                            Text(rangeText)
                                .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                                .foregroundStyle(LuttyTheme.primary)
                        }
                        Text(issue.message)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 4)

                    if issue.kind != .missingRegions {
                        Button("Go to", action: onGoTo)
                            .buttonStyle(LuttyButtonStyle())
                            .optionTooltip("Go to \(rangeText ?? "section")", detail: "Moves the playhead here so you can check it.")
                    }
                }

                if hasActions {
                    LuttyFlowLayout(spacing: 6, rowSpacing: 4) {
                        if let onKeepCovered {
                            Button("Keep Covered", action: onKeepCovered)
                                .buttonStyle(LuttyButtonStyle())
                                .optionTooltip("Keep Covered", detail: "Keeps this part covered and marks it checked.")
                        }
                        if let onShowScreen, issue.canShowScreen {
                            Button("Show Screen", action: onShowScreen)
                                .buttonStyle(LuttyButtonStyle())
                                .optionTooltip("Show Screen", detail: "Shows the screen rectangle here and keeps everything else covered.")
                        }
                        if let onConfirmCamera, !issue.cameraOptions.isEmpty {
                            ForEach(issue.cameraOptions) { cam in
                                let suffix = issue.cameraOptions.count == 1 ? "" : " (\(cam.label))"
                                if issue.canShowScreen {
                                    Button("Show Screen and Me\(suffix)") {
                                        onConfirmCamera(cam.id, true)
                                    }
                                    .buttonStyle(LuttyButtonStyle())
                                    .optionTooltip("Show Screen and Me", detail: "Shows the screen and \(cam.label) here and keeps everything else covered.")
                                }
                                Button("This Is Me\(suffix)") {
                                    onConfirmCamera(cam.id, false)
                                }
                                .buttonStyle(LuttyButtonStyle())
                                .optionTooltip("This Is Me", detail: "Shows only \(cam.label) here, and keeps the screen covered.")
                            }
                        }
                        if let onLookAgain {
                            let title = issue.kind == .missingRegions ? "Find Regions" : "Look Again"
                            Button(title, action: onLookAgain)
                                .buttonStyle(LuttyButtonStyle())
                                .optionTooltip(title, detail: "Scans this recording again to find its regions.")
                        }
                    }
                }
            }
        }
    }
}

/// Button + popover that adds a missed section at the playhead with a start and an end.
/// Starts fully covered until its regions are set.
struct CompositeAddSectionButton: View {
    @ObservedObject var composite: CompositeWorkspace
    @StateObject private var isPresented = ValueBox(false)
    @StateObject private var startText = ValueBox("0:00")
    @StateObject private var endText = ValueBox("0:10")
    @StateObject private var errorText = ValueBox<String?>(nil)

    private var recordingDuration: Double {
        if let primaryPath = composite.primarySingleRecordingURL?.standardizedFileURL.path,
           let nativeDur = composite.effectiveSourceDurationSeconds[primaryPath],
           nativeDur.isFinite, nativeDur > 0 {
            return nativeDur
        }
        if composite.regionDraftDuration > 0 {
            return composite.regionDraftDuration
        }
        return composite.duration
    }

    var body: some View {
        Button {
            seedFromPlayhead()
            isPresented.value = true
        } label: {
            Label("Add Section", systemImage: "plus")
                .font(LuttyTheme.secondaryFont.weight(.medium))
        }
        .buttonStyle(LuttyButtonStyle())
        .disabled(composite.isDetectingRegions)
        .optionTooltip(
            "Add Section",
            detail: "Adds a missed section at the playhead. It starts covered until you set its regions."
        )
        .accessibilityIdentifier("lutty.composite.regions.addSection")
        .popover(isPresented: $isPresented.value, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Add Missed Section")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)

                Text("Starts covered until you set its regions.")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Start")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        TextField("0:00", text: $startText.value)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 84)
                            .accessibilityLabel("Section start time")
                            .optionTooltip("Start Time", detail: "Where the new covered section starts, such as 4:45 or 285.")
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("End")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                        TextField("0:10", text: $endText.value)
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 84)
                            .accessibilityLabel("Section end time")
                            .optionTooltip("End Time", detail: "Where the new covered section ends, such as 5:45 or 345.")
                    }
                }

                if let err = errorText.value {
                    Text(err)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Spacer(minLength: 0)
                    Button("Cancel") {
                        isPresented.value = false
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .optionTooltip("Cancel", detail: "Close without adding a section.")

                    Button("Add") {
                        submit()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .optionTooltip("Add Section", detail: "Create this covered section.")
                }
            }
            .padding(12)
            .frame(width: 224)
            .background(LuttyTheme.panel)
        }
    }

    private func seedFromPlayhead() {
        let total = max(1.0, recordingDuration)
        let playhead = composite.nativeSecondsForSingleRecording(atMasterSeconds: composite.currentTime)
        let start = min(max(0, playhead), max(0, total - 0.5))
        let end = min(total, max(start + 1.0, start + 10.0))
        startText.value = Self.formatTime(start)
        endText.value = Self.formatTime(end)
        errorText.value = nil
    }

    private func submit() {
        guard let s = Self.parseTime(startText.value), s >= 0 else {
            errorText.value = "Enter a valid start time."
            return
        }
        guard let e = Self.parseTime(endText.value), e > s + 0.05 else {
            errorText.value = "End must be after start."
            return
        }
        errorText.value = nil
        isPresented.value = false
        composite.addMissedRegionSection(startSeconds: s, endSeconds: e)
    }

    private static func formatTime(_ seconds: Double) -> String {
        LuttyTimeFormat.clock(max(0, seconds), rounding: .toNearestOrAwayFromZero)
    }

    private static func parseTime(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let direct = Double(trimmed), direct.isFinite {
            return direct
        }
        let parts = trimmed.split(separator: ":").map(String.init)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        let nums = parts.compactMap(Double.init)
        guard nums.count == parts.count, nums.allSatisfy(\.isFinite) else { return nil }
        if nums.count == 2 {
            return nums[0] * 60.0 + nums[1]
        }
        return nums[0] * 3600.0 + nums[1] * 60.0 + nums[2]
    }
}
