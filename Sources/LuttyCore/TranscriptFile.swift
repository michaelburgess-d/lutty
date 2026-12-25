import CoreMedia
import Foundation

/// A file saved from a video's transcript: captions as WebVTT, or the words as Markdown. It only reads the edit, and
/// its words and times are those of the exported video.
public enum TranscriptFile: String, Sendable {
    case vtt, markdown

    public var fileExtension: String { self == .vtt ? "vtt" : "md" }

    /// The file's text for `source` with these cuts, or an error that says why there is nothing to save.
    package func text(for source: URL, document: TranscriptDocument, timeline: TimelineEdits) async throws -> String {
        try Self.requireCurrent(document, for: source)
        let frames = try await VideoFrameTimeline.load(from: source.mediaFile)
        // The segments the export renders.
        let segments = try await frames.snappedSegments(for: timeline)
        return try text(title: source.itemStem, document: document, segments: segments)
    }

    public func text(title: String, document: TranscriptDocument, segments: [TimelineSegment]) throws -> String {
        guard document.hasAudio else { throw LuttyError.message("This video has no sound.") }
        guard !document.tokens.isEmpty else { throw LuttyError.message("No speech was found in this video.") }
        guard let end = segments.last?.endTime else {
            throw LuttyError.message("The length of this video couldn’t be read.")
        }
        let words = Self.heardWords(document, segments: segments)
        guard !words.isEmpty else {
            throw LuttyError.message("None of the transcribed words can be heard in the edited video.")
        }
        switch self {
        case .vtt: return Self.webVTT(Self.cues(words, videoEnd: Int(end.seconds * 1_000 + 1e-6)))
        case .markdown: return Self.markdown(words, title: title)
        }
    }

    package static func requireCurrent(_ document: TranscriptDocument, for source: URL) throws {
        guard TranscriptAnalyzer.fingerprintDigest(for: source) == document.sourceFingerprintDigest else {
            throw LuttyError.message("This video changed on disk since it was transcribed. Transcribe it again first.")
        }
    }

    /// Writes the whole file or nothing. Without `replacing`, a file already there is an `EEXIST` error.
    package static func save(_ text: String, to destination: URL, replacing: Bool) throws {
        let data = Data(text.utf8)
        guard !replacing else { return try data.write(to: destination, options: .atomic) }
        let folder = try ExportStaging(beside: destination)
        defer { folder.finish() }
        let staged = folder.url.appending(path: destination.lastPathComponent)
        try folder.requireUnused(staged)
        try data.write(to: staged)
        try folder.recordWritten(staged)
        try folder.publish(staged, to: destination)
    }

    // MARK: Words

    /// A word as heard in the edited video, in milliseconds.
    struct Word: Equatable {
        let text: String
        let start: Int
        let end: Int
    }

    /// The words of which more than half can be heard, at their edited times. Shots set to Silent can't be heard.
    /// `TranscriptEditor.projectTokens` keeps a word while any of it is left, so that it can still be selected.
    static func heardWords(_ document: TranscriptDocument, segments: [TimelineSegment]) -> [Word] {
        let clips = segments.filter { $0.kind == .clip && $0.audioMode != .mute }
        var words: [Word] = []
        for token in document.tokens {
            let range = token.sourceRange.cmTimeRange
            var heard = 0.0
            var span: (start: CMTime, end: CMTime)?
            for clip in clips {
                let from = max(range.lowerBound, clip.sourceStartTime)
                let to = min(range.upperBound, clip.sourceEndTime)
                guard from < to else { continue }
                heard += (to - from).seconds
                span = (start: span?.start ?? clip.editedTime(forSourceTime: from),
                        end: clip.editedTime(forSourceTime: to))
            }
            guard let edited = span, heard * 2 > token.sourceRange.durationSeconds else { continue }
            // The recogniser can return a group of words with one time, which they share by length.
            let start = milliseconds(edited.start), length = milliseconds(edited.end) - start
            let parts = token.text.split(whereSeparator: \.isWhitespace)
            let total = parts.reduce(0) { $0 + $1.count }
            var done = 0
            for part in parts {
                // Recognised words can overlap, but captions need each to start no earlier than the last.
                let from = max(start + length * done / total, words.last?.start ?? 0)
                done += part.count
                words.append(Word(text: String(part), start: from, end: max(from, start + length * done / total)))
            }
        }
        return words
    }

    private static func milliseconds(_ time: CMTime) -> Int { Int((time.seconds * 1_000).rounded()) }

    private static func ends(_ text: String, with marks: String) -> Bool {
        guard let last = text.last(where: { !"\"'”’)]".contains($0) }) else { return false }
        return marks.contains(last)
    }

    // MARK: WebVTT

    struct Cue: Equatable {
        let start: Int
        let end: Int
        let lines: [String]
    }

    /// Each caption holds the most words that fit in two lines and 7 seconds, but stops at the first sentence end or
    /// pause. When neither comes in time, it stops at the longest gap or comma in its second half.
    ///
    /// A caption stays for at least a second, unless two full lines are said in less or the video is shorter.
    static func cues(_ words: [Word], videoEnd: Int) -> [Cue] {
        let lineLength = 42, shortest = 1_000, longest = 7_000, pause = 700

        /// One line, or the two most even ones, preferring to break after punctuation. Nil when the words don't fit.
        /// A longer word gets a line to itself.
        func lines(_ range: ClosedRange<Int>) -> [String]? {
            let texts = words[range].map(\.text)
            let whole = texts.joined(separator: " ")
            guard whole.count > lineLength, texts.count > 1 else { return [whole] }
            let pairs = (1..<texts.count).map { split in
                [texts[..<split].joined(separator: " "), texts[split...].joined(separator: " ")]
            }
            func unevenness(_ pair: [String]) -> Int {
                abs(pair[0].count - pair[1].count) - (ends(pair[0], with: ".?!…,;:") ? 15 : 0)
            }
            return pairs.filter { pair in pair.allSatisfy { $0.count <= lineLength } }
                .min { unevenness($0) < unevenness($1) }
        }
        func gap(after index: Int) -> Int { words[index + 1].start - words[index].end }
        func score(_ index: Int) -> Int { gap(after: index) + (ends(words[index].text, with: ",;:") ? 300 : 0) }

        var cues: [Cue] = []
        var first = 0
        while first < words.count {
            let start = words[first].start
            var fit = first
            while fit + 1 < words.count, words[fit + 1].end - start <= longest, lines(first...(fit + 1)) != nil {
                fit += 1
            }
            // Stopping must leave a second for this caption, and one for the rest before the video ends.
            let stops = (first...fit).filter { index in
                guard index + 1 < words.count else { return true }
                let end = max(words[index].end, start + shortest)
                return words[index + 1].start >= start + shortest && end + shortest <= videoEnd
            }
            let natural = stops.first {
                $0 + 1 == words.count || ends(words[$0].text, with: ".?!…") || gap(after: $0) >= pause
            }
            let last = natural
                ?? stops.suffix((fit - first) / 2 + 1).reversed().max(by: { score($0) < score($1) })
                ?? fit

            let spoken = words[first...last].map(\.end).max() ?? start
            let next = last + 1 < words.count ? words[last + 1].start : videoEnd
            let end = min(max(spoken, start + shortest), start + longest, next, videoEnd)
            // Words at the very end of the video show early to get their second.
            let shown = max(min(start, end - shortest), cues.last?.end ?? 0)
            if shown < end {
                cues.append(Cue(start: shown, end: end, lines: lines(first...last) ?? []))
            }
            first = last + 1
        }
        return cues
    }

    private static func webVTT(_ cues: [Cue]) -> String {
        let blocks = cues.map { cue in
            let text = cue.lines.joined(separator: "\n")
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
            return "\(timecode(cue.start)) --> \(timecode(cue.end))\n\(text)\n"
        }
        return "WEBVTT\n\n" + blocks.joined(separator: "\n")
    }

    private static func timecode(_ milliseconds: Int) -> String { FrameSearch.timecode(Double(milliseconds) / 1_000) }

    // MARK: Markdown

    /// A paragraph ends at what Remove Long Pauses calls a long pause.
    private static func markdown(_ words: [Word], title: String) -> String {
        let pause = Int(TranscriptReview.defaultMinimumPauseSeconds * 1_000)
        var paragraphs: [[Word]] = []
        for word in words {
            if let last = paragraphs.last?.last, word.start - last.end < pause {
                paragraphs[paragraphs.count - 1].append(word)
            } else {
                paragraphs.append([word])
            }
        }
        let name = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let blocks = paragraphs.map { paragraph in
            // The whole second the paragraph starts in, as HH:MM:SS.
            let time = timecode(paragraph[0].start).dropLast(4)
            let text = paragraph.map(\.text).joined(separator: " ")
            return "**\(time)** \(escaped(text))"
        }
        return (["# \(escaped(name))"] + blocks).joined(separator: "\n\n") + "\n"
    }

    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if "\\`*_{}[]<>#|~&$".contains(character) { result.append("\\") }
            result.append(character)
        }
    }
}
