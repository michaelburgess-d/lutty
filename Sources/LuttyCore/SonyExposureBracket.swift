import Foundation
import LuttyFoundation

/// A suggestion only. Each frame still refers to its original in the import.
public struct SonyExposureBracket: Sendable {
    public struct Frame: Sendable {
        public let url: URL
        public let shutterSeconds: Double
    }

    public let short: Frame
    public let reference: Frame
    public let long: Frame

    /// Inspect the full import before filtering by marks or visual similarity. An exposure
    /// change can split a visual stack, and a selection can hide an extra exposure.
    public static func suggestions(in items: [MediaGrouping.Item], verifiedCapture: Bool = false) -> [Self] {
        runs(in: items, verifiedCapture: verifiedCapture, count: 3...3).compactMap { bracket($0.frames) }
            .sorted { $0.reference.url.path < $1.reference.url.path }
    }

    /// Inspect the full import. Keep originals in capture order, using the Sony
    /// counter to resolve ties when the camera only records whole seconds.
    package static func cleanBursts(in items: [MediaGrouping.Item], verifiedCapture: Bool = false) -> [[SonyExposureBracket.Frame]] {
        runs(in: items, verifiedCapture: verifiedCapture, count: 3...8).filter { run in
            run.frames.dropFirst().allSatisfy { $0.shutterSeconds == run.frames[0].shutterSeconds }
        }.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            return $0.frames[0].url.path < $1.frames[0].url.path
        }.map(\.frames)
    }

    // Require a repeated short exposure and a distinct, longer exposure.
    // A single pair could simply be an incomplete HDR bracket.
    package static func nightBursts(in items: [MediaGrouping.Item], verifiedCapture: Bool = false) -> [[Frame]] {
        runs(in: items, verifiedCapture: verifiedCapture, count: 3...8).compactMap { run in
            let times = Set(run.frames.map(\.shutterSeconds)).sorted()
            guard times.count == 2, (2...8).contains(times[1] / times[0]),
                  run.frames.filter({ $0.shutterSeconds == times[0] }).count >= 2 else { return nil }
            return run.frames
        }
    }

    private struct Run {
        let start: Date
        let frames: [Frame]
    }

    private static func runs(in items: [MediaGrouping.Item], verifiedCapture: Bool, count: ClosedRange<Int>) -> [Run] {
        // A completed tethered sequence has a verified frame count. Serial
        // shutter commands can take longer than a continuous card burst.
        let window: TimeInterval = verifiedCapture ? 120 : 2
        let raws = items.filter {
            $0.url.pathExtension.lowercased() == "arw" && !VirtualCopyKey.isCopy($0.url.path)
        }
        var results: [Run] = []
        for folder in Dictionary(grouping: raws, by: { $0.url.deletingLastPathComponent() }).values {
            // Whole-second EXIF times can tie. Keep every nearby RAW in the run, even
            // one missing settings, so a longer burst never yields a plausible subset.
            let ordered = folder.sorted {
                $0.url.lastPathComponent.uppercased() < $1.url.lastPathComponent.uppercased()
            }
            var start = 0
            for end in 1...ordered.count {
                if end < ordered.count {
                    guard let a = ordered[end - 1].metadata?.captureDate,
                          let b = ordered[end].metadata?.captureDate,
                          abs(b.timeIntervalSince(a)) > window else { continue }
                }
                if count.contains(end - start), let run = match(ordered[start..<end], window: window) {
                    results.append(run)
                }
                start = end
            }
        }
        return results
    }

    private static func match(_ run: ArraySlice<MediaGrouping.Item>, window: TimeInterval) -> Run? {
        guard let first = run.first, let base = first.metadata,
              base.make?.uppercased() == "SONY", let model = base.model, !model.isEmpty,
              let lens = base.lens, !lens.isEmpty, let size = base.pixelSize,
              size.width > 0, size.height > 0, let start = base.captureDate,
              start.timeIntervalSinceReferenceDate.isFinite,
              let iso = base.iso, iso.isFinite, iso > 0,
              let aperture = base.aperture, aperture.isFinite, aperture > 0,
              let focal = base.focalLength, focal.isFinite, focal > 0 else { return nil }

        // Sony card names have a four-character prefix and a four-digit counter.
        // Don't infer a missing shot across a numbering gap, rename or counter rollover.
        let stem = first.url.deletingPathExtension().lastPathComponent.uppercased()
        let digits = stem.suffix(4)
        guard let number = Int(digits) else { return nil }
        var frames: [Frame] = []
        var previous = start
        for (index, item) in run.enumerated() {
            let name = item.url.deletingPathExtension().lastPathComponent.uppercased()
            guard name.count == 8, name.prefix(4) == stem.prefix(4),
                  name.suffix(4).allSatisfy({ $0.isASCII && $0.isNumber }),
                  Int(name.suffix(4)) == number + index,
                  let facts = item.metadata, facts.make?.uppercased() == "SONY",
                  facts.model == model, facts.lens == lens, facts.pixelSize == size,
                  facts.iso == iso, facts.aperture == aperture, facts.focalLength == focal,
                  facts.utcOffsetSeconds == base.utcOffsetSeconds,
                  let date = facts.captureDate, date >= previous, date.timeIntervalSince(start) <= window,
                  let seconds = facts.shutterSeconds, seconds.isFinite, seconds > 0 else { return nil }
            frames.append(Frame(url: item.url, shutterSeconds: seconds))
            previous = date
        }

        return Run(start: start, frames: frames)
    }

    private static func bracket(_ input: [Frame]) -> Self? {
        let frames = input.sorted { $0.shutterSeconds < $1.shutterSeconds }
        // Nominal shutter speeds round, e.g. 1/500, 1/125, 1/30.
        for (a, b) in zip(frames, frames.dropFirst()) {
            guard abs(log2(b.shutterSeconds / a.shutterSeconds) - 2) <= 0.12 else { return nil }
        }
        return Self(short: frames[0], reference: frames[1], long: frames[2])
    }
}
