import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MediaVersionsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func sameShotStacksUnderItsLongestEarliestFile() throws {
        /// `clip`, with the capture time as a camera writes it.
        func captured(_ path: String, _ time: String) throws -> (URL, MediaMetadata) {
            let capture = try #require(MediaMetadataReader.quickTimeCaptureDate(time))
            return clip(path) {
                $0.captureDate = capture.date
                $0.utcOffsetSeconds = capture.offset
            }
        }
        // Each stack is its keeper, then its members: "same" for a likely copy and "part" for a likely trim.
        let cases: [(name: String, clips: [(URL, MediaMetadata)], stacks: [[String]])] = try [
            ("up to 0.1 s shorter counts as the same length", [
                clip("/long.mov", duration: 0.4), clip("/edge.mov", duration: 0.3), clip("/outside.mov", duration: 0.2999),
            ], [["/edge.mov", "same /long.mov", "part /outside.mov"]]),
            ("the earliest file wins, but only among the longest", [
                clip("/longest.mov", created: start),
                clip("/keeper.mov", duration: 9.95, created: start.addingTimeInterval(-1)),
                clip("/shorter.mov", duration: 9.88, created: start.addingTimeInterval(-2)),
                clip("/short-a.mov", duration: 4, created: start.addingTimeInterval(-3)),
                clip("/short-b.mov", duration: 4, created: start.addingTimeInterval(-4)),
            ], [["/keeper.mov", "same /longest.mov", "part /shorter.mov", "part /short-a.mov", "part /short-b.mov"]]),
            ("equal files go by path, those without a creation date last", [
                clip("/a-missing.mov"),
                clip("/b-invalid.mov", created: Date(timeIntervalSinceReferenceDate: .infinity)),
                clip("/d-known.mov", created: start),
                clip("/c-known.mov", created: start),
            ], [["/c-known.mov", "same /a-missing.mov", "same /b-invalid.mov", "same /d-known.mov"]]),
            ("each second and camera has its own stack", [
                clip("/b-camera.mov"), clip("/c-camera.mov"),
                clip("/y-other-camera.mov") { $0.model = "Different" },
                clip("/z-other-camera.mov") { $0.model = "Different" },
                clip("/a-earlier.mov") { $0.captureDate = start.addingTimeInterval(-1) },
                clip("/b-earlier.mov") { $0.captureDate = start.addingTimeInterval(-1) },
            ], [["/a-earlier.mov", "same /b-earlier.mov"], ["/b-camera.mov", "same /c-camera.mov"],
                ["/y-other-camera.mov", "same /z-other-camera.mov"]]),
            ("one moment in two time zones is the same second", [
                captured("/west.mov", "2000-12-31T15:59:59.1-08:00"),
                captured("/east.mov", "2001-01-01T04:59:59.9+05:00"),
                captured("/next-second.mov", "2001-01-01T00:00:00Z"),
                captured("/same-clock-time.mov", "2000-12-31T15:59:59.1+05:00"),
            ], [["/east.mov", "same /west.mov"]]),
            ("a file is left out unless its facts are known", [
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
                clip("/no-duration.mov", duration: nil),
                clip("/nan-duration.mov", duration: .nan),
                clip("/infinite-duration.mov", duration: .infinity),
                clip("/zero-duration.mov", duration: 0),
                clip("/negative-duration.mov", duration: -1),
            ], [["/known-a.mov", "same /known-b.mov"]]),
        ]
        for item in cases {
            for clips in [item.clips, item.clips.reversed()] {
                let stacks = MediaVersions.candidates(Dictionary(uniqueKeysWithValues: clips))
                #expect(stacks.map { stack in
                    [stack.keeper] + stack.members.map { ($0.relation == .duplicateCandidate ? "same " : "part ") + $0.file }
                } == item.stacks, "\(item.name)")
                #expect(stacks.allSatisfy { $0.evidence == .metadataOnly }, "\(item.name)")
            }
        }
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
}
