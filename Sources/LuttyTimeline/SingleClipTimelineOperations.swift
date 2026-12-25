import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation

// MARK: - Shared Shot & Freeze Display Formatter (UX-083, O-2)

/// Single shared display-name formatter for single-clip timeline pieces (`UX-083`, decision `O-2`).
///
/// Enforces one user-facing noun — **Shot** — across the timeline lane, accessibility tree,
/// context menus, popovers, History entries, and status confirmations, while keeping **Freeze**
/// as its own unnumbered kind so a freeze never consumes or duplicates a shot number.
public enum SingleClipShotNaming {
    private static let posix = Locale(identifier: "en_US_POSIX")

    /// Maps each playing `.clip` segment's `sectionID` to its 1-based sequential shot number.
    /// Freezes and gaps never receive a shot number.
    public static func shotNumbers(in segments: [TimelineSegment]) -> [UUID: Int] {
        var result: [UUID: Int] = [:]
        var next = 0
        for segment in segments where segment.kind == .clip {
            if result[segment.sectionID] == nil {
                next += 1
                result[segment.sectionID] = next
            }
        }
        return result
    }

    /// 1-based shot number for `segment` when it is a `.clip`; `nil` for freezes and gaps.
    public static func shotNumber(for segment: TimelineSegment, in segments: [TimelineSegment]) -> Int? {
        guard segment.kind == .clip else { return nil }
        return shotNumbers(in: segments)[segment.sectionID]
    }

    /// The shot number immediately preceding `segment` (used to name freezes as `"after Shot 3"`).
    public static func precedingShotNumber(for segment: TimelineSegment, in segments: [TimelineSegment]) -> Int? {
        let numbers = shotNumbers(in: segments)
        guard let index = segments.firstIndex(where: { $0.id == segment.id }) else { return nil }
        for prior in segments[..<index].reversed() where prior.kind == .clip {
            if let num = numbers[prior.sectionID] { return num }
        }
        return nil
    }

    /// Labelled convenience alias matching `before:` call sites.
    public static func precedingShotNumber(before segment: TimelineSegment, in segments: [TimelineSegment]) -> Int? {
        precedingShotNumber(for: segment, in: segments)
    }

    /// Concise bar label rendered on the timeline lane:
    /// - `.clip`: `"Shot 2"` (or `fallbackClipTitle` when unnumbered / single uncut clip if desired)
    /// - `.freeze`: `"Freeze · 2.0 s"`
    /// - `.gap`: `"Gap · 2.40 s"`
    public static func barLabel(
        for segment: TimelineSegment,
        in segments: [TimelineSegment],
        alwaysNumberShots: Bool = true,
        fallbackClipTitle: String = "Shot 1"
    ) -> String {
        switch segment.kind {
        case .clip:
            if let number = shotNumber(for: segment, in: segments),
               alwaysNumberShots || segments.contains(where: { $0.id != segment.id }) {
                return "Shot \(number)"
            }
            return fallbackClipTitle
        case .freeze:
            return "Freeze · \(formatHold(segment.end - segment.start))"
        case .gap:
            return "Gap · \(formatSeconds(segment.end - segment.start))"
        }
    }

    /// Short target name for buttons, History, and confirmations: `"Shot 2"`, `"Freeze · 2.0 s"`, `"Gap · 2.40 s"`.
    public static func shortTitle(for segment: TimelineSegment, in segments: [TimelineSegment]) -> String {
        switch segment.kind {
        case .clip:
            if let number = shotNumber(for: segment, in: segments) {
                return "Shot \(number)"
            }
            return "Shot"
        case .freeze:
            return "Freeze · \(formatHold(segment.end - segment.start))"
        case .gap:
            return "Gap · \(formatSeconds(segment.end - segment.start))"
        }
    }

    /// Convenience alias for `shortTitle(for:in:)`.
    public static func shotTitle(for segment: TimelineSegment, in segments: [TimelineSegment]) -> String {
        shortTitle(for: segment, in: segments)
    }

    /// Concise bar label for a freeze frame of `duration` seconds (`"Freeze · 2.0 s"`).
    public static func freezeBarLabel(duration: Double) -> String {
        "Freeze · \(formatHold(duration))"
    }

    /// Context-menu header: `"Shot 2 · 2.00–4.40 s"`, `"Freeze · after Shot 3"`, or `"Gap · 2.40 s"`.
    public static func menuHeader(for segment: TimelineSegment, in segments: [TimelineSegment]) -> String {
        switch segment.kind {
        case .clip:
            let title = shortTitle(for: segment, in: segments)
            return "\(title) · \(formatRange(start: segment.start, end: segment.end))"
        case .freeze:
            return freezePopoverTitle(for: segment, in: segments)
        case .gap:
            return "Gap · \(formatSeconds(segment.end - segment.start))"
        }
    }

    /// Convenience alias for `menuHeader(for:in:)`.
    public static func contextMenuHeader(for segment: TimelineSegment, in segments: [TimelineSegment]) -> String {
        menuHeader(for: segment, in: segments)
    }

    /// Popover header for `FreezeFramePopover` (`UX-086`): `"Freeze · after Shot 3"` or `"Freeze · at start"`.
    public static func freezePopoverTitle(for segment: TimelineSegment, in segments: [TimelineSegment]) -> String {
        if let prior = precedingShotNumber(for: segment, in: segments) {
            return "Freeze · after Shot \(prior)"
        }
        return "Freeze · at start"
    }

    /// History / confirmation location phrase for a freeze: `"after Shot 3"` or `"at start"`.
    public static func freezeLocationPhrase(for segment: TimelineSegment, in segments: [TimelineSegment]) -> String {
        if let prior = precedingShotNumber(for: segment, in: segments) {
            return "after Shot \(prior)"
        }
        return "at start"
    }

    /// Popover header for `SegmentSpeedPopover` (`UX-085`):
    /// `"Shot Speed — Shot 2 (2.00–4.40 s) · 1×"` (or with `" · Ramp: Dip"`).
    public static func shotSpeedPopoverTitle(
        for segment: TimelineSegment,
        in segments: [TimelineSegment],
        rateLabel: String,
        rampName: String? = nil
    ) -> String {
        let shot = shortTitle(for: segment, in: segments)
        let range = formatRange(start: segment.start, end: segment.end)
        if let rampName, !rampName.isEmpty {
            return "Shot Speed — \(shot) (\(range)) · Ramp: \(rampName)"
        }
        return "Shot Speed — \(shot) (\(range)) · \(rateLabel)"
    }

    /// Convenience alias for `shotSpeedPopoverTitle(for:in:rateLabel:rampName:)`.
    public static func speedPopoverTitle(
        for segment: TimelineSegment,
        in segments: [TimelineSegment],
        rateLabel: String,
        rampName: String? = nil
    ) -> String {
        shotSpeedPopoverTitle(for: segment, in: segments, rateLabel: rateLabel, rampName: rampName)
    }

    /// Full accessibility label for a timeline segment (`UX-083`), eliminating duplicate `"Shot N"` on freezes.
    public static func accessibilityLabel(
        for segment: TimelineSegment,
        in segments: [TimelineSegment],
        hasPerShotOverride: Bool = false
    ) -> String {
        let base: String
        switch segment.kind {
        case .freeze:
            let source = formatSeconds(segment.sourceStart)
            let hold = formatHold(segment.end - segment.start)
            if let prior = precedingShotNumber(for: segment, in: segments) {
                base = "Freeze after Shot \(prior), holds \(source) for \(hold)"
            } else {
                base = "Freeze at start, holds \(source) for \(hold)"
            }
        case .gap:
            base = "Gap, \(formatSeconds(segment.end - segment.start)) (\(formatRange(start: segment.start, end: segment.end)))"
        case .clip:
            let shot = shortTitle(for: segment, in: segments)
            let range = formatRange(start: segment.start, end: segment.end)
            var parts = ["\(shot), \(range)"]
            if segment.ramp != nil {
                parts.append("speed ramp")
            } else if let rate = segment.rationalRate, !rate.isUnit {
                let rateText = formatRate(rate.value)
                parts.append(segment.isConformed ? "\(rateText) (1:1 conformed)" : rateText)
            }
            base = parts.joined(separator: ", ")
        }
        return hasPerShotOverride ? "\(base), has per-shot overrides" : base
    }

    /// Formats a held duration with one decimal place (`"2.0 s"`).
    public static func formatHold(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        return String(format: "%.1f s", locale: posix, safe)
    }

    /// Formats a segment duration or timestamp with two decimal places (`"2.40 s"`).
    public static func formatSeconds(_ seconds: Double) -> String {
        let safe = seconds.isFinite ? max(0, seconds) : 0
        return String(format: "%.2f s", locale: posix, safe)
    }

    /// Convenience alias for `formatSeconds(_:)`.
    public static func durationSeconds(_ seconds: Double) -> String {
        formatSeconds(seconds)
    }

    /// Formats an edited range (`"2.00–4.40 s"`).
    public static func formatRange(start: Double, end: Double) -> String {
        let s = start.isFinite ? max(0, start) : 0
        let e = end.isFinite ? max(s, end) : s
        return String(format: "%.2f–%.2f s", locale: posix, s, e)
    }

    /// Formats a speed multiplier (`"2×"`, `"0.5×"`, `"1.25×"`).
    public static func formatRate(_ rate: Double) -> String {
        let safe = rate.isFinite ? max(0, rate) : 1
        if abs(safe - safe.rounded()) < 0.005 {
            return String(format: "%.0f×", locale: posix, safe.rounded())
        }
        if abs(safe * 10 - (safe * 10).rounded()) < 0.05 {
            return String(format: "%.1f×", locale: posix, safe)
        }
        return String(format: "%.2f×", locale: posix, safe)
    }

    /// Shared disabled reasons for Shot Volume controls and timeline spans (Plan 140).
    public static let noAudioShotVolumeDisabledReason = "This clip has no audio track."
    public static let removedAudioShotVolumeDisabledReason = "Audio track is removed."
    public static let silentShotVolumeDisabledReason =
        "This shot is Silent. Choose Keep Pitch or Change Pitch to change its volume."

    /// Formats a shot volume in decibels with one decimal place (`"+4.0 dB"`, `"−3.0 dB"`, `"0.0 dB"`).
    public static func formatVolume(_ dB: Double) -> String {
        guard dB.isFinite else { return "0.0 dB" }
        let rounded = (dB * 10).rounded() / 10
        let magnitude = String(format: "%.1f", locale: posix, abs(rounded))
        if rounded > 0 { return "+\(magnitude) dB" }
        if rounded < 0 { return "−\(magnitude) dB" }
        return "0.0 dB"
    }

    /// VoiceOver reading for a shot volume: `"plus 4 decibels"`, `"minus 2.5 decibels"`, `"0 decibels"`.
    public static func spokenVolume(_ dB: Double) -> String {
        let rounded = NLEShotVolumeGeometry.roundedGainDB(dB)
        if rounded == 0 { return "0 decibels" }
        let magnitude = abs(rounded)
        let number = magnitude == magnitude.rounded()
            ? String(Int(magnitude.rounded()))
            : String(format: "%.1f", locale: posix, magnitude)
        let unit = magnitude == 1 ? "decibel" : "decibels"
        return rounded > 0 ? "plus \(number) \(unit)" : "minus \(number) \(unit)"
    }

    /// Live trim tooltip while dragging a shot edge (`UX-080`):
    /// `"Shot 2 · 2.40 s → 2.12 s · −7 frames"`.
    public static func trimTooltip(
        title: String,
        originalDuration: Double,
        proposedDuration: Double,
        frameRate: Double
    ) -> String {
        let fps = frameRate.isFinite && frameRate > 0 ? frameRate : 30.0
        let deltaSeconds = proposedDuration - originalDuration
        let frames = Int((deltaSeconds * fps).rounded())
        let frameWord = abs(frames) == 1 ? "frame" : "frames"
        let sign = frames > 0 ? "+" : (frames < 0 ? "−" : "")
        let frameText = frames == 0 ? "0 frames" : "\(sign)\(abs(frames)) \(frameWord)"
        return "\(title) · \(formatSeconds(originalDuration)) → \(formatSeconds(proposedDuration)) · \(frameText)"
    }

    /// Live trim tooltip using edge time, delta seconds, and resulting duration (`UX-080`, `UX-086`).
    public static func trimTooltip(
        title: String,
        edgeTime: Double,
        deltaSeconds: Double,
        newDuration: Double,
        isFreeze: Bool
    ) -> String {
        let safeDelta = deltaSeconds.isFinite ? deltaSeconds : 0
        let sign = safeDelta > 0 ? "+" : (safeDelta < 0 ? "−" : "")
        let deltaText = "\(sign)\(formatSeconds(abs(safeDelta)))"
        if isFreeze {
            return "\(title) · \(formatHold(newDuration)) (\(deltaText))"
        }
        return "\(title) · \(formatSeconds(edgeTime)) (\(deltaText)) · \(formatSeconds(newDuration))"
    }
}

// MARK: - Rational-Time Trim, Roll, Remove Cut & Close Gap (UX-080, UX-087)

/// Pure rational-time single-clip timeline operations built on `TimelineEdits`'s exact JSON schema
/// so trim, interior cut roll, Remove Cut join healing, and Close Gap stay frame-accurate,
/// undoable, and bit-identical between preview and export.
public enum SingleClipTimelineOperations {
    public struct TrimOutcome: Equatable, Sendable {
        public let timeline: TimelineEdits
        public let kind: Kind
        public let resumeTime: Double
        public let newDuration: Double

        public enum Kind: String, Equatable, Sendable {
            case headTrim
            case tailTrim
            case interiorRoll
            case freezeResize
        }
    }

    /// Minimum playable shot duration in seconds (at least 1 frame, floored at 0.05 s).
    public static func minimumShotDuration(frameRate: Double) -> Double {
        let fps = frameRate.isFinite && frameRate > 0 ? frameRate : 30.0
        return max(0.05, 1.0 / fps)
    }

    /// A timeline read once for a run of trims from the same start, so a drag doesn't read it again at every move.
    public struct TrimSource: Sendable {
        public let timeline: TimelineEdits
        fileprivate let document: TimelineDocument?

        public init(_ timeline: TimelineEdits) {
            self.timeline = timeline
            document = TimelineDocument.decode(from: timeline)
        }
    }

    /// Trims an outer head/tail edge, rolls an interior cut boundary, or resizes a freeze frame.
    public static func trimEdge(
        in timeline: TimelineEdits,
        segmentID: UUID,
        edge: NLETrimEdge,
        deltaSeconds: Double,
        sourceDuration: CMTime,
        frameRate: Double = 30.0,
        rippleDelete: Bool
    ) -> TrimOutcome? {
        trimEdge(in: TrimSource(timeline), segmentID: segmentID, edge: edge, deltaSeconds: deltaSeconds,
                 sourceDuration: sourceDuration, frameRate: frameRate, rippleDelete: rippleDelete)
    }

    /// The same trim from a timeline that has already been read.
    public static func trimEdge(
        in source: TrimSource,
        segmentID: UUID,
        edge: NLETrimEdge,
        deltaSeconds: Double,
        sourceDuration: CMTime,
        frameRate: Double = 30.0,
        rippleDelete: Bool
    ) -> TrimOutcome? {
        guard deltaSeconds.isFinite, abs(deltaSeconds) > 1e-5,
              sourceDuration.isNumeric, sourceDuration.seconds > 0 else { return nil }
        let timeline = source.timeline
        let sourceTotal = sourceDuration.seconds
        let segments = timeline.segments(sourceDuration: sourceDuration)
        guard let segIndex = segments.firstIndex(where: { $0.id == segmentID }) else { return nil }
        let segment = segments[segIndex]

        // 1. Freeze frame edge drag resizes hold duration directly (`UX-086`).
        if segment.isFreeze {
            let currentHold = max(0.1, segment.end - segment.start)
            let signedDelta = edge == .trailing ? deltaSeconds : -deltaSeconds
            let nextHold = min(60.0, max(0.1, currentHold + signedDelta))
            guard abs(nextHold - currentHold) > 1e-4 else { return nil }
            var updated = timeline
            updated.rippleDelete = rippleDelete
            guard updated.setFreezeDuration(
                segmentID: segmentID,
                duration: TimelineEdits.roundedTime(nextHold),
                sourceDuration: sourceDuration
            ) else { return nil }
            guard !updated.segments(sourceDuration: sourceDuration).isEmpty else { return nil }
            return TrimOutcome(
                timeline: updated,
                kind: .freezeResize,
                resumeTime: segment.start,
                newDuration: nextHold
            )
        }

        guard segment.kind == .clip else { return nil }
        guard var doc = source.document else { return nil }
        doc.rippleDelete = rippleDelete
        let minDur = minimumShotDuration(frameRate: frameRate)
        let segRate = max(0.1, segment.rationalRate?.value ?? segment.ramp?.averageRate ?? 1.0)
        // Convert edited-timeline drag delta to source seconds.
        let sourceDelta = deltaSeconds * segRate

        guard let secIndex = doc.sections.firstIndex(where: { $0.id == segment.sectionID }) else { return nil }
        let secStart = doc.sections[secIndex].startSeconds
        let secEnd = doc.sections.indices.contains(secIndex + 1)
            ? doc.sections[secIndex + 1].startSeconds
            : sourceTotal

        let isFirstVisible = segIndex == 0
        let isLastVisible = segIndex == segments.count - 1

        switch edge {
        case .leading:
            // Do not mutate startTime on a section carrying an attached freeze frame (`holdID`),
            // which would silently shift the freeze to a different source frame.
            guard doc.sections[secIndex].holdID == nil else { return nil }

            if !isFirstVisible {
                // Check if immediately preceded by a contiguous kept clip -> interior cut roll!
                let prevSegment = segments[segIndex - 1]
                if prevSegment.kind == .clip,
                   let prevSecIndex = doc.sections.firstIndex(where: { $0.id == prevSegment.sectionID }),
                   prevSecIndex == secIndex - 1 {
                    let prevStart = doc.sections[prevSecIndex].startSeconds
                    let minBoundary = prevStart + minDur
                    let maxBoundary = secEnd - minDur
                    guard minBoundary < maxBoundary else { return nil }
                    // The cut lands where the shot before it ends, so that shot's speed sets how much footage it passes.
                    let previousRate = max(0.1, prevSegment.rationalRate?.value ?? prevSegment.ramp?.averageRate ?? 1.0)
                    let proposed = min(maxBoundary, max(minBoundary, secStart + deltaSeconds * previousRate))
                    guard abs(proposed - secStart) > 1e-4 else { return nil }
                    doc.sections[secIndex].setStart(TimelineEdits.roundedTime(proposed))
                    guard let rebuilt = doc.encodeToTimeline() else { return nil }
                    let rebuiltSegments = rebuilt.segments(sourceDuration: sourceDuration)
                    guard !rebuiltSegments.isEmpty else { return nil }
                    let moved = rebuiltSegments.first(where: { $0.id == segment.id })
                    return TrimOutcome(
                        timeline: rebuilt,
                        kind: .interiorRoll,
                        resumeTime: moved?.start ?? segment.start,
                        newDuration: moved.map { $0.end - $0.start } ?? max(minDur, segment.end - segment.start)
                    )
                }
            }

            // Outer head trim (or trimming leading edge next to a removed/gap span).
            let maxStart = secEnd - minDur
            let minStart: Double = if secIndex > 0 {
                // Can extend left into an immediately preceding `.remove` or `.gap` section.
                doc.sections[secIndex - 1].disposition != "keep"
                    ? doc.sections[secIndex - 1].startSeconds
                    : secStart
            } else {
                0
            }
            guard minStart <= maxStart else { return nil }
            let proposed = min(maxStart, max(minStart, secStart + sourceDelta))
            guard abs(proposed - secStart) > 1e-4 else { return nil }

            let trimDisposition = rippleDelete ? "remove" : "gap"
            if secIndex == 0 {
                // Insert a leading trimmed section at 0, shifting the kept section to `proposed`.
                guard proposed > 1e-4 else { return nil }
                var kept = doc.sections[0]
                kept.setStart(TimelineEdits.roundedTime(proposed))
                let head = TimelineDocument.Section(
                    id: UUID(),
                    startTime: .zero,
                    disposition: trimDisposition
                )
                doc.sections = [head, kept] + Array(doc.sections.dropFirst())
            } else if doc.sections[secIndex - 1].disposition != "keep" {
                if proposed < secStart {
                    // Extending left (untrimming) into the preceding trimmed span: preserve its disposition.
                    if proposed <= doc.sections[secIndex - 1].startSeconds + 1e-4 {
                        // Restored all the way back to the preceding boundary: absorb the leading trimmed span.
                        let restoredStart = doc.sections[secIndex - 1].startTime
                        doc.sections[secIndex].setStart(restoredStart)
                        doc.sections.remove(at: secIndex - 1)
                    } else {
                        doc.sections[secIndex].setStart(TimelineEdits.roundedTime(proposed))
                    }
                } else if doc.sections[secIndex - 1].disposition == trimDisposition {
                    // Trimming inward next to a matching-disposition span: coalesce into it.
                    doc.sections[secIndex].setStart(TimelineEdits.roundedTime(proposed))
                } else {
                    // Trimming inward next to an opposite-disposition span: preserve the existing span
                    // and insert a new section with `trimDisposition` for ONLY the newly trimmed delta.
                    let trimmed = TimelineDocument.Section(
                        id: UUID(),
                        startTime: doc.sections[secIndex].startTime,
                        disposition: trimDisposition
                    )
                    doc.sections[secIndex].setStart(TimelineEdits.roundedTime(proposed))
                    doc.sections.insert(trimmed, at: secIndex)
                }
            } else {
                // Preceded by another kept section separated by e.g. a freeze; insert trimmed span.
                guard proposed > secStart + 1e-4 else { return nil }
                let trimmed = TimelineDocument.Section(
                    id: UUID(),
                    startTime: doc.sections[secIndex].startTime,
                    disposition: trimDisposition
                )
                doc.sections[secIndex].setStart(TimelineEdits.roundedTime(proposed))
                doc.sections.insert(trimmed, at: secIndex)
            }

            guard let rebuilt = doc.encodeToTimeline() else { return nil }
            let rebuiltSegments = rebuilt.segments(sourceDuration: sourceDuration)
            guard !rebuiltSegments.isEmpty else { return nil }
            let updatedSeg = rebuiltSegments
                .first(where: { $0.sectionID == segment.sectionID && $0.kind == .clip })
            return TrimOutcome(
                timeline: rebuilt,
                kind: .headTrim,
                resumeTime: updatedSeg?.start ?? 0,
                newDuration: updatedSeg.map { $0.end - $0.start } ?? max(minDur, segment.end - segment.start)
            )

        case .trailing:
            if !isLastVisible {
                // Check if immediately followed by a contiguous kept clip -> interior cut roll!
                let nextSegment = segments[segIndex + 1]
                if nextSegment.kind == .clip,
                   let nextSecIndex = doc.sections.firstIndex(where: { $0.id == nextSegment.sectionID }),
                   nextSecIndex == secIndex + 1,
                   doc.sections[nextSecIndex].holdID == nil {
                    let nextEnd = doc.sections.indices.contains(nextSecIndex + 1)
                        ? doc.sections[nextSecIndex + 1].startSeconds
                        : sourceTotal
                    let minBoundary = secStart + minDur
                    let maxBoundary = nextEnd - minDur
                    guard minBoundary < maxBoundary else { return nil }
                    let proposed = min(maxBoundary, max(minBoundary, secEnd + sourceDelta))
                    guard abs(proposed - secEnd) > 1e-4 else { return nil }
                    doc.sections[nextSecIndex].setStart(TimelineEdits.roundedTime(proposed))
                    guard let rebuilt = doc.encodeToTimeline() else { return nil }
                    let rebuiltSegments = rebuilt.segments(sourceDuration: sourceDuration)
                    guard !rebuiltSegments.isEmpty else { return nil }
                    let moved = rebuiltSegments.first(where: { $0.id == segment.id })
                    return TrimOutcome(
                        timeline: rebuilt,
                        kind: .interiorRoll,
                        resumeTime: moved?.end ?? segment.end,
                        newDuration: moved.map { $0.end - $0.start } ?? max(minDur, segment.end - segment.start)
                    )
                }
            }

            // Outer tail trim (or trimming trailing edge next to a removed/gap span).
            let minEnd = secStart + minDur
            let maxEnd: Double = if doc.sections.indices.contains(secIndex + 1) {
                if doc.sections[secIndex + 1].disposition != "keep" {
                    doc.sections.indices.contains(secIndex + 2)
                        ? doc.sections[secIndex + 2].startSeconds
                        : sourceTotal
                } else {
                    secEnd
                }
            } else {
                sourceTotal
            }
            guard minEnd <= maxEnd else { return nil }
            let proposed = min(maxEnd, max(minEnd, secEnd + sourceDelta))
            guard abs(proposed - secEnd) > 1e-4 else { return nil }

            let trimDisposition = rippleDelete ? "remove" : "gap"
            if !doc.sections.indices.contains(secIndex + 1) {
                // Insert a trailing trimmed section at `proposed`.
                guard proposed < sourceTotal - 1e-4 else { return nil }
                let tail = TimelineDocument.Section(
                    id: UUID(),
                    startTime: TimelineEdits.roundedTime(proposed),
                    disposition: trimDisposition
                )
                doc.sections.append(tail)
            } else if doc.sections[secIndex + 1].disposition != "keep" {
                let nextUpper = doc.sections.indices.contains(secIndex + 2)
                    ? doc.sections[secIndex + 2].startSeconds
                    : sourceTotal
                if proposed > secEnd {
                    // Extending right (untrimming) into the trailing trimmed span: preserve its disposition.
                    if proposed >= nextUpper - 1e-4 {
                        // Restored all the way to the end of the trailing trimmed span: remove it.
                        doc.sections.remove(at: secIndex + 1)
                    } else {
                        doc.sections[secIndex + 1].setStart(TimelineEdits.roundedTime(proposed))
                    }
                } else if doc.sections[secIndex + 1].disposition == trimDisposition {
                    // Trimming inward next to a matching-disposition span: coalesce into it.
                    doc.sections[secIndex + 1].setStart(TimelineEdits.roundedTime(proposed))
                } else {
                    // Trimming inward next to an opposite-disposition span: preserve the existing span
                    // and insert a new section with `trimDisposition` for ONLY the newly trimmed delta.
                    let trimmed = TimelineDocument.Section(
                        id: UUID(),
                        startTime: TimelineEdits.roundedTime(proposed),
                        disposition: trimDisposition
                    )
                    doc.sections.insert(trimmed, at: secIndex + 1)
                }
            } else {
                guard proposed < secEnd - 1e-4 else { return nil }
                let trimmed = TimelineDocument.Section(
                    id: UUID(),
                    startTime: TimelineEdits.roundedTime(proposed),
                    disposition: trimDisposition
                )
                doc.sections.insert(trimmed, at: secIndex + 1)
            }

            guard let rebuilt = doc.encodeToTimeline() else { return nil }
            let rebuiltSegments = rebuilt.segments(sourceDuration: sourceDuration)
            guard !rebuiltSegments.isEmpty else { return nil }
            let updatedSeg = rebuiltSegments
                .first(where: { $0.sectionID == segment.sectionID && $0.kind == .clip })
            return TrimOutcome(
                timeline: rebuilt,
                kind: .tailTrim,
                resumeTime: updatedSeg?.end ?? segment.start,
                newDuration: updatedSeg.map { $0.end - $0.start } ?? max(minDur, segment.end - segment.start)
            )
        }
    }

    /// Heals a cut join between two contiguous `.clip` segments without removing footage (`UX-080`).
    /// Returns the updated `TimelineEdits` and surviving shot `UUID`, or `nil` when the join is not healable.
    public static func removeCut(
        in timeline: TimelineEdits,
        afterSegmentID: UUID,
        beforeSegmentID: UUID,
        sourceDuration: CMTime
    ) -> (timeline: TimelineEdits, survivingSegmentID: UUID)? {
        let segments = timeline.segments(sourceDuration: sourceDuration)
        guard let leftIdx = segments.firstIndex(where: { $0.id == afterSegmentID }),
              leftIdx + 1 < segments.count,
              segments[leftIdx + 1].id == beforeSegmentID else { return nil }
        let left = segments[leftIdx]
        let right = segments[leftIdx + 1]
        guard left.kind == .clip, right.kind == .clip else { return nil }
        // Contiguous in source coordinates: healing only removes the boundary cut, never footage.
        guard abs(right.sourceStart - left.sourceEnd) <= 1e-3 else { return nil }
        guard var doc = TimelineDocument.decode(from: timeline),
              let leftSec = doc.sections.firstIndex(where: { $0.id == left.sectionID }),
              let rightSec = doc.sections.firstIndex(where: { $0.id == right.sectionID }),
              rightSec == leftSec + 1,
              doc.sections[rightSec].holdID == nil else { return nil }

        let leftSection = doc.sections[leftSec]
        let rightSection = doc.sections[rightSec]
        // Healing a cut must never silently drop retiming or alter total duration.
        guard leftSection.ramp == nil,
              rightSection.ramp == nil,
              (leftSection.rateNumerator ?? 1) == (rightSection.rateNumerator ?? 1),
              (leftSection.rateDenominator ?? 1) == (rightSection.rateDenominator ?? 1),
              (leftSection.audioMode ?? .keepPitch) == (rightSection.audioMode ?? .keepPitch),
              (leftSection.slowMotionMethod ?? .automatic) == (rightSection.slowMotionMethod ?? .automatic),
              (leftSection.isConformed ?? false) == (rightSection.isConformed ?? false) else {
            return nil
        }

        doc.sections.remove(at: rightSec)
        guard let rebuilt = doc.encodeToTimeline() else { return nil }
        return (rebuilt, left.id)
    }

    /// Parses a `SingleClipNLEAdapter` join identifier (`"join:<leftUUID>:<rightUUID>"` or `"join:<leftUUID>-><rightUUID>"`).
    public static func parseJoinID(_ joinID: String) -> (afterID: UUID, beforeID: UUID)? {
        guard joinID.hasPrefix("join:") else { return nil }
        let body = String(joinID.dropFirst("join:".count))
        let parts: [String]
        if body.contains("->") {
            parts = body.components(separatedBy: "->")
        } else {
            parts = body.split(separator: ":").map(String.init)
        }
        guard parts.count == 2,
              let afterID = UUID(uuidString: parts[0]),
              let beforeID = UUID(uuidString: parts[1]) else { return nil }
        return (afterID, beforeID)
    }

    /// Structured outcome with History action label and UXP-6 status confirmation for UI callers.
    public struct ActionOutcome: Equatable, Sendable {
        public let timeline: TimelineEdits
        public let actionName: String
        public let editedPlayheadTime: Double
        public let confirmation: String
    }

    /// UI convenience wrapper for `trimEdge(in:...)` returning History label + UXP-6 confirmation.
    public static func trimEdge(
        timeline: TimelineEdits,
        segments: [TimelineSegment],
        segmentID: UUID,
        edge: NLETrimEdge,
        deltaSeconds: Double,
        sourceDuration: Double,
        frameRate: Double = 30.0
    ) -> ActionOutcome? {
        guard sourceDuration.isFinite, sourceDuration > 0 else { return nil }
        let sourceCMTime = TimelineEdits.roundedTime(sourceDuration)
        guard let outcome = trimEdge(
            in: timeline,
            segmentID: segmentID,
            edge: edge,
            deltaSeconds: deltaSeconds,
            sourceDuration: sourceCMTime,
            frameRate: frameRate,
            rippleDelete: timeline.rippleDelete
        ) else { return nil }

        let target = segments.first(where: { $0.id == segmentID })
        let title = target.map { SingleClipShotNaming.shortTitle(for: $0, in: segments) } ?? "Shot"
        let actionName: String
        let confirmation: String
        switch outcome.kind {
        case .freezeResize:
            actionName = "Resize Freeze"
            confirmation = "Resized Freeze to \(SingleClipShotNaming.formatHold(outcome.newDuration)) — ⌘Z restores it."
        case .interiorRoll:
            actionName = "Roll Cut"
            confirmation = "Moved cut on \(title) to \(SingleClipShotNaming.formatSeconds(outcome.resumeTime)) — ⌘Z restores it."
        case .headTrim:
            actionName = "Trim \(title)"
            confirmation = "Trimmed start of \(title) to \(SingleClipShotNaming.formatSeconds(outcome.newDuration)) — ⌘Z restores it."
        case .tailTrim:
            actionName = "Trim \(title)"
            confirmation = "Trimmed end of \(title) to \(SingleClipShotNaming.formatSeconds(outcome.newDuration)) — ⌘Z restores it."
        }
        return ActionOutcome(
            timeline: outcome.timeline,
            actionName: actionName,
            editedPlayheadTime: outcome.resumeTime,
            confirmation: confirmation
        )
    }

    /// UI convenience wrapper for `removeCut(in:...)` accepting a `"join:..."` identifier.
    public static func removeCut(
        timeline: TimelineEdits,
        segments: [TimelineSegment],
        joinID: String,
        sourceDuration: Double
    ) -> ActionOutcome? {
        guard sourceDuration.isFinite, sourceDuration > 0,
              let parsed = parseJoinID(joinID) else { return nil }
        let sourceCMTime = TimelineEdits.roundedTime(sourceDuration)
        guard let healed = removeCut(
            in: timeline,
            afterSegmentID: parsed.afterID,
            beforeSegmentID: parsed.beforeID,
            sourceDuration: sourceCMTime
        ) else { return nil }
        let leftSegment = segments.first(where: { $0.id == parsed.afterID })
        let rightSegment = segments.first(where: { $0.id == parsed.beforeID })
        let leftTitle = leftSegment
            .map { SingleClipShotNaming.shortTitle(for: $0, in: segments) } ?? "Shot"
        let rightTitle = rightSegment
            .map { SingleClipShotNaming.shortTitle(for: $0, in: segments) } ?? "Shot"
        let resume = leftSegment?.end ?? 0
        let leftGain = timeline.shotVolume(segmentID: parsed.afterID) ?? leftSegment?.gainDB ?? 0
        let rightGain = timeline.shotVolume(segmentID: parsed.beforeID) ?? rightSegment?.gainDB ?? 0
        let confirmation = if leftGain != rightGain {
            "Removed the cut. The shot uses \(leftTitle)'s volume, \(SingleClipShotNaming.formatVolume(leftGain)) — ⌘Z restores it."
        } else {
            "Removed cut between \(leftTitle) and \(rightTitle) — ⌘Z restores it."
        }
        return ActionOutcome(
            timeline: healed.timeline,
            actionName: "Remove Cut",
            editedPlayheadTime: resume,
            confirmation: confirmation
        )
    }

    /// UI convenience wrapper for `closeGap(in:...)` returning History label + UXP-6 confirmation.
    public static func closeGap(
        timeline: TimelineEdits,
        segments: [TimelineSegment],
        gapSegmentID: UUID,
        sourceDuration: Double
    ) -> ActionOutcome? {
        guard sourceDuration.isFinite, sourceDuration > 0,
              let gap = segments.first(where: { $0.id == gapSegmentID && $0.isGap }),
              let closed = closeGap(in: timeline, segmentID: gapSegmentID, sourceDuration: sourceDuration) else {
            return nil
        }
        let spanText = SingleClipShotNaming.formatSeconds(max(0, gap.end - gap.start))
        return ActionOutcome(
            timeline: closed,
            actionName: "Close Gap",
            editedPlayheadTime: gap.start,
            confirmation: "Closed \(spanText) gap — ⌘Z restores it."
        )
    }

    /// Closes a retained `.gap` segment regardless of the current `rippleDelete` preference (`UX-087`).
    public static func closeGap(
        in timeline: TimelineEdits,
        segmentID: UUID,
        sourceDuration: Double
    ) -> TimelineEdits? {
        let segments = timeline.segments(sourceDuration: sourceDuration)
        guard let gap = segments.first(where: { $0.id == segmentID && $0.isGap }) else { return nil }
        var updated = timeline
        let originalRipple = updated.rippleDelete
        updated.rippleDelete = true
        guard updated.delete(segmentID: gap.id, sourceDuration: sourceDuration) else { return nil }
        updated.rippleDelete = originalRipple
        return updated
    }

    // MARK: - Private Codable Mirror of TimelineEdits

    fileprivate struct TimelineDocument: Codable, Sendable {
        struct Section: Codable, Sendable {
            var id: UUID
            var start: Double
            var startValue: Int64?
            var startTimeScale: Int32?
            var disposition: String
            var rateNumerator: Int32?
            var rateDenominator: Int32?
            var ramp: SpeedRamp?
            var audioMode: SegmentAudioSpeedMode?
            var slowMotionMethod: SlowMotionMethod?
            var isConformed: Bool?
            var gainDB: Double?
            var holdID: UUID?
            var holdDurationValue: Int64?
            var holdDurationTimeScale: Int32?

            init(id: UUID, startTime: CMTime, disposition: String) {
                self.id = id
                self.start = startTime.seconds
                self.startValue = startTime.value
                self.startTimeScale = startTime.timescale
                self.disposition = disposition
            }

            var startTime: CMTime {
                if let startValue, let startTimeScale, startTimeScale > 0 {
                    return CMTime(value: startValue, timescale: startTimeScale)
                }
                return TimelineEdits.roundedTime(start)
            }

            var startSeconds: Double { startTime.seconds }

            mutating func setStart(_ time: CMTime) {
                start = time.seconds
                startValue = time.value
                startTimeScale = time.timescale
            }
        }

        var sections: [Section]
        var rippleDelete: Bool
        var conformedFrameRate: FrameRate?
        /// Carried through unchanged. Decoding `TimelineEdits` drops any whose cut no longer exists.
        var transitions: [TimelineTransition]?

        static func decode(from timeline: TimelineEdits) -> TimelineDocument? {
            guard let data = try? JSONEncoder().encode(timeline) else { return nil }
            return try? JSONDecoder().decode(TimelineDocument.self, from: data)
        }

        func encodeToTimeline() -> TimelineEdits? {
            guard let data = try? JSONEncoder().encode(self) else { return nil }
            return try? JSONDecoder().decode(TimelineEdits.self, from: data)
        }
    }
}

// MARK: - Text Overlay Sub-Row Layout (UX-091)

/// Deterministic non-overlapping sub-row assignment for temporal text overlays on the timeline (`UX-091`).
///
/// Stacks up to `maxRows` (default 2) visible sub-rows so overlapping titles remain legible instead of
/// overdrawing on a single 12 pt strip. Any overlays beyond `maxRows` at the same span are reported
/// in `overflowCount` so the lane can surface a `"N titles here"` cluster badge.
public enum NLEOverlayLaneLayout {
    public struct Placement: Identifiable, Equatable, Hashable, Sendable {
        public var id: String { item.id }
        public let item: NLEOverlayItem
        public let row: Int
        public let isOverflow: Bool

        public init(item: NLEOverlayItem, row: Int, isOverflow: Bool = false) {
            self.item = item
            self.row = row
            self.isOverflow = isOverflow
        }
    }

    public struct Result: Equatable, Sendable {
        public let placements: [Placement]
        public let overflowItems: [NLEOverlayItem]
        public let rowCount: Int
        public var overflowCount: Int { overflowItems.count }
    }

    public static func assignRows(
        items: [NLEOverlayItem],
        maxRows: Int = 2,
        epsilon: Double = 1e-4
    ) -> Result {
        guard !items.isEmpty else {
            return Result(placements: [], overflowItems: [], rowCount: 1)
        }
        let clampedMax = max(1, maxRows)
        // Selected items win visible rows first; otherwise earlier start time, then longer span.
        let ordered = items.sorted { lhs, rhs in
            if lhs.isSelected != rhs.isSelected { return lhs.isSelected }
            if abs(lhs.timeRange.start - rhs.timeRange.start) > epsilon {
                return lhs.timeRange.start < rhs.timeRange.start
            }
            if abs(lhs.timeRange.duration - rhs.timeRange.duration) > epsilon {
                return lhs.timeRange.duration > rhs.timeRange.duration
            }
            return lhs.id < rhs.id
        }

        var rowIntervals: [[(Double, Double)]] = []
        var placements: [Placement] = []
        var overflowItems: [NLEOverlayItem] = []

        for item in ordered {
            let start = item.timeRange.start
            let end = max(item.timeRange.end, start + 0.05)
            var placedRow: Int?
            for idx in rowIntervals.indices {
                if rowIntervals[idx].allSatisfy({ end <= $0.0 + epsilon || start >= $0.1 - epsilon }) {
                    placedRow = idx
                    rowIntervals[idx].append((start, end))
                    break
                }
            }
            if let row = placedRow {
                placements.append(Placement(item: item, row: row, isOverflow: false))
            } else if rowIntervals.count < clampedMax {
                let row = rowIntervals.count
                rowIntervals.append([(start, end)])
                placements.append(Placement(item: item, row: row, isOverflow: false))
            } else {
                overflowItems.append(item)
            }
        }

        return Result(
            placements: placements,
            overflowItems: overflowItems,
            rowCount: max(1, rowIntervals.count)
        )
    }
}

// MARK: - Shot Detection Sensitivity Thresholds (UX-283)

/// User-facing cut-detection sensitivity presets (`UX-283`), mirroring `lutty-cli shots detect --sensitivity`.
public enum NLEShotSensitivity: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case low
    case balanced
    case high

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .low: "Low"
        case .balanced: "Balanced"
        case .high: "High"
        }
    }

    /// Score floor matching `ShotDetection.Sensitivity`.
    public var scoreFloor: Double {
        switch self {
        case .low: 0.32
        case .balanced: 0.23
        case .high: 0.17
        }
    }

    /// Filters a set of scored candidates immediately without rescanning.
    public func passes(score: Double) -> Bool {
        score.isFinite && score >= scoreFloor
    }
}
