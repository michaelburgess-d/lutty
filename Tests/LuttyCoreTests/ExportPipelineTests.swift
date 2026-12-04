import AVFoundation
import CoreImage
import Foundation
import os
import Testing
@testable import LuttyCore

@Suite(.serialized) struct ExportPipelineTests {
    @Test func aacPlanAndEncodeAgreement() async throws {
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Every advertised bitrate for stereo, mono, and automatic must be accepted by AudioExportConfig.
        for mode in [DeliveryBudget.Audio.automatic, .stereo, .mono] {
            #expect(!mode.bitrates.isEmpty)
            for kbps in mode.bitrates {
                #expect(AudioExportConfig.supportsAACBitrate(kbps * 1000, mode: mode))
            }
        }
        #expect(DeliveryBudget.Audio.stereo.bitrates.contains(48))

        // Stereo 48 kHz LPCM movie for testing low-bitrate HE-AAC and validation agreement.
        let stereo48 = try await makeToneMovie(in: directory, name: "stereo48.mov",
                                               sampleRate: 48_000, channels: 2, duration: 2.0)

        // Invalid bitrates must be rejected at planning time before encode starts.
        for badSettings: [String: String] in [
            ["audioMode": "stereo", "audioKbps": "24"],
            ["audioMode": "mono", "audioKbps": "256"],
            ["audioMode": "none", "audioKbps": "128"],
        ] {
            let out = directory.appending(path: "bad-\(UUID().uuidString).mp4")
            await #expect(throws: LuttyError.self) {
                _ = try await ProductionExport.plan(source: stereo48, grade: Grade(), destination: out,
                                                    preset: "custom", aspect: "keep", settings: badSettings)
            }
        }

        // Stereo 48 kbps, automatic 48 kbps, and mono 32 kbps must both plan AND encode cleanly via HE-AAC.
        let validCases: [(String, [String: String], Int, Bool)] = [
            ("stereo48k.mp4", ["audioMode": "stereo", "audioKbps": "48"], 2, true),
            ("auto48k.mp4", ["audioKbps": "48"], 2, true),
            ("mono32k.mp4", ["audioMode": "mono", "audioKbps": "32"], 1, true),
            ("stereo64k.mp4", ["audioMode": "stereo", "audioKbps": "64"], 2, true),
            ("stereo50k.mp4", ["audioMode": "stereo", "audioKbps": "50"], 2, true),
            ("stereo128k.mp4", ["audioMode": "stereo", "audioKbps": "128"], 2, false),
        ]
        for (name, settings, expectedChannels, expectHEAAC) in validCases {
            let out = directory.appending(path: name)
            let plan = try await ProductionExport.plan(source: stereo48, grade: Grade(), destination: out,
                                                       preset: "custom", aspect: "keep", settings: settings)
            let requested = try #require(settings["audioKbps"].flatMap(Int.init))
            #expect(plan.audioBitrate == (requested == 50 ? 48 : requested) * 1000)
            try await ProductionExport.run(source: stereo48, grade: Grade(), destination: out,
                                           preset: "custom", aspect: "keep", includeLocation: false, settings: settings)
            let asset = AVURLAsset(url: out)
            let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
            let desc = try #require(try await track.load(.formatDescriptions).first)
            let asbd = try #require(CMAudioFormatDescriptionGetRichestDecodableFormat(desc)?.pointee.mASBD)
            #expect(Int(asbd.mChannelsPerFrame) == expectedChannels)
            #expect(asbd.mSampleRate == 48_000)
            #expect(asbd.mFormatID == (expectHEAAC ? kAudioFormatMPEG4AAC_HE : kAudioFormatMPEG4AAC))
        }

        // 44.1 kHz source preserves 44.1 kHz sample rate when re-encoded to AAC.
        let stereo44 = try await makeToneMovie(in: directory, name: "stereo44.mov",
                                               sampleRate: 44_100, channels: 2, duration: 2.0)
        let out44 = directory.appending(path: "reencode44.mp4")
        try await ProductionExport.run(source: stereo44, grade: Grade(), destination: out44,
                                       preset: "custom", aspect: "keep", includeLocation: false,
                                       settings: ["audioKbps": "128"])
        let asset44 = AVURLAsset(url: out44)
        let track44 = try #require(try await asset44.loadTracks(withMediaType: .audio).first)
        let desc44 = try #require(try await track44.load(.formatDescriptions).first)
        let asbd44 = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(desc44)?.pointee)
        #expect(asbd44.mSampleRate == 44_100)

        // Untouched AAC packets are copied verbatim even with a higher preset bitrate.
        let aacSource = directory.appending(path: "source96k.mp4")
        try await ProductionExport.run(source: stereo44, grade: Grade(), destination: aacSource,
                                       preset: "custom", aspect: "keep", includeLocation: false,
                                       settings: ["audioMode": "stereo", "audioKbps": "96"])
        let passthroughOut = directory.appending(path: "passthrough.mp4")
        try await ProductionExport.run(source: aacSource, grade: Grade(), destination: passthroughOut,
                                       preset: "youtube-1080p", aspect: "keep", includeLocation: false, settings: [:])
        let passAsset = AVURLAsset(url: passthroughOut)
        let passTrack = try #require(try await passAsset.loadTracks(withMediaType: .audio).first)
        let passDesc = try #require(try await passTrack.load(.formatDescriptions).first)
        let passASBD = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(passDesc)?.pointee)
        #expect(passASBD.mSampleRate == 44_100)
        let originalPackets = try await encodedAudioBytes(in: aacSource)
        let outputPackets = try await encodedAudioBytes(in: passthroughOut)
        #expect(!originalPackets.isEmpty)
        let packetsAreUnchanged = outputPackets == originalPackets
        #expect(packetsAreUnchanged)
    }

    @Test func surround51DownmixPeakBoundAndCoefficients() async throws {
        // Direct AudioDownmixer coefficient and worst-case coherent peak checks.
        let stereoDownmix = AudioDownmixer(sourceChannels: 6, targetChannels: 2)
        #expect(stereoDownmix.matrix.count == 12)
        let invSqrt2 = Float(1.0 / sqrt(2.0))
        let expectedScale = Float(1.0 / (1.0 + sqrt(2.0)))
        // Standard 5.1 order: L(0), R(1), C(2), LFE(3), Ls(4), Rs(5)
        #expect(abs(stereoDownmix.matrix[0] - expectedScale) < 1e-5)           // L -> L
        #expect(abs(stereoDownmix.matrix[1]) < 1e-6)                           // R -> L
        #expect(abs(stereoDownmix.matrix[2] - expectedScale * invSqrt2) < 1e-5) // C -> L
        #expect(abs(stereoDownmix.matrix[3]) < 1e-6)                           // LFE -> L omitted
        #expect(abs(stereoDownmix.matrix[4] - expectedScale * invSqrt2) < 1e-5) // Ls -> L
        #expect(abs(stereoDownmix.matrix[5]) < 1e-6)                           // Rs -> L

        #expect(abs(stereoDownmix.matrix[6]) < 1e-6)                           // L -> R
        #expect(abs(stereoDownmix.matrix[7] - expectedScale) < 1e-5)           // R -> R
        #expect(abs(stereoDownmix.matrix[8] - expectedScale * invSqrt2) < 1e-5) // C -> R
        #expect(abs(stereoDownmix.matrix[9]) < 1e-6)                           // LFE -> R omitted
        #expect(abs(stereoDownmix.matrix[10]) < 1e-6)                          // Ls -> R
        #expect(abs(stereoDownmix.matrix[11] - expectedScale * invSqrt2) < 1e-5) // Rs -> R

        // Worst-case coherent full-scale [1, 1, 1, 1, 1, 1] must never exceed 1.0 in stereo or mono.
        let leftPeak = (0..<6).reduce(Float(0)) { $0 + abs(stereoDownmix.matrix[$1]) }
        let rightPeak = (0..<6).reduce(Float(0)) { $0 + abs(stereoDownmix.matrix[6 + $1]) }
        #expect(leftPeak <= 1.0 + 1e-5)
        #expect(rightPeak <= 1.0 + 1e-5)

        let monoDownmix = AudioDownmixer(sourceChannels: 6, targetChannels: 1)
        let monoPeak = (0..<6).reduce(Float(0)) { $0 + abs(monoDownmix.matrix[$1]) }
        #expect(monoPeak <= 1.0 + 1e-5)

        // End-to-end 5.1 movie export with coherent -6 dBFS (0.5) on all 5 main channels + LFE.
        // Without headroom normalization this sums to 0.5 * (1 + sqrt(2)) = 1.207 and hard-clips at 1.0.
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let surround = try await makeToneMovie(in: directory, name: "surround51.mov",
                                               sampleRate: 48_000, channels: 6, duration: 2.0, amplitude: 0.5)
        let stereoOut = directory.appending(path: "downmixed.mp4")
        try await ProductionExport.run(source: surround, grade: Grade(), destination: stereoOut,
                                       preset: "custom", aspect: "keep", includeLocation: false,
                                       settings: ["audioMode": "stereo", "audioKbps": "192"])
        let (channels, peak) = try await decodeAudioPeak(url: stereoOut)
        #expect(channels == 2)
        // Coherent 0.5 across L/R/C/Ls/Rs normalizes to ~0.50 (well below clipping at 1.0).
        #expect(peak > 0.35 && peak <= 0.62)
    }

    @Test func eightBitTPDFDitherBreaksGradientBanding() throws {
        let engine = GradeEngine()
        let width = 256
        let height = 32
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)

        // Build a shallow 32-bit float horizontal ramp spanning ~3.8 8-bit levels (0.400 -> 0.415).
        var floats = [Float](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let value = Float(0.400 + 0.015 * Double(x) / Double(width - 1))
                let offset = (y * width + x) * 4
                floats[offset] = value
                floats[offset + 1] = value
                floats[offset + 2] = value
                floats[offset + 3] = 1.0
            }
        }
        let data = floats.withUnsafeBytes { Data($0) }
        let gradient = CIImage(bitmapData: data, bytesPerRow: width * 4 * MemoryLayout<Float>.size,
                               size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: GradeEngine.sRGB)

        func render8(_ image: CIImage) -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            bytes.withUnsafeMutableBytes { ptr in
                engine.context.render(image, toBitmap: ptr.baseAddress!, rowBytes: width * 4,
                                      bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
            }
            return bytes
        }

        let plain = render8(gradient)
        let dithered0 = render8(ExportDither.apply8Bit(gradient, seed: 0))
        let dithered0Repeat = render8(ExportDither.apply8Bit(gradient, seed: 0))
        let dithered1 = render8(ExportDither.apply8Bit(gradient, seed: 1))

        // Deterministic for the same seed, distinct across frame seeds.
        let repeatsForSameSeed = dithered0 == dithered0Repeat
        let variesWithSeed = dithered0 != dithered1
        #expect(repeatsForSameSeed)
        #expect(variesWithSeed)

        // Count horizontal step transitions across the whole image; undithered has only ~4 steps per row,
        // whereas TPDF dither spreads quantization transitions across the ramp.
        var plainTransitions = 0
        var ditheredTransitions = 0
        for y in 0..<height {
            for x in 1..<width {
                let a = (y * width + (x - 1)) * 4
                let b = (y * width + x) * 4
                if plain[a] != plain[b] { plainTransitions += 1 }
                if dithered0[a] != dithered0[b] { ditheredTransitions += 1 }
            }
        }
        #expect(plainTransitions < 200)
        #expect(ditheredTransitions > plainTransitions * 5)

        // Every dithered 8-bit sample stays within ±1 LSB of the continuous value (<= 2 codes from plain).
        var maxDeviation = 0
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                let diff = abs(Int(dithered0[offset]) - Int(plain[offset]))
                maxDeviation = max(maxDeviation, diff)
            }
        }
        #expect(maxDeviation <= 2)

        // FrameCapture PNG output also applies 8-bit dither.
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let capturedPNG = directory.appending(path: "capture.png")
        try engine.writeCapturedFrame(gradient, to: capturedPNG)
        let reopened = try engine.openStill(capturedPNG)
        let reopenedBytes = render8(reopened)
        var capturedTransitions = 0
        for y in 0..<height {
            for x in 1..<width {
                let a = (y * width + (x - 1)) * 4
                let b = (y * width + x) * 4
                if reopenedBytes[a] != reopenedBytes[b] { capturedTransitions += 1 }
            }
        }
        #expect(capturedTransitions > plainTransitions * 5)
    }

    @Test func deletedFrameNotEmittedAtRippleCut() async throws {
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        // 90-frame 30000/1001 fps clip: frames 0..<30 blue, 30..<60 red (deleted), 60..<90 green.
        let source = try await makeColorCodedMovie(in: directory, name: "ntsc_cuts.mov",
                                                   totalFrames: 90, timescale: 30_000, frameTicks: 1001)
        let cutStart = 30.0 * 1001.0 / 30_000.0 // 1.001s
        let cutEnd = 60.0 * 1001.0 / 30_000.0   // 2.002s (previously truncated one tick early, leaking frame 59)

        var grade = Grade()
        let duration = 90.0 * 1001.0 / 30_000.0
        let firstCut = grade.timeline.split(at: cutStart, sourceDuration: duration)
        let middle = try #require(firstCut)
        let lastCut = grade.timeline.split(at: cutEnd, sourceDuration: duration)
        try #require(lastCut != nil)
        let deleted = grade.timeline.delete(segmentID: middle, sourceDuration: duration)
        try #require(deleted)

        let destination = directory.appending(path: "cut.mp4")
        try await ProductionExport.run(source: source, grade: grade, destination: destination,
                                       preset: "custom", aspect: "keep", includeLocation: false, settings: [:])

        let colors = try await sampleCenterRGBPerFrame(url: destination)
        #expect(colors.count == 60)
        // Verify zero red frames leaked from the deleted 30..<60 section (especially frame 59).
        let leakedRed = colors.filter { $0.r > 150 && $0.g < 80 && $0.b < 80 }
        #expect(leakedRed.isEmpty)
        // First 30 frames are blue, last 30 frames are green.
        #expect(colors.prefix(30).allSatisfy { $0.b > 150 && $0.r < 80 })
        #expect(colors.suffix(30).allSatisfy { $0.g > 150 && $0.r < 80 })
    }

    @Test func repeatedRippleDeleteExportWithAudioCompletes() async throws {
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        // Create an AAC-audio clip, apply a ripple delete across the middle, and export repeatedly
        // (including parallel tasks) to exercise the non-blocking per-track export pump.
        let pcmSource = try await makeToneMovie(in: directory, name: "ripple_pcm.mov",
                                                sampleRate: 48_000, channels: 2, duration: 4.0)
        let aacSource = directory.appending(path: "ripple_aac.mp4")
        try await ProductionExport.run(source: pcmSource, grade: Grade(), destination: aacSource,
                                       preset: "custom", aspect: "keep", includeLocation: false, settings: [:])

        var grade = Grade()
        let firstCut = grade.timeline.split(at: 1.0, sourceDuration: 4.0)
        let middle = try #require(firstCut)
        let lastCut = grade.timeline.split(at: 2.5, sourceDuration: 4.0)
        try #require(lastCut != nil)
        let deleted = grade.timeline.delete(segmentID: middle, sourceDuration: 4.0)
        try #require(deleted)

        // Run 12 ripple-delete exports in batches of 3 concurrently.
        for batch in 0..<4 {
            try await withThrowingTaskGroup(of: Double.self) { group in
                for worker in 0..<3 {
                    let index = batch * 3 + worker
                    let out = directory.appending(path: "ripple_\(index).mp4")
                    group.addTask { [grade] in
                        try await ProductionExport.run(source: aacSource, grade: grade, destination: out,
                                                       preset: "custom", aspect: "keep", includeLocation: false, settings: [:])
                        let asset = AVURLAsset(url: out)
                        let audio = try #require(try await asset.loadTracks(withMediaType: .audio).first)
                        #expect(abs(try await audio.load(.timeRange).duration.seconds - 2.5) < 0.15)
                        return try await asset.load(.duration).seconds
                    }
                }
                for try await duration in group {
                    #expect(abs(duration - 2.5) < 0.15)
                }
            }
        }
    }

    @Test func exportPumpWatchdogFailsCleanlyOnStall() async throws {
        let aborted = OSAllocatedUnfairLock(initialState: false)
        let pumpState = ExportPumpState(trackCount: 2) {
            aborted.withLock { $0 = true }
        }
        let caught = await #expect(throws: LuttyError.self) {
            try await pumpState.wait(timeout: .milliseconds(120), phase: "encoding")
        }
        #expect(caught?.localizedDescription.contains("Video export stalled while encoding") == true)
        #expect(aborted.withLock { $0 })
    }
}

// MARK: - Fixture helpers

private func pipelineScratch() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "LuttyPipeline-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func makeToneMovie(in directory: URL, name: String, sampleRate: Double,
                           channels: Int, duration: Double, amplitude: Float = 0.25) async throws -> URL {
    let videoURL = try await makeColorCodedMovie(
        in: directory, name: "\(UUID().uuidString)-picture.mov",
        totalFrames: Int((duration * 30).rounded()), timescale: 30, frameTicks: 1
    )
    let wav = directory.appending(path: "\(UUID().uuidString).wav")
    let layoutTag: AudioChannelLayoutTag = switch channels {
    case 1: kAudioChannelLayoutTag_Mono
    case 2: kAudioChannelLayoutTag_Stereo
    case 6: kAudioChannelLayoutTag_MPEG_5_1_A
    default: kAudioChannelLayoutTag_Unknown | UInt32(channels)
    }
    let layout = try #require(AVAudioChannelLayout(layoutTag: layoutTag))
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channelLayout: layout)
    let frameCount = AVAudioFrameCount((sampleRate * duration).rounded())
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount))
    buffer.frameLength = frameCount
    let channelData = try #require(buffer.floatChannelData)
    for ch in 0..<channels {
        let samples = channelData[ch]
        for i in 0..<Int(frameCount) {
            samples[i] = amplitude * sin(Float(i) * (2 * .pi * 440 / Float(sampleRate)))
        }
    }
    do {
        let file = try AVAudioFile(forWriting: wav, settings: format.settings)
        try file.write(from: buffer)
    }

    let composition = AVMutableComposition()
    let timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: duration, preferredTimescale: 600))
    for (url, mediaType): (URL, AVMediaType) in [(videoURL, .video), (wav, .audio)] {
        let asset = AVURLAsset(url: url)
        let input = try #require(try await asset.loadTracks(withMediaType: mediaType).first)
        let output = try #require(composition.addMutableTrack(withMediaType: mediaType,
                                                               preferredTrackID: kCMPersistentTrackID_Invalid))
        try output.insertTimeRange(timeRange, of: input, at: .zero)
    }
    let exporter = try #require(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough))
    let destination = directory.appending(path: name)
    exporter.outputURL = destination
    exporter.outputFileType = .mov
    await exporter.export()
    guard exporter.status == .completed else {
        throw exporter.error ?? LuttyError.message("Could not build tone movie fixture.")
    }
    return destination
}

private func makeColorCodedMovie(in directory: URL, name: String,
                                 totalFrames: Int, timescale: CMTimeScale, frameTicks: CMTimeValue) async throws -> URL {
    let destination = directory.appending(path: name)
    let width = 160
    let height = 90
    let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.mediaTimeScale = timescale
    let attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    let pool = try #require(adaptor.pixelBufferPool)

    for frame in 0..<totalFrames {
        while !input.isReadyForMoreMediaData {
            if let error = writer.error { throw error }
            try await Task.sleep(for: .milliseconds(2))
        }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        let pb = try #require(buffer)
        CVPixelBufferLockBaseAddress(pb, [])
        let base = try #require(CVPixelBufferGetBaseAddress(pb)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        let (b, g, r): (UInt8, UInt8, UInt8) = if frame < 30 {
            (230, 20, 20)   // Blue
        } else if frame < 60 {
            (20, 20, 230)   // Red (deleted region)
        } else {
            (20, 230, 20)   // Green
        }
        for y in 0..<height {
            let row = base.advanced(by: y * rowBytes)
            for x in 0..<width {
                row[x * 4] = b
                row[x * 4 + 1] = g
                row[x * 4 + 2] = r
                row[x * 4 + 3] = 255
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        let pts = CMTime(value: CMTimeValue(frame) * frameTicks, timescale: timescale)
        try #require(adaptor.append(pb, withPresentationTime: pts))
    }
    writer.endSession(atSourceTime: CMTime(value: CMTimeValue(totalFrames) * frameTicks, timescale: timescale))
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else {
        throw writer.error ?? LuttyError.message("Could not build color-coded movie fixture.")
    }
    return destination
}

private func sampleCenterRGBPerFrame(url: URL) async throws -> [(r: UInt8, g: UInt8, b: UInt8)] {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    reader.add(output)
    try #require(reader.startReading())
    var result: [(r: UInt8, g: UInt8, b: UInt8)] = []
    while let sample = output.copyNextSampleBuffer() {
        guard let pb = sample.imageBuffer else { continue }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let width = CVPixelBufferGetWidth(pb)
        let height = CVPixelBufferGetHeight(pb)
        let rowBytes = CVPixelBufferGetBytesPerRow(pb)
        if let base = CVPixelBufferGetBaseAddress(pb)?.assumingMemoryBound(to: UInt8.self) {
            let px = base.advanced(by: (height / 2) * rowBytes + (width / 2) * 4)
            result.append((r: px[2], g: px[1], b: px[0]))
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
    }
    if let error = reader.error { throw error }
    return result
}

private func decodeAudioPeak(url: URL) async throws -> (channels: Int, peak: Float) {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let desc = try #require(try await track.load(.formatDescriptions).first)
    let asbd = try #require(CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee)
    let channels = Int(asbd.mChannelsPerFrame)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        AVFormatIDKey: kAudioFormatLinearPCM,
        AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true,
        AVLinearPCMIsBigEndianKey: false,
        AVLinearPCMIsNonInterleaved: false,
    ])
    reader.add(output)
    try #require(reader.startReading())
    var peak: Float = 0
    while let sample = output.copyNextSampleBuffer() {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { continue }
        var length = 0
        var ptr: UnsafeMutablePointer<CChar>?
        if CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil,
                                       totalLengthOut: &length, dataPointerOut: &ptr) == noErr,
           let ptr {
            let count = length / MemoryLayout<Float>.size
            ptr.withMemoryRebound(to: Float.self, capacity: count) { floats in
                for i in 0..<count {
                    peak = max(peak, abs(floats[i]))
                }
            }
        }
    }
    if let error = reader.error { throw error }
    return (channels, peak)
}

private func encodedAudioBytes(in url: URL) async throws -> Data {
    let asset = AVURLAsset(url: url)
    let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    reader.add(output)
    try #require(reader.startReading())
    var bytes = Data()
    while let sample = output.copyNextSampleBuffer() {
        guard sample.numSamples > 0 else { continue }
        let block = try #require(sample.dataBuffer)
        var packet = Data(count: CMBlockBufferGetDataLength(block))
        let status = packet.withUnsafeMutableBytes { buffer in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: buffer.count,
                                       destination: buffer.baseAddress!)
        }
        try #require(status == noErr)
        bytes.append(packet)
    }
    if let error = reader.error { throw error }
    return bytes
}
