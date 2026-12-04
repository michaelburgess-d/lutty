import AudioToolbox
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import os
import VideoToolbox

struct ExportVideoSource {
    let asset: AVAsset
    let original: AVURLAsset
    let track: AVAssetTrack
    private let sourceTrack: AVAssetTrack
    let audio: [AVAssetTrack]
    let orientation: CGAffineTransform
    let bounds: CGRect
    let duration: CMTime
    let videoEnd: CMTime
    let fps: Double
    let frameDuration: CMTime
    let timelineChangesPlayback: Bool
    let gaps: [CMTimeRange]
    let warnings: [String]

    init(_ url: URL, timeline: TimelineEdits = TimelineEdits()) async throws {
        let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
        let original = AVURLAsset(url: prepared.url)
        guard let originalTrack = try await original.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let (size, orientation, nominalRate, originalTimes, originalScale, originalMinFrameDuration) = try await originalTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange, .naturalTimeScale, .minFrameDuration)
        let originalDuration = try await original.load(.duration)
        let fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
        let frameDuration = Self.resolvedFrameDuration(minFrameDuration: originalMinFrameDuration,
                                                       timeScale: originalScale, fps: fps)
        let asset = try await timeline.asset(from: original)
        let duration: CMTime
        let times: CMTimeRange
        let track: AVAssetTrack
        if timeline.changesPlayback {
            guard let editedTrack = try await asset.loadTracks(withMediaType: .video).first else {
                throw LuttyError.message("The edited timeline has no video track.")
            }
            track = editedTrack
            duration = try await asset.load(.duration)
            times = try await track.load(.timeRange)
        } else {
            track = originalTrack
            duration = originalDuration
            times = originalTimes
        }
        let bounds = CGRect(origin: .zero, size: size).applying(orientation).integral
        guard duration.isNumeric, duration.seconds > 0, times.end.isNumeric,
              bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw LuttyError.message("Video dimensions or duration are unavailable.")
        }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let gaps = timeline.gapRanges(sourceDuration: originalDuration)
        self.asset = asset
        self.original = original
        self.track = track
        self.sourceTrack = originalTrack
        self.audio = audio
        self.orientation = orientation
        self.bounds = bounds
        self.duration = duration
        self.videoEnd = min(max(times.end, gaps.last?.end ?? .zero), duration)
        self.fps = fps
        self.frameDuration = frameDuration
        self.timelineChangesPlayback = timeline.changesPlayback
        self.gaps = gaps
        self.warnings = prepared.warnings
    }

    /// The true-peak ceiling for `track` in `plan`: −2 dBTP for low-rate AAC, otherwise −1 dBTP.
    static func audioCeilingDB(for track: AVAssetTrack, plan: ProductionExport.Plan) async throws -> Double {
        guard plan.audioMode != .none, let bitrate = plan.audioBitrate else { return AudioTruePeak.defaultCeilingDB }
        guard let format = try await track.load(.formatDescriptions).first,
              let stream = AudioExportConfig.decodedFormat(of: format), stream.mChannelsPerFrame > 0 else {
            return AudioTruePeak.ceilingDB(aacBitrate: bitrate, channels: plan.audioMode.channelCount ?? 2)
        }
        let aac = try AudioExportConfig.validateAndResolveAAC(
            requestedBitrate: bitrate, requestedChannels: plan.audioMode.channelCount,
            sourceChannels: Int(stream.mChannelsPerFrame), sourceSampleRate: stream.mSampleRate)
        return AudioTruePeak.ceilingDB(aacBitrate: aac.bitrate, channels: aac.channels)
    }

    /// The ceiling loudness analysis should use for this source's primary audio track.
    func audioCeilingDB(for plan: ProductionExport.Plan) async throws -> Double {
        guard let first = audio.first else { return AudioTruePeak.defaultCeilingDB }
        return try await Self.audioCeilingDB(for: first, plan: plan)
    }

    static func resolvedFrameDuration(minFrameDuration: CMTime, timeScale: CMTimeScale, fps: Double) -> CMTime {
        if minFrameDuration.isNumeric, minFrameDuration > .zero {
            return minFrameDuration
        }
        let scale = max(1, timeScale)
        let ticks = max(1, CMTimeValue((Double(scale) / max(1, fps)).rounded()))
        return CMTime(value: ticks, timescale: scale)
    }

    static func validateWriter(for plan: ProductionExport.Plan) throws {
        let quickTime = plan.container == "mov"
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(quickTime ? "mov" : "mp4")")
        let writer = try AVAssetWriter(outputURL: url, fileType: quickTime ? .mov : .mp4)
        guard writer.canApply(outputSettings: videoSettings(for: plan), forMediaType: .video) else {
            throw LuttyError.message("The video encoder cannot use the requested format.")
        }
        if plan.audioMode != .none, let bitrate = plan.audioBitrate {
            let aac = try AudioExportConfig.validateAndResolveAAC(
                requestedBitrate: bitrate,
                requestedChannels: plan.audioMode.channelCount,
                sourceChannels: plan.audioMode == .mono ? 1 : 2,
                sourceSampleRate: 48_000
            )
            let audioSettings = AudioExportConfig.aacOutputSettings(for: aac)
            guard writer.canApply(outputSettings: audioSettings, forMediaType: .audio) else {
                throw LuttyError.message("The audio encoder cannot use the requested format.")
            }
        }
    }

    func write(to destination: URL, configuration: ProductionExport.Configuration, plan: ProductionExport.Plan,
               grade: Grade, engine: GradeEngine, loudness: AudioEditing.LoudnessAnalysis?, includeLocation: Bool,
               stallTimeout: Duration = .seconds(45),
               progress: (@Sendable (ProductionExport.Progress) async -> Void)?) async throws {
        let isProRes = plan.codec.hasPrefix("prores")
        let decodeSettings = try await GradeEngine.videoPixelSettings(for: track, pixelFormat422: isProRes)
        let quickTime = destination.pathExtension == "mov"
        let writer = try AVAssetWriter(outputURL: destination, fileType: quickTime ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = plan.container == "mp4"
        writer.metadata = await videoMetadata(grade, includeLocation: includeLocation, quickTime: quickTime)
        let encodeSettings = Self.videoSettings(for: plan)
        guard writer.canApply(outputSettings: encodeSettings, forMediaType: .video) else {
            throw LuttyError.message("The video encoder cannot use the requested format.")
        }
        let pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: encodeSettings)
        let sourceTimeScale = try await track.load(.naturalTimeScale)
        let frameStep = plan.frameStep
        pictureInput.mediaTimeScale = plan.outputTimeScale(sourceTimeScale: sourceTimeScale, hasGaps: !gaps.isEmpty)
        let isEightBit = !isProRes && plan.codec != "hevc-10bit"
        let pixelFormat = isProRes ? kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
            : (plan.codec == "hevc-10bit" ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange : kCVPixelFormatType_32BGRA)
        let picture = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: pictureInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferWidthKey as String: plan.width,
            kCVPixelBufferHeightKey as String: plan.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ])
        guard writer.canAdd(pictureInput) else { throw LuttyError.message("Could not set up video encoding.") }
        writer.add(pictureInput)

        let end = configuration.id == "prototype" ? min(duration, CMTime(value: 3, timescale: 1)) : duration
        let truncated = end < duration
        let outputRange = CMTimeRange(start: .zero, end: end)
        let mappings: [CMTimeMapping]
        if timelineChangesPlayback {
            let segments = try await track.load(.segments)
            mappings = segments.filter { !$0.isEmpty }.map(\.timeMapping)
        } else {
            mappings = [CMTimeMapping(source: outputRange, target: outputRange)]
        }
        let videoReader = ExportPictureReader(asset: original, track: sourceTrack,
                                              settings: decodeSettings, mappings: mappings, range: outputRange)
        defer { videoReader.cancel() }

        var sound: [AudioPipe] = []
        if configuration.id != "prototype", plan.audioMode != .none {
            for audioTrack in audio {
                let ceiling = try await Self.audioCeilingDB(for: audioTrack, plan: plan)
                let gain = try await AudioEditing.gain(for: audioTrack, asset: asset, edits: grade.audio,
                                                       analysis: loudness, ceilingDB: ceiling)
                // Give each audio track its own AVAssetReader so video and audio never contend
                // on shared internal reader buffers across composition edit boundaries.
                let audioReader = try AVAssetReader(asset: asset)
                if truncated { audioReader.timeRange = CMTimeRange(start: .zero, end: end) }
                sound.append(try await AudioPipe(track: audioTrack, bitrate: plan.audioBitrate,
                                                 channels: plan.audioMode.channelCount,
                                                 container: quickTime ? "mov" : "mp4",
                                                 edits: grade.audio, gain: gain, ceilingDB: ceiling,
                                                 timelineChangesPlayback: timelineChangesPlayback,
                                                 truncated: truncated,
                                                 reader: audioReader, writer: writer))
            }
        }

        let videoBuffer = BoundedSampleQueue<(CVPixelBuffer?, CMTime)>(capacity: 2)
        let audioBuffers = sound.map { _ in BoundedSampleQueue<CMSampleBuffer>(capacity: 8) }
        let videoWriterQueue = DispatchQueue(label: "lutty.export.video.writer", qos: .userInitiated)
        let audioWriterQueues = sound.indices.map {
            DispatchQueue(label: "lutty.export.audio.\($0).writer", qos: .userInitiated)
        }
        let writerQueues = [videoWriterQueue] + audioWriterQueues
        let finalizationQueue = DispatchQueue(label: "lutty.export.finalize", qos: .utility)
        let writerBox = UncheckedBox(writer)
        let cancelWriter: @Sendable () -> Void = {
            // AVFoundation must not be torn down from another queue during append.
            // Let the caller return even if the framework has not unwound yet.
            let drained = DispatchGroup()
            for queue in writerQueues {
                queue.async(group: drained) {}
            }
            drained.notify(queue: finalizationQueue) {
                if writerBox.value.status == .writing { writerBox.value.cancelWriting() }
            }
        }
        let pumpState = ExportPumpState(trackCount: 1 + sound.count) {
            videoReader.cancel()
            videoBuffer.close()
            for buffer in audioBuffers { buffer.close() }
            cancelWriter()
        }

        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start video encoding.")
        }
        writer.startSession(atSourceTime: .zero)

        let frames = ExportFrames(reader: videoReader, step: frameStep, end: min(end, videoEnd), gaps: gaps,
                                  gapStep: FrameRate.matching(fps).frameDuration,
                                  frameDuration: frameDuration, discardSlivers: timelineChangesPlayback,
                                  isAborted: { pumpState.isAborted })
        let videoPump = ExportTrackPump(
            label: "video", writerQueue: videoWriterQueue, buffer: videoBuffer, input: pictureInput, state: pumpState,
            requiresSamples: true, read: frames.next
        ) { sample, frameIndex in
            try append(sample.0, at: sample.1, frameIndex: frameIndex, isEightBit: isEightBit,
                       plan: plan, grade: grade, engine: engine, picture: picture, writer: writer)
            return min(1, max(0, sample.1.seconds / end.seconds))
        }
        let audioPumps = sound.enumerated().map { index, pipe in
            ExportTrackPump(
                label: "audio.\(index)", writerQueue: audioWriterQueues[index],
                buffer: audioBuffers[index], input: pipe.input,
                state: pumpState, read: pipe.readNextSample
            ) { sample, _ in
                guard pipe.input.append(sample) else {
                    throw writer.error ?? LuttyError.message("Could not write the audio track.")
                }
                return nil
            }
        }

        let progressTask = progress.map { report in
            Task {
                var lastFraction = -1.0
                while !Task.isCancelled {
                    let snapshot = pumpState.snapshot()
                    if snapshot.latestFraction > lastFraction {
                        lastFraction = snapshot.latestFraction
                        await report(.encoding(lastFraction))
                    }
                    if snapshot.isDone { return }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        defer { progressTask?.cancel() }

        videoPump.start()
        for pump in audioPumps { pump.start() }
        // Keep pumps alive until running has finished. Their writer callbacks hold weak references.
        defer { withExtendedLifetime((videoPump, audioPumps)) {} }
        try await pumpState.wait(timeout: stallTimeout, phase: "encoding")
        await progressTask?.value

        try Task.checkCancellation()
        await progress?(.finalizing)
        let finalizing = ExportPumpState(trackCount: 1, onAbort: cancelWriter)
        finalizationQueue.async {
            guard !finalizing.isAborted else { return }
            let writer = writerBox.value
            writer.endSession(atSourceTime: end)
            writer.finishWriting {
                if writerBox.value.status == .completed {
                    finalizing.trackDidFinish()
                } else {
                    finalizing.fail(writerBox.value.error ?? LuttyError.message("Video export did not finish."))
                }
            }
        }
        try await finalizing.wait(timeout: stallTimeout, phase: "finalizing")
    }

    private func append(_ pixels: CVPixelBuffer?, at time: CMTime, frameIndex: Int, isEightBit: Bool,
                        plan: ProductionExport.Plan, grade: Grade,
                        engine: GradeEngine, picture: AVAssetWriterInputPixelBufferAdaptor,
                        writer: AVAssetWriter) throws {
        var buffer: CVPixelBuffer?
        guard let pool = picture.pixelBufferPool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer else { throw LuttyError.message("Could not allocate an export frame.") }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        let image: CIImage
        if let pixels {
            let unrotated = engine.videoFrame(pixels, orientation: .identity, input: grade.input.isLog ? .slog3Cine : .display)
            let aperture = CVImageBufferGetCleanRect(pixels).intersection(unrotated.extent)
            let oriented = (aperture.isEmpty ? unrotated : unrotated.cropped(to: aperture)).transformed(by: orientation)
            let input = oriented.extent
            if input == bounds {
                image = oriented
            } else {
                let scaleX = bounds.width / input.width
                let scaleY = bounds.height / input.height
                image = oriented.transformed(by: CGAffineTransform(a: scaleX, b: 0, c: 0, d: scaleY,
                    tx: bounds.minX - input.minX * scaleX, ty: bounds.minY - input.minY * scaleY)).cropped(to: bounds)
            }
        } else {
            image = CIImage(color: .black).cropped(to: bounds)
        }
        let rendered = ProductionExport.render(image, plan: plan, grade: grade, engine: engine, opaque: true,
                                               time: time.seconds, pictureUnavailable: pixels == nil)
        let quantized = isEightBit ? ExportDither.apply8Bit(rendered, in: GradeEngine.rec709, seed: frameIndex) : rendered
        engine.context.render(quantized, to: buffer, bounds: quantized.extent, colorSpace: GradeEngine.rec709)
        guard picture.append(buffer, withPresentationTime: time) else {
            throw writer.error ?? LuttyError.message("Could not write a video frame.")
        }
    }

    private static func videoSettings(for plan: ProductionExport.Plan) -> [String: Any] {
        let codec = MediaFormats.VideoCodec(rawValue: plan.codec) ?? .h264
        var compression: [String: Any] = [:]
        switch codec {
        case .proRes, .proResHQ: break
        case .hevc, .hevc10:
            compression[AVVideoProfileLevelKey] = (codec == .hevc10
                ? kVTProfileLevel_HEVC_Main10_AutoLevel : kVTProfileLevel_HEVC_Main_AutoLevel) as String
        case .h264:
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }
        compression[AVVideoAverageBitRateKey] = plan.videoBitrate
        if let fps = plan.framesPerSecond, !codec.isProRes {
            compression[AVVideoExpectedSourceFrameRateKey] = fps
        }
        var settings: [String: Any] = [
            AVVideoCodecKey: codec.avCodec, AVVideoWidthKey: plan.width, AVVideoHeightKey: plan.height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        if !compression.isEmpty { settings[AVVideoCompressionPropertiesKey] = compression }
        return settings
    }

    private func videoMetadata(_ grade: Grade, includeLocation: Bool, quickTime: Bool) async -> [AVMetadataItem] {
        let metadata = (try? await original.load(.metadata)) ?? []
        let common = (try? await original.load(.commonMetadata)) ?? []
        var export: [AVMetadataItem] = []
        let creationDates: [AVMetadataIdentifier] = [
            .quickTimeMetadataCreationDate, .quickTimeUserDataCreationDate, .isoUserDataDate,
        ]
        let assetCreation = try? await original.load(.creationDate)
        if let creation = metadata.first(where: { $0.identifier.map(creationDates.contains) == true })
            ?? common.first(where: { $0.identifier == .commonIdentifierCreationDate }) ?? assetCreation,
           let value = await creationDateString(creation) {
            export.append(metadataItem(quickTime ? .quickTimeMetadataCreationDate : .isoUserDataDate, value: value))
        }
        if includeLocation {
            let locations: [AVMetadataIdentifier] = [
                .quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709, .identifier3GPUserDataLocation,
            ]
            let location = metadata.first { $0.identifier.map(locations.contains) == true }
                ?? common.first { $0.identifier == .commonIdentifierLocation }
            if let location, let value = try? await location.load(.stringValue) {
                export.append(metadataItem(.quickTimeMetadataLocationISO6709, value: value))
            }
        }
        let gradeIdentifier: AVMetadataIdentifier = quickTime ? .quickTimeMetadataKeywords : .identifier3GPUserDataDescription
        export.append(metadataItem(gradeIdentifier, value: ProductionExport.gradeKeyword(grade)))
        return export
    }

    private func creationDateString(_ metadata: AVMetadataItem) async -> String? {
        if let string = try? await metadata.load(.stringValue) { return string }
        if let date = try? await metadata.load(.dateValue) {
            return ISO8601DateFormatter().string(from: date)
        }
        return nil
    }

    private func metadataItem(_ identifier: AVMetadataIdentifier, value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.dataType = kCMMetadataBaseDataType_UTF8 as String
        return item
    }
}

private struct ExportPicture {
    let pixels: CVPixelBuffer
    let time: CMTime
}

/// Each kept range has its own decoder. Reading straight from the original track
/// avoids an AVAssetReader composition seek at the same time as the audio splice.
private final class ExportPictureReader: @unchecked Sendable {
    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let settings: [String: Any]
    private let mappings: [CMTimeMapping]
    private let cancelled = OSAllocatedUnfairLock(initialState: false)
    // The reader queue owns the current decoder and range index.
    private var index = 0
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?

    init(asset: AVURLAsset, track: AVAssetTrack, settings: [String: Any], mappings: [CMTimeMapping],
         range: CMTimeRange) {
        self.asset = asset
        self.track = track
        self.settings = settings
        self.mappings = mappings.compactMap { mapping in
            let target = mapping.target.intersection(range)
            if !target.isValid || target.isEmpty { return nil }
            let source = CMTimeMapTimeFromRangeToRange(target.start, fromRange: mapping.target, toRange: mapping.source)
            let end = CMTimeMapTimeFromRangeToRange(target.end, fromRange: mapping.target, toRange: mapping.source)
            return CMTimeMapping(source: CMTimeRange(start: source, end: end), target: target)
        }
    }

    func next() throws -> ExportPicture? {
        while !cancelled.withLock({ $0 }), index < mappings.count {
            let mapping = mappings[index]
            if output == nil, try !startReading(mapping.source) { return nil }
            if let sample = output?.copyNextSampleBuffer() {
                let sourceTime = sample.presentationTimeStamp
                guard sourceTime.isNumeric, mapping.source.containsTime(sourceTime),
                      let pixels = sample.imageBuffer else { continue }
                let time = CMTimeMapTimeFromRangeToRange(sourceTime, fromRange: mapping.source, toRange: mapping.target)
                return ExportPicture(pixels: pixels, time: time)
            } else {
                if let error = reader?.error { throw error }
                output = nil
                reader = nil
                index += 1
            }
        }
        return nil
    }

    private func startReading(_ sourceRange: CMTimeRange) throws -> Bool {
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = sourceRange
        let trackOutput = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        trackOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(trackOutput) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(trackOutput)
        guard !cancelled.withLock({ $0 }) else { return false }
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start video decoding.")
        }
        if cancelled.withLock({ $0 }) {
            reader.cancelReading()
            return false
        }
        self.reader = reader
        output = trackOutput
        return true
    }

    func cancel() {
        // Cancelling AVAssetReader while copyNextSampleBuffer is in flight can crash it.
        cancelled.withLock { $0 = true }
    }
}

/// A two-frame cursor holds the previous decoded picture on the target frame grid when converting fps,
/// and drops sub-half-frame sliver frames that can appear at non-frame-aligned edit boundaries.
private final class ExportFrames {
    private let reader: ExportPictureReader
    private let step: CMTime?
    private let end: CMTime
    private let gaps: [CMTimeRange]
    private let gapStep: CMTime
    private let sliverThreshold: CMTime
    private let discardSlivers: Bool
    private let isAborted: () -> Bool
    private var buffered: ExportPicture?
    private var current: ExportPicture?
    private var following: ExportPicture?
    private var time: CMTime?
    private var nextGapTime: CMTime?
    private var gapIndex = 0
    private var started = false

    init(reader: ExportPictureReader, step: CMTime?, end: CMTime, gaps: [CMTimeRange],
         gapStep: CMTime, frameDuration: CMTime, discardSlivers: Bool, isAborted: @escaping () -> Bool = { false }) {
        self.reader = reader
        self.step = step
        self.end = end
        self.gaps = gaps
        self.gapStep = gapStep
        self.discardSlivers = discardSlivers
        self.sliverThreshold = frameDuration.isNumeric && frameDuration > .zero
            ? CMTimeMultiplyByRatio(frameDuration, multiplier: 1, divisor: 2)
            : CMTime(value: 1, timescale: 120)
        self.isAborted = isAborted
        nextGapTime = gaps.first?.start
    }

    func next() throws -> (CVPixelBuffer?, CMTime)? {
        if step == nil, gaps.isEmpty {
            guard let frame = try readPicture(), frame.time < end else { return nil }
            return (frame.pixels, frame.time)
        }
        if !started {
            following = try readPicture()
            time = [following?.time, nextGapTime].compactMap { $0 }.min()
            started = true
        }
        if let step {
            guard let time, time < end else { return nil }
            self.time = time + step
            while let next = following, next.time <= time {
                if isAborted() { throw CancellationError() }
                current = next
                following = try readPicture()
            }
            if isGap(time) {
                current = nil
                return (nil, time)
            }
            guard let frame = current ?? following else { return nil }
            return (frame.pixels, time)
        }
        if let gap = nextGapTime, gap < end,
           following.map({ gap <= $0.time }) ?? true {
            advanceGap(from: gap)
            return (nil, gap)
        }
        guard let frame = following, frame.time < end else { return nil }
        following = try readPicture()
        return (frame.pixels, frame.time)
    }

    private func readPicture() throws -> ExportPicture? {
        guard discardSlivers else { return try readRaw() }
        guard var candidate = try takeOrReadRaw() else { return nil }
        while true {
            if let peek = try readRaw() {
                if peek.time - candidate.time < sliverThreshold {
                    // Drop sub-half-frame sliver of a deleted frame before the kept frame.
                    candidate = peek
                    continue
                }
                if isPreGapSliver(candidate.time) {
                    candidate = peek
                    continue
                }
                buffered = peek
                return candidate
            }
            if isPreGapSliver(candidate.time) {
                return nil
            }
            return candidate
        }
    }

    private func takeOrReadRaw() throws -> ExportPicture? {
        if let sample = buffered {
            buffered = nil
            return sample
        }
        return try readRaw()
    }

    private func readRaw() throws -> ExportPicture? {
        while !isAborted(), let sample = try reader.next() {
            if !isGap(sample.time) { return sample }
        }
        return nil
    }

    private func isPreGapSliver(_ time: CMTime) -> Bool {
        guard !gaps.isEmpty else { return false }
        var lower = gaps.startIndex
        var upper = gaps.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if gaps[middle].start <= time { lower = middle + 1 }
            else { upper = middle }
        }
        guard lower < gaps.endIndex else { return false }
        let delta = gaps[lower].start - time
        return delta > .zero && delta < sliverThreshold
    }

    private func isGap(_ time: CMTime) -> Bool {
        var lower = gaps.startIndex
        var upper = gaps.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if gaps[middle].end <= time { lower = middle + 1 }
            else { upper = middle }
        }
        return lower < gaps.endIndex && gaps[lower].containsTime(time)
    }

    private func advanceGap(from time: CMTime) {
        let next = time + gapStep
        if next < gaps[gapIndex].end {
            nextGapTime = next
        } else {
            gapIndex += 1
            nextGapTime = gapIndex < gaps.count ? gaps[gapIndex].start : nil
        }
    }
}

private final class AudioPipe {
    let reader: AVAssetReader
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    private let downmixer: AudioDownmixer?
    /// Runs the audio chain after sample-rate conversion and compensates its latency.
    private let renderer: AudioExportRenderer?
    private var started = false
    private var flushed = false

    init(track: AVAssetTrack, bitrate: Int?, channels requestedChannels: Int? = nil, container: String,
         edits: AudioEdits, gain: Double, ceilingDB: Double = AudioTruePeak.defaultCeilingDB,
         timelineChangesPlayback: Bool, truncated: Bool,
         reader: AVAssetReader, writer: AVAssetWriter) async throws {
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first, let stream = AudioExportConfig.decodedFormat(of: format),
              stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
            throw LuttyError.message("Audio track format is unavailable.")
        }
        let sourceChannels = Int(stream.mChannelsPerFrame)
        let isEnabled = try await track.load(.isEnabled)
        let languageCode = try await track.load(.languageCode)
        let extendedLanguageTag = try await track.load(.extendedLanguageTag)
        let estimatedDataRate = (try? await track.load(.estimatedDataRate)) ?? 0

        let hasBoundaryFades = AudioEditing.hasBoundaryFades(for: track)
        if AudioExportConfig.canPassthroughAudio(formatID: stream.mFormatID,
                                                 estimatedBitrate: estimatedDataRate,
                                                 targetBitrate: bitrate,
                                                 requestedChannels: requestedChannels,
                                                 container: container,
                                                 edits: edits,
                                                 timelineChangesPlayback: timelineChangesPlayback || hasBoundaryFades,
                                                 truncated: truncated) {
            let passOutput = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            passOutput.alwaysCopiesSampleData = false
            let passInput = AVAssetWriterInput(mediaType: .audio, outputSettings: nil, sourceFormatHint: format)
            passInput.marksOutputTrackAsEnabled = isEnabled
            passInput.languageCode = languageCode
            passInput.extendedLanguageTag = extendedLanguageTag
            if reader.canAdd(passOutput), writer.canAdd(passInput) {
                reader.add(passOutput)
                writer.add(passInput)
                self.reader = reader
                self.output = passOutput
                self.input = passInput
                self.downmixer = nil
                self.renderer = nil
                return
            }
        }

        let linearPCM24: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let floatPCM32: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        var layoutSize = 0
        let sourceLayoutData: Data? = CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: &layoutSize)
            .flatMap { layoutSize > 0 ? Data(bytes: $0, count: layoutSize) : nil }

        let targetChannels: Int
        let targetSampleRate: Double
        var settings: [String: Any]
        if let bitrate {
            let aac = try AudioExportConfig.validateAndResolveAAC(
                requestedBitrate: bitrate,
                requestedChannels: requestedChannels,
                sourceChannels: sourceChannels,
                sourceSampleRate: stream.mSampleRate
            )
            targetChannels = aac.channels
            targetSampleRate = aac.sampleRate
            settings = AudioExportConfig.aacOutputSettings(for: aac)
        } else {
            targetChannels = requestedChannels ?? sourceChannels
            targetSampleRate = stream.mSampleRate
            settings = linearPCM24
            settings[AVSampleRateKey] = targetSampleRate
            settings[AVNumberOfChannelsKey] = targetChannels
        }

        if targetChannels == sourceChannels, let sourceLayoutData {
            settings[AVChannelLayoutKey] = sourceLayoutData
        }

        // Downmix multichannel sources (e.g. 5.1 -> stereo/mono) in 32-bit float with
        // headroom-normalized ITU coefficients so AVAssetReader never clips into 24-bit int.
        let needsDownmix = targetChannels < sourceChannels
        // Edits, cuts and gap fades run through the audio chain: the reader converts the sample rate
        // and applies only the timeline's fades and crossfades, then the renderer applies the edits,
        // the true-peak limiter and any downmix at the delivered rate.
        let processes = !edits.isNeutral || timelineChangesPlayback || hasBoundaryFades
        var decodeSettings: [String: Any]
        let downmixer: AudioDownmixer?
        if needsDownmix || processes {
            decodeSettings = floatPCM32
            decodeSettings[AVSampleRateKey] = targetSampleRate
            decodeSettings[AVNumberOfChannelsKey] = sourceChannels
            if let sourceLayoutData {
                decodeSettings[AVChannelLayoutKey] = sourceLayoutData
            }
            downmixer = needsDownmix
                ? AudioDownmixer(sourceChannels: sourceChannels, targetChannels: targetChannels,
                                 channelLayoutData: sourceLayoutData, sampleRate: targetSampleRate)
                : nil
        } else {
            decodeSettings = linearPCM24
            if bitrate != nil || requestedChannels != nil {
                decodeSettings[AVSampleRateKey] = targetSampleRate
                decodeSettings[AVNumberOfChannelsKey] = targetChannels
            }
            downmixer = nil
        }

        let output: AVAssetReaderOutput
        let renderer: AudioExportRenderer?
        if processes {
            let edited = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: decodeSettings)
            let plan = try await AudioEditing.boundaryPlan(for: track)
            if let boundaries = try AudioEditing.boundaryParameters(for: track, plan: plan) {
                let mix = AVMutableAudioMix()
                mix.inputParameters = [boundaries]
                edited.audioMix = mix
            }
            output = edited
            renderer = try AudioExportRenderer(
                edits: edits, gain: gain, sampleRate: targetSampleRate, sourceChannels: sourceChannels,
                channelLabels: AudioEditing.channelLabels(for: format), ceilingDB: ceilingDB,
                downmixer: downmixer, layoutData: targetChannels == sourceChannels ? sourceLayoutData : nil)
        } else {
            output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
            renderer = nil
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw LuttyError.message("Could not set up audio export.")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.marksOutputTrackAsEnabled = isEnabled
        input.languageCode = languageCode
        input.extendedLanguageTag = extendedLanguageTag
        guard writer.canAdd(input) else { throw LuttyError.message("Could not add audio to the export.") }
        reader.add(output)
        writer.add(input)
        self.reader = reader
        self.output = output
        self.input = input
        self.downmixer = downmixer
        self.renderer = renderer
    }

    func readNextSample() throws -> CMSampleBuffer? {
        if !started {
            guard reader.startReading() else {
                throw reader.error ?? LuttyError.message("Could not start audio decoding.")
            }
            started = true
        }
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0 else { continue }
            if let renderer {
                // The chain's latency withholds the first buffers; keep reading until audio emerges.
                if let processed = try renderer.render(sample) { return processed }
                continue
            }
            if let downmixer {
                return try downmixer.downmix(sampleBuffer: sample)
            }
            return sample
        }
        if let error = reader.error { throw error }
        if let renderer, !flushed {
            flushed = true
            return try renderer.finish()
        }
        return nil
    }
}

/// Shared AAC codec/bitrate validation, HE-AAC selection, sample-rate preservation, and passthrough eligibility.
enum AudioExportConfig {
    struct AACEncodeSettings: Equatable, Sendable {
        let formatID: AudioFormatID
        let sampleRate: Double
        let channels: Int
        let bitrate: Int

    }

    /// An HE-AAC sample entry can describe its half-rate LC core.
    static func decodedFormat(of format: CMAudioFormatDescription) -> AudioStreamBasicDescription? {
        CMAudioFormatDescriptionGetRichestDecodableFormat(format)?.pointee.mASBD
            ?? CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
    }

    static func targetChannels(requestedBitrate: Int, requestedChannels: Int?, sourceChannels: Int) -> Int {
        if let requestedChannels { return max(1, requestedChannels) }
        if requestedBitrate > 160_000 { return 2 }
        if requestedBitrate < 48_000 { return 1 }
        return min(max(1, sourceChannels), 2)
    }

    private struct BitrateQueryKey: Hashable {
        let formatID: AudioFormatID
        let sampleRate: Double
        let channels: Int
    }

    private static let bitrateCache = OSAllocatedUnfairLock(initialState: [BitrateQueryKey: [Int]]())

    static func applicableBitrates(formatID: AudioFormatID, sampleRate: Double, channels: Int) -> [Int] {
        let key = BitrateQueryKey(formatID: formatID, sampleRate: sampleRate, channels: channels)
        if let cached = bitrateCache.withLock({ $0[key] }) { return cached }

        var outDesc = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: formatID, mFormatFlags: 0,
            mBytesPerPacket: 0, mFramesPerPacket: 0, mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 0, mReserved: 0
        )
        let resolved: [Int]
        if let inputFormat = AVAudioFormat(standardFormatWithSampleRate: sampleRate,
                                           channels: AVAudioChannelCount(channels)),
           let outputFormat = AVAudioFormat(streamDescription: &outDesc),
           let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
           let rates = converter.applicableEncodeBitRates {
            resolved = rates.map(\.intValue).sorted()
        } else {
            resolved = []
        }

        bitrateCache.withLock { $0[key] = resolved }
        return resolved
    }

    static func supportsAACBitrate(_ bitrate: Int, mode: DeliveryBudget.Audio) -> Bool {
        guard mode != .none else { return false }
        let settings = try? validateAndResolveAAC(requestedBitrate: bitrate, requestedChannels: mode.channelCount,
                                                  sourceChannels: 2, sourceSampleRate: 48_000)
        return settings?.bitrate == bitrate
    }

    static func prefersHEAAC(bitrate: Int, channels: Int) -> Bool {
        (channels >= 2 && bitrate <= 64_000) || (channels == 1 && bitrate <= 40_000)
    }

    static func validateAndResolveAAC(requestedBitrate: Int, requestedChannels: Int?,
                                      sourceChannels: Int, sourceSampleRate: Double) throws -> AACEncodeSettings {
        guard requestedBitrate > 0 else {
            throw LuttyError.message("Invalid AAC bitrate.")
        }
        let channels = targetChannels(requestedBitrate: requestedBitrate,
                                      requestedChannels: requestedChannels,
                                      sourceChannels: sourceChannels)
        let preferHE = prefersHEAAC(bitrate: requestedBitrate, channels: channels)
        let primaryFormat: AudioFormatID = preferHE ? kAudioFormatMPEG4AAC_HE : kAudioFormatMPEG4AAC
        let fallbackFormat: AudioFormatID = preferHE ? kAudioFormatMPEG4AAC : kAudioFormatMPEG4AAC_HE
        let candidateRates: [Double] = (1...384_000).contains(sourceSampleRate) && sourceSampleRate != 48_000
            ? [sourceSampleRate, 48_000]
            : [48_000]

        for formatID in [primaryFormat, fallbackFormat] {
            for rate in candidateRates {
                let rates = applicableBitrates(formatID: formatID, sampleRate: rate, channels: channels)
                if rates.contains(requestedBitrate) {
                    return AACEncodeSettings(formatID: formatID, sampleRate: rate,
                                             channels: channels, bitrate: requestedBitrate)
                }
            }
        }

        // Keep the requested bitrate as the budget ceiling when the exact rate is unavailable.
        let candidates = [primaryFormat, fallbackFormat].flatMap { formatID in
            candidateRates.compactMap { rate -> AACEncodeSettings? in
                let rates = applicableBitrates(formatID: formatID, sampleRate: rate, channels: channels)
                guard let bitrate = rates.last(where: { $0 <= requestedBitrate }) else { return nil }
                return AACEncodeSettings(formatID: formatID, sampleRate: rate, channels: channels, bitrate: bitrate)
            }
        }
        if let best = candidates.max(by: { $0.bitrate < $1.bitrate }) { return best }
        throw LuttyError.message("The AAC encoder does not support the requested channel and bitrate combination.")
    }

    static func aacOutputSettings(for aac: AACEncodeSettings) -> [String: Any] {
        [
            AVFormatIDKey: aac.formatID,
            AVEncoderBitRateKey: aac.bitrate,
            AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
            AVSampleRateKey: aac.sampleRate,
            AVNumberOfChannelsKey: aac.channels,
        ]
    }

    static func canPassthroughAudio(formatID: AudioFormatID, estimatedBitrate: Float,
                                    targetBitrate: Int?,
                                    requestedChannels: Int?, container: String,
                                    edits: AudioEdits, timelineChangesPlayback: Bool,
                                    truncated: Bool) -> Bool {
        guard edits.isNeutral, !timelineChangesPlayback, !truncated, requestedChannels == nil else {
            return false
        }
        let isAAC = [
            kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2,
            kAudioFormatMPEG4AAC_LD, kAudioFormatMPEG4AAC_ELD,
        ].contains(formatID)
        let isLPCM = formatID == kAudioFormatLinearPCM
        if let targetBitrate {
            guard isAAC else { return false }
            guard estimatedBitrate > 0, Double(estimatedBitrate) <= Double(targetBitrate) else {
                return false
            }
            return true
        }
        return container == "mov" && isLPCM
    }
}

/// Headroom-normalized ITU-R BS.775 multichannel downmixer (e.g. 5.1 -> stereo or mono)
/// guaranteeing worst-case output peak <= 1.0 for coherent full-scale inputs.
struct AudioDownmixer: @unchecked Sendable {
    let sourceChannels: Int
    let targetChannels: Int
    /// Row-major matrix of `targetChannels * sourceChannels` coefficients.
    let matrix: [Float]
    let sampleRate: Double
    private let outputFormatDescription: CMAudioFormatDescription?

    init(sourceChannels: Int, targetChannels: Int, channelLayoutData: Data? = nil, sampleRate: Double = 48_000) {
        self.sourceChannels = max(1, sourceChannels)
        self.targetChannels = max(1, min(2, targetChannels))
        self.sampleRate = sampleRate
        self.matrix = Self.buildMatrix(sourceChannels: self.sourceChannels,
                                       targetChannels: self.targetChannels,
                                       channelLayoutData: channelLayoutData)
        var asbd = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsFloat | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(self.targetChannels * MemoryLayout<Float>.size),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(self.targetChannels * MemoryLayout<Float>.size),
            mChannelsPerFrame: UInt32(self.targetChannels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var desc: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil,
                                       magicCookieSize: 0, magicCookie: nil, extensions: nil,
                                       formatDescriptionOut: &desc)
        self.outputFormatDescription = desc
    }

    static func buildMatrix(sourceChannels: Int, targetChannels: Int, channelLayoutData: Data? = nil) -> [Float] {
        let labels = channelLabels(sourceChannels: sourceChannels, layoutData: channelLayoutData)
        let invSqrt2 = Float(1.0 / sqrt(2.0))
        var left = [Float](repeating: 0, count: sourceChannels)
        var right = [Float](repeating: 0, count: sourceChannels)
        for index in 0..<sourceChannels {
            let label = labels[index]
            switch label {
            case kAudioChannelLabel_Left:
                left[index] = 1
            case kAudioChannelLabel_Right:
                right[index] = 1
            case kAudioChannelLabel_Center, kAudioChannelLabel_CenterSurround, kAudioChannelLabel_Mono:
                left[index] = invSqrt2
                right[index] = invSqrt2
            case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2:
                break
            case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftSurroundDirect,
                 kAudioChannelLabel_RearSurroundLeft,
                 kAudioChannelLabel_LeftWide, kAudioChannelLabel_LeftCenter:
                left[index] = invSqrt2
            case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightSurroundDirect,
                 kAudioChannelLabel_RearSurroundRight,
                 kAudioChannelLabel_RightWide, kAudioChannelLabel_RightCenter:
                right[index] = invSqrt2
            default:
                left[index] = 0.5
                right[index] = 0.5
            }
        }
        if targetChannels == 1 {
            var mono = (0..<sourceChannels).map { 0.5 * (left[$0] + right[$0]) }
            let sum = mono.reduce(Float(0)) { $0 + abs($1) }
            if sum > 1 {
                mono = mono.map { $0 / sum }
            }
            return mono
        }
        let sumL = left.reduce(Float(0)) { $0 + abs($1) }
        let sumR = right.reduce(Float(0)) { $0 + abs($1) }
        let norm = max(1, max(sumL, sumR))
        if norm > 1 {
            left = left.map { $0 / norm }
            right = right.map { $0 / norm }
        }
        return left + right
    }

    private static func channelLabels(sourceChannels: Int, layoutData: Data?) -> [AudioChannelLabel] {
        if let layoutData, let labels = layoutData.withUnsafeBytes({ labels(in: $0, channels: sourceChannels) }) {
            return labels
        }
        switch sourceChannels {
        case 1: return [kAudioChannelLabel_Mono]
        case 2: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right]
        case 3: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center]
        case 4: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right,
                        kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]
        case 5: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                        kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]
        case 6: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                        kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround]
        case 8: return [kAudioChannelLabel_Left, kAudioChannelLabel_Right, kAudioChannelLabel_Center,
                        kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LeftSurround, kAudioChannelLabel_RightSurround,
                        kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_RearSurroundRight]
        default:
            return (0..<sourceChannels).map { index in
                switch index {
                case 0: kAudioChannelLabel_Left
                case 1: kAudioChannelLabel_Right
                case 2: kAudioChannelLabel_Center
                case 3: kAudioChannelLabel_LFEScreen
                default: index.isMultiple(of: 2) ? kAudioChannelLabel_LeftSurround : kAudioChannelLabel_RightSurround
                }
            }
        }
    }

    private static func labels(in bytes: UnsafeRawBufferPointer, channels: Int) -> [AudioChannelLabel]? {
        let offset = MemoryLayout<AudioChannelLayout>.offset(of: \.mChannelDescriptions) ?? 12
        guard bytes.count >= offset else { return nil }
        let tag = bytes.loadUnaligned(as: AudioChannelLayoutTag.self)
        if tag == kAudioChannelLayoutTag_UseChannelDescriptions {
            let count = bytes.loadUnaligned(fromByteOffset: 8, as: UInt32.self)
            let stride = MemoryLayout<AudioChannelDescription>.stride
            guard count == channels, bytes.count >= offset + channels * stride else { return nil }
            return (0..<channels).map {
                bytes.loadUnaligned(fromByteOffset: offset + $0 * stride, as: AudioChannelLabel.self)
            }
        }
        let bitmap = tag == kAudioChannelLayoutTag_UseChannelBitmap
        let property = bitmap ? kAudioFormatProperty_ChannelLayoutForBitmap : kAudioFormatProperty_ChannelLayoutForTag
        var specifier = bitmap ? bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self) : tag
        let specifierSize = UInt32(MemoryLayout<UInt32>.size)
        var size: UInt32 = 0
        guard AudioFormatGetPropertyInfo(property, specifierSize, &specifier, &size) == noErr, size >= offset else {
            return nil
        }
        var expanded = Data(count: Int(size))
        let status = expanded.withUnsafeMutableBytes {
            AudioFormatGetProperty(property, specifierSize, &specifier, &size, $0.baseAddress!)
        }
        guard status == noErr else { return nil }
        return expanded.withUnsafeBytes { raw in
            guard raw.loadUnaligned(as: AudioChannelLayoutTag.self) == kAudioChannelLayoutTag_UseChannelDescriptions else {
                return nil
            }
            return labels(in: raw, channels: channels)
        }
    }

    private func downmixInterleaved(_ src: UnsafePointer<Float>, to dst: UnsafeMutablePointer<Float>, frames: Int) {
        for frame in 0..<frames {
            let inOffset = frame * sourceChannels
            let outOffset = frame * targetChannels
            for outCh in 0..<targetChannels {
                let rowOffset = outCh * sourceChannels
                var sum: Float = 0
                for inCh in 0..<sourceChannels {
                    sum += matrix[rowOffset + inCh] * src[inOffset + inCh]
                }
                dst[outOffset + outCh] = sum
            }
        }
    }

    func downmix(sampleBuffer: CMSampleBuffer) throws -> CMSampleBuffer {
        guard let outputFormatDescription else {
            throw LuttyError.message("Could not create downmixed audio format.")
        }
        let frames = sampleBuffer.numSamples
        guard frames > 0 else { return sampleBuffer }
        let byteCount = frames * targetChannels * MemoryLayout<Float>.size
        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
            offsetToData: 0, dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag, blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else {
            throw LuttyError.message("Could not allocate downmixed audio buffer.")
        }
        var dataPtr: UnsafeMutablePointer<Int8>?
        var lengthAtOffset = 0
        guard CMBlockBufferGetDataPointer(blockBuffer, atOffset: 0, lengthAtOffsetOut: &lengthAtOffset,
                                          totalLengthOut: nil, dataPointerOut: &dataPtr) == kCMBlockBufferNoErr,
              let dataPtr, lengthAtOffset >= byteCount else {
            throw LuttyError.message("Could not access downmixed audio buffer.")
        }
        let dst = UnsafeMutableRawPointer(dataPtr).assumingMemoryBound(to: Float.self)
        try sampleBuffer.withAudioBufferList { buffers, _ in
            guard let first = buffers.first,
                  let base = first.mData?.assumingMemoryBound(to: Float.self) else {
                throw LuttyError.message("Decoded audio has no sample data.")
            }
            if buffers.count == 1, Int(first.mNumberChannels) == sourceChannels,
               Int(first.mDataByteSize) >= frames * sourceChannels * MemoryLayout<Float>.size {
                downmixInterleaved(base, to: dst, frames: frames)
            } else if buffers.count >= sourceChannels {
                for frame in 0..<frames {
                    let outOffset = frame * targetChannels
                    for outCh in 0..<targetChannels {
                        let rowOffset = outCh * sourceChannels
                        var sum: Float = 0
                        for inCh in 0..<sourceChannels {
                            if let chPtr = buffers[inCh].mData?.assumingMemoryBound(to: Float.self),
                               frame < Int(buffers[inCh].mDataByteSize) / MemoryLayout<Float>.size {
                                sum += matrix[rowOffset + inCh] * chPtr[frame]
                            }
                        }
                        dst[outOffset + outCh] = sum
                    }
                }
            } else {
                throw LuttyError.message("Decoded audio does not match its channel layout.")
            }
        }
        var outSample: CMSampleBuffer?
        let sampleStatus = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: blockBuffer,
            formatDescription: outputFormatDescription, sampleCount: frames,
            presentationTimeStamp: sampleBuffer.presentationTimeStamp,
            packetDescriptions: nil, sampleBufferOut: &outSample
        )
        guard sampleStatus == noErr, let outSample else {
            throw LuttyError.message("Could not package downmixed audio samples.")
        }
        return outSample
    }
}

private final class UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// The reader may block inside AVFoundation. A separate serial queue drains only
/// the samples already decoded, so neither track's writer waits for a reader.
private final class ExportTrackPump<Sample>: @unchecked Sendable {
    private let readerQueue: DispatchQueue
    private let writerQueue: DispatchQueue
    private let buffer: BoundedSampleQueue<Sample>
    private let input: AVAssetWriterInput
    private let state: ExportPumpState
    private let requiresSamples: Bool
    private let read: () throws -> Sample?
    private let write: (Sample, Int) throws -> Double?
    // Accessed only on writerQueue.
    private var written = 0
    private var finished = false

    init(label: String, writerQueue: DispatchQueue, buffer: BoundedSampleQueue<Sample>, input: AVAssetWriterInput,
         state: ExportPumpState, requiresSamples: Bool = false,
         read: @escaping () throws -> Sample?, write: @escaping (Sample, Int) throws -> Double?) {
        readerQueue = DispatchQueue(label: "lutty.export.\(label).reader", qos: .userInitiated)
        self.writerQueue = writerQueue
        self.buffer = buffer
        self.input = input
        self.state = state
        self.requiresSamples = requiresSamples
        self.read = read
        self.write = write
    }

    func start() {
        input.requestMediaDataWhenReady(on: writerQueue) { [weak self] in self?.drain() }
        readerQueue.async { self.decode() }
    }

    private func wakeWriter() {
        writerQueue.async { [weak self] in self?.drain() }
    }

    private func decode() {
        guard !state.isAborted else { return }
        do {
            while !state.isAborted {
                guard let sample = try autoreleasepool(invoking: read) else {
                    buffer.finishReading()
                    wakeWriter()
                    return
                }
                if buffer.push(sample) { wakeWriter() }
            }
        } catch {
            state.fail(error)
        }
    }

    private func drain() {
        guard !finished, !state.isAborted else { return }
        do {
            while input.isReadyForMoreMediaData, !state.isAborted, let sample = buffer.pop() {
                let fraction = try autoreleasepool { try write(sample, written) }
                written += 1
                state.recordProgress(fraction: fraction)
            }
            if !state.isAborted, buffer.isAtEOF {
                finished = true
                guard !requiresSamples || written > 0 else {
                    throw LuttyError.message("No video frames were decoded.")
                }
                input.markAsFinished()
                state.trackDidFinish()
            }
        } catch {
            finished = true
            state.fail(error)
        }
    }
}

/// Bounded single-producer / single-consumer queue where `pop()` never blocks the writer queue.
private final class BoundedSampleQueue<Sample>: @unchecked Sendable {
    private let condition = NSCondition()
    private let capacity: Int
    private var items: [Sample] = []
    private var readerFinished = false
    private var closed = false

    init(capacity: Int) {
        self.capacity = capacity
    }

    /// Returns true when the writer needs a wakeup for the first queued sample.
    func push(_ sample: Sample) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while !closed && items.count == capacity { condition.wait() }
        guard !closed else { return false }
        let wasEmpty = items.isEmpty
        items.append(sample)
        return wasEmpty
    }

    func finishReading() {
        condition.lock()
        readerFinished = true
        condition.unlock()
    }

    func pop() -> Sample? {
        condition.lock()
        defer { condition.unlock() }
        guard !closed, !items.isEmpty else { return nil }
        let item = items.removeFirst()
        condition.signal()
        return item
    }

    var isAtEOF: Bool {
        condition.lock()
        defer { condition.unlock() }
        return !closed && readerFinished && items.isEmpty
    }

    func close() {
        condition.lock()
        closed = true
        items.removeAll()
        condition.broadcast()
        condition.unlock()
    }
}

final class ExportPumpState: @unchecked Sendable {
    private struct Data {
        var remainingTracks: Int
        var failure: Error?
        var completed = false
        var lastActivity: ContinuousClock.Instant = .now
        var latestFraction: Double = -1
        var continuation: CheckedContinuation<Void, Error>?
    }

    private let lock: OSAllocatedUnfairLock<Data>
    private let onAbort: @Sendable () -> Void

    init(trackCount: Int, onAbort: @escaping @Sendable () -> Void) {
        self.lock = OSAllocatedUnfairLock(initialState: Data(remainingTracks: trackCount))
        self.onAbort = onAbort
    }

    var isAborted: Bool {
        lock.withLock { $0.failure != nil }
    }

    func recordProgress(fraction: Double? = nil) {
        lock.withLock { data in
            data.lastActivity = .now
            if let fraction {
                data.latestFraction = max(data.latestFraction, fraction)
            }
        }
    }

    func snapshot() -> (lastActivity: ContinuousClock.Instant, latestFraction: Double, isDone: Bool) {
        lock.withLock { ($0.lastActivity, $0.latestFraction, $0.completed) }
    }

    func trackDidFinish() {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock { data in
            guard !data.completed else { return nil }
            data.lastActivity = .now
            data.remainingTracks -= 1
            if data.remainingTracks <= 0 {
                data.completed = true
                let c = data.continuation
                data.continuation = nil
                return c
            }
            return nil
        }
        cont?.resume()
    }

    @discardableResult
    func fail(_ error: Error, ifIdleFor timeout: Duration? = nil) -> Bool {
        let (shouldAbort, cont): (Bool, CheckedContinuation<Void, Error>?) = lock.withLock { data in
            guard !data.completed, timeout.map({ ContinuousClock.now - data.lastActivity >= $0 }) ?? true else {
                return (false, nil)
            }
            data.failure = error
            data.completed = true
            let c = data.continuation
            data.continuation = nil
            return (true, c)
        }
        if shouldAbort {
            onAbort()
        }
        cont?.resume(throwing: error)
        return shouldAbort
    }

    func wait(timeout: Duration, phase: String) async throws {
        let monitor = Task.detached {
            while !Task.isCancelled {
                if self.failIfStalled(timeout: timeout, phase: phase) { return }
                try? await Task.sleep(for: min(.milliseconds(50), timeout))
            }
        }
        defer { monitor.cancel() }
        try await withTaskCancellationHandler {
            try await wait()
        } onCancel: {
            self.fail(CancellationError())
        }
    }

    @discardableResult
    private func failIfStalled(timeout: Duration, phase: String) -> Bool {
        fail(LuttyError.message("Video export stalled while \(phase). No progress for \(timeout)."),
             ifIdleFor: timeout)
    }

    private func wait() async throws {
        try await withCheckedThrowingContinuation { continuation in
            let immediate: Result<Void, Error>? = lock.withLock { data in
                if let failure = data.failure { return .failure(failure) }
                if data.completed { return .success(()) }
                data.continuation = continuation
                return nil
            }
            if let immediate {
                continuation.resume(with: immediate)
            }
        }
    }
}
