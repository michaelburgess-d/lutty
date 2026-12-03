import CoreGraphics
import CoreImage
import Foundation

public enum StyleMaskMode: String, Codable, CaseIterable, Sendable {
    case whole
    case brush
    case inverseBrush

    public var usesBrush: Bool { self != .whole }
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

    public init(id: UUID = UUID(), name: String = "Style layer", styleKey: String? = nil, strength: Double = 1,
                enabled: Bool = true, mask: StyleMaskMode = .whole, strokes: [StyleBrushStroke] = [], texture: StyleTexture? = nil) {
        self.id = id
        self.name = name
        self.styleKey = styleKey
        self.strength = strength
        self.enabled = enabled
        self.mask = mask
        self.strokes = strokes
        self.texture = texture
    }
}

/// A catalog tile targets a whole-frame layer. Brush layers are retained even when a tile is chosen alone.
public enum StyleTileSelection {
    case only
    case toggle

    @discardableResult
    public func apply(key: String?, name: String, to layers: inout [StyleLayerDecision]) -> UUID? {
        guard let key else {
            if self == .only {
                for index in layers.indices where layers[index].enabled { layers[index].enabled = false }
            }
            return nil
        }
        let index: Int
        if let existing = layers.firstIndex(where: { $0.styleKey == key && $0.mask == .whole }) {
            index = existing
            if self == .toggle { layers[index].enabled.toggle() }
        } else {
            index = layers.count
            layers.append(StyleLayerDecision(name: name, styleKey: key))
        }
        if self == .only {
            for layerIndex in layers.indices { layers[layerIndex].enabled = layerIndex == index }
        }
        return layers[index].id
    }
}

extension GradeEngine {
    public func applyStyleLayers(
        _ source: CIImage,
        layers: [StyleLayerDecision],
        resolve: (String) -> Cube?
    ) -> CIImage {
        var image = source
        for layer in layers where layer.enabled {
            let strength = PictureAdjustments.clamp(layer.strength, to: 0...1)
            guard strength > 0, let styleKey = layer.styleKey, let style = resolve(styleKey) else { continue }
            let mask: CIImage?
            if layer.mask == .brush && layer.strokes.isEmpty { continue }
            if layer.mask.usesBrush && !layer.strokes.isEmpty {
                guard let raster = StyleMaskCache.shared.mask(for: layer, extent: image.extent) else { continue }
                mask = layer.mask == .inverseBrush ? raster.applyingFilter("CIColorInvert") : raster
            } else {
                mask = nil
            }
            var styled = style.apply(to: image, strength: strength)
            if let texture = layer.texture { styled = texture.apply(to: styled, strength: strength) }
            if let mask {
                image = styled.applyingFilter("CIBlendWithMask", parameters: [
                    "inputBackgroundImage": image,
                    "inputMaskImage": mask
                ]).cropped(to: image.extent)
            } else {
                image = styled
            }
        }
        return image
    }
}

private final class StyleMaskCache: Sendable {
    static let shared = StyleMaskCache()

    private let storage = Storage()

    func mask(for layer: StyleLayerDecision, extent: CGRect) -> CIImage? {
        guard !layer.strokes.isEmpty, !extent.isInfinite, !extent.isEmpty,
              extent.width.isFinite, extent.height.isFinite else { return nil }
        let scale = min(1, 768 / max(extent.width, extent.height))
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
            storage.cache.setObject(entry, forKey: key, cost: width * height + pointCount * MemoryLayout<StyleMaskPoint>.stride)
            bitmap = newBitmap
        }
        return CIImage(cgImage: bitmap, options: [.colorSpace: NSNull()])
            .transformed(by: CGAffineTransform(a: extent.width / CGFloat(width), b: 0, c: 0,
                                              d: extent.height / CGFloat(height), tx: extent.minX, ty: extent.minY))
    }

    private static func draw(_ strokes: [StyleBrushStroke], width: Int, height: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        context.setFillColor(gray: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for stroke in strokes {
            guard stroke.radius.isFinite, stroke.radius > 0 else { continue }
            let points = stroke.points.compactMap { point -> CGPoint? in
                guard point.x.isFinite, point.y.isFinite else { return nil }
                return CGPoint(x: PictureAdjustments.clamp(point.x, to: 0...1) * Double(width),
                               y: PictureAdjustments.clamp(point.y, to: 0...1) * Double(height))
            }
            guard let first = points.first else { continue }
            let path = CGMutablePath()
            path.addLines(between: points)
            let radius = min(0.5, stroke.radius) * Double(min(width, height))
            let hardness = PictureAdjustments.clamp(stroke.hardness, to: 0...1)
            let featherWidth = radius * PictureAdjustments.clamp(stroke.feather ?? 0, to: 0...1)
            let outerRadius = radius + featherWidth
            let softWidth = radius * (1 - hardness) + featherWidth
            let bandLimit = featherWidth > 0 ? 24 : 12
            let bands = max(1, min(bandLimit, Int(ceil(softWidth))))
            let color: CGFloat = stroke.erases ? 0 : 1
            for band in 1...bands {
                let inset = Double(band) / Double(bands)
                let alpha = 1 / CGFloat(bands - band + 1)
                let bandRadius = max(0.5, outerRadius - softWidth * inset)
                if points.count == 1 {
                    context.setFillColor(gray: color, alpha: alpha)
                    context.fillEllipse(in: CGRect(x: first.x - bandRadius, y: first.y - bandRadius,
                                                  width: 2 * bandRadius, height: 2 * bandRadius))
                } else {
                    context.setStrokeColor(gray: color, alpha: alpha)
                    context.setLineWidth(2 * bandRadius)
                    context.addPath(path)
                    context.strokePath()
                }
            }
        }
        return context.makeImage()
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
