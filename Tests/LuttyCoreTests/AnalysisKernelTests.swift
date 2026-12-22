import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// The fast analysis kernels against the scalar code they replaced, which is kept here as the reference.
/// Every comparison is exact, because the results are stored and drive rendering.
@Suite("Analysis kernels", .fastTest, .timeLimit(.minutes(1)))
struct AnalysisKernelTests {
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private typealias Flow = MaskOpticalFlow.FlowField

    /// Random displacements, a few of which are missing, infinite or far outside the image.
    private static func flow(width: Int, height: Int, magnitude: Float, using random: inout SplitMix) -> Flow {
        var vectors = (0..<width * height * 2).map { _ in Float.random(in: -magnitude...magnitude, using: &random) }
        for value in [Float.nan, .infinity, -.infinity, 1e9, -1e9] {
            vectors[Int.random(in: vectors.indices, using: &random)] = value
        }
        return Flow(width: width, height: height, vectors: vectors)
    }

    private static func floats(_ count: Int, using random: inout SplitMix) -> [Float] {
        (0..<count).map { _ in Float.random(in: 0...1, using: &random) }
    }

    private static func bits(_ values: [Float]) -> [UInt32] { values.map(\.bitPattern) }

    private static let sizes: [(width: Int, height: Int, flowWidth: Int, flowHeight: Int)] = [
        (37, 23, 16, 12), (64, 36, 64, 36), (1, 9, 3, 3), (9, 1, 4, 2),
    ]

    @Test func flowSamplerMatchesSampleDisplacement() {
        var random = SplitMix(state: 1)
        for size in Self.sizes {
            let flow = Self.flow(width: size.flowWidth, height: size.flowHeight, magnitude: 6, using: &random)
            var points: [(Float, Float)] = [(.nan, 1), (1, .nan), (0, 0)]
            for _ in 0..<400 {
                points.append((Float.random(in: -20...80, using: &random), Float.random(in: -20...80, using: &random)))
            }
            flow.withSampler(imageWidth: size.width, imageHeight: size.height) { sampler in
                for (x, y) in points {
                    let expected = flow.sampleDisplacement(
                        atPixelX: x, y: y, imageWidth: size.width, imageHeight: size.height
                    )
                    let actual = sampler.displacement(atPixelX: x, y: y)
                    #expect(actual.dx.bitPattern == expected.dx.bitPattern)
                    #expect(actual.dy.bitPattern == expected.dy.bitPattern)
                }
            }
        }
    }

    // MARK: - Masks

    private static func scalarBilinear(_ pixels: [UInt8], width: Int, height: Int, x: Float, y: Float) -> Float {
        let x0 = Int(floor(x))
        let y0 = Int(floor(y))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let wx = x - Float(x0)
        let wy = y - Float(y0)
        let v00 = Float(pixels[y0 * width + x0])
        let v10 = Float(pixels[y0 * width + x1])
        let v01 = Float(pixels[y1 * width + x0])
        let v11 = Float(pixels[y1 * width + x1])
        return (v00 * (1 - wx) + v10 * wx) * (1 - wy) + (v01 * (1 - wx) + v11 * wx) * wy
    }

    private static func scalarWarp(_ previous: [UInt8], width: Int, height: Int, backward: Flow, forward: Flow?) -> [UInt8] {
        var warped = [UInt8](repeating: 0, count: width * height)
        let disocclusionLimit = max(2.0, 0.02 * Float(min(width, height)))
        for y in 0..<height {
            for x in 0..<width {
                let (bdx, bdy) = backward.sampleDisplacement(
                    atPixelX: Float(x), y: Float(y), imageWidth: width, imageHeight: height
                )
                let sx = Float(x) + bdx
                let sy = Float(y) + bdy
                if sx < 0 || sy < 0 || sx > Float(width - 1) || sy > Float(height - 1) { continue }
                if let forward {
                    let (fdx, fdy) = forward.sampleDisplacement(
                        atPixelX: sx, y: sy, imageWidth: width, imageHeight: height
                    )
                    if hypot(bdx + fdx, bdy + fdy) > disocclusionLimit { continue }
                }
                let value = scalarBilinear(previous, width: width, height: height, x: sx, y: sy)
                warped[y * width + x] = UInt8(min(255, max(0, Int(value.rounded()))))
            }
        }
        return warped
    }

    private static func scalarMaskEMA(
        current: [UInt8], previous: [UInt8], backward: Flow, width: Int, height: Int
    ) -> [UInt8] {
        let motionThreshold = max(2.0, 0.015 * Float(min(width, height)))
        var blended = current
        for y in 0..<height {
            for x in 0..<width {
                let (bdx, bdy) = backward.sampleDisplacement(
                    atPixelX: Float(x), y: Float(y), imageWidth: width, imageHeight: height
                )
                guard hypot(bdx, bdy) <= motionThreshold else { continue }
                let sx = Float(x) + bdx
                let sy = Float(y) + bdy
                guard sx >= 0, sy >= 0, sx <= Float(width - 1), sy <= Float(height - 1) else { continue }
                let warped = scalarBilinear(previous, width: width, height: height, x: sx, y: sy)
                let index = y * width + x
                let value = 0.75 * Float(current[index]) + 0.25 * warped
                blended[index] = UInt8(min(255, max(0, Int(value.rounded()))))
            }
        }
        return blended
    }

    @Test func maskKernelsMatchScalarCode() {
        var random = SplitMix(state: 2)
        for size in Self.sizes {
            let count = size.width * size.height
            for magnitude: Float in [0.5, 3, 20] {
                let current = (0..<count).map { _ in UInt8.random(in: 0...255, using: &random) }
                let previous = (0..<count).map { _ in UInt8.random(in: 0...255, using: &random) }
                let backward = Self.flow(width: size.flowWidth, height: size.flowHeight, magnitude: magnitude, using: &random)
                let forward = Self.flow(width: size.flowWidth, height: size.flowHeight, magnitude: magnitude, using: &random)
                for forward in [forward, nil] {
                    let warped = MaskOpticalFlow.warpMask(
                        previous, width: size.width, height: size.height, backwardFlow: backward, forwardFlow: forward
                    )
                    #expect(warped == Self.scalarWarp(
                        previous, width: size.width, height: size.height, backward: backward, forward: forward
                    ))
                }
                let blended = MaskOpticalFlow.temporalEMA(
                    current: current, previous: previous, backwardFlow: backward, width: size.width, height: size.height
                )
                #expect(blended == Self.scalarMaskEMA(
                    current: current, previous: previous, backward: backward, width: size.width, height: size.height
                ))

                var intersection = 0
                var union = 0
                for index in 0..<count {
                    let (a, b) = (current[index] >= 128, previous[index] >= 128)
                    if a && b { intersection += 1 }
                    if a || b { union += 1 }
                }
                #expect(MaskOpticalFlow.maskIoU(current, previous) == (union > 0 ? Double(intersection) / Double(union) : 1))
            }
        }
    }

    // MARK: - Depth

    private static func scalarBilinear(_ data: [Float], width: Int, height: Int, x: Float, y: Float) -> Float {
        let cx = min(Float(width - 1), max(0, x))
        let cy = min(Float(height - 1), max(0, y))
        let x0 = Int(floor(cx))
        let y0 = Int(floor(cy))
        let x1 = min(width - 1, x0 + 1)
        let y1 = min(height - 1, y0 + 1)
        let fx = cx - Float(x0)
        let fy = cy - Float(y0)
        let v00 = data[y0 * width + x0]
        let v10 = data[y0 * width + x1]
        let v01 = data[y1 * width + x0]
        let v11 = data[y1 * width + x1]
        return (v00 * (1 - fx) + v10 * fx) * (1 - fy) + (v01 * (1 - fx) + v11 * fx) * fy
    }

    private static func scalarDepthWarp(
        first: [Float], second: [Float], width: Int, height: Int, backward: Flow, forward: Flow?,
        prevLuma: [Float]?, currLuma: [Float]?
    ) -> DepthStabilizer.WarpedFields {
        let count = width * height
        var firstOut = [Float](repeating: 0, count: count)
        var secondOut = firstOut
        var weights = firstOut
        var motion = firstOut
        var lumaDiff: [Float]? = prevLuma != nil && currLuma != nil ? firstOut : nil
        for y in 0..<height {
            for x in 0..<width {
                let index = y * width + x
                let (bdx, bdy) = backward.sampleDisplacement(
                    atPixelX: Float(x), y: Float(y), imageWidth: width, imageHeight: height
                )
                let sx = Float(x) + bdx
                let sy = Float(y) + bdy
                motion[index] = hypot(bdx, bdy)
                guard sx >= 0, sy >= 0, sx <= Float(width - 1), sy <= Float(height - 1) else { continue }
                if let forward {
                    let (fdx, fdy) = forward.sampleDisplacement(
                        atPixelX: sx, y: sy, imageWidth: width, imageHeight: height
                    )
                    if hypot(bdx + fdx, bdy + fdy) > DepthStabilizer.flowConsistencyLimitPx { continue }
                }
                if let prevLuma, let currLuma {
                    let diff = abs(scalarBilinear(prevLuma, width: width, height: height, x: sx, y: sy) - currLuma[index])
                    lumaDiff?[index] = diff
                    if diff > DepthStabilizer.lumaMismatchLimit { continue }
                }
                firstOut[index] = scalarBilinear(first, width: width, height: height, x: sx, y: sy)
                secondOut[index] = scalarBilinear(second, width: width, height: height, x: sx, y: sy)
                weights[index] = 1
            }
        }
        return DepthStabilizer.WarpedFields(
            first: firstOut, second: secondOut, weights: weights, motion: motion, lumaDiff: lumaDiff
        )
    }

    private static func scalarDepthEMA(aligned: [Float], warped: DepthStabilizer.WarpedFields) -> [Float] {
        aligned.indices.map { i in
            let dCurr = aligned[i]
            if warped.weights[i] <= 0.01 { return dCurr }
            let dPrev = warped.second[i]
            let motionWeight = min(Float(1.0), warped.motion[i] / 8.0)
            let colorDiff: Float = warped.lumaDiff?[i] ?? abs(dCurr - dPrev)
            let colorDiffWeight = min(Float(1.0), colorDiff / 0.15)
            let base = DepthStabilizer.baseAlpha
            let alpha = min(Float(0.95), base + (1.0 - base) * motionWeight * colorDiffWeight)
            let blended = alpha * dCurr + (1.0 - alpha) * dPrev
            return min(1.0, max(0.0, blended))
        }
    }

    private static func scalarHuber(source x: [Float], target y: [Float], weights: [Float], a: Float, b: Float) -> (Float, Float) {
        let pA = Double(a)
        let pB = Double(b)
        var da = 1.0
        var db = 0.0
        let delta = Double(DepthStabilizer.huberDelta)
        for iteration in 0..<3 {
            var (sw, su, sy, suu, suy) = (0.0, 0.0, 0.0, 0.0, 0.0)
            for i in x.indices {
                let bw = Double(weights[i])
                guard bw > 1e-4 else { continue }
                let xi = Double(x[i])
                let yi = Double(y[i])
                guard xi.isFinite, yi.isFinite else { continue }
                let ui = pA * xi + pB
                guard ui.isFinite else { continue }
                var w = bw
                if iteration > 0 {
                    let residual = abs(da * ui + db - yi)
                    if residual > delta { w *= delta / residual }
                }
                sw += w
                su += w * ui
                sy += w * yi
                suu += w * ui * ui
                suy += w * ui * yi
            }
            guard sw > 1e-5 else { return (a, b) }
            let reg = Double(Float(0.02)) * sw
            let m00 = suu + reg
            let m11 = sw + reg
            let r0 = suy + reg * 1.0
            let det = m00 * m11 - su * su
            guard abs(det) > 1e-10 else { break }
            let nextDA = (r0 * m11 - sy * su) / det
            let nextDB = (m00 * sy - su * r0) / det
            guard nextDA.isFinite, nextDB.isFinite, nextDA >= 0.1, nextDA <= 10 else { break }
            da = nextDA
            db = nextDB
        }
        return (Float(da * pA), Float(da * pB + db))
    }

    @Test func depthKernelsMatchScalarCode() {
        var random = SplitMix(state: 3)
        for size in Self.sizes {
            let count = size.width * size.height
            for magnitude: Float in [0.5, 4, 20] {
                var first = Self.floats(count, using: &random)
                first[count / 2] = .nan
                let second = Self.floats(count, using: &random)
                let aligned = Self.floats(count, using: &random)
                let luma = Self.floats(count, using: &random).map { 0.5 + $0 * 0.15 }
                let nextLuma = Self.floats(count, using: &random).map { 0.5 + $0 * 0.15 }
                let backward = Self.flow(width: size.flowWidth, height: size.flowHeight, magnitude: magnitude, using: &random)
                let forward = Self.flow(width: size.flowWidth, height: size.flowHeight, magnitude: magnitude, using: &random)
                for (forward, usesLuma) in [(forward as Flow?, true), (forward, false), (nil, true), (nil, false)] {
                    let actual = DepthStabilizer.warpTwoFloatFields(
                        first: first, second: second, width: size.width, height: size.height,
                        backwardFlow: backward, forwardFlow: forward,
                        prevLuma: usesLuma ? luma : nil, currLuma: usesLuma ? nextLuma : nil
                    )
                    let expected = Self.scalarDepthWarp(
                        first: first, second: second, width: size.width, height: size.height,
                        backward: backward, forward: forward,
                        prevLuma: usesLuma ? luma : nil, currLuma: usesLuma ? nextLuma : nil
                    )
                    #expect(Self.bits(actual.first) == Self.bits(expected.first))
                    #expect(Self.bits(actual.second) == Self.bits(expected.second))
                    #expect(Self.bits(actual.weights) == Self.bits(expected.weights))
                    #expect(Self.bits(actual.motion) == Self.bits(expected.motion))
                    #expect(actual.lumaDiff.map(Self.bits) == expected.lumaDiff.map(Self.bits))

                    let blended = DepthStabilizer.temporalEMA(
                        aligned: aligned, warped: actual, width: size.width, height: size.height
                    )
                    #expect(Self.bits(blended) == Self.bits(Self.scalarDepthEMA(aligned: aligned, warped: expected)))

                    let fit = DepthStabilizer.solveHuberAffine(
                        source: actual.first, target: aligned, validWeights: actual.weights, priorA: 1.1, priorB: -0.05
                    )
                    let reference = Self.scalarHuber(
                        source: expected.first, target: aligned, weights: expected.weights, a: 1.1, b: -0.05
                    )
                    #expect(fit.a.bitPattern == reference.0.bitPattern)
                    #expect(fit.b.bitPattern == reference.1.bitPattern)
                }
            }
        }
    }

    @Test func depthResultQuantizesOnDemand() {
        var random = SplitMix(state: 4)
        let inverse = Self.floats(64, using: &random) + [.nan, .infinity]
        let lazy = DepthInferenceResult(rawInverseDepth: inverse, width: 66, height: 1)
        #expect(lazy.pixels == CoreMLDepthBackend.quantizeInverseDepth(inverse))
        let supplied = DepthInferenceResult(pixels: [1, 2], rawInverseDepth: [0, 1], width: 2, height: 1)
        #expect(supplied.pixels == [1, 2])
    }

    // MARK: - Brush tracking

    private static func scalarScore(_ patch: BrushMotionTracker.TemplatePatch, _ pixels: [Float], _ rowWidth: Int, _ x: Int, _ y: Int) -> Float {
        var sum: Float = 0
        var sumSq: Float = 0
        var dot: Float = 0
        for row in 0..<patch.height {
            for col in 0..<patch.width {
                let v = pixels[(y + row) * rowWidth + x + col]
                sum += v
                sumSq += v * v
                dot += v * patch.values[row * patch.width + col]
            }
        }
        let variance = max(0, sumSq - (sum * sum) / Float(patch.width * patch.height))
        let denom = variance.squareRoot()
        guard denom > 1e-4 else { return 0 }
        return dot / denom
    }

    @Test func templateSearchMatchesScalarCode() throws {
        var random = SplitMix(state: 5)
        let (width, height) = (61, 47)
        var noise = Self.floats(width * height, using: &random)
        // A flat area scores 0, and a repeated one gives equal best scores.
        for y in 0..<20 { for x in 0..<24 { noise[y * width + x] = 0.5 } }
        let repeating = (0..<width * height).map { index -> Float in
            let column = (index % width) % 8
            let row = (index / width) % 4
            return Float(column * 3 + row) / 32
        }

        for pixels in [noise, repeating] {
            for (patchWidth, patchHeight) in [(16, 16), (17, 21)] {
                // Zero mean and unit length, as the tracker's templates are, which keeps scores within ±1.
                var values = Self.floats(patchWidth * patchHeight, using: &random)
                let mean = values.reduce(0, +) / Float(values.count)
                values = values.map { $0 - mean }
                let length = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
                values = values.map { $0 / length }
                let patch = BrushMotionTracker.TemplatePatch(
                    width: patchWidth, height: patchHeight, values: values, hasTexture: true
                )
                let fullX = 0...(width - patchWidth)
                let fullY = 0...(height - patchHeight)
                for step in [1, 2] {
                    let areas: [(ClosedRange<Int>, ClosedRange<Int>)] = [
                        (fullX, fullY), (3...9, 5...9), (7...7, 0...3), (12...fullX.upperBound, 4...4),
                    ]
                    for (xRange, yRange) in areas {
                        var best: (x: Int, y: Int, score: Float) = (0, 0, -2)
                        for y in stride(from: yRange.lowerBound, through: yRange.upperBound, by: step) {
                            for x in stride(from: xRange.lowerBound, through: xRange.upperBound, by: step) {
                                let score = Self.scalarScore(patch, pixels, width, x, y)
                                #expect(patch.score(in: pixels, width: width, x: x, y: y).bitPattern == score.bitPattern)
                                if score > best.score { best = (x, y, score) }
                            }
                        }
                        let found = try #require(patch.bestMatch(
                            in: pixels, width: width, xRange: xRange, yRange: yRange, step: step
                        ))
                        #expect(found.x == best.x && found.y == best.y)
                        #expect(found.score.bitPattern == best.score.bitPattern)
                    }
                }
            }
        }
    }

    // MARK: - Moments

    @Test func slidingMedianMatchesSorting() {
        var random = SplitMix(state: 6)
        let values = (0..<300).map { _ in (Double.random(in: -80...0, using: &random) * 4).rounded() / 4 }
        var sliding = MomentAnalyzer.SlidingMedian(values)
        for index in values.indices {
            let window = max(0, index - 40)..<min(values.count, index + 13)
            let sorted = values[window].sorted()
            let middle = sorted.count / 2
            let expected = sorted.count % 2 == 1 ? sorted[middle] : 0.5 * (sorted[middle - 1] + sorted[middle])
            #expect(sliding.median(of: window) == expected)
        }
    }

    // MARK: - Brush masks

    private static func strokes(using random: inout SplitMix) -> [StyleBrushStroke] {
        (0..<7).map { index in
            StyleBrushStroke(
                points: (0..<4).map { _ in
                    StyleMaskPoint(x: Double.random(in: 0...1, using: &random), y: Double.random(in: 0...1, using: &random))
                },
                radius: Double.random(in: 0.03...0.2, using: &random), hardness: 0.4, erases: index % 3 == 2
            )
        }
    }

    private static func bytes(_ image: CGImage?) throws -> Data {
        let data = try #require(image?.dataProvider?.data)
        return data as Data
    }

    @Test func addingStrokesGivesTheSameBytesAsDrawingAll() throws {
        var random = SplitMix(state: 7)
        let strokes = Self.strokes(using: &random)
        let (width, height) = (96, 54)
        let matte = try #require(SmartMatteResult.makeGray8Image(
            pixels: (0..<width * height).map { UInt8(truncatingIfNeeded: $0 * 7) }, width: width, height: height
        ))
        let layer = UUID()
        for count in 1...strokes.count {
            let some = Array(strokes.prefix(count))
            let key = "incremental-\(layer)"
            #expect(try Self.bytes(MaskEdgeRefinement.compositeBrushStrokes(some, over: matte, cacheKey: key))
                == Self.bytes(MaskEdgeRefinement.compositeBrushStrokes(some, over: matte, cacheKey: "\(key)-\(count)")))
            #expect(try Self.bytes(MaskEdgeRefinement.brushAffineRaster(for: some, layerID: layer, width: width, height: height))
                == Self.bytes(MaskEdgeRefinement.brushAffineRaster(for: some, layerID: UUID(), width: width, height: height)))
        }
    }

    @Test func layerMasksContinueUndoAndRedraw() throws {
        var random = SplitMix(state: 8)
        let strokes = Self.strokes(using: &random)
        let extent = CGRect(x: 0, y: 0, width: 96, height: 54)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])
        func render(_ image: CIImage?) throws -> [Float] {
            let image = try #require(image)
            var pixels = [Float](repeating: 0, count: 96 * 54 * 4)
            pixels.withUnsafeMutableBytes { raw in
                context.render(image, toBitmap: raw.baseAddress!, rowBytes: 96 * 16, bounds: extent, format: .RGBAf, colorSpace: nil)
            }
            return pixels
        }
        let cache = StyleMaskCache()
        let layer = UUID()
        // Add strokes, undo one, then draw a different one.
        var versions: [[StyleBrushStroke]] = (1...strokes.count).map { Array(strokes.prefix($0)) }
        let undone = Array(strokes.dropLast())
        versions += [undone, undone + [strokes[0]], [strokes[1]]]
        for version in versions {
            let actual = try render(cache.mask(for: layer, strokes: version, extent: extent))
            let expected = try render(StyleMaskCache().mask(for: UUID(), strokes: version, extent: extent))
            #expect(actual == expected)
        }
    }
}
