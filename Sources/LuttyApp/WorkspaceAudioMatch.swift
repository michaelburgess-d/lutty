import CoreMedia
import Foundation
import LuttyCore
import SwiftUI
import LuttyWorkflow

// Match Audio in the app (Plans/22-match-audio.md): Batch › Audio › Match Audio… and
// Audio › Match to Another Clip › Match to….
// Both sheets measure their clips off the main actor with `AudioMatchProfiler` (cached in `AnalysisCache`), then
// solve a read-only `BatchAudioMatch.Preview` synchronously, so moving a slider never measures again. Apply checks
// the preview against the live library, file revisions, timelines and audio settings, and commits every changed
// clip as one undoable step. Nothing is written when anything changed since the clips were measured.

/// Session-only provenance tracker for `highPassHz` values written by Match Audio (`UX-074`).
/// Lets Audio › Cleanup show `"Set by Match"` while a clip's cutoff still equals Match Audio's chosen value,
/// and clears automatically when the user toggles Reduce Rumble, adjusts Cutoff, or resets Cleanup.
@MainActor
final class AudioMatchRumbleTracker: ObservableObject {
    static let shared = AudioMatchRumbleTracker()
    @Published private var matchedHighPassHz: [URL: Double] = [:]

    func record(hz: Double, for clip: URL) {
        matchedHighPassHz[clip.standardizedFileURL] = hz
    }

    func clear(for clip: URL?) {
        guard let clip else { return }
        matchedHighPassHz.removeValue(forKey: clip.standardizedFileURL)
    }

    func isSetByMatch(currentHz: Double?, for clip: URL?) -> Bool {
        guard let clip, let currentHz,
              let recorded = matchedHighPassHz[clip.standardizedFileURL] else { return false }
        return abs(currentHz - recorded) < 0.01
    }
}

/// One clip to measure, captured on the main actor.
private struct AudioMatchProfileRequest: Sendable {
    let url: URL
    let timeline: TimelineEdits
    let voiceReplacements: [VoiceReplacement]
    let preferredTrackID: CMPersistentTrackID?

    init(url: URL, grade: Grade, preferredTrackID: CMPersistentTrackID?) {
        self.url = url
        timeline = grade.timeline
        voiceReplacements = grade.audio.measuredVoiceReplacements
        self.preferredTrackID = preferredTrackID
    }
}

/// What measuring one clip produced.
private enum AudioMatchProfileOutcome: Sendable {
    case profiled(AudioMatchProfiler.Result)
    /// The clip has more than one candidate mono or stereo track and no preferred track.
    case ambiguous([AudioTrackSelection.TrackInfo])
    case failed(String)
}

/// Measures each clip in order, one at a time: parallel AVFoundation reads can stall, and cached clips return at once.
private func profileAudioMatchClips(
    _ requests: [AudioMatchProfileRequest],
    progress: @escaping @Sendable (Int) async -> Void
) async throws -> [URL: AudioMatchProfileOutcome] {
    var outcomes: [URL: AudioMatchProfileOutcome] = [:]
    outcomes.reserveCapacity(requests.count)
    for (index, request) in requests.enumerated() {
        try Task.checkCancellation()
        do {
            let result = try await AudioMatchProfiler.profile(url: request.url, timeline: request.timeline,
                                                              voiceReplacements: request.voiceReplacements,
                                                              preferredTrackID: request.preferredTrackID, useCache: true)
            outcomes[request.url] = .profiled(result)
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AudioTrackSelection.SelectionError {
            switch error {
            case .ambiguous(_, let candidates): outcomes[request.url] = .ambiguous(candidates)
            case .invalidPreferredTrack: outcomes[request.url] = .failed(FailureText.plainReason(for: error))
            }
        } catch {
            outcomes[request.url] = .failed(FailureText.plainReason(for: error))
        }
        await progress(index + 1)
    }
    return outcomes
}

/// The profiled clips as a `CapturedInput`, or nil until every clip in `scope` has a profile.
@MainActor
private func captureAudioMatchInput(scope: [URL], timelines: [URL: TimelineEdits],
                                    results: [URL: AudioMatchProfiler.Result],
                                    workspace: Workspace) -> BatchAudioMatch.CapturedInput? {
    var audio: [URL: AudioEdits] = [:]
    var profiles: [URL: AudioMatchProfile] = [:]
    var identities: [URL: BatchAudioMatch.ClipIdentity] = [:]
    for url in scope {
        guard let result = results[url] else { return nil }
        // The identity carries the timeline that was measured, so a timeline edited since then is stale at Apply.
        let grade = workspace.resolvedGrade(for: url)
        audio[url] = grade.audio
        profiles[url] = result.profile
        identities[url] = result.clipIdentity(timeline: timelines[url] ?? grade.timeline)
    }
    return BatchAudioMatch.CapturedInput(orderedScope: scope, audioEdits: audio, profiles: profiles,
                                         identities: identities)
}

extension BatchAudioMatch.Failure {
    /// True when the failure means the library, a file or its edits changed after the clips were measured, so
    /// measuring again fixes it.
    var isStaleState: Bool {
        switch self {
        case .scopeChanged, .staleScopeSnapshot, .staleSourceIdentity, .staleTimeline, .staleAudioEdits,
             .missingAudioEdits, .missingGrade, .missingClipIdentity:
            true
        default:
            false
        }
    }
}

/// A clip whose audio track was or must be chosen, with its candidate tracks.
struct AudioMatchTrackChoice: Identifiable {
    let clip: URL
    let candidates: [AudioTrackSelection.TrackInfo]
    var id: URL { clip }
}

/// The tracks a picker offers for a clip with `available` audio tracks, by `AudioTrackSelection.select`'s rule:
/// the non-spatial mono and stereo tracks when there are several, every track when there are none, otherwise
/// nothing, since one candidate is chosen without asking.
func audioMatchTrackCandidates(_ available: [AudioTrackSelection.TrackInfo]) -> [AudioTrackSelection.TrackInfo] {
    guard available.count > 1 else { return [] }
    let monoStereo = available.filter(\.isNonSpatialMonoOrStereo)
    let candidates = monoStereo.count > 1 ? monoStereo : (monoStereo.isEmpty ? available : [])
    return candidates.count > 1 ? candidates : []
}

/// The snapshot token each clip in `clips` would be measured with now: the chosen track, else the measured one's.
@MainActor
private func audioMatchSnapshotTokens(_ clips: [URL], preferred: [URL: CMPersistentTrackID],
                                      results: [URL: AudioMatchProfiler.Result]) -> [URL: String] {
    var tokens: [URL: String] = [:]
    for url in clips {
        if let token = preferred[url].map({ "track:\($0)" }) ?? results[url]?.snapshotToken { tokens[url] = token }
    }
    return tokens
}

/// "2 matched · reference kept · 1 to change", once a preview is ready.
private func audioMatchPreviewSummary(_ preview: BatchAudioMatch.Preview) -> String {
    var parts = ["\(preview.matchedCount) matched"]
    if preview.referenceUnchangedCount > 0 { parts.append("reference kept") }
    if preview.skippedSilentCount > 0 { parts.append("\(preview.skippedSilentCount) silent") }
    if preview.skippedOffCount > 0 { parts.append("\(preview.skippedOffCount) off") }
    parts.append("\(preview.changedCount) to change")
    return parts.joined(separator: " · ")
}

extension AudioTrackSelection.TrackInfo {
    /// "Track 2 · 2 ch · aac · Enabled", for track pickers.
    var pickerTitle: String {
        let fourCC = formatFourCC.trimmingCharacters(in: .whitespaces)
        return "Track \(trackID) · \(channelCount) ch · \(fourCC.isEmpty ? "?" : fourCC) · "
            + (isEnabled ? "Enabled" : "Disabled")
    }
}

// MARK: - Batch › Audio › Match Audio

/// The Match Audio sheet's state: the selected videos, their measurements, the options and the preview.
@MainActor
final class BatchAudioMatchController: ObservableObject {
    @Published var isPresented = false
    @Published private(set) var profiling = false
    /// Clips measured so far in the running measurement.
    @Published private(set) var profiledCount = 0
    /// The selected videos in library order, hidden ones included.
    @Published private(set) var orderedVideoClips: [URL] = []
    @Published private(set) var skippedStillCount = 0
    /// The audio track chosen for clips with more than one candidate track.
    @Published private(set) var preferredTrackIDs: [URL: CMPersistentTrackID] = [:]
    /// Clips with more than one candidate track and no choice yet, with their candidates.
    @Published private(set) var ambiguousClips: [URL: [AudioTrackSelection.TrackInfo]] = [:]
    @Published private(set) var profileResults: [URL: AudioMatchProfiler.Result] = [:]
    /// Clips that could not be measured, with the reason.
    @Published private(set) var failedClips: [URL: String] = [:]
    @Published private(set) var capturedInput: BatchAudioMatch.CapturedInput?
    @Published var options = BatchAudioMatch.Options() {
        didSet { if oldValue != options { recomputePreview() } }
    }
    @Published private(set) var previewOutcome: BatchAudioMatch.Outcome<BatchAudioMatch.Preview>?
    /// Measuring failures, track guidance or why Apply was refused.
    @Published private(set) var errorMessage: String?
    /// Apply found the library, a file or its edits changed since measuring. Re-measure clears it.
    @Published private(set) var isStale = false
    /// The last applied match, shown in Batch › Audio while the selection it applied to is still selected.
    @Published private(set) var lastSummary: String?
    /// The batch selection `lastSummary` describes.
    private(set) var lastSummarySelection: Set<URL> = []
    /// Candidate tracks found for each clip with more than one, kept across Re-measure so the pickers stay put.
    /// Cleared when the sheet opens.
    @Published private(set) var discoveredTrackCandidates: [URL: [AudioTrackSelection.TrackInfo]] = [:]

    private var profileTask: Task<Void, Never>?
    private var generation = 0
    /// The timeline each clip was measured with.
    private var measuredTimelines: [URL: TimelineEdits] = [:]

    /// The options the preview and Apply use: Keep Reference Unchanged needs a chosen reference clip.
    var effectiveOptions: BatchAudioMatch.Options {
        var effective = options
        if effective.reference.clipURL == nil { effective.keepReferenceUnchanged = false }
        return effective
    }

    var preview: BatchAudioMatch.Preview? { previewOutcome?.value }

    /// Measured clips with sound, which can be the reference.
    var audibleClips: [URL] {
        orderedVideoClips.filter { profileResults[$0].map { !$0.profile.isSilent } ?? false }
    }

    /// Clips whose track was or must be chosen, with their candidate tracks.
    var trackChoices: [AudioMatchTrackChoice] {
        orderedVideoClips.compactMap { url in
            discoveredTrackCandidates[url].map { AudioMatchTrackChoice(clip: url, candidates: $0) }
        }
    }

    /// The preview in a line, or nil until it is ready.
    var previewSummary: String? { preview.map(audioMatchPreviewSummary) }

    /// Why Apply cannot run now, or nil.
    var applyUnavailableReason: String? {
        if orderedVideoClips.isEmpty { return "Select videos to match." }
        if profiling { return "Wait for measuring to finish." }
        if !ambiguousClips.isEmpty { return "Choose an audio track for each clip listed above." }
        if !failedClips.isEmpty { return "Some clips could not be measured." }
        if isStale { return "Re-measure to update the preview." }
        if options.mode == .off { return "Match is Off. Choose Levels or Levels and Tone to change clips." }
        guard let outcome = previewOutcome else { return "Measure the clips first." }
        if let failure = outcome.failure { return FailureText.plainReason(for: failure) }
        return nil
    }

    func open(workspace: Workspace) {
        cancelProfiling()
        let ordered = LibrarySelection.ordered(workspace.batchSelection, shown: workspace.visibleMedia,
                                               library: workspace.media)
        orderedVideoClips = ordered.filter(GradeEngine.isVideo)
        skippedStillCount = ordered.count - orderedVideoClips.count
        let clips = Set(orderedVideoClips)
        preferredTrackIDs = preferredTrackIDs.filter { clips.contains($0.key) }
        discoveredTrackCandidates = [:]
        if let reference = options.reference.clipURL, !clips.contains(reference) { options.reference = .setMedian }
        isPresented = true
        remeasure(workspace: workspace)
    }

    /// Measures every clip again. Clips measured before come from `AnalysisCache`, so this is quick.
    func remeasure(workspace: Workspace) {
        cancelProfiling()
        let library = Set(workspace.media)
        orderedVideoClips = orderedVideoClips.filter(library.contains)
        let clips = Set(orderedVideoClips)
        discoveredTrackCandidates = discoveredTrackCandidates.filter { clips.contains($0.key) }
        ambiguousClips = [:]
        failedClips = [:]
        profileResults = [:]
        capturedInput = nil
        previewOutcome = nil
        errorMessage = nil
        isStale = false
        profiledCount = 0
        guard !orderedVideoClips.isEmpty else {
            errorMessage = "Select one or more videos to match their audio."
            return
        }
        let requests = orderedVideoClips.map { url in
            AudioMatchProfileRequest(url: url, grade: workspace.resolvedGrade(for: url),
                                     preferredTrackID: preferredTrackIDs[url])
        }
        measuredTimelines = Dictionary(uniqueKeysWithValues: requests.map { ($0.url, $0.timeline) })
        profiling = true
        let current = generation
        let progress: @Sendable (Int) async -> Void = { [weak self] done in
            await self?.reportProgress(done, generation: current)
        }
        profileTask = Task.detached(priority: .userInitiated) { [weak self, weak workspace] in
            do {
                let outcomes = try await profileAudioMatchClips(requests, progress: progress)
                guard let workspace else { return }
                await self?.finishProfiling(outcomes, generation: current, workspace: workspace)
            } catch {
                await self?.failProfiling(error, generation: current)
            }
        }
    }

    func setPreferredTrack(_ trackID: CMPersistentTrackID, for clip: URL, workspace: Workspace) {
        guard preferredTrackIDs[clip] != trackID else { return }
        preferredTrackIDs[clip] = trackID
        remeasure(workspace: workspace)
    }

    /// Solves the preview again from the stored measurements. Nothing is measured.
    func recomputePreview() {
        guard let capturedInput else {
            previewOutcome = nil
            return
        }
        previewOutcome = BatchAudioMatch.preview(capturedInput, options: effectiveOptions)
    }

    func apply(workspace: Workspace) {
        guard applyUnavailableReason == nil, let preview else { return }
        let tokens = audioMatchSnapshotTokens(orderedVideoClips, preferred: preferredTrackIDs, results: profileResults)
        switch workspace.commitBatchAudioMatch(preview: preview, snapshotTokens: tokens,
                                               label: BatchAudioMatch.historyLabel, scope: .batch,
                                               recordSetStep: true) {
        case .success(let summary):
            lastSummary = summary
            lastSummarySelection = workspace.batchSelection
            workspace.status = summary
            isPresented = false
            luttyAnnounce(summary)
        case .failure(let failure):
            if failure.isStaleState {
                isStale = true
                errorMessage = FailureText.plainReason(for: failure) + " Nothing was changed. Re-measure to update the preview."
            } else {
                errorMessage = FailureText.plainReason(for: failure) + " Nothing was changed."
            }
            luttyAnnounce(errorMessage ?? "", urgent: true)
        }
    }

    func dismiss() {
        cancelProfiling()
        isPresented = false
    }

    func dismissError() { errorMessage = nil }

    private func cancelProfiling() {
        profileTask?.cancel()
        profileTask = nil
        generation += 1
        profiling = false
    }

    private func reportProgress(_ done: Int, generation: Int) {
        guard generation == self.generation else { return }
        profiledCount = done
    }

    private func finishProfiling(_ outcomes: [URL: AudioMatchProfileOutcome], generation: Int, workspace: Workspace) {
        guard generation == self.generation else { return }
        profiling = false
        profileTask = nil
        var results: [URL: AudioMatchProfiler.Result] = [:]
        var ambiguous: [URL: [AudioTrackSelection.TrackInfo]] = [:]
        var failures: [URL: String] = [:]
        for url in orderedVideoClips {
            switch outcomes[url] {
            case .profiled(let result): results[url] = result
            case .ambiguous(let candidates): ambiguous[url] = candidates
            case .failed(let message): failures[url] = message
            case nil: failures[url] = "The clip was not measured."
            }
        }
        profileResults = results
        ambiguousClips = ambiguous
        failedClips = failures
        recordTrackCandidates(results: results, ambiguous: ambiguous)
        if let reference = options.reference.clipURL, !(results[reference].map { !$0.profile.isSilent } ?? false) {
            // A silent or unmeasured reference cannot anchor the match; fall back to the set median.
            options.reference = .setMedian
        }
        if !failures.isEmpty {
            let failedURLs = failures.keys.sorted { $0.path < $1.path }
            let names = failedURLs.map { workspace.mediaTitle($0) }
            errorMessage = "Couldn’t measure \(names.joined(separator: ", ")): \(failures[failedURLs[0]] ?? "") "
                + "Cancel, deselect \(names.count == 1 ? "it" : "them"), and try again."
        } else if !ambiguous.isEmpty {
            errorMessage = "\(ambiguous.count) \(ambiguous.count == 1 ? "clip has" : "clips have") more than one "
                + "audio track. Choose the track to measure for each."
        }
        capturedInput = ambiguous.isEmpty && failures.isEmpty
            ? captureAudioMatchInput(scope: orderedVideoClips, timelines: measuredTimelines, results: results,
                                     workspace: workspace)
            : nil
        recomputePreview()
        announceMeasured()
    }

    /// Keeps each clip's candidate tracks, so its picker stays while it is measured again with another track.
    private func recordTrackCandidates(results: [URL: AudioMatchProfiler.Result],
                                       ambiguous: [URL: [AudioTrackSelection.TrackInfo]]) {
        for (url, candidates) in ambiguous where candidates.count > 1 { discoveredTrackCandidates[url] = candidates }
        for (url, result) in results {
            let candidates = audioMatchTrackCandidates(result.availableTracks)
            if !candidates.isEmpty { discoveredTrackCandidates[url] = candidates }
        }
    }

    /// Tells VoiceOver what measuring found.
    private func announceMeasured() {
        let message = errorMessage ?? previewOutcome?.failure.map { FailureText.plainReason(for: $0) }
            ?? previewSummary.map { "Measured. " + $0 + "." }
        if let message { luttyAnnounce(message) }
    }

    private func failProfiling(_ error: any Error, generation: Int) {
        guard generation == self.generation else { return }
        profiling = false
        profileTask = nil
        if error is CancellationError { return }
        errorMessage = FailureText(doing: "measure the clips", unaffected: "Nothing was changed.", error: error).text
        luttyAnnounce(errorMessage ?? "", urgent: true)
    }
}

// MARK: - Audio › Match › Match to…

/// The Match to… sheet's state: matches the current clip's level and tone to one reference clip, which is never
/// changed.
@MainActor
final class AudioMatchToController: ObservableObject {
    /// The modes Match to… offers. Off would change nothing.
    static let modes: [AudioMatch.Mode] = [.levels, .tone]

    @Published var isPresented = false
    @Published private(set) var profiling = false
    @Published private(set) var currentClip: URL?
    /// Other videos in the library.
    @Published private(set) var availableReferences: [URL] = []
    @Published private(set) var referenceClip: URL?
    @Published var mode: AudioMatch.Mode = .tone {
        didSet { if oldValue != mode { recomputePreview() } }
    }
    @Published var ambienceOffsetDB: Double = AudioMatch.defaultAmbienceOffsetDB {
        didSet { if oldValue != ambienceOffsetDB { recomputePreview() } }
    }
    @Published var maxBoostDB: Double = AudioMatch.defaultMaxBoostDB {
        didSet { if oldValue != maxBoostDB { recomputePreview() } }
    }
    @Published private(set) var preferredTrackIDs: [URL: CMPersistentTrackID] = [:]
    @Published private(set) var ambiguousClips: [URL: [AudioTrackSelection.TrackInfo]] = [:]
    @Published private(set) var profileResults: [URL: AudioMatchProfiler.Result] = [:]
    @Published private(set) var failedClips: [URL: String] = [:]
    @Published private(set) var capturedInput: BatchAudioMatch.CapturedInput?
    @Published private(set) var previewOutcome: BatchAudioMatch.Outcome<BatchAudioMatch.Preview>?
    @Published private(set) var errorMessage: String?
    @Published private(set) var isStale = false
    /// Candidate tracks found for each clip with more than one, kept across Re-measure so the pickers stay put.
    /// Cleared when the sheet opens.
    @Published private(set) var discoveredTrackCandidates: [URL: [AudioTrackSelection.TrackInfo]] = [:]

    private var profileTask: Task<Void, Never>?
    private var generation = 0
    private var measuredTimelines: [URL: TimelineEdits] = [:]

    /// The current clip, then the reference.
    var scope: [URL] {
        guard let currentClip, let referenceClip, currentClip != referenceClip else { return [] }
        return [currentClip, referenceClip]
    }

    /// Options with the reference clip kept exactly as it is.
    var options: BatchAudioMatch.Options? {
        guard let referenceClip else { return nil }
        return BatchAudioMatch.Options(mode: mode == .off ? .tone : mode, reference: .clip(referenceClip),
                                       ambienceOffsetDB: ambienceOffsetDB, maxBoostDB: maxBoostDB,
                                       keepReferenceUnchanged: true)
    }

    var preview: BatchAudioMatch.Preview? { previewOutcome?.value }

    var trackChoices: [AudioMatchTrackChoice] {
        scope.compactMap { url in
            discoveredTrackCandidates[url].map { AudioMatchTrackChoice(clip: url, candidates: $0) }
        }
    }

    /// The preview in a line, or nil until it is ready.
    var previewSummary: String? { preview.map(audioMatchPreviewSummary) }

    var applyUnavailableReason: String? {
        if currentClip == nil { return "Show a video in the preview first." }
        if referenceClip == nil { return "Choose a reference clip." }
        if profiling { return "Wait for measuring to finish." }
        if !ambiguousClips.isEmpty { return "Choose an audio track for each clip listed above." }
        if !failedClips.isEmpty { return "A clip could not be measured." }
        if isStale { return "Re-measure to update the preview." }
        guard let outcome = previewOutcome else { return "Measure the clips first." }
        if let failure = outcome.failure { return FailureText.plainReason(for: failure) }
        return nil
    }

    func open(workspace: Workspace) {
        cancelProfiling()
        guard let current = workspace.selection, GradeEngine.isVideo(current) else { return }
        currentClip = current
        availableReferences = workspace.media.filter { $0 != current && GradeEngine.isVideo($0) }
        if referenceClip.map({ !availableReferences.contains($0) }) ?? true {
            referenceClip = availableReferences.first
        }
        let kept = Set(scope)
        preferredTrackIDs = preferredTrackIDs.filter { kept.contains($0.key) }
        discoveredTrackCandidates = [:]
        if mode == .off { mode = .tone }
        isPresented = true
        remeasure(workspace: workspace)
    }

    func selectReference(_ reference: URL?, workspace: Workspace) {
        guard reference != referenceClip else { return }
        referenceClip = reference
        remeasure(workspace: workspace)
    }

    /// Measures the current clip and the reference. Measured clips come from `AnalysisCache`, so this is quick.
    func remeasure(workspace: Workspace) {
        cancelProfiling()
        ambiguousClips = [:]
        failedClips = [:]
        profileResults = [:]
        capturedInput = nil
        previewOutcome = nil
        errorMessage = nil
        isStale = false
        // The library may have changed since the sheet opened.
        let library = Set(workspace.media)
        if let currentClip, !library.contains(currentClip) { self.currentClip = nil }
        availableReferences = workspace.media.filter { $0 != currentClip && GradeEngine.isVideo($0) }
        if let referenceClip, !availableReferences.contains(referenceClip) { self.referenceClip = nil }
        let clips = scope
        let kept = Set(clips)
        discoveredTrackCandidates = discoveredTrackCandidates.filter { kept.contains($0.key) }
        guard !clips.isEmpty else {
            errorMessage = currentClip == nil
                ? "This clip is no longer in the library. Close Match to… and show a video in the preview."
                : availableReferences.isEmpty
                ? "Add another video to the library to use as the reference."
                : "Choose a reference clip."
            return
        }
        let requests = clips.map { url in
            AudioMatchProfileRequest(url: url, grade: workspace.resolvedGrade(for: url),
                                     preferredTrackID: preferredTrackIDs[url])
        }
        measuredTimelines = Dictionary(uniqueKeysWithValues: requests.map { ($0.url, $0.timeline) })
        profiling = true
        let current = generation
        profileTask = Task.detached(priority: .userInitiated) { [weak self, weak workspace] in
            do {
                let outcomes = try await profileAudioMatchClips(requests) { _ in }
                guard let workspace else { return }
                await self?.finishProfiling(outcomes, generation: current, workspace: workspace)
            } catch {
                await self?.failProfiling(error, generation: current)
            }
        }
    }

    func setPreferredTrack(_ trackID: CMPersistentTrackID, for clip: URL, workspace: Workspace) {
        guard preferredTrackIDs[clip] != trackID else { return }
        preferredTrackIDs[clip] = trackID
        remeasure(workspace: workspace)
    }

    /// Solves the preview again from the stored measurements. Nothing is measured.
    func recomputePreview() {
        guard let capturedInput, let options else {
            previewOutcome = nil
            return
        }
        previewOutcome = BatchAudioMatch.preview(capturedInput, options: options)
    }

    func apply(workspace: Workspace) {
        guard applyUnavailableReason == nil, let preview else { return }
        let tokens = audioMatchSnapshotTokens(scope, preferred: preferredTrackIDs, results: profileResults)
        // Recorded as an ordinary per-file step on the clip being recorded; the reference has no change to record.
        switch workspace.commitBatchAudioMatch(preview: preview, snapshotTokens: tokens,
                                               label: "Match Audio to Reference", scope: .audio,
                                               recordSetStep: false) {
        case .success(let summary):
            workspace.status = summary
            isPresented = false
            luttyAnnounce(summary)
        case .failure(let failure):
            if failure.isStaleState {
                isStale = true
                errorMessage = FailureText.plainReason(for: failure) + " Nothing was changed. Re-measure to update the preview."
            } else {
                errorMessage = FailureText.plainReason(for: failure) + " Nothing was changed."
            }
            luttyAnnounce(errorMessage ?? "", urgent: true)
        }
    }

    func dismiss() {
        cancelProfiling()
        isPresented = false
    }

    func dismissError() { errorMessage = nil }

    private func cancelProfiling() {
        profileTask?.cancel()
        profileTask = nil
        generation += 1
        profiling = false
    }

    private func finishProfiling(_ outcomes: [URL: AudioMatchProfileOutcome], generation: Int, workspace: Workspace) {
        guard generation == self.generation else { return }
        profiling = false
        profileTask = nil
        var results: [URL: AudioMatchProfiler.Result] = [:]
        var ambiguous: [URL: [AudioTrackSelection.TrackInfo]] = [:]
        var failures: [URL: String] = [:]
        for url in scope {
            switch outcomes[url] {
            case .profiled(let result): results[url] = result
            case .ambiguous(let candidates): ambiguous[url] = candidates
            case .failed(let message): failures[url] = message
            case nil: failures[url] = "The clip was not measured."
            }
        }
        profileResults = results
        ambiguousClips = ambiguous
        failedClips = failures
        for (url, candidates) in ambiguous where candidates.count > 1 { discoveredTrackCandidates[url] = candidates }
        for (url, result) in results {
            let candidates = audioMatchTrackCandidates(result.availableTracks)
            if !candidates.isEmpty { discoveredTrackCandidates[url] = candidates }
        }
        if let url = scope.first(where: { failures[$0] != nil }), let message = failures[url] {
            errorMessage = "Couldn’t measure \(workspace.mediaTitle(url)): \(message)"
        } else if !ambiguous.isEmpty {
            errorMessage = "More than one audio track was found. Choose the track to measure."
        } else if let referenceClip, results[referenceClip]?.profile.isSilent == true {
            errorMessage = "\(workspace.mediaTitle(referenceClip)) has no measurable sound. Choose another reference."
        }
        capturedInput = ambiguous.isEmpty && failures.isEmpty
            ? captureAudioMatchInput(scope: scope, timelines: measuredTimelines, results: results, workspace: workspace)
            : nil
        recomputePreview()
        let message = errorMessage ?? previewOutcome?.failure.map { FailureText.plainReason(for: $0) }
            ?? previewSummary.map { "Measured. " + $0 + "." }
        if let message { luttyAnnounce(message) }
    }

    private func failProfiling(_ error: any Error, generation: Int) {
        guard generation == self.generation else { return }
        profiling = false
        profileTask = nil
        if error is CancellationError { return }
        errorMessage = FailureText(doing: "measure the clips", unaffected: "Nothing was changed.", error: error).text
        luttyAnnounce(errorMessage ?? "", urgent: true)
    }
}

// MARK: - Committing and replaying

@MainActor
extension Workspace {
    /// Checks `preview` against the live library and commits every changed clip's audio as one undoable step.
    ///
    /// Refuses, changing nothing, when a clip left the library or its file, timeline, audio settings or chosen track
    /// (`snapshotTokens`, keyed by the preview's clip URLs) changed after it was measured. With `recordSetStep`, a
    /// workflow recording gets one set-level Match Audio step when anything changed; otherwise the change to the
    /// recorded file is captured as an ordinary step.
    func commitBatchAudioMatch(preview: BatchAudioMatch.Preview, snapshotTokens: [URL: String], label: String,
                               scope: EditScope, recordSetStep: Bool) -> Result<String, BatchAudioMatch.Failure> {
        var libraryURLs: [URL: URL] = [:]
        for url in media where url.isFileURL { libraryURLs[url.standardizedFileURL] = url }
        let ordered = preview.orderedScope.compactMap { libraryURLs[$0.standardizedFileURL] }
        guard ordered.count == preview.orderedScope.count else { return .failure(.scopeChanged) }

        var grades: [URL: Grade] = [:]
        var audio: [URL: AudioEdits] = [:]
        var identities: [URL: BatchAudioMatch.ClipIdentity] = [:]
        var tokens: [URL: String] = [:]
        for (url, token) in snapshotTokens { tokens[url.standardizedFileURL] = token }
        for (url, previewURL) in zip(ordered, preview.orderedScope) {
            guard preview.row(for: url) != nil else { return .failure(.invalidPreview) }
            let grade = resolvedGrade(for: url)
            grades[url] = grade
            audio[url] = grade.audio
            identities[url] = BatchAudioMatch.ClipIdentity(sourceRevision: UnifyFileFingerprint.resolved(url),
                                                           timeline: grade.timeline,
                                                           snapshotToken: snapshotTokens[previewURL]
                                                               ?? tokens[previewURL.standardizedFileURL])
        }
        let current = BatchAudioMatch.CurrentState(orderedScope: ordered, audioEdits: audio, identities: identities)

        let transaction: BatchAudioMatch.Transaction
        switch BatchAudioMatch.prepareTransaction(from: preview, current: current) {
        case .ready(let ready): transaction = ready
        case .unavailable(let failure): return .failure(failure)
        }
        let commit: BatchAudioMatch.GradeCommit
        switch transaction.prepareGradeCommit(for: grades, label: label, scope: scope) {
        case .ready(let ready): commit = ready
        case .unavailable(let failure): return .failure(failure)
        }

        if commit.hasChanges {
            applyGradeChanges(commit.historyChanges, grades: commit.changedGrades, label: commit.label,
                              scope: commit.scope, recordAutomation: !recordSetStep)
            for row in preview.rows where row.disposition == .matched {
                if row.adjustment.highPassHz != nil, let hz = row.after.highPassHz {
                    AudioMatchRumbleTracker.shared.record(hz: hz, for: row.clip)
                }
            }
            // A match that changed nothing records no step, so a workflow never replays a degenerate one.
            if recordSetStep, automation.recordingAsset != nil {
                automation.captureAudioMatch(transaction: transaction, title: label)
            }
        }
        return .success(Self.audioMatchSummary(transaction))
    }

    private static func audioMatchSummary(_ transaction: BatchAudioMatch.Transaction) -> String {
        func clips(_ count: Int) -> String { "\(count) \(count == 1 ? "clip" : "clips")" }
        if transaction.options.mode == .off { return "Match Audio is Off, so nothing was changed." }
        guard transaction.hasChanges else {
            return "Match Audio changed nothing: every clip already matches."
        }
        var parts = ["Matched audio on \(clips(transaction.matchedCount))"]
        if transaction.referenceUnchangedCount > 0 { parts.append("reference kept as it was") }
        if transaction.skippedSilentCount > 0 { parts.append("\(clips(transaction.skippedSilentCount)) silent, left alone") }
        let changed = transaction.changedCount
        return parts.joined(separator: ", ") + ". Undo restores " + (changed == 1 ? "it." : "all \(changed).")
    }

    /// Replays a workflow's set-level Match Audio steps onto `grades` for the files that ran its other steps.
    ///
    /// Uses the recorded audio settings only: nothing is measured and nothing is solved. A file whose replay fails
    /// gets the error in `assessments` and leaves `grades`, so Apply changes nothing. Apply runs it only when every
    /// file ran the other steps, since a failed file already stops the whole apply.
    nonisolated static func applyAudioMatchSteps(_ workflow: AutomationWorkflow, to grades: inout [URL: Grade],
                                                 orderedURLs: [URL], assessments: inout [AutomationRunItem],
                                                 purpose: AutomationRunPurpose) throws {
        guard workflow.hasAudioMatchSteps else { return }
        let targets = orderedURLs.filter { grades[$0] != nil }
        guard !targets.isEmpty else { return }
        if purpose == .apply, targets.count != orderedURLs.count { return }
        var audioMap: [URL: AudioEdits] = [:]
        audioMap.reserveCapacity(targets.count)
        for url in targets { audioMap[url] = grades[url]?.audio }
        do {
            let outcome = try workflow.applyingAudioMatch(to: audioMap, orderedTargets: targets)
            for url in targets {
                if let updated = outcome.updatedAudioEdits[url] { grades[url]?.audio = updated }
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            let message = FailureText.plainReason(for: error)
            let failed = Set(targets)
            for index in assessments.indices where failed.contains(assessments[index].id) && assessments[index].error == nil {
                assessments[index] = AutomationRunItem(id: assessments[index].id, error: message)
            }
            for url in targets { grades[url] = nil }
        }
    }
}
