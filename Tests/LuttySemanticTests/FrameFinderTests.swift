import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import Testing
import LuttyCollection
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

            // A sheet on its own is numbered too.
            let replacing = dir.appendingPathComponent("replacing", isDirectory: true)
            try FileManager.default.createDirectory(at: replacing, withIntermediateDirectories: false)
            let alone = replacing.appendingPathComponent("sheet.jpg")
            func exportSheet(replacing old: URL? = nil) async throws -> Int? {
                try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil, sheet: alone,
                                             numbersSheet: true, replacing: old).setNumber
            }
            #expect(try await exportSheet() == nil)
            let aloneBytes = try Data(contentsOf: alone)
            #expect(try await exportSheet() == 2)
            #expect(FileManager.default.fileExists(atPath: replacing.appendingPathComponent("sheet-2.jpg").path))
            #expect(try Data(contentsOf: alone) == aloneBytes)

            // Agreeing to replace the sheet keeps its name.
            try Data("old".utf8).write(to: alone)
            #expect(try await exportSheet(replacing: alone) == nil)
            #expect(try Data(contentsOf: alone).count > 3)

            // A plan is only replaced when that was agreed.
            let oldPlan = replacing.appendingPathComponent("plan.json")
            func exportPlan(to url: URL, replacing old: URL? = nil) async throws {
                _ = try await FrameFinder.export(source: file, grade: nil, plan: plan, directory: nil, savePlan: url,
                                                 replacing: old)
            }
            try Data("old".utf8).write(to: oldPlan)
            await #expect(throws: (any Error).self) { try await exportPlan(to: oldPlan) }
            #expect(try Data(contentsOf: oldPlan) == Data("old".utf8))
            try await exportPlan(to: oldPlan, replacing: oldPlan)
            #expect(try JSONDecoder().decode(FramePlan.self, from: Data(contentsOf: oldPlan)).picks.count == plan.picks.count)

            // Only a file can be replaced, and nothing is left behind.
            let folder = replacing.appendingPathComponent("folder.json")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            await #expect(throws: (any Error).self) { try await exportPlan(to: folder, replacing: folder) }
            #expect(try Set(FileManager.default.contentsOfDirectory(atPath: replacing.path))
                == ["sheet.jpg", "sheet-2.jpg", "plan.json", "folder.json"])

            // A plan is no longer good once the edit or the file has changed.
            let grade = Grade()
            let edited = try await FrameFinder.plan(source: file, grade: grade, targets: [FrameTarget(time: 0.1)],
                                                    options: FrameOptions(count: 1, edited: true))
            var next = grade
            next.strength = 0.3
            #expect(try FrameFinder.identity(file, grade: next) != edited.identity)
            await #expect(throws: (any Error).self) {
                _ = try await FrameFinder.export(source: file, grade: next, plan: edited, directory: dir, dryRun: true)
            }
            #expect(try FrameFinder.identity(file, grade: grade) == edited.identity)
            try Data([1]).write(to: file)
            #expect(try FrameFinder.identity(file, grade: grade) != edited.identity)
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

            // A cut between two source frames only offers the frames that are left.
            var cut = Grade()
            let kept = CMTime(value: 601, timescale: 1000)..<CMTime(value: 799, timescale: 1000)
            let didCut = cut.timeline.keepOnly(sourceRanges: [kept], sourceDuration: duration)
            try #require(didCut)
            let best = try await FrameFinder.plan(source: file, grade: cut, targets: [],
                                                  options: FrameOptions(count: 1, pick: "best", edited: true, limit: 4))
            let pick = try #require(best.picks.first)
            let shown = try await GradeEngine().editedVideoFrameWithSourceTime(
                from: file, at: CMTime(value: pick.value, timescale: pick.timescale), with: cut)
            #expect(shown.sourceTime?.seconds == pick.source)
            #expect(pick.source >= 0.6 && pick.source < 0.8)

            // Steps of whole frames start at the nearest one and leave out what lies past the end.
            func steps(_ targets: [FrameTarget], count: Int, by step: Int) async throws -> FramePlan {
                try await FrameFinder.plan(source: file, grade: nil, targets: targets,
                                           options: FrameOptions(count: count, stepFrames: step))
            }
            let run = try await steps([FrameTarget(time: 0.055), FrameTarget(time: 0.1)], count: 3, by: 1)
            #expect(run.picks.map(\.time) == [2, 3, 4, 5].map { Double($0) / 30 })
            #expect(run.picks[1].groups == [0, 1])
            #expect(run.picks.first?.requested == 0.055)
            #expect(run.warnings.isEmpty)
            // Frame 29 is only a partial step after frame 28.
            let spaced = try await steps([FrameTarget(time: 22.0 / 30)], count: 4, by: 3)
            #expect(spaced.picks.map(\.time) == [22, 25, 28].map { Double($0) / 30 })
            #expect(spaced.warnings.count == 1)
            let replay = try JSONDecoder().decode(FramePlan.self, from: JSONEncoder().encode(spaced))
            #expect(replay.options.stepFrames == 3)
            #expect(replay.picks == spaced.picks)
            for options in [FrameOptions(count: 201, stepFrames: 1), FrameOptions(stepFrames: 0),
                            FrameOptions(pick: "best", stepFrames: 1), FrameOptions(edited: true, stepFrames: 1)] {
                #expect(throws: (any Error).self) { try FrameFinder.validate(options) }
            }
            await #expect(throws: (any Error).self) {
                _ = try await steps([FrameTarget(time: 0.1, start: 0, end: 0.2)], count: 1, by: 1)
            }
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
            // At one and a half times the speed, an output frame can start after the film's own frame does.
            var fast = Grade()
            let second = CMTime(value: 1, timescale: 1)
            let whole = try #require(fast.timeline.segments(sourceDuration: second).first).id
            let rate = try #require(RationalRate(numerator: 3, denominator: 2))
            let sped = fast.timeline.setSpeed(segmentID: whole, rate: rate, slowMotionMethod: .nearest, sourceDuration: second)
            try #require(sped)
            for (name, grade) in [("source", nil), ("edited", cut), ("fast", fast)] as [(String, Grade?)] {
                // More frames than are encoded at once.
                let targets = (0..<7).map { FrameTarget(time: 0.05 + Double($0) * (name == "fast" ? 0.09 : 0.1)) }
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

                // The same picks in a collection are the same pictures, and a frame the edit cuts out is refused.
                var collection = MediaCollection(name: name)
                try collection.add(await CollectionIntake.picks(file, grade: grade, plan: plan))
                let renderer = CollectionRenderer { _ in grade }
                let folder = dir.appendingPathComponent("\(name)-collection")
                let collected = try await CollectionDelivery.export(collection, using: renderer, to: folder)
                #expect(collected.pictures.count == 7)
                for (pick, picture) in zip(plan.picks, collected.pictures) {
                    #expect(try Data(contentsOf: batch.appendingPathComponent(pick.filename))
                            == Data(contentsOf: folder.appendingPathComponent(picture.filename)))
                }
                if name == "source" { try await expectProofMatchesPreview(collection, renderer: renderer, in: dir) }
                let first = try await CollectionIntake.frames(file, at: [0], showsEdits: grade != nil)
                let id = try #require(try collection.add(first).first)
                let opening = try #require(collection.placements.first { $0.id == id })
                if name != "edited" {
                    _ = try await renderer.image(opening, in: collection)
                } else {
                    await #expect(throws: LuttyError.self) { _ = try await renderer.image(opening, in: collection) }
                }
            }
        }
    }
}

/// The page a person sees is the page the PDF has, and a credit that was taken away is gone from both.
private func expectProofMatchesPreview(_ original: MediaCollection, renderer: CollectionRenderer, in dir: URL) async throws {
    var collection = original
    let film = try #require(collection.sources.first)
    try collection.updateSource(film.id) { $0.credit = FrameCredit(title: "Film", scale: 1.5) }
    var options = CollectionProofOptions()
    options.page = .a5
    options.captioned = true
    options.credited = true
    let file = dir.appendingPathComponent("proof.pdf")
    _ = try await CollectionDelivery.proof(collection, using: renderer, to: file, options: options)
    // A proof that is stopped leaves nothing beside the file.
    let stopped = dir.appendingPathComponent("stopped", isDirectory: true)
    let (halfway, chosen) = (collection, options)
    await #expect(throws: (any Error).self) {
        try await Task {
            _ = try await CollectionDelivery.proof(halfway, using: renderer, to: stopped.appendingPathComponent("proof.pdf"),
                                                   options: chosen) { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
        }.value
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: stopped.path).isEmpty)
    let document = try #require(CGPDFDocument(file as CFURL))
    func preview(_ collection: MediaCollection, _ position: Int, _ options: CollectionProofOptions) async throws -> CGImage {
        try await CollectionDelivery.proofPreview(collection.placements[position - 1], at: position, in: collection,
                                                  using: renderer, options: options, longEdge: 600).image
    }
    func pixels(_ size: CGImage, _ draw: (CGContext) -> Void) throws -> [UInt8] {
        let context = try #require(CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                             bytesPerRow: size.width * 4, space: GradeEngine.sRGB,
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        draw(context)
        let data = try #require(context.data)
        return Array(UnsafeRawBufferPointer(start: data, count: size.width * size.height * 4))
    }
    func bytes(_ image: CGImage) throws -> [UInt8] {
        try pixels(image) { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) }
    }
    func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(max(1, a.count))
    }
    try #require(document.numberOfPages == collection.placements.count)
    for position in [2, 6] {
        let shown = try await preview(collection, position, options)
        let page = try #require(document.page(at: position))
        let saved = try pixels(shown) { context in
            let box = page.getBoxRect(.mediaBox)
            context.scaleBy(x: CGFloat(shown.width) / box.width, y: CGFloat(shown.height) / box.height)
            context.interpolationQuality = .high
            context.drawPDFPage(page)
        }
        let whole = difference(try bytes(shown), saved)
        #expect(whole < 2)
        #expect(difference(try bytes(await preview(collection, 8 - position, options)), saved) > 4)
        // Captions and credits cover little of a page, so check that the PDF is closest to the preview that has both.
        for part in [\CollectionProofOptions.captioned, \.credited] {
            var without = options
            without[keyPath: part] = false
            #expect(difference(try bytes(await preview(collection, position, without)), saved) > whole)
        }
    }
    // The same renderer still has the film open with its credit.
    let credited = try bytes(await preview(collection, 2, options))
    try collection.updateSource(film.id) { $0.credit = nil }
    let uncredited = try bytes(await preview(collection, 2, options))
    options.credited = false
    #expect(try uncredited == bytes(await preview(collection, 2, options)) && uncredited != credited)

    // Pair layout: 7 frames produce 4 pages (3 pairs + 1 odd last picture in slot 0), matching preview and PDF.
    var pairCollection = original
    try pairCollection.updateSource(film.id) { $0.credit = FrameCredit(title: "Film", scale: 1.2) }
    var pairOptions = CollectionProofOptions()
    pairOptions.page = .a5
    pairOptions.layout = .pair
    pairOptions.captioned = true
    pairOptions.credited = true
    let pairFile = dir.appendingPathComponent("proof-pair.pdf")
    let pairResult = try await CollectionDelivery.proof(pairCollection, using: renderer, to: pairFile, options: pairOptions)
    let pairDoc = try #require(CGPDFDocument(pairFile as CFURL))
    #expect(pairResult.pages.count == 4 && pairDoc.numberOfPages == 4)
    #expect(pairResult.pages[0].pictures.count == 2 && pairResult.pages[3].pictures.count == 1)
    #expect(pairResult.lowResolution == [1, 2, 3, 4] && pairResult.lowResolutionPictures.count == 7)
    let pairPictures = pairCollection.placements.enumerated().compactMap { idx, placement -> CollectionProofPicture? in
        guard let src = pairCollection.source(of: placement) else { return nil }
        return CollectionProofPicture(position: idx + 1, placement: placement, source: src)
    }
    let plannedPairPages = CollectionProofPageLayout(pairOptions).pages(for: pairPictures)
    try #require(plannedPairPages.count == 4)
    for pageIndex in [0, 3] {
        let shown = try await CollectionDelivery.proofPreview(
            plannedPairPages[pageIndex], in: pairCollection, using: renderer, options: pairOptions, longEdge: 600
        ).image
        let pdfPage = try #require(pairDoc.page(at: pageIndex + 1))
        let saved = try pixels(shown) { context in
            let box = pdfPage.getBoxRect(.mediaBox)
            context.scaleBy(x: CGFloat(shown.width) / box.width, y: CGFloat(shown.height) / box.height)
            context.interpolationQuality = .high
            context.drawPDFPage(pdfPage)
        }
        #expect(difference(try bytes(shown), saved) < 2)
    }

    // A contact sheet draws its pictures small, so its credits are scaled in another way than on the PDF's own page.
    var sheetOptions = pairOptions
    sheetOptions.layout = .contactSheet(columns: 3)
    let sheetFile = dir.appendingPathComponent("proof-sheet.pdf")
    _ = try await CollectionDelivery.proof(pairCollection, using: renderer, to: sheetFile, options: sheetOptions)
    let sheetPage = try #require(CGPDFDocument(sheetFile as CFURL)?.page(at: 1))
    let sheetPlan = try #require(CollectionProofPageLayout(sheetOptions).pages(for: pairPictures).first)
    let sheetShown = try await CollectionDelivery.proofPreview(
        sheetPlan, in: pairCollection, using: renderer, options: sheetOptions, longEdge: 600).image
    let sheetSaved = try pixels(sheetShown) { context in
        let box = sheetPage.getBoxRect(.mediaBox)
        context.scaleBy(x: CGFloat(sheetShown.width) / box.width, y: CGFloat(sheetShown.height) / box.height)
        context.interpolationQuality = .high
        context.drawPDFPage(sheetPage)
    }
    #expect(difference(try bytes(sheetShown), sheetSaved) < 2)

    // Filled page with an off-centre focal point on a two-tone 64×36 photo: PDF matches preview and shifts the crop.
    let splitURL = dir.appendingPathComponent("split.png")
    let splitContext = try #require(CGContext(
        data: nil, width: 64, height: 36, bitsPerComponent: 8, bytesPerRow: 64 * 4,
        space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ))
    splitContext.setFillColor(red: 0.9, green: 0.15, blue: 0.15, alpha: 1)
    splitContext.fill(CGRect(x: 0, y: 0, width: 32, height: 36))
    splitContext.setFillColor(red: 0.15, green: 0.25, blue: 0.9, alpha: 1)
    splitContext.fill(CGRect(x: 32, y: 0, width: 32, height: 36))
    let splitImage = try #require(splitContext.makeImage())
    try GradeEngine().writeCapturedFrame(CIImage(cgImage: splitImage), to: splitURL)

    var fillCollection = MediaCollection(name: "FillProof")
    let addedIDs = try fillCollection.add([try CollectionIntake.photo(splitURL, showsEdits: false)])
    let splitID = try #require(addedIDs.first)
    var fillOptions = CollectionProofOptions()
    fillOptions.page = .square
    fillOptions.margin = 0
    fillOptions.fills = true

    let centredPreview = try bytes(await preview(fillCollection, 1, fillOptions))
    try fillCollection.update([splitID]) { $0.focalPoint = CollectionFocalPoint(x: 0.0, y: 0.5) }
    let offCentrePreview = try await preview(fillCollection, 1, fillOptions)
    let fillFile = dir.appendingPathComponent("proof-fill.pdf")
    _ = try await CollectionDelivery.proof(fillCollection, using: renderer, to: fillFile, options: fillOptions)
    let fillDoc = try #require(CGPDFDocument(fillFile as CFURL))
    try #require(fillDoc.numberOfPages == 1)
    let fillPDFPage = try #require(fillDoc.page(at: 1))
    let fillSaved = try pixels(offCentrePreview) { context in
        let box = fillPDFPage.getBoxRect(.mediaBox)
        context.scaleBy(x: CGFloat(offCentrePreview.width) / box.width, y: CGFloat(offCentrePreview.height) / box.height)
        context.interpolationQuality = .high
        context.drawPDFPage(fillPDFPage)
    }
    let offCentreBytes = try bytes(offCentrePreview)
    #expect(difference(offCentreBytes, fillSaved) < 2)
    #expect(difference(offCentreBytes, centredPreview) > 20)
}

private actor ExportSteps {
    private(set) var seen: [String] = []

    func add(_ done: Int, of total: Int) { seen.append("\(done)/\(total)") }
}
