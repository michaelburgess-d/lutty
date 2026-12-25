import CoreGraphics
@preconcurrency import CoreImage
import CoreText
import Foundation

/// Identifies one Core Graphics raster by everything that affects its pixels. Position, opacity and mirroring are
/// applied to the cached image afterwards, so they stay out.
enum CompositeRasterKey: Hashable {
    case text(
        spec: CompositeOverlayTextSpec, resolvedText: String, fontPath: String?, fontModified: Date?,
        registeredFonts: Int, width: Int, height: Int
    )
    case shapeMask(CompositeSlotShape, width: Int, height: Int, fill: [CGFloat])
    case shapeBorder(CompositeSlotShape, width: Int, height: Int, strokeWidth: CGFloat, colorHex: String)
    case builtInBorder(assetID: String, width: Int, height: Int, tintHex: String?)
    case annotation(
        kind: CompositeAnnotationKind,
        width: Int,
        height: Int,
        minCanvasQ: Int,
        rectX: Int,
        rectY: Int,
        rectW: Int,
        rectH: Int,
        startX: Int,
        startY: Int,
        endX: Int,
        endY: Int,
        stepNumber: Int,
        label: String?,
        style: CompositeAnnotationStyle
    )
}

/// Text, mask and border rasters shared by export, Composite preview and Stream. Reusing the `CIImage` also lets
/// Core Image reuse the texture it uploaded.
enum CompositeRasterCache {
    static let byteLimit = 96 * 1024 * 1024

    // NSCache is thread-safe, and CIImage is immutable.
    nonisolated(unsafe) private static let images: NSCache<AnyObject, CIImage> = {
        let cache = NSCache<AnyObject, CIImage>()
        cache.totalCostLimit = byteLimit
        cache.countLimit = 64
        // Installing or removing a font can change how any label resolves its name.
        _ = NotificationCenter.default.addObserver(
            forName: Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String),
            object: nil, queue: nil
        ) { _ in removeAll() }
        return cache
    }()

    /// Two threads that miss together both draw. The bitmaps are the same, so either may stay.
    static func image(for key: CompositeRasterKey, draw: () -> CGImage?) -> CIImage? {
        let lookup = key as AnyObject
        if let cached = images.object(forKey: lookup) { return cached }
        guard let raster = draw() else { return nil }
        let image = CIImage(cgImage: raster)
        images.setObject(image, forKey: lookup, cost: raster.bytesPerRow * raster.height)
        return image
    }

    static func removeAll() {
        images.removeAllObjects()
    }
}
