import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// Editing titles in the viewer: their words and `{tokens}`, and which one is under the pointer.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TextOverlayEditingTests {
    private let canvas = CGRect(x: 0, y: 0, width: 640, height: 360)

    // MARK: - Words and tokens

    @Test func openingATitleKeepsItsTemplate() {
        let context = TextTokenContext(captureDate: Date(timeIntervalSince1970: 1_783_987_200), captureUTCOffsetSeconds: 0)
        for template in ["Shot {date} in {place}", "a {{b}} c", "{", "}", "{unknown}", "{date", "", "plain", "{date}{date}",
                         "{{{date}}}", "}}{", "{a{date}", "{\n}", "{date} é {{x}}"] {
            let typing = TextOverlayTyping(template: template, context: context)
            #expect(typing.template == template)
            #expect(TextTokens.resolve(typing.preview, in: context).text == typing.text, "\(template)")
            // Read back from the characters alone, it still draws the same.
            let again = TextOverlayTyping(text: typing.text, tokens: typing.tokens)
            #expect(TextTokens.resolve(again.template, in: context) == TextTokens.resolve(template, in: context), "\(template)")
            #expect(again.template(replacing: template, in: context) == template)
            // Its pieces join up to the same words.
            let pieces = TextTokens.pieces(of: template, in: context)
            #expect(pieces.map(\.source).joined() == template)
            #expect(pieces.map(\.text).joined() == TextTokens.resolve(template, in: context).text, "\(template)")
        }

        // A token shows its value, or its name when the file has none.
        let date = TextTokens.resolve("{date}", in: context).text
        #expect(date == "2026-07-14")
        let both = TextOverlayTyping(template: "Shot {date} in {place}", context: context)
        #expect(both.text == "Shot \(date) in {place}")
        #expect(both.tokens.map(\.token.source) == ["{date}", "{place}"])

        // Typing beside a token moves it. Typing inside one ends it.
        let typing = TextOverlayTyping(template: "On {date}", context: context)
        let before = TextOverlayTyping.tokens(typing.tokens, afterReplacing: NSRange(location: 0, length: 2), with: 5)
        #expect(before.map(\.range.location) == [typing.tokens[0].range.location + 3])
        let inside = NSRange(location: typing.tokens[0].range.location + 1, length: 1)
        #expect(TextOverlayTyping.tokens(typing.tokens, afterReplacing: inside, with: 0).isEmpty)
        #expect(TextOverlayTyping(text: typing.text + "!", tokens: typing.tokens).template == "On {date}!")
        #expect(TextOverlayTyping(text: "Something else", tokens: typing.tokens).tokens.isEmpty)

        // A token typed out in full is filled in. An edit elsewhere leaves it alone, and so does another name.
        let typed = TextOverlayTyping(text: "On {date}", tokens: [])
        let found = typed.newTokens(in: NSRange(location: 8, length: 1), context: context)
        #expect(found.map(\.range) == [NSRange(location: 3, length: 6)])
        #expect(found.first?.token.text == date)
        #expect(typed.newTokens(in: NSRange(location: 0, length: 1), context: context).isEmpty)
        #expect(TextOverlayTyping(text: "{nope}", tokens: [])
            .newTokens(in: NSRange(location: 5, length: 1), context: context).isEmpty)
    }

    // MARK: - Under the pointer

    private func overlay(_ content: String, at position: CGPoint = CGPoint(x: 0.5, y: 0.5),
                         kind: TextOverlay.Kind = .text) -> TextOverlay {
        var overlay = TextOverlay(kind: kind)
        overlay.content = content
        overlay.position = position
        return overlay
    }

    private func targets(_ overlays: [TextOverlay], transform: CGAffineTransform = .identity,
                         context: TextTokenContext? = nil) -> [TextOverlayHitTarget] {
        TextOverlayHitTest.targets(for: overlays, canvas: canvas, transform: transform, context: context)
    }

    private func topmost(at frame: CGRect, in targets: [TextOverlayHitTarget]) -> UUID? {
        TextOverlayHitTest.topmost(at: CGPoint(x: frame.midX, y: frame.midY), in: targets)?.overlay.id
    }

    @Test func rightClickTargetsTheOverlayUnderThePointer() throws {
        let left = overlay("Left", at: CGPoint(x: 0.25, y: 0.5)), right = overlay("Right", at: CGPoint(x: 0.75, y: 0.5))
        let pair = targets([left, right])
        #expect(pair.map(\.overlay.id) == [left.id, right.id])
        #expect(topmost(at: try #require(pair.first).bounds, in: pair) == left.id)
        #expect(topmost(at: try #require(pair.last).bounds, in: pair) == right.id)
        #expect(TextOverlayHitTest.topmost(at: CGPoint(x: 320, y: 5), in: pair) == nil)

        // Where titles overlap, the one drawn last wins, at any viewer size.
        let lower = overlay("Lower"), upper = overlay("Upper")
        let stacked = targets([lower, upper], transform: CGAffineTransform(scaleX: 0.5, y: 0.5))
        let frame = try #require(stacked.last).bounds
        #expect(frame.maxX <= 320.5 && frame.maxY <= 180.5)
        #expect(topmost(at: frame, in: stacked) == upper.id)

        // A solid title card hides what is beneath it. A see-through one doesn't.
        let below = overlay("Hidden"), above = overlay("Above", at: CGPoint(x: 0.5, y: 0.8))
        var card = overlay("Card", at: CGPoint(x: 0.5, y: 0.2), kind: .title)
        card.background = .black
        #expect(targets([below, card, above]).map(\.overlay.id) == [card.id, above.id])
        card.background = OverlayColor(red: 0, green: 0, blue: 0, alpha: 0.5)
        #expect(targets([below, card]).map(\.overlay.id) == [below.id, card.id])

        // Titles that are off, or have no words, can't be clicked.
        var hidden = overlay("Hidden")
        hidden.enabled = false
        #expect(targets([hidden, overlay("")]).isEmpty)

        // The area is that of the words a token stands for, and the title keeps its token.
        let camera = overlay("{camera}")
        let short = try #require(targets([camera], context: TextTokenContext(camera: "X")).first)
        let long = try #require(targets([camera], context: TextTokenContext(camera: "Hasselblad X2D 100C Medium Format")).first)
        #expect(long.bounds.width > short.bounds.width * 2)
        #expect(long.overlay.content == "{camera}")
        let nothing = TextTokenContext(camera: nil)
        #expect(targets([camera], context: nothing).isEmpty)
        #expect(targets([overlay("   {place}   ")], context: nothing).isEmpty)

        // A title card whose token is empty still draws its background, but has no words to click.
        var emptyCard = overlay("{place}", kind: .title)
        emptyCard.background = OverlayColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        #expect(targets([emptyCard], context: nothing).isEmpty)
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: 32, height: 18)
        let drawn = engine.compositeText(over: CIImage(color: .black).cropped(to: bounds), overlays: [emptyCard], context: nothing)
        #expect(RenderedPixels(drawn, canvas: bounds, engine: engine)[0.5, 0.5].b > 180)
    }
}
