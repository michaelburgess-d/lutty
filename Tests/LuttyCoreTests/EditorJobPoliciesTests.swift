import CoreImage
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// Policies behind native editor jobs: which export rows are kept, and what an export plan depends on.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditorJobPoliciesTests {
    @Test func exportHistoryKeepsActiveRowsAndLeftFilesAndBoundsTheRest() {
        typealias Row = ExportHistoryRetention.Row
        // Oldest first: an active row, three failures that left files, then 100 finished rows and one waiting row.
        var rows = [Row(active: true)]
        rows += Array(repeating: Row(active: false, leftFile: true), count: 3)
        rows += Array(repeating: Row(active: false), count: 100)
        rows.append(Row(active: true))
        let kept = ExportHistoryRetention.retained(rows)

        #expect(kept == kept.sorted())
        #expect(kept.contains(0) && kept.contains(rows.count - 1))
        #expect(kept.filter { rows[$0].leftFile }.count == 3)
        let finished = kept.filter { !rows[$0].active && !rows[$0].leftFile }
        #expect(finished.count == ExportHistoryRetention.finishedLimit)
        // The newest finished rows stay.
        #expect(finished.first == rows.count - 1 - ExportHistoryRetention.finishedLimit)

        // Left files have their own bound.
        let many = Array(repeating: Row(active: false, leftFile: true), count: 100)
        #expect(ExportHistoryRetention.retained(many).count == ExportHistoryRetention.leftFileLimit)
        #expect(ExportHistoryRetention.retained(many).last == 99)
        // Nothing to trim.
        #expect(ExportHistoryRetention.retained([Row(active: false)]) == [0])
    }

    /// The app keeps a plan until its inputs change, so they must cover everything planning reads.
    @Test func planInputsTrackEverythingPlanningReads() async throws {
        var grade = Grade()
        let base = ProductionExport.PlanInputs(grade)
        grade.audio.removed = true
        #expect(ProductionExport.PlanInputs(grade) != base)
        grade.audio.removed = false
        grade.input = .appleLog
        #expect(ProductionExport.PlanInputs(grade) != base)
        grade.input = base.input
        #expect(ProductionExport.PlanInputs(grade) == base)
        // Look and strength do not change the plan.
        grade.strength = 0.25
        grade.look = Cube(stock: .warm)
        #expect(ProductionExport.PlanInputs(grade) == base)
        // The reduced grade carries the same inputs.
        grade.crop = .square
        grade.audio.removed = true
        let reduced = ProductionExport.PlanInputs(grade).grade
        #expect(ProductionExport.PlanInputs(reduced) == ProductionExport.PlanInputs(grade))

        // It also gives the same plan for a real picture.
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyPlanInputs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.jpg")
        try writePicture(makePicture(width: 64, height: 36) { _, _ in (51, 128, 204) }, to: source)
        var plans: [Data] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for grade in [grade, reduced] {
            let plan = try await ProductionExport.plan(
                source: source, grade: grade, destination: directory.appending(path: "plan.jpg"),
                preset: "instagram-feed", aspect: "keep")
            plans.append(try encoder.encode(plan))
        }
        #expect(plans[0] == plans[1])
    }
}
