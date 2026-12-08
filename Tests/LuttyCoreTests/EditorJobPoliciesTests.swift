import CoreImage
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LuttyCore

/// Policies behind native editor jobs: Unify draft autoplay, the Undo target per tab, export queue retention,
/// timeline read retries, GPU failure redraws and the export plan's identity.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct EditorJobPoliciesTests {
    private struct ReadFailure: Error {}

    // MARK: Unify draft autoplay

    @Test func draftAutoplayIsWithdrawnByPauseOrLeaving() {
        let first = UUID()
        var autoplay = PendingAutoplay()
        autoplay.request(first)
        autoplay.withdraw()
        // The draft finishes after the user left Unify: it is ready but does not play.
        let afterWithdrawal = autoplay.consume(first)
        #expect(!afterWithdrawal)

        let second = UUID()
        autoplay.request(second)
        // A job replaced by a newer request never plays.
        let replacedRequest = autoplay.consume(first)
        #expect(!replacedRequest)
        let currentRequest = autoplay.consume(second)
        #expect(currentRequest)
        // The intent is used once.
        let alreadyConsumed = autoplay.consume(second)
        #expect(!alreadyConsumed)
    }

    // MARK: Undo target

    @Test func undoFollowsTheReelOnUnifyAndEditsEverywhereElse() throws {
        for page in WorkspaceSurface.allPages {
            let surface = try #require(WorkspaceSurface(page: page))
            #expect(surface.historyDocument == (page == "unify" ? .reel : .edits), "\(page)")
        }
    }

    // MARK: Export queue retention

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

    // MARK: Timeline read retry

    @MainActor @Test func failedLoadIsRetriedAndSuccessIsShared() async throws {
        let load = SharedAsyncLoad<Int>()
        let attempts = Counter()
        let loader: @Sendable () async throws -> Int = {
            let attempt = await attempts.next()
            if attempt == 1 { throw ReadFailure() }
            return 42
        }
        await #expect(throws: ReadFailure.self) { try await load.value(loader) }
        #expect(!load.isLoaded)
        #expect(try await load.value(loader) == 42)
        #expect(try await load.value(loader) == 42)
        #expect(await attempts.count == 2)
    }

    @MainActor @Test func staleFailureDoesNotClearANewerLoad() async throws {
        let load = SharedAsyncLoad<Int>()
        let stale = Task { @MainActor in
            try await load.value {
                try await Task.sleep(for: .milliseconds(250))
                return 1
            }
        }
        while !load.isLoaded { await Task.yield() }
        load.reset()
        #expect(try await load.value { 2 } == 2)
        await #expect(throws: CancellationError.self) { try await stale.value }
        #expect(load.isLoaded)
        #expect(try await load.value { 3 } == 2)
    }

    // MARK: GPU failure redraws

    @Test func gpuFailuresRedrawOnlyTheLatestFrameABoundedNumberOfTimes() {
        var retries = RenderFailureRetries()
        // A failure of a frame that a newer one replaced does nothing and does not count.
        let staleFailure = retries.failed(isLatest: false)
        #expect(!staleFailure)
        for _ in 0..<RenderFailureRetries.limit {
            let shouldRedraw = retries.failed(isLatest: true)
            #expect(shouldRedraw)
        }
        // A frame that keeps failing is not polled.
        let afterLimit = retries.failed(isLatest: true)
        #expect(!afterLimit)
        let stillExhausted = retries.failed(isLatest: true)
        #expect(!stillExhausted)
        // A completed frame or a new request starts afresh.
        retries.completed()
        let afterCompletion = retries.failed(isLatest: true)
        #expect(afterCompletion)
        retries.requested()
        #expect(retries.failures == 0)
    }

    // MARK: Export plan identity

    @Test func planInputsTrackEverythingPlanningReads() {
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
        #expect(ProductionExport.PlanInputs(ProductionExport.PlanInputs(grade).grade) == ProductionExport.PlanInputs(grade))
    }

    @Test func stillPlanIsUnchangedByUnplannedFields() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "LuttyPlanInputs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source.jpg")
        let engine = GradeEngine()
        let input = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let image = try #require(engine.context.createCGImage(input, from: input.extent))
        let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))

        var grade = Grade()
        grade.crop = .square
        grade.strength = 0.5
        grade.look = Cube(stock: .warm)
        let destination = directory.appending(path: "plan.jpg")
        let full = try await ProductionExport.plan(source: source, grade: grade, destination: destination,
                                                   preset: "instagram-feed", aspect: "keep")
        let reduced = try await ProductionExport.plan(source: source, grade: ProductionExport.PlanInputs(grade).grade,
                                                      destination: destination, preset: "instagram-feed", aspect: "keep")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        #expect(try encoder.encode(full) == encoder.encode(reduced))
    }
}

private actor Counter {
    private(set) var count = 0
    func next() -> Int {
        count += 1
        return count
    }
}
