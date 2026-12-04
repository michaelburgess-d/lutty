import LuttyCore
import SwiftUI

extension FrameCrop {
    var displayName: String {
        switch self {
        case .original: "Original"
        case .square: "Square"
        case .portrait: "Social portrait"
        case .landscape5x4: "Large format"
        case .classicPortrait: "Classic portrait"
        case .photoPortrait: "Photo portrait"
        case .portrait5x7: "Print portrait"
        case .vertical: "Vertical video"
        case .classic: "Classic frame"
        case .photo: "35 mm photo"
        case .wide: "Widescreen"
        case .panorama: "Panorama"
        case .cinema: "Cinema scope"
        case .custom: "Custom ratio"
        }
    }
}

struct PicturePanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var paletteJump: PaletteJumpModel
    @AppStorage("LuttyPictureShowPresets") private var showPresets = true
    @AppStorage("LuttyPictureShowGeometry") private var showGeometry = true
    @AppStorage("LuttyPictureShowPerspective") private var showPerspective = false
    @AppStorage("LuttyPictureShowAdjustments") private var showAdjustments = true
    @StateObject private var form = FormState()

    private final class FormState: ObservableObject {
        @Published var customRatioText = "16:10"
        /// The crop that the current run of geometry slider edits started from.
        var carriedCrop: CarriedCrop?
    }

    /// A run of geometry slider edits carries the crop from where the run began, so moving a slider out and
    /// back, or resetting it, returns the crop it started with instead of leaving it shrunk.
    private struct CarriedCrop {
        let asset: URL?
        let reference: CGRect
        let referenceGeometry: PictureGeometry
        /// The draft this run last produced. Any other change to the draft starts a new run.
        var rect: CGRect
        var geometry: PictureGeometry
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _paletteJump = ObservedObject(wrappedValue: workspace.paletteJump)
    }

    var body: some View {
        EnhanceBar(workspace: workspace)
        InspectorSection(title: "Crop & Framing", symbol: "crop", expanded: Binding(
            get: {
                if case .crop = tutorials.expected { return true }
                return tutorials.expected == .applyCrop || showPresets
            },
            set: { showPresets = $0 }
        )) {
            autoFrameRow
            aspectRatioGroup
            cropActions
            savedCrops
        }
        // A palette jump to Crop Presets or Auto Frame opens Crop & Framing before the inspector scrolls.
        .onChange(of: paletteJump.request?.id, initial: true) { _, _ in
            if paletteJump.request?.destination.disclosure == .pictureCrop, !showPresets { showPresets = true }
        }

        RetouchControls(workspace: workspace)

        InspectorSection(title: "Geometry", symbol: "rotate.right", expanded: $showGeometry) {
            orientationRow
            geometrySlider("Scale", value: Binding(get: { workspace.cropScale }, set: workspace.setCropScale),
                           range: 1...max(8, workspace.cropScale), step: 0.01, keyStep: 0.05,
                           readout: workspace.cropScale.formatted(.percent.precision(.fractionLength(0))),
                           resetTo: 1, detail: "Resize the delivered crop around its centre.")
                .disabled(workspace.sourceSize == .zero)
            geometrySlider("Straighten", value: geometryValue(\.straighten),
                           range: PictureGeometry.straightenRange, step: 0.1,
                           readout: String(format: "%.1f°", workspace.activeGeometry.straighten),
                           resetTo: 0, detail: "Level a tilted horizon without leaving empty corners.")
            perspectiveAndLens
        }

        // Tone and colour sliders moved to Styles as Style Controls; Picture keeps framing and the viewer zoom.
        InspectorSection(title: "Viewer", symbol: "plus.magnifyingglass", expanded: $showAdjustments) {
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

            HStack(spacing: 6) {
                Text("Exposure, color and detail are Style Controls in Styles.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                LuttyIconButton(title: "Open Style Controls", systemImage: "slider.horizontal.3",
                                detail: "Open Styles to adjust exposure, color, tone and detail.") {
                    workspace.page = .looks
                }
            }
        }
    }

    // MARK: Crop & Framing

    private var autoFrameRow: some View {
        HStack(spacing: 6) {
            LuttyIconButton(title: "Auto Frame", systemImage: "viewfinder",
                            detail: "Level, correct and recompose this picture automatically. Review the suggestion, then apply the crop.",
                            shortcut: .autoFrame, showsTitle: true) {
                workspace.runAutoFrame()
            }
            LuttyIconMenu(title: "Auto Frame Options", systemImage: "chevron.down",
                          detail: "Run a single Auto Frame step.") {
                Section("Auto Frame") {
                    Button("Level, Frame & Compose") { workspace.runAutoFrame() }
                }
                Section("Single Step") {
                    Button("Level Only") { workspace.runAutoFrame(mode: .level) }
                    Button("Frame Only") { workspace.runAutoFrame(mode: .frame) }
                    Button("Compose Only") { workspace.runAutoFrame(mode: .compose) }
                }
            }
            Spacer(minLength: 0)
        }
        .disabled(workspace.sourceSize == .zero)
        .paletteTarget(.autoFrame)
    }

    @ViewBuilder
    private var aspectRatioGroup: some View {
        let active = workspace.activeCropPreset
        HStack(spacing: 6) {
            groupLabel("Aspect Ratio")
            Spacer(minLength: 4)
            Text(activeRatioSummary)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityLabel("Current aspect ratio, \(activeRatioSummary)")
            LuttyIconButton(title: "Swap Orientation", systemImage: "rectangle.portrait.rotate",
                            detail: "Exchange portrait and landscape, keeping the crop centred.") {
                workspace.swapCropOrientation()
            }
            .disabled(workspace.selection == nil)
        }

        // Five tiles fit the narrowest inspector, so fourteen ratios take three rows.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 6)], spacing: 6) {
            ForEach(FrameCrop.allCases) { preset in
                presetTile(preset, selected: active == preset)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Aspect ratio")
        .disabled(workspace.selection == nil)
        .paletteTarget(.cropPresets)

        if active == .custom {
            customRatioRow
        }
    }

    private var activeRatioSummary: String {
        let preset = workspace.activeCropPreset
        switch preset {
        case .original, .square:
            return preset.displayName
        case .custom:
            return workspace.activeCustomCropRatio.map { "Custom · " + FrameCrop.formatRatio($0) } ?? preset.displayName
        default:
            return "\(preset.displayName) · \(preset.rawValue)"
        }
    }

    private func presetTile(_ preset: FrameCrop, selected: Bool) -> some View {
        Button {
            workspace.setCropPreset(preset)
            if preset == .custom, let ratio = workspace.activeCustomCropRatio {
                form.customRatioText = FrameCrop.formatRatio(ratio)
            }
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
                    .minimumScaleFactor(0.7)
                    .padding(.horizontal, 2)
            }
            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 49)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.ratio == nil ? preset.displayName : "\(preset.displayName), \(preset.rawValue)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(preset.displayName, detail: preset == .custom
            ? "Enter any custom width:height ratio."
            : preset.ratio == nil
                ? "Reset to the source frame and drag freely."
                : "\(preset.rawValue) aspect ratio. Drag the handles to resize while keeping this ratio.")
        .tutorialTarget(.crop(preset), enabled: workspace.sourceSize != .zero)
    }

    private var customRatioRow: some View {
        let parsed = FrameCrop.parseRatio(form.customRatioText)
        let entered = !form.customRatioText.trimmingCharacters(in: .whitespaces).isEmpty
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("Custom Ratio").font(LuttyTheme.secondaryFont)
                    .accessibilityHidden(true)
                TextField("W:H", text: $form.customRatioText)
                    .frame(width: 82)
                    .accessibilityLabel("Custom ratio, width to height")
                    .onSubmit(applyCustomRatio)
                Button("Set", action: applyCustomRatio)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .accessibilityLabel("Set custom ratio")
                    .disabled(parsed == nil)
                Spacer(minLength: 0)
            }
            Text(parsed == nil && entered ? "Enter width:height between 1:5 and 5:1, such as 16:10."
                                          : "Width:height, from 1:5 to 5:1.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(parsed == nil && entered ? Color.orange : LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .disabled(workspace.selection == nil)
        .onAppear(perform: syncCustomRatioText)
        .onChange(of: workspace.activeCustomCropRatio) { _, _ in syncCustomRatioText() }
    }

    private func applyCustomRatio() {
        if let parsed = FrameCrop.parseRatio(form.customRatioText) {
            workspace.setCustomCropRatio(parsed)
        }
    }

    /// Keeps the field in step with ratios set elsewhere: a saved crop, Auto Frame, undo or a swap.
    private func syncCustomRatioText() {
        guard let ratio = workspace.activeCustomCropRatio else { return }
        if let typed = FrameCrop.parseRatio(form.customRatioText), abs(typed - ratio) < 0.002 { return }
        form.customRatioText = FrameCrop.formatRatio(ratio)
    }

    @ViewBuilder
    private var cropActions: some View {
        let saveVariant = LuttyIconButton(title: "Save Crop for This Ratio", systemImage: "bookmark",
                                          detail: "Remember this crop for the active aspect ratio so exports at that ratio reuse it.",
                                          action: workspace.saveCurrentCropVariant)
            .disabled(workspace.activeCropPreset == .original || workspace.sourceSize == .zero)
        if workspace.cropEditing {
            HStack(spacing: 6) {
                LuttyIconButton(title: "Cancel Crop", systemImage: "xmark", detail: "Discard this crop edit.",
                                shortcut: .cancelCrop, showsTitle: true, action: workspace.cancelCrop)
                LuttyIconButton(title: "Apply Crop", systemImage: "checkmark", shortcut: .commitCrop,
                                prominent: true, showsTitle: true) {
                    workspace.finishCrop()
                    if workspace.grade.crop == .square, workspace.selection == tutorials.run?.source {
                        tutorials.perform(.applyCrop)
                    }
                }
                .tutorialTarget(.applyCrop)
                Spacer(minLength: 0)
                saveVariant
            }
            LuttyPicker("Overlay Guide", selection: $workspace.cropGuide,
                        choices: CropGuideOverlay.allCases.map { .init($0, $0.rawValue) })
                .font(LuttyTheme.secondaryFont)
        } else {
            HStack(spacing: 6) {
                LuttyIconButton(title: "Edit Crop", systemImage: "crop",
                                detail: "Drag the crop handles on the picture.",
                                shortcut: .crop, showsTitle: true, action: workspace.beginCrop)
                    .disabled(workspace.sourceSize == .zero)
                Spacer(minLength: 0)
                saveVariant
            }
        }
    }

    @ViewBuilder
    private var savedCrops: some View {
        let keys = workspace.activeCropVariants.keys.sorted()
        if !keys.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                groupLabel("Saved Crops")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(keys, id: \.self) { key in
                        chip(key, selected: false) { workspace.selectCropVariant(key) }
                            .accessibilityLabel("Saved crop, \(key)")
                            .optionTooltip("Saved \(key) Crop", detail: "Load the crop saved for this aspect ratio.")
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Saved crops")
            .disabled(workspace.sourceSize == .zero)
        }
    }

    // MARK: Geometry

    private var orientationRow: some View {
        HStack(spacing: 6) {
            LuttyIconButton(title: "Rotate Left", systemImage: "rotate.left",
                            detail: "Turn the picture 90° counter-clockwise.", shortcut: .rotateLeft) {
                workspace.turnPicture(clockwise: false)
            }
            LuttyIconButton(title: "Rotate Right", systemImage: "rotate.right",
                            detail: "Turn the picture 90° clockwise.", shortcut: .rotateRight) {
                workspace.turnPicture(clockwise: true)
            }
            LuttyIconButton(title: "Flip Horizontal", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                            detail: "Mirror the picture left to right.", shortcut: .flipHorizontal) {
                workspace.flipPicture(horizontal: true)
            }
            LuttyIconButton(title: "Flip Vertical", systemImage: "arrow.up.and.down.righttriangle.up.righttriangle.down",
                            detail: "Mirror the picture top to bottom.", shortcut: .flipVertical) {
                workspace.flipPicture(horizontal: false)
            }
            Spacer(minLength: 0)
            LuttyIconButton(title: "Reset Geometry", systemImage: "arrow.counterclockwise",
                            detail: "Clear rotation, flips, straightening, perspective and lens corrections.",
                            shortcut: .resetGeometry) {
                workspace.resetGeometry()
            }
            .disabled(workspace.activeGeometry.isIdentity)
        }
        .disabled(workspace.selection == nil)
    }

    @ViewBuilder
    private var perspectiveAndLens: some View {
        let geometry = workspace.activeGeometry
        let adjusted = geometry.hasPerspective || geometry.distortion != 0 || geometry.stretch != 1 ||
            geometry.removeVignetting || geometry.removeFringing || !geometry.rawLensCorrection
        Button { showPerspective.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: showPerspective ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 12)
                Text("Perspective & Lens").font(LuttyTheme.secondaryFont.weight(.semibold))
                Spacer(minLength: 4)
                if adjusted {
                    Text("Adjusted")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Perspective and Lens")
        .accessibilityValue((showPerspective ? "Expanded" : "Collapsed") + (adjusted ? ", adjusted" : ""))
        .accessibilityAddTraits(.isHeader)
        .optionTooltip("Perspective & Lens",
                       detail: "Keystone, lens distortion, anamorphic stretch and optical corrections.")

        if showPerspective {
            VStack(alignment: .leading, spacing: 8) {
                groupLabel("Perspective")
                geometrySlider("Vertical", accessibilityTitle: "Vertical Perspective",
                               value: geometryValue(\.vertical),
                               range: PictureGeometry.perspectiveRange, step: 0.5,
                               readout: String(format: "%.1f°", geometry.vertical),
                               resetTo: 0, detail: "Correct converging verticals when tilting the camera up or down.")
                geometrySlider("Horizontal", accessibilityTitle: "Horizontal Perspective",
                               value: geometryValue(\.horizontal),
                               range: PictureGeometry.perspectiveRange, step: 0.5,
                               readout: String(format: "%.1f°", geometry.horizontal),
                               resetTo: 0, detail: "Square off angled facades and screens.")

                groupLabel("Lens").padding(.top, 2)
                geometrySlider("Distortion", accessibilityTitle: "Lens Distortion",
                               value: geometryValue(\.distortion),
                               range: PictureGeometry.distortionRange, step: 0.01,
                               readout: geometry.distortion.formatted(.percent.precision(.fractionLength(0))),
                               resetTo: 0, detail: "Correct barrel (positive) or pincushion (negative) lens curvature.")
                geometrySlider("Anamorphic Stretch", value: geometryValue(\.stretch),
                               range: PictureGeometry.stretchRange, step: 0.01,
                               readout: String(format: "%.2f×", geometry.stretch),
                               resetTo: 1, detail: "De-squeeze anamorphic footage or fix non-square pixels.")
                HStack(spacing: 6) {
                    ForEach([1.0, 1.33, 1.5, 1.8, 2.0], id: \.self) { factor in
                        let title = factor.formatted(.number.precision(.fractionLength(0...2))) + "×"
                        chip(title, selected: abs(geometry.stretch - factor) < 0.005) {
                            setGeometry(\.stretch, to: factor)
                        }
                        .accessibilityLabel("Stretch \(title)")
                        .optionTooltip("\(title) Stretch", detail: factor == 1
                            ? "No stretch: square pixels."
                            : "De-squeeze a \(title) anamorphic lens.")
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Anamorphic stretch presets")

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Remove Optical Vignetting", isOn: workspace.geometryBoolBinding(\.removeVignetting))
                        .optionTooltip("Remove Optical Vignetting", detail: "Brighten corners darkened by the lens.")
                    Toggle("Remove Color Fringing", isOn: workspace.geometryBoolBinding(\.removeFringing))
                        .optionTooltip("Remove Color Fringing", detail: "Recolour thin purple, green or red outlines along contrast edges.")
                    if workspace.selection?.pathExtension.lowercased() == "arw" {
                        Toggle("RAW Lens Profile", isOn: workspace.geometryBoolBinding(\.rawLensCorrection))
                            .optionTooltip("RAW Lens Profile", detail: "Apply the lens correction profile embedded in this RAW file. Turn it off to see the uncorrected picture.")
                    }
                }
                .font(LuttyTheme.secondaryFont)
                .padding(.top, 2)
            }
            .padding(.leading, 18)
            .disabled(workspace.selection == nil)
        }
    }

    /// A geometry value that carries the crop with the picture as it changes.
    private func geometryValue(_ keyPath: WritableKeyPath<PictureGeometry, Double>) -> Binding<Double> {
        Binding(get: { workspace.activeGeometry[keyPath: keyPath] }, set: { setGeometry(keyPath, to: $0) })
    }

    private func setGeometry(_ keyPath: WritableKeyPath<PictureGeometry, Double>, to value: Double) {
        // Slider edits live in the crop draft: the whole picture stays in view while it moves, and Apply or
        // Cancel settles them together with the crop.
        if !workspace.cropEditing { workspace.beginCrop() }
        let draft = workspace.cropRegion
        let size = workspace.sourceSize
        guard workspace.cropEditing, size.width > 0, size.height > 0 else {
            workspace.setGeometryField(keyPath, to: value)
            return
        }
        var run: CarriedCrop
        if let current = form.carriedCrop, current.asset == workspace.selection, current.rect == draft.rect,
           current.geometry == draft.geometry {
            run = current
        } else {
            run = CarriedCrop(asset: workspace.selection, reference: draft.rect, referenceGeometry: draft.geometry,
                              rect: draft.rect, geometry: draft.geometry)
        }
        workspace.setGeometryField(keyPath, to: value)
        let source = CGRect(origin: .zero, size: size)
        let carried = PictureFraming(source: source, geometry: draft.geometry)
            .carry(run.reference, from: PictureFraming(source: source, geometry: run.referenceGeometry),
                   keepingAspect: workspace.cropAspectLocked)
        if carried != draft.rect { draft.rect = carried }
        run.rect = draft.rect
        run.geometry = draft.geometry
        form.carriedCrop = run
    }

    // MARK: Shared pieces

    private func groupLabel(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background { LuttyTheme.optionSurface(selected: selected) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func geometrySlider(_ title: String, accessibilityTitle: String? = nil, value: Binding<Double>,
                                range: ClosedRange<Double>, step: Double, keyStep: Double? = nil,
                                readout: String, resetTo defaultValue: Double, detail: String) -> some View {
        let name = accessibilityTitle ?? title
        let nudge = keyStep ?? step
        let position = Binding {
            value.wrappedValue
        } set: { proposed in
            let steps = ((proposed - range.lowerBound) / step).rounded()
            let next = min(range.upperBound, max(range.lowerBound, range.lowerBound + steps * step))
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Text(title).font(LuttyTheme.secondaryFont)
                Spacer()
                Text(readout).font(LuttyTheme.secondaryFont.monospacedDigit()).foregroundStyle(.secondary)
            }
            // The slider itself carries the name and value.
            .accessibilityHidden(true)
            Slider(value: position, in: range, label: { Text(name) }, onEditingChanged: { editing in
                workspace.geometryDragging = editing
                workspace.automation.sliderEditing(editing)
            })
            .labelsHidden()
            .accessibilityValue(readout)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: position.wrappedValue += nudge
                case .decrement: position.wrappedValue -= nudge
                @unknown default: break
                }
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                switch press.key {
                case .rightArrow, .upArrow: position.wrappedValue += nudge
                case .leftArrow, .downArrow: position.wrappedValue -= nudge
                case .home: position.wrappedValue = range.lowerBound
                case .end: position.wrappedValue = range.upperBound
                default: return .ignored
                }
                return .handled
            }
            .sliderReset(name, value: value, to: defaultValue, onReset: { workspace.geometryDragging = false })
        }
        .optionTooltip(name, detail: detail)
        .disabled(workspace.selection == nil)
    }

    @ViewBuilder
    private func aspectIcon(_ preset: FrameCrop) -> some View {
        if let ratio = preset.ratio {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(lineWidth: 1.5)
                .frame(width: min(27, 19 * ratio), height: min(19, 27 / ratio))
        } else if preset == .custom {
            Image(systemName: "aspectratio").font(.system(size: 16))
        } else {
            Image(systemName: "viewfinder").font(.system(size: 18))
        }
    }
}
