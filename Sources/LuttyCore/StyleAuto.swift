import CoreImage
import Foundation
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
        case .color: "Auto Color"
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

    fileprivate init(mode: AutoMode, scope: Scope, sampleCount: Int, exposureStops: Float = 0,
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

    func apply(to image: CIImage) -> CIImage {
        guard mode.usesColor || mode.usesTone, sampleCount > 0, whiteBalanceGains.count == 3 else { return image }
        let gains = CIVector(x: CGFloat(whiteBalanceGains[0]), y: CGFloat(whiteBalanceGains[1]),
                             z: CGFloat(whiteBalanceGains[2]))
        let landmarks = CIVector(x: CGFloat(blackPoint), y: CGFloat(whitePoint), z: CGFloat(highlightPeak))
        return StyleKernels.apply(StyleKernels.auto, to: image, arguments: [
            gains, NSNumber(value: exp2(exposureStops)), landmarks,
            NSNumber(value: mode.usesTone ? 1.0 : 0.0), NSNumber(value: mode.usesColor ? 0.15 : 0.0),
        ])
    }
}

public extension GradeEngine {
    /// Analyze the normalized, uncropped source. The returned value may be
    /// saved on a Grade and shared across every viewport and export frame.
    func analyze(source: URL, with grade: Grade) async throws -> AutoAdjustment {
        let video = Self.isVideo(source)
        var inputGrade = grade
        if !video {
            inputGrade.input = .display
            inputGrade.technicalLook = nil
        }
        let mode = grade.autoMode.resolved(for: source, input: inputGrade.input)
        let scope: AutoAdjustment.Scope = video ? .clip : .still
        guard mode != .off else { return AutoAdjustment(mode: .off, scope: scope, sampleCount: 0) }
        if !video {
            return measureAuto(try openStill(source, preview: true), with: inputGrade, mode: mode, scope: scope)
        }

        let clip = try await MediaFormats.prepareVideo(source)
        let info = try await Self.videoInfo(clip)
        let count = Int(min(5, max(1, (info.fps * info.duration * 0.8).rounded(.up))))
        let positions = (0..<count).map { index in
            info.duration * (count == 1 ? 0.5 : 0.1 + 0.8 * Double(index) / Double(count - 1))
        }
        var samples: [AutoAdjustment] = []
        var frameTimes: Set<Double> = []
        var lastError: Error?
        for position in positions {
            try Task.checkCancellation()
            do {
                let frame = try await videoFrame(from: clip, at: position, input: inputGrade.input)
                if frameTimes.insert(frame.time).inserted {
                    samples.append(measureAuto(frame.image, with: inputGrade, mode: mode, scope: scope))
                }
            } catch {
                try Task.checkCancellation()
                lastError = error
            }
        }
        if samples.isEmpty {
            do {
                let first = try await firstVideoFrame(from: clip, input: inputGrade.input)
                samples.append(measureAuto(first, with: inputGrade, mode: mode, scope: scope))
            } catch {
                try Task.checkCancellation()
                throw lastError ?? error
            }
        }
        func median(_ key: KeyPath<AutoAdjustment, Float>) -> Float {
            StylePercentiles.value(samples.map { $0[keyPath: key] }.sorted(), at: 0.5)
        }
        let gains = (0..<3).map { channel in
            StylePercentiles.value(samples.map { $0.whiteBalanceGains[channel] }.sorted(), at: 0.5)
        }
        return AutoAdjustment(mode: mode, scope: scope, sampleCount: samples.count,
                              exposureStops: median(\.exposureStops), gains: SIMD3(gains[0], gains[1], gains[2]),
                              blackPoint: median(\.blackPoint), whitePoint: median(\.whitePoint),
                              highlightPeak: median(\.highlightPeak))
    }

    /// Resolve source defaults and attach analysis once, before preview or export.
    /// Clear a prior adjustment when the source, input profile, or technical LUT changes.
    func preparedGrade(for source: URL, with grade: Grade) async throws -> Grade {
        var prepared = grade
        if !Self.isVideo(source) {
            prepared.input = .display
            prepared.technicalLook = nil
        }
        prepared.autoMode = grade.autoMode.resolved(for: source, input: prepared.input)
        if prepared.autoMode == .off {
            prepared.autoAdjustment = nil
        } else if prepared.autoAdjustment?.mode != prepared.autoMode {
            prepared.autoAdjustment = try await analyze(source: source, with: prepared)
        }
        return prepared
    }

    private func measureAuto(_ image: CIImage, with grade: Grade, mode: AutoMode,
                             scope: AutoAdjustment.Scope) -> AutoAdjustment {
        let normalized = normalize(image, with: grade)
        let extent = normalized.extent
        let longEdge = max(extent.width, extent.height)
        guard extent.width > 0, extent.height > 0, longEdge.isFinite else {
            return AutoAdjustment(mode: mode, scope: scope, sampleCount: 0)
        }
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
        return Self.autoAdjustment(pixels: pixels, mode: mode, scope: scope)
    }

    private static func autoAdjustment(pixels: [Float], mode: AutoMode,
                                       scope: AutoAdjustment.Scope) -> AutoAdjustment {
        let weights = SIMD3<Float>(0.2126, 0.7152, 0.0722)
        func linear(_ encoded: Float) -> Float {
            let x = max(0, encoded)
            return x < 0.081 ? x / 4.5 : pow((x + 0.099) / 1.099, 1 / 0.45)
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
        guard !samples.isEmpty else { return AutoAdjustment(mode: mode, scope: scope, sampleCount: 1) }
        let values = samples.map { dot($0, weights) }.sorted()
        let floor = StylePercentiles.value(values, at: 0.02)
        let ceiling = StylePercentiles.value(values, at: 0.95)
        var gains = SIMD3<Float>.one
        if mode.usesColor {
            var sum = SIMD3<Double>.zero
            var count = 0
            for pixel in samples {
                let y = dot(pixel, weights)
                guard y >= floor, y <= ceiling else { continue }
                sum += SIMD3<Double>(pixel)
                count += 1
            }
            if count > 0 {
                let average = SIMD3<Float>(sum / Double(count))
                let gray = dot(average, weights)
                if gray > 0.00001 {
                    // The symmetric square-root limits keep the ratio between
                    // any two color gains at or below 1.5.
                    let limit: Float = sqrt(1.5)
                    gains = simd_clamp(SIMD3<Float>(repeating: gray) / simd_max(average, SIMD3(repeating: 0.00001)),
                                       SIMD3(repeating: 1 / limit), SIMD3(repeating: limit))
                }
            }
        }
        guard mode.usesTone else {
            return AutoAdjustment(mode: mode, scope: scope, sampleCount: 1, gains: gains)
        }
        let toned = mode.usesColor ? samples.map { dot($0 * gains, weights) }.sorted() : values
        let median = StylePercentiles.value(toned, at: 0.5)
        let stops = min(2, max(-2, log2(0.18 / max(median, 0.00001))))
        let exposure = exp2(stops)
        let black = min(0.15, StylePercentiles.value(toned, at: 0.005) * exposure)
        let white = max(0.26, StylePercentiles.value(toned, at: 0.98) * exposure)
        let peak = max(white, StylePercentiles.value(toned, at: 1) * exposure)
        return AutoAdjustment(mode: mode, scope: scope, sampleCount: 1,
                              exposureStops: stops, gains: gains, blackPoint: black,
                              whitePoint: white, highlightPeak: peak)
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
