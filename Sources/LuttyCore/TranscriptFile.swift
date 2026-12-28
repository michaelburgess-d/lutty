@preconcurrency import AVFoundation
import CoreMedia
import Foundation

/// A file saved from a video's transcript: captions as WebVTT, or the words as Markdown. It only reads the edit, and
/// its words and times are those heard in the exported video.
public enum TranscriptFile: String, Sendable {
    case vtt, markdown

    public var fileExtension: String { self == .vtt ? "vtt" : "md" }

    /// The file's text for `source` with these cuts and sound settings, or an error that says why there is nothing to
    /// save. `audio` has no default, so that no caller can caption a muted video.
    package func text(for source: URL, document: TranscriptDocument, timeline: TimelineEdits,
                      audio: AudioEdits, title: String? = nil) async throws -> String {
        try Self.requireCurrent(document, for: source)
        try Self.requireSound(audio)
        // The segments and transitions the export renders.
        let map = try await VideoFrameTimeline.load(from: source.mediaFile).frameMap(for: timeline)
        let asset = try await MediaFormats.prepareVideoAsset(source.mediaFile, preciseTiming: true)
        var audioRange: CMTimeRange?
        if let id = document.audioTrackID, let track = try await asset.loadTrack(withTrackID: id) {
            audioRange = try await track.load(.timeRange)
            // Muting either side silences a mono track.
            if audio.leftMuted || audio.rightMuted,
               try await track.load(.formatDescriptions).first?.audioStreamBasicDescription?.mChannelsPerFrame == 1 {
                throw Self.noSound
            }
        }
        return try text(title: title ?? source.itemStem, document: document, segments: map.segments,
                        transitions: map.transitions, audioRange: audioRange,
                        voiceReplacements: audio.voiceReplacements)
    }

    /// `transitions` are the ones resolved on `segments`. `audioRange` is the sound the source has, which limits how
    /// far sound can run past a cut. Without it, the sound is as long as the source.
    public func text(title: String, document: TranscriptDocument, segments: [TimelineSegment],
                     transitions: [ResolvedTransitionSpan] = [], audioRange: CMTimeRange? = nil,
                     voiceReplacements: [VoiceReplacement] = []) throws -> String {
        guard document.hasAudio else { throw LuttyError.message("This video has no sound.") }
        guard !document.tokens.isEmpty else { throw LuttyError.message("No speech was found in this video.") }
        guard !segments.isEmpty else { throw LuttyError.message("The length of this video couldn’t be read.") }
        let plan = try RetimedAudioPlan(
            segments: segments,
            trackRange: audioRange ?? CMTimeRange(start: .zero, end: document.sourceDuration.cmTime),
            sampleRate: 48_000, transitions: transitions)
        let words = try Self.heardWords(document, plan: plan)
        guard !words.isEmpty else {
            throw LuttyError.message("None of the transcribed words can be heard in the edited video.")
        }
        if !voiceReplacements.isEmpty {
            let overlaps = words.contains { word in
                let ws = Double(word.start) / 1_000.0
                let we = Double(word.end) / 1_000.0
                return voiceReplacements.contains { $0.start < we && ws < $0.end }
            }
            if overlaps {
                throw LuttyError.message(
                    "A replaced voice overlaps transcribed words, so captions and transcripts would still show the old words. Export the video first, then transcribe that exported file."
                )
            }
        }
        switch self {
        case .vtt: return Self.webVTT(Self.cues(words, videoEnd: Self.milliseconds(plan.totalFrames, plan)))
        case .markdown: return Self.markdown(words, title: title)
        }
    }

    /// Retain the same cut, speed and overlap rules as single-clip captions,
    /// then place the surviving words on the lesson clock.
    package static func lessonCaptions(_ document: TranscriptDocument, map: TimelineTimeMap,
                                       offset: CMTime, duration: CMTime) throws -> String {
        let plan = try RetimedAudioPlan(
            segments: map.segments, trackRange: CMTimeRange(start: .zero, end: document.sourceDuration.cmTime),
            sampleRate: 48_000, transitions: map.transitions)
        let shift = Int((offset.seconds * 1_000).rounded())
        let end = Int((duration.seconds * 1_000).rounded(.down))
        let words = try heardWords(document, plan: plan).compactMap { word -> Word? in
            let start = word.start + shift
            let stop = word.end + shift
            guard start >= 0, start < end, stop <= end else { return nil }
            return Word(text: word.text, spaced: word.spaced, start: start, end: stop)
        }
        guard !words.isEmpty else { throw LuttyError.message("No transcribed speech remains in this lesson.") }
        return webVTT(cues(words, videoEnd: end))
    }

    package static func requireCurrent(_ document: TranscriptDocument, for source: URL) throws {
        guard FileManager.default.fileExists(atPath: source.mediaFile.path) else {
            throw LuttyError.message("This video is missing. It may have been moved, renamed or deleted.")
        }
        guard TranscriptAnalyzer.fingerprintDigest(for: source) == document.sourceFingerprintDigest else {
            throw LuttyError.message("This video changed on disk since it was transcribed. Transcribe it again first.")
        }
    }

    package static func requireSound(_ audio: AudioEdits) throws {
        guard !audio.silencesTrack else { throw noSound }
    }

    private static var noSound: LuttyError {
        .message("This video’s sound is muted or removed, so none of its words can be heard.")
    }

    /// Writes the whole file or nothing. Without `replacing`, anything already there is an `EEXIST` error. With it, only
    /// a normal file is replaced.
    package static func save(_ text: String, to destination: URL, replacing: Bool) throws {
        let parent = destination.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw LuttyError.message("There is no folder called “\(parent.lastPathComponent)” to save in.")
        }
        var replaces = false
        if replacing {
            switch UnifyDestination.check(destination) {
            case .missing: break
            case .regularFile: replaces = true
            case .otherItem:
                throw LuttyError.message("“\(destination.lastPathComponent)” is a folder, a link or another special item, so it can’t be replaced.")
            case let .unreadable(reason): throw LuttyError.message(reason)
            }
        }
        let data = Data(text.utf8)
        let folder = try ExportStaging(beside: destination)
        defer { folder.finish() }
        let staged = folder.url.appending(path: destination.lastPathComponent)
        try folder.requireUnused(staged)
        try data.write(to: staged)
        try folder.recordWritten(staged)
        guard replaces else {
            try folder.publish(staged, to: destination)
            return
        }
        switch UnifyFileSystem.live.rename(staged, destination, 0) {
        case 0: return
        // Disks without file owners, such as most memory cards, are staged on another disk, which can't be renamed from.
        case EXDEV: try data.write(to: destination, options: .atomic)
        case let code: throw ExportPublication.error(code, at: destination)
        }
    }

    // MARK: Words

    /// A word as heard in the edited video, in milliseconds.
    struct Word: Equatable {
        let text: String
        /// Whether a space goes before it, when it isn't the first on its line.
        let spaced: Bool
        let start: Int
        let end: Int
    }

    /// Part of a run of sound that is heard.
    private struct Sound {
        let run: RetimedAudioPlan.Run
        let edited: Range<Int64>
        let source: Range<Int64>

        /// The first edited frame that plays `frame` of the source or a later one.
        func editedFrame(for frame: Int64, _ plan: RetimedAudioPlan) throws -> Int64 {
            guard let whole = run.sourceFrames else { return edited.lowerBound }
            var low = edited.lowerBound, high = edited.upperBound
            while low < high {
                let middle = low + (high - low) / 2
                if try run.sourceFrame(at: middle, sampleRate: plan.sampleRate, in: whole) < frame {
                    low = middle + 1
                } else {
                    high = middle
                }
            }
            return low
        }
    }

    /// The words of which more than half is heard in one go, in the order they are heard. A section used twice gives its
    /// words twice. `TranscriptEditor.projectTokens` keeps a word while any of its picture is left, so that it can still
    /// be selected.
    static func heardWords(_ document: TranscriptDocument, plan: RetimedAudioPlan) throws -> [Word] {
        // Sounds that meet in both the edit and the source are heard as one. A millisecond covers their rounding.
        let tolerance = Int64(plan.sampleRate / 1_000)
        var stretches: [[Sound]] = []
        for (run, frames) in plan.heard {
            guard let whole = run.sourceFrames, !frames.isEmpty else { continue }
            let from = try run.sourceFrame(at: frames.lowerBound, sampleRate: plan.sampleRate, in: whole)
            let to = try run.sourceFrame(at: frames.upperBound, sampleRate: plan.sampleRate, in: whole)
            let sound = Sound(run: run, edited: frames, source: from..<max(from, to))
            if let last = stretches.last?.last, abs(sound.edited.lowerBound - last.edited.upperBound) <= tolerance,
               abs(sound.source.lowerBound - last.source.upperBound) <= tolerance {
                stretches[stretches.count - 1].append(sound)
            } else {
                stretches.append([sound])
            }
        }

        let spoken = document.tokens.flatMap { parts(of: $0, plan) }
        var words: [Word] = []
        for stretch in stretches {
            let source = stretch[0].source.lowerBound..<max(stretch[0].source.lowerBound, stretch[stretch.count - 1].source.upperBound)
            for part in spoken where source.overlaps(part.source) {
                let sounds = stretch.filter { $0.source.overlaps(part.source) }
                let heard = sounds.reduce(0) { $0 + $1.source.clamped(to: part.source).count }
                guard let first = sounds.first, let last = sounds.last, heard * 2 > part.source.count else { continue }
                let start = try first.editedFrame(for: part.source.lowerBound, plan)
                let end = try last.editedFrame(for: part.source.upperBound, plan)
                // Recognised words can overlap, but captions need each to start no earlier than the last.
                let from = max(milliseconds(start, plan), words.last?.start ?? 0)
                let touches = [words.last?.text.last, part.text.first].contains { $0.map(isUnspaced) ?? false }
                words.append(Word(text: part.text, spaced: part.spaced ?? !touches, start: from,
                                  end: max(from, milliseconds(end, plan))))
            }
        }
        return words
    }

    /// Every time is cut to the millisecond it is in, so that times keep their order and none is after the video's end.
    private static func milliseconds(_ frame: Int64, _ plan: RetimedAudioPlan) -> Int {
        Int(frame * 1_000 / Int64(plan.sampleRate))
    }

    /// The words in a token, which share its time by length. The recogniser can return several with one time.
    /// `spaced` is nil for the first, which depends on the word before it.
    private static func parts(of token: TranscriptToken,
                              _ plan: RetimedAudioPlan) -> [(text: String, spaced: Bool?, source: Range<Int64>)] {
        func frame(_ time: RationalTimestamp) -> Int64 {
            CMTimeConvertScale(time.cmTime, timescale: plan.sampleRate, method: .default).value
        }
        var pieces: [(text: String, spaced: Bool?)] = []
        for word in token.text.split(whereSeparator: \.isWhitespace) {
            for (index, piece) in piecesThatFit(String(word)).enumerated() {
                pieces.append((piece, pieces.isEmpty ? nil : index == 0))
            }
        }
        let start = frame(token.sourceRange.start)
        let length = max(1, frame(token.sourceRange.end) - start)
        let total = Int64(max(1, pieces.reduce(0) { $0 + $1.text.count }))
        var done: Int64 = 0
        return pieces.map { piece in
            let from = start + length * done / total
            done += Int64(piece.text.count)
            return (piece.text, piece.spaced, from..<max(from + 1, start + length * done / total))
        }
    }

    // MARK: Languages

    private static let sentenceEnds = ".?!…。．？！｡؟۔।။។"
    private static let commas = ",;:、，；：､،؛"

    private static func ends(_ text: String, with marks: String) -> Bool {
        guard let last = text.last(where: { !"\"'”’)]»」』）】》〉".contains($0) }) else { return false }
        return marks.contains(last)
    }

    /// Whether a character belongs to a language written without spaces between words: Thai, Lao, Burmese, Khmer,
    /// Japanese or Chinese, with their punctuation. Korean uses spaces.
    private static func isUnspaced(_ character: Character) -> Bool {
        switch character.unicodeScalars.first?.value ?? 0 {
        case 0x0E00...0x0EFF, 0x1000...0x109F, 0x1780...0x17FF, 0x3000...0x30FF, 0x31F0...0x31FF, 0x3400...0x9FFF,
             0xF900...0xFAFF, 0xFF01...0xFF9F, 0x20000...0x3FFFF: true
        default: false
        }
    }

    /// Chinese, Japanese and Korean characters are twice as wide as Latin ones.
    private static func width(_ character: Character) -> Int {
        (character.unicodeScalars.first?.value ?? 0) >= 0x2E80 ? 2 : 1
    }

    private static let lineLength = 42

    /// Splits text without spaces into its words, and anything longer than a line into lines.
    private static func piecesThatFit(_ text: String) -> [String] {
        var cuts = [text.startIndex]
        if text.contains(where: isUnspaced) {
            text.enumerateSubstrings(in: text.startIndex..<text.endIndex,
                                     options: [.byWords, .substringNotRequired]) { _, range, _, _ in
                // Punctuation stays with the word before it, and an opening bracket with the word after.
                var cut = range.lowerBound
                while cut > text.startIndex, "「『（【《〈“‘([".contains(text[text.index(before: cut)]) {
                    cut = text.index(before: cut)
                }
                if let last = cuts.last, cut > last { cuts.append(cut) }
            }
        }
        var pieces: [String] = []
        for (from, to) in zip(cuts, cuts.dropFirst() + [text.endIndex]) {
            var piece = "", used = 0
            for character in text[from..<to] {
                if used + width(character) > lineLength {
                    pieces.append(piece)
                    (piece, used) = ("", 0)
                }
                piece.append(character)
                used += width(character)
            }
            if !piece.isEmpty { pieces.append(piece) }
        }
        return pieces
    }

    private static func joined(_ words: ArraySlice<Word>) -> String {
        words.dropFirst().reduce(words.first?.text ?? "") { $0 + ($1.spaced ? " " : "") + $1.text }
    }

    // MARK: WebVTT

    struct Cue: Equatable {
        var start: Int
        var end: Int
        let lines: [String]
    }

    /// Each caption holds the most words that fit in two lines and 7 seconds, but stops at the first sentence end or
    /// pause. When neither comes in time, it stops at the longest gap or comma in its second half.
    ///
    /// A caption stays for at least a second, unless the video is too short for that. The next one waits for it. Only at
    /// the end of the video, where there is no time to wait, does one show before its words.
    static func cues(_ words: [Word], videoEnd: Int) -> [Cue] {
        let shortest = 1_000, longest = 7_000, pause = 700
        let widths = words.map { $0.text.reduce(0) { $0 + width($1) } }

        /// Where the second line starts: at the end when one line is enough. The two lines are as even as possible,
        /// preferring to break after punctuation. Nil when the words don't fit.
        func secondLine(_ range: Range<Int>) -> Int? {
            func added(_ index: Int) -> Int { widths[index] + (words[index].spaced ? 1 : 0) }
            let whole = widths[range.lowerBound] + range.dropFirst().reduce(0) { $0 + added($1) }
            guard whole > lineLength else { return range.upperBound }
            var top = widths[range.lowerBound]
            var best: (start: Int, unevenness: Int)?
            for start in range.dropFirst() {
                let bottom = whole - top - (words[start].spaced ? 1 : 0)
                if top <= lineLength, bottom <= lineLength {
                    let unevenness = abs(top - bottom) - (ends(words[start - 1].text, with: sentenceEnds + commas) ? 15 : 0)
                    if best.map({ unevenness < $0.unevenness }) ?? true { best = (start, unevenness) }
                }
                top += added(start)
            }
            return best?.start
        }
        func gap(after index: Int) -> Int { words[index + 1].start - words[index].end }
        func score(_ index: Int) -> Int { gap(after: index) + (ends(words[index].text, with: commas) ? 300 : 0) }

        var groups: [Range<Int>] = []
        var first = 0
        while first < words.count {
            let start = words[first].start
            var fit = first
            while fit + 1 < words.count, words[fit + 1].end - start <= longest, secondLine(first..<(fit + 2)) != nil {
                fit += 1
            }
            // Stopping must leave a second for this caption, and one for the rest before the video ends.
            let stops = (first...fit).filter { index in
                guard index + 1 < words.count else { return true }
                let end = max(words[index].end, start + shortest)
                return words[index + 1].start >= start + shortest && end + shortest <= videoEnd
            }
            let natural = stops.first {
                $0 + 1 == words.count || ends(words[$0].text, with: sentenceEnds) || gap(after: $0) >= pause
            }
            let last = natural
                ?? stops.suffix((fit - first) / 2 + 1).reversed().max(by: { score($0) < score($1) })
                ?? fit
            groups.append(first..<(last + 1))
            first = last + 1
        }

        // The time every caption gets, whatever its words' times are, so that none is lost.
        let least = max(1, min(shortest, videoEnd / max(1, groups.count)))
        var cues: [Cue] = []
        for (index, group) in groups.enumerated() {
            let start = max(words[group.lowerBound].start, cues.last?.end ?? 0)
            let spoken = words[group].map(\.end).max() ?? start
            let next = index + 1 < groups.count ? words[groups[index + 1].lowerBound].start : videoEnd
            let end = max(start + least, min(max(spoken, start + shortest), start + longest, next))
            let split = secondLine(group) ?? group.upperBound
            cues.append(Cue(start: start, end: end,
                            lines: [group.lowerBound..<split, split..<group.upperBound].filter { !$0.isEmpty }
                                .map { joined(words[$0]) }))
        }
        // Near the end of the video a caption shows early to be readable, but not over words still being spoken, unless
        // that would leave it no time at all.
        var limit = videoEnd
        for index in cues.indices.reversed() {
            cues[index].end = min(cues[index].end, limit)
            let spoken = index > 0 ? words[groups[index - 1]].map(\.end).max() ?? 0 : 0
            let earliest = cues[index].end - least
            cues[index].start = min(cues[index].start,
                                    spoken <= cues[index].end - least / 4 ? max(earliest, spoken) : earliest)
            limit = cues[index].start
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
        var blocks: [String] = []
        let name = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if !name.isEmpty { blocks.append("# \(escaped(name))") }
        var first = 0
        for next in 1...words.count where next == words.count || words[next].start - words[next - 1].end >= pause {
            // The whole second the paragraph starts in, as HH:MM:SS.
            let time = timecode(words[first].start).dropLast(4)
            blocks.append("**\(time)** \(escaped(joined(words[first..<next])))")
            first = next
        }
        return blocks.joined(separator: "\n\n") + "\n"
    }

    private static func escaped(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if "\\`*_{}[]<>#|~&$".contains(character) { result.append("\\") }
            result.append(character)
        }
    }
}
