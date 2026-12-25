import AVFoundation
import CoreImage
import Darwin
import Foundation
import LuttyFoundation

public struct FrameRate: Codable, Equatable, Hashable, Sendable {
    public let numerator: Int
    public let denominator: Int

    public init(numerator: Int, denominator: Int = 1) {
        precondition(numerator > 0 && denominator > 0, "Frame rate must be positive.")
        let divisor = Self.gcd(numerator, denominator)
        precondition(numerator / divisor <= Int(CMTimeScale.max), "Frame rate exceeds the Core Media timescale.")
        self.numerator = numerator / divisor
        self.denominator = denominator / divisor
    }

    private enum CodingKeys: String, CodingKey {
        case numerator, denominator
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let numerator = try values.decode(Int.self, forKey: .numerator)
        let denominator = try values.decode(Int.self, forKey: .denominator)
        guard numerator > 0, denominator > 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: values.codingPath,
                                                    debugDescription: "Frame rate must be positive."))
        }
        guard numerator / Self.gcd(numerator, denominator) <= Int(CMTimeScale.max) else {
            throw DecodingError.dataCorruptedError(forKey: .numerator, in: values,
                                                   debugDescription: "Frame rate exceeds the Core Media timescale.")
        }
        self.init(numerator: numerator, denominator: denominator)
    }

    public var value: Double { Double(numerator) / Double(denominator) }

    /// Exact frame duration as a rational CMTime (denominator / numerator).
    public var frameDuration: CMTime {
        CMTime(value: CMTimeValue(denominator), timescale: CMTimeScale(numerator))
    }

    public func divided(by divisor: Int) -> FrameRate {
        precondition(divisor > 0, "Frame rate divisor must be positive.")
        return FrameRate(numerator: numerator, denominator: denominator * divisor)
    }

    public static let ntsc23_976 = FrameRate(numerator: 24_000, denominator: 1001)
    public static let rate24 = FrameRate(numerator: 24)
    public static let rate25 = FrameRate(numerator: 25)
    public static let ntsc29_97 = FrameRate(numerator: 30_000, denominator: 1001)
    public static let rate30 = FrameRate(numerator: 30)
    public static let ntsc47_952 = FrameRate(numerator: 48_000, denominator: 1001)
    public static let rate48 = FrameRate(numerator: 48)
    public static let rate50 = FrameRate(numerator: 50)
    public static let ntsc59_94 = FrameRate(numerator: 60_000, denominator: 1001)
    public static let rate60 = FrameRate(numerator: 60)
    public static let rate100 = FrameRate(numerator: 100)
    public static let ntsc119_88 = FrameRate(numerator: 120_000, denominator: 1001)
    public static let rate120 = FrameRate(numerator: 120)
    public static let ntsc239_76 = FrameRate(numerator: 240_000, denominator: 1001)
    public static let rate240 = FrameRate(numerator: 240)

    public static let standardRates: [FrameRate] = [
        FrameRate(numerator: 12_000, denominator: 1001),
        FrameRate(numerator: 12),
        FrameRate(numerator: 25, denominator: 2),
        FrameRate(numerator: 15_000, denominator: 1001),
        FrameRate(numerator: 15),
        .ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30,
        .ntsc47_952, .rate48, .rate50, .ntsc59_94, .rate60,
        .rate100, .ntsc119_88, .rate120, .ntsc239_76, .rate240,
    ]

    public static func relativeDifference(_ lhs: Double, _ rhs: Double) -> Double {
        guard lhs > 0, rhs > 0, lhs.isFinite, rhs.isFinite else { return .infinity }
        return abs(lhs - rhs) / max(lhs, rhs)
    }

    public static func closestMatch(to fps: Double, in candidates: [FrameRate], tolerance: Double = 0.002) -> FrameRate? {
        guard fps.isFinite, fps > 0 else { return nil }
        return candidates
            .map { (rate: $0, diff: relativeDifference(fps, $0.value)) }
            .filter { $0.diff <= tolerance }
            .min(by: { $0.diff < $1.diff })?.rate
    }

    public static func matching(_ fps: Double, tolerance: Double = 0.002) -> FrameRate {
        guard fps.isFinite, fps > 0, fps <= Double(CMTimeScale.max) else { return .rate30 }
        if let standard = closestMatch(to: fps, in: standardRates, tolerance: tolerance) {
            return standard
        }
        let rounded = fps.rounded()
        if rounded >= 1, relativeDifference(fps, rounded) <= tolerance {
            return FrameRate(numerator: Int(rounded), denominator: 1)
        }
        let numerator = max(1, Int((fps * 1000).rounded()))
        guard numerator / gcd(numerator, 1000) <= Int(CMTimeScale.max) else { return .rate30 }
        return FrameRate(numerator: numerator, denominator: 1000)
    }

    /// Resolves a source frame rate against an optional list of accepted rates without changing cadence.
    public static func resolve(sourceFPS: Double, acceptedRates: [FrameRate]?,
                               tolerance: Double = 0.002, frameDuration: CMTime? = nil)
        -> (rate: FrameRate, regrids: Bool) {
        let source: FrameRate
        if let step = frameDuration, step.isNumeric, step > .zero,
           let denominator = Int(exactly: step.value),
           relativeDifference(1 / step.seconds, sourceFPS) <= 0.00001 {
            source = FrameRate(numerator: Int(step.timescale), denominator: denominator)
        } else {
            source = matching(sourceFPS, tolerance: tolerance)
        }
        guard let acceptedRates, !acceptedRates.isEmpty else {
            return (source, false)
        }
        let maxAccepted = acceptedRates.map(\.value).max() ?? source.value
        let limit = maxAccepted * (1 + tolerance)
        if source.value <= limit { return (source, false) }

        let minimumDivisor = Int(ceil(source.value / limit))
        for divisor in minimumDivisor...(minimumDivisor + 16) {
            let divided = source.divided(by: divisor)
            if closestMatch(to: divided.value, in: acceptedRates, tolerance: tolerance) != nil {
                return (divided, true)
            }
        }
        return (source.divided(by: minimumDivisor), true)
    }

    private static func gcd(_ a: Int, _ b: Int) -> Int {
        var x = abs(a)
        var y = abs(b)
        while y != 0 {
            let r = x % y
            x = y
            y = r
        }
        return max(1, x)
    }
}

public enum ProductionExport {
    public static func presetFilenameSlug(_ name: String) -> String {
        name.replacingOccurrences(of: ":", with: "-")
    }

    /// Returns a user-facing incompatibility reason when `preset` does not support the media kind (`isVideo`),
    /// or `nil` if compatible or unknown.
    public static func incompatibilityReason(preset: String, isVideo: Bool) -> String? {
        if preset == "instagram-reel" && !isVideo {
            return "Instagram Reel exports video only. Choose Instagram Story or Instagram Feed for photos."
        }
        if preset == "instagram-portrait" && isVideo {
            return "Instagram Feed (3:4) exports photos only. Choose Instagram Feed (4:5) or Instagram Reel for video."
        }
        if preset.hasPrefix(UserExportPreset.idPrefix),
           let saved = UserExportPresetStore.shared.preset(id: preset) {
            if saved.mediaKind == .video && !isVideo {
                return "\"\(saved.name)\" exports video only."
            }
            if saved.mediaKind == .photo && isVideo {
                return "\"\(saved.name)\" exports photos only."
            }
            return nil
        }
        guard let definition = ExportPresetCatalog.definition(for: preset) else {
            return nil
        }
        if definition.supports(isVideo: isVideo) {
            return nil
        }
        let supportsPhoto = definition.supports(isVideo: false)
        let supportsVideo = definition.supports(isVideo: true)
        if supportsPhoto && !supportsVideo {
            return "\(definition.title) exports photos only. Switch to Video for video clips."
        }
        if supportsVideo && !supportsPhoto {
            return "\(definition.title) exports video only. Switch to Photo for still photos."
        }
        return "\(definition.title) does not support this media type."
    }

    public enum Progress: Sendable {
        case analysing(Double)
        case encoding(Double)
        case finalizing
        case remuxing
        case retrying
    }

    /// Bridges the resolvers' synchronous `AnalysisProgress` callbacks into the export's async
    /// `Progress` sink in order, so mask tracking and depth analysis stream `.analysing` updates
    /// instead of leaving the export looking frozen before encoding starts (Plan 15 C1).
    private final class AnalysisProgressForwarder: @unchecked Sendable {
        private let sink: (@Sendable (Progress) async -> Void)?
        private let onActivity: (@Sendable () -> Void)?
        private let lock = NSLock()
        private var chain: Task<Void, Never>?

        init(_ sink: (@Sendable (Progress) async -> Void)?, onActivity: (@Sendable () -> Void)? = nil) {
            self.sink = sink
            self.onActivity = onActivity
        }

        func forward(_ update: AnalysisProgress) {
            onActivity?()
            guard let sink, let fraction = update.fraction, fraction.isFinite else { return }
            let clamped = min(1, max(0, fraction))
            lock.lock()
            let previous = chain
            chain = Task {
                await previous?.value
                await sink(.analysing(clamped))
            }
            lock.unlock()
        }

        func finish() async {
            let pending = lock.withLock { chain }
            await pending?.value
        }
    }

    public enum FillMode: String, CaseIterable, Codable, Identifiable, Sendable {
        case color, blur, matte
        public var id: Self { self }
        public var title: String {
            switch self {
            case .color: "Colour"
            case .blur: "Blur"
            case .matte: "Matte"
            }
        }
    }

    public struct Plan: Codable, Sendable {
        public let width: Int
        public let height: Int
        /// Pixel coordinates in the framed canvas.
        public let crop: CGRect
        public let normalizedCrop: CGRect
        public let codec: String
        public let container: String
        public let backend: String
        public let preservesAlpha: Bool
        public let jpegBackground: String?
        public let fill: FillMode?
        public let matteWidth: Double?
        public let matteColor: String?
        /// Padding colour of an opaque output with Color fill. Nil pads with black, or with a custom JPEG's background.
        public let fillColor: String?
        public let framesPerSecond: Double?
        public let frameRate: FrameRate?
        let regridsFrameRate: Bool
        public let duration: Double?
        public let videoBitrate: Int?
        /// Requested AAC bitrate per audio track. PCM masters have no AAC bitrate.
        public let audioBitrate: Int?
        /// The loudness target Normalize Loudness delivers, after Automatic resolves to the preset's
        /// default. Nil when the export does not normalize.
        public let loudnessTarget: AudioEdits.LoudnessTarget?
        public let audioMode: DeliveryBudget.Audio
        public let jpegQuality: Double?
        public let estimatedBytes: Int64?
        public let targetBytes: Int64?
        public let compressionRatio: Double?
        public let qualityLoss: DeliveryBudget.QualityLoss?
        public let warnings: [String]
        public let preflight: [PreflightNotice]
        /// SDR Rec.709 or HLG BT.2020 for video.
        public let dynamicRange: DynamicRange
        /// The embedded profile of a still.
        public let stillColorSpace: StillColorSpace
        /// Bits per channel of a still: 8 for JPEG, 8 or 16 for PNG/TIFF, 8 or 10 for HEIF. Nil for video.
        public let stillBitDepth: Int?
        /// How working values are shown in a still.
        public let viewingTransform: ViewingTransform
        /// Target DPI density written into still metadata when non-nil.
        public let dpi: Int?
        /// Whether EXIF, camera TIFF, and IPTC metadata are retained on still export.
        public let includeMetadata: Bool
        /// Whether GPS location tags are stripped even if `includeLocation` is requested.
        public let stripGPS: Bool
        /// Explicit ImageIO TIFF compression value (`1` none, `5` LZW, `8` Deflate) when exporting TIFF.
        public let tiffCompression: Int?
        /// Whether a 10-bit HEIF still preserves extended HDR highlight headroom.
        public let stillHDR: Bool
        /// The constant-quality probe's multiplier for a target-size video plan, 1 for typical footage.
        public let contentComplexity: Double?
        /// Seamless panoramic carousel split geometry when exporting a multi-slide strip.
        public let carouselSplit: CarouselSplitPlan?
        /// Export-time video frame processing settings, nil when default or still.
        public let frameProcessing: ExportFrameProcessing?
        /// Pre-export render-time and backend estimate for active frame processing stages, nil when inactive or still.
        public let frameProcessingEstimate: FrameProcessingEstimate?
        /// True when the plan used the people crop to frame an uncropped photo around detected heads.
        public let croppedAroundPeople: Bool

        var frameStep: CMTime? {
            regridsFrameRate ? frameRate?.frameDuration : nil
        }

        func outputTimeScale(sourceTimeScale: CMTimeScale, hasGaps: Bool) -> CMTimeScale {
            guard regridsFrameRate || hasGaps else { return max(1, sourceTimeScale) }
            if let step = frameStep {
                if step.timescale > 0, 120_000 % Int(step.timescale) == 0 { return 120_000 }
                return max(1, step.timescale)
            }
            return 120_000
        }

        private enum CodingKeys: String, CodingKey {
            case width, height, crop, normalizedCrop, codec, container, backend, preservesAlpha, jpegBackground
            case fill, matteWidth, matteColor, fillColor
            case framesPerSecond, frameRate, duration, videoBitrate, audioBitrate, audioMode, loudnessTarget, jpegQuality
            case estimatedBytes, targetBytes, compressionRatio, qualityLoss, warnings, preflight
            case dynamicRange, stillColorSpace, stillBitDepth, viewingTransform
            case dpi, includeMetadata, stripGPS, tiffCompression, stillHDR
            case contentComplexity, carouselSplit
            case frameProcessing, frameProcessingEstimate, croppedAroundPeople
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            width = try container.decode(Int.self, forKey: .width)
            height = try container.decode(Int.self, forKey: .height)
            crop = try container.decode(CGRect.self, forKey: .crop)
            normalizedCrop = try container.decode(CGRect.self, forKey: .normalizedCrop)
            codec = try container.decode(String.self, forKey: .codec)
            self.container = try container.decode(String.self, forKey: .container)
            backend = try container.decode(String.self, forKey: .backend)
            preservesAlpha = try container.decode(Bool.self, forKey: .preservesAlpha)
            jpegBackground = try container.decodeIfPresent(String.self, forKey: .jpegBackground)
            fill = try container.decodeIfPresent(FillMode.self, forKey: .fill)
            matteWidth = try container.decodeIfPresent(Double.self, forKey: .matteWidth)
            matteColor = try container.decodeIfPresent(String.self, forKey: .matteColor)
            fillColor = try container.decodeIfPresent(String.self, forKey: .fillColor)
            framesPerSecond = try container.decodeIfPresent(Double.self, forKey: .framesPerSecond)
            frameRate = try container.decodeIfPresent(FrameRate.self, forKey: .frameRate)
            regridsFrameRate = false
            duration = try container.decodeIfPresent(Double.self, forKey: .duration)
            videoBitrate = try container.decodeIfPresent(Int.self, forKey: .videoBitrate)
            audioBitrate = try container.decodeIfPresent(Int.self, forKey: .audioBitrate)
            audioMode = try container.decode(DeliveryBudget.Audio.self, forKey: .audioMode)
            loudnessTarget = try container.decodeIfPresent(AudioEdits.LoudnessTarget.self, forKey: .loudnessTarget)
            jpegQuality = try container.decodeIfPresent(Double.self, forKey: .jpegQuality)
            estimatedBytes = try container.decodeIfPresent(Int64.self, forKey: .estimatedBytes)
            targetBytes = try container.decodeIfPresent(Int64.self, forKey: .targetBytes)
            compressionRatio = try container.decodeIfPresent(Double.self, forKey: .compressionRatio)
            qualityLoss = try container.decodeIfPresent(DeliveryBudget.QualityLoss.self, forKey: .qualityLoss)
            warnings = try container.decode([String].self, forKey: .warnings)
            preflight = try container.decodeIfPresent([PreflightNotice].self, forKey: .preflight) ?? []
            dynamicRange = try container.decodeIfPresent(DynamicRange.self, forKey: .dynamicRange) ?? .sdr
            stillColorSpace = try container.decodeIfPresent(StillColorSpace.self, forKey: .stillColorSpace) ?? .sRGB
            stillBitDepth = try container.decodeIfPresent(Int.self, forKey: .stillBitDepth)
            viewingTransform = try container.decodeIfPresent(ViewingTransform.self, forKey: .viewingTransform) ?? .standard
            dpi = try container.decodeIfPresent(Int.self, forKey: .dpi)
            includeMetadata = try container.decodeIfPresent(Bool.self, forKey: .includeMetadata) ?? true
            stripGPS = try container.decodeIfPresent(Bool.self, forKey: .stripGPS) ?? false
            tiffCompression = try container.decodeIfPresent(Int.self, forKey: .tiffCompression)
            stillHDR = try container.decodeIfPresent(Bool.self, forKey: .stillHDR) ?? false
            contentComplexity = try container.decodeIfPresent(Double.self, forKey: .contentComplexity)
            carouselSplit = try container.decodeIfPresent(CarouselSplitPlan.self, forKey: .carouselSplit)
            frameProcessing = try container.decodeIfPresent(ExportFrameProcessing.self, forKey: .frameProcessing)
            frameProcessingEstimate = try container.decodeIfPresent(FrameProcessingEstimate.self, forKey: .frameProcessingEstimate)
            croppedAroundPeople = try container.decodeIfPresent(Bool.self, forKey: .croppedAroundPeople) ?? false
        }

        init(width: Int, height: Int, crop: CGRect, normalizedCrop: CGRect, codec: String, container: String,
             backend: String, preservesAlpha: Bool, jpegBackground: String?, fill: FillMode? = nil,
             matteWidth: Double? = nil, matteColor: String? = nil, fillColor: String? = nil, framesPerSecond: Double?,
             frameRate: FrameRate?, regridsFrameRate: Bool, duration: Double?, videoBitrate: Int?,
             audioBitrate: Int?, audioMode: DeliveryBudget.Audio, loudnessTarget: AudioEdits.LoudnessTarget? = nil,
             jpegQuality: Double?,
             estimatedBytes: Int64?, targetBytes: Int64?, compressionRatio: Double?,
             qualityLoss: DeliveryBudget.QualityLoss?, warnings: [String],
             preflight: [PreflightNotice] = [],
             dynamicRange: DynamicRange = .sdr, stillColorSpace: StillColorSpace = .sRGB,
             stillBitDepth: Int? = nil, viewingTransform: ViewingTransform = .standard,
             dpi: Int? = nil, includeMetadata: Bool = true, stripGPS: Bool = false,
             tiffCompression: Int? = nil, stillHDR: Bool = false,
             contentComplexity: Double? = nil, carouselSplit: CarouselSplitPlan? = nil,
             frameProcessing: ExportFrameProcessing? = nil,
             frameProcessingEstimate: FrameProcessingEstimate? = nil,
             croppedAroundPeople: Bool = false) {
            self.width = width
            self.height = height
            self.crop = crop
            self.normalizedCrop = normalizedCrop
            self.codec = codec
            self.container = container
            self.backend = backend
            self.preservesAlpha = preservesAlpha
            self.jpegBackground = jpegBackground
            self.fill = fill
            self.matteWidth = matteWidth
            self.matteColor = matteColor
            self.fillColor = fillColor
            self.framesPerSecond = framesPerSecond
            self.frameRate = frameRate
            self.regridsFrameRate = regridsFrameRate
            self.duration = duration
            self.videoBitrate = videoBitrate
            self.audioBitrate = audioBitrate
            self.audioMode = audioMode
            self.loudnessTarget = loudnessTarget
            self.jpegQuality = jpegQuality
            self.estimatedBytes = estimatedBytes
            self.targetBytes = targetBytes
            self.compressionRatio = compressionRatio
            self.qualityLoss = qualityLoss
            self.warnings = warnings
            self.preflight = preflight
            self.dynamicRange = dynamicRange
            self.stillColorSpace = stillColorSpace
            self.stillBitDepth = stillBitDepth
            self.viewingTransform = viewingTransform
            self.dpi = dpi
            self.includeMetadata = includeMetadata
            self.stripGPS = stripGPS
            self.tiffCompression = tiffCompression
            self.stillHDR = stillHDR
            self.contentComplexity = contentComplexity
            self.carouselSplit = carouselSplit
            self.frameProcessing = frameProcessing
            self.frameProcessingEstimate = frameProcessingEstimate
            self.croppedAroundPeople = croppedAroundPeople
        }

        /// True when the picture does not cover the whole output: its aspect differs from the frame, or a matte
        /// borders it. A crop a pixel or two off the frame's shape is trimmed to cover it, and is not padded.
        public var padsPicture: Bool {
            if fill == .matte, ProductionExport.matteBorder(for: CGSize(width: width, height: height), plan: self) > 0 {
                return true
            }
            guard carouselSplit == nil, crop.width > 0, crop.height > 0, width > 0, height > 0 else { return false }
            return !ProductionExport.coversFrame(crop.size, in: CGSize(width: width, height: height))
        }
    }

    /// The loudness target Automatic uses for `preset`: Social for YouTube, Instagram, Vertical HD and WhatsApp,
    /// Podcast for masters, Custom and the prototype.
    public static func defaultLoudnessTarget(forPreset preset: String) -> AudioEdits.LoudnessTarget {
        let effectivePreset: String
        if preset.hasPrefix(UserExportPreset.idPrefix),
           let saved = UserExportPresetStore.shared.preset(id: preset) {
            effectivePreset = saved.basePreset
        } else {
            effectivePreset = preset
        }
        switch effectivePreset {
        case "instagram-feed", "instagram-story", "instagram-reel", "vertical-hd",
             "youtube-1080p", "youtube-4k", "whatsapp", "whatsapp-480p":
            return .social
        default:
            return .podcast
        }
    }

    /// `grade` with an Automatic loudness target resolved for `preset`.
    static func resolvingLoudness(_ grade: Grade, preset: String) -> Grade {
        var grade = grade
        grade.audio = grade.audio.resolvingLoudnessTarget(defaultLoudnessTarget(forPreset: preset))
        return grade
    }

    /// The parts of an edit that planning reads: framing and crop, text overlays (font warnings), the timeline,
    /// audio (track count, validity and loudness), the input profile (the complexity floor for log footage) and
    /// whether video frame FX (temporal denoise, motion blur) are active, which feed the render-time estimate.
    /// `plan` sees only these, so anything keyed on them, such as the Export tab's readout, refreshes whenever
    /// the plan could change.
    public struct PlanInputs: Equatable, Sendable {
        public var input: InputProfile
        public var crop: FrameCrop
        public var cropRectangle: CGRect?
        public var customCropRatio: Double?
        public var cropVariants: [String: CGRect]
        public var geometry: PictureGeometry
        public var stabilisation: StabilisationSettings
        public var clipMotion: ClipMotion
        public var videoFX: [VideoFXSpan]
        public var textOverlays: [TextOverlay]
        public var timeline: TimelineEdits
        public var audio: AudioEdits
        public var temporalDenoiseActive: Bool
        public var motionBlurActive: Bool

        public init(_ grade: Grade) {
            input = grade.input
            crop = grade.crop
            cropRectangle = grade.cropRectangle
            customCropRatio = grade.customCropRatio
            cropVariants = grade.cropVariants
            geometry = grade.geometry
            stabilisation = grade.stabilisation
            clipMotion = grade.clipMotion
            videoFX = grade.videoFX
            textOverlays = grade.textOverlays
            timeline = grade.timeline
            audio = grade.audio
            temporalDenoiseActive = grade.picture.temporalNoiseReduction
                && grade.picture.noiseReduction.isFinite && grade.picture.noiseReduction > 0
            motionBlurActive = grade.picture.motionBlur.isFinite && grade.picture.motionBlur > 0
        }

        /// A grade carrying only these inputs, which is all planning uses.
        public var grade: Grade {
            var grade = Grade()
            grade.input = input
            grade.crop = crop
            grade.cropRectangle = cropRectangle
            grade.customCropRatio = customCropRatio
            grade.cropVariants = cropVariants
            grade.geometry = geometry
            grade.stabilisation = stabilisation
            grade.clipMotion = clipMotion
            grade.videoFX = videoFX
            grade.textOverlays = textOverlays
            grade.timeline = timeline
            grade.audio = audio
            // Planning reads only whether frame FX are active, never their magnitudes:
            // restore activeness with sentinel strengths.
            if temporalDenoiseActive {
                grade.picture.temporalNoiseReduction = true
                grade.picture.noiseReduction = 1
            }
            if motionBlurActive {
                grade.picture.motionBlur = 1
            }
            return grade
        }
    }

    /// Extensions for the requested preset, or an empty array if the preset excludes this media type.
    public static func outputExtensions(source: URL, preset: String, settings: [String: String] = [:]) throws -> [String] {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        return configuration.extensions
    }

    /// Validates `settings` against `preset` without requiring a source media file on disk.
    public static func validateSettings(_ settings: [String: String], forPreset preset: String) throws {
        try validateSettings(settings, forPreset: preset, mediaKind: nil)
    }

    /// Validates `settings` against `preset`, optionally scoped to a specific media kind.
    public static func validateSettings(
        _ settings: [String: String],
        forPreset preset: String,
        mediaKind: ExportMediaKind?
    ) throws {
        if preset.hasPrefix(UserExportPreset.idPrefix) {
            try UserExportPresetStore.shared.checkReadable()
            guard let saved = UserExportPresetStore.shared.preset(id: preset) else {
                throw LuttyError.message("Unknown export preset \(preset).")
            }
            if let mediaKind, saved.mediaKind != mediaKind {
                throw LuttyError.message("Export preset '\(saved.name)' is for \(saved.mediaKind.title.lowercased()) exports only.")
            }
            let effectiveKind = mediaKind ?? saved.mediaKind
            let source = effectiveKind == .video
                ? URL(fileURLWithPath: "/validate.mp4")
                : URL(fileURLWithPath: "/validate.png")
            _ = try Configuration(source: source, preset: preset, settings: settings)
            return
        }
        if let mediaKind {
            let source = mediaKind == .video
                ? URL(fileURLWithPath: "/validate.mp4")
                : URL(fileURLWithPath: "/validate.png")
            _ = try Configuration(source: source, preset: preset, settings: settings)
            return
        }
        if let definition = ExportPresetCatalog.definition(for: preset) {
            if definition.supportedKinds.contains(.photo) {
                _ = try Configuration(source: URL(fileURLWithPath: "/validate.png"), preset: preset, settings: settings)
            }
            if definition.supportedKinds.contains(.video) {
                _ = try Configuration(source: URL(fileURLWithPath: "/validate.mp4"), preset: preset, settings: settings)
            }
            return
        }
        _ = try Configuration(source: URL(fileURLWithPath: "/validate.png"), preset: preset, settings: settings)
    }

    /// Parses a canonical boolean export setting (`true`/`on`/`yes`/`1`, `false`/`off`/`no`/`0`).
    public static func parseBoolSetting(_ value: String) -> Bool? {
        switch value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "on", "yes", "1": return true
        case "false", "off", "no", "0": return false
        default: return nil
        }
    }

    /// Formats a decimal using `en_US_POSIX` with no grouping separator so export settings never depend on locale.
    public static func formatPOSIXDecimal(_ value: Double, maxFractionDigits: Int = 2) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = max(0, maxFractionDigits)
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// Resolves the edited video frame used by `poster-frame` export and preview, loading
    /// `VideoFrameTimeline` once so both paths render the exact same frame and timestamp.
    public static func posterVideoFrame(
        source: URL,
        grade: Grade,
        preset: String = "poster-frame",
        settings: [String: String] = [:]
    ) async throws -> (image: CIImage, time: Double, isGap: Bool, pictureOwner: UUID?) {
        let frame = try await posterVideoFrameWithSourceTime(source: source, grade: grade, preset: preset, settings: settings)
        return (frame.image, frame.time, frame.isGap, frame.pictureOwner)
    }

    package static func posterVideoFrameWithSourceTime(
        source: URL,
        grade: Grade,
        preset: String = "poster-frame",
        settings: [String: String] = [:]
    ) async throws -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?, hasHDRTransfer: Bool) {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        guard configuration.isVideoSource else {
            throw LuttyError.message("Select a video frame.")
        }
        return try await posterVideoFrameWithSourceTime(source: source, grade: grade, posterTime: configuration.posterTime)
    }

    private static func resolvePosterTime(requested: Double?, duration: Double) -> Double {
        guard duration > 0 else { return 0 }
        if let requested {
            return min(max(0, requested), max(0, duration - 1e-6))
        }
        return duration * 0.5
    }

    private static func posterVideoFrameWithSourceTime(
        source: URL,
        grade: Grade,
        posterTime: Double?
    ) async throws -> (image: CIImage, time: Double, sourceTime: CMTime?, isGap: Bool, pictureOwner: UUID?, hasHDRTransfer: Bool) {
        if grade.timeline.hasRetimeEdits {
            let timeline = try await VideoFrameTimeline.load(from: source)
            let segments = try await timeline.retimedSegments(for: grade.timeline)
            let editedDuration = segments.last?.end ?? 0
            let targetTime = resolvePosterTime(requested: posterTime, duration: editedDuration)
            let frame = try await timeline.retimedFrameWithOwner(
                at: targetTime, segments: segments, input: grade.input,
                conformedFrameRate: grade.timeline.conformedFrameRate
            )
            return (frame.image, frame.time, frame.sourceTime, frame.isGap, frame.pictureOwner, timeline.hasHDRTransfer)
        }
        let timeline = try await VideoFrameTimeline.load(from: source)
        let segments = try await timeline.snappedSegments(for: grade.timeline)
        if !grade.timeline.changesPlayback {
            let targetTime = resolvePosterTime(requested: posterTime, duration: timeline.duration)
            let cursor = min(max(0, targetTime), timeline.duration)
            let frame = try await timeline.frameWithTimestamp(at: cursor, input: grade.input)
            let owner = ShotFrameOwner.sectionID(at: frame.time, in: segments, mode: .point)
            return (frame.image, frame.time.seconds, frame.time, false, owner, timeline.hasHDRTransfer)
        }
        guard let end = segments.last?.endTime else {
            throw LuttyError.message("The video has no playable frame.")
        }
        let targetTime = resolvePosterTime(requested: posterTime, duration: end.seconds)
        let cursorSeconds = min(max(0, targetTime), end.seconds)
        let index = segments.firstIndex { $0.start <= cursorSeconds && cursorSeconds < $0.end } ?? (segments.count - 1)
        let segment = segments[index]
        let cursorTime: CMTime
        if cursorSeconds == segment.start {
            cursorTime = segment.startTime
        } else if cursorSeconds == segment.end {
            cursorTime = segment.endTime
        } else {
            let rational = TimelineEdits.roundedTime(cursorSeconds)
            if rational.isNumeric, rational.seconds == cursorSeconds,
               segment.startTime <= rational, rational < segment.endTime {
                cursorTime = rational
            } else {
                let nano = TimelineEdits.roundedTime(cursorSeconds, scale: 1_000_000_000)
                    + CMTime(value: 1, timescale: 1_000_000_000)
                let upper = segment.endTime - CMTime(value: 1, timescale: 1_000_000_000)
                let bounded = upper > segment.startTime ? min(nano, upper) : segment.startTime
                cursorTime = max(segment.startTime, bounded)
            }
        }
        let segIndex = segments.firstIndex { $0.startTime <= cursorTime && cursorTime < $0.endTime } ?? (segments.count - 1)
        let seg = segments[segIndex]
        if !seg.isGap {
            let requestedTime: CMTime
            if cursorTime == seg.startTime {
                requestedTime = seg.sourceStartTime
            } else if cursorTime == seg.endTime {
                requestedTime = seg.sourceEndTime
            } else {
                requestedTime = seg.sourceTime(at: cursorTime)
            }
            let displayedTime = try await timeline.steppedTimestamp(from: requestedTime, by: 0)
            let sourceTime: CMTime
            if displayedTime >= seg.sourceEndTime {
                sourceTime = try await timeline.steppedTimestamp(from: displayedTime, by: -1)
            } else if displayedTime < seg.sourceStartTime,
                      segIndex == 0 || segments[segIndex - 1].isGap || segments[segIndex - 1].sourceEndTime != seg.sourceStartTime {
                sourceTime = try await timeline.steppedTimestamp(from: displayedTime, by: 1)
            } else {
                sourceTime = displayedTime
            }
            let frame = try await timeline.frameWithTimestamp(at: sourceTime, input: grade.input)
            let owner: UUID
            let ownerSeg: TimelineSegment
            if frame.time < seg.sourceStartTime, segIndex > 0, !segments[segIndex - 1].isGap,
               segments[segIndex - 1].sourceEndTime == seg.sourceStartTime {
                ownerSeg = segments[segIndex - 1]
                owner = ownerSeg.sectionID
            } else {
                ownerSeg = seg
                owner = seg.sectionID
            }
            return (frame.image, ownerSeg.editedTime(forSourceTime: frame.time).seconds, frame.time, false, owner, timeline.hasHDRTransfer)
        }
        let first = try await timeline.frame(at: 0, input: grade.input)
        let black = CIImage(color: .black).cropped(to: first.image.extent)
        return (black, cursorSeconds, nil, true, nil, false)
    }

    /// Resolves the dimensions and encoder settings for one destination without writing an output.
    public static func plan(source: URL, grade: Grade, destination: URL, preset: String,
                            aspect: String, settings: [String: String] = [:]) async throws -> Plan {
        try await plan(source: source, grade: grade, destination: destination, preset: preset,
                       aspect: aspect, settings: settings, cropSubjects: nil)
    }

    internal static func plan(source: URL, grade: Grade, destination: URL, preset: String,
                              aspect: String, settings: [String: String] = [:],
                              cropSubjects suppliedSubjects: CropSubjects?) async throws -> Plan {
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        let ext = try configuration.checkDestination(destination)
        try checkAspect(aspect)
        guard grade.audio.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        if configuration.isVideoSource, configuration.outputsVideo, !grade.audio.removed, !grade.audio.voiceReplacements.isEmpty {
            try await VoiceReplacementMixer.validate(
                grade.audio.voiceReplacements, forClip: source, timeline: grade.timeline, audioRemoved: grade.audio.removed
            )
        }
        let sourceGrade = grade
        let incomingSolution = grade.stabilisationSolution
        var grade = resolvingLoudness(PlanInputs(grade).grade, preset: preset)
        grade.stabilisationSolution = incomingSolution
        var stabilisationTrack: StabilisationMotionTrack?
        if configuration.isVideoSource, grade.stabilisation.enabled {
            let analyzer = StabilisationAnalyzer.override ?? .shared
            if let track = await analyzer.cachedTrack(
                for: source,
                includeRollingShutter: grade.stabilisation.rollingShutter != .off
            ) {
                stabilisationTrack = track
                if grade.stabilisationSolution == nil {
                    let timeMap: TimelineTimeMap? = grade.timeline.hasEdits
                        ? grade.timeline.timeMap(sourceDuration: track.sourceDuration.cmTime)
                        : nil
                    grade.stabilisationSolution = StabilisationSolver.solve(
                        track: track,
                        settings: grade.stabilisation,
                        grade: grade,
                        timeMap: timeMap
                    )
                }
            }
        }
        try configuration.checkRetimedDelivery(grade.timeline, ext: ext)
        if MediaFormats.isMatroska(source), configuration.isVideoSource, !grade.timeline.changesPlayback {
            let clip = try await MatroskaMedia.inspect(source, ffprobe: FFmpegTools().ffprobe)
            guard clip.canPrepare, let track = clip.primary,
                  let width = track.track.width, let height = track.track.height, width > 0, height > 0,
                  let duration = clip.format.duration.flatMap(Double.init), duration.isFinite, duration > 0 else {
                throw LuttyError.message("Could not plan an export for the primary MKV video track.")
            }
            let smartMaskPlanWarnings = configuration.outputsVideo ? await smartMaskPlanWarnings(
                source: source, grade: sourceGrade, duration: duration, configuration: configuration
            ) : []
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            let mkvTaggedHDR = ["arib-std-b67", "smpte2084"].contains(track.color_transfer?.lowercased() ?? "")
            let sourceIsHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: mkvTaggedHDR, input: grade.input)
            let result = try configuration.resolve(bounds: bounds, grade: grade, aspect: aspect, ext: ext,
                                                    duration: configuration.outputsVideo ? duration : nil,
                                                    fps: configuration.outputsVideo ? (track.fps ?? 30) : nil,
                                                    audioTrackCount: configuration.outputsVideo ? (grade.audio.removed ? 0 : clip.acceptedAudio.count) : 0,
                                                    sourceWarnings: clip.warnings + smartMaskPlanWarnings,
                                                    sourceIsHDR: configuration.outputsVideo ? sourceIsHDR : false,
                                                    stabilisationTrack: stabilisationTrack)
            if configuration.outputsVideo {
                try ExportVideoSource.validateWriter(for: result)
            }
            return result
        }
        if configuration.isVideoSource {
            let video = try await ExportVideoSource(source, timeline: grade.timeline,
                                                    useNativeRetiming: grade.timeline.hasRetimeEdits)
            let complexity = configuration.outputsVideo
                ? await configuration.contentComplexity(source: source, video: video, grade: grade)
                : nil
            try Task.checkCancellation()
            let smartMaskPlanWarnings = configuration.outputsVideo ? await smartMaskPlanWarnings(
                source: source, grade: sourceGrade, duration: video.originalDuration.seconds, configuration: configuration
            ) : []
            let sourceIsHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: video.transfer.isHDR, input: grade.input)
            let result = try configuration.resolve(bounds: video.bounds, grade: grade, aspect: aspect, ext: ext,
                                                    duration: configuration.outputsVideo ? video.duration.seconds : nil,
                                                    fps: configuration.outputsVideo ? video.fps : nil,
                                                    audioTrackCount: configuration.outputsVideo ? (grade.audio.removed ? 0 : video.audio.count) : 0,
                                                    sourceWarnings: video.warnings + smartMaskPlanWarnings,
                                                    frameDuration: configuration.outputsVideo ? video.frameDuration : nil,
                                                    contentComplexity: complexity,
                                                    sourceIsHDR: configuration.outputsVideo ? sourceIsHDR : false,
                                                    stabilisationTrack: stabilisationTrack)
            if configuration.outputsVideo {
                _ = try video.retimedOutputTimeScale(configuration: configuration, plan: result)
                try ExportVideoSource.validateWriter(for: result)
            }
            return result
        }
        let image = try GradeEngine(context: SharedCIContexts.working)
            .openStill(source, lensCorrection: grade.geometry.rawLensCorrection)
        let subjects: CropSubjects?
        if configuration.needsCropSubjects(grade: grade, aspect: aspect, bounds: image.extent) {
            if let suppliedSubjects {
                subjects = suppliedSubjects
            } else {
                subjects = await ExportSubjectsCache.shared.subjects(for: source, geometry: grade.geometry)
            }
        } else {
            subjects = nil
        }
        return try configuration.resolve(bounds: image.extent, grade: grade, aspect: aspect, ext: ext,
                                         cropSubjects: subjects)
    }

    /// Whether the edit shows frames that still need tracking. Shots the user excluded with "Continue Without Mask" don't.
    private static func hasUntrackedSmartMaskSegments(
        config: SmartMaskConfig,
        source: URL,
        grade: Grade,
        duration: Double,
        resolver: SmartMaskResolver,
        existingTrack: MaskTrackHandle?
    ) async -> Bool {
        guard duration.isFinite, duration > 0 else { return existingTrack == nil }
        let pictureRange = await GradeEngine.videoPictureTimeRange(source)
        let shown = grade.timeline
            .timeMap(sourceDuration: CMTime(seconds: duration, preferredTimescale: TimelineEdits.timeScale))
            .shownSourceRanges(excluding: config.excludedSegments, within: pictureRange)
        guard !shown.isEmpty else { return false }
        let track: MaskTrackHandle?
        if let existingTrack {
            track = existingTrack
        } else {
            track = await resolver.cachedTrack(for: config, source: source, grade: grade)
        }
        guard let track else { return true }
        if shown.allSatisfy({ track.covers(rangeStart: $0.start, rangeEnd: $0.end) }) { return false }
        guard config.kind == .object,
              let sidecar = await resolver.objectTrackSidecar(for: config, source: source, grade: grade),
              !sidecar.lostRanges.isEmpty else {
            return true
        }
        let tolerance = max(1e-3, 1.5 * track.nominalFrameDuration)
        let expanded = (track.coverageRanges + sidecar.lostRanges)
            .filter { $0.start.isFinite && $0.end.isFinite }
            .map { (start: $0.start - tolerance, end: $0.end + tolerance) }
            .sorted { $0.start < $1.start }
        guard !expanded.isEmpty else { return true }
        var merged: [(start: Double, end: Double)] = []
        for interval in expanded {
            if let last = merged.last, interval.start <= last.end + 1e-6 {
                merged[merged.count - 1].end = max(last.end, interval.end)
            } else {
                merged.append(interval)
            }
        }
        return !shown.allSatisfy { range in
            merged.contains { $0.start <= range.start && $0.end >= range.end }
        }
    }

    private static func smartMaskPlanWarnings(
        source: URL,
        grade: Grade,
        duration: Double,
        configuration: Configuration
    ) async -> [String] {
        guard configuration.outputsVideo else { return [] }
        let resolver = SmartMaskResolver.override ?? .live
        var warnings: [String] = []
        if DepthResolver.gradeRequiresDepth(grade) {
            let depthResolver = DepthResolver.override ?? .live
            let track: DepthTrackHandle? = if let existing = grade.depthMap?.track {
                existing
            } else {
                await depthResolver.cachedTrack(for: source, grade: grade)
            }
            let pictureRange = await GradeEngine.videoPictureTimeRange(source)
            let segments = grade.timeline.segments(sourceDuration: duration).filter { !$0.isGap }
            let covered: Bool = if let track, !segments.isEmpty {
                segments.allSatisfy { seg in
                    if seg.isFreeze {
                        if let pictureRange, !pictureRange.contains(seg.sourceStart, tolerance: 1e-4) { return true }
                        return track.covers(sourceSeconds: seg.sourceStart)
                    }
                    let lo = max(min(seg.sourceStart, seg.sourceEnd), pictureRange?.start ?? 0)
                    let hi = min(max(seg.sourceStart, seg.sourceEnd), pictureRange?.end ?? duration)
                    guard lo <= hi + 1e-6 else { return true }
                    return track.covers(rangeStart: lo, rangeEnd: max(lo, hi))
                }
            } else {
                false
            }
            if !covered {
                warnings.append("Depth map will be analysed before encoding.")
            }
        }
        for (index, layer) in grade.styleLayers.enumerated() {
            guard layer.enabled, layer.mask == .smart, layer.hasActiveContent,
                  PictureAdjustments.clamp(layer.strength, to: 0...1) > 0,
                  let config = layer.smartMask, config.kind.isSupported,
                  config.kind != .depth,
                  !config.kind.isCameraAuxiliary,
                  !(config.kind == .click && config.prompts.isEmpty),
                  !(config.kind == .object && (config.objectTrack?.keyframes.isEmpty ?? true)) else { continue }
            let untracked = await hasUntrackedSmartMaskSegments(
                config: config, source: source, grade: grade,
                duration: duration, resolver: resolver,
                existingTrack: grade.smartMattes.matte(for: config)?.track
            )
            if untracked {
                if configuration.autoTrackMasks {
                    if config.kind == .object, let name = config.objectTrack?.name {
                        warnings.append("Layer \(index + 1) object '\(name)' will be tracked before encoding.")
                    } else {
                        warnings.append("Layer \(index + 1) \(config.kind.title) smart mask has untracked segments and will be tracked before encoding.")
                    }
                } else if config.kind == .object, let name = config.objectTrack?.name {
                    warnings.append("Layer \(index + 1) object '\(name)' has untracked segments; export will hold the single-frame mask.")
                } else {
                    warnings.append("Layer \(index + 1) \(config.kind.title) smart mask has untracked segments; export will hold the single-frame mask.")
                }
            } else {
                var track = grade.smartMattes.matte(for: config)?.track
                if track == nil { track = await resolver.cachedTrack(for: config, source: source, grade: grade) }
                let lost = await resolver.objectTrackSidecar(for: config, source: source, grade: grade)?.lostRanges ?? []
                if let track, let warning = MaskCoverage(layer: layer, track: track, lost: lost, timeline: grade.timeline,
                                                         duration: duration)?
                    .warning(layer: index + 1, kind: config.kind) { warnings.append(warning) }
            }
        }
        return warnings
    }

    /// Writes one file. Pass separate TIFF and JPEG destinations for the two high-def image outputs.
    public static func run(source: URL, grade: Grade, destination: URL, preset: String, aspect: String,
                           includeLocation: Bool, settings: [String: String],
                           progress: (@Sendable (Progress) async -> Void)? = nil) async throws {
        _ = try await runVerified(source: source, grade: grade, destination: destination, preset: preset,
                                  aspect: aspect, includeLocation: includeLocation, settings: settings, progress: progress)
    }

    /// A file that has gone reads as an empty picture further on, which would blame its crop.
    static func checkSource(_ source: URL) throws {
        guard source.isFileURL, !FileManager.default.fileExists(atPath: source.mediaFile.path) else { return }
        throw LuttyError.message("The original file is missing.")
    }

    package struct Published: Sendable {
        package let identity: UnifyFileIdentity
        package let warnings: [String]
        /// The check of the finished file. It still applies to the file once that has been moved into place.
        package let delivery: DeliveryRecord
    }

    /// Full-film loudness/AAC calibration and stabilisation lock passed by `ClipExport` so short clips match the full film.
    struct ClipExportReference: Sendable {
        struct AudioKey: Hashable, Sendable {
            var ordinal: Int
            var deliveryKey: AudioDeliveryFormat.Key
            var aacBitrate: Int?
        }

        struct AudioValues: Sendable {
            var gain: Double
            var calibratedLimiterCeilingDB: Double?
        }

        var audio: [AudioKey: AudioValues] = [:]
        var preserveStabilisationSolution: Bool = false
    }

    package static func runVerified(source: URL, grade: Grade, destination: URL, preset: String, aspect: String,
                                    includeLocation: Bool, settings: [String: String],
                                    includeVideoMetadata: Bool = true,
                                    onStaged: (@Sendable (URL) async -> Void)? = nil,
                                    progress: (@Sendable (Progress) async -> Void)? = nil,
                                    stallTimeout: Duration? = nil,
                                    onActivity: (@Sendable (String) -> Void)? = nil) async throws -> Published {
        try await runVerified(source: source, grade: grade, destination: destination, preset: preset, aspect: aspect,
                              includeLocation: includeLocation, settings: settings, clipReference: nil,
                              includeVideoMetadata: includeVideoMetadata, onStaged: onStaged, progress: progress,
                              stallTimeout: stallTimeout, onActivity: onActivity)
    }

    static func runVerified(source: URL, grade: Grade, destination: URL, preset: String, aspect: String,
                            includeLocation: Bool, settings: [String: String],
                            clipReference: ClipExportReference?,
                            includeVideoMetadata: Bool = true,
                            onStaged: (@Sendable (URL) async -> Void)? = nil,
                            progress: (@Sendable (Progress) async -> Void)? = nil,
                            stallTimeout: Duration? = nil,
                            onActivity: (@Sendable (String) -> Void)? = nil) async throws -> Published {
        onActivity?("preparing")
        try checkSource(source)
        let configuration = try Configuration(source: source, preset: preset, settings: settings)
        guard configuration.carouselSlides == nil else {
            throw LuttyError.message("Use carousel split export for multi-slide outputs.")
        }
        let ext = try configuration.checkDestination(destination)
        try checkAspect(aspect)
        guard grade.audio.isValid else { throw LuttyError.message("Audio adjustments are out of range.") }
        if configuration.isVideoSource, configuration.outputsVideo, !grade.audio.removed, !grade.audio.voiceReplacements.isEmpty {
            try await VoiceReplacementMixer.validate(
                grade.audio.voiceReplacements, forClip: source, timeline: grade.timeline, audioRemoved: grade.audio.removed
            )
        }
        try configuration.checkRetimedDelivery(grade.timeline, ext: ext)
        switch UnifyPathState.at(destination) {
        case .missing: break
        case .present: throw LuttyError.message("Output already exists at \(destination.path).")
        case let .unreadable(code): throw ExportPublication.error(code, at: destination)
        }
        try Task.checkCancellation()
        let folder = try ExportStaging(beside: destination)
        defer { folder.finish() }
        let staging = folder.url.appending(path: "output.\(ext)")
        let tools = ext == "mkv" ? try FFmpegTools() : nil
        let encodeDestination = tools == nil ? staging : folder.url.appending(path: "encode.mp4")
        let engine = GradeEngine(context: configuration.outputsVideo
            ? GradeEngine.overlappedContext() : SharedCIContexts.working)
        var workingGrade = grade
        let replacementSession = configuration.isVideoSource
            ? try await PictureReplacementRenderer.openForExport(of: workingGrade, clipURL: source) : nil
        defer { replacementSession?.close() }
        workingGrade.pictureReplacementSession = replacementSession
        let preserveStabilisation = clipReference?.preserveStabilisationSolution == true && workingGrade.stabilisationSolution != nil
        var stabilisationTrack: StabilisationMotionTrack?
        if configuration.isVideoSource, workingGrade.stabilisation.enabled, !preserveStabilisation {
            let analyzer = StabilisationAnalyzer.override ?? .shared
            if workingGrade.stabilisationSolution == nil {
                onActivity?("motion analysis")
                await progress?(.analysing(0))
                let analysis = try await analyzer.analyze(
                    source: source,
                    includeRollingShutter: workingGrade.stabilisation.rollingShutter != .off,
                    progress: { fraction in
                        onActivity?("motion analysis")
                        await progress?(.analysing(fraction))
                    }
                )
                stabilisationTrack = analysis.track
                let timeMap: TimelineTimeMap? = workingGrade.timeline.hasEdits
                    ? workingGrade.timeline.timeMap(sourceDuration: analysis.track.sourceDuration.cmTime)
                    : nil
                workingGrade.stabilisationSolution = StabilisationSolver.solve(
                    track: analysis.track,
                    settings: workingGrade.stabilisation,
                    grade: workingGrade,
                    timeMap: timeMap
                )
            } else {
                stabilisationTrack = await analyzer.cachedTrack(
                    for: source,
                    includeRollingShutter: workingGrade.stabilisation.rollingShutter != .off
                )
            }
        }
        var grade = resolvingLoudness(try await engine.preparedGrade(for: source, with: workingGrade), preset: preset)
        var smartMaskWarnings: [String] = []
        let resolver = SmartMaskResolver.override ?? .live
        let videoDurationForMasks: Double? = configuration.outputsVideo ? (try? await GradeEngine.videoInfo(source).duration) : nil
        if configuration.outputsVideo, DepthResolver.gradeRequiresDepth(grade) {
            let depthResolver = DepthResolver.override ?? .live
            let effectiveDuration = videoDurationForMasks ?? grade.depthMap?.sourceDuration?.seconds ?? 0
            let segments = effectiveDuration > 0
                ? grade.timeline.segments(sourceDuration: effectiveDuration).filter { !$0.isGap }
                : []
            let covered: Bool = if let track = grade.depthMap?.track, !segments.isEmpty {
                segments.allSatisfy { seg in
                    seg.isFreeze
                        ? track.covers(sourceSeconds: seg.sourceStart)
                        : track.covers(rangeStart: seg.sourceStart, rangeEnd: seg.sourceEnd)
                }
            } else {
                false
            }
            if !covered {
                onActivity?("depth analysis")
                await progress?(.analysing(0))
                let progressForwarder = AnalysisProgressForwarder(progress, onActivity: { onActivity?("depth analysis") })
                let report = try await depthResolver.analyze(
                    source: source, grade: grade, scope: .clip,
                    onProgress: { progressForwarder.forward($0) }
                )
                await progressForwarder.finish()
                grade.depthMap = report.map
            }
        }
        for (index, layer) in grade.styleLayers.enumerated() {
            guard layer.enabled, layer.mask == .smart, layer.hasActiveContent,
                  PictureAdjustments.clamp(layer.strength, to: 0...1) > 0,
                  let config = layer.smartMask else { continue }
            if !config.kind.isSupported {
                smartMaskWarnings.append("Layer \(index + 1) \(config.kind.title) mask is not supported by this version of Lutty; the layer is not applied.")
                continue
            }
            if config.kind == .depth {
                if grade.depthMap == nil && grade.smartMattes.matte(for: config)?.depthMap == nil {
                    smartMaskWarnings.append("Layer \(index + 1) Depth mask has no depth map; the layer is not applied.")
                }
                continue
            }
            // Whether the frames the export shows still have to be searched for a mask that finds nothing.
            var checksTrack = false
            if configuration.outputsVideo,
               !config.kind.isCameraAuxiliary,
               !(config.kind == .click && config.prompts.isEmpty),
               !(config.kind == .object && (config.objectTrack?.keyframes.isEmpty ?? true)),
               let existing = grade.smartMattes.matte(for: config) {
                checksTrack = true
                let effectiveDuration = videoDurationForMasks ?? existing.sourceDuration?.seconds ?? 0
                let untracked = await hasUntrackedSmartMaskSegments(
                    config: config, source: source, grade: grade,
                    duration: effectiveDuration, resolver: resolver, existingTrack: existing.track
                )
                if untracked {
                    if configuration.autoTrackMasks {
                        onActivity?("mask tracking")
                        await progress?(.analysing(0))
                        let progressForwarder = AnalysisProgressForwarder(progress, onActivity: { onActivity?("mask tracking") })
                        let tracked = try await resolver.track(
                            config: config, source: source, grade: grade, scope: .clip,
                            onProgress: { progressForwarder.forward($0) }
                        )
                        await progressForwarder.finish()
                        let resolvedDuration = existing.sourceDuration
                            ?? (effectiveDuration > 0 ? CMTime(seconds: effectiveDuration, preferredTimescale: 600_000) : nil)
                        let updated = SmartMatte(
                            key: existing.key,
                            image: existing.image,
                            instanceCount: existing.instanceCount,
                            coverage: existing.coverage,
                            frameTime: existing.frameTime,
                            isEmpty: tracked.handle.frameCount == 0,
                            modelID: existing.modelID,
                            origin: existing.origin,
                            track: tracked.handle,
                            sourceDuration: resolvedDuration
                        )
                        grade.smartMattes.insert(updated, for: config.identity)
                    } else if existing.track == nil {
                        checksTrack = false
                        if config.kind == .object, let name = config.objectTrack?.name {
                            smartMaskWarnings.append("Layer \(index + 1) object '\(name)' has untracked segments; export will hold the single-frame mask.")
                        } else {
                            smartMaskWarnings.append("Layer \(index + 1) \(config.kind.title) smart mask has untracked segments; export will hold the single-frame mask.")
                        }
                    } else if config.kind == .object, let name = config.objectTrack?.name {
                        checksTrack = false
                        smartMaskWarnings.append("Layer \(index + 1) object '\(name)' has untracked segments outside tracked coverage.")
                    } else {
                        checksTrack = false
                        smartMaskWarnings.append("Layer \(index + 1) \(config.kind.title) smart mask has untracked segments outside tracked coverage.")
                    }
                }
            }
            let matte = grade.smartMattes.matte(for: config)
            var coverage: MaskCoverage?
            if checksTrack, let track = matte?.track {
                let lost = await resolver.objectTrackSidecar(for: config, source: source, grade: grade)?.lostRanges ?? []
                coverage = MaskCoverage(layer: layer, track: track, lost: lost, timeline: grade.timeline,
                                        duration: videoDurationForMasks ?? matte?.sourceDuration?.seconds ?? 0)
            }
            if matte == nil || (matte?.isEmpty == true && !layer.strokesFillEmptyMask) {
                smartMaskWarnings.append(MaskCoverage.emptyWarning(layer: index + 1, kind: config.kind))
            } else if let warning = coverage?.warning(layer: index + 1, kind: config.kind) {
                smartMaskWarnings.append(warning)
            }
        }
        var warnings: [String] = smartMaskWarnings
        var expected: DeliveryExpectation?
        if configuration.outputsVideo {
            onActivity?("preparing")
            let retimed = grade.timeline.hasRetimeEdits
            let video = try await ExportVideoSource(source, timeline: grade.timeline, useNativeRetiming: retimed)
            let audioTrackCount = grade.audio.removed ? 0 : video.audio.count
            onActivity?("measuring video complexity")
            let complexity = await configuration.contentComplexity(source: source, video: video, grade: grade)
            try Task.checkCancellation()
            let sourceIsHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: video.transfer.isHDR, input: grade.input)
            var loudness: AudioEditing.LoudnessAnalysis?
            var audioCalibration = AudioCalibrationCache()
            var planningBytes = configuration.delivery.targetBytes
            for attempt in 0..<3 {
                // Resolving the plan solves for its crop, which is the solution this export needs.
                var planSolution: StabilisationSolution?
                var plan = try configuration.resolve(bounds: video.bounds, grade: grade, aspect: aspect, ext: ext,
                                                     duration: video.duration.seconds, fps: video.fps,
                                                     audioTrackCount: audioTrackCount, planningBytes: planningBytes,
                                                     sourceWarnings: video.warnings, frameDuration: video.frameDuration,
                                                     contentComplexity: complexity, sourceIsHDR: sourceIsHDR,
                                                     stabilisationTrack: stabilisationTrack,
                                                     onStabilisationSolved: { planSolution = $0 })
                var exportGrade = grade
                if exportGrade.stabilisation.enabled, !preserveStabilisation {
                    let gradeNormCrop = exportGrade.normalizedCrop(for: video.bounds.size)
                    let cropDiffers = !Self.normalizedCropMatches(plan.normalizedCrop, gradeNormCrop)
                    if cropDiffers || exportGrade.stabilisationSolution == nil {
                        if stabilisationTrack == nil {
                            let analyzer = StabilisationAnalyzer.override ?? .shared
                            onActivity?("motion analysis")
                            await progress?(.analysing(0))
                            let analysis = try await analyzer.analyze(
                                source: source,
                                includeRollingShutter: exportGrade.stabilisation.rollingShutter != .off,
                                progress: { fraction in
                                    onActivity?("motion analysis")
                                    await progress?(.analysing(fraction))
                                }
                            )
                            stabilisationTrack = analysis.track
                            plan = try configuration.resolve(bounds: video.bounds, grade: grade, aspect: aspect, ext: ext,
                                                             duration: video.duration.seconds, fps: video.fps,
                                                             audioTrackCount: audioTrackCount, planningBytes: planningBytes,
                                                             sourceWarnings: video.warnings, frameDuration: video.frameDuration,
                                                             contentComplexity: complexity, sourceIsHDR: sourceIsHDR,
                                                             stabilisationTrack: stabilisationTrack,
                                                             onStabilisationSolved: { planSolution = $0 })
                        }
                        if let track = stabilisationTrack {
                            exportGrade.stabilisationSolution = planSolution ?? Self.solveStabilisation(
                                track: track,
                                grade: exportGrade,
                                planNormalizedCrop: plan.normalizedCrop,
                                sourceExtent: video.bounds
                            )
                        }
                    }
                }
                if !retimed, plan.audioMode != .none, exportGrade.audio.normalizeLoudness, !exportGrade.audio.silencesTrack {
                    // Measure in each track's delivered rate, layout and ceiling; a low-rate AAC retry
                    // lowers the ceiling, which changes the normalisation gain.
                    let deliveries = try await video.audioDeliveries(for: plan, edits: exportGrade.audio)
                    let precomputedCoversAll: Bool
                    if let precomputed = clipReference?.audio, !precomputed.isEmpty, !deliveries.isEmpty {
                        let allAudioTracks = try await video.asset.loadTracks(withMediaType: .audio)
                        let ordinalByID = Dictionary(
                            uniqueKeysWithValues: allAudioTracks.enumerated().map { ($0.element.trackID, $0.offset) }
                        )
                        precomputedCoversAll = deliveries.allSatisfy { trackID, delivery in
                            guard let ordinal = ordinalByID[trackID] else { return false }
                            let key = ClipExportReference.AudioKey(
                                ordinal: ordinal, deliveryKey: delivery.key, aacBitrate: delivery.aac?.bitrate
                            )
                            return precomputed[key] != nil
                        }
                    } else {
                        precomputedCoversAll = false
                    }
                    if !precomputedCoversAll,
                       loudness.map({ !$0.matches(video.asset, edits: exportGrade.audio, deliveries: deliveries) }) ?? true {
                        let transitions = video.resolvedTransitions(for: exportGrade.timeline)
                        onActivity?("preparing audio")
                        for track in video.audio {
                            _ = try await audioCalibration.boundaries(for: track, transitions: transitions,
                                                                      levels: video.shotLevels,
                                                                      stallTimeout: stallTimeout ?? .seconds(45),
                                                                      recordProgress: { onActivity?("preparing audio") })
                        }
                        onActivity?("loudness measurement")
                        let media = UncheckedBox((asset: video.asset, tracks: video.audio))
                        let (edits, plans) = (exportGrade.audio, audioCalibration.boundaryPlans)
                        let (levels, tapes) = (video.shotLevels, audioCalibration.tapes)
                        loudness = try await AudioReadback.run(
                            timeout: stallTimeout ?? .seconds(45), phase: "measuring loudness",
                            onProgress: { onActivity?("loudness measurement") }) { state in
                            try await AudioEditing.measureLoudness(
                                for: media.value.asset, edits: edits, deliveries: deliveries,
                                boundaryPlans: plans, transitions: transitions,
                                levels: levels, tracks: media.value.tracks, tapes: tapes,
                                recordProgress: { state.recordProgress() })
                        }
                    }
                }
                let effectiveVideoLocation = includeLocation && !plan.stripGPS
                let write = try await video.write(
                    to: encodeDestination, in: folder, configuration: configuration, plan: plan,
                    grade: exportGrade, engine: engine, loudness: loudness, includeLocation: effectiveVideoLocation,
                    includeMetadata: includeVideoMetadata,
                    audioCalibration: &audioCalibration, stallTimeout: stallTimeout ?? .seconds(45),
                    precomputedAudio: clipReference?.audio.isEmpty == false ? clipReference?.audio : nil,
                    usesExternalFinalizingWatchdog: stallTimeout != nil,
                    progress: progress, onActivity: onActivity)
                warnings = smartMaskWarnings + write.warnings
                expected = .plan(plan, isVideo: true, audioTracks: write.audioTracks, segments: video.ownerSegments,
                                 transitions: video.resolvedTransitions(for: exportGrade.timeline),
                                 pictureEnd: video.videoEnd.seconds, audio: exportGrade.audio)
                if let tools {
                    onActivity?("MKV remuxing")
                    await progress?(.remuxing)
                    _ = try folder.verifiedFile(encodeDestination)
                    try folder.requireUnused(staging)
                    try await MatroskaMedia.remux(encodeDestination, to: staging, plan: plan, audioTracks: write.audioTracks,
                                                  includeLocation: effectiveVideoLocation, tools: tools) {
                        try folder.recordWritten(staging)
                    }
                    try folder.discard(encodeDestination)
                }
                guard let target = plan.targetBytes, let budget = planningBytes else { break }
                let actual = try folder.verifiedFile(staging).size
                guard actual > target else { break }
                guard attempt < 2 else {
                    throw LuttyError.message("The video encoder could not fit this clip into the target size.")
                }
                let correction = min(0.84, Double(target) / Double(actual) * 0.88)
                planningBytes = Int64(Double(budget) * correction)
                try folder.discard(staging)
                onActivity?("retrying")
                await progress?(.retrying)
            }
        } else if configuration.isVideoSource {
            let frame = try await posterVideoFrameWithSourceTime(source: source, grade: grade, posterTime: configuration.posterTime)
            if !frame.isGap {
                let posterSourceSeconds = frame.sourceTime.flatMap { $0.isNumeric ? $0.seconds : nil } ?? frame.time
                var needsSmartResolve = false
                // Re-anchor untracked semantic masks (Subject/Person, including inverted "background"
                // grades) at the poster frame so a still grabbed mid-clip never bakes the matte from
                // whichever frame the mask was created on (Plan 15 C1). Tracked mattes that already
                // cover the poster time resolve per-frame at render and stay untouched.
                for index in grade.styleLayers.indices {
                    let layer = grade.styleLayers[index]
                    guard layer.enabled, layer.mask == .smart, layer.hasActiveContent,
                          PictureAdjustments.clamp(layer.strength, to: 0...1) > 0,
                          var config = layer.smartMask,
                          config.kind == .subject || config.kind == .person else { continue }
                    let matte = grade.smartMattes.matte(for: config)
                    if let track = matte?.track, track.covers(sourceSeconds: posterSourceSeconds) { continue }
                    if let frameTime = matte?.frameTime, abs(frameTime - posterSourceSeconds) <= 0.02 { continue }
                    config.sourceTime = posterSourceSeconds
                    grade.styleLayers[index].smartMask = config
                    needsSmartResolve = true
                }
                if DepthResolver.gradeRequiresDepth(grade) {
                    let coveredByTrack = grade.depthMap?.track?.covers(sourceSeconds: posterSourceSeconds) == true
                    let alreadyAtPoster: Bool = if let existingTime = grade.depthMap?.frameTime, existingTime.isFinite {
                        abs(existingTime - posterSourceSeconds) <= 0.02
                    } else {
                        false
                    }
                    if !coveredByTrack && !alreadyAtPoster {
                        let depthResolver = DepthResolver.override ?? .live
                        let posterMap = try await depthResolver.depthMap(for: source, grade: grade, frameTime: posterSourceSeconds)
                        grade.depthMap = posterMap
                        needsSmartResolve = true
                    }
                }
                if needsSmartResolve {
                    grade = try await resolver.resolve(grade, source: source)
                }
            }
            var imageScale = 1.0
            var qualityCap = 1.0
            var drawn: DrawnStill?
            for attempt in 0..<6 {
                try Task.checkCancellation()
                var planSolution: StabilisationSolution?
                let plan = try configuration.resolve(bounds: frame.image.extent, grade: grade, aspect: aspect, ext: ext,
                                                     imageScale: imageScale, qualityCap: qualityCap,
                                                     stabilisationTrack: stabilisationTrack,
                                                     onStabilisationSolved: { planSolution = $0 })
                var exportGrade = grade
                if exportGrade.stabilisation.enabled {
                    let gradeNormCrop = exportGrade.normalizedCrop(for: frame.image.extent.size)
                    let cropDiffers = !Self.normalizedCropMatches(plan.normalizedCrop, gradeNormCrop)
                    if cropDiffers || exportGrade.stabilisationSolution == nil,
                       let track = stabilisationTrack {
                        exportGrade.stabilisationSolution = planSolution ?? Self.solveStabilisation(
                            track: track,
                            grade: exportGrade,
                            planNormalizedCrop: plan.normalizedCrop,
                            sourceExtent: frame.image.extent
                        )
                    }
                }
                try folder.requireUnused(staging)
                onActivity?("image encoding")
                let posterSourceIsHDR = !frame.isGap && ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: frame.hasHDRTransfer,
                    input: exportGrade.input
                )
                try autoreleasepool {
                    try writeStill(frame.image, from: source, to: staging, plan: plan, grade: exportGrade, engine: engine,
                                   includeLocation: includeLocation, time: frame.time,
                                   pictureUnavailable: frame.isGap,
                                   pictureOwner: frame.isGap ? nil : frame.pictureOwner,
                                   sourceTime: frame.isGap ? .invalid : frame.sourceTime,
                                   sourceIsHDR: posterSourceIsHDR, reusing: &drawn)
                }
                try folder.recordWritten(staging)
                expected = .plan(plan, isVideo: false)
                guard let target = plan.targetBytes else { break }
                let actual = try folder.verifiedFile(staging).size
                guard actual > target else { break }
                guard attempt < 5 else {
                    let label = (ext == "heic" || ext == "heif") ? "HEIF" : "JPEG"
                    throw LuttyError.message("\(label) data and source metadata could not fit into the target size.")
                }
                qualityCap = max(0.45, (plan.jpegQuality ?? 0.9) - 0.09)
                if attempt > 0 || Double(actual) > 1.8 * Double(target) {
                    imageScale *= min(0.88, sqrt(Double(target) / Double(actual) * 0.80))
                }
                try folder.discard(staging)
                onActivity?("retrying")
                await progress?(.retrying)
            }
        } else {
            onActivity?("preparing")
            let image = try engine.openStill(source, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input)
            let subjects: CropSubjects? = configuration.needsCropSubjects(grade: grade, aspect: aspect, bounds: image.extent)
                ? await ExportSubjectsCache.shared.subjects(for: source, geometry: grade.geometry)
                : nil
            var imageScale = 1.0
            var qualityCap = 1.0
            var drawn: DrawnStill?
            for attempt in 0..<6 {
                try Task.checkCancellation()
                let plan = try configuration.resolve(bounds: image.extent, grade: grade, aspect: aspect, ext: ext,
                                                     imageScale: imageScale, qualityCap: qualityCap,
                                                     cropSubjects: subjects)
                try folder.requireUnused(staging)
                onActivity?("image encoding")
                try autoreleasepool {
                    try writeStill(image, from: source, to: staging, plan: plan, grade: grade, engine: engine,
                                   includeLocation: includeLocation, reusing: &drawn)
                }
                try folder.recordWritten(staging)
                expected = .plan(plan, isVideo: false)
                guard let target = plan.targetBytes else { break }
                let actual = try folder.verifiedFile(staging).size
                guard actual > target else { break }
                guard attempt < 5 else {
                    let label = (ext == "heic" || ext == "heif") ? "HEIF" : "JPEG"
                    throw LuttyError.message("\(label) data and source metadata could not fit into the target size.")
                }
                qualityCap = max(0.45, (plan.jpegQuality ?? 0.9) - 0.09)
                if attempt > 0 || Double(actual) > 1.8 * Double(target) {
                    imageScale *= min(0.88, sqrt(Double(target) / Double(actual) * 0.80))
                }
                try folder.discard(staging)
                onActivity?("retrying")
                await progress?(.retrying)
            }
        }
        let encoded = try folder.verifiedFile(staging)
        if configuration.outputsVideo,
           let sizeWarning = ExportSummary.oversizedVideoWarning(
               presetID: configuration.id,
               bytes: encoded.size,
               targetBytes: configuration.delivery.targetBytes,
               isEstimate: false
           ) {
            warnings.append(sizeWarning)
        }
        try Task.checkCancellation()
        onActivity?("file verification")
        let delivery = try await DeliveryRecord.beforeDelivery(
            of: staging, expecting: expected ?? DeliveryExpectation(kind: configuration.outputsVideo ? .video : .still),
            onProgress: { onActivity?("file verification") })
        if let onStaged {
            await onStaged(staging)
            try Task.checkCancellation()
        }
        let identity = try ExportPublication.publish(staging, expected: encoded.identity, to: destination)
        return Published(identity: identity, warnings: warnings, delivery: delivery.published(at: destination))
    }

    private static func outputSize(_ url: URL) throws -> Int64 {
        // Read fresh attributes for the source used in the delivery estimate.
        guard let size = try FileManager.default.attributesOfItem(atPath: url.path())[.size] as? NSNumber else {
            throw LuttyError.message("Could not measure the encoded file size.")
        }
        return size.int64Value
    }

    private static func checkAspect(_ aspect: String) throws {
        guard ["keep", "set"].contains(aspect) else { throw LuttyError.message("Export aspect must be keep or set.") }
    }

    private static func normalizedCropMatches(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 1e-6 &&
            abs(a.minY - b.minY) < 1e-6 &&
            abs(a.width - b.width) < 1e-6 &&
            abs(a.height - b.height) < 1e-6
    }

    private static func solveStabilisation(
        track: StabilisationMotionTrack,
        grade: Grade,
        planNormalizedCrop: CGRect,
        sourceExtent: CGRect
    ) -> StabilisationSolution {
        var planGrade = grade
        planGrade.crop = .original
        planGrade.cropRectangle = planNormalizedCrop
        let timeMap: TimelineTimeMap? = planGrade.timeline.hasEdits
            ? planGrade.timeline.timeMap(sourceDuration: track.sourceDuration.cmTime)
            : nil
        return StabilisationSolver.solve(
            track: track,
            settings: planGrade.stabilisation,
            grade: planGrade,
            timeMap: timeMap,
            sourceExtent: sourceExtent
        )
    }

    public static func renderPreview(_ image: CIImage, plan: Plan, grade: Grade, engine: GradeEngine,
                                     time: Double? = nil, pictureUnavailable: Bool = false,
                                     size: CGSize? = nil, sourceScale: CGFloat = 1,
                                     pictureOwner: UUID? = nil, sourceTime: CMTime? = nil,
                                     sourceIsHDR: Bool = false,
                                     skipSpatialNoiseReduction: Bool = false) -> CIImage {
        render(image, plan: plan, grade: grade, engine: engine, opaque: !plan.preservesAlpha,
               time: time, pictureUnavailable: pictureUnavailable,
               size: size, sourceScale: sourceScale, pictureOwner: pictureOwner,
               sourceTime: sourceTime, sourceIsHDR: sourceIsHDR,
               skipSpatialNoiseReduction: skipSpatialNoiseReduction)
    }

    /// How the graded picture sits in the output frame. The picture and its grain map are placed the same way.
    private enum Placement {
        /// The picture is the frame.
        case same
        /// The picture covers the frame and is trimmed by at most a couple of pixels.
        case cover
        /// The picture is fitted inside this rectangle, with fill or matte around it.
        case fit(CGRect)

        func place(_ image: CIImage, size: CGSize) -> CIImage? {
            let bounds = CGRect(origin: .zero, size: size)
            switch self {
            case .same:
                let extent = image.extent
                let aligned = extent.origin == .zero ? image
                    : image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
                return aligned.cropped(to: bounds)
            case .cover: return ProductionExport.coverPlacement(image, size: size)
            case .fit(let rect): return ProductionExport.fitted(image, in: rect)
            }
        }
    }

    static func render(_ image: CIImage, plan: Plan, grade: Grade, engine: GradeEngine,
                       opaque: Bool, time: Double? = nil, pictureUnavailable: Bool = false,
                       size: CGSize? = nil, sourceScale: CGFloat = 1,
                       pictureOwner: UUID? = nil, sourceTime: CMTime? = nil,
                       sourceIsHDR: Bool = false,
                       skipSpatialNoiseReduction: Bool = false,
                       clipDuration: Double? = nil,
                       enhanceGraded: ((CIImage) -> CIImage)? = nil) -> CIImage {
        let outputSize = CGSize(width: plan.width, height: plan.height)
        let size = size ?? outputSize
        let bounds = CGRect(origin: .zero, size: size)
        var canvas: CIImage
        if pictureUnavailable {
            canvas = CIImage(color: .black).cropped(to: bounds)
        } else {
            let placed = renderPlacedBranch(
                image, plan: plan, grade: grade, engine: engine, opaque: opaque,
                time: time, size: size, outputSize: outputSize, sourceScale: sourceScale,
                pictureOwner: pictureOwner, sourceTime: sourceTime, sourceIsHDR: sourceIsHDR,
                skipSpatialNoiseReduction: skipSpatialNoiseReduction, clipDuration: clipDuration,
                enhanceGraded: enhanceGraded
            )
            canvas = placed.canvas
            if let placedGrain = placed.placedGrain {
                canvas = StyleTexture.applyGrain(to: canvas, amount: placedGrain, reference: placed.pictureRect, at: time)
            }
        }
        return engine.compositeText(over: canvas, overlays: grade.textOverlays, at: time,
                                    layoutSize: size == outputSize ? nil : outputSize,
                                    context: grade.textTokenContext,
                                    clipDuration: clipDuration)
    }

    /// Renders a cut-boundary transition for export/preview with identical branch grading, placement,
    /// linear-light `TransitionCompositor` blending, single post-transition grain pass, and text overlay pass.
    static func renderTransition(
        outgoing: CIImage,
        incoming: CIImage,
        outgoingOwner: UUID?,
        incomingOwner: UUID?,
        outgoingSourceTime: CMTime?,
        incomingSourceTime: CMTime?,
        transition: TimelineTransition,
        progress: Double,
        plan: Plan,
        grade: Grade,
        engine: GradeEngine,
        opaque: Bool,
        time: Double,
        size: CGSize? = nil,
        sourceScale: CGFloat = 1,
        sourceIsHDR: Bool = false,
        clipDuration: Double? = nil,
        enhanceGraded: ((CIImage) -> CIImage)? = nil
    ) -> CIImage {
        let outputSize = CGSize(width: plan.width, height: plan.height)
        let size = size ?? outputSize
        let bounds = CGRect(origin: .zero, size: size)
        let branchA = renderPlacedBranch(
            outgoing, plan: plan, grade: grade, engine: engine, opaque: opaque,
            time: time, size: size, outputSize: outputSize, sourceScale: sourceScale,
            pictureOwner: outgoingOwner, sourceTime: outgoingSourceTime, sourceIsHDR: sourceIsHDR,
            skipSpatialNoiseReduction: false, clipDuration: clipDuration,
            enhanceGraded: enhanceGraded
        )
        let branchB = renderPlacedBranch(
            incoming, plan: plan, grade: grade, engine: engine, opaque: opaque,
            time: time, size: size, outputSize: outputSize, sourceScale: sourceScale,
            pictureOwner: incomingOwner, sourceTime: incomingSourceTime, sourceIsHDR: sourceIsHDR,
            skipSpatialNoiseReduction: false, clipDuration: clipDuration,
            enhanceGraded: enhanceGraded
        )
        var canvas = TransitionCompositor.composite(
            outgoing: branchA.canvas,
            incoming: branchB.canvas,
            transition: transition,
            progress: progress,
            canvasExtent: bounds
        )
        let grain = progress < 0.5 ? branchA.placedGrain : (branchB.placedGrain ?? branchA.placedGrain)
        if let grain {
            let refRect = progress < 0.5 ? branchA.pictureRect : branchB.pictureRect
            canvas = StyleTexture.applyGrain(to: canvas, amount: grain, reference: refRect, at: time)
        }
        return engine.compositeText(over: canvas, overlays: grade.textOverlays, at: time,
                                    layoutSize: size == outputSize ? nil : outputSize,
                                    context: grade.textTokenContext,
                                    clipDuration: clipDuration)
    }

    private static func renderPlacedBranch(
        _ image: CIImage,
        plan: Plan,
        grade: Grade,
        engine: GradeEngine,
        opaque: Bool,
        time: Double?,
        size: CGSize,
        outputSize: CGSize,
        sourceScale: CGFloat,
        pictureOwner: UUID?,
        sourceTime: CMTime?,
        sourceIsHDR: Bool,
        skipSpatialNoiseReduction: Bool,
        clipDuration: Double?,
        enhanceGraded: ((CIImage) -> CIImage)?
    ) -> (canvas: CIImage, placedGrain: CIImage?, pictureRect: CGRect) {
        let bounds = CGRect(origin: .zero, size: size)
        var adjusted = grade
        adjusted.crop = .original
        adjusted.cropRectangle = plan.normalizedCrop
        let rendered = engine.renderPicture(image, with: adjusted, at: time, sourceScale: sourceScale,
                                            pictureOwner: pictureOwner, sourceTime: sourceTime,
                                            sourceIsHDR: sourceIsHDR,
                                            skipSpatialNoiseReduction: skipSpatialNoiseReduction,
                                            clipDuration: clipDuration)
        let graded = enhanceGraded?(rendered.picture) ?? rendered.picture
        let background = opaque ? jpegBackground(plan.jpegBackground) : .clear
        let border = plan.fill == .matte ? matteBorder(for: size, plan: plan) : 0
        let placement: Placement
        if border > 0 {
            // A matte is a border, so it frames the picture whether or not padding is needed.
            placement = .fit(bounds.insetBy(dx: border, dy: border))
        } else if size == graded.extent.size {
            placement = .same
        } else if plan.carouselSplit != nil || coversFrame(plan.crop.size, in: outputSize) {
            placement = .cover
        } else {
            placement = .fit(bounds)
        }
        let picture = placement.place(graded, size: size)
        let pictureRect = picture?.extent ?? bounds
        let canvas: CIImage
        switch placement {
        case .same where !opaque:
            canvas = picture ?? CIImage(color: .clear).cropped(to: bounds)
        case .same, .cover:
            let backdrop = CIImage(color: background).cropped(to: bounds)
            canvas = picture.map { $0.composited(over: backdrop).cropped(to: bounds) } ?? backdrop
        case .fit:
            let surround = surround(graded, size: size, plan: plan, opaque: opaque, picture: pictureRect)
            canvas = picture.map { $0.composited(over: surround).cropped(to: bounds) } ?? surround
        }
        let placedGrain: CIImage?
        if let grain = rendered.grain {
            let grainPlacement: Placement = if case .same = placement, grain.extent.size != size {
                .fit(bounds)
            } else {
                placement
            }
            placedGrain = grainPlacement.place(grain, size: size)
        } else {
            placedGrain = nil
        }
        return (canvas, placedGrain, pictureRect)
    }

    /// Whether a picture this shape covers its frame, trimmed by a pixel or two, instead of being padded. Crops land on
    /// whole pixels, so one made for the frame can miss its shape by nearly two pixels of its own, which would leave a
    /// thin line of fill. The sizes are the plan's, so a scaled preview makes the same choice as the export.
    static func coversFrame(_ crop: CGSize, in frame: CGSize) -> Bool {
        guard crop.width > 0, crop.height > 0, frame.width > 0, frame.height > 0 else { return false }
        let across = frame.width / crop.width, down = frame.height / crop.height
        let widthError = abs(frame.width - crop.width * down), heightError = abs(frame.height - crop.height * across)
        return min(widthError, heightError) <= 2 * max(1, min(across, down))
    }

    /// Scales the picture to cover the frame, centred and trimmed to it.
    fileprivate static func coverPlacement(_ graded: CIImage, size: CGSize) -> CIImage {
        let extent = graded.extent
        let bounds = CGRect(origin: .zero, size: size)
        let scale = max(size.width / extent.width, size.height / extent.height)
        let tx = (size.width - extent.width * scale) / 2
        let ty = (size.height - extent.height * scale) / 2
        let aligned = extent.origin == .zero ? graded
            : graded.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let clamped = aligned.clampedToExtent()
        let scaled: CIImage
        if scale < 1 {
            scaled = clamped.applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": Double(scale),
                "inputAspectRatio": 1.0,
            ]).transformed(by: CGAffineTransform(translationX: tx, y: ty))
        } else {
            scaled = clamped.transformed(by: CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
        }
        return scaled.cropped(to: bounds)
    }

    public static let defaultMatteWidth = 0.04
    public static let defaultMatteColor = "ffffff"

    /// The matte border in pixels of `size`: a fraction of the short edge, on whole pixels.
    static func matteBorder(for size: CGSize, plan: Plan) -> CGFloat {
        let fraction = min(0.20, max(0, plan.matteWidth ?? defaultMatteWidth))
        return (min(size.width, size.height) * fraction).rounded()
    }

    /// The whole-pixel rectangle a picture of `source` size occupies when fitted inside `rect`.
    /// Callers should pass whole-pixel `rect` dimensions (as `PictureFit.deliveryFrame` supplies).
    /// The margins on opposite sides are equal, and a margin under half a pixel collapses to
    /// none, so the picture never leaves a partly covered row or column for the fill to show through.
    static func fittedRect(for source: CGSize, in rect: CGRect) -> CGRect? {
        guard source.width > 0, source.height > 0, source.width.isFinite, source.height.isFinite,
              rect.width >= 1, rect.height >= 1 else { return nil }
        let scale = min(rect.width / source.width, rect.height / source.height)
        func margin(_ available: CGFloat, _ wanted: CGFloat) -> CGFloat {
            min(max(0, ((available - wanted) / 2).rounded()), ((available - 1) / 2).rounded(.down))
        }
        return rect.insetBy(dx: margin(rect.width, source.width * scale),
                            dy: margin(rect.height, source.height * scale))
    }

    /// Resamples `image` to exactly fill its fitted rectangle, with Lanczos when shrinking. The
    /// picture's edge pixels are extended before resampling, so its border keeps full strength
    /// instead of fading into the fill.
    package static func fitted(_ image: CIImage, in rect: CGRect) -> CIImage? {
        let extent = image.extent
        guard !extent.isInfinite, let target = fittedRect(for: extent.size, in: rect) else { return nil }
        let scaleX = target.width / extent.width
        let scaleY = target.height / extent.height
        let clamped = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .clampedToExtent()
        let scaled = min(scaleX, scaleY) < 1
            ? clamped.applyingFilter("CILanczosScaleTransform", parameters: [
                "inputScale": Double(scaleY),
                "inputAspectRatio": Double(scaleX / scaleY),
            ])
            : clamped.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        return scaled.transformed(by: CGAffineTransform(translationX: target.minX, y: target.minY)).cropped(to: target)
    }

    /// What surrounds a fitted picture whose rectangle is `picture`. An opaque frame is padded with the fill. A
    /// transparent frame stays clear, except for a matte, which borders the picture in every format; inside the
    /// matte the picture keeps its own transparency.
    private static func surround(_ graded: CIImage, size: CGSize, plan: Plan, opaque: Bool, picture: CGRect) -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        if plan.fill == .matte {
            let matte = CIImage(color: jpegBackground(plan.matteColor ?? defaultMatteColor))
            guard !opaque else { return matte.cropped(to: bounds) }
            let clear = CIImage(color: .clear).cropped(to: bounds)
            let strips = [
                CGRect(x: 0, y: 0, width: size.width, height: picture.minY),
                CGRect(x: 0, y: picture.maxY, width: size.width, height: size.height - picture.maxY),
                CGRect(x: 0, y: picture.minY, width: picture.minX, height: picture.height),
                CGRect(x: picture.maxX, y: picture.minY, width: size.width - picture.maxX, height: picture.height),
            ].filter { $0.width > 0 && $0.height > 0 }
            return strips.reduce(clear) { matte.cropped(to: $1).composited(over: $0) }.cropped(to: bounds)
        }
        guard opaque else { return CIImage(color: .clear).cropped(to: bounds) }
        // The JPEG background shows through transparent pixels of the picture; the fill colour pads around it.
        let inside = CIImage(color: jpegBackground(plan.jpegBackground)).cropped(to: picture)
        let padding = CIImage(color: jpegBackground(plan.fillColor ?? plan.jpegBackground)).cropped(to: bounds)
        let backdrop = inside.composited(over: padding).cropped(to: bounds)
        switch plan.fill ?? .color {
        case .color, .matte:
            return backdrop
        case .blur:
            let extent = graded.extent
            guard !extent.isInfinite, extent.width > 0, extent.height > 0 else { return backdrop }
            // The same picture scaled to cover the frame. Its edges are extended before the blur,
            // so the frame edges stay as bright as the picture instead of fading toward black.
            let cover = max(size.width / extent.width, size.height / extent.height)
            let dx = (size.width - extent.width * cover) / 2 - extent.minX * cover
            let dy = (size.height - extent.height * cover) / 2 - extent.minY * cover
            let radius = max(1, max(size.width, size.height) * 0.04)
            let covered = graded.composited(over: CIImage(color: jpegBackground(plan.jpegBackground)).cropped(to: extent))
                .transformed(by: CGAffineTransform(a: cover, b: 0, c: 0, d: cover, tx: dx, ty: dy))
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: ["inputRadius": radius])
                .cropped(to: bounds)
            // Transparent pixels of the picture show the blurred surround, as the padding does.
            return CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0.35)).cropped(to: bounds)
                .composited(over: covered)
        }
    }

    private static func jpegBackground(_ value: String?) -> CIColor {
        guard let value, let hex = UInt32(value, radix: 16),
              let color = CGColor(colorSpace: GradeEngine.sRGB, components: [
                  CGFloat(hex >> 16) / 255, CGFloat((hex >> 8) & 0xff) / 255, CGFloat(hex & 0xff) / 255, 1,
              ]) else { return .black }
        return CIColor(cgColor: color)
    }

    static func gradeKeyword(_ grade: Grade) -> String {
        let look = grade.look?.title ?? "Natural"
        let strength = String(format: "%.4g", locale: Locale(identifier: "en_US_POSIX"), grade.strength)
        var keyword = "Lutty | Look=\(look) | Strength=\(strength) | Auto=\(grade.autoMode.title) | Input=\(grade.input.title)"
        // The built-in rendering only shapes log sources without a technical input LUT.
        if grade.rendersScene { keyword += " | Rendering=\(grade.rendering.title)" }
        return keyword
    }
}

extension ProductionExport {
    struct Configuration {
        enum PrintOrientation: String {
            case auto, landscape, portrait
        }

        let requestedID: String
        let id: String
        let isVideoSource: Bool
        var outputsVideo: Bool { isVideoSource && id != "poster-frame" }
        private(set) var extensions: [String]
        private(set) var delivery: DeliveryBudget.Request
        private let source: URL
        var fixedSize: CGSize?
        var autoOrientFixedSize = false
        var printOrientation = PrintOrientation.auto
        var longEdge: Int?
        var maxLongEdge: Int?
        var targetAspect: Double?
        var posterTime: Double?
        var videoCodec: String?
        var videoBitrate: Int?
        var audioBitrate: Int?
        var jpegQuality: Double?
        var jpegBackground: String?
        var fill: FillMode?
        var matteWidth: Double?
        var matteColor: String?
        var fillColor: String?
        var acceptedRates: [FrameRate]?
        var dynamicRange = DynamicRange.sdr
        var stillColorSpace = StillColorSpace.sRGB
        var pngBitDepth = 8
        var tiffBitDepth = 16
        var heifBitDepth = 8
        var tiffCompression: Int?
        var stillHDR = false
        var dpi: Int?
        var includeMetadata = true
        var stripGPS = false
        var viewingTransform = ViewingTransform.standard
        var complexityProbe = true
        var autoFit8MB = false
        var carouselSlides: Int?
        var carouselAlign = 0.0
        /// Video exports track untracked smart masks before encoding by default so a masked grade
        /// follows movement instead of silently holding one frame's matte (Plan 15 C1).
        var autoTrackMasks = true
        var frameProcessing = ExportFrameProcessing()
        var allowModelDownload = false

        init(source: URL, preset: String, settings: [String: String]) throws {
            self.source = source
            requestedID = preset
            isVideoSource = GradeEngine.isVideo(source)
            guard isVideoSource || GradeEngine.isStill(source) else {
                throw LuttyError.message("Unsupported export source format.")
            }
            let isVideo = isVideoSource
            var settings = settings
            var userSavedPreset: UserExportPreset?
            if preset.hasPrefix(UserExportPreset.idPrefix) {
                try UserExportPresetStore.shared.checkReadable()
                guard let saved = UserExportPresetStore.shared.preset(id: preset) else {
                    throw LuttyError.message("Unknown export preset \(preset).")
                }
                userSavedPreset = saved
                var merged = saved.settings
                for (key, value) in settings {
                    merged[key] = value
                }
                settings = merged
                id = saved.basePreset
                includeMetadata = saved.includeMetadata
                stripGPS = !saved.includeLocation
            } else {
                id = preset
            }
            delivery = try DeliveryBudget.Request(reading: &settings)
            if id != "prototype" {
                if let rawFill = settings.removeValue(forKey: "fill") {
                    guard let mode = FillMode(rawValue: rawFill.lowercased()) else {
                        throw LuttyError.message("Export fill must be color, blur, or matte.")
                    }
                    fill = mode
                }
                if let rawWidth = settings.removeValue(forKey: "matteWidth") {
                    guard let width = Double(rawWidth), width.isFinite, (0...0.2).contains(width) else {
                        throw LuttyError.message("Matte border width must be between 0 and 0.2.")
                    }
                    matteWidth = width
                }
                if let rawColor = settings.removeValue(forKey: "matteColor") {
                    matteColor = try Self.hexColor(rawColor, label: "Matte colour")
                }
                if let probe = settings.removeValue(forKey: "complexityProbe") {
                    guard ["on", "off"].contains(probe.lowercased()) else {
                        throw LuttyError.message("Complexity probe must be on or off.")
                    }
                    complexityProbe = probe.lowercased() == "on"
                }
                if let rawColor = settings.removeValue(forKey: "fillColor") {
                    fillColor = try Self.hexColor(rawColor, label: "Fill colour")
                }
                if let rawAutoTrack = settings.removeValue(forKey: "autoTrackMasks") {
                    autoTrackMasks = try Self.parseBoolFlag(rawAutoTrack, label: "autoTrackMasks")
                }
                if let rawDPI = settings.removeValue(forKey: "dpi") {
                    guard let value = Int(rawDPI), (1...2400).contains(value) else {
                        throw LuttyError.message("DPI must be an integer between 1 and 2400.")
                    }
                    dpi = value
                }
                if let rawMeta = settings.removeValue(forKey: "includeMetadata") {
                    includeMetadata = try Self.parseBoolFlag(rawMeta, label: "includeMetadata")
                }
                if let rawStripGPS = settings.removeValue(forKey: "stripGPS") {
                    stripGPS = try Self.parseBoolFlag(rawStripGPS, label: "stripGPS")
                }
                if let rawFrameRateMode = settings.removeValue(forKey: "frameRateMode") {
                    guard let mode = FrameRateConversionMode(rawValue: rawFrameRateMode.lowercased()) else {
                        throw LuttyError.message("Frame rate mode must be cadence or optical-flow.")
                    }
                    frameProcessing.frameRateMode = mode
                }
                if let rawTargetFPS = settings.removeValue(forKey: "targetFps") {
                    let trimmed = rawTargetFPS.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed.lowercased() == "source" {
                        frameProcessing.targetFrameRate = nil
                    } else if let numeric = Double(trimmed),
                              let matched = FrameRate.closestMatch(
                                  to: numeric,
                                  in: [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]
                              ) {
                        frameProcessing.targetFrameRate = matched
                    } else {
                        throw LuttyError.message("Target frame rate must be source, 23.976, 24, 25, 29.97, 30, 50, 59.94, or 60.")
                    }
                }
                if let rawEnhanceResolution = settings.removeValue(forKey: "enhanceResolution") {
                    frameProcessing.enhanceResolution = try Self.parseBoolFlag(rawEnhanceResolution, label: "enhanceResolution")
                }
                if let rawQuality = settings.removeValue(forKey: "frameProcessingQuality") {
                    guard let quality = FrameProcessingQuality(rawValue: rawQuality.lowercased()) else {
                        throw LuttyError.message("Frame processing quality must be balanced or high.")
                    }
                    frameProcessing.quality = quality
                }
                if let rawAllowModelDownload = settings.removeValue(forKey: "allowModelDownload") {
                    allowModelDownload = try Self.parseBoolFlag(rawAllowModelDownload, label: "allowModelDownload")
                }
            }
            if let userSavedPreset, userSavedPreset.mediaKind != (isVideo ? .video : .photo) {
                extensions = []
                return
            }
            switch id {
            case "prototype":
                try Self.checkKeys(settings, allowed: [])
                guard !delivery.hasOptions else {
                    throw LuttyError.message("Target-size and audio settings require a production export preset.")
                }
                extensions = isVideo ? ["mp4"] : ["jpg"]
                if isVideo { videoCodec = "h264"; videoBitrate = 8_000_000 }
                else { jpegQuality = 0.9 }
            case ExportPresetCatalog.originalID:
                try Self.checkKeys(settings, allowed: ["quality", "jpegQuality"])
                extensions = isVideo ? ["mp4"] : ["jpg"]
                videoCodec = "h264"
                jpegQuality = try Self.parseStillQuality(settings, default: 0.92, range: 0.1...1.0, label: "JPEG quality")
            case "instagram-feed":
                try Self.checkKeys(settings, allowed: ["autoFit8MB", "carouselSlides", "carouselAlign"])
                carouselSlides = try Self.parseCarouselSlides(settings["carouselSlides"])
                carouselAlign = try Self.parseCarouselAlign(settings["carouselAlign"])
                if carouselSlides != nil, isVideo {
                    throw LuttyError.message("Carousel split is available for still images only.")
                }
                let wantsAutoFit = try Self.parseAutoFit8MB(settings["autoFit8MB"])
                if wantsAutoFit, !isVideo, delivery.targetBytes == nil {
                    autoFit8MB = true
                    delivery = delivery.withTargetBytes(InstagramPreflight.stillAutoFitTargetBytes)
                }
                extensions = isVideo ? ["mp4"] : ["jpg"]
                fixedSize = CGSize(width: 1080, height: 1350)
                videoCodec = "h264"
                videoBitrate = 8_000_000
                audioBitrate = 160_000
                jpegQuality = 0.85
                acceptedRates = [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30]
            case "instagram-portrait":
                try Self.checkKeys(settings, allowed: ["autoFit8MB", "carouselSlides", "carouselAlign"])
                carouselSlides = try Self.parseCarouselSlides(settings["carouselSlides"])
                carouselAlign = try Self.parseCarouselAlign(settings["carouselAlign"])
                if carouselSlides != nil, isVideo {
                    throw LuttyError.message("Carousel split is available for still images only.")
                }
                let wantsAutoFit = try Self.parseAutoFit8MB(settings["autoFit8MB"])
                if wantsAutoFit, !isVideo, delivery.targetBytes == nil {
                    autoFit8MB = true
                    delivery = delivery.withTargetBytes(InstagramPreflight.stillAutoFitTargetBytes)
                }
                extensions = isVideo ? [] : ["jpg"]
                fixedSize = CGSize(width: 1080, height: 1440)
                jpegQuality = 0.85
            case "instagram-square":
                try Self.checkKeys(settings, allowed: ["autoFit8MB"])
                let wantsAutoFit = try Self.parseAutoFit8MB(settings["autoFit8MB"])
                if wantsAutoFit, !isVideo, delivery.targetBytes == nil {
                    autoFit8MB = true
                    delivery = delivery.withTargetBytes(InstagramPreflight.stillAutoFitTargetBytes)
                }
                extensions = isVideo ? [] : ["jpg"]
                fixedSize = CGSize(width: 1080, height: 1080)
                jpegQuality = 0.85
            case "instagram-reel":
                try Self.checkKeys(settings, allowed: ["codec", "dynamicRange"])
                extensions = isVideo ? ["mp4"] : []
                fixedSize = CGSize(width: 1080, height: 1920)
                dynamicRange = try DynamicRange(setting: settings["dynamicRange"])
                let defaultCodec = dynamicRange == .hlg ? MediaFormats.VideoCodec.hevc10.rawValue : "h264"
                let codec = try Self.codec(settings["codec"] ?? defaultCodec)
                guard [.h264, .hevc, .hevc10].contains(codec) else {
                    throw LuttyError.message("Instagram Reel uses h264, hevc, or hevc-10bit.")
                }
                guard dynamicRange == .sdr || codec == .hevc10 else {
                    throw LuttyError.message("HLG Instagram Reel export requires hevc-10bit.")
                }
                videoCodec = codec.rawValue
                videoBitrate = dynamicRange == .hlg ? 12_000_000 : 10_000_000
                audioBitrate = 160_000
                acceptedRates = [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]
            case "instagram-story":
                try Self.checkKeys(settings, allowed: ["autoFit8MB"])
                let wantsAutoFit = try Self.parseAutoFit8MB(settings["autoFit8MB"])
                if wantsAutoFit, !isVideo, delivery.targetBytes == nil {
                    autoFit8MB = true
                    delivery = delivery.withTargetBytes(InstagramPreflight.stillAutoFitTargetBytes)
                }
                extensions = isVideo ? ["mp4"] : ["jpg"]
                fixedSize = CGSize(width: 1080, height: 1920)
                videoCodec = "h264"
                videoBitrate = 10_000_000
                audioBitrate = 160_000
                jpegQuality = 0.85
                acceptedRates = [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30]
            case "vertical-hd":
                try Self.checkKeys(settings, allowed: ["codec", "dynamicRange"])
                extensions = isVideo ? ["mp4"] : []
                fixedSize = CGSize(width: 1080, height: 1920)
                dynamicRange = try DynamicRange(setting: settings["dynamicRange"])
                let defaultCodec = dynamicRange == .hlg ? MediaFormats.VideoCodec.hevc10.rawValue : "h264"
                let codec = try Self.codec(settings["codec"] ?? defaultCodec)
                guard [.h264, .hevc, .hevc10].contains(codec) else {
                    throw LuttyError.message("Vertical HD uses h264, hevc, or hevc-10bit.")
                }
                guard dynamicRange == .sdr || codec == .hevc10 else {
                    throw LuttyError.message("HLG Vertical HD export requires hevc-10bit.")
                }
                videoCodec = codec.rawValue
                videoBitrate = dynamicRange == .hlg ? 16_000_000 : 12_000_000
                audioBitrate = 160_000
                acceptedRates = [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]
            case "youtube-1080p", "youtube-4k":
                try Self.checkKeys(settings, allowed: ["codec", "dynamicRange"])
                extensions = isVideo ? ["mp4"] : []
                let uhd = id == "youtube-4k"
                fixedSize = uhd ? CGSize(width: 3840, height: 2160) : CGSize(width: 1920, height: 1080)
                dynamicRange = try DynamicRange(setting: settings["dynamicRange"])
                // YouTube ingests HEVC Main10, which avoids banding in graded gradients. H.264 remains selectable.
                let codec = try Self.codec(settings["codec"] ?? MediaFormats.VideoCodec.hevc10.rawValue)
                guard [.h264, .hevc, .hevc10].contains(codec) else {
                    throw LuttyError.message("YouTube uses h264, hevc, or hevc-10bit.")
                }
                guard dynamicRange == .sdr || codec.isTenBit else {
                    throw LuttyError.message("HLG export needs hevc-10bit or ProRes.")
                }
                videoCodec = codec.rawValue
                // YouTube's SDR guidance: 45 Mbps at 2160p, 8 Mbps at 1080p; HDR 56 and 10 Mbps.
                // High frame rates are raised in `resolve` once the output rate is known.
                videoBitrate = uhd ? (dynamicRange == .hlg ? 56_000_000 : 45_000_000)
                    : (dynamicRange == .hlg ? 10_000_000 : 8_000_000)
                audioBitrate = 320_000
                acceptedRates = uhd
                    ? [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30, .rate50, .ntsc59_94, .rate60]
                    : [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30]
            case "whatsapp", "whatsapp-480p":
                try Self.checkKeys(settings, allowed: [])
                let compact = id == "whatsapp-480p"
                extensions = isVideo ? ["mp4"] : (compact ? [] : ["jpg"])
                if isVideo {
                    longEdge = compact ? nil : 1280
                    videoCodec = "h264"
                    videoBitrate = compact ? 1_000_000 : 2_500_000
                    audioBitrate = compact ? 64_000 : 96_000
                    acceptedRates = [.ntsc23_976, .rate24, .rate25, .ntsc29_97, .rate30]
                } else if !compact {
                    maxLongEdge = 1600
                    jpegQuality = 0.82
                }
            case "social-wide":
                try Self.checkKeys(settings, allowed: ["quality", "jpegQuality"])
                extensions = isVideo ? [] : ["jpg"]
                maxLongEdge = 2048
                jpegQuality = try Self.parseStillQuality(settings, default: 0.88, range: 0.1...1.0, label: "Social JPEG quality")
            case "web-2048":
                try Self.checkKeys(settings, allowed: ["quality", "jpegQuality"])
                extensions = isVideo ? [] : ["jpg"]
                maxLongEdge = 2048
                jpegQuality = try Self.parseStillQuality(settings, default: 0.88, range: 0.1...1.0, label: "Web JPEG quality")
                dpi = dpi ?? 72
            case "web-email":
                try Self.checkKeys(settings, allowed: ["quality", "jpegQuality"])
                extensions = isVideo ? [] : ["jpg"]
                maxLongEdge = 1280
                jpegQuality = try Self.parseStillQuality(settings, default: 0.85, range: 0.1...1.0, label: "Email JPEG quality")
                dpi = dpi ?? 72
                if !isVideo, delivery.targetBytes == nil {
                    delivery = delivery.withTargetBytes(500_000)
                }
            case "portfolio-4k":
                try Self.checkKeys(settings, allowed: ["colorSpace", "quality", "jpegQuality", "format"])
                maxLongEdge = 3840
                stillColorSpace = try StillColorSpace(setting: settings["colorSpace"] ?? StillColorSpace.displayP3.rawValue)
                jpegQuality = try Self.parseStillQuality(settings, default: 0.92, range: 0.1...1.0, label: "Portfolio quality")
                if let rawFormat = settings["format"] {
                    explicitStillFormat = true
                    guard let selected = MediaFormats.StillFormat(name: rawFormat),
                          selected == .jpeg || selected == .heif else {
                        throw LuttyError.message("Portfolio 4K format must be JPEG or HEIF.")
                    }
                    extensions = isVideo ? [] : [selected.fileExtension]
                } else {
                    extensions = isVideo ? [] : ["jpg"]
                }
            case "png-alpha":
                try Self.checkKeys(settings, allowed: ["longEdge", "bitDepth", "colorSpace"])
                guard delivery.targetBytes == nil else {
                    throw LuttyError.message("PNG export is lossless. Choose JPEG or HEIF for a target-size image export.")
                }
                extensions = isVideo ? [] : ["png"]
                longEdge = try Self.integer(settings, "longEdge", range: 1...Int(Int32.max))
                stillColorSpace = try StillColorSpace(setting: settings["colorSpace"] ?? StillColorSpace.displayP3.rawValue)
                if let depth = settings["bitDepth"] {
                    guard depth == "8" || depth == "16" else {
                        throw LuttyError.message("PNG bit depth must be 8 or 16.")
                    }
                    pngBitDepth = Int(depth) ?? 8
                }
            case "print-4x6", "print-5x7", "print-8x10", "print-a4":
                try Self.checkKeys(settings, allowed: ["colorSpace", "orientation", "format", "bitDepth",
                                                       "quality", "jpegQuality", "compression"])
                autoOrientFixedSize = true
                dpi = dpi ?? 300
                stillColorSpace = try StillColorSpace(setting: settings["colorSpace"])
                printOrientation = try Self.parseOrientation(settings["orientation"])
                switch id {
                case "print-4x6": fixedSize = CGSize(width: 1800, height: 1200)
                case "print-5x7": fixedSize = CGSize(width: 2100, height: 1500)
                case "print-8x10": fixedSize = CGSize(width: 3000, height: 2400)
                default: fixedSize = CGSize(width: 3508, height: 2480)
                }
                let defaultFormat: MediaFormats.StillFormat = (id == "print-8x10" || id == "print-a4") ? .tiff : .jpeg
                if let rawFormat = settings["format"] {
                    explicitStillFormat = true
                    guard let selected = MediaFormats.StillFormat(name: rawFormat),
                          selected == .jpeg || selected == .tiff else {
                        throw LuttyError.message("Print format must be JPEG or TIFF.")
                    }
                    extensions = isVideo ? [] : [selected.fileExtension]
                } else {
                    extensions = isVideo ? [] : [defaultFormat.fileExtension]
                }
                jpegQuality = try Self.parseStillQuality(settings, default: 0.95, range: 0.1...1.0, label: "Print JPEG quality")
                if let depth = settings["bitDepth"] {
                    guard depth == "8" || depth == "16" else {
                        throw LuttyError.message("Print bit depth must be 8 or 16.")
                    }
                    guard depth == "8" || isVideo || extensions == ["tiff"] else {
                        throw LuttyError.message("16-bit print output requires TIFF.")
                    }
                    tiffBitDepth = Int(depth) ?? 16
                }
                if let rawCompression = settings["compression"] {
                    tiffCompression = try Self.parseTIFFCompression(rawCompression)
                }
            case "high-def-image":
                try Self.checkKeys(settings, allowed: ["colorSpace", "viewing"])
                extensions = isVideo ? [] : ["tiff", "jpg"]
                jpegQuality = 0.95
                stillColorSpace = try StillColorSpace(setting: settings["colorSpace"])
                viewingTransform = try Self.viewing(settings["viewing"])
                tiffCompression = 8
            case "archival-tiff":
                try Self.checkKeys(settings, allowed: ["bitDepth", "colorSpace", "compression", "viewing"])
                guard delivery.targetBytes == nil else {
                    throw LuttyError.message("Archival TIFF is lossless. Choose JPEG or HEIF for a target-size image export.")
                }
                extensions = isVideo ? [] : ["tiff"]
                stillColorSpace = try StillColorSpace(setting: settings["colorSpace"] ?? StillColorSpace.displayP3.rawValue)
                viewingTransform = try Self.viewing(settings["viewing"])
                if let depth = settings["bitDepth"] {
                    guard depth == "8" || depth == "16" else {
                        throw LuttyError.message("Archival TIFF bit depth must be 8 or 16.")
                    }
                    tiffBitDepth = Int(depth) ?? 16
                }
                tiffCompression = try Self.parseTIFFCompression(settings["compression"] ?? "lzw")
            case "hdr-heif":
                try Self.checkKeys(settings, allowed: ["colorSpace", "quality", "jpegQuality", "viewing"])
                extensions = isVideo ? [] : ["heic"]
                heifBitDepth = 10
                stillHDR = true
                stillColorSpace = try StillColorSpace(setting: settings["colorSpace"] ?? StillColorSpace.displayP3.rawValue)
                guard stillColorSpace == .displayP3 else {
                    throw LuttyError.message("HDR HEIF export requires Display P3 colour space.")
                }
                jpegQuality = try Self.parseStillQuality(settings, default: 0.9, range: 0.1...1.0, label: "HEIF quality")
                viewingTransform = try Self.viewing(settings["viewing"])
            case "high-def-video":
                try Self.checkKeys(settings, allowed: ["codec", "dynamicRange"])
                let codec = try Self.codec(settings["codec"] ?? "prores-422")
                guard codec == .proRes || codec == .hevc10 else {
                    throw LuttyError.message("High-def video uses prores-422 or hevc-10bit.")
                }
                videoCodec = codec.rawValue
                dynamicRange = try DynamicRange(setting: settings["dynamicRange"])
                extensions = isVideo ? ["mov"] : []
            case "poster-frame":
                try Self.checkKeys(settings, allowed: ["format", "longEdge", "aspect", "quality", "jpegQuality", "time"])
                longEdge = try Self.integer(settings, "longEdge", range: 1...Int(Int32.max))
                targetAspect = try Self.aspectRatio(settings["aspect"])
                if let rawTime = settings["time"] {
                    guard let value = Double(rawTime), value.isFinite, value >= 0 else {
                        throw LuttyError.message("Poster frame time must be a non-negative number of seconds.")
                    }
                    posterTime = value
                }
                if let format = settings["format"] {
                    guard let selected = MediaFormats.StillFormat(name: format), selected == .jpeg || selected == .png else {
                        throw LuttyError.message("Poster frame format must be JPEG or PNG.")
                    }
                    guard selected != .png || delivery.targetBytes == nil else {
                        throw LuttyError.message("PNG export is lossless. Choose JPEG for a target-size image export.")
                    }
                    extensions = [selected.fileExtension]
                } else {
                    extensions = ["jpg"]
                }
                jpegQuality = try Self.parseStillQuality(settings, default: 0.9, range: 0.1...1.0, label: "Poster frame JPEG quality")
                jpegBackground = "000000"
            case "custom-photo":
                try Self.checkKeys(settings, allowed: ["format", "longEdge", "aspect", "quality", "jpegQuality",
                                                       "jpegBackground", "colorSpace", "bitDepth", "hdr",
                                                       "compression", "viewing"])
                longEdge = try Self.integer(settings, "longEdge", range: 1...Int(Int32.max))
                targetAspect = try Self.aspectRatio(settings["aspect"])
                extensions = []
                try configureCustomStill(settings: settings, isVideo: isVideo)
            case "custom-video":
                try Self.checkKeys(settings, allowed: ["codec", "container", "longEdge", "maxLongEdge", "aspect",
                                                       "bitrate", "bitrateKbps", "dynamicRange"])
                longEdge = try Self.integer(settings, "longEdge", range: 1...Int(Int32.max))
                // Unlike `longEdge`, it leaves a smaller video as it is.
                maxLongEdge = try Self.integer(settings, "maxLongEdge", range: 1...Int(Int32.max))
                targetAspect = try Self.aspectRatio(settings["aspect"])
                extensions = []
                try configureCustomVideo(settings: settings, isVideo: isVideo)
            case "custom":
                // Batch settings can name both still and video options for mixed media.
                try Self.checkKeys(settings, allowed: ["codec", "container", "format", "longEdge", "aspect", "quality",
                                                        "jpegQuality", "jpegBackground", "bitrate", "bitrateKbps",
                                                        "dynamicRange", "colorSpace", "bitDepth", "hdr",
                                                        "compression", "viewing"])
                longEdge = try Self.integer(settings, "longEdge", range: 1...Int(Int32.max))
                targetAspect = try Self.aspectRatio(settings["aspect"])
                extensions = []
                if isVideo {
                    try configureCustomVideo(settings: settings, isVideo: true)
                } else {
                    try configureCustomStill(settings: settings, isVideo: false)
                }
            default:
                throw LuttyError.message("Unknown export preset \(preset).")
            }
            if let fixedSize { targetAspect = fixedSize.width / fixedSize.height }
            if delivery.targetBytes != nil, !extensions.isEmpty,
               !["custom", "custom-video"].contains(id) || !outputsVideo {
                // Social and messaging formats retain H.264 for compatibility; masters and Custom use HEVC.
                if outputsVideo {
                    videoCodec = dynamicRange == .hlg ? MediaFormats.VideoCodec.hevc10.rawValue
                        : ["instagram-feed", "instagram-story", "instagram-reel", "vertical-hd",
                           "youtube-1080p", "youtube-4k", "whatsapp", "whatsapp-480p"]
                            .contains(id) ? "h264" : "hevc"
                    extensions = ["mp4"]
                } else if extensions != ["heic"] {
                    extensions = ["jpg"]
                }
            }
        }

        private mutating func configureCustomVideo(settings: [String: String], isVideo: Bool) throws {
            dynamicRange = try DynamicRange(setting: settings["dynamicRange"])
            let defaultCodec = dynamicRange == .hlg ? MediaFormats.VideoCodec.hevc10.rawValue
                : (delivery.targetBytes == nil ? "h264" : "hevc")
            let codec = try Self.codec(settings["codec"] ?? defaultCodec)
            guard dynamicRange == .sdr || codec.isTenBit else {
                throw LuttyError.message("HLG export needs hevc-10bit or ProRes.")
            }
            let selectedContainer = settings["container"]?.lowercased() ?? (codec.isProRes ? "mov" : "mp4")
            guard let container = MediaFormats.VideoContainer(rawValue: selectedContainer) else {
                throw LuttyError.message("Custom video container must be MP4, MOV, or MKV.")
            }
            guard codec.supports(container) else {
                throw LuttyError.message("ProRes requires a MOV container.")
            }
            guard !codec.isProRes || delivery.targetBytes == nil else {
                throw LuttyError.message("Choose H.264 or HEVC for a target-size video export.")
            }
            let bps = try Self.integer(settings, "bitrate", range: 1...Int(Int32.max))
            let kbps = try Self.integer(settings, "bitrateKbps", range: 1...Int(Int32.max) / 1000)
            guard bps == nil || kbps == nil else {
                throw LuttyError.message("Choose one custom bitrate setting.")
            }
            guard !codec.isProRes || (bps == nil && kbps == nil) else {
                throw LuttyError.message("Custom ProRes uses the bitrate of its selected profile.")
            }
            videoCodec = codec.rawValue
            videoBitrate = bps ?? kbps.map { $0 * 1000 }
            if !codec.isProRes {
                videoBitrate = videoBitrate ?? 8_000_000
                audioBitrate = 160_000
            }
            extensions = isVideo ? [container.rawValue] : []
            explicitVideoContainer = settings["container"] != nil
        }

        private mutating func configureCustomStill(settings: [String: String], isVideo: Bool) throws {
            let selectedFormat: MediaFormats.StillFormat
            if let format = settings["format"] {
                explicitStillFormat = true
                guard let parsed = MediaFormats.StillFormat(name: format) else {
                    throw LuttyError.message("Custom still format must be JPEG, HEIF, PNG, or TIFF.")
                }
                guard parsed != .png || delivery.targetBytes == nil else {
                    throw LuttyError.message("PNG export is lossless. Choose JPEG or HEIF for a target-size image export.")
                }
                selectedFormat = parsed
            } else {
                selectedFormat = .jpeg
            }
            extensions = isVideo ? [] : [selectedFormat.fileExtension]
            jpegQuality = try Self.parseStillQuality(settings, default: 0.9, range: 0...1, label: "Custom JPEG quality")
            jpegBackground = try Self.hexColor(settings["jpegBackground"] ?? "000000", label: "JPEG background")
            viewingTransform = try Self.viewing(settings["viewing"])
            if let rawHDR = settings["hdr"] {
                let wantsHDR = try Self.parseBoolFlag(rawHDR, label: "hdr")
                if wantsHDR {
                    guard selectedFormat == .heif else {
                        throw LuttyError.message("HDR still export requires HEIF format.")
                    }
                    stillHDR = true
                    heifBitDepth = 10
                }
            }
            stillColorSpace = try StillColorSpace(setting: settings["colorSpace"] ?? (stillHDR ? StillColorSpace.displayP3.rawValue : nil))
            if stillHDR {
                guard stillColorSpace == .displayP3 else {
                    throw LuttyError.message("HDR HEIF export requires Display P3 colour space.")
                }
            }
            if let depth = settings["bitDepth"] {
                switch depth {
                case "8":
                    guard !stillHDR else {
                        throw LuttyError.message("HDR HEIF requires 10-bit depth.")
                    }
                    pngBitDepth = 8
                    tiffBitDepth = 8
                    heifBitDepth = 8
                case "10":
                    guard selectedFormat == .heif else {
                        throw LuttyError.message("10-bit still output needs HEIF.")
                    }
                    heifBitDepth = 10
                case "16":
                    guard selectedFormat == .png || selectedFormat == .tiff else {
                        throw LuttyError.message("16-bit output needs PNG or TIFF.")
                    }
                    pngBitDepth = 16
                    tiffBitDepth = 16
                default:
                    throw LuttyError.message("Still bit depth must be 8, 10, or 16.")
                }
            }
            if let rawCompression = settings["compression"] {
                tiffCompression = try Self.parseTIFFCompression(rawCompression)
            }
        }

        func checkRetimedDelivery(_ timeline: TimelineEdits, ext: String) throws {
            // Retimed MKV input/output and target-size delivery are supported on the native pipeline.
            _ = (timeline, ext)
        }

        func checkDestination(_ url: URL) throws -> String {
            let ext = url.pathExtension.lowercased()
            let normalized = Self.normalizedExtension(ext)
            let customStill = (id == "custom" || id == "custom-photo") && !outputsVideo && !extensions.isEmpty
                && !explicitStillFormat && delivery.targetBytes == nil
                && ["jpg", "heic", "png", "tiff"].contains(normalized)
            let printAlt = ["print-4x6", "print-5x7", "print-8x10", "print-a4"].contains(id)
                && !outputsVideo && !extensions.isEmpty
                && !explicitStillFormat && delivery.targetBytes == nil
                && ["jpg", "tiff"].contains(normalized)
            let portfolioHEIC = id == "portfolio-4k" && !outputsVideo && !extensions.isEmpty
                && !explicitStillFormat && ["jpg", "heic"].contains(normalized)
            let hevcMP4 = id == "high-def-video" && videoCodec == "hevc-10bit" && normalized == "mp4" && outputsVideo
            let budgetMOV = delivery.targetBytes != nil && outputsVideo && extensions.contains("mp4") && normalized == "mov"
                && !explicitVideoContainer
            guard url.isFileURL,
                  extensions.contains(normalized) || customStill || printAlt || portfolioHEIC || hevcMP4 || budgetMOV else {
                throw LuttyError.message("This destination format is unavailable for \(requestedID) and the source media type.")
            }
            if normalized == "mkv" { _ = try FFmpegTools() }
            return ext
        }

        private var explicitStillFormat = false
        private var explicitVideoContainer = false

        /// Runs the constant-quality probe for a target-size video, or returns nil.
        func contentComplexity(source: URL, video: ExportVideoSource, grade: Grade) async -> Double? {
            guard outputsVideo, complexityProbe, delivery.targetBytes != nil, id != "prototype" else { return nil }
            let efficient = videoCodec.flatMap(MediaFormats.VideoCodec.init(rawValue:))?.isHEVC == true
            guard let measured = await ContentComplexity.multiplier(source: source, timeline: grade.timeline,
                                                                    asset: video.asset, efficientCodec: efficient) else {
                return nil
            }
            // The probe sees flat log signal; the rendering adds contrast, so never plan log below typical.
            return grade.input.isLog ? max(1, measured) : measured
        }

        /// True when Fill Frame should place the crop around people: an uncropped photo on a fixed-frame Instagram
        /// preset with no carousel split and no matching saved crop variant.
        func needsCropSubjects(grade: Grade, aspect: String, bounds: CGRect) -> Bool {
            guard !isVideoSource, !outputsVideo, carouselSlides == nil,
                  aspect == "set",
                  ExportPresetCatalog.defaultsToFillFrameForPhoto(id),
                  let effectiveTargetAspect = targetAspect else { return false }
            if let variant = grade.cropVariant(matchingAspect: effectiveTargetAspect) {
                let framing = grade.framing(in: bounds)
                let saved = framing.pixels(framing.fit(variant))
                if saved.width > 0, saved.height > 0 {
                    let drift = abs(saved.width / saved.height - effectiveTargetAspect) / effectiveTargetAspect
                    if drift <= 0.1 { return false }
                }
            }
            if grade.crop != .original { return false }
            if let rect = grade.cropRectangle, CropGeometry.isValid(rect) {
                var uncropped = grade
                uncropped.crop = .original
                uncropped.customCropRatio = nil
                uncropped.cropRectangle = nil
                let defaultRect = uncropped.normalizedCrop(for: bounds.size)
                let isDefault = abs(rect.minX - defaultRect.minX) < 1e-4
                    && abs(rect.minY - defaultRect.minY) < 1e-4
                    && abs(rect.width - defaultRect.width) < 1e-4
                    && abs(rect.height - defaultRect.height) < 1e-4
                if !isDefault { return false }
            }
            return true
        }

        func resolve(bounds: CGRect, grade: Grade, aspect: String, ext: String, duration: Double? = nil,
                     fps: Double? = nil, audioTrackCount: Int = 0, planningBytes: Int64? = nil,
                     imageScale: Double = 1, qualityCap: Double = 1, sourceWarnings: [String] = [],
                     frameDuration: CMTime? = nil, contentComplexity: Double? = nil,
                     sourceIsHDR: Bool = false, estimatedStillBytesOverride: Int64? = nil,
                     stabilisationTrack: StabilisationMotionTrack? = nil,
                     onStabilisationSolved: ((StabilisationSolution) -> Void)? = nil,
                     cropSubjects: CropSubjects? = nil) throws -> Plan {
            let isVideo = outputsVideo
            let framing = grade.framing(in: bounds)
            let canvas = framing.canvas
            var resolvedFixedSize = fixedSize
            var effectiveTargetAspect = targetAspect
            if !isVideo, autoOrientFixedSize, let base = fixedSize {
                let baseCrop = grade.cropBounds(in: bounds)
                let long = max(base.width, base.height)
                let short = min(base.width, base.height)
                let portrait = printOrientation == .portrait
                    || (printOrientation == .auto && baseCrop.height > baseCrop.width)
                let oriented = portrait ? CGSize(width: short, height: long) : CGSize(width: long, height: short)
                resolvedFixedSize = oriented
                effectiveTargetAspect = oriented.width / oriented.height
            }
            var carouselSplit: CarouselSplitPlan?
            var crop: CGRect
            var croppedAroundPeople = false
            if !isVideo, let slideCount = carouselSlides, let baseSize = resolvedFixedSize {
                let userCrop = grade.cropBounds(in: bounds)
                guard userCrop.width > 0, userCrop.height > 0 else { throw LuttyError.message("Export crop is empty.") }
                let split = try CarouselSplitPlan.resolve(
                    croppedSize: userCrop.size,
                    slideCount: slideCount,
                    slideWidth: Int(baseSize.width.rounded()),
                    slideHeight: Int(baseSize.height.rounded()),
                    alignment: carouselAlign
                )
                carouselSplit = split
                crop = CGRect(
                    x: userCrop.minX + split.stripRect.minX,
                    y: userCrop.minY + split.stripRect.minY,
                    width: split.stripRect.width,
                    height: split.stripRect.height
                )
            } else {
                var trims = aspect == "set" && effectiveTargetAspect != nil
                crop = grade.cropBounds(in: bounds)
                let sourceCrop = crop
                var usedSavedCrop = false
                var usedPeopleCrop = false
                if aspect == "set", let effectiveTargetAspect, let variant = grade.cropVariant(matchingAspect: effectiveTargetAspect) {
                    // A saved crop is normalized to the canvas it was drawn on. If the geometry has changed since,
                    // its shape has drifted from the ratio it was saved for: trim a small drift like any other
                    // crop, and pass over a saved crop that no longer resembles its ratio at all.
                    let saved = framing.pixels(framing.fit(variant))
                    let drift = abs(saved.width / saved.height - effectiveTargetAspect) / effectiveTargetAspect
                    if drift <= 0.1 {
                        crop = saved
                        trims = drift > 0.005
                        usedSavedCrop = true
                    }
                }
                if !usedSavedCrop,
                   let effectiveTargetAspect,
                   let cropSubjects,
                   needsCropSubjects(grade: grade, aspect: aspect, bounds: bounds) {
                    let peopleArea = cropSubjects.crop(aspect: effectiveTargetAspect)
                    if CropGeometry.isValid(peopleArea) {
                        crop = framing.pixels(framing.fit(peopleArea))
                        // Keep `trims` on so any tiny RAW-vs-thumbnail shape difference is trimmed around the crop's
                        // centre and Fill Frame always satisfies `coversFrame` without thin black bars.
                        trims = true
                        usedPeopleCrop = !cropSubjects.heads.isEmpty
                    }
                }
                if trims, let effectiveTargetAspect {
                    let width = min(crop.width, crop.height * effectiveTargetAspect).rounded(.down)
                    let height = min(crop.height, crop.width / effectiveTargetAspect).rounded(.down)
                    crop = CGRect(x: (crop.midX - width / 2).rounded(.down), y: (crop.midY - height / 2).rounded(.down),
                                  width: width, height: height)
                }
                if usedPeopleCrop {
                    let beforeArea = sourceCrop.width * sourceCrop.height
                    let afterArea = crop.width * crop.height
                    croppedAroundPeople = beforeArea > 0 && (beforeArea - afterArea) / beforeArea > 0.015
                }
            }
            guard crop.width > 0, crop.height > 0 else { throw LuttyError.message("Export crop is empty.") }

            var size: CGSize
            if let carouselSplit {
                size = CGSize(width: carouselSplit.stripWidth, height: carouselSplit.stripHeight)
            } else if let resolvedFixedSize {
                size = resolvedFixedSize
            } else if let effectiveTargetAspect {
                let edge = CGFloat(longEdge ?? Int(max(crop.width, crop.height)))
                size = CGSize(width: edge * min(1, effectiveTargetAspect), height: edge * min(1, 1 / effectiveTargetAspect))
            } else {
                let scale: CGFloat
                if isVideo && id == "prototype" {
                    scale = min(1, 1920 / crop.width, 1080 / crop.height)
                } else if id == "whatsapp-480p" {
                    scale = min(1, 854 / max(crop.width, crop.height), 480 / min(crop.width, crop.height))
                } else if let maxLongEdge {
                    scale = min(1, CGFloat(maxLongEdge) / max(crop.width, crop.height))
                } else if let longEdge {
                    let ratio = CGFloat(longEdge) / max(crop.width, crop.height)
                    scale = ratio
                } else {
                    scale = 1
                }
                size = CGSize(width: crop.width * scale, height: crop.height * scale)
            }
            guard size.width.isFinite, size.height.isFinite, min(size.width, size.height) > 0,
                  max(size.width, size.height) <= CGFloat(Int32.max) else {
                throw LuttyError.message("Export dimensions are out of range.")
            }
            let effectiveFPS = grade.timeline.conformedFrameRate?.value ?? fps
            let effectiveFrameDuration = grade.timeline.conformedFrameRate?.frameDuration ?? frameDuration
            let resolvedRate = effectiveFPS.map {
                FrameRate.resolve(sourceFPS: $0, acceptedRates: acceptedRates, frameDuration: effectiveFrameDuration)
            }
            var outputRate = resolvedRate?.rate
            var regridsFrameRate = resolvedRate?.regrids ?? false
            var targetFrameRateWarning: String?
            if isVideo, let target = frameProcessing.targetFrameRate {
                let sourceRate = effectiveFPS.map {
                    FrameRate.resolve(sourceFPS: $0, acceptedRates: nil, frameDuration: effectiveFrameDuration).rate
                }
                let allowed = acceptedRates.map { $0.contains(target) } ?? true
                if allowed {
                    outputRate = target
                    regridsFrameRate = sourceRate.map { target != $0 } ?? true
                } else {
                    let targetLabel = ProductionExport.formatPOSIXDecimal(target.value, maxFractionDigits: 3)
                    let fallbackLabel = outputRate.map {
                        "\(ProductionExport.formatPOSIXDecimal($0.value, maxFractionDigits: 3)) fps"
                    } ?? "the source frame rate"
                    targetFrameRateWarning = "Target frame rate \(targetLabel) fps is not supported by this preset; using \(fallbackLabel)."
                }
            }
            let outputDuration = id == "prototype" ? duration.map { min(3, $0) } : duration
            var bitrate = isVideo ? videoBitrate : nil
            let hasAudio = audioTrackCount > 0 && id != "prototype" && delivery.audio != .none
            var audioMode: DeliveryBudget.Audio = hasAudio ? delivery.audio : .none
            var aac = hasAudio ? (delivery.audioKbps.map { $0 * 1000 } ?? audioBitrate
                ?? (ext != "mov" ? 320_000 : nil)) : nil
            if audioMode == .mono, let rate = aac { aac = min(160_000, rate) }
            var estimatedBytes: Int64?
            var warnings = sourceWarnings
            if let targetFrameRateWarning {
                warnings.append(targetFrameRateWarning)
            }
            if ext == "mkv" {
                warnings.append("MKV export needs temporary disk space for the encoded MP4 and the final MKV.")
            }
            for overlay in grade.textOverlays where overlay.enabled && !overlay.content.isEmpty && overlay.usesFallbackFont {
                warnings.append("Text overlay font \"\(overlay.fontName)\" is unavailable; using \(overlay.resolvedFontName).")
            }
            var compressionRatio: Double?
            var qualityLoss: DeliveryBudget.QualityLoss?
            var stillQuality = jpegQuality
            if let target = delivery.targetBytes {
                let sourceBytes = try ProductionExport.outputSize(source.resolvingSymlinksInPath())
                if isVideo, let outputDuration, let rate = outputRate {
                    func planned(efficientCodec: Bool) throws -> DeliveryBudget.VideoPlan {
                        try delivery.video(size: size, frameRate: rate, duration: outputDuration,
                                           audioTrackCount: audioTrackCount, sourceBytes: sourceBytes,
                                           targetBytes: target, planningBytes: planningBytes ?? target,
                                           efficientCodec: efficientCodec, complexity: contentComplexity)
                    }
                    let codec = videoCodec.flatMap(MediaFormats.VideoCodec.init(rawValue:))
                    var result = try planned(efficientCodec: codec?.isHEVC == true)
                    // A picture still too large for H.264 exports as HEVC, so plan the size and rate for that.
                    if codec == .h264, !Self.fitsH264(width: Int(result.size.width), height: Int(result.size.height)) {
                        result = try planned(efficientCodec: true)
                    }
                    size = result.size
                    if result.frameRate != rate {
                        outputRate = result.frameRate
                        regridsFrameRate = true
                    }
                    bitrate = result.videoBitrate
                    audioMode = result.audioMode
                    aac = result.audioBitrate
                    estimatedBytes = result.estimatedBytes
                    compressionRatio = result.ratio
                    qualityLoss = result.loss
                    warnings += result.warnings
                } else if !isVideo {
                    if let carouselSplit {
                        let slideSize = CGSize(width: carouselSplit.slideWidth, height: carouselSplit.slideHeight)
                        let result = delivery.image(size: slideSize, sourceBytes: sourceBytes, targetBytes: target)
                        size = CGSize(width: carouselSplit.stripWidth, height: carouselSplit.stripHeight)
                        let presetCap = (autoFit8MB || (InstagramPreflight.isInstagramPreset(id) && target <= InstagramPreflight.stillCeilingBytes))
                            ? (jpegQuality ?? 1.0) : 1.0
                        stillQuality = min(result.quality, qualityCap, presetCap)
                        compressionRatio = result.ratio
                        qualityLoss = result.loss
                        warnings += result.warnings.filter { $0 != "The image may be resized to fit the target." }
                    } else {
                        let result = delivery.image(size: size, sourceBytes: sourceBytes, targetBytes: target)
                        size = CGSize(width: max(1, result.size.width * imageScale), height: max(1, result.size.height * imageScale))
                        let presetCap = (autoFit8MB || id == "web-email" || (InstagramPreflight.isInstagramPreset(id) && target <= InstagramPreflight.stillCeilingBytes))
                            ? (jpegQuality ?? 1.0) : 1.0
                        stillQuality = min(result.quality, qualityCap, presetCap)
                        compressionRatio = result.ratio
                        qualityLoss = result.loss
                        warnings += result.warnings
                    }
                }
            }
            let width: Int
            let height: Int
            if isVideo {
                let unscaled = abs(size.width - crop.width) < 0.5 && abs(size.height - crop.height) < 0.5
                if unscaled {
                    width = Int(crop.width.rounded(.down)) / 2 * 2
                    height = Int(crop.height.rounded(.down)) / 2 * 2
                    if width > 0, height > 0, (CGFloat(width) != crop.width || CGFloat(height) != crop.height) {
                        crop = CGRect(x: (crop.midX - CGFloat(width) / 2).rounded(.down),
                                      y: (crop.midY - CGFloat(height) / 2).rounded(.down),
                                      width: CGFloat(width), height: CGFloat(height))
                    }
                } else {
                    let maxWidth: Int? = if let resolvedFixedSize { Int(resolvedFixedSize.width.rounded(.down)) / 2 * 2 }
                        else if id == "whatsapp-480p" { crop.width >= crop.height ? 854 : 480 }
                        else if id == "prototype" { 1920 }
                        else if let longEdge, crop.width >= crop.height { max(2, longEdge / 2 * 2) }
                        else { nil }
                    let maxHeight: Int? = if let resolvedFixedSize { Int(resolvedFixedSize.height.rounded(.down)) / 2 * 2 }
                        else if id == "whatsapp-480p" { crop.height > crop.width ? 854 : 480 }
                        else if id == "prototype" { 1080 }
                        else if let longEdge, crop.height > crop.width { max(2, longEdge / 2 * 2) }
                        else { nil }
                    let pair = Self.evenDimensions(for: size, maxWidth: maxWidth, maxHeight: maxHeight)
                    width = pair.width
                    height = pair.height
                }
            } else {
                width = Int(size.width.rounded())
                height = Int(size.height.rounded())
            }
            guard width > 0, height > 0 else { throw LuttyError.message("Export dimensions are too small.") }
            let normalizedCrop = CarouselSplitPlan.clampedUnitRect(
                x: (crop.minX - canvas.minX) / canvas.width,
                y: (crop.minY - canvas.minY) / canvas.height,
                width: crop.width / canvas.width,
                height: crop.height / canvas.height
            )
            let effectiveStabilisationSolution: StabilisationSolution?
            if isVideoSource, grade.stabilisation.enabled {
                let gradeNormCrop = grade.normalizedCrop(for: bounds.size)
                let cropDiffers = !ProductionExport.normalizedCropMatches(normalizedCrop, gradeNormCrop)
                if let track = stabilisationTrack, (cropDiffers || grade.stabilisationSolution == nil) {
                    let solution = ProductionExport.solveStabilisation(
                        track: track,
                        grade: grade,
                        planNormalizedCrop: normalizedCrop,
                        sourceExtent: bounds
                    )
                    effectiveStabilisationSolution = solution
                    onStabilisationSolved?(solution)
                } else {
                    effectiveStabilisationSolution = grade.stabilisationSolution
                }
            } else {
                effectiveStabilisationSolution = nil
            }
            if isVideoSource, grade.stabilisation.enabled, let solution = effectiveStabilisationSolution,
               solution.minimumZoom > 1.001 {
                let effectiveWidth = Double(crop.width) / solution.minimumZoom
                let effectiveHeight = Double(crop.height) / solution.minimumZoom
                if effectiveWidth < 0.85 * Double(width) || effectiveHeight < 0.85 * Double(height) {
                    let zoomPercent = Int((solution.minimumZoom * 100).rounded())
                    let effW = max(1, Int(effectiveWidth.rounded()))
                    let effH = max(1, Int(effectiveHeight.rounded()))
                    warnings.append("Stabilisation zooms to \(zoomPercent)% (effective \(effW) × \(effH)); consider Enhance Resolution or lowering Strength.")
                }
            }

            let outputFPS = outputRate?.value
            if delivery.targetBytes == nil, id == "youtube-4k" || id == "youtube-1080p", let outputFPS, outputFPS > 31 {
                // YouTube's high-frame-rate guidance: 53–68 Mbps SDR and 66–85 Mbps HDR at 2160p48–60.
                bitrate = id == "youtube-4k" ? (dynamicRange == .hlg ? 80_000_000 : 60_000_000)
                    : (dynamicRange == .hlg ? 15_000_000 : 12_000_000)
            }
            if delivery.targetBytes == nil, id == "high-def-video", videoCodec == "hevc-10bit", let outputFPS {
                // The master-quality rate applies only without a size cap; a target keeps the budget's rate,
                // which its size estimate and each retry's smaller planning budget are computed from.
                let bitsPerSecond = (Double(width) * Double(height) * outputFPS * 0.5).rounded()
                guard (1...Double(Int32.max)).contains(bitsPerSecond) else {
                    throw LuttyError.message("High-def HEVC bitrate is out of range.")
                }
                bitrate = Int(bitsPerSecond)
            }
            var outputCodec = videoCodec
            if isVideo, outputCodec == MediaFormats.VideoCodec.h264.rawValue, !Self.fitsH264(width: width, height: height) {
                outputCodec = MediaFormats.VideoCodec.hevc.rawValue
                // Original picks the format itself. Anywhere else H.264 was asked for, so say why it isn't used.
                if id != ExportPresetCatalog.originalID {
                    warnings.append("This picture is too large for H.264, so it exports as HEVC.")
                }
            }
            if isVideo, id == ExportPresetCatalog.originalID, delivery.targetBytes == nil {
                bitrate = Self.originalVideoBitrate(width: width, height: height, framesPerSecond: outputFPS ?? 30)
            }
            if delivery.targetBytes == nil, ["whatsapp", "whatsapp-480p"].contains(id), let outputDuration, let average = bitrate {
                let limit = Double(ExportSummary.whatsAppVideoLimitBytes)
                let audioBitsPerSecond = Double(aac ?? 0) * Double(hasAudio ? audioTrackCount : 0)
                var estimate = outputDuration * (Double(average) + audioBitsPerSecond) / 8
                if estimate > limit {
                    let fallback = id == "whatsapp-480p" ? 500_000 : 1_200_000
                    bitrate = fallback
                    estimate = outputDuration * (Double(fallback) + audioBitsPerSecond) / 8
                    warnings.append("WhatsApp video bitrate reduced to \(Double(fallback) / 1_000_000) Mbps to target 16 MB.")
                }
                if estimate < Double(Int64.max) { estimatedBytes = Int64(estimate.rounded(.up)) }
            }
            let pixelBudget = isVideo ? 67_108_864 : 120_000_000
            guard width > 0, height > 0, width <= pixelBudget / height else {
                throw LuttyError.message("Export dimensions exceed the pixel budget for this format.")
            }
            let stillFormat = MediaFormats.StillFormat(name: ext) ?? .jpeg
            let keepsAlpha = !isVideo && stillFormat.preservesAlpha
            // Formats that keep transparency leave their padding transparent, so only a matte, which is a
            // border rather than padding, applies to them. Split carousel strips always fill exact tile bounds.
            let planFill = carouselSplit != nil ? nil : (fill == .color || (keepsAlpha && fill != .matte) ? nil : fill)
            let planFillColor = carouselSplit != nil ? nil : (planFill == nil && !keepsAlpha ? fillColor : nil)
            let estimatedStillForPreflight: Int64?
            if isVideo {
                estimatedStillForPreflight = nil
            } else if let override = estimatedStillBytesOverride {
                estimatedStillForPreflight = override
            } else if InstagramPreflight.isInstagramPreset(id) {
                let metadataBytes = includeMetadata ? InstagramPreflight.retainedStillMetadataBytes(at: source) : 0
                let estimateWidth = carouselSplit?.slideWidth ?? width
                let estimateHeight = carouselSplit?.slideHeight ?? height
                estimatedStillForPreflight = InstagramPreflight.estimateStillBytes(
                    width: estimateWidth,
                    height: estimateHeight,
                    jpegQuality: stillQuality ?? 0.85,
                    metadataBytes: metadataBytes
                )
            } else {
                estimatedStillForPreflight = nil
            }
            var preflight = InstagramPreflight.evaluate(
                preset: id,
                isVideo: isVideo,
                width: width,
                height: height,
                crop: crop,
                aspect: aspect,
                fill: planFill,
                duration: outputDuration,
                dynamicRange: isVideo ? dynamicRange : .sdr,
                sourceIsHDR: isVideo && sourceIsHDR,
                hasAudio: hasAudio,
                loudnessNormalized: grade.audio.normalizeLoudness,
                audioSilenced: grade.audio.silencesTrack,
                estimatedStillBytes: estimatedStillForPreflight,
                targetBytes: delivery.targetBytes
            )
            if isVideo,
               let sizeWarning = ExportSummary.oversizedVideoWarning(
                   presetID: id,
                   bytes: estimatedBytes,
                   targetBytes: delivery.targetBytes,
                   isEstimate: true
               ) {
                preflight.append(PreflightNotice(code: "whatsapp-size-limit", severity: .warning, message: sizeWarning))
            }
            if let carouselSplit {
                if !carouselSplit.warnings.isEmpty {
                    preflight.removeAll { $0.code == "source-upscale" }
                    for warning in carouselSplit.warnings {
                        preflight.append(PreflightNotice(code: "carousel-split-upscale", severity: .warning, message: warning))
                    }
                }
                preflight.removeAll { $0.code == "aspect-framing" }
            }
            warnings.append(contentsOf: preflight.filter { $0.severity == .warning }.map(\.message))
            let resolvedStillBitDepth: Int? = if isVideo {
                nil
            } else {
                switch stillFormat {
                case .jpeg: 8
                case .png: pngBitDepth
                case .tiff: tiffBitDepth
                case .heif: stillHDR ? 10 : heifBitDepth
                }
            }
            let planJPEGBackground: String? = if isVideo {
                nil
            } else if stillFormat == .jpeg {
                jpegBackground ?? "000000"
            } else if stillFormat == .heif {
                jpegBackground
            } else {
                nil
            }
            let resolvedFrameProcessing: ExportFrameProcessing?
            let resolvedFrameProcessingEstimate: FrameProcessingEstimate?
            if isVideo {
                // Quality alone still governs picture-level frame FX (motion blur), so a
                // non-default quality keeps the settings visible on the plan.
                let activeFrameProcessing = (frameProcessing.isDefault && frameProcessing.quality == .balanced)
                    ? nil : frameProcessing
                let temporalDenoiseActive = grade.picture.temporalNoiseReduction
                    && grade.picture.noiseReduction.isFinite && grade.picture.noiseReduction > 0
                let motionBlurActive = grade.picture.motionBlur.isFinite && grade.picture.motionBlur > 0
                resolvedFrameProcessing = activeFrameProcessing
                if activeFrameProcessing != nil || temporalDenoiseActive || motionBlurActive {
                    let frameCaps = FrameProcessingCapabilities.probe()
                    let frameProcessingTargetFPS = outputFPS
                    resolvedFrameProcessingEstimate = FrameProcessingEstimator.estimate(
                        frameProcessing: frameProcessing,
                        temporalDenoiseActive: temporalDenoiseActive,
                        motionBlurActive: motionBlurActive,
                        outputWidth: width,
                        outputHeight: height,
                        cropWidth: Double(crop.width),
                        cropHeight: Double(crop.height),
                        duration: outputDuration,
                        sourceFPS: effectiveFPS,
                        targetFPS: frameProcessingTargetFPS,
                        capabilities: frameCaps
                    )
                    if let activeFrameProcessing {
                        if activeFrameProcessing.frameRateMode == .opticalFlow,
                           let srcFPS = effectiveFPS, srcFPS.isFinite, srcFPS > 0,
                           let tgtFPS = frameProcessingTargetFPS, tgtFPS.isFinite, tgtFPS > 0,
                           abs(tgtFPS - srcFPS) > 0.01,
                           !frameCaps.frameRateConversion.available {
                            warnings.append("Optical-flow frame rate conversion is unavailable on this Mac; export will use frame blending.")
                        }
                        let upscaling = width > Int(crop.width.rounded()) || height > Int(crop.height.rounded())
                        if activeFrameProcessing.enhanceResolution, upscaling {
                            if !frameCaps.superResolution.available {
                                warnings.append("Resolution enhancement is unavailable on this Mac; export will use standard scaling.")
                            } else if frameCaps.superResolution.assetStatus != "ready" {
                                warnings.append("The Super Resolution model must be downloaded before export.")
                            }
                        }
                    }
                } else {
                    resolvedFrameProcessingEstimate = nil
                }
            } else {
                resolvedFrameProcessing = nil
                resolvedFrameProcessingEstimate = nil
            }
            return Plan(width: width, height: height, crop: crop, normalizedCrop: normalizedCrop,
                        codec: isVideo ? (outputCodec ?? "h264") : stillFormat.rawValue,
                        container: isVideo ? ext : stillFormat.rawValue,
                        backend: isVideo ? (ext == "mkv" ? "ffmpeg" : "avfoundation") : "imageio",
                        preservesAlpha: !isVideo && stillFormat.preservesAlpha,
                        jpegBackground: planJPEGBackground,
                        fill: planFill, matteWidth: planFill == .matte ? (matteWidth ?? ProductionExport.defaultMatteWidth) : nil,
                        matteColor: planFill == .matte ? (matteColor ?? ProductionExport.defaultMatteColor) : nil,
                        fillColor: planFillColor,
                        framesPerSecond: outputFPS, frameRate: outputRate, regridsFrameRate: regridsFrameRate,
                        duration: outputDuration, videoBitrate: bitrate,
                        audioBitrate: aac, audioMode: audioMode,
                        loudnessTarget: isVideo && audioMode != .none && grade.audio.normalizeLoudness
                            && !grade.audio.silencesTrack
                            ? grade.audio.resolvingLoudnessTarget(ProductionExport.defaultLoudnessTarget(forPreset: requestedID))
                                .loudnessTarget : nil,
                        jpegQuality: !isVideo && (stillFormat == .jpeg || stillFormat == .heif) ? stillQuality : nil,
                        estimatedBytes: estimatedBytes, targetBytes: delivery.targetBytes,
                        compressionRatio: compressionRatio, qualityLoss: qualityLoss, warnings: warnings,
                        preflight: preflight,
                        dynamicRange: isVideo ? dynamicRange : .sdr,
                        stillColorSpace: stillColorSpace,
                        stillBitDepth: resolvedStillBitDepth,
                        viewingTransform: isVideo ? .standard : viewingTransform,
                        dpi: isVideo ? nil : dpi,
                        includeMetadata: isVideo ? true : includeMetadata,
                        stripGPS: stripGPS,
                        tiffCompression: !isVideo && stillFormat == .tiff ? (tiffCompression ?? 8) : nil,
                        stillHDR: !isVideo && stillFormat == .heif && stillHDR,
                        contentComplexity: isVideo && delivery.targetBytes != nil ? contentComplexity : nil,
                        carouselSplit: carouselSplit,
                        frameProcessing: resolvedFrameProcessing,
                        frameProcessingEstimate: resolvedFrameProcessingEstimate,
                        croppedAroundPeople: croppedAroundPeople)
        }

        /// Whether an H.264 encoder takes frames this size. It stops at level 5.2, whose frames hold 36,864 macroblocks
        /// of 16 × 16 pixels (4096 × 2304), and at 4096 pixels a side.
        static func fitsH264(width: Int, height: Int) -> Bool {
            max(width, height) <= 4096 && ((width + 15) / 16) * ((height + 15) / 16) <= 36_864
        }

        /// Bits per second for the Original preset, which has no fixed frame size to choose one rate for:
        /// about 9 Mbps at 1080p30 and 37 Mbps at 2160p30, between 2 and 100 Mbps.
        static func originalVideoBitrate(width: Int, height: Int, framesPerSecond: Double) -> Int {
            let rate = framesPerSecond.isFinite && framesPerSecond > 0 ? framesPerSecond : 30
            let bits = Double(width) * Double(height) * rate * 0.15
            return Int(min(100_000_000, max(2_000_000, bits)).rounded())
        }

        private static func evenDimensions(for size: CGSize, maxWidth: Int?, maxHeight: Int?) -> (width: Int, height: Int) {
            func candidates(for value: CGFloat, limit: Int?) -> [Int] {
                let lower = Int(floor(value / 2)) * 2
                let upper = Int(ceil(value / 2)) * 2
                var values = Array(Set([lower, upper].filter { $0 >= 2 })).sorted()
                if let limit { values = values.filter { $0 <= limit } }
                if values.isEmpty {
                    let fallback = Int(value.rounded(.down)) / 2 * 2
                    return fallback >= 2 ? [fallback] : []
                }
                return values
            }
            let widths = candidates(for: size.width, limit: maxWidth)
            let heights = candidates(for: size.height, limit: maxHeight)
            guard !widths.isEmpty, !heights.isEmpty else {
                return (Int(size.width.rounded()) / 2 * 2, Int(size.height.rounded()) / 2 * 2)
            }
            let targetAspect = Double(size.width / size.height)
            var best = (width: widths[0], height: heights[0])
            var bestAspectError = Double.infinity
            var bestDistance = Double.infinity
            for w in widths {
                for h in heights {
                    let aspectError = abs(Double(w) / Double(h) - targetAspect) / max(targetAspect, 1e-9)
                    let distance = abs(Double(w) - Double(size.width)) + abs(Double(h) - Double(size.height))
                    if aspectError < bestAspectError - 1e-9 ||
                        (abs(aspectError - bestAspectError) <= 1e-9 && distance < bestDistance) {
                        best = (w, h)
                        bestAspectError = aspectError
                        bestDistance = distance
                    }
                }
            }
            return best
        }

        private static func hexColor(_ value: String, label: String) throws -> String {
            let hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
            guard hex.utf8.count == 6,
                  hex.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                throw LuttyError.message("\(label) must be a six-digit RGB colour.")
            }
            return hex.lowercased()
        }

        private static func normalizedExtension(_ ext: String) -> String {
            MediaFormats.StillFormat(name: ext)?.fileExtension ?? ext
        }

        private static func checkKeys(_ settings: [String: String], allowed: Set<String>) throws {
            if let key = settings.keys.sorted().first(where: { !allowed.contains($0) }) {
                throw LuttyError.message("Unsupported export setting \(key).")
            }
        }

        private static func integer(_ settings: [String: String], _ key: String,
                                    range: ClosedRange<Int>) throws -> Int? {
            guard let text = settings[key] else { return nil }
            guard let value = Int(text), range.contains(value) else {
                throw LuttyError.message("Invalid export value for \(key).")
            }
            return value
        }

        private static func aspectRatio(_ text: String?) throws -> Double? {
            guard let text, !["original", "free"].contains(text.lowercased()) else { return nil }
            let sides = text.split(separator: ":", omittingEmptySubsequences: false)
            guard sides.count == 2, let width = Double(sides[0]), let height = Double(sides[1]),
                  width.isFinite, height.isFinite, width > 0, height > 0,
                  (width / height).isFinite, width / height > 0 else {
                throw LuttyError.message("Custom aspect must be original, free, or WIDTH:HEIGHT.")
            }
            return width / height
        }

        private static func viewing(_ value: String?) throws -> ViewingTransform {
            guard let value else { return .standard }
            guard let transform = ViewingTransform(rawValue: value.lowercased()) else {
                throw LuttyError.message("Viewing transform must be standard or bt1886.")
            }
            return transform
        }

        private static func codec(_ name: String) throws -> MediaFormats.VideoCodec {
            guard let codec = MediaFormats.VideoCodec(name: name) else {
                throw LuttyError.message("Unsupported export codec \(name).")
            }
            return codec
        }

        private static func parseBoolFlag(_ value: String, label: String) throws -> Bool {
            guard let parsed = ProductionExport.parseBoolSetting(value) else {
                throw LuttyError.message("\(label) must be on or off.")
            }
            return parsed
        }

        private static func parseOrientation(_ value: String?) throws -> PrintOrientation {
            guard let value else { return .auto }
            guard let orientation = PrintOrientation(rawValue: value.lowercased()) else {
                throw LuttyError.message("Print orientation must be auto, landscape, or portrait.")
            }
            return orientation
        }

        private static func parseTIFFCompression(_ value: String) throws -> Int {
            switch value.lowercased() {
            case "lzw": return 5
            case "none": return 1
            case "deflate", "zip": return 8
            default:
                throw LuttyError.message("TIFF compression must be lzw, none, or deflate.")
            }
        }

        private static func parseStillQuality(
            _ settings: [String: String],
            default defaultValue: Double,
            range: ClosedRange<Double>,
            label: String
        ) throws -> Double {
            guard settings["quality"] == nil || settings["jpegQuality"] == nil else {
                throw LuttyError.message("Choose one \(label.lowercased()) setting.")
            }
            guard let raw = settings["quality"] ?? settings["jpegQuality"] else {
                return defaultValue
            }
            guard let value = Double(raw), value.isFinite, range.contains(value) else {
                throw LuttyError.message("\(label) must be between \(range.lowerBound) and \(range.upperBound).")
            }
            return value
        }

        private static func parseAutoFit8MB(_ value: String?) throws -> Bool {
            guard let value else { return false }
            guard let parsed = ProductionExport.parseBoolSetting(value) else {
                throw LuttyError.message("autoFit8MB must be on or off.")
            }
            return parsed
        }

        private static func parseCarouselSlides(_ value: String?) throws -> Int? {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            let lower = raw.lowercased()
            if lower == "off" || lower == "0" { return nil }
            guard let slides = Int(raw), CarouselSplitPlan.slideRange.contains(slides) else {
                throw LuttyError.message("Carousel split slides must be between 2 and 5.")
            }
            return slides
        }

        private static func parseCarouselAlign(_ value: String?) throws -> Double {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return 0 }
            guard let align = Double(raw), align.isFinite, (-1.0...1.0).contains(align) else {
                throw LuttyError.message("Carousel alignment must be between -1 and 1.")
            }
            return align
        }
    }
}
