import CoreGraphics
import CoreMedia
import Foundation
import os

/// Lens aperture diaphragm shape controlling bokeh disc geometry in `DepthKernels`.
public enum ApertureShape: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case circular
    case sevenBlade
    case nineBlade
    case oval

    public var id: Self { self }

    public var title: String {
        switch self {
        case .circular: "Circular"
        case .sevenBlade: "7-Blade"
        case .nineBlade: "9-Blade"
        case .oval: "Oval"
        }
    }

    public var cliName: String {
        switch self {
        case .circular: "circular"
        case .sevenBlade: "7-blade"
        case .nineBlade: "9-blade"
        case .oval: "oval"
        }
    }

    public init?(cliName: String) {
        switch cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "circular": self = .circular
        case "7-blade", "sevenblade", "seven-blade": self = .sevenBlade
        case "9-blade", "nineblade", "nine-blade": self = .nineBlade
        case "oval", "anamorphic": self = .oval
        default: return nil
        }
    }
}

/// How the Lens Blur focus plane is selected.
public enum DepthFocusMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case autoForeground
    case manual
    case point

    public var id: Self { self }

    public var title: String {
        switch self {
        case .autoForeground: "Auto: Foreground"
        case .manual: "Manual"
        case .point: "Focus Point"
        }
    }

    public var cliName: String {
        switch self {
        case .autoForeground: "auto-foreground"
        case .manual: "manual"
        case .point: "point"
        }
    }

    public init?(cliName: String) {
        switch cliName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "auto-foreground", "autoforeground", "auto": self = .autoForeground
        case "manual": self = .manual
        case "point": self = .point
        default: return nil
        }
    }
}

/// Optional focus-rack keyframe on video clips in source seconds.
public struct DepthFocusKeyframe: Codable, Equatable, Hashable, Sendable {
    public var sourceTime: Double
    public var focusDepth: Double
    /// Optional normalized `[0, 1]^2` source coordinate (top-left origin).
    public var focusPoint: CGPoint?

    public init(sourceTime: Double, focusDepth: Double, focusPoint: CGPoint? = nil) {
        self.sourceTime = sourceTime
        self.focusDepth = focusDepth
        self.focusPoint = focusPoint
    }

    public var isValid: Bool {
        guard sourceTime.isFinite, sourceTime >= 0,
              focusDepth.isFinite, (0.0...1.0).contains(focusDepth) else {
            return false
        }
        if let pt = focusPoint {
            guard pt.x.isFinite, pt.y.isFinite,
                  (0.0...1.0).contains(pt.x), (0.0...1.0).contains(pt.y) else {
                return false
            }
        }
        return true
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(sourceTime)
        hasher.combine(focusDepth)
        if let pt = focusPoint {
            hasher.combine(true)
            hasher.combine(pt.x)
            hasher.combine(pt.y)
        } else {
            hasher.combine(false)
        }
    }
}

/// Optical Lens Blur parameters executed in scene-linear `RGBAh` before tone rendering.
public struct LensBlurSettings: Codable, Equatable, Hashable, Sendable {
    public static let maximumKeyframes = 256

    public var amount: Double
    public var focus: Double
    public var focusRange: Double
    public var highlightBoost: Double
    public var aperture: ApertureShape
    public var edgeProtect: Double
    public var focusMode: DepthFocusMode
    /// Optional normalized `[0, 1]^2` source coordinate (top-left origin) when `focusMode == .point`.
    public var focusPoint: CGPoint?
    public var keyframes: [DepthFocusKeyframe]

    public init(
        amount: Double = 0.0,
        focus: Double = 0.25,
        focusRange: Double = 0.15,
        highlightBoost: Double = 0.25,
        aperture: ApertureShape = .circular,
        edgeProtect: Double = 0.80,
        focusMode: DepthFocusMode = .autoForeground,
        focusPoint: CGPoint? = nil,
        keyframes: [DepthFocusKeyframe] = []
    ) {
        self.amount = amount
        self.focus = focus
        self.focusRange = focusRange
        self.highlightBoost = highlightBoost
        self.aperture = aperture
        self.edgeProtect = edgeProtect
        self.focusMode = focusMode
        self.focusPoint = focusPoint
        self.keyframes = keyframes
    }

    private enum CodingKeys: String, CodingKey {
        case amount, focus, focusRange, highlightBoost, aperture, edgeProtect, focusMode, focusPoint, keyframes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0.0
        focus = try c.decodeIfPresent(Double.self, forKey: .focus) ?? 0.25
        focusRange = try c.decodeIfPresent(Double.self, forKey: .focusRange) ?? 0.15
        highlightBoost = try c.decodeIfPresent(Double.self, forKey: .highlightBoost) ?? 0.25
        aperture = try c.decodeIfPresent(ApertureShape.self, forKey: .aperture) ?? .circular
        edgeProtect = try c.decodeIfPresent(Double.self, forKey: .edgeProtect) ?? 0.80
        focusMode = try c.decodeIfPresent(DepthFocusMode.self, forKey: .focusMode) ?? .autoForeground
        focusPoint = try c.decodeIfPresent(CGPoint.self, forKey: .focusPoint)
        keyframes = try c.decodeIfPresent([DepthFocusKeyframe].self, forKey: .keyframes) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(amount, forKey: .amount)
        try c.encode(focus, forKey: .focus)
        try c.encode(focusRange, forKey: .focusRange)
        try c.encode(highlightBoost, forKey: .highlightBoost)
        try c.encode(aperture, forKey: .aperture)
        try c.encode(edgeProtect, forKey: .edgeProtect)
        try c.encode(focusMode, forKey: .focusMode)
        try c.encodeIfPresent(focusPoint, forKey: .focusPoint)
        if !keyframes.isEmpty {
            try c.encode(keyframes, forKey: .keyframes)
        }
    }

    public var isIdentity: Bool {
        amount == 0
    }

    public var hasBokehOptionAdjustments: Bool {
        let defaults = Self()
        return aperture != defaults.aperture
            || abs(highlightBoost - defaults.highlightBoost) > 1e-9
            || abs(edgeProtect - defaults.edgeProtect) > 1e-9
    }

    /// Resets Bokeh Options (`aperture`, `highlightBoost`, `edgeProtect`) while preserving blur strength, focus, and keyframes.
    public mutating func resetBokehOptions() {
        let defaults = Self()
        aperture = defaults.aperture
        highlightBoost = defaults.highlightBoost
        edgeProtect = defaults.edgeProtect
    }

    public var isValid: Bool {
        [amount, focus, focusRange, highlightBoost, edgeProtect].allSatisfy(\.isFinite) &&
            (focusPoint.map { $0.x.isFinite && $0.y.isFinite } ?? true) &&
            keyframes.count <= Self.maximumKeyframes &&
            keyframes.allSatisfy(\.isValid)
    }

    public var hasValidBounds: Bool {
        amount.isFinite && (0.0...1.0).contains(amount) &&
            focus.isFinite && (0.0...1.0).contains(focus) &&
            focusRange.isFinite && (0.0...1.0).contains(focusRange) &&
            highlightBoost.isFinite && (0.0...1.0).contains(highlightBoost) &&
            edgeProtect.isFinite && (0.0...1.0).contains(edgeProtect) &&
            (focusPoint.map { $0.x.isFinite && $0.y.isFinite && (0.0...1.0).contains($0.x) && (0.0...1.0).contains($0.y) } ?? true) &&
            keyframes.count <= Self.maximumKeyframes &&
            keyframes.allSatisfy(\.isValid)
    }

    /// Evaluates the effective focus depth in `[0, 1]` at `sourceTime` (if keyframed),
    /// or resolves `.autoForeground` / `.point` / `.manual` for a single frame.
    public func resolvedFocus(
        atSourceTime sourceTime: Double? = nil,
        depthMap: DepthMap? = nil,
        editedTime: Double? = nil,
        timeline: TimelineEdits = TimelineEdits()
    ) -> Double {
        if let sourceTime, sourceTime.isFinite, !keyframes.isEmpty {
            let sorted = keyframes.sorted { $0.sourceTime < $1.sourceTime }
            if let first = sorted.first, sourceTime <= first.sourceTime {
                return PictureAdjustments.clamp(first.focusDepth, to: 0...1)
            }
            if let last = sorted.last, sourceTime >= last.sourceTime {
                return PictureAdjustments.clamp(last.focusDepth, to: 0...1)
            }
            for i in 0..<(sorted.count - 1) {
                let a = sorted[i]
                let b = sorted[i + 1]
                if sourceTime >= a.sourceTime && sourceTime <= b.sourceTime {
                    let span = max(1e-6, b.sourceTime - a.sourceTime)
                    let t = (sourceTime - a.sourceTime) / span
                    // Smoothstep ease interpolation for smooth focus racks.
                    let smooth = t * t * (3.0 - 2.0 * t)
                    let d = a.focusDepth + (b.focusDepth - a.focusDepth) * smooth
                    return PictureAdjustments.clamp(d, to: 0...1)
                }
            }
        }
        switch focusMode {
        case .manual:
            return PictureAdjustments.clamp(focus, to: 0...1)
        case .autoForeground:
            if let autoFocus = depthMap?.statistics.autoForegroundFocus, autoFocus.isFinite {
                return PictureAdjustments.clamp(autoFocus, to: 0...1)
            }
            return PictureAdjustments.clamp(focus, to: 0...1)
        case .point:
            if let pt = focusPoint,
               let sampled = depthMap?.sampleDepth(atNormalizedSourcePoint: pt, atEditedTime: editedTime, timeline: timeline) {
                return PictureAdjustments.clamp(sampled, to: 0...1)
            }
            return PictureAdjustments.clamp(focus, to: 0...1)
        }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(amount)
        hasher.combine(focus)
        hasher.combine(focusRange)
        hasher.combine(highlightBoost)
        hasher.combine(aperture)
        hasher.combine(edgeProtect)
        hasher.combine(focusMode)
        if let pt = focusPoint {
            hasher.combine(true)
            hasher.combine(pt.x)
            hasher.combine(pt.y)
        } else {
            hasher.combine(false)
        }
        hasher.combine(keyframes)
    }
}

/// Atmospheric Haze / Fog parameters executed in scene-linear `RGBAh` before Lens Blur and tone rendering.
public struct AtmosphericHazeSettings: Codable, Equatable, Hashable, Sendable {
    public var amount: Double
    public var startDistance: Double
    public var falloff: Double
    /// Airlight tint from `-1` (cool mountain mist) to `+1` (warm golden-hour light).
    public var tint: Double

    public init(
        amount: Double = 0.0,
        startDistance: Double = 0.30,
        falloff: Double = 0.50,
        tint: Double = 0.0
    ) {
        self.amount = amount
        self.startDistance = startDistance
        self.falloff = falloff
        self.tint = tint
    }

    private enum CodingKeys: String, CodingKey {
        case amount, startDistance, falloff, tint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        amount = try c.decodeIfPresent(Double.self, forKey: .amount) ?? 0.0
        startDistance = try c.decodeIfPresent(Double.self, forKey: .startDistance) ?? 0.30
        falloff = try c.decodeIfPresent(Double.self, forKey: .falloff) ?? 0.50
        tint = try c.decodeIfPresent(Double.self, forKey: .tint) ?? 0.0
    }

    public var isIdentity: Bool {
        amount == 0
    }

    public var isValid: Bool {
        [amount, startDistance, falloff, tint].allSatisfy(\.isFinite)
    }

    public var hasValidBounds: Bool {
        amount.isFinite && (0.0...1.0).contains(amount) &&
            startDistance.isFinite && (0.0...1.0).contains(startDistance) &&
            falloff.isFinite && (0.0...1.0).contains(falloff) &&
            tint.isFinite && (-1.0...1.0).contains(tint)
    }
}

/// Combined depth-driven optical adjustments stored on `PictureAdjustments.depth`.
public struct DepthAdjustments: Codable, Equatable, Hashable, Sendable {
    public var blur: LensBlurSettings
    public var haze: AtmosphericHazeSettings

    public init(
        blur: LensBlurSettings = LensBlurSettings(),
        haze: AtmosphericHazeSettings = AtmosphericHazeSettings()
    ) {
        self.blur = blur
        self.haze = haze
    }

    public var hasBokehOptionAdjustments: Bool {
        blur.hasBokehOptionAdjustments
    }

    public mutating func resetBokehOptions() {
        blur.resetBokehOptions()
    }

    private enum CodingKeys: String, CodingKey {
        case blur, haze
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        blur = try c.decodeIfPresent(LensBlurSettings.self, forKey: .blur) ?? LensBlurSettings()
        haze = try c.decodeIfPresent(AtmosphericHazeSettings.self, forKey: .haze) ?? AtmosphericHazeSettings()
    }

    public var isIdentity: Bool {
        blur.isIdentity && haze.isIdentity
    }

    public var isValid: Bool {
        blur.isValid && haze.isValid
    }

    public var hasValidBounds: Bool {
        blur.hasValidBounds && haze.hasValidBounds
    }

    /// Returns `nil` when both Lens Blur and Atmospheric Haze are inactive.
    public func normalized() -> DepthAdjustments? {
        isIdentity ? nil : self
    }
}

/// Depth selection window attached to `SmartMaskConfig` when `kind == .depth`.
public struct DepthMaskRange: Codable, Equatable, Hashable, Sendable {
    public var near: Double
    public var far: Double
    public var falloff: Double

    public init(near: Double = 0.0, far: Double = 0.45, falloff: Double = 0.18) {
        self.near = near
        self.far = far
        self.falloff = falloff
    }

    private enum CodingKeys: String, CodingKey {
        case near, far, falloff
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        near = try c.decodeIfPresent(Double.self, forKey: .near) ?? 0.0
        far = try c.decodeIfPresent(Double.self, forKey: .far) ?? 0.45
        falloff = try c.decodeIfPresent(Double.self, forKey: .falloff) ?? 0.18
    }

    public var isValid: Bool {
        near.isFinite && far.isFinite && falloff.isFinite &&
            (0.0...1.0).contains(near) && (0.0...1.0).contains(far) &&
            near <= far && (0.0...1.0).contains(falloff)
    }

    var cacheFragment: String {
        "\(near.bitPattern):\(far.bitPattern):\(falloff.bitPattern)"
    }
}

/// Preview-only viewer overlay mode for inspecting estimated depth or the active focus plane.
public enum DepthOverlayMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case off
    case focusBand
    case depthMap

    public var id: Self { self }

    public var title: String {
        switch self {
        case .off: "Off"
        case .focusBand: "Focus Band"
        case .depthMap: "Depth Map"
        }
    }
}

/// Preview-only depth visualization payload passed to `GradeEngine.render` / `renderPicture`. Never applied on export.
public struct DepthOverlay: Equatable, Hashable, Sendable {
    public var mode: DepthOverlayMode
    /// Focus plane depth in `[0, 1]` highlighted when `mode == .focusBand` (either locked focus or cursor hover depth).
    public var focusDepth: Double
    /// Width of the highlighted focus band in `[0, 1]`.
    public var focusRange: Double
    /// Optional depth mask range to visualize when inspecting a depth mask.
    public var maskRange: DepthMaskRange?

    public init(
        mode: DepthOverlayMode,
        focusDepth: Double = 0.25,
        focusRange: Double = 0.15,
        maskRange: DepthMaskRange? = nil
    ) {
        self.mode = mode
        self.focusDepth = focusDepth
        self.focusRange = focusRange
        self.maskRange = maskRange
    }
}

/// Where a depth map came from: on-device ML model (`DepthAnythingV2SmallF16`) or camera-embedded ImageIO auxiliary depth/disparity.
public enum DepthOrigin: String, Codable, Hashable, Sendable {
    case model
    case cameraAuxiliary

    public var cliName: String {
        switch self {
        case .model: "model"
        case .cameraAuxiliary: "camera"
        }
    }

    public var smartMaskOrigin: SmartMaskOrigin {
        switch self {
        case .model: .model
        case .cameraAuxiliary: .cameraAuxiliary
        }
    }
}

/// Summary statistics of a normalized `[0, 1]` depth map (`0 = near`, `1 = far`).
public struct DepthMapStatistics: Codable, Equatable, Hashable, Sendable {
    public static let flatRangeThreshold = 0.08

    public let p05: Double
    public let p95: Double
    public let autoForegroundFocus: Double

    public init(p05: Double, p95: Double, autoForegroundFocus: Double) {
        self.p05 = p05
        self.p95 = p95
        self.autoForegroundFocus = autoForegroundFocus
    }

    /// True when the depth dynamic range is tiny (e.g., flat document/chart).
    public var isFlat: Bool {
        (p95 - p05) < Self.flatRangeThreshold
    }
}

/// Immutable runtime depth map held on `Grade.depthMap`; never persisted, never in undo history.
/// Convention: `0` (`0`) = near, `1` (`65535`) = far, in oriented uncropped source coordinates.
public final class DepthMap: @unchecked Sendable, Equatable {
    /// `AnalysisCacheKey.digest`, verifying this depth map matches the current source and analysis parameters.
    public let key: String
    /// 16-bit grayscale (`UInt16`), oriented full uncropped source frame (`0 = near`, `65535 = far`).
    public let image: CGImage
    public let width: Int
    public let height: Int
    public let frameTime: Double?
    public let modelID: String
    public let origin: DepthOrigin
    public let statistics: DepthMapStatistics
    /// Optional stabilized video depth track; when present, `resolvedImage(atEditedTime:timeline:)` decodes per-frame depth.
    public let track: DepthTrackHandle?
    /// Optional video source duration used with `TimelineTimeMap` when mapping edited timeline times to source times.
    public let sourceDuration: CMTime?
    /// Lazily cached 16-bit grayscale pixels (`0 = near`, `65535 = far`) so `sampleDepth` is O(1) with zero allocations.
    private let cachedPixelsLock: OSAllocatedUnfairLock<[UInt16]?>

    public init(
        key: String,
        image: CGImage,
        frameTime: Double? = nil,
        modelID: String = "",
        origin: DepthOrigin = .model,
        statistics: DepthMapStatistics,
        track: DepthTrackHandle? = nil,
        sourceDuration: CMTime? = nil,
        pixels: [UInt16]? = nil
    ) {
        self.key = key
        self.image = image
        self.width = image.width
        self.height = image.height
        self.frameTime = frameTime
        self.modelID = modelID
        self.origin = origin
        self.statistics = statistics
        self.track = track
        self.sourceDuration = sourceDuration
        let preloaded: [UInt16]? = if let pixels, pixels.count == image.width * image.height {
            pixels
        } else {
            nil
        }
        self.cachedPixelsLock = OSAllocatedUnfairLock(initialState: preloaded)
    }

    /// Returns cached 16-bit grayscale pixels (`0 = near`, `65535 = far`), extracting once on first access.
    public func cachedPixels() -> [UInt16]? {
        if let existing = cachedPixelsLock.withLock({ $0 }) {
            return existing
        }
        guard let extracted = Self.extractGray16(from: image) else { return nil }
        return cachedPixelsLock.withLock { slot in
            if let already = slot { return already }
            slot = extracted
            return extracted
        }
    }

    /// Resolves the 16-bit depth image for a still or video frame.
    /// For stabilized video depth tracks, maps `editedTime` through `timeline` via `TimelineTimeMap`
    /// and decodes the matching frame from `track`.
    public func resolvedImage(atEditedTime editedTime: Double?, timeline: TimelineEdits) -> (image: CGImage, cacheTag: String)? {
        if let editedTime, editedTime.isFinite {
            guard let sourceCMTime = mappedSourceTime(atEditedTime: editedTime, timeline: timeline) else {
                return nil
            }
            guard let track else {
                return (image, key)
            }
            if let matched = track.frameWithTag(atSourceTime: sourceCMTime) {
                return matched
            }
            // Fallback to single-frame anchor if timestamp is outside analyzed range.
            return (image, key)
        }
        guard let track else {
            return (image, key)
        }
        if let first = track.decodeFrame(at: 0) {
            return (first, "\(track.key)#0")
        }
        return (image, key)
    }

    /// Maps an edited timeline timestamp (seconds) to rational source time using `TimelineTimeMap`.
    public func mappedSourceTime(atEditedTime editedTime: Double, timeline: TimelineEdits) -> CMTime? {
        guard editedTime.isFinite else { return nil }
        if timeline.changesPlayback, let sourceDuration, sourceDuration.isNumeric, sourceDuration > .zero {
            let map = timeline.timeMap(sourceDuration: sourceDuration)
            let editedCM = CMTime(seconds: max(0, editedTime), preferredTimescale: 600_000)
            guard let sample = map.primarySample(atEditedTime: editedCM),
                  sample.kind != .gap,
                  TimelineTimeMath.isTimelineTime(sample.sourceTime) else {
                return nil
            }
            return sample.sourceTime
        }
        return CMTime(seconds: max(0, editedTime), preferredTimescale: 600_000)
    }

    /// Samples normalized depth `d ∈ [0, 1]` (`0 = near`, `1 = far`) at a normalized `[0, 1]^2` source point
    /// (top-left origin, matching `FrameTransformStack.viewportToNormalizedSource(_:topLeftOrigin: true)`).
    public func sampleDepth(
        atNormalizedSourcePoint point: CGPoint,
        atEditedTime editedTime: Double? = nil,
        timeline: TimelineEdits = TimelineEdits()
    ) -> Double? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        let nx = min(1.0, max(0.0, Double(point.x)))
        let ny = min(1.0, max(0.0, Double(point.y)))

        if let track, let editedTime, let sourceTime = mappedSourceTime(atEditedTime: editedTime, timeline: timeline),
           let value = track.sampleDepth(atNormalizedSourcePoint: CGPoint(x: nx, y: ny), atSourceTime: sourceTime) {
            return value
        }
        guard let pixels = cachedPixels() else { return nil }
        return Self.bilinearSample(pixels: pixels, width: width, height: height, nx: nx, ny: ny)
    }

    public static func == (lhs: DepthMap, rhs: DepthMap) -> Bool {
        lhs.key == rhs.key && lhs.origin == rhs.origin && lhs.track == rhs.track
    }

    // MARK: - 16-bit Grayscale Helpers & Statistics

    /// Creates a 16-bit linear grayscale `CGImage` (`UInt16`, native endian -> big/little handled via host order).
    public static func makeGray16Image(pixels: [UInt16], width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0, pixels.count == width * height else { return nil }
        let data = pixels.withUnsafeBytes { Data($0) }
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.none.rawValue
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 16,
            bitsPerPixel: 16,
            bytesPerRow: width * MemoryLayout<UInt16>.stride,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    /// Extracts tightly packed `UInt16` pixels (`0 = near`, `65535 = far`) in top-left row-major order.
    public static func extractGray16(from image: CGImage) -> [UInt16]? {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt16](repeating: 0, count: width * height)
        let bitmapInfo = CGBitmapInfo.byteOrder16Little.rawValue | CGImageAlphaInfo.none.rawValue
        let ok = pixels.withUnsafeMutableBytes { dst -> Bool in
            guard let ctx = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 16,
                bytesPerRow: width * MemoryLayout<UInt16>.stride,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: bitmapInfo
            ) else { return false }
            ctx.interpolationQuality = .none
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    /// Bilinearly samples a `UInt16` depth grid at normalized top-left coordinates `(nx, ny) ∈ [0, 1]^2`.
    public static func bilinearSample(pixels: [UInt16], width: Int, height: Int, nx: Double, ny: Double) -> Double {
        guard width > 0, height > 0, pixels.count == width * height else { return 0.25 }
        let fx = min(Double(width - 1), max(0.0, nx * Double(width - 1)))
        let fy = min(Double(height - 1), max(0.0, ny * Double(height - 1)))
        let x0 = Int(floor(fx))
        let y0 = Int(floor(fy))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let tx = fx - Double(x0)
        let ty = fy - Double(y0)
        let inv = 1.0 / 65535.0
        let v00 = Double(pixels[y0 * width + x0]) * inv
        let v10 = Double(pixels[y0 * width + x1]) * inv
        let v01 = Double(pixels[y1 * width + x0]) * inv
        let v11 = Double(pixels[y1 * width + x1]) * inv
        let top = v00 * (1.0 - tx) + v10 * tx
        let bot = v01 * (1.0 - tx) + v11 * tx
        return min(1.0, max(0.0, top * (1.0 - ty) + bot * ty))
    }

    /// Computes `[p05, p95]` range and automatic foreground focus depth using a lower-frame-friendly
    /// spatial prior, foreground-bounded depth decay, and local sharpness salience weighting (Plan 11).
    public static func computeStatistics(
        pixels: [UInt16],
        width: Int,
        height: Int,
        guideLuma: [UInt8]? = nil
    ) -> DepthMapStatistics {
        guard width > 0, height > 0, pixels.count == width * height else {
            return DepthMapStatistics(p05: 0, p95: 1, autoForegroundFocus: 0.25)
        }
        let count = width * height
        // Pass 1: 256-bin histogram for O(N) percentile calculation so we know [p05, p95] before salience scoring.
        var hist = [Int](repeating: 0, count: 256)
        for u16 in pixels {
            hist[Int(u16 >> 8)] += 1
        }

        func percentile(_ fraction: Double) -> Double {
            let target = Int((Double(count - 1) * fraction).rounded())
            var acc = 0
            for bin in 0..<256 {
                acc += hist[bin]
                if acc > target {
                    return Double(bin) / 255.0
                }
            }
            return 1.0
        }

        let p05 = percentile(0.05)
        let p95 = percentile(0.95)
        // Exclude far/sky depths above `foregroundMax` (and clamped far sky/ocean pixels u16 >= 62258, d >= 0.95)
        // so sky-heavy scenes cannot pull autoForegroundFocus into the distant background.
        let depthSpan = max(0.05, p95 - p05)
        let foregroundMax = min(0.60, p05 + 0.50 * depthSpan)
        let invForegroundMax = 1.0 / max(0.05, foregroundMax)
        let excludeZeroOutliers = p05 > 0.02

        // Pass 2: 64-bin foreground salience histogram.
        var salienceHist = [Double](repeating: 0, count: 64)
        let hasGuide = guideLuma?.count == count
        let invW = 1.0 / Double(max(1, width))
        let invH = 1.0 / Double(max(1, height))
        let inv65535 = 1.0 / 65535.0
        let farClampThreshold: UInt16 = 62258 // d >= 0.95

        for y in 0..<height {
            let ny = (Double(y) + 0.5) * invH - 0.5
            // Wider, lower-frame-friendly vertical prior so lower-third foreground subjects aren't crushed vs upper sky.
            let nyShifted = ny - 0.12
            let gy = exp(-(nyShifted * nyShifted) / (2.0 * 0.45 * 0.45))
            let row = y * width
            for x in 0..<width {
                let idx = row + x
                let u16 = pixels[idx]
                if u16 >= farClampThreshold { continue }
                if excludeZeroOutliers && u16 == 0 { continue }

                let d = Double(u16) * inv65535
                if d >= foregroundMax { continue }

                let nx = (Double(x) + 0.5) * invW - 0.5
                let spatialWeight = exp(-(nx * nx) / (2.0 * 0.36 * 0.36)) * gy
                // Smooth decay reaching 0 at foregroundMax.
                let t = max(0.0, 1.0 - d * invForegroundMax)
                let nearBias = pow(t, 1.5)

                var sharpnessWeight = 1.0
                if hasGuide, let guide = guideLuma, x > 0, x + 1 < width, y > 0, y + 1 < height {
                    let gx = abs(Int(guide[idx + 1]) - Int(guide[idx - 1]))
                    let gyGrad = abs(Int(guide[idx + width]) - Int(guide[idx - width]))
                    let grad = Double(gx + gyGrad) / 510.0
                    sharpnessWeight = 0.5 + 1.5 * min(1.0, grad * 4.0)
                }

                let bin64 = min(63, Int(u16 >> 10))
                salienceHist[bin64] += spatialWeight * nearBias * sharpnessWeight
            }
        }

        let totalSalience = salienceHist.reduce(0.0, +)
        let autoFocus: Double
        if totalSalience <= 1e-12 {
            autoFocus = min(0.45, max(0.0, p05 + 0.20 * (p95 - p05)))
        } else {
            // Smooth 3-tap salience histogram within the eligible foreground bin range to avoid noisy single-bin peaks.
            let maxEligibleBin = min(63, max(0, Int((foregroundMax * 64.0).rounded(.down))))
            var bestBin = 0
            var bestScore = -1.0
            for b in 0...maxEligibleBin {
                let prev = b > 0 ? salienceHist[b - 1] : salienceHist[b]
                let next = b < maxEligibleBin ? salienceHist[b + 1] : salienceHist[b]
                let smoothed = 0.25 * prev + 0.5 * salienceHist[b] + 0.25 * next
                if smoothed > bestScore {
                    bestScore = smoothed
                    bestBin = b
                }
            }
            autoFocus = min(1.0, max(0.0, (Double(bestBin) + 0.5) / 64.0))
        }
        return DepthMapStatistics(p05: p05, p95: p95, autoForegroundFocus: autoFocus)
    }
}
