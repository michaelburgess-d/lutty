import Foundation
import LuttyFoundationTestSupport
import Testing
@testable import LuttyFoundation

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct JSONArrayFrameTests {
    private struct Item: Codable, Equatable {
        var id: String
        var note: String?
        var values: [Int]?
    }

    private struct Document: Codable, Equatable {
        var before: [String]
        var items: [Item]
        var after: [String: [Int]]
    }

    @Test func filledFramesDecodeToTheSameDocument() throws {
        let encoder = JSONEncoder()
        var document = Document(before: ["[a]", "\"items\":["], items: [], after: ["x]": [1, 2]])
        var marked = document
        marked.items = [Item(id: "marker-1")]
        let frame = try #require(JSONArrayFrame(encoder.encode(marked), key: "items", marker: "marker-1"))
        #expect(JSONArrayFrame(try encoder.encode(marked), key: "other", marker: "marker-1") == nil)
        #expect(JSONArrayFrame(try encoder.encode(marked), key: "items", marker: "marker-2") == nil)

        for items in [[], [Item(id: "1")], [Item(id: "1", note: "a/]\"[", values: [3]), Item(id: "é"), Item(id: "")]] {
            document.items = items
            let data = frame.filled(with: try items.map(encoder.encode))
            #expect(try JSONDecoder().decode(Document.self, from: data) == document)
            #expect(data.count == (try encoder.encode(document)).count)
        }
    }
}
