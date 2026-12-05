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

    public var resolvedFontName: String {
        let font = coreTextFont(size: 12)
        return CTFontCopyPostScriptName(font) as String
    }

    public var usesFallbackFont: Bool {
        let requested = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requested.isEmpty else { return true }
        let font = coreTextFont(size: 12)
        let candidates = [
            CTFontCopyPostScriptName(font) as String,
            CTFontCopyFamilyName(font) as String,
            CTFontCopyFullName(font) as String,
            CTFontCopyDisplayName(font) as String,
        ]
        let normalize: (String) -> String = {
            $0.lowercased().filter { !$0.isWhitespace && $0 != "-" }
        }
        let target = normalize(requested)
        return !candidates.contains { normalize($0) == target }
    }

    fileprivate func coreTextFont(size: CGFloat) -> CTFont {
        let name = fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        return CTFontCreateWithName(name as CFString, size, nil)
    }

    public func layout(in bounds: CGRect, context: TextTokenContext? = nil) -> TextOverlayLayout? {
        glyphLayout(in: bounds, context: context)?.layout
    }

    fileprivate func glyphLayout(in bounds: CGRect, context: TextTokenContext? = nil) -> (image: CGImage, layout: TextOverlayLayout)? {
        guard enabled, !content.isEmpty, opacity.isFinite, opacity > 0,
              position.x.isFinite, position.y.isFinite, fontScale.isFinite,
              !bounds.isEmpty, !bounds.isInfinite else { return nil }
        let resolved = TextTokens.resolve(content, in: context).text
        guard !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let glyphs = OverlayGlyphs.image(self, text: resolved, bounds: bounds) else { return nil }
        let rasterScale = max(1, max(bounds.width, bounds.height) / 4096)
        let naturalSize = CGSize(width: CGFloat(glyphs.width) * rasterScale, height: CGFloat(glyphs.height) * rasterScale)
        return (glyphs, TextOverlayLayout(overlay: self, canvas: bounds, naturalSize: naturalSize))
    }
}

public extension GradeEngine {
    static func compositeText(over image: CIImage, overlays: [TextOverlay], at time: Double? = nil,
                              layoutSize: CGSize? = nil, context: TextTokenContext? = nil) -> CIImage {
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
            guard let (glyphs, layout) = overlay.glyphLayout(in: layoutBounds, context: context) else { continue }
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

    func compositeText(over image: CIImage, overlays: [TextOverlay], at time: Double? = nil,
                       layoutSize: CGSize? = nil, context: TextTokenContext? = nil) -> CIImage {
        Self.compositeText(over: image, overlays: overlays, at: time, layoutSize: layoutSize, context: context)
    }

}

enum OverlayGlyphs {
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

    static func shadowMetrics(fontSize: CGFloat) -> (offset: CGSize, blur: CGFloat) {
        let scale = fontSize / 81 // Default 7.5% text size on a 1080 px short edge.
        return (CGSize(width: 0, height: -scale), 2 * scale)
    }

    static func image(_ overlay: TextOverlay, text rawText: String? = nil, bounds: CGRect) -> CGImage? {
        let scale = max(1, max(bounds.width, bounds.height) / 4096)
        let maximumWidth = max(1, floor(bounds.width * 0.9 / scale))
        let maximumHeight = max(1, floor(bounds.height * 0.95 / scale))
        let fontSize = max(1, (min(bounds.width, bounds.height) * min(0.45, max(0.005, overlay.fontScale)) / scale).rounded())
        let shadow = shadowMetrics(fontSize: fontSize)
        var color = overlay.color
        color.alpha *= min(1, overlay.opacity)
        let text = String((rawText ?? overlay.content).prefix(2000))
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
            NSAttributedString.Key(kCTFontAttributeName as String): overlay.coreTextFont(size: fontSize),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ])
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let measure = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRangeMake(0, 0), nil,
            CGSize(width: maximumWidth, height: .greatestFiniteMagnitude), nil)
        let frameWidth = max(1, min(maximumWidth, ceil(measure.width) + 2))
        let frameHeight = max(1, min(maximumHeight, ceil(measure.height) + 2))

        let frameBounds = CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight)
        let path = CGPath(rect: frameBounds, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        guard !lines.isEmpty else { return nil }
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRangeMake(0, 0), &origins)

        var inkBounds = CGRect.null
        for (line, origin) in zip(lines, origins) {
            let ink = CTLineGetImageBounds(line, nil)
            if !ink.isEmpty {
                inkBounds = inkBounds.union(ink.offsetBy(dx: origin.x, dy: origin.y))
            }
        }
        guard !inkBounds.isEmpty else { return nil }
        let shadowSpread = ceil(2 * shadow.blur) + 2
        let shadowBounds = inkBounds.offsetBy(dx: shadow.offset.width, dy: shadow.offset.height)
            .insetBy(dx: -shadowSpread, dy: -shadowSpread)
        let raster = frameBounds.union(inkBounds.insetBy(dx: -1, dy: -1)).union(shadowBounds).integral
        let width = Int(raster.width)
        let height = Int(raster.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: GradeEngine.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.textMatrix = .identity
        context.translateBy(x: -raster.minX, y: -raster.minY)
        context.setShadow(offset: shadow.offset, blur: shadow.blur, color: CGColor(gray: 0, alpha: 0.7))
        CTFrameDraw(frame, context)
        guard let image = context.makeImage() else { return nil }
        cache.setObject(image, forKey: lookup, cost: image.bytesPerRow * image.height)
        return image
    }
}
