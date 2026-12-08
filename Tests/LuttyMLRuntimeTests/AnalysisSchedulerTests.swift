import Foundation
import os
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AnalysisSchedulerTests {
    private final class Fixture {
        let root: URL
        let cacheDir: URL
        let sourceA: URL
        let sourceB: URL

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-scheduler-test-\(UUID().uuidString)", isDirectory: true)
            cacheDir = root.appending(path: "cache", directoryHint: .isDirectory)
            sourceA = root.appending(path: "clipA.mov")
            sourceB = root.appending(path: "clipB.mov")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("clipA".utf8).write(to: sourceA)
            try Data("clipB".utf8).write(to: sourceB)
        }

        deinit { try? FileManager.default.removeItem(at: root) }

        func makeRequest(
            label: String,
            source: URL? = nil,
            weightClass: ModelWeightClass = .light,
            priority: AnalysisPriority = .background
        ) throws -> AnalysisJobRequest {
            let url = source ?? sourceA
            let fp = try #require(SourceFingerprint(url))
            let key = try AnalysisCacheKey(
                source: fp,
                featureID: "test.feature",
                modelID: "test-model",
                modelVersion: "1.0",
                parameters: ["label": label],
                schemaVersion: 1
            )
            return AnalysisJobRequest(
                cacheKey: key,
                title: label,
                featureID: "test.feature",
                sourceURL: url,
                modelID: "test-model",
                weightClass: weightClass,
                priority: priority
            )
        }
    }

    private final class Gate: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock<(opened: Bool, waiters: [CheckedContinuation<Void, Never>])>(
            initialState: (false, [])
        )

        func wait() async {
            await withCheckedContinuation { cont in
                let shouldResumeNow = state.withLock { s -> Bool in
                    if s.opened { return true }
                    s.waiters.append(cont)
                    return false
                }
                if shouldResumeNow { cont.resume() }
            }
        }

        func open() {
            let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.opened = true
                let list = s.waiters
                s.waiters.removeAll()
                return list
            }
            for w in waiters { w.resume() }
        }
    }

    private func waitUntil(
        timeout: Duration = .seconds(5),
        pollInterval: Duration = .milliseconds(2),
        _ condition: () async -> Bool
    ) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !(await condition()) {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for scheduler condition.")
                throw CancellationError()
            }
            try await Task.sleep(for: pollInterval)
        }
    }

    @Test func priorityOrderingLIFOInteractiveFIFOBackgroundAndBoost() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let blockerStarted = Gate()
        let releaseBlocker = Gate()
        let order = OSAllocatedUnfairLock<[String]>(initialState: [])

        let blockerReq = try fixture.makeRequest(label: "blocker", weightClass: .heavy, priority: .interactive)
        let blockerTask = Task {
            try await scheduler.submit(blockerReq) { _ in
                blockerStarted.open()
                await releaseBlocker.wait()
                return "blocker"
            }
        }
        await blockerStarted.wait()

        // Enqueue jobs behind the occupied heavy slot in deterministic sequence:
        // bg1 (sourceB, will be boosted), bg2 (sourceA), sel1, int1, int2
        let bg1Req = try fixture.makeRequest(label: "bg1", source: fixture.sourceB, weightClass: .heavy, priority: .background)
        let bg2Req = try fixture.makeRequest(label: "bg2", source: fixture.sourceA, weightClass: .heavy, priority: .background)
        let selReq = try fixture.makeRequest(label: "sel", source: fixture.sourceA, weightClass: .heavy, priority: .selection)
        let int1Req = try fixture.makeRequest(label: "int1", source: fixture.sourceA, weightClass: .heavy, priority: .interactive)
        let int2Req = try fixture.makeRequest(label: "int2", source: fixture.sourceA, weightClass: .heavy, priority: .interactive)

        let tBg1 = Task { try await scheduler.submit(bg1Req) { _ in order.withLock { $0.append("bg1") }; return 1 } }
        try await waitUntil { await scheduler.activeJobs().contains { $0.id == bg1Req.id } }
        let tBg2 = Task { try await scheduler.submit(bg2Req) { _ in order.withLock { $0.append("bg2") }; return 2 } }
        try await waitUntil { await scheduler.activeJobs().contains { $0.id == bg2Req.id } }
        let tSel = Task { try await scheduler.submit(selReq) { _ in order.withLock { $0.append("sel") }; return 3 } }
        try await waitUntil { await scheduler.activeJobs().contains { $0.id == selReq.id } }
        let tInt1 = Task { try await scheduler.submit(int1Req) { _ in order.withLock { $0.append("int1") }; return 4 } }
        try await waitUntil { await scheduler.activeJobs().contains { $0.id == int1Req.id } }
        let tInt2 = Task { try await scheduler.submit(int2Req) { _ in order.withLock { $0.append("int2") }; return 5 } }
        try await waitUntil { await scheduler.activeJobs().contains { $0.id == int2Req.id } }

        // Boost sourceB -> promotes bg1 to .interactive with newest boostSequence!
        await scheduler.boost(sourceURL: fixture.sourceB)

        releaseBlocker.open()
        _ = try await (blockerTask.value, tBg1.value, tBg2.value, tSel.value, tInt1.value, tInt2.value)

        // Expected order: bg1 (most recently boosted interactive) -> int2 -> int1 (LIFO) -> sel -> bg2 (FIFO)
        #expect(order.withLock { $0 } == ["bg1", "int2", "int1", "sel", "bg2"])
    }

    @Test func concurrencyCapsOn16GBAnd8GB() async throws {
        let fixture = try Fixture()

        // 16 GB: max 1 heavy + max 2 light/medium simultaneously.
        let sched16 = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )
        let stats16 = OSAllocatedUnfairLock<(heavy: Int, nonHeavy: Int, maxHeavy: Int, maxNonHeavy: Int, maxTotal: Int)>(
            initialState: (0, 0, 0, 0, 0)
        )
        let releaseWave16 = Gate()
        let wave16Reached = Gate()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<2 {
                let req = try fixture.makeRequest(label: "h16-\(i)", weightClass: .heavy, priority: .interactive)
                group.addTask {
                    try await sched16.submit(req) { _ in
                        let full = stats16.withLock { s -> Bool in
                            s.heavy += 1
                            s.maxHeavy = max(s.maxHeavy, s.heavy)
                            s.maxTotal = max(s.maxTotal, s.heavy + s.nonHeavy)
                            return s.heavy == 1 && s.nonHeavy == 2
                        }
                        if full { wave16Reached.open() }
                        await releaseWave16.wait()
                        stats16.withLock { $0.heavy -= 1 }
                    }
                }
            }
            for i in 0..<4 {
                let req = try fixture.makeRequest(label: "m16-\(i)", weightClass: i % 2 == 0 ? .medium : .light, priority: .interactive)
                group.addTask {
                    try await sched16.submit(req) { _ in
                        let full = stats16.withLock { s -> Bool in
                            s.nonHeavy += 1
                            s.maxNonHeavy = max(s.maxNonHeavy, s.nonHeavy)
                            s.maxTotal = max(s.maxTotal, s.heavy + s.nonHeavy)
                            return s.heavy == 1 && s.nonHeavy == 2
                        }
                        if full { wave16Reached.open() }
                        await releaseWave16.wait()
                        stats16.withLock { $0.nonHeavy -= 1 }
                    }
                }
            }
            // Wait until all 6 jobs are registered and 1 heavy + 2 non-heavy are concurrently running.
            await wave16Reached.wait()
            try await waitUntil { await sched16.activeJobs().count == 6 }
            let activeSnap = await sched16.activeJobs()
            #expect(activeSnap.filter { $0.state == .running }.count == 3)
            #expect(activeSnap.filter { $0.state == .queued }.count == 3)
            releaseWave16.open()
            try await group.waitForAll()
        }
        let s16 = stats16.withLock { $0 }
        #expect(s16.maxHeavy == 1)
        #expect(s16.maxNonHeavy == 2)
        #expect(s16.maxTotal == 3)

        // 8 GB: max 1 light/medium, AND heavy + medium are mutually exclusive!
        let sched8 = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 8 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )
        let stats8 = OSAllocatedUnfairLock<(heavy: Int, medium: Int, light: Int, heavyMedOverlap: Bool, maxNonHeavy: Int)>(
            initialState: (0, 0, 0, false, 0)
        )
        let release8 = Gate()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<2 {
                let req = try fixture.makeRequest(label: "h8-\(i)", weightClass: .heavy, priority: .interactive)
                group.addTask {
                    try await sched8.submit(req) { _ in
                        stats8.withLock {
                            $0.heavy += 1
                            if $0.heavy > 0 && $0.medium > 0 { $0.heavyMedOverlap = true }
                        }
                        await release8.wait()
                        stats8.withLock { $0.heavy -= 1 }
                    }
                }
            }
            for i in 0..<2 {
                let req = try fixture.makeRequest(label: "med8-\(i)", weightClass: .medium, priority: .interactive)
                group.addTask {
                    try await sched8.submit(req) { _ in
                        stats8.withLock {
                            $0.medium += 1
                            if $0.heavy > 0 && $0.medium > 0 { $0.heavyMedOverlap = true }
                            $0.maxNonHeavy = max($0.maxNonHeavy, $0.medium + $0.light)
                        }
                        await release8.wait()
                        stats8.withLock { $0.medium -= 1 }
                    }
                }
            }
            for i in 0..<2 {
                let req = try fixture.makeRequest(label: "light8-\(i)", weightClass: .light, priority: .interactive)
                group.addTask {
                    try await sched8.submit(req) { _ in
                        stats8.withLock {
                            $0.light += 1
                            $0.maxNonHeavy = max($0.maxNonHeavy, $0.medium + $0.light)
                        }
                        await release8.wait()
                        stats8.withLock { $0.light -= 1 }
                    }
                }
            }
            try await waitUntil { await sched8.activeJobs().count == 6 }
            release8.open()
            try await group.waitForAll()
        }
        let s8 = stats8.withLock { $0 }
        #expect(!s8.heavyMedOverlap)
        #expect(s8.maxNonHeavy <= 1)
    }

    @Test func digestCoalescingEscalationAndRefCountedCancellation() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let started = Gate()
        let finish = Gate()
        let runs = OSAllocatedUnfairLock<Int>(initialState: 0)

        let reqBg = try fixture.makeRequest(label: "same-digest", weightClass: .light, priority: .background)
        var reqInt = reqBg
        reqInt.priority = .interactive

        let sub1 = Task {
            try await scheduler.submit(reqBg) { _ in
                runs.withLock { $0 += 1 }
                started.open()
                await finish.wait()
                return 42
            }
        }
        await started.wait()

        let sub2 = Task {
            try await scheduler.submit(reqInt) { _ in
                runs.withLock { $0 += 1 }
                return 99
            }
        }
        try await waitUntil { await scheduler.activeJobs().first?.subscriberCount == 2 }

        let snapshot = await scheduler.activeJobs()
        #expect(snapshot.count == 1)
        #expect(snapshot[0].subscriberCount == 2)
        #expect(snapshot[0].priority == .interactive)

        // Cancel only sub1: sub1 throws CancellationError, work continues for sub2!
        sub1.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await sub1.value
        }

        finish.open()
        let value = try await sub2.value
        #expect(value == 42)
        #expect(runs.withLock { $0 } == 1)

        // Now cancel ALL subscribers: worker task must cancel cleanly.
        let started2 = Gate()
        let workerCancelled = Gate()
        let reqCancel = try fixture.makeRequest(label: "cancel-all", weightClass: .light, priority: .interactive)
        let c1 = Task {
            try await scheduler.submit(reqCancel) { _ in
                started2.open()
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    workerCancelled.open()
                    throw CancellationError()
                }
                return 1
            }
        }
        await started2.wait()
        let c2 = Task { try await scheduler.submit(reqCancel) { _ in 2 } }
        try await waitUntil { await scheduler.activeJobs().first?.subscriberCount == 2 }

        c1.cancel()
        c2.cancel()
        await #expect(throws: CancellationError.self) { _ = try await c1.value }
        await #expect(throws: CancellationError.self) { _ = try await c2.value }
        await workerCancelled.wait()
    }

    @Test func submitCachedShortCircuitsCacheHits() async throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.cacheDir)
        let scheduler = AnalysisScheduler(
            cache: cache,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let events = OSAllocatedUnfairLock<[AnalysisJobEvent]>(initialState: [])
        await scheduler.setEventHandler { _, event in
            events.withLock { $0.append(event) }
        }

        let runs = OSAllocatedUnfairLock<Int>(initialState: 0)
        let req = try fixture.makeRequest(label: "cached-job", weightClass: .light, priority: .interactive)
        let payload = Data("cached-analysis-result".utf8)

        let first = try await scheduler.submitCached(req) { _ in
            runs.withLock { $0 += 1 }
            return payload
        }
        #expect(first == payload)
        #expect(runs.withLock { $0 } == 1)
        let eventsAfterFirst = events.withLock { $0.count }
        #expect(eventsAfterFirst >= 2)

        // Second call hits cache without executing work or emitting events.
        let second = try await scheduler.submitCached(req) { _ in
            runs.withLock { $0 += 1 }
            return Data("should-not-run".utf8)
        }
        #expect(second == payload)
        #expect(runs.withLock { $0 } == 1)
        #expect(events.withLock { $0.count } == eventsAfterFirst)
    }

    @Test func resourcePolicyCheckpointsHysteresisAndRunNow() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            pauseOnLowPowerMode: true,
            thermalResumeHysteresis: .milliseconds(50),
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let events = OSAllocatedUnfairLock<[AnalysisJobEvent]>(initialState: [])
        await scheduler.setEventHandler { _, event in
            events.withLock { $0.append(event) }
        }

        // 1. Low Power Mode pauses background at checkpoint while interactive runs; LPM-off resumes immediately.
        let step1 = Gate()
        let allowCheckpoint = Gate()
        let bgReq = try fixture.makeRequest(label: "lpm-bg", weightClass: .light, priority: .background)
        let bgTask = Task {
            try await scheduler.submit(bgReq) { ctx in
                ctx.reportProgress(AnalysisProgress(fraction: 0.25, stage: "Step 1"))
                step1.open()
                await allowCheckpoint.wait()
                try await ctx.checkpoint()
                ctx.reportProgress(AnalysisProgress(fraction: 1.0, stage: "Done"))
                return "bg-done"
            }
        }
        await step1.wait()
        await scheduler.setLowPowerMode(true)
        allowCheckpoint.open()
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.lowPowerMode) }

        let pausedSnapshot = await scheduler.activeJobs()
        #expect(pausedSnapshot.first?.state == .paused(.lowPowerMode))

        // Interactive still runs while LPM is active!
        let intReq = try fixture.makeRequest(label: "lpm-int", weightClass: .light, priority: .interactive)
        let intResult = try await scheduler.submit(intReq) { _ in "int-ok" }
        #expect(intResult == "int-ok")

        // Turning LPM off resumes immediately!
        await scheduler.setLowPowerMode(false)
        #expect(try await bgTask.value == "bg-done")

        // 1b. Thermal .serious pauses background/selection and caps interactive to max 1 concurrent.
        await scheduler.setThermalState(.serious)
        let seriousBgReq = try fixture.makeRequest(label: "serious-bg", weightClass: .light, priority: .selection)
        let seriousBgTask = Task { try await scheduler.submit(seriousBgReq) { _ in "serious-bg-done" } }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.thermalSerious) }
        #expect(await scheduler.activeJobs().first?.state == .paused(.thermalSerious))

        let seriousIntConcurrency = OSAllocatedUnfairLock<(cur: Int, max: Int)>(initialState: (0, 0))
        let firstSeriousStarted = Gate()
        let releaseSerious = Gate()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<2 {
                let req = try fixture.makeRequest(label: "serious-int-\(i)", weightClass: .light, priority: .interactive)
                group.addTask {
                    try await scheduler.submit(req) { _ in
                        seriousIntConcurrency.withLock {
                            $0.cur += 1
                            $0.max = max($0.max, $0.cur)
                        }
                        firstSeriousStarted.open()
                        await releaseSerious.wait()
                        seriousIntConcurrency.withLock { $0.cur -= 1 }
                    }
                }
            }
            await firstSeriousStarted.wait()
            try await waitUntil {
                let jobs = await scheduler.activeJobs()
                return jobs.filter { $0.priority == .interactive }.count == 2
            }
            let interactiveJobs = await scheduler.activeJobs().filter { $0.priority == .interactive }
            #expect(interactiveJobs.filter { $0.state == .running }.count == 1)
            #expect(interactiveJobs.filter { $0.state == .queued }.count == 1)
            releaseSerious.open()
            try await group.waitForAll()
        }
        #expect(seriousIntConcurrency.withLock { $0.max } == 1)

        await scheduler.setThermalState(.nominal)
        #expect(try await seriousBgTask.value == "serious-bg-done")

        // 2. Thermal .critical pauses interactive too; cooling waits hysteresis; runNow overrides immediately.
        await scheduler.setThermalState(.critical)
        let critReq = try fixture.makeRequest(label: "crit-int", weightClass: .light, priority: .interactive)
        let critTask = Task {
            try await scheduler.submit(critReq) { ctx in
                try await ctx.checkpoint()
                return "crit-done"
            }
        }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.thermalCritical) }
        #expect(await scheduler.activeJobs().first?.state == .paused(.thermalCritical))

        // Drop thermal back to .nominal -> still held during 50 ms hysteresis!
        await scheduler.setThermalState(.nominal)
        try await Task.sleep(for: .milliseconds(15))
        #expect(await scheduler.activeJobs().first?.state == .paused(.thermalCritical))

        // Wait past 50 ms hysteresis -> automatically resumes and finishes!
        #expect(try await critTask.value == "crit-done")

        // 3. runNow overrides active thermal .critical immediately.
        await scheduler.setThermalState(.critical)
        let overrideReq = try fixture.makeRequest(label: "run-now", weightClass: .light, priority: .background)
        let overrideTask = Task {
            try await scheduler.submit(overrideReq) { ctx in
                try await ctx.checkpoint()
                return "override-ok"
            }
        }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.thermalCritical) }
        #expect(await scheduler.activeJobs().first?.state == .paused(.thermalCritical))
        await scheduler.runNow(jobID: overrideReq.id)
        #expect(try await overrideTask.value == "override-ok")

        // 4. Memory pressure critical pauses background and resumes immediately when cleared.
        await scheduler.setThermalState(.nominal)
        let probeAfterThermalReq = try fixture.makeRequest(label: "thermal-clear-probe", weightClass: .light, priority: .background)
        #expect(try await scheduler.submit(probeAfterThermalReq) { _ in "ready" } == "ready")
        await scheduler.setMemoryPressureCritical(true)
        let memReq = try fixture.makeRequest(label: "mem-bg", weightClass: .light, priority: .selection)
        let memTask = Task {
            try await scheduler.submit(memReq) { _ in "mem-ok" }
        }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.memoryPressure) }
        #expect(await scheduler.activeJobs().first?.state == .paused(.memoryPressure))
        await scheduler.setMemoryPressureCritical(false)
        #expect(try await memTask.value == "mem-ok")

        let recordedEvents = events.withLock { $0 }
        #expect(recordedEvents.contains(.paused(.lowPowerMode)))
        #expect(recordedEvents.contains(.resumed))
        #expect(recordedEvents.contains(.completed))
    }

    @Test func checkpointResumeRespectsConcurrencyCapForClearRunNowAndBoost() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            pauseOnLowPowerMode: true,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        enum ResumeTrigger {
            case clearPause
            case runNow
            case boost
        }

        for (index, trigger) in [ResumeTrigger.clearPause, .runNow, .boost].enumerated() {
            let concurrency = OSAllocatedUnfairLock<(cur: Int, max: Int)>(initialState: (0, 0))
            let h1AtGate = Gate()
            let allowH1Checkpoint = Gate()
            let h1Resumed = Gate()
            let h2Started = Gate()
            let releaseH2 = Gate()

            let h1Req = try fixture.makeRequest(
                label: "cap-h1-\(index)",
                source: fixture.sourceB,
                weightClass: .heavy,
                priority: .background
            )
            let h2Req = try fixture.makeRequest(
                label: "cap-h2-\(index)",
                source: fixture.sourceA,
                weightClass: .heavy,
                priority: .interactive
            )

            let h1Task = Task {
                try await scheduler.submit(h1Req) { ctx in
                    concurrency.withLock {
                        $0.cur += 1
                        $0.max = max($0.max, $0.cur)
                    }
                    h1AtGate.open()
                    await allowH1Checkpoint.wait()
                    // Release slot count before parking so we observe whether H1 resumes while H2 runs.
                    concurrency.withLock { $0.cur -= 1 }
                    try await ctx.checkpoint()
                    concurrency.withLock {
                        $0.cur += 1
                        $0.max = max($0.max, $0.cur)
                    }
                    h1Resumed.open()
                    concurrency.withLock { $0.cur -= 1 }
                    return "h1-done"
                }
            }

            await h1AtGate.wait()
            await scheduler.setLowPowerMode(true)
            allowH1Checkpoint.open()
            try await waitUntil {
                await scheduler.activeJobs().first(where: { $0.id == h1Req.id })?.state == .paused(.lowPowerMode)
            }

            // Start interactive heavy job H2 occupying the single heavy slot.
            let h2Task = Task {
                try await scheduler.submit(h2Req) { _ in
                    concurrency.withLock {
                        $0.cur += 1
                        $0.max = max($0.max, $0.cur)
                    }
                    h2Started.open()
                    await releaseH2.wait()
                    concurrency.withLock { $0.cur -= 1 }
                    return "h2-done"
                }
            }
            await h2Started.wait()

            // Trigger unpause while H2 still occupies the heavy slot.
            switch trigger {
            case .clearPause:
                await scheduler.setLowPowerMode(false)
            case .runNow:
                await scheduler.runNow(jobID: h1Req.id)
            case .boost:
                await scheduler.boost(sourceURL: fixture.sourceB)
            }

            // H1 must stay waiting (queued) and NOT run concurrently with H2.
            let snapWhileH2Runs = await scheduler.activeJobs()
            #expect(snapWhileH2Runs.first(where: { $0.id == h2Req.id })?.state == .running)
            #expect(snapWhileH2Runs.first(where: { $0.id == h1Req.id })?.state == .queued)
            #expect(concurrency.withLock { $0.max } == 1)

            // Release H2 -> H1 now acquires the heavy slot, resumes, and finishes.
            releaseH2.open()
            #expect(try await h2Task.value == "h2-done")
            await h1Resumed.wait()
            #expect(try await h1Task.value == "h1-done")
            #expect(concurrency.withLock { $0.max } == 1)

            await scheduler.setLowPowerMode(false)
        }
    }

    @Test func cancelledHeavyWorkerDrainsBeforeNextHeavyStarts() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let h1Started = Gate()
        let allowH1Exit = Gate()
        let h2Started = OSAllocatedUnfairLock<Bool>(initialState: false)
        let overlap = OSAllocatedUnfairLock<(active: Int, max: Int)>(initialState: (0, 0))

        let h1Req = try fixture.makeRequest(label: "drain-h1", weightClass: .heavy, priority: .interactive)
        let h2Req = try fixture.makeRequest(label: "drain-h2", weightClass: .heavy, priority: .interactive)

        let h1Task = Task {
            try await scheduler.submit(h1Req) { _ in
                overlap.withLock {
                    $0.active += 1
                    $0.max = max($0.max, $0.active)
                }
                h1Started.open()
                // Simulate a worker that finishes unwinding before exiting after cancellation.
                await allowH1Exit.wait()
                overlap.withLock { $0.active -= 1 }
                return "h1"
            }
        }
        await h1Started.wait()

        let h2Task = Task {
            try await scheduler.submit(h2Req) { _ in
                h2Started.withLock { $0 = true }
                overlap.withLock {
                    $0.active += 1
                    $0.max = max($0.max, $0.active)
                }
                overlap.withLock { $0.active -= 1 }
                return "h2"
            }
        }
        try await waitUntil { await scheduler.activeJobs().contains { $0.id == h2Req.id } }

        // Cancel H1's subscriber while H1's worker is still blocked on allowH1Exit.
        h1Task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await h1Task.value
        }

        // Wait until H1 is removed from activeJobs; H2 must STILL be queued while H1 drains.
        try await waitUntil { !(await scheduler.activeJobs().contains { $0.id == h1Req.id }) }
        try await Task.sleep(for: .milliseconds(10))
        #expect(!h2Started.withLock { $0 })
        #expect(await scheduler.activeJobs().first(where: { $0.id == h2Req.id })?.state == .queued)

        // Let H1 finish draining -> H2 now starts and completes with zero overlap.
        allowH1Exit.open()
        #expect(try await h2Task.value == "h2")
        #expect(overlap.withLock { $0.max } == 1)
    }

    @Test func coalescedTypeMismatchErrorFanOutAndCancelByJobID() async throws {
        struct SampleError: Error, Equatable {}

        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        // 1. Coalesced type mismatch: Int vs String on the same digest.
        let startedMismatch = Gate()
        let releaseMismatch = Gate()
        let mismatchReq = try fixture.makeRequest(label: "type-mismatch", weightClass: .light, priority: .interactive)

        let intSub = Task<Int, any Error> {
            try await scheduler.submit(mismatchReq) { _ in
                startedMismatch.open()
                await releaseMismatch.wait()
                return 123
            }
        }
        await startedMismatch.wait()

        let stringSub = Task<String, any Error> {
            try await scheduler.submit(mismatchReq) { _ in
                "unused"
            }
        }
        try await waitUntil { await scheduler.activeJobs().first?.subscriberCount == 2 }
        releaseMismatch.open()

        #expect(try await intSub.value == 123)
        let mismatchError = await #expect(throws: AnalysisSchedulerError.self) {
            _ = try await stringSub.value
        }
        if case .coalescedTypeMismatch(let digest, _, _) = mismatchError {
            #expect(digest == mismatchReq.cacheKey.digest)
        } else {
            Issue.record("Expected coalescedTypeMismatch error.")
        }

        // 2. Error fan-out to all coalesced subscribers.
        let startedErr = Gate()
        let releaseErr = Gate()
        let errReq = try fixture.makeRequest(label: "error-fanout", weightClass: .light, priority: .interactive)

        let errSub1 = Task<Int, any Error> {
            try await scheduler.submit(errReq) { _ in
                startedErr.open()
                await releaseErr.wait()
                throw SampleError()
            }
        }
        await startedErr.wait()
        let errSub2 = Task<Int, any Error> {
            try await scheduler.submit(errReq) { _ in 0 }
        }
        try await waitUntil { await scheduler.activeJobs().first?.subscriberCount == 2 }
        releaseErr.open()

        await #expect(throws: SampleError.self) { _ = try await errSub1.value }
        await #expect(throws: SampleError.self) { _ = try await errSub2.value }

        // 3. cancel(jobID:) cancels all subscribers and the worker cleanly.
        let startedCancel = Gate()
        let workerCancelled = Gate()
        let cancelReq = try fixture.makeRequest(label: "cancel-by-id", weightClass: .light, priority: .interactive)

        let cSub1 = Task<Int, any Error> {
            try await scheduler.submit(cancelReq) { _ in
                startedCancel.open()
                do {
                    try await Task.sleep(for: .seconds(10))
                } catch is CancellationError {
                    workerCancelled.open()
                    throw CancellationError()
                }
                return 1
            }
        }
        await startedCancel.wait()
        let cSub2 = Task<Int, any Error> {
            try await scheduler.submit(cancelReq) { _ in 2 }
        }
        try await waitUntil { await scheduler.activeJobs().first?.subscriberCount == 2 }

        await scheduler.cancel(jobID: cancelReq.id)
        await #expect(throws: CancellationError.self) { _ = try await cSub1.value }
        await #expect(throws: CancellationError.self) { _ = try await cSub2.value }
        await workerCancelled.wait()
        #expect(await scheduler.activeJobs().isEmpty)
    }

    @Test func thermalHysteresisIgnoresUnrelatedUpdatesAndStaleTimers() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            pauseOnLowPowerMode: true,
            thermalResumeHysteresis: .milliseconds(80),
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        // 1. Continuous unrelated setLowPowerMode / setMemoryPressureCritical / .fair <-> .nominal updates
        //    at 8 ms intervals during an 80 ms cooldown MUST NOT reset the timer (if reset, job would livelock).
        await scheduler.setThermalState(.critical)
        let req1 = try fixture.makeRequest(label: "hyst-unrelated", weightClass: .light, priority: .interactive)
        let task1 = Task { try await scheduler.submit(req1) { _ in "ok1" } }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.thermalCritical) }

        let pokes = OSAllocatedUnfairLock<Int>(initialState: 0)
        await scheduler.setThermalState(.nominal)
        let poker = Task {
            while !Task.isCancelled {
                await scheduler.setLowPowerMode(true)
                await scheduler.setLowPowerMode(false)
                await scheduler.setMemoryPressureCritical(true)
                await scheduler.setMemoryPressureCritical(false)
                await scheduler.setThermalState(.fair)
                await scheduler.setThermalState(.nominal)
                pokes.withLock { $0 += 1 }
                try? await Task.sleep(for: .milliseconds(8))
            }
        }
        defer { poker.cancel() }

        let cooldownStart = ContinuousClock.now
        #expect(try await task1.value == "ok1")
        poker.cancel()
        #expect(pokes.withLock { $0 } >= 2)
        #expect(cooldownStart.duration(to: .now) < .seconds(2))

        // 2. Rapid .critical -> .nominal -> .critical -> .nominal must NOT let timer 1 resume early.
        await scheduler.setThermalState(.critical)
        let req2 = try fixture.makeRequest(label: "hyst-retrigger", weightClass: .light, priority: .interactive)
        let task2 = Task { try await scheduler.submit(req2) { _ in "ok2" } }
        try await waitUntil { await scheduler.activeJobs().first?.state == .paused(.thermalCritical) }

        // Start timer 1 (80 ms), wait 45 ms, spike back to .critical and cool again (timer 2: 80 ms).
        await scheduler.setThermalState(.nominal)
        try await Task.sleep(for: .milliseconds(45))
        await scheduler.setThermalState(.critical)
        await scheduler.setThermalState(.nominal)

        // 45 ms after timer 2 started = 90 ms after timer 1 started (past timer 1, before timer 2).
        try await Task.sleep(for: .milliseconds(45))
        #expect(await scheduler.activeJobs().first?.state == .paused(.thermalCritical))

        // Eventually timer 2 completes and job finishes.
        #expect(try await task2.value == "ok2")
    }

    @Test func submitCachedGenerationFencePreventsResurrectingClearedResult() async throws {
        let fixture = try Fixture()
        let cache = AnalysisCache(directory: fixture.cacheDir)
        let scheduler = AnalysisScheduler(
            cache: cache,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let started = Gate()
        let release = Gate()
        let req = try fixture.makeRequest(label: "gen-fence", weightClass: .light, priority: .interactive)
        let payload = Data("stale-after-clear".utf8)

        let task = Task {
            try await scheduler.submitCached(req) { _ in
                started.open()
                await release.wait()
                return payload
            }
        }
        await started.wait()

        // Clear cache while work is in flight, advancing the cache generation.
        _ = try cache.clear()

        release.open()
        let returned = try await task.value
        #expect(returned == payload)
        // Result MUST NOT be resurrected into the cleared cache.
        let hitsAfterClear = try cache.get([req.cacheKey]).hits
        let statsAfterClear = try cache.stats()
        #expect(hitsAfterClear.isEmpty)
        #expect(statsAfterClear.entries == 0)
    }

    @Test func pauseReasonLabelsSlugsAndCodableRoundTrip() throws {
        let cases: [(AnalysisScheduler.PauseReason, String, String, String, Bool)] = [
            (.lowPowerMode, "Low Power Mode", "Paused · Low Power Mode", "low-power-mode", true),
            (.thermalState, "Mac is warm", "Paused · Mac is warm", "thermal", true),
            (.memoryPressure, "Low memory", "Paused · Low memory", "memory-pressure", true),
            (.playbackActive, "playing", "Paused · playing", "playing", true),
            (.userPaused, "Paused", "Paused", "user", false),
        ]

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for (reason, expectedLabel, expectedStatusLine, expectedSlug, expectedSystem) in cases {
            #expect(reason.label == expectedLabel)
            #expect(reason.statusLine == expectedStatusLine)
            #expect(reason.cliSlug == expectedSlug)
            #expect(reason.isSystemCondition == expectedSystem)

            let parsed = AnalysisScheduler.PauseReason(cliSlug: expectedSlug)
            #expect(parsed == reason)

            let encoded = try encoder.encode(reason)
            let decoded = try decoder.decode(AnalysisScheduler.PauseReason.self, from: encoded)
            #expect(decoded == reason)
        }

        #expect(AnalysisPauseReason.lowPowerMode.pauseReason == .lowPowerMode)
        #expect(AnalysisPauseReason.thermalSerious.pauseReason == .thermalState)
        #expect(AnalysisPauseReason.thermalCritical.pauseReason == .thermalState)
        #expect(AnalysisPauseReason.memoryPressure.pauseReason == .memoryPressure)
        #expect(AnalysisPauseReason.playbackActive.pauseReason == .playbackActive)
        #expect(AnalysisPauseReason.userPaused.pauseReason == .userPaused)
        #expect(AnalysisPauseReason.userPaused.statusLine == "Paused")
        #expect(AnalysisPauseReason.memoryPressure.statusLine == "Paused · Low memory")
        #expect(AnalysisPauseReason.playbackActive.statusLine == "Paused · playing")
    }

    @Test func playbackActivePausesBackgroundAndRunAllPausedNowResumes() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            pauseOnLowPowerMode: true,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        await scheduler.setPlaybackActive(true)

        let bg1Req = try fixture.makeRequest(label: "play-bg-1", source: fixture.sourceA, weightClass: .light, priority: .background)
        let bg2Req = try fixture.makeRequest(label: "play-bg-2", source: fixture.sourceB, weightClass: .light, priority: .selection)
        let bg1Task = Task { try await scheduler.submit(bg1Req) { _ in "bg1-ok" } }
        let bg2Task = Task { try await scheduler.submit(bg2Req) { _ in "bg2-ok" } }

        try await waitUntil {
            let jobs = await scheduler.activeJobs()
            return jobs.count == 2 && jobs.allSatisfy { $0.state == .paused(.playbackActive) }
        }

        let pausedSnapshots = await scheduler.activeJobs()
        #expect(pausedSnapshots.allSatisfy { $0.pauseReason == .playbackActive })

        // Interactive work still executes during active playback.
        let intReq = try fixture.makeRequest(label: "play-int", weightClass: .light, priority: .interactive)
        let intResult = try await scheduler.submit(intReq) { _ in "int-ok" }
        #expect(intResult == "int-ok")

        let summary = await scheduler.statusSummary()
        #expect(summary.pausedCount == 2)
        #expect(summary.pauseReason == .playbackActive)
        #expect(summary.pausedByReason["playing"] == 2)
        #expect(summary.isPlaybackActive)

        // Filtering by an unrelated reason releases nothing.
        let skipped = await scheduler.runAllPausedNow(reason: .lowPowerMode)
        #expect(skipped.isEmpty)

        // Run All Now for playback releases both paused background jobs immediately.
        let released = await scheduler.runAllPausedNow(reason: .playbackActive)
        #expect(Set(released) == Set([bg1Req.id, bg2Req.id]))

        let bg1Result = try await bg1Task.value
        let bg2Result = try await bg2Task.value
        #expect(bg1Result == "bg1-ok")
        #expect(bg2Result == "bg2-ok")

        await scheduler.setPlaybackActive(false)
        let afterClear = await scheduler.statusSummary()
        #expect(afterClear.pausedCount == 0)
        #expect(afterClear.pauseReason == nil)
        #expect(!afterClear.isPlaybackActive)
    }

    @Test func userPauseResumeAndRunNowOverrideHoldsCleanly() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            pauseOnLowPowerMode: true,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        // 1. Pause a running job at checkpoint -> resume respects active LPM -> runNow overrides both.
        let started = Gate()
        let allowCheckpoint = Gate()
        let req1 = try fixture.makeRequest(label: "user-pause-running", weightClass: .light, priority: .background)
        let task1 = Task {
            try await scheduler.submit(req1) { ctx in
                started.open()
                await allowCheckpoint.wait()
                try await ctx.checkpoint()
                return "resumed-ok"
            }
        }
        await started.wait()
        await scheduler.pause(jobID: req1.id)
        allowCheckpoint.open()

        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req1.id })?.state == .paused(.userPaused)
        }
        let userPausedSnap = await scheduler.activeJobs().first(where: { $0.id == req1.id })
        #expect(userPausedSnap?.pauseReason == .userPaused)

        // Enabling LPM then calling resume(jobID:) clears user pause but transitions to LPM hold.
        await scheduler.setLowPowerMode(true)
        await scheduler.resume(jobID: req1.id)
        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req1.id })?.state == .paused(.lowPowerMode)
        }
        let lpmSnap = await scheduler.activeJobs().first(where: { $0.id == req1.id })
        #expect(lpmSnap?.pauseReason == .lowPowerMode)

        // runNow(jobID:) overrides LPM immediately.
        await scheduler.runNow(jobID: req1.id)
        let result1 = try await task1.value
        #expect(result1 == "resumed-ok")

        // 2. Unfiltered runAllPausedNow() releases both user-paused and LPM-paused jobs together.
        let userReq = try fixture.makeRequest(label: "mix-user", source: fixture.sourceA, weightClass: .light, priority: .interactive)
        let lpmReq = try fixture.makeRequest(label: "mix-lpm", source: fixture.sourceB, weightClass: .light, priority: .background)
        let userStarted = Gate()
        let allowUserCheckpoint = Gate()

        let userTask = Task {
            try await scheduler.submit(userReq) { ctx in
                userStarted.open()
                await allowUserCheckpoint.wait()
                try await ctx.checkpoint()
                return "user-ok"
            }
        }
        await userStarted.wait()
        await scheduler.pause(jobID: userReq.id)
        allowUserCheckpoint.open()

        let lpmTask = Task {
            try await scheduler.submit(lpmReq) { _ in "lpm-ok" }
        }

        try await waitUntil {
            let jobs = await scheduler.activeJobs()
            let hasUser = jobs.contains { $0.id == userReq.id && $0.pauseReason == .userPaused }
            let hasLPM = jobs.contains { $0.id == lpmReq.id && $0.pauseReason == .lowPowerMode }
            return hasUser && hasLPM
        }

        let releasedAll = await scheduler.runAllPausedNow()
        #expect(Set(releasedAll) == Set([userReq.id, lpmReq.id]))

        let userOut = try await userTask.value
        let lpmOut = try await lpmTask.value
        #expect(userOut == "user-ok")
        #expect(lpmOut == "lpm-ok")

        await scheduler.setLowPowerMode(false)
    }

    @Test func queuedJobsEmitPausedAndResumedEvents() async throws {
        let fixture = try Fixture()
        let scheduler = AnalysisScheduler(
            cache: nil,
            physicalMemoryBytes: 16 * 1024 * 1024 * 1024,
            pauseOnLowPowerMode: true,
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        let eventsByJob = OSAllocatedUnfairLock<[UUID: [AnalysisJobEvent]]>(initialState: [:])
        await scheduler.setEventHandler { jobID, event in
            eventsByJob.withLock { $0[jobID, default: []].append(event) }
        }

        // 1. Entering under an active playback hold emits .queued -> .paused(.playbackActive),
        //    and clearing playback emits .resumed before starting and completing.
        await scheduler.setPlaybackActive(true)
        let req1 = try fixture.makeRequest(label: "queued-enter-paused", source: fixture.sourceA, weightClass: .light, priority: .background)
        let task1 = Task { try await scheduler.submit(req1) { _ in "queued-ok-1" } }

        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req1.id })?.state == .paused(.playbackActive)
        }
        let initialEvents = eventsByJob.withLock { $0[req1.id] ?? [] }
        #expect(initialEvents == [.queued, .paused(.playbackActive)])

        await scheduler.setPlaybackActive(false)
        #expect(try await task1.value == "queued-ok-1")
        let finalEvents1 = eventsByJob.withLock { $0[req1.id] ?? [] }
        #expect(finalEvents1 == [.queued, .paused(.playbackActive), .resumed, .started, .completed])

        // 2. A job already queued behind an occupied heavy slot emits .paused / reason change / .resumed
        //    as system conditions toggle while it remains queued.
        let blockerStarted = Gate()
        let releaseBlocker = Gate()
        let blockerReq = try fixture.makeRequest(label: "queued-blocker", source: fixture.sourceA, weightClass: .heavy, priority: .interactive)
        let blockerTask = Task {
            try await scheduler.submit(blockerReq) { _ in
                blockerStarted.open()
                await releaseBlocker.wait()
                return "blocker"
            }
        }
        await blockerStarted.wait()

        let req2 = try fixture.makeRequest(label: "queued-mid-hold", source: fixture.sourceB, weightClass: .heavy, priority: .background)
        let task2 = Task { try await scheduler.submit(req2) { _ in "queued-ok-2" } }
        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req2.id })?.state == .queued
        }

        await scheduler.setLowPowerMode(true)
        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req2.id })?.state == .paused(.lowPowerMode)
        }
        await scheduler.setMemoryPressureCritical(true)
        try await waitUntil {
            let job = await scheduler.activeJobs().first(where: { $0.id == req2.id })
            return job?.state == .paused(.memoryPressure) && job?.pauseReason == .memoryPressure
        }
        await scheduler.setMemoryPressureCritical(false)
        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req2.id })?.state == .paused(.lowPowerMode)
        }
        await scheduler.setLowPowerMode(false)
        try await waitUntil {
            await scheduler.activeJobs().first(where: { $0.id == req2.id })?.state == .queued
        }

        let midEvents = eventsByJob.withLock { $0[req2.id] ?? [] }
        #expect(midEvents == [
            .queued,
            .paused(.lowPowerMode),
            .paused(.memoryPressure),
            .paused(.lowPowerMode),
            .resumed,
        ])

        releaseBlocker.open()
        _ = try await blockerTask.value
        #expect(try await task2.value == "queued-ok-2")
    }
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct ModelDownloadResumePersistenceTests {
    private final class Gate: @unchecked Sendable {
        private let state = OSAllocatedUnfairLock<(opened: Bool, waiters: [CheckedContinuation<Void, Never>])>(
            initialState: (false, [])
        )

        func wait() async {
            await withCheckedContinuation { cont in
                let shouldResumeNow = state.withLock { s -> Bool in
                    if s.opened { return true }
                    s.waiters.append(cont)
                    return false
                }
                if shouldResumeNow { cont.resume() }
            }
        }

        func open() {
            let waiters = state.withLock { s -> [CheckedContinuation<Void, Never>] in
                s.opened = true
                let list = s.waiters
                s.waiters.removeAll()
                return list
            }
            for w in waiters { w.resume() }
        }
    }

    private final class PausableStubURLProtocol: URLProtocol, @unchecked Sendable {
        enum Action: Sendable {
            case partialHold(statusCode: Int, headers: [String: String], chunk: Data)
            case complete(statusCode: Int, headers: [String: String], chunk: Data)
        }

        typealias Handler = @Sendable (URLRequest) -> Action

        private static let handlers = OSAllocatedUnfairLock<[String: Handler]>(initialState: [:])

        static func register(prefix: String, handler: @escaping Handler) {
            handlers.withLock { $0[prefix] = handler }
        }

        static func unregister(prefix: String) {
            handlers.withLock { _ = $0.removeValue(forKey: prefix) }
        }

        static func makeConfiguration() -> URLSessionConfiguration {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [PausableStubURLProtocol.self]
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            return config
        }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            let handler: Handler? = Self.handlers.withLock { table in
                table.first { url.absoluteString.hasPrefix($0.key) }?.value
            }
            guard let handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
                return
            }

            switch handler(request) {
            case .partialHold(let statusCode, let headers, let chunk):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: chunk)
                // Intentionally leave loading open until cancelled/paused via stopLoading().

            case .complete(let statusCode, let headers, let chunk):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: headers
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: chunk)
                client?.urlProtocolDidFinishLoading(self)
            }
        }

        override func stopLoading() {}
    }

    @Test func resumeStorePersistsMetadataAndResumeDataAcrossReinit() throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-resume-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let url = try #require(URL(string: "https://huggingface.co/apple/model-test/weights.bin"))
        let partialURL = scratch.appending(path: "weights.bin.partial")
        let key = ModelDownloadResumeStore.key(for: url, partialURL: partialURL)
        let mockResumeData = Data("mock-urlsession-resume-plist".utf8)

        let store1 = ModelDownloadResumeStore(baseDirectory: scratch.appending(path: "resume", directoryHint: .isDirectory))
        let input = PersistedDownloadResume(
            key: key,
            url: url,
            partialPath: partialURL.standardizedFileURL.path,
            expectedBytes: 1024,
            bytesReceived: 512,
            modelID: "depth-v2",
            displayTitle: "Depth Anything V2 Small"
        )
        let saved = try store1.save(input, resumeData: mockResumeData)
        #expect(saved.hasSavedProgress)
        #expect(saved.fraction == 0.5)
        #expect(saved.resumeDataFileName != nil)

        // Simulate app relaunch with a new store instance pointing at the same base directory.
        let store2 = ModelDownloadResumeStore(baseDirectory: scratch.appending(path: "resume", directoryHint: .isDirectory))
        let all = store2.loadAll()
        #expect(all.count == 1)
        #expect(all.first?.modelID == "depth-v2")
        #expect(all.first?.displayTitle == "Depth Anything V2 Small")
        #expect(all.first?.bytesReceived == 512)

        let loaded = store2.load(forKey: key)
        #expect(loaded?.record.bytesReceived == 512)
        #expect(loaded?.resumeData == mockResumeData)

        store2.remove(forKey: key)
        #expect(store2.loadAll().isEmpty)
        #expect(store2.load(forKey: key) == nil)
    }

    @Test func transportPausePersistsBytesAndResumesFromSavedOffsetAcrossRelaunch() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-transport-pause-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let resumeDir = scratch.appending(path: "resume", directoryHint: .isDirectory)
        let partialURL = scratch.appending(path: "weights.bin.partial")
        let payload = Data((0..<128).map { UInt8($0) })
        let firstHalf = Data(payload.prefix(64))
        let secondHalf = Data(payload.dropFirst(64))

        let token = UUID().uuidString
        let prefix = "https://huggingface.co/apple/pause-resume-\(token)/"
        let url = try #require(URL(string: "\(prefix)weights.bin"))
        let recordedRanges = OSAllocatedUnfairLock<[String?]>(initialState: [])

        PausableStubURLProtocol.register(prefix: prefix) { request in
            let range = request.value(forHTTPHeaderField: "Range")
            recordedRanges.withLock { $0.append(range) }
            if range == "bytes=64-" {
                return .complete(
                    statusCode: 206,
                    headers: [
                        "Content-Type": "application/octet-stream",
                        "Content-Range": "bytes 64-127/128",
                        "Content-Length": "64",
                    ],
                    chunk: secondHalf
                )
            }
            return .partialHold(
                statusCode: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": "128",
                ],
                chunk: firstHalf
            )
        }
        defer { PausableStubURLProtocol.unregister(prefix: prefix) }

        // Session 1: download first 64 bytes, pause, and persist resume metadata to disk.
        let store1 = ModelDownloadResumeStore(baseDirectory: resumeDir)
        let transport1 = URLSessionModelTransport(
            configuration: PausableStubURLProtocol.makeConfiguration(),
            resumeStore: store1
        )
        let firstHalfWritten = Gate()
        let task1 = Task {
            defer { firstHalfWritten.open() }
            try await transport1.download(
                url: url,
                to: partialURL,
                expectedBytes: Int64(payload.count)
            ) { progress in
                if progress.bytesReceived >= 64 {
                    firstHalfWritten.open()
                }
            }
        }

        await firstHalfWritten.wait()
        let persisted = await transport1.pauseDownload(partialURL: partialURL)
        #expect(persisted != nil)
        #expect(persisted?.bytesReceived == 64)
        #expect(persisted?.expectedBytes == 128)

        var caughtCancellation = false
        do {
            try await task1.value
        } catch is CancellationError {
            caughtCancellation = true
        }
        #expect(caughtCancellation)

        // Session 2 (simulated relaunch): fresh store + transport sees saved resume and finishes via HTTP 206.
        let store2 = ModelDownloadResumeStore(baseDirectory: resumeDir)
        let transport2 = URLSessionModelTransport(
            configuration: PausableStubURLProtocol.makeConfiguration(),
            resumeStore: store2
        )
        let relaunchResumes = transport2.savedResumes()
        #expect(relaunchResumes.count == 1)
        #expect(relaunchResumes.first?.bytesReceived == 64)

        try await transport2.download(
            url: url,
            to: partialURL,
            expectedBytes: Int64(payload.count)
        ) { _ in }

        let finalData = try Data(contentsOf: partialURL)
        let ranges = recordedRanges.withLock { $0 }
        let remainingResumes = transport2.savedResumes()
        #expect(finalData == payload)
        #expect(ranges == [nil, "bytes=64-"])
        #expect(remainingResumes.isEmpty)
    }

    @Test func downloadResumableFallsBackWhenPersistedResumeDataIsStale() async throws {
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("lutty-stale-resumedata-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        let resumeDir = scratch.appending(path: "resume", directoryHint: .isDirectory)
        let partialURL = scratch.appending(path: "weights.bin.partial")
        let payload = Data((0..<96).map { UInt8($0) })
        let firstThird = Data(payload.prefix(32))
        let remainder = Data(payload.dropFirst(32))

        // Seed partial bytes on disk AND a stale/corrupt URLSession resumeData file (simulating OS temp purge after reboot).
        try firstThird.write(to: partialURL)

        let token = UUID().uuidString
        let prefix = "https://huggingface.co/apple/stale-resume-\(token)/"
        let url = try #require(URL(string: "\(prefix)weights.bin"))
        let key = ModelDownloadResumeStore.key(for: url, partialURL: partialURL)

        let store = ModelDownloadResumeStore(baseDirectory: resumeDir)
        _ = try store.save(
            PersistedDownloadResume(
                key: key,
                url: url,
                partialPath: partialURL.standardizedFileURL.path,
                expectedBytes: Int64(payload.count),
                bytesReceived: Int64(firstThird.count),
                modelID: "depth-v2",
                displayTitle: "Depth Anything V2 Small"
            ),
            resumeData: Data("corrupt-or-purged-resume-data".utf8)
        )

        let recordedRanges = OSAllocatedUnfairLock<[String?]>(initialState: [])
        PausableStubURLProtocol.register(prefix: prefix) { request in
            let range = request.value(forHTTPHeaderField: "Range")
            recordedRanges.withLock { $0.append(range) }
            if range == "bytes=32-" {
                return .complete(
                    statusCode: 206,
                    headers: [
                        "Content-Type": "application/octet-stream",
                        "Content-Range": "bytes 32-95/96",
                        "Content-Length": "64",
                    ],
                    chunk: remainder
                )
            }
            return .complete(
                statusCode: 200,
                headers: [
                    "Content-Type": "application/octet-stream",
                    "Content-Length": "96",
                ],
                chunk: payload
            )
        }
        defer { PausableStubURLProtocol.unregister(prefix: prefix) }

        let transport = URLSessionModelTransport(
            configuration: PausableStubURLProtocol.makeConfiguration(),
            resumeStore: store
        )
        try await transport.downloadResumable(
            key: key,
            modelID: "depth-v2",
            displayTitle: "Depth Anything V2 Small",
            url: url,
            to: partialURL,
            expectedBytes: Int64(payload.count)
        ) { _ in }

        #expect(try Data(contentsOf: partialURL) == payload)
        #expect(transport.savedResumes().isEmpty)
        #expect(recordedRanges.withLock { $0 }.contains("bytes=32-"))
    }
}
