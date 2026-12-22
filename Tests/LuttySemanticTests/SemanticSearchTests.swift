import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttySemantic

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SemanticSearchTests {
    // MARK: - CLIPTokenizer

    private static func makeSyntheticCLIPTokenizer(
        merges: [(String, String)]? = nil
    ) -> CLIPTokenizer {
        // Construct symbols via CLIP's byte-encoder mapping so BPE exercises the real encoder table.
        let a = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "a"))
        let b = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "b"))
        let c = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "c"))
        let d = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "d"))
        let o = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "o"))
        let n = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "n"))
        let t = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "t"))
        let apos = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "'"))
        let s = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "s"))
        let u = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "u"))

        let vocab: [String: Int] = [
            a: 10,
            b: 11,
            c: 12,
            "\(a)</w>": 13,
            "\(b)</w>": 14,
            "\(c)</w>": 15,
            "\(a)\(b)": 20,
            "\(b)\(c)</w>": 21,
            "\(a)\(b)\(c)</w>": 22,
            d: 30,
            o: 31,
            "\(n)</w>": 32,
            "\(d)\(o)": 33,
            "\(d)\(o)\(n)</w>": 34,
            apos: 35,
            "\(t)</w>": 36,
            "\(apos)\(t)</w>": 37,
            s: 40,
            u: 41,
            "\(s)\(u)": 42,
            "\(s)\(u)\(n)</w>": 43,
            CLIPTokenizer.startOfTextToken: Int(CLIPTokenizer.startOfTextID),
            CLIPTokenizer.endOfTextToken: Int(CLIPTokenizer.endOfTextID),
        ]

        let defaultMerges: [(String, String)] = [
            (a, b),
            ("\(a)\(b)", "\(c)</w>"),
            (d, o),
            ("\(d)\(o)", "\(n)</w>"),
            (apos, "\(t)</w>"),
            (s, u),
            ("\(s)\(u)", "\(n)</w>"),
        ]

        return CLIPTokenizer(vocab: vocab, merges: merges ?? defaultMerges)
    }

    @Test func clipTokenizerLowercasesCollapsesWhitespaceAndSplitsContractions() {
        let tokenizer = Self.makeSyntheticCLIPTokenizer()

        let mixed = tokenizer.encode("  Don't\t\n  SUN  ")
        let lower = tokenizer.encode("don't sun")
        #expect(mixed == lower)

        // "don't" splits into separate regex pieces "don" -> "don</w>" (34) and "'t" -> "'t</w>" (37).
        #expect(Array(mixed.prefix(5)) == [
            CLIPTokenizer.startOfTextID,
            34, // "don</w>"
            37, // "'t</w>"
            43, // "sun</w>"
            CLIPTokenizer.endOfTextID,
        ])
        #expect(mixed.dropFirst(5).allSatisfy { $0 == 0 })
    }

    // MARK: - SemanticIndexStore

    private static func makeNormalizedVector(dim: Int = SemanticModel.embeddingDimension, seed: Int) -> [Float] {
        var raw = [Float](repeating: 0, count: dim)
        for index in 0..<dim {
            let phase = Double((index + 1) * (seed + 1)) * 0.173
            raw[index] = Float(sin(phase) + 0.5 * cos(phase * 0.37))
        }
        return SemanticRanking.l2Normalize(raw)
    }

    @Test func semanticIndexStoreInvalidatesOnFingerprintChange() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-store") { dir in
            let folder = dir.appendingPathComponent("semantic-index", isDirectory: true)
            let store = SemanticIndexStore(directory: folder)
            let model = "openclip-vit-b32"
            func alike(_ a: [Float], _ b: [Float]) -> Bool { SemanticRanking.cosineSimilarity(a, b) > 0.9999 }

            // Looking creates nothing.
            #expect(try store.fetchAll(modelID: model, modelVersion: "v1").isEmpty)
            #expect(try store.stats().items == 0)
            #expect(try store.stats().bytesOnDisk == 0)
            let empty = try store.revision()
            #expect(!FileManager.default.fileExists(atPath: folder.path))

            let still = dir.appendingPathComponent("still.jpg"), video = dir.appendingPathComponent("clip.mp4")
            try Data("still-bytes".utf8).write(to: still)
            try Data("video-bytes".utf8).write(to: video)
            let vectors = (0..<6).map { Self.makeNormalizedVector(seed: $0) }

            // Every write changes the revision, and nothing else does.
            var revisions = [empty]
            func expectNewRevision(_ step: String) throws {
                let revision = try store.revision()
                #expect(!revisions.contains(revision), "\(step)")
                #expect(try store.revision() == revision, "\(step)")
                revisions.append(revision)
            }
            try store.upsert(url: still, modelID: model, modelVersion: "v1", meanEmbedding: vectors[0], updatedAt: 100)
            try expectNewRevision("still")
            try store.upsert(url: video, modelID: model, modelVersion: "v1", meanEmbedding: vectors[1],
                             frames: [.init(timeSeconds: 4, vector: vectors[3]), .init(timeSeconds: 1.5, vector: vectors[2])],
                             updatedAt: 200)
            try expectNewRevision("video")

            // Only the user can read the index, and it isn't backed up.
            let database = folder.appendingPathComponent(SemanticIndexStore.databaseFileName)
            let permissions = try FileManager.default.attributesOfItem(atPath: database.path)[.posixPermissions] as? Int
            #expect(permissions == 0o600)
            #expect(try database.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)

            let all = try store.fetchAll(modelID: model, modelVersion: "v1")
            #expect(all.count == 2)
            let storedStill = try #require(all.first { $0.url.standardizedFileURL == still.standardizedFileURL })
            #expect(storedStill.frames.isEmpty)
            #expect(zip(storedStill.meanEmbedding, vectors[0]).allSatisfy { abs($0 - $1) < 2e-3 })
            #expect(storedStill.meanEmbedding.count == SemanticModel.embeddingDimension)
            let storedVideo = try #require(all.first { $0.url.standardizedFileURL == video.standardizedFileURL })
            #expect(alike(storedVideo.meanEmbedding, vectors[1]))
            #expect(storedVideo.frames.map(\.timeSeconds) == [1.5, 4])
            #expect(zip(storedVideo.frames, vectors[2...3]).allSatisfy { alike($0.vector, $1) })
            let stats = try store.stats()
            #expect(stats.items == 2)
            #expect(stats.frames == 2)
            #expect(stats.payloadBytes == Int64(4 * SemanticModel.embeddingDimension * 2))
            #expect(stats.bytesOnDisk > 0)

            // Looking one up gives what reading them all does, for that model version only.
            for item in all {
                #expect(try store.embedding(identityHash: item.identityHash, modelID: model, modelVersion: "v1")
                            == item.meanEmbedding)
                #expect(try store.embedding(identityHash: item.identityHash, modelID: model, modelVersion: "v2") == nil)
            }

            // Two model versions keep their own.
            try store.upsert(url: still, modelID: model, modelVersion: "v2", meanEmbedding: vectors[4])
            #expect(try store.contains(url: still, modelID: model, modelVersion: "v1"))
            #expect(try store.contains(url: still, modelID: model, modelVersion: "v2"))
            #expect(try !store.contains(url: still, modelID: model, modelVersion: "v3"))
            #expect(try store.stats().items == 3)
            let second = try store.fetchAll(modelID: model, modelVersion: "v2")
            #expect(second.count == 1 && second.allSatisfy { alike($0.meanEmbedding, vectors[4]) })

            // A file that changed has to be read again, and its new entry takes the place of the old.
            try Data("still-bytes, edited".utf8).write(to: still)
            #expect(try !store.contains(url: still, modelID: model, modelVersion: "v1"))
            #expect(try store.contains(url: video, modelID: model, modelVersion: "v1"))
            try store.upsert(url: still, modelID: model, modelVersion: "v1", meanEmbedding: vectors[5], updatedAt: 300)
            try expectNewRevision("changed still")
            #expect(try store.contains(url: still, modelID: model, modelVersion: "v1"))
            let updated = try store.fetchAll(modelID: model, modelVersion: "v1")
            #expect(updated.count == 2)
            #expect(updated.contains { alike($0.meanEmbedding, vectors[5]) })
            #expect(!updated.contains { alike($0.meanEmbedding, vectors[0]) })

            try store.removeAll()
            let removed = try store.stats()
            #expect(removed.items == 0 && removed.frames == 0 && removed.payloadBytes == 0)
            #expect(try store.fetchAll(modelID: model, modelVersion: "v1").isEmpty)
            #expect(try store.revision() == empty)
        }
    }
}
