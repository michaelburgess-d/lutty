import CoreGraphics
import Darwin
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers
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

    @Test func semanticIndexStoreRoundTripPermissionsAndRemoveAll() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-store-rt") { dir in
            let storeDir = dir.appendingPathComponent("semantic-index", isDirectory: true)
            let store = SemanticIndexStore(directory: storeDir)

            // Inert before first write: read operations do not create directory or SQLite file.
            #expect(try store.fetchAll(modelID: "openclip-vit-b32", modelVersion: "v1").isEmpty)
            #expect(try store.stats().items == 0)
            #expect(try store.stats().bytesOnDisk == 0)
            #expect(!FileManager.default.fileExists(atPath: storeDir.path))

            let stillURL = dir.appendingPathComponent("still.jpg")
            let videoURL = dir.appendingPathComponent("clip.mp4")
            try Data("still-bytes".utf8).write(to: stillURL)
            try Data("video-bytes".utf8).write(to: videoURL)

            let stillVec = Self.makeNormalizedVector(seed: 1)
            let videoMean = Self.makeNormalizedVector(seed: 2)
            let frame0 = Self.makeNormalizedVector(seed: 3)
            let frame1 = Self.makeNormalizedVector(seed: 4)

            try store.upsert(
                url: stillURL,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: stillVec,
                frames: [],
                updatedAt: 100
            )
            try store.upsert(
                url: videoURL,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: videoMean,
                frames: [
                    .init(timeSeconds: 4.0, vector: frame1),
                    .init(timeSeconds: 1.5, vector: frame0),
                ],
                updatedAt: 200
            )

            // Verify 0o600 permissions on index.sqlite and backup exclusion.
            let dbURL = storeDir.appendingPathComponent(SemanticIndexStore.databaseFileName)
            var fileInfo = stat()
            let statOK = dbURL.withUnsafeFileSystemRepresentation { path -> Bool in
                guard let path else { return false }
                return lstat(path, &fileInfo) == 0
            }
            #expect(statOK)
            #expect((fileInfo.st_mode & 0o777) == 0o600)
            let resourceValues = try dbURL.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(resourceValues.isExcludedFromBackup == true)

            #expect(try store.contains(url: stillURL, modelID: "openclip-vit-b32", modelVersion: "v1"))
            #expect(try store.contains(url: videoURL, modelID: "openclip-vit-b32", modelVersion: "v1"))

            let fetched = try store.fetchAll(modelID: "openclip-vit-b32", modelVersion: "v1")
            #expect(fetched.count == 2)

            let fetchedStill = try #require(fetched.first { $0.url.standardizedFileURL == stillURL.standardizedFileURL })
            #expect(fetchedStill.meanEmbedding.count == SemanticModel.embeddingDimension)
            #expect(fetchedStill.frames.isEmpty)
            #expect(SemanticRanking.cosineSimilarity(fetchedStill.meanEmbedding, stillVec) > 0.9999)
            for (a, b) in zip(fetchedStill.meanEmbedding, stillVec) {
                #expect(abs(a - b) < 2e-3)
            }

            let fetchedVideo = try #require(fetched.first { $0.url.standardizedFileURL == videoURL.standardizedFileURL })
            #expect(fetchedVideo.meanEmbedding.count == SemanticModel.embeddingDimension)
            #expect(SemanticRanking.cosineSimilarity(fetchedVideo.meanEmbedding, videoMean) > 0.9999)
            #expect(fetchedVideo.frames.count == 2)
            // Frames return sorted ascending by timestamp.
            #expect(fetchedVideo.frames.map(\.timeSeconds) == [1.5, 4.0])
            #expect(SemanticRanking.cosineSimilarity(fetchedVideo.frames[0].vector, frame0) > 0.9999)
            #expect(SemanticRanking.cosineSimilarity(fetchedVideo.frames[1].vector, frame1) > 0.9999)

            let stats = try store.stats()
            #expect(stats.items == 2)
            #expect(stats.frames == 2)
            #expect(stats.payloadBytes == Int64(4 * SemanticModel.embeddingDimension * 2))
            #expect(stats.bytesOnDisk > 0)

            try store.removeAll()
            let emptyStats = try store.stats()
            #expect(emptyStats.items == 0)
            #expect(emptyStats.frames == 0)
            #expect(emptyStats.payloadBytes == 0)
            #expect(try store.fetchAll(modelID: "openclip-vit-b32", modelVersion: "v1").isEmpty)
        }
    }

    @Test func semanticIndexStoreInvalidatesOnFingerprintChange() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-store-fp") { dir in
            let store = SemanticIndexStore(directory: dir.appendingPathComponent("index", isDirectory: true))
            let mediaURL = dir.appendingPathComponent("photo.jpg")
            try Data("version-one".utf8).write(to: mediaURL)

            let v1Vec = Self.makeNormalizedVector(seed: 10)
            try store.upsert(
                url: mediaURL,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: v1Vec
            )
            #expect(try store.contains(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v1"))

            // Rewrite file with different content and byte size -> SourceFingerprint changes -> cache miss.
            try Data("version-two-with-different-length-payload".utf8).write(to: mediaURL)
            #expect(try store.contains(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v1") == false)

            // Re-upserting replaces the stale row for the same (path, modelID, modelVersion).
            let v2Vec = Self.makeNormalizedVector(seed: 20)
            try store.upsert(
                url: mediaURL,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: v2Vec
            )
            #expect(try store.contains(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v1"))
            let fetched = try store.fetchAll(modelID: "openclip-vit-b32", modelVersion: "v1")
            #expect(fetched.count == 1)
            #expect(SemanticRanking.cosineSimilarity(fetched[0].meanEmbedding, v2Vec) > 0.9999)
        }
    }

    @Test func semanticIndexStoreIsolatesModelVersionsWithoutCollision() throws {
        // Key design: `identity_hash` is `AnalysisCacheKey.digest` incorporating `SourceFingerprint`,
        // `featureID`, `modelID`, and `modelVersion`. Upserting the same file under two model versions
        // therefore produces two distinct primary keys that coexist without colliding.
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-store-versions") { dir in
            let store = SemanticIndexStore(directory: dir.appendingPathComponent("index", isDirectory: true))
            let mediaURL = dir.appendingPathComponent("shared.jpg")
            try Data("same-media-file".utf8).write(to: mediaURL)

            let vecV1 = Self.makeNormalizedVector(seed: 31)
            let vecV2 = Self.makeNormalizedVector(seed: 97)

            let hashV1 = try SemanticIndexStore.identityHash(for: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v1")
            let hashV2 = try SemanticIndexStore.identityHash(for: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v2")
            #expect(hashV1 != hashV2)

            try store.upsert(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v1", meanEmbedding: vecV1)
            try store.upsert(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v2", meanEmbedding: vecV2)

            #expect(try store.contains(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v1"))
            #expect(try store.contains(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v2"))
            #expect(try store.contains(url: mediaURL, modelID: "openclip-vit-b32", modelVersion: "v3") == false)
            #expect(try store.stats().items == 2)

            let fetchedV1 = try store.fetchAll(modelID: "openclip-vit-b32", modelVersion: "v1")
            let fetchedV2 = try store.fetchAll(modelID: "openclip-vit-b32", modelVersion: "v2")
            #expect(fetchedV1.count == 1)
            #expect(fetchedV2.count == 1)
            #expect(SemanticRanking.cosineSimilarity(fetchedV1[0].meanEmbedding, vecV1) > 0.9999)
            #expect(SemanticRanking.cosineSimilarity(fetchedV2[0].meanEmbedding, vecV2) > 0.9999)
            #expect(SemanticRanking.cosineSimilarity(fetchedV1[0].meanEmbedding, fetchedV2[0].meanEmbedding) < 0.9)
        }
    }

    // MARK: - Tiny 64×36 Synthetic Fixture Generators

    fileprivate static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    fileprivate static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to create PNG destination at \(url.path).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Failed to finalize PNG at \(url.path).")
        }
    }
}
