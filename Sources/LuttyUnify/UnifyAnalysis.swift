@preconcurrency import AVFoundation
import CoreImage
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime
import os

/// Analysis together with the plan made from it.
public struct UnifyProject: Sendable {
    public var items: [UnifyItem]
    public var soundtrack: UnifySoundtrack?
    public var plan: UnifyPlan

    public init(items: [UnifyItem], soundtrack: UnifySoundtrack?, plan: UnifyPlan) {
        self.items = items
        self.soundtrack = soundtrack
        self.plan = plan
    }
}

public extension Unify {
    /// Measure every source: size, duration, audio, brightness, capture date and audio activity.
    /// Speech activity ranges are measured only when `measuresSpeech` is true.
    static func analyze(_ sources: [UnifySource], engine: GradeEngine? = nil,
                        measuresSpeech: Bool = false,
                        cameraClocks: CameraClocks = CameraClocks(),
                        progress: (@Sendable (Double) async -> Void)? = nil) async throws -> [UnifyItem] {
        try Task.checkCancellation()
        var items: [UnifyItem] = []
        try await analyzeInOrder(sources, engine: engine ?? GradeEngine(), measuresSpeech: measuresSpeech, cameraClocks: cameraClocks) { index, result in
            let source = sources[index]
            try Task.checkCancellation()
            do {
                items.append(try result.get())
            } catch let error as CancellationError {
                throw error
            } catch {
                try Task.checkCancellation()
                throw LuttyError.message("Could not use \(source.url.lastPathComponent) in the reel. \(FailureText.loggedReason(for: error, doing: "use a file in a reel"))")
            }
            try Task.checkCancellation()
            await progress?(Double(index + 1) / Double(max(1, sources.count)))
        }
        try Task.checkCancellation()
        return items
    }

    /// Analyze the sources (and the soundtrack when Beat Sync needs it), then plan the reel.
    static func prepare(_ sources: [UnifySource], options: UnifyOptions,
                        measuresSpeech: Bool? = nil,
                        cameraClocks: CameraClocks = CameraClocks(),
                        progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyProject {
        try options.validate()
        // The render mixes any soundtrack, Beat Sync or not, so reject one it cannot mix before planning.
        if let url = options.audio.soundtrack { try await validateSoundtrack(url) }
        let soundtrackURL = options.recipe.beatSync ? options.audio.soundtrack : nil
        let share = soundtrackURL == nil ? 0.99 : 0.85
        let shouldMeasureSpeech = measuresSpeech ?? (options.audio.soundtrack != nil && options.audio.duck)
        async let pendingSoundtrack = analyzeSoundtrack(ifSet: soundtrackURL)
        let items = try await analyze(sources, measuresSpeech: shouldMeasureSpeech, cameraClocks: cameraClocks) { await progress?($0 * share) }
        let soundtrack = try await pendingSoundtrack
        try Task.checkCancellation()
        let plan = try plan(items: items, options: options, soundtrack: soundtrack)
        await progress?(1)
        try Task.checkCancellation()
        return UnifyProject(items: items, soundtrack: soundtrack, plan: plan)
    }

    /// Analyze every readable source, collecting per-file read errors into `plan.itemIssues`
    /// instead of failing the entire reel (UX-292). Throws only if options or the soundtrack are
    /// invalid, or if zero readable items remain.
    static func prepareCollectingIssues(
        _ sources: [UnifySource],
        options: UnifyOptions,
        engine: GradeEngine = GradeEngine(),
        initialIssues: [UnifyPlan.ItemIssue] = [],
        measuresSpeech: Bool? = nil,
        cameraClocks: CameraClocks = CameraClocks(),
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> UnifyProject {
        try Task.checkCancellation()
        try options.validate()
        // The render mixes any soundtrack, Beat Sync or not, so reject one it cannot mix before planning.
        if let url = options.audio.soundtrack { try await validateSoundtrack(url) }
        let soundtrackURL = options.recipe.beatSync ? options.audio.soundtrack : nil
        let share = soundtrackURL == nil ? 0.99 : 0.85
        let shouldMeasureSpeech = measuresSpeech ?? (options.audio.soundtrack != nil && options.audio.duck)

        var items: [UnifyItem] = []
        var healthyIndices: [Int] = []
        var itemIssues = initialIssues
        var seenFailedPaths: Set<String> = []
        async let pendingSoundtrack = analyzeSoundtrack(ifSet: soundtrackURL)
        try await analyzeInOrder(sources, engine: engine, measuresSpeech: shouldMeasureSpeech, cameraClocks: cameraClocks) { index, result in
            let source = sources[index]
            try Task.checkCancellation()
            do {
                items.append(try result.get())
                healthyIndices.append(index)
            } catch let error as CancellationError {
                throw error
            } catch {
                try Task.checkCancellation()
                if seenFailedPaths.insert(source.url.standardizedFileURL.path).inserted {
                    itemIssues.append(UnifyPlan.ItemIssue(
                        file: source.url.lastPathComponent,
                        readError: FailureText.loggedReason(for: error, doing: "use a file in a reel")
                    ))
                }
            }
            try Task.checkCancellation()
            await progress?(Double(index + 1) / Double(max(1, sources.count)) * share)
        }
        try Task.checkCancellation()
        guard !items.isEmpty else {
            if let first = itemIssues.first {
                throw LuttyError.message("Could not use \(first.file) in the reel. \(first.readError)")
            }
            throw LuttyError.message("Add at least one photo or video to make a reel.")
        }

        let soundtrack = try await pendingSoundtrack
        try Task.checkCancellation()
        var effectiveOptions = options
        if let existingIDs = options.shotIDs, existingIDs.count == sources.count {
            effectiveOptions.shotIDs = healthyIndices.map { existingIDs[$0] }
        }
        let plan = try plan(items: items, options: effectiveOptions, soundtrack: soundtrack, itemIssues: itemIssues)
        await progress?(1)
        try Task.checkCancellation()
        return UnifyProject(items: items, soundtrack: soundtrack, plan: plan)
    }

    /// How many of `sources` to measure at once. Each developed RAW needs hundreds of megabytes.
    package static func analysisWidth(for sources: [UnifySource]) -> Int {
        sources.contains { $0.url.pathExtension.lowercased() == "arw" } ? 2 : 3
    }

    /// Measures a few sources at a time and hands over each index and result in source order, on the caller's task.
    /// An error `consume` throws stops the rest.
    private static func analyzeInOrder(_ sources: [UnifySource], engine: GradeEngine,
                                       measuresSpeech: Bool,
                                       cameraClocks: CameraClocks,
                                       consume: (Int, Result<UnifyItem, any Error>) async throws -> Void) async throws {
        let next = OSAllocatedUnfairLock(initialState: 0)
        try await withOrderedAnalysis(limit: analysisWidth(for: sources), read: { () -> Int? in
            next.withLock { next in
                guard next < sources.count else { return nil }
                defer { next += 1 }
                return next
            }
        }, analyse: { index -> (Int, Result<UnifyItem, any Error>) in
            do {
                return (index, .success(try await analyze(sources[index], engine: engine, measuresSpeech: measuresSpeech, cameraClocks: cameraClocks)))
            } catch {
                return (index, .failure(error))
            }
        }, consume: { analyzed in
            try await consume(analyzed.0, analyzed.1)
            return true
        })
    }

    private static func analyzeSoundtrack(ifSet url: URL?) async throws -> UnifySoundtrack? {
        guard let url else { return nil }
        return try await analyzeSoundtrack(url)
    }

    private static func analyze(_ source: UnifySource, engine: GradeEngine,
                                measuresSpeech: Bool,
                                cameraClocks: CameraClocks) async throws -> UnifyItem {
        let url = source.url
        let hasEdits = source.grade.unifyHasEdits(for: url)
        if GradeEngine.isStill(url) {
            let grade = try await engine.preparedGrade(for: url, with: source.grade.unifyBase)
            let (size, proxy, properties) = try stillProxy(url, lensCorrection: grade.geometry.rawLensCorrection,
                                                           input: grade.input, engine: engine)
            let crop = grade.cropBounds(in: CGRect(origin: .zero, size: size))
            let luma = engine.unifyMeanLuma(engine.render(proxy, with: grade, includeText: false)) ?? 0.45
            let fallbackDate = stillDate(url, properties: properties)
            let metadata = try? await MediaMetadataReader.read(url)
            let date = cameraClocks.correctedCaptureDate(for: metadata) ?? fallbackDate
            return UnifyItem(url: url, kind: .photo, width: Int(crop.width), height: Int(crop.height),
                             meanLuma: luma, captureDate: date, hasEdits: hasEdits)
        }
        guard GradeEngine.isVideo(url) else {
            throw LuttyError.message("This is not a supported photo or video.")
        }
        return try await analyzeClip(source, hasEdits: hasEdits, engine: engine,
                                     measuresSpeech: measuresSpeech, cameraClocks: cameraClocks,
                                     on: MediaReaderQueue("unify.analysis"))
    }

    private static func analyzeClip(_ source: UnifySource, hasEdits: Bool, engine: GradeEngine,
                                    measuresSpeech: Bool,
                                    cameraClocks: CameraClocks,
                                    on queue: isolated MediaReaderQueue) async throws -> UnifyItem {
        let url = source.url
        let clip = try await UnifyClip(url, timeline: source.grade.timeline)
        let grade = try await engine.preparedGrade(for: url, with: source.grade.unifyBase)
        var lumas: [Double] = []
        for fraction in [0.15, 0.5, 0.85] {
            try Task.checkCancellation()
            if let frame = try clip.frame(at: clip.duration * fraction, input: grade.input, engine: engine, on: queue),
               let luma = engine.unifyMeanLuma(engine.render(frame, with: grade, includeText: false)) {
                lumas.append(luma)
            }
        }
        guard !lumas.isEmpty else { throw LuttyError.message("No video frames were decoded.") }
        let crop = grade.cropBounds(in: clip.bounds)
        let hasAudio = !clip.audio.isEmpty && !source.grade.audio.silencesTrack
        let activity = hasAudio ? try activityEnvelope(clip, on: queue) : nil
        let speechRanges: [SpeechActivityRange]?
        if hasAudio && measuresSpeech {
            speechRanges = try await measuredSpeechRanges(for: source)
        } else {
            speechRanges = nil
        }
        let knownMoments = await knownMoments(for: source, duration: clip.duration)
        let metadata = try? await MediaMetadataReader.read(url)
        let date: Date?
        if let captureDate = cameraClocks.correctedCaptureDate(for: metadata) {
            date = captureDate
        } else {
            date = await videoDate(clip.original, url: url)
        }
        return UnifyItem(url: url, kind: .clip, width: Int(crop.width), height: Int(crop.height),
                         duration: clip.duration, fps: clip.fps, hasAudio: hasAudio,
                         meanLuma: lumas.reduce(0, +) / Double(lumas.count),
                         captureDate: date, hasEdits: hasEdits,
                         activity: activity, speechRanges: speechRanges, knownMoments: knownMoments)
    }

    /// Known Moments on a clip's edited timeline from saved Moments, cached Moment analysis, and camera shot marks.
    /// Never starts a Moment analysis.
    package static func knownMoments(for source: UnifySource, duration: Double) async -> [UnifyKnownMoment] {
        guard duration.isFinite, duration > 0,
              let time = await UnifyEditedTime.of(source.url, timeline: source.grade.timeline, duration: duration) else {
            return []
        }
        let cached = MomentAnalyzer.cachedResult(
            for: source.url,
            committed: source.moments,
            timeline: source.grade.timeline,
            inputProfile: source.grade.input
        )
        let suggested = cached?.suggested ?? ShotMarkMoments.suggestions(for: source.url, timeline: source.grade.timeline)
        var saved: [UnifyKnownMoment] = []
        var auto: [UnifyKnownMoment] = []
        for moment in ClipMoments.resolve(committed: source.moments, suggested: suggested) {
            let ranges = time.ranges(from: moment.sourceStart, to: moment.sourceEnd)
            let score = moment.score.isFinite ? moment.score : 0.5
            switch moment.state {
            case .kept:
                for range in ranges where range.upperBound - range.lowerBound >= 0.4 {
                    saved.append(UnifyKnownMoment(start: range.lowerBound, end: range.upperBound, isSaved: true, score: score))
                }
            case .suggested:
                for range in ranges where range.upperBound - range.lowerBound >= 0.4 {
                    auto.append(UnifyKnownMoment(start: range.lowerBound, end: range.upperBound, isSaved: false, score: score))
                }
            case .dismissed:
                break
            }
        }
        saved.sort { lhs, rhs in
            let leftLen = lhs.end - lhs.start
            let rightLen = rhs.end - rhs.start
            if abs(leftLen - rightLen) > 1e-6 { return leftLen > rightLen }
            return lhs.start < rhs.start
        }
        auto.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-6 { return lhs.score > rhs.score }
            let leftLen = lhs.end - lhs.start
            let rightLen = rhs.end - rhs.start
            if abs(leftLen - rightLen) > 1e-6 { return leftLen > rightLen }
            return lhs.start < rhs.start
        }
        var ordered: [UnifyKnownMoment] = []
        for candidate in saved + auto {
            let overlapsExisting = ordered.contains { existing in
                let overlap = min(existing.end, candidate.end) - max(existing.start, candidate.start)
                let shortest = min(existing.end - existing.start, candidate.end - candidate.start)
                return shortest > 0 && overlap > shortest * 0.5
            }
            if !overlapsExisting { ordered.append(candidate) }
        }
        return ordered
    }

    /// Speech-active ranges on the clip's edited timeline via Match Audio's cached profiler,
    /// or nil when speech cannot be measured so ducking falls back to clip-presence behaviour.
    package static func measuredSpeechRanges(for source: UnifySource) async throws -> [SpeechActivityRange]? {
        do {
            let result = try await AudioMatchProfiler.profile(
                url: source.url,
                timeline: source.grade.timeline,
                useCache: true
            )
            return result.profile.speechRanges
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    /// Oriented full size, a small oriented proxy and, unless RAW, the metadata of a still.
    private static func stillProxy(_ url: URL, lensCorrection: Bool, input: InputProfile,
                                   engine: GradeEngine) throws -> (CGSize, CIImage, [CFString: Any]?) {
        if url.pathExtension.lowercased() == "arw" {
            let size = try engine.openStill(url, lensCorrection: lensCorrection).extent.size
            return (size, try engine.openStill(url, preview: true, lensCorrection: lensCorrection, input: input), nil)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 384,
              ] as CFDictionary) else {
            throw LuttyError.message("macOS could not decode this image.")
        }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        let size = orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        return (size, CIImage(cgImage: thumbnail), properties)
    }

    private static func stillProperties(_ url: URL) -> [CFString: Any]? {
        CGImageSourceCreateWithURL(url as CFURL, nil)
            .flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] }
    }

    private static func stillDate(_ url: URL, properties: [CFString: Any]?) -> Date? {
        if let properties = properties ?? stillProperties(url) {
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
            let text = exif?[kCGImagePropertyExifDateTimeOriginal] as? String
                ?? exif?[kCGImagePropertyExifDateTimeDigitized] as? String
                ?? tiff?[kCGImagePropertyTIFFDateTime] as? String
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            if let text, let date = formatter.date(from: text) { return date }
        }
        return fileDate(url)
    }

    private static func videoDate(_ asset: AVURLAsset, url: URL) async -> Date? {
        if let item = try? await asset.load(.creationDate) {
            if let date = try? await item.load(.dateValue) { return date }
            if let text = try? await item.load(.stringValue), let date = ISO8601DateFormatter().date(from: text) {
                return date
            }
        }
        return fileDate(url)
    }

    private static func fileDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.creationDateKey]).creationDate
    }

    /// RMS per 50 ms bin across the clip's edited timeline, from the sound tracks the reel plays, mixed to mono.
    private static func activityEnvelope(_ clip: UnifyClip, on queue: isolated MediaReaderQueue) throws -> UnifyActivity? {
        let binSeconds = 0.05
        let rate = 16_000.0
        let perBin = Int(rate * binSeconds)
        let count = max(1, Int((clip.duration / binSeconds).rounded(.up)))
        var energy = [Double](repeating: 0, count: count)
        var samples = [Int](repeating: 0, count: count)
        let range = CMTimeRange(start: .zero, duration: CMTime(seconds: clip.duration, preferredTimescale: 1_000_000_000))
        let reader = try UnifyPCMStream(asset: clip.asset, tracks: clip.audio, rate: rate, channels: 1, timeRange: range)
        while let chunk = try autoreleasepool(invoking: { try reader.next() }) {
            try Task.checkCancellation()
            let first = Int((chunk.start * rate).rounded())
            var offset = 0
            while offset < chunk.samples.count {
                let bin = (first + offset) / perBin
                let end = min(chunk.samples.count, (bin + 1) * perBin - first)
                defer { offset = end }
                guard bin >= 0, bin < count else { continue }
                var sum = energy[bin]
                for value in chunk.samples[offset..<end] where value.isFinite {
                    sum += Double(value * value)
                    samples[bin] += 1
                }
                energy[bin] = sum
            }
        }
        let levels = zip(energy, samples).map { $1 > 0 ? Float(sqrt($0 / Double($1))) : 0 }
        return UnifyActivity(binSeconds: binSeconds, levels: levels)
    }
}
