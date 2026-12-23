import AVFoundation
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord

@Suite(.serialized, .fastTest, .timeLimit(.minutes(1)))
struct RecordScreenCaptureAdapterTests {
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

    @Test func extractScreenFrameFiltersStatusesMapsClockFallsBackToDisplayTimeAndDropsNonAdvancing() throws {
        let pixelBuffer = try CaptureTestKit.makePixelBuffer()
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

        // System sound is mapped to the same clock, and a buffer that doesn't move time on is dropped too.
        let clockMapper = try RecordCaptureAffineClockMapper(
            sourceAnchor: CMTime(value: 20_000, timescale: 1000),
            hostAnchor: CMTime(value: 25_000, timescale: 1000),
            driftPPM: 0
        )
        let tone = try CaptureTestKit.makeToneBuffer(frameCount: 64)
        let expected = (0..<64).map { tone.floatChannelData![1][$0] }
        let soundSB = try CaptureTestKit.makeSampleBuffer(from: tone, at: CMTime(value: 20_100, timescale: 1000))
        let sound = try #require(RecordScreenCaptureHelpers.extractScreenAudio(
            from: soundSB, synchronizationClock: nil, clockMapper: clockMapper
        ))
        #expect(sound.hostNanoseconds == 25_100_000_000)
        #expect(RecordScreenCaptureHelpers.extractScreenAudio(
            from: soundSB, synchronizationClock: nil, clockMapper: clockMapper,
            lastAcceptedHostNanoseconds: sound.hostNanoseconds
        ) == nil)
        // The system reuses its buffers, so the sound must be a copy.
        for frame in 0..<64 { tone.floatChannelData![1][frame] = 99 }
        let copied = try #require(sound.buffer.floatChannelData)
        #expect((0..<64).map { copied[1][$0] } == expected)
    }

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

        // The recorded size keeps the shape, fits the cap, and is even because the codecs need it to be.
        let sizes: [(points: CGSize, scale: Double, cap: Int?, pixels: RecordScreenPixelSize)] = [
            (CGSize(width: 2560, height: 1440), 2, 3840, .init(width: 3840, height: 2160)),
            (CGSize(width: 3008, height: 1692), 2, 3840, .init(width: 3840, height: 2160)),
            (CGSize(width: 1440, height: 2560), 2, 3840, .init(width: 2160, height: 3840)),
            (CGSize(width: 2560, height: 1440), 2, nil, .init(width: 5120, height: 2880)),
            (CGSize(width: 1201, height: 803), 2, nil, .init(width: 2402, height: 1606)),
            (CGSize(width: 1, height: 1), 1, 3840, .init(width: 2, height: 2)),
        ]
        for (points, scale, cap, pixels) in sizes {
            #expect(try RecordScreenCaptureSizing.resolvedPixelSize(
                sourceWidthPoints: points.width, sourceHeightPoints: points.height,
                pointPixelScale: scale, maxLongEdgePixels: cap
            ) == pixels, "\(points) at \(scale)x, cap \(String(describing: cap))")
            #expect(try RecordScreenCaptureSizing.resolvedPixelSize(
                fromContentRect: CGRect(origin: CGPoint(x: 1920, y: 0), size: points),
                pointPixelScale: scale, maxLongEdge: cap
            ) == pixels, "Window of \(points) at \(scale)x, cap \(String(describing: cap))")
        }
        for (width, height, cap) in [(1201.0, 803.0, nil), (2001, 1003, 1001)] as [(Double, Double, Int?)] {
            let odd = try RecordScreenCaptureSizing.resolvedPixelSize(
                sourceWidthPoints: width, sourceHeightPoints: height, pointPixelScale: 1, maxLongEdgePixels: cap
            )
            #expect(odd.width.isMultiple(of: 2) && odd.height.isMultiple(of: 2))
            #expect(odd.width <= cap ?? 1202)
            #expect(abs(Double(odd.width) / Double(odd.height) - width / height) < 0.01)
        }

        let invalid: [(Double, Double, Double, Int?)] = [
            (0, 1080, 1, 3840), (-1920, 1080, 1, 3840), (.nan, 1080, 1, 3840), (1920, .infinity, 1, 3840),
            (1920, 1080, 0, 3840), (1920, 1080, -2, 3840), (1920, 1080, 1, 0), (1920, 1080, 1, 1),
        ]
        for (width, height, scale, cap) in invalid {
            let error = #expect(throws: RecordCaptureAdapterError.self, "\(width) x \(height) at \(scale)x") {
                _ = try RecordScreenCaptureSizing.resolvedPixelSize(
                    sourceWidthPoints: width, sourceHeightPoints: height, pointPixelScale: scale, maxLongEdgePixels: cap
                )
            }
            guard case .invalidConfiguration = error else {
                Issue.record("Expected invalidConfiguration, got \(String(describing: error))")
                continue
            }
        }
    }
}
