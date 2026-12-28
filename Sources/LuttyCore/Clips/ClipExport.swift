@preconcurrency import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Darwin
import Foundation
import LuttyFoundation

public struct PlannedClip: Codable, Equatable, Identifiable, Sendable {
    /// The clip's ID.
    public var id: UUID
    /// 1-based position among included clips.
    public var index: Int
    public var title: String
    public var shape: ClipShape
    public var start: Double
    public var end: Double
    /// Exported duration in seconds, after the film's own cuts and speed changes.
    public var duration: Double
    public var file: URL
    /// Planned `.srt` caption sidecar beside `file`, when captions are enabled and this clip has spoken cues.
    public var captionsFile: URL?
    /// Note when captions are enabled but no `.srt` will be written for this clip (e.g. no spoken words).
    public var captionsNote: String?
    /// True when this file opens with its title on a card.
    public var titleCard: Bool
    /// Why there is no card, when the sequence asks for one.
    public var titleCardNote: String?
    /// Non-blocking note about this output (e.g. when Original is letterboxed inside a fixed-shape preset).
    public var note: String?
    /// Why it can't be exported, such as being cut out of the edited film or a preset that cannot make this shape.
    public var problem: String?

    /// Unique key across multiple shapes of the same clip.
    public var planKey: String { "\(id.uuidString)-\(shape.rawValue)" }

    private enum CodingKeys: String, CodingKey {
        case id, index, title, shape, start, end, duration, file, captionsFile, captionsNote, titleCard, titleCardNote, note, problem
    }

    public init(
        id: UUID,
        index: Int,
        title: String,
        shape: ClipShape = .original,
        start: Double,
        end: Double,
        duration: Double,
        file: URL,
        captionsFile: URL? = nil,
        captionsNote: String? = nil,
        titleCard: Bool = false,
        titleCardNote: String? = nil,
        note: String? = nil,
        problem: String? = nil
    ) {
        self.id = id
        self.index = index
        self.title = title
        self.shape = shape
        self.start = start
        self.end = end
        self.duration = duration
        self.file = file
        self.captionsFile = captionsFile
        self.captionsNote = captionsNote
        self.titleCard = titleCard
        self.titleCardNote = titleCardNote
        self.note = note
        self.problem = problem
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        index = try container.decode(Int.self, forKey: .index)
        title = try container.decode(String.self, forKey: .title)
        shape = try container.decodeIfPresent(ClipShape.self, forKey: .shape) ?? .original
        start = try container.decode(Double.self, forKey: .start)
        end = try container.decode(Double.self, forKey: .end)
        duration = try container.decode(Double.self, forKey: .duration)
        file = try container.decode(URL.self, forKey: .file)
        captionsFile = try container.decodeIfPresent(URL.self, forKey: .captionsFile)
        captionsNote = try container.decodeIfPresent(String.self, forKey: .captionsNote)
        titleCard = try container.decodeIfPresent(Bool.self, forKey: .titleCard) ?? false
        titleCardNote = try container.decodeIfPresent(String.self, forKey: .titleCardNote)
        note = try container.decodeIfPresent(String.self, forKey: .note)
        problem = try container.decodeIfPresent(String.self, forKey: .problem)
    }
}

/// One clip's opening frame with its title card, as it will export in one shape.
public struct ClipCardPreview: Identifiable, Sendable {
    public let shape: ClipShape
    public let image: CGImage

    public var id: ClipShape { shape }
}

public struct ClipExportOptions: Sendable {
    /// An `ExportPresetCatalog` video preset identifier.
    public var preset: String
    public var settings: [String: String]

    public init(preset: String, settings: [String: String] = [:]) {
        self.preset = preset
        self.settings = settings
    }
}

public struct ClipExportResult: Codable, Equatable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public var id: UUID
        public var title: String
        public var shape: ClipShape
        public var reason: String

        private enum CodingKeys: String, CodingKey {
            case id, title, shape, reason
        }

        public init(id: UUID, title: String, shape: ClipShape = .original, reason: String) {
            self.id = id
            self.title = title
            self.shape = shape
            self.reason = reason
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(UUID.self, forKey: .id)
            title = try container.decode(String.self, forKey: .title)
            shape = try container.decodeIfPresent(ClipShape.self, forKey: .shape) ?? .original
            reason = try container.decode(String.self, forKey: .reason)
        }
    }

    public var saved: [PlannedClip]
    public var failed: [Failure]

    public init(saved: [PlannedClip] = [], failed: [Failure] = []) {
        self.saved = saved
        self.failed = failed
    }
}

public enum ClipExport {
    private enum ShapeRoute: Sendable {
        case supported(aspect: String, settings: [String: String], cropToShape: Bool, note: String?)
        case incompatible(reason: String)
    }

    private struct PreparedBatch: Sendable {
        var items: [PreparedClip]
        var sourceBounds: CGRect?
        var sourceFPS: Double?
    }

    private struct PreparedClip: Sendable {
        var planned: PlannedClip
        var grade: Grade?
        var aspect: String
        var settings: [String: String]
        var srtText: String?
    }

    /// Collision-safe allocator that can reserve a video file alone or a `(video, srt)` pair sharing one stem.
    private struct OutputNameAllocator {
        private var reserved: Set<String> = []
        private var nextSuffix: [String: Int] = [:]
        private var directories: [String: (path: String, caseSensitive: Bool)] = [:]

        mutating func allocate(in folder: URL, stem: String, videoExt: String, withSRT: Bool) -> (video: URL, srt: URL?) {
            let baseVideo = folder.appending(path: "\(stem).\(videoExt)")
            let baseKey = key(for: baseVideo)
            var suffix = nextSuffix[baseKey] ?? 0
            while true {
                let candidateStem = suffix == 0 ? stem : "\(stem)-\(suffix)"
                let videoURL = folder.appending(path: "\(candidateStem).\(videoExt)")
                let videoKey = suffix == 0 ? baseKey : key(for: videoURL)
                let srtURL = withSRT ? folder.appending(path: "\(candidateStem).srt") : nil
                let srtKey = srtURL.map { key(for: $0) }
                suffix += 1

                var videoStat = stat()
                guard !reserved.contains(videoKey), lstat(videoURL.path, &videoStat) != 0 else { continue }
                if let srtURL, let srtKey {
                    var srtStat = stat()
                    guard !reserved.contains(srtKey), lstat(srtURL.path, &srtStat) != 0 else { continue }
                    reserved.insert(srtKey)
                }
                reserved.insert(videoKey)
                nextSuffix[baseKey] = suffix
                return (videoURL, srtURL)
            }
        }

        private mutating func key(for url: URL) -> String {
            let parent = url.deletingLastPathComponent()
            let directory: (path: String, caseSensitive: Bool)
            if let cached = directories[parent.path] {
                directory = cached
            } else {
                var ancestor = parent.standardizedFileURL
                var missingComponents: [String] = []
                while !FileManager.default.fileExists(atPath: ancestor.path), ancestor.path != "/" {
                    missingComponents.append(ancestor.lastPathComponent)
                    ancestor.deleteLastPathComponent()
                }
                let values = try? ancestor.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                var resolved = ancestor.resolvingSymlinksInPath()
                for component in missingComponents.reversed() {
                    resolved.appendPathComponent(component, isDirectory: true)
                }
                directory = (resolved.path, values?.volumeSupportsCaseSensitiveNames ?? false)
                directories[parent.path] = directory
            }
            let path = directory.path + "/" + url.lastPathComponent
            return directory.caseSensitive
                ? path
                : path.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        }
    }

    private static let videoExtensions: Set<String> = ["mp4", "mov", "mkv"]

    public static func plan(_ sequence: ClipSequence, grade: Grade, to folder: URL,
                            options: ClipExportOptions) async throws -> [PlannedClip] {
        try await prepare(sequence, grade: grade, to: folder, options: options).items.map(\.planned)
    }

    /// One file that fails doesn't stop the rest. Cancelling keeps finished files and leaves no partial file.
    public static func run(_ sequence: ClipSequence, grade: Grade, to folder: URL, options: ClipExportOptions,
                           progress: (@Sendable (_ done: Int, _ total: Int, _ fraction: Double) async -> Void)? = nil,
                           onSaved: (@Sendable ([URL]) async -> Void)? = nil) async throws -> ClipExportResult {
        // Report verified videos once per batch, including those finished before cancellation.
        var outputs: [URL] = []
        let result: ClipExportResult
        do {
            result = try await exportBatch(sequence, grade: grade, to: folder, options: options,
                                           progress: progress, outputs: &outputs)
        } catch {
            if !outputs.isEmpty { await onSaved?(outputs) }
            throw error
        }
        if !outputs.isEmpty { await onSaved?(outputs) }
        return result
    }

    private static func exportBatch(_ sequence: ClipSequence, grade: Grade, to folder: URL, options: ClipExportOptions,
                                    progress: (@Sendable (Int, Int, Double) async -> Void)?,
                                    outputs: inout [URL]) async throws -> ClipExportResult {
        try Task.checkCancellation()
        let batch = try await prepare(sequence, grade: grade, to: folder, options: options)
        let prepared = batch.items
        let total = prepared.count
        guard total > 0 else { return ClipExportResult() }

        let targetFolder = folder.standardizedFileURL
        let readyItems = prepared.filter { $0.planned.problem == nil && $0.grade != nil }
        if !readyItems.isEmpty {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: targetFolder.path, isDirectory: &isDir) {
                guard isDir.boolValue else {
                    throw LuttyError.message("The destination \(targetFolder.lastPathComponent) is not a folder.")
                }
            } else {
                try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            }
        }

        let film = URL(fileURLWithPath: sequence.path)
        let reference = try await computeFullFilmReference(
            film: film,
            fullGrade: grade,
            options: options,
            readyItems: readyItems,
            sourceBounds: batch.sourceBounds,
            sourceFPS: batch.sourceFPS,
            total: total,
            progress: progress
        )

        var saved: [PlannedClip] = []
        var failed: [ClipExportResult.Failure] = []
        var done = 0

        for item in prepared {
            try Task.checkCancellation()
            if let problem = item.planned.problem {
                failed.append(ClipExportResult.Failure(
                    id: item.planned.id, title: item.planned.title, shape: item.planned.shape, reason: problem
                ))
                done += 1
                await progress?(done, total, Double(done) / Double(total))
                continue
            }
            guard var clipGrade = item.grade else {
                failed.append(ClipExportResult.Failure(
                    id: item.planned.id, title: item.planned.title, shape: item.planned.shape,
                    reason: "This clip could not be prepared for export."
                ))
                done += 1
                await progress?(done, total, Double(done) / Double(total))
                continue
            }
            var itemReference: ProductionExport.ClipExportReference?
            if let shapeSolution = reference.stabilisationByShape[item.planned.shape] {
                clipGrade.stabilisationSolution = shapeSolution
                itemReference = ProductionExport.ClipExportReference(
                    audio: reference.audio,
                    preserveStabilisationSolution: true
                )
            } else if !reference.audio.isEmpty {
                itemReference = ProductionExport.ClipExportReference(
                    audio: reference.audio,
                    preserveStabilisationSolution: false
                )
            }

            let finishedBefore = done
            let forwardProgress: (@Sendable (ProductionExport.Progress) async -> Void)? = progress.map { sink in
                { @Sendable stage in
                    let clipFraction = Self.stageFraction(stage)
                    let overall = (Double(finishedBefore) + clipFraction) / Double(total)
                    await sink(finishedBefore, total, min(1, max(0, overall)))
                }
            }
            do {
                _ = try await ProductionExport.runVerified(
                    source: film,
                    grade: clipGrade,
                    destination: item.planned.file,
                    preset: options.preset,
                    aspect: item.aspect,
                    includeLocation: false,
                    settings: item.settings,
                    clipReference: itemReference,
                    progress: forwardProgress
                )
                outputs.append(item.planned.file)
                var completed = item.planned
                if let captionsURL = item.planned.captionsFile, let srtText = item.srtText {
                    do {
                        try ClipCaptions.writeSRT(srtText, to: captionsURL)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                        completed.captionsFile = nil
                        failed.append(ClipExportResult.Failure(
                            id: item.planned.id,
                            title: item.planned.title,
                            shape: item.planned.shape,
                            reason: "Video saved, but captions could not be written: \(plainCaptionError(error))"
                        ))
                    }
                }
                saved.append(completed)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                failed.append(ClipExportResult.Failure(
                    id: item.planned.id, title: item.planned.title, shape: item.planned.shape,
                    reason: error.localizedDescription
                ))
            }
            done += 1
            await progress?(done, total, Double(done) / Double(total))
        }

        return ClipExportResult(saved: saved, failed: failed)
    }

    // MARK: - Full-Film Reference (Loudness & Stabilisation)

    private struct FullFilmReference: Sendable {
        var audio: [ProductionExport.ClipExportReference.AudioKey: ProductionExport.ClipExportReference.AudioValues] = [:]
        var stabilisationByShape: [ClipShape: StabilisationSolution] = [:]
    }

    private struct ClipAudioSpec: Hashable, Sendable {
        var audioMode: DeliveryBudget.Audio
        var audioBitrate: Int?
        var container: String
    }

    private static func computeFullFilmReference(
        film: URL,
        fullGrade: Grade,
        options: ClipExportOptions,
        readyItems: [PreparedClip],
        sourceBounds: CGRect?,
        sourceFPS: Double?,
        total: Int,
        progress: (@Sendable (_ done: Int, _ total: Int, _ fraction: Double) async -> Void)?
    ) async throws -> FullFilmReference {
        guard let firstReady = readyItems.first else { return FullFilmReference() }
        var reference = FullFilmReference()
        let needsAudioReference = options.preset != "prototype"
        let resolvedFullGrade = ProductionExport.resolvingLoudness(fullGrade, preset: options.preset)
        let wantsLoudnessReference = needsAudioReference
            && resolvedFullGrade.audio.normalizeLoudness
            && !resolvedFullGrade.audio.removed
            && !resolvedFullGrade.audio.silencesTrack
        let wantsStabilisationReference = fullGrade.stabilisation.enabled
        let audioProgressCap = wantsStabilisationReference ? 0.08 : 0.15
        let stabilisationProgressBase = wantsLoudnessReference ? 0.08 : 0.0
        let stabilisationProgressSpan = wantsLoudnessReference ? 0.07 : 0.15

        // 1. Work out each clip's own audio format from its own duration, then measure loudness (and
        //    run AAC ceiling calibration on presets that verify AAC) once on the full film per distinct format.
        if wantsLoudnessReference {
            try Task.checkCancellation()
            await progress?(0, total, 0)
            let fullRetimed = resolvedFullGrade.timeline.hasRetimeEdits
            let fullVideo = try await ExportVideoSource(film, timeline: resolvedFullGrade.timeline, useNativeRetiming: fullRetimed)
            if !fullVideo.audio.isEmpty {
                let sourceIsHDR = ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: fullVideo.transfer.isHDR,
                    input: resolvedFullGrade.input
                )
                var seenSpecs: Set<ClipAudioSpec> = []
                var audioSpecs: [ClipAudioSpec] = []
                for item in readyItems {
                    try Task.checkCancellation()
                    guard let clipGrade = item.grade else { continue }
                    let resolvedClipGrade = ProductionExport.resolvingLoudness(clipGrade, preset: options.preset)
                    guard let config = try? ProductionExport.Configuration(
                        source: film, preset: options.preset, settings: item.settings
                    ),
                          let ext = try? config.checkDestination(item.planned.file),
                          let clipPlan = try? config.resolve(
                              bounds: fullVideo.bounds,
                              grade: resolvedClipGrade,
                              aspect: item.aspect,
                              ext: ext,
                              duration: max(0.01, item.planned.duration),
                              fps: fullVideo.fps,
                              audioTrackCount: fullVideo.audio.count,
                              planningBytes: config.delivery.targetBytes,
                              sourceWarnings: fullVideo.warnings,
                              frameDuration: fullVideo.frameDuration,
                              contentComplexity: nil,
                              sourceIsHDR: sourceIsHDR
                          ),
                          clipPlan.audioMode != .none else { continue }
                    let spec = ClipAudioSpec(
                        audioMode: clipPlan.audioMode,
                        audioBitrate: clipPlan.audioBitrate,
                        container: clipPlan.container == "mov" ? "mov" : "mp4"
                    )
                    if seenSpecs.insert(spec).inserted {
                        audioSpecs.append(spec)
                    }
                }

                if !audioSpecs.isEmpty {
                    let allAudioTracks = try await fullVideo.asset.loadTracks(withMediaType: .audio)
                    let ordinalByID = Dictionary(
                        uniqueKeysWithValues: allAudioTracks.enumerated().map { ($0.element.trackID, $0.offset) }
                    )
                    let transitions = fullVideo.resolvedTransitions(for: resolvedFullGrade.timeline)
                    let timelineChangesAudio = fullRetimed || fullVideo.timelineChangesPlayback || fullVideo.shotLevels.isActive
                    var calibration = AudioCalibrationCache()
                    var audioStaging: ExportStaging?
                    defer { audioStaging?.finish() }
                    let totalAudioSteps = max(1, audioSpecs.count * fullVideo.audio.count)
                    var completedAudioSteps = 0

                    for spec in audioSpecs {
                        try Task.checkCancellation()
                        var trackPlans: [CMPersistentTrackID: AudioTrackPlan] = [:]
                        for track in fullVideo.audio {
                            try Task.checkCancellation()
                            trackPlans[track.trackID] = try await AudioTrackPlan.resolve(
                                track: track,
                                bitrate: spec.audioBitrate,
                                requestedChannels: spec.audioMode.channelCount,
                                container: spec.container,
                                edits: resolvedFullGrade.audio,
                                timelineChangesPlayback: timelineChangesAudio,
                                truncated: false
                            )
                        }

                        if fullRetimed {
                            for audioTrack in fullVideo.audio {
                                try Task.checkCancellation()
                                guard let trackPlan = trackPlans[audioTrack.trackID],
                                      let delivery = trackPlan.processedDelivery,
                                      let ordinal = ordinalByID[audioTrack.trackID] else { continue }
                                let key = ProductionExport.ClipExportReference.AudioKey(
                                    ordinal: ordinal, deliveryKey: delivery.key, aacBitrate: delivery.aac?.bitrate
                                )
                                if reference.audio[key] == nil {
                                    let trackRange = try await audioTrack.load(.timeRange)
                                    let input = try RetimedAudioExportInput(
                                        asset: fullVideo.original,
                                        track: audioTrack,
                                        segments: fullVideo.ownerSegments,
                                        trackRange: trackRange,
                                        sampleRate: delivery.sampleRate,
                                        transitions: transitions
                                    )
                                    if input.plan.runs.contains(where: { $0.sourceFrames != nil }) {
                                        let (edits, tapes) = (resolvedFullGrade.audio, calibration.tapes)
                                        var gain = try await AudioReadback.run(
                                            timeout: .seconds(45), phase: "measuring loudness"
                                        ) { state in
                                            try await AudioEditing.gain(
                                                for: input, edits: edits, delivery: delivery, tapes: tapes,
                                                recordProgress: { state.recordProgress() }
                                            )
                                        }
                                        var calibratedCeiling: Double?
                                        if trackPlan.verifiesAAC {
                                            try Task.checkCancellation()
                                            let staging: ExportStaging
                                            if let existing = audioStaging {
                                                staging = existing
                                            } else {
                                                let created = try ExportStaging(
                                                    beside: firstReady.planned.file,
                                                    prefix: ".lutty-audio-ref-"
                                                )
                                                audioStaging = created
                                                staging = created
                                            }
                                            let calibrated = try await AudioCodecCeiling.calibrate(
                                                trackPlan, retimed: input, edits: resolvedFullGrade.audio,
                                                gain: gain, timeRange: nil, in: staging,
                                                stallTimeout: .seconds(45), tapes: calibration.tapes,
                                                preserveLoudnessGain: false
                                            )
                                            gain = calibrated.gain
                                            calibratedCeiling = calibrated.plan.delivery.limiterCeilingDB
                                        }
                                        reference.audio[key] = ProductionExport.ClipExportReference.AudioValues(
                                            gain: gain, calibratedLimiterCeilingDB: calibratedCeiling
                                        )
                                    }
                                }
                                completedAudioSteps += 1
                                let fraction = audioProgressCap * Double(completedAudioSteps) / Double(totalAudioSteps)
                                await progress?(0, total, min(audioProgressCap, fraction / Double(max(1, total))))
                            }
                        } else {
                            let deliveries = trackPlans.compactMapValues(\.processedDelivery)
                            if !deliveries.isEmpty {
                                for track in fullVideo.audio {
                                    try Task.checkCancellation()
                                    _ = try await calibration.boundaries(
                                        for: track, transitions: transitions, levels: fullVideo.shotLevels
                                    )
                                }
                                let media = UncheckedBox((asset: fullVideo.asset, tracks: fullVideo.audio))
                                let (edits, levels) = (resolvedFullGrade.audio, fullVideo.shotLevels)
                                let (plans, tapes) = (calibration.boundaryPlans, calibration.tapes)
                                let measured = try await AudioReadback.run(
                                    timeout: .seconds(45), phase: "measuring loudness"
                                ) { state in
                                    try await AudioEditing.measureLoudness(
                                        for: media.value.asset, edits: edits, deliveries: deliveries,
                                        boundaryPlans: plans, transitions: transitions, levels: levels,
                                        tracks: media.value.tracks, tapes: tapes,
                                        recordProgress: { state.recordProgress() }
                                    )
                                }
                                if let analysis = measured {
                                    for audioTrack in fullVideo.audio {
                                        try Task.checkCancellation()
                                        guard let trackPlan = trackPlans[audioTrack.trackID],
                                              let delivery = trackPlan.processedDelivery,
                                              let ordinal = ordinalByID[audioTrack.trackID] else { continue }
                                        let key = ProductionExport.ClipExportReference.AudioKey(
                                            ordinal: ordinal, deliveryKey: delivery.key, aacBitrate: delivery.aac?.bitrate
                                        )
                                        if reference.audio[key] == nil,
                                           var gain = analysis.gain(
                                               for: audioTrack.trackID,
                                               edits: resolvedFullGrade.audio,
                                               delivery: delivery
                                           ) {
                                            var calibratedCeiling: Double?
                                            if trackPlan.verifiesAAC {
                                                try Task.checkCancellation()
                                                let staging: ExportStaging
                                                if let existing = audioStaging {
                                                    staging = existing
                                                } else {
                                                    let created = try ExportStaging(
                                                        beside: firstReady.planned.file,
                                                        prefix: ".lutty-audio-ref-"
                                                    )
                                                    audioStaging = created
                                                    staging = created
                                                }
                                                let boundaries = calibration.boundaryPlans[audioTrack.trackID] ?? .empty
                                                let calibrated = try await AudioCodecCeiling.calibrate(
                                                    trackPlan, track: audioTrack, asset: fullVideo.asset,
                                                    edits: resolvedFullGrade.audio, gain: gain, timeRange: nil,
                                                    boundaries: boundaries, in: staging,
                                                    stallTimeout: .seconds(45), tapes: calibration.tapes,
                                                    preserveLoudnessGain: false
                                                )
                                                gain = calibrated.gain
                                                calibratedCeiling = calibrated.plan.delivery.limiterCeilingDB
                                            }
                                            reference.audio[key] = ProductionExport.ClipExportReference.AudioValues(
                                                gain: gain, calibratedLimiterCeilingDB: calibratedCeiling
                                            )
                                        }
                                        completedAudioSteps += 1
                                        let fraction = audioProgressCap * Double(completedAudioSteps) / Double(totalAudioSteps)
                                        await progress?(0, total, min(audioProgressCap, fraction / Double(max(1, total))))
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2. Analyse stabilisation once on the full film and solve once per distinct exported shape.
        if wantsStabilisationReference {
            try Task.checkCancellation()
            let analyzer = StabilisationAnalyzer.override ?? .shared
            let totalDouble = Double(max(1, total))
            await progress?(0, total, stabilisationProgressBase / totalDouble)
            let analysis = try await analyzer.analyze(
                source: film,
                includeRollingShutter: fullGrade.stabilisation.rollingShutter != .off,
                progress: { fraction in
                    let clamped = min(1, max(0, fraction))
                    let slice = (stabilisationProgressBase + clamped * stabilisationProgressSpan) / totalDouble
                    await progress?(0, total, min(0.15, slice))
                }
            )
            try Task.checkCancellation()
            let fullTimeMap: TimelineTimeMap? = fullGrade.timeline.hasEdits
                ? fullGrade.timeline.timeMap(sourceDuration: analysis.track.sourceDuration.cmTime)
                : nil
            let extent = sourceBounds ?? CGRect(origin: .zero, size: analysis.track.sourceDimensions)

            var seenShapes: Set<ClipShape> = []
            for item in readyItems where seenShapes.insert(item.planned.shape).inserted {
                try Task.checkCancellation()
                guard let repGrade = item.grade else { continue }
                reference.stabilisationByShape[item.planned.shape] = try stabilisation(
                    film: film, fullGrade: fullGrade, shapeGrade: repGrade, item: item, options: options,
                    track: analysis.track, timeMap: fullTimeMap, extent: extent, sourceFPS: sourceFPS
                )
            }
        }

        return reference
    }

    /// Solves stabilisation over the whole film, framed as one shape's clips are.
    private static func stabilisation(
        film: URL, fullGrade: Grade, shapeGrade: Grade, item: PreparedClip, options: ClipExportOptions,
        track: StabilisationMotionTrack, timeMap: TimelineTimeMap?, extent: CGRect, sourceFPS: Double?
    ) throws -> StabilisationSolution {
        var solveGrade = fullGrade
        solveGrade.crop = shapeGrade.crop
        solveGrade.customCropRatio = shapeGrade.customCropRatio
        solveGrade.cropRectangle = shapeGrade.cropRectangle
        let shapePlan = try resolvedPlan(
            film: film, grade: solveGrade, aspect: item.aspect, settings: item.settings, options: options,
            file: item.planned.file, bounds: extent, duration: track.sourceDuration.seconds, fps: sourceFPS
        )
        solveGrade.crop = .original
        solveGrade.cropRectangle = shapePlan.normalizedCrop
        return StabilisationSolver.solve(
            track: track,
            settings: solveGrade.stabilisation,
            grade: solveGrade,
            timeMap: timeMap,
            sourceExtent: extent
        )
    }

    // MARK: - Title Card Preview

    /// One clip's opening as it will export, with its title card, in each shape that can be exported. Empty when the
    /// clip gets no card. Stabilisation shows only once the film has been analysed for it.
    public static func cardPreviews(_ sequence: ClipSequence, clip: UUID, grade: Grade, options: ClipExportOptions,
                                    longEdge: Int = 480) async throws -> [ClipCardPreview] {
        guard sequence.titleCard else { return [] }
        var sequence = sequence
        sequence.captions = false
        let batch = try await prepare(
            sequence, grade: grade, to: FileManager.default.temporaryDirectory, options: options, only: clip
        )
        let film = URL(fileURLWithPath: sequence.path)
        let items = batch.items.filter { $0.planned.titleCard && $0.planned.problem == nil }
        guard !items.isEmpty, let bounds = batch.sourceBounds else { return [] }

        var track: StabilisationMotionTrack?
        var timeMap: TimelineTimeMap?
        if grade.stabilisation.enabled {
            let analyzer = StabilisationAnalyzer.override ?? .shared
            track = await analyzer.cachedTrack(
                for: film, includeRollingShutter: grade.stabilisation.rollingShutter != .off
            )
            if let track, grade.timeline.hasEdits {
                timeMap = grade.timeline.timeMap(sourceDuration: track.sourceDuration.cmTime)
            }
        }

        let engine = GradeEngine()
        var previews: [ClipCardPreview] = []
        for item in items {
            try Task.checkCancellation()
            guard var clipGrade = item.grade else { continue }
            if let track {
                clipGrade.stabilisationSolution = try stabilisation(
                    film: film, fullGrade: grade, shapeGrade: clipGrade, item: item, options: options,
                    track: track, timeMap: timeMap, extent: bounds, sourceFPS: batch.sourceFPS
                )
            } else {
                clipGrade.stabilisation.enabled = false
            }
            let duration = item.planned.duration
            let frame = try await engine.editedVideoFrameWithHDR(
                from: film, at: ClipTitleCard.length(inClipOf: duration) / 2, with: clipGrade
            )
            let replacementSession = try await PictureReplacementRenderer.openForExport(of: clipGrade, clipURL: film)
            defer { replacementSession?.close() }
            var decision: Grade
            if frame.isGap {
                decision = MultiPreviewCell.gapGrade(clipGrade)
            } else {
                decision = try await engine.preparedGrade(for: film, with: clipGrade)
                decision.pictureReplacementSession = replacementSession
            }
            let sourceIsHDR = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: frame.hasHDRTransfer, input: decision.input)
            let plan = try resolvedPlan(
                film: film, grade: clipGrade, aspect: item.aspect, settings: item.settings, options: options,
                file: item.planned.file, bounds: bounds, duration: duration, fps: batch.sourceFPS, sourceIsHDR: sourceIsHDR
            )
            let scale = min(1, Double(longEdge) / Double(max(plan.width, plan.height)))
            let size = CGSize(width: max(1, (Double(plan.width) * scale).rounded()),
                              height: max(1, (Double(plan.height) * scale).rounded()))
            let rendered = ProductionExport.render(
                frame.image,
                plan: plan,
                grade: decision,
                engine: engine,
                opaque: true,
                time: frame.time,
                pictureUnavailable: frame.isGap,
                size: size,
                pictureOwner: frame.isGap ? nil : frame.pictureOwner,
                sourceTime: frame.isGap ? .invalid : frame.sourceTime,
                sourceIsHDR: sourceIsHDR,
                clipDuration: duration
            )
            try replacementSession?.checkFailure()
            let mapped = StillGamutMapping.apply(plan.viewingTransform.apply(to: rendered), to: .sRGB)
            guard let picture = engine.context.createCGImage(
                ExportDither.apply8Bit(mapped, in: StillColorSpace.sRGB.cgColorSpace, seed: 0),
                from: CGRect(origin: .zero, size: size),
                format: .RGBA8,
                colorSpace: StillColorSpace.sRGB.cgColorSpace
            ) else {
                throw LuttyError.message("Could not show the title card.")
            }
            previews.append(ClipCardPreview(shape: item.planned.shape, image: picture))
        }
        return previews
    }

    // MARK: - Planning & Grade Isolation

    /// `only` prepares one clip, included or not, to preview it.
    private static func prepare(_ sequence: ClipSequence, grade: Grade, to folder: URL,
                                options: ClipExportOptions, only: UUID? = nil) async throws -> PreparedBatch {
        try Task.checkCancellation()
        let film = URL(fileURLWithPath: sequence.path)
        guard film.isFileURL, FileManager.default.fileExists(atPath: film.path) else {
            throw LuttyError.message("The original file is missing.")
        }
        guard GradeEngine.isVideo(film) else {
            throw LuttyError.message("Clip sequences work on video files.")
        }

        let ext = try videoExtension(for: film, options: options)
        let asset = try await MediaFormats.prepareVideoAsset(film, preciseTiming: grade.timeline.hasRetimeEdits)
        let sourceDuration = try await asset.load(.duration)
        guard sourceDuration.isNumeric, sourceDuration > .zero else {
            throw LuttyError.message("Video duration is unavailable for \(film.lastPathComponent).")
        }
        let videoTrack = try await asset.loadTracks(withMediaType: .video).first
        let sourceBounds: CGRect?
        let sourceFPS: Double?
        let videoScale: CMTimeScale
        let nominalFrameRate: Float
        let videoTrackEdits: [CMTimeMapping]
        if let videoTrack {
            let (naturalSize, preferredTransform, scale, nominalRate, trackSegments) = try await videoTrack.load(
                .naturalSize, .preferredTransform, .naturalTimeScale, .nominalFrameRate, .segments
            )
            let bounds = VideoFrameGeometry(naturalSize: naturalSize, orientation: preferredTransform).bounds
            sourceBounds = (bounds.width > 0 && bounds.height > 0) ? bounds : nil
            sourceFPS = (nominalRate.isFinite && nominalRate > 0) ? Double(nominalRate) : nil
            videoScale = scale
            nominalFrameRate = nominalRate
            videoTrackEdits = trackSegments.filter { !$0.isEmpty }.map(\.timeMapping)
        } else {
            sourceBounds = nil
            sourceFPS = nil
            videoScale = TimelineEdits.timeScale
            nominalFrameRate = 30
            videoTrackEdits = []
        }

        let sourceCues: [FrameCue]?
        let captionLoadNote: String?
        if sequence.captions {
            do {
                sourceCues = try await ClipCaptions.loadCues(for: film, track: sequence.captionTrack).cues
                captionLoadNote = nil
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if Task.isCancelled { throw CancellationError() }
                sourceCues = nil
                captionLoadNote = "No captions will be written: \(plainCaptionError(error))"
            }
        } else {
            sourceCues = nil
            captionLoadNote = nil
        }

        let sourceCropAspect: Double? = sourceBounds.flatMap { bounds in
            let crop = grade.cropBounds(in: bounds)
            return (crop.width > 0 && crop.height > 0) ? Double(crop.width / crop.height) : nil
        }
        let shapes = ClipShape.normalized(sequence.shapes)
        let shapeRoutes = Dictionary(uniqueKeysWithValues: shapes.map {
            ($0, resolveShapeRoute($0, options: options, sourceCropAspect: sourceCropAspect))
        })
        let oldTimeline = grade.timeline
        let oldSegments = oldTimeline.segments(sourceDuration: sourceDuration)
        let oldDuration = oldSegments.last?.end ?? 0
        let sourceStem = film.deletingPathExtension().lastPathComponent
        let pattern = sequence.namePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ClipSequence.defaultNamePattern : sequence.namePattern
        let patternHasShapeToken = pattern.contains("{shape}")
        let targetFolder = folder.standardizedFileURL

        var names = OutputNameAllocator()
        var prepared: [PreparedClip] = []
        let included: [(number: Int, clip: SequenceClip)] = sequence.clips.enumerated().compactMap { offset, clip in
            (only.map { $0 == clip.id } ?? clip.isIncluded) ? (offset + 1, clip) : nil
        }
        var cardFrames: [ClipShape: CGSize] = [:]
        prepared.reserveCapacity(included.count * shapes.count)

        for (offset, entry) in included.enumerated() {
            try Task.checkCancellation()
            let clip = entry.clip
            let index = offset + 1
            let title = sequence.displayTitle(clip, number: entry.number)

            var clipProblem: String?
            var baseClipGrade: Grade?
            var exportedDuration = 0.0
            var clipSRT: String?
            var clipCaptionsNote: String?

            if !(clip.start.isFinite && clip.end.isFinite && clip.end > clip.start
                 && clip.start >= 0 && clip.start < sourceDuration.seconds) {
                clipProblem = "This clip’s range is outside the film."
            } else {
                let startTime = TimelineEdits.roundedTime(clip.start)
                let endTime = min(sourceDuration, TimelineEdits.roundedTime(clip.end))
                let overlapsVisible = oldSegments.contains { segment in
                    segment.kind == .clip && segment.sourceStartTime < endTime && segment.sourceEndTime > startTime
                }
                if !(startTime < endTime && overlapsVisible) {
                    clipProblem = "This clip was cut out of the edited film."
                } else {
                    var clipGrade = grade
                    let changed = clipGrade.timeline.keepOnly(
                        sourceRanges: [startTime..<endTime],
                        sourceDuration: sourceDuration,
                        keepsGaps: true
                    )
                    let alreadyMatchesClip = oldSegments.allSatisfy { segment in
                        if segment.isFreeze {
                            return segment.sourceStartTime >= startTime && segment.sourceStartTime < endTime
                        }
                        return segment.sourceStartTime >= startTime && segment.sourceEndTime <= endTime
                    }
                    if !changed && !alreadyMatchesClip {
                        clipProblem = "This clip could not be cut cleanly from the edited timeline."
                    } else {
                        if changed {
                            TimelineEdits.syncShotGrades(&clipGrade.shotGrades, from: oldTimeline, to: clipGrade.timeline)
                            clipGrade.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceDuration)
                            if let span = editedSpan(of: startTime..<endTime, in: oldSegments) {
                                suppressClipEdgeAnimations(
                                    &clipGrade,
                                    original: grade,
                                    clipStartInFilm: span.start,
                                    clipEndInFilm: span.end,
                                    filmDuration: oldDuration
                                )
                            }
                            clipGrade.stabilisationSolution = nil
                        }

                        let clipSegments: [TimelineSegment]
                        if let videoTrack {
                            clipSegments = clipGrade.timeline.snappedSegments(
                                sourceDuration: sourceDuration,
                                track: videoTrack,
                                videoScale: videoScale,
                                nominalFrameRate: nominalFrameRate,
                                edits: videoTrackEdits
                            )
                        } else {
                            clipSegments = clipGrade.timeline.segments(sourceDuration: sourceDuration)
                        }
                        let rawDuration = clipSegments.last?.end ?? 0
                        exportedDuration = options.preset == "prototype" ? min(3.0, rawDuration) : rawDuration

                        if clipSegments.contains(where: { $0.kind == .clip }), exportedDuration > 0 {
                            baseClipGrade = clipGrade
                            if let sourceCues {
                                let clipTimeMap = TimelineTimeMap(
                                    segments: clipSegments,
                                    sourceDuration: sourceDuration,
                                    conformedFrameRate: clipGrade.timeline.conformedFrameRate
                                )
                                let cutCues = ClipCaptions.cut(cues: sourceCues, using: clipTimeMap, maxDuration: exportedDuration)
                                if !cutCues.isEmpty {
                                    clipSRT = ClipCaptions.formatSRT(cutCues)
                                } else {
                                    clipCaptionsNote = "No captions in this clip."
                                }
                            } else if let captionLoadNote {
                                clipCaptionsNote = captionLoadNote
                            }
                        } else {
                            clipProblem = "This clip is shorter than one video frame."
                        }
                    }
                }
            }

            for shape in shapes {
                try Task.checkCancellation()
                let stem = expandedFilenameStem(
                    pattern: pattern,
                    index: index,
                    title: title,
                    source: sourceStem,
                    shape: shape,
                    appendShapeSuffix: shapes.count > 1 && !patternHasShapeToken
                )
                let route = shapeRoutes[shape] ?? .incompatible(reason: "This preset can’t make a \(shape.title) clip.")

                let rowProblem: String?
                let rowNote: String?
                let aspect: String
                let settings: [String: String]
                let cropToShape: Bool
                if let clipProblem {
                    rowProblem = clipProblem
                    rowNote = nil
                    aspect = "keep"
                    settings = options.settings
                    cropToShape = false
                } else {
                    switch route {
                    case let .supported(resolvedAspect, resolvedSettings, needsShapeCrop, shapeNote):
                        rowProblem = nil
                        rowNote = shapeNote
                        aspect = resolvedAspect
                        settings = resolvedSettings
                        cropToShape = needsShapeCrop
                    case let .incompatible(reason):
                        rowProblem = reason
                        rowNote = nil
                        aspect = "keep"
                        settings = options.settings
                        cropToShape = false
                    }
                }

                let wantsSRT = rowProblem == nil && clipSRT != nil
                let allocated = names.allocate(in: targetFolder, stem: stem, videoExt: ext, withSRT: wantsSRT)

                var finalGrade: Grade?
                var hasCard = false
                if rowProblem == nil, let baseClipGrade {
                    var shapedGrade = cropToShape
                        ? applyShapeCrop(shape, to: baseClipGrade, bounds: sourceBounds)
                        : baseClipGrade
                    if sequence.titleCard, clip.hasTitle {
                        // Every clip in one shape has the same frame.
                        let frame = cardFrames[shape] ?? outputFrame(
                            film: film, grade: shapedGrade, aspect: aspect, settings: settings, options: options,
                            file: allocated.video, bounds: sourceBounds, duration: exportedDuration, fps: sourceFPS
                        )
                        cardFrames[shape] = frame
                        if let card = ClipTitleCard.overlay(
                            title: clip.title, style: sequence.titleStyle, clipDuration: exportedDuration, frame: frame
                        ) {
                            shapedGrade.textOverlays.append(card)
                            hasCard = true
                        }
                    }
                    finalGrade = shapedGrade
                }

                prepared.append(PreparedClip(
                    planned: PlannedClip(
                        id: clip.id,
                        index: index,
                        title: title,
                        shape: shape,
                        start: clip.start,
                        end: clip.end,
                        duration: rowProblem == nil ? exportedDuration : 0,
                        file: allocated.video,
                        captionsFile: allocated.srt,
                        captionsNote: rowProblem == nil ? clipCaptionsNote : nil,
                        titleCard: hasCard,
                        titleCardNote: sequence.titleCard && rowProblem == nil && !hasCard
                            ? ClipTitleCard.missingTitleNote : nil,
                        note: rowNote,
                        problem: rowProblem
                    ),
                    grade: finalGrade,
                    aspect: aspect,
                    settings: settings,
                    srtText: wantsSRT ? clipSRT : nil
                ))
            }
        }

        return PreparedBatch(items: prepared, sourceBounds: sourceBounds, sourceFPS: sourceFPS)
    }

    /// The picture size one clip exports at, for laying out its title card.
    private static func outputFrame(
        film: URL, grade: Grade, aspect: String, settings: [String: String], options: ClipExportOptions,
        file: URL, bounds: CGRect?, duration: Double, fps: Double?
    ) -> CGSize {
        let bounds = bounds ?? CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let plan = try? resolvedPlan(
            film: film, grade: grade, aspect: aspect, settings: settings, options: options,
            file: file, bounds: bounds, duration: duration, fps: fps
        )
        return plan.map { CGSize(width: $0.width, height: $0.height) } ?? grade.cropBounds(in: bounds).size
    }

    /// The export plan for a picture alone. Size limits need the sound too, so they are left out.
    private static func resolvedPlan(
        film: URL, grade: Grade, aspect: String, settings: [String: String], options: ClipExportOptions,
        file: URL, bounds: CGRect, duration: Double, fps: Double?, sourceIsHDR: Bool = false
    ) throws -> ProductionExport.Plan {
        let config = try ProductionExport.Configuration(source: film, preset: options.preset, settings: settings)
        return try config.resolve(
            bounds: bounds,
            grade: grade,
            aspect: aspect,
            ext: config.checkDestination(file),
            duration: max(0.01, duration),
            fps: fps,
            audioTrackCount: 0,
            planningBytes: nil,
            sourceWarnings: [],
            frameDuration: nil,
            contentComplexity: nil,
            sourceIsHDR: sourceIsHDR
        )
    }

    private static func editedSpan(of sourceRange: Range<CMTime>, in segments: [TimelineSegment]) -> (start: Double, end: Double)? {
        var earliest: Double?
        var latest: Double?
        for segment in segments {
            if segment.isFreeze {
                guard segment.sourceStartTime >= sourceRange.lowerBound,
                      segment.sourceStartTime < sourceRange.upperBound else { continue }
                earliest = earliest.map { min($0, segment.start) } ?? segment.start
                latest = latest.map { max($0, segment.end) } ?? segment.end
                continue
            }
            guard segment.sourceStartTime < sourceRange.upperBound,
                  segment.sourceEndTime > sourceRange.lowerBound else { continue }
            let overlapStart = max(segment.sourceStartTime, sourceRange.lowerBound)
            let overlapEnd = min(segment.sourceEndTime, sourceRange.upperBound)
            let editedStart = segment.editedTime(forSourceTime: overlapStart).seconds
            let editedEnd = segment.editedTime(forSourceTime: overlapEnd).seconds
            earliest = earliest.map { min($0, editedStart) } ?? editedStart
            latest = latest.map { max($0, editedEnd) } ?? editedEnd
        }
        guard let earliest, let latest, latest > earliest else { return nil }
        return (earliest, latest)
    }

    /// Prevents titles and effects that began before the clip (or extend past its end) from replaying
    /// their entrance or exit at the clip's cut boundaries.
    private static func suppressClipEdgeAnimations(
        _ clipGrade: inout Grade,
        original: Grade,
        clipStartInFilm: Double,
        clipEndInFilm: Double,
        filmDuration: Double
    ) {
        let tolerance = 1e-4
        let originalOverlays = Dictionary(uniqueKeysWithValues: original.textOverlays.map { ($0.id, $0) })
        for index in clipGrade.textOverlays.indices {
            guard let source = originalOverlays[clipGrade.textOverlays[index].id] else { continue }
            let origStart = source.start ?? 0
            let origEnd = source.end ?? filmDuration
            if origStart < clipStartInFilm - tolerance {
                clipGrade.textOverlays[index].enterAnimation = .none
            }
            if origEnd > clipEndInFilm + tolerance {
                clipGrade.textOverlays[index].exitAnimation = .none
            }
        }
        let originalFX = Dictionary(uniqueKeysWithValues: original.videoFX.map { ($0.id, $0) })
        for index in clipGrade.videoFX.indices {
            guard let source = originalFX[clipGrade.videoFX[index].id] else { continue }
            if let origStart = source.startTime, origStart < clipStartInFilm - tolerance {
                clipGrade.videoFX[index].fadeIn = 0
            }
            if let origEnd = source.endTime, origEnd > clipEndInFilm + tolerance {
                clipGrade.videoFX[index].fadeOut = 0
            }
        }
        let originalLayers = Dictionary(uniqueKeysWithValues: original.styleLayers.map { ($0.id, $0) })
        for index in clipGrade.styleLayers.indices {
            guard let source = originalLayers[clipGrade.styleLayers[index].id] else { continue }
            if let origStart = source.startTime, origStart < clipStartInFilm - tolerance {
                clipGrade.styleLayers[index].fadeIn = 0
            }
            if let origEnd = source.endTime, origEnd > clipEndInFilm + tolerance {
                clipGrade.styleLayers[index].fadeOut = 0
            }
        }
    }

    private static func resolveShapeRoute(_ shape: ClipShape, options: ClipExportOptions,
                                          sourceCropAspect: Double?) -> ShapeRoute {
        let baseID: String
        let presetTitle: String
        let savedSettings: [String: String]
        if options.preset.hasPrefix(UserExportPreset.idPrefix),
           let saved = UserExportPresetStore.shared.preset(id: options.preset) {
            baseID = saved.basePreset
            presetTitle = saved.name
            savedSettings = saved.settings
        } else {
            baseID = options.preset
            presetTitle = ExportPresetCatalog.definition(for: baseID)?.title ?? options.preset
            savedSettings = [:]
        }

        let fixedPresetAspect: (label: String, ratio: Double)? = {
            if baseID == "custom-video" || baseID == "custom" {
                if let lockedRaw = savedSettings["aspect"],
                   !["original", "free"].contains(lockedRaw.lowercased()),
                   let lockedRatio = FrameCrop.parseRatio(lockedRaw) {
                    return (lockedRaw, lockedRatio)
                }
                return nil
            }
            if let definition = ExportPresetCatalog.definition(for: baseID),
               definition.aspect != "original",
               definition.aspect != "custom",
               !definition.aspect.isEmpty,
               let presetRatio = definition.targetAspectRatio {
                return (definition.aspect, presetRatio)
            }
            return nil
        }()

        guard shape != .original, let targetRatio = shape.ratio, let aspectText = shape.aspectString else {
            // Never refuse Original on a fixed-shape preset; match normal export and note any letterboxing.
            var note: String?
            if let fixed = fixedPresetAspect,
               let sourceCropAspect, sourceCropAspect > 0,
               abs(fixed.ratio - sourceCropAspect) / max(fixed.ratio, sourceCropAspect) > 0.02 {
                let matchingShape = ClipShape.allCases.first { candidate in
                    guard let ratio = candidate.ratio else { return false }
                    return abs(ratio - fixed.ratio) / max(ratio, fixed.ratio) <= 0.02
                }
                if let matchingShape {
                    note = "Fitted into \(fixed.label) with bars. Choose \(matchingShape.title) to fill the frame."
                } else {
                    note = "Fitted into \(fixed.label) with bars."
                }
            }
            return .supported(aspect: "keep", settings: options.settings, cropToShape: false, note: note)
        }

        if baseID == "custom-video" || baseID == "custom" {
            if let fixed = fixedPresetAspect,
               abs(fixed.ratio - targetRatio) / max(fixed.ratio, targetRatio) > 0.02 {
                return .incompatible(reason: "\(presetTitle) exports \(fixed.label) only and can’t make a \(shape.title) clip.")
            }
            var merged = options.settings
            merged["aspect"] = aspectText
            return .supported(aspect: "set", settings: merged, cropToShape: false, note: nil)
        }

        if let fixed = fixedPresetAspect {
            if abs(fixed.ratio - targetRatio) / max(fixed.ratio, targetRatio) <= 0.02 {
                return .supported(aspect: "set", settings: options.settings, cropToShape: false, note: nil)
            }
            return .incompatible(
                reason: "\(presetTitle) exports \(fixed.label) only and can’t make a \(shape.title) clip."
            )
        }

        // Source-shaped video presets (Original, High-def video, WhatsApp, Prototype) match the clip's crop.
        return .supported(aspect: "keep", settings: options.settings, cropToShape: true, note: nil)
    }

    private static func plainCaptionError(_ error: Error) -> String {
        if let lutty = error as? LuttyError {
            return lutty.localizedDescription
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            switch Int32(nsError.code) {
            case EEXIST: return "a caption file with that name already exists."
            case ENOSPC: return "the destination drive is full."
            case EACCES, EPERM: return "permission to write to the destination folder was denied."
            case EROFS: return "the destination folder is read-only."
            default: return "the caption file could not be saved."
            }
        }
        return "the subtitle file could not be read or saved."
    }

    /// Mirrors `ProductionExport.Configuration.resolve` aspect trimming for source-shaped presets:
    /// prefers a saved crop variant matching `shape`, otherwise centre-trims the film's own crop.
    private static func applyShapeCrop(_ shape: ClipShape, to grade: Grade, bounds: CGRect?) -> Grade {
        guard let targetAspect = shape.ratio else { return grade }
        guard let bounds, bounds.width > 0, bounds.height > 0 else {
            var shaped = grade
            shaped.crop = shape.frameCrop
            shaped.customCropRatio = nil
            shaped.cropRectangle = nil
            return shaped
        }
        let framing = grade.framing(in: bounds)
        let canvas = framing.canvas
        guard canvas.width > 0, canvas.height > 0 else { return grade }

        var trims = true
        var crop = grade.cropBounds(in: bounds)
        if let variant = grade.cropVariant(matchingAspect: targetAspect) {
            let saved = framing.pixels(framing.fit(variant))
            let drift = abs(saved.width / saved.height - targetAspect) / targetAspect
            if drift <= 0.1 {
                crop = saved
                trims = drift > 0.005
            }
        }
        if trims {
            let width = max(1, min(crop.width, crop.height * targetAspect).rounded(.down))
            let height = max(1, min(crop.height, crop.width / targetAspect).rounded(.down))
            crop = CGRect(
                x: (crop.midX - width / 2).rounded(.down),
                y: (crop.midY - height / 2).rounded(.down),
                width: width,
                height: height
            )
        }
        let x = min(1, max(0, (crop.minX - canvas.minX) / canvas.width))
        let y = min(1, max(0, (crop.minY - canvas.minY) / canvas.height))
        let w = min(1 - x, max(1e-6, crop.width / canvas.width))
        let h = min(1 - y, max(1e-6, crop.height / canvas.height))
        var shaped = grade
        shaped.crop = shape.frameCrop
        shaped.customCropRatio = nil
        shaped.cropRectangle = CGRect(x: x, y: y, width: w, height: h)
        return shaped
    }

    private static func videoExtension(for film: URL, options: ClipExportOptions) throws -> String {
        if let reason = ProductionExport.incompatibilityReason(preset: options.preset, isVideo: true) {
            throw LuttyError.message(reason)
        }
        if options.preset == "poster-frame" {
            throw LuttyError.message("Poster Frame exports a still image. Choose a video preset for clip sequences.")
        }
        let extensions = try ProductionExport.outputExtensions(source: film, preset: options.preset, settings: options.settings)
        guard let ext = extensions.first(where: { videoExtensions.contains($0.lowercased()) }) else {
            throw LuttyError.message("Choose a video export preset for clip sequences.")
        }
        return ext.lowercased()
    }

    private static func stageFraction(_ stage: ProductionExport.Progress) -> Double {
        switch stage {
        case .analysing(let value): 0.15 * min(1, max(0, value))
        case .encoding(let value): 0.15 + 0.75 * min(1, max(0, value))
        case .finalizing: 0.95
        case .remuxing: 0.97
        case .retrying: 0.15
        }
    }

    // MARK: - Deterministic Filename Cleaning

    static func expandedFilenameStem(
        pattern: String,
        index: Int,
        title: String,
        source: String,
        shape: ClipShape = .original,
        appendShapeSuffix: Bool = false
    ) -> String {
        let locale = Locale(identifier: "en_US_POSIX")
        var result = ""
        var cursor = pattern.startIndex
        while cursor < pattern.endIndex {
            if pattern[cursor] == "{",
               let close = pattern[cursor...].firstIndex(of: "}") {
                let token = String(pattern[pattern.index(after: cursor)..<close])
                if let replacement = expandToken(token, index: index, title: title, source: source, shape: shape, locale: locale) {
                    result.append(replacement)
                    cursor = pattern.index(after: close)
                    continue
                }
            }
            result.append(pattern[cursor])
            cursor = pattern.index(after: cursor)
        }
        if appendShapeSuffix {
            result.append(" (\(shape.rawValue))")
        }
        let fallback = appendShapeSuffix ? "Clip \(index) (\(shape.rawValue))" : "Clip \(index)"
        return cleanFilenameStem(result, fallback: fallback)
    }

    private static func expandToken(_ token: String, index: Int, title: String, source: String, shape: ClipShape,
                                    locale: Locale) -> String? {
        switch token {
        case "index":
            return String(index)
        case "title":
            return title
        case "source":
            return source
        case "shape":
            return shape.rawValue
        default:
            guard token.hasPrefix("index:0"), token.count >= 8 else { return nil }
            let widthText = String(token.dropFirst("index:0".count))
            guard let width = Int(widthText), (1...9).contains(width) else { return nil }
            return String(format: "%0\(width)d", locale: locale, index)
        }
    }

    static func cleanFilenameStem(_ raw: String, fallback: String) -> String {
        let forbidden: Set<Unicode.Scalar> = ["/", "\\", ":", "*", "?", "\"", "<", ">", "|"]
        var cleaned = ""
        var previousWasSpace = false
        for scalar in raw.precomposedStringWithCanonicalMapping.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7F { continue }
            if forbidden.contains(scalar) {
                cleaned.append("-")
                previousWasSpace = false
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !previousWasSpace {
                    cleaned.append(" ")
                    previousWasSpace = true
                }
            } else {
                cleaned.unicodeScalars.append(scalar)
                previousWasSpace = false
            }
        }
        var trimmed = cleaned.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Keep well inside APFS/HFS+ 255-byte component limits, leaving room for collision suffixes and extension.
        if trimmed.utf8.count > 200 {
            var truncated = ""
            for character in trimmed {
                if truncated.utf8.count + String(character).utf8.count > 200 { break }
                truncated.append(character)
            }
            trimmed = truncated.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        }
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return fallback
        }
        return trimmed
    }
}
