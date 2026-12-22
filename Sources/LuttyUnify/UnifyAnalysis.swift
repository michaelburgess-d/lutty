@preconcurrency import AVFoundation
import CoreImage
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

/// Analysis together with the plan made from it.
public struct UnifyProject: Sendable {
    public var items: [UnifyItem]
    public var soundtrack: UnifySoundtrack?
    public var plan: UnifyPlan
}

public extension Unify {
    /// Measure every source: size, duration, audio, brightness, capture date and audio activity.
    static func analyze(_ sources: [UnifySource],
                        progress: (@Sendable (Double) async -> Void)? = nil) async throws -> [UnifyItem] {
        try Task.checkCancellation()
        let engine = GradeEngine()
        var items: [UnifyItem] = []
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            do {
                items.append(try await analyze(source, engine: engine))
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
                        progress: (@Sendable (Double) async -> Void)? = nil) async throws -> UnifyProject {
        try options.validate()
        // The render mixes any soundtrack, Beat Sync or not, so reject one it cannot mix before planning.
        if let url = options.audio.soundtrack { try await validateSoundtrack(url) }
        let soundtrackURL = options.recipe.beatSync ? options.audio.soundtrack : nil
        let share = soundtrackURL == nil ? 0.99 : 0.85
        let items = try await analyze(sources) { await progress?($0 * share) }
        var soundtrack: UnifySoundtrack?
        if let soundtrackURL { soundtrack = try await analyzeSoundtrack(soundtrackURL) }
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
        progress: (@Sendable (Double) async -> Void)? = nil
    ) async throws -> UnifyProject {
        try Task.checkCancellation()
        try options.validate()
        // The render mixes any soundtrack, Beat Sync or not, so reject one it cannot mix before planning.
        if let url = options.audio.soundtrack { try await validateSoundtrack(url) }
        let soundtrackURL = options.recipe.beatSync ? options.audio.soundtrack : nil
        let share = soundtrackURL == nil ? 0.99 : 0.85

        var items: [UnifyItem] = []
        var itemIssues = initialIssues
        for (index, source) in sources.enumerated() {
            try Task.checkCancellation()
            do {
                items.append(try await analyze(source, engine: engine))
            } catch let error as CancellationError {
                throw error
            } catch {
                try Task.checkCancellation()
                itemIssues.append(UnifyPlan.ItemIssue(
                    file: source.url.lastPathComponent,
                    readError: FailureText.loggedReason(for: error, doing: "use a file in a reel")
                ))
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

        var soundtrack: UnifySoundtrack?
        if let soundtrackURL { soundtrack = try await analyzeSoundtrack(soundtrackURL) }
        try Task.checkCancellation()
        let plan = try plan(items: items, options: options, soundtrack: soundtrack, itemIssues: itemIssues)
        await progress?(1)
        try Task.checkCancellation()
        return UnifyProject(items: items, soundtrack: soundtrack, plan: plan)
    }

    private static func analyze(_ source: UnifySource, engine: GradeEngine) async throws -> UnifyItem {
        let url = source.url
        let hasEdits = source.grade.unifyHasEdits(for: url)
        if GradeEngine.isStill(url) {
            let grade = try await engine.preparedGrade(for: url, with: source.grade.unifyBase)
            let (size, proxy) = try stillProxy(url, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input,
                                               engine: engine)
            let crop = grade.cropBounds(in: CGRect(origin: .zero, size: size))
            let luma = engine.unifyMeanLuma(engine.render(proxy, with: grade, includeText: false)) ?? 0.45
            return UnifyItem(url: url, kind: .photo, width: Int(crop.width), height: Int(crop.height),
                             meanLuma: luma, captureDate: stillDate(url), hasEdits: hasEdits)
        }
        guard GradeEngine.isVideo(url) else {
            throw LuttyError.message("This is not a supported photo or video.")
        }
        return try await analyzeClip(source, hasEdits: hasEdits, engine: engine, on: MediaReaderQueue("unify.analysis"))
    }

    private static func analyzeClip(_ source: UnifySource, hasEdits: Bool, engine: GradeEngine,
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
        return UnifyItem(url: url, kind: .clip, width: Int(crop.width), height: Int(crop.height),
                         duration: clip.duration, fps: clip.fps, hasAudio: hasAudio,
                         meanLuma: lumas.reduce(0, +) / Double(lumas.count),
                         captureDate: await videoDate(clip.original, url: url), hasEdits: hasEdits, activity: activity)
    }

    /// Oriented full size and a small oriented proxy of a still.
    private static func stillProxy(_ url: URL, lensCorrection: Bool, input: InputProfile,
                                   engine: GradeEngine) throws -> (CGSize, CIImage) {
        if url.pathExtension.lowercased() == "arw" {
            let size = try engine.openStill(url, lensCorrection: lensCorrection).extent.size
            return (size, try engine.openStill(url, preview: true, lensCorrection: lensCorrection, input: input))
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
        return (size, CIImage(cgImage: thumbnail))
    }

    private static func stillDate(_ url: URL) -> Date? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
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

    /// RMS per 50 ms bin across the clip's edited timeline, from every audio track mixed to mono.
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
            for (offset, value) in chunk.samples.enumerated() {
                let bin = (first + offset) / perBin
                guard bin >= 0, bin < count, value.isFinite else { continue }
                energy[bin] += Double(value * value)
                samples[bin] += 1
            }
        }
        let levels = zip(energy, samples).map { $1 > 0 ? Float(sqrt($0 / Double($1))) : 0 }
        return UnifyActivity(binSeconds: binSeconds, levels: levels)
    }
}
