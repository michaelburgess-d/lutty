import CoreGraphics
import LuttyCore
import SwiftUI

/// Instagram export helpers, safe-zone overlay projection, and text overlap checks.
@MainActor
extension Workspace {
    var isInstagramStillTarget: Bool {
        [.instagramFeed, .instagramPortrait, .instagramSquare, .instagramStory].contains(activeExportBaseTarget)
    }

    func safeZoneGuideBinding() -> Binding<SafeZoneGuide> {
        Binding(
            get: { self.layout.safeZoneGuide },
            set: { self.setSafeZoneGuide($0) }
        )
    }

    func showReelGridCropBinding() -> Binding<Bool> {
        Binding(
            get: { self.layout.showReelGridCrop },
            set: { self.setShowReelGridCrop($0) }
        )
    }

    /// Files targeted by `scope` in library/view order (with `picked` matching Style & Send's order).
    func exportScopedURLs(for scope: AppExportScope) -> [URL] {
        switch scope {
        case .current: selection.map { [$0] } ?? []
        case .selected: pictures.filter { batchSelection.contains($0) }
        case .filtered: visibleMedia
        case .picked: finishPicks
        }
    }

    /// Concise notice when some (but not all) scoped items will be skipped by `preset`.
    func exportPartialSkipNotice(for preset: ExportTarget, scope: AppExportScope) -> String? {
        if preset == exportTarget, let saved = selectedUserExportPreset {
            return exportPartialSkipNotice(forPresetID: saved.id, title: saved.name, scope: scope)
        }
        return exportPartialSkipNotice(forPresetID: preset.rawValue, title: preset.title, scope: scope)
    }

    func exportPartialSkipNotice(forPresetID presetID: String, title: String, scope: AppExportScope) -> String? {
        guard scope != .current else { return nil }
        let scoped = exportScopedURLs(for: scope)
        guard !scoped.isEmpty else { return nil }
        let incompatible = exportMediaIncompatibleCount(for: presetID, in: scoped)
        guard incompatible > 0, incompatible < scoped.count else { return nil }
        let supportsPhoto = ExportPresetCatalog.supports(presetID: presetID, isVideo: false)
        let supportsVideo = ExportPresetCatalog.supports(presetID: presetID, isVideo: true)
        let noun: String
        if supportsVideo && !supportsPhoto {
            noun = incompatible == 1 ? "photo" : "photos"
        } else if supportsPhoto && !supportsVideo {
            noun = incompatible == 1 ? "video" : "videos"
        } else {
            noun = incompatible == 1 ? "item" : "items"
        }
        return "\(incompatible) \(noun) will be skipped by \(title)."
    }

    /// Number of items in `urls` whose media type is incompatible with `preset`.
    func exportMediaIncompatibleCount(for preset: ExportTarget, in urls: [URL]) -> Int {
        exportMediaIncompatibleCount(for: preset.rawValue, in: urls)
    }

    /// Number of items in `urls` whose media type is incompatible with `presetID` (built-in or `user:`).
    func exportMediaIncompatibleCount(for presetID: String, in urls: [URL]) -> Int {
        urls.filter { !ExportPresetCatalog.supports(presetID: presetID, isVideo: GradeEngine.isVideo($0)) }.count
    }

    /// Resolves safe-zone overlay geometry in SwiftUI top-left point coordinates for the current viewer state.
    func safeZoneGeometry(in pointSize: CGSize, displayScale: CGFloat) -> SafeZoneOverlayGeometry? {
        let guide = layout.safeZoneGuide
        let presetID = activeExportBaseTarget.rawValue
        guard guide.resolved(forExportPreset: presetID) != .off,
              pointSize.width > 0, pointSize.height > 0,
              selection != nil else { return nil }
        let drawable = viewerMetrics.resolvedDrawableSize(for: pointSize, displayScale: displayScale)
        if page == .export, isCarouselSplitActive || exportPreviewPlan?.carouselSplit != nil { return nil }
        if page == .export, let plan = exportPreviewPlan {
            guard let fit = PictureFit(
                extent: CGRect(x: 0, y: 0, width: plan.width, height: plan.height),
                in: drawable,
                zoom: 1,
                pan: .zero,
                anchor: pictureAnchor
            ) else { return nil }
            return SafeZoneLayout.projected(
                for: guide,
                in: fit,
                pointSize: pointSize,
                exportPreset: presetID,
                showGridCrop: layout.showReelGridCrop,
                topLeftOrigin: true
            )
        }
        if brushEditing {
            let canvasFrame = fittedCanvasFrame(in: pointSize, displayScale: displayScale)
            guard canvasFrame.width > 0, canvasFrame.height > 0 else { return nil }
            let normalizedCrop = grade.normalizedCrop(for: sourceSize)
            let cropRect = CGRect(
                x: canvasFrame.minX + normalizedCrop.minX * canvasFrame.width,
                y: canvasFrame.minY + (1 - normalizedCrop.maxY) * canvasFrame.height,
                width: normalizedCrop.width * canvasFrame.width,
                height: normalizedCrop.height * canvasFrame.height
            )
            return SafeZoneLayout.regions(
                for: guide,
                in: cropRect,
                exportPreset: presetID,
                showGridCrop: layout.showReelGridCrop,
                topLeftOrigin: true
            )
        }
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let sourceExtent = CGRect(origin: .zero, size: sourceSize)
        let cropBounds = grade.cropBounds(in: sourceExtent)
        guard cropBounds.width > 0, cropBounds.height > 0 else { return nil }
        let scaleX = pointSize.width > 0 ? drawable.width / pointSize.width : displayScale
        let scaleY = pointSize.height > 0 ? drawable.height / pointSize.height : displayScale
        let pixelPan = CGSize(width: pan.width * scaleX, height: pan.height * scaleY)
        let fit = PictureFit(
            extent: CGRect(origin: .zero, size: cropBounds.size),
            in: drawable,
            zoom: zoom,
            pan: pixelPan,
            anchor: pictureAnchor
        )
        let stack = FrameTransformStack(
            sourceExtent: sourceExtent,
            stabilisation: currentStabilisationWarp(for: sourceExtent, bypassForCropOrCompare: true),
            pictureTransform: currentFraming,
            cropBounds: cropBounds,
            viewportFit: fit
        )
        return SafeZoneLayout.projected(
            for: guide,
            in: stack,
            pointSize: pointSize,
            exportPreset: presetID,
            showGridCrop: layout.showReelGridCrop,
            topLeftOrigin: true
        )
    }

    /// Non-blocking overlap warnings for enabled text layers intersecting the active safe-zone guide.
    func safeZoneTextOverlaps(names: [UUID: String]) -> [String] {
        let guide = layout.safeZoneGuide
        let presetID = activeExportBaseTarget.rawValue
        let resolved = guide.resolved(forExportPreset: presetID)
        guard resolved == .instagramReel || resolved == .instagramStory,
              selection != nil, sourceSize.width > 0, sourceSize.height > 0 else { return [] }
        let cropSize = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
        guard cropSize.width > 0, cropSize.height > 0 else { return [] }
        let canvas = CGRect(origin: .zero, size: cropSize)
        let context = currentTextTokenContext
        var messages: [String] = []
        for overlay in grade.textOverlays where overlay.enabled && !overlay.content.isEmpty {
            let roles = SafeZoneLayout.overlappingRegions(
                for: overlay,
                in: canvas,
                context: context,
                guide: guide,
                exportPreset: presetID
            )
            guard !roles.isEmpty else { continue }
            let layerName = names[overlay.id] ?? overlay.kind.title
            let zones = roles.map { $0.overlapLabel(for: resolved) }.joined(separator: ", ")
            messages.append("\(layerName) overlaps \(zones)")
        }
        return messages
    }
}
