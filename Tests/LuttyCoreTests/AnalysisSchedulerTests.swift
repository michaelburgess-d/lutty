import Foundation
import os
import Testing
@testable import LuttyCore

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
        pollInterval: Duration = .milliseconds(5),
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
            thermalResumeHysteresis: .milliseconds(120),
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

        // Drop thermal back to .nominal -> still held during 120 ms hysteresis!
        await scheduler.setThermalState(.nominal)
        try await Task.sleep(for: .milliseconds(30))
        #expect(await scheduler.activeJobs().first?.state == .paused(.thermalCritical))

        // Wait past 120 ms hysteresis -> automatically resumes and finishes!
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
        try await Task.sleep(for: .milliseconds(30))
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
            thermalResumeHysteresis: .milliseconds(220),
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )

        // 1. Continuous unrelated setLowPowerMode / setMemoryPressureCritical / .fair <-> .nominal updates
        //    at 25 ms intervals during a 220 ms cooldown MUST NOT reset the timer (if reset, job would livelock).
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
                try? await Task.sleep(for: .milliseconds(20))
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

        // Start timer 1 (220 ms), wait 140 ms, spike back to .critical and cool again (timer 2: 220 ms).
        await scheduler.setThermalState(.nominal)
        try await Task.sleep(for: .milliseconds(140))
        await scheduler.setThermalState(.critical)
        await scheduler.setThermalState(.nominal)

        // 110 ms after timer 2 started = 250 ms after timer 1 started (past timer 1, before timer 2).
        try await Task.sleep(for: .milliseconds(110))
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
        #expect(try cache.get([req.cacheKey]).hits.isEmpty)
        #expect(try cache.stats().entries == 0)
    }
}
