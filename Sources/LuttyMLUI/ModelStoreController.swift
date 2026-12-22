import Foundation
import LuttyCore
import Network
import SwiftUI
import LuttyDesignSystem
import LuttyAppServices

// Plan 00 stage 5: the app's view of `ModelStore`. One controller per workspace (`Workspace.models`) keeps a row per
// manifest model, runs downloads as Swift tasks mirrored in the Jobs tray, and tells the inline download controls
// and Settings › Models what to draw. Progress reaches the main actor at most four times a second, and only views
// that observe this controller redraw for it; the editor canvas never does.

/// A download that is queued or running.
package struct ModelDownloadActivity: Equatable {
    package enum Phase: Equatable {
        case queued, preparing, downloading, verifying, optimising, cancelling
    }

    package var phase: Phase
    package var bytesDownloaded: Int64 = 0
    package var totalBytes: Int64
    /// Nil until the rate settles, a few seconds into the download.
    package var secondsLeft: Double?
    /// Queued behind a download that is running, rather than about to start.
    package var behindAnother = false

    package var fraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(bytesDownloaded) / Double(totalBytes)))
    }

    /// The caption under the progress bar, such as "Downloading 42 / 94 MB · 11 s left".
    package var caption: String {
        switch phase {
        case .queued: behindAnother ? "Queued · Starts after the current download" : "Queued"
        case .preparing: "Preparing download…"
        case .downloading:
            "Downloading " + ModelFormat.progress(bytesDownloaded, of: totalBytes)
                + (secondsLeft.map { " · " + ModelFormat.timeLeft($0) } ?? "")
        case .verifying: "Verifying checksum…"
        case .optimising: "Optimising for this Mac…"
        case .cancelling: "Cancelling…"
        }
    }

    package init(
        phase: Phase,
        bytesDownloaded: Int64 = 0,
        totalBytes: Int64,
        secondsLeft: Double? = nil,
        behindAnother: Bool = false
    ) {
        self.phase = phase
        self.bytesDownloaded = bytesDownloaded
        self.totalBytes = totalBytes
        self.secondsLeft = secondsLeft
        self.behindAnother = behindAnother
    }
}

/// Why the last download of a model stopped.
package enum ModelDownloadFailure: Equatable {
    case offline
    case lowDisk(required: Int64, available: Int64)
    case unsupported(String)
    case failed(String)
}

/// The one state a download control draws for a model.
package enum ModelAvailability: Equatable {
    /// Not checked yet.
    case unknown
    /// Installed, bundled or provided by macOS: the feature runs now.
    case ready
    /// Downloadable and not installed. Partial bytes resume on the next download.
    case missing(partialBytes: Int64)
    case needsRepair(String)
    /// A bundled or macOS model this Mac cannot use.
    case unavailable(String)
    case unsupported(String)
    case active(ModelDownloadActivity)
    case offline
    case lowDisk(required: Int64, available: Int64)
    case failed(String, partialBytes: Int64)
}

/// What `ModelStore` and the system report for one model, plus a download's progress or failure.
package struct ModelRowState: Equatable {
    package var status: ModelStatus = .notInstalled
    /// Bundled and macOS models: whether this Mac can use them.
    package var available = false
    package var unsupportedReason: String?
    package var installedBytes: Int64 = 0
    package var bundledBytes: Int64 = 0
    package var activity: ModelDownloadActivity?
    package var failure: ModelDownloadFailure?
    /// Why Verify Installed rejected the installed copy. Kept across refreshes, since `ModelStore.status` checks
    /// only the layout; a reinstall or Remove clears it. The model then shows Repair.
    package var verificationFailure: String?
    /// The last Remove's error, shown in Settings until the next Remove or download.
    package var removeError: String?
    /// True when the manifest ships a newer version than the installed copy (`UX-216`, `UX-284`).
    package var updateAvailable = false

    package var partialBytes: Int64 {
        if case .partial(let bytes) = status { return bytes }
        return 0
    }

    package init(
        status: ModelStatus = .notInstalled,
        available: Bool = false,
        unsupportedReason: String? = nil,
        installedBytes: Int64 = 0,
        bundledBytes: Int64 = 0,
        activity: ModelDownloadActivity? = nil,
        failure: ModelDownloadFailure? = nil,
        verificationFailure: String? = nil,
        removeError: String? = nil,
        updateAvailable: Bool = false
    ) {
        self.status = status
        self.available = available
        self.unsupportedReason = unsupportedReason
        self.installedBytes = installedBytes
        self.bundledBytes = bundledBytes
        self.activity = activity
        self.failure = failure
        self.verificationFailure = verificationFailure
        self.removeError = removeError
        self.updateAvailable = updateAvailable
    }
}

/// Size and time text for the model controls.
package enum ModelFormat {
    /// "94.1 MB", "2.8 MB", "1.12 GB".
    package static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, count), countStyle: .file)
    }

    /// "42 / 94 MB": both counts in the total's unit.
    package static func progress(_ done: Int64, of total: Int64) -> String {
        let (scale, unit, digits): (Double, String, Int) = switch total {
        case 1_000_000_000...: (1e9, "GB", 2)
        case 1_000_000...: (1e6, "MB", 0)
        default: (1e3, "KB", 0)
        }
        let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(digits))
        let done = (Double(min(max(0, done), total)) / scale).formatted(style)
        return "\(done) / \((Double(total) / scale).formatted(style)) \(unit)"
    }

    /// "11 s left", "3 min left".
    package static func timeLeft(_ seconds: Double) -> String {
        let seconds = max(1, seconds.rounded(.up))
        return seconds < 90 ? "\(Int(seconds)) s left" : "\(Int((seconds / 60).rounded(.up))) min left"
    }

    /// "Smart Masks, Depth Effects" from manifest feature ids.
    package static func features(_ ids: [String]) -> String {
        ids.map { id in
            switch id {
            case "smart-masks": "Smart Masks"
            case "depth-effects": "Depth Effects"
            case "denoise": "Voice Denoise"
            case "auto-frame": "Auto Frame"
            case "voice-isolation": "Voice Isolation"
            default: id.split(separator: "-").map(\.capitalized).joined(separator: " ")
            }
        }.joined(separator: ", ")
    }

    /// "v2.1" from "2.1-apple-883f578" or "v0.2-22-g70f1d25".
    package static func version(_ raw: String) -> String {
        let head = raw.split(separator: "-").first.map(String.init) ?? raw
        return "v" + (head.hasPrefix("v") ? String(head.dropFirst()) : head)
    }
}

extension ModelDescriptor {
    /// The name before any parenthesised model name: "Subject Masks" for "Subject Masks (SAM 2.1 Small)".
    package var shortName: String {
        displayName.split(separator: " (").first.map(String.init) ?? displayName
    }

    package var license: License? {
        switch delivery {
        case .bundled(let resource): resource.license
        case .download(let package): package.license
        case .system: nil
        }
    }

    package var downloadPackage: DownloadPackage? {
        if case .download(let package) = delivery { return package }
        return nil
    }

    /// The size a person sees: the download, the bundled weights, or nil for macOS frameworks.
    package var sizeBytes: Int64? {
        switch delivery {
        case .bundled(let resource): Int64(resource.byteCount)
        case .download(let package): package.downloadBytes
        case .system: nil
        }
    }

    package var version: String? {
        switch delivery {
        case .bundled(let resource): resource.version
        case .download(let package): package.version
        case .system: nil
        }
    }

    /// "Requires macOS 14.0 on Apple silicon." for the unsupported state.
    package var requirement: String {
        guard let package = downloadPackage else { return "Not available on this Mac." }
        return package.requiresAppleSilicon ? "Requires macOS \(package.minMacOS) on Apple silicon."
            : "Requires macOS \(package.minMacOS) or newer."
    }
}

@MainActor
package final class ModelStoreController: ObservableObject {
    /// A request to show the acknowledgements, scrolled to a model's notice when it names one.
    package struct AcknowledgementsRequest: Identifiable, Equatable {
        package let id = UUID()
        package let modelID: String?
        package init(modelID: String?) { self.modelID = modelID }
    }

    @Published package private(set) var rows: [String: ModelRowState] = [:]
    @Published package private(set) var isOffline = ModelStore.defaultIsOffline()
    @Published package private(set) var totalInstalledBytes: Int64 = 0
    @Published package private(set) var totalBundledBytes: Int64 = 0
    @Published package private(set) var totalPartialBytes: Int64 = 0
    /// Interrupted installs and removals awaiting cleanup.
    @Published package private(set) var totalStagingBytes: Int64 = 0
    @Published package private(set) var verifying = false
    /// Verify Installed's result line, nil until it runs.
    @Published package private(set) var verificationSummary: String?
    /// Free space on the models volume, nil until measured.
    @Published package private(set) var availableVolumeBytes: Int64?
    /// Live analysis cache usage for the combined Storage summary (`UX-216`, `UX-284`).
    @Published package private(set) var analysisCacheBytes: Int64 = 0
    @Published package private(set) var analysisCacheEntries: Int = 0
    @Published package private(set) var analysisCacheAvailable = true
    @Published package private(set) var refreshing = false
    /// Set while the acknowledgements sheet should show.
    @Published package var acknowledgements: AcknowledgementsRequest?
    /// Raised by `requestModelsSettings()`; Settings opens its Models section and clears it.
    @Published package var settingsRequested = false

    /// Opens Settings › Models (the workspace sets it). Nil hides the inline prompt's Settings link.
    package var openSettings: (() -> Void)?

    package let models: [ModelDescriptor]
    private let store: ModelStore
    private var jobs: BackgroundJobs
    private var active: [String: ActiveDownload] = [:]
    /// Jobs rows kept in `.paused` state after a user pause or relaunch restore, reused on Resume.
    private var pausedJobIDs: [String: UUID] = [:]
    /// Download All's remaining models, in order. Only one runs at a time.
    private var bulkQueue: [String] = []
    private var bulkWorker: Task<Void, Never>?
    private var refreshed = false
    /// The refresh in flight, so concurrent callers share one snapshot.
    private var refreshTask: (id: UUID, task: Task<Void, Never>)?
    /// Bumped on every row change, per model, so a snapshot taken before a change never overwrites it.
    private var rowEpochs: [String: Int] = [:]
    private var builtInChecked = false
    private var prunedBundledDownloads = false
    private final class PathMonitorHandle: @unchecked Sendable {
        let monitor: NWPathMonitor
        init(_ monitor: NWPathMonitor) { self.monitor = monitor }
        deinit { monitor.cancel() }
    }

    private var pathMonitor: PathMonitorHandle?

    private struct ActiveDownload {
        var jobID: UUID? = nil
        let token = UUID()
        var task: Task<Void, Never>?
        var completions: [(token: UUID, run: @MainActor () -> Void)] = []
        var rateStart: (date: Date, bytes: Int64)?
        var pausing = false
    }

    package init(store: ModelStore = .shared, jobs: BackgroundJobs, models: [ModelDescriptor] = ModelManifest.models) {
        self.store = store
        self.jobs = jobs
        self.models = models
        restorePausedDownloads()
    }

    /// Re-attaches `jobs` and restores any persisted paused downloads into the Jobs tray (`UX-208`, `UX-285`).
    package func attach(jobs: BackgroundJobs) {
        self.jobs = jobs
        restorePausedDownloads()
    }

    /// Surfaces downloads paused before quit as `"Resume Download"` rows in the Jobs tray (`UX-208`, `UX-285`).
    package func restorePausedDownloads() {
        let resumes = store.savedResumes().filter { resume in
            guard resume.hasSavedProgress else { return false }
            if let modelID = resume.modelID, active[modelID] != nil {
                return false
            }
            return true
        }
        guard !resumes.isEmpty else { return }
        jobs.restorePausedDownloads(
            from: resumes,
            onResume: { [weak self] resume in
                self?.resumePersistedDownload(resume)
            },
            onCancel: { [weak self] resume in
                self?.cancelPersistedDownload(resume)
            }
        )
        for resume in resumes {
            guard let modelID = resume.modelID else { continue }
            let dedupKey = "model-download:\(resume.key)"
            if let restoredJob = jobs.entries.first(where: { $0.deduplicationKey == dedupKey && $0.state == .paused }) {
                pausedJobIDs[modelID] = restoredJob.id
            }
        }
    }

    private func resumePersistedDownload(_ resume: PersistedDownloadResume) {
        let dedupKey = "model-download:\(resume.key)"
        let existingJobID = jobs.entries.first(where: { $0.deduplicationKey == dedupKey && $0.state.isInFlight })?.id
        guard let modelID = resume.modelID else {
            if let existingJobID {
                jobs.finish(existingJobID, state: .failed, detail: "Unknown model for saved download.")
            }
            store.clearSavedResume(forKey: resume.key)
            return
        }
        if let existingJobID {
            pausedJobIDs[modelID] = existingJobID
        }
        _ = retry(modelID)
    }

    private func cancelPersistedDownload(_ resume: PersistedDownloadResume) {
        store.clearSavedResume(forKey: resume.key)
        if let modelID = resume.modelID {
            pausedJobIDs[modelID] = nil
        }
        let dedupKey = "model-download:\(resume.key)"
        if let existingJobID = jobs.entries.first(where: { $0.deduplicationKey == dedupKey && $0.state.isInFlight })?.id {
            jobs.finish(existingJobID, state: .cancelled, detail: "Download cancelled")
        }
    }

    // MARK: Reading

    package func descriptor(_ id: String) -> ModelDescriptor? { models.first { $0.id == id } }

    package func isBundled(_ id: String) -> Bool {
        guard let model = descriptor(id) else { return false }
        if case .bundled = model.delivery { return true }
        if case .bundled = rows[id]?.status { return true }
        return false
    }

    package func availability(_ id: String) -> ModelAvailability {
        guard let model = descriptor(id) else { return .unavailable("Unknown model ‘\(id)’.") }
        guard let row = rows[id] else { return .unknown }
        if let activity = row.activity { return .active(activity) }
        guard model.downloadPackage != nil else {
            return row.available ? .ready : .unavailable(Self.unavailableReason(model))
        }
        if let reason = row.unsupportedReason { return .unsupported(reason) }
        if let reason = row.verificationFailure {
            if case .bundled = row.status {
                return .unavailable("The bundled model files failed verification: \(reason)")
            }
            return .needsRepair(reason)
        }
        if case .bundled = row.status { return .ready }
        if case .installed = row.status { return .ready }
        switch row.failure {
        case .offline: return .offline
        case .lowDisk(let required, let available): return .lowDisk(required: required, available: available)
        case .unsupported(let reason): return .unsupported(reason)
        case .failed(let message): return .failed(message, partialBytes: row.partialBytes)
        case nil: break
        }
        if isOffline { return .offline }
        if case .corrupt(let reason) = row.status { return .needsRepair(reason) }
        return .missing(partialBytes: row.partialBytes)
    }

    package func isReady(_ id: String) -> Bool { availability(id) == .ready }

    /// Whether an installed downloadable model has a newer manifest version available (`UX-216`, `UX-284`).
    package func hasUpdateAvailable(for descriptor: ModelDescriptor) -> Bool {
        guard descriptor.downloadPackage != nil, !isBundled(descriptor.id), let row = rows[descriptor.id] else {
            return false
        }
        if row.updateAvailable { return true }
        if case .installed(let installedVersion) = row.status,
           let manifestVersion = descriptor.version,
           !installedVersion.isEmpty,
           installedVersion != manifestVersion {
            return true
        }
        return false
    }

    package func isActive(_ id: String) -> Bool { active[id] != nil }

    package var hasActiveDownloads: Bool { !active.isEmpty }

    /// Downloadable models this Mac supports that are neither bundled, installed nor downloading.
    package var downloadAllCandidates: [ModelDescriptor] {
        models.filter { model in
            guard model.downloadPackage != nil, let row = rows[model.id], row.unsupportedReason == nil,
                  active[model.id] == nil else { return false }
            if case .bundled = row.status { return false }
            if case .installed = row.status, row.verificationFailure == nil { return false }
            return true
        }
    }

    /// What Download All still has to fetch, less bytes already on disk from earlier partial downloads.
    package var downloadAllBytes: Int64 {
        downloadAllCandidates.reduce(0) { total, model in
            total + max(0, (model.sizeBytes ?? 0) - (rows[model.id]?.partialBytes ?? 0))
        }
    }

    // MARK: Refreshing

    /// Refreshes once per launch, for controls that only need to know whether a model is ready.
    package func refreshIfNeeded() async {
        guard !refreshed else { return }
        await refresh()
    }

    /// Returns availability for `modelID`, running a single coalesced `refresh()` first when not yet probed.
    package func ensureAvailability(modelID: String) async -> ModelAvailability {
        let current = availability(modelID)
        guard current == .unknown else { return current }
        await refresh()
        return availability(modelID)
    }

    /// Reads every model's status, disk usage and free space from the store, off the main actor. A refresh in
    /// flight is joined rather than repeated.
    package func refresh() async {
        if let running = refreshTask {
            await running.task.value
            return
        }
        let id = UUID()
        let task = Task { await performRefresh() }
        refreshTask = (id, task)
        await task.value
        if refreshTask?.id == id { refreshTask = nil }
    }

    private func performRefresh() async {
        startMonitoringPath()
        refreshing = true
        defer { refreshing = false }
        let checkBuiltIn = !builtInChecked
        let shouldPruneBundled = !prunedBundledDownloads
        let epochs = rowEpochs
        let snapshot = await Self.snapshot(
            store: store,
            models: models,
            checkBuiltIn: checkBuiltIn,
            pruneBundledDownloads: shouldPruneBundled
        )
        refreshed = true
        builtInChecked = true
        if snapshot.ranBundledPrune { prunedBundledDownloads = true }
        var updated = rows
        var changedSince = false
        for (id, entry) in snapshot.entries {
            // A row that changed while the snapshot was read, such as a download that just installed, keeps its
            // newer state; only the built-in check, which nothing else writes, still applies.
            if rowEpochs[id, default: 0] != epochs[id, default: 0] {
                changedSince = true
                if let available = entry.available { updated[id, default: ModelRowState()].available = available }
                continue
            }
            var row = updated[id] ?? ModelRowState()
            if let status = entry.status { row.status = status }
            if let available = entry.available { row.available = available }
            if entry.status != nil { row.unsupportedReason = entry.unsupportedReason }
            row.installedBytes = entry.installedBytes
            row.bundledBytes = entry.bundledBytes
            row.updateAvailable = entry.updateAvailable
            if case .installed = row.status, !row.updateAvailable { row.failure = nil }
            if case .bundled = row.status {
                row.failure = nil
                row.removeError = nil
            }
            updated[id] = row
        }
        if updated != rows { rows = updated }
        // Totals from an outdated snapshot wait for the per-model refresh that follows the change.
        guard !changedSince else { return }
        totalInstalledBytes = snapshot.installedBytes
        totalBundledBytes = snapshot.bundledBytes
        totalPartialBytes = snapshot.partialBytes
        totalStagingBytes = snapshot.stagingBytes
        availableVolumeBytes = snapshot.freeBytes
        analysisCacheBytes = snapshot.analysisCacheBytes
        analysisCacheEntries = snapshot.analysisCacheEntries
        analysisCacheAvailable = snapshot.analysisCacheAvailable
    }

    /// Re-reads analysis cache statistics off the main actor after a clear or settings change (`UX-284`).
    package func refreshAnalysisCacheStats() async {
        let result = await Task.detached(priority: .utility) { () -> (bytes: Int64, entries: Int, available: Bool) in
            guard let cache = AnalysisCache.shared else { return (0, 0, false) }
            if let stats = try? cache.stats() {
                return (stats.bytes, stats.entries, true)
            }
            return (0, 0, true)
        }.value
        analysisCacheBytes = result.bytes
        analysisCacheEntries = result.entries
        analysisCacheAvailable = result.available
    }

    private struct Snapshot: Sendable {
        struct Entry: Sendable {
            var status: ModelStatus?
            var available: Bool?
            var unsupportedReason: String?
            var installedBytes: Int64 = 0
            var bundledBytes: Int64 = 0
            var updateAvailable = false
        }

        var entries: [String: Entry] = [:]
        var installedBytes: Int64 = 0
        var bundledBytes: Int64 = 0
        var partialBytes: Int64 = 0
        var stagingBytes: Int64 = 0
        var freeBytes: Int64?
        var analysisCacheBytes: Int64 = 0
        var analysisCacheEntries: Int = 0
        var analysisCacheAvailable = true
        var ranBundledPrune = false
    }

    private nonisolated static func snapshot(
        store: ModelStore,
        models: [ModelDescriptor],
        checkBuiltIn: Bool,
        pruneBundledDownloads: Bool
    ) async -> Snapshot {
        var snapshot = Snapshot()
        var hasBundledCoreML = false
        for model in models {
            var entry = Snapshot.Entry()
            if model.downloadPackage != nil {
                let status = await store.status(for: model.id)
                entry.status = status
                if case .bundled = status { hasBundledCoreML = true }
                let support = await store.platformSupport(for: model.id)
                entry.unsupportedReason = support.supported ? nil : (support.reason ?? "Unsupported on this Mac.")
                entry.updateAvailable = await store.hasUpdateAvailable(for: model.id)
            } else if checkBuiltIn {
                // Bundled weights are hashed here, once per launch; macOS frameworks are probed.
                entry.available = ModelInventory.isAvailable(model)
                entry.installedBytes = model.sizeBytes ?? 0
            } else {
                entry.installedBytes = model.sizeBytes ?? 0
            }
            snapshot.entries[model.id] = entry
        }
        if pruneBundledDownloads && hasBundledCoreML {
            _ = await store.pruneRedundantBundledDownloads()
            snapshot.ranBundledPrune = true
        }
        let usage = await store.diskUsage()
        let usageByID = Dictionary(uniqueKeysWithValues: usage.entries.map { ($0.modelID, $0) })
        for model in models where model.downloadPackage != nil {
            if var entry = snapshot.entries[model.id], let u = usageByID[model.id] {
                entry.installedBytes = u.installedBytes
                entry.bundledBytes = u.bundledBytes
                snapshot.entries[model.id] = entry
            }
        }
        snapshot.installedBytes = usage.totalInstalledBytes
        snapshot.bundledBytes = usage.totalBundledBytes
        snapshot.partialBytes = usage.totalPartialBytes
        snapshot.stagingBytes = usage.totalStagingBytes
        snapshot.freeBytes = try? await store.availableDiskSpace()
        if let cache = AnalysisCache.shared {
            snapshot.analysisCacheAvailable = true
            if let stats = try? cache.stats() {
                snapshot.analysisCacheBytes = stats.bytes
                snapshot.analysisCacheEntries = stats.entries
            }
        } else {
            snapshot.analysisCacheAvailable = false
        }
        return snapshot
    }

    private func refresh(_ id: String) async {
        guard let model = descriptor(id), model.downloadPackage != nil else { return }
        let store = self.store
        let epoch = rowEpochs[id, default: 0]
        let status = await store.status(for: id)
        let bytes = await store.installedBytes(for: id)
        let bundled = await store.bundledBytes(for: id)
        let updateAvailable = await store.hasUpdateAvailable(for: id)
        let usage = await store.diskUsage()
        let freeBytes = try? await store.availableDiskSpace()
        if rowEpochs[id, default: 0] == epoch {
            update(id) {
                $0.status = status
                $0.installedBytes = bytes
                $0.bundledBytes = bundled
                $0.updateAvailable = updateAvailable
                if case .installed = status, !updateAvailable { $0.failure = nil }
                if case .bundled = status {
                    $0.failure = nil
                    $0.removeError = nil
                }
            }
        }
        totalInstalledBytes = usage.totalInstalledBytes
        totalBundledBytes = usage.totalBundledBytes
        totalPartialBytes = usage.totalPartialBytes
        totalStagingBytes = usage.totalStagingBytes
        availableVolumeBytes = freeBytes
    }

    private func startMonitoringPath() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        let forcedOffline = ModelStore.defaultIsOffline()
        monitor.pathUpdateHandler = { [weak self] path in
            let offline = forcedOffline || path.status != .satisfied
            Task { @MainActor [weak self] in
                guard let self, self.isOffline != offline else { return }
                self.isOffline = offline
                // Coming back online clears offline failures, so the prompts offer Download again.
                if !offline {
                    for (id, row) in self.rows where row.failure == .offline { self.update(id) { $0.failure = nil } }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "Lutty.ModelStoreController.path", qos: .utility))
        pathMonitor = PathMonitorHandle(monitor)
    }

    // MARK: Downloads

    /// Downloads and installs a model, or joins its download in progress.
    ///
    /// `completion` runs on the main actor once the model installs, so a feature can run the action that asked for
    /// it. It never runs after a failure or a cancel, nor when a cancel arrives after the install committed. The
    /// returned token lets the caller withdraw it with `cancelCompletion(_:)`, as the inline prompt does when it
    /// leaves the screen. The feature action must still re-check its target (the selected asset, tab or layer),
    /// since the person may have moved on while the model downloaded. A ready model runs `completion` at once and
    /// returns nil.
    ///
    /// Offline, unsupported and low-disk checks run first, so a download that cannot start shows its state in the
    /// row without adding a failed Jobs entry.
    @discardableResult
    package func download(_ id: String, completion: (@MainActor () -> Void)? = nil) -> UUID? {
        guard let model = descriptor(id), let package = model.downloadPackage else {
            if isReady(id) { completion?() }
            return nil
        }
        let token = UUID()
        if var download = active[id] {
            if let completion { download.completions.append((token, completion)) }
            active[id] = download
            // Downloading a model Download All queued starts it now.
            if download.task == nil {
                bulkQueue.removeAll { $0 == id }
                begin(id)
            }
            return completion == nil ? nil : token
        }
        if isReady(id) && !hasUpdateAvailable(for: model) {
            completion?()
            return nil
        }
        if let failure = preflightFailure(id, package: package) {
            update(id) {
                $0.failure = failure
                $0.removeError = nil
            }
            return nil
        }
        let reusedJobID: UUID? = {
            if let candidate = pausedJobIDs.removeValue(forKey: id),
               jobs.entries.contains(where: { $0.id == candidate && $0.state.isInFlight }) {
                return candidate
            }
            return jobs.entries.first(where: {
                $0.kind == .modelDownload
                    && $0.state == .paused
                    && ($0.deduplicationKey == "model-download:\(id)" || $0.scope == id)
            })?.id
        }()
        active[id] = ActiveDownload(jobID: reusedJobID, completions: completion.map { [(token, $0)] } ?? [])
        begin(id)
        return completion == nil ? nil : token
    }

    /// Withdraws a completion passed to `download` or `retry`. The download itself carries on.
    package func cancelCompletion(_ token: UUID) {
        for (id, var download) in active where download.completions.contains(where: { $0.token == token }) {
            download.completions.removeAll { $0.token == token }
            active[id] = download
        }
    }

    /// Why a download cannot start now, checked before it gets a Jobs row. The store repeats these checks.
    private func preflightFailure(_ id: String, package: ModelDescriptor.DownloadPackage) -> ModelDownloadFailure? {
        if let reason = rows[id]?.unsupportedReason { return .unsupported(reason) }
        if isOffline { return .offline }
        return nil
    }

    /// Downloads and installs a newer manifest version for an installed model (`UX-216`, `UX-284`).
    @discardableResult
    package func updateModel(_ id: String, completion: (@MainActor () -> Void)? = nil) -> UUID? {
        download(id, completion: completion)
    }

    /// Clears the last failure and downloads again; partial bytes resume.
    @discardableResult
    package func retry(_ id: String, completion: (@MainActor () -> Void)? = nil) -> UUID? {
        update(id) { $0.failure = nil }
        return download(id, completion: completion)
    }

    /// Clears a failure without downloading, as an inline prompt's Cancel does.
    package func dismissFailure(_ id: String) {
        update(id) { $0.failure = nil }
    }

    package func dismissRemoveError(_ id: String) {
        update(id) { $0.removeError = nil }
    }

    /// Queues every supported model that is not installed, one download at a time, each with its own Jobs row.
    package func downloadAll() {
        let ids = downloadAllCandidates.map(\.id)
        guard !ids.isEmpty else { return }
        var queued: [BackgroundJob] = []
        let running = active.values.contains { $0.task != nil }
        for (index, id) in ids.enumerated() {
            guard let model = descriptor(id) else { continue }
            pausedJobIDs[id] = nil
            let job = BackgroundJob(
                title: model.displayName,
                kind: .modelDownload,
                state: .queued,
                detail: "Waiting for the current download",
                scope: model.displayName,
                resumable: true,
                sourceDestination: .models,
                deduplicationKey: "model-download:\(model.id)"
            )
            queued.append(job)
            active[id] = ActiveDownload(jobID: job.id)
            update(id) {
                $0.failure = nil
                $0.activity = ModelDownloadActivity(phase: .queued, totalBytes: model.sizeBytes ?? 0,
                                                    behindAnother: running || index > 0)
            }
        }
        jobs.queue(queued) { [weak self] jobID in
            guard let self, let id = self.active.first(where: { $0.value.jobID == jobID })?.key else { return }
            self.jobCancelled(id)
        }
        for (id, job) in zip(ids, queued) {
            jobs.setPauseResumeHandlers(
                job.id,
                pause: { [weak self] in self?.pauseDownload(id) },
                resume: { [weak self] in self?.resumeDownload(id) },
                runNow: { [weak self] in self?.resumeDownload(id) }
            )
        }
        bulkQueue += ids
        guard bulkWorker == nil else { return }
        bulkWorker = Task { [weak self] in
            while let self, let next = self.nextQueued() {
                self.begin(next)
                await self.active[next]?.task?.value
            }
            self?.bulkWorker = nil
        }
    }

    private func nextQueued() -> String? {
        while !bulkQueue.isEmpty {
            let id = bulkQueue.removeFirst()
            if let download = active[id], download.task == nil { return id }
        }
        return nil
    }

    /// Pauses an active or queued download, persisting `URLSessionDownloadTask` resume data / partial progress.
    package func pauseDownload(_ id: String) {
        guard var download = active[id] else { return }
        download.pausing = true
        active[id] = download
        if let jobID = download.jobID {
            pausedJobIDs[id] = jobID
            jobs.markPaused(jobID, reason: .userPaused, detail: "Saving download progress…")
        }
        if download.task != nil {
            let store = self.store
            let token = download.token
            Task { [weak self] in
                let persisted = await store.pauseDownload(modelID: id)
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if persisted == nil, let current = self.active[id], current.token == token {
                        current.task?.cancel()
                    }
                }
            }
        } else {
            bulkQueue.removeAll { $0 == id }
            active[id] = nil
            update(id) { $0.activity = nil }
            if let jobID = download.jobID {
                configurePausedJobHandlers(jobID: jobID, modelID: id)
                jobs.markPaused(jobID, reason: .userPaused, detail: "Resume Download")
            }
        }
    }

    /// Resumes a paused model download from persisted resume data or partial bytes on disk.
    package func resumeDownload(_ id: String) {
        _ = retry(id)
    }

    /// Pauses all in-flight downloads for app quit, persisting resume data to disk and awaiting cleanup up to `timeout`.
    package func pauseAllDownloadsAndWait(timeout: Duration = .seconds(2)) async {
        let tasks = active.values.compactMap(\.task) + (bulkWorker.map { [$0] } ?? [])
        bulkQueue.removeAll()
        for id in Array(active.keys) {
            if var download = active[id] {
                download.pausing = true
                active[id] = download
                if download.task == nil {
                    active[id] = nil
                    update(id) { $0.activity = nil }
                }
            }
        }
        _ = await store.pauseAllDownloads()
        for download in active.values {
            download.task?.cancel()
        }
        bulkWorker?.cancel()
        await waitForTasks(tasks, timeout: timeout)
    }

    private func pauseControls(for id: String) -> BackgroundJob.PauseControls {
        BackgroundJob.PauseControls(
            onPause: { [weak self] in self?.pauseDownload(id) },
            onResume: { [weak self] in self?.resumeDownload(id) },
            onRunNow: { [weak self] in self?.resumeDownload(id) }
        )
    }

    private func configurePausedJobHandlers(jobID: UUID, modelID id: String) {
        jobs.setPauseResumeHandlers(
            jobID,
            pause: { [weak self] in self?.pauseDownload(id) },
            resume: { [weak self] in self?.resumeDownload(id) },
            runNow: { [weak self] in self?.resumeDownload(id) }
        )
        jobs.setCancellation(jobID) { [weak self] in
            self?.cancelPausedDownload(id, jobID: jobID)
        }
    }

    private func cancelPausedDownload(_ id: String, jobID: UUID) {
        pausedJobIDs[id] = nil
        store.clearSavedResumes(forModelID: id)
        jobs.finish(jobID, state: .cancelled, detail: "Download cancelled")
    }

    /// Cancels a download, or takes a queued one off Download All's queue. Partial bytes stay on disk.
    package func cancel(_ id: String) {
        guard let download = active[id] else { return }
        if let jobID = download.jobID {
            jobs.markCancelRequested(jobID)
        }
        stop(id)
    }

    /// Cancels every download and empties Download All's queue.
    package func cancelAll() {
        let ids = Array(active.keys)
        bulkQueue.removeAll()
        for id in ids { cancel(id) }
    }

    /// Cancels every active download and awaits task cleanup up to `timeout` before app termination.
    package func cancelAllAndWait(timeout: Duration = .seconds(2)) async {
        let tasks = active.values.compactMap(\.task) + (bulkWorker.map { [$0] } ?? [])
        cancelAll()
        await waitForTasks(tasks, timeout: timeout)
    }

    private func waitForTasks(_ tasks: [Task<Void, Never>], timeout: Duration) async {
        guard !tasks.isEmpty else { return }

        @MainActor
        final class CompletionLatch {
            private var continuation: CheckedContinuation<Void, Never>?
            var onFinish: (() -> Void)?

            init(_ continuation: CheckedContinuation<Void, Never>) {
                self.continuation = continuation
            }

            func finish() {
                guard let continuation else { return }
                self.continuation = nil
                onFinish?()
                onFinish = nil
                continuation.resume()
            }
        }

        await withCheckedContinuation { continuation in
            let latch = CompletionLatch(continuation)
            let waiterTask = Task { @MainActor in
                for task in tasks {
                    await task.value
                }
                latch.finish()
            }
            let timeoutTask = Task { @MainActor in
                try? await Task.sleep(for: timeout)
                latch.finish()
            }
            latch.onFinish = {
                waiterTask.cancel()
                timeoutTask.cancel()
            }
        }
    }

    /// The Jobs tray's Cancel, which has already marked the row as cancelling.
    private func jobCancelled(_ id: String) {
        stop(id)
    }

    private func stop(_ id: String) {
        guard let download = active[id] else { return }
        if let task = download.task {
            update(id) { $0.activity?.phase = .cancelling }
            task.cancel()
        } else {
            bulkQueue.removeAll { $0 == id }
            active[id] = nil
            if let jobID = download.jobID {
                jobs.finish(jobID, state: .cancelled, detail: "Removed from the queue")
            }
            update(id) { $0.activity = nil }
        }
    }

    private func begin(_ id: String) {
        guard var download = active[id], download.task == nil, let model = descriptor(id) else { return }
        if let jobID = download.jobID {
            jobs.run(jobID, detail: "Preparing download…")
            jobs.setCancellation(jobID) { [weak self] in self?.jobCancelled(id) }
            jobs.setPauseResumeHandlers(
                jobID,
                pause: { [weak self] in self?.pauseDownload(id) },
                resume: { [weak self] in self?.resumeDownload(id) },
                runNow: { [weak self] in self?.resumeDownload(id) }
            )
        }
        update(id) {
            $0.failure = nil
            $0.activity = ModelDownloadActivity(phase: .preparing, totalBytes: model.sizeBytes ?? 0)
        }
        let token = download.token
        download.task = Task { [weak self] in await self?.install(id, token: token) }
        active[id] = download
    }

    private func install(_ id: String, token: UUID) async {
        guard let model = descriptor(id), let package = model.downloadPackage else { return }
        if isOffline {
            finish(id, token: token, failure: .offline)
            return
        }
        let free = try? await store.availableDiskSpace()
        if Task.isCancelled {
            if active[id]?.token == token && active[id]?.pausing == true {
                finishPaused(id, token: token)
            } else {
                finishCancelled(id, token: token)
            }
            return
        }
        if let free {
            availableVolumeBytes = free
            let partialBytes = await store.partialBytes(for: id)
            if Task.isCancelled {
                if active[id]?.token == token && active[id]?.pausing == true {
                    finishPaused(id, token: token)
                } else {
                    finishCancelled(id, token: token)
                }
                return
            }
            let required = ModelStore.requiredDiskSpace(
                for: package.downloadBytes,
                alreadyDownloadedBytes: partialBytes
            )
            if free < required {
                finish(id, token: token, failure: .lowDisk(required: required, available: free))
                return
            }
        }
        if var download = active[id], download.token == token, download.jobID == nil {
            let jobID = jobs.start(
                model.displayName,
                kind: .modelDownload,
                detail: "Preparing download…",
                scope: model.displayName,
                resumable: true,
                sourceDestination: .models,
                deduplicationKey: "model-download:\(model.id)",
                pauseControls: pauseControls(for: id),
                cancellation: { [weak self] in self?.jobCancelled(id) }
            )
            download.jobID = jobID
            active[id] = download
        }
        let (stream, continuation) = AsyncStream.makeStream(of: ModelInstallProgress.self,
                                                            bufferingPolicy: .bufferingNewest(1))
        // Applies the newest progress, then waits 250 ms: at most four updates a second.
        let pump = Task { [weak self] in
            for await progress in stream {
                self?.apply(progress, id: id, token: token)
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        do {
            let result = try await store.install(id, progress: { continuation.yield($0) })
            continuation.finish()
            pump.cancel()
            // A cancel that arrived after the install committed leaves the model installed, but the action that
            // asked for it no longer runs.
            finishInstalled(id, token: token, bytes: result.installedBytes, runCompletions: !Task.isCancelled)
        } catch {
            continuation.finish()
            pump.cancel()
            if active[id]?.token == token && active[id]?.pausing == true {
                finishPaused(id, token: token)
            } else if Task.isCancelled || error is CancellationError {
                finishCancelled(id, token: token)
            } else {
                finish(id, token: token, failure: failure(for: error, model: model))
            }
        }
    }

    private func apply(_ progress: ModelInstallProgress, id: String, token: UUID) {
        guard var download = active[id], download.token == token else { return }
        let phase: ModelDownloadActivity.Phase = switch progress.stage {
        case .preflight: .preparing
        case .downloading: .downloading
        case .verifying: .verifying
        case .assembling, .compiling, .installing: .optimising
        }
        var secondsLeft: Double?
        if phase == .downloading {
            let now = Date()
            if let start = download.rateStart {
                let elapsed = now.timeIntervalSince(start.date)
                let done = progress.bytesDownloaded - start.bytes
                if elapsed >= 3, done > 0 {
                    secondsLeft = (Double(progress.totalBytes - progress.bytesDownloaded) / (Double(done) / elapsed)).rounded()
                }
            } else {
                // Starts at the bytes already on disk, so a resumed download's rate counts only new bytes.
                download.rateStart = (now, progress.bytesDownloaded)
                active[id] = download
            }
        }
        let activity = ModelDownloadActivity(phase: phase, bytesDownloaded: progress.bytesDownloaded,
                                             totalBytes: progress.totalBytes, secondsLeft: secondsLeft)
        update(id) {
            // A cancel in progress keeps saying so until the task ends.
            if $0.activity?.phase != .cancelling { $0.activity = activity }
        }
        guard rows[id]?.activity?.phase != .cancelling else { return }
        if let jobID = download.jobID {
            jobs.updateFraction(jobID, fraction: phase == .downloading ? activity.fraction : nil,
                                detail: activity.caption)
        }
    }

    private func finishInstalled(_ id: String, token: UUID, bytes: Int64, runCompletions: Bool) {
        guard let download = active[id], download.token == token else { return }
        active[id] = nil
        pausedJobIDs[id] = nil
        if let jobID = download.jobID {
            jobs.finish(jobID, detail: "Installed · \(ModelFormat.bytes(bytes))"
                        + (runCompletions ? "" : " · Finished before the cancel arrived"))
        }
        update(id) {
            $0.activity = nil
            $0.failure = nil
            $0.verificationFailure = nil
            $0.removeError = nil
            $0.updateAvailable = false
            $0.status = .installed(version: descriptor(id)?.version ?? "")
            $0.installedBytes = bytes
        }
        if runCompletions {
            for completion in download.completions { completion.run() }
        }
        Task { await refresh(id) }
    }

    private func finishPaused(_ id: String, token: UUID) {
        guard let download = active[id], download.token == token else { return }
        active[id] = nil
        let savedBytes = rows[id]?.activity?.bytesDownloaded ?? 0
        let totalBytes = descriptor(id)?.sizeBytes ?? 0
        update(id) { $0.activity = nil }
        if let jobID = download.jobID {
            pausedJobIDs[id] = jobID
            let detail: String
            if savedBytes > 0 && totalBytes > 0 {
                let pct = Int((min(1.0, max(0.0, Double(savedBytes) / Double(totalBytes))) * 100.0).rounded())
                detail = "Resume Download · \(pct)% saved"
            } else {
                detail = "Resume Download"
            }
            configurePausedJobHandlers(jobID: jobID, modelID: id)
            jobs.markPaused(jobID, reason: .userPaused, detail: detail)
        }
        Task { await refresh(id) }
    }

    private func finishCancelled(_ id: String, token: UUID) {
        guard let download = active[id], download.token == token else { return }
        active[id] = nil
        pausedJobIDs[id] = nil
        if let jobID = download.jobID {
            jobs.finish(jobID, state: .cancelled, detail: "Download resumes where it stopped")
        }
        update(id) { $0.activity = nil }
        Task { await refresh(id) }
    }

    private func finish(_ id: String, token: UUID, failure: ModelDownloadFailure) {
        guard let download = active[id], download.token == token else { return }
        active[id] = nil
        pausedJobIDs[id] = nil
        if let jobID = download.jobID {
            jobs.finish(jobID, state: .failed, detail: Self.message(for: failure, model: descriptor(id)))
        }
        update(id) {
            $0.activity = nil
            $0.failure = failure
        }
        Task { await refresh(id) }
    }

    private func failure(for error: any Error, model: ModelDescriptor) -> ModelDownloadFailure {
        if let error = error as? ModelStoreError {
            switch error {
            case .offline: return .offline
            case .insufficientDiskSpace(let required, let available):
                return .lowDisk(required: required, available: available)
            case .unsupportedPlatform(_, let reason): return .unsupported(reason)
            case .checksumMismatch, .sizeMismatch: return .failed("Checksum mismatch — file discarded.")
            case .downloadFailed:
                if isOffline { return .offline }
                let done = rows[model.id]?.activity?.bytesDownloaded ?? 0
                return .failed(done > 0 ? "Download interrupted at \(ModelFormat.bytes(done))."
                               : FailureText.plainReason(for: error))
            default: return .failed(FailureText.plainReason(for: error))
            }
        }
        if let error = error as? URLError,
           [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed].contains(error.code) || isOffline {
            return .offline
        }
        return .failed(FailureText.plainReason(for: error))
    }

    /// The Jobs tray's and Settings' one-line text for a failure.
    package static func message(for failure: ModelDownloadFailure, model: ModelDescriptor?) -> String {
        switch failure {
        case .offline:
            if let model, let size = model.sizeBytes {
                return "Offline — connect to download \(model.shortName) (\(ModelFormat.bytes(size)))."
            }
            return "Offline — connect to download."
        case .lowDisk(let required, let available):
            return "Not enough free space. Need \(ModelFormat.bytes(required)), \(ModelFormat.bytes(available)) free."
        case .unsupported(let reason): return reason
        case .failed(let message): return message
        }
    }

    private static func unavailableReason(_ model: ModelDescriptor) -> String {
        switch model.delivery {
        case .bundled: "The bundled model files failed verification. Reinstall Lutty."
        case .system: "Not available on this Mac."
        case .download: "Not installed."
        }
    }

    // MARK: Removing

    /// Removes an installed model and any partial download. Edits already made with it stay intact.
    package func remove(_ id: String) async {
        guard active[id] == nil else { return }
        update(id) { $0.removeError = nil }
        do {
            _ = try await store.remove(id)
            update(id) {
                $0.failure = nil
                $0.verificationFailure = nil
            }
        } catch {
            // The model may still be installed and usable, so the error shows beside its status, not as a state.
            update(id) { $0.removeError = FailureText(doing: "remove the model", error: error).text }
        }
        await refresh(id)
    }

    // MARK: Verifying

    /// Checks every installed or bundled Core ML model against its receipt and pinned digests. A downloaded model
    /// that fails shows Repair with the reason, and `verificationSummary` gives the result line.
    package func verifyInstalled() async {
        guard !verifying else { return }
        verifying = true
        defer { verifying = false }
        let ids = models.filter { $0.downloadPackage != nil && active[$0.id] == nil }.map(\.id)
            .filter {
                switch rows[$0]?.status {
                case .installed, .bundled: true
                default: false
                }
            }
        guard !ids.isEmpty else {
            verificationSummary = "No installed or bundled models to verify."
            return
        }
        var failed: [String] = []
        var anyFailedDownloadable = false
        for id in ids {
            var reason: String?
            do {
                let result = try await store.verify(id)
                if !result.valid { reason = result.reason.map(FailureText.plain) ?? "The model’s files are incomplete or changed." }
            } catch let error as ModelStoreError {
                if case .verificationFailed(_, let why) = error { reason = FailureText.plain(why) } else { reason = FailureText.plainReason(for: error) }
            } catch {
                reason = FailureText.plainReason(for: error)
            }
            // A download that started meanwhile replaces whatever is on disk, so its row is left alone.
            guard active[id] == nil else { continue }
            update(id) { $0.verificationFailure = reason }
            if reason != nil {
                failed.append(descriptor(id)?.shortName ?? id)
                if !isBundled(id) { anyFailedDownloadable = true }
            }
        }
        if failed.isEmpty {
            verificationSummary = "All \(ids.count) model\(ids.count == 1 ? "" : "s") verified."
        } else if anyFailedDownloadable {
            verificationSummary = "\(ListFormatter.localizedString(byJoining: failed)) failed verification — Repair to re-download."
        } else {
            verificationSummary = "\(ListFormatter.localizedString(byJoining: failed)) failed verification — reinstall Lutty."
        }
    }

    // MARK: Navigation

    /// Shows the acknowledgements, at a model's notice when given.
    package func showAcknowledgements(for modelID: String? = nil) {
        acknowledgements = AcknowledgementsRequest(modelID: modelID)
    }

    /// Asks Settings to open its Models section, then opens Settings.
    package func requestModelsSettings() {
        settingsRequested = true
        openSettings?()
    }

    private func update(_ id: String, _ change: (inout ModelRowState) -> Void) {
        var row = rows[id] ?? ModelRowState()
        change(&row)
        guard rows[id] != row else { return }
        rows[id] = row
        rowEpochs[id, default: 0] += 1
    }
}
