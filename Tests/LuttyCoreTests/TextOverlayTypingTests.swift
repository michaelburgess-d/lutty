import CoreGraphics
import Foundation
import LuttyTestSupport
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
