import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RecordAVCaptureAdapterTests {
    private static let frameWidth = 64
    private static let frameHeight = 36

    // MARK: - Synthetic Test Doubles

    private final class StubAuthorizer: RecordCapturePermissionAuthorizer, @unchecked Sendable {
        private let lock = NSLock()
        private var statuses: [RecordStreamKind: RecordCaptureAuthorizationStatus]
        private var requestResults: [RecordStreamKind: (granted: Bool, newStatus: RecordCaptureAuthorizationStatus)]
        private var statusChecks: [RecordStreamKind] = []
        private var requestedStreams: [RecordStreamKind] = []

        init(
            camera: RecordCaptureAuthorizationStatus = .authorized,
            microphone: RecordCaptureAuthorizationStatus = .authorized,
            requestResults: [RecordStreamKind: (granted: Bool, newStatus: RecordCaptureAuthorizationStatus)] = [:]
        ) {
            self.statuses = [.camera: camera, .microphone: microphone, .screen: .denied]
            self.requestResults = requestResults
        }

        var recordedStatusChecks: [RecordStreamKind] {
            lock.lock()
            defer { lock.unlock() }
            return statusChecks
        }

        var recordedRequests: [RecordStreamKind] {
            lock.lock()
            defer { lock.unlock() }
            return requestedStreams
        }

        func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
            lock.lock()
            defer { lock.unlock() }
            statusChecks.append(stream)
            return statuses[stream] ?? .denied
        }

        func requestAccess(for stream: RecordStreamKind) async -> Bool {
            lock.withLock {
                requestedStreams.append(stream)
                let outcome = requestResults[stream] ?? (granted: false, newStatus: .denied)
                statuses[stream] = outcome.newStatus
                return outcome.granted
            }
        }
    }

    private final class StubHostClock: RecordCaptureHostClock, @unchecked Sendable {
        private let lock = NSLock()
        private var currentTime: CMTime

        init(_ initial: CMTime) {
            self.currentTime = initial
        }

        func set(_ time: CMTime) {
            lock.lock()
            currentTime = time
            lock.unlock()
        }

        func now() -> CMTime {
            lock.lock()
            defer { lock.unlock() }
            return currentTime
        }
    }

    private final class SyntheticStreamBackend: RecordCaptureStreamBackend, @unchecked Sendable {
        let streamKind: RecordStreamKind
        let resolvedDeviceMetadata: RecordDeviceMetadata?

        private let lock = NSLock()
        private var handler: (@Sendable (RecordCaptureStreamEvent) -> Void)?
        private var _prepareCount = 0
        private var _startCount = 0
        private var _stopCount = 0
        private let prepareBehavior: (@Sendable () async throws -> Void)?
        private let startBehavior: (@Sendable () async throws -> Void)?
        private let stopBehavior: (@Sendable () async -> Void)?

        init(
            streamKind: RecordStreamKind,
            metadata: RecordDeviceMetadata? = nil,
            prepareBehavior: (@Sendable () async throws -> Void)? = nil,
            startBehavior: (@Sendable () async throws -> Void)? = nil,
            stopBehavior: (@Sendable () async -> Void)? = nil
        ) {
            self.streamKind = streamKind
            self.resolvedDeviceMetadata = metadata
            self.prepareBehavior = prepareBehavior
            self.startBehavior = startBehavior
            self.stopBehavior = stopBehavior
        }

        var prepareCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _prepareCount
        }

        var startCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _startCount
        }

        var stopCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _stopCount
        }

        func prepare(onEvent: @escaping @Sendable (RecordCaptureStreamEvent) -> Void) async throws {
            lock.withLock {
                _prepareCount += 1
                handler = onEvent
            }
            if let prepareBehavior {
                try await prepareBehavior()
            }
        }

        func start() async throws {
            lock.withLock {
                _startCount += 1
            }
            if let startBehavior {
                try await startBehavior()
            }
        }

        func stop() async {
            lock.withLock {
                _stopCount += 1
            }
            if let stopBehavior {
                await stopBehavior()
            }
        }

        func emit(_ event: RecordCaptureStreamEvent) {
            lock.lock()
            let currentHandler = handler
            lock.unlock()
            currentHandler?(event)
        }
    }

    private final class SyntheticBackendFactory: RecordCaptureBackendFactory, @unchecked Sendable {
        private let lock = NSLock()
        private var _cameraMakeCount = 0
        private var _micMakeCount = 0
        let cameraBackend: SyntheticStreamBackend
        let micBackend: SyntheticStreamBackend

        init(
            cameraBackend: SyntheticStreamBackend = SyntheticStreamBackend(
                streamKind: .camera,
                metadata: RecordDeviceMetadata(deviceID: "synth-cam", displayName: "Synthetic Camera")
            ),
            micBackend: SyntheticStreamBackend = SyntheticStreamBackend(
                streamKind: .microphone,
                metadata: RecordDeviceMetadata(deviceID: "synth-mic", displayName: "Synthetic Mic")
            )
        ) {
            self.cameraBackend = cameraBackend
            self.micBackend = micBackend
        }

        var totalMakeCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return _cameraMakeCount + _micMakeCount
        }

        func makeCameraBackend(
            deviceID: String?,
            config: RecordCaptureVideoConfig
        ) throws -> any RecordCaptureStreamBackend {
            lock.lock()
            _cameraMakeCount += 1
            lock.unlock()
            return cameraBackend
        }

        func makeMicrophoneBackend(
            deviceID: String?,
            config: RecordCaptureAudioConfig
        ) throws -> any RecordCaptureStreamBackend {
            lock.lock()
            _micMakeCount += 1
            lock.unlock()
            return micBackend
        }
    }

    private final class ThreadSafeRecorder<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Value] = []

        func append(_ value: Value) {
            lock.lock()
            items.append(value)
            lock.unlock()
        }

        var values: [Value] {
            lock.lock()
            defer { lock.unlock() }
            return items
        }
    }

    private final class UncooperativeGate: @unchecked Sendable {
        private let lock = NSLock()
        private var continuations: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func waitIgnoringCancellation() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let shouldResume = lock.withLock {
                    if released {
                        return true
                    }
                    continuations.append(continuation)
                    return false
                }
                if shouldResume {
                    continuation.resume()
                }
            }
        }

        func releaseAll() {
            let pending = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
                released = true
                let list = continuations
                continuations = []
                return list
            }
            for cont in pending {
                cont.resume()
            }
        }
    }

    // MARK: - Media Buffer Helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LuttyRecordAVAdapter-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makePixelBuffer(
        width: Int = RecordAVCaptureAdapterTests.frameWidth,
        height: Int = RecordAVCaptureAdapterTests.frameHeight,
        rgb: (UInt8, UInt8, UInt8) = (180, 90, 60)
    ) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        let ptr = base.assumingMemoryBound(to: UInt8.self)
        for y in 0..<height {
            let row = ptr.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                row[x * 4 + 0] = rgb.2
                row[x * 4 + 1] = rgb.1
                row[x * 4 + 2] = rgb.0
                row[x * 4 + 3] = 255
            }
        }
        return buffer
    }

    private func makeFloatToneBuffer(
        sampleRate: Double = 48_000,
        channels: Int = 1,
        frameCount: Int,
        startSampleIndex: Int = 0,
        frequencyHz: Double = 440,
        amplitude: Float = 0.5,
        interleaved: Bool = false
    ) throws -> AVAudioPCMBuffer {
        let format = try #require(
            AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: sampleRate,
                channels: AVAudioChannelCount(channels),
                interleaved: interleaved
            )
        )
        let buffer = try #require(
            AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(max(1, frameCount)))
        )
        buffer.frameLength = AVAudioFrameCount(frameCount)
        if frameCount == 0 { return buffer }

        if !interleaved {
            let data = try #require(buffer.floatChannelData)
            for ch in 0..<channels {
                for frame in 0..<frameCount {
                    let phase = 2.0 * Double.pi * frequencyHz * Double(startSampleIndex + frame) / sampleRate
                    data[ch][frame] = amplitude * Float(sin(phase))
                }
            }
        } else {
            let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
            let raw = try #require(list[0].mData).assumingMemoryBound(to: Float.self)
            for frame in 0..<frameCount {
                let phase = 2.0 * Double.pi * frequencyHz * Double(startSampleIndex + frame) / sampleRate
                let sample = amplitude * Float(sin(phase))
                for ch in 0..<channels {
                    raw[frame * channels + ch] = sample
                }
            }
        }
        return buffer
    }

    private func makeAudioCMSampleBuffer(
        sampleRate: Double = 48_000,
        channels: Int = 1,
        samples: [Float],
        declaredFrameCount: Int? = nil
    ) throws -> CMSampleBuffer {
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(MemoryLayout<Float>.size * channels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(MemoryLayout<Float>.size * channels),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        let fmtStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        try #require(fmtStatus == noErr)
        let desc = try #require(formatDescription)

        let byteCount = samples.count * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let bbStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        try #require(bbStatus == kCMBlockBufferNoErr)
        let block = try #require(blockBuffer)
        let replaceStatus = samples.withUnsafeBytes { rawBytes in
            CMBlockBufferReplaceDataBytes(
                with: rawBytes.baseAddress!,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: byteCount
            )
        }
        try #require(replaceStatus == kCMBlockBufferNoErr)

        let frameCount = declaredFrameCount ?? (samples.count / channels)
        var sampleBuffer: CMSampleBuffer?
        let sbStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: desc,
            sampleCount: frameCount,
            presentationTimeStamp: CMTime(value: 100, timescale: 1),
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        try #require(sbStatus == noErr)
        return try #require(sampleBuffer)
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while clock.now < deadline {
            if await condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return await condition()
    }

    // MARK: - 1. Permission Refusal Gating

    @Test func permissionRefusalBlocksInputSetupAndTakeCreation() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let sessionDir = scratch.appendingPathComponent("DeniedTake", isDirectory: true)
        let factory = SyntheticBackendFactory()
        let sinkCalls = ThreadSafeRecorder<Bool>()

        // 1a. Denied camera blocks before backend creation or take creation.
        let deniedAuthorizer = StubAuthorizer(camera: .denied, microphone: .authorized)
        let deniedController = RecordAVCaptureController(
            authorizer: deniedAuthorizer,
            backendFactory: factory,
            hostClock: StubHostClock(CMTime(value: 100, timescale: 1)),
            sinkFactory: { config in
                sinkCalls.append(true)
                return try RecordCaptureWriter.start(configuration: config)
            }
        )
        let dualConfig = RecordAVCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Denied",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            permissionPolicy: .checkOnly
        )
        do {
            try await deniedController.start(configuration: dualConfig)
            Issue.record("Expected denied camera permission to throw permissionDenied.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .camera, status: .denied))
        }
        #expect(factory.totalMakeCount == 0)
        #expect(factory.cameraBackend.prepareCount == 0)
        #expect(sinkCalls.values.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
        #expect(await deniedController.currentState() == .idle)

        // 1b. Restricted microphone (while camera is authorized) blocks BOTH backends and sink.
        let restrictedAuthorizer = StubAuthorizer(camera: .authorized, microphone: .restricted)
        let restrictedController = RecordAVCaptureController(
            authorizer: restrictedAuthorizer,
            backendFactory: factory,
            hostClock: StubHostClock(CMTime(value: 100, timescale: 1)),
            sinkFactory: { config in
                sinkCalls.append(true)
                return try RecordCaptureWriter.start(configuration: config)
            }
        )
        do {
            try await restrictedController.start(configuration: dualConfig)
            Issue.record("Expected restricted microphone permission to throw permissionDenied.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .microphone, status: .restricted))
        }
        #expect(factory.totalMakeCount == 0)
        #expect(sinkCalls.values.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))

        // 1c. .notDetermined with .checkOnly fails without prompting.
        let checkOnlyAuthorizer = StubAuthorizer(camera: .notDetermined, microphone: .authorized)
        let checkOnlyController = RecordAVCaptureController(
            authorizer: checkOnlyAuthorizer,
            backendFactory: factory,
            hostClock: StubHostClock(CMTime(value: 100, timescale: 1))
        )
        do {
            try await checkOnlyController.start(configuration: dualConfig)
            Issue.record("Expected checkOnly .notDetermined camera to throw permissionDenied.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .camera, status: .notDetermined))
        }
        #expect(checkOnlyAuthorizer.recordedRequests.isEmpty)
        #expect(factory.totalMakeCount == 0)

        // 1d. .notDetermined with .requestIfNeeded prompts and fails cleanly if user denies.
        let promptDenyAuthorizer = StubAuthorizer(
            camera: .notDetermined,
            microphone: .authorized,
            requestResults: [.camera: (granted: false, newStatus: .denied)]
        )
        let promptDenyController = RecordAVCaptureController(
            authorizer: promptDenyAuthorizer,
            backendFactory: factory,
            hostClock: StubHostClock(CMTime(value: 100, timescale: 1))
        )
        let promptConfig = RecordAVCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Prompted",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            permissionPolicy: .requestIfNeeded
        )
        do {
            try await promptDenyController.start(configuration: promptConfig)
            Issue.record("Expected rejected requestAccess prompt to throw permissionDenied.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .camera, status: .denied))
        }
        #expect(promptDenyAuthorizer.recordedRequests == [.camera])
        #expect(factory.totalMakeCount == 0)
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))

        // 1e. Monitoring mode also gates microphone permission before creating any backend.
        let monitorAuthorizer = StubAuthorizer(camera: .authorized, microphone: .denied)
        let monitorController = RecordAVCaptureController(
            authorizer: monitorAuthorizer,
            backendFactory: factory,
            hostClock: StubHostClock(CMTime(value: 100, timescale: 1))
        )
        do {
            try await monitorController.startMonitoring(
                configuration: RecordAVMonitorConfiguration(
                    microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                    permissionPolicy: .checkOnly
                )
            )
            Issue.record("Expected monitoring with denied microphone permission to fail.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .microphone, status: .denied))
        }
        #expect(factory.totalMakeCount == 0)

        // 1f. Two-pass permission pre-check: camera .notDetermined + mic .denied under .requestIfNeeded
        // throws .permissionDenied(.microphone, .denied) with ZERO requestAccess calls for camera.
        let twoPassAuthorizer = StubAuthorizer(
            camera: .notDetermined,
            microphone: .denied,
            requestResults: [.camera: (granted: true, newStatus: .authorized)]
        )
        let twoPassController = RecordAVCaptureController(
            authorizer: twoPassAuthorizer,
            backendFactory: factory,
            hostClock: StubHostClock(CMTime(value: 100, timescale: 1))
        )
        do {
            try await twoPassController.start(configuration: promptConfig)
            Issue.record("Expected denied microphone to fail before prompting undetermined camera.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .permissionDenied(stream: .microphone, status: .denied))
        }
        #expect(twoPassAuthorizer.recordedRequests.isEmpty)
        #expect(factory.totalMakeCount == 0)
        #expect(!FileManager.default.fileExists(atPath: sessionDir.path))

        // 1g. Pre-setup configuration validation rejects invalid configs BEFORE authorizer or backendFactory.
        let invalidConfigs: [RecordAVCaptureConfiguration] = [
            RecordAVCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Bad Camera Width",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: 0, height: Self.frameHeight),
                permissionPolicy: .requestIfNeeded
            ),
            RecordAVCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Bad Mic Rate",
                clockKind: .syntheticMonotonic,
                microphone: RecordCaptureAudioConfig(sampleRate: 0, channels: 1),
                permissionPolicy: .requestIfNeeded
            ),
            RecordAVCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "   \n",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                permissionPolicy: .requestIfNeeded
            ),
            RecordAVCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Bad\u{0007}Control",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                permissionPolicy: .requestIfNeeded
            ),
            RecordAVCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Bad Rotation",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, rotationDegrees: 45),
                permissionPolicy: .requestIfNeeded
            ),
            RecordAVCaptureConfiguration(
                sessionDirectory: sessionDir,
                name: "Bad Fragment",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, fragmentInterval: .zero),
                permissionPolicy: .requestIfNeeded
            ),
        ]
        for invalidConfig in invalidConfigs {
            let untouchedAuthorizer = StubAuthorizer(camera: .denied, microphone: .denied)
            let invalidController = RecordAVCaptureController(
                authorizer: untouchedAuthorizer,
                backendFactory: factory,
                hostClock: StubHostClock(CMTime(value: 100, timescale: 1))
            )
            do {
                try await invalidController.start(configuration: invalidConfig)
                Issue.record("Expected invalid configuration '\(invalidConfig.name)' to throw invalidConfiguration.")
            } catch let error as RecordCaptureAdapterError {
                guard case .invalidConfiguration = error else {
                    Issue.record("Expected invalidConfiguration error, got \(error).")
                    continue
                }
            }
            #expect(untouchedAuthorizer.recordedStatusChecks.isEmpty)
            #expect(untouchedAuthorizer.recordedRequests.isEmpty)
            #expect(factory.totalMakeCount == 0)
            #expect(!FileManager.default.fileExists(atPath: sessionDir.path))
        }
    }

    // MARK: - 2. Clock Conversion, Offset, Drift, & Validation

    @Test func clockConversionHandlesOffsetDriftAndRejectsInvalidTimestamps() throws {
        // Identity mapper validation
        let identity = RecordCaptureIdentityClockMapper()
        #expect(try identity.convertToHostNanoseconds(CMTime(value: 250, timescale: 1000)) == 250_000_000)
        for badTime in [
            CMTime.invalid,
            CMTime.indefinite,
            CMTime.positiveInfinity,
            CMTime(value: -1, timescale: 1_000_000_000),
            CMTime(value: 1, timescale: 1, flags: .valid, epoch: 1),
        ] {
            #expect(throws: RecordCaptureAdapterError.self) {
                _ = try identity.convertToHostTime(badTime)
            }
        }

        // CMClock mapper against live host clock (self-consistent, zero hardware required)
        let hostClock = CMClockGetHostTimeClock()
        let cmMapper = RecordCaptureCMClockMapper(sourceClock: hostClock, targetClock: hostClock)
        let sampleHost = CMTime(value: 12_345, timescale: 1000)
        let convertedHost = try cmMapper.convertToHostTime(sampleHost)
        #expect(try RecordClock.normalizeHostTimestamp(convertedHost) == 12_345_000_000)
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try cmMapper.convertToHostTime(CMTime(value: -5, timescale: 1000))
        }

        // Single-anchor affine mapper with offset + +500 ppm drift
        let driftedMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 10, timescale: 1),
            hostAnchor: CMTime(value: 100, timescale: 1),
            driftPPM: 500
        )
        // +2.000 s on source -> +2.001 s on host = 102.001 s
        #expect(try driftedMapper.convertToHostNanoseconds(CMTime(value: 12, timescale: 1)) == 102_001_000_000)

        // Large Int64 rate (> Int32.max) exercises exact 320-bit rational arithmetic + half-to-even rounding
        let bigRateMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: .zero,
            hostAnchor: .zero,
            rateNumerator: 4_000_000_001,
            rateDenominator: 4_000_000_000
        )
        // At source = 2 s: 2 * (1 + 0.25e-9) s = 2_000_000_000.5 ns -> exact tie rounds to even (2_000_000_000)
        #expect(try bigRateMapper.convertToHostNanoseconds(CMTime(value: 2, timescale: 1)) == 2_000_000_000)
        // At source = 6 s: 6 * (1 + 0.25e-9) s = 6_000_000_001.5 ns -> exact tie rounds to even (6_000_000_002)
        #expect(try bigRateMapper.convertToHostNanoseconds(CMTime(value: 6, timescale: 1)) == 6_000_000_002)

        // CRITICAL: Sub-nanosecond negative extrapolation MUST reject BEFORE rounding (never round to 0)
        let subNanoNegativeMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 1, timescale: 1),
            hostAnchor: CMTime(value: 0, timescale: 1),
            rateNumerator: 1,
            rateDenominator: 1_000_000_000_000 // 1e-12 rate
        )
        // source = 0 -> host = 0 + (-1) * 1e-12 s = -1e-12 s (would round to 0 if sign checked after rounding!)
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try subNanoNegativeMapper.convertToHostTime(.zero)
        }

        // Piecewise multi-anchor mapper across segments + extrapolation
        let a0 = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 10, timescale: 1),
            hostTime: CMTime(value: 100, timescale: 1)
        )
        let a1 = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 20, timescale: 1),
            hostTime: CMTime(value: 110_010, timescale: 1000) // +1000 ppm on [10, 20]
        )
        let a2 = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 30, timescale: 1),
            hostTime: CMTime(value: 119_990, timescale: 1000) // -2000 ppm on [20, 30]
        )
        let piecewise = try RecordCaptureAffineClockMapper(anchors: [a0, a1, a2])
        // Midpoint of segment 0 (source = 15s) -> 105.005 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 15, timescale: 1)) == 105_005_000_000)
        // Midpoint of segment 1 (source = 25s) -> 115.000 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 25, timescale: 1)) == 115_000_000_000)
        // Forward extrapolation past a2 (source = 35s) -> 119.990 + 4.990 = 124.980 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 35, timescale: 1)) == 124_980_000_000)
        // Backward extrapolation above 0 (source = 5s) -> 100 - 5.005 = 94.995 s
        #expect(try piecewise.convertToHostNanoseconds(CMTime(value: 5, timescale: 1)) == 94_995_000_000)

        // Reject equal/inverted anchors even across disparate timescales
        let equalA = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 1, timescale: 2),
            hostTime: CMTime(value: 1, timescale: 1)
        )
        let equalB = try RecordCaptureClockAnchor(
            sourceTime: CMTime(value: 2, timescale: 4),
            hostTime: CMTime(value: 2, timescale: 1)
        )
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try RecordCaptureAffineClockMapper(anchors: [equalA, equalB])
        }

        // Drift observation & tracker
        var tracker = RecordCaptureClockDriftTracker()
        let firstObs = try tracker.observe(
            sourceTime: CMTime(value: 10, timescale: 1),
            hostTime: CMTime(value: 100, timescale: 1)
        )
        #expect(firstObs == nil)
        let secondObs = try #require(
            try tracker.observe(
                sourceTime: CMTime(value: 20, timescale: 1),
                hostTime: CMTime(value: 110_005, timescale: 1000)
            )
        )
        #expect(secondObs.sourceElapsedNanoseconds == 10_000_000_000)
        #expect(secondObs.hostElapsedNanoseconds == 10_005_000_000)
        #expect(secondObs.driftNanoseconds == 5_000_000)
        #expect(abs(secondObs.driftPPM - 500.0) < 0.001)
        #expect(abs(secondObs.rateRatio - 1.0005) < 1e-9)

        // Monotonic progression enforced in RecordCaptureClockDriftTracker.observe:
        // regressive or equal source/host timestamps throw and leave latestAnchor unchanged.
        let latestBeforeInvalid = tracker.latestAnchor
        let regressivePairs: [(CMTime, CMTime)] = [
            // Source regresses below latest (20s) even though still > initial (10s)
            (CMTime(value: 15, timescale: 1), CMTime(value: 115, timescale: 1)),
            // Source equal to latest (20s)
            (CMTime(value: 20, timescale: 1), CMTime(value: 115, timescale: 1)),
            // Host regresses below latest (110.005s) even though still > initial (100s)
            (CMTime(value: 25, timescale: 1), CMTime(value: 105, timescale: 1)),
            // Host equal to latest (110.005s)
            (CMTime(value: 25, timescale: 1), CMTime(value: 110_005, timescale: 1000)),
        ]
        for (badSource, badHost) in regressivePairs {
            #expect(throws: RecordCaptureAdapterError.self) {
                _ = try tracker.observe(sourceTime: badSource, hostTime: badHost)
            }
            #expect(tracker.latestAnchor == latestBeforeInvalid)
        }
        let thirdObs = try #require(
            try tracker.observe(
                sourceTime: CMTime(value: 30, timescale: 1),
                hostTime: CMTime(value: 120_010, timescale: 1000)
            )
        )
        #expect(thirdObs.sourceElapsedNanoseconds == 20_000_000_000)
        #expect(thirdObs.driftNanoseconds == 10_000_000)
        #expect(tracker.latestAnchor?.sourceTime == CMTime(value: 30, timescale: 1))

        // Invalid driftPPM <= -1_000_000 rejected
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try RecordCaptureAffineClockMapper(hostAnchor: .zero, driftPPM: -1_000_000)
        }
    }

    // MARK: - 3. Synthetic Camera + Microphone End-to-End Integration

    @Test func syntheticCameraAndMicrophoneDeliverSyncedSamplesToRecordCaptureWriter() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let sessionDir = scratch.appendingPathComponent("SyncedTake", isDirectory: true)

        // Verify CMSampleBuffer -> AVAudioPCMBuffer synchronous copy helper on synthetic audio buffer.
        let syntheticSamples: [Float] = [0.25, -0.5, 0.75, -0.25]
        let cmAudio = try makeAudioCMSampleBuffer(sampleRate: 48_000, channels: 1, samples: syntheticSamples)
        let copiedPCM = try AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: cmAudio)
        #expect(copiedPCM.frameLength == 4)
        let copiedPtr = try #require(copiedPCM.floatChannelData?[0])
        for i in 0..<syntheticSamples.count {
            #expect(abs(copiedPtr[i] - syntheticSamples[i]) < 1e-6)
        }

        // Verify truncated linear PCM plane (mDataByteSize < expected frame bytes) is rejected.
        let truncatedAudio = try makeAudioCMSampleBuffer(
            sampleRate: 48_000,
            channels: 1,
            samples: [0.25, -0.5],
            declaredFrameCount: 4
        )
        do {
            _ = try AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: truncatedAudio)
            Issue.record("Expected truncated PCM plane to throw deviceSetupFailed.")
        } catch let error as RecordCaptureAdapterError {
            guard case let .deviceSetupFailed(stream, detail) = error else {
                Issue.record("Expected deviceSetupFailed error for truncated PCM plane, got \(error).")
                throw error
            }
            #expect(stream == .microphone)
            #expect(detail.contains("invalid byte size (8 vs 16)"))
        }

        let factory = SyntheticBackendFactory()
        let hostClock = StubHostClock(CMTime(value: 100, timescale: 1))
        let controller = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: factory,
            hostClock: hostClock
        )

        let config = RecordAVCaptureConfiguration(
            sessionDirectory: sessionDir,
            name: "Synthetic Sync",
            clockKind: .syntheticMonotonic,
            camera: RecordCaptureVideoConfig(
                width: Self.frameWidth,
                height: Self.frameHeight,
                codec: .h264,
                nominalFrameRate: 30,
                fragmentInterval: CMTime(value: 1, timescale: 10)
            ),
            microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
            permissionPolicy: .checkOnly,
            operationTimeout: .seconds(15),
            maxAudioGapDuration: .seconds(2)
        )

        try await controller.start(configuration: config)
        let takeDir = try #require(await controller.activeTakeDirectory())

        // Camera mapper: source 10.000 s -> host 100.120 s (+120 ms offset from origin)
        let cameraMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 10, timescale: 1),
            hostAnchor: CMTime(value: 100_120, timescale: 1000)
        )
        // Mic mapper: source 5.000 s -> host 100.050 s (+50 ms offset from origin)
        let micMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 5, timescale: 1),
            hostAnchor: CMTime(value: 100_050, timescale: 1000)
        )

        // Emit 6 camera frames (including a duplicate timestamp that must be dropped cleanly
        // and a zero duration that must be sanitized to nil).
        for index in 0..<6 {
            let sourcePTS = CMTime(value: 10, timescale: 1) + CMTime(value: Int64(index), timescale: 30)
            let duration: CMTime? = (index == 2) ? .zero : CMTime(value: 1, timescale: 30)
            factory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try makePixelBuffer(rgb: (UInt8(60 + index * 30), 120, 200)),
                presentationTime: sourcePTS,
                duration: duration,
                clockMapper: cameraMapper
            ))
            if index == 1 {
                // Non-advancing duplicate must be dropped cleanly.
                factory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try makePixelBuffer(rgb: (255, 0, 0)),
                    presentationTime: sourcePTS,
                    duration: CMTime(value: 1, timescale: 30),
                    clockMapper: cameraMapper
                ))
            }
        }

        // Emit microphone buffers:
        // - Buffer 0: 4800 frames (100 ms) at source 5.000 s (host 100.050 s)
        // - Buffer 1: 4800 frames (100 ms) at source 5.100 s (host 100.150 s) - normal contiguous
        // - Buffer 2: 4800 frames (100 ms) at source 5.450 s (host 100.500 s) - 250 ms true dropout gap -> silence-filled with smooth edge ramp!
        // - Buffer 3: 4800 frames (100 ms) at source 5.550 s (host 100.600 s) - normal contiguous post-gap
        factory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 0, amplitude: 0.4),
            presentationTime: CMTime(value: 5_000, timescale: 1000),
            clockMapper: micMapper
        ))
        factory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 4800, amplitude: 0.4),
            presentationTime: CMTime(value: 5_100, timescale: 1000),
            clockMapper: micMapper
        ))
        factory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 9600, amplitude: 0.4),
            presentationTime: CMTime(value: 5_450, timescale: 1000),
            clockMapper: micMapper
        ))
        factory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 14_400, amplitude: 0.4),
            presentationTime: CMTime(value: 5_550, timescale: 1000),
            clockMapper: micMapper
        ))

        hostClock.set(CMTime(value: 100_800, timescale: 1000))
        let finished = try await controller.stop()

        #expect(finished.status == .completed)
        #expect(finished.streams.camera?.status == .completed)
        #expect(finished.streams.camera?.timing.startOffsetNanoseconds == 120_000_000)
        #expect(finished.streams.camera?.sourceDevice == RecordDeviceMetadata(deviceID: "synth-cam", displayName: "Synthetic Camera"))

        #expect(finished.streams.microphone?.status == .completed)
        #expect(finished.streams.microphone?.timing.startOffsetNanoseconds == 50_000_000)
        #expect(finished.streams.microphone?.sourceDevice == RecordDeviceMetadata(deviceID: "synth-mic", displayName: "Synthetic Mic"))

        // Independent playability verification confirms both streams are codec-level playable.
        let verified = try await RecordCaptureWriter.verifyTakePlayability(at: takeDir)
        #expect(verified[.camera]?.isVerifiedPlayable == true)
        #expect(verified[.microphone]?.isVerifiedPlayable == true)

        // Independent WAV verification: exact silence fill for the 250 ms true drop (12_000 frames)
        // plus smooth 2 ms (~96 sample) leading fade-in ramp on the post-gap buffer, totaling 650 ms = 31_200 frames.
        let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
        #expect(wavFile.length == 31_200)
        let readBuf = try #require(
            AVAudioPCMBuffer(pcmFormat: wavFile.processingFormat, frameCapacity: AVAudioFrameCount(wavFile.length))
        )
        try wavFile.read(into: readBuf)
        let wavSamples = try #require(readBuf.floatChannelData?[0])
        // Frames 9600..<21600 correspond to the 250 ms true-drop silence gap (exact 0.0 interior).
        var maxGapMagnitude: Float = 0
        for i in 9600..<21_600 {
            maxGapMagnitude = max(maxGapMagnitude, abs(wavSamples[i]))
        }
        #expect(maxGapMagnitude == 0)
        // Leading sample of post-gap buffer is smoothly ramped from 0.0 (no hard zero-step click),
        // while post-ramp samples reach full tone amplitude (~0.4).
        #expect(abs(wavSamples[21_600]) == 0)
        var earlyRampPeak: Float = 0
        for i in 21_600..<21_612 {
            earlyRampPeak = max(earlyRampPeak, abs(wavSamples[i]))
        }
        var postRampPeak: Float = 0
        for i in (21_600 + 96)..<26_400 {
            postRampPeak = max(postRampPeak, abs(wavSamples[i]))
        }
        #expect(earlyRampPeak < 0.05)
        #expect(postRampPeak > 0.35)

        // Excessive audio gap (> maxAudioGapDuration) faults ONLY microphone while camera survives!
        let gapFactory = SyntheticBackendFactory()
        let gapHostClock = StubHostClock(CMTime(value: 200, timescale: 1))
        let faultRecorder = ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let gapController = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: gapFactory,
            hostClock: gapHostClock
        )
        try await gapController.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("ExcessiveGap", isDirectory: true),
                name: "Gap Fault",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                maxAudioGapDuration: .milliseconds(200)
            ),
            onStreamFault: { kind, interruption in
                faultRecorder.append((kind, interruption))
            }
        )
        let gapTakeDir = try #require(await gapController.activeTakeDirectory())
        gapFactory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, amplitude: 0.2),
            presentationTime: CMTime(value: 200_050, timescale: 1000)
        ))
        // 500 ms gap > 200 ms maxAudioGapDuration
        gapFactory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, amplitude: 0.2),
            presentationTime: CMTime(value: 200_650, timescale: 1000)
        ))
        let faultArrived = await waitUntil { !faultRecorder.values.isEmpty }
        #expect(faultArrived)
        #expect(faultRecorder.values.count == 1)
        #expect(faultRecorder.values.first?.0 == .microphone)
        #expect(faultRecorder.values.first?.1.reason == .captureError)

        // Camera continues unaffected after microphone gap fault.
        for i in 0..<3 {
            gapFactory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try makePixelBuffer(rgb: (40, UInt8(80 + i * 40), 200)),
                presentationTime: CMTime(value: 200_100 + Int64(i * 33), timescale: 1000)
            ))
        }
        gapHostClock.set(CMTime(value: 200_900, timescale: 1000))
        let gapSession = try await gapController.stop()
        #expect(gapSession.status == .interrupted)
        #expect(gapSession.streams.microphone?.status == .interrupted)
        #expect(gapSession.streams.camera?.status == .completed)
        let gapVerified = try await RecordCaptureWriter.verifyTakePlayability(at: gapTakeDir)
        #expect(gapVerified[.camera]?.isVerifiedPlayable == true)
    }

    // MARK: - 4. Audio Level Meter & Monitoring Mode

    @Test func audioLevelMeterMeasuresSilenceToneClippingAndClampsDBFS() async throws {
        // Empty buffer
        let emptyBuf = try makeFloatToneBuffer(frameCount: 0)
        let emptyReading = RecordAudioLevelMeter.measure(emptyBuf, at: 1_000)
        #expect(emptyReading.peakLinear == 0)
        #expect(emptyReading.rmsLinear == 0)
        #expect(emptyReading.peakDBFS == RecordAudioLevelMeter.silenceFloorDBFS)
        #expect(emptyReading.rmsDBFS == RecordAudioLevelMeter.silenceFloorDBFS)
        #expect(!emptyReading.isClipping)

        // Silence buffer
        let silenceBuf = try makeFloatToneBuffer(frameCount: 1024, amplitude: 0)
        let silenceReading = RecordAudioLevelMeter.measure(silenceBuf, at: 2_000)
        #expect(silenceReading.peakLinear == 0)
        #expect(silenceReading.peakDBFS == -96.0)
        #expect(silenceReading.rmsDBFS == -96.0)

        // Pure 480 Hz sine at 48 kHz (exact integer cycles over 1000 frames), amplitude 0.5
        let toneBuf = try makeFloatToneBuffer(
            sampleRate: 48_000,
            channels: 2,
            frameCount: 1000,
            frequencyHz: 480,
            amplitude: 0.5
        )
        let toneReading = try RecordAudioLevelMeter.measure(toneBuf, at: CMTime(value: 500, timescale: 1000))
        #expect(toneReading.hostNanoseconds == 500_000_000)
        #expect(abs(toneReading.peakLinear - 0.5) < 0.01)
        #expect(abs(toneReading.rmsLinear - (0.5 / Float(sqrt(2.0)))) < 0.01)
        #expect(abs(toneReading.peakDBFS - (-6.0206)) < 0.1)
        #expect(abs(toneReading.rmsDBFS - (-9.0309)) < 0.1)
        #expect(!toneReading.isClipping)

        // Clipping + NaN/Inf sanitization on Float32
        let clipBuf = try makeFloatToneBuffer(frameCount: 4, amplitude: 0)
        let clipPtr = try #require(clipBuf.floatChannelData?[0])
        clipPtr[0] = 1.5
        clipPtr[1] = .nan
        clipPtr[2] = .infinity
        clipPtr[3] = -0.5
        let clipReading = RecordAudioLevelMeter.measure(clipBuf, at: 3_000)
        #expect(clipReading.isClipping)
        #expect(abs(clipReading.peakLinear - 1.5) < 1e-5)
        #expect(clipReading.peakDBFS == 0.0)
        #expect(clipReading.rmsDBFS <= 0.0 && clipReading.rmsDBFS >= -96.0)

        // Int16 non-interleaved & interleaved with Int16.min (-32768) must never trap!
        for interleaved in [false, true] {
            let int16Fmt = try #require(
                AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: interleaved)
            )
            let int16Buf = try #require(AVAudioPCMBuffer(pcmFormat: int16Fmt, frameCapacity: 4))
            int16Buf.frameLength = 4
            if !interleaved {
                let chData = try #require(int16Buf.int16ChannelData)
                for ch in 0..<2 {
                    chData[ch][0] = Int16.min
                    chData[ch][1] = 0
                    chData[ch][2] = 0
                    chData[ch][3] = 0
                }
            } else {
                let list = UnsafeMutableAudioBufferListPointer(int16Buf.mutableAudioBufferList)
                let ptr = try #require(list[0].mData).assumingMemoryBound(to: Int16.self)
                for i in 0..<8 { ptr[i] = 0 }
                ptr[0] = Int16.min
                ptr[1] = Int16.min
            }
            let reading = RecordAudioLevelMeter.measure(int16Buf, at: 4_000)
            #expect(reading.isClipping)
            #expect(abs(reading.peakLinear - 1.0) < 1e-5)
            #expect(reading.peakDBFS == 0.0)
            #expect(abs(reading.rmsLinear - 0.5) < 1e-4)
        }

        // Int32 interleaved with Int32.min must never trap!
        let int32Fmt = try #require(
            AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 1, interleaved: true)
        )
        let int32Buf = try #require(AVAudioPCMBuffer(pcmFormat: int32Fmt, frameCapacity: 2))
        int32Buf.frameLength = 2
        let int32List = UnsafeMutableAudioBufferListPointer(int32Buf.mutableAudioBufferList)
        let int32Ptr = try #require(int32List[0].mData).assumingMemoryBound(to: Int32.self)
        int32Ptr[0] = Int32.min
        int32Ptr[1] = 0
        let int32Reading = RecordAudioLevelMeter.measure(int32Buf, at: 5_000)
        #expect(int32Reading.isClipping)
        #expect(abs(int32Reading.peakLinear - 1.0) < 1e-5)
        #expect(int32Reading.peakDBFS == 0.0)

        // Invalid CMTime rejected
        #expect(throws: RecordCaptureAdapterError.self) {
            _ = try RecordAudioLevelMeter.measure(silenceBuf, at: CMTime(value: -1, timescale: 1000))
        }

        // Monitoring mode delivers live readings with zero files created on disk
        let monitorFactory = SyntheticBackendFactory()
        let monitorController = RecordAVCaptureController(
            authorizer: StubAuthorizer(microphone: .authorized),
            backendFactory: monitorFactory,
            hostClock: StubHostClock(CMTime(value: 10, timescale: 1))
        )
        let monitorReadings = ThreadSafeRecorder<RecordAudioMeterReading>()
        try await monitorController.startMonitoring(
            configuration: RecordAVMonitorConfiguration(
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            ),
            onAudioLevel: { reading in
                monitorReadings.append(reading)
            }
        )
        #expect(await monitorController.currentState() == .monitoring)
        #expect(await monitorController.activeTakeDirectory() == nil)

        monitorFactory.micBackend.emit(.audioBuffer(
            buffer: silenceBuf,
            presentationTime: CMTime(value: 10_100, timescale: 1000)
        ))
        monitorFactory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 1000, frequencyHz: 480, amplitude: 0.5),
            presentationTime: CMTime(value: 10_200, timescale: 1000)
        ))
        let gotMonitorReadings = await waitUntil { monitorReadings.values.count >= 2 }
        #expect(gotMonitorReadings)
        await monitorController.stopMonitoring()
        #expect(await monitorController.currentState() == .idle)
        #expect(monitorFactory.micBackend.stopCount == 1)
        #expect(monitorReadings.values.first?.peakDBFS == -96.0)
        #expect((monitorReadings.values.last?.peakLinear ?? 0) > 0.45)

        // Active capture also delivers onAudioLevel readings
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }
        let capFactory = SyntheticBackendFactory()
        let capClock = StubHostClock(CMTime(value: 50, timescale: 1))
        let capReadings = ThreadSafeRecorder<RecordAudioMeterReading>()
        let capController = RecordAVCaptureController(
            authorizer: StubAuthorizer(microphone: .authorized),
            backendFactory: capFactory,
            hostClock: capClock
        )
        try await capController.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("MeterCapture", isDirectory: true),
                name: "Meter Capture",
                clockKind: .syntheticMonotonic,
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            ),
            onAudioLevel: { reading in
                capReadings.append(reading)
            }
        )
        capFactory.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, frequencyHz: 480, amplitude: 0.5),
            presentationTime: CMTime(value: 50_050, timescale: 1000)
        ))
        capClock.set(CMTime(value: 50_200, timescale: 1000))
        _ = try await capController.stop()
        #expect(capReadings.values.count == 1)
        #expect((capReadings.values.first?.peakLinear ?? 0) > 0.45)
    }

    // MARK: - 5. Mid-Take Disconnect & Runtime Error Fault Isolation

    @Test func deviceDisconnectAndRuntimeErrorPropagateFaultsWithoutKillingSurvivingStream() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 5a. Camera disconnects mid-take; duplicate fault + trailing frames dropped; microphone survives.
        let factoryA = SyntheticBackendFactory()
        let clockA = StubHostClock(CMTime(value: 300, timescale: 1))
        let faultsA = ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let controllerA = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: factoryA,
            hostClock: clockA
        )
        try await controllerA.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("CamDisconnect", isDirectory: true),
                name: "Cam Disconnect",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            ),
            onStreamFault: { kind, interruption in
                faultsA.append((kind, interruption))
            }
        )
        let takeDirA = try #require(await controllerA.activeTakeDirectory())

        for i in 0..<3 {
            factoryA.cameraBackend.emit(.videoFrame(
                pixelBuffer: try makePixelBuffer(rgb: (200, UInt8(40 + i * 40), 80)),
                presentationTime: CMTime(value: 300_100 + Int64(i * 33), timescale: 1000),
                duration: CMTime(value: 1, timescale: 30)
            ))
        }
        factoryA.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 0, amplitude: 0.3),
            presentationTime: CMTime(value: 300_050, timescale: 1000)
        ))

        // Emit disconnect fault, then duplicate fault + trailing post-fault frame.
        factoryA.cameraBackend.emit(.fault(
            reason: .deviceDisconnected,
            hostTime: CMTime(value: 300_250, timescale: 1000),
            detail: "USB camera unplugged"
        ))
        factoryA.cameraBackend.emit(.fault(
            reason: .captureError,
            hostTime: CMTime(value: 300_260, timescale: 1000),
            detail: "Duplicate fault must be ignored"
        ))
        factoryA.cameraBackend.emit(.videoFrame(
            pixelBuffer: try makePixelBuffer(rgb: (255, 255, 255)),
            presentationTime: CMTime(value: 300_300, timescale: 1000)
        ))

        let camFaultProcessed = await waitUntil { faultsA.values.count == 1 }
        #expect(camFaultProcessed)
        #expect(faultsA.values.first?.0 == .camera)
        #expect(faultsA.values.first?.1.reason == .deviceDisconnected)
        #expect(factoryA.cameraBackend.stopCount == 1)
        #expect(factoryA.micBackend.stopCount == 0)

        // Microphone continues delivering audio cleanly.
        factoryA.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 4800, amplitude: 0.3),
            presentationTime: CMTime(value: 300_150, timescale: 1000)
        ))
        factoryA.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 9600, amplitude: 0.3),
            presentationTime: CMTime(value: 300_250, timescale: 1000)
        ))

        clockA.set(CMTime(value: 300_400, timescale: 1000))
        let sessionA = try await controllerA.stop()
        #expect(faultsA.values.count == 1)
        #expect(sessionA.status == .interrupted)
        #expect(sessionA.streams.camera?.status == .interrupted)
        #expect(sessionA.streams.camera?.writerOutcome == .finalized)
        #expect(sessionA.streams.camera?.interruption?.reason == .deviceDisconnected)
        #expect(sessionA.streams.microphone?.status == .completed)
        #expect(sessionA.streams.microphone?.writerOutcome == .finalized)

        let verifiedA = try await RecordCaptureWriter.verifyTakePlayability(at: takeDirA)
        #expect(verifiedA[.camera]?.isVerifiedPlayable == true)
        #expect(verifiedA[.microphone]?.isVerifiedPlayable == true)

        // 5b. Microphone runtime error (.permissionRevoked) while camera continues unaffected.
        let factoryB = SyntheticBackendFactory()
        let clockB = StubHostClock(CMTime(value: 400, timescale: 1))
        let faultsB = ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let controllerB = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: factoryB,
            hostClock: clockB
        )
        try await controllerB.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("MicRevoked", isDirectory: true),
                name: "Mic Revoked",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            ),
            onStreamFault: { kind, interruption in
                faultsB.append((kind, interruption))
            }
        )
        let takeDirB = try #require(await controllerB.activeTakeDirectory())

        factoryB.micBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, amplitude: 0.25),
            presentationTime: CMTime(value: 400_050, timescale: 1000)
        ))
        factoryB.micBackend.emit(.fault(
            reason: .permissionRevoked,
            hostTime: CMTime(value: 400_120, timescale: 1000),
            detail: "Microphone permission revoked mid-take"
        ))

        let micFaultProcessed = await waitUntil { faultsB.values.count == 1 }
        #expect(micFaultProcessed)
        #expect(faultsB.values.first?.0 == .microphone)
        #expect(faultsB.values.first?.1.reason == .permissionRevoked)
        #expect(factoryB.micBackend.stopCount == 1)
        #expect(factoryB.cameraBackend.stopCount == 0)

        for i in 0..<4 {
            factoryB.cameraBackend.emit(.videoFrame(
                pixelBuffer: try makePixelBuffer(rgb: (60, 160, UInt8(80 + i * 30))),
                presentationTime: CMTime(value: 400_150 + Int64(i * 33), timescale: 1000),
                duration: CMTime(value: 1, timescale: 30)
            ))
        }

        clockB.set(CMTime(value: 400_350, timescale: 1000))
        let sessionB = try await controllerB.stop()
        #expect(sessionB.status == .interrupted)
        #expect(sessionB.streams.microphone?.status == .interrupted)
        #expect(sessionB.streams.microphone?.interruption?.reason == .permissionRevoked)
        #expect(sessionB.streams.camera?.status == .completed)

        let verifiedB = try await RecordCaptureWriter.verifyTakePlayability(at: takeDirB)
        #expect(verifiedB[.camera]?.isVerifiedPlayable == true)
        #expect(verifiedB[.microphone]?.isVerifiedPlayable == true)

        // 5c. Faulted camera whose stop() stalls past operationTimeout MUST NOT poison controller.stop()
        // or abandon the surviving microphone stream.
        let stalledCamGate = UncooperativeGate()
        defer { stalledCamGate.releaseAll() }
        let stalledCamBackend = SyntheticStreamBackend(
            streamKind: .camera,
            metadata: RecordDeviceMetadata(deviceID: "stalled-cam", displayName: "Stalled Camera"),
            stopBehavior: {
                await stalledCamGate.waitIgnoringCancellation()
            }
        )
        let survivingMicBackend = SyntheticStreamBackend(
            streamKind: .microphone,
            metadata: RecordDeviceMetadata(deviceID: "surviving-mic", displayName: "Surviving Mic")
        )
        let clockC = StubHostClock(CMTime(value: 450, timescale: 1))
        let faultsC = ThreadSafeRecorder<(RecordStreamKind, RecordInterruption)>()
        let controllerC = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: SyntheticBackendFactory(cameraBackend: stalledCamBackend, micBackend: survivingMicBackend),
            hostClock: clockC
        )
        try await controllerC.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("FaultedStalledCam", isDirectory: true),
                name: "Faulted Stalled Cam",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                operationTimeout: .milliseconds(250)
            ),
            onStreamFault: { kind, interruption in
                faultsC.append((kind, interruption))
            }
        )
        let takeDirC = try #require(await controllerC.activeTakeDirectory())

        stalledCamBackend.emit(.videoFrame(
            pixelBuffer: try makePixelBuffer(rgb: (120, 180, 90)),
            presentationTime: CMTime(value: 450_050, timescale: 1000),
            duration: CMTime(value: 1, timescale: 30)
        ))
        survivingMicBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 0, amplitude: 0.3),
            presentationTime: CMTime(value: 450_050, timescale: 1000)
        ))

        stalledCamBackend.emit(.fault(
            reason: .deviceDisconnected,
            hostTime: CMTime(value: 450_120, timescale: 1000),
            detail: "Camera disconnected and driver stop hung"
        ))
        let stalledFaultObserved = await waitUntil(timeout: .seconds(3)) { faultsC.values.count == 1 }
        #expect(stalledFaultObserved)
        #expect(faultsC.values.first?.0 == .camera)
        #expect(faultsC.values.first?.1.reason == .deviceDisconnected)
        #expect(stalledCamBackend.stopCount == 1)

        // Surviving microphone keeps recording after camera disconnect + hung camera stop.
        survivingMicBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 4800, amplitude: 0.3),
            presentationTime: CMTime(value: 450_150, timescale: 1000)
        ))
        survivingMicBackend.emit(.audioBuffer(
            buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: 9600, amplitude: 0.3),
            presentationTime: CMTime(value: 450_250, timescale: 1000)
        ))

        clockC.set(CMTime(value: 450_400, timescale: 1000))
        let sessionC = try await controllerC.stop()
        #expect(sessionC.status == .interrupted)
        #expect(sessionC.streams.camera?.status == .interrupted)
        #expect(sessionC.streams.camera?.interruption?.reason == .deviceDisconnected)
        #expect(sessionC.streams.microphone?.status == .completed)
        #expect(sessionC.streams.microphone?.writerOutcome == .finalized)
        #expect(stalledCamBackend.stopCount == 1)
        #expect(survivingMicBackend.stopCount == 1)

        let verifiedC = try await RecordCaptureWriter.verifyTakePlayability(at: takeDirC)
        #expect(verifiedC[.microphone]?.codecPlayability == .playable)
        #expect(verifiedC[.microphone]?.isVerifiedPlayable == true)
        let ownerC = try RecordTakeOwner.openExisting(at: takeDirC)
        ownerC.close()
    }

    // MARK: - 6. Cancellation, Timeout Bounds, & Take Ownership Release

    @Test func cancellationAndTeardownStopBackendsPromptlyAndReleaseTakeOwnership() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // 6a. Idempotent stop() releases RecordTakeOwner immediately.
        let factory1 = SyntheticBackendFactory()
        let clock1 = StubHostClock(CMTime(value: 500, timescale: 1))
        let controller1 = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized),
            backendFactory: factory1,
            hostClock: clock1
        )
        try await controller1.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("IdempotentStop", isDirectory: true),
                name: "Idempotent Stop",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30)
            )
        )
        let takeDir1 = try #require(await controller1.activeTakeDirectory())
        factory1.cameraBackend.emit(.videoFrame(
            pixelBuffer: try makePixelBuffer(),
            presentationTime: CMTime(value: 500_050, timescale: 1000)
        ))
        clock1.set(CMTime(value: 500_150, timescale: 1000))
        let firstResult = try await controller1.stop()
        let secondResult = try await controller1.stop()
        #expect(firstResult == secondResult)
        #expect(factory1.cameraBackend.stopCount == 1)
        let owner1 = try RecordTakeOwner.openExisting(at: takeDir1)
        owner1.close()

        // 6b. Idempotent cancel() stops backends and releases RecordTakeOwner immediately.
        let factory2 = SyntheticBackendFactory()
        let controller2 = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: factory2,
            hostClock: StubHostClock(CMTime(value: 600, timescale: 1))
        )
        try await controller2.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("IdempotentCancel", isDirectory: true),
                name: "Idempotent Cancel",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )
        let takeDir2 = try #require(await controller2.activeTakeDirectory())
        await controller2.cancel()
        await controller2.cancel()
        #expect(await controller2.currentState() == .cancelled)
        #expect(factory2.cameraBackend.stopCount == 1)
        #expect(factory2.micBackend.stopCount == 1)
        let owner2 = try RecordTakeOwner.openExisting(at: takeDir2)
        owner2.close()

        // 6c. Uncooperative stalled backend during prepare() times out promptly with zero take created.
        let stalledPrepareGate = UncooperativeGate()
        defer { stalledPrepareGate.releaseAll() }
        let stalledPrepareBackend = SyntheticStreamBackend(
            streamKind: .camera,
            prepareBehavior: {
                // Intentionally ignore Swift task cancellation to simulate a hung driver call.
                await stalledPrepareGate.waitIgnoringCancellation()
            }
        )
        let stalledPrepareDir = scratch.appendingPathComponent("StalledPrepare", isDirectory: true)
        let stalledPrepareController = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized),
            backendFactory: SyntheticBackendFactory(cameraBackend: stalledPrepareBackend),
            hostClock: StubHostClock(CMTime(value: 700, timescale: 1))
        )
        let monotonic = ContinuousClock()
        let prepareStart = monotonic.now
        do {
            try await stalledPrepareController.start(
                configuration: RecordAVCaptureConfiguration(
                    sessionDirectory: stalledPrepareDir,
                    name: "Stalled Prepare",
                    clockKind: .syntheticMonotonic,
                    camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                    operationTimeout: .milliseconds(250)
                )
            )
            Issue.record("Expected stalled prepare() to time out.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .backendTimedOut(operation: "prepareBackend", stream: .camera))
        }
        #expect(prepareStart.duration(to: monotonic.now) < .seconds(3))
        #expect(!FileManager.default.fileExists(atPath: stalledPrepareDir.path))
        #expect(await stalledPrepareController.currentState() == .idle)

        // 6d. Uncooperative stalled backend during stop() times out promptly AND STILL releases RecordTakeOwner!
        let stalledStopGate = UncooperativeGate()
        defer { stalledStopGate.releaseAll() }
        let stalledStopBackend = SyntheticStreamBackend(
            streamKind: .camera,
            stopBehavior: {
                // Intentionally ignore Swift task cancellation to simulate hung AVCaptureSession.stopRunning().
                await stalledStopGate.waitIgnoringCancellation()
            }
        )
        let stalledStopController = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized),
            backendFactory: SyntheticBackendFactory(cameraBackend: stalledStopBackend),
            hostClock: StubHostClock(CMTime(value: 800, timescale: 1))
        )
        try await stalledStopController.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("StalledStop", isDirectory: true),
                name: "Stalled Stop",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                operationTimeout: .milliseconds(250)
            )
        )
        let takeDir4 = try #require(await stalledStopController.activeTakeDirectory())
        let stopStart = monotonic.now
        do {
            _ = try await stalledStopController.stop()
            Issue.record("Expected stalled stop() to time out.")
        } catch let error as RecordCaptureAdapterError {
            #expect(error == .backendTimedOut(operation: "stopBackend", stream: .camera))
        }
        #expect(stopStart.duration(to: monotonic.now) < .seconds(3))
        #expect(await stalledStopController.currentState() == .cancelled)
        // Exclusive take lock MUST be released even when stop() timed out!
        let owner4 = try RecordTakeOwner.openExisting(at: takeDir4)
        owner4.close()

        // 6e. Parent task cancellation during start() rolls back already-prepared backend cleanly.
        let (enteredStream, enteredContinuation) = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let normalCam = SyntheticStreamBackend(streamKind: .camera)
        let waitingMic = SyntheticStreamBackend(
            streamKind: .microphone,
            prepareBehavior: {
                enteredContinuation.yield(true)
                enteredContinuation.finish()
                try await Task.sleep(for: .seconds(10))
            }
        )
        let cancelDir = scratch.appendingPathComponent("ParentCancelStart", isDirectory: true)
        let cancelController = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: SyntheticBackendFactory(cameraBackend: normalCam, micBackend: waitingMic),
            hostClock: StubHostClock(CMTime(value: 900, timescale: 1))
        )
        let startTask = Task {
            try await cancelController.start(
                configuration: RecordAVCaptureConfiguration(
                    sessionDirectory: cancelDir,
                    name: "Parent Cancel",
                    clockKind: .syntheticMonotonic,
                    camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                    microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                    operationTimeout: .seconds(5)
                )
            )
        }
        var enteredIter = enteredStream.makeAsyncIterator()
        #expect(await enteredIter.next() == true)
        let cancelStart = monotonic.now
        startTask.cancel()
        do {
            try await startTask.value
            Issue.record("Expected parent cancellation during start() to throw CancellationError.")
        } catch is CancellationError {
            // Expected.
        }
        #expect(cancelStart.duration(to: monotonic.now) < .seconds(3))
        #expect(normalCam.stopCount == 1)
        #expect(!FileManager.default.fileExists(atPath: cancelDir.path))
        #expect(await cancelController.currentState() == .idle)

        // 6f. Dropping active controller without stop()/stopMonitoring()/cancel() triggers deinit cleanup,
        // stopping active backends and releasing RecordTakeOwner promptly.
        let deinitRecCam = SyntheticStreamBackend(streamKind: .camera)
        let deinitRecMic = SyntheticStreamBackend(streamKind: .microphone)
        let startAndDropRecording: () async throws -> URL = { [self] in
            let droppedController = RecordAVCaptureController(
                authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
                backendFactory: SyntheticBackendFactory(cameraBackend: deinitRecCam, micBackend: deinitRecMic),
                hostClock: StubHostClock(CMTime(value: 950, timescale: 1))
            )
            try await droppedController.start(
                configuration: RecordAVCaptureConfiguration(
                    sessionDirectory: scratch.appendingPathComponent("DeinitRecording", isDirectory: true),
                    name: "Deinit Recording",
                    clockKind: .syntheticMonotonic,
                    camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight),
                    microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                    operationTimeout: .seconds(2)
                )
            )
            let takeDir = try #require(await droppedController.activeTakeDirectory())
            deinitRecCam.emit(.videoFrame(
                pixelBuffer: try makePixelBuffer(),
                presentationTime: CMTime(value: 950_050, timescale: 1000)
            ))
            return takeDir
        }
        let deinitTakeDir = try await startAndDropRecording()
        let recCleanedUp = await waitUntil(timeout: .seconds(2)) {
            guard deinitRecCam.stopCount == 1, deinitRecMic.stopCount == 1 else {
                return false
            }
            if let owner = try? RecordTakeOwner.openExisting(at: deinitTakeDir) {
                owner.close()
                return true
            }
            return false
        }
        #expect(recCleanedUp)
        #expect(deinitRecCam.stopCount == 1)
        #expect(deinitRecMic.stopCount == 1)
        let deinitOwner = try RecordTakeOwner.openExisting(at: deinitTakeDir)
        deinitOwner.close()

        let deinitMonitorMic = SyntheticStreamBackend(streamKind: .microphone)
        let startAndDropMonitoring: () async throws -> Void = {
            let droppedMonitor = RecordAVCaptureController(
                authorizer: StubAuthorizer(microphone: .authorized),
                backendFactory: SyntheticBackendFactory(micBackend: deinitMonitorMic),
                hostClock: StubHostClock(CMTime(value: 960, timescale: 1))
            )
            try await droppedMonitor.startMonitoring(
                configuration: RecordAVMonitorConfiguration(
                    microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1),
                    operationTimeout: .seconds(2)
                )
            )
        }
        try await startAndDropMonitoring()
        let monitorCleanedUp = await waitUntil(timeout: .seconds(2)) {
            deinitMonitorMic.stopCount == 1
        }
        #expect(monitorCleanedUp)
        #expect(deinitMonitorMic.stopCount == 1)
    }

    // MARK: - 7. Shared Audio Buffer Extractor (>2ch Layouts & Retained BlockBuffer Safety)

    @Test func audioBufferExtractorHandlesFourChannelExplicitAndDiscreteFallbackLayouts() throws {
        let frameCount = 8
        let channels = 4

        func makeFourChannelSampleBuffer(
            interleaved: Bool,
            channelLayoutTag: AudioChannelLayoutTag?
        ) throws -> (CMSampleBuffer, [[Float]]) {
            var perChannel: [[Float]] = Array(repeating: Array(repeating: 0, count: frameCount), count: channels)
            for ch in 0..<channels {
                for frame in 0..<frameCount {
                    perChannel[ch][frame] = Float(ch + 1) * 0.1 + Float(frame) * 0.01
                }
            }

            let formatFlags: AudioFormatFlags = interleaved
                ? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked)
                : (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved)
            let bytesPerFrame = UInt32(MemoryLayout<Float>.size * (interleaved ? channels : 1))
            var asbd = AudioStreamBasicDescription(
                mSampleRate: 48_000,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: formatFlags,
                mBytesPerPacket: bytesPerFrame,
                mFramesPerPacket: 1,
                mBytesPerFrame: bytesPerFrame,
                mChannelsPerFrame: UInt32(channels),
                mBitsPerChannel: 32,
                mReserved: 0
            )

            var formatDescription: CMAudioFormatDescription?
            let fmtStatus: OSStatus
            if let tag = channelLayoutTag {
                var layout = AudioChannelLayout()
                layout.mChannelLayoutTag = tag
                layout.mChannelBitmap = AudioChannelBitmap(rawValue: 0)
                layout.mNumberChannelDescriptions = 0
                fmtStatus = CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: &asbd,
                    layoutSize: MemoryLayout<AudioChannelLayout>.size,
                    layout: &layout,
                    magicCookieSize: 0,
                    magicCookie: nil,
                    extensions: nil,
                    formatDescriptionOut: &formatDescription
                )
            } else {
                fmtStatus = CMAudioFormatDescriptionCreate(
                    allocator: kCFAllocatorDefault,
                    asbd: &asbd,
                    layoutSize: 0,
                    layout: nil,
                    magicCookieSize: 0,
                    magicCookie: nil,
                    extensions: nil,
                    formatDescriptionOut: &formatDescription
                )
            }
            try #require(fmtStatus == noErr)
            let desc = try #require(formatDescription)

            var rawSamples: [Float] = []
            rawSamples.reserveCapacity(frameCount * channels)
            if interleaved {
                for frame in 0..<frameCount {
                    for ch in 0..<channels {
                        rawSamples.append(perChannel[ch][frame])
                    }
                }
            } else {
                for ch in 0..<channels {
                    rawSamples.append(contentsOf: perChannel[ch])
                }
            }

            let byteCount = rawSamples.count * MemoryLayout<Float>.size
            var blockBuffer: CMBlockBuffer?
            let bbStatus = CMBlockBufferCreateWithMemoryBlock(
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
            try #require(bbStatus == kCMBlockBufferNoErr)
            let block = try #require(blockBuffer)
            let replaceStatus = rawSamples.withUnsafeBytes { bytes in
                CMBlockBufferReplaceDataBytes(
                    with: bytes.baseAddress!,
                    blockBuffer: block,
                    offsetIntoDestination: 0,
                    dataLength: byteCount
                )
            }
            try #require(replaceStatus == kCMBlockBufferNoErr)

            var sampleBuffer: CMSampleBuffer?
            let sbStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: block,
                formatDescription: desc,
                sampleCount: frameCount,
                presentationTimeStamp: CMTime(value: 100, timescale: 1),
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            )
            try #require(sbStatus == noErr)
            return (try #require(sampleBuffer), perChannel)
        }

        // 7a. 4-channel interleaved with nil embedded layout -> discrete fallback (kAudioChannelLayoutTag_DiscreteInOrder | 4).
        let (nilLayoutInterleavedSB, expectedInterleaved) = try makeFourChannelSampleBuffer(
            interleaved: true,
            channelLayoutTag: nil
        )
        let copiedNilInterleaved = try RecordAudioBufferExtractor.copyAudioPCMBuffer(
            from: nilLayoutInterleavedSB,
            stream: .microphone
        )
        #expect(copiedNilInterleaved.frameLength == AVAudioFrameCount(frameCount))
        #expect(copiedNilInterleaved.format.channelCount == 4)
        #expect(copiedNilInterleaved.format.isInterleaved == true)
        #expect(copiedNilInterleaved.format.channelLayout?.layoutTag == (kAudioChannelLayoutTag_DiscreteInOrder | 4))
        let interleavedPtr = try #require(
            UnsafeMutableAudioBufferListPointer(copiedNilInterleaved.mutableAudioBufferList)[0].mData
        ).assumingMemoryBound(to: Float.self)
        for frame in 0..<frameCount {
            for ch in 0..<channels {
                #expect(abs(interleavedPtr[frame * channels + ch] - expectedInterleaved[ch][frame]) < 1e-6)
            }
        }

        // 7b. 4-channel planar with nil embedded layout -> discrete fallback.
        let (nilLayoutPlanarSB, expectedPlanar) = try makeFourChannelSampleBuffer(
            interleaved: false,
            channelLayoutTag: nil
        )
        let copiedNilPlanar = try AVFoundationMicrophoneCaptureBackend.copyAudioPCMBuffer(from: nilLayoutPlanarSB)
        #expect(copiedNilPlanar.frameLength == AVAudioFrameCount(frameCount))
        #expect(copiedNilPlanar.format.channelCount == 4)
        #expect(copiedNilPlanar.format.isInterleaved == false)
        #expect(copiedNilPlanar.format.channelLayout?.layoutTag == (kAudioChannelLayoutTag_DiscreteInOrder | 4))
        let planarData = try #require(copiedNilPlanar.floatChannelData)
        for ch in 0..<channels {
            for frame in 0..<frameCount {
                #expect(abs(planarData[ch][frame] - expectedPlanar[ch][frame]) < 1e-6)
            }
        }

        // 7c. 4-channel interleaved with explicit embedded channel layout (Quadraphonic).
        let (explicitLayoutSB, expectedExplicit) = try makeFourChannelSampleBuffer(
            interleaved: true,
            channelLayoutTag: kAudioChannelLayoutTag_Quadraphonic
        )
        let copiedExplicit = try RecordAudioBufferExtractor.copyAudioPCMBuffer(
            from: explicitLayoutSB,
            stream: .microphone
        )
        #expect(copiedExplicit.frameLength == AVAudioFrameCount(frameCount))
        #expect(copiedExplicit.format.channelCount == 4)
        #expect(copiedExplicit.format.channelLayout?.layoutTag == kAudioChannelLayoutTag_Quadraphonic)
        let explicitPtr = try #require(
            UnsafeMutableAudioBufferListPointer(copiedExplicit.mutableAudioBufferList)[0].mData
        ).assumingMemoryBound(to: Float.self)
        for frame in 0..<frameCount {
            for ch in 0..<channels {
                #expect(abs(explicitPtr[frame * channels + ch] - expectedExplicit[ch][frame]) < 1e-6)
            }
        }

        // 7d. channelLayoutData helper & microphoneAudioSettings AVChannelLayoutKey wiring.
        #expect(RecordAudioBufferExtractor.channelLayoutData(channelCount: 0) == nil)
        #expect(RecordAudioBufferExtractor.channelLayoutData(channelCount: -1) == nil)
        #expect(RecordAudioBufferExtractor.channelLayoutData(channelCount: 70_000) == nil)

        for (ch, expectedTag) in [
            (1, kAudioChannelLayoutTag_Mono),
            (2, kAudioChannelLayoutTag_Stereo),
            (4, kAudioChannelLayoutTag_DiscreteInOrder | 4),
        ] {
            let data = try #require(RecordAudioBufferExtractor.channelLayoutData(channelCount: ch))
            #expect(data.count == MemoryLayout<AudioChannelLayout>.size)
            let decodedTag = data.withUnsafeBytes { raw in
                raw.load(as: AudioChannelLayout.self).mChannelLayoutTag
            }
            #expect(decodedTag == expectedTag)

            let settings = AVFoundationCaptureHelpers.microphoneAudioSettings(sampleRate: 48_000, channels: ch)
            let settingsLayoutData = try #require(settings[AVChannelLayoutKey] as? Data)
            #expect(settingsLayoutData == data)
        }
    }

    @Test func audioBufferExtractorCopiesNon16ByteAlignedAndMultiChunkBlockBufferSafely() throws {
        let channels = 2
        let firstChunkFrames = 5
        let secondChunkFrames = 7
        let totalFrames = firstChunkFrames + secondChunkFrames

        var allSamples: [Float] = []
        allSamples.reserveCapacity(totalFrames * channels)
        for frame in 0..<totalFrames {
            allSamples.append(Float(frame + 1) * 0.05)
            allSamples.append(-Float(frame + 1) * 0.025)
        }

        let firstChunkSamples = Array(allSamples[0..<(firstChunkFrames * channels)])
        let secondChunkSamples = Array(allSamples[(firstChunkFrames * channels)...])

        func makeMisalignedChunkBlock(samples: [Float], leadingPadBytes: Int) throws -> CMBlockBuffer {
            let dataBytes = samples.count * MemoryLayout<Float>.size
            let totalBytes = leadingPadBytes + dataBytes
            var block: CMBlockBuffer?
            let status = CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault,
                memoryBlock: nil,
                blockLength: totalBytes,
                blockAllocator: kCFAllocatorDefault,
                customBlockSource: nil,
                offsetToData: leadingPadBytes,
                dataLength: dataBytes,
                flags: kCMBlockBufferAssureMemoryNowFlag,
                blockBufferOut: &block
            )
            try #require(status == kCMBlockBufferNoErr)
            let created = try #require(block)
            let copyStatus = samples.withUnsafeBytes { raw in
                CMBlockBufferReplaceDataBytes(
                    with: raw.baseAddress!,
                    blockBuffer: created,
                    offsetIntoDestination: 0,
                    dataLength: dataBytes
                )
            }
            try #require(copyStatus == kCMBlockBufferNoErr)
            return created
        }

        let chunk1 = try makeMisalignedChunkBlock(samples: firstChunkSamples, leadingPadBytes: 3)
        let chunk2 = try makeMisalignedChunkBlock(samples: secondChunkSamples, leadingPadBytes: 5)

        var compositeBlock: CMBlockBuffer?
        let emptyStatus = CMBlockBufferCreateEmpty(
            allocator: kCFAllocatorDefault,
            capacity: 2,
            flags: 0,
            blockBufferOut: &compositeBlock
        )
        try #require(emptyStatus == kCMBlockBufferNoErr)
        let composite = try #require(compositeBlock)

        try #require(
            CMBlockBufferAppendBufferReference(
                composite,
                targetBBuf: chunk1,
                offsetToData: 0,
                dataLength: firstChunkSamples.count * MemoryLayout<Float>.size,
                flags: 0
            ) == kCMBlockBufferNoErr
        )
        try #require(
            CMBlockBufferAppendBufferReference(
                composite,
                targetBBuf: chunk2,
                offsetToData: 0,
                dataLength: secondChunkSamples.count * MemoryLayout<Float>.size,
                flags: 0
            ) == kCMBlockBufferNoErr
        )

        let totalByteCount = allSamples.count * MemoryLayout<Float>.size
        // Confirm the composite CMBlockBuffer is non-contiguous so CoreMedia must allocate
        // a brand-new retained CMBlockBuffer for Assure16ByteAlignment.
        #expect(!CMBlockBufferIsRangeContiguous(composite, atOffset: 0, length: totalByteCount))

        var asbd = AudioStreamBasicDescription(
            mSampleRate: 48_000,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(MemoryLayout<Float>.size * channels),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(MemoryLayout<Float>.size * channels),
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var formatDescription: CMAudioFormatDescription?
        try #require(
            CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: 0,
                layout: nil,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDescription
            ) == noErr
        )
        let desc = try #require(formatDescription)

        var sampleBuffer: CMSampleBuffer?
        try #require(
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: composite,
                formatDescription: desc,
                sampleCount: totalFrames,
                presentationTimeStamp: CMTime(value: 200, timescale: 1),
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            ) == noErr
        )
        let sb = try #require(sampleBuffer)

        let copied = try RecordAudioBufferExtractor.copyAudioPCMBuffer(from: sb, stream: .microphone)
        #expect(copied.frameLength == AVAudioFrameCount(totalFrames))
        #expect(copied.format.channelCount == 2)
        let copiedPtr = try #require(
            UnsafeMutableAudioBufferListPointer(copied.mutableAudioBufferList)[0].mData
        ).assumingMemoryBound(to: Float.self)
        for index in 0..<allSamples.count {
            #expect(abs(copiedPtr[index] - allSamples[index]) < 1e-6)
        }
    }

    // MARK: - 8. Live AVFoundation Drift Telemetry (Raw PTS + Preconverted Clock Mapper)

    @Test func liveAVFoundationTimestampMappingPreservesRawPTSAndReportsNonZeroDriftPPM() async throws {
        // 8a. Direct helper + RecordCaptureClockDriftTracker verification at +500 ppm.
        let driftMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 10, timescale: 1),
            hostAnchor: CMTime(value: 500, timescale: 1),
            driftPPM: 500
        )

        var tracker = RecordCaptureClockDriftTracker()
        var lastObservation: RecordCaptureClockDriftObservation?
        for step in 0...4 {
            let rawPTS = CMTime(value: 10_000 + Int64(step * 500), timescale: 1000)
            let timing = try #require(
                AVFoundationCaptureHelpers.makeTimestampMapping(
                    rawPTS: rawPTS,
                    sourceClock: nil,
                    clockMapper: driftMapper
                )
            )
            #expect(timing.rawPresentationTime == rawPTS)
            #expect(timing.hostTime != rawPTS)
            let mappedHost = try timing.clockMapper.convertToHostTime(timing.rawPresentationTime)
            #expect(mappedHost == timing.hostTime)
            if let obs = try tracker.observe(sourceTime: timing.rawPresentationTime, hostTime: mappedHost) {
                lastObservation = obs
            }
        }
        let directObservation = try #require(lastObservation)
        #expect(abs(directObservation.driftPPM - 500.0) < 0.01)
        #expect(abs(directObservation.rateRatio - 1.0005) < 1e-8)

        // 8b. End-to-end RecordAVCaptureController (delegating to RecordLiveCaptureCoordinator)
        // receives delegate-style (presentationTime: rawPTS, clockMapper: RecordPreconvertedClockMapper)
        // events and reports ~ +500 ppm drift for both camera and microphone (not 0.0 ppm).
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        let factory = SyntheticBackendFactory()
        let hostClock = StubHostClock(CMTime(value: 500, timescale: 1))
        let controller = RecordAVCaptureController(
            authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
            backendFactory: factory,
            hostClock: hostClock
        )
        try await controller.start(
            configuration: RecordAVCaptureConfiguration(
                sessionDirectory: scratch.appendingPathComponent("LiveAVDrift", isDirectory: true),
                name: "Live AV Drift",
                clockKind: .syntheticMonotonic,
                camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30),
                microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
            )
        )

        for index in 0..<5 {
            let camRawPTS = CMTime(value: 10_050 + Int64(index * 200), timescale: 1000)
            let camTiming = try #require(
                AVFoundationCaptureHelpers.makeTimestampMapping(
                    rawPTS: camRawPTS,
                    sourceClock: nil,
                    clockMapper: driftMapper
                )
            )
            factory.cameraBackend.emit(.videoFrame(
                pixelBuffer: try makePixelBuffer(rgb: (UInt8(80 + index * 20), 140, 200)),
                presentationTime: camTiming.rawPresentationTime,
                duration: CMTime(value: 1, timescale: 30),
                clockMapper: camTiming.clockMapper
            ))

            let micRawPTS = CMTime(value: 10_050 + Int64(index * 100), timescale: 1000)
            let micTiming = try #require(
                AVFoundationCaptureHelpers.makeTimestampMapping(
                    rawPTS: micRawPTS,
                    sourceClock: nil,
                    clockMapper: driftMapper
                )
            )
            factory.micBackend.emit(.audioBuffer(
                buffer: try makeFloatToneBuffer(frameCount: 4800, startSampleIndex: index * 4800, amplitude: 0.3),
                presentationTime: micTiming.rawPresentationTime,
                clockMapper: micTiming.clockMapper
            ))
        }

        hostClock.set(CMTime(value: 502, timescale: 1))
        let session = try await controller.stop()
        #expect(session.status == .completed)

        let driftSnapshot = await controller.clockDriftSnapshot()
        let cameraDrift = try #require(driftSnapshot.camera?.latestObservation)
        let micDrift = try #require(driftSnapshot.microphone?.latestObservation)
        #expect(abs(cameraDrift.driftPPM - 500.0) < 1.0)
        #expect(abs(micDrift.driftPPM - 500.0) < 1.0)

        // Persisted drift telemetry in session.json matches measured driftPPM & rateRatio.
        let persistedCamPPM = try #require(session.streams.camera?.timing.clockDriftPPM)
        let persistedCamRatio = try #require(session.streams.camera?.timing.clockRateRatio)
        let persistedMicPPM = try #require(session.streams.microphone?.timing.clockDriftPPM)
        let persistedMicRatio = try #require(session.streams.microphone?.timing.clockRateRatio)
        #expect(abs(persistedCamPPM - 500.0) < 1.0)
        #expect(abs(persistedCamRatio - 1.0005) < 1e-6)
        #expect(abs(persistedMicPPM - 500.0) < 1.0)
        #expect(abs(persistedMicRatio - 1.0005) < 1e-6)
    }

    @Test func realisticCrystalDriftSlowAndFastClocksInjectZeroDropoutsAndPersistDriftInSessionJSON() async throws {
        let scratch = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Test both slow source crystal (+500 ppm host-per-source, observedSpan > writtenDuration)
        // and fast source crystal (-500 ppm host-per-source, observedSpan < writtenDuration).
        for (label, driftPPM) in [("SlowCrystal", Int64(500)), ("FastCrystal", Int64(-500))] {
            let factory = SyntheticBackendFactory()
            let hostClock = StubHostClock(CMTime(value: 300, timescale: 1))
            let controller = RecordAVCaptureController(
                authorizer: StubAuthorizer(camera: .authorized, microphone: .authorized),
                backendFactory: factory,
                hostClock: hostClock
            )
            let sessionDir = scratch.appendingPathComponent(label, isDirectory: true)
            try await controller.start(
                configuration: RecordAVCaptureConfiguration(
                    sessionDirectory: sessionDir,
                    name: "Crystal \(label)",
                    clockKind: .syntheticMonotonic,
                    camera: RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, nominalFrameRate: 30),
                    microphone: RecordCaptureAudioConfig(sampleRate: 48_000, channels: 1)
                )
            )
            let takeDir = try #require(await controller.activeTakeDirectory())
            let mapper = try RecordCaptureAffineClockMapper(
                sourceAnchor: CMTime(value: 10, timescale: 1),
                hostAnchor: CMTime(value: 300_050, timescale: 1000),
                driftPPM: driftPPM
            )

            // Emit 6 camera frames and 30 contiguous 100 ms tone buffers (3.0 s of audio).
            for i in 0..<6 {
                factory.cameraBackend.emit(.videoFrame(
                    pixelBuffer: try makePixelBuffer(rgb: (UInt8(50 + i * 30), 120, 180)),
                    presentationTime: CMTime(value: 10_000 + Int64(i * 100), timescale: 1000),
                    duration: CMTime(value: 1, timescale: 30),
                    clockMapper: mapper
                ))
            }
            let bufferCount = 30
            let framesPerBuffer = 4800
            for idx in 0..<bufferCount {
                factory.micBackend.emit(.audioBuffer(
                    buffer: try makeFloatToneBuffer(
                        frameCount: framesPerBuffer,
                        startSampleIndex: idx * framesPerBuffer,
                        frequencyHz: 440,
                        amplitude: 0.4
                    ),
                    presentationTime: CMTime(value: 10_000 + Int64(idx * 100), timescale: 1000),
                    clockMapper: mapper
                ))
            }

            hostClock.set(CMTime(value: 305, timescale: 1))
            let finished = try await controller.stop()
            #expect(finished.status == .completed)

            // Verify zero silence dropouts were injected (exact 30 * 4800 = 144_000 frames,
            // and every 5 ms window across the entire file has continuous tone energy).
            let wavFile = try AVAudioFile(forReading: takeDir.appendingPathComponent("voice.wav"))
            #expect(wavFile.length == Int64(bufferCount * framesPerBuffer))
            let chunkCapacity: AVAudioFrameCount = 4800
            let readBuf = try #require(
                AVAudioPCMBuffer(pcmFormat: wavFile.processingFormat, frameCapacity: chunkCapacity)
            )
            let windowSize = 240 // 5 ms at 48 kHz (>2 full cycles of 440 Hz)
            var minWindowPeak: Float = .greatestFiniteMagnitude
            var totalReadFrames: Int64 = 0
            while wavFile.framePosition < wavFile.length {
                try wavFile.read(into: readBuf, frameCount: chunkCapacity)
                guard readBuf.frameLength > 0 else { break }
                let samples = try #require(readBuf.floatChannelData?[0])
                let count = Int(readBuf.frameLength)
                totalReadFrames += Int64(count)
                var offset = 0
                while offset + windowSize <= count {
                    var peak: Float = 0
                    for j in offset..<(offset + windowSize) {
                        peak = max(peak, abs(samples[j]))
                    }
                    minWindowPeak = min(minWindowPeak, peak)
                    offset += windowSize
                }
            }
            #expect(totalReadFrames == Int64(bufferCount * framesPerBuffer))
            #expect(minWindowPeak > 0.2)

            // Reload session.json from disk and verify exact persisted clockDriftPPM and clockRateRatio.
            let reloaded = try RecordSession.load(fromTakeDirectory: takeDir)
            let expectedPPM = Double(driftPPM)
            let expectedRatio = 1.0 + expectedPPM / 1_000_000.0
            let micPPM = try #require(reloaded.streams.microphone?.timing.clockDriftPPM)
            let micRatio = try #require(reloaded.streams.microphone?.timing.clockRateRatio)
            let camPPM = try #require(reloaded.streams.camera?.timing.clockDriftPPM)
            let camRatio = try #require(reloaded.streams.camera?.timing.clockRateRatio)
            #expect(abs(micPPM - expectedPPM) < 1.0)
            #expect(abs(micRatio - expectedRatio) < 1e-6)
            #expect(abs(camPPM - expectedPPM) < 1.0)
            #expect(abs(camRatio - expectedRatio) < 1e-6)
        }
    }

    // MARK: - 9. Camera Format Scoring, Rotation Normalization & Native 420v Settings

    @Test func cameraFormatScorerPrefersNative420vSmoothFPSOverMJPEGAndPoisonedSD() throws {
        // 1. UVC webcam formats: low-fps MJPEG listed BEFORE 30/60 fps native 420v.
        let uvcCandidates: [RecordCameraFormatCandidate] = [
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCMVideoCodecType_JPEG_OpenDML,
                minFrameRate: 5,
                maxFrameRate: 15
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCMVideoCodecType_JPEG_OpenDML,
                minFrameRate: 15,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_32BGRA,
                minFrameRate: 15,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 5,
                maxFrameRate: 15
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 15,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 30,
                maxFrameRate: 60
            ),
        ]

        // Target 1080p30 picks index 4 or 5 (both native 420v supporting 30 fps; index 5 has 60 fps headroom while supporting 30).
        let idx30 = try #require(RecordCameraFormatScorer.selectBestMatchingFormat(
            from: uvcCandidates,
            targetWidth: 1920,
            targetHeight: 1080,
            targetFrameRate: 30
        ))
        #expect(uvcCandidates[idx30].mediaSubType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(uvcCandidates[idx30].maxFrameRate >= 30)

        // Target 1080p60 picks index 5 (the only 60 fps format).
        let idx60 = try #require(RecordCameraFormatScorer.selectBestMatchingFormat(
            from: uvcCandidates,
            targetWidth: 1920,
            targetHeight: 1080,
            targetFrameRate: 60
        ))
        #expect(idx60 == 5)

        // 2. Native discovery ignores poisoned 480x360 / 640x480 and low-fps MJPEG in favor of 1080p30 420v.
        let discoveryCandidates: [RecordCameraFormatCandidate] = [
            RecordCameraFormatCandidate(
                width: 480,
                height: 360,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 1,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 640,
                height: 480,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 1,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCMVideoCodecType_JPEG_OpenDML,
                minFrameRate: 5,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1280,
                height: 720,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 1,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 1920,
                height: 1080,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 1,
                maxFrameRate: 30
            ),
            RecordCameraFormatCandidate(
                width: 3840,
                height: 2160,
                mediaSubType: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                minFrameRate: 1,
                maxFrameRate: 30
            ),
        ]
        let nativeIdx = try #require(RecordCameraFormatScorer.selectBestNativeFormat(
            from: discoveryCandidates,
            preferredMaxLongEdge: 1920,
            preferredFrameRate: 30
        ))
        #expect(nativeIdx == 4)
        #expect(RecordCameraFormatScorer.selectBestNativeFormat(from: []) == nil)

        // 3. Rotation angle normalization covers 0/90/180/270/-90/360/non-finite.
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: 0) == 0)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: 90) == 90)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: 180) == 180)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: 270) == 270)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: -90) == 270)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: -180) == 180)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: 360) == 0)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: 450) == 90)
        #expect(AVFoundationCaptureHelpers.normalizedRotationDegrees(from: .nan) == 0)

        // 4. cameraVideoSettings requests native YCbCr 420v (NOT 32BGRA) for both native-match and scaled configs.
        let nativeSettings = AVFoundationCaptureHelpers.cameraVideoSettings(
            configWidth: 1920,
            configHeight: 1080,
            activeFormatWidth: 1920,
            activeFormatHeight: 1080
        )
        #expect(nativeSettings[kCVPixelBufferPixelFormatTypeKey as String] as? OSType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(nativeSettings[kCVPixelBufferWidthKey as String] == nil)

        let scaledSettings = AVFoundationCaptureHelpers.cameraVideoSettings(
            configWidth: 1280,
            configHeight: 720,
            activeFormatWidth: 1920,
            activeFormatHeight: 1080
        )
        #expect(scaledSettings[kCVPixelBufferPixelFormatTypeKey as String] as? OSType == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(scaledSettings[kCVPixelBufferWidthKey as String] as? Int == 1280)
        #expect(scaledSettings[kCVPixelBufferHeightKey as String] as? Int == 720)
    }

    @Test func audioBufferExtractorPreserves12ByteTaggedChannelLayout() throws {
        let headerSize = try #require(MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions))
        #expect(headerSize == 12)

        let cases: [(channels: UInt32, tag: AudioChannelLayoutTag)] = [
            (4, kAudioChannelLayoutTag_Quadraphonic),
            (6, kAudioChannelLayoutTag_MPEG_5_1_A),
        ]

        for testCase in cases {
            var asbd = AudioStreamBasicDescription(
                mSampleRate: 48_000,
                mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                mBytesPerPacket: 4,
                mFramesPerPacket: 1,
                mBytesPerFrame: 4,
                mChannelsPerFrame: testCase.channels,
                mBitsPerChannel: 32,
                mReserved: 0
            )

            // Allocate an exact 12-byte CoreMedia tagged AudioChannelLayout (header only, 0 channel descriptions).
            let rawLayout = UnsafeMutableRawPointer.allocate(
                byteCount: headerSize,
                alignment: MemoryLayout<AudioChannelLayout>.alignment
            )
            defer { rawLayout.deallocate() }
            rawLayout.initializeMemory(as: UInt8.self, repeating: 0, count: headerSize)
            rawLayout.storeBytes(of: testCase.tag, toByteOffset: 0, as: AudioChannelLayoutTag.self)
            rawLayout.storeBytes(of: AudioChannelBitmap(rawValue: 0), toByteOffset: 4, as: AudioChannelBitmap.self)
            rawLayout.storeBytes(of: UInt32(0), toByteOffset: 8, as: UInt32.self)
            let layoutPointer = rawLayout.assumingMemoryBound(to: AudioChannelLayout.self)

            var formatDescription: CMAudioFormatDescription?
            let fmtStatus = CMAudioFormatDescriptionCreate(
                allocator: kCFAllocatorDefault,
                asbd: &asbd,
                layoutSize: headerSize,
                layout: layoutPointer,
                magicCookieSize: 0,
                magicCookie: nil,
                extensions: nil,
                formatDescriptionOut: &formatDescription
            )
            #expect(fmtStatus == noErr)
            let audioFormatDesc = try #require(formatDescription)

            var queriedSize = 0
            let queriedPtr = CMAudioFormatDescriptionGetChannelLayout(audioFormatDesc, sizeOut: &queriedSize)
            #expect(queriedPtr != nil)
            #expect(queriedSize == headerSize)

            let sourceLayout = try #require(AVAudioChannelLayout(layoutTag: testCase.tag))
            let sourceFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 48_000,
                interleaved: false,
                channelLayout: sourceLayout
            )
            let frameCount: AVAudioFrameCount = 64
            let sourceBuffer = try #require(AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount))
            sourceBuffer.frameLength = frameCount
            let srcChannels = try #require(sourceBuffer.floatChannelData)
            for ch in 0..<Int(testCase.channels) {
                let marker = Float(ch + 1) * 0.1
                for i in 0..<Int(frameCount) {
                    srcChannels[ch][i] = marker
                }
            }

            var sampleBuffer: CMSampleBuffer?
            let createStatus = CMAudioSampleBufferCreateWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: nil,
                dataReady: false,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: audioFormatDesc,
                sampleCount: Int(frameCount),
                presentationTimeStamp: CMTime(value: 1, timescale: 1),
                packetDescriptions: nil,
                sampleBufferOut: &sampleBuffer
            )
            #expect(createStatus == noErr)
            let cmSample = try #require(sampleBuffer)
            let setDataStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
                cmSample,
                blockBufferAllocator: kCFAllocatorDefault,
                blockBufferMemoryAllocator: kCFAllocatorDefault,
                flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
                bufferList: sourceBuffer.audioBufferList
            )
            #expect(setDataStatus == noErr)

            let extracted = try RecordAudioBufferExtractor.copyAudioPCMBuffer(
                from: cmSample,
                stream: .microphone
            )
            #expect(extracted.frameLength == frameCount)
            #expect(extracted.format.channelCount == testCase.channels)
            #expect(extracted.format.channelLayout?.layoutTag == testCase.tag)
            let discreteTag = kAudioChannelLayoutTag_DiscreteInOrder | testCase.channels
            #expect(extracted.format.channelLayout?.layoutTag != discreteTag)
            let extractedChannels = try #require(extracted.floatChannelData)
            for ch in 0..<Int(testCase.channels) {
                let expected = Float(ch + 1) * 0.1
                #expect(abs(extractedChannels[ch][0] - expected) < 1e-5)
            }
        }
    }
}
