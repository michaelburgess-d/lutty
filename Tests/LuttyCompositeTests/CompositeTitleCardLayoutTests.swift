import CoreGraphics
import Foundation
import LuttyCore
import Testing
@testable import LuttyComposite

@Suite(.timeLimit(.minutes(1)))
struct CompositeTitleCardLayoutTests {
    private let size = CGSize(width: 640, height: 360)
    private var canvas: CGRect { CGRect(origin: .zero, size: size) }

    private func sampleLayout(_ alignment: TextOverlay.Alignment = .center, title: String = "Opening") -> CompositeTitleCardLayout {
        CompositeTitleCardLayout(
            CompositeTitleCard(title: title, subtitle: "A subtitle", speaker: "Ada", date: "Friday", alignment: alignment),
            size: size, tokenContext: nil)
    }

    @Test(arguments: [TextOverlay.Alignment.left, .center, .right])
    func typingGeometryMatchesTheDrawnLine(alignment: TextOverlay.Alignment) throws {
        let layout = sampleLayout(alignment)
        for line in layout.lines {
            let rect = try #require(line.overlay.layout(in: canvas)?.rect)
            for (field, words) in line.fields {
                let geometry = try #require(layout.geometry(of: field, words: words))
                #expect(geometry.bounds == rect)
                #expect(geometry.length == (words as NSString).length)
            }
        }
    }

    @Test func theFieldUnderThePointer() throws {
        let layout = sampleLayout()
        for field in CompositeTitleCardField.allCases {
            let words = try #require(layout.lines.flatMap(\.fields).first { $0.field == field }?.words)
            let geometry = try #require(layout.geometry(of: field, words: words))
            let area = try #require(geometry.rects(for: NSRange(location: 0, length: geometry.length)).first)
            #expect(layout.field(at: CGPoint(x: area.midX, y: area.midY)) == field)
        }
        #expect(layout.field(at: CGPoint(x: 2, y: 2)) == nil)
    }

    @Test func speakerAndDateShareALine() throws {
        let layout = sampleLayout()
        let speaker = try #require(layout.geometry(of: .speaker, words: "Ada"))
        let date = try #require(layout.geometry(of: .date, words: "Friday"))
        #expect(speaker.caret(at: .init(3)).minX < date.caret(at: .init(0)).minX)
        // Clearing one leaves the other, and a place to type.
        let cleared = try #require(layout.geometry(of: .speaker, words: ""))
        #expect(cleared.length == 0)
        #expect(cleared.caret(at: .init(0)).height > 0)
        #expect(cleared.bounds.width < speaker.bounds.width)
    }

    @Test func bracesAreDrawnAsTyped() {
        let line = sampleLayout(title: "Use {{date}}").lines[0]
        #expect(line.fields[0].words == "Use {date}")
        #expect(TextTokens.resolve(line.overlay.content, in: TextTokenContext(captureDate: Date())).text == "Use {date}")
    }

    @Test func aClearedFieldIsLeftOut() {
        var card = CompositeTitleCard(title: "Opening", subtitle: "A subtitle")
        card[.subtitle] = ""
        #expect(card.subtitle == nil)
        card[.title] = ""
        #expect(card.title.isEmpty)
        let layout = CompositeTitleCardLayout(card, size: size, tokenContext: nil)
        #expect(layout.lines.allSatisfy { $0.overlay.content.isEmpty })
        #expect(layout.geometry(of: .title, words: "")?.caret(at: .init(0)).isNull == false)
    }
}
