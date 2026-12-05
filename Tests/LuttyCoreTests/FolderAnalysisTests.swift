import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FolderAnalysisTests {
    @Test func cacheReuseSkipsDecodingOnSecondRun() async throws {
        let dir = try makeTempDir("cache-reuse")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let img1 = dir.appending(path: "frame1.png")
        let img2 = dir.appending(path: "frame2.png")
        try writeTinyPNG(img1, seed: 1)
        try writeTinyPNG(img2, seed: 2)

        let firstReaderCalls = Counter()
        let firstWorkDetected = OSAllocatedUnfairLock<Int>(initialState: 0)
        let firstRunner = FolderAnalysisRunner(
            cache: cache,
            metadataReader: { url in
                await firstReaderCalls.increment()
                return try await MediaMetadataReader.read(url)
            }
        )

        let firstReport = await firstRunner.run(
            urls: [img1, img2],
            onWorkDetected: { _ in
                firstWorkDetected.withLock { $0 += 1 }
            }
        )
        #expect(!firstReport.cancelled)
        #expect(firstReport.totalFiles == 2)
        #expect(firstReport.failedCount == 0)
        #expect(firstReport.cachedCount == 0)
        #expect(firstReport.newlyAnalyzedCount == 4) // 2 metadata + 2 cull
        #expect(await firstReaderCalls.value == 2)
        #expect(firstWorkDetected.withLock { $0 } == 1)

        let firstSteps = Dictionary(uniqueKeysWithValues: firstReport.steps.map { ($0.step, $0) })
        #expect(firstSteps[.metadata]?.status == .completed)
        #expect(firstSteps[.metadata]?.newlyAnalyzedCount == 2)
        #expect(firstSteps[.cull]?.status == .completed)
        #expect(firstSteps[.cull]?.newlyAnalyzedCount == 2)
        // PNG stills have no videos for Moments, so Moments completes immediately as skippedCached (0 eligible).
        #expect(firstSteps[.moments]?.status == .skippedCached)
        #expect(firstSteps[.moments]?.totalCount == 0)

        // When no moments analyzer plugin is supplied, Moments reports .unavailable.
        let withoutMoments = await FolderAnalysisRunner(
            cache: cache,
            steps: [.moments],
            momentsAnalyzer: nil
        ).run(urls: [img1, img2])
        #expect(withoutMoments.steps.first?.status == .unavailable)

        // Pre-check helpers report zero uncached items now.
        #expect(MediaMetadataReader.uncachedFiles([img1, img2], cache: cache).isEmpty)
        let cull = CullAnalyzer(cache: cache)
        #expect(try await cull.uncachedURLs([img1, img2]).isEmpty)

        // Second run must hit cache with zero metadata reader invocations and zero work-detected notifications.
        let secondReaderCalls = Counter()
        let secondWorkDetected = OSAllocatedUnfairLock<Int>(initialState: 0)
        let secondRunner = FolderAnalysisRunner(
            cache: cache,
            metadataReader: { url in
                await secondReaderCalls.increment()
                return try await MediaMetadataReader.read(url)
            }
        )

        let secondReport = await secondRunner.run(
            urls: [img1, img2],
            onWorkDetected: { _ in
                secondWorkDetected.withLock { $0 += 1 }
            }
        )
        #expect(!secondReport.cancelled)
        #expect(secondReport.newlyAnalyzedCount == 0)
        #expect(secondReport.failedCount == 0)
        #expect(secondReport.cachedCount == 4)
        #expect(!secondReport.hadUncachedWork)
        #expect(await secondReaderCalls.value == 0)
        #expect(secondWorkDetected.withLock { $0 } == 0)

        let secondSteps = Dictionary(uniqueKeysWithValues: secondReport.steps.map { ($0.step, $0) })
        #expect(secondSteps[.metadata]?.status == .skippedCached)
        #expect(secondSteps[.cull]?.status == .skippedCached)
        #expect(secondSteps[.moments]?.status == .skippedCached)
    }

    @Test func optInRefusalGateBlocksNetworkAndModelDownloadSteps() async throws {
        let dir = try makeTempDir("opt-in-gate")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let img = dir.appending(path: "sample.png")
        try writeTinyPNG(img, seed: 3)

        let networkMoments = FakeMomentsAnalyzer(requiresNetwork: true, requiresModelDownload: false)
        let metadataCalls = Counter()
        let blockedRunner = FolderAnalysisRunner(
            cache: cache,
            steps: [.metadata, .moments],
            policies: [
                .metadata: FolderAnalysisStepPolicy(requiresNetwork: false, requiresModelDownload: true, userOptedIn: false),
                .moments: FolderAnalysisStepPolicy(userOptedIn: false),
            ],
            momentsAnalyzer: networkMoments,
            metadataReader: { url in
                await metadataCalls.increment()
                return try await MediaMetadataReader.read(url)
            }
        )

        let blockedReport = await blockedRunner.run(urls: [img])
        #expect(!blockedReport.cancelled)
        #expect(blockedReport.newlyAnalyzedCount == 0)
        #expect(await metadataCalls.value == 0)
        #expect(await networkMoments.uncachedCalls == 0)
        #expect(await networkMoments.analyzeCalls == 0)
        let blockedByStep = Dictionary(uniqueKeysWithValues: blockedReport.steps.map { ($0.step, $0) })
        #expect(blockedByStep[.metadata]?.status == .skippedOptInRequired)
        #expect(blockedByStep[.moments]?.status == .skippedOptInRequired)

        // Model-download moments analyzer also blocked when userOptedIn is false.
        let downloadMoments = FakeMomentsAnalyzer(requiresNetwork: false, requiresModelDownload: true)
        let downloadBlocked = FolderAnalysisRunner(
            cache: cache,
            steps: [.moments],
            momentsAnalyzer: downloadMoments
        )
        let dlReport = await downloadBlocked.run(urls: [img])
        #expect(dlReport.steps.first?.status == .skippedOptInRequired)
        #expect(await downloadMoments.uncachedCalls == 0)
        #expect(await downloadMoments.analyzeCalls == 0)

        // When user explicitly opts in, the step is allowed to run.
        let optedInRunner = FolderAnalysisRunner(
            cache: cache,
            steps: [.moments],
            policies: [.moments: FolderAnalysisStepPolicy(userOptedIn: true)],
            momentsAnalyzer: downloadMoments
        )
        let allowedReport = await optedInRunner.run(urls: [img])
        #expect(allowedReport.steps.first?.status == .completed)
        #expect(allowedReport.newlyAnalyzedCount == 1)
        // Planning + pre-chunk cache re-check.
        #expect(await downloadMoments.uncachedCalls == 2)
        #expect(await downloadMoments.analyzeCalls == 1)
    }

    @Test func pauseGateSuspendsResumesAndPropagatesCancellation() async throws {
        let dir = try makeTempDir("pause-cancel")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let files = try (0..<3).map { index -> URL in
            let url = dir.appending(path: "shot-\(index).png")
            try writeTinyPNG(url, seed: UInt8(10 + index))
            return url
        }

        // 1. Pause mid-run, observe pause reason, then resume and verify completion.
        let gate = ControllablePauseGate(initialReason: "Paused during playback")
        let observedPauseReasons = OSAllocatedUnfairLock<[String?]>(initialState: [])
        let runner = FolderAnalysisRunner(
            cache: cache,
            steps: [.metadata],
            metadataChunkSize: 1
        )

        let runTask = Task {
            await runner.run(
                urls: files,
                pauseGate: gate,
                onProgress: { progress in
                    if let reason = progress.pauseReason {
                        observedPauseReasons.withLock { $0.append(reason) }
                    }
                }
            )
        }

        await gate.waitUntilPaused()
        #expect(observedPauseReasons.withLock { $0.contains("Paused during playback") })

        await gate.setPauseReason(nil)
        let report = await runTask.value
        #expect(!report.cancelled)
        #expect(report.newlyAnalyzedCount == 3)
        #expect(report.failedCount == 0)

        // 2. Cancel promptly while paused on a fresh cache.
        let freshCache = AnalysisCache(directory: dir.appending(path: "cache-cancel", directoryHint: .isDirectory))
        let cancelGate = ControllablePauseGate(initialReason: "Paused during export")
        let readerCalls = Counter()
        let cancelRunner = FolderAnalysisRunner(
            cache: freshCache,
            steps: [.metadata],
            metadataReader: { url in
                await readerCalls.increment()
                return try await MediaMetadataReader.read(url)
            },
            metadataChunkSize: 1
        )
        let cancelledTask = Task {
            await cancelRunner.run(urls: files, pauseGate: cancelGate)
        }
        await cancelGate.waitUntilPaused()
        cancelledTask.cancel()
        let cancelledReport = await cancelledTask.value
        #expect(cancelledReport.cancelled)
        #expect(cancelledReport.steps.first?.status == .cancelled)
        #expect(await readerCalls.value == 0)
    }

    @Test func folderWatcherDetectsNewMediaRespectsRecursiveAndStopsCleanly() async throws {
        let dir = try makeTempDir("watcher")
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = dir.appending(path: "existing.png")
        try writeTinyPNG(existing, seed: 1)

        let (stream, continuation) = AsyncStream<[URL]>.makeStream()
        let watcher = FolderWatcher(
            folder: dir,
            includeSubfolders: false,
            debounceInterval: .milliseconds(80),
            settleInterval: .milliseconds(60),
            onNewFiles: { urls in
                continuation.yield(urls)
            }
        )
        #expect(watcher.start())
        #expect(watcher.isRunning)

        // Drop ignored files and one valid direct child.
        try writeTinyPNG(dir.appending(path: ".hidden.png"), seed: 2)
        try Data("hello".utf8).write(to: dir.appending(path: "notes.txt"))
        try Data().write(to: dir.appending(path: "empty.png"))
        let subDir = dir.appending(path: "nested", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        try writeTinyPNG(subDir.appending(path: "sub.png"), seed: 3)

        let arrived = dir.appending(path: "arrived.png")
        try writeTinyPNG(arrived, seed: 4)

        let received = await collectEvents(from: stream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "arrived.png" })
        }, timeout: .seconds(5))

        let names = Set(received.map(\.lastPathComponent))
        #expect(names.contains("arrived.png"))
        #expect(!names.contains("existing.png"))
        #expect(!names.contains(".hidden.png"))
        #expect(!names.contains("notes.txt"))
        #expect(!names.contains("empty.png"))
        #expect(!names.contains("sub.png"))

        watcher.stop()
        #expect(!watcher.isRunning)
        continuation.finish()

        // Recursive watcher should detect a new file dropped inside a subfolder.
        let (recStream, recCont) = AsyncStream<[URL]>.makeStream()
        let recursiveWatcher = FolderWatcher(
            folder: dir,
            includeSubfolders: true,
            debounceInterval: .milliseconds(80),
            settleInterval: .milliseconds(60),
            onNewFiles: { urls in
                recCont.yield(urls)
            }
        )
        #expect(recursiveWatcher.start())
        let deepFile = subDir.appending(path: "deep-new.png")
        try writeTinyPNG(deepFile, seed: 5)

        let recReceived = await collectEvents(from: recStream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "deep-new.png" })
        }, timeout: .seconds(5))
        #expect(recReceived.contains(where: { $0.lastPathComponent == "deep-new.png" }))

        recursiveWatcher.stop()
        recCont.finish()
        #expect(!recursiveWatcher.isRunning)
    }

    @Test func combinePauseGateDoesNotSpinScopesCancellationAndYieldsCull() async throws {
        let dir = try makeTempDir("combine-pause")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let img = dir.appending(path: "frame.png")
        try writeTinyPNG(img, seed: 31)

        let state = await MainActor.run { FakeCombinePauseState(playing: true) }
        let waiter = await MainActor.run { FolderAnalysisCombineWaiter() }
        let observedReasons = OSAllocatedUnfairLock<[String?]>(initialState: [])

        let gate = CombineFolderAnalysisPauseGate(
            waiter: waiter,
            request: 1,
            isCurrent: { state.activeRequest == 1 },
            pauseReason: { step in state.pauseReason(for: step) },
            triggers: { step in state.triggers(for: step) }
        )

        let runner = FolderAnalysisRunner(cache: cache, steps: [.metadata], metadataChunkSize: 1)
        let runTask = Task {
            await runner.run(
                urls: [img],
                pauseGate: gate,
                onProgress: { progress in
                    if let reason = progress.pauseReason {
                        observedReasons.withLock { $0.append(reason) }
                    }
                }
            )
        }

        // Wait until the Combine waiter has suspended once under active playback.
        for _ in 0..<100 {
            if await MainActor.run(body: { waiter.installCount >= 1 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await MainActor.run { waiter.installCount } == 1)

        // Pump unrelated @Published export-progress ticks and let initial @Published replays settle:
        // must NOT busy-spin or re-install the waiter while the pause reason is unchanged.
        for tick in 1...6 {
            await MainActor.run { state.exportProgressTick = tick }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await MainActor.run { waiter.installCount } == 1)

        // A stale request's cancellation must NOT cancel the active request's waiter.
        await MainActor.run {
            waiter.release(forRequest: 99, throwing: CancellationError())
        }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await MainActor.run { waiter.installCount } == 1)

        // Transition from playback pause to export pause: should wake once, announce new reason,
        // and suspend without spinning on further export ticks.
        await MainActor.run {
            state.exporting = true
            state.playing = false
        }
        for _ in 0..<100 {
            if await MainActor.run(body: { waiter.installCount >= 2 }) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        for tick in 7...12 {
            await MainActor.run { state.exportProgressTick = tick }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await MainActor.run { waiter.installCount } == 2)
        let reasons = observedReasons.withLock { $0.compactMap { $0 } }
        #expect(reasons.contains("Paused during playback"))
        #expect(reasons.contains("Paused during export"))

        // Clearing export wakes cleanly and finishes the run.
        await MainActor.run { state.exporting = false }
        let report = await runTask.value
        #expect(!report.cancelled)
        #expect(report.newlyAnalyzedCount == 1)
        #expect(report.failedCount == 0)

        // Dynamic .cull yield: while cullRunning is true, .metadata runs unblocked and .cull pauses until cleared.
        let freshCache = AnalysisCache(directory: dir.appending(path: "cache-cull-yield", directoryHint: .isDirectory))
        let cullState = await MainActor.run { FakeCombinePauseState(playing: false, cullRunning: true) }
        let cullWaiter = await MainActor.run { FolderAnalysisCombineWaiter() }
        let metadataDone = OSAllocatedUnfairLock<Bool>(initialState: false)
        let cullPauseObserved = OSAllocatedUnfairLock<Bool>(initialState: false)

        let cullGate = CombineFolderAnalysisPauseGate(
            waiter: cullWaiter,
            request: 1,
            isCurrent: { cullState.activeRequest == 1 },
            pauseReason: { step in cullState.pauseReason(for: step) },
            triggers: { step in cullState.triggers(for: step) }
        )
        let fullRunner = FolderAnalysisRunner(cache: freshCache, steps: [.metadata, .cull])
        let cullTask = Task {
            await fullRunner.run(
                urls: [img],
                pauseGate: cullGate,
                onMetadataBatch: { _, _ in
                    metadataDone.withLock { $0 = true }
                },
                onProgress: { progress in
                    if progress.pauseReason == "Paused during Cull analysis" {
                        cullPauseObserved.withLock { $0 = true }
                    }
                }
            )
        }
        for _ in 0..<150 {
            let ready = metadataDone.withLock { $0 } && cullPauseObserved.withLock { $0 }
            if ready { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(metadataDone.withLock { $0 })
        #expect(cullPauseObserved.withLock { $0 })
        #expect(await MainActor.run { cullWaiter.installCount } == 1)

        await MainActor.run { cullState.cullRunning = false }
        let cullReport = await cullTask.value
        #expect(!cullReport.cancelled)
        #expect(cullReport.newlyAnalyzedCount == 2)
        #expect(cullReport.failedCount == 0)
    }

    @Test func metadataErrorIsolationMKVExclusionAndCallbackOrdering() async throws {
        let dir = try makeTempDir("metadata-errors-mkv")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let good1 = dir.appending(path: "good1.png")
        let bad = dir.appending(path: "bad.png")
        let good2 = dir.appending(path: "good2.png")
        let mkv = dir.appending(path: "clip.mkv")
        try writeTinyPNG(good1, seed: 41)
        try Data("not-a-valid-image".utf8).write(to: bad)
        try writeTinyPNG(good2, seed: 42)
        try Data("dummy-mkv-bytes".utf8).write(to: mkv)

        enum SyntheticError: Error { case corruptFile }

        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        let mkvReadAttempted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let adoptedURLs = OSAllocatedUnfairLock<Set<URL>>(initialState: [])

        let runner = FolderAnalysisRunner(
            cache: cache,
            steps: [.metadata],
            metadataReader: { url in
                if url.pathExtension.lowercased() == "mkv" {
                    mkvReadAttempted.withLock { $0 = true }
                    throw SyntheticError.corruptFile
                }
                if url.lastPathComponent == "bad.png" {
                    throw SyntheticError.corruptFile
                }
                return try await MediaMetadataReader.read(url)
            },
            metadataChunkSize: 4
        )

        let report = await runner.run(
            urls: [good1, bad, good2, mkv],
            onWorkDetected: { _ in
                events.withLock { $0.append("work") }
            },
            onMetadataBatch: { results, _ in
                events.withLock { $0.append("batch") }
                adoptedURLs.withLock { $0.formUnion(results.keys) }
            },
            onProgress: { _ in
                events.withLock { $0.append("progress") }
            }
        )
        events.withLock { $0.append("done") }

        #expect(!report.cancelled)
        #expect(report.totalFiles == 4)
        #expect(!mkvReadAttempted.withLock { $0 })
        let metaStep = try #require(report.steps.first(where: { $0.step == .metadata }))
        #expect(metaStep.status == .completed)
        #expect(metaStep.totalCount == 3) // MKV excluded from metadata eligibility
        #expect(metaStep.newlyAnalyzedCount == 2)
        #expect(metaStep.failedCount == 1)
        #expect(adoptedURLs.withLock { $0 } == Set([good1.standardizedFileURL, good2.standardizedFileURL]))

        // Strict ordering: onWorkDetected always fires first, and all callbacks complete before run returns.
        let orderedEvents = events.withLock { $0 }
        #expect(orderedEvents.first == "work")
        #expect(orderedEvents.last == "done")
        #expect(orderedEvents.contains("batch"))
    }

    @Test func folderWatcherIgnoresExportsSettlesSlowCopySkipsDeletedAndNormalizesSymlinks() async throws {
        let dir = try makeTempDir("watcher-edge-cases")
        defer { try? FileManager.default.removeItem(at: dir) }

        // 1. Ignored export subfolders (`export/`, `lutty export/`, `export-batch/`).
        let exportRoot = dir.appending(path: "export-filter", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
        let (expStream, expCont) = AsyncStream<[URL]>.makeStream()
        let expWatcher = FolderWatcher(
            folder: exportRoot,
            includeSubfolders: true,
            debounceInterval: .milliseconds(60),
            settleInterval: .milliseconds(50),
            onNewFiles: { expCont.yield($0) }
        )
        #expect(expWatcher.start())
        for ignoredName in ["export", "lutty export", "export-batch"] {
            let sub = exportRoot.appending(path: ignoredName, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try writeTinyPNG(sub.appending(path: "\(ignoredName.replacingOccurrences(of: " ", with: "-")).png"), seed: 50)
        }
        let allowedSub = exportRoot.appending(path: "clips", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: allowedSub, withIntermediateDirectories: true)
        try writeTinyPNG(allowedSub.appending(path: "valid.png"), seed: 51)

        let expReceived = await collectEvents(from: expStream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "valid.png" })
        }, timeout: .seconds(5))
        let expNames = Set(expReceived.map(\.lastPathComponent))
        #expect(expNames.contains("valid.png"))
        #expect(!expNames.contains("export.png"))
        #expect(!expNames.contains("lutty-export.png"))
        #expect(!expNames.contains("export-batch.png"))
        expWatcher.stop()
        expCont.finish()

        // 2. Incremental slow copy exceeding `maxSettleChecks * settleInterval` must settle and emit, not drop.
        let slowRoot = dir.appending(path: "slow-copy", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: slowRoot, withIntermediateDirectories: true)
        let (slowStream, slowCont) = AsyncStream<[URL]>.makeStream()
        let emittedDuringWrite = OSAllocatedUnfairLock<Bool>(initialState: false)
        let writingActive = OSAllocatedUnfairLock<Bool>(initialState: true)
        let slowWatcher = FolderWatcher(
            folder: slowRoot,
            includeSubfolders: false,
            debounceInterval: .milliseconds(50),
            settleInterval: .milliseconds(350),
            maxSettleChecks: 2, // 700 ms stalled cap; active writes run ~750+ ms with 25 ms ticks
            onNewFiles: { urls in
                if writingActive.withLock({ $0 }),
                   urls.contains(where: { $0.lastPathComponent == "slow.png" }) {
                    emittedDuringWrite.withLock { $0 = true }
                }
                slowCont.yield(urls)
            }
        )
        #expect(slowWatcher.start())

        // Pre-build final valid PNG bytes outside the write loop so no rendering pause occurs mid-copy.
        let templatePNG = dir.appending(path: "template-slow.png")
        try writeTinyPNG(templatePNG, seed: 55)
        let finalPNGBytes = try Data(contentsOf: templatePNG)

        let slowFile = slowRoot.appending(path: "slow.png")
        FileManager.default.createFile(atPath: slowFile.path, contents: nil)
        let handle = try FileHandle(forWritingTo: slowFile)
        for chunkIndex in 0..<30 {
            try handle.write(contentsOf: Data(repeating: UInt8(chunkIndex + 1), count: 512))
            try await Task.sleep(for: .milliseconds(25))
        }
        try handle.seek(toOffset: 0)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: finalPNGBytes)
        try handle.close()
        writingActive.withLock { $0 = false }

        let slowReceived = await collectEvents(from: slowStream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "slow.png" })
        }, timeout: .seconds(5))
        #expect(!emittedDuringWrite.withLock { $0 })
        #expect(slowReceived.contains(where: { $0.lastPathComponent == "slow.png" }))
        slowWatcher.stop()
        slowCont.finish()

        // 3. File deleted mid-settle must never be emitted.
        let delRoot = dir.appending(path: "deleted-mid-settle", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: delRoot, withIntermediateDirectories: true)
        let (delStream, delCont) = AsyncStream<[URL]>.makeStream()
        let delWatcher = FolderWatcher(
            folder: delRoot,
            includeSubfolders: false,
            debounceInterval: .milliseconds(100),
            settleInterval: .milliseconds(100),
            onNewFiles: { delCont.yield($0) }
        )
        #expect(delWatcher.start())
        let ephemeral = delRoot.appending(path: "ephemeral.png")
        try writeTinyPNG(ephemeral, seed: 60)
        try await Task.sleep(for: .milliseconds(30))
        try FileManager.default.removeItem(at: ephemeral)
        try writeTinyPNG(delRoot.appending(path: "keeper.png"), seed: 61)

        let delReceived = await collectEvents(from: delStream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "keeper.png" })
        }, timeout: .seconds(5))
        let delNames = Set(delReceived.map(\.lastPathComponent))
        #expect(delNames.contains("keeper.png"))
        #expect(!delNames.contains("ephemeral.png"))
        delWatcher.stop()
        delCont.finish()

        // 4. Symlinked root normalization: emitted URLs use the watched symlink root path.
        let realRoot = dir.appending(path: "real-root", directoryHint: .isDirectory)
        let linkRoot = dir.appending(path: "link-root", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: realRoot, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: linkRoot, withDestinationURL: realRoot)

        let (symStream, symCont) = AsyncStream<[URL]>.makeStream()
        let symWatcher = FolderWatcher(
            folder: linkRoot,
            includeSubfolders: false,
            debounceInterval: .milliseconds(60),
            settleInterval: .milliseconds(50),
            onNewFiles: { symCont.yield($0) }
        )
        #expect(symWatcher.start())
        try writeTinyPNG(realRoot.appending(path: "via-real.png"), seed: 70)

        let symReceived = await collectEvents(from: symStream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "via-real.png" })
        }, timeout: .seconds(5))
        let matched = try #require(symReceived.first(where: { $0.lastPathComponent == "via-real.png" }))
        let expectedPrefix = linkRoot.standardizedFileURL.path + "/"
        #expect(matched.path.hasPrefix(expectedPrefix))
        symWatcher.stop()
        symCont.finish()
    }
}

@Suite(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct FolderAnalysisMediaTests {
    @Test func videoAndStillCacheReuseAndWatcherDetection() async throws {
        let dir = try makeTempDir("media-analysis")
        defer { try? FileManager.default.removeItem(at: dir) }

        let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
        let still = dir.appending(path: "tiny.png")
        let clip = dir.appending(path: "tiny.mov")
        try writeTinyPNG(still, seed: 20)
        try await writeTinyMOV(clip)

        let firstReaderCalls = Counter()
        let runner1 = FolderAnalysisRunner(
            cache: cache,
            metadataReader: { url in
                await firstReaderCalls.increment()
                return try await MediaMetadataReader.read(url)
            }
        )
        let first = await runner1.run(urls: [still, clip])
        #expect(!first.cancelled)
        #expect(first.totalFiles == 2)
        #expect(first.failedCount == 0)
        // 2 metadata (still + clip) + 2 cull (still + clip) + 1 moments (clip only).
        #expect(first.newlyAnalyzedCount == 5)
        #expect(await firstReaderCalls.value == 2)
        let firstSteps = Dictionary(uniqueKeysWithValues: first.steps.map { ($0.step, $0) })
        #expect(firstSteps[.metadata]?.status == .completed)
        #expect(firstSteps[.cull]?.status == .completed)
        #expect(firstSteps[.moments]?.status == .completed)
        #expect(firstSteps[.moments]?.newlyAnalyzedCount == 1)
        #expect(MomentAnalyzer.cachedResult(for: clip, cache: cache) != nil)

        let secondReaderCalls = Counter()
        let runner2 = FolderAnalysisRunner(
            cache: cache,
            metadataReader: { url in
                await secondReaderCalls.increment()
                return try await MediaMetadataReader.read(url)
            }
        )
        let second = await runner2.run(urls: [still, clip])
        #expect(!second.cancelled)
        #expect(second.newlyAnalyzedCount == 0)
        #expect(second.cachedCount == 5)
        #expect(await secondReaderCalls.value == 0)
        let secondSteps = Dictionary(uniqueKeysWithValues: second.steps.map { ($0.step, $0) })
        #expect(secondSteps[.moments]?.status == .skippedCached)

        // Verify FolderWatcher detects a newly dropped video clip.
        let watchDir = dir.appending(path: "watch-video", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchDir, withIntermediateDirectories: true)
        let (stream, continuation) = AsyncStream<[URL]>.makeStream()
        let watcher = FolderWatcher(
            folder: watchDir,
            includeSubfolders: false,
            debounceInterval: .milliseconds(80),
            settleInterval: .milliseconds(60),
            onNewFiles: { urls in continuation.yield(urls) }
        )
        #expect(watcher.start())
        let droppedClip = watchDir.appending(path: "dropped.mov")
        try FileManager.default.copyItem(at: clip, to: droppedClip)

        let received = await collectEvents(from: stream, until: { urls in
            urls.contains(where: { $0.lastPathComponent == "dropped.mov" })
        }, timeout: .seconds(5))
        #expect(received.contains(where: { $0.lastPathComponent == "dropped.mov" }))
        watcher.stop()
        continuation.finish()
    }
}

// MARK: - Test Helpers

private actor Counter {
    private(set) var value = 0
    func increment() { value += 1 }
}

private actor FakeMomentsAnalyzer: FolderMomentsAnalyzing {
    nonisolated let requiresNetwork: Bool
    nonisolated let requiresModelDownload: Bool
    private(set) var uncachedCalls = 0
    private(set) var analyzeCalls = 0

    init(requiresNetwork: Bool, requiresModelDownload: Bool) {
        self.requiresNetwork = requiresNetwork
        self.requiresModelDownload = requiresModelDownload
    }

    func uncachedURLs(
        _ urls: [URL],
        cache: AnalysisCache?,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?
    ) async throws -> [URL] {
        uncachedCalls += 1
        return urls
    }

    func analyze(
        _ urls: [URL],
        cache: AnalysisCache?,
        inputProfileForURL: (@Sendable (URL) -> InputProfile?)?
    ) async throws -> FolderMomentsChunkResult {
        analyzeCalls += 1
        return FolderMomentsChunkResult(analyzedCount: urls.count, analyzedURLs: urls)
    }
}

@MainActor
private final class FakeCombinePauseState: ObservableObject {
    @Published var playing: Bool
    @Published var exporting: Bool
    @Published var exportProgressTick = 0
    @Published var cullRunning: Bool
    var activeRequest = 1

    init(playing: Bool = false, exporting: Bool = false, cullRunning: Bool = false) {
        self.playing = playing
        self.exporting = exporting
        self.cullRunning = cullRunning
    }

    func pauseReason(for step: FolderAnalysisStep) -> String? {
        if playing { return "Paused during playback" }
        if exporting { return "Paused during export" }
        if step == .cull, cullRunning { return "Paused during Cull analysis" }
        return nil
    }

    func triggers(for step: FolderAnalysisStep) -> [AnyPublisher<Void, Never>] {
        var list: [AnyPublisher<Void, Never>] = [
            $playing.map { _ in () }.eraseToAnyPublisher(),
            $exporting.map { _ in () }.eraseToAnyPublisher(),
            $exportProgressTick.map { _ in () }.eraseToAnyPublisher(),
        ]
        if step == .cull {
            list.append($cullRunning.map { _ in () }.eraseToAnyPublisher())
        }
        return list
    }
}

private actor ControllablePauseGate: FolderAnalysisPauseGate {
    private var reason: String?
    private var isPausedNow = false
    private var pausedWaiters: [CheckedContinuation<Void, Never>] = []
    private var resumeWaiters: [UUID: CheckedContinuation<Void, any Error>] = [:]

    init(initialReason: String?) {
        self.reason = initialReason
    }

    func pauseReason(for step: FolderAnalysisStep) async -> String? { reason }

    func setPauseReason(_ newReason: String?) {
        reason = newReason
        if newReason == nil {
            isPausedNow = false
            let waiters = Array(resumeWaiters.values)
            resumeWaiters.removeAll()
            for waiter in waiters { waiter.resume() }
        }
    }

    func waitUntilPaused() async {
        if isPausedNow { return }
        await withCheckedContinuation { continuation in
            if isPausedNow {
                continuation.resume()
            } else {
                pausedWaiters.append(continuation)
            }
        }
    }

    func waitUntilReady(
        for step: FolderAnalysisStep,
        onPauseChange: @escaping @Sendable (String?) async -> Void
    ) async throws {
        var announced: String?
        while let active = reason {
            try Task.checkCancellation()
            if announced != active {
                announced = active
                await onPauseChange(active)
            }
            isPausedNow = true
            let watchers = pausedWaiters
            pausedWaiters.removeAll()
            for w in watchers { w.resume() }

            let waiterID = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }
                    if self.reason == nil {
                        continuation.resume()
                        return
                    }
                    self.resumeWaiters[waiterID] = continuation
                }
            } onCancel: {
                Task { await self.cancelWaiter(id: waiterID) }
            }
        }
        if announced != nil {
            await onPauseChange(nil)
        }
    }

    private func cancelWaiter(id: UUID) {
        if let waiter = resumeWaiters.removeValue(forKey: id) {
            waiter.resume(throwing: CancellationError())
        }
    }
}

private func collectEvents(
    from stream: AsyncStream<[URL]>,
    until predicate: @escaping @Sendable ([URL]) -> Bool,
    timeout: Duration
) async -> [URL] {
    let collected = OSAllocatedUnfairLock<[URL]>(initialState: [])
    let reader = Task {
        for await batch in stream {
            let done: Bool = collected.withLock { list in
                list.append(contentsOf: batch)
                return predicate(list)
            }
            if done { break }
        }
    }
    let timer = Task {
        try? await Task.sleep(for: timeout)
        reader.cancel()
    }
    await reader.value
    timer.cancel()
    return collected.withLock { $0 }
}

private func makeTempDir(_ label: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appending(path: "LuttyFolderAnalysis-\(label)-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func writeTinyPNG(_ url: URL, seed: UInt8) throws {
    let width = 64
    let height = 36
    let context = try #require(CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ))
    let r = CGFloat(seed &* 37) / 255.0
    let g = CGFloat(seed &* 73) / 255.0
    let b = CGFloat(seed &* 109) / 255.0
    context.setFillColor(red: r, green: g, blue: b, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.setFillColor(red: 1 - r, green: 1 - g, blue: 1 - b, alpha: 1)
    context.fill(CGRect(x: 8, y: 6, width: 20, height: 18))
    let image = try #require(context.makeImage())
    let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(dest, image, nil)
    try #require(CGImageDestinationFinalize(dest))
}

private func writeTinyMOV(_ url: URL) async throws {
    let width = 64
    let height = 36
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
        assetWriterInput: input,
        sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ]
    )
    try #require(writer.canAdd(input))
    writer.add(input)
    try #require(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    let fps: Int32 = 10
    for frame in 0..<10 {
        while !input.isReadyForMoreMediaData {
            try await Task.sleep(for: .milliseconds(5))
        }
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &pixelBuffer
        )
        try #require(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        if let base = CVPixelBufferGetBaseAddress(buffer) {
            let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width {
                    let offset = y * bytesPerRow + x * 4
                    ptr[offset] = UInt8((x * 4 + frame * 10) % 255)
                    ptr[offset + 1] = UInt8((y * 6 + frame * 5) % 255)
                    ptr[offset + 2] = UInt8((frame * 25) % 255)
                    ptr[offset + 3] = 255
                }
            }
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        let time = CMTime(value: CMTimeValue(frame), timescale: fps)
        try #require(adaptor.append(buffer, withPresentationTime: time))
    }

    input.markAsFinished()
    await withCheckedContinuation { continuation in
        writer.finishWriting { continuation.resume() }
    }
    try #require(writer.status == .completed)
}
