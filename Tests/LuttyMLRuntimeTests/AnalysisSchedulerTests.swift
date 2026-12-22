import Foundation
import os
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AnalysisSchedulerTests {
    private let fixture: AnalysisFixture

    init() throws { fixture = try AnalysisFixture() }

    private func makeScheduler(memoryGB: UInt64 = 16, cache: AnalysisCache? = nil,
                               hysteresis: Duration = .milliseconds(1)) -> AnalysisScheduler {
        AnalysisScheduler(cache: cache, physicalMemoryBytes: memoryGB << 30, pauseOnLowPowerMode: true,
                          thermalResumeHysteresis: hysteresis, initialResourceState: SystemResourceState(),
                          observeSystemNotifications: false)
    }

    private func request(_ title: String, source: URL? = nil, weight: ModelWeightClass = .light,
                         priority: AnalysisPriority = .interactive) throws -> AnalysisJobRequest {
        let source = source ?? fixture.source
        return AnalysisJobRequest(
            cacheKey: try fixture.key(source: fixture.fingerprint(source), feature: "test.\(title.replacing(" ", with: "-"))"),
            title: title, featureID: "test.feature", sourceURL: source, modelID: "test-model",
            weightClass: weight, priority: priority)
    }

    private func state(of request: AnalysisJobRequest, in scheduler: AnalysisScheduler) async -> AnalysisJobSnapshot.State? {
        await scheduler.activeJobs().first { $0.id == request.id }?.state
    }

    /// Which weights ran at the same time.
    private final class Overlap: Sendable {
        private let state = OSAllocatedUnfairLock<(now: [ModelWeightClass], seen: [[ModelWeightClass]])>(initialState: ([], []))

        func enter(_ weight: ModelWeightClass) { state.withLock { $0.now.append(weight); $0.seen.append($0.now) } }
        func leave(_ weight: ModelWeightClass) {
            state.withLock { state in
                if let index = state.now.firstIndex(of: weight) { state.now.remove(at: index) }
            }
        }

        /// The most jobs of these weights that ran at once.
        func most(_ weights: ModelWeightClass...) -> Int {
            state.withLock { $0.seen.map { $0.count(where: weights.contains) }.max() ?? 0 }
        }

        var heavyMetMedium: Bool {
            state.withLock { $0.seen.contains { $0.contains(.heavy) && $0.contains(.medium) } }
        }
    }

    @Test func concurrencyCapsOn16GBAnd8GB() async throws {
        // With 16 GB, one heavy job and two others run. With 8 GB, one of each, and never heavy with medium.
        for (memoryGB, runningAtOnce) in [(16, 3), (8, 2)] as [(UInt64, Int)] {
            let scheduler = makeScheduler(memoryGB: memoryGB)
            let overlap = Overlap()
            let release = Gate()
            let weights: [ModelWeightClass] = [.heavy, .heavy, .light, .light, .medium, .medium]
            try await withThrowingTaskGroup(of: Void.self) { group in
                for (index, weight) in weights.enumerated() {
                    let job = try request("\(memoryGB) GB, job \(index)", weight: weight)
                    group.addTask {
                        try await scheduler.submit(job) { _ in
                            overlap.enter(weight)
                            await release.wait()
                            overlap.leave(weight)
                        }
                    }
                }
                try await waitUntil { await scheduler.activeJobs().count == weights.count }
                let running = await scheduler.activeJobs().filter { $0.state == .running }.count
                // With 8 GB a medium job that came first keeps the heavy ones waiting.
                #expect(memoryGB == 16 ? running == runningAtOnce : (1...runningAtOnce).contains(running), "\(memoryGB) GB")
                release.open()
                try await group.waitForAll()
            }
            #expect(overlap.most(.heavy) == 1, "\(memoryGB) GB")
            #expect(overlap.most(.medium, .light) == (memoryGB == 16 ? 2 : 1), "\(memoryGB) GB")
            #expect(memoryGB == 16 || !overlap.heavyMetMedium)
        }

        // A heavy job that paused waits for its turn, whatever lets it go on.
        let scheduler = makeScheduler()
        let resumes: [(name: String, resume: (AnalysisJobRequest) async -> Void)] = [
            ("the pause ends", { _ in await scheduler.setLowPowerMode(false) }),
            ("Run Now", { await scheduler.runNow(jobID: $0.id) }),
            ("boost", { await scheduler.boost(sourceURL: $0.sourceURL) }),
        ]
        for (name, resume) in resumes {
            let started = Gate(), reachCheckpoint = Gate(), otherStarted = Gate(), releaseOther = Gate()
            let paused = try request("Paused until \(name)", source: fixture.otherSource, weight: .heavy, priority: .background)
            let other = try request("Running when \(name)", weight: .heavy)
            let otherIsRunning = OSAllocatedUnfairLock(initialState: false)
            let pausedTask = Task {
                try await scheduler.submit(paused) { context in
                    started.open()
                    await reachCheckpoint.wait()
                    try await context.checkpoint()
                    return otherIsRunning.withLock { $0 }
                }
            }
            await started.wait()
            await scheduler.setLowPowerMode(true)
            reachCheckpoint.open()
            try await waitUntil { await state(of: paused, in: scheduler) == .paused(.lowPowerMode) }
            let otherTask = Task {
                try await scheduler.submit(other) { _ in
                    otherIsRunning.withLock { $0 = true }
                    otherStarted.open()
                    await releaseOther.wait()
                    otherIsRunning.withLock { $0 = false }
                }
            }
            await otherStarted.wait()
            await resume(paused)
            #expect(await state(of: other, in: scheduler) == .running, "\(name)")
            #expect(await state(of: paused, in: scheduler) == .queued, "\(name)")
            releaseOther.open()
            try await otherTask.value
            #expect(try await pausedTask.value == false, "\(name): both ran at once")
            await scheduler.setLowPowerMode(false)
        }

        // A cancelled heavy job keeps its slot until its work has really stopped.
        let started = Gate(), stop = Gate()
        let hasStopped = OSAllocatedUnfairLock(initialState: false)
        let cancelled = try request("Cancelled", weight: .heavy), next = try request("Next", weight: .heavy)
        let cancelledTask = Task {
            try await scheduler.submit(cancelled) { _ in
                started.open()
                await stop.wait()
                hasStopped.withLock { $0 = true }
            }
        }
        await started.wait()
        let nextTask = Task { try await scheduler.submit(next) { _ in hasStopped.withLock { $0 } } }
        try await waitUntil { await state(of: next, in: scheduler) == .queued }
        cancelledTask.cancel()
        await #expect(throws: CancellationError.self) { try await cancelledTask.value }
        try await waitUntil { await state(of: cancelled, in: scheduler) == nil }
        #expect(await state(of: next, in: scheduler) == .queued)
        stop.open()
        #expect(try await nextTask.value, "The next heavy job started while the cancelled one was still working")
    }

    @Test func digestCoalescingEscalationAndRefCountedCancellation() async throws {
        struct SampleError: Error {}
        let scheduler = makeScheduler(cache: AnalysisCache(directory: fixture.cacheDirectory))

        /// Starts a job that waits for `finish`, and lets a second caller join it.
        func share<First: Sendable, Second: Sendable>(
            _ first: AnalysisJobRequest, joining second: AnalysisJobRequest? = nil, until finish: Gate,
            work: @escaping @Sendable () async throws -> First, unused: Second
        ) async throws -> (Task<First, any Error>, Task<Second, any Error>) {
            let started = Gate()
            let firstTask = Task {
                try await scheduler.submit(first) { _ in
                    started.open()
                    await finish.wait()
                    return try await work()
                }
            }
            await started.wait()
            let secondTask = Task {
                try await scheduler.submit(second ?? first) { _ in
                    Issue.record("The same work ran twice.")
                    return unused
                }
            }
            try await waitUntil { await scheduler.activeJobs().first?.subscriberCount == 2 }
            return (firstTask, secondTask)
        }

        // One job serves both callers and takes the higher priority. One caller giving up doesn't stop it.
        let background = try request("Shared", priority: .background)
        var interactive = background
        interactive.priority = .interactive
        let finish = Gate()
        let (first, second) = try await share(background, joining: interactive, until: finish, work: { 42 }, unused: 0)
        #expect(await scheduler.activeJobs().map(\.priority) == [.interactive])
        first.cancel()
        await #expect(throws: CancellationError.self) { _ = try await first.value }
        finish.open()
        #expect(try await second.value == 42)

        // When every caller gives up, or the job is cancelled by its ID, the work stops.
        for cancelsByID in [false, true] {
            let job = try request("Cancelled, by ID \(cancelsByID)")
            let workStopped = Gate(), begin = Gate()
            begin.open()
            let (first, second) = try await share(job, until: begin, work: {
                do {
                    try await Task.sleep(for: .seconds(600))
                } catch {
                    workStopped.open()
                    throw error
                }
                return 1
            }, unused: 0)
            if cancelsByID {
                await scheduler.cancel(jobID: job.id)
            } else {
                first.cancel()
                second.cancel()
            }
            await #expect(throws: CancellationError.self) { _ = try await first.value }
            await #expect(throws: CancellationError.self) { _ = try await second.value }
            await workStopped.wait()
            try await waitUntil { await scheduler.activeJobs().isEmpty }
        }

        // A caller that expects another type gets an error, and the first still gets its result.
        let mismatched = try request("Mismatched")
        let releaseMismatched = Gate()
        let (number, text) = try await share(mismatched, until: releaseMismatched, work: { 123 }, unused: "")
        releaseMismatched.open()
        #expect(try await number.value == 123)
        let error = await #expect(throws: AnalysisSchedulerError.self) { _ = try await text.value }
        guard case .coalescedTypeMismatch(let digest, _, _)? = error else {
            Issue.record("Unexpected error: \(String(describing: error))")
            return
        }
        #expect(digest == mismatched.cacheKey.digest)

        // A failure reaches both.
        let releaseFailing = Gate()
        let (failed, alsoFailed) = try await share(try request("Failing"), until: releaseFailing,
                                                   work: { () -> Int in throw SampleError() }, unused: 0)
        releaseFailing.open()
        await #expect(throws: SampleError.self) { _ = try await failed.value }
        await #expect(throws: SampleError.self) { _ = try await alsoFailed.value }

        // A saved result comes back without running anything or telling anyone.
        let events = OSAllocatedUnfairLock<[AnalysisJobEvent]>(initialState: [])
        await scheduler.setEventHandler { _, event in events.withLock { $0.append(event) } }
        let saved = try request("Saved")
        #expect(try await scheduler.submitCached(saved) { _ in Data([1]) } == Data([1]))
        let reported = events.withLock { $0 }
        #expect(reported.contains(.completed))
        #expect(try await scheduler.submitCached(saved) { _ in Data([2]) } == Data([1]))
        #expect(events.withLock { $0 } == reported)
    }

    @Test func resourcePolicyCheckpointsHysteresisAndRunNow() async throws {
        let scheduler = makeScheduler()
        let events = OSAllocatedUnfairLock<[AnalysisJobEvent]>(initialState: [])
        await scheduler.setEventHandler { _, event in events.withLock { $0.append(event) } }

        /// Submits a job that has nothing to do but wait for its turn.
        func submit(_ job: AnalysisJobRequest, to scheduler: AnalysisScheduler) -> Task<String, any Error> {
            Task { try await scheduler.submit(job) { _ in job.title } }
        }
        /// Runs a job up to its checkpoint, holds it with `hold`, and waits until it has paused.
        func pauseRunning(_ job: AnalysisJobRequest, as reason: AnalysisPauseReason,
                          hold: () async -> Void) async throws -> Task<String, any Error> {
            let started = Gate(), reachCheckpoint = Gate()
            let task = Task {
                try await scheduler.submit(job) { context in
                    started.open()
                    await reachCheckpoint.wait()
                    try await context.checkpoint()
                    return job.title
                }
            }
            await started.wait()
            await hold()
            reachCheckpoint.open()
            try await waitUntil { await state(of: job, in: scheduler) == .paused(reason) }
            return task
        }

        // Low Power Mode pauses background work at its next checkpoint, and it goes on when the mode ends.
        let lowPower = try await pauseRunning(request("Low power", priority: .background), as: .lowPowerMode) {
            await scheduler.setLowPowerMode(true)
        }
        #expect(try await submit(request("Asked for in low power"), to: scheduler).value == "Asked for in low power")
        await scheduler.setLowPowerMode(false)
        #expect(try await lowPower.value == "Low power")
        let reported = events.withLock { $0 }
        #expect(reported.contains(.paused(.lowPowerMode)))
        #expect(reported.contains(.resumed))
        #expect(reported.contains(.completed))

        // Critical memory pressure holds everything the user isn't waiting for.
        await scheduler.setMemoryPressureCritical(true)
        let lowMemoryRequest = try request("Low memory", priority: .selection)
        let lowMemory = submit(lowMemoryRequest, to: scheduler)
        try await waitUntil { await state(of: lowMemoryRequest, in: scheduler) == .paused(.memoryPressure) }
        await scheduler.setMemoryPressureCritical(false)
        #expect(try await lowMemory.value == "Low memory")

        // Playback does the same. Run All Now lets go only what waits for the reason it is given.
        await scheduler.setPlaybackActive(true)
        let duringPlayback = try [request("Playing 1", priority: .background),
                                  request("Playing 2", source: fixture.otherSource, priority: .selection)]
        let playbackTasks = duringPlayback.map { submit($0, to: scheduler) }
        try await waitUntil { await scheduler.activeJobs().filter { $0.pauseReason == .playbackActive }.count == 2 }
        #expect(try await submit(request("Asked for in playback"), to: scheduler).value == "Asked for in playback")
        let playing = await scheduler.statusSummary()
        #expect(playing.pausedCount == 2)
        #expect(playing.pauseReason == .playbackActive)
        #expect(playing.pausedByReason["playing"] == 2)
        #expect(playing.isPlaybackActive)
        #expect(await scheduler.runAllPausedNow(reason: .lowPowerMode).isEmpty)
        #expect(Set(await scheduler.runAllPausedNow(reason: .playbackActive)) == Set(duringPlayback.map(\.id)))
        for (job, task) in zip(duringPlayback, playbackTasks) { #expect(try await task.value == job.title) }
        await scheduler.setPlaybackActive(false)
        let stopped = await scheduler.statusSummary()
        #expect(stopped.pausedCount == 0)
        #expect(stopped.pauseReason == nil)
        #expect(!stopped.isPlaybackActive)

        // Resuming a job the user paused leaves it held by whatever else applies. Run Now lets it go.
        let userPaused = try request("User paused", priority: .background)
        let userPausedTask = try await pauseRunning(userPaused, as: .userPaused) { await scheduler.pause(jobID: userPaused.id) }
        await scheduler.setLowPowerMode(true)
        await scheduler.resume(jobID: userPaused.id)
        try await waitUntil { await state(of: userPaused, in: scheduler) == .paused(.lowPowerMode) }
        await scheduler.runNow(jobID: userPaused.id)
        #expect(try await userPausedTask.value == "User paused")

        // Run All Now without a reason lets everything go.
        let byUser = try request("By the user"), byLowPower = try request("By low power", priority: .background)
        let byUserTask = try await pauseRunning(byUser, as: .userPaused) { await scheduler.pause(jobID: byUser.id) }
        let byLowPowerTask = submit(byLowPower, to: scheduler)
        try await waitUntil { await state(of: byLowPower, in: scheduler) == .paused(.lowPowerMode) }
        #expect(Set(await scheduler.runAllPausedNow()) == [byUser.id, byLowPower.id])
        #expect(try await byUserTask.value == "By the user")
        #expect(try await byLowPowerTask.value == "By low power")
        await scheduler.setLowPowerMode(false)

        // A hot Mac holds background work and runs one job at a time for the user.
        await scheduler.setThermalState(.serious)
        let whenHot = try request("Hot", priority: .selection)
        let whenHotTask = submit(whenHot, to: scheduler)
        try await waitUntil { await state(of: whenHot, in: scheduler) == .paused(.thermalSerious) }
        let releaseHot = Gate()
        let hotJobs = try (0..<2).map { try request("Asked for when hot \($0)") }
        let hotTasks = hotJobs.map { job in Task { try await scheduler.submit(job) { _ in await releaseHot.wait() } } }
        try await waitUntil { await scheduler.activeJobs().filter { $0.priority == .interactive }.count == 2 }
        let hotStates = await scheduler.activeJobs().filter { $0.priority == .interactive }.map(\.state)
        #expect(hotStates.filter { $0 == .running }.count == 1)
        #expect(hotStates.filter { $0 == .queued }.count == 1)
        releaseHot.open()
        for task in hotTasks { try await task.value }

        // Once it cools, held work goes on by itself after a moment.
        await scheduler.setThermalState(.critical)
        try await waitUntil { await state(of: whenHot, in: scheduler) == .paused(.thermalCritical) }
        await scheduler.setThermalState(.nominal)
        #expect(try await whenHotTask.value == "Hot")

        // A critically hot one holds the user's jobs too. They stay held at first when it cools, unless Run Now is used.
        let patient = makeScheduler(hysteresis: .seconds(3600))
        await patient.setThermalState(.critical)
        let critical = try request("Critical"), override = try request("Override")
        let criticalTask = submit(critical, to: patient), overrideTask = submit(override, to: patient)
        try await waitUntil {
            await patient.activeJobs().filter { $0.state == .paused(.thermalCritical) }.count == 2
        }
        await patient.runNow(jobID: override.id)
        #expect(try await overrideTask.value == "Override")
        await patient.setThermalState(.nominal)
        #expect(await state(of: critical, in: patient) == .paused(.thermalCritical))
        await patient.runNow(jobID: critical.id)
        #expect(try await criticalTask.value == "Critical")
    }
}
