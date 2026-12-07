import Foundation
import LuttyCore
import SwiftUI

/// How a saved custom adjustment style is applied from Style Library.
enum CustomStyleApplyMode {
    case only
    case stack
    case brush
    case brushOut
}

/// Custom adjustment brushes, Move Adjustments to Brush, and saved Custom Styles (Plan 33).
@MainActor
extension Workspace {
    /// The selected style layer, including a legacy `grade.look` row represented by `originalStyleID`.
    var selectedStyleLayerDecision: StyleLayerDecision? {
        guard let selectedStyleLayer else { return nil }
        return displayedStyleLayers.wrappedValue.first { $0.id == selectedStyleLayer }
    }

    /// The selected style layer when it is an adjustment layer; nil when Whole Image or a LUT layer is selected.
    var selectedAdjustmentLayer: StyleLayerDecision? {
        guard let selectedStyleLayer else { return nil }
        return grade.styleLayers.first { $0.id == selectedStyleLayer && $0.isAdjustmentLayer }
    }

    var isEditingAdjustmentLayer: Bool {
        selectedAdjustmentLayer != nil
    }

    /// True while the Styles inspector is actively targeting a layer with brush painting enabled,
    /// matching `StyleMaskSection` and `StyleBrushToolBlock` even while `sourceSize == .zero`.
    var isStyleBrushTargetActive: Bool {
        page == .looks && styleBrush.enabled && selectedStyleLayerDecision != nil
    }

    /// True when the pinned Styles target bar should appear (`UX-049`): only when there is a target choice
    /// (at least one adjustment layer or multiple shots / active shot offsets) or while brush painting.
    var showsStylesTargetHeader: Bool {
        isStyleBrushTargetActive
            || grade.styleLayers.contains(where: \.isAdjustmentLayer)
            || shotPictureShots.count > 1
            || isEditingShotPicture
    }

    /// Adjustment layers in top-first display order for the Styles target switcher menu (`UX-049`).
    var adjustmentLayersTopFirst: [StyleLayerDecision] {
        grade.styleLayers.filter(\.isAdjustmentLayer).reversed()
    }

    /// Switches Adjustments to a specific adjustment layer from the pinned target menu (`UX-049`).
    func selectAdjustmentTarget(_ id: UUID) {
        endBrushing()
        if isEditingShotPicture {
            pictureEditScope = .clip
        }
        selectStyleLayer(id)
    }

    /// Switches Adjustments to the active shot under the playhead from the pinned target menu (`UX-049`).
    func selectShotOffsetsTarget() {
        endBrushing()
        if isEditingAdjustmentLayer {
            selectedStyleLayer = nil
        }
        pictureEditScope = .shot
    }

    /// Stops brush painting cleanly, restoring the user's prior mask overlay mode (`UX-057`).
    func endBrushing() {
        StylesBrushConflictNotice.shared.clear()
        let wasBrushing = styleBrush.enabled
        if wasBrushing {
            styleBrush.enabled = false
        }
        endBrushOverlayDefault()
        if wasBrushing {
            viewerRedraw.send()
        }
    }

    /// Concise title for the pinned target bar at the top of the Styles inspector.
    var editingTargetTitle: String {
        if isStyleBrushTargetActive, let layer = selectedStyleLayerDecision {
            return layer.name
        }
        if let layer = selectedAdjustmentLayer {
            return layer.name
        }
        if isEditingShotPicture {
            if let shot = activeShotPictureShot {
                return "Shot \(shot.index) Offsets"
            }
            return "Shot Offsets"
        }
        return "Whole Image"
    }

    /// Leading SF Symbol representing the current editing target in the Styles target bar.
    var editingTargetSymbol: String {
        if isStyleBrushTargetActive {
            return "paintbrush.pointed.fill"
        }
        if isEditingAdjustmentLayer {
            return "slider.horizontal.3"
        }
        if isEditingShotPicture {
            return "film"
        }
        return "circle.lefthalf.filled"
    }

    /// Steps the active style brush diameter by `steps * 0.01` (1% of the picture's shorter side),
    /// clamped to `StyleBrushSettings.diameterRange`.
    func stepStyleBrushSize(by steps: Int) {
        let range = StyleBrushSettings.diameterRange
        let next = StyleBrushDefaults.snap(
            min(range.upperBound, max(range.lowerBound, styleBrush.diameter + Double(steps) * 0.01))
        )
        guard abs(next - styleBrush.diameter) > 1e-9 else { return }
        styleBrush.diameter = next
        viewerRedraw.send()
    }

    /// Navigates to Settings › Editing › Brushes and opens the Brushes disclosure.
    func openBrushDefaultSettings() {
        requestedSettingsSection = .editing
        LuttySectionRegistry.open("settings.editing.brushes")
        if page != .settings { page = .settings }
    }

    /// Reads and writes the selected adjustment layer's values without vignette, routing through `grade`
    /// so slider drags coalesce into one Undo step and one Automation step.
    var activeAdjustmentLayerBinding: Binding<PictureAdjustments> {
        Binding(
            get: { [self] in
                selectedAdjustmentLayer?.adjustments?.withoutVignette ?? PictureAdjustments()
            },
            set: { [self] newValue in
                let sanitized = newValue.withoutVignette
                guard let selectedStyleLayer,
                      let index = grade.styleLayers.firstIndex(where: {
                          $0.id == selectedStyleLayer && $0.isAdjustmentLayer
                      }),
                      grade.styleLayers[index].adjustments?.withoutVignette != sanitized else { return }
                var layers = grade.styleLayers
                layers[index].adjustments = sanitized
                grade.styleLayers = layers
            }
        )
    }

    /// Returns Adjustments to Whole Image and stops painting so edits never land on the wrong target.
    func selectWholeImageTarget() {
        endBrushing()
        if isEditingShotPicture {
            pictureEditScope = .clip
        }
        if isEditingAdjustmentLayer {
            selectedStyleLayer = nil
        }
    }

    /// Resets all adjustments on one adjustment layer as a single undoable edit.
    func resetAdjustmentLayer(_ id: UUID) {
        updateStyleLayer(id, "Reset Adjustment Layer") { layer in
            guard layer.isAdjustmentLayer else { return }
            layer.adjustments = PictureAdjustments()
        }
    }

    /// Resets Whole Image adjustments while preserving Depth Effects, as a single discrete undoable edit.
    func resetWholeImageAdjustments() {
        sliderEditing(false)
        guard grade.picture.withoutDepth != PictureAdjustments() else { return }
        var next = grade
        let preservedDepth = next.picture.depth
        next.picture = PictureAdjustments()
        next.picture.depth = preservedDepth
        edit("Reset Adjustments", scope: .styles, grade: next)
    }

    /// Resets one tonal RGB channel, one tonal range, or all tonal RGB ranges on Whole Image or an adjustment layer
    /// as a single discrete undoable edit, without coalescing into arrow-key edits or double-recording in Automation.
    func resetTonalRGB(range: TonalRGBRange?, channel: TonalRGBChannel?, forLayer layerID: UUID?) {
        sliderEditing(false)
        let label: String = switch (range, channel) {
        case let (range?, channel?): "Reset \(channel.title) (\(range.title))"
        case let (range?, nil): "Reset \(range.title) RGB"
        case (nil, _): "Reset All RGB"
        }
        if let layerID {
            updateStyleLayer(layerID, label) { layer in
                guard var adjustments = layer.adjustments else { return }
                Self.applyRGBReset(range: range, channel: channel, to: &adjustments.rgb)
                layer.adjustments = adjustments
            }
        } else {
            var next = grade
            Self.applyRGBReset(range: range, channel: channel, to: &next.picture.rgb)
            guard next.picture.rgb != grade.picture.rgb else { return }
            edit(label, scope: .styles, grade: next)
        }
    }

    private static func applyRGBReset(range: TonalRGBRange?, channel: TonalRGBChannel?, to rgb: inout TonalRGBAdjustments) {
        switch (range, channel) {
        case let (range?, channel?):
            rgb[range, channel] = 0
        case let (range?, nil):
            rgb.reset(range)
        case (nil, _):
            rgb.resetAll()
        }
    }

    /// Enters brush painting mode. Fresh brush layers start from the configured Settings defaults;
    /// resuming an existing layer keeps the live session brush.
    func beginBrushing(fresh: Bool, erases: Bool = false) {
        StylesBrushConflictNotice.shared.clear()
        if fresh {
            styleBrush.apply(LuttySettings.shared.brushDefaults)
        }
        styleBrush.erases = erases
        styleBrush.enabled = true
        viewerRedraw.send()
    }

    /// Creates a new neutral adjustment brush layer, selects it, enters paint mode, and opens the
    /// Styles sections needed to tune and paint it.
    func newAdjustmentBrush() {
        guard selection != nil else { return }
        cancelStylePreview()
        var settings = grade
        promoteLegacyStyle(in: &settings)
        let name = nextAdjustmentBrushName(in: settings.styleLayers)
        let id = StyleStackEditing.newAdjustmentBrush(name: name, mask: .brush, to: &settings.styleLayers)
        edit("New Adjustment Brush", scope: .styles, grade: settings)
        selectedStyleLayer = id
        beginBrushing(fresh: true)
        if page != .looks { page = .looks }
        LuttySectionRegistry.open("styles.layers")
        LuttySectionRegistry.open("styles.controls")
        LuttySectionRegistry.open("styles.controls.light")
    }

    /// Eligible and global-only controls for Move Adjustments to Brush on the current grade.
    var adjustmentBrushTransferPlan: AdjustmentBrushTransfer.Plan {
        AdjustmentBrushTransfer.plan(for: grade)
    }

    /// Moves the chosen Whole Image controls into the first adjustment brush layer below the creative stack
    /// in one atomic undoable edit. Returns nil on success or an error message on failure.
    @discardableResult
    func moveAdjustmentsToBrush(
        controls: Set<AdjustmentBrushTransfer.Control>,
        fillMask: Bool,
        name: String
    ) -> String? {
        guard selection != nil else { return "Select media before moving adjustments to a brush." }
        StyleTileHoverController.shared.cancel(in: self)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let baseName: String = if trimmed.isEmpty || trimmed == "Adjustment Brush" {
            StyleStackEditing.contentBasedBrushName(for: grade.picture, controls: controls)
        } else {
            trimmed
        }
        let layerName = StyleStackEditing.uniqueLayerName(base: baseName, in: grade.styleLayers)
        do {
            let moved = try AdjustmentBrushTransfer.move(
                controls,
                in: grade,
                fillMask: fillMask,
                layerName: layerName,
                lookStyleKey: styleToken(grade.look)
            )
            edit("Move Adjustments to Brush", scope: .styles, grade: moved.grade)
            selectedStyleLayer = moved.layerID
            beginBrushing(fresh: true)
            if page != .looks { page = .looks }
            LuttySectionRegistry.open("styles.layers")
            LuttySectionRegistry.open("styles.controls")
            if controls.contains(where: { [.exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint].contains($0) }) {
                LuttySectionRegistry.open("styles.controls.light")
            }
            if controls.contains(where: { [.saturation, .vibrance, .warmth, .tint].contains($0) }) {
                LuttySectionRegistry.open("styles.controls.color")
            }
            if controls.contains(.rgb) { LuttySectionRegistry.open("styles.controls.rgb") }
            if controls.contains(where: { [.definition, .noiseReduction, .sharpness, .vignette].contains($0) }) {
                LuttySectionRegistry.open("styles.controls.detail")
            }
            status = fillMask
                ? "Moved adjustments to \(layerName) (filled mask). Brush out where you don’t want them."
                : "Moved adjustments to \(layerName). Paint on the picture to reveal them."
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Fills a brush layer's mask so it covers the whole frame ready to brush out, in one undoable edit.
    func fillStyleLayerMask(_ id: UUID) {
        guard let target = updateStyleLayer(id, "Fill Mask", { layer in
            layer.mask = .inverseBrush
            layer.strokes.removeAll()
        }) else { return }
        styleBrush.erases = false
        startBrushing(target)
    }

    /// Clears a brush layer's mask back to empty, or clears brush refinement strokes on a smart mask, in one undoable edit.
    func clearStyleLayerMask(_ id: UUID) {
        let isSmart = (grade.styleLayers.first(where: { $0.id == id })
            ?? (id == originalStyleID ? legacyStyleLayer : nil))?.mask == .smart
        updateStyleLayer(id, isSmart ? "Clear Brush Strokes" : "Clear Mask") { layer in
            if layer.mask.usesBrush { layer.mask = .brush }
            layer.strokes.removeAll()
        }
    }

    // MARK: Custom Styles Library

    var visibleCustomStyles: [CustomAdjustmentStyle] {
        guard styleCollection == nil || styleCollection == .custom else { return [] }
        let query = styleSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return customStyles }
        return customStyles.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// Saves Whole Image adjustments (when `layerID` is nil) or an adjustment layer's values as a reusable
    /// entry in Style Library. Strokes stay on the current image; existing applications keep their own values.
    func saveCustomAdjustmentStyle(name: String, fromLayer layerID: UUID?) throws {
        let validName = try CustomAdjustmentStyle.validatedName(name)
        let sourceAdjustments: PictureAdjustments
        if let layerID {
            guard let layer = grade.styleLayers.first(where: { $0.id == layerID && $0.isAdjustmentLayer }),
                  let adjustments = layer.adjustments else {
                throw LuttyError.message("Select an adjustment layer to save.")
            }
            sourceAdjustments = adjustments.withoutVignette
        } else {
            sourceAdjustments = grade.picture.withoutVignette
        }
        guard sourceAdjustments != PictureAdjustments() else {
            throw LuttyError.message("Adjust at least one Light, Colour, RGB or Detail control before saving a custom style.")
        }
        let now = Date()
        if let existingIndex = customStyles.firstIndex(where: { $0.name.caseInsensitiveCompare(validName) == .orderedSame }) {
            customStyles[existingIndex].name = validName
            customStyles[existingIndex].adjustments = sourceAdjustments
            customStyles[existingIndex].updatedAt = now
        } else {
            let style = CustomAdjustmentStyle(
                name: validName,
                adjustments: sourceAdjustments,
                createdAt: now,
                updatedAt: now
            )
            customStyles.append(style)
        }
        let persistedStyles: [CustomAdjustmentStyle]? = customStyles.isEmpty ? nil : customStyles
        libraryGlobal.customStyles = persistedStyles
        pendingLibraryMutations.customStyles = .some(persistedStyles)
        scheduleLibraryWrite()
        status = "Saved custom style “\(validName)” to Style Library."
    }

    /// Applies an independent copy of a saved custom adjustment style as a whole-frame layer, stacked layer,
    /// or brush layer. Commits 1 undoable edit.
    func applyCustomAdjustmentStyle(_ style: CustomAdjustmentStyle, mode: CustomStyleApplyMode) {
        guard selection != nil else { return }
        StyleTileHoverController.shared.cancel(in: self)
        if brushEditing, mode == .only {
            let notice = "Finish painting to change styles"
            StylesBrushConflictNotice.shared.pulse(notice)
            status = notice
            return
        }
        let previousCount = displayedStyleLayers.wrappedValue.count
        var settings = grade
        let layer: StyleLayerDecision
        let label: String
        switch mode {
        case .only:
            settings.look = nil
            settings.unresolvedCreativeStyle = nil
            layer = style.makeLayer(mask: .whole)
            settings.styleLayers = [layer]
            label = "Use " + style.name
        case .stack:
            promoteLegacyStyle(in: &settings)
            layer = style.makeLayer(mask: .whole)
            settings.styleLayers.append(layer)
            label = "Add " + style.name
        case .brush:
            promoteLegacyStyle(in: &settings)
            layer = style.makeLayer(mask: .brush)
            settings.styleLayers.append(layer)
            label = "Brush In " + style.name
        case .brushOut:
            promoteLegacyStyle(in: &settings)
            layer = style.makeLayer(mask: .inverseBrush)
            settings.styleLayers.append(layer)
            label = "Brush Out " + style.name
        }
        edit(label, scope: .styles, grade: settings)
        if mode == .only, previousCount >= 2 {
            StylesUndoNotices.shared.show(
                "Replaced \(previousCount) layers",
                systemImage: "square.3.layers.3d"
            ) { [weak self] in
                self?.performHistory(.undo)
            }
        }
        selectedStyleLayer = layer.id
        if page != .looks { page = .looks }
        LuttySectionRegistry.open("styles.controls")
        if mode == .brush || mode == .brushOut {
            beginBrushing(fresh: true)
            LuttySectionRegistry.open("styles.layers")
        } else {
            endBrushing()
        }
    }

    /// Renames a library custom style entry without mutating any layer already applied to media.
    func renameCustomAdjustmentStyle(_ id: UUID, to name: String) throws {
        let validName = try CustomAdjustmentStyle.validatedName(name)
        guard let index = customStyles.firstIndex(where: { $0.id == id }) else { return }
        if customStyles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(validName) == .orderedSame }) {
            throw LuttyError.message("A custom style named “\(validName)” already exists.")
        }
        customStyles[index].name = validName
        customStyles[index].updatedAt = Date()
        let persistedStyles: [CustomAdjustmentStyle]? = customStyles.isEmpty ? nil : customStyles
        libraryGlobal.customStyles = persistedStyles
        pendingLibraryMutations.customStyles = .some(persistedStyles)
        scheduleLibraryWrite()
        status = "Renamed custom style to “\(validName)”."
    }

    /// Deletes a library custom style entry without mutating any layer already applied to media.
    func deleteCustomAdjustmentStyle(_ id: UUID) {
        guard let index = customStyles.firstIndex(where: { $0.id == id }) else { return }
        let removed = customStyles.remove(at: index)
        let persistedStyles: [CustomAdjustmentStyle]? = customStyles.isEmpty ? nil : customStyles
        libraryGlobal.customStyles = persistedStyles
        pendingLibraryMutations.customStyles = .some(persistedStyles)
        scheduleLibraryWrite()
        status = "Deleted custom style “\(removed.name)” from Style Library."
    }

    // MARK: Coalescing & Formatting Helpers

    /// Returns a continuous edit key when exactly one scalar or tonal-RGB slider changed in `PictureAdjustments`.
    func pictureContinuousEditKey(
        from old: PictureAdjustments,
        to next: PictureAdjustments,
        prefix: String
    ) -> String? {
        let scalars: [(String, KeyPath<PictureAdjustments, Double>)] = [
            ("exposure", \.exposure), ("contrast", \.contrast), ("brilliance", \.brilliance),
            ("blackPoint", \.blackPoint), ("saturation", \.saturation), ("vibrance", \.vibrance),
            ("highlights", \.highlights), ("shadows", \.shadows), ("warmth", \.warmth),
            ("tint", \.tint), ("definition", \.definition), ("noiseReduction", \.noiseReduction),
            ("sharpness", \.sharpness), ("vignette", \.vignette), ("motionBlur", \.motionBlur),
        ]
        var changed: [String] = []
        for (name, path) in scalars where old[keyPath: path] != next[keyPath: path] {
            changed.append(name)
        }
        if old.rgb != next.rgb {
            for range in TonalRGBRange.allCases {
                for channel in TonalRGBChannel.allCases where old.rgb[range, channel] != next.rgb[range, channel] {
                    changed.append("rgb.\(range.rawValue).\(channel.rawValue)")
                }
            }
        }
        if old.temporalNoiseReduction != next.temporalNoiseReduction {
            return nil
        }
        return changed.count == 1 ? "\(prefix).\(changed[0])" : nil
    }

    /// Returns a continuous edit key when a single slider changed inside an adjustment layer.
    func adjustmentLayerContinuousEditKey(
        id: UUID,
        from old: PictureAdjustments?,
        to next: PictureAdjustments?
    ) -> String? {
        guard let old, let next else { return nil }
        return pictureContinuousEditKey(from: old, to: next, prefix: "layerAdj.\(id.uuidString)")
    }

    private func nextAdjustmentBrushName(base: String = "Adjustment Brush", in layers: [StyleLayerDecision]) -> String {
        let used = Set(layers.map(\.name))
        if !used.contains(base) { return base }
        var number = 2
        while used.contains("\(base) \(number)") { number += 1 }
        return "\(base) \(number)"
    }
}

/// Concise human-readable summaries of active controls in `PictureAdjustments`, shared by sheets and tiles.
enum AdjustmentSummaryFormatter {
    static func summaryItems(for adjustments: PictureAdjustments, includeVignette: Bool = false) -> [String] {
        var items: [String] = []
        if adjustments.exposure != 0 {
            let ev = adjustments.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
                .precision(.fractionLength(1...2)))
            items.append("Exposure \(ev) EV")
        }
        let pairs: [(String, Double)] = [
            ("Brilliance", adjustments.brilliance),
            ("Contrast", adjustments.contrast),
            ("Highlights", adjustments.highlights),
            ("Shadows", adjustments.shadows),
            ("Black Point", adjustments.blackPoint),
            ("Saturation", adjustments.saturation),
            ("Vibrance", adjustments.vibrance),
            ("Warmth", adjustments.warmth),
            ("Tint", adjustments.tint),
            ("Definition", adjustments.definition),
            ("Noise Reduction", adjustments.noiseReduction),
            ("Sharpness", adjustments.sharpness),
        ]
        for (title, value) in pairs where value != 0 {
            let pct = value.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
            items.append("\(title) \(pct)")
        }
        if includeVignette, adjustments.vignette != 0 {
            let pct = adjustments.vignette.formatted(.percent.precision(.fractionLength(0)))
            items.append("Vignette \(pct)")
        }
        for range in TonalRGBRange.allCases where adjustments.rgb.hasAdjustments(in: range) {
            let channels = TonalRGBChannel.allCases.compactMap { channel -> String? in
                let value = adjustments.rgb[range, channel]
                guard value != 0 else { return nil }
                let pct = value.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
                return "\(channel.title.prefix(1)) \(pct)"
            }
            if !channels.isEmpty {
                items.append("RGB \(range.title) (\(channels.joined(separator: ", ")))")
            }
        }
        return items
    }

    static func valueSummary(for control: AdjustmentBrushTransfer.Control, in picture: PictureAdjustments) -> String {
        switch control {
        case .exposure:
            return picture.exposure.formatted(.number.sign(strategy: .always(includingZero: false))
                .precision(.fractionLength(1...2))) + " EV"
        case .brilliance: return signedPercent(picture.brilliance)
        case .contrast: return signedPercent(picture.contrast)
        case .highlights: return signedPercent(picture.highlights)
        case .shadows: return signedPercent(picture.shadows)
        case .blackPoint: return signedPercent(picture.blackPoint)
        case .saturation: return signedPercent(picture.saturation)
        case .vibrance: return signedPercent(picture.vibrance)
        case .warmth: return signedPercent(picture.warmth)
        case .tint: return signedPercent(picture.tint)
        case .rgb:
            let ranges = TonalRGBRange.allCases.filter { picture.rgb.hasAdjustments(in: $0) }.map(\.title)
            return ranges.joined(separator: ", ")
        case .definition: return amountPercent(picture.definition)
        case .noiseReduction: return amountPercent(picture.noiseReduction)
        case .sharpness: return amountPercent(picture.sharpness)
        case .vignette: return amountPercent(picture.vignette)
        }
    }

    private static func signedPercent(_ value: Double) -> String {
        value.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
    }

    private static func amountPercent(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0)))
    }
}
