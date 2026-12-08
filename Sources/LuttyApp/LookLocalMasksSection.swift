import LuttyCore
import SwiftUI

/// Level 1 (`Whole Picture`) **Local Masks** section (`id: "styles.layers"`, `Plan 107`).
/// Lists every local mask (`mask != .whole`) with mask kind badge, hybrid content tags, inline strength slider,
/// eye toggle, overflow actions menu, click-row-to-drill-in, and the unified `+ Add Mask` chooser trigger.
struct LookLocalMasksSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var smartMaskSession: SmartMaskSession
    @Binding var showAddMaskPopover: Bool
    @Binding var addMaskInitialTab: AddMaskChooserTab
    var onSaveCustomStyle: (StyleLayerDecision) -> Void

    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var renameState = RenameState()

    @MainActor
    private final class RenameState: ObservableObject {
        @Published var layerID: UUID? = nil
        @Published var draftName: String = ""
    }

    init(
        workspace: Workspace,
        showAddMaskPopover: Binding<Bool>,
        addMaskInitialTab: Binding<AddMaskChooserTab>,
        onSaveCustomStyle: @escaping (StyleLayerDecision) -> Void
    ) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _smartMaskSession = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _showAddMaskPopover = showAddMaskPopover
        _addMaskInitialTab = addMaskInitialTab
        self.onSaveCustomStyle = onSaveCustomStyle
    }

    private var localMasks: [StyleLayerDecision] {
        workspace.localMaskLayers
    }

    private var sectionDetail: String? {
        guard !localMasks.isEmpty else { return nil }
        return localMasks.count == 1 ? "1 mask" : "\(localMasks.count) masks"
    }

    var body: some View {
        LuttyDisclosure(
            "Local Masks",
            id: "styles.layers",
            systemImage: "circle.dashed",
            detail: sectionDetail,
            revealed: [
                .adjustMatchStrength,
                .addStyleLayer,
                .maskSubject,
                .maskOverlay,
                .maskObjects,
                .maskObjectSelect,
                .maskSticky,
                .duplicateInvertedMask,
                .addBrushMask,
            ].contains(tutorials.expected)
        ) {
            MatchLayerCard(workspace: workspace)

            if localMasks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    LuttyRowNote("Isolate a subject, object, depth range, or brushed area to style and adjust it independently.")

                    Button {
                        addMaskInitialTab = .subject
                        showAddMaskPopover = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus")
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("Add Mask")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                    .disabled(workspace.selection == nil)
                    .accessibilityLabel("Add Local Mask")
                    .accessibilityIdentifier("lutty.styles.localMasks.addEmpty")
                    .optionTooltip(
                        "Add Mask",
                        detail: "Create a Subject, Object, Brush, Depth, or People & Sky local mask."
                    )
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(localMasks.reversed())) { layer in
                        LocalMaskRow(
                            workspace: workspace,
                            layer: layer,
                            isRenaming: renameState.layerID == layer.id,
                            draftName: $renameState.draftName,
                            onCommitRename: {
                                workspace.renameStyleLayer(layer.id, to: renameState.draftName)
                                renameState.layerID = nil
                            },
                            onCancelRename: {
                                renameState.layerID = nil
                            },
                            onStartRename: {
                                renameState.draftName = layer.name
                                renameState.layerID = layer.id
                            },
                            onSaveCustomStyle: onSaveCustomStyle
                        )
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Local masks, top first")
                .accessibilityIdentifier("lutty.styles.localMasks.list")
            }
        }
        .accessory {
            LuttyIconButton(
                title: "Add Mask",
                systemImage: "plus",
                detail: "Creates a Subject, Object, Brush, Depth, or People & Sky local mask.",
                showsTitle: true
            ) {
                addMaskInitialTab = .subject
                showAddMaskPopover = true
            }
            .disabled(workspace.selection == nil)
            .accessibilityIdentifier("lutty.styles.localMasks.addButton")
            .tutorialTarget(tutorials.expected == .addBrushMask ? .addBrushMask : .addStyleLayer)
            .popover(isPresented: $showAddMaskPopover, arrowEdge: popoverEdge) {
                AddMaskChooserPopover(
                    workspace: workspace,
                    initialTab: addMaskInitialTab,
                    onDismiss: { showAddMaskPopover = false }
                )
            }
        }
        .resetAction(
            title: "Remove All Local Masks",
            detail: "Removes every local mask while keeping whole-frame looks. ⌘Z restores them.",
            disabled: localMasks.isEmpty || workspace.selection == nil
        ) {
            workspace.resetLocalMasks()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .localMasks,
            disabled: workspace.selection == nil || !localMasks.contains(where: { $0.enabled && $0.hasActiveContent }),
            help: "Toggle Before/After for Local Masks."
        ) {
            workspace.toggleSectionCompare(.localMasks)
        }
        .paletteTarget(.styleLayers)
    }
}

private struct LocalMaskRow: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision
    let isRenaming: Bool
    @Binding var draftName: String
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onStartRename: () -> Void
    let onSaveCustomStyle: (StyleLayerDecision) -> Void

    @FocusState private var renameFocused: Bool

    private var strengthBinding: Binding<Double> {
        Binding(
            get: {
                workspace.grade.styleLayers.first(where: { $0.id == layer.id })?.strength ?? layer.strength
            },
            set: { newValue in
                let clamped = PictureAdjustments.clamp(newValue, to: 0...1)
                guard let index = workspace.grade.styleLayers.firstIndex(where: { $0.id == layer.id }) else { return }
                guard abs(workspace.grade.styleLayers[index].strength - clamped) > 1e-9 else { return }
                var layers = workspace.grade.styleLayers
                layers[index].strength = clamped
                workspace.grade.styleLayers = layers
            }
        )
    }

    private var contentTags: [String] {
        var tags: [String] = []
        if layer.styleKey != nil || layer.texture?.isActive == true {
            tags.append("Style")
        }
        if layer.hasEffectiveAdjustments || (layer.isAdjustmentLayer && layer.styleKey == nil) {
            tags.append("Adjustments")
        }
        if workspace.isVideo && workspace.isLocalMaskFollowingMotion(layer.id) {
            tags.append(workspace.smartMaskSession.trackingProgress[layer.id] != nil ? "Tracking…" : "Tracked")
        }
        return tags
    }

    var body: some View {
        let smartMasks = workspace.smartMaskRowContext
        let kindLabel = StylesEditingTargetHeader.maskKindLabel(for: layer)
        let kindSymbol = StylesEditingTargetHeader.maskKindSymbol(for: layer)

        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Button {
                    _ = workspace.updateStyleLayer(
                        layer.id,
                        (layer.enabled ? "Hide " : "Show ") + layer.name
                    ) { $0.enabled.toggle() }
                } label: {
                    Image(systemName: layer.enabled ? "eye" : "eye.slash")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                        .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(layer.enabled ? "Hide \(layer.name)" : "Show \(layer.name)")
                .optionTooltip(
                    layer.enabled ? "Hide Mask" : "Show Mask",
                    detail: "Toggles \(layer.name) on or off without losing its mask, style or adjustments."
                )

                StyleMaskThumbnailView(
                    layer: layer,
                    smartMatte: smartMasks.matteThumbnail(layer.id),
                    onTap: {
                        workspace.drillIntoLocalMask(layer.id)
                        smartMasks.showMaskThumbnailOverlay(layer.id)
                    }
                )

                if isRenaming {
                    TextField("Mask name", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .font(LuttyTheme.secondaryFont)
                        .focused($renameFocused)
                        .onAppear { renameFocused = true }
                        .onSubmit { onCommitRename() }
                        .onExitCommand { onCancelRename() }
                        .accessibilityLabel("Rename mask")
                } else {
                    Button {
                        workspace.drillIntoLocalMask(layer.id)
                        LuttySectionRegistry.open("styles.mask")
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(layer.name)
                                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                                    .foregroundStyle(layer.enabled ? LuttyTheme.primary : LuttyTheme.secondary)
                                    .italic(!layer.enabled)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 2)

                                Image(systemName: "chevron.right")
                                    .font(LuttyTheme.microFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .accessibilityHidden(true)
                            }

                            HStack(spacing: 4) {
                                HStack(spacing: 3) {
                                    Image(systemName: kindSymbol)
                                        .font(LuttyTheme.microFont.weight(.medium))
                                        .accessibilityHidden(true)
                                    Text(kindLabel)
                                        .font(LuttyTheme.microFont.weight(.medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(LuttyTheme.secondary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(LuttyTheme.raised, in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))

                                ForEach(contentTags, id: \.self) { tag in
                                    Text(tag)
                                        .font(LuttyTheme.microFont.weight(.medium))
                                        .foregroundStyle(tag == "Tracked" || tag == "Tracking…" ? LuttyTheme.accent : LuttyTheme.secondary)
                                        .lineLimit(1)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            tag == "Tracked" || tag == "Tracking…"
                                                ? LuttyTheme.accent.opacity(0.14)
                                                : LuttyTheme.raised,
                                            in: RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                        )
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit \(layer.name), \(kindLabel) mask")
                    .accessibilityValue(StyleStackEditing.summary(layer))
                    .optionTooltip(
                        layer.name,
                        detail: "Click to edit this mask's selection, motion tracking, style and adjustments."
                    )
                }

                LuttyIconMenu(
                    title: "Mask actions for \(layer.name)",
                    systemImage: "ellipsis",
                    detail: "Edit, duplicate, invert, rename or delete \(layer.name)."
                ) {
                    Button("Edit Mask") {
                        workspace.drillIntoLocalMask(layer.id)
                        LuttySectionRegistry.open("styles.mask")
                    }
                    Button("Duplicate") {
                        workspace.duplicateLocalMask(layer.id)
                    }
                    Button("Mask Opposite") {
                        workspace.duplicateStyleLayerWithInvertedMask(layer.id)
                    }
                    Button("Rename…") {
                        onStartRename()
                    }
                    if layer.hasActiveContent {
                        Divider()
                        Button("Save as Custom Style…") {
                            onSaveCustomStyle(layer)
                        }
                    }
                    Divider()
                    Button("Delete", role: .destructive) {
                        workspace.removeStyleLayer(layer.id)
                    }
                }
                .tutorialTarget(.duplicateInvertedMask)
            }

            LuttyInlineSliderRow(
                title: "Strength",
                value: strengthBinding,
                range: 0...1,
                resetTo: StyleLayerDecision().strength,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 56,
                readoutWidth: 42,
                accessibilityTitle: "\(layer.name) Strength",
                onEditingChanged: workspace.sliderEditing
            )
            .disabled(!layer.enabled)
            .opacity(layer.enabled ? 1 : LuttyTheme.disabledOpacity)
            .optionTooltip("Strength", detail: "Adjusts how strongly \(layer.name) blends onto the picture.")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.localMasks.row.\(layer.id.uuidString)")
    }
}
