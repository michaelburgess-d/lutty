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
    /// Runs Auto for one control, from its pill or context menu. Nil hides the per-control Auto actions.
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
    /// PICTURE tutorials (round 2): marks the Light and Colour groups for the `adjust-light` and `adjust-colour`
    /// tutorial steps. Only Styles › Look's Whole Picture Adjustments sets it; the marker never changes per instance.
    var marksTutorialGroups = false
    /// Where selective colours and the brightness curve can be changed: the open picture, or one of its local masks.
    var colourTarget: (workspace: Workspace, layerID: UUID?)? = nil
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

            LuttyDisclosure("Light", id: "styles.controls.light", detail: lightDetail, level: .group) {
                twoColumnGrid {
                    // Adjustment layers render display-referred (Rec.709), so their Exposure reads in EV
                    // only — a camera ISO equivalent would misdescribe a local adjustment.
                    slider((isShotDelta || isVideo || mode == .adjustmentLayer) ? "Exposure" : "Exposure", value: $adjustments.exposure,
                           control: .exposure, scale: .exposure, step: 0.05, keyStep: 0.1,
                           readout: exposureReadout, auto: .exposure,
                           palette: .exposure,
                           detail: isShotDelta
                               ? "Shot offset in stops (0 keeps the clip value). Adjusts exposure on top of the clip."
                               : (isVideo || mode == .adjustmentLayer)
                                   ? "Adjusts digital exposure in stops."
                                   : "Adjusts digital exposure in stops, equal to ISO \(adjustments.isoEquivalent) relative to ISO 100.")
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
                           detail: "Deepens the darkest tones toward black, or lifts them for a faded look, leaving midtones and highlights alone.")
                }
                if let colourTarget {
                    BrightnessCurveEditor(curve: $adjustments.curve, onEditingChanged: onEditingChanged)
                    // It measures the finished picture, so it is not repeated for each local mask.
                    if colourTarget.layerID == nil { ExposureCheckControls(workspace: colourTarget.workspace) }
                }
            }
            .resetAction(title: "Reset Light",
                         detail: "Resets Exposure, Brilliance, Contrast, Highlights, Shadows, Black Point and the brightness curve to neutral. ⌘Z restores them.",
                         target: "neutral",
                         disabled: !adjustments.hasLightAdjustments) {
                resetGroup(.light)
            }
            .tutorialTarget(marksTutorialGroups ? .adjustLight : nil)

            LuttyDisclosure("Colour", id: "styles.controls.color", detail: colorDetail, level: .group) {
                twoColumnGrid {
                    slider("Saturation", value: $adjustments.saturation, control: .saturation,
                           palette: .saturation,
                           detail: "Changes the intensity of all colours.")
                    slider("Vibrance", value: $adjustments.vibrance, control: .vibrance, auto: .vibrance,
                           palette: .vibrance,
                           detail: "Changes the intensity of muted colours while leaving already vivid colours alone.")
                    slider("Warmth", value: $adjustments.warmth, control: .warmth, auto: .warmth,
                           palette: .warmth, accent: LuttyTheme.warning,
                           detail: "Shifts the colour balance toward blue or amber.")
                    slider("Tint", value: $adjustments.tint, control: .tint, auto: .tint,
                           palette: .tint, accent: LuttyTheme.success,
                           detail: "Shifts the colour balance toward green or magenta.")
                }
                if let colourTarget {
                    ColourChangeControls(workspace: colourTarget.workspace, layerID: colourTarget.layerID,
                                         colours: $adjustments.colours, onEditingChanged: onEditingChanged)
                }
            }
            .resetAction(title: "Reset Colour",
                         detail: "Resets Saturation, Vibrance, Warmth and Tint to neutral, and removes the picked colours. ⌘Z restores them.",
                         target: "neutral",
                         disabled: !adjustments.hasColorAdjustments) {
                resetGroup(.color)
            }
            .tutorialTarget(marksTutorialGroups ? .adjustColour : nil)

            if !isShotDelta {
                LuttyDisclosure("Colour Balance", id: "styles.controls.rgb", detail: rgbDetail, level: .group) {
                    TonalRGBControls(rgb: $adjustments.rgb, onEditingChanged: onEditingChanged, onResetRGB: onResetRGB)
                        .paletteTarget(paletteAnchors ? .tonalRGB : nil)
                }
                .resetAction(title: "Reset Colour Balance",
                             detail: "Resets Shadows, Midtones, Highlights and All to neutral. ⌘Z restores them.",
                             disabled: adjustments.rgb.isIdentity) {
                    if let onResetRGB {
                        onResetRGB(nil, nil)
                    } else {
                        onEditingChanged(true)
                        adjustments.rgb.resetAll()
                        onEditingChanged(false)
                    }
                }
            }

            LuttyDisclosure("Detail", id: "styles.controls.detail", detail: detailDetail, level: .group) {
                twoColumnGrid {
                    slider("Definition", value: $adjustments.definition, control: .definition, scale: .amount,
                           palette: .definition,
                           detail: "Adds local contrast to midtones without clipping blacks or whites.")
                    slider("Noise Reduction", value: $adjustments.noiseReduction, control: .noiseReduction, scale: .amount,
                           palette: .noiseReduction,
                           detail: "Smooths grain and colour noise.")
                    slider("Sharpness", value: $adjustments.sharpness, control: .sharpness, scale: .amount,
                           palette: .sharpness,
                           detail: "Brings out fine edges and detail.")
                    if mode != .adjustmentLayer {
                        slider("Vignette", value: $adjustments.vignette, control: .vignette, scale: .amount,
                               palette: .vignette,
                               detail: "Darkens the picture toward its edges.")
                    }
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
            onEditingChanged(true)
            adjustments = next
            onEditingChanged(false)
        }
    }

    private var lightDetail: String? {
        adjustedDetail([
            adjustments.exposure, adjustments.brilliance, adjustments.contrast,
            adjustments.highlights, adjustments.shadows, adjustments.blackPoint,
        ], others: adjustments.hasBrightnessCurve ? 1 : 0)
    }

    private var colorDetail: String? {
        adjustedDetail([
            adjustments.saturation, adjustments.vibrance, adjustments.warmth, adjustments.tint,
        ], others: adjustments.colours.filter { !$0.isIdentity }.count)
    }

    private var rgbDetail: String? {
        let count = TonalRGBRange.allCases.filter { adjustments.rgb.hasAdjustments(in: $0) }.count
        guard count > 0 else { return nil }
        return count == 1 ? "Adjusted" : "\(count) adjusted"
    }

    private var detailDetail: String? {
        var values = [adjustments.definition, adjustments.noiseReduction, adjustments.sharpness]
        if mode != .adjustmentLayer { values.append(adjustments.vignette) }
        let count = values.filter { $0 != 0 }.count
        guard count > 0 else { return nil }
        let base = count == 1 ? "Adjusted" : "\(count) adjusted"
        return isShotDelta ? "Shot · \(base)" : base
    }

    private func adjustedDetail(_ values: [Double], others: Int = 0) -> String? {
        let count = values.filter { $0 != 0 }.count + others
        guard count > 0 else { return nil }
        let base = count == 1 ? "Adjusted" : "\(count) adjusted"
        return isShotDelta ? "Shot · \(base)" : base
    }

    private var isShotDelta: Bool { mode == .shotDelta }

    private var exposureReadout: String {
        let stops = adjustments.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
            .precision(.fractionLength(1...2)))
        return "\(stops) EV"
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

    private func twoColumnGrid<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let columns = [
            GridItem(.flexible(minimum: 120), spacing: 7, alignment: .top),
            GridItem(.flexible(minimum: 120), spacing: 7, alignment: .top),
        ]
        return LazyVGrid(columns: columns, spacing: 7, content: content)
    }

    private func slider(_ title: String, value: Binding<Double>, control: ShotPictureDelta.Control,
                        scale baseScale: StyleControlScale = .bipolar,
                        step: Double = 0.01, keyStep: Double? = nil, readout: String? = nil,
                        auto: StyleAutoControl? = nil, palette: PaletteDestination,
                        accent: Color? = nil, detail baseDetail: String) -> some View {
        let scale = draggedScales.scales[palette] ?? resolvedScale(for: baseScale, value: value.wrappedValue)
        let detail: String
        if isShotDelta && readout == nil {
            let prefix = baseScale == .amount ? "Shot offset (result 0–100%). " : "Shot offset (0 keeps clip). "
            detail = prefix + baseDetail
        } else {
            detail = baseDetail
        }
        let displayValue = readout ?? percentReadout(value.wrappedValue)
        let note = auto.flatMap { autoNotes[$0] }
        let runAuto: (() -> Void)? = {
            guard let auto, let onAuto else { return nil }
            return { onAuto(auto) }
        }()
        // The control reports one began and one ended around this, so the reset is one undo step.
        let reset = {
            draggedScales.scales.removeValue(forKey: palette)
            if let onResetControl {
                onResetControl(control, title)
            } else {
                value.wrappedValue = scale.neutral
            }
        }

        return LuttyScrubberPill(
            title: title,
            value: value,
            scale: scale,
            step: step,
            keyStep: keyStep ?? step,
            displayValue: displayValue,
            accent: accent ?? LuttyTheme.railAccent(for: .looks),
            isBipolar: baseScale != .amount || isShotDelta,
            onAuto: runAuto,
            onEditingChanged: { editing in
                if editing {
                    draggedScales.scales[palette] = scale
                } else {
                    draggedScales.scales.removeValue(forKey: palette)
                }
                onEditingChanged(editing)
            },
            onReset: reset
        )
        .contextMenu {
            if let auto, let runAuto {
                Button("Auto \(auto.title)", action: runAuto)
            }
            Button("Reset \(title)") {
                onEditingChanged(true)
                reset()
                onEditingChanged(false)
            }
            .disabled(value.wrappedValue == scale.neutral)
        }
        .optionTooltip(title, detail: sliderTooltip(base: detail, note: note))
        .paletteTarget(paletteAnchors ? palette : nil)
    }

    private func sliderTooltip(base: String, note: String?) -> String {
        let help = isShotDelta ? base : base + "\nDrag with ⌥ or ⇧ for fine movement, or double-click to reset."
        return note.map { help + "\n\nAuto Adjust: " + $0 } ?? help
    }
}
