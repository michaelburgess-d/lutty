import CoreMedia
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaVersionBrowsingTests {
    private let keeperURL = URL(fileURLWithPath: "/shoot/IMG_01.MOV")
    private let dupURL = URL(fileURLWithPath: "/shoot/IMG_01_copy.MOV")
    private let trimURL = URL(fileURLWithPath: "/shoot/IMG_01_trim.MOV")
    private let soloURL = URL(fileURLWithPath: "/shoot/IMG_02.MOV")
    private let shortURL = URL(fileURLWithPath: "/shoot/IMG_03_short.MOV")

    private var confirmedStack: MediaVersions.Stack {
        MediaVersions.Stack(
            keeper: keeperURL.path,
            members: [
                MediaVersions.Member(
                    file: dupURL.path,
                    relation: .duplicate,
                    range: nil,
                    evidence: .audioEnvelopeAndFrames,
                    audioCorrelation: 0.99,
                    frameMeanDiff: 1.2
                ),
                MediaVersions.Member(
                    file: trimURL.path,
                    relation: .trim,
                    range: MediaVersions.ConfirmedRange(start: 8, end: 45),
                    evidence: .shazamAndFrames,
                    audioCorrelation: 0.96,
                    frameMeanDiff: 2.5
                ),
            ],
            evidence: .shazamAndFrames
        )
    }

    @Test func tilesGatherCollapsedAndExpandedStacksAndFallbackWhenKeeperHidden() {
        let order = [soloURL, dupURL, keeperURL, trimURL]
        let key = MediaVersions.stackKey(confirmedStack)

        let collapsed = MediaVersions.tiles(order: order, stacks: [confirmedStack], stacksEnabled: true, expanded: [])
        #expect(collapsed.map(\.url) == [soloURL, keeperURL])
        #expect(collapsed[0].isStackHead == false && collapsed[0].stackKey == nil)
        #expect(collapsed[1].isStackHead == true && collapsed[1].memberCount == 3 && collapsed[1].isExpanded == false)
        #expect(collapsed[1].isKeeper == true && collapsed[1].stackKey == key)

        let expanded = MediaVersions.tiles(order: order, stacks: [confirmedStack], stacksEnabled: true, expanded: [key])
        #expect(expanded.map(\.url) == [soloURL, keeperURL, dupURL, trimURL])
        #expect(expanded[1].isStackHead == true && expanded[1].isExpanded == true)
        #expect(expanded[2].isStackHead == false && expanded[2].member?.relation == .duplicate)
        #expect(expanded[3].isStackHead == false && expanded[3].member?.relation == .trim)

        // When keeper is filtered out, first visible member becomes head.
        let hiddenKeeper = MediaVersions.tiles(order: [dupURL, trimURL], stacks: [confirmedStack], stacksEnabled: true, expanded: [])
        #expect(hiddenKeeper.map(\.url) == [dupURL])
        #expect(hiddenKeeper[0].isStackHead == true && hiddenKeeper[0].memberCount == 2 && hiddenKeeper[0].isKeeper == false)

        // Single visible member renders as a plain tile.
        let singleVisible = MediaVersions.tiles(order: [soloURL, trimURL], stacks: [confirmedStack], stacksEnabled: true, expanded: [])
        #expect(singleVisible.count == 2)
        #expect(singleVisible[1].isStackHead == false && singleVisible[1].memberCount == 1)

        // Stacks disabled renders flat list while keeping member metadata.
        let flat = MediaVersions.tiles(order: order, stacks: [confirmedStack], stacksEnabled: false, expanded: [])
        #expect(flat.map(\.url) == order)
        #expect(flat.allSatisfy { !$0.isStackHead })
        #expect(flat[1].member?.relation == .duplicate)
    }

    @Test func badgeTextAndStackSummaryFormatting() {
        #expect(MediaVersions.memberBadgeText(.init(file: "/a.mov", relation: .duplicate)) == "Dup")
        #expect(MediaVersions.memberBadgeText(.init(file: "/a.mov", relation: .duplicateCandidate)) == "Dup?")
        #expect(MediaVersions.memberBadgeText(.init(file: "/a.mov", relation: .trimCandidate)) == "Trim?")
        #expect(
            MediaVersions.memberBadgeText(
                .init(file: "/a.mov", relation: .trim, range: .init(start: 8, end: 45))
            ) == "Trim 0:08–0:45"
        )
        #expect(
            MediaVersions.formatTimeRange(.init(start: 3723, end: 3910)) == "1:02:03–1:05:10"
        )

        let summary = MediaVersions.stackSummary(
            count: 3,
            keeperTitle: "IMG_01",
            mark: .pick,
            confirmedTrims: 1,
            duplicates: 1
        )
        #expect(summary == "Version stack of 3 for IMG_01, 1 duplicate, 1 confirmed trim, picked")
    }

    @Test func flaggedURLsAndMarkActionHelpersRespectConfirmationAndExistingMarks() {
        var shortMeta = MediaMetadata()
        shortMeta.duration = 0.5
        let catalog = [shortURL: shortMeta]

        let blurryAnalysis = CullAnalysis(
            sharpnessScore: 0.1,
            isBlurry: true,
            clippedHighlights: 0,
            crushedShadows: 0,
            meanLuminance: 0.5,
            isOverexposed: false,
            isUnderexposed: false,
            compositeScore: 0.2
        )
        let failedAnalysis = CullAnalysis.failed(reason: "decode error")
        let cullAnalyses: [URL: CullAnalysis] = [
            soloURL: blurryAnalysis,
            keeperURL: failedAnalysis,
        ]

        // Stack with confirmed duplicate + unconfirmed duplicate candidate that failed confirmation.
        let unconfirmedDupURL = URL(fileURLWithPath: "/shoot/IMG_01_false_dup.MOV")
        let mixedStack = MediaVersions.Stack(
            keeper: keeperURL.path,
            members: [
                MediaVersions.Member(file: dupURL.path, relation: .duplicate, evidence: .audioEnvelopeAndFrames),
                MediaVersions.Member(file: unconfirmedDupURL.path, relation: .duplicateCandidate, evidence: .metadataOnly),
            ],
            evidence: .audioEnvelopeAndFrames
        )

        let urls = [keeperURL, dupURL, unconfirmedDupURL, shortURL, soloURL]
        #expect(
            MediaVersions.flaggedURLs(in: urls, catalog: catalog, stacks: [mixedStack], cullAnalyses: cullAnalyses, category: .duplicates)
                == [dupURL]
        )
        #expect(
            MediaVersions.flaggedURLs(in: urls, catalog: catalog, stacks: [mixedStack], cullAnalyses: cullAnalyses, category: .tooShort)
                == [shortURL]
        )
        #expect(
            MediaVersions.flaggedURLs(in: urls, catalog: catalog, stacks: [mixedStack], cullAnalyses: cullAnalyses, category: .accidental)
                == [soloURL]
        )
        #expect(
            MediaVersions.flaggedURLs(in: urls, catalog: catalog, stacks: [mixedStack], cullAnalyses: cullAnalyses, category: .all)
                == [dupURL, shortURL, soloURL]
        )

        // Unconfirmed metadata-only stack still flags duplicateCandidate.
        let metadataOnlyStack = MediaVersions.Stack(
            keeper: keeperURL.path,
            members: [MediaVersions.Member(file: unconfirmedDupURL.path, relation: .duplicateCandidate)],
            evidence: .metadataOnly
        )
        #expect(
            MediaVersions.flaggedURLs(in: urls, catalog: [:], stacks: [metadataOnlyStack], cullAnalyses: [:], category: .duplicates)
                == [unconfirmedDupURL]
        )

        // Mark helpers never overwrite existing marks unless overwrite == true.
        let existing: [URL: MediaMark] = [dupURL: .pick]
        let noOverwrite = MediaVersions.rejectFlaggedChanges(
            in: urls,
            catalog: catalog,
            stacks: [mixedStack],
            cullAnalyses: cullAnalyses,
            category: .all,
            existingMarks: { existing[$0] ?? .unmarked },
            overwrite: false
        )
        #expect(noOverwrite == [shortURL: .reject, soloURL: .reject])

        let withOverwrite = MediaVersions.rejectFlaggedChanges(
            in: urls,
            catalog: catalog,
            stacks: [mixedStack],
            cullAnalyses: cullAnalyses,
            category: .all,
            existingMarks: { existing[$0] ?? .unmarked },
            overwrite: true
        )
        #expect(withOverwrite == [dupURL: .reject, shortURL: .reject, soloURL: .reject])

        #expect(MediaVersions.pickKeeperChanges(stack: confirmedStack, existingMarks: { _ in .unmarked }) == [keeperURL: .pick])
        #expect(MediaVersions.pickKeeperChanges(stack: confirmedStack, existingMarks: { _ in .pick }).isEmpty)

        #expect(
            MediaVersions.rejectDuplicatesChanges(stack: confirmedStack, existingMarks: { existing[$0] ?? .unmarked }, overwrite: false)
                .isEmpty
        )
        #expect(
            MediaVersions.rejectDuplicatesChanges(stack: confirmedStack, existingMarks: { existing[$0] ?? .unmarked }, overwrite: true)
                == [dupURL: .reject]
        )
        #expect(
            MediaVersions.rejectOthersChanges(stack: confirmedStack, keeping: trimURL, existingMarks: { existing[$0] ?? .unmarked }, overwrite: false)
                == [keeperURL: .reject]
        )
    }

    @Test func trimMomentClampsAndDeduplicates() throws {
        let member = MediaVersions.Member(
            file: "/shoot/HighlightClip.MOV",
            relation: .trim,
            range: .init(start: 2.0, end: 12.0),
            evidence: .audioEnvelopeAndFrames
        )
        let keeperDuration = CMTime(seconds: 10.0, preferredTimescale: 600)
        let moment = try #require(try MediaVersions.trimMoment(for: member, keeperDuration: keeperDuration))

        #expect(moment.origin == .trim)
        #expect(moment.reasons == [.trim])
        #expect(moment.state == .kept)
        #expect(moment.score == 1.0)
        #expect(moment.label == "HighlightClip")
        #expect(abs(moment.sourceStart.seconds - 2.0) < 0.01)
        #expect(abs(moment.sourceEnd.seconds - 10.0) < 0.01)

        var clipMoments = ClipMoments()
        try clipMoments.upsert(moment)

        // Nearby trim moment within 0.25 s counts as a duplicate.
        let near = try Moment(
            sourceTime: CMTime(seconds: 2.1, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 2.1, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 9.9, preferredTimescale: 600),
            origin: .trim,
            score: 1.0,
            reasons: [.trim],
            state: .kept
        )
        #expect(MediaVersions.hasMatchingTrimMoment(near, in: clipMoments))

        // Dismissed moment does not block adding a fresh trim moment.
        var dismissed = moment
        dismissed.state = .dismissed
        var dismissedMoments = ClipMoments()
        try dismissedMoments.upsert(dismissed)
        #expect(!MediaVersions.hasMatchingTrimMoment(near, in: dismissedMoments))

        // Unconfirmed trimCandidate produces nil.
        let candidate = MediaVersions.Member(file: "/shoot/Unconfirmed.MOV", relation: .trimCandidate, range: .init(start: 1, end: 3))
        #expect(try MediaVersions.trimMoment(for: candidate, keeperDuration: keeperDuration) == nil)
    }

    @Test func correlateEnvelopesLocatesModulatedExcerptAndRejectsSilenceOrFlatTone() throws {
        // 100 bins = 5.0 s at 50 ms/bin with distinctive peaks.
        let binDuration = 0.05
        var reference = [Float](repeating: 0.01, count: 100)
        for i in 0..<100 {
            let t = Double(i)
            reference[i] = Float(0.05 + 0.35 * pow(sin(t * 0.23), 2) + 0.25 * pow(cos(t * 0.61), 4))
        }
        // Excerpt starting at bin 34 (1.70 s), length 26 bins (1.30 s), scaled by 0.7 (volume change).
        let excerpt = reference[34..<60].map { $0 * 0.7 }
        let match = try #require(
            MediaVersionLocator.correlateEnvelopes(reference: reference, excerpt: excerpt, binDuration: binDuration)
        )
        #expect(match.correlation > 0.99)
        #expect(abs(match.offsetSeconds - 1.70) < 0.05)

        // Silent excerpt returns nil.
        let silence = [Float](repeating: 0.0001, count: 20)
        #expect(MediaVersionLocator.correlateEnvelopes(reference: reference, excerpt: silence, binDuration: binDuration) == nil)

        // Constant non-silent tone returns nil (zero variance).
        let flat = [Float](repeating: 0.25, count: 20)
        #expect(MediaVersionLocator.correlateEnvelopes(reference: reference, excerpt: flat, binDuration: binDuration) == nil)

        // Zero-lag correlation tolerates 1-bin shift (50 ms AAC priming).
        let shifted = [Float(0.01)] + Array(reference.dropLast())
        let zeroLag = try #require(MediaVersionLocator.zeroLagCorrelation(reference: reference, excerpt: shifted))
        #expect(zeroLag > 0.98)
    }

    @Test func correlateEnvelopesAndZeroLagRejectNonFiniteAndGuardSkippedParabolicNeighbors() throws {
        let valid: [Float] = [0.05, 0.20, 0.55, 0.15, 0.40, 0.10, 0.60, 0.25]

        // NaN and Inf in reference or excerpt must return nil cleanly.
        for bad in [Float.nan, Float.infinity, -Float.infinity] {
            var badRef = valid + valid
            badRef[3] = bad
            var badExc = valid
            badExc[2] = bad
            #expect(MediaVersionLocator.correlateEnvelopes(reference: badRef, excerpt: valid) == nil)
            #expect(MediaVersionLocator.correlateEnvelopes(reference: valid + valid, excerpt: badExc) == nil)
            #expect(MediaVersionLocator.zeroLagCorrelation(reference: badRef, excerpt: valid) == nil)
            #expect(MediaVersionLocator.zeroLagCorrelation(reference: valid, excerpt: badExc) == nil)
        }

        // Construct a reference where lag 5 is an exact match while lag 4 is silent/flat so
        // `correlations[bestLag - 1]` is nil (skipped). Parabolic refinement must NOT run using
        // a bogus sentinel value and must preserve the exact lag 5 offset.
        let binDuration = 0.05
        let stepExcerpt: [Float] = [0.0, 0.0, 0.0, 0.40]
        // Lag 4 (indices 4..7): [0, 0, 0, 0] -> rms = 0 -> skipped (correlations[4] == nil).
        // Lag 5 (indices 5..8): [0, 0, 0, 0.40] -> exact match (corr = 1.0).
        // Lag 6 (indices 6..9): [0, 0, 0.40, 0.10] -> valid window with lower correlation.
        let sparseRef: [Float] = [0, 0, 0, 0, 0, 0, 0, 0, 0.40, 0.10, 0, 0, 0, 0]
        let match = try #require(
            MediaVersionLocator.correlateEnvelopes(reference: sparseRef, excerpt: stepExcerpt, binDuration: binDuration)
        )
        #expect(match.correlation > 0.999)
        // Without the nil-neighbor guard, y0 = -1.0 would pull refinedLag significantly away from 5.0.
        #expect(abs(match.offsetSeconds - 5.0 * binDuration) < 1e-9)
    }

    @Test func advanceTargetNavigatesCollapsedAndExpandedVersionStacks() {
        let key = MediaVersions.stackKey(confirmedStack)
        let order = [soloURL, keeperURL, dupURL, trimURL, shortURL]

        // Collapsed: visible tiles are [soloURL, keeperURL (head of 3), shortURL].
        let collapsed = MediaVersions.tiles(order: order, stacks: [confirmedStack], stacksEnabled: true, expanded: [])
        #expect(collapsed.map(\.url) == [soloURL, keeperURL, shortURL])
        #expect(MediaVersions.advanceTarget(from: soloURL, tiles: collapsed, stacks: [confirmedStack], step: 1) == keeperURL)
        #expect(MediaVersions.advanceTarget(from: keeperURL, tiles: collapsed, stacks: [confirmedStack], step: 1) == shortURL)
        #expect(MediaVersions.advanceTarget(from: shortURL, tiles: collapsed, stacks: [confirmedStack], step: 1) == nil)
        #expect(MediaVersions.advanceTarget(from: soloURL, tiles: collapsed, stacks: [confirmedStack], step: -1) == nil)

        // Stepping from a hidden collapsed member moves relative to its stack head (never stepping into hidden siblings).
        #expect(MediaVersions.advanceTarget(from: dupURL, tiles: collapsed, stacks: [confirmedStack], step: 1) == shortURL)
        #expect(MediaVersions.advanceTarget(from: trimURL, tiles: collapsed, stacks: [confirmedStack], step: -1) == soloURL)

        // Expanded: visible tiles are [soloURL, keeperURL, dupURL, trimURL, shortURL].
        let expanded = MediaVersions.tiles(order: order, stacks: [confirmedStack], stacksEnabled: true, expanded: [key])
        #expect(expanded.map(\.url) == [soloURL, keeperURL, dupURL, trimURL, shortURL])
        #expect(MediaVersions.advanceTarget(from: keeperURL, tiles: expanded, stacks: [confirmedStack], step: 1) == dupURL)
        #expect(MediaVersions.advanceTarget(from: dupURL, tiles: expanded, stacks: [confirmedStack], step: 1) == trimURL)
        #expect(MediaVersions.advanceTarget(from: trimURL, tiles: expanded, stacks: [confirmedStack], step: 1) == shortURL)
        #expect(MediaVersions.advanceTarget(from: dupURL, tiles: expanded, stacks: [confirmedStack], step: -1) == keeperURL)

        // Unknown URL returns nil.
        let unknown = URL(fileURLWithPath: "/shoot/unknown.MOV")
        #expect(MediaVersions.advanceTarget(from: unknown, tiles: collapsed, stacks: [confirmedStack], step: 1) == nil)
    }

    @Test func quickLookOriginalShortcutDefaultsAndMigrationGuard() throws {
        let profile = ShortcutProfile()
        #expect(profile.validationProblems().isEmpty)
        #expect(ShortcutAction.quickLookOriginal.title == "Quick Look Original")
        #expect(ShortcutAction.quickLookOriginal.group == .media)
        #expect(ShortcutAction.quickLookOriginal.scope == .asset)
        #expect(ShortcutAction.quickLookOriginal.defaults == [ShortcutChord("y", .command)])
        #expect(profile.conflicts(for: ShortcutChord("y", .command), assigning: .quickLookOriginal).isEmpty)

        // Saved profile that already bound ⌘Y to another action keeps its binding.
        var previous = ShortcutProfile()
        previous.set(ShortcutChord("y", .command), for: .enhance)
        let migrated = try JSONDecoder().decode(ShortcutProfile.self, from: JSONEncoder().encode(previous))
        #expect(migrated.validationProblems().isEmpty)
        #expect(migrated.bindings(for: .enhance) == [ShortcutChord("y", .command)])
        #expect(migrated.bindings(for: .quickLookOriginal).isEmpty)
    }
}
