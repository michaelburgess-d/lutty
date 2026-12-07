import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI

/// Per-subheading reset groups for `PictureAdjustmentControls`.
enum PictureAdjustmentGroup: String, CaseIterable, Sendable {
    case light, color, detail

    var title: String {
        switch self {
        case .light: "Light"
        case .color: "Colour"
        case .detail: "Detail"
        }
    }

    func shotControls(includeVignette: Bool) -> [ShotPictureDelta.Control] {
        switch self {
        case .light:
            [.exposure, .brilliance, .contrast, .highlights, .shadows, .blackPoint]
        case .color:
            [.saturation, .vibrance, .warmth, .tint]
        case .detail:
            includeVignette
                ? [.definition, .noiseReduction, .sharpness, .vignette]
                : [.definition, .noiseReduction, .sharpness]
        }
    }
}

/// Undoable per-subheading reset actions across Styles, Picture, Audio, Text, Media, Batch, and Export.
@MainActor
extension Workspace {
    // MARK: - Styles

    var canResetStyleLayers: Bool {
        guard selection != nil else { return false }
        return !grade.styleLayers.isEmpty
            || grade.look != nil
            || grade.unresolvedCreativeStyle != nil
            || grade.strength != 1
    }

    func resetStyleLayers() {
        sliderEditing(false)
        guard canResetStyleLayers else { return }
        var next = grade
        next.styleLayers = []
        next.look = nil
        next.strength = 1
        selectedStyleLayer = nil
        endBrushing()
        edit("Remove All Layers", scope: .styles, grade: next)
    }

    func canResetStyleLayerSettings(_ layer: StyleLayerDecision) -> Bool {
        guard selection != nil else { return false }
        let defaults = StyleLayerDecision()
        return abs(layer.strength - defaults.strength) > 1e-9
            || layer.texture != nil
            || !layer.enabled
    }

    func resetStyleLayerSettings(_ id: UUID) {
        sliderEditing(false)
        guard selection != nil else { return }
        let defaults = StyleLayerDecision()
        updateStyleLayer(id, "Reset Layer Settings") { layer in
            layer.strength = defaults.strength
            layer.texture = nil
            layer.enabled = true
        }
    }

    func resetStyleLayerTexture(_ id: UUID) {
        sliderEditing(false)
        guard selection != nil else { return }
        updateStyleLayer(id, "Reset Layer Texture") { layer in
            layer.texture = nil
        }
    }

    func canResetStyleLayerMask(_ layer: StyleLayerDecision) -> Bool {
        guard selection != nil else { return false }
        return layer.mask != .whole || !layer.strokes.isEmpty || layer.smartMask != nil || layer.brushTrack != nil
    }

    func resetStyleLayerMask(_ id: UUID) {
        sliderEditing(false)
        guard selection != nil else { return }
        if selectedStyleLayer == id {
            endBrushing()
            setClickMaskEditing(false)
        }
        updateStyleLayer(id, "Reset Layer Mask") { layer in
            layer.mask = .whole
            layer.strokes = []
            layer.smartMask = nil
            layer.brushTrack = nil
        }
        viewerRedraw.send()
    }

    func canResetSmartMaskRefinement(_ layer: StyleLayerDecision) -> Bool {
        guard selection != nil, layer.mask == .smart else { return false }
        var refinement = layer.smartMask?.refinement ?? SmartMaskRefinement()
        refinement.invert = false
        return refinement != SmartMaskRefinement() || !layer.strokes.isEmpty
    }

    func resetSmartMaskRefinement(_ id: UUID) {
        sliderEditing(false)
        guard selection != nil else { return }
        if selectedStyleLayer == id {
            endBrushing()
        }
        updateStyleLayer(id, "Reset Mask Refinement") { layer in
            guard var smart = layer.smartMask else { return }
            let wasInverted = smart.refinement.invert
            smart.refinement = SmartMaskRefinement(invert: wasInverted)
            layer.smartMask = smart
            layer.strokes = []
        }
        viewerRedraw.send()
    }

    var canResetActiveAdjustments: Bool {
        guard selection != nil else { return false }
        if let layer = selectedAdjustmentLayer {
            return layer.hasEffectiveAdjustments
        }
        if isEditingShotPicture {
            return canEditActiveShotPicture && shotPictureAdjustmentsBinding.wrappedValue != PictureAdjustments()
        }
        return grade.picture.withoutDepth != PictureAdjustments()
    }

    func resetActiveAdjustments() {
        guard selection != nil else { return }
        if let layer = selectedAdjustmentLayer {
            resetAdjustmentLayer(layer.id)
        } else if isEditingShotPicture {
            resetActiveShotPicture()
        } else {
            resetWholeImageAdjustments()
        }
    }

    func resetPictureAdjustmentGroup(
        _ group: PictureAdjustmentGroup,
        mode: PictureAdjustmentControls.Mode,
        layerID: UUID? = nil
    ) {
        guard selection != nil else { return }
        switch mode {
        case .clip:
            sliderEditing(false)
            var next = grade
            switch group {
            case .light: next.picture.resetLight()
            case .color: next.picture.resetColor()
            case .detail: next.picture.resetDetail(includeVignette: true)
            }
            guard next.picture != grade.picture else { return }
            edit("Reset \(group.title)", scope: .styles, grade: next)

        case .adjustmentLayer:
            sliderEditing(false)
            guard let layerID else { return }
            updateStyleLayer(layerID, "Reset \(group.title)") { layer in
                guard var adjustments = layer.adjustments else { return }
                switch group {
                case .light: adjustments.resetLight()
                case .color: adjustments.resetColor()
                case .detail: adjustments.resetDetail(includeVignette: false)
                }
                layer.adjustments = adjustments
            }

        case .shotDelta:
            endShotPictureGesture()
            guard canEditActiveShotPicture, let owner = activeShotPictureOwner else { return }
            var next = grade
            guard var delta = next.shotGrades.pictureDelta(for: owner) else { return }
            for control in group.shotControls(includeVignette: true) {
                try? delta.set(nil, for: control)
            }
            try? next.shotGrades.setPictureDelta(delta.isEmpty ? nil : delta, for: owner)
            guard next.shotGrades != grade.shotGrades else { return }
            edit("Reset Shot \(group.title)", scope: .styles, grade: next)
            if !showsShotPictureScope, pictureEditScope != .clip {
                pictureEditScope = .clip
            }
        }
    }

    var canResetStyleLibraryFilters: Bool {
        !styleSearch.isEmpty || styleCollection != nil
    }

    func resetStyleLibraryFilters() {
        styleSearch = ""
        styleCollection = nil
    }

    var canResetSourceSettings: Bool {
        guard let asset = selection else { return false }
        let defaultInput = PreviewMedia.defaultInput(for: asset, inherited: inheritedInput(for: asset))
        let defaultRendering = Grade().rendering
        return grade.input != defaultInput
            || grade.technicalLook != nil
            || grade.rendering != defaultRendering
            || grade.autoMode != .off
            || grade.autoAdjustment != nil
    }

    func resetSourceSettings() {
        sliderEditing(false)
        guard let asset = selection, canResetSourceSettings else { return }
        var next = grade
        next.input = PreviewMedia.defaultInput(for: asset, inherited: inheritedInput(for: asset))
        next.technicalLook = nil
        next.rendering = Grade().rendering
        next.autoMode = .off
        next.autoAdjustment = nil
        edit("Reset Source Settings", scope: .styles, grade: next)
    }

    // MARK: - Picture

    var canResetCrop: Bool {
        guard selection != nil else { return false }
        if layout.safeZoneGuide != .off { return true }
        if cropEditing {
            var fresh = currentDraftGrade()
            fresh.crop = .original
            fresh.customCropRatio = nil
            fresh.cropRectangle = nil
            let defaultRect = fresh.normalizedCrop(for: sourceSize)
            return cropPreset != .original
                || cropRegion.customRatio != nil
                || cropRegion.rect != defaultRect
        }
        return grade.crop != .original
            || grade.customCropRatio != nil
            || grade.cropRectangle != nil
    }

    func resetCrop() {
        geometryDragging = false
        sliderEditing(false)
        guard selection != nil, canResetCrop else { return }
        if layout.safeZoneGuide != .off {
            setSafeZoneGuide(.off)
        }
        var settings = currentDraftGrade()
        settings.crop = .original
        settings.customCropRatio = nil
        settings.cropRectangle = nil
        if cropEditing {
            autoFrameUndo = nil
            autoFrameResult = nil
            cropDragStart = nil
            cropRegion.endInteraction()
            cropRegion.autoFrameReason = nil
            cropRegion.autoFrameHasPendingSuggestion = false
            applyFramingMutation(settings, label: "Reset Crop")
        } else {
            let needsGradeReset = grade.crop != .original
                || grade.customCropRatio != nil
                || grade.cropRectangle != nil
            if needsGradeReset {
                applyFramingMutation(settings, label: "Reset Crop")
            }
        }
    }

    var canResetPerspectiveAndLens: Bool {
        selection != nil && activeGeometry.hasPerspectiveOrLensAdjustments
    }

    func resetPerspectiveAndLens() {
        geometryDragging = false
        sliderEditing(false)
        guard selection != nil, canResetPerspectiveAndLens else { return }
        var settings = currentDraftGrade()
        settings.geometry.resetPerspectiveAndLens()
        settings.geometry = settings.geometry.normalized
        if sourceSize.width > 0, sourceSize.height > 0 {
            let framing = settings.framing(in: CGRect(origin: .zero, size: sourceSize))
            if let existing = settings.cropRectangle {
                settings.cropRectangle = framing.fit(existing)
            } else if !framing.isRectilinear {
                settings.cropRectangle = framing.largest(aspect: settings.effectiveCropRatio ?? framing.baseAspect)
            }
        }
        applyFramingMutation(settings, label: "Reset Perspective & Lens")
    }

    var canResetBokehOptions: Bool {
        selection != nil && grade.picture.effectiveDepth.hasBokehOptionAdjustments
    }

    func resetBokehOptions() {
        depthSliderEditing(false)
        guard selection != nil, canResetBokehOptions else { return }
        var next = grade
        var depth = next.picture.effectiveDepth
        depth.resetBokehOptions()
        next.picture.depth = (depth.blur == LensBlurSettings() && depth.haze == AtmosphericHazeSettings())
            ? nil
            : depth
        edit("Reset Bokeh Options", scope: .picture, grade: next)
        viewerRedraw.send()
    }

    var canResetStabilisation: Bool {
        guard isVideo, selection != nil else { return false }
        return grade.stabilisation != StabilisationSettings()
            || stabilisationSession.isAnalysing
            || grade.stabilisationSolution != nil
    }

    func resetStabilisation() {
        sliderEditing(false)
        guard isVideo, selection != nil, canResetStabilisation else { return }
        leaveCropOrConfirm { [weak self] in
            guard let self, self.isVideo, self.selection != nil, self.canResetStabilisation else { return }
            if self.stabilisationSession.isAnalysing || self.stabilisationSession.task != nil {
                self.stabilisationSession.cancelAnalysis(jobs: self.jobs)
            }
            self.stabilisationSession.pendingRollingShutterLevel = nil
            self.stabilisationSession.failedRollingShutterLevel = nil
            self.stabilisationSession.previewSolution = nil
            self.stabilisationSession.exportPreviewSolutionCache = nil
            if self.grade.stabilisation != StabilisationSettings() || self.grade.stabilisationSolution != nil {
                var next = self.grade
                next.stabilisation = StabilisationSettings()
                next.stabilisationSolution = nil
                self.stabilisationSession.solvingSynchronously = true
                self.edit("Reset Stabilisation", scope: .picture, grade: next)
                self.stabilisationSession.solvingSynchronously = false
            }
            self.stabilisationSession.state = self.stabilisationSession.cachedTrack != nil ? .ready(cached: true) : .idle
            self.stabilisationSession.solutionRevision &+= 1
            self.requestViewerRedraw()
        }
    }

    var canResetStabilisationAdvanced: Bool {
        isVideo && selection != nil && grade.stabilisation.hasAdvancedAdjustments
    }

    func resetStabilisationAdvanced() {
        sliderEditing(false)
        guard isVideo, selection != nil, canResetStabilisationAdvanced else { return }
        leaveCropOrConfirm { [weak self] in
            guard let self, self.isVideo, self.selection != nil, self.canResetStabilisationAdvanced else { return }
            self.stabilisationSession.pendingRollingShutterLevel = nil
            var next = self.grade
            next.stabilisation.resetAdvanced()
            self.edit("Reset Rolling Shutter & Lock", scope: .picture, grade: next)
        }
    }

    // MARK: - Audio

    func resetAudioTrack() {
        sliderEditing(false)
        guard selection != nil, grade.audio.hasTrackAdjustments else { return }
        var next = grade
        next.audio.resetTrack()
        edit("Reset Track", scope: .audio, grade: next)
    }

    func resetAudioEqualizer() {
        sliderEditing(false)
        guard selection != nil, grade.audio.hasEQAdjustments else { return }
        var next = grade
        next.audio.resetEqualizer()
        edit("Reset Equaliser", scope: .audio, grade: next)
    }

    func resetAudioLevel() {
        sliderEditing(false)
        guard selection != nil, grade.audio.hasLevelAdjustments else { return }
        var next = grade
        next.audio.resetLevel()
        edit("Reset Loudness", scope: .audio, grade: next)
    }

    func resetAudioCleanup() {
        sliderEditing(false)
        guard selection != nil, grade.audio.hasCleanupAdjustments else { return }
        var next = grade
        next.audio.resetCleanup()
        edit("Reset Cleanup", scope: .audio, grade: next)
    }

    // MARK: - Text

    var canResetSelectedTextPresetStyle: Bool {
        guard selection != nil,
              let id = selectedTextOverlay,
              let selected = grade.textOverlays.first(where: { $0.id == id }) else {
            return false
        }
        let defaults = selected.presetID.flatMap(TextPreset.init(rawValue:))?.overlay() ?? TextOverlay(kind: selected.kind)
        return selected.fontName != defaults.fontName
            || selected.alignment != defaults.alignment
            || selected.position != defaults.position
    }

    func resetSelectedTextPresetStyle() {
        sliderEditing(false)
        guard selection != nil,
              let id = selectedTextOverlay,
              let index = grade.textOverlays.firstIndex(where: { $0.id == id }) else {
            return
        }
        var next = grade
        let selected = next.textOverlays[index]
        let defaults = selected.presetID.flatMap(TextPreset.init(rawValue:))?.overlay() ?? TextOverlay(kind: selected.kind)
        next.textOverlays[index].fontName = defaults.fontName
        next.textOverlays[index].alignment = defaults.alignment
        next.textOverlays[index].position = defaults.position
        guard next.textOverlays != grade.textOverlays else { return }
        edit("Reset Text Style", scope: .text, grade: next)
    }

    func clearTextOverlays() {
        sliderEditing(false)
        guard selection != nil, !grade.textOverlays.isEmpty else { return }
        var next = grade
        next.textOverlays = []
        selectedTextOverlay = nil
        edit("Remove All Text Layers", scope: .text, grade: next)
    }

    func resetTextOverlayCanvasScale(_ id: UUID) {
        automation.finishGesture()
        guard selection != nil,
              let index = grade.textOverlays.firstIndex(where: { $0.id == id }) else {
            return
        }
        var next = grade
        guard (next.textOverlays[index].scaleX ?? 1) != 1 || (next.textOverlays[index].scaleY ?? 1) != 1 else { return }
        next.textOverlays[index].scaleX = nil
        next.textOverlays[index].scaleY = nil
        edit("Reset Canvas Scale", scope: .text, grade: next)
    }

    // MARK: - Media & Batch

    var canResetMediaSearchAndFilter: Bool {
        !mediaSearch.isEmpty
            || mediaKind != .all
            || activeFiltersIncludeCull
            || mediaSort != .name
            || mediaGroup != .none
            || workflow.mediaMarkFilter != nil
    }

    func resetMediaSearchAndFilter() {
        mediaSearch = ""
        mediaKind = .all
        clearAllMediaFilters()
        mediaSort = .name
        mediaGroup = .none
        workflow.mediaMarkFilter = nil
    }

    var canResetBatchSelectionSection: Bool {
        !batchSelection.isEmpty || mediaSort != .name || mediaGroup != .none
    }

    func resetBatchSelectionSection() {
        clearSelection()
        mediaSort = .name
        mediaGroup = .none
    }

    // MARK: - Export

    var isExportOutputSettingsDefault: Bool {
        exportAspect == .keep
            && exportFill == .color
            && exportFillColor == "000000"
            && abs(exportMatteWidth - ProductionExport.defaultMatteWidth) < 1e-9
            && exportMatteColor == ProductionExport.defaultMatteColor
            && exportScope == .current
            && exportDirectory == nil
            && exportLocation == activeExportBaseTarget.defaultIncludeLocation
            && exportIncludeMetadata
            && exportAutoTrackMasks
            && exportDPI == nil
            && deliveryBudget == DeliveryBudget()
            && exportFrameProcessing == ExportFrameProcessing()
            && printFormatOverride == nil
            && printOrientation == "auto"
            && printColorSpace == .sRGB
            && printBitDepth == 16
            && portfolioFormat == .jpeg
            && portfolioColorSpace == .displayP3
            && pngAlphaBitDepth == 8
            && pngAlphaColorSpace == .displayP3
            && archivalTIFFCompression == "lzw"
            && archivalTIFFColorSpace == .displayP3
            && hdrHEIFQuality == "0.9"
            && hdrHEIFColorSpace == .displayP3
            && verticalHDCodec == "h264"
            && verticalHDDynamicRange == .sdr
            && highDefCodec == "prores"
            && highDefDynamicRange == .sdr
            && highDefColorSpace == .sRGB
            && customExport == CustomExportSettings(longEdge: "1920")
            && !instagramStillAutoFit
            && instagramReelDynamicRange == .sdr
            && !exportReelCover
            && carouselSplitSlides == 0
            && abs(carouselSplitAlignment) < 1e-9
    }

    func resetExportOutputSettings() {
        let defaultLocation = activeExportBaseTarget.defaultIncludeLocation
        exportAspect = .keep
        exportFill = .color
        exportFillColor = "000000"
        exportMatteWidth = ProductionExport.defaultMatteWidth
        exportMatteColor = ProductionExport.defaultMatteColor
        exportScope = .current
        exportDirectory = nil
        exportLocation = defaultLocation
        exportIncludeMetadata = true
        exportAutoTrackMasks = true
        exportDPI = nil
        deliveryBudget = DeliveryBudget()
        exportFrameProcessing = ExportFrameProcessing()
        printFormatOverride = nil
        printOrientation = "auto"
        printColorSpace = .sRGB
        printBitDepth = 16
        portfolioFormat = .jpeg
        portfolioColorSpace = .displayP3
        pngAlphaBitDepth = 8
        pngAlphaColorSpace = .displayP3
        archivalTIFFCompression = "lzw"
        archivalTIFFColorSpace = .displayP3
        hdrHEIFQuality = "0.9"
        hdrHEIFColorSpace = .displayP3
        verticalHDCodec = "h264"
        verticalHDDynamicRange = .sdr
        highDefCodec = "prores"
        highDefDynamicRange = .sdr
        highDefColorSpace = .sRGB
        customExport = CustomExportSettings(longEdge: "1920")
        instagramStillAutoFit = false
        instagramReelDynamicRange = .sdr
        exportReelCover = false
        carouselSplitSlides = 0
        carouselSplitAlignment = 0
    }
}
