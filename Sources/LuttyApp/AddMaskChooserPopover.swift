import LuttyCore
import SwiftUI

/// The 5 plain-English mask entry intents in the unified `+ Add Mask` chooser (`Plan 107`).
enum AddMaskChooserTab: String, CaseIterable, Identifiable, Sendable {
    case subject
    case selectObject
    case brush
    case depth
    case peopleAndSky

    var id: Self { self }

    var title: String {
        switch self {
        case .subject: "Subject"
        case .selectObject: "Select Object"
        case .brush: "Brush"
        case .depth: "Depth"
        case .peopleAndSky: "People & Sky"
        }
    }

    var systemImage: String {
        switch self {
        case .subject: "person.crop.rectangle"
        case .selectObject: "viewfinder"
        case .brush: "paintbrush.pointed"
        case .depth: "square.3.layers.3d"
        case .peopleAndSky: "person.2"
        }
    }

    var detail: String {
        switch self {
        case .subject: "Automatically isolates the main subject."
        case .selectObject: "Click, box or scribble any object directly on the picture."
        case .brush: "Paint a freehand mask or start from a tonal or detail brush preset."
        case .depth: "Mask foreground, midground or background using depth."
        case .peopleAndSky: "Isolate people or camera-captured hair, skin and sky mattes."
        }
    }
}

/// Unified 5-choice `+ Add Mask` chooser popover (`Plan 107`), consolidating Subject, Select Object,
/// Brush + migrated Brush Presets, Depth, and People & Sky into one calm popover.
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
        initialTab: AddMaskChooserTab = .subject,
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
                Text("Add Local Mask")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                Spacer(minLength: 4)
                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Add Mask chooser")
                .optionTooltip("Close", detail: "Closes the Add Local Mask chooser.")
            }

            LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                ForEach(AddMaskChooserTab.allCases) { tab in
                    LuttyChip(
                        tab.title,
                        icon: tab.systemImage,
                        detail: tab.detail,
                        isSelected: state.selectedTab == tab
                    ) {
                        state.selectedTab = tab
                    }
                    .accessibilityIdentifier("lutty.styles.addMask.tab.\(tab.rawValue)")
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Mask type")

            LuttyDivider()

            tabContent
        }
        .padding(12)
        .frame(width: 316)
        .background(LuttyTheme.inspector)
        .task { await models.refreshIfNeeded() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.styles.addMask.popover")
    }

    @ViewBuilder
    private var tabContent: some View {
        switch state.selectedTab {
        case .subject:
            subjectTab
        case .selectObject:
            selectObjectTab
        case .brush:
            brushTab
        case .depth:
            depthTab
        case .peopleAndSky:
            peopleAndSkyTab
        }
    }

    // MARK: 1. Subject

    private var subjectTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            LuttyRowNote(
                workspace.isVideo
                    ? "Isolates the main subject automatically and enables Follow Motion across the clip."
                    : "Isolates the main subject automatically on this Mac."
            )

            Button {
                onDismiss()
                workspace.addSubjectLocalMask()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.rectangle")
                        .accessibilityHidden(true)
                    Text("Isolate Main Subject")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(workspace.selection == nil)
            .accessibilityLabel("Isolate Main Subject")
            .accessibilityIdentifier("lutty.styles.addMask.subjectAction")
            .optionTooltip(
                "Isolate Main Subject",
                detail: "Creates a Subject mask and opens its Style and Adjustments controls."
            )
        }
    }

    // MARK: 2. Select Object

    private var selectObjectTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            LuttyRowNote(
                workspace.isVideo
                    ? "Hover to preview, click, drag a box or scribble any object on the picture. Follow Motion tracks it automatically."
                    : "Hover to preview, click, drag a box or scribble any object on the picture."
            )

            Button {
                onDismiss()
                workspace.addSelectObjectLocalMask()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "viewfinder")
                        .accessibilityHidden(true)
                    Text("Select Object on Picture")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(workspace.selection == nil)
            .accessibilityLabel("Select Object on Picture")
            .accessibilityIdentifier("lutty.styles.addMask.objectAction")
            .optionTooltip(
                "Select Object on Picture",
                detail: "Creates an Object mask and enters interactive selection mode on the preview."
            )

            if !samReady {
                InlineModelDownloadPrompt(
                    modelID: CoreMLSAM2Backend.manifestModelID,
                    controller: models,
                    dismiss: {},
                    onInstalled: {
                        onDismiss()
                        workspace.addSelectObjectLocalMask()
                    }
                )
            }
        }
    }

    // MARK: 3. Brush + Presets

    private var brushTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    onDismiss()
                    workspace.addLocalMaskBrushPreset(nil, snapToEdges: state.snapToEdges)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "paintbrush.pointed")
                            .accessibilityHidden(true)
                        Text("Freehand Brush")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(workspace.selection == nil)
                .accessibilityLabel("Freehand Brush")
                .accessibilityIdentifier("lutty.styles.addMask.freehandBrush")
                .optionTooltip(
                    "Freehand Brush",
                    detail: "Creates an empty brush mask and starts painting immediately."
                )
            }

            Toggle("Snap to Edges", isOn: $state.snapToEdges)
                .font(LuttyTheme.secondaryFont)
                .accessibilityLabel("Snap brush strokes to object edges")
                .optionTooltip(
                    "Snap to Edges",
                    detail: "Automatically snaps brush strokes to the edges of the object you scribble over."
                )

            LuttyDivider()

            Text("Brush Presets")
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.secondary)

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
            LuttyRowNote("Reuses the picture's depth map to isolate a distance band.")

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

    // MARK: 5. People & Sky

    private var peopleAndSkyTab: some View {
        VStack(alignment: .leading, spacing: 8) {
            LuttyRowNote("Isolates people detected in the frame, or camera-captured Hair, Skin and Sky mattes when embedded in the photo.")

            Button {
                onDismiss()
                workspace.addPersonOrAuxiliaryLocalMask(kind: .person)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.2")
                        .accessibilityHidden(true)
                    Text("Mask People")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .disabled(workspace.selection == nil)
            .accessibilityLabel("Mask People")
            .optionTooltip("Mask People", detail: "Isolates people in the frame. Choose individual people once created.")

            if !cameraAuxMattes.isEmpty {
                LuttyDivider()

                Text("From Camera")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)

                LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                    ForEach(cameraAuxMattes, id: \.rawValue) { kind in
                        Button {
                            onDismiss()
                            workspace.addPersonOrAuxiliaryLocalMask(kind: kind)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: kind == .cameraSky ? "cloud.sun" : "face.smiling")
                                    .font(LuttyTheme.captionFont)
                                    .accessibilityHidden(true)
                                Text(kind.title)
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                            }
                        }
                        .buttonStyle(LuttyButtonStyle(compact: true))
                        .disabled(workspace.selection == nil)
                        .optionTooltip(
                            "\(kind.title) (Camera)",
                            detail: "Uses the \(kind.title.lowercased()) matte embedded by the camera in this photo."
                        )
                    }
                }
            }
        }
    }
}
