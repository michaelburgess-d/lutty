import Dispatch
import Foundation
import LuttyCore

struct ExportRecipe: Codable {
    let preset: String
    let aspect: String
    let location: String
    let settings: [String: String]
    let decision: Decision
    let library: [String]?
    let tokenContext: TextTokenContext?

    init(preset: String, aspect: String, location: String, settings: [String: String],
         decision: Decision, library: [String]?, tokenContext: TextTokenContext? = nil) {
        self.preset = preset
        self.aspect = aspect
        self.location = location
        self.settings = settings
        self.decision = decision
        self.library = library
        self.tokenContext = tokenContext
    }

    private enum CodingKeys: String, CodingKey {
        case preset, aspect, location, settings, decision, library, tokenContext
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        preset = try values.decode(String.self, forKey: .preset)
        aspect = try values.decode(String.self, forKey: .aspect)
        location = try values.decode(String.self, forKey: .location)
        settings = try values.decode([String: String].self, forKey: .settings)
        decision = try values.decode(Decision.self, forKey: .decision)
        library = try values.decodeIfPresent([String].self, forKey: .library)
        tokenContext = try values.decodeIfPresent(TextTokenContext.self, forKey: .tokenContext)
    }
}

enum ExportRunner {
    struct Output: Sendable {
        let metadata: [String: String]
        let identity: UnifyFileIdentity
        let deliveries: [DeliveryRecord]
    }

    static func result(for job: WorkspaceState.Job, at output: URL,
                       in staging: ExportStaging, attempt: Int = 1,
                       stallLimit: Duration? = nil,
                       onActivity: @escaping @Sendable (String) -> Void = { _ in }) async -> Result<Output, Error> {
        do {
            onActivity("preparing")
            if let mode = ProcessInfo.processInfo.environment["LUTTY_TEST_EXPORT_STALL_MODE"], !mode.isEmpty {
                try await runTestStallHook(mode, attempt: attempt, stallLimit: stallLimit ?? .seconds(60),
                                           in: staging, onActivity: onActivity)
            }
            guard let recipe = job.recipe else { throw CLIError.failed("E_EXPORT", "This job has no export recipe.") }
            let source = URL(fileURLWithPath: job.file)
            var grade = try recipe.decision.grade(library: (recipe.library ?? []).map { URL(fileURLWithPath: $0) })
            grade.textTokenContext = recipe.tokenContext
            try staging.requireUnused(output)
            let identity: UnifyFileIdentity
            var warnings: [String] = []
            let delivery: DeliveryRecord
            if recipe.preset == "prototype", !grade.timeline.changesPlayback, !grade.timeline.changesShotLevels,
               grade.shotGrades.isEmpty {
                let render = Render()
                let prepared = try await render.prepare(grade, source: job.file)
                if GradeEngine.isVideo(source) {
                    identity = try await render.engine.exportVideoVerified(
                        from: source, with: prepared, to: output, onActivity: onActivity)
                } else {
                    onActivity("image encoding")
                    let frame = try await render.frame(job.file, at: nil, grade: prepared)
                    identity = try render.write(render.graded(frame, with: prepared), to: output.path)
                }
                onActivity("file verification")
                delivery = try await .beforeDelivery(of: output, expecting: DeliveryExpectation(
                    kind: GradeEngine.isVideo(source) ? .video : .still),
                    onProgress: { onActivity("file verification") })
            } else {
                let published = try await ProductionExport.runVerified(
                    source: source, grade: grade, destination: output, preset: recipe.preset, aspect: recipe.aspect,
                    includeLocation: recipe.location == "include", settings: recipe.settings,
                    stallTimeout: stallLimit.map { $0 + .seconds(5) }, onActivity: onActivity)
                identity = published.identity
                warnings = published.warnings
                delivery = published.delivery
            }
            try staging.recordWritten(output, expected: identity)
            let written = try staging.verifiedFile(output)
            var metadata = ["locationPolicy": recipe.location, "actualBytes": String(written.size)]
            if !warnings.isEmpty {
                let joined = warnings.joined(separator: "\n")
                metadata["warnings"] = joined
                metadata["audioLoudnessWarning"] = joined
            }
            return .success(Output(metadata: metadata, identity: identity, deliveries: [delivery]))
        } catch {
            return .failure(error)
        }
    }

    struct StagedSplitOutput: Sendable {
        let output: Output
        let staged: ProductionExport.StagedCarouselSplit
    }

    static func stageCarouselSplit(for job: WorkspaceState.Job, outputs: [URL],
                                   in staging: ExportStaging, attempt: Int = 1,
                                   stallLimit: Duration? = nil,
                                   onActivity: @escaping @Sendable (String) -> Void = { _ in }) async -> Result<StagedSplitOutput, Error> {
        do {
            onActivity("preparing")
            if let mode = ProcessInfo.processInfo.environment["LUTTY_TEST_EXPORT_STALL_MODE"], !mode.isEmpty {
                try await runTestStallHook(mode, attempt: attempt, stallLimit: stallLimit ?? .seconds(60),
                                           in: staging, onActivity: onActivity)
            }
            guard let recipe = job.recipe else { throw CLIError.failed("E_EXPORT", "This job has no export recipe.") }
            let source = URL(fileURLWithPath: job.file)
            var grade = try recipe.decision.grade(library: (recipe.library ?? []).map { URL(fileURLWithPath: $0) })
            grade.textTokenContext = recipe.tokenContext
            let staged = try await ProductionExport.stageCarouselSplit(
                source: source,
                grade: grade,
                destinations: outputs,
                in: staging,
                preset: recipe.preset,
                aspect: recipe.aspect,
                includeLocation: recipe.location == "include",
                settings: recipe.settings,
                onActivity: onActivity
            )
            guard let first = staged.slides.first else {
                throw CLIError.failed("E_EXPORT", "Carousel split produced no slides.")
            }
            var metadata = [
                "locationPolicy": recipe.location,
                "actualBytes": String(staged.totalBytes),
                "primaryBytes": String(first.bytes),
                "slideCount": String(staged.slides.count),
            ]
            if !staged.warnings.isEmpty {
                metadata["warnings"] = staged.warnings.joined(separator: "\n")
            }
            return .success(StagedSplitOutput(output: Output(
                metadata: metadata, identity: first.identity, deliveries: staged.slides.map(\.delivery)), staged: staged))
        } catch {
            return .failure(error)
        }
    }

    /// Test-only stall simulation triggered by `LUTTY_TEST_EXPORT_STALL_MODE` in scenario tests.
    private static func runTestStallHook(_ mode: String, attempt: Int, stallLimit: Duration,
                                         in staging: ExportStaging,
                                         onActivity: @escaping @Sendable (String) -> Void) async throws {
        switch mode {
        case "loudness-hang":
            onActivity("loudness measurement")
            try Data("partial".utf8).write(to: staging.url.appending(path: "partial.tmp"))
            await simulateUninterruptibleHang()
        case "loudness-hang-once":
            if attempt == 1 {
                onActivity("loudness measurement")
                try Data("partial".utf8).write(to: staging.url.appending(path: "partial.tmp"))
                await simulateUninterruptibleHang()
            }
        case "slow-progress":
            onActivity("loudness measurement")
            let tick = min(Duration.milliseconds(50), max(Duration.milliseconds(10), stallLimit / 4))
            let deadline = SuspendingClock.now + stallLimit * 3
            while SuspendingClock.now < deadline {
                try Task.checkCancellation()
                onActivity("loudness measurement")
                try await Task.sleep(for: tick)
            }
        case "growing-file":
            onActivity("finalising")
            let file = staging.url.appending(path: "growing.tmp")
            FileManager.default.createFile(atPath: file.path, contents: Data())
            do {
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                let tick = min(Duration.milliseconds(50), max(Duration.milliseconds(10), stallLimit / 4))
                let deadline = SuspendingClock.now + stallLimit * 3
                let chunk = Data(repeating: 0x41, count: 64)
                while SuspendingClock.now < deadline {
                    try Task.checkCancellation()
                    try handle.write(contentsOf: chunk)
                    try await Task.sleep(for: tick)
                }
            }
            try? FileManager.default.removeItem(at: file)
        default:
            break
        }
    }

    private static func simulateUninterruptibleHang(
        on queue: isolated MediaReaderQueue = MediaReaderQueue("test.loudness")
    ) {
        DispatchSemaphore(value: 0).wait()
    }
}
