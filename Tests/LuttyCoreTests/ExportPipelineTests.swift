import AVFoundation
import CoreImage
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.serialized, .timeLimit(.minutes(1))) struct ExportPipelineTests {
    @Test(.tags(.media), .mediaTest) func aacPlanAndEncodeAgreement() async throws {
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let toneDuration = 0.5
        func tone(_ name: String, rate: Double) async throws -> URL {
            try await makeAudioClip(in: directory, name: name, rate: rate, channels: 2, seconds: toneDuration) { frame, _ in
                0.25 * sin(Float(frame) * (2 * .pi * 440 / Float(rate)))
            }
        }
        /// The delivered sound, once its format and both ends of the tone are as they should be.
        func checkTone(_ url: URL, format: AudioFormatID, rate: Double) async throws {
            let decoded = try await decodeAudio(url)
            #expect(decoded.formatID == format && decoded.storedRate == rate && decoded.storedChannels == 2)
            // Allow for codec priming and padding.
            let edgeDuration = 0.1
            let edgeSamples = Int(decoded.rate * edgeDuration) * decoded.channels
            #expect(abs(Double(decoded.frames) / decoded.rate - toneDuration) < edgeDuration)
            #expect(decoded.samples.prefix(edgeSamples).contains { abs($0) > 0.01 })
            #expect(decoded.samples.suffix(edgeSamples).contains { abs($0) > 0.01 })
        }

        // Every advertised bitrate must be one the encoder accepts.
        for mode in [DeliveryBudget.Audio.automatic, .stereo, .mono] {
            #expect(!mode.bitrates.isEmpty)
            for kbps in mode.bitrates {
                #expect(AudioExportConfig.supportsAACBitrate(kbps * 1000, mode: mode), "\(mode) \(kbps)")
            }
        }
        #expect(DeliveryBudget.Audio.stereo.bitrates.contains(48))

        let stereo48 = try await tone("stereo48", rate: 48_000)
        let planned: [(settings: [String: String], bitrate: Int?)] = [
            (["audioKbps": "48"], 48_000), (["audioMode": "mono", "audioKbps": "32"], 32_000),
            (["audioMode": "stereo", "audioKbps": "64"], 64_000), (["audioMode": "stereo", "audioKbps": "128"], 128_000),
            // Between two rates the encoder offers, the lower one keeps to the budget.
            (["audioMode": "stereo", "audioKbps": "50"], 48_000),
            // Refused before anything is encoded.
            (["audioMode": "stereo", "audioKbps": "24"], nil), (["audioMode": "mono", "audioKbps": "256"], nil),
            (["audioMode": "none", "audioKbps": "128"], nil),
        ]
        for (settings, bitrate) in planned {
            let plan = try? await ProductionExport.plan(source: stereo48, grade: Grade(),
                                                        destination: directory.appending(path: "planned.mp4"),
                                                        preset: "custom", aspect: "keep", settings: settings)
            #expect((plan == nil) == (bitrate == nil) && plan?.audioBitrate == bitrate, "\(settings)")
        }

        // Low bitrates need HE-AAC. Others stay plain AAC at the source's own rate.
        let low = directory.appending(path: "stereo48k.mp4")
        try await ProductionExport.run(source: stereo48, grade: Grade(), destination: low, preset: "custom", aspect: "keep",
                                       includeLocation: false, settings: ["audioMode": "stereo", "audioKbps": "48"])
        try await checkTone(low, format: kAudioFormatMPEG4AAC_HE, rate: 48_000)
        let aac = directory.appending(path: "stereo128k.mp4")
        try await ProductionExport.run(source: tone("stereo44", rate: 44_100), grade: Grade(), destination: aac,
                                       preset: "custom", aspect: "keep", includeLocation: false, settings: ["audioKbps": "128"])
        try await checkTone(aac, format: kAudioFormatMPEG4AAC, rate: 44_100)

        // Untouched AAC is copied packet for packet, even when the preset allows a higher bitrate.
        let copied = directory.appending(path: "passthrough.mp4")
        try await ProductionExport.run(source: aac, grade: Grade(), destination: copied, preset: "youtube-1080p",
                                       aspect: "keep", includeLocation: false, settings: [:])
        let originalPackets = try await encodedAudioBytes(in: aac)
        let packetsAreUnchanged = try await encodedAudioBytes(in: copied) == originalPackets
        #expect(!originalPackets.isEmpty && packetsAreUnchanged)
        try await checkTone(copied, format: kAudioFormatMPEG4AAC, rate: 44_100)
    }

    @Test(.tags(.media), .mediaTest) func surround51DownmixPeakBoundAndCoefficients() async throws {
        // Coefficients and the worst-case coherent peak, measured through AudioExportRenderer: the
        // shipping path that applies the downmix matrix to delivered audio.
        let stereoGains = try deliveredGains(sourceChannels: 6, outputChannels: 2, layout: nil)
        let invSqrt2 = Float(1.0 / sqrt(2.0))
        let expectedScale = Float(1.0 / (1.0 + sqrt(2.0)))
        // Standard 5.1 order without a layout: L(0), R(1), C(2), LFE(3), Ls(4), Rs(5). Rows are [left, right].
        let expected: [[Float]] = [
            [expectedScale, 0], [0, expectedScale], [expectedScale * invSqrt2, expectedScale * invSqrt2],
            [0, 0], [expectedScale * invSqrt2, 0], [0, expectedScale * invSqrt2],
        ]
        for (channel, row) in expected.enumerated() {
            for output in 0..<2 {
                #expect(abs(stereoGains[channel][output] - row[output]) < 1e-4,
                        "channel \(channel) to output \(output) delivered \(stereoGains[channel][output])")
            }
        }

        // Worst-case coherent full-scale [1, 1, 1, 1, 1, 1] must never exceed 1.0 in stereo or mono.
        let monoGains = try deliveredGains(sourceChannels: 6, outputChannels: 1, layout: nil)
        for peaks in [stereoGains.map { $0[0] }, stereoGains.map { $0[1] }, monoGains.map { $0[0] }] {
            #expect(peaks.reduce(0) { $0 + abs($1) } <= 1.0 + 1e-4)
        }
        #expect(abs(monoGains[3][0]) < 1e-6)

        // End-to-end 5.1 movie export with coherent -6 dBFS (0.5) on all 5 main channels + LFE.
        // Without headroom normalization this sums to 0.5 * (1 + sqrt(2)) = 1.207 and hard-clips at 1.0.
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let surround = try await makeAudioClip(in: directory, name: "surround51", channels: 6,
                                               layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A, seconds: 0.5) { frame, _ in
            0.5 * sin(Float(frame) * (2 * .pi * 440 / 48_000))
        }
        let stereoOut = directory.appending(path: "downmixed.mp4")
        try await ProductionExport.run(source: surround, grade: Grade(), destination: stereoOut,
                                       preset: "custom", aspect: "keep", includeLocation: false,
                                       settings: ["audioMode": "stereo", "audioKbps": "192"])
        let mixed = try await decodeAudio(stereoOut)
        #expect(mixed.channels == 2)
        // Coherent 0.5 across L/R/C/Ls/Rs normalizes to ~0.50 (well below clipping at 1.0).
        let peak = mixed.samples.reduce(0) { max($0, abs($1)) }
        #expect(peak > 0.35 && peak <= 0.62)
    }

    @Test(.fastTest) func eightBitTPDFDitherBreaksGradientBanding() throws {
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

    /// Cuts on 29.97 fps frame times once rounded one tick early, which let the last deleted frame through.
    @Test(.tags(.media), .mediaTest) func aRippleDeleteDropsExactlyItsFramesAndTheirSound() async throws {
        let directory = try pipelineScratch()
        defer { try? FileManager.default.removeItem(at: directory) }

        // 90 frames: blue, then the red ones to delete, then green. The tone is loud only under the red.
        let duration = 90.0 * 1001.0 / 30_000.0
        let cutStart = 30.0 * 1001.0 / 30_000.0, cutEnd = 60.0 * 1001.0 / 30_000.0
        let source = try await makeAudioClip(in: directory, name: "ntsc_cuts", channels: 2, seconds: duration,
                                             frameRate: .ntsc29_97, colorForFrame: { frame in
            if frame < 30 { return (20, 20, 230) }
            return frame < 60 ? (230, 20, 20) : (20, 230, 20)
        }) { frame, _ in
            let time = Double(frame) / 48_000
            let amplitude: Float = time > cutStart + 0.05 && time < cutEnd - 0.05 ? 0.5 : 0.05
            return amplitude * sin(Float(frame) * (2 * .pi * 440 / 48_000))
        }

        var grade = Grade()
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
        let leakedRed = colors.filter { $0.r > 150 && $0.g < 80 && $0.b < 80 }
        #expect(leakedRed.isEmpty)
        #expect(colors.prefix(30).allSatisfy { $0.b > 150 && $0.r < 80 })
        #expect(colors.suffix(30).allSatisfy { $0.g > 150 && $0.r < 80 })

        let asset = AVURLAsset(url: destination)
        for type in [AVMediaType.video, .audio] {
            let track = try #require(try await asset.loadTracks(withMediaType: type).first)
            #expect(abs(try await track.load(.timeRange).duration.seconds - 60 * 1001.0 / 30_000) < 0.1, "\(type)")
        }
        let sound = try await decodeAudio(destination)
        #expect(sound.samples.contains { abs($0) > 0.03 })
        #expect(sound.samples.allSatisfy { abs($0) < 0.2 }, "The deleted sound can still be heard.")
    }

    @Test(.fastTest) func audioProgressCannotHideBlockedVideoRead() {
        let state = ExportPumpState(trackCount: 2, onAbort: {})
        let stall = LuttyError.message("Decoder stalled")
        state.readVideo(startingAt: SuspendingClock.now - .seconds(60)) {
            state.recordProgress()
            #expect(state.fail(stall, ifIdleFor: .seconds(45)))
        }
        #expect(state.isAborted)
    }

    @Test(.fastTest, arguments: [false, true])
    func blockedVideoReadReturnsBeforeDecoderCleanup(cancel: Bool) async throws {
        let (started, didStart) = AsyncStream<Void>.makeStream()
        let (cleaned, didClean) = AsyncStream<Bool>.makeStream()
        let release = DispatchSemaphore(value: 0)
        let returned = OSAllocatedUnfairLock(initialState: false)
        let samples = VideoSampleReader(read: {
            didStart.yield(())
            release.wait()
            returned.withLock { $0 = true }
            return nil
        }, cleanup: {
            didClean.yield(returned.withLock { $0 })
            didClean.finish()
        })
        let worker = Task {
            defer { samples.stop() }
            _ = try await samples.next(timeout: cancel ? .seconds(600) : .milliseconds(250))
        }
        if cancel {
            for await _ in started { break }
            worker.cancel()
            await #expect(throws: CancellationError.self) { try await worker.value }
        } else {
            let error = await #expect(throws: LuttyError.self) { try await worker.value }
            #expect(error?.localizedDescription.contains("decoding video") == true)
        }
        #expect(!returned.withLock { $0 })
        release.signal()
        var cleanups: [Bool] = []
        for await afterRead in cleaned { cleanups.append(afterRead) }
        #expect(cleanups == [true])
    }

    @Test(.fastTest) func exportPumpWatchdogFailsCleanlyOnStall() async throws {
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
