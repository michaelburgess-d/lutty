import CoreMedia
import Foundation
import LuttyFoundation
import NaturalLanguage

/// Titles found in what is said in a film's clips.
public struct ClipTitleSuggestions: Equatable, Sendable {
    public enum Source: String, Sendable {
        case transcript, subtitles
    }

    /// Where the words came from. Nil when the film has no saved transcript and no subtitles.
    public var source: Source?
    /// New titles for clips whose title wasn't typed.
    public var titles: [UUID: String] = [:]
    /// Clips that could take a title, but in which nothing is said.
    public var silentClips: [UUID] = []

    public init(source: Source? = nil) {
        self.source = source
    }
}

public enum ClipTitles {
    public static let noWordsReason = "This video has no saved transcript and no subtitles, so there are no words to take titles from."
    static let maximumLength = 50

    struct Word: Equatable {
        var text: String
        /// Seconds in the original film.
        var start: Double
        var end: Double
        /// True when a new speaker starts here, whatever the punctuation says.
        var startsSentence = false
    }

    /// Reads a title for each clip without one of its own. Uses a saved transcript, then the film's subtitles, and
    /// never starts a transcription.
    public static func suggest(for sequence: ClipSequence, grade: Grade) async throws -> ClipTitleSuggestions {
        let film = URL(fileURLWithPath: sequence.path)
        guard let speech = try await loadSpeech(in: film, captionTrack: sequence.captionTrack) else {
            return ClipTitleSuggestions()
        }
        let (segments, sourceDuration) = try await ClipChapters.editedSegments(of: film, grade: grade)
        let timeMap = TimelineTimeMap(
            segments: segments,
            sourceDuration: sourceDuration,
            conformedFrameRate: grade.timeline.conformedFrameRate
        )
        let sentences = splitSentences(speech.words)
        var suggestions = ClipTitleSuggestions(source: speech.source)
        for clip in sequence.clips where clip.hasAutomaticTitle {
            try Task.checkCancellation()
            let found = firstTitle(in: sentences, english: speech.isEnglish) { word in
                let middle = (word.start + word.end) / 2
                guard middle >= clip.start, middle < clip.end else { return false }
                let start = TimelineEdits.roundedTime(middle)
                return !timeMap.visibleEditedRanges(
                    forSourceRange: CMTimeRange(start: start, duration: TimelineEdits.roundedTime(0.01)),
                    includeFreezes: false
                ).isEmpty
            }
            if let found {
                suggestions.titles[clip.id] = found
            } else {
                suggestions.silentClips.append(clip.id)
            }
        }
        return suggestions
    }

    // MARK: - Words

    private struct Speech {
        var source: ClipTitleSuggestions.Source
        var words: [Word]
        var isEnglish: Bool
    }

    private static func loadSpeech(in film: URL, captionTrack: Int?) async throws -> Speech? {
        let transcript = TranscriptAnalyzer.cachedDocument(for: film).map { document in
            Speech(
                source: .transcript,
                words: document.tokens.flatMap {
                    splitWords(in: $0.text, from: $0.sourceRange.start.seconds, to: $0.sourceRange.end.seconds)
                },
                isEnglish: TranscriptFillerDetector.isSupported(language: document.language)
            )
        }
        if let transcript, !transcript.words.isEmpty { return transcript }

        let subtitles = await ClipCaptions.inspect(film: film)
        try Task.checkCancellation()
        guard subtitles.isAvailable else { return transcript }
        let cues = try await ClipCaptions.loadCues(for: film, track: captionTrack).cues.sorted { $0.start < $1.start }
        return Speech(
            source: .subtitles,
            words: cues.flatMap { splitWords(in: spokenText($0.text), from: $0.start, to: $0.end) },
            isEnglish: isEnglish(cues.prefix(200).map { spokenText($0.text) }.joined(separator: " "))
        )
    }

    /// Splits text at its spaces, and shares its time out by length.
    static func splitWords(in text: String, from start: Double, to end: Double) -> [Word] {
        // Chinese and Japanese put no space after a sentence.
        let spaced = text.replacingOccurrences(of: "([。！？])", with: "$1 ", options: .regularExpression)
        let pieces = spaced.split(whereSeparator: \.isWhitespace).map(String.init)
        let secondsPerCharacter = max(0, end - start) / Double(max(1, pieces.reduce(0) { $0 + $1.count }))
        var result: [Word] = []
        var position = start
        var newSpeaker = false
        for piece in pieces {
            let next = position + secondsPerCharacter * Double(piece.count)
            if piece == speakerMark {
                newSpeaker = true
            } else {
                result.append(Word(text: piece, start: position, end: next, startsSentence: newSpeaker))
                newSpeaker = false
            }
            position = next
        }
        return result
    }

    private static let speakerMark = ">>"

    /// A cue's words without its formatting, sound descriptions and music notes.
    static func spokenText(_ cue: String) -> String {
        var text = cue
        for (pattern, replacement) in [
            (#"<[^>]*>|\{[^}]*\}|\[[^\]]*\]|\([^)]*\)|[♪♫]"#, " "),
            (#"(?m)^\s*(?:[-–—]+|>>+)\s*"#, " \(speakerMark) "),
            ("&nbsp;", " "),
            ("&lt;", "<"),
            ("&gt;", ">"),
            ("&amp;", "&"),
        ] {
            text = text.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        return text
    }

    /// True unless the words are clearly in another language. Subtitles rarely say which they are in.
    private static func isEnglish(_ text: String) -> Bool {
        let recogniser = NLLanguageRecognizer()
        recogniser.processString(text)
        guard let (language, confidence) = recogniser.languageHypotheses(withMaximum: 1).first else { return true }
        return language == .english || confidence < 0.6
    }

    // MARK: - Sentences

    /// Splits words where a sentence ends, the speaker changes, or there is a clear pause.
    static func splitSentences(_ words: [Word]) -> [[Word]] {
        var result: [[Word]] = []
        var current: [Word] = []
        for word in words {
            if let last = current.last, word.startsSentence || word.start - last.end >= 0.7 {
                result.append(current)
                current = []
            }
            current.append(word)
            if endsSentence(word.text) {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static let abbreviations: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "vs.", "e.g.", "i.e.", "etc."]

    private static func endsSentence(_ word: String) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’»)]"))
        guard let last = bare.last, "?!.。！？".contains(last) else { return false }
        // Three dots are a pause, not an end.
        return !bare.hasSuffix("...") && !abbreviations.contains(bare.lowercased())
    }

    /// The first sentence that is mostly heard in the clip, or failing that, whatever part of one is.
    static func firstTitle(in sentences: [[Word]], english: Bool, isHeard: (Word) -> Bool) -> String? {
        var fallback: String?
        for sentence in sentences {
            let heard = sentence.filter(isHeard)
            guard !heard.isEmpty, let title = cleanTitle(heard.map(\.text), english: english) else { continue }
            if heard.count * 2 >= sentence.count { return title }
            fallback = fallback ?? title
        }
        return fallback
    }

    static func cleanTitle(_ words: [String], english: Bool) -> String? {
        let text = joined(withoutOpeningFillers(words, english: english))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—.…。"))
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let short = shortened(text)
        // "iPhone" keeps its small letter.
        guard short.dropFirst().first?.isUppercase != true else { return short }
        return short.prefix(1).uppercased() + short.dropFirst()
    }

    /// Dropped at the start of a title, whatever follows.
    private static let openers: Set<String> = ["and", "but", "ok", "okay", "yeah", "anyway", "alright"]
    /// Dropped only before a pause: "Right, let's begin", but not "Right angles".
    private static let pausedOpeners: Set<String> = [
        "well", "right", "now", "like", "actually", "basically", "yes", "no", "you know", "i mean", "all right",
    ]
    /// "So" is dropped, except where it is part of the sentence: "So far we have two".
    private static let wordsAfterSo: Set<String> = ["far", "many", "much", "few", "long", "called"]

    static func withoutOpeningFillers(_ words: [String], english: Bool) -> [String] {
        var rest = words[...]
        while let first = rest.first {
            let word = TranscriptFillerDetector.normalizedWord(first)
            if word.isEmpty { rest = rest.dropFirst(); continue }
            guard english else { break }
            let next = rest.dropFirst().first
            let pair = word + " " + TranscriptFillerDetector.normalizedWord(next ?? "")
            if TranscriptFillerDetector.isFiller(first, language: "en") || openers.contains(word)
                || (word == "so" && !wordsAfterSo.contains(TranscriptFillerDetector.normalizedWord(next ?? "")))
                || (pausedOpeners.contains(word) && hasPause(first)) {
                rest = rest.dropFirst()
            } else if let next, pausedOpeners.contains(pair), hasPause(next) {
                rest = rest.dropFirst(2)
            } else {
                break
            }
        }
        return Array(rest)
    }

    private static func hasPause(_ word: String) -> Bool {
        word.last.map { ",;:.…!?–—".contains($0) } ?? false
    }

    /// Joins words with spaces, except between two characters of a script that doesn't use them.
    private static func joined(_ words: [String]) -> String {
        func isUnspaced(_ character: Character?) -> Bool {
            guard let value = character?.unicodeScalars.first?.value else { return false }
            return (0x0E00...0x0EFF).contains(value) || (0x2E80...0x9FFF).contains(value)
                || (0xF900...0xFAFF).contains(value) || (0xFF00...0xFF60).contains(value)
        }
        return words.reduce(into: "") { text, word in
            if !text.isEmpty, !(isUnspaced(text.last) && isUnspaced(word.first)) { text += " " }
            text += word
        }
    }

    /// Cuts at a word, and marks the cut.
    static func shortened(_ text: String) -> String {
        guard text.count > maximumLength else { return text }
        let head = text.prefix(maximumLength)
        let cut: Substring
        if text[head.endIndex].isWhitespace {
            cut = head
        } else if let space = head.lastIndex(where: \.isWhitespace) {
            cut = head[..<space]
        } else {
            cut = head
        }
        return cut.trimmingCharacters(in: CharacterSet(charactersIn: " ,;:-–—.…")) + "…"
    }
}
