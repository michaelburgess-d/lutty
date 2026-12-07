import CoreGraphics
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

    // MARK: - Tiny 64×36 Synthetic Fixture Generators

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    /// Warm orange/blue vertical bands with a white horizon bar.
    private static func makeStripeScene(width: Int, height: Int) -> CGImage {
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
    private static func makeCheckerScene(width: Int, height: Int) -> CGImage {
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

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Failed to create PNG destination at \(url.path).")
        }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Failed to finalize PNG at \(url.path).")
        }
    }
}
