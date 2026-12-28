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

    @Test func bestMomentComparesTheWholeGroupAndKeepsCaptureOrder() throws {
        let files = (0..<3).map { URL(fileURLWithPath: "/group/\($0).jpg") }
        let analyses = Dictionary(uniqueKeysWithValues: files.enumerated().map { i, file in
            let faces = (0..<2).map { person in
                CullFace(boundingBox: CGRect(x: 0.2 + Double(person) * 0.4, y: 0.4, width: 0.2, height: 0.2),
                         leftEyeEAR: 0.3, rightEyeEAR: 0.3, eyesClosed: i == person,
                         yawDegrees: 0, pitchDegrees: 0, cornerLift: 0.6)
            }
            return (file, CullAnalysis(sharpnessScore: 0.8, faceSharpnessScore: 0.8, isBlurry: false,
                clippedHighlights: 0, crushedShadows: 0, meanLuminance: 0.5, isOverexposed: false, isUnderexposed: false,
                faces: faces, compositeScore: i == 2 ? 0.75 : 0.9, featurePrintData: Data([UInt8(i)]),
                captureDate: Date(timeIntervalSince1970: Double(i))))
        })
        let groups = CullGrouper.group(urls: files, analyses: analyses, distance: { _, _ in 0.1 }, cameraStars: [files[0]: 4])
        let group = try #require(groups.first)
        #expect(group.bestURL == files[2])
        #expect(BestMoment.captureOrder(group, analyses: analyses) == files)
        let pictures = CullBrowsing.candidates(files, analyses: analyses, bursts: CullBrowsing.burstKeys(groups),
            stars: { $0 == files[0] ? 4 : 0 }, mark: { _ in .unmarked })
        #expect(CullActions.autoPickChanges(pictures) == [files[2]: .pick])
        let changes = BestMoment.keep(files[1], in: group) { $0 == files[2] ? .pick : .unmarked }
        #expect(changes == [files[2]: .unmarked, files[1]: .pick])
        let motion = Self.makeSyntheticAnalysis(tag: "blur", score: 0.9, captureDate: nil, issues: (true, false, false))
        let action = Self.makeSyntheticAnalysis(tag: "sharp", score: 0.7, captureDate: nil)
        #expect(BestMoment.score(action, stars: 0) > BestMoment.score(motion, stars: 4))
        #expect(BestMoment.score(action, stars: 2) > BestMoment.score(action, stars: 0))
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
        expectSuggestPhotosPicksVariedBest()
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

    /// Suggest Ten Photos picks varied sharp photos from raw `"LFP1"` feature prints, keeping existing five-star
    /// photos, honouring camera stars and bursts, leaving out bad/video/rejected items, and filling gaps after rejects.
    private func expectSuggestPhotosPicksVariedBest() {
        func photo(_ name: String) -> URL { URL(fileURLWithPath: "/shoot/\(name).jpg") }
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        func makeAnalysis(
            score: Float,
            vector: [Float]? = nil,
            date: Date? = nil,
            blurry: Bool = false,
            utility: Bool = false,
            failed: Bool = false
        ) -> CullAnalysis {
            if failed { return .failed(captureDate: date, reason: "test") }
            return CullAnalysis(
                aestheticsScore: nil,
                isUtility: utility,
                sharpnessScore: blurry ? 0.15 : 0.85,
                faceSharpnessScore: nil,
                isBlurry: blurry,
                clippedHighlights: 0,
                crushedShadows: 0,
                meanLuminance: 0.5,
                isOverexposed: false,
                isUnderexposed: false,
                faces: [],
                compositeScore: score,
                featurePrintData: vector.map { CullGrouper.encodeFeaturePrint(floats: $0) },
                captureDate: date
            )
        }

        // 1. Near copies don't both get in even when they score highest.
        let copyA = photo("copyA"), copyB = photo("copyB"), scene2 = photo("scene2"), scene3 = photo("scene3")
        let nearCopyAnalyses: [URL: CullAnalysis] = [
            copyA: makeAnalysis(score: 0.95, vector: [1, 0, 0, 0], date: t0),
            copyB: makeAnalysis(score: 0.94, vector: [0.99, 0.01, 0, 0], date: t0.addingTimeInterval(120)),
            scene2: makeAnalysis(score: 0.78, vector: [0, 1, 0, 0], date: t0.addingTimeInterval(1_200)),
            scene3: makeAnalysis(score: 0.72, vector: [0, 0, 1, 0], date: t0.addingTimeInterval(2_400)),
        ]
        let nearCopyPictures = [copyA, copyB, scene2, scene3].map { PickCandidate($0) }
        #expect(CullActions.suggestChanges(nearCopyPictures, analyses: nearCopyAnalyses, count: 2) == [copyA: .pick, scene2: .pick])
        #expect(CullActions.suggestChanges(nearCopyPictures, analyses: nearCopyAnalyses, count: 10) == [copyA: .pick, scene2: .pick, scene3: .pick])

        // 2. A burst gives one photo (most camera stars, else best score); a burst with a five-star photo adds nothing.
        let burstBest = photo("burstBest"), burstStarred = photo("burstStarred"), burstOther = photo("burstOther"), solo = photo("solo")
        let burstAnalyses: [URL: CullAnalysis] = [
            burstBest: makeAnalysis(score: 0.90, vector: [1, 0, 0, 0], date: t0),
            burstStarred: makeAnalysis(score: 0.68, vector: [0, 1, 0, 0], date: t0.addingTimeInterval(1)),
            burstOther: makeAnalysis(score: 0.85, vector: [0, 0, 1, 0], date: t0.addingTimeInterval(2)),
            solo: makeAnalysis(score: 0.60, vector: [0, 0, 0, 1], date: t0.addingTimeInterval(1_200)),
        ]
        let starredBurstPictures = [
            PickCandidate(burstBest, burst: "b1"),
            PickCandidate(burstStarred, cameraStars: 3, burst: "b1"),
            PickCandidate(burstOther, burst: "b1"),
            PickCandidate(solo),
        ]
        #expect(CullActions.suggestChanges(starredBurstPictures, analyses: burstAnalyses, count: 5) == [burstStarred: .pick, solo: .pick])
        let unstarredBurstPictures = [
            PickCandidate(burstBest, burst: "b1"),
            PickCandidate(burstStarred, burst: "b1"),
            PickCandidate(burstOther, burst: "b1"),
            PickCandidate(solo),
        ]
        #expect(CullActions.suggestChanges(unstarredBurstPictures, analyses: burstAnalyses, count: 5) == [burstBest: .pick, solo: .pick])
        let settledBurstPictures = [
            PickCandidate(burstBest, burst: "b1"),
            PickCandidate(burstStarred, cameraStars: 3, burst: "b1"),
            PickCandidate(burstOther, mark: .pick, burst: "b1"),
            PickCandidate(solo),
        ]
        #expect(CullActions.suggestChanges(settledBurstPictures, analyses: burstAnalyses, count: 5) == [solo: .pick])

        // 3. A camera star wins between equals (ties without stars go by library order), and starred near copies don't crowd out distinct shots.
        let equalFirst = photo("equalFirst"), equalStarred = photo("equalStarred")
        let equalAnalyses: [URL: CullAnalysis] = [
            equalFirst: makeAnalysis(score: 0.75, vector: [1, 0, 0, 0], date: t0),
            equalStarred: makeAnalysis(score: 0.75, vector: [0, 1, 0, 0], date: t0.addingTimeInterval(1_200)),
        ]
        #expect(CullActions.suggestChanges([PickCandidate(equalFirst), PickCandidate(equalStarred, cameraStars: 1)],
                                           analyses: equalAnalyses, count: 1) == [equalStarred: .pick])
        #expect(CullActions.suggestChanges([PickCandidate(equalFirst), PickCandidate(equalStarred)],
                                           analyses: equalAnalyses, count: 1) == [equalFirst: .pick])
        let starA = photo("starA"), starCopy = photo("starCopy"), distinctPlain = photo("distinctPlain")
        let starCopyAnalyses: [URL: CullAnalysis] = [
            starA: makeAnalysis(score: 0.85, vector: [1, 0, 0, 0], date: t0),
            starCopy: makeAnalysis(score: 0.84, vector: [0.99, 0.01, 0, 0], date: t0.addingTimeInterval(120)),
            distinctPlain: makeAnalysis(score: 0.70, vector: [0, 1, 0, 0], date: t0.addingTimeInterval(1_200)),
        ]
        let starCopyPictures = [
            PickCandidate(starA, cameraStars: 4),
            PickCandidate(starCopy, cameraStars: 4),
            PickCandidate(distinctPlain),
        ]
        #expect(CullActions.suggestChanges(starCopyPictures, analyses: starCopyAnalyses, count: 2) == [starA: .pick, distinctPlain: .pick])

        // 4. Existing five stars stay, count towards the target, and repel near copies; reaching count already changes nothing.
        let existing1 = photo("existing1"), existing2 = photo("existing2"), nearExisting = photo("nearExisting"), fresh1 = photo("fresh1"), fresh2 = photo("fresh2")
        let existingAnalyses: [URL: CullAnalysis] = [
            existing1: makeAnalysis(score: 0.80, vector: [1, 0, 0, 0], date: t0),
            existing2: makeAnalysis(score: 0.80, vector: [0, 1, 0, 0], date: t0.addingTimeInterval(1_200)),
            nearExisting: makeAnalysis(score: 0.95, vector: [0.99, 0.01, 0, 0], date: t0.addingTimeInterval(120)),
            fresh1: makeAnalysis(score: 0.75, vector: [0, 0, 1, 0], date: t0.addingTimeInterval(2_400)),
            fresh2: makeAnalysis(score: 0.70, vector: [0, 0, 0, 1], date: t0.addingTimeInterval(3_600)),
        ]
        let existingPictures = [
            PickCandidate(existing1, mark: .pick),
            PickCandidate(existing2, mark: .pick),
            PickCandidate(nearExisting),
            PickCandidate(fresh1),
            PickCandidate(fresh2),
        ]
        #expect(CullActions.suggestChanges(existingPictures, analyses: existingAnalyses, count: 3) == [fresh1: .pick])
        #expect(CullActions.suggestChanges(existingPictures, analyses: existingAnalyses, count: 2).isEmpty)

        // 5. Rejected, blurry, utility, unanalysed, failed, and video items never appear; missing prints and dates are neutral.
        let goodNeutral = photo("goodNeutral")
        let rejected = photo("rejected"), blurry = photo("blurry"), utility = photo("utility")
        let unanalysed = photo("unanalysed"), failed = photo("failed")
        let video = URL(fileURLWithPath: "/shoot/clip.mp4")
        let filterAnalyses: [URL: CullAnalysis] = [
            goodNeutral: makeAnalysis(score: 0.80, vector: nil, date: nil),
            rejected: makeAnalysis(score: 0.99, vector: [1, 0, 0, 0], date: t0),
            blurry: makeAnalysis(score: 0.99, vector: [0, 1, 0, 0], date: t0, blurry: true),
            utility: makeAnalysis(score: 0.99, vector: [0, 0, 1, 0], date: t0, utility: true),
            failed: makeAnalysis(score: 0.99, vector: [0, 0, 0, 1], date: t0, failed: true),
            video: makeAnalysis(score: 0.99, vector: [0.5, 0.5, 0.5, 0.5], date: t0),
        ]
        let filterPictures = [
            PickCandidate(rejected, mark: .reject),
            PickCandidate(blurry),
            PickCandidate(utility),
            PickCandidate(unanalysed),
            PickCandidate(failed),
            PickCandidate(video),
            PickCandidate(goodNeutral),
        ]
        #expect(CullActions.suggestChanges(filterPictures, analyses: filterAnalyses, count: 10) == [goodNeutral: .pick])

        // 6. Reject one and ask again gives a different photo to fill the gap.
        let p1 = photo("p1"), p2 = photo("p2"), p3 = photo("p3"), p4 = photo("p4")
        let refillAnalyses: [URL: CullAnalysis] = [
            p1: makeAnalysis(score: 0.90, vector: [1, 0, 0, 0], date: t0),
            p2: makeAnalysis(score: 0.85, vector: [0, 1, 0, 0], date: t0.addingTimeInterval(1_200)),
            p3: makeAnalysis(score: 0.80, vector: [0, 0, 1, 0], date: t0.addingTimeInterval(2_400)),
            p4: makeAnalysis(score: 0.75, vector: [0, 0, 0, 1], date: t0.addingTimeInterval(3_600)),
        ]
        let firstRound = CullActions.suggestChanges([p1, p2, p3, p4].map { PickCandidate($0) }, analyses: refillAnalyses, count: 3)
        #expect(firstRound == [p1: .pick, p2: .pick, p3: .pick])
        let afterRejectingP2 = [
            PickCandidate(p1, mark: .pick),
            PickCandidate(p2, mark: .reject),
            PickCandidate(p3, mark: .pick),
            PickCandidate(p4),
        ]
        #expect(CullActions.suggestChanges(afterRejectingP2, analyses: refillAnalyses, count: 3) == [p4: .pick])

        // 7. Too few good photos gives fewer instead of padding with blurry or weak photos.
        let weak = photo("weak")
        let shortAnalyses: [URL: CullAnalysis] = [
            p1: refillAnalyses[p1]!,
            p2: refillAnalyses[p2]!,
            blurry: makeAnalysis(score: 0.15, vector: [0, 0, 1, 0], date: t0.addingTimeInterval(2_400), blurry: true),
            weak: makeAnalysis(score: 0.10, vector: [0, 0, 0, 1], date: t0.addingTimeInterval(3_600)),
        ]
        let shortResult = CullActions.suggestChanges([p1, p2, blurry, weak].map { PickCandidate($0) }, analyses: shortAnalyses)
        #expect(shortResult == [p1: .pick, p2: .pick])
        // A shoot in one place still gives ten: these look alike and were taken together, but none is a near copy.
        var onePlace: [URL: CullAnalysis] = [:]
        for index in 1...12 {
            var vector = [Float](repeating: 0, count: 13)
            vector[0] = 1
            vector[index] = 0.5
            onePlace[photo("place\(index)")] = makeAnalysis(score: 0.6, vector: vector, date: t0)
        }
        #expect(CullActions.suggestChanges(onePlace.keys.map { PickCandidate($0) }, analyses: onePlace).count == 10)

        // 8. Determinism: identical input returns the exact same answer twice, and featurePrintCache decodes each print once.
        let cache = CullFeaturePrintCache()
        let run1 = CullActions.suggestChanges(nearCopyPictures, analyses: nearCopyAnalyses, count: 2, featurePrints: cache)
        let run2 = CullActions.suggestChanges(nearCopyPictures, analyses: nearCopyAnalyses, count: 2, featurePrints: cache)
        let uncached = CullActions.suggestChanges(nearCopyPictures, analyses: nearCopyAnalyses, count: 2)
        #expect(run1 == run2)
        #expect(run1 == uncached)
        #expect(cache.decodeCount == 4)
    }
}
