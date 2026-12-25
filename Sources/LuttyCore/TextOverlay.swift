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

    /// Parses CSS hex strings (`#RGB`, `#RRGGBB`, `#RRGGBBAA`, with or without leading `#`).
    public init?(hex: String) {
        let trimmed = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        let digits: String
        switch raw.count {
        case 3:
            digits = raw.map { "\($0)\($0)" }.joined() + "FF"
        case 4:
            digits = raw.map { "\($0)\($0)" }.joined()
        case 6:
            digits = raw + "FF"
        case 8:
            digits = raw
        default:
            return nil
        }
        guard let value = UInt64(digits, radix: 16) else { return nil }
        self.red = Double((value >> 24) & 0xFF) / 255.0
        self.green = Double((value >> 16) & 0xFF) / 255.0
        self.blue = Double((value >> 8) & 0xFF) / 255.0
        self.alpha = Double(value & 0xFF) / 255.0
    }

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
    public var backingStyle: TextBackingStyle = .none
    public var backingColor: String?
    public var backingOpacity = 0.78
    public var accentColor: String?
    public var strokeColor: String?
    public var strokeWidth = 0.0
    public var shadowOpacity = 0.0
    public var enterAnimation: TextAnimationKind = .none
    public var exitAnimation: TextAnimationKind = .none
    public var enterDuration = 0.35
    public var exitDuration = 0.30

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

    private enum CodingKeys: String, CodingKey {
        case id, kind, content, enabled, fontName, fontScale, scaleX, scaleY, presetID
        case color, background, position, alignment, opacity, start, end
        case backingStyle, backingColor, backingOpacity, accentColor
        case strokeColor, strokeWidth, shadowOpacity
        case enterAnimation, exitAnimation, enterDuration, exitDuration
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        kind = try container.decode(Kind.self, forKey: .kind)
        content = try container.decode(String.self, forKey: .content)
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        fontName = try container.decodeIfPresent(String.self, forKey: .fontName) ?? "Helvetica Neue"
        fontScale = try container.decodeIfPresent(Double.self, forKey: .fontScale) ?? 0.075
        scaleX = try container.decodeIfPresent(Double.self, forKey: .scaleX)
        scaleY = try container.decodeIfPresent(Double.self, forKey: .scaleY)
        presetID = try container.decodeIfPresent(String.self, forKey: .presetID)
        color = try container.decodeIfPresent(OverlayColor.self, forKey: .color) ?? .white
        background = try container.decodeIfPresent(OverlayColor.self, forKey: .background)
        position = try container.decodeIfPresent(CGPoint.self, forKey: .position) ?? CGPoint(x: 0.5, y: 0.5)
        alignment = try container.decodeIfPresent(Alignment.self, forKey: .alignment) ?? .center
        opacity = try container.decodeIfPresent(Double.self, forKey: .opacity) ?? 1.0
        start = try container.decodeIfPresent(Double.self, forKey: .start)
        end = try container.decodeIfPresent(Double.self, forKey: .end)
        backingStyle = try container.decodeIfPresent(TextBackingStyle.self, forKey: .backingStyle) ?? .none
        backingColor = try container.decodeIfPresent(String.self, forKey: .backingColor)
        backingOpacity = try container.decodeIfPresent(Double.self, forKey: .backingOpacity) ?? 0.78
        accentColor = try container.decodeIfPresent(String.self, forKey: .accentColor)
        strokeColor = try container.decodeIfPresent(String.self, forKey: .strokeColor)
        strokeWidth = try container.decodeIfPresent(Double.self, forKey: .strokeWidth) ?? 0.0
        shadowOpacity = try container.decodeIfPresent(Double.self, forKey: .shadowOpacity) ?? 0.0
        enterAnimation = try container.decodeIfPresent(TextAnimationKind.self, forKey: .enterAnimation) ?? .none
        exitAnimation = try container.decodeIfPresent(TextAnimationKind.self, forKey: .exitAnimation) ?? .none
        enterDuration = try container.decodeIfPresent(Double.self, forKey: .enterDuration) ?? 0.35
        exitDuration = try container.decodeIfPresent(Double.self, forKey: .exitDuration) ?? 0.30
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(content, forKey: .content)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(fontName, forKey: .fontName)
        try container.encode(fontScale, forKey: .fontScale)
        try container.encodeIfPresent(scaleX, forKey: .scaleX)
        try container.encodeIfPresent(scaleY, forKey: .scaleY)
        try container.encodeIfPresent(presetID, forKey: .presetID)
        try container.encode(color, forKey: .color)
        try container.encodeIfPresent(background, forKey: .background)
        try container.encode(position, forKey: .position)
        try container.encode(alignment, forKey: .alignment)
        try container.encode(opacity, forKey: .opacity)
        try container.encodeIfPresent(start, forKey: .start)
        try container.encodeIfPresent(end, forKey: .end)
        // Omit new backing/stroke/shadow/animation keys when at defaults for legacy compatibility.
        if backingStyle != .none { try container.encode(backingStyle, forKey: .backingStyle) }
        try container.encodeIfPresent(backingColor, forKey: .backingColor)
        if backingOpacity != 0.78 { try container.encode(backingOpacity, forKey: .backingOpacity) }
        try container.encodeIfPresent(accentColor, forKey: .accentColor)
        try container.encodeIfPresent(strokeColor, forKey: .strokeColor)
        if strokeWidth != 0.0 { try container.encode(strokeWidth, forKey: .strokeWidth) }
        if shadowOpacity != 0.0 { try container.encode(shadowOpacity, forKey: .shadowOpacity) }
        if enterAnimation != .none { try container.encode(enterAnimation, forKey: .enterAnimation) }
        if exitAnimation != .none { try container.encode(exitAnimation, forKey: .exitAnimation) }
        if enterDuration != 0.35 { try container.encode(enterDuration, forKey: .enterDuration) }
        if exitDuration != 0.30 { try container.encode(exitDuration, forKey: .exitDuration) }
    }

    /// True when this enabled overlay uses an enter or exit animation (signals live playback rendering).
    public var hasAnimation: Bool {
        enabled && (enterAnimation != .none || exitAnimation != .none)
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

    fileprivate func glyphLayout(
        in bounds: CGRect,
        context: TextTokenContext? = nil,
        visibleCharacterFraction: Double = 1.0
    ) -> (image: CGImage?, layout: TextOverlayLayout)? {
        guard enabled, !content.isEmpty, opacity.isFinite, opacity > 0,
              position.x.isFinite, position.y.isFinite, fontScale.isFinite,
              !bounds.isEmpty, !bounds.isInfinite else { return nil }
        let resolved = TextTokens.resolve(content, in: context).text
        guard !resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let fullGlyphs = OverlayGlyphs.image(self, text: resolved, bounds: bounds) else { return nil }
        let rasterScale = OverlayGlyphs.rasterScale(for: bounds)
        let naturalSize = CGSize(width: CGFloat(fullGlyphs.width) * rasterScale, height: CGFloat(fullGlyphs.height) * rasterScale)
        let layout = TextOverlayLayout(overlay: self, canvas: bounds, naturalSize: naturalSize)

        if visibleCharacterFraction < 1.0 - 1e-9 {
            let visibleCount = TextAnimationEvaluator.visibleCharacterCount(
                total: resolved.count,
                fraction: visibleCharacterFraction
            )
            if visibleCount <= 0 {
                return (nil, layout)
            }
            let partial = OverlayGlyphs.image(self, text: resolved, bounds: bounds, visibleCharacterCount: visibleCount)
            return (partial, layout)
        }
        return (fullGlyphs, layout)
    }
}

public extension Array where Element == TextOverlay {
    /// True when any enabled overlay in the list has an enter or exit animation.
    var hasAnimation: Bool {
        contains(where: \.hasAnimation)
    }
}

public extension GradeEngine {
    static func compositeText(over image: CIImage, overlays: [TextOverlay], at time: Double? = nil,
                              layoutSize: CGSize? = nil, context: TextTokenContext? = nil,
                              clipDuration: Double? = nil) -> CIImage {
        let bounds = image.extent
        guard !bounds.isEmpty, !bounds.isInfinite else { return image }
        let layoutBounds = layoutSize.map { CGRect(origin: .zero, size: $0) } ?? bounds
        guard !layoutBounds.isEmpty, !layoutBounds.isInfinite else { return image }
        let scaleX = bounds.width / layoutBounds.width
        let scaleY = bounds.height / layoutBounds.height
        let shortEdge = max(1.0, min(bounds.width, bounds.height))
        var result = image
        for overlay in overlays where overlay.isVisible(at: time) {
            let anim = TextAnimationEvaluator.evaluate(overlay: overlay, at: time, clipDuration: clipDuration)
            let baseOpacity = overlay.opacity.isFinite ? min(1.0, max(0.0, overlay.opacity)) : 1.0
            let animOpacity = anim.opacity.isFinite ? min(1.0, max(0.0, anim.opacity)) : 1.0
            let effectiveOpacity = baseOpacity * animOpacity
            guard effectiveOpacity > 1e-5 else { continue }

            if overlay.kind == .title, let background = overlay.background {
                var cardColor = background
                cardColor.alpha *= animOpacity
                result = CIImage(color: CIColor(cgColor: cardColor.cgColor)).cropped(to: bounds)
                    .composited(over: result)
            }
            guard let (glyphs, layout) = overlay.glyphLayout(
                in: layoutBounds,
                context: context,
                visibleCharacterFraction: anim.visibleCharacterFraction
            ) else { continue }

            let rect = layout.rect
            let destRect = CGRect(
                x: bounds.minX + (rect.minX - layoutBounds.minX) * scaleX,
                y: bounds.minY + (rect.minY - layoutBounds.minY) * scaleY,
                width: rect.width * scaleX,
                height: rect.height * scaleY
            )

            // Build GPU animation transform around destRect centre.
            let dx = CGFloat(anim.offsetX) * bounds.width
            let dy = CGFloat(anim.offsetY) * bounds.height
            let animScale = CGFloat(anim.scale.isFinite ? max(0.05, anim.scale) : 1.0)
            let hasTransform = abs(dx) > 1e-4 || abs(dy) > 1e-4 || abs(animScale - 1.0) > 1e-4
            let animTransform: CGAffineTransform
            if hasTransform {
                animTransform = CGAffineTransform(translationX: destRect.midX + dx, y: destRect.midY + dy)
                    .scaledBy(x: animScale, y: animScale)
                    .translatedBy(x: -destRect.midX, y: -destRect.midY)
            } else {
                animTransform = .identity
            }

            let resolvedBackingColor = overlay.backingColor.flatMap(OverlayColor.init(hex:))
                ?? overlay.background
                ?? TextBackingRenderer.defaultBackingColor
            let resolvedAccentColor = overlay.accentColor.flatMap(OverlayColor.init(hex:))
                ?? TextBackingRenderer.defaultAccentColor
            let resolvedBackingOpacity = overlay.backingOpacity.isFinite
                ? min(1.0, max(0.0, overlay.backingOpacity)) : 0.78

            // Frosted backing blurs the live backdrop inside the animated rounded container.
            if overlay.backingStyle == .frosted {
                let animatedRect = hasTransform ? destRect.applying(animTransform) : destRect
                result = TextBackingRenderer.compositeFrostedBacking(
                    over: result,
                    textRect: animatedRect,
                    canvasExtent: bounds,
                    backingColor: resolvedBackingColor,
                    backingOpacity: resolvedBackingOpacity,
                    layerOpacity: effectiveOpacity
                )
            }

            // Build combined foreground layer (solid pill/lowerThirdBar backing + glyphs).
            var foreground: CIImage?
            if overlay.backingStyle == .pill || overlay.backingStyle == .lowerThirdBar {
                foreground = TextBackingRenderer.renderSolidBacking(
                    style: overlay.backingStyle,
                    textRect: destRect,
                    canvasExtent: bounds,
                    backingColor: resolvedBackingColor,
                    backingOpacity: resolvedBackingOpacity,
                    accentColor: resolvedAccentColor
                )
            }

            if let glyphs {
                let glyphTransform = CGAffineTransform(
                    a: destRect.width / CGFloat(glyphs.width), b: 0,
                    c: 0, d: destRect.height / CGFloat(glyphs.height),
                    tx: destRect.minX,
                    ty: destRect.minY
                )
                let glyphImage = CIImage(cgImage: glyphs).transformed(by: glyphTransform)
                foreground = foreground.map { glyphImage.composited(over: $0) } ?? glyphImage
            }

            guard var layer = foreground else { continue }

            if hasTransform {
                layer = layer.transformed(by: animTransform)
            }

            if anim.blurRadius.isFinite, anim.blurRadius > 0.05 {
                let scaledBlur = CGFloat(anim.blurRadius) * (shortEdge / 1080.0)
                if scaledBlur > 0.05 {
                    layer = layer.applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: scaledBlur])
                }
            }

            // GPU opacity modulation keeps CoreText glyph cache 100% invariant across opacity/fade frames.
            if effectiveOpacity < 1.0 - 1e-6 {
                layer = layer.applyingFilter("CIColorMatrix", parameters: [
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: CGFloat(effectiveOpacity)),
                ])
            }

            result = layer.composited(over: result).cropped(to: bounds)
        }
        return result
    }

    func compositeText(over image: CIImage, overlays: [TextOverlay], at time: Double? = nil,
                       layoutSize: CGSize? = nil, context: TextTokenContext? = nil,
                       clipDuration: Double? = nil) -> CIImage {
        Self.compositeText(over: image, overlays: overlays, at: time, layoutSize: layoutSize,
                           context: context, clipDuration: clipDuration)
    }

}

enum OverlayGlyphs {
    /// CoreText bitmap cache key intentionally omits `TextOverlay.opacity` so opacity fades and
    /// animated alpha transitions achieve a 100% cache hit rate with opacity applied on the GPU.
    private struct RasterKey: Hashable {
        let text: String
        let font: String
        let alignment: TextOverlay.Alignment
        let color: OverlayColor
        let fontSize: CGFloat
        let width: CGFloat
        let height: CGFloat
        let strokeColor: OverlayColor?
        let strokeWidth: CGFloat
        let shadowOpacity: CGFloat
        let visibleCharacterCount: Int?
    }

    // Text stays constant across video frames. Retain only the rasterized marks, not the full frame.
    nonisolated(unsafe) static let cache: NSCache<AnyObject, CGImage> = {
        let cache = NSCache<AnyObject, CGImage>()
        cache.totalCostLimit = 24 * 1024 * 1024
        cache.countLimit = 48
        // Installing or registering a font can change how any title or overlay resolves its name.
        _ = NotificationCenter.default.addObserver(
            forName: Notification.Name(kCTFontManagerRegisteredFontsChangedNotification as String),
            object: nil, queue: nil
        ) { _ in clearCache() }
        return cache
    }()

    static func clearCache() {
        cache.removeAllObjects()
    }

    static func shadowMetrics(fontSize: CGFloat, explicitShadowOpacity: Double = 0) -> (offset: CGSize, blur: CGFloat, alpha: CGFloat) {
        let scale = fontSize / 81 // Default 7.5% text size on a 1080 px short edge.
        if explicitShadowOpacity.isFinite, explicitShadowOpacity > 0 {
            let alpha = CGFloat(min(1.0, max(0.0, explicitShadowOpacity)))
            return (CGSize(width: 0, height: -1.8 * scale), 3.5 * scale, alpha)
        }
        return (CGSize(width: 0, height: -scale), 2 * scale, 0.7)
    }

    /// The sizes and style a title is set with on a canvas, in bitmap pixels.
    private struct Metrics {
        let maximumWidth: CGFloat
        let maximumHeight: CGFloat
        let fontSize: CGFloat
        let shadowOpacity: Double
        let shadow: (offset: CGSize, blur: CGFloat, alpha: CGFloat)
        let strokeWidth: CGFloat
        let strokeColor: OverlayColor?

        init(_ overlay: TextOverlay, bounds: CGRect) {
            let scale = OverlayGlyphs.rasterScale(for: bounds)
            maximumWidth = max(1, floor(bounds.width * 0.9 / scale))
            maximumHeight = max(1, floor(bounds.height * 0.95 / scale))
            fontSize = max(1, (min(bounds.width, bounds.height) * min(0.45, max(0.005, overlay.fontScale)) / scale).rounded())
            shadowOpacity = overlay.shadowOpacity.isFinite ? min(1.0, max(0.0, overlay.shadowOpacity)) : 0.0
            shadow = OverlayGlyphs.shadowMetrics(fontSize: fontSize, explicitShadowOpacity: shadowOpacity)
            strokeWidth = (overlay.strokeWidth.isFinite && overlay.strokeWidth > 0)
                ? CGFloat(min(20.0, overlay.strokeWidth)) : 0.0
            strokeColor = strokeWidth > 0
                ? (overlay.strokeColor.flatMap(OverlayColor.init(hex:)) ?? .black)
                : nil
        }
    }

    /// A title's words set into lines. The bitmap is drawn from this, and so is the caret's place while typing.
    struct Typesetting {
        let frame: CTFrame
        let lines: [CTLine]
        /// Each line's baseline start, in the frame's bottom-left coordinates.
        let origins: [CGPoint]
        let frameSize: CGSize
        /// The bitmap's area in the frame's coordinates, including the outline and shadow.
        let raster: CGRect
    }

    /// Canvas pixels for each bitmap pixel. Above 1 only on a canvas with an edge longer than 4,096 pixels.
    static func rasterScale(for bounds: CGRect) -> CGFloat {
        max(1, max(bounds.width, bounds.height) / 4096)
    }

    static func drawnText(_ text: String) -> String { String(text.prefix(2000)) }

    static func typesetting(_ overlay: TextOverlay, text: String, bounds: CGRect) -> Typesetting? {
        typesetting(overlay, text: drawnText(text), metrics: Metrics(overlay, bounds: bounds), visibleCharacterCount: nil)
    }

    /// `text` with a line break wherever it must turn to stay within `width` canvas pixels, and the height it is
    /// drawn at. Nil when a word is too long for one line at this size.
    static func wrapped(_ overlay: TextOverlay, text rawText: String, width: CGFloat,
                        bounds: CGRect) -> (text: String, height: CGFloat)? {
        let text = drawnText(rawText)
        let scale = rasterScale(for: bounds)
        let font = overlay.coreTextFont(size: Metrics(overlay, bounds: bounds).fontSize)
        let attributed = NSAttributedString(
            string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]
        )
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        let characters = text as NSString
        var lines: [String] = []
        var start = 0
        while start < characters.length {
            // CoreText may turn at a hyphen, or inside a word that is too long. Go back to where the word starts.
            var end = min(characters.length, start + CTTypesetterSuggestLineBreak(typesetter, start, Double(width / scale)))
            while end > start, !mayTurn(characters, at: end) { end -= 1 }
            guard end > start else { return nil }
            lines.append(characters.substring(with: NSRange(location: start, length: end - start))
                .trimmingCharacters(in: .whitespacesAndNewlines))
            start = end
        }
        let result = lines.joined(separator: "\n")
        guard let set = typesetting(overlay, text: result, bounds: bounds) else { return nil }
        return (result, set.raster.height * scale)
    }

    /// True when a line may end before `index`: at a space, or beside a character that isn't written with spaces.
    private static func mayTurn(_ text: NSString, at index: Int) -> Bool {
        guard index > 0, index < text.length else { return true }
        return [index - 1, index].contains { position in
            guard let scalar = Unicode.Scalar(text.character(at: position)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar) || isUnspaced(scalar)
        }
    }

    /// True for scripts written without spaces between words: Thai, Lao, Burmese, Khmer, Chinese and Japanese.
    static func isUnspaced(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x2E80...0x9FFF, 0xF900...0xFAFF, 0xFF00...0xFF9F: true
        default: false
        }
    }

    static func image(
        _ overlay: TextOverlay,
        text rawText: String? = nil,
        bounds: CGRect,
        visibleCharacterCount: Int? = nil
    ) -> CGImage? {
        let metrics = Metrics(overlay, bounds: bounds)
        let text = drawnText(rawText ?? overlay.content)
        let clampedVisibleCount: Int? = visibleCharacterCount.flatMap { count in
            count < text.count ? max(0, count) : nil
        }

        let lookup = RasterKey(
            text: text,
            font: overlay.fontName,
            alignment: overlay.alignment,
            color: overlay.color,
            fontSize: metrics.fontSize,
            width: metrics.maximumWidth,
            height: metrics.maximumHeight,
            strokeColor: metrics.strokeColor,
            strokeWidth: metrics.strokeWidth,
            shadowOpacity: CGFloat(metrics.shadowOpacity),
            visibleCharacterCount: clampedVisibleCount
        ) as AnyObject
        if let image = cache.object(forKey: lookup) { return image }

        guard let set = typesetting(overlay, text: text, metrics: metrics, visibleCharacterCount: clampedVisibleCount) else {
            return nil
        }
        let width = Int(set.raster.width)
        let height = Int(set.raster.height)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: GradeEngine.sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.textMatrix = .identity
        context.translateBy(x: -set.raster.minX, y: -set.raster.minY)
        context.setShadow(offset: metrics.shadow.offset, blur: metrics.shadow.blur,
                          color: CGColor(gray: 0, alpha: metrics.shadow.alpha))
        CTFrameDraw(set.frame, context)
        guard let image = context.makeImage() else { return nil }
        cache.setObject(image, forKey: lookup, cost: image.bytesPerRow * image.height)
        return image
    }

    private static func typesetting(
        _ overlay: TextOverlay,
        text: String,
        metrics: Metrics,
        visibleCharacterCount: Int?
    ) -> Typesetting? {
        let fontSize = metrics.fontSize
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
        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): overlay.coreTextFont(size: fontSize),
            // Set without `overlay.opacity`, which is applied on the GPU.
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): overlay.color.cgColor,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
        ]
        var strokePadding: CGFloat = 0
        if metrics.strokeWidth > 0, let strokeColor = metrics.strokeColor {
            // Negative kCTStrokeWidthAttributeName draws fill + stroke in CoreText (% of point size).
            let strokePercent = min(30.0, metrics.strokeWidth * 2.5)
            attributes[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = NSNumber(value: -Double(strokePercent))
            attributes[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = strokeColor.cgColor
            strokePadding = ceil(fontSize * (strokePercent / 100.0)) + 2
        }

        let attributed = NSMutableAttributedString(string: text, attributes: attributes)
        if let visibleCount = visibleCharacterCount, visibleCount < text.count {
            let splitIndex = text.index(text.startIndex, offsetBy: visibleCount)
            let utf16Offset = splitIndex.utf16Offset(in: text)
            let hiddenLength = attributed.length - utf16Offset
            if hiddenLength > 0 {
                let hiddenRange = NSRange(location: utf16Offset, length: hiddenLength)
                attributed.addAttribute(
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String),
                    value: CGColor(gray: 0, alpha: 0),
                    range: hiddenRange
                )
                attributed.removeAttribute(NSAttributedString.Key(kCTStrokeWidthAttributeName as String), range: hiddenRange)
                attributed.removeAttribute(NSAttributedString.Key(kCTStrokeColorAttributeName as String), range: hiddenRange)
            }
        }

        let framesetter = CTFramesetterCreateWithAttributedString(attributed)
        let measure = CTFramesetterSuggestFrameSizeWithConstraints(framesetter, CFRangeMake(0, 0), nil,
            CGSize(width: metrics.maximumWidth, height: .greatestFiniteMagnitude), nil)
        let frameWidth = max(1, min(metrics.maximumWidth, ceil(measure.width) + 2))
        let frameHeight = max(1, min(metrics.maximumHeight, ceil(measure.height) + 2))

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
        let shadow = metrics.shadow
        let shadowSpread = ceil(2 * shadow.blur) + 2 + strokePadding
        let shadowBounds = inkBounds.offsetBy(dx: shadow.offset.width, dy: shadow.offset.height)
            .insetBy(dx: -shadowSpread, dy: -shadowSpread)
        let raster = frameBounds.union(inkBounds.insetBy(dx: -(1 + strokePadding), dy: -(1 + strokePadding))).union(shadowBounds).integral
        return Typesetting(frame: frame, lines: lines, origins: origins, frameSize: frameBounds.size, raster: raster)
    }
}
