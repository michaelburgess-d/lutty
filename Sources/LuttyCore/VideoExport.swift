import AudioToolbox
import AVFoundation
import CoreImage
import CoreVideo
import Darwin
import Foundation
import os
import VideoToolbox

struct ExportVideoSource {
    let asset: AVAsset
    let original: AVURLAsset
    let track: AVAssetTrack
    private let sourceTrack: AVAssetTrack
    let audio: [AVAssetTrack]
    private let geometry: VideoFrameGeometry
    let bounds: CGRect
    let duration: CMTime
    let videoEnd: CMTime
    let fps: Double
    let frameDuration: CMTime
    private let sourceFrameDuration: CMTime
    let timelineChangesPlayback: Bool
    let gaps: [CMTimeRange]
    let warnings: [String]
    /// The source track's transfer summary. An HLG delivery restores highlights per frame instead, for the
    /// frames that went through the HDR input transform (`GradeEngine.receivesHDRInputTransform`).
    let transfer: VideoTransfer

    private let retimedSegments: [TimelineSegment]?
    let ownerSegments: [TimelineSegment]
    let timeline: TimelineEdits
    let originalDuration: CMTime
    private let originalVideoRange: CMTimeRange
    private let originalVideoGaps: [CMTimeRange]
    /// Keeps the prepared MKV remux in use for this export.
    private let prepared: MediaFormats.PreparedVideo

    /// Production opts into native retiming only for grades with speed changes or holds.
    init(_ url: URL, timeline: TimelineEdits = TimelineEdits(), useNativeRetiming: Bool = false) async throws {
        let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
        let original = prepared.makeAsset(preciseTiming: useNativeRetiming)
        guard let originalTrack = try await original.loadTracks(withMediaType: .video).first else {
            throw LuttyError.message("This file has no video track.")
        }
        let (size, orientation, nominalRate, originalTimes, originalScale, originalMinFrameDuration) = try await originalTrack.load(
            .naturalSize, .preferredTransform, .nominalFrameRate, .timeRange, .naturalTimeScale, .minFrameDuration)
        let originalDuration = try await original.load(.duration)
        let rawFPS = nominalRate.isFinite && nominalRate > 0 ? Double(nominalRate) : 30
        let rawFrameDuration = Self.resolvedFrameDuration(minFrameDuration: originalMinFrameDuration,
                                                          timeScale: originalScale, fps: rawFPS)
        let fps = timeline.conformedFrameRate?.value ?? rawFPS
        let frameDuration = timeline.conformedFrameRate?.frameDuration ?? rawFrameDuration
        let snappedSegments = try await timeline.snappedSegments(sourceDuration: originalDuration, track: originalTrack)
        let retimedSegments: [TimelineSegment]? = useNativeRetiming ? snappedSegments : nil
        let asset: AVAsset = if useNativeRetiming { original } else { try await timeline.asset(from: original) }
        let duration: CMTime
        let times: CMTimeRange
        let track: AVAssetTrack
        if let retimedSegments {
            track = originalTrack
            duration = retimedSegments.last?.endTime ?? .zero
            times = originalTimes
        } else if timeline.changesPlayback {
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
        let geometry = VideoFrameGeometry(naturalSize: size, orientation: orientation)
        let bounds = geometry.bounds
        guard duration.isNumeric, duration.seconds > 0, times.end.isNumeric,
              bounds.width.isFinite, bounds.height.isFinite, bounds.width > 0, bounds.height > 0 else {
            throw LuttyError.message("Video dimensions or duration are unavailable.")
        }
        let audioRange = CMTimeRange(start: .zero, end: duration)
        var audio: [AVAssetTrack] = []
        for audioTrack in try await asset.loadTracks(withMediaType: .audio) {
            let hasMedia = if let retimedSegments {
                try await Self.hasRetimedAudioMedia(in: retimedSegments, track: audioTrack)
            } else {
                try await Self.hasAudioMedia(in: audioRange, track: audioTrack)
            }
            if hasMedia { audio.append(audioTrack) }
        }
        let gaps = snappedSegments.filter(\.isGap).map {
            CMTimeRange(start: $0.startTime, end: $0.endTime)
        }
        self.prepared = prepared
        self.retimedSegments = retimedSegments
        self.ownerSegments = snappedSegments
        self.timeline = timeline
        self.originalDuration = originalDuration
        self.originalVideoRange = originalTimes
        self.originalVideoGaps = if useNativeRetiming {
            try await originalTrack.load(.segments).filter(\.isEmpty).map(\.timeMapping.target).filter { !$0.isEmpty }
        } else { [] }
        self.asset = asset
        self.original = original
        self.track = track
        self.sourceTrack = originalTrack
        self.audio = audio
        self.geometry = geometry
        self.bounds = bounds
        self.duration = duration
        self.videoEnd = useNativeRetiming ? duration : min(max(times.end, gaps.last?.end ?? .zero), duration)
        self.fps = fps
        self.frameDuration = frameDuration
        self.sourceFrameDuration = rawFrameDuration
        self.timelineChangesPlayback = timeline.changesPlayback
        self.gaps = gaps
        self.warnings = prepared.warnings
        self.transfer = VideoTransfer.of(try await originalTrack.load(.formatDescriptions))
    }

    /// The cut transitions of `timeline` on this source's own snapped shots.
    func resolvedTransitions(for timeline: TimelineEdits) -> [ResolvedTransitionSpan] {
        timeline.resolvedTransitions(segments: ownerSegments, sourceDuration: originalDuration)
    }

    /// The volume of each shot, on the same snapped shots as the picture and the transitions.
    var shotLevels: ShotLevels { ShotLevels(segments: ownerSegments) }

    /// How each audio track of this source exports under `plan`, keyed by track.
    func audioPlans(for plan: ProductionExport.Plan, edits: AudioEdits,
                    truncated: Bool = false) async throws -> [CMPersistentTrackID: AudioTrackPlan] {
        guard plan.audioMode != .none else { return [:] }
        if !edits.removed, !edits.voiceReplacements.isEmpty {
            try await VoiceReplacementMixer.validate(
                edits.voiceReplacements, forClip: original.url, timeline: timeline, audioRemoved: edits.removed
            )
        }
        guard retimedSegments == nil || !truncated else {
            throw LuttyError.message("Truncation is unavailable for retimed audio export.")
        }
        var plans: [CMPersistentTrackID: AudioTrackPlan] = [:]
        for track in audio {
            plans[track.trackID] = try await AudioTrackPlan.resolve(
                track: track, bitrate: plan.audioBitrate, requestedChannels: plan.audioMode.channelCount,
                container: plan.container == "mov" ? "mov" : "mp4", edits: edits,
                timelineChangesPlayback: retimedSegments != nil || timelineChangesPlayback || shotLevels.isActive,
                truncated: truncated)
        }
        return plans
    }

    /// The formats loudness analysis measures: each processed track as its export delivers it.
    func audioDeliveries(for plan: ProductionExport.Plan,
                         edits: AudioEdits) async throws -> [CMPersistentTrackID: AudioDeliveryFormat] {
        try await audioPlans(for: plan, edits: edits).compactMapValues(\.processedDelivery)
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

    func retimedOutputTimeScale(configuration: ProductionExport.Configuration, plan: ProductionExport.Plan)
        throws -> CMTimeScale? {
        guard retimedSegments != nil else { return nil }
        let end = exportEnd(configuration: configuration)
        guard end == duration || plan.audioMode == .none else {
            throw LuttyError.message("Truncation is unavailable for retimed audio export.")
        }
        return try Self.retimedTimeScale(step: retimedStep(for: plan), end: end)
    }

    private func exportEnd(configuration: ProductionExport.Configuration) -> CMTime {
        configuration.id == "prototype" ? min(duration, CMTime(value: 3, timescale: 1)) : duration
    }

    private func retimedStep(for plan: ProductionExport.Plan) -> CMTime {
        (plan.frameRate ?? FrameRate.resolve(sourceFPS: fps, acceptedRates: nil, frameDuration: frameDuration).rate)
            .frameDuration
    }

    func write(to destination: URL, in staging: ExportStaging, configuration: ProductionExport.Configuration, plan: ProductionExport.Plan,
               grade: Grade, engine: GradeEngine, loudness: AudioEditing.LoudnessAnalysis?, includeLocation: Bool,
               includeMetadata: Bool = true,
               audioCalibration: inout AudioCalibrationCache, stallTimeout: Duration = .seconds(45),
               precomputedAudio: [ProductionExport.ClipExportReference.AudioKey: ProductionExport.ClipExportReference.AudioValues]? = nil,
               usesExternalFinalizingWatchdog: Bool = false,
               progress: (@Sendable (ProductionExport.Progress) async -> Void)?,
               onActivity: (@Sendable (String) -> Void)? = nil) async throws -> (audioTracks: Int, warnings: [String]) {
        let end = exportEnd(configuration: configuration)
        let truncated = end < duration
        if configuration.id != "prototype", plan.audioMode != .none,
           !grade.audio.removed, !grade.audio.voiceReplacements.isEmpty {
            try await VoiceReplacementMixer.validate(
                grade.audio.voiceReplacements, forClip: original.url, timeline: grade.timeline, audioRemoved: grade.audio.removed
            )
        }
        let retimedScale = try retimedOutputTimeScale(configuration: configuration, plan: plan)
        let isProRes = plan.codec.hasPrefix("prores")
        let decodeSettings = try await GradeEngine.videoPixelSettings(for: track, pixelFormat422: isProRes)
        let quickTime = destination.pathExtension == "mov"
        let writer = try AVAssetWriter(outputURL: destination, fileType: quickTime ? .mov : .mp4)
        writer.shouldOptimizeForNetworkUse = plan.container == "mp4"
        writer.directoryForTemporaryFiles = staging.url
        writer.metadata = includeMetadata
            ? await videoMetadata(grade, includeLocation: includeLocation, quickTime: quickTime)
            : []
        let encodeSettings = Self.videoSettings(for: plan)
        guard writer.canApply(outputSettings: encodeSettings, forMediaType: .video) else {
            throw LuttyError.message("The video encoder cannot use the requested format.")
        }
        let pictureInput = AVAssetWriterInput(mediaType: .video, outputSettings: encodeSettings)
        let frameStep = plan.frameStep
        let retimedStep = retimedStep(for: plan)
        if let scale = retimedScale {
            pictureInput.mediaTimeScale = scale
            writer.movieTimeScale = scale
        } else {
            let sourceTimeScale = try await track.load(.naturalTimeScale)
            pictureInput.mediaTimeScale = plan.outputTimeScale(sourceTimeScale: sourceTimeScale, hasGaps: !gaps.isEmpty)
        }
        let isEightBit = !isProRes && plan.codec != MediaFormats.VideoCodec.hevc10.rawValue
        guard plan.dynamicRange == .sdr || !isEightBit else {
            throw LuttyError.message("HLG export needs HEVC 10-bit or ProRes.")
        }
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

        let outputRange = CMTimeRange(start: .zero, end: end)
        let videoReader: ExportPictureReader
        if let retimedSegments {
            videoReader = try ExportPictureReader(asset: original, track: sourceTrack, settings: decodeSettings,
                                                  segments: retimedSegments, trackRange: originalVideoRange,
                                                  preroll: sourceFrameDuration, editedEnd: end)
        } else {
            let mappings: [CMTimeMapping]
            if timelineChangesPlayback {
                let segments = try await track.load(.segments)
                mappings = segments.filter { !$0.isEmpty }.map(\.timeMapping)
            } else {
                mappings = [CMTimeMapping(source: outputRange, target: outputRange)]
            }
            videoReader = ExportPictureReader(asset: original, track: sourceTrack, settings: decodeSettings,
                                              mappings: mappings, range: outputRange)
        }
        defer { videoReader.cancel() }

        let resolvedTransitions = self.resolvedTransitions(for: grade.timeline)
        let activeVideoTransitions = resolvedTransitions.filter { $0.effectiveDuration > 0 }
        let transitionTimeMap: TimelineTimeMap? = activeVideoTransitions.isEmpty
            ? nil
            : TimelineTimeMap(segments: ownerSegments, sourceDuration: originalDuration, transitions: activeVideoTransitions)
        // One reader per side, because the two sides can be far apart in the source.
        let makeSampler = {
            TransitionBranchSampler(asset: original, track: sourceTrack, decodeSettings: decodeSettings,
                                    frameDuration: sourceFrameDuration)
        }
        let transitionSamplersBox: UncheckedBox<TransitionSamplers?> = UncheckedBox(
            activeVideoTransitions.isEmpty ? nil : (outgoing: makeSampler(), incoming: makeSampler())
        )

        var sound: [AudioPipe] = []
        var warnings: [String] = []
        if configuration.id != "prototype", plan.audioMode != .none {
            let plans = try await audioPlans(for: plan, edits: grade.audio, truncated: truncated)
            let voiceReplacementSources = (!grade.audio.silencesTrack && !grade.audio.voiceReplacements.isEmpty)
                ? try await VoiceReplacementMixer.load(grade.audio.voiceReplacements)
                : []
            let tapes = audioCalibration.tapes
            let allAudioTracks = precomputedAudio != nil ? (try await asset.loadTracks(withMediaType: .audio)) : []
            let audioOrdinalByTrackID = Dictionary(
                uniqueKeysWithValues: allAudioTracks.enumerated().map { ($0.element.trackID, $0.offset) }
            )
            for audioTrack in audio {
                guard var trackPlan = plans[audioTrack.trackID] else { continue }
                if truncated, !(try await Self.hasAudioMedia(in: outputRange, track: audioTrack)) { continue }
                let range = truncated ? outputRange : nil
                let route: AudioPipe.Setup
                let retimedInput: RetimedAudioExportInput?
                let boundaries: AudioEditing.BoundaryPlan
                let trackOrdinal = audioOrdinalByTrackID[audioTrack.trackID]
                var gain: Double
                let usedPrecomputedGain: Bool
                if let retimedSegments {
                    guard let delivery = trackPlan.processedDelivery else {
                        throw LuttyError.message("Retimed audio export requires a processed delivery.")
                    }
                    let trackRange = try await audioTrack.load(.timeRange)
                    let input = try RetimedAudioExportInput(
                        asset: original, track: audioTrack, segments: retimedSegments,
                        trackRange: trackRange, sampleRate: delivery.sampleRate, transitions: resolvedTransitions)
                    guard input.plan.runs.contains(where: { $0.sourceFrames != nil }) else { continue }
                    retimedInput = input
                    boundaries = .empty
                    route = try AudioPipe.setup(retimed: input, plan: trackPlan, writer: writer, timeRange: range,
                                                voiceReplacements: voiceReplacementSources)
                    let audioKey = trackOrdinal.map {
                        ProductionExport.ClipExportReference.AudioKey(
                            ordinal: $0, deliveryKey: delivery.key, aacBitrate: delivery.aac?.bitrate
                        )
                    }
                    if let audioKey, let pre = precomputedAudio?[audioKey] {
                        gain = pre.gain
                        if let calibratedCeiling = pre.calibratedLimiterCeilingDB {
                            trackPlan.delivery.limiterCeilingDB = calibratedCeiling
                        }
                        usedPrecomputedGain = true
                    } else {
                        onActivity?("loudness measurement")
                        let edits = grade.audio
                        gain = try await AudioReadback.run(
                            timeout: stallTimeout, phase: "measuring loudness",
                            onProgress: { onActivity?("loudness measurement") }) { state in
                            try await AudioEditing.gain(for: input, edits: edits, delivery: delivery, tapes: tapes,
                                                        voiceReplacements: voiceReplacementSources,
                                                        recordProgress: { state.recordProgress() })
                        }
                        usedPrecomputedGain = false
                    }
                } else {
                    retimedInput = nil
                    if trackPlan.processedDelivery != nil {
                        onActivity?("preparing audio")
                        boundaries = try await audioCalibration.boundaries(for: audioTrack, transitions: resolvedTransitions,
                                                                           levels: shotLevels, stallTimeout: stallTimeout,
                                                                           recordProgress: { onActivity?("preparing audio") })
                    } else {
                        boundaries = .empty
                    }
                    // Each audio track has its own reader across composition edit boundaries.
                    let audioReader = try AVAssetReader(asset: asset)
                    if let range { audioReader.timeRange = range }
                    route = try AudioPipe.setup(track: audioTrack, plan: trackPlan, boundaries: boundaries,
                                                reader: audioReader, writer: writer,
                                                voiceReplacements: voiceReplacementSources,
                                                clipDuration: end)
                    if let delivery = route.plan.processedDelivery {
                        let audioKey = trackOrdinal.map {
                            ProductionExport.ClipExportReference.AudioKey(
                                ordinal: $0, deliveryKey: delivery.key, aacBitrate: delivery.aac?.bitrate
                            )
                        }
                        if let audioKey, let pre = precomputedAudio?[audioKey] {
                            gain = pre.gain
                            if let calibratedCeiling = pre.calibratedLimiterCeilingDB {
                                trackPlan.delivery.limiterCeilingDB = calibratedCeiling
                            }
                            usedPrecomputedGain = true
                        } else {
                            onActivity?("loudness measurement")
                            let media = UncheckedBox((track: audioTrack, asset: asset))
                            let (edits, plan) = (grade.audio, boundaries)
                            gain = try await AudioReadback.run(
                                timeout: stallTimeout, phase: "measuring loudness",
                                onProgress: { onActivity?("loudness measurement") }) { state in
                                try await AudioEditing.gain(for: media.value.track, asset: media.value.asset, edits: edits,
                                                            analysis: loudness, delivery: delivery, boundaries: plan,
                                                            tapes: tapes, voiceReplacements: voiceReplacementSources,
                                                            recordProgress: { state.recordProgress() })
                            }
                            usedPrecomputedGain = false
                        }
                    } else {
                        gain = 1
                        usedPrecomputedGain = false
                    }
                }
                if route.plan.verifiesAAC {
                    onActivity?("audio calibration")
                    let calibrated: AudioCalibrationCache.Result
                    if let retimedInput {
                        // The legacy retry cache does not identify a snapped timeline.
                        let result = try await AudioCodecCeiling.calibrate(
                            trackPlan, retimed: retimedInput, edits: grade.audio, gain: gain,
                            timeRange: range, in: staging, stallTimeout: stallTimeout, tapes: tapes,
                            preserveLoudnessGain: usedPrecomputedGain, voiceReplacements: voiceReplacementSources,
                            onProgress: { onActivity?("audio calibration") })
                        calibrated = .init(plan: result.plan, gain: result.gain,
                                           loudnessShortfallLU: result.loudnessShortfallLU)
                    } else {
                        let key = AudioCalibrationCache.Key(delivery: trackPlan.delivery, edits: grade.audio,
                                                            gain: gain, range: range)
                        calibrated = try await audioCalibration.resolve(trackID: audioTrack.trackID, key: key) {
                            let result = try await AudioCodecCeiling.calibrate(
                                trackPlan, track: audioTrack, asset: asset, edits: grade.audio, gain: gain,
                                timeRange: range, boundaries: boundaries, in: staging, stallTimeout: stallTimeout,
                                tapes: tapes, preserveLoudnessGain: usedPrecomputedGain, voiceReplacements: voiceReplacementSources,
                                onProgress: { onActivity?("audio calibration") })
                            return .init(plan: result.plan, gain: result.gain,
                                         loudnessShortfallLU: result.loudnessShortfallLU)
                        }
                    }
                    (trackPlan, gain) = (calibrated.plan, calibrated.gain)
                    if let miss = calibrated.loudnessShortfallLU {
                        let amount = abs(miss).formatted(.number.precision(.fractionLength(1)))
                        let direction = miss > 0 ? "below" : "above"
                        warnings.append("AAC audio track \(sound.count + 1) measured \(amount) LU \(direction) its loudness reference.")
                    }
                }
                sound.append(try AudioPipe(route, edits: grade.audio, gain: gain,
                                           limiterCeilingDB: trackPlan.delivery.limiterCeilingDB, tapes: tapes))
            }
        }

        struct VideoFrameWorkItem: @unchecked Sendable {
            let pixels: CVPixelBuffer?
            let previousTime: CMTime?
            let nextPixels: CVPixelBuffer?
            let nextTime: CMTime?
            let blurPreviousPixels: CVPixelBuffer?
            let blurPreviousTime: CMTime?
            let blendPhase: Double
            let slowMotionMethod: SlowMotionMethod
            let isDiscontinuity: Bool
            let sourceTime: CMTime?
            let editedTime: CMTime
            let pictureOwner: UUID?

            func withBlurNeighbors(
                previousPixels: CVPixelBuffer?,
                previousTime blurPrevTime: CMTime?,
                nextPixels resolvedNextPixels: CVPixelBuffer?,
                nextTime resolvedNextTime: CMTime?,
                isDiscontinuity resolvedDiscontinuity: Bool
            ) -> VideoFrameWorkItem {
                VideoFrameWorkItem(
                    pixels: pixels,
                    previousTime: previousTime,
                    nextPixels: resolvedNextPixels,
                    nextTime: resolvedNextTime,
                    blurPreviousPixels: previousPixels,
                    blurPreviousTime: blurPrevTime,
                    blendPhase: blendPhase,
                    slowMotionMethod: slowMotionMethod,
                    isDiscontinuity: resolvedDiscontinuity,
                    sourceTime: sourceTime,
                    editedTime: editedTime,
                    pictureOwner: pictureOwner
                )
            }
        }

        let videoBuffer = BoundedSampleQueue<VideoFrameWorkItem>(capacity: 2)
        let audioBuffers = sound.map { _ in BoundedSampleQueue<CMSampleBuffer>(capacity: 8) }
        let videoWriterQueue = DispatchQueue(label: "lutty.export.video.writer", qos: .userInitiated)
        let audioWriterQueues = sound.indices.map {
            DispatchQueue(label: "lutty.export.audio.\($0).writer", qos: .userInitiated)
        }
        let finalizationQueue = DispatchQueue(label: "lutty.export.finalize", qos: .utility)
        let writerBox = UncheckedBox(writer)
        let opticalFlowBox = UncheckedBox(OpticalFlowSession())
        let frameFXBox = UncheckedBox(VTFrameProcessorPipeline())
        let presentedBox = UncheckedBox(PresentedFrames())
        let renderWindowBox = UncheckedBox(OrderedRenderWindow(context: engine.context) { [weak writer] buffer, time in
            guard let writer else { throw CancellationError() }
            guard picture.append(buffer, withPresentationTime: time) else {
                throw writer.error ?? LuttyError.message("Could not write a video frame.")
            }
        })
        // AVAssetWriter.cancelWriting() can delete a substituted path. Close the pumps on
        // abort and let the writer unwind once any append or finalization call releases it.
        let pipes = UncheckedBox(sound)
        let pumpState = ExportPumpState(trackCount: 1 + sound.count,
                                        onProgress: { onActivity?("video encoding") }) {
            videoReader.cancel()
            // Each pipe stops at its next read and releases its reader and chain on its own queue.
            for pipe in pipes.value { pipe.cancel() }
            videoBuffer.close()
            for buffer in audioBuffers { buffer.close() }
        }

        let baseReadFrame: () throws -> VideoFrameWorkItem?
        if let retimedSegments {
            let cursor = try RetimedPictureCursor(segments: retimedSegments, frameDuration: retimedStep,
                                                  sourceGaps: originalVideoGaps, truncateAt: end,
                                                  isAborted: { pumpState.isAborted }) {
                try videoReader.next().map { RetimedPictureCursor.Sample(time: $0.sourceTime, pixels: $0.pixels) }
            }
            baseReadFrame = {
                try cursor.next().map { frame in
                    let isInterpolated = frame.nextSample != nil && frame.blendPhase > 1e-4 && frame.blendPhase < 1.0 - 1e-4
                        && frame.slowMotionMethod != .nearest
                    let resolvedSourceTime = isInterpolated ? (frame.sourceTime ?? frame.sample?.time)
                        : (frame.sample?.time ?? frame.sourceTime)
                    return VideoFrameWorkItem(
                        pixels: frame.sample?.pixels,
                        previousTime: frame.sample?.time,
                        nextPixels: frame.nextSample?.pixels,
                        nextTime: frame.nextSample?.time,
                        blurPreviousPixels: nil,
                        blurPreviousTime: nil,
                        blendPhase: frame.blendPhase,
                        slowMotionMethod: frame.slowMotionMethod,
                        isDiscontinuity: frame.isDiscontinuity,
                        sourceTime: resolvedSourceTime,
                        editedTime: frame.editedTime,
                        pictureOwner: frame.pictureOwner
                    )
                }
            }
        } else {
            let frames = ExportFrames(reader: videoReader, step: frameStep, end: min(end, videoEnd), gaps: gaps,
                                      gapStep: FrameRate.matching(fps).frameDuration, frameDuration: frameDuration,
                                      discardSlivers: timelineChangesPlayback, isAborted: { pumpState.isAborted })
            let segments = ownerSegments
            let opticalFlowFRC = plan.frameProcessing?.frameRateMode == .opticalFlow && frameStep != nil
            if opticalFlowFRC {
                baseReadFrame = {
                    guard let window = try frames.nextWindow() else { return nil }
                    let owner = window.pixels == nil ? nil : ShotFrameOwner.sectionID(at: window.time, in: segments, mode: .stream)
                    return VideoFrameWorkItem(
                        pixels: window.pixels,
                        previousTime: window.sourceTime,
                        nextPixels: window.nextPixels,
                        nextTime: window.nextTime,
                        blurPreviousPixels: nil,
                        blurPreviousTime: nil,
                        blendPhase: window.phase,
                        slowMotionMethod: .nearest,
                        isDiscontinuity: window.isDiscontinuity,
                        sourceTime: window.sourceTime,
                        editedTime: window.time,
                        pictureOwner: owner
                    )
                }
            } else {
                baseReadFrame = {
                    guard let frame = try frames.next() else { return nil }
                    let owner = frame.0 == nil ? nil : ShotFrameOwner.sectionID(at: frame.1, in: segments, mode: .stream)
                    return VideoFrameWorkItem(
                        pixels: frame.0,
                        previousTime: nil,
                        nextPixels: nil,
                        nextTime: nil,
                        blurPreviousPixels: nil,
                        blurPreviousTime: nil,
                        blendPhase: 0,
                        slowMotionMethod: .nearest,
                        isDiscontinuity: false,
                        sourceTime: frame.2,
                        editedTime: frame.1,
                        pictureOwner: owner
                    )
                }
            }
        }

        let motionBlurActive = PictureAdjustments.clamp(grade.picture.motionBlur, to: 0...1) > 0
        let temporalActive = grade.picture.temporalNoiseReduction
            && PictureAdjustments.clamp(grade.picture.noiseReduction, to: 0...1) > 0
        let neighborsActive = motionBlurActive || temporalActive
        let readFrame: () throws -> VideoFrameWorkItem?
        if neighborsActive {
            let nominalDuration = (frameDuration.isNumeric && frameDuration > .zero)
                ? frameDuration
                : CMTime(value: 1, timescale: 30)
            let maxNeighborSpan = CMTimeMultiply(nominalDuration, multiplier: 2)
            func isContinuousSpan(from earlier: CMTime, to later: CMTime) -> Bool {
                guard earlier.isNumeric, later.isNumeric, later > earlier else { return false }
                let delta = later - earlier
                return delta.isNumeric && delta > .zero && delta <= maxNeighborSpan
            }
            var pending: VideoFrameWorkItem?
            var lastEmittedPixels: CVPixelBuffer?
            var lastEmittedSourceTime: CMTime?
            var pendingDiscontinuity = false
            var upstreamEnded = false
            readFrame = {
                if pending == nil {
                    if upstreamEnded { return nil }
                    guard let first = try baseReadFrame() else {
                        upstreamEnded = true
                        return nil
                    }
                    pending = first
                }
                guard let cur = pending else { return nil }
                let nxt: VideoFrameWorkItem?
                if upstreamEnded {
                    nxt = nil
                } else {
                    nxt = try baseReadFrame()
                    if nxt == nil {
                        upstreamEnded = true
                    }
                }
                let continuousNext: Bool
                if cur.pixels != nil,
                   let nxt, nxt.pixels != nil,
                   let curTime = cur.sourceTime,
                   let nxtTime = nxt.sourceTime {
                    continuousNext = isContinuousSpan(from: curTime, to: nxtTime)
                } else {
                    continuousNext = false
                }
                let blurPrevPixels: CVPixelBuffer?
                let blurPrevTime: CMTime?
                if cur.pixels != nil,
                   let prevPixels = lastEmittedPixels,
                   let prevTime = lastEmittedSourceTime,
                   let curTime = cur.sourceTime,
                   isContinuousSpan(from: prevTime, to: curTime) {
                    blurPrevPixels = prevPixels
                    blurPrevTime = prevTime
                } else {
                    blurPrevPixels = nil
                    blurPrevTime = nil
                }
                let resolvedNextPixels: CVPixelBuffer?
                let resolvedNextTime: CMTime?
                if cur.nextPixels != nil {
                    resolvedNextPixels = cur.nextPixels
                    resolvedNextTime = cur.nextTime
                } else if continuousNext, let nxt {
                    resolvedNextPixels = nxt.pixels
                    resolvedNextTime = nxt.sourceTime
                } else {
                    resolvedNextPixels = nil
                    resolvedNextTime = nil
                }
                let isDiscontinuity = cur.isDiscontinuity || pendingDiscontinuity
                pendingDiscontinuity = !continuousNext && nxt != nil
                if let curPixels = cur.pixels, let curTime = cur.sourceTime {
                    if curTime != lastEmittedSourceTime {
                        lastEmittedPixels = curPixels
                        lastEmittedSourceTime = curTime
                    }
                } else if cur.pixels == nil {
                    lastEmittedPixels = nil
                    lastEmittedSourceTime = nil
                }
                pending = nxt
                return cur.withBlurNeighbors(
                    previousPixels: blurPrevPixels,
                    previousTime: blurPrevTime,
                    nextPixels: resolvedNextPixels,
                    nextTime: resolvedNextTime,
                    isDiscontinuity: isDiscontinuity
                )
            }
        } else {
            readFrame = baseReadFrame
        }
        // `plan.frameProcessing` is nil when only `frameProcessingQuality` is set (no FRC/SR/targetFps),
        // so fall back to `configuration.frameProcessing.quality` for picture-level motion blur.
        let frameProcessingQuality = plan.frameProcessing?.quality ?? configuration.frameProcessing.quality

        try Task.checkCancellation()
        // The download reports nothing, so it must not run under the audio stages' short limit.
        onActivity?("preparing")
        if configuration.allowModelDownload,
           Self.superResolutionEngages(plan: plan),
           SuperResolutionAsset.status() != "ready" {
            try await SuperResolutionAsset.download()
        }
        try Task.checkCancellation()
        try staging.requireUnused(destination)
        let beforeStart = try staging.writerEntries()
        guard writer.startWriting() else {
            throw writer.error ?? LuttyError.message("Could not start video encoding.")
        }
        try staging.recordMovie(destination, since: beforeStart)
        writer.startSession(atSourceTime: .zero)

        let videoPump = ExportTrackPump(
            label: "video", writerQueue: videoWriterQueue, buffer: videoBuffer, input: pictureInput, state: pumpState,
            requiresSamples: true, read: { try pumpState.readVideo(readFrame) }, onReaderExit: videoReader.stopReading
        ) { [weak writer] sample, frameIndex in
            guard writer != nil else { throw CancellationError() }
            try append(sample.pixels, previousTime: sample.previousTime,
                       nextPixels: sample.nextPixels, nextTime: sample.nextTime,
                       blurPreviousPixels: sample.blurPreviousPixels, blurPreviousTime: sample.blurPreviousTime,
                       blendPhase: sample.blendPhase, slowMotionMethod: sample.slowMotionMethod,
                       isDiscontinuity: sample.isDiscontinuity, opticalFlow: opticalFlowBox.value,
                       frameFX: frameFXBox.value, presented: presentedBox.value,
                       frameProcessingQuality: frameProcessingQuality,
                       transitionTimeMap: transitionTimeMap, transitionSamplers: transitionSamplersBox.value,
                       at: sample.editedTime, sourceTime: sample.sourceTime, pictureOwner: sample.pictureOwner,
                       frameIndex: frameIndex, isEightBit: isEightBit, plan: plan, grade: grade, engine: engine,
                       pool: picture.pixelBufferPool, window: renderWindowBox.value)
            return min(1, max(0, sample.editedTime.seconds / end.seconds))
        } flushOne: {
            try renderWindowBox.value.appendOldest()
        }
        let audioPumps = sound.enumerated().map { index, pipe in
            ExportTrackPump(
                label: "audio.\(index)", writerQueue: audioWriterQueues[index],
                buffer: audioBuffers[index], input: pipe.input,
                state: pumpState, read: { try pipe.readNextSample() }, onReaderExit: pipe.stopReading
            ) { [weak writer] sample, _ in
                guard let writer else { throw CancellationError() }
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

        onActivity?("video encoding")
        videoPump.start()
        for pump in audioPumps { pump.start() }
        // Keep pumps alive until running has finished. Their writer callbacks hold weak references.
        defer { withExtendedLifetime((videoPump, audioPumps)) {} }
        try await pumpState.wait(timeout: stallTimeout, phase: "encoding")
        await progressTask?.value

        try Task.checkCancellation()
        onActivity?("finalising")
        await progress?(.finalizing)
        try Task.checkCancellation()
        guard staging.holdsRecordedFile(destination) else {
            throw ExportPublication.error(ESTALE, at: destination)
        }
        let finalizing = ExportPumpState(trackCount: 1, onAbort: {})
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
        try await finalizing.wait(timeout: usesExternalFinalizingWatchdog ? nil : stallTimeout, phase: "finalizing")
        if sound.contains(where: { $0.plan.verifiesAAC }) {
            _ = try staging.verifiedFile(destination)
            // The picture is input/track 1. Audio inputs are added directly after it.
            let expected = sound.enumerated().map { index, pipe in
                AudioWrittenTrack(id: CMPersistentTrackID(index + 2), format: pipe.plan.writtenFormat,
                                  ceilingDB: pipe.plan.verifiesAAC ? pipe.plan.delivery.ceilingDB : nil)
            }
            onActivity?("audio verification")
            try await AudioCodecCeiling.verify(of: destination, expected: expected, timeout: stallTimeout,
                                               keeping: staging.holdForReadback(),
                                               onProgress: { onActivity?("audio verification") })
        }
        FrameProcessingCalibrationStore.record(frameFXBox.value.observedStats)
        return (sound.count, warnings)
    }

    /// Preserve both the output frame timestamps and the exact session end in the movie.
    private static func retimedTimeScale(step: CMTime, end: CMTime) throws -> CMTimeScale {
        guard TimelineTimeMath.isTimelineTime(step), step > .zero, !step.hasBeenRounded,
              TimelineTimeMath.isTimelineTime(end), end > .zero, !end.hasBeenRounded else {
            throw LuttyError.message("Retimed export requires exact frame and duration times.")
        }
        func gcd(_ a: Int64, _ b: Int64) -> Int64 {
            var (a, b) = (a, b)
            while b != 0 { (a, b) = (b, a % b) }
            return a
        }
        let grid = Int64(step.timescale) / gcd(Int64(step.timescale), step.value)
        let duration = Int64(end.timescale) / gcd(Int64(end.timescale), end.value)
        let (scale, overflow) = (grid / gcd(grid, duration)).multipliedReportingOverflow(by: duration)
        if !overflow, let timeScale = CMTimeScale(exactly: scale) {
            return 120_000 % timeScale == 0 ? 120_000 : timeScale
        }
        // Delivery-budget FPS step-downs can produce a grid whose LCM with the retimed end overflows Int32.
        // Fall back to 120_000 when it divides the frame grid, otherwise the step's own exact timescale.
        if grid > 0, 120_000 % grid == 0 {
            return 120_000
        }
        return max(1, step.timescale)
    }

    private static func hasRetimedAudioMedia(in segments: [TimelineSegment], track: AVAssetTrack) async throws -> Bool {
        let (trackRange, edits) = try await track.load(.timeRange, .segments)
        guard trackRange.start.isNumeric, trackRange.end.isNumeric else {
            throw LuttyError.message("Audio track time range is unavailable.")
        }
        let media = edits.isEmpty ? [trackRange] : edits.filter { !$0.isEmpty }.map { $0.timeMapping.target }
        return segments.contains { segment in
            segment.kind == .clip && segment.audioMode != .mute && media.contains {
                max(segment.sourceStartTime, $0.start) < min(segment.sourceEndTime, $0.end)
            }
        }
    }

    /// Omit an interval with no source media before adding writer inputs. A track expected to contain
    /// media must still decode real frames, even if every sample in that interval is zero.
    private static func hasAudioMedia(in range: CMTimeRange, track: AVAssetTrack) async throws -> Bool {
        if let compositionTrack = track as? AVCompositionTrack {
            let segments = try await compositionTrack.load(.segments)
            return segments.contains { segment in
                let overlap = segment.timeMapping.target.intersection(range)
                return !segment.isEmpty && overlap.isValid && overlap.duration > .zero
            }
        }
        let trackRange = try await track.load(.timeRange)
        guard trackRange.start.isNumeric, trackRange.duration.isNumeric else {
            throw LuttyError.message("Audio track time range is unavailable.")
        }
        let overlap = trackRange.intersection(range)
        return overlap.isValid && overlap.duration > .zero
    }

    private static func superResolutionEngages(plan: ProductionExport.Plan) -> Bool {
        plan.frameProcessing?.enhanceResolution == true
            && (plan.width > Int(plan.crop.width.rounded()) || plan.height > Int(plan.crop.height.rounded()))
    }

    private typealias TransitionSamplers = (outgoing: TransitionBranchSampler, incoming: TransitionBranchSampler)

    /// Renders one frame and hands it to `window`, which appends it in order.
    private func append(_ pixels: CVPixelBuffer?, previousTime: CMTime?,
                        nextPixels: CVPixelBuffer?, nextTime: CMTime?,
                        blurPreviousPixels: CVPixelBuffer?, blurPreviousTime: CMTime?,
                        blendPhase: Double, slowMotionMethod: SlowMotionMethod, isDiscontinuity: Bool,
                        opticalFlow: OpticalFlowSession,
                        frameFX: VTFrameProcessorPipeline, presented: PresentedFrames,
                        frameProcessingQuality: FrameProcessingQuality,
                        transitionTimeMap: TimelineTimeMap?,
                        transitionSamplers: TransitionSamplers?,
                        at time: CMTime, sourceTime: CMTime?, pictureOwner: UUID?, frameIndex: Int,
                        isEightBit: Bool, plan: ProductionExport.Plan, grade: Grade,
                        engine: GradeEngine, pool: CVPixelBufferPool?, window: OrderedRenderWindow) throws {
        var buffer: CVPixelBuffer?
        guard let pool,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess,
              let buffer else { throw LuttyError.message("Could not allocate an export frame.") }
        plan.dynamicRange.tag(buffer)

        let hasNeighbors = nextPixels != nil || blurPreviousPixels != nil
        func present(_ pixels: CVPixelBuffer) -> CIImage {
            guard hasNeighbors else { return geometry.present(pixels, using: engine, input: grade.input) }
            return presented.image(for: pixels) { geometry.present(pixels, using: engine, input: grade.input) }
        }
        // VideoToolbox reads what this context draws straight away, so it keeps the default command queue instead of
        // the overlapped one the output frames use.
        let effectsContext = SharedCIContexts.working
        let sourceIsHDR = pixels.map { GradeEngine.receivesHDRInputTransform($0, input: grade.input) } ?? false
        var image: CIImage
        var presentedNextCI: CIImage?
        var presentedBlurPrevCI: CIImage?
        var temporalApplied = false
        let motionBlurStrength = PictureAdjustments.clamp(grade.picture.motionBlur, to: 0...1)
        let combinedOpticalFRCAndBlur = pixels != nil
            && plan.frameProcessing?.frameRateMode == .opticalFlow
            && nextPixels != nil && blendPhase > 1e-4 && blendPhase < 1.0 - 1e-4
            && previousTime != nil && nextTime != nil
            && motionBlurStrength > 0
            && slowMotionMethod == .nearest
        var motionBlurAppliedInCombinedPass = false
        if let pixels {
            // The viewer places frames through the same geometry, so both show the clean aperture at natural size.
            var currentCI = present(pixels)
            if grade.picture.temporalNoiseReduction,
               PictureAdjustments.clamp(grade.picture.noiseReduction, to: 0...1) > 0,
               !sourceIsHDR {
                let prevNeighbor: (image: CIImage, time: CMTime)?
                if let blurPreviousPixels, let blurPreviousTime, blurPreviousTime.isNumeric {
                    let prevCI = present(blurPreviousPixels)
                    presentedBlurPrevCI = prevCI
                    prevNeighbor = (image: prevCI, time: blurPreviousTime)
                } else {
                    prevNeighbor = nil
                }
                let nextNeighbor: (image: CIImage, time: CMTime)?
                if let nextPixels, let nextTime, nextTime.isNumeric {
                    let nextCI = present(nextPixels)
                    presentedNextCI = nextCI
                    nextNeighbor = (image: nextCI, time: nextTime)
                } else {
                    nextNeighbor = nil
                }
                let denoised = frameFX.denoiseIfNeeded(
                    current: currentCI,
                    currentTime: previousTime ?? sourceTime ?? time,
                    previous: prevNeighbor,
                    next: nextNeighbor,
                    picture: grade.picture,
                    isDiscontinuity: isDiscontinuity,
                    sourceIsHDR: sourceIsHDR,
                    context: effectsContext
                )
                currentCI = denoised.image
                temporalApplied = denoised.applied
            }
            if combinedOpticalFRCAndBlur, let nextPixels, let previousTime, let nextTime {
                let prevNeighbor: (image: CIImage, time: CMTime)?
                if let blurPreviousPixels, let blurPreviousTime {
                    let prevCI = presentedBlurPrevCI ?? present(blurPreviousPixels)
                    presentedBlurPrevCI = prevCI
                    prevNeighbor = (image: prevCI, time: blurPreviousTime)
                } else {
                    prevNeighbor = nil
                }
                let nextCI = presentedNextCI ?? present(nextPixels)
                presentedNextCI = nextCI
                let combined = frameFX.processFrameRateAndMotionBlur(
                    current: currentCI,
                    currentTime: previousTime,
                    previous: prevNeighbor,
                    next: (image: nextCI, time: nextTime),
                    interpolationPhase: blendPhase,
                    frameRateMode: .opticalFlow,
                    motionBlurStrength: motionBlurStrength,
                    isDiscontinuity: isDiscontinuity,
                    quality: frameProcessingQuality,
                    context: effectsContext
                )
                image = combined.image
                motionBlurAppliedInCombinedPass = true
            } else if let nextPixels, blendPhase > 1e-4, blendPhase < 1.0 - 1e-4, slowMotionMethod != .nearest {
                let prevCI = currentCI
                let nextCI = presentedNextCI ?? present(nextPixels)
                presentedNextCI = nextCI
                if (slowMotionMethod == .opticalFlow || slowMotionMethod == .automatic),
                   let previousTime, let nextTime,
                   let synthesized = opticalFlow.interpolate(
                       previous: prevCI, previousTime: previousTime,
                       next: nextCI, nextTime: nextTime,
                       phase: blendPhase, isDiscontinuity: isDiscontinuity,
                       context: effectsContext
                   ) {
                    image = synthesized
                } else {
                    image = SlowMotionSynthesizer.blendLinear(previous: prevCI, next: nextCI, phase: blendPhase)
                }
            } else if plan.frameProcessing?.frameRateMode == .opticalFlow,
                      let nextPixels, blendPhase > 1e-4, blendPhase < 1.0 - 1e-4,
                      let previousTime, let nextTime {
                let prevCI = currentCI
                let nextCI = presentedNextCI ?? present(nextPixels)
                presentedNextCI = nextCI
                if let synthesized = frameFX.interpolate(
                    previous: prevCI, previousTime: previousTime,
                    next: nextCI, nextTime: nextTime,
                    phase: blendPhase, isDiscontinuity: isDiscontinuity,
                    quality: frameProcessingQuality,
                    context: effectsContext
                ) {
                    image = synthesized
                } else {
                    image = SlowMotionSynthesizer.blendLinear(previous: prevCI, next: nextCI, phase: blendPhase)
                }
            } else {
                image = currentCI
            }
        } else {
            image = CIImage(color: .black).cropped(to: bounds)
        }
        if pixels != nil, motionBlurStrength > 0, !motionBlurAppliedInCombinedPass {
            let prevNeighbor: (image: CIImage, time: CMTime)?
            if let blurPreviousPixels, let blurPreviousTime {
                let prevCI = presentedBlurPrevCI ?? present(blurPreviousPixels)
                presentedBlurPrevCI = prevCI
                prevNeighbor = (image: prevCI, time: blurPreviousTime)
            } else {
                prevNeighbor = nil
            }
            let nextNeighbor: (image: CIImage, time: CMTime)?
            if let nextPixels, let nextTime {
                let nextCI = presentedNextCI ?? present(nextPixels)
                presentedNextCI = nextCI
                nextNeighbor = (image: nextCI, time: nextTime)
            } else {
                nextNeighbor = nil
            }
            image = frameFX.blurIfNeeded(
                current: image,
                currentTime: sourceTime ?? previousTime ?? time,
                previous: prevNeighbor,
                next: nextNeighbor,
                picture: grade.picture,
                isDiscontinuity: isDiscontinuity,
                quality: frameProcessingQuality,
                context: effectsContext
            )
        }
        let srEnhance: ((CIImage) -> CIImage)?
        if pixels != nil, Self.superResolutionEngages(plan: plan) {
            let srTime = sourceTime ?? previousTime ?? time
            srEnhance = { graded in
                frameFX.superResolve(graded, time: srTime, isDiscontinuity: isDiscontinuity, context: effectsContext) ?? graded
            }
        } else {
            srEnhance = nil
        }
        let activeTransition = pixels == nil ? nil : transitionTimeMap?.activeTransition(atEditedTime: time)
        if activeTransition == nil, let transitionSamplers {
            transitionSamplers.outgoing.stop()
            transitionSamplers.incoming.stop()
        }
        let isReplacedFrame = grade.activePictureReplacement(at: time.seconds) != nil
        let skipSpatialNR = temporalApplied && !isReplacedFrame
        let rendered: CIImage
        if let transitionTimeMap, let transitionSamplers, let active = activeTransition {
            let branches = transitionTimeMap.samples(atEditedTime: time)
            if branches.count >= 2,
               let outSample = branches.first(where: { $0.segmentID == active.resolved.outgoingSectionID }) ?? branches.first,
               let inSample = branches.first(where: { $0.segmentID == active.resolved.incomingSectionID }) ?? branches.last,
               let outPixels = transitionSamplers.outgoing.pixelBuffer(at: outSample.sourceTime),
               let inPixels = transitionSamplers.incoming.pixelBuffer(at: inSample.sourceTime) {
                let outCI = geometry.present(outPixels, using: engine, input: grade.input)
                let inCI = geometry.present(inPixels, using: engine, input: grade.input)
                rendered = ProductionExport.renderTransition(
                    outgoing: outCI,
                    incoming: inCI,
                    outgoingOwner: active.resolved.outgoingSectionID,
                    incomingOwner: active.resolved.incomingSectionID,
                    outgoingSourceTime: outSample.sourceTime,
                    incomingSourceTime: inSample.sourceTime,
                    transition: active.resolved.transition,
                    progress: active.progress,
                    plan: plan,
                    grade: grade,
                    engine: engine,
                    opaque: true,
                    time: time.seconds,
                    sourceIsHDR: sourceIsHDR,
                    clipDuration: duration.seconds,
                    enhanceGraded: srEnhance
                )
            } else {
                rendered = ProductionExport.render(image, plan: plan, grade: grade, engine: engine, opaque: true,
                                                   time: time.seconds, pictureUnavailable: false,
                                                   pictureOwner: pictureOwner,
                                                   sourceTime: sourceTime,
                                                   sourceIsHDR: sourceIsHDR,
                                                   skipSpatialNoiseReduction: skipSpatialNR,
                                                   clipDuration: duration.seconds,
                                                   enhanceGraded: srEnhance)
            }
        } else {
            rendered = ProductionExport.render(image, plan: plan, grade: grade, engine: engine, opaque: true,
                                               time: time.seconds, pictureUnavailable: pixels == nil,
                                               pictureOwner: pixels == nil ? nil : pictureOwner,
                                               sourceTime: pixels == nil ? nil : sourceTime,
                                               sourceIsHDR: sourceIsHDR,
                                               skipSpatialNoiseReduction: skipSpatialNR,
                                               clipDuration: duration.seconds,
                                               enhanceGraded: srEnhance)
        }
        try grade.pictureReplacementSession?.checkFailure()
        let quantized: CIImage
        switch plan.dynamicRange {
        case .hlg:
            // The kernel writes BT.2020 HLG signal values; rendering with the working space adds no matching.
            // Only a frame that received the HDR input shoulder has highlights to restore.
            quantized = HDRTransform.hlgSignal(rendered, sourceIsHDR: sourceIsHDR)
        case .sdr:
            quantized = isEightBit ? ExportDither.apply8Bit(rendered, in: GradeEngine.rec709, seed: frameIndex) : rendered
        }
        try window.submit(quantized, to: buffer, bounds: quantized.extent, colorSpace: GradeEngine.rec709, at: time)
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
            AVVideoColorPropertiesKey: plan.dynamicRange.videoColorProperties,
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
            var value = try? await location?.load(.stringValue)
            if value == nil { value = try? MP4Location.read(original.url) }
            if let value {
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
    let sourceTime: CMTime
}

/// Each kept range has its own decoder. Reading straight from the original track
/// avoids an AVAssetReader composition seek at the same time as the audio splice.
private final class ExportPictureReader: @unchecked Sendable {
    private struct Span {
        let decodeRange: CMTimeRange
        let start: CMTime
        let end: CMTime
        let mapping: CMTimeMapping?
    }

    private let asset: AVURLAsset
    private let track: AVAssetTrack
    private let settings: [String: Any]
    private let spans: [Span]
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
        self.spans = mappings.compactMap { mapping in
            let target = mapping.target.intersection(range)
            if !target.isValid || target.isEmpty { return nil }
            let source = CMTimeMapTimeFromRangeToRange(target.start, fromRange: mapping.target, toRange: mapping.source)
            let end = CMTimeMapTimeFromRangeToRange(target.end, fromRange: mapping.target, toRange: mapping.source)
            let decodeRange = CMTimeRange(start: source, end: end)
            return Span(decodeRange: decodeRange, start: decodeRange.start, end: decodeRange.end,
                        mapping: CMTimeMapping(source: decodeRange, target: target))
        }
    }

    init(asset: AVURLAsset, track: AVAssetTrack, settings: [String: Any], segments: [TimelineSegment],
         trackRange: CMTimeRange, preroll: CMTime, editedEnd: CMTime) throws {
        self.asset = asset
        self.track = track
        self.settings = settings
        let trackStart = max(.zero, trackRange.start)
        let trackEnd = TimelineTimeMath.add(trackRange.start, trackRange.duration)
        guard TimelineTimeMath.isTimelineTime(trackEnd), !trackEnd.hasBeenRounded else {
            throw LuttyError.message("The original video track end cannot be represented exactly.")
        }
        var sourceRanges: [Range<CMTime>] = []
        for (index, segment) in segments.enumerated() {
            // A freeze owns the first sample of its following clip, even if the
            // prototype stops before that clip starts.
            if segment.startTime >= editedEnd {
                guard index > 0, segments[index - 1].kind == .freeze,
                      segments[index - 1].startTime < editedEnd else { break }
            }
            guard segment.kind == .clip else { continue }
            let sourceEnd = if segment.startTime < editedEnd && editedEnd < segment.endTime {
                segment.sourceTime(at: editedEnd)
            } else { segment.sourceEndTime }
            guard TimelineTimeMath.isTimelineTime(segment.sourceStartTime), !segment.sourceStartTime.hasBeenRounded,
                  TimelineTimeMath.isTimelineTime(sourceEnd), !sourceEnd.hasBeenRounded else {
                throw LuttyError.message("The retimed video read boundary cannot be represented exactly.")
            }
            let start = max(trackStart, segment.sourceStartTime)
            let end = min(trackEnd, sourceEnd)
            guard start < end else { continue }
            if let previous = sourceRanges.last, previous.upperBound == start {
                sourceRanges[sourceRanges.count - 1] = previous.lowerBound..<end
            } else {
                sourceRanges.append(start..<end)
            }
        }
        spans = try sourceRanges.map { source in
            // Start before a kept cut so a boundary-trimmed leading sample is outside
            // the accepted interval. Each disjoint kept range gets its own bounded seek.
            let start = source.lowerBound
            let before = TimelineTimeMath.offset(start, from: preroll, to: .zero)
            let prerollStart = before.isNumeric && !before.hasBeenRounded ? before
                : CMTime(value: start.value - 1, timescale: start.timescale)
            let decodeStart = max(trackStart, prerollStart)
            let duration = TimelineTimeMath.offset(.zero, from: decodeStart, to: source.upperBound)
            guard duration.isNumeric, duration > .zero, !duration.hasBeenRounded else {
                throw LuttyError.message("The retimed video read range cannot be represented exactly.")
            }
            return Span(decodeRange: CMTimeRange(start: decodeStart, duration: duration),
                        start: start, end: source.upperBound, mapping: nil)
        }
    }

    func next() throws -> ExportPicture? {
        while !cancelled.withLock({ $0 }), index < spans.count {
            let span = spans[index]
            if output == nil, try !startReading(span.decodeRange) { return nil }
            if let sample = output?.copyNextSampleBuffer() {
                let sourceTime = sample.presentationTimeStamp
                guard sourceTime.isNumeric, let pixels = sample.imageBuffer else { continue }
                if let mapping = span.mapping {
                    guard mapping.source.containsTime(sourceTime) else { continue }
                    let time = CMTimeMapTimeFromRangeToRange(sourceTime, fromRange: mapping.source, toRange: mapping.target)
                    return ExportPicture(pixels: pixels, time: time, sourceTime: sourceTime)
                }
                guard sourceTime >= span.start, sourceTime < span.end else { continue }
                return ExportPicture(pixels: pixels, time: sourceTime, sourceTime: sourceTime)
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

    /// Called on the decoder queue, after its last read returns.
    func stopReading() {
        if reader?.status == .reading { reader?.cancelReading() }
        output = nil
        reader = nil
    }
}

/// A two-frame cursor holds the previous decoded picture on the target frame grid when converting fps,
/// and drops sub-half-frame sliver frames that can appear at non-frame-aligned edit boundaries.
private final class ExportFrames {
    struct Window {
        let pixels: CVPixelBuffer?
        let time: CMTime
        let sourceTime: CMTime?
        let nextPixels: CVPixelBuffer?
        let nextTime: CMTime?
        let phase: Double
        let isDiscontinuity: Bool
    }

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
    private var emittedWindow = false
    private var previousWindowWasGap = false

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

    func next() throws -> (CVPixelBuffer?, CMTime, CMTime?)? {
        if step == nil, gaps.isEmpty {
            guard let frame = try readPicture(), frame.time < end else { return nil }
            return (frame.pixels, frame.time, frame.sourceTime)
        }
        try ensureStarted()
        if let step {
            guard let advanced = try advanceStep(step) else { return nil }
            if advanced.isGap {
                return (nil, advanced.tick, nil)
            }
            guard let frame = current ?? following else { return nil }
            return (frame.pixels, advanced.tick, frame.sourceTime)
        }
        if let gap = nextGapTime, gap < end,
           following.map({ gap <= $0.time }) ?? true {
            advanceGap(from: gap)
            return (nil, gap, nil)
        }
        guard let frame = following, frame.time < end else { return nil }
        following = try readPicture()
        return (frame.pixels, frame.time, frame.sourceTime)
    }

    func nextWindow() throws -> Window? {
        guard let step else {
            guard let frame = try next() else { return nil }
            let isGapFrame = frame.0 == nil
            let isDiscontinuity = !emittedWindow || previousWindowWasGap || isGapFrame
            emittedWindow = true
            previousWindowWasGap = isGapFrame
            return Window(
                pixels: frame.0,
                time: frame.1,
                sourceTime: frame.2,
                nextPixels: nil,
                nextTime: nil,
                phase: 0,
                isDiscontinuity: isDiscontinuity
            )
        }
        try ensureStarted()
        guard let advanced = try advanceStep(step) else { return nil }
        let tick = advanced.tick
        if advanced.isGap {
            emittedWindow = true
            previousWindowWasGap = true
            return Window(
                pixels: nil,
                time: tick,
                sourceTime: nil,
                nextPixels: nil,
                nextTime: nil,
                phase: 0,
                isDiscontinuity: true
            )
        }
        guard let chosen = current ?? following else { return nil }

        let nextPixels: CVPixelBuffer?
        let nextTime: CMTime?
        let phase: Double
        var largeSpan = false

        if let current, let following,
           current.pixels !== following.pixels,
           current.time < tick, tick < following.time {
            let span = following.time - current.time
            let spanSeconds = span.seconds
            let offsetSeconds = (tick - current.time).seconds
            // A timeline cut keeps edited time contiguous while source time jumps;
            // never bracket across it (interpolation would morph between shots).
            let sourceSpanSeconds = (following.sourceTime - current.sourceTime).seconds
            let sourceContinuous = sourceSpanSeconds.isFinite && spanSeconds.isFinite && spanSeconds > 0
                && sourceSpanSeconds > 0.5 * spanSeconds && sourceSpanSeconds < 2.0 * spanSeconds
            if span > .zero, spanSeconds.isFinite, spanSeconds > 0, offsetSeconds.isFinite, sourceContinuous {
                let rawPhase = offsetSeconds / spanSeconds
                if rawPhase.isFinite {
                    nextPixels = following.pixels
                    nextTime = following.sourceTime
                    phase = min(1.0, max(0.0, rawPhase))
                    // sliverThreshold is half the nominal frameDuration, so 4x equals 2x nominal frameDuration.
                    largeSpan = span > CMTimeMultiply(sliverThreshold, multiplier: 4)
                } else {
                    nextPixels = nil
                    nextTime = nil
                    phase = 0
                }
            } else {
                nextPixels = nil
                nextTime = nil
                phase = 0
                if !sourceContinuous { largeSpan = true }
            }
        } else {
            nextPixels = nil
            nextTime = nil
            phase = 0
        }

        let isDiscontinuity = !emittedWindow || previousWindowWasGap || largeSpan
        emittedWindow = true
        previousWindowWasGap = false
        return Window(
            pixels: chosen.pixels,
            time: tick,
            sourceTime: chosen.sourceTime,
            nextPixels: nextPixels,
            nextTime: nextTime,
            phase: phase,
            isDiscontinuity: isDiscontinuity
        )
    }

    private func ensureStarted() throws {
        guard !started else { return }
        following = try readPicture()
        time = [following?.time, nextGapTime].compactMap { $0 }.min()
        started = true
    }

    private func advanceStep(_ step: CMTime) throws -> (tick: CMTime, isGap: Bool)? {
        guard let tick = time, tick < end else { return nil }
        self.time = tick + step
        while let next = following, next.time <= tick {
            if isAborted() { throw CancellationError() }
            current = next
            following = try readPicture()
        }
        if isGap(tick) {
            current = nil
            return (tick, true)
        }
        return (tick, false)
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

/// Shared AAC codec/bitrate validation, HE-AAC selection, sample-rate preservation, and passthrough eligibility.
package enum AudioExportConfig {
    package struct AACEncodeSettings: Equatable, Sendable {
        package let formatID: AudioFormatID
        package let sampleRate: Double
        package let channels: Int
        package let bitrate: Int

        package init(formatID: AudioFormatID, sampleRate: Double, channels: Int, bitrate: Int) {
            self.formatID = formatID
            self.sampleRate = sampleRate
            self.channels = channels
            self.bitrate = bitrate
        }
    }

    /// An HE-AAC sample entry can describe its half-rate LC core.
    package static func decodedFormat(of format: CMAudioFormatDescription) -> AudioStreamBasicDescription? {
        CMAudioFormatDescriptionGetRichestDecodableFormat(format)?.pointee.mASBD
            ?? CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
    }

    static func targetChannels(requestedBitrate: Int, requestedChannels: Int?, sourceChannels: Int) -> Int {
        if let requestedChannels { return max(1, requestedChannels) }
        if requestedBitrate > 160_000 { return 2 }
        if requestedBitrate < 48_000 { return 1 }
        return min(max(1, sourceChannels), 2)
    }

    private struct BitrateQueryKey: Hashable, Sendable {
        let formatID: AudioFormatID
        let sampleRate: Double
        let channels: Int
    }

    private struct BitrateCacheState: Sendable {
        static let capacity = 512
        var values: [BitrateQueryKey: [Int]] = [:]
        var order: [BitrateQueryKey] = []
        var head = 0

        subscript(key: BitrateQueryKey) -> [Int]? {
            values[key]
        }

        mutating func insert(_ value: [Int], for key: BitrateQueryKey) {
            let isNew = values[key] == nil
            values[key] = value
            guard isNew else { return }
            order.append(key)
            while values.count > Self.capacity, head < order.count {
                let oldest = order[head]
                head += 1
                values.removeValue(forKey: oldest)
            }
            if head >= 128 && head * 2 >= order.count {
                order.removeFirst(head)
                head = 0
            }
        }
    }

    private static let bitrateCache = OSAllocatedUnfairLock(initialState: BitrateCacheState())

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

        bitrateCache.withLock { $0.insert(resolved, for: key) }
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

    package static func validateAndResolveAAC(requestedBitrate: Int, requestedChannels: Int?,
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

    package static func aacOutputSettings(for aac: AACEncodeSettings) -> [String: Any] {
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

/// Headroom-normalized ITU-R BS.775 downmix matrix (for example 5.1 to stereo or mono). The export
/// renderer applies it after the limiter, and a coherent full-scale input cannot exceed full scale.
/// Channel roles come from the source layout's labels, read by `AudioChannelLayoutLabels` as the
/// loudness meter reads them; the positional fallback applies only to a missing or unreadable layout.
package enum AudioDownmixer {
    /// Row-major `targetChannels × sourceChannels` gains.
    package static func buildMatrix(sourceChannels: Int, targetChannels: Int, channelLayoutData: Data? = nil) -> [Float] {
        let labels = channelLabels(sourceChannels: sourceChannels, layoutData: channelLayoutData)
        let invSqrt2 = Float(1.0 / sqrt(2.0))
        var left = [Float](repeating: 0, count: sourceChannels)
        var right = [Float](repeating: 0, count: sourceChannels)
        for index in 0..<sourceChannels {
            switch labels[index] {
            case kAudioChannelLabel_Left, kAudioChannelLabel_LeftTotal,
                 kAudioChannelLabel_HeadphonesLeft, kAudioChannelLabel_BinauralLeft:
                left[index] = 1
            case kAudioChannelLabel_Right, kAudioChannelLabel_RightTotal,
                 kAudioChannelLabel_HeadphonesRight, kAudioChannelLabel_BinauralRight:
                right[index] = 1
            case kAudioChannelLabel_Center, kAudioChannelLabel_Mono,
                 kAudioChannelLabel_CenterSurround, kAudioChannelLabel_CenterSurroundDirect,
                 kAudioChannelLabel_VerticalHeightCenter, kAudioChannelLabel_TopCenterSurround,
                 kAudioChannelLabel_TopBackCenter, kAudioChannelLabel_CenterTopRear, kAudioChannelLabel_CenterBottom:
                left[index] = invSqrt2
                right[index] = invSqrt2
            case kAudioChannelLabel_LFEScreen, kAudioChannelLabel_LFE2, kAudioChannelLabel_LFE3:
                break
            // Side, back, wide, inner-front and height speakers keep their side at −3 dB.
            case kAudioChannelLabel_LeftSurround, kAudioChannelLabel_LeftSurroundDirect,
                 kAudioChannelLabel_RearSurroundLeft, kAudioChannelLabel_LeftSideSurround,
                 kAudioChannelLabel_LeftBackSurround, kAudioChannelLabel_LeftWide, kAudioChannelLabel_LeftCenter,
                 kAudioChannelLabel_LeftEdgeOfScreen, kAudioChannelLabel_VerticalHeightLeft,
                 kAudioChannelLabel_TopBackLeft, kAudioChannelLabel_LeftTopMiddle, kAudioChannelLabel_LeftTopRear,
                 kAudioChannelLabel_LeftTopSurround, kAudioChannelLabel_LeftBottom:
                left[index] = invSqrt2
            case kAudioChannelLabel_RightSurround, kAudioChannelLabel_RightSurroundDirect,
                 kAudioChannelLabel_RearSurroundRight, kAudioChannelLabel_RightSideSurround,
                 kAudioChannelLabel_RightBackSurround, kAudioChannelLabel_RightWide, kAudioChannelLabel_RightCenter,
                 kAudioChannelLabel_RightEdgeOfScreen, kAudioChannelLabel_VerticalHeightRight,
                 kAudioChannelLabel_TopBackRight, kAudioChannelLabel_RightTopMiddle, kAudioChannelLabel_RightTopRear,
                 kAudioChannelLabel_RightTopSurround, kAudioChannelLabel_RightBottom:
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

    /// The source's labels, or the positional order when the layout is missing, unreadable or names no
    /// speaker positions at all (for example `DiscreteInOrder`), as it was before labels were read.
    package static func channelLabels(sourceChannels: Int, layoutData: Data?) -> [AudioChannelLabel] {
        if let labels = AudioChannelLayoutLabels.labels(in: layoutData, channelCount: sourceChannels),
           !labels.allSatisfy(isPositionless) {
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

    private static func isPositionless(_ label: AudioChannelLabel) -> Bool {
        switch label {
        case kAudioChannelLabel_Unknown, kAudioChannelLabel_Unused, kAudioChannelLabel_UseCoordinates,
             kAudioChannelLabel_Discrete:
            return true
        default:
            // kAudioChannelLabel_Discrete_0 ... Discrete_65535.
            return label >> 16 == 1
        }
    }
}

/// The reader may block inside AVFoundation. A separate serial queue drains only
/// the samples already decoded, so neither track's writer waits for a reader.
package final class ExportTrackPump<Sample>: @unchecked Sendable {
    private let readerQueue: DispatchQueue
    private let writerQueue: DispatchQueue
    private let buffer: BoundedSampleQueue<Sample>
    private let input: AVAssetWriterInput
    private let state: ExportPumpState
    private let requiresSamples: Bool
    private let read: () throws -> Sample?
    private let onReaderExit: () -> Void
    private let write: (Sample, Int) throws -> Double?
    private let flushOne: () throws -> Bool
    // Accessed only on writerQueue.
    private var written = 0
    private var finished = false

    package init(label: String, writerQueue: DispatchQueue, buffer: BoundedSampleQueue<Sample>, input: AVAssetWriterInput,
                 state: ExportPumpState, requiresSamples: Bool = false,
                 read: @escaping () throws -> Sample?, onReaderExit: @escaping () -> Void = {},
                 write: @escaping (Sample, Int) throws -> Double?, flushOne: @escaping () throws -> Bool = { false }) {
        readerQueue = DispatchQueue(label: "lutty.export.\(label).reader", qos: .userInitiated)
        self.writerQueue = writerQueue
        self.buffer = buffer
        self.input = input
        self.state = state
        self.requiresSamples = requiresSamples
        self.read = read
        self.onReaderExit = onReaderExit
        self.write = write
        self.flushOne = flushOne
    }

    package func start() {
        input.requestMediaDataWhenReady(on: writerQueue) { [weak self] in self?.drain() }
        readerQueue.async { self.decode() }
    }

    private func wakeWriter() {
        writerQueue.async { [weak self] in self?.drain() }
    }

    private func decode() {
        defer { onReaderExit() }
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
                // Frames `write` started but has not appended yet. The input calls back when it is ready again.
                while true {
                    guard input.isReadyForMoreMediaData, !state.isAborted else { return }
                    guard try autoreleasepool(invoking: flushOne) else { break }
                    state.recordProgress()
                }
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
package final class BoundedSampleQueue<Sample>: @unchecked Sendable {
    private let condition = NSCondition()
    private let capacity: Int
    private var items: [Sample] = []
    private var readerFinished = false
    private var closed = false

    package init(capacity: Int) {
        self.capacity = capacity
    }

    /// Returns true when the writer needs a wakeup for the first queued sample.
    package func push(_ sample: Sample) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        while !closed && items.count == capacity { condition.wait() }
        guard !closed else { return false }
        let wasEmpty = items.isEmpty
        items.append(sample)
        return wasEmpty
    }

    package func finishReading() {
        condition.lock()
        readerFinished = true
        condition.unlock()
    }

    package func pop() -> Sample? {
        condition.lock()
        defer { condition.unlock() }
        guard !closed, !items.isEmpty else { return nil }
        let item = items.removeFirst()
        condition.signal()
        return item
    }

    package var isAtEOF: Bool {
        condition.lock()
        defer { condition.unlock() }
        return !closed && readerFinished && items.isEmpty
    }

    package func close() {
        condition.lock()
        closed = true
        items.removeAll()
        condition.broadcast()
        condition.unlock()
    }
}

package final class ExportPumpState: @unchecked Sendable {
    private struct Data {
        var remainingTracks: Int
        var failure: Error?
        var completed = false
        /// Time asleep doesn't count, or an export would fail when the Mac wakes.
        var lastActivity: SuspendingClock.Instant = .now
        var videoReadStarted: SuspendingClock.Instant?
        var latestFraction: Double = -1
        var continuation: CheckedContinuation<Void, Error>?
    }

    private let lock: OSAllocatedUnfairLock<Data>
    private let onProgress: (@Sendable () -> Void)?
    private let onAbort: @Sendable () -> Void

    package init(trackCount: Int, onProgress: (@Sendable () -> Void)? = nil, onAbort: @escaping @Sendable () -> Void) {
        self.lock = OSAllocatedUnfairLock(initialState: Data(remainingTracks: trackCount))
        self.onProgress = onProgress
        self.onAbort = onAbort
    }

    package var isAborted: Bool {
        lock.withLock { $0.failure != nil }
    }

    /// Audio can keep making progress while the video decoder is stuck. Only time
    /// the read itself, excluding backpressure while the decoded frame queue is full.
    func readVideo<T>(startingAt start: SuspendingClock.Instant = .now, _ read: () throws -> T) rethrows -> T {
        lock.withLock { $0.videoReadStarted = start }
        defer { lock.withLock { $0.videoReadStarted = nil } }
        return try read()
    }

    package func recordProgress(fraction: Double? = nil) {
        lock.withLock { data in
            data.lastActivity = .now
            if let fraction {
                data.latestFraction = max(data.latestFraction, fraction)
            }
        }
        onProgress?()
    }

    package func snapshot() -> (lastActivity: SuspendingClock.Instant, latestFraction: Double, isDone: Bool) {
        lock.withLock { ($0.lastActivity, $0.latestFraction, $0.completed) }
    }

    package func trackDidFinish() {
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
        onProgress?()
        cont?.resume()
    }

    @discardableResult
    package func fail(_ error: Error, ifIdleFor timeout: Duration? = nil) -> Bool {
        let (shouldAbort, cont): (Bool, CheckedContinuation<Void, Error>?) = lock.withLock { data in
            guard !data.completed else { return (false, nil) }
            if let timeout {
                let since = min(data.lastActivity, data.videoReadStarted ?? data.lastActivity)
                guard SuspendingClock.now - since >= timeout else { return (false, nil) }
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

    package func wait(timeout: Duration?, phase: String) async throws {
        let monitor = timeout.map { limit in
            Task.detached {
                while !Task.isCancelled {
                    if self.failIfStalled(timeout: limit, phase: phase) { return }
                    try? await Task.sleep(for: min(.milliseconds(50), limit))
                }
            }
        }
        defer { monitor?.cancel() }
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
