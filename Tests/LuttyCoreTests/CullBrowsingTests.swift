import Foundation
import LuttyCore
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct CullBrowsingTests {
    private static func url(_ name: String) -> URL { URL(fileURLWithPath: "/cull/\(name).jpg") }

    private static func analysis(score: Float, blurry: Bool = false, failed: Bool = false) -> CullAnalysis {
        if failed { return .failed(reason: "Unreadable") }
        return CullAnalysis(sharpnessScore: blurry ? 0.1 : 0.8, isBlurry: blurry, clippedHighlights: 0,
                            crushedShadows: 0, meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false,
                            compositeScore: score)
    }

    // a b c d e f; burst {b, c, d} with d best; burst {e, f} with e best.
    private let order = ["a", "b", "c", "d", "e", "f"].map(url)
    private let burst = CullGroup(id: "group-1", members: ["d", "b", "c"].map(url), bestURL: url("d"),
                                  memberScores: [:])
    private let pair = CullGroup(id: "group-2", members: ["e", "f"].map(url), bestURL: url("e"), memberScores: [:])
    private var membership: [URL: CullGroup] { CullBrowsing.membership([burst, pair]) }

    @Test func groupMarkChangesAndSummaries() {
        var marks: [URL: MediaMark] = [Self.url("d"): .pick, Self.url("c"): .reject]
        let existing: (URL) -> MediaMark = { marks[$0] ?? .unmarked }
        #expect(CullBrowsing.pickBestChanges(group: burst, existingMarks: existing).isEmpty)
        marks[Self.url("d")] = nil
        #expect(CullBrowsing.pickBestChanges(group: burst, existingMarks: existing) == [Self.url("d"): .pick])
        #expect(CullBrowsing.rejectOthersChanges(group: burst, keeping: Self.url("d"), existingMarks: existing)
                == [Self.url("b"): .reject])
        #expect(CullBrowsing.stackSummary(count: 5, isBest: true, mark: .pick) == "Burst of 5, best shot, picked")
        #expect(CullBrowsing.stackSummary(count: 2, isBest: false, mark: .unmarked) == "Burst of 2")
        #expect(CullBrowsing.displayScore(Self.analysis(score: 0.864)) == "8.6")
        #expect(CullBrowsing.rank(of: Self.url("b"), in: burst) == 2)
    }
}
