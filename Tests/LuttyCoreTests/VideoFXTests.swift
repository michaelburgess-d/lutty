import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct VideoFXTests {
    private static func makeTestFrame(width: Int = 64, height: Int = 36) -> CIImage {
        var rgba = [Float](repeating: 0, count: width * height * 4)
        for row in 0..<height {
            let y = Float(row) / Float(max(1, height - 1))
            for col in 0..<width {
                let x = Float(col) / Float(max(1, width - 1))
                // High-contrast checkerboard + colour gradient + bright highlight spot for bloom/blur/prism tests.
                let checker: Float = ((row / 4 + col / 4) % 2 == 0) ? 0.75 : 0.25
                let spot = (abs(col - width / 2) < 5 && abs(row - height / 2) < 5) ? Float(0.95) : Float(0.0)
                let idx = (row * width + col) * 4
                rgba[idx] = min(1.0, x * 0.6 + checker * 0.35 + spot)
                rgba[idx + 1] = min(1.0, y * 0.5 + checker * 0.3 + spot)
                rgba[idx + 2] = min(1.0, (1.0 - x) * 0.6 + checker * 0.25 + spot)
                rgba[idx + 3] = 1.0
            }
        }
        return CIImage(
            bitmapData: Data(bytes: rgba, count: rgba.count * MemoryLayout<Float>.size),
            bytesPerRow: width * 16,
            size: CGSize(width: width, height: height),
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
    }

    private static func renderPixels(_ image: CIImage, extent: CGRect, engine: GradeEngine) -> [Float] {
        let w = Int(extent.width)
        let h = Int(extent.height)
        var buf = [Float](repeating: 0, count: w * h * 4)
        engine.context.render(
            image,
            toBitmap: &buf,
            rowBytes: w * 16,
            bounds: extent,
            format: .RGBAf,
            colorSpace: GradeEngine.rec709
        )
        return buf
    }

    private static func meanAbsDiff(_ a: [Float], _ b: [Float]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var total = 0.0
        for i in stride(from: 0, to: a.count, by: 4) {
            total += abs(Double(a[i] - b[i])) + abs(Double(a[i + 1] - b[i + 1])) + abs(Double(a[i + 2] - b[i + 2]))
        }
        return total / Double((a.count / 4) * 3)
    }

    @Test func videoFXSpanEnvelopeAndKeyframedIntensityEvaluateAccurately() throws {
        let span = VideoFXSpan(
            kind: .lightLeak,
            intensity: 0.8,
            startTime: 1.0,
            endTime: 3.0,
            fadeIn: 0.5,
            fadeOut: 0.5
        )
        #expect(span.effectiveIntensity(at: 0.5) == 0.0)
        #expect(span.effectiveIntensity(at: 1.0) == 0.0)
        #expect(abs(span.effectiveIntensity(at: 1.25) - 0.4) < 1e-6)
        #expect(abs(span.effectiveIntensity(at: 2.0) - 0.8) < 1e-6)
        #expect(abs(span.effectiveIntensity(at: 2.75) - 0.4) < 1e-6)
        #expect(span.effectiveIntensity(at: 3.0) == 0.0)
        #expect(span.effectiveIntensity(at: 4.0) == 0.0)

        // Untimed whole-clip span stays active at t = 0.
        let untimed = VideoFXSpan(kind: .vhsRetro, intensity: 0.7)
        #expect(abs(untimed.effectiveIntensity(at: 0.0) - 0.7) < 1e-6)

        // Keyframed intensity overrides scalar.
        var keyframed = VideoFXSpan(kind: .glowPulse, intensity: 0.2)
        keyframed.intensityTrack.setKeyframe(at: 0.0, value: 0.1, easing: .linear)
        keyframed.intensityTrack.setKeyframe(at: 2.0, value: 0.9, easing: .linear)
        #expect(abs(keyframed.effectiveIntensity(at: 1.0) - 0.5) < 1e-6)

        // Codable round-trip.
        let encoded = try JSONEncoder().encode(span)
        let decoded = try JSONDecoder().decode(VideoFXSpan.self, from: encoded)
        #expect(decoded == span)
    }

    @Test func transformFXOffsetsAreDeterministicAndSeeded() {
        let shakeA = VideoFXSpan(kind: .cameraShake, intensity: 0.8, rate: 1.5, seed: 42)
        let shakeB = VideoFXSpan(kind: .cameraShake, intensity: 0.8, rate: 1.5, seed: 99)

        let sample1 = VideoFXSpan.combinedTransformOffset(spans: [shakeA], at: 1.23)
        let sample2 = VideoFXSpan.combinedTransformOffset(spans: [shakeA], at: 1.23)
        let sampleOtherSeed = VideoFXSpan.combinedTransformOffset(spans: [shakeB], at: 1.23)

        #expect(sample1 == sample2)
        #expect(sample1 != sampleOtherSeed)
        #expect(sample1.autoEdgeClamp)
        #expect(!sample1.isIdentity)

        let pulse = VideoFXSpan(kind: .zoomPulse, intensity: 0.9, rate: 1.0, startTime: 0.0, endTime: 4.0, fadeIn: 0.0, fadeOut: 0.0)
        let pulsePeak = VideoFXSpan.combinedTransformOffset(spans: [pulse], at: 0.15)
        #expect(pulsePeak.scale > 1.10)

        let freeze = VideoFXSpan(kind: .freezePop, intensity: 1.0, rate: 1.0, startTime: 1.0, endTime: 3.0, fadeIn: 0.0, fadeOut: 0.0)
        let freezeStart = VideoFXSpan.combinedTransformOffset(spans: [freeze], at: 1.01)
        let freezeLater = VideoFXSpan.combinedTransformOffset(spans: [freeze], at: 1.60)
        #expect(freezeStart.scale > freezeLater.scale)
    }

    @Test func allNineVideoFXRenderDeterministicallyOn64x36Frame() {
        let extent = CGRect(x: 0, y: 0, width: 64, height: 36)
        let source = Self.makeTestFrame(width: 64, height: 36)
        let engine = GradeEngine()
        let basePixels = Self.renderPixels(source, extent: extent, engine: engine)

        for kind in VideoFXKind.allCases {
            let span = VideoFXSpan(
                kind: kind,
                intensity: 0.85,
                rate: 1.2,
                seed: 7,
                startTime: 0.0,
                endTime: 4.0,
                fadeIn: 0.0,
                fadeOut: 0.0
            )
            let t = 0.18
            let out1: CIImage
            let out2: CIImage
            if kind.hasPixelFX {
                out1 = VideoFXRenderer.apply(spans: [span], to: source, at: t, canvasExtent: extent)
                out2 = VideoFXRenderer.apply(spans: [span], to: source, at: t, canvasExtent: extent)
            } else {
                let offset = VideoFXSpan.combinedTransformOffset(spans: [span], at: t)
                let stack = FrameTransformStack(sourceExtent: extent, cropBounds: extent, clipMotion: offset)
                out1 = stack.warpSourceImage(source, cropToOutput: true)
                out2 = stack.warpSourceImage(source, cropToOutput: true)
            }
            #expect(out1.extent == extent)
            let p1 = Self.renderPixels(out1, extent: extent, engine: engine)
            let p2 = Self.renderPixels(out2, extent: extent, engine: engine)
            #expect(p1 == p2, "\(kind.rawValue) must render deterministically")
            let allFinite = p1.allSatisfy(\.isFinite)
            #expect(allFinite, "\(kind.rawValue) must produce finite pixels")
            #expect(Self.meanAbsDiff(basePixels, p1) > 0.005, "\(kind.rawValue) must visibly alter pixels")
        }

        // Verify all 3 blur styles produce valid finite images distinct from source.
        for blurStyle in VideoBlurStyle.allCases {
            let span = VideoFXSpan(kind: .blur, intensity: 0.8, blurStyle: blurStyle)
            let blurred = VideoFXRenderer.apply(spans: [span], to: source, at: 1.0, canvasExtent: extent)
            #expect(blurred.extent == extent)
            let bp = Self.renderPixels(blurred, extent: extent, engine: engine)
            let blurFinite = bp.allSatisfy(\.isFinite)
            #expect(blurFinite)
            #expect(Self.meanAbsDiff(basePixels, bp) > 0.01)
        }
    }

    @Test func styleLayerDecisionTimeRangeCodableAndBlendModes() throws {
        // Default layer omits new keys in JSON for legacy byte-compatibility.
        let legacyLayer = StyleLayerDecision(name: "Warm", styleKey: StockLook.warm.rawValue, strength: 0.8)
        let legacyData = try JSONEncoder().encode(legacyLayer)
        let legacyDict = try #require(try JSONSerialization.jsonObject(with: legacyData) as? [String: Any])
        #expect(legacyDict["startTime"] == nil)
        #expect(legacyDict["endTime"] == nil)
        #expect(legacyDict["fadeIn"] == nil)
        #expect(legacyDict["fadeOut"] == nil)
        #expect(legacyDict["blendMode"] == nil)
        #expect(legacyLayer.timeEnvelope(at: nil) == 1.0)
        #expect(legacyLayer.timeEnvelope(at: 5.0) == 1.0)

        // Timed layer with smoothstep fadeIn/fadeOut and non-normal blendMode.
        let timed = StyleLayerDecision(
            name: "Warm Span",
            styleKey: StockLook.warm.rawValue,
            strength: 1.0,
            startTime: 2.0,
            endTime: 6.0,
            fadeIn: 1.0,
            fadeOut: 1.0,
            blendMode: .screen
        )
        #expect(timed.isTimeRanged)
        #expect(timed.timeEnvelope(at: 1.5) == 0.0)
        #expect(timed.timeEnvelope(at: 2.0) == 0.0)
        #expect(abs(timed.timeEnvelope(at: 2.5) - 0.5) < 1e-6)
        #expect(abs(timed.timeEnvelope(at: 4.0) - 1.0) < 1e-6)
        #expect(abs(timed.timeEnvelope(at: 5.5) - 0.5) < 1e-6)
        #expect(timed.timeEnvelope(at: 6.0) == 0.0)
        #expect(timed.timeEnvelope(at: nil) == 1.0)

        let encoded = try JSONEncoder().encode(timed)
        let decoded = try JSONDecoder().decode(StyleLayerDecision.self, from: encoded)
        #expect(decoded == timed)

        // Verify GradeEngine.applyStyleLayers skips timed layer outside its range and applies blendMode inside.
        let extent = CGRect(x: 0, y: 0, width: 32, height: 18)
        let src = Self.makeTestFrame(width: 32, height: 18)
        let engine = GradeEngine()
        let basePixels = Self.renderPixels(src, extent: extent, engine: engine)

        var brightAdj = PictureAdjustments()
        brightAdj.exposure = 1.2
        let adjSpan = StyleLayerDecision(
            name: "Brighten",
            strength: 0.9,
            adjustments: brightAdj,
            startTime: 1.0,
            endTime: 3.0,
            fadeIn: 0.25,
            fadeOut: 0.25,
            blendMode: .screen
        )

        let before = engine.applyStyleLayers(src, layers: [adjSpan], at: 0.5) { _ in nil }
        let during = engine.applyStyleLayers(src, layers: [adjSpan], at: 2.0) { _ in nil }
        let beforePx = Self.renderPixels(before, extent: extent, engine: engine)
        let duringPx = Self.renderPixels(during, extent: extent, engine: engine)

        #expect(Self.meanAbsDiff(basePixels, beforePx) < 1e-5)
        #expect(Self.meanAbsDiff(basePixels, duringPx) > 0.05)
    }
}
