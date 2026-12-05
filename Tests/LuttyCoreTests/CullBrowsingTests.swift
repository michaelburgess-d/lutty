import Foundation
import LuttyCore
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

    @Test func groupKeysAreStableWhenGroupIDsShift() {
        let renumbered = CullGroup(id: "group-9", members: burst.members, bestURL: burst.bestURL, memberScores: [:])
        #expect(CullBrowsing.groupKey(burst) == CullBrowsing.groupKey(renumbered))
        #expect(CullBrowsing.groupKey(burst) == Self.url("b").path)
    }

    @Test func filtersMatchTheCLIDefinitions() {
        let best = Self.url("d")
        let other = Self.url("b")
        let group = membership[best]
        #expect(CullBrowsing.matches(best, filter: .best, mark: .unmarked, analysis: nil, group: group))
        #expect(!CullBrowsing.matches(other, filter: .best, mark: .unmarked, analysis: nil, group: group))
        #expect(!CullBrowsing.matches(Self.url("a"), filter: .best, mark: .unmarked, analysis: nil, group: nil))
        #expect(CullBrowsing.matches(other, filter: .unreviewed, mark: .unmarked, analysis: nil, group: nil))
        #expect(!CullBrowsing.matches(other, filter: .unreviewed, mark: .pick, analysis: nil, group: nil))
        #expect(CullBrowsing.matches(other, filter: .picks, mark: .pick, analysis: nil, group: nil))
        #expect(CullBrowsing.matches(other, filter: .rejects, mark: .reject, analysis: nil, group: nil))
        #expect(CullBrowsing.matches(other, filter: .issues, mark: .unmarked,
                                     analysis: Self.analysis(score: 0.2, blurry: true), group: nil))
        #expect(CullBrowsing.matches(other, filter: .issues, mark: .unmarked,
                                     analysis: Self.analysis(score: 0, failed: true), group: nil))
        #expect(!CullBrowsing.matches(other, filter: .issues, mark: .unmarked,
                                      analysis: Self.analysis(score: 0.8), group: nil))
        #expect(!CullBrowsing.matches(other, filter: .issues, mark: .unmarked, analysis: nil, group: nil))
    }

    @Test func collapsedStacksShowTheBestAtTheFirstMembersPosition() {
        let tiles = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: true, expanded: [],
                                       include: { _ in true })
        #expect(tiles.map(\.url) == ["a", "d", "e"].map(Self.url))
        #expect(tiles[1].isStackHead && tiles[1].memberCount == 3 && !tiles[1].isExpanded)
        #expect(tiles[2].isStackHead && tiles[2].memberCount == 2)
        #expect(!tiles[0].isStackHead && tiles[0].groupKey == nil)
    }

    @Test func expandedStacksListMembersInDisplayOrderAfterTheHead() {
        let key = CullBrowsing.groupKey(burst)
        let tiles = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: true, expanded: [key],
                                       include: { _ in true })
        #expect(tiles.map(\.url) == ["a", "d", "b", "c", "e"].map(Self.url))
        #expect(tiles[1].isExpanded && tiles[1].isStackHead)
        #expect(tiles[2].groupKey == key && !tiles[2].isStackHead)
    }

    @Test func flatModeAndFiltersChangeTheTiles() {
        let flat = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: false, expanded: [],
                                      include: { _ in true })
        #expect(flat.map(\.url) == order)
        #expect(flat.allSatisfy { !$0.isStackHead })
        // Hiding the best makes the first shown member the head; one shown member is a plain tile.
        let hidden: Set<URL> = [Self.url("d"), Self.url("f")]
        let filtered = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: true, expanded: [],
                                          include: { !hidden.contains($0) })
        #expect(filtered.map(\.url) == ["a", "b", "e"].map(Self.url))
        #expect(filtered[1].isStackHead && filtered[1].memberCount == 2)
        #expect(!filtered[2].isStackHead && filtered[2].groupKey == CullBrowsing.groupKey(pair))
    }

    @Test func autoAdvanceMovesToTheNextTileOrStack() {
        let tiles = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: true, expanded: [],
                                       include: { _ in true })
        #expect(CullBrowsing.advanceTarget(from: Self.url("a"), tiles: tiles, membership: membership)
                == Self.url("d"))
        #expect(CullBrowsing.advanceTarget(from: Self.url("d"), tiles: tiles, membership: membership)
                == Self.url("e"))
        // A member hidden in a collapsed stack advances from its head.
        #expect(CullBrowsing.advanceTarget(from: Self.url("c"), tiles: tiles, membership: membership)
                == Self.url("e"))
        #expect(CullBrowsing.advanceTarget(from: Self.url("e"), tiles: tiles, membership: membership) == nil)
        #expect(CullBrowsing.advanceTarget(from: Self.url("d"), tiles: tiles, membership: membership, step: -1)
                == Self.url("a"))
        #expect(CullBrowsing.advanceTarget(from: Self.url("zz"), tiles: tiles, membership: membership) == nil)
    }

    @Test func autoAdvanceUnderAFilterKeepsTheMarkedItemAsItsStartingPoint() {
        // Unreviewed: b and f are marked, a has just been marked but stays the starting point.
        let marked: Set<URL> = [Self.url("a"), Self.url("b"), Self.url("f")]
        let current = Self.url("a")
        let tiles = CullBrowsing.tiles(order: order, membership: membership, stacksEnabled: false, expanded: [],
                                       include: { $0 == current || !marked.contains($0) })
        #expect(CullBrowsing.advanceTarget(from: current, tiles: tiles, membership: membership) == Self.url("c"))
    }

    @Test func groupStepsFollowTheExpandedStacksOrder() {
        // The expanded burst shows d (best), b, c: ⌥→ from the best goes to b, ⌥← from b returns to d.
        let step = { (from: String, by: Int) in
            CullBrowsing.stepInGroup(from: Self.url(from), group: burst, order: order, step: by)
        }
        #expect(CullBrowsing.displayedMembers(of: burst, order: order) == ["d", "b", "c"].map(Self.url))
        #expect(step("d", 1) == Self.url("b"))
        #expect(step("b", 1) == Self.url("c"))
        #expect(step("c", 1) == nil)
        #expect(step("b", -1) == Self.url("d"))
        #expect(step("d", -1) == nil)
        #expect(step("a", 1) == nil)
        // Flat mode steps in display order.
        #expect(CullBrowsing.stepInGroup(from: Self.url("c"), group: burst, order: order, headFirst: false, step: 1)
                == Self.url("d"))
        // Members the filter or the display order leave out are skipped.
        #expect(CullBrowsing.stepInGroup(from: Self.url("d"), group: burst, order: order,
                                         include: { $0 != Self.url("b") }, step: 1) == Self.url("c"))
        #expect(CullBrowsing.stepInGroup(from: Self.url("b"), group: burst, order: [Self.url("b")], step: 1) == nil)
        // A hidden best makes the first shown member the head, as the tiles do.
        #expect(CullBrowsing.displayedMembers(of: burst, order: order, include: { $0 != Self.url("d") })
                == ["b", "c"].map(Self.url))
    }

    @Test func analysisQueueResumesItsWalkAndRecentres() {
        var queue = CullAnalysisQueue(order: order, pending: Set(order + [Self.url("zz")]))
        #expect(queue.next(limit: 2, around: Self.url("c")) == ["c", "d"].map(Self.url))
        #expect(queue.next(limit: 2, around: Self.url("c")) == ["b", "e"].map(Self.url))
        // A new centre restarts the walk there, skipping finished files.
        #expect(queue.next(limit: 2, around: Self.url("e")) == ["f", "a"].map(Self.url))
        #expect(queue.next(limit: 5, around: nil) == [Self.url("zz")])
        #expect(queue.isEmpty && queue.next(limit: 1, around: nil).isEmpty)
        // A centre the order does not list falls back to display order.
        var other = CullAnalysisQueue(order: order, pending: [Self.url("b"), Self.url("e")])
        #expect(other.next(limit: 1, around: Self.url("zz")) == [Self.url("b")])
        #expect(other.remaining == 1)
    }

    @Test func analysisQueueStaysLinearOn2000Files() {
        let files = (0..<2_000).map { URL(fileURLWithPath: "/cull/big/\(String(format: "%04d", $0)).jpg") }
        var queue = CullAnalysisQueue(order: files, pending: Set(files))
        var taken: [URL] = []
        while !queue.isEmpty { taken += queue.next(limit: 4, around: files[700]) }
        #expect(taken.count == files.count && Set(taken).count == files.count)
        #expect(taken.prefix(3) == [files[700], files[701], files[699]])
    }

    @Test func eyeLoupeToggleAlwaysFlipsWhatIsShown() {
        let first = Self.url("a")
        let second = Self.url("b")
        // Turned off on the first photo, then auto-shown on the second: F hides it there.
        var state = CullBrowsing.toggledLoupe(current: second, showLoupe: false, dismissed: first, visible: true)
        #expect(state.showLoupe == false && state.dismissed == second)
        // Hidden: F shows it.
        state = CullBrowsing.toggledLoupe(current: second, showLoupe: false, dismissed: second, visible: false)
        #expect(state.showLoupe == true && state.dismissed == nil)
        // On, but this file has no faces: F turns the preference off.
        state = CullBrowsing.toggledLoupe(current: first, showLoupe: true, dismissed: nil, visible: false)
        #expect(state.showLoupe == false && state.dismissed == nil)
        state = CullBrowsing.toggledLoupe(current: nil, showLoupe: true, dismissed: nil, visible: false)
        #expect(state.showLoupe == false)
        #expect(!CullBrowsing.loupeVisible(first, analysis: Self.analysis(score: 0.5), isStill: true, showLoupe: true,
                                           dismissed: nil))
    }

    @Test func eyeLoupeCropSizesToFaceAndClampsStrictlyInsideBounds() throws {
        // High-res portrait: face is 1200 px wide -> crop expands well past 176 px to cover both eyes.
        let highRes = CGRect(x: 0, y: 0, width: 6000, height: 4000)
        let closeUpFace = CGRect(x: 0.4, y: 0.35, width: 0.2, height: 0.3) // 1200 x 1200 px
        let bigCrop = try #require(CullBrowsing.faceLoupeCropRect(faceBox: closeUpFace, imageExtent: highRes))
        #expect(bigCrop.width >= 1200 && bigCrop.width == bigCrop.height)
        #expect(highRes.contains(bigCrop))
        #expect(bigCrop == bigCrop.integral)

        // Small face in a large image keeps the 176 px 1:1 floor.
        let smallFace = CGRect(x: 0.5, y: 0.5, width: 0.01, height: 0.015) // 60 x 60 px
        let smallCrop = try #require(CullBrowsing.faceLoupeCropRect(faceBox: smallFace, imageExtent: highRes))
        #expect(smallCrop.width == 176 && smallCrop.height == 176)
        #expect(highRes.contains(smallCrop))

        // Tiny image and edge-adjacent face never produce negative or out-of-bounds origins.
        let tiny = CGRect(x: 0, y: 0, width: 47.4, height: 31.2)
        let edgeFace = CGRect(x: 0.92, y: 0.92, width: 0.1, height: 0.1)
        let tinyCrop = try #require(CullBrowsing.faceLoupeCropRect(faceBox: edgeFace, imageExtent: tiny))
        #expect(tinyCrop.minX >= 0 && tinyCrop.minY >= 0)
        #expect(tiny.integral.contains(tinyCrop))
        #expect(tinyCrop.width == 32 && tinyCrop.height == 32)

        // Non-zero origin extent stays inside its integral bounds; empty/infinite returns nil.
        let offset = CGRect(x: 10, y: 20, width: 100, height: 80)
        let offsetCrop = try #require(CullBrowsing.faceLoupeCropRect(faceBox: CGRect(x: 0, y: 0, width: 0.2, height: 0.2),
                                                                     imageExtent: offset))
        #expect(offset.integral.contains(offsetCrop))
        #expect(CullBrowsing.faceLoupeCropRect(faceBox: closeUpFace, imageExtent: .zero) == nil)
        #expect(CullBrowsing.faceLoupeCropRect(faceBox: closeUpFace, imageExtent: .infinite) == nil)
    }

    @Test func analysisPriorityStartsAtTheSelectionAndItsNeighbours() {
        let pending = Set(order)
        #expect(CullBrowsing.prioritized(order: order, around: Self.url("c"), pending: pending, limit: 3)
                == ["c", "d", "b"].map(Self.url))
        #expect(CullBrowsing.prioritized(order: order, around: nil, pending: pending, limit: 2)
                == ["a", "b"].map(Self.url))
        let partial: Set<URL> = [Self.url("a"), Self.url("f"), Self.url("zz")]
        #expect(CullBrowsing.prioritized(order: order, around: Self.url("c"), pending: partial, limit: 5)
                == ["a", "f", "zz"].map(Self.url))
        #expect(CullBrowsing.prioritized(order: order, around: Self.url("c"), pending: [], limit: 5).isEmpty)
    }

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
