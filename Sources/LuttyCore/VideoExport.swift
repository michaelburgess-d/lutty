import AudioToolbox
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import VideoToolbox

struct ExportVideoSource {
    let asset: AVAsset
    let original: AVURLAsset
    let track: AVAssetTrack
    let audio: [AVAssetTrack]
    let orientation: CGAffineTransform
    let bounds: CGRect
    let duration: CMTime
    let videoEnd: CMTime
    let fps: Double
    let gaps: [CMTimeRange]
    let warnings: [String]

    init(_ url: URL, timeline: TimelineEdits = TimelineEdits()) async throws {
        let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
        let original = AVURLAsset(url: prepared.url)
        guard let originalTrack = try await original.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let (size, orientation, nominalRate, originalTimes) = try await originalTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange)
        let originalDuration = try await original.load(.duration)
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
        self.audio = audio
        self.orientation = orientation
        self.bounds = bounds
        self.duration = duration
        self.videoEnd = min(max(times.end, gaps.last?.end ?? .zero), duration)
        self.fps = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
        self.gaps = gaps
        self.warnings = prepared.warnings
    }

    static func validateWriter(for plan: ProductionExport.Plan) throws {
        let quickTime = plan.container == "mov"
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(quickTime ? "mov" : "mp4")")
        let writer = try AVAssetWriter(outputURL: url, fileType: quickTime ? .mov : .mp4)
        guard writer.canApply(outputSettings: videoSettings(for: plan), forMediaType: .video) else {
            throw LuttyError.message("The video encoder cannot use the requested format.")
        }
    }

    func write(to destination: URL, configuration: ProductionExport.Configuration, plan: ProductionExport.Plan,
               grade: Grade, engine: GradeEngine, loudness: AudioEditing.LoudnessAnalysis?, includeLocation: Bool,
               progress: (@Sendable (ProductionExport.Progress) async -> Void)?) async throws {
        let reader = try AVAssetReader(asset: asset)
        let isProRes = plan.codec.hasPrefix("prores")
        var decodeSettings = GradeEngine.videoPixelSettings
        if isProRes {
            decodeSettings[kCVPixelBufferPixelFormatTypeKey as String] = NSNumber(value: kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange)
        }
        let video = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
        video.alwaysCopiesSampleData = false
        guard reader.canAdd(video) else { throw LuttyError.message("Could not set up video decoding.") }
        reader.add(video)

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
        let frameRate = plan.framesPerSecond ?? fps
        let convertsRate = configuration.acceptedRates != nil || (plan.targetBytes != nil && frameRate < fps - 0.01)
        let frameStep = convertsRate ? CMTime(seconds: 1 / frameRate, preferredTimescale: 60_000) : nil
        pictureInput.mediaTimeScale = convertsRate || !gaps.isEmpty ? 60_000 : max(1, sourceTimeScale)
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
        var sound: [AudioPipe] = []
        if configuration.id != "prototype", plan.audioMode != .none {
            for audioTrack in audio {
                let gain = try await AudioEditing.gain(for: audioTrack, asset: asset, edits: grade.audio, analysis: loudness)
                sound.append(try await AudioPipe(track: audioTrack, bitrate: plan.audioBitrate,
                                                 channels: plan.audioMode.channelCount, edits: grade.audio, gain: gain,
                                                 reader: reader, writer: writer))
            }
        }

        let end = configuration.id == "prototype" ? min(duration, CMTime(value: 3, timescale: 1)) : duration
        if end < duration { reader.timeRange = CMTimeRange(start: .zero, end: end) }
        guard reader.startReading() else {
            throw reader.error ?? LuttyError.message("Could not start video decoding.")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start video encoding.")
        }
        defer { if writer.status == .writing { writer.cancelWriting() } }
        writer.startSession(atSourceTime: .zero)
        let frames = ExportFrames(output: video, step: frameStep, end: min(end, videoEnd), gaps: gaps,
                                  gapStep: CMTime(seconds: 1 / fps, preferredTimescale: 60_000))
        var wrotePicture = false
        var pictureFinished = false
        var nextProgress = ContinuousClock.now

        // Service all inputs as the muxer requests them to keep A/V interleaved with bounded buffering.
        while !pictureFinished || sound.contains(where: { !$0.finished }) {
            try Task.checkCancellation()
            guard writer.status == .writing, reader.status != .failed else {
                throw writer.error ?? reader.error ?? LuttyError.message("Video export stopped.")
            }
            var progressed = false
            if !pictureFinished && pictureInput.isReadyForMoreMediaData {
                let timestamp: CMTime? = try autoreleasepool {
                    if let (pixels, time) = try frames.next() {
                        try append(pixels, at: time, plan: plan, grade: grade, engine: engine, picture: picture,
                                   writer: writer)
                        wrotePicture = true
                        return time
                    } else {
                        guard wrotePicture else {
                            throw reader.error ?? LuttyError.message("No video frames were decoded.")
                        }
                        pictureFinished = true
                        pictureInput.markAsFinished()
                        return nil
                    }
                }
                if let progress, let timestamp, ContinuousClock.now >= nextProgress {
                    await progress(.encoding(min(1, max(0, timestamp.seconds / end.seconds))))
                    nextProgress = ContinuousClock.now.advanced(by: .milliseconds(250))
                }
                progressed = true
            }
            for index in sound.indices where !sound[index].finished && sound[index].input.isReadyForMoreMediaData {
                try autoreleasepool { try sound[index].advance(writer: writer) }
                progressed = true
            }
            if !progressed { try await Task.sleep(for: .milliseconds(2)) }
        }

        if let error = reader.error { throw error }
        await progress?(.finalizing)
        writer.endSession(atSourceTime: end)
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw writer.error ?? LuttyError.message("Video export did not finish.")
        }
    }

    private func append(_ pixels: CVPixelBuffer?, at time: CMTime, plan: ProductionExport.Plan, grade: Grade,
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
        engine.context.render(rendered, to: buffer, bounds: rendered.extent, colorSpace: GradeEngine.rec709)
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

/// A two-frame cursor holds the previous decoded picture on the target frame grid when converting fps.
private final class ExportFrames {
    private let output: AVAssetReaderTrackOutput
    private let step: CMTime?
    private let end: CMTime
    private let gaps: [CMTimeRange]
    private let gapStep: CMTime
    private var current: CMSampleBuffer?
    private var following: CMSampleBuffer?
    private var time: CMTime?
    private var nextGapTime: CMTime?
    private var gapIndex = 0
    private var started = false

    init(output: AVAssetReaderTrackOutput, step: CMTime?, end: CMTime, gaps: [CMTimeRange], gapStep: CMTime) {
        self.output = output
        self.step = step
        self.end = end
        self.gaps = gaps
        self.gapStep = gapStep
        nextGapTime = gaps.first?.start
    }

    func next() throws -> (CVPixelBuffer?, CMTime)? {
        if step == nil, gaps.isEmpty {
            guard let frame = try readPicture(), frame.presentationTimeStamp < end else { return nil }
            return (frame.imageBuffer, frame.presentationTimeStamp)
        }
        if !started {
            following = try readPicture()
            time = [following?.presentationTimeStamp, nextGapTime].compactMap { $0 }.min()
            started = true
        }
        if let step {
            guard let time, time < end else { return nil }
            self.time = time + step
            while let next = following, next.presentationTimeStamp <= time {
                try Task.checkCancellation()
                current = next
                following = try readPicture()
            }
            if isGap(time) {
                current = nil
                return (nil, time)
            }
            guard let frame = current ?? following else { return nil }
            return (frame.imageBuffer, time)
        }
        if let gap = nextGapTime, gap < end,
           following.map({ gap <= $0.presentationTimeStamp }) ?? true {
            advanceGap(from: gap)
            return (nil, gap)
        }
        guard let frame = following, frame.presentationTimeStamp < end else { return nil }
        following = try readPicture()
        return (frame.imageBuffer, frame.presentationTimeStamp)
    }

    private func readPicture() throws -> CMSampleBuffer? {
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let time = sample.presentationTimeStamp
            if sample.imageBuffer != nil, time.isNumeric, time >= .zero, !isGap(time) {
                return sample
            }
        }
        return nil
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

private struct AudioPipe {
    let output: AVAssetReaderOutput
    let input: AVAssetWriterInput
    var finished = false

    init(track: AVAssetTrack, bitrate: Int?, channels requestedChannels: Int? = nil, edits: AudioEdits, gain: Double,
         reader: AVAssetReader, writer: AVAssetWriter) async throws {
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first, let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee,
              stream.mSampleRate > 0, stream.mChannelsPerFrame > 0 else {
            throw LuttyError.message("Audio track format is unavailable.")
        }
        let linearPCM: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let sourceChannels = Int(stream.mChannelsPerFrame)
        // The native AAC encoder requires stereo for the 320 kbps preset.
        let channels = requestedChannels ?? bitrate.map { rate in
            if rate > 160_000 { return 2 }
            if rate < 48_000 { return 1 }
            return min(sourceChannels, 2)
        } ?? sourceChannels
        var settings: [String: Any]
        var decodeSettings = linearPCM
        if let bitrate {
            settings = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVEncoderBitRateKey: bitrate,
                AVEncoderBitRateStrategyKey: AVAudioBitRateStrategy_Constant,
                AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: channels,
            ]
            decodeSettings[AVSampleRateKey] = 48_000
            decodeSettings[AVNumberOfChannelsKey] = channels
        } else {
            settings = linearPCM
            settings[AVSampleRateKey] = stream.mSampleRate
            settings[AVNumberOfChannelsKey] = channels
            if requestedChannels != nil {
                decodeSettings[AVSampleRateKey] = stream.mSampleRate
                decodeSettings[AVNumberOfChannelsKey] = channels
            }
        }
        var layoutSize = 0
        if channels == sourceChannels,
           let layout = CMAudioFormatDescriptionGetChannelLayout(format, sizeOut: &layoutSize),
           layoutSize > 0 {
            settings[AVChannelLayoutKey] = Data(bytes: layout, count: layoutSize)
        }
        let output: AVAssetReaderOutput
        if edits.isNeutral {
            output = AVAssetReaderTrackOutput(track: track, outputSettings: decodeSettings)
        } else {
            let edited = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: decodeSettings)
            let mix = AVMutableAudioMix()
            mix.inputParameters = [try AudioEditing.inputParameters(for: track, edits: edits, gain: gain)]
            edited.audioMix = mix
            output = edited
        }
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output), writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw LuttyError.message("Could not set up audio export.")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.marksOutputTrackAsEnabled = try await track.load(.isEnabled)
        input.languageCode = try await track.load(.languageCode)
        input.extendedLanguageTag = try await track.load(.extendedLanguageTag)
        guard writer.canAdd(input) else { throw LuttyError.message("Could not add audio to the export.") }
        reader.add(output)
        writer.add(input)
        self.output = output
        self.input = input
    }

    mutating func advance(writer: AVAssetWriter) throws {
        while let sample = output.copyNextSampleBuffer() {
            guard sample.numSamples > 0 else { continue }
            guard input.append(sample) else {
                throw writer.error ?? LuttyError.message("Could not write the audio track.")
            }
            return
        }
        input.markAsFinished()
        finished = true
    }
}
