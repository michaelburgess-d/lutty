@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO
@preconcurrency import Metal
import QuartzCore
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore
@testable import LuttyComposite

// Plan 80 Stage 0 Spike: Route A (multi-AVPlayer + Core Image/Metal) vs Route B
// (single AVMutableComposition + custom AVVideoCompositing).
//
// Env-gated measurement harness. Never runs in default `fast` or `media` tiers.
// Run via `Scripts/composite_playback.py` or:
//   LUTTY_COMPOSITE_SPIKE=1 LUTTY_NATIVE_DEBUG=1 Scripts/test.sh media --filter CompositePlaybackSpike

// MARK: - Report Schema

struct SpikeHostInfo: Codable, Sendable {
    let model: String
    let cpuCores: Int
    let memoryGB: Double
    let osVersion: String
    let loadBefore: [Double]
    let loadAfter: [Double]
}

struct SpikeCellResult: Codable, Sendable {
    let route: String
    let cell: String
    let width: Int
    let height: Int
    let targetFps: Double
    let videoSourceCount: Int
    let durationSeconds: Double
    let elapsedSeconds: Double
    let expectedFrames: Int
    let presentedVideoFrames: Int
    let presentedTotalFrames: Int
    let timerTicks: Int
    let gpuBackpressureDrops: Int
    let effectiveFps: Double
    let droppedPct: Double
    let cpuMeanPct: Double
    let cpuP95Pct: Double
    let gpuMeanMs: Double?
    let gpuP95Ms: Double?
    let switchLatenciesMs: [Double]
    let switchAssignMs: [Double]
    let switchMeanMs: Double?
    let switchP95Ms: Double?
    let switchesObserved: Int
    let switchesExpected: Int
    let syncSkewMaxMs: Double
    let syncSkewMeanMs: Double
    let masterDriftMaxMs: Double
    let warmupMs: Double
    let timedOut: Bool
    let error: String?
    let passFpsAndDrops: Bool
    let passSwitchLatency: Bool
    let passSyncSkew: Bool
    let pass: Bool
}

struct SpikeParityResult: Codable, Sendable {
    let width: Int
    let height: Int
    let timestampSeconds: Double
    let previewPTS: [String: Double]
    let exportPTS: [String: Double]
    let preEncodeMeanRGB8Delta: Double
    let preEncodeMaxRGB8Delta: Int
    let postEncodeFullMeanRGB8Delta: Double
    let postEncodeFullMaxRGB8Delta: Int
    let postEncodeProbesMeanRGB8Delta: Double
    let postEncodeProbesMaxRGB8Delta: Int
    let passPreEncode: Bool
    let passPostEncode: Bool
    let pass: Bool
}

struct SpikeReport: Codable, Sendable {
    let timestamp: String
    let mediaMode: String
    let fixtureGenerationMs: Double
    let totalElapsedSeconds: Double
    let host: SpikeHostInfo
    let cells: [SpikeCellResult]
    let parity: SpikeParityResult
}

// MARK: - Helpers & Sync Primitives

private final class Locked<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) throws -> R) rethrows -> R {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }
}

private enum SpikeStats {
    static func mean(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    static func percentile(_ values: [Double], p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let idx = min(sorted.count - 1, max(0, Int(ceil(p * Double(sorted.count))) - 1))
        return sorted[idx]
    }

    static func processCPUSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let user = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
        let sys = Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        return user + sys
    }

    static func loadAverages() -> [Double] {
        var avg = [Double](repeating: 0, count: 3)
        let count = getloadavg(&avg, 3)
        guard count == 3 else { return [0, 0, 0] }
        return avg.map { (100 * $0).rounded() / 100 }
    }

    static func sysctlString(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "unknown" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func hostInfo(loadBefore: [Double], loadAfter: [Double]) -> SpikeHostInfo {
        let model = sysctlString("hw.model")
        let cores = ProcessInfo.processInfo.processorCount
        let memGB = (Double(ProcessInfo.processInfo.physicalMemory) / (1024 * 1024 * 1024) * 10).rounded() / 10
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return SpikeHostInfo(
            model: model,
            cpuCores: cores,
            memoryGB: memGB,
            osVersion: os,
            loadBefore: loadBefore,
            loadAfter: loadAfter
        )
    }
}

// MARK: - Expected Source Colors & Layout Switch Verification

private enum ExpectedColor: Sendable {
    case red    // camera.mov (220, 40, 40)
    case green  // screen.mov (35, 195, 75)
    case blue   // bg.png / bg.mov (30, 75, 210)
    case amber  // slides.mov (230, 155, 30)

    func matches(r: UInt8, g: UInt8, b: UInt8) -> Bool {
        let ri = Int(r), gi = Int(g), bi = Int(b)
        switch self {
        case .red:   return ri > gi + 60 && ri > bi + 60
        case .green: return gi > ri + 60 && gi > bi + 60
        case .blue:  return bi > ri + 60 && bi > gi + 60
        case .amber: return ri > 150 && gi > 90 && bi < 95 && ri > gi + 25
        }
    }
}

private struct SwitchEvent: Sendable {
    let atSeconds: Double
    let layout: CompositeLayout
    /// Normalized top-left coordinate guaranteed to flip color on this switch.
    let probeNormalized: CGPoint
    let expectedColor: ExpectedColor
}

private func switchSchedule(fourVideo: Bool) -> (initial: CompositeLayout, switches: [SwitchEvent]) {
    let presenter = CompositeLayout.builtIn(id: fourVideo ? "presenter-thumbnail" : "presenter")!
    let sideBySide = CompositeLayout.builtIn(id: "side-by-side")!
    let pip = CompositeLayout.builtIn(id: "picture-in-picture")!
    let camera = CompositeLayout.builtIn(id: "camera")!
    return (
        initial: presenter,
        switches: [
            SwitchEvent(atSeconds: 1.0, layout: sideBySide, probeNormalized: CGPoint(x: 0.20, y: 0.55), expectedColor: .red),
            SwitchEvent(atSeconds: 2.0, layout: pip, probeNormalized: CGPoint(x: 0.85, y: 0.78), expectedColor: .red),
            SwitchEvent(atSeconds: 3.0, layout: camera, probeNormalized: CGPoint(x: 0.50, y: 0.50), expectedColor: .red),
            SwitchEvent(atSeconds: 4.0, layout: presenter, probeNormalized: CGPoint(x: 0.55, y: 0.50), expectedColor: .green),
        ]
    )
}

private func sampleBGRA(from texture: MTLTexture, normalizedTopLeft: CGPoint) -> (UInt8, UInt8, UInt8) {
    let px = min(texture.width - 1, max(0, Int(normalizedTopLeft.x * Double(texture.width))))
    let py = min(texture.height - 1, max(0, Int(normalizedTopLeft.y * Double(texture.height))))
    var pixel = [UInt8](repeating: 0, count: 4)
    texture.getBytes(&pixel, bytesPerRow: 4, from: MTLRegionMake2D(px, py, 1, 1), mipmapLevel: 0)
    return (pixel[2], pixel[1], pixel[0])
}

private func sampleBGRA(from pixelBuffer: CVPixelBuffer, normalizedTopLeft: CGPoint) -> (UInt8, UInt8, UInt8) {
    CVPixelBufferLockBaseAddress(pixelBuffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(pixelBuffer) else { return (0, 0, 0) }
    let width = CVPixelBufferGetWidth(pixelBuffer)
    let height = CVPixelBufferGetHeight(pixelBuffer)
    let bpr = CVPixelBufferGetBytesPerRow(pixelBuffer)
    let px = min(width - 1, max(0, Int(normalizedTopLeft.x * Double(width))))
    let py = min(height - 1, max(0, Int(normalizedTopLeft.y * Double(height))))
    let ptr = base.assumingMemoryBound(to: UInt8.self).advanced(by: py * bpr + px * 4)
    return (ptr[2], ptr[1], ptr[0])
}

// MARK: - Synthetic Fixture Generator (GPU-accelerated)

private struct SpikeMediaSet: Sendable {
    let directory: URL
    let ownsDirectory: Bool
    let mediaMode: String
    let cameraURL: URL
    let screenURL: URL
    let slidesURL: URL
    let backgroundStillURL: URL
    let backgroundVideoURL: URL
    let isSynthetic: Bool
}

private enum SpikeFixtureGenerator {
    static func prepare(
        useBundled: Bool,
        customDir: URL?,
        keepDirectory: Bool,
        ciContext: CIContext
    ) async throws -> SpikeMediaSet {
        let dir: URL
        let owns: Bool
        if let customDir {
            dir = customDir
            owns = false
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } else {
            dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-composite-spike-\(UUID().uuidString)", isDirectory: true)
            owns = !keepDirectory
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }

        let bgStill = dir.appendingPathComponent("bg.png")
        try writeBackgroundPNG(to: bgStill, width: 1920, height: 1080, ciContext: ciContext)

        if useBundled {
            let repoRoot = URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent()
                .deletingLastPathComponent()
                .deletingLastPathComponent()
            let extra = repoRoot.appendingPathComponent("Samples/Extra", isDirectory: true)
            let cam = extra.appendingPathComponent("Lavender-Rec709.mp4")
            let scr = extra.appendingPathComponent("Pacific-Arena-Cove-Stereo.mp4")
            let sld = extra.appendingPathComponent("Lavender-Stereo-Demo.mp4")
            let bgv = extra.appendingPathComponent("Lavender-SLog3-Cine-Derived.mp4")
            if FileManager.default.fileExists(atPath: cam.path),
               FileManager.default.fileExists(atPath: scr.path),
               FileManager.default.fileExists(atPath: sld.path),
               FileManager.default.fileExists(atPath: bgv.path) {
                return SpikeMediaSet(
                    directory: dir,
                    ownsDirectory: owns,
                    mediaMode: "bundled",
                    cameraURL: cam,
                    screenURL: scr,
                    slidesURL: sld,
                    backgroundStillURL: bgStill,
                    backgroundVideoURL: bgv,
                    isSynthetic: false
                )
            }
        }

        let cameraURL = dir.appendingPathComponent("camera.mov")
        let screenURL = dir.appendingPathComponent("screen.mov")
        let slidesURL = dir.appendingPathComponent("slides.mov")
        let bgVideoURL = dir.appendingPathComponent("bg.mov")

        // Generate all 4 clips: 5.0 s each.
        // Camera: 1920x1080@30 H.264, red base + moving yellow marker in top band (y_top=0.10..0.18).
        let cfrTimestamps: [CMTime] = (0..<150).map { CMTime(value: Int64($0) * 20, timescale: 600) }
        try await writeSyntheticClip(
            to: cameraURL,
            width: 1920,
            height: 1080,
            codec: .h264,
            bitrate: 8_000_000,
            timestamps: cfrTimestamps,
            endTime: CMTime(value: 3000, timescale: 600),
            baseColor: CIColor(red: 220.0 / 255.0, green: 40.0 / 255.0, blue: 40.0 / 255.0),
            markerColor: CIColor(red: 245.0 / 255.0, green: 230.0 / 255.0, blue: 40.0 / 255.0),
            ciContext: ciContext
        )

        // Screen: 3840x2160 HEVC VFR with 3.0 s static stretch (t=1.0..4.0 s has zero frames).
        var vfrTimestamps: [CMTime] = (0..<30).map { CMTime(value: Int64($0) * 20, timescale: 600) }
        vfrTimestamps.append(CMTime(value: 600, timescale: 600))   // t = 1.00 s (held for 3.0 s!)
        vfrTimestamps.append(CMTime(value: 2400, timescale: 600))  // t = 4.00 s
        vfrTimestamps.append(CMTime(value: 2700, timescale: 600))  // t = 4.50 s
        vfrTimestamps.append(CMTime(value: 2980, timescale: 600))  // t = 4.967 s
        try await writeSyntheticClip(
            to: screenURL,
            width: 3840,
            height: 2160,
            codec: .hevc,
            bitrate: 16_000_000,
            timestamps: vfrTimestamps,
            endTime: CMTime(value: 3000, timescale: 600),
            baseColor: CIColor(red: 35.0 / 255.0, green: 195.0 / 255.0, blue: 75.0 / 255.0),
            markerColor: CIColor(red: 40.0 / 255.0, green: 235.0 / 255.0, blue: 235.0 / 255.0),
            ciContext: ciContext
        )

        // Slides: 1920x1080@30 H.264, amber base + stepping marker in top band.
        try await writeSyntheticClip(
            to: slidesURL,
            width: 1920,
            height: 1080,
            codec: .h264,
            bitrate: 6_000_000,
            timestamps: cfrTimestamps,
            endTime: CMTime(value: 3000, timescale: 600),
            baseColor: CIColor(red: 230.0 / 255.0, green: 155.0 / 255.0, blue: 30.0 / 255.0),
            markerColor: CIColor(red: 250.0 / 255.0, green: 250.0 / 255.0, blue: 250.0 / 255.0),
            ciContext: ciContext
        )

        // Background video (for 4-video 4K30 cell): 1920x1080@30 H.264, blue base + moving light-blue bar.
        try await writeSyntheticClip(
            to: bgVideoURL,
            width: 1920,
            height: 1080,
            codec: .h264,
            bitrate: 6_000_000,
            timestamps: cfrTimestamps,
            endTime: CMTime(value: 3000, timescale: 600),
            baseColor: CIColor(red: 30.0 / 255.0, green: 75.0 / 255.0, blue: 210.0 / 255.0),
            markerColor: CIColor(red: 110.0 / 255.0, green: 185.0 / 255.0, blue: 250.0 / 255.0),
            ciContext: ciContext
        )

        return SpikeMediaSet(
            directory: dir,
            ownsDirectory: owns,
            mediaMode: "synthetic",
            cameraURL: cameraURL,
            screenURL: screenURL,
            slidesURL: slidesURL,
            backgroundStillURL: bgStill,
            backgroundVideoURL: bgVideoURL,
            isSynthetic: true
        )
    }

    private static func writeBackgroundPNG(to url: URL, width: Int, height: Int, ciContext: CIContext) throws {
        let rect = CGRect(x: 0, y: 0, width: width, height: height)
        let base = CIImage(color: CIColor(red: 30.0 / 255.0, green: 75.0 / 255.0, blue: 210.0 / 255.0)).cropped(to: rect)
        let accent = CIImage(color: CIColor(red: 65.0 / 255.0, green: 115.0 / 255.0, blue: 235.0 / 255.0))
            .cropped(to: CGRect(x: 0, y: CGFloat(height) * 0.92, width: CGFloat(width), height: CGFloat(height) * 0.04))
        let img = accent.composited(over: base).cropped(to: rect)
        guard let cg = ciContext.createCGImage(img, from: rect, format: .RGBA8, colorSpace: GradeEngine.rec709),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to write background PNG.")
        }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Failed to finalize background PNG.")
        }
    }

    private static func writeSyntheticClip(
        to url: URL,
        width: Int,
        height: Int,
        codec: AVVideoCodecType,
        bitrate: Int,
        timestamps: [CMTime],
        endTime: CMTime,
        baseColor: CIColor,
        markerColor: CIColor,
        ciContext: CIContext
    ) async throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let settings: [String: Any] = [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: 30,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        input.mediaTimeScale = 600
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
            ]
        )
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start writer for \(url.lastPathComponent)")
        }
        writer.startSession(atSourceTime: .zero)
        defer { if writer.status == .writing { writer.cancelWriting() } }

        let canvas = CGRect(x: 0, y: 0, width: width, height: height)
        let baseImg = CIImage(color: baseColor).cropped(to: canvas)
        let markerW = CGFloat(width) * 0.08
        let markerH = CGFloat(height) * 0.06
        // Keep marker near top band (CI y = 0.84*H -> top-left y = 0.10..0.16) so lower probe points stay pure.
        let markerY = CGFloat(height) * 0.84

        for (index, pts) in timestamps.enumerated() {
            let deadline = ContinuousClock.now + .seconds(5)
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing else {
                    throw writer.error ?? LuttyError.message("Writer stopped for \(url.lastPathComponent)")
                }
                guard ContinuousClock.now < deadline else {
                    throw LuttyError.message("Writer stalled on frame \(index) of \(url.lastPathComponent)")
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            var buffer: CVPixelBuffer?
            guard let pool = adaptor.pixelBufferPool,
                  CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
                  let pb = buffer else {
                throw LuttyError.message("Pool allocation failed for \(url.lastPathComponent)")
            }
            let frac = CGFloat((pts.seconds / 5.0).truncatingRemainder(dividingBy: 1.0))
            let markerX = CGFloat(width) * 0.05 + frac * (CGFloat(width) * 0.82)
            let markerRect = CGRect(x: markerX, y: markerY, width: markerW, height: markerH)
            let frameImg = CIImage(color: markerColor)
                .cropped(to: markerRect)
                .composited(over: baseImg)
                .cropped(to: canvas)
            ciContext.render(frameImg, to: pb, bounds: canvas, colorSpace: GradeEngine.rec709)
            guard adaptor.append(pb, withPresentationTime: pts) else {
                throw writer.error ?? LuttyError.message("Append failed at frame \(index)")
            }
        }

        writer.endSession(atSourceTime: endTime)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Finish writing failed for \(url.lastPathComponent)")
        }
    }
}

// MARK: - Route B Custom Compositor (AVVideoCompositing)

private final class SpikeValidationDelegate: NSObject, AVVideoCompositionValidationHandling, @unchecked Sendable {
    var reasons: [String] = []
    func videoComposition(_ videoComposition: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidValueForKey key: String) -> Bool {
        reasons.append("invalidValueForKey:\(key)")
        return true
    }
    func videoComposition(_ videoComposition: AVVideoComposition, shouldContinueValidatingAfterFindingEmptyTimeRange timeRange: CMTimeRange) -> Bool {
        reasons.append("emptyTimeRange:\(timeRange.start.seconds)..\(timeRange.end.seconds)")
        return true
    }
    func videoComposition(_ videoComposition: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidTimeRangeIn instruction: any AVVideoCompositionInstructionProtocol) -> Bool {
        reasons.append("invalidInstructionTimeRange:\(instruction.timeRange.start.seconds)..\(instruction.timeRange.end.seconds)")
        return true
    }
    func videoComposition(_ videoComposition: AVVideoComposition, shouldContinueValidatingAfterFindingInvalidTrackIDIn instruction: any AVVideoCompositionInstructionProtocol, layerInstruction: AVVideoCompositionLayerInstruction, asset: AVAsset) -> Bool {
        reasons.append("invalidTrackID")
        return true
    }
}

private final class SpikeRouteBMetrics: @unchecked Sendable {
    static let shared = SpikeRouteBMetrics()
    private let lock = NSLock()
    private var gpuSamplesBySession: [UUID: [Double]] = [:]
    private var requestsBySession: [UUID: Int] = [:]
    private var errorsBySession: [UUID: [String]] = [:]
    private var initCount: Int = 0
    private var contextChangedCount: Int = 0

    func recordInit() {
        lock.lock()
        initCount += 1
        lock.unlock()
    }

    func recordContextChanged() {
        lock.lock()
        contextChangedCount += 1
        lock.unlock()
    }

    func reset(_ id: UUID) {
        lock.lock()
        gpuSamplesBySession[id] = []
        requestsBySession[id] = 0
        errorsBySession[id] = []
        lock.unlock()
    }

    func recordRequest(_ id: UUID) {
        lock.lock()
        requestsBySession[id, default: 0] += 1
        lock.unlock()
    }

    func recordError(_ id: UUID, message: String) {
        lock.lock()
        errorsBySession[id, default: []].append(message)
        lock.unlock()
    }

    func record(_ id: UUID, gpuMs: Double) {
        lock.lock()
        gpuSamplesBySession[id, default: []].append(gpuMs)
        lock.unlock()
    }

    func take(_ id: UUID) -> (gpuMs: [Double], requests: Int, errors: [String], inits: Int, ctxChanges: Int) {
        lock.lock()
        defer { lock.unlock() }
        let gpu = gpuSamplesBySession.removeValue(forKey: id) ?? []
        let reqs = requestsBySession.removeValue(forKey: id) ?? 0
        let errs = errorsBySession.removeValue(forKey: id) ?? []
        return (gpu, reqs, errs, initCount, contextChangedCount)
    }
}

private final class SpikeCompositorRuntime: @unchecked Sendable {
    static let shared = SpikeCompositorRuntime()
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let engine: GradeEngine
    let renderQueue = DispatchQueue(label: "Lutty.CompositeSpike.RouteB.Compositor", qos: .userInteractive)
    private let cacheLock = NSLock()
    private var textureCache: CVMetalTextureCache?

    private init() {
        let dev = MTLCreateSystemDefaultDevice()!
        self.device = dev
        self.commandQueue = dev.makeCommandQueue()!
        let ctx = CIContext(mtlDevice: dev, options: GradeEngine.contextOptions)
        self.engine = GradeEngine(context: ctx)
        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(nil, nil, dev, nil, &cache)
        self.textureCache = cache
    }

    func metalTexture(for pixelBuffer: CVPixelBuffer) -> CVMetalTexture? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        guard let cache = textureCache else { return nil }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            nil,
            cache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            width,
            height,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess else { return nil }
        return cvTex
    }
}

private final class SpikeCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing: Bool = false
    let containsTweening: Bool = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

    let sessionID: UUID
    let layout: CompositeLayout
    let trackRoles: [CMPersistentTrackID: CompositeSlotRole]
    let trackGeometries: [CMPersistentTrackID: VideoFrameGeometry]
    let staticBackground: CIImage?
    let canvasSize: CGSize

    init(
        timeRange: CMTimeRange,
        sessionID: UUID,
        layout: CompositeLayout,
        trackRoles: [CMPersistentTrackID: CompositeSlotRole],
        trackGeometries: [CMPersistentTrackID: VideoFrameGeometry],
        staticBackground: CIImage?,
        canvasSize: CGSize
    ) {
        self.timeRange = timeRange
        self.requiredSourceTrackIDs = trackRoles.keys.map { NSNumber(value: $0) }
        self.sessionID = sessionID
        self.layout = layout
        self.trackRoles = trackRoles
        self.trackGeometries = trackGeometries
        self.staticBackground = staticBackground
        self.canvasSize = canvasSize
        super.init()
    }
}

private final class SpikeVideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    }

    var supportsWideColorSourceFrames: Bool { true }
    var supportsHDRSourceFrames: Bool { true }

    private let contextLock = NSLock()
    private var renderContext: AVVideoCompositionRenderContext?
    private let cancelGeneration = Locked(0)

    required override init() {
        super.init()
        SpikeRouteBMetrics.shared.recordInit()
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
        contextLock.lock()
        renderContext = newRenderContext
        contextLock.unlock()
        SpikeRouteBMetrics.shared.recordContextChanged()
    }

    func cancelAllPendingVideoCompositionRequests() {
        cancelGeneration.withLock { $0 += 1 }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let runtime = SpikeCompositorRuntime.shared
        let requestGen = cancelGeneration.withLock { $0 }
        runtime.renderQueue.async { [weak self] in
            guard let self else {
                request.finishCancelledRequest()
                return
            }
            if self.cancelGeneration.withLock({ $0 != requestGen }) {
                request.finishCancelledRequest()
                return
            }
            guard let instruction = request.videoCompositionInstruction as? SpikeCompositionInstruction else {
                request.finish(with: LuttyError.message("Unexpected instruction type."))
                return
            }
            SpikeRouteBMetrics.shared.recordRequest(instruction.sessionID)
            self.contextLock.lock()
            let ctx = self.renderContext
            self.contextLock.unlock()
            guard let outputBuffer = ctx?.newPixelBuffer() else {
                SpikeRouteBMetrics.shared.recordError(instruction.sessionID, message: "newPixelBuffer returned nil")
                request.finish(with: LuttyError.message("Could not allocate Route B output pixel buffer."))
                return
            }

            var sources: [CompositeSlotRole: CIImage] = [:]
            if let bg = instruction.staticBackground {
                sources[.background] = bg
            }
            for (trackID, role) in instruction.trackRoles {
                if let pb = request.sourceFrame(byTrackID: trackID),
                   let geom = instruction.trackGeometries[trackID] {
                    sources[role] = geom.present(pb, using: runtime.engine, input: .display)
                }
            }

            let canvas = CGRect(origin: .zero, size: instruction.canvasSize)
            let composed = CompositeSpikeRenderer.compose(
                layout: instruction.layout,
                sources: sources,
                canvas: canvas
            )

            if let cvTex = runtime.metalTexture(for: outputBuffer),
               let mtlTex = CVMetalTextureGetTexture(cvTex),
               let cmdBuf = runtime.commandQueue.makeCommandBuffer() {
                let dest = CIRenderDestination(mtlTexture: mtlTex, commandBuffer: cmdBuf)
                dest.colorSpace = GradeEngine.rec709
                dest.isFlipped = true
                do {
                    _ = try runtime.engine.context.startTask(toRender: composed, from: canvas, to: dest, at: .zero)
                    cmdBuf.commit()
                    cmdBuf.waitUntilCompleted()
                    if cmdBuf.status == .completed, cmdBuf.gpuEndTime > cmdBuf.gpuStartTime {
                        let gpuMs = (cmdBuf.gpuEndTime - cmdBuf.gpuStartTime) * 1000.0
                        SpikeRouteBMetrics.shared.record(instruction.sessionID, gpuMs: gpuMs)
                    }
                } catch {
                    runtime.engine.context.render(composed, to: outputBuffer, bounds: canvas, colorSpace: GradeEngine.rec709)
                }
                _ = cvTex // keep alive until GPU completion
            } else {
                runtime.engine.context.render(composed, to: outputBuffer, bounds: canvas, colorSpace: GradeEngine.rec709)
            }

            request.finish(withComposedVideoFrame: outputBuffer)
        }
    }
}

// MARK: - Cell Spec & Thresholds

private struct SpikeCellSpec: Sendable {
    let name: String
    let width: Int
    let height: Int
    let targetFps: Double
    let durationSeconds: Double
    let fourVideoSources: Bool
}

private func evaluateCellPass(
    spec: SpikeCellSpec,
    effectiveFps: Double,
    droppedPct: Double,
    switchP95Ms: Double?,
    switchesObserved: Int,
    switchesExpected: Int,
    syncSkewMaxMs: Double,
    timedOut: Bool,
    error: String?
) -> (fpsDrops: Bool, switchLat: Bool, skew: Bool, overall: Bool) {
    let is4K = spec.width >= 3840
    let minFps = is4K ? 28.0 : 29.0
    let maxDrop = is4K ? 5.0 : 2.0
    let fpsDrops = !timedOut && error == nil && effectiveFps >= minFps && droppedPct <= maxDrop
    let switchLat = !timedOut && error == nil && switchesObserved == switchesExpected && (switchP95Ms ?? .infinity) <= 33.0
    let skew = !timedOut && error == nil && syncSkewMaxMs <= 33.0
    return (fpsDrops, switchLat, skew, fpsDrops && switchLat && skew)
}

// MARK: - Route A Runner (Multi-AVPlayer + Core Image/Metal)

private struct PlayerSlot {
    let role: CompositeSlotRole
    let player: AVPlayer
    let item: AVPlayerItem
    let output: AVPlayerItemVideoOutput
    let geometry: VideoFrameGeometry
}

private func waitForReady(_ item: AVPlayerItem, timeoutSeconds: Double = 4.0) async throws {
    let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
    while item.status == .unknown {
        guard ContinuousClock.now < deadline else {
            throw LuttyError.message("AVPlayerItem timed out waiting for readyToPlay.")
        }
        try await Task.sleep(for: .milliseconds(10))
    }
    if item.status == .failed {
        throw item.error ?? LuttyError.message("AVPlayerItem failed to load.")
    }
}

private func runRouteACell(
    spec: SpikeCellSpec,
    media: SpikeMediaSet,
    device: MTLDevice,
    commandQueue: MTLCommandQueue,
    engine: GradeEngine
) async -> SpikeCellResult {
    let watchdogSeconds = 15.0
    let expectedFrames = Int((spec.durationSeconds * spec.targetFps).rounded())
    let schedule = switchSchedule(fourVideo: spec.fourVideoSources)

    var videoSpecs: [(CompositeSlotRole, URL)] = [
        (.camera, media.cameraURL),
        (.focus, media.screenURL),
    ]
    var staticBackground: CIImage? = nil
    if spec.fourVideoSources {
        videoSpecs.append((.secondary, media.slidesURL))
        videoSpecs.append((.background, media.backgroundVideoURL))
    } else {
        staticBackground = try? engine.openStill(media.backgroundStillURL)
    }

    do {
        var slots: [PlayerSlot] = []
        for (role, url) in videoSpecs {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = tracks.first else {
                throw LuttyError.message("No video track in \(url.lastPathComponent)")
            }
            let (naturalSize, preferredTransform, descriptions) = try await track.load(
                .naturalSize, .preferredTransform, .formatDescriptions
            )
            let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
            let pixelSettings: [String: any Sendable] = GradeEngine.videoPixelSettings(for: descriptions)
                .mapValues { $0.intValue }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelSettings)
            let item = AVPlayerItem(asset: asset)
            item.add(output)
            let player = AVPlayer(playerItem: item)
            player.isMuted = true
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .pause
            slots.append(PlayerSlot(role: role, player: player, item: item, output: output, geometry: geometry))
        }

        for slot in slots {
            try await waitForReady(slot.item)
            _ = await slot.player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
        }

        // Create 3 offscreen shared Metal textures for headless triple-buffered rendering.
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: spec.width,
            height: spec.height,
            mipmapped: false
        )
        texDesc.usage = [.shaderWrite, .shaderRead, .renderTarget]
        texDesc.storageMode = .shared
        let ringTextures: [MTLTexture] = (0..<3).compactMap { _ in device.makeTexture(descriptor: texDesc) }
        guard ringTextures.count == 3 else {
            throw LuttyError.message("Failed to create offscreen Metal textures.")
        }

        let canvasRect = CGRect(x: 0, y: 0, width: spec.width, height: spec.height)

        // Warmup: pull frame 0 and render once so Core Image / Metal pipelines are compiled before timing.
        let warmupStart = DispatchTime.now().uptimeNanoseconds
        var initialImages: [CompositeSlotRole: CIImage] = [:]
        if let staticBackground { initialImages[.background] = staticBackground }
        for slot in slots {
            let deadline = ContinuousClock.now + .seconds(2)
            while ContinuousClock.now < deadline {
                if let pb = slot.output.copyPixelBuffer(forItemTime: .zero, itemTimeForDisplay: nil) {
                    initialImages[slot.role] = slot.geometry.present(pb, using: engine, input: .display)
                    break
                }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        if let cmdBuf = commandQueue.makeCommandBuffer() {
            let warmupComposed = CompositeSpikeRenderer.compose(
                layout: schedule.initial,
                sources: initialImages,
                canvas: canvasRect
            )
            let dest = CIRenderDestination(mtlTexture: ringTextures[0], commandBuffer: cmdBuf)
            dest.colorSpace = GradeEngine.rec709
            dest.isFlipped = true
            _ = try engine.context.startTask(toRender: warmupComposed, from: canvasRect, to: dest, at: .zero)
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                cmdBuf.addCompletedHandler { _ in cont.resume() }
                cmdBuf.commit()
            }
        }
        let warmupMs = Double(DispatchTime.now().uptimeNanoseconds - warmupStart) / 1e6

        // Synchronized start on CoreMedia host clock (preroll first per AVPlayer.setRate docs).
        for slot in slots {
            _ = await slot.player.preroll(atRate: 1.0)
        }
        let hostClock = CMClockGetHostTimeClock()
        let hostStart = CMTimeAdd(CMClockGetTime(hostClock), CMTime(seconds: 0.08, preferredTimescale: 600))
        for slot in slots {
            slot.player.setRate(1.0, time: .zero, atHostTime: hostStart)
        }
        while CMTimeCompare(CMClockGetTime(hostClock), hostStart) < 0 {
            try await Task.sleep(for: .milliseconds(2))
        }

        let startNS = DispatchTime.now().uptimeNanoseconds
        let cpuStart = SpikeStats.processCPUSeconds()
        let frameSlots = DispatchSemaphore(value: 2)
        let renderQueue = DispatchQueue(label: "Lutty.CompositeSpike.RouteA.Render", qos: .userInteractive)

        struct PendingSwitch {
            let event: SwitchEvent
            let triggerNS: UInt64
            let generation: Int
        }

        struct RunState {
            var currentLayout: CompositeLayout
            var layoutGeneration: Int = 0
            var nextSwitchIndex: Int = 0
            var layoutDirty: Bool = false
            var pendingSwitch: PendingSwitch? = nil
            var switchLatenciesMs: [Double] = []
            var cachedImages: [CompositeSlotRole: CIImage]
            var textureIndex: Int = 0
            var presentedVideoFrames: Int = 0
            var presentedTotalFrames: Int = 0
            var timerTicks: Int = 0
            var gpuBackpressureDrops: Int = 0
            var gpuMs: [Double] = []
            var skewSamplesMs: [Double] = []
            var driftSamplesMs: [Double] = []
            var cpuWindowSamplesPct: [Double] = []
            var lastCpuSeconds: Double
            var lastCpuWallNS: UInt64
            var nextSkewSampleSec: Double = 0.10
            var nextCpuSampleSec: Double = 0.25
            var finished: Bool = false
            var timedOut: Bool = false
        }

        let state = Locked(RunState(
            currentLayout: schedule.initial,
            cachedImages: initialImages,
            lastCpuSeconds: cpuStart,
            lastCpuWallNS: startNS
        ))

        let doneSem = DispatchSemaphore(value: 0)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: renderQueue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .nanoseconds(0))

        let isSynthetic = media.isSynthetic
        timer.setEventHandler {
            let nowNS = DispatchTime.now().uptimeNanoseconds
            let elapsed = Double(nowNS - startNS) / 1e9
            state.withLock { $0.timerTicks += 1 }

            if elapsed >= spec.durationSeconds || elapsed >= watchdogSeconds {
                let shouldSignal = state.withLock { s -> Bool in
                    if s.finished { return false }
                    s.finished = true
                    if elapsed >= watchdogSeconds { s.timedOut = true }
                    return true
                }
                if shouldSignal {
                    timer.cancel()
                    doneSem.signal()
                }
                return
            }

            // Trigger scheduled layout switches.
            state.withLock { s in
                while s.nextSwitchIndex < schedule.switches.count,
                      elapsed >= schedule.switches[s.nextSwitchIndex].atSeconds {
                    let ev = schedule.switches[s.nextSwitchIndex]
                    s.nextSwitchIndex += 1
                    s.currentLayout = ev.layout
                    s.layoutGeneration += 1
                    s.layoutDirty = true
                    s.pendingSwitch = PendingSwitch(
                        event: ev,
                        triggerNS: DispatchTime.now().uptimeNanoseconds,
                        generation: s.layoutGeneration
                    )
                }

                // Sample sync skew at 10 Hz (stop at 4.85 s to avoid EOF clamp artifacts).
                if elapsed >= s.nextSkewSampleSec && elapsed <= spec.durationSeconds - 0.15 {
                    s.nextSkewSampleSec += 0.10
                    let times = slots.map { $0.player.currentTime().seconds }.filter(\.isFinite)
                    if let minT = times.min(), let maxT = times.max() {
                        s.skewSamplesMs.append((maxT - minT) * 1000.0)
                    }
                    let maxDrift = times.map { abs($0 - elapsed) * 1000.0 }.max() ?? 0
                    s.driftSamplesMs.append(maxDrift)
                }

                // Sample CPU % every 250 ms for p95.
                if elapsed >= s.nextCpuSampleSec {
                    s.nextCpuSampleSec += 0.25
                    let nowCPU = SpikeStats.processCPUSeconds()
                    let wallDt = Double(nowNS - s.lastCpuWallNS) / 1e9
                    if wallDt > 0.05 {
                        s.cpuWindowSamplesPct.append(max(0, (nowCPU - s.lastCpuSeconds) / wallDt * 100.0))
                    }
                    s.lastCpuSeconds = nowCPU
                    s.lastCpuWallNS = nowNS
                }
            }

            // Pull new frames from each AVPlayerItemVideoOutput; hold last buffer across VFR gaps.
            let hostNow = CACurrentMediaTime()
            var anyNewFrame = false
            var updatedImages: [CompositeSlotRole: CIImage] = [:]
            for slot in slots {
                let itemTime = slot.output.itemTime(forHostTime: hostNow)
                if itemTime.isValid, slot.output.hasNewPixelBuffer(forItemTime: itemTime),
                   let pb = slot.output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                    updatedImages[slot.role] = slot.geometry.present(pb, using: engine, input: .display)
                    anyNewFrame = true
                }
            }

            let snapshot: (layout: CompositeLayout, gen: Int, images: [CompositeSlotRole: CIImage], texture: MTLTexture)? =
                state.withLock { s in
                    for (role, img) in updatedImages {
                        s.cachedImages[role] = img
                    }
                    guard anyNewFrame || s.layoutDirty else { return nil }
                    s.layoutDirty = false
                    let tex = ringTextures[s.textureIndex % ringTextures.count]
                    s.textureIndex += 1
                    return (s.currentLayout, s.layoutGeneration, s.cachedImages, tex)
                }

            guard let snap = snapshot else { return }

            if frameSlots.wait(timeout: .now()) == .timedOut {
                state.withLock { $0.gpuBackpressureDrops += 1 }
                return
            }

            guard let cmdBuf = commandQueue.makeCommandBuffer() else {
                frameSlots.signal()
                return
            }

            let composed = CompositeSpikeRenderer.compose(
                layout: snap.layout,
                sources: snap.images,
                canvas: canvasRect
            )
            let dest = CIRenderDestination(mtlTexture: snap.texture, commandBuffer: cmdBuf)
            dest.colorSpace = GradeEngine.rec709
            dest.isFlipped = true

            do {
                _ = try engine.context.startTask(toRender: composed, from: canvasRect, to: dest, at: .zero)
            } catch {
                frameSlots.signal()
                return
            }

            let isVideoTick = anyNewFrame
            let renderedGen = snap.gen
            let renderedTex = snap.texture
            cmdBuf.addCompletedHandler { buffer in
                defer { frameSlots.signal() }
                let completedNS = DispatchTime.now().uptimeNanoseconds
                let gpuMs = (buffer.status == .completed && buffer.gpuEndTime > buffer.gpuStartTime)
                    ? (buffer.gpuEndTime - buffer.gpuStartTime) * 1000.0
                    : nil
                state.withLock { s in
                    if let gpuMs { s.gpuMs.append(gpuMs) }
                    if buffer.status == .completed {
                        s.presentedTotalFrames += 1
                        if isVideoTick { s.presentedVideoFrames += 1 }
                        if let pending = s.pendingSwitch, renderedGen >= pending.generation {
                            let matched: Bool
                            if isSynthetic {
                                let (r, g, b) = sampleBGRA(from: renderedTex, normalizedTopLeft: pending.event.probeNormalized)
                                matched = pending.event.expectedColor.matches(r: r, g: g, b: b)
                            } else {
                                matched = true
                            }
                            if matched {
                                s.switchLatenciesMs.append(Double(completedNS - pending.triggerNS) / 1e6)
                                s.pendingSwitch = nil
                            }
                        }
                    }
                }
            }
            cmdBuf.commit()
        }

        timer.resume()

        // Wait on background thread without blocking Swift concurrency executor indefinitely.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let waitResult = doneSem.wait(timeout: .now() + watchdogSeconds + 1.0)
                if waitResult == .timedOut {
                    timer.cancel()
                    state.withLock { $0.timedOut = true; $0.finished = true }
                }
                continuation.resume()
            }
        }

        // Wait briefly for in-flight GPU command buffers to complete cleanly.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                for _ in 0..<2 {
                    _ = frameSlots.wait(timeout: .now() + 1.0)
                }
                for _ in 0..<2 {
                    frameSlots.signal()
                }
                continuation.resume()
            }
        }

        let endNS = DispatchTime.now().uptimeNanoseconds
        let cpuEnd = SpikeStats.processCPUSeconds()
        for slot in slots {
            slot.player.pause()
        }

        let elapsed = max(0.001, Double(endNS - startNS) / 1e9)
        let finalState = state.withLock { $0 }
        let effectiveFps = Double(finalState.presentedVideoFrames) / elapsed
        let droppedPct = max(0.0, (1.0 - Double(finalState.presentedVideoFrames) / Double(expectedFrames)) * 100.0)
        let cpuMeanPct = max(0.0, (cpuEnd - cpuStart) / elapsed * 100.0)
        let cpuP95Pct = SpikeStats.percentile(finalState.cpuWindowSamplesPct, p: 0.95) ?? cpuMeanPct
        let gpuMean = SpikeStats.mean(finalState.gpuMs)
        let gpuP95 = SpikeStats.percentile(finalState.gpuMs, p: 0.95)
        let switchMean = SpikeStats.mean(finalState.switchLatenciesMs)
        let switchP95 = SpikeStats.percentile(finalState.switchLatenciesMs, p: 0.95)
        let skewMax = finalState.skewSamplesMs.max() ?? 0.0
        let skewMean = SpikeStats.mean(finalState.skewSamplesMs) ?? 0.0
        let driftMax = finalState.driftSamplesMs.max() ?? 0.0

        let eval = evaluateCellPass(
            spec: spec,
            effectiveFps: effectiveFps,
            droppedPct: droppedPct,
            switchP95Ms: switchP95,
            switchesObserved: finalState.switchLatenciesMs.count,
            switchesExpected: schedule.switches.count,
            syncSkewMaxMs: skewMax,
            timedOut: finalState.timedOut,
            error: nil
        )

        return SpikeCellResult(
            route: "A",
            cell: spec.name,
            width: spec.width,
            height: spec.height,
            targetFps: spec.targetFps,
            videoSourceCount: slots.count,
            durationSeconds: spec.durationSeconds,
            elapsedSeconds: elapsed,
            expectedFrames: expectedFrames,
            presentedVideoFrames: finalState.presentedVideoFrames,
            presentedTotalFrames: finalState.presentedTotalFrames,
            timerTicks: finalState.timerTicks,
            gpuBackpressureDrops: finalState.gpuBackpressureDrops,
            effectiveFps: effectiveFps,
            droppedPct: droppedPct,
            cpuMeanPct: cpuMeanPct,
            cpuP95Pct: cpuP95Pct,
            gpuMeanMs: gpuMean,
            gpuP95Ms: gpuP95,
            switchLatenciesMs: finalState.switchLatenciesMs,
            switchAssignMs: [],
            switchMeanMs: switchMean,
            switchP95Ms: switchP95,
            switchesObserved: finalState.switchLatenciesMs.count,
            switchesExpected: schedule.switches.count,
            syncSkewMaxMs: skewMax,
            syncSkewMeanMs: skewMean,
            masterDriftMaxMs: driftMax,
            warmupMs: warmupMs,
            timedOut: finalState.timedOut,
            error: nil,
            passFpsAndDrops: eval.fpsDrops,
            passSwitchLatency: eval.switchLat,
            passSyncSkew: eval.skew,
            pass: eval.overall
        )
    } catch {
        return SpikeCellResult(
            route: "A",
            cell: spec.name,
            width: spec.width,
            height: spec.height,
            targetFps: spec.targetFps,
            videoSourceCount: videoSpecs.count,
            durationSeconds: spec.durationSeconds,
            elapsedSeconds: 0,
            expectedFrames: expectedFrames,
            presentedVideoFrames: 0,
            presentedTotalFrames: 0,
            timerTicks: 0,
            gpuBackpressureDrops: 0,
            effectiveFps: 0,
            droppedPct: 100,
            cpuMeanPct: 0,
            cpuP95Pct: 0,
            gpuMeanMs: nil,
            gpuP95Ms: nil,
            switchLatenciesMs: [],
            switchAssignMs: [],
            switchMeanMs: nil,
            switchP95Ms: nil,
            switchesObserved: 0,
            switchesExpected: schedule.switches.count,
            syncSkewMaxMs: 0,
            syncSkewMeanMs: 0,
            masterDriftMaxMs: 0,
            warmupMs: 0,
            timedOut: false,
            error: error.localizedDescription,
            passFpsAndDrops: false,
            passSwitchLatency: false,
            passSyncSkew: false,
            pass: false
        )
    }
}

// MARK: - Route B Runner (Single AVMutableComposition + Custom AVVideoCompositing)

private func makeRouteBVideoComposition(
    sessionID: UUID,
    segments: [(start: CMTime, end: CMTime, layout: CompositeLayout)],
    trackRoles: [CMPersistentTrackID: CompositeSlotRole],
    trackGeometries: [CMPersistentTrackID: VideoFrameGeometry],
    staticBackground: CIImage?,
    canvasSize: CGSize
) -> AVMutableVideoComposition {
    let vc = AVMutableVideoComposition()
    vc.customVideoCompositorClass = SpikeVideoCompositor.self
    vc.renderSize = canvasSize
    vc.frameDuration = CMTime(value: 1, timescale: 30)
    vc.instructions = segments.map { seg in
        SpikeCompositionInstruction(
            timeRange: CMTimeRange(start: seg.start, end: seg.end),
            sessionID: sessionID,
            layout: seg.layout,
            trackRoles: trackRoles,
            trackGeometries: trackGeometries,
            staticBackground: staticBackground,
            canvasSize: canvasSize
        )
    }
    return vc
}

private func runRouteBCell(
    spec: SpikeCellSpec,
    media: SpikeMediaSet,
    engine: GradeEngine
) async -> SpikeCellResult {
    let watchdogSeconds = 15.0
    let expectedFrames = Int((spec.durationSeconds * spec.targetFps).rounded())
    let schedule = switchSchedule(fourVideo: spec.fourVideoSources)
    let sessionID = UUID()
    SpikeRouteBMetrics.shared.reset(sessionID)

    var videoSpecs: [(CompositeSlotRole, URL)] = [
        (.camera, media.cameraURL),
        (.focus, media.screenURL),
    ]
    var staticBackground: CIImage? = nil
    if spec.fourVideoSources {
        videoSpecs.append((.secondary, media.slidesURL))
        videoSpecs.append((.background, media.backgroundVideoURL))
    } else {
        staticBackground = try? engine.openStill(media.backgroundStillURL)
    }

    do {
        let composition = AVMutableComposition()
        let compDuration = CMTime(seconds: spec.durationSeconds, preferredTimescale: 600)
        var trackRoles: [CMPersistentTrackID: CompositeSlotRole] = [:]
        var trackGeometries: [CMPersistentTrackID: VideoFrameGeometry] = [:]

        for (role, url) in videoSpecs {
            let asset = AVURLAsset(url: url)
            let tracks = try await asset.loadTracks(withMediaType: .video)
            guard let srcTrack = tracks.first else {
                throw LuttyError.message("No video track in \(url.lastPathComponent)")
            }
            let (naturalSize, preferredTransform, trackRange) = try await srcTrack.load(
                .naturalSize, .preferredTransform, .timeRange
            )
            guard let compTrack = composition.addMutableTrack(
                withMediaType: .video,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else {
                throw LuttyError.message("Could not create mutable track.")
            }
            let insertDur = CMTimeMinimum(compDuration, trackRange.duration)
            try compTrack.insertTimeRange(CMTimeRange(start: .zero, duration: insertDur), of: srcTrack, at: .zero)
            trackRoles[compTrack.trackID] = role
            trackGeometries[compTrack.trackID] = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
        }

        let canvasSize = CGSize(width: spec.width, height: spec.height)
        let totalDuration = CMTimeMaximum(composition.duration, compDuration)

        let initialVC = makeRouteBVideoComposition(
            sessionID: sessionID,
            segments: [(start: .zero, end: totalDuration, layout: schedule.initial)],
            trackRoles: trackRoles,
            trackGeometries: trackGeometries,
            staticBackground: staticBackground,
            canvasSize: canvasSize
        )
        let validator = SpikeValidationDelegate()
        let vcValid = (try? await initialVC.isValid(
            for: composition,
            timeRange: CMTimeRange(start: .zero, duration: totalDuration),
            validationDelegate: validator
        )) ?? false
        if !vcValid {
            throw LuttyError.message("AVVideoComposition invalid: \(validator.reasons.joined(separator: ", ")) (compDur=\(composition.duration.seconds), totalDur=\(totalDuration.seconds))")
        }

        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        let (item, player, customCompDesc): (AVPlayerItem, AVPlayer, String) = await MainActor.run {
            let playerItem = AVPlayerItem(asset: composition)
            playerItem.videoComposition = initialVC
            playerItem.add(output)
            let p = AVPlayer(playerItem: playerItem)
            p.isMuted = true
            p.automaticallyWaitsToMinimizeStalling = false
            p.actionAtItemEnd = .pause
            return (playerItem, p, String(describing: playerItem.customVideoCompositor))
        }

        try await waitForReady(item, timeoutSeconds: 5.0)
        _ = await player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)

        // Warmup: preroll and pull initial composed frame before timing.
        let warmupStart = DispatchTime.now().uptimeNanoseconds
        let prerolled = await player.preroll(atRate: 1.0)
        let warmupDeadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < warmupDeadline {
            if output.copyPixelBuffer(forItemTime: .zero, itemTimeForDisplay: nil) != nil {
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        let warmupMs = Double(DispatchTime.now().uptimeNanoseconds - warmupStart) / 1e6
        // Clear warmup GPU sample before timed run.
        _ = SpikeRouteBMetrics.shared.take(sessionID)
        SpikeRouteBMetrics.shared.reset(sessionID)

        let startNS = DispatchTime.now().uptimeNanoseconds
        let cpuStart = SpikeStats.processCPUSeconds()
        player.rate = 1.0

        struct PendingBSwitch {
            let event: SwitchEvent
            let triggerNS: UInt64
            let prePixel: (UInt8, UInt8, UInt8)?
        }

        struct RouteBState {
            var switchHistory: [(time: CMTime, layout: CompositeLayout)]
            var nextSwitchIndex: Int = 0
            var pendingSwitch: PendingBSwitch? = nil
            var switchLatenciesMs: [Double] = []
            var switchAssignMs: [Double] = []
            var lastSampledPixel: (UInt8, UInt8, UInt8)? = nil
            var presentedVideoFrames: Int = 0
            var timerTicks: Int = 0
            var cpuWindowSamplesPct: [Double] = []
            var lastCpuSeconds: Double
            var lastCpuWallNS: UInt64
            var nextCpuSampleSec: Double = 0.25
            var finished: Bool = false
            var timedOut: Bool = false
        }

        let state = Locked(RouteBState(
            switchHistory: [(time: .zero, layout: schedule.initial)],
            lastCpuSeconds: cpuStart,
            lastCpuWallNS: startNS
        ))

        let pollQueue = DispatchQueue(label: "Lutty.CompositeSpike.RouteB.Poll", qos: .userInteractive)
        let doneSem = DispatchSemaphore(value: 0)
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: pollQueue)
        timer.schedule(deadline: .now(), repeating: .nanoseconds(16_666_667), leeway: .nanoseconds(0))

        let isSynthetic = media.isSynthetic
        timer.setEventHandler {
            let nowNS = DispatchTime.now().uptimeNanoseconds
            let elapsed = Double(nowNS - startNS) / 1e9
            state.withLock { $0.timerTicks += 1 }

            if elapsed >= spec.durationSeconds || elapsed >= watchdogSeconds {
                let shouldSignal = state.withLock { s -> Bool in
                    if s.finished { return false }
                    s.finished = true
                    if elapsed >= watchdogSeconds { s.timedOut = true }
                    return true
                }
                if shouldSignal {
                    timer.cancel()
                    doneSem.signal()
                }
                return
            }

            // Check scheduled mid-play layout switches (rebuild + reassign AVPlayerItem.videoComposition).
            let switchToApply: (event: SwitchEvent, segments: [(start: CMTime, end: CMTime, layout: CompositeLayout)], triggerNS: UInt64)? =
                state.withLock { s in
                    guard s.nextSwitchIndex < schedule.switches.count,
                          elapsed >= schedule.switches[s.nextSwitchIndex].atSeconds else { return nil }
                    let ev = schedule.switches[s.nextSwitchIndex]
                    s.nextSwitchIndex += 1
                    let triggerNS = DispatchTime.now().uptimeNanoseconds

                    let lastStart = s.switchHistory.last?.time ?? .zero
                    let rawNow = player.currentTime()
                    let minNext = CMTimeAdd(lastStart, CMTime(value: 20, timescale: 600))
                    let maxStart = CMTimeSubtract(totalDuration, CMTime(value: 20, timescale: 600))
                    let splitTime = CMTimeMinimum(maxStart, CMTimeMaximum(minNext, rawNow.isValid ? rawNow : minNext))
                    s.switchHistory.append((time: splitTime, layout: ev.layout))

                    var segs: [(start: CMTime, end: CMTime, layout: CompositeLayout)] = []
                    for i in 0..<s.switchHistory.count {
                        let start = s.switchHistory[i].time
                        let end = (i + 1 < s.switchHistory.count) ? s.switchHistory[i + 1].time : totalDuration
                        if CMTimeCompare(end, start) > 0 {
                            segs.append((start: start, end: end, layout: s.switchHistory[i].layout))
                        }
                    }
                    s.pendingSwitch = PendingBSwitch(event: ev, triggerNS: triggerNS, prePixel: s.lastSampledPixel)
                    return (ev, segs, triggerNS)
                }

            if let sw = switchToApply {
                let newVC = makeRouteBVideoComposition(
                    sessionID: sessionID,
                    segments: sw.segments,
                    trackRoles: trackRoles,
                    trackGeometries: trackGeometries,
                    staticBackground: staticBackground,
                    canvasSize: canvasSize
                )
                let assignStart = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated {
                        item.videoComposition = newVC
                    }
                }
                let assignMs = Double(DispatchTime.now().uptimeNanoseconds - assignStart) / 1e6
                state.withLock { $0.switchAssignMs.append(assignMs) }
            }

            // Sample CPU % every 250 ms.
            state.withLock { s in
                if elapsed >= s.nextCpuSampleSec {
                    s.nextCpuSampleSec += 0.25
                    let nowCPU = SpikeStats.processCPUSeconds()
                    let wallDt = Double(nowNS - s.lastCpuWallNS) / 1e9
                    if wallDt > 0.05 {
                        s.cpuWindowSamplesPct.append(max(0, (nowCPU - s.lastCpuSeconds) / wallDt * 100.0))
                    }
                    s.lastCpuSeconds = nowCPU
                    s.lastCpuWallNS = nowNS
                }
            }

            // Pull composed output frame.
            let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
            if itemTime.isValid, output.hasNewPixelBuffer(forItemTime: itemTime),
               let pb = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) {
                let presentedNS = DispatchTime.now().uptimeNanoseconds
                state.withLock { s in
                    s.presentedVideoFrames += 1
                    if let pending = s.pendingSwitch {
                        let rgb = sampleBGRA(from: pb, normalizedTopLeft: pending.event.probeNormalized)
                        s.lastSampledPixel = rgb
                        let matched: Bool
                        if isSynthetic {
                            matched = pending.event.expectedColor.matches(r: rgb.0, g: rgb.1, b: rgb.2)
                        } else if let pre = pending.prePixel {
                            let delta = abs(Int(rgb.0) - Int(pre.0)) + abs(Int(rgb.1) - Int(pre.1)) + abs(Int(rgb.2) - Int(pre.2))
                            matched = delta > 24
                        } else {
                            matched = true
                        }
                        if matched {
                            s.switchLatenciesMs.append(Double(presentedNS - pending.triggerNS) / 1e6)
                            s.pendingSwitch = nil
                        }
                    } else if s.nextSwitchIndex < schedule.switches.count {
                        let nextProbe = schedule.switches[s.nextSwitchIndex].probeNormalized
                        s.lastSampledPixel = sampleBGRA(from: pb, normalizedTopLeft: nextProbe)
                    }
                }
            }
        }

        timer.resume()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let waitResult = doneSem.wait(timeout: .now() + watchdogSeconds + 1.0)
                if waitResult == .timedOut {
                    timer.cancel()
                    state.withLock { $0.timedOut = true; $0.finished = true }
                }
                continuation.resume()
            }
        }

        let endNS = DispatchTime.now().uptimeNanoseconds
        let cpuEnd = SpikeStats.processCPUSeconds()
        player.pause()

        let metricsB = SpikeRouteBMetrics.shared.take(sessionID)
        let gpuSamples = metricsB.gpuMs
        let elapsed = max(0.001, Double(endNS - startNS) / 1e9)
        let finalState = state.withLock { $0 }
        let routeBError: String? = if let itemErr = item.error {
            "AVPlayerItem error: \(itemErr.localizedDescription)"
        } else if !metricsB.errors.isEmpty {
            "Compositor errors: \(metricsB.errors.prefix(3).joined(separator: "; "))"
        } else if finalState.presentedVideoFrames == 0 {
            "0 frames delivered (reqs=\(metricsB.requests), inits=\(metricsB.inits), ctx=\(metricsB.ctxChanges), prerolled=\(prerolled), pTime=\(String(format: "%.2f", player.currentTime().seconds)), customComp=\(customCompDesc), status=\(item.status.rawValue))"
        } else {
            nil
        }
        let effectiveFps = Double(finalState.presentedVideoFrames) / elapsed
        let droppedPct = max(0.0, (1.0 - Double(finalState.presentedVideoFrames) / Double(expectedFrames)) * 100.0)
        let cpuMeanPct = max(0.0, (cpuEnd - cpuStart) / elapsed * 100.0)
        let cpuP95Pct = SpikeStats.percentile(finalState.cpuWindowSamplesPct, p: 0.95) ?? cpuMeanPct
        let gpuMean = SpikeStats.mean(gpuSamples)
        let gpuP95 = SpikeStats.percentile(gpuSamples, p: 0.95)
        let switchMean = SpikeStats.mean(finalState.switchLatenciesMs)
        let switchP95 = SpikeStats.percentile(finalState.switchLatenciesMs, p: 0.95)

        let eval = evaluateCellPass(
            spec: spec,
            effectiveFps: effectiveFps,
            droppedPct: droppedPct,
            switchP95Ms: switchP95,
            switchesObserved: finalState.switchLatenciesMs.count,
            switchesExpected: schedule.switches.count,
            syncSkewMaxMs: 0.0,
            timedOut: finalState.timedOut,
            error: routeBError
        )

        return SpikeCellResult(
            route: "B",
            cell: spec.name,
            width: spec.width,
            height: spec.height,
            targetFps: spec.targetFps,
            videoSourceCount: videoSpecs.count,
            durationSeconds: spec.durationSeconds,
            elapsedSeconds: elapsed,
            expectedFrames: expectedFrames,
            presentedVideoFrames: finalState.presentedVideoFrames,
            presentedTotalFrames: finalState.presentedVideoFrames,
            timerTicks: finalState.timerTicks,
            gpuBackpressureDrops: 0,
            effectiveFps: effectiveFps,
            droppedPct: droppedPct,
            cpuMeanPct: cpuMeanPct,
            cpuP95Pct: cpuP95Pct,
            gpuMeanMs: gpuMean,
            gpuP95Ms: gpuP95,
            switchLatenciesMs: finalState.switchLatenciesMs,
            switchAssignMs: finalState.switchAssignMs,
            switchMeanMs: switchMean,
            switchP95Ms: switchP95,
            switchesObserved: finalState.switchLatenciesMs.count,
            switchesExpected: schedule.switches.count,
            syncSkewMaxMs: 0.0,
            syncSkewMeanMs: 0.0,
            masterDriftMaxMs: 0.0,
            warmupMs: warmupMs,
            timedOut: finalState.timedOut,
            error: routeBError,
            passFpsAndDrops: eval.fpsDrops,
            passSwitchLatency: eval.switchLat,
            passSyncSkew: eval.skew,
            pass: eval.overall
        )
    } catch {
        _ = SpikeRouteBMetrics.shared.take(sessionID)
        return SpikeCellResult(
            route: "B",
            cell: spec.name,
            width: spec.width,
            height: spec.height,
            targetFps: spec.targetFps,
            videoSourceCount: videoSpecs.count,
            durationSeconds: spec.durationSeconds,
            elapsedSeconds: 0,
            expectedFrames: expectedFrames,
            presentedVideoFrames: 0,
            presentedTotalFrames: 0,
            timerTicks: 0,
            gpuBackpressureDrops: 0,
            effectiveFps: 0,
            droppedPct: 100,
            cpuMeanPct: 0,
            cpuP95Pct: 0,
            gpuMeanMs: nil,
            gpuP95Ms: nil,
            switchLatenciesMs: [],
            switchAssignMs: [],
            switchMeanMs: nil,
            switchP95Ms: nil,
            switchesObserved: 0,
            switchesExpected: schedule.switches.count,
            syncSkewMaxMs: 0,
            syncSkewMeanMs: 0,
            masterDriftMaxMs: 0,
            warmupMs: 0,
            timedOut: false,
            error: error.localizedDescription,
            passFpsAndDrops: false,
            passSwitchLatency: false,
            passSyncSkew: false,
            pass: false
        )
    }
}

// MARK: - Preview vs Offline Export Parity

private func renderRGBA8(_ image: CIImage, bounds: CGRect, context: CIContext) -> [UInt8] {
    let w = Int(bounds.width)
    let h = Int(bounds.height)
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    context.render(image, toBitmap: &bytes, rowBytes: w * 4, bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.rec709)
    return bytes
}

private func compareRGB8(_ a: [UInt8], _ b: [UInt8]) -> (mean: Double, max: Int) {
    let pixelCount = min(a.count, b.count) / 4
    guard pixelCount > 0 else { return (255, 255) }
    var totalDiff = 0
    var maxDiff = 0
    for i in 0..<pixelCount {
        let base = i * 4
        let dr = abs(Int(a[base]) - Int(b[base]))
        let dg = abs(Int(a[base + 1]) - Int(b[base + 1]))
        let db = abs(Int(a[base + 2]) - Int(b[base + 2]))
        totalDiff += dr + dg + db
        let m = Swift.max(dr, Swift.max(dg, db))
        if m > maxDiff { maxDiff = m }
    }
    return (Double(totalDiff) / Double(pixelCount * 3), maxDiff)
}

private func compareProbesRGB8(
    _ a: [UInt8],
    _ b: [UInt8],
    width: Int,
    height: Int,
    probesTopLeft: [CGPoint]
) -> (mean: Double, max: Int) {
    var total = 0
    var maxD = 0
    var count = 0
    for pt in probesTopLeft {
        let px = min(width - 1, max(0, Int(pt.x * Double(width))))
        // renderRGBA8 with toBitmap writes top-down rows (row 0 = top of image) matching top-left coords.
        let py = min(height - 1, max(0, Int(pt.y * Double(height))))
        let idx = (py * width + px) * 4
        let dr = abs(Int(a[idx]) - Int(b[idx]))
        let dg = abs(Int(a[idx + 1]) - Int(b[idx + 1]))
        let db = abs(Int(a[idx + 2]) - Int(b[idx + 2]))
        total += dr + dg + db
        maxD = Swift.max(maxD, Swift.max(dr, Swift.max(dg, db)))
        count += 3
    }
    return (count > 0 ? Double(total) / Double(count) : 0, maxD)
}

private func decodeOfflineFrameAt(
    url: URL,
    targetTime: CMTime,
    engine: GradeEngine
) async throws -> (image: CIImage, pts: Double) {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw LuttyError.message("No video track in \(url.lastPathComponent)")
    }
    let (naturalSize, preferredTransform, descriptions) = try await track.load(
        .naturalSize, .preferredTransform, .formatDescriptions
    )
    let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: GradeEngine.videoPixelSettings(for: descriptions)
    )
    output.alwaysCopiesSampleData = false
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? LuttyError.message("AVAssetReader failed for \(url.lastPathComponent)")
    }
    defer { if reader.status == .reading { reader.cancelReading() } }

    var heldBuffer: CVPixelBuffer?
    var heldPTS: Double = 0
    let eps = CMTime(value: 1, timescale: 1200)
    while let sample = output.copyNextSampleBuffer(), let pb = sample.imageBuffer {
        let pts = sample.presentationTimeStamp
        if CMTimeCompare(pts, CMTimeAdd(targetTime, eps)) <= 0 {
            heldBuffer = pb
            heldPTS = pts.seconds
        } else {
            break
        }
    }
    guard let pb = heldBuffer else {
        throw LuttyError.message("No frame decoded at or before \(targetTime.seconds)s for \(url.lastPathComponent)")
    }
    return (geometry.present(pb, using: engine, input: .display), heldPTS)
}

private func decodePlayerFrameAt(
    url: URL,
    targetTime: CMTime,
    engine: GradeEngine
) async throws -> (image: CIImage, pts: Double) {
    let asset = AVURLAsset(url: url)
    guard let track = try await asset.loadTracks(withMediaType: .video).first else {
        throw LuttyError.message("No video track in \(url.lastPathComponent)")
    }
    let (naturalSize, preferredTransform, descriptions) = try await track.load(
        .naturalSize, .preferredTransform, .formatDescriptions
    )
    let geometry = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform)
    let pixelSettings: [String: any Sendable] = GradeEngine.videoPixelSettings(for: descriptions)
        .mapValues { $0.intValue }
    let output = AVPlayerItemVideoOutput(pixelBufferAttributes: pixelSettings)
    let item = AVPlayerItem(asset: asset)
    item.add(output)
    let player = AVPlayer(playerItem: item)
    player.isMuted = true
    player.automaticallyWaitsToMinimizeStalling = false

    try await waitForReady(item)
    _ = await player.seek(to: targetTime, toleranceBefore: .zero, toleranceAfter: .zero)

    let deadline = ContinuousClock.now + .seconds(3)
    while ContinuousClock.now < deadline {
        var displayPTS = CMTime.invalid
        if let pb = output.copyPixelBuffer(forItemTime: targetTime, itemTimeForDisplay: &displayPTS) {
            let pts = displayPTS.isValid ? displayPTS.seconds : targetTime.seconds
            return (geometry.present(pb, using: engine, input: .display), pts)
        }
        try await Task.sleep(for: .milliseconds(5))
    }
    throw LuttyError.message("AVPlayerItemVideoOutput timed out at \(targetTime.seconds)s for \(url.lastPathComponent)")
}

private func runParityCheck(
    media: SpikeMediaSet,
    engine: GradeEngine
) async throws -> SpikeParityResult {
    let width = 1920
    let height = 1080
    let canvas = CGRect(x: 0, y: 0, width: width, height: height)
    let layout = CompositeLayout.builtIn(id: "presenter")!
    let targetSeconds = 1.0
    let targetTime = CMTime(seconds: targetSeconds, preferredTimescale: 600)
    let bgImage = try engine.openStill(media.backgroundStillURL)

    // 1. Route A preview path at t = 1.0 s
    let previewCam = try await decodePlayerFrameAt(url: media.cameraURL, targetTime: targetTime, engine: engine)
    let previewScreen = try await decodePlayerFrameAt(url: media.screenURL, targetTime: targetTime, engine: engine)
    let previewComposed = CompositeSpikeRenderer.compose(
        layout: layout,
        sources: [.background: bgImage, .camera: previewCam.image, .focus: previewScreen.image],
        canvas: canvas
    )
    let previewBytes = renderRGBA8(previewComposed, bounds: canvas, context: engine.context)

    // 2. Offline AVAssetReader -> same compose -> pre-encode check
    let exportCam = try await decodeOfflineFrameAt(url: media.cameraURL, targetTime: targetTime, engine: engine)
    let exportScreen = try await decodeOfflineFrameAt(url: media.screenURL, targetTime: targetTime, engine: engine)
    let exportComposed = CompositeSpikeRenderer.compose(
        layout: layout,
        sources: [.background: bgImage, .camera: exportCam.image, .focus: exportScreen.image],
        canvas: canvas
    )
    let exportPreBytes = renderRGBA8(exportComposed, bounds: canvas, context: engine.context)
    let preDelta = compareRGB8(previewBytes, exportPreBytes)

    // 3. Offline AVAssetWriter (with ExportDither.apply8Bit) -> decode back -> post-encode check
    let exportURL = media.directory.appendingPathComponent("parity-export.mov")
    if FileManager.default.fileExists(atPath: exportURL.path) {
        try FileManager.default.removeItem(at: exportURL)
    }
    let writer = try AVAssetWriter(outputURL: exportURL, fileType: .mov)
    let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ],
        AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: 16_000_000,
            AVVideoExpectedSourceFrameRateKey: 30,
        ],
    ])
    writerInput.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: writerInput,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
    )
    writer.add(writerInput)
    guard writer.startWriting() else {
        throw writer.error ?? LuttyError.message("Parity writer failed to start.")
    }
    writer.startSession(atSourceTime: .zero)

    let dithered = CompositeSpikeRenderer.apply8BitDither(exportComposed, seed: 0)
    for frameIndex in 0..<3 {
        while !writerInput.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(2))
        }
        var pb: CVPixelBuffer?
        guard let pool = adaptor.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) == kCVReturnSuccess,
              let buffer = pb else {
            throw LuttyError.message("Parity pool failed.")
        }
        engine.context.render(dithered, to: buffer, bounds: canvas, colorSpace: GradeEngine.rec709)
        let pts = CMTime(value: Int64(frameIndex) * 20, timescale: 600)
        guard adaptor.append(buffer, withPresentationTime: pts) else {
            throw writer.error ?? LuttyError.message("Parity append failed.")
        }
    }
    writer.endSession(atSourceTime: CMTime(value: 60, timescale: 600))
    writerInput.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else {
        throw writer.error ?? LuttyError.message("Parity writer did not complete.")
    }

    let decodedExport = try await decodeOfflineFrameAt(url: exportURL, targetTime: .zero, engine: engine)
    let postBytes = renderRGBA8(decodedExport.image, bounds: canvas, context: engine.context)
    let postFull = compareRGB8(previewBytes, postBytes)

    // Probe slot centers (camera circle center, focus center) and 3 canvas corners.
    let probes = [
        CGPoint(x: 0.13, y: 0.215), // camera circle center
        CGPoint(x: 0.54, y: 0.50),  // focus panel center
        CGPoint(x: 0.98, y: 0.02),  // top-right background corner
        CGPoint(x: 0.02, y: 0.98),  // bottom-left background corner
        CGPoint(x: 0.98, y: 0.98),  // bottom-right background corner
    ]
    let postProbes = compareProbesRGB8(previewBytes, postBytes, width: width, height: height, probesTopLeft: probes)

    let passPre = preDelta.mean == 0.0 && preDelta.max == 0
    let passPost = postFull.mean <= 2.0
    return SpikeParityResult(
        width: width,
        height: height,
        timestampSeconds: targetSeconds,
        previewPTS: ["camera": previewCam.pts, "screen": previewScreen.pts],
        exportPTS: ["camera": exportCam.pts, "screen": exportScreen.pts],
        preEncodeMeanRGB8Delta: preDelta.mean,
        preEncodeMaxRGB8Delta: preDelta.max,
        postEncodeFullMeanRGB8Delta: postFull.mean,
        postEncodeFullMaxRGB8Delta: postFull.max,
        postEncodeProbesMeanRGB8Delta: postProbes.mean,
        postEncodeProbesMaxRGB8Delta: postProbes.max,
        passPreEncode: passPre,
        passPostEncode: passPost,
        pass: passPre && passPost
    )
}

// MARK: - Env-Gated Swift Testing Harness

@Suite(.timeLimit(.minutes(2)))
struct CompositePlaybackSpikeTests {
    @Test(
        .tags(.media),
        .mediaTest,
        .enabled(if: ProcessInfo.processInfo.environment["LUTTY_COMPOSITE_SPIKE"] == "1")
    )
    func runCompositePlaybackSpike() async throws {
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical],
            reason: "Plan 80 Stage 0 Composite playback spike"
        )
        defer { ProcessInfo.processInfo.endActivity(activity) }

        let overallStart = DispatchTime.now().uptimeNanoseconds
        let loadBefore = SpikeStats.loadAverages()
        let env = ProcessInfo.processInfo.environment
        let useBundled = env["LUTTY_COMPOSITE_SPIKE_BUNDLED"] == "1"
        let keepFixtures = env["LUTTY_COMPOSITE_SPIKE_KEEP"] == "1"
        let customDir = env["LUTTY_COMPOSITE_SPIKE_MEDIA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        let outPath = env["LUTTY_COMPOSITE_SPIKE_OUT"]

        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            throw LuttyError.message("No Metal device available for Composite playback spike.")
        }
        let ciContext = CIContext(mtlDevice: device, options: GradeEngine.contextOptions)
        let engine = GradeEngine(context: ciContext)

        let genStart = DispatchTime.now().uptimeNanoseconds
        let media = try await SpikeFixtureGenerator.prepare(
            useBundled: useBundled,
            customDir: customDir,
            keepDirectory: keepFixtures,
            ciContext: ciContext
        )
        let genMs = Double(DispatchTime.now().uptimeNanoseconds - genStart) / 1e6
        defer {
            if media.ownsDirectory {
                try? FileManager.default.removeItem(at: media.directory)
            }
        }

        let cellSpecs: [SpikeCellSpec] = [
            SpikeCellSpec(name: "1080p30_3src", width: 1920, height: 1080, targetFps: 30, durationSeconds: 5.0, fourVideoSources: false),
            SpikeCellSpec(name: "4K30_3src", width: 3840, height: 2160, targetFps: 30, durationSeconds: 5.0, fourVideoSources: false),
            SpikeCellSpec(name: "4K30_4vid", width: 3840, height: 2160, targetFps: 30, durationSeconds: 5.0, fourVideoSources: true),
        ]

        var cellResults: [SpikeCellResult] = []
        for spec in cellSpecs {
            let res = await runRouteACell(
                spec: spec,
                media: media,
                device: device,
                commandQueue: commandQueue,
                engine: engine
            )
            cellResults.append(res)
        }
        for spec in cellSpecs {
            let res = await runRouteBCell(spec: spec, media: media, engine: engine)
            cellResults.append(res)
        }

        let parity = try await runParityCheck(media: media, engine: engine)
        let loadAfter = SpikeStats.loadAverages()
        let totalElapsed = Double(DispatchTime.now().uptimeNanoseconds - overallStart) / 1e9

        let formatter = ISO8601DateFormatter()
        let report = SpikeReport(
            timestamp: formatter.string(from: Date()),
            mediaMode: media.mediaMode,
            fixtureGenerationMs: genMs,
            totalElapsedSeconds: totalElapsed,
            host: SpikeStats.hostInfo(loadBefore: loadBefore, loadAfter: loadAfter),
            cells: cellResults,
            parity: parity
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let jsonData = try encoder.encode(report)
        let jsonString = String(decoding: jsonData, as: UTF8.self)
        if let outPath, !outPath.isEmpty {
            let pretty = JSONEncoder()
            pretty.outputFormatting = [.prettyPrinted, .sortedKeys]
            try pretty.encode(report).write(to: URL(fileURLWithPath: outPath))
        }
        print("COMPOSITE_SPIKE_JSON:\(jsonString)")

        // Confirm the harness actually produced measurements (thresholds are reported as pass/fail in the table).
        #expect(cellResults.count == 6)
    }
}
