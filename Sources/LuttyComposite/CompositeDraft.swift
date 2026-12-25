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
        case layout = "layout"
        case openingTitleCard = "opening-title-card"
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

/// Outcome of conflict-safe draft application against a live project.
public struct CompositeDraftApplyResult: Equatable, Sendable {
    public let project: CompositeProject
    public let appliedChanges: [CompositeDraftChange]
    public let skippedChanges: [CompositeDraftChange]

    public init(
        project: CompositeProject,
        appliedChanges: [CompositeDraftChange],
        skippedChanges: [CompositeDraftChange]
    ) {
        self.project = project
        self.appliedChanges = appliedChanges
        self.skippedChanges = skippedChanges
    }

    public var didChange: Bool { !appliedChanges.isEmpty }
}

/// Deterministic, non-destructive draft improvements for recorded takes and Composite projects.
///
/// Reuses Tidy's speech cleanup (`AudioEdits`), `CompositeAnalysis.findSilenceBounds` (leading and trailing
/// silence only — spoken words and middle pauses are never removed), and `CompositeAnalysis.detectRegions`
/// for framing shared screen content via `CompositeScene.focusRegion`. Recorded layouts, cues, and marks
/// are preserved, and original files on disk are never modified.
public enum CompositeDraft {
    /// Speech cleanup settings matching `CompositeRegions.applyCleanupPreset(.tidy)`.
    public static var defaultSpeechCleanup: AudioEdits {
        var edits = AudioEdits()
        edits.voiceMode = .isolate
        edits.noiseReduction = 0.5
        edits.normalizeLoudness = true
        return edits
    }

    /// Analyses `project` off the main actor to propose reversible draft improvements.
    /// Respects cooperative cancellation via `Task.checkCancellation()`.
    public static func analyze(
        for project: CompositeProject,
        baseDirectory: URL? = nil,
        screenSampleCount: Int = 4
    ) async throws -> CompositeDraftProposal {
        try Task.checkCancellation()
        let effectiveBase = resolvedBaseDirectory(for: project, explicit: baseDirectory)
        var proposal = CompositeDraftProposal()

        // 1. Speech cleanup on the primary voice carrier (if not already edited).
        let primaryVoiceID = resolvePrimaryVoiceSourceID(in: project)
        if let primaryVoiceID,
           let voiceSource = project.source(forID: primaryVoiceID),
           !voiceSource.isStillImage {
            if voiceSource.audioEdits == nil || voiceSource.audioEdits?.isNeutral == true {
                proposal.speechCleanupSourceID = primaryVoiceID
                proposal.speechCleanupEdits = defaultSpeechCleanup
            }

            // 2. Leading and trailing silence trim only (never removes middle words or pauses).
            let alreadyTrimmed = project.sources.contains { $0.trimStartSeconds != nil || $0.trimEndSeconds != nil }
            if !alreadyTrimmed {
                let voiceURL = voiceSource.resolvedURL(relativeTo: effectiveBase)
                if FileManager.default.fileExists(atPath: voiceURL.path) {
                    let bounds = try await CompositeAnalysis.findSilenceBounds(at: voiceURL)
                    try Task.checkCancellation()

                    let voiceOffset = voiceSource.offsetSeconds.isFinite ? voiceSource.offsetSeconds : 0
                    let leadingMaster: Double? = bounds.start.flatMap { nativeStart in
                        let master = max(0, voiceOffset + nativeStart)
                        return master >= 0.25 ? master : nil
                    }
                    let trailingMaster: Double? = bounds.end.flatMap { nativeEnd in
                        let master = voiceOffset + nativeEnd
                        let minEnd = (leadingMaster ?? 0) + 0.25
                        guard master > minEnd else { return nil }
                        if let naturalEnd = estimatedNaturalDuration(of: project),
                           naturalEnd - master < 0.25 {
                            return nil
                        }
                        return master
                    }
                    proposal.leadingSilenceMasterSeconds = leadingMaster
                    proposal.trailingSilenceMasterSeconds = trailingMaster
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
                    updated.sources[curIdx].audioEdits = cleanupEdits
                    if updated.audio.primaryVoiceSourceID == nil {
                        updated.audio.primaryVoiceSourceID = sourceID
                    }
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

        // Capture original offsets and pre-trim state so trailing trim conflict checks see user edits, not our own leading trim.
        let preTrimCurrent = updated
        let baselineOffsetsByID = Dictionary(
            baseline.sources.map { ($0.id, $0.offsetSeconds) },
            uniquingKeysWith: { first, _ in first }
        )

        // 2. Leading silence trim (only leading silence; keeps all streams, scenes, marks and retakes in sync)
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
            } else if applyLeadingSilenceTrim(cutStartMaster, to: &updated) {
                appliedLeadingMaster = cutStartMaster
                applied.append(change)
            }
        }

        // 3. Trailing silence trim (only trailing silence)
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
            if hasTrailingTrimConflict(baseline: baseline, current: preTrimCurrent) {
                skipped.append(CompositeDraftChange(
                    kind: change.kind,
                    title: change.title,
                    detail: change.detail,
                    isApplied: false
                ))
            } else if applyTrailingSilenceTrim(cutEndMaster, baselineOffsetsByID: baselineOffsetsByID, to: &updated) {
                applied.append(change)
            }
        }

        // 4. Frame shared content (`CompositeScene.focusRegion`)
        if !disabling.contains(.frameSharedContent),
           let screenID = proposal.sharedContentSourceID,
           let focusRect = proposal.sharedContentFocusRegion,
           CompositeProject.isValidNormalizedRect(focusRect) {
            var framedCount = 0
            var conflictedCount = 0
            for idx in updated.scenes.indices {
                let scene = updated.scenes[idx]
                guard scene.layoutID != "title-card", scene.titleCard == nil else { continue }
                let resolvedFocus = scene.focusSourceID ?? updated.defaultFocusSourceID(at: scene.startSeconds)
                guard resolvedFocus == screenID else { continue }

                let baseScene = baseline.scenes.first(where: { $0.id == scene.id })
                let focusRegionChanged = scene.focusRegion != baseScene?.focusRegion
                let focusSourceChanged = scene.focusSourceID != baseScene?.focusSourceID
                if focusRegionChanged || focusSourceChanged || scene.focusRegion != nil {
                    conflictedCount += 1
                    continue
                }
                updated.scenes[idx].focusRegion = focusRect
                framedCount += 1
            }

            if framedCount > 0 {
                let detail = framedCount == 1
                    ? "Framed the shared content in 1 scene."
                    : "Framed the shared content across \(framedCount) scenes."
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
                applied.append(change)
            }
        }

        return CompositeDraftApplyResult(
            project: updated,
            appliedChanges: applied,
            skippedChanges: skipped
        )
    }

    /// Summarises the active differences between `baseline` (original) and `current` (draft)
    /// into a short, plain list where each item can be turned off independently.
    public static func summarizeChanges(
        from baseline: CompositeProject,
        to current: CompositeProject
    ) -> [CompositeDraftChange] {
        var changes: [CompositeDraftChange] = []

        // 1. Speech cleanup
        let baseSourcesByID = Dictionary(baseline.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if let cleanedSource = current.sources.first(where: { src in
            guard let edits = src.audioEdits, !edits.isNeutral else { return false }
            return baseSourcesByID[src.id]?.audioEdits != edits
        }) {
            let label = sourceDisplayLabel(cleanedSource)
            changes.append(CompositeDraftChange(
                kind: .speechCleanup,
                title: "Clean speech",
                detail: "Isolate voice, reduce background noise and normalise loudness on \(label)."
            ))
        }

        // 2. Leading silence trim
        if let leadDelta = leadingTrimDeltaSeconds(from: baseline, to: current), leadDelta >= 0.05 {
            changes.append(CompositeDraftChange(
                kind: .trimLeadingSilence,
                title: "Trim leading silence",
                detail: "Trimmed \(formattedSeconds(leadDelta)) of silence at the start."
            ))
        }

        // 3. Trailing silence trim
        if let trailRemoved = trailingTrimRemovedSeconds(from: baseline, to: current) {
            let detail = trailRemoved >= 0.05
                ? "Trimmed \(formattedSeconds(trailRemoved)) of silence at the end."
                : "Trimmed trailing silence."
            changes.append(CompositeDraftChange(
                kind: .trimTrailingSilence,
                title: "Trim trailing silence",
                detail: detail
            ))
        }

        // 4. Shared content framing
        let baseScenesByID = Dictionary(baseline.scenes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newlyFramedScenes = current.scenes.filter { scene in
            scene.focusRegion != nil && baseScenesByID[scene.id]?.focusRegion != scene.focusRegion
        }
        if !newlyFramedScenes.isEmpty {
            let detail = newlyFramedScenes.count == 1
                ? "Framed the shared content in 1 scene."
                : "Framed the shared content across \(newlyFramedScenes.count) scenes."
            changes.append(CompositeDraftChange(
                kind: .frameSharedContent,
                title: "Frame shared content",
                detail: detail
            ))
        }

        // 5. Hide ignored regions
        if current.hideIgnoredRegions && !baseline.hideIgnoredRegions && !current.ignoreRegions.isEmpty {
            let count = current.ignoreRegions.count
            changes.append(CompositeDraftChange(
                kind: .hideIgnoredRegions,
                title: "Hide ignored regions",
                detail: "Hid \(count) ignored \(count == 1 ? "region" : "regions")."
            ))
        }

        // 6. Opening title card (e.g. from Presenter preset on an imported meeting recording)
        let baselineStartsWithCard = baseline.scenes.first.map {
            $0.startSeconds <= 1e-6 && ($0.layoutID == "title-card" || $0.titleCard != nil)
        } ?? false
        let currentStartsWithCard = current.scenes.first.map {
            $0.startSeconds <= 1e-6 && ($0.layoutID == "title-card" || $0.titleCard != nil)
        } ?? false
        if currentStartsWithCard && !baselineStartsWithCard {
            changes.append(CompositeDraftChange(
                kind: .openingTitleCard,
                title: "Opening title card",
                detail: "Added a title card at the start."
            ))
        }

        // 7. Layout changes (e.g. from Clean-up Presets on an imported meeting recording)
        let changedLayoutScenes = current.scenes.filter { scene in
            guard scene.layoutID != "title-card", scene.titleCard == nil else { return false }
            guard let baseScene = baseScenesByID[scene.id] else { return false }
            return scene.layoutID != baseScene.layoutID || scene.customLayout != baseScene.customLayout
        }
        if !changedLayoutScenes.isEmpty {
            let layoutNames = Set(changedLayoutScenes.map { scene in
                current.layout(forID: scene.layoutID)?.name ?? scene.layoutID
            }).sorted()
            let detail = layoutNames.count == 1
                ? "Switched layout to \(layoutNames[0])."
                : "Updated scene layouts (\(layoutNames.joined(separator: ", ")))."
            changes.append(CompositeDraftChange(
                kind: .layout,
                title: "Scene layout",
                detail: detail
            ))
        }

        return changes
    }

    /// Reverts a single change kind in `current` back to `baseline`, leaving every other change untouched.
    public static func reverting(
        _ kind: CompositeDraftChange.Kind,
        in current: CompositeProject,
        baseline: CompositeProject
    ) -> CompositeProject {
        var updated = current
        let baseSourcesByID = Dictionary(baseline.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let baseScenesByID = Dictionary(baseline.scenes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        switch kind {
        case .speechCleanup:
            for idx in updated.sources.indices {
                let id = updated.sources[idx].id
                if let baseSource = baseSourcesByID[id] {
                    updated.sources[idx].audioEdits = baseSource.audioEdits
                } else {
                    updated.sources[idx].audioEdits = nil
                }
            }

        case .trimLeadingSilence:
            let leadDelta = leadingTrimDeltaSeconds(from: baseline, to: current) ?? 0
            let hasOpeningCardDelta: Double = {
                let baseStartsCard = baseline.scenes.first.map {
                    $0.startSeconds <= 1e-6 && ($0.layoutID == "title-card" || $0.titleCard != nil)
                } ?? false
                let curStartsCard = current.scenes.first.map {
                    $0.startSeconds <= 1e-6 && ($0.layoutID == "title-card" || $0.titleCard != nil)
                } ?? false
                if curStartsCard && !baseStartsCard {
                    return current.scenes.first?.durationSeconds ?? 3.0
                }
                return 0
            }()
            for idx in updated.sources.indices {
                let id = updated.sources[idx].id
                if let baseSource = baseSourcesByID[id] {
                    updated.sources[idx].trimStartSeconds = baseSource.trimStartSeconds
                    updated.sources[idx].offsetSeconds = baseSource.offsetSeconds + hasOpeningCardDelta
                } else {
                    updated.sources[idx].trimStartSeconds = nil
                }
            }
            if leadDelta > 1e-6 {
                for idx in updated.scenes.indices {
                    let isCard = updated.scenes[idx].layoutID == "title-card" || updated.scenes[idx].titleCard != nil
                    guard !isCard else { continue }
                    if let baseScene = baseScenesByID[updated.scenes[idx].id] {
                        updated.scenes[idx].startSeconds = baseScene.startSeconds + hasOpeningCardDelta
                        updated.scenes[idx].durationSeconds = baseScene.durationSeconds
                    } else {
                        updated.scenes[idx].startSeconds += leadDelta
                    }
                }
                let presentSceneIDs = Set(updated.scenes.map(\.id))
                var restoredLeading: [CompositeScene] = []
                for baseScene in baseline.scenes where !presentSceneIDs.contains(baseScene.id) {
                    let isCard = baseScene.layoutID == "title-card" || baseScene.titleCard != nil
                    if !isCard && baseScene.startSeconds < leadDelta + 1e-6 {
                        var copy = baseScene
                        copy.startSeconds += hasOpeningCardDelta
                        restoredLeading.append(copy)
                    }
                }
                if !restoredLeading.isEmpty {
                    updated.scenes.append(contentsOf: restoredLeading)
                    updated.scenes.sort { $0.startSeconds < $1.startSeconds }
                }
                for idx in updated.marks.indices {
                    if let baseMark = baseline.marks.first(where: { $0.id == updated.marks[idx].id }) {
                        updated.marks[idx].timeSeconds = baseMark.timeSeconds + hasOpeningCardDelta
                    } else {
                        updated.marks[idx].timeSeconds += leadDelta
                    }
                }
                for idx in updated.redoMarkers.indices {
                    if let baseRedo = baseline.redoMarkers.first(where: { $0.id == updated.redoMarkers[idx].id }) {
                        updated.redoMarkers[idx].timeSeconds = baseRedo.timeSeconds + hasOpeningCardDelta
                    } else {
                        updated.redoMarkers[idx].timeSeconds += leadDelta
                    }
                }
            }

        case .trimTrailingSilence:
            for idx in updated.sources.indices {
                let id = updated.sources[idx].id
                updated.sources[idx].trimEndSeconds = baseSourcesByID[id]?.trimEndSeconds
            }

        case .frameSharedContent:
            for idx in updated.scenes.indices {
                let id = updated.scenes[idx].id
                if let baseScene = baseScenesByID[id] {
                    updated.scenes[idx].focusRegion = baseScene.focusRegion
                } else {
                    updated.scenes[idx].focusRegion = nil
                }
            }

        case .hideIgnoredRegions:
            updated.hideIgnoredRegions = baseline.hideIgnoredRegions

        case .layout:
            for idx in updated.scenes.indices {
                guard let baseScene = baseScenesByID[updated.scenes[idx].id] else { continue }
                updated.scenes[idx].layoutID = baseScene.layoutID
                updated.scenes[idx].customLayout = baseScene.customLayout
                updated.scenes[idx].focusSourceID = baseScene.focusSourceID
                updated.scenes[idx].secondarySourceID = baseScene.secondarySourceID
                updated.scenes[idx].cameraSourceID = baseScene.cameraSourceID
            }

        case .openingTitleCard:
            if let first = updated.scenes.first,
               first.startSeconds <= 1e-6,
               (first.layoutID == "title-card" || first.titleCard != nil),
               updated.scenes.count > 1 {
                let shift = first.durationSeconds ?? 3.0
                updated.scenes.removeFirst()
                for idx in updated.scenes.indices {
                    updated.scenes[idx].startSeconds = max(0, updated.scenes[idx].startSeconds - shift)
                }
                for idx in updated.sources.indices {
                    updated.sources[idx].offsetSeconds = max(0, updated.sources[idx].offsetSeconds - shift)
                }
                for idx in updated.marks.indices {
                    updated.marks[idx].timeSeconds = max(0, updated.marks[idx].timeSeconds - shift)
                }
                for idx in updated.redoMarkers.indices {
                    updated.redoMarkers[idx].timeSeconds = max(0, updated.redoMarkers[idx].timeSeconds - shift)
                }
            }
        }

        return updated
    }

    /// Master-time offset between `baseline` and `current` introduced by leading silence trimming
    /// (positive when `current` starts later in source time than `baseline`).
    public static func leadingTrimDeltaSeconds(
        from baseline: CompositeProject,
        to current: CompositeProject
    ) -> Double? {
        let baseByID = Dictionary(baseline.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let candidates: [CompositeSource] = {
            if let primaryID = resolvePrimaryVoiceSourceID(in: baseline),
               let cur = current.source(forID: primaryID), !cur.isStillImage {
                return [cur]
            }
            return current.sources.filter { !$0.isStillImage }
        }()

        var maxDelta: Double = 0
        for cur in candidates {
            guard let base = baseByID[cur.id] else { continue }
            let baseTrim = base.trimStartSeconds ?? 0
            let curTrim = cur.trimStartSeconds ?? 0
            let trimDiff = curTrim - baseTrim
            let offsetShift = base.offsetSeconds - cur.offsetSeconds
            // When leading silence is cut by `delta`:
            // - Sources starting before `delta` have `curTrim = baseTrim + (delta - base.offset)` and `cur.offset = 0`,
            //   so `trimDiff + offsetShift == delta`.
            // - Wait: for single-recording sources with `base.offset == 0` and `cur.offset == 0`, `trimDiff == delta`.
            //   If an opening title card shifted `cur.offset` forward, `offsetShift` is negative; ignore title-card shift.
            if trimDiff > 1e-6 {
                let effectiveDelta = offsetShift > 0 ? (trimDiff + offsetShift) : trimDiff
                if effectiveDelta > maxDelta {
                    maxDelta = effectiveDelta
                }
            }
        }
        return maxDelta > 1e-6 ? maxDelta : nil
    }

    // MARK: - Private Helpers

    private static func resolvedBaseDirectory(for project: CompositeProject, explicit: URL?) -> URL? {
        if let explicit { return explicit.standardizedFileURL }
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return nil
    }

    private static func resolvePrimaryVoiceSourceID(in project: CompositeProject) -> String? {
        if let resolved = CompositePlanner.resolvePrimaryVoiceID(in: project) {
            return resolved
        }
        return project.sources.first(where: {
            ($0.hasAudio || $0.role == .voice) && $0.audioDuplicateOfSourceID == nil && !$0.isStillImage
        })?.id
    }

    private static func hasEligibleSceneForFocusFraming(sourceID: String, in project: CompositeProject) -> Bool {
        project.scenes.contains { scene in
            guard scene.layoutID != "title-card", scene.titleCard == nil, scene.focusRegion == nil else {
                return false
            }
            let focus = scene.focusSourceID ?? project.defaultFocusSourceID(at: scene.startSeconds)
            return focus == sourceID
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

    private static func formattedSeconds(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        if clamped >= 60 {
            let mins = Int(clamped) / 60
            let rem = clamped - Double(mins * 60)
            return String(format: "%d min %.1f s", mins, rem)
        }
        return String(format: "%.1f s", clamped)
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

    private static func hasTrailingTrimConflict(
        baseline: CompositeProject,
        current: CompositeProject
    ) -> Bool {
        if baseline.sources.map(\.id) != current.sources.map(\.id) { return true }
        for (baseSrc, curSrc) in zip(baseline.sources, current.sources) {
            if abs(baseSrc.offsetSeconds - curSrc.offsetSeconds) > 1e-6 { return true }
            if baseSrc.trimEndSeconds != curSrc.trimEndSeconds { return true }
        }
        return false
    }

    /// Trims `[0, cutStartMaster)` from the start of the master timeline while keeping every stream,
    /// scene, mark, and redo marker in exact sync.
    private static func applyLeadingSilenceTrim(
        _ cutStartMaster: Double,
        to project: inout CompositeProject
    ) -> Bool {
        var trimmedAny = false
        for idx in project.sources.indices {
            if project.sources[idx].isStillImage {
                if project.sources[idx].offsetSeconds > 0 {
                    project.sources[idx].offsetSeconds = max(0, project.sources[idx].offsetSeconds - cutStartMaster)
                }
                continue
            }
            let existingOffset = project.sources[idx].offsetSeconds
            if cutStartMaster > existingOffset + 1e-6 {
                let desiredStart = (project.sources[idx].trimStartSeconds ?? 0) + (cutStartMaster - existingOffset)
                if let dur = project.sources[idx].durationSeconds, desiredStart >= dur - 0.1 {
                    continue
                }
                if let end = project.sources[idx].trimEndSeconds, desiredStart >= end - 0.1 {
                    continue
                }
                project.sources[idx].trimStartSeconds = desiredStart
                project.sources[idx].offsetSeconds = 0
                trimmedAny = true
            } else {
                project.sources[idx].offsetSeconds = existingOffset - cutStartMaster
            }
        }
        guard trimmedAny else { return false }

        let eps = 1e-6
        for idx in project.scenes.indices {
            let isCard = project.scenes[idx].layoutID == "title-card" || project.scenes[idx].titleCard != nil
            guard !isCard else { continue }
            if project.scenes[idx].startSeconds > eps {
                project.scenes[idx].startSeconds = max(0, project.scenes[idx].startSeconds - cutStartMaster)
            } else if let oldDur = project.scenes[idx].durationSeconds {
                project.scenes[idx].durationSeconds = oldDur - cutStartMaster
            }
        }

        // Drop any non-title-card leading scene collapsed to <= 0 duration by the trim.
        let nonCardIndices = project.scenes.indices.filter { idx in
            project.scenes[idx].layoutID != "title-card" && project.scenes[idx].titleCard == nil
        }
        if nonCardIndices.count > 1 {
            var dropIndices: Set<Int> = []
            for pos in 0..<(nonCardIndices.count - 1) {
                let idx = nonCardIndices[pos]
                let nextIdx = nonCardIndices[pos + 1]
                let scene = project.scenes[idx]
                let nextStart = project.scenes[nextIdx].startSeconds
                let collapsedByNext = nextStart <= scene.startSeconds + eps
                let collapsedByDuration = scene.durationSeconds.map { $0 <= eps } ?? false
                if collapsedByNext || collapsedByDuration {
                    dropIndices.insert(idx)
                }
            }
            if !dropIndices.isEmpty {
                project.scenes = project.scenes.enumerated()
                    .filter { !dropIndices.contains($0.offset) }
                    .map(\.element)
            }
        }
        for idx in project.scenes.indices {
            if let dur = project.scenes[idx].durationSeconds, dur <= eps {
                project.scenes[idx].durationSeconds = nil
            }
        }

        for idx in project.marks.indices {
            project.marks[idx].timeSeconds = max(0, project.marks[idx].timeSeconds - cutStartMaster)
        }
        for idx in project.redoMarkers.indices {
            project.redoMarkers[idx].timeSeconds = max(0, project.redoMarkers[idx].timeSeconds - cutStartMaster)
        }

        return true
    }

    private static func applyTrailingSilenceTrim(
        _ cutEndMaster: Double,
        baselineOffsetsByID: [String: Double],
        to project: inout CompositeProject
    ) -> Bool {
        var trimmedAny = false
        for idx in project.sources.indices where !project.sources[idx].isStillImage {
            let origOffset = baselineOffsetsByID[project.sources[idx].id] ?? project.sources[idx].offsetSeconds
            let desiredEnd = cutEndMaster - origOffset
            let effectiveStart = project.sources[idx].trimStartSeconds ?? 0
            guard desiredEnd > effectiveStart + 0.1 else { continue }
            if let dur = project.sources[idx].durationSeconds {
                let clamped = min(dur, desiredEnd)
                if clamped < dur - 1e-3 && clamped > effectiveStart + 0.1 {
                    project.sources[idx].trimEndSeconds = clamped
                    trimmedAny = true
                }
            } else {
                project.sources[idx].trimEndSeconds = desiredEnd
                trimmedAny = true
            }
        }
        return trimmedAny
    }

    private static func trailingTrimRemovedSeconds(
        from baseline: CompositeProject,
        to current: CompositeProject
    ) -> Double? {
        let baseByID = Dictionary(baseline.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var anyTrimmed = false
        var maxRemoved: Double = 0
        for cur in current.sources where !cur.isStillImage {
            guard let curEnd = cur.trimEndSeconds else { continue }
            let baseEnd = baseByID[cur.id]?.trimEndSeconds
            guard baseEnd != curEnd else { continue }
            anyTrimmed = true
            let refEnd = baseEnd ?? cur.durationSeconds ?? baseByID[cur.id]?.durationSeconds
            if let refEnd, refEnd > curEnd {
                maxRemoved = max(maxRemoved, refEnd - curEnd)
            }
        }
        return anyTrimmed ? maxRemoved : nil
    }
}
