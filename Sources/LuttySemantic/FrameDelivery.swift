import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import Darwin
import Foundation
import LuttyCore
import LuttyFoundation
import os

extension FrameFinder {
    /// Reuse the exact still pipeline on clean, already extracted images.
    public static func treat(input: URL, output: URL, options: FrameOptions) throws {
        guard ["jpg", "jpeg", "png"].contains(input.pathExtension.lowercased()) else {
            throw LuttyError.message("Choose a JPEG or PNG still.")
        }
        let treatment = try FrameTreatment(options, matchVideo: false)
        let engine = GradeEngine(context: SharedCIContexts.working)
        let image = try engine.openStill(input)
        try engine.writeCapturedFrame(treatment.render(image), to: output)
    }

    package static func validatePlan(_ input: FramePlan, source: URL) throws {
        _ = try named(input, source: source)
    }

    /// Rebuild leaf names rather than trusting paths in an imported plan.
    static func named(_ input: FramePlan, source: URL) throws -> FramePlan {
        guard input.version == 1, (1...50_000).contains(input.picks.count),
              (1...10_000).contains(input.targets.count),
              Set(input.picks.map(\.id)).count == input.picks.count,
              input.targets.allSatisfy({ abs($0.time) < 1e10 }) else {
            throw LuttyError.message("Invalid frame plan version, target, size or duplicate pick ID.")
        }
        try validate(input.options)
        try input.options.credit?.validate()
        var plan = input
        plan.setNumber = nil
        let stem = String(source.itemStem.prefix(48).map {
            $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_"
        })
        let ext = plan.options.format == "jpeg" ? "jpg" : plan.options.format
        for i in plan.picks.indices {
            let pick = plan.picks[i]
            guard !pick.groups.isEmpty, pick.groups.allSatisfy(plan.targets.indices.contains),
                  pick.timescale > 0, pick.value >= 0, pick.time.isFinite, pick.time < 1e10,
                  pick.source >= 0, pick.source.isFinite, pick.requested.isFinite,
                  abs(CMTime(value: pick.value, timescale: pick.timescale).seconds - pick.time) < 1e-7 else {
                throw LuttyError.message("Invalid timestamp or group in frame plan.")
            }
            let cue = pick.groups.first.flatMap { plan.targets[$0].cueIDs.first }.map { "-cue\($0)" } ?? ""
            let stamp = String(format: "%012lld", Int64((pick.time * 1000).rounded()))
            plan.picks[i].filename = "\(stem)\(cue)-\(String(format: "%05d", i + 1))-\(stamp).\(ext)"
        }
        if !plan.options.includeText {
            for i in plan.targets.indices { plan.targets[i].label = nil }
        }
        return plan
    }

    public static func preview(source: URL, grade: Grade?, plan: FramePlan, pick: FramePick,
                               longEdge: Int = 480) async throws -> CGImage {
        let session = try await FrameSession(source, grade: grade, plan: plan)
        let image = try await session.image(pick)
        return try session.thumbnail(image, longEdge: longEdge)
    }

    /// The name a file takes in a numbered set: `frames.json` becomes `frames-2.json`.
    public static func numbered(_ file: URL, _ number: Int?) -> URL {
        guard let number else { return file }
        let name = "\(file.deletingPathExtension().lastPathComponent)-\(number)"
        return file.deletingLastPathComponent().appendingPathComponent(name).appendingPathExtension(file.pathExtension)
    }

    private static func exists(_ file: URL) -> Bool {
        var info = stat()
        return lstat(file.path, &info) == 0
    }

    /// Writes the frames, never over a file. When `directory` already holds a set, every name in this one ends with
    /// the first number that is free, and the returned plan's `setNumber` gives it. `numbersSheet` numbers the
    /// contact sheet with the set, or by itself without a `directory`. Otherwise a sheet or plan that exists is an
    /// error, unless it is `replacing`: the one file the person agreed to replace, which keeps its name and is
    /// swapped in one step once its successor is ready.
    public static func export(source: URL, grade: Grade?, plan input: FramePlan, directory: URL?,
                              sheet requestedSheet: URL? = nil, numbersSheet: Bool = false,
                              savePlan: URL? = nil, replacing: URL? = nil, dryRun: Bool = false,
                              progress: (@Sendable (_ done: Int, _ total: Int) async -> Void)? = nil) async throws -> FramePlan {
        var plan = try named(input, source: source)
        let decision = try await resolveGrade(source, grade, edited: plan.options.edited)
        guard try identity(source, grade: decision) == plan.identity else {
            throw LuttyError.message("Source or edits changed. Generate a fresh frame plan.")
        }
        if let requestedSheet, !["jpg", "jpeg", "png"].contains(requestedSheet.pathExtension.lowercased()) {
            throw LuttyError.message("Choose PNG or JPEG for the contact sheet.")
        }
        let replaced = replacing?.standardizedFileURL
        let numbersSheet = numbersSheet && requestedSheet != nil && requestedSheet?.standardizedFileURL != replaced
        let names = (directory.map { folder in
            [folder.appendingPathComponent("frames.json")] + plan.picks.map { folder.appendingPathComponent($0.filename) }
        } ?? []) + (numbersSheet ? [requestedSheet].compactMap { $0 } : [])
        var number: Int?
        while names.contains(where: { exists(numbered($0, number)) }) { number = (number ?? 1) + 1 }
        plan.setNumber = number
        if let directory {
            for i in plan.picks.indices {
                plan.picks[i].filename = numbered(directory.appendingPathComponent(plan.picks[i].filename), number)
                    .lastPathComponent
            }
        }
        let sheet = numbersSheet ? requestedSheet.map { numbered($0, plan.setNumber) } : requestedSheet
        let manifest = directory.map { numbered($0.appendingPathComponent("frames.json"), plan.setNumber) }
        let outputs = directory.map { folder in plan.picks.map { folder.appendingPathComponent($0.filename) } } ?? []
        let files = outputs + [manifest, sheet, savePlan].compactMap { $0 }
        var seen = Set<String>()
        for file in files {
            guard file.isFileURL, seen.insert(file.standardizedFileURL.path.lowercased()).inserted else {
                throw LuttyError.message("Output paths must be distinct.")
            }
            if exists(file), file.standardizedFileURL != replaced || UnifyObservedFile.regularFile(at: file) == nil {
                if dryRun { plan.warnings.append("Already exists: \(file.path)") }
                else { throw ExportPublication.error(EEXIST, at: file) }
            }
        }
        if dryRun || (directory == nil && sheet == nil) {
            _ = try FrameTreatment(plan.options, matchVideo: false)
            _ = try await FrameCreditRenderer.load(plan.options.credit, video: source)
        }
        if dryRun { return plan }
        guard !files.isEmpty else { throw LuttyError.message("Specify an output folder, contact sheet or plan.") }
        let layout = try sheet.map { _ in try ContactSheet(plan) }
        let session = (directory == nil && sheet == nil) ? nil : try await FrameSession(source, grade: grade, plan: plan)
        let staging = StagingFolders()
        defer { staging.finish() }
        var pending = [StagedFile]()
        if let session {
            struct Frame: Sendable {
                let index: Int
                let image: CIImage
            }
            struct Encoded: @unchecked Sendable {
                let index: Int
                let thumbnail: CGImage?
                let file: StagedFile?
            }
            let picks = plan.picks
            let savesFiles = directory != nil
            let drawsSheet = layout != nil
            let nextPick = OSAllocatedUnfairLock(initialState: 0)
            // Decoding stays in order on the session's one reader. Encoding, which takes longer, overlaps.
            try await withOrderedAnalysis(limit: 4, read: { () async throws -> Frame? in
                let index = nextPick.withLock { next in
                    defer { next += 1 }
                    return next
                }
                guard index < picks.count else { return nil }
                try Task.checkCancellation()
                return Frame(index: index, image: try await session.image(picks[index]))
            }, analyse: { (frame: Frame) -> Encoded in
                try autoreleasepool { () -> Encoded in
                    let thumbnail = try drawsSheet ? session.thumbnail(frame.image, longEdge: 320) : nil
                    let file = try savesFiles ? staging.write(outputs[frame.index], number: frame.index) {
                        try session.engine.writeCapturedFrame(frame.image, to: $0)
                    } : nil
                    return Encoded(index: frame.index, thumbnail: thumbnail, file: file)
                }
            }, consume: { (encoded: Encoded) in
                if let layout, let thumbnail = encoded.thumbnail {
                    layout.draw(thumbnail, for: encoded.index)
                }
                if let file = encoded.file { pending.append(file) }
                await progress?(encoded.index + 1, picks.count)
                return true
            })
            if let sheet, let layout {
                let image = try layout.finish()
                pending.append(try staging.write(sheet, number: pending.count) {
                    try session.engine.writeCapturedFrame(CIImage(cgImage: image), to: $0)
                })
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(plan)
        for url in [savePlan, manifest].compactMap({ $0 }) {
            pending.append(try staging.write(url, number: pending.count) {
                try data.write(to: $0, options: .withoutOverwriting)
            })
        }
        guard try identity(source, grade: decision) == plan.identity else {
            throw LuttyError.message("Source changed while rendering.")
        }
        try plan.options.credit?.validate()
        // Honour cancellation up to the commit point. Finish the entire batch once publication begins.
        try Task.checkCancellation()
        for file in pending {
            let verified = try file.folder.verifiedFile(file.staged)
            if file.output.standardizedFileURL == replaced, UnifyObservedFile.regularFile(at: file.output) != nil {
                guard rename(file.staged.path, file.output.path) == 0 else {
                    throw ExportPublication.error(errno, at: file.output)
                }
                continue
            }
            _ = try ExportPublication.publish(file.staged, expected: verified.identity, to: file.output)
        }
        return plan
    }
}

struct StagedFile: Sendable {
    let folder: ExportStaging
    let staged: URL
    let output: URL
}

/// One staging folder beside each output directory, created with the first file written there.
final class StagingFolders: Sendable {
    private let folders = OSAllocatedUnfairLock(initialState: [URL: ExportStaging]())

    func write(_ output: URL, number: Int, _ write: (URL) throws -> Void) throws -> StagedFile {
        let folder = try folders.withLock { folders -> ExportStaging in
            let parent = output.deletingLastPathComponent()
            if let existing = folders[parent] { return existing }
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let folder = try ExportStaging(beside: output)
            folders[parent] = folder
            return folder
        }
        let staged = folder.url.appendingPathComponent("\(number).\(output.pathExtension)")
        try folder.requireUnused(staged)
        try write(staged)
        try folder.recordWritten(staged)
        return StagedFile(folder: folder, staged: staged, output: output)
    }

    func finish() {
        for folder in folders.withLock({ $0 }).values { folder.finish() }
    }
}

package struct FrameSession: Sendable {
    let source: URL
    let engine: GradeEngine
    let grade: Grade
    let timeline: VideoFrameTimeline
    let options: FrameOptions
    private let creditRenderer: FrameCreditRenderer?
    private let treatment: FrameTreatment
    private let matchesVideo: Bool
    let duration: Double

    package init(_ source: URL, grade: Grade?, plan: FramePlan) async throws {
        let decision = try await FrameFinder.resolveGrade(source, grade, edited: plan.options.edited)
        guard try FrameFinder.identity(source, grade: decision) == plan.identity else {
            throw LuttyError.message("Source or edits changed. Refresh the selection.")
        }
        self.source = source
        options = plan.options
        creditRenderer = try await FrameCreditRenderer.load(plan.options.credit, video: source)
        let renderer = GradeEngine(context: SharedCIContexts.working)
        engine = renderer
        var prepared = try await renderer.preparedGrade(for: source, with: decision)
        // `captureVideoFrame` opens its own.
        if options.includeFrameFX {
            prepared.pictureReplacementSession = try await PictureReplacementRenderer.openForExport(of: prepared, clipURL: source)
        }
        self.grade = prepared
        timeline = try await VideoFrameTimeline.load(from: source)
        let sdr = await timeline.matchesSDRVideo
        matchesVideo = sdr && !options.edited && decision.input == .display
        treatment = try FrameTreatment(options, matchVideo: matchesVideo)
        if decision.timeline.changesPlayback {
            duration = try await timeline.frameMap(for: decision.timeline).editedDuration.seconds
        } else {
            duration = await timeline.duration
        }
    }

    package func preview(_ pick: FramePick, longEdge: Int) async throws -> CGImage {
        try await thumbnail(image(pick), longEdge: longEdge)
    }

    func image(_ pick: FramePick) async throws -> CIImage {
        try await image(pick, treatment: treatment, credited: true)
    }

    /// The session's frame with other looks, for a collection whose pictures can each have their own.
    func image(_ pick: FramePick, film: FrameLook?, book: FrameLook?, credited: Bool) async throws -> CIImage {
        var options = options
        options.filmLook = film
        options.bookLook = book
        return try await image(pick, treatment: FrameTreatment(options, matchVideo: matchesVideo), credited: credited)
    }

    /// Runs `prepare` (e.g. Fill crop and slot downscale) after looks and before drawing credits,
    /// so credits are never clipped by a crop and resolution can be measured from the full cropped size.
    func proofImage(
        _ pick: FramePick,
        film: FrameLook?,
        book: FrameLook?,
        credited: Bool,
        prepare: @Sendable (CIImage) -> (image: CIImage, fullSize: CGSize)
    ) async throws -> (image: CIImage, fullSize: CGSize) {
        var options = options
        options.filmLook = film
        options.bookLook = book
        let frame = try await FrameTreatment(options, matchVideo: matchesVideo).render(cleanImage(pick))
        let prepared = prepare(frame)
        guard credited, let creditRenderer else { return prepared }
        return (try creditRenderer.render(prepared.image, pick: pick), prepared.fullSize)
    }

    private func image(_ pick: FramePick, treatment: FrameTreatment, credited: Bool) async throws -> CIImage {
        let frame = try await treatment.render(cleanImage(pick))
        guard credited, let creditRenderer else { return frame }
        return try creditRenderer.render(frame, pick: pick)
    }

    private func cleanImage(_ pick: FramePick) async throws -> CIImage {
        try Task.checkCancellation()
        let time = CMTime(value: pick.value, timescale: pick.timescale)
        guard time.isNumeric, time >= .zero, time.seconds < duration else {
            throw LuttyError.message("Frame is outside the video.")
        }
        if options.includeFrameFX {
            let fx = try await FrameFXPreviewRenderer().renderPausedFrame(
                source: source, grade: grade, atEditedTime: time, quality: .balanced, engine: engine)
            guard !fx.isGap else { throw LuttyError.message("The selected frame is in a gap.") }
            let image = engine.render(fx.image, with: grade, at: fx.editedTime.seconds,
                                 pictureOwner: fx.pictureOwner, sourceTime: fx.sourceTime,
                                 sourceIsHDR: ViewerSurface.isHighDynamicRange(
                                     sourceIsTaggedHDR: await timeline.hasHDRTransfer, input: grade.input),
                                 skipSpatialNoiseReduction: fx.temporalApplied)
            try grade.pictureReplacementSession?.checkFailure()
            return image
        }
        if options.edited {
            return try await engine.captureVideoFrame(from: source, at: time, with: grade, timeline: timeline).image
        }
        let frame = try await timeline.batchFrame(at: time, input: grade.input)
        let hdr = ViewerSurface.isHighDynamicRange(sourceIsTaggedHDR: await timeline.hasHDRTransfer, input: grade.input)
        return engine.render(frame.image, with: grade, at: time.seconds, sourceTime: time, sourceIsHDR: hdr)
    }

    func thumbnail(_ image: CIImage, longEdge: Int) throws -> CGImage {
        try engine.thumbnail(image, longEdge: longEdge)
    }
}

extension GradeEngine {
    func thumbnail(_ image: CIImage, longEdge: Int) throws -> CGImage {
        let scale = min(1, CGFloat(max(1, longEdge)) / max(image.extent.width, image.extent.height))
        let reduced = ExportDither.apply8Bit(image.transformed(by: CGAffineTransform(scaleX: scale, y: scale)))
        guard let cg = context.createCGImage(reduced, from: reduced.extent, format: .RGBA8,
                                                    colorSpace: GradeEngine.sRGB) else {
            throw LuttyError.message("Unable to render a frame preview.")
        }
        return cg
    }
}

final class ContactSheet {
    private let context: CGContext
    private let placements: [Int: [(Int, Int, String)]]
    private let cellWidth = 336
    private let cellHeight = 216

    convenience init(_ plan: FramePlan) throws {
        var groups = [[Int]](repeating: [], count: plan.targets.count)
        for (index, pick) in plan.picks.enumerated() {
            for group in pick.groups { groups[group].append(index) }
        }
        let columns = min(6, groups.map(\.count).max() ?? 1)
        var row = 0
        var cells = [Int: [(Int, Int, String)]]()
        for (group, indices) in groups.enumerated() where !indices.isEmpty {
            let cue = plan.targets[group].cueIDs.first.map { "Cue \($0)" } ?? "Point \(group + 1)"
            for (n, i) in indices.enumerated() {
                cells[i, default: []].append(
                    (n % columns, row + n / columns, "\(cue)    \(FrameSearch.timecode(plan.picks[i].time))"))
            }
            row += (indices.count + columns - 1) / columns
        }
        try self.init(columns: columns, rows: row, placements: cells)
    }

    /// One picture after another, each with its own label.
    convenience init(labels: [String]) throws {
        let columns = max(1, min(6, labels.count))
        try self.init(columns: columns, rows: (labels.count + columns - 1) / columns, placements: Dictionary(
            uniqueKeysWithValues: labels.enumerated().map { ($0, [($0 % columns, $0 / columns, $1)]) }))
    }

    private init(columns: Int, rows: Int, placements: [Int: [(Int, Int, String)]]) throws {
        let width = cellWidth * columns
        let height = cellHeight * rows
        guard width * height <= 64_000_000, height <= 32_000,
              let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: GradeEngine.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw LuttyError.message("Contact sheet too large. Select fewer cues or frames.") }
        context = canvas
        self.placements = placements
        canvas.setFillColor(gray: 0.07, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }

    func draw(_ image: CGImage, for index: Int) {
        let scale = min(320 / CGFloat(image.width), 180 / CGFloat(image.height))
        let w = CGFloat(image.width) * scale
        let h = CGFloat(image.height) * scale
        for (column, row, text) in placements[index] ?? [] {
            let x = CGFloat(column * cellWidth + 8)
            let y = CGFloat(context.height - (row + 1) * cellHeight)
            context.draw(image, in: CGRect(x: x + (320 - w) / 2, y: y + 28 + (180 - h) / 2, width: w, height: h))
            let label = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Menlo" as CFString, 13, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.95, alpha: 1),
            ])
            context.textPosition = CGPoint(x: x, y: y + 8)
            let line = CTLineCreateWithAttributedString(label)
            let more = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: label.attributes(at: 0, effectiveRange: nil)))
            CTLineDraw(CTLineCreateTruncatedLine(line, 320, .middle, more) ?? line, context)
        }
    }

    func finish() throws -> CGImage {
        guard let image = context.makeImage() else { throw LuttyError.message("Could not create contact sheet.") }
        return image
    }
}
