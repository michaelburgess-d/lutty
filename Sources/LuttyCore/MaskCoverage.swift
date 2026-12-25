import CoreMedia
import Foundation

/// Where an edit shows frames in which a tracked mask picks nothing out, so its layer isn't applied.
package struct MaskCoverage {
    /// In seconds of the edited clip. Anything shorter than `shortest` is left out.
    package private(set) var missing: [DeliveryRange] = []
    /// Nothing is found in any frame the edit shows.
    package private(set) var isEmpty = false

    /// A shorter gap is hard to see, and one dropped frame isn't worth a warning.
    private static let shortest = 0.2
    private static let maximumSamples = 40_000.0

    /// - Parameter countsUntracked: a frame nobody has tracked yet counts as one where nothing is found.
    package init(track: MaskTrackHandle, config: SmartMaskConfig, timeline: TimelineEdits, duration: Double,
                 countsUntracked: Bool = true) {
        guard duration.isFinite, duration > 0 else { return }
        let map = timeline.timeMap(sourceDuration: CMTime(seconds: duration, preferredTimescale: TimelineEdits.timeScale))
        let excluded = Set(config.excludedSegments)
        let unmasked = Set(map.segments.filter { excluded.contains($0.id) || excluded.contains($0.sectionID) }.map(\.id))
        let length = map.editedDuration.seconds
        let step = max(track.nominalFrameDuration, 1.0 / 120, length / Self.maximumSamples)
        var known: [Int: Bool] = [:]
        var finds = false
        var shows = false
        var start: Double?
        func finish(at end: Double) {
            if let start, end - start >= Self.shortest - step / 2 { missing.append(DeliveryRange(start: start, end: end)) }
            start = nil
        }
        // The middle of each frame, so that rounding can't pick the shot before or after.
        for index in 0..<max(1, Int((length / step).rounded())) {
            let time = Double(index) * step
            // Both shots of a transition are on show, and either can lose its mask.
            let shown = map.samples(atEditedTime: CMTime(
                seconds: min(time + step / 2, length), preferredTimescale: TimelineEdits.timeScale
            )).filter { $0.kind != .gap && !unmasked.contains($0.segmentID) }
            let isBlank = shown.contains {
                (countsUntracked || track.covers(sourceSeconds: $0.sourceTime.seconds))
                    && track.isBlank(atSourceTime: $0.sourceTime, known: &known)
            }
            if !shown.isEmpty { shows = true }
            if !shown.isEmpty, !isBlank { finds = true }
            if isBlank { start = start ?? time } else { finish(at: time) }
        }
        finish(at: length)
        isEmpty = shows && !finds
    }

    /// Says when the layer isn't applied, or nil when it always is.
    func warning(layer: Int, kind: SmartMaskKind) -> String? {
        guard !missing.isEmpty, !isEmpty else { return nil }
        var parts = missing.prefix(3).map { "from \(DeliveryFormatting.timecode($0.start)) to \(DeliveryFormatting.timecode($0.end))" }
        if missing.count > parts.count { parts.append("in \(missing.count - parts.count) more places") }
        return "Layer \(layer) \(kind.title) mask finds no \(kind.rawValue) \(parts.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))); "
            + "the layer is not applied there."
    }
}
