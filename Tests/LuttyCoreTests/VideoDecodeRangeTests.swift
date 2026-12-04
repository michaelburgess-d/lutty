import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import Testing
import simd
@testable import LuttyCore

private func renderWorkingRGB(_ image: CIImage, at point: CGPoint, engine: GradeEngine) -> SIMD3<Float> {
    var pixel = [Float](repeating: 0, count: 4)
    pixel.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 16,
                              bounds: CGRect(x: point.x, y: point.y, width: 1, height: 1),
                              format: .RGBAf, colorSpace: GradeEngine.rec709)
    }
    return SIMD3(pixel[0], pixel[1], pixel[2])
}

private func inverseRec709OETF(_ value: Float) -> Float {
    value < 0.081 ? value / 4.5 : pow((value + 0.099) / 1.099, 1.0 / 0.45)
}

private func makeScratchDirectory(_ prefix: String = "LuttyVideoDecode") throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func writeSyntheticYUV10(to url: URL, width: Int, height: Int, codes: [UInt16], frames: Int = 5) throws {
    let stripeWidth = width / codes.count
    var yRow = Data(capacity: width * 2)
    for x in 0..<width {
        var code = codes[min(x / stripeWidth, codes.count - 1)].littleEndian
        withUnsafeBytes(of: &code) { yRow.append(contentsOf: $0) }
    }
    var yPlane = Data(capacity: width * height * 2)
    for _ in 0..<height { yPlane.append(yRow) }

    var mid = UInt16(512).littleEndian
    let chromaSample = withUnsafeBytes(of: &mid) { Data($0) }
    var cPlane = Data(capacity: (width / 2) * (height / 2) * 2)
    for _ in 0..<((width / 2) * (height / 2)) { cPlane.append(chromaSample) }

    var fileData = Data(capacity: (yPlane.count + cPlane.count * 2) * frames)
    for _ in 0..<frames {
        fileData.append(yPlane)
        fileData.append(cPlane)
        fileData.append(cPlane)
    }
    try fileData.write(to: url)
}

private func writeSyntheticChromaYUV10(to url: URL, width: Int, height: Int, frames: Int = 5) throws {
    var luma = UInt16(512).littleEndian
    let ySample = withUnsafeBytes(of: &luma) { Data($0) }
    var yPlane = Data(capacity: width * height * 2)
    for _ in 0..<(width * height) { yPlane.append(ySample) }

    let cw = width / 2
    let ch = height / 2
    var cbRow = Data(capacity: cw * 2)
    var crRow = Data(capacity: cw * 2)
    for x in 0..<cw {
        var cb = UInt16(x < cw / 2 ? 612 : 412).littleEndian
        var cr = UInt16(x < cw / 2 ? 412 : 712).littleEndian
        withUnsafeBytes(of: &cb) { cbRow.append(contentsOf: $0) }
        withUnsafeBytes(of: &cr) { crRow.append(contentsOf: $0) }
    }
    var cbPlane = Data(capacity: cw * ch * 2)
    var crPlane = Data(capacity: cw * ch * 2)
    for _ in 0..<ch {
        cbPlane.append(cbRow)
        crPlane.append(crRow)
    }
    var fileData = Data(capacity: (yPlane.count + cbPlane.count + crPlane.count) * frames)
    for _ in 0..<frames {
        fileData.append(yPlane)
        fileData.append(cbPlane)
        fileData.append(crPlane)
    }
    try fileData.write(to: url)
}

private func encodeLosslessHEVC10(
    rawYUV: URL,
    to output: URL,
    width: Int,
    height: Int,
    range: String,
    matrix: String? = "bt709",
    primaries: String? = "bt709",
    transfer: String? = "bt709",
    tools: FFmpegTools
) async throws {
    let x265Range = range == "pc" ? "full" : "limited"
    var x265Params = ["lossless=1", "log-level=error", "range=\(x265Range)"]
    var setparams = ["range=\(range)"]
    if let matrix {
        x265Params.append("colormatrix=\(matrix)")
        setparams.append("colorspace=\(matrix)")
    }
    if let primaries {
        x265Params.append("colorprim=\(primaries)")
        setparams.append("color_primaries=\(primaries)")
    }
    if let transfer {
        x265Params.append("transfer=\(transfer)")
        setparams.append("color_trc=\(transfer)")
    }
    _ = try await FFmpegCall.run(tools.ffmpeg, arguments: [
        "-v", "error", "-nostdin", "-y",
        "-f", "rawvideo", "-pix_fmt", "yuv420p10le", "-s", "\(width)x\(height)", "-r", "25",
        "-i", rawYUV.path,
        "-vf", "setparams=\(setparams.joined(separator: ":"))",
        "-c:v", "libx265", "-pix_fmt", "yuv420p10le",
        "-x265-params", x265Params.joined(separator: ":"),
        "-tag:v", "hvc1", "-movflags", "+faststart",
        output.path,
    ], title: "encode synthetic lossless HEVC clip")
}

private func firstFrameLumaCodes(from url: URL, columns: [Int], row: Int = 100) async throws -> [Int] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let settings = try await GradeEngine.videoPixelSettings(for: track)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
    output.alwaysCopiesSampleData = false
    reader.add(output)
    try #require(reader.startReading())
    defer { reader.cancelReading() }
    let sample = try #require(output.copyNextSampleBuffer())
    let pixels = try #require(sample.imageBuffer)
    try #require((0..<CVPixelBufferGetHeightOfPlane(pixels, 0)).contains(row))
    try #require(columns.allSatisfy { (0..<CVPixelBufferGetWidthOfPlane(pixels, 0)).contains($0) })
    try #require(CVPixelBufferLockBaseAddress(pixels, .readOnly) == kCVReturnSuccess)
    defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
    let line = base.advanced(by: stride * row).assumingMemoryBound(to: UInt16.self)
    return columns.map { Int(line[$0] >> 6) }
}

@Suite(.timeLimit(.minutes(1))) struct VideoDecodeRangeTests {
    @Test(.fastTest) func sonyColorDecodeMirrorsVideoRangeAffine() {
        let cases: [(code: Float, expected: Float)] = [
            (95, 0.0),
            (420, 0.18),
            (598, 0.90084),
            (940, 18.49467),
            (1000, 31.37534),
            (1019, 37.09091),
        ]
        for (code, expected) in cases {
            let fullRangeValue = code / 1023
            let videoRangeValue = (code - 64) / 876
            let fromFull = SonyColor.decode(fullRangeValue, videoRange: false)
            let fromVideo = SonyColor.decode(videoRangeValue, videoRange: true)
            #expect(abs(fromFull - fromVideo) < 0.0001)
            let tolerance: Float = expected > 1 ? 0.05 : 0.001
            #expect(abs(fromVideo - expected) < tolerance)
        }
    }

    @Test(.tags(.media), .mediaTest) func tvFlaggedMovingChartFixtureMatchesPcTwin() async throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let pcClip = repoRoot.appending(path: "Samples/Media/SLog3-Cine-MovingChart.mp4")
        let tvClip = repoRoot.appending(path: "Samples/Fixtures/SLog3-Cine-MovingChart-TV.mp4")
        try #require(FileManager.default.isReadableFile(atPath: tvClip.path))

        let pcTrack = try #require(try await AVURLAsset(url: pcClip).loadTracks(withMediaType: .video).first)
        let tvTrack = try #require(try await AVURLAsset(url: tvClip).loadTracks(withMediaType: .video).first)
        #expect(try await GradeEngine.isFullRangeVideo(pcTrack) == true)
        #expect(try await GradeEngine.isFullRangeVideo(tvTrack) == false)

        let pcSettings = try await GradeEngine.videoPixelSettings(for: pcTrack)
        let tvSettings = try await GradeEngine.videoPixelSettings(for: tvTrack)
        #expect(pcSettings[kCVPixelBufferPixelFormatTypeKey as String]?.uint32Value == kCVPixelFormatType_420YpCbCr10BiPlanarFullRange)
        #expect(tvSettings[kCVPixelBufferPixelFormatTypeKey as String]?.uint32Value == kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange)

        let engine = GradeEngine()
        var grade = Grade()
        grade.input = .slog3Cine
        grade.rendering = .neutral
        grade.autoMode = .off

        let pcFrame = try await engine.firstVideoFrame(from: pcClip, input: .slog3Cine)
        let tvFrame = try await engine.firstVideoFrame(from: tvClip, input: .slog3Cine)
        let pcRendered = engine.render(pcFrame, with: grade)
        let tvRendered = engine.render(tvFrame, with: grade)

        // Top row of patches in CIImage coordinates (origin at bottom-left, height 360):
        // 6 neutral patches at y ≈ 300: 0.0, 0.03, 0.09, 0.18, 0.45, 0.90.
        let patchXs: [CGFloat] = [53, 160, 266, 373, 480, 586]
        var previousLuma: Float = -1
        for x in patchXs {
            let point = CGPoint(x: x, y: 300)
            let pcRGB = renderWorkingRGB(pcRendered, at: point, engine: engine)
            let tvRGB = renderWorkingRGB(tvRendered, at: point, engine: engine)
            #expect(simd_reduce_max(simd_abs(pcRGB - tvRGB)) < 0.008)
            #expect(tvRGB.y > previousLuma + 0.025)
            previousLuma = tvRGB.y
        }
        for x in patchXs {
            let point = CGPoint(x: x, y: 180)
            let pcRGB = renderWorkingRGB(pcRendered, at: point, engine: engine)
            let tvRGB = renderWorkingRGB(tvRendered, at: point, engine: engine)
            #expect(simd_reduce_max(simd_abs(pcRGB - tvRGB)) < 0.012)
        }
    }

    @Test(.tags(.media), .mediaTest, .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
    func slog3TvAndPcTwinsDecodeExactSceneLinearAndPreserveSuperWhites() async throws {
        let tools = try FFmpegTools()
        let scratch = try makeScratchDirectory("LuttySLog3Range")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let width = 640
        let height = 368
        let codes: [UInt16] = [4, 64, 95, 171, 420, 512, 598, 940, 1000, 1019]
        let columns = (0..<codes.count).map { $0 * 64 + 32 }

        let rawYUV = scratch.appending(path: "gray.yuv")
        try writeSyntheticYUV10(to: rawYUV, width: width, height: height, codes: codes)

        let tvClip = scratch.appending(path: "gray_tv_709.mp4")
        let pcClip = scratch.appending(path: "gray_pc_709.mp4")
        try await encodeLosslessHEVC10(rawYUV: rawYUV, to: tvClip, width: width, height: height, range: "tv", tools: tools)
        try await encodeLosslessHEVC10(rawYUV: rawYUV, to: pcClip, width: width, height: height, range: "pc", tools: tools)

        let engine = GradeEngine()
        let tvFrame = try await engine.firstVideoFrame(from: tvClip, input: .slog3Cine)
        let pcFrame = try await engine.firstVideoFrame(from: pcClip, input: .slog3Cine)

        // Verify raw decoded log codes match camera codes (including sub-black 4 and super-whites 1000, 1019).
        for (index, expectedCode) in codes.enumerated() {
            let point = CGPoint(x: columns[index], y: 100)
            let tvCode = renderWorkingRGB(tvFrame, at: point, engine: engine).y * 1023
            let pcCode = renderWorkingRGB(pcFrame, at: point, engine: engine).y * 1023
            #expect(abs(tvCode - Float(expectedCode)) < 1.0)
            #expect(abs(pcCode - Float(expectedCode)) < 1.0)
        }

        // Verify scene-linear decode via normalize (95 -> 0, 420 -> 0.18, 598 -> 0.90, >940 survives).
        var logGrade = Grade()
        logGrade.input = .slog3Cine
        logGrade.rendering = .neutral
        logGrade.autoMode = .off

        let tvSceneImage = engine.normalize(tvFrame, with: logGrade)
        let sceneValues = columns.map { x in
            inverseRec709OETF(renderWorkingRGB(tvSceneImage, at: CGPoint(x: x, y: 100), engine: engine).y)
        }
        // Index 2 = code 95 (black), 4 = code 420 (18% gray), 6 = code 598 (90% white),
        // 7 = code 940 (~18.5), 8 = code 1000 (~31.4), 9 = code 1019 (~37.1).
        #expect(abs(sceneValues[2] - 0.0) < 0.002)
        #expect(abs(sceneValues[4] - 0.18) < 0.005)
        #expect(abs(sceneValues[6] - 0.90) < 0.01)
        #expect(abs(sceneValues[7] - 18.49467) < 0.12)
        #expect(abs(sceneValues[8] - 31.37534) < 0.12)
        #expect(abs(sceneValues[9] - 37.09091) < 0.12)

        // Verify pc- and tv-flagged twins render identically through the engine (Neutral & Standard).
        for rendering in [LogRendering.neutral, .standard] {
            logGrade.rendering = rendering
            let tvRendered = engine.render(tvFrame, with: logGrade)
            let pcRendered = engine.render(pcFrame, with: logGrade)
            for index in 2..<codes.count {
                let point = CGPoint(x: columns[index], y: 100)
                let tvRGB = renderWorkingRGB(tvRendered, at: point, engine: engine)
                let pcRGB = renderWorkingRGB(pcRendered, at: point, engine: engine)
                #expect(simd_reduce_max(simd_abs(tvRGB - pcRGB)) < 0.004)
            }
        }

        // Check the technical LUT output against both the full-range twin and its input code.
        var technicalGrade = Grade()
        technicalGrade.input = .slog3Cine
        technicalGrade.autoMode = .off
        technicalGrade.technicalLook = try Cube(text: "LUT_1D_SIZE 2\n0 0 0\n0.5 0.5 0.5\n", name: "Half scale")
        try #require(technicalGrade.technicalLook?.canBeTechnical == true)
        let tvTech = engine.normalize(tvFrame, with: technicalGrade)
        let pcTech = engine.normalize(pcFrame, with: technicalGrade)
        for index in 2..<codes.count {
            let point = CGPoint(x: columns[index], y: 100)
            let tvRGB = renderWorkingRGB(tvTech, at: point, engine: engine)
            let pcRGB = renderWorkingRGB(pcTech, at: point, engine: engine)
            #expect(simd_reduce_max(simd_abs(tvRGB - pcRGB)) < 0.004)
            #expect(abs(tvRGB.y - Float(codes[index]) / (2 * 1023)) < 0.002)
        }
    }

    @Test(.tags(.media), .mediaTest, .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
    func rec709LimitedRangeIdentityRoundTripPreservesWhiteAndHeadroom() async throws {
        let tools = try FFmpegTools()
        let scratch = try makeScratchDirectory("Lutty709RoundTrip")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let width = 640
        let height = 368
        let codes: [UInt16] = [4, 64, 95, 171, 420, 512, 598, 940, 1000, 1019]
        let columns = (0..<codes.count).map { $0 * 64 + 32 }

        let rawYUV = scratch.appending(path: "gray.yuv")
        try writeSyntheticYUV10(to: rawYUV, width: width, height: height, codes: codes)
        let source = scratch.appending(path: "gray_tv_709.mp4")
        try await encodeLosslessHEVC10(rawYUV: rawYUV, to: source, width: width, height: height, range: "tv", tools: tools)

        // Decoded Rec.709 display frame keeps exact white (940 -> 1.0) and super-white/sub-black headroom.
        let engine = GradeEngine()
        let decoded = try await engine.firstVideoFrame(from: source, input: .display)
        let subBlack = renderWorkingRGB(decoded, at: CGPoint(x: columns[0], y: 100), engine: engine).y
        let black = renderWorkingRGB(decoded, at: CGPoint(x: columns[1], y: 100), engine: engine).y
        let white = renderWorkingRGB(decoded, at: CGPoint(x: columns[7], y: 100), engine: engine).y
        let superWhite = renderWorkingRGB(decoded, at: CGPoint(x: columns[9], y: 100), engine: engine).y
        #expect(subBlack < -0.05)
        #expect(abs(black) < 0.002)
        #expect(abs(white - 1.0) < 0.001)
        #expect(superWhite > 1.07)

        // Ungraded 10-bit HEVC identity export preserves 420 / 512 / 940 within ±1 code.
        let exported = scratch.appending(path: "identity_hevc10.mp4")
        var grade = Grade()
        grade.input = .display
        grade.autoMode = .off
        try await ProductionExport.run(source: source, grade: grade, destination: exported,
                                       preset: "custom", aspect: "keep", includeLocation: false,
                                       settings: ["container": "mp4", "codec": "hevc-10bit"])

        let exportedTrack = try #require(try await AVURLAsset(url: exported).loadTracks(withMediaType: .video).first)
        #expect(try await GradeEngine.isFullRangeVideo(exportedTrack) == false)
        let exportedProbe = try await MediaFormats.probe(exported)
        let tags = try #require(exportedProbe.videoTracks.first)
        #expect(tags.colorPrimaries == (kCVImageBufferColorPrimaries_ITU_R_709_2 as String))
        #expect(tags.colorTransfer == (kCVImageBufferTransferFunction_ITU_R_709_2 as String))
        #expect(tags.colorMatrix == (kCVImageBufferYCbCrMatrix_ITU_R_709_2 as String))

        let measured = try await firstFrameLumaCodes(from: exported, columns: [columns[4], columns[5], columns[7]])
        #expect(abs(measured[0] - 420) <= 1)
        #expect(abs(measured[1] - 512) <= 1)
        #expect(abs(measured[2] - 940) <= 1)
    }

    @Test(.tags(.media), .mediaTest, .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
    func transferTagsMatchXvYCCAnd2020To709WhileHonouringPrimariesAndHDR() async throws {
        let tools = try FFmpegTools()
        let scratch = try makeScratchDirectory("LuttyTransferTags")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let width = 640
        let height = 368
        let codes: [UInt16] = [4, 64, 95, 171, 420, 512, 598, 940, 1000, 1019]
        let columns = (0..<codes.count).map { $0 * 64 + 32 }

        let grayYUV = scratch.appending(path: "gray.yuv")
        try writeSyntheticYUV10(to: grayYUV, width: width, height: height, codes: codes)

        let clip709 = scratch.appending(path: "gray_tv_709.mp4")
        let clipXvYCC = scratch.appending(path: "gray_tv_xvycc.mp4")
        let clip2020 = scratch.appending(path: "gray_tv_2020_10.mp4")
        let clipHLG = scratch.appending(path: "gray_tv_hlg.mp4")
        let clipPQ = scratch.appending(path: "gray_tv_pq.mp4")

        try await encodeLosslessHEVC10(rawYUV: grayYUV, to: clip709, width: width, height: height,
                                       range: "tv", matrix: "bt709", primaries: "bt709", transfer: "bt709", tools: tools)
        try await encodeLosslessHEVC10(rawYUV: grayYUV, to: clipXvYCC, width: width, height: height,
                                       range: "tv", matrix: "bt709", primaries: "bt709", transfer: "iec61966-2-4", tools: tools)
        try await encodeLosslessHEVC10(rawYUV: grayYUV, to: clip2020, width: width, height: height,
                                       range: "tv", matrix: "bt2020nc", primaries: "bt2020", transfer: "bt2020-10", tools: tools)
        try await encodeLosslessHEVC10(rawYUV: grayYUV, to: clipHLG, width: width, height: height,
                                       range: "tv", matrix: "bt2020nc", primaries: "bt2020", transfer: "arib-std-b67", tools: tools)
        try await encodeLosslessHEVC10(rawYUV: grayYUV, to: clipPQ, width: width, height: height,
                                       range: "tv", matrix: "bt2020nc", primaries: "bt2020", transfer: "smpte2084", tools: tools)

        let tag = try await FFmpegCall.run(tools.ffprobe, arguments: [
            "-v", "error", "-select_streams", "v:0", "-show_entries", "stream=color_transfer",
            "-of", "default=noprint_wrappers=1:nokey=1", clipXvYCC.path,
        ], title: "verify synthetic xvYCC transfer tag")
        #expect(String(decoding: tag, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "iec61966-2-4")

        let engine = GradeEngine()
        let frame709 = try await engine.firstVideoFrame(from: clip709, input: .display)
        let frameXvYCC = try await engine.firstVideoFrame(from: clipXvYCC, input: .display)
        let frame2020 = try await engine.firstVideoFrame(from: clip2020, input: .display)
        let frameHLG = try await engine.firstVideoFrame(from: clipHLG, input: .display)
        let framePQ = try await engine.firstVideoFrame(from: clipPQ, input: .display)

        // xvYCC twin must match 709 twin across the full range (no gamma 1.8 shift).
        for index in 2...7 {
            let point = CGPoint(x: columns[index], y: 100)
            let ref = renderWorkingRGB(frame709, at: point, engine: engine)
            let xvycc = renderWorkingRGB(frameXvYCC, at: point, engine: engine)
            let bt2020 = renderWorkingRGB(frame2020, at: point, engine: engine)
            #expect(simd_reduce_max(simd_abs(xvycc - ref)) < 0.002)
            #expect(simd_reduce_max(simd_abs(bt2020 - ref)) < 0.002)
        }

        // HLG and PQ must still go through Core Image colour matching (not treated as 709).
        let midPoint = CGPoint(x: columns[5], y: 100) // code 512
        let mid709 = renderWorkingRGB(frame709, at: midPoint, engine: engine).y
        let midHLG = renderWorkingRGB(frameHLG, at: midPoint, engine: engine).y
        let midPQ = renderWorkingRGB(framePQ, at: midPoint, engine: engine).y
        #expect(abs(midHLG - mid709) > 0.05)
        #expect(abs(midPQ - mid709) > 0.05)

        // BT.2020 primaries with a 709 transfer must be converted from BT.2020 primaries, not forced to 709 primaries.
        let chromaYUV = scratch.appending(path: "chroma.yuv")
        try writeSyntheticChromaYUV10(to: chromaYUV, width: width, height: height)
        let chroma709 = scratch.appending(path: "chroma_tv_709.mp4")
        let chroma2020 = scratch.appending(path: "chroma_tv_2020.mp4")
        try await encodeLosslessHEVC10(rawYUV: chromaYUV, to: chroma709, width: width, height: height,
                                       range: "tv", matrix: "bt709", primaries: "bt709", transfer: "bt709", tools: tools)
        try await encodeLosslessHEVC10(rawYUV: chromaYUV, to: chroma2020, width: width, height: height,
                                       range: "tv", matrix: "bt709", primaries: "bt2020", transfer: "bt709", tools: tools)

        let chromaFrame709 = try await engine.firstVideoFrame(from: chroma709, input: .display)
        let chromaFrame2020 = try await engine.firstVideoFrame(from: chroma2020, input: .display)
        let samplePoint = CGPoint(x: 160, y: 100)
        let rgb709 = renderWorkingRGB(chromaFrame709, at: samplePoint, engine: engine)
        let rgb2020 = renderWorkingRGB(chromaFrame2020, at: samplePoint, engine: engine)
        // Both clips use the same YCbCr matrix. The tagged BT.2020 blue-green patch
        // has less red after conversion to the Rec.709 working primaries.
        #expect(rgb709.x > 0.25)
        #expect(rgb2020.x < rgb709.x - 0.15)
    }

    @Test(.tags(.media), .mediaTest, .enabled(if: MediaFormats.capabilities.ffmpegAvailable))
    func posterAndVideoScrubberMatchReaderPath() async throws {
        let tools = try FFmpegTools()
        let scratch = try makeScratchDirectory("LuttyPosterMatch")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let width = 640
        let height = 368
        let codes: [UInt16] = [4, 64, 95, 171, 420, 512, 598, 940, 1000, 1019]
        let columns = (0..<codes.count).map { $0 * 64 + 32 }

        let rawYUV = scratch.appending(path: "gray.yuv")
        try writeSyntheticYUV10(to: rawYUV, width: width, height: height, codes: codes)
        let clip = scratch.appending(path: "gray_tv_709.mp4")
        try await encodeLosslessHEVC10(rawYUV: rawYUV, to: clip, width: width, height: height, range: "tv", tools: tools)

        let engine = GradeEngine()
        let readerFrame = try await engine.firstVideoFrame(from: clip, input: .display)
        let scrubberFrame = try await VideoScrubber(source: clip, longEdge: width, input: .display).frame(at: 0, precision: .exact)
        let poster = try await PreviewMedia.poster(from: clip, longEdge: width)

        for index in 2...7 {
            let point = CGPoint(x: columns[index], y: 100)
            let readerRGB = renderWorkingRGB(readerFrame, at: point, engine: engine)
            let scrubberRGB = renderWorkingRGB(scrubberFrame.image, at: point, engine: engine)
            let posterRGB = renderWorkingRGB(poster.image, at: point, engine: engine)
            #expect(simd_reduce_max(simd_abs(scrubberRGB - readerRGB)) < 0.001)
            #expect(simd_reduce_max(simd_abs(posterRGB - readerRGB)) < 0.001)
        }
    }

    @Test(.fastTest) func matroskaDiskCacheEvictsLRUAndDeletesMissingSources() throws {
        let scratch = try makeScratchDirectory("LuttyMatroskaCache")
        defer { try? FileManager.default.removeItem(at: scratch) }

        let sourcesDir = scratch.appending(path: "sources")
        let cacheDir = scratch.appending(path: "cache")
        try FileManager.default.createDirectory(at: sourcesDir, withIntermediateDirectories: true)

        let cache = MatroskaDiskCache(directory: cacheDir, byteLimit: 250)
        func key(_ hexChar: Character) -> String { String(repeating: hexChar, count: 64) }
        func makeSource(_ name: String) throws -> URL {
            let url = sourcesDir.appending(path: name)
            try Data([1, 2, 3]).write(to: url)
            return url
        }
        func writeEntry(_ id: String, bytes: Int, source: URL, date: Date) throws {
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
            let staging = cacheDir.appending(path: "staging.mov")
            try Data(repeating: 0xAA, count: bytes).write(to: staging)
            try cache.install(staging, key: id, source: source)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: cache.outputURL(for: id).path)
        }

        let s1 = try makeSource("a.mkv ")
        let s2 = try makeSource("b.mkv")
        let s3 = try makeSource("c.mkv")
        let s4 = try makeSource("d.mkv")

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let k1 = key("1")
        let k2 = key("2")
        let k3 = key("3")
        let k4 = key("4")

        // Populate two entries (200 bytes <= 250 limit).
        try writeEntry(k1, bytes: 100, source: s1, date: t0)
        try writeEntry(k2, bytes: 100, source: s2, date: t0.addingTimeInterval(10))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k1).path))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k2).path))

        // Touch k1 so k2 becomes the least-recently-used entry, then insert k3 (total 300 > 250).
        #expect(cache.reuse(key: k1, source: s1))
        try writeEntry(k3, bytes: 100, source: s3, date: t0.addingTimeInterval(30))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k1).path))
        #expect(!FileManager.default.fileExists(atPath: cache.outputURL(for: k2).path))
        #expect(!FileManager.default.fileExists(atPath: cache.sourceURL(for: k2).path))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k3).path))

        // A cache hit also prunes a deleted source, even below the byte limit.
        try FileManager.default.removeItem(at: s3)
        #expect(cache.reuse(key: k1, source: s1))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k1).path))
        #expect(!FileManager.default.fileExists(atPath: cache.outputURL(for: k3).path))
        #expect(!FileManager.default.fileExists(atPath: cache.sourceURL(for: k3).path))

        // The file being handed to a caller is protected even when it alone exceeds the budget.
        try writeEntry(k4, bytes: 300, source: s4, date: t0.addingTimeInterval(40))
        #expect(!FileManager.default.fileExists(atPath: cache.outputURL(for: k1).path))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k4).path))

        try writeEntry(k1, bytes: 100, source: s1, date: t0.addingTimeInterval(50))
        #expect(!FileManager.default.fileExists(atPath: cache.outputURL(for: k4).path))
        #expect(FileManager.default.fileExists(atPath: cache.outputURL(for: k1).path))
    }
}
