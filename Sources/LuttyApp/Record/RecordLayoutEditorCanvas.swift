import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Compact Floating / Top Studio Toolbar

/// Compact Studio bar mounted above the Capture or Composite canvas: quick Add Text / Add Image,
/// magnetic Snap & Safe-Margin toggles, preset picker, Lock/Unlock, Undo/Redo, and optional Pause Preview.
struct RecordLayoutStudioToolbar: View {
    let studio: RecordLayoutStudioAdapter
    var previewPaused: Bool? = nil
    var onTogglePreviewPaused: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 6) {
            Button {
                studio.onAddTextPart()
            } label: {
                Label("Text", systemImage: "text.badge.plus")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(!studio.isEditable)
            .help("Add a styled text overlay layer to the canvas.")

            Button {
                studio.presentAddImagePanel()
            } label: {
                Label("Image", systemImage: "photo.badge.plus")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(!studio.isEditable)
            .help("Import a PNG/WebP/SVG image overlay onto the canvas.")

            Divider().frame(height: 16)

            Button {
                studio.onSetSnapEnabled(!studio.snapEnabled)
            } label: {
                Label("Snap", systemImage: "magnet")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle(prominent: studio.snapEnabled))
            .help("Toggle magnetic alignment snap guides (hold ⌘ while dragging to bypass).")

            Button {
                studio.onSetShowSafeMargins(!studio.showSafeMargins)
            } label: {
                Label("Safe", systemImage: "viewfinder")
                    .font(.system(size: 11, weight: .medium))
            }
            .buttonStyle(LuttyButtonStyle(prominent: studio.showSafeMargins))
            .help("Show 16 px / 32 px safe-margin guides.")

            Menu {
                Section("Built-in Templates") {
                    ForEach(CompositeLayout.builtIn, id: \.id) { preset in
                        Button {
                            studio.onSwitchPresetLayout(preset.id)
                        } label: {
                            if studio.layout.id == preset.id {
                                Label("\(preset.number). \(preset.name)", systemImage: "checkmark")
                            } else {
                                Text("\(preset.number). \(preset.name)")
                            }
                        }
                    }
                }
                if !studio.userLayouts.isEmpty {
                    Section("Saved Layouts") {
                        ForEach(studio.userLayouts, id: \.id) { saved in
                            Button {
                                studio.onSelectNamedLayout(saved)
                            } label: {
                                if studio.layout.id == saved.id {
                                    Label(saved.name, systemImage: "checkmark")
                                } else {
                                    Text(saved.name)
                                }
                            }
                        }
                    }
                }
                Divider()
                if let applyAll = studio.onApplyLayoutToAllScenes {
                    Button("Apply Layout to All Scenes", action: applyAll)
                }
                Button("Reset Layout to Template", action: studio.onResetLayout)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.3.group")
                        .font(.system(size: 11))
                    Text(studio.layout.name)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 5) }
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(.plain)
            .disabled(!studio.isEditable)
            .help("Switch layout template or reset customizations.")

            if let selectedID = studio.selectedPartID {
                Divider().frame(height: 16)
                Text(studio.partName(for: selectedID))
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)

                Button {
                    studio.toggleLock(selectedID)
                } label: {
                    Image(systemName: studio.isLocked(selectedID) ? "lock.fill" : "lock.open")
                        .font(.system(size: 11))
                }
                .buttonStyle(LuttyButtonStyle(prominent: studio.isLocked(selectedID)))
                .disabled(!studio.isEditable)
                .help(studio.isLocked(selectedID) ? "Unlock selected layer" : "Lock selected layer")
            }

            Spacer(minLength: 0)

            Button(action: studio.onUndo) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: 11))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(!studio.canUndo || !studio.isEditable)
            .help(studio.undoTitle ?? "Undo Layout Change")

            Button(action: studio.onRedo) {
                Image(systemName: "arrow.uturn.forward")
                    .font(.system(size: 11))
            }
            .buttonStyle(LuttyButtonStyle())
            .disabled(!studio.canRedo || !studio.isEditable)
            .help(studio.redoTitle ?? "Redo Layout Change")

            if let paused = previewPaused, let toggle = onTogglePreviewPaused {
                Divider().frame(height: 16)
                Button(action: toggle) {
                    Label(paused ? "Resume Preview" : "Pause Preview",
                          systemImage: paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(LuttyButtonStyle(prominent: paused))
                .help(paused ? "Resume live camera, microphone, and screen preview."
                             : "Pause live preview monitors without changing your sources.")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(LuttyTheme.inspector.opacity(0.95), in: RoundedRectangle(cornerRadius: 7))
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(LuttyTheme.divider) }
    }
}

// MARK: - Interactive Direct-Manipulation Layout Studio Canvas

/// Direct-manipulation Studio overlay mounted on the Capture / Composite canvas (Plan 89 Stage 2).
///
/// Supports click-selection, drag with magnetic snap guides (`⌘` bypasses), 8-point resize handles
/// (`⇧` locks aspect ratio, `⌥` scales symmetrically around center, double-clicking a corner handle
/// tweaks corner radius), keyboard navigation (`Tab`/`⇧Tab`, `Arrow`/`⇧+Arrow`, `⌫`, `⌘D`),
/// image drag-and-drop, and a complete 7-group right-click Studio context menu.
struct RecordLayoutEditorCanvas: View {
    let studio: RecordLayoutStudioAdapter
    let canvasSize: CGSize
    var allowKeyboardCapture: Bool = true
    var suppressTabKey: Bool = false

    @MainActor
    final class InteractionState: ObservableObject {
        @Published var draggingPartID: String?
        @Published var dragStartFrame: CompositeRect?
        @Published var resizingHandle: CompositeResizeHandle?
        @Published var activeSnapGuides: [CompositeSnapGuide] = []
        @Published var isDropTargeted = false
        @Published var hoveredDropSlotID: String?
        @Published var cornerPopoverPartID: String?
    }

    @StateObject private var interaction = InteractionState()

    var body: some View {
        let activeSlots = studio.layout.slots(
            for: Double(studio.logicalCanvasSize.width),
            canvasHeight: Double(studio.logicalCanvasSize.height)
        )
        let layers = buildRenderOrder(slots: activeSlots, customParts: studio.layout.customParts ?? [])

        ZStack(alignment: .topLeading) {
            // Safe-margin reference overlay (16 px / 32 px on logical canvas)
            if studio.showSafeMargins {
                safeMarginOverlay
                    .allowsHitTesting(false)
            }

            // Interactive hit layers in exact Z-order (front-most wins clicks and right-clicks)
            ForEach(layers) { layer in
                if !layer.isHidden {
                    interactiveLayerBox(layer, allLayers: layers)
                }
            }

            // Active magnetic snap guides while dragging or resizing
            if !interaction.activeSnapGuides.isEmpty {
                snapGuidesOverlay
                    .allowsHitTesting(false)
            }

            // 8-point resize handles on the currently selected unlocked layer
            if studio.isEditable,
               let selectedID = studio.selectedPartID,
               let selectedLayer = layers.first(where: { $0.id == selectedID && !$0.isHidden }),
               !selectedLayer.isLocked {
                resizeHandlesOverlay(for: selectedLayer, allLayers: layers)
            }

            // Drop target highlight: slot-specific ring & badge when hovering a slot, or canvas outline otherwise
            if interaction.isDropTargeted {
                if let hoveredID = interaction.hoveredDropSlotID,
                   let hoveredLayer = layers.first(where: { $0.id == hoveredID && !$0.isHidden }) {
                    ZStack(alignment: .topLeading) {
                        RecordSlotShape(shape: hoveredLayer.shape)
                            .fill(LuttyTheme.accent.opacity(0.14))
                        RecordSlotShape(shape: hoveredLayer.shape)
                            .strokeBorder(LuttyTheme.accent, lineWidth: 2.5)
                        Text("Drop into \(hoveredLayer.name)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(LuttyTheme.accent.opacity(0.94), in: Capsule())
                            .offset(x: 6, y: 6)
                    }
                    .frame(width: max(1, hoveredLayer.rect.width), height: max(1, hoveredLayer.rect.height))
                    .offset(x: hoveredLayer.rect.minX, y: hoveredLayer.rect.minY)
                    .allowsHitTesting(false)
                } else {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(LuttyTheme.accent.opacity(0.08))
                        .allowsHitTesting(false)
                }
            }

            // Scoped keyboard monitor (Tab/⇧Tab, Arrow/⇧+Arrow, Delete, ⌘D, ⌘Z/⇧⌘Z)
            if allowKeyboardCapture && studio.isEditable {
                RecordStudioKeyMonitorView(
                    isEnabled: true,
                    suppressTabKey: suppressTabKey,
                    hasSelectedPart: studio.selectedPartID != nil,
                    onKeyEvent: handleKeyEvent
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }
        .frame(width: max(1, canvasSize.width), height: max(1, canvasSize.height))
        .onDrop(
            of: [.fileURL],
            delegate: RecordCanvasSlotDropDelegate(
                studio: studio,
                canvasSize: canvasSize,
                slots: activeSlots,
                layers: layers,
                interaction: interaction
            )
        )
    }

    // MARK: - Layer Model

    struct CanvasLayer: Identifiable {
        let id: String
        let name: String
        let frame: CompositeRect
        let rect: CGRect
        let shape: CompositeSlotShape
        let zOrder: Int
        let kindRank: Int
        let arrayIndex: Int
        let isCustomPart: Bool
        let isLocked: Bool
        let isHidden: Bool
        let role: CompositeSlotRole?
    }

    private func buildRenderOrder(
        slots: [CompositeSlot],
        customParts: [CompositeOverlayPart]
    ) -> [CanvasLayer] {
        var items: [CanvasLayer] = []
        items.reserveCapacity(slots.count + customParts.count)

        for (idx, slot) in slots.enumerated() {
            let rect = CompositeLayout.resolveRect(
                slot.frame,
                shape: slot.shape,
                canvasWidth: Double(canvasSize.width),
                canvasHeight: Double(canvasSize.height),
                origin: .topLeft,
                snapToPixels: false
            )
            items.append(CanvasLayer(
                id: slot.id,
                name: studio.partName(for: slot.id),
                frame: slot.frame,
                rect: rect,
                shape: slot.shape,
                zOrder: slot.zOrder,
                kindRank: 0,
                arrayIndex: idx,
                isCustomPart: false,
                isLocked: slot.isLocked,
                isHidden: slot.isHidden,
                role: slot.role
            ))
        }

        for (idx, part) in customParts.enumerated() {
            let rect = CompositeLayout.resolveRect(
                part.frame,
                shape: part.shape,
                canvasWidth: Double(canvasSize.width),
                canvasHeight: Double(canvasSize.height),
                origin: .topLeft,
                snapToPixels: false
            )
            items.append(CanvasLayer(
                id: part.id,
                name: part.name,
                frame: part.frame,
                rect: rect,
                shape: part.shape,
                zOrder: part.zOrder,
                kindRank: 1,
                arrayIndex: idx,
                isCustomPart: true,
                isLocked: part.isLocked,
                isHidden: part.isHidden,
                role: nil
            ))
        }

        items.sort { lhs, rhs in
            if lhs.zOrder != rhs.zOrder { return lhs.zOrder < rhs.zOrder }
            if lhs.kindRank != rhs.kindRank { return lhs.kindRank < rhs.kindRank }
            return lhs.arrayIndex < rhs.arrayIndex
        }
        return items
    }

    // MARK: - Interactive Layer Box + Drag + Context Menu

    private func interactiveLayerBox(_ layer: CanvasLayer, allLayers: [CanvasLayer]) -> some View {
        let isSelected = studio.selectedPartID == layer.id
        let siblingFrames = allLayers
            .filter { $0.id != layer.id && !$0.isHidden }
            .map(\.frame)

        return ZStack(alignment: .topLeading) {
            RecordSlotShape(shape: layer.shape)
                .fill(Color.clear)
                .contentShape(RecordSlotShape(shape: layer.shape))

            if isSelected {
                RecordSlotShape(shape: layer.shape)
                    .stroke(
                        layer.isLocked ? Color.gray.opacity(0.85) : LuttyTheme.accent,
                        style: StrokeStyle(lineWidth: 2, dash: layer.isLocked ? [5, 4] : [])
                    )
                    .allowsHitTesting(false)

                HStack(spacing: 4) {
                    if layer.isLocked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 9))
                    }
                    Text(layer.name)
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (layer.isLocked ? Color.gray : LuttyTheme.accent).opacity(0.92),
                    in: RoundedRectangle(cornerRadius: 4)
                )
                .offset(x: 4, y: 4)
                .allowsHitTesting(false)
            }
        }
        .frame(width: max(1, layer.rect.width), height: max(1, layer.rect.height))
        .offset(x: layer.rect.minX, y: layer.rect.minY)
        .onTapGesture {
            guard studio.isEditable else { return }
            studio.onSelectPart(layer.id)
        }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { value in
                    guard studio.isEditable, !layer.isLocked else { return }
                    if interaction.draggingPartID != layer.id {
                        studio.onSelectPart(layer.id)
                        interaction.draggingPartID = layer.id
                        interaction.dragStartFrame = layer.frame
                    }
                    guard let startFrame = interaction.dragStartFrame,
                          canvasSize.width > 0, canvasSize.height > 0 else { return }
                    let dx = Double(value.translation.width / canvasSize.width)
                    let dy = Double(value.translation.height / canvasSize.height)
                    let raw = CompositeLayoutGeometry.clamped(CompositeRect(
                        x: startFrame.x + dx,
                        y: startFrame.y + dy,
                        width: startFrame.width,
                        height: startFrame.height
                    ))
                    let bypassSnap = NSEvent.modifierFlags.contains(.command) || !studio.snapEnabled
                    let finalFrame: CompositeRect
                    if bypassSnap {
                        finalFrame = raw
                        interaction.activeSnapGuides = []
                    } else {
                        let snapped = CompositeLayoutGeometry.snapToFrame(
                            raw,
                            canvasSize: studio.logicalCanvasSize,
                            siblingFrames: siblingFrames
                        )
                        finalFrame = snapped.frame
                        interaction.activeSnapGuides = snapped.activeGuides
                    }
                    let updated = applyFrame(finalFrame, to: layer.id)
                    studio.onPreviewLayout(updated)
                }
                .onEnded { _ in
                    guard interaction.draggingPartID == layer.id else { return }
                    interaction.draggingPartID = nil
                    interaction.dragStartFrame = nil
                    interaction.activeSnapGuides = []
                    studio.onCommitPreviewedLayout("Move \(layer.name)")
                }
        )
        .luttyContextMenu(
            isEnabled: true,
            hitTest: { point, size in
                RecordSlotShape(shape: layer.shape)
                    .path(in: CGRect(origin: .zero, size: size))
                    .contains(point)
            },
            onOpen: {
                if studio.isEditable {
                    studio.onSelectPart(layer.id)
                }
            },
            makeMenu: {
                partNativeContextMenu(for: layer)
            }
        )
    }

    // MARK: - 8-Point Resize Handles

    private func resizeHandlesOverlay(for layer: CanvasLayer, allLayers: [CanvasLayer]) -> some View {
        let siblingFrames = allLayers
            .filter { $0.id != layer.id && !$0.isHidden }
            .map(\.frame)

        return ForEach(CompositeResizeHandle.allCases, id: \.self) { handle in
            let point = handlePoint(handle, in: layer.rect)
            ZStack {
                Color.clear.frame(width: 18, height: 18)
                Group {
                    if handle.isCorner {
                        Circle()
                            .fill(Color.white)
                            .overlay { Circle().stroke(LuttyTheme.accent, lineWidth: 1.5) }
                            .frame(width: 9, height: 9)
                    } else {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.white)
                            .overlay { RoundedRectangle(cornerRadius: 2).stroke(LuttyTheme.accent, lineWidth: 1.5) }
                            .frame(
                                width: (handle == .top || handle == .bottom) ? 12 : 7,
                                height: (handle == .left || handle == .right) ? 12 : 7
                            )
                    }
                }
            }
            .contentShape(Rectangle())
            .position(point)
            .onTapGesture(count: 2) {
                guard handle.isCorner else { return }
                interaction.cornerPopoverPartID = layer.id
            }
            .popover(isPresented: Binding(
                get: { handle == .topLeft && interaction.cornerPopoverPartID == layer.id },
                set: { if !$0 { interaction.cornerPopoverPartID = nil } }
            )) {
                cornerRadiusPopover(for: layer)
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        guard studio.isEditable, !layer.isLocked else { return }
                        if interaction.resizingHandle != handle || interaction.draggingPartID != layer.id {
                            interaction.draggingPartID = layer.id
                            interaction.resizingHandle = handle
                            if layer.shape == .circle, canvasSize.width > 0, canvasSize.height > 0 {
                                interaction.dragStartFrame = CompositeRect(
                                    x: Double(layer.rect.minX / canvasSize.width),
                                    y: Double(layer.rect.minY / canvasSize.height),
                                    width: Double(layer.rect.width / canvasSize.width),
                                    height: Double(layer.rect.height / canvasSize.height)
                                )
                            } else {
                                interaction.dragStartFrame = layer.frame
                            }
                        }
                        guard let startFrame = interaction.dragStartFrame,
                              canvasSize.width > 0, canvasSize.height > 0 else { return }
                        let dx = Double(value.translation.width / canvasSize.width)
                        let dy = Double(value.translation.height / canvasSize.height)
                        let flags = NSEvent.modifierFlags
                        let lockAspect = flags.contains(.shift) || layer.shape == .circle
                        let symmetric = flags.contains(.option)
                        let bypassSnap = flags.contains(.command) || !studio.snapEnabled

                        let resized = CompositeLayoutGeometry.resize(
                            frame: startFrame,
                            handle: handle,
                            deltaX: dx,
                            deltaY: dy,
                            canvasSize: studio.logicalCanvasSize,
                            lockAspect: lockAspect,
                            symmetricAroundCenter: symmetric
                        )

                        let finalFrame: CompositeRect
                        if bypassSnap || lockAspect || symmetric {
                            finalFrame = resized
                            interaction.activeSnapGuides = []
                        } else {
                            let snapped = CompositeLayoutGeometry.snapResize(
                                resized,
                                handle: handle,
                                canvasSize: studio.logicalCanvasSize,
                                siblingFrames: siblingFrames
                            )
                            finalFrame = snapped.frame
                            interaction.activeSnapGuides = snapped.activeGuides
                        }

                        let updated = applyFrame(finalFrame, to: layer.id)
                        studio.onPreviewLayout(updated)
                    }
                    .onEnded { _ in
                        guard interaction.draggingPartID == layer.id else { return }
                        interaction.draggingPartID = nil
                        interaction.resizingHandle = nil
                        interaction.dragStartFrame = nil
                        interaction.activeSnapGuides = []
                        studio.onCommitPreviewedLayout("Resize \(layer.name)")
                    }
            )
        }
    }

    private func cornerRadiusPopover(for layer: CanvasLayer) -> some View {
        let currentFraction: Double = switch studio.shape(of: layer.id) ?? layer.shape {
        case let .rounded(f), let .squircle(f): f
        default: 0.06
        }
        let isSquircle: Bool = {
            if case .squircle = (studio.shape(of: layer.id) ?? layer.shape) { return true }
            return false
        }()
        return VStack(alignment: .leading, spacing: 8) {
            Text("Corner Radius · \(layer.name)")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
            LuttySlider(
                title: "Radius",
                value: Binding(
                    get: { currentFraction },
                    set: { frac in
                        let next: CompositeSlotShape = isSquircle
                            ? .squircle(cornerFraction: frac)
                            : (frac <= 0.001 ? .rectangle : .rounded(cornerFraction: frac))
                        studio.setShape(next, for: layer.id, commit: false)
                    }
                ),
                range: 0.0...0.5,
                step: 0.01,
                readout: "\(Int((currentFraction * 100).rounded()))%",
                resetTo: 0.06,
                onEditingChanged: { editing in
                    if !editing {
                        studio.onCommitPreviewedLayout("Adjust Corner Radius")
                    }
                }
            )
        }
        .padding(12)
        .frame(width: 220)
    }

    private func handlePoint(_ handle: CompositeResizeHandle, in rect: CGRect) -> CGPoint {
        switch handle {
        case .topLeft: CGPoint(x: rect.minX, y: rect.minY)
        case .top: CGPoint(x: rect.midX, y: rect.minY)
        case .topRight: CGPoint(x: rect.maxX, y: rect.minY)
        case .right: CGPoint(x: rect.maxX, y: rect.midY)
        case .bottomRight: CGPoint(x: rect.maxX, y: rect.maxY)
        case .bottom: CGPoint(x: rect.midX, y: rect.maxY)
        case .bottomLeft: CGPoint(x: rect.minX, y: rect.maxY)
        case .left: CGPoint(x: rect.minX, y: rect.midY)
        }
    }

    private func applyFrame(_ frame: CompositeRect, to id: String) -> CompositeLayout {
        if studio.layout.slot(id: id, aspectClass: studio.aspectClass) != nil {
            return studio.layout.updatingSlot(id: id, aspectClass: studio.aspectClass) { $0.frame = frame }
        }
        if studio.layout.customPart(id: id) != nil {
            return studio.layout.updatingCustomPart(id: id) { $0.frame = frame }
        }
        return studio.layout
    }

    // MARK: - Snap & Safe-Margin Overlays

    private var snapGuidesOverlay: some View {
        Canvas { context, size in
            for guide in interaction.activeSnapGuides {
                var path = Path()
                switch guide.axis {
                case .vertical:
                    let x = CGFloat(guide.position) * size.width
                    path.move(to: CGPoint(x: x, y: 0))
                    path.addLine(to: CGPoint(x: x, y: size.height))
                case .horizontal:
                    let y = CGFloat(guide.position) * size.height
                    path.move(to: CGPoint(x: 0, y: y))
                    path.addLine(to: CGPoint(x: size.width, y: y))
                }
                let color: Color = switch guide.kind {
                case .canvasCenter: .cyan
                case .safeMargin: .yellow
                case .siblingEdge, .siblingCenter: .orange
                default: .cyan.opacity(0.8)
                }
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
    }

    private var safeMarginOverlay: some View {
        Canvas { context, size in
            let logicalW = max(1, studio.logicalCanvasSize.width)
            let logicalH = max(1, studio.logicalCanvasSize.height)
            for (px, opacity) in [(16.0, 0.30), (32.0, 0.50)] {
                let insetX = CGFloat(px / Double(logicalW)) * size.width
                let insetY = CGFloat(px / Double(logicalH)) * size.height
                let rect = CGRect(x: insetX, y: insetY, width: max(0, size.width - insetX * 2), height: max(0, size.height - insetY * 2))
                context.stroke(
                    Path(rect),
                    with: .color(Color.yellow.opacity(opacity)),
                    style: StrokeStyle(lineWidth: 1, dash: [5, 5])
                )
            }
        }
    }

    // MARK: - 7-Group Right-Click Studio Context Menu (Native AppKit NSMenu, IDEAS #4)

    @MainActor
    private func partNativeContextMenu(for layer: CanvasLayer) -> NSMenu {
        let id = layer.id
        let editable = studio.isEditable
        let unlocked = editable && !layer.isLocked
        let notEditableReason = editable ? nil : "Stop recording to edit the layout."
        let resizeDisabledReason: String? = !editable
            ? "Stop recording to edit the layout."
            : (layer.isLocked ? "Unlock this layer to resize or move it." : nil)

        let menu = LuttyNativeMenu.menu(title: layer.name)

        // Group 1: Quick Resize & Snap
        LuttyNativeMenu.addSubmenu(
            to: menu,
            title: "Quick Resize & Snap",
            enabled: unlocked,
            toolTip: resizeDisabledReason
        ) { submenu in
            LuttyNativeMenu.addItem(to: submenu, title: "Fill Canvas") { studio.applyQuickResize(.fillCanvas, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Fit Inside Canvas") { studio.applyQuickResize(.fitInsideCanvas(), to: id) }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Half Left") { studio.applyQuickResize(.halfLeft, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Half Right") { studio.applyQuickResize(.halfRight, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Top Half") { studio.applyQuickResize(.topHalf, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Bottom Half") { studio.applyQuickResize(.bottomHalf, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Left 1/3") { studio.applyQuickResize(.leftThird, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Right 2/3") { studio.applyQuickResize(.rightTwoThirds, to: id) }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Quarter Corner") { cornerMenu in
                LuttyNativeMenu.addItem(to: cornerMenu, title: "Top Left") { studio.applyQuickResize(.quarterCorner(.topLeft), to: id) }
                LuttyNativeMenu.addItem(to: cornerMenu, title: "Top Right") { studio.applyQuickResize(.quarterCorner(.topRight), to: id) }
                LuttyNativeMenu.addItem(to: cornerMenu, title: "Bottom Left") { studio.applyQuickResize(.quarterCorner(.bottomLeft), to: id) }
                LuttyNativeMenu.addItem(to: cornerMenu, title: "Bottom Right") { studio.applyQuickResize(.quarterCorner(.bottomRight), to: id) }
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "PiP Small") { pipMenu in
                addPiPCornerItems(to: pipMenu, size: .small, id: id)
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "PiP Medium") { pipMenu in
                addPiPCornerItems(to: pipMenu, size: .medium, id: id)
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "PiP Large") { pipMenu in
                addPiPCornerItems(to: pipMenu, size: .large, id: id)
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Centre Horizontally") { studio.applyQuickResize(.centerHorizontally, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Centre Vertically") { studio.applyQuickResize(.centerVertically, to: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Match Source Aspect") {
                let sourceSize = studio.sourceSizeForPart(id) ?? CGSize(width: 16, height: 9)
                studio.applyQuickResize(.matchSourceAspect(sourceSize: sourceSize), to: id)
            }
            if !layer.isCustomPart {
                LuttyNativeMenu.addItem(to: submenu, title: "Reset Part to Template") { studio.onResetPart(id) }
            }
        }

        // Group 2: Layer Order
        LuttyNativeMenu.addSubmenu(to: menu, title: "Layer Order", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addItem(to: submenu, title: "Bring to Front") { studio.bringToFront(id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Bring Forward") { studio.bringForward(id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Send Backward") { studio.sendBackward(id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Send to Back") { studio.sendToBack(id) }
        }

        // Group 3: Change Shape (all 6 variants + quick radii)
        let currentShape = studio.shape(of: id) ?? layer.shape
        LuttyNativeMenu.addSubmenu(to: menu, title: "Change Shape", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addItem(to: submenu, title: "Rectangle", checked: currentShape == .rectangle) {
                studio.setShape(.rectangle, for: id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Rounded (Small 4%)", checked: currentShape == .rounded(cornerFraction: 0.04)) {
                studio.setShape(.rounded(cornerFraction: 0.04), for: id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Rounded (Medium 8%)", checked: currentShape == .rounded(cornerFraction: 0.08)) {
                studio.setShape(.rounded(cornerFraction: 0.08), for: id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Rounded (Large 16%)", checked: currentShape == .rounded(cornerFraction: 0.16)) {
                studio.setShape(.rounded(cornerFraction: 0.16), for: id)
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Circle", checked: currentShape == .circle) {
                studio.setShape(.circle, for: id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Oval / Ellipse", checked: currentShape == .ellipse) {
                studio.setShape(.ellipse, for: id)
            }
            let defaultSquircle = CompositeSlotShape.squircle(cornerFraction: CompositeSlotShape.defaultSquircleCornerFraction)
            LuttyNativeMenu.addItem(to: submenu, title: "Squircle", checked: currentShape == defaultSquircle) {
                studio.setShape(defaultSquircle, for: id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Capsule / Pill", checked: currentShape == .pill) {
                studio.setShape(.pill, for: id)
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Match Source Circle (1:1)") { studio.setMatchSourceCircle(for: id) }
            LuttyNativeMenu.addItem(to: submenu, title: "Clear Shape") { studio.setShape(.rectangle, for: id) }
        }

        // Group 4: Framing & Source
        let currentFit = studio.fit(of: id)
        LuttyNativeMenu.addSubmenu(to: menu, title: "Framing & Source", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addItem(to: submenu, title: "Fill Slot (Crop)", checked: currentFit == .fill) {
                studio.setFit(.fill, for: id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Fit Whole Source", checked: currentFit == .fit) {
                studio.setFit(.fit, for: id)
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Flip Horizontal (Mirror)", checked: studio.isMirrored(id)) {
                studio.toggleMirror(id)
            }
            if let role = layer.role,
               (role == .focus || role == .secondary),
               !studio.assignableSources.isEmpty,
               let assignSource = studio.onAssignSource {
                LuttyNativeMenu.addSeparator(to: submenu)
                LuttyNativeMenu.addSubmenu(to: submenu, title: "Assign Source") { sourceMenu in
                    LuttyNativeMenu.addItem(to: sourceMenu, title: "Auto") { assignSource(role, nil) }
                    for source in studio.assignableSources {
                        LuttyNativeMenu.addItem(to: sourceMenu, title: source.label) { assignSource(role, source.id) }
                    }
                }
            }
            if layer.role == .focus, let setFocusRegion = studio.onSetFocusRegion {
                LuttyNativeMenu.addSubmenu(to: submenu, title: "Zoom to Focus Region") { regionMenu in
                    for preset in CompositeFocusRegionPreset.allCases {
                        LuttyNativeMenu.addItem(to: regionMenu, title: preset.rawValue) { setFocusRegion(preset.rect) }
                    }
                }
            }
        }

        // Group 5: Style
        LuttyNativeMenu.addSubmenu(to: menu, title: "Style", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Apply Style") { styleMenu in
                LuttyNativeMenu.addSectionHeader(to: styleMenu, title: "Built-in")
                for style in RecordPartStyle.builtIn {
                    LuttyNativeMenu.addItem(to: styleMenu, title: style.name) { studio.onApplyStyle(style, id) }
                }
                if !studio.userStyles.isEmpty {
                    LuttyNativeMenu.addSeparator(to: styleMenu)
                    LuttyNativeMenu.addSectionHeader(to: styleMenu, title: "Saved Styles")
                    for style in studio.userStyles {
                        LuttyNativeMenu.addItem(to: styleMenu, title: style.name) { studio.onApplyStyle(style, id) }
                    }
                }
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Copy Part Style") { studio.onCopyStyle(id) }
            let hasCopiedStyle = studio.copiedStyle != nil
            LuttyNativeMenu.addItem(
                to: submenu,
                title: "Paste Part Style",
                enabled: hasCopiedStyle,
                toolTip: hasCopiedStyle ? nil : "Copy a part style first."
            ) {
                studio.onPasteStyle(id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Save Selection as Style") {
                studio.onSaveStyle(id, "\(layer.name) Style")
            }
        }

        // Group 6: Visual Border & Effects
        LuttyNativeMenu.addSubmenu(to: menu, title: "Visual Border & Effects", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Visual Border Frame") { frameMenu in
                LuttyNativeMenu.addItem(to: frameMenu, title: "None", checked: studio.visualBorder(of: id) == nil) {
                    studio.setVisualBorder(nil, for: id)
                }
                LuttyNativeMenu.addSeparator(to: frameMenu)
                for item in RecordBuiltInBorders.catalog {
                    LuttyNativeMenu.addItem(
                        to: frameMenu,
                        title: item.title,
                        checked: studio.visualBorder(of: id)?.assetID == item.id
                    ) {
                        var next = studio.visualBorder(of: id) ?? VisualBorderSpec()
                        next.assetID = item.id
                        next.relativePath = nil
                        studio.setVisualBorder(next, for: id)
                    }
                }
                LuttyNativeMenu.addSeparator(to: frameMenu)
                LuttyNativeMenu.addItem(to: frameMenu, title: "Set Visual Border Image…") {
                    studio.presentVisualBorderPanel(for: id)
                }
            }
            let hasVisualBorder = studio.visualBorder(of: id) != nil
            LuttyNativeMenu.addItem(
                to: submenu,
                title: "Clear Visual Border",
                enabled: hasVisualBorder,
                toolTip: hasVisualBorder ? nil : "No visual border is applied."
            ) {
                studio.setVisualBorder(nil, for: id)
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Solid Border") { borderMenu in
                LuttyNativeMenu.addItem(to: borderMenu, title: "Off") { studio.setSolidBorder(nil, for: id) }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Hairline Dark") {
                    studio.setSolidBorder(CompositeSlotBorder(widthFraction: 0.004, colorHex: "#2A2E37"), for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Hairline White") {
                    studio.setSolidBorder(CompositeSlotBorder(widthFraction: 0.004, colorHex: "#FFFFFF66"), for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Accent Ring") {
                    studio.setSolidBorder(CompositeSlotBorder(widthFraction: 0.010, colorHex: "#38BDF8"), for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Bold White") {
                    studio.setSolidBorder(CompositeSlotBorder(widthFraction: 0.012, colorHex: "#FFFFFF"), for: id)
                }
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Soft Shadow") { shadowMenu in
                for preset in RecordStudioShadowPreset.allCases {
                    LuttyNativeMenu.addItem(to: shadowMenu, title: preset.rawValue) { studio.setShadow(preset.spec, for: id) }
                }
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Backdrop") { backdropMenu in
                for style in CompositeBackdropStyle.allCases {
                    LuttyNativeMenu.addItem(to: backdropMenu, title: style.displayName) { studio.setBackdrop(style, for: id) }
                }
            }
        }

        LuttyNativeMenu.addSeparator(to: menu)

        // Group 7: Manage
        if layer.isCustomPart {
            LuttyNativeMenu.addItem(to: menu, title: "Duplicate Part", enabled: editable, toolTip: notEditableReason) {
                studio.duplicateCustomPart(id)
            }
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: layer.isLocked ? "Unlock Position" : "Lock Position",
            enabled: editable,
            toolTip: notEditableReason
        ) {
            studio.toggleLock(id)
        }
        LuttyNativeMenu.addItem(
            to: menu,
            title: layer.isHidden ? "Show Part" : "Hide Part",
            enabled: editable,
            toolTip: notEditableReason
        ) {
            studio.toggleHidden(id)
        }
        if layer.isCustomPart {
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Delete Custom Part",
                symbol: "trash",
                enabled: unlocked,
                toolTip: resizeDisabledReason
            ) {
                studio.deleteCustomPart(id)
            }
        }
        return menu
    }

    @MainActor
    private func addPiPCornerItems(to menu: NSMenu, size: CompositePiPSize, id: String) {
        LuttyNativeMenu.addItem(to: menu, title: "Top Left") { studio.applyQuickResize(.pip(size, .topLeft), to: id) }
        LuttyNativeMenu.addItem(to: menu, title: "Top Right") { studio.applyQuickResize(.pip(size, .topRight), to: id) }
        LuttyNativeMenu.addItem(to: menu, title: "Bottom Left") { studio.applyQuickResize(.pip(size, .bottomLeft), to: id) }
        LuttyNativeMenu.addItem(to: menu, title: "Bottom Right") { studio.applyQuickResize(.pip(size, .bottomRight), to: id) }
    }

    // MARK: - Keyboard Handling

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Duplicate custom part: ⌘D
        if mods == [.command], event.keyCode == 2,
           let id = studio.selectedPartID, studio.isCustomPart(id) {
            studio.duplicateCustomPart(id)
            return true
        }

        // Tab / ⇧Tab cycles selection
        if event.keyCode == 48, !suppressTabKey, (mods.isEmpty || mods == [.shift]) {
            studio.cycleSelection(forward: !mods.contains(.shift))
            return true
        }

        // Escape clears selection
        if event.keyCode == 53, mods.isEmpty, studio.selectedPartID != nil {
            studio.onSelectPart(nil)
            return true
        }

        // Backspace / Forward Delete deletes selected unlocked custom part (core slots guarded)
        if (event.keyCode == 51 || event.keyCode == 117), mods.isEmpty,
           let id = studio.selectedPartID, studio.isCustomPart(id), !studio.isLocked(id) {
            studio.deleteCustomPart(id)
            return true
        }

        // Arrow / ⇧+Arrow nudges selected unlocked part by 1 px / 10 px on the logical canvas
        guard studio.selectedPartID != nil,
              mods.isEmpty || mods == [.shift] else {
            return false
        }
        let pixels = mods.contains(.shift) ? 10.0 : 1.0
        let stepX = pixels / max(1.0, Double(studio.logicalCanvasSize.width))
        let stepY = pixels / max(1.0, Double(studio.logicalCanvasSize.height))
        switch event.keyCode {
        case 123: // Left
            studio.nudgeSelected(dx: -stepX, dy: 0)
            return true
        case 124: // Right
            studio.nudgeSelected(dx: stepX, dy: 0)
            return true
        case 125: // Down
            studio.nudgeSelected(dx: 0, dy: stepY)
            return true
        case 126: // Up
            studio.nudgeSelected(dx: 0, dy: -stepY)
            return true
        default:
            return false
        }
    }

    // MARK: - Drag & Drop Media onto Slots & Canvas

    @MainActor
    private struct RecordCanvasSlotDropDelegate: DropDelegate {
        let studio: RecordLayoutStudioAdapter
        let canvasSize: CGSize
        let slots: [CompositeSlot]
        let layers: [CanvasLayer]
        let interaction: InteractionState

        func validateDrop(info: DropInfo) -> Bool {
            studio.isEditable && info.hasItemsConforming(to: [.fileURL])
        }

        func dropEntered(info: DropInfo) {
            guard validateDrop(info: info) else { return }
            interaction.isDropTargeted = true
            interaction.hoveredDropSlotID = hitSlotLayer(at: info.location)?.id
        }

        func dropUpdated(info: DropInfo) -> DropProposal? {
            guard validateDrop(info: info) else {
                interaction.isDropTargeted = false
                interaction.hoveredDropSlotID = nil
                return DropProposal(operation: .forbidden)
            }
            interaction.isDropTargeted = true
            let hitID = hitSlotLayer(at: info.location)?.id
            if interaction.hoveredDropSlotID != hitID {
                interaction.hoveredDropSlotID = hitID
            }
            return DropProposal(operation: .copy)
        }

        func dropExited(info: DropInfo) {
            interaction.isDropTargeted = false
            interaction.hoveredDropSlotID = nil
        }

        func performDrop(info: DropInfo) -> Bool {
            defer {
                interaction.isDropTargeted = false
                interaction.hoveredDropSlotID = nil
            }
            guard validateDrop(info: info) else { return false }
            let providers = info.itemProviders(for: [.fileURL])
            guard !providers.isEmpty else { return false }

            let location = info.location
            let normPoint = CGPoint(
                x: canvasSize.width > 0 ? min(1, max(0, location.x / canvasSize.width)) : 0.5,
                y: canvasSize.height > 0 ? min(1, max(0, location.y / canvasSize.height)) : 0.5
            )
            let targetSlotLayer = hitSlotLayer(at: location)
            let targetSlot = targetSlotLayer.flatMap { layer in slots.first(where: { $0.id == layer.id }) }
            let onDropSlot = studio.onDropMediaOnSlot
            let onAddImage = studio.onAddImagePart
            let imageExtensions: Set<String> = ["png", "heic", "heif", "webp", "jpg", "jpeg", "tif", "tiff", "svg", "pdf"]

            Task { @MainActor in
                var urls: [URL] = []
                for provider in providers {
                    if let url = await Self.loadFileURL(from: provider) {
                        urls.append(url)
                    }
                }
                guard !urls.isEmpty else { return }
                if let onDropSlot {
                    onDropSlot(urls, targetSlot, normPoint)
                } else {
                    for url in urls where imageExtensions.contains(url.pathExtension.lowercased()) {
                        onAddImage(url, normPoint)
                    }
                }
            }
            return true
        }

        private func hitSlotLayer(at point: CGPoint) -> CanvasLayer? {
            // Walk back-to-front reversed so the topmost visible slot wins.
            for layer in layers.reversed() where !layer.isCustomPart && !layer.isHidden {
                if layer.rect.contains(point) {
                    return layer
                }
            }
            return nil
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
}

// MARK: - Scoped Local Key Monitor

/// Installs an `NSEvent` local key-down monitor while the Studio canvas is mounted and interactive,
/// carefully yielding whenever a text field, modal sheet, or panel has keyboard focus.
private struct RecordStudioKeyMonitorView: NSViewRepresentable {
    let isEnabled: Bool
    let suppressTabKey: Bool
    let hasSelectedPart: Bool
    let onKeyEvent: @MainActor (NSEvent) -> Bool

    @MainActor
    final class Coordinator {
        private final class MonitorBox: @unchecked Sendable {
            var monitor: Any?
            func remove() {
                guard let token = monitor else { return }
                monitor = nil
                if Thread.isMainThread {
                    NSEvent.removeMonitor(token)
                } else {
                    DispatchQueue.main.async { NSEvent.removeMonitor(token) }
                }
            }
        }

        private let box = MonitorBox()
        var isEnabled = false
        var onKeyEvent: (@MainActor (NSEvent) -> Bool)?

        func install() {
            guard box.monitor == nil else { return }
            box.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard let self, self.isEnabled, let handler = self.onKeyEvent else { return false }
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
