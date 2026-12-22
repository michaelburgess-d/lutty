import Foundation
import Testing
@testable import LuttyCore
@testable import LuttySemantic

@Suite("Semantic index revision", .fastTest, .timeLimit(.minutes(1)))
struct SemanticIndexRevisionTests {
    @Test func revisionFollowsWritesAndLookupMatchesTheFullRead() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-revision") { dir in
            let store = SemanticIndexStore(directory: dir.appendingPathComponent("index", isDirectory: true))
            let files = ["a.jpg", "b.jpg"].map { dir.appendingPathComponent($0) }
            for file in files { try Data(file.lastPathComponent.utf8).write(to: file) }
            func vector(_ seed: Int) -> [Float] {
                SemanticRanking.l2Normalize((0..<512).map { sin(Float($0 + 1) * Float(seed)) })
            }
            func identity(_ file: URL) throws -> String {
                try SemanticIndexStore.identityHash(for: file, modelID: "model", modelVersion: "v1")
            }

            let empty = try store.revision()
            #expect(try store.embedding(identityHash: identity(files[0]), modelID: "model", modelVersion: "v1") == nil)
            var revisions = [empty]
            for (index, file) in files.enumerated() {
                try store.upsert(url: file, modelID: "model", modelVersion: "v1", meanEmbedding: vector(index + 1),
                                 updatedAt: 100 + Double(index))
                let revision = try store.revision()
                #expect(!revisions.contains(revision))
                #expect(try store.revision() == revision)
                revisions.append(revision)
            }
            try store.upsert(url: files[0], modelID: "model", modelVersion: "v1", meanEmbedding: vector(3), updatedAt: 200)
            #expect(try !revisions.contains(store.revision()))

            let all = try store.fetchAll(modelID: "model", modelVersion: "v1")
            #expect(all.count == 2)
            for item in all {
                let found = try store.embedding(identityHash: item.identityHash, modelID: "model", modelVersion: "v1")
                #expect(found == item.meanEmbedding)
                #expect(try store.embedding(identityHash: item.identityHash, modelID: "model", modelVersion: "v2") == nil)
            }

            try store.removeAll()
            #expect(try store.revision() == empty)
        }
    }

    @Test func evictionStillHoldsTheLimitOnceTheFileOutgrowsIt() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-evict") { dir in
            // 512 half floats are 1,024 bytes, so 64 of them fit.
            let store = SemanticIndexStore(
                directory: dir.appendingPathComponent("index", isDirectory: true), byteLimit: 65_536
            )
            let vector = SemanticRanking.l2Normalize([Float](repeating: 1, count: 512))
            var files: [URL] = []
            for index in 0..<70 {
                let file = dir.appendingPathComponent("\(index).jpg")
                try Data("\(index)".utf8).write(to: file)
                files.append(file)
                try store.upsert(url: file, modelID: "model", modelVersion: "v1", meanEmbedding: vector,
                                 updatedAt: Double(index + 1))
                #expect(try store.stats().items == min(index + 1, 64))
            }
            #expect(try !store.contains(url: files[5], modelID: "model", modelVersion: "v1"))
            #expect(try store.contains(url: files[6], modelID: "model", modelVersion: "v1"))
        }
    }
}
