import Foundation
import os
import LuttyCore
import LuttyFoundation
import LuttyMLRuntime

/// Pure-Swift CLIP byte-level BPE tokenizer compatible with OpenCLIP's `SimpleTokenizer`
/// (Plan 50 Stage 2 evaluation spike).
///
/// Reads a CLIP `vocab.json` (`[String: Int]`) and `merges.txt` (`#version` header followed by
/// rank-ordered `"a b"` merge pairs) and encodes UTF-8 text into fixed-length `Int32` token-ID
/// sequences framed by `<|startoftext|>` (`49406`) and `<|endoftext|>` (`49407`), zero-padded
/// to `contextLength` (`77`).
///
/// ### Simplifications vs OpenCLIP's Python `SimpleTokenizer`
/// - **Text cleaning:** This tokenizer collapses runs of Unicode whitespace to a single ASCII space,
///   trims leading/trailing whitespace, and lowercases the string. OpenCLIP additionally runs
///   `ftfy.fix_text` (mojibake repair) and double `html.unescape` before collapsing whitespace.
///   For normal user-typed search queries these paths match; inputs containing raw HTML entities
///   (e.g. `&amp;`) or broken UTF-8 mojibake will tokenize literally here.
/// - **Unknown symbols:** Any BPE symbol missing from `vocab` is omitted from the output, matching
///   OpenCLIP's `SimpleTokenizer` behaviour (CLIP has no dedicated UNK token).
public final class CLIPTokenizer: Sendable {
    /// CLIP `<|startoftext|>` token ID (`49406`).
    public static let startOfTextID: Int32 = 49406

    /// CLIP `<|endoftext|>` token ID (`49407`).
    public static let endOfTextID: Int32 = 49407

    /// CLIP zero-padding token ID (`0`).
    public static let padID: Int32 = 0

    /// Fixed CLIP text context window length (`77` tokens including SOT and EOT).
    public static let contextLength: Int = 77

    /// Literal `<|startoftext|>` special token string.
    public static let startOfTextToken = "<|startoftext|>"

    /// Literal `<|endoftext|>` special token string.
    public static let endOfTextToken = "<|endoftext|>"

    private static let maxCacheEntries = 65_536

    private struct MergePair: Hashable, Sendable {
        let first: String
        let second: String
    }

    private let vocab: [String: Int32]
    private let bpeRanks: [MergePair: Int]
    private let bpeCache: OSAllocatedUnfairLock<[String: [String]]>

    /// Standard CLIP / GPT-2 byte-to-Unicode lookup table indexed by `UInt8` (`0...255`).
    ///
    /// Printable bytes `33...126`, `161...172`, and `174...255` map directly to their own
    /// Unicode scalar values. The remaining 68 bytes (`0...32`, `127...160`, `173`) map in
    /// ascending order to `U+0100...U+0143` (`256 + offset`).
    private static let byteEncoderTable: [String] = {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(256)
        for b in UInt8(33)...UInt8(126) { bytes.append(b) }
        for b in UInt8(161)...UInt8(172) { bytes.append(b) }
        for b in UInt8(174)...UInt8(255) { bytes.append(b) }

        let directBytes = Set(bytes)
        var scalars = bytes.map { UInt32($0) }

        var offset: UInt32 = 0
        for raw in 0...255 {
            let byte = UInt8(raw)
            if !directBytes.contains(byte) {
                bytes.append(byte)
                scalars.append(256 + offset)
                offset += 1
            }
        }

        var table = [String](repeating: "", count: 256)
        for index in 0..<256 {
            let scalar = Unicode.Scalar(scalars[index])!
            table[Int(bytes[index])] = String(scalar)
        }
        return table
    }()

    private static let whitespaceRegex: NSRegularExpression = {
        try! NSRegularExpression(pattern: "\\s+", options: [])
    }()

    /// Case-insensitive CLIP token-splitting regex matching OpenCLIP's `SimpleTokenizer`.
    private static let tokenSplitRegex: NSRegularExpression = {
        try! NSRegularExpression(
            pattern: "<\\|startoftext\\|>|<\\|endoftext\\|>|'s|'t|'re|'ve|'m|'ll|'d|\\p{L}+|\\p{N}|[^\\s\\p{L}\\p{N}]+",
            options: [.caseInsensitive]
        )
    }()

    /// Maps a single raw UTF-8 byte to its CLIP/GPT-2 byte-encoder Unicode symbol.
    public static func byteEncodedSymbol(for byte: UInt8) -> String {
        byteEncoderTable[Int(byte)]
    }

    /// Maps every UTF-8 byte of `text` through the CLIP/GPT-2 byte encoder.
    public static func byteEncode(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            result.append(byteEncoderTable[Int(byte)])
        }
        return result
    }

    /// Creates a tokenizer from in-memory vocabulary and rank-ordered merge pairs.
    public init(vocab: [String: Int], merges: [(String, String)]) {
        var convertedVocab: [String: Int32] = [:]
        convertedVocab.reserveCapacity(vocab.count)
        for (token, id) in vocab {
            if let id32 = Int32(exactly: id) {
                convertedVocab[token] = id32
            }
        }
        self.vocab = convertedVocab

        var ranks: [MergePair: Int] = [:]
        ranks.reserveCapacity(merges.count)
        for (index, pair) in merges.enumerated() {
            let key = MergePair(first: pair.0, second: pair.1)
            if ranks[key] == nil {
                ranks[key] = index
            }
        }
        self.bpeRanks = ranks

        self.bpeCache = OSAllocatedUnfairLock(initialState: [
            Self.startOfTextToken: [Self.startOfTextToken],
            Self.endOfTextToken: [Self.endOfTextToken],
        ])
    }

    /// Loads a tokenizer from CLIP `vocab.json` and `merges.txt` files on disk.
    ///
    /// - Parameters:
    ///   - vocabURL: Path to `vocab.json` containing a JSON object mapping token strings to integer IDs.
    ///   - mergesURL: Path to `merges.txt` starting with a `#version` header line (skipped),
    ///     followed by rank-ordered `"a b"` merge pair lines.
    public convenience init(vocabURL: URL, mergesURL: URL) throws {
        let vocabData = try Data(contentsOf: vocabURL)
        let rawVocab = try JSONDecoder().decode([String: Int].self, from: vocabData)

        let mergesText = try String(contentsOf: mergesURL, encoding: .utf8)
        var lines = mergesText.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let skippedHeader: Bool
        if let first = lines.first, first.hasPrefix("#") {
            lines.removeFirst()
            skippedHeader = true
        } else {
            skippedHeader = false
        }

        var merges: [(String, String)] = []
        merges.reserveCapacity(lines.count)
        for (offset, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty { continue }
            let parts = line.split(separator: " ", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
                let lineNumber = offset + (skippedHeader ? 2 : 1)
                throw LuttyError.message(
                    "Malformed BPE merge at line \(lineNumber) in \(mergesURL.lastPathComponent)."
                )
            }
            merges.append((String(parts[0]), String(parts[1])))
        }

        self.init(vocab: rawVocab, merges: merges)
    }

    /// Encodes `text` into a fixed-length `contextLength` (`77`) array of `Int32` token IDs:
    /// `[49406] + bodyTokens + [49407]`, truncated so `endOfTextID` (`49407`) always remains the
    /// final non-pad token, then zero-padded to `77`.
    ///
    /// Merged BPE symbols absent from `vocab` are skipped (matching OpenCLIP's behaviour).
    public func encode(_ text: String) -> [Int32] {
        let cleaned = Self.clean(text)
        let maxBodyLength = Self.contextLength - 2

        var body: [Int32] = []
        body.reserveCapacity(min(maxBodyLength, 32))

        if !cleaned.isEmpty {
            let nsCleaned = cleaned as NSString
            let fullRange = NSRange(location: 0, length: nsCleaned.length)
            let matches = Self.tokenSplitRegex.matches(in: cleaned, options: [], range: fullRange)

            outer: for match in matches {
                guard let swiftRange = Range(match.range, in: cleaned) else { continue }
                let piece = cleaned[swiftRange]
                let bpeTokens = bpe(piece)
                for symbol in bpeTokens {
                    if let id = vocab[symbol] {
                        body.append(id)
                        if body.count >= maxBodyLength {
                            break outer
                        }
                    }
                }
            }
        }

        var result = [Int32](repeating: Self.padID, count: Self.contextLength)
        result[0] = Self.startOfTextID
        for (index, tokenID) in body.enumerated() {
            result[index + 1] = tokenID
        }
        result[body.count + 1] = Self.endOfTextID
        return result
    }

    // MARK: - Internal Helpers

    private static func clean(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        let collapsed = whitespaceRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: range,
            withTemplate: " "
        )
        return collapsed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private func bpe(_ piece: Substring) -> [String] {
        var encodedKey = ""
        encodedKey.reserveCapacity(piece.utf8.count)
        var word: [String] = []
        word.reserveCapacity(piece.utf8.count)

        for byte in piece.utf8 {
            let symbol = Self.byteEncoderTable[Int(byte)]
            encodedKey.append(symbol)
            word.append(symbol)
        }

        guard !word.isEmpty else { return [] }

        let cacheKey = encodedKey
        if let cached = bpeCache.withLock({ $0[cacheKey] }) {
            return cached
        }

        word[word.count - 1].append("</w>")

        while word.count >= 2 {
            var bestRank = Int.max
            var bestFirst = ""
            var bestSecond = ""

            for index in 0..<(word.count - 1) {
                let pair = MergePair(first: word[index], second: word[index + 1])
                if let rank = bpeRanks[pair], rank < bestRank {
                    bestRank = rank
                    bestFirst = pair.first
                    bestSecond = pair.second
                }
            }

            if bestRank == Int.max {
                break
            }

            var nextWord: [String] = []
            nextWord.reserveCapacity(word.count)
            var index = 0
            while index < word.count {
                if index + 1 < word.count,
                   word[index] == bestFirst,
                   word[index + 1] == bestSecond {
                    nextWord.append(bestFirst + bestSecond)
                    index += 2
                } else {
                    nextWord.append(word[index])
                    index += 1
                }
            }
            word = nextWord
        }

        let finalWord = word
        bpeCache.withLock { cache in
            if cache.count >= Self.maxCacheEntries {
                cache.removeAll(keepingCapacity: true)
                cache[Self.startOfTextToken] = [Self.startOfTextToken]
                cache[Self.endOfTextToken] = [Self.endOfTextToken]
            }
            cache[cacheKey] = finalWord
        }

        return finalWord
    }
}
