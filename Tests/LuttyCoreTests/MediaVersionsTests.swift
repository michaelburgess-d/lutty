import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaVersionsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func toleranceIncludesTheBoundaryAndSeparatesShorterClips() throws {
        let stack = try #require(stacks([
            clip("/long.mov", duration: 0.4),
            clip("/edge.mov", duration: 0.3),
            clip("/outside.mov", duration: 0.2999),
        ]).first)

        #expect(stack.keeper == "/edge.mov")
        #expect(stack.evidence == .metadataOnly)
        #expect(stack.members.map(\.file) == ["/long.mov", "/outside.mov"])
        #expect(stack.members.map(\.relation) == [.duplicateCandidate, .trimCandidate])
    }

    @Test func keeperUsesEarliestCreationOnlyWithinTheLongestCohort() throws {
        let stack = try #require(stacks([
            clip("/longest.mov", duration: 10, created: start),
            clip("/keeper.mov", duration: 9.95, created: start.addingTimeInterval(-1)),
            clip("/outside-cohort.mov", duration: 9.88, created: start.addingTimeInterval(-2)),
            clip("/short-a.mov", duration: 4, created: start.addingTimeInterval(-3)),
            clip("/short-b.mov", duration: 4, created: start.addingTimeInterval(-4)),
        ]).first)

        #expect(stack.keeper == "/keeper.mov")
        #expect(stack.members.map(\.file) == ["/longest.mov", "/outside-cohort.mov", "/short-a.mov", "/short-b.mov"])
        #expect(stack.members.map(\.relation) == [.duplicateCandidate, .trimCandidate, .trimCandidate, .trimCandidate])
    }

    @Test func captureIdentityUsesUTCSecondsAcrossStoredOffsets() throws {
        let west = try #require(MediaMetadataReader.quickTimeCaptureDate("2000-12-31T15:59:59.1-08:00"))
        let east = try #require(MediaMetadataReader.quickTimeCaptureDate("2001-01-01T04:59:59.9+05:00"))
        let nextSecond = try #require(MediaMetadataReader.quickTimeCaptureDate("2001-01-01T00:00:00Z"))
        let sameWallTime = try #require(MediaMetadataReader.quickTimeCaptureDate("2000-12-31T15:59:59.1+05:00"))
        let result = stacks([
            clip("/west.mov") {
                $0.captureDate = west.date
                $0.utcOffsetSeconds = west.offset
            },
            clip("/east.mov") {
                $0.captureDate = east.date
                $0.utcOffsetSeconds = east.offset
            },
            clip("/next.mov") {
                $0.captureDate = nextSecond.date
                $0.utcOffsetSeconds = nextSecond.offset
            },
            clip("/wall.mov") {
                $0.captureDate = sameWallTime.date
                $0.utcOffsetSeconds = sameWallTime.offset
            },
        ])

        #expect(result.count == 1)
        #expect(result.first?.keeper == "/east.mov")
        #expect(result.first?.members.map(\.file) == ["/west.mov"])
    }

    @Test func requiresUsableVideoCaptureCameraAndDurationFacts() throws {
        let result = stacks([
            clip("/known-a.mov"),
            clip("/known-b.mov"),
            clip("/still.jpg"),
            clip("/unknown.bin"),
            clip("/no-capture.mov", created: start) { $0.captureDate = nil },
            clip("/nonfinite-capture.mov") { $0.captureDate = Date(timeIntervalSinceReferenceDate: .infinity) },
            clip("/assumed-zone.mov") { $0.captureTimeAssumesLocalZone = true },
            clip("/no-make.mov") { $0.make = nil },
            clip("/blank-model.mov") { $0.model = " \n " },
            clip("/unknown-model.mov") { $0.model = "Unknown" },
            clip("/other-make.mov") { $0.make = "Different" },
            clip("/other-model.mov") { $0.model = "Different" },
            clip("/no-duration.mov", duration: nil),
            clip("/nan-duration.mov", duration: .nan),
            clip("/infinite-duration.mov", duration: .infinity),
            clip("/zero-duration.mov", duration: 0),
            clip("/negative-duration.mov", duration: -1),
        ])

        #expect(result.count == 1)
        let stack = try #require(result.first)
        #expect(stack.keeper == "/known-a.mov")
        #expect(stack.members.map(\.file) == ["/known-b.mov"])
    }

    @Test func equalDurationAndCreationUsePathWithUnknownCreationLast() throws {
        let entries = [
            clip("/a-missing.mov"),
            clip("/b-invalid.mov", created: Date(timeIntervalSinceReferenceDate: .infinity)),
            clip("/d-known.mov", created: start),
            clip("/c-known.mov", created: start),
            clip("/z-other-camera.mov") { $0.model = "Different" },
            clip("/y-other-camera.mov") { $0.model = "Different" },
            clip("/b-earlier.mov") { $0.captureDate = start.addingTimeInterval(-1) },
            clip("/a-earlier.mov") { $0.captureDate = start.addingTimeInterval(-1) },
        ]
        let result = stacks(entries)

        #expect(result == stacks(Array(entries.reversed())))
        #expect(result.map(\.keeper) == ["/a-earlier.mov", "/c-known.mov", "/y-other-camera.mov"])
        let sameCamera = try #require(result.first { $0.keeper == "/c-known.mov" })
        #expect(sameCamera.members.map(\.file) == ["/a-missing.mov", "/b-invalid.mov", "/d-known.mov"])
        #expect(sameCamera.members.allSatisfy { $0.relation == .duplicateCandidate })
    }

    @Test func confirmedStackRoundTripsThroughCodable() throws {
        let stack = MediaVersions.Stack(
            keeper: "/keeper.mov",
            members: [
                MediaVersions.Member(
                    file: "/dup.mov",
                    relation: .duplicate,
                    range: nil,
                    evidence: .audioEnvelopeAndFrames,
                    audioCorrelation: 0.98,
                    frameMeanDiff: 1.5
                ),
                MediaVersions.Member(
                    file: "/trim.mov",
                    relation: .trim,
                    range: MediaVersions.ConfirmedRange(start: 4.5, end: 12.25),
                    evidence: .shazamAndFrames,
                    audioCorrelation: 0.95,
                    frameMeanDiff: 2.1
                ),
            ],
            evidence: .shazamAndFrames
        )
        let data = try JSONEncoder().encode(stack)
        let decoded = try JSONDecoder().decode(MediaVersions.Stack.self, from: data)
        #expect(decoded == stack)
        #expect(decoded.members[0].isConfirmedDuplicate)
        #expect(decoded.members[1].isConfirmedTrim)
    }

    private func clip(_ path: String, duration: Double? = 10, created: Date? = nil,
                      update: (inout MediaMetadata) -> Void = { _ in }) -> (URL, MediaMetadata) {
        var facts = MediaMetadata()
        facts.captureDate = start
        facts.fileCreationDate = created
        facts.make = "Example"
        facts.model = "Camera"
        facts.duration = duration
        update(&facts)
        return (URL(fileURLWithPath: path), facts)
    }

    private func stacks(_ clips: [(URL, MediaMetadata)]) -> [MediaVersions.Stack] {
        MediaVersions.candidates(Dictionary(uniqueKeysWithValues: clips))
    }
}
