import Foundation
import LuttyCore
import SwiftUI

/// Category filter pills inside the unified `Activity` centre (Plan 114 / Plan 117).
enum ActivityFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All"
    case active = "Active"
    case exports = "Exports"
    case cloudAI = "Cloud AI"
    case analysis = "Analysis"

    var id: Self { self }
    var title: String { rawValue }

    func matches(_ job: BackgroundJob) -> Bool {
        switch self {
        case .all:
            return true
        case .active:
            return job.state.isInFlight
                || (job.attachment?.isReadyDownload == true)
                || (job.attachment?.isUnresolvedCharge == true)
        case .exports:
            switch job.kind {
            case .export, .unify, .composite, .photos: return true
            default: return false
            }
        case .cloudAI:
            return job.kind == .generation
        case .analysis:
            switch job.kind {
            case .analysis, .modelDownload, .media, .automation, .recording: return true
            default: return false
            }
        }
    }
}

/// Optional typed presentation payload carried by `BackgroundJob` for rich rows in the unified `Activity` centre.
struct ActivityAttachment: Equatable, Sendable {
    var byteSize: Int64? = nil
    var warningCount: Int = 0
    var costLabel: String? = nil
    var resultCount: Int = 0
    var isReadyDownload: Bool = false
    var isUnresolvedCharge: Bool = false
    var canRetry: Bool = false
    var canSaveToPhotos: Bool = false
    var hasCaption: Bool = false
    var secondaryURLs: [URL] = []
    var remainingFileURL: URL? = nil
}

/// Optional contextual row callbacks attached to a job ID inside `BackgroundJobs` (adapter pattern — domain stores stay untouched).
@MainActor
struct ActivityRowActions {
    var onReveal: (() -> Void)? = nil
    var onShare: (() -> Void)? = nil
    var onSaveToPhotos: (() -> Void)? = nil
    var onCopyPath: (() -> Void)? = nil
    var onCopyCaption: (() -> Void)? = nil
    var onRetry: (() -> Void)? = nil
    var onShowRemaining: (() -> Void)? = nil
    var onDownload: (() -> Void)? = nil
    var onPreview: (() -> Void)? = nil
    var onShowInMedia: (() -> Void)? = nil
    var onDismiss: (() -> Void)? = nil
}

struct BackgroundJob: Identifiable, Equatable, Sendable {
    typealias PauseReason = AnalysisScheduler.PauseReason

    enum Kind: String, Sendable {
        case export = "Export"
        case generation = "Cloud AI"
        case photos = "Apple Photos"
        case automation = "Workflows"
        case media = "Media"
        case unify = "Unify"
        /// A Record tab capture in progress (plan 82). It runs until stopped; Stop is its cancellation.
        case recording = "Record"
        /// A Record › Composite export in progress (plan 80).
        case composite = "Composite"
        case modelDownload = "Model Download"
        /// On-device media analysis, such as Cull mode's quality scoring (plan 51, plan 00's `.analysis`).
        case analysis = "Analysis"

        var symbol: String {
            switch self {
            case .export: "square.and.arrow.up"
            case .generation: "cloud"
            case .photos: "photo.on.rectangle"
            case .automation: "play.square.stack"
            case .media: "film"
            case .unify: "film.stack"
            case .recording: "record.circle"
            case .composite: "rectangle.3.group"
            case .modelDownload: "arrow.down.circle"
            case .analysis: "wand.and.stars"
            }
        }

        /// Coarse tab target retained as a compatibility wrapper until callers migrate to `SourceDestination`.
        var openTarget: OpenTarget? {
            defaultSourceDestination.openTarget
        }

        /// Default typed source destination for jobs that did not supply a more specific section/file (`UX-285`).
        var defaultSourceDestination: SourceDestination {
            switch self {
            case .export: .exportQueue
            case .generation: .generation
            case .photos: .photos
            case .automation: .workflowLastRun
            case .media: .media
            case .unify: .unify
            case .recording: .recordCapture
            case .composite: .recordComposite
            case .modelDownload: .models
            case .analysis: .media
            }
        }
    }

    /// Coarse tab targets retained for legacy `WorkspaceView` compatibility.
    enum OpenTarget {
        case export, generation, photos, automation, media, unify, recording, composite
    }

    /// Exact owning tab, section, and optional file for a job's Show action (`UX-285`).
    enum SourceDestination: Equatable, Hashable, Sendable {
        case models
        case workflowLastRun
        case batchApply
        case mediaMoments
        case mediaCull
        case media
        case exportQueue
        case picture(file: URL?, section: String?)
        case unify
        case recordCapture
        case recordComposite
        case generation
        case photos

        /// Human-readable breadcrumb for tooltips and accessibility labels.
        var displayName: String {
            switch self {
            case .models: return "Settings › On-Device Models"
            case .workflowLastRun: return "Workflows › Last Run"
            case .batchApply: return "Batch › Apply"
            case .mediaMoments: return "Media › Moments"
            case .mediaCull: return "Media › Cull"
            case .media: return "Media"
            case .exportQueue: return "Export › Queue"
            case .picture(_, let section):
                guard let section, !section.isEmpty else { return "Styles › Frame" }
                let lowered = section.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if lowered.contains("retouch") || lowered.contains("depth") {
                    return "Styles › TouchUp › \(section)"
                } else if lowered.contains("mask") {
                    return "Styles › Look › \(section)"
                } else {
                    return "Styles › Frame › \(section)"
                }
            case .unify: return "Unify"
            case .recordCapture: return "Record"
            case .recordComposite: return "Record › Composite"
            case .generation: return "Cloud AI"
            case .photos: return "Media"
            }
        }

        /// Coarse tab target fallback for legacy `JobsStatusItem(open:openModels:)` call sites.
        var openTarget: OpenTarget? {
            switch self {
            case .models: nil
            case .workflowLastRun, .batchApply: .automation
            case .mediaMoments, .mediaCull, .media: .media
            case .exportQueue: .export
            case .picture: .media
            case .unify: .unify
            case .recordCapture: .recording
            case .recordComposite: .composite
            case .generation: .generation
            case .photos: .photos
            }
        }

        /// Canonical identifier for CLI JSON output (`ui action jobs` / `jobs status`).
        var cliName: String {
            switch self {
            case .models: "settings.models"
            case .workflowLastRun: "workflows.last-run"
            case .batchApply: "batch.apply"
            case .mediaMoments: "media.moments"
            case .mediaCull: "media.cull"
            case .media: "media"
            case .exportQueue: "export.queue"
            case .picture(_, let section):
                if let section, !section.isEmpty {
                    "picture.\(section.lowercased())"
                } else {
                    "picture"
                }
            case .unify: "unify"
            case .recordCapture: "record.capture"
            case .recordComposite: "record.composite"
            case .generation: "generation"
            case .photos: "photos"
            }
        }
    }

    /// Optional callbacks attached when starting a resumable/pausable job.
    struct PauseControls {
        var onPause: (() -> Void)?
        var onResume: (() -> Void)?
        var onRunNow: (() -> Void)?

        init(
            onPause: (() -> Void)? = nil,
            onResume: (() -> Void)? = nil,
            onRunNow: (() -> Void)? = nil
        ) {
            self.onPause = onPause
            self.onResume = onResume
            self.onRunNow = onRunNow
        }

        var hasAnyHandler: Bool {
            onPause != nil || onResume != nil || onRunNow != nil
        }
    }

    enum State: String, Sendable {
        case queued = "Queued"
        case running = "Running"
        case cancelling = "Cancelling"
        case completed = "Completed"
        case cancelled = "Cancelled"
        case failed = "Failed"
        case paused = "Paused"

        var isActive: Bool { self == .queued || self == .running || self == .cancelling }
        var isPaused: Bool { self == .paused }
        var isInFlight: Bool { isActive || isPaused }
    }

    var id = UUID()
    let title: String
    let kind: Kind
    var state: State = .running
    var detail: String?
    var fraction: Double?
    var cancellationLabel = "Cancel"
    var cancellable = false
    var recentAt: Date = .now
    var outputURL: URL? = nil
    var pauseReason: AnalysisScheduler.PauseReason? = nil
    var scope: String? = nil
    var resumable: Bool = false
    var sourceDestination: SourceDestination? = nil
    var deduplicationKey: String? = nil
    var attachment: ActivityAttachment? = nil

    var resolvedSourceDestination: SourceDestination {
        sourceDestination ?? kind.defaultSourceDestination
    }

    /// Non-empty scope token for the unified `name · scope · progress · actions` row (`UX-285`).
    var resolvedScope: String {
        if let scope = scope?.trimmingCharacters(in: .whitespacesAndNewlines), !scope.isEmpty {
            return scope
        }
        if let name = outputURL?.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        return kind.rawValue
    }

    var progressPercentText: String? {
        guard state == .running || state == .paused,
              let fraction, fraction.isFinite else {
            return nil
        }
        let clamped = min(1.0, max(0.0, fraction))
        return "\(Int((clamped * 100.0).rounded()))%"
    }

    /// Plain-language status line reflecting structured pause reasons (`UX-208`).
    var statusSummaryLine: String {
        let cleanedDetail = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nonEmptyDetail = (cleanedDetail?.isEmpty == false) ? cleanedDetail : nil

        if state == .paused {
            let base = pauseReason?.statusLine ?? State.paused.rawValue
            if let nonEmptyDetail,
               nonEmptyDetail != base,
               nonEmptyDetail != pauseReason?.label {
                return "\(base) · \(nonEmptyDetail)"
            }
            return base
        }

        if let nonEmptyDetail {
            return "\(state.rawValue) · \(nonEmptyDetail)"
        }
        return state.rawValue
    }

    /// Stable key used to coalesce repeated retries of the same job instead of stacking duplicates (`UX-285`).
    var retryMatchKey: String {
        if let explicit = deduplicationKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return "key:\(explicit)"
        }
        let normalizedScope = scope?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return "row:\(kind.rawValue)\0\(title)\0\(normalizedScope)"
    }
}

@MainActor
final class BackgroundJobs: ObservableObject {
    nonisolated static let showJobsRequestedNotification = Notification.Name("LuttyShowBackgroundJobsRequested")
    nonisolated static let filterUserInfoKey = "filter"

    @Published private(set) var entries: [BackgroundJob] = []
    let dockProgress = DockProgressReporter()
    let longJobNotifier = LongJobNotifier()
    private var cancellations: [UUID: () -> Void] = [:]
    private var pauseHandlers: [UUID: () -> Void] = [:]
    private var resumeHandlers: [UUID: () -> Void] = [:]
    private var runNowHandlers: [UUID: () -> Void] = [:]
    private var rowActions: [UUID: ActivityRowActions] = [:]
    private var slottedDelayedJobs: [String: DelayedBackgroundJob] = [:]
    private let recentLimit = 36

    func requestShowActivity(filter: ActivityFilter? = nil) {
        var userInfo: [AnyHashable: Any] = [:]
        if let filter { userInfo[Self.filterUserInfoKey] = filter.rawValue }
        NotificationCenter.default.post(name: Self.showJobsRequestedNotification, object: nil, userInfo: userInfo)
    }

    var readyDownloadCount: Int {
        entries.count(where: { $0.attachment?.isReadyDownload == true })
    }

    func actions(for id: UUID) -> ActivityRowActions? {
        rowActions[id]
    }

    func setActivityAttachment(_ id: UUID, _ attachment: ActivityAttachment?) {
        revise(id) { $0.attachment = attachment }
    }

    func setActivityActions(_ id: UUID, _ actions: ActivityRowActions?) {
        if let actions {
            rowActions[id] = actions
        } else {
            rowActions[id] = nil
        }
    }

    /// Removes completed, failed, or cancelled recent rows matching `filter` without touching active, paused,
    /// ready-to-download, or unresolved-charge jobs.
    func clearFinished(in filter: ActivityFilter = .all) {
        var removedIDs: [UUID] = []
        entries = entries.filter { job in
            let protect = job.state.isInFlight
                || (job.attachment?.isReadyDownload == true)
                || (job.attachment?.isUnresolvedCharge == true)
            if !protect && filter.matches(job) {
                removedIDs.append(job.id)
                return false
            }
            return true
        }
        for id in removedIDs {
            clearHandlers(for: id)
            rowActions[id] = nil
        }
        dockProgress.sync(entries: entries)
    }

    /// Dismisses a single non-active job from the Activity list (invoking any domain `onDismiss` callback).
    func dismiss(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              !entries[index].state.isActive else { return }
        let onDismiss = rowActions[id]?.onDismiss
        entries.remove(at: index)
        clearHandlers(for: id)
        rowActions[id] = nil
        dockProgress.sync(entries: entries)
        onDismiss?()
    }

    struct RemainingFile {
        let message: String
        let url: URL
    }

    // Keep failures from the moment quit is requested, even if their history rows are later trimmed.
    private var quitFiles: [RemainingFile]?

    func beginQuitRequest() { quitFiles = [] }

    func recordRemainingFile(message: String, url: URL) {
        let normalized = url.standardizedFileURL
        if quitFiles?.contains(where: { $0.url == normalized }) == false {
            quitFiles?.append(RemainingFile(message: message, url: normalized))
        }
    }

    func finishQuitRequest() -> [RemainingFile] {
        defer { quitFiles = nil }
        return quitFiles ?? []
    }

    var activeCount: Int { entries.count(where: { $0.state.isActive }) }
    var pausedCount: Int { entries.count(where: { $0.state.isPaused }) }
    var failedCount: Int { entries.count(where: { $0.state == .failed }) }
    var inFlightCount: Int { entries.count(where: { $0.state.isInFlight }) }
    var cancellableInFlightCount: Int { entries.count(where: { canCancel($0) }) }

    /// Clears any unacknowledged Dock failure badge once the user views Jobs or returns to Lutty.
    func acknowledgeFailures() {
        dockProgress.acknowledgeFailures(entries: entries)
    }

    @discardableResult
    func start(
        _ title: String,
        kind: BackgroundJob.Kind,
        detail: String? = nil,
        outputURL: URL? = nil,
        scope: String? = nil,
        resumable: Bool = false,
        sourceDestination: BackgroundJob.SourceDestination? = nil,
        deduplicationKey: String? = nil,
        pauseControls: BackgroundJob.PauseControls? = nil,
        cancellation: (() -> Void)? = nil
    ) -> UUID {
        let isResumable = resumable || (pauseControls?.hasAnyHandler == true)
        var candidate = BackgroundJob(
            title: title,
            kind: kind,
            detail: detail,
            cancellable: cancellation != nil,
            outputURL: outputURL,
            pauseReason: nil,
            scope: scope,
            resumable: isResumable,
            sourceDestination: sourceDestination,
            deduplicationKey: deduplicationKey
        )

        // Coalesce repeated retries (e.g. offline download retries) into the existing row instead of stacking duplicates.
        let matchKey = candidate.retryMatchKey
        if let existingIndex = entries.firstIndex(where: { existing in
            existing.retryMatchKey == matchKey
                && (existing.state == .failed || existing.state == .cancelled || existing.state == .paused)
        }) {
            let existingID = entries[existingIndex].id
            candidate.id = existingID
            clearHandlers(for: existingID)
            entries.remove(at: existingIndex)
            entries.removeAll { existing in
                existing.retryMatchKey == matchKey
                    && (existing.state == .failed || existing.state == .cancelled)
            }
        }

        entries.insert(candidate, at: 0)
        cancellations[candidate.id] = cancellation
        if let pauseControls {
            pauseHandlers[candidate.id] = pauseControls.onPause
            resumeHandlers[candidate.id] = pauseControls.onResume
            runNowHandlers[candidate.id] = pauseControls.onRunNow
        }
        longJobNotifier.recordStarted([candidate.id])
        dockProgress.sync(entries: entries)
        return candidate.id
    }

    /// Schedules a cancellable `@MainActor` action after `delay`, returning the sleep task so callers
    /// can track or cancel it when work finishes early.
    static func scheduleDelayed(
        after delay: Duration = .milliseconds(500),
        action: @escaping @MainActor () -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            action()
        }
    }

    /// Registers a `BackgroundJob` only if work is still running after `delay`.
    /// Calling `finish`/`cancel` or dropping the returned handle before `delay` elapses suppresses
    /// registration; progress and pause updates called beforehand are buffered and applied upon registration.
    func startDelayed(
        after delay: Duration = .milliseconds(500),
        _ title: String,
        kind: BackgroundJob.Kind,
        detail: String? = nil,
        outputURL: URL? = nil,
        scope: String? = nil,
        resumable: Bool = false,
        sourceDestination: BackgroundJob.SourceDestination? = nil,
        deduplicationKey: String? = nil,
        pauseControls: BackgroundJob.PauseControls? = nil,
        slot: String? = nil,
        isStillValid: (() -> Bool)? = nil,
        onRegistered: ((UUID) -> Void)? = nil,
        onCleared: (() -> Void)? = nil,
        cancellation: (() -> Void)? = nil
    ) -> DelayedBackgroundJob {
        if let slot, let previous = slottedDelayedJobs.removeValue(forKey: slot) {
            previous.cancel()
        }
        let handle = DelayedBackgroundJob(
            jobs: self,
            delay: delay,
            title: title,
            kind: kind,
            detail: detail,
            outputURL: outputURL,
            scope: scope,
            resumable: resumable,
            sourceDestination: sourceDestination,
            deduplicationKey: deduplicationKey,
            pauseControls: pauseControls,
            slot: slot,
            isStillValid: isStillValid,
            onRegistered: onRegistered,
            onCleared: onCleared,
            cancellation: cancellation
        )
        if let slot {
            slottedDelayedJobs[slot] = handle
        }
        return handle
    }

    /// Looks up an active slotted delayed job handle owned by this `BackgroundJobs` instance.
    func delayedJob(forSlot slot: String) -> DelayedBackgroundJob? {
        slottedDelayedJobs[slot]
    }

    /// Finishes and clears an active slotted delayed job handle, if present.
    func finishDelayed(
        slot: String,
        state: BackgroundJob.State = .completed,
        detail: String? = nil,
        remaining: URL? = nil,
        outputURL: URL? = nil
    ) {
        if let handle = slottedDelayedJobs.removeValue(forKey: slot) {
            handle.finish(state: state, detail: detail, remaining: remaining, outputURL: outputURL)
        }
    }

    fileprivate func clearDelayedSlot(_ slot: String, ifMatching handle: DelayedBackgroundJob) {
        if slottedDelayedJobs[slot] === handle {
            slottedDelayedJobs.removeValue(forKey: slot)
        }
    }

    func queue(_ jobs: [BackgroundJob], cancel: @escaping (UUID) -> Void) {
        guard !jobs.isEmpty else { return }
        let ids = Set(jobs.map(\.id))
        let incomingMatchKeys = Set(jobs.map(\.retryMatchKey))
        var evictedIDs: [UUID] = []
        let retainedExisting = entries.filter { existing in
            if ids.contains(existing.id) { return false }
            if incomingMatchKeys.contains(existing.retryMatchKey)
                && (existing.state == .failed || existing.state == .cancelled || existing.state == .paused) {
                evictedIDs.append(existing.id)
                return false
            }
            return true
        }
        for evictedID in evictedIDs {
            clearHandlers(for: evictedID)
        }
        entries = jobs.map {
            var job = $0
            job.cancellable = true
            return job
        } + retainedExisting
        for id in ids { cancellations[id] = { cancel(id) } }
        longJobNotifier.recordStarted(jobs.compactMap { $0.state.isActive ? $0.id : nil })
        dockProgress.sync(entries: entries)
    }

    func keepRecent(_ jobs: [BackgroundJob], actionsByID: [UUID: ActivityRowActions] = [:]) {
        let activeOnly = entries.filter { $0.state.isActive }
        let activeIDs = Set(activeOnly.map(\.id))
        var paused = Dictionary(entries.filter { $0.state.isPaused }.map { ($0.id, $0) },
                                uniquingKeysWith: { current, _ in current })
        var recent = Dictionary(entries.filter { !$0.state.isInFlight }.map { ($0.id, $0) },
                                uniquingKeysWith: { current, _ in current })
        for var job in jobs where !activeIDs.contains(job.id) {
            if let actions = actionsByID[job.id] {
                rowActions[job.id] = actions
            }
            if job.state.isPaused {
                recent[job.id] = nil
                paused[job.id] = job
            } else if !job.state.isInFlight {
                paused[job.id] = nil
                if let previous = recent[job.id] { job.recentAt = max(previous.recentAt, job.recentAt) }
                recent[job.id] = job
            }
        }
        let orderedPaused = paused.values.sorted {
            if $0.recentAt == $1.recentAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.recentAt > $1.recentAt
        }
        let orderedRecent = recent.values.sorted {
            if $0.recentAt == $1.recentAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.recentAt > $1.recentAt
        }
        let updated = retained(activeOnly + orderedPaused + orderedRecent)
        if updated != entries {
            entries = updated
            dockProgress.sync(entries: entries)
        }
    }

    func useID(_ newID: UUID, inPlaceOf id: UUID) {
        guard newID != id, let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var job = entries[index]
        job.id = newID
        var updated = entries
        updated.remove(at: index)
        updated.removeAll { $0.id == newID }
        updated.insert(job, at: 0)
        cancellations[newID] = cancellations.removeValue(forKey: id)
        pauseHandlers[newID] = pauseHandlers.removeValue(forKey: id)
        resumeHandlers[newID] = resumeHandlers.removeValue(forKey: id)
        runNowHandlers[newID] = runNowHandlers.removeValue(forKey: id)
        rowActions[newID] = rowActions.removeValue(forKey: id)
        entries = updated
        dockProgress.replaceID(id, with: newID)
        longJobNotifier.replaceID(id, with: newID)
        dockProgress.sync(entries: entries)
    }

    func contains(_ id: UUID) -> Bool { entries.contains { $0.id == id } }

    func run(_ id: UUID, detail: String? = nil) {
        revise(id) {
            guard $0.state == .queued || $0.state == .running || $0.state == .paused else { return }
            let wasPaused = $0.state == .paused
            $0.state = .running
            $0.pauseReason = nil
            $0.detail = detail
            if !wasPaused {
                $0.fraction = nil
            }
        }
    }

    func update(_ id: UUID, detail: String? = nil, completed: Int? = nil, total: Int? = nil) {
        let fraction = completed.flatMap { count in total.flatMap { $0 > 0 ? Double(count) / Double($0) : nil } }
        updateFraction(id, fraction: fraction, detail: detail)
    }

    func updateFraction(_ id: UUID, fraction: Double?, detail: String? = nil, allowDecrease: Bool = false) {
        revise(id) {
            guard $0.state == .running || $0.state == .queued else { return }
            if let detail { $0.detail = detail }
            if $0.state == .running, let fraction, fraction.isFinite {
                let clamped = min(1, max(0, fraction))
                $0.fraction = allowDecrease ? clamped : min(1, max($0.fraction ?? 0, clamped))
            }
        }
    }

    func setCancellation(_ id: UUID, label: String = "Cancel", _ action: @escaping () -> Void) {
        guard let job = entries.first(where: { $0.id == id }),
              job.state == .running || job.state == .queued || job.state == .paused else { return }
        cancellations[id] = action
        revise(id) {
            $0.cancellationLabel = label
            $0.cancellable = true
        }
    }

    func setPauseResumeHandlers(
        _ id: UUID,
        pause: (() -> Void)? = nil,
        resume: (() -> Void)? = nil,
        runNow: (() -> Void)? = nil
    ) {
        guard let job = entries.first(where: { $0.id == id }), job.state.isInFlight else { return }
        if let pause { pauseHandlers[id] = pause }
        if let resume { resumeHandlers[id] = resume }
        if let runNow { runNowHandlers[id] = runNow }
        let hasHandlers = pauseHandlers[id] != nil || resumeHandlers[id] != nil || runNowHandlers[id] != nil
        revise(id) {
            $0.resumable = $0.resumable || hasHandlers
        }
    }

    func canPause(_ job: BackgroundJob) -> Bool {
        (job.state == .running || job.state == .queued) && (job.resumable || pauseHandlers[job.id] != nil)
    }

    func canResume(_ job: BackgroundJob) -> Bool {
        job.state == .paused && (job.resumable || resumeHandlers[job.id] != nil || runNowHandlers[job.id] != nil)
    }

    func canCancel(_ job: BackgroundJob) -> Bool {
        (job.state == .queued || job.state == .running || job.state == .paused) && job.cancellable
    }

    /// State-only update when an external coordinator (e.g. `AnalysisScheduler` or `GenerationWorkspace`) pauses a job.
    func markPaused(
        _ id: UUID,
        reason: AnalysisScheduler.PauseReason,
        detail: String? = nil,
        resumable: Bool? = nil,
        attachment: ActivityAttachment? = nil,
        onResume: (() -> Void)? = nil
    ) {
        if let onResume {
            resumeHandlers[id] = onResume
            runNowHandlers[id] = onResume
        }
        revise(id) {
            guard $0.state == .running || $0.state == .queued || $0.state == .paused else { return }
            $0.state = .paused
            $0.pauseReason = reason
            if let detail { $0.detail = detail }
            if let resumable { $0.resumable = resumable }
            else if onResume != nil { $0.resumable = true }
            if let attachment { $0.attachment = attachment }
        }
    }

    /// State-only update when an external coordinator resumes a paused job.
    func markResumed(_ id: UUID, detail: String? = nil) {
        revise(id) {
            guard $0.state == .paused else { return }
            $0.state = .running
            $0.pauseReason = nil
            if let detail { $0.detail = detail }
        }
    }

    /// Pauses a running or queued job (defaulting to `.userPaused`) and invokes its registered pause handler.
    func pause(_ id: UUID, reason: AnalysisScheduler.PauseReason = .userPaused, detail: String? = nil) {
        guard let job = entries.first(where: { $0.id == id }),
              job.state == .running || job.state == .queued || job.state == .paused else {
            return
        }
        let wasPaused = job.state == .paused
        revise(id) {
            $0.state = .paused
            $0.pauseReason = reason
            if let detail { $0.detail = detail }
        }
        if !wasPaused {
            pauseHandlers[id]?()
        }
    }

    /// Resumes a paused job, invoking its resume handler (or runNow fallback).
    func resume(_ id: UUID) {
        guard let job = entries.first(where: { $0.id == id }), job.state == .paused else { return }
        revise(id) {
            $0.state = .running
            $0.pauseReason = nil
        }
        longJobNotifier.recordStarted([id])
        if let action = resumeHandlers[id] ?? runNowHandlers[id] {
            action()
        }
    }

    /// Runs a paused job immediately, overriding any system hold (Low Power Mode, thermal, playback) or user pause.
    func runNow(_ id: UUID) {
        guard let job = entries.first(where: { $0.id == id }), job.state == .paused else { return }
        revise(id) {
            $0.state = .running
            $0.pauseReason = nil
        }
        longJobNotifier.recordStarted([id])
        if let action = runNowHandlers[id] ?? resumeHandlers[id] {
            action()
        }
    }

    /// Runs all currently paused jobs (or only those waiting on `reason`) immediately.
    func runAllPausedNow(reason: AnalysisScheduler.PauseReason? = nil) {
        let ids = entries.compactMap { job -> UUID? in
            guard job.state == .paused else { return nil }
            if let reason, job.pauseReason != reason { return nil }
            return job.id
        }
        for id in ids {
            runNow(id)
        }
    }

    func markCancelRequested(_ id: UUID) {
        revise(id) {
            if $0.state.isInFlight {
                $0.state = .cancelling
                $0.pauseReason = nil
                $0.detail = nil
                $0.cancellable = false
                $0.resumable = false
            }
        }
        clearHandlers(for: id)
    }

    func cancel(_ id: UUID) {
        guard let job = entries.first(where: { $0.id == id }), canCancel(job), let action = cancellations[id] else { return }
        markCancelRequested(id)
        action()
    }

    /// Cancels every active or paused cancellable job (`UX-285`).
    func cancelAll() {
        let ids = entries.compactMap { canCancel($0) ? $0.id : nil }
        for id in ids {
            cancel(id)
        }
    }

    /// Surfaces persisted paused/interrupted model downloads on relaunch so the user can resume from saved bytes (`UX-285`).
    func restorePausedDownloads(
        from resumes: [PersistedDownloadResume],
        onResume: @escaping (PersistedDownloadResume) -> Void,
        onCancel: @escaping (PersistedDownloadResume) -> Void
    ) {
        var insertedAny = false
        for resume in resumes where resume.hasSavedProgress {
            let dedupKey = "model-download:\(resume.key)"
            if entries.contains(where: { $0.deduplicationKey == dedupKey && $0.state.isInFlight }) {
                continue
            }
            let title = resume.displayTitle ?? resume.modelID ?? resume.url.lastPathComponent
            let detail: String
            if let fraction = resume.fraction {
                detail = "Resume Download · \(Int((fraction * 100.0).rounded()))% saved"
            } else {
                detail = "Resume Download"
            }
            let job = BackgroundJob(
                title: title,
                kind: .modelDownload,
                state: .paused,
                detail: detail,
                fraction: resume.fraction,
                cancellationLabel: "Cancel",
                cancellable: true,
                recentAt: resume.savedAt,
                outputURL: nil,
                pauseReason: .userPaused,
                scope: resume.modelID ?? "On-Device Models",
                resumable: true,
                sourceDestination: .models,
                deduplicationKey: dedupKey
            )
            entries.insert(job, at: 0)
            resumeHandlers[job.id] = { onResume(resume) }
            runNowHandlers[job.id] = { onResume(resume) }
            cancellations[job.id] = { onCancel(resume) }
            insertedAny = true
        }
        if insertedAny {
            dockProgress.sync(entries: entries)
        }
    }

    func finish(_ id: UUID, state: BackgroundJob.State = .completed, detail: String? = nil,
                remaining: URL? = nil, outputURL: URL? = nil,
                attachment: ActivityAttachment? = nil, actions: ActivityRowActions? = nil) {
        if state == .failed, let detail, let remaining {
            recordRemainingFile(message: detail, url: remaining)
        }
        guard !state.isInFlight,
              let index = entries.firstIndex(where: { $0.id == id && $0.state.isInFlight }) else { return }
        var updated = entries
        var job = updated.remove(at: index)
        job.state = state
        job.pauseReason = nil
        job.detail = detail
        job.fraction = nil
        job.cancellable = false
        job.resumable = false
        job.recentAt = .now
        if let attachment { job.attachment = attachment }
        if state == .completed {
            if let outputURL { job.outputURL = outputURL }
        } else {
            job.outputURL = nil
        }
        let effectiveOutputURL = job.outputURL
        updated.insert(job, at: 0)
        clearHandlers(for: id)
        if let actions { rowActions[id] = actions }
        entries = retained(updated)
        if state == .failed {
            dockProgress.recordFailure(entries: entries)
        } else {
            dockProgress.sync(entries: entries)
        }
        longJobNotifier.recordFinished(
            job: job,
            state: state,
            detail: detail,
            outputURL: effectiveOutputURL,
            remainingActiveCount: activeCount
        )
    }

    private func clearHandlers(for id: UUID) {
        cancellations[id] = nil
        pauseHandlers[id] = nil
        resumeHandlers[id] = nil
        runNowHandlers[id] = nil
    }

    private func revise(_ id: UUID, updating: (inout BackgroundJob) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        var modified = entries[index]
        updating(&modified)
        if modified != entries[index] {
            entries[index] = modified
            dockProgress.sync(entries: entries)
        }
    }

    private func retained(_ items: [BackgroundJob]) -> [BackgroundJob] {
        var recent = 0
        return items.filter { item in
            if item.state.isInFlight { return true }
            recent += 1
            return recent <= recentLimit
        }
    }
}

/// Handle returned by `BackgroundJobs.startDelayed(...)`.
/// Buffers progress and pause state before the delay threshold elapses, suppresses registration if finished or
/// cancelled early, and forwards all updates/completion to the live `BackgroundJob` once registered.
@MainActor
final class DelayedBackgroundJob {
    private weak var jobs: BackgroundJobs?
    private let delayBag = KeyedTaskBag()
    private let title: String
    private let kind: BackgroundJob.Kind
    private let initialDetail: String?
    private let outputURL: URL?
    private let scope: String?
    private let resumable: Bool
    private let sourceDestination: BackgroundJob.SourceDestination?
    private let deduplicationKey: String?
    private let pauseControls: BackgroundJob.PauseControls?
    private let slot: String?
    private let isStillValid: (() -> Bool)?
    private let onRegistered: ((UUID) -> Void)?
    private let onCleared: (() -> Void)?
    private let cancellation: (() -> Void)?

    private var pendingDetail: String?
    private var pendingFraction: Double?
    private var pendingAllowDecrease = false
    private var pendingPauseReason: AnalysisScheduler.PauseReason?
    private var pendingPauseDetail: String?

    private(set) var jobID: UUID?
    private(set) var isFinished = false

    fileprivate init(
        jobs: BackgroundJobs,
        delay: Duration,
        title: String,
        kind: BackgroundJob.Kind,
        detail: String?,
        outputURL: URL?,
        scope: String?,
        resumable: Bool,
        sourceDestination: BackgroundJob.SourceDestination?,
        deduplicationKey: String?,
        pauseControls: BackgroundJob.PauseControls?,
        slot: String?,
        isStillValid: (() -> Bool)?,
        onRegistered: ((UUID) -> Void)?,
        onCleared: (() -> Void)?,
        cancellation: (() -> Void)?
    ) {
        self.jobs = jobs
        self.title = title
        self.kind = kind
        self.initialDetail = detail
        self.outputURL = outputURL
        self.scope = scope
        self.resumable = resumable
        self.sourceDestination = sourceDestination
        self.deduplicationKey = deduplicationKey
        self.pauseControls = pauseControls
        self.slot = slot
        self.isStillValid = isStillValid
        self.onRegistered = onRegistered
        self.onCleared = onCleared
        self.cancellation = cancellation

        let task = BackgroundJobs.scheduleDelayed(after: delay) { [weak self] in
            self?.registerIfNeeded()
        }
        delayBag.replace("delay", task: task)
    }

    deinit {
        delayBag.cancelAll()
    }

    func update(detail: String? = nil, completed: Int? = nil, total: Int? = nil) {
        let fraction = completed.flatMap { count in total.flatMap { $0 > 0 ? Double(count) / Double($0) : nil } }
        updateFraction(fraction, detail: detail)
    }

    func updateFraction(_ fraction: Double?, detail: String? = nil, allowDecrease: Bool = false) {
        guard !isFinished else { return }
        if let detail { pendingDetail = detail }
        if let fraction, fraction.isFinite {
            let clamped = min(1, max(0, fraction))
            pendingFraction = allowDecrease ? clamped : min(1, max(pendingFraction ?? 0, clamped))
            pendingAllowDecrease = allowDecrease
        }
        if let jobID {
            jobs?.updateFraction(jobID, fraction: fraction, detail: detail, allowDecrease: allowDecrease)
        }
    }

    func markPaused(reason: AnalysisScheduler.PauseReason, detail: String? = nil) {
        guard !isFinished else { return }
        pendingPauseReason = reason
        if let detail {
            pendingPauseDetail = detail
            pendingDetail = detail
        }
        if let jobID {
            jobs?.markPaused(jobID, reason: reason, detail: detail)
        }
    }

    func markResumed(detail: String? = nil) {
        guard !isFinished else { return }
        pendingPauseReason = nil
        pendingPauseDetail = nil
        if let detail { pendingDetail = detail }
        if let jobID {
            jobs?.markResumed(jobID, detail: detail)
        }
    }

    func finish(
        state: BackgroundJob.State = .completed,
        detail: String? = nil,
        remaining: URL? = nil,
        outputURL: URL? = nil
    ) {
        guard !isFinished else { return }
        isFinished = true
        delayBag.cancelAll()
        let registeredID = jobID
        jobID = nil
        if let slot, let jobs {
            jobs.clearDelayedSlot(slot, ifMatching: self)
        }
        if let registeredID {
            jobs?.finish(registeredID, state: state, detail: detail, remaining: remaining, outputURL: outputURL)
        }
        onCleared?()
    }

    func cancel(detail: String? = nil) {
        finish(state: .cancelled, detail: detail)
    }

    private func registerIfNeeded() {
        delayBag.track("delay", task: nil)
        guard !isFinished, jobID == nil, let jobs else { return }
        if let isStillValid, !isStillValid() {
            isFinished = true
            if let slot {
                jobs.clearDelayedSlot(slot, ifMatching: self)
            }
            onCleared?()
            return
        }
        let resolvedDetail = pendingDetail ?? initialDetail
        let id = jobs.start(
            title,
            kind: kind,
            detail: resolvedDetail,
            outputURL: outputURL,
            scope: scope,
            resumable: resumable,
            sourceDestination: sourceDestination,
            deduplicationKey: deduplicationKey,
            pauseControls: pauseControls,
            cancellation: cancellation
        )
        jobID = id
        if let fraction = pendingFraction {
            jobs.updateFraction(id, fraction: fraction, detail: pendingDetail, allowDecrease: pendingAllowDecrease)
        }
        if let reason = pendingPauseReason {
            jobs.markPaused(id, reason: reason, detail: pendingPauseDetail)
        }
        onRegistered?(id)
    }
}
