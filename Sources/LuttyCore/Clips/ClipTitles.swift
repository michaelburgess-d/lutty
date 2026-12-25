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
        /// True when a new speaker starts here, or there was a clear pause, whatever the punctuation says.
        var startsSentence = false

        var middle: Double { (start + end) / 2 }
    }

    /// Reads a title for each clip without one of its own. Uses a saved transcript, then the film's subtitles, and
    /// never starts a transcription.
    public static func suggest(for sequence: ClipSequence, grade: Grade) async throws -> ClipTitleSuggestions {
        let film = URL(fileURLWithPath: sequence.path)
        guard let speech = try await loadSpeech(in: film, captionTrack: sequence.captionTrack) else {
            return ClipTitleSuggestions()
        }
        let segments = try await ClipChapters.editedSegments(of: film, grade: grade).segments
        // Only words left in the edited film make its sentences.
        let sentences = splitSentences(markingPauses(speech.words).filter { word in
            let middle = TimelineEdits.roundedTime(word.middle)
            return segments.contains {
                $0.kind == .clip && $0.sourceStartTime <= middle && middle < $0.sourceEndTime
            }
        })
        var suggestions = ClipTitleSuggestions(source: speech.source)
        for clip in sequence.clips where clip.hasAutomaticTitle {
            try Task.checkCancellation()
            let found = firstTitle(in: sentences, english: speech.isEnglish) { word in
                word.middle >= clip.start && word.middle < clip.end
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
            (#"(?m)^\s*(?:[-–—]+(?![\d–—-])|>>+)\s*"#, " \(speakerMark) "),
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

    /// Marks a word that follows a clear pause. Done before cut words are dropped, so that a cut isn't read as a pause.
    static func markingPauses(_ words: [Word]) -> [Word] {
        var marked = words
        for index in words.indices.dropFirst() where words[index].start - words[index - 1].end >= 0.7 {
            marked[index].startsSentence = true
        }
        return marked
    }

    /// Splits words where a sentence ends, the speaker changes, or there was a clear pause.
    static func splitSentences(_ words: [Word]) -> [[Word]] {
        var result: [[Word]] = []
        var current: [Word] = []
        for (index, word) in words.enumerated() {
            if word.startsSentence, !current.isEmpty {
                result.append(current)
                current = []
            }
            current.append(word)
            if endsSentence(word.text, after: current.dropLast().last?.text,
                            before: index + 1 < words.count ? words[index + 1].text : nil) {
                result.append(current)
                current = []
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private static let abbreviations: Set<String> = ["mr.", "mrs.", "ms.", "dr.", "prof.", "st.", "jr.", "sr.", "vs.", "etc.", "approx."]
    /// Short for something only before a number: "No. 1", but "No. Try again."
    private static let numberAbbreviations: Set<String> = ["no.", "nos.", "fig.", "vol.", "ch."]

    /// "J." in a name, or a few letters with full stops, such as "U.S.", "e.g." and "Ph.D.". "I." is a word.
    private static func isInitials(_ word: String) -> Bool {
        let parts = word.split(separator: ".", omittingEmptySubsequences: false)
        guard word != "I.", parts.count > 1, parts.last?.isEmpty == true else { return false }
        let longest = parts.count > 2 ? 2 : 1
        return parts.dropLast().allSatisfy { !$0.isEmpty && $0.count <= longest && $0.allSatisfy(\.isLetter) }
    }

    private static func isNumberAbbreviation(_ word: String, before next: String?) -> Bool {
        numberAbbreviations.contains(word.lowercased()) && next?.first?.isNumber == true
    }

    /// Words named by a letter, so "Plan B." ends a sentence and "Mary B. Jones" doesn't.
    private static let letteredWords: Set<String> = [
        "plan", "option", "part", "section", "type", "group", "grade", "vitamin", "camera", "version", "answer", "side", "point",
    ]

    private static func endsSentence(_ word: String, after previous: String?, before next: String?) -> Bool {
        let bare = word.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’»)]"))
        guard let last = bare.last, "?!.。！？".contains(last) else { return false }
        if bare.count == 2, last == ".", let previous, letteredWords.contains(previous.lowercased()) { return true }
        // Three dots are a pause, not an end.
        return !bare.hasSuffix("...") && !abbreviations.contains(bare.lowercased())
            && !isInitials(bare) && !isNumberAbbreviation(bare, before: next)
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
        var text = joined(withoutOpeningFillers(words, english: english))
        // A minus sign or a full stop can belong to the first word: "-14 LUFS", ".srt".
        let opening = text.prefix { edgeMarks.contains($0) }
        let isMinus = opening == "-" && text.dropFirst().first?.isNumber == true
        if opening != ".", !isMinus { text.removeFirst(opening.count) }
        // "U.S." keeps its last full stop.
        let last = text.split(separator: " ").last ?? ""
        if !(last.dropLast().contains(".") && isInitials(String(last))) { text = withoutClosingMarks(text) }
        guard text.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
        let short = shortened(text)
        // "iPhone" and "macOS" keep their small letter.
        guard !short.prefix(while: { !$0.isWhitespace }).dropFirst().contains(where: \.isUppercase) else { return short }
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
            let next = rest.dropFirst().first
            guard english, !isNumberAbbreviation(first, before: next) else { break }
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

    private static func isUnspaced(_ character: Character?) -> Bool {
        character?.unicodeScalars.first.map(OverlayGlyphs.isUnspaced) ?? false
    }

    /// Dropped from both ends of a title.
    private static let edgeMarks: Set<Character> = Set(" ,;:-–—.…、，。：；")

    private static func withoutClosingMarks(_ text: String) -> String {
        let marks = text.reversed().prefix { edgeMarks.contains($0) }.count
        return String(text.dropLast(marks))
    }

    /// Joins words with spaces, except between two characters of a script that doesn't use them.
    private static func joined(_ words: [String]) -> String {
        words.reduce(into: "") { text, word in
            if !text.isEmpty, !(isUnspaced(text.last) && isUnspaced(word.first)) { text += " " }
            text += word
        }
    }

    /// Cuts at a word, and marks the cut. Text without spaces, or with only an early one, is cut at the limit.
    static func shortened(_ text: String) -> String {
        guard text.count > maximumLength else { return text }
        let head = text.prefix(maximumLength)
        let next = text[head.endIndex]
        var cut = head
        if !next.isWhitespace, !(isUnspaced(head.last) && isUnspaced(next)),
           let space = head.lastIndex(where: \.isWhitespace), head[..<space].count * 2 >= maximumLength {
            cut = head[..<space]
        }
        return withoutClosingMarks(String(cut)) + "…"
    }
}
