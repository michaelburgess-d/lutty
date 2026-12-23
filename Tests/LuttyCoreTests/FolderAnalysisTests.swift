import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct FolderAnalysisTests {
    @Test func optInRefusalGateBlocksNetworkAndModelDownloadSteps() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-folder-analysis") { dir in
            let cache = AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory))
            let img = dir.appending(path: "sample.png")
            try ImageTestFixture.writeSolidPNG(to: img)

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
    }

    @Test func folderWatcherReportsOnlyNewMediaWhereItLooks() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-watcher") { dir in
            func write(_ path: String) throws {
                let file = dir.appending(path: path)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data("picture".utf8).write(to: file)
            }
            try write("photos/existing.png")
            let photos = dir.appending(path: "photos", directoryHint: .isDirectory)
            let direct = try await filesReported(in: photos, includeSubfolders: false, upTo: "arrived.png") {
                try write("photos/.hidden.png")
                try write("photos/notes.txt")
                try Data().write(to: photos.appending(path: "empty.png"))
                try write("photos/nested/sub.png")
                try write("photos/deleted.png")
                try FileManager.default.removeItem(at: photos.appending(path: "deleted.png"))
                try write("photos/arrived.png")
            }
            #expect(Set(direct.map(\.lastPathComponent)) == ["arrived.png"])

            // With subfolders, Lutty's own export folders are still left out. Files are named under the folder that
            // was chosen, even when it is a link.
            let link = dir.appending(path: "link", directoryHint: .isDirectory)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: photos)
            let deep = try await filesReported(in: link, includeSubfolders: true, upTo: "deep.png") {
                for folder in ["export", "lutty export", "export-batch"] { try write("photos/\(folder)/exported.png") }
                try write("photos/nested/deep.png")
            }
            #expect(deep.map(\.path) == [link.standardizedFileURL.appending(path: "nested/deep.png").path])

            let copied = try await contentsReportedWhileCopying(["p", "ic", "t", "u", "re"], into: photos)
            #expect(copied == "picture")
        }
    }

    /// What was in a file when the watcher reported it. The file keeps growing until every one of `parts` is written: one
    /// more whenever the watcher waits, so it has something new each time the watcher looks.
    private func contentsReportedWhileCopying(_ parts: [String], into folder: URL) async throws -> String {
        let file = folder.appending(path: "copying.png")
        let (stream, continuation) = AsyncStream<FolderWatcherStep>.makeStream()
        let clock = SteppedClock { continuation.yield(.waits($0)) }
        let watcher = FolderWatcher(folder: folder, debounceInterval: .seconds(1), settleInterval: .seconds(5),
                                    timing: clock.timing) { _ in
            continuation.yield(.reported((try? String(contentsOf: file, encoding: .utf8)) ?? ""))
        }
        defer { watcher.stop() }
        #expect(watcher.start())
        var left = parts[...]
        try Data(left.removeFirst().utf8).write(to: file)
        for await step in stream {
            switch step {
            case .reported(let contents):
                return contents
            case .waits(let delay):
                if let next = left.popFirst() {
                    let handle = try FileHandle(forWritingTo: file)
                    try handle.seekToEnd()
                    try handle.write(contentsOf: Data(next.utf8))
                    try handle.close()
                }
                clock.advance(by: delay)
            }
        }
        return ""
    }

    /// What a watcher on `folder` reports while `add` puts files there, until it reports the one named `last`.
    private func filesReported(in folder: URL, includeSubfolders: Bool, upTo last: String,
                               add: () throws -> Void) async throws -> [URL] {
        let (stream, continuation) = AsyncStream<[URL]>.makeStream()
        let watcher = FolderWatcher(folder: folder, includeSubfolders: includeSubfolders,
                                    debounceInterval: .milliseconds(25), settleInterval: .milliseconds(25)) {
            continuation.yield($0)
        }
        #expect(watcher.start())
        #expect(watcher.isRunning)
        try add()
        var reported: [URL] = []
        for await files in stream {
            reported += files
            if files.contains(where: { $0.lastPathComponent == last }) { break }
        }
        watcher.stop()
        #expect(!watcher.isRunning)
        return reported
    }
}

// MARK: - Test Helpers

private enum FolderWatcherStep: Sendable {
    case waits(Duration)
    case reported(String)
}

/// Time that only passes when the test says so.
private final class SteppedClock: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ContinuousClock.now
    private var waiting: [(due: ContinuousClock.Instant, queue: DispatchQueue, item: DispatchWorkItem)] = []
    private let onWait: @Sendable (Duration) -> Void

    init(onWait: @escaping @Sendable (Duration) -> Void) { self.onWait = onWait }

    var timing: FolderWatcher.Timing {
        .init(now: { self.lock.withLock { self.now } }, after: { delay, queue, item in
            self.lock.withLock { self.waiting.append((self.now + delay, queue, item)) }
            self.onWait(delay)
        })
    }

    /// Everything that was waiting for a moment up to then has run when this returns.
    func advance(by delay: Duration) {
        let due = lock.withLock {
            now += delay
            let due = waiting.filter { $0.due <= now }
            waiting.removeAll { $0.due <= now }
            return due
        }
        for wait in due { wait.queue.sync { wait.item.perform() } }
    }
}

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
