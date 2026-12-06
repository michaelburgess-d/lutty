import CoreGraphics
import Foundation

/// View-only framing overlay showing Instagram chrome safe zones and profile-grid crops.
public enum SafeZoneGuide: String, CaseIterable, Codable, Sendable, Identifiable {
    case off
    case followExportPreset = "follow-export-preset"
    case instagramReel = "instagram-reel"
    case instagramStory = "instagram-story"
    case instagramGridCrop = "instagram-grid-crop"

    public var id: Self { self }

    public var title: String {
        switch self {
        case .off: "Off"
        case .followExportPreset: "Follow Export Preset"
        case .instagramReel: "Instagram Reel"
        case .instagramStory: "Instagram Story"
        case .instagramGridCrop: "Instagram Grid Crop"
        }
    }

    /// Resolves `.followExportPreset` against the active export preset ID (including `user:` presets).
    public func resolved(forExportPreset preset: String?, store: UserExportPresetStore = .shared) -> SafeZoneGuide {
        guard self == .followExportPreset else { return self }
        let effective: String?
        if let preset, preset.hasPrefix(UserExportPreset.idPrefix) {
            effective = store.preset(id: preset)?.basePreset
        } else {
            effective = preset
        }
        switch effective {
        case "instagram-reel": return .instagramReel
        case "instagram-story": return .instagramStory
        case "instagram-feed", "instagram-portrait": return .instagramGridCrop
        default: return .off
        }
    }

    /// Advances through the available safe-zone guide choices in order.
    public var cycled: SafeZoneGuide {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .off }
        return all[(index + 1) % all.count]
    }
}

/// Labelled Instagram UI chrome region masked by a safe-zone guide.
public enum SafeZoneRole: String, CaseIterable, Codable, Sendable, Identifiable {
    case topBar
    case rightActions
    case bottomBar

    public var id: Self { self }

    public var label: String {
        switch self {
        case .topBar: "Top UI"
        case .rightActions: "Action buttons"
        case .bottomBar: "Caption & audio"
        }
    }

    public func label(for guide: SafeZoneGuide) -> String {
        switch self {
        case .topBar: "Top UI"
        case .rightActions: "Actions"
        case .bottomBar: guide == .instagramStory ? "Reply & send" : "Caption & audio"
        }
    }

    public func overlapLabel(for guide: SafeZoneGuide) -> String {
        let prefix = guide == .instagramStory ? "Story" : "Reel"
        switch self {
        case .topBar: return "\(prefix) top bar"
        case .rightActions: return "\(prefix) action buttons"
        case .bottomBar: return "\(prefix) bottom bar"
        }
    }
}

/// One masked Instagram chrome rectangle in the requested coordinate space.
public struct SafeZoneRegion: Equatable, Codable, Sendable, Identifiable {
    public let role: SafeZoneRole
    public let rect: CGRect

    public var id: SafeZoneRole { role }

    public init(role: SafeZoneRole, rect: CGRect) {
        self.role = role
        self.rect = rect
    }
}

/// Resolved safe-zone overlay geometry for a specific frame rectangle.
public struct SafeZoneOverlayGeometry: Equatable, Sendable {
    public let guide: SafeZoneGuide
    public let frame: CGRect
    public let excludedRects: [SafeZoneRegion]
    public let safeRect: CGRect
    public let gridCropRect: CGRect?
    public let squareCropRect: CGRect?
    public let aspectMismatchNote: String?

    public init(
        guide: SafeZoneGuide,
        frame: CGRect,
        excludedRects: [SafeZoneRegion],
        safeRect: CGRect,
        gridCropRect: CGRect?,
        squareCropRect: CGRect?,
        aspectMismatchNote: String?
    ) {
        self.guide = guide
        self.frame = frame
        self.excludedRects = excludedRects
        self.safeRect = safeRect
        self.gridCropRect = gridCropRect
        self.squareCropRect = squareCropRect
        self.aspectMismatchNote = aspectMismatchNote
    }
}

/// Pure geometry calculations for Instagram safe-zone guides and text overlap detection.
public enum SafeZoneLayout {
    // Reference Instagram mobile chrome proportions on a 9:16 (1080 × 1920) vertical canvas.
    // Keep all margins in this table so updating for Instagram UI changes takes one edit.
    private static let verticalReferenceAspect: Double = 9.0 / 16.0
    private static let profileGridAspect: CGFloat = 3.0 / 4.0
    private static let aspectMismatchTolerance: Double = 0.12

    private static let reelTopFraction: CGFloat = 0.14
    private static let reelBottomFraction: CGFloat = 0.22
    private static let reelRightWidthFraction: CGFloat = 0.15
    private static let reelRightHeightFraction: CGFloat = 0.45

    private static let storyTopFraction: CGFloat = 0.14
    private static let storyBottomFraction: CGFloat = 0.19

    /// Computes safe-zone regions in `frame`'s coordinate space.
    /// Returns `nil` when the resolved guide is `.off` or `frame` is empty/non-finite.
    public static func regions(
        for guide: SafeZoneGuide,
        in frame: CGRect,
        exportPreset: String? = nil,
        showGridCrop: Bool = true,
        topLeftOrigin: Bool = false
    ) -> SafeZoneOverlayGeometry? {
        let resolved = guide.resolved(forExportPreset: exportPreset)
        guard resolved != .off, isValidFrame(frame) else { return nil }

        switch resolved {
        case .off, .followExportPreset:
            return nil

        case .instagramReel:
            let topH = frame.height * reelTopFraction
            let bottomH = frame.height * reelBottomFraction
            let rightW = frame.width * reelRightWidthFraction
            let rightH = frame.height * reelRightHeightFraction
            let rightX = frame.maxX - rightW

            let topRect: CGRect
            let bottomRect: CGRect
            let rightRect: CGRect
            let safeMinY: CGFloat
            let safeMaxY: CGFloat

            if topLeftOrigin {
                topRect = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: topH)
                bottomRect = CGRect(x: frame.minX, y: frame.maxY - bottomH, width: frame.width, height: bottomH)
                rightRect = CGRect(x: rightX, y: bottomRect.minY - rightH, width: rightW, height: rightH)
                safeMinY = topRect.maxY
                safeMaxY = bottomRect.minY
            } else {
                bottomRect = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: bottomH)
                topRect = CGRect(x: frame.minX, y: frame.maxY - topH, width: frame.width, height: topH)
                rightRect = CGRect(x: rightX, y: bottomRect.maxY, width: rightW, height: rightH)
                safeMinY = bottomRect.maxY
                safeMaxY = topRect.minY
            }

            let safeRect = nonIntersectingRect(
                minX: frame.minX,
                maxX: rightRect.minX,
                minY: safeMinY,
                maxY: safeMaxY
            )
            let excluded = [
                SafeZoneRegion(role: .topBar, rect: topRect),
                SafeZoneRegion(role: .rightActions, rect: rightRect),
                SafeZoneRegion(role: .bottomBar, rect: bottomRect),
            ]
            let gridRect = showGridCrop ? centeredAspectRect(aspect: profileGridAspect, in: frame) : nil
            return SafeZoneOverlayGeometry(
                guide: resolved,
                frame: frame,
                excludedRects: excluded,
                safeRect: safeRect,
                gridCropRect: gridRect,
                squareCropRect: nil,
                aspectMismatchNote: aspectMismatchNote(for: frame)
            )

        case .instagramStory:
            let topH = frame.height * storyTopFraction
            let bottomH = frame.height * storyBottomFraction

            let topRect: CGRect
            let bottomRect: CGRect
            let safeMinY: CGFloat
            let safeMaxY: CGFloat

            if topLeftOrigin {
                topRect = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: topH)
                bottomRect = CGRect(x: frame.minX, y: frame.maxY - bottomH, width: frame.width, height: bottomH)
                safeMinY = topRect.maxY
                safeMaxY = bottomRect.minY
            } else {
                bottomRect = CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: bottomH)
                topRect = CGRect(x: frame.minX, y: frame.maxY - topH, width: frame.width, height: topH)
                safeMinY = bottomRect.maxY
                safeMaxY = topRect.minY
            }

            let safeRect = nonIntersectingRect(
                minX: frame.minX,
                maxX: frame.maxX,
                minY: safeMinY,
                maxY: safeMaxY
            )
            let excluded = [
                SafeZoneRegion(role: .topBar, rect: topRect),
                SafeZoneRegion(role: .bottomBar, rect: bottomRect),
            ]
            return SafeZoneOverlayGeometry(
                guide: resolved,
                frame: frame,
                excludedRects: excluded,
                safeRect: safeRect,
                gridCropRect: nil,
                squareCropRect: nil,
                aspectMismatchNote: aspectMismatchNote(for: frame)
            )

        case .instagramGridCrop:
            let gridRect = centeredAspectRect(aspect: profileGridAspect, in: frame)
            let squareRect = centeredAspectRect(aspect: 1.0, in: frame)
            return SafeZoneOverlayGeometry(
                guide: resolved,
                frame: frame,
                excludedRects: [],
                safeRect: gridRect,
                gridCropRect: gridRect,
                squareCropRect: squareRect,
                aspectMismatchNote: nil
            )
        }
    }

    /// Projects safe-zone geometry onto a fitted viewport frame from `PictureFit`.
    public static func projected(
        for guide: SafeZoneGuide,
        in fit: PictureFit,
        pointSize: CGSize? = nil,
        exportPreset: String? = nil,
        showGridCrop: Bool = true,
        topLeftOrigin: Bool = true
    ) -> SafeZoneOverlayGeometry? {
        let targetFrame: CGRect
        if let pointSize {
            guard let projected = fit.projected(to: pointSize) else { return nil }
            targetFrame = topLeftOrigin ? projected.flippedFrame : projected.frame
        } else {
            targetFrame = topLeftOrigin ? fit.flippedFrame : fit.frame
        }
        return regions(
            for: guide,
            in: targetFrame,
            exportPreset: exportPreset,
            showGridCrop: showGridCrop,
            topLeftOrigin: topLeftOrigin
        )
    }

    /// Projects safe-zone geometry using `FrameTransformStack.viewportFit` when present,
    /// falling back to `stack.outputExtent`.
    public static func projected(
        for guide: SafeZoneGuide,
        in stack: FrameTransformStack,
        pointSize: CGSize? = nil,
        exportPreset: String? = nil,
        showGridCrop: Bool = true,
        topLeftOrigin: Bool = true
    ) -> SafeZoneOverlayGeometry? {
        if let fit = stack.viewportFit {
            return projected(
                for: guide,
                in: fit,
                pointSize: pointSize,
                exportPreset: exportPreset,
                showGridCrop: showGridCrop,
                topLeftOrigin: topLeftOrigin
            )
        }
        return regions(
            for: guide,
            in: stack.outputExtent,
            exportPreset: exportPreset,
            showGridCrop: showGridCrop,
            topLeftOrigin: topLeftOrigin
        )
    }

    /// Reports excluded chrome roles intersected by a normalized `[0, 1]^2` bottom-left rectangle.
    public static func overlappingRegions(
        for normalizedRect: CGRect,
        in frameAspect: CGSize = CGSize(width: 1080, height: 1920),
        guide: SafeZoneGuide,
        exportPreset: String? = nil
    ) -> [SafeZoneRole] {
        guard isValidFrame(CGRect(origin: .zero, size: frameAspect)),
              !normalizedRect.isNull, !normalizedRect.isEmpty, !normalizedRect.isInfinite else {
            return []
        }
        let frame = CGRect(origin: .zero, size: frameAspect)
        guard let geometry = regions(
            for: guide,
            in: frame,
            exportPreset: exportPreset,
            showGridCrop: false,
            topLeftOrigin: false
        ) else {
            return []
        }
        let pixelRect = CGRect(
            x: normalizedRect.minX * frame.width,
            y: normalizedRect.minY * frame.height,
            width: normalizedRect.width * frame.width,
            height: normalizedRect.height * frame.height
        )
        return geometry.excludedRects.compactMap { region in
            pixelRect.intersects(region.rect) ? region.role : nil
        }
    }

    /// Reports excluded chrome roles intersected by a `TextOverlay` laid out in a bottom-left `canvas`.
    public static func overlappingRegions(
        for overlay: TextOverlay,
        in canvas: CGRect,
        context: TextTokenContext? = nil,
        guide: SafeZoneGuide,
        exportPreset: String? = nil
    ) -> [SafeZoneRole] {
        guard overlay.enabled, !overlay.content.isEmpty, isValidFrame(canvas),
              let layout = overlay.layout(in: canvas, context: context),
              let geometry = regions(
                  for: guide,
                  in: canvas,
                  exportPreset: exportPreset,
                  showGridCrop: false,
                  topLeftOrigin: false
              ) else {
            return []
        }
        return geometry.excludedRects.compactMap { region in
            layout.rect.intersects(region.rect) ? region.role : nil
        }
    }

    // MARK: - Helpers

    private static func isValidFrame(_ rect: CGRect) -> Bool {
        !rect.isNull && !rect.isInfinite &&
            rect.minX.isFinite && rect.minY.isFinite &&
            rect.width.isFinite && rect.height.isFinite &&
            rect.width > 0 && rect.height > 0
    }

    /// Builds a rect spanning `[minX, maxX] × [minY, maxY]` whose `maxX`/`maxY` never overshoot the
    /// boundary by 1 ULP, guaranteeing `safeRect.intersects(adjacentExcludedRect) == false`.
    private static func nonIntersectingRect(
        minX: CGFloat,
        maxX: CGFloat,
        minY: CGFloat,
        maxY: CGFloat
    ) -> CGRect {
        var width = max(0, maxX - minX)
        while width > 0 && minX + width > maxX {
            width = max(0, width - max(width.ulp, (minX + width).ulp))
        }
        var height = max(0, maxY - minY)
        while height > 0 && minY + height > maxY {
            height = max(0, height - max(height.ulp, (minY + height).ulp))
        }
        return CGRect(x: minX, y: minY, width: max(0, width), height: max(0, height))
    }

    private static func centeredAspectRect(aspect: CGFloat, in frame: CGRect) -> CGRect {
        let frameAspect = frame.width / frame.height
        let width: CGFloat
        let height: CGFloat
        if frameAspect > aspect {
            height = frame.height
            width = height * aspect
        } else {
            width = frame.width
            height = width / aspect
        }
        return CGRect(
            x: frame.midX - width / 2,
            y: frame.midY - height / 2,
            width: width,
            height: height
        )
    }

    private static func aspectMismatchNote(for frame: CGRect) -> String? {
        let frameAspect = Double(frame.width / frame.height)
        guard frameAspect.isFinite, frameAspect > 0 else { return nil }
        let relativeDelta = abs(frameAspect - verticalReferenceAspect) / verticalReferenceAspect
        guard relativeDelta > aspectMismatchTolerance else { return nil }
        return "9:16 guide on \(formattedAspect(frameAspect)) crop"
    }

    private static func formattedAspect(_ aspect: Double) -> String {
        let named: [(Double, String)] = [
            (16.0 / 9.0, "16:9"),
            (9.0 / 16.0, "9:16"),
            (4.0 / 3.0, "4:3"),
            (3.0 / 4.0, "3:4"),
            (4.0 / 5.0, "4:5"),
            (5.0 / 4.0, "5:4"),
            (1.0, "1:1"),
            (3.0 / 2.0, "3:2"),
            (2.0 / 3.0, "2:3"),
            (16.0 / 10.0, "16:10"),
            (21.0 / 9.0, "21:9"),
        ]
        for (value, label) in named where abs(aspect - value) / value <= 0.02 {
            return label
        }
        if aspect >= 1 {
            return String(format: "%.2f:1", locale: Locale(identifier: "en_US_POSIX"), aspect)
        }
        return String(format: "1:%.2f", locale: Locale(identifier: "en_US_POSIX"), 1 / aspect)
    }
}
