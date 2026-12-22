import AppKit
import LuttyCore
import os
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

                CompositeRegionsKeyMonitorView(
                    isEnabled: composite.isEditingRegions,
                    onKeyEvent: handleKeyEvent
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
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
                    Label("Set as Presenter", systemImage: region.isPresenter ? "star.fill" : "star")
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

    // MARK: - Keyboard Handling

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Backspace / Forward Delete removes selected region
        if (event.keyCode == 51 || event.keyCode == 117), mods.isEmpty,
           let selectedID = composite.selectedRegionID {
            composite.removeDraftRegion(id: selectedID)
            return true
        }

        // Escape deselects region first, then cancels editing
        if event.keyCode == 53, mods.isEmpty {
            if composite.selectedRegionID != nil {
                composite.selectedRegionID = nil
            } else {
                composite.cancelRegionEditing()
            }
            return true
        }

        // Arrow / ⇧+Arrow nudges selected region by 1 px / 10 px
        guard let selectedID = composite.selectedRegionID,
              let region = composite.activeDraftStretch?.regions.first(where: { $0.id == selectedID }),
              mods.isEmpty || mods == [.shift],
              !ShortcutRouter.focusOwns(event) else { // A resize handle with focus moves by itself.
            return false
        }
        let pixels = mods.contains(.shift) ? 10.0 : 1.0
        let stepX = pixels / max(1.0, Double(composite.regionDraftNaturalSize.width))
        let stepY = pixels / max(1.0, Double(composite.regionDraftNaturalSize.height))
        var moved = region.rect
        switch event.keyCode {
        case 123: moved.x -= stepX
        case 124: moved.x += stepX
        case 125: moved.y += stepY
        case 126: moved.y -= stepY
        default: return false
        }
        composite.updateDraftRegion(id: selectedID, rect: CompositeWorkspace.clampedDraftRect(moved))
        return true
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

// MARK: - Scoped Keyboard Monitor (Strict First-Responder Hygiene)

/// Local key monitor active only while `CompositeRegionsCanvasOverlay` is mounted.
/// Strictly yields to `NSTextView`, `NSTextField`, and every `NSControl` so sliders, popups, buttons,
/// and text fields are never hijacked.
private struct CompositeRegionsKeyMonitorView: NSViewRepresentable {
    let isEnabled: Bool
    let onKeyEvent: @MainActor (NSEvent) -> Bool

    @MainActor
    final class Coordinator {
        private final class MonitorBox: @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock()
            private var monitor: Any?

            var hasMonitor: Bool {
                lock.lock()
                defer { lock.unlock() }
                return monitor != nil
            }

            func set(_ token: Any?) {
                lock.lock()
                let previous = monitor
                monitor = token
                lock.unlock()
                if let previous {
                    Self.removeToken(previous)
                }
            }

            func remove() {
                set(nil)
            }

            private static func removeToken(_ token: Any) {
                if Thread.isMainThread {
                    NSEvent.removeMonitor(token)
                } else {
                    let sendable = UncheckedMonitorToken(token: token)
                    DispatchQueue.main.async { NSEvent.removeMonitor(sendable.token) }
                }
            }
        }

        private struct UncheckedMonitorToken: @unchecked Sendable {
            let token: Any
        }

        private let box = MonitorBox()
        var isEnabled = false
        var onKeyEvent: (@MainActor (NSEvent) -> Bool)?

        func install() {
            guard !box.hasMonitor else { return }
            let token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.isEnabled, !CameraDesk.coversWindow, let handler = self.onKeyEvent else { return false }
                    guard let window = event.window,
                          window === NSApp.mainWindow,
                          window.isKeyWindow,
                          !(window is NSPanel),
                          !window.isSheet,
                          window.attachedSheet == nil,
                          NSApp.modalWindow == nil,
                          !LuttySettings.shared.isRecordingShortcut else {
                        return false
                    }
                    if let textView = window.firstResponder as? NSTextView,
                       textView.isEditable || textView.isFieldEditor || textView.hasMarkedText() {
                        return false
                    }
                    if window.firstResponder is NSTextField || window.firstResponder is NSControl {
                        return false
                    }
                    return handler(event)
                }
                return handled ? nil : event
            }
            box.set(token)
        }

        func remove() {
            box.remove()
        }

        deinit {
            box.remove()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onKeyEvent = onKeyEvent
        if isEnabled {
            context.coordinator.install()
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onKeyEvent = onKeyEvent
        if isEnabled {
            context.coordinator.install()
        } else {
            context.coordinator.remove()
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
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
            primaryActionRow

            if composite.isDetectingRegions {
                detectionProgressRow
            }

            if let error = composite.regionDetectionError {
                LuttyBanner(severity: .warning, message: error,
                            dismissal: .dismiss { composite.dismissRegionDetectionError() })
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
                    "Hide Others",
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

            HStack(spacing: 6) {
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
                                    Text("Presenter")
                                        .font(LuttyTheme.captionFont.weight(.medium))
                                }
                                .foregroundStyle(isPresenter ? LuttyTheme.warning : LuttyTheme.secondary)
                            }
                            .buttonStyle(.plain)
                            .optionTooltip("Presenter", detail: "Mark this camera region as the main Presenter.")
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
        let ignores = composite.project.ignoreRegions

        return VStack(alignment: .leading, spacing: 6) {
            LuttyGroupLabel("Active Regions", detail: "\(regionalSources.count + ignores.count)")

            ForEach(regionalSources) { source in
                committedSourceRow(source)
            }
            ForEach(ignores) { ignore in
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
            isPresenter: source.region?.isPresenter == true,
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

    // MARK: - Hide Others (Privacy)

    private var hideOthersSection: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            if composite.privacySuggestionActive {
                LuttyBanner(
                    severity: .warning,
                    title: "Other participants or labels remain visible",
                    message: "Ignored regions overlap an active source in this layout. Turn on Hide Others to blur or cover them.",
                    systemImage: "eye.slash.circle.fill",
                    actionTitle: "Turn On Hide Others",
                    action: { composite.setHideIgnoredRegions(true) },
                    dismissal: .whileTrue("Clears when Hide Others is on or nothing overlaps.")
                )
            }

            Toggle("Hide Others", isOn: Binding(
                get: { composite.project.hideIgnoredRegions },
                set: { composite.setHideIgnoredRegions($0) }
            ))
            .optionTooltip(
                "Hide Others",
                detail: "Blur or cover regions marked Ignore whenever they remain visible in a layout."
            )

            LuttyPicker(
                "Mode",
                selection: Binding(
                    get: { composite.currentIgnoreStyle },
                    set: { composite.setIgnoreRegionsStyle($0) }
                ),
                choices: [
                    LuttyChoice(CompositeIgnoreRegion.Style.blur, "Blur"),
                    LuttyChoice(CompositeIgnoreRegion.Style.cover, "Cover"),
                ]
            )
            .optionTooltip("Mode", detail: "Blur softens these parts. Cover hides them completely.")
            .disabled(!composite.project.hideIgnoredRegions && composite.project.ignoreRegions.isEmpty)
        }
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
