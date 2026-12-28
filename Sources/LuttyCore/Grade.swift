import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import LuttyFoundation
import ImageIO

public enum InputProfile: String, CaseIterable, Codable, Identifiable, Sendable {
    case display
    /// Force the BT.2100 HLG transfer for video, regardless of its transfer tag.
    case hlg
    /// Force the BT.2100 PQ transfer for video, regardless of its transfer tag.
    case pq
    case slog3Cine
    case slog3Gamut3
    /// Apple Log (iPhone 15 Pro and later) in BT.2020 primaries.
    case appleLog
    /// A Sony RAW still developed to linear scene light by Core Image and rendered by Lutty's scene curve,
    /// like camera log. `display` keeps Core Image's own RAW rendering.
    case cameraRaw

    /// The profiles a video can use.
    public static let videoProfiles: [InputProfile] = allCases.filter { $0 != .cameraRaw }
    /// The profiles a Sony RAW still can use.
    public static let rawStillProfiles: [InputProfile] = [.display, .cameraRaw]

    public var id: Self { self }
    /// Camera log video: S-Log3, or Apple Log re-encoded as S-Log3 for the scene kernel.
    public var isLog: Bool {
        switch self {
        case .slog3Cine, .slog3Gamut3, .appleLog: true
        case .display, .hlg, .pq, .cameraRaw: false
        }
    }

    /// Input profiles that can only be applied to video.
    public var requiresVideo: Bool { isLog || hdrTransferOverride != nil }

    /// Scene light that Lutty's rendering develops: camera log or a linearly developed RAW.
    public var isSceneReferred: Bool { isLog || self == .cameraRaw }
    public var title: String {
        switch self {
        case .display: "Display"
        case .hlg: "HLG / Rec.2020"
        case .pq: "PQ / Rec.2020"
        case .slog3Cine: "S-Log3 / S-Gamut3.Cine"
        case .slog3Gamut3: "S-Log3 / S-Gamut3"
        case .appleLog: "Apple Log / Rec.2020"
        case .cameraRaw: "Camera RAW (Scene)"
        }
    }

    /// The nearest profile this source supports: HDR and log profiles need video and the RAW scene profile
    /// needs a Sony RAW still. Anything else falls back to Display.
    public func supported(for source: URL) -> InputProfile {
        if GradeEngine.isVideo(source) { return self == .cameraRaw ? .display : self }
        return self == .cameraRaw && source.pathExtension.lowercased() == "arw" ? .cameraRaw : .display
    }
}

/// The base contrast of Lutty's built-in log rendering. A technical input LUT
/// supplies its own rendering and ignores this choice.
public enum LogRendering: String, CaseIterable, Codable, Identifiable, Sendable {
    case neutral
    case standard
    case punchy

    public var id: Self { self }
    public var title: String {
        switch self {
        case .neutral: "Neutral"
        case .standard: "Standard"
        case .punchy: "Punchy"
        }
    }

    public var detail: String {
        switch self {
        case .neutral: "Scene contrast with a soft highlight shoulder."
        case .standard: "Camera-like contrast and colour."
        case .punchy: "Deeper shadows and richer colour."
        }
    }

    /// Slope of the tone curve at middle gray, in stops out per stop in.
    var contrast: Double {
        switch self {
        case .neutral: 1
        case .standard: 1.3
        case .punchy: 1.5
        }
    }

    /// Display-linear saturation applied after the per-channel curve.
    var saturation: Double {
        switch self {
        case .neutral: 1
        case .standard: 1
        case .punchy: 1.08
        }
    }
}

public enum FrameCrop: String, CaseIterable, Identifiable, Sendable {
    case original = "Original"
    case square = "1:1"
    case portrait = "4:5"
    case landscape5x4 = "5:4"
    case classicPortrait = "3:4"
    case photoPortrait = "2:3"
    case portrait5x7 = "5:7"
    case vertical = "9:16"
    case classic = "4:3"
    case photo = "3:2"
    case wide = "16:9"
    case panorama = "2:1"
    case cinema = "2.39:1"
    case custom = "Custom"

    public static let customRatioRange = 0.2...5.0

    public var id: Self { self }

    public var ratio: Double? {
        switch self {
        case .original, .custom: nil
        case .square: 1
        case .portrait: 4.0 / 5
        case .landscape5x4: 5.0 / 4
        case .classicPortrait: 3.0 / 4
        case .photoPortrait: 2.0 / 3
        case .portrait5x7: 5.0 / 7
        case .vertical: 9.0 / 16
        case .classic: 4.0 / 3
        case .photo: 3.0 / 2
        case .wide: 16.0 / 9
        case .panorama: 2
        case .cinema: 2.39
        }
    }

    public static func parseRatio(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let width = Double(parts[0].trimmingCharacters(in: .whitespaces)),
              let height = Double(parts[1].trimmingCharacters(in: .whitespaces)),
              width.isFinite, height.isFinite, width > 0, height > 0 else { return nil }
        let ratio = width / height
        guard ratio.isFinite, customRatioRange.contains(ratio) else { return nil }
        return ratio
    }

    /// A custom ratio a saved edit or other outside record carries, when it is one the crop controls accept.
    public static func validCustomRatio(_ ratio: Double?) -> Double? {
        guard let ratio, ratio.isFinite, customRatioRange.contains(ratio) else { return nil }
        return ratio
    }

    /// Total over every Double: a ratio outside the custom range still formats, without trapping.
    public static func formatRatio(_ ratio: Double) -> String {
        guard ratio.isFinite, ratio > 0 else { return "1:1" }
        // Prefer small integer ratios when exact within tolerance. The numerator bound keeps `Int` in range.
        for denominator in 1...16 {
            let numerator = (ratio * Double(denominator)).rounded()
            if numerator >= 1, numerator <= 100_000, abs(numerator / Double(denominator) - ratio) < 0.002 {
                return "\(Int(numerator)):\(denominator)"
            }
        }
        return String(format: "%.2f:1", locale: Locale(identifier: "en_US_POSIX"), ratio)
    }

    public func rectangle(in bounds: CGRect, customRatio: Double? = nil) -> CGRect {
        let aspect = self == .custom ? customRatio : ratio
        guard let aspect, aspect.isFinite, aspect > 0 else { return bounds }
        var width = floor(min(bounds.width, bounds.height * aspect))
        var height = floor(min(bounds.height, bounds.width / aspect))
        // A source at least one pixel wide and high keeps a nonempty crop. When the aspect needs less than a
        // pixel in one dimension, as for a one-pixel strip, that side keeps one pixel and the aspect is approximate.
        if bounds.width >= 1 { width = max(1, width) }
        if bounds.height >= 1 { height = max(1, height) }
        return CGRect(x: floor(bounds.midX - width / 2), y: floor(bounds.midY - height / 2),
                      width: width, height: height)
    }
}

public struct Grade: Sendable {
    public var input: InputProfile = .display
    public var rendering: LogRendering = .standard
    public var technicalLook: Cube? {
        didSet { unresolvedTechnicalStyle = nil }
    }
    /// Library reference retained while the technical style cannot be loaded.
    public var unresolvedTechnicalStyle: String?
    public var autoMode: AutoMode = .folderDefault
    public var autoAdjustment: AutoAdjustment?
    public var autoBias: AutoBias?
    /// Clip-level editable Shot Match layer applied after normalization/Auto and before Picture controls and looks.
    public var shotMatch: ShotMatchLayer?
    public var look: Cube? {
        didSet { unresolvedCreativeStyle = nil }
    }
    /// Library reference retained while the creative style cannot be loaded.
    public var unresolvedCreativeStyle: String?
    public var strength: Double = 1
    /// Files with the same id share their whole-frame look. Never enters render keys, caches or recipes.
    public var lookLink: UUID?
    public var crop: FrameCrop = .original
    public var cropRectangle: CGRect?
    public var customCropRatio: Double?
    public var cropVariants: [String: CGRect] = [:]
    public var geometry = PictureGeometry()
    public var stabilisation = StabilisationSettings()
    /// Runtime-only solved stabilisation warps; never persisted, not in undo history, never recorded by Automation.
    public var stabilisationSolution: StabilisationSolution? = nil
    /// Keyframed clip transform motion (Ken Burns, Punch-In, Follow Subject, Plan 111).
    public var clipMotion = ClipMotion()
    /// Time-ranged creative video effects spans (Plan 111).
    public var videoFX: [VideoFXSpan] = []
    public var picture = PictureAdjustments()
    public var retouch: [RetouchSpot] = [] {
        didSet {
            if retouch != oldValue { autoAdjustment = nil }
        }
    }
    /// Continuous retouch strokes, patches, and timed video retouch operations (Plan 14).
    public var retouchOperations: [RetouchOperation] = [] {
        didSet {
            if retouchOperations != oldValue { autoAdjustment = nil }
        }
    }
    public var styleLayers: [StyleLayerDecision] = []
    public var layerStyles: [String: Cube] = [:]
    /// Runtime-only smart-mask mattes; never persisted, not in undo history, never recorded by Automation.
    public var smartMattes = SmartMatteSet()
    /// Runtime-only 16-bit depth map (and optional stabilized video track); never persisted, not in undo history.
    public var depthMap: DepthMap? = nil
    public var textOverlays: [TextOverlay] = []
    /// Transient per-item context for resolving text overlay tokens during rendering. Never persisted in
    /// saved edits, recipes, history or Automation, and never stored on `Workspace.grade`.
    public var textTokenContext: TextTokenContext? = nil
    public var timeline = TimelineEdits()
    public var shotGrades = ShotGrades()
    public var audio = AudioEdits()
    public var pictureReplacements: [PictureReplacement] = []
    /// Runtime-only per-export or per-preview screen replacement decoders; never persisted or in undo history.
    public var pictureReplacementSession: PictureReplacementSession? = nil
    public var reelCover: ReelCover? = nil

    public var effectiveCropRatio: Double? {
        if crop == .custom {
            guard let customCropRatio, customCropRatio.isFinite,
                  FrameCrop.customRatioRange.contains(customCropRatio) else { return nil }
            return customCropRatio
        }
        return crop.ratio
    }

    public var cropVariantKey: String {
        if crop == .custom, let ratio = effectiveCropRatio { return FrameCrop.formatRatio(ratio) }
        return crop.rawValue
    }

    /// Look up the saved variant nearest a target pixel aspect ratio, within 2%.
    public func cropVariant(matchingAspect targetAspect: Double) -> CGRect? {
        guard targetAspect.isFinite, targetAspect > 0 else { return nil }
        var best: (error: Double, rect: CGRect)?
        // Sorted, so two close ratios resolve the same way on every run.
        for key in cropVariants.keys.sorted() {
            guard let rect = cropVariants[key], CropGeometry.isValid(rect),
                  let ratio = FrameCrop(rawValue: key)?.ratio ?? FrameCrop.parseRatio(key) else { continue }
            let error = abs(ratio - targetAspect) / max(ratio, targetAspect)
            if error <= 0.02, error < best?.error ?? .infinity { best = (error, rect) }
        }
        return best?.rect
    }

    /// The crop in canvas pixels. The canvas is the source frame after `geometry`, and equals it when there is none.
    public func cropBounds(in source: CGRect) -> CGRect {
        guard geometry.isIdentity else {
            let framing = framing(in: source)
            return framing.pixels(normalizedCrop(in: framing))
        }
        guard let cropRectangle, CropGeometry.isValid(cropRectangle) else {
            return crop.rectangle(in: source, customRatio: effectiveCropRatio)
        }
        return CropGeometry.pixels(cropRectangle, in: source)
    }

    /// The crop normalized to the canvas of a source of this size.
    public func normalizedCrop(for size: CGSize) -> CGRect {
        guard geometry.isIdentity else {
            guard size.width > 0, size.height > 0 else { return CropGeometry.full }
            return normalizedCrop(in: framing(in: CGRect(origin: .zero, size: size)))
        }
        if let cropRectangle, CropGeometry.isValid(cropRectangle) { return cropRectangle }
        guard size.width > 0, size.height > 0 else { return CropGeometry.full }
        let bounds = crop.rectangle(in: CGRect(origin: .zero, size: size), customRatio: effectiveCropRatio)
        return CGRect(x: bounds.minX / size.width, y: bounds.minY / size.height,
                      width: bounds.width / size.width, height: bounds.height / size.height)
    }

    var lookStrength: Double { strength.isFinite ? min(1, max(0, strength)) : 0 }

    /// Darktable scene exposure runs ahead of both the scene-light bloom and the display rendering.
    var sceneLookGain: Float? {
        guard rendersScene, lookStrength > 0, let gain = look?.sceneExposureGain,
              gain.isFinite, gain > 0 else { return nil }
        return pow(gain, Float(lookStrength))
    }

    /// Lutty's own rendering develops log sources that have no technical input LUT, and RAW scene light.
    public var rendersScene: Bool {
        input == .cameraRaw || (input.isLog && technicalLook?.canBeTechnical != true)
    }

    /// The scene level the rendering takes to display white before any gain.
    var sceneWhite: Float { input == .cameraRaw ? SceneRendering.rawWhite : SceneRendering.defaultWhite }

    /// True when this grade produces time-varying pixels across playback frames (motion keyframes,
    /// active video FX, animated text, time-ranged style layers, cut transitions, or depth focus racks).
    public var hasAnimatedGrade: Bool {
        !clipMotion.isNeutral
            || videoFX.contains(where: \.enabled)
            || textOverlays.hasAnimation
            || styleLayers.contains(where: { $0.enabled && $0.isTimeRanged })
            || timeline.hasTransitions || timeline.covers.contains(where: \.enabled)
            || !pictureReplacements.isEmpty
            || (picture.depth?.blur.keyframes.isEmpty == false)
    }

    /// Resolves the active per-frame stabilisation warp at `sourceTime` in `sourceExtent` coordinates.
    public func stabilisationWarp(
        atSourceTime sourceTime: CMTime?,
        sourceExtent: CGRect? = nil
    ) -> StabilisationFrameWarp {
        guard stabilisation.enabled,
              let solution = stabilisationSolution,
              let sourceTime,
              sourceTime.isNumeric else {
            return .identity
        }
        let warp = solution.warp(atSourceTime: sourceTime)
        if let sourceExtent, !warp.isIdentity {
            return warp.scaled(from: solution.sourceExtent, to: sourceExtent)
        }
        return warp
    }

    public init() {}
}

public struct GradeEngine: Sendable {
    /// Stable Rec.709 color space matching AVFoundation's CoreMedia709 viewing profile,
    /// avoiding CGColorSpace.itur_709's linked-SDK transfer shift.
    public static let rec709: CGColorSpace = {
        let attachments: [CFString: Any] = [
            kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
            kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
            kCVImageBufferYCbCrMatrixKey: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
        ]
        return CVImageBufferCreateColorSpaceFromAttachments(attachments as CFDictionary)!.takeRetainedValue()
    }()
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    package static let rawPreviewLongEdge: CGFloat = 2400
    public let context: CIContext

    public init(context: CIContext? = nil) {
        self.context = context ?? CIContext(options: Self.contextOptions)
    }

    public static var contextOptions: [CIContextOption: Any] {
        [.workingColorSpace: rec709, .workingFormat: CIFormat.RGBAh.rawValue, .cacheIntermediates: false]
    }

    /// `lensCorrection` applies the lens profile embedded in a RAW file. Core Image has it on by default.
    /// With the `cameraRaw` input a RAW develops to linear scene light, with no global or local tone curve and
    /// with Core Image's default extended range, so highlights above display white survive for the scene curve.
    public func openStill(_ url: URL, preview: Bool = false, lensCorrection: Bool = true,
                          input: InputProfile = .display) throws -> CIImage {
        try openStill(url, developingLongEdge: preview ? Self.rawPreviewLongEdge : nil,
                      lensCorrection: lensCorrection, input: input)
    }

    /// Develops a RAW with its long edge reduced to at most `developingLongEdge`, or at full resolution when nil.
    /// Other stills decode at their own size.
    func openStill(_ url: URL, developingLongEdge: CGFloat?, lensCorrection: Bool = true,
                   input: InputProfile = .display) throws -> CIImage {
        if url.pathExtension.lowercased() == "arw" {
            guard let filter = CIRAWFilter(imageURL: url.mediaFile) else {
                throw LuttyError.message("macOS could not open this Sony RAW file.")
            }
            if filter.isLensCorrectionSupported, filter.isLensCorrectionEnabled != lensCorrection {
                filter.isLensCorrectionEnabled = lensCorrection
            }
            if input == .cameraRaw {
                filter.boostAmount = 0
                filter.extendedDynamicRangeAmount = 1
                if filter.isLocalToneMapSupported { filter.localToneMapAmount = 0 }
            }
            if let limit = developingLongEdge, limit > 0 {
                let size = filter.nativeSize
                let longEdge = max(size.width, size.height)
                if longEdge > limit {
                    filter.scaleFactor = Float(limit / longEdge)
                }
            }
            guard let image = filter.outputImage else {
                throw LuttyError.message("macOS could not develop this Sony RAW file.")
            }
            return image
        }
        guard let image = CIImage(contentsOf: url.mediaFile, options: [.applyOrientationProperty: true]) else {
            throw LuttyError.message("Could not decode \(url.lastPathComponent).")
        }
        return image
    }

    /// Opens a still at full resolution for several renders. Core Image may otherwise decode the file again for each
    /// one, because it drops the pixels of a large picture after drawing it. Files that would hold too much memory,
    /// and RAW files, open as `openStill` opens them.
    package func openDecodedStill(_ url: URL, lensCorrection: Bool = true,
                                  input: InputProfile = .display) throws -> CIImage {
        let image = try openStill(url, developingLongEdge: nil, lensCorrection: lensCorrection, input: input)
        guard url.pathExtension.lowercased() != "arw" else { return image }
        let depth = (image.properties[kCGImagePropertyDepth as String] as? NSNumber)?.intValue ?? 8
        let megabytes = Double(image.extent.width * image.extent.height) * (depth > 8 ? 8 : 4) / 1_048_576
        let hasLittleMemory = ProcessInfo.processInfo.physicalMemory <= 8 << 30
        // The SDK gives `kCIImageCacheImmediately` no availability, so name it instead of linking a symbol that an
        // older system might not have. An unknown option is ignored.
        let cacheImmediately = CIImageOption(rawValue: "kCIImageCacheImmediately")
        guard megabytes <= (hasLittleMemory ? 128 : 256) else { return image }
        return CIImage(contentsOf: url.mediaFile, options: [.applyOrientationProperty: true, cacheImmediately: true]) ?? image
    }

    /// `sourceScale` is the size of `image` relative to the full-resolution source when a caller grades a reduced
    /// copy, so lens corrections judge detail in source pixels and the result matches the shrunk export.
    public func render(_ image: CIImage, with grade: Grade, at time: Double? = nil, includeText: Bool = true,
                       showFullCanvas: Bool = false, sourceScale: CGFloat = 1,
                       pictureOwner: UUID? = nil, maskOverlay: StyleMaskOverlay? = nil,
                       sourceTime: CMTime? = nil,
                       depthOverlay: DepthOverlay? = nil, interactiveDepth: Bool = false,
                       sourceIsHDR: Bool = false,
                       skipSpatialNoiseReduction: Bool = false,
                       clipDuration: Double? = nil) -> CIImage {
        let rendered = renderPicture(image, with: grade, at: time, showFullCanvas: showFullCanvas,
                                     sourceScale: sourceScale, pictureOwner: pictureOwner,
                                     maskOverlay: maskOverlay, sourceTime: sourceTime,
                                     depthOverlay: depthOverlay, interactiveDepth: interactiveDepth,
                                     sourceIsHDR: sourceIsHDR,
                                     skipSpatialNoiseReduction: skipSpatialNoiseReduction,
                                     clipDuration: clipDuration)
        var result = rendered.applyingGrain(at: time)
        if let lostDetail = maskOverlay?.lostDetail {
            // What was black before the edit isn't marked.
            let unedited = lostDetail.side == .dark
                ? renderPicture(image, with: grade.uneditedForExposure, at: time, showFullCanvas: showFullCanvas,
                                sourceScale: sourceScale, pictureOwner: pictureOwner, sourceTime: sourceTime,
                                clipDuration: clipDuration).picture
                : result
            result = markLostDetail(result, lostDetail, unedited: unedited)
        }
        guard includeText, !grade.textOverlays.isEmpty else { return result }
        if let frame = rendered.textFrame {
            guard !frame.isNull, !frame.isEmpty else { return result }
            // Lay the text out on a clear frame and composite it once, so a translucent picture inside the
            // frame is not composited over itself.
            let text = compositeText(over: CIImage(color: .clear).cropped(to: frame), overlays: grade.textOverlays,
                                     at: time, context: grade.textTokenContext, clipDuration: clipDuration)
            return text.composited(over: result)
        }
        return compositeText(over: result, overlays: grade.textOverlays, at: time,
                             context: grade.textTokenContext, clipDuration: clipDuration)
    }

    /// Renders a live cut-boundary transition between two source frames (`outgoing` and `incoming`), grading
    /// each side with its respective `pictureOwner` and `sourceTime`, blending in extended linear light via
    /// `TransitionCompositor`, applying film grain once post-transition, and compositing text overlays on top.
    /// Both sides come straight from the decoder, so `skipSpatialNoiseReduction` has no effect: temporal noise reduction
    /// only ever cleans the frame of an ordinary cut.
    public func renderTransition(
        outgoing: CIImage,
        incoming: CIImage,
        outgoingOwner: UUID?,
        incomingOwner: UUID?,
        outgoingSourceTime: CMTime?,
        incomingSourceTime: CMTime?,
        transition: TimelineTransition,
        progress: Double,
        with grade: Grade,
        at time: Double,
        includeText: Bool = true,
        showFullCanvas: Bool = false,
        sourceScale: CGFloat = 1,
        sourceIsHDR: Bool = false,
        skipSpatialNoiseReduction: Bool = false,
        clipDuration: Double? = nil
    ) -> CIImage {
        let renderedA = renderPicture(
            outgoing, with: grade, at: time, showFullCanvas: showFullCanvas,
            sourceScale: sourceScale, pictureOwner: outgoingOwner,
            sourceTime: outgoingSourceTime, sourceIsHDR: sourceIsHDR,
            skipSpatialNoiseReduction: false,
            clipDuration: clipDuration
        )
        let renderedB = renderPicture(
            incoming, with: grade, at: time, showFullCanvas: showFullCanvas,
            sourceScale: sourceScale, pictureOwner: incomingOwner,
            sourceTime: incomingSourceTime, sourceIsHDR: sourceIsHDR,
            skipSpatialNoiseReduction: false,
            clipDuration: clipDuration
        )
        let canvasExtent = renderedA.picture.extent
        var blended = TransitionCompositor.composite(
            outgoing: renderedA.picture,
            incoming: renderedB.picture,
            transition: transition,
            progress: progress,
            canvasExtent: canvasExtent
        )
        let grainAmount = progress < 0.5 ? renderedA.grain : (renderedB.grain ?? renderedA.grain)
        if let grainAmount {
            blended = StyleTexture.applyGrain(to: blended, amount: grainAmount, reference: canvasExtent, at: time)
        }
        guard includeText, !grade.textOverlays.isEmpty else { return blended }
        if let frame = renderedA.textFrame {
            guard !frame.isNull, !frame.isEmpty else { return blended }
            let text = compositeText(over: CIImage(color: .clear).cropped(to: frame), overlays: grade.textOverlays,
                                     at: time, context: grade.textTokenContext, clipDuration: clipDuration)
            return text.composited(over: blended)
        }
        return compositeText(over: blended, overlays: grade.textOverlays, at: time,
                             context: grade.textTokenContext, clipDuration: clipDuration)
    }

    private struct PreStyleStageResult {
        let image: CIImage
        let grade: Grade
        let framing: PictureFraming
        let resolvedDepthCI: CIImage?
        let maskGuide: CIImage
        let selectiveColourEntry: CIImage?
    }

    /// Produces a consistent tone-mapped / neutral `[0, 1]` Rec.709 RGB guide image shared by
    /// `sceneBloom`, `applyStyleLayers`, and `maskOverlay` so guided-filter `Fine Edges` snaps
    /// identically across bloom and style layers without raw Log/RAW clipping or slider-drag edge drift.
    package func maskGuideImage(_ sourceImage: CIImage, with grade: Grade) -> CIImage {
        if grade.rendersScene {
            var neutral = Grade()
            neutral.input = grade.input
            neutral.rendering = .neutral
            neutral.autoMode = .off
            return renderScene(sourceImage, with: neutral, auto: nil)
        }
        return normalize(sourceImage, with: grade)
    }

    /// Shared pre-style rendering stage (retouch, auto/shot-match/depth normalization, lens corrections,
    /// picture controls, and creative look) used by both `preStyleImage` and `renderPicture`.
    private func renderPreStyleStage(
        _ sourceImage: CIImage,
        with sourceGrade: Grade,
        at time: Double?,
        sourceTime: CMTime?,
        sourceScale: CGFloat,
        pictureOwner: UUID?,
        sourceIsHDR: Bool,
        includeDepthOverlay: Bool,
        interactiveDepth: Bool,
        resolveLayerStyle: ((String) -> Cube?)?,
        coverageMemo: StyleCoverageMemo? = nil,
        skipSpatialNoiseReduction: Bool = false,
        captureSelectiveColourEntry: Bool = false
    ) -> PreStyleStageResult {
        let image = retouched(sourceImage, spots: sourceGrade.retouch,
                              operations: sourceGrade.retouchOperations, at: time)
        var grade = sourceGrade
        var result: CIImage
        var auto: AutoAdjustment?
        if grade.autoMode != .off, let adjustment = grade.autoAdjustment,
           grade.autoMode == .folderDefault || grade.autoMode == adjustment.mode {
            auto = adjustment
            if adjustment.mode != .off, let bias = grade.autoBias {
                grade.picture = bias.applying(to: grade.picture)
            }
        }
        if let pictureOwner, let delta = grade.shotGrades.pictureDelta(for: pictureOwner) {
            grade.picture = delta.applying(to: grade.picture)
        }
        let activeShotMatch = grade.effectiveShotMatch(for: pictureOwner)
        var picture = grade.picture
        let deliveredCrop = grade.cropBounds(in: image.extent)
        let swapAnamorphicAxis = (grade.geometry.quarterTurns & 1) == 1
        let activeDepthSettings: DepthAdjustments? = {
            guard let d = grade.picture.depth, !d.isIdentity else { return nil }
            return d
        }()
        let needsDepthCI = activeDepthSettings != nil || includeDepthOverlay
        let resolvedDepthCI: CIImage? = if needsDepthCI,
                                           let depthMap = grade.depthMap,
                                           let frame = depthMap.resolvedImage(atEditedTime: time, timeline: grade.timeline) {
            DepthKernels.placeDepthImage(frame.image, in: image.extent)
        } else {
            nil
        }
        let resolvedFocusDepth: Double? = if let activeDepthSettings {
            activeDepthSettings.blur.resolvedFocus(
                atSourceTime: time.flatMap { grade.depthMap?.mappedSourceTime(atEditedTime: $0, timeline: grade.timeline)?.seconds } ?? time,
                depthMap: grade.depthMap,
                editedTime: time,
                timeline: grade.timeline
            )
        } else {
            nil
        }
        let maskGuide = maskGuideImage(image, with: grade)
        if grade.rendersScene {
            // Auto, Shot Match EV/WB, and Picture exposure/warmth/tint scale scene light, and Contrast, Highlights
            // and Shadows shape the scene curve, ahead of the rendering. Atmospheric Haze and Lens Blur run in
            // scene-linear RGBAh light immediately before Scene Glow/halation bloom and the tone curve.
            if let resolve = resolveLayerStyle {
                if activeDepthSettings != nil, resolvedDepthCI != nil {
                    result = renderScene(
                        image,
                        with: grade,
                        auto: auto,
                        shotMatch: activeShotMatch,
                        bloom: nil,
                        depthImage: resolvedDepthCI,
                        focusDepth: resolvedFocusDepth,
                        referenceBounds: deliveredCrop,
                        interactiveDepth: interactiveDepth,
                        swapAnamorphicAxis: swapAnamorphicAxis,
                        postDepthBloom: { encodedOptical in
                            sceneBloom(
                                image,
                                with: grade,
                                auto: auto,
                                shotMatch: activeShotMatch,
                                at: time,
                                sourceTime: sourceTime,
                                referenceBounds: deliveredCrop,
                                precomputedSceneLight: encodedOptical,
                                guideSource: maskGuide,
                                coverageMemo: coverageMemo,
                                resolve: resolve
                            )
                        }
                    )
                } else {
                    let bloom = sceneBloom(image, with: grade, auto: auto, shotMatch: activeShotMatch,
                                           at: time, sourceTime: sourceTime, referenceBounds: deliveredCrop,
                                           guideSource: maskGuide, coverageMemo: coverageMemo, resolve: resolve)
                    result = renderScene(
                        image,
                        with: grade,
                        auto: auto,
                        shotMatch: activeShotMatch,
                        bloom: bloom,
                        depthImage: nil,
                        focusDepth: nil,
                        referenceBounds: deliveredCrop,
                        interactiveDepth: interactiveDepth,
                        swapAnamorphicAxis: swapAnamorphicAxis
                    )
                }
            } else {
                result = renderScene(
                    image,
                    with: grade,
                    auto: auto,
                    shotMatch: activeShotMatch,
                    bloom: nil,
                    depthImage: resolvedDepthCI,
                    focusDepth: resolvedFocusDepth,
                    referenceBounds: deliveredCrop,
                    interactiveDepth: interactiveDepth,
                    swapAnamorphicAxis: swapAnamorphicAxis
                )
            }
            picture.exposure = 0
            picture.warmth = 0
            picture.tint = 0
            picture.contrast = 0
            picture.highlights = 0
            picture.shadows = 0
        } else {
            result = maskGuide
            if let auto { result = auto.apply(to: result) }
            if let activeDepthSettings, let resolvedDepthCI {
                let linear = DepthKernels.convertRec709(result, toLinear: true)
                let optical = DepthKernels.applyOpticalDepthEffects(
                    to: linear,
                    depthImage: resolvedDepthCI,
                    settings: activeDepthSettings,
                    focusDepth: resolvedFocusDepth ?? activeDepthSettings.blur.focus,
                    referenceBounds: deliveredCrop,
                    airlightScale: 1.0,
                    interactive: interactiveDepth,
                    swapAnamorphicAxis: swapAnamorphicAxis
                )
                result = DepthKernels.convertRec709(optical, toLinear: false)
            }
        }
        let framing = grade.framing(in: result.extent)
        // Optical corrections describe the lens, so they act on the normalized picture, ahead of the colour
        // edits, the look and the texture that the style layers add.
        if grade.geometry.removeVignetting || grade.geometry.removeFringing {
            result = framing.applyLensCorrections(to: result, removeVignetting: grade.geometry.removeVignetting,
                                                  removeFringing: grade.geometry.removeFringing, sourceScale: sourceScale)
        }
        // Shot Match runs after normalization/Auto and optical lens corrections, and before display Picture
        // controls, creative looks, and style layers. On the `rendersScene` path, EV and WB gains already ran
        // in scene light inside `renderScene`, so only the Oklab tone curve, contrast, MKL chroma, and skin
        // protection apply here (`postSceneOnly: true`).
        if let activeShotMatch {
            result = applyShotMatch(result, layer: activeShotMatch, postSceneOnly: grade.rendersScene,
                                    sourceIsHDR: sourceIsHDR)
        }
        var selectiveColourEntry: CIImage?
        result = adjustPicture(result, with: picture, includeVignette: false,
                               skipSpatialNoiseReduction: skipSpatialNoiseReduction,
                               captureSelectiveColourEntry: captureSelectiveColourEntry,
                               selectiveColourEntry: &selectiveColourEntry)
        if let look = grade.look, grade.lookStrength > 0 {
            result = look.apply(to: result, strength: grade.lookStrength, sceneExposureApplied: grade.sceneLookGain != nil)
        }
        return PreStyleStageResult(
            image: result, grade: grade, framing: framing, resolvedDepthCI: resolvedDepthCI,
            maskGuide: maskGuide, selectiveColourEntry: selectiveColourEntry
        )
    }

    /// Renders the normalized and graded pre-style image (before style layers, geometry, and crop),
    /// matching the guide image fed into guided-filter smart mask refinement in `renderPicture`.
    package func preStyleImage(_ sourceImage: CIImage, with sourceGrade: Grade, at time: Double? = nil,
                               sourceScale: CGFloat = 1,
                               pictureOwner: UUID? = nil, sourceIsHDR: Bool = false) -> CIImage {
        renderPreStyleStage(
            sourceImage,
            with: sourceGrade,
            at: time,
            sourceTime: nil,
            sourceScale: sourceScale,
            pictureOwner: pictureOwner,
            sourceIsHDR: sourceIsHDR,
            includeDepthOverlay: false,
            interactiveDepth: false,
            resolveLayerStyle: nil
        ).image
    }

    /// The graded, cropped picture before film grain and text. Grain is returned as a separate amount map in
    /// the picture's coordinates, so an export can place it like the picture and add it at output resolution.
    func renderPicture(_ sourceImage: CIImage, with sourceGrade: Grade, at time: Double? = nil,
                       showFullCanvas: Bool = false, sourceScale: CGFloat = 1,
                       pictureOwner: UUID? = nil, maskOverlay: StyleMaskOverlay? = nil,
                       sourceTime: CMTime? = nil,
                       depthOverlay: DepthOverlay? = nil, interactiveDepth: Bool = false,
                       sourceIsHDR: Bool = false,
                       skipSpatialNoiseReduction: Bool = false,
                       clipDuration: Double? = nil) -> RenderedPicture {
        let resolve: (String) -> Cube? = { key in sourceGrade.layerStyles[key] ?? StockLook.namedLayerStyles[key] }
        let coverageMemo = StyleCoverageMemo()
        let activeColourHighlight = maskOverlay?.colourHighlight.flatMap {
            $0.mode != .off && $0.change.isValid ? $0 : nil
        }
        var effectiveGrade = sourceGrade
        let effectiveSource: CIImage
        let isReplacedFrame: Bool
        if let time, let replacement = sourceGrade.activePictureReplacement(at: time) {
            effectiveSource = PictureReplacementRenderer.frame(
                for: replacement,
                at: time,
                targetExtent: sourceImage.extent,
                engine: self,
                session: sourceGrade.pictureReplacementSession
            )
            // Treat a replaced frame as ordinary SDR display video and never move it with stabilisation.
            effectiveGrade.input = .display
            effectiveGrade.technicalLook = nil
            effectiveGrade.stabilisation.enabled = false
            effectiveGrade.stabilisationSolution = nil
            isReplacedFrame = true
        } else {
            effectiveSource = VideoCover.applying(sourceGrade.timeline.covers, to: sourceImage,
                                                  at: sourceTime?.seconds ?? time ?? 0)
            isReplacedFrame = false
        }
        let stage = renderPreStyleStage(
            effectiveSource,
            with: effectiveGrade,
            at: time,
            sourceTime: sourceTime,
            sourceScale: sourceScale,
            pictureOwner: pictureOwner,
            sourceIsHDR: isReplacedFrame ? false : sourceIsHDR,
            includeDepthOverlay: depthOverlay != nil && depthOverlay?.mode != .off,
            interactiveDepth: interactiveDepth,
            resolveLayerStyle: resolve,
            coverageMemo: coverageMemo,
            skipSpatialNoiseReduction: isReplacedFrame ? false : skipSpatialNoiseReduction,
            captureSelectiveColourEntry: activeColourHighlight != nil && activeColourHighlight?.layerID == nil
        )
        let grade = stage.grade
        let framing = stage.framing
        let resolvedDepthCI = stage.resolvedDepthCI
        var result = stage.image
        let delivered = grade.cropBounds(in: result.extent)
        let crop = showFullCanvas ? framing.canvas : delivered
        let layered = applyStyleLayers(
            result, layers: grade.styleLayers, at: time, sourceTime: sourceTime, cropBounds: crop,
            bloomsFromSceneLight: grade.rendersScene, mattes: grade.smartMattes,
            depthMap: grade.depthMap, timeline: grade.timeline,
            guideSource: stage.maskGuide, coverageMemo: coverageMemo,
            highlightLayerID: activeColourHighlight?.layerID,
            resolve: resolve
        )
        result = layered.image
        var grain = layered.grain
        if let maskOverlay {
            if maskOverlay.mode != .off,
               let targetLayer = grade.styleLayers.first(where: { $0.id == maskOverlay.layerID }) {
                let cov = coverageMemo[targetLayer.id] ?? Self.coverage(
                    of: targetLayer, extent: result.extent, mattes: grade.smartMattes,
                    depthMap: grade.depthMap, at: time, sourceTime: sourceTime,
                    timeline: grade.timeline, guideSource: stage.maskGuide
                )
                switch cov {
                case .mask(let mask):
                    result = SmartMaskOverlayRenderer.apply(maskOverlay.mode, mask: mask, to: result)
                case .whole:
                    let full = CIImage(color: .white).cropped(to: result.extent)
                    result = SmartMaskOverlayRenderer.apply(maskOverlay.mode, mask: full, to: result)
                case .none:
                    if targetLayer.mask != .whole {
                        let zero = CIImage(color: .black).cropped(to: result.extent)
                        result = SmartMaskOverlayRenderer.apply(maskOverlay.mode, mask: zero, to: result)
                    }
                }
            }
            if let previewMatte = maskOverlay.previewMatte,
               let placedPreview = StyleMaskCache.place(previewMatte, in: result.extent) {
                result = SmartMaskOverlayRenderer.apply(.outline, mask: placedPreview, to: result)
            }
            if let colourHighlight = activeColourHighlight,
               let entry = colourHighlight.layerID == nil ? stage.selectiveColourEntry : layered.selectiveColourEntry {
                result = applyColourHighlightOverlay(
                    colourHighlight, to: result, entry: entry, grade: grade,
                    at: time, sourceTime: sourceTime,
                    coverageMemo: coverageMemo, guideSource: stage.maskGuide
                )
            }
        }
        if let depthOverlay, depthOverlay.mode != .off, let resolvedDepthCI {
            result = DepthKernels.applyDepthOverlay(depthOverlay, depthImage: resolvedDepthCI, to: result)
        }
        let resolvedSourceTime: CMTime?
        if let sourceTime {
            // An explicit `.invalid` sourceTime (e.g. timeline gap) means unstabilised; never fall back to `time`.
            resolvedSourceTime = sourceTime.isNumeric ? sourceTime : nil
        } else if let time, time.isFinite {
            resolvedSourceTime = CMTime(seconds: time, preferredTimescale: TimelineEdits.timeScale)
        } else {
            resolvedSourceTime = nil
        }
        let stabilisationWarp = grade.stabilisationWarp(
            atSourceTime: resolvedSourceTime,
            sourceExtent: result.extent
        )
        let evalTime = (time?.isFinite == true) ? (time ?? 0) : 0
        let baseMotion = grade.clipMotion.isNeutral ? ClipMotionSample.identity : grade.clipMotion.sample(at: evalTime)
        let fxMotion = grade.videoFX.isEmpty
            ? ClipMotionSample.identity
            : VideoFXSpan.combinedTransformOffset(spans: grade.videoFX, at: evalTime, clipDuration: clipDuration)
        let combinedMotion = baseMotion.combining(fxMotion)
        if !stabilisationWarp.isIdentity || !combinedMotion.isIdentity {
            let stack = FrameTransformStack(
                sourceExtent: result.extent,
                stabilisation: stabilisationWarp,
                pictureTransform: framing,
                cropBounds: crop,
                clipMotion: combinedMotion.isIdentity ? nil : combinedMotion
            )
            result = stack.warpSourceImage(result, cropToOutput: true, applyOpacity: true)
            grain = grain.map { stack.warpSourceImage($0, cropToOutput: true) }
            // Vignette and post-crop Video FX apply after geometry and crop so they centre on the delivered frame.
            result = applyVignette(result, amount: grade.picture.vignette)
            if !grade.videoFX.isEmpty {
                result = VideoFXRenderer.apply(
                    spans: grade.videoFX,
                    to: result,
                    at: evalTime,
                    clipDuration: clipDuration,
                    canvasExtent: result.extent
                )
            }
            let textFrame = showFullCanvas && grade.cropRectangle != nil
                ? delivered.offsetBy(dx: -crop.minX, dy: -crop.minY).intersection(result.extent) : nil
            return RenderedPicture(picture: result, grain: grain, textFrame: textFrame)
        }
        if !grade.geometry.isSpatialIdentity {
            result = framing.apply(to: result)
            grain = grain.map(framing.apply(to:))
        }
        let toOrigin = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
        result = result.cropped(to: crop).transformed(by: toOrigin)
        // Vignette and post-crop Video FX apply after geometry and crop so they centre on the delivered frame.
        result = applyVignette(result, amount: grade.picture.vignette)
        if !grade.videoFX.isEmpty {
            result = VideoFXRenderer.apply(
                spans: grade.videoFX,
                to: result,
                at: evalTime,
                clipDuration: clipDuration,
                canvasExtent: result.extent
            )
        }
        // While the whole canvas is shown for editing, text is laid out in the frame it will be delivered in, so it
        // does not jump when the crop is applied.
        let textFrame = showFullCanvas && grade.cropRectangle != nil
            ? delivered.offsetBy(dx: -crop.minX, dy: -crop.minY).intersection(result.extent) : nil
        return RenderedPicture(picture: result, grain: grain.map { $0.cropped(to: crop).transformed(by: toOrigin) },
                               textFrame: textFrame)
    }

    /// The graded picture fitted into a view of `size` over `background`, as `viewportTransform` places it.
    public func viewport(_ graded: CIImage, size: CGSize, zoom: Double, pan: CGSize, anchor: PictureAnchor,
                         background: CIColor = .black) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        guard let fit = PictureFit(extent: graded.extent, in: size, zoom: zoom, pan: pan, anchor: anchor) else {
            return CIImage(color: background).cropped(to: bounds)
        }
        let rasterBounds = CGRect(origin: .zero, size: fit.viewSize)
        let backgroundImage = CIImage(color: background).cropped(to: rasterBounds)
        let placed = graded.clampedToExtent()
            .transformed(by: fit.transform)
            .cropped(to: fit.frame)
        return placed.composited(over: backgroundImage).cropped(to: rasterBounds)
    }

    /// Picture pixels to view units (y up) for the viewer: the shared fit (`PictureFit`). A picture narrower than the
    /// view is centred across; one shorter than it sits where `anchor` says (`PreviewLayout.pictureAnchor`): on the
    /// bottom edge, on the transport or preview controls below, or centred when the tray shows no region.
    public static func viewportTransform(for extent: CGRect, in size: CGSize, zoom: Double, pan: CGSize,
                                         anchor: PictureAnchor) -> CGAffineTransform? {
        PictureFit(extent: extent, in: size, zoom: zoom, pan: pan, anchor: anchor)?.transform
    }

    public func exportJPEG(_ image: CIImage, with grade: Grade, to url: URL) throws {
        let result = render(image, with: grade)
        try context.writeJPEGRepresentation(of: result.withoutFileDetails, to: url, colorSpace: Self.sRGB)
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
