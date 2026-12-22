import Combine
import Foundation

/// Background analysis steps queued by Analyse on Open.
public enum FolderAnalysisStep: String, CaseIterable, Codable, Hashable, Sendable {
    case metadata
    case cull
    case moments

    public var title: String {
        switch self {
        case .metadata: "Capture Metadata"
        case .cull: "Cull Scores"
        case .moments: "Moments"
        }
    }
}

/// Gate policy controlling whether a folder analysis step may run automatically.
/// Any step requiring the network or a model download is refused unless `userOptedIn` is true.
public struct FolderAnalysisStepPolicy: Equatable, Sendable {
    public let requiresNetwork: Bool
    public let requiresModelDownload: Bool
    public let userOptedIn: Bool

    public init(
        requiresNetwork: Bool = false,
        requiresModelDownload: Bool = false,
        userOptedIn: Bool = false
    ) {
        self.requiresNetwork = requiresNetwork
        self.requiresModelDownload = requiresModelDownload
        self.userOptedIn = userOptedIn
    }

    /// Returns false when the step requires network access or a model download and the user has not opted in.
    public var isAllowed: Bool {
        !(requiresNetwork || requiresModelDownload) || userOptedIn
    }
}

/// Execution outcome for one step of a `FolderAnalysisRunner` run.
public enum FolderAnalysisStepStatus: String, Codable, Equatable, Sendable {
    case completed
    case skippedCached = "skipped-cached"
    case skippedOptInRequired = "skipped-opt-in-required"
    case unavailable
    case cancelled
}

/// Per-step summary included in `FolderAnalysisReport`.
public struct FolderAnalysisStepReport: Codable, Equatable, Sendable {
    public let step: FolderAnalysisStep
    public let status: FolderAnalysisStepStatus
    public let totalCount: Int
    public let cachedCount: Int
    public let newlyAnalyzedCount: Int
    public let failedCount: Int

    public init(
        step: FolderAnalysisStep,
        status: FolderAnalysisStepStatus,
        totalCount: Int,
        cachedCount: Int,
        newlyAnalyzedCount: Int,
        failedCount: Int
    ) {
        self.step = step
        self.status = status
        self.totalCount = totalCount
        self.cachedCount = cachedCount
        self.newlyAnalyzedCount = newlyAnalyzedCount
        self.failedCount = failedCount
    }
}

/// Per-chunk outcome from an optional moments analyzer plugin (Plan 54).
package struct FolderMomentsChunkResult: Equatable, Sendable {
    package let analyzedCount: Int
    package let failedCount: Int
    package let analyzedURLs: [URL]

    package init(analyzedCount: Int, failedCount: Int = 0, analyzedURLs: [URL] = []) {
        self.analyzedCount = analyzedCount
        self.failedCount = failedCount
        self.analyzedURLs = analyzedURLs
    }
}

/// Extension point for Plan 54 (Moments) so `FolderAnalysisRunner` queues built-in audio/visual
/// moment signal analysis for videos at low priority with zero network or model downloads.
package protocol FolderMomentsAnalyzing: Sendable {
    var requiresNetwork: Bool { get }
    var requiresModelDownload: Bool { get }
    func eligibleURLs(from urls: [URL]) -> [URL]
    func uncachedURLs(
        _ urls: [URL],
        cache: AnalysisCache?,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?
    ) async throws -> [URL]
    func analyze(
        _ urls: [URL],
        cache: AnalysisCache?,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?
    ) async throws -> FolderMomentsChunkResult
}

extension FolderMomentsAnalyzing {
    package func eligibleURLs(from urls: [URL]) -> [URL] { urls }
}

/// Built-in Plan 54 adapter using SoundAnalysis + Apple Vision `MomentAnalyzer` (no network or downloads).
package struct DefaultFolderMomentsAnalyzer: FolderMomentsAnalyzing {
    package let requiresNetwork = false
    package let requiresModelDownload = false

    package init() {}

    package func eligibleURLs(from urls: [URL]) -> [URL] {
        urls.filter { GradeEngine.isVideo($0) }
    }

    package func uncachedURLs(
        _ urls: [URL],
        cache: AnalysisCache?,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?
    ) async throws -> [URL] {
        var clips: [(url: URL, inputProfile: InputProfile?)] = []
        for url in urls {
            try Task.checkCancellation()
            guard GradeEngine.isVideo(url) else { continue }
            clips.append((url, await resolvedInputProfile(for: url, inherited: inputProfileForURL?(url))))
        }
        var uncached: [URL] = []
        try MomentAnalyzer.visitCachedSignals(for: clips, cache: cache) { index, signals in
            if signals == nil { uncached.append(clips[index].url) }
        }
        return uncached
    }

    package func analyze(
        _ urls: [URL],
        cache: AnalysisCache?,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?
    ) async throws -> FolderMomentsChunkResult {
        var analyzed: [URL] = []
        var failed = 0
        for url in urls {
            try Task.checkCancellation()
            guard GradeEngine.isVideo(url) else { continue }
            let effectiveInput = await resolvedInputProfile(for: url, inherited: inputProfileForURL?(url))
            try Task.checkCancellation()
            do {
                _ = try await MomentAnalyzer.analyze(
                    url: url,
                    inputProfile: effectiveInput,
                    force: false,
                    cache: cache,
                    context: nil
                )
                analyzed.append(url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failed += 1
            }
        }
        return FolderMomentsChunkResult(
            analyzedCount: analyzed.count,
            failedCount: failed,
            analyzedURLs: analyzed
        )
    }

    private func resolvedInputProfile(for url: URL, inherited: InputProfile?) async -> InputProfile {
        if let inherited { return inherited }
        await PreviewMedia.CameraLogTags.shared.inspect(url)
        return PreviewMedia.defaultInput(for: url, inherited: nil)
    }
}

/// Cooperative pause gate checked between chunks of `FolderAnalysisRunner`.
/// Suspends cleanly without polling when playback, export, a workflow, or Cull analysis is active,
/// and propagates `CancellationError` immediately on task cancellation.
package protocol FolderAnalysisPauseGate: Sendable {
    func pauseReason(for step: FolderAnalysisStep) async -> String?
    func waitUntilReady(
        for step: FolderAnalysisStep,
        onPauseChange: @escaping @Sendable (String?) async -> Void
    ) async throws
}

/// Main-actor Combine-backed pause waiter shared by `Workspace` Analyse on Open and unit tests.
/// Tracks a request token per waiter so stale `onCancel` tasks from an earlier run can never cancel
/// a newer run's waiter, and compares the live pause reason against the reason captured at subscription
/// time so initial `@Published` replays and unchanged progress ticks never busy-spin.
@MainActor
package final class FolderAnalysisCombineWaiter {
    private var continuation: CheckedContinuation<Void, any Error>?
    private var requestToken: Int?
    private var watch: AnyCancellable?
    /// Counts how many times a waiter actually suspended (exposed for tests to verify no busy-spin).
    package private(set) var installCount = 0

    package init() {}

    package func waitForStateChange(
        request: Int,
        expectedReason: String,
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        pauseReason: @escaping @MainActor @Sendable () -> String?,
        triggers: @escaping @MainActor @Sendable () -> [AnyPublisher<Void, Never>]
    ) async throws {
        try Task.checkCancellation()
        guard isCurrent() else { throw CancellationError() }
        guard pauseReason() == expectedReason else { return }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                self.install(
                    continuation,
                    request: request,
                    expectedReason: expectedReason,
                    isCurrent: isCurrent,
                    pauseReason: pauseReason,
                    triggers: triggers
                )
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.release(forRequest: request, throwing: CancellationError())
            }
        }
    }

    package func install(
        _ continuation: CheckedContinuation<Void, any Error>,
        request: Int,
        expectedReason: String,
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        pauseReason: @escaping @MainActor @Sendable () -> String?,
        triggers: @escaping @MainActor @Sendable () -> [AnyPublisher<Void, Never>]
    ) {
        release(throwing: CancellationError())
        guard !Task.isCancelled, isCurrent() else {
            continuation.resume(throwing: CancellationError())
            return
        }
        guard pauseReason() == expectedReason else {
            continuation.resume()
            return
        }
        installCount += 1
        self.continuation = continuation
        self.requestToken = request
        self.watch = Publishers.MergeMany(triggers())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.requestToken == request else { return }
                    if !isCurrent() {
                        self.release(forRequest: request, throwing: CancellationError())
                        return
                    }
                    // Ignore initial @Published replays and unchanged progress ticks; only wake when
                    // the pause condition clears or transitions to a different reason.
                    guard pauseReason() != expectedReason else { return }
                    self.release(forRequest: request)
                }
            }
    }

    package func release(forRequest targetRequest: Int? = nil, throwing error: (any Error)? = nil) {
        if let targetRequest, requestToken != targetRequest {
            return
        }
        watch?.cancel()
        watch = nil
        let waiter = continuation
        continuation = nil
        requestToken = nil
        if let error {
            waiter?.resume(throwing: error)
        } else {
            waiter?.resume()
        }
    }
}

/// Combine-backed cooperative pause gate for `FolderAnalysisRunner`.
package struct CombineFolderAnalysisPauseGate: FolderAnalysisPauseGate {
    private let waiter: FolderAnalysisCombineWaiter
    private let request: Int
    private let isCurrent: @MainActor @Sendable () -> Bool
    private let reasonProvider: @MainActor @Sendable (FolderAnalysisStep) -> String?
    private let triggersProvider: @MainActor @Sendable (FolderAnalysisStep) -> [AnyPublisher<Void, Never>]

    package init(
        waiter: FolderAnalysisCombineWaiter,
        request: Int,
        isCurrent: @escaping @MainActor @Sendable () -> Bool,
        pauseReason: @escaping @MainActor @Sendable (FolderAnalysisStep) -> String?,
        triggers: @escaping @MainActor @Sendable (FolderAnalysisStep) -> [AnyPublisher<Void, Never>]
    ) {
        self.waiter = waiter
        self.request = request
        self.isCurrent = isCurrent
        self.reasonProvider = pauseReason
        self.triggersProvider = triggers
    }

    package func pauseReason(for step: FolderAnalysisStep) async -> String? {
        await MainActor.run {
            guard isCurrent() else { return nil }
            return reasonProvider(step)
        }
    }

    package func waitUntilReady(
        for step: FolderAnalysisStep,
        onPauseChange: @escaping @Sendable (String?) async -> Void
    ) async throws {
        var announcedReason: String?
        while true {
            try Task.checkCancellation()
            let (current, reason): (Bool, String?) = await MainActor.run {
                guard isCurrent() else { return (false, nil) }
                return (true, reasonProvider(step))
            }
            guard current else { throw CancellationError() }
            guard let reason else {
                if announcedReason != nil { await onPauseChange(nil) }
                return
            }
            if announcedReason != reason {
                announcedReason = reason
                await onPauseChange(reason)
            }
            try await waiter.waitForStateChange(
                request: request,
                expectedReason: reason,
                isCurrent: isCurrent,
                pauseReason: { reasonProvider(step) },
                triggers: { triggersProvider(step) }
            )
        }
    }
}

/// Progress update emitted by `FolderAnalysisRunner`.
public struct FolderAnalysisProgress: Equatable, Sendable {
    public let step: FolderAnalysisStep?
    public let completed: Int
    public let total: Int
    public let currentFile: URL?
    public let pauseReason: String?

    public init(
        step: FolderAnalysisStep?,
        completed: Int,
        total: Int,
        currentFile: URL? = nil,
        pauseReason: String? = nil
    ) {
        self.step = step
        self.completed = completed
        self.total = total
        self.currentFile = currentFile
        self.pauseReason = pauseReason
    }
}

/// Aggregate summary returned by `FolderAnalysisRunner`.
public struct FolderAnalysisReport: Codable, Equatable, Sendable {
    public let totalFiles: Int
    public let steps: [FolderAnalysisStepReport]
    public let cachedCount: Int
    public let newlyAnalyzedCount: Int
    public let failedCount: Int
    public let cancelled: Bool

    public init(
        totalFiles: Int,
        steps: [FolderAnalysisStepReport],
        cachedCount: Int,
        newlyAnalyzedCount: Int,
        failedCount: Int,
        cancelled: Bool
    ) {
        self.totalFiles = totalFiles
        self.steps = steps
        self.cachedCount = cachedCount
        self.newlyAnalyzedCount = newlyAnalyzedCount
        self.failedCount = failedCount
        self.cancelled = cancelled
    }

    public var hadUncachedWork: Bool {
        newlyAnalyzedCount > 0 || failedCount > 0 || steps.contains(where: { $0.status == .cancelled })
    }
}

/// Runs low-priority background folder analysis (capture metadata, cull scores, and optional moments)
/// with cache pre-checks, opt-in network/model-download refusal, cooperative pause gating, and per-file error isolation.
package struct FolderAnalysisRunner: Sendable {
    package static let defaultMetadataChunkSize = 4
    package static let defaultCullChunkSize = 2
    package static let defaultMomentsChunkSize = 1

    package let cache: AnalysisCache?
    package let steps: [FolderAnalysisStep]
    package let policies: [FolderAnalysisStep: FolderAnalysisStepPolicy]
    package let momentsAnalyzer: (any FolderMomentsAnalyzing)?
    package let metadataReader: (@Sendable (URL) async throws -> MediaMetadata)?
    package let cullAnalyzer: CullAnalyzer?
    package let metadataChunkSize: Int
    package let cullChunkSize: Int
    package let momentsChunkSize: Int

    package init(
        cache: AnalysisCache? = .shared,
        steps: [FolderAnalysisStep] = FolderAnalysisStep.allCases,
        policies: [FolderAnalysisStep: FolderAnalysisStepPolicy] = [:],
        momentsAnalyzer: (any FolderMomentsAnalyzing)? = DefaultFolderMomentsAnalyzer(),
        metadataReader: (@Sendable (URL) async throws -> MediaMetadata)? = nil,
        cullAnalyzer: CullAnalyzer? = nil,
        metadataChunkSize: Int = defaultMetadataChunkSize,
        cullChunkSize: Int = defaultCullChunkSize,
        momentsChunkSize: Int = defaultMomentsChunkSize
    ) {
        self.cache = cache
        self.steps = steps
        self.policies = policies
        self.momentsAnalyzer = momentsAnalyzer
        self.metadataReader = metadataReader
        self.cullAnalyzer = cullAnalyzer
        self.metadataChunkSize = max(1, metadataChunkSize)
        self.cullChunkSize = max(1, cullChunkSize)
        self.momentsChunkSize = max(1, momentsChunkSize)
    }

    package func effectivePolicy(for step: FolderAnalysisStep) -> FolderAnalysisStepPolicy {
        let configured = policies[step] ?? FolderAnalysisStepPolicy()
        switch step {
        case .metadata, .cull:
            return configured
        case .moments:
            guard let momentsAnalyzer else { return configured }
            return FolderAnalysisStepPolicy(
                requiresNetwork: configured.requiresNetwork || momentsAnalyzer.requiresNetwork,
                requiresModelDownload: configured.requiresModelDownload || momentsAnalyzer.requiresModelDownload,
                userOptedIn: configured.userOptedIn
            )
        }
    }

    /// Runs analysis over `urls` in bounded chunks at low priority, pre-checking caches first.
    /// When 100% of files hit cache across all runnable steps, returns immediately with zero decoding
    /// and without calling `onWorkDetected`.
    package func run(
        urls: [URL],
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)? = nil,
        pauseGate: (any FolderAnalysisPauseGate)? = nil,
        onWorkDetected: (@Sendable (_ totalUnits: Int) async -> Void)? = nil,
        onMetadataBatch: (@Sendable ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) async -> Void)? = nil,
        onCullBatch: (@Sendable ([URL: CullAnalysis]) async -> Void)? = nil,
        onMomentsBatch: (@Sendable ([URL]) async -> Void)? = nil,
        onProgress: (@Sendable (FolderAnalysisProgress) async -> Void)? = nil
    ) async -> FolderAnalysisReport {
        var seen = Set<URL>()
        let mediaFiles = urls.map(\.standardizedFileURL).filter { url in
            MediaFiles.isMedia(url) && seen.insert(url).inserted
        }
        guard !mediaFiles.isEmpty else {
            let stepReports = steps.map { step -> FolderAnalysisStepReport in
                let status = preflightNonRunnableStatus(for: step) ?? .skippedCached
                return FolderAnalysisStepReport(
                    step: step,
                    status: status,
                    totalCount: 0,
                    cachedCount: 0,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                )
            }
            return FolderAnalysisReport(
                totalFiles: 0,
                steps: stepReports,
                cachedCount: 0,
                newlyAnalyzedCount: 0,
                failedCount: 0,
                cancelled: false
            )
        }

        let workTask = Task.detached(priority: .utility) {
            await execute(
                mediaFiles: mediaFiles,
                inputProfileForURL: inputProfileForURL,
                pauseGate: pauseGate,
                onWorkDetected: onWorkDetected,
                onMetadataBatch: onMetadataBatch,
                onCullBatch: onCullBatch,
                onMomentsBatch: onMomentsBatch,
                onProgress: onProgress
            )
        }
        return await withTaskCancellationHandler {
            await workTask.value
        } onCancel: {
            workTask.cancel()
        }
    }

    private func preflightNonRunnableStatus(for step: FolderAnalysisStep) -> FolderAnalysisStepStatus? {
        if step == .moments && momentsAnalyzer == nil {
            // Check explicit opt-in policy first if someone explicitly marks moments as requiring network/download.
            if let explicit = policies[step], !explicit.isAllowed {
                return .skippedOptInRequired
            }
            return .unavailable
        }
        if !effectivePolicy(for: step).isAllowed {
            return .skippedOptInRequired
        }
        return nil
    }

    private struct StepPlan: Sendable {
        let step: FolderAnalysisStep
        let fixedStatus: FolderAnalysisStepStatus?
        let eligibleCount: Int
        let cachedCount: Int
        let uncached: [URL]
    }

    private func execute(
        mediaFiles: [URL],
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?,
        pauseGate: (any FolderAnalysisPauseGate)?,
        onWorkDetected: (@Sendable (_ totalUnits: Int) async -> Void)?,
        onMetadataBatch: (@Sendable ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) async -> Void)?,
        onCullBatch: (@Sendable ([URL: CullAnalysis]) async -> Void)?,
        onMomentsBatch: (@Sendable ([URL]) async -> Void)?,
        onProgress: (@Sendable (FolderAnalysisProgress) async -> Void)?
    ) async -> FolderAnalysisReport {
        let resolvedCullAnalyzer = cullAnalyzer ?? CullAnalyzer(cache: cache, maxConcurrency: 2)
        var plans: [StepPlan] = []
        plans.reserveCapacity(steps.count)

        for step in steps {
            if Task.isCancelled {
                return cancelledReport(totalFiles: mediaFiles.count, plans: plans)
            }
            if let blockedStatus = preflightNonRunnableStatus(for: step) {
                plans.append(StepPlan(
                    step: step,
                    fixedStatus: blockedStatus,
                    eligibleCount: mediaFiles.count,
                    cachedCount: 0,
                    uncached: []
                ))
                continue
            }

            switch step {
            case .metadata:
                let eligible = mediaFiles.filter { !MediaFormats.isMatroska($0) }
                let uncached = MediaMetadataReader.uncachedFiles(eligible, cache: cache)
                let cachedCount = max(0, eligible.count - uncached.count)
                plans.append(StepPlan(
                    step: .metadata,
                    fixedStatus: nil,
                    eligibleCount: eligible.count,
                    cachedCount: cachedCount,
                    uncached: uncached
                ))

            case .cull:
                do {
                    let uncached = try await resolvedCullAnalyzer.uncachedURLs(
                        mediaFiles,
                        inputProfileForURL: inputProfileForURL
                    )
                    let cachedCount = max(0, mediaFiles.count - uncached.count)
                    plans.append(StepPlan(
                        step: .cull,
                        fixedStatus: nil,
                        eligibleCount: mediaFiles.count,
                        cachedCount: cachedCount,
                        uncached: uncached
                    ))
                } catch is CancellationError {
                    return cancelledReport(totalFiles: mediaFiles.count, plans: plans)
                } catch {
                    plans.append(StepPlan(
                        step: .cull,
                        fixedStatus: nil,
                        eligibleCount: mediaFiles.count,
                        cachedCount: 0,
                        uncached: mediaFiles
                    ))
                }

            case .moments:
                guard let momentsAnalyzer else {
                    plans.append(StepPlan(
                        step: .moments,
                        fixedStatus: .unavailable,
                        eligibleCount: mediaFiles.count,
                        cachedCount: 0,
                        uncached: []
                    ))
                    continue
                }
                let eligible = momentsAnalyzer.eligibleURLs(from: mediaFiles)
                do {
                    let uncached = try await momentsAnalyzer.uncachedURLs(
                        eligible,
                        cache: cache,
                        inputProfileForURL: inputProfileForURL
                    )
                    let cachedCount = max(0, eligible.count - uncached.count)
                    plans.append(StepPlan(
                        step: .moments,
                        fixedStatus: nil,
                        eligibleCount: eligible.count,
                        cachedCount: cachedCount,
                        uncached: uncached
                    ))
                } catch is CancellationError {
                    return cancelledReport(totalFiles: mediaFiles.count, plans: plans)
                } catch {
                    plans.append(StepPlan(
                        step: .moments,
                        fixedStatus: nil,
                        eligibleCount: eligible.count,
                        cachedCount: 0,
                        uncached: eligible
                    ))
                }
            }
        }

        let totalWork = plans.reduce(0) { $0 + $1.uncached.count }
        let totalCached = plans.reduce(0) { $0 + $1.cachedCount }
        if totalWork == 0 {
            let stepReports = plans.map { plan in
                FolderAnalysisStepReport(
                    step: plan.step,
                    status: plan.fixedStatus ?? .skippedCached,
                    totalCount: plan.eligibleCount,
                    cachedCount: plan.cachedCount,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                )
            }
            return FolderAnalysisReport(
                totalFiles: mediaFiles.count,
                steps: stepReports,
                cachedCount: totalCached,
                newlyAnalyzedCount: 0,
                failedCount: 0,
                cancelled: false
            )
        }

        await onWorkDetected?(totalWork)

        var stepReports: [FolderAnalysisStepReport] = []
        stepReports.reserveCapacity(plans.count)
        var completedWork = 0
        var totalCachedCount = 0
        var totalNewlyAnalyzed = 0
        var totalFailed = 0
        var wasCancelled = false

        for plan in plans {
            if let fixedStatus = plan.fixedStatus {
                stepReports.append(FolderAnalysisStepReport(
                    step: plan.step,
                    status: fixedStatus,
                    totalCount: plan.eligibleCount,
                    cachedCount: 0,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                ))
                continue
            }

            if plan.uncached.isEmpty {
                totalCachedCount += plan.cachedCount
                stepReports.append(FolderAnalysisStepReport(
                    step: plan.step,
                    status: .skippedCached,
                    totalCount: plan.eligibleCount,
                    cachedCount: plan.cachedCount,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                ))
                continue
            }

            if wasCancelled || Task.isCancelled {
                wasCancelled = true
                totalCachedCount += plan.cachedCount
                stepReports.append(FolderAnalysisStepReport(
                    step: plan.step,
                    status: .cancelled,
                    totalCount: plan.eligibleCount,
                    cachedCount: plan.cachedCount,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                ))
                continue
            }

            let chunkSize: Int = switch plan.step {
            case .metadata: metadataChunkSize
            case .cull: cullChunkSize
            case .moments: momentsChunkSize
            }

            var stepCached = plan.cachedCount
            var stepNewlyAnalyzed = 0
            var stepFailed = 0
            var stepCancelled = false
            var index = 0

            while index < plan.uncached.count {
                if Task.isCancelled {
                    stepCancelled = true
                    break
                }

                if let pauseGate {
                    let currentCompleted = completedWork
                    let currentStep = plan.step
                    do {
                        try await pauseGate.waitUntilReady(for: plan.step) { reason in
                            await onProgress?(FolderAnalysisProgress(
                                step: currentStep,
                                completed: currentCompleted,
                                total: totalWork,
                                currentFile: nil,
                                pauseReason: reason
                            ))
                        }
                    } catch is CancellationError {
                        stepCancelled = true
                        break
                    } catch {
                        stepCancelled = true
                        break
                    }
                    if Task.isCancelled {
                        stepCancelled = true
                        break
                    }
                }

                let end = min(index + chunkSize, plan.uncached.count)
                let chunk = Array(plan.uncached[index..<end])
                index = end

                await onProgress?(FolderAnalysisProgress(
                    step: plan.step,
                    completed: completedWork,
                    total: totalWork,
                    currentFile: chunk.first,
                    pauseReason: nil
                ))

                switch plan.step {
                case .metadata:
                    let outcome = await runMetadataChunk(chunk, onMetadataBatch: onMetadataBatch)
                    if outcome.cancelled {
                        stepCancelled = true
                    } else {
                        stepNewlyAnalyzed += outcome.analyzed
                        stepFailed += outcome.failed
                        completedWork += chunk.count
                    }

                case .cull:
                    do {
                        // Re-check cache right before decoding in case CullController cached files while paused.
                        let uncachedChunk = try await resolvedCullAnalyzer.uncachedURLs(
                            chunk,
                            inputProfileForURL: inputProfileForURL
                        )
                        if Task.isCancelled {
                            stepCancelled = true
                        } else if uncachedChunk.isEmpty {
                            stepCached += chunk.count
                            completedWork += chunk.count
                        } else {
                            stepCached += max(0, chunk.count - uncachedChunk.count)
                            let results = try await resolvedCullAnalyzer.analyzeBatch(
                                uncachedChunk,
                                force: false,
                                inputProfileForURL: inputProfileForURL
                            )
                            if Task.isCancelled {
                                stepCancelled = true
                            } else {
                                if !results.isEmpty { await onCullBatch?(results) }
                                var analyzed = 0
                                var failed = 0
                                for url in uncachedChunk {
                                    if let analysis = results[url], !analysis.analysisFailed {
                                        analyzed += 1
                                    } else {
                                        failed += 1
                                    }
                                }
                                stepNewlyAnalyzed += analyzed
                                stepFailed += failed
                                completedWork += chunk.count
                            }
                        }
                    } catch is CancellationError {
                        stepCancelled = true
                    } catch {
                        stepFailed += chunk.count
                        completedWork += chunk.count
                    }

                case .moments:
                    guard let momentsAnalyzer else {
                        break
                    }
                    do {
                        // Re-check cache right before decoding in case MomentsController cached clips while paused.
                        let uncachedChunk = try await momentsAnalyzer.uncachedURLs(
                            chunk,
                            cache: cache,
                            inputProfileForURL: inputProfileForURL
                        )
                        if Task.isCancelled {
                            stepCancelled = true
                        } else if uncachedChunk.isEmpty {
                            stepCached += chunk.count
                            completedWork += chunk.count
                        } else {
                            stepCached += max(0, chunk.count - uncachedChunk.count)
                            let outcome = try await momentsAnalyzer.analyze(
                                uncachedChunk,
                                cache: cache,
                                inputProfileForURL: inputProfileForURL
                            )
                            if Task.isCancelled {
                                stepCancelled = true
                            } else {
                                if !outcome.analyzedURLs.isEmpty {
                                    await onMomentsBatch?(outcome.analyzedURLs)
                                }
                                stepNewlyAnalyzed += outcome.analyzedCount
                                stepFailed += outcome.failedCount
                                completedWork += chunk.count
                            }
                        }
                    } catch is CancellationError {
                        stepCancelled = true
                    } catch {
                        stepFailed += chunk.count
                        completedWork += chunk.count
                    }
                }

                if stepCancelled { break }

                await onProgress?(FolderAnalysisProgress(
                    step: plan.step,
                    completed: completedWork,
                    total: totalWork,
                    currentFile: chunk.last,
                    pauseReason: nil
                ))
            }

            if stepCancelled { wasCancelled = true }
            totalCachedCount += stepCached
            totalNewlyAnalyzed += stepNewlyAnalyzed
            totalFailed += stepFailed
            let stepStatus: FolderAnalysisStepStatus
            if stepCancelled {
                stepStatus = .cancelled
            } else if stepNewlyAnalyzed == 0 && stepFailed == 0 && stepCached == plan.eligibleCount {
                stepStatus = .skippedCached
            } else {
                stepStatus = .completed
            }
            stepReports.append(FolderAnalysisStepReport(
                step: plan.step,
                status: stepStatus,
                totalCount: plan.eligibleCount,
                cachedCount: stepCached,
                newlyAnalyzedCount: stepNewlyAnalyzed,
                failedCount: stepFailed
            ))
        }

        return FolderAnalysisReport(
            totalFiles: mediaFiles.count,
            steps: stepReports,
            cachedCount: totalCachedCount,
            newlyAnalyzedCount: totalNewlyAnalyzed,
            failedCount: totalFailed,
            cancelled: wasCancelled
        )
    }

    private func runMetadataChunk(
        _ chunk: [URL],
        onMetadataBatch: (@Sendable ([URL: MediaMetadata], [URL: UnifyFileFingerprint]) async -> Void)?
    ) async -> (analyzed: Int, failed: Int, cancelled: Bool) {
        var fingerprints: [URL: UnifyFileFingerprint] = [:]
        fingerprints.reserveCapacity(chunk.count)
        for url in chunk {
            if let fp = UnifyFileFingerprint.resolved(url) {
                fingerprints[url] = fp
            }
        }
        let effectiveReader: @Sendable (URL) async throws -> MediaMetadata = metadataReader ?? {
            try await MediaMetadataReader.read($0)
        }
        do {
            let results = try await MediaMetadataReader.readCatalog(
                chunk,
                cache: cache,
                reader: effectiveReader
            )
            guard !Task.isCancelled else { return (0, 0, true) }
            if !results.isEmpty { await onMetadataBatch?(results, fingerprints) }
            let analyzed = results.count
            let failed = max(0, chunk.count - analyzed)
            return (analyzed, failed, false)
        } catch is CancellationError {
            return (0, 0, true)
        } catch {
            // Isolate per-file metadata failures so one corrupt file never aborts the rest of the chunk.
            var results: [URL: MediaMetadata] = [:]
            var failed = 0
            for url in chunk {
                if Task.isCancelled { return (results.count, failed, true) }
                do {
                    let single = try await MediaMetadataReader.readCatalog(
                        [url],
                        cache: cache,
                        reader: effectiveReader
                    )
                    if let meta = single[url] {
                        results[url] = meta
                    } else {
                        failed += 1
                    }
                } catch is CancellationError {
                    return (results.count, failed, true)
                } catch {
                    failed += 1
                }
            }
            if !results.isEmpty { await onMetadataBatch?(results, fingerprints) }
            return (results.count, failed, false)
        }
    }

    private func cancelledReport(totalFiles: Int, plans: [StepPlan]) -> FolderAnalysisReport {
        var reports: [FolderAnalysisStepReport] = []
        let plannedByStep = Dictionary(uniqueKeysWithValues: plans.map { ($0.step, $0) })
        var totalCached = 0
        for step in steps {
            if let plan = plannedByStep[step] {
                totalCached += plan.cachedCount
                reports.append(FolderAnalysisStepReport(
                    step: step,
                    status: plan.fixedStatus ?? .cancelled,
                    totalCount: plan.eligibleCount,
                    cachedCount: plan.cachedCount,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                ))
            } else {
                let status = preflightNonRunnableStatus(for: step) ?? .cancelled
                reports.append(FolderAnalysisStepReport(
                    step: step,
                    status: status,
                    totalCount: totalFiles,
                    cachedCount: 0,
                    newlyAnalyzedCount: 0,
                    failedCount: 0
                ))
            }
        }
        return FolderAnalysisReport(
            totalFiles: totalFiles,
            steps: reports,
            cachedCount: totalCached,
            newlyAnalyzedCount: 0,
            failedCount: 0,
            cancelled: true
        )
    }
}
