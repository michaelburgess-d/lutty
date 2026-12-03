import LuttyCore
import SwiftUI

extension FrameCrop {
    var displayName: String {
        switch self {
        case .original: "Original"
        case .square: "Square"
        case .portrait: "Social portrait"
        case .classicPortrait: "Classic portrait"
        case .photoPortrait: "Photo portrait"
        case .vertical: "Vertical video"
        case .classic: "Classic frame"
        case .photo: "35 mm photo"
        case .wide: "Widescreen"
        case .panorama: "Panorama"
        case .cinema: "Cinema scope"
        }
    }
}

struct PicturePanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @AppStorage("LuttyPictureShowPresets") private var showPresets = true
    @AppStorage("LuttyPictureShowAdjustments") private var showAdjustments = true

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        InspectorSection(title: "Crop Presets", symbol: "crop", expanded: Binding(
            get: {
                if case .crop = tutorials.expected { return true }
                return tutorials.expected == .applyCrop || showPresets
            },
            set: { showPresets = $0 }
        )) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 4), spacing: 7) {
                ForEach(FrameCrop.allCases) { preset in
                    let selected = workspace.activeCropPreset == preset
                    Button {
                        workspace.setCropPreset(preset)
                        if workspace.cropEditing, workspace.selection == tutorials.run?.source {
                            tutorials.perform(.crop(preset))
                        }
                    } label: {
                        VStack(spacing: 4) {
                            aspectIcon(preset)
                                .frame(height: 20)
                            Text(preset == .square ? "Square" : preset.rawValue)
                                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                                .lineLimit(1)
                                .minimumScaleFactor(0.75)
                        }
                        .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 49)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(preset.displayName)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .optionTooltip(preset.displayName, detail: preset.ratio == nil
                        ? "Reset to the source frame and drag freely."
                        : "\(preset.rawValue) aspect ratio. Drag the handles to resize while keeping this ratio.")
                    .tutorialTarget(.crop(preset), enabled: workspace.sourceSize != .zero)
                }
            }
            .disabled(workspace.selection == nil)
            if workspace.cropEditing {
                HStack {
                    LuttyIconButton(title: "Cancel Crop", systemImage: "xmark", shortcut: .cancelCrop, action: workspace.cancelCrop)
                    LuttyIconButton(title: "Apply Crop", systemImage: "checkmark", shortcut: .commitCrop, prominent: true) {
                        workspace.finishCrop()
                        if workspace.grade.crop == .square, workspace.selection == tutorials.run?.source {
                            tutorials.perform(.applyCrop)
                        }
                    }
                    .tutorialTarget(.applyCrop)
                }
            } else {
                LuttyIconButton(title: "Edit Crop", systemImage: "crop", shortcut: .crop, action: workspace.beginCrop)
                    .disabled(workspace.sourceSize == .zero)
            }
        }
        InspectorSection(title: "Picture Controls", symbol: "slider.horizontal.3", expanded: $showAdjustments) {
            HStack {
                Text("Zoom")
                Spacer()
                Text(workspace.zoom, format: .percent.precision(.fractionLength(0)))
                    .monospacedDigit().foregroundStyle(.secondary)
            }
            HStack {
                Slider(value: $workspace.zoom, in: min(1, workspace.zoom)...8) { Text("Zoom") }
                    .sliderReset("Zoom", value: $workspace.zoom, to: 1)
                    .labelsHidden()
                LuttyIconButton(title: "Fit Preview", systemImage: "arrow.up.left.and.arrow.down.right", shortcut: .zoomFit,
                                action: workspace.fit)
            }
            .disabled(workspace.cropEditing || workspace.selection == nil)

            PictureAdjustmentControls(adjustments: $workspace.grade.picture,
                                      onEditingChanged: workspace.automation.sliderEditing)
                .disabled(workspace.selection == nil)
        }
    }

    @ViewBuilder
    private func aspectIcon(_ preset: FrameCrop) -> some View {
        if let ratio = preset.ratio {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(lineWidth: 1.5)
                .frame(width: min(27, 19 * ratio), height: min(19, 27 / ratio))
        } else {
            Image(systemName: "viewfinder").font(.system(size: 18))
        }
    }
}
