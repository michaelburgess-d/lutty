@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyComposite

private func makeCompositionScratchDirectory(_ name: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appending(path: "\(name)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

private func drainMixer(_ mixer: CompositionAudioMixer, chunkFrames: Int) throws -> (left: [Float], right: [Float]) {
    var left: [Float] = []
    var right: [Float] = []
    while let chunk = try mixer.nextPCMChunk(maxFrames: chunkFrames) {
        let count = Int(chunk.frameLength)
        let channels = try #require(chunk.floatChannelData)
        left.append(contentsOf: UnsafeBufferPointer(start: channels[0], count: count))
        right.append(contentsOf: UnsafeBufferPointer(start: channels[1], count: count))
    }
    return (left, right)
}

private func interleaveStereo(_ left: [Float], _ right: [Float]) -> [Float] {
    var out = [Float](repeating: 0, count: left.count * 2)
    for i in 0..<left.count {
        out[i * 2 + 0] = left[i]
        out[i * 2 + 1] = right[i]
    }
    return out
}

// MARK: - Fast Pure-CPU Tests

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CompositionCoreTests {
    @Test func clockFindsTheSourceTimeThroughOffsetsEndsTrimsFreezesGapsAndSpeed() throws {
        // Three recordings that start and end at different times.
        let bg = CompositionSourceTimeline(
            slotID: "background",
            sourceDuration: CMTime(value: 10, timescale: 1),
            masterOffset: .zero,
            endPolicy: .holdLastFrame
        )
        let camera = CompositionSourceTimeline(
            slotID: "camera",
            sourceDuration: CMTime(value: 3, timescale: 1),
            masterOffset: CMTime(value: 1, timescale: 1),
            endPolicy: .holdLastFrame
        )
        let screen = CompositionSourceTimeline(
            slotID: "screen",
            sourceDuration: CMTime(value: 4, timescale: 1),
            masterOffset: CMTime(value: -1, timescale: 1),
            endPolicy: .showBackground
        )

        let clock = MultiSourceTimelineClock(sources: [bg, camera, screen])
        #expect(clock.naturalDuration == CMTime(value: 10, timescale: 1))

        // t = 0: background at 0, screen pre-rolled to sourceTime = 1, camera not yet started.
        let atZero = clock.activeSources(at: .zero)
        #expect(atZero["background"]?.sourceTime == .zero)
        #expect(atZero["background"]?.isHeld == false)
        #expect(atZero["camera"] == nil)
        #expect(atZero["screen"]?.sourceTime == CMTime(value: 1, timescale: 1))
        #expect(atZero["screen"]?.isHeld == false)

        // t = 2: all three active.
        let atTwo = clock.activeSources(at: CMTime(value: 2, timescale: 1))
        #expect(atTwo["background"]?.sourceTime == CMTime(value: 2, timescale: 1))
        #expect(atTwo["camera"]?.sourceTime == CMTime(value: 1, timescale: 1))
        #expect(atTwo["screen"]?.sourceTime == CMTime(value: 3, timescale: 1))

        // t = 3: screen reached its edited end (masterOffset -1 + duration 4 = 3) -> showBackground omits it.
        let atThree = clock.activeSources(at: CMTime(value: 3, timescale: 1))
        #expect(atThree["screen"] == nil)
        #expect(atThree["camera"]?.sourceTime == CMTime(value: 2, timescale: 1))

        // t = 5: camera ended at t = 4 with holdLastFrame -> stays active, held at sourceTime = 3, rate = 0.
        let atFive = clock.activeSources(at: CMTime(value: 5, timescale: 1))
        let heldCamera = try #require(atFive["camera"])
        #expect(heldCamera.isHeld == true)
        #expect(heldCamera.instantaneousRate == 0)
        #expect(heldCamera.sourceTime == CMTime(value: 3, timescale: 1))

        // Negative / invalid master times return empty.
        #expect(clock.activeSources(at: CMTime(value: -1, timescale: 1)).isEmpty)
        #expect(clock.activeSources(at: .invalid).isEmpty)

        // Build an edited TimelineTimeMap:
        // [0, 1): clip at 2x speed covering source [1, 3)
        // [1, 2): freeze frame holding source 3.0
        // [2, 3): gap (inactive)
        // [3, 5): clip at 0.5x speed covering source [4, 5)
        let doubleSpeed = try #require(RationalRate(numerator: 2, denominator: 1))
        let halfSpeed = try #require(RationalRate(numerator: 1, denominator: 2))
        let segments: [TimelineSegment] = [
            TimelineSegment(
                kind: .clip,
                rationalRate: doubleSpeed,
                startTime: CMTime(value: 0, timescale: 1),
                endTime: CMTime(value: 1, timescale: 1),
                sourceStartTime: CMTime(value: 1, timescale: 1),
                sourceEndTime: CMTime(value: 3, timescale: 1)
            ),
            TimelineSegment(
                kind: .freeze,
                startTime: CMTime(value: 1, timescale: 1),
                endTime: CMTime(value: 2, timescale: 1),
                sourceStartTime: CMTime(value: 3, timescale: 1),
                sourceEndTime: CMTime(value: 3, timescale: 1)
            ),
            TimelineSegment(
                kind: .gap,
                startTime: CMTime(value: 2, timescale: 1),
                endTime: CMTime(value: 3, timescale: 1),
                sourceStartTime: CMTime(value: 3, timescale: 1),
                sourceEndTime: CMTime(value: 4, timescale: 1)
            ),
            TimelineSegment(
                kind: .clip,
                rationalRate: halfSpeed,
                startTime: CMTime(value: 3, timescale: 1),
                endTime: CMTime(value: 5, timescale: 1),
                sourceStartTime: CMTime(value: 4, timescale: 1),
                sourceEndTime: CMTime(value: 5, timescale: 1)
            ),
        ]
        let map = TimelineTimeMap(segments: segments, sourceDuration: CMTime(value: 6, timescale: 1))
        let edited = MultiSourceTimelineClock(sources: [CompositionSourceTimeline(
            slotID: "focus",
            timeMap: map,
            masterOffset: CMTime(value: 2, timescale: 1),
            endPolicy: .holdLastFrame
        )])

        // Master t = 2.5 -> local 0.5 in 2x clip -> source 1 + 0.5*2 = 2.0
        let inFast = try #require(edited.sampleTime(for: "focus", at: CMTime(value: 5, timescale: 2)))
        #expect(inFast.sourceTime == CMTime(value: 2, timescale: 1))
        #expect(inFast.instantaneousRate == 2.0)
        #expect(!inFast.isFrozen && !inFast.isHeld)

        // Master t = 3.5 -> local 1.5 in freeze -> source 3.0, rate 0, isFrozen = true
        let inFreeze = try #require(edited.sampleTime(for: "focus", at: CMTime(value: 7, timescale: 2)))
        #expect(inFreeze.sourceTime == CMTime(value: 3, timescale: 1))
        #expect(inFreeze.instantaneousRate == 0)
        #expect(inFreeze.isFrozen == true)
        #expect(inFreeze.isHeld == false)

        // Master t = 4.5 -> local 2.5 in gap -> nil
        #expect(edited.sampleTime(for: "focus", at: CMTime(value: 9, timescale: 2)) == nil)

        // Master t = 6.0 -> local 4.0 in 0.5x clip -> source 4 + 1.0*0.5 = 4.5
        let inSlow = try #require(edited.sampleTime(for: "focus", at: CMTime(value: 6, timescale: 1)))
        #expect(inSlow.sourceTime == CMTime(value: 9, timescale: 2))
        #expect(inSlow.instantaneousRate == 0.5)

        // Master t = 8.0 -> past local 5.0 -> held at terminal sourceTime 5.0
        let afterEnd = try #require(edited.sampleTime(for: "focus", at: CMTime(value: 8, timescale: 1)))
        #expect(afterEnd.sourceTime == CMTime(value: 5, timescale: 1))
        #expect(afterEnd.isHeld == true)
        #expect(afterEnd.instantaneousRate == 0)

        // Frame grid helpers
        #expect(MultiSourceTimelineClock.frameCount(for: CMTime(value: 1, timescale: 2), frameRate: .rate30) == 15)
        #expect(MultiSourceTimelineClock.masterTime(forFrameIndex: 15, frameRate: .rate30) == CMTime(value: 15, timescale: 30))
    }

    @Test func mixSumsDuckedAndFadedVoicesTheSameHoweverItIsChunked() throws {
        // A voice's gain is its level times its fades times the envelope, whatever order the keyframes came in.
        let envelope = CompositionGainEnvelope(keyframes: [
            CompositionGainKeyframe(timeSeconds: 3.0, gain: 1.0),
            CompositionGainKeyframe(timeSeconds: 1.0, gain: 1.0),
            CompositionGainKeyframe(timeSeconds: 1.5, gain: 0.25),
            CompositionGainKeyframe(timeSeconds: 2.5, gain: 0.25),
        ])

        #expect(abs(envelope.gain(at: 0.0) - 1.0) < 1e-9)
        #expect(abs(envelope.gain(at: 1.0) - 1.0) < 1e-9)
        #expect(abs(envelope.gain(at: 1.25) - 0.625) < 1e-9)
        #expect(abs(envelope.gain(at: 2.0) - 0.25) < 1e-9)
        #expect(abs(envelope.gain(at: 2.75) - 0.625) < 1e-9)
        #expect(abs(envelope.gain(at: 5.0) - 1.0) < 1e-9)

        let dbKey = CompositionGainKeyframe.decibels(-6.0, at: 1.0)
        #expect(abs(dbKey.gain - pow(10.0, -6.0 / 20.0)) < 1e-9)

        let voice = CompositionAudioVoice(
            id: "music",
            url: URL(fileURLWithPath: "/dev/null"),
            masterOffset: CMTime(value: 1, timescale: 1),
            gainEnvelope: envelope,
            baseGain: 0.5,
            fadeInDuration: 0.5,
            fadeOutDuration: 1.0
        )
        // Voice spans [1.0, 5.0] (editedDuration = 4.0)
        #expect(voice.effectiveGain(atMasterTime: 0.9, editedDurationSeconds: 4.0) == 0)
        // t = 1.25: fadeIn = 0.5, envelope = 0.625, baseGain = 0.5 -> 0.15625
        #expect(abs(voice.effectiveGain(atMasterTime: 1.25, editedDurationSeconds: 4.0) - 0.15625) < 1e-9)
        // t = 2.0: fadeIn = 1.0, fadeOut = 1.0, envelope = 0.25, baseGain = 0.5 -> 0.125
        #expect(abs(voice.effectiveGain(atMasterTime: 2.0, editedDurationSeconds: 4.0) - 0.125) < 1e-9)
        // t = 4.5: fadeOut = 0.5, envelope = 1.0, baseGain = 0.5 -> 0.25
        #expect(abs(voice.effectiveGain(atMasterTime: 4.5, editedDurationSeconds: 4.0) - 0.25) < 1e-9)
        #expect(voice.effectiveGain(atMasterTime: 5.0, editedDurationSeconds: 4.0) == 0)

        // The mix of two such voices.
        let sampleRate = 48_000.0
        let duration = CMTime(value: 1, timescale: 2) // 0.5 s = 24,000 frames

        // Voice A: steady 0.2 on left, 0.0 on right, ducks from 1.0 -> 0.25 across [0.1, 0.2] -> holds until 0.3
        let duckEnvelope = CompositionGainEnvelope(keyframes: [
            CompositionGainKeyframe(timeSeconds: 0.10, gain: 1.0),
            CompositionGainKeyframe(timeSeconds: 0.15, gain: 0.25),
            CompositionGainKeyframe(timeSeconds: 0.30, gain: 0.25),
            CompositionGainKeyframe(timeSeconds: 0.35, gain: 1.0),
        ])
        let voiceA = CompositionSyntheticVoice(
            id: "a",
            duration: duration,
            masterOffset: .zero,
            gainEnvelope: duckEnvelope,
            fadeInDuration: 0.05,
            fadeOutDuration: 0.05
        ) { _, _ in (0.2, 0.0) }

        // Voice B: enters at 0.2s, steady 0.1 on left & 0.3 on right.
        let voiceB = CompositionSyntheticVoice(
            id: "b",
            duration: CMTime(value: 3, timescale: 10),
            masterOffset: CMTime(value: 2, timescale: 10)
        ) { _, _ in (0.1, 0.3) }

        let mixerSmall = try CompositionAudioMixer(syntheticVoices: [voiceA, voiceB], duration: duration, sampleRate: sampleRate)
        let mixerLarge = try CompositionAudioMixer(syntheticVoices: [voiceA, voiceB], duration: duration, sampleRate: sampleRate)

        let small = try drainMixer(mixerSmall, chunkFrames: 257)
        let large = try drainMixer(mixerLarge, chunkFrames: 4_096)

        #expect(small.left.count == 24_000)
        #expect(large.left.count == 24_000)
        #expect(small.left == large.left)
        #expect(small.right == large.right)

        // Frame 0: voice A fade-in starts at 0.
        #expect(abs(small.left[0]) < 1e-4)
        // Frame 3,600 (0.075s): voice A full unity (0.2), voice B not started (0.0).
        #expect(abs(small.left[3_600] - 0.2) < 1e-3)
        #expect(abs(small.right[3_600]) < 1e-4)
        // Frame 12,000 (0.25s): voice A ducked (0.2 * 0.25 = 0.05) + voice B (0.1) = 0.15; right = 0.3.
        #expect(abs(small.left[12_000] - 0.15) < 1e-3)
        #expect(abs(small.right[12_000] - 0.30) < 1e-3)
        // Frame 19,200 (0.40s): voice A restored (0.2) + voice B (0.1) = 0.30; right = 0.30.
        #expect(abs(small.left[19_200] - 0.30) < 1e-3)
        #expect(abs(small.right[19_200] - 0.30) < 1e-3)
        // Frame 23,999 (end of fade-out): voice A near 0 + voice B (0.1) = ~0.1.
        #expect(abs(small.left[23_999] - 0.1) < 1e-2)

        // Speech-driven ducking envelope through CompositionAudioMixer: breath hold, long-pause recovery,
        // seek-independent gain, bit-identical chunking, and bit-identical off/unity path.
        let speechRate = 16_000.0
        let speechDuration = CMTime(value: 28, timescale: 10) // 2.8 s
        let speechEnv = SpeechDuckingEnvelope(
            speechRanges: [
                SpeechActivityRange(start: 0.2, end: 0.5),
                SpeechActivityRange(start: 0.7, end: 1.0), // 0.20 s breath (< 0.45 s hold)
                SpeechActivityRange(start: 2.2, end: 2.5), // 1.20 s pause (> 0.45 + 0.50 s)
            ],
            duckDB: -12.0,
            parameters: .default
        )
        let compEnvelope = CompositionGainEnvelope(speechEnv)
        let musicVoice = CompositionSyntheticVoice(
            id: "music",
            duration: speechDuration,
            masterOffset: .zero,
            gainEnvelope: compEnvelope
        ) { _, _ in (0.2, 0.2) }
        let chunkA = try drainMixer(
            try CompositionAudioMixer(syntheticVoices: [musicVoice], duration: speechDuration, sampleRate: speechRate),
            chunkFrames: 137
        )
        let chunkB = try drainMixer(
            try CompositionAudioMixer(syntheticVoices: [musicVoice], duration: speechDuration, sampleRate: speechRate),
            chunkFrames: 4_096
        )
        #expect(chunkA.left == chunkB.left && chunkA.right == chunkB.right)

        let expectedSpeechDuck = Float(0.2 * pow(10.0, -12.0 / 20.0))
        func frame(_ sec: Double) -> Int { Int((sec * speechRate).rounded()) }
        // Before speech (0.04 s): unity; during speech (0.35 s) & breath (0.60 s): ducked;
        // long pause (2.00 s): recovered to unity; second speech (2.35 s): ducked again.
        #expect(abs(chunkA.left[frame(0.04)] - 0.2) < 1e-3)
        #expect(abs(chunkA.left[frame(0.35)] - expectedSpeechDuck) < 1e-3)
        #expect(abs(chunkA.left[frame(0.60)] - expectedSpeechDuck) < 1e-3)
        #expect(abs(chunkA.left[frame(2.00)] - 0.2) < 1e-3)
        #expect(abs(chunkA.left[frame(2.35)] - expectedSpeechDuck) < 1e-3)

        // Ducking off (unity speech envelope) produces bit-identical output to plain `.unity`.
        let unityVoiceFromSpeech = CompositionSyntheticVoice(
            id: "music",
            duration: speechDuration,
            masterOffset: .zero,
            gainEnvelope: CompositionGainEnvelope(SpeechDuckingEnvelope.unity)
        ) { _, _ in (0.2, 0.2) }
        let unityVoicePlain = CompositionSyntheticVoice(
            id: "music",
            duration: speechDuration,
            masterOffset: .zero,
            gainEnvelope: .unity
        ) { _, _ in (0.2, 0.2) }
        let unityA = try drainMixer(
            try CompositionAudioMixer(syntheticVoices: [unityVoiceFromSpeech], duration: speechDuration, sampleRate: speechRate),
            chunkFrames: 1_024
        )
        let unityB = try drainMixer(
            try CompositionAudioMixer(syntheticVoices: [unityVoicePlain], duration: speechDuration, sampleRate: speechRate),
            chunkFrames: 1_024
        )
        #expect(unityA.left == unityB.left && unityA.right == unityB.right)
    }

    @Test func audioMixerLookAheadLimiterClampsHotSumAndCompensatesLatency() throws {
        let sampleRate = 48_000.0
        let duration = CMTime(value: 1, timescale: 2) // 0.5 s = 24,000 frames
        let ceilingDB = AudioTruePeak.defaultCeilingDB // -1.0 dBTP

        // Two loud in-phase 1 kHz tones (0.85 each -> 1.70 summed, ~+4.6 dBFS) starting at frame 4,800 (0.1s).
        let voice1 = CompositionSyntheticVoice(
            id: "hot1",
            duration: CMTime(value: 4, timescale: 10),
            masterOffset: CMTime(value: 1, timescale: 10)
        ) { frame, rate in
            let v = Float(0.85 * sin(2.0 * .pi * 1_000.0 * Double(frame) / rate))
            return (v, v)
        }
        let voice2 = CompositionSyntheticVoice(
            id: "hot2",
            duration: CMTime(value: 4, timescale: 10),
            masterOffset: CMTime(value: 1, timescale: 10)
        ) { frame, rate in
            let v = Float(0.85 * sin(2.0 * .pi * 1_000.0 * Double(frame) / rate))
            return (v, v)
        }

        let mixer = try CompositionAudioMixer(
            syntheticVoices: [voice1, voice2],
            duration: duration,
            sampleRate: sampleRate,
            ceilingDB: ceilingDB
        )
        let output = try drainMixer(mixer, chunkFrames: 1_024)
        #expect(output.left.count == 24_000)

        // Exact latency compensation: before 0.1s (frame 4,800) must remain silent, and energy begins right at 4,800.
        let preOnsetPeak = output.left[0..<4_790].map(abs).max() ?? 0
        #expect(preOnsetPeak < 1e-6)
        let postOnsetPeak = output.left[4_800..<4_860].map(abs).max() ?? 0
        #expect(postOnsetPeak > 0.5)

        // True peak must stay within ceiling + 0.1 dB tolerance.
        let interleaved = interleaveStereo(output.left, output.right)
        let measuredDBTP = AudioTruePeak.measureDBTP(interleaved: interleaved, channels: 2)
        #expect(measuredDBTP <= ceilingDB + 0.1, "Master limiter exceeded ceiling: \(measuredDBTP) dBTP")
        #expect(measuredDBTP > ceilingDB - 1.0, "Master limiter over-attenuated signal: \(measuredDBTP) dBTP")
    }
}

// MARK: - Bounded Media Tests (64x36, <= 1 s synthetic clips)

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct CompositionCoreTestsMedia {
    @Test func exportPipelineCancellationLeavesNoPartialOutputOrStagingFiles() async throws {
        let dir = try makeCompositionScratchDirectory("LuttyCompCancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let destination = dir.appending(path: "cancelled.mp4")

        /// Says when it has drawn a frame, and holds the next one until the export has been cancelled.
        struct HeldRenderer: CompositionFrameRenderer {
            let started: AsyncStream<Void>.Continuation
            let cancelled: DispatchSemaphore

            func renderFrame(at masterTime: CMTime, frameIndex: Int) throws -> CIImage {
                if frameIndex == 1 {
                    started.finish()
                    _ = cancelled.wait(timeout: .now() + 10)
                }
                return CIImage(color: .green).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
            }
        }

        let (started, continuation) = AsyncStream<Void>.makeStream()
        let cancelled = DispatchSemaphore(value: 0)
        let exportTask = Task {
            try await CompositionExportPipeline.export(
                duration: CMTime(value: 1, timescale: 1),
                frameRate: .rate30,
                canvasSize: CGSize(width: 64, height: 36),
                delivery: CompositionDeliverySettings(
                    container: .mp4,
                    codec: .h264,
                    videoBitrate: 1_000_000
                ),
                video: HeldRenderer(started: continuation, cancelled: cancelled),
                audio: nil,
                to: destination
            )
        }
        for await _ in started {}
        exportTask.cancel()
        cancelled.signal()

        do {
            _ = try await exportTask.value
            Issue.record("Expected CancellationError when export task is cancelled.")
        } catch is CancellationError {
            // Expected.
        } catch {
            Issue.record("Unexpected non-cancellation error: \(error)")
        }

        // Destination must not exist and no `.lutty-*` staging folders may remain.
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        let remaining = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(remaining.isEmpty, "Leaked staging/temp entries after cancellation: \(remaining)")
    }
}
