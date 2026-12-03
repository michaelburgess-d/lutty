import CoreGraphics
import CoreImage
import CoreText
import Foundation

public struct OverlayColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let white = Self(red: 1, green: 1, blue: 1)
    public static let black = Self(red: 0, green: 0, blue: 0)

    var cgColor: CGColor {
        CGColor(colorSpace: GradeEngine.sRGB, components: [red, green, blue, alpha].map {
            $0.isFinite ? min(1, max(0, $0)) : 0
        }) ?? CGColor(gray: 0, alpha: 1)
    }
}

public struct TextOverlay: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case title, text, watermark
        public var title: String {
            switch self {
            case .title: "Title card"
            case .text: "Text"
            case .watermark: "Watermark"
            }
        }
    }

    public enum Alignment: String, Codable, CaseIterable, Sendable {
        case left, center, right
    }

    public var id = UUID()
    public var kind: Kind
    public var content: String
    public var enabled = true
    public var fontName = "Helvetica Neue"
    public var fontScale = 0.075
    public var scaleX: Double?
    public var scaleY: Double?
    public var presetID: String?
    public var color = OverlayColor.white
    public var background: OverlayColor?
    public var position = CGPoint(x: 0.5, y: 0.5)
    public var alignment = Alignment.center
    public var opacity = 1.0
    public var start: Double?
    public var end: Double?

    public init(kind: Kind = .text) {
        self.kind = kind
        content = kind.title
        if kind == .watermark {
            fontScale = 0.040
            position = CGPoint(x: 0.78, y: 0.08)
            alignment = .right
            opacity = 0.7
        }
    }

    public func isVisible(at time: Double?) -> Bool {
        guard enabled else { return false }
        let cursor = time ?? 0
        return (start.map { cursor >= $0 } ?? true) && (end.map { cursor < $0 } ?? true)
    }

    public static let canvasScaleRange = 0.125...8.0

    public var canvasScale: CGSize {
        func resolve(_ scale: Double?) -> Double {
            guard let scale, scale.isFinite else { return 1 }
            return min(Self.canvasScaleRange.upperBound, max(Self.canvasScaleRange.lowerBound, scale))
        }
        return CGSize(width: resolve(scaleX), height: resolve(scaleY))
    }

    public func layout(in bounds: CGRect) -> TextOverlayLayout? {
        glyphLayout(in: bounds)?.layout
    }

    fileprivate func glyphLayout(in bounds: CGRect) -> (image: CGImage, layout: TextOverlayLayout)? {
        guard enabled, !content.isEmpty, opacity.isFinite, opacity > 0,
              position.x.isFinite, position.y.isFinite, fontScale.isFinite,
              !bounds.isEmpty, !bounds.isInfinite,
              let glyphs = OverlayGlyphs.image(self, bounds: bounds) else { return nil }
        let rasterScale = max(1, max(bounds.width, bounds.height) / 4096)
        let naturalSize = CGSize(width: CGFloat(glyphs.width) * rasterScale, height: CGFloat(glyphs.height) * rasterScale)
        return (glyphs, TextOverlayLayout(overlay: self, canvas: bounds, naturalSize: naturalSize))
    }
}

public extension GradeEngine {
    func compositeText(over image: CIImage, overlays: [TextOverlay], at time: Double? = nil,
                       layoutSize: CGSize? = nil) -> CIImage {
        let bounds = image.extent
        guard !bounds.isEmpty, !bounds.isInfinite else { return image }
        let layoutBounds = layoutSize.map { CGRect(origin: .zero, size: $0) } ?? bounds
        guard !layoutBounds.isEmpty, !layoutBounds.isInfinite else { return image }
        let scaleX = bounds.width / layoutBounds.width
        let scaleY = bounds.height / layoutBounds.height
        var result = image
        for overlay in overlays where overlay.isVisible(at: time) {
            if overlay.kind == .title, let background = overlay.background {
                result = CIImage(color: CIColor(cgColor: background.cgColor)).cropped(to: bounds)
                    .composited(over: result)
            }
            guard let (glyphs, layout) = overlay.glyphLayout(in: layoutBounds) else { continue }
            let rect = layout.rect
            let transform = CGAffineTransform(a: rect.width * scaleX / CGFloat(glyphs.width), b: 0,
                                              c: 0, d: rect.height * scaleY / CGFloat(glyphs.height),
                                              tx: bounds.minX + (rect.minX - layoutBounds.minX) * scaleX,
                                              ty: bounds.minY + (rect.minY - layoutBounds.minY) * scaleY)
            result = CIImage(cgImage: glyphs).transformed(by: transform)
                .composited(over: result).cropped(to: bounds)
        }
        return result
    }

}

private enum OverlayGlyphs {
    private struct RasterKey: Hashable {
        let text: String
        let font: String
        let alignment: TextOverlay.Alignment
        let color: OverlayColor
        let fontSize: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    // Text stays constant across video frames. Retain only the rasterized marks, not the full frame.
    nonisolated(unsafe) static let cache: NSCache<AnyObject, CGImage> = {
        let cache = NSCache<AnyObject, CGImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()

    static func image(_ overlay: TextOverlay, bounds: CGRect) -> CGImage? {
        let scale = max(1, max(bounds.width, bounds.height) / 4096)
        let maximumWidth = max(1, floor(bounds.width * 0.9 / scale))
        let maximumHeight = max(1, floor(bounds.height * 0.95 / scale))
        let fontSize = max(1, (min(bounds.width, bounds.height) * min(0.45, max(0.005, overlay.fontScale)) / scale).rounded())
        var color = overlay.color
        color.alpha *= min(1, overlay.opacity)
        let text = String(overlay.content.prefix(2000))
        let lookup = RasterKey(text: text, font: overlay.fontName, alignment: overlay.alignment,
                               color: color, fontSize: fontSize, width: maximumWidth, height: maximumHeight) as AnyObject
        if let image = cache.object(forKey: lookup) { return image }

        let alignment: CTTextAlignment = switch overlay.alignment {
        case .left: .left
        case .center: .center
        case .right: .right
        }
        var value = alignment
        let paragraph = withUnsafePointer(to: &value) { pointer in
            var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)
            return CTParagraphStyleCreate(&setting, 1)
        }
        let attributed = NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(overlay.fontName as CFString, fontSize, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let measure = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRangeMake(0, 0), nil,
            CGSize(width: maximumWidth, height: .greatestFiniteMagnitude), nil)
        let width = Int(min(maximumWidth, ceil(measure.width) + 4))
        let height = Int(min(maximumHeight, ceil(measure.height) + 4))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: GradeEngine.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.textMatrix = .identity
        context.setShadow(offset: CGSize(width: 0, height: -1), blur: 2, color: CGColor(gray: 0, alpha: 0.7))
        let path = CGPath(rect: CGRect(x: 1, y: 1, width: width - 2, height: height - 2), transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
        CTFrameDraw(frame, context)
        guard let image = context.makeImage() else { return nil }
        cache.setObject(image, forKey: lookup, cost: image.bytesPerRow * image.height)
        return image
    }
}
