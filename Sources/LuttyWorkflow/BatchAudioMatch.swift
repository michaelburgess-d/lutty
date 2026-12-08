import Foundation
import LuttyCore
import LuttyFoundation
import LuttySettings
import LuttyMLRuntime
import LuttyAudio
import LuttyComposite
import LuttyUnify

/// Pure, dormant Batch Match Audio preview and atomic transaction layer (Plan 22).
///
/// Reuses `AudioMatch.solve(_:options:)` and `AudioMatchAdjustment.applying(to:)` without duplicating
/// DSP or solver math. Validates scope, clip identities, timelines, snapshot tokens, profiles, and
/// `AudioEdits` fail-closed before producing any read-only preview or commit transaction.
public enum BatchAudioMatch {
    /// Default history label for one-step batch Match Audio commits.
    public static let historyLabel = "Match Audio"

    /// Lifecycle stage for Batch Match Audio preview and transaction results.
    public enum Stage: String, Codable, Equatable, Sendable {
        case previewReady
        case transactionReady
        case unavailable
    }

    /// Per-clip application disposition distinguishing deliberate audible matches from no-op skips.
    public enum Disposition: String, Codable, Equatable, Sendable {
        /// Audible clip solved in `.levels` or `.tone` mode (including an all-zero delta match).
        case matched
        /// Audible reference clip intentionally left unchanged (`options.keepReferenceUnchanged == true`)
        /// while still anchoring the solved baseline for the remaining clips.
        case referenceUnchanged
        /// Silent or unmeasurable clip left untouched.
        case skippedSilent
        /// Clip left untouched because `options.mode == .off`.
        case skippedOff
    }

    /// Reference selection anchored by stable file URL rather than transient array index.
    public enum Reference: Codable, Equatable, Sendable {
        case setMedian
        case clip(URL)

        public var clipURL: URL? {
            switch self {
            case .setMedian: nil
            case .clip(let url): url
            }
        }
    }

    /// Batch Match Audio configuration wrapping `AudioMatch.Options` with URL-based reference mapping.
    public struct Options: Codable, Equatable, Sendable {
        public var mode: AudioMatch.Mode
        public var reference: Reference
        public var speechTargetLUFS: Double
        public var ambienceOffsetDB: Double
        public var maxBoostDB: Double
        public var floorToleranceDB: Double
        public var rumbleRatioThreshold: Double
        public var highPassHz: Double
        public var maxEQDeltaDB: Double
        /// When `true` and an audible reference clip is active, the reference clip anchors the solver
        /// baseline while keeping its own `AudioEdits` strictly unchanged (`.referenceUnchanged`).
        public var keepReferenceUnchanged: Bool

        public init(
            mode: AudioMatch.Mode = .tone,
            reference: Reference = .setMedian,
            speechTargetLUFS: Double = AudioMatch.defaultSpeechTargetLUFS,
            ambienceOffsetDB: Double = AudioMatch.defaultAmbienceOffsetDB,
            maxBoostDB: Double = AudioMatch.defaultMaxBoostDB,
            floorToleranceDB: Double = AudioMatch.defaultFloorToleranceDB,
            rumbleRatioThreshold: Double = AudioMatch.defaultRumbleRatioThreshold,
            highPassHz: Double = AudioMatch.defaultHighPassHz,
            maxEQDeltaDB: Double = AudioMatch.defaultMaxEQDeltaDB,
            keepReferenceUnchanged: Bool = false
        ) {
            self.mode = mode
            self.reference = reference
            self.speechTargetLUFS = speechTargetLUFS
            self.ambienceOffsetDB = ambienceOffsetDB
            self.maxBoostDB = maxBoostDB
            self.floorToleranceDB = floorToleranceDB
            self.rumbleRatioThreshold = rumbleRatioThreshold
            self.highPassHz = highPassHz
            self.maxEQDeltaDB = maxEQDeltaDB
            self.keepReferenceUnchanged = keepReferenceUnchanged
        }

        private enum CodingKeys: String, CodingKey {
            case mode, reference, speechTargetLUFS, ambienceOffsetDB, maxBoostDB
            case floorToleranceDB, rumbleRatioThreshold, highPassHz, maxEQDeltaDB
            case keepReferenceUnchanged
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            mode = try container.decode(AudioMatch.Mode.self, forKey: .mode)
            reference = try container.decode(Reference.self, forKey: .reference)
            speechTargetLUFS = try container.decode(Double.self, forKey: .speechTargetLUFS)
            ambienceOffsetDB = try container.decode(Double.self, forKey: .ambienceOffsetDB)
            maxBoostDB = try container.decode(Double.self, forKey: .maxBoostDB)
            floorToleranceDB = try container.decode(Double.self, forKey: .floorToleranceDB)
            rumbleRatioThreshold = try container.decode(Double.self, forKey: .rumbleRatioThreshold)
            highPassHz = try container.decode(Double.self, forKey: .highPassHz)
            maxEQDeltaDB = try container.decode(Double.self, forKey: .maxEQDeltaDB)
            keepReferenceUnchanged = try container.decodeIfPresent(Bool.self, forKey: .keepReferenceUnchanged) ?? false
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(mode, forKey: .mode)
            try container.encode(reference, forKey: .reference)
            try container.encode(speechTargetLUFS, forKey: .speechTargetLUFS)
            try container.encode(ambienceOffsetDB, forKey: .ambienceOffsetDB)
            try container.encode(maxBoostDB, forKey: .maxBoostDB)
            try container.encode(floorToleranceDB, forKey: .floorToleranceDB)
            try container.encode(rumbleRatioThreshold, forKey: .rumbleRatioThreshold)
            try container.encode(highPassHz, forKey: .highPassHz)
            try container.encode(maxEQDeltaDB, forKey: .maxEQDeltaDB)
            if keepReferenceUnchanged {
                try container.encode(true, forKey: .keepReferenceUnchanged)
            }
        }

        /// Converts these batch options into `AudioMatch.Options` using a resolved index in the ordered scope.
        public func solverOptions(referenceIndex: Int?) -> AudioMatch.Options {
            AudioMatch.Options(
                mode: mode,
                referenceIndex: referenceIndex,
                speechTargetLUFS: speechTargetLUFS,
                ambienceOffsetDB: ambienceOffsetDB,
                maxBoostDB: maxBoostDB,
                floorToleranceDB: floorToleranceDB,
                rumbleRatioThreshold: rumbleRatioThreshold,
                highPassHz: highPassHz,
                maxEQDeltaDB: maxEQDeltaDB
            )
        }
    }

    /// Per-clip source and timeline dependency snapshot used to detect staleness before commit.
    public struct ClipIdentity: Codable, Equatable, Sendable {
        /// Existing file-revision fingerprint (`UnifyFileFingerprint.resolved(url)`), when available.
        public let sourceRevision: UnifyFileFingerprint?
        /// Timeline edits normalized with `rippleDelete = true` (UI preference only, matching `EditHistory`).
        public let timeline: TimelineEdits
        /// Optional per-clip snapshot token (for example track-selection or library-snapshot revision).
        public let snapshotToken: String?

        /// True when this clip carries a verifiable source fingerprint or clip-level snapshot token.
        public var canValidateSource: Bool {
            sourceRevision != nil || snapshotToken != nil
        }

        public init(
            sourceRevision: UnifyFileFingerprint? = nil,
            timeline: TimelineEdits = TimelineEdits(),
            snapshotToken: String? = nil
        ) {
            self.sourceRevision = sourceRevision
            self.timeline = BatchAudioMatch.normalizedTimeline(timeline)
            self.snapshotToken = BatchAudioMatch.normalizedToken(snapshotToken)
        }

        private enum CodingKeys: String, CodingKey {
            case sourceRevision, timeline, snapshotToken
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            sourceRevision = try container.decodeIfPresent(UnifyFileFingerprint.self, forKey: .sourceRevision)
            let decodedTimeline = try container.decodeIfPresent(TimelineEdits.self, forKey: .timeline) ?? TimelineEdits()
            timeline = BatchAudioMatch.normalizedTimeline(decodedTimeline)
            snapshotToken = BatchAudioMatch.normalizedToken(
                try container.decodeIfPresent(String.self, forKey: .snapshotToken)
            )
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encodeIfPresent(sourceRevision, forKey: .sourceRevision)
            try container.encode(timeline, forKey: .timeline)
            try container.encodeIfPresent(snapshotToken, forKey: .snapshotToken)
        }
    }

    /// Pure captured input snapshot passed into preview and transaction planning.
    public struct CapturedInput: Equatable, Sendable {
        public let orderedScope: [URL]
        public let audioEdits: [URL: AudioEdits]
        public let profiles: [URL: AudioMatchProfile]
        public let identities: [URL: ClipIdentity]
        public let scopeSnapshotToken: String?

        public init(
            orderedScope: [URL],
            audioEdits: [URL: AudioEdits],
            profiles: [URL: AudioMatchProfile],
            identities: [URL: ClipIdentity],
            scopeSnapshotToken: String? = nil
        ) {
            self.orderedScope = orderedScope
            self.audioEdits = audioEdits
            self.profiles = profiles
            self.identities = identities
            self.scopeSnapshotToken = BatchAudioMatch.normalizedToken(scopeSnapshotToken)
        }
    }

    /// Current scope, audio edits, and source/timeline identities validated before constructing a transaction.
    public struct CurrentState: Equatable, Sendable {
        public let orderedScope: [URL]
        public let audioEdits: [URL: AudioEdits]
        public let identities: [URL: ClipIdentity]
        public let scopeSnapshotToken: String?

        public init(
            orderedScope: [URL],
            audioEdits: [URL: AudioEdits],
            identities: [URL: ClipIdentity],
            scopeSnapshotToken: String? = nil
        ) {
            self.orderedScope = orderedScope
            self.audioEdits = audioEdits
            self.identities = identities
            self.scopeSnapshotToken = BatchAudioMatch.normalizedToken(scopeSnapshotToken)
        }
    }

    /// Explicit fail-closed validation and integrity reasons.
    public enum Failure: Codable, Equatable, Sendable, LocalizedError {
        case emptyScope
        case invalidClipURL(URL)
        case duplicateScopeClip(URL)
        case duplicateInputKey(URL)
        case missingProfile(URL)
        case invalidProfile(URL)
        case missingAudioEdits(URL)
        case invalidAudioEdits(URL)
        case missingGrade(URL)
        case missingClipIdentity(URL)
        case unavailableSourceValidation(URL)
        case invalidOptions
        case referenceNotInScope(URL)
        case silentReferenceClip(URL)
        case scopeChanged
        case staleScopeSnapshot
        case staleSourceIdentity(URL)
        case staleTimeline(URL)
        case staleAudioEdits(URL)
        case invalidPreview
        case invalidTransaction

        public var errorDescription: String? {
            switch self {
            case .emptyScope:
                return "Select at least one clip to match audio."
            case .invalidClipURL(let url):
                return "Clip URL is not a valid local file URL: \(url.absoluteString)."
            case .duplicateScopeClip(let url):
                return "Duplicate clip in batch scope: \(url.lastPathComponent)."
            case .duplicateInputKey(let url):
                return "Conflicting duplicate input entries for clip: \(url.lastPathComponent)."
            case .missingProfile(let url):
                return "Audio profile is missing for clip: \(url.lastPathComponent)."
            case .invalidProfile(let url):
                return "Audio profile is invalid for clip: \(url.lastPathComponent)."
            case .missingAudioEdits(let url):
                return "Audio edits are missing for clip: \(url.lastPathComponent)."
            case .invalidAudioEdits(let url):
                return "Audio edits are invalid for clip: \(url.lastPathComponent)."
            case .missingGrade(let url):
                return "Clip grade is missing for clip: \(url.lastPathComponent)."
            case .missingClipIdentity(let url):
                return "Source and timeline identity is missing for clip: \(url.lastPathComponent)."
            case .unavailableSourceValidation(let url):
                return "Source revision or snapshot validation is unavailable for clip: \(url.lastPathComponent)."
            case .invalidOptions:
                return "Match Audio options contain an out-of-range or non-finite value."
            case .referenceNotInScope(let url):
                return "Reference clip is not in the captured batch scope: \(url.lastPathComponent)."
            case .silentReferenceClip(let url):
                return "Reference clip has no measurable audio: \(url.lastPathComponent)."
            case .scopeChanged:
                return "Batch scope changed after Match Audio was prepared."
            case .staleScopeSnapshot:
                return "Batch snapshot changed after Match Audio was prepared."
            case .staleSourceIdentity(let url):
                return "Source file or snapshot changed for clip: \(url.lastPathComponent)."
            case .staleTimeline(let url):
                return "Timeline edits changed for clip: \(url.lastPathComponent)."
            case .staleAudioEdits(let url):
                return "Audio edits changed for clip: \(url.lastPathComponent)."
            case .invalidPreview:
                return "Batch Match Audio preview failed integrity validation."
            case .invalidTransaction:
                return "Batch Match Audio transaction failed integrity validation."
            }
        }
    }

    /// Pure fail-closed result wrapper separating ready values from explicit unavailable failures.
    public enum Outcome<Value: Sendable>: Sendable {
        case ready(Value)
        case unavailable(Failure)

        public var value: Value? {
            switch self {
            case .ready(let value): value
            case .unavailable: nil
            }
        }

        public var failure: Failure? {
            switch self {
            case .ready: nil
            case .unavailable(let failure): failure
            }
        }

        public var isReady: Bool { value != nil }
    }

    /// One read-only preview row aligned with `Preview.orderedScope`.
    public struct PreviewRow: Codable, Equatable, Sendable {
        public let clip: URL
        public let clipClass: AudioMatchProfile.ClipClass
        public let disposition: Disposition
        public let isReference: Bool
        public let identity: ClipIdentity
        public let adjustment: AudioMatchAdjustment
        public let before: AudioEdits
        public let after: AudioEdits

        public var hasAudioEditsChange: Bool { before != after }

        public init(
            clip: URL,
            clipClass: AudioMatchProfile.ClipClass,
            disposition: Disposition,
            isReference: Bool,
            identity: ClipIdentity,
            adjustment: AudioMatchAdjustment,
            before: AudioEdits,
            after: AudioEdits
        ) {
            self.clip = clip
            self.clipClass = clipClass
            self.disposition = disposition
            self.isReference = isReference
            self.identity = identity
            self.adjustment = adjustment
            self.before = before
            self.after = after
        }
    }

    /// Read-only Batch Match Audio preview produced without mutating any caller state.
    public struct Preview: Codable, Equatable, Sendable {
        public let orderedScope: [URL]
        public let options: Options
        public let resolvedReferenceClip: URL?
        public let resolvedReferenceIndex: Int?
        public let scopeSnapshotToken: String?
        public let rows: [PreviewRow]

        public var stage: Stage { .previewReady }
        public var matchedCount: Int { rows.count(where: { $0.disposition == .matched }) }
        public var referenceUnchangedCount: Int { rows.count(where: { $0.disposition == .referenceUnchanged }) }
        public var changedCount: Int { rows.count(where: \.hasAudioEditsChange) }
        public var skippedSilentCount: Int { rows.count(where: { $0.disposition == .skippedSilent }) }
        public var skippedOffCount: Int { rows.count(where: { $0.disposition == .skippedOff }) }

        public func row(for clip: URL) -> PreviewRow? {
            guard clip.isFileURL else { return nil }
            let target = clip.standardizedFileURL
            return rows.first { $0.clip == target }
        }
    }

    /// Prepared atomic grade-map update and `EditHistory` payload for one-step undo/redo.
    public struct GradeCommit: Sendable {
        /// Full grade dictionary with scoped audio updates applied and all unrelated clips/fields preserved.
        public let updatedGrades: [URL: Grade]
        /// Subset of grades whose `audio` decision actually changed.
        public let changedGrades: [URL: Grade]
        /// Ordered `EditHistoryChange` entries suitable for one `EditHistory.record(_:label:scope:)` step.
        public let historyChanges: [EditHistoryChange]
        public let label: String
        public let scope: EditScope

        public var hasChanges: Bool { !historyChanges.isEmpty }
    }

    /// Exact, serializable atomic transaction storing resolved adjustments and saved `AudioEdits` decisions.
    ///
    /// Applying, undoing, redoing, or replaying a transaction never re-runs `AudioMatch.solve`, never
    /// rebases against profiles, and never re-adds EQ deltas.
    public struct Transaction: Codable, Equatable, Sendable {
        /// One per-clip entry within an atomic `Transaction`.
        public struct Entry: Codable, Equatable, Sendable {
            public let clip: URL
            public let clipClass: AudioMatchProfile.ClipClass
            public let disposition: Disposition
            public let isReference: Bool
            public let identity: ClipIdentity
            public let adjustment: AudioMatchAdjustment
            public let before: AudioEdits
            public let after: AudioEdits

            public var hasAudioEditsChange: Bool { before != after }

            public init(
                clip: URL,
                clipClass: AudioMatchProfile.ClipClass,
                disposition: Disposition,
                isReference: Bool,
                identity: ClipIdentity,
                adjustment: AudioMatchAdjustment,
                before: AudioEdits,
                after: AudioEdits
            ) {
                self.clip = clip
                self.clipClass = clipClass
                self.disposition = disposition
                self.isReference = isReference
                self.identity = identity
                self.adjustment = adjustment
                self.before = before
                self.after = after
            }

            /// Replays the exact saved `after` decision onto `edits` without re-solving or re-adding EQ deltas.
            ///
            /// - `.referenceUnchanged`, `.skippedOff`, and `.skippedSilent` return `edits` unchanged.
            /// - `.matched` applies the saved field values from `AudioEdits.Change(before:after:)` and
            ///   enforces the resolved `gainDB` (including `0`) and `normalizeLoudness = false`, while
            ///   preserving unrelated edits on `edits`.
            public func replayingSavedDecision(onto edits: AudioEdits) -> AudioEdits {
                guard disposition == .matched else { return edits }
                var updated = edits
                if let change = AudioEdits.Change(before: before, after: after) {
                    change.apply(to: &updated)
                }
                updated.normalizeLoudness = after.normalizeLoudness
                updated.gainDB = after.gainDB
                return updated
            }
        }

        public let orderedScope: [URL]
        public let options: Options
        public let resolvedReferenceClip: URL?
        public let resolvedReferenceIndex: Int?
        public let scopeSnapshotToken: String?
        public let entries: [Entry]

        public var stage: Stage { .transactionReady }
        public var matchedCount: Int { entries.count(where: { $0.disposition == .matched }) }
        public var referenceUnchangedCount: Int { entries.count(where: { $0.disposition == .referenceUnchanged }) }
        public var changedCount: Int { entries.count(where: \.hasAudioEditsChange) }
        public var skippedSilentCount: Int { entries.count(where: { $0.disposition == .skippedSilent }) }
        public var skippedOffCount: Int { entries.count(where: { $0.disposition == .skippedOff }) }
        public var hasChanges: Bool { entries.contains(where: \.hasAudioEditsChange) }

        public func entry(for clip: URL) -> Entry? {
            guard clip.isFileURL else { return nil }
            let target = clip.standardizedFileURL
            return entries.first { $0.clip == target }
        }

        /// Verifies internal structural, option, reference, disposition, and saved-decision integrity.
        public func validate() -> Failure? {
            BatchAudioMatch.validateTransactionIntegrity(self)
        }

        /// Atomically applies saved `after` decisions to `currentAudioEdits` after verifying every
        /// scoped clip matches its captured `before` state. Unrelated clips are preserved verbatim.
        public func apply(to currentAudioEdits: [URL: AudioEdits]) -> Outcome<[URL: AudioEdits]> {
            if let failure = validate() { return .unavailable(failure) }
            switch BatchAudioMatch.resolveScopedMap(currentAudioEdits, scope: orderedScope, missing: Failure.missingAudioEdits) {
            case .failure(let failure):
                return .unavailable(failure)
            case .success(let resolved):
                for entry in entries {
                    guard let current = resolved[entry.clip] else {
                        return .unavailable(.missingAudioEdits(entry.clip))
                    }
                    guard current.value.isValid else {
                        return .unavailable(.invalidAudioEdits(entry.clip))
                    }
                    guard current.value == entry.before else {
                        return .unavailable(.staleAudioEdits(entry.clip))
                    }
                }
                var updated = currentAudioEdits
                for entry in entries where entry.hasAudioEditsChange {
                    if let key = resolved[entry.clip]?.originalKey {
                        updated[key] = entry.after
                    }
                }
                return .ready(updated)
            }
        }

        /// Atomically restores captured `before` decisions after verifying every scoped clip matches
        /// its committed `after` state. Unrelated clips are preserved verbatim.
        public func undo(in currentAudioEdits: [URL: AudioEdits]) -> Outcome<[URL: AudioEdits]> {
            if let failure = validate() { return .unavailable(failure) }
            switch BatchAudioMatch.resolveScopedMap(currentAudioEdits, scope: orderedScope, missing: Failure.missingAudioEdits) {
            case .failure(let failure):
                return .unavailable(failure)
            case .success(let resolved):
                for entry in entries {
                    guard let current = resolved[entry.clip] else {
                        return .unavailable(.missingAudioEdits(entry.clip))
                    }
                    guard current.value.isValid else {
                        return .unavailable(.invalidAudioEdits(entry.clip))
                    }
                    guard current.value == entry.after else {
                        return .unavailable(.staleAudioEdits(entry.clip))
                    }
                }
                var updated = currentAudioEdits
                for entry in entries where entry.hasAudioEditsChange {
                    if let key = resolved[entry.clip]?.originalKey {
                        updated[key] = entry.before
                    }
                }
                return .ready(updated)
            }
        }

        /// Atomically re-applies saved `after` decisions from the undone `before` state.
        public func redo(in currentAudioEdits: [URL: AudioEdits]) -> Outcome<[URL: AudioEdits]> {
            apply(to: currentAudioEdits)
        }

        /// Atomically replays exact saved `AudioEdits` decisions onto `targetAudioEdits` without
        /// re-running profiles, rebasing, or re-adding EQ deltas. Unrelated clips and unrelated fields
        /// on scoped clips are preserved.
        public func replay(onto targetAudioEdits: [URL: AudioEdits]) -> Outcome<[URL: AudioEdits]> {
            if let failure = validate() { return .unavailable(failure) }
            switch BatchAudioMatch.resolveScopedMap(targetAudioEdits, scope: orderedScope, missing: Failure.missingAudioEdits) {
            case .failure(let failure):
                return .unavailable(failure)
            case .success(let resolved):
                for entry in entries {
                    guard let current = resolved[entry.clip] else {
                        return .unavailable(.missingAudioEdits(entry.clip))
                    }
                    guard current.value.isValid else {
                        return .unavailable(.invalidAudioEdits(entry.clip))
                    }
                }
                var updated = targetAudioEdits
                for entry in entries {
                    guard let current = resolved[entry.clip] else { continue }
                    let replayed = entry.replayingSavedDecision(onto: current.value)
                    guard replayed.isValid else {
                        return .unavailable(.invalidAudioEdits(entry.clip))
                    }
                    if replayed != current.value {
                        updated[current.originalKey] = replayed
                    }
                }
                return .ready(updated)
            }
        }

        /// Validates every scoped clip's `Grade` (`audio` and normalized `timeline`) and produces a
        /// single atomic `GradeCommit` suitable for one-step `EditHistory.record(_:label:scope:)`.
        public func prepareGradeCommit(
            for grades: [URL: Grade],
            label: String = BatchAudioMatch.historyLabel,
            scope: EditScope = .batch
        ) -> Outcome<GradeCommit> {
            if let failure = validate() { return .unavailable(failure) }
            switch BatchAudioMatch.resolveScopedMap(grades, scope: orderedScope, missing: Failure.missingGrade) {
            case .failure(let failure):
                return .unavailable(failure)
            case .success(let resolved):
                for entry in entries {
                    guard let current = resolved[entry.clip] else {
                        return .unavailable(.missingGrade(entry.clip))
                    }
                    guard current.value.audio.isValid else {
                        return .unavailable(.invalidAudioEdits(entry.clip))
                    }
                    guard BatchAudioMatch.normalizedTimeline(current.value.timeline) == entry.identity.timeline else {
                        return .unavailable(.staleTimeline(entry.clip))
                    }
                    guard current.value.audio == entry.before else {
                        return .unavailable(.staleAudioEdits(entry.clip))
                    }
                }
                var updatedGrades = grades
                var changedGrades: [URL: Grade] = [:]
                var historyChanges: [EditHistoryChange] = []
                historyChanges.reserveCapacity(entries.count)
                for entry in entries where entry.hasAudioEditsChange {
                    guard let current = resolved[entry.clip] else { continue }
                    let beforeGrade = current.value
                    var afterGrade = beforeGrade
                    afterGrade.audio = entry.after
                    updatedGrades[current.originalKey] = afterGrade
                    changedGrades[current.originalKey] = afterGrade
                    historyChanges.append(EditHistoryChange(
                        media: current.originalKey,
                        before: beforeGrade,
                        after: afterGrade
                    ))
                }
                return .ready(GradeCommit(
                    updatedGrades: updatedGrades,
                    changedGrades: changedGrades,
                    historyChanges: historyChanges,
                    label: label,
                    scope: scope
                ))
            }
        }
    }

    // MARK: - Core Pure Entry Points

    /// Applies one resolved `AudioMatchAdjustment` at the batch apply boundary.
    ///
    /// - `.off` mode and `.silent` adjustments are strict no-ops.
    /// - Deliberate `.levels` or `.tone` solves on audible clips delegate to
    ///   `AudioMatchAdjustment.applying(to:)` and, when every solved delta is zero/`nil`, explicitly
    ///   set `gainDB = 0` and `normalizeLoudness = false` while preserving all other audio edits.
    public static func applyResolved(
        _ adjustment: AudioMatchAdjustment,
        mode: AudioMatch.Mode,
        to edits: AudioEdits = AudioEdits()
    ) -> AudioEdits {
        guard mode != .off, adjustment.clipClass != .silent else { return edits }
        var updated = adjustment.applying(to: edits)
        if isZeroDeltaAdjustment(adjustment) {
            updated.normalizeLoudness = false
            updated.gainDB = 0
        }
        return updated
    }

    /// Produces a read-only preview from a captured scope, per-clip audio edits, profiles, and identities.
    /// Never mutates caller state and fails closed on missing, duplicate, invalid, or unvalidatable inputs.
    public static func preview(
        _ captured: CapturedInput,
        options: Options = Options()
    ) -> Outcome<Preview> {
        switch validateCaptured(captured, options: options) {
        case .failure(let failure):
            return .unavailable(failure)
        case .success(let validated):
            return .ready(buildPreview(from: validated))
        }
    }

    /// Validates both captured inputs and live `current` state BEFORE running `AudioMatch.solve`,
    /// returning a single atomic `Transaction` or an explicit `.unavailable(Failure)`.
    public static func prepareTransaction(
        from captured: CapturedInput,
        current: CurrentState,
        options: Options = Options()
    ) -> Outcome<Transaction> {
        let validated: ValidatedCaptured
        switch validateCaptured(captured, options: options) {
        case .failure(let failure):
            return .unavailable(failure)
        case .success(let result):
            validated = result
        }

        if let failure = validateCurrent(
            current,
            expectedScope: validated.orderedScope,
            expectedScopeToken: validated.scopeSnapshotToken,
            expectedIdentities: validated.identities,
            expectedAudioEdits: validated.audioEdits
        ) {
            return .unavailable(failure)
        }

        let preview = buildPreview(from: validated)
        return .ready(transaction(from: preview))
    }

    /// Validates a previously built read-only `Preview` against live `current` state without re-running
    /// `AudioMatch.solve`, returning a single atomic `Transaction` matching the preview 1-to-1.
    public static func prepareTransaction(
        from preview: Preview,
        current: CurrentState
    ) -> Outcome<Transaction> {
        if let failure = validatePreviewIntegrity(preview) {
            return .unavailable(failure)
        }
        let expectedIdentities = preview.rows.map(\.identity)
        let expectedAudioEdits = preview.rows.map(\.before)
        if let failure = validateCurrent(
            current,
            expectedScope: preview.orderedScope,
            expectedScopeToken: preview.scopeSnapshotToken,
            expectedIdentities: expectedIdentities,
            expectedAudioEdits: expectedAudioEdits
        ) {
            return .unavailable(failure)
        }
        return .ready(transaction(from: preview))
    }

    // MARK: - Private Validation & Builders

    private struct ResolvedEntry<Value> {
        let originalKey: URL
        let value: Value
    }

    private struct ValidatedCaptured {
        let orderedScope: [URL]
        let options: Options
        let resolvedReferenceClip: URL?
        let resolvedReferenceIndex: Int?
        let scopeSnapshotToken: String?
        let audioEdits: [AudioEdits]
        let profiles: [AudioMatchProfile]
        let identities: [ClipIdentity]
    }

    private static func validateCaptured(
        _ captured: CapturedInput,
        options: Options
    ) -> Result<ValidatedCaptured, Failure> {
        let scope: [URL]
        switch validateOrderedScope(captured.orderedScope) {
        case .failure(let failure):
            return .failure(failure)
        case .success(let normalized):
            scope = normalized
        }

        guard areOptionsValid(options) else {
            return .failure(.invalidOptions)
        }

        let standardizedOptions: Options
        let resolvedReferenceClip: URL?
        let resolvedReferenceIndex: Int?
        switch options.reference {
        case .setMedian:
            standardizedOptions = options
            resolvedReferenceClip = nil
            resolvedReferenceIndex = nil
        case .clip(let rawRef):
            guard let refURL = standardizedFileURL(rawRef) else {
                return .failure(.invalidClipURL(rawRef))
            }
            guard let refIndex = scope.firstIndex(of: refURL) else {
                return .failure(.referenceNotInScope(refURL))
            }
            var copy = options
            copy.reference = .clip(refURL)
            standardizedOptions = copy
            resolvedReferenceClip = refURL
            resolvedReferenceIndex = refIndex
        }

        let resolvedAudioMap: [URL: ResolvedEntry<AudioEdits>]
        switch resolveScopedMap(captured.audioEdits, scope: scope, missing: Failure.missingAudioEdits) {
        case .failure(let failure): return .failure(failure)
        case .success(let map): resolvedAudioMap = map
        }

        let resolvedProfileMap: [URL: ResolvedEntry<AudioMatchProfile>]
        switch resolveScopedMap(captured.profiles, scope: scope, missing: Failure.missingProfile) {
        case .failure(let failure): return .failure(failure)
        case .success(let map): resolvedProfileMap = map
        }

        let resolvedIdentityMap: [URL: ResolvedEntry<ClipIdentity>]
        switch resolveScopedMap(captured.identities, scope: scope, missing: Failure.missingClipIdentity) {
        case .failure(let failure): return .failure(failure)
        case .success(let map): resolvedIdentityMap = map
        }

        let scopeToken = normalizedToken(captured.scopeSnapshotToken)
        var orderedAudio: [AudioEdits] = []
        var orderedProfiles: [AudioMatchProfile] = []
        var orderedIdentities: [ClipIdentity] = []
        orderedAudio.reserveCapacity(scope.count)
        orderedProfiles.reserveCapacity(scope.count)
        orderedIdentities.reserveCapacity(scope.count)

        for clip in scope {
            guard let audio = resolvedAudioMap[clip]?.value else {
                return .failure(.missingAudioEdits(clip))
            }
            guard audio.isValid else {
                return .failure(.invalidAudioEdits(clip))
            }
            guard let profile = resolvedProfileMap[clip]?.value else {
                return .failure(.missingProfile(clip))
            }
            guard isProfileValid(profile) else {
                return .failure(.invalidProfile(clip))
            }
            guard let identity = resolvedIdentityMap[clip]?.value else {
                return .failure(.missingClipIdentity(clip))
            }
            guard identity.canValidateSource || scopeToken != nil else {
                return .failure(.unavailableSourceValidation(clip))
            }
            orderedAudio.append(audio)
            orderedProfiles.append(profile)
            orderedIdentities.append(identity)
        }

        if standardizedOptions.mode != .off,
           let refIndex = resolvedReferenceIndex,
           let refClip = resolvedReferenceClip,
           orderedProfiles[refIndex].isSilent {
            return .failure(.silentReferenceClip(refClip))
        }

        return .success(ValidatedCaptured(
            orderedScope: scope,
            options: standardizedOptions,
            resolvedReferenceClip: resolvedReferenceClip,
            resolvedReferenceIndex: resolvedReferenceIndex,
            scopeSnapshotToken: scopeToken,
            audioEdits: orderedAudio,
            profiles: orderedProfiles,
            identities: orderedIdentities
        ))
    }

    private static func validateCurrent(
        _ current: CurrentState,
        expectedScope: [URL],
        expectedScopeToken: String?,
        expectedIdentities: [ClipIdentity],
        expectedAudioEdits: [AudioEdits]
    ) -> Failure? {
        if current.orderedScope.isEmpty {
            return .scopeChanged
        }
        let currentScope: [URL]
        switch validateOrderedScope(current.orderedScope) {
        case .failure(let failure):
            return failure
        case .success(let normalized):
            currentScope = normalized
        }
        guard currentScope == expectedScope else {
            return .scopeChanged
        }

        let currentScopeToken = normalizedToken(current.scopeSnapshotToken)
        guard currentScopeToken == expectedScopeToken else {
            return .staleScopeSnapshot
        }

        let resolvedIdentityMap: [URL: ResolvedEntry<ClipIdentity>]
        switch resolveScopedMap(current.identities, scope: expectedScope, missing: Failure.missingClipIdentity) {
        case .failure(let failure): return failure
        case .success(let map): resolvedIdentityMap = map
        }

        let resolvedAudioMap: [URL: ResolvedEntry<AudioEdits>]
        switch resolveScopedMap(current.audioEdits, scope: expectedScope, missing: Failure.missingAudioEdits) {
        case .failure(let failure): return failure
        case .success(let map): resolvedAudioMap = map
        }

        for index in expectedScope.indices {
            let clip = expectedScope[index]
            let expectedIdentity = expectedIdentities[index]
            let expectedAudio = expectedAudioEdits[index]

            guard let currentIdentity = resolvedIdentityMap[clip]?.value else {
                return .missingClipIdentity(clip)
            }
            guard currentIdentity.canValidateSource || currentScopeToken != nil else {
                return .unavailableSourceValidation(clip)
            }
            guard currentIdentity.sourceRevision == expectedIdentity.sourceRevision,
                  currentIdentity.snapshotToken == expectedIdentity.snapshotToken else {
                return .staleSourceIdentity(clip)
            }
            guard currentIdentity.timeline == expectedIdentity.timeline else {
                return .staleTimeline(clip)
            }

            guard let currentAudio = resolvedAudioMap[clip]?.value else {
                return .missingAudioEdits(clip)
            }
            guard currentAudio.isValid else {
                return .invalidAudioEdits(clip)
            }
            guard currentAudio == expectedAudio else {
                return .staleAudioEdits(clip)
            }
        }

        return nil
    }

    private static func buildPreview(from validated: ValidatedCaptured) -> Preview {
        let adjustments = AudioMatch.solve(
            validated.profiles,
            options: validated.options.solverOptions(referenceIndex: validated.resolvedReferenceIndex)
        )

        var rows: [PreviewRow] = []
        rows.reserveCapacity(validated.orderedScope.count)

        for index in validated.orderedScope.indices {
            let clip = validated.orderedScope[index]
            let profile = validated.profiles[index]
            let solvedAdjustment = adjustments[index]
            let before = validated.audioEdits[index]
            let isReference = validated.resolvedReferenceIndex == index
            let disposition: Disposition
            let adjustment: AudioMatchAdjustment
            let after: AudioEdits
            if validated.options.mode == .off {
                disposition = .skippedOff
                adjustment = solvedAdjustment
                after = before
            } else if profile.isSilent || solvedAdjustment.clipClass == .silent {
                disposition = .skippedSilent
                adjustment = solvedAdjustment
                after = before
            } else if isReference && validated.options.keepReferenceUnchanged {
                disposition = .referenceUnchanged
                adjustment = .neutral(clipClass: profile.clipClass)
                after = before
            } else {
                disposition = .matched
                adjustment = solvedAdjustment
                after = applyResolved(solvedAdjustment, mode: validated.options.mode, to: before)
            }
            rows.append(PreviewRow(
                clip: clip,
                clipClass: adjustment.clipClass,
                disposition: disposition,
                isReference: isReference,
                identity: validated.identities[index],
                adjustment: adjustment,
                before: before,
                after: after
            ))
        }

        return Preview(
            orderedScope: validated.orderedScope,
            options: validated.options,
            resolvedReferenceClip: validated.resolvedReferenceClip,
            resolvedReferenceIndex: validated.resolvedReferenceIndex,
            scopeSnapshotToken: validated.scopeSnapshotToken,
            rows: rows
        )
    }

    private static func transaction(from preview: Preview) -> Transaction {
        Transaction(
            orderedScope: preview.orderedScope,
            options: preview.options,
            resolvedReferenceClip: preview.resolvedReferenceClip,
            resolvedReferenceIndex: preview.resolvedReferenceIndex,
            scopeSnapshotToken: preview.scopeSnapshotToken,
            entries: preview.rows.map { row in
                Transaction.Entry(
                    clip: row.clip,
                    clipClass: row.clipClass,
                    disposition: row.disposition,
                    isReference: row.isReference,
                    identity: row.identity,
                    adjustment: row.adjustment,
                    before: row.before,
                    after: row.after
                )
            }
        )
    }

    private static func validatePreviewIntegrity(_ preview: Preview) -> Failure? {
        validatePayloadIntegrity(
            orderedScope: preview.orderedScope,
            options: preview.options,
            resolvedReferenceClip: preview.resolvedReferenceClip,
            resolvedReferenceIndex: preview.resolvedReferenceIndex,
            scopeSnapshotToken: preview.scopeSnapshotToken,
            items: preview.rows.map { row in
                IntegrityItem(
                    clip: row.clip,
                    clipClass: row.clipClass,
                    disposition: row.disposition,
                    isReference: row.isReference,
                    identity: row.identity,
                    adjustment: row.adjustment,
                    before: row.before,
                    after: row.after
                )
            },
            failure: .invalidPreview
        )
    }

    private static func validateTransactionIntegrity(_ transaction: Transaction) -> Failure? {
        validatePayloadIntegrity(
            orderedScope: transaction.orderedScope,
            options: transaction.options,
            resolvedReferenceClip: transaction.resolvedReferenceClip,
            resolvedReferenceIndex: transaction.resolvedReferenceIndex,
            scopeSnapshotToken: transaction.scopeSnapshotToken,
            items: transaction.entries.map { entry in
                IntegrityItem(
                    clip: entry.clip,
                    clipClass: entry.clipClass,
                    disposition: entry.disposition,
                    isReference: entry.isReference,
                    identity: entry.identity,
                    adjustment: entry.adjustment,
                    before: entry.before,
                    after: entry.after
                )
            },
            failure: .invalidTransaction
        )
    }

    private struct IntegrityItem {
        let clip: URL
        let clipClass: AudioMatchProfile.ClipClass
        let disposition: Disposition
        let isReference: Bool
        let identity: ClipIdentity
        let adjustment: AudioMatchAdjustment
        let before: AudioEdits
        let after: AudioEdits
    }

    private static func validatePayloadIntegrity(
        orderedScope: [URL],
        options: Options,
        resolvedReferenceClip: URL?,
        resolvedReferenceIndex: Int?,
        scopeSnapshotToken: String?,
        items: [IntegrityItem],
        failure: Failure
    ) -> Failure? {
        guard !orderedScope.isEmpty, orderedScope.count == items.count else { return failure }
        guard areOptionsValid(options) else { return failure }

        var seen: Set<URL> = []
        for url in orderedScope {
            guard let standardized = standardizedFileURL(url), standardized == url, seen.insert(url).inserted else {
                return failure
            }
        }

        let normalizedScopeToken = normalizedToken(scopeSnapshotToken)
        if scopeSnapshotToken != normalizedScopeToken { return failure }

        switch options.reference {
        case .setMedian:
            guard resolvedReferenceClip == nil, resolvedReferenceIndex == nil else { return failure }
        case .clip(let refURL):
            guard let standardized = standardizedFileURL(refURL),
                  standardized == refURL,
                  let expectedIndex = orderedScope.firstIndex(of: refURL),
                  resolvedReferenceClip == refURL,
                  resolvedReferenceIndex == expectedIndex else {
                return failure
            }
        }

        for index in orderedScope.indices {
            let clip = orderedScope[index]
            let item = items[index]
            guard item.clip == clip,
                  item.isReference == (resolvedReferenceIndex == index),
                  item.identity.canValidateSource || normalizedScopeToken != nil,
                  item.before.isValid,
                  item.after.isValid,
                  item.adjustment.isRendererCompatible,
                  item.adjustment.clipClass == item.clipClass else {
                return failure
            }

            if options.mode == .off {
                guard item.disposition == .skippedOff,
                      item.adjustment.isNeutral,
                      item.after == item.before else {
                    return failure
                }
            } else if item.clipClass == .silent {
                guard item.disposition == .skippedSilent,
                      item.adjustment.isNeutral,
                      item.after == item.before,
                      !item.isReference else {
                    return failure
                }
            } else if item.isReference && options.keepReferenceUnchanged {
                guard item.disposition == .referenceUnchanged,
                      item.adjustment.isNeutral,
                      item.after == item.before else {
                    return failure
                }
            } else {
                guard item.disposition == .matched,
                      item.after == applyResolved(item.adjustment, mode: options.mode, to: item.before) else {
                    return failure
                }
            }
        }

        return nil
    }

    private static func validateOrderedScope(_ rawScope: [URL]) -> Result<[URL], Failure> {
        guard !rawScope.isEmpty else { return .failure(.emptyScope) }
        var normalized: [URL] = []
        normalized.reserveCapacity(rawScope.count)
        var seen: Set<URL> = []
        for raw in rawScope {
            guard let url = standardizedFileURL(raw) else {
                return .failure(.invalidClipURL(raw))
            }
            guard seen.insert(url).inserted else {
                return .failure(.duplicateScopeClip(url))
            }
            normalized.append(url)
        }
        return .success(normalized)
    }

    private static func resolveScopedMap<Value>(
        _ map: [URL: Value],
        scope: [URL],
        missing: (URL) -> Failure
    ) -> Result<[URL: ResolvedEntry<Value>], Failure> {
        let scopeSet = Set(scope)
        var resolved: [URL: ResolvedEntry<Value>] = [:]
        resolved.reserveCapacity(scope.count)

        for (rawKey, value) in map {
            guard let standardized = standardizedFileURL(rawKey), scopeSet.contains(standardized) else {
                continue
            }
            if resolved[standardized] != nil {
                return .failure(.duplicateInputKey(standardized))
            }
            resolved[standardized] = ResolvedEntry(originalKey: rawKey, value: value)
        }

        for clip in scope where resolved[clip] == nil {
            return .failure(missing(clip))
        }
        return .success(resolved)
    }

    private static func areOptionsValid(_ options: Options) -> Bool {
        options.speechTargetLUFS.isFinite && AudioMatch.speechTargetRange.contains(options.speechTargetLUFS)
            && options.ambienceOffsetDB.isFinite && AudioMatch.ambienceOffsetRange.contains(options.ambienceOffsetDB)
            && options.maxBoostDB.isFinite && AudioMatch.maxBoostRange.contains(options.maxBoostDB)
            && options.floorToleranceDB.isFinite && options.floorToleranceDB >= 0
            && options.rumbleRatioThreshold.isFinite && (0.0...1.0).contains(options.rumbleRatioThreshold)
            && options.highPassHz.isFinite && AudioMatch.highPassRangeHz.contains(options.highPassHz)
            && options.maxEQDeltaDB.isFinite && (0.0...AudioEdits.eqRange.upperBound).contains(options.maxEQDeltaDB)
    }

    private static func isProfileValid(_ profile: AudioMatchProfile) -> Bool {
        guard profile.sampleRate.isFinite, profile.sampleRate >= 0,
              profile.channelCount >= 0,
              profile.frameCount >= 0,
              profile.speechFraction.isFinite, (0.0...1.0).contains(profile.speechFraction),
              profile.rumbleRatio.isFinite, (0.0...1.0).contains(profile.rumbleRatio) else {
            return false
        }
        if let integrated = profile.integratedLUFS, !integrated.isFinite { return false }
        if let speech = profile.speechLUFS, !speech.isFinite { return false }
        if let floor = profile.noiseFloorLUFS, !floor.isFinite { return false }
        if let peak = profile.truePeakDBTP, !peak.isFinite { return false }
        if let bands = profile.bandLevelsDB, !bands.isFinite { return false }
        return true
    }

    private static func isZeroDeltaAdjustment(_ adjustment: AudioMatchAdjustment) -> Bool {
        let resolvedGainDB = adjustment.gainDB.isFinite
            ? cleanZero(clamp(adjustment.gainDB, to: AudioEdits.gainRange))
            : 0
        let hasHighPass = adjustment.highPassHz.map { $0.isFinite && $0 > 0 } ?? false
        let resolvedNoise = adjustment.noiseReduction.isFinite
            ? cleanZero(clamp(adjustment.noiseReduction, to: AudioEdits.noiseRange))
            : 0
        let hasEQ = AudioEdits.EQBand.allCases.contains { band in
            let raw = adjustment.eqDeltasDB[band]
            return raw.isFinite && cleanZero(raw) != 0
        }
        return resolvedGainDB == 0 && !hasHighPass && resolvedNoise == 0 && !hasEQ
    }

    private static func standardizedFileURL(_ url: URL) -> URL? {
        guard url.isFileURL else { return nil }
        return url.standardizedFileURL
    }

    private static func normalizedTimeline(_ timeline: TimelineEdits) -> TimelineEdits {
        var normalized = timeline
        normalized.rippleDelete = true
        return normalized
    }

    private static func normalizedToken(_ token: String?) -> String? {
        guard let trimmed = token?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func cleanZero(_ value: Double) -> Double {
        abs(value) < 1e-12 ? 0 : value
    }

    private static func clamp(_ value: Double, to range: ClosedRange<Double>) -> Double {
        min(range.upperBound, max(range.lowerBound, value))
    }
}

extension BatchAudioMatch.Outcome: Equatable where Value: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.ready(let a), .ready(let b)): a == b
        case (.unavailable(let a), .unavailable(let b)): a == b
        default: false
        }
    }
}

fileprivate enum BatchAudioMatchOutcomeCodingKeys: String, CodingKey {
    case kind, value, failure
}

fileprivate enum BatchAudioMatchOutcomeKind: String, Codable {
    case ready, unavailable
}

extension BatchAudioMatch.Outcome: Codable where Value: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: BatchAudioMatchOutcomeCodingKeys.self)
        switch try container.decode(BatchAudioMatchOutcomeKind.self, forKey: .kind) {
        case .ready:
            self = .ready(try container.decode(Value.self, forKey: .value))
        case .unavailable:
            self = .unavailable(try container.decode(BatchAudioMatch.Failure.self, forKey: .failure))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: BatchAudioMatchOutcomeCodingKeys.self)
        switch self {
        case .ready(let value):
            try container.encode(BatchAudioMatchOutcomeKind.ready, forKey: .kind)
            try container.encode(value, forKey: .value)
        case .unavailable(let failure):
            try container.encode(BatchAudioMatchOutcomeKind.unavailable, forKey: .kind)
            try container.encode(failure, forKey: .failure)
        }
    }
}

extension BatchAudioMatch.Outcome where Value == BatchAudioMatch.Preview {
    public var stage: BatchAudioMatch.Stage {
        switch self {
        case .ready: .previewReady
        case .unavailable: .unavailable
        }
    }
}

extension BatchAudioMatch.Outcome where Value == BatchAudioMatch.Transaction {
    public var stage: BatchAudioMatch.Stage {
        switch self {
        case .ready: .transactionReady
        case .unavailable: .unavailable
        }
    }
}

public extension AudioMatchProfiler.Result {
    /// Builds a `BatchAudioMatch.ClipIdentity` anchored to this profiling result and `timeline`.
    func clipIdentity(timeline: TimelineEdits) -> BatchAudioMatch.ClipIdentity {
        BatchAudioMatch.ClipIdentity(
            sourceRevision: sourceRevision,
            timeline: timeline,
            snapshotToken: snapshotToken
        )
    }
}
