import AVFoundation
import CoreImage
import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)))
struct ViewerPlaybackTests {
    // MARK: Transport

    @Test(.fastTest) func transportUsesNativeRatesOnlyWhereTheItemSupportsThem() {
        let all = PlaybackTransport.Capabilities(fastForward: true, reverse: true, slowReverse: true, fastReverse: true)
        let none = PlaybackTransport.Capabilities.none
        for rate in [0.1, 0.33, 1, 1.5, 2, 3] {
            #expect(PlaybackTransport.choose(rate: rate, capabilities: none) == .native(Float(rate)))
        }
        #expect(PlaybackTransport.choose(rate: 8, capabilities: all) == .native(8))
        #expect(PlaybackTransport.choose(rate: 8, capabilities: none) == .seekLoop(8))
        #expect(PlaybackTransport.choose(rate: -1, capabilities: all) == .native(-1))
        #expect(PlaybackTransport.choose(rate: -0.5, capabilities: all) == .native(-0.5))
        #expect(PlaybackTransport.choose(rate: -4, capabilities: all) == .native(-4))

        // Each reverse band has its own flag.
        var reverseOnly = none
        reverseOnly.reverse = true
        #expect(PlaybackTransport.choose(rate: -1, capabilities: reverseOnly) == .native(-1))
        #expect(PlaybackTransport.choose(rate: -2, capabilities: reverseOnly) == .bufferedReverse(-2))
        #expect(PlaybackTransport.choose(rate: -0.5, capabilities: reverseOnly) == .bufferedReverse(-0.5))
        var fastReverseOnly = none
        fastReverseOnly.fastReverse = true
        #expect(PlaybackTransport.choose(rate: -8, capabilities: fastReverseOnly) == .native(-8))
        #expect(PlaybackTransport.choose(rate: -1, capabilities: fastReverseOnly) == .bufferedReverse(-1))
        #expect(PlaybackTransport.choose(rate: .nan, capabilities: all) == .seekLoop(0))
    }

    // MARK: Surface

    @Test(.fastTest) func surfaceIsHalfFloatWithEDROnlyForHDRSourcesOnHeadroomDisplays() {
        let sdr = ViewerSurface.choose(gpuSupportsFloatSurface: true, potentialHeadroom: 16,
                                       sourceIsHighDynamicRange: false, preference: nil)
        #expect(sdr == ViewerSurface(depth: .float16, extendedDynamicRange: false))
        #expect(sdr.isClamped && !sdr.isDithered)

        let hdr = ViewerSurface.choose(gpuSupportsFloatSurface: true, potentialHeadroom: 16,
                                       sourceIsHighDynamicRange: true, preference: "auto")
        #expect(hdr.extendedDynamicRange && !hdr.isClamped)
        #expect(hdr.colorSpace.name == CGColorSpace.extendedSRGB)

        // No headroom on this display, or the user asked for SDR.
        #expect(!ViewerSurface.choose(gpuSupportsFloatSurface: true, potentialHeadroom: 1,
                                      sourceIsHighDynamicRange: true, preference: nil).extendedDynamicRange)
        #expect(!ViewerSurface.choose(gpuSupportsFloatSurface: true, potentialHeadroom: 16,
                                      sourceIsHighDynamicRange: true, preference: "SDR").extendedDynamicRange)

        // Older GPUs and the explicit fallbacks.
        let legacy = ViewerSurface.choose(gpuSupportsFloatSurface: false, potentialHeadroom: 16,
                                          sourceIsHighDynamicRange: true, preference: nil)
        #expect(legacy == .legacy && legacy.isDithered && legacy.colorSpace.name == CGColorSpace.sRGB)
        #expect(ViewerSurface.choose(gpuSupportsFloatSurface: true, potentialHeadroom: 16,
                                     sourceIsHighDynamicRange: true, preference: "8bit") == .legacy)
        #expect(ViewerSurface.choose(gpuSupportsFloatSurface: true, potentialHeadroom: 16,
                                     sourceIsHighDynamicRange: true, preference: "10bit").depth == .tenBit)
        #expect(ViewerSurface(depth: .tenBit, extendedDynamicRange: true).extendedDynamicRange == false)
    }

    @Test(.fastTest) func hdrSurfaceEligibilityFollowsTheSelectedInput() {
        #expect(!ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: false, input: .display))
        #expect(ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: false, input: .hlg))
        #expect(ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: false, input: .pq))
        #expect(ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: true, input: .display))
        #expect(!ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: true, input: .appleLog))
    }

    @Test(.fastTest) func hdrDetectionReadsTheTrackTransferFunction() throws {
        func description(_ transfer: CFString?) throws -> CMFormatDescription {
            var extensions: [CFString: Any] = [:]
            if let transfer { extensions[kCMFormatDescriptionExtension_TransferFunction] = transfer }
            var format: CMFormatDescription?
            let status = CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC,
                                                        width: 64, height: 36, extensions: extensions as CFDictionary,
                                                        formatDescriptionOut: &format)
            #expect(status == noErr)
            return try #require(format)
        }
        #expect(ViewerSurface.isHighDynamicRange([try description(kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG)]))
        #expect(ViewerSurface.isHighDynamicRange([try description(kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ)]))
        #expect(!ViewerSurface.isHighDynamicRange([try description(kCMFormatDescriptionTransferFunction_ITU_R_709_2)]))
        #expect(!ViewerSurface.isHighDynamicRange([try description(nil)]))
    }

    // MARK: Full-resolution region

    @Test(.fastTest) func fullResolutionIsUsedOnlyWhenAReducedPreviewIsMagnified() {
        let canvas = CGRect(x: 0, y: 0, width: 2400, height: 1600)
        let viewport = CGSize(width: 2000, height: 1200)
        // Fitted, the preview is minified.
        #expect(!ViewerResolution.needsFullResolution(canvas: canvas, previewIsReduced: true, viewport: viewport,
                                                      zoom: 1, pan: .zero))
        // At 2x the preview's pixels are magnified.
        #expect(ViewerResolution.needsFullResolution(canvas: canvas, previewIsReduced: true, viewport: viewport,
                                                     zoom: 2, pan: .zero))
        // A crop magnifies too, at the same zoom.
        #expect(ViewerResolution.needsFullResolution(canvas: CGRect(x: 600, y: 400, width: 600, height: 400),
                                                     previewIsReduced: true, viewport: viewport, zoom: 1, pan: .zero))
        // Previews at full resolution never switch.
        #expect(!ViewerResolution.needsFullResolution(canvas: canvas, previewIsReduced: false, viewport: viewport,
                                                      zoom: 8, pan: .zero))
    }

    @Test(.fastTest) func onlyPreviewScaleRAWIsReduced() {
        let raw = URL(fileURLWithPath: "/clips/a.ARW")
        let jpeg = URL(fileURLWithPath: "/clips/a.jpg")
        let preview = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 2400, height: 1600))
        let small = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 1800, height: 1200))
        #expect(PreviewMedia.RawPreviewCache.isReducedPreview(preview, for: raw))
        #expect(!PreviewMedia.RawPreviewCache.isReducedPreview(small, for: raw))
        #expect(!PreviewMedia.RawPreviewCache.isReducedPreview(preview, for: jpeg))
    }

    // MARK: Reverse buffer

    @Test(.tags(.media), .mediaTest) func reverseBufferWalksBackEveryFrameOnceWithinItsLimits() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyReverse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let clip = directory.appending(path: "frames.mp4")
        try await writeTestVideo(to: clip, frameCount: 30) { index in
            let level = UInt8(index * 8)
            return (level, level, level)
        }
        let asset = AVURLAsset(url: clip)
        let settings = try await GradeEngine.videoPixelSettings(for: asset)

        for (frameLimit, byteLimit) in [(6, ReverseFrameBuffer.defaultByteLimit), (90, 1)] {
            let buffer = try await ReverseFrameBuffer(asset: asset, pixelSettings: settings,
                                                      window: CMTime(value: 1, timescale: 2),
                                                      byteLimit: byteLimit, frameLimit: frameLimit)
            var end: CMTime? = CMTime(value: 1, timescale: 1)
            var times: [CMTime] = []
            var windows = 0
            while let windowEnd = end, windows < 200 {
                let window = try await buffer.window(endingAt: windowEnd)
                #expect(window.frames.count <= frameLimit)
                #expect(window.frames.count <= 1 || window.bytes <= byteLimit)
                #expect(window.frames.allSatisfy { $0.time < windowEnd })
                times += window.frames.map(\.time)
                end = window.nextEnd
                windows += 1
            }
            #expect(times.count == 30, "limits \(frameLimit) frames, \(byteLimit) bytes")
            #expect(zip(times, times.dropFirst()).allSatisfy { $0 > $1 }, "frames must run strictly backwards")
            #expect(times.first == CMTime(value: 29, timescale: 30))
            #expect(times.last == .zero)
        }
    }
}
