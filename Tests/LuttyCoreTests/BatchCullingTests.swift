import CoreGraphics
import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.timeLimit(.minutes(1)), .fastTest)
struct BatchCullingTests {
    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

    // MARK: - Burst Grouper (Synthetic Distances)

    private static func makeSyntheticAnalysis(
        tag: String,
        score: Float,
        captureDate: Date?,
        issues: (blurry: Bool, utility: Bool, eyesClosed: Bool) = (false, false, false)
    ) -> CullAnalysis {
        let faces: [CullFace] = issues.eyesClosed
            ? [CullFace(boundingBox: CGRect(x: 0.3, y: 0.3, width: 0.2, height: 0.2), captureQuality: 0.7, eyesClosed: true, yawDegrees: 0, pitchDegrees: 0)]
            : []
        return CullAnalysis(
            aestheticsScore: nil,
            isUtility: issues.utility ? true : false,
            sharpnessScore: issues.blurry ? 0.15 : 0.85,
            faceSharpnessScore: nil,
            isBlurry: issues.blurry,
            clippedHighlights: 0,
            crushedShadows: 0,
            meanLuminance: 0.5,
            isOverexposed: false,
            isUnderexposed: false,
            faces: faces,
            compositeScore: score,
            featurePrintData: Data(tag.utf8),
            captureDate: captureDate
        )
    }

    @Test func grouperClustersPairsExcludesOutlierAndCapsDiameter() {
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)
        let a1 = URL(fileURLWithPath: "/shoot/a1.jpg")
        let a2 = URL(fileURLWithPath: "/shoot/a2.jpg")
        let b1 = URL(fileURLWithPath: "/shoot/b1.jpg")
        let b2 = URL(fileURLWithPath: "/shoot/b2.jpg")
        let outlier = URL(fileURLWithPath: "/shoot/outlier.jpg")

        let analyses: [URL: CullAnalysis] = [
            a1: Self.makeSyntheticAnalysis(tag: "A1", score: 0.62, captureDate: baseDate),
            a2: Self.makeSyntheticAnalysis(tag: "A2", score: 0.91, captureDate: baseDate.addingTimeInterval(2)),
            b1: Self.makeSyntheticAnalysis(tag: "B1", score: 0.84, captureDate: baseDate.addingTimeInterval(10)),
            b2: Self.makeSyntheticAnalysis(tag: "B2", score: 0.55, captureDate: baseDate.addingTimeInterval(12)),
            outlier: Self.makeSyntheticAnalysis(tag: "OUT", score: 0.77, captureDate: baseDate.addingTimeInterval(5)),
        ]

        let distanceMatrix: [String: Float] = [
            "A1:A2": 0.20,
            "B1:B2": 0.30,
        ]
        let distance: CullGrouper.FeatureDistance = { lhs, rhs in
            let s1 = String(decoding: lhs, as: UTF8.self)
            let s2 = String(decoding: rhs, as: UTF8.self)
            let key = s1 <= s2 ? "\(s1):\(s2)" : "\(s2):\(s1)"
            return distanceMatrix[key] ?? 0.95
        }

        let groups = CullGrouper.group(
            urls: [a1, a2, outlier, b1, b2],
            analyses: analyses,
            sensitivity: .normal,
            distance: distance
        )

        #expect(groups.count == 2)
        #expect(groups[0].id == "group-1")
        #expect(groups[0].bestURL == a2)
        #expect(groups[0].members == [a2, a1])
        #expect(groups[1].id == "group-2")
        #expect(groups[1].bestURL == b1)
        #expect(groups[1].members == [b1, b2])
        #expect(!groups.flatMap(\.members).contains(outlier))

        // Diameter cap prevents chaining: d(C1,C2)=0.40, d(C2,C3)=0.40, d(C1,C3)=0.70 > 1.25 * 0.45 (0.5625)
        let c1 = URL(fileURLWithPath: "/shoot/c1.jpg")
        let c2 = URL(fileURLWithPath: "/shoot/c2.jpg")
        let c3 = URL(fileURLWithPath: "/shoot/c3.jpg")
        let chainAnalyses: [URL: CullAnalysis] = [
            c1: Self.makeSyntheticAnalysis(tag: "C1", score: 0.70, captureDate: baseDate),
            c2: Self.makeSyntheticAnalysis(tag: "C2", score: 0.80, captureDate: baseDate.addingTimeInterval(1)),
            c3: Self.makeSyntheticAnalysis(tag: "C3", score: 0.90, captureDate: baseDate.addingTimeInterval(2)),
        ]
        let chainDist: CullGrouper.FeatureDistance = { lhs, rhs in
            let s1 = String(decoding: lhs, as: UTF8.self)
            let s2 = String(decoding: rhs, as: UTF8.self)
            let pair = Set([s1, s2])
            if pair == ["C1", "C2"] { return 0.40 }
            if pair == ["C2", "C3"] { return 0.40 }
            if pair == ["C1", "C3"] { return 0.70 }
            return 1.0
        }
        let chainGroups = CullGrouper.group(
            urls: [c1, c2, c3],
            analyses: chainAnalyses,
            sensitivity: .normal,
            distance: chainDist
        )
        #expect(chainGroups.count == 1)
        #expect(chainGroups[0].members.count == 2)

        // Time window separates identical visual frames more than 60s apart
        let t1 = URL(fileURLWithPath: "/shoot/t1.jpg")
        let t2 = URL(fileURLWithPath: "/shoot/t2.jpg")
        let separatedAnalyses: [URL: CullAnalysis] = [
            t1: Self.makeSyntheticAnalysis(tag: "T1", score: 0.8, captureDate: baseDate),
            t2: Self.makeSyntheticAnalysis(tag: "T2", score: 0.7, captureDate: baseDate.addingTimeInterval(120)),
        ]
        let separatedGroups = CullGrouper.group(
            urls: [t1, t2],
            analyses: separatedAnalyses,
            sensitivity: .normal,
            distance: { _, _ in 0.10 }
        )
        #expect(separatedGroups.isEmpty)

        // Undated visual-only pass groups near-duplicates without timestamps
        let u1 = URL(fileURLWithPath: "/shoot/u1.jpg")
        let u2 = URL(fileURLWithPath: "/shoot/u2.jpg")
        let undatedAnalyses: [URL: CullAnalysis] = [
            u1: Self.makeSyntheticAnalysis(tag: "U1", score: 0.5, captureDate: nil),
            u2: Self.makeSyntheticAnalysis(tag: "U2", score: 0.9, captureDate: nil),
        ]
        let undatedGroups = CullGrouper.group(
            urls: [u1, u2],
            analyses: undatedAnalyses,
            sensitivity: .tight,
            distance: { _, _ in 0.25 }
        )
        #expect(undatedGroups.count == 1)
        #expect(undatedGroups[0].bestURL == u2)
    }

    // MARK: - Marks

    @Test func bulkCullingKeepsMarksThePersonMade() {
        func url(_ name: String) -> URL { URL(fileURLWithPath: "/shoot/\(name).jpg") }
        let best = url("best"), picked = url("picked"), extra = url("extra")
        let blurry = url("blurry"), utility = url("utility"), blinked = url("blinked")
        let group = CullGroup(id: "group-1", members: [best, picked, extra], bestURL: best,
                              memberScores: [best: 0.9, picked: 0.7, extra: 0.5])
        var marks: [URL: MediaMark] = [picked: .pick]
        let existing: (URL) -> MediaMark = { marks[$0] ?? .unmarked }

        func autoPick(overwrite: Bool = false) -> [URL: MediaMark] {
            let pictures = group.members.map {
                PickCandidate($0, mark: existing($0), burst: "burst", score: group.memberScores[$0])
            }
            return CullActions.autoPickChanges(pictures, overwrite: overwrite)
        }
        // A burst with a five-star picture is settled. Otherwise its best gets five stars and the rest no mark.
        #expect(autoPick().isEmpty)
        #expect(autoPick(overwrite: true) == [best: .pick, picked: .unmarked])
        marks = [extra: .reject]
        #expect(autoPick() == [best: .pick])
        #expect(autoPick(overwrite: true) == [best: .pick])

        let analyses: [URL: CullAnalysis] = [
            best: Self.makeSyntheticAnalysis(tag: "1", score: 0.9, captureDate: nil),
            blurry: Self.makeSyntheticAnalysis(tag: "2", score: 0.2, captureDate: nil,
                                               issues: (blurry: true, utility: false, eyesClosed: false)),
            utility: Self.makeSyntheticAnalysis(tag: "3", score: 0.3, captureDate: nil,
                                                issues: (blurry: false, utility: true, eyesClosed: false)),
            blinked: Self.makeSyntheticAnalysis(tag: "4", score: 0.4, captureDate: nil,
                                                issues: (blurry: false, utility: false, eyesClosed: true)),
        ]
        let files = [best, blurry, utility, blinked]
        func reject(_ issues: Set<CullIssue> = CullActions.defaultRejectIssues, overwrite: Bool = false) -> [URL: MediaMark] {
            let changes = CullActions.rejectFlaggedChanges(urls: files, analyses: analyses, issues: issues,
                                                           existingMarks: existing, overwrite: overwrite)
            let count = CullActions.rejectFlaggedCount(urls: files, analyses: analyses, issues: issues,
                                                       existingMarks: existing, overwrite: overwrite)
            #expect(count == changes.count)
            return changes
        }
        // Closed eyes are only rejected when asked for.
        #expect(reject() == [blurry: .reject, utility: .reject])
        #expect(reject([.eyesClosed]) == [blinked: .reject])
        marks[blurry] = .pick
        #expect(reject() == [utility: .reject])
        #expect(reject(overwrite: true) == [blurry: .reject, utility: .reject])
        marks[blurry] = .reject
        #expect(reject([.blurry]).isEmpty)

        // One group at a time: picking its best changes nothing else, and nothing that is already so.
        #expect(CullBrowsing.pickBestChanges(group: group, existingMarks: existing) == [best: .pick])
        marks = [best: .pick, extra: .reject]
        #expect(CullBrowsing.pickBestChanges(group: group, existingMarks: existing).isEmpty)
        #expect(CullBrowsing.rejectOthersChanges(group: group, keeping: best, existingMarks: existing) == [picked: .reject])
        expectPlacesToSortLikeFiles()
    }

    /// The app sorts places in a list and the command line sorts files. A difference would mark another picture than the one
    /// on screen. Walks through a shoot in every list, with marks made on the way.
    private func expectPlacesToSortLikeFiles() {
        let order = (0..<48).map { URL(fileURLWithPath: "/shoot/p\($0).jpg") }
        // Three pictures of every eight are a burst. Its best is the second one.
        let groups = stride(from: 0, to: 48, by: 8).map { first in
            CullGroup(id: "group-\(first)", members: [1, 0, 2].map { order[first + $0] }, bestURL: order[first + 1],
                      memberScores: [:])
        }
        let bursts = CullBrowsing.burstKeys(groups), membership = CullBrowsing.membership(groups)
        let analyses = Dictionary(uniqueKeysWithValues: order.enumerated().map { place, file in
            (file, Self.makeSyntheticAnalysis(tag: "\(place)", score: place % 8 == 1 ? 0.9 : 0.5, captureDate: nil,
                                              issues: (blurry: place % 7 == 3, utility: false, eyesClosed: place % 11 == 5)))
        })
        let expanded = Set(groups.prefix(2).map(CullBrowsing.groupKey))
        for filter in CullFilter.allCases {
            var table = MediaMarkTable([order[4].path: .pick, order[9].path: .reject])
            var shown: [PickRow<URL>] = [], shownPlaces: [PickRow<Int>] = []
            var current = 0, stepped = 0
            for step in 0..<40 {
                let marks = table.marks(forKeys: order.map(MediaMarkTable.pathKey(for:)))
                #expect(marks == order.map { table.mark(for: $0) })
                let files = CullBrowsing.candidates(order, analyses: analyses, bursts: bursts, stars: { $0 == order[20] ? 3 : 0 },
                                                    mark: { table.mark(for: $0) })
                let places = files.enumerated().map { $1.identified(as: $0) }
                shown = CullBrowsing.rows(filter, of: files, analyses: analyses, membership: membership, shown: shown,
                                          current: order[current])
                shownPlaces = CullBrowsing.rows(filter, of: places, isBest: { membership[order[$0]]?.bestURL == order[$0] },
                                                hasProblem: { analyses[order[$0]]?.issues.isEmpty == false },
                                                shown: shownPlaces, current: current)
                #expect(shownPlaces.map { PickRow(id: order[$0.id], members: $0.members.map { order[$0] }) } == shown)
                let tiles = CullBrowsing.tiles(shown, bursts: bursts, stacksEnabled: step % 5 != 4, expanded: expanded)
                #expect(CullBrowsing.tiles(shownPlaces, url: { order[$0] }, burst: { places[$0].burst }, stacksEnabled: step % 5 != 4,
                                           expanded: expanded) == tiles)
                let tilePlaces = CullBrowsing.tilePlaces(tiles, of: shownPlaces, count: order.count)
                #expect(tilePlaces == order.map { file in tiles.firstIndex { $0.url == file } })
                if step % 3 != 0 { table.applyMarks([order[current]: step % 2 == 0 ? .reject : .pick]) }
                guard let next = CullBrowsing.advanceTarget(from: order[current], tiles: tiles, membership: membership)
                    ?? tiles.first?.url, let place = order.firstIndex(of: next) else { continue }
                current = place
                stepped += 1
            }
            #expect(stepped > 0)
        }
    }
}
