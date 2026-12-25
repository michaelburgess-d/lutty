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

    /// A frame that nobody has tracked yet is unknown, so it counts neither way.
    /// - Parameters:
    ///   - lost: where a followed object is known to be lost, in seconds of the source.
    ///   - shown: when the layer is on, in seconds of the edited clip.
    package init(track: MaskTrackHandle, excluded: [UUID], lost: [MaskTrackRange] = [],
                 shown: (start: Double?, end: Double?) = (nil, nil), timeline: TimelineEdits, duration: Double) {
        guard duration.isFinite, duration > 0 else { return }
        let map = timeline.timeMap(sourceDuration: CMTime(seconds: duration, preferredTimescale: TimelineEdits.timeScale))
        let unmasked = Set(map.segments.filter { excluded.contains($0.id) || excluded.contains($0.sectionID) }.map(\.id))
        let length = map.editedDuration.seconds
        let step = max(track.nominalFrameDuration, 1.0 / 120, length / Self.maximumSamples)
        let lostTolerance = max(1e-3, 1.5 * track.nominalFrameDuration)
        var known: [Int: Bool] = [:]
        var finds = false
        var isKnown = false
        var start: Double?
        func finish(at end: Double) {
            if let start, end - start >= Self.shortest - step / 2 { missing.append(DeliveryRange(start: start, end: end)) }
            start = nil
        }
        for index in 0..<max(1, Int((length / step - 1e-6).rounded(.up))) {
            if Task.isCancelled { return }
            let time = Double(index) * step
            // The middle of each frame, so that rounding can't pick the shot before or after.
            let middle = (time + min(time + step, length)) / 2
            var isBlank = false
            if middle >= shown.start ?? 0, middle < shown.end ?? .infinity {
                // Both shots of a transition are on show, and either can lose its mask.
                for sample in map.samples(atEditedTime: CMTime(seconds: middle, preferredTimescale: TimelineEdits.timeScale))
                where sample.kind != .gap && !unmasked.contains(sample.segmentID) {
                    let isLost = lost.contains { $0.contains(sample.sourceTime.seconds, tolerance: lostTolerance) }
                    guard let found = track.findsAnything(atSourceTime: sample.sourceTime, known: &known)
                        ?? (isLost ? false : nil) else { continue }
                    isKnown = true
                    if found { finds = true } else { isBlank = true }
                }
            }
            if isBlank { start = start ?? time } else { finish(at: time) }
        }
        finish(at: length)
        isEmpty = isKnown && !finds
    }

    /// Checks `layer` in every frame the edit shows. Nil when gaps in its mask change nothing.
    package init?(layer: StyleLayerDecision, track: MaskTrackHandle, lost: [MaskTrackRange], timeline: TimelineEdits,
                  duration: Double) {
        guard layer.needsMaskInEveryFrame, let config = layer.smartMask else { return nil }
        self.init(track: track, excluded: config.excludedSegments, lost: lost,
                  shown: (layer.startTime, layer.endTime), timeline: timeline, duration: duration)
    }

    /// Says when the layer isn't applied, or nil when it always is.
    func warning(layer: Int, kind: SmartMaskKind) -> String? {
        if isEmpty { return Self.emptyWarning(layer: layer, kind: kind) }
        guard !missing.isEmpty else { return nil }
        var parts = missing.prefix(3).map { "from \(DeliveryFormatting.timecode($0.start)) to \(DeliveryFormatting.timecode($0.end))" }
        let more = missing.count - parts.count
        if more > 0 { parts.append("in \(more) more \(more == 1 ? "place" : "places")") }
        return "Layer \(layer) \(kind.title) mask finds \(kind.nothingFound) \(parts.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))); "
            + "the layer is not applied there."
    }

    static func emptyWarning(layer: Int, kind: SmartMaskKind) -> String {
        "Layer \(layer) \(kind.title) mask found \(kind.nothingFound); the layer is not applied."
    }
}

extension SmartMaskKind {
    /// What a mask of this kind finds in a frame without its subject, such as "no person".
    package var nothingFound: String { self == .click ? "nothing" : "no \(rawValue)" }
}

extension StyleLayerDecision {
    /// Brushwork still shows in a frame where the mask finds nothing. An inverted mask with any strokes covers the rest of
    /// the frame. Strokes that only erase leave nothing.
    var strokesFillEmptyMask: Bool {
        guard !strokes.isEmpty, let config = smartMask, config.kind != .object else { return false }
        return config.refinement.invert || strokes.contains { !$0.erases }
    }

    /// The layer changes the picture, and only where its smart mask finds something.
    package var needsMaskInEveryFrame: Bool {
        enabled && mask == .smart && hasActiveContent && PictureAdjustments.clamp(strength, to: 0...1) > 0
            && smartMask?.kind.isSupported == true && !strokesFillEmptyMask
    }
}

extension TimelineTimeMap {
    /// The part of the source each shot shows, including the footage beyond the cut that a transition uses.
    /// When `pictureRange` is given, each span is clipped to where the video track actually has picture frames.
    package func shownSourceRanges(
        excluding excluded: [UUID],
        within pictureRange: MaskTrackRange? = nil
    ) -> [MaskTrackRange] {
        segments.filter { !$0.isGap && !excluded.contains($0.id) && !excluded.contains($0.sectionID) }.compactMap { segment in
            if segment.isFreeze {
                if let pictureRange, !pictureRange.contains(segment.sourceStart, tolerance: 1e-4) { return nil }
                return MaskTrackRange(start: segment.sourceStart, end: segment.sourceStart)
            }
            var start = min(segment.sourceStart, segment.sourceEnd)
            var end = max(segment.sourceStart, segment.sourceEnd)
            for transition in transitions where transition.effectiveDuration > 1e-3 {
                let edge: Double
                if transition.incomingSectionID == segment.id {
                    edge = transition.windowStartEditedTime + 1e-4
                } else if transition.outgoingSectionID == segment.id {
                    edge = transition.windowEndEditedTime - 1e-4
                } else { continue }
                for sample in samples(atEditedTime: CMTime(seconds: edge, preferredTimescale: TimelineEdits.timeScale))
                where sample.segmentID == segment.id {
                    start = min(start, sample.sourceTime.seconds)
                    end = max(end, sample.sourceTime.seconds)
                }
            }
            if let pictureRange {
                start = max(start, pictureRange.start)
                end = min(end, pictureRange.end)
                guard start <= end + 1e-6 else { return nil }
                end = max(start, end)
            }
            return MaskTrackRange(start: start, end: end)
        }
    }
}
