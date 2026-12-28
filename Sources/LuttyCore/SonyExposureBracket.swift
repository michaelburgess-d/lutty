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
    public static func suggestions(in items: [MediaGrouping.Item]) -> [Self] {
        let raws = items.filter {
            $0.url.pathExtension.lowercased() == "arw" && !VirtualCopyKey.isCopy($0.url.path)
        }
        var results: [Self] = []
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
                          abs(b.timeIntervalSince(a)) > 2 else { continue }
                }
                if let bracket = match(ordered[start..<end]) { results.append(bracket) }
                start = end
            }
        }
        return results.sorted { $0.reference.url.path < $1.reference.url.path }
    }

    private static func match(_ run: ArraySlice<MediaGrouping.Item>) -> Self? {
        guard run.count == 3, let first = run.first, let base = first.metadata,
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
                  let date = facts.captureDate, date >= previous, date.timeIntervalSince(start) <= 2,
                  let seconds = facts.shutterSeconds, seconds.isFinite, seconds > 0 else { return nil }
            frames.append(Frame(url: item.url, shutterSeconds: seconds))
            previous = date
        }

        frames.sort { $0.shutterSeconds < $1.shutterSeconds }
        // Nominal shutter speeds round, e.g. 1/500, 1/125, 1/30.
        for (a, b) in zip(frames, frames.dropFirst()) {
            guard abs(log2(b.shutterSeconds / a.shutterSeconds) - 2) <= 0.12 else { return nil }
        }
        return Self(short: frames[0], reference: frames[1], long: frames[2])
    }
}
