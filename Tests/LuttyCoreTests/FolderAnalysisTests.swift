import AVFoundation
import Combine
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import os
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FolderAnalysisTests {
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

    @Test func folderWatcherDetectsNewMediaRespectsRecursiveAndStopsCleanly() async throws {
        let dir = try makeTempDir("watcher")
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = dir.appending(path: "existing.png")
        try writeTinyPNG(existing, seed: 1)

        let (stream, continuation) = AsyncStream<[URL]>.makeStream()
        let watcher = FolderWatcher(
            folder: dir,
            includeSubfolders: false,
            debounceInterval: .milliseconds(25),
            settleInterval: .milliseconds(25),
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
            debounceInterval: .milliseconds(25),
            settleInterval: .milliseconds(25),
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
            debounceInterval: .milliseconds(25),
            settleInterval: .milliseconds(25),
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
            debounceInterval: .milliseconds(20),
            settleInterval: .milliseconds(80),
            maxSettleChecks: 2, // 160 ms stalled cap; active writes run ~240 ms with 20 ms ticks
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
        for chunkIndex in 0..<12 {
            try handle.write(contentsOf: Data(repeating: UInt8(chunkIndex + 1), count: 512))
            try await Task.sleep(for: .milliseconds(20))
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
            debounceInterval: .milliseconds(40),
            settleInterval: .milliseconds(40),
            onNewFiles: { delCont.yield($0) }
        )
        #expect(delWatcher.start())
        let ephemeral = delRoot.appending(path: "ephemeral.png")
        try writeTinyPNG(ephemeral, seed: 60)
        try await Task.sleep(for: .milliseconds(10))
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
            debounceInterval: .milliseconds(25),
            settleInterval: .milliseconds(25),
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
