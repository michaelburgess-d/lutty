import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

@Suite("One export, however many files", .fastTest, .timeLimit(.minutes(1)))
struct ExportRunTests {
    private func outputs(_ count: Int, folder: String = "/photos/export") -> [URL] {
        (0..<count).map { URL(fileURLWithPath: "\(folder)/file-\($0).jpg") }
    }

    @Test func aPartialFailureNamesTheFileTheReasonAndTheNextStep() {
        let report = ExportRunReport(
            outputs: outputs(18), done: 18,
            failures: [.init(file: "a.mov", reason: "The disk is full"), .init(file: "b.mov", reason: "Other")], cancelled: 0)
        #expect(report.outcome == .partly)
        #expect(report.title == "Exported 18 of 20 files")
        #expect(report.detail == "In “export”. 2 failed. The first was a.mov: The disk is full. Fix that, then choose Retry.")
    }
}
