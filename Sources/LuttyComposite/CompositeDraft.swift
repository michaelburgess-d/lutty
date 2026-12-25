import CoreGraphics
import CoreMedia
import Foundation
import LuttyAudio
import LuttyCore
import LuttyFoundation

/// One reversible improvement applied to a Composite draft, described in plain words.
public struct CompositeDraftChange: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case speechCleanup = "speech-cleanup"
        case trimLeadingSilence = "trim-leading-silence"
        case trimTrailingSilence = "trim-trailing-silence"
        case frameSharedContent = "frame-shared-content"
        case hideIgnoredRegions = "hide-ignored-regions"
    }

    public let id: String
    public let kind: Kind
    public let title: String
    public let detail: String
    public let isApplied: Bool

    public init(
        id: String? = nil,
        kind: Kind,
        title: String,
        detail: String,
        isApplied: Bool = true
    ) {
        self.id = id ?? kind.rawValue
        self.kind = kind
        self.title = title
        self.detail = detail
        self.isApplied = isApplied
    }
}

/// Measurements gathered in the background for improving a Composite draft without modifying originals.
public struct CompositeDraftProposal: Equatable, Sendable {
    /// Primary voice source ID to clean up when a non-duplicate audio source exists.
    public var speechCleanupSourceID: String?
    /// Speech cleanup edits (reusing Tidy's voice isolation, noise reduction and loudness normalising).
    public var speechCleanupEdits: AudioEdits?
    /// Leading silence cut point in baseline master seconds (`>= 0`).
    public var leadingSilenceMasterSeconds: Double?
    /// Trailing silence end point in baseline master seconds (`> 0`).
    public var trailingSilenceMasterSeconds: Double?
    /// Detected shared-content crop (`CompositeScene.focusRegion`) for an uncropped screen source.
    public var sharedContentFocusRegion: CompositeRect?
    /// Screen source ID that `sharedContentFocusRegion` applies to.
    public var sharedContentSourceID: String?
    /// Whether `hideIgnoredRegions` should be enabled when ignore regions exist.
    public var hideIgnoredRegions: Bool

    public init(
        speechCleanupSourceID: String? = nil,
        speechCleanupEdits: AudioEdits? = nil,
        leadingSilenceMasterSeconds: Double? = nil,
        trailingSilenceMasterSeconds: Double? = nil,
        sharedContentFocusRegion: CompositeRect? = nil,
        sharedContentSourceID: String? = nil,
        hideIgnoredRegions: Bool = false
    ) {
        self.speechCleanupSourceID = speechCleanupSourceID
        self.speechCleanupEdits = speechCleanupEdits
        self.leadingSilenceMasterSeconds = leadingSilenceMasterSeconds
        self.trailingSilenceMasterSeconds = trailingSilenceMasterSeconds
        self.sharedContentFocusRegion = sharedContentFocusRegion
        self.sharedContentSourceID = sharedContentSourceID
        self.hideIgnoredRegions = hideIgnoredRegions
    }

    public var isEmpty: Bool {
        let hasSpeech = speechCleanupSourceID != nil && speechCleanupEdits != nil
        let hasLeading = leadingSilenceMasterSeconds.map { $0.isFinite && $0 > 1e-3 } ?? false
        let hasTrailing = trailingSilenceMasterSeconds.map { $0.isFinite && $0 > 1e-3 } ?? false
        let hasFraming = sharedContentSourceID != nil && sharedContentFocusRegion != nil
        return !hasSpeech && !hasLeading && !hasTrailing && !hasFraming && !hideIgnoredRegions
    }
}

/// Exact record of the values `CompositeDraft.apply` itself wrote, kept in memory so Review Changes,
/// Turn Off, Revert All, and Compare Original never touch or misclassify a person's later edits.
public struct CompositeAppliedDraft: Equatable, Sendable {
    public struct SpeechCleanup: Equatable, Sendable {
        public var sourceID: String
        public var sourceLabel: String
        public var appliedEdits: AudioEdits
        public var previousEdits: AudioEdits?
        public var assignedPrimaryVoice: Bool

        public init(
            sourceID: String,
            sourceLabel: String,
            appliedEdits: AudioEdits,
            previousEdits: AudioEdits?,
            assignedPrimaryVoice: Bool
        ) {
            self.sourceID = sourceID
            self.sourceLabel = sourceLabel
            self.appliedEdits = appliedEdits
            self.previousEdits = previousEdits
            self.assignedPrimaryVoice = assignedPrimaryVoice
        }
    }

    public struct LeadingTrim: Equatable, Sendable {
        public struct SourceDelta: Equatable, Sendable {
            public var sourceID: String
            public var appliedTrimStart: Double?
            public var appliedOffset: Double
            public var previousTrimStart: Double?
            public var previousOffset: Double

            public init(
                sourceID: String,
                appliedTrimStart: Double?,
                appliedOffset: Double,
                previousTrimStart: Double?,
                previousOffset: Double
            ) {
                self.sourceID = sourceID
                self.appliedTrimStart = appliedTrimStart
                self.appliedOffset = appliedOffset
                self.previousTrimStart = previousTrimStart
                self.previousOffset = previousOffset
            }
        }

        public struct InitialSceneDuration: Equatable, Sendable {
            public var sceneID: String
            public var appliedDuration: Double
            public var previousDuration: Double

            public init(sceneID: String, appliedDuration: Double, previousDuration: Double) {
                self.sceneID = sceneID
                self.appliedDuration = appliedDuration
                self.previousDuration = previousDuration
            }
        }

        public var cutMasterSeconds: Double
        public var sources: [SourceDelta]
        public var initialSceneDuration: InitialSceneDuration?

        public init(
            cutMasterSeconds: Double,
            sources: [SourceDelta],
            initialSceneDuration: InitialSceneDuration? = nil
        ) {
            self.cutMasterSeconds = cutMasterSeconds
            self.sources = sources
            self.initialSceneDuration = initialSceneDuration
        }
    }

    public struct TrailingTrim: Equatable, Sendable {
        public struct SourceDelta: Equatable, Sendable {
            public var sourceID: String
            public var appliedTrimEnd: Double
            public var previousTrimEnd: Double?

            public init(sourceID: String, appliedTrimEnd: Double, previousTrimEnd: Double?) {
                self.sourceID = sourceID
                self.appliedTrimEnd = appliedTrimEnd
                self.previousTrimEnd = previousTrimEnd
            }
        }

        public var cutMasterSeconds: Double
        public var removedSeconds: Double?
        public var sources: [SourceDelta]

        public init(cutMasterSeconds: Double, removedSeconds: Double?, sources: [SourceDelta]) {
            self.cutMasterSeconds = cutMasterSeconds
            self.removedSeconds = removedSeconds
            self.sources = sources
        }
    }

    public struct FramedScene: Equatable, Sendable {
        public var sceneID: String
        public var appliedFocusRegion: CompositeRect

        public init(sceneID: String, appliedFocusRegion: CompositeRect) {
            self.sceneID = sceneID
            self.appliedFocusRegion = appliedFocusRegion
        }
    }

    public var projectID: String
    public var speechCleanup: SpeechCleanup?
    public var leadingTrim: LeadingTrim?
    public var trailingTrim: TrailingTrim?
    public var framedScenes: [FramedScene]
    public var hidIgnoredRegions: Bool

    public init(
        projectID: String,
        speechCleanup: SpeechCleanup? = nil,
        leadingTrim: LeadingTrim? = nil,
        trailingTrim: TrailingTrim? = nil,
        framedScenes: [FramedScene] = [],
        hidIgnoredRegions: Bool = false
    ) {
        self.projectID = projectID
        self.speechCleanup = speechCleanup
        self.leadingTrim = leadingTrim
        self.trailingTrim = trailingTrim
        self.framedScenes = framedScenes
        self.hidIgnoredRegions = hidIgnoredRegions
    }

    public var isEmpty: Bool {
        speechCleanup == nil
            && leadingTrim == nil
            && trailingTrim == nil
            && framedScenes.isEmpty
            && !hidIgnoredRegions
    }

    /// Returns only the draft changes whose values in `project` still match what the draft itself wrote.
    public func activeChanges(in project: CompositeProject) -> [CompositeDraftChange] {
        guard project.id == projectID else { return [] }
        var changes: [CompositeDraftChange] = []

        if let sc = speechCleanup,
           let src = project.source(forID: sc.sourceID),
           src.audioEdits == sc.appliedEdits {
            changes.append(CompositeDraftChange(
                kind: .speechCleanup,
                title: "Clean speech",
                detail: "Isolate voice, reduce background noise and normalise loudness on \(sc.sourceLabel)."
            ))
        }

        if let lt = leadingTrim, isLeadingTrimActive(lt, in: project) {
            changes.append(CompositeDraftChange(
                kind: .trimLeadingSilence,
                title: "Trim leading silence",
                detail: "Trimmed \(CompositeDraft.formattedSeconds(lt.cutMasterSeconds)) of silence at the start."
            ))
        }

        if let tt = trailingTrim, isTrailingTrimActive(tt, in: project) {
            let detail = tt.removedSeconds.map { "Trimmed \(CompositeDraft.formattedSeconds($0)) of silence at the end." }
                ?? "Trimmed trailing silence after \(CompositeDraft.formattedSeconds(tt.cutMasterSeconds))."
            changes.append(CompositeDraftChange(
                kind: .trimTrailingSilence,
                title: "Trim trailing silence",
                detail: detail
            ))
        }

        let activeFramedCount = activeFramedScenes(in: project).count
        if activeFramedCount > 0 {
            let detail = activeFramedCount == 1
                ? "Framed the shared content in 1 scene."
                : "Framed the shared content across \(activeFramedCount) scenes."
            changes.append(CompositeDraftChange(
                kind: .frameSharedContent,
                title: "Frame shared content",
                detail: detail
            ))
        }

        if hidIgnoredRegions && project.hideIgnoredRegions && !project.ignoreRegions.isEmpty {
            let count = project.ignoreRegions.count
            changes.append(CompositeDraftChange(
                kind: .hideIgnoredRegions,
                title: "Hide ignored regions",
                detail: "Hid \(count) ignored \(count == 1 ? "region" : "regions")."
            ))
        }

        return changes
    }

    public func isActive(_ kind: CompositeDraftChange.Kind, in project: CompositeProject) -> Bool {
        guard project.id == projectID else { return false }
        switch kind {
        case .speechCleanup:
            guard let sc = speechCleanup, let src = project.source(forID: sc.sourceID) else { return false }
            return src.audioEdits == sc.appliedEdits
        case .trimLeadingSilence:
            return leadingTrim.map { isLeadingTrimActive($0, in: project) } ?? false
        case .trimTrailingSilence:
            return trailingTrim.map { isTrailingTrimActive($0, in: project) } ?? false
        case .frameSharedContent:
            return !activeFramedScenes(in: project).isEmpty
        case .hideIgnoredRegions:
            return hidIgnoredRegions && project.hideIgnoredRegions && !project.ignoreRegions.isEmpty
        }
    }

    /// Leading silence delta currently active in `project` (in seconds), or `0` when turned off or edited away.
    public func activeLeadingTrimDeltaSeconds(in project: CompositeProject) -> Double {
        guard project.id == projectID, let lt = leadingTrim, isLeadingTrimActive(lt, in: project) else { return 0 }
        return lt.cutMasterSeconds
    }

    /// The shared-content focus region still applied by this draft on at least one scene in `project`, if any.
    public func activeFocusRegion(in project: CompositeProject) -> CompositeRect? {
        guard project.id == projectID else { return nil }
        return activeFramedScenes(in: project).first?.appliedFocusRegion
    }

    /// Reverts only the values written by `kind` that still match what the draft applied, leaving all later edits intact.
    public func reverting(_ kind: CompositeDraftChange.Kind, in project: CompositeProject) -> CompositeProject {
        guard project.id == projectID else { return project }
        var updated = project
        let eps = 1e-6

        switch kind {
        case .speechCleanup:
            guard let sc = speechCleanup,
                  let idx = updated.sources.firstIndex(where: { $0.id == sc.sourceID }),
                  updated.sources[idx].audioEdits == sc.appliedEdits else {
                return project
            }
            updated.sources[idx].audioEdits = sc.previousEdits
            if sc.assignedPrimaryVoice && updated.audio.primaryVoiceSourceID == sc.sourceID {
                updated.audio.primaryVoiceSourceID = nil
            }

        case .trimLeadingSilence:
            guard let lt = leadingTrim, isLeadingTrimActive(lt, in: updated) else { return project }
            let cut = lt.cutMasterSeconds
            let deltaByID = Dictionary(lt.sources.map { ($0.sourceID, $0) }, uniquingKeysWith: { first, _ in first })
            for idx in updated.sources.indices {
                let src = updated.sources[idx]
                if let d = deltaByID[src.id] {
                    if !Self.equalOpt(d.appliedTrimStart, d.previousTrimStart) {
                        if Self.equalOpt(src.trimStartSeconds, d.appliedTrimStart) {
                            updated.sources[idx].trimStartSeconds = d.previousTrimStart
                            updated.sources[idx].offsetSeconds += (d.previousOffset - d.appliedOffset)
                        } else {
                            updated.sources[idx].offsetSeconds += cut
                        }
                    } else {
                        updated.sources[idx].offsetSeconds += cut
                    }
                } else if !(src.isStillImage && abs(src.offsetSeconds) <= eps && src.durationSeconds == nil) {
                    updated.sources[idx].offsetSeconds += cut
                }
            }
            for idx in updated.scenes.indices {
                if updated.scenes[idx].startSeconds > eps {
                    updated.scenes[idx].startSeconds += cut
                } else if let shortened = lt.initialSceneDuration,
                          updated.scenes[idx].id == shortened.sceneID,
                          Self.equalOpt(updated.scenes[idx].durationSeconds, shortened.appliedDuration) {
                    updated.scenes[idx].durationSeconds = shortened.previousDuration
                } else if let dur = updated.scenes[idx].durationSeconds {
                    updated.scenes[idx].durationSeconds = dur + cut
                }
            }
            for idx in updated.marks.indices {
                updated.marks[idx].timeSeconds += cut
            }
            for idx in updated.redoMarkers.indices {
                updated.redoMarkers[idx].timeSeconds += cut
            }

        case .trimTrailingSilence:
            guard let tt = trailingTrim, isTrailingTrimActive(tt, in: updated) else { return project }
            for d in tt.sources {
                if let idx = updated.sources.firstIndex(where: { $0.id == d.sourceID }),
                   Self.equalOpt(updated.sources[idx].trimEndSeconds, d.appliedTrimEnd) {
                    updated.sources[idx].trimEndSeconds = d.previousTrimEnd
                }
            }

        case .frameSharedContent:
            for framed in framedScenes {
                if let idx = updated.scenes.firstIndex(where: { $0.id == framed.sceneID }),
                   updated.scenes[idx].focusRegion == framed.appliedFocusRegion {
                    updated.scenes[idx].focusRegion = nil
                }
            }

        case .hideIgnoredRegions:
            if hidIgnoredRegions && updated.hideIgnoredRegions {
                updated.hideIgnoredRegions = false
            }
        }

        return updated
    }

    /// Reverts every remaining untouched value written by this draft, leaving all later user edits intact.
    public func revertingAll(in project: CompositeProject) -> CompositeProject {
        var updated = project
        for kind in CompositeDraftChange.Kind.allCases {
            updated = reverting(kind, in: updated)
        }
        return updated
    }

    private func activeFramedScenes(in project: CompositeProject) -> [FramedScene] {
        framedScenes.filter { framed in
            project.scenes.first(where: { $0.id == framed.sceneID })?.focusRegion == framed.appliedFocusRegion
        }
    }

    private func isLeadingTrimActive(_ lt: LeadingTrim, in project: CompositeProject) -> Bool {
        lt.sources.contains { d in
            guard !Self.equalOpt(d.appliedTrimStart, d.previousTrimStart),
                  let src = project.source(forID: d.sourceID) else {
                return false
            }
            return Self.equalOpt(src.trimStartSeconds, d.appliedTrimStart)
                && abs(src.offsetSeconds - d.appliedOffset) <= 1e-6
        }
    }

    private func isTrailingTrimActive(_ tt: TrailingTrim, in project: CompositeProject) -> Bool {
        tt.sources.contains { d in
            guard let src = project.source(forID: d.sourceID) else { return false }
            return Self.equalOpt(src.trimEndSeconds, d.appliedTrimEnd)
        }
    }

    private static func equalOpt(_ lhs: Double?, _ rhs: Double?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil): return true
        case let (a?, b?): return abs(a - b) <= 1e-6
        default: return false
        }
    }
}

/// Outcome of conflict-safe draft application against a live project.
public struct CompositeDraftApplyResult: Equatable, Sendable {
    public let project: CompositeProject
    public let appliedChanges: [CompositeDraftChange]
    public let skippedChanges: [CompositeDraftChange]
    public let appliedDraft: CompositeAppliedDraft

    public init(
        project: CompositeProject,
        appliedChanges: [CompositeDraftChange],
        skippedChanges: [CompositeDraftChange],
        appliedDraft: CompositeAppliedDraft
    ) {
        self.project = project
        self.appliedChanges = appliedChanges
        self.skippedChanges = skippedChanges
        self.appliedDraft = appliedDraft
    }

    public var didChange: Bool { !appliedChanges.isEmpty }
}

/// Deterministic, non-destructive draft improvements for recorded takes and Composite projects.
///
/// Reuses Tidy's speech cleanup (`AudioEdits`), `CompositeAnalysis.findActiveAudioSpan` across all
/// audible voice sources (leading and trailing silence only — never removing words, pauses, cues,
/// marks, attachments, or trims on projects with title cards or music), and
/// `CompositeAnalysis.detectRegions` for framing shared screen content via `CompositeScene.focusRegion`.
/// Recorded layouts, cues, and marks are preserved, and original files on disk are never modified.
public enum CompositeDraft {
    /// Speech cleanup settings matching `CompositeRegions.applyCleanupPreset(.tidy)`.
    public static var defaultSpeechCleanup: AudioEdits {
        var edits = AudioEdits()
        edits.voiceMode = .isolate
        edits.noiseReduction = 0.5
        edits.normalizeLoudness = true
        return edits
    }

    /// Resolves the primary voice source ID in `project` for speech cleanup.
    public static func primaryVoiceSourceID(in project: CompositeProject) -> String? {
        if let resolved = CompositePlanner.resolvePrimaryVoiceID(in: project) {
            return resolved
        }
        return project.sources.first(where: {
            ($0.hasAudio || $0.role == .voice) && $0.audioDuplicateOfSourceID == nil && !$0.isStillImage
        })?.id
    }

    /// Analyses `project` off the main actor to propose reversible draft improvements.
    /// Respects cooperative cancellation via `Task.checkCancellation()`.
    public static func analyze(
        for project: CompositeProject,
        baseDirectory: URL? = nil,
        sourceEdits: [String: CompositeSourceEditOverrides] = [:],
        screenSampleCount: Int = 4
    ) async throws -> CompositeDraftProposal {
        try Task.checkCancellation()
        let effectiveBase = resolvedBaseDirectory(for: project, explicit: baseDirectory)
        var proposal = CompositeDraftProposal()

        // 1. Speech cleanup on the primary voice carrier (if neither project nor per-file edits already set it).
        let primaryVoiceID = primaryVoiceSourceID(in: project)
        if let primaryVoiceID,
           let voiceSource = project.source(forID: primaryVoiceID),
           !voiceSource.isStillImage {
            let existingEdits = sourceEdits[primaryVoiceID]?.audioEdits ?? voiceSource.audioEdits
            if existingEdits == nil || existingEdits?.isNeutral == true {
                proposal.speechCleanupSourceID = primaryVoiceID
                proposal.speechCleanupEdits = defaultSpeechCleanup
            }
        }

        // 2. Leading and trailing silence trim across every audible voice source (never music, muted, or duplicates).
        let alreadyTrimmed = project.sources.contains { $0.trimStartSeconds != nil || $0.trimEndSeconds != nil }
        if !alreadyTrimmed && !hasTitleCardOrMusic(in: project) {
            let voiceSources = audibleVoiceSources(in: project, sourceEdits: sourceEdits)
            if !voiceSources.isEmpty {
                var earliestMasterStart: Double?
                var latestMasterEnd: Double?
                var allMeasured = true
                var scannedKeys: Set<String> = []

                for src in voiceSources {
                    try Task.checkCancellation()
                    let url = src.resolvedURL(relativeTo: effectiveBase)
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        allMeasured = false
                        break
                    }
                    let offset = src.offsetSeconds.isFinite ? src.offsetSeconds : 0
                    let dedupKey = "\(url.standardizedFileURL.path)#\(Int64((offset * 1000).rounded()))"
                    guard scannedKeys.insert(dedupKey).inserted else { continue }

                    if let span = try await CompositeAnalysis.findActiveAudioSpan(at: url) {
                        let masterStart = max(0, offset + span.start)
                        let masterEnd = max(masterStart, offset + span.end)
                        earliestMasterStart = earliestMasterStart.map { min($0, masterStart) } ?? masterStart
                        latestMasterEnd = latestMasterEnd.map { max($0, masterEnd) } ?? masterEnd
                    }
                }

                if allMeasured, let start = earliestMasterStart, let end = latestMasterEnd {
                    let leadingCandidate: Double? = (start >= 0.25 && canSafelyTrimLeading(start, in: project))
                        ? start
                        : nil
                    let trailingCandidate: Double? = {
                        let minEnd = (leadingCandidate ?? 0) + 0.25
                        guard end > minEnd else { return nil }
                        if let naturalEnd = estimatedNaturalDuration(of: project),
                           naturalEnd - end < 0.25 {
                            return nil
                        }
                        guard canSafelyTrimTrailing(end, in: project) else { return nil }
                        return end
                    }()
                    proposal.leadingSilenceMasterSeconds = leadingCandidate
                    proposal.trailingSilenceMasterSeconds = trailingCandidate
                }
            }
        }

        try Task.checkCancellation()

        // 3. Frame shared content on an uncropped screen source when Vision/edge panel detection finds
        //    a clean inset region without excessive enlargement.
        if let screenSource = project.sources.first(where: {
            $0.role == .screen && $0.region == nil && !$0.isStillImage
        }),
           hasEligibleSceneForFocusFraming(sourceID: screenSource.id, in: project) {
            let screenURL = screenSource.resolvedURL(relativeTo: effectiveBase)
            if FileManager.default.fileExists(atPath: screenURL.path) {
                let detection = try await CompositeAnalysis.detectRegions(
                    at: screenURL,
                    sampleCount: max(1, min(screenSampleCount, 12))
                )
                try Task.checkCancellation()
                if let rect = proposedSharedContentRect(from: detection, outputSize: project.output.canvasSize) {
                    proposal.sharedContentSourceID = screenSource.id
                    proposal.sharedContentFocusRegion = rect
                }
            }
        }

        // 4. Enable Hide Others when ignore regions exist and are currently visible.
        if !project.ignoreRegions.isEmpty && !project.hideIgnoredRegions {
            proposal.hideIgnoredRegions = true
        }

        return proposal
    }

    /// Selects a clean shared-content crop from `detection` only when the screen content is meaningfully
    /// inset from the full frame and will not enlarge past 1.5× on `outputSize`.
    public static func proposedSharedContentRect(
        from detection: CompositeRegionDetectionResult,
        outputSize: CGSize
    ) -> CompositeRect? {
        let candidates = detection.stretches
            .flatMap(\.regions)
            .filter { $0.role == .screen && $0.confidence >= 0.6 }
        guard let best = candidates.max(by: {
            ($0.rect.width * $0.rect.height) < ($1.rect.width * $1.rect.height)
        }) else {
            return nil
        }

        let rect = best.rect
        guard CompositeProject.isValidNormalizedRect(rect) else { return nil }

        let area = rect.width * rect.height
        // Skip full-frame captures (nothing to trim) and tiny crops (would over-zoom).
        guard area <= 0.88, area >= 0.30, rect.width >= 0.45, rect.height >= 0.45 else {
            return nil
        }

        // Avoid softening text/code beyond 1.5× when the source pixel dimensions are known.
        if detection.frameWidth > 0, detection.frameHeight > 0,
           outputSize.width > 0, outputSize.height > 0 {
            let cropW = rect.width * Double(detection.frameWidth)
            let cropH = rect.height * Double(detection.frameHeight)
            guard cropW > 1, cropH > 1 else { return nil }
            let scale = min(Double(outputSize.width) / cropW, Double(outputSize.height) / cropH)
            if scale > 1.5 {
                return nil
            }
        }

        return rect
    }

    /// Applies `proposal` onto `current` without overwriting any edits made between `baseline` and `current`.
    /// Any change kind present in `disabling` is omitted.
    public static func apply(
        _ proposal: CompositeDraftProposal,
        baseline: CompositeProject,
        to current: CompositeProject,
        disabling: Set<CompositeDraftChange.Kind> = []
    ) -> CompositeDraftApplyResult {
        var updated = current
        var applied: [CompositeDraftChange] = []
        var skipped: [CompositeDraftChange] = []
        var appliedDraft = CompositeAppliedDraft(projectID: current.id)

        // 1. Speech cleanup
        if !disabling.contains(.speechCleanup),
           let sourceID = proposal.speechCleanupSourceID,
           let cleanupEdits = proposal.speechCleanupEdits {
            let baseIdx = baseline.sources.firstIndex(where: { $0.id == sourceID })
            let curIdx = updated.sources.firstIndex(where: { $0.id == sourceID })
            let label = curIdx.map { sourceDisplayLabel(updated.sources[$0]) }
                ?? baseIdx.map { sourceDisplayLabel(baseline.sources[$0]) }
                ?? "Voice"
            let change = CompositeDraftChange(
                kind: .speechCleanup,
                title: "Clean speech",
                detail: "Isolate voice, reduce background noise and normalise loudness on \(label)."
            )
            if let baseIdx, let curIdx {
                let baseSource = baseline.sources[baseIdx]
                let curSource = updated.sources[curIdx]
                let primaryChanged = updated.audio.primaryVoiceSourceID != baseline.audio.primaryVoiceSourceID
                let editsChanged = curSource.audioEdits != baseSource.audioEdits
                let muteChanged = updated.audio.sourceMuted[sourceID] != baseline.audio.sourceMuted[sourceID]
                    || curSource.audioMuted != baseSource.audioMuted
                if primaryChanged || editsChanged || muteChanged {
                    skipped.append(CompositeDraftChange(
                        kind: change.kind,
                        title: change.title,
                        detail: change.detail,
                        isApplied: false
                    ))
                } else {
                    let previousEdits = curSource.audioEdits
                    let assignedPrimary = updated.audio.primaryVoiceSourceID == nil
                    updated.sources[curIdx].audioEdits = cleanupEdits
                    if assignedPrimary {
                        updated.audio.primaryVoiceSourceID = sourceID
                    }
                    appliedDraft.speechCleanup = CompositeAppliedDraft.SpeechCleanup(
                        sourceID: sourceID,
                        sourceLabel: label,
                        appliedEdits: cleanupEdits,
                        previousEdits: previousEdits,
                        assignedPrimaryVoice: assignedPrimary
                    )
                    applied.append(change)
                }
            } else {
                skipped.append(CompositeDraftChange(
                    kind: change.kind,
                    title: change.title,
                    detail: change.detail,
                    isApplied: false
                ))
            }
        }

        // Capture pre-trim state so trailing trim conflict checks see user edits, not our own leading trim.
        let preTrimCurrent = updated

        // 2. Leading silence trim (only when nothing but silence lies in [0, cutStartMaster))
        var appliedLeadingMaster: Double = 0
        if !disabling.contains(.trimLeadingSilence),
           let cutStartMaster = proposal.leadingSilenceMasterSeconds,
           cutStartMaster.isFinite, cutStartMaster >= 0.25 {
            let detail = "Trimmed \(formattedSeconds(cutStartMaster)) of silence at the start."
            let change = CompositeDraftChange(
                kind: .trimLeadingSilence,
                title: "Trim leading silence",
                detail: detail
            )
            if hasLeadingTrimConflict(baseline: baseline, current: updated) {
                skipped.append(CompositeDraftChange(
                    kind: change.kind,
                    title: change.title,
                    detail: change.detail,
                    isApplied: false
                ))
            } else if canSafelyTrimLeading(cutStartMaster, in: updated),
                      let leadingRecord = applyLeadingSilenceTrim(cutStartMaster, to: &updated) {
                appliedLeadingMaster = cutStartMaster
                appliedDraft.leadingTrim = leadingRecord
                applied.append(change)
            }
        }

        // 3. Trailing silence trim (only when nothing but silence lies after cutEndMaster)
        if !disabling.contains(.trimTrailingSilence),
           let cutEndMaster = proposal.trailingSilenceMasterSeconds,
           cutEndMaster.isFinite, cutEndMaster > appliedLeadingMaster + 0.25 {
            let removedTrailing: Double? = estimatedNaturalDuration(of: baseline).flatMap { total in
                let delta = total - cutEndMaster
                return delta >= 0.25 ? delta : nil
            }
            let detail = removedTrailing.map { "Trimmed \(formattedSeconds($0)) of silence at the end." }
                ?? "Trimmed trailing silence after \(formattedSeconds(cutEndMaster))."
            let change = CompositeDraftChange(
                kind: .trimTrailingSilence,
                title: "Trim trailing silence",
                detail: detail
            )
            let effectiveEndMaster = cutEndMaster - appliedLeadingMaster
            if hasTrailingTrimConflict(baseline: baseline, current: preTrimCurrent) {
                skipped.append(CompositeDraftChange(
                    kind: change.kind,
                    title: change.title,
                    detail: change.detail,
                    isApplied: false
                ))
            } else if canSafelyTrimTrailing(effectiveEndMaster, in: updated),
                      let trailingRecord = applyTrailingSilenceTrim(
                          effectiveEndMaster: effectiveEndMaster,
                          originalCutMaster: cutEndMaster,
                          removedSeconds: removedTrailing,
                          to: &updated
                      ) {
                appliedDraft.trailingTrim = trailingRecord
                applied.append(change)
            }
        }

        // 4. Frame shared content (`CompositeScene.focusRegion`) only on scenes with a built-in focus slot showing screenID
        if !disabling.contains(.frameSharedContent),
           let screenID = proposal.sharedContentSourceID,
           let focusRect = proposal.sharedContentFocusRegion,
           CompositeProject.isValidNormalizedRect(focusRect) {
            var framed: [CompositeAppliedDraft.FramedScene] = []
            var conflictedCount = 0
            for idx in updated.scenes.indices {
                let scene = updated.scenes[idx]
                guard isSceneEligibleForFocusFraming(scene, screenSourceID: screenID, in: updated) else {
                    continue
                }
                let baseScene = baseline.scenes.first(where: { $0.id == scene.id })
                let focusRegionChanged = scene.focusRegion != baseScene?.focusRegion
                let focusSourceChanged = scene.focusSourceID != baseScene?.focusSourceID
                if focusRegionChanged || focusSourceChanged || scene.focusRegion != nil {
                    conflictedCount += 1
                    continue
                }
                updated.scenes[idx].focusRegion = focusRect
                framed.append(CompositeAppliedDraft.FramedScene(
                    sceneID: scene.id,
                    appliedFocusRegion: focusRect
                ))
            }

            if !framed.isEmpty {
                appliedDraft.framedScenes = framed
                let detail = framed.count == 1
                    ? "Framed the shared content in 1 scene."
                    : "Framed the shared content across \(framed.count) scenes."
                applied.append(CompositeDraftChange(
                    kind: .frameSharedContent,
                    title: "Frame shared content",
                    detail: detail
                ))
            } else if conflictedCount > 0 {
                skipped.append(CompositeDraftChange(
                    kind: .frameSharedContent,
                    title: "Frame shared content",
                    detail: "Kept your scene framing.",
                    isApplied: false
                ))
            }
        }

        // 5. Hide ignored regions (when ignore regions exist)
        if !disabling.contains(.hideIgnoredRegions),
           proposal.hideIgnoredRegions,
           !updated.ignoreRegions.isEmpty {
            let change = CompositeDraftChange(
                kind: .hideIgnoredRegions,
                title: "Hide ignored regions",
                detail: "Hid \(updated.ignoreRegions.count) ignored \(updated.ignoreRegions.count == 1 ? "region" : "regions")."
            )
            if updated.hideIgnoredRegions != baseline.hideIgnoredRegions
                || updated.ignoreRegions != baseline.ignoreRegions {
                skipped.append(CompositeDraftChange(
                    kind: change.kind,
                    title: change.title,
                    detail: change.detail,
                    isApplied: false
                ))
            } else {
                updated.hideIgnoredRegions = true
                appliedDraft.hidIgnoredRegions = true
                applied.append(change)
            }
        }

        return CompositeDraftApplyResult(
            project: updated,
            appliedChanges: applied,
            skippedChanges: skipped,
            appliedDraft: appliedDraft
        )
    }

    // MARK: - Private Helpers

    fileprivate static func formattedSeconds(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        if clamped >= 60 {
            let mins = Int(clamped) / 60
            let rem = clamped - Double(mins * 60)
            return String(format: "%d min %.1f s", mins, rem)
        }
        return String(format: "%.1f s", clamped)
    }

    private static func resolvedBaseDirectory(for project: CompositeProject, explicit: URL?) -> URL? {
        if let explicit { return explicit.standardizedFileURL }
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return nil
    }

    private static func audibleVoiceSources(
        in project: CompositeProject,
        sourceEdits: [String: CompositeSourceEditOverrides]
    ) -> [CompositeSource] {
        project.sources.filter { source in
            guard !source.isStillImage, source.role != .music else { return false }
            guard source.hasAudio || source.role == .voice else { return false }
            if let duplicateOf = source.audioDuplicateOfSourceID,
               project.source(forID: duplicateOf) != nil {
                return false
            }
            let isMuted = project.audio.sourceMuted[source.id] ?? source.audioMuted
            guard !isMuted else { return false }
            let gain = project.audio.sourceLevels[source.id] ?? source.audioGain
            guard gain.isFinite, gain > 0 else { return false }
            let edits = sourceEdits[source.id]?.audioEdits ?? source.audioEdits
            guard edits?.silencesTrack != true else { return false }
            return true
        }
    }

    private static func hasTitleCardOrMusic(in project: CompositeProject) -> Bool {
        project.scenes.contains { $0.layoutID == "title-card" || $0.titleCard != nil }
            || project.sources.contains { $0.role == .music }
    }

    private static func isSceneEligibleForFocusFraming(
        _ scene: CompositeScene,
        screenSourceID: String,
        in project: CompositeProject
    ) -> Bool {
        guard scene.layoutID != "title-card", scene.titleCard == nil else { return false }
        guard scene.customLayout == nil,
              !project.customLayouts.contains(where: { $0.id == scene.layoutID }),
              let layout = CompositeLayout.builtIn(id: scene.layoutID),
              layout.slots.contains(where: { $0.role == .focus }) else {
            return false
        }
        let resolvedFocus = scene.focusSourceID ?? project.defaultFocusSourceID(at: scene.startSeconds)
        return resolvedFocus == screenSourceID
    }

    private static func hasEligibleSceneForFocusFraming(sourceID: String, in project: CompositeProject) -> Bool {
        project.scenes.contains { scene in
            scene.focusRegion == nil && isSceneEligibleForFocusFraming(scene, screenSourceID: sourceID, in: project)
        }
    }

    private static func estimatedNaturalDuration(of project: CompositeProject) -> Double? {
        var maxEnd: Double = 0
        for source in project.sources where !source.isStillImage {
            guard let dur = source.durationSeconds, dur.isFinite, dur > 0 else { continue }
            let start = source.trimStartSeconds ?? 0
            let end = min(dur, source.trimEndSeconds ?? dur)
            let span = max(0, end - start)
            let masterEnd = source.offsetSeconds + span
            if masterEnd.isFinite && masterEnd > maxEnd {
                maxEnd = masterEnd
            }
        }
        return maxEnd > 0 ? maxEnd : nil
    }

    private static func sourceDisplayLabel(_ source: CompositeSource) -> String {
        if let label = source.label?.trimmingCharacters(in: .whitespacesAndNewlines), !label.isEmpty {
            return label
        }
        switch source.role {
        case .voice: return "Voice"
        case .camera: return "Camera"
        case .screen: return "Screen"
        case .content: return "Content"
        case .background: return "Background"
        case .music: return "Music"
        }
    }

    private static func hasLeadingTrimConflict(
        baseline: CompositeProject,
        current: CompositeProject
    ) -> Bool {
        if baseline.sources.map(\.id) != current.sources.map(\.id) { return true }
        for (baseSrc, curSrc) in zip(baseline.sources, current.sources) {
            if abs(baseSrc.offsetSeconds - curSrc.offsetSeconds) > 1e-6 { return true }
            if baseSrc.trimStartSeconds != curSrc.trimStartSeconds { return true }
        }
        if hasTimelineStructureConflict(baseline: baseline, current: current) { return true }
        return false
    }

    private static func hasTrailingTrimConflict(
        baseline: CompositeProject,
        current: CompositeProject
    ) -> Bool {
        if baseline.sources.map(\.id) != current.sources.map(\.id) { return true }
        for (baseSrc, curSrc) in zip(baseline.sources, current.sources) {
            if abs(baseSrc.offsetSeconds - curSrc.offsetSeconds) > 1e-6 { return true }
            if baseSrc.trimEndSeconds != curSrc.trimEndSeconds { return true }
        }
        if hasTimelineStructureConflict(baseline: baseline, current: current) { return true }
        return false
    }

    private static func hasTimelineStructureConflict(
        baseline: CompositeProject,
        current: CompositeProject
    ) -> Bool {
        if baseline.scenes.count != current.scenes.count { return true }
        for (baseScene, curScene) in zip(baseline.scenes, current.scenes) {
            if baseScene.id != curScene.id { return true }
            if abs(baseScene.startSeconds - curScene.startSeconds) > 1e-6 { return true }
            if baseScene.durationSeconds != curScene.durationSeconds { return true }
            let baseCard = baseScene.layoutID == "title-card" || baseScene.titleCard != nil
            let curCard = curScene.layoutID == "title-card" || curScene.titleCard != nil
            if baseCard != curCard { return true }
        }
        if baseline.marks != current.marks { return true }
        if baseline.redoMarkers != current.redoMarkers { return true }
        return false
    }

    /// Leading trim is allowed only when nothing but silence occupies `[0, cutStartMaster)`.
    private static func canSafelyTrimLeading(_ cutStartMaster: Double, in project: CompositeProject) -> Bool {
        let eps = 1e-6
        guard cutStartMaster.isFinite, cutStartMaster >= 0.25 else { return false }
        guard !hasTitleCardOrMusic(in: project) else { return false }

        for scene in project.scenes {
            if scene.startSeconds > eps && scene.startSeconds <= cutStartMaster + eps {
                return false
            }
            if scene.startSeconds <= eps, let dur = scene.durationSeconds, dur <= cutStartMaster + 0.1 {
                return false
            }
        }
        if project.marks.contains(where: { $0.timeSeconds <= cutStartMaster + eps }) { return false }
        if project.redoMarkers.contains(where: { $0.timeSeconds <= cutStartMaster + eps }) { return false }

        let isSession = project.sourceSessionDirectory
            .map { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        let sessionStreamIDs: Set<String> = ["camera", "screen", "voice"]

        for source in project.sources {
            if source.isStillImage {
                if source.offsetSeconds > eps && source.offsetSeconds <= cutStartMaster + eps { return false }
                if source.durationSeconds != nil && source.offsetSeconds <= cutStartMaster + eps { return false }
                continue
            }
            if let region = source.region {
                if let rStart = region.startSeconds {
                    let mStart = CompositeProject.masterTime(for: source, atNativeSeconds: rStart)
                    if mStart > eps && mStart <= cutStartMaster + eps { return false }
                }
                if let rEnd = region.endSeconds {
                    let mEnd = CompositeProject.masterTime(for: source, atNativeSeconds: rEnd)
                    if mEnd <= cutStartMaster + 0.1 { return false }
                }
            }
            let allowsSmallSessionStartOffset = isSession && sessionStreamIDs.contains(source.id)
            if !allowsSmallSessionStartOffset,
               source.offsetSeconds > eps && source.offsetSeconds <= cutStartMaster + eps {
                return false
            }
            let baseStart = source.trimStartSeconds ?? 0
            let effectiveEnd: Double? = {
                if let trimEnd = source.trimEndSeconds, let dur = source.durationSeconds { return min(trimEnd, dur) }
                return source.trimEndSeconds ?? source.durationSeconds
            }()
            if let end = effectiveEnd {
                let masterEnd = source.offsetSeconds + max(0, end - baseStart)
                if masterEnd <= cutStartMaster + 0.1 { return false }
            }
        }
        return true
    }

    /// Trailing trim is allowed only when nothing but silence occupies `[effectiveEndMaster, end)`.
    private static func canSafelyTrimTrailing(_ effectiveEndMaster: Double, in project: CompositeProject) -> Bool {
        let eps = 1e-6
        guard effectiveEndMaster.isFinite, effectiveEndMaster >= 0.25 else { return false }
        guard !hasTitleCardOrMusic(in: project) else { return false }

        for scene in project.scenes {
            if scene.startSeconds >= effectiveEndMaster - eps { return false }
            if let dur = scene.durationSeconds, scene.startSeconds + dur > effectiveEndMaster + eps {
                return false
            }
        }
        if project.marks.contains(where: { $0.timeSeconds >= effectiveEndMaster - eps }) { return false }
        if project.redoMarkers.contains(where: { $0.timeSeconds >= effectiveEndMaster - eps }) { return false }

        let naturalEnd = estimatedNaturalDuration(of: project)
        for source in project.sources {
            if source.offsetSeconds >= effectiveEndMaster - 0.1 { return false }
            if source.isStillImage {
                if let dur = source.durationSeconds, source.offsetSeconds + dur > effectiveEndMaster + eps {
                    return false
                }
                continue
            }
            if let region = source.region {
                if let rStart = region.startSeconds {
                    let mStart = CompositeProject.masterTime(for: source, atNativeSeconds: rStart)
                    if mStart >= effectiveEndMaster - eps { return false }
                }
                if let rEnd = region.endSeconds {
                    let mEnd = CompositeProject.masterTime(for: source, atNativeSeconds: rEnd)
                    if mEnd > effectiveEndMaster + eps,
                       naturalEnd.map({ mEnd < $0 - 0.1 }) ?? false {
                        return false
                    }
                }
            }
        }
        return true
    }

    /// Trims `[0, cutStartMaster)` from the start of the master timeline, shifting everything after by `-cutStartMaster`.
    private static func applyLeadingSilenceTrim(
        _ cutStartMaster: Double,
        to project: inout CompositeProject
    ) -> CompositeAppliedDraft.LeadingTrim? {
        let eps = 1e-6
        var deltas: [CompositeAppliedDraft.LeadingTrim.SourceDelta] = []
        var trimmedAny = false

        for idx in project.sources.indices {
            let src = project.sources[idx]
            if src.isStillImage {
                if src.offsetSeconds > cutStartMaster + eps {
                    let newOffset = src.offsetSeconds - cutStartMaster
                    project.sources[idx].offsetSeconds = newOffset
                    deltas.append(.init(
                        sourceID: src.id,
                        appliedTrimStart: src.trimStartSeconds,
                        appliedOffset: newOffset,
                        previousTrimStart: src.trimStartSeconds,
                        previousOffset: src.offsetSeconds
                    ))
                }
                continue
            }

            let existingOffset = src.offsetSeconds
            if cutStartMaster > existingOffset + eps {
                let desiredStart = (src.trimStartSeconds ?? 0) + (cutStartMaster - existingOffset)
                project.sources[idx].trimStartSeconds = desiredStart
                project.sources[idx].offsetSeconds = 0
                deltas.append(.init(
                    sourceID: src.id,
                    appliedTrimStart: desiredStart,
                    appliedOffset: 0,
                    previousTrimStart: src.trimStartSeconds,
                    previousOffset: existingOffset
                ))
                trimmedAny = true
            } else {
                let newOffset = existingOffset - cutStartMaster
                project.sources[idx].offsetSeconds = newOffset
                deltas.append(.init(
                    sourceID: src.id,
                    appliedTrimStart: src.trimStartSeconds,
                    appliedOffset: newOffset,
                    previousTrimStart: src.trimStartSeconds,
                    previousOffset: existingOffset
                ))
            }
        }
        guard trimmedAny else { return nil }

        var initialDurationDelta: CompositeAppliedDraft.LeadingTrim.InitialSceneDuration?
        for idx in project.scenes.indices {
            if project.scenes[idx].startSeconds > eps {
                project.scenes[idx].startSeconds -= cutStartMaster
            } else if let oldDur = project.scenes[idx].durationSeconds {
                let newDur = oldDur - cutStartMaster
                project.scenes[idx].durationSeconds = newDur
                initialDurationDelta = .init(
                    sceneID: project.scenes[idx].id,
                    appliedDuration: newDur,
                    previousDuration: oldDur
                )
            }
        }
        for idx in project.marks.indices {
            project.marks[idx].timeSeconds -= cutStartMaster
        }
        for idx in project.redoMarkers.indices {
            project.redoMarkers[idx].timeSeconds -= cutStartMaster
        }

        return CompositeAppliedDraft.LeadingTrim(
            cutMasterSeconds: cutStartMaster,
            sources: deltas,
            initialSceneDuration: initialDurationDelta
        )
    }

    private static func applyTrailingSilenceTrim(
        effectiveEndMaster: Double,
        originalCutMaster: Double,
        removedSeconds: Double?,
        to project: inout CompositeProject
    ) -> CompositeAppliedDraft.TrailingTrim? {
        var deltas: [CompositeAppliedDraft.TrailingTrim.SourceDelta] = []
        for idx in project.sources.indices where !project.sources[idx].isStillImage {
            let src = project.sources[idx]
            let desiredEnd = CompositeProject.nativeTime(for: src, atMasterSeconds: effectiveEndMaster)
            let effectiveStart = src.trimStartSeconds ?? 0
            guard desiredEnd > effectiveStart + 0.1 else { continue }
            if let dur = src.durationSeconds {
                let clamped = min(dur, desiredEnd)
                if clamped < dur - 1e-3 && clamped > effectiveStart + 0.1 {
                    let prevEnd = src.trimEndSeconds
                    project.sources[idx].trimEndSeconds = clamped
                    deltas.append(.init(sourceID: src.id, appliedTrimEnd: clamped, previousTrimEnd: prevEnd))
                }
            } else {
                let prevEnd = src.trimEndSeconds
                project.sources[idx].trimEndSeconds = desiredEnd
                deltas.append(.init(sourceID: src.id, appliedTrimEnd: desiredEnd, previousTrimEnd: prevEnd))
            }
        }
        guard !deltas.isEmpty else { return nil }
        return CompositeAppliedDraft.TrailingTrim(
            cutMasterSeconds: originalCutMaster,
            removedSeconds: removedSeconds,
            sources: deltas
        )
    }
}
