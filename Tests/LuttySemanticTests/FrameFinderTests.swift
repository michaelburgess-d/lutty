import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
import LuttyCore
import LuttyTestSupport
@testable import LuttySemantic

@Suite(.serialized, .tags(.media), .mediaTest, .timeLimit(.minutes(1)))
struct FrameFinderTests {
    private func reds(_ image: CIImage, _ context: CIContext, x: Int = 0, y: Int,
                      width: Int? = nil, height: Int = 1) -> [UInt8] {
        let width = width ?? Int(image.extent.width)
        let bounds = CGRect(x: x, y: y, width: width, height: height)
            .offsetBy(dx: image.extent.minX, dy: image.extent.minY)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        data.withUnsafeMutableBytes { bytes in
            context.render(image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                           bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        return stride(from: 0, to: data.count, by: 4).map { data[$0] }
    }

    @Test func videoMatchPreservesDecodedCodesAndLegacyPlans() throws {
        let engine = GradeEngine()
        // Mid-grey is above the editorial curve's crossover even after the Rich layer.
        let grey = CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1,
                                         colorSpace: GradeEngine.rec709)!)
            .cropped(to: CGRect(x: 0, y: 0, width: 8, height: 8))
        func sample(_ options: FrameOptions, match: Bool) throws -> Int {
            let frame = try FrameTreatment(options, matchVideo: match).render(grey)
            return Int(reds(frame, engine.context, y: 0)[0])
        }
        var options = FrameOptions()
        let managed = try sample(options, match: false)
        let video = try sample(options, match: true)
        #expect(abs(video - 128) <= 1)
        #expect(managed > video + 6)
        options.stillColour = nil
        let old = try JSONDecoder().decode(FrameOptions.self, from: JSONEncoder().encode(options))
        #expect(old.stillColour == nil)
        #expect(try sample(old, match: true) == managed)
        options.stillColour = "video"
        options.filmLook = FrameLook(style: "rich", strength: 0)
        #expect(try sample(options, match: false) == video)
        options.filmLook = FrameLook(style: "rich")
        let film = try sample(options, match: false)
        #expect(film < video)
        options.bookLook = FrameLook(style: "editorial")
        #expect(try sample(options, match: false) > film)
        options.bookLook = FrameLook(style: "print", strength: 1.01)
        #expect(throws: (any Error).self) { try FrameTreatment(options, matchVideo: true) }
    }

    @Test func sequencesResolveNearestThenAdvanceWithoutClamping() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-sequence") { dir in
            let file = dir.appendingPathComponent("sequence.mov")
            try await writeTestVideo(to: file, frameCount: 10)
            let targets = [FrameTarget(time: 0.055), FrameTarget(time: 0.1)]
            let run = try await FrameFinder.plan(source: file, grade: nil, targets: targets,
                                                options: FrameOptions(count: 3, stepFrames: 1))
            #expect(run.picks.map { $0.time } == [2, 3, 4, 5].map { Double($0) / 30 })
            #expect(run.picks[1].groups == [0, 1])
            #expect(run.picks.first?.requested == 0.055)
            #expect(run.warnings.isEmpty)
            let spaced = try await FrameFinder.plan(source: file, grade: nil, targets: [targets[0]],
                                                   options: FrameOptions(count: 4, stepFrames: 3))
            // Samples 2, 5 and 8. Sample 9 is only a partial stride, so it stays out.
            #expect(spaced.picks.map { $0.time } == [2, 5, 8].map { Double($0) / 30 })
            #expect(spaced.warnings.count == 1)
            let replay = try JSONDecoder().decode(FramePlan.self, from: JSONEncoder().encode(spaced))
            #expect(replay.options.stepFrames == 3)
            #expect(replay.picks == spaced.picks)
            for options in [FrameOptions(count: 201, stepFrames: 1), FrameOptions(stepFrames: 0),
                            FrameOptions(pick: "best", stepFrames: 1), FrameOptions(edited: true, stepFrames: 1)] {
                #expect(throws: (any Error).self) { try FrameFinder.validate(options) }
            }
            await #expect(throws: (any Error).self) {
                _ = try await FrameFinder.plan(source: file, grade: nil,
                    targets: [FrameTarget(time: 0.1, start: 0, end: 0.2)], options: FrameOptions(stepFrames: 1))
            }
        }
    }

    @Test func clippedVaryingPicksAndReplay() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-finder") { dir in
            let file = dir.appendingPathComponent("short.mp4")
            try await writeTestVideo(to: file, frameCount: 12, colorForFrame: { (UInt8($0 * 20), 40, 80) })
            let targets = [
                FrameTarget(time: 0, start: -0.1, end: 0.1, cueIDs: [19], label: "Private line"),
                FrameTarget(time: 0.001, cueIDs: [20]),
            ]
            let plan = try await FrameFinder.plan(source: file, grade: nil, targets: targets, options: FrameOptions(count: 6))
            #expect(plan.picks.count == 3)
            #expect(plan.picks.first?.groups == [0, 1])
            #expect(plan.picks.allSatisfy { $0.time >= 0 && $0.time < 0.1 })
            #expect(plan.targets.first?.label == nil)
            #expect(!plan.warnings.isEmpty)
            let output = dir.appendingPathComponent("output")
            let sheet = dir.appendingPathComponent("contact.jpg")
            let saved = dir.appendingPathComponent("plan.json")
            _ = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: output,
                                             sheet: sheet, savePlan: saved, dryRun: true)
            for path in [output, sheet, saved] { #expect(!FileManager.default.fileExists(atPath: path.path)) }
            _ = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil, sheet: sheet, savePlan: saved)
            let bytes = try Data(contentsOf: saved)
            #expect(!String(decoding: bytes, as: UTF8.self).contains("Private line"))
            #expect(!String(decoding: bytes, as: UTF8.self).contains("\"credit\""))
            var replay = try JSONDecoder().decode(FramePlan.self, from: bytes)
            #expect(replay.options.credit == nil)
            #expect(replay.options.stepFrames == nil)
            replay.picks.removeFirst()
            replay.picks[0].filename = "../unsafe.png"
            let steps = ExportSteps()
            let written = try await FrameFinder.export(source: file, grade: nil, plan: replay, directory: output,
                                                       progress: { await steps.add($0, of: $1) })
            #expect(written.picks.count == 2)
            #expect(await steps.seen == ["1/2", "2/2"])
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("unsafe.png").path))
            #expect(try FileManager.default.contentsOfDirectory(atPath: output.path).count == 3)
            #expect(written.setNumber == nil)

            // A second set goes beside the first, with its own sheet and manifest.
            let first = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
            let bytesBefore = try first.map { try Data(contentsOf: $0) }
            let second = try await FrameFinder.export(source: file, grade: nil, plan: written, directory: output,
                                                      sheet: output.appendingPathComponent("sheet.jpg"), numbersSheet: true)
            #expect(second.setNumber == 2)
            #expect(second.picks.map(\.filename) == written.picks.map { $0.filename.replacing(".png", with: "-2.png") })
            for name in second.picks.map(\.filename) + ["frames-2.json", "sheet-2.jpg"] {
                #expect(FileManager.default.fileExists(atPath: output.appendingPathComponent(name).path))
            }
            #expect(try first.map { try Data(contentsOf: $0) } == bytesBefore)
            let third = try await FrameFinder.export(source: file, grade: nil, plan: second, directory: output, dryRun: true)
            #expect(third.setNumber == 3 && third.picks.allSatisfy { $0.filename.hasSuffix("-3.png") })

            // A sheet named by the caller is never renamed or replaced.
            await #expect(throws: (any Error).self) {
                _ = try await FrameFinder.export(source: file, grade: nil, plan: replay, directory: output, sheet: sheet)
            }
        }
    }

    @Test func aSheetAloneIsNumberedAndAgreedReplacementsKeepTheirNames() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-replace") { dir in
            let file = dir.appendingPathComponent("short.mp4")
            try await writeTestVideo(to: file, frameCount: 6, colorForFrame: { (UInt8($0 * 40), 40, 80) })
            let plan = try await FrameFinder.plan(source: file, grade: nil, targets: [FrameTarget(time: 0.1)],
                                                  options: FrameOptions(count: 1))
            let sheet = dir.appendingPathComponent("sheet.jpg")
            let first = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil,
                                                     sheet: sheet, numbersSheet: true)
            #expect(first.setNumber == nil)
            let firstBytes = try Data(contentsOf: sheet)
            let second = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil,
                                                      sheet: sheet, numbersSheet: true)
            #expect(second.setNumber == 2)
            #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("sheet-2.jpg").path))
            #expect(try Data(contentsOf: sheet) == firstBytes)

            // Agreeing to replace the sheet keeps its name.
            try Data("old".utf8).write(to: sheet)
            let replaced = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil,
                                                        sheet: sheet, numbersSheet: true, replacing: sheet)
            #expect(replaced.setNumber == nil)
            #expect(try Data(contentsOf: sheet).count > 3)
            #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("sheet-3.jpg").path))

            let saved = dir.appendingPathComponent("plan.json")
            try Data("old".utf8).write(to: saved)
            await #expect(throws: (any Error).self) {
                _ = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil, savePlan: saved)
            }
            #expect(try Data(contentsOf: saved) == Data("old".utf8))
            _ = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil, savePlan: saved,
                                             replacing: saved)
            let replay = try JSONDecoder().decode(FramePlan.self, from: Data(contentsOf: saved))
            #expect(replay.picks.count == plan.picks.count)

            // Only a file can be replaced, and nothing is left behind.
            let folder = dir.appendingPathComponent("folder.json")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            await #expect(throws: (any Error).self) {
                _ = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil, savePlan: folder,
                                                 replacing: folder)
            }
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: dir.path))
                == ["short.mp4", "sheet.jpg", "sheet-2.jpg", "plan.json", "folder.json"])
        }
    }

    @Test func sourceAndGradeRevision() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-revision") { dir in
            let file = dir.appendingPathComponent("revision.mov")
            try await writeTestVideo(to: file, frameCount: 9)
            let first = Grade()
            let plan = try await FrameFinder.plan(source: file, grade: first,
                                                 targets: [FrameTarget(time: 0.1)], options: FrameOptions(count: 1, edited: true))
            var next = first
            next.strength = 0.3
            #expect(try FrameFinder.identity(file, grade: next) != plan.identity)
            await #expect(throws: (any Error).self) {
                _ = try await FrameFinder.export(source: file, grade: next, plan: plan, directory: dir, dryRun: true)
            }
            try Data([1]).write(to: file)
            #expect(try FrameFinder.identity(file, grade: first) != plan.identity)
        }
    }

    @Test func editedOutputTicksAndSourceAnchors() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-ticks") { dir in
            let file = dir.appendingPathComponent("speed.mov")
            try await writeTestVideo(to: file, colorForFrame: { (UInt8($0 * 8), 0, 30) })
            var grade = Grade()
            let duration = CMTime(value: 1, timescale: 1)
            let section = try #require(grade.timeline.segments(sourceDuration: duration).first).id
            let rate = try #require(RationalRate(numerator: 2, denominator: 1))
            let changed = grade.timeline.setSpeed(segmentID: section, rate: rate, slowMotionMethod: .nearest,
                                                  sourceDuration: duration)
            try #require(changed)
            let targets = [FrameTarget(time: 1.0 / 30), FrameTarget(time: 3.0 / 30, sourceTime: true),
                           FrameTarget(time: 2.0 / 30), FrameTarget(time: 12)]
            let plan = try await FrameFinder.plan(source: file, grade: grade, targets: targets,
                                                  options: FrameOptions(count: 1, edited: true))
            #expect(plan.picks.count == 2)
            #expect(plan.picks.first?.groups == [0, 1])
            #expect(!plan.warnings.isEmpty)
            for (index, pick) in plan.picks.enumerated() {
                let tick = CMTime(value: pick.value, timescale: pick.timescale)
                #expect(tick == CMTime(value: Int64(index + 1), timescale: 30))
                let rendered = try await GradeEngine().editedVideoFrameWithSourceTime(from: file, at: tick, with: grade)
                #expect(rendered.sourceTime?.seconds == pick.source)
                #expect(abs(pick.source - 2 * tick.seconds) < 1e-7)
            }
        }
    }

    @Test func offGridCutsUseVisibleSamples() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-cut") { dir in
            let file = dir.appendingPathComponent("cuts.mov")
            try await writeTestVideo(to: file)
            var grade = Grade()
            let start = CMTime(value: 601, timescale: 1000)
            let end = CMTime(value: 799, timescale: 1000)
            let changed = grade.timeline.keepOnly(sourceRanges: [start..<end], sourceDuration: CMTime(value: 1, timescale: 1))
            try #require(changed)
            let plan = try await FrameFinder.plan(source: file, grade: grade, targets: [],
                options: FrameOptions(count: 1, pick: "best", edited: true, limit: 4))
            let pick = try #require(plan.picks.first)
            let time = CMTime(value: pick.value, timescale: pick.timescale)
            let frame = try await GradeEngine().editedVideoFrameWithSourceTime(from: file, at: time, with: grade)
            #expect(frame.sourceTime?.seconds == pick.source)
            #expect(pick.source >= 0.6 && pick.source < 0.8)
        }
    }

    @Test func batchExportMatchesFramesExportedOneAtATime() async throws {
        try await TempDirectory.withTemporaryDirectory(prefix: "frame-batch") { dir in
            let file = dir.appendingPathComponent("batch.mov")
            try await writeTestVideo(to: file, colorForFrame: { (UInt8($0 * 8), UInt8(240 - $0 * 7), 30) })
            var cut = Grade()
            let kept = CMTime(value: 1, timescale: 10)..<CMTime(value: 9, timescale: 10)
            let changed = cut.timeline.keepOnly(sourceRanges: [kept], sourceDuration: CMTime(value: 1, timescale: 1))
            try #require(changed)
            for (name, grade) in [("source", nil), ("edited", cut)] as [(String, Grade?)] {
                // More frames than are encoded at once.
                let targets = (0..<7).map { FrameTarget(time: 0.05 + Double($0) * 0.1) }
                let plan = try await FrameFinder.plan(source: file, grade: grade, targets: targets,
                                                      options: FrameOptions(count: 1, edited: grade != nil))
                try #require(plan.picks.count == 7)
                let batch = dir.appendingPathComponent("\(name)-batch")
                let written = try await FrameFinder.export(source: file, grade: grade, plan: plan, directory: batch,
                                                           sheet: dir.appendingPathComponent("\(name).jpg"))
                #expect(written.picks.map(\.filename) == plan.picks.map(\.filename))
                var pictures = Set<Data>()
                for (index, pick) in plan.picks.enumerated() {
                    var one = plan
                    one.picks = [pick]
                    let single = dir.appendingPathComponent("\(name)-\(index)")
                    // Files are numbered within one export.
                    let alone = try await FrameFinder.export(source: file, grade: grade, plan: one, directory: single)
                    let filename = try #require(alone.picks.first).filename
                    let picture = try Data(contentsOf: batch.appendingPathComponent(pick.filename))
                    #expect(try picture == Data(contentsOf: single.appendingPathComponent(filename)))
                    pictures.insert(picture)
                }
                #expect(pictures.count == 7)
            }
        }
    }
}

private actor ExportSteps {
    private(set) var seen: [String] = []

    func add(_ done: Int, of total: Int) { seen.append("\(done)/\(total)") }
}
