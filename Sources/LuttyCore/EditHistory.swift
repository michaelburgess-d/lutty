import Foundation
import LuttyFoundation

public extension Grade {
    /// This edit with every Shot Match reference where `newPath` says it is now, and all else as it is on screen.
    func movingReferences(_ newPath: (String) -> String?) -> Grade {
        var next = self
        next.shotMatch = shotMatch?.movingReference(newPath)
        next.shotGrades = shotGrades.movingReferences(newPath)
        next.audio.voiceReplacements = audio.voiceReplacements.movingReferences(newPath)
        next.pictureReplacements = pictureReplacements.movingReferences(newPath)
        return next
    }
}

public enum EditScope: String, CaseIterable, Identifiable, Sendable {
    case media, styles, picture, text, timeline, audio, batch

    public var id: Self { self }
    /// The tabs these edits are made on.
    public var title: String {
        switch self {
        case .media: "Media"
        case .styles: "Styles"
        case .picture: "TouchUp & Frame"
        case .text: "Text"
        case .timeline: "Video"
        case .audio: "Audio"
        case .batch: "Batch"
        }
    }
}

public enum EditDirection: Hashable, Sendable {
    case undo, redo

    public var title: String { self == .undo ? "Undo" : "Redo" }
}

public struct EditHistoryChange: Sendable {
    public let media: URL
    public let before: Grade
    public let after: Grade
    public let beforeMoments: ClipMoments
    public let afterMoments: ClipMoments

    public init(media: URL, before: Grade, after: Grade,
                beforeMoments: ClipMoments = ClipMoments(), afterMoments: ClipMoments = ClipMoments()) {
        self.media = media
        self.before = before
        self.after = after
        self.beforeMoments = beforeMoments
        self.afterMoments = afterMoments
    }

    /// Describes a direct edit. Compound commands can supply their own scope and label.
    public var inferredScope: EditScope? {
        let fields = changedFields
        if fields == [.shotGrades, .timeline] { return .timeline }
        var scopes = Set(fields.map(\.scope))
        if beforeMoments != afterMoments { scopes.insert(.timeline) }
        guard !scopes.isEmpty else { return nil }
        return scopes.count == 1 ? scopes.first : .media
    }

    public var inferredLabel: String {
        let fields = changedFields
        if beforeMoments != afterMoments {
            if fields.isEmpty { return "Edit Moments" }
            return fields == [.timeline] || fields == [.shotGrades, .timeline] ? "Edit Timeline" : "Edit Media"
        }
        if fields == [.auto, .autoBias] { return "Change Auto" }
        if fields == [.styles, .lookLink] { return after.lookLink == nil ? "Unlink Look" : "Link Look" }
        if fields == [.shotGrades, .timeline] { return "Edit Timeline" }
        guard fields.count == 1, let field = fields.first else { return "Edit Media" }
        switch field {
        case .input:
            if before.input != after.input, before.input == .cameraRaw || after.input == .cameraRaw {
                return "Change RAW Rendering"
            }
            return "Change Input Profile"
        case .auto: return "Change Auto"
        case .autoBias: return "Change Personal Auto"
        case .lookLink: return after.lookLink == nil ? "Unlink Look" : "Link Look"
        case .picture:
            var depthProbe = before.picture
            depthProbe.depth = after.picture.depth
            if depthProbe == after.picture && before.picture.depth != after.picture.depth {
                let oldDepth = before.picture.effectiveDepth
                let newDepth = after.picture.effectiveDepth
                if oldDepth.haze == newDepth.haze && oldDepth.blur != newDepth.blur {
                    if oldDepth.blur.amount == newDepth.blur.amount &&
                        oldDepth.blur.focusRange == newDepth.blur.focusRange &&
                        oldDepth.blur.highlightBoost == newDepth.blur.highlightBoost &&
                        oldDepth.blur.aperture == newDepth.blur.aperture &&
                        oldDepth.blur.edgeProtect == newDepth.blur.edgeProtect &&
                        (oldDepth.blur.focus != newDepth.blur.focus ||
                            oldDepth.blur.focusPoint != newDepth.blur.focusPoint ||
                            oldDepth.blur.focusMode != newDepth.blur.focusMode) {
                        return "Pick Focus"
                    }
                    return "Background Blur"
                }
                if oldDepth.blur == newDepth.blur && oldDepth.haze != newDepth.haze {
                    return "Haze"
                }
                return "Depth Effects"
            }
            var temporalProbe = before.picture
            temporalProbe.temporalNoiseReduction = after.picture.temporalNoiseReduction
            if temporalProbe == after.picture && before.picture.temporalNoiseReduction != after.picture.temporalNoiseReduction {
                return after.picture.temporalNoiseReduction ? "Enable Temporal Denoise" : "Disable Temporal Denoise"
            }
            var motionBlurProbe = before.picture
            motionBlurProbe.motionBlur = after.picture.motionBlur
            if motionBlurProbe == after.picture && before.picture.motionBlur != after.picture.motionBlur {
                return "Adjust Motion Blur"
            }
            var probe = before.picture
            probe.rgb = after.picture.rgb
            if probe == after.picture && before.picture.rgb != after.picture.rgb {
                return "Adjust RGB"
            }
            return "Change Adjustments"
        case .shotGrades:
            let changedSections = before.shotGrades.sectionIDs.union(after.shotGrades.sectionIDs).filter {
                before.shotGrades[$0] != after.shotGrades[$0]
            }
            let pictureChanged = changedSections.contains {
                before.shotGrades.pictureDelta(for: $0) != after.shotGrades.pictureDelta(for: $0)
            }
            let matchChanged = changedSections.contains {
                before.shotGrades.shotMatch(for: $0) != after.shotGrades.shotMatch(for: $0)
            }
            if matchChanged && !pictureChanged {
                if changedSections.count == 1, let id = changedSections.first {
                    let oldMatch = before.shotGrades.shotMatch(for: id)
                    let newMatch = after.shotGrades.shotMatch(for: id)
                    return Self.shotMatchLabel(from: oldMatch, to: newMatch)
                }
                return "Adjust Shot Match"
            }
            return "Adjust Shot Picture"
        case .match:
            return Self.shotMatchLabel(from: before.shotMatch, to: after.shotMatch)
        case .retouch:
            if before.retouchOperations == after.retouchOperations {
                if before.retouch.count < after.retouch.count { return "Add Retouch Spot" }
                if before.retouch.count > after.retouch.count { return "Remove Retouch Spot" }
                return "Adjust Retouch"
            }
            if after.retouch.isEmpty && after.retouchOperations.isEmpty &&
                (!before.retouch.isEmpty || !before.retouchOperations.isEmpty) {
                return "Clear Retouch"
            }
            if after.retouchOperations.count > before.retouchOperations.count {
                let existingIDs = Set(before.retouchOperations.map(\.id))
                let added = after.retouchOperations.filter { !existingIDs.contains($0.id) }
                if added.count == 1 {
                    switch added[0] {
                    case .patch: return "Patch Retouch"
                    case .stroke: return "Retouch Stroke"
                    case .spot: return "Add Retouch Spot"
                    }
                }
                return "Retouch Stroke"
            }
            return "Adjust Retouch"
        case .crop:
            let old = before.geometry.normalized, new = after.geometry.normalized
            if old == new { return "Change Crop" }
            var turned = old, mirrored = old
            turned.quarterTurns = new.quarterTurns
            (mirrored.flipHorizontal, mirrored.flipVertical) = (new.flipHorizontal, new.flipVertical)
            if old.quarterTurns != new.quarterTurns, old.straighten == new.straighten { return "Rotate" }
            if mirrored.flipHorizontal != old.flipHorizontal || mirrored.flipVertical != old.flipVertical { return "Flip" }
            if new.isIdentity { return "Reset Geometry" }
            var straightened = old
            straightened.straighten = new.straighten
            if straightened == new { return "Straighten" }
            var stretched = old
            stretched.stretch = new.stretch
            if stretched == new { return "Stretch" }
            var perspective = old
            (perspective.vertical, perspective.horizontal, perspective.focalLength35) = (new.vertical, new.horizontal, new.focalLength35)
            return perspective == new ? "Adjust Perspective" : "Change Framing"
        case .stabilisation:
            if before.stabilisation.enabled != after.stabilisation.enabled {
                return after.stabilisation.enabled ? "Enable Stabilisation" : "Disable Stabilisation"
            }
            return "Adjust Stabilisation"
        case .clipMotion:
            if after.clipMotion.isNeutral { return "Reset Clip Motion" }
            if after.clipMotion.preset != before.clipMotion.preset, after.clipMotion.preset != .none {
                return "Apply \(after.clipMotion.preset.displayName)"
            }
            return "Adjust Clip Motion"
        case .videoFX:
            if after.videoFX.count > before.videoFX.count, let added = after.videoFX.last {
                return "Add \(added.kind.displayName)"
            }
            if after.videoFX.count < before.videoFX.count { return "Remove Video FX" }
            return "Adjust Video FX"
        case .timeline: return "Edit Timeline"
        case .reelCover:
            if after.reelCover == nil { return "Clear Reel Cover" }
            if before.reelCover == nil { return "Set Reel Cover" }
            return "Adjust Reel Cover"
        case .audio:
            if after.audio.removed != before.audio.removed { return after.audio.removed ? "Delete Audio" : "Restore Audio" }
            if after.audio.voiceReplacements != before.audio.voiceReplacements {
                var probe = before.audio
                probe.voiceReplacements = after.audio.voiceReplacements
                if probe == after.audio {
                    if after.audio.voiceReplacements.count > before.audio.voiceReplacements.count { return "Replace Voice" }
                    if after.audio.voiceReplacements.count < before.audio.voiceReplacements.count { return "Remove Voice Replacement" }
                    return "Update Voice Replacement"
                }
            }
            return "Adjust Audio"
        case .pictureReplacements:
            if after.pictureReplacements.count > before.pictureReplacements.count { return "Replace Screen" }
            if after.pictureReplacements.count < before.pictureReplacements.count { return "Remove Screen Replacement" }
            return "Update Screen Replacement"
        case .text:
            if after.textOverlays.count > before.textOverlays.count { return "Add Text Overlay" }
            if after.textOverlays.count < before.textOverlays.count { return "Delete Text Overlay" }
            return "Edit Text Overlay"
        case .styles:
            if after.styleLayers.count > before.styleLayers.count {
                let existingIDs = Set(before.styleLayers.map(\.id))
                let added = after.styleLayers.filter { !existingIDs.contains($0.id) }
                if added.count == 1, added[0].isAdjustmentLayer {
                    return "New Adjustment Brush"
                }
                return "Add Style Layer"
            }
            if after.styleLayers.count < before.styleLayers.count { return "Remove Style Layer" }
            if let changed = zip(before.styleLayers, after.styleLayers).first(where: { pair in
                pair.0.id == pair.1.id && pair.0.enabled != pair.1.enabled
            }) {
                return changed.1.enabled ? "Enable \(changed.1.name)" : "Disable \(changed.1.name)"
            }
            let diffs = zip(before.styleLayers, after.styleLayers).filter { $0.0 != $0.1 }
            if diffs.count == 1, let (old, new) = diffs.first, old.id == new.id {
                var probe = new
                probe.mask = old.mask
                probe.smartMask = old.smartMask
                if probe == old {
                    if old.mask != new.mask || old.smartMask?.kind != new.smartMask?.kind {
                        if new.mask == .smart, let kind = new.smartMask?.kind {
                            if kind == .object,
                               new.smartMask?.objectTrack?.keyframes.contains(where: { $0.seed == .stickyStroke }) == true {
                                return "Stick Brush to Object"
                            }
                            return "Mask \(kind.title)"
                        }
                        if old.mask.usesBrush && new.mask.usesBrush {
                            return "Invert Mask"
                        }
                    } else if old.mask == .smart, let oldConfig = old.smartMask, let newConfig = new.smartMask {
                        if oldConfig.prompts != newConfig.prompts {
                            if newConfig.prompts.isEmpty && !oldConfig.prompts.isEmpty {
                                return "Clear Mask Points"
                            }
                            if newConfig.prompts.count > oldConfig.prompts.count {
                                return "Add Mask Point"
                            }
                            return "Edit Mask Points"
                        }
                        if oldConfig.objectTrack != newConfig.objectTrack {
                            if let oldTrack = oldConfig.objectTrack, let newTrack = newConfig.objectTrack {
                                let oldCorrections = oldTrack.keyframes.filter { $0.seed == .correction }.count
                                let newCorrections = newTrack.keyframes.filter { $0.seed == .correction }.count
                                if newCorrections > oldCorrections ||
                                    (newTrack.keyframes.count > oldTrack.keyframes.count && newTrack.keyframes.last?.seed == .correction) {
                                    return "Correct Object Track"
                                }
                                if newTrack.keyframes != oldTrack.keyframes,
                                   newTrack.keyframes.contains(where: { $0.seed == .stickyStroke }) {
                                    return "Stick Brush to Object"
                                }
                                if oldTrack.trackID == newTrack.trackID &&
                                    oldTrack.keyframes == newTrack.keyframes &&
                                    oldTrack.scope != newTrack.scope {
                                    return "Track Object"
                                }
                            }
                            return "Mask Object"
                        }
                        if oldConfig.trackedSegments != newConfig.trackedSegments &&
                            oldConfig.refinement == newConfig.refinement &&
                            oldConfig.instances == newConfig.instances {
                            return "Track Mask"
                        }
                        if oldConfig.refinement.invert != newConfig.refinement.invert &&
                            oldConfig.refinement.feather == newConfig.refinement.feather &&
                            oldConfig.refinement.expand == newConfig.refinement.expand &&
                            oldConfig.refinement.fineEdges == newConfig.refinement.fineEdges &&
                            oldConfig.instances == newConfig.instances &&
                            oldConfig.sourceTime == newConfig.sourceTime {
                            return "Invert Mask"
                        }
                        if oldConfig.depthRange != newConfig.depthRange {
                            return "Depth Mask"
                        }
                        if oldConfig.refinement != newConfig.refinement {
                            return "Refine Mask"
                        }
                        if oldConfig.instances != newConfig.instances {
                            return "Mask \(newConfig.kind.title)"
                        }
                    }
                }
                if old.strokes != new.strokes {
                    var strokeProbe = new
                    strokeProbe.strokes = old.strokes
                    strokeProbe.brushTrack = old.brushTrack
                    if strokeProbe == old {
                        if new.strokes.count < old.strokes.count { return "Remove Last Stroke" }
                        return new.mask == .smart ? "Refine Mask Brush" : "Brush Stroke"
                    }
                }
                if old.adjustments != new.adjustments {
                    return "Adjust \(new.name)"
                }
            }
            return "Adjust Style"
        }
    }

    private static func shotMatchLabel(from before: ShotMatchLayer?, to after: ShotMatchLayer?) -> String {
        if before == nil, let after {
            if let summary = after.reference.sourceSummary, !summary.isEmpty {
                return "Match to \(summary)"
            }
            return "Shot Match"
        }
        if before != nil && after == nil { return "Remove Shot Match" }
        if let before, let after {
            if before.options.enabled != after.options.enabled {
                return after.options.enabled ? "Enable Shot Match" : "Disable Shot Match"
            }
            if before.options.strength != after.options.strength &&
                before.options.toneStrength == after.options.toneStrength &&
                before.options.colorStrength == after.options.colorStrength &&
                before.options.skinAware == after.options.skinAware &&
                before.options.skinProtection == after.options.skinProtection &&
                before.parameters == after.parameters &&
                before.reference == after.reference {
                return "Match Strength"
            }
        }
        return "Adjust Shot Match"
    }

    private var changedFields: [Field] {
        Field.allCases.filter { $0.value(in: before) != $0.value(in: after) }
    }
}

public struct EditHistoryMarkChange: Equatable, Sendable {
    public let media: URL
    public let before: MediaMark
    public let after: MediaMark

    public init(media: URL, before: MediaMark, after: MediaMark) {
        self.media = media
        self.before = before
        self.after = after
    }
}

public struct EditHistoryNoteChange: Equatable, Sendable {
    public let media: URL
    public let before: PostNotes
    public let after: PostNotes

    public init(media: URL, before: PostNotes, after: PostNotes) {
        self.media = media
        self.before = before
        self.after = after
    }
}

/// A file's named snapshots before and after one was taken or deleted, as JSON that only the app reads.
public struct EditHistorySnapshotsChange: Equatable, Sendable {
    public let media: URL
    public let before: Data
    public let after: Data

    public init(media: URL, before: Data, after: Data) {
        self.media = media
        self.before = before
        self.after = after
    }
}

/// A virtual copy's name before and after a rename. Its path and edits stay the same.
public struct EditHistoryRenameChange: Equatable, Sendable {
    public let media: URL
    public let before: String
    public let after: String

    public init(media: URL, before: String, after: String) {
        self.media = media
        self.before = before
        self.after = after
    }
}

/// A file taken out of the project, or put back. It says nothing about the file's edits, which are kept either way.
public struct EditHistoryMembershipChange: Equatable, Sendable {
    public let media: URL
    /// True when the change put the file into the project.
    public let isAdded: Bool
    /// Where the file was, or went, in the list of files.
    public let position: Int
    /// True when a copy left along with its original file, so its saved edit stays rather than being deleted.
    public let keepsSavedCopy: Bool

    public init(media: URL, isAdded: Bool, position: Int, keepsSavedCopy: Bool = false) {
        self.media = media
        self.isAdded = isAdded
        self.position = position
        self.keepsSavedCopy = keepsSavedCopy
    }
}

/// Files moved to another place in the order Style & Send keeps. An empty list is the order of the library.
public struct EditHistoryOrderChange: Equatable, Sendable {
    /// The files that were moved. The others only made room.
    public let media: [URL]
    public fileprivate(set) var before: [URL]
    public fileprivate(set) var after: [URL]

    public init(media: [URL], before: [URL], after: [URL]) {
        self.media = media
        self.before = before
        self.after = after
    }
}

/// Per-camera clock offsets before and after matching or resetting them.
public struct EditHistoryClockChange: Equatable, Sendable {
    public let before: CameraClocks
    public let after: CameraClocks

    public init(before: CameraClocks, after: CameraClocks) {
        self.before = before
        self.after = after
    }
}

/// A missing file that another one took the place of, along with everything saved for it. The names are the ones at
/// the time. Undoing it gives the edits back to the missing file.
public struct EditHistoryRelinkChange: Equatable, Sendable {
    public let from: URL
    public let to: URL

    public init(from: URL, to: URL) {
        self.from = from
        self.to = to
    }
}

public struct EditHistoryEntry: Identifiable, Sendable {
    public let id: UUID
    public let sequence: UInt64
    public let scope: EditScope
    public fileprivate(set) var label: String
    public fileprivate(set) var media: [URL]
    public fileprivate(set) var isApplied: Bool

    /// The entry with the files a person sees: a RAW and its JPEG are one picture.
    public func showing(_ shown: (URL) -> URL) -> Self {
        guard media.count > 1 else { return self }
        var result = self, seen: Set<URL> = []
        result.media = media.map(shown).filter { seen.insert($0).inserted }
        return result
    }
}

/// The one Undo/Redo label convention (plan 65 UX-009, UXP-7): every surface that names the next step — the Edit
/// menu, the preview tray's Undo/Redo buttons and last-command read-out, and the History popover — builds its
/// title here, so the three can never disagree. Formatting only: it reads the entry's existing label and media and
/// changes no undo semantics. The target is the file the step acts on, because that is what an entry records;
/// finer targets (a brush or layer name) already live inside the action label where one applies.
public enum EditHistoryLabelFormatter {
    /// "Sony-a7IV.ARW" for one file, "3 files" for several, and empty for a step that recorded no file.
    public static func targetSummary(for entry: EditHistoryEntry) -> String {
        switch entry.media.count {
        case 0: return ""
        case 1: return entry.media[0].itemName
        default: return "\(entry.media.count) files"
        }
    }

    /// "Change Crop · Lavender-Rec709.mov".
    public static func actionTitle(for entry: EditHistoryEntry) -> String {
        let target = targetSummary(for: entry)
        return target.isEmpty ? entry.label : "\(entry.label) · \(target)"
    }

    /// "Undo Change Crop · Lavender-Rec709.mov" / "Redo Paint · Warm.ARW".
    public static func title(for direction: EditDirection, entry: EditHistoryEntry) -> String {
        "\(direction.title) \(actionTitle(for: entry))"
    }

    /// The History popover's header, naming the file and tab the next step acts on even when it is not on screen:
    /// "Next Undo: Five Stars · Sony-a7IV.ARW (Media)".
    public static func nextHeader(for direction: EditDirection, entry: EditHistoryEntry) -> String {
        "Next \(direction.title): \(actionTitle(for: entry)) (\(entry.scope.title))"
    }

    /// The preview tray's last-command read-out for the step Undo would reverse next; nil when history is empty.
    public static func lastCommandReadout(for entry: EditHistoryEntry?) -> String? {
        entry.map(actionTitle(for:))
    }
}

public struct EditHistoryAvailability: Sendable {
    public let entry: EditHistoryEntry?
    public let reason: String?
    public var canApply: Bool { entry != nil && reason == nil }
}

public struct EditHistoryApplication: Sendable {
    public let entries: [EditHistoryEntry]
    /// Updated grades for clips whose patches changed grade fields.
    public let grades: [URL: Grade]
    /// Complete committed moments for each affected clip. An empty value clears its moments.
    public let moments: [URL: ClipMoments]
    /// Updated marks for items whose patches changed their pick/reject mark.
    public let marks: [URL: MediaMark]
    /// Updated post notes for items whose patches changed caption or alt text.
    public let notes: [URL: PostNotes]
    /// Each file's snapshots, for steps that took or deleted one.
    public let snapshots: [URL: Data]
    /// Each virtual copy's new name, for steps that renamed one.
    public let renames: [URL: String]
    /// Files to take out of the project or put back, in the order of their positions.
    public let membership: [EditHistoryMembershipChange]
    /// Files whose edits move to another file, in the order to move them. The rest of the change names files as they
    /// were before these, so they come last.
    public let relinks: [EditHistoryRelinkChange]
    /// The whole order of Style & Send. Nil when no step changed it.
    public let order: [URL]?
    /// The project's camera clock offsets. Nil when no step changed them.
    public let clocks: CameraClocks?
}

/// One in-memory journal for global and selective undo. Patches contain only committed edit values.
public struct EditHistory: Sendable {
    private let limit: Int
    private let markLimit: Int
    private let coalesceWindow: Duration
    private var transactions: [Transaction] = []
    private var nextSequence: UInt64 = 0
    private var latestUndo: UInt64 = 0

    public init(limit: Int = 100, markLimit: Int = 500, coalesceWindow: Duration = .milliseconds(650)) {
        self.limit = max(1, limit)
        self.markLimit = max(1, markLimit)
        self.coalesceWindow = coalesceWindow < .zero ? .zero : coalesceWindow
    }

    public var entries: [EditHistoryEntry] { transactions.map(\.entry) }

    /// Records a committed change. Changes with the same `coalescingKey` merge into one entry: within 650 ms of
    /// each other, or, when `gesture` is given, for as long as they belong to the same gesture, such as one slider
    /// drag from mouse-down to mouse-up. A new gesture always starts a new entry, however soon it follows.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistoryChange], label: String, scope: EditScope, coalescingKey: String? = nil,
        gesture: UInt64? = nil, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.compactMap(MediaPatch.init), label: label, scope: scope,
                      coalescingKey: coalescingKey, gesture: gesture, updateLabelOnCoalesce: false, at: time)
    }

    /// Records a committed single-item or bulk Pick/Reject/Unmarked change. Rapid repeated single-item marks
    /// sharing the same `coalescingKey` within 650 ms coalesce into one entry whose label reflects the latest mark.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistoryMarkChange], label: String, scope: EditScope = .media,
        coalescingKey: String? = nil, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.compactMap(MediaPatch.init), label: label, scope: scope,
                      coalescingKey: coalescingKey, gesture: nil, updateLabelOnCoalesce: true, at: time)
    }

    /// Records a committed per-item Post Notes (caption / alt text) change, kept separate from visual `Grade` edits
    /// so `Reset Edits` preserves captions while note edits remain undoable and redoable.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistoryNoteChange], label: String, scope: EditScope = .media,
        coalescingKey: String? = nil, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.compactMap(MediaPatch.init), label: label, scope: scope,
                      coalescingKey: coalescingKey, gesture: nil, updateLabelOnCoalesce: true, at: time)
    }

    /// Records a snapshot taken or deleted. Undoing other edits leaves the snapshots as they are.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistorySnapshotsChange], label: String, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.filter { $0.before != $0.after }.map(MediaPatch.init), label: label, scope: .media,
                      coalescingKey: nil, gesture: nil, updateLabelOnCoalesce: false, at: time)
    }

    /// Records a virtual copy renamed. Its path and edits stay the same.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistoryRenameChange], label: String, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.filter { $0.before != $0.after }.map(MediaPatch.init), label: label, scope: .media,
                      coalescingKey: nil, gesture: nil, updateLabelOnCoalesce: false, at: time)
    }

    /// Records files taken out of the project or put back.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistoryMembershipChange], label: String, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.map(MediaPatch.init), label: label, scope: .media,
                      coalescingKey: nil, gesture: nil, updateLabelOnCoalesce: false, at: time)
    }

    /// Records a new order. Moves of the same files with one `coalescingKey` within 650 ms of each other, such as a
    /// key held down, are one step.
    @discardableResult
    public mutating func record(
        _ change: EditHistoryOrderChange, label: String, coalescingKey: String? = nil,
        at time: ContinuousClock.Instant = .now
    ) -> Bool {
        guard change.before != change.after else { return false }
        if transactions.allSatisfy({ $0.entry.isApplied }), let key = coalescingKey, var last = transactions.last,
           last.key == key, let earlier = last.order, last.entry.media == change.media, earlier.after == change.before,
           last.time <= time, last.time.duration(to: time) <= coalesceWindow {
            transactions.removeLast()
            if earlier.before != change.after {
                last.order?.after = change.after
                last.time = time
                transactions.append(last)
            }
            return true
        }
        return recordPatches(change.media.map { MediaPatch(media: $0, deltas: [], moments: nil) }, label: label, scope: .media,
                             coalescingKey: coalescingKey, gesture: nil, updateLabelOnCoalesce: false, order: change, at: time)
    }

    /// Records a camera clock match or reset as one step.
    @discardableResult
    public mutating func record(
        _ change: EditHistoryClockChange, label: String, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        guard change.before != change.after else { return false }
        return recordPatches([], label: label, scope: .media,
                             coalescingKey: nil, gesture: nil, updateLabelOnCoalesce: false, clocks: change, at: time)
    }

    /// Records files relinked together as one step. Call `relink(from:to:)` for each first, so earlier steps name the
    /// file that is there now.
    @discardableResult
    public mutating func record(
        _ changes: [EditHistoryRelinkChange], label: String, at time: ContinuousClock.Instant = .now
    ) -> Bool {
        recordPatches(changes.map(MediaPatch.init), label: label, scope: .media,
                      coalescingKey: nil, gesture: nil, updateLabelOnCoalesce: false, at: time)
    }

    private mutating func recordPatches(
        _ patches: [MediaPatch], label: String, scope: EditScope, coalescingKey: String?,
        gesture: UInt64?, updateLabelOnCoalesce: Bool, order: EditHistoryOrderChange? = nil,
        clocks: EditHistoryClockChange? = nil, at time: ContinuousClock.Instant
    ) -> Bool {
        guard (!patches.isEmpty || clocks != nil), Set(patches.map(\.media)).count == patches.count else { return false }

        if order == nil, clocks == nil, transactions.allSatisfy({ $0.entry.isApplied }), let key = coalescingKey, let last = transactions.last,
           last.order == nil, last.clocks == nil, last.key == key, last.entry.scope == scope, last.patches.count == patches.count,
           last.gesture == gesture,
           gesture != nil || (last.time <= time && last.time.duration(to: time) <= coalesceWindow),
           let merged = merge(last.patches, with: patches) {
            transactions.removeLast()
            if !merged.isEmpty {
                var entry = last.entry
                entry.media = merged.map(\.media)
                if updateLabelOnCoalesce { entry.label = label }
                transactions.append(Transaction(entry: entry, patches: merged, key: key, gesture: gesture, time: time))
            }
            return true
        }

        transactions.removeAll { !$0.entry.isApplied }
        nextSequence += 1
        let entry = EditHistoryEntry(id: UUID(), sequence: nextSequence, scope: scope, label: label,
                                     media: patches.map(\.media), isApplied: true)
        transactions.append(Transaction(entry: entry, patches: patches, key: coalescingKey, gesture: gesture, time: time, order: order, clocks: clocks))
        evictOverflow()
        return true
    }

    private mutating func evictOverflow() {
        var markExcess = transactions.count(where: \.isMarkOnly) - markLimit
        if markExcess > 0 {
            transactions.removeAll { transaction in
                guard markExcess > 0, transaction.isMarkOnly else { return false }
                markExcess -= 1
                return true
            }
        }
        var editExcess = transactions.count(where: { !$0.isMarkOnly }) - limit
        if editExcess > 0 {
            transactions.removeAll { transaction in
                guard editExcess > 0, !transaction.isMarkOnly else { return false }
                editExcess -= 1
                return true
            }
        }
    }

    /// Whether recording led from `other` to this history without adding or removing an entry, as when a change
    /// merges into the last one.
    package func hasSameEntries(as other: EditHistory) -> Bool {
        nextSequence == other.nextSequence && transactions.count == other.transactions.count
            && transactions.last?.entry.id == other.transactions.last?.entry.id
            && transactions.last?.entry.media == other.transactions.last?.entry.media
    }

    public func availability(_ direction: EditDirection, scope: EditScope? = nil,
                             target: UUID? = nil) -> EditHistoryAvailability {
        let next = scope == nil && target == nil ? nextIndex(for: direction)
            : indices(for: direction, scope: scope).first(where: { target == nil || transactions[$0].entry.id == target })
        guard let index = next else {
            return EditHistoryAvailability(entry: nil, reason: nil)
        }
        let reason = scope.flatMap { _ in blocker(for: index, direction: direction) }.map(conflictMessage(for:))
            ?? relinkProblem(for: index, direction: direction)
        return EditHistoryAvailability(entry: transactions[index].entry, reason: reason)
    }

    /// Entries in the same order in which the buttons can apply them.
    public func choices(_ direction: EditDirection, scope: EditScope? = nil) -> [EditHistoryEntry] {
        indices(for: direction, scope: scope).map { transactions[$0].entry }
    }

    /// A History row's second-line value detail, where the recorded payload already provides one in a form that
    /// needs no interpretation: a mark change's before and after ("No Stars → Five Stars"), when every file had the
    /// same. Grade, moments and note patches store whole-substruct before/after snapshots with no scalar values to quote, so they return nil
    /// rather than an invented summary; a per-field value formatter is a UX-009 follow-up (`FieldDelta` below).
    /// A relinked file says where it was and where it is.
    public func valueDetail(for entryID: UUID) -> String? {
        let transaction = transactions.first { $0.entry.id == entryID }
        if let transaction, transaction.patches.count == 1, let relink = transaction.patches[0].relink {
            let sameName = relink.from.lastPathComponent == relink.to.lastPathComponent
            let names = [relink.from, relink.to].map {
                (sameName ? $0.deletingLastPathComponent() : $0).lastPathComponent
            }
            return "\(names[0]) → \(names[1])"
        }
        if let transaction, transaction.patches.count == 1, let rename = transaction.patches[0].rename {
            return "\(rename.before) → \(rename.after)"
        }
        guard let transaction,
              let mark = transaction.patches.first?.mark,
              transaction.patches.allSatisfy({
                  $0.mark?.before == mark.before && $0.mark?.after == mark.after
                      && $0.deltas.isEmpty && $0.moments == nil && $0.notes == nil && $0.rename == nil
              }) else {
            return nil
        }
        return "\(mark.before.title) → \(mark.after.title)"
    }

    /// Validate the whole operation before advancing the journal.
    /// Return an empty `ClipMoments` for a clip with no committed moments, `.unmarked` for an unmarked item,
    /// or `nil` when the state is unavailable. `currentMark` is required so callers cannot silently fail
    /// validation on a mark entry.
    public mutating func perform(
        _ direction: EditDirection, scope: EditScope? = nil, through: UUID? = nil,
        current: (URL) -> Grade?,
        currentMoments: (URL) -> ClipMoments? = { _ in nil },
        currentMark: (URL) -> MediaMark?,
        currentNotes: (URL) -> PostNotes? = { _ in nil },
        currentSnapshots: (URL) -> Data? = { _ in nil },
        currentName: (URL) -> String? = { _ in nil }
    ) -> EditHistoryApplication? {
        let candidates = indices(for: direction, scope: scope)
        let selected: [Int]
        if let through {
            guard let target = candidates.firstIndex(where: { transactions[$0].entry.id == through }) else { return nil }
            selected = scope == nil ? Array(candidates[...target]) : [candidates[target]]
        } else {
            guard let first = candidates.first else { return nil }
            selected = [first]
        }

        var grades: [URL: Grade] = [:]
        var moments: [URL: ClipMoments] = [:]
        var marks: [URL: MediaMark] = [:]
        var notes: [URL: PostNotes] = [:]
        var snapshots: [URL: Data] = [:]
        var renames: [URL: String] = [:]
        var membership: [URL: EditHistoryMembershipChange] = [:]
        var order: [URL]?
        var clocks: CameraClocks?
        // Global undo walks newest first. Conflicting entries must have been undone in that
        // order, so reversing undo order also replays their dependencies first.
        for index in selected {
            if scope != nil, blocker(for: index, direction: direction) != nil { return nil }
            if let change = transactions[index].order { order = direction == .undo ? change.before : change.after }
            if let change = transactions[index].clocks { clocks = direction == .undo ? change.before : change.after }
            let removedOriginals = Set(transactions[index].patches.compactMap { patch -> URL? in
                guard let change = patch.membership, !VirtualCopyKey.isCopy(change.media.path),
                      !(change.isAdded == (direction == .redo)) else { return nil }
                return change.media
            })
            for patch in transactions[index].patches {
                if !patch.deltas.isEmpty {
                    guard var grade = grades[patch.media] ?? current(patch.media),
                          patch.apply(direction, to: &grade) else { return nil }
                    grades[patch.media] = grade
                }
                if let delta = patch.moments {
                    let expected = direction == .undo ? delta.after : delta.before
                    guard let value = moments[patch.media] ?? currentMoments(patch.media),
                          value == expected else { return nil }
                    moments[patch.media] = direction == .undo ? delta.before : delta.after
                }
                if let delta = patch.mark {
                    let expected = direction == .undo ? delta.after : delta.before
                    guard let value = marks[patch.media] ?? currentMark(patch.media),
                          value == expected else { return nil }
                    marks[patch.media] = direction == .undo ? delta.before : delta.after
                }
                if let delta = patch.notes {
                    let expected = direction == .undo ? delta.after : delta.before
                    guard let value = notes[patch.media] ?? currentNotes(patch.media),
                          value == expected else { return nil }
                    notes[patch.media] = direction == .undo ? delta.before : delta.after
                }
                if let change = patch.snapshots {
                    let expected = direction == .undo ? change.after : change.before
                    guard let value = snapshots[patch.media] ?? currentSnapshots(patch.media),
                          value == expected else { return nil }
                    snapshots[patch.media] = direction == .undo ? change.before : change.after
                }
                if let change = patch.rename {
                    let expected = direction == .undo ? change.after : change.before
                    guard let value = renames[patch.media] ?? currentName(patch.media),
                          value == expected else { return nil }
                    renames[patch.media] = direction == .undo ? change.before : change.after
                }
                // Opening a folder also changes which files are in the project, so what is there now isn't checked:
                // the step only says where each file ends up.
                if let change = patch.membership {
                    let isAdded = change.isAdded == (direction == .redo)
                    let keepsSavedCopy = !isAdded && VirtualCopyKey.isCopy(change.media.path)
                        && removedOriginals.contains(change.media.mediaFile)
                    membership[patch.media] = EditHistoryMembershipChange(
                        media: change.media, isAdded: isAdded, position: change.position,
                        keepsSavedCopy: keepsSavedCopy)
                }
            }
        }

        // Everything above names files as they are now. Moving the names is last, one step at a time.
        var moved = self
        var relinks: [EditHistoryRelinkChange] = []
        for index in selected {
            for position in moved.transactions[index].patches.indices {
                let patch = moved.transactions[index].patches[position]
                guard let relink = patch.relink else { continue }
                let target = direction == .undo ? relink.from : relink.to
                guard moved.retarget(patch.media, to: target) else { return nil }
                relinks.append(EditHistoryRelinkChange(from: patch.media, to: target))
            }
        }
        if !relinks.isEmpty { self = moved }

        for index in selected {
            transactions[index].entry.isApplied = direction == .redo
            transactions[index].key = nil
            if direction == .undo {
                latestUndo += 1
                transactions[index].undoOrder = latestUndo
            } else {
                transactions[index].undoOrder = nil
            }
        }
        return EditHistoryApplication(entries: selected.map { transactions[$0].entry },
                                      grades: grades, moments: moments, marks: marks, notes: notes,
                                      snapshots: snapshots, renames: renames,
                                      membership: membership.values.sorted {
                                          ($0.position, $0.media.path) < ($1.position, $1.media.path)
                                      },
                                      relinks: relinks, order: order, clocks: clocks)
    }

    /// Retarget an asset's journal entries after the caller has checked for decision collisions.
    public mutating func relink(from old: URL, to replacement: URL) {
        _ = retarget(old, to: replacement)
    }

    /// False when another step already names `replacement`, whose changes would be mixed up with these.
    private mutating func retarget(_ old: URL, to replacement: URL) -> Bool {
        guard old != replacement, !names(replacement) else { return false }
        func moved(_ url: URL) -> URL? { VirtualCopyKey.relinkedURL(for: url, from: old, to: replacement) }
        for index in transactions.indices where transactions[index].entry.media.contains(where: { moved($0) != nil }) {
            let previous = transactions[index]
            let patches = previous.patches.map { patch in
                guard let next = moved(patch.media) else { return patch }
                return MediaPatch(
                    media: next, deltas: patch.deltas, moments: patch.moments, mark: patch.mark,
                    notes: patch.notes, snapshots: patch.snapshots.map {
                        .init(media: next, before: $0.before, after: $0.after)
                    },
                    rename: patch.rename.map {
                        .init(media: next, before: $0.before, after: $0.after)
                    },
                    membership: patch.membership.map {
                        .init(media: next, isAdded: $0.isAdded, position: $0.position)
                    }, relink: patch.relink)
            }
            var entry = previous.entry
            entry.media = patches.map(\.media)
            var updated = Transaction(entry: entry, patches: patches, key: nil, gesture: nil, time: previous.time, order: previous.order, clocks: previous.clocks)
            updated.undoOrder = previous.undoOrder
            transactions[index] = updated
        }
        moveReferences(from: old, to: replacement)
        // A file that made room is in the order too.
        for index in transactions.indices {
            func following(_ list: [URL]) -> [URL] {
                var seen: Set<URL> = []
                return list.map { moved($0) ?? $0 }.filter { seen.insert($0).inserted }
            }
            if let order = transactions[index].order {
                transactions[index].order = .init(media: following(order.media), before: following(order.before), after: following(order.after))
            }
        }
        return true
    }

    /// The edits of any file can name the one that moved, as the reference of a Shot Match or the file of a Replace Voice
    /// or Replace Screen. A step only applies to an edit that is exactly as it left it, so the steps have to follow as the
    /// saved edits do.
    public mutating func moveReferences(from old: URL, to replacement: URL) {
        func newPath(_ path: String) -> String? {
            VirtualCopyKey.relinkedPath(for: path, from: old.path, to: replacement.path)
        }
        for index in transactions.indices {
            let previous = transactions[index]
            var changed = false
            let patches = previous.patches.map { patch in
                let deltas = patch.deltas.map { delta in
                    guard [.match, .shotGrades, .audio, .pictureReplacements].contains(delta.field) else { return delta }
                    let next = FieldDelta(field: delta.field, before: delta.before.movingReferences(newPath),
                                          after: delta.after.movingReferences(newPath))
                    if next.before != delta.before || next.after != delta.after { changed = true }
                    return next
                }
                let snapshots = patch.snapshots.map { change in
                    let next = EditHistorySnapshotsChange(
                        media: change.media, before: Self.moving(old.path, to: replacement.path, in: change.before),
                        after: Self.moving(old.path, to: replacement.path, in: change.after))
                    if next != change { changed = true }
                    return next
                }
                return MediaPatch(media: patch.media, deltas: deltas, moments: patch.moments, mark: patch.mark,
                                  notes: patch.notes, snapshots: snapshots, rename: patch.rename,
                                  membership: patch.membership, relink: patch.relink)
            }
            guard changed else { continue }
            var updated = Transaction(entry: previous.entry, patches: patches, key: previous.key, gesture: previous.gesture,
                                      time: previous.time, order: previous.order, clocks: previous.clocks)
            updated.undoOrder = previous.undoOrder
            transactions[index] = updated
        }
    }

    /// Encoded snapshots with the file at `old`, and copies of it, at `new`. Everything else stays byte for byte, because
    /// a step compares them with the ones the file has.
    private static func moving(_ old: String, to new: String, in json: Data) -> Data {
        // A copy has its mark before the extension, so what comes before and after it is replaced around it.
        let marked = UUID(), mark = marked.uuidString.lowercased()
        func quoted(_ path: String) -> String? {
            (try? JSONEncoder().encode(path)).map { String(decoding: $0, as: UTF8.self) }
        }
        guard var text = String(data: json, encoding: .utf8), let from = quoted(old), let to = quoted(new),
              let copyFrom = quoted(VirtualCopyKey.path(copying: old, id: marked))?.components(separatedBy: mark),
              let copyTo = quoted(VirtualCopyKey.path(copying: new, id: marked))?.components(separatedBy: mark),
              copyFrom.count == 2, copyTo.count == 2 else { return json }
        text = text.replacingOccurrences(of: from, with: to)
        var start = text.startIndex
        while let head = text.range(of: copyFrom[0], range: start..<text.endIndex) {
            start = head.upperBound
            guard let end = text.index(head.upperBound, offsetBy: mark.count, limitedBy: text.endIndex),
                  text[end...].hasPrefix(copyFrom[1]) else { continue }
            let copy = copyTo[0] + text[head.upperBound..<end] + copyTo[1]
            let tail = text.index(end, offsetBy: copyFrom[1].count)
            let offset = text.distance(from: text.startIndex, to: head.lowerBound) + copy.count
            text.replaceSubrange(head.lowerBound..<tail, with: copy)
            start = text.index(text.startIndex, offsetBy: offset)
        }
        return Data(text.utf8)
    }

    private func names(_ url: URL) -> Bool {
        let isCopy = VirtualCopyKey.isCopy(url.path)
        return transactions.contains { $0.entry.media.contains { $0 == url || (!isCopy && $0.mediaFile == url) } }
    }

    /// Why a step that relinks can't be applied: the file it goes back to has been changed since.
    private func relinkProblem(for index: Int, direction: EditDirection) -> String? {
        for relink in transactions[index].patches.compactMap(\.relink) {
            let target = direction == .undo ? relink.from : relink.to
            guard names(target) else { continue }
            return "“\(target.lastPathComponent)” has changes of its own, so “\(transactions[index].entry.label)” "
                + "can’t be \(direction == .undo ? "undone" : "redone")."
        }
        return nil
    }

    private func indices(for direction: EditDirection, scope: EditScope?) -> [Int] {
        let matches = transactions.indices.filter { index in
            let entry = transactions[index].entry
            return entry.isApplied == (direction == .undo) && (scope == nil || entry.scope == scope)
        }
        if direction == .undo { return matches.reversed() }
        return matches.sorted { (transactions[$0].undoOrder ?? 0) > (transactions[$1].undoOrder ?? 0) }
    }

    /// `indices(for: direction, scope: nil).first`, without listing and sorting the rest. Menus and the status line
    /// ask for it on every pass.
    private func nextIndex(for direction: EditDirection) -> Int? {
        if direction == .undo { return transactions.lastIndex { $0.entry.isApplied } }
        var next: Int?
        for index in transactions.indices where !transactions[index].entry.isApplied {
            if let best = next, (transactions[index].undoOrder ?? 0) <= (transactions[best].undoOrder ?? 0) { continue }
            next = index
        }
        return next
    }

    private func blocker(for index: Int, direction: EditDirection) -> EditHistoryEntry? {
        let transaction = transactions[index]
        func conflicts(_ other: Int) -> Bool { transaction.conflicts(with: transactions[other]) }
        for later in (index + 1)..<transactions.count where transactions[later].entry.isApplied && conflicts(later) {
            return transactions[later].entry
        }
        if direction == .redo {
            for earlier in (0..<index).reversed() where !transactions[earlier].entry.isApplied && conflicts(earlier) {
                return transactions[earlier].entry
            }
        }
        return nil
    }

    private func conflictMessage(for entry: EditHistoryEntry) -> String {
        let action = entry.isApplied ? "Undo" : "Redo"
        return "\(action) “\(entry.label)” first because it changes the same edits."
    }

    private func merge(_ earlier: [MediaPatch], with later: [MediaPatch]) -> [MediaPatch]? {
        var result: [MediaPatch] = []
        for (a, b) in zip(earlier, later) {
            guard a.media == b.media, a.rename == nil, b.rename == nil,
                  a.membership == nil, b.membership == nil,
                  a.relink == nil, b.relink == nil else { return nil }
            var merged: [FieldDelta] = []
            // One step of a drag can change a field the last one left alone, such as a trim that reaches a title.
            for field in Field.allCases {
                switch (a.deltas.first { $0.field == field }, b.deltas.first { $0.field == field }) {
                case (nil, nil):
                    break
                case let (only?, nil), let (nil, only?):
                    merged.append(only)
                case let (first?, second?):
                    guard first.after == second.before else { return nil }
                    if first.before != second.after {
                        merged.append(FieldDelta(field: field, before: first.before, after: second.after))
                    }
                }
            }
            let moments: MomentsDelta?
            switch (a.moments, b.moments) {
            case (nil, nil):
                moments = nil
            case let (first?, second?) where first.after == second.before:
                moments = first.before == second.after ? nil : MomentsDelta(before: first.before, after: second.after)
            default:
                return nil
            }
            let mark: MarkDelta?
            switch (a.mark, b.mark) {
            case (nil, nil):
                mark = nil
            case let (first?, second?) where first.after == second.before:
                mark = first.before == second.after ? nil : MarkDelta(before: first.before, after: second.after)
            default:
                return nil
            }
            let notes: NoteDelta?
            switch (a.notes, b.notes) {
            case (nil, nil):
                notes = nil
            case let (first?, second?) where first.after == second.before:
                notes = first.before == second.after ? nil : NoteDelta(before: first.before, after: second.after)
            default:
                return nil
            }
            if !merged.isEmpty || moments != nil || mark != nil || notes != nil {
                result.append(MediaPatch(media: a.media, deltas: merged, moments: moments, mark: mark, notes: notes))
            }
        }
        return result
    }
}

private struct Transaction: Sendable {
    var entry: EditHistoryEntry
    let patches: [MediaPatch]
    private let byMedia: [URL: MediaPatch]
    var key: String?
    /// The pointer gesture that made this entry, if any. Only changes from the same gesture merge into it.
    let gesture: UInt64?
    var time: ContinuousClock.Instant
    var undoOrder: UInt64?
    /// It belongs to the step and not to one file. Its patches are empty, and only name the files that moved.
    var order: EditHistoryOrderChange?
    /// Project-wide camera clock offsets before and after a match or reset.
    var clocks: EditHistoryClockChange?

    init(entry: EditHistoryEntry, patches: [MediaPatch], key: String?, gesture: UInt64?, time: ContinuousClock.Instant,
         order: EditHistoryOrderChange? = nil, clocks: EditHistoryClockChange? = nil) {
        self.order = order
        self.clocks = clocks
        self.entry = entry
        self.patches = patches
        byMedia = Dictionary(uniqueKeysWithValues: patches.map { ($0.media, $0) })
        self.key = key
        self.gesture = gesture
        self.time = time
    }

    var isMarkOnly: Bool {
        !patches.isEmpty && order == nil && clocks == nil && patches.allSatisfy(\.isMarkOnly)
    }

    func conflicts(with other: Self) -> Bool {
        if order != nil, other.order != nil { return true }
        if clocks != nil, other.clocks != nil { return true }
        if patches.contains(where: { patch in
            patch.relink != nil && other.patches.contains {
                ($0.membership != nil || $0.relink != nil) && $0.media.mediaFile == patch.media
            }
        }) || other.patches.contains(where: { patch in
            patch.relink != nil && patches.contains {
                ($0.membership != nil || $0.relink != nil) && $0.media.mediaFile == patch.media
            }
        }) {
            return true
        }
        // Renaming, creating or deleting copies of the same file share a namespace of copy names.
        if patches.contains(where: { patch in
            patch.rename != nil && other.patches.contains {
                ($0.rename != nil || $0.membership != nil) && $0.media.mediaFile == patch.media.mediaFile
            }
        }) || other.patches.contains(where: { patch in
            patch.rename != nil && patches.contains {
                ($0.rename != nil || $0.membership != nil) && $0.media.mediaFile == patch.media.mediaFile
            }
        }) {
            return true
        }
        if patches.count > other.patches.count { return other.conflicts(with: self) }
        return patches.contains { patch in other.byMedia[patch.media].map(patch.conflicts(with:)) == true }
    }
}

private struct MediaPatch: Sendable {
    let media: URL
    let deltas: [FieldDelta]
    let moments: MomentsDelta?
    let mark: MarkDelta?
    let notes: NoteDelta?
    let snapshots: EditHistorySnapshotsChange?
    let rename: EditHistoryRenameChange?
    let membership: EditHistoryMembershipChange?
    /// Keeps the names it was made with, while `media` follows the file.
    let relink: EditHistoryRelinkChange?

    var isMarkOnly: Bool {
        mark != nil && deltas.isEmpty && moments == nil && notes == nil && snapshots == nil && rename == nil && membership == nil && relink == nil
    }

    init(media: URL, deltas: [FieldDelta], moments: MomentsDelta?, mark: MarkDelta? = nil, notes: NoteDelta? = nil,
         snapshots: EditHistorySnapshotsChange? = nil, rename: EditHistoryRenameChange? = nil,
         membership: EditHistoryMembershipChange? = nil, relink: EditHistoryRelinkChange? = nil) {
        self.media = media
        self.deltas = deltas
        self.moments = moments
        self.mark = mark
        self.notes = notes
        self.snapshots = snapshots
        self.rename = rename
        self.membership = membership
        self.relink = relink
    }

    init(_ change: EditHistoryRelinkChange) {
        self.init(media: change.to, deltas: [], moments: nil, relink: change)
    }

    init(_ change: EditHistorySnapshotsChange) {
        self.init(media: change.media, deltas: [], moments: nil, snapshots: change)
    }

    init(_ change: EditHistoryRenameChange) {
        self.init(media: change.media, deltas: [], moments: nil, rename: change)
    }

    init(_ change: EditHistoryMembershipChange) {
        self.init(media: change.media, deltas: [], moments: nil, membership: change)
    }

    init?(_ change: EditHistoryChange) {
        let deltas = Field.allCases.compactMap { field -> FieldDelta? in
            let before = field.value(in: change.before)
            let after = field.value(in: change.after)
            return before == after ? nil : FieldDelta(field: field, before: before, after: after)
        }
        let moments = change.beforeMoments == change.afterMoments ? nil :
            MomentsDelta(before: change.beforeMoments, after: change.afterMoments)
        guard !deltas.isEmpty || moments != nil else { return nil }
        self.init(media: change.media, deltas: deltas, moments: moments)
    }

    init?(_ change: EditHistoryMarkChange) {
        guard change.before != change.after else { return nil }
        self.init(media: change.media, deltas: [], moments: nil,
                  mark: MarkDelta(before: change.before, after: change.after))
    }

    init?(_ change: EditHistoryNoteChange) {
        guard change.before != change.after else { return nil }
        self.init(media: change.media, deltas: [], moments: nil, mark: nil,
                  notes: NoteDelta(before: change.before, after: change.after))
    }

    func conflicts(with other: Self) -> Bool {
        guard media == other.media else { return false }
        if moments != nil, other.moments != nil { return true }
        if mark != nil, other.mark != nil { return true }
        if notes != nil, other.notes != nil { return true }
        if snapshots != nil, other.snapshots != nil { return true }
        if rename != nil, other.rename != nil { return true }
        if membership != nil || relink != nil, other.membership != nil || other.relink != nil { return true }
        return deltas.contains { ours in
            other.deltas.contains { theirs in
                ours.field == theirs.field ||
                    (ours.field == .styles && theirs.field == .lookLink) ||
                    (ours.field == .lookLink && theirs.field == .styles) ||
                    (ours.field == .timeline && (theirs.changesTimedItems || theirs.field == .shotGrades)) ||
                    (theirs.field == .timeline && (ours.changesTimedItems || ours.field == .shotGrades))
            }
        }
    }

    func apply(_ direction: EditDirection, to grade: inout Grade) -> Bool {
        // A file that comes back with an old look loses its link outside history, which must not block undo.
        guard deltas.allSatisfy({ $0.field == .lookLink || $0.field.value(in: grade) == (direction == .undo ? $0.after : $0.before) }) else {
            return false
        }
        for delta in deltas {
            (direction == .undo ? delta.before : delta.after).apply(to: &grade)
        }
        return true
    }
}

private struct MarkDelta: Sendable, Equatable {
    let before: MediaMark
    let after: MediaMark
}

private struct NoteDelta: Sendable, Equatable {
    let before: PostNotes
    let after: PostNotes
}

private struct MomentsDelta: Sendable {
    let before: ClipMoments
    let after: ClipMoments
}

private struct FieldDelta: Sendable {
    let field: Field
    let before: Value
    let after: Value

    /// Whether this changes something a timeline edit moves with its footage, so the later of the two is undone first.
    var changesTimedItems: Bool {
        switch (before, after) {
        case let (.text(old), .text(new)):
            old.filter { $0.start != nil || $0.end != nil } != new.filter { $0.start != nil || $0.end != nil }
        case let (.videoFX(old), .videoFX(new)):
            old.filter(\.movesWithFootage) != new.filter(\.movesWithFootage)
        case let (.reelCover(old), .reelCover(new)):
            [old, new].contains { $0.map { $0.sourceTimeSeconds == nil } ?? false }
        case let (.clipMotion(old), .clipMotion(new)):
            old.hasKeyframes || new.hasKeyframes
        case let (.styles(_, _, _, old), .styles(_, _, _, new)):
            old.filter(\.isTimeRanged) != new.filter(\.isTimeRanged)
        case let (.retouch(oldSpots, oldOperations), .retouch(newSpots, newOperations)):
            oldSpots.filter(\.isTimed) != newSpots.filter(\.isTimed)
                || oldOperations.filter(\.isTimed) != newOperations.filter(\.isTimed)
        case let (.audio(old), .audio(new)):
            old.voiceReplacements != new.voiceReplacements
        case let (.pictureReplacements(old), .pictureReplacements(new)):
            old != new
        default: false
        }
    }
}

private enum Field: CaseIterable, Sendable {
    case input, auto, autoBias, match, styles, lookLink, picture, shotGrades, retouch, crop, stabilisation, clipMotion, videoFX, text, timeline, audio, pictureReplacements, reelCover

    var scope: EditScope {
        switch self {
        // Style Controls (the tone and colour sliders) live on the Styles tab; crop and retouch stay on Picture;
        // video timing, stabilisation, clip motion and video FX map to the Video tab via `.timeline`.
        case .input, .auto, .autoBias, .match, .styles, .lookLink, .picture, .shotGrades: .styles
        case .crop, .retouch: .picture
        case .text: .text
        case .stabilisation, .clipMotion, .videoFX, .timeline, .pictureReplacements, .reelCover: .timeline
        case .audio: .audio
        }
    }

    func value(in grade: Grade) -> Value {
        switch self {
        case .input: return .input(grade.input, grade.rendering, grade.technicalLook, grade.unresolvedTechnicalStyle)
        case .auto: return .auto(grade.autoMode)
        case .autoBias: return .autoBias(grade.autoBias)
        case .match: return .match(grade.shotMatch)
        case .styles: return .styles(grade.look, grade.unresolvedCreativeStyle, grade.strength, grade.styleLayers)
        case .lookLink: return .lookLink(grade.lookLink)
        case .picture: return .picture(grade.picture)
        case .shotGrades: return .shotGrades(grade.shotGrades)
        case .retouch: return .retouch(grade.retouch, grade.retouchOperations)
        case .crop: return .crop(grade.crop, grade.cropRectangle, grade.customCropRatio, grade.cropVariants, grade.geometry.normalized)
        case .stabilisation: return .stabilisation(grade.stabilisation)
        case .clipMotion: return .clipMotion(grade.clipMotion)
        case .videoFX: return .videoFX(grade.videoFX)
        case .text: return .text(grade.textOverlays)
        case .audio: return .audio(grade.audio)
        case .pictureReplacements: return .pictureReplacements(grade.pictureReplacements)
        case .timeline:
            var timeline = grade.timeline
            timeline.rippleDelete = true
            return .timeline(timeline)
        case .reelCover: return .reelCover(grade.reelCover)
        }
    }
}

private enum Value: Sendable, Equatable {
    case input(InputProfile, LogRendering, Cube?, String?)
    case auto(AutoMode)
    case autoBias(AutoBias?)
    case match(ShotMatchLayer?)
    case styles(Cube?, String?, Double, [StyleLayerDecision])
    case lookLink(UUID?)
    case picture(PictureAdjustments)
    case shotGrades(ShotGrades)
    case retouch([RetouchSpot], [RetouchOperation])
    case crop(FrameCrop, CGRect?, Double?, [String: CGRect], PictureGeometry)
    case stabilisation(StabilisationSettings)
    case clipMotion(ClipMotion)
    case videoFX([VideoFXSpan])
    case text([TextOverlay])
    case timeline(TimelineEdits)
    case audio(AudioEdits)
    case pictureReplacements([PictureReplacement])
    case reelCover(ReelCover?)

    private static func sameLook(_ lhs: Cube?, _ rhs: Cube?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): true
        case let (left?, right?): left.matchesHistoryValue(right)
        default: false
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case let (.input(a, m, x, s), .input(b, n, y, t)): a == b && m == n && sameLook(x, y) && s == t
        case let (.auto(a), .auto(b)): a == b
        case let (.autoBias(a), .autoBias(b)): a == b
        case let (.match(a), .match(b)): a == b
        case let (.styles(a, s, x, i), .styles(b, t, y, j)): sameLook(a, b) && s == t && x == y && i == j
        case let (.lookLink(a), .lookLink(b)): a == b
        case let (.picture(a), .picture(b)): a == b
        case let (.shotGrades(a), .shotGrades(b)): a == b
        case let (.retouch(a, opsA), .retouch(b, opsB)): a == b && opsA == opsB
        case let (.crop(a, x, r, v, i), .crop(b, y, s, w, j)): a == b && x == y && r == s && v == w && i == j
        case let (.stabilisation(a), .stabilisation(b)): a == b
        case let (.clipMotion(a), .clipMotion(b)): a == b
        case let (.videoFX(a), .videoFX(b)): a == b
        case let (.text(a), .text(b)): a == b
        case let (.timeline(a), .timeline(b)): a == b
        case let (.audio(a), .audio(b)): a == b
        case let (.pictureReplacements(a), .pictureReplacements(b)): a == b
        case let (.reelCover(a), .reelCover(b)): a == b
        default: false
        }
    }

    func movingReferences(_ newPath: (String) -> String?) -> Self {
        switch self {
        case .match(let layer): return .match(layer?.movingReference(newPath))
        case .shotGrades(let grades): return .shotGrades(grades.movingReferences(newPath))
        case .audio(var audio):
            audio.voiceReplacements = audio.voiceReplacements.movingReferences(newPath)
            return .audio(audio)
        case .pictureReplacements(let items): return .pictureReplacements(items.movingReferences(newPath))
        default: return self
        }
    }

    func apply(to grade: inout Grade) {
        switch self {
        case .input(let input, let rendering, let technical, let token):
            let invalidatesAuto = grade.input != input || !Self.sameLook(grade.technicalLook, technical)
            grade.input = input
            grade.rendering = rendering
            grade.technicalLook = technical
            grade.unresolvedTechnicalStyle = token
            if invalidatesAuto { grade.autoAdjustment = nil }
        case .auto(let auto):
            let invalidatesAuto = grade.autoMode != auto
            grade.autoMode = auto
            if invalidatesAuto { grade.autoAdjustment = nil }
        case .autoBias(let bias): grade.autoBias = bias
        case .match(let layer): grade.shotMatch = layer
        case .styles(let look, let token, let strength, let layers):
            grade.look = look
            grade.unresolvedCreativeStyle = token
            grade.strength = strength
            grade.styleLayers = layers
        case .lookLink(let id): grade.lookLink = id
        case .picture(let picture): grade.picture = picture
        case .shotGrades(let shotGrades): grade.shotGrades = shotGrades
        case .retouch(let spots, let operations):
            grade.retouch = spots
            grade.retouchOperations = operations
        case .crop(let crop, let rectangle, let customRatio, let variants, let geometry):
            grade.crop = crop
            grade.cropRectangle = rectangle
            grade.customCropRatio = customRatio
            grade.cropVariants = variants
            grade.geometry = geometry
            grade.stabilisationSolution = nil
        case .stabilisation(let settings):
            grade.stabilisation = settings
            grade.stabilisationSolution = nil
        case .clipMotion(let motion): grade.clipMotion = motion
        case .videoFX(let spans): grade.videoFX = spans
        case .text(let overlays): grade.textOverlays = overlays
        case .audio(let edits): grade.audio = edits
        case .pictureReplacements(let items): grade.pictureReplacements = items
        case .timeline(var timeline):
            timeline.rippleDelete = grade.timeline.rippleDelete
            grade.timeline = timeline
            grade.stabilisationSolution = nil
        case .reelCover(let cover): grade.reelCover = cover
        }
    }
}
