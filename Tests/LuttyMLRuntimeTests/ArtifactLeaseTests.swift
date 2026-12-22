import Foundation
import os
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

@Suite("Artifact leases and progress", .fastTest, .timeLimit(.minutes(1)))
struct ArtifactLeaseTests {
    private func key(in directory: URL) throws -> AnalysisCacheKey {
        let source = directory.appending(path: "source.mov")
        try Data("source".utf8).write(to: source)
        return try AnalysisCacheKey(
            source: try #require(SourceFingerprint(source)),
            featureID: "test.feature",
            modelID: "test-model",
            modelVersion: "1",
            parameters: ["sample": 1],
            schemaVersion: 1
        )
    }

    @Test func inlineArtifactIsWrittenOutOnlyWhenItsFileIsAskedFor() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-lease") { dir in
            let cacheDirectory = dir.appending(path: "cache", directoryHint: .isDirectory)
            let cache = AnalysisCache(directory: cacheDirectory)
            let cacheKey = try key(in: dir)
            let data = Data((0..<2_000).map { UInt8($0 & 0xFF) })
            try cache.put(data, for: cacheKey)
            func leaseFiles() throws -> [String] {
                try FileManager.default.contentsOfDirectory(atPath: cacheDirectory.path)
                    .filter { $0.hasPrefix(".inline-lease-") }
            }

            let lease = try #require(try cache.openArtifact(for: cacheKey))
            #expect(try lease.mappedData() == data)
            #expect(try leaseFiles().isEmpty)

            let url = lease.url
            #expect(try leaseFiles() == [url.lastPathComponent])
            #expect(lease.url == url)
            #expect(try Data(contentsOf: url) == data)
            let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600)

            lease.release()
            #expect(try leaseFiles().isEmpty)
            #expect(throws: (any Error).self) { try lease.mappedData() }
            _ = lease.url
            #expect(try leaseFiles().isEmpty)
        }
    }

    @Test func burstOfProgressEndsOnTheLastValue() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "lutty-progress-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let scheduler = AnalysisScheduler(
            cache: AnalysisCache(directory: dir.appending(path: "cache", directoryHint: .isDirectory)),
            initialResourceState: SystemResourceState(),
            observeSystemNotifications: false
        )
        let request = AnalysisJobRequest(
            cacheKey: try key(in: dir),
            title: "progress",
            featureID: "test.feature",
            sourceURL: dir.appending(path: "source.mov"),
            modelID: "test-model",
            weightClass: .light,
            priority: .interactive
        )
        let seen = OSAllocatedUnfairLock<[Double]>(initialState: [])
        await scheduler.setEventHandler { _, event in
            if case .progress(let progress) = event, let fraction = progress.fraction {
                seen.withLock { $0.append(fraction) }
            }
        }
        _ = try await scheduler.submit(request) { context in
            for step in 1...500 {
                context.reportProgress(AnalysisProgress(fraction: Double(step) / 500, stage: "Working"))
            }
            for _ in 0..<2_000 where seen.withLock({ $0.last }) != 1 {
                try await Task.sleep(for: .milliseconds(5))
            }
            return "done"
        }
        let fractions = seen.withLock { $0 }
        #expect(fractions.last == 1)
        #expect(fractions == fractions.sorted())
    }
}
