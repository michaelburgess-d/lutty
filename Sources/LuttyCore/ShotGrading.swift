import CoreMedia
import Foundation

/// Sparse manual per-shot Picture slider deltas applied additively on top of clip Picture adjustments.
public struct ShotPictureDelta: Codable, Equatable, Hashable, Sendable {
    public enum Control: String, CaseIterable, Hashable, Sendable {
        case exposure
        case contrast
        case brilliance
        case blackPoint
        case saturation
        case vibrance
        case highlights
        case shadows
        case warmth
        case tint
        case definition
        case noiseReduction
        case sharpness
        case vignette

        public var keyPath: WritableKeyPath<PictureAdjustments, Double> {
            switch self {
            case .exposure: return \.exposure
            case .contrast: return \.contrast
            case .brilliance: return \.brilliance
            case .blackPoint: return \.blackPoint
            case .saturation: return \.saturation
            case .vibrance: return \.vibrance
            case .highlights: return \.highlights
            case .shadows: return \.shadows
            case .warmth: return \.warmth
            case .tint: return \.tint
            case .definition: return \.definition
            case .noiseReduction: return \.noiseReduction
            case .sharpness: return \.sharpness
            case .vignette: return \.vignette
            }
        }

        public var range: ClosedRange<Double> {
            switch self {
            case .exposure: return -4...4
            case .contrast, .brilliance, .blackPoint, .saturation, .vibrance,
                 .highlights, .shadows, .warmth, .tint:
                return -1...1
            case .definition, .noiseReduction, .sharpness, .vignette:
                return 0...1
            }
        }

        public var deltaRange: ClosedRange<Double> {
            let span = range.upperBound - range.lowerBound
            return -span...span
        }

        public func accepts(_ offset: Double) -> Bool {
            offset.isFinite && deltaRange.contains(offset)
        }
    }

    public private(set) var offsets: [Control: Double]

    public init() {
        self.offsets = [:]
    }

    public init(offsets: [Control: Double]) throws {
        var normalized: [Control: Double] = [:]
        for (control, value) in offsets {
            guard control.accepts(value) else {
                throw LuttyError.message("Shot Picture delta for \(control.rawValue) is out of range.")
            }
            if value != 0 {
                normalized[control] = value
            }
        }
        self.offsets = normalized
    }

    public var isEmpty: Bool { offsets.isEmpty }

    public subscript(_ control: Control) -> Double? {
        offsets[control]
    }

    public mutating func set(_ value: Double?, for control: Control) throws {
        guard let value else {
            offsets.removeValue(forKey: control)
            return
        }
        guard control.accepts(value) else {
            throw LuttyError.message("Shot Picture delta for \(control.rawValue) is out of range.")
        }
        if value == 0 {
            offsets.removeValue(forKey: control)
        } else {
            offsets[control] = value
        }
    }

    public func validate() throws {
        for (control, value) in offsets {
            guard control.accepts(value), value != 0 else {
                throw LuttyError.message("Shot Picture delta for \(control.rawValue) is invalid.")
            }
        }
    }

    /// Adds every non-zero delta onto `picture` and clamps once per affected slider.
    public func applying(to picture: PictureAdjustments) -> PictureAdjustments {
        guard !offsets.isEmpty else { return picture }
        var result = picture
        for (control, offset) in offsets {
            let keyPath = control.keyPath
            let base = PictureAdjustments.clamp(picture[keyPath: keyPath], to: control.range)
            result[keyPath: keyPath] = PictureAdjustments.clamp(base + offset, to: control.range)
        }
        return result
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let values = try container.decode([String: Double].self)
        var parsed: [Control: Double] = [:]
        for (key, value) in values {
            guard let control = Control(rawValue: key), control.accepts(value) else {
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "Invalid shot Picture delta field or value.")
            }
            if value != 0 {
                parsed[control] = value
            }
        }
        try self.init(offsets: parsed)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Dictionary(uniqueKeysWithValues: offsets.map { ($0.key.rawValue, $0.value) }))
    }
}

private struct ShotGradingCodingKey: CodingKey {
    let stringValue: String
    var intValue: Int? { nil }

    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// Manual per-shot grade override attached to one stable timeline `Section.id`.
public struct ShotGradeOverride: Codable, Equatable, Hashable, Sendable {
    public var pictureDelta: ShotPictureDelta? {
        didSet {
            if pictureDelta?.isEmpty == true { pictureDelta = nil }
        }
    }
    /// Per-shot editable Shot Match layer that replaces any clip-level `Grade.shotMatch` for this shot.
    public var shotMatch: ShotMatchLayer?

    public init(pictureDelta: ShotPictureDelta? = nil, shotMatch: ShotMatchLayer? = nil) {
        self.pictureDelta = pictureDelta?.isEmpty == true ? nil : pictureDelta
        self.shotMatch = shotMatch
    }

    public var isEmpty: Bool { (pictureDelta?.isEmpty ?? true) && shotMatch == nil }

    public func validate() throws {
        try pictureDelta?.validate()
    }

    private enum CodingKeys: String, CodingKey {
        case pictureDelta
        case shotMatch
    }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.container(keyedBy: ShotGradingCodingKey.self)
        if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
            throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                    debugDescription: "Unknown shot grade field \(unknown.stringValue)."))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decoded = try container.decodeIfPresent(ShotPictureDelta.self, forKey: .pictureDelta)
        self.pictureDelta = decoded?.isEmpty == true ? nil : decoded
        self.shotMatch = try container.decodeIfPresent(ShotMatchLayer.self, forKey: .shotMatch)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let pictureDelta, !pictureDelta.isEmpty {
            try container.encode(pictureDelta, forKey: .pictureDelta)
        }
        if let shotMatch {
            try container.encode(shotMatch, forKey: .shotMatch)
        }
    }
}

/// Sparse map of stable source `Section.id` values to manual per-shot overrides.
public struct ShotGrades: Codable, Equatable, Hashable, Sendable {
    public private(set) var overrides: [UUID: ShotGradeOverride]

    public init() {
        self.overrides = [:]
    }

    public init(overrides: [UUID: ShotGradeOverride]) throws {
        var normalized: [UUID: ShotGradeOverride] = [:]
        for (id, override) in overrides {
            try override.validate()
            if !override.isEmpty {
                normalized[id] = override
            }
        }
        self.overrides = normalized
    }

    public var isEmpty: Bool { overrides.isEmpty }
    public var count: Int { overrides.count }
    public var sectionIDs: Set<UUID> { Set(overrides.keys) }

    public subscript(_ sectionID: UUID) -> ShotGradeOverride? {
        overrides[sectionID]
    }

    public func pictureDelta(for sectionID: UUID?) -> ShotPictureDelta? {
        guard let sectionID else { return nil }
        return overrides[sectionID]?.pictureDelta
    }

    public func shotMatch(for sectionID: UUID?) -> ShotMatchLayer? {
        guard let sectionID else { return nil }
        return overrides[sectionID]?.shotMatch
    }

    public mutating func setShotMatch(_ match: ShotMatchLayer?, for sectionID: UUID) {
        guard let match else {
            if var existing = overrides[sectionID] {
                existing.shotMatch = nil
                if existing.isEmpty {
                    overrides.removeValue(forKey: sectionID)
                } else {
                    overrides[sectionID] = existing
                }
            }
            return
        }
        var existing = overrides[sectionID] ?? ShotGradeOverride()
        existing.shotMatch = match
        overrides[sectionID] = existing
    }

    /// These with every Shot Match reference that `newPath` has a new place for.
    func movingReferences(_ newPath: (String) -> String?) -> ShotGrades {
        var next = self
        for (id, override) in overrides {
            if let moved = override.shotMatch?.movingReference(newPath) { next.overrides[id]?.shotMatch = moved }
        }
        return next
    }

    public mutating func setOverride(_ override: ShotGradeOverride?, for sectionID: UUID) throws {
        guard let override, !override.isEmpty else {
            overrides.removeValue(forKey: sectionID)
            return
        }
        try override.validate()
        overrides[sectionID] = override
    }

    public mutating func setPictureDelta(_ delta: ShotPictureDelta?, for sectionID: UUID) throws {
        guard let delta, !delta.isEmpty else {
            if var existing = overrides[sectionID] {
                existing.pictureDelta = nil
                if existing.isEmpty {
                    overrides.removeValue(forKey: sectionID)
                } else {
                    overrides[sectionID] = existing
                }
            }
            return
        }
        try delta.validate()
        var existing = overrides[sectionID] ?? ShotGradeOverride()
        existing.pictureDelta = delta
        overrides[sectionID] = existing
    }

    public mutating func reset(sectionID: UUID) {
        overrides.removeValue(forKey: sectionID)
    }

    public mutating func resetAll() {
        overrides.removeAll()
    }

    /// True when at least one shot carries a manual Picture delta override (ignoring Shot Match-only entries).
    public var hasAnyPictureDelta: Bool {
        overrides.values.contains { $0.pictureDelta != nil }
    }

    /// Number of shots with a manual Picture delta override (ignoring Shot Match-only entries).
    public var pictureDeltaCount: Int {
        overrides.values.count { $0.pictureDelta != nil }
    }

    /// Clears only the manual Picture delta for `sectionID`, preserving any per-shot `ShotMatchLayer`.
    public mutating func resetPictureDelta(for sectionID: UUID) {
        guard var existing = overrides[sectionID], existing.pictureDelta != nil else { return }
        existing.pictureDelta = nil
        if existing.isEmpty {
            overrides.removeValue(forKey: sectionID)
        } else {
            overrides[sectionID] = existing
        }
    }

    /// Clears all manual Picture deltas across every shot while preserving per-shot `ShotMatchLayer` overrides.
    public mutating func resetAllPictureDeltas() {
        var next: [UUID: ShotGradeOverride] = [:]
        next.reserveCapacity(overrides.count)
        for (id, var override) in overrides {
            override.pictureDelta = nil
            if !override.isEmpty {
                next[id] = override
            }
        }
        overrides = next
    }

    public mutating func copyOverride(from sourceID: UUID, to targetID: UUID) {
        guard sourceID != targetID else { return }
        if let source = overrides[sourceID], !source.isEmpty {
            overrides[targetID] = source
        } else {
            overrides.removeValue(forKey: targetID)
        }
    }

    public mutating func prune(retaining sectionIDs: Set<UUID>) {
        overrides = overrides.filter { sectionIDs.contains($0.key) && !$0.value.isEmpty }
    }

    public func validate() throws {
        for override in overrides.values {
            try override.validate()
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode([String: ShotGradeOverride].self)
        var parsed: [UUID: ShotGradeOverride] = [:]
        for (key, value) in raw {
            guard let id = UUID(uuidString: key) else {
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "Invalid shot identifier \(key).")
            }
            guard parsed[id] == nil else {
                throw DecodingError.dataCorruptedError(in: container,
                                                       debugDescription: "Duplicate shot identifier \(key).")
            }
            try value.validate()
            if !value.isEmpty {
                parsed[id] = value
            }
        }
        self.overrides = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        let encoded = Dictionary(uniqueKeysWithValues: overrides.compactMap { id, value -> (String, ShotGradeOverride)? in
            guard !value.isEmpty else { return nil }
            return (id.uuidString, value)
        })
        try container.encode(encoded)
    }
}

/// Resolves the single owning `Section.id` for a displayed or decoded frame against a snapped segment map.
public enum ShotFrameOwner: Sendable {
    public enum BoundaryMode: Sendable {
        /// Half-open `[start, end)` everywhere, including excluding exact timeline end.
        case stream
        /// Half-open `[start, end)` on interior cuts; exact timeline end pins to the final segment unless it is a gap.
        case point
    }

    /// Resolves the owning source `Section.id` at an exact edited `CMTime`.
    /// Interior cuts belong to the incoming segment; held frames use their owning `sectionID`; gaps have no owner.
    public static func sectionID(at time: CMTime, in segments: [TimelineSegment], mode: BoundaryMode) -> UUID? {
        guard TimelineTimeMath.isTimelineTime(time), time >= .zero, let last = segments.last else { return nil }
        if time >= last.endTime {
            guard mode == .point, time == last.endTime else { return nil }
            return last.isGap ? nil : last.sectionID
        }
        var lower = segments.startIndex
        var upper = segments.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].endTime <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower < segments.endIndex else { return nil }
        let segment = segments[lower]
        guard segment.startTime <= time, time < segment.endTime, !segment.isGap else { return nil }
        return segment.sectionID
    }

    /// Resolves the owning source `Section.id` at an edited time in seconds.
    public static func sectionID(at seconds: Double, in segments: [TimelineSegment], mode: BoundaryMode) -> UUID? {
        guard seconds.isFinite, seconds >= 0, let last = segments.last else { return nil }
        if seconds >= last.end {
            guard mode == .point, seconds == last.end else { return nil }
            return last.isGap ? nil : last.sectionID
        }
        var lower = segments.startIndex
        var upper = segments.endIndex
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if segments[middle].end <= seconds {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        guard lower < segments.endIndex else { return nil }
        let segment = segments[lower]
        guard segment.start <= seconds, seconds < segment.end, !segment.isGap else { return nil }
        return segment.sectionID
    }
}

public extension TimelineEdits {
    /// Carries shot grades atomically from `previous` to `updated`:
    /// - Splits (hand, batch, freeze-induced) copy the parent section's override onto each newly created child section.
    /// - Deletes prune overrides whose section is no longer kept.
    /// - Resetting an edited timeline back to unedited clears all per-shot overrides.
    static func syncShotGrades(_ shotGrades: inout ShotGrades, from previous: TimelineEdits, to updated: TimelineEdits) {
        guard !shotGrades.isEmpty else { return }
        if previous.hasEdits, !updated.hasEdits {
            shotGrades.resetAll()
            return
        }
        let previousSpans = previous.keptSectionSpans
        let updatedSpans = updated.keptSectionSpans
        let previousIDs = Set(previousSpans.map(\.id))
        var next = ShotGrades()
        for span in updatedSpans {
            if previousIDs.contains(span.id) {
                if let existing = shotGrades[span.id] {
                    try? next.setOverride(existing, for: span.id)
                }
            } else if let parent = previousSpans.first(where: { parent in
                span.start >= parent.start && (parent.end.map { span.start < $0 } ?? true)
            }), let inherited = shotGrades[parent.id] {
                try? next.setOverride(inherited, for: span.id)
            }
        }
        shotGrades = next
    }
}

public extension Grade {
    /// Effective Picture adjustments for `sectionID`, preserving clip Picture and Personal Auto order.
    func effectivePicture(for sectionID: UUID?, includeAutoBias: Bool = false) -> PictureAdjustments {
        var resolved = picture
        if includeAutoBias, autoMode != .off, let adjustment = autoAdjustment,
           autoMode == .folderDefault || autoMode == adjustment.mode,
           adjustment.mode != .off, let bias = autoBias {
            resolved = bias.applying(to: resolved)
        }
        if let delta = shotGrades.pictureDelta(for: sectionID) {
            resolved = delta.applying(to: resolved)
        }
        return resolved
    }

    /// Effective Shot Match layer for `sectionID`: a per-shot override replaces the clip-level match.
    func effectiveShotMatch(for sectionID: UUID?) -> ShotMatchLayer? {
        if let sectionID, let overrideMatch = shotGrades.shotMatch(for: sectionID) {
            return overrideMatch
        }
        return shotMatch
    }

    /// Returns a render copy with the shot's manual Picture delta and Shot Match override baked in
    /// (used by surfaces without `pictureOwner`).
    package func resolvingShotPicture(for sectionID: UUID?) -> Grade {
        let delta = shotGrades.pictureDelta(for: sectionID)
        let overrideMatch = shotGrades.shotMatch(for: sectionID)
        guard delta != nil || overrideMatch != nil else { return self }
        var resolved = self
        if let delta {
            if resolved.autoMode != .off, let adjustment = resolved.autoAdjustment,
               resolved.autoMode == .folderDefault || resolved.autoMode == adjustment.mode,
               adjustment.mode != .off, let bias = resolved.autoBias {
                resolved.picture = bias.applying(to: resolved.picture)
                resolved.autoBias = nil
            }
            resolved.picture = delta.applying(to: resolved.picture)
        }
        if let overrideMatch {
            resolved.shotMatch = overrideMatch
        }
        resolved.shotGrades.resetAll()
        return resolved
    }

    /// Splits the timeline and atomically inherits any per-shot override onto the new trailing section.
    @discardableResult
    mutating func splitTimeline(at editedTime: Double, sourceDuration: Double,
                                frameRate: FrameRate? = nil) -> UUID? {
        let previous = timeline
        guard let id = timeline.split(at: editedTime, sourceDuration: sourceDuration, frameRate: frameRate) else {
            return nil
        }
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        return id
    }

    /// Splits the timeline at an exact rational edited time and atomically inherits any per-shot override.
    @discardableResult
    mutating func splitTimeline(at editedTime: CMTime, sourceDuration: CMTime) -> UUID? {
        let previous = timeline
        guard let id = timeline.split(at: editedTime, sourceDuration: sourceDuration) else { return nil }
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        return id
    }

    /// Splits the timeline on the nearest video sample and atomically inherits any per-shot override.
    @discardableResult
    mutating func splitTimeline(at editedTime: Double, using frames: VideoFrameTimeline) async throws -> (id: UUID, time: CMTime)? {
        let previous = timeline
        guard let split = try await timeline.split(at: editedTime, using: frames) else { return nil }
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        return split
    }

    /// Applies batch source-time splits and atomically carries overrides onto every newly created section.
    @discardableResult
    package mutating func applyTimelineSplits(atSourceTimes times: [CMTime], using frames: VideoFrameTimeline)
        async throws -> [TimelineEdits.SourceSplit] {
        let previous = timeline
        let splits = try await timeline.applySplits(atSourceTimes: times, using: frames)
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        return splits
    }

    /// Inserts a freeze frame on an exact source sample and atomically carries overrides across any induced split.
    @discardableResult
    mutating func insertTimelineFreezeFrame(at sourceSampleTime: CMTime, duration: CMTime,
                                            sourceDuration: CMTime) -> UUID? {
        let previous = timeline
        guard let id = timeline.insertFreezeFrame(at: sourceSampleTime, duration: duration,
                                                  sourceDuration: sourceDuration) else {
            return nil
        }
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        keepTimedItemsInStep(from: previous, sourceDuration: sourceDuration)
        return id
    }

    /// Inserts a freeze frame at an edited time and atomically carries overrides across any induced split.
    @discardableResult
    mutating func insertTimelineFreezeFrame(atEditedTime editedTime: CMTime, duration: CMTime,
                                            sourceDuration: CMTime, using frames: VideoFrameTimeline) async throws -> UUID? {
        let previous = timeline
        guard let id = try await timeline.insertFreezeFrame(atEditedTime: editedTime, duration: duration,
                                                            sourceDuration: sourceDuration, using: frames) else {
            return nil
        }
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        keepTimedItemsInStep(from: previous, sourceDuration: sourceDuration)
        return id
    }

    /// Deletes a timeline segment and prunes any shot override whose section is no longer kept.
    @discardableResult
    mutating func deleteTimelineSegment(id: UUID, sourceDuration: Double) -> Bool {
        let previous = timeline
        guard timeline.delete(segmentID: id, sourceDuration: sourceDuration) else { return false }
        TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
        keepTimedItemsInStep(from: previous, sourceDuration: TimelineEdits.roundedTime(sourceDuration))
        return true
    }

    /// Resets timeline cuts/retimes and clears all per-shot overrides atomically.
    mutating func resetTimeline() {
        timeline.reset()
        shotGrades.resetAll()
    }

    package func matchesCommittedFieldsExceptShotMatchAndShotGrades(_ other: Grade) -> Bool {
        input == other.input &&
            rendering == other.rendering &&
            technicalLook?.id == other.technicalLook?.id &&
            unresolvedTechnicalStyle == other.unresolvedTechnicalStyle &&
            autoMode == other.autoMode &&
            autoBias == other.autoBias &&
            picture == other.picture &&
            look?.id == other.look?.id &&
            unresolvedCreativeStyle == other.unresolvedCreativeStyle &&
            strength == other.strength &&
            lookLink == other.lookLink &&
            crop == other.crop &&
            cropRectangle == other.cropRectangle &&
            customCropRatio == other.customCropRatio &&
            cropVariants == other.cropVariants &&
            geometry.normalized == other.geometry.normalized &&
            retouch == other.retouch &&
            retouchOperations == other.retouchOperations &&
            styleLayers == other.styleLayers &&
            textOverlays == other.textOverlays &&
            timeline == other.timeline &&
            audio == other.audio &&
            pictureReplacements == other.pictureReplacements &&
            reelCover == other.reelCover
    }

    private func matchesCommittedFieldsExceptPictureAndShotGrades(_ other: Grade) -> Bool {
        input == other.input &&
            rendering == other.rendering &&
            technicalLook?.id == other.technicalLook?.id &&
            unresolvedTechnicalStyle == other.unresolvedTechnicalStyle &&
            autoMode == other.autoMode &&
            autoBias == other.autoBias &&
            shotMatch == other.shotMatch &&
            look?.id == other.look?.id &&
            unresolvedCreativeStyle == other.unresolvedCreativeStyle &&
            strength == other.strength &&
            lookLink == other.lookLink &&
            crop == other.crop &&
            cropRectangle == other.cropRectangle &&
            customCropRatio == other.customCropRatio &&
            cropVariants == other.cropVariants &&
            geometry.normalized == other.geometry.normalized &&
            retouch == other.retouch &&
            retouchOperations == other.retouchOperations &&
            styleLayers == other.styleLayers &&
            textOverlays == other.textOverlays &&
            timeline == other.timeline &&
            audio == other.audio &&
            pictureReplacements == other.pictureReplacements &&
            reelCover == other.reelCover
    }

    /// True when only clip-level `picture` changed relative to `before`, with no other committed field edits.
    package func onlyClipPictureChanged(from before: Grade) -> Bool {
        before.picture != picture &&
            before.shotGrades == shotGrades &&
            matchesCommittedFieldsExceptPictureAndShotGrades(before)
    }

    /// Coalescing key for a single-shot, single-slider manual Picture delta edit, or nil for compound edits.
    package func shotPictureContinuousEditKey(from before: Grade) -> String? {
        guard before.shotGrades != shotGrades,
              before.picture == picture,
              matchesCommittedFieldsExceptPictureAndShotGrades(before) else {
            return nil
        }
        let changedSections = before.shotGrades.sectionIDs.union(shotGrades.sectionIDs).filter { id in
            before.shotGrades[id] != shotGrades[id]
        }
        guard changedSections.count == 1, let sectionID = changedSections.first else { return nil }
        let beforeOverride = before.shotGrades[sectionID] ?? ShotGradeOverride()
        let afterOverride = shotGrades[sectionID] ?? ShotGradeOverride()
        var beforeWithoutPicture = beforeOverride
        beforeWithoutPicture.pictureDelta = nil
        var afterWithoutPicture = afterOverride
        afterWithoutPicture.pictureDelta = nil
        guard beforeWithoutPicture == afterWithoutPicture else { return nil }
        let beforeDelta = beforeOverride.pictureDelta ?? ShotPictureDelta()
        let afterDelta = afterOverride.pictureDelta ?? ShotPictureDelta()
        let changedControls = ShotPictureDelta.Control.allCases.filter {
            (beforeDelta[$0] ?? 0) != (afterDelta[$0] ?? 0)
        }
        guard changedControls.count == 1, let control = changedControls.first else { return nil }
        return "shotPicture.\(sectionID.uuidString).\(control.rawValue)"
    }
}

extension ShotGrades {
    package struct AutomationChange: Codable, Equatable, Sendable {
        package struct RecordedTime: Codable, Equatable, Hashable, Sendable {
            package let value: Int64
            package let timescale: Int32

            package init(_ time: CMTime) {
                self.value = time.value
                self.timescale = time.timescale
            }

            package var time: CMTime { CMTime(value: value, timescale: timescale) }
            package var isValid: Bool { value >= 0 && timescale > 0 }
        }

        package struct SectionChange: Codable, Equatable, Sendable {
            package let start: RecordedTime
            /// Absence identifies the trailing section, extending to the target clip's duration.
            package let end: RecordedTime?
            /// Nil clears the shot's manual Picture override when `updatesPictureDelta` is not `false`.
            package let pictureDelta: ShotPictureDelta?
            /// Omitted (treated as `true`) in v9 workflows and whenever `pictureDelta` changed.
            /// Set to `false` in v11 workflows when only `shotMatch` changed on this section.
            package let updatesPictureDelta: Bool?
            /// Present in v11 workflows when this shot's Shot Match changed (`layer == nil` clears it).
            package let shotMatch: ShotMatchAutomation?

            private enum CodingKeys: String, CodingKey {
                case start, end, pictureDelta, updatesPictureDelta, shotMatch
            }

            package init(start: RecordedTime, end: RecordedTime?, pictureDelta: ShotPictureDelta?,
                         updatesPictureDelta: Bool? = nil, shotMatch: ShotMatchAutomation? = nil) {
                self.start = start
                self.end = end
                self.pictureDelta = pictureDelta?.isEmpty == true ? nil : pictureDelta
                self.updatesPictureDelta = updatesPictureDelta
                self.shotMatch = shotMatch
            }

            package init(from decoder: Decoder) throws {
                let raw = try decoder.container(keyedBy: ShotGradingCodingKey.self)
                if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
                    throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                            debugDescription: "Unknown shot grade step field \(unknown.stringValue)."))
                }
                let fields = try decoder.container(keyedBy: CodingKeys.self)
                start = try fields.decode(RecordedTime.self, forKey: .start)
                end = try fields.decodeIfPresent(RecordedTime.self, forKey: .end)
                let delta = try fields.decodeIfPresent(ShotPictureDelta.self, forKey: .pictureDelta)
                pictureDelta = delta?.isEmpty == true ? nil : delta
                updatesPictureDelta = try fields.decodeIfPresent(Bool.self, forKey: .updatesPictureDelta)
                shotMatch = fields.contains(.shotMatch) ? try fields.decode(ShotMatchAutomation.self, forKey: .shotMatch) : nil
            }

            package func encode(to encoder: Encoder) throws {
                var fields = encoder.container(keyedBy: CodingKeys.self)
                try fields.encode(start, forKey: .start)
                try fields.encodeIfPresent(end, forKey: .end)
                try fields.encodeIfPresent(pictureDelta, forKey: .pictureDelta)
                try fields.encodeIfPresent(updatesPictureDelta, forKey: .updatesPictureDelta)
                try fields.encodeIfPresent(shotMatch, forKey: .shotMatch)
            }

            package var appliesPictureDelta: Bool { updatesPictureDelta ?? true }
            package var changesShotMatch: Bool { shotMatch != nil || updatesPictureDelta != nil }
        }

        package let sections: [SectionChange]

        private enum CodingKeys: String, CodingKey {
            case sections
        }

        package init(sections: [SectionChange]) {
            self.sections = sections
        }

        package init(from decoder: Decoder) throws {
            let raw = try decoder.container(keyedBy: ShotGradingCodingKey.self)
            if let unknown = raw.allKeys.first(where: { CodingKeys(rawValue: $0.stringValue) == nil }) {
                throw DecodingError.dataCorrupted(.init(codingPath: raw.codingPath + [unknown],
                                                        debugDescription: "Unknown shotGrades field \(unknown.stringValue)."))
            }
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            sections = try fields.decode([SectionChange].self, forKey: .sections)
        }

        package var requiresSourceDuration: Bool {
            sections.contains { $0.start.value > 0 || $0.end != nil }
        }

        package var changesShotMatch: Bool {
            sections.contains(where: \.changesShotMatch)
        }

        package static func capture(before: ShotGrades, beforeTimeline: TimelineEdits,
                                    after: ShotGrades, afterTimeline: TimelineEdits,
                                    resetCuts: Bool) -> Self? {
            var baseline = before
            if resetCuts, !afterTimeline.hasEdits, beforeTimeline.hasEdits {
                baseline.resetAll()
            } else {
                TimelineEdits.syncShotGrades(&baseline, from: beforeTimeline, to: afterTimeline)
            }
            let changes: [SectionChange] = afterTimeline.keptSectionSpans.compactMap { span in
                let beforeDelta = baseline.pictureDelta(for: span.id)
                let afterDelta = after.pictureDelta(for: span.id)
                let beforeMatch = baseline.shotMatch(for: span.id)
                let afterMatch = after.shotMatch(for: span.id)
                let pictureChanged = beforeDelta != afterDelta
                let matchChanged = beforeMatch != afterMatch
                guard pictureChanged || matchChanged else { return nil }
                return SectionChange(
                    start: RecordedTime(span.start),
                    end: span.end.map(RecordedTime.init),
                    pictureDelta: pictureChanged ? afterDelta : nil,
                    updatesPictureDelta: pictureChanged ? nil : false,
                    shotMatch: matchChanged ? ShotMatchAutomation(layer: afterMatch) : nil
                )
            }
            return changes.isEmpty ? nil : Self(sections: changes)
        }

        package func validate() throws {
            guard !sections.isEmpty, sections.count <= 4_096 else {
                throw LuttyError.message("The workflow contains invalid per-shot Picture edits.")
            }
            var starts: [CMTime] = []
            starts.reserveCapacity(sections.count)
            for change in sections {
                guard change.start.isValid,
                      change.end.map({ $0.isValid && $0.time > change.start.time }) ?? true else {
                    throw LuttyError.message("The workflow contains invalid per-shot Picture intervals.")
                }
                if change.updatesPictureDelta == false && (change.pictureDelta != nil || change.shotMatch == nil) {
                    throw LuttyError.message("The workflow contains an inconsistent per-shot grade edit.")
                }
                starts.append(change.start.time)
                try change.pictureDelta?.validate()
                try change.shotMatch?.validate()
            }
            starts.sort()
            for index in 1..<starts.count where starts[index] == starts[index - 1] {
                throw LuttyError.message("The workflow contains duplicate per-shot Picture intervals.")
            }
        }

        package func apply(to shotGrades: inout ShotGrades, timeline: TimelineEdits, sourceDuration: Double?) throws {
            try validate()
            let duration: CMTime?
            if let sourceDuration {
                guard sourceDuration.isFinite, sourceDuration > 0 else {
                    throw LuttyError.message("Video duration is unavailable for per-shot Picture edits.")
                }
                duration = TimelineEdits.roundedTime(sourceDuration)
            } else if requiresSourceDuration {
                throw LuttyError.message("Video duration is required to replay per-shot Picture edits.")
            } else {
                duration = nil
            }
            let spans = timeline.keptSectionSpans
            var next = shotGrades
            for change in sections {
                if let duration {
                    guard change.start.time < duration,
                          (change.end?.time ?? duration) <= duration else {
                        throw LuttyError.message("The clip is shorter than the recorded shot interval.")
                    }
                }
                guard let target = spans.first(where: { span in
                    span.start == change.start.time && span.end == change.end?.time
                }) else {
                    throw LuttyError.message("The clip does not have a matching shot for this per-shot Picture edit.")
                }
                if change.appliesPictureDelta {
                    try next.setPictureDelta(change.pictureDelta, for: target.id)
                }
                if let match = change.shotMatch {
                    next.setShotMatch(match.layer, for: target.id)
                }
            }
            shotGrades = next
        }

        /// Solves the recorded matches again, and returns why any of them couldn't be.
        package func applyResolvingShotMatch(
            to grade: inout Grade,
            source: URL,
            engine: () -> GradeEngine,
            previous: ShotGrades,
            referenceGrade: (@Sendable (URL) -> Grade?)? = nil,
            cache: AnalysisCache? = AnalysisCache.shared
        ) async throws -> [String] {
            var warnings: [String] = []
            let spans = grade.timeline.keptSectionSpans
            for change in sections {
                guard let match = change.shotMatch, match.replayMode == .resolveWhenAvailable else { continue }
                guard let target = spans.first(where: { span in
                    span.start == change.start.time && span.end == change.end?.time
                }) else { continue }
                let resolved = try await match.resolvedLayer(
                    for: source,
                    targetGrade: grade,
                    shotSectionID: target.id,
                    engine: engine,
                    referenceGrade: referenceGrade,
                    cache: cache
                )
                // Without a match but with a reason, the shot was left out, so it keeps what it had.
                let skipped = resolved.layer == nil && resolved.warning != nil
                grade.shotGrades.setShotMatch(skipped ? previous.shotMatch(for: target.id) : resolved.layer, for: target.id)
                if let warning = resolved.warning { warnings.append(warning) }
            }
            return warnings
        }
    }
}
