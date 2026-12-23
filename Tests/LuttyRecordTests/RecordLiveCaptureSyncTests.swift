import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

private typealias Kit = CaptureTestKit

// MARK: - Takes kept in memory

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RecordLiveCaptureSyncFastTests {
    /// Camera, microphone, screen and system sound.
    private func everything(
        in directory: URL,
        permissionPolicy: RecordCapturePermissionPolicy = .checkOnly,
        operationTimeout: Duration = .seconds(5)
    ) -> RecordLiveCaptureConfiguration {
        Kit.takeConfiguration(
            in: directory, camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig,
            screen: Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig),
            permissionPolicy: permissionPolicy, operationTimeout: operationTimeout
        )
    }

    /// Nothing may be opened, and no folder made, until every permission is there. Nobody should be asked for the
    /// camera when the take can't start anyway because the screen is refused.
    @Test func twoPassPreSetupPermissionGateRejectsWithoutCreatingBackendsOrTakes() async throws {
        typealias Status = RecordCaptureAuthorizationStatus
        typealias Answers = [RecordStreamKind: (granted: Bool, newStatus: Status)]
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let folder = scratch.appendingPathComponent("Take")

        let refusals: [(
            name: String, camera: Status, microphone: Status, screen: Status, mayAsk: Bool, answers: Answers,
            refused: RecordStreamKind, status: Status, asked: [RecordStreamKind]
        )] = [
            ("screen not decided, may not ask", .authorized, .authorized, .notDetermined, false, [:],
             .screen, .notDetermined, []),
            ("camera not decided, may not ask", .notDetermined, .authorized, .authorized, false, [:],
             .camera, .notDetermined, []),
            ("camera denied", .denied, .authorized, .authorized, false, [:], .camera, .denied, []),
            ("microphone restricted", .authorized, .restricted, .authorized, false, [:], .microphone, .restricted, []),
            ("screen denied, camera not decided", .notDetermined, .authorized, .denied, true,
             [.camera: (true, .authorized)], .screen, .denied, []),
            ("microphone denied, camera not decided", .notDetermined, .denied, .authorized, true,
             [.camera: (true, .authorized)], .microphone, .denied, []),
            ("camera refused when asked", .notDetermined, .authorized, .authorized, true,
             [.camera: (false, .denied)], .camera, .denied, [.camera]),
            ("screen refused when asked", .notDetermined, .authorized, .notDetermined, true,
             [.camera: (true, .authorized), .screen: (false, .notDetermined)],
             .screen, .notDetermined, [.camera, .screen]),
        ]
        for refusal in refusals {
            let authorizer = Kit.StubAuthorizer(
                camera: refusal.camera, microphone: refusal.microphone, screen: refusal.screen,
                requestResults: refusal.answers
            )
            let studio = Kit.Studio(at: 10_000, authorizer: authorizer, inMemory: true)
            await #expect(
                throws: RecordCaptureAdapterError.permissionDenied(stream: refusal.refused, status: refusal.status),
                "\(refusal.name)"
            ) {
                try await studio.start(everything(
                    in: folder, permissionPolicy: refusal.mayAsk ? .requestIfNeeded : .checkOnly
                ))
            }
            #expect(authorizer.requestCalls == refusal.asked, "\(refusal.name)")
            #expect(studio.av.totalMakeCount == 0 && studio.screenFactory.makeCount == 0, "\(refusal.name)")
            #expect(studio.memorySinks.values.isEmpty, "\(refusal.name)")
            #expect(!FileManager.default.fileExists(atPath: folder.path), "\(refusal.name)")
            #expect(await studio.coordinator.currentState() == .idle, "\(refusal.name)")
        }

        // A voice that goes only into camera.mov needs the microphone's permission as well.
        let noVoice = Kit.StubAuthorizer(microphone: .denied)
        let embedded = Kit.Studio(at: 10_000, authorizer: noVoice, inMemory: true)
        await #expect(throws: RecordCaptureAdapterError.permissionDenied(stream: .microphone, status: .denied)) {
            try await embedded.start(Kit.takeConfiguration(
                in: folder, camera: Kit.cameraConfig(embeddedAudio: Kit.embeddedVoiceConfig)
            ))
        }
        #expect(noVoice.statusChecks == [.camera, .microphone])
        #expect(embedded.av.totalMakeCount == 0)

        // So does the meter that runs before a take.
        let meterDevices = Kit.SyntheticAVFactory()
        let meter = RecordAVCaptureController(authorizer: noVoice, backendFactory: meterDevices)
        await #expect(throws: RecordCaptureAdapterError.permissionDenied(stream: .microphone, status: .denied)) {
            try await meter.startMonitoring(configuration: RecordAVMonitorConfiguration(microphone: Kit.microphoneConfig))
        }
        #expect(meterDevices.totalMakeCount == 0)

        // Listing the screens, or opening one, stops before the system can put up its own prompt.
        for status: Status in [.notDetermined, .denied, .restricted] {
            let authorizer = Kit.StubAuthorizer(screen: status)
            let refused = RecordCaptureAdapterError.permissionDenied(stream: .screen, status: status)
            await #expect(throws: refused) {
                _ = try await SystemRecordScreenTargetDiscovery(authorizer: authorizer).discoverTargets()
            }
            let screen = try SystemRecordScreenCaptureBackendFactory(authorizer: authorizer).makeScreenBackend(
                options: RecordScreenCaptureOptions(target: .display(displayID: 1)), config: Kit.screenConfig()
            )
            await #expect(throws: refused) { try await screen.prepare { _ in } }
            #expect(authorizer.requestCalls.isEmpty)
        }

        // Settings that can't work are refused before any permission is looked at.
        func camera(width: Int = 64, rotation: Int? = nil, fragment: CMTime? = nil) -> RecordCaptureVideoConfig {
            RecordCaptureVideoConfig(
                width: width, height: 36, rotationDegrees: rotation,
                fragmentInterval: fragment ?? CMTime(value: 6, timescale: 1)
            )
        }
        let wrongRate = RecordCaptureEmbeddedAudioConfig(content: .microphone, sampleRate: 44_100, channels: 1)
        let copyOfNothing = RecordCaptureEmbeddedAudioConfig(content: .microphone, channels: 1, duplicateOf: .microphone)
        for (name, invalid) in [
            ("no width", Kit.takeConfiguration(in: folder, camera: camera(width: 0))),
            ("no sample rate", Kit.takeConfiguration(
                in: folder, microphone: RecordCaptureAudioConfig(sampleRate: 0, channels: 1)
            )),
            ("blank name", Kit.takeConfiguration(in: folder, name: "   \n", camera: camera())),
            ("control character in the name", Kit.takeConfiguration(in: folder, name: "Bad\u{7}Name", camera: camera())),
            ("rotation", Kit.takeConfiguration(in: folder, camera: camera(rotation: 45))),
            ("no fragment length", Kit.takeConfiguration(in: folder, camera: camera(fragment: .zero))),
            ("two rates for one microphone", Kit.takeConfiguration(
                in: folder, camera: Kit.cameraConfig(embeddedAudio: wrongRate), microphone: Kit.microphoneConfig
            )),
            ("copy of a file that isn't recorded", Kit.takeConfiguration(
                in: folder, camera: Kit.cameraConfig(embeddedAudio: copyOfNothing)
            )),
        ] {
            let authorizer = Kit.StubAuthorizer(camera: .denied, microphone: .denied, screen: .denied)
            let studio = Kit.Studio(at: 10_000, authorizer: authorizer, inMemory: true)
            let error = await #expect(throws: RecordCaptureAdapterError.self, "\(name)") {
                try await studio.start(invalid)
            }
            if case .invalidConfiguration = error {} else {
                Issue.record("\(name): expected invalidConfiguration, got \(String(describing: error))")
            }
            #expect(authorizer.statusChecks.isEmpty, "\(name)")
            #expect(!FileManager.default.fileExists(atPath: folder.path), "\(name)")
        }
    }

    @Test func concurrentStartFailureAndTimeoutsRollBackAndReleaseTakeOwnerLock() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let hang = Kit.UncooperativeGate()
        defer { hang.releaseAll() }
        let failure = RecordCaptureAdapterError.sessionStartFailed(stream: .screen, detail: "Simulated failure")

        // The screen fails to start, never starts, or never opens. The camera and microphone are turned off again.
        let screens: [(name: String, device: Kit.SyntheticStreamBackend, error: RecordCaptureAdapterError, madeTake: Bool)] = [
            ("fails to start", Kit.SyntheticStreamBackend(streamKind: .screen, startBehavior: { throw failure }),
             failure, true),
            ("never starts", Kit.SyntheticStreamBackend(
                streamKind: .screen, startBehavior: { await hang.waitIgnoringCancellation() }
            ), .backendTimedOut(operation: "startBackend", stream: .screen), true),
            ("never opens", Kit.SyntheticStreamBackend(
                streamKind: .screen, prepareBehavior: { await hang.waitIgnoringCancellation() }
            ), .backendTimedOut(operation: "prepareBackend", stream: .screen), false),
        ]
        for screen in screens {
            let folder = scratch.appendingPathComponent(screen.name)
            let studio = Kit.Studio(at: 10_000, screen: screen.device, inMemory: true)
            await #expect(throws: screen.error, "\(screen.name)") {
                try await studio.start(everything(in: folder, operationTimeout: .milliseconds(250)))
            }
            #expect(await studio.coordinator.currentState() == .idle, "\(screen.name)")
            #expect(studio.cameraDevice.stopCount == 1, "\(screen.name)")
            #expect(studio.micDevice.stopCount == 1, "\(screen.name)")
            if screen.madeTake {
                #expect(screen.device.stopCount == 1, "\(screen.name)")
                let sink = try #require(studio.memorySinks.values.first)
                #expect(sink.abandonCount == 1, "\(screen.name)")
                #expect(Kit.isUnlocked(sink.takeDirectory), "\(screen.name)")
            } else {
                #expect(!FileManager.default.fileExists(atPath: folder.path), "\(screen.name)")
            }
        }
    }

    @Test func stopTimeoutIdempotentStopCancelAndDeinitReleaseTakeOwnerLock() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // A screen that never stops can't hold on to the take.
        let hang = Kit.UncooperativeGate()
        defer { hang.releaseAll() }
        let stuck = Kit.Studio(
            at: 20_000,
            screen: Kit.SyntheticStreamBackend(
                streamKind: .screen, stopBehavior: { await hang.waitIgnoringCancellation() }
            ),
            inMemory: true
        )
        let stuckDir = try await stuck.start(everything(
            in: scratch.appendingPathComponent("Stuck"), operationTimeout: .milliseconds(250)
        ))
        await #expect(throws: RecordCaptureAdapterError.backendTimedOut(operation: "stopBackend", stream: .screen)) {
            _ = try await stuck.coordinator.stop()
        }
        #expect(await stuck.coordinator.currentState() == .cancelled)
        #expect(stuck.memorySinks.values.first?.abandonCount == 1)
        #expect(Kit.isUnlocked(stuckDir))

        // Stopping or cancelling twice is the same as doing it once.
        let stopped = Kit.Studio(at: 30_000, inMemory: true)
        let stoppedDir = try await stopped.start(everything(in: scratch.appendingPathComponent("Stopped")))
        let session = try await stopped.coordinator.stop()
        #expect(try await stopped.coordinator.stop() == session)
        #expect(await stopped.coordinator.currentState() == .finished)
        #expect(stopped.memorySinks.values.first?.finishCount == 1)

        let cancelled = Kit.Studio(at: 40_000, inMemory: true)
        let cancelledDir = try await cancelled.start(everything(in: scratch.appendingPathComponent("Cancelled")))
        await cancelled.coordinator.cancel()
        await cancelled.coordinator.cancel()
        #expect(await cancelled.coordinator.currentState() == .cancelled)

        for (studio, folder) in [(stopped, stoppedDir), (cancelled, cancelledDir)] {
            for device in [studio.cameraDevice, studio.micDevice, studio.screenDevice] {
                #expect(device.stopCount == 1)
            }
            #expect(Kit.isUnlocked(folder))
        }

        // Letting go of a take that is still running turns the devices off and frees its folder.
        var dropped: Kit.Studio? = Kit.Studio(at: 50_000, inMemory: true)
        let droppedDir = try #require(try await dropped?.start(everything(in: scratch.appendingPathComponent("Dropped"))))
        let devices = try #require(dropped.map { [$0.cameraDevice, $0.micDevice, $0.screenDevice] })
        dropped = nil
        #expect(await Kit.waitUntil { devices.allSatisfy { $0.stopCount == 1 } && Kit.isUnlocked(droppedDir) })
    }

    @Test func splitScreenVideoAndAudioQueuesPreserveAllSystemAudioUnderSmallVideoCapacityBurst() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let encoder = Kit.UncooperativeGate()
        defer { encoder.releaseAll() }
        let (stuck, stuckContinuation) = AsyncStream<Void>.makeStream()
        let sinks = Kit.ThreadSafeRecorder<Kit.WatchedSink>()
        let studio = Kit.Studio(at: 50_000, sinkFactory: { config in
            let sink = Kit.WatchedSink(try Kit.RecordingStubSink(config: config)) { _ in
                stuckContinuation.finish()
                await encoder.waitIgnoringCancellation()
            }
            sinks.append(sink)
            return sink
        })
        try await studio.start(RecordLiveCaptureConfiguration(
            sessionDirectory: scratch,
            name: "Busy encoder",
            clockKind: .syntheticMonotonic,
            screen: Kit.screenConfig(),
            screenOptions: RecordScreenCaptureOptions(target: .display(displayID: 1), capturesSystemAudio: true),
            videoBufferCapacity: RecordLiveCaptureConfiguration.liveVideoBufferCapacity,
            audioBufferCapacity: 4096,
            dropOldestVideoFramesWhenFull: true
        ))
        let sink = try #require(sinks.values.first)

        // The first frame is stuck in the encoder. All the sound still gets through while it is.
        try studio.sendScreen(at: [50_010])
        for await _ in stuck {}
        try studio.sendScreen(at: (1...20).map { 50_010 + $0 * 16 })
        try studio.sendSystemAudio(at: (0..<10).map { 50_010 + $0 * 100 })
        #expect(await Kit.waitUntil { sink.embeddedAudioWritten == 10 })
        #expect(sink.videoWritten == 0)

        // Only the newest frames were kept, so the pictures waiting can't use up the memory the screen needs.
        encoder.releaseAll()
        _ = try await studio.stop(at: 52_000)
        #expect(sink.embeddedAudioWritten == 10)
        #expect((1...4).contains(sink.videoWritten))
    }
}

// MARK: - Takes written to disk

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct RecordLiveCaptureSyncMediaTests {
    @Test func fullFourStreamSyncedTakeWithMicDriftDropoutVFRScreenAndEarlySystemAudio() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let studio = Kit.Studio(at: 100_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch, camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig,
            screen: Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig)
        ))

        // The microphone runs slow, and loses 150 ms of sound. The computer's sound starts before its first picture.
        try studio.sendCamera(at: 100_100, frames: 10)
        try studio.sendVoice(at: [100_050, 100_150, 100_400], clockMapper: RecordCaptureAffineClockMapper(
            sourceAnchor: Kit.ms(100_050), hostAnchor: Kit.ms(100_050), driftPPM: 400
        ))
        let screenTimes: [Int64] = [220, 270, 450, 520]
        try studio.sendSystemAudio(at: [100_080, 100_180])
        try studio.sendScreen(at: screenTimes.map { 100_000 + $0 })
        try studio.sendSystemAudio(at: [100_280, 100_380, 100_480])

        let finished = try await studio.stop(at: 100_700)
        #expect(try RecordSession.load(fromTakeDirectory: takeDir) == finished)
        #expect(finished.status == .completed)
        #expect(finished.interruption == nil)
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 100_000_000)
        #expect(finished.streams.microphone?.timing.startOffsetNanoseconds == 50_000_000)
        #expect(finished.streams.screen?.timing.startOffsetNanoseconds == 80_000_000)
        #expect(finished.streams.screen?.sourceDevice?.screenTargetKind == .display)
        let systemAudio = try #require(finished.streams.screen?.audio)
        #expect(systemAudio.content == .systemAudio && systemAudio.codec == .aac)
        #expect(systemAudio.sampleRate == 48_000 && systemAudio.channels == 2)
        let drift = await studio.coordinator.clockDriftSnapshot()
        #expect(abs(try #require(drift.microphone?.latestObservation?.driftPPM) - 400) < 1)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        for kind in [RecordStreamKind.camera, .microphone, .screen] {
            #expect(verified[kind]?.isVerifiedPlayable == true, "\(kind)")
        }

        let camera = try await Kit.decodeMovie(at: takeDir.appendingPathComponent("camera.mov"))
        #expect(camera.videoFrameCount == 10)
        #expect(camera.videoWidth == Kit.frameWidth && camera.videoHeight == Kit.frameHeight)

        // screen.mov begins with the sound, so its first picture comes 140 ms in. The reader may add a frame at zero.
        let screen = try await Kit.decodeMovie(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        var pictures = screen.videoPresentationSeconds
        if pictures.count == screenTimes.count + 1, abs(pictures[0]) <= 0.005 { pictures.removeFirst() }
        try #require(pictures.count == screenTimes.count)
        for (seconds, time) in zip(pictures, screenTimes) {
            #expect(abs(seconds - Double(time - 80) / 1000) <= 0.015)
        }
        #expect(screen.audioSampleCount >= 20_000)
        #expect(screen.audioPeak > 0.1)

        // 300 ms of voice and 150 ms of silence for what was lost: no more, or the voice would run late.
        let voice = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
        #expect(voice.fileFormat.sampleRate == 48_000 && voice.fileFormat.channelCount == 1)
        #expect((21_590...21_630).contains(voice.length))
    }

    @Test func latePreOriginEmbeddedAudioCleanlyDropsOrTrimsWithoutFaulting() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Sound that arrives late, from before the first picture: none of it is kept, then only its second half.
        for interleaved in [false, true] {
            let writer = try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("Interleaved \(interleaved)"),
                name: "Late sound",
                clockKind: .syntheticMonotonic,
                originTime: Kit.ms(100_000),
                screen: Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig)
            ))
            func appendFrame(at time: Int64) async throws {
                try await writer.appendVideo(
                    RecordCaptureVideoSample(pixelBuffer: Kit.makePixelBuffer(), presentationTime: Kit.ms(time)), to: .screen
                )
            }
            try await appendFrame(at: 100_500)
            for time: Int64 in [100_100, 100_450, 100_550] {
                try await writer.appendEmbeddedAudio(
                    RecordCaptureAudioSample(
                        buffer: Kit.makeToneBuffer(frameCount: 4800, frequencyHz: 550, interleaved: interleaved),
                        presentationTime: Kit.ms(time)
                    ),
                    to: .screen
                )
            }
            try await appendFrame(at: 100_650)

            let finished = try await writer.finish(at: Kit.ms(100_750))
            #expect(finished.status == .completed)
            #expect(finished.streams.screen?.timing.startOffsetNanoseconds == 500_000_000)
            let verified = try await RecordCaptureWriter.verifyTakePlayability(at: writer.takeDirectory)
            #expect(verified[.screen]?.isVerifiedPlayable == true)
            let movie = try await Kit.decodeMovie(
                at: writer.takeDirectory.appendingPathComponent("screen.mov"), expectAudio: true
            )
            #expect(movie.videoFrameCount == 2)
            // 7,200 frames, give or take what AAC adds.
            #expect((6_000...10_500).contains(movie.audioSampleCount))
            #expect(movie.audioPeak > 0.1)
        }

        // Cutting on a whole frame can put the sound 10 µs after the picture. A take stopped at that very moment
        // must still end after its last sound, or it can't be finished.
        let studio = Kit.Studio(at: 10_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("Pinned"), screen: Kit.screenConfig()
        ))
        try studio.sendScreen(at: [10_000])
        #expect(await Kit.waitUntil {
            (try? RecordSession.load(fromTakeDirectory: takeDir))?.streams.screen?.status == .recording
        })
        for nanoseconds: Int64 in [9_500_000_000, 9_990_010_000] {
            studio.screenDevice.emit(.audioBuffer(
                buffer: try Kit.makeToneBuffer(frameCount: 4800),
                presentationTime: CMTime(value: nanoseconds, timescale: 1_000_000_000)
            ))
        }
        let finished = try await studio.stop(at: 10_000)
        #expect(finished.status == .completed)
        let last = try #require(finished.streams.screen?.timing.lastSampleNanoseconds)
        #expect(last > 10_000_000_000)
        #expect(try #require(finished.clock.endNanoseconds) >= last)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
    }

    @Test func staticScreenVFRIdleWithOverFourSecondsContinuousSystemAudioAvoidsDeadlock() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        func startWriter(_ name: String) throws -> RecordCaptureWriter {
            try RecordCaptureWriter.start(configuration: RecordCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent(name),
                name: name,
                clockKind: .syntheticMonotonic,
                originTime: Kit.ms(10_000),
                screen: Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig)
            ))
        }
        func append(frame time: Int64, to writer: RecordCaptureWriter) async throws {
            try await writer.appendVideo(
                RecordCaptureVideoSample(pixelBuffer: Kit.makePixelBuffer(), presentationTime: Kit.ms(time)), to: .screen
            )
        }
        func append(sound time: Int64, to writer: RecordCaptureWriter) async throws {
            try await writer.appendEmbeddedAudio(
                RecordCaptureAudioSample(buffer: Kit.makeToneBuffer(frameCount: 4800), presentationTime: Kit.ms(time)),
                to: .screen
            )
        }

        // One picture, then 4.5 seconds of sound. The system's writer stops taking sound if it waits for pictures.
        let still = try startWriter("Still")
        try await append(frame: 10_000, to: still)
        for index in 0..<45 { try await append(sound: 10_000 + Int64(index * 100), to: still) }
        let stillSession = try await still.finish(at: Kit.ms(14_500))
        #expect(stillSession.status == .completed)
        let stillVerified = try await RecordCaptureWriter.verifyTakePlayability(at: still.takeDirectory)
        #expect(stillVerified[.screen]?.isVerifiedPlayable == true)
        let movie = try await Kit.decodeMovie(at: still.takeDirectory.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(movie.videoFrameCount == 1)
        #expect(movie.audioSampleCount >= 200_000)
        #expect(movie.assetDurationSeconds >= 4.4)

        // Pictures with no sound are a complete take.
        let quiet = try startWriter("Quiet")
        try await append(frame: 10_050, to: quiet)
        try await append(frame: 10_200, to: quiet)
        let quietSession = try await quiet.finish(at: Kit.ms(10_300))
        #expect(quietSession.status == .completed)
        #expect(quietSession.streams.screen?.writerOutcome == .finalized)
        let quietVerified = try await RecordCaptureWriter.verifyTakePlayability(at: quiet.takeDirectory)
        #expect(quietVerified[.screen]?.isVerifiedPlayable == true)

        // Sound with no picture isn't a screen recording, so no file is made for it.
        let blind = try startWriter("Blind")
        try await append(sound: 10_050, to: blind)
        try await append(sound: 10_150, to: blind)
        #expect(try RecordSession.load(fromTakeDirectory: blind.takeDirectory).streams.screen?.status == .pending)
        let blindSession = try await blind.finish(at: Kit.ms(10_300))
        #expect(blindSession.streams.screen?.status == .missingFirstSample)
        #expect(blindSession.streams.screen?.writerOutcome == .absent)
        #expect(blindSession.streams.screen?.fileName == nil)
        #expect(!FileManager.default.fileExists(atPath: blind.takeDirectory.appendingPathComponent("screen.mov").path))
    }

    /// Losing a source must never cost the person the rest of the take.
    @Test func perStreamFaultIsolationPreservesSurvivingStreamsAndPlayability() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // The shared window is closed and the camera is unplugged. The microphone goes on.
        let studio = Kit.Studio(at: 50_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("Two lost"), camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig,
            screen: Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig)
        ))
        try studio.sendCamera(at: 50_050, frames: 4)
        try studio.sendVoice(at: [50_050])
        try studio.sendScreen(at: [50_060])
        try studio.sendSystemAudio(at: [50_080])
        studio.screenDevice.emit(.fault(reason: .targetClosed, hostTime: Kit.ms(50_200), detail: "Window closed"))
        studio.cameraDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(50_250), detail: "Unplugged"))
        // A device that is going away can report it twice, and send one more frame.
        studio.cameraDevice.emit(.fault(reason: .captureError, hostTime: Kit.ms(50_260), detail: "Again"))
        try studio.sendCamera(at: 50_300)
        #expect(await studio.waitForFault(.screen))
        #expect(await studio.waitForFault(.camera))
        #expect(studio.cameraDevice.stopCount == 1)
        #expect(studio.micDevice.stopCount == 0)

        // The loss is saved straight away, not only when the take ends.
        let midTake = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(midTake.status == .inProgress)
        #expect(midTake.streams.camera?.status == .interrupted)
        #expect(midTake.streams.camera?.writerOutcome == .finalized)
        #expect(midTake.streams.camera?.interruption?.offsetNanoseconds == 250_000_000)
        #expect(midTake.streams.microphone?.status == .recording)

        try studio.sendVoice(at: [50_150, 50_250])
        let finished = try await studio.stop(at: 50_400)
        #expect(studio.faults.values.count == 2)
        #expect(finished.status == .interrupted)
        #expect(finished.streams.screen?.status == .interrupted)
        #expect(finished.streams.screen?.interruption?.reason == .targetClosed)
        #expect(finished.streams.camera?.status == .interrupted)
        #expect(finished.streams.camera?.interruption?.reason == .deviceDisconnected)
        #expect(finished.streams.microphone?.status == .completed)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        for kind in [RecordStreamKind.camera, .microphone, .screen] {
            #expect(finished.streams[kind]?.writerOutcome == .finalized, "\(kind)")
            #expect(verified[kind]?.isVerifiedPlayable == true, "\(kind)")
        }
        #expect(try await Kit.decodeMovie(at: takeDir.appendingPathComponent("camera.mov")).videoFrameCount == 4)
        #expect(try Kit.readSamples(from: takeDir.appendingPathComponent("voice.wav")).count == 14_400)

        // The microphone's permission is taken away before it sends anything. No empty voice.wav is left behind.
        let muted = Kit.Studio(at: 400_000)
        let mutedDir = try await muted.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("No voice"), camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig
        ))
        muted.micDevice.emit(.fault(reason: .permissionRevoked, hostTime: Kit.ms(400_120), detail: "Revoked"))
        #expect(await muted.waitForFault(.microphone))
        #expect(muted.faults.values.first?.1.reason == .permissionRevoked)
        #expect(muted.cameraDevice.stopCount == 0)
        try muted.sendCamera(at: 400_150, frames: 4)
        let mutedSession = try await muted.stop(at: 400_350)
        #expect(mutedSession.status == .interrupted)
        #expect(mutedSession.streams.camera?.status == .completed)
        #expect(mutedSession.streams.microphone?.writerOutcome == .absent)
        #expect(mutedSession.streams.microphone?.fileName == nil)
        #expect(!FileManager.default.fileExists(atPath: mutedDir.appendingPathComponent("voice.wav").path))
        let mutedVerified = try await RecordCaptureWriter.verifyTakePlayability(at: mutedDir)
        #expect(mutedVerified[.camera]?.isVerifiedPlayable == true)

        // The camera is unplugged and its driver never answers again. The voice is still finished properly.
        let hang = Kit.UncooperativeGate()
        defer { hang.releaseAll() }
        let hung = Kit.Studio(at: 450_000, camera: Kit.SyntheticStreamBackend(
            streamKind: .camera, stopBehavior: { await hang.waitIgnoringCancellation() }
        ))
        let hungDir = try await hung.start(Kit.takeConfiguration(
            in: scratch.appendingPathComponent("Hung camera"), camera: Kit.cameraConfig(),
            microphone: Kit.microphoneConfig, operationTimeout: .seconds(1)
        ))
        try hung.sendCamera(at: 450_050)
        try hung.sendVoice(at: [450_050])
        hung.cameraDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(450_120), detail: "Unplugged"))
        #expect(await hung.waitForFault(.camera))
        try hung.sendVoice(at: [450_150, 450_250])
        let hungSession = try await hung.stop(at: 450_400)
        #expect(hungSession.status == .interrupted)
        #expect(hungSession.streams.camera?.interruption?.reason == .deviceDisconnected)
        #expect(hungSession.streams.microphone?.status == .completed)
        #expect(hung.cameraDevice.stopCount == 1)
        #expect(hung.micDevice.stopCount == 1)
        let hungVerified = try await RecordCaptureWriter.verifyTakePlayability(at: hungDir)
        #expect(hungVerified[.microphone]?.isVerifiedPlayable == true)
        #expect(Kit.isUnlocked(hungDir))
    }

    @Test func abruptCancelRecoversPlayableFragmentedMOVsAndWAV() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let studio = Kit.Studio(at: 70_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch, camera: Kit.cameraConfig(), microphone: Kit.microphoneConfig,
            screen: Kit.screenConfig(embeddedAudio: Kit.systemAudioConfig)
        ))
        try studio.sendCamera(at: 70_000, frames: 15)
        try studio.sendScreen(at: (0..<15).map { 70_000 + $0 * 33 })
        try studio.sendVoice(at: (0..<5).map { 70_000 + $0 * 100 })
        try studio.sendSystemAudio(at: (0..<5).map { 70_000 + $0 * 100 })

        let coordinator = studio.coordinator
        #expect(await Kit.waitUntil {
            let drift = await coordinator.clockDriftSnapshot()
            guard let session = try? RecordSession.load(fromTakeDirectory: takeDir) else { return false }
            // A movie's first bytes are only a header. It can be played once its first `moov` is there.
            let moviesHaveFootage = ["camera.mov", "screen.mov"].allSatisfy { name in
                (try? Data(contentsOf: takeDir.appendingPathComponent(name)))?.range(of: Data("moov".utf8)) != nil
            }
            return moviesHaveFootage
                && session.streams.all.allSatisfy { $0.status == .recording }
                && drift.camera?.sampleCount == 15 && drift.screenVideo?.sampleCount == 15
                && drift.microphone?.sampleCount == 5
        })

        // Cancelling leaves the files as a crash would.
        await studio.coordinator.cancel()
        #expect(try RecordSession.load(fromTakeDirectory: takeDir).status == .inProgress)
        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(at: takeDir, reason: .processTerminated)
        #expect(recovered.session.status == .partiallyRecovered)
        for kind in [RecordStreamKind.camera, .microphone, .screen] {
            #expect(recovered[kind]?.isVerifiedPlayable == true, "\(kind)")
        }
    }

    /// Helper scaling a planned `RecordPlan`'s camera/screen dimensions to tiny 64×36 for fast media tests
    /// while exercising `RecordPlanner.plan` -> `RecordPlan.liveCaptureConfiguration` end-to-end.
    private func tinyMediaPlan(
        from settings: RecordPlanSettings,
        screenPixelSize: RecordScreenPixelSize? = nil
    ) throws -> RecordPlan {
        let planned = try RecordPlanner.plan(
            settings,
            camera: settings.cameraDeviceID != nil
                ? RecordCaptureDeviceDescriptor(id: settings.cameraDeviceID!, name: "Synthetic Camera", kind: .camera, isDefault: true, isConnected: true)
                : nil,
            screenPixelSize: screenPixelSize
        )
        let tinyFiles = planned.files.map { file in
            RecordPlannedFile(
                fileName: file.fileName,
                kind: file.kind,
                codec: file.codec,
                width: file.width != nil ? Kit.frameWidth : nil,
                height: file.height != nil ? Kit.frameHeight : nil,
                frameRate: file.frameRate,
                audioDescription: file.audioDescription,
                estimatedBytesPerMinute: file.estimatedBytesPerMinute
            )
        }
        return RecordPlan(
            name: planned.name,
            sessionFolder: planned.sessionFolder,
            nextTakeNumber: planned.nextTakeNumber,
            takeFolderName: planned.takeFolderName,
            files: tinyFiles,
            estimatedBytesPerMinute: planned.estimatedBytesPerMinute,
            attachments: planned.attachments,
            layoutID: planned.layoutID,
            warnings: planned.warnings,
            settings: planned.settings
        )
    }

    private func deterministicBurstConfig(
        from plan: RecordPlan,
        clockKind: RecordClock.Kind = .syntheticMonotonic,
        operationTimeout: Duration = .seconds(15)
    ) throws -> RecordLiveCaptureConfiguration {
        let live = try plan.liveCaptureConfiguration(
            clockKind: clockKind,
            operationTimeout: operationTimeout
        )
        func withWaitForReady(_ config: RecordCaptureVideoConfig?) -> RecordCaptureVideoConfig? {
            config.map {
                RecordCaptureVideoConfig(
                    width: $0.width,
                    height: $0.height,
                    codec: $0.codec,
                    nominalFrameRate: $0.nominalFrameRate,
                    colorSpace: $0.colorSpace,
                    isVariableFrameRate: $0.isVariableFrameRate,
                    rotationDegrees: $0.rotationDegrees,
                    fileName: $0.fileName,
                    fragmentInterval: $0.fragmentInterval,
                    sourceDevice: $0.sourceDevice,
                    embeddedAudio: $0.embeddedAudio,
                    averageBitRate: $0.averageBitRate,
                    maxKeyFrameIntervalSeconds: $0.maxKeyFrameIntervalSeconds,
                    backpressurePolicy: .waitForReady
                )
            }
        }
        return RecordLiveCaptureConfiguration(
            sessionDirectory: live.sessionDirectory,
            name: live.name,
            id: live.id,
            createdAt: live.createdAt,
            clockKind: live.clockKind,
            createSessionDirectory: live.createSessionDirectory,
            camera: withWaitForReady(live.camera),
            cameraDeviceID: live.cameraDeviceID,
            microphone: live.microphone,
            microphoneDeviceID: live.microphoneDeviceID,
            screen: withWaitForReady(live.screen),
            screenOptions: live.screenOptions,
            permissionPolicy: live.permissionPolicy,
            operationTimeout: live.operationTimeout,
            maxAudioGapDuration: live.maxAudioGapDuration,
            videoBufferCapacity: 128,
            audioBufferCapacity: live.audioBufferCapacity,
            dropOldestVideoFramesWhenFull: false,
            layoutID: live.layoutID,
            attachments: live.attachments,
            copyAttachments: live.copyAttachments
        )
    }

    struct PlannedTake: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var usesCamera = false
        var usesScreen = false
        var separateVoiceFile = false
        /// Milliseconds into the take.
        var pictureStart: Int64 = 0
        let voiceTimes: [Int64]
        let files: Set<String>
    }

    /// A video of someone talking is no use if the voice is missing, or doesn't match their lips.
    @Test(arguments: [
        PlannedTake(testDescription: "camera and voice in one file", usesCamera: true, pictureStart: 100,
                    voiceTimes: [220, 320, 420], files: ["camera.mov"]),
        PlannedTake(testDescription: "voice starts before the picture", usesCamera: true, pictureStart: 170,
                    voiceTimes: [50, 150, 250], files: ["camera.mov"]),
        PlannedTake(testDescription: "camera, and the voice in its own file too", usesCamera: true,
                    separateVoiceFile: true, pictureStart: 100, voiceTimes: [160, 260, 360],
                    files: ["camera.mov", "voice.wav"]),
        PlannedTake(testDescription: "voice only", voiceTimes: [50, 150], files: ["voice.wav"]),
        PlannedTake(testDescription: "screen and voice", usesScreen: true, pictureStart: 50,
                    voiceTimes: [50, 150], files: ["screen.mov", "voice.wav"]),
    ])
    func cameraAndMicWithoutVoiceWAVEmbedsSyncedNonSilentAudioInCameraMOV(take: PlannedTake) async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let plan = try tinyMediaPlan(
            from: RecordPlanSettings(
                cameraDeviceID: take.usesCamera ? "cam-1" : nil,
                microphoneDeviceID: "mic-1",
                screen: take.usesScreen ? .display(id: 1) : nil,
                systemAudio: false,
                separateVoiceFile: take.separateVoiceFile,
                cameraCodec: .h264,
                screenCodec: .h264,
                sessionsFolder: scratch,
                name: "Planned"
            ),
            screenPixelSize: take.usesScreen ? RecordScreenPixelSize(width: 64, height: 36) : nil
        )
        let sinks = Kit.ThreadSafeRecorder<Kit.WatchedSink>()
        let studio = Kit.Studio(at: 100_000, sinkFactory: { config in
            let sink = Kit.WatchedSink(try RecordCaptureWriter.start(configuration: config))
            sinks.append(sink)
            return sink
        })
        let takeDir = try await studio.start(deterministicBurstConfig(from: plan))
        #expect(studio.av.lastMicDeviceID == "mic-1")
        #expect(studio.av.lastCameraDeviceID == (take.usesCamera ? "cam-1" : nil))

        // The first of the sources is written before the other begins, as it would be with real devices.
        let sink = try #require(sinks.values.first)
        let voiceTimes = take.voiceTimes.map { 100_000 + $0 }
        let voiceIsFirst = take.usesCamera && take.voiceTimes[0] < take.pictureStart
        if voiceIsFirst {
            try studio.sendVoice(at: [voiceTimes[0]])
            #expect(await Kit.waitUntil { sink.embeddedAudioWritten == 1 })
        }
        if take.usesCamera { try studio.sendCamera(at: 100_000 + take.pictureStart, frames: 10) }
        if take.usesScreen { try studio.sendScreen(at: (0..<4).map { 100_000 + take.pictureStart + $0 * 50 }) }
        if take.usesCamera && !voiceIsFirst { #expect(await Kit.waitUntil { sink.videoWritten >= 1 }) }
        try studio.sendVoice(at: voiceIsFirst ? Array(voiceTimes.dropFirst()) : voiceTimes)

        let finished = try await studio.stop(at: 100_600)
        #expect(finished.status == .completed)
        #expect(try RecordSession.load(fromTakeDirectory: takeDir) == finished)
        #expect(Set(finished.streams.all.compactMap(\.fileName)) == take.files)
        let media = try FileManager.default.contentsOfDirectory(atPath: takeDir.path)
            .filter { $0.hasSuffix(".mov") || $0.hasSuffix(".wav") }
        #expect(Set(media) == take.files)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        for stream in finished.streams.all {
            #expect(verified[stream.kind]?.isVerifiedPlayable == true, "\(stream.kind)")
        }

        let voiceStart = Double(take.voiceTimes[0]) / 1000
        if take.usesCamera {
            let camera = try #require(finished.streams.camera)
            let audio = try #require(camera.audio)
            #expect(audio.content == .microphone && audio.codec == .aac)
            #expect(audio.sampleRate == 48_000 && audio.channels == 1)
            #expect(audio.duplicateOf == (take.separateVoiceFile ? .microphone : nil))
            let movie = try await Kit.decodeMovie(at: takeDir.appendingPathComponent("camera.mov"), expectAudio: true)
            #expect(movie.audioSampleCount >= 12_000)
            #expect(movie.audioPeak > 0.1)
            let movieStart = Double(try #require(camera.timing.startOffsetNanoseconds)) / 1e9
            #expect(abs(movieStart - Double(min(take.pictureStart, take.voiceTimes[0])) / 1000) < 0.001)
            if !voiceIsFirst { #expect(movie.videoFrameCount == 10) }
            #expect(abs(movieStart + (try #require(movie.firstAudioSegmentStartSeconds)) - voiceStart) <= 0.1)
            #expect(abs(movieStart + (try #require(movie.firstNonSilentAudioSeconds)) - voiceStart) <= 0.1)
        }
        if take.files.contains("voice.wav") {
            let microphone = try #require(finished.streams.microphone)
            #expect(microphone.timing.startOffsetNanoseconds == take.voiceTimes[0] * 1_000_000)
            #expect(microphone.audio?.duplicateOf == nil)
            let voice = try Kit.readSamples(from: takeDir.appendingPathComponent("voice.wav"))
            #expect(voice.count == take.voiceTimes.count * 4800)
            #expect(try #require(voice.map(abs).max()) > 0.25)
        }
    }

    @Test func cameraEmbeddedMicFaultIsolationPreservesSurvivingStreams() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        func start(_ name: String, at time: Int64, separateVoiceFile: Bool) async throws -> (Kit.Studio, URL) {
            let studio = Kit.Studio(at: time)
            let takeDir = try await studio.start(deterministicBurstConfig(from: tinyMediaPlan(from: RecordPlanSettings(
                cameraDeviceID: "cam-1", microphoneDeviceID: "mic-1", separateVoiceFile: separateVoiceFile,
                cameraCodec: .h264, sessionsFolder: scratch.appendingPathComponent(name), name: name
            ))))
            return (studio, takeDir)
        }

        // The camera is unplugged. The voice's own file goes on.
        let (both, bothDir) = try await start("Both", at: 400_000, separateVoiceFile: true)
        try both.sendCamera(at: 400_050, frames: 4)
        try both.sendVoice(at: [400_050])
        both.cameraDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(400_180), detail: "Unplugged"))
        #expect(await both.waitForFault(.camera))
        try both.sendVoice(at: [400_150, 400_250])
        let bothSession = try await both.stop(at: 400_400)
        #expect(both.faults.values.map(\.0) == [.camera])
        #expect(bothSession.status == .interrupted)
        #expect(bothSession.streams.camera?.status == .interrupted)
        #expect(bothSession.streams.camera?.writerOutcome == .finalized)
        #expect(bothSession.streams.microphone?.status == .completed)
        let bothVerified = try await RecordCaptureWriter.verifyTakePlayability(at: bothDir)
        #expect(bothVerified[.camera]?.isVerifiedPlayable == true)
        #expect(bothVerified[.microphone]?.isVerifiedPlayable == true)
        #expect(try Kit.readSamples(from: bothDir.appendingPathComponent("voice.wav")).count == 14_400)

        // The microphone is unplugged. The picture goes on, and the take says the sound stopped and when.
        let (picture, pictureDir) = try await start("Picture", at: 500_000, separateVoiceFile: false)
        try picture.sendCamera(at: 500_050, frames: 4)
        try picture.sendVoice(at: [500_050])
        picture.micDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(500_180), detail: "Unplugged"))
        #expect(await picture.waitForFault(.microphone))
        try picture.sendCamera(at: 500_200, frames: 4)
        let pictureSession = try await picture.stop(at: 500_400)
        #expect(try RecordSession.load(fromTakeDirectory: pictureDir) == pictureSession)
        #expect(pictureSession.status == .interrupted)
        #expect(pictureSession.streams.camera?.status == .completed)
        #expect(pictureSession.streams.camera?.interruption == nil)
        #expect(pictureSession.streams.camera?.embeddedAudioInterruption?.reason == .deviceDisconnected)
        #expect(pictureSession.streams.camera?.embeddedAudioInterruption?.offsetNanoseconds == 180_000_000)
        #expect(pictureSession.streams.microphone == nil)
        let pictureVerified = try await RecordCaptureWriter.verifyTakePlayability(at: pictureDir)
        #expect(pictureVerified[.camera]?.isVerifiedPlayable == true)
        let movie = try await Kit.decodeMovie(at: pictureDir.appendingPathComponent("camera.mov"), expectAudio: true)
        #expect(movie.videoFrameCount == 8)
        #expect(movie.audioPeak > 0.1)

        // The camera is unplugged and the voice was going into its file. The voice moves to a file of its own.
        let (voice, voiceDir) = try await start("Voice", at: 550_000, separateVoiceFile: false)
        let coordinator = voice.coordinator
        #expect(await coordinator.liveStreams() == [.camera, .microphone])
        try voice.sendCamera(at: 550_050, frames: 4)
        try voice.sendVoice(at: [550_050])
        #expect(await Kit.waitUntil {
            let drift = await coordinator.clockDriftSnapshot()
            return drift.camera?.sampleCount == 4 && drift.microphone?.sampleCount == 1
        })
        voice.cameraDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(550_200), detail: "Unplugged"))
        #expect(await voice.waitForFault(.camera))
        #expect(await coordinator.liveStreams() == [.microphone])
        try voice.sendVoice(at: [550_250, 550_350])
        let voiceSession = try await voice.stop(at: 550_500)
        #expect(await coordinator.liveStreams().isEmpty)
        #expect(voice.faults.values.map(\.0) == [.camera])
        #expect(voiceSession.status == .interrupted)
        #expect(voiceSession.streams.camera?.status == .interrupted)
        #expect(voiceSession.streams.camera?.writerOutcome == .finalized)
        let microphone = try #require(voiceSession.streams.microphone)
        #expect(microphone.status == .completed)
        #expect(microphone.fileName == "voice.wav")
        #expect(microphone.timing.startOffsetNanoseconds == 250_000_000)
        let voiceVerified = try await RecordCaptureWriter.verifyTakePlayability(at: voiceDir)
        #expect(voiceVerified[.camera]?.isVerifiedPlayable == true)
        #expect(voiceVerified[.microphone]?.isVerifiedPlayable == true)
        let samples = try Kit.readSamples(from: voiceDir.appendingPathComponent("voice.wav"))
        #expect(samples.count == 9_600)
        #expect(try #require(samples.map(abs).max()) > 0.25)
    }

    @Test func cuesAttachmentsCopyCollisionAndLiveStreamsLifecycle() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Two different files with the same name, and one that isn't there.
        let background = scratch.appendingPathComponent("A/slides.mp4")
        let content = scratch.appendingPathComponent("B/slides.mp4")
        for (url, text) in [(background, "background"), (content, "content")] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        let plan = try tinyMediaPlan(from: RecordPlanSettings(
            cameraDeviceID: "cam-1",
            microphoneDeviceID: "mic-1",
            separateVoiceFile: true,
            cameraCodec: .h264,
            backgroundPath: background.path,
            contentPaths: [content.path, scratch.appendingPathComponent("missing.mov").path],
            copyAttachments: true,
            layoutID: "side-by-side",
            sessionsFolder: scratch.appendingPathComponent("Sessions"),
            name: "Cues And Attachments"
        ))
        let studio = Kit.Studio(at: 800_000)
        let coordinator = studio.coordinator

        // Cues belong to a take, so there are none before it starts.
        #expect(await coordinator.liveStreams().isEmpty)
        await #expect(throws: RecordCaptureAdapterError.self) { _ = try await coordinator.addCue(.mark) }

        // Copying waits until the end, so that it can't slow the recording down.
        let takeDir = try await studio.start(plan.liveCaptureConfiguration(clockKind: .syntheticMonotonic))
        #expect(await coordinator.liveStreams() == [.camera, .microphone])
        let started = try RecordSession.load(fromTakeDirectory: takeDir)
        #expect(started.layoutID == "side-by-side")
        #expect(started.attachments.count == 3)
        #expect(started.attachments.allSatisfy { $0.copiedFileName == nil && $0.copyError == nil })
        #expect(!FileManager.default.fileExists(atPath: takeDir.appendingPathComponent("attachments").path))

        // Each cue is saved as it is made, with the time it was made.
        try studio.sendCamera(at: 800_050, frames: 3)
        try studio.sendVoice(at: [800_050])
        var cues: [RecordCue] = []
        for (time, kind) in [(800_120, .mark), (800_240, .layout(number: 4)), (800_300, .contentStart(index: 0))]
            as [(Int64, RecordCueKind)] {
            studio.clock.set(Kit.ms(time))
            let cue = try await coordinator.addCue(kind)
            #expect(cue == RecordCue(kind: kind, clockNanoseconds: time * 1_000_000))
            cues.append(cue)
        }
        #expect(try RecordSession.load(fromTakeDirectory: takeDir).cues == cues)

        studio.cameraDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(800_310), detail: "Lost"))
        #expect(await Kit.waitUntil { await coordinator.liveStreams() == [.microphone] })
        studio.micDevice.emit(.fault(reason: .deviceDisconnected, hostTime: Kit.ms(800_320), detail: "Lost"))
        #expect(await Kit.waitUntil { await coordinator.liveStreams().isEmpty })

        let finished = try await studio.stop(at: 800_400)
        await #expect(throws: RecordCaptureAdapterError.self) { _ = try await coordinator.addCue(.redoFromHere) }
        #expect(try RecordSession.load(fromTakeDirectory: takeDir) == finished)
        #expect(finished.layoutID == "side-by-side")
        #expect(finished.cues == cues)

        // Neither copy replaces the other, and the missing file doesn't fail the take.
        try #require(finished.attachments.count == 3)
        #expect(finished.attachments.map(\.role) == [.background, .content, .content])
        #expect(finished.attachments.map(\.index) == [0, 0, 1])
        #expect(finished.attachments.map(\.copiedFileName)
            == ["attachments/slides.mp4", "attachments/slides-2.mp4", nil])
        #expect(finished.attachments.map { $0.copyError == nil } == [true, true, false])
        #expect(try Data(contentsOf: takeDir.appendingPathComponent("attachments/slides.mp4")) == Data("background".utf8))
        #expect(try Data(contentsOf: takeDir.appendingPathComponent("attachments/slides-2.mp4")) == Data("content".utf8))
    }

    /// Plugging in a headset or joining a call can change the sound's format in the middle of a take.
    @Test func midTakeAudioFormatAndSampleRateSwitchConvertsCleanlyForMicAndSystemAudio() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let studio = Kit.Studio(at: 900_000)
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch, microphone: Kit.microphoneConfig, screen: Kit.screenConfig()
        ))
        try studio.sendScreen(at: (0..<6).map { 900_050 + $0 * 100 })
        func send(_ formats: [(rate: Double, channels: Int)], to device: Kit.SyntheticStreamBackend) throws {
            for (index, format) in formats.enumerated() {
                device.emit(.audioBuffer(
                    buffer: try Kit.makeToneBuffer(
                        sampleRate: format.rate, channels: format.channels, frameCount: Int(format.rate / 10),
                        amplitude: 0.35
                    ),
                    presentationTime: Kit.ms(900_050 + Int64(index * 100))
                ))
            }
        }
        try send([(48_000, 1), (16_000, 1), (16_000, 2), (48_000, 1)], to: studio.micDevice)
        try send([(48_000, 2), (16_000, 1), (44_100, 2), (48_000, 2)], to: studio.screenDevice)

        let finished = try await studio.stop(at: 901_000)
        #expect(finished.status == .completed)
        #expect(finished.streams.microphone?.status == .completed)
        #expect(finished.streams.screen?.status == .completed)
        #expect(finished.streams.screen?.embeddedAudioInterruption == nil)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
        // 400 ms of each, less the little a converter holds back.
        let voice = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
        #expect(voice.fileFormat.sampleRate == 48_000 && voice.fileFormat.channelCount == 1)
        #expect((18_000...19_300).contains(voice.length))
        let screen = try await Kit.decodeMovie(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(screen.videoFrameCount == 6)
        #expect((16_000...22_000).contains(screen.audioSampleCount))
        #expect(screen.audioPeak > 0.1)

        // A headset on a call can go down to 8 kHz. All of its sound comes through, in small buffers and large.
        let normalizer = try #require(RecordAudioFormatNormalizer(sampleRate: 48_000, channels: 1))
        var small = 0
        for index in 0..<10 {
            let converted = try normalizer.normalize(Kit.makeToneBuffer(
                sampleRate: 8_000, channels: 1, frameCount: 800, startSampleIndex: index * 800, amplitude: 0.4
            ))
            #expect(converted.format.sampleRate == 48_000 && converted.format.channelCount == 1)
            #expect(converted.frameLength > 0)
            #expect(RecordAudioLevelMeter.measure(converted, at: 0).peakLinear > 0.25)
            small += Int(converted.frameLength)
        }
        #expect((47_000...48_500).contains(small))
        let large = try normalizer.normalize(Kit.makeToneBuffer(
            sampleRate: 8_000, channels: 1, frameCount: 4096, startSampleIndex: 8_000, amplitude: 0.4
        ))
        #expect((24_000...25_000).contains(large.frameLength))
        #expect(RecordAudioLevelMeter.measure(large, at: 0).peakLinear > 0.25)
    }

    @Test func staticScreenVFRHeartbeatFlushesPlayableFragmentedMOVOnAbandon() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        // The heartbeat runs on real time, so this take uses the real clock.
        let screenFactory = Kit.SyntheticScreenFactory()
        let clock = SystemRecordCaptureHostClock()
        let coordinator = RecordLiveCaptureCoordinator(
            authorizer: Kit.StubAuthorizer(), avBackendFactory: Kit.SyntheticAVFactory(),
            screenBackendFactory: screenFactory, hostClock: clock
        )
        try await coordinator.start(configuration: Kit.takeConfiguration(
            in: scratch, clockKind: .hostMonotonic, screen: Kit.screenConfig(), capturesSystemAudio: false,
            staticScreenHeartbeatInterval: .milliseconds(150)
        ))
        let takeDir = try #require(await coordinator.activeTakeDirectory())

        // A slide that never changes sends one picture. Repeating it keeps what is on disk playable after a crash.
        screenFactory.screenBackend.emit(.videoFrame(
            pixelBuffer: try Kit.makePixelBuffer(), presentationTime: clock.now() + Kit.ms(10)
        ))
        let movie = takeDir.appendingPathComponent("screen.mov")
        #expect(await Kit.waitUntil(timeout: .seconds(15)) {
            (try? Data(contentsOf: movie))?.range(of: Data("moof".utf8)) != nil
        })
        await coordinator.cancel()
        let recovered = try await RecordCaptureWriter.recoverUnfinishedTake(at: takeDir, reason: .processTerminated)
        #expect(recovered.session.status == .partiallyRecovered)
        #expect(recovered[.screen]?.isVerifiedPlayable == true)
    }

    @Test func realWriterEmbeddedAudioFailureIsolatesAudioWhileScreenVideoKeepsRecording() async throws {
        let scratch = try Kit.makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sinks = Kit.ThreadSafeRecorder<(writer: RecordCaptureWriter, watched: Kit.WatchedSink)>()
        let studio = Kit.Studio(at: 960_000, sinkFactory: { config in
            let writer = try RecordCaptureWriter.start(configuration: config)
            let watched = Kit.WatchedSink(writer)
            sinks.append((writer, watched))
            return watched
        })
        let takeDir = try await studio.start(Kit.takeConfiguration(
            in: scratch, screen: Kit.screenConfig(), operationTimeout: .seconds(1)
        ))
        let (writer, watched) = try #require(sinks.values.first)
        try studio.sendScreen(at: [960_050, 960_100, 960_150])
        try studio.sendSystemAudio(at: [960_050])
        #expect(await Kit.waitUntil { watched.videoWritten == 3 && watched.embeddedAudioWritten == 1 })

        // The encoder stops taking sound. The pictures go on.
        writer.setEmbeddedAudioReadinessOverrideForTesting { _ in false }
        try studio.sendSystemAudio(at: [960_150])
        let coordinator = studio.coordinator
        #expect(await Kit.waitUntil {
            await coordinator.currentSession()?.streams.screen?.embeddedAudioInterruption != nil
        })
        #expect(studio.faults.values.isEmpty)
        #expect(await coordinator.liveStreams() == [.screen])
        try studio.sendScreen(at: [960_200, 960_250, 960_300])

        let finished = try await studio.stop(at: 960_600)
        #expect(finished.status == .interrupted)
        #expect(finished.streams.screen?.status == .completed)
        #expect(finished.streams.screen?.writerOutcome == .finalized)
        #expect(finished.streams.screen?.interruption == nil)
        #expect(finished.streams.screen?.embeddedAudioInterruption?.reason == .writerFailed)
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.screen]?.isVerifiedPlayable == true)
        let movie = try await Kit.decodeMovie(at: takeDir.appendingPathComponent("screen.mov"), expectAudio: true)
        #expect(movie.videoFrameCount == 6)
    }
}
