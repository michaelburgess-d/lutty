import CoreMedia
import Foundation
import LuttyTestSupport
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
}
