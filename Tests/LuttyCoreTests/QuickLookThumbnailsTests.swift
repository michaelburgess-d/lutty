import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct QuickLookThumbnailsTests {
    private actor CallCounter {
        private(set) var calls = 0
        func increment() { calls += 1 }
    }

    private struct StubThumbnailProvider: QuickLookThumbnailProvider {
        let image: CGImage?
        let delay: Duration
        let counter: CallCounter

        func thumbnail(for url: URL, longEdge: Int, scale: CGFloat) async -> CGImage? {
            await counter.increment()
            if delay > .zero {
                try? await Task.sleep(for: delay)
                if Task.isCancelled { return nil }
            }
            return image
        }
    }

    private static func makeSampleImage() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil,
            width: 32,
            height: 18,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        return try #require(context.makeImage())
    }

    @Test func returnsThumbnailForSupportedLocalFilesAndSkipsMatroskaOrNonFileURLs() async throws {
        let sample = try Self.makeSampleImage()
        let counter = CallCounter()
        let provider = StubThumbnailProvider(image: sample, delay: .zero, counter: counter)

        let mov = URL(fileURLWithPath: "/shoot/clip.mov")
        let result = await QuickLookThumbnails.thumbnail(for: mov, longEdge: 160, scale: 2, timeout: .milliseconds(500), provider: provider)
        #expect(result?.width == 32 && result?.height == 18)
        #expect(await counter.calls == 1)

        // Skips Matroska (.mkv / .webm) and non-file URLs without invoking provider.
        let mkv = URL(fileURLWithPath: "/shoot/clip.mkv")
        let webm = URL(fileURLWithPath: "/shoot/clip.webm")
        let remote = try #require(URL(string: "https://example.com/clip.mov"))
        #expect(await QuickLookThumbnails.thumbnail(for: mkv, provider: provider) == nil)
        #expect(await QuickLookThumbnails.thumbnail(for: webm, provider: provider) == nil)
        #expect(await QuickLookThumbnails.thumbnail(for: remote, provider: provider) == nil)
        #expect(await counter.calls == 1)
    }

    @Test func timeoutMissAndCancellationReturnNilGracefully() async throws {
        let sample = try Self.makeSampleImage()

        // Timeout returns nil promptly.
        let slowCounter = CallCounter()
        let slowProvider = StubThumbnailProvider(image: sample, delay: .seconds(5), counter: slowCounter)
        let timedOut = await QuickLookThumbnails.thumbnail(
            for: URL(fileURLWithPath: "/shoot/slow.mov"),
            timeout: .milliseconds(50),
            provider: slowProvider
        )
        #expect(timedOut == nil)

        // Miss returns nil.
        let missCounter = CallCounter()
        let missProvider = StubThumbnailProvider(image: nil, delay: .zero, counter: missCounter)
        let missed = await QuickLookThumbnails.thumbnail(
            for: URL(fileURLWithPath: "/shoot/miss.jpg"),
            timeout: .milliseconds(200),
            provider: missProvider
        )
        #expect(missed == nil)
        #expect(await missCounter.calls == 1)

        // Pre-cancelled task skips provider.
        let cancelCounter = CallCounter()
        let cancelProvider = StubThumbnailProvider(image: sample, delay: .zero, counter: cancelCounter)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await QuickLookThumbnails.thumbnail(
                for: URL(fileURLWithPath: "/shoot/cancelled.jpg"),
                provider: cancelProvider
            )
        }
        #expect(await task.value == nil)
        #expect(await cancelCounter.calls == 0)
    }
}
