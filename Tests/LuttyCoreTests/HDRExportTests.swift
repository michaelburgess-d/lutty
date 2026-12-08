import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import simd
@testable import LuttyCore
@testable import LuttyWorkflow

@Test(.fastTest, .timeLimit(.minutes(1)))
func complexityProbeDeadlineCleansUpStalledWriter() async throws {
    let directory = try scratchDirectory("LuttyComplexityDeadline")
    defer { try? FileManager.default.removeItem(at: directory) }
    let started = directory.appending(path: "writer-started")
    let exited = directory.appending(path: "worker-exited")
    let start = ContinuousClock.now
    let estimate = try await ContentComplexity.withProbeStaging(in: directory) { output in
        await ContentComplexity.withinDeadline(.milliseconds(250)) {
            defer { try? Data([1]).write(to: exited) }
            do {
                try Data([1]).write(to: output)
                try Data([1]).write(to: started)
                try await ContentComplexity.waitForWriterCompletion { _ in
                    // Model an AVAssetWriter that never invokes its finalization callback.
                }
                return 1
            } catch {
                return nil
            }
        }
    }
    #expect(estimate == nil)
    #expect(ContinuousClock.now - start < .seconds(1))
    #expect(FileManager.default.fileExists(atPath: started.path))
    let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(!remaining.contains { $0.hasPrefix("lutty-complexity-") })
    let exitDeadline = ContinuousClock.now.advanced(by: .seconds(1))
    while !FileManager.default.fileExists(atPath: exited.path), ContinuousClock.now < exitDeadline {
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(FileManager.default.fileExists(atPath: exited.path))
}

// HDR and wide-gamut delivery: BT.2100 HLG/PQ input and HLG output transforms, Apple Log,
// still colour spaces and gamut mapping, BT.1886 viewing, preset policy and the complexity probe.

private func signalPatch(_ rgb: SIMD3<Float>, width: CGFloat = 4, height: CGFloat = 4) -> CIImage {
    let color = CIColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), colorSpace: GradeEngine.rec709)!
    return CIImage(color: color).cropped(to: CGRect(x: 0, y: 0, width: width, height: height))
}

private func workingPixel(_ image: CIImage, engine: GradeEngine, at point: CGPoint = CGPoint(x: 1, y: 1),
                          colorSpace: CGColorSpace = GradeEngine.rec709) -> SIMD3<Float> {
    var pixel = [Float](repeating: 0, count: 4)
    pixel.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                              bounds: CGRect(x: point.x, y: point.y, width: 1, height: 1),
                              format: .RGBAf, colorSpace: colorSpace)
    }
    return SIMD3(pixel[0], pixel[1], pixel[2])
}

private func close(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ tolerance: Float) -> Bool {
    simd_reduce_max(simd_abs(a - b)) <= tolerance
}

private func scratchDirectory(_ prefix: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    return directory
}

/// A Display P3 bitmap. `CIColor` constants are clamped to the working gamut, decoded images are not.
private func p3Red(width: Int = 4, height: Int = 4) -> CIImage {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    for pixel in 0..<(width * height) {
        bytes[pixel * 4] = 255
        bytes[pixel * 4 + 3] = 255
    }
    return CIImage(bitmapData: Data(bytes), bytesPerRow: width * 4, size: CGSize(width: width, height: height),
                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!)
}

private func imageProperties(_ url: URL) throws -> [String: Any] {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
}

private func sRGBEncode(_ linear: Float) -> Float {
    linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1 / 2.4) - 0.055
}

@Suite(.timeLimit(.minutes(1))) struct HDRColorTests {
    @Test(.fastTest) func bt2100ReferenceAnchors() {
        // BT.2408: 75% HLG is the 203 cd/m² reference white on a 1000 cd/m² display; 38% HLG is the 26 cd/m² grey.
        #expect(abs(HDRMath.hlgInverseOETF(0.75) - 0.26496) < 0.0001)
        #expect(abs(HDRMath.hlgDisplayNits(SIMD3(repeating: 0.75)).x - 203) < 0.5)
        #expect(abs(HDRMath.hlgDisplayNits(SIMD3(repeating: 0.38)).x - 26.1) < 0.3)
        #expect(abs(HDRMath.pqSignal(nits: 203) - 0.58069) < 0.0001)
        #expect(abs(HDRMath.pqNits(HDRMath.pqSignal(nits: 1000)) - 1000) < 0.5)
        for signal in stride(from: Float(0), through: 1, by: 0.05) {
            #expect(abs(HDRMath.hlgOETF(HDRMath.hlgInverseOETF(signal)) - signal) < 0.0001)
            #expect(abs(HDRMath.pqSignal(nits: HDRMath.pqNits(signal)) - signal) < 0.0002)
        }
        // HLG OOTF and its inverse agree for neutral and coloured display light.
        for nits in [SIMD3<Float>(203, 203, 203), SIMD3<Float>(600, 120, 40), SIMD3<Float>(5, 26, 80)] {
            let round = HDRMath.hlgDisplayNits(HDRMath.hlgSignal(displayNits: nits))
            #expect(close(round, nits, max(0.5, nits.max() * 0.002)))
        }
    }

    @Test(.fastTest) func toneMappingIsAnchoredMonotonicAndInvertible() {
        let knee = HDRToneMapping.knee
        #expect(HDRToneMapping.toSDR(knee) == knee)
        #expect(abs(HDRToneMapping.toSDR(HDRToneMapping.peakNits / HDRToneMapping.referenceWhiteNits) - 1) < 0.00001)
        var previous: Float = -1
        for step in 0...500 {
            let light = Float(step) / 100
            let sdr = HDRToneMapping.toSDR(light)
            #expect(sdr >= previous)
            previous = sdr
            if light <= HDRToneMapping.peakNits / HDRToneMapping.referenceWhiteNits {
                #expect(abs(HDRToneMapping.fromSDR(sdr) - light) < 0.0005 * max(1, light))
            }
        }
        // Reference white lands at 80% SDR linear (91% signal), leaving room for highlights.
        #expect(abs(HDRToneMapping.toSDR(1) - 0.8) < 0.0001)
    }

    @Test(.fastTest) func toneMappingKneeComesFromTheReferenceWhiteAndPeakAnchors() {
        // Both anchors hold at once: BT.2408 reference white at 80% SDR linear, 1000 cd/m² at SDR white.
        let knee = HDRToneMapping.knee
        #expect(knee > 0.59 && knee < 0.6)
        #expect(abs(HDRToneMapping.toSDR(1) - HDRToneMapping.referenceWhiteSDR) < 0.00001)
        #expect(abs(HDRToneMapping.fromSDR(HDRToneMapping.referenceWhiteSDR) - 1) < 0.0001)
        // The shoulder leaves the identity with slope 1, so there is no visible kink at the knee.
        let step: Float = 0.001
        #expect(abs((HDRToneMapping.toSDR(knee + step) - knee) / step - 1) < 0.01)
        // 75% HLG (reference white) lands on the 80% SDR level in the working encoding.
        let white = HDRToneMapping.workingValue(signal: SIMD3(repeating: 0.75), transfer: .hlg)
        #expect(abs(white.x - pow(0.8, 1 / HDRToneMapping.displayGamma)) < 0.0005)
    }

    @Test(.fastTest) func hdrInputKernelMatchesReferenceAndPlacesHLGAndPQWhiteTogether() {
        let engine = GradeEngine()
        let cases: [(SIMD3<Float>, VideoTransfer)] = [
            (SIMD3(repeating: 0.75), .hlg), (SIMD3(repeating: 0.38), .hlg), (SIMD3(repeating: 1.0), .hlg),
            (SIMD3(0.9, 0.35, 0.2), .hlg), (SIMD3(0.2, 0.8, 0.3), .hlg),
            (SIMD3(repeating: HDRMath.pqSignal(nits: 203)), .pq), (SIMD3(repeating: 0.75), .pq),
            (SIMD3(0.7, 0.5, 0.4), .pq),
        ]
        for (signal, transfer) in cases {
            let gpu = workingPixel(HDRTransform.working(fromSignal: signalPatch(signal), transfer: transfer), engine: engine)
            let cpu = HDRToneMapping.workingValue(signal: signal, transfer: transfer)
            #expect(close(gpu, cpu, 0.003), "\(transfer) \(signal): \(gpu) vs \(cpu)")
            #expect(gpu.min() >= 0 && gpu.max() <= 1.0001)
        }
        let hlgWhite = HDRToneMapping.workingValue(signal: SIMD3(repeating: 0.75), transfer: .hlg)
        let pqWhite = HDRToneMapping.workingValue(signal: SIMD3(repeating: HDRMath.pqSignal(nits: 203)), transfer: .pq)
        #expect(close(hlgWhite, pqWhite, 0.003))
        #expect(abs(hlgWhite.x - pow(0.8, 1 / 2.4)) < 0.002)
        // BT.2408 grey keeps the SDR grey-card level (26/203 linear under BT.1886).
        let grey = HDRToneMapping.workingValue(signal: SIMD3(repeating: 0.38), transfer: .hlg)
        #expect(abs(grey.x - pow(26.1 / 203, 1 / 2.4)) < 0.004)
    }

    @Test(.fastTest) func hdrDecodeConvertsTheTaggedPrimaries() throws {
        // A PQ patch whose light, relative to reference white, stays below the knee and inside Rec.709 after
        // conversion, so the working value is the converted light under the 2.4 display gamma alone.
        let engine = GradeEngine()
        let level = { (light: Float) -> UInt8 in UInt8((HDRMath.pqSignal(nits: light * 203) * 255).rounded()) }
        let bytes = (level(0.30), level(0.18), level(0.10))
        let signal = SIMD3<Float>(Float(bytes.0), Float(bytes.1), Float(bytes.2)) / 255
        let light = SIMD3(HDRMath.pqNits(signal.x), HDRMath.pqNits(signal.y), HDRMath.pqNits(signal.z)) / 203
        // Independent reference: CoreGraphics' colour conversion of the same linear light to linear sRGB (Rec.709).
        func reference(_ space: CFString) throws -> SIMD3<Float> {
            let source = try #require(CGColorSpace(name: space))
            let target = try #require(CGColorSpace(name: CGColorSpace.extendedLinearSRGB))
            let components: [CGFloat] = [CGFloat(light.x), CGFloat(light.y), CGFloat(light.z), 1]
            let color = try #require(CGColor(colorSpace: source, components: components)?
                .converted(to: target, intent: .relativeColorimetric, options: nil)?.components)
            let linear = SIMD3<Float>(Float(color[0]), Float(color[1]), Float(color[2]))
            #expect(linear.min() > 0 && linear.max() < HDRToneMapping.knee, "the patch must avoid projection and the shoulder")
            return SIMD3(pow(linear.x, 1 / 2.4), pow(linear.y, 1 / 2.4), pow(linear.z, 1 / 2.4))
        }
        func decoded(primaries: CFString?) throws -> SIMD3<Float> {
            var created: CVPixelBuffer?
            #expect(CVPixelBufferCreate(nil, 4, 4, kCVPixelFormatType_32BGRA, nil, &created) == kCVReturnSuccess)
            let pixels = try #require(created)
            CVPixelBufferLockBaseAddress(pixels, [])
            let base = try #require(CVPixelBufferGetBaseAddress(pixels)).assumingMemoryBound(to: UInt8.self)
            for y in 0..<4 {
                for x in 0..<4 {
                    let pixel = base.advanced(by: y * CVPixelBufferGetBytesPerRow(pixels) + x * 4)
                    (pixel[0], pixel[1], pixel[2], pixel[3]) = (bytes.2, bytes.1, bytes.0, 255)
                }
            }
            CVPixelBufferUnlockBaseAddress(pixels, [])
            CVBufferSetAttachment(pixels, kCVImageBufferTransferFunctionKey,
                                  kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
            if let primaries { CVBufferSetAttachment(pixels, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate) }
            return workingPixel(engine.videoFrame(pixels, orientation: .identity, input: .display), engine: engine)
        }

        let p3 = try decoded(primaries: kCVImageBufferColorPrimaries_P3_D65)
        let p3Reference = try reference(CGColorSpace.extendedLinearDisplayP3)
        #expect(close(p3, p3Reference, 0.004), "P3 PQ decodes to \(p3), reference \(p3Reference)")
        let rec2020Reference = try reference(CGColorSpace.extendedLinearITUR_2020)
        let rec2020Cases: [(String, CFString?)] = [("BT.2020", kCVImageBufferColorPrimaries_ITU_R_2020), ("untagged", nil)]
        for (label, primaries) in rec2020Cases {
            let value = try decoded(primaries: primaries)
            #expect(close(value, rec2020Reference, 0.004), "\(label) PQ decodes to \(value)")
        }
        // The two readings differ by far more than the tolerance, so reading P3 as BT.2020 would fail above.
        #expect(abs(p3Reference.x - rec2020Reference.x) > 0.03)
        // The CPU reference uses the same primaries.
        let cpu = HDRToneMapping.workingValue(signal: signal, transfer: .pq,
                                              primaries: HDRPrimaries(attachment: kCVImageBufferColorPrimaries_P3_D65 as String))
        #expect(close(cpu, p3Reference, 0.002))
        #expect(HDRPrimaries(attachment: nil) == .rec2020)
        #expect(HDRPrimaries(attachment: kCVImageBufferColorPrimaries_ITU_R_709_2 as String) == .rec709)
        // Rec.709 primaries convert to themselves.
        let identity = HDRPrimaries.rec709.toRec709
        #expect(close(identity.0, SIMD3(1, 0, 0), 0.0001) && close(identity.1, SIMD3(0, 1, 0), 0.0001)
                && close(identity.2, SIMD3(0, 0, 1), 0.0001))
    }

    @Test(.fastTest) func hlgOutputMatchesReferenceAndRoundTripsHDRSignal() {
        let engine = GradeEngine()
        // SDR white sits at reference white (75% HLG); SDR grey at the 38% HLG grey.
        let white = workingPixel(HDRTransform.hlgSignal(signalPatch(.one), sourceIsHDR: false), engine: engine)
        #expect(close(white, SIMD3(repeating: 0.75), 0.002))
        let greyWorking = SIMD3<Float>(repeating: pow(26.1 / 203, 1 / 2.4))
        let grey = workingPixel(HDRTransform.hlgSignal(signalPatch(greyWorking), sourceIsHDR: false), engine: engine)
        #expect(close(grey, SIMD3(repeating: 0.38), 0.003))
        for working in [SIMD3<Float>(0.2, 0.5, 0.8), SIMD3<Float>(0.95, 0.6, 0.3), SIMD3<Float>(repeating: 1)] {
            for hdr in [false, true] {
                let gpu = workingPixel(HDRTransform.hlgSignal(signalPatch(working), sourceIsHDR: hdr), engine: engine)
                #expect(close(gpu, HDRToneMapping.hlgSignal(working: working, sourceIsHDR: hdr), 0.003))
            }
        }
        // HLG in → working → HLG out restores the source signal for colours inside Rec.709.
        for signal in [SIMD3<Float>(repeating: 0.75), SIMD3<Float>(repeating: 0.95), SIMD3<Float>(repeating: 0.3),
                       SIMD3<Float>(0.62, 0.55, 0.5), SIMD3<Float>(0.85, 0.8, 0.78)] {
            let working = HDRTransform.working(fromSignal: signalPatch(signal), transfer: .hlg)
            let restored = workingPixel(HDRTransform.hlgSignal(working, sourceIsHDR: true), engine: engine)
            #expect(close(restored, signal, 0.006), "\(signal) → \(restored)")
        }
    }

    @Test(.fastTest) func extendedLinearViewerInterfaceRestoresHeadroom() {
        let engine = GradeEngine()
        let sdrWhite = workingPixel(HDRTransform.extendedLinear(signalPatch(.one), sourceIsHDR: false), engine: engine)
        #expect(close(sdrWhite, .one, 0.001))
        let hdrPeak = workingPixel(HDRTransform.extendedLinear(signalPatch(.one), sourceIsHDR: true), engine: engine)
        #expect(close(hdrPeak, SIMD3(repeating: 1000 / 203), 0.02))
        let mid = SIMD3<Float>(0.5, 0.4, 0.3)
        let midLight = workingPixel(HDRTransform.extendedLinear(signalPatch(mid), sourceIsHDR: true), engine: engine)
        #expect(close(midLight, HDRToneMapping.extendedLinear(working: mid, sourceIsHDR: true), 0.002))
    }

    @Test(.fastTest) func appleLogAdapterMatchesReferenceAndLandsOnSLog3Anchors() {
        #expect(!InputProfile.appleLog.usesSonyCodeValues && InputProfile.slog3Cine.usesSonyCodeValues)
        #expect(InputProfile.appleLog.sonyKernelProfile == .slog3Gamut3)
        #expect(InputProfile.appleLog.isLog && InputProfile.appleLog.rawValue == "appleLog")
        for profile in InputProfile.allCases {
            #expect(InputProfile(cliName: profile.cliName) == profile)
            #expect(InputProfile(cliName: profile.rawValue) == profile)
        }
        // Apple Log white paper anchors: scene 0 → 0.1505, 18% grey → 0.4883.
        #expect(abs(HDRMath.appleLogEncode(0) - 0.15048) < 0.0001)
        #expect(abs(HDRMath.appleLogEncode(0.18) - 0.48827) < 0.0001)
        for scene in [Float(-0.05), 0, 0.005, 0.18, 0.9, 6] {
            #expect(abs(HDRMath.appleLogDecode(HDRMath.appleLogEncode(scene)) - scene) < 0.0001 * max(1, scene))
        }
        // Neutral Apple Log reaches the scene kernel as the S-Log3 code for the same scene light.
        let grey = CameraLog.sonyCode(appleLog: SIMD3(repeating: HDRMath.appleLogEncode(0.18)))
        #expect(close(grey, SIMD3(repeating: 420.0 / 1023), 0.0005))
        let black = CameraLog.sonyCode(appleLog: SIMD3(repeating: HDRMath.appleLogEncode(0)))
        #expect(close(black, SIMD3(repeating: 95.0 / 1023), 0.0005))
        #expect(abs(SonyColor.decode(grey.x) - 0.18) < 0.001)

        let engine = GradeEngine()
        for signal in [SIMD3<Float>(repeating: 0.4883), SIMD3<Float>(0.55, 0.45, 0.35), SIMD3<Float>(0.2, 0.6, 0.7), SIMD3<Float>(repeating: 0.9)] {
            let gpu = workingPixel(CameraLog.sonyCodeImage(signalPatch(signal), input: .appleLog), engine: engine)
            #expect(close(gpu, CameraLog.sonyCode(appleLog: signal), 0.002))
        }
        let untouched = signalPatch(SIMD3(0.3, 0.4, 0.5))
        #expect(CameraLog.sonyCodeImage(untouched, input: .slog3Cine) === untouched)
    }

    @Test(.fastTest, arguments: [InputProfile.hlg, .pq])
    func explicitHDRIsVideoOnlyInDefaultsAndAutomation(_ profile: InputProfile) throws {
        let video = URL(fileURLWithPath: "/clips/clip.mp4")
        let still = URL(fileURLWithPath: "/clips/photo.png")
        let raw = URL(fileURLWithPath: "/clips/photo.ARW")
        #expect(profile.cliName == profile.rawValue)
        #expect(InputProfile(cliName: profile.cliName) == profile)
        #expect(InputProfile.videoProfiles.contains(profile))
        #expect(!InputProfile.rawStillProfiles.contains(profile))
        #expect(InputProfile.allCases.filter(\.isLog) == [.slog3Cine, .slog3Gamut3, .appleLog])
        #expect(!profile.isSceneReferred)
        #expect(profile.supported(for: video) == profile)
        #expect(profile.supported(for: still) == .display)
        #expect(PreviewMedia.defaultInput(for: video, inherited: profile, detected: .some(.appleLog)) == profile)
        #expect(PreviewMedia.defaultInput(for: raw, inherited: profile) == .display)
        #expect(AutoMode.folderDefault.resolved(for: video, input: profile) == .off)

        let before = Grade()
        var after = before
        after.input = profile
        #expect(!after.rendersScene)
        let step = try #require(try AutomationStep.capture(before: before, after: after, title: "Change Input"))
        let workflow = AutomationWorkflow(name: "Set HDR input", steps: [step])
        let data = try JSONEncoder().encode(workflow)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let steps = object?["steps"] as? [[String: Any]]
        #expect(steps?.first?["input"] as? String == profile.rawValue)

        let restored = try JSONDecoder().decode(AutomationWorkflow.self, from: data)
        #expect(restored.requiresVideo)
        let prepared = try restored.prepared(availableStyles: [:])
        let applied = try prepared.apply(to: before, isVideo: true)
        #expect(applied.input == profile)
        #expect(throws: LuttyError.self) { try prepared.apply(to: before, isVideo: false) }
    }

    @Test(.fastTest) func bt1886ViewingTransformUsesPureGamma24() {
        let engine = GradeEngine()
        let grey = signalPatch(SIMD3(repeating: 0.5))
        let standard = workingPixel(ViewingTransform.standard.apply(to: grey), engine: engine, colorSpace: GradeEngine.sRGB)
        let reference = workingPixel(ViewingTransform.bt1886.apply(to: grey), engine: engine, colorSpace: GradeEngine.sRGB)
        #expect(close(standard, workingPixel(grey, engine: engine, colorSpace: GradeEngine.sRGB), 0.0005))
        #expect(abs(reference.x - sRGBEncode(pow(0.5, 2.4))) < 0.01)
        #expect(reference.x < standard.x - 0.03)
        // White and black are unchanged.
        let white = workingPixel(ViewingTransform.bt1886.apply(to: signalPatch(.one)), engine: engine, colorSpace: GradeEngine.sRGB)
        #expect(close(white, .one, 0.003))
    }

    @Test(.fastTest) func stillGamutMappingKeepsInGamutColourAndPreservesHue() {
        for rgb in [SIMD3<Float>(0.3, 0.6, 0.9), SIMD3<Float>(1, 0, 0), SIMD3<Float>(0, 0, 0), SIMD3<Float>(1, 1, 1), SIMD3<Float>(0.02, 0.5, 1)] {
            #expect(StillGamutMapping.map(rgb) == rgb)
        }
        // Display P3 red in linear sRGB has negative green and blue.
        let p3RedLinear = SIMD3<Float>(1.2249402, -0.0420570, -0.0196376)
        let mapped = StillGamutMapping.map(p3RedLinear)
        #expect(mapped.min() >= 0 && mapped.max() <= 1)
        #expect(mapped.x == 1 && mapped.y < 0.001 && mapped.z < 0.05)
        // Two different out-of-gamut colours stay different (a per-channel clip maps both to pure red).
        let deeper = StillGamutMapping.map(SIMD3(1.2249402, -0.0420570, -0.0896376))
        #expect(!close(mapped, deeper, 0.005))
        // Values above white still clip per channel, as before.
        #expect(StillGamutMapping.map(SIMD3(1.6, 0.4, 0.2)) == SIMD3(1, 0.4, 0.2))

        // The kernel leaves in-gamut working colour unchanged and agrees with the reference out of gamut.
        let engine = GradeEngine()
        let inGamut = signalPatch(SIMD3(0.3, 0.6, 0.9))
        #expect(close(workingPixel(StillGamutMapping.apply(inGamut, to: .sRGB), engine: engine),
                      workingPixel(inGamut, engine: engine), 0.001))
        let red = p3Red()
        let linearSRGB = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        let srgb = workingPixel(StillGamutMapping.apply(red, to: .sRGB), engine: engine, colorSpace: linearSRGB)
        #expect(srgb.min() >= -0.002 && srgb.max() <= 1.002 && srgb.x > 0.99)
        // A Display P3 still keeps P3 red where the working image carries it.
        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let p3Out = workingPixel(StillGamutMapping.apply(red, to: .displayP3), engine: engine, colorSpace: linearP3)
        #expect(close(p3Out, SIMD3(1, 0, 0), 0.01), "Working space clipped P3 red: \(p3Out)")
    }

    @Test(.fastTest) func gradeKeywordRecordsRenderingForBuiltInLogRendering() {
        var grade = Grade()
        #expect(!ProductionExport.gradeKeyword(grade).contains("Rendering="))
        grade.input = .slog3Cine
        grade.rendering = .punchy
        #expect(ProductionExport.gradeKeyword(grade).hasSuffix("Input=S-Log3 / S-Gamut3.Cine | Rendering=Punchy"))
        grade.input = .appleLog
        #expect(ProductionExport.gradeKeyword(grade).contains("Input=Apple Log / Rec.2020 | Rendering=Punchy"))
    }
}

@Suite(.timeLimit(.minutes(1))) struct DeliveryPolicyTests {
    private static let video = URL(fileURLWithPath: "/synthetic.mp4")
    private static let still = URL(fileURLWithPath: "/synthetic.png")
    private static let hd = CGRect(x: 0, y: 0, width: 1920, height: 1080)

    private func plan(_ preset: String, _ settings: [String: String] = [:], fps: Double = 30,
                      source: URL = Self.video, ext: String = "mp4") throws -> ProductionExport.Plan {
        let configuration = try ProductionExport.Configuration(source: source, preset: preset, settings: settings)
        return try configuration.resolve(bounds: Self.hd, grade: Grade(), aspect: "keep", ext: ext,
                                         duration: source == Self.video ? 5 : nil,
                                         fps: source == Self.video ? fps : nil)
    }

    @Test(.fastTest) func youTubeUsesTenBitHEVCAndHighFrameRateBitrates() throws {
        let uhd30 = try plan("youtube-4k")
        #expect(uhd30.codec == "hevc-10bit" && uhd30.dynamicRange == .sdr && uhd30.videoBitrate == 45_000_000)
        let uhd60 = try plan("youtube-4k", fps: 60)
        #expect(uhd60.videoBitrate == 60_000_000)
        let uhd5994 = try plan("youtube-4k", fps: 60_000.0 / 1001)
        #expect(uhd5994.videoBitrate == 60_000_000)
        let hlg60 = try plan("youtube-4k", ["dynamicRange": "hlg"], fps: 50)
        #expect(hlg60.dynamicRange == .hlg && hlg60.videoBitrate == 80_000_000)
        let hd = try plan("youtube-1080p", ["codec": "h264"])
        #expect(hd.codec == "h264" && hd.videoBitrate == 8_000_000)
        #expect(throws: (any Error).self) { try plan("youtube-4k", ["codec": "h264", "dynamicRange": "hlg"]) }
        #expect(throws: (any Error).self) { try plan("youtube-4k", ["codec": "prores-422"]) }
        // Fit to Target Size keeps H.264 for SDR social delivery.
        let budget = try ProductionExport.Configuration(source: Self.video, preset: "youtube-1080p",
                                                         settings: ["targetBytes": "50000000"])
        #expect(budget.videoCodec == "h264")
    }

    @Test(.fastTest) func hlgNeedsATenBitCodecAndIsTaggedInThePlan() throws {
        let master = try plan("high-def-video", ["dynamicRange": "hlg"], ext: "mov")
        #expect(master.dynamicRange == .hlg && master.codec == "prores-422")
        let custom = try plan("custom", ["dynamicRange": "hlg"])
        #expect(custom.codec == "hevc-10bit" && custom.dynamicRange == .hlg)
        #expect(throws: (any Error).self) { try plan("custom", ["dynamicRange": "hlg", "codec": "h264"]) }
        #expect(throws: (any Error).self) { try plan("custom", ["dynamicRange": "pq"]) }
        let budget = try ProductionExport.Configuration(source: Self.video, preset: "custom",
                                                         settings: ["dynamicRange": "hlg", "targetBytes": "20000000"])
        #expect(budget.videoCodec == "hevc-10bit")
        #expect(try plan("instagram-feed").dynamicRange == .sdr)
        #expect(throws: (any Error).self) { try plan("instagram-feed", ["dynamicRange": "hlg"]) }
    }

    @Test(.fastTest) func highDefHLGTargetKeepsTheBudgetBitrateOnEveryAttempt() throws {
        // Target-size planning measures the source file, so plan against a small real file.
        let directory = try scratchDirectory("LuttyHLGTarget")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.mov")
        try Data(count: 4_000_000).write(to: source)
        let bounds = CGRect(x: 0, y: 0, width: 1280, height: 720)
        let duration = 10.0
        func plan(_ settings: [String: String], planningBytes: Int64? = nil) throws -> ProductionExport.Plan {
            let configuration = try ProductionExport.Configuration(source: source, preset: "high-def-video",
                                                                    settings: settings)
            return try configuration.resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "mov",
                                             duration: duration, fps: 30, planningBytes: planningBytes)
        }
        func videoBytes(_ plan: ProductionExport.Plan) throws -> Int64 {
            let rate = try #require(plan.videoBitrate)
            return Int64((Double(rate) * duration / 8).rounded(.up))
        }

        // The uncapped master keeps half a bit per pixel per frame.
        let master = try plan(["dynamicRange": "hlg", "codec": "hevc-10bit"])
        #expect(master.codec == "hevc-10bit" && master.dynamicRange == .hlg)
        #expect(master.videoBitrate == 13_824_000 && master.estimatedBytes == nil && master.targetBytes == nil)

        // A 2.5 MB cap selects HEVC 10-bit and keeps the budget's rate at unchanged dimensions.
        let target: Int64 = 2_500_000
        let capped = try plan(["dynamicRange": "hlg", "targetBytes": String(target)])
        #expect(capped.codec == "hevc-10bit" && capped.dynamicRange == .hlg)
        #expect(capped.width == 1280 && capped.height == 720 && capped.targetBytes == target)
        let cappedRate = try #require(capped.videoBitrate)
        #expect(cappedRate < 2_000_000, "Capped HLG requested \(cappedRate) bps")
        // The estimate is the requested rate plus container and safety overhead, within the target.
        let estimate = try #require(capped.estimatedBytes)
        let cappedVideoBytes = try videoBytes(capped)
        #expect(cappedVideoBytes <= estimate && estimate <= target)
        #expect(estimate - cappedVideoBytes <= 2048 + target * 3 / 100 + 1)

        // A retry's smaller planning budget lowers the requested rate and its estimate together.
        let planning = Int64(Double(target) * 0.84)
        let retry = try plan(["dynamicRange": "hlg", "targetBytes": String(target)], planningBytes: planning)
        let retryRate = try #require(retry.videoBitrate)
        let retryEstimate = try #require(retry.estimatedBytes)
        #expect(retryRate < cappedRate && retryEstimate < estimate && retryEstimate <= planning)
        let retryVideoBytes = try videoBytes(retry)
        #expect(retryVideoBytes <= retryEstimate)
        #expect(retryEstimate - retryVideoBytes <= 2048 + planning * 3 / 100 + 1)
    }

    @Test(.fastTest) func stillColourSpaceBitDepthAndViewingSettings() throws {
        let png = try plan("custom", ["format": "png", "colorSpace": "display-p3", "bitDepth": "16", "viewing": "bt1886"],
                           source: Self.still, ext: "png")
        #expect(png.stillColorSpace == .displayP3 && png.stillBitDepth == 16 && png.viewingTransform == .bt1886)
        let jpeg = try plan("custom", ["format": "jpeg"], source: Self.still, ext: "jpg")
        #expect(jpeg.stillColorSpace == .sRGB && jpeg.stillBitDepth == 8 && jpeg.viewingTransform == .standard)
        #expect(throws: (any Error).self) {
            try plan("custom", ["format": "jpeg", "bitDepth": "16"], source: Self.still, ext: "jpg")
        }
        let master = try plan("high-def-image", ["colorSpace": "display-p3"], source: Self.still, ext: "tiff")
        #expect(master.stillColorSpace == .displayP3 && master.stillBitDepth == 16)
        let adobe = try plan("high-def-image", ["colorSpace": "adobe-rgb"], source: Self.still, ext: "tiff")
        #expect(adobe.stillColorSpace == .adobeRGB && adobe.stillBitDepth == 16)
        #expect(throws: (any Error).self) { try plan("high-def-image", ["colorSpace": "cmyk"], source: Self.still, ext: "tiff") }
        #expect(throws: (any Error).self) { try plan("instagram-feed", ["colorSpace": "display-p3"], source: Self.still, ext: "jpg") }
    }

    @Test(.fastTest) func planJSONCarriesNewFieldsAndOldJSONDecodes() throws {
        let original = try plan("custom", ["dynamicRange": "hlg"])
        let decoded = try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONEncoder().encode(original))
        #expect(decoded.dynamicRange == .hlg && decoded.viewingTransform == .standard)
        var legacy = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        for key in ["dynamicRange", "stillColorSpace", "stillBitDepth", "viewingTransform", "contentComplexity"] {
            legacy.removeValue(forKey: key)
        }
        let old = try JSONDecoder().decode(ProductionExport.Plan.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.dynamicRange == .sdr && old.stillColorSpace == .sRGB && old.contentComplexity == nil)
    }

    @Test(.fastTest) func complexityScalesTheTargetSizeLadder() throws {
        func budget(_ complexity: Double?) throws -> DeliveryBudget.VideoPlan {
            var settings = ["targetBytes": "8000000"]
            let request = try DeliveryBudget.Request(reading: &settings)
            return try request.video(size: CGSize(width: 1920, height: 1080), frameRate: .rate30, duration: 20,
                                     audioTrackCount: 0, sourceBytes: 40_000_000, targetBytes: 8_000_000,
                                     planningBytes: 8_000_000, efficientCodec: false, complexity: complexity)
        }
        let typical = try budget(nil)
        #expect(try budget(1).size == typical.size)
        let busy = try budget(2)
        let simple = try budget(0.5)
        #expect(busy.size.width < typical.size.width)
        #expect(simple.size.width >= typical.size.width)
        #expect(simple.frameRate == .rate30)
        // Out-of-range probe results are clamped to the supported range.
        let clamped = try budget(100)
        let ceiling = try budget(ContentComplexity.range.upperBound)
        #expect(clamped.size == ceiling.size && clamped.frameRate == ceiling.frameRate)

        let bpp = try #require(ContentComplexity.gopBitsPerPixel(keyBytes: [3000], interBytes: [600, 600], pixels: 1000))
        #expect(abs(bpp - (3000 + 600 * 29) / 30.0 * 8 / 1000) < 1e-9)
        #expect(ContentComplexity.gopBitsPerPixel(keyBytes: [], interBytes: [1], pixels: 1) == nil)
    }

    @Test(.fastTest) func videoDownscaleUsesLanczosAndMatchesTheStillPath() throws {
        // One-pixel stripes: bilinear minification leaves strong moiré; Lanczos averages them out.
        let stripes = CIFilter(name: "CIStripesGenerator", parameters: [
            "inputColor0": CIColor(red: 0, green: 0, blue: 0, colorSpace: GradeEngine.rec709)!,
            "inputColor1": CIColor(red: 1, green: 1, blue: 1, colorSpace: GradeEngine.rec709)!,
            "inputWidth": 1, "inputSharpness": 1,
        ])!.outputImage!.cropped(to: CGRect(x: 0, y: 0, width: 256, height: 144))
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: 256, height: 144)
        let settings = ["longEdge": "60"]
        let videoPlan = try ProductionExport.Configuration(source: Self.video, preset: "custom", settings: settings)
            .resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "mp4", duration: 1, fps: 30)
        let stillPlan = try ProductionExport.Configuration(source: Self.still, preset: "custom",
                                                            settings: settings.merging(["format": "png"]) { $1 })
            .resolve(bounds: bounds, grade: Grade(), aspect: "keep", ext: "png")
        #expect(videoPlan.width == stillPlan.width && videoPlan.height == stillPlan.height)
        let video = ProductionExport.render(stripes, plan: videoPlan, grade: Grade(), engine: engine, opaque: true)
        let still = ProductionExport.render(stripes, plan: stillPlan, grade: Grade(), engine: engine, opaque: true)
        let resampled = ProductionExport.resample(stripes, to: CGSize(width: videoPlan.width, height: videoPlan.height))
        var values: [Float] = []
        for x in stride(from: 3, to: videoPlan.width - 3, by: 3) {
            let point = CGPoint(x: x, y: videoPlan.height / 2)
            let a = workingPixel(video, engine: engine, at: point)
            #expect(close(a, workingPixel(still, engine: engine, at: point), 0.01))
            #expect(close(a, workingPixel(resampled, engine: engine, at: point), 0.01))
            values.append(a.x)
        }
        let mean = values.reduce(0, +) / Float(values.count)
        let deviation = sqrt(values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count))
        #expect(deviation < 0.03, "Downscaled stripes deviate by \(deviation)")
    }
}

// MARK: - Media tier: encoded HDR vectors

@Suite(.serialized, .timeLimit(.minutes(2))) struct HDRMediaTests {
    @Test(.tags(.media), .mediaTest) func hlgExportIsTaggedTenBitAndRoundTripsColour() async throws {
        let directory = try scratchDirectory("LuttyHLG")
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "sdr.mp4")
        try await writeTestVideo(to: source, width: 64, height: 36, frameCount: 6) { _ in (200, 100, 50) }

        let hlg = directory.appending(path: "hlg.mp4")
        var grade = Grade()
        grade.autoMode = .off
        try await ProductionExport.run(source: source, grade: grade, destination: hlg, preset: "custom", aspect: "keep",
                                       includeLocation: false, settings: ["codec": "hevc-10bit", "dynamicRange": "hlg"])
        let probe = try await MediaFormats.probe(hlg)
        let tags = try #require(probe.videoTracks.first)
        #expect(tags.codec == "hevc")
        #expect(tags.colorPrimaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String))
        #expect(tags.colorTransfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String))
        #expect(tags.colorMatrix == (kCVImageBufferYCbCrMatrix_ITU_R_2020 as String))
        let track = try #require(try await AVURLAsset(url: hlg).loadTracks(withMediaType: .video).first)
        #expect(try await VideoTransfer.of(track) == .hlg)
        let formats = try await track.load(.formatDescriptions)
        if let depth = formats.first.flatMap({ CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int }) {
            #expect(depth == 10)
        }

        // SDR colour below the shoulder survives SDR → HLG → SDR, which also checks the 2020 YCbCr matrix.
        let engine = GradeEngine()
        let sdr = workingPixel(try await engine.firstVideoFrame(from: source, input: .display), engine: engine,
                               at: CGPoint(x: 32, y: 18))
        let back = workingPixel(try await engine.firstVideoFrame(from: hlg, input: .display), engine: engine,
                                at: CGPoint(x: 32, y: 18))
        #expect(close(sdr, back, 0.02), "SDR \(sdr) → HLG → \(back)")

        // An HLG source re-exported as HLG restores its own signal (highlights included).
        let again = directory.appending(path: "hlg-again.mov")
        try await ProductionExport.run(source: hlg, grade: grade, destination: again, preset: "high-def-video",
                                       aspect: "keep", includeLocation: false, settings: ["dynamicRange": "hlg"])
        let reDecoded = workingPixel(try await engine.firstVideoFrame(from: again, input: .display), engine: engine,
                                     at: CGPoint(x: 32, y: 18))
        #expect(close(reDecoded, back, 0.015))
        // The same source exported as SDR keeps the SDR rendition the viewer shows.
        let sdrAgain = directory.appending(path: "sdr-again.mp4")
        try await ProductionExport.run(source: hlg, grade: grade, destination: sdrAgain, preset: "custom",
                                       aspect: "keep", includeLocation: false, settings: ["codec": "hevc-10bit"])
        let sdrTrack = try #require(try await AVURLAsset(url: sdrAgain).loadTracks(withMediaType: .video).first)
        #expect(try await VideoTransfer.of(sdrTrack) == .sdr)
        let sdrDecoded = workingPixel(try await engine.firstVideoFrame(from: sdrAgain, input: .display), engine: engine,
                                      at: CGPoint(x: 32, y: 18))
        #expect(close(sdrDecoded, back, 0.015))
    }

    @Test(.tags(.media), .mediaTest, .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
    func encodedHLGAndPQReferenceWhiteDecodeToTheSameWorkingValue() async throws {
        let tools = try FFmpegTools()
        let directory = try scratchDirectory("LuttyHDRVectors")
        defer { try? FileManager.default.removeItem(at: directory) }
        // 10-bit video-range luma codes: HLG 75% = 721, PQ 203 cd/m² = 573, HLG 38% grey = 397.
        let width = 96, height = 32
        let codes: [UInt16] = [721, 573, 397]
        var luma = Data()
        for _ in 0..<height {
            for x in 0..<width {
                var code = codes[x / 32].littleEndian
                withUnsafeBytes(of: &code) { luma.append(contentsOf: $0) }
            }
        }
        var neutral = UInt16(512).littleEndian
        let chromaSample = withUnsafeBytes(of: &neutral) { Data($0) }
        var chroma = Data()
        for _ in 0..<(width / 2 * height / 2) { chroma.append(chromaSample) }
        var raw = Data()
        for _ in 0..<3 { raw.append(luma); raw.append(chroma); raw.append(chroma) }
        let yuv = directory.appending(path: "codes.yuv")
        try raw.write(to: yuv)

        func encode(_ transfer: String, to url: URL) async throws {
            _ = try await FFmpegCall.run(tools.ffmpeg, arguments: [
                "-v", "error", "-nostdin", "-y", "-f", "rawvideo", "-pix_fmt", "yuv420p10le",
                "-s", "\(width)x\(height)", "-r", "25", "-i", yuv.path,
                "-vf", "setparams=range=tv:colorspace=bt2020nc:color_primaries=bt2020:color_trc=\(transfer)",
                "-c:v", "libx265", "-pix_fmt", "yuv420p10le",
                "-x265-params", "lossless=1:log-level=error:range=limited:colormatrix=bt2020nc:colorprim=bt2020:transfer=\(transfer)",
                "-tag:v", "hvc1", url.path,
            ], title: "encode HDR test vector")
        }
        let hlg = directory.appending(path: "hlg.mp4")
        let pq = directory.appending(path: "pq.mp4")
        try await encode("arib-std-b67", to: hlg)
        try await encode("smpte2084", to: pq)

        let engine = GradeEngine()
        let hlgFrame = try await engine.firstVideoFrame(from: hlg, input: .display)
        let pqFrame = try await engine.firstVideoFrame(from: pq, input: .display)
        let referenceWhite = Float(pow(0.8, 1 / 2.4))
        let hlgWhite = workingPixel(hlgFrame, engine: engine, at: CGPoint(x: 16, y: 16))
        let pqWhite = workingPixel(pqFrame, engine: engine, at: CGPoint(x: 48, y: 16))
        #expect(close(hlgWhite, SIMD3(repeating: referenceWhite), 0.01), "HLG white \(hlgWhite)")
        #expect(close(pqWhite, SIMD3(repeating: referenceWhite), 0.01), "PQ white \(pqWhite)")
        let hlgGrey = workingPixel(hlgFrame, engine: engine, at: CGPoint(x: 80, y: 16))
        #expect(abs(hlgGrey.y - Float(pow(26.1 / 203, 1 / 2.4))) < 0.012, "HLG grey \(hlgGrey)")

        let mistagged = directory.appending(path: "hlg-with-709-transfer.mp4")
        try await encode("bt709", to: mistagged)
        let probe = try await MediaFormats.probe(mistagged)
        #expect(probe.videoTracks.first?.colorTransfer == kCVImageBufferTransferFunction_ITU_R_709_2 as String)

        let ordinaryFrame = try await engine.firstVideoFrame(from: mistagged, input: .display)
        let forcedFrame = try await engine.firstVideoFrame(from: mistagged, input: .hlg)
        let whitePoint = CGPoint(x: 16, y: 16)
        let greyPoint = CGPoint(x: 80, y: 16)
        let ordinaryWhite = workingPixel(ordinaryFrame, engine: engine, at: whitePoint)
        let forcedWhite = workingPixel(forcedFrame, engine: engine, at: whitePoint)
        let forcedGrey = workingPixel(forcedFrame, engine: engine, at: greyPoint)
        #expect(ordinaryWhite.x < forcedWhite.x - 0.1)
        #expect(close(forcedWhite, hlgWhite, 0.01))
        #expect(close(forcedGrey, hlgGrey, 0.01))
        let forcedPQ = try await engine.firstVideoFrame(from: mistagged, input: .pq)
        let pqWhitePoint = CGPoint(x: 48, y: 16)
        #expect(close(workingPixel(forcedPQ, engine: engine, at: pqWhitePoint), pqWhite, 0.01))
        #expect(!close(workingPixel(ordinaryFrame, engine: engine, at: pqWhitePoint), pqWhite, 0.1))

        var grade = Grade()
        grade.input = .hlg
        grade.autoMode = .off
        let sdr = directory.appending(path: "forced-hlg-to-sdr.mp4")
        try await ProductionExport.run(source: mistagged, grade: grade, destination: sdr, preset: "custom",
                                       aspect: "keep", includeLocation: false, settings: ["codec": "hevc-10bit"])
        let sdrFrame = try await engine.firstVideoFrame(from: sdr, input: .display)
        #expect(close(workingPixel(sdrFrame, engine: engine, at: whitePoint), forcedWhite, 0.015))
        #expect(close(workingPixel(sdrFrame, engine: engine, at: greyPoint), forcedGrey, 0.015))
    }

    @Test(.tags(.media), .mediaTest) func p3StillExportEmbedsProfileAndSixteenBitPNG() async throws {
        let directory = try scratchDirectory("LuttyP3")
        defer { try? FileManager.default.removeItem(at: directory) }
        let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
        let source = directory.appending(path: "p3.png")
        let engine = GradeEngine()
        try engine.context.writePNGRepresentation(of: p3Red(width: 32, height: 16), to: source, format: .RGBA16, colorSpace: p3)

        var grade = Grade()
        grade.autoMode = .off
        let wide = directory.appending(path: "wide.png")
        try await ProductionExport.run(source: source, grade: grade, destination: wide, preset: "custom", aspect: "keep",
                                       includeLocation: false,
                                       settings: ["format": "png", "colorSpace": "display-p3", "bitDepth": "16"])
        let properties = try imageProperties(wide)
        #expect(properties[kCGImagePropertyDepth as String] as? Int == 16)
        #expect((properties[kCGImagePropertyProfileName as String] as? String)?.contains("P3") == true)
        let wideImage = try engine.openStill(wide)
        let linearP3 = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        #expect(close(workingPixel(wideImage, engine: engine, at: CGPoint(x: 16, y: 8), colorSpace: linearP3),
                      SIMD3(1, 0, 0), 0.02))

        let narrow = directory.appending(path: "narrow.jpg")
        try await ProductionExport.run(source: source, grade: grade, destination: narrow, preset: "custom",
                                       aspect: "keep", includeLocation: false, settings: ["format": "jpeg"])
        let narrowProperties = try imageProperties(narrow)
        #expect((narrowProperties[kCGImagePropertyProfileName as String] as? String)?.contains("sRGB") == true)
        let srgb = workingPixel(try engine.openStill(narrow), engine: engine, at: CGPoint(x: 16, y: 8), colorSpace: GradeEngine.sRGB)
        #expect(srgb.x > 0.97 && srgb.y < 0.3 && srgb.z < 0.3)
    }

    @Test(.tags(.media), .mediaTest) func complexityProbeRanksNoiseAboveFlatColour() async throws {
        let directory = try scratchDirectory("LuttyComplexity")
        defer { try? FileManager.default.removeItem(at: directory) }
        let flat = directory.appending(path: "flat.mp4")
        let busy = directory.appending(path: "busy.mp4")
        try await writeTestVideo(to: flat, width: 160, height: 90, frameCount: 30) { _ in (90, 120, 150) }
        try await writeTestVideo(to: busy, width: 160, height: 90, frameCount: 30) { frame in
            (UInt8((frame * 97) % 256), UInt8((frame * 53) % 256), UInt8((frame * 151) % 256))
        }
        guard let flatBits = try await ContentComplexity.measure(AVURLAsset(url: flat), efficientCodec: true),
              let busyBits = try await ContentComplexity.measure(AVURLAsset(url: busy), efficientCodec: true) else {
            // Constant-quality encoding is unavailable on this Mac; planning falls back to the fixed floors.
            return
        }
        #expect(busyBits > flatBits)
        let multiplier = await ContentComplexity.multiplier(source: flat, timeline: TimelineEdits(),
                                                            asset: AVURLAsset(url: flat), efficientCodec: true)
        #expect(multiplier.map { ContentComplexity.range.contains($0) } ?? true)
    }
}
