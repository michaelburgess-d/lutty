import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore

/// Normalized 2D point (`0...1` along each axis) in **top-left origin** coordinates (`x: 0` left, `y: 0` top).
public struct CompositePoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey {
        case x
        case y
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        guard x.isFinite else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "CompositePoint x must be finite."
            )
        }
        let y = try container.decode(Double.self, forKey: .y)
        guard y.isFinite else {
            throw DecodingError.dataCorruptedError(
                forKey: .y,
                in: container,
                debugDescription: "CompositePoint y must be finite."
            )
        }
        self.x = x
        self.y = y
    }

    public var isNormalized: Bool {
        x.isFinite && y.isFinite && x >= -1e-9 && x <= 1.0 + 1e-9 && y >= -1e-9 && y <= 1.0 + 1e-9
    }

    public func clampedToUnit() -> CompositePoint {
        CompositePoint(
            x: x.isFinite ? min(1.0, max(0.0, x)) : 0.5,
            y: y.isFinite ? min(1.0, max(0.0, y)) : 0.5
        )
    }
}

/// Visual form of a timed Composite teaching annotation (Plan 154 Step 1).
public enum CompositeAnnotationKind: String, Codable, CaseIterable, Hashable, Sendable {
    case highlight
    case arrow
    case step

    public var title: String {
        switch self {
        case .highlight: "Highlight"
        case .arrow: "Arrow"
        case .step: "Step"
        }
    }

    public var defaultColorHex: String {
        switch self {
        case .highlight: "#FFD25A"
        case .arrow: "#FF5484"
        case .step: "#38C7FF"
        }
    }
}

/// Coordinate and time anchor for a `CompositeAnnotation`.
///
/// - `.source(sourceID:)`: coordinates are normalized top-left `0...1` inside that source's own frame, and
///   `[startSeconds, endSeconds)` are in that source's native time. Reprojects automatically through crop, zoom,
///   focus regions, layout changes, trims, and aspect-ratio changes, and hides when the source is off screen or cut.
/// - `.canvas`: coordinates are normalized top-left `0...1` on the output canvas, and `[startSeconds, endSeconds)`
///   are in master timeline seconds.
public enum CompositeAnnotationAnchor: Codable, Equatable, Hashable, Sendable {
    case source(sourceID: String)
    case canvas

    public var sourceID: String? {
        switch self {
        case let .source(sourceID): sourceID
        case .canvas: nil
        }
    }

    public var isCanvas: Bool {
        if case .canvas = self { return true }
        return false
    }

    private enum CodingKeys: String, CodingKey {
        case kind
        case sourceID
    }

    private enum Kind: String, Codable {
        case source
        case canvas
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .source:
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            guard !sourceID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw DecodingError.dataCorruptedError(
                    forKey: .sourceID,
                    in: container,
                    debugDescription: "CompositeAnnotationAnchor sourceID must not be empty."
                )
            }
            self = .source(sourceID: sourceID)
        case .canvas:
            self = .canvas
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .source(sourceID):
            try container.encode(Kind.source, forKey: .kind)
            try container.encode(sourceID, forKey: .sourceID)
        case .canvas:
            try container.encode(Kind.canvas, forKey: .kind)
        }
    }
}

/// Visual styling for one `CompositeAnnotation`.
public struct CompositeAnnotationStyle: Codable, Equatable, Hashable, Sendable {
    /// Curated high-contrast callout colours legible on both light and dark footage.
    public static let suggestedHexes = ["#FFD25A", "#FF5484", "#38C7FF", "#52EB8C", "#FFFFFF", "#111318"]
    public static let defaultStrokeWidthFraction: Double = 0.0055
    public static let defaultFillOpacity: Double = 0.14

    public var colorHex: String
    /// Stroke thickness as a fraction of `min(canvasWidth, canvasHeight)`.
    public var strokeWidthFraction: Double
    /// Interior tint opacity for `.highlight` (`0...1`).
    public var fillOpacity: Double
    /// Monotonic style revision incremented when style fields are edited.
    public var revision: Int

    public init(
        colorHex: String = "#FFD25A",
        strokeWidthFraction: Double = CompositeAnnotationStyle.defaultStrokeWidthFraction,
        fillOpacity: Double = CompositeAnnotationStyle.defaultFillOpacity,
        revision: Int = 1
    ) {
        self.colorHex = colorHex
        self.strokeWidthFraction = strokeWidthFraction
        self.fillOpacity = fillOpacity
        self.revision = max(1, revision)
    }

    public static func defaultStyle(for kind: CompositeAnnotationKind) -> CompositeAnnotationStyle {
        CompositeAnnotationStyle(
            colorHex: kind.defaultColorHex,
            strokeWidthFraction: defaultStrokeWidthFraction,
            fillOpacity: kind == .highlight ? defaultFillOpacity : 0.0,
            revision: 1
        )
    }

    private enum CodingKeys: String, CodingKey {
        case colorHex
        case strokeWidthFraction
        case fillOpacity
        case revision
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.colorHex = try container.decodeIfPresent(String.self, forKey: .colorHex) ?? "#FFD25A"
        self.strokeWidthFraction = try container.decodeIfPresent(Double.self, forKey: .strokeWidthFraction)
            ?? Self.defaultStrokeWidthFraction
        self.fillOpacity = try container.decodeIfPresent(Double.self, forKey: .fillOpacity)
            ?? Self.defaultFillOpacity
        self.revision = max(1, try container.decodeIfPresent(Int.self, forKey: .revision) ?? 1)
    }
}

/// One timed teaching callout (Highlight, Arrow, or numbered Step) in a `CompositeProject` (Plan 154).
public struct CompositeAnnotation: Codable, Equatable, Hashable, Identifiable, Sendable {
    public static let defaultDurationSeconds: Double = 3.0
    public static let minimumDurationSeconds: Double = 0.1
    public static let defaultFadeSeconds: Double = 0.15
    public static let minimumSizeFraction: Double = 0.02

    public var id: String
    public var kind: CompositeAnnotationKind
    public var anchor: CompositeAnnotationAnchor
    /// Inclusive start time (source-native seconds when `.source`, master timeline seconds when `.canvas`).
    public var startSeconds: Double
    /// Exclusive end time (source-native seconds when `.source`, master timeline seconds when `.canvas`).
    public var endSeconds: Double
    /// Normalized top-left `0...1` bounding rectangle (highlight box, step badge bounds, or arrow bounds).
    public var rect: CompositeRect
    /// Normalized top-left `0...1` tail point for `.arrow` annotations.
    public var arrowStart: CompositePoint?
    /// Normalized top-left `0...1` tip point for `.arrow` annotations.
    public var arrowEnd: CompositePoint?
    /// Optional short text label shown beside the callout.
    public var label: String?
    /// Entrance fade duration in seconds (`0` for hard cut-in).
    public var fadeInSeconds: Double
    /// Exit fade duration in seconds (`0` for hard cut-out).
    public var fadeOutSeconds: Double
    public var style: CompositeAnnotationStyle

    public init(
        id: String,
        kind: CompositeAnnotationKind,
        anchor: CompositeAnnotationAnchor,
        startSeconds: Double,
        endSeconds: Double,
        rect: CompositeRect,
        arrowStart: CompositePoint? = nil,
        arrowEnd: CompositePoint? = nil,
        label: String? = nil,
        fadeInSeconds: Double = CompositeAnnotation.defaultFadeSeconds,
        fadeOutSeconds: Double = CompositeAnnotation.defaultFadeSeconds,
        style: CompositeAnnotationStyle? = nil
    ) {
        self.id = id
        self.kind = kind
        self.anchor = anchor
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
        self.rect = rect
        self.arrowStart = arrowStart
        self.arrowEnd = arrowEnd
        self.label = label
        self.fadeInSeconds = fadeInSeconds
        self.fadeOutSeconds = fadeOutSeconds
        self.style = style ?? .defaultStyle(for: kind)
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case kind
        case anchor
        case startSeconds
        case endSeconds
        case rect
        case arrowStart
        case arrowEnd
        case label
        case fadeInSeconds
        case fadeOutSeconds
        case style
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        let kind = try container.decode(CompositeAnnotationKind.self, forKey: .kind)
        self.kind = kind
        self.anchor = try container.decode(CompositeAnnotationAnchor.self, forKey: .anchor)
        self.startSeconds = try container.decode(Double.self, forKey: .startSeconds)
        self.endSeconds = try container.decode(Double.self, forKey: .endSeconds)
        self.rect = try container.decode(CompositeRect.self, forKey: .rect)
        self.arrowStart = try container.decodeIfPresent(CompositePoint.self, forKey: .arrowStart)
        self.arrowEnd = try container.decodeIfPresent(CompositePoint.self, forKey: .arrowEnd)
        self.label = try container.decodeIfPresent(String.self, forKey: .label)
        self.fadeInSeconds = try container.decodeIfPresent(Double.self, forKey: .fadeInSeconds)
            ?? Self.defaultFadeSeconds
        self.fadeOutSeconds = try container.decodeIfPresent(Double.self, forKey: .fadeOutSeconds)
            ?? Self.defaultFadeSeconds
        self.style = try container.decodeIfPresent(CompositeAnnotationStyle.self, forKey: .style)
            ?? .defaultStyle(for: kind)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(kind, forKey: .kind)
        try container.encode(anchor, forKey: .anchor)
        try container.encode(startSeconds, forKey: .startSeconds)
        try container.encode(endSeconds, forKey: .endSeconds)
        try container.encode(rect, forKey: .rect)
        try container.encodeIfPresent(arrowStart, forKey: .arrowStart)
        try container.encodeIfPresent(arrowEnd, forKey: .arrowEnd)
        try container.encodeIfPresent(label, forKey: .label)
        try container.encode(fadeInSeconds, forKey: .fadeInSeconds)
        try container.encode(fadeOutSeconds, forKey: .fadeOutSeconds)
        try container.encode(style, forKey: .style)
    }

    public var durationSeconds: Double {
        max(0, endSeconds - startSeconds)
    }

    public var trimmedLabel: String? {
        guard let label else { return nil }
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Resolved arrow tail in normalized top-left `0...1` space.
    public var effectiveArrowStart: CompositePoint {
        arrowStart ?? CompositePoint(x: rect.x, y: rect.y + rect.height)
    }

    /// Resolved arrow tip in normalized top-left `0...1` space.
    public var effectiveArrowEnd: CompositePoint {
        arrowEnd ?? CompositePoint(x: rect.x + rect.width, y: rect.y)
    }

    /// Builds a valid non-empty normalized bounding rectangle spanning `start` and `end`.
    public static func boundingRect(from start: CompositePoint, to end: CompositePoint) -> CompositeRect {
        let s = start.clampedToUnit()
        let e = end.clampedToUnit()
        let minX = min(s.x, e.x)
        let minY = min(s.y, e.y)
        let rawW = max(abs(e.x - s.x), 0.002)
        let rawH = max(abs(e.y - s.y), 0.002)
        let x = min(minX, 1.0 - rawW)
        let y = min(minY, 1.0 - rawH)
        return CompositeRect(
            x: max(0, x),
            y: max(0, y),
            width: min(1.0 - max(0, x), rawW),
            height: min(1.0 - max(0, y), rawH)
        )
    }

    /// Clamps a normalized rectangle inside `0...1` with minimum size `minSize`.
    public static func clampedRect(_ rect: CompositeRect, minSize: Double = minimumSizeFraction) -> CompositeRect {
        let w = min(1.0, max(minSize, rect.width.isFinite ? rect.width : minSize))
        let h = min(1.0, max(minSize, rect.height.isFinite ? rect.height : minSize))
        let x = min(1.0 - w, max(0.0, rect.x.isFinite ? rect.x : 0.0))
        let y = min(1.0 - h, max(0.0, rect.y.isFinite ? rect.y : 0.0))
        return CompositeRect(x: x, y: y, width: w, height: h)
    }

    /// Creates a newly placed callout with sensible defaults for `kind` at `startSeconds`.
    public static func makeDefault(
        id: String,
        kind: CompositeAnnotationKind,
        anchor: CompositeAnnotationAnchor,
        startSeconds: Double,
        durationSeconds: Double = defaultDurationSeconds,
        label: String? = nil,
        fadeInSeconds: Double = defaultFadeSeconds,
        fadeOutSeconds: Double = defaultFadeSeconds,
        style: CompositeAnnotationStyle? = nil
    ) -> CompositeAnnotation {
        let start = startSeconds.isFinite ? max(0, startSeconds) : 0
        let duration = durationSeconds.isFinite ? max(minimumDurationSeconds, durationSeconds) : defaultDurationSeconds
        let end = start + duration
        switch kind {
        case .highlight:
            return CompositeAnnotation(
                id: id,
                kind: .highlight,
                anchor: anchor,
                startSeconds: start,
                endSeconds: end,
                rect: CompositeRect(x: 0.30, y: 0.30, width: 0.28, height: 0.20),
                label: label,
                fadeInSeconds: fadeInSeconds,
                fadeOutSeconds: fadeOutSeconds,
                style: style
            )
        case .arrow:
            let tail = CompositePoint(x: 0.28, y: 0.34)
            let tip = CompositePoint(x: 0.50, y: 0.48)
            return CompositeAnnotation(
                id: id,
                kind: .arrow,
                anchor: anchor,
                startSeconds: start,
                endSeconds: end,
                rect: boundingRect(from: tail, to: tip),
                arrowStart: tail,
                arrowEnd: tip,
                label: label,
                fadeInSeconds: fadeInSeconds,
                fadeOutSeconds: fadeOutSeconds,
                style: style
            )
        case .step:
            return CompositeAnnotation(
                id: id,
                kind: .step,
                anchor: anchor,
                startSeconds: start,
                endSeconds: end,
                rect: CompositeRect(x: 0.45, y: 0.42, width: 0.08, height: 0.14),
                label: label,
                fadeInSeconds: fadeInSeconds,
                fadeOutSeconds: fadeOutSeconds,
                style: style
            )
        }
    }

    /// Evaluates visibility opacity (`0...1`) at `timeSeconds` in the annotation's own time base
    /// (source-native seconds for `.source`, master timeline seconds for `.canvas`).
    ///
    /// Visibility uses the half-open interval `[startSeconds, endSeconds)`. When `fadeInSeconds` or
    /// `fadeOutSeconds` is positive, the ramp is sampled at the midpoint of the video frame starting at
    /// `timeSeconds` so the first and last visible samples are both visibly drawn and symmetric, while
    /// samples just before `startSeconds` or at/after `endSeconds` evaluate to `0`.
    public func opacity(at timeSeconds: Double, frameDurationSeconds: Double = 1.0 / 30.0) -> Double {
        let epsilon = 1e-6
        guard timeSeconds.isFinite,
              startSeconds.isFinite,
              endSeconds.isFinite,
              endSeconds > startSeconds + epsilon,
              timeSeconds >= startSeconds - epsilon,
              timeSeconds < endSeconds - epsilon else {
            return 0
        }
        let duration = endSeconds - startSeconds
        let dt = (frameDurationSeconds.isFinite && frameDurationSeconds > 0) ? frameDurationSeconds : (1.0 / 30.0)
        let remaining = max(0, endSeconds - timeSeconds)
        let sampleMidOffset = min(dt * 0.5, remaining * 0.5)
        let sampleMid = min(endSeconds, max(startSeconds, timeSeconds + sampleMidOffset))

        let effectiveIn = min(max(0, fadeInSeconds.isFinite ? fadeInSeconds : 0), duration * 0.5)
        let effectiveOut = min(max(0, fadeOutSeconds.isFinite ? fadeOutSeconds : 0), duration * 0.5)

        let inFactor = effectiveIn > epsilon
            ? min(1.0, max(0.0, (sampleMid - startSeconds) / effectiveIn))
            : 1.0
        let outFactor = effectiveOut > epsilon
            ? min(1.0, max(0.0, (endSeconds - sampleMid) / effectiveOut))
            : 1.0
        return min(inFactor, outFactor)
    }

    /// Returns a human-readable display title (for lists, Undo labels, and VoiceOver).
    fileprivate func displayTitle(stepNumber: Int?) -> String {
        let base = stepNumber.map { "\(kind.title) \($0)" } ?? kind.title
        if let text = trimmedLabel {
            return "\(base) · \(text)"
        }
        return base
    }
}

// MARK: - Placement in Time

/// A callout as the master timeline shows it. Times and step numbers are worked out from the project, never saved,
/// so no edit can leave them out of date.
public struct CompositePlacedAnnotation: Equatable, Identifiable, Sendable {
    public var annotation: CompositeAnnotation
    /// Master seconds.
    public var startSeconds: Double
    public var endSeconds: Double
    /// 1, 2, 3… in time order, for steps that show.
    public var stepNumber: Int?
    /// False when the part of the recording it belongs to is cut away.
    public var isShown: Bool

    public init(
        _ annotation: CompositeAnnotation,
        startSeconds: Double? = nil,
        endSeconds: Double? = nil,
        stepNumber: Int? = nil,
        isShown: Bool = true
    ) {
        self.annotation = annotation
        self.startSeconds = startSeconds ?? annotation.startSeconds
        self.endSeconds = endSeconds ?? annotation.endSeconds
        self.stepNumber = stepNumber
        self.isShown = isShown
    }

    public var id: String { annotation.id }
    public var displayTitle: String { annotation.displayTitle(stepNumber: stepNumber) }

    /// Whether it can be on screen at `masterSeconds`.
    public func covers(masterSeconds: Double) -> Bool {
        isShown && masterSeconds >= startSeconds - 1e-3 && masterSeconds < endSeconds
    }
}

// MARK: - CompositeProject Annotation Helpers

extension CompositeProject {
    /// Every callout on the master timeline, in time order, with its step number.
    ///
    /// `clock` knows each recording's own cuts and speed changes, so pass a plan's when there is one
    /// (`CompositePlan.annotations`). Without it only offsets and trims count.
    public func placedAnnotations(clock: MultiSourceTimelineClock? = nil) -> [CompositePlacedAnnotation] {
        guard !annotations.isEmpty else { return [] }
        var placed = annotations.map { annotation in
            if let range = masterRange(of: annotation, clock: clock), range.upperBound > 1e-6 {
                return CompositePlacedAnnotation(
                    annotation, startSeconds: max(0, range.lowerBound), endSeconds: range.upperBound
                )
            }
            let start = annotation.anchor.sourceID.flatMap(source(forID:)).map {
                Self.masterTime(for: $0, atNativeSeconds: annotation.startSeconds)
            } ?? annotation.startSeconds
            return CompositePlacedAnnotation(
                annotation, startSeconds: max(0, start), endSeconds: max(0, start), isShown: false
            )
        }
        placed.sort { lhs, rhs in
            if abs(lhs.startSeconds - rhs.startSeconds) > 1e-6 { return lhs.startSeconds < rhs.startSeconds }
            if abs(lhs.endSeconds - rhs.endSeconds) > 1e-6 { return lhs.endSeconds < rhs.endSeconds }
            return lhs.id < rhs.id
        }
        var step = 0
        for index in placed.indices where placed[index].annotation.kind == .step && placed[index].isShown {
            step += 1
            placed[index].stepNumber = step
        }
        return placed
    }

    /// From the first to the last master time the callout can show, or `nil` when its part of the recording is cut away.
    private func masterRange(of annotation: CompositeAnnotation, clock: MultiSourceTimelineClock?) -> ClosedRange<Double>? {
        guard annotation.endSeconds > annotation.startSeconds else { return nil }
        guard let sourceID = annotation.anchor.sourceID else { return annotation.startSeconds...annotation.endSeconds }
        guard let source = source(forID: sourceID) else { return nil }
        guard let clock else {
            let start = max(annotation.startSeconds, source.trimStartSeconds ?? 0)
            let end = min(annotation.endSeconds, source.trimEndSeconds ?? .infinity)
            guard end > start else { return nil }
            let from = Self.masterTime(for: source, atNativeSeconds: start)
            let to = Self.masterTime(for: source, atNativeSeconds: end)
            return to > from + 1e-6 ? from...to : nil
        }
        guard let timeline = clock.source(for: SourceSlotID(sourceID)) else { return nil }
        let offset = timeline.masterOffset.seconds
        if source.isStillImage {
            let end = min(annotation.endSeconds, timeline.timeMap.editedDuration.seconds)
            guard end > annotation.startSeconds else { return nil }
            return (offset + annotation.startSeconds)...(offset + end)
        }
        let shown = timeline.timeMap.visibleEditedRanges(forSourceRange: CMTimeRange(
            start: TimelineEdits.roundedTime(annotation.startSeconds),
            end: TimelineEdits.roundedTime(annotation.endSeconds)
        ))
        guard let start = shown.map(\.start.seconds).min(), let end = shown.map(\.end.seconds).max(), end > start else {
            return nil
        }
        return (offset + start)...(offset + end)
    }

    /// The time in `anchor`'s own time base that plays at `masterSeconds`. Before and after a recording it carries on
    /// at normal speed.
    public func anchorSeconds(
        for anchor: CompositeAnnotationAnchor,
        atMasterSeconds masterSeconds: Double,
        clock: MultiSourceTimelineClock?
    ) -> Double {
        guard let source = anchor.sourceID.flatMap(source(forID:)) else { return max(0, masterSeconds) }
        let linear = max(0, Self.nativeTime(for: source, atMasterSeconds: masterSeconds))
        guard let timeline = clock?.source(for: SourceSlotID(source.id)) else { return linear }
        let local = masterSeconds - timeline.masterOffset.seconds
        if source.isStillImage { return max(0, local) }
        let map = timeline.timeMap
        let playable = map.segments.filter { $0.kind != .gap }
        guard let first = playable.first, let last = playable.last else { return linear }
        if local < 0 { return max(0, first.sourceStartTime.seconds + local) }
        if local >= map.editedDuration.seconds {
            return last.sourceEndTime.seconds + (local - map.editedDuration.seconds)
        }
        guard let sample = map.primarySample(atEditedTime: TimelineEdits.roundedTime(local)), sample.kind != .gap,
              sample.sourceTime.isNumeric else { return linear }
        return max(0, sample.sourceTime.seconds)
    }

    /// Looks up one annotation by identifier.
    public func annotation(forID id: String) -> CompositeAnnotation? {
        annotations.first { $0.id == id }
    }

    /// Generates a deterministic unique annotation identifier (`highlight-1`, `arrow-1`, `step-1`, ...).
    public func nextAnnotationID(for kind: CompositeAnnotationKind) -> String {
        let existing = Set(annotations.map(\.id))
        let prefix = kind.rawValue
        var counter = 1
        while existing.contains("\(prefix)-\(counter)") {
            counter += 1
        }
        return "\(prefix)-\(counter)"
    }

    /// Takes `annotations` from another version of this project. Ones on a recording it doesn't have go, or move to
    /// the one `replacement` names.
    public func takingAnnotations(
        _ incoming: [CompositeAnnotation],
        replacement: (String) -> String? = { _ in nil }
    ) -> CompositeProject {
        var copy = self
        copy.annotations = incoming.compactMap { annotation in
            guard let sourceID = annotation.anchor.sourceID, source(forID: sourceID)?.role.isVisual != true else {
                return annotation
            }
            guard let next = replacement(sourceID) else { return nil }
            var moved = annotation
            moved.anchor = .source(sourceID: next)
            return moved
        }
        return copy
    }

    /// Returns a copy with `annotation` added (or replaced by id).
    public func addingAnnotation(_ annotation: CompositeAnnotation) -> CompositeProject {
        var copy = self
        var normalized = annotation
        if normalized.kind == .arrow {
            normalized.rect = CompositeAnnotation.boundingRect(
                from: normalized.effectiveArrowStart,
                to: normalized.effectiveArrowEnd
            )
        }
        if let idx = copy.annotations.firstIndex(where: { $0.id == normalized.id }) {
            copy.annotations[idx] = normalized
        } else {
            copy.annotations.append(normalized)
        }
        return copy
    }

    /// Returns a copy with annotation `id` updated via `mutate`.
    public func updatingAnnotation(id: String, _ mutate: (inout CompositeAnnotation) -> Void) -> CompositeProject {
        guard let idx = annotations.firstIndex(where: { $0.id == id }) else { return self }
        var copy = self
        mutate(&copy.annotations[idx])
        if copy.annotations[idx].kind == .arrow {
            let start = copy.annotations[idx].effectiveArrowStart.clampedToUnit()
            let end = copy.annotations[idx].effectiveArrowEnd.clampedToUnit()
            copy.annotations[idx].arrowStart = start
            copy.annotations[idx].arrowEnd = end
            copy.annotations[idx].rect = CompositeAnnotation.boundingRect(from: start, to: end)
        } else {
            copy.annotations[idx].rect = CompositeAnnotation.clampedRect(copy.annotations[idx].rect)
            copy.annotations[idx].arrowStart = nil
            copy.annotations[idx].arrowEnd = nil
        }
        return copy
    }

    /// Returns a copy with annotation `id` removed.
    public func removingAnnotation(id: String) -> CompositeProject {
        guard annotations.contains(where: { $0.id == id }) else { return self }
        var copy = self
        copy.annotations.removeAll { $0.id == id }
        return copy
    }

    /// Validates `annotations` invariants; invoked by `CompositeProject.validate()`.
    /// Leave out `validSourceIDs` for annotations that aren't in a project yet, as in a workflow.
    package static func validateAnnotations(_ annotations: [CompositeAnnotation], validSourceIDs: Set<String>? = nil) throws {
        var seenIDs: Set<String> = []
        for annotation in annotations {
            guard !annotation.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CompositeProjectError.validationFailed("CompositeAnnotation id must not be empty.")
            }
            guard seenIDs.insert(annotation.id).inserted else {
                throw CompositeProjectError.validationFailed("Duplicate CompositeAnnotation id '\(annotation.id)'.")
            }
            guard annotation.startSeconds.isFinite, annotation.startSeconds >= 0 else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' startSeconds must be finite and non-negative."
                )
            }
            guard annotation.endSeconds.isFinite, annotation.endSeconds > annotation.startSeconds else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' endSeconds (\(annotation.endSeconds)) must be greater than startSeconds (\(annotation.startSeconds))."
                )
            }
            guard annotation.fadeInSeconds.isFinite, annotation.fadeInSeconds >= 0,
                  annotation.fadeOutSeconds.isFinite, annotation.fadeOutSeconds >= 0 else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' fade durations must be finite and non-negative."
                )
            }
            guard isValidNormalizedRect(annotation.rect) else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' rect must be a non-empty normalised rectangle within 0...1."
                )
            }
            if annotation.kind == .arrow {
                if let start = annotation.arrowStart, !start.isNormalized {
                    throw CompositeProjectError.validationFailed(
                        "Annotation '\(annotation.id)' arrowStart must be within 0...1."
                    )
                }
                if let end = annotation.arrowEnd, !end.isNormalized {
                    throw CompositeProjectError.validationFailed(
                        "Annotation '\(annotation.id)' arrowEnd must be within 0...1."
                    )
                }
            }
            if case let .source(sourceID) = annotation.anchor, validSourceIDs?.contains(sourceID) == false {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' references unknown sourceID '\(sourceID)'."
                )
            }
            guard annotation.style.strokeWidthFraction.isFinite,
                  annotation.style.strokeWidthFraction > 0,
                  annotation.style.strokeWidthFraction <= 0.25 else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' strokeWidthFraction must be finite and within (0, 0.25]."
                )
            }
            guard annotation.style.fillOpacity.isFinite,
                  (0.0...1.0).contains(annotation.style.fillOpacity) else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' fillOpacity must be finite and within 0...1."
                )
            }
            guard CompositeRenderer.parseHexColor(annotation.style.colorHex) != nil else {
                throw CompositeProjectError.validationFailed(
                    "Annotation '\(annotation.id)' style colorHex '\(annotation.style.colorHex)' is not a valid hex colour."
                )
            }
        }
    }
}
