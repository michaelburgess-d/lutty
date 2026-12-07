import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SemanticSearchTests {
    // MARK: - Types

    @Test func typesCodableAndBackendIdentifiers() throws {
        #expect(SemanticBackend.visionFeaturePrint.rawValue == "vision-featureprint")
        #expect(SemanticBackend.openCLIP.rawValue == "openclip")
        #expect(VisionSimilarity.backend == .visionFeaturePrint)

        let url = URL(fileURLWithPath: "/tmp/example.jpg")
        for source in SemanticMatch.Source.allCases {
            let match = SemanticMatch(url: url, score: 0.75, bestTime: 4.5, source: source)
            let data = try JSONEncoder().encode(match)
            let decoded = try JSONDecoder().decode(SemanticMatch.self, from: data)
            #expect(decoded == match)
        }
    }

    // MARK: - Cosine Similarity & L2 Normalization

    @Test func l2NormalizeHandlesNormalZeroEmptyAndNonFiniteVectors() {
        let normalized = SemanticRanking.l2Normalize([3, 4])
        #expect(normalized.count == 2)
        #expect(abs(normalized[0] - 0.6) < 1e-6)
        #expect(abs(normalized[1] - 0.8) < 1e-6)

        #expect(SemanticRanking.l2Normalize([]).isEmpty)
        #expect(SemanticRanking.l2Normalize([0, 0, 0]) == [0, 0, 0])
        #expect(SemanticRanking.l2Normalize([1, .nan, 2]) == [0, 0, 0])
        #expect(SemanticRanking.l2Normalize([1, .infinity]) == [0, 0])

        // Double accumulation avoids Float overflow/underflow on extreme magnitudes.
        let huge = SemanticRanking.l2Normalize([3e25, 4e25])
        #expect(abs(huge[0] - 0.6) < 1e-5)
        #expect(abs(huge[1] - 0.8) < 1e-5)

        let tiny = SemanticRanking.l2Normalize([3e-25, 4e-25])
        #expect(abs(tiny[0] - 0.6) < 1e-5)
        #expect(abs(tiny[1] - 0.8) < 1e-5)
    }

    @Test func cosineSimilarityEdgeCasesAndGeometry() {
        #expect(abs(SemanticRanking.cosineSimilarity([1, 2, 3], [1, 2, 3]) - 1.0) < 1e-6)
        #expect(abs(SemanticRanking.cosineSimilarity([1, 2, 3], [5, 10, 15]) - 1.0) < 1e-6)
        #expect(abs(SemanticRanking.cosineSimilarity([1, 0], [-1, 0]) + 1.0) < 1e-6)
        #expect(abs(SemanticRanking.cosineSimilarity([1, 0], [0, 1])) < 1e-6)

        let expected45 = Float(1.0 / sqrt(2.0))
        #expect(abs(SemanticRanking.cosineSimilarity([1, 0], [1, 1]) - expected45) < 1e-6)

        // Degenerate / invalid inputs return 0.
        #expect(SemanticRanking.cosineSimilarity([], []) == 0)
        #expect(SemanticRanking.cosineSimilarity([1, 0], [1, 0, 0]) == 0)
        #expect(SemanticRanking.cosineSimilarity([0, 0], [1, 0]) == 0)
        #expect(SemanticRanking.cosineSimilarity([1, .nan], [1, 0]) == 0)
        #expect(SemanticRanking.cosineSimilarity([1, .infinity], [1, 0]) == 0)
    }

    // MARK: - Deterministic Ranking

    @Test func rankAppliesThresholdLimitAndDeterministicPathTieBreaking() {
        let query: [Float] = [1, 0, 0]
        let urlA = URL(fileURLWithPath: "/media/a_tie.jpg")
        let urlB = URL(fileURLWithPath: "/media/b_tie.jpg")
        let urlBest = URL(fileURLWithPath: "/media/z_best.jpg")
        let urlBelow = URL(fileURLWithPath: "/media/c_below.jpg")
        let urlWrongDim = URL(fileURLWithPath: "/media/d_dim.jpg")
        let urlZero = URL(fileURLWithPath: "/media/e_zero.jpg")

        // Pass tied candidates in reverse path order to prove deterministic tie-break by URL path.
        let candidates: [SemanticRanking.Candidate] = [
            .init(url: urlB, vector: [0.5, 0.5, 0]),          // cos ≈ 0.7071
            .init(url: urlBelow, vector: [0.2, 0.98, 0]),     // cos ≈ 0.200 < 0.22
            .init(url: urlWrongDim, vector: [1, 0]),          // invalid dimension
            .init(url: urlZero, vector: [0, 0, 0]),           // zero norm
            .init(url: urlA, vector: [0.5, 0.5, 0]),          // cos ≈ 0.7071 (tie with B)
            .init(url: urlBest, vector: [1, 0, 0], bestTime: 12.5),
        ]

        let ranked = SemanticRanking.rank(query: query, candidates: candidates)
        #expect(ranked.map(\.url) == [urlBest, urlA, urlB])
        #expect(ranked.allSatisfy { $0.source == .semantic })
        #expect(ranked[0].bestTime == 12.5)
        #expect(abs(ranked[0].score - 1.0) < 1e-6)
        #expect(abs(ranked[1].score - ranked[2].score) < 1e-6)

        // Limit caps output.
        let top2 = SemanticRanking.rank(query: query, candidates: candidates, limit: 2)
        #expect(top2.map(\.url) == [urlBest, urlA])
        #expect(SemanticRanking.rank(query: query, candidates: candidates, limit: 0).isEmpty)

        // Lower threshold includes urlBelow, but still excludes invalid dim/zero vectors.
        let permissive = SemanticRanking.rank(query: query, candidates: candidates, threshold: -1.0)
        #expect(permissive.map(\.url) == [urlBest, urlA, urlB, urlBelow])

        // Invalid query returns empty.
        #expect(SemanticRanking.rank(query: [0, 0, 0], candidates: candidates, threshold: -1.0).isEmpty)
        #expect(SemanticRanking.rank(query: [], candidates: candidates, threshold: -1.0).isEmpty)
    }

    @Test func rankCollapsesMultiFrameCandidatesPerURLToBestScore() {
        let clipURL = URL(fileURLWithPath: "/media/clip.mp4")
        let candidates: [SemanticRanking.Candidate] = [
            .init(url: clipURL, vector: [0.5, 0.866], bestTime: 2.0),
            .init(url: clipURL, vector: [0.95, 0.312], bestTime: 14.0),
            .init(url: clipURL, vector: [0.7, 0.714], bestTime: 6.0),
        ]

        let ranked = SemanticRanking.rank(query: [1, 0], candidates: candidates)
        #expect(ranked.count == 1)
        #expect(ranked[0].url == clipURL)
        #expect(ranked[0].bestTime == 14.0)
        #expect(ranked[0].score > 0.94)
    }

    // MARK: - Hybrid Filename-First Merge

    @Test func mergeHybridKeepsFilenameOrderDeduplicatesBothAndSortsSemanticTail() {
        let fileZ = URL(fileURLWithPath: "/media/z_sunset.jpg")
        let fileA = URL(fileURLWithPath: "/media/a_sunset.mp4")
        let semHigh = URL(fileURLWithPath: "/media/m_visual_high.jpg")
        let semTieB = URL(fileURLWithPath: "/media/b_visual_tie.jpg")
        let semTieA = URL(fileURLWithPath: "/media/a_visual_tie.jpg")

        // Filename order intentionally non-alphabetical (Z before A) to verify stable input order.
        let filenameMatches = [fileZ, fileA, fileZ]
        let semanticMatches = [
            SemanticMatch(url: semTieB, score: 0.40, bestTime: nil, source: .semantic),
            SemanticMatch(url: fileA, score: 0.62, bestTime: 8.0, source: .semantic),
            SemanticMatch(url: semHigh, score: 0.85, bestTime: 3.0, source: .semantic),
            SemanticMatch(url: semTieA, score: 0.40, bestTime: nil, source: .semantic),
        ]

        let merged = SemanticRanking.mergeHybrid(
            filenameMatches: filenameMatches,
            semanticMatches: semanticMatches
        )

        #expect(merged.map(\.url) == [fileZ, fileA, semHigh, semTieA, semTieB])
        #expect(merged.map(\.source) == [.filename, .both, .semantic, .semantic, .semantic])
        #expect(merged[1].score == 0.62)
        #expect(merged[1].bestTime == 8.0)
        #expect(merged[2].bestTime == 3.0)

        let limited = SemanticRanking.mergeHybrid(
            filenameMatches: filenameMatches,
            semanticMatches: semanticMatches,
            limit: 3
        )
        #expect(limited.map(\.url) == [fileZ, fileA, semHigh])
        #expect(SemanticRanking.mergeHybrid(filenameMatches: filenameMatches, semanticMatches: semanticMatches, limit: 0).isEmpty)
    }

    // MARK: - Vision FeaturePrint Similarity

    @Test func similarityScoreMappingIsMonotonicAndBounded() {
        #expect(VisionSimilarity.similarityScore(forDistance: 0) == 1.0)
        #expect(VisionSimilarity.similarityScore(forDistance: -0.5) == 1.0)
        #expect(abs(VisionSimilarity.similarityScore(forDistance: 1.0) - 0.5) < 1e-6)
        #expect(abs(VisionSimilarity.similarityScore(forDistance: 3.0) - 0.25) < 1e-6)
        #expect(VisionSimilarity.similarityScore(forDistance: 0.2) > VisionSimilarity.similarityScore(forDistance: 0.8))
        #expect(VisionSimilarity.similarityScore(forDistance: .nan) == 0)
        #expect(VisionSimilarity.similarityScore(forDistance: .infinity) == 0)
    }

    @Test func visionSimilarityRanksIdenticalAboveDifferentSkipsCorruptAndCaches() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-tests") { dir in
            let anchorURL = dir.appendingPathComponent("01_anchor.png")
            let identicalURL = dir.appendingPathComponent("02_identical.png")
            let differentURL = dir.appendingPathComponent("03_different.png")
            let corruptURL = dir.appendingPathComponent("04_corrupt.png")

            // Tiny 64x36 generated PNG fixtures with distinct visual structures.
            let stripesImage = Self.makeStripeScene(width: 64, height: 36)
            let checkerImage = Self.makeCheckerScene(width: 64, height: 36)
            try Self.writePNG(stripesImage, to: anchorURL)
            try Self.writePNG(stripesImage, to: identicalURL)
            try Self.writePNG(checkerImage, to: differentURL)
            try Data("not-a-valid-png".utf8).write(to: corruptURL)

            let cache = AnalysisCache(directory: dir.appendingPathComponent("analysis-cache", isDirectory: true))
            let engine = VisionSimilarity(cache: cache, maxConcurrency: 2)

            // Direct feature-print computation & LFP1 roundtrip.
            let anchorPrint = try await engine.featurePrint(for: anchorURL)
            let identicalPrint = try await engine.featurePrint(for: identicalURL)
            let differentPrint = try await engine.featurePrint(for: differentURL)

            #expect(CullGrouper.decodeFeaturePrintVector(anchorPrint)?.isEmpty == false)
            let identicalDist = try #require(CullGrouper.visionFeatureDistance(anchorPrint, identicalPrint))
            let differentDist = try #require(CullGrouper.visionFeatureDistance(anchorPrint, differentPrint))
            #expect(identicalDist < 1e-4)
            #expect(differentDist > identicalDist)

            // Verify AnalysisCache populated with the expected featureID.
            let stats = try cache.stats(feature: VisionSimilarity.featureID)
            #expect(stats.entries == 3)

            // Find Similar excludes anchor, skips corrupt file, and ranks identical #1 above different.
            let matches = await engine.findSimilar(
                to: anchorURL,
                among: [anchorURL, differentURL, corruptURL, identicalURL]
            )
            #expect(matches.count == 2)
            #expect(matches.map(\.url) == [identicalURL, differentURL])
            #expect(matches.allSatisfy { $0.source == .similarity })
            #expect(matches[0].score > 0.999)
            #expect(matches[0].score > matches[1].score)

            // Limit restricts output count.
            let top1 = await engine.findSimilar(
                to: anchorURL,
                among: [anchorURL, differentURL, identicalURL],
                limit: 1
            )
            #expect(top1.map(\.url) == [identicalURL])

            // Degrades cleanly to no-cache when AnalysisCache is nil.
            let uncachedEngine = VisionSimilarity(cache: nil, maxConcurrency: 2)
            let uncachedMatches = await uncachedEngine.findSimilar(
                to: anchorURL,
                among: [anchorURL, differentURL, identicalURL]
            )
            #expect(uncachedMatches.map(\.url) == [identicalURL, differentURL])
            #expect(abs(uncachedMatches[0].score - matches[0].score) < 1e-5)

            // Cancelled task returns empty promptly without hanging.
            let cancelledTask = Task {
                await uncachedEngine.findSimilar(
                    to: anchorURL,
                    among: [differentURL, identicalURL]
                )
            }
            cancelledTask.cancel()
            let cancelledResult = await cancelledTask.value
            #expect(cancelledResult.isEmpty)
        }
    }

    @Test func visionFeaturePrintForceRefreshRecomputesAndOverwritesCache() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-force-refresh") { dir in
            let imageURL = dir.appendingPathComponent("scene.png")
            try Self.writePNG(Self.makeStripeScene(width: 64, height: 36), to: imageURL)

            let cache = AnalysisCache(directory: dir.appendingPathComponent("analysis-cache", isDirectory: true))
            let engine = VisionSimilarity(cache: cache, maxConcurrency: 1)

            let fingerprint = try #require(SourceFingerprint(imageURL.standardizedFileURL))
            let cacheKey = try #require(VisionSimilarity.cacheKey(for: fingerprint))
            let sentinel = Data("stale-sentinel-feature-print".utf8)
            try cache.put(sentinel, for: cacheKey)

            // Default read returns the cached sentinel without recomputing.
            let cachedHit = try await engine.featurePrint(for: imageURL)
            #expect(cachedHit == sentinel)
            #expect(try cache.stats(feature: VisionSimilarity.featureID).entries == 1)

            // forceRefresh bypasses cache read, computes a valid Vision print, and replaces the cache entry.
            let refreshed = try await engine.featurePrint(for: imageURL, forceRefresh: true)
            #expect(refreshed != sentinel)
            #expect(CullGrouper.decodeFeaturePrintVector(refreshed)?.isEmpty == false)
            #expect(try cache.stats(feature: VisionSimilarity.featureID).entries == 1)

            // Subsequent cached read observes the newly persisted print rather than the sentinel.
            let afterRefresh = try await engine.featurePrint(for: imageURL)
            #expect(afterRefresh == refreshed)
        }
    }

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

    @Test func clipTokenizerFramingPaddingAndByteEncoderTable() {
        #expect(CLIPTokenizer.startOfTextID == 49406)
        #expect(CLIPTokenizer.endOfTextID == 49407)
        #expect(CLIPTokenizer.contextLength == 77)

        // Spot-check standard CLIP/GPT-2 byte-encoder boundary mappings.
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 0) == "\u{0100}")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 32) == "\u{0120}") // space -> 'Ġ'
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 33) == "!")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 126) == "~")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 127) == "\u{0121}")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 161) == "¡")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 173) == "\u{0143}")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 174) == "®")
        #expect(CLIPTokenizer.byteEncodedSymbol(for: 255) == "ÿ")

        let tokenizer = Self.makeSyntheticCLIPTokenizer()

        // Empty and whitespace-only strings produce [SOT, EOT, 0, ... 0] of length 77.
        for emptyInput in ["", "   ", "\t\n  \r\n"] {
            let ids = tokenizer.encode(emptyInput)
            #expect(ids.count == CLIPTokenizer.contextLength)
            #expect(ids[0] == CLIPTokenizer.startOfTextID)
            #expect(ids[1] == CLIPTokenizer.endOfTextID)
            #expect(ids.dropFirst(2).allSatisfy { $0 == 0 })
        }

        // Short string frames merged tokens cleanly and zero-pads the tail.
        let short = tokenizer.encode("sun abc")
        #expect(short.count == CLIPTokenizer.contextLength)
        #expect(Array(short.prefix(4)) == [
            CLIPTokenizer.startOfTextID,
            43, // "sun</w>"
            22, // "abc</w>"
            CLIPTokenizer.endOfTextID,
        ])
        #expect(short.dropFirst(4).allSatisfy { $0 == 0 })
    }

    @Test func clipTokenizerRespectsMergeRankOrder() {
        let a = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "a"))
        let b = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "b"))
        let c = CLIPTokenizer.byteEncodedSymbol(for: UInt8(ascii: "c"))

        // Rank order 1: ("a", "b") has higher priority than ("b", "c</w>"),
        // leaving ["ab", "c</w>"] (no ("ab", "c</w>") merge defined).
        let abFirst = Self.makeSyntheticCLIPTokenizer(merges: [
            (a, b),
            (b, "\(c)</w>"),
        ])
        let abIDs = abFirst.encode("abc")
        #expect(Array(abIDs.prefix(4)) == [
            CLIPTokenizer.startOfTextID,
            20, // "ab"
            15, // "c</w>"
            CLIPTokenizer.endOfTextID,
        ])

        // Rank order 2: ("b", "c</w>") has higher priority than ("a", "b"),
        // leaving ["a", "bc</w>"] (no ("a", "bc</w>") merge defined).
        let bcFirst = Self.makeSyntheticCLIPTokenizer(merges: [
            (b, "\(c)</w>"),
            (a, b),
        ])
        let bcIDs = bcFirst.encode("abc")
        #expect(Array(bcIDs.prefix(4)) == [
            CLIPTokenizer.startOfTextID,
            10, // "a"
            21, // "bc</w>"
            CLIPTokenizer.endOfTextID,
        ])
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

    @Test func clipTokenizerTruncatesLongInputWithEOTLast() {
        let tokenizer = Self.makeSyntheticCLIPTokenizer()

        // 100 tokens exceeds the 75-token body budget (77 - SOT - EOT).
        let longText = Array(repeating: "sun", count: 100).joined(separator: " ")
        let ids = tokenizer.encode(longText)
        #expect(ids.count == CLIPTokenizer.contextLength)
        #expect(ids[0] == CLIPTokenizer.startOfTextID)
        #expect(ids[CLIPTokenizer.contextLength - 1] == CLIPTokenizer.endOfTextID)
        #expect(ids[1..<(CLIPTokenizer.contextLength - 1)].allSatisfy { $0 == 43 })

        // Verify distinct trailing token past index 75 is dropped while EOT stays at index 76.
        let overflowText = (Array(repeating: "sun", count: 75) + ["abc", "abc"]).joined(separator: " ")
        let overflowIDs = tokenizer.encode(overflowText)
        #expect(overflowIDs.count == CLIPTokenizer.contextLength)
        #expect(overflowIDs[75] == 43)
        #expect(overflowIDs[76] == CLIPTokenizer.endOfTextID)
    }

    @Test func clipTokenizerHandlesUnicodeAndEmojiWithoutCrashing() {
        // Include the byte-encoded UTF-8 bytes of "é" (0xC3, 0xA9) merged into one token
        // to prove multi-byte UTF-8 runs through the byte encoder, while unmapped emoji bytes
        // are safely skipped without crashing.
        let eAcuteBytes = Array("é".utf8)
        let b0 = CLIPTokenizer.byteEncodedSymbol(for: eAcuteBytes[0])
        let b1 = CLIPTokenizer.byteEncodedSymbol(for: eAcuteBytes[1])
        let sun = CLIPTokenizer.byteEncode("sun") + "</w>"

        let vocab: [String: Int] = [
            b0: 100,
            "\(b1)</w>": 101,
            "\(b0)\(b1)</w>": 102,
            sun: 43,
            CLIPTokenizer.startOfTextToken: Int(CLIPTokenizer.startOfTextID),
            CLIPTokenizer.endOfTextToken: Int(CLIPTokenizer.endOfTextID),
        ]
        let merges: [(String, String)] = [
            (b0, "\(b1)</w>"),
            ("s", "u"),
            ("su", "n</w>"),
        ]
        let tokenizer = CLIPTokenizer(vocab: vocab, merges: merges)

        let ids = tokenizer.encode("🌅 é 日本語 sun 🌸")
        #expect(ids.count == CLIPTokenizer.contextLength)
        #expect(Array(ids.prefix(4)) == [
            CLIPTokenizer.startOfTextID,
            102, // byte-encoded "é</w>"
            43,  // "sun</w>"
            CLIPTokenizer.endOfTextID,
        ])
        #expect(ids.dropFirst(4).allSatisfy { $0 == 0 })

        // Pure unknown emoji/unicode still produces cleanly framed [SOT, EOT, 0...].
        let emojiOnly = tokenizer.encode("🌅🌸🏔️ 日本語")
        #expect(emojiOnly.count == CLIPTokenizer.contextLength)
        #expect(emojiOnly[0] == CLIPTokenizer.startOfTextID)
        #expect(emojiOnly[1] == CLIPTokenizer.endOfTextID)
        #expect(emojiOnly.dropFirst(2).allSatisfy { $0 == 0 })
    }

    @Test func clipTokenizerLoadsVocabAndMergesFilesRoundTrip() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-clip-tokenizer") { dir in
            let vocabURL = dir.appendingPathComponent("vocab.json")
            let mergesURL = dir.appendingPathComponent("merges.txt")

            let vocab: [String: Int] = [
                "a": 10,
                "b": 11,
                "c</w>": 15,
                "ab": 20,
                "abc</w>": 22,
                "d": 30,
                "o": 31,
                "n</w>": 32,
                "do": 33,
                "don</w>": 34,
                "'": 35,
                "t</w>": 36,
                "'t</w>": 37,
                "<|startoftext|>": Int(CLIPTokenizer.startOfTextID),
                "<|endoftext|>": Int(CLIPTokenizer.endOfTextID),
            ]
            let mergesText = """
            #version: 0.2
            a b
            ab c</w>
            d o
            do n</w>
            ' t</w>
            """

            try JSONEncoder().encode(vocab).write(to: vocabURL)
            try Data(mergesText.utf8).write(to: mergesURL)

            let fromFiles = try CLIPTokenizer(vocabURL: vocabURL, mergesURL: mergesURL)
            let fromMemory = CLIPTokenizer(
                vocab: vocab,
                merges: [
                    ("a", "b"),
                    ("ab", "c</w>"),
                    ("d", "o"),
                    ("do", "n</w>"),
                    ("'", "t</w>"),
                ]
            )

            let sample = "Don't abc"
            #expect(fromFiles.encode(sample) == fromMemory.encode(sample))
            #expect(Array(fromFiles.encode(sample).prefix(5)) == [
                CLIPTokenizer.startOfTextID,
                34, // "don</w>"
                37, // "'t</w>"
                22, // "abc</w>"
                CLIPTokenizer.endOfTextID,
            ])

            // Malformed merge line throws a descriptive error.
            let badMergesURL = dir.appendingPathComponent("bad-merges.txt")
            try Data("#version: 0.2\nonly_one_token\n".utf8).write(to: badMergesURL)
            #expect(throws: (any Error).self) {
                _ = try CLIPTokenizer(vocabURL: vocabURL, mergesURL: badMergesURL)
            }
        }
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

    @Test func semanticIndexStoreEvictsOldestItemsAndFramesByLRUByteCap() throws {
        try TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-store-lru") { dir in
            // Each 512-dim Float16 vector is 1,024 bytes. Cap at 2,500 bytes: fits 2 single-vector items
            // (2,048 B), overflows on a 3rd item (3,072 B), forcing eviction of the oldest updated_at item
            // along with all of its associated frames.
            let store = SemanticIndexStore(
                directory: dir.appendingPathComponent("index", isDirectory: true),
                byteLimit: 2_500
            )
            let url1 = dir.appendingPathComponent("01_oldest.mp4")
            let url2 = dir.appendingPathComponent("02_middle.jpg")
            let url3 = dir.appendingPathComponent("03_newest.jpg")
            try Data("one".utf8).write(to: url1)
            try Data("two".utf8).write(to: url2)
            try Data("three".utf8).write(to: url3)

            try store.upsert(
                url: url1,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: Self.makeNormalizedVector(seed: 1),
                frames: [.init(timeSeconds: 1.0, vector: Self.makeNormalizedVector(seed: 11))],
                updatedAt: 100
            )
            // Item 1 uses 2,048 B (mean + 1 frame) <= 2,500 B.
            #expect(try store.stats().items == 1)
            #expect(try store.stats().frames == 1)

            // Item 2 adds 1,024 B (total 3,072 B > 2,500 B) -> evicts item 1 and its frame.
            try store.upsert(
                url: url2,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: Self.makeNormalizedVector(seed: 2),
                updatedAt: 200
            )
            #expect(try store.contains(url: url1, modelID: "openclip-vit-b32", modelVersion: "v1") == false)
            #expect(try store.contains(url: url2, modelID: "openclip-vit-b32", modelVersion: "v1"))
            #expect(try store.stats().items == 1)
            #expect(try store.stats().frames == 0)

            // Item 3 adds 1,024 B (total 2,048 B <= 2,500 B) -> keeps both item 2 and item 3.
            try store.upsert(
                url: url3,
                modelID: "openclip-vit-b32",
                modelVersion: "v1",
                meanEmbedding: Self.makeNormalizedVector(seed: 3),
                updatedAt: 300
            )
            let stats = try store.stats()
            #expect(stats.items == 2)
            #expect(stats.frames == 0)
            #expect(stats.payloadBytes == 2_048)
            #expect(try store.contains(url: url2, modelID: "openclip-vit-b32", modelVersion: "v1"))
            #expect(try store.contains(url: url3, modelID: "openclip-vit-b32", modelVersion: "v1"))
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

    // MARK: - SemanticIndexer

    @Test func semanticIndexerSampleTimesRespectClampBoundsAndMonotonicity() {
        #expect(SemanticIndexer.sampleTimes(duration: 0) == [0])
        #expect(SemanticIndexer.sampleTimes(duration: -5) == [0])
        #expect(SemanticIndexer.sampleTimes(duration: .nan) == [0])
        #expect(SemanticIndexer.sampleTimes(duration: .infinity) == [0])

        let cases: [(duration: Double, expectedCount: Int)] = [
            (1.0, 3),
            (6.0, 3),
            (10.0, 5),
            (100.0, 24),
        ]

        for (duration, expectedCount) in cases {
            let times = SemanticIndexer.sampleTimes(duration: duration)
            #expect(times.count == expectedCount)
            #expect(times.allSatisfy { $0 > 0 && $0 < duration })
            for index in 1..<times.count {
                #expect(times[index] > times[index - 1])
            }
            // Verify uniform spacing across all intervals.
            let expectedStep = duration / Double(expectedCount + 1)
            for (index, value) in times.enumerated() {
                #expect(abs(value - expectedStep * Double(index + 1)) < 1e-9)
            }
        }
    }

    @Test func semanticIndexerFailsFastWhenModelUnavailableAndLeavesStoreUntouched() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-indexer-missing") { dir in
            let emptyModelDir = dir.appendingPathComponent("empty-model", isDirectory: true)
            try FileManager.default.createDirectory(at: emptyModelDir, withIntermediateDirectories: true)
            let storeDir = dir.appendingPathComponent("index", isDirectory: true)

            let imageURL = dir.appendingPathComponent("sample.png")
            try Self.writePNG(Self.makeStripeScene(width: 64, height: 36), to: imageURL)

            let model = SemanticModel(modelDirectory: emptyModelDir)
            let store = SemanticIndexStore(directory: storeDir)
            let indexer = SemanticIndexer()

            await #expect(throws: LuttyError.self) {
                _ = try await indexer.index(urls: [imageURL], model: model, store: store)
            }
            // Store must remain completely untouched (not even created on disk).
            #expect(!FileManager.default.fileExists(atPath: storeDir.path))
            #expect(try store.stats().items == 0)
        }
    }

    // MARK: - SemanticModel (Unavailable / Inert Behaviour)

    @Test func semanticModelIsInertAndThrowsCleanlyWhenArtifactsMissing() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-semantic-model-missing") { dir in
            let emptyDir = dir.appendingPathComponent("missing-models", isDirectory: true)
            try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)

            #expect(SemanticModel.embeddingDimension == 512)
            #expect(SemanticModel.modelSpaceID == "openclip-vit-b32@spike")
            #expect(SemanticModel.isAvailable(in: emptyDir) == false)
            #expect(SemanticModel.isAvailable(in: dir.appendingPathComponent("nonexistent")) == false)

            // Partial directory (3 of 4 artifacts present) is still unavailable.
            let partialDir = dir.appendingPathComponent("partial-models", isDirectory: true)
            try FileManager.default.createDirectory(
                at: partialDir.appendingPathComponent(SemanticModel.defaultImageModelName, isDirectory: true),
                withIntermediateDirectories: true
            )
            try FileManager.default.createDirectory(
                at: partialDir.appendingPathComponent(SemanticModel.defaultTextModelName, isDirectory: true),
                withIntermediateDirectories: true
            )
            try Data("{}".utf8).write(to: partialDir.appendingPathComponent(SemanticModel.defaultVocabFileName))
            #expect(SemanticModel.isAvailable(in: partialDir) == false)

            let model = SemanticModel(modelDirectory: emptyDir)
            #expect(model.isAvailable == false)
            #expect(await model.isLoaded == false)

            let image = Self.makeStripeScene(width: 64, height: 36)
            await #expect(throws: LuttyError.self) {
                _ = try await model.embed(image: image)
            }
            await #expect(throws: LuttyError.self) {
                _ = try await model.embed(text: "a sunset")
            }
            await #expect(throws: LuttyError.self) {
                _ = try await model.embedQuery("sunset")
            }
            #expect(await model.isLoaded == false)
        }
    }

    // MARK: - Tiny 64×36 Synthetic Fixture Generators

    fileprivate static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Warm orange/blue vertical bands with a white horizon bar.
    fileprivate static func makeStripeScene(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let stripeWidth = max(1, width / 8)
        for i in 0..<8 {
            if i % 2 == 0 {
                ctx.setFillColor(red: 0.92, green: 0.42, blue: 0.12, alpha: 1)
            } else {
                ctx.setFillColor(red: 0.08, green: 0.25, blue: 0.65, alpha: 1)
            }
            ctx.fill(CGRect(x: i * stripeWidth, y: 0, width: stripeWidth, height: height))
        }
        ctx.setFillColor(red: 0.98, green: 0.96, blue: 0.90, alpha: 1)
        ctx.fill(CGRect(x: 0, y: height / 2 - 2, width: width, height: 4))
        return ctx.makeImage()!
    }

    /// High-contrast green/black diagonal checkerboard with a bright circle.
    fileprivate static func makeCheckerScene(width: Int, height: Int) -> CGImage {
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let cell = 4
        for row in 0..<(height / cell) {
            for col in 0..<(width / cell) {
                if (row + col) % 2 == 0 {
                    ctx.setFillColor(red: 0.12, green: 0.85, blue: 0.35, alpha: 1)
                } else {
                    ctx.setFillColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)
                }
                ctx.fill(CGRect(x: col * cell, y: row * cell, width: cell, height: cell))
            }
        }
        ctx.setFillColor(red: 0.95, green: 0.15, blue: 0.85, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: width / 2 - 10, y: height / 2 - 10, width: 20, height: 20))
        return ctx.makeImage()!
    }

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

// MARK: - Env-Gated Real-Model Spike Verification

@Suite(
    .tags(.media),
    .mediaTest,
    .timeLimit(.minutes(2)),
    .enabled(if: {
        guard let dir = ProcessInfo.processInfo.environment["LUTTY_OPENCLIP_SPIKE_DIR"] else {
            return false
        }
        return !dir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }())
)
struct SemanticSearchTestsOpenCLIPSpike {
    private static func l2Norm(_ vector: [Float]) -> Float {
        let sumSq = vector.reduce(0.0) { $0 + Double($1) * Double($1) }
        return Float(sqrt(sumSq))
    }

    @Test func openCLIPSpikeEmbedsImageAndTextWithValidGeometryAndSemanticSeparation() async throws {
        guard let rawPath = ProcessInfo.processInfo.environment["LUTTY_OPENCLIP_SPIKE_DIR"],
              !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        let spikeDir = URL(fileURLWithPath: rawPath, isDirectory: true)
        #expect(SemanticModel.isAvailable(in: spikeDir))

        try await TempDirectory.withTemporaryDirectory(prefix: "lutty-openclip-spike") { dir in
            let stripeURL = dir.appendingPathComponent("stripes.png")
            let stripeCG = SemanticSearchTests.makeStripeScene(width: 64, height: 36)
            try SemanticSearchTests.writePNG(stripeCG, to: stripeURL)

            guard let source = CGImageSourceCreateWithURL(stripeURL as CFURL, nil),
                  let decodedStripe = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                Issue.record("Failed to decode generated stripe PNG.")
                return
            }

            let model = SemanticModel(modelDirectory: spikeDir, idleUnloadSeconds: 120)
            let stripeVec1 = try await model.embed(image: decodedStripe)
            let stripeVec2 = try await model.embed(image: decodedStripe)
            let sunsetVec = try await model.embed(text: "a sunset")
            let sunsetQueryVec = try await model.embedQuery("sunset")

            for vec in [stripeVec1, stripeVec2, sunsetVec, sunsetQueryVec] {
                #expect(vec.count == SemanticModel.embeddingDimension)
                #expect(abs(Self.l2Norm(vec) - 1.0) < 1e-3)
            }

            // Identical image must produce near-unity cosine similarity.
            let identicalCosine = SemanticRanking.cosineSimilarity(stripeVec1, stripeVec2)
            #expect(identicalCosine > 0.999)

            // Matching synthetic prompt vs unrelated prompt.
            let matchingPromptVec = try await model.embed(text: "orange and blue vertical stripes")
            let mismatchedPromptVec = try await model.embed(text: "a fluffy white cat sleeping on green grass")
            let matchCosine = SemanticRanking.cosineSimilarity(stripeVec1, matchingPromptVec)
            let mismatchCosine = SemanticRanking.cosineSimilarity(stripeVec1, mismatchedPromptVec)
            #expect(matchCosine > mismatchCosine)

            await model.unload()
            #expect(await model.isLoaded == false)
        }
    }
}
