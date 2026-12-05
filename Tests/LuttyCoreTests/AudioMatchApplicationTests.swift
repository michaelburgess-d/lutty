import AVFoundation
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AudioMatchApplicationTests {
    // MARK: - Deterministic DSP helpers

    private struct DeterministicRNG {
        private var state: UInt64

        init(seed: UInt64) { state = seed }

        mutating func nextUniform() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(UInt64(1) << 53) * 2.0 - 1.0
        }
    }

    private static let planarStereo48k = AudioStreamBasicDescription(
        mSampleRate: 48_000,
        mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
        mBytesPerPacket: 4,
        mFramesPerPacket: 1,
        mBytesPerFrame: 4,
        mChannelsPerFrame: 2,
        mBitsPerChannel: 32,
        mReserved: 0
    )

    private static func makeSine(
        frequency: Double,
        amplitude: Double,
        frames: Int,
        sampleRate: Double = 48_000,
        channels: Int = 1,
        phaseOffset: Double = 0
    ) -> [Float] {
        var pcm = [Float](repeating: 0, count: frames * channels)
        let step = 2.0 * .pi * frequency / sampleRate
        for frame in 0..<frames {
            let value = Float(amplitude * sin(phaseOffset + step * Double(frame)))
            for ch in 0..<channels {
                pcm[frame * channels + ch] = value
            }
        }
        return pcm
    }

    private static func processInterleaved(
        _ input: [Float],
        channels: Int,
        processor: inout AudioProcessor
    ) -> [Float] {
        let frames = input.count / channels
        var samples = input
        samples.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels),
                    mDataByteSize: UInt32(raw.count),
                    mData: raw.baseAddress
                )
            )
            withUnsafeMutablePointer(to: &list) {
                processor.process(UnsafeMutableAudioBufferListPointer($0), frames: frames)
            }
        }
        return samples
    }

    private static func processPlanar(
        _ planes: [[Float]],
        processor: inout AudioProcessor
    ) -> [[Float]] {
        let channels = planes.count
        let frames = planes.first?.count ?? 0
        var storage = [Float](repeating: 0, count: channels * frames)
        for ch in 0..<channels {
            for frame in 0..<frames {
                storage[ch * frames + frame] = planes[ch][frame]
            }
        }
        let list = AudioBufferList.allocate(maximumBuffers: channels)
        defer { free(list.unsafeMutablePointer) }
        storage.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for ch in 0..<channels {
                list[ch] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(frames * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(base + ch * frames)
                )
            }
            processor.process(list, frames: frames)
        }
        return (0..<channels).map { ch in
            Array(storage[(ch * frames)..<((ch + 1) * frames)])
        }
    }

    private static func channelRMSDB(
        _ interleaved: [Float],
        channels: Int,
        channel: Int,
        startFrame: Int,
        endFrame: Int
    ) -> Double {
        var sumSq = 0.0
        let count = max(1, endFrame - startFrame)
        for frame in startFrame..<endFrame {
            let value = Double(interleaved[frame * channels + channel])
            sumSq += value * value
        }
        return 20.0 * log10(max(sqrt(sumSq / Double(count)), 1e-12))
    }

    /// Planar stereo tap source matching `AudioDeliveryTests.FakeTapSource` for in-memory preview parity.
    private final class StereoPreviewFixtureSource {
        let left: [Float]
        let right: [Float]
        var sliceStart = 0
        var startOfStream = true

        init(left: [Float], right: [Float]) {
            self.left = left
            self.right = right
        }

        func pull(_ count: Int, _ list: UnsafeMutableAudioBufferListPointer) -> AudioTapPull {
            for (index, lane) in [left, right].enumerated() {
                let data = list[index].mData!.assumingMemoryBound(to: Float.self)
                for frame in 0..<count {
                    let position = sliceStart + frame
                    data[frame] = position < lane.count ? lane[position] : 0
                }
            }
            let flags: MTAudioProcessingTapFlags = startOfStream
                ? MTAudioProcessingTapFlags(kMTAudioProcessingTapFlag_StartOfStream)
                : 0
            return AudioTapPull(
                status: noErr,
                frames: count,
                flags: flags,
                timeRange: CMTimeRange(
                    start: CMTime(value: CMTimeValue(sliceStart), timescale: 48_000),
                    duration: CMTime(value: CMTimeValue(count), timescale: 48_000)
                )
            )
        }

        var feed: AudioPreviewFeed { Feed(left: left, right: right) }

        private final class Feed: AudioPreviewFeed {
            let left: [Float]
            let right: [Float]

            init(left: [Float], right: [Float]) {
                self.left = left
                self.right = right
            }

            func start(at frame: Int64) throws -> AudioPreviewFeedReader {
                Reader(left: left, right: right, position: Int(frame))
            }

            private final class Reader: AudioPreviewFeedReader {
                let left: [Float]
                let right: [Float]
                var position: Int

                init(left: [Float], right: [Float], position: Int) {
                    self.left = left
                    self.right = right
                    self.position = position
                }

                func next(_ body: (UnsafeBufferPointer<Float>, Int64) throws -> Void) throws -> Bool {
                    let count = min(1_000, left.count - position)
                    guard count > 0 else { return false }
                    var chunk = [Float](repeating: 0, count: count * 2)
                    for index in 0..<count {
                        chunk[index * 2] = left[position + index]
                        chunk[index * 2 + 1] = right[position + index]
                    }
                    try chunk.withUnsafeBufferPointer { try body($0, Int64(position)) }
                    position += count
                    return true
                }

                func cancel() {}
            }
        }
    }

    private static func runExportPreEncoderPCM(
        left: [Float],
        right: [Float],
        edits: AudioEdits,
        chunkFrames: Int = 1_000
    ) throws -> (left: [Float], right: [Float]) {
        let frames = left.count
        let delivery = AudioDeliveryFormat(
            sampleRate: 48_000,
            sourceChannels: 2,
            outputChannels: 2,
            ceilingDB: AudioTruePeak.defaultCeilingDB,
            sourceLayout: nil,
            aac: nil
        )
        let renderer = try AudioExportRenderer(
            edits: edits,
            gain: 1,
            delivery: delivery,
            channelLabels: nil,
            engines: .basic
        )
        var outLeft = [Float](repeating: 0, count: frames)
        var outRight = [Float](repeating: 0, count: frames)
        var receivedFrames = 0

        let collect: AudioExportRenderer.Sink = { buffer, start in
            let count = buffer.count / 2
            let base = Int(start)
            for index in 0..<count {
                let pos = base + index
                if pos >= 0 && pos < frames {
                    outLeft[pos] = buffer[index * 2]
                    outRight[pos] = buffer[index * 2 + 1]
                }
            }
            receivedFrames += count
        }

        var offset = 0
        while offset < frames {
            let count = min(chunkFrames, frames - offset)
            var chunk = [Float](repeating: 0, count: count * 2)
            for index in 0..<count {
                chunk[index * 2] = left[offset + index]
                chunk[index * 2 + 1] = right[offset + index]
            }
            try chunk.withUnsafeBufferPointer { try renderer.render($0, at: Int64(offset), into: collect) }
            offset += count
        }
        try renderer.finish(into: collect)
        #expect(receivedFrames == frames)
        return (outLeft, outRight)
    }

    private static func runPreviewTapPCM(
        left: [Float],
        right: [Float],
        edits: AudioEdits,
        sliceFrames: Int = 512
    ) -> (played: [Int: (left: Float, right: Float)], issue: String?, missingFrames: Int) {
        let source = StereoPreviewFixtureSource(left: left, right: right)
        let client = AudioPlayerTap.makeClient(
            edits: edits,
            gain: 1,
            boundaries: .empty,
            channelLabels: nil,
            channels: 2,
            meterOutput: true,
            stages: nil,
            previewSource: AudioPreviewSource(layout: nil, layoutChannels: nil) { _, _ in source.feed },
            waitsForRenderer: true
        )
        client.rendererWaitLimit = 5
        client.prepare(maxFrames: sliceFrames, format: Self.planarStereo48k)
        defer { client.unprepare() }

        let slices = (left.count + sliceFrames - 1) / sliceFrames + 2
        var played: [Int: (left: Float, right: Float)] = [:]
        let storage = UnsafeMutablePointer<Float>.allocate(capacity: 2 * sliceFrames)
        defer { storage.deallocate() }
        let list = AudioBufferList.allocate(maximumBuffers: 2)
        defer { free(list.unsafeMutablePointer) }
        var flags: MTAudioProcessingTapFlags = 0

        for _ in 0..<slices {
            for channel in 0..<2 {
                list[channel] = AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(sliceFrames * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(storage + channel * sliceFrames)
                )
            }
            let produced = client.process(frames: sliceFrames, output: list, flags: &flags, pull: source.pull)
            source.startOfStream = false
            let outL = list[0].mData!.assumingMemoryBound(to: Float.self)
            let outR = list[1].mData!.assumingMemoryBound(to: Float.self)
            for frame in 0..<produced {
                played[source.sliceStart + frame] = (outL[frame], outR[frame])
            }
            source.sliceStart += sliceFrames
        }

        return (played, client.issue, client.previewStats?.missingFrames ?? -1)
    }

    // MARK: - 1. Legacy serialization, highPassHz round-trip and validation

    @Test func legacySerializedEditsDecodeWithNilHighPassAndPreserveSerialization() throws {
        // Version 1 saved edits (no highPassHz, no loudnessTarget; normalizeLoudness migrates to Podcast).
        let legacyV1 = Data("""
        {"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":true,
         "gainDB":-1.5,"bassDB":2,"midDB":0,"trebleDB":-1,"noiseReduction":0.2,"voiceMode":"off"}
        """.utf8)
        let decodedV1 = try JSONDecoder().decode(AudioEdits.self, from: legacyV1)
        #expect(decodedV1.highPassHz == nil)
        #expect(decodedV1.normalizeLoudness == true)
        #expect(decodedV1.loudnessTarget == .podcast)
        #expect(decodedV1.gainDB == -1.5)
        #expect(decodedV1.bassDB == 2)
        #expect(decodedV1.trebleDB == -1)
        #expect(decodedV1.noiseReduction == 0.2)
        #expect(decodedV1.isValid)

        // Version 2 saved edits (no highPassHz, automatic loudnessTarget).
        let legacyV2 = Data("""
        {"muted":false,"removed":false,"leftMuted":false,"rightMuted":false,"normalizeLoudness":true,
         "gainDB":0,"bassDB":0,"midDB":0,"trebleDB":0,"noiseReduction":0,"voiceMode":"off",
         "loudnessTarget":"automatic"}
        """.utf8)
        let decodedV2 = try JSONDecoder().decode(AudioEdits.self, from: legacyV2)
        #expect(decodedV2.highPassHz == nil)
        #expect(decodedV2.normalizeLoudness == true)
        #expect(decodedV2.loudnessTarget == nil)
        #expect(decodedV2.isValid)

        // Encoding with highPassHz == nil must omit the "highPassHz" key so existing serialization stays unchanged.
        var editsWithoutHPF = AudioEdits()
        editsWithoutHPF.gainDB = 2.0
        let encodedNilData = try JSONEncoder().encode(editsWithoutHPF)
        let encodedNilObject = try #require(JSONSerialization.jsonObject(with: encodedNilData) as? [String: Any])
        #expect(encodedNilObject["highPassHz"] == nil)

        // Round-trip valid highPassHz values across the supported range.
        for cutoff in [AudioEdits.highPassRangeHz.lowerBound, 80.0, AudioEdits.highPassRangeHz.upperBound] {
            var edits = AudioEdits()
            edits.highPassHz = cutoff
            #expect(edits.isValid)
            #expect(!edits.isNeutral)
            let data = try JSONEncoder().encode(edits)
            let raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(raw["highPassHz"] as? Double == cutoff)
            let decoded = try JSONDecoder().decode(AudioEdits.self, from: data)
            #expect(decoded == edits)
            #expect(decoded.highPassHz == cutoff)
        }
    }

    @Test func highPassValidationBoundsLoudnessSourceAndChangeCapture() throws {
        // Validation bounds: nil and 20...200 Hz are valid; out-of-range and non-finite values are invalid.
        var edits = AudioEdits()
        #expect(edits.isValid)
        for validHz in [20.0, 50.0, 80.0, 120.0, 200.0] {
            edits.highPassHz = validHz
            #expect(edits.isValid, "Expected \(validHz) Hz to be valid")
        }
        for invalidHz in [0.0, -1.0, -80.0, 19.99, 200.01, Double.nan, Double.infinity, -Double.infinity] {
            edits.highPassHz = invalidHz
            #expect(!edits.isValid, "Expected \(invalidHz) Hz to be invalid")
        }

        // loudnessSource tracks highPassHz so cached loudness analysis invalidates when highPassHz changes.
        let base = AudioEdits()
        var hp80 = AudioEdits()
        hp80.highPassHz = 80
        var hp80WithGain = hp80
        hp80WithGain.gainDB = 3.5
        var hp120 = AudioEdits()
        hp120.highPassHz = 120
        #expect(base.loudnessSource != hp80.loudnessSource)
        #expect(hp80.loudnessSource != hp120.loudnessSource)
        #expect(hp80.loudnessSource == hp80WithGain.loudnessSource)

        // AudioEdits.Change captures setting, updating, and clearing highPassHz, and preserves legacy Change decoding.
        let enableChange = try #require(AudioEdits.Change(before: base, after: hp80))
        #expect(!enableChange.isEmpty)
        let enableData = try JSONEncoder().encode(enableChange)
        let decodedEnable = try JSONDecoder().decode(AudioEdits.Change.self, from: enableData)
        var target = AudioEdits()
        target.gainDB = -2.0
        decodedEnable.apply(to: &target)
        #expect(target.highPassHz == 80)
        #expect(target.gainDB == -2.0)

        let clearChange = try #require(AudioEdits.Change(before: hp80, after: base))
        #expect(!clearChange.isEmpty)
        clearChange.apply(to: &target)
        #expect(target.highPassHz == nil)
        #expect(target.gainDB == -2.0)

        // Legacy AudioEdits.Change JSON without highPassHz keeps existing highPassHz untouched.
        let legacyChangeData = Data(#"{"gainDB": 1.5}"#.utf8)
        let legacyChange = try JSONDecoder().decode(AudioEdits.Change.self, from: legacyChangeData)
        var withExistingHPF = AudioEdits()
        withExistingHPF.highPassHz = 95
        legacyChange.apply(to: &withExistingHPF)
        #expect(withExistingHPF.gainDB == 1.5)
        #expect(withExistingHPF.highPassHz == 95)
    }

    // MARK: - 2. Absent-filter behavior and topology

    @Test func absentHighPassPreservesInactiveDSPPathLatencyAndTopology() {
        let frames = 4_800
        let input = Self.makeSine(frequency: 40, amplitude: 0.25, frames: frames, sampleRate: 48_000, channels: 2)

        let neutral = AudioEdits()
        var withHPF = AudioEdits()
        withHPF.highPassHz = 80

        // High-pass is zero-latency IIR: topology and latency match neutral edits.
        #expect(AudioProcessor.Topology.preferred(for: neutral, channels: 2) == .basic)
        #expect(AudioProcessor.Topology.preferred(for: withHPF, channels: 2) == .basic)
        let neutralProc = AudioProcessor(edits: neutral, rate: 48_000, channels: 2)
        let hpfProc = AudioProcessor(edits: withHPF, rate: 48_000, channels: 2)
        #expect(neutralProc.latencyFrames == hpfProc.latencyFrames)

        // Inactive high-pass with neutral edits passes 40 Hz bit-for-bit untouched.
        var bypassProc = AudioProcessor(edits: neutral, rate: 48_000, channels: 2, applyLimiter: false)
        let bypassOutput = Self.processInterleaved(input, channels: 2, processor: &bypassProc)
        #expect(bypassOutput == input)

        // Non-positive or non-finite highPassHz falls back safely to the inactive path without NaN/Inf.
        for invalid in [0.0, -80.0, Double.nan, -Double.infinity] {
            var badEdits = AudioEdits()
            badEdits.highPassHz = invalid
            var badProc = AudioProcessor(edits: badEdits, rate: 48_000, channels: 2, applyLimiter: false)
            let badOutput = Self.processInterleaved(input, channels: 2, processor: &badProc)
            #expect(badOutput == input)
        }
    }

    // MARK: - 3. Multichannel attenuation, planar/interleaved parity and channel isolation

    @Test func highPassAttenuatesAcrossSampleRatesChannelCountsAndLayoutsWithoutBleed() {
        var edits = AudioEdits()
        edits.highPassHz = 80

        for rate in [48_000.0, 44_100.0] {
            let frames = Int(0.4 * rate)
            let settle = Int(0.1 * rate)
            let amplitude = 0.25
            let inputDB = 20.0 * log10(amplitude / sqrt(2.0))

            // Mono and stereo attenuation checks: 40 Hz (~-12.3 dB), 80 Hz (~-3.01 dB), 1 kHz (~0 dB).
            for channelCount in [1, 2] {
                for (frequency, expectedRangeDB): (Double, ClosedRange<Double>) in [
                    (40.0, -13.0 ... -11.5),
                    (80.0, -3.4 ... -2.7),
                    (1_000.0, -0.15 ... 0.15),
                ] {
                    let input = Self.makeSine(
                        frequency: frequency,
                        amplitude: amplitude,
                        frames: frames,
                        sampleRate: rate,
                        channels: channelCount
                    )
                    var proc = AudioProcessor(edits: edits, rate: rate, channels: channelCount, applyLimiter: false)
                    let output = Self.processInterleaved(input, channels: channelCount, processor: &proc)
                    for ch in 0..<channelCount {
                        let deltaDB = Self.channelRMSDB(output, channels: channelCount, channel: ch,
                                                        startFrame: settle, endFrame: frames) - inputDB
                        #expect(expectedRangeDB.contains(deltaDB),
                                "rate=\(rate) ch=\(ch)/\(channelCount) freq=\(frequency)Hz gain=\(deltaDB)dB")
                    }
                }
            }
        }

        // 6-channel surround: independent per-channel state and zero cross-channel bleed on silent LFE channel.
        let frames = 9_600
        let settle = 2_400
        let rate = 48_000.0
        let amplitude = 0.25
        let inputDB = 20.0 * log10(amplitude / sqrt(2.0))
        var surround = [Float](repeating: 0, count: frames * 6)
        for frame in 0..<frames {
            let t = Double(frame) / rate
            let s40 = Float(amplitude * sin(2.0 * .pi * 40.0 * t))
            let s80 = Float(amplitude * sin(2.0 * .pi * 80.0 * t))
            let s1k = Float(amplitude * sin(2.0 * .pi * 1_000.0 * t))
            surround[frame * 6 + 0] = s40       // L: 40 Hz
            surround[frame * 6 + 1] = s80       // R: 80 Hz
            surround[frame * 6 + 2] = s1k       // C: 1 kHz
            surround[frame * 6 + 3] = 0         // LFE: silence (bleed sentinel)
            surround[frame * 6 + 4] = -s40      // Ls: inverted 40 Hz
            surround[frame * 6 + 5] = 0.5 * s1k // Rs: half-amplitude 1 kHz
        }
        var surroundProc = AudioProcessor(edits: edits, rate: rate, channels: 6, applyLimiter: false)
        let surroundOut = Self.processInterleaved(surround, channels: 6, processor: &surroundProc)

        let ch0Gain = Self.channelRMSDB(surroundOut, channels: 6, channel: 0, startFrame: settle, endFrame: frames) - inputDB
        let ch1Gain = Self.channelRMSDB(surroundOut, channels: 6, channel: 1, startFrame: settle, endFrame: frames) - inputDB
        let ch2Gain = Self.channelRMSDB(surroundOut, channels: 6, channel: 2, startFrame: settle, endFrame: frames) - inputDB
        #expect((-13.0 ... -11.5).contains(ch0Gain))
        #expect((-3.4 ... -2.7).contains(ch1Gain))
        #expect((-0.15 ... 0.15).contains(ch2Gain))

        // Silent channel stays exact zero; inverted channel stays exact negation of channel 0.
        for frame in 0..<frames {
            #expect(surroundOut[frame * 6 + 3] == 0)
            #expect(abs(surroundOut[frame * 6 + 4] + surroundOut[frame * 6 + 0]) < 1e-6)
            #expect(abs(surroundOut[frame * 6 + 5] - 0.5 * surroundOut[frame * 6 + 2]) < 1e-6)
        }

        // Planar vs interleaved bit-for-bit parity with high-pass + EQ + gain active.
        var combinedEdits = AudioEdits()
        combinedEdits.highPassHz = 80
        combinedEdits.bassDB = -2.0
        combinedEdits.trebleDB = 1.5
        combinedEdits.gainDB = -1.0
        var rng = DeterministicRNG(seed: 0x1234_5678)
        let left = (0..<2_048).map { _ in Float(0.15 * rng.nextUniform()) }
        let right = (0..<2_048).map { _ in Float(0.12 * rng.nextUniform()) }
        var interleaved = [Float](repeating: 0, count: 4_096)
        for frame in 0..<2_048 {
            interleaved[frame * 2] = left[frame]
            interleaved[frame * 2 + 1] = right[frame]
        }
        var procInterleaved = AudioProcessor(edits: combinedEdits, rate: 48_000, channels: 2)
        var procPlanar = AudioProcessor(edits: combinedEdits, rate: 48_000, channels: 2)
        let outInterleaved = Self.processInterleaved(interleaved, channels: 2, processor: &procInterleaved)
        let outPlanar = Self.processPlanar([left, right], processor: &procPlanar)
        for frame in 0..<2_048 {
            #expect(outInterleaved[frame * 2] == outPlanar[0][frame])
            #expect(outInterleaved[frame * 2 + 1] == outPlanar[1][frame])
        }
    }

    // MARK: - 4. Buffer-boundary chunk parity, reset and smooth parameter transitions

    @Test func highPassPreservesChunkBoundaryParityResetAndSmoothParameterTransitions() {
        let rate = 48_000.0
        var edits = AudioEdits()
        edits.highPassHz = 80
        edits.bassDB = 1.5
        edits.gainDB = -1.5

        // Build deterministic composite 2-channel fixture (40 Hz rumble + 1 kHz tone + noise).
        let totalFrames = 2_048
        var rng = DeterministicRNG(seed: 0xABCD_EF01)
        var fixture = [Float](repeating: 0, count: totalFrames * 2)
        for frame in 0..<totalFrames {
            let t = Double(frame) / rate
            let rumble = 0.20 * sin(2.0 * .pi * 40.0 * t)
            let tone = 0.12 * sin(2.0 * .pi * 1_000.0 * t)
            fixture[frame * 2] = Float(rumble + tone + 0.04 * rng.nextUniform())
            fixture[frame * 2 + 1] = Float(-0.8 * rumble + 0.7 * tone + 0.04 * rng.nextUniform())
        }

        // Monolithic vs irregular chunk sizes must be bit-for-bit identical.
        var monolithicProc = AudioProcessor(edits: edits, rate: rate, channels: 2)
        let monolithic = Self.processInterleaved(fixture, channels: 2, processor: &monolithicProc)

        var chunkedProc = AudioProcessor(edits: edits, rate: rate, channels: 2)
        let chunkSizes = [1, 17, 63, 128, 257, 512, 333, 737]
        #expect(chunkSizes.reduce(0, +) == totalFrames)
        var chunked: [Float] = []
        chunked.reserveCapacity(fixture.count)
        var cursor = 0
        for count in chunkSizes {
            let slice = Array(fixture[(cursor * 2)..<((cursor + count) * 2)])
            chunked.append(contentsOf: Self.processInterleaved(slice, channels: 2, processor: &chunkedProc))
            cursor += count
        }
        #expect(chunked == monolithic)

        // Reset restores exact initial state matching a fresh processor.
        monolithicProc.reset()
        let afterReset = Self.processInterleaved(fixture, channels: 2, processor: &monolithicProc)
        #expect(afterReset == monolithic)

        // Mid-ramp reset snaps high-pass wet/coefficients cleanly to the target state.
        var midRampOn = AudioProcessor(edits: AudioEdits(), rate: rate, channels: 2, applyLimiter: false)
        midRampOn.update(edits: edits)
        _ = Self.processInterleaved(Array(fixture.prefix(200)), channels: 2, processor: &midRampOn)
        midRampOn.reset()
        var freshOn = AudioProcessor(edits: edits, rate: rate, channels: 2, applyLimiter: false)
        #expect(
            Self.processInterleaved(fixture, channels: 2, processor: &midRampOn)
                == Self.processInterleaved(fixture, channels: 2, processor: &freshOn)
        )

        var midRampOff = AudioProcessor(edits: edits, rate: rate, channels: 2, applyLimiter: false)
        midRampOff.update(edits: AudioEdits())
        _ = Self.processInterleaved(Array(fixture.prefix(200)), channels: 2, processor: &midRampOff)
        midRampOff.reset()
        var freshOff = AudioProcessor(edits: AudioEdits(), rate: rate, channels: 2, applyLimiter: false)
        #expect(
            Self.processInterleaved(fixture, channels: 2, processor: &midRampOff)
                == Self.processInterleaved(fixture, channels: 2, processor: &freshOff)
        )

        // Smooth dynamic parameter transitions: nil -> 80 Hz -> 160 Hz -> nil on a continuous 40 Hz stereo sine.
        let segmentFrames = 9_600 // 200 ms per segment (8x the 25 ms ramp time constant)
        let settleOffset = 6_000
        let amplitude = 0.25
        let inputDB = 20.0 * log10(amplitude / sqrt(2.0))
        let totalTransitionFrames = segmentFrames * 4
        let continuous40Hz = Self.makeSine(
            frequency: 40,
            amplitude: amplitude,
            frames: totalTransitionFrames,
            sampleRate: rate,
            channels: 2
        )

        var dynamicProc = AudioProcessor(edits: AudioEdits(), rate: rate, channels: 2, applyLimiter: false)
        var hp80 = AudioEdits()
        hp80.highPassHz = 80
        var hp160 = AudioEdits()
        hp160.highPassHz = 160

        let states: [AudioEdits] = [AudioEdits(), hp80, hp160, AudioEdits()]
        var segments: [[Float]] = []
        var fullOutput: [Float] = []
        fullOutput.reserveCapacity(continuous40Hz.count)

        for (index, state) in states.enumerated() {
            if index > 0 {
                dynamicProc.update(edits: state)
            }
            let start = index * segmentFrames * 2
            let end = (index + 1) * segmentFrames * 2
            let rendered = Self.processInterleaved(Array(continuous40Hz[start..<end]), channels: 2, processor: &dynamicProc)
            segments.append(rendered)
            fullOutput.append(contentsOf: rendered)
        }

        // Every sample stays finite and smooth across all transitions (no step spike or blow-up).
        let allFinite = fullOutput.allSatisfy { $0.isFinite }
        #expect(allFinite)
        var maxStep: Float = 0
        for frame in 1..<totalTransitionFrames {
            maxStep = max(
                maxStep,
                abs(fullOutput[frame * 2] - fullOutput[(frame - 1) * 2]),
                abs(fullOutput[frame * 2 + 1] - fullOutput[(frame - 1) * 2 + 1])
            )
        }
        // A 40 Hz sine at A = 0.25 has max sample delta ~0.0013; smooth 25 ms ramp keeps max delta tiny.
        #expect(maxStep < 0.02, "Unexpected transition step \(maxStep)")

        let gainOff1 = Self.channelRMSDB(segments[0], channels: 2, channel: 0, startFrame: settleOffset, endFrame: segmentFrames) - inputDB
        let gain80 = Self.channelRMSDB(segments[1], channels: 2, channel: 0, startFrame: settleOffset, endFrame: segmentFrames) - inputDB
        let gain160 = Self.channelRMSDB(segments[2], channels: 2, channel: 0, startFrame: settleOffset, endFrame: segmentFrames) - inputDB
        let gainOff2 = Self.channelRMSDB(segments[3], channels: 2, channel: 0, startFrame: settleOffset, endFrame: segmentFrames) - inputDB

        #expect(abs(gainOff1) < 0.1)
        #expect((-13.0 ... -11.5).contains(gain80))
        #expect(gain160 < -22.0)
        #expect(abs(gainOff2) < 0.1)
    }

    // MARK: - 5. Resolved AudioMatchAdjustment -> AudioEdits application

    @Test func resolvedApplicationFollowsPlan22PolicyForFreshSilentOffLevelsAndTone() {
        // Fresh AudioEdits via all Core entry points.
        let toneAdjustment = AudioMatchAdjustment(
            clipClass: .speech,
            gainDB: 4.5,
            highPassHz: 80,
            noiseReduction: 0.22,
            eqDeltasDB: AudioMatchBandValues(bass: -2.0, lowMid: 1.0, mid: 0.0, highMid: 0.5, treble: 2.5)
        )
        #expect(toneAdjustment.isRendererCompatible)

        let fromApplying = toneAdjustment.applying()
        let fromAudioEdits = toneAdjustment.audioEdits
        let fromStatic = AudioMatch.apply(toneAdjustment)
        var fromInPlace = AudioEdits()
        toneAdjustment.apply(to: &fromInPlace)

        #expect(fromApplying == fromAudioEdits)
        #expect(fromApplying == fromStatic)
        #expect(fromApplying == fromInPlace)
        #expect(fromApplying.isValid)
        #expect(!fromApplying.normalizeLoudness)
        #expect(fromApplying.gainDB == 4.5)
        #expect(fromApplying.highPassHz == 80)
        #expect(fromApplying.noiseReduction == 0.22)
        #expect(fromApplying.bassDB == -2.0)
        #expect(fromApplying.lowMidDB == 1.0)
        #expect(fromApplying.midDB == 0.0)
        #expect(fromApplying.highMidDB == 0.5)
        #expect(fromApplying.trebleDB == 2.5)
        #expect(fromApplying.voiceMode == .off)

        // Pre-existing user edits with normalization, mutes, voice mode, per-channel EQ, high-pass and denoise.
        var existing = AudioEdits()
        existing.muted = false
        existing.removed = false
        existing.leftMuted = true
        existing.rightMuted = false
        existing.normalizeLoudness = true
        existing.loudnessTarget = .broadcast
        existing.gainDB = 5.0
        existing.bassDB = 2.0
        existing.lowMidDB = -1.0
        existing.setEQGain(4.0, for: .bass, channel: .left)
        existing.setEQGain(1.5, for: .mid, channel: .left)
        existing.setEQGain(-2.0, for: .treble, channel: .right)
        existing.highPassHz = 65.0
        existing.noiseReduction = 0.40
        existing.voiceMode = .isolate

        // Silent clip (even if non-zero fields were constructed manually) is always a no-op and preserves normalizeLoudness.
        let silentNeutral = AudioMatchAdjustment.neutral(clipClass: .silent)
        let silentForced = AudioMatchAdjustment(
            clipClass: .silent,
            gainDB: 5.0,
            highPassHz: 80.0,
            noiseReduction: 0.30,
            eqDeltasDB: AudioMatchBandValues(bass: 2.0)
        )
        #expect(AudioMatch.apply(silentNeutral, to: existing) == existing)
        #expect(AudioMatch.apply(silentForced, to: existing) == existing)

        // `.off` mode produces a neutral adjustment which is also a no-op, preserving normalizeLoudness and gainDB.
        let sampleProfile = AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .speech,
            integratedLUFS: -20,
            speechLUFS: -20,
            noiseFloorLUFS: -55,
            speechFraction: 0.6,
            rumbleRatio: 0.1,
            bandLevelsDB: AudioMatchBandValues(bass: -20, lowMid: -20, mid: -20, highMid: -20, treble: -20),
            truePeakDBTP: -6
        )
        let offAdjustments = AudioMatch.solve([sampleProfile], options: .init(mode: .off))
        #expect(offAdjustments.count == 1 && offAdjustments[0].isNeutral)
        #expect(AudioMatch.apply(offAdjustments[0], to: existing) == existing)

        // `.levels` mode disables normalizeLoudness and updates gainDB, preserving highPassHz, EQ, denoise and unrelated decisions.
        let levelsAdjustment = AudioMatchAdjustment(clipClass: .speech, gainDB: -3.5)
        let afterLevels = AudioMatch.apply(levelsAdjustment, to: existing)
        #expect(afterLevels.isValid)
        #expect(!afterLevels.normalizeLoudness)
        #expect(afterLevels.loudnessTarget == .broadcast)
        #expect(afterLevels.gainDB == -3.5)
        #expect(afterLevels.highPassHz == 65.0)
        #expect(afterLevels.noiseReduction == 0.40)
        #expect(afterLevels.leftMuted == true)
        #expect(afterLevels.rightMuted == false)
        #expect(afterLevels.voiceMode == .isolate)
        #expect(afterLevels.eqGain(for: .bass, channel: .both) == 2.0)
        #expect(afterLevels.eqGain(for: .bass, channel: .left) == 4.0)
        #expect(afterLevels.eqGain(for: .mid, channel: .left) == 1.5)
        #expect(afterLevels.eqGain(for: .treble, channel: .right) == -2.0)

        // `.tone` mode sets shared highPassHz, composes EQ deltas while preserving L/R offsets,
        // and raises noiseReduction via max(existing, resolved) without weakening stronger user denoise.
        let lowerNoiseTone = AudioMatchAdjustment(
            clipClass: .speech,
            gainDB: -3.5,
            highPassHz: 80.0,
            noiseReduction: 0.15,
            eqDeltasDB: AudioMatchBandValues(bass: 1.5, lowMid: 1.0, mid: 0.0, highMid: -2.0, treble: 2.0)
        )
        let afterLowerNoise = AudioMatch.apply(lowerNoiseTone, to: existing)
        #expect(afterLowerNoise.isValid)
        #expect(!afterLowerNoise.normalizeLoudness)
        #expect(afterLowerNoise.loudnessTarget == .broadcast)
        #expect(afterLowerNoise.gainDB == -3.5)
        #expect(afterLowerNoise.highPassHz == 80.0)
        #expect(afterLowerNoise.noiseReduction == 0.40) // stronger user denoise preserved
        #expect(afterLowerNoise.leftMuted == true)
        #expect(afterLowerNoise.voiceMode == .isolate)
        #expect(afterLowerNoise.eqGain(for: .bass, channel: .both) == 3.5)
        #expect(afterLowerNoise.eqGain(for: .bass, channel: .left) == 5.5)
        #expect(afterLowerNoise.eqGain(for: .bass, channel: .right) == 3.5)
        #expect(afterLowerNoise.lowMidDB == nil) // -1.0 + 1.0 == 0 canonicalizes to nil
        #expect(afterLowerNoise.eqGain(for: .mid, channel: .both) == 0.0)
        #expect(afterLowerNoise.eqGain(for: .mid, channel: .left) == 1.5) // untouched zero-delta band
        #expect(afterLowerNoise.eqGain(for: .highMid, channel: .both) == -2.0)
        #expect(afterLowerNoise.eqGain(for: .treble, channel: .both) == 2.0)
        #expect(afterLowerNoise.eqGain(for: .treble, channel: .left) == 2.0)
        #expect(afterLowerNoise.eqGain(for: .treble, channel: .right) == 0.0)

        // Higher resolved noiseReduction raises user noiseReduction.
        let higherNoiseTone = AudioMatchAdjustment(
            clipClass: .speech,
            gainDB: -3.5,
            highPassHz: 80.0,
            noiseReduction: 0.55
        )
        #expect(AudioMatch.apply(higherNoiseTone, to: existing).noiseReduction == 0.55)
    }

    @Test func resolvedApplicationClampsOutOfRangeValuesAndNeverRebasesOnReplay() throws {
        // isRendererCompatible checks AudioEdits.highPassRangeHz (20...200 Hz).
        #expect(AudioMatch.highPassRangeHz == AudioEdits.highPassRangeHz)
        #expect(AudioMatchAdjustment(clipClass: .speech, highPassHz: 20).isRendererCompatible)
        #expect(AudioMatchAdjustment(clipClass: .speech, highPassHz: 200).isRendererCompatible)
        #expect(!AudioMatchAdjustment(clipClass: .speech, highPassHz: 10).isRendererCompatible)
        #expect(!AudioMatchAdjustment(clipClass: .speech, highPassHz: 250).isRendererCompatible)

        // Extreme out-of-range adjustment (including decoded JSON) clamps safely to valid AudioEdits bounds.
        let extremeJSON = Data("""
        {
          "clipClass": "speech",
          "gainDB": 24.0,
          "highPassHz": 500.0,
          "noiseReduction": 1.8,
          "eqDeltasDB": {"bass": 10.0, "lowMid": -10.0, "mid": 0.0, "highMid": 0.0, "treble": 5.0}
        }
        """.utf8)
        let extreme = try JSONDecoder().decode(AudioMatchAdjustment.self, from: extremeJSON)
        #expect(!extreme.isRendererCompatible)

        var hotBase = AudioEdits()
        hotBase.normalizeLoudness = true
        hotBase.bassDB = 8.0
        hotBase.setEQGain(10.0, for: .bass, channel: .left)
        hotBase.setEQGain(5.0, for: .bass, channel: .right)
        hotBase.lowMidDB = -6.0

        let clampedHigh = AudioMatch.apply(extreme, to: hotBase)
        #expect(clampedHigh.isValid)
        #expect(!clampedHigh.normalizeLoudness)
        #expect(clampedHigh.gainDB == AudioEdits.gainRange.upperBound)
        #expect(clampedHigh.highPassHz == AudioEdits.highPassRangeHz.upperBound)
        #expect(clampedHigh.noiseReduction == AudioEdits.noiseRange.upperBound)
        #expect(clampedHigh.eqGain(for: .bass, channel: .both) == AudioEdits.eqRange.upperBound)
        #expect(clampedHigh.eqGain(for: .bass, channel: .left) == AudioEdits.eqRange.upperBound)
        #expect(clampedHigh.eqGain(for: .bass, channel: .right) == AudioEdits.eqRange.upperBound)
        #expect(clampedHigh.leftEQ == nil)  // collapsed because left == both at clamp ceiling
        #expect(clampedHigh.rightEQ == nil) // collapsed because right == both at clamp ceiling
        #expect(clampedHigh.eqGain(for: .lowMid, channel: .both) == AudioEdits.eqRange.lowerBound)

        let lowExtreme = AudioMatchAdjustment(clipClass: .ambience, gainDB: -40.0, highPassHz: 5.0, noiseReduction: -0.5)
        let clampedLow = AudioMatch.apply(lowExtreme, to: AudioEdits())
        #expect(clampedLow.isValid)
        #expect(clampedLow.gainDB == AudioEdits.gainRange.lowerBound)
        #expect(clampedLow.highPassHz == AudioEdits.highPassRangeHz.lowerBound)
        #expect(clampedLow.noiseReduction == AudioEdits.noiseRange.lowerBound)

        // Replay invariance: persisted AudioEdits and AudioEdits.Change replay exact resolved values with no rebasing.
        let rumbly = AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .speech,
            integratedLUFS: -24,
            speechLUFS: -24,
            noiseFloorLUFS: -56,
            speechFraction: 0.55,
            rumbleRatio: 0.60,
            bandLevelsDB: AudioMatchBandValues(bass: -18, lowMid: -20, mid: -22, highMid: -25, treble: -28),
            truePeakDBTP: -10
        )
        let reference = AudioMatchProfile(
            sampleRate: 48_000,
            channelCount: 2,
            frameCount: 48_000,
            clipClass: .speech,
            integratedLUFS: -16,
            speechLUFS: -16,
            noiseFloorLUFS: -56,
            speechFraction: 0.65,
            rumbleRatio: 0.05,
            bandLevelsDB: AudioMatchBandValues(bass: -16, lowMid: -16, mid: -16, highMid: -16, treble: -16),
            truePeakDBTP: -4
        )
        let solved = AudioMatch.solve([rumbly, reference], options: .init(mode: .tone))
        var before = AudioEdits()
        before.normalizeLoudness = true
        before.loudnessTarget = .social
        let resolved = AudioMatch.apply(solved[0], to: before)
        #expect(resolved.isValid)
        #expect(!resolved.normalizeLoudness)
        #expect(resolved.highPassHz == AudioMatch.defaultHighPassHz)

        let roundTrippedEdits = try JSONDecoder().decode(AudioEdits.self, from: JSONEncoder().encode(resolved))
        #expect(roundTrippedEdits == resolved)

        let recordedChange = try #require(AudioEdits.Change(before: before, after: resolved))
        let decodedChange = try JSONDecoder().decode(AudioEdits.Change.self, from: JSONEncoder().encode(recordedChange))
        var replayed = before
        decodedChange.apply(to: &replayed)
        #expect(replayed == resolved)
    }

    // MARK: - 6. Shared pre-encoder PCM parity (Preview AudioPlayerTap vs Export AudioExportRenderer)

    @Test func previewTapAndExportRendererMatchSampleForSampleAtPreEncoderPCMBoundary() throws {
        let rate = 48_000.0
        let frames = 6_000
        var rng = DeterministicRNG(seed: 0x22_2026)
        var left = [Float](repeating: 0, count: frames)
        var right = [Float](repeating: 0, count: frames)
        for frame in 0..<frames {
            let t = Double(frame) / rate
            let rumbleL = 0.14 * sin(2.0 * .pi * 40.0 * t)
            let rumbleR = 0.10 * sin(2.0 * .pi * 45.0 * t + 0.5)
            let toneL = 0.08 * sin(2.0 * .pi * 997.0 * t)
            let toneR = 0.06 * sin(2.0 * .pi * 1_480.0 * t)
            left[frame] = Float(rumbleL + toneL + 0.02 * rng.nextUniform())
            right[frame] = Float(rumbleR + toneR + 0.02 * rng.nextUniform())
        }

        func expectPreviewExportParity(for edits: AudioEdits, label: String) throws {
            let exported = try Self.runExportPreEncoderPCM(left: left, right: right, edits: edits)
            let preview = Self.runPreviewTapPCM(left: left, right: right, edits: edits)
            #expect(preview.issue == nil, "\(label): unexpected tap issue \(String(describing: preview.issue))")
            #expect(preview.missingFrames == 0, "\(label): preview missed \(preview.missingFrames) frames")

            var worst: Float = 0
            var missing = 0
            for frame in 0..<frames {
                guard let sample = preview.played[frame] else { missing += 1; continue }
                worst = max(worst, abs(sample.left - exported.left[frame]), abs(sample.right - exported.right[frame]))
            }
            #expect(missing == 0 && worst < 1e-6, "\(label): missing=\(missing), worst=\(worst)")
        }

        // Subcase A: high-pass-only edit exercises non-neutral routing and high-pass parity between preview and export.
        var hpOnly = AudioEdits()
        hpOnly.highPassHz = 80
        #expect(hpOnly.isValid && !hpOnly.isNeutral)
        try expectPreviewExportParity(for: hpOnly, label: "high-pass-only")

        // Verify the shared chain actually attenuated low-frequency energy compared to a neutral export.
        let neutralExport = try Self.runExportPreEncoderPCM(left: left, right: right, edits: AudioEdits())
        let hpExport = try Self.runExportPreEncoderPCM(left: left, right: right, edits: hpOnly)
        let neutralRMS = sqrt(neutralExport.left.dropFirst(1_200).reduce(0.0) { $0 + Double($1 * $1) } / Double(frames - 1_200))
        let hpRMS = sqrt(hpExport.left.dropFirst(1_200).reduce(0.0) { $0 + Double($1 * $1) } / Double(frames - 1_200))
        #expect(hpRMS < neutralRMS * 0.75)

        // Subcase B: full end-to-end AudioMatchProfile.measure -> AudioMatch.solve(.tone) -> AudioMatch.apply.
        let profileFrames = Int(1.5 * rate)
        var clip0 = [Float](repeating: 0, count: profileFrames)
        var clip1 = [Float](repeating: 0, count: profileFrames)
        for frame in 0..<profileFrames {
            let t = Double(frame) / rate
            let syllable = 0.05 + 0.95 * 0.5 * (1.0 - cos(2.0 * .pi * 4.0 * t))
            let voice0 = syllable * (0.06 * sin(2.0 * .pi * 800.0 * t) + 0.03 * sin(2.0 * .pi * 1_500.0 * t))
            let rumble0 = 0.07 * sin(2.0 * .pi * 45.0 * t)
            clip0[frame] = Float(voice0 + rumble0)

            let voice1 = syllable * (
                0.15 * sin(2.0 * .pi * 1_250.0 * t)
                    + 0.15 * sin(2.0 * .pi * 2_800.0 * t)
                    + 0.12 * sin(2.0 * .pi * 4_500.0 * t)
            )
            clip1[frame] = Float(voice1)
        }

        let profile0 = AudioMatchProfile.measure(interleaved: clip0, sampleRate: rate, channels: 1)
        let profile1 = AudioMatchProfile.measure(interleaved: clip1, sampleRate: rate, channels: 1)
        #expect(profile0.clipClass == .speech)
        #expect(profile1.clipClass == .speech)
        #expect(profile0.rumbleRatio >= AudioMatch.defaultRumbleRatioThreshold)

        let adjustments = AudioMatch.solve([profile0, profile1], options: .init(mode: .tone))
        #expect(adjustments.count == 2)
        #expect(adjustments[0].isRendererCompatible)
        #expect(adjustments[0].highPassHz == AudioMatch.defaultHighPassHz)
        #expect(adjustments[0].gainDB > 0)
        #expect(!adjustments[0].eqDeltasDB.isNeutral)

        var preExisting = AudioEdits()
        preExisting.normalizeLoudness = true
        preExisting.loudnessTarget = .podcast
        let matchedEdits = AudioMatch.apply(adjustments[0], to: preExisting)
        #expect(matchedEdits.isValid)
        #expect(!matchedEdits.normalizeLoudness)
        #expect(matchedEdits.loudnessTarget == .podcast)
        #expect(matchedEdits.highPassHz == AudioMatch.defaultHighPassHz)
        #expect(matchedEdits.gainDB > 0)

        try expectPreviewExportParity(for: matchedEdits, label: "end-to-end-matched")
    }
}
