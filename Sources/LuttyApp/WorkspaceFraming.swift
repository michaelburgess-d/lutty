import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Picture page framing: crop drafts, geometry and Auto Frame.
@MainActor
extension Workspace {
    func beginCrop() {
        // Retouch and crop editing share the viewer. An explicit crop request leaves Retouch, keeping its spots.
        if retouchEditing { endRetouch(resumeCrop: false) }
        guard !cropEditing, sourceSize.width > 0, sourceSize.height > 0 else { return }
        let rectangle = grade.normalizedCrop(for: sourceSize)
        if cropPreset != grade.crop { cropPreset = grade.crop }
        cropRegion.geometry = grade.geometry
        cropRegion.customRatio = grade.customCropRatio
        if cropRegion.variants != grade.cropVariants { cropRegion.variants = grade.cropVariants }
        if cropRegion.rect != rectangle { cropRegion.rect = rectangle }
        cropDragStart = nil
        cropRegion.endInteraction()
        autoFrameUndo = nil
        autoFrameResult = nil
        if playing { togglePlayback() }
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

    /// Saved crops as the Picture page shows them: the draft's while the canvas is open.
    var activeCropVariants: [String: CGRect] { cropEditing ? cropRegion.variants : grade.cropVariants }

    /// Whether resizing the draft keeps its aspect ratio.
    var cropAspectLocked: Bool {
        cropPreset != .original && (cropPreset != .custom || cropRegion.customRatio != nil)
    }

    func setCropPreset(_ preset: FrameCrop) {
        if !cropEditing { beginCrop() }
        if cropEditing {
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
            updateStabilisationCropPreview()
        } else {
            grade.crop = preset
            if preset == .custom, grade.customCropRatio == nil { grade.customCropRatio = 1.6 }
            grade.cropRectangle = nil
        }
    }

    func setCustomCropRatio(_ ratio: Double) {
        guard ratio.isFinite, FrameCrop.customRatioRange.contains(ratio) else { return }
        if !cropEditing { beginCrop() }
        if cropEditing {
            cropPreset = .custom
            cropRegion.customRatio = ratio
            var centered = Grade()
            centered.crop = .custom
            centered.customCropRatio = ratio
            centered.geometry = cropRegion.geometry
            cropRegion.rect = centered.normalizedCrop(for: sourceSize)
            updateStabilisationCropPreview()
        } else {
            var settings = grade
            settings.crop = .custom
            settings.customCropRatio = ratio
            settings.cropRectangle = nil
            grade = settings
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
    }

    func cancelCrop() {
        stopAutoFrame()
        autoFrameUndo = nil
        autoFrameResult = nil
        cropDragStart = nil
        cropRegion.endInteraction()
        geometryDragging = false
        cropEditing = false
        updateStabilisationCropPreview()
        // A draft-only RAW lens change is discarded with the draft, so show the saved setting again.
        refreshRawLensPreview()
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
            // A crop saved under an unapplied turn, flip or correction is in the draft's coordinates, so it waits
            // for Apply. Escape discards it with the draft.
            guard cropRegion.geometry.normalized == grade.geometry.normalized else {
                reportCrop("Saved the \(key) crop. Apply to keep it with the new geometry.")
                return
            }
        }
        var settings = grade
        settings.cropVariants[key] = rect
        edit("Save \(key) Crop Variant", scope: .picture, grade: settings)
    }

    func selectCropVariant(_ key: String) {
        guard let rect = activeCropVariants[key], CropGeometry.isValid(rect) else { return }
        if !cropEditing { beginCrop() }
        if let preset = FrameCrop(rawValue: key) {
            cropPreset = preset
            cropRegion.customRatio = nil
        } else if let ratio = FrameCrop.parseRatio(key) {
            cropPreset = .custom
            cropRegion.customRatio = ratio
        }
        cropRegion.rect = activeFraming.fit(rect)
        updateStabilisationCropPreview()
    }

    func turnPicture(clockwise: Bool) {
        guard selection != nil, sourceSize.width > 0, sourceSize.height > 0 else { return }
        var settings = currentDraftGrade()
        settings.turnPicture(clockwise: clockwise, sourceSize: sourceSize)
        applyFramingMutation(settings, label: clockwise ? "Rotate Right" : "Rotate Left")
    }

    func flipPicture(horizontal: Bool) {
        guard selection != nil else { return }
        var settings = currentDraftGrade()
        settings.flipPicture(horizontal: horizontal)
        applyFramingMutation(settings, label: horizontal ? "Flip Horizontal" : "Flip Vertical")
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

    func setCropScale(_ scale: Double) {
        beginCrop()
        guard cropEditing, scale >= 1 else { return }
        let rect = cropRegion.rect
        let reference = scaleReference
        cropRegion.rect = activeFraming.place(size: CGSize(width: reference.width / scale, height: reference.height / scale),
                                              near: CGPoint(x: rect.midX, y: rect.midY))
        updateStabilisationCropPreview()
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

    func setGeometryField(_ keyPath: WritableKeyPath<PictureGeometry, Double>, to value: Double) {
        guard selection != nil else { return }
        var settings = currentDraftGrade()
        settings.geometry[keyPath: keyPath] = value
        if settings.geometry.hasPerspective, settings.geometry.focalLength35 == nil, let detectedFocalLength35 {
            settings.geometry.focalLength35 = detectedFocalLength35
        }
        settings.geometry = settings.geometry.normalized
        if sourceSize.width > 0, sourceSize.height > 0 {
            let framing = settings.framing(in: CGRect(origin: .zero, size: sourceSize))
            if let existing = settings.cropRectangle {
                settings.cropRectangle = framing.fit(existing)
            } else if !framing.isRectilinear {
                settings.cropRectangle = framing.largest(aspect: settings.effectiveCropRatio ?? framing.baseAspect)
            }
        }
        if cropEditing {
            objectWillChange.send()
            cropRegion.geometry = settings.geometry
            if let rect = settings.cropRectangle { cropRegion.rect = rect }
            updateStabilisationCropPreview()
        } else {
            grade = settings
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
                if status == Self.autoFrameSearching { status = selection?.lastPathComponent ?? "" }
                return
            }
            let advice: FrameAdvice
            switch outcome {
            case .success(let value): advice = value
            case .failure(let error):
                reportCrop(error.localizedDescription)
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
                reportCrop(advice.summary.isEmpty ? "Framing already looks good." : advice.summary)
                return
            }
            autoFrameUndo = settings
            cropRegion.geometry = suggestion.geometry
            cropRegion.rect = activeFraming.fit(suggestion.rectangle)
            updateStabilisationCropPreview()
            autoFrameResult = (mode, currentDraftGrade())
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
        if status == Self.autoFrameSearching { status = selection?.lastPathComponent ?? "" }
    }

    /// Steps the draft back to how it was before the last Auto Frame suggestion.
    func revertAutoFrameSuggestion() -> Bool {
        guard cropEditing, let before = autoFrameUndo else { return false }
        autoFrameUndo = nil
        autoFrameResult = nil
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
        AccessibilityNotification.Announcement(message).post()
    }

    private func currentDraftGrade() -> Grade {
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

    private func applyFramingMutation(_ settings: Grade, label: String) {
        if cropEditing {
            cropPreset = settings.crop
            cropRegion.customRatio = settings.customCropRatio
            cropRegion.geometry = settings.geometry
            cropRegion.variants = settings.cropVariants
            cropRegion.rect = settings.normalizedCrop(for: sourceSize)
            updateStabilisationCropPreview()
            refreshRawLensPreview()
            return
        }
        edit(label, scope: .picture, grade: settings)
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
