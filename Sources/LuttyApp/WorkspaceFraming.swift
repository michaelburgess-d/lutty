import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Picture page framing: explicit crop drafts (O-3/O-4), live geometry (O-14), and Auto Frame.
@MainActor
extension Workspace {
    /// Projects the active framing canvas into the preview viewport using the live viewer `zoom` and `pan`,
    /// so crop handles stay aligned when the viewer is magnified during crop editing (UX-060).
    func cropCanvasFrame(in pointSize: CGSize, displayScale: CGFloat) -> CGRect {
        let canvas = (cropEditing ? activeFraming : currentFraming).canvas.size
        guard canvas.width > 0, canvas.height > 0, pointSize.width > 0, pointSize.height > 0 else { return .zero }
        let drawable = viewerMetrics.resolvedDrawableSize(for: pointSize, displayScale: displayScale)
        guard drawable.width >= 1, drawable.height >= 1 else { return .zero }
        let pixelPan = CGSize(
            width: pan.width * (drawable.width / pointSize.width),
            height: pan.height * (drawable.height / pointSize.height)
        )
        guard let fit = PictureFit(
            extent: CGRect(origin: .zero, size: canvas),
            in: drawable,
            zoom: zoom,
            pan: pixelPan,
            anchor: pictureAnchor
        ), let projected = fit.projected(to: pointSize) else { return .zero }
        return projected.flippedFrame
    }

    /// Enters explicit crop editing (O-3). Leaves conflicting canvas modes and keeps playback running (UX-059).
    func beginCrop() {
        // Retouch, depth focus picking, and crop editing share the viewer.
        if retouchEditing { endRetouch(resumeCrop: false) }
        if depthSession.isPickingFocus { endPickingDepthFocus() }
        if depthSession.cinematicFocus.isPickingSubject { endChoosingCinematicFocus() }
        guard !cropEditing, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let rectangle = grade.normalizedCrop(for: sourceSize)
        if cropPreset != grade.crop { cropPreset = grade.crop }
        cropRegion.geometry = grade.geometry
        cropRegion.customRatio = grade.customCropRatio
        if cropRegion.variants != grade.cropVariants { cropRegion.variants = grade.cropVariants }
        if cropRegion.rect != rectangle { cropRegion.rect = rectangle }
        cropDragStart = nil
        geometryDragging = false
        cropRegion.endInteraction()
        cropRegion.pendingDraftTransition = nil
        cropRegion.savedVariantStagedNotice = nil
        cropRegion.autoFrameReason = nil
        cropRegion.autoFrameHasPendingSuggestion = false
        autoFrameUndo = nil
        autoFrameResult = nil
        cropEditing = true
        updateStabilisationCropPreview()
    }

    /// Whether the draft differs from the saved framing in a way Apply would record.
    var cropDraftChanged: Bool {
        guard cropEditing else { return false }
        let draftRatio = cropPreset == .custom ? cropRegion.customRatio : nil
        let savedRatio = grade.crop == .custom ? grade.customCropRatio : nil
        return cropPreset != grade.crop || draftRatio != savedRatio ||
            cropRegion.rect != grade.normalizedCrop(for: sourceSize) ||
            cropRegion.geometry.normalized != grade.geometry.normalized ||
            cropRegion.variants != grade.cropVariants
    }

    /// True when leaving Picture, switching file, or entering a conflicting tool must prompt O-4 (`Apply crop?`).
    var cropDraftNeedsConfirmation: Bool {
        cropEditing && cropDraftChanged
    }

    /// Leaves crop editing cleanly before running `proceed` (O-4):
    /// - Not cropping: runs `proceed` immediately.
    /// - Unchanged crop draft: closes the draft quietly with no prompt or undo entry, then runs `proceed`.
    /// - Changed crop draft: presents `"Apply crop?"` (`[Apply] [Discard] [Keep Editing]`) and runs `proceed`
    ///   only after Apply or Discard.
    func leaveCropOrConfirm(then proceed: @escaping @MainActor () -> Void) {
        guard cropEditing else {
            proceed()
            return
        }
        guard cropDraftChanged else {
            cancelCrop()
            proceed()
            return
        }
        cropRegion.pendingDraftTransition = .init(proceed: proceed)
    }

    /// Carries out the user's answer to the O-4 `"Apply crop?"` sheet.
    func resolveCropDraftDecision(_ decision: CanvasModeDraftDecision) {
        let pending = cropRegion.pendingDraftTransition
        cropRegion.pendingDraftTransition = nil
        switch decision {
        case .apply:
            finishCrop()
            pending?.proceed()
        case .discard:
            cancelCrop()
            pending?.proceed()
        case .keepEditing:
            break
        }
    }

    /// Saved crops as the Picture page shows them: the draft's while the canvas is open.
    var activeCropVariants: [String: CGRect] { cropEditing ? cropRegion.variants : grade.cropVariants }

    /// The variant key for the active crop ratio, or `nil` for Original (UX-063).
    var activeCropVariantKey: String? {
        let preset = activeCropPreset
        guard preset != .original else { return nil }
        if preset == .custom {
            return activeCustomCropRatio.map(FrameCrop.formatRatio)
        }
        return preset.rawValue
    }

    /// True when a saved crop already exists for `preset`.
    func hasSavedCropVariant(for preset: FrameCrop) -> Bool {
        guard preset != .original else { return false }
        let key: String?
        if preset == .custom {
            key = activeCustomCropRatio.map(FrameCrop.formatRatio)
        } else {
            key = preset.rawValue
        }
        guard let key, let rect = activeCropVariants[key] else { return false }
        return CropGeometry.isValid(rect)
    }

    /// Active delivered pixel size for Crop Scale readout and persistent crop readout (UX-060, UX-068).
    var activeCropPixelSize: (width: Int, height: Int) {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return (0, 0) }
        let framing = activeFraming
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        let size = framing.pixels(rect).size
        return (max(1, Int(size.width)), max(1, Int(size.height)))
    }

    /// Inline upscale preflight notice when the kept crop width falls below the active export preset's width (UX-068).
    var activeCropUpscaleWarning: String? {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let kept = activeCropPixelSize
        guard kept.width > 0 else { return nil }
        guard let definition = ExportPresetCatalog.definition(for: activeExportBaseTarget.rawValue),
              let presetWidth = definition.dimensions.width, presetWidth > 0 else {
            return nil
        }
        let targetWidth: Int
        if definition.autoOrientFixedSize, let presetHeight = definition.dimensions.height, presetHeight > 0 {
            let cropLandscape = kept.width > kept.height
            targetWidth = cropLandscape ? max(presetWidth, presetHeight) : min(presetWidth, presetHeight)
        } else {
            targetWidth = presetWidth
        }
        guard kept.width < targetWidth else { return nil }
        return "Below \(activeExportPresetTitle)'s \(targetWidth) px width; export will upscale."
    }

    /// Whether resizing the draft keeps its aspect ratio.
    var cropAspectLocked: Bool {
        cropPreset != .original && (cropPreset != .custom || cropRegion.customRatio != nil)
    }

    /// Applies an aspect ratio preset. When calm (`!cropEditing`), commits in one undo step without entering crop
    /// editing (O-3, UX-062); when cropping, updates the open crop draft. Always loads any saved variant for that ratio.
    func setCropPreset(_ preset: FrameCrop) {
        if cropEditing {
            cropDragStart = nil
            geometryDragging = false
            cropRegion.endInteraction()
            cropPreset = preset
            if preset == .custom, cropRegion.customRatio == nil {
                cropRegion.customRatio = grade.customCropRatio ?? 1.6
            }
            let variantKey = preset == .custom
                ? cropRegion.customRatio.map(FrameCrop.formatRatio) : preset.rawValue
            if let key = variantKey, let saved = cropRegion.variants[key], CropGeometry.isValid(saved) {
                cropRegion.rect = activeFraming.fit(saved)
            } else {
                var centered = Grade()
                centered.crop = preset
                centered.customCropRatio = preset == .custom ? cropRegion.customRatio : nil
                centered.geometry = cropRegion.geometry
                cropRegion.rect = centered.normalizedCrop(for: sourceSize)
            }
            cropRegion.autoFrameReason = nil
            cropRegion.autoFrameHasPendingSuggestion = false
            updateStabilisationCropPreview()
        } else {
            var settings = grade
            settings.crop = preset
            if preset == .custom, settings.customCropRatio == nil {
                settings.customCropRatio = 1.6
            }
            let variantKey = preset == .custom
                ? settings.customCropRatio.map(FrameCrop.formatRatio) : preset.rawValue
            if let key = variantKey, let saved = settings.cropVariants[key], CropGeometry.isValid(saved) {
                let framing = settings.framing(in: CGRect(origin: .zero, size: sourceSize))
                settings.cropRectangle = sourceSize.width > 0 && sourceSize.height > 0 ? framing.fit(saved) : saved
            } else {
                settings.cropRectangle = nil
            }
            edit("Set Aspect Ratio", scope: .picture, grade: settings)
            syncCropRegionFromGrade()
        }
    }

    func setCustomCropRatio(_ ratio: Double) {
        guard ratio.isFinite, FrameCrop.customRatioRange.contains(ratio) else { return }
        let key = FrameCrop.formatRatio(ratio)
        if cropEditing {
            cropDragStart = nil
            geometryDragging = false
            cropRegion.endInteraction()
            cropPreset = .custom
            cropRegion.customRatio = ratio
            if let saved = cropRegion.variants[key], CropGeometry.isValid(saved) {
                cropRegion.rect = activeFraming.fit(saved)
            } else {
                var centered = Grade()
                centered.crop = .custom
                centered.customCropRatio = ratio
                centered.geometry = cropRegion.geometry
                cropRegion.rect = centered.normalizedCrop(for: sourceSize)
            }
            cropRegion.autoFrameReason = nil
            cropRegion.autoFrameHasPendingSuggestion = false
            updateStabilisationCropPreview()
        } else {
            var settings = grade
            settings.crop = .custom
            settings.customCropRatio = ratio
            if let saved = settings.cropVariants[key], CropGeometry.isValid(saved) {
                let framing = settings.framing(in: CGRect(origin: .zero, size: sourceSize))
                settings.cropRectangle = sourceSize.width > 0 && sourceSize.height > 0 ? framing.fit(saved) : saved
            } else {
                settings.cropRectangle = nil
            }
            edit("Set Custom Aspect Ratio", scope: .picture, grade: settings)
            syncCropRegionFromGrade()
        }
    }

    func finishCrop() {
        guard cropEditing else { return }
        let normalizedGeometry = cropRegion.geometry.normalized
        if cropDraftChanged {
            var settings = grade
            settings.crop = cropPreset
            settings.customCropRatio = cropPreset == .custom ? cropRegion.customRatio : nil
            settings.geometry = normalizedGeometry
            settings.cropRectangle = cropRegion.rect
            // Saved crops follow the draft's turns and flips, so they are committed, undone and redone with it.
            settings.cropVariants = cropRegion.variants
            if let mode = replayableAutoFrameMode() {
                recordedAutoFrameMode = mode
                edit("Auto Frame", scope: .picture, grade: settings)
                recordedAutoFrameMode = nil
            } else {
                grade = settings
            }
        }
        cancelCrop()
        // Every way of applying counts: the button, Return and the canvas bar.
        if let run = tutorials.run, run.source == selection, run.steps.contains(where: { $0.target == .crop(grade.crop) }) {
            tutorials.perform(.applyCrop)
        }
    }

    func cancelCrop() {
        stopAutoFrame()
        autoFrameUndo = nil
        autoFrameResult = nil
        cropRegion.pendingDraftTransition = nil
        cropRegion.savedVariantStagedNotice = nil
        cropRegion.autoFrameReason = nil
        cropRegion.autoFrameHasPendingSuggestion = false
        cropEditing = false
        syncCropRegionFromGrade()
        updateStabilisationCropPreview()
        // A draft-only RAW lens change is discarded with the draft, so show the saved setting again.
        refreshRawLensPreview()
    }

    /// Clears transient crop interaction state and keeps `cropRegion` strictly synced with the committed `grade`.
    private func syncCropRegionFromGrade() {
        cropDragStart = nil
        geometryDragging = false
        cropRegion.endInteraction()
        if cropPreset != grade.crop { cropPreset = grade.crop }
        cropRegion.geometry = grade.geometry
        cropRegion.customRatio = grade.customCropRatio
        if cropRegion.variants != grade.cropVariants { cropRegion.variants = grade.cropVariants }
        if sourceSize.width > 0, sourceSize.height > 0 {
            let committedRect = grade.normalizedCrop(for: sourceSize)
            if cropRegion.rect != committedRect { cropRegion.rect = committedRect }
        } else if cropRegion.rect != CropGeometry.full {
            cropRegion.rect = CropGeometry.full
        }
    }

    /// The Auto Frame mode to record for Apply, when the draft is exactly an Auto Frame suggestion made from the
    /// saved framing. Then a workflow reanalyses each target instead of copying this asset's numbers. A crop
    /// adjusted by hand after the suggestion, or a suggestion made on top of an unsaved turn, flip or
    /// correction, is recorded as the numbers it ended with.
    private func replayableAutoFrameMode() -> AutoFrameMode? {
        guard let applied = autoFrameResult, let before = autoFrameUndo else { return nil }
        let draft = currentDraftGrade()
        guard draft.crop == applied.draft.crop, draft.customCropRatio == applied.draft.customCropRatio,
              draft.geometry.normalized == applied.draft.geometry.normalized,
              draft.cropRectangle == applied.draft.cropRectangle, draft.cropVariants == applied.draft.cropVariants else {
            return nil
        }
        // The suggestion must have started from the saved geometry and saved crops, and from either the saved
        // rectangle or the default rectangle for the chosen shape, which is where a replay starts too.
        var fresh = Grade()
        fresh.crop = before.crop
        fresh.customCropRatio = before.customCropRatio
        fresh.geometry = before.geometry
        let startingRect = before.cropRectangle
        guard before.geometry.normalized == grade.geometry.normalized, before.cropVariants == grade.cropVariants,
              startingRect == grade.normalizedCrop(for: sourceSize) || startingRect == fresh.normalizedCrop(for: sourceSize) else {
            return nil
        }
        return applied.mode
    }

    func saveCurrentCropVariant() {
        guard selection != nil else { return }
        let preset = activeCropPreset
        guard preset != .original else { return }
        let key: String
        if preset == .custom, let ratio = activeCustomCropRatio {
            key = FrameCrop.formatRatio(ratio)
        } else {
            key = preset.rawValue
        }
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        guard CropGeometry.isValid(rect) else { return }
        if cropEditing {
            cropRegion.variants[key] = rect
            cropRegion.savedVariantStagedNotice = "Will be saved when you apply the crop."
            reportCrop("Will be saved when you apply the crop.")
            return
        }
        var settings = grade
        settings.cropVariants[key] = rect
        edit("Save \(key) Crop Variant", scope: .picture, grade: settings)
    }

    func selectCropVariant(_ key: String) {
        guard let rect = activeCropVariants[key], CropGeometry.isValid(rect) else { return }
        if cropEditing {
            cropDragStart = nil
            geometryDragging = false
            cropRegion.endInteraction()
            if let preset = FrameCrop(rawValue: key) {
                cropPreset = preset
                cropRegion.customRatio = nil
            } else if let ratio = FrameCrop.parseRatio(key) {
                cropPreset = .custom
                cropRegion.customRatio = ratio
            }
            cropRegion.rect = activeFraming.fit(rect)
            cropRegion.autoFrameReason = nil
            cropRegion.autoFrameHasPendingSuggestion = false
            updateStabilisationCropPreview()
        } else {
            var settings = grade
            if let preset = FrameCrop(rawValue: key) {
                settings.crop = preset
                settings.customCropRatio = nil
            } else if let ratio = FrameCrop.parseRatio(key) {
                settings.crop = .custom
                settings.customCropRatio = ratio
            }
            let framing = settings.framing(in: CGRect(origin: .zero, size: sourceSize))
            settings.cropRectangle = sourceSize.width > 0 && sourceSize.height > 0 ? framing.fit(rect) : rect
            edit("Load Saved \(key) Crop", scope: .picture, grade: settings)
            syncCropRegionFromGrade()
        }
    }

    /// Live rotate (O-14): commits immediately as one undo step; if a crop draft is open, carries the draft box
    /// and draft variants along inside the rotated quad so the crop box remains a pending draft.
    func turnPicture(clockwise: Bool) {
        guard selection != nil, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let label = clockwise ? "Rotate Right" : "Rotate Left"
        var committed = grade
        committed.turnPicture(clockwise: clockwise, sourceSize: sourceSize)
        edit(label, scope: .picture, grade: committed)
        if cropEditing {
            cropDragStart = nil
            geometryDragging = false
            cropRegion.endInteraction()
            var draft = currentDraftGrade()
            draft.turnPicture(clockwise: clockwise, sourceSize: sourceSize)
            cropPreset = draft.crop
            cropRegion.customRatio = draft.customCropRatio
            cropRegion.geometry = committed.geometry
            cropRegion.variants = draft.cropVariants
            cropRegion.rect = draft.normalizedCrop(for: sourceSize)
            updateStabilisationCropPreview()
        } else {
            syncCropRegionFromGrade()
        }
    }

    /// Live flip (O-14): commits immediately as one undo step; if a crop draft is open, carries the draft box
    /// and draft variants along so the crop box remains a pending draft.
    func flipPicture(horizontal: Bool) {
        guard selection != nil else { return }
        let label = horizontal ? "Flip Horizontal" : "Flip Vertical"
        var committed = grade
        committed.flipPicture(horizontal: horizontal)
        edit(label, scope: .picture, grade: committed)
        if cropEditing {
            cropDragStart = nil
            geometryDragging = false
            cropRegion.endInteraction()
            var draft = currentDraftGrade()
            draft.flipPicture(horizontal: horizontal)
            cropPreset = draft.crop
            cropRegion.customRatio = draft.customCropRatio
            cropRegion.geometry = committed.geometry
            cropRegion.variants = draft.cropVariants
            cropRegion.rect = draft.normalizedCrop(for: sourceSize)
            updateStabilisationCropPreview()
        } else {
            syncCropRegionFromGrade()
        }
    }

    func swapCropOrientation() {
        guard selection != nil, sourceSize.width > 0, sourceSize.height > 0 else { return }
        var settings = currentDraftGrade()
        settings.swapCropOrientation(sourceSize: sourceSize)
        applyFramingMutation(settings, label: "Swap Crop Orientation")
    }

    func resetGeometry() {
        guard selection != nil else { return }
        var settings = currentDraftGrade()
        guard !settings.geometry.isIdentity else { return }
        settings.geometry = PictureGeometry()
        settings.cropRectangle = nil
        applyFramingMutation(settings, label: "Reset Geometry")
    }

    private var scaleReference: CGRect {
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        let canvas = activeFraming.canvas
        let aspect = rect.width * canvas.width / max(1e-9, rect.height * canvas.height)
        return activeFraming.largest(aspect: aspect)
    }

    var cropScale: Double {
        let rect = cropEditing ? cropRegion.rect : grade.normalizedCrop(for: sourceSize)
        return max(1, scaleReference.width / max(1e-9, rect.width))
    }

    /// Resizes the crop around its centre (UX-060, O-14). Never auto-enters crop editing when calm; commits live
    /// onto `grade.cropRectangle` outside a crop draft, or updates `cropRegion.rect` while a crop draft is open.
    func setCropScale(_ scale: Double) {
        guard selection != nil, sourceSize.width > 0, sourceSize.height > 0, scale >= 1 else { return }
        let reference = scaleReference
        if cropEditing {
            let rect = cropRegion.rect
            cropRegion.rect = activeFraming.place(
                size: CGSize(width: reference.width / scale, height: reference.height / scale),
                near: CGPoint(x: rect.midX, y: rect.midY)
            )
            updateStabilisationCropPreview()
        } else {
            let rect = grade.normalizedCrop(for: sourceSize)
            let placed = activeFraming.place(
                size: CGSize(width: reference.width / scale, height: reference.height / scale),
                near: CGPoint(x: rect.midX, y: rect.midY)
            )
            var settings = grade
            settings.cropRectangle = placed
            grade = settings
        }
    }

    func geometryBinding(_ keyPath: WritableKeyPath<PictureGeometry, Double>) -> Binding<Double> {
        Binding(
            get: { self.activeGeometry[keyPath: keyPath] },
            set: { self.setGeometryField(keyPath, to: $0) }
        )
    }

    func geometryBoolBinding(_ keyPath: WritableKeyPath<PictureGeometry, Bool>) -> Binding<Bool> {
        Binding(
            get: { self.activeGeometry[keyPath: keyPath] },
            set: { value in
                var settings = self.currentDraftGrade()
                settings.geometry[keyPath: keyPath] = value
                self.applyFramingMutation(settings, label: "Adjust Lens Correction")
            }
        )
    }

    /// Commits a geometry slider field live (O-14) without starting a crop draft. Coalesces slider drags via
    /// `Workspace.continuousEditKey` + `sliderEditing`. If a crop draft is already open, commits geometry live
    /// and carries `cropRegion.rect` inside the updated quad so the crop box remains a pending draft.
    func setGeometryField(_ keyPath: WritableKeyPath<PictureGeometry, Double>, to value: Double) {
        setGeometryFieldLive(keyPath, to: value, carryReference: nil)
    }

    /// Live geometry setter with optional carried-crop reference so dragging a slider out and back returns the
    /// crop to where the drag started instead of leaving it shrunk (UX-064, O-14).
    func setGeometryFieldLive(
        _ keyPath: WritableKeyPath<PictureGeometry, Double>,
        to value: Double,
        carryReference: (rect: CGRect, geometry: PictureGeometry, keepAspect: Bool)?
    ) {
        guard selection != nil else { return }
        var committed = grade
        committed.geometry[keyPath: keyPath] = value
        if committed.geometry.hasPerspective, committed.geometry.focalLength35 == nil, let detectedFocalLength35 {
            committed.geometry.focalLength35 = detectedFocalLength35
        }
        committed.geometry = committed.geometry.normalized
        let size = sourceSize
        if size.width > 0, size.height > 0 {
            let source = CGRect(origin: .zero, size: size)
            let framing = committed.framing(in: source)
            if !cropEditing, let carry = carryReference {
                let carried = framing.carry(
                    carry.rect,
                    from: PictureFraming(source: source, geometry: carry.geometry),
                    keepingAspect: carry.keepAspect
                )
                committed.cropRectangle = carried
            } else if let existing = committed.cropRectangle {
                committed.cropRectangle = framing.fit(existing)
            } else if !framing.isRectilinear {
                committed.cropRectangle = framing.largest(aspect: committed.effectiveCropRatio ?? framing.baseAspect)
            }
        }
        grade = committed

        if cropEditing {
            objectWillChange.send()
            let previousGeometry = cropRegion.geometry
            cropRegion.geometry = committed.geometry
            if size.width > 0, size.height > 0 {
                let source = CGRect(origin: .zero, size: size)
                let newFraming = PictureFraming(source: source, geometry: committed.geometry)
                if let carry = carryReference {
                    cropRegion.rect = newFraming.carry(
                        carry.rect,
                        from: PictureFraming(source: source, geometry: carry.geometry),
                        keepingAspect: carry.keepAspect
                    )
                } else {
                    cropRegion.rect = newFraming.carry(
                        cropRegion.rect,
                        from: PictureFraming(source: source, geometry: previousGeometry),
                        keepingAspect: cropAspectLocked
                    )
                }
            }
            updateStabilisationCropPreview()
        }
    }

    private static let autoFrameSearching = "Looking for a frame…"

    func runAutoFrame(mode: AutoFrameMode = .auto) {
        guard let asset = selection, sourceSize != .zero else {
            status = "Waiting for a picture to frame."
            return
        }
        beginCrop()
        guard cropEditing else { return }
        stopAutoFrame()
        cropRegion.autoFrameReason = nil
        cropRegion.autoFrameHasPendingSuggestion = false
        let settings = currentDraftGrade()
        let engine = previewEngine
        autoFrameRequest += 1
        let request = autoFrameRequest
        autoFraming = true
        status = Self.autoFrameSearching
        autoFrameTask = Task {
            let analysis = Task.detached(priority: .userInitiated) {
                try await engine.frameAdvice(for: asset, grade: settings, mode: mode)
            }
            let outcome: Result<FrameAdvice, Error>
            do {
                outcome = .success(try await withTaskCancellationHandler { try await analysis.value } onCancel: { analysis.cancel() })
            } catch {
                outcome = .failure(error)
            }
            // A newer request or a cancel already cleaned up; this result belongs to nobody.
            guard autoFrameRequest == request, autoFraming, !Task.isCancelled else { return }
            autoFrameTask = nil
            autoFraming = false
            guard selection == asset, cropEditing else {
                if status == Self.autoFrameSearching { status = selection?.itemName ?? "" }
                return
            }
            let advice: FrameAdvice
            switch outcome {
            case .success(let value):
                succeeded(doing: "find a better crop")
                advice = value
            case .failure(let error):
                let failure = FailureText(doing: "find a better crop", unaffected: "The crop is unchanged.", error: error)
                cropRegion.autoFrameReason = failure.text
                cropRegion.autoFrameHasPendingSuggestion = false
                report(failure)
                return
            }
            // A held handle, pinch or slider is an edit in progress even before it has moved anything.
            guard cropDragStart == nil, cropRegion.pinchStart == nil, !geometryDragging,
                  settings.geometry == activeGeometry, settings.cropRectangle == cropRegion.rect,
                  settings.crop == cropPreset, settings.customCropRatio == currentDraftGrade().customCropRatio else {
                reportCrop("Kept your newer crop edit.")
                return
            }
            // Say why nothing was suggested: a face the crop would cut, frames that disagree, or nothing to fix.
            guard let suggestion = advice.suggestion else {
                let summary = advice.summary.isEmpty ? "Framing already looks good." : advice.summary
                cropRegion.autoFrameReason = summary
                cropRegion.autoFrameHasPendingSuggestion = false
                reportCrop(summary)
                return
            }
            autoFrameUndo = settings
            cropRegion.geometry = suggestion.geometry
            cropRegion.rect = activeFraming.fit(suggestion.rectangle)
            updateStabilisationCropPreview()
            autoFrameResult = (mode, currentDraftGrade())
            cropRegion.autoFrameReason = suggestion.reason
            cropRegion.autoFrameHasPendingSuggestion = true
            reportCrop("\(suggestion.reason). Apply to keep it, or Undo to go back.")
        }
    }

    /// Cancels a pending Auto Frame and clears its progress state so nothing reads as still working.
    private func stopAutoFrame() {
        guard autoFraming || autoFrameTask != nil else { return }
        autoFrameTask?.cancel()
        autoFrameTask = nil
        autoFrameRequest += 1
        autoFraming = false
        if status == Self.autoFrameSearching { status = selection?.itemName ?? "" }
    }

    /// Steps the draft back to how it was before the last Auto Frame suggestion.
    func revertAutoFrameSuggestion() -> Bool {
        guard cropEditing, let before = autoFrameUndo else { return false }
        autoFrameUndo = nil
        autoFrameResult = nil
        cropRegion.autoFrameReason = nil
        cropRegion.autoFrameHasPendingSuggestion = false
        stopAutoFrame()
        cropDragStart = nil
        cropRegion.endInteraction()
        cropPreset = before.crop
        cropRegion.customRatio = before.customCropRatio
        cropRegion.geometry = before.geometry
        cropRegion.variants = before.cropVariants
        cropRegion.rect = activeFraming.fit(before.cropRectangle ?? before.normalizedCrop(for: sourceSize))
        updateStabilisationCropPreview()
        refreshRawLensPreview()
        reportCrop("Restored the crop from before Auto Frame.")
        return true
    }

    private func reportCrop(_ message: String) {
        status = message
        luttyAnnounce(message)
    }

    func currentDraftGrade() -> Grade {
        var settings = grade
        if cropEditing {
            settings.crop = cropPreset
            settings.customCropRatio = cropPreset == .custom ? cropRegion.customRatio : nil
            settings.geometry = cropRegion.geometry
            settings.cropRectangle = cropRegion.rect
            settings.cropVariants = cropRegion.variants
        }
        return settings
    }

    func applyFramingMutation(_ settings: Grade, label: String) {
        if cropEditing {
            cropDragStart = nil
            geometryDragging = false
            cropRegion.endInteraction()
            // O-14: geometry mutations (perspective, lens, reset geometry) commit live even while a crop draft is
            // open, carrying the draft crop box inside the updated quad so the crop box remains a pending draft.
            if settings.geometry.normalized != cropRegion.geometry.normalized {
                let previousGeometry = cropRegion.geometry
                var committed = grade
                committed.geometry = settings.geometry.normalized
                if sourceSize.width > 0, sourceSize.height > 0 {
                    let framing = committed.framing(in: CGRect(origin: .zero, size: sourceSize))
                    if let existing = committed.cropRectangle {
                        committed.cropRectangle = framing.fit(existing)
                    } else if !framing.isRectilinear {
                        committed.cropRectangle = framing.largest(aspect: committed.effectiveCropRatio ?? framing.baseAspect)
                    }
                }
                edit(label, scope: .picture, grade: committed)
                cropRegion.geometry = committed.geometry
                if sourceSize.width > 0, sourceSize.height > 0 {
                    let source = CGRect(origin: .zero, size: sourceSize)
                    let newFraming = PictureFraming(source: source, geometry: committed.geometry)
                    cropRegion.rect = newFraming.carry(
                        cropRegion.rect,
                        from: PictureFraming(source: source, geometry: previousGeometry),
                        keepingAspect: cropAspectLocked
                    )
                }
                updateStabilisationCropPreview()
                refreshRawLensPreview()
                return
            }
            cropPreset = settings.crop
            cropRegion.customRatio = settings.customCropRatio
            cropRegion.geometry = settings.geometry
            cropRegion.variants = settings.cropVariants
            cropRegion.rect = settings.normalizedCrop(for: sourceSize)
            cropRegion.autoFrameReason = nil
            cropRegion.autoFrameHasPendingSuggestion = false
            updateStabilisationCropPreview()
            refreshRawLensPreview()
            return
        }
        edit(label, scope: .picture, grade: settings)
        syncCropRegionFromGrade()
    }

    /// Develops a RAW still again when the RAW lens profile setting on show differs from the one it was developed
    /// with, so toggling the profile in the draft shows its effect before Apply, and Auto Frame measures the same
    /// pixels the draft shows.
    func refreshRawLensPreview() {
        guard !switchingMedia, let selection, !isVideo, selection.pathExtension.lowercased() == "arw" else { return }
        let wanted = activeGeometry.rawLensCorrection
        guard stillLensCorrection != nil, stillLensCorrection != wanted else { return }
        loadTask?.cancel()
        loadStill(selection, lensCorrection: wanted)
    }
}
