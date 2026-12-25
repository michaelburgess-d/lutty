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

    /// The active drilled Local Mask when it carries adjustments; `nil` at Level 1 so Whole Picture
    /// adjustments and resets never accidentally target a local mask (`Plan 107`).
    var selectedAdjustmentLayer: StyleLayerDecision? {
        guard let drilled = drilledLocalMaskLayer, drilled.isAdjustmentLayer else { return nil }
        return drilled
    }

    var isEditingAdjustmentLayer: Bool {
        selectedAdjustmentLayer != nil
    }

    /// True while the Styles inspector is actively targeting a layer with brush painting enabled,
    /// matching `StyleMaskSection` and `StyleBrushToolBlock` even while `sourceSize == .zero`.
    var isStyleBrushTargetActive: Bool {
        page == .looks && styleBrush.enabled && selectedStyleLayerDecision != nil
    }

    /// Drilled Local Mask targeted by Style Library hover audition and single-click (`Plan 107`).
    /// `nil` at Level 1 (`Whole Picture`) so palette tiles act purely on whole-frame base looks.
    var styleTileMaskedTargetLayer: StyleLayerDecision? {
        guard page == .looks else { return nil }
        return drilledLocalMaskLayer
    }

    /// Pinned breadcrumb header appears ONLY at Level 2 when drilled into a Local Mask (`Plan 107`),
    /// keeping Level 1 (`Whole Picture`) calm with zero target banner.
    var showsStylesTargetHeader: Bool {
        drilledLocalMaskLayer != nil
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

    /// Pulses the active brush target bar notice when the user clicks a Style Library tile while painting,
    /// auto-clearing after ~2.5 s so tile clicks never silently wipe the layer stack.
    func notifyBrushTileBlocked() {
        let notice = "Finish painting (Done or Esc) to change styles"
        brushTileGuardNotice = notice
        StylesBrushConflictNotice.shared.pulse(notice)
        status = notice
        brushTileGuardTask?.cancel()
        brushTileGuardTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(2500)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.brushTileGuardNotice = nil
            self.brushTileGuardTask = nil
        }
    }

    func clearBrushTileGuardNotice() {
        brushTileGuardTask?.cancel()
        brushTileGuardTask = nil
        if brushTileGuardNotice != nil { brushTileGuardNotice = nil }
        StylesBrushConflictNotice.shared.clear()
    }

    /// Stops brush painting cleanly, cancelling any pending sticky strokes and restoring the user's prior mask overlay mode (`UX-057`).
    func endBrushing() {
        clearBrushTileGuardNotice()
        cancelPendingStickyStrokes(resetToPaint: true)
        let wasBrushing = styleBrush.enabled
        if wasBrushing {
            styleBrush.enabled = false
        }
        endBrushOverlayDefault()
        if wasBrushing {
            viewerRedraw.send()
        }
    }

    // MARK: - Sticky Object Brush (Plan 15 Stage 2)

    private static let stickyCommitDebounceNanoseconds: UInt64 = 450_000_000

    /// Pending canvas-space (bottom-left Y) sticky brush strokes for the currently selected layer.
    var pendingStickyStrokesForActiveLayer: [StyleBrushStroke] {
        guard styleBrush.stickyObject,
              let layerID = selectedStyleLayer,
              smartMaskSession.pendingStickyLayerID == layerID else { return [] }
        return smartMaskSession.pendingStickyStrokes
    }

    /// Converts canvas brush strokes (normalized bottom-left Y, matching `BrushStrokeRasterizer`)
    /// to top-left normalized strokes for `ObjectKeyframe.stickyStrokes`, clamping coordinates and
    /// enforcing `ObjectKeyframe.maximumStickyStrokes` and `ObjectKeyframe.maximumStickyStrokePoints`.
    nonisolated static func stickyKeyframeStrokes(fromCanvas strokes: [StyleBrushStroke]) -> [StyleBrushStroke] {
        guard !strokes.isEmpty else { return [] }
        var converted: [StyleBrushStroke] = []
        converted.reserveCapacity(min(strokes.count, ObjectKeyframe.maximumStickyStrokes))
        for stroke in strokes {
            let finitePoints: [StyleMaskPoint] = stroke.points.compactMap { point in
                guard point.x.isFinite, point.y.isFinite else { return nil }
                let x = min(1.0, max(0.0, point.x))
                let clampedY = min(1.0, max(0.0, point.y))
                let flippedY = min(1.0, max(0.0, 1.0 - clampedY))
                return StyleMaskPoint(x: x, y: flippedY)
            }
            guard !finitePoints.isEmpty else { continue }
            let boundedPoints: [StyleMaskPoint]
            if finitePoints.count <= ObjectKeyframe.maximumStickyStrokePoints {
                boundedPoints = finitePoints
            } else {
                let limit = ObjectKeyframe.maximumStickyStrokePoints
                var sampled: [StyleMaskPoint] = []
                sampled.reserveCapacity(limit)
                for i in 0..<limit {
                    let idx = Int((Double(i) * Double(finitePoints.count - 1) / Double(limit - 1)).rounded())
                    sampled.append(finitePoints[idx])
                }
                boundedPoints = sampled
            }
            let radius = (stroke.radius.isFinite && stroke.radius > 0) ? stroke.radius : 0.03
            let hardness = stroke.hardness.isFinite ? min(1.0, max(0.0, stroke.hardness)) : 0.8
            let feather: Double? = stroke.feather.flatMap { value in
                value.isFinite ? min(1.0, max(0.0, value)) : nil
            }
            converted.append(StyleBrushStroke(
                points: boundedPoints,
                radius: radius,
                hardness: hardness,
                erases: stroke.erases,
                feather: feather
            ))
        }
        guard converted.count > ObjectKeyframe.maximumStickyStrokes else { return converted }
        let positives = converted.filter { !$0.erases }
        let erases = converted.filter(\.erases)
        if positives.count >= ObjectKeyframe.maximumStickyStrokes {
            return Array(positives.suffix(ObjectKeyframe.maximumStickyStrokes))
        }
        let remaining = ObjectKeyframe.maximumStickyStrokes - positives.count
        return positives + Array(erases.suffix(remaining))
    }

    /// Accumulates completed Sticky Object strokes (paint = positive, erase = negative) without
    /// appending them to `layer.strokes`, then schedules a debounced conversion to an Object smart mask.
    func handleStickyBrushStrokes(_ strokes: [StyleBrushStroke]) {
        guard !strokes.isEmpty,
              brushEditing,
              styleBrush.stickyObject,
              let layerID = selectedStyleLayer else { return }
        if smartMaskSession.pendingStickyLayerID != layerID {
            smartMaskSession.pendingStickyStrokes.removeAll()
            smartMaskSession.pendingStickyLayerID = layerID
        }
        if case .failed = smartMaskSession.status[layerID] {
            smartMaskSession.status[layerID] = nil
        }
        smartMaskSession.pendingStickyStrokes.append(contentsOf: strokes)
        if smartMaskSession.pendingStickyStrokes.count > ObjectKeyframe.maximumStickyStrokes {
            let positives = smartMaskSession.pendingStickyStrokes.filter { !$0.erases }
            let erases = smartMaskSession.pendingStickyStrokes.filter(\.erases)
            if positives.count >= ObjectKeyframe.maximumStickyStrokes {
                smartMaskSession.pendingStickyStrokes = Array(positives.suffix(ObjectKeyframe.maximumStickyStrokes))
            } else {
                let remaining = ObjectKeyframe.maximumStickyStrokes - positives.count
                smartMaskSession.pendingStickyStrokes = positives + Array(erases.suffix(remaining))
            }
        }
        smartMaskSession.stickyCommitTask?.cancel()
        smartMaskSession.stickyCommitTask = nil
        viewerRedraw.send()

        guard smartMaskSession.pendingStickyStrokes.contains(where: { !$0.erases }) else {
            status = "Brush over the object to include it — Erase strokes exclude neighbouring areas."
            return
        }

        let targetAsset = selection
        let targetLayerID = layerID
        smartMaskSession.stickyCommitTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.stickyCommitDebounceNanoseconds)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  self.selection == targetAsset,
                  self.selectedStyleLayer == targetLayerID,
                  self.styleBrush.enabled,
                  self.styleBrush.stickyObject else { return }
            self.commitPendingStickyStrokes()
        }
    }

    /// Pauses the pending sticky commit debounce timer while the user starts another scribble stroke.
    func pausePendingStickyCommit() {
        smartMaskSession.stickyCommitTask?.cancel()
        smartMaskSession.stickyCommitTask = nil
    }

    /// Commits accumulated pending sticky strokes into a single-object segmentation & undoable edit.
    func commitPendingStickyStrokes() {
        smartMaskSession.stickyCommitTask?.cancel()
        smartMaskSession.stickyCommitTask = nil
        guard let layerID = smartMaskSession.pendingStickyLayerID,
              !smartMaskSession.pendingStickyStrokes.isEmpty else { return }
        let strokes = smartMaskSession.pendingStickyStrokes
        smartMaskSession.pendingStickyStrokes.removeAll()
        smartMaskSession.pendingStickyLayerID = nil
        viewerRedraw.send()
        applyStickyBrushStrokes(strokes, to: layerID)
    }

    /// Discards any pending sticky strokes (and any in-flight sticky segmentation request) without modifying the edit.
    func cancelPendingStickyStrokes(resetToPaint: Bool = true) {
        smartMaskSession.stickyCommitTask?.cancel()
        smartMaskSession.stickyCommitTask = nil
        let hadPending = !smartMaskSession.pendingStickyStrokes.isEmpty || smartMaskSession.pendingStickyLayerID != nil
        if !smartMaskSession.pendingStickyStrokes.isEmpty {
            smartMaskSession.pendingStickyStrokes.removeAll()
        }
        if smartMaskSession.pendingStickyLayerID != nil {
            smartMaskSession.pendingStickyLayerID = nil
        }
        if smartMaskSession.isStickyRequestPending {
            smartMaskSession.cancelRequest()
        }
        let hadStickyMode = styleBrush.stickyObject
        if resetToPaint && styleBrush.stickyObject {
            styleBrush.stickyObject = false
        }
        if hadPending || (resetToPaint && hadStickyMode) {
            viewerRedraw.send()
        }
    }

    var hasStickyBrushToCancel: Bool {
        styleBrush.stickyObject
            || !smartMaskSession.pendingStickyStrokes.isEmpty
            || smartMaskSession.stickyCommitTask != nil
            || smartMaskSession.isStickyRequestPending
    }

    /// Cancels Sticky Object mode and pending sticky strokes back to Paint mode without modifying the edit.
    /// Returns `true` when sticky state was active and cancelled.
    @discardableResult
    func cancelStickyBrushIfActive() -> Bool {
        guard hasStickyBrushToCancel else { return false }
        cancelPendingStickyStrokes(resetToPaint: true)
        return true
    }

    /// Concise title for the pinned target bar at the top of the Styles inspector.
    var editingTargetTitle: String {
        if isStyleBrushTargetActive, let layer = selectedStyleLayerDecision {
            return layer.name
        }
        if let masked = styleTileMaskedTargetLayer {
            return masked.name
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
        return "Whole Picture"
    }

    /// Leading SF Symbol representing the current editing target in the Styles target bar.
    var editingTargetSymbol: String {
        if isStyleBrushTargetActive {
            return "paintbrush.pointed.fill"
        }
        if let masked = styleTileMaskedTargetLayer {
            return masked.mask == .smart ? "scope" : "paintbrush.pointed"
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

    /// Steps the active style brush hardness by `steps * 0.05` (5%), clamped to `0...1`.
    func stepStyleBrushHardness(by steps: Int) {
        let next = StyleBrushDefaults.snap(
            min(1.0, max(0.0, styleBrush.hardness + Double(steps) * 0.05))
        )
        guard abs(next - styleBrush.hardness) > 1e-9 else { return }
        styleBrush.hardness = next
        viewerRedraw.send()
    }

    /// Undoes the last brush stroke on `layerID`. When the top undo history entry is a stroke painted on `layerID`,
    /// calls real `Undo` (preserving the Redo stack); otherwise removes the last stroke as `"Remove Last Stroke"`.
    func undoLastBrushStroke(for layerID: UUID) {
        guard let layer = displayedStyleLayer(withID: layerID),
              !layer.strokes.isEmpty else { return }
        let availability = editHistory.availability(.undo)
        if availability.canApply,
           let entry = availability.entry,
           let asset = selection,
           entry.media == [asset],
           (entry.label == "Brush Stroke" || entry.label == "Refine Mask Brush"),
           brushStrokeHistoryLayerByEntryID[entry.id] == layerID {
            performHistory(.undo)
            return
        }
        _ = updateStyleLayer(layerID, "Remove Last Stroke") { target in
            _ = target.strokes.popLast()
            if target.strokes.isEmpty {
                target.brushTrack = nil
            }
        }
        viewerRedraw.send()
    }

    /// Navigates to Settings › Editing › Brushes and opens the Brushes disclosure.
    func openBrushDefaultSettings() {
        requestedSettingsSection = .editing
        LuttySectionRegistry.open("settings.editing.brushes")
        if page != .settings { page = .settings }
    }

    /// Reads and writes the drilled Local Mask layer's adjustments without vignette, supporting Plan 105
    /// hybrid editing (moving any slider adds `adjustments` even if the layer started with only a LUT).
    var activeAdjustmentLayerBinding: Binding<PictureAdjustments> {
        Binding(
            get: { [self] in
                drilledLocalMaskLayer?.adjustments?.withoutVignette ?? PictureAdjustments()
            },
            set: { [self] newValue in
                let sanitized = newValue.withoutVignette
                guard let drilledID = stylesDrilledMaskID,
                      let index = grade.styleLayers.firstIndex(where: { $0.id == drilledID && $0.isLocalMask }) else {
                    return
                }
                let nextAdjustments: PictureAdjustments? = (sanitized == PictureAdjustments() && grade.styleLayers[index].styleKey != nil)
                    ? nil
                    : sanitized
                guard grade.styleLayers[index].adjustments?.withoutVignette != nextAdjustments?.withoutVignette
                        || (grade.styleLayers[index].adjustments == nil) != (nextAdjustments == nil) else {
                    return
                }
                var layers = grade.styleLayers
                layers[index].adjustments = nextAdjustments
                grade.styleLayers = layers
            }
        )
    }

    /// Returns Adjustments to Whole Picture and stops painting so edits never land on the wrong target.
    func selectWholeImageTarget() {
        exitLocalMaskDrillIn()
        if isEditingShotPicture {
            pictureEditScope = .clip
        }
        selectedStyleLayer = nil
    }

    /// Resets all adjustments on one local mask layer as a single undoable edit, keeping its style and mask.
    func resetAdjustmentLayer(_ id: UUID) {
        updateStyleLayer(id, "Reset Mask Adjustments") { layer in
            guard layer.isAdjustmentLayer else { return }
            layer.adjustments = layer.styleKey != nil ? nil : PictureAdjustments()
        }
    }

    /// Resets Whole Picture adjustments while preserving Depth Effects, as a single discrete undoable edit.
    func resetWholeImageAdjustments() {
        sliderEditing(false)
        guard grade.picture.withoutDepth != PictureAdjustments() else { return }
        var next = grade
        let preservedDepth = next.picture.depth
        next.picture = PictureAdjustments()
        next.picture.depth = preservedDepth
        edit("Reset Adjustments", scope: .styles, grade: next)
        personalAutoStopSuggestions(for: selection)
    }

    /// Resets one tonal RGB channel, one tonal range, or all tonal RGB ranges on Whole Picture or an adjustment layer
    /// as a single discrete undoable edit, without coalescing into arrow-key edits or double-recording in Automation.
    func resetTonalRGB(range: TonalRGBRange?, channel: TonalRGBChannel?, forLayer layerID: UUID?) {
        sliderEditing(false)
        let label: String = switch (range, channel) {
        case let (range?, channel?): "Reset \(channel.title) (\(range.title))"
        case let (range?, nil): "Reset Colour Balance (\(range.title))"
        case (nil, _): "Reset Colour Balance"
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
    /// resuming an existing layer keeps the live session brush. Opens `styles.mask` once (never locked)
    /// and auto-enables `.ruby` overlay when entering paint mode on an empty Adjustment Brush.
    func beginBrushing(fresh: Bool, erases: Bool = false) {
        clearBrushTileGuardNotice()
        cancelPendingStickyStrokes(resetToPaint: fresh)
        if smartMaskSession.clickMaskEditing {
            smartMaskSession.clickMaskEditing = false
            clearClickHoverPreview()
        }
        if fresh {
            styleBrush.apply(LuttySettings.shared.brushDefaults)
        }
        styleBrush.erases = erases
        styleBrush.enabled = true
        LuttySectionRegistry.open("styles.mask")
        if let layer = selectedStyleLayerDecision,
           layer.isAdjustmentLayer,
           layer.mask == .brush,
           layer.strokes.isEmpty,
           !smartMaskSession.overlayChangedDuringBrush,
           smartMaskSession.overlay == .off {
            if smartMaskSession.overlayBeforeBrush == nil {
                smartMaskSession.overlayBeforeBrush = .off
            }
            smartMaskSession.overlay = .ruby
        }
        viewerRedraw.send()
    }

    /// Creates a new neutral adjustment brush layer, drills into it, enters paint mode, and opens the
    /// Styles sections needed to tune and paint it.
    func newAdjustmentBrush() {
        addLocalMaskBrushPreset(nil, snapToEdges: false)
    }

    /// Creates a new Local Mask brush layer — either from a migrated `LocalMaskBrushPreset` or a neutral
    /// Freehand Brush (`preset == nil`) — applies the preset's default brush geometry, drills into Level 2,
    /// and enters brush painting mode immediately (`Plan 107`).
    func addLocalMaskBrushPreset(_ preset: LocalMaskBrushPreset?, snapToEdges: Bool = false) {
        guard selection != nil else { return }
        StyleTileHoverController.shared.cancel(in: self)
        if cropEditing { finishCrop() }
        if retouchEditing { endRetouch() }

        var settings = grade
        promoteLegacyStyle(in: &settings)
        let layer: StyleLayerDecision
        let editLabel: String
        if let preset {
            layer = preset.makeLayer(existingLayers: settings.styleLayers, mask: .brush)
            editLabel = "Add \(preset.title) Mask"
        } else {
            let name = StyleStackEditing.uniqueLayerName(base: "Brush Mask", in: settings.styleLayers)
            layer = StyleLayerDecision.adjustmentBrush(name: name, adjustments: PictureAdjustments(), mask: .brush)
            editLabel = "Add Brush Mask"
        }
        settings.styleLayers.append(layer)
        edit(editLabel, scope: .styles, grade: settings)
        drillIntoLocalMask(layer.id)
        if let preset {
            styleBrush.diameter = preset.defaultBrushSize
            styleBrush.feather = preset.defaultBrushFeather
            styleBrush.hardness = preset.defaultBrushHardness
            beginBrushing(fresh: false, erases: false)
        } else {
            beginBrushing(fresh: true, erases: false)
        }
        styleBrush.stickyObject = snapToEdges
        if page != .looks { page = .looks }
        openMaskEditor(showingSelection: true)
    }

    /// Eligible and global-only controls for Move Adjustments to Brush on the current grade.
    var adjustmentBrushTransferPlan: AdjustmentBrushTransfer.Plan {
        AdjustmentBrushTransfer.plan(for: grade)
    }

    /// Moves the chosen Whole Picture controls into the first adjustment brush layer below the creative stack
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
            drillIntoLocalMask(moved.layerID)
            beginBrushing(fresh: true, erases: fillMask)
            if page != .looks { page = .looks }
            LuttySectionRegistry.open("styles.mask")
            LuttySectionRegistry.open("styles.mask.controls")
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
            return FailureText.plainReason(for: error)
        }
    }

    /// Fills a brush layer's mask so it covers the whole frame ready to brush out, in one undoable edit.
    func fillStyleLayerMask(_ id: UUID) {
        guard let target = updateStyleLayer(id, "Fill Mask", { layer in
            layer.mask = .inverseBrush
            layer.strokes.removeAll()
            layer.brushTrack = nil
        }) else { return }
        styleBrush.erases = true
        startBrushing(target)
    }

    /// Clears a brush layer's mask back to empty, or clears brush refinement strokes on a smart mask, in one undoable edit.
    func clearStyleLayerMask(_ id: UUID) {
        let isSmart = (grade.styleLayers.first(where: { $0.id == id })
            ?? (id == originalStyleID ? legacyStyleLayer : nil))?.mask == .smart
        updateStyleLayer(id, isSmart ? "Clear Brush Strokes" : "Clear Mask") { layer in
            if layer.mask.usesBrush {
                layer.mask = .brush
                layer.brushTrack = nil
            }
            layer.strokes.removeAll()
        }
    }

    // MARK: Custom Styles Library (Plan 115 §2.1 — App-wide CustomStyleStore)

    var visibleCustomStyles: [CustomAdjustmentStyle] {
        guard styleCollection == nil || styleCollection == .custom else { return [] }
        let query = styleSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return customStyles }
        return customStyles.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    /// True when the active Whole Picture has at least one whole-frame Look, texture, or non-vignette adjustment
    /// that can be saved as an app-wide Custom Style.
    var canSaveWholePictureCustomStyle: Bool {
        !baseLookLayers.isEmpty || grade.picture.withoutVignette != PictureAdjustments()
    }

    /// Loads the app-wide Custom Styles.
    func syncCustomStylesFromStore() {
        let loaded = CustomStyleStore.shared.load()
        if customStyles != loaded {
            customStyles = loaded
        }
    }

    /// Reads and writes adjustments on one whole-frame base look layer (so Custom Styles carrying LUTs + Adjustments
    /// remain directly editable in `LookBaseStackView`, Plan 115 §2.1).
    func baseLayerAdjustmentBinding(for layerID: UUID) -> Binding<PictureAdjustments> {
        Binding(
            get: { [self] in
                displayedStyleLayer(withID: layerID)?.adjustments?.withoutVignette ?? PictureAdjustments()
            },
            set: { [self] newValue in
                let sanitized = newValue.withoutVignette
                guard let index = grade.styleLayers.firstIndex(where: { $0.id == layerID && $0.isWholeFrameLook }) else {
                    return
                }
                let nextAdjustments: PictureAdjustments? = (sanitized == PictureAdjustments() && (grade.styleLayers[index].styleKey != nil || grade.styleLayers[index].texture?.isActive == true))
                    ? nil
                    : sanitized
                guard grade.styleLayers[index].adjustments?.withoutVignette != nextAdjustments?.withoutVignette
                        || (grade.styleLayers[index].adjustments == nil) != (nextAdjustments == nil) else {
                    return
                }
                var layers = grade.styleLayers
                layers[index].adjustments = nextAdjustments
                grade.styleLayers = layers
            }
        )
    }

    /// Moves a whole-frame base layer's carried adjustments into Whole Picture `grade.picture` in one undoable edit
    /// so the user can edit them with the main Adjustments sliders (Plan 115 §2.1).
    func bakeBaseLayerAdjustmentsToWholePicture(_ layerID: UUID) {
        guard let index = grade.styleLayers.firstIndex(where: { $0.id == layerID && $0.isWholeFrameLook }),
              let layerAdj = grade.styleLayers[index].adjustments?.withoutVignette,
              layerAdj != PictureAdjustments() else { return }
        let layer = grade.styleLayers[index]
        var next = grade
        let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
        let merged = Self.mergingBaseAdjustments(layerAdj, strength: strength, into: next.picture)
        next.picture = merged.picture
        if layer.styleKey == nil && layer.texture?.isActive != true {
            next.styleLayers.remove(at: index)
        } else {
            next.styleLayers[index].adjustments = nil
        }
        edit("Move \(layer.name) Adjustments to Whole Picture", scope: .styles, grade: next)
        if merged.droppedColours > 0 {
            let count = merged.droppedColours
            let noun = count == 1 ? "colour was" : "colours were"
            status = "Moved \(layer.name) adjustments. \(count) selective \(noun) left out because Whole Picture already has \(ColourChange.maxCount). ⌘Z restores the layer."
        }
        LuttySectionRegistry.open("styles.controls")
    }

    private static func mergingBaseAdjustments(
        _ source: PictureAdjustments,
        strength: Double,
        into base: PictureAdjustments
    ) -> (picture: PictureAdjustments, droppedColours: Int) {
        var result = base
        let s = PictureAdjustments.clamp(strength, to: 0...1)
        result.exposure = PictureAdjustments.clamp(result.exposure + source.exposure * s, to: -4...4)
        result.contrast = PictureAdjustments.clamp(result.contrast + source.contrast * s, to: -1...1)
        result.brilliance = PictureAdjustments.clamp(result.brilliance + source.brilliance * s, to: -1...1)
        result.blackPoint = PictureAdjustments.clamp(result.blackPoint + source.blackPoint * s, to: -1...1)
        result.saturation = PictureAdjustments.clamp(result.saturation + source.saturation * s, to: -1...1)
        result.vibrance = PictureAdjustments.clamp(result.vibrance + source.vibrance * s, to: -1...1)
        result.highlights = PictureAdjustments.clamp(result.highlights + source.highlights * s, to: -1...1)
        result.shadows = PictureAdjustments.clamp(result.shadows + source.shadows * s, to: -1...1)
        result.warmth = PictureAdjustments.clamp(result.warmth + source.warmth * s, to: -1...1)
        result.tint = PictureAdjustments.clamp(result.tint + source.tint * s, to: -1...1)
        result.definition = PictureAdjustments.clamp(result.definition + source.definition * s, to: 0...1)
        result.noiseReduction = PictureAdjustments.clamp(result.noiseReduction + source.noiseReduction * s, to: 0...1)
        result.sharpness = PictureAdjustments.clamp(result.sharpness + source.sharpness * s, to: 0...1)
        for range in TonalRGBRange.allCases {
            for channel in TonalRGBChannel.allCases {
                let combined = result.rgb[range, channel] + source.rgb[range, channel] * s
                result.rgb[range, channel] = PictureAdjustments.clamp(combined, to: -1...1)
            }
        }
        var droppedColours = 0
        if !source.colours.isEmpty {
            var usedIDs = Set(result.colours.map(\.id))
            let scaled: [ColourChange] = source.colours.map { change in
                var copy = change
                if usedIDs.contains(copy.id) { copy.id = UUID() }
                usedIDs.insert(copy.id)
                copy.hue = PictureAdjustments.clamp(copy.hue * s, to: ColourChange.amountBounds)
                copy.saturation = PictureAdjustments.clamp(copy.saturation * s, to: ColourChange.amountBounds)
                copy.brightness = PictureAdjustments.clamp(copy.brightness * s, to: ColourChange.amountBounds)
                return copy.normalized()
            }
            let room = max(0, ColourChange.maxCount - result.colours.count)
            result.colours.append(contentsOf: scaled.prefix(room))
            droppedColours = max(0, scaled.count - room)
        }
        if let sourceCurve = source.curve?.normalized(), sourceCurve.isValid {
            if let existing = result.curve?.normalized(), existing.isValid {
                if !sourceCurve.isIdentity, s > 0 {
                    result.curve = existing.composed(with: sourceCurve, strength: s).normalized()
                }
            } else {
                result.curve = sourceCurve.blended(by: s).normalized()
            }
        }
        return (result, droppedColours)
    }

    /// Saves Whole Picture (base LUT stack + texture + adjustments) when `layerID` is nil, or a Local Mask's
    /// styleKey + texture + adjustments when `layerID` is provided, into the app-wide `CustomStyleStore.shared`.
    func saveCustomAdjustmentStyle(name: String, fromLayer layerID: UUID?) throws {
        let validName = try CustomAdjustmentStyle.validatedName(name)
        let sourceAdjustments: PictureAdjustments
        let sourceStyleKey: String?
        let sourceTexture: StyleTexture?
        let sourceBaseLayers: [StyleLayerDecision]?

        if let layerID {
            guard let layer = grade.styleLayers.first(where: { $0.id == layerID }) else {
                throw LuttyError.message("Select a layer to save as a custom style.")
            }
            sourceAdjustments = layer.adjustments?.withoutVignette ?? PictureAdjustments()
            sourceStyleKey = layer.styleKey?.isEmpty == true ? nil : layer.styleKey
            sourceTexture = layer.texture?.isActive == true ? layer.texture : nil
            sourceBaseLayers = nil
            guard sourceStyleKey != nil || sourceTexture != nil || sourceAdjustments != PictureAdjustments() else {
                throw LuttyError.message("Add a style, texture or adjustment before saving a custom style.")
            }
        } else {
            sourceAdjustments = grade.picture.withoutVignette
            let base = baseLookLayers.filter(\.enabled).map { layer -> StyleLayerDecision in
                var clean = layer
                clean.mask = .whole
                clean.strokes = []
                clean.smartMask = nil
                clean.brushTrack = nil
                if let adj = clean.adjustments {
                    clean.adjustments = adj.withoutVignette == PictureAdjustments() ? nil : adj.withoutVignette
                }
                if let tex = clean.texture, !tex.isActive {
                    clean.texture = nil
                }
                return clean
            }
            sourceBaseLayers = base.isEmpty ? nil : base
            sourceStyleKey = base.last?.styleKey
            sourceTexture = base.last?.texture?.isActive == true ? base.last?.texture : nil
            guard !base.isEmpty || sourceAdjustments != PictureAdjustments() else {
                throw LuttyError.message("Apply a style or adjust at least one Light, Colour, Colour Balance or Detail control before saving a custom style.")
            }
        }

        let now = Date()
        let existing = customStyles.first { $0.name.caseInsensitiveCompare(validName) == .orderedSame }
        let entry = CustomAdjustmentStyle(
            id: existing?.id ?? UUID(),
            name: validName,
            adjustments: sourceAdjustments,
            createdAt: existing?.createdAt ?? now,
            updatedAt: now,
            styleKey: sourceStyleKey,
            texture: sourceTexture,
            baseLayers: sourceBaseLayers
        )
        customStyles = try CustomStyleStore.shared.upsert(entry)
        status = "Saved custom style “\(validName)” to Style Library."
        performStylesTutorialStep(.saveCustomStyle) // PICTURE tutorials (round 2)
    }

    /// Builds whole-frame base layers for a style-backed Custom Style, attaching `style.adjustments` onto the topmost
    /// base layer when non-identity and not already carried inside `baseLayers`.
    func makeWholeFrameLayers(for style: CustomAdjustmentStyle) -> [StyleLayerDecision] {
        var layers = style.makeBaseLayers()
        let extraAdj = style.adjustments.withoutVignette
        if extraAdj != PictureAdjustments(),
           !layers.isEmpty,
           !layers.contains(where: { $0.hasEffectiveAdjustments }) {
            layers[layers.count - 1].adjustments = extraAdj
        }
        return layers
    }

    /// What a click on a saved Custom Style changes: the drilled mask's style and sliders, or the whole picture's.
    /// Shared by the click and the hover preview, so the preview shows exactly what the click gives.
    /// - Parameter stableIDs: Reuses the saved layers' ids, so a preview drawn many times keeps its cached layers.
    /// - Returns: False when `maskID` names a layer that no longer exists.
    @discardableResult
    func applyCustomStyleValues(_ style: CustomAdjustmentStyle, onto maskID: UUID?, in settings: inout Grade,
                                stableIDs: Bool = false) -> Bool {
        if let maskID {
            promoteLegacyStyle(in: &settings)
            guard let index = settings.styleLayers.firstIndex(where: { $0.id == maskID }) else { return false }
            let resolvedKey = style.styleKey ?? style.baseLayers?.last?.styleKey
            let resolvedTexture = style.texture ?? style.baseLayers?.last?.texture
            if let resolvedKey, !resolvedKey.isEmpty {
                settings.styleLayers[index].styleKey = resolvedKey
                if let cube = importedLayerStyles[resolvedKey] {
                    settings.layerStyles[resolvedKey] = cube
                }
            }
            if let resolvedTexture, resolvedTexture.isActive {
                settings.styleLayers[index].texture = resolvedTexture
            }
            let stripped = style.adjustments.withoutVignette
            if stripped != PictureAdjustments() || style.isAdjustmentsOnly {
                settings.styleLayers[index].adjustments = stripped
            }
            settings.styleLayers[index].enabled = true
            return true
        }
        if style.isAdjustmentsOnly {
            // Plan 115 §2.1: avoid the uneditable whole-frame adjustment shell dead-end — write directly into
            // Whole Picture Adjustments (preserving Vignette, Depth Effects, and Local Masks).
            var nextPicture = style.adjustments.withoutVignette
            nextPicture.vignette = settings.picture.vignette
            nextPicture.depth = settings.picture.depth
            settings.picture = nextPicture
            return true
        }
        settings.look = nil
        settings.unresolvedCreativeStyle = nil
        var base = makeWholeFrameLayers(for: style)
        if stableIDs {
            let saved = style.baseLayers ?? []
            for index in base.indices { base[index].id = index < saved.count ? saved[index].id : style.id }
        }
        for layer in base {
            if let key = layer.styleKey, let cube = importedLayerStyles[key] {
                settings.layerStyles[key] = cube
            }
        }
        settings.styleLayers = base + settings.styleLayers.filter(\.isLocalMask)
        return true
    }

    /// The whole-frame layers this custom style put on the current file, for its tile's in-use mark and strength.
    func appliedLayers(of style: CustomAdjustmentStyle) -> [StyleLayerDecision] {
        let template = style.isAdjustmentsOnly ? [style.makeLayer(mask: .whole)] : makeWholeFrameLayers(for: style)
        return StyleStackEditing.applied(template, in: displayedStyleLayers.wrappedValue)
    }

    /// Applies an independent copy of a saved Custom Style as Whole Picture edits, stacked base layer(s),
    /// brush layer, or onto the currently drilled Local Mask (hybrid-preserving its mask).
    func applyCustomAdjustmentStyle(_ style: CustomAdjustmentStyle, mode: CustomStyleApplyMode) {
        guard selection != nil else { return }
        StyleTileHoverController.shared.cancel(in: self)
        if brushEditing, mode == .only {
            notifyBrushTileBlocked()
            return
        }
        // PICTURE tutorials (round 2): every apply path (tile click, double-click, menus, accessibility actions).
        defer { performStylesTutorialStep(.applyCustomStyle) }
        if mode == .only, let drilled = drilledLocalMaskLayer {
            var settings = grade
            guard applyCustomStyleValues(style, onto: drilled.id, in: &settings) else { return }
            edit("Apply \(style.name) to \(drilled.name)", scope: .styles, grade: settings)
            return
        }

        let previousBaseCount = baseLookLayers.count
        var settings = grade
        let label: String
        var focusLayerID: UUID?

        switch mode {
        case .only:
            applyCustomStyleValues(style, onto: nil, in: &settings)
            if style.isAdjustmentsOnly {
                label = "Apply " + style.name
                edit(label, scope: .styles, grade: settings)
                if page != .looks { page = .looks }
                LuttySectionRegistry.open("styles.controls")
                endBrushing()
                return
            }
            focusLayerID = settings.styleLayers.last(where: { !$0.isLocalMask })?.id
            label = "Use " + style.name
        case .stack:
            promoteLegacyStyle(in: &settings)
            let base = style.isAdjustmentsOnly ? [style.makeLayer(mask: .whole)] : makeWholeFrameLayers(for: style)
            for layer in base {
                if let key = layer.styleKey, let cube = importedLayerStyles[key] {
                    settings.layerStyles[key] = cube
                }
            }
            if let firstLocal = settings.styleLayers.firstIndex(where: \.isLocalMask) {
                settings.styleLayers.insert(contentsOf: base, at: firstLocal)
            } else {
                settings.styleLayers.append(contentsOf: base)
            }
            focusLayerID = base.last?.id
            label = "Stack " + style.name
        case .brush, .brushOut:
            promoteLegacyStyle(in: &settings)
            let mask: StyleMaskMode = mode == .brush ? .brush : .inverseBrush
            var layer = style.makeLayer(mask: mask)
            if layer.styleKey == nil, let fallbackKey = style.baseLayers?.last?.styleKey {
                layer.styleKey = fallbackKey
            }
            if layer.texture == nil, let fallbackTex = style.baseLayers?.last?.texture, fallbackTex.isActive {
                layer.texture = fallbackTex
            }
            if let key = layer.styleKey, let cube = importedLayerStyles[key] {
                settings.layerStyles[key] = cube
            }
            settings.styleLayers.append(layer)
            focusLayerID = layer.id
            label = (mode == .brush ? "Brush In " : "Brush Out ") + style.name
        }

        edit(label, scope: .styles, grade: settings)
        if mode == .only, previousBaseCount >= 2 {
            StylesUndoNotices.shared.show(
                "Replaced \(previousBaseCount) looks",
                systemImage: "square.3.layers.3d"
            ) { [weak self] in
                self?.performHistory(.undo)
            }
        }
        if page != .looks { page = .looks }
        if (mode == .brush || mode == .brushOut), let focusLayerID {
            drillIntoLocalMask(focusLayerID)
            beginBrushing(fresh: true, erases: mode == .brushOut)
            openMaskEditor(showingSelection: true)
        } else {
            selectedStyleLayer = focusLayerID
            endBrushing()
        }
    }

    /// Non-destructively applies a saved Custom Style to other files (preserving each target's Local Masks,
    /// `autoMode`, and `autoBias`) in one undoable edit (Plan 115 §2.1 & §2.2).
    func applyCustomStyle(_ style: CustomAdjustmentStyle, to targets: Set<URL>) {
        var changes: [EditHistoryChange] = []
        var grades: [URL: Grade] = [:]
        let styles = importedLayerStyles
        for url in targets where url != selection {
            let original = resolvedGrade(for: url)
            var decision = original
            if style.isAdjustmentsOnly {
                let preservedVignette = decision.picture.vignette
                let preservedDepth = decision.picture.depth
                var nextPicture = style.adjustments.withoutVignette
                nextPicture.vignette = preservedVignette
                nextPicture.depth = preservedDepth
                decision.picture = nextPicture
            } else {
                decision.look = nil
                decision.unresolvedCreativeStyle = nil
                decision.strength = 1
                let localMasks = decision.styleLayers.filter(\.isLocalMask)
                let base = makeWholeFrameLayers(for: style)
                for layer in base {
                    if let key = layer.styleKey, let cube = styles[key] {
                        decision.layerStyles[key] = cube
                    }
                }
                decision.styleLayers = base + localMasks
            }
            let change = EditHistoryChange(media: url, before: original, after: decision)
            if change.inferredScope != nil {
                changes.append(change)
                grades[url] = decision
            }
        }
        guard !changes.isEmpty else {
            status = "Selected files already match “\(style.name)”."
            return
        }
        applyGradeChanges(changes, grades: grades, label: "Apply \(style.name) to Media", scope: .styles)
        status = "Applied “\(style.name)” to \(grades.count) \(grades.count == 1 ? "file" : "files")."
    }

    /// Renames a library custom style entry in `CustomStyleStore.shared` without mutating already-applied layers.
    func renameCustomAdjustmentStyle(_ id: UUID, to name: String) throws {
        let validName = try CustomAdjustmentStyle.validatedName(name)
        customStyles = try CustomStyleStore.shared.rename(id: id, to: validName)
        status = "Renamed custom style to “\(validName)”."
    }

    /// Deletes a library custom style entry from `CustomStyleStore.shared` without mutating already-applied layers.
    /// The library is shared by every project and has no edit history, so the notice carries the way back.
    func deleteCustomAdjustmentStyle(_ id: UUID) {
        guard let index = customStyles.firstIndex(where: { $0.id == id }) else { return }
        let removed = customStyles[index]
        do {
            customStyles = try CustomStyleStore.shared.remove(id: id)
            succeeded(doing: "delete the style")
            status = "Deleted custom style “\(removed.name)” from every project’s Style Library."
            StylesUndoNotices.shared.show("Deleted “\(removed.name)”", systemImage: "trash") { [weak self] in
                self?.restoreCustomAdjustmentStyle(removed, at: index)
            }
        } catch {
            report(error, doing: "delete the style", unaffected: "It is still in the Style Library.")
        }
    }

    private func restoreCustomAdjustmentStyle(_ style: CustomAdjustmentStyle, at index: Int) {
        do {
            customStyles = try CustomStyleStore.shared.restore(style, at: index)
            succeeded(doing: "restore the style")
            let name = customStyles.first(where: { $0.id == style.id })?.name ?? style.name
            status = name == style.name
                ? "Restored “\(name)”."
                : "Restored as “\(name)”, because another style now uses its old name."
        } catch {
            report(error, doing: "restore the style")
        }
    }

    // MARK: Coalescing & Formatting Helpers

    /// Returns a continuous edit key when exactly one scalar or one tonal-RGB range changed in `PictureAdjustments`.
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
            // One key for the range, not each channel: the colour wheel moves all three in one drag.
            for range in TonalRGBRange.allCases
            where TonalRGBChannel.allCases.contains(where: { old.rgb[range, $0] != next.rgb[range, $0] }) {
                changed.append("rgb.\(range.rawValue)")
            }
        }
        if old.temporalNoiseReduction != next.temporalNoiseReduction {
            return nil
        }
        if old.curve != next.curve { changed.append("curve") }
        if old.colours != next.colours {
            // Adding, removing and picking again are steps of their own.
            guard old.colours.map(\.id) == next.colours.map(\.id) else { return nil }
            let fields: [(String, KeyPath<ColourChange, Double>)] = [
                ("hue", \.hue), ("saturation", \.saturation), ("brightness", \.brightness), ("range", \.range), ("feather", \.feather),
            ]
            for (before, after) in zip(old.colours, next.colours) where before != after {
                guard before.sample == after.sample else { return nil }
                for (name, path) in fields where before[keyPath: path] != after[keyPath: path] {
                    changed.append("colour.\(after.id.uuidString).\(name)")
                }
            }
        }
        return changed.count == 1 ? "\(prefix).\(changed[0])" : nil
    }

    /// Returns a continuous edit key when a single slider changed inside an adjustment layer.
    func adjustmentLayerContinuousEditKey(
        id: UUID,
        from old: PictureAdjustments?,
        to next: PictureAdjustments?
    ) -> String? {
        guard old != nil || next != nil else { return nil }
        return pictureContinuousEditKey(
            from: old ?? PictureAdjustments(),
            to: next ?? PictureAdjustments(),
            prefix: "layerAdj.\(id.uuidString)"
        )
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
        if adjustments.hasBrightnessCurve { items.append("Brightness Curve") }
        for change in adjustments.colours where !change.isIdentity { items.append("\(change.sample.colourName) changed") }
        for range in TonalRGBRange.allCases where adjustments.rgb.hasAdjustments(in: range) {
            let channels = TonalRGBChannel.allCases.compactMap { channel -> String? in
                let value = adjustments.rgb[range, channel]
                guard value != 0 else { return nil }
                let pct = value.formatted(.percent.sign(strategy: .always(includingZero: false)).precision(.fractionLength(0)))
                return "\(channel.title.prefix(1)) \(pct)"
            }
            if !channels.isEmpty {
                items.append("Colour Balance \(range.title) (\(channels.joined(separator: ", ")))")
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
        case .selectiveColour: return picture.colours.filter { !$0.isIdentity }.map(\.sample.colourName).joined(separator: ", ")
        case .brightnessCurve: return picture.hasBrightnessCurve ? "Changed" : ""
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
