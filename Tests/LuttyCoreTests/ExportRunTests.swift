import Foundation
import Testing
@testable import LuttyCore

@Suite("One export, however many files", .fastTest, .timeLimit(.minutes(1)))
struct ExportRunTests {
    private func outputs(_ count: Int, folder: String = "/photos/export") -> [URL] {
        (0..<count).map { URL(fileURLWithPath: "\(folder)/file-\($0).jpg") }
    }

    @Test func manyFilesAreReportedOnce() {
        let report = ExportRunReport(outputs: outputs(20), done: 20, failures: [], cancelled: 0)
        #expect(report.outcome == .done)
        #expect(report.title == "Exported 20 files")
        #expect(report.detail == "In “export”.")
    }

    @Test func oneFileIsNamed() {
        let report = ExportRunReport(outputs: outputs(1), done: 1, failures: [], cancelled: 0)
        #expect(report.title == "Exported file-0.jpg")
    }

    @Test func aCoverBesideOneVideoStillNamesTheVideo() {
        let report = ExportRunReport(outputs: [URL(fileURLWithPath: "/a/clip.mp4"), URL(fileURLWithPath: "/a/clip__cover.jpg")],
                                     done: 1, failures: [], cancelled: 0)
        #expect(report.title == "Exported clip.mp4")
    }

    @Test func severalFoldersAreNotNamedAsOne() {
        let report = ExportRunReport(outputs: outputs(1) + outputs(1, folder: "/other/export"), done: 2, failures: [], cancelled: 0)
        #expect(report.folder == nil)
        #expect(report.detail.isEmpty)
        #expect(report.sentence == "Exported 2 files")
    }

    @Test func aPartialFailureNamesTheFileTheReasonAndTheNextStep() {
        let report = ExportRunReport(
            outputs: outputs(18), done: 18,
            failures: [.init(file: "a.mov", reason: "The disk is full"), .init(file: "b.mov", reason: "Other")], cancelled: 0)
        #expect(report.outcome == .partly)
        #expect(report.title == "Exported 18 of 20 files")
        #expect(report.detail == "In “export”. 2 failed. The first was a.mov: The disk is full. Fix that, then choose Retry.")
    }

    @Test func aTotalFailureIsNotCalledAnExport() {
        let one = ExportRunReport(outputs: [], done: 0, failures: [.init(file: "a.mov", reason: "No such folder.")], cancelled: 0)
        #expect(one.outcome == .failed)
        #expect(one.title == "a.mov wasn't exported")
        #expect(one.detail == "No such folder. Fix that, then choose Retry.")
        let blank = ExportRunReport(outputs: [], done: 0, failures: [.init(file: "a.mov", reason: " ")], cancelled: 0)
        #expect(blank.detail.hasPrefix("No reason was given."))
    }

    @Test func cancellingIsNotAFailure() {
        let all = ExportRunReport(outputs: [], done: 0, failures: [], cancelled: 4)
        #expect(all.outcome == .cancelled)
        #expect(all.sentence == "Export cancelled")
        let some = ExportRunReport(outputs: outputs(5), done: 5, failures: [], cancelled: 15)
        #expect(some.title == "Exported 5 of 20 files")
        #expect(some.detail == "In “export”. 15 cancelled.")
    }

    @Test func aCaptionIsCopiedOnlyWhenEveryFileSharesIt() {
        #expect(ExportRunReport.sharedCaption(["Sunset", " Sunset\n"]) == "Sunset")
        #expect(ExportRunReport.sharedCaption(["Sunset", "Sunrise"]) == nil)
        #expect(ExportRunReport.sharedCaption(["Sunset", ""]) == nil)
        #expect(ExportRunReport.sharedCaption(["", ""]) == nil)
        #expect(ExportRunReport.sharedCaption([]) == nil)
    }

    @Test func theRunningTitleCountsTheFileBeingMade() {
        #expect(ExportRunReport.runningTitle(finished: 0, total: 20, onlyFile: nil) == "Exporting 1 of 20")
        #expect(ExportRunReport.runningTitle(finished: 20, total: 20, onlyFile: nil) == "Exporting 20 of 20")
        #expect(ExportRunReport.runningTitle(finished: 0, total: 1, onlyFile: "a.mp4") == "Exporting a.mp4")
    }

    @Test func aSteadyPaceGivesATime() throws {
        var estimate = ExportTimeEstimate()
        for second in 0...20 { estimate.record(Double(second) / 100, at: Double(second)) }
        let left = try #require(estimate.remaining(at: 20))
        #expect(abs(left - 80) < 2)
        // Between reports the time still runs down.
        #expect(abs(try #require(estimate.remaining(at: 25)) - 75) < 2)
    }

    @Test func nothingIsSaidEarlyOrWhileThePaceChanges() {
        var early = ExportTimeEstimate()
        for second in 0...5 { early.record(Double(second) / 10, at: Double(second)) }
        #expect(early.remaining(at: 5) == nil)

        var slow = ExportTimeEstimate()
        for second in 0...20 { slow.record(Double(second) / 1000, at: Double(second)) }
        #expect(slow.remaining(at: 20) == nil)

        // Twenty quick photos, then a long video.
        var mixed = ExportTimeEstimate()
        for second in 0...10 { mixed.record(Double(second) * 0.08, at: Double(second)) }
        for second in 11...30 { mixed.record(0.8 + Double(second - 10) * 0.001, at: Double(second)) }
        #expect(mixed.remaining(at: 30) == nil)
    }

    @Test func addingWorkStartsAgain() {
        var estimate = ExportTimeEstimate()
        for second in 0...20 { estimate.record(Double(second) / 100, at: Double(second)) }
        estimate.record(0.1, at: 21)
        #expect(estimate.remaining(at: 21) == nil)
    }

    @Test func timesAreRounded() {
        #expect(ExportTimeEstimate.text(10) == "less than a minute left")
        #expect(ExportTimeEstimate.text(50) == "about 1 min left")
        #expect(ExportTimeEstimate.text(185) == "about 3 min left")
        #expect(ExportTimeEstimate.text(3600) == "about 1 hr left")
        #expect(ExportTimeEstimate.text(4270) == "about 1 hr 10 min left")
    }
}
