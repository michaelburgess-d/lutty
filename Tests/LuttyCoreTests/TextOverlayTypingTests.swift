import CoreGraphics
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TextOverlayTypingTests {
    private let canvas = CGRect(x: 0, y: 0, width: 640, height: 360)
    private let context = TextTokenContext(captureDate: Date(timeIntervalSince1970: 1_783_987_200),
                                           captureUTCOffsetSeconds: 0)

    private func title(_ alignment: TextOverlay.Alignment = .center, scale: Double = 0.1) -> TextOverlay {
        var overlay = TextOverlay(kind: .text)
        overlay.fontName = "Helvetica Neue"
        overlay.fontScale = scale
        overlay.alignment = alignment
        overlay.position = CGPoint(x: 0.5, y: 0.5)
        return overlay
    }

    private func measured(_ words: String, _ overlay: TextOverlay? = nil) throws -> TextOverlayGeometry {
        try #require(TextOverlayGeometry(overlay: overlay ?? title(), words: words, canvas: canvas))
    }

    // MARK: - Where the characters are

    @Test func boundsMatchTheDrawnTitle() throws {
        var outlined = title(.left)
        outlined.strokeWidth = 3
        outlined.shadowOpacity = 0.6
        for overlay in [title(), title(.right), outlined, title(scale: 0.3)] {
            for words in ["Hello", "Two\nlines", "A title long enough to wrap onto a second line of the picture"] {
                var drawn = overlay
                drawn.content = words
                let rect = try #require(drawn.layout(in: canvas)?.rect)
                #expect(try measured(words, overlay).bounds == rect)
            }
        }
        // Above 4,096 pixels the title is drawn smaller and enlarged.
        let large = CGRect(x: 0, y: 0, width: 8192, height: 4608)
        var drawn = title()
        drawn.content = "Hello"
        let enlarged = try #require(TextOverlayGeometry(overlay: drawn, words: "Hello", canvas: large))
        let rect = try #require(drawn.layout(in: large)?.rect)
        #expect(enlarged.bounds == rect)
    }

    @Test func selectionCoversTheDrawnLetters() throws {
        let overlay = title(.left), words = "MMMM\ni"
        let geometry = try measured(words, overlay)
        let image = try #require(OverlayGlyphs.image(overlay, text: words, bounds: canvas))
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            let bitmap = try #require(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: GradeEngine.sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            bitmap.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        let rects = geometry.rects(for: NSRange(location: 0, length: geometry.length))
        try #require(rects.count == 2)
        var inFirst = 0, inSecond = 0, outside = 0
        for y in 0..<image.height {
            // The shadow is fainter than this.
            for x in 0..<image.width where pixels[(y * image.width + x) * 4 + 3] > 230 {
                let point = CGPoint(x: geometry.bounds.minX + CGFloat(x) + 0.5, y: geometry.bounds.maxY - CGFloat(y) - 0.5)
                if rects[0].contains(point) { inFirst += 1 }
                else if rects[1].contains(point) { inSecond += 1 }
                else { outside += 1 }
            }
        }
        #expect(inSecond > 0)
        #expect(inFirst > inSecond * 4)
        #expect(outside * 20 < inFirst)
    }

    @Test(arguments: [TextOverlay.Alignment.left, .center, .right])
    func clickingAtACaretFindsItAgain(alignment: TextOverlay.Alignment) throws {
        let words = "Hello there"
        let geometry = try measured(words, title(alignment))
        var last = -CGFloat.infinity
        for index in 0...geometry.length {
            let caret = geometry.caret(at: .init(index))
            #expect(caret.minX > last)
            #expect(caret.height > 0)
            #expect(geometry.bounds.insetBy(dx: -1, dy: -1).contains(caret))
            #expect(geometry.position(at: CGPoint(x: caret.minX, y: caret.midY)).index == index)
            last = caret.minX
        }
    }

    @Test func aWrappedLineHasTwoPlacesForOneIndex() throws {
        let words = "The quick brown fox jumps over the lazy dog and runs away"
        let geometry = try measured(words)
        #expect(geometry.lineCount > 1)
        let end = geometry.line(at: .init(0)).end
        #expect(end.upstream)
        let above = geometry.caret(at: end), below = geometry.caret(at: .init(end.index))
        #expect(above.midY > below.midY)
        #expect(above.minX > below.minX)
        #expect(geometry.line(at: .init(end.index)).start.index == end.index)
        #expect(geometry.position(from: .init(0), lines: 1, nearX: below.minX)?.index == end.index)
        #expect(geometry.position(from: .init(0), lines: -1, nearX: 0) == nil)
    }

    @Test func spacesAndNewLinesAtTheEndMoveTheCaret() throws {
        let spaces = try measured("ab  ")
        #expect(spaces.caret(at: .init(4)).minX > spaces.caret(at: .init(3)).minX)
        #expect(spaces.caret(at: .init(3)).minX > spaces.caret(at: .init(2)).minX)

        for words in ["ab\n", "ab\ncd\n", "ab\n\n"] {
            let geometry = try measured(words)
            #expect(geometry.lineCount == words.split(separator: "\n", omittingEmptySubsequences: false).count)
            let last = geometry.caret(at: .init(geometry.length)), before = geometry.caret(at: .init(geometry.length - 1))
            #expect(last.midY < before.midY)
        }
    }

    @Test(arguments: ["", " ", "\n"])
    func aBlankTitleStillHasACaret(words: String) throws {
        let geometry = try measured(words)
        let caret = geometry.caret(at: .init(0))
        #expect(caret.height > 10)
        #expect(abs(caret.minX - canvas.midX) < 4)
    }

    @Test func aClickNeverLandsInsideAnEmoji() throws {
        let words = "a👩‍👩‍👧b"
        let geometry = try measured(words)
        let emoji = (words as NSString).range(of: "👩‍👩‍👧")
        let line = geometry.caret(at: .init(0))
        for x in stride(from: geometry.bounds.minX, through: geometry.bounds.maxX, by: 2) {
            let index = geometry.position(at: CGPoint(x: x, y: line.midY)).index
            #expect(index <= emoji.location || index >= NSMaxRange(emoji))
        }
    }

    @Test func wordsBetweenOthersKeepTheirOwnPositions() throws {
        let alone = try #require(TextOverlayGeometry(overlay: title(), words: "Ada · Friday", canvas: canvas))
        let joined = try #require(TextOverlayGeometry(overlay: title(), trimming: " Friday ", prefix: "Ada · ", canvas: canvas))
        #expect(joined.length == 8)
        #expect(joined.bounds == alone.bounds)
        // The space before the words isn't drawn, so its two sides share a place.
        #expect(joined.caret(at: .init(1)) == alone.caret(at: .init(6)))
        #expect(joined.caret(at: .init(7)) == alone.caret(at: .init(12)))
        #expect(joined.position(at: CGPoint(x: alone.bounds.minX, y: alone.bounds.midY)).index <= 1)
    }

    // MARK: - Words and tokens

    @Test func openingATitleKeepsItsTemplate() {
        for template in ["Shot {date} in {place}", "a {{b}} c", "{", "}", "{unknown}", "{date"] {
            let typing = TextOverlayTyping(template: template, context: context)
            #expect(typing.template == template)
            #expect(TextTokens.resolve(typing.preview, in: context).text == typing.text)
            // Read back from the characters alone, it still draws the same.
            let again = TextOverlayTyping(text: typing.text, tokens: typing.tokens)
            #expect(TextTokens.resolve(again.template, in: context) == TextTokens.resolve(template, in: context))
            #expect(again.template(replacing: template, in: context) == template)
        }
    }

    @Test func tokensShowTheirValueOrTheirName() throws {
        let typing = TextOverlayTyping(template: "Shot {date} in {place}", context: context)
        let date = TextTokens.resolve("{date}", in: context).text
        #expect(!date.isEmpty)
        #expect(typing.text == "Shot \(date) in {place}")
        #expect(typing.tokens.map(\.token.source) == ["{date}", "{place}"])
    }

    @Test func piecesJoinUpToTheTemplate() {
        for template in ["", "plain", "{date}{date}", "{{{date}}}", "}}{", "{a{date}", "{\n}", "{date} é {{x}}"] {
            let pieces = TextTokens.pieces(of: template, in: context)
            #expect(pieces.map(\.source).joined() == template)
            #expect(pieces.map(\.text).joined() == TextTokens.resolve(template, in: context).text)
        }
    }

    @Test func editingAroundATokenMovesItAndEditingInsideEndsIt() {
        let typing = TextOverlayTyping(template: "On {date}", context: context)
        let before = TextOverlayTyping.tokens(typing.tokens, afterReplacing: NSRange(location: 0, length: 2), with: 5)
        #expect(before.map(\.range.location) == [typing.tokens[0].range.location + 3])
        let inside = NSRange(location: typing.tokens[0].range.location + 1, length: 1)
        #expect(TextOverlayTyping.tokens(typing.tokens, afterReplacing: inside, with: 0).isEmpty)
        #expect(TextOverlayTyping(text: typing.text + "!", tokens: typing.tokens).template == "On {date}!")
        #expect(TextOverlayTyping(text: "Something else", tokens: typing.tokens).tokens.isEmpty)
    }

    @Test func theCaretAndSelectionTakeATokenWhole() {
        let typing = TextOverlayTyping(template: "On {date} at", context: context)
        let token = typing.tokens[0].range, end = NSMaxRange(token)
        func caret(_ index: Int) -> NSRange { NSRange(location: index, length: 0) }
        #expect(typing.selection(caret(token.location + 1), from: caret(token.location)) == caret(end))
        #expect(typing.selection(caret(end - 1), from: caret(end)) == caret(token.location))
        // Shift and the right arrow, from just before the token.
        #expect(typing.selection(NSRange(location: token.location, length: 1), from: caret(token.location)) == token)
        #expect(typing.nearest(token.location + 1) == token.location)
        #expect(typing.nearest(end - 1) == end)
        #expect(typing.wholeTokens(in: NSRange(location: 0, length: token.location + 1)) == NSRange(location: 0, length: end))
    }

    @Test func aTokenTypedOutInFullIsFilledIn() throws {
        let typed = TextOverlayTyping(text: "On {date}", tokens: [])
        let found = typed.newTokens(in: NSRange(location: 8, length: 1), context: context)
        #expect(found.map(\.range) == [NSRange(location: 3, length: 6)])
        #expect(found.first?.token.text == TextTokens.resolve("{date}", in: context).text)
        // An edit elsewhere leaves it alone, and so does a name that isn't a token.
        #expect(typed.newTokens(in: NSRange(location: 0, length: 1), context: context).isEmpty)
        #expect(TextOverlayTyping(text: "{nope}", tokens: [])
            .newTokens(in: NSRange(location: 5, length: 1), context: context).isEmpty)
    }
}
