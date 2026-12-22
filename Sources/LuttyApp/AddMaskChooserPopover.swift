import LuttyCore
import SwiftUI

/// What the Add Mask chooser shows: the list, or the two kinds of mask that need a choice first.
enum AddMaskChooserTab: String, Sendable {
    case list
    case brush
    case depth
}

/// The Add Mask chooser (`Plan 107`): one press makes the mask. Only brush presets and a chosen depth range open a
/// second page.
struct AddMaskChooserPopover: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var models: ModelStoreController
    @ObservedObject private var smartMaskSession: SmartMaskSession
    @ObservedObject private var depthSession: DepthSession
    let onDismiss: () -> Void

    @StateObject private var state: ChooserState

    @MainActor
    private final class ChooserState: ObservableObject {
        @Published var selectedTab: AddMaskChooserTab
        @Published var snapToEdges: Bool = false
        @Published var depthNear: Double = 0.0
        @Published var depthFar: Double = 0.45

        init(initialTab: AddMaskChooserTab) {
            self.selectedTab = initialTab
        }
    }

    init(
        workspace: Workspace,
        initialTab: AddMaskChooserTab = .list,
        onDismiss: @escaping () -> Void
    ) {
        self.workspace = workspace
        _models = ObservedObject(wrappedValue: workspace.models)
        _smartMaskSession = ObservedObject(wrappedValue: workspace.smartMaskSession)
        _depthSession = ObservedObject(wrappedValue: workspace.depthSession)
        self.onDismiss = onDismiss
        _state = StateObject(wrappedValue: ChooserState(initialTab: initialTab))
    }

    private var samReady: Bool {
        models.isReady(CoreMLSAM2Backend.manifestModelID)
    }

    private var depthReady: Bool {
        depthSession.hasCameraAuxiliaryDepth
            || workspace.grade.depthMap != nil
            || models.isReady(CoreMLDepthBackend.manifestModelID)
    }

    private var cameraAuxMattes: [SmartMaskKind] {
        smartMaskSession.availableCameraMattes.filter(\.isCameraAuxiliary)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if state.selectedTab != .list {
                    LuttyIconButton(title: "All Masks", systemImage: "chevron.left",
                                    detail: "Goes back to the list of masks.") {
                        state.selectedTab = .list
                    }
                }
                Text(pageTitle)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                LuttyCloseButton(label: "Close Add Mask", detail: "Closes this list without adding a mask.",
                                 action: onDismiss)
            }

            tabContent
        }
        .padding(12)
        .frame(width: 316)
        .background(LuttyTheme.inspector)
        .task { await models.refreshIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.addMask.popover")
    }

    private var pageTitle: String {
        switch state.selectedTab {
        case .list: "Add Local Mask"
        case .brush: "Brush"
        case .depth: "Depth"
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch state.selectedTab {
        case .list: maskList
        case .brush: brushTab
        case .depth: depthTab
        }
    }

    // MARK: One-press masks

    private var maskList: some View {
        VStack(alignment: .leading, spacing: 2) {
            row("Subject", icon: "person.crop.rectangle", id: "subjectAction",
                detail: "Finds the main subject and masks it." + (workspace.isVideo ? " The mask follows it through the clip." : "")) {
                workspace.addSubjectLocalMask()
            }
            row("People", icon: "person.2", id: "peopleAction",
                detail: "Masks everyone in the picture. You can then choose one person.") {
                workspace.addPersonOrAuxiliaryLocalMask(kind: .person)
            }
            row("Brighten Face", icon: "face.smiling", id: "brightenFace",
                detail: workspace.brightenFaceMaskKind == .cameraSkin
                    ? "Masks the skin your camera found and raises its exposure. Change the amount in Adjustments."
                    : "Masks the people in the picture, clothes included, and raises their exposure. Change the amount in Adjustments.") {
                workspace.addBrightenFaceMask()
            }
            row("Object…", icon: "viewfinder", id: "objectAction", note: samReady ? nil : "Needs a download",
                detail: "Click or drag around anything in the picture to mask it.") {
                workspace.addSelectObjectLocalMask()
            }
            row("Background", icon: "person.and.background.dotted", id: "backgroundAction",
                detail: "Masks everything except the main subject.") {
                workspace.addSubjectLocalMask(inverted: true)
            }
            // Sky, hair and skin come from the camera, so they appear only for photos that carry them.
            ForEach(cameraAuxMattes, id: \.rawValue) { kind in
                row(kind.title, icon: kind == .cameraSky ? "cloud.sun" : "face.dashed", id: "camera.\(kind.rawValue)",
                    note: "From camera",
                    detail: "Uses the \(kind.title.lowercased()) mask your camera saved in this photo.") {
                    workspace.addPersonOrAuxiliaryLocalMask(kind: kind)
                }
            }
            row("Brush", icon: "paintbrush.pointed", id: "freehandBrush",
                detail: "Paint the area yourself. Painting starts straight away.") {
                workspace.addLocalMaskBrushPreset(nil, snapToEdges: state.snapToEdges)
            }

            LuttyDivider().padding(.vertical, 4)

            AddMaskRow(title: "Brush Presets", systemImage: "circle.lefthalf.filled", note: nil, opensPage: true,
                       detail: "Brushes that lighten, darken, sharpen or soften what you paint.") {
                state.selectedTab = .brush
            }
            .accessibilityIdentifier("lutty.styles.addMask.tab.brush")
            AddMaskRow(title: "Depth", systemImage: "square.3.layers.3d", note: depthReady ? nil : "Needs a download",
                       opensPage: true, detail: "Masks what is near, far or in between.") {
                state.selectedTab = .depth
            }
            .accessibilityIdentifier("lutty.styles.addMask.tab.depth")
        }
        .disabled(workspace.selection == nil)
    }

    private func row(_ title: String, icon: String, id: String, note: String? = nil, detail: String,
                     add: @escaping () -> Void) -> some View {
        AddMaskRow(title: title, systemImage: icon, note: note, opensPage: false, detail: detail) {
            onDismiss()
            add()
        }
        .accessibilityIdentifier("lutty.styles.addMask.\(id)")
    }

    // MARK: 3. Brush + Presets

    private var brushTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Snap to Edges", isOn: $state.snapToEdges)
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Snap brush strokes to object edges")
                .optionTooltip(
                    "Snap to Edges",
                    detail: "Automatically snaps brush strokes to the edges of the object you scribble over."
                )

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                alignment: .leading,
                spacing: 6
            ) {
                ForEach(LocalMaskBrushPreset.allCases) { preset in
                    Button {
                        onDismiss()
                        workspace.addLocalMaskBrushPreset(preset, snapToEdges: state.snapToEdges)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: preset.systemImage)
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.accent)
                                .frame(width: 14)
                                .accessibilityHidden(true)
                            Text(preset.title)
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background {
                            LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(workspace.selection == nil)
                    .accessibilityLabel(preset.accessibilityTitle)
                    .accessibilityIdentifier("lutty.styles.addMask.preset.\(preset.rawValue)")
                    .optionTooltip(preset.accessibilityTitle, detail: preset.detail)
                }

                Button {
                    onDismiss()
                    workspace.addLocalMaskBrushPreset(nil, snapToEdges: state.snapToEdges)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "slider.horizontal.3")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.secondary)
                            .frame(width: 14)
                            .accessibilityHidden(true)
                        Text("Custom")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background {
                        LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(workspace.selection == nil)
                .accessibilityLabel("Custom Brush Mask")
                .accessibilityIdentifier("lutty.styles.addMask.preset.custom")
                .optionTooltip("Custom Brush Mask", detail: "Starts with neutral sliders so you can build your own local adjustment brush.")
            }
        }
    }

    // MARK: 4. Depth

    private var depthTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            LuttyRowNote("Masks what is a chosen distance from the camera.")

            LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                Button("Foreground") {
                    onDismiss()
                    workspace.addDepthLocalMask(
                        range: DepthMaskRange(near: 0.0, far: 0.45, falloff: 0.12),
                        presetName: "Foreground"
                    )
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(workspace.selection == nil)
                .optionTooltip("Foreground", detail: "Masks subjects closest to the camera (0%–45% depth).")

                Button("Midground") {
                    onDismiss()
                    workspace.addDepthLocalMask(
                        range: DepthMaskRange(near: 0.30, far: 0.70, falloff: 0.12),
                        presetName: "Midground"
                    )
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(workspace.selection == nil)
                .optionTooltip("Midground", detail: "Masks mid-distance areas (30%–70% depth).")

                Button("Background") {
                    onDismiss()
                    workspace.addDepthLocalMask(
                        range: DepthMaskRange(near: 0.55, far: 1.0, falloff: 0.12),
                        presetName: "Background"
                    )
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .disabled(workspace.selection == nil)
                .optionTooltip("Background", detail: "Masks distant areas farthest from the camera (55%–100% depth).")
            }

            LuttyInlineSliderRow(
                title: "Near",
                value: $state.depthNear,
                range: 0...1,
                resetTo: 0.0,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 44,
                readoutWidth: 40,
                accessibilityTitle: "Depth near bound",
                undoable: false
            )
            .optionTooltip("Near", detail: "Closest depth included in the new depth mask.")

            LuttyInlineSliderRow(
                title: "Far",
                value: $state.depthFar,
                range: 0...1,
                resetTo: 0.45,
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                labelWidth: 44,
                readoutWidth: 40,
                accessibilityTitle: "Depth far bound",
                undoable: false
            )
            .optionTooltip("Far", detail: "Farthest depth included in the new depth mask.")

            HStack(spacing: 6) {
                Button {
                    let lo = min(state.depthNear, state.depthFar)
                    let hi = max(state.depthNear, state.depthFar)
                    onDismiss()
                    workspace.addDepthLocalMask(
                        range: DepthMaskRange(near: lo, far: max(lo + 0.05, hi), falloff: 0.12)
                    )
                } label: {
                    Text("Add Depth Mask")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(workspace.selection == nil)
                .optionTooltip("Add Depth Mask", detail: "Creates a Depth mask using the Near and Far range above.")

                Button {
                    onDismiss()
                    workspace.addDepthLocalMask(startPicking: true)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "scope")
                            .accessibilityHidden(true)
                        Text("Pick on Picture")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                }
                .buttonStyle(LuttyButtonStyle())
                .disabled(workspace.selection == nil)
                .optionTooltip("Pick on Picture", detail: "Creates a Depth mask and lets you click the preview to centre its depth range.")
            }

            if !depthReady {
                InlineModelDownloadPrompt(
                    modelID: CoreMLDepthBackend.manifestModelID,
                    controller: models,
                    dismiss: {},
                    onInstalled: {
                        onDismiss()
                        workspace.addDepthLocalMask()
                    }
                )
            }
        }
    }
}

/// One line of the chooser: the whole width is the button.
private struct AddMaskRow: View {
    let title: String
    let systemImage: String
    let note: String?
    let opensPage: Bool
    let detail: String
    let action: () -> Void
    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.accent)
                    .frame(width: 20)
                    .accessibilityHidden(true)
                Text(title)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let note {
                    Text(note)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
                if opensPage {
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .background {
                if hover.isHovered && isEnabled {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).fill(LuttyTheme.elevated)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .luttyPressFocus(cornerRadius: LuttyTheme.fieldCornerRadius)
        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
        .onHover { hover.isHovered = $0 }
        .accessibilityLabel(note.map { "\(title), \($0)" } ?? title)
        .optionTooltip(title, detail: detail)
    }
}
