import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct MomentAnalyzerMediaTests {
    @Test func detectsAudioBurstAndVisualMotionCachesBothAndHandlesSilentClip() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-moment-analyzer-\(UUID().uuidString)",
                                                                 directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let activeClip = dir.appending(path: "burst-motion.mov")
        let silentClip = dir.appending(path: "silent-static.mov")
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))

        // 3.0 s @ 30 fps (90 frames), 64x36: quiet ambient audio + loud burst around 1.25–1.85 s,
        // static dark background + bright moving white square around 1.2–1.9 s.
        try await writeSyntheticClip(to: activeClip, withAudioBurst: true, withMotionBurst: true)
        // 2.0 s @ 30 fps (60 frames), 64x36, no audio track and static frame.
        try await writeSyntheticClip(to: silentClip, withAudioBurst: false, withMotionBurst: false, includeAudioTrack: false)

        // Before analysis, read-only cache lookup returns nil.
        #expect(MomentAnalyzer.cachedResult(for: activeClip, cache: cache) == nil)

        // First run computes audio and visual signals and caches both artifacts.
        let first = try await MomentAnalyzer.analyze(url: activeClip, cache: cache)
        #expect(!first.usedAudioCache && !first.usedVisualCache)
        let audio = try #require(first.signals.audio)
        let visual = try #require(first.signals.visual)
        #expect(!audio.loudnessNovelty.isEmpty)
        #expect(!visual.subjectMotion.isEmpty)

        // Loudness novelty peak should occur near 1.5 s (bins 2 or 3 at 0.5 s/bin).
        let maxAudioNovelty = audio.loudnessNovelty.max() ?? 0
        let peakAudioBin = audio.loudnessNovelty.firstIndex(of: maxAudioNovelty) ?? -1
        #expect(maxAudioNovelty > 0.5)
        #expect((1...4).contains(peakAudioBin))

        // Subject motion should register during the moving-square burst.
        let maxMotion = visual.subjectMotion.max() ?? 0
        #expect(maxMotion > 0.2)

        // Short 3 s clip passing threshold yields 1 whole-clip suggested moment with deterministic ID.
        #expect(first.suggested.count == 1)
        #expect(first.interest.momentCount == 1)
        #expect(!first.interest.heatBins.isEmpty)

        // Second run hits BOTH caches without re-decoding.
        let second = try await MomentAnalyzer.analyze(url: activeClip, cache: cache)
        #expect(second.usedAudioCache && second.usedVisualCache)
        #expect(second.suggested == first.suggested)
        #expect(second.interest == first.interest)

        // Read-only cachedResult returns the exact same result with zero media decode.
        let warm = try #require(MomentAnalyzer.cachedResult(for: activeClip, cache: cache))
        #expect(warm.usedAudioCache && warm.usedVisualCache)
        #expect(warm.suggested == first.suggested)

        // Silent clip analyzes cleanly without throwing and returns zeroed audio signals.
        let silent = try await MomentAnalyzer.analyze(url: silentClip, cache: cache)
        #expect(silent.signals.audio != nil)
        #expect(silent.signals.audio?.loudnessNovelty.allSatisfy { $0 == 0 } == true)
        #expect(silent.suggested.isEmpty)

        // R5: cachedResult returns nil when visual cache misses for a different inputProfile (never partial audio-only).
        #expect(MomentAnalyzer.cachedResult(for: activeClip, inputProfile: .appleLog, cache: cache) == nil)
        let matchingProfile = try #require(MomentAnalyzer.cachedResult(for: activeClip, inputProfile: .display, cache: cache))
        #expect(matchingProfile.usedAudioCache && matchingProfile.usedVisualCache)

        // Reading several clips at once gives each clip the signals it gives alone, misses included.
        let clips: [(url: URL, inputProfile: InputProfile?)] = [
            (activeClip, nil), (activeClip, .appleLog), (dir.appending(path: "missing.mov"), nil), (silentClip, nil),
        ]
        var visited: [Int] = []
        try MomentAnalyzer.visitCachedSignals(for: clips, cache: cache) { index, signals in
            visited.append(index)
            let alone = MomentAnalyzer.cachedResult(
                for: clips[index].url, inputProfile: clips[index].inputProfile, cache: cache
            )
            #expect(signals == alone?.signals)
        }
        #expect(visited == [0, 1, 2, 3])
    }

    @Test func pureHorizontalAndVerticalPansRegisterInstabilityWithNearZeroSubjectMotion() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-moment-pan-\(UUID().uuidString)",
                                                                 directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let hPanClip = dir.appending(path: "pan-horizontal.mov")
        let vPanClip = dir.appending(path: "pan-vertical.mov")
        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))

        // 2.0 s @ 10 fps, 128x72 -> shifts 6 px horizontally or 4 px vertically per 0.5 s sample (3 px / 2 px on 64x36 grid).
        try await writePurePanClip(to: hPanClip, shiftPerSecondX: 12.0, shiftPerSecondY: 0.0)
        try await writePurePanClip(to: vPanClip, shiftPerSecondX: 0.0, shiftPerSecondY: 8.0)

        let hResult = try await MomentAnalyzer.analyze(url: hPanClip, cache: cache)
        let hVisual = try #require(hResult.signals.visual)
        let hMaxInstability = hVisual.cameraInstability.max() ?? 0
        let hMaxMotion = hVisual.subjectMotion.max() ?? 0
        #expect(hMaxInstability > 0.2, "Expected horizontal pan instability > 0.2, got \(hMaxInstability)")
        #expect(hMaxMotion < 0.15, "Expected shift-compensated horizontal pan subjectMotion < 0.15, got \(hMaxMotion)")

        let vResult = try await MomentAnalyzer.analyze(url: vPanClip, cache: cache)
        let vVisual = try #require(vResult.signals.visual)
        let vMaxInstability = vVisual.cameraInstability.max() ?? 0
        let vMaxMotion = vVisual.subjectMotion.max() ?? 0
        #expect(vMaxInstability > 0.2, "Expected vertical pan instability > 0.2, got \(vMaxInstability)")
        #expect(vMaxMotion < 0.15, "Expected shift-compensated vertical pan subjectMotion < 0.15, got \(vMaxMotion)")
    }

    @Test func corruptDecodeAndCancellationDoNotPoisonCacheAndDualTrackSelectsStereo() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-moment-r6-\(UUID().uuidString)",
                                                                 directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))

        // 1. Corrupt video file throws and writes no cache entry.
        let corruptClip = dir.appending(path: "corrupt.mov")
        try Data("not-a-valid-quicktime-movie".utf8).write(to: corruptClip)
        await #expect(throws: Error.self) {
            _ = try await MomentAnalyzer.analyze(url: corruptClip, cache: cache)
        }
        #expect(MomentAnalyzer.cachedResult(for: corruptClip, cache: cache) == nil)

        // 2. Cancelled analysis throws CancellationError and leaves no partial cache entry.
        let validClip = dir.appending(path: "cancel-target.mov")
        try await writeSyntheticClip(to: validClip, withAudioBurst: true, withMotionBurst: false)
        let cancelTask = Task {
            try await MomentAnalyzer.analyze(url: validClip, cache: cache)
        }
        cancelTask.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await cancelTask.value
        }
        #expect(MomentAnalyzer.cachedResult(for: validClip, cache: cache) == nil)

        // 3. Dual-track clip (track 1 = 4ch quiet/ambient, track 2 = 2ch stereo with loudness burst)
        // selects the non-spatial stereo track and detects the burst.
        let dualTrackClip = dir.appending(path: "dual-track.mov")
        try await writeDualTrackAudioClip(to: dualTrackClip)
        let dualResult = try await MomentAnalyzer.analyze(url: dualTrackClip, cache: cache)
        let dualAudio = try #require(dualResult.signals.audio)
        let peakNovelty = dualAudio.loudnessNovelty.max() ?? 0
        #expect(peakNovelty > 0.5, "Expected stereo track loudness burst novelty > 0.5, got \(peakNovelty)")
    }

    // MARK: - Tiny Synthetic Fixture Generators

    private func writePurePanClip(
        to url: URL,
        shiftPerSecondX: Double,
        shiftPerSecondY: Double
    ) async throws {
        let width = 128
        let height = 72
        let fps = 10
        let frameCount = 20 // 2.0 s

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(videoInput)

        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start pure-pan writer.")
        }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        // Rigid aperiodic 2D value-noise canvas that shifts uniformly with time (no local subject motion).
        func hash2D(_ x: Int, _ y: Int) -> Double {
            var h = UInt64(bitPattern: Int64(x &* 374_761_393 &+ y &* 668_265_263))
            h = (h ^ (h >> 13)) &* 1_274_126_177
            h = h ^ (h >> 16)
            return Double(h & 0xFFFF) / 65535.0
        }
        func canvasLuma(wx: Int, wy: Int) -> UInt8 {
            let gx = wx >= 0 ? wx / 8 : (wx - 7) / 8
            let gy = wy >= 0 ? wy / 8 : (wy - 7) / 8
            let fx = Double(wx - gx * 8) / 8.0
            let fy = Double(wy - gy * 8) / 8.0
            let top = hash2D(gx, gy) * (1 - fx) + hash2D(gx + 1, gy) * fx
            let bot = hash2D(gx, gy + 1) * (1 - fx) + hash2D(gx + 1, gy + 1) * fx
            let v = top * (1 - fy) + bot * fy
            return UInt8(max(0, min(255, Int((20.0 + v * 215.0).rounded()))))
        }

        var frame = 0
        var lastProgress = ContinuousClock.now
        while frame < frameCount {
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Pure-pan writer stopped early.")
            }
            if videoInput.isReadyForMoreMediaData {
                let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
                let t = Double(frame) / Double(fps)
                let offsetX = Int((t * shiftPerSecondX).rounded())
                let offsetY = Int((t * shiftPerSecondY).rounded())
                var buffer: CVPixelBuffer?
                let pool = try #require(adaptor.pixelBufferPool)
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                let pb = try #require(buffer)
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let rowBytes = CVPixelBufferGetBytesPerRow(pb)
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        for x in 0..<width {
                            let luma = canvasLuma(wx: x + offsetX, wy: y + offsetY)
                            let o = y * rowBytes + x * 4
                            ptr[o] = luma
                            ptr[o + 1] = luma
                            ptr[o + 2] = luma
                            ptr[o + 3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                #expect(adaptor.append(pb, withPresentationTime: time))
                frame += 1
                if frame == frameCount { videoInput.markAsFinished() }
                lastProgress = ContinuousClock.now
            } else {
                guard ContinuousClock.now - lastProgress < .seconds(5) else {
                    throw writer.error ?? LuttyError.message("Pure-pan writer stalled.")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Pure-pan clip export failed.")
        }
    }

    private func writeDualTrackAudioClip(to url: URL) async throws {
        let width = 64
        let height = 36
        let fps = 15
        let durationSeconds = 3.0
        let frameCount = Int(durationSeconds * Double(fps))
        let sampleRate = 16_000
        let totalSamples = Int(durationSeconds * Double(sampleRate))
        let chunkSamples = 1_600

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ])
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(videoInput)

        // Track 1: 4-channel PCM (quiet ambient) — should NOT be selected over stereo track 2.
        var quadASBD = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8,
            mChannelsPerFrame: 4,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var quadLayout = AudioChannelLayout(
            mChannelLayoutTag: kAudioChannelLayoutTag_Quadraphonic,
            mChannelBitmap: [],
            mNumberChannelDescriptions: 0,
            mChannelDescriptions: AudioChannelDescription()
        )
        var quadDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &quadASBD,
            layoutSize: MemoryLayout<AudioChannelLayout>.size,
            layout: &quadLayout,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &quadDesc
        )
        let quadFormat = try #require(quadDesc)
        let quadInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: quadFormat)
        quadInput.expectsMediaDataInRealTime = false
        writer.add(quadInput)

        // Track 2: 2-channel stereo PCM carrying a clear loudness burst at 1.25–1.85 s.
        var stereoASBD = AudioStreamBasicDescription(
            mSampleRate: Double(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 16,
            mReserved: 0
        )
        var stereoDesc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &stereoASBD,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &stereoDesc
        )
        let stereoFormat = try #require(stereoDesc)
        let stereoInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: stereoFormat)
        stereoInput.expectsMediaDataInRealTime = false
        writer.add(stereoInput)

        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start dual-track writer.")
        }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        func makeAudioSampleBuffer(samples: [Int16], frameCount: Int, offset: Int, format: CMAudioFormatDescription) throws -> CMSampleBuffer {
            let byteCount = samples.count * MemoryLayout<Int16>.size
            var blockBuffer: CMBlockBuffer?
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &blockBuffer
            )
            let block = try #require(blockBuffer)
            samples.withUnsafeBytes { raw in
                _ = CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: byteCount)
            }
            var sb: CMSampleBuffer?
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                sampleCount: frameCount,
                presentationTimeStamp: CMTime(value: CMTimeValue(offset), timescale: CMTimeScale(sampleRate)),
                packetDescriptions: nil, sampleBufferOut: &sb
            )
            return try #require(sb)
        }

        var frame = 0
        var quadOffset = 0
        var stereoOffset = 0
        var lastProgress = ContinuousClock.now
        while frame < frameCount || quadOffset < totalSamples || stereoOffset < totalSamples {
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Dual-track writer stopped early.")
            }
            var progressed = false
            if frame < frameCount, videoInput.isReadyForMoreMediaData {
                var buffer: CVPixelBuffer?
                let pool = try #require(adaptor.pixelBufferPool)
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                let pb = try #require(buffer)
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    memset(base, 32, CVPixelBufferGetBytesPerRow(pb) * height)
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                #expect(adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))))
                frame += 1
                if frame == frameCount { videoInput.markAsFinished() }
                progressed = true
            }
            if quadOffset < totalSamples, quadInput.isReadyForMoreMediaData {
                let count = min(chunkSamples, totalSamples - quadOffset)
                let samples = [Int16](repeating: 0, count: count * 4)
                let sb = try makeAudioSampleBuffer(samples: samples, frameCount: count, offset: quadOffset, format: quadFormat)
                #expect(quadInput.append(sb))
                quadOffset += count
                if quadOffset == totalSamples { quadInput.markAsFinished() }
                progressed = true
            }
            if stereoOffset < totalSamples, stereoInput.isReadyForMoreMediaData {
                let count = min(chunkSamples, totalSamples - stereoOffset)
                var samples = [Int16](repeating: 0, count: count * 2)
                for i in 0..<count {
                    let t = Double(stereoOffset + i) / Double(sampleRate)
                    let inBurst = t >= 1.25 && t <= 1.85
                    let amp: Double = inBurst ? 0.75 : 0.015
                    let freq: Double = inBurst ? 880.0 : 200.0
                    let v = Int16(max(-32767, min(32767, Int((sin(2.0 * .pi * freq * t) * amp * 32767.0).rounded()))))
                    samples[i * 2] = v
                    samples[i * 2 + 1] = v
                }
                let sb = try makeAudioSampleBuffer(samples: samples, frameCount: count, offset: stereoOffset, format: stereoFormat)
                #expect(stereoInput.append(sb))
                stereoOffset += count
                if stereoOffset == totalSamples { stereoInput.markAsFinished() }
                progressed = true
            }
            if progressed {
                lastProgress = ContinuousClock.now
            } else {
                guard ContinuousClock.now - lastProgress < .seconds(5) else {
                    throw writer.error ?? LuttyError.message("Dual-track writer stalled.")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Dual-track clip export failed.")
        }
    }

    private func writeSyntheticClip(
        to url: URL,
        withAudioBurst: Bool,
        withMotionBurst: Bool,
        includeAudioTrack: Bool = true
    ) async throws {
        let width = 64
        let height = 36
        let fps = 30
        let durationSeconds = includeAudioTrack ? 3.0 : 2.0
        let frameCount = Int(durationSeconds * Double(fps))

        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
        ]
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
            ]
        )
        writer.add(videoInput)

        let sampleRate = 16_000
        let totalSamples = includeAudioTrack ? Int(durationSeconds * Double(sampleRate)) : 0
        let chunkSamples = 1_600
        var audioFormatDesc: CMAudioFormatDescription?
        var audioInput: AVAssetWriterInput?
        if includeAudioTrack {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: Double(sampleRate),
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 2,
                mFramesPerPacket: 1,
                mBytesPerFrame: 2,
                mChannelsPerFrame: 1,
                mBitsPerChannel: 16,
                mReserved: 0
            )
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &audioFormatDesc
            )
            let desc = try #require(audioFormatDesc)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: desc)
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            audioInput = input
        }

        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start synthetic writer.")
        }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)

        // Feed whichever input is ready, with a 5 s stall guard so tests can never hang.
        var frame = 0
        var audioOffset = 0
        var lastProgress = ContinuousClock.now
        while frame < frameCount || (audioInput != nil && audioOffset < totalSamples) {
            guard writer.status == .writing else {
                throw writer.error ?? LuttyError.message("Synthetic writer stopped early with status \(writer.status.rawValue).")
            }
            var progressed = false

            if frame < frameCount, videoInput.isReadyForMoreMediaData {
                let time = CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))
                let t = Double(frame) / Double(fps)
                var buffer: CVPixelBuffer?
                let pool = try #require(adaptor.pixelBufferPool)
                CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                let pb = try #require(buffer)
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let rowBytes = CVPixelBufferGetBytesPerRow(pb)
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        for x in 0..<width {
                            let o = y * rowBytes + x * 4
                            ptr[o] = 28
                            ptr[o + 1] = 28
                            ptr[o + 2] = 28
                            ptr[o + 3] = 255
                        }
                    }
                    if withMotionBurst, t >= 1.1 && t <= 2.1 {
                        let phase = (t - 1.1) / 1.0
                        let sqX = Int(4 + phase * Double(width - 22))
                        let sqY = (frame % 2 == 0) ? 6 : 16
                        for y in sqY..<min(height, sqY + 14) {
                            for x in sqX..<min(width, sqX + 14) {
                                let o = y * rowBytes + x * 4
                                ptr[o] = 245
                                ptr[o + 1] = 245
                                ptr[o + 2] = 245
                                ptr[o + 3] = 255
                            }
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                #expect(adaptor.append(pb, withPresentationTime: time))
                frame += 1
                if frame == frameCount { videoInput.markAsFinished() }
                progressed = true
            }

            if let audioInput, let desc = audioFormatDesc, audioOffset < totalSamples, audioInput.isReadyForMoreMediaData {
                let count = min(chunkSamples, totalSamples - audioOffset)
                var samples = [Int16](repeating: 0, count: count)
                for i in 0..<count {
                    let sIdx = audioOffset + i
                    let t = Double(sIdx) / Double(sampleRate)
                    let inBurst = withAudioBurst && t >= 1.25 && t <= 1.85
                    let amp: Double = inBurst ? 0.75 : 0.015
                    let freq: Double = inBurst ? 880.0 : 200.0
                    let value = sin(2.0 * .pi * freq * t) * amp
                    samples[i] = Int16(max(-32767, min(32767, Int((value * 32767.0).rounded()))))
                }
                let byteCount = count * MemoryLayout<Int16>.size
                var blockBuffer: CMBlockBuffer?
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault,
                    memoryBlock: nil,
                    blockLength: byteCount,
                    blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil,
                    offsetToData: 0,
                    dataLength: byteCount,
                    flags: kCMBlockBufferAssureMemoryNowFlag,
                    blockBufferOut: &blockBuffer
                )
                let block = try #require(blockBuffer)
                samples.withUnsafeBytes { raw in
                    _ = CMBlockBufferReplaceDataBytes(
                        with: raw.baseAddress!,
                        blockBuffer: block,
                        offsetIntoDestination: 0,
                        dataLength: byteCount
                    )
                }
                var sampleBuffer: CMSampleBuffer?
                CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                    allocator: kCFAllocatorDefault,
                    dataBuffer: block,
                    formatDescription: desc,
                    sampleCount: count,
                    presentationTimeStamp: CMTime(value: CMTimeValue(audioOffset), timescale: CMTimeScale(sampleRate)),
                    packetDescriptions: nil,
                    sampleBufferOut: &sampleBuffer
                )
                let sb = try #require(sampleBuffer)
                #expect(audioInput.append(sb))
                audioOffset += count
                if audioOffset == totalSamples { audioInput.markAsFinished() }
                progressed = true
            }

            if progressed {
                lastProgress = ContinuousClock.now
            } else {
                guard ContinuousClock.now - lastProgress < .seconds(5) else {
                    throw writer.error ?? LuttyError.message("Synthetic audio/video fixture writer stalled.")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
        }

        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Synthetic clip export failed.")
        }
    }
}
