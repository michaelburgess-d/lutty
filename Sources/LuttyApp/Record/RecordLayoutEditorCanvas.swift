import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyComposite

// MARK: - Compact Floating / Top Studio Toolbar

/// Flat edge-to-edge Studio top strip mounted above the Capture or Composite canvas:
/// layout template picker, quick Add Text / Add Image, magnetic Snap & Safe-Margin toggles
/// (folding into a compact guides menu below 720 pt), selected-part Lock/Unlock, optional Pause Preview,
/// and optional Studio Done button. Undo/Redo live once in `PreviewTray` (`HCI-A1`, `HCI-B14`).
struct RecordLayoutStudioToolbar: View {
    let studio: RecordLayoutStudioAdapter
    var previewPaused: Bool? = nil
    var onTogglePreviewPaused: (() -> Void)? = nil
    var onDoneStudio: (() -> Void)? = nil
    /// Off where the inspector's Scene section already shows every layout, so there is one place to choose.
    var showsLayoutMenu = true

    @StateObject private var widthBox = ValueBox<CGFloat>(720)

    var body: some View {
        let width = widthBox.value
        let compactProjectPill = width < 820
        let foldGuides = width < 720
        let compactTools = width < 720
        let hasTrailingStudioControls = (previewPaused != nil && onTogglePreviewPaused != nil) || onDoneStudio != nil
        let compactActionTitles = width < (hasTrailingStudioControls ? 680 : 580)

        PreviewTopStripBar(compactProjectPill: compactProjectPill) {
            if showsLayoutMenu {
                layoutMenu(maxTitleWidth: compactTools ? 125 : 165)
                PreviewTopStripDivider()
            }

            PreviewTopStripButton(
                compactActionTitles ? nil : "Text",
                systemImage: "text.badge.plus",
                accessibilityLabel: "Text",
                action: studio.onAddTextPart
            )
            .fixedSize()
            .disabled(!studio.isEditable)
            .optionTooltip("Add Text", detail: "Add words over the picture.")

            PreviewTopStripButton(
                compactActionTitles ? nil : "Image",
                systemImage: "photo.badge.plus",
                accessibilityLabel: "Image",
                action: studio.presentAddImagePanel
            )
            .fixedSize()
            .disabled(!studio.isEditable)
            .optionTooltip("Add Image", detail: "Add a picture or logo over the picture. PNG, WebP and SVG keep their clear areas.")

            PreviewTopStripDivider()

            if foldGuides {
                Menu {
                    Button {
                        studio.onSetSnapEnabled(!studio.snapEnabled)
                    } label: {
                        if studio.snapEnabled {
                            Label("Snap to Guides", systemImage: "checkmark")
                        } else {
                            Text("Snap to Guides")
                        }
                    }

                    Button {
                        studio.onSetShowSafeMargins(!studio.showSafeMargins)
                    } label: {
                        if studio.showSafeMargins {
                            Label("Safe Margins", systemImage: "checkmark")
                        } else {
                            Text("Safe Margins")
                        }
                    }
                } label: {
                    RecordLayoutGuidesMenuLabel(isHighlighted: studio.showSafeMargins)
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Guides and Snapping")
                .accessibilityIdentifier("lutty.layoutStudio.guidesMenu")
                .optionTooltip(
                    "Guides & Snapping",
                    detail: "Toggle magnetic alignment snap guides (hold ⌘ while dragging to bypass) and 16 px / 32 px safe-margin guides."
                )
            } else {
                PreviewTopStripButton(
                    "Snap",
                    systemImage: "arrow.right.and.line.vertical.and.arrow.left",
                    isSelected: studio.snapEnabled,
                    accessibilityLabel: "Snap"
                ) {
                    studio.onSetSnapEnabled(!studio.snapEnabled)
                }
                .fixedSize()
                .optionTooltip("Snap", detail: "Line parts up with each other as you drag. Hold ⌘ to place one freely.")

                PreviewTopStripButton(
                    "Safe",
                    systemImage: "viewfinder",
                    isSelected: studio.showSafeMargins,
                    accessibilityLabel: "Safe"
                ) {
                    studio.onSetShowSafeMargins(!studio.showSafeMargins)
                }
                .fixedSize()
                .optionTooltip("Safe Margins", detail: "Show how close to the edge a part can sit.")
            }

            if let selectedID = studio.selectedPartID {
                PreviewTopStripDivider()
                Text(studio.partName(for: selectedID))
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(-1)

                PreviewTopStripButton(
                    systemImage: studio.isLocked(selectedID) ? "lock.fill" : "lock.open",
                    isSelected: studio.isLocked(selectedID),
                    accessibilityLabel: studio.isLocked(selectedID) ? "Unlock selected part" : "Lock selected part"
                ) {
                    studio.toggleLock(selectedID)
                }
                .fixedSize()
                .disabled(!studio.isEditable)
                .optionTooltip(studio.isLocked(selectedID) ? "Unlock" : "Lock",
                               detail: studio.isLocked(selectedID) ? "Let the selected part move again." : "Keep the selected part where it is.")
            }
        } trailing: {
            if let paused = previewPaused, let toggle = onTogglePreviewPaused {
                PreviewTopStripButton(
                    paused ? "Resume" : "Pause",
                    systemImage: paused ? "play.fill" : "pause.fill",
                    isSelected: paused,
                    action: toggle
                )
                .fixedSize()
                .optionTooltip(paused ? "Resume Preview" : "Pause Preview",
                               detail: paused ? "Show the camera, microphone and screen again."
                                   : "Stop showing the camera, microphone and screen. Your choices stay.")
            }

            if let onDoneStudio {
                if previewPaused != nil && onTogglePreviewPaused != nil {
                    PreviewTopStripDivider()
                }
                PreviewTopStripButton("Done", systemImage: "checkmark", isSelected: true, action: onDoneStudio)
                    .fixedSize()
                    .optionTooltip("Done", detail: "Leave Layout Studio and keep this layout.")
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        if abs(widthBox.value - proxy.size.width) > 1 {
                            widthBox.value = proxy.size.width
                        }
                    }
                    .onChange(of: proxy.size.width) { _, next in
                        if abs(widthBox.value - next) > 1 {
                            widthBox.value = next
                        }
                    }
            }
        }
    }

    private func layoutMenu(maxTitleWidth: CGFloat) -> some View {
        Menu {
            Section("Built-in Layouts") {
                ForEach(RecordWorkspace.layoutOptions) { option in
                    Button {
                        studio.onSwitchPresetLayout(option.id)
                    } label: {
                        let label = "\(option.name) (\(option.number))"
                        if studio.layout.id == option.id {
                            Label(label, systemImage: "checkmark")
                        } else {
                            Text(label)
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
            if let revealLayout = studio.onRevealLayoutSection {
                Divider()
                Button("Show Layout Section in Inspector", action: revealLayout)
            }
        } label: {
            RecordLayoutMenuLabel(
                title: studio.layout.name,
                maxTitleWidth: maxTitleWidth
            )
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .disabled(!studio.isEditable)
        .accessibilityLabel("Layout")
        .accessibilityValue(studio.layout.name)
        .optionTooltip("Layout", detail: "Start from another arrangement of the sources.")
    }
}

/// Width-capped, single-AX-node Layout template menu label (`HCI-A1`, `HCI-A6`, `HCI-B14`).
@MainActor
private struct RecordLayoutMenuLabel: View {
    let title: String
    let maxTitleWidth: CGFloat

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "rectangle.3.group")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: maxTitleWidth, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Image(systemName: "chevron.down")
                .font(LuttyTheme.microFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 8)
        .frame(minHeight: 24)
        .background {
            if hover.isHovered && isEnabled {
                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                    .fill(LuttyTheme.raised.opacity(0.85))
            }
        }
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .onHover { hover.isHovered = $0 }
    }
}

/// Compact `⋯` overflow trigger for `Snap` and `Safe` guides below 720 pt (`HCI-B14`).
@MainActor
private struct RecordLayoutGuidesMenuLabel: View {
    let isHighlighted: Bool

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Image(systemName: "ellipsis.circle")
            .font(LuttyTheme.captionFont.weight(isHighlighted ? .semibold : .medium))
            .foregroundStyle(
                isHighlighted ? LuttyTheme.accent
                : (hover.isHovered && isEnabled ? LuttyTheme.primary : LuttyTheme.primary.opacity(0.88))
            )
            .padding(.horizontal, 6)
            .frame(minWidth: 24, minHeight: 24)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.accent.opacity(0.16))
                } else if hover.isHovered && isEnabled {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .fill(LuttyTheme.raised.opacity(0.85))
                }
            }
            .contentShape(Rectangle())
            .accessibilityHidden(true)
            .accessibilityElement(children: .ignore)
            .onHover { hover.isHovered = $0 }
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
    /// When `false` (e.g. read-only Export preview in `CompositeStage`), disables slot selection, drag/resize
    /// handles, drop targets, context menus, and keyboard capture while still rendering passive safe margins (`HCI-B2`).
    var interactive: Bool = true
    var allowKeyboardCapture: Bool = true
    var suppressTabKey: Bool = false
    /// Invoked when the user double-clicks a slot or overlay part on the canvas to open its inspector config.
    var onInspectPart: ((String) -> Void)? = nil
    /// Asked first when a title card is double-clicked, with the point on the canvas. True when typing started there.
    var onTypeOnCard: ((String, CGPoint) -> Bool)? = nil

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
        let effectiveEditable = interactive && studio.isEditable

        ZStack(alignment: .topLeading) {
            if effectiveEditable {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if studio.selectedPartID != nil {
                            studio.onSelectPart(nil)
                        }
                    }
            }

            // Safe-margin reference overlay (16 px / 32 px on logical canvas)
            if studio.showSafeMargins {
                safeMarginOverlay
                    .allowsHitTesting(false)
            }

            // Interactive hit layers in exact Z-order (front-most wins clicks and right-clicks)
            if interactive {
                ForEach(layers) { layer in
                    if !layer.isHidden {
                        interactiveLayerBox(layer, allLayers: layers)
                    }
                }
            }

            // Active magnetic snap guides while dragging or resizing
            if interactive && !interaction.activeSnapGuides.isEmpty {
                snapGuidesOverlay
                    .allowsHitTesting(false)
            }

            // 8-point resize handles on the currently selected unlocked layer
            if effectiveEditable,
               let selectedID = studio.selectedPartID,
               let selectedLayer = layers.first(where: { $0.id == selectedID && !$0.isHidden }),
               !selectedLayer.isLocked {
                resizeHandlesOverlay(for: selectedLayer, allLayers: layers)
            }

            // Drop target highlight: slot-specific ring & badge when hovering a slot, or canvas outline otherwise
            if interactive && interaction.isDropTargeted {
                if let hoveredID = interaction.hoveredDropSlotID,
                   let hoveredLayer = layers.first(where: { $0.id == hoveredID && !$0.isHidden }) {
                    ZStack(alignment: .topLeading) {
                        RecordSlotShape(shape: hoveredLayer.shape)
                            .fill(LuttyTheme.accent.opacity(0.14))
                        RecordSlotShape(shape: hoveredLayer.shape)
                            .strokeBorder(LuttyTheme.accent, lineWidth: 2.5)
                        Text("Drop into \(hoveredLayer.name)")
                            .font(LuttyTheme.captionFont.weight(.semibold))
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
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .strokeBorder(LuttyTheme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .background(LuttyTheme.accent.opacity(0.08))
                        .allowsHitTesting(false)
                }
            }

            // Scoped keyboard monitor (Tab/⇧Tab, Arrow/⇧+Arrow, Delete, ⌘D, ⌘Z/⇧⌘Z)
            if allowKeyboardCapture && effectiveEditable {
                RecordStudioKeyMonitorView(
                    isEnabled: true,
                    onKeyEvent: handleKeyEvent
                )
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
            }
        }
        .allowsHitTesting(interactive)
        .frame(width: max(1, canvasSize.width), height: max(1, canvasSize.height))
        .coordinateSpace(name: "recordLayoutEditorCanvas")
        .onDrop(
            of: [.fileURL],
            delegate: RecordCanvasSlotDropDelegate(
                studio: studio,
                canvasSize: canvasSize,
                slots: activeSlots,
                layers: layers,
                interaction: interaction,
                interactive: interactive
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
                            .font(LuttyTheme.microFont)
                    }
                    Text(layer.name)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    (layer.isLocked ? Color.gray : LuttyTheme.accent).opacity(0.92),
                    in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                )
                .offset(x: 4, y: 4)
                .allowsHitTesting(false)
            }
        }
        .frame(width: max(1, layer.rect.width), height: max(1, layer.rect.height))
        .onTapGesture {
            guard studio.isEditable else { return }
            studio.onSelectPart(layer.id)
        }
        .accessibilityLabel(layer.name)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction {
            guard studio.isEditable else { return }
            studio.onSelectPart(layer.id)
        }
        .simultaneousGesture(SpatialTapGesture(
            count: 2, coordinateSpace: .named("recordLayoutEditorCanvas")
        ).onEnded { tap in
            guard studio.isEditable else { return }
            studio.onSelectPart(layer.id)
            if layer.role == .card, onTypeOnCard?(layer.id, tap.location) == true { return }
            if let onInspectPart {
                onInspectPart(layer.id)
            } else {
                studio.onRevealLayoutSection?()
            }
        })
        .gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .named("recordLayoutEditorCanvas"))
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
                    studio.onCommitPreviewedLayout("Move Part · \(layer.name)")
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
        .offset(x: layer.rect.minX, y: layer.rect.minY)
        .onDisappear {
            if interaction.draggingPartID == layer.id {
                interaction.draggingPartID = nil
                interaction.dragStartFrame = nil
                interaction.activeSnapGuides = []
            }
        }
    }

    // MARK: - 8-Point Resize Handles

    /// A circle fills only part of its frame, so it is resized from what is drawn.
    private func resizeStartFrame(for layer: CanvasLayer) -> CompositeRect {
        guard layer.shape == .circle, canvasSize.width > 0, canvasSize.height > 0 else { return layer.frame }
        return CompositeRect(
            x: Double(layer.rect.minX / canvasSize.width),
            y: Double(layer.rect.minY / canvasSize.height),
            width: Double(layer.rect.width / canvasSize.width),
            height: Double(layer.rect.height / canvasSize.height)
        )
    }

    private func resizeHandlesOverlay(for layer: CanvasLayer, allLayers: [CanvasLayer]) -> some View {
        let siblingFrames = allLayers
            .filter { $0.id != layer.id && !$0.isHidden }
            .map(\.frame)

        return ZStack(alignment: .topLeading) {
            LuttyResizeHandles(
                rect: layer.rect,
                tint: LuttyTheme.accent,
                onDragChanged: { handle, value in
                    guard studio.isEditable, !layer.isLocked else { return }
                    if interaction.resizingHandle != handle || interaction.draggingPartID != layer.id {
                        interaction.draggingPartID = layer.id
                        interaction.resizingHandle = handle
                        interaction.dragStartFrame = resizeStartFrame(for: layer)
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
                },
                onDragEnded: { _, _ in
                    guard interaction.draggingPartID == layer.id else { return }
                    interaction.draggingPartID = nil
                    interaction.resizingHandle = nil
                    interaction.dragStartFrame = nil
                    interaction.activeSnapGuides = []
                    studio.onCommitPreviewedLayout("Resize Part · \(layer.name)")
                },
                onDragCancelled: {
                    guard interaction.resizingHandle != nil else { return }
                    interaction.draggingPartID = nil
                    interaction.resizingHandle = nil
                    interaction.dragStartFrame = nil
                    interaction.activeSnapGuides = []
                },
                onDoubleTap: { handle in
                    guard handle.isCorner else { return }
                    interaction.cornerPopoverPartID = layer.id
                },
                sizeText: "\(Int((layer.frame.width * 100).rounded()))% wide, \(Int((layer.frame.height * 100).rounded()))% high",
                onNudgeEditing: { editing in
                    if !editing { studio.onCommitPreviewedLayout("Resize Part · \(layer.name)") }
                },
                onNudge: { handle, right, down in
                    guard studio.isEditable, !layer.isLocked else { return }
                    let resized = CompositeLayoutGeometry.resize(
                        frame: resizeStartFrame(for: layer),
                        handle: handle,
                        deltaX: Double(right) / max(1, Double(studio.logicalCanvasSize.width)),
                        deltaY: Double(down) / max(1, Double(studio.logicalCanvasSize.height)),
                        canvasSize: studio.logicalCanvasSize,
                        lockAspect: layer.shape == .circle
                    )
                    studio.onPreviewLayout(applyFrame(resized, to: layer.id))
                }
            )

            Color.clear
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
                .position(CompositeResizeHandle.topLeft.point(in: layer.rect))
                .popover(isPresented: Binding(
                    get: { interaction.cornerPopoverPartID == layer.id },
                    set: { if !$0 { interaction.cornerPopoverPartID = nil } }
                )) {
                    cornerRadiusPopover(for: layer)
                }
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
                        studio.onCommitPreviewedLayout("Change Shape · \(layer.name)")
                    }
                }
            )
        }
        .padding(12)
        .frame(width: 220)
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
        let guides = interaction.activeSnapGuides
        return Canvas { context, size in
            for guide in guides {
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
                case .canvasCenter: LuttyTheme.accent
                case .safeMargin: LuttyTheme.warning
                case .siblingEdge, .siblingCenter: LuttyTheme.warning.opacity(0.85)
                default: LuttyTheme.accent.opacity(0.8)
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
                    with: .color(LuttyTheme.warning.opacity(opacity)),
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

        // Group 2: Part Order
        LuttyNativeMenu.addSubmenu(to: menu, title: "Part Order", enabled: editable, toolTip: notEditableReason) { submenu in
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
                    LuttyNativeMenu.addItem(to: sourceMenu, title: "Automatic") { assignSource(role, nil) }
                    for source in studio.assignableSources {
                        LuttyNativeMenu.addItem(to: sourceMenu, title: source.label) { assignSource(role, source.id) }
                    }
                }
            }
            if layer.role == .focus {
                if let enterFocus = studio.onEnterFocusRegionMode {
                    LuttyNativeMenu.addItem(to: submenu, title: "Zoom to Focus Region…") { enterFocus() }
                } else if let setFocusRegion = studio.onSetFocusRegion {
                    LuttyNativeMenu.addSubmenu(to: submenu, title: "Zoom to Focus Region") { regionMenu in
                        for preset in CompositeFocusRegionPreset.allCases {
                            LuttyNativeMenu.addItem(to: regionMenu, title: preset.rawValue) { setFocusRegion(preset.rect) }
                        }
                    }
                }
            }
            if let role = layer.role,
               role != .card,
               let fixSource = studio.onFixSourceInEditor {
                LuttyNativeMenu.addSeparator(to: submenu)
                LuttyNativeMenu.addSubmenu(to: submenu, title: "Fix in Editor…") { fixMenu in
                    LuttyNativeMenu.addItem(to: fixMenu, title: "Styles") { fixSource(role, .looks) }
                    LuttyNativeMenu.addItem(to: fixMenu, title: "Picture") { fixSource(role, .picture) }
                    LuttyNativeMenu.addItem(to: fixMenu, title: "Audio") { fixSource(role, .audio) }
                }
            }
        }

        // Group 5: Style
        let activeStyleID = studio.styleID(of: id)
        LuttyNativeMenu.addSubmenu(to: menu, title: "Style", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Apply Style") { styleMenu in
                LuttyNativeMenu.addSectionHeader(to: styleMenu, title: "Built-in")
                for style in RecordPartStyle.builtIn {
                    LuttyNativeMenu.addItem(
                        to: styleMenu,
                        title: style.name,
                        checked: activeStyleID == style.id
                    ) { studio.onApplyStyle(style, id) }
                }
                if !studio.userStyles.isEmpty {
                    LuttyNativeMenu.addSeparator(to: styleMenu)
                    LuttyNativeMenu.addSectionHeader(to: styleMenu, title: "Saved Styles")
                    for style in studio.userStyles {
                        LuttyNativeMenu.addItem(
                            to: styleMenu,
                            title: style.name,
                            checked: activeStyleID == style.id
                        ) { studio.onApplyStyle(style, id) }
                    }
                }
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addItem(to: submenu, title: "Copy Part Style") { studio.onCopyStyle(id) }
            let hasCopiedStyle = studio.copiedStyle != nil
            LuttyNativeMenu.addItem(
                to: submenu,
                title: hasCopiedStyle ? "Paste Part Style" : "Paste Part Style (nothing copied)",
                enabled: hasCopiedStyle,
                toolTip: hasCopiedStyle ? nil : "Copy a part style first."
            ) {
                studio.onPasteStyle(id)
            }
            LuttyNativeMenu.addItem(to: submenu, title: "Save Selection as Style") {
                studio.onSaveStyle(id, "\(layer.name) Style")
            }
        }

        // Group 6: Frame & Effects
        let currentVisualBorder = studio.visualBorder(of: id)
        let currentSolidBorder = studio.border(of: id)
        let currentShadowPreset = RecordStudioShadowPreset.matching(studio.shadow(of: id))
        let currentBackdrop = studio.backdropStyle(of: id)
        let hairlineDark = CompositeSlotBorder(widthFraction: 0.004, colorHex: "#2A2E37")
        let hairlineWhite = CompositeSlotBorder(widthFraction: 0.004, colorHex: "#FFFFFF66")
        let accentRing = CompositeSlotBorder(widthFraction: 0.010, colorHex: "#38BDF8")
        let boldWhite = CompositeSlotBorder(widthFraction: 0.012, colorHex: "#FFFFFF")

        LuttyNativeMenu.addSubmenu(to: menu, title: "Frame & Effects", enabled: editable, toolTip: notEditableReason) { submenu in
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Frame") { frameMenu in
                LuttyNativeMenu.addItem(to: frameMenu, title: "No Frame", checked: currentVisualBorder == nil) {
                    studio.setVisualBorder(nil, for: id)
                }
                LuttyNativeMenu.addSeparator(to: frameMenu)
                for item in RecordBuiltInBorders.catalog {
                    LuttyNativeMenu.addItem(
                        to: frameMenu,
                        title: item.title,
                        checked: currentVisualBorder?.assetID == item.id && currentVisualBorder?.relativePath == nil
                    ) {
                        var next = currentVisualBorder ?? VisualBorderSpec()
                        next.assetID = item.id
                        next.relativePath = nil
                        studio.setVisualBorder(next, for: id)
                    }
                }
                LuttyNativeMenu.addSeparator(to: frameMenu)
                LuttyNativeMenu.addItem(
                    to: frameMenu,
                    title: "Import Frame Image…",
                    checked: currentVisualBorder?.relativePath != nil
                ) {
                    studio.presentVisualBorderPanel(for: id)
                }
            }
            let hasVisualBorder = currentVisualBorder != nil
            LuttyNativeMenu.addItem(
                to: submenu,
                title: hasVisualBorder ? "Clear Visual Border" : "Clear Visual Border (no border set)",
                enabled: hasVisualBorder,
                toolTip: hasVisualBorder ? nil : "No visual border is applied."
            ) {
                studio.setVisualBorder(nil, for: id)
            }
            LuttyNativeMenu.addSeparator(to: submenu)
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Solid Border") { borderMenu in
                LuttyNativeMenu.addItem(to: borderMenu, title: "Off", checked: currentSolidBorder == nil) {
                    studio.setSolidBorder(nil, for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Hairline Dark", checked: currentSolidBorder == hairlineDark) {
                    studio.setSolidBorder(hairlineDark, for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Hairline White", checked: currentSolidBorder == hairlineWhite) {
                    studio.setSolidBorder(hairlineWhite, for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Accent Ring", checked: currentSolidBorder == accentRing) {
                    studio.setSolidBorder(accentRing, for: id)
                }
                LuttyNativeMenu.addItem(to: borderMenu, title: "Bold White", checked: currentSolidBorder == boldWhite) {
                    studio.setSolidBorder(boldWhite, for: id)
                }
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Soft Shadow") { shadowMenu in
                for preset in RecordStudioShadowPreset.allCases {
                    LuttyNativeMenu.addItem(
                        to: shadowMenu,
                        title: preset.rawValue,
                        checked: currentShadowPreset == preset
                    ) { studio.setShadow(preset.spec, for: id) }
                }
            }
            LuttyNativeMenu.addSubmenu(to: submenu, title: "Backdrop") { backdropMenu in
                for style in CompositeBackdropStyle.allCases {
                    LuttyNativeMenu.addItem(
                        to: backdropMenu,
                        title: style.displayName,
                        checked: currentBackdrop == style
                    ) { studio.setBackdrop(style, for: id) }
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

        // Escape clears selection, or exits Layout Studio when nothing is selected (UX-111)
        if event.keyCode == 53, mods.isEmpty {
            if studio.selectedPartID != nil {
                studio.onSelectPart(nil)
                return true
            }
            if let exitStudio = studio.onExitStudio {
                exitStudio()
                return true
            }
        }

        // Backspace / Forward Delete deletes selected unlocked custom part (core slots guarded)
        if (event.keyCode == 51 || event.keyCode == 117), mods.isEmpty,
           let id = studio.selectedPartID, studio.isCustomPart(id), !studio.isLocked(id) {
            studio.deleteCustomPart(id)
            return true
        }

        // Arrow / ⇧+Arrow nudges selected unlocked part by 1 px / 10 px on the logical canvas
        guard studio.selectedPartID != nil,
              mods.isEmpty || mods == [.shift],
              !ShortcutRouter.focusOwns(event) else { // A resize handle with focus moves by itself.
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
        let interactive: Bool

        func validateDrop(info: DropInfo) -> Bool {
            interactive && studio.isEditable && info.hasItemsConforming(to: [.fileURL])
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
