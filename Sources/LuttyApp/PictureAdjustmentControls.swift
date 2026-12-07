import AppKit
import LuttyCore
import SwiftUI

/// The Style Controls sliders. Travel is finer near neutral and faster toward the ends (`StyleControlScale`);
/// the saved values keep their units, increments and reset values.
struct PictureAdjustmentControls: View {
    /// `.clip` edits the clip's own values. `.shotDelta` edits one shot's additive offsets (Plan 30): every control
    /// is centred on 0, reads as a signed change, and widens its travel when a stored offset is past the usual ends.
    /// `.adjustmentLayer` edits a local adjustment brush/layer (Plan 33): omits Vignette and notes post-render order on scene sources.
    enum Mode: Equatable, Sendable {
        case clip, shotDelta, adjustmentLayer
    }

    @Binding var adjustments: PictureAdjustments
    var onEditingChanged: (Bool) -> Void = { _ in }
    /// Runs Auto for one control from its context menu. Nil hides the per-control Auto actions.
    var onAuto: ((StyleAutoControl) -> Void)?
    /// Why Auto chose each value, appended to the control's tooltip.
    var autoNotes: [StyleAutoControl: String] = [:]
    /// Marks each slider for command palette jumps. Only the Styles tab sets it, so Batch's copy adds no anchors.
    var paletteAnchors = false
    var mode: Mode = .clip
    var headerTitle: String = "Tone and Detail"
    var resetTitle: String = "Reset Adjustments"
    var showsHeader = true
    var showsHeaderReset = true
    /// Replaces the header reset, for a caller that records the reset as its own step.
    var onResetAll: (() -> Void)? = nil
    /// Overrides per-slider reset so shot mode records a discrete Undo step instead of coalescing.
    var onResetControl: ((ShotPictureDelta.Control, String) -> Void)? = nil
    /// Overrides tonal RGB reset actions (channel, range, or all) so they record a discrete Undo step.
    var onResetRGB: ((_ range: TonalRGBRange?, _ channel: TonalRGBChannel?) -> Void)? = nil
    /// Overrides Light / Color / Detail group resets so every mode records a discrete Undo step.
    var onResetGroup: ((PictureAdjustmentGroup) -> Void)? = nil
    /// True when the source renders scene light before tone rendering (Log or Lutty Scene RAW), so an adjustment layer notes its stage.
    var rendersScene = false
    /// True when editing a video clip (`UX-055`): shows `"Exposure"` in EV only, reserving `"Exposure / ISO"` for stills.
    var isVideo = false
    /// The control that takes the arrow keys. An AppKit slider only takes keyboard focus when Full Keyboard Access
    /// is on, so a click on a slider or its title focuses the control's row here instead.
    @FocusState private var focusedControl: PaletteDestination?
    /// Latches widened slider scales for the duration of a drag gesture so crossing ±1 or ±4 EV never jumps the knob.
    /// Uses `@StateObject` rather than `@State`, since Command Line Tools builds omit Xcode's `SwiftUIMacros` plugin.
    @StateObject private var draggedScales = DraggedScaleState()
    @ObservedObject private var settings = LuttySettings.shared
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.luttyCaptureSession) private var captureSession

    @MainActor
    private final class DraggedScaleState: ObservableObject {
        @Published var scales: [PaletteDestination: StyleControlScale] = [:]
    }

    var body: some View {
        let isNeutral = (mode == .adjustmentLayer ? adjustments.withoutVignette : adjustments) == PictureAdjustments()
        LazyVStack(alignment: .leading, spacing: 10) {
            if showsHeader && mode != .adjustmentLayer {
                HStack {
                    // A label inside the Adjustments section, not a section of its own.
                    Text(headerTitle).font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    if showsHeaderReset && !isNeutral {
                        LuttyResetButton(
                            title: resetTitle,
                            target: "neutral",
                            undoable: true
                        ) {
                            if let onResetAll { onResetAll() } else { adjustments = PictureAdjustments() }
                        }
                    }
                }
            }

            if mode == .adjustmentLayer && rendersScene {
                Text("Applies after scene tone rendering.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            LuttyDisclosure("Light", id: "styles.controls.light", detail: lightDetail, level: .group) {
                slider((isShotDelta || isVideo) ? "Exposure" : "Exposure / ISO", value: $adjustments.exposure,
                       control: .exposure, scale: .exposure, step: 0.05, keyStep: 0.1,
                       readout: exposureReadout, auto: .exposure,
                       palette: .exposure,
                       detail: isShotDelta
                           ? "Shot offset in stops (0 keeps the clip value). Adjusts exposure on top of the clip."
                           : isVideo
                               ? "Adjusts digital exposure in stops."
                               : "Adjusts digital exposure in stops. ISO is an equivalent relative to ISO 100.")
                slider("Brilliance", value: $adjustments.brilliance, control: .brilliance, auto: .brilliance,
                       palette: .brilliance,
                       detail: "Lifts midtones and softens bright areas.")
                slider("Contrast", value: $adjustments.contrast, control: .contrast, auto: .contrast,
                       palette: .contrast,
                       detail: "Changes the separation between dark and light tones.")
                slider("Highlights", value: $adjustments.highlights, control: .highlights, auto: .highlights,
                       palette: .highlights,
                       detail: "Adjusts the brightest tones.")
                slider("Shadows", value: $adjustments.shadows, control: .shadows, auto: .shadows,
                       palette: .shadows,
                       detail: "Adjusts the darkest tones.")
                slider("Black Point", value: $adjustments.blackPoint, control: .blackPoint, auto: .blackPoint,
                       palette: .blackPoint,
                       detail: "Deepens the darkest tones toward black, or lifts them for a faded look. Midtones and highlights stay put.")
            }
            .resetAction(title: "Reset Light",
                         detail: "Resets Exposure, Brilliance, Contrast, Highlights, Shadows and Black Point to neutral. ⌘Z restores them.",
                         target: "neutral",
                         disabled: !adjustments.hasLightAdjustments) {
                resetGroup(.light)
            }

            LuttyDisclosure("Colour", id: "styles.controls.color", detail: colorDetail, level: .group) {
                slider("Saturation", value: $adjustments.saturation, control: .saturation,
                       palette: .saturation,
                       detail: "Changes the intensity of all colours.")
                slider("Vibrance", value: $adjustments.vibrance, control: .vibrance, auto: .vibrance,
                       palette: .vibrance,
                       detail: "Changes the intensity of muted colours while leaving already vivid colours alone.")
                slider("Warmth", value: $adjustments.warmth, control: .warmth, auto: .warmth,
                       palette: .warmth,
                       detail: "Shifts the colour balance toward blue or amber.")
                slider("Tint", value: $adjustments.tint, control: .tint, auto: .tint,
                       palette: .tint,
                       detail: "Shifts the colour balance toward green or magenta.")
            }
            .resetAction(title: "Reset Colour",
                         detail: "Resets Saturation, Vibrance, Warmth and Tint to neutral. ⌘Z restores them.",
                         target: "neutral",
                         disabled: !adjustments.hasColorAdjustments) {
                resetGroup(.color)
            }

            if !isShotDelta {
                LuttyDisclosure("RGB", id: "styles.controls.rgb", detail: rgbDetail, level: .group) {
                    TonalRGBControls(rgb: $adjustments.rgb, onEditingChanged: onEditingChanged, onResetRGB: onResetRGB)
                        .paletteTarget(paletteAnchors ? .tonalRGB : nil)
                }
                .resetAction(title: "Reset All Ranges",
                             detail: "Resets All, Shadows, Midtones and Highlights RGB to neutral. ⌘Z restores it.",
                             disabled: adjustments.rgb.isIdentity) {
                    onEditingChanged(false)
                    if let onResetRGB {
                        onResetRGB(nil, nil)
                    } else {
                        adjustments.rgb.resetAll()
                    }
                }
            }

            LuttyDisclosure("Detail", id: "styles.controls.detail", detail: detailDetail, level: .group) {
                slider("Definition", value: $adjustments.definition, control: .definition, scale: .amount,
                       palette: .definition,
                       detail: "Adds local contrast to midtones without clipping blacks or whites.")
                VStack(alignment: .leading, spacing: 4) {
                    if isVideo && mode == .clip {
                        temporalNoiseReductionControls
                    }
                    slider("Noise Reduction", value: $adjustments.noiseReduction, control: .noiseReduction, scale: .amount,
                           palette: .noiseReduction,
                           detail: "Smooths grain and colour noise.")
                }
                slider("Sharpness", value: $adjustments.sharpness, control: .sharpness, scale: .amount,
                       palette: .sharpness,
                       detail: "Brings out fine edges and detail.")
                if mode != .adjustmentLayer {
                    slider("Vignette", value: $adjustments.vignette, control: .vignette, scale: .amount,
                           palette: .vignette,
                           detail: "Darkens the picture toward its edges.")
                }
            }
            .resetAction(title: "Reset Detail",
                         detail: mode == .adjustmentLayer
                             ? "Resets Definition, Noise Reduction and Sharpness to neutral. ⌘Z restores them."
                             : "Resets Definition, Noise Reduction, Sharpness and Vignette to neutral. ⌘Z restores them.",
                         target: "neutral",
                         disabled: !adjustments.hasDetailAdjustments(includeVignette: mode != .adjustmentLayer)) {
                resetGroup(.detail)
            }
        }
        .paletteScrollContainer(paletteAnchors ? .styleControls : nil)
        .onAppear { seedAdjustmentGroupsIfNeeded() }
        .onChange(of: settings.sectionCommand) { _, command in
            if command?.action == .reset { seedAdjustmentGroupsIfNeeded() }
        }
        .onChange(of: mode) { _, _ in draggedScales.scales.removeAll() }
    }

    /// Tiers the Adjustments slider groups on first visit and after Reset UI (`UX-055`, Plan 100): only Light starts
    /// open while Colour, RGB and Detail stay collapsed. Once any group has a saved choice, the user's state wins.
    private func seedAdjustmentGroupsIfNeeded() {
        guard !captureSession else { return }
        let groupIDs = ["styles.controls.light", "styles.controls.color", "styles.controls.rgb", "styles.controls.detail"]
        let saved = settings.collapsedSections.union(settings.expandedSections)
        guard !groupIDs.contains(where: { saved.contains($0) }) else { return }
        settings.setSections(["styles.controls.light"], expanded: true)
    }

    private func resetGroup(_ group: PictureAdjustmentGroup) {
        onEditingChanged(false)
        draggedScales.scales.removeAll()
        if let onResetGroup {
            onResetGroup(group)
        } else {
            var next = adjustments
            switch group {
            case .light: next.resetLight()
            case .color: next.resetColor()
            case .detail: next.resetDetail(includeVignette: mode != .adjustmentLayer)
            }
            adjustments = next
            onEditingChanged(false)
        }
    }

    @ViewBuilder
    private var temporalNoiseReductionControls: some View {
        let available = FrameFXSupport.capabilities.temporalDenoise.available
        let selection: Binding<Bool> = available
            ? Binding(
                get: { adjustments.temporalNoiseReduction },
                set: { next in
                    guard adjustments.temporalNoiseReduction != next else { return }
                    onEditingChanged(false)
                    adjustments.temporalNoiseReduction = next
                }
            )
            : .constant(false)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Spacer(minLength: 0)
                Picker("Noise reduction mode", selection: selection) {
                    Text("Spatial").tag(false)
                    Text("Temporal").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .disabled(!available)
                .accessibilityLabel("Noise reduction mode")
                .optionTooltip(
                    "Noise Reduction",
                    detail: available
                        ? "Temporal compares neighboring frames to remove video noise without softening static detail. On-device."
                        : "Requires macOS 26 on Apple silicon. Using Spatial noise reduction."
                )
            }
            if !available {
                Text("Requires macOS 26 on Apple silicon. Using Spatial noise reduction.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var lightDetail: String? {
        adjustedDetail([
            adjustments.exposure, adjustments.brilliance, adjustments.contrast,
            adjustments.highlights, adjustments.shadows, adjustments.blackPoint,
        ])
    }

    private var colorDetail: String? {
        adjustedDetail([
            adjustments.saturation, adjustments.vibrance, adjustments.warmth, adjustments.tint,
        ])
    }

    private var rgbDetail: String? {
        let count = TonalRGBRange.allCases.filter { adjustments.rgb.hasAdjustments(in: $0) }.count
        guard count > 0 else { return nil }
        return count == 1 ? "Adjusted" : "\(count) adjusted"
    }

    private var detailDetail: String? {
        var values = [adjustments.definition, adjustments.noiseReduction, adjustments.sharpness]
        if mode != .adjustmentLayer { values.append(adjustments.vignette) }
        var count = values.filter { $0 != 0 }.count
        if mode == .clip && adjustments.temporalNoiseReduction { count += 1 }
        guard count > 0 else { return nil }
        let base = count == 1 ? "Adjusted" : "\(count) adjusted"
        return isShotDelta ? "Shot · \(base)" : base
    }

    private func adjustedDetail(_ values: [Double]) -> String? {
        let count = values.filter { $0 != 0 }.count
        guard count > 0 else { return nil }
        let base = count == 1 ? "Adjusted" : "\(count) adjusted"
        return isShotDelta ? "Shot · \(base)" : base
    }

    private var isShotDelta: Bool { mode == .shotDelta }

    private var exposureReadout: String {
        let stops = adjustments.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
            .precision(.fractionLength(1...2)))
        return (isShotDelta || isVideo) ? "\(stops) EV" : "\(stops) EV · ISO \(adjustments.isoEquivalent)"
    }

    /// Resolves the active slider scale for a control. Shot offsets centre 0–1 amounts on `.bipolar` (-1...1, never
    /// widened to -2...2), widen bipolar controls to ±2 when stored offsets exceed ±1, and widen Exposure to ±8 EV.
    private func resolvedScale(for clipScale: StyleControlScale, value: Double) -> StyleControlScale {
        guard isShotDelta else { return clipScale }
        if clipScale == .exposure {
            return abs(value) > StyleControlScale.exposure.range.upperBound
                ? StyleControlScale(range: -8...8) : .exposure
        }
        if clipScale == .amount {
            return .bipolar
        }
        return abs(value) > 1 ? StyleControlScale(range: -2...2) : .bipolar
    }

    private func percentReadout(_ value: Double) -> String {
        isShotDelta
            ? value.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
            : value.formatted(.percent.precision(.fractionLength(0)))
    }

    private func slider(_ title: String, value: Binding<Double>, control: ShotPictureDelta.Control,
                        scale baseScale: StyleControlScale = .bipolar,
                        step: Double = 0.01, keyStep: Double? = nil, readout: String? = nil,
                        auto: StyleAutoControl? = nil, palette: PaletteDestination, detail baseDetail: String) -> some View {
        let scale = draggedScales.scales[palette] ?? resolvedScale(for: baseScale, value: value.wrappedValue)
        let detail: String
        if isShotDelta && readout == nil {
            let prefix = baseScale == .amount ? "Shot offset (result 0–100%). " : "Shot offset (0 keeps clip). "
            detail = prefix + baseDetail
        } else {
            detail = baseDetail
        }
        let displayValue = readout ?? percentReadout(value.wrappedValue)
        let hasOffset = isShotDelta && value.wrappedValue != 0
        let nudge = keyStep ?? step
        // Native stepped sliders take substantially longer to lay out on macOS. Keep the native continuous
        // control on the reshaped position and save the value on the control's increment grid.
        let position = Binding {
            scale.position(forValue: value.wrappedValue)
        } set: { proposed in
            let next = scale.snapped(scale.value(forPosition: proposed), step: step)
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        // Keys and accessibility actions move in value units, so one press is always one increment.
        let move: (Int) -> Void = { steps in
            let next = scale.nudged(value.wrappedValue, by: steps, step: nudge)
            if next != value.wrappedValue { value.wrappedValue = next }
        }
        let note = auto.flatMap { autoNotes[$0] }
        let runAuto: (() -> Void)? = {
            guard let auto, let onAuto else { return nil }
            return { onAuto(auto) }
        }()
        let reset = {
            onEditingChanged(false)
            draggedScales.scales.removeValue(forKey: palette)
            if let onResetControl {
                onResetControl(control, title)
            } else {
                value.wrappedValue = scale.neutral
                onEditingChanged(false)
            }
        }
        let resetBinding = Binding(get: { value.wrappedValue }, set: { _ in reset() })
        let focused = focusedControl == palette
        let fullKeyboardAccess = NSApp.isFullKeyboardAccessEnabled
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Text(title).font(LuttyTheme.secondaryFont)
                    .foregroundStyle(focused && !fullKeyboardAccess ? LuttyTheme.accent : LuttyTheme.primary)
                Spacer()
                Text(displayValue)
                    .font(LuttyTheme.secondaryFont.monospacedDigit().weight(hasOffset ? .semibold : .regular))
                    .foregroundStyle(hasOffset ? LuttyTheme.primary : LuttyTheme.secondary)
            }
            .opacity(isEnabled ? 1 : LuttyTheme.disabledOpacity)
            // The gap above the slider belongs to the title, so no point between them misses both.
            .padding(.bottom, 2)
            .contentShape(Rectangle())
            .overlay {
                // Click focuses the row for arrow keys; double-click resets to neutral (`UX-055`).
                StyleTilePointer(single: { _ in focusedControl = palette }, double: { reset() })
                    .accessibilityHidden(true)
            }
            Slider(value: position, in: scale.range, label: { Text(title) }, onEditingChanged: { editing in
                if editing {
                    focusedControl = palette
                    draggedScales.scales[palette] = scale
                } else {
                    draggedScales.scales.removeValue(forKey: palette)
                }
                onEditingChanged(editing)
            })
                .labelsHidden()
                .accessibilityValue(displayValue)
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: move(1)
                    case .decrement: move(-1)
                    @unknown default: break
                    }
                }
                .accessibilityAction(named: "Reset \(title)", reset)
                .modifier(OptionalAccessibilityAction(name: runAuto == nil ? nil : "Auto \(title)", action: runAuto))
                // The row below takes keyboard focus, so the slider is not a second stop with its own arrow steps.
                .focusable(false)
                .sliderReset(title, value: resetBinding, to: scale.neutral,
                             defaultLabel: control == .exposure ? "0 EV" : "0%",
                             undoable: true)
        }
        .contentShape(Rectangle())
        .focusable(interactions: .edit)
        .focused($focusedControl, equals: palette)
        // Without Full Keyboard Access the system ring would appear on every drag; the accent title shows focus.
        .focusEffectDisabled(!fullKeyboardAccess)
        .onKeyPress(phases: [.down, .repeat]) { press in
            let steps = press.modifiers.contains(.shift) ? 10 : 1
            switch press.key {
            case .rightArrow, .upArrow: move(steps)
            case .leftArrow, .downArrow: move(-steps)
            case .home: value.wrappedValue = scale.range.lowerBound
            case .end: value.wrappedValue = scale.range.upperBound
            default: return .ignored
            }
            // Like the other sliders, a run of key presses settles into one recorded step after a pause.
            return .handled
        }
        .contextMenu {
            if let auto, let runAuto {
                Button("Auto \(auto.title)", action: runAuto)
            }
            Button("Reset \(title)", action: reset)
                .disabled(value.wrappedValue == scale.neutral)
        }
        .optionTooltip(title, detail: sliderTooltip(base: detail, control: control, auto: auto, hasAuto: runAuto != nil, note: note))
        .paletteTarget(paletteAnchors ? palette : nil)
    }

    private func sliderTooltip(
        base: String,
        control: ShotPictureDelta.Control,
        auto: StyleAutoControl?,
        hasAuto: Bool,
        note: String?
    ) -> String {
        let keyHint = control == .exposure
            ? "Arrow keys: 0.1 EV · Shift-arrow: 1 EV · Double-click label resets."
            : "Arrow keys: 1% · Shift-arrow: 10% · Double-click label resets."
        let autoHint = (hasAuto && auto != nil) ? " Right-click for Auto \(auto!.title)." : ""
        let combined = "\(base)\n\(keyHint)\(autoHint)"
        return note.map { combined + "\n\nAuto Adjust: " + $0 } ?? combined
    }
}

/// Adds a named VoiceOver action only when there is one to run.
private struct OptionalAccessibilityAction: ViewModifier {
    let name: String?
    let action: (() -> Void)?

    func body(content: Content) -> some View {
        if let name, let action {
            content.accessibilityAction(named: name, action)
        } else {
            content
        }
    }
}
