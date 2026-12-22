import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import os
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite("Cull stream", .tags(.media), .mediaTest, .timeLimit(.minutes(2)))
struct CullStreamTests {
    private struct Fixture {
        let directory: URL
        let cache: AnalysisCache
        let files: [URL]

        init(count: Int) throws {
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("lutty-cull-stream-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            cache = AnalysisCache(directory: directory.appendingPathComponent("cache", isDirectory: true))
            let folder = directory
            files = try (0..<count).map { index in
                let url = folder.appendingPathComponent("\(index).jpg")
                try Self.writePicture(index, to: url)
                return url
            }
        }

        func remove() { try? FileManager.default.removeItem(at: directory) }

        private static func writePicture(_ index: Int, to url: URL) throws {
            let context = try #require(CGContext(
                data: nil, width: 96, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                space: try #require(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            for row in 0..<8 {
                for column in 0..<12 {
                    let level = CGFloat((row * 5 + column * 3 + index * 7) % 11) / 10
                    context.setFillColor(red: level, green: 1 - level, blue: CGFloat(index % 4) / 4, alpha: 1)
                    context.fill(CGRect(x: column * 8, y: row * 8, width: 8, height: 8))
                }
            }
            let image = try #require(context.makeImage())
            let destination = try #require(
                CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
            )
            CGImageDestinationAddImage(destination, image, nil)
            try #require(CGImageDestinationFinalize(destination))
        }
    }

    /// Hands out files in order, and answers `.wait` once before `pauseBefore`.
    private final class Feed: Sendable {
        private struct State {
            var next = 0
            var running = 0
            var peak = 0
            var hasPaused = false
            var results: [URL: CullAnalysis] = [:]
        }

        private let files: [URL]
        private let pauseBefore: Int?
        private let state = OSAllocatedUnfairLock(initialState: State())

        init(_ files: [URL], pauseBefore: Int? = nil) {
            self.files = files
            self.pauseBefore = pauseBefore
        }

        func step(mayWait: Bool) -> CullAnalyzer.StreamStep {
            state.withLock { state in
                if state.next == pauseBefore, !state.hasPaused {
                    guard mayWait else { return .wait }
                    state.hasPaused = true
                }
                guard state.next < files.count else { return .finished }
                defer { state.next += 1 }
                state.running += 1
                state.peak = max(state.peak, state.running)
                return .analyze(files[state.next], inputProfile: nil)
            }
        }

        @discardableResult
        func receive(_ url: URL, _ analysis: CullAnalysis) -> Int {
            state.withLock { state in
                state.running -= 1
                state.results[url] = analysis
                return state.results.count
            }
        }

        var results: [URL: CullAnalysis] { state.withLock { $0.results } }
        var peak: Int { state.withLock { $0.peak } }
    }

    @Test func streamGivesTheBatchResultsAndStoresThem() async throws {
        let fixture = try Fixture(count: 5)
        defer { fixture.remove() }
        let expected = try await CullAnalyzer(cache: nil).analyzeBatch(fixture.files)
        try #require(expected.count == 5)

        let analyzer = CullAnalyzer(cache: fixture.cache, maxConcurrency: 2)
        #expect(try await analyzer.cachedAnalyses(for: fixture.files).isEmpty)
        let feed = Feed(fixture.files)
        try await analyzer.analyzeStream(
            next: { feed.step(mayWait: $0) },
            receive: { url, analysis in feed.receive(url, analysis) }
        )
        #expect(feed.results == expected)
        #expect(feed.peak <= 2)

        let stored = try await analyzer.cachedAnalyses(for: fixture.files)
        #expect(stored == expected)
        #expect(try await analyzer.analyzeBatch(fixture.files) == expected)
    }

    @Test func pauseStoresWhatIsFinishedBeforeWaiting() async throws {
        let fixture = try Fixture(count: 4)
        defer { fixture.remove() }
        let analyzer = CullAnalyzer(cache: fixture.cache, maxConcurrency: 2)
        let feed = Feed(fixture.files, pauseBefore: 3)
        let storedAtPause = OSAllocatedUnfairLock<Int?>(initialState: nil)
        try await analyzer.analyzeStream(
            next: { mayWait in
                if mayWait {
                    let stored = try? await analyzer.cachedAnalyses(for: fixture.files)
                    storedAtPause.withLock { $0 = stored?.count }
                }
                return feed.step(mayWait: mayWait)
            },
            receive: { url, analysis in feed.receive(url, analysis) }
        )
        #expect(storedAtPause.withLock { $0 } == 3)
        #expect(feed.results.count == 4)
    }

    @Test func cancellingKeepsFinishedResults() async throws {
        let fixture = try Fixture(count: 6)
        defer { fixture.remove() }
        let analyzer = CullAnalyzer(cache: fixture.cache, maxConcurrency: 1)
        let feed = Feed(fixture.files)
        let run = Task {
            try await analyzer.analyzeStream(
                next: { feed.step(mayWait: $0) },
                receive: { url, analysis in
                    if feed.receive(url, analysis) == 2 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            )
        }
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(feed.results.count == 2)
        let stored = try await analyzer.cachedAnalyses(for: fixture.files)
        #expect(stored == feed.results)
    }
}
