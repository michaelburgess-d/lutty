import AVFoundation
import Combine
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
    /// The track's orientation for a Core Image picture, whose y axis runs up. It isn't the track's
    /// `preferredTransform`, so never copy it onto a composition or output track.
    public let orientation: CGAffineTransform
    /// The natural size after orientation, with integral bounds. Export writes frames at this size.
    public let bounds: CGRect

    /// `orientation` is the track's `preferredTransform` as AVFoundation reports it, with y running down.
    /// This is the only place that converts it for Core Image: flip the picture, turn it, then flip it back.
    public init(naturalSize: CGSize, orientation: CGAffineTransform) {
        let bounds = CGRect(origin: .zero, size: naturalSize).applying(orientation).integral
        self.orientation = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: naturalSize.height)
            .concatenating(orientation)
            .concatenating(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.minY + bounds.maxY))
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
        return ProductionExport.resample(oriented, to: bounds.size)
            .transformed(by: CGAffineTransform(translationX: bounds.minX, y: bounds.minY))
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

    /// Reads the viewer surface preference, preferring the registry store once migrated or overridden.
    public static func preference(defaults: UserDefaults = .standard, store: SettingsStore? = nil) -> String? {
        let activeStore = store ?? (defaults === UserDefaults.standard ? SettingsStore.shared : nil)
        if let activeStore,
           activeStore.hasMigratedLegacyDefaults || activeStore.isOverridden("appearance.viewer.surface") {
            return activeStore.string(for: "appearance.viewer.surface")
        }
        return defaults.string(forKey: preferenceKey)
    }

    @MainActor
    package static func settingsChanges(
        defaults: UserDefaults = .standard, center: NotificationCenter = .default
    ) -> AnyPublisher<Void, Never> {
        let viewerSettings = {
            ViewingTransform.viewerSetting(defaults).rawValue + "|"
                + (ViewerSurface.preference(defaults: defaults) ?? "")
        }
        return center.publisher(for: UserDefaults.didChangeNotification)
            // Core ML registers defaults on its loading queue. Hop before the first main-actor closure.
            .receive(on: DispatchQueue.main)
            .map { _ in viewerSettings() }
            .prepend(viewerSettings())
            .removeDuplicates()
            .dropFirst()
            .map { _ in () }
            .eraseToAnyPublisher()
    }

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

    /// Whether a video needs an EDR-capable surface for this selected input.
    /// Individual frames still decide whether to restore their highlights.
    public static func isHighDynamicRange(sourceIsTaggedHDR: Bool, input: InputProfile) -> Bool {
        !input.isLog && (input.hdrTransferOverride != nil || sourceIsTaggedHDR)
    }

    /// True for tracks with an HLG or PQ transfer tag.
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

/// What the viewer hands its drawable: the picture, the colour space Core Image renders it into, and
/// whether the destination clamps or dithers. `ViewerSurface.output` builds it from the graded
/// working image, so the app and the parity tests share one recipe.
public struct ViewerOutput {
    public let image: CIImage
    /// `CIRenderDestination.colorSpace`.
    public let colorSpace: CGColorSpace
    public let isClamped: Bool
    public let isDithered: Bool
    /// True when the image holds extended linear light for an EDR layer.
    public let isHighDynamicRange: Bool
}

public extension ViewerSurface {
    /// `UserDefaults` key for the SDR viewing transform: `standard` (default) or `bt1886`.
    static let viewingTransformKey = "LuttyViewingTransform"

    /// The `CAMetalLayer` colour space. An EDR layer is extended linear sRGB (Rec.709 primaries), so
    /// HDR frames are written as linear light with 1.0 at SDR / reference white.
    var layerColorSpace: CGColorSpace {
        extendedDynamicRange ? Self.extendedLinearSRGB : colorSpace
    }

    /// True when the frame should be shown as HDR light: an HLG or PQ source on an EDR surface, unless
    /// the export preview shows an SDR delivery (or a still), which must look like the SDR file.
    func showsHighDynamicRange(sourceIsHDR: Bool, exportPlan: ProductionExport.Plan?) -> Bool {
        guard extendedDynamicRange, sourceIsHDR else { return false }
        guard let exportPlan else { return true }
        return MediaFormats.StillFormat(rawValue: exportPlan.codec) == nil && exportPlan.dynamicRange == .hlg
    }

    /// Prepares the graded working image (`ViewerRenderFrame.image`) for this surface.
    ///
    /// - HDR (`showsHighDynamicRange`): the working image becomes linear Rec.709 light with highlights
    ///   restored by the inverse shoulder, exactly the light an HLG export of the same frame encodes
    ///   (`HDRTransform.hlgSignal` uses the same expansion). Light above `headroom`, the screen's current
    ///   `maximumExtendedDynamicRangeColorComponentValue`, is scaled down along its hue line so the
    ///   panel does not clip channels separately. Core Image renders it with the working colour space
    ///   as destination, so the values reach the extended-linear layer without further matching.
    /// - SDR: `viewing` is applied (BT.1886 or the QuickTime-like standard) and Core Image matches the
    ///   working image to the layer's colour space with clamping, as before.
    func output(_ display: CIImage, sourceIsHDR: Bool, exportPlan: ProductionExport.Plan?,
                headroom: CGFloat, viewing: ViewingTransform) -> ViewerOutput {
        if showsHighDynamicRange(sourceIsHDR: sourceIsHDR, exportPlan: exportPlan) {
            let light = HDRTransform.extendedLinear(display, sourceIsHDR: true)
            return ViewerOutput(image: ViewerHeadroom.clamp(light, to: headroom), colorSpace: GradeEngine.rec709,
                                isClamped: false, isDithered: false, isHighDynamicRange: true)
        }
        return ViewerOutput(image: ViewingTransform.forViewer(viewing, exportPlan: exportPlan).apply(to: display),
                            colorSpace: layerColorSpace, isClamped: true, isDithered: isDithered,
                            isHighDynamicRange: false)
    }

    /// Converts a single working-space picture into the common colour space for a composite
    /// whose destination uses `compositeOutput` (`compositeIsHDR == true` when either half shows HDR on an EDR layer).
    ///
    /// - When `extendedDynamicRange && compositeIsHDR` is false, returns the viewing-transformed working image (Core Image matches to the layer).
    /// - When `extendedDynamicRange && compositeIsHDR` is true, returns extended linear Rec.709 light (1.0 = SDR white) so both an HDR half
    ///   (inverse shoulder + headroom clamp) and an SDR half (viewing transform + unpremultiplied [0, 1] clamp + `rec709 → extendedLinearSRGB`)
    ///   can be composited and rendered with `destination.colorSpace = GradeEngine.rec709, isClamped = false`.
    func preparedForComposite(_ working: CIImage, sourceIsHDR: Bool, headroom: CGFloat,
                              viewing: ViewingTransform, exportPlan: ProductionExport.Plan? = nil,
                              compositeIsHDR: Bool) -> CIImage {
        let useEDR = extendedDynamicRange && compositeIsHDR
        if useEDR {
            if showsHighDynamicRange(sourceIsHDR: sourceIsHDR, exportPlan: exportPlan) {
                let light = HDRTransform.extendedLinear(working, sourceIsHDR: true)
                return ViewerHeadroom.clamp(light, to: headroom)
            }
            let viewed = ViewingTransform.forViewer(viewing, exportPlan: exportPlan).apply(to: working)
            // `CIColorClamp` natively unpremultiplies before clamping to [0, 1] and re-premultiplies,
            // so translucent over-range pixels clamp cleanly in unpremultiplied space without an explicit
            // `unpremultiplyingAlpha()`/`premultiplyingAlpha()` wrapper (which would double-divide alpha).
            let clamped = viewed.applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1),
            ])
            return clamped.matchedFromWorkingSpace(to: Self.extendedLinearSRGB) ?? clamped
        }
        return ViewingTransform.forViewer(viewing, exportPlan: exportPlan).apply(to: working)
    }

    /// Wraps an already-prepared composite image (built from `preparedForComposite` halves) into a `ViewerOutput`.
    func compositeOutput(_ composite: CIImage, compositeIsHDR: Bool) -> ViewerOutput {
        let useEDR = extendedDynamicRange && compositeIsHDR
        if useEDR {
            return ViewerOutput(image: composite, colorSpace: GradeEngine.rec709,
                                isClamped: false, isDithered: false, isHighDynamicRange: true)
        }
        return ViewerOutput(image: composite, colorSpace: layerColorSpace,
                            isClamped: true, isDithered: isDithered, isHighDynamicRange: false)
    }

    /// EDR headroom quantized for render keys, so small brightness changes do not re-render every frame.
    static func quantizedHeadroom(_ headroom: CGFloat) -> CGFloat {
        guard headroom.isFinite, headroom > 1 else { return 1 }
        return (headroom * 20).rounded(.down) / 20
    }

    private static let extendedLinearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) ?? GradeEngine.rec709
}

public extension ViewingTransform {
    /// The transform the viewer applies to SDR frames. A still export preview shows the plan's transform,
    /// because the still bakes it into its pixels. Video files carry plain Rec.709, so their preview and
    /// the normal viewer use the viewer setting (how a BT.1886 reference monitor would show the file).
    static func forViewer(_ setting: ViewingTransform, exportPlan: ProductionExport.Plan?) -> ViewingTransform {
        guard let exportPlan, MediaFormats.StillFormat(rawValue: exportPlan.codec) != nil else { return setting }
        return exportPlan.viewingTransform
    }

    /// Reads the viewer setting (`ViewerSurface.viewingTransformKey`), preferring the registry store once
    /// migrated or overridden; unknown values mean standard.
    static func viewerSetting(_ defaults: UserDefaults = .standard, store: SettingsStore? = nil) -> ViewingTransform {
        let activeStore = store ?? (defaults === UserDefaults.standard ? SettingsStore.shared : nil)
        if let activeStore,
           activeStore.hasMigratedLegacyDefaults || activeStore.isOverridden("appearance.viewer.sdrViewingTransform") {
            return activeStore.string(for: "appearance.viewer.sdrViewingTransform")
                .flatMap { ViewingTransform(rawValue: $0.lowercased()) }
                ?? .standard
        }
        return defaults.string(forKey: ViewerSurface.viewingTransformKey).flatMap { ViewingTransform(rawValue: $0.lowercased()) }
            ?? .standard
    }
}

/// Limits extended linear light to the display's EDR headroom without per-channel clipping.
public enum ViewerHeadroom {
    public static func clamp(_ light: CIImage, to headroom: CGFloat) -> CIImage {
        let limit = headroom.isFinite ? max(1, headroom) : 1
        return kernel.apply(extent: light.extent, arguments: [light, NSNumber(value: Double(limit))]) ?? light
    }

    /// CPU reference: colours whose largest channel exceeds `headroom` are scaled down to it.
    static func clamp(_ rgb: SIMD3<Float>, to headroom: Float) -> SIMD3<Float> {
        let limit = headroom.isFinite ? max(1, headroom) : 1
        let peak = rgb.max()
        return peak > limit ? rgb * (limit / peak) : rgb
    }

    private static let kernel = CIColorKernel(source: """
        kernel vec4 clampHeadroom(__sample pixel, float limit) {
            vec4 p = unpremultiply(pixel);
            float peak = max(p.r, max(p.g, p.b));
            if (peak > limit) { p.rgb *= limit / peak; }
            return premultiply(p);
        }
        """)!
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
              // Only the scale matters here, and the anchor never changes it.
              let fit = PictureFit(extent: canvas, in: viewport, zoom: zoom, pan: pan, anchor: .center) else {
            return false
        }
        // The drawable shows more than one device pixel per preview pixel.
        return fit.scale > 1.001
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
    public let sourceScale: CGFloat
    public var showFullCanvas: Bool
    /// Where a picture shorter than `bounds` sits: the workspace's `PreviewLayout.pictureAnchor` in the viewer.
    /// The default keeps the bottom placement that Multi cells and older callers render with.
    public let pictureAnchor: PictureAnchor
    /// Owning timeline `Section.id` for per-shot grading, or nil when clip-level / gap.
    public let pictureOwner: UUID?
    /// Display backing scale (drawable pixels per point), used to size the export preview outline and
    /// transparency checkerboard consistently across 1× and Retina displays.
    public let backingScale: CGFloat
    /// Preview-only mask overlay; never forwarded to export preview.
    public let maskOverlay: StyleMaskOverlay?
    /// Exact decoded source presentation timestamp for stabilisation and source-timed warps.
    public let sourceTime: CMTime?
    /// Preview-only depth overlay; never forwarded to export preview.
    public let depthOverlay: DepthOverlay?
    /// True during continuous depth slider drags or timeline scrubbing for fast interactive bokeh preview.
    public let interactiveDepth: Bool
    /// True when `source` came through the HLG/PQ HDR input transform (`HDRTransform.working`).
    public let sourceIsHDR: Bool
    /// True when temporal video denoising already processed `source` so spatial denoise is skipped.
    public let skipSpatialNoiseReduction: Bool

    public init(source: CIImage?, grade: Grade, time: Double?, bounds: CGRect, zoom: Double, pan: CGSize,
                usesLanczos: Bool, exportPlan: ProductionExport.Plan?, showFullCanvas: Bool = false,
                sourceScale: CGFloat = 1, pictureAnchor: PictureAnchor = .bottom,
                pictureOwner: UUID? = nil, backingScale: CGFloat = 1, maskOverlay: StyleMaskOverlay? = nil,
                sourceTime: CMTime? = nil, depthOverlay: DepthOverlay? = nil,
                interactiveDepth: Bool = false, sourceIsHDR: Bool = false,
                skipSpatialNoiseReduction: Bool = false) {
        self.source = source
        self.sourceScale = sourceScale
        self.grade = grade
        self.time = time
        self.bounds = bounds
        self.zoom = zoom
        self.pan = pan
        self.usesLanczos = usesLanczos
        self.exportPlan = exportPlan
        self.showFullCanvas = showFullCanvas
        self.pictureAnchor = pictureAnchor
        self.pictureOwner = pictureOwner
        self.backingScale = Self.sanitizedBackingScale(backingScale)
        self.maskOverlay = maskOverlay
        self.sourceTime = sourceTime
        self.depthOverlay = depthOverlay
        self.interactiveDepth = interactiveDepth
        self.sourceIsHDR = sourceIsHDR
        self.skipSpatialNoiseReduction = skipSpatialNoiseReduction
    }

    private static func sanitizedBackingScale(_ backingScale: CGFloat) -> CGFloat {
        backingScale.isFinite && backingScale > 0 ? backingScale : 1
    }

    static func exportOutlinePixels(backingScale: CGFloat) -> CGFloat {
        max(1, (2 * sanitizedBackingScale(backingScale)).rounded())
    }

    static func checkerboardPitchPixels(backingScale: CGFloat) -> CGFloat {
        max(1, (12 * sanitizedBackingScale(backingScale)).rounded())
    }

    /// The Export frame in `bounds` (y up): the delivery's aspect at its largest, placed by `pictureAnchor`. The
    /// export preview is rendered at this size and its outline drawn around it. Nil without an export plan.
    public var exportFrame: CGRect? {
        exportPlan.flatMap { PictureFit.deliveryFrame(width: $0.width, height: $0.height, in: bounds.size,
                                                      anchor: pictureAnchor) }
    }

    public func image(using engine: GradeEngine) -> CIImage {
        guard let source else { return CIImage(color: .black).cropped(to: bounds) }
        guard let exportPlan else {
            let graded = engine.render(source, with: grade, at: time, showFullCanvas: showFullCanvas,
                                       sourceScale: sourceScale, pictureOwner: pictureOwner,
                                       maskOverlay: maskOverlay, sourceTime: sourceTime,
                                       depthOverlay: depthOverlay, interactiveDepth: interactiveDepth,
                                       sourceIsHDR: sourceIsHDR,
                                       skipSpatialNoiseReduction: skipSpatialNoiseReduction)
            guard usesLanczos,
                  let fit = PictureFit(extent: graded.extent, in: bounds.size, zoom: zoom, pan: pan,
                                       anchor: pictureAnchor),
                  fit.scaleX < 1 || fit.scaleY < 1 else {
                return engine.viewport(graded, size: bounds.size, zoom: zoom, pan: pan, anchor: pictureAnchor)
            }
            let rasterBounds = CGRect(origin: .zero, size: fit.viewSize)
            let positioned = Self.placeDownscaled(graded, fit: fit)
            return positioned.composited(over: CIImage(color: .black).cropped(to: rasterBounds)).cropped(to: rasterBounds)
        }
        guard let frame = exportFrame else { return CIImage(color: .black).cropped(to: bounds) }
        let workspaceFill = CIImage(color: CIColor(red: 0.11, green: 0.11, blue: 0.12)).cropped(to: bounds)
        let outlineWidth = Self.exportOutlinePixels(backingScale: backingScale)
        let outline = CIImage(color: CIColor(red: 0.46, green: 0.46, blue: 0.48))
            .cropped(to: frame.insetBy(dx: -outlineWidth, dy: -outlineWidth).intersection(bounds))
        let preview = ProductionExport.renderPreview(source, plan: exportPlan, grade: grade,
                                                     engine: engine, time: time, size: frame.size,
                                                     sourceScale: sourceScale, pictureOwner: pictureOwner,
                                                     sourceTime: sourceTime, sourceIsHDR: sourceIsHDR,
                                                     skipSpatialNoiseReduction: skipSpatialNoiseReduction)
        var backing = outline.composited(over: workspaceFill)
        if exportPlan.preservesAlpha,
           let pattern = Self.transparencyPattern(origin: frame.origin, backingScale: backingScale) {
            backing = pattern.cropped(to: frame).composited(over: backing)
        }
        return preview.transformed(by: CGAffineTransform(translationX: frame.minX, y: frame.minY))
            .composited(over: backing)
            .cropped(to: bounds)
    }

    /// Downscales `image` with Lanczos and places its zero-origin output at `fit.frame.origin`.
    static func placeDownscaled(_ image: CIImage, fit: PictureFit) -> CIImage {
        let scaled = PreviewMedia.downscale(image, scaleX: fit.scaleX, scaleY: fit.scaleY,
                                            targetSize: fit.frame.size)
        return scaled.transformed(by: CGAffineTransform(translationX: fit.frame.minX, y: fit.frame.minY))
    }

    private static func transparencyPattern(origin: CGPoint, backingScale: CGFloat) -> CIImage? {
        CIFilter(name: "CICheckerboardGenerator", parameters: [
            "inputCenter": CIVector(x: origin.x, y: origin.y),
            "inputColor0": CIColor(red: 0.19, green: 0.19, blue: 0.20),
            "inputColor1": CIColor(red: 0.27, green: 0.27, blue: 0.29),
            "inputWidth": checkerboardPitchPixels(backingScale: backingScale),
        ])?.outputImage
    }
}
