import CoreImage
import Foundation
import os
import simd

public enum AutoMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case folderDefault = "default"
    case auto
    case color
    case tone
    case off

    public var id: Self { self }
    public var title: String {
        switch self {
        case .folderDefault: "Folder Default"
        case .auto: "Auto"
        case .color: "Auto Colour"
        case .tone: "Auto Tone"
        case .off: "Off"
        }
    }

    public func resolved(for source: URL, input: InputProfile) -> Self {
        guard self == .folderDefault else { return self }
        return source.pathExtension.lowercased() == "arw" || input.isLog ? .auto : .off
    }

    fileprivate var usesColor: Bool { self == .auto || self == .color }
    fileprivate var usesTone: Bool { self == .auto || self == .tone }
}

public struct AutoAdjustment: Codable, Equatable, Sendable {
    public enum Scope: String, Codable, Sendable {
        case still
        case clip
    }

    public let mode: AutoMode
    public let scope: Scope
    public let sampleCount: Int
    public let exposureStops: Float
    public let whiteBalanceGains: [Float]
    public let blackPoint: Float
    public let whitePoint: Float
    public let highlightPeak: Float

    internal init(mode: AutoMode, scope: Scope, sampleCount: Int, exposureStops: Float = 0,
                  gains: SIMD3<Float> = .one, blackPoint: Float = 0,
                  whitePoint: Float = 1, highlightPeak: Float = 1) {
        self.mode = mode
        self.scope = scope
        self.sampleCount = sampleCount
        self.exposureStops = exposureStops
        self.whiteBalanceGains = [gains.x, gains.y, gains.z]
        self.blackPoint = blackPoint
        self.whitePoint = whitePoint
        self.highlightPeak = highlightPeak
    }

    var displayCurve: AutoDisplayCurve {
        AutoDisplayCurve(black: blackPoint, white: whitePoint, peak: highlightPeak)
    }

    /// Auto for a scene-referred source: white balance and exposure as one gain, the
    /// black level and vibrance. The rendering curve supplies contrast and the shoulder.
    var sceneTerms: (gains: SIMD3<Float>, black: Float, vibrance: Float)? {
        guard mode.usesColor || mode.usesTone, sampleCount > 0, whiteBalanceGains.count == 3 else { return nil }
        let gains = SIMD3(whiteBalanceGains[0], whiteBalanceGains[1], whiteBalanceGains[2])
        return (gains * exp2(exposureStops), mode.usesTone ? blackPoint : 0, mode.usesColor ? 0.15 : 0)
    }

    /// Auto for a display source: white-balance gains, exposure, the tone curve when Auto
    /// sets tone, and Oklab vibrance when it sets colour.
    var displayTerms: (gains: SIMD3<Float>, exposure: Float, curve: AutoDisplayCurve?, vibrance: Float)? {
        guard mode.usesColor || mode.usesTone, sampleCount > 0, whiteBalanceGains.count == 3 else { return nil }
        return (SIMD3(whiteBalanceGains[0], whiteBalanceGains[1], whiteBalanceGains[2]), exp2(exposureStops),
                mode.usesTone ? displayCurve : nil, mode.usesColor ? 0.15 : 0)
    }

    func apply(to image: CIImage) -> CIImage {
        guard let terms = displayTerms else { return image }
        let curve = displayCurve
        let curveVector = CIVector(x: CGFloat(curve.x2), y: CGFloat(curve.y2),
                                   z: CGFloat(curve.m0), w: CGFloat(curve.m1))
        return StyleKernels.apply(StyleKernels.auto, to: image, arguments: [
            StyleKernels.vector(terms.gains), NSNumber(value: terms.exposure), curveVector, NSNumber(value: curve.m2),
            NSNumber(value: terms.curve == nil ? 0.0 : 1.0), NSNumber(value: terms.vibrance),
        ])
    }
}

/// Smooth C1 monotone cubic tone curve on [0, 0.18] and [0.18, x2], followed by
/// a C1-matched exponential shoulder above x2. Slopes are bounded so flat or
/// foggy frames never produce steep segments or slope breaks at middle gray.
struct AutoDisplayCurve: Sendable {
    let x2: Float
    let y2: Float
    let m0: Float
    let m1: Float
    let m2: Float

    init(black: Float, white: Float, peak: Float) {
        let gray: Float = 0.18
        let x2 = min(1.38, max(0.32, white))
        let secant = min(1.35, (0.9 - gray) / (x2 - gray))
        let y2 = gray + secant * (x2 - gray)
        let veil = min(1, max(0, black / 0.12))
        let m1 = secant
        let shoulderSlope = (1 - y2) / max(0.15, peak - x2)
        self.x2 = x2
        self.y2 = y2
        self.m0 = 1 - 0.4 * veil
        self.m1 = m1
        // A cubic segment's derivative is a quadratic Bézier whose control
        // values are the endpoint slopes and 3 * secant minus their sum.
        // Limit those values to [0, 1.8] on both segments.
        self.m2 = max(0.15, 2 * secant - 1.8, min(secant, shoulderSlope))
    }

    func evaluate(_ x: Float) -> Float {
        if x <= 0 { return 0 }
        if x <= 0.18 {
            let h: Float = 0.18
            let t = x / h
            let t2 = t * t
            let t3 = t2 * t
            return (3 * t2 - 2 * t3) * 0.18 + (t3 - 2 * t2 + t) * h * m0 + (t3 - t2) * h * m1
        }
        if x <= x2 {
            let h = x2 - 0.18
            let t = (x - 0.18) / h
            let t2 = t * t
            let t3 = t2 * t
            return (2 * t3 - 3 * t2 + 1) * 0.18 + (t3 - 2 * t2 + t) * h * m1
                + (-2 * t3 + 3 * t2) * y2 + (t3 - t2) * h * m2
        }
        let head = 1 - y2
        return 1 - head * exp(-m2 * (x - x2) / head)
    }
}

public extension GradeEngine {
    /// Analyze the normalized, uncropped source. The returned value may be
    /// saved on a Grade and shared across every viewport and export frame.
    func analyze(source: URL, with grade: Grade) async throws -> AutoAdjustment {
        let video = Self.isVideo(source)
        var inputGrade = grade
        inputGrade.input = grade.input.supported(for: source)
        if !video { inputGrade.technicalLook = nil }
        let mode = grade.autoMode.resolved(for: source, input: inputGrade.input)
        let scope: AutoAdjustment.Scope = video ? .clip : .still
        guard mode != .off else { return AutoAdjustment(mode: .off, scope: scope, sampleCount: 0) }
        if !video {
            let still = try openStill(source, preview: true, lensCorrection: grade.geometry.rawLensCorrection,
                                      input: inputGrade.input)
            return measureAuto(still, with: inputGrade, mode: mode, scope: scope)
        }

        let clip = try await MediaFormats.prepareVideoAsset(source)
        let info = try await Self.videoInfo(clip)
        let count = Int(min(5, max(1, (info.fps * info.duration * 0.8).rounded(.up))))
        let positions = (0..<count).map { index in
            info.duration * (count == 1 ? 0.5 : 0.1 + 0.8 * Double(index) / Double(count - 1))
        }
        var frameSamples: [[SIMD3<Float>]] = []
        var frameTimes: Set<Double> = []
        var lastError: Error?
        // Decode the next frame while this one is measured.
        let next = OSAllocatedUnfairLock(initialState: positions[...])
        let input = inputGrade.input
        try await withOrderedPrefetch(depth: 1) { () -> Result<(image: CIImage, time: Double), any Error>? in
            guard let position = next.withLock({ $0.popFirst() }) else { return nil }
            try Task.checkCancellation()
            do {
                return .success(try await self.videoFrame(from: clip, at: position, input: input))
            } catch {
                try Task.checkCancellation()
                return .failure(error)
            }
        } consume: { result in
            try Task.checkCancellation()
            switch result {
            case .success(let frame):
                if frameTimes.insert(frame.time).inserted {
                    let samples = measureFrameSamples(frame.image, with: inputGrade, at: frame.time)
                    if !samples.isEmpty { frameSamples.append(samples) }
                }
            case .failure(let error):
                lastError = error
            }
        }
        if frameSamples.isEmpty {
            do {
                let first = try await videoFrame(from: clip, at: 0, input: inputGrade.input)
                let samples = measureFrameSamples(first.image, with: inputGrade, at: first.time)
                if !samples.isEmpty { frameSamples.append(samples) }
            } catch {
                try Task.checkCancellation()
                throw lastError ?? error
            }
        }
        // Pool pre-exposure samples across all sampled frames and derive all Auto
        // parameters jointly so black/white/peak stay in the same post-exposure units.
        return Self.autoAdjustment(samples: frameSamples.flatMap { $0 }, frameCount: frameSamples.count,
                                   isSceneReferred: inputGrade.rendersScene, sceneWhite: inputGrade.sceneWhite,
                                   mode: mode, scope: scope)
    }

    /// Resolve source defaults and attach analysis once, before preview or export.
    /// Clear a prior adjustment when the source, input profile, or technical LUT changes.
    func preparedGrade(for source: URL, with grade: Grade) async throws -> Grade {
        var prepared = grade
        prepared.input = grade.input.supported(for: source)
        if !Self.isVideo(source) { prepared.technicalLook = nil }
        if prepared.input != grade.input { prepared.autoAdjustment = nil }
        prepared.autoMode = grade.autoMode.resolved(for: source, input: prepared.input)
        if prepared.autoMode == .off {
            prepared.autoAdjustment = nil
        } else if prepared.autoAdjustment?.mode != prepared.autoMode {
            prepared.autoAdjustment = try await analyze(source: source, with: prepared)
        }
        if prepared.textTokenContext == nil,
           prepared.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            let metadata = try? await MediaMetadataReader.read(source)
            try Task.checkCancellation()
            prepared.textTokenContext = TextTokenContext(source: source, metadata: metadata)
        }
        prepared = try await (DepthResolver.override ?? .live).resolve(prepared, source: source)
        prepared = try await (SmartMaskResolver.override ?? .live).resolve(prepared, source: source)
        if Self.isVideo(source), prepared.stabilisation.enabled, prepared.stabilisationSolution == nil {
            let analyzer = StabilisationAnalyzer.override ?? .shared
            let analysis = try await analyzer.analyze(
                source: source,
                includeRollingShutter: prepared.stabilisation.rollingShutter != .off
            )
            let timeMap: TimelineTimeMap? = prepared.timeline.hasEdits
                ? prepared.timeline.timeMap(sourceDuration: analysis.track.sourceDuration.cmTime)
                : nil
            prepared.stabilisationSolution = StabilisationSolver.solve(
                track: analysis.track,
                settings: prepared.stabilisation,
                grade: prepared,
                timeMap: timeMap
            )
        } else if !Self.isVideo(source) || !prepared.stabilisation.enabled {
            prepared.stabilisationSolution = nil
        }
        // Without a session a replaced screen draws black. Exports open their own, which fails if a file is missing.
        if !prepared.pictureReplacements.isEmpty, prepared.pictureReplacementSession == nil {
            let session = PictureReplacementSession(mode: .preview)
            await session.preloadAvailable(prepared.pictureReplacements)
            try Task.checkCancellation()
            prepared.pictureReplacementSession = session
        }
        return prepared
    }

    func measureAuto(_ image: CIImage, with grade: Grade, mode: AutoMode,
                     scope: AutoAdjustment.Scope) -> AutoAdjustment {
        let samples = measureFrameSamples(image, with: grade)
        guard !samples.isEmpty else {
            return AutoAdjustment(mode: mode, scope: scope, sampleCount: 0)
        }
        return Self.autoAdjustment(samples: samples, frameCount: 1, isSceneReferred: grade.rendersScene,
                                   sceneWhite: grade.sceneWhite, mode: mode, scope: scope)
    }

    internal func measureFrameSamples(_ image: CIImage, with grade: Grade, at time: Double? = nil) -> [SIMD3<Float>] {
        let normalized = normalize(retouched(image, spots: grade.retouch, operations: grade.retouchOperations, at: time),
                                   with: grade)
        let extent = normalized.extent
        let longEdge = max(extent.width, extent.height)
        guard extent.width > 0, extent.height > 0, longEdge.isFinite else { return [] }
        let scale = min(1, 256 / longEdge)
        let width = max(1, Int((extent.width * scale).rounded()))
        let height = max(1, Int((extent.height * scale).rounded()))
        let aligned = normalized.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
        let proxy = aligned.applyingFilter("CILanczosScaleTransform", parameters: [
            "inputScale": Double(height) / extent.height,
            "inputAspectRatio": (Double(width) / extent.width) / (Double(height) / extent.height),
        ])
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { samples in
            context.render(proxy, toBitmap: samples.baseAddress!, rowBytes: width * 4 * MemoryLayout<Float>.size,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height),
                           format: .RGBAf, colorSpace: Self.rec709)
        }
        return Self.linearSamples(from: pixels)
    }

    internal static func linearSamples(from pixels: [Float]) -> [SIMD3<Float>] {
        func linear(_ encoded: Float) -> Float {
            let x = max(0, encoded)
            return x < 0.081 ? x / 4.5 : max(0.018, pow((x + 0.099) / 1.099, 1 / 0.45))
        }
        var samples: [SIMD3<Float>] = []
        samples.reserveCapacity(pixels.count / 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[index + 3]
            guard alpha > 0.01 else { continue }
            let rgb = SIMD3(linear(pixels[index] / alpha), linear(pixels[index + 1] / alpha),
                            linear(pixels[index + 2] / alpha))
            if rgb.x.isFinite, rgb.y.isFinite, rgb.z.isFinite { samples.append(rgb) }
        }
        return samples
    }

    /// `sceneWhite` is the scene level the rendering takes to display white. The clip guard and the
    /// exposure headroom scale with it, so a RAW's lower white is protected like the S-Log3 clip.
    internal static func autoAdjustment(samples: [SIMD3<Float>], frameCount: Int, isSceneReferred: Bool,
                                        sceneWhite: Float = SceneRendering.defaultWhite,
                                        mode: AutoMode, scope: AutoAdjustment.Scope) -> AutoAdjustment {
        let whiteScale = sceneWhite / SceneRendering.defaultWhite
        guard !samples.isEmpty else {
            return AutoAdjustment(mode: mode, scope: scope, sampleCount: frameCount)
        }
        let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        let values = samples.map { dot($0, weights) }.sorted()
        let floor = StylePercentiles.value(values, at: 0.02)
        let ceiling = StylePercentiles.value(values, at: 0.95)
        var gains = SIMD3<Float>.one
        if mode.usesColor {
            // Confidence-weighted neutral-candidate gray-world: ignore dark, near-clipped,
            // and highly saturated pixels, shrink by neutral support, and cap tint & R/B shift.
            let clipPeak: Float = isSceneReferred ? 8.0 * whiteScale : 0.92
            let minLuma = max(floor, 0.005)
            var sum = SIMD3<Double>.zero
            var weightTotal = 0.0
            for pixel in samples {
                let y = dot(pixel, weights)
                let peak = pixel.max()
                guard y >= minLuma, y <= ceiling, peak < clipPeak else { continue }
                let sat = (peak - pixel.min()) / max(peak, 0.00001)
                let neutralWeight = 1.0 - StyleSmoothstep.evaluate(edge0: 0.12, edge1: 0.42, x: Double(sat))
                if neutralWeight > 0 {
                    sum += SIMD3<Double>(pixel) * neutralWeight
                    weightTotal += neutralWeight
                }
            }
            if weightTotal > 1e-6 {
                let average = SIMD3<Float>(sum / weightTotal)
                let gray = dot(average, weights)
                if gray > 0.00001 {
                    let neutralFraction = weightTotal / Double(samples.count)
                    let confidence = StyleSmoothstep.evaluate(edge0: 0.02, edge1: 0.45, x: neutralFraction)
                    let strength = Float(0.55 * confidence)
                    let raw = SIMD3<Float>(repeating: gray) / simd_max(average, SIMD3(repeating: 0.00001))
                    let lr = log(raw.x) * strength
                    let lg = log(raw.y) * strength
                    let lb = log(raw.z) * strength
                    let rbMean: Float = 0.5 * (lr + lb)
                    let tint = max(-0.04, min(0.04, lg - rbMean))
                    let maxTemp = log(Float(1.12))
                    let temp = max(-maxTemp, min(maxTemp, lr - lb))
                    let unclamped = SIMD3<Float>(exp(rbMean + 0.5 * temp), exp(rbMean + tint), exp(rbMean - 0.5 * temp))
                    let norm = dot(unclamped, weights)
                    if norm > 0.00001 { gains = unclamped / norm }
                }
            }
        }
        guard mode.usesTone else {
            return AutoAdjustment(mode: mode, scope: scope, sampleCount: frameCount, gains: gains)
        }
        let toned = gains == .one ? values : samples.map { dot($0 * gains, weights) }.sorted()
        let logSum = toned.reduce(0.0) { $0 + log(Double(max($1, 0.002))) }
        let geoMean = Float(exp(logSum / Double(toned.count)))
        let p99 = StylePercentiles.value(toned, at: 0.99)
        // Key-aware target: keep night/low-key scenes dark and snow/high-key scenes bright.
        let median = StylePercentiles.value(toned, at: 0.5)
        let key = Double(sqrt(geoMean * max(median, 0.002)))
        let lowKey = 1 - Float(StyleSmoothstep.evaluate(edge0: 0.008, edge1: 0.08, x: key))
        let highKey = Float(StyleSmoothstep.evaluate(edge0: 0.28, edge1: 0.65, x: key))
        let target = Float(0.18) * exp2(-3.0 * lowKey + 1.15 * highKey)
        let rawStops = log2(target / max(geoMean, 0.002))
        var stops = min(1.2, max(-1.5, rawStops * 0.60))
        if stops > 0, p99 > 0.01 {
            let headroom: Float = isSceneReferred ? 6.0 * whiteScale : 0.95
            stops = min(stops, max(0, log2(headroom / p99)))
        }
        let exposure = exp2(stops)
        let black = min(0.15, StylePercentiles.value(toned, at: 0.005) * exposure)
        let white = max(0.26, StylePercentiles.value(toned, at: 0.98) * exposure)
        let peak = max(white, StylePercentiles.value(toned, at: 1) * exposure)
        return AutoAdjustment(mode: mode, scope: scope, sampleCount: frameCount,
                              exposureStops: stops, gains: gains, blackPoint: black,
                              whitePoint: white, highlightPeak: peak)
    }
}

private enum StyleSmoothstep {
    static func evaluate(edge0: Double, edge1: Double, x: Double) -> Double {
        let t = min(1.0, max(0.0, (x - edge0) / (edge1 - edge0)))
        return t * t * (3.0 - 2.0 * t)
    }
}

private enum StylePercentiles {
    static func value(_ sorted: [Float], at fraction: Float) -> Float {
        let index = Float(sorted.count - 1) * fraction
        let lower = Int(index)
        let upper = min(sorted.count - 1, lower + 1)
        return sorted[lower] + (index - Float(lower)) * (sorted[upper] - sorted[lower])
    }
}
