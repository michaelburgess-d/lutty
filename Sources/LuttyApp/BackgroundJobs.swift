import Foundation
import SwiftUI

struct BackgroundJob: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable {
        case export = "Export"
        case generation = "AI Generation"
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
            case .generation: "sparkles"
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

        /// The tab a finished job's Open button shows. Model downloads open Settings › Models instead, which the
        /// tray handles itself, so the rail's tab switch needs no Settings case.
        var openTarget: OpenTarget? {
            switch self {
            case .export: .export
            case .generation: .generation
            case .photos: .photos
            case .automation: .automation
            case .media: .media
            case .unify: .unify
            case .recording: .recording
            case .composite: .composite
            case .modelDownload: nil
            case .analysis: .media
            }
        }
    }

    /// The tabs a finished job can open.
    enum OpenTarget {
        case export, generation, photos, automation, media, unify, recording, composite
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
}

@MainActor
final class BackgroundJobs: ObservableObject {
    nonisolated static let showJobsRequestedNotification = Notification.Name("LuttyShowBackgroundJobsRequested")

    @Published private(set) var entries: [BackgroundJob] = []
    let dockProgress = DockProgressReporter()
    let longJobNotifier = LongJobNotifier()
    private var cancellations: [UUID: () -> Void] = [:]
    private let recentLimit = 24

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

    /// Clears any unacknowledged Dock failure badge once the user views Jobs or returns to Lutty.
    func acknowledgeFailures() {
        dockProgress.acknowledgeFailures(entries: entries)
    }

    @discardableResult
    func start(_ title: String, kind: BackgroundJob.Kind, detail: String? = nil,
               outputURL: URL? = nil, cancellation: (() -> Void)? = nil) -> UUID {
        let entry = BackgroundJob(title: title, kind: kind, detail: detail,
                                  cancellable: cancellation != nil, outputURL: outputURL)
        entries.insert(entry, at: 0)
        cancellations[entry.id] = cancellation
        longJobNotifier.recordStarted([entry.id])
        dockProgress.sync(entries: entries)
        return entry.id
    }

    func queue(_ jobs: [BackgroundJob], cancel: @escaping (UUID) -> Void) {
        guard !jobs.isEmpty else { return }
        let ids = Set(jobs.map(\.id))
        entries = jobs.map {
            var job = $0
            job.cancellable = true
            return job
        } + entries.filter { !ids.contains($0.id) }
        for id in ids { cancellations[id] = { cancel(id) } }
        longJobNotifier.recordStarted(jobs.compactMap { $0.state.isActive ? $0.id : nil })
        dockProgress.sync(entries: entries)
    }

    func keepRecent(_ jobs: [BackgroundJob]) {
        let active = entries.filter { $0.state.isActive }
        let activeIDs = Set(active.map(\.id))
        var recent = Dictionary(entries.filter { !$0.state.isActive }.map { ($0.id, $0) },
                                uniquingKeysWith: { current, _ in current })
        for var job in jobs where !job.state.isActive && !activeIDs.contains(job.id) {
            if let previous = recent[job.id] { job.recentAt = max(previous.recentAt, job.recentAt) }
            recent[job.id] = job
        }
        let ordered = recent.values.sorted {
            if $0.recentAt == $1.recentAt { return $0.id.uuidString < $1.id.uuidString }
            return $0.recentAt > $1.recentAt
        }
        let updated = retained(active + ordered)
        if updated != entries { entries = updated }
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
        entries = updated
        dockProgress.replaceID(id, with: newID)
        longJobNotifier.replaceID(id, with: newID)
        dockProgress.sync(entries: entries)
    }

    func contains(_ id: UUID) -> Bool { entries.contains { $0.id == id } }

    func run(_ id: UUID, detail: String? = nil) {
        revise(id) {
            guard $0.state == .queued || $0.state == .running else { return }
            $0.state = .running
            $0.detail = detail
            $0.fraction = nil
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
        guard let job = entries.first(where: { $0.id == id }), job.state == .running || job.state == .queued else { return }
        cancellations[id] = action
        revise(id) {
            $0.cancellationLabel = label
            $0.cancellable = true
        }
    }

    func canCancel(_ job: BackgroundJob) -> Bool {
        (job.state == .queued || job.state == .running) && job.cancellable
    }

    func markCancelRequested(_ id: UUID) {
        revise(id) {
            if $0.state.isActive {
                $0.state = .cancelling
                $0.detail = nil
                $0.cancellable = false
            }
        }
        cancellations[id] = nil
    }

    func cancel(_ id: UUID) {
        guard let job = entries.first(where: { $0.id == id }), canCancel(job), let action = cancellations[id] else { return }
        markCancelRequested(id)
        action()
    }

    func finish(_ id: UUID, state: BackgroundJob.State = .completed, detail: String? = nil,
                remaining: URL? = nil, outputURL: URL? = nil) {
        if state == .failed, let detail, let remaining {
            recordRemainingFile(message: detail, url: remaining)
        }
        guard !state.isActive, let index = entries.firstIndex(where: { $0.id == id && $0.state.isActive }) else { return }
        var updated = entries
        var job = updated.remove(at: index)
        job.state = state
        job.detail = detail
        job.fraction = nil
        job.cancellable = false
        job.recentAt = .now
        if state == .completed {
            if let outputURL { job.outputURL = outputURL }
        } else {
            job.outputURL = nil
        }
        let effectiveOutputURL = job.outputURL
        updated.insert(job, at: 0)
        cancellations[id] = nil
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
            if item.state.isActive { return true }
            recent += 1
            return recent <= recentLimit
        }
    }
}
