import Foundation
import LuttyCore
import LuttyFoundation
import LuttyComposite
import LuttyProject

extension Look: Equatable {
    static func == (lhs: Look, rhs: Look) -> Bool {
        lhs.path == rhs.path && lhs.title == rhs.title && lhs.status == rhs.status && lhs.reason == rhs.reason &&
            lhs.role == rhs.role && lhs.gamut == rhs.gamut && lhs.applied == rhs.applied && lhs.skipped == rhs.skipped &&
            lhs.approximated == rhs.approximated && lhs.analysis == rhs.analysis &&
            lhs.suggestedRole == rhs.suggestedRole && lhs.warnings == rhs.warnings
    }
}

/// CLI history stays with the workspace so separate invocations share the same edit journal.
struct WorkspaceHistory: Codable {
    private static let limit = 100
    private static let markLimit = 500

    struct CropState: Codable, Equatable {
        let crop: String
        let rectangle: [Double]?
        let customCropRatio: Double?
        let cropVariants: [String: [Double]]?
        let geometry: PictureGeometry?

        init(_ decision: Decision) {
            crop = decision.crop
            rectangle = decision.rectangle
            customCropRatio = decision.customCropRatio
            cropVariants = decision.cropVariants
            geometry = decision.geometry
        }

        func apply(to decision: inout Decision) {
            decision.crop = crop
            decision.rectangle = rectangle
            decision.customCropRatio = customCropRatio
            decision.cropVariants = cropVariants
            decision.geometry = geometry
        }

        func normalizedEquals(_ other: Self) -> Bool {
            let lhsCrop = crop == "Original" ? "original" : crop
            let rhsCrop = other.crop == "Original" ? "original" : other.crop
            return lhsCrop == rhsCrop &&
                rectangle == other.rectangle &&
                customCropRatio == other.customCropRatio &&
                (cropVariants ?? [:]) == (other.cropVariants ?? [:]) &&
                (geometry ?? PictureGeometry()).normalized == (other.geometry ?? PictureGeometry()).normalized
        }
    }

    struct InputState: Codable, Equatable {
        let input: String
        let inputLut: String?
        let rendering: String?

        init(_ decision: Decision) {
            input = decision.input
            inputLut = decision.inputLut
            rendering = decision.rendering
        }

        func apply(to decision: inout Decision) {
            decision.input = input
            decision.inputLut = inputLut
            decision.rendering = rendering
        }

        func normalizedEquals(_ other: Self) -> Bool {
            input == other.input && inputLut == other.inputLut &&
                (rendering ?? LogRendering.standard.rawValue) == (other.rendering ?? LogRendering.standard.rawValue)
        }
    }

    struct AutoState: Codable, Equatable {
        let auto: String
        let autoBiasBaseline: PictureAdjustments?

        init(_ decision: Decision) {
            auto = decision.auto
            autoBiasBaseline = decision.autoBiasBaseline
        }

        func apply(to decision: inout Decision) {
            decision.auto = auto
            decision.autoBiasBaseline = autoBiasBaseline
        }
    }

    struct StylesState: Codable, Equatable {
        let look: String?
        let strength: Double
        let styleLayers: [StyleLayerDecision]?

        init(_ decision: Decision) {
            look = decision.look
            strength = decision.strength
            styleLayers = decision.styleLayers
        }

        func apply(to decision: inout Decision) {
            decision.look = look
            decision.strength = strength
            decision.styleLayers = styleLayers
        }

        func normalizedEquals(_ other: Self) -> Bool {
            look == other.look && strength == other.strength && (styleLayers ?? []) == (other.styleLayers ?? [])
        }
    }

    struct RetouchState: Codable, Equatable {
        let spots: [RetouchSpot]?
        let operations: [RetouchOperation]?

        init(_ decision: Decision) {
            spots = decision.retouch
            operations = decision.retouchOperations
        }

        init(spots: [RetouchSpot]?, operations: [RetouchOperation]?) {
            self.spots = spots
            self.operations = operations
        }

        var isEmpty: Bool { spots == nil && operations == nil }

        private enum CodingKeys: String, CodingKey { case spots, operations }

        init(from decoder: Decoder) throws {
            if let single = try? decoder.singleValueContainer(), single.decodeNil() {
                spots = nil
                operations = nil
                return
            }
            if let legacy = try? [RetouchSpot](from: decoder) {
                spots = legacy
                operations = nil
                return
            }
            let container = try decoder.container(keyedBy: CodingKeys.self)
            spots = try container.decodeIfPresent([RetouchSpot].self, forKey: .spots)
            operations = try container.decodeIfPresent([RetouchOperation].self, forKey: .operations)
        }

        func apply(to decision: inout Decision) {
            decision.retouch = spots
            decision.retouchOperations = operations
        }

        func normalizedEquals(_ other: Self) -> Bool {
            (spots ?? []) == (other.spots ?? []) && (operations ?? []) == (other.operations ?? [])
        }
    }

    struct RemovedLook: Codable, Equatable {
        let index: Int
        let look: Look
    }

    fileprivate enum DecisionDomain: String, CaseIterable, Hashable, Codable {
        case input, auto, autoBias, styles, lookLink, picture, shotGrades, shotMatch, retouch, crop, stabilisation, clipMotion, videoFX, text, timeline, audio, pictureReplacements, reelCover

        static func normalizedTimeline(_ timeline: TimelineEdits?) -> TimelineEdits {
            var value = timeline ?? TimelineEdits()
            value.rippleDelete = true
            return value
        }

        func equals(_ lhs: Decision, _ rhs: Decision) -> Bool {
            switch self {
            case .input:
                InputState(lhs).normalizedEquals(InputState(rhs))
            case .auto:
                // Keep autoBiasBaseline raw: nil and all-zero mean different things for Personal Auto saving.
                AutoState(lhs) == AutoState(rhs)
            case .autoBias:
                lhs.autoBias == rhs.autoBias
            case .styles:
                StylesState(lhs).normalizedEquals(StylesState(rhs))
            case .lookLink:
                lhs.lookLink == rhs.lookLink
            case .picture:
                (lhs.picture ?? PictureAdjustments()) == (rhs.picture ?? PictureAdjustments())
            case .shotGrades:
                (lhs.shotGrades ?? ShotGrades()) == (rhs.shotGrades ?? ShotGrades())
            case .shotMatch:
                lhs.shotMatch == rhs.shotMatch
            case .retouch:
                RetouchState(lhs).normalizedEquals(RetouchState(rhs))
            case .crop:
                CropState(lhs).normalizedEquals(CropState(rhs))
            case .stabilisation:
                (lhs.stabilisation ?? StabilisationSettings()) == (rhs.stabilisation ?? StabilisationSettings())
            case .clipMotion:
                (lhs.clipMotion ?? ClipMotion()) == (rhs.clipMotion ?? ClipMotion())
            case .videoFX:
                (lhs.videoFX ?? []) == (rhs.videoFX ?? [])
            case .text:
                (lhs.textOverlays ?? []) == (rhs.textOverlays ?? [])
            case .timeline:
                Self.normalizedTimeline(lhs.timeline) == Self.normalizedTimeline(rhs.timeline)
            case .audio:
                (lhs.audio ?? AudioEdits()) == (rhs.audio ?? AudioEdits())
            case .pictureReplacements:
                (lhs.pictureReplacements ?? []) == (rhs.pictureReplacements ?? [])
            case .reelCover:
                lhs.reelCover == rhs.reelCover
            }
        }

        func delta(from before: Decision, to after: Decision) -> DomainDelta? {
            guard !equals(before, after) else { return nil }
            return switch self {
            case .input: .input(before: InputState(before), after: InputState(after))
            case .auto: .auto(before: AutoState(before), after: AutoState(after))
            case .autoBias: .autoBias(before: before.autoBias, after: after.autoBias)
            case .styles: .styles(before: StylesState(before), after: StylesState(after))
            case .lookLink: .lookLink(before: before.lookLink, after: after.lookLink)
            case .picture: .picture(before: before.picture, after: after.picture)
            case .shotGrades: .shotGrades(before: before.shotGrades, after: after.shotGrades)
            case .shotMatch: .shotMatch(before: before.shotMatch, after: after.shotMatch)
            case .retouch: .retouch(before: RetouchState(before), after: RetouchState(after))
            case .crop: .crop(before: CropState(before), after: CropState(after))
            case .stabilisation: .stabilisation(before: before.stabilisation, after: after.stabilisation)
            case .clipMotion: .clipMotion(before: before.clipMotion, after: after.clipMotion)
            case .videoFX: .videoFX(before: before.videoFX, after: after.videoFX)
            case .text: .text(before: before.textOverlays, after: after.textOverlays)
            case .timeline: .timeline(before: before.timeline, after: after.timeline)
            case .audio: .audio(before: before.audio, after: after.audio)
            case .pictureReplacements: .pictureReplacements(before: before.pictureReplacements, after: after.pictureReplacements)
            case .reelCover: .reelCover(before: before.reelCover, after: after.reelCover)
            }
        }
    }

    enum DomainDelta: Codable {
        case input(before: InputState, after: InputState)
        case auto(before: AutoState, after: AutoState)
        case autoBias(before: AutoBias?, after: AutoBias?)
        case styles(before: StylesState, after: StylesState)
        case lookLink(before: UUID?, after: UUID?)
        case picture(before: PictureAdjustments?, after: PictureAdjustments?)
        case shotGrades(before: ShotGrades?, after: ShotGrades?)
        case shotMatch(before: ShotMatchLayer?, after: ShotMatchLayer?)
        case retouch(before: RetouchState, after: RetouchState)
        case crop(before: CropState, after: CropState)
        case stabilisation(before: StabilisationSettings?, after: StabilisationSettings?)
        case clipMotion(before: ClipMotion?, after: ClipMotion?)
        case videoFX(before: [VideoFXSpan]?, after: [VideoFXSpan]?)
        case text(before: [TextOverlay]?, after: [TextOverlay]?)
        case timeline(before: TimelineEdits?, after: TimelineEdits?)
        case audio(before: AudioEdits?, after: AudioEdits?)
        case pictureReplacements(before: [PictureReplacement]?, after: [PictureReplacement]?)
        case reelCover(before: ReelCover?, after: ReelCover?)

        private enum CodingKeys: String, CodingKey {
            case domain, before, after
        }

        fileprivate var domain: DecisionDomain {
            switch self {
            case .input: .input
            case .auto: .auto
            case .autoBias: .autoBias
            case .styles: .styles
            case .lookLink: .lookLink
            case .picture: .picture
            case .shotGrades: .shotGrades
            case .shotMatch: .shotMatch
            case .retouch: .retouch
            case .crop: .crop
            case .stabilisation: .stabilisation
            case .clipMotion: .clipMotion
            case .videoFX: .videoFX
            case .text: .text
            case .timeline: .timeline
            case .audio: .audio
            case .pictureReplacements: .pictureReplacements
            case .reelCover: .reelCover
            }
        }

        static func diff(from before: Decision, to after: Decision) -> [DomainDelta] {
            DecisionDomain.allCases.compactMap { $0.delta(from: before, to: after) }
        }

        /// Whether this changes something a timeline edit moves with its footage, so the later of the two is undone first.
        var changesTimedItems: Bool {
            switch self {
            case .text(let before, let after): WorkspaceHistory.timedItemsChanged(before, after) { $0.start != nil || $0.end != nil }
            case .videoFX(let before, let after): WorkspaceHistory.timedItemsChanged(before, after) { $0.movesWithFootage }
            case .reelCover(let before, let after): WorkspaceHistory.isTimed(before) || WorkspaceHistory.isTimed(after)
            case .clipMotion(let before, let after): before?.hasKeyframes == true || after?.hasKeyframes == true
            case .styles(let before, let after):
                WorkspaceHistory.timedItemsChanged(before.styleLayers, after.styleLayers) { $0.isTimeRanged }
            case .retouch(let before, let after):
                WorkspaceHistory.timedItemsChanged(before.spots, after.spots) { $0.isTimed }
                    || WorkspaceHistory.timedItemsChanged(before.operations, after.operations) { $0.isTimed }
            case .audio(let before, let after):
                (before?.voiceReplacements ?? []) != (after?.voiceReplacements ?? [])
            case .pictureReplacements(let before, let after):
                (before ?? []) != (after ?? [])
            default: false
            }
        }

        var beforeLookPaths: Set<String> {
            switch self {
            case .styles(let before, _):
                var paths = Set((before.styleLayers ?? []).compactMap(\.styleKey))
                if let look = before.look { paths.insert(look) }
                return paths
            case .input(let before, _):
                return before.inputLut.map { [$0] } ?? []
            default:
                return []
            }
        }

        func matches(_ decision: Decision, direction: EditDirection) -> Bool {
            switch self {
            case .input(let before, let after):
                InputState(decision).normalizedEquals(direction == .undo ? after : before)
            case .auto(let before, let after):
                AutoState(decision) == (direction == .undo ? after : before)
            case .autoBias(let before, let after):
                decision.autoBias == (direction == .undo ? after : before)
            case .styles(let before, let after):
                StylesState(decision).normalizedEquals(direction == .undo ? after : before)
            // A file that comes back with an old look loses its link outside history, which must not block undo. One that
            // has since joined another group must.
            case .lookLink(let before, let after):
                decision.lookLink == nil || decision.lookLink == (direction == .undo ? after : before)
            case .picture(let before, let after):
                (decision.picture ?? PictureAdjustments()) == ((direction == .undo ? after : before) ?? PictureAdjustments())
            case .shotGrades(let before, let after):
                (decision.shotGrades ?? ShotGrades()) == ((direction == .undo ? after : before) ?? ShotGrades())
            case .shotMatch(let before, let after):
                decision.shotMatch == (direction == .undo ? after : before)
            case .retouch(let before, let after):
                RetouchState(decision).normalizedEquals(direction == .undo ? after : before)
            case .crop(let before, let after):
                CropState(decision).normalizedEquals(direction == .undo ? after : before)
            case .stabilisation(let before, let after):
                (decision.stabilisation ?? StabilisationSettings()) == ((direction == .undo ? after : before) ?? StabilisationSettings())
            case .clipMotion(let before, let after):
                (decision.clipMotion ?? ClipMotion()) == ((direction == .undo ? after : before) ?? ClipMotion())
            case .videoFX(let before, let after):
                (decision.videoFX ?? []) == ((direction == .undo ? after : before) ?? [])
            case .text(let before, let after):
                (decision.textOverlays ?? []) == ((direction == .undo ? after : before) ?? [])
            case .timeline(let before, let after):
                DecisionDomain.normalizedTimeline(decision.timeline) ==
                    DecisionDomain.normalizedTimeline(direction == .undo ? after : before)
            case .audio(let before, let after):
                (decision.audio ?? AudioEdits()) == ((direction == .undo ? after : before) ?? AudioEdits())
            case .pictureReplacements(let before, let after):
                (decision.pictureReplacements ?? []) == ((direction == .undo ? after : before) ?? [])
            case .reelCover(let before, let after):
                decision.reelCover == (direction == .undo ? after : before)
            }
        }

        func apply(_ direction: EditDirection, to decision: inout Decision) {
            switch self {
            case .input(let before, let after): (direction == .undo ? before : after).apply(to: &decision)
            case .auto(let before, let after): (direction == .undo ? before : after).apply(to: &decision)
            case .autoBias(let before, let after): decision.autoBias = direction == .undo ? before : after
            case .styles(let before, let after): (direction == .undo ? before : after).apply(to: &decision)
            case .lookLink(let before, let after): decision.lookLink = direction == .undo ? before : after
            case .picture(let before, let after): decision.picture = direction == .undo ? before : after
            case .shotGrades(let before, let after): decision.shotGrades = direction == .undo ? before : after
            case .shotMatch(let before, let after): decision.shotMatch = direction == .undo ? before : after
            case .retouch(let before, let after): (direction == .undo ? before : after).apply(to: &decision)
            case .crop(let before, let after): (direction == .undo ? before : after).apply(to: &decision)
            case .stabilisation(let before, let after): decision.stabilisation = direction == .undo ? before : after
            case .clipMotion(let before, let after): decision.clipMotion = direction == .undo ? before : after
            case .videoFX(let before, let after): decision.videoFX = direction == .undo ? before : after
            case .text(let before, let after): decision.textOverlays = direction == .undo ? before : after
            case .timeline(let before, let after): decision.timeline = direction == .undo ? before : after
            case .audio(let before, let after): decision.audio = direction == .undo ? before : after
            case .pictureReplacements(let before, let after): decision.pictureReplacements = direction == .undo ? before : after
            case .reelCover(let before, let after): decision.reelCover = direction == .undo ? before : after
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let domain = try container.decode(DecisionDomain.self, forKey: .domain)
            switch domain {
            case .input:
                self = .input(before: try container.decode(InputState.self, forKey: .before),
                              after: try container.decode(InputState.self, forKey: .after))
            case .auto:
                self = .auto(before: try container.decode(AutoState.self, forKey: .before),
                             after: try container.decode(AutoState.self, forKey: .after))
            case .autoBias:
                self = .autoBias(before: try container.decodeIfPresent(AutoBias.self, forKey: .before),
                                 after: try container.decodeIfPresent(AutoBias.self, forKey: .after))
            case .styles:
                self = .styles(before: try container.decode(StylesState.self, forKey: .before),
                               after: try container.decode(StylesState.self, forKey: .after))
            case .lookLink:
                self = .lookLink(before: try container.decodeIfPresent(UUID.self, forKey: .before),
                                 after: try container.decodeIfPresent(UUID.self, forKey: .after))
            case .picture:
                self = .picture(before: try container.decodeIfPresent(PictureAdjustments.self, forKey: .before),
                                after: try container.decodeIfPresent(PictureAdjustments.self, forKey: .after))
            case .shotGrades:
                self = .shotGrades(before: try container.decodeIfPresent(ShotGrades.self, forKey: .before),
                                   after: try container.decodeIfPresent(ShotGrades.self, forKey: .after))
            case .shotMatch:
                self = .shotMatch(before: try container.decodeIfPresent(ShotMatchLayer.self, forKey: .before),
                                  after: try container.decodeIfPresent(ShotMatchLayer.self, forKey: .after))
            case .retouch:
                self = .retouch(before: try container.decodeIfPresent(RetouchState.self, forKey: .before) ?? RetouchState(spots: nil, operations: nil),
                                after: try container.decodeIfPresent(RetouchState.self, forKey: .after) ?? RetouchState(spots: nil, operations: nil))
            case .crop:
                self = .crop(before: try container.decode(CropState.self, forKey: .before),
                             after: try container.decode(CropState.self, forKey: .after))
            case .stabilisation:
                self = .stabilisation(before: try container.decodeIfPresent(StabilisationSettings.self, forKey: .before),
                                      after: try container.decodeIfPresent(StabilisationSettings.self, forKey: .after))
            case .clipMotion:
                self = .clipMotion(before: try container.decodeIfPresent(ClipMotion.self, forKey: .before),
                                   after: try container.decodeIfPresent(ClipMotion.self, forKey: .after))
            case .videoFX:
                self = .videoFX(before: try container.decodeIfPresent([VideoFXSpan].self, forKey: .before),
                                after: try container.decodeIfPresent([VideoFXSpan].self, forKey: .after))
            case .text:
                self = .text(before: try container.decodeIfPresent([TextOverlay].self, forKey: .before),
                             after: try container.decodeIfPresent([TextOverlay].self, forKey: .after))
            case .timeline:
                self = .timeline(before: try container.decodeIfPresent(TimelineEdits.self, forKey: .before),
                                 after: try container.decodeIfPresent(TimelineEdits.self, forKey: .after))
            case .audio:
                self = .audio(before: try container.decodeIfPresent(AudioEdits.self, forKey: .before),
                              after: try container.decodeIfPresent(AudioEdits.self, forKey: .after))
            case .pictureReplacements:
                self = .pictureReplacements(before: try container.decodeIfPresent([PictureReplacement].self, forKey: .before),
                                            after: try container.decodeIfPresent([PictureReplacement].self, forKey: .after))
            case .reelCover:
                self = .reelCover(before: try container.decodeIfPresent(ReelCover.self, forKey: .before),
                                  after: try container.decodeIfPresent(ReelCover.self, forKey: .after))
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(domain, forKey: .domain)
            switch self {
            case .input(let before, let after):
                try container.encode(before, forKey: .before)
                try container.encode(after, forKey: .after)
            case .auto(let before, let after):
                try container.encode(before, forKey: .before)
                try container.encode(after, forKey: .after)
            case .autoBias(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .styles(let before, let after):
                try container.encode(before, forKey: .before)
                try container.encode(after, forKey: .after)
            case .lookLink(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .picture(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .shotGrades(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .shotMatch(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .retouch(let before, let after):
                try container.encode(before, forKey: .before)
                try container.encode(after, forKey: .after)
            case .crop(let before, let after):
                try container.encode(before, forKey: .before)
                try container.encode(after, forKey: .after)
            case .stabilisation(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .clipMotion(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .videoFX(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .text(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .timeline(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .audio(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .pictureReplacements(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            case .reelCover(let before, let after):
                try container.encodeIfPresent(before, forKey: .before)
                try container.encodeIfPresent(after, forKey: .after)
            }
        }

        func relinked(from old: String, to new: String) -> Self {
            switch self {
            case .pictureReplacements(let b, let a):
                .pictureReplacements(before: WorkspaceHistory.relinkPictureReplacements(b, from: old, to: new),
                                     after: WorkspaceHistory.relinkPictureReplacements(a, from: old, to: new))
            case .audio(let b, let a):
                .audio(before: WorkspaceHistory.relinkAudio(b, from: old, to: new),
                       after: WorkspaceHistory.relinkAudio(a, from: old, to: new))
            default: self
            }
        }
    }

    static func decisionsEqual(_ lhs: Decision, _ rhs: Decision) -> Bool {
        DecisionDomain.allCases.allSatisfy { $0.equals(lhs, rhs) }
    }

    private static func decisionsDiffer(_ before: WorkspaceState, _ after: WorkspaceState) -> Bool {
        let files = Set(before.decisions.keys).union(after.decisions.keys)
        return files.contains { !decisionsEqual(before.decision($0), after.decision($0)) }
    }

    private struct FileFootprint {
        let domains: Set<DecisionDomain>
        let touchesMoments: Bool
        let touchesMarks: Bool
        let touchesNotes: Bool
        var touchesSnapshots = false
        let changesTimedItems: Bool
        let isFullReset: Bool

        func conflicts(with other: Self) -> Bool {
            if touchesMoments && other.touchesMoments { return true }
            if touchesMarks && other.touchesMarks { return true }
            if touchesNotes && other.touchesNotes { return true }
            if touchesSnapshots && other.touchesSnapshots { return true }
            if isFullReset && (!other.domains.isEmpty || other.isFullReset) { return true }
            if other.isFullReset && (!domains.isEmpty || isFullReset) { return true }
            if !domains.isDisjoint(with: other.domains) { return true }
            if (domains.contains(.styles) && other.domains.contains(.lookLink))
                || (domains.contains(.lookLink) && other.domains.contains(.styles)) {
                return true
            }
            if domains.contains(.timeline) && (other.domains.contains(.shotGrades) || other.changesTimedItems) {
                return true
            }
            if other.domains.contains(.timeline) && (domains.contains(.shotGrades) || changesTimedItems) {
                return true
            }
            return false
        }
    }

    enum Field: String, Codable {
        case picture, retouch, crop, stabilisation, clipMotion, videoFX, text, styles, audio, timeline, shotGrades, shotMatch, moments, mark, pictureReplacements, reelCover, notes, snapshots

        var scope: EditScope {
            switch self {
            case .picture, .styles, .shotGrades, .shotMatch: .styles
            case .retouch, .crop, .stabilisation: .picture
            case .text: .text
            case .audio: .audio
            case .clipMotion, .videoFX, .timeline, .moments, .pictureReplacements, .reelCover: .timeline
            case .mark, .notes, .snapshots: .media
            }
        }

        fileprivate var domain: DecisionDomain? {
            switch self {
            case .picture: .picture
            case .retouch: .retouch
            case .crop: .crop
            case .stabilisation: .stabilisation
            case .clipMotion: .clipMotion
            case .videoFX: .videoFX
            case .text: .text
            case .styles: .styles
            case .audio: .audio
            case .timeline: .timeline
            case .shotGrades: .shotGrades
            case .shotMatch: .shotMatch
            case .pictureReplacements: .pictureReplacements
            case .reelCover: .reelCover
            case .moments, .mark, .notes, .snapshots: nil
            }
        }

        init?(command: String) {
            switch command {
            case "picture set", "picture reset", "picture colour add", "picture colour set",
             "picture colour remove", "picture curve", "depth blur", "depth haze": self = .picture
            case "picture retouch add", "picture retouch add-stroke", "picture retouch add-brush",
                 "picture retouch add-patch", "picture retouch find-dust",
                 "picture retouch set", "picture retouch remove", "picture retouch clear":
                self = .retouch
            case "picture crop", "picture nudge", "picture rotate", "picture flip", "picture auto-frame",
                 "picture straighten", "picture perspective", "picture stretch", "picture distortion",
                 "picture lens", "picture swap-orientation", "picture variant", "picture geometry":
                self = .crop
            case "picture stabilize": self = .stabilisation
            case "picture replace set", "picture replace remove": self = .pictureReplacements
            case "motion preset", "motion keyframe set", "motion keyframe clear", "motion edge-clamp", "motion clear":
                self = .clipMotion
            case "fx add", "fx set", "fx remove", "fx clear":
                self = .videoFX
            case "text add", "text set", "text remove": self = .text
            case "style layers add", "style layers add-adjustment", "style layers set",
                 "style layers move", "style layers remove",
                 "mask set", "mask click", "mask correct", "mask track", "mask duplicate-inverted", "mask track-brush", "mask clear": self = .styles
            case "audio set", "audio preset", "audio match", "audio replace set", "audio replace remove": self = .audio
            case "timeline covers", "timeline split", "timeline speed", "timeline volume", "timeline level-dialogue", "timeline ramp", "timeline conform", "timeline freeze",
                 "timeline trim", "timeline remove-cut", "timeline close-gap", "timeline delete", "timeline reset",
                 "timeline transition set", "timeline transition clear", "timeline audio-split set",
                 "shots split", "media moments keep-only", "transcript apply":
                self = .timeline
            case "shots grade set", "shots grade reset": self = .shotGrades
            case "grade match apply", "grade match set", "grade match remove": self = .shotMatch
            case "media moments add", "media moments set", "media moments remove": self = .moments
            case "media mark", "media cull auto-pick", "media cull suggest", "media cull reject-flagged": self = .mark
            case "edit reel-cover": self = .reelCover
            case "notes set", "notes clear": self = .notes
            case "edit snapshot create", "edit snapshot delete": self = .snapshots
            default: return nil
            }
        }

        func value(for file: String, in state: WorkspaceState) -> Value {
            let decision = state.decision(file)
            return switch self {
            case .picture: .picture(decision.picture)
            case .retouch: {
                let retouch = RetouchState(decision)
                return .retouch(retouch.isEmpty ? nil : retouch)
            }()
            case .crop: .crop(CropState(decision))
            case .stabilisation: .stabilisation(decision.stabilisation)
            case .clipMotion: .clipMotion(decision.clipMotion)
            case .videoFX: .videoFX(decision.videoFX)
            case .text: .text(decision.textOverlays)
            case .styles: .styles(decision.styleLayers)
            case .audio: .audio(decision.audio)
            case .timeline: .timeline(decision.timeline)
            case .shotGrades: .shotGrades(decision.shotGrades)
            case .shotMatch: .shotMatch(decision.shotMatch)
            case .moments: .moments(state.moments(for: file))
            case .mark: .mark(state.mark(for: file))
            case .pictureReplacements: .pictureReplacements(decision.pictureReplacements)
            case .reelCover: .reelCover(decision.reelCover)
            case .notes: .notes(state.postNotes(for: file))
            case .snapshots: .snapshots(state.snapshots(for: file))
            }
        }
    }

    enum Value: Codable, Equatable {
        case picture(PictureAdjustments?)
        case retouch(RetouchState?)
        case crop(CropState)
        case stabilisation(StabilisationSettings?)
        case clipMotion(ClipMotion?)
        case videoFX([VideoFXSpan]?)
        case text([TextOverlay]?)
        case styles([StyleLayerDecision]?)
        case audio(AudioEdits?)
        case timeline(TimelineEdits?)
        case shotGrades(ShotGrades?)
        case shotMatch(ShotMatchLayer?)
        case moments(ClipMoments)
        case mark(MediaMark)
        case pictureReplacements([PictureReplacement]?)
        case reelCover(ReelCover?)
        case notes(PostNotes)
        case snapshots([EditSnapshot])

        static func == (lhs: Self, rhs: Self) -> Bool {
            switch lhs {
            case .picture(let a):
                if case .picture(let b) = rhs { return a == b }
                return false
            case .retouch(let a):
                if case .retouch(let b) = rhs {
                    return (a ?? RetouchState(spots: nil, operations: nil)) == (b ?? RetouchState(spots: nil, operations: nil))
                }
                return false
            case .crop(let a):
                if case .crop(let b) = rhs { return a == b }
                return false
            case .stabilisation(let a):
                if case .stabilisation(let b) = rhs { return a == b }
                return false
            case .clipMotion(let a):
                if case .clipMotion(let b) = rhs { return (a ?? ClipMotion()) == (b ?? ClipMotion()) }
                return false
            case .videoFX(let a):
                if case .videoFX(let b) = rhs { return (a ?? []) == (b ?? []) }
                return false
            case .text(let a):
                if case .text(let b) = rhs { return a == b }
                return false
            case .styles(let a):
                if case .styles(let b) = rhs { return a == b }
                return false
            case .audio(let a):
                if case .audio(let b) = rhs { return a == b }
                return false
            case .timeline(let a):
                if case .timeline(let b) = rhs { return a == b }
                return false
            case .shotGrades(let a):
                if case .shotGrades(let b) = rhs { return a == b }
                return false
            case .shotMatch(let a):
                if case .shotMatch(let b) = rhs { return a == b }
                return false
            case .moments(let a):
                if case .moments(let b) = rhs { return a == b }
                return false
            case .mark(let a):
                if case .mark(let b) = rhs { return a == b }
                return false
            case .pictureReplacements(let a):
                if case .pictureReplacements(let b) = rhs { return (a ?? []) == (b ?? []) }
                return false
            case .reelCover(let a):
                if case .reelCover(let b) = rhs { return a == b }
                return false
            case .notes(let a):
                if case .notes(let b) = rhs { return a == b }
                return false
            case .snapshots(let a):
                if case .snapshots(let b) = rhs { return a == b }
                return false
            }
        }

        func apply(to state: inout WorkspaceState, file: String, removeIfDefault: Bool,
                   companionShotGrades: ShotGrades?? = nil) {
            var decision = state.decision(file)
            switch self {
            case .picture(let picture): decision.picture = picture
            case .retouch(let retouch): (retouch ?? RetouchState(spots: nil, operations: nil)).apply(to: &decision)
            case .crop(let crop): crop.apply(to: &decision)
            case .stabilisation(let stabilisation): decision.stabilisation = stabilisation
            case .clipMotion(let clipMotion): decision.clipMotion = clipMotion
            case .videoFX(let videoFX): decision.videoFX = videoFX
            case .text(let overlays): decision.textOverlays = overlays
            case .styles(let layers): decision.styleLayers = layers
            case .audio(let audio): decision.audio = audio
            case .timeline(let timeline):
                decision.timeline = timeline
                if let companionShotGrades { decision.shotGrades = companionShotGrades }
            case .shotGrades(let shotGrades): decision.shotGrades = shotGrades
            case .shotMatch(let shotMatch): decision.shotMatch = shotMatch
            case .pictureReplacements(let replacements): decision.pictureReplacements = replacements
            case .reelCover(let reelCover): decision.reelCover = reelCover
            case .moments(let moments):
                state.setMoments(moments, for: file)
                return
            case .mark(let mark):
                state.setMarkOfFile(mark, file)
                return
            case .notes(let notes):
                state.setPostNotes(notes, for: file)
                return
            case .snapshots(let snapshots):
                state.setSnapshots(snapshots, for: file)
                if snapshots.isEmpty, removeIfDefault, state.virtualCopies?[file] == nil,
                   WorkspaceHistory.decisionsEqual(decision, AdditionalCommands.defaultDecision(file, state: state)) {
                    state.decisions[file] = nil
                }
                return
            }
            if removeIfDefault,
               WorkspaceHistory.decisionsEqual(decision, AdditionalCommands.defaultDecision(file, state: state)) {
                state.decisions[file] = nil
            } else {
                state.decisions[file] = decision
            }
        }

        func relinked(from old: String, to new: String) -> Self {
            switch self {
            case .pictureReplacements(let items): .pictureReplacements(WorkspaceHistory.relinkPictureReplacements(items, from: old, to: new))
            case .audio(let audio): .audio(WorkspaceHistory.relinkAudio(audio, from: old, to: new))
            case .snapshots(let snaps): .snapshots(WorkspaceHistory.relinkSnapshots(snaps, from: old, to: new))
            default: self
            }
        }
    }

    struct CompanionShotGrades: Codable, Equatable {
        let before: ShotGrades?
        let after: ShotGrades?
    }

    struct Patch: Codable {
        var file: String
        var before: Value
        var after: Value
        let hadDecision: Bool
        var companionShotGrades: CompanionShotGrades? = nil
    }

    struct CompoundPatch: Codable {
        var file: String
        var deltas: [DomainDelta]
        let hadDecision: Bool
        var beforeMoments: ClipMoments? = nil
        var afterMoments: ClipMoments? = nil

        private enum CodingKeys: String, CodingKey {
            case file, deltas, before, after, hadDecision, beforeMoments, afterMoments
        }

        init(file: String, deltas: [DomainDelta], hadDecision: Bool,
             beforeMoments: ClipMoments? = nil, afterMoments: ClipMoments? = nil) {
            self.file = file
            self.deltas = deltas
            self.hadDecision = hadDecision
            self.beforeMoments = beforeMoments
            self.afterMoments = afterMoments
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            file = try container.decode(String.self, forKey: .file)
            hadDecision = try container.decode(Bool.self, forKey: .hadDecision)
            beforeMoments = try container.decodeIfPresent(ClipMoments.self, forKey: .beforeMoments)
            afterMoments = try container.decodeIfPresent(ClipMoments.self, forKey: .afterMoments)
            // Legacy compound entries (from 16db769) stored full before/after Decision objects; convert on decode.
            if container.contains(.before), container.contains(.after) {
                let before = try container.decode(Decision.self, forKey: .before)
                let after = try container.decode(Decision.self, forKey: .after)
                deltas = DomainDelta.diff(from: before, to: after)
            } else {
                deltas = try container.decodeIfPresent([DomainDelta].self, forKey: .deltas) ?? []
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(file, forKey: .file)
            if !deltas.isEmpty { try container.encode(deltas, forKey: .deltas) }
            try container.encode(hadDecision, forKey: .hadDecision)
            try container.encodeIfPresent(beforeMoments, forKey: .beforeMoments)
            try container.encodeIfPresent(afterMoments, forKey: .afterMoments)
        }

        var changesMoments: Bool { beforeMoments != nil || afterMoments != nil }

        fileprivate var changedDomains: [DecisionDomain] { deltas.map(\.domain) }
    }

    struct CompositeProjectPatch: Codable, Equatable {
        let before: CompositeProject?
        let after: CompositeProject?
        let projectFilePath: String?
        let hasDistinctWorkspaceBefore: Bool
        let workspaceBefore: CompositeProject?

        private enum CodingKeys: String, CodingKey {
            case before, after, projectFilePath, hasDistinctWorkspaceBefore, workspaceBefore
        }

        init(
            before: CompositeProject?,
            after: CompositeProject?,
            projectFilePath: String? = nil,
            workspaceBefore: CompositeProject?? = nil
        ) {
            self.before = before
            self.after = after
            self.projectFilePath = projectFilePath
            if let workspaceBefore, workspaceBefore != before {
                self.hasDistinctWorkspaceBefore = true
                self.workspaceBefore = workspaceBefore
            } else {
                self.hasDistinctWorkspaceBefore = false
                self.workspaceBefore = nil
            }
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            before = try container.decodeIfPresent(CompositeProject.self, forKey: .before)
            after = try container.decodeIfPresent(CompositeProject.self, forKey: .after)
            projectFilePath = try container.decodeIfPresent(String.self, forKey: .projectFilePath)
            hasDistinctWorkspaceBefore = try container.decodeIfPresent(Bool.self, forKey: .hasDistinctWorkspaceBefore) ?? false
            workspaceBefore = try container.decodeIfPresent(CompositeProject.self, forKey: .workspaceBefore)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(before, forKey: .before)
            try container.encodeIfPresent(after, forKey: .after)
            try container.encodeIfPresent(projectFilePath, forKey: .projectFilePath)
            if hasDistinctWorkspaceBefore {
                try container.encode(true, forKey: .hasDistinctWorkspaceBefore)
                try container.encodeIfPresent(workspaceBefore, forKey: .workspaceBefore)
            }
        }

        var effectiveWorkspaceBefore: CompositeProject? {
            hasDistinctWorkspaceBefore ? workspaceBefore : before
        }
    }

    struct RecordAttachmentsPatch: Codable, Equatable {
        let before: WorkspaceState.RecordAttachmentsState
        let after: WorkspaceState.RecordAttachmentsState
    }

    struct CameraClocksPatch: Codable, Equatable {
        let before: [String: Double]?
        let after: [String: Double]?
    }

    /// A missing file and the one that took its place, by the names they had then.
    struct RelinkPatch: Codable, Equatable {
        let from: String
        let to: String
    }

    enum Kind {
        case field(Field, [Patch], label: String? = nil)
        case compound(scope: EditScope, label: String, patches: [CompoundPatch],
                      isFullReset: Bool = false, removedLooks: [RemovedLook] = [])
        case compositeProject(scope: EditScope, label: String, patch: CompositeProjectPatch)
        case recordAttachments(scope: EditScope, label: String, patch: RecordAttachmentsPatch)
        case cameraClocks(scope: EditScope, label: String, patch: CameraClocksPatch)
        case spatial(SpatialChange)
        case relink([RelinkPatch])
    }

    struct Entry: Codable {
        fileprivate(set) var sequence: Int
        let command: String
        var kind: Kind

        private enum CodingKeys: String, CodingKey {
            case sequence, command, field, patches, scope, label, compoundPatches, isFullReset, removedLooks
            case compositeProjectPatch, recordAttachmentsPatch, cameraClocksPatch, relinkPatches, spatialChange
        }

        init(sequence: Int, command: String, spatialChange: SpatialChange) {
            self.sequence = sequence
            self.command = command
            kind = .spatial(spatialChange)
        }

        init(sequence: Int, command: String, relinkPatches: [RelinkPatch]) {
            self.sequence = sequence
            self.command = command
            kind = .relink(relinkPatches)
        }

        init(sequence: Int, command: String, field: Field, patches: [Patch], label: String? = nil) {
            self.sequence = sequence
            self.command = command
            kind = .field(field, patches, label: label)
        }

        init(sequence: Int, command: String, scope: EditScope, label: String, patches: [CompoundPatch],
             isFullReset: Bool = false, removedLooks: [RemovedLook] = []) {
            self.sequence = sequence
            self.command = command
            kind = .compound(scope: scope, label: label, patches: patches,
                             isFullReset: isFullReset, removedLooks: removedLooks)
        }

        init(sequence: Int, command: String, scope: EditScope, label: String, compositeProjectPatch: CompositeProjectPatch) {
            self.sequence = sequence
            self.command = command
            kind = .compositeProject(scope: scope, label: label, patch: compositeProjectPatch)
        }

        init(sequence: Int, command: String, scope: EditScope, label: String, recordAttachmentsPatch: RecordAttachmentsPatch) {
            self.sequence = sequence
            self.command = command
            kind = .recordAttachments(scope: scope, label: label, patch: recordAttachmentsPatch)
        }

        init(sequence: Int, command: String, scope: EditScope, label: String, cameraClocksPatch: CameraClocksPatch) {
            self.sequence = sequence
            self.command = command
            kind = .cameraClocks(scope: scope, label: label, patch: cameraClocksPatch)
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sequence = try container.decode(Int.self, forKey: .sequence)
            command = try container.decode(String.self, forKey: .command)
            if let compositePatch = try container.decodeIfPresent(CompositeProjectPatch.self, forKey: .compositeProjectPatch) {
                let rawScope = try container.decodeIfPresent(String.self, forKey: .scope)
                let scope = rawScope.flatMap(EditScope.init(rawValue:)) ?? .media
                let label = try container.decodeIfPresent(String.self, forKey: .label) ?? command
                kind = .compositeProject(scope: scope, label: label, patch: compositePatch)
            } else if let change = try container.decodeIfPresent(SpatialChange.self, forKey: .spatialChange) {
                kind = .spatial(change)
            } else if let relinks = try container.decodeIfPresent([RelinkPatch].self, forKey: .relinkPatches) {
                kind = .relink(relinks)
            } else if let attachmentsPatch = try container.decodeIfPresent(RecordAttachmentsPatch.self, forKey: .recordAttachmentsPatch) {
                let rawScope = try container.decodeIfPresent(String.self, forKey: .scope)
                let scope = rawScope.flatMap(EditScope.init(rawValue:)) ?? .media
                let label = try container.decodeIfPresent(String.self, forKey: .label) ?? command
                kind = .recordAttachments(scope: scope, label: label, patch: attachmentsPatch)
            } else if let clocksPatch = try container.decodeIfPresent(CameraClocksPatch.self, forKey: .cameraClocksPatch) {
                let rawScope = try container.decodeIfPresent(String.self, forKey: .scope)
                let scope = rawScope.flatMap(EditScope.init(rawValue:)) ?? .media
                let label = try container.decodeIfPresent(String.self, forKey: .label) ?? command
                kind = .cameraClocks(scope: scope, label: label, patch: clocksPatch)
            } else if let compoundPatches = try container.decodeIfPresent([CompoundPatch].self, forKey: .compoundPatches) {
                let rawScope = try container.decodeIfPresent(String.self, forKey: .scope)
                let scope = rawScope.flatMap(EditScope.init(rawValue:)) ?? .media
                let label = try container.decodeIfPresent(String.self, forKey: .label) ?? command
                let isFullReset = try container.decodeIfPresent(Bool.self, forKey: .isFullReset) ?? (command == "edit reset")
                let removedLooks = try container.decodeIfPresent([RemovedLook].self, forKey: .removedLooks) ?? []
                kind = .compound(scope: scope, label: label, patches: compoundPatches,
                                 isFullReset: isFullReset, removedLooks: removedLooks)
            } else {
                let field = try container.decode(Field.self, forKey: .field)
                let patches = try container.decode([Patch].self, forKey: .patches)
                let label = try container.decodeIfPresent(String.self, forKey: .label)
                kind = .field(field, patches, label: label)
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(sequence, forKey: .sequence)
            try container.encode(command, forKey: .command)
            switch kind {
            case .field(let field, let patches, let label):
                try container.encode(field, forKey: .field)
                try container.encode(patches, forKey: .patches)
                try container.encodeIfPresent(label, forKey: .label)
            case .compound(let scope, let label, let patches, let isFullReset, let removedLooks):
                try container.encode(scope.rawValue, forKey: .scope)
                try container.encode(label, forKey: .label)
                try container.encode(patches, forKey: .compoundPatches)
                if isFullReset { try container.encode(true, forKey: .isFullReset) }
                if !removedLooks.isEmpty { try container.encode(removedLooks, forKey: .removedLooks) }
            case .compositeProject(let scope, let label, let patch):
                try container.encode(scope.rawValue, forKey: .scope)
                try container.encode(label, forKey: .label)
                try container.encode(patch, forKey: .compositeProjectPatch)
            case .recordAttachments(let scope, let label, let patch):
                try container.encode(scope.rawValue, forKey: .scope)
                try container.encode(label, forKey: .label)
                try container.encode(patch, forKey: .recordAttachmentsPatch)
            case .cameraClocks(let scope, let label, let patch):
                try container.encode(scope.rawValue, forKey: .scope)
                try container.encode(label, forKey: .label)
                try container.encode(patch, forKey: .cameraClocksPatch)
            case .spatial(let change):
                try container.encode(change, forKey: .spatialChange)
            case .relink(let patches):
                try container.encode(patches, forKey: .relinkPatches)
            }
        }

        var scope: EditScope {
            switch kind {
            case .field(let field, _, _): field.scope
            case .compound(let scope, _, _, _, _): scope
            case .compositeProject(let scope, _, _): scope
            case .recordAttachments(let scope, _, _): scope
            case .cameraClocks(let scope, _, _): scope
            case .spatial, .relink: .media
            }
        }

        var files: [String] {
            switch kind {
            case .field(_, let patches, _): patches.map(\.file)
            case .compound(_, _, let patches, _, _): patches.map(\.file)
            case .compositeProject, .recordAttachments, .spatial, .cameraClocks, .relink: []
            }
        }

        var isFullReset: Bool {
            if case .compound(_, _, _, let isFullReset, _) = kind { return isFullReset }
            return false
        }

        var isMark: Bool {
            if case .field(.mark, _, _) = kind { return true }
            return false
        }

        private var removedLookPaths: Set<String> {
            if case .compound(_, _, _, _, let removedLooks) = kind {
                return Set(removedLooks.map(\.look.path))
            }
            return []
        }

        private func restoredLookPaths(for file: String) -> Set<String> {
            switch kind {
            case .field(.styles, let patches, _):
                guard let patch = patches.first(where: { $0.file == file }),
                      case .styles(let layers) = patch.before else { return [] }
                return Set((layers ?? []).compactMap(\.styleKey))
            case .field, .compositeProject, .recordAttachments, .spatial, .cameraClocks, .relink:
                return []
            case .compound(_, _, let patches, _, _):
                guard let patch = patches.first(where: { $0.file == file }) else { return [] }
                return patch.deltas.reduce(into: Set<String>()) { $0.formUnion($1.beforeLookPaths) }
            }
        }

        var summary: [String: Any] {
            switch kind {
            case .field(let field, let patches, let label):
                var result: [String: Any] = ["sequence": sequence, "command": command, "scope": field.scope.rawValue, "files": patches.map(\.file)]
                if let label { result["label"] = label }
                return result
            case .compound(let scope, let label, let patches, _, _):
                return ["sequence": sequence, "command": command, "label": label, "scope": scope.rawValue,
                        "files": patches.map(\.file)]
            case .compositeProject(let scope, let label, let patch):
                var result: [String: Any] = [
                    "sequence": sequence,
                    "command": command,
                    "label": label,
                    "scope": scope.rawValue,
                    "files": patch.projectFilePath.map { [$0] } ?? [] as [String],
                ]
                if let projectFilePath = patch.projectFilePath {
                    result["projectPath"] = projectFilePath
                }
                return result
            case .recordAttachments(let scope, let label, _):
                return ["sequence": sequence, "command": command, "label": label, "scope": scope.rawValue,
                        "files": [] as [String]]
            case .spatial(let change):
                return ["sequence": sequence, "command": command, "label": command,
                        "scope": EditScope.media.rawValue, "files": [] as [String], "session": change.id.uuidString]
            case .cameraClocks(let scope, let label, _):
                return ["sequence": sequence, "command": command, "label": label, "scope": scope.rawValue,
                        "files": [] as [String]]
            case .relink(let patches):
                return ["sequence": sequence, "command": command, "label": relinkLabel(patches.count),
                        "scope": EditScope.media.rawValue, "files": patches.map(\.to),
                        "relinked": patches.map { ["old": $0.from, "new": $0.to] }]
            }
        }

        private func relinkLabel(_ count: Int) -> String { count == 1 ? "Relink File" : "Relink \(count) Files" }

        mutating func relink(from old: String, to new: String) {
            switch kind {
            case .field(let field, var patches, let label):
                for index in patches.indices {
                    if let moved = VirtualCopyKey.relinkedPath(for: patches[index].file, from: old, to: new) {
                        patches[index].file = moved
                    }
                    patches[index].before = patches[index].before.relinked(from: old, to: new)
                    patches[index].after = patches[index].after.relinked(from: old, to: new)
                }
                kind = .field(field, patches, label: label)
            case .compound(let scope, let label, var patches, let isFullReset, let removedLooks):
                for index in patches.indices {
                    if let moved = VirtualCopyKey.relinkedPath(for: patches[index].file, from: old, to: new) {
                        patches[index].file = moved
                    }
                    patches[index].deltas = patches[index].deltas.map { $0.relinked(from: old, to: new) }
                }
                kind = .compound(scope: scope, label: label, patches: patches,
                                 isFullReset: isFullReset, removedLooks: removedLooks)
            case .compositeProject, .recordAttachments, .spatial, .cameraClocks, .relink:
                break
            }
        }

        mutating func removeReferences(to file: String) -> Bool {
            switch kind {
            case .field(let field, var patches, let label):
                patches.removeAll { $0.file == file }
                guard !patches.isEmpty else { return false }
                kind = .field(field, patches, label: label)
                return true
            case .compound(let scope, let label, var patches, let isFullReset, let removedLooks):
                patches.removeAll { $0.file == file }
                guard !patches.isEmpty || !removedLooks.isEmpty else { return false }
                kind = .compound(scope: scope, label: label, patches: patches,
                                 isFullReset: isFullReset, removedLooks: removedLooks)
                return true
            case .compositeProject, .recordAttachments, .spatial, .cameraClocks:
                return true
            case .relink(var patches):
                patches.removeAll { $0.from == file || $0.to == file }
                kind = .relink(patches)
                return !patches.isEmpty
            }
        }

        func changesTimeline(for file: String) -> Bool {
            switch kind {
            case .field(let field, let patches, _):
                field == .timeline && patches.contains { $0.file == file }
            case .compound(_, _, let patches, _, _):
                patches.contains { $0.file == file && $0.deltas.contains { $0.domain == .timeline } }
            case .compositeProject, .recordAttachments, .spatial, .cameraClocks, .relink:
                false
            }
        }

        private func footprint(for file: String) -> FileFootprint? {
            switch kind {
            case .field(let field, let patches, _):
                guard let patch = patches.first(where: { $0.file == file }) else { return nil }
                var domains = Set<DecisionDomain>()
                if let domain = field.domain { domains.insert(domain) }
                if patch.companionShotGrades != nil { domains.insert(.shotGrades) }
                let changesTimedItems = switch (patch.before, patch.after) {
                case let (.text(before), .text(after)):
                    WorkspaceHistory.timedItemsChanged(before, after) { $0.start != nil || $0.end != nil }
                case let (.videoFX(before), .videoFX(after)):
                    WorkspaceHistory.timedItemsChanged(before, after) { $0.movesWithFootage }
                case let (.reelCover(before), .reelCover(after)):
                    WorkspaceHistory.isTimed(before) || WorkspaceHistory.isTimed(after)
                case let (.clipMotion(before), .clipMotion(after)):
                    before?.hasKeyframes == true || after?.hasKeyframes == true
                case let (.styles(before), .styles(after)):
                    WorkspaceHistory.timedItemsChanged(before, after) { $0.isTimeRanged }
                case let (.retouch(before), .retouch(after)):
                    WorkspaceHistory.timedItemsChanged(before?.spots, after?.spots) { $0.isTimed }
                        || WorkspaceHistory.timedItemsChanged(before?.operations, after?.operations) { $0.isTimed }
                case let (.audio(before), .audio(after)):
                    (before?.voiceReplacements ?? []) != (after?.voiceReplacements ?? [])
                case let (.pictureReplacements(before), .pictureReplacements(after)):
                    (before ?? []) != (after ?? [])
                default: false
                }
                return FileFootprint(domains: domains, touchesMoments: field == .moments,
                                     touchesMarks: field == .mark, touchesNotes: field == .notes,
                                     touchesSnapshots: field == .snapshots,
                                     changesTimedItems: changesTimedItems,
                                     isFullReset: false)
            case .compound(_, _, let patches, let isFullReset, _):
                guard let patch = patches.first(where: { $0.file == file }) else { return nil }
                let domains = isFullReset ? Set(DecisionDomain.allCases) : Set(patch.changedDomains)
                let changesTimedItems = patch.deltas.contains(where: \.changesTimedItems)
                return FileFootprint(domains: domains, touchesMoments: patch.changesMoments,
                                     touchesMarks: false, touchesNotes: false,
                                     changesTimedItems: changesTimedItems,
                                     isFullReset: isFullReset)
            case .compositeProject, .recordAttachments, .spatial, .cameraClocks, .relink:
                return nil
            }
        }

        func conflicts(with other: Entry, on file: String) -> Bool {
            if !other.removedLookPaths.isEmpty,
               !restoredLookPaths(for: file).isDisjoint(with: other.removedLookPaths) {
                return true
            }
            guard let ours = footprint(for: file), let theirs = other.footprint(for: file) else { return false }
            return ours.conflicts(with: theirs)
        }
    }

    private var applied: [Entry] = []
    private var undone: [Entry] = []
    private var sequence = 0

    var listing: [String: Any] {
        ["undo": applied.reversed().map(\.summary), "redo": undone.reversed().map(\.summary)]
    }

    var isEmpty: Bool { applied.isEmpty && undone.isEmpty }

    func references(_ file: String) -> Bool {
        let isCopy = VirtualCopyKey.isCopy(file)
        let matches: (String) -> Bool = { $0 == file || (!isCopy && VirtualCopyKey.sourcePath(of: $0) == file) }
        return applied.contains { $0.files.contains(where: matches) }
            || undone.contains { $0.files.contains(where: matches) }
    }

    var referencedPaths: [String] {
        var paths: [String] = []
        for entry in applied { paths.append(contentsOf: entry.files) }
        for entry in undone { paths.append(contentsOf: entry.files) }
        return paths
    }

    mutating func relink(from old: String, to new: String) {
        for index in applied.indices { applied[index].relink(from: old, to: new) }
        for index in undone.indices { undone[index].relink(from: old, to: new) }
    }

    static func relinkPictureReplacements(_ items: [PictureReplacement]?, from old: String, to new: String) -> [PictureReplacement]? {
        guard let items, !items.isEmpty else { return items }
        let (o, n) = (LibraryPathKey.normalizedFilePath(old), LibraryPathKey.normalizedFilePath(new))
        return items.movingReferences { LibraryPathKey.normalizedFilePath($0) == o ? n : nil }
    }

    static func relinkAudio(_ audio: AudioEdits?, from old: String, to new: String) -> AudioEdits? {
        guard var audio, !audio.voiceReplacements.isEmpty else { return audio }
        let (o, n) = (LibraryPathKey.normalizedFilePath(old), LibraryPathKey.normalizedFilePath(new))
        audio.voiceReplacements = audio.voiceReplacements.map {
            guard LibraryPathKey.normalizedFilePath($0.sourcePath) == o else { return $0 }
            var c = $0; c.sourcePath = n; return c
        }
        return audio
    }

    static func relinkSnapshots(_ snapshots: [EditSnapshot], from old: String, to new: String) -> [EditSnapshot] {
        snapshots.map { snap in
            var e = snap.edit
            let (p, a) = (relinkPictureReplacements(e.pictureReplacements, from: old, to: new), relinkAudio(e.audio, from: old, to: new))
            guard p != e.pictureReplacements || a != e.audio else { return snap }
            e.pictureReplacements = p; e.audio = a
            return snap.withEdit(e)
        }
    }

    mutating func removeReferences(to file: String) {
        applied = applied.compactMap { entry in
            var updated = entry
            return updated.removeReferences(to: file) ? updated : nil
        }
        undone = undone.compactMap { entry in
            var updated = entry
            return updated.removeReferences(to: file) ? updated : nil
        }
    }

    /// Whether an entry can undo and redo cleanly inside a project package's `edits.sqlite` and sidecars.
    /// Relinks, Record attachment changes, and Composite steps that write an external file or have no prior
    /// `composite.json` are left out of saved project history.
    private static func isSupportedInProject(_ entry: Entry) -> Bool {
        switch entry.kind {
        case .field(_, let patches, _):
            !patches.isEmpty
        case .compound(_, _, let patches, _, let removedLooks):
            !patches.isEmpty || !removedLooks.isEmpty
        case .compositeProject(_, _, let patch):
            patch.projectFilePath == nil && patch.effectiveWorkspaceBefore != nil
        case .spatial, .cameraClocks:
            true
        case .recordAttachments, .relink:
            false
        }
    }

    func isValidForProject(listedFiles: Set<String>) -> Bool {
        guard !isEmpty else { return false }
        let allEntries = applied + undone
        guard allEntries.allSatisfy(Self.isSupportedInProject) else { return false }
        return allEntries.allSatisfy { entry in
            entry.files.allSatisfy { listedFiles.contains($0) }
        }
    }

    func preparedForProject(listedFiles: Set<String>) -> WorkspaceHistory? {
        var copy = self
        copy.applied = copy.applied.filter(Self.isSupportedInProject)
        copy.undone = copy.undone.filter(Self.isSupportedInProject)
        guard copy.isValidForProject(listedFiles: listedFiles) else { return nil }
        return copy
    }

    mutating func dropOldest() -> Bool {
        if !applied.isEmpty {
            applied.removeFirst()
            return true
        }
        if !undone.isEmpty {
            undone.removeFirst()
            return true
        }
        return false
    }

    private static let compoundCommands: Set<String> = [
        "edit reset", "edit recipe", "edit copy-from", "edit enhance", "edit snapshot restore",
        "look apply", "look select", "look remove", "look link", "look unlink",
        "grade input", "grade auto", "style auto",
        "style layers move-adjustments", "style custom apply",
        "automation apply", "auto bias save-from", "auto bias update", "auto bias clear",
    ]

    /// A cover with a source frame finds it again by itself, so only one without moves with a timeline edit.
    private static func isTimed(_ cover: ReelCover?) -> Bool {
        cover.map { $0.sourceTimeSeconds == nil } ?? false
    }

    private static func timedItemsChanged<Item: Equatable>(_ before: [Item]?, _ after: [Item]?,
                                                           isTimed: (Item) -> Bool) -> Bool {
        (before ?? []).filter(isTimed) != (after ?? []).filter(isTimed)
    }

    private static func conflictMessage(for later: Entry) -> String {
        switch later.kind {
        case .field(let field, _, _):
            "The saved \(field.scope.title) values changed after this edit."
        case .compound(_, let label, _, _, _):
            "Undo “\(label)” first because it changes the same edits."
        case .compositeProject(_, let label, _):
            "Undo “\(label)” first because it changes the same Composite project."
        case .recordAttachments(_, let label, _):
            "Undo “\(label)” first because it changes the same Record attachments."
        case .spatial:
            "The 3D session changed after this edit."
        case .cameraClocks(_, let label, _):
            "Undo “\(label)” first because it changes the same camera clocks."
        case .relink:
            "Undo the relink first because it changes the same files."
        }
    }

    private static func compoundSpec(
        for command: Invocation, output: Any, after: WorkspaceState, patches: [CompoundPatch]
    ) -> (scope: EditScope, label: String) {
        switch command.command.id {
        case "edit reset":
            (.media, "Reset Edits")
        case "edit snapshot restore":
            (.media, "Restore Snapshot “\(command["name"] ?? "")”")
        case "edit recipe":
            (.batch, editRecipeLabel(for: command))
        case "edit copy-from":
            (.batch, command["groups"] != nil ? "Paste Edits Special" : "Paste Edits")
        case "edit enhance":
            editEnhanceSpec(for: command, patches: patches)
        case "look apply":
            (.styles, "Apply Styles to Media")
        case "look select":
            (.styles, lookSelectLabel(after: after, patches: patches))
        case "look remove":
            (.styles, "Remove Style")
        case "look link":
            (.styles, "Link Look")
        case "look unlink":
            (.styles, "Unlink Look")
        case "grade input":
            (.styles, gradeInputLabel(patches: patches))
        case "grade auto":
            (.styles, "Change Auto")
        case "style auto":
            (.styles, styleAutoLabel(command["controls"]))
        case "style layers move-adjustments":
            (.styles, "Move Adjustments to Brush")
        case "style custom apply":
            (.styles, "Apply Custom Style")
        case "automation apply":
            (.batch, automationApplyLabel(output: output))
        case "auto bias save-from":
            (.styles, "Remember My Tweaks")
        case "auto bias update":
            autoBiasUpdateSpec(for: command, patches: patches)
        case "auto bias clear":
            (.styles, "Turn Off Remembered Tweaks for This File")
        default:
            (.media, command.command.id)
        }
    }

    private static func autoBiasUpdateSpec(for command: Invocation, patches: [CompoundPatch]) -> (scope: EditScope, label: String) {
        let batchScope = (command["scope"].map { $0 != "current" } ?? false) || patches.count > 1
        return (batchScope ? .batch : .styles, "Update Remembered Tweaks")
    }

    private static func editEnhanceSpec(for command: Invocation, patches: [CompoundPatch]) -> (scope: EditScope, label: String) {
        let batchScope = (command["scope"].map { $0 != "current" } ?? false) || patches.count > 1
        if command["off"] != nil {
            return (batchScope ? .batch : .styles, "Enhance Off")
        }
        if command["on"] != nil {
            return (batchScope ? .batch : .styles, "Enhance On")
        }
        return batchScope ? (.batch, "Enhance Selection") : (.media, "Enhance")
    }

    private static func editRecipeLabel(for command: Invocation) -> String {
        if let saved = command["saved"]?.trimmingCharacters(in: .whitespacesAndNewlines), !saved.isEmpty {
            let name = RecipeLibraryStore.shared.find(nameOrID: saved)?.name ?? saved
            return "Apply \(name)"
        }
        if let encoded = try? command.arguments.first ?? BatchInput.jsonOption(command, name: "recipe"),
           let object = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any],
           object["version"] != nil,
           let name = (object["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return "Apply \(name)"
        }
        return "Apply Recipe"
    }

    private static func lookSelectLabel(after afterState: WorkspaceState, patches: [CompoundPatch]) -> String {
        guard let patch = patches.first,
              case .styles(_, let after) = patch.deltas.first(where: { $0.domain == .styles }) else {
            return "Adjust Style"
        }
        var changedLook = false
        for candidate in patches {
            guard case .styles(let candidateBefore, let candidateAfter) = candidate.deltas.first(where: { $0.domain == .styles }),
                  candidateAfter.look == after.look else {
                return "Adjust Style"
            }
            if candidateBefore.look != candidateAfter.look {
                changedLook = true
            }
        }
        guard changedLook else { return "Adjust Style" }
        guard let key = after.look else { return "Clear Style" }
        if let stock = StockLook(rawValue: key) { return "Choose \(stock.title)" }
        if let imported = afterState.looks.first(where: { $0.path == key }) { return "Choose \(imported.title)" }
        return "Choose Style"
    }

    private static func gradeInputLabel(patches: [CompoundPatch]) -> String {
        guard patches.count == 1, let patch = patches.first,
              case .input(let before, let after) = patch.deltas.first(where: { $0.domain == .input }) else {
            return "Change Input Profile"
        }
        let raw = InputProfile.cameraRaw.rawValue
        if before.input != after.input, before.input == raw || after.input == raw {
            return "Change RAW Rendering"
        }
        let standard = LogRendering.standard.rawValue
        if before.input == after.input, before.inputLut == after.inputLut,
           (before.rendering ?? standard) != (after.rendering ?? standard) {
            return after.input == raw ? "Change RAW Rendering" : "Change Input Profile"
        }
        return "Change Input Profile"
    }

    private static func styleAutoLabel(_ rawControls: String?) -> String {
        let controls = (try? rawControls.map(StyleAutoControl.parse)) ?? StyleAutoControl.all
        if controls == StyleAutoControl.all { return "Auto Adjustments" }
        if controls == StyleAutoControl.temperature { return "Auto Temperature" }
        if controls == StyleAutoControl.tone { return "Auto Tone" }
        if controls.count == 1, let control = controls.first { return "Auto \(control.title)" }
        return "Auto Adjustments"
    }

    private static func automationApplyLabel(output: Any) -> String {
        if let dict = output as? [String: Any],
           let workflow = dict["workflow"] as? [String: Any],
           let name = workflow["name"] as? String, !name.isEmpty {
            return "Apply \(name)"
        }
        return "Apply Workflow"
    }

    private static func timelineVolumeLabel(for command: Invocation) -> String {
        let isAll = command.arguments.first?.lowercased() == "all"
        let isReset = command.arguments.count >= 2 && (Double(command.arguments[1]).map { $0 == 0 } ?? false)
        switch (isAll, isReset) {
        case (true, true): return "Reset All Shot Volumes"
        case (true, false): return "Set Volume of All Shots"
        case (false, true): return "Reset Shot Volume"
        case (false, false): return "Set Shot Volume"
        }
    }

    private mutating func append(_ entry: Entry) {
        applied.append(entry)
        var markExcess = applied.count(where: \.isMark) - Self.markLimit
        if markExcess > 0 {
            applied.removeAll { entry in
                guard markExcess > 0, entry.isMark else { return false }
                markExcess -= 1
                return true
            }
        }
        var editExcess = applied.count(where: { !$0.isMark }) - Self.limit
        if editExcess > 0 {
            applied.removeAll { entry in
                guard editExcess > 0, !entry.isMark else { return false }
                editExcess -= 1
                return true
            }
        }
        undone.removeAll()
    }

    static func recordCompositeProject(
        command: String,
        label: String,
        before: CompositeProject?,
        after: CompositeProject?,
        projectFilePath: String?,
        workspaceBefore: CompositeProject?? = nil,
        in state: inout WorkspaceState
    ) throws {
        var history = state.history ?? WorkspaceHistory()
        let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
        guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
        history.sequence = nextSequence
        let patch = CompositeProjectPatch(
            before: before,
            after: after,
            projectFilePath: projectFilePath,
            workspaceBefore: workspaceBefore
        )
        history.append(Entry(sequence: history.sequence, command: command, scope: .media, label: label, compositeProjectPatch: patch))
        state.history = history
    }

    static func recordRecordAttachments(
        command: String,
        label: String,
        before: WorkspaceState.RecordAttachmentsState,
        after: WorkspaceState.RecordAttachmentsState,
        in state: inout WorkspaceState
    ) throws {
        var history = state.history ?? WorkspaceHistory()
        let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
        guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
        history.sequence = nextSequence
        let patch = RecordAttachmentsPatch(before: before, after: after)
        history.append(Entry(sequence: history.sequence, command: command, scope: .media, label: label, recordAttachmentsPatch: patch))
        state.history = history
    }

    /// The files a command relinked, from its result.
    static func relinkedFiles(_ id: String, output: Any) -> [RelinkPatch] {
        let moves: [[String: String]] = switch id {
        case "workspace relink", "media missing relink": (output as? [String: String]).map { [$0] } ?? []
        case "media missing relink-folder": (output as? [String: Any])?["relinked"] as? [[String: String]] ?? []
        default: []
        }
        return moves.compactMap { move in
            guard let old = move["old"], let new = move["new"], old != new else { return nil }
            return RelinkPatch(from: old, to: new)
        }
    }

    static func recording(command: Invocation, output: Any, before: WorkspaceState, after: inout WorkspaceState) throws {
        let id = command.command.id
        // Relink and dismiss already migrated or pruned references while the workspace was locked.
        if id == "media missing dismiss" || command["dry-run"] != nil { return }
        if ["workspace relink", "media missing relink", "media missing relink-folder"].contains(id) {
            let relinked = relinkedFiles(id, output: output)
            guard !relinked.isEmpty else { return }
            var history = after.history ?? WorkspaceHistory()
            history.sequence += 1
            // Steps waiting for Redo follow the files too, so they stay. Redone, they come after the relink. One that
            // relinked a file can't, and nor can those made after it, which come before it here.
            let lastRelink = history.undone.lastIndex { if case .relink = $0.kind { true } else { false } }
            var undone = Array(history.undone.suffix(from: lastRelink.map { $0 + 1 } ?? 0))
            history.append(Entry(sequence: history.sequence, command: id, relinkPatches: relinked))
            for index in undone.indices.reversed() {
                history.sequence += 1
                undone[index].sequence = history.sequence
            }
            history.undone = undone
            after.history = history
            return
        }
        if let change = after.spatialChanges.first {
            var history = before.history ?? WorkspaceHistory()
            guard history.sequence < Int.max else { throw CLIError.failed("E_HISTORY", "Edit sequence exhausted.") }
            history.sequence += 1
            history.append(Entry(sequence: history.sequence, command: id, spatialChange: change))
            after.history = history
            return
        }
        if id == "media clock match" || id == "media clock reset" {
            let beforeClocks = CameraClocks(before.cameraClocks).stored
            let afterClocks = CameraClocks(after.cameraClocks).stored
            guard beforeClocks != afterClocks else { return }
            var history = before.history ?? WorkspaceHistory()
            let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
            guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
            history.sequence = nextSequence
            let label = id == "media clock match" ? "Match Camera Clocks" : "Reset Camera Clocks"
            let patch = CameraClocksPatch(before: beforeClocks, after: afterClocks)
            history.append(Entry(sequence: history.sequence, command: id, scope: .media, label: label, cameraClocksPatch: patch))
            after.history = history
            return
        }
        before.seedCameraLogTags()

        let resolvedField: Field? = if id == "media versions" {
            command["reject-duplicates"] != nil ? .mark : (command["record-trim-moments"] != nil ? .moments : nil)
        } else {
            Field(command: id)
        }
        if var field = resolvedField {
            var files = Set(before.decisions.keys).union(after.decisions.keys)
            // Per-shot `grade match` commands mutate `shotGrades` rather than clip-level `shotMatch`.
            if field == .shotMatch,
               files.contains(where: { before.decision($0).shotGrades != after.decision($0).shotGrades }) {
                field = .shotGrades
            }
            if field == .moments {
                if let before = before.momentsByFile { files.formUnion(before.keys) }
                if let after = after.momentsByFile { files.formUnion(after.keys) }
            }
            if field == .mark {
                if let before = before.marks { files.formUnion(before.keys) }
                if let after = after.marks { files.formUnion(after.keys) }
            }
            if field == .notes {
                if let before = before.postNotes { files.formUnion(before.keys) }
                if let after = after.postNotes { files.formUnion(after.keys) }
            }
            if field == .snapshots {
                files.formUnion((before.editSnapshots ?? [:]).keys)
                files.formUnion((after.editSnapshots ?? [:]).keys)
            }
            // A timeline edit that moved anything timed puts it all back in the same undo.
            if field == .timeline, files.contains(where: { file in
                DomainDelta.diff(from: before.decision(file), to: after.decision(file))
                    .contains { $0.domain != .timeline && $0.domain != .shotGrades }
            }) {
                let compoundPatches = files.sorted().compactMap { file -> CompoundPatch? in
                    let deltas = DomainDelta.diff(from: before.decision(file), to: after.decision(file))
                    guard !deltas.isEmpty else { return nil }
                    return CompoundPatch(file: file, deltas: deltas, hadDecision: before.decisions[file] != nil)
                }
                if !compoundPatches.isEmpty {
                    var history = before.history ?? WorkspaceHistory()
                    let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
                    guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
                    history.sequence = nextSequence
                    let label: String = switch id {
                    case "timeline covers": "Remove Regions"
                    case "timeline speed": "Set Speed"
                    case "timeline volume": Self.timelineVolumeLabel(for: command)
                    case "timeline level-dialogue": "Level Dialogue"
                    case "timeline ramp": "Set Speed Ramp"
                    case "timeline conform": "Conform Frame Rate"
                    case "timeline freeze": "Insert Freeze Frame"
                    case "timeline trim": "Trim Timeline"
                    case "timeline close-gap": "Close Gap"
                    case "timeline delete": "Delete Shot"
                    case "timeline reset": "Reset All Cuts"
                    case "media moments keep-only": "Keep Only Moments"
                    case "transcript apply":
                        (output as? [String: Any])?["historyLabel"] as? String ?? "Clean Up Transcript"
                    default: id
                    }
                    history.append(Entry(sequence: history.sequence, command: id, scope: .timeline, label: label,
                                         patches: compoundPatches))
                    after.history = history
                    return
                }
            }
            // Spreading a style-layer edit onto a linked neighbour can change `look` or `strength`, and localising a
            // shared layer clears `lookLink` on the file itself.
            if field == .styles, files.contains(where: { file in
                let old = before.decision(file), new = after.decision(file)
                return old.look != new.look || old.strength != new.strength || old.lookLink != new.lookLink
            }) {
                let compoundPatches = files.sorted().compactMap { file -> CompoundPatch? in
                    let deltas = DomainDelta.diff(from: before.decision(file), to: after.decision(file))
                    guard !deltas.isEmpty else { return nil }
                    return CompoundPatch(file: file, deltas: deltas, hadDecision: before.decisions[file] != nil)
                }
                if !compoundPatches.isEmpty {
                    var history = before.history ?? WorkspaceHistory()
                    let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
                    guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
                    history.sequence = nextSequence
                    history.append(Entry(sequence: history.sequence, command: id, scope: .styles, label: "Adjust Style",
                                         patches: compoundPatches))
                    after.history = history
                    return
                }
            }
            let patches = files.sorted().compactMap { file -> Patch? in
                let old = field.value(for: file, in: before)
                let new = field.value(for: file, in: after)
                let companion: CompanionShotGrades?
                if field == .timeline {
                    let oldShots = before.decision(file).shotGrades
                    let newShots = after.decision(file).shotGrades
                    companion = oldShots != newShots ? CompanionShotGrades(before: oldShots, after: newShots) : nil
                } else {
                    companion = nil
                }
                guard old != new || companion != nil else { return nil }
                return Patch(file: file, before: old, after: new, hadDecision: before.decisions[file] != nil,
                             companionShotGrades: companion)
            }
            if !patches.isEmpty {
                var history = before.history ?? WorkspaceHistory()
                let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
                guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
                history.sequence = nextSequence
                let fieldLabel: String? = switch id {
                case "timeline covers": "Remove Regions"
                case "timeline volume": Self.timelineVolumeLabel(for: command)
                case "timeline level-dialogue": "Level Dialogue"
                case "transcript apply":
                    (output as? [String: Any])?["historyLabel"] as? String ?? "Clean Up Transcript"
                default: nil
                }
                history.append(Entry(sequence: history.sequence, command: id, field: field, patches: patches, label: fieldLabel))
                after.history = history
                return
            }
        } else if compoundCommands.contains(id) {
            var files = Set(before.decisions.keys).union(after.decisions.keys)
            if let beforeMoments = before.momentsByFile { files.formUnion(beforeMoments.keys) }
            if let afterMoments = after.momentsByFile { files.formUnion(afterMoments.keys) }
            let patches = files.sorted().compactMap { file -> CompoundPatch? in
                let deltas = DomainDelta.diff(from: before.decision(file), to: after.decision(file))
                let oldMoments = before.moments(for: file)
                let newMoments = after.moments(for: file)
                let momentsChanged = oldMoments != newMoments
                guard !deltas.isEmpty || momentsChanged else { return nil }
                return CompoundPatch(
                    file: file,
                    deltas: deltas,
                    hadDecision: before.decisions[file] != nil,
                    beforeMoments: momentsChanged ? oldMoments : nil,
                    afterMoments: momentsChanged ? newMoments : nil
                )
            }
            let removedLooks: [RemovedLook]
            if id == "look remove" {
                let remaining = Set(after.looks.map(\.path))
                removedLooks = before.looks.enumerated().compactMap { index, look in
                    remaining.contains(look.path) ? nil : RemovedLook(index: index, look: look)
                }
            } else {
                removedLooks = []
            }
            if !patches.isEmpty || !removedLooks.isEmpty {
                let (scope, label) = compoundSpec(for: command, output: output, after: after, patches: patches)
                var history = before.history ?? WorkspaceHistory()
                let (nextSequence, overflow) = history.sequence.addingReportingOverflow(1)
                guard !overflow else { throw CLIError.failed("E_HISTORY", "Workspace edit history is out of sequence numbers.") }
                history.sequence = nextSequence
                history.append(Entry(sequence: history.sequence, command: id, scope: scope, label: label,
                                     patches: patches, isFullReset: id == "edit reset", removedLooks: removedLooks))
                after.history = history
                return
            }
        }

        // A change outside this journal can invalidate the assumptions of a pending redo.
        if after.history?.undone.isEmpty == false,
           decisionsDiffer(before, after) || before.momentsByFile != after.momentsByFile ||
               before.marks != after.marks || before.postNotes != after.postNotes ||
               before.editSnapshots != after.editSnapshots || before.looks != after.looks ||
               before.compositeProject != after.compositeProject || before.recordAttachments != after.recordAttachments ||
               before.cameraClocks != after.cameraClocks {
            after.history?.undone.removeAll()
        }
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        state.seedCameraLogTags()
        var history = state.history ?? WorkspaceHistory()
        let action = command.command.id
        if action == "history list" { return (history.listing, nil) }

        let direction: EditDirection = action == "history undo" ? .undo : .redo
        var entries: [Entry]
        if direction == .undo {
            let scope = try command["scope"].map { raw in
                guard let scope = EditScope(rawValue: raw) else { throw CLIError.usage("Choose a valid edit scope.") }
                return scope
            }
            let candidates = history.applied.filter { scope == nil || $0.scope == scope }
            if let raw = command["to"] {
                let target = try command.integer(raw, in: 1...Int.max, label: "to")
                guard candidates.contains(where: { $0.sequence == target }) else {
                    throw CLIError.failed("E_HISTORY", "Choose an applied edit in this scope.")
                }
                entries = Array(candidates.filter { $0.sequence >= target }.reversed())
            } else {
                entries = candidates.last.map { [$0] } ?? []
            }
        } else {
            entries = history.undone.last.map { [$0] } ?? []
        }
        guard !entries.isEmpty else { throw CLIError.failed("E_HISTORY", "Nothing to \(direction.title.lowercased()).") }

        var next = state
        var registered = Set(state.files)
        let sequences = Set(entries.map(\.sequence))
        enum PendingCompositeFileState {
            case exists(CompositeProject)
            case absent
        }
        var simulatedCompositeFiles: [String: PendingCompositeFileState] = [:]
        var pendingCompositeFileOrder: [String] = []
        // Relinking renames files, so the steps after it in this list have to follow.
        for position in entries.indices {
            let entry = entries[position]
            switch entry.kind {
            case .relink(let patches):
                for patch in patches {
                    let (old, new) = direction == .undo ? (patch.to, patch.from) : (patch.from, patch.to)
                    guard next.files.contains(old), !next.hasReference(to: new), !history.references(new) else {
                        throw CLIError.failed("E_HISTORY", "The files changed after they were relinked.")
                    }
                    if direction == .redo, !FileManager.default.isReadableFile(atPath: new) {
                        throw CLIError.failed("E_HISTORY", "\(new) isn’t where it was.")
                    }
                    AdditionalCommands.moveAsset(from: old, to: new, in: &next)
                    history.relink(from: old, to: new)
                    for index in entries.indices { entries[index].relink(from: old, to: new) }
                }
                registered = Set(next.files)
            case .field(let field, let patches, _):
                for patch in patches {
                    guard registered.contains(patch.file) else {
                        throw CLIError.failed("E_HISTORY", "An item in this edit is outside the open workspace.")
                    }
                    if direction == .undo,
                       let later = history.applied.first(where: {
                           $0.sequence > entry.sequence && !sequences.contains($0.sequence)
                               && entry.conflicts(with: $0, on: patch.file)
                       }) {
                        throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                    }
                    let expected = direction == .undo ? patch.after : patch.before
                    guard field.value(for: patch.file, in: next) == expected else {
                        throw CLIError.failed("E_HISTORY", "The saved \(field.scope.title) values changed after this edit.")
                    }
                    if let companion = patch.companionShotGrades {
                        let expectedShots = direction == .undo ? companion.after : companion.before
                        guard next.decision(patch.file).shotGrades == expectedShots else {
                            throw CLIError.failed("E_HISTORY", "The saved \(EditScope.styles.title) values changed after this edit.")
                        }
                    }
                    let value = direction == .undo ? patch.before : patch.after
                    let companionValue: ShotGrades?? = patch.companionShotGrades.map { direction == .undo ? $0.before : $0.after }
                    value.apply(to: &next, file: patch.file, removeIfDefault: direction == .undo && !patch.hadDecision,
                                companionShotGrades: companionValue)
                }
            case .compound(let scope, _, let patches, _, let removedLooks):
                for patch in patches {
                    guard registered.contains(patch.file) else {
                        throw CLIError.failed("E_HISTORY", "An item in this edit is outside the open workspace.")
                    }
                    if direction == .undo,
                       let later = history.applied.first(where: {
                           $0.sequence > entry.sequence && !sequences.contains($0.sequence)
                               && entry.conflicts(with: $0, on: patch.file)
                       }) {
                        throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                    }
                    if !patch.deltas.isEmpty {
                        let currentDecision = next.decision(patch.file)
                        guard patch.deltas.allSatisfy({ $0.matches(currentDecision, direction: direction) }) else {
                            throw CLIError.failed("E_HISTORY", "The saved \(scope.title) values changed after this edit.")
                        }
                    }
                    if patch.changesMoments {
                        let expectedMoments = (direction == .undo ? patch.afterMoments : patch.beforeMoments) ?? ClipMoments()
                        guard next.moments(for: patch.file) == expectedMoments else {
                            throw CLIError.failed("E_HISTORY", "The saved \(EditScope.timeline.title) values changed after this edit.")
                        }
                    }
                    if !patch.deltas.isEmpty {
                        var updated = next.decision(patch.file)
                        for delta in patch.deltas { delta.apply(direction, to: &updated) }
                        if direction == .undo, !patch.hadDecision,
                           Self.decisionsEqual(updated, AdditionalCommands.defaultDecision(patch.file, state: next)) {
                            next.decisions[patch.file] = nil
                        } else {
                            next.decisions[patch.file] = updated
                        }
                    }
                    if patch.changesMoments {
                        let targetMoments = (direction == .undo ? patch.beforeMoments : patch.afterMoments) ?? ClipMoments()
                        next.setMoments(targetMoments, for: patch.file)
                    }
                }
                if !removedLooks.isEmpty {
                    if direction == .undo {
                        guard removedLooks.allSatisfy({ removed in
                            !next.looks.contains(where: { $0.path == removed.look.path })
                        }) else {
                            throw CLIError.failed("E_HISTORY", "The saved \(scope.title) values changed after this edit.")
                        }
                        for removed in removedLooks.sorted(by: { $0.index < $1.index }) {
                            next.looks.insert(removed.look, at: min(removed.index, next.looks.count))
                        }
                    } else {
                        guard removedLooks.allSatisfy({ removed in
                            next.looks.contains(where: { $0 == removed.look })
                        }) else {
                            throw CLIError.failed("E_HISTORY", "The saved \(scope.title) values changed after this edit.")
                        }
                        let paths = Set(removedLooks.map(\.look.path))
                        next.looks.removeAll { paths.contains($0.path) }
                    }
                }
            case .compositeProject(_, _, let patch):
                if direction == .undo,
                   let later = history.applied.first(where: { candidate in
                       guard candidate.sequence > entry.sequence && !sequences.contains(candidate.sequence) else { return false }
                       if case .compositeProject(_, _, let otherPatch) = candidate.kind {
                           return otherPatch.projectFilePath == patch.projectFilePath || otherPatch.projectFilePath == nil || patch.projectFilePath == nil
                       }
                       return false
                   }) {
                    throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                }
                let expectedWorkspace = direction == .undo ? patch.after : patch.effectiveWorkspaceBefore
                guard next.compositeProject == expectedWorkspace else {
                    throw CLIError.failed("E_HISTORY", "The saved Composite project changed after this edit.")
                }
                if let filePath = patch.projectFilePath {
                    let url = URL(fileURLWithPath: filePath)
                    let expectedFile = direction == .undo ? patch.after : patch.before
                    let currentFileState: PendingCompositeFileState
                    if let simulated = simulatedCompositeFiles[filePath] {
                        currentFileState = simulated
                    } else if FileManager.default.fileExists(atPath: url.path) {
                        guard let currentOnDisk = try? CompositeProject.load(from: url) else {
                            throw CLIError.failed("E_HISTORY", "The saved Composite project file changed after this edit.")
                        }
                        currentFileState = .exists(currentOnDisk)
                    } else {
                        currentFileState = .absent
                    }
                    if let expectedFile {
                        guard case .exists(let currentOnDisk) = currentFileState, currentOnDisk == expectedFile else {
                            throw CLIError.failed("E_HISTORY", "The saved Composite project file changed after this edit.")
                        }
                    } else {
                        guard case .absent = currentFileState else {
                            throw CLIError.failed("E_HISTORY", "The saved Composite project file changed after this edit.")
                        }
                    }
                    let targetFile = direction == .undo ? patch.before : patch.after
                    if simulatedCompositeFiles[filePath] == nil {
                        pendingCompositeFileOrder.append(filePath)
                    }
                    simulatedCompositeFiles[filePath] = targetFile.map { .exists($0) } ?? .absent
                }
                next.compositeProject = direction == .undo ? patch.effectiveWorkspaceBefore : patch.after
            case .recordAttachments(_, _, let patch):
                if direction == .undo,
                   let later = history.applied.first(where: { candidate in
                       guard candidate.sequence > entry.sequence && !sequences.contains(candidate.sequence) else { return false }
                       if case .recordAttachments = candidate.kind { return true }
                       return false
                   }) {
                    throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                }
                let expected = direction == .undo ? patch.after : patch.before
                let current = next.recordAttachments ?? WorkspaceState.RecordAttachmentsState()
                guard current == expected else {
                    throw CLIError.failed("E_HISTORY", "The saved Record attachments changed after this edit.")
                }
                let target = direction == .undo ? patch.before : patch.after
                next.recordAttachments = (target == WorkspaceState.RecordAttachmentsState()) ? nil : target
            case .spatial(let change):
                next.spatialChanges.append(direction == .undo ? change.reversed : change)
            case .cameraClocks(_, _, let patch):
                if direction == .undo,
                   let later = history.applied.first(where: { candidate in
                       guard candidate.sequence > entry.sequence && !sequences.contains(candidate.sequence) else { return false }
                       if case .cameraClocks = candidate.kind { return true }
                       return false
                   }) {
                    throw CLIError.failed("E_HISTORY", conflictMessage(for: later))
                }
                let expected = CameraClocks(direction == .undo ? patch.after : patch.before)
                let current = next.resolvedCameraClocks
                guard current == expected else {
                    throw CLIError.failed("E_HISTORY", "The saved camera clocks changed after this edit.")
                }
                let target = CameraClocks(direction == .undo ? patch.before : patch.after)
                next.cameraClocks = target.stored
            }
        }
        if let current = next.current, entries.contains(where: { $0.changesTimeline(for: current) }) {
            next.transport.playing = false
            if next.transport.time > 0 {
                let url = URL(fileURLWithPath: current)
                let timeline = next.decision(current).timeline ?? TimelineEdits()
                let duration: Double? = if let frames = try? await VideoFrameTimeline.load(from: url) {
                    if timeline.hasRetimeEdits {
                        try? await frames.retimedSegments(for: timeline).last?.end
                    } else {
                        await timeline.duration(sourceDuration: frames.duration)
                    }
                } else { nil }
                try Task.checkCancellation()
                if let duration { next.transport.time = min(next.transport.time, duration) }
            }
        }
        // Apply external Composite project file writes/removals only after EVERY entry validated cleanly.
        for filePath in pendingCompositeFileOrder {
            guard let finalState = simulatedCompositeFiles[filePath] else { continue }
            let url = URL(fileURLWithPath: filePath)
            switch finalState {
            case .exists(let targetFile):
                do {
                    try targetFile.save(to: url)
                } catch {
                    throw CLIError.failed("E_IO", "Could not restore Composite project '\(filePath)': \(error.localizedDescription)")
                }
            case .absent:
                if FileManager.default.fileExists(atPath: url.path) {
                    do {
                        try FileManager.default.removeItem(at: url)
                    } catch {
                        throw CLIError.failed("E_IO", "Could not remove Composite project '\(filePath)': \(error.localizedDescription)")
                    }
                }
            }
        }
        if direction == .undo {
            history.applied.removeAll { sequences.contains($0.sequence) }
            history.undone.append(contentsOf: entries)
        } else {
            history.undone.removeLast()
            history.applied.append(contentsOf: entries)
            history.applied.sort { $0.sequence < $1.sequence }
        }
        next.history = history
        return (["action": direction.title.lowercased(), "edits": entries.map(\.summary)], next)
    }
}
