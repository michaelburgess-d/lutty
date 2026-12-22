@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

public struct WorkflowMediaContext: Sendable {
    public static let rawExtensions: Set<String> = [
        "arw", "dng", "cr2", "cr3", "nef", "raf", "orf", "rw2", "pef", "srw", "sr2", "srf", "rwl", "3fr", "iiq",
    ]

    public var url: URL
    public var grade: Grade
    public var moments: ClipMoments
    public var metadata: MediaMetadata?
    public var videoCodec: String?
    public var hasAlpha: Bool?
    public var lens: String?
    public var iso: Double?
    public var placeName: String?
    public var hasSpeech: Bool?
    public var integratedLUFS: Double?
    public var mark: MediaMark
    public var isBestInBurst: Bool?
    public var cullQualityScore: Double?
    public var momentsCount: Int
    public var clipInterest: ClipInterest?
    public var namedLibraryFilters: [String: LibraryFilter]
    public var referenceDate: Date
    public var baselineInput: InputProfile?
    public var baselineAutoMode: AutoMode?

    public var effectiveBaselineInput: InputProfile {
        baselineInput ?? PreviewMedia.defaultInput(for: url, inherited: nil)
    }

    public var effectiveBaselineAutoMode: AutoMode {
        baselineAutoMode ?? .folderDefault
    }

    public init(
        url: URL,
        grade: Grade = Grade(),
        moments: ClipMoments = ClipMoments(),
        metadata: MediaMetadata? = nil,
        videoCodec: String? = nil,
        hasAlpha: Bool? = nil,
        lens: String? = nil,
        iso: Double? = nil,
        placeName: String? = nil,
        hasSpeech: Bool? = nil,
        integratedLUFS: Double? = nil,
        mark: MediaMark = .unmarked,
        isBestInBurst: Bool? = nil,
        cullQualityScore: Double? = nil,
        momentsCount: Int? = nil,
        clipInterest: ClipInterest? = nil,
        namedLibraryFilters: [String: LibraryFilter] = [:],
        referenceDate: Date = Date(),
        baselineInput: InputProfile? = nil,
        baselineAutoMode: AutoMode? = nil
    ) {
        self.url = url
        self.grade = grade
        self.moments = moments
        self.metadata = metadata
        self.videoCodec = videoCodec
        self.hasAlpha = hasAlpha
        self.lens = lens
        self.iso = iso
        self.placeName = placeName
        self.hasSpeech = hasSpeech
        self.integratedLUFS = integratedLUFS
        self.mark = mark
        self.isBestInBurst = isBestInBurst
        self.cullQualityScore = cullQualityScore
        self.momentsCount = momentsCount ?? moments.moments.count(where: { $0.state == .kept })
        self.clipInterest = clipInterest
        self.namedLibraryFilters = namedLibraryFilters
        self.referenceDate = referenceDate
        self.baselineInput = baselineInput
        self.baselineAutoMode = baselineAutoMode
    }

    public var isVideo: Bool { MediaFormats.isVideo(url) }
    public var isRAW: Bool { Self.rawExtensions.contains(url.pathExtension.lowercased()) }
    public var fileExtension: String { url.pathExtension.lowercased() }
    public var filename: String { url.lastPathComponent }
    public var folderName: String { url.deletingLastPathComponent().lastPathComponent }

    // MARK: - Fast Read-Only Inspection (Zero Vision / SoundAnalysis / Pixel / PCM Decode)

    public static func inspect(
        _ url: URL,
        grade: Grade = Grade(),
        moments: ClipMoments = ClipMoments(),
        mark: MediaMark = .unmarked,
        savedPlaceNames: MediaPlaces.SavedNames = .init(),
        namedLibraryFilters: [String: LibraryFilter] = [:],
        referenceDate: Date = Date()
    ) async -> WorkflowMediaContext {
        await inspect(
            url,
            grade: grade,
            moments: moments,
            mark: mark,
            savedPlaceNames: savedPlaceNames,
            namedLibraryFilters: namedLibraryFilters,
            referenceDate: referenceDate,
            cache: .shared
        )
    }

    package static func inspect(
        _ url: URL,
        grade: Grade = Grade(),
        moments: ClipMoments = ClipMoments(),
        mark: MediaMark = .unmarked,
        savedPlaceNames: MediaPlaces.SavedNames = .init(),
        namedLibraryFilters: [String: LibraryFilter] = [:],
        referenceDate: Date = Date(),
        cache: AnalysisCache?
    ) async -> WorkflowMediaContext {
        let batch = await inspectBatch(
            [(url: url, grade: grade, moments: moments, mark: mark)],
            savedPlaceNames: savedPlaceNames,
            namedLibraryFilters: namedLibraryFilters,
            referenceDate: referenceDate,
            cache: cache
        )
        return batch[url] ?? WorkflowMediaContext(
            url: url,
            grade: grade,
            moments: moments,
            mark: mark,
            namedLibraryFilters: namedLibraryFilters,
            referenceDate: referenceDate
        )
    }

    public static func inspectBatch(
        _ items: [(url: URL, grade: Grade, moments: ClipMoments, mark: MediaMark)],
        savedPlaceNames: MediaPlaces.SavedNames = .init(),
        namedLibraryFilters: [String: LibraryFilter] = [:],
        referenceDate: Date = Date(),
        includeBurstGrouping: Bool = true,
        bestInBurstOverride: [URL: Bool]? = nil,
        facts: Set<WorkflowFact> = WorkflowFact.all
    ) async -> [URL: WorkflowMediaContext] {
        await inspectBatch(
            items,
            savedPlaceNames: savedPlaceNames,
            namedLibraryFilters: namedLibraryFilters,
            referenceDate: referenceDate,
            cache: .shared,
            includeBurstGrouping: includeBurstGrouping,
            bestInBurstOverride: bestInBurstOverride,
            facts: facts
        )
    }

    public static func cachedBestInBurst(
        for items: [(url: URL, grade: Grade, moments: ClipMoments, mark: MediaMark)]
    ) -> [URL: Bool] {
        readCachedCull(for: items, cache: .shared, includeBurstGrouping: true).bestInBurst
    }

    package static func inspectBatch(
        _ items: [(url: URL, grade: Grade, moments: ClipMoments, mark: MediaMark)],
        savedPlaceNames: MediaPlaces.SavedNames = .init(),
        namedLibraryFilters: [String: LibraryFilter] = [:],
        referenceDate: Date = Date(),
        cache: AnalysisCache?,
        includeBurstGrouping: Bool = true,
        bestInBurstOverride: [URL: Bool]? = nil,
        facts: Set<WorkflowFact> = WorkflowFact.all
    ) async -> [URL: WorkflowMediaContext] {
        guard !items.isEmpty else { return [:] }
        let urls = items.map(\.url)

        // 1. Read cached/header MediaMetadata without pixel or PCM decoding, chunked to bound per-batch deadline impact.
        var metadataByURL: [URL: MediaMetadata] = [:]
        metadataByURL.reserveCapacity(urls.count)
        for start in stride(from: 0, to: urls.count, by: 64) {
            if Task.isCancelled { break }
            let chunk = Array(urls[start..<min(start + 64, urls.count)])
            if let chunkMetadata = try? await MediaMetadataReader.readCatalog(chunk, cache: cache) {
                for (url, metadata) in chunkMetadata {
                    metadataByURL[url] = metadata
                }
            }
        }

        // 2. Read header-only EXIF / codec / alpha properties in bounded parallel workers.
        let headersByURL = facts.contains(.header) ? await Self.readHeaders(for: urls, cache: cache) : [:]

        // 3. Batch-read cached CullAnalysis (no Vision execution).
        let shouldComputeBurst = includeBurstGrouping && bestInBurstOverride == nil
        let cullLookup = Self.readCachedCull(for: items, cache: facts.contains(.cull) ? cache : nil,
                                             includeBurstGrouping: shouldComputeBurst)

        // 4. Batch-read cached AudioMatchProfile integrated loudness (no PCM decode).
        let audioLUFSByURL = Self.readCachedAudioLoudness(for: items, metadataByURL: metadataByURL,
                                                          cache: facts.contains(.loudness) ? cache : nil)

        // 5. Assemble contexts with cached MomentAnalyzer signals and saved place names.
        var contexts: [URL: WorkflowMediaContext] = [:]
        contexts.reserveCapacity(items.count)
        for item in items {
            let metadata = metadataByURL[item.url]
            let header = headersByURL[item.url]
            let isVideo = MediaFormats.isVideo(item.url)

            var hasSpeech: Bool? = nil
            var momentsCount = item.moments.moments.count(where: { $0.state == .kept })
            var clipInterest: ClipInterest? = nil
            if isVideo, facts.contains(.moments), let cachedMoments = MomentAnalyzer.cachedResult(
                for: item.url,
                committed: item.moments,
                timeline: item.grade.timeline,
                inputProfile: item.grade.input == .display ? nil : item.grade.input,
                cache: cache
            ) {
                if let audioSignals = cachedMoments.signals.audio {
                    hasSpeech = audioSignals.speech.contains(where: { $0 >= 0.5 })
                }
                momentsCount = ClipMoments.resolve(committed: item.moments, suggested: cachedMoments.suggested).count
                clipInterest = cachedMoments.interest
            }

            let placeName: String? = MediaPlaces.Coordinate(metadata).flatMap {
                savedPlaceNames.nearestName(for: $0)
            }

            let cullScore = cullLookup.analyses[item.url].map { Double($0.compositeScore) }
            let isBestInBurst = bestInBurstOverride?[item.url] ?? cullLookup.bestInBurst[item.url]

            contexts[item.url] = WorkflowMediaContext(
                url: item.url,
                grade: item.grade,
                moments: item.moments,
                metadata: metadata,
                videoCodec: header?.videoCodec,
                hasAlpha: header?.hasAlpha,
                lens: header?.lens,
                iso: header?.iso,
                placeName: placeName,
                hasSpeech: hasSpeech,
                integratedLUFS: audioLUFSByURL[item.url],
                mark: item.mark,
                isBestInBurst: isBestInBurst,
                cullQualityScore: cullScore,
                momentsCount: momentsCount,
                clipInterest: clipInterest,
                namedLibraryFilters: namedLibraryFilters,
                referenceDate: referenceDate
            )
        }
        return contexts
    }

    private struct HeaderInfo: Codable, Sendable {
        var videoCodec: String?
        var hasAlpha: Bool?
        var lens: String?
        var iso: Double?
    }

    private static func readHeaders(for urls: [URL], cache: AnalysisCache?) async -> [URL: HeaderInfo] {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        // Bump the revision when header parsing changes.
        let version = "macOS-\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)-rev1"
        @Sendable func cacheKey(for url: URL) -> AnalysisCacheKey? {
            // Matroska headers come from an external ffprobe, which can be added or removed between runs.
            guard !MediaFormats.isMatroska(url), let source = SourceFingerprint(url) else { return nil }
            return try? AnalysisCacheKey(source: source, featureID: "workflow.header", modelID: "native-reader",
                                         modelVersion: version, parameters: ["ext": url.pathExtension.lowercased()],
                                         schemaVersion: 1)
        }
        var headers: [URL: HeaderInfo] = [:]
        headers.reserveCapacity(urls.count)
        var keys: [URL: AnalysisCacheKey] = [:]
        var generation: String?
        if let cache {
            for (url, key) in zip(urls, concurrentMap(urls, width: 4) { cacheKey(for: $0) }) { keys[url] = key }
            if let snapshot = try? cache.get(Array(keys.values), touchLRU: false) {
                generation = snapshot.generation
                let decoder = JSONDecoder()
                for (url, key) in keys {
                    if let data = snapshot.hits[key] { headers[url] = try? decoder.decode(HeaderInfo.self, from: data) }
                }
            }
        }

        let missing = urls.filter { headers[$0] == nil }
        var read: [(key: AnalysisCacheKey, payload: Data)] = []
        let encoder = JSONEncoder()
        await withTaskGroup(of: (URL, HeaderInfo?).self) { group in
            var nextIndex = 0
            func enqueue() {
                guard nextIndex < missing.count else { return }
                let target = missing[nextIndex]
                nextIndex += 1
                group.addTask {
                    guard !Task.isCancelled else { return (target, nil) }
                    return (target, await Self.readHeaderInfo(for: target))
                }
            }
            for _ in 0..<min(4, missing.count) { enqueue() }
            while let (url, info) = await group.next() {
                headers[url] = info
                // Only complete reads of a file that did not change meanwhile are kept.
                if let info, let key = keys[url], cacheKey(for: url) == key, let payload = try? encoder.encode(info) {
                    read.append((key, payload))
                }
                enqueue()
            }
        }
        if let cache, let generation, !read.isEmpty, !Task.isCancelled {
            try? cache.put(read, generation: generation)
        }
        return headers
    }

    /// Returns nil when the file could not be read.
    private static func readHeaderInfo(for url: URL) async -> HeaderInfo? {
        guard url.isFileURL else { return nil }
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true else {
            return nil
        }

        if MediaFormats.isVideo(url) {
            if MediaFormats.isMatroska(url) {
                if let probe = try? await MediaFormats.probe(url) {
                    return HeaderInfo(videoCodec: probe.videoTracks.first?.codec, hasAlpha: probe.hasAlpha)
                }
                return nil
            }
            let asset = AVURLAsset(url: resolved, options: [
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
            return await withTaskCancellationHandler {
                guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                      !Task.isCancelled,
                      let formats = try? await track.load(.formatDescriptions),
                      let first = formats.first else {
                    return nil
                }
                let (codec, hasAlpha) = Self.videoCodecAndAlpha(from: first)
                return HeaderInfo(videoCodec: codec, hasAlpha: hasAlpha)
            } onCancel: {
                asset.cancelLoading()
            }
        }

        if MediaFormats.isStill(url) {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithURL(resolved as CFURL, options),
                  let properties = CGImageSourceCopyPropertiesAtIndex(
                      source, CGImageSourceGetPrimaryImageIndex(source), options
                  ) as? [String: Any] else {
                return nil
            }
            let hasAlpha = (properties[kCGImagePropertyHasAlpha as String] as? Bool) ?? false
            let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any]
            let exifAux = properties[kCGImagePropertyExifAuxDictionary as String] as? [String: Any]
            let primaryLens = (exif?[kCGImagePropertyExifLensModel as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let auxLens = (exifAux?[kCGImagePropertyExifAuxLensModel as String] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let lens: String? = if let primaryLens, !primaryLens.isEmpty {
                primaryLens
            } else if let auxLens, !auxLens.isEmpty {
                auxLens
            } else {
                nil
            }
            let iso = Self.parseEXIFISO(exif?[kCGImagePropertyExifISOSpeedRatings as String])
            return HeaderInfo(hasAlpha: hasAlpha, lens: lens, iso: iso)
        }

        return nil
    }

    private static func videoCodecAndAlpha(from format: CMFormatDescription) -> (codec: String, hasAlpha: Bool) {
        let subType = CMFormatDescriptionGetMediaSubType(format)
        let alphaExtension = CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_ContainsAlphaChannel
        ) as? Bool
        let bitsPerComponent = (CMFormatDescriptionGetExtension(
            format,
            extensionKey: kCMFormatDescriptionExtension_BitsPerComponent
        ) as? NSNumber)?.intValue

        switch subType {
        case kCMVideoCodecType_H264:
            return ("h264", alphaExtension ?? false)
        case kCMVideoCodecType_HEVC:
            let codec = (bitsPerComponent ?? 8) >= 10 ? "hevc-10bit" : "hevc"
            return (codec, alphaExtension ?? false)
        case kCMVideoCodecType_HEVCWithAlpha:
            return ("hevc", true)
        case kCMVideoCodecType_AppleProRes422:
            return ("prores-422", alphaExtension ?? false)
        case kCMVideoCodecType_AppleProRes422HQ:
            return ("prores-422-hq", alphaExtension ?? false)
        case kCMVideoCodecType_AppleProRes4444, kCMVideoCodecType_AppleProRes4444XQ:
            return ("prores-4444", alphaExtension ?? true)
        case kCMVideoCodecType_AppleProRes422LT:
            return ("prores-422-lt", alphaExtension ?? false)
        case kCMVideoCodecType_AppleProRes422Proxy:
            return ("prores-422-proxy", alphaExtension ?? false)
        default:
            let fallback = format.mediaSubType.description.trimmingCharacters(in: .whitespacesAndNewlines)
            return (WorkflowPredicate.canonicalVideoCodec(fallback), alphaExtension ?? false)
        }
    }

    private static func parseEXIFISO(_ raw: Any?) -> Double? {
        if let array = raw as? [Any] {
            for element in array {
                if let value = finitePositiveNumber(element) { return value }
            }
            return nil
        }
        return finitePositiveNumber(raw)
    }

    private static func finitePositiveNumber(_ raw: Any?) -> Double? {
        guard let number = raw as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite,
              number.doubleValue > 0 else {
            return nil
        }
        return number.doubleValue
    }

    private static func readCachedCull(
        for items: [(url: URL, grade: Grade, moments: ClipMoments, mark: MediaMark)],
        cache: AnalysisCache?,
        includeBurstGrouping: Bool = true
    ) -> (analyses: [URL: CullAnalysis], bestInBurst: [URL: Bool]) {
        guard let cache else { return ([:], [:]) }

        struct Lookup {
            let key: AnalysisCacheKey
            let featurePrintKey: AnalysisCacheKey?
        }

        var lookups: [URL: Lookup] = [:]
        var keysToFetch: [AnalysisCacheKey] = []
        for item in items {
            let standardized = item.url.standardizedFileURL
            guard let fp = SourceFingerprint(standardized) else { continue }
            let profile = PreviewMedia.defaultInput(
                for: standardized,
                inherited: item.grade.input == .display ? nil : item.grade.input
            )
            if let key = CullAnalyzer.cacheKey(for: fp, inputProfile: profile) {
                let fpKey = CullAnalyzer.featurePrintCacheKey(for: fp, inputProfile: profile)
                lookups[item.url] = Lookup(key: key, featurePrintKey: fpKey)
                keysToFetch.append(key)
                if let fpKey { keysToFetch.append(fpKey) }
            }
        }
        guard !keysToFetch.isEmpty, let snapshot = try? cache.get(keysToFetch, touchLRU: false) else {
            return ([:], [:])
        }

        let decoder = JSONDecoder()
        var analyses: [URL: CullAnalysis] = [:]
        for item in items {
            guard let lookup = lookups[item.url],
                  let data = snapshot.hits[lookup.key],
                  let decoded = try? decoder.decode(CullAnalysis.self, from: data),
                  decoded.version == CullAnalysis.currentVersion,
                  !decoded.analysisFailed else {
                continue
            }
            if decoded.featurePrintData == nil,
               let fpKey = lookup.featurePrintKey,
               let fpData = snapshot.hits[fpKey] {
                analyses[item.url] = CullAnalysis(
                    version: decoded.version,
                    aestheticsScore: decoded.aestheticsScore,
                    isUtility: decoded.isUtility,
                    sharpnessScore: decoded.sharpnessScore,
                    faceSharpnessScore: decoded.faceSharpnessScore,
                    isBlurry: decoded.isBlurry,
                    clippedHighlights: decoded.clippedHighlights,
                    crushedShadows: decoded.crushedShadows,
                    meanLuminance: decoded.meanLuminance,
                    isOverexposed: decoded.isOverexposed,
                    isUnderexposed: decoded.isUnderexposed,
                    faces: decoded.faces,
                    compositeScore: decoded.compositeScore,
                    featurePrintData: fpData,
                    captureDate: decoded.captureDate,
                    analysisFailed: decoded.analysisFailed,
                    failureReason: decoded.failureReason,
                    anyChannelClippedHighlights: decoded.anyChannelClippedHighlights,
                    achromaticClippedHighlights: decoded.achromaticClippedHighlights,
                    faceMedianLuminance: decoded.faceMedianLuminance,
                    faceClippedHighlights: decoded.faceClippedHighlights
                )
            } else {
                analyses[item.url] = decoded
            }
        }

        var bestInBurst: [URL: Bool] = [:]
        if includeBurstGrouping, items.count >= 2, analyses.count >= 2 {
            let analyzedURLs = items.map(\.url).filter { analyses[$0] != nil }
            let groups = CullGrouper.group(urls: analyzedURLs, analyses: analyses, includeSingletons: false)
            for url in analyzedURLs {
                bestInBurst[url] = false
            }
            for group in groups {
                for member in group.members {
                    bestInBurst[member] = (group.bestURL == member)
                }
            }
        }
        return (analyses, bestInBurst)
    }

    private static func readCachedAudioLoudness(
        for items: [(url: URL, grade: Grade, moments: ClipMoments, mark: MediaMark)],
        metadataByURL: [URL: MediaMetadata],
        cache: AnalysisCache?
    ) -> [URL: Double] {
        guard let cache else { return [:] }

        var keysByURL: [URL: [AnalysisCacheKey]] = [:]
        var allKeys: [AnalysisCacheKey] = []

        for item in items where MediaFormats.isVideo(item.url) {
            guard let tracks = metadataByURL[item.url]?.audioTracks, !tracks.isEmpty else { continue }
            let standardized = item.url.standardizedFileURL
            guard let fp = SourceFingerprint(standardized) else { continue }
            var normalizedTimeline = item.grade.timeline
            normalizedTimeline.rippleDelete = true

            var urlKeys: [AnalysisCacheKey] = []
            for track in tracks {
                let params = AudioMatchProfiler.CacheParameters(trackID: track.id, timeline: normalizedTimeline)
                if let key = try? AnalysisCacheKey(
                    source: fp,
                    featureID: AudioMatchProfiler.featureID,
                    modelID: AudioMatchProfiler.modelID,
                    modelVersion: AudioMatchProfiler.modelVersion,
                    parameters: params,
                    schemaVersion: AudioMatchProfiler.schemaVersion
                ) {
                    urlKeys.append(key)
                    allKeys.append(key)
                }
            }
            if !urlKeys.isEmpty {
                keysByURL[item.url] = urlKeys
            }
        }

        guard !allKeys.isEmpty, let snapshot = try? cache.get(allKeys, touchLRU: false) else {
            return [:]
        }

        let decoder = JSONDecoder()
        var results: [URL: Double] = [:]
        for (url, keys) in keysByURL {
            for key in keys {
                guard let data = snapshot.hits[key],
                      let profile = try? decoder.decode(AudioMatchProfile.self, from: data),
                      let lufs = profile.integratedLUFS, lufs.isFinite else {
                    continue
                }
                results[url] = lufs
                break
            }
        }
        return results
    }
}

// MARK: - Trace & Report Types

public struct WorkflowNodeTrace: Codable, Equatable, Sendable {
    public let nodeID: UUID
    public let nodeKind: String
    public let title: String
    public let bypassed: Bool
    public let chosenPort: WorkflowPort?
    public let evaluation: WorkflowConditionEvaluation?
    public let filteredOut: Bool
    public let skippedReason: String?
    public let appliedGradeChange: Bool
    public let exportTarget: WorkflowExportTarget?

    public init(
        nodeID: UUID,
        nodeKind: String,
        title: String,
        bypassed: Bool = false,
        chosenPort: WorkflowPort? = nil,
        evaluation: WorkflowConditionEvaluation? = nil,
        filteredOut: Bool = false,
        skippedReason: String? = nil,
        appliedGradeChange: Bool = false,
        exportTarget: WorkflowExportTarget? = nil
    ) {
        self.nodeID = nodeID
        self.nodeKind = nodeKind
        self.title = title
        self.bypassed = bypassed
        self.chosenPort = chosenPort
        self.evaluation = evaluation
        self.filteredOut = filteredOut
        self.skippedReason = skippedReason
        self.appliedGradeChange = appliedGradeChange
        self.exportTarget = exportTarget
    }
}

public struct WorkflowItemTrace: Codable, Equatable, Sendable {
    public let file: String
    public let visitedNodeIDs: [UUID]
    public let traversedEdgeIDs: [UUID]
    public let droppedByFilterNodeID: UUID?
    public let exportTargets: [WorkflowExportTarget]
    public let nodeTraces: [WorkflowNodeTrace]
    public let warnings: [String]
    public let error: String?

    public init(
        file: String,
        visitedNodeIDs: [UUID],
        traversedEdgeIDs: [UUID],
        droppedByFilterNodeID: UUID? = nil,
        exportTargets: [WorkflowExportTarget] = [],
        nodeTraces: [WorkflowNodeTrace] = [],
        warnings: [String] = [],
        error: String? = nil
    ) {
        self.file = file
        self.visitedNodeIDs = visitedNodeIDs
        self.traversedEdgeIDs = traversedEdgeIDs
        self.droppedByFilterNodeID = droppedByFilterNodeID
        self.exportTargets = exportTargets
        self.nodeTraces = nodeTraces
        self.warnings = warnings
        self.error = error
    }

    public var ranEnabledAudioMatch: Bool {
        nodeTraces.contains { $0.nodeKind == "audioMatch" && !$0.bypassed }
    }
}

public struct WorkflowScheduledExport: Sendable {
    public let nodeID: UUID
    public let target: WorkflowExportTarget
    public let grade: Grade

    public init(nodeID: UUID, target: WorkflowExportTarget, grade: Grade) {
        self.nodeID = nodeID
        self.target = target
        self.grade = grade
    }
}

public struct WorkflowDryRunReport: Codable, Equatable, Sendable {
    public let totalItems: Int
    public let completedItems: Int
    public let filteredOutItems: Int
    public let failedItems: Int
    public let nodeCounts: [UUID: Int]
    public let edgeCounts: [UUID: Int]
    public let portCounts: [UUID: [String: Int]]
    public let portItems: [UUID: [String: [String]]]
    public let itemTraces: [WorkflowItemTrace]

    public static let empty = WorkflowDryRunReport(
        totalItems: 0,
        completedItems: 0,
        filteredOutItems: 0,
        failedItems: 0,
        nodeCounts: [:],
        edgeCounts: [:],
        portCounts: [:],
        portItems: [:],
        itemTraces: []
    )

    public init(
        totalItems: Int,
        completedItems: Int,
        filteredOutItems: Int,
        failedItems: Int,
        nodeCounts: [UUID: Int],
        edgeCounts: [UUID: Int],
        portCounts: [UUID: [String: Int]],
        portItems: [UUID: [String: [String]]],
        itemTraces: [WorkflowItemTrace]
    ) {
        self.totalItems = totalItems
        self.completedItems = completedItems
        self.filteredOutItems = filteredOutItems
        self.failedItems = failedItems
        self.nodeCounts = nodeCounts
        self.edgeCounts = edgeCounts
        self.portCounts = portCounts
        self.portItems = portItems
        self.itemTraces = itemTraces
    }

    public func merging(_ other: WorkflowDryRunReport) -> WorkflowDryRunReport {
        var mergedNodeCounts = nodeCounts
        for (nodeID, count) in other.nodeCounts {
            mergedNodeCounts[nodeID, default: 0] += count
        }
        var mergedEdgeCounts = edgeCounts
        for (edgeID, count) in other.edgeCounts {
            mergedEdgeCounts[edgeID, default: 0] += count
        }
        var mergedPortCounts = portCounts
        for (nodeID, byPort) in other.portCounts {
            var existing = mergedPortCounts[nodeID] ?? [:]
            for (port, count) in byPort {
                existing[port, default: 0] += count
            }
            mergedPortCounts[nodeID] = existing
        }
        var mergedPortItems = portItems
        for (nodeID, byPort) in other.portItems {
            var existing = mergedPortItems[nodeID] ?? [:]
            for (port, paths) in byPort {
                existing[port, default: []].append(contentsOf: paths)
            }
            mergedPortItems[nodeID] = existing
        }
        var mergedTraces = itemTraces
        mergedTraces.reserveCapacity(itemTraces.count + other.itemTraces.count)
        mergedTraces.append(contentsOf: other.itemTraces)

        return WorkflowDryRunReport(
            totalItems: totalItems + other.totalItems,
            completedItems: completedItems + other.completedItems,
            filteredOutItems: filteredOutItems + other.filteredOutItems,
            failedItems: failedItems + other.failedItems,
            nodeCounts: mergedNodeCounts,
            edgeCounts: mergedEdgeCounts,
            portCounts: mergedPortCounts,
            portItems: mergedPortItems,
            itemTraces: mergedTraces
        )
    }
}

/// Groups of facts that `WorkflowMediaContext.inspectBatch` looks up only when a graph needs them. Metadata is always
/// read, because steps use it too.
public enum WorkflowFact: CaseIterable, Sendable {
    /// Codec, alpha, lens and ISO.
    case header
    /// Cull score and best in burst.
    case cull
    case loudness
    /// Speech, moments count and clip interest.
    case moments

    public static let all = Set(allCases)
}

public extension WorkflowPredicate {
    /// The facts `evaluate(against:)` and `observedFactText(in:)` read. Has no `default`, so a new predicate must choose.
    var requiredFacts: Set<WorkflowFact> {
        switch self {
        case .videoCodec, .hasAlpha, .lens, .iso:
            [.header]
        case .isBestInBurst, .cullQualityScore:
            [.cull]
        case .integratedLoudnessLUFS:
            [.loudness]
        case .hasSpeech, .momentsCount, .libraryFilter:
            [.moments]
        case .mediaKind, .isRAW, .fileExtension, .dynamicRange, .orientation, .aspectRatio, .width, .height, .longEdge,
             .duration, .frameRate, .filename, .folderName, .cameraMake, .cameraModel, .captureDate, .hasGPS, .placeName,
             .hasAudio, .cullMark, .hasStyle, .hasCrop, .hasTimelineEdits, .hasRetouch, .hasSmartMask, .isEdited:
            []
        }
    }
}

public extension WorkflowCondition {
    var requiredFacts: Set<WorkflowFact> {
        switch self {
        case .predicate(let predicate):
            return predicate.requiredFacts
        case .not(let inner):
            return inner.requiredFacts
        case .all(let children), .any(let children):
            return children.reduce(into: []) { $0.formUnion($1.requiredFacts) }
        }
    }

    var usesBurstGrouping: Bool {
        switch self {
        case .predicate(.isBestInBurst):
            return true
        case .predicate:
            return false
        case .not(let inner):
            return inner.usesBurstGrouping
        case .all(let children), .any(let children):
            return children.contains(where: \.usesBurstGrouping)
        }
    }
}

public extension WorkflowGraph {
    var requiredFacts: Set<WorkflowFact> {
        nodes.reduce(into: []) { facts, node in
            switch node.kind {
            case .ifElse(let condition), .filter(let condition):
                facts.formUnion(condition.requiredFacts)
            case .switchRoute(let cases):
                for item in cases { facts.formUnion(item.condition.requiredFacts) }
            case .input, .step, .merge, .exportPreset, .unify, .audioMatch, .composite:
                break
            }
        }
    }

    var usesBurstGrouping: Bool {
        nodes.contains { node in
            switch node.kind {
            case .ifElse(let condition), .filter(let condition):
                return condition.usesBurstGrouping
            case .switchRoute(let cases):
                return cases.contains { $0.condition.usesBurstGrouping }
            default:
                return false
            }
        }
    }
}

// MARK: - Evaluator

public enum WorkflowGraphEvaluator {
    public struct ExecutionResult: Sendable {
        public let grade: Grade
        public let moments: ClipMoments
        public let skippedMomentOperations: Int
        public let filteredOut: Bool
        public let scheduledExports: [WorkflowScheduledExport]
        public let trace: WorkflowItemTrace

        public init(
            grade: Grade,
            moments: ClipMoments,
            skippedMomentOperations: Int,
            filteredOut: Bool,
            scheduledExports: [WorkflowScheduledExport] = [],
            trace: WorkflowItemTrace
        ) {
            self.grade = grade
            self.moments = moments
            self.skippedMomentOperations = skippedMomentOperations
            self.filteredOut = filteredOut
            self.scheduledExports = scheduledExports
            self.trace = trace
        }
    }

    private struct OutgoingKey: Hashable {
        let nodeID: UUID
        let port: WorkflowPort
    }

    private struct GraphIndex {
        let nodesByID: [UUID: WorkflowNode]
        let edgeByPort: [OutgoingKey: WorkflowEdge]
        let inputNode: WorkflowNode

        init(graph: WorkflowGraph) throws {
            try graph.validate()
            guard let input = graph.inputNode else {
                throw LuttyError.message("Workflow graphs must contain exactly one Input node.")
            }
            self.nodesByID = Dictionary(uniqueKeysWithValues: graph.nodes.map { ($0.id, $0) })
            var byPort: [OutgoingKey: WorkflowEdge] = [:]
            byPort.reserveCapacity(graph.edges.count)
            for edge in graph.edges {
                byPort[OutgoingKey(nodeID: edge.fromNode, port: edge.fromPort)] = edge
            }
            self.edgeByPort = byPort
            self.inputNode = input
        }

        func edge(from nodeID: UUID, port: WorkflowPort) -> WorkflowEdge? {
            edgeByPort[OutgoingKey(nodeID: nodeID, port: port)]
        }
    }

    /// Evaluates `workflow` across `items` without mutating disk, decoding pixels, or failing the whole batch
    /// if a single item hits an incompatible step.
    public static func dryRun(
        workflow: AutomationWorkflow,
        items: [WorkflowMediaContext],
        availableStyles: [String: Cube] = [:]
    ) throws -> WorkflowDryRunReport {
        try workflow.validate()
        let graph = workflow.effectiveGraph
        let index = try GraphIndex(graph: graph)
        let styleResolution = try resolveDryRunStyles(for: workflow, availableStyles: availableStyles)

        var completedItems = 0
        var filteredOutItems = 0
        var failedItems = 0
        var nodeCounts: [UUID: Int] = [:]
        var edgeCounts: [UUID: Int] = [:]
        var portCounts: [UUID: [String: Int]] = [:]
        var portItems: [UUID: [String: [String]]] = [:]
        var itemTraces: [WorkflowItemTrace] = []
        itemTraces.reserveCapacity(items.count)

        for item in items {
            let file = item.url.path
            var currentContext = item
            var visitedNodeIDs: [UUID] = []
            var traversedEdgeIDs: [UUID] = []
            var nodeTraces: [WorkflowNodeTrace] = []
            var exportTargets: [WorkflowExportTarget] = []
            var warnings: [String] = []
            var droppedByFilterNodeID: UUID? = nil
            var errorMessage: String? = nil

            var currentNode: WorkflowNode? = index.inputNode
            var guardSteps = 0

            while let node = currentNode {
                guardSteps += 1
                guard guardSteps <= WorkflowGraph.maxNodes + 1 else {
                    errorMessage = "Workflow graphs cannot contain cycles."
                    break
                }

                visitedNodeIDs.append(node.id)
                nodeCounts[node.id, default: 0] += 1

                let stepDecision = evaluateDryRunNode(
                    node,
                    context: &currentContext,
                    index: index,
                    styleResolution: styleResolution,
                    exportTargets: &exportTargets,
                    warnings: &warnings
                )

                nodeTraces.append(stepDecision.trace)

                if let port = stepDecision.chosenPort {
                    portCounts[node.id, default: [:]][port.rawToken, default: 0] += 1
                    portItems[node.id, default: [:]][port.rawToken, default: []].append(file)
                }

                if stepDecision.filteredOut {
                    droppedByFilterNodeID = node.id
                    break
                }

                if let err = stepDecision.error {
                    errorMessage = err
                    break
                }

                if let port = stepDecision.chosenPort, let edge = index.edge(from: node.id, port: port) {
                    traversedEdgeIDs.append(edge.id)
                    edgeCounts[edge.id, default: 0] += 1
                    currentNode = index.nodesByID[edge.toNode]
                } else {
                    currentNode = nil
                }
            }

            if errorMessage != nil {
                failedItems += 1
            } else if droppedByFilterNodeID != nil {
                filteredOutItems += 1
            } else {
                completedItems += 1
            }

            itemTraces.append(WorkflowItemTrace(
                file: file,
                visitedNodeIDs: visitedNodeIDs,
                traversedEdgeIDs: traversedEdgeIDs,
                droppedByFilterNodeID: droppedByFilterNodeID,
                exportTargets: exportTargets,
                nodeTraces: nodeTraces,
                warnings: warnings,
                error: errorMessage
            ))
        }

        return WorkflowDryRunReport(
            totalItems: items.count,
            completedItems: completedItems,
            filteredOutItems: filteredOutItems,
            failedItems: failedItems,
            nodeCounts: nodeCounts,
            edgeCounts: edgeCounts,
            portCounts: portCounts,
            portItems: portItems,
            itemTraces: itemTraces
        )
    }

    /// Executes `graph` on one item using the exact same step execution path as linear `AutomationWorkflow.Prepared.apply`.
    public static func execute(
        graph: WorkflowGraph,
        prepared: AutomationWorkflow.Prepared,
        context: WorkflowMediaContext,
        sourceDuration: Double? = nil,
        exactSourceDuration: CMTime? = nil,
        enhanceDeclined: Set<EnhanceStep> = [],
        referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
        stopAfterNodeID: UUID? = nil
    ) async throws -> ExecutionResult {
        try await execute(
            graph: graph,
            prepared: prepared,
            context: context,
            sourceDuration: sourceDuration,
            exactSourceDuration: exactSourceDuration,
            enhanceDeclined: enhanceDeclined,
            referenceGrade: referenceGrade,
            shotMatchCache: .shared,
            stopAfterNodeID: stopAfterNodeID
        )
    }

    package static func execute(
        graph: WorkflowGraph,
        prepared: AutomationWorkflow.Prepared,
        context: WorkflowMediaContext,
        sourceDuration: Double? = nil,
        exactSourceDuration: CMTime? = nil,
        enhanceDeclined: Set<EnhanceStep> = [],
        referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
        shotMatchCache: AnalysisCache?,
        stopAfterNodeID: UUID? = nil
    ) async throws -> ExecutionResult {
        let index = try GraphIndex(graph: graph)
        let effectiveDuration = sourceDuration ?? exactSourceDuration?.seconds ?? context.metadata?.duration
        let isVideo = GradeEngine.isVideo(context.url)
        let originalGrade = context.grade

        var state = AutomationWorkflow.Prepared.StepExecutionState(
            grade: context.grade,
            moments: context.moments
        )
        var currentContext = context
        var visitedNodeIDs: [UUID] = []
        var traversedEdgeIDs: [UUID] = []
        var nodeTraces: [WorkflowNodeTrace] = []
        var exportTargets: [WorkflowExportTarget] = []
        var scheduledExports: [WorkflowScheduledExport] = []
        var warnings: [String] = []
        var droppedByFilterNodeID: UUID? = nil

        var currentNode: WorkflowNode? = index.inputNode
        var guardSteps = 0

        while let node = currentNode {
            try Task.checkCancellation()
            guardSteps += 1
            guard guardSteps <= WorkflowGraph.maxNodes + 1 else {
                throw LuttyError.message("Workflow graphs cannot contain cycles.")
            }

            visitedNodeIDs.append(node.id)

            if !node.enabled {
                let port = bypassedPort(for: node, index: index)
                nodeTraces.append(WorkflowNodeTrace(
                    nodeID: node.id,
                    nodeKind: node.kind.tagName,
                    title: node.displayTitle,
                    bypassed: true,
                    chosenPort: port
                ))
                if stopAfterNodeID == node.id {
                    break
                }
                if let port, let edge = index.edge(from: node.id, port: port) {
                    traversedEdgeIDs.append(edge.id)
                    currentNode = index.nodesByID[edge.toNode]
                } else {
                    currentNode = nil
                }
                continue
            }

            var chosenPort: WorkflowPort? = .out
            var evaluation: WorkflowConditionEvaluation? = nil
            var filteredOut = false
            var skippedReason: String? = nil
            var appliedGradeChange = false
            var matchedExportTarget: WorkflowExportTarget? = nil

            switch node.kind {
            case .input, .merge, .unify, .audioMatch, .composite:
                chosenPort = .out

            case .step(let step):
                let beforeGrade = state.grade
                try await prepared.executeStep(
                    step,
                    state: &state,
                    source: context.url,
                    isVideo: isVideo,
                    sourceDuration: effectiveDuration,
                    exactSourceDuration: exactSourceDuration,
                    enhanceDeclined: enhanceDeclined,
                    referenceGrade: referenceGrade,
                    shotMatchCache: shotMatchCache
                )
                appliedGradeChange = gradesDiffer(beforeGrade, state.grade)
                currentContext.grade = state.grade
                currentContext.moments = state.moments
                if step.hasMomentOperations {
                    if let suggested = state.latestSuggestedMoments {
                        currentContext.momentsCount = ClipMoments.resolve(committed: state.moments, suggested: suggested).count
                    } else if isVideo, let cached = MomentAnalyzer.cachedResult(
                        for: context.url,
                        committed: state.moments,
                        timeline: state.grade.timeline,
                        inputProfile: state.grade.input == .display ? nil : state.grade.input,
                        cache: shotMatchCache
                    ) {
                        currentContext.momentsCount = ClipMoments.resolve(committed: state.moments, suggested: cached.suggested).count
                    } else {
                        currentContext.momentsCount = state.moments.moments.count(where: { $0.state == .kept })
                    }
                }
                chosenPort = .out

            case .ifElse(let condition):
                let eval = condition.evaluate(against: currentContext)
                evaluation = eval
                chosenPort = eval.matched ? .trueBranch : .falseBranch

            case .switchRoute(let cases):
                let routed = evaluateSwitch(cases, against: currentContext)
                evaluation = routed.evaluation
                chosenPort = routed.port

            case .filter(let condition):
                let eval = condition.evaluate(against: currentContext)
                evaluation = eval
                if eval.matched {
                    chosenPort = .out
                } else {
                    filteredOut = true
                    chosenPort = nil
                    droppedByFilterNodeID = node.id
                }

            case .exportPreset(let target):
                if target.applies(toIsVideo: isVideo) {
                    exportTargets.append(target)
                    scheduledExports.append(WorkflowScheduledExport(nodeID: node.id, target: target, grade: state.grade))
                    matchedExportTarget = target
                } else {
                    let mediaLabel = isVideo ? "video" : "photo"
                    let reason = "Skipped \(target.kind.rawValue) export preset '\(target.presetID)' for \(mediaLabel)."
                    skippedReason = reason
                    warnings.append(reason)
                }
                chosenPort = .out
            }

            nodeTraces.append(WorkflowNodeTrace(
                nodeID: node.id,
                nodeKind: node.kind.tagName,
                title: node.displayTitle,
                bypassed: false,
                chosenPort: chosenPort,
                evaluation: evaluation,
                filteredOut: filteredOut,
                skippedReason: skippedReason,
                appliedGradeChange: appliedGradeChange,
                exportTarget: matchedExportTarget
            ))

            if filteredOut || stopAfterNodeID == node.id {
                break
            }

            if let port = chosenPort, let edge = index.edge(from: node.id, port: port) {
                traversedEdgeIDs.append(edge.id)
                currentNode = index.nodesByID[edge.toNode]
            } else {
                currentNode = nil
            }
        }

        let trace = WorkflowItemTrace(
            file: context.url.path,
            visitedNodeIDs: visitedNodeIDs,
            traversedEdgeIDs: traversedEdgeIDs,
            droppedByFilterNodeID: droppedByFilterNodeID,
            exportTargets: droppedByFilterNodeID == nil ? exportTargets : [],
            nodeTraces: nodeTraces,
            warnings: warnings,
            error: nil
        )

        if droppedByFilterNodeID != nil {
            return ExecutionResult(
                grade: originalGrade,
                moments: context.moments,
                skippedMomentOperations: 0,
                filteredOut: true,
                scheduledExports: [],
                trace: trace
            )
        }

        try prepared.validateRetouchDonorsIfChanged(original: originalGrade, state: &state, source: context.url)

        return ExecutionResult(
            grade: state.grade,
            moments: state.moments,
            skippedMomentOperations: state.skippedMomentOperations,
            filteredOut: false,
            scheduledExports: scheduledExports,
            trace: trace
        )
    }

    // MARK: - Internal Evaluation Helpers

    private struct DryRunNodeDecision {
        let trace: WorkflowNodeTrace
        let chosenPort: WorkflowPort?
        let filteredOut: Bool
        let error: String?
    }

    private struct DryRunStyleResolution {
        let resolved: [String: ResolvedAutomationStyle]
        let differing: Set<String>

        func error(for step: AutomationStep) -> String? {
            let required = Set(step.styleDependenciesList)
            guard !required.isEmpty else { return nil }
            let missing = required.subtracting(resolved.keys)
            guard !missing.isEmpty else { return nil }
            func titles(_ keys: Set<String>) -> String {
                Set(keys.compactMap { step.dependencyNames[$0] }).sorted().joined(separator: ", ")
            }
            let changed = missing.intersection(differing)
            if !changed.isEmpty {
                return "The library's LUTs for the workflow styles differ from those it was recorded with: \(titles(changed))."
            }
            return "Import the missing workflow styles: \(titles(missing))."
        }
    }

    private static func evaluateDryRunNode(
        _ node: WorkflowNode,
        context: inout WorkflowMediaContext,
        index: GraphIndex,
        styleResolution: DryRunStyleResolution,
        exportTargets: inout [WorkflowExportTarget],
        warnings: inout [String]
    ) -> DryRunNodeDecision {
        if !node.enabled {
            let port = bypassedPort(for: node, index: index)
            return DryRunNodeDecision(
                trace: WorkflowNodeTrace(
                    nodeID: node.id,
                    nodeKind: node.kind.tagName,
                    title: node.displayTitle,
                    bypassed: true,
                    chosenPort: port
                ),
                chosenPort: port,
                filteredOut: false,
                error: nil
            )
        }

        switch node.kind {
        case .input, .merge, .unify, .audioMatch, .composite:
            return DryRunNodeDecision(
                trace: WorkflowNodeTrace(
                    nodeID: node.id,
                    nodeKind: node.kind.tagName,
                    title: node.displayTitle,
                    chosenPort: .out
                ),
                chosenPort: .out,
                filteredOut: false,
                error: nil
            )

        case .step(let step):
            if step.requiresSourceMediaInDryRun {
                let reason = "Requires source media analysis (skipped during dry run)."
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: .out,
                        skippedReason: reason
                    ),
                    chosenPort: .out,
                    filteredOut: false,
                    error: nil
                )
            }
            if let styleError = styleResolution.error(for: step) {
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: nil,
                        skippedReason: styleError
                    ),
                    chosenPort: nil,
                    filteredOut: false,
                    error: styleError
                )
            }
            let beforeGrade = context.grade
            var simulatedGrade = beforeGrade
            do {
                try step.apply(
                    to: &simulatedGrade,
                    styles: styleResolution.resolved,
                    isVideo: context.isVideo,
                    sourceDuration: context.metadata?.duration
                )
                var momentSkippedReason: String? = nil
                var simulatedMoments = context.moments
                if let momentChange = step.moments {
                    if momentChange.requiresSourceDuration {
                        if let duration = context.metadata?.duration, duration.isFinite, duration > 0 {
                            let approxDuration = CMTime(seconds: duration, preferredTimescale: 600)
                            do {
                                _ = try momentChange.apply(
                                    to: &simulatedMoments,
                                    timeline: simulatedGrade.timeline,
                                    sourceDuration: approxDuration
                                )
                            } catch {
                                momentSkippedReason = FailureText.loggedReason(for: error, doing: "check a workflow step’s moments")
                            }
                        } else {
                            momentSkippedReason = "Source duration unavailable during dry run; moment range update skipped."
                        }
                    } else {
                        do {
                            _ = try momentChange.apply(
                                to: &simulatedMoments,
                                timeline: simulatedGrade.timeline,
                                sourceDuration: nil
                            )
                        } catch {
                            momentSkippedReason = FailureText.loggedReason(for: error, doing: "check a workflow step’s moments")
                        }
                    }
                }
                context.grade = simulatedGrade
                if simulatedMoments != context.moments {
                    let previousKept = context.moments.moments.count(where: { $0.state == .kept })
                    let nextKept = simulatedMoments.moments.count(where: { $0.state == .kept })
                    context.moments = simulatedMoments
                    context.momentsCount = max(nextKept, context.momentsCount + (nextKept - previousKept))
                }
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: .out,
                        skippedReason: momentSkippedReason,
                        appliedGradeChange: gradesDiffer(beforeGrade, simulatedGrade)
                    ),
                    chosenPort: .out,
                    filteredOut: false,
                    error: nil
                )
            } catch {
                let reason = FailureText.loggedReason(for: error, doing: "check a workflow step")
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: nil,
                        skippedReason: reason
                    ),
                    chosenPort: nil,
                    filteredOut: false,
                    error: reason
                )
            }

        case .ifElse(let condition):
            let eval = condition.evaluate(against: context)
            let port: WorkflowPort = eval.matched ? .trueBranch : .falseBranch
            return DryRunNodeDecision(
                trace: WorkflowNodeTrace(
                    nodeID: node.id,
                    nodeKind: node.kind.tagName,
                    title: node.displayTitle,
                    chosenPort: port,
                    evaluation: eval
                ),
                chosenPort: port,
                filteredOut: false,
                error: nil
            )

        case .switchRoute(let cases):
            let routed = evaluateSwitch(cases, against: context)
            return DryRunNodeDecision(
                trace: WorkflowNodeTrace(
                    nodeID: node.id,
                    nodeKind: node.kind.tagName,
                    title: node.displayTitle,
                    chosenPort: routed.port,
                    evaluation: routed.evaluation
                ),
                chosenPort: routed.port,
                filteredOut: false,
                error: nil
            )

        case .filter(let condition):
            let eval = condition.evaluate(against: context)
            if eval.matched {
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: .out,
                        evaluation: eval
                    ),
                    chosenPort: .out,
                    filteredOut: false,
                    error: nil
                )
            } else {
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: nil,
                        evaluation: eval,
                        filteredOut: true
                    ),
                    chosenPort: nil,
                    filteredOut: true,
                    error: nil
                )
            }

        case .exportPreset(let target):
            if target.applies(toIsVideo: context.isVideo) {
                exportTargets.append(target)
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: .out,
                        exportTarget: target
                    ),
                    chosenPort: .out,
                    filteredOut: false,
                    error: nil
                )
            } else {
                let mediaLabel = context.isVideo ? "video" : "photo"
                let reason = "Skipped \(target.kind.rawValue) export preset '\(target.presetID)' for \(mediaLabel)."
                warnings.append(reason)
                return DryRunNodeDecision(
                    trace: WorkflowNodeTrace(
                        nodeID: node.id,
                        nodeKind: node.kind.tagName,
                        title: node.displayTitle,
                        chosenPort: .out,
                        skippedReason: reason
                    ),
                    chosenPort: .out,
                    filteredOut: false,
                    error: nil
                )
            }
        }
    }

    private static func evaluateSwitch(
        _ cases: [WorkflowRouteCase],
        against context: WorkflowMediaContext
    ) -> (port: WorkflowPort, evaluation: WorkflowConditionEvaluation) {
        var childEvaluations: [WorkflowConditionEvaluation] = []
        childEvaluations.reserveCapacity(cases.count)
        for (idx, routeCase) in cases.enumerated() {
            let eval = routeCase.condition.evaluate(against: context)
            childEvaluations.append(eval)
            if eval.matched {
                return (
                    .route(idx),
                    WorkflowConditionEvaluation(
                        matched: true,
                        summary: "Matched case \(idx + 1): \(routeCase.label)",
                        field: nil,
                        observedValue: routeCase.label,
                        missingValue: eval.missingValue,
                        children: childEvaluations
                    )
                )
            }
        }
        return (
            .elseBranch,
            WorkflowConditionEvaluation(
                matched: false,
                summary: "No switch case matched; routed to Else",
                field: nil,
                observedValue: "else",
                missingValue: childEvaluations.contains(where: \.missingValue),
                children: childEvaluations
            )
        )
    }

    private static func bypassedPort(for node: WorkflowNode, index: GraphIndex) -> WorkflowPort? {
        switch node.kind {
        case .ifElse:
            if index.edge(from: node.id, port: .trueBranch) != nil {
                return .trueBranch
            }
            if index.edge(from: node.id, port: .falseBranch) != nil {
                return .falseBranch
            }
            return nil
        case .switchRoute(let cases):
            if index.edge(from: node.id, port: .elseBranch) != nil {
                return .elseBranch
            }
            for routeIndex in 0..<cases.count {
                let port = WorkflowPort.route(routeIndex)
                if index.edge(from: node.id, port: port) != nil {
                    return port
                }
            }
            return nil
        default:
            return .out
        }
    }

    private static func resolveDryRunStyles(
        for workflow: AutomationWorkflow,
        availableStyles: [String: Cube]
    ) throws -> DryRunStyleResolution {
        let required = Set(workflow.allSteps.flatMap(\.styleDependenciesList))
        guard !required.isEmpty else { return DryRunStyleResolution(resolved: [:], differing: []) }
        let recorded = try workflow.recordedLUTs()
        var resolved: [String: ResolvedAutomationStyle] = [:]
        var differing: Set<String> = []
        for path in availableStyles.keys.sorted() {
            let url = URL(fileURLWithPath: path)
            guard let key = try? PortableEditRecipe.styleFingerprint(of: url),
                  required.contains(key),
                  resolved[key] == nil,
                  let cube = availableStyles[path] else { continue }
            if let expected = recorded[key], cube.lutDependencies != expected {
                differing.insert(key)
                continue
            }
            resolved[key] = ResolvedAutomationStyle(path: url.path, cube: cube)
            if resolved.count == required.count { break }
        }
        return DryRunStyleResolution(resolved: resolved, differing: differing)
    }

    private static func gradesDiffer(_ lhs: Grade, _ rhs: Grade) -> Bool {
        lhs.input != rhs.input ||
            lhs.rendering != rhs.rendering ||
            lhs.technicalLook?.id != rhs.technicalLook?.id ||
            lhs.unresolvedTechnicalStyle != rhs.unresolvedTechnicalStyle ||
            lhs.autoMode != rhs.autoMode ||
            lhs.autoBias != rhs.autoBias ||
            lhs.shotMatch != rhs.shotMatch ||
            lhs.look?.id != rhs.look?.id ||
            lhs.unresolvedCreativeStyle != rhs.unresolvedCreativeStyle ||
            lhs.strength != rhs.strength ||
            lhs.crop != rhs.crop ||
            lhs.cropRectangle != rhs.cropRectangle ||
            lhs.customCropRatio != rhs.customCropRatio ||
            lhs.cropVariants != rhs.cropVariants ||
            lhs.geometry != rhs.geometry ||
            lhs.stabilisation != rhs.stabilisation ||
            lhs.picture != rhs.picture ||
            lhs.retouch != rhs.retouch ||
            lhs.retouchOperations != rhs.retouchOperations ||
            lhs.styleLayers != rhs.styleLayers ||
            lhs.textOverlays != rhs.textOverlays ||
            lhs.timeline != rhs.timeline ||
            lhs.shotGrades != rhs.shotGrades ||
            lhs.audio != rhs.audio ||
            lhs.reelCover != rhs.reelCover
    }
}
