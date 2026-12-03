import CoreImage
import Foundation
import ImageIO

public enum LuttyError: LocalizedError {
    case message(String)

    public var errorDescription: String? {
        switch self {
        case .message(let message): message
        }
    }
}

public enum InputProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case display
    case slog3Cine
    case slog3Gamut3

    public var id: Self { self }
    public var isLog: Bool { self != .display }
    public var title: String {
        switch self {
        case .display: "Display"
        case .slog3Cine: "S-Log3 / S-Gamut3.Cine"
        case .slog3Gamut3: "S-Log3 / S-Gamut3"
        }
    }
}

public enum FrameCrop: String, CaseIterable, Identifiable, Sendable {
    case original = "Original"
    case square = "1:1"
    case portrait = "4:5"
    case classicPortrait = "3:4"
    case photoPortrait = "2:3"
    case vertical = "9:16"
    case classic = "4:3"
    case photo = "3:2"
    case wide = "16:9"
    case panorama = "2:1"
    case cinema = "2.39:1"

    public var id: Self { self }

    public var ratio: Double? {
        switch self {
        case .original: nil
        case .square: 1
        case .portrait: 4.0 / 5
        case .classicPortrait: 3.0 / 4
        case .photoPortrait: 2.0 / 3
        case .vertical: 9.0 / 16
        case .classic: 4.0 / 3
        case .photo: 3.0 / 2
        case .wide: 16.0 / 9
        case .panorama: 2
        case .cinema: 2.39
        }
    }

    public func rectangle(in bounds: CGRect) -> CGRect {
        guard let aspect = ratio else { return bounds }
        let width = floor(min(bounds.width, bounds.height * aspect))
        let height = floor(min(bounds.height, bounds.width / aspect))
        return CGRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2),
                      width: width, height: height)
    }
}

public struct Grade: Sendable {
    public var input: InputProfile = .display
    public var technicalLook: Cube?
    public var autoMode: AutoMode = .folderDefault
    public var autoAdjustment: AutoAdjustment?
    public var look: Cube?
    public var strength: Double = 1
    public var crop: FrameCrop = .original
    public var cropRectangle: CGRect?
    public var picture = PictureAdjustments()
    public var styleLayers: [StyleLayerDecision] = []
    public var layerStyles: [String: Cube] = [:]
    public var textOverlays: [TextOverlay] = []
    public var timeline = TimelineEdits()
    public var audio = AudioEdits()

    public func cropBounds(in source: CGRect) -> CGRect {
        guard let cropRectangle, CropGeometry.isValid(cropRectangle) else { return crop.rectangle(in: source) }
        return CropGeometry.pixels(cropRectangle, in: source)
    }

    public func normalizedCrop(for size: CGSize) -> CGRect {
        if let cropRectangle, CropGeometry.isValid(cropRectangle) { return cropRectangle }
        guard size.width > 0, size.height > 0 else { return CropGeometry.full }
        let bounds = crop.rectangle(in: CGRect(origin: .zero, size: size))
        return CGRect(x: bounds.minX / size.width, y: bounds.minY / size.height,
                      width: bounds.width / size.width, height: bounds.height / size.height)
    }

    public init() {}
}

public struct GradeEngine: Sendable {
    public static let rec709 = CGColorSpace(name: CGColorSpace.itur_709)!
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    public let context: CIContext

    public init(context: CIContext? = nil) {
        self.context = context ?? CIContext(options: Self.contextOptions)
    }

    public static var contextOptions: [CIContextOption: Any] {
        [.workingColorSpace: rec709, .workingFormat: CIFormat.RGBAh.rawValue, .cacheIntermediates: false]
    }

    public func openStill(_ url: URL, preview: Bool = false) throws -> CIImage {
        if url.pathExtension.lowercased() == "arw" {
            guard let filter = CIRAWFilter(imageURL: url) else {
                throw LuttyError.message("macOS could not open this Sony RAW file.")
            }
            if preview {
                let size = filter.nativeSize
                let longEdge = max(size.width, size.height)
                if longEdge > 2400 { filter.scaleFactor = Float(2400 / longEdge) }
            }
            guard let image = filter.outputImage else {
                throw LuttyError.message("macOS could not develop this Sony RAW file.")
            }
            return image
        }
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            throw LuttyError.message("Could not decode \(url.lastPathComponent).")
        }
        return image
    }

    public func render(_ image: CIImage, with grade: Grade, at time: Double? = nil, includeText: Bool = true) -> CIImage {
        var result = normalize(image, with: grade)
        if grade.autoMode != .off, let adjustment = grade.autoAdjustment,
           grade.autoMode == .folderDefault || grade.autoMode == adjustment.mode {
            result = adjustment.apply(to: result)
        }
        result = adjustPicture(result, with: grade.picture)
        if let look = grade.look, grade.strength.isFinite, grade.strength > 0 {
            result = look.apply(to: result, strength: min(1, grade.strength))
        }
        result = applyStyleLayers(result, layers: grade.styleLayers) { key in
            grade.layerStyles[key] ?? StockLook.namedLayerStyles[key]
        }
        let crop = grade.cropBounds(in: result.extent)
        result = result.cropped(to: crop).transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
        return includeText ? compositeText(over: result, overlays: grade.textOverlays, at: time) : result
    }

    public func viewport(_ graded: CIImage, size: CGSize, zoom: Double, pan: CGSize,
                         background: CIColor = .black) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        let background = CIImage(color: background).cropped(to: bounds)
        guard let transform = Self.viewportTransform(for: graded.extent, in: size, zoom: zoom, pan: pan) else {
            return background
        }
        return graded.transformed(by: transform).composited(over: background).cropped(to: bounds)
    }

    public static func viewportTransform(for extent: CGRect, in size: CGSize, zoom: Double, pan: CGSize) -> CGAffineTransform? {
        guard extent.width > 0, extent.height > 0, size.width > 0, size.height > 0,
              zoom.isFinite, zoom > 0 else { return nil }
        let fit = min(size.width / extent.width, size.height / extent.height) * zoom
        let maximumX = max(0, (extent.width * fit - size.width) / 2)
        let maximumY = max(0, (extent.height * fit - size.height) / 2)
        let panX = min(maximumX, max(-maximumX, pan.width))
        let panY = min(maximumY, max(-maximumY, pan.height))
        let x = (size.width - extent.width * fit) / 2 + panX
        let y = (size.height - extent.height * fit) / 2 + panY
        return CGAffineTransform(a: fit, b: 0, c: 0, d: fit, tx: x, ty: y)
    }

    public func exportJPEG(_ image: CIImage, with grade: Grade, to url: URL) throws {
        let result = render(image, with: grade)
        try context.writeJPEGRepresentation(of: result, to: url, colorSpace: Self.sRGB)
    }

    public static func isVideo(_ url: URL) -> Bool {
        MediaFormats.isVideo(url)
    }

    public static func isStill(_ url: URL) -> Bool {
        MediaFormats.isStill(url)
    }
}

private extension StockLook {
    static let namedLayerStyles = Dictionary(uniqueKeysWithValues: allCases.map { ($0.rawValue, Cube(stock: $0)) })
}
