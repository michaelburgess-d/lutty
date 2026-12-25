import CoreGraphics
import Foundation
import LuttyAudio
import LuttyCore
import LuttyFoundation

/// One improvement the draft made to a Composite project, described in plain words.
public struct CompositeDraftChange: Codable, Equatable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Hashable, Sendable {
        case speechCleanup = "speech-cleanup"
        case trimLeadingSilence = "trim-leading-silence"
        case trimTrailingSilence = "trim-trailing-silence"
        case frameSharedContent = "frame-shared-content"
        case hideIgnoredRegions = "hide-ignored-regions"
    }

    public let kind: Kind
    public let title: String
    public let detail: String

    public init(kind: Kind, title: String, detail: String) {
        self.kind = kind
        self.title = title
        self.detail = detail
    }

    public var id: String { kind.rawValue }
}

/// What the improved draft wrote into a project, and nothing else.
///
/// It is saved with the project, so turning a change off takes back only what the draft wrote. A value the person
/// has changed since is theirs and stays.
public struct AppliedDraft: Codable, Equatable, Hashable, Sendable {
    /// The voice whose sound was cleaned.
    public var cleanedVoiceID: String?
    /// Seconds cut from the start of the timeline, and the trim that gave each recording.
    public var startSeconds: Double?
    public var startTrims: [String: Double] = [:]
    /// Seconds cut from the end of the timeline, and the trim that gave each recording.
    public var endSeconds: Double?
    public var endTrims: [String: Double] = [:]
    /// The part of the shared screen that scenes were framed on.
    public var framedSourceID: String?
    public var focusRegion: CompositeRect?
    public var hidIgnoredRegions = false

    public init() {}
}

/// What was measured in a recording, and which of the draft's changes to make from it.
public struct CompositeDraftProposal: Codable, Equatable, Sendable {
    /// The recording that was measured. Trims and framing belong to that recording alone.
    public struct Recording: Codable, Equatable, Sendable {
        public var sourceID: String
        public var path: String
        public var durationSeconds: Double?

        public init(_ source: CompositeSource) {
            sourceID = source.id
            path = source.path
            durationSeconds = source.durationSeconds
        }
    }

    public struct Voice: Codable, Equatable, Sendable {
        public var recording: Recording
        /// From the first sound to the last in the recording's own seconds, or `nil` when it is silent throughout.
        public var sound: ClosedRange<Double>?

        public init(recording: Recording, sound: ClosedRange<Double>?) {
            self.recording = recording
            self.sound = sound
        }
    }

    public struct Framing: Codable, Equatable, Sendable {
        public var recording: Recording
        public var region: CompositeRect

        public init(recording: Recording, region: CompositeRect) {
            self.recording = recording
            self.region = region
        }
    }

    /// The changes to make.
    public var kinds: [CompositeDraftChange.Kind]
    /// Every voice in the project. Empty when one of them couldn't be measured, and then nothing is trimmed.
    public var voices: [Voice]
    public var framing: Framing?

    public init(
        kinds: [CompositeDraftChange.Kind] = CompositeDraftChange.Kind.allCases,
        voices: [Voice] = [],
        framing: Framing? = nil
    ) {
        self.kinds = kinds
        self.voices = voices
        self.framing = framing
    }

    /// Only what was made of this between two projects, for Automation, or `nil` when nothing was.
    public func made(from before: CompositeProject, to after: CompositeProject) -> CompositeDraftProposal? {
        let earlier = CompositeDraft.changes(in: before).map(\.kind)
        let made = CompositeDraft.changes(in: after).map(\.kind).filter { !earlier.contains($0) }
        guard !made.isEmpty else { return nil }
        let trims = made.contains(.trimLeadingSilence) || made.contains(.trimTrailingSilence)
        return CompositeDraftProposal(
            kinds: made,
            voices: trims ? voices : [],
            framing: made.contains(.frameSharedContent) ? framing : nil
        )
    }
}

/// Improves the draft of a recording: cleans the voice, trims silence from the ends, and frames the shared screen.
///
/// Only the project changes. Files on disk, layouts, cues, marks and pauses between words stay as recorded.
public enum CompositeDraft {
    /// The same speech cleanup as the Tidy preset.
    public static var defaultSpeechCleanup: AudioEdits {
        var edits = AudioEdits()
        edits.voiceMode = .isolate
        edits.noiseReduction = 0.5
        edits.normalizeLoudness = true
        return edits
    }

    /// The shortest silence worth trimming, and the room left around anything placed in it.
    private static let shortestTrim = 0.25
    private static let epsilon = 1e-6

    // MARK: - Measuring

    /// Measures every voice and looks for the shared content in the screen recording.
    public static func analyze(
        for project: CompositeProject,
        baseDirectory: URL? = nil,
        screenSampleCount: Int = 4
    ) async throws -> CompositeDraftProposal {
        let base = baseDirectory ?? project.sourceSessionDirectory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        var proposal = CompositeDraftProposal()

        for voice in voices(in: project) {
            do {
                let sound = try await CompositeAnalysis.findSound(at: voice.resolvedURL(relativeTo: base))
                proposal.voices.append(.init(recording: .init(voice), sound: sound))
            } catch {
                try Task.checkCancellation()
                // What can't be heard might hold speech, so nothing is trimmed.
                proposal.voices = []
                break
            }
        }

        if let screen = project.sources.first(where: { $0.role == .screen && $0.region == nil && !$0.isStillImage }),
           project.scenes.contains(where: { canFrame($0, on: screen.id, in: project) }) {
            let url = screen.resolvedURL(relativeTo: base)
            if FileManager.default.fileExists(atPath: url.path) {
                let detection = try await CompositeAnalysis.detectRegions(
                    at: url, sampleCount: max(1, min(screenSampleCount, 12))
                )
                if let region = proposedSharedContentRect(from: detection, outputSize: project.output.canvasSize) {
                    proposal.framing = .init(recording: .init(screen), region: region)
                }
            }
        }
        try Task.checkCancellation()
        return proposal
    }

    /// The shared content inside a screen recording, when it is clearly smaller than the whole picture and showing
    /// it alone enlarges it no more than 1.5×.
    public static func proposedSharedContentRect(
        from detection: CompositeRegionDetectionResult,
        outputSize: CGSize
    ) -> CompositeRect? {
        let candidates = detection.stretches
            .flatMap(\.regions)
            .filter { $0.role == .screen && $0.confidence >= 0.6 }
        guard let rect = candidates.map(\.rect).max(by: { $0.width * $0.height < $1.width * $1.height }),
              CompositeProject.isValidNormalizedRect(rect),
              (0.30...0.88).contains(rect.width * rect.height),
              rect.width >= 0.45, rect.height >= 0.45 else { return nil }
        if detection.frameWidth > 0, detection.frameHeight > 0 {
            let scale = min(
                Double(outputSize.width) / (rect.width * Double(detection.frameWidth)),
                Double(outputSize.height) / (rect.height * Double(detection.frameHeight))
            )
            guard scale <= 1.5 else { return nil }
        }
        return rect
    }

    // MARK: - Applying

    /// Makes the proposed changes that still fit `project`, and leaves anything already edited alone.
    ///
    /// `sourceEdits` are the changes made to the recordings in the other tabs, which win over the project's.
    public static func apply(
        _ proposal: CompositeDraftProposal,
        to project: CompositeProject,
        sourceEdits: [String: CompositeSourceEditOverrides] = [:]
    ) -> CompositeProject {
        var updated = project
        var draft = project.appliedDraft ?? AppliedDraft()

        if proposal.kinds.contains(.speechCleanup),
           let voiceID = CompositePlanner.resolvePrimaryVoiceID(in: project),
           sourceEdits[voiceID]?.audioEdits == nil,
           let index = updated.sources.firstIndex(where: { $0.id == voiceID }),
           updated.sources[index].audioEdits?.isNeutral ?? true {
            updated.sources[index].audioEdits = defaultSpeechCleanup
            draft.cleanedVoiceID = voiceID
        }

        if !sourceEdits.values.contains(where: { $0.timeMap != nil }), let ends = silentEnds(proposal, in: project) {
            let cut = proposal.kinds.contains(.trimLeadingSilence) ? ends.start : nil
            if let cut {
                draft.startSeconds = cut
                draft.startTrims = trimStart(cut, of: &updated)
            }
            if proposal.kinds.contains(.trimTrailingSilence), let end = ends.end {
                draft.endSeconds = rounded(ends.total - end)
                draft.endTrims = trimEnd(at: end - (cut ?? 0), of: &updated)
            }
        }

        if proposal.kinds.contains(.frameSharedContent), let framing = proposal.framing,
           isSame(framing.recording, in: project) {
            for index in updated.scenes.indices
                where canFrame(updated.scenes[index], on: framing.recording.sourceID, in: updated) {
                updated.scenes[index].focusRegion = framing.region
                draft.framedSourceID = framing.recording.sourceID
                draft.focusRegion = framing.region
            }
        }

        if proposal.kinds.contains(.hideIgnoredRegions), !project.ignoreRegions.isEmpty, !project.hideIgnoredRegions {
            updated.hideIgnoredRegions = true
            draft.hidIgnoredRegions = true
        }

        if draft != AppliedDraft() { updated.appliedDraft = draft }
        return updated
    }

    /// The draft's changes that are still in place.
    public static func changes(in project: CompositeProject) -> [CompositeDraftChange] {
        guard let draft = project.appliedDraft else { return [] }
        var changes: [CompositeDraftChange] = []
        if let voice = cleanedVoice(in: project) {
            changes.append(.init(
                kind: .speechCleanup,
                title: "Clean speech",
                detail: "Isolate voice, reduce background noise and normalise loudness on \(label(of: voice))."
            ))
        }
        if let cut = startCut(in: project)?.seconds {
            changes.append(.init(
                kind: .trimLeadingSilence,
                title: "Trim leading silence",
                detail: "Trimmed \(formatted(cut)) of silence at the start."
            ))
        }
        if let cut = draft.endSeconds, project.sources.contains(where: { hasDraftEnd($0, draft) }) {
            changes.append(.init(
                kind: .trimTrailingSilence,
                title: "Trim trailing silence",
                detail: "Trimmed \(formatted(cut)) of silence at the end."
            ))
        }
        let framed = project.scenes.filter { $0.focusRegion != nil && $0.focusRegion == draft.focusRegion }.count
        if framed > 0 {
            changes.append(.init(
                kind: .frameSharedContent,
                title: "Frame shared content",
                detail: "Framed the shared content in \(framed) \(framed == 1 ? "scene" : "scenes")."
            ))
        }
        if draft.hidIgnoredRegions, project.hideIgnoredRegions, !project.ignoreRegions.isEmpty {
            let count = project.ignoreRegions.count
            changes.append(.init(
                kind: .hideIgnoredRegions,
                title: "Hide ignored regions",
                detail: "Hid \(count) ignored \(count == 1 ? "region" : "regions")."
            ))
        }
        return changes
    }

    // MARK: - Turning Off

    /// Takes back the draft's own changes of `kinds`. Everything else in the project stays, including later edits.
    public static func turningOff(
        _ kinds: [CompositeDraftChange.Kind] = CompositeDraftChange.Kind.allCases,
        in project: CompositeProject
    ) -> CompositeProject {
        guard var draft = project.appliedDraft else { return project }
        var updated = project
        for kind in kinds {
            switch kind {
            case .speechCleanup:
                if let id = cleanedVoice(in: updated)?.id,
                   let index = updated.sources.firstIndex(where: { $0.id == id }) {
                    updated.sources[index].audioEdits = nil
                }
                draft.cleanedVoiceID = nil
            case .trimLeadingSilence:
                restoreStart(of: &updated)
                draft.startSeconds = nil
                draft.startTrims = [:]
            case .trimTrailingSilence:
                for index in updated.sources.indices where hasDraftEnd(updated.sources[index], draft) {
                    updated.sources[index].trimEndSeconds = nil
                }
                draft.endSeconds = nil
                draft.endTrims = [:]
            case .frameSharedContent:
                for index in updated.scenes.indices where updated.scenes[index].focusRegion == draft.focusRegion {
                    updated.scenes[index].focusRegion = nil
                }
                draft.framedSourceID = nil
                draft.focusRegion = nil
            case .hideIgnoredRegions:
                if draft.hidIgnoredRegions { updated.hideIgnoredRegions = false }
                draft.hidIgnoredRegions = false
            }
        }
        updated.appliedDraft = draft == AppliedDraft() ? nil : draft
        return updated
    }

    /// The silence the draft cut from the start, while that trim is in place, and where in the timeline it was.
    /// That is after a title card added since.
    public static func startCut(in project: CompositeProject) -> (at: Double, seconds: Double)? {
        let trimmed = startTrimmedIDs(in: project)
        guard let seconds = project.appliedDraft?.startSeconds,
              let first = project.sources.filter({ trimmed.contains($0.id) }).map(\.offsetSeconds).min() else { return nil }
        return (max(0, first), seconds)
    }

    // MARK: - What Can Change

    /// Every recording that carries speech, muted or not. A camera that repeats the voice is not a second one.
    private static func voices(in project: CompositeProject) -> [CompositeSource] {
        project.sources.filter { source in
            (source.hasAudio || source.role == .voice) && source.role != .music && !source.isStillImage
                && source.audioDuplicateOfSourceID.flatMap(project.source(forID:)) == nil
        }
    }

    private static func isSame(_ recording: CompositeDraftProposal.Recording, in project: CompositeProject) -> Bool {
        project.source(forID: recording.sourceID).map { CompositeDraftProposal.Recording($0) } == recording
    }

    /// Whether `scene` shows the screen whole in a focus slot. Without one, the planner would crop the camera.
    private static func canFrame(_ scene: CompositeScene, on screenID: String, in project: CompositeProject) -> Bool {
        let canvas = project.output.canvasSize
        guard scene.focusRegion == nil, scene.titleCard == nil,
              let layout = scene.customLayout ?? project.layout(forID: scene.layoutID),
              layout.slots(for: Double(canvas.width), canvasHeight: Double(canvas.height))
                  .contains(where: { $0.role == .focus }) else { return false }
        return (scene.focusSourceID ?? project.defaultFocusSourceID(at: scene.startSeconds)) == screenID
    }

    /// Where every voice is silent at each end, in master seconds. An end is `nil` when there is nothing to trim.
    private static func silentEnds(
        _ proposal: CompositeDraftProposal,
        in project: CompositeProject
    ) -> (start: Double?, end: Double?, total: Double)? {
        let recordings = project.sources.filter { !$0.isStillImage }
        let voiceCount = voices(in: project).count
        let sounds = proposal.voices.compactMap { voice -> ClosedRange<Double>? in
            guard let sound = voice.sound, let source = project.source(forID: voice.recording.sourceID) else { return nil }
            return (sound.lowerBound + source.offsetSeconds)...(sound.upperBound + source.offsetSeconds)
        }
        guard let firstSound = sounds.map(\.lowerBound).min(), let lastSound = sounds.map(\.upperBound).max(),
              voiceCount == proposal.voices.count,
              proposal.voices.allSatisfy({ isSame($0.recording, in: project) }),
              !recordings.contains(where: {
                  $0.trimStartSeconds != nil || $0.trimEndSeconds != nil || !$0.removedRanges.isEmpty || $0.role == .music || $0.role == .background
              }),
              !project.scenes.contains(where: { $0.titleCard != nil || $0.layoutID == "title-card" }) else { return nil }

        // Marks, callouts, cues and slides placed in the silence keep their place, with a little room around them.
        var placed: [(start: Double, end: Double)] = []
        for mark in project.marks { placed.append((mark.timeSeconds, mark.timeSeconds)) }
        for marker in project.redoMarkers { placed.append((marker.timeSeconds, marker.timeSeconds)) }
        for callout in project.placedAnnotations() where callout.isShown {
            placed.append((callout.startSeconds, callout.endSeconds))
        }
        for scene in project.scenes where scene.startSeconds > epsilon || scene.durationSeconds != nil {
            placed.append((scene.startSeconds, scene.startSeconds + (scene.durationSeconds ?? 0)))
        }
        for source in project.sources
            where source.offsetSeconds > epsilon && (source.isStillImage || source.role == .content) {
            let shown = source.isStillImage ? source.durationSeconds ?? 0 : 0
            placed.append((source.offsetSeconds, source.offsetSeconds + shown))
        }

        let firstPlaced = placed.map { $0.start }.min() ?? .infinity
        let start = rounded(min(firstSound, firstPlaced - shortestTrim))
        // Trimming a recording to nothing would play all of it again.
        let startIsClear = recordings.allSatisfy { source in
            source.durationSeconds.map { source.offsetSeconds + $0 > start + shortestTrim } ?? false
        }
        let total = recordings.map { $0.offsetSeconds + ($0.durationSeconds ?? Double.infinity) }.max() ?? .infinity
        let lastPlaced = placed.map { $0.end }.max() ?? 0
        let end = rounded(max(lastSound, lastPlaced + shortestTrim))
        let endIsClear = recordings.allSatisfy { $0.offsetSeconds < end - shortestTrim }
        return (
            start >= shortestTrim - epsilon && startIsClear ? start : nil,
            total.isFinite && total - end >= shortestTrim - epsilon && endIsClear ? end : nil,
            total
        )
    }

    // MARK: - Trims

    /// Cuts `[0, cut)` from the timeline and moves everything after it. Returns the trim each recording was given.
    private static func trimStart(_ cut: Double, of project: inout CompositeProject) -> [String: Double] {
        var trims: [String: Double] = [:]
        for index in project.sources.indices {
            let source = project.sources[index]
            if source.isStillImage {
                if source.offsetSeconds > epsilon { project.sources[index].offsetSeconds = rounded(source.offsetSeconds - cut) }
            } else if source.offsetSeconds < cut {
                let trim = rounded(cut - source.offsetSeconds)
                project.sources[index].trimStartSeconds = trim
                project.sources[index].offsetSeconds = 0
                trims[source.id] = trim
            } else {
                project.sources[index].offsetSeconds = rounded(source.offsetSeconds - cut)
            }
        }
        moveMoments(of: &project, by: -cut) { $0 > epsilon }
        return trims
    }

    private static func trimEnd(at end: Double, of project: inout CompositeProject) -> [String: Double] {
        var trims: [String: Double] = [:]
        for index in project.sources.indices where !project.sources[index].isStillImage {
            let source = project.sources[index]
            let trim = rounded(CompositeProject.nativeTime(for: source, atMasterSeconds: end))
            guard let duration = source.durationSeconds, trim < duration - 1e-3 else { continue }
            project.sources[index].trimEndSeconds = trim
            trims[source.id] = trim
        }
        return trims
    }

    /// Puts back the silence the draft cut, and moves what follows it.
    private static func restoreStart(of project: inout CompositeProject) {
        guard let draft = project.appliedDraft, let (start, cut) = startCut(in: project) else { return }
        let trimmed = startTrimmedIDs(in: project)
        for index in project.sources.indices {
            let source = project.sources[index]
            if trimmed.contains(source.id), let trim = draft.startTrims[source.id] {
                project.sources[index].trimStartSeconds = nil
                project.sources[index].offsetSeconds = rounded(source.offsetSeconds + cut - trim)
                continue
            }
            // Music, backgrounds and pictures at the start were never moved. Nor was anything on a title card before it.
            let staysAtStart = source.role == .music || source.role == .background || source.isStillImage
            if staysAtStart ? source.offsetSeconds > start + epsilon : source.offsetSeconds >= start - epsilon {
                project.sources[index].offsetSeconds = rounded(source.offsetSeconds + cut)
            }
        }
        for index in project.scenes.indices where abs(project.scenes[index].startSeconds - start) <= epsilon {
            if let duration = project.scenes[index].durationSeconds {
                project.scenes[index].durationSeconds = rounded(duration + cut)
            }
        }
        moveMoments(of: &project, by: cut) { $0 > start + epsilon }
    }

    /// Moves the scenes, marks and output callouts that `moves` picks. Callouts on a recording follow it by themselves.
    private static func moveMoments(of project: inout CompositeProject, by shift: Double, where moves: (Double) -> Bool) {
        for index in project.scenes.indices where moves(project.scenes[index].startSeconds) {
            project.scenes[index].startSeconds = rounded(project.scenes[index].startSeconds + shift)
        }
        for index in project.marks.indices where moves(project.marks[index].timeSeconds) {
            project.marks[index].timeSeconds = rounded(project.marks[index].timeSeconds + shift)
        }
        for index in project.redoMarkers.indices where moves(project.redoMarkers[index].timeSeconds) {
            project.redoMarkers[index].timeSeconds = rounded(project.redoMarkers[index].timeSeconds + shift)
        }
        for index in project.annotations.indices
            where project.annotations[index].anchor.isCanvas && moves(project.annotations[index].startSeconds) {
            project.annotations[index].startSeconds = rounded(project.annotations[index].startSeconds + shift)
            project.annotations[index].endSeconds = rounded(project.annotations[index].endSeconds + shift)
        }
    }

    // MARK: - What Is Still in Place

    private static func cleanedVoice(in project: CompositeProject) -> CompositeSource? {
        project.appliedDraft?.cleanedVoiceID.flatMap(project.source(forID:))
            .flatMap { $0.audioEdits == defaultSpeechCleanup ? $0 : nil }
    }

    /// The recordings that still start where the draft cut them. One moved before the start was cut again since.
    private static func startTrimmedIDs(in project: CompositeProject) -> Set<String> {
        guard let draft = project.appliedDraft else { return [] }
        return Set(project.sources.filter { source in
            source.trimStartSeconds != nil && source.trimStartSeconds == draft.startTrims[source.id]
                && source.offsetSeconds >= -epsilon
        }.map(\.id))
    }

    private static func hasDraftEnd(_ source: CompositeSource, _ draft: AppliedDraft) -> Bool {
        source.trimEndSeconds != nil && source.trimEndSeconds == draft.endTrims[source.id]
    }

    // MARK: - Words and Numbers

    /// Whole nanoseconds, so putting a cut back gives exactly the times there were before.
    private static func rounded(_ seconds: Double) -> Double {
        (seconds * 1e9).rounded() / 1e9
    }

    private static func label(of source: CompositeSource) -> String {
        let label = source.label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return label.isEmpty ? source.role.rawValue.capitalized : label
    }

    private static func formatted(_ seconds: Double) -> String {
        guard seconds >= 60 else { return String(format: "%.1f s", seconds) }
        let minutes = Int(seconds) / 60
        return String(format: "%d min %.1f s", minutes, seconds - Double(minutes * 60))
    }
}
