@preconcurrency import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Vision
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Async AVFoundation + Vision analysis driver for Single-Recording Composite region detection
/// and leading/trailing silence measurement (Plan 81).
///
/// Virtual regions carved from a single recording share `offsetSeconds = 0` by definition and
/// never require audio cross-correlation sync against sibling regions from the same file.
public enum CompositeAnalysis {
    /// Returns `false` when `lhs` and `rhs` come from the same underlying recording file
    /// (zero sync offset by definition — audio sync must be skipped for sibling regions).
    public static func requiresAudioSync(
        between lhs: CompositeSource,
        and rhs: CompositeSource,
        baseDirectory: URL? = nil
    ) -> Bool {
        let lhsURL = lhs.resolvedURL(relativeTo: baseDirectory)
        let rhsURL = rhs.resolvedURL(relativeTo: baseDirectory)
        if lhsURL == rhsURL {
            return false
        }
        return true
    }

    /// Outcome of measuring speech ranges for the primary voice, distinguishing a completed
    /// measurement with no recognised speech from a read/analysis failure.
    package enum PrimaryVoiceSpeechResult: Equatable, Sendable {
        case measured([String: [SpeechActivityRange]])
        case failed
    }

    /// Measures speech activity ranges (in edited seconds) for the primary voice of `project`
    /// using Match Audio's speech classifier, cached through `AnalysisCache`.
    ///
    /// Returns `.measured([:])` when ducking is off, there is no music source, there is no primary
    /// voice, or the voice measured with no recognised speech; returns `.failed` when the file is
    /// missing or profiling fails.
    package static func measurePrimaryVoiceSpeech(
        for project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        baseDirectory: URL? = nil,
        cache: AnalysisCache? = .shared
    ) async throws -> PrimaryVoiceSpeechResult {
        try Task.checkCancellation()
        guard CompositePlanner.hasDuckableMusic(in: project),
              let primaryVoiceID = CompositePlanner.resolvePrimaryVoiceID(in: project),
              let source = project.source(forID: primaryVoiceID),
              !source.isStillImage else {
            return .measured([:])
        }

        let effectiveBase: URL?
        if let baseDirectory {
            effectiveBase = baseDirectory.standardizedFileURL
        } else if let sessionDir = project.sourceSessionDirectory,
                  !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            effectiveBase = URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        } else {
            effectiveBase = nil
        }

        let url = source.resolvedURL(relativeTo: effectiveBase)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return .failed
        }

        var duration = sourceDurations[primaryVoiceID]
        if duration == nil, source.durationSeconds == nil,
           sourceEdits[primaryVoiceID]?.timeMap == nil,
           source.trimStartSeconds != nil || source.trimEndSeconds != nil {
            let asset = try? await MediaFormats.prepareVideoAsset(url, preciseTiming: true)
            if let probed = try? await asset?.load(.duration), probed.isNumeric, probed > .zero {
                duration = probed
            }
        }

        let timeMap = CompositePlanner.effectiveTimeMap(
            for: source,
            duration: duration,
            sourceEdits: sourceEdits
        )

        do {
            let result = try await AudioMatchProfiler.profile(
                url: url,
                timeMap: timeMap,
                cache: cache
            )
            // The project says this is a voice. If none is recognised, the music goes down for all of it.
            guard !result.profile.speechRanges.isEmpty else { return .measured([:]) }
            return .measured([primaryVoiceID: result.profile.speechRanges])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .failed
        }
    }

    /// Measures speech activity ranges (in edited seconds) for the primary voice of `project`
    /// using Match Audio's speech classifier, cached through `AnalysisCache`.
    ///
    /// Returns an empty dictionary when ducking is off, there is no music source, there is no primary
    /// voice, or the voice cannot be measured (in which case `CompositePlanner.plan` keeps clip-span ducking).
    package static func measurePrimaryVoiceSpeechRanges(
        for project: CompositeProject,
        sourceDurations: [String: CMTime] = [:],
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        baseDirectory: URL? = nil,
        cache: AnalysisCache? = .shared
    ) async throws -> [String: [SpeechActivityRange]] {
        switch try await measurePrimaryVoiceSpeech(
            for: project,
            sourceDurations: sourceDurations,
            sourceEdits: sourceEdits,
            baseDirectory: baseDirectory,
            cache: cache
        ) {
        case .measured(let ranges): return ranges
        case .failed: return [:]
        }
    }

    /// Samples evenly spaced frames across `recordingURL`, computes edge/flatness/highlight metrics
    /// and Vision face/landmark/text observations, scans audio silence bounds, and returns the
    /// analyzed `CompositeRegionDetectionResult`.
    public static func detectRegions(
        at recordingURL: URL,
        sampleCount: Int = 8,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> CompositeRegionDetectionResult {
        try Task.checkCancellation()
        let url = recordingURL.standardizedFileURL

        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LuttyError.message("Recording file not found: \(url.path)")
        }

        // Handle still-image inputs gracefully as a single 1-sample observation.
        if MediaFormats.isStill(url) {
            progress?(0.1)
            guard let cgImage = loadStillCGImage(at: url) else {
                throw LuttyError.message("Could not decode image at \(url.lastPathComponent).")
            }
            let frameSize = CGSize(width: cgImage.width, height: cgImage.height)
            let observation = analyzeFrame(cgImage, at: 0)
            progress?(1.0)
            return CompositeRegions.analyze(
                samples: [observation],
                frameSize: frameSize,
                durationSeconds: 0,
                recordingPath: url.path,
                silenceTrimStart: nil,
                silenceTrimEnd: nil,
                minStableSamples: 1,
                hasAudio: false
            )
        }

        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isVideo(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset(preciseTiming: true)
        } else {
            prepared = nil
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }
        defer { _ = prepared }

        try Task.checkCancellation()
        let duration = try await asset.load(.duration)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let hasAudio = !audioTracks.isEmpty

        guard let videoTrack = videoTracks.first else {
            progress?(1.0)
            return CompositeRegionDetectionResult(
                recordingPath: url.path,
                frameWidth: 0,
                frameHeight: 0,
                durationSeconds: max(0, duration.isNumeric ? duration.seconds : 0),
                sampleCount: 0,
                stretches: [],
                hasAudio: hasAudio
            )
        }

        let (rawSize, preferredTransform) = try await videoTrack.load(.naturalSize, .preferredTransform)
        let geometry = VideoFrameGeometry(naturalSize: rawSize, orientation: preferredTransform)
        let naturalSize = geometry.bounds.size
        let durationSeconds = (duration.isNumeric && duration.seconds.isFinite && duration.seconds > 0)
            ? duration.seconds
            : 0.0

        guard durationSeconds > 0 else {
            progress?(1.0)
            return CompositeRegionDetectionResult(
                recordingPath: url.path,
                frameWidth: max(0, Int(naturalSize.width.rounded())),
                frameHeight: max(0, Int(naturalSize.height.rounded())),
                durationSeconds: 0,
                sampleCount: 0,
                stretches: [],
                hasAudio: hasAudio
            )
        }

        let clampedSamples = max(1, min(sampleCount, 120))
        let timestamps: [Double] = (0..<clampedSamples).map { idx in
            let frac = (Double(idx) + 0.5) / Double(clampedSamples)
            return min(max(0, durationSeconds - 1e-3), max(0, frac * durationSeconds))
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 360)
        let tolerance = CMTime(seconds: min(0.25, max(0.02, durationSeconds / Double(clampedSamples * 4))), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        var observations: [CompositeRegionSampleObservation] = []
        observations.reserveCapacity(timestamps.count)

        for (idx, seconds) in timestamps.enumerated() {
            try Task.checkCancellation()
            let cmTime = CMTime(seconds: seconds, preferredTimescale: 600)
            do {
                let (cgImage, _) = try await generator.image(at: cmTime)
                try Task.checkCancellation()
                let obs = analyzeFrame(cgImage, at: seconds)
                observations.append(obs)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Skip undecodable individual frames gracefully so one corrupt timestamp doesn't abort analysis.
                continue
            }
            progress?(Double(idx + 1) / Double(timestamps.count + 1))
        }

        try Task.checkCancellation()
        let silenceBounds: (start: Double?, end: Double?)
        if hasAudio {
            do {
                silenceBounds = try await findSilenceBounds(for: asset)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                silenceBounds = (start: nil, end: nil)
            }
        } else {
            silenceBounds = (start: nil, end: nil)
        }
        try Task.checkCancellation()

        let result = CompositeRegions.analyze(
            samples: observations,
            frameSize: naturalSize,
            durationSeconds: durationSeconds,
            recordingPath: url.path,
            silenceTrimStart: silenceBounds.start,
            silenceTrimEnd: silenceBounds.end,
            minStableSamples: observations.count >= 3 ? 2 : 1,
            hasAudio: hasAudio
        )
        progress?(1.0)
        return result
    }

    /// Scans the first audio track of `recordingURL` with a lightweight 16 kHz per-channel
    /// `AVAssetReader` RMS sweep to propose leading/trailing silence trim bounds.
    /// Returns `(nil, nil)` safely for recordings with no audio track, silent clips, or short clips.
    public static func findSilenceBounds(
        at recordingURL: URL,
        thresholdDB: Double = -52.0,
        windowSeconds: Double = 0.05,
        minimumTrimSeconds: Double = 0.25,
        paddingSeconds: Double = 0.15
    ) async throws -> (start: Double?, end: Double?) {
        try Task.checkCancellation()
        let url = recordingURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path), !MediaFormats.isStill(url) else {
            return (nil, nil)
        }

        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isVideo(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset(preciseTiming: true)
        } else {
            prepared = nil
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }
        defer { _ = prepared }

        return try await findSilenceBounds(
            for: asset,
            thresholdDB: thresholdDB,
            windowSeconds: windowSeconds,
            minimumTrimSeconds: minimumTrimSeconds,
            paddingSeconds: paddingSeconds
        )
    }

    /// Measures the padded active audio span `[start, end]` in native seconds of `recordingURL`
    /// using per-channel max RMS and a peak-relative threshold (`max(thresholdDB, peak - 35 dB)`).
    /// Returns `nil` when the file has no audio track or no sound above the noise floor.
    public static func findActiveAudioSpan(
        at recordingURL: URL,
        thresholdDB: Double = -52.0,
        windowSeconds: Double = 0.05,
        paddingSeconds: Double = 0.15
    ) async throws -> (start: Double, end: Double)? {
        try Task.checkCancellation()
        let url = recordingURL.standardizedFileURL
        guard FileManager.default.fileExists(atPath: url.path), !MediaFormats.isStill(url) else {
            return nil
        }

        let prepared: MediaFormats.PreparedVideo?
        let asset: AVURLAsset
        if MediaFormats.isVideo(url) {
            let prep = try await MediaFormats.prepareVideoWithWarnings(url)
            prepared = prep
            asset = prep.makeAsset(preciseTiming: true)
        } else {
            prepared = nil
            asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        }
        defer { _ = prepared }

        return try await findActiveAudioSpan(
            for: asset,
            thresholdDB: thresholdDB,
            windowSeconds: windowSeconds,
            paddingSeconds: paddingSeconds
        )?.span
    }

    private static func findSilenceBounds(
        for asset: AVURLAsset,
        thresholdDB: Double = -52.0,
        windowSeconds: Double = 0.05,
        minimumTrimSeconds: Double = 0.25,
        paddingSeconds: Double = 0.15
    ) async throws -> (start: Double?, end: Double?) {
        guard let measured = try await findActiveAudioSpan(
            for: asset,
            thresholdDB: thresholdDB,
            windowSeconds: windowSeconds,
            paddingSeconds: paddingSeconds
        ) else {
            return (nil, nil)
        }
        guard measured.totalDuration > minimumTrimSeconds * 1.5 else {
            return (nil, nil)
        }

        let trimStart: Double? = measured.span.start >= minimumTrimSeconds ? measured.span.start : nil
        let trimEnd: Double? = (measured.totalDuration - measured.span.end) >= minimumTrimSeconds ? measured.span.end : nil

        if let s = trimStart, let e = trimEnd, s >= e - 0.1 {
            return (nil, nil)
        }
        return (trimStart, trimEnd)
    }

    private static func findActiveAudioSpan(
        for asset: AVURLAsset,
        thresholdDB: Double = -52.0,
        windowSeconds: Double = 0.05,
        paddingSeconds: Double = 0.15
    ) async throws -> (span: (start: Double, end: Double), totalDuration: Double)? {
        try Task.checkCancellation()
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        guard let audioTrack = audioTracks.first else {
            return nil
        }

        let duration = try await asset.load(.duration)
        let totalDuration = (duration.isNumeric && duration.seconds.isFinite && duration.seconds > 0)
            ? duration.seconds
            : 0
        guard totalDuration > 0 else {
            return nil
        }

        let sampleRate = 16_000.0
        let windowFrames = max(64, Int((windowSeconds * sampleRate).rounded()))

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            return nil
        }

        // Preserve native channel count so single-channel stereo USB interfaces are not attenuated by mono downmix.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { return nil }
        reader.add(output)
        guard reader.startReading() else { return nil }
        defer { reader.cancelReading() }

        var channelSumSquares: [Double] = [0.0]
        var framesInWindow = 0
        var windowRMS: [Double] = []
        var scratchFloats: [Float] = []

        func finalizeWindow() {
            guard framesInWindow > 0 else { return }
            var maxRMS = 0.0
            let denom = Double(framesInWindow)
            for idx in channelSumSquares.indices {
                let rms = sqrt(channelSumSquares[idx] / denom)
                if rms > maxRMS { maxRMS = rms }
                channelSumSquares[idx] = 0
            }
            windowRMS.append(maxRMS)
            framesInWindow = 0
        }

        while let sampleBuffer = output.copyNextSampleBuffer() {
            if Task.isCancelled {
                throw CancellationError()
            }
            let channelCount: Int = {
                if let desc = CMSampleBufferGetFormatDescription(sampleBuffer),
                   let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(desc)?.pointee {
                    return max(1, Int(asbd.mChannelsPerFrame))
                }
                return max(1, channelSumSquares.count)
            }()
            if channelSumSquares.count != channelCount {
                finalizeWindow()
                channelSumSquares = [Double](repeating: 0, count: channelCount)
            }

            guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { continue }
            let totalBytes = CMBlockBufferGetDataLength(blockBuffer)
            let floatCount = totalBytes / MemoryLayout<Float>.size
            let frameCount = floatCount / channelCount
            guard frameCount > 0 else { continue }
            if scratchFloats.count < floatCount {
                scratchFloats = [Float](repeating: 0, count: floatCount)
            }
            let copyBytes = frameCount * channelCount * MemoryLayout<Float>.size
            let status: OSStatus = scratchFloats.withUnsafeMutableBytes { rawBuffer in
                guard let baseAddress = rawBuffer.baseAddress else {
                    return kCMBlockBufferBadPointerParameterErr
                }
                return CMBlockBufferCopyDataBytes(
                    blockBuffer,
                    atOffset: 0,
                    dataLength: copyBytes,
                    destination: baseAddress
                )
            }
            guard status == kCMBlockBufferNoErr else { continue }
            for frame in 0..<frameCount {
                let base = frame * channelCount
                for ch in 0..<channelCount {
                    let s = Double(scratchFloats[base + ch])
                    if s.isFinite {
                        channelSumSquares[ch] += s * s
                    }
                }
                framesInWindow += 1
                if framesInWindow >= windowFrames {
                    finalizeWindow()
                }
            }
        }
        finalizeWindow()

        let minFloorRMS = pow(10.0, thresholdDB / 20.0)
        let peakRMS = windowRMS.max() ?? 0
        guard peakRMS >= minFloorRMS else {
            return nil
        }
        // Track quiet speakers without triggering on room hum by combining an absolute noise floor with peak - 35 dB.
        let effectiveThreshold = max(minFloorRMS, peakRMS * pow(10.0, -35.0 / 20.0))
        guard let firstActive = windowRMS.firstIndex(where: { $0 >= effectiveThreshold }),
              let lastActive = windowRMS.lastIndex(where: { $0 >= effectiveThreshold }) else {
            return nil
        }

        let actualWindowDuration = Double(windowFrames) / sampleRate
        let pad = max(0, paddingSeconds)
        let activeStart = max(0, Double(firstActive) * actualWindowDuration - pad)
        let activeEnd = min(totalDuration, Double(lastActive + 1) * actualWindowDuration + pad)
        guard activeEnd > activeStart else {
            return nil
        }
        return ((activeStart, activeEnd), totalDuration)
    }

    // MARK: - Per-Frame Pixel & Vision Analysis

    private struct RasterBuffer {
        let width: Int
        let height: Int
        let rgba: [UInt8]
        let luma: [Float]
    }

    private static func analyzeFrame(
        _ cgImage: CGImage,
        at timeSeconds: Double
    ) -> CompositeRegionSampleObservation {
        let raster = downsampleRGBA(cgImage, maxWidth: 320, maxHeight: 180)
        let (rowEdges, colEdges, rowFlat, colFlat) = computeEdgeAndFlatnessProfiles(raster)
        let faces = detectFaces(in: cgImage)
        let ocrTexts = detectText(in: cgImage)

        // Segment candidate panels using global profiles plus local per-strip gap scans.
        let globalPanels = CompositeRegions.findCandidatePanels(
            rowEdgeProfile: rowEdges,
            colEdgeProfile: colEdges,
            frameSize: CGSize(width: cgImage.width, height: cgImage.height),
            faceRects: faces.map(\.rect),
            rowFlatnessProfile: rowFlat,
            colFlatnessProfile: colFlat
        )
        let refinedPanels = refinePanelsWithLocalGaps(globalPanels, raster: raster, faces: faces.map(\.rect))
        let metrics = refinedPanels.map { measurePanelMetrics($0, in: raster) }

        return CompositeRegionSampleObservation(
            timeSeconds: timeSeconds,
            rowEdgeProfile: rowEdges,
            colEdgeProfile: colEdges,
            rowFlatnessProfile: rowFlat,
            colFlatnessProfile: colFlat,
            faces: faces,
            ocrTexts: ocrTexts,
            panelMetrics: metrics,
            predetectedPanels: refinedPanels
        )
    }

    private static func downsampleRGBA(_ cgImage: CGImage, maxWidth: Int, maxHeight: Int) -> RasterBuffer {
        let srcW = max(1, cgImage.width)
        let srcH = max(1, cgImage.height)
        let scale = min(1.0, min(Double(maxWidth) / Double(srcW), Double(maxHeight) / Double(srcH)))
        let w = max(4, Int((Double(srcW) * scale).rounded()))
        let h = max(4, Int((Double(srcH) * scale).rounded()))

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: w,
                      height: h,
                      bitsPerComponent: 8,
                      bytesPerRow: w * 4,
                      space: GradeEngine.sRGB,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return
            }
            ctx.interpolationQuality = .low
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        }

        var luma = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            let r = Float(rgba[i * 4 + 0])
            let g = Float(rgba[i * 4 + 1])
            let b = Float(rgba[i * 4 + 2])
            luma[i] = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
        }
        return RasterBuffer(width: w, height: h, rgba: rgba, luma: luma)
    }

    private static func dominantMarginRGB(in raster: RasterBuffer) -> (r: Int, g: Int, b: Int)? {
        let w = raster.width
        let h = raster.height
        guard w >= 2, h >= 2 else { return nil }
        let rgba = raster.rgba
        let corners = [
            0,
            (w - 1) * 4,
            ((h - 1) * w) * 4,
            ((h - 1) * w + (w - 1)) * 4,
        ].map { (r: Int(rgba[$0]), g: Int(rgba[$0 + 1]), b: Int(rgba[$0 + 2])) }

        for candidate in corners {
            let matches = corners.filter {
                abs($0.r - candidate.r) <= 14 && abs($0.g - candidate.g) <= 14 && abs($0.b - candidate.b) <= 14
            }
            if matches.count >= 3 {
                let r = matches.reduce(0) { $0 + $1.r } / matches.count
                let g = matches.reduce(0) { $0 + $1.g } / matches.count
                let b = matches.reduce(0) { $0 + $1.b } / matches.count
                return (r, g, b)
            }
        }
        return nil
    }

    private static func computeEdgeAndFlatnessProfiles(
        _ raster: RasterBuffer
    ) -> (rowEdges: [Double], colEdges: [Double], rowFlat: [Double], colFlat: [Double]) {
        let w = raster.width
        let h = raster.height
        let luma = raster.luma
        let rgba = raster.rgba

        var rowEdges = [Double](repeating: 0, count: h)
        var colEdges = [Double](repeating: 0, count: w)
        var rowFlat = [Double](repeating: 0, count: h)
        var colFlat = [Double](repeating: 0, count: w)

        guard w >= 2, h >= 2 else {
            return (rowEdges, colEdges, rowFlat, colFlat)
        }

        let marginRGB = dominantMarginRGB(in: raster)
        var rowFlatCounts = [Int](repeating: 0, count: h)
        var colFlatCounts = [Int](repeating: 0, count: w)
        let flatRGBThreshold = 8
        let marginRGBThreshold = 18

        for y in 0..<h {
            let rowStart = y * w
            let nextRowStart = min(h - 1, y + 1) * w
            var rowGradSum: Float = 0
            var rowNonMarginCount = 0
            let refOff = (rowStart + w / 2) * 4
            let refR = Int(rgba[refOff])
            let refG = Int(rgba[refOff + 1])
            let refB = Int(rgba[refOff + 2])

            for x in 0..<w {
                let idx = rowStart + x
                let c = luma[idx]
                let right = luma[rowStart + min(w - 1, x + 1)]
                let down = luma[nextRowStart + x]
                let gx = abs(right - c)
                let gy = abs(down - c)
                let grad = min(1.0, gx + gy)

                rowGradSum += grad
                colEdges[x] += Double(grad)

                let off = idx * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])
                let rOff = (rowStart + min(w - 1, x + 1)) * 4
                let stepDiff = max(abs(Int(rgba[rOff]) - r), max(abs(Int(rgba[rOff + 1]) - g), abs(Int(rgba[rOff + 2]) - b)))
                let refDiff = max(abs(r - refR), max(abs(g - refG), abs(b - refB)))
                if refDiff <= flatRGBThreshold && stepDiff <= flatRGBThreshold {
                    rowFlatCounts[y] += 1
                }
                if let bg = marginRGB {
                    let bgDiff = max(abs(r - bg.r), max(abs(g - bg.g), abs(b - bg.b)))
                    if bgDiff > marginRGBThreshold {
                        rowNonMarginCount += 1
                    }
                }
            }
            var edgeScore = Double(rowGradSum) / Double(w)
            var flatFrac = Double(rowFlatCounts[y]) / Double(w)
            let nonMarginFrac = Double(rowNonMarginCount) / Double(w)
            // Solid-color panels whose rows differ from the uniform margin color stay active even with zero interior gradient.
            if marginRGB != nil && nonMarginFrac >= 0.08 {
                if flatFrac >= 0.94 {
                    flatFrac = 0.0
                }
                edgeScore = max(edgeScore, nonMarginFrac * 0.15)
            }
            rowEdges[y] = edgeScore
            rowFlat[y] = flatFrac
        }

        for x in 0..<w {
            var edgeScore = colEdges[x] / Double(h)
            let refOff = ((h / 2) * w + x) * 4
            let refR = Int(rgba[refOff])
            let refG = Int(rgba[refOff + 1])
            let refB = Int(rgba[refOff + 2])
            var colNonMarginCount = 0

            for y in 0..<h {
                let off = (y * w + x) * 4
                let r = Int(rgba[off])
                let g = Int(rgba[off + 1])
                let b = Int(rgba[off + 2])
                let dOff = (min(h - 1, y + 1) * w + x) * 4
                let stepDiff = max(abs(Int(rgba[dOff]) - r), max(abs(Int(rgba[dOff + 1]) - g), abs(Int(rgba[dOff + 2]) - b)))
                let refDiff = max(abs(r - refR), max(abs(g - refG), abs(b - refB)))
                if refDiff <= flatRGBThreshold && stepDiff <= flatRGBThreshold {
                    colFlatCounts[x] += 1
                }
                if let bg = marginRGB {
                    let bgDiff = max(abs(r - bg.r), max(abs(g - bg.g), abs(b - bg.b)))
                    if bgDiff > marginRGBThreshold {
                        colNonMarginCount += 1
                    }
                }
            }
            var flatFrac = Double(colFlatCounts[x]) / Double(h)
            let nonMarginFrac = Double(colNonMarginCount) / Double(h)
            if marginRGB != nil && nonMarginFrac >= 0.08 {
                if flatFrac >= 0.94 {
                    flatFrac = 0.0
                }
                edgeScore = max(edgeScore, nonMarginFrac * 0.15)
            }
            colEdges[x] = edgeScore
            colFlat[x] = flatFrac
        }

        return (rowEdges, colEdges, rowFlat, colFlat)
    }

    /// Scans inside each multi-part strip (for example a right-hand gallery column beside a shared screen)
    /// for local row or column flat gaps that global profiles missed.
    private static func refinePanelsWithLocalGaps(
        _ panels: [CompositeRect],
        raster: RasterBuffer,
        faces: [CompositeRect]
    ) -> [CompositeRect] {
        guard panels.count >= 2 else { return panels }
        let w = raster.width
        let h = raster.height
        let luma = raster.luma
        let rgba = raster.rgba
        let marginRGB = dominantMarginRGB(in: raster)

        var refined: [CompositeRect] = []
        for panel in panels {
            let x0 = max(0, min(w - 1, Int((panel.x * Double(w)).rounded(.down))))
            let x1 = max(x0 + 1, min(w, Int(((panel.x + panel.width) * Double(w)).rounded(.up))))
            let y0 = max(0, min(h - 1, Int((panel.y * Double(h)).rounded(.down))))
            let y1 = max(y0 + 1, min(h, Int(((panel.y + panel.height) * Double(h)).rounded(.up))))
            let pw = x1 - x0
            let ph = y1 - y0

            // Only attempt local vertical split on tall narrow side strips (e.g. meeting participant strip).
            if panel.width <= 0.40 && panel.height >= 0.45 && pw >= 6 && ph >= 18 {
                var localRowEdges = [Double](repeating: 0, count: ph)
                var localRowFlat = [Double](repeating: 0, count: ph)
                let flatRGBThr = 8
                let marginRGBThr = 18

                for dy in 0..<ph {
                    let y = y0 + dy
                    let nextY = min(h - 1, y + 1)
                    let refOff = (y * w + x0 + pw / 2) * 4
                    let refR = Int(rgba[refOff])
                    let refG = Int(rgba[refOff + 1])
                    let refB = Int(rgba[refOff + 2])
                    var gradSum: Float = 0
                    var flatCount = 0
                    var nonMarginCount = 0
                    for x in x0..<x1 {
                        let idx = y * w + x
                        let c = luma[idx]
                        let r = luma[y * w + min(x1 - 1, x + 1)]
                        let d = luma[nextY * w + x]
                        gradSum += min(1.0, abs(r - c) + abs(d - c))

                        let off = idx * 4
                        let pr = Int(rgba[off])
                        let pg = Int(rgba[off + 1])
                        let pb = Int(rgba[off + 2])
                        let rOff = (y * w + min(x1 - 1, x + 1)) * 4
                        let stepDiff = max(abs(Int(rgba[rOff]) - pr), max(abs(Int(rgba[rOff + 1]) - pg), abs(Int(rgba[rOff + 2]) - pb)))
                        let refDiff = max(abs(pr - refR), max(abs(pg - refG), abs(pb - refB)))
                        if refDiff <= flatRGBThr && stepDiff <= flatRGBThr {
                            flatCount += 1
                        }
                        if let bg = marginRGB {
                            let bgDiff = max(abs(pr - bg.r), max(abs(pg - bg.g), abs(pb - bg.b)))
                            if bgDiff > marginRGBThr {
                                nonMarginCount += 1
                            }
                        }
                    }
                    var edgeScore = Double(gradSum) / Double(pw)
                    var flatFrac = Double(flatCount) / Double(pw)
                    let nonMarginFrac = Double(nonMarginCount) / Double(pw)
                    if marginRGB != nil && nonMarginFrac >= 0.12 {
                        if flatFrac >= 0.94 {
                            flatFrac = 0.0
                        }
                        edgeScore = max(edgeScore, nonMarginFrac * 0.15)
                    }
                    localRowEdges[dy] = edgeScore
                    localRowFlat[dy] = flatFrac
                }

                let subSpans = CompositeRegions.activeSpans(profile: localRowEdges, flatness: localRowFlat)
                if subSpans.count >= 2 {
                    for span in subSpans {
                        let subY = panel.y + span.start * panel.height
                        let subH = (span.end - span.start) * panel.height
                        if subH >= 0.04 {
                            refined.append(CompositeRect(x: panel.x, y: subY, width: panel.width, height: subH))
                        }
                    }
                    continue
                }
            }
            _ = faces
            refined.append(panel)
        }
        return refined
    }

    private static func measurePanelMetrics(
        _ rect: CompositeRect,
        in raster: RasterBuffer
    ) -> CompositeRegionPanelMetrics {
        let w = raster.width
        let h = raster.height
        let x0 = max(0, min(w - 2, Int((rect.x * Double(w)).rounded(.down))))
        let x1 = max(x0 + 2, min(w, Int(((rect.x + rect.width) * Double(w)).rounded(.up))))
        let y0 = max(0, min(h - 2, Int((rect.y * Double(h)).rounded(.down))))
        let y1 = max(y0 + 2, min(h, Int(((rect.y + rect.height) * Double(h)).rounded(.up))))

        let luma = raster.luma
        let rgba = raster.rgba

        var totalPixels = 0
        var flatPixels = 0
        var sharpPixels = 0
        var midTexturePixels = 0

        let flatThreshold: Float = 6.0 / 255.0
        let sharpThreshold: Float = 42.0 / 255.0

        for y in y0..<(y1 - 1) {
            let row = y * w
            let nextRow = (y + 1) * w
            for x in x0..<(x1 - 1) {
                let c = luma[row + x]
                let grad = abs(luma[row + x + 1] - c) + abs(luma[nextRow + x] - c)
                totalPixels += 1
                if grad < flatThreshold {
                    flatPixels += 1
                } else if grad >= sharpThreshold {
                    sharpPixels += 1
                } else {
                    midTexturePixels += 1
                }
            }
        }

        // Measure perimeter highlight ring (bright, saturated pixels along the outer 2px border).
        let borderThickness = max(1, min(3, min(x1 - x0, y1 - y0) / 10))
        var borderPixels = 0
        var highlightPixels = 0
        for y in y0..<y1 {
            let onHorizEdge = (y - y0) < borderThickness || (y1 - 1 - y) < borderThickness
            for x in x0..<x1 {
                let onVertEdge = (x - x0) < borderThickness || (x1 - 1 - x) < borderThickness
                guard onHorizEdge || onVertEdge else { continue }
                let offset = (y * w + x) * 4
                let r = Double(rgba[offset + 0]) / 255.0
                let g = Double(rgba[offset + 1]) / 255.0
                let b = Double(rgba[offset + 2]) / 255.0
                let hi = max(r, max(g, b))
                let lo = min(r, min(g, b))
                let chroma = hi - lo
                borderPixels += 1
                if hi >= 0.45 && chroma >= 0.35 {
                    highlightPixels += 1
                }
            }
        }

        let invTotal = 1.0 / Double(max(1, totalPixels))
        let flatness = Double(flatPixels) * invTotal
        let edgeSharpness = min(1.0, Double(sharpPixels) * invTotal * 4.0)
        let textureEnergy = min(1.0, Double(midTexturePixels) * invTotal * 1.8)
        let highlightScore = Double(highlightPixels) / Double(max(1, borderPixels))

        return CompositeRegionPanelMetrics(
            rect: rect,
            flatness: flatness,
            edgeSharpness: edgeSharpness,
            textureEnergy: textureEnergy,
            borderHighlightScore: highlightScore
        )
    }

    private static func detectFaces(in cgImage: CGImage) -> [CompositeRegionFaceObservation] {
        let faceRequest = VNDetectFaceRectanglesRequest()
        faceRequest.revision = VNDetectFaceRectanglesRequestRevision3
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([faceRequest])
        } catch {
            return []
        }

        guard let faceResults = faceRequest.results, !faceResults.isEmpty else {
            return []
        }

        // Optional Stage 4 mouth landmarks when faces are present.
        let landmarksRequest = VNDetectFaceLandmarksRequest()
        landmarksRequest.revision = VNDetectFaceLandmarksRequestRevision3
        landmarksRequest.inputFaceObservations = faceResults
        try? handler.perform([landmarksRequest])
        let landmarkObservations = landmarksRequest.results ?? faceResults

        return landmarkObservations.compactMap { face -> CompositeRegionFaceObservation? in
            let box = face.boundingBox
            guard box.width > 0.01, box.height > 0.01 else { return nil }
            let topLeft = CompositeRect(
                x: Double(box.minX),
                y: Double(1.0 - box.maxY),
                width: Double(box.width),
                height: Double(box.height)
            )
            let mouthRatio = extractMouthOpenRatio(from: face)
            return CompositeRegionFaceObservation(
                rect: topLeft,
                mouthOpenRatio: mouthRatio,
                confidence: Double(face.confidence)
            )
        }
    }

    private static func extractMouthOpenRatio(from observation: VNFaceObservation) -> Double? {
        guard let landmarks = observation.landmarks else { return nil }
        let lips = landmarks.innerLips ?? landmarks.outerLips
        guard let lips, lips.pointCount >= 4 else { return nil }
        let pts = lips.normalizedPoints
        var minY = CGFloat.infinity
        var maxY = -CGFloat.infinity
        for p in pts {
            minY = min(minY, p.y)
            maxY = max(maxY, p.y)
        }
        let span = Double(maxY - minY)
        guard span.isFinite, span >= 0 else { return nil }
        return span
    }

    private static func detectText(in cgImage: CGImage) -> [CompositeRegionOCRText] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let results = request.results, !results.isEmpty else {
            return []
        }

        return results.compactMap { obs -> CompositeRegionOCRText? in
            guard let candidate = obs.topCandidates(1).first else { return nil }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let box = obs.boundingBox
            let topLeft = CompositeRect(
                x: Double(box.minX),
                y: Double(1.0 - box.maxY),
                width: Double(box.width),
                height: Double(box.height)
            )
            return CompositeRegionOCRText(
                text: text,
                rect: topLeft,
                confidence: Double(candidate.confidence)
            )
        }
    }

    private static func loadStillCGImage(at url: URL) -> CGImage? {
        let ext = url.pathExtension.lowercased()
        if ext == "svg" || ext == "pdf" {
            return RecordLayoutAssetStore.rasterizeVectorAsset(at: url)
        }
        if let ciImage = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]),
           !ciImage.extent.isEmpty, !ciImage.extent.isInfinite {
            let normalized = ciImage.extent.origin == .zero
                ? ciImage
                : ciImage.transformed(by: CGAffineTransform(translationX: -ciImage.extent.minX, y: -ciImage.extent.minY))
            if let cg = GradeEngine().context.createCGImage(normalized, from: normalized.extent) {
                return cg
            }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}
