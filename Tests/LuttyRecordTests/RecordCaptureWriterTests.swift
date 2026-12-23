import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
import VideoToolbox
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RecordCaptureWriterTests {
    private typealias Kit = CaptureTestKit

    private func startWriter(
        in directory: URL,
        origin milliseconds: Int64,
        camera: RecordCaptureVideoConfig? = nil,
        screen: RecordCaptureVideoConfig? = nil,
        microphone: RecordCaptureAudioConfig? = nil
    ) throws -> RecordCaptureWriter {
        try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
            sessionDirectory: directory,
            name: "Talk",
            clockKind: .syntheticMonotonic,
            originTime: Kit.ms(milliseconds),
            camera: camera,
            screen: screen,
            microphone: microphone
        ))
    }

    private func frame(
        at time: CMTime, shade: Int = 120, duration: CMTime? = CMTime(value: 1, timescale: 30)
    ) throws -> RecordCaptureVideoSample {
        RecordCaptureVideoSample(
            pixelBuffer: try Kit.makePixelBuffer(rgb: (UInt8(min(shade, 255)), 80, 180)),
            presentationTime: time,
            duration: duration
        )
    }

    /// 100 ms of tone.
    private func sound(at time: CMTime, buffer index: Int = 0) throws -> RecordCaptureAudioSample {
        RecordCaptureAudioSample(
            buffer: try Kit.makeToneBuffer(channels: 1, frameCount: 4800, startSampleIndex: index * 4800),
            presentationTime: time
        )
    }

    private func thirtieths(_ frame: Int) -> CMTime { CMTime(value: Int64(frame), timescale: 30) }

    @Test func normalSampleFeedWritesSyncedMediaAndManifestCheckpoints() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let writer = try startWriter(
            in: scratch.appendingPathComponent("Talk 2026-12-05"), origin: 100_000,
            camera: Kit.cameraConfig(), screen: Kit.screenConfig(), microphone: Kit.microphoneConfig
        )
        let takeDir = writer.takeDirectory
        #expect(writer.takeNumber == 1)
        #expect(takeDir.lastPathComponent == "Take 1")

        // The take is on disk before any media is, so a crash at the very start still leaves something to find.
        let initial = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(initial.status == .inProgress)
        #expect(initial.clock.originNanoseconds == 100_000_000_000)
        #expect(initial.clock.endNanoseconds == nil)
        #expect(initial.streams.all.count == 3)
        #expect(initial.streams.all.allSatisfy { $0.status == .pending && $0.writerOutcome == .absent && $0.fileName == nil })
        #expect(try FileManager.default.contentsOfDirectory(atPath: takeDir.path).allSatisfy {
            !$0.hasSuffix(".mov") && !$0.hasSuffix(".wav")
        })

        // Each stream is saved as started when its own first sample arrives.
        try await writer.appendAudio(sound(at: Kit.ms(100_050)))
        let voiceStarted = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(voiceStarted.streams.microphone?.status == .recording)
        #expect(voiceStarted.streams.microphone?.writerOutcome == .unfinalized)
        #expect(voiceStarted.streams.microphone?.fileName == "voice.wav")
        #expect(voiceStarted.streams.microphone?.timing.startOffsetNanoseconds == 50_000_000)
        #expect(voiceStarted.streams.camera?.status == .pending)
        #expect(voiceStarted.streams.screen?.status == .pending)

        // The camera runs at 30 fps. The screen sends a frame only when something changes.
        let screenOffsets: [Int64] = [0, 50, 230, 260, 410]
        try await writer.appendVideo(frame(at: Kit.ms(100_120)), to: .camera)
        try await writer.appendVideo(frame(at: Kit.ms(100_250), duration: nil), to: .screen)
        let allStarted = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(allStarted.status == .inProgress)
        #expect(allStarted.streams.camera?.status == .recording)
        #expect(allStarted.streams.camera?.timing.startOffsetNanoseconds == 120_000_000)
        #expect(allStarted.streams.screen?.status == .recording)
        #expect(allStarted.streams.screen?.timing.startOffsetNanoseconds == 250_000_000)
        for index in 1..<10 {
            try await writer.appendVideo(frame(at: Kit.ms(100_120) + thirtieths(index), shade: 60 + index * 18), to: .camera)
        }
        for offset in screenOffsets.dropFirst() {
            try await writer.appendVideo(frame(at: Kit.ms(100_250 + offset), duration: nil), to: .screen)
        }
        try await writer.appendAudio(sound(at: Kit.ms(100_150), buffer: 1))
        try await writer.appendAudio(sound(at: Kit.ms(100_250), buffer: 2))

        let finished = try await writer.finish(at: Kit.ms(100_710))
        #expect(try RecordSession.load(fromTakeDirectory: takeDir) == finished)
        #expect(finished.status == .completed)
        #expect(finished.interruption == nil)
        #expect(finished.clock.endNanoseconds == 100_710_000_000)
        #expect(finished.streams.all.allSatisfy { $0.status == .completed && $0.writerOutcome == .finalized })
        let camera = try #require(finished.streams.camera)
        #expect(camera.isFragmented)
        #expect(camera.timing.startOffsetNanoseconds == 120_000_000)
        #expect(abs(try #require(camera.timing.durationNanoseconds) - 333_333_333) <= 5_000_000)
        let screen = try #require(finished.streams.screen)
        #expect(screen.isFragmented)
        #expect(screen.timing.isVariableFrameRate)
        #expect(screen.timing.startOffsetNanoseconds == 250_000_000)
        #expect(abs(try #require(screen.timing.durationNanoseconds) - 460_000_000) <= 5_000_000)
        let voice = try #require(finished.streams.microphone)
        #expect(voice.container == .wav)
        #expect(voice.timing.startOffsetNanoseconds == 50_000_000)
        #expect(voice.timing.durationNanoseconds == 300_000_000)

        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        for kind in [RecordStreamKind.camera, .screen, .microphone] {
            #expect(verified[kind]?.isVerifiedPlayable == true, "\(kind)")
        }

        // Read the files back: every frame is there, at the time it was captured.
        let cameraURL = takeDir.appendingPathComponent("camera.mov")
        let screenURL = takeDir.appendingPathComponent("screen.mov")
        let cameraMovie = try await Kit.decodeMovie(at: cameraURL)
        #expect(cameraMovie.videoFrameCount == 10)
        #expect(abs(try #require(cameraMovie.videoPresentationSeconds.first)) <= 0.001)
        #expect(abs(cameraMovie.assetDurationSeconds - 10.0 / 30.0) <= 0.01)
        let screenMovie = try await Kit.decodeMovie(at: screenURL)
        #expect(screenMovie.videoFrameCount == screenOffsets.count)
        for (seconds, expected) in zip(screenMovie.videoPresentationSeconds, screenOffsets) {
            #expect(abs(seconds - Double(expected) / 1000) <= 0.002)
        }
        #expect(abs(screenMovie.assetDurationSeconds - 0.460) <= 0.01)
        for (url, movie) in [(cameraURL, cameraMovie), (screenURL, screenMovie)] {
            #expect(movie.videoWidth == Kit.frameWidth && movie.videoHeight == Kit.frameHeight)
            // Saved in fragments, so what is already on disk can be played after a crash.
            #expect(try Data(contentsOf: url).range(of: Data("moof".utf8)) != nil)
        }
        let voiceURL = takeDir.appendingPathComponent("voice.wav")
        let format = try AVAudioFile(forReading: voiceURL).fileFormat
        #expect(format.sampleRate == 48_000 && format.channelCount == 1)
        let samples = try Kit.readSamples(from: voiceURL)
        #expect(samples.count == 14_400)
        let peak = try #require(samples.map(abs).max())
        #expect(peak > 0.2 && peak <= 0.26)
    }

    @Test func unfinishedTakeRecoveryIndependentlyVerifiesSurvivingMediaAndRejectsCorruptFiles() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let cameraWithVoice = Kit.cameraConfig(embeddedAudio: Kit.embeddedVoiceConfig)
        let screenWithSound = Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig)
        func start() throws -> RecordCaptureWriter {
            try startWriter(
                in: scratch, origin: 20_000,
                camera: cameraWithVoice, screen: screenWithSound, microphone: Kit.microphoneConfig
            )
        }

        // A finished take, to get real movies from. Nothing played on the computer, so screen.mov has no sound in it.
        let seed = try start()
        for index in 0..<8 {
            try await seed.appendVideo(frame(at: Kit.ms(20_000) + thirtieths(index), shade: 40 + index * 20), to: .camera)
            try await seed.appendVideo(frame(at: Kit.ms(20_000) + thirtieths(index), shade: 40 + index * 20), to: .screen)
        }
        try await seed.appendEmbeddedAudio(sound(at: Kit.ms(20_000)), to: .camera)
        try await seed.appendAudio(sound(at: Kit.ms(20_000)))
        _ = try await seed.finish(at: Kit.ms(20_350))
        let takeDir = seed.takeDirectory
        let cameraMovie = try Data(contentsOf: takeDir.appendingPathComponent("camera.mov"))
        let silentMovie = try Data(contentsOf: takeDir.appendingPathComponent("screen.mov"))
        let intact = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        for kind in [RecordStreamKind.camera, .screen, .microphone] {
            #expect(intact[kind]?.isVerifiedPlayable == true, "\(kind)")
        }

        // Then its files go wrong while the manifest still says they are fine.
        try silentMovie.write(to: takeDir.appendingPathComponent("camera.mov"))
        try FileManager.default.removeItem(at: takeDir.appendingPathComponent("screen.mov"))
        try Data().write(to: takeDir.appendingPathComponent("voice.wav"))
        let damaged = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        if case let .unplayable(detail) = damaged[.camera]?.codecPlayability {
            #expect(detail.contains("embedded audio"))
        } else {
            Issue.record("A camera movie that lost its voice must be unplayable")
        }
        #expect(damaged[.screen]?.isVerifiedPlayable == false)
        #expect(damaged[.microphone]?.isVerifiedPlayable == false)

        // Only looking at the disk never claims a file plays, and only a file with something in it is worth trying.
        let onDisk = try RecordSession.inspect(takeDirectory: takeDir)
        #expect(onDisk[.camera]?.hasReadableRegularFile == true)
        #expect(onDisk[.screen]?.fileObservation == .missing)
        #expect(onDisk[.microphone]?.fileObservation
            == .regularReadable(RecordObservedRegularFile(fileName: "voice.wav", byteCount: 0)))
        for kind in [RecordStreamKind.camera, .screen, .microphone] {
            #expect(onDisk[kind]?.stream.writerOutcome == .finalized)
            #expect(onDisk[kind]?.codecPlayability == .unverified)
            #expect(onDisk[kind]?.isVerifiedPlayable == false)
        }
        let owner = try RecordTakeOwner.openExisting(at: takeDir)
        var tried: [RecordStreamKind] = []
        let trusting = try owner.inspect { stream, _ in
            tried.append(stream.kind)
            return .playable
        }
        owner.close()
        #expect(tried == [.camera])
        #expect(trusting[.camera]?.isVerifiedPlayable == true)
        #expect(trusting[.screen]?.isVerifiedPlayable == false)
        #expect(trusting[.microphone]?.isVerifiedPlayable == false)

        /// A take that stopped part-way, with these movies left on disk. The microphone never sent anything.
        func crashedTake(camera: Data, screen: Data) async throws -> URL {
            let writer = try start()
            try await writer.appendVideo(frame(at: Kit.ms(20_080)), to: .camera)
            try await writer.appendVideo(frame(at: Kit.ms(20_150), duration: nil), to: .screen)
            await writer.abandon()
            try camera.write(to: writer.takeDirectory.appendingPathComponent("camera.mov"))
            try screen.write(to: writer.takeDirectory.appendingPathComponent("screen.mov"))
            return writer.takeDirectory
        }
        let garbage = Data("not a movie".utf8)

        // What can be played is kept, and what can't is said to have failed.
        let halfDir = try await crashedTake(camera: cameraMovie, screen: garbage)
        let half = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: halfDir, reason: .processTerminated, detail: "Simulated crash"
        )
        #expect(try RecordSession.load(fromTakeDirectory: halfDir) == half.session)
        #expect(half.session.status == .partiallyRecovered)
        #expect(half.session.clock.endNanoseconds == nil)
        #expect(half.session.interruption?.reason == .processTerminated)
        #expect(half[.camera]?.stream.status == .partiallyRecovered)
        #expect(half[.camera]?.stream.writerOutcome == .unfinalized)
        #expect(half[.camera]?.stream.fileName == "camera.mov")
        #expect(half[.camera]?.stream.timing.startOffsetNanoseconds == 80_000_000)
        #expect((half[.camera]?.stream.timing.durationNanoseconds ?? 0) > 0)
        #expect(half[.camera]?.isVerifiedPlayable == true)
        #expect(half[.screen]?.stream.status == .failed)
        if case .unplayable = half[.screen]?.codecPlayability {} else {
            Issue.record("Expected a screen.mov full of garbage to be unplayable")
        }
        #expect(half[.microphone]?.stream.status == .missingFirstSample)
        #expect(half[.microphone]?.stream.writerOutcome == .absent)
        #expect(half[.microphone]?.stream.fileName == nil)

        // A take is only recovered once.
        let again = await #expect(throws: RecordCaptureWriterError.self) {
            _ = try await RecordCaptureWriter.recoverUnfinishedTake(at: halfDir)
        }
        if case .recoveryRejected = again {} else {
            Issue.record("Expected recoveryRejected, got \(String(describing: again))")
        }

        // A screen recording with nothing to hear is kept, even though sound was asked for.
        let silent = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: crashedTake(camera: garbage, screen: silentMovie), reason: .processTerminated
        )
        #expect(silent.session.status == .partiallyRecovered)
        #expect(silent[.screen]?.stream.status == .partiallyRecovered)
        #expect(silent[.screen]?.isVerifiedPlayable == true)

        // With nothing left to play, the take says it failed.
        let lost = try await RecordCaptureWriter.recoverUnfinishedTake(at: crashedTake(camera: garbage, screen: garbage))
        #expect(lost.session.status == .failed)
        #expect(lost[.camera]?.stream.status == .failed)
        #expect(lost[.screen]?.stream.status == .failed)
        #expect(lost[.microphone]?.stream.status == .missingFirstSample)
    }

    @Test func serializationValidationAndHangGuardsEnforceContracts() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("Guards")

        // With nothing to record, no folder is made.
        let empty = #expect(throws: RecordCaptureWriterError.self) {
            _ = try startWriter(in: sessionDir, origin: 10_000)
        }
        if case .invalidConfiguration = empty {} else {
            Issue.record("Expected invalidConfiguration, got \(String(describing: empty))")
        }
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))

        // Nothing else can open the take while it is being recorded.
        let writer = try startWriter(
            in: sessionDir, origin: 10_000,
            camera: Kit.cameraConfig(embeddedAudio: Kit.embeddedVoiceConfig), screen: Kit.screenConfig(),
            microphone: Kit.microphoneConfig
        )
        let owned = #expect(throws: RecordSessionError.self) {
            _ = try RecordTakeOwner.openExisting(at: writer.takeDirectory)
        }
        if case .takeAlreadyOwned = owned {} else {
            Issue.record("Expected takeAlreadyOwned, got \(String(describing: owned))")
        }

        // A repeated time is refused without harming the stream.
        try await writer.appendVideo(frame(at: Kit.ms(10_100)), to: .camera)
        try await writer.appendVideo(frame(at: Kit.ms(10_100)), to: .screen)
        let repeated = await #expect(throws: RecordCaptureWriterError.self) {
            try await writer.appendVideo(frame(at: Kit.ms(10_100)), to: .camera)
        }
        if case .invalidSample(stream: .camera, detail: _) = repeated {} else {
            Issue.record("Expected invalidSample, got \(String(describing: repeated))")
        }
        try await writer.appendVideo(frame(at: Kit.ms(10_150)), to: .camera)

        // So is sound that would leave the file more than half a second out of step.
        try await writer.appendAudio(sound(at: Kit.ms(10_100)))
        let farAhead = await #expect(throws: RecordCaptureWriterError.self) {
            try await writer.appendAudio(sound(at: Kit.ms(11_000), buffer: 1))
        }
        if case .invalidSample(stream: .microphone, detail: _) = farAhead {} else {
            Issue.record("Expected invalidSample, got \(String(describing: farAhead))")
        }

        // Once a source is lost, nothing more is taken from it. The rest of the take goes on.
        try await writer.appendEmbeddedAudio(sound(at: Kit.ms(10_100)), to: .camera)
        try await writer.interruptEmbeddedAudio(
            on: .camera, reason: .deviceDisconnected, at: Kit.ms(10_160), detail: "Unplugged"
        )
        await #expect(throws: RecordCaptureWriterError.streamNotAcceptingSamples(stream: .camera, status: .interrupted)) {
            try await writer.appendEmbeddedAudio(sound(at: Kit.ms(10_200), buffer: 1), to: .camera)
        }
        try await writer.interruptStream(.screen, reason: .targetClosed, at: Kit.ms(10_160), detail: "Closed")
        await #expect(throws: RecordCaptureWriterError.streamNotAcceptingSamples(stream: .screen, status: .interrupted)) {
            try await writer.appendVideo(frame(at: Kit.ms(10_200)), to: .screen)
        }
        try await writer.appendVideo(frame(at: Kit.ms(10_200)), to: .camera)

        // A stop before the last frame is refused, and the take can still be finished.
        let early = await #expect(throws: RecordCaptureWriterError.self) {
            _ = try await writer.finish(at: Kit.ms(10_120))
        }
        if case .invalidStopTime = early {} else {
            Issue.record("Expected invalidStopTime, got \(String(describing: early))")
        }
        let finished = try await writer.finish(at: Kit.ms(10_300))
        #expect(finished.status == .interrupted)
        #expect(finished.streams.camera?.status == .completed)
        #expect(finished.streams.camera?.embeddedAudioInterruption?.offsetNanoseconds == 160_000_000)
        #expect(finished.streams.screen?.status == .interrupted)
        #expect(finished.streams.microphone?.status == .completed)
        #expect(Kit.isUnlocked(writer.takeDirectory))

        // Finishing gives up if the system never answers.
        await #expect(throws: RecordCaptureWriterError.writerTimedOut(operation: "stalledFinish", stream: .camera)) {
            try await RecordCaptureWriter.awaitCallbackWithTimeout(
                .milliseconds(50), operationName: "stalledFinish", stream: .camera
            ) { _ in }
        }
    }

    @Test func videoReadinessWaiterThrowsTimeoutBeforeCleanupAndHonorsCancellationAndRecheck() async throws {
        // A wait that never ends times out, rather than looking like it became ready. It is repeated because the
        // timeout and the clean-up race each other.
        for _ in 0..<5 {
            let waiter = RecordCaptureWriter.VideoReadinessWaiter()
            await #expect(throws: RecordCaptureWriterError.writerTimedOut(
                operation: "waitForReadyForMoreMediaData", stream: .camera
            )) {
                try await waiter.waitUntilReady(stream: .camera, timeout: .milliseconds(20)) { false }
            }
            #expect(!waiter.hasPendingCallback)
            waiter.notifyReady()
        }

        // It can be ready already, become ready between asking and waiting, or become ready later.
        let ready = RecordCaptureWriter.VideoReadinessWaiter()
        try await ready.waitUntilReady(stream: .screen, timeout: .seconds(30)) { true }
        #expect(!ready.hasPendingCallback)

        let racing = RecordCaptureWriter.VideoReadinessWaiter()
        let wasListening = Kit.ThreadSafeRecorder<Bool>()
        try await racing.waitUntilReady(stream: .camera, timeout: .seconds(30)) {
            wasListening.append(racing.hasPendingCallback)
            racing.notifyReady()
            return false
        }
        #expect(wasListening.values == [true])
        #expect(!racing.hasPendingCallback)

        let later = RecordCaptureWriter.VideoReadinessWaiter()
        try await later.waitUntilReady(stream: .screen, timeout: .seconds(30)) {
            Task.detached { later.notifyReady() }
            return false
        }
        #expect(!later.hasPendingCallback)

        // Cancelling ends the wait, whether it has begun or not.
        let cancelled = RecordCaptureWriter.VideoReadinessWaiter()
        let (listening, listeningContinuation) = AsyncStream<Void>.makeStream()
        let waiting = Task {
            try await cancelled.waitUntilReady(stream: .camera, timeout: .seconds(30)) {
                listeningContinuation.finish()
                return false
            }
        }
        for await _ in listening {}
        #expect(cancelled.hasPendingCallback)
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(!cancelled.hasPendingCallback)
        cancelled.notifyReady()

        let unstarted = RecordCaptureWriter.VideoReadinessWaiter()
        let (gate, gateContinuation) = AsyncStream<Void>.makeStream()
        let asked = Kit.ThreadSafeRecorder<Bool>()
        let cancelledFirst = Task {
            for await _ in gate {}
            try await unstarted.waitUntilReady(stream: .camera, timeout: .seconds(30)) {
                asked.append(true)
                return true
            }
        }
        cancelledFirst.cancel()
        gateContinuation.finish()
        await #expect(throws: CancellationError.self) { try await cancelledFirst.value }
        #expect(asked.values.isEmpty)
        #expect(!unstarted.hasPendingCallback)
    }

    @Test func perStreamConcurrencyAndDropWhenNotReadyBackpressure() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let writer = try startWriter(
            in: scratch, origin: 10_000,
            camera: RecordCaptureVideoConfig(
                width: Kit.frameWidth, height: Kit.frameHeight, nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10), backpressurePolicy: .dropWhenNotReady
            ),
            screen: Kit.screenConfig(),
            microphone: Kit.microphoneConfig
        )
        try await writer.appendVideo(frame(at: Kit.ms(10_050)), to: .camera)
        try await writer.appendVideo(frame(at: Kit.ms(10_050)), to: .screen)
        try await writer.appendAudio(sound(at: Kit.ms(10_050)))

        // While one screen frame is stuck, the camera, the microphone and the cues are still written.
        let (stuck, stuckContinuation) = AsyncStream<Void>.makeStream()
        let release = Kit.UncooperativeGate()
        defer { release.releaseAll() }
        writer.setVideoAppendHookForTesting { kind in
            guard kind == .screen else { return }
            stuckContinuation.finish()
            await release.waitIgnoringCancellation()
        }
        let stuckFrame = try frame(at: Kit.ms(10_150))
        let screenAppend = Task { try await writer.appendVideo(stuckFrame, to: .screen) }
        for await _ in stuck {}
        let cameraFrame = try frame(at: Kit.ms(10_100))
        let voice = try sound(at: Kit.ms(10_150), buffer: 1)
        try await RecordCaptureWriter.withOperationTimeout(.seconds(10), operationName: "otherStreams") {
            try await writer.appendVideo(cameraFrame, to: .camera)
            try await writer.appendAudio(voice)
            try await writer.appendCue(RecordCue(kind: .mark, clockNanoseconds: 10_150_000_000))
        }
        release.releaseAll()
        try await screenAppend.value
        writer.setVideoAppendHookForTesting(nil)

        // A camera that can't keep up drops frames, and the take says how many.
        writer.setVideoReadinessOverrideForTesting { $0 != .camera }
        for index in 0..<3 {
            try await writer.appendVideo(frame(at: Kit.ms(10_200 + Int64(index * 33))), to: .camera)
        }
        #expect(writer.droppedVideoFrameCount(for: .camera) == 3)
        writer.setVideoReadinessOverrideForTesting(nil)
        try await writer.appendVideo(frame(at: Kit.ms(10_350)), to: .camera)
        let finished = try await writer.finish(at: Kit.ms(10_400))
        #expect(finished.status == .completed)
        #expect(finished.streams.camera?.timing.droppedVideoFrameCount == 3)
        #expect(finished.streams.screen?.timing.droppedVideoFrameCount == nil)

        // Abandoning a take ends a frame that is waiting for the encoder. Readiness is asked for once before the
        // wait and once in it.
        let abandoned = try startWriter(in: scratch, origin: 10_000, camera: Kit.cameraConfig())
        try await abandoned.appendVideo(frame(at: Kit.ms(10_000)), to: .camera)
        let asked = Kit.ThreadSafeRecorder<Bool>()
        abandoned.setVideoReadinessOverrideForTesting { _ in
            asked.append(true)
            return false
        }
        let waitingFrame = try frame(at: Kit.ms(10_040))
        let blocked = Task { try await abandoned.appendVideo(waitingFrame, to: .camera) }
        #expect(await Kit.waitUntil { asked.values.count >= 2 })
        await abandoned.abandon()
        await #expect(throws: RecordCaptureWriterError.takeAlreadyClosed) { try await blocked.value }
    }

    @Test func deviceNative420vMOVWritesExplicitNCLCExtensionsAndMetadata() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        func makeYCbCrBuffer(_ format: OSType, primaries: CFString, transfer: CFString, matrix: CFString) throws -> CVPixelBuffer {
            var created: CVPixelBuffer?
            try #require(CVPixelBufferCreate(
                kCFAllocatorDefault, Kit.frameWidth, Kit.frameHeight, format, nil, &created
            ) == kCVReturnSuccess)
            let buffer = try #require(created)
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            for plane in 0..<2 {
                memset(
                    try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane)), 128,
                    CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane)
                )
            }
            CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
            CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, matrix, .shouldPropagate)
            return buffer
        }

        // The camera's colour is written into the movie and the manifest, so every player shows it the same way.
        let writer = try startWriter(in: scratch, origin: 5_000, camera: Kit.cameraConfig())
        for index in 0..<4 {
            try await writer.appendVideo(
                RecordCaptureVideoSample(
                    pixelBuffer: try makeYCbCrBuffer(
                        kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                        primaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
                        transfer: kCVImageBufferTransferFunction_ITU_R_709_2,
                        matrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2
                    ),
                    presentationTime: Kit.ms(5_000) + thirtieths(index),
                    duration: thirtieths(1)
                ),
                to: .camera
            )
        }
        let finished = try await writer.finish(at: Kit.ms(5_200))
        let saved = try #require(finished.streams.camera?.video)
        #expect(saved.colorPrimaries == AVVideoColorPrimaries_ITU_R_709_2)
        #expect(saved.transferFunction == AVVideoTransferFunction_ITU_R_709_2)
        #expect(saved.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_709_2)
        #expect(saved.bitDepth == 8)
        let asset = AVURLAsset(url: writer.takeDirectory.appendingPathComponent("camera.mov"))
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let description = try #require(try await track.load(.formatDescriptions).first)
        for (key, expected) in [
            (kCMFormatDescriptionExtension_ColorPrimaries, kCVImageBufferColorPrimaries_ITU_R_709_2),
            (kCMFormatDescriptionExtension_TransferFunction, kCVImageBufferTransferFunction_ITU_R_709_2),
            (kCMFormatDescriptionExtension_YCbCrMatrix, kCVImageBufferYCbCrMatrix_ITU_R_709_2),
        ] {
            #expect(CMFormatDescriptionGetExtension(description, extensionKey: key) as? String == expected as String)
        }

        // The encoder settings for the other formats.
        func settings(
            _ codec: RecordVideoCodec, _ colorSpace: RecordColorSpace, bitRate: Int, source: CVPixelBuffer? = nil
        ) throws -> (all: [String: Any], compression: [String: Any]?, color: RecordCaptureWriter.ResolvedVideoColorProperties) {
            let result = RecordCaptureWriter.resolvedVideoSettingsAndColorProperties(
                for: RecordCaptureVideoConfig(
                    width: 1920, height: 1080, codec: codec, nominalFrameRate: 30, colorSpace: colorSpace,
                    averageBitRate: bitRate
                ),
                writer: try AVAssetWriter(outputURL: scratch.appendingPathComponent("\(UUID()).mov"), fileType: .mov),
                sourcePixelBuffer: source
            )
            return (
                result.settings, result.settings[AVVideoCompressionPropertiesKey] as? [String: Any], result.colorProperties
            )
        }

        // A camera that doesn't say what its colour is gets Rec. 709.
        let h264 = try settings(.h264, .deviceNative, bitRate: 9_331_200)
        #expect(h264.all[AVVideoCodecKey] as? AVVideoCodecType == .h264)
        #expect(h264.compression?[AVVideoAverageBitRateKey] as? Int == 9_331_200)
        #expect(h264.compression?[AVVideoProfileLevelKey] as? String == AVVideoProfileLevelH264HighAutoLevel)
        #expect(h264.compression?[AVVideoMaxKeyFrameIntervalDurationKey] as? Double == 2)
        #expect(h264.all[AVVideoColorPropertiesKey] as? [String: String] == [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ])

        let hevc = try settings(.hevc, .sRGB, bitRate: 12_441_600)
        #expect(hevc.compression?[AVVideoProfileLevelKey] as? String == kVTProfileLevel_HEVC_Main_AutoLevel as String)
        #expect(hevc.compression?[AVVideoAverageBitRateKey] as? Int == 12_441_600)
        #expect(hevc.color.bitDepth == 8)
        if #available(macOS 15.0, *) {
            #expect(hevc.color.transferFunction == AVVideoTransferFunction_IEC_sRGB)
        } else {
            #expect(hevc.color.transferFunction == AVVideoTransferFunction_ITU_R_709_2)
        }

        let hdr = try settings(.hevc, .deviceNative, bitRate: 12_441_600, source: makeYCbCrBuffer(
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            primaries: kCVImageBufferColorPrimaries_ITU_R_2020,
            transfer: kCVImageBufferTransferFunction_ITU_R_2100_HLG,
            matrix: kCVImageBufferYCbCrMatrix_ITU_R_2020
        ))
        #expect(hdr.compression?[AVVideoProfileLevelKey] as? String == kVTProfileLevel_HEVC_Main10_AutoLevel as String)
        #expect(hdr.color.bitDepth == 10)
        #expect(hdr.color.colorPrimaries == AVVideoColorPrimaries_ITU_R_2020)
        #expect(hdr.color.transferFunction == AVVideoTransferFunction_ITU_R_2100_HLG)
        #expect(hdr.color.yCbCrMatrix == AVVideoYCbCrMatrix_ITU_R_2020)

        // ProRes fails if it is given a bit rate.
        let proRes = try settings(.proRes, .deviceNative, bitRate: 50_000_000)
        #expect(proRes.all[AVVideoCodecKey] as? AVVideoCodecType == .proRes422)
        #expect(proRes.compression == nil)
        #expect(proRes.all[AVVideoColorPropertiesKey] != nil)

        // Sound needs a layout for any number of channels, or the encoder refuses it.
        for (channels, tag) in [
            (1, kAudioChannelLayoutTag_Mono),
            (2, kAudioChannelLayoutTag_Stereo),
            (4, kAudioChannelLayoutTag_DiscreteInOrder | 4),
        ] {
            let layout = try #require(RecordAudioBufferExtractor.channelLayoutData(channelCount: channels))
            #expect(layout.withUnsafeBytes { $0.load(as: AudioChannelLayout.self).mChannelLayoutTag } == tag)
            let microphone = AVFoundationCaptureHelpers.microphoneAudioSettings(sampleRate: 48_000, channels: channels)
            #expect(microphone[AVChannelLayoutKey] as? Data == layout)
            let embedded = RecordCaptureWriter.resolvedAudioSettings(
                for: RecordCaptureEmbeddedAudioConfig(content: .systemAudio, channels: channels)
            )
            #expect(embedded[AVChannelLayoutKey] as? Data == layout)
        }
    }

    @Test func earlyAudioDurationCapRetains600SmallBuffersWithoutDroppingOpeningAudio() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        // A camera can take most of a second to wake up. Audio interfaces send tiny buffers, so far more than
        // `maxEarlyBufferSamples` of them arrive before the first frame.
        let writer = try startWriter(in: scratch, origin: 1_000, camera: Kit.cameraConfig(
            embeddedAudio: RecordCaptureEmbeddedAudioConfig(
                content: .microphone, channels: 1, maxEarlyBufferSamples: 128, maxEarlyBufferDurationSeconds: 8
            )
        ))
        for index in 0..<600 {
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(
                    buffer: try Kit.makeToneBuffer(channels: 1, frameCount: 64, startSampleIndex: index * 64),
                    presentationTime: CMTime(value: 48_000 + Int64(index * 64), timescale: 48_000)
                ),
                to: .camera
            )
        }
        for index in 0..<4 {
            try await writer.appendVideo(frame(at: Kit.ms(1_800 + Int64(index * 33))), to: .camera)
        }
        let finished = try await writer.finish(at: Kit.ms(2_000))
        #expect(finished.status == .completed)
        #expect(finished.streams.camera?.timing.firstSampleNanoseconds == 1_000_000_000)
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 0)
        let asset = AVURLAsset(url: writer.takeDirectory.appendingPathComponent("camera.mov"))
        let track = try #require(try await asset.loadTracks(withMediaType: .audio).first)
        #expect(try await track.load(.timeRange).duration.seconds >= 0.78)
    }

    @Test func sigkillWAVHeaderRepairRecoversExactFrameCount() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let writer = try startWriter(in: scratch, origin: 1_000, microphone: Kit.microphoneConfig)
        try await writer.appendAudio(sound(at: Kit.ms(1_020)))
        await writer.abandon()

        // As a killed process leaves it: the sizes in the header are still zero, and the last frame is cut short.
        let voiceURL = writer.takeDirectory.appendingPathComponent("voice.wav")
        var voice = try Data(contentsOf: voiceURL)
        let dataSize = try #require(voice.range(of: Data("data".utf8))).upperBound
        voice.replaceSubrange(4..<8, with: [0, 0, 0, 0])
        voice.replaceSubrange(dataSize..<(dataSize + 4), with: [0, 0, 0, 0])
        voice.append(contentsOf: [0xAB, 0xCD, 0xEF])
        try voice.write(to: voiceURL)

        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(
            at: writer.takeDirectory, reason: .processTerminated
        )
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered[.microphone]?.stream.status == .partiallyRecovered)
        #expect(recovered[.microphone]?.isVerifiedPlayable == true)
        #expect(recovered[.microphone]?.stream.timing.durationNanoseconds == 100_000_000)
        #expect(try Kit.readSamples(from: voiceURL).count == 4_800)
    }
}
