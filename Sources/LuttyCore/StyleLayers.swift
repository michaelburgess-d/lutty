import CoreGraphics
import CoreImage
import Foundation
import simd

public enum StyleMaskMode: String, Codable, CaseIterable, Sendable {
    case whole
    case brush
    case inverseBrush
    case smart

    public var usesBrush: Bool { self == .brush || self == .inverseBrush }
    public var isSmart: Bool { self == .smart }

    /// The name shown in the layer controls, the layer menus and VoiceOver.
    public var title: String {
        switch self {
        case .whole: "Whole Frame"
        case .brush: "Brush"
        case .inverseBrush: "Inverse Brush"
        case .smart: "Smart Mask"
        }
    }
}

public struct StyleMaskPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct StyleBrushStroke: Codable, Hashable, Sendable {
    public var points: [StyleMaskPoint]
    public var radius: Double
    public var hardness: Double
    public var erases: Bool
    public var feather: Double?

    public init(points: [StyleMaskPoint], radius: Double, hardness: Double = 0.8, erases: Bool = false,
                feather: Double? = nil) {
        self.points = points
        self.radius = radius
        self.hardness = hardness
        self.erases = erases
        self.feather = feather
    }
}

public struct StyleLayerDecision: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var styleKey: String?
    public var strength: Double
    public var enabled: Bool
    public var mask: StyleMaskMode
    public var strokes: [StyleBrushStroke]
    public var texture: StyleTexture?
    public var smartMask: SmartMaskConfig?
    public var adjustments: PictureAdjustments?

    public init(id: UUID = UUID(), name: String = "Style layer", styleKey: String? = nil, strength: Double = 1,
                enabled: Bool = true, mask: StyleMaskMode = .whole, strokes: [StyleBrushStroke] = [],
                texture: StyleTexture? = nil, smartMask: SmartMaskConfig? = nil,
                adjustments: PictureAdjustments? = nil) {
        self.id = id
        self.name = name
        self.styleKey = styleKey
        self.strength = strength
        self.enabled = enabled
        self.mask = mask
        self.strokes = strokes
        self.texture = texture
        self.smartMask = smartMask
        self.adjustments = adjustments
    }

    public var isAdjustmentLayer: Bool { adjustments != nil }
    public var isHybrid: Bool { adjustments != nil && (styleKey != nil || texture != nil) }
    public var hasActiveContent: Bool { styleKey != nil || isAdjustmentLayer }
    public var hasEffectiveAdjustments: Bool {
        adjustments.map { $0.withoutVignette != PictureAdjustments() } ?? false
    }

    public func validateAdjustmentLayer() throws {
        guard !isHybrid else {
            throw LuttyError.message("An adjustment layer cannot also carry a creative style or texture.")
        }
        if let adjustments {
            guard adjustments.hasValidBounds else {
                throw LuttyError.message("Adjustment layer values are out of range.")
            }
            guard adjustments.vignette == 0 else {
                throw LuttyError.message("Vignette applies to the whole cropped frame and cannot be set on an adjustment layer.")
            }
            guard !adjustments.hasDepthEffects else {
                throw LuttyError.message("Depth effects apply in scene light to the whole frame and cannot be set on an adjustment layer.")
            }
        }
    }

    public static func adjustmentBrush(
        id: UUID = UUID(),
        name: String = "Adjustment Brush",
        adjustments: PictureAdjustments = PictureAdjustments(),
        mask: StyleMaskMode = .brush,
        strength: Double = 1
    ) -> StyleLayerDecision {
        StyleLayerDecision(
            id: id,
            name: name,
            styleKey: nil,
            strength: PictureAdjustments.clamp(strength, to: 0...1),
            enabled: true,
            mask: mask,
            strokes: [],
            texture: nil,
            smartMask: nil,
            adjustments: adjustments.withoutVignette
        )
    }
}

/// A catalog tile selects or toggles a whole-frame style layer.
public enum StyleTileSelection {
    case only
    case toggle

    @discardableResult
    public func apply(key: String?, name: String, to layers: inout [StyleLayerDecision]) -> UUID? {
        guard let key else {
            if self == .only { layers.removeAll() }
            return nil
        }
        let existing = layers.firstIndex { $0.styleKey == key && $0.mask == .whole }
        if self == .only {
            var chosen = existing.map { layers[$0] } ?? StyleLayerDecision(name: name, styleKey: key)
            chosen.enabled = true
            layers = [chosen]
            return chosen.id
        }
        if let existing {
            layers[existing].enabled.toggle()
            return layers[existing].id
        }
        let added = StyleLayerDecision(name: name, styleKey: key)
        layers.append(added)
        return added.id
    }
}

enum StyleLayerCoverage {
    case whole
    case none
    case mask(CIImage)
}

extension GradeEngine {
    static func coverage(
        of layer: StyleLayerDecision,
        extent: CGRect,
        mattes: SmartMatteSet,
        depthMap: DepthMap? = nil,
        at time: Double? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        guideSource: CIImage? = nil
    ) -> StyleLayerCoverage {
        switch layer.mask {
        case .whole:
            return .whole
        case .brush:
            guard !layer.strokes.isEmpty,
                  let raster = StyleMaskCache.shared.mask(for: layer, extent: extent) else { return .none }
            return .mask(raster)
        case .inverseBrush:
            guard !layer.strokes.isEmpty else { return .whole }
            guard let raster = StyleMaskCache.shared.mask(for: layer, extent: extent) else { return .none }
            return .mask(raster.applyingFilter("CIColorInvert"))
        case .smart:
            guard let config = layer.smartMask, config.kind.isSupported else { return .none }
            let resolved: (image: CGImage, cacheTag: String)?
            let fallbackWidth: Int
            let fallbackHeight: Int
            if config.kind == .depth {
                let effectiveDepth = depthMap ?? mattes.matte(for: config)?.depthMap
                guard let effectiveDepth,
                      let depthFrame = effectiveDepth.resolvedImage(atEditedTime: time, timeline: timeline) else {
                    return .none
                }
                fallbackWidth = depthFrame.image.width
                fallbackHeight = depthFrame.image.height
                resolved = DepthKernels.evaluateDepthRangeMask(
                    depthImage: depthFrame.image,
                    cacheTag: depthFrame.cacheTag,
                    range: config.depthRange ?? DepthMaskRange()
                )
            } else {
                guard let matte = mattes.matte(for: config) else { return .none }
                fallbackWidth = matte.image.width
                fallbackHeight = matte.image.height
                if matte.track != nil {
                    resolved = matte.resolvedImage(atEditedTime: time, timeline: timeline)
                } else if !matte.isEmpty {
                    resolved = matte.resolvedImage(atEditedTime: time, timeline: timeline)
                } else {
                    resolved = nil
                }
            }
            guard let resolved else {
                guard !layer.strokes.isEmpty,
                      let zeroBase = SmartMatteResult.makeGray8Image(
                          pixels: [UInt8](repeating: 0, count: fallbackWidth * fallbackHeight),
                          width: fallbackWidth,
                          height: fallbackHeight
                      ) else { return .none }
                let strokeKey = "\(layer.id.uuidString)|empty|\(fallbackWidth)x\(fallbackHeight)"
                guard let composited = MaskEdgeRefinement.compositeBrushStrokes(
                    layer.strokes, over: zeroBase, cacheKey: strokeKey
                ), let placed = StyleMaskCache.place(composited, in: extent) else { return .none }
                return .mask(placed)
            }
            let guide: CGImage? = if config.refinement.fineEdges, let guideSource {
                MaskEdgeRefinement.makeGuideImage(from: guideSource, width: resolved.image.width, height: resolved.image.height)
            } else {
                nil
            }
            guard let refined = MaskEdgeRefinement.refinedWithTag(
                resolved.image,
                cacheKey: resolved.cacheTag,
                refinement: config.refinement,
                guide: guide
            ) else { return .none }
            let finalMatte: CGImage
            if !layer.strokes.isEmpty {
                let strokeKey = "\(layer.id.uuidString)|\(refined.cacheTag)"
                guard let composited = MaskEdgeRefinement.compositeBrushStrokes(
                    layer.strokes, over: refined.image, cacheKey: strokeKey
                ) else { return .none }
                finalMatte = composited
            } else {
                finalMatte = refined.image
            }
            guard let placed = StyleMaskCache.place(finalMatte, in: extent) else { return .none }
            return .mask(placed)
        }
    }

    public func applyStyleLayers(
        _ source: CIImage,
        layers: [StyleLayerDecision],
        at time: Double? = nil,
        cropBounds: CGRect? = nil,
        mattes: SmartMatteSet = .init(),
        depthMap: DepthMap? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        resolve: (String) -> Cube?
    ) -> CIImage {
        let result = applyStyleLayers(source, layers: layers, at: time, cropBounds: cropBounds,
                                      bloomsFromSceneLight: false, mattes: mattes, depthMap: depthMap,
                                      timeline: timeline, resolve: resolve)
        guard let grain = result.grain else { return result.image }
        return StyleTexture.applyGrain(to: result.image, amount: grain,
                                       reference: StyleTexture.valid(cropBounds) ?? result.image.extent, at: time)
    }

    /// Applies each layer's style and its glow and halation, and collects its film grain as an amount map instead
    /// of adding it, so grain can follow the geometry and crop and be added to the delivered frame. Scene-rendered
    /// grades bloom from scene light before the curve (`sceneBloom`), so `bloomsFromSceneLight` skips it here.
    func applyStyleLayers(
        _ source: CIImage,
        layers: [StyleLayerDecision],
        at time: Double? = nil,
        cropBounds: CGRect? = nil,
        bloomsFromSceneLight: Bool,
        mattes: SmartMatteSet = .init(),
        depthMap: DepthMap? = nil,
        timeline: TimelineEdits = TimelineEdits(),
        resolve: (String) -> Cube?
    ) -> (image: CIImage, grain: CIImage?) {
        var image = source
        var grain: CIImage?
        for layer in layers where layer.enabled {
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
            guard strength > 0 else { continue }
            if let adjustments = layer.adjustments {
                let local = adjustments.withoutVignette
                guard local != PictureAdjustments() else { continue }
                let mask: CIImage?
                switch Self.coverage(of: layer, extent: image.extent, mattes: mattes, depthMap: depthMap, at: time, timeline: timeline, guideSource: source) {
                case .none: continue
                case .whole: mask = nil
                case .mask(let raster): mask = raster
                }
                let adjusted = adjustPicture(image, with: local, includeVignette: false)
                if let mask {
                    image = StyleKernels.apply(Self.maskedBlendKernel, to: image, arguments: [adjusted, mask, strength])
                } else if strength >= 1 {
                    image = adjusted
                } else {
                    image = StyleKernels.apply(StyleKernels.blend, to: image, arguments: [adjusted, strength])
                }
                continue
            }
            guard let styleKey = layer.styleKey, let style = resolve(styleKey) else { continue }
            let mask: CIImage?
            switch Self.coverage(of: layer, extent: image.extent, mattes: mattes, depthMap: depthMap, at: time, timeline: timeline, guideSource: source) {
            case .none: continue
            case .whole: mask = nil
            case .mask(let raster): mask = raster
            }
            var styled = style.apply(to: image, strength: strength)
            if let texture = layer.texture {
                if !bloomsFromSceneLight {
                    styled = texture.applyBloom(to: styled, strength: strength, referenceBounds: cropBounds)
                }
                let amount = StyleTexture.unit(texture.grain) * strength
                if amount > 0 {
                    let field = StyleTexture.constant(amount, extent: image.extent)
                    let masked = mask.map { StyleTexture.scaled(field, by: $0) } ?? field
                    grain = grain.map { StyleTexture.sum($0, masked) } ?? masked
                }
            }
            if let mask {
                image = styled.applyingFilter("CIBlendWithMask", parameters: [
                    "inputBackgroundImage": image,
                    "inputMaskImage": mask
                ]).cropped(to: image.extent)
            } else {
                image = styled
            }
        }
        return (image, grain)
    }

    /// Extended-range-safe masked blend preserving HDR (> 1) and wide-gamut negative P3 channels.
    private static let maskedBlendKernel = CIColorKernel(source: """
        kernel vec4 maskedBlend(__sample background, __sample foreground, __sample mask, float strength) {
            vec4 bg = unpremultiply(background);
            vec4 fg = unpremultiply(foreground);
            float t = clamp(mask.r * strength, 0.0, 1.0);
            return premultiply(vec4(mix(bg.rgb, fg.rgb, t), bg.a));
        }
        """)!
}

final class StyleMaskCache: Sendable {
    static let shared = StyleMaskCache()

    private let storage = Storage()

    func mask(for layer: StyleLayerDecision, extent: CGRect) -> CIImage? {
        guard !layer.strokes.isEmpty, !extent.isInfinite, !extent.isEmpty,
              extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(1, 1024 / max(extent.width, extent.height))
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let key = "\(layer.id.uuidString)/\(width)x\(height)" as NSString
        let bitmap: CGImage
        if let cached = storage.cache.object(forKey: key), cached.strokes == layer.strokes {
            bitmap = cached.bitmap
        } else {
            guard let newBitmap = Self.draw(layer.strokes, width: width, height: height) else { return nil }
            let entry = Entry(strokes: layer.strokes, bitmap: newBitmap)
            let pointCount = layer.strokes.reduce(0) { $0 + $1.points.count }
            storage.cache.setObject(
                entry, forKey: key,
                cost: width * height * MemoryLayout<UInt16>.stride + pointCount * MemoryLayout<StyleMaskPoint>.stride
            )
            bitmap = newBitmap
        }
        return Self.place(bitmap, in: extent)
    }

    static func place(_ bitmap: CGImage, in extent: CGRect) -> CIImage? {
        guard !extent.isInfinite, !extent.isEmpty,
              extent.width.isFinite, extent.height.isFinite,
              bitmap.width > 0, bitmap.height > 0 else { return nil }
        return CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            .clampedToExtent()
            .transformed(by: CGAffineTransform(a: extent.width / CGFloat(bitmap.width), b: 0, c: 0,
                                               d: extent.height / CGFloat(bitmap.height), tx: extent.minX, ty: extent.minY))
            .cropped(to: extent)
    }

    private static func draw(_ strokes: [StyleBrushStroke], width: Int, height: Int) -> CGImage? {
        var mask = [Float](repeating: 0, count: width * height)

        for stroke in strokes {
            guard let field = BrushStrokeRasterizer.distanceField(for: stroke, width: width, height: height) else {
                continue
            }
            let target: Float = stroke.erases ? 0 : 1
            field.forEachCoveredPixel { row, column, coverage in
                let index = row * width + column
                mask[index] += coverage * (target - mask[index])
            }
        }

        let pixels = mask.map { UInt16((min(1, max(0, $0)) * 65535).rounded()) }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let byteOrder: CGBitmapInfo = (Int(CFByteOrderGetCurrent()) == Int(CFByteOrderLittleEndian.rawValue))
            ? .byteOrder16Little : .byteOrder16Big
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | byteOrder.rawValue)
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 16,
            bytesPerRow: width * MemoryLayout<UInt16>.stride,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private final class Storage: @unchecked Sendable {
        let cache = NSCache<NSString, Entry>()

        init() {
            cache.totalCostLimit = 12 * 1024 * 1024
            cache.countLimit = 32
        }
    }

    private final class Entry {
        let strokes: [StyleBrushStroke]
        let bitmap: CGImage

        init(strokes: [StyleBrushStroke], bitmap: CGImage) {
            self.strokes = strokes
            self.bitmap = bitmap
        }
    }
}

/// Shared SIMD polyline distance-field rasterizer for style brush strokes and smart-mask edge brush edits.
internal enum BrushStrokeRasterizer {
    struct DistanceField {
        let columns: ClosedRange<Int>
        let rows: ClosedRange<Int>
        let inner: Float
        let outer: Float
        let outerSquared: Float
        let distances: [Float]

        @inline(__always)
        func forEachCoveredPixel(_ body: (_ row: Int, _ column: Int, _ coverage: Float) -> Void) {
            let boxWidth = columns.count
            let firstColumn = columns.lowerBound
            let firstRow = rows.lowerBound
            let inverseSpan = 1 / (outer - inner)
            for row in rows {
                let distanceRow = (row - firstRow) * boxWidth
                for column in columns {
                    let distanceSquared = distances[distanceRow + column - firstColumn]
                    if distanceSquared >= outerSquared { continue }
                    let t = max(0, (distanceSquared.squareRoot() - inner) * inverseSpan)
                    let coverage = 1 - t * t * (3 - 2 * t)
                    body(row, column, coverage)
                }
            }
        }
    }

    static func distanceField(
        for stroke: StyleBrushStroke,
        width: Int,
        height: Int
    ) -> DistanceField? {
        guard stroke.radius.isFinite, stroke.radius > 0, width > 0, height > 0 else { return nil }
        let points: [SIMD2<Float>] = stroke.points.compactMap { point in
            guard point.x.isFinite, point.y.isFinite else { return nil }
            let x = PictureAdjustments.clamp(point.x, to: 0...1)
            let y = PictureAdjustments.clamp(point.y, to: 0...1)
            // The bitmap's first row is at the top. Stroke coordinates start at the bottom.
            return SIMD2(Float(x * Double(width)), Float((1.0 - y) * Double(height)))
        }
        guard let first = points.first else { return nil }

        let shortEdge = Double(min(width, height))
        let radius = Float(min(0.5, stroke.radius) * shortEdge)
        let hardness = Float(PictureAdjustments.clamp(stroke.hardness, to: 0...1))
        let feather = Float(PictureAdjustments.clamp(stroke.feather ?? 0, to: 0...1))
        let core = radius * hardness
        let edge = max(0.5, radius * (1 + feather))
        // A one-pixel transition also antialiases a hard brush.
        let inner = min(core, max(0, edge - 0.5))
        let outer = max(edge, inner + 1)
        let innerSquared = inner * inner
        let outerSquared = outer * outer

        func columns(_ lower: Float, _ upper: Float) -> ClosedRange<Int> {
            max(0, Int(floor(lower - outer)))...min(width - 1, Int(ceil(upper + outer)))
        }
        func rows(_ lower: Float, _ upper: Float) -> ClosedRange<Int> {
            max(0, Int(floor(lower - outer)))...min(height - 1, Int(ceil(upper + outer)))
        }

        var lower = first
        var upper = first
        for point in points.dropFirst() {
            lower = simd_min(lower, point)
            upper = simd_max(upper, point)
        }
        let columnsInStroke = columns(lower.x, upper.x)
        let rowsInStroke = rows(lower.y, upper.y)
        let boxWidth = columnsInStroke.count
        let firstColumn = columnsInStroke.lowerBound
        let firstRow = rowsInStroke.lowerBound
        var distances = [Float](repeating: outerSquared, count: boxWidth * rowsInStroke.count)

        // Find the distance to the nearest point on the polyline. Applying
        // coverage once per stroke keeps overlapping segments from building opacity.
        var start = first
        for end in points.count == 1 ? points[...] : points.dropFirst() {
            let segment = end - start
            let lengthSquared = simd_length_squared(segment)
            let inverseLengthSquared = lengthSquared > 1e-8 ? 1 / lengthSquared : 0
            let segmentColumns = columns(min(start.x, end.x), max(start.x, end.x))
            let segmentRows = rows(min(start.y, end.y), max(start.y, end.y))
            for row in segmentRows {
                let rowOffset = (row - firstRow) * boxWidth
                for column in segmentColumns {
                    let index = rowOffset + column - firstColumn
                    if distances[index] <= innerSquared { continue }
                    let offset = SIMD2(Float(column) + 0.5, Float(row) + 0.5) - start
                    let t = min(1, max(0, simd_dot(offset, segment) * inverseLengthSquared))
                    let distanceSquared = simd_length_squared(offset - t * segment)
                    distances[index] = min(distances[index], distanceSquared)
                }
            }
            start = end
        }

        return DistanceField(
            columns: columnsInStroke,
            rows: rowsInStroke,
            inner: inner,
            outer: outer,
            outerSquared: outerSquared,
            distances: distances
        )
    }
}
