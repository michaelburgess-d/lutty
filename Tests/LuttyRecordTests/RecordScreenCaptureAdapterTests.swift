import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RecordScreenCaptureAdapterTests {
    private static let frameWidth = 64
    private static let frameHeight = 36

    // MARK: - Synthetic Test Doubles & Buffer Builders

    private final class StubAuthorizer: RecordCapturePermissionAuthorizer, @unchecked Sendable {
        private let lock = NSLock()
        private let status: RecordCaptureAuthorizationStatus
        private var _statusChecks = 0
        private var _requestCalls = 0

        init(screenStatus: RecordCaptureAuthorizationStatus) {
            self.status = screenStatus
        }

        var statusChecks: Int {
            lock.lock()
            defer { lock.unlock() }
            return _statusChecks
        }

        var requestCalls: Int {
            lock.lock()
            defer { lock.unlock() }
            return _requestCalls
        }

        func authorizationStatus(for stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
            lock.lock()
            _statusChecks += 1
            lock.unlock()
            return stream == .screen ? status : .authorized
        }

        func requestAccess(for stream: RecordStreamKind) async -> Bool {
            lock.withLock {
                _requestCalls += 1
            }
            return false
        }
    }

    private func makePixelBuffer(
        width: Int = RecordScreenCaptureAdapterTests.frameWidth,
        height: Int = RecordScreenCaptureAdapterTests.frameHeight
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
        return try #require(pixelBuffer)
    }

    private func makeVideoSampleBuffer(
        pixelBuffer: CVPixelBuffer?,
        presentationTime: CMTime,
        frameStatus: SCFrameStatus?,
        displayTimeTicks: UInt64? = nil,
        omitAttachmentDictionary: Bool = false
    ) throws -> CMSampleBuffer {
        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )

        if let pixelBuffer {
            var formatDescription: CMVideoFormatDescription?
            let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescriptionOut: &formatDescription
            )
            try #require(fmtStatus == noErr)
            let desc = try #require(formatDescription)
            let status = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: pixelBuffer,
                formatDescription: desc,
                sampleTiming: &timing,
                sampleBufferOut: &sampleBuffer
            )
            try #require(status == noErr)
        } else {
            // Create a valid CMSampleBuffer with zero image buffer (e.g., idle/blank status frame).
            var sampleSize = 0
            let status = CMSampleBufferCreate(
                allocator: kCFAllocatorDefault,
                dataBuffer: nil,
                dataReady: true,
                makeDataReadyCallback: nil,
                refcon: nil,
                formatDescription: nil,
                sampleCount: 1,
                sampleTimingEntryCount: 1,
                sampleTimingArray: &timing,
                sampleSizeEntryCount: 1,
                sampleSizeArray: &sampleSize,
                sampleBufferOut: &sampleBuffer
            )
            try #require(status == noErr)
        }

        let sb = try #require(sampleBuffer)
        if !omitAttachmentDictionary {
            if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
                let rawDict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
                if let frameStatus {
                    let key = Unmanaged.passUnretained(SCStreamFrameInfo.status.rawValue as CFString).toOpaque()
                    let value = Unmanaged.passRetained(NSNumber(value: frameStatus.rawValue)).toOpaque()
                    CFDictionarySetValue(rawDict, key, value)
                    Unmanaged<NSNumber>.fromOpaque(value).release()
                }
                if let displayTimeTicks {
                    let key = Unmanaged.passUnretained(SCStreamFrameInfo.displayTime.rawValue as CFString).toOpaque()
                    let value = Unmanaged.passRetained(NSNumber(value: displayTimeTicks)).toOpaque()
                    CFDictionarySetValue(rawDict, key, value)
                    Unmanaged<NSNumber>.fromOpaque(value).release()
                }
            }
        }
        return sb
    }

    private func makeAudioSampleBuffer(
        from buffer: AVAudioPCMBuffer,
        presentationTime: CMTime
    ) throws -> CMSampleBuffer {
        var asbd = buffer.format.streamDescription.pointee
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

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMAudioSampleBufferCreateWithPacketDescriptions(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: desc,
            sampleCount: Int(buffer.frameLength),
            presentationTimeStamp: presentationTime,
            packetDescriptions: nil,
            sampleBufferOut: &sampleBuffer
        )
        try #require(createStatus == noErr)
        let sb = try #require(sampleBuffer)

        let setStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sb,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            bufferList: buffer.audioBufferList
        )
        try #require(setStatus == noErr)
        return sb
    }

    // MARK: - Sizing Tests

    @Test func evenDimension4KCapSizingHandlesRetinaPortraitOddTinyAndInvalidInputs() throws {
        // 5K Retina (2560x1440 @ 2x -> 5120x2880) capped at 4K (3840).
        let fiveKCapped = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 2560,
            sourceHeightPoints: 1440,
            pointPixelScale: 2.0,
            maxLongEdgePixels: 3840
        )
        #expect(fiveKCapped == RecordScreenPixelSize(width: 3840, height: 2160))

        // 6K Pro Display XDR (3008x1692 @ 2x -> 6016x3384) capped at 4K (3840).
        let sixKCapped = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 3008,
            sourceHeightPoints: 1692,
            pointPixelScale: 2.0,
            maxLongEdgePixels: 3840
        )
        #expect(sixKCapped == RecordScreenPixelSize(width: 3840, height: 2160))

        // Portrait 5K (1440x2560 @ 2x -> 2880x5120) capped at 4K on long edge -> 2160x3840.
        let portrait = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 1440,
            sourceHeightPoints: 2560,
            pointPixelScale: 2.0,
            maxLongEdgePixels: 3840
        )
        #expect(portrait == RecordScreenPixelSize(width: 2160, height: 3840))

        // Full Retina (no cap): 5K preserves native 5120x2880.
        let fullRetina = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 2560,
            sourceHeightPoints: 1440,
            pointPixelScale: 2.0,
            maxLongEdgePixels: nil
        )
        #expect(fullRetina == RecordScreenPixelSize(width: 5120, height: 2880))

        // Odd logical dimensions round to even dimensions and honor odd cap (rounded down to even).
        let oddUncapped = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 1201,
            sourceHeightPoints: 803,
            pointPixelScale: 1.0,
            maxLongEdgePixels: nil
        )
        #expect(oddUncapped.width % 2 == 0 && oddUncapped.height % 2 == 0)
        #expect(abs(oddUncapped.width - 1201) <= 1)
        #expect(abs(oddUncapped.height - 803) <= 1)

        let oddCapped = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 2001,
            sourceHeightPoints: 1003,
            pointPixelScale: 1.0,
            maxLongEdgePixels: 1001
        )
        #expect(oddCapped.width % 2 == 0 && oddCapped.height % 2 == 0)
        #expect(oddCapped.width <= 1000 && oddCapped.height <= 1000)

        // Tiny 1x1 clamps to minimum 2x2 even dimensions.
        let tiny = try RecordScreenCaptureSizing.resolvedPixelSize(
            sourceWidthPoints: 1,
            sourceHeightPoints: 1,
            pointPixelScale: 1.0,
            maxLongEdgePixels: 3840
        )
        #expect(tiny == RecordScreenPixelSize(width: 2, height: 2))

        // Invalid dimensions, scale, or cap throw invalidConfiguration.
        let invalidCases: [(Double, Double, Double, Int?)] = [
            (0, 1080, 1.0, 3840),
            (-1920, 1080, 1.0, 3840),
            (.nan, 1080, 1.0, 3840),
            (1920, .infinity, 1.0, 3840),
            (1920, 1080, 0, 3840),
            (1920, 1080, -2.0, 3840),
            (1920, 1080, 1.0, 0),
            (1920, 1080, 1.0, 1),
        ]
        for (w, h, s, cap) in invalidCases {
            do {
                _ = try RecordScreenCaptureSizing.resolvedPixelSize(
                    sourceWidthPoints: w,
                    sourceHeightPoints: h,
                    pointPixelScale: s,
                    maxLongEdgePixels: cap
                )
                Issue.record("Expected invalid sizing (\(w), \(h), \(s), \(String(describing: cap))) to throw.")
            } catch let error as RecordCaptureAdapterError {
                if case .invalidConfiguration = error {
                    // Expected.
                } else {
                    Issue.record("Expected invalidConfiguration, got \(error).")
                }
            }
        }
    }

    // MARK: - Descriptors & Target Metadata

    @Test func shareableTargetDescriptorsPopulateScreenTargetKindMetadata() {
        let display = RecordScreenDisplayDescriptor(
            displayID: 42,
            widthPoints: 2560,
            heightPoints: 1440,
            pointPixelScale: 2.0,
            isMain: true,
            name: "Studio Display"
        )
        let window = RecordScreenWindowDescriptor(
            windowID: 777,
            title: "Slides.key",
            ownerName: "Keynote",
            ownerBundleIdentifier: "com.apple.iWork.Keynote",
            ownerProcessID: 1234,
            frame: CGRect(x: 0, y: 0, width: 1280, height: 720)
        )
        let app = RecordScreenApplicationDescriptor(
            bundleIdentifier: "com.apple.Safari",
            name: "Safari",
            processID: 5678
        )
        let targets = RecordScreenShareableTargets(
            displays: [display],
            windows: [window],
            applications: [app]
        )

        let displayMeta = targets.deviceMetadata(for: .display(displayID: 42, excludeCurrentProcess: true))
        #expect(displayMeta?.screenTargetKind == .display)
        #expect(displayMeta?.deviceID == "display:42")
        #expect(displayMeta?.displayName == "Studio Display")
        #expect(display.nativePixelSize == RecordScreenPixelSize(width: 5120, height: 2880))

        let windowMeta = targets.deviceMetadata(for: .window(windowID: 777))
        #expect(windowMeta?.screenTargetKind == .window)
        #expect(windowMeta?.deviceID == "window:777")
        #expect(windowMeta?.displayName == "Keynote — Slides.key")

        let appMeta = targets.deviceMetadata(for: .application(bundleIdentifier: "com.apple.Safari", processID: nil, displayID: nil))
        #expect(appMeta?.screenTargetKind == .application)
        #expect(appMeta?.deviceID == "application:com.apple.Safari")
        #expect(appMeta?.displayName == "Safari")

        // Fallback metadata preserves screenTargetKind when target isn't in a pre-fetched snapshot.
        #expect(RecordScreenCaptureTarget.display(displayID: 99).fallbackDeviceMetadata.screenTargetKind == .display)
        #expect(RecordScreenCaptureTarget.window(windowID: 101).fallbackDeviceMetadata.screenTargetKind == .window)
        #expect(RecordScreenCaptureTarget.application(bundleIdentifier: "com.example.App").fallbackDeviceMetadata.screenTargetKind == .application)
    }

    // MARK: - Permission Gating Without TCC

    @Test func discoveryAndBackendRejectUnauthorizedScreenAccessWithoutTriggeringTCC() async throws {
        for status: RecordCaptureAuthorizationStatus in [.notDetermined, .denied, .restricted] {
            let authorizer = StubAuthorizer(screenStatus: status)
            let discovery = SystemRecordScreenTargetDiscovery(authorizer: authorizer, operationTimeout: .seconds(5))
            do {
                _ = try await discovery.discoverTargets()
                Issue.record("Expected discovery to throw permissionDenied for status \(status).")
            } catch let error as RecordCaptureAdapterError {
                #expect(error == .permissionDenied(stream: .screen, status: status))
            }
            #expect(authorizer.statusChecks == 1)
            #expect(authorizer.requestCalls == 0)

            let backendAuthorizer = StubAuthorizer(screenStatus: status)
            let factory = SystemRecordScreenCaptureBackendFactory(authorizer: backendAuthorizer)
            let options = RecordScreenCaptureOptions(target: .display(displayID: 1))
            let videoConfig = RecordCaptureVideoConfig(width: Self.frameWidth, height: Self.frameHeight, isVariableFrameRate: true)
            let backend = try factory.makeScreenBackend(options: options, config: videoConfig)
            do {
                try await backend.prepare { _ in }
                Issue.record("Expected backend.prepare to throw permissionDenied for status \(status).")
            } catch let error as RecordCaptureAdapterError {
                #expect(error == .permissionDenied(stream: .screen, status: status))
            }
            #expect(backendAuthorizer.statusChecks == 1)
            #expect(backendAuthorizer.requestCalls == 0)
        }
    }

    // MARK: - Frame Status Filtering, Clock Mapping & DisplayTime Fallback

    @Test func extractScreenFrameFiltersStatusesMapsClockFallsBackToDisplayTimeAndDropsNonAdvancing() throws {
        let pixelBuffer = try makePixelBuffer()
        let pts1 = CMTime(value: 10_000, timescale: 1000) // 10.000 s
        let pts2 = CMTime(value: 10_250, timescale: 1000) // 10.250 s

        // .started and .complete with pixel buffer are accepted.
        let startedSB = try makeVideoSampleBuffer(pixelBuffer: pixelBuffer, presentationTime: pts1, frameStatus: .started)
        let startedFrame = try #require(RecordScreenCaptureHelpers.extractScreenFrame(
            from: startedSB,
            synchronizationClock: CMClockGetHostTimeClock()
        ))
        #expect(startedFrame.hostNanoseconds == 10_000_000_000)
        #expect(startedFrame.rawPresentationTime == pts1)

        // Custom affine clock mapper (+500 ppm drift, +2.0s offset) preserves rawPTS and returns converted hostTime.
        let affineMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: pts1,
            hostAnchor: CMTime(value: 12_000, timescale: 1000),
            driftPPM: 500
        )
        let completeSB = try makeVideoSampleBuffer(pixelBuffer: pixelBuffer, presentationTime: pts2, frameStatus: .complete)
        let completeFrame = try #require(RecordScreenCaptureHelpers.extractScreenFrame(
            from: completeSB,
            synchronizationClock: nil,
            clockMapper: affineMapper,
            lastAcceptedHostNanoseconds: startedFrame.hostNanoseconds
        ))
        #expect(completeFrame.rawPresentationTime == pts2)
        // 250 ms * 1.0005 = 250.125 ms -> 12.250125 s = 12_250_125_000 ns
        #expect(completeFrame.hostNanoseconds == 12_250_125_000)
        let mappedViaClosure = try completeFrame.clockMapper.convertToHostTime(completeFrame.rawPresentationTime)
        #expect(try RecordClock.normalizeHostTimestamp(mappedViaClosure) == 12_250_125_000)

        // Non-advancing timestamp is silently dropped.
        let nonAdvancing = RecordScreenCaptureHelpers.extractScreenFrame(
            from: completeSB,
            synchronizationClock: nil,
            clockMapper: affineMapper,
            lastAcceptedHostNanoseconds: completeFrame.hostNanoseconds
        )
        #expect(nonAdvancing == nil)

        // Non-media statuses and missing status/attachments/imageBuffer are silently ignored.
        for ignoredStatus: SCFrameStatus in [.idle, .blank, .suspended, .stopped] {
            let sb = try makeVideoSampleBuffer(pixelBuffer: pixelBuffer, presentationTime: pts2, frameStatus: ignoredStatus)
            #expect(RecordScreenCaptureHelpers.extractScreenFrame(from: sb, synchronizationClock: nil) == nil)
        }
        let missingStatusSB = try makeVideoSampleBuffer(pixelBuffer: pixelBuffer, presentationTime: pts2, frameStatus: nil)
        #expect(RecordScreenCaptureHelpers.extractScreenFrame(from: missingStatusSB, synchronizationClock: nil) == nil)

        let noAttachmentsSB = try makeVideoSampleBuffer(
            pixelBuffer: pixelBuffer,
            presentationTime: pts2,
            frameStatus: .complete,
            omitAttachmentDictionary: true
        )
        #expect(RecordScreenCaptureHelpers.extractScreenFrame(from: noAttachmentsSB, synchronizationClock: nil) == nil)

        let noPixelBufferSB = try makeVideoSampleBuffer(pixelBuffer: nil, presentationTime: pts2, frameStatus: .complete)
        #expect(RecordScreenCaptureHelpers.extractScreenFrame(from: noPixelBufferSB, synchronizationClock: nil) == nil)

        // Invalid rawPTS falls back to SCStreamFrameInfo.displayTime Mach ticks via CMClockMakeHostTimeFromSystemUnits.
        let machTicks: UInt64 = 1_000_000_000
        let expectedFallbackHost = CMClockMakeHostTimeFromSystemUnits(machTicks)
        let expectedFallbackNS = try RecordClock.normalizeHostTimestamp(expectedFallbackHost)
        let fallbackSB = try makeVideoSampleBuffer(
            pixelBuffer: pixelBuffer,
            presentationTime: .invalid,
            frameStatus: .complete,
            displayTimeTicks: machTicks
        )
        let fallbackFrame = try #require(RecordScreenCaptureHelpers.extractScreenFrame(
            from: fallbackSB,
            synchronizationClock: nil
        ))
        #expect(fallbackFrame.hostNanoseconds == expectedFallbackNS)
        #expect(fallbackFrame.hostTime == expectedFallbackHost)
    }

    // MARK: - Synchronous Screen Audio Copying

    @Test func extractScreenAudioCopiesInterleavedAndPlanarFormatsWithoutRetainingCMSampleBuffer() throws {
        // 1. Planar Float32 stereo.
        let planarFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let planarSource = try #require(AVAudioPCMBuffer(pcmFormat: planarFormat, frameCapacity: 64))
        planarSource.frameLength = 64
        let planarChannels = try #require(planarSource.floatChannelData)
        for i in 0..<64 {
            planarChannels[0][i] = Float(i) * 0.01
            planarChannels[1][i] = -Float(i) * 0.005
        }
        let pts1 = CMTime(value: 20_000, timescale: 1000)
        let planarSB = try makeAudioSampleBuffer(from: planarSource, presentationTime: pts1)
        let extractedPlanar = try #require(RecordScreenCaptureHelpers.extractScreenAudio(
            from: planarSB,
            synchronizationClock: CMClockGetHostTimeClock()
        ))
        // Mutate original source buffer to verify complete deep copy.
        for i in 0..<64 {
            planarChannels[0][i] = 99.0
            planarChannels[1][i] = -99.0
        }
        #expect(extractedPlanar.hostNanoseconds == 20_000_000_000)
        #expect(extractedPlanar.buffer.frameLength == 64)
        #expect(extractedPlanar.buffer.format.isInterleaved == false)
        let copiedPlanar = try #require(extractedPlanar.buffer.floatChannelData)
        #expect(abs(copiedPlanar[0][10] - 0.10) < 1e-6)
        #expect(abs(copiedPlanar[1][20] - (-0.10)) < 1e-6)

        // Non-advancing audio timestamp is dropped.
        #expect(RecordScreenCaptureHelpers.extractScreenAudio(
            from: planarSB,
            synchronizationClock: CMClockGetHostTimeClock(),
            lastAcceptedHostNanoseconds: extractedPlanar.hostNanoseconds
        ) == nil)

        // 2. Interleaved Float32 stereo with custom clock mapper.
        let interleavedFormat = try #require(AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: true
        ))
        let interleavedSource = try #require(AVAudioPCMBuffer(pcmFormat: interleavedFormat, frameCapacity: 32))
        interleavedSource.frameLength = 32
        let srcList = UnsafeMutableAudioBufferListPointer(interleavedSource.mutableAudioBufferList)
        let srcPtr = try #require(srcList[0].mData).assumingMemoryBound(to: Float.self)
        for i in 0..<32 {
            srcPtr[i * 2] = 0.25
            srcPtr[i * 2 + 1] = -0.50
        }
        let pts2 = CMTime(value: 20_100, timescale: 1000)
        let mapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: pts1,
            hostAnchor: CMTime(value: 25_000, timescale: 1000),
            driftPPM: 0
        )
        let interleavedSB = try makeAudioSampleBuffer(from: interleavedSource, presentationTime: pts2)
        let extractedInterleaved = try #require(RecordScreenCaptureHelpers.extractScreenAudio(
            from: interleavedSB,
            synchronizationClock: nil,
            clockMapper: mapper,
            lastAcceptedHostNanoseconds: extractedPlanar.hostNanoseconds
        ))
        #expect(extractedInterleaved.hostNanoseconds == 25_100_000_000)
        #expect(extractedInterleaved.buffer.frameLength == 32)
        #expect(extractedInterleaved.buffer.format.isInterleaved == true)
        let dstList = UnsafeMutableAudioBufferListPointer(extractedInterleaved.buffer.mutableAudioBufferList)
        let dstPtr = try #require(dstList[0].mData).assumingMemoryBound(to: Float.self)
        #expect(abs(dstPtr[0] - 0.25) < 1e-6)
        #expect(abs(dstPtr[1] - (-0.50)) < 1e-6)

        // 3. Interleaved Int16 mono & planar Int32 stereo.
        let int16Format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 48_000,
            channels: 1,
            interleaved: true
        ))
        let int16Source = try #require(AVAudioPCMBuffer(pcmFormat: int16Format, frameCapacity: 16))
        int16Source.frameLength = 16
        let int16Ptr = try #require(UnsafeMutableAudioBufferListPointer(int16Source.mutableAudioBufferList)[0].mData)
            .assumingMemoryBound(to: Int16.self)
        int16Ptr[5] = 12_345
        let int16SB = try makeAudioSampleBuffer(from: int16Source, presentationTime: CMTime(value: 26_000, timescale: 1000))
        let extractedInt16 = try #require(RecordScreenCaptureHelpers.extractScreenAudio(from: int16SB, synchronizationClock: nil))
        let copiedInt16Ptr = try #require(UnsafeMutableAudioBufferListPointer(extractedInt16.buffer.mutableAudioBufferList)[0].mData)
            .assumingMemoryBound(to: Int16.self)
        #expect(copiedInt16Ptr[5] == 12_345)

        let int32Format = try #require(AVAudioFormat(
            commonFormat: .pcmFormatInt32,
            sampleRate: 48_000,
            channels: 2,
            interleaved: false
        ))
        let int32Source = try #require(AVAudioPCMBuffer(pcmFormat: int32Format, frameCapacity: 16))
        int32Source.frameLength = 16
        let int32Channels = try #require(int32Source.int32ChannelData)
        int32Channels[0][3] = 1_000_000
        int32Channels[1][3] = -2_000_000
        let int32SB = try makeAudioSampleBuffer(from: int32Source, presentationTime: CMTime(value: 27_000, timescale: 1000))
        let extractedInt32 = try #require(RecordScreenCaptureHelpers.extractScreenAudio(from: int32SB, synchronizationClock: nil))
        let copiedInt32 = try #require(extractedInt32.buffer.int32ChannelData)
        #expect(copiedInt32[0][3] == 1_000_000)
        #expect(copiedInt32[1][3] == -2_000_000)
    }

    @Test func copyAudioPCMBufferHandlesFourChannelFallbackAndMultiChunkBlockBuffer() throws {
        // 1. 4-channel interleaved Float32 without embedded channel layout -> discrete fallback.
        let channels = 4
        let frameCount = 6
        var samples: [Float] = []
        samples.reserveCapacity(frameCount * channels)
        for frame in 0..<frameCount {
            for ch in 0..<channels {
                samples.append(Float(ch + 1) * 0.125 + Float(frame) * 0.01)
            }
        }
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

        // Split across two misaligned chunks to force CoreMedia to allocate a fresh retained CMBlockBuffer.
        let splitCount = 2 * channels
        let chunkA = Array(samples[0..<splitCount])
        let chunkB = Array(samples[splitCount...])

        func makeChunk(_ chunk: [Float], pad: Int) throws -> CMBlockBuffer {
            let bytes = chunk.count * MemoryLayout<Float>.size
            var block: CMBlockBuffer?
            try #require(
                CMBlockBufferCreateWithMemoryBlock(
                    allocator: kCFAllocatorDefault,
                    memoryBlock: nil,
                    blockLength: bytes + pad,
                    blockAllocator: kCFAllocatorDefault,
                    customBlockSource: nil,
                    offsetToData: pad,
                    dataLength: bytes,
                    flags: kCMBlockBufferAssureMemoryNowFlag,
                    blockBufferOut: &block
                ) == kCMBlockBufferNoErr
            )
            let created = try #require(block)
            try #require(
                chunk.withUnsafeBytes { raw in
                    CMBlockBufferReplaceDataBytes(
                        with: raw.baseAddress!,
                        blockBuffer: created,
                        offsetIntoDestination: 0,
                        dataLength: bytes
                    )
                } == kCMBlockBufferNoErr
            )
            return created
        }

        let blockA = try makeChunk(chunkA, pad: 1)
        let blockB = try makeChunk(chunkB, pad: 7)
        var composite: CMBlockBuffer?
        try #require(
            CMBlockBufferCreateEmpty(
                allocator: kCFAllocatorDefault,
                capacity: 2,
                flags: 0,
                blockBufferOut: &composite
            ) == kCMBlockBufferNoErr
        )
        let combined = try #require(composite)
        try #require(
            CMBlockBufferAppendBufferReference(
                combined,
                targetBBuf: blockA,
                offsetToData: 0,
                dataLength: chunkA.count * MemoryLayout<Float>.size,
                flags: 0
            ) == kCMBlockBufferNoErr
        )
        try #require(
            CMBlockBufferAppendBufferReference(
                combined,
                targetBBuf: blockB,
                offsetToData: 0,
                dataLength: chunkB.count * MemoryLayout<Float>.size,
                flags: 0
            ) == kCMBlockBufferNoErr
        )
        #expect(!CMBlockBufferIsRangeContiguous(combined, atOffset: 0, length: samples.count * MemoryLayout<Float>.size))

        var sb: CMSampleBuffer?
        try #require(
            CMAudioSampleBufferCreateReadyWithPacketDescriptions(
                allocator: kCFAllocatorDefault,
                dataBuffer: combined,
                formatDescription: desc,
                sampleCount: frameCount,
                presentationTimeStamp: CMTime(value: 30, timescale: 1),
                packetDescriptions: nil,
                sampleBufferOut: &sb
            ) == noErr
        )
        let sampleBuffer = try #require(sb)

        let copied = try RecordScreenCaptureHelpers.copyAudioPCMBuffer(from: sampleBuffer)
        #expect(copied.frameLength == AVAudioFrameCount(frameCount))
        #expect(copied.format.channelCount == 4)
        #expect(copied.format.channelLayout?.layoutTag == (kAudioChannelLayoutTag_DiscreteInOrder | 4))
        let dstPtr = try #require(
            UnsafeMutableAudioBufferListPointer(copied.mutableAudioBufferList)[0].mData
        ).assumingMemoryBound(to: Float.self)
        for i in 0..<samples.count {
            #expect(abs(dstPtr[i] - samples[i]) < 1e-6)
        }
    }

    // MARK: - Exhaustive SCStreamError Mapping

    @Test func mapStreamErrorExhaustivelyCoversSCStreamErrorCodesAndUnknownErrors() {
        let expectedMappings: [(Int, RecordInterruptionReason)] = [
            (-3801, .permissionRevoked),
            (-3802, .captureError),
            (-3803, .permissionRevoked),
            (-3804, .targetClosed),
            (-3805, .targetClosed),
            (-3806, .targetClosed),
            (-3807, .captureError),
            (-3808, .captureError),
            (-3809, .captureError),
            (-3810, .captureError),
            (-3811, .captureError),
            (-3812, .captureError),
            (-3813, .targetClosed),
            (-3814, .targetClosed),
            (-3815, .targetClosed),
            (-3816, .captureError),
            (-3817, .userCancelled),
            (-3818, .captureError),
            (-3819, .captureError),
            (-3820, .captureError),
            (-3821, .captureError), // Raw SCStreamErrorSystemStoppedStream (macOS 15+)
            (-3822, .diskSpaceLow), // Raw SCStreamErrorInsufficientStorage (macOS 27+)
            (-3823, .captureError), // Raw SCStreamErrorNotSupported (macOS 27+)
            (-3999, .captureError), // Unknown future SCStreamError code
        ]

        for (code, expectedReason) in expectedMappings {
            let error = NSError(
                domain: SCStreamErrorDomain,
                code: code,
                userInfo: [NSLocalizedDescriptionKey: "Synthetic SCStream error \(code)"]
            )
            let (reason, detail) = RecordScreenCaptureHelpers.mapStreamError(error)
            #expect(reason == expectedReason, "Expected code \(code) to map to \(expectedReason), got \(reason).")
            #expect(detail.contains("\(code)"))
        }

        let foreignError = NSError(
            domain: "com.lutty.synthetic.other",
            code: -3801,
            userInfo: [NSLocalizedDescriptionKey: "Foreign error"]
        )
        let (foreignReason, foreignDetail) = RecordScreenCaptureHelpers.mapStreamError(foreignError)
        #expect(foreignReason == .captureError)
        #expect(foreignDetail == "Foreign error")
    }

    // MARK: - Stream Configuration (420v / 32BGRA, Capture Resolution, Color Space)

    @Test func makeStreamConfigurationApplies420vForCompressedCodecsBGRAForProResBestResolutionAndOSColorSpace() {
        let videoConfig = RecordCaptureVideoConfig(
            width: 3840,
            height: 2160,
            codec: .hevc,
            colorSpace: .sRGB,
            isVariableFrameRate: true
        )

        // 1. H.264 / HEVC (preferYCbCrPixelFormat = true) -> 420v + Rec.709 matrix + .best captureResolution.
        let ycbcrOptions = RecordScreenCaptureOptions(
            target: .display(displayID: 1),
            frameRate: 60,
            colorSpace: .sRGB,
            preferYCbCrPixelFormat: true
        )
        let ycbcrConfig = RecordScreenCaptureHelpers.makeStreamConfiguration(
            options: ycbcrOptions,
            videoConfig: videoConfig
        )
        #expect(ycbcrConfig.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        #expect(ycbcrConfig.colorMatrix == kCVImageBufferYCbCrMatrix_ITU_R_709_2)
        #expect(ycbcrConfig.captureResolution == .best)
        if #available(macOS 15.0, *) {
            #expect(ycbcrConfig.colorSpaceName == CGColorSpace.sRGB)
        } else {
            #expect(ycbcrConfig.colorSpaceName == CGColorSpace.itur_709)
        }

        // 2. ProRes (preferYCbCrPixelFormat = false) -> 32BGRA + .best captureResolution.
        let proResOptions = RecordScreenCaptureOptions(
            target: .display(displayID: 1),
            frameRate: 30,
            colorSpace: .sRGB,
            preferYCbCrPixelFormat: false
        )
        let proResConfig = RecordScreenCaptureHelpers.makeStreamConfiguration(
            options: proResOptions,
            videoConfig: videoConfig
        )
        #expect(proResConfig.pixelFormat == kCVPixelFormatType_32BGRA)
        #expect(proResConfig.captureResolution == .best)
    }

    // MARK: - Largest-Overlap Display Sizing, Auto-Display App Selection, Excluded Displays & ContentRect Sizing

    @Test func largestOverlapDisplayAutoAppSelectionExcludedDisplaysAndContentRectSizing() throws {
        // Two displays side-by-side:
        // Display 1 (main, 1x): x in [0, 1920), y in [0, 1080)
        // Display 2 (external Retina 2x): x in [1920, 4480), y in [0, 1440)
        let display1Frame = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let display2Frame = CGRect(x: 1920, y: 0, width: 2560, height: 1440)
        let display1 = RecordScreenDisplayDescriptor(
            displayID: 101,
            widthPoints: 1920,
            heightPoints: 1080,
            pointPixelScale: 1.0,
            isMain: true,
            name: "Main 1x",
            frame: display1Frame
        )
        let display2 = RecordScreenDisplayDescriptor(
            displayID: 202,
            widthPoints: 2560,
            heightPoints: 1440,
            pointPixelScale: 2.0,
            isMain: false,
            name: "Studio 2x",
            frame: display2Frame
        )
        let frames: [CGDirectDisplayID: CGRect] = [
            101: display1Frame,
            202: display2Frame,
        ]

        // Window straddles both displays: 200x800 on Display 1 (160,000 pt²) vs 800x800 on Display 2 (640,000 pt²).
        // Must pick Display 2 (2x scale -> 2000x1600), NOT Display 1 (first intersecting)!
        let straddlingWindow = RecordScreenWindowDescriptor(
            windowID: 55,
            title: "Slides",
            ownerName: "Keynote",
            ownerBundleIdentifier: "com.apple.iWork.Keynote",
            ownerProcessID: 4242,
            frame: CGRect(x: 1720, y: 100, width: 1000, height: 800)
        )
        let bestOverlap = try #require(RecordScreenCaptureSizing.displayWithLargestOverlap(
            for: straddlingWindow.frame,
            in: [display1, display2],
            displayFrames: frames
        ))
        #expect(bestOverlap.displayID == 202)

        let windowPixels = try #require(RecordScreenCaptureSizing.nativePixelSize(
            for: straddlingWindow,
            displays: [display1, display2],
            displayFrames: frames
        ))
        #expect(windowPixels == RecordScreenPixelSize(width: 2000, height: 1600))

        // Auto-display selection for an app whose windows live on Display 2 resolves to Display 2.
        let appWindow1 = RecordScreenWindowDescriptor(
            windowID: 88,
            title: "Editor",
            ownerName: "Xcode",
            ownerBundleIdentifier: "com.apple.dt.Xcode",
            ownerProcessID: 9001,
            frame: CGRect(x: 2000, y: 50, width: 1200, height: 900)
        )
        let appWindow2 = RecordScreenWindowDescriptor(
            windowID: 89,
            title: "Small Utility",
            ownerName: "Xcode",
            ownerBundleIdentifier: "com.apple.dt.Xcode",
            ownerProcessID: 9001,
            frame: CGRect(x: 100, y: 100, width: 300, height: 200)
        )
        let autoDisplayID = try #require(RecordScreenCaptureSizing.bestDisplayIDForApplication(
            windows: [appWindow1, appWindow2],
            displays: [display1, display2],
            displayFrames: frames
        ))
        #expect(autoDisplayID == 202)

        // Unified target nativePixelSize resolves `.application(..., displayID: nil)` to Display 2's native 5K size.
        let targets = RecordScreenShareableTargets(
            displays: [display1, display2],
            windows: [straddlingWindow, appWindow1, appWindow2],
            applications: [RecordScreenApplicationDescriptor(bundleIdentifier: "com.apple.dt.Xcode", name: "Xcode", processID: 9001)]
        )
        let appTargetSize = try #require(RecordScreenCaptureSizing.nativePixelSize(
            for: .application(bundleIdentifier: "com.apple.dt.Xcode", processID: nil, displayID: nil),
            in: targets,
            displayFrames: frames
        ))
        #expect(appTargetSize == RecordScreenPixelSize(width: 5120, height: 2880))

        // App with no intersecting windows falls back to main display (101).
        let offscreenWindow = RecordScreenWindowDescriptor(
            windowID: 99,
            ownerBundleIdentifier: "com.example.Ghost",
            frame: CGRect(x: -5000, y: -5000, width: 400, height: 300)
        )
        let fallbackDisplayID = try #require(RecordScreenCaptureSizing.bestDisplayIDForApplication(
            windows: [offscreenWindow],
            displays: [display1, display2],
            displayFrames: frames
        ))
        #expect(fallbackDisplayID == 101)

        // excludedDisplayIDs filtering removes virtual/excluded displays cleanly.
        let filtered = RecordScreenCaptureHelpers.filterDisplays([display1, display2], excluding: [202])
        #expect(filtered.map(\.displayID) == [101])

        // resolvedPixelSize(fromContentRect:pointPixelScale:maxLongEdge:) matches Retina 4K cap & uncapped sizing.
        let rectCapped = try RecordScreenCaptureSizing.resolvedPixelSize(
            fromContentRect: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            pointPixelScale: 2.0,
            maxLongEdge: 3840
        )
        #expect(rectCapped == RecordScreenPixelSize(width: 3840, height: 2160))

        let rectUncapped = try RecordScreenCaptureSizing.resolvedPixelSize(
            fromContentRect: CGRect(x: 0, y: 0, width: 1201, height: 803),
            pointPixelScale: 2.0,
            maxLongEdge: nil
        )
        #expect(rectUncapped == RecordScreenPixelSize(width: 2402, height: 1606))
    }

    // MARK: - Pre-Built SCContentFilter Core Seam Bypasses Legacy TCC Preflight

    @Test func prebuiltFilterBypassesDeniedAndNotDeterminedPermissionAuthorizerAndDerivesSize() async throws {
        for deniedStatus: RecordCaptureAuthorizationStatus in [.denied, .notDetermined] {
            let authorizer = StubAuthorizer(screenStatus: deniedStatus)
            let prebuilt = RecordPrebuiltScreenFilter(
                contentRectOverride: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                pointPixelScaleOverride: 2.0,
                displayName: "Picker Display",
                targetKind: .display
            )
            let options = RecordScreenCaptureOptions(
                target: .display(displayID: 1),
                maxLongEdgePixels: 3840,
                frameRate: 60,
                preferYCbCrPixelFormat: true,
                prebuiltFilter: prebuilt
            )
            let videoConfig = RecordCaptureVideoConfig(
                width: 1920,
                height: 1080,
                codec: .hevc,
                isVariableFrameRate: true
            )

            final class CapturedConfig: @unchecked Sendable {
                private let lock = NSLock()
                private var _width = 0
                private var _height = 0
                private var _pixelFormat: OSType = 0
                private var _resolution: SCCaptureResolutionType = .automatic

                func record(_ scConfig: SCStreamConfiguration) {
                    lock.withLock {
                        _width = scConfig.width
                        _height = scConfig.height
                        _pixelFormat = scConfig.pixelFormat
                        _resolution = scConfig.captureResolution
                    }
                }

                var width: Int { lock.withLock { _width } }
                var height: Int { lock.withLock { _height } }
                var pixelFormat: OSType { lock.withLock { _pixelFormat } }
                var resolution: SCCaptureResolutionType { lock.withLock { _resolution } }
            }

            let captured = CapturedConfig()

            let backend = ScreenCaptureKitStreamBackend(
                options: options,
                config: videoConfig,
                authorizer: authorizer,
                prepareStreamObserverForTesting: { _, scConfig, resolvedSize in
                    captured.record(scConfig)
                    #expect(resolvedSize == RecordScreenPixelSize(width: 3840, height: 2160))
                    return true
                }
            )

            try await backend.prepare { _ in }
            #expect(authorizer.statusChecks == 0)
            #expect(authorizer.requestCalls == 0)
            #expect(backend.resolvedDeviceMetadata == RecordDeviceMetadata(
                deviceID: "picker:display",
                displayName: "Picker Display",
                screenTargetKind: .display
            ))
            #expect(backend.resolvedPixelSize == RecordScreenPixelSize(width: 3840, height: 2160))
            #expect(captured.width == 3840)
            #expect(captured.height == 2160)
            #expect(captured.pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            #expect(captured.resolution == .best)
        }
    }
}
