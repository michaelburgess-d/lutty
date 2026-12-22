import CoreMedia
import CoreVideo
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyRecord
@testable import LuttyComposite

private func makePointerTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    return dir
}

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct RecordPointerLogTests {
    @Test func recordPlanExposesShowsCursorAndPointerLogSettings() throws {
        let dir = try makePointerTempDir("LuttyPlanCursor")
        defer { try? FileManager.default.removeItem(at: dir) }

        var settings = RecordPlanSettings(
            screen: .display(id: 1),
            showsCursor: false,
            recordPointerLog: true,
            sessionsFolder: dir,
            name: "CursorTest"
        )
        let plan = try RecordPlanner.plan(settings)
        let liveConfig = try plan.liveCaptureConfiguration()
        #expect(liveConfig.screenOptions?.showsCursor == false)
        #expect(liveConfig.pointerLogConfiguration?.fileName == "pointer.ndjson")

        // Default showsCursor is true and pointerLog off
        settings.showsCursor = true
        settings.recordPointerLog = false
        let defaultPlan = try RecordPlanner.plan(settings)
        let defaultLive = try defaultPlan.liveCaptureConfiguration()
        #expect(defaultLive.screenOptions?.showsCursor == true)
        #expect(defaultLive.pointerLogConfiguration == nil)
    }
}
