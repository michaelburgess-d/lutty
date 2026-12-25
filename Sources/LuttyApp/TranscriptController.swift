import AppKit
import Combine
import CoreMedia
import Foundation
import LuttyCore
import LuttyDesignSystem
import UniformTypeIdentifiers

/// Observable transcript state, on-device transcription, word selection, and filler/pause cut review
/// for the current video clip in `TextPanel` (Plan 20).
@MainActor
final class TranscriptController: ObservableObject {
    private weak var workspace: Workspace?

    /// Keyed by `url.mediaFile` so virtual copies share their underlying clip's transcript.
    @Published private(set) var documentsByFile: [URL: TranscriptDocument] = [:]
    @Published private(set) var isTranscribing = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var progressStage = ""
    /// The setting to turn on before anything can be transcribed. The section shows it with a button.
    @Published var setupProblem: TranscriptSetupError?
    @Published var selectedLanguage = "auto"
    @Published private(set) var selectedTokenIDs: Set<String> = []
    @Published private(set) var selectionAnchorID: String?
    @Published var followPlayhead = true
    @Published private(set) var review: TranscriptReview?
    @Published private(set) var checkedProposalIDs: Set<String> = []
    @Published var minimumPauseSeconds: Double = TranscriptReview.defaultMinimumPauseSeconds
    @Published private(set) var isBuildingReview = false
    @Published private(set) var auditioningProposalID: String?
    @Published private(set) var isSavingFile = false

    private let teardownBag = KeyedTaskBag()
    private var subscriptions: Set<AnyCancellable> = []
    private var contentDigestsByFile: [URL: String] = [:]
    private var reviewSourceDuration: CMTime?
    private var priorAuditionSpeed: Double?
    private var transcribeRunID = UUID()
    private var reviewRunID = UUID()
    private var cacheLoadRunID = UUID()

    private struct ProjectionCacheKey: Equatable {
        let mediaURL: URL
        let digest: String
        let segments: [TimelineSegment]
    }
    private var projectionCache: (key: ProjectionCacheKey, tokens: [ProjectedTranscriptToken])?

    private struct StaleCacheKey: Equatable {
        let reviewBasis: String
        let digest: String
        let timeline: TimelineEdits
        let sourceDuration: CMTime
    }
    private var staleCache: (key: StaleCacheKey, isStale: Bool)?

    private var transcribeTask: Task<Void, Never>? {
        didSet { teardownBag.track("transcribe", task: transcribeTask) }
    }
    private var reviewTask: Task<Void, Never>? {
        didSet { teardownBag.track("review", task: reviewTask) }
    }
    private var cacheLoadTask: Task<Void, Never>? {
        didSet { teardownBag.track("cacheLoad", task: cacheLoadTask) }
    }
    private var auditionTask: Task<Void, Never>? {
        didSet { teardownBag.track("audition", task: auditionTask) }
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        workspace.$selection
            .removeDuplicates()
            .sink { [weak self] url in
                MainActor.assumeIsolated {
                    self?.selectionDidChange(to: url)
                }
            }
            .store(in: &subscriptions)
        if let initial = workspace.selection {
            loadCachedAsync(for: initial)
        }
    }

    deinit {
        teardownBag.cancelAll()
    }

    // MARK: - Current Clip Queries

    var currentVideo: URL? {
        guard let workspace, let url = workspace.selection, GradeEngine.isVideo(url.mediaFile) else { return nil }
        return url
    }

    /// Why the current video can't be transcribed, or nil. Says nothing until the clip has loaded.
    var transcribeDisabledReason: String? {
        guard let workspace, currentVideo != nil, workspace.sourceDurationTime.isNumeric,
              workspace.sourceDurationTime > .zero, !workspace.hasAudioTrack else { return nil }
        return "This video has no audio track, so there is nothing to transcribe."
    }

    var currentDocument: TranscriptDocument? {
        guard let mediaURL = currentVideo?.mediaFile else { return nil }
        return documentsByFile[mediaURL]
    }

    var visibleTokens: [ProjectedTranscriptToken] {
        guard let workspace, let mediaURL = currentVideo?.mediaFile, let document = documentsByFile[mediaURL] else {
            return []
        }
        let digest = contentDigest(for: document, mediaURL: mediaURL)
        let segments = workspace.timelineSegments
        let key = ProjectionCacheKey(mediaURL: mediaURL, digest: digest, segments: segments)
        if let cached = projectionCache, cached.key == key {
            return cached.tokens
        }
        let projected = TranscriptEditor.projectTokens(document: document, segments: segments).filter(\.isVisible)
        projectionCache = (key, projected)
        return projected
    }

    var isReviewStale: Bool {
        guard let workspace, let review, let mediaURL = currentVideo?.mediaFile,
              let document = documentsByFile[mediaURL] else { return false }
        let duration = reviewSourceDuration ?? workspace.sourceDurationTime
        let digest = contentDigest(for: document, mediaURL: mediaURL)
        let key = StaleCacheKey(
            reviewBasis: review.basis,
            digest: digest,
            timeline: workspace.grade.timeline,
            sourceDuration: duration
        )
        if let cached = staleCache, cached.key == key {
            return cached.isStale
        }
        let currentBasis = TranscriptEditor.basisDigest(
            transcriptDigest: digest,
            timeline: workspace.grade.timeline,
            sourceDuration: duration
        )
        let stale = review.basis != currentBasis
        staleCache = (key, stale)
        return stale
    }

    var checkedEnabledProposals: [TranscriptCutProposal] {
        guard let review else { return [] }
        return review.proposals.filter { $0.enabled && checkedProposalIDs.contains($0.id) }
    }

    // MARK: - Selection & Background Cache Hydration

    private func selectionDidChange(to url: URL?) {
        stopAudition()
        cancelTranscription()
        cancelReview()
        clearSelection()
        review = nil
        reviewSourceDuration = nil
        checkedProposalIDs = []
        projectionCache = nil
        staleCache = nil
        cacheLoadTask?.cancel()
        cacheLoadTask = nil
        if let url, GradeEngine.isVideo(url.mediaFile) {
            loadCachedAsync(for: url)
        }
    }

    func loadCachedAsync(for url: URL) {
        let mediaURL = url.mediaFile
        let runID = UUID()
        cacheLoadRunID = runID
        cacheLoadTask?.cancel()
        let existingDigest = documentsByFile[mediaURL]?.sourceFingerprintDigest

        cacheLoadTask = Task { [weak self] in
            let outcome: (fingerprint: String?, document: TranscriptDocument?) = await Task.detached(priority: .userInitiated) {
                let currentFingerprint = TranscriptAnalyzer.fingerprintDigest(for: mediaURL)
                if let existingDigest, currentFingerprint == existingDigest {
                    return (currentFingerprint, nil)
                }
                let cached = TranscriptAnalyzer.cachedDocument(for: mediaURL)
                return (currentFingerprint, cached)
            }.value
            guard !Task.isCancelled, let self, self.cacheLoadRunID == runID else { return }
            if let existingDigest, outcome.fingerprint != existingDigest {
                self.documentsByFile.removeValue(forKey: mediaURL)
                self.contentDigestsByFile.removeValue(forKey: mediaURL)
                self.projectionCache = nil
                self.staleCache = nil
                if self.currentVideo?.mediaFile == mediaURL {
                    self.review = nil
                    self.reviewSourceDuration = nil
                    self.checkedProposalIDs = []
                    self.clearSelection()
                }
            }
            if let loaded = outcome.document, loaded.sourceFingerprintDigest == outcome.fingerprint {
                self.storeLoadedDocument(loaded, for: mediaURL)
            }
        }
    }

    // MARK: - Transcription

    func transcribeCurrent(force: Bool = false) {
        guard let workspace, let url = currentVideo, transcribeDisabledReason == nil else { return }
        let mediaURL = url.mediaFile
        setupProblem = nil
        stopAudition()
        cancelReview()
        review = nil
        reviewSourceDuration = nil
        checkedProposalIDs = []
        clearSelection()

        let runID = UUID()
        transcribeRunID = runID
        transcribeTask?.cancel()
        isTranscribing = true
        progress = 0.02
        progressStage = "Preparing audio"
        let requestedLanguage = selectedLanguage

        transcribeTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
                let result = try await TranscriptAnalyzer.analyze(
                    url: mediaURL,
                    language: requestedLanguage,
                    engine: .apple,
                    force: force,
                    allowAuthorizationPrompt: true,
                    cache: .shared,
                    onProgress: { [weak self] fraction, stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.transcribeRunID == runID, self.isTranscribing else { return }
                            self.progress = fraction
                            self.progressStage = stage
                        }
                    }
                )
                guard !Task.isCancelled, self.transcribeRunID == runID else { return }
                self.isTranscribing = false
                self.progress = 1.0
                self.progressStage = ""
                self.storeLoadedDocument(result.document, for: mediaURL)
                workspace.succeeded(doing: "transcribe this video")
                if let saveError = result.cacheSaveError {
                    workspace.report(FailureText(
                        doing: "save the transcript",
                        unaffected: "You can still edit this transcript while this clip stays open.",
                        reason: saveError
                    ))
                } else {
                    workspace.succeeded(doing: "save the transcript")
                }
                if self.currentVideo?.mediaFile == mediaURL {
                    if !result.document.hasAudio {
                        workspace.status = "This video has no audio track."
                    } else if result.document.tokens.isEmpty {
                        workspace.status = "No speech found in this video."
                    } else {
                        let count = result.document.tokens.count
                        workspace.status = count == 1 ? "Transcribed 1 word." : "Transcribed \(count) words."
                    }
                }
            } catch is CancellationError {
                guard self.transcribeRunID == runID else { return }
                self.isTranscribing = false
                self.progress = 0
                self.progressStage = ""
            } catch {
                guard self.transcribeRunID == runID else { return }
                self.isTranscribing = false
                self.progress = 0
                self.progressStage = ""
                if let setup = error as? TranscriptSetupError {
                    workspace.succeeded(doing: "transcribe this video")
                    self.setupProblem = setup
                } else {
                    workspace.report(error, doing: "transcribe this video", unaffected: "Nothing was changed.")
                }
            }
        }
    }

    func cancelTranscription() {
        transcribeRunID = UUID()
        transcribeTask?.cancel()
        transcribeTask = nil
        isTranscribing = false
        progress = 0
        progressStage = ""
    }

    // MARK: - Word Selection & Direct Removal

    func selectToken(_ tokenID: String, extending: Bool) {
        guard let workspace else { return }
        let tokens = visibleTokens
        guard let clickedIndex = tokens.firstIndex(where: { $0.id == tokenID }) else { return }
        if extending, let anchorID = selectionAnchorID,
           let anchorIndex = tokens.firstIndex(where: { $0.id == anchorID }) {
            let lo = min(anchorIndex, clickedIndex)
            let hi = max(anchorIndex, clickedIndex)
            selectedTokenIDs = Set(tokens[lo...hi].map(\.id))
        } else {
            selectedTokenIDs = [tokenID]
            selectionAnchorID = tokenID
        }
        if let editedStart = tokens[clickedIndex].editedRange?.start.seconds {
            followPlayhead = false
            workspace.scrub(to: editedStart, precise: true)
        }
    }

    func clearSelection() {
        selectedTokenIDs = []
        selectionAnchorID = nil
    }

    func deleteSelectedWords() {
        guard let workspace, let url = currentVideo, let document = currentDocument else { return }
        let tokens = visibleTokens
        let selectedOrdered = tokens.filter { selectedTokenIDs.contains($0.id) }
        guard let first = selectedOrdered.first, let last = selectedOrdered.last else { return }

        stopAudition()
        let runID = UUID()
        reviewRunID = runID
        reviewTask?.cancel()
        isBuildingReview = true
        let timeline = workspace.grade.timeline

        reviewTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
                try TranscriptEditor.requireWholeTake(url)
                let frames = try await workspace.timelineLoad.value {
                    try await VideoFrameTimeline.load(from: url)
                }
                let built = try await TranscriptEditor.buildReview(
                    kind: .selection,
                    document: document,
                    timeline: timeline,
                    frames: frames,
                    fromTokenID: first.id,
                    throughTokenID: last.id
                )
                let clipDuration = await frames.durationTime
                guard !Task.isCancelled, self.reviewRunID == runID, self.currentVideo == url else { return }
                self.isBuildingReview = false
                if !built.proposals.isEmpty,
                   built.proposals.allSatisfy({ $0.enabled && !$0.requiresEstimatedAcknowledgement }) {
                    self.commitReview(
                        built,
                        proposalIDs: built.proposals.map(\.id),
                        acceptEstimated: false,
                        sourceDuration: clipDuration
                    )
                } else {
                    self.review = built
                    self.reviewSourceDuration = clipDuration
                    self.staleCache = nil
                    self.checkedProposalIDs = Set(built.proposals.filter(\.checked).map(\.id))
                }
            } catch is CancellationError {
                guard self.reviewRunID == runID else { return }
                self.isBuildingReview = false
            } catch {
                guard self.reviewRunID == runID else { return }
                self.isBuildingReview = false
                workspace.report(error, doing: "apply transcript cuts", unaffected: "The clip is unchanged.")
            }
        }
    }

    // MARK: - Filler & Pause Review

    func openFillerReview() {
        buildSuggestionReview(kind: .fillers)
    }

    func openPauseReview() {
        buildSuggestionReview(kind: .pauses)
    }

    func refreshReview() {
        guard let review else { return }
        switch review.kind {
        case .fillers:
            buildSuggestionReview(kind: .fillers)
        case .pauses:
            buildSuggestionReview(kind: .pauses)
        case .selection:
            buildSuggestionReview(kind: .selection, fromID: review.fromTokenID, throughID: review.throughTokenID)
        }
    }

    func updateMinimumPause(_ seconds: Double) {
        let clamped = TranscriptReview.clampMinimumPause(seconds)
        guard abs(clamped - minimumPauseSeconds) > 1e-6 else { return }
        minimumPauseSeconds = clamped
        if review?.kind == .pauses {
            buildSuggestionReview(kind: .pauses)
        }
    }

    func toggleProposal(_ id: String) {
        guard let proposal = review?.proposals.first(where: { $0.id == id }), proposal.enabled else { return }
        if checkedProposalIDs.contains(id) {
            checkedProposalIDs.remove(id)
        } else {
            checkedProposalIDs.insert(id)
        }
    }

    func dismissReview() {
        stopAudition()
        cancelReview()
        review = nil
        reviewSourceDuration = nil
        checkedProposalIDs = []
        staleCache = nil
    }

    func applyCheckedProposals() {
        guard let workspace, let review else { return }
        let ids = review.proposals.filter { $0.enabled && checkedProposalIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        commitReview(
            review,
            proposalIDs: ids,
            acceptEstimated: true,
            sourceDuration: reviewSourceDuration ?? workspace.sourceDurationTime
        )
    }

    // MARK: - Caption & Transcript Files

    /// Asks where to save the captions or the words of the edited clip, then writes the file. The panel asks before
    /// replacing one. This only reads the edit, so there is nothing to undo.
    func saveFile(_ format: TranscriptFile) {
        guard let workspace, let url = currentVideo, let document = currentDocument, !isSavingFile else { return }
        let doing = format == .vtt ? "save the captions" : "save the transcript as Markdown"
        do {
            try TranscriptFile.requireCurrent(document, for: url)
            try TranscriptFile.requireSound(workspace.grade.audio)
        } catch {
            workspace.report(error, doing: doing, unaffected: "No file was changed.")
            return
        }
        let timeline = workspace.grade.timeline, audio = workspace.grade.audio
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format.fileExtension)].compactMap { $0 }
        panel.nameFieldStringValue = "\(url.itemStem).\(format.fileExtension)"
        panel.directoryURL = workspace.mainExportDestination ?? url.mediaFile.deletingLastPathComponent()
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        isSavingFile = true
        Task { [weak self, weak workspace] in
            do {
                try await Task.detached(priority: .userInitiated) {
                    let text = try await format.text(for: url, document: document, timeline: timeline, audio: audio)
                    try TranscriptFile.save(text, to: destination, replacing: true)
                }.value
                workspace?.succeeded(doing: doing)
                workspace?.reportWorkflowStatus("Saved \(destination.lastPathComponent).")
            } catch {
                workspace?.report(error, doing: doing, unaffected: "No file was changed.")
            }
            self?.isSavingFile = false
        }
    }

    // MARK: - Auditioning

    func toggleAudition(for proposal: TranscriptCutProposal) {
        if auditioningProposalID == proposal.id {
            stopAudition()
            return
        }
        guard let workspace else { return }
        stopAudition()
        let start = max(0, proposal.editedRange.start.seconds - 0.3)
        let end = min(workspace.duration, proposal.editedRange.end.seconds + 0.3)
        let maxWaitSeconds = max(1.5, (end - start) + 2.0)

        auditioningProposalID = proposal.id
        if workspace.speed != 1.0 {
            priorAuditionSpeed = workspace.speed
            workspace.speed = 1.0
        }
        workspace.scrub(to: start, precise: true)
        if !workspace.playing {
            workspace.togglePlayback()
        }

        let deadline = ContinuousClock.now + .milliseconds(Int((maxWaitSeconds * 1000.0).rounded()))
        auditionTask = Task { [weak self, weak workspace] in
            var sawPlaybackStart = false
            while !Task.isCancelled {
                do {
                    try await Task.sleep(for: .milliseconds(25))
                } catch {
                    return
                }
                guard let self, let workspace, self.auditioningProposalID == proposal.id else { return }
                if workspace.playing {
                    sawPlaybackStart = true
                } else if sawPlaybackStart {
                    self.stopAudition()
                    return
                }
                if workspace.playhead >= end - 0.02 || ContinuousClock.now >= deadline {
                    self.stopAudition()
                    return
                }
            }
        }
    }

    func stopAudition() {
        auditionTask?.cancel()
        auditionTask = nil
        if auditioningProposalID != nil {
            auditioningProposalID = nil
            if let workspace {
                if workspace.playing {
                    workspace.stopTransport()
                }
                if let prior = priorAuditionSpeed {
                    workspace.speed = prior
                    priorAuditionSpeed = nil
                }
            }
        }
    }

    // MARK: - Private Helpers

    private func cancelReview() {
        reviewRunID = UUID()
        reviewTask?.cancel()
        reviewTask = nil
        isBuildingReview = false
    }

    private func storeLoadedDocument(_ document: TranscriptDocument, for mediaURL: URL) {
        documentsByFile[mediaURL] = document
        contentDigestsByFile[mediaURL] = document.contentDigest
        projectionCache = nil
        staleCache = nil
    }

    private func contentDigest(for document: TranscriptDocument, mediaURL: URL) -> String {
        if let cached = contentDigestsByFile[mediaURL] { return cached }
        let digest = document.contentDigest
        contentDigestsByFile[mediaURL] = digest
        return digest
    }

    private func buildSuggestionReview(kind: TranscriptReviewKind, fromID: String? = nil, throughID: String? = nil) {
        guard let workspace, let url = currentVideo, let document = currentDocument else { return }
        stopAudition()
        let runID = UUID()
        reviewRunID = runID
        reviewTask?.cancel()
        isBuildingReview = true
        let timeline = workspace.grade.timeline
        let minPause = minimumPauseSeconds

        reviewTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
                try TranscriptEditor.requireWholeTake(url)
                let frames = try await workspace.timelineLoad.value {
                    try await VideoFrameTimeline.load(from: url)
                }
                let built = try await TranscriptEditor.buildReview(
                    kind: kind,
                    document: document,
                    timeline: timeline,
                    frames: frames,
                    minPause: minPause,
                    fromTokenID: fromID,
                    throughTokenID: throughID
                )
                let clipDuration = await frames.durationTime
                guard !Task.isCancelled, self.reviewRunID == runID, self.currentVideo == url else { return }
                self.isBuildingReview = false
                self.review = built
                self.reviewSourceDuration = clipDuration
                self.staleCache = nil
                self.checkedProposalIDs = Set(built.proposals.filter(\.checked).map(\.id))
            } catch is CancellationError {
                guard self.reviewRunID == runID else { return }
                self.isBuildingReview = false
            } catch {
                guard self.reviewRunID == runID else { return }
                self.isBuildingReview = false
                workspace.report(error, doing: "apply transcript cuts", unaffected: "The clip is unchanged.")
            }
        }
    }

    private func commitReview(
        _ review: TranscriptReview,
        proposalIDs: [String],
        acceptEstimated: Bool,
        sourceDuration: CMTime
    ) {
        guard let workspace, let url = currentVideo, let document = currentDocument else { return }
        let mediaURL = url.mediaFile
        stopAudition()

        // Verify the file on disk has not changed since transcription before cutting.
        guard TranscriptAnalyzer.fingerprintDigest(for: mediaURL) == document.sourceFingerprintDigest else {
            documentsByFile.removeValue(forKey: mediaURL)
            contentDigestsByFile.removeValue(forKey: mediaURL)
            self.review = nil
            reviewSourceDuration = nil
            checkedProposalIDs = []
            projectionCache = nil
            staleCache = nil
            clearSelection()
            workspace.report(
                LuttyError.message("This video changed on disk since it was transcribed. Re-transcribe it before cutting."),
                doing: "apply transcript cuts",
                unaffected: "The clip is unchanged."
            )
            return
        }

        let previousTimeline = workspace.grade.timeline
        do {
            let applied = try TranscriptEditor.apply(
                review: review,
                proposalIDs: proposalIDs,
                acceptEstimated: acceptEstimated,
                document: document,
                timeline: previousTimeline,
                sourceDuration: sourceDuration
            )
            var next = workspace.grade
            next.timeline = applied.timeline
            TimelineEdits.syncShotGrades(&next.shotGrades, from: previousTimeline, to: next.timeline)
            next.keepTimedItemsInStep(from: previousTimeline, sourceDuration: sourceDuration)
            workspace.edit(applied.historyLabel, scope: .timeline, grade: next)
            workspace.selectedTimelineSegment = nil
            clearSelection()
            self.review = nil
            reviewSourceDuration = nil
            checkedProposalIDs = []
            projectionCache = nil
            staleCache = nil
            workspace.reloadTimeline(url, at: applied.firstJoinEditedTime)
            let count = applied.appliedProposalIDs.count
            let cutWord = count == 1 ? "cut" : "cuts"
            let notice = "\(applied.historyLabel) (\(count) \(cutWord)) — ⌘Z restores it."
            workspace.lastCommandNotice = notice
            workspace.status = notice
            workspace.succeeded(doing: "apply transcript cuts")
        } catch {
            workspace.report(error, doing: "apply transcript cuts", unaffected: "The clip is unchanged.")
        }
    }
}
