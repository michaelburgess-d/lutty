import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// Prepared MKV remuxes in use are never evicted, an entry larger than the whole budget lives
/// exactly as long as it is in use, and a lease works across cache instances, as it does across
/// processes, because it is a file lock.
@Suite(.timeLimit(.minutes(1)))
struct MatroskaCacheLeaseTests {
    private let scratch: URL
    private let cacheDirectory: URL
    private let sources: URL

    init() throws {
        scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyMatroskaLease-\(UUID().uuidString)")
        cacheDirectory = scratch.appending(path: "cache")
        sources = scratch.appending(path: "sources")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    private func key(_ character: Character) -> String { String(repeating: character, count: 64) }

    private func source(_ name: String) throws -> URL {
        let url = sources.appending(path: name)
        try Data([1, 2, 3]).write(to: url)
        return url
    }

    private func install(_ cache: MatroskaDiskCache, key: String, bytes: Int, source: URL,
                         age: TimeInterval) throws -> MatroskaCacheLease? {
        let staging = cacheDirectory.appending(path: "staging.mov")
        try Data(repeating: 0xAB, count: bytes).write(to: staging)
        let lease = try cache.install(staging, key: key, source: source)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)],
                                              ofItemAtPath: cache.outputURL(for: key).path)
        return lease
    }

    private func exists(_ cache: MatroskaDiskCache, _ key: String) -> Bool {
        FileManager.default.fileExists(atPath: cache.outputURL(for: key).path)
    }

    @Test(.fastTest) func oversizedEntryStaysWhileInUseAndGoesFirstOnceReleased() throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let cache = MatroskaDiskCache(directory: cacheDirectory, byteLimit: 250)
        let big = key("a"), second = key("b"), third = key("c")
        var lease = try install(cache, key: big, bytes: 300, source: try source("big.mkv"), age: 300)
        #expect(lease != nil)
        try withExtendedLifetime(lease) {
            // Another clip is prepared while the oversized one is still playing or exporting.
            _ = try install(cache, key: second, bytes: 100, source: try source("second.mkv"), age: 200)
            #expect(exists(cache, big), "an entry in use was evicted")
            #expect(exists(cache, second))
            // The next one pushes out the unused entry, not the one in use.
            _ = try install(cache, key: third, bytes: 100, source: try source("third.mkv"), age: 100)
            #expect(exists(cache, big))
            #expect(!exists(cache, second))
            #expect(exists(cache, third))
        }
        lease = nil
        // Released, the oversized entry is evicted on the next access to any entry.
        #expect(cache.reuse(key: third, source: sources.appending(path: "third.mkv")))
        #expect(!exists(cache, big))
        #expect(!FileManager.default.fileExists(atPath: cache.sourceURL(for: big).path))
        #expect(exists(cache, third))
    }

    @Test(.fastTest) func entryInUseOutlivesItsDeletedSource() throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let cache = MatroskaDiskCache(directory: cacheDirectory, byteLimit: 1_000)
        let playing = key("d"), other = key("e")
        let removed = try source("removed.mkv")
        let otherSource = try source("other.mkv")
        _ = try install(cache, key: other, bytes: 10, source: otherSource, age: 10)
        var lease = try install(cache, key: playing, bytes: 10, source: removed, age: 10)
        try FileManager.default.removeItem(at: removed)
        withExtendedLifetime(lease) {
            #expect(cache.reuse(key: other, source: otherSource))
            #expect(exists(cache, playing), "a file in use was deleted because its source went away")
        }
        lease = nil
        #expect(cache.reuse(key: other, source: otherSource))
        #expect(!exists(cache, playing))
    }

    @Test(.fastTest) func leaseFromAnotherCacheInstanceBlocksEviction() throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        // Two instances stand in for two processes: the lock belongs to the open file, not the instance.
        let app = MatroskaDiskCache(directory: cacheDirectory, byteLimit: 150)
        let cli = MatroskaDiskCache(directory: cacheDirectory, byteLimit: 150)
        let viewed = key("f"), exported = key("0")
        let viewedSource = try source("viewed.mkv")
        let lease = try install(app, key: viewed, bytes: 100, source: viewedSource, age: 100)
        try withExtendedLifetime(lease) {
            _ = try install(cli, key: exported, bytes: 100, source: try source("exported.mkv"), age: 0)
            #expect(exists(app, viewed))
            #expect(exists(cli, exported))
        }
    }
}
