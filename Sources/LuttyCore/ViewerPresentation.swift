import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation

/// Places a decoded video picture the way export does: crop to the clean aperture, apply the
/// track orientation, then scale to the track's natural size. The viewer and `VideoExportSource`
/// both use this, so a clip with an encoded size, clean aperture or pixel aspect that differs from
/// its natural size shows the same picture in the viewer as in the exported file.
public struct VideoFrameGeometry: Sendable, Equatable {
    public let orientation: CGAffineTransform
    /// The natural size after orientation, with integral bounds. Export writes frames at this size.
    public let bounds: CGRect

    public init(naturalSize: CGSize, orientation: CGAffineTransform) {
        self.init(orientation: orientation,
                  bounds: CGRect(origin: .zero, size: naturalSize).applying(orientation).integral)
    }

    public init(orientation: CGAffineTransform, bounds: CGRect) {
        self.orientation = orientation
        self.bounds = bounds
    }

    /// `unrotated` is the decoded buffer before orientation, and `cleanRect` is the buffer's clean
    /// aperture in the same coordinates (`CVImageBufferGetCleanRect`).
    public func present(_ unrotated: CIImage, cleanRect: CGRect) -> CIImage {
        let aperture = cleanRect.intersection(unrotated.extent)
        let oriented = (aperture.isEmpty ? unrotated : unrotated.cropped(to: aperture)).transformed(by: orientation)
        let input = oriented.extent
        guard input != bounds, input.width > 0, input.height > 0, bounds.width > 0, bounds.height > 0 else {
            return oriented
        }
        let scaleX = bounds.width / input.width
        let scaleY = bounds.height / input.height
        return oriented.transformed(by: CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
                                                          tx: bounds.minX - input.minX * scaleX,
                                                          ty: bounds.minY - input.minY * scaleY)).cropped(to: bounds)
    }

    public func present(_ pixels: CVPixelBuffer, using engine: GradeEngine, input: InputProfile) -> CIImage {
        present(engine.videoFrame(pixels, orientation: .identity, input: input),
                cleanRect: CVImageBufferGetCleanRect(pixels))
    }
}

/// The viewer's drawable format. Every Mac GPU with Metal family 2 can present half-float
/// surfaces, so the preview keeps 10-bit and log gradients without banding. Extended dynamic
/// range is requested only for HLG or PQ sources on a display that can show headroom, because
/// EDR changes how macOS drives the panel. Older GPUs, or the `LuttyViewerSurface` default set to
/// `8bit`, fall back to the dithered 8-bit surface the viewer used before.
public struct ViewerSurface: Sendable, Equatable {
    public enum Depth: String, Sendable, Equatable {
        /// `rgba16Float` with extended sRGB.
        case float16
        /// `bgr10a2Unorm` with sRGB.
        case tenBit
        /// `bgra8Unorm` with sRGB, dithered.
        case eightBit
    }

    /// `UserDefaults` key: `auto` (default), `sdr`, `10bit` or `8bit`.
    public static let preferenceKey = "LuttyViewerSurface"
    public static let legacy = ViewerSurface(depth: .eightBit, extendedDynamicRange: false)

    public let depth: Depth
    public let extendedDynamicRange: Bool

    public init(depth: Depth, extendedDynamicRange: Bool) {
        self.depth = depth
        self.extendedDynamicRange = depth == .float16 && extendedDynamicRange
    }

    public var colorSpace: CGColorSpace {
        depth == .float16 ? Self.extendedSRGB : GradeEngine.sRGB
    }

    /// Values above 1 reach the panel only when EDR is on.
    public var isClamped: Bool { !extendedDynamicRange }
    public var isDithered: Bool { depth == .eightBit }

    public static func choose(gpuSupportsFloatSurface: Bool, potentialHeadroom: CGFloat,
                              sourceIsHighDynamicRange: Bool, preference: String?) -> ViewerSurface {
        switch preference?.lowercased() {
        case "8bit": return .legacy
        case "10bit": return ViewerSurface(depth: .tenBit, extendedDynamicRange: false)
        default: break
        }
        guard gpuSupportsFloatSurface else { return .legacy }
        let allowsEDR = preference?.lowercased() != "sdr"
        return ViewerSurface(depth: .float16,
                             extendedDynamicRange: allowsEDR && sourceIsHighDynamicRange &&
                                potentialHeadroom.isFinite && potentialHeadroom > 1)
    }

    /// True for HLG and PQ tracks.
    public static func isHighDynamicRange(_ descriptions: [CMFormatDescription]) -> Bool {
        descriptions.contains { description in
            guard let transfer = CMFormatDescriptionGetExtension(
                description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String else { return false }
            return transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) ||
                transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        }
    }

    private static let extendedSRGB = CGColorSpace(name: CGColorSpace.extendedSRGB) ?? GradeEngine.sRGB
}

/// Decides when the viewer should stop magnifying a reduced still preview and render the visible
/// region from the full-resolution source instead.
public enum ViewerResolution {
    /// `canvas` is the visible picture in preview pixels (the crop). `previewIsReduced` is true when
    /// the preview has fewer pixels than the source. Core Image renders only the region that reaches
    /// the drawable, so a full-resolution source costs the visible area, not the whole file.
    public static func needsFullResolution(canvas: CGRect, previewIsReduced: Bool, viewport: CGSize,
                                           zoom: Double, pan: CGSize) -> Bool {
        guard previewIsReduced,
              let transform = GradeEngine.viewportTransform(for: canvas, in: viewport, zoom: zoom, pan: pan) else {
            return false
        }
        // The drawable shows more than one device pixel per preview pixel.
        return transform.a > 1.001
    }
}

/// How the app plays a requested speed. AVPlayer handles forward play up to 3× everywhere, and
/// faster or reverse rates when the item reports support. Reverse play on an item without that
/// support decodes backwards through `ReverseFrameBuffer`; fast forward without support keeps
/// the timed-seek loop.
public enum PlaybackTransport: Sendable, Equatable {
    case native(Float)
    case bufferedReverse(Double)
    case seekLoop(Double)

    public struct Capabilities: Sendable, Equatable {
        public var fastForward: Bool
        public var reverse: Bool
        public var slowReverse: Bool
        public var fastReverse: Bool

        public init(fastForward: Bool, reverse: Bool, slowReverse: Bool, fastReverse: Bool) {
            self.fastForward = fastForward
            self.reverse = reverse
            self.slowReverse = slowReverse
            self.fastReverse = fastReverse
        }

        @MainActor
        public init(_ item: AVPlayerItem) {
            self.init(fastForward: item.canPlayFastForward, reverse: item.canPlayReverse,
                      slowReverse: item.canPlaySlowReverse, fastReverse: item.canPlayFastReverse)
        }

        public static let none = Capabilities(fastForward: false, reverse: false, slowReverse: false, fastReverse: false)
    }

    public static func choose(rate: Double, capabilities: Capabilities) -> PlaybackTransport {
        guard rate.isFinite, rate != 0 else { return .seekLoop(0) }
        if rate > 0 {
            if rate <= 3 { return .native(Float(rate)) }
            return capabilities.fastForward ? .native(Float(rate)) : .seekLoop(rate)
        }
        let supported = if rate == -1 {
            capabilities.reverse
        } else if rate > -1 {
            capabilities.slowReverse
        } else {
            capabilities.fastReverse
        }
        return supported ? .native(Float(rate)) : .bufferedReverse(rate)
    }
}

/// One viewer frame: the grade, viewport and optional export preview. The app's Metal viewer
/// renders this, and the parity tests render it beside `ProductionExport.render`.
public struct ViewerRenderFrame: Sendable {
    public let source: CIImage?
    public let grade: Grade
    public let time: Double?
    public let bounds: CGRect
    public let zoom: Double
    public let pan: CGSize
    public let usesLanczos: Bool
    public let exportPlan: ProductionExport.Plan?
    public var showFullCanvas: Bool

    public init(source: CIImage?, grade: Grade, time: Double?, bounds: CGRect, zoom: Double, pan: CGSize,
                usesLanczos: Bool, exportPlan: ProductionExport.Plan?, showFullCanvas: Bool = false) {
        self.source = source
        self.grade = grade
        self.time = time
        self.bounds = bounds
        self.zoom = zoom
        self.pan = pan
        self.usesLanczos = usesLanczos
        self.exportPlan = exportPlan
        self.showFullCanvas = showFullCanvas
    }

    public func image(using engine: GradeEngine) -> CIImage {
        guard let source else { return CIImage(color: .black).cropped(to: bounds) }
        guard let exportPlan else {
            let graded = engine.render(source, with: grade, at: time, showFullCanvas: showFullCanvas)
            guard usesLanczos,
                  let transform = GradeEngine.viewportTransform(for: graded.extent, in: bounds.size,
                                                                zoom: zoom, pan: pan),
                  transform.a < 1 else {
                return engine.viewport(graded, size: bounds.size, zoom: zoom, pan: pan)
            }
            let scaled = PreviewMedia.downscale(graded, scaleX: transform.a, scaleY: transform.d)
            let positioned = scaled.transformed(by: CGAffineTransform(translationX: transform.tx, y: transform.ty))
            return positioned.composited(over: CIImage(color: .black).cropped(to: bounds)).cropped(to: bounds)
        }
        let ratio = Double(exportPlan.width) / Double(exportPlan.height)
        let width = min(bounds.width, bounds.height * ratio)
        let height = width / ratio
        let frame = CGRect(x: (bounds.width - width) / 2, y: (bounds.height - height) / 2,
                           width: width, height: height)
        let workspaceFill = CIImage(color: CIColor(red: 0.11, green: 0.11, blue: 0.12)).cropped(to: bounds)
        let outline = CIImage(color: CIColor(red: 0.46, green: 0.46, blue: 0.48))
            .cropped(to: frame.insetBy(dx: -2, dy: -2).intersection(bounds))
        let preview = ProductionExport.renderPreview(source, plan: exportPlan, grade: grade,
                                                     engine: engine, time: time, size: frame.size)
        var backing = outline.composited(over: workspaceFill)
        if exportPlan.preservesAlpha, let pattern = Self.transparencyPattern {
            backing = pattern.cropped(to: frame).composited(over: backing)
        }
        return preview.transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            .composited(over: backing)
            .cropped(to: bounds)
    }

    private static let transparencyPattern = CIFilter(name: "CICheckerboardGenerator", parameters: [
        "inputColor0": CIColor(red: 0.19, green: 0.19, blue: 0.20),
        "inputColor1": CIColor(red: 0.27, green: 0.27, blue: 0.29),
        "inputWidth": 12
    ])?.outputImage
}
