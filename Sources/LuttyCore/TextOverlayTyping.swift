import Foundation

/// A title's words while they are typed on the picture: the words as drawn, with each filled-in token, such as the
/// capture date, as one unit.
///
/// Ranges count UTF-16 units of `text`, as `NSTextView` does.
public struct TextOverlayTyping: Equatable, Sendable {
    public struct Token: Hashable, Sendable {
        /// As written in the title, such as `{date}`.
        public let source: String
        /// As shown while typing. A token with nothing to fill it shows its source, so it can be seen and deleted.
        public let text: String

        public init(source: String, text: String) {
            self.source = source
            self.text = text
        }
    }

    public struct Run: Equatable, Sendable {
        public let range: NSRange
        public let token: Token

        public init(range: NSRange, token: Token) {
            self.range = range
            self.token = token
        }
    }

    public let text: String
    /// The tokens in `text`, in order.
    public let tokens: [Run]
    /// The template this was read from, kept so that opening a title and leaving it alone never rewrites it.
    private let original: String?

    public init(template: String, context: TextTokenContext?) {
        var text = ""
        var tokens: [Run] = []
        var length = 0
        for piece in TextTokens.pieces(of: template, in: context) {
            let shown = piece.isToken && piece.text.isEmpty ? piece.source : piece.text
            let count = (shown as NSString).length
            if piece.isToken {
                tokens.append(Run(range: NSRange(location: length, length: count),
                                  token: Token(source: piece.source, text: shown)))
            }
            text += shown
            length += count
        }
        self.text = text
        self.tokens = tokens
        original = template
    }

    /// `tokens` that no longer hold their own text have been typed over, and become plain words.
    public init(text: String, tokens: [Run]) {
        let words = text as NSString
        self.text = text
        self.tokens = tokens.filter {
            $0.range.location >= 0 && NSMaxRange($0.range) <= words.length
                && words.substring(with: $0.range) == $0.token.text
        }.sorted { $0.range.location < $1.range.location }
        original = nil
    }

    /// The title's content: tokens as written, and any other brace doubled so it is drawn as typed.
    public var template: String {
        if let original { return original }
        let words = text as NSString
        var template = ""
        var index = 0
        for run in tokens where run.range.location >= index {
            template += TextTokens.escaped(words.substring(with: NSRange(location: index, length: run.range.location - index)))
            template += run.token.source
            index = NSMaxRange(run.range)
        }
        return template + TextTokens.escaped(words.substring(from: index))
    }

    /// `template`, or `original` when both show the same words and tokens.
    public func template(replacing original: String, in context: TextTokenContext?) -> String {
        let before = Self(template: original, context: context)
        return before.text == text && before.tokens == tokens ? original : template
    }

    /// Content that draws `text` exactly as it shows while typing, tokens without a value included.
    public var preview: String { TextTokens.escaped(text) }

    /// Where `tokens` are once the characters in `range` are replaced by `length` new ones. A token that lost any of
    /// its characters is no longer one.
    public static func tokens(_ tokens: [Run], afterReplacing range: NSRange, with length: Int) -> [Run] {
        tokens.compactMap { run in
            if NSMaxRange(run.range) <= range.location { return run }
            guard run.range.location >= NSMaxRange(range) else { return nil }
            return Run(range: NSRange(location: run.range.location + length - range.length, length: run.range.length),
                       token: run.token)
        }
    }

    /// Moves the ends of a selection out of the middle of a token, onward in the direction they were moving.
    public func selection(_ proposed: NSRange, from old: NSRange) -> NSRange {
        /// `movedOn` says whether this end moved forward.
        func settled(_ index: Int, movedOn: Bool) -> Int {
            guard let run = token(around: index) else { return index }
            return movedOn ? NSMaxRange(run.range) : run.range.location
        }
        let start = proposed.location, end = NSMaxRange(proposed)
        guard proposed.length > 0 else {
            let caret = settled(start, movedOn: start >= old.location)
            return NSRange(location: caret, length: 0)
        }
        let low = settled(start, movedOn: start > old.location)
        let high = settled(end, movedOn: end >= NSMaxRange(old))
        return NSRange(location: low, length: max(0, high - low))
    }

    /// The place beside a token nearest to `index`, for a click in the middle of one.
    public func nearest(_ index: Int) -> Int {
        guard let run = token(around: index) else { return index }
        let end = NSMaxRange(run.range)
        return index - run.range.location < end - index ? run.range.location : end
    }

    /// `range` grown to take in every token it touches part of.
    public func wholeTokens(in range: NSRange) -> NSRange {
        var start = range.location, end = range.location + range.length
        for run in tokens where run.range.location < end && NSMaxRange(run.range) > start {
            start = min(start, run.range.location)
            end = max(end, NSMaxRange(run.range))
        }
        return NSRange(location: start, length: end - start)
    }

    /// Tokens just typed or pasted as plain words, such as `{date}`, that end or start within `edited`. Something in
    /// braces that isn't a token stays as typed.
    public func newTokens(in edited: NSRange, context: TextTokenContext?) -> [Run] {
        let words = text as NSString
        let editedEnd = edited.location + edited.length
        var found: [Run] = []
        var start = 0
        for stop in tokens.map(\.range) + [NSRange(location: words.length, length: 0)] where stop.location >= start {
            var index = start
            let plain = words.substring(with: NSRange(location: start, length: stop.location - start))
            for piece in TextTokens.pieces(of: plain, in: context) {
                let range = NSRange(location: index, length: (piece.source as NSString).length)
                index += range.length
                guard piece.isToken, range.location < editedEnd, index > edited.location else { continue }
                if case .unknown = piece.issue { continue }
                found.append(Run(range: range, token: Token(source: piece.source,
                                                            text: piece.text.isEmpty ? piece.source : piece.text)))
            }
            start = stop.location + stop.length
        }
        return found
    }

    /// The token that `index` is in the middle of.
    private func token(around index: Int) -> Run? {
        tokens.first { $0.range.location < index && index < NSMaxRange($0.range) }
    }
}
