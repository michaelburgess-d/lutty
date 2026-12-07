import LuttyCore
import SwiftUI

/// Transfers eligible Whole Image adjustments to the first adjustment brush layer below the creative stack
/// in a single undoable edit, while explaining any controls that must stay global (Plan 33).
struct MoveAdjustmentsToBrushSheet: View {
    @ObservedObject var workspace: Workspace
    let onDismiss: () -> Void
    @StateObject private var form: FormState

    @MainActor
    private final class FormState: ObservableObject {
        @Published var layerName: String
        @Published var selected: Set<AdjustmentBrushTransfer.Control>
        @Published var fillMask = false
        @Published var errorMessage: String?

        init(eligible: [AdjustmentBrushTransfer.Control], defaultName: String) {
            self.layerName = defaultName
            self.selected = Set(eligible)
        }
    }

    init(workspace: Workspace, onDismiss: @escaping () -> Void) {
        self.workspace = workspace
        self.onDismiss = onDismiss
        let plan = workspace.adjustmentBrushTransferPlan
        let defaultName = StyleStackEditing.contentBasedBrushName(
            for: workspace.grade.picture,
            controls: Set(plan.eligibleControls)
        )
        _form = StateObject(wrappedValue: FormState(eligible: plan.eligibleControls, defaultName: defaultName))
    }

    var body: some View {
        let plan = workspace.adjustmentBrushTransferPlan
        let validationWarning = plan.canMoveAny
            ? AdjustmentBrushTransfer.validateSelection(form.selected, in: workspace.grade)
            : "No active eligible Whole Image adjustments to move."

        VStack(alignment: .leading, spacing: 12) {
            Text("Move Adjustments to Brush")
                .font(LuttyTheme.sectionFont)
            Text("Transfer Whole Image adjustments into an adjustment brush layer below any creative styles. "
                 + "One Undo restores the previous global settings and style stack.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LuttyFormRow("Layer Name", field: true) {
                TextField("Adjustment Brush", text: $form.layerName)
                    .frame(width: 210)
            }

            LuttyPicker(
                "Initial Mask",
                selection: $form.fillMask,
                choices: [
                    .init(false, "Start empty (paint to reveal)"),
                    .init(true, "Fill (brush out)"),
                ]
            )

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !plan.eligibleControls.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Eligible Adjustments")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                            ForEach(plan.eligibleControls) { control in
                                HStack(spacing: 8) {
                                    Toggle(isOn: selectionBinding(for: control)) {
                                        Text(control.title)
                                            .font(LuttyTheme.bodyFont)
                                    }
                                    Spacer(minLength: 6)
                                    Text(AdjustmentSummaryFormatter.valueSummary(for: control, in: workspace.grade.picture))
                                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                                        .foregroundStyle(LuttyTheme.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }

                    if !plan.globalOnlyControls.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Stays on Whole Image")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                            ForEach(plan.globalOnlyControls, id: \.control) { entry in
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Image(systemName: "lock")
                                            .font(LuttyTheme.captionFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                        Text(entry.control.title)
                                            .font(LuttyTheme.secondaryFont.weight(.medium))
                                        Spacer(minLength: 4)
                                        Text(AdjustmentSummaryFormatter.valueSummary(for: entry.control, in: workspace.grade.picture))
                                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                                            .foregroundStyle(LuttyTheme.secondary)
                                    }
                                    if let reason = entry.reason {
                                        Text(reason)
                                            .font(LuttyTheme.secondaryFont)
                                            .foregroundStyle(LuttyTheme.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .padding(.leading, 18)
                                    }
                                }
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
            }
            .frame(maxHeight: 230)

            if let warning = validationWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage = form.errorMessage {
                Label(errorMessage, systemImage: "xmark.octagon")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without moving adjustments to a brush layer.",
                    role: .cancel,
                    showsTitle: true
                ) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(
                    title: "Move to Brush",
                    systemImage: "paintbrush.pointed.fill",
                    detail: "Move the selected whole-image adjustments onto a new brush layer.",
                    prominent: true,
                    showsTitle: true
                ) {
                    if let error = workspace.moveAdjustmentsToBrush(
                        controls: form.selected,
                        fillMask: form.fillMask,
                        name: form.layerName
                    ) {
                        form.errorMessage = error
                    } else {
                        onDismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(validationWarning != nil || !plan.canMoveAny)
            }
        }
        .luttyFormControls()
        .padding(16)
        .frame(width: 430)
        .background(LuttyTheme.inspector)
    }

    private func selectionBinding(for control: AdjustmentBrushTransfer.Control) -> Binding<Bool> {
        Binding(
            get: { form.selected.contains(control) },
            set: { included in
                form.errorMessage = nil
                if included {
                    form.selected.insert(control)
                } else {
                    form.selected.remove(control)
                }
            }
        )
    }
}

/// Saves Whole Image or an adjustment layer's settings as a reusable Custom Style in Style Library.
struct SaveCustomStyleSheet: View {
    @ObservedObject var workspace: Workspace
    let layerID: UUID?
    let adjustments: PictureAdjustments
    let onDismiss: () -> Void
    @StateObject private var form: FormState

    @MainActor
    private final class FormState: ObservableObject {
        @Published var name: String
        @Published var errorMessage: String?

        init(name: String) {
            self.name = name
        }
    }

    init(
        workspace: Workspace,
        layerID: UUID?,
        defaultName: String,
        adjustments: PictureAdjustments,
        onDismiss: @escaping () -> Void
    ) {
        self.workspace = workspace
        self.layerID = layerID
        self.adjustments = adjustments.withoutVignette
        self.onDismiss = onDismiss
        _form = StateObject(wrappedValue: FormState(name: defaultName))
    }

    var body: some View {
        let items = AdjustmentSummaryFormatter.summaryItems(for: adjustments, includeVignette: false)
        let includedLooks: [String] = {
            if let layerID {
                guard let layer = workspace.grade.styleLayers.first(where: { $0.id == layerID }) else { return [] }
                var names: [String] = []
                if let key = layer.styleKey, !key.isEmpty {
                    let title = workspace.titleForStyleKey(key) ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
                    names.append(title)
                }
                if let tex = layer.texture, tex.isActive {
                    names.append("Texture")
                }
                return names
            } else {
                return workspace.baseLookLayers.filter(\.enabled).map { layer in
                    if layer.texture?.isActive == true {
                        return "\(layer.name) + Texture"
                    }
                    return layer.name
                }
            }
        }()
        let hasContent = !items.isEmpty || !includedLooks.isEmpty
        let trimmed = form.name.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 12) {
            Text("Save as Custom Style")
                .font(LuttyTheme.sectionFont)
            Text("Saves active looks, texture and adjustment values app-wide into Style Library › Custom. "
                 + "Masks and brush strokes stay on this file, and existing applications keep their own values.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LuttyFormRow("Name", field: true) {
                TextField("Custom Style", text: $form.name)
                    .frame(width: 220)
                    .onChange(of: form.name) { _, _ in form.errorMessage = nil }
            }

            if hasContent {
                VStack(alignment: .leading, spacing: 6) {
                    if !includedLooks.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Included Looks & Texture")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                            Text(includedLooks.joined(separator: " → "))
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !items.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Included Adjustments")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                            Text(items.joined(separator: " · "))
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            } else {
                Text("Apply a style, texture or adjustment control before saving.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
            }

            if let errorMessage = form.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without saving a custom style.",
                    role: .cancel,
                    showsTitle: true
                ) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(
                    title: "Save Custom Style",
                    systemImage: "square.and.arrow.down.on.square",
                    detail: "Save these looks and adjustments into Style Library under this name.",
                    prominent: true,
                    showsTitle: true
                ) {
                    do {
                        try workspace.saveCustomAdjustmentStyle(name: form.name, fromLayer: layerID)
                        onDismiss()
                    } catch {
                        form.errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || !hasContent)
            }
        }
        .luttyFormControls()
        .padding(16)
        .frame(width: 400)
        .background(LuttyTheme.inspector)
    }
}

/// Renames a Custom Style entry in Style Library without modifying already-applied layers.
struct RenameCustomStyleSheet: View {
    @ObservedObject var workspace: Workspace
    let style: CustomAdjustmentStyle
    let onDismiss: () -> Void
    @StateObject private var form: FormState

    @MainActor
    private final class FormState: ObservableObject {
        @Published var name: String
        @Published var errorMessage: String?

        init(name: String) {
            self.name = name
        }
    }

    init(workspace: Workspace, style: CustomAdjustmentStyle, onDismiss: @escaping () -> Void) {
        self.workspace = workspace
        self.style = style
        self.onDismiss = onDismiss
        _form = StateObject(wrappedValue: FormState(name: style.name))
    }

    var body: some View {
        let trimmed = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(alignment: .leading, spacing: 12) {
            Text("Rename Custom Style")
                .font(LuttyTheme.sectionFont)
            Text("Renames this Style Library entry. Layers already applied to media keep their current name and values.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            LuttyFormRow("Name", field: true) {
                TextField("Custom Style", text: $form.name)
                    .frame(width: 220)
                    .onChange(of: form.name) { _, _ in form.errorMessage = nil }
            }

            if let errorMessage = form.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                LuttyIconButton(
                    title: "Cancel",
                    systemImage: "xmark",
                    detail: "Close without renaming this custom style.",
                    role: .cancel,
                    showsTitle: true
                ) {
                    onDismiss()
                }
                .keyboardShortcut(.cancelAction)
                Spacer()
                LuttyIconButton(
                    title: "Rename",
                    systemImage: "checkmark",
                    detail: "Update the name of this Style Library entry.",
                    prominent: true,
                    showsTitle: true
                ) {
                    do {
                        try workspace.renameCustomAdjustmentStyle(style.id, to: form.name)
                        onDismiss()
                    } catch {
                        form.errorMessage = error.localizedDescription
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty)
            }
        }
        .luttyFormControls()
        .padding(16)
        .frame(width: 380)
        .background(LuttyTheme.inspector)
    }
}
