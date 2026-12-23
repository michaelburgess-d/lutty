import LuttyFoundation
import LuttyFoundationTestSupport
import Testing

/// Losing a camera star, or being asked twice about one burst, costs the person the time this order exists to save.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PickOrderTests {
    @Test func starsLeadBurstsSettleAndNothingMovesUnderTheHand() {
        var pictures = [
            PickCandidate("blurred", score: 0.9, isWeak: true), PickCandidate("plain"),
            PickCandidate("b1", burst: "b", score: 0.4), PickCandidate("b2", burst: "b", score: 0.8),
            PickCandidate("s1", burst: "s"), PickCandidate("s2", mark: MediaMark(chosen: nil, cameraStars: 5), cameraStars: 5, burst: "s"),
            PickCandidate("three", cameraStars: 3), PickCandidate("sent", isHandled: true),
            PickCandidate("cleared", mark: MediaMark(chosen: .unmarked, cameraStars: 5), cameraStars: 5),
        ]
        #expect(PickOrder.rows(.picks, of: pictures).map(\.id) == ["s2"])
        let review = PickOrder.rows(.review, of: pictures)
        #expect(review.map(\.id) == ["cleared", "three", "plain", "b2", "blurred"])
        #expect(PickOrder.targets(.reject, on: review[3], isOpen: false) == ["b2", "b1"])
        #expect(PickOrder.targets(.reject, on: review[3], isOpen: true) == ["b2"])
        #expect(PickOrder.targets(.pick, on: review[3], isOpen: false) == ["b2"])

        // A late score finds a weak picture beside the one in view, and it stays there. A new burst winner keeps the place.
        pictures[1].isWeak = true
        pictures[2].score = 0.95
        #expect(PickOrder.rows(.review, of: pictures, shown: review, current: "three").map(\.id)
            == ["cleared", "three", "plain", "b1", "blurred"])
        #expect(PickOrder.rows(.review, of: pictures).map(\.id) == ["cleared", "three", "b1", "blurred", "plain"])
    }
}
