import Combine
import CoreMedia
import Foundation
import LuttyCore
import LuttyDesignSystem

/// Observable transcript state, on-device transcription, word selection, and filler/pause cut review
/// for the current video clip in `TextPanel` (Plan 20).
@MainActor
final class TranscriptController: ObservableObject {
    private weak var workspace: Workspace?

    @Published private(set) var documentsByFile: [URL: TranscriptDocument] = [:]
    @Published private(set) var isTranscribing = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var progressStage = ""
    @Published var selectedLanguage = "auto"
    @Published private(set) var selectedTokenIDs: Set<String> = []
    @Published private(set) var selectionAnchorID: String?
    @Published var followPlayhead = true
    @Published private(set) var review: TranscriptReview?
    @Published private(set) var checkedProposalIDs: Set<String> = []
    @Published var minimumPauseSeconds: Double = TranscriptReview.defaultMinimumPauseSeconds
    @Published private(set) var isBuildingReview = false
    @Published private(set) var auditioningProposalID: String?

    private let teardownBag = KeyedTaskBag()
    private var subscriptions: Set<AnyCancellable> = []
    private var transcribeTask: Task<Void, Never>? {
        didSet { teardownBag.track("transcribe", task: transcribeTask) }
    }
    private var reviewTask: Task<Void, Never>? {
        didSet { teardownBag.track("review", task: reviewTask) }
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
            loadCached(for: initial)
        }
    }

    deinit {
        teardownBag.cancelAll()
    }

    // MARK: - Current Clip Queries

    var currentVideo: URL? {
        guard let workspace, let url = workspace.selection, GradeEngine.isVideo(url) else { return nil }
        return url
    }

    var currentDocument: TranscriptDocument? {
        guard let url = currentVideo else { return nil }
        return documentsByFile[url]
    }

    var visibleTokens: [ProjectedTranscriptToken] {
        guard let workspace, let document = currentDocument else { return [] }
        return TranscriptEditor.projectTokens(document: document, segments: workspace.timelineSegments)
            .filter(\.isVisible)
    }

    var isReviewStale: Bool {
        guard let workspace, let review, let document = currentDocument else { return false }
        let currentBasis = TranscriptEditor.basisDigest(
            document: document,
            timeline: workspace.grade.timeline,
            sourceDuration: workspace.sourceDurationTime
        )
        return review.basis != currentBasis
    }

    var checkedEnabledProposals: [TranscriptCutProposal] {
        guard let review else { return [] }
        return review.proposals.filter { $0.enabled && checkedProposalIDs.contains($0.id) }
    }

    func activeTokenID(at editedSeconds: Double, in tokens: [ProjectedTranscriptToken]) -> String? {
        guard editedSeconds.isFinite, !tokens.isEmpty else { return nil }
        for item in tokens {
            guard let range = item.editedRange else { continue }
            if editedSeconds >= range.start.seconds - 0.02 && editedSeconds < range.end.seconds + 0.02 {
                return item.id
            }
        }
        return nil
    }

    // MARK: - Selection & Cache Hydration

    private func selectionDidChange(to url: URL?) {
        stopAudition()
        cancelTranscription()
        reviewTask?.cancel()
        reviewTask = nil
        isBuildingReview = false
        clearSelection()
        review = nil
        checkedProposalIDs = []
        if let url, GradeEngine.isVideo(url) {
            loadCached(for: url)
        }
    }

    func loadCached(for url: URL) {
        if documentsByFile[url] != nil { return }
        if let cached = TranscriptAnalyzer.cachedDocument(for: url) {
            documentsByFile[url] = cached
        }
    }

    // MARK: - Transcription

    func transcribeCurrent(force: Bool = false) {
        guard let workspace, let url = currentVideo else { return }
        stopAudition()
        review = nil
        checkedProposalIDs = []
        clearSelection()
        transcribeTask?.cancel()
        isTranscribing = true
        progress = 0.02
        progressStage = "Preparing audio"
        let requestedLanguage = selectedLanguage

        transcribeTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
                let result = try await TranscriptAnalyzer.analyze(
                    url: url,
                    language: requestedLanguage,
                    engine: .apple,
                    force: force,
                    allowAuthorizationPrompt: true,
                    cache: .shared,
                    onProgress: { [weak self] fraction, stage in
                        Task { @MainActor [weak self] in
                            guard let self, self.isTranscribing else { return }
                            self.progress = fraction
                            self.progressStage = stage
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                self.isTranscribing = false
                self.progress = 1.0
                self.progressStage = ""
                self.documentsByFile[url] = result.document
                workspace.succeeded(doing: "transcribe this video")
                if !result.document.hasAudio {
                    workspace.status = "This video has no audio track."
                } else if result.document.tokens.isEmpty {
                    workspace.status = "No speech found in this video."
                } else {
                    let count = result.document.tokens.count
                    workspace.status = count == 1 ? "Transcribed 1 word." : "Transcribed \(count) words."
                }
            } catch is CancellationError {
                self.isTranscribing = false
                self.progress = 0
                self.progressStage = ""
            } catch {
                self.isTranscribing = false
                self.progress = 0
                self.progressStage = ""
                workspace.report(error, doing: "transcribe this video", unaffected: "Nothing was changed.")
            }
        }
    }

    func cancelTranscription() {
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
        reviewTask?.cancel()
        isBuildingReview = true
        let timeline = workspace.grade.timeline

        reviewTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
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
                guard !Task.isCancelled, self.currentVideo == url else { return }
                self.isBuildingReview = false
                if built.proposals.count == 1,
                   let proposal = built.proposals.first,
                   proposal.enabled,
                   !proposal.requiresEstimatedAcknowledgement {
                    self.commitReview(built, proposalIDs: [proposal.id], acceptEstimated: false)
                } else {
                    self.review = built
                    self.checkedProposalIDs = Set(built.proposals.filter(\.checked).map(\.id))
                }
            } catch is CancellationError {
                self.isBuildingReview = false
            } catch {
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
        reviewTask?.cancel()
        reviewTask = nil
        isBuildingReview = false
        review = nil
        checkedProposalIDs = []
    }

    func applyCheckedProposals() {
        guard let review else { return }
        let ids = review.proposals.filter { $0.enabled && checkedProposalIDs.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }
        // In the interactive review list the user has inspected and checked the rows explicitly.
        commitReview(review, proposalIDs: ids, acceptEstimated: true)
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
        let length = max(0.15, end - start)
        auditioningProposalID = proposal.id
        workspace.scrub(to: start, precise: true)
        if !workspace.playing {
            workspace.togglePlayback()
        }
        auditionTask = Task { [weak self, weak workspace] in
            do {
                try await Task.sleep(for: .milliseconds(Int((length * 1000.0).rounded())))
            } catch {
                return
            }
            guard let self, let workspace else { return }
            if self.auditioningProposalID == proposal.id {
                if workspace.playing {
                    workspace.stopTransport()
                }
                self.auditioningProposalID = nil
            }
        }
    }

    func stopAudition() {
        auditionTask?.cancel()
        auditionTask = nil
        if auditioningProposalID != nil {
            auditioningProposalID = nil
            if let workspace, workspace.playing {
                workspace.stopTransport()
            }
        }
    }

    // MARK: - Private Helpers

    private func buildSuggestionReview(kind: TranscriptReviewKind, fromID: String? = nil, throughID: String? = nil) {
        guard let workspace, let url = currentVideo, let document = currentDocument else { return }
        stopAudition()
        reviewTask?.cancel()
        isBuildingReview = true
        let timeline = workspace.grade.timeline
        let minPause = minimumPauseSeconds

        reviewTask = Task { [weak self, weak workspace] in
            guard let self, let workspace else { return }
            do {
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
                guard !Task.isCancelled, self.currentVideo == url else { return }
                self.isBuildingReview = false
                self.review = built
                self.checkedProposalIDs = Set(built.proposals.filter(\.checked).map(\.id))
            } catch is CancellationError {
                self.isBuildingReview = false
            } catch {
                self.isBuildingReview = false
                workspace.report(error, doing: "apply transcript cuts", unaffected: "The clip is unchanged.")
            }
        }
    }

    private func commitReview(_ review: TranscriptReview, proposalIDs: [String], acceptEstimated: Bool) {
        guard let workspace, let url = currentVideo, let document = currentDocument else { return }
        stopAudition()
        let previousTimeline = workspace.grade.timeline
        let sourceDuration = workspace.sourceDurationTime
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
            checkedProposalIDs = []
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
