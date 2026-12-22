import Foundation
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct AnalysisArtifactStoreTests {
    @Test func leasedBlobSurvivesLRUEvictionAndEvictsAfterRelease() throws {
        let fixture = try AnalysisFixture()
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        // Room for two: with the oldest in use, a third pushes out the second.
        let small = AnalysisCache(directory: fixture.cacheDirectory, byteLimit: 180_000)
        let keys = try (0..<4).map { try fixture.key($0) }
        func put(_ index: Int) throws -> ArtifactLease {
            try small.putArtifact(fromFile: fixture.stagedFile(Data(repeating: UInt8(index + 1), count: 80_000)), for: keys[index])
        }
        let inUse = try put(0)
        let second = try put(1)
        second.release()
        try put(2).release()
        #expect(try inUse.mappedData() == Data(repeating: 1, count: 80_000))
        #expect(!exists(second.url))
        #expect(try small.openArtifact(for: keys[1]) == nil)
        #expect(try small.contains([keys[2]]) == [keys[2]])

        // Released, the oldest is the next to go.
        inUse.release()
        try put(3).release()
        #expect(!exists(inUse.url))
        #expect(try small.openArtifact(for: keys[0]) == nil)

        // Clearing or a new model version forgets a file in use at once, but deletes it only after its release.
        let removals: [(name: String, remove: (AnalysisCache) throws -> Int)] = [
            ("clear", { try $0.clear() }),
            ("new model version", { try $0.invalidate(modelID: "test-model", exceptVersion: "2") }),
        ]
        for (name, remove) in removals {
            let fixture = try AnalysisFixture()
            let cache = AnalysisCache(directory: fixture.cacheDirectory)
            let data = Data(repeating: 0x11, count: 75_000)
            let key = try fixture.key()
            let lease = try cache.putArtifact(fromFile: fixture.stagedFile(data), for: key)
            #expect(try remove(cache) == 1, "\(name)")
            #expect(try cache.openArtifact(for: key) == nil, "\(name)")
            #expect(try cache.sweepOrphanBlobs() == 0, "\(name)")
            #expect(try lease.mappedData() == data, "\(name)")
            lease.release()
            #expect(try cache.sweepOrphanBlobs() == 1, "\(name)")
            #expect(!exists(lease.url), "\(name)")
        }

        // Two results with the same bytes share one file, which stays until neither needs it. The other model
        // version's entry isn't touched.
        let sharedFixture = try AnalysisFixture()
        let shared = AnalysisCache(directory: sharedFixture.cacheDirectory)
        let bytes = Data((0..<80_000).map { UInt8($0 & 0xFF) })
        let old = try sharedFixture.key(version: "1"), new = try sharedFixture.key(version: "2")
        let oldLease = try shared.putArtifact(fromFile: sharedFixture.stagedFile(bytes), for: old)
        let newLease = try shared.putArtifact(fromFile: sharedFixture.stagedFile(bytes), for: new)
        #expect(oldLease.url == newLease.url)
        oldLease.release()
        newLease.release()
        #expect(try shared.invalidate(modelID: "test-model", exceptVersion: "2") == 1)
        let kept = try #require(try shared.openArtifact(for: new))
        #expect(try kept.mappedData() == bytes)
        kept.release()
        #expect(try shared.clear() == 1)
        #expect(!exists(newLease.url))
    }

    @Test func getReadsSpilledBlobsTransparentlyAndHandlesCorruptionOrLargeArtifacts() throws {
        let fixture = try AnalysisFixture()
        let cache = AnalysisCache(directory: fixture.cacheDirectory)
        let large = Data((0..<100_000).map { UInt8(($0 * 13) & 0xFF) })

        // Results over 64 KiB go to a file of their own, and are read back like the others.
        let spilled = try fixture.key(1), inline = try fixture.key(2)
        try cache.put(large, for: spilled)
        try cache.put(Data([3, 4]), for: inline)
        #expect(try cache.get([spilled, inline]).hits == [spilled: large, inline: Data([3, 4])])

        // Damaged results are forgotten, and the others stay.
        let lease = try #require(try cache.openArtifact(for: spilled))
        lease.release()
        var damaged = large
        damaged[0] ^= 0xFF
        try damaged.write(to: lease.url)
        #expect(try cache.get([spilled, inline]).hits == [inline: Data([3, 4])])
        #expect(try cache.stats().entries == 1)
        let damagedInline = try fixture.key(3)
        try cache.put(Data([1, 2]), for: damagedInline)
        try fixture.runSQL("UPDATE entries SET payload = x'FFFF' WHERE digest = '\(damagedInline.digest)'")
        #expect(try cache.get([damagedInline, inline]).hits == [inline: Data([3, 4])])

        // Computed again, a damaged result is whole again.
        try cache.put(large, for: spilled)
        #expect(try cache.get([spilled]).hits == [spilled: large])

        // A missing file is a miss too.
        try FileManager.default.removeItem(at: lease.url)
        #expect(try cache.openArtifact(for: spilled) == nil)
        #expect(try cache.stats().entries == 1)

        // Results over 2 MiB are left to `openArtifact`. That is not damage.
        let huge = try fixture.key(4)
        let hugeData = Data(repeating: 0x5A, count: (2 << 20) + 128)
        try cache.putArtifact(fromFile: fixture.stagedFile(hugeData), for: huge).release()
        #expect(try cache.get([huge]).hits.isEmpty)
        let reopened = try #require(try cache.openArtifact(for: huge))
        defer { reopened.release() }
        #expect(try reopened.mappedData() == hugeData)
    }
}
