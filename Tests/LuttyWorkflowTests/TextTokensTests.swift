import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyWorkflow

@Suite(.timeLimit(.minutes(1)))
struct TextTokensTests {
    @Test(.fastTest) func resolvesAllSixTokensAndFormatsInCaptureZone() throws {
        // 2026-07-14 01:15:00 +09:00 == 2026-07-13 16:15:00 UTC
        let date = try #require(ISO8601DateFormatter().date(from: "2026-07-13T16:15:00Z"))
        var metadata = MediaMetadata()
        metadata.captureDate = date
        metadata.utcOffsetSeconds = 9 * 3600
        metadata.make = "Sony"
        metadata.model = "ILCE-7M4"
        metadata.latitude = 35.6762
        metadata.longitude = 139.6503

        let saved = MediaPlaces.SavedNames(["35.676,139.650": "Tokyo"])
        let source = URL(fileURLWithPath: "/tmp/DSC01234.ARW")
        let fallbackUTC = try #require(TimeZone(secondsFromGMT: 0))
        let context = TextTokenContext(
            source: source,
            metadata: metadata,
            savedPlaces: saved,
            index: 7,
            fallbackTimeZone: fallbackUTC
        )

        let res = TextTokens.resolve("{date} {time} · {place} · {name} · {camera} · #{index}", in: context)
        #expect(!res.hasIssues)
        #expect(res.issues.isEmpty)
        #expect(res.text == "2026-07-14 01:15 · Tokyo · DSC01234 · Sony ILCE-7M4 · #7")

        let custom = TextTokens.resolve("{date:yyyy/MM/dd} {time:HH:mm:ss}", in: context)
        #expect(!custom.hasIssues)
        #expect(custom.text == "2026/07/14 01:15:00")

        // A file that doesn't say its time zone uses the one it was opened in, and keeps it when saved.
        metadata.utcOffsetSeconds = nil
        for (hours, text) in [(-5, "2026-07-13 11:15"), (9, "2026-07-14 01:15")] {
            let zone = try #require(TimeZone(secondsFromGMT: hours * 3600))
            let opened = TextTokenContext(source: source, metadata: metadata, fallbackTimeZone: zone)
            let reopened = try JSONDecoder().decode(TextTokenContext.self, from: JSONEncoder().encode(opened))
            #expect(reopened == opened)
            #expect(TextTokens.resolve("{date} {time}", in: reopened).text == text)
        }

        // What a file doesn't know stays empty and is reported. The date it was copied isn't when it was taken, and
        // coordinates are never written in place of a name.
        var undated = MediaMetadata()
        undated.fileCreationDate = Date(timeIntervalSince1970: 1_700_000_000)
        undated.latitude = 32.715
        undated.longitude = -117.161
        let missing: [TextTokens.Issue] = [
            .empty(.date, raw: "{date}"), .empty(.time, raw: "{time}"),
            .empty(.place, raw: "{place}"), .empty(.camera, raw: "{camera}"),
        ]
        let elsewhere = MediaPlaces.SavedNames(["32.715,-117.161": "San Diego"])
        for (name, facts, places) in [("undated.jpg", undated as MediaMetadata?, MediaPlaces.SavedNames()),
                                      ("holiday.mkv", nil, elsewhere)] {
            let file = URL(fileURLWithPath: "/tmp/\(name)")
            let unknown = TextTokenContext(source: file, metadata: facts, savedPlaces: places, index: 1)
            let result = TextTokens.resolve("{date}|{time}|{place}|{camera}|{name}|{index}", in: unknown)
            #expect(result.text == "||||\(file.deletingPathExtension().lastPathComponent)|1")
            #expect(result.issues == missing, "\(name)")
        }

        // A recording's title. Spaces alone are no title.
        let titled = TextTokens.resolve("{title} — {camera}", in: TextTokenContext(camera: "FaceTime HD", title: "Demo Launch"))
        #expect(titled.text == "Demo Launch — FaceTime HD" && !titled.hasIssues)
        let untitled = TextTokens.resolve("Header: {title}", in: TextTokenContext(fileName: "take-1", title: "   "))
        #expect(untitled.text == "Header: " && untitled.issues == [.empty(.title, raw: "{title}")])
    }

    @Test(.fastTest) func transientContextIsExcludedFromRecipesHistoryAndAutomation() throws {
        var overlay = TextOverlay(kind: .text)
        overlay.content = "{date} {place}"

        var before = Grade()
        before.textOverlays = [overlay]
        var after = before
        after.textTokenContext = TextTokenContext(
            fileName: "IMG_1",
            captureDate: Date(timeIntervalSince1970: 1_750_000_000),
            captureUTCOffsetSeconds: 3600,
            fallbackTimeZoneSeconds: 0,
            savedPlaceName: "Kyoto",
            camera: "Sony A7IV",
            index: 4
        )

        // History sees no edit when only textTokenContext changes.
        let change = EditHistoryChange(media: URL(fileURLWithPath: "/tmp/IMG_1.jpg"), before: before, after: after)
        #expect(change.inferredScope == nil)

        // Automation sees no step when only textTokenContext changes.
        let step = try AutomationStep.capture(before: before, after: after, title: "No-op")
        #expect(step == nil)

        // PortableEditRecipe encoding does not contain textTokenContext or resolved values.
        let recipe = try PortableEditRecipe(name: "Tokens", grade: after, groups: [.text])
        let encoded = try JSONEncoder().encode(recipe)
        let text = try #require(String(data: encoded, encoding: .utf8))
        #expect(!text.contains("textTokenContext"))
        #expect(!text.contains("Kyoto"))
        #expect(!text.contains("Sony A7IV"))
        #expect(text.contains("{date} {place}"))
    }

    @Test(.fastTest) func previewAndExportMatchPixelsForEXIFDateAndOffset() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lutty-tokens-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let input = dir.appendingPathComponent("tokyo.jpg")
        // 2026-07-14 01:15:00 +09:00 is 2026-07-13 16:15:00 UTC -> proves +09:00 offset is respected.
        try writePicture(makePicture(width: 64, height: 36) { _, _ in (26, 31, 41) }, to: input, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:07:14 01:15:00",
                                             kCGImagePropertyExifOffsetTimeOriginal: "+09:00"],
        ])

        let engine = GradeEngine()
        let metadata = try await MediaMetadataReader.read(input)
        #expect(metadata.utcOffsetSeconds == 9 * 3600)

        var overlay = TextOverlay(kind: .text)
        overlay.content = "{date} {time}"
        overlay.fontName = "Menlo-Regular"
        overlay.fontScale = 0.22
        overlay.position = CGPoint(x: 0.5, y: 0.5)

        var grade = Grade()
        grade.textOverlays = [overlay]
        grade.textTokenContext = TextTokenContext(
            source: input,
            metadata: metadata,
            fallbackTimeZone: try #require(TimeZone(secondsFromGMT: 0))
        )

        let source = try engine.openStill(input)
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 36)
        let plan = try await ProductionExport.plan(
            source: input, grade: grade,
            destination: dir.appendingPathComponent("out.png"),
            preset: "custom", aspect: "keep", settings: ["format": "png"]
        )
        let viewer = ViewerRenderFrame(
            source: source, grade: grade, time: nil, bounds: bounds,
            zoom: 1, pan: .zero, usesLanczos: true, exportPlan: nil
        ).image(using: engine)
        let exported = ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true)

        let diff = Self.maxChannelDiff(viewer, exported, in: bounds, engine: engine)
        #expect(diff <= 0.002, "Viewer and export differ by \(diff)")

        // Verify the rendered glyphs match literal "2026-07-14 01:15" (not UTC "2026-07-13 16:15").
        var literalGrade = Grade()
        var literalOverlay = overlay
        literalOverlay.content = "2026-07-14 01:15"
        literalGrade.textOverlays = [literalOverlay]
        let literalRender = ProductionExport.render(source, plan: plan, grade: literalGrade, engine: engine, opaque: true)
        #expect(Self.maxChannelDiff(exported, literalRender, in: bounds, engine: engine) <= 0.002)

        #expect(Self.maxChannelDiff(exported, source, in: bounds, engine: engine) > 0.1)

        // Safety net: preparedGrade populates textTokenContext when nil.
        var unprimed = Grade()
        unprimed.textOverlays = [overlay]
        let prepared = try await engine.preparedGrade(for: input, with: unprimed)
        #expect(prepared.textTokenContext?.captureUTCOffsetSeconds == 9 * 3600)
        let safetyRender = ProductionExport.render(source, plan: plan, grade: prepared, engine: engine, opaque: true)
        #expect(Self.maxChannelDiff(exported, safetyRender, in: bounds, engine: engine) <= 0.002)
    }

    @Test(.tags(.media), .mediaTest) func frameCaptureResolvesTokensOnActiveAndRetainedGapFrames() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "lutty-tokens-video-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appending(path: "clip.mov")
        let width = 64
        let height = 36
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        try await writeTestVideo(
            to: clip,
            width: width,
            height: height,
            frameRate: .rate30,
            frameCount: 30,
            colorForFrame: { _ in (24, 32, 48) }
        )

        let sourceDuration = CMTime(value: 30, timescale: 30)
        let date = try #require(ISO8601DateFormatter().date(from: "2026-07-13T16:15:00Z"))
        var overlay = TextOverlay(kind: .text)
        overlay.content = "{date} {place}"
        overlay.fontName = "Menlo-Regular"
        overlay.fontScale = 0.22
        overlay.position = CGPoint(x: 0.5, y: 0.5)
        overlay.opacity = 1

        var tokenGrade = Grade()
        tokenGrade.timeline.rippleDelete = false
        let midIDRaw = tokenGrade.splitTimeline(at: CMTime(value: 9, timescale: 30), sourceDuration: sourceDuration)
        let midID = try #require(midIDRaw)
        let tailIDRaw = tokenGrade.splitTimeline(at: CMTime(value: 18, timescale: 30), sourceDuration: sourceDuration)
        _ = try #require(tailIDRaw)
        let deletedMid = tokenGrade.deleteTimelineSegment(id: midID, sourceDuration: sourceDuration.seconds)
        #expect(deletedMid)
        tokenGrade.textOverlays = [overlay]
        tokenGrade.textTokenContext = TextTokenContext(
            fileName: "clip",
            captureDate: date,
            captureUTCOffsetSeconds: 9 * 3600,
            fallbackTimeZoneSeconds: 0,
            savedPlaceName: "Tokyo"
        )

        var literalGrade = tokenGrade
        var literalOverlay = overlay
        literalOverlay.content = "2026-07-14 Tokyo"
        literalGrade.textOverlays = [literalOverlay]
        literalGrade.textTokenContext = nil

        var noTextGrade = tokenGrade
        noTextGrade.textOverlays = []

        let engine = GradeEngine()
        let activeTime = CMTime(value: 3, timescale: 30)
        let gapTime = CMTime(value: 14, timescale: 30)

        let activeRaw = try await engine.editedVideoFrameWithOwner(from: clip, at: activeTime, with: tokenGrade)
        let gapRaw = try await engine.editedVideoFrameWithOwner(from: clip, at: gapTime, with: tokenGrade)
        #expect(!activeRaw.isGap)
        #expect(gapRaw.isGap)

        let activeToken = try await engine.captureVideoFrame(from: clip, at: activeTime, with: tokenGrade)
        let activeLiteral = try await engine.captureVideoFrame(from: clip, at: activeTime, with: literalGrade)
        let activePlain = try await engine.captureVideoFrame(from: clip, at: activeTime, with: noTextGrade)
        #expect(Self.maxChannelDiff(activeToken.image, activeLiteral.image, in: bounds, engine: engine) <= 0.002)
        #expect(Self.maxChannelDiff(activeToken.image, activePlain.image, in: bounds, engine: engine) > 0.1)

        let gapToken = try await engine.captureVideoFrame(from: clip, at: gapTime, with: tokenGrade)
        let gapLiteral = try await engine.captureVideoFrame(from: clip, at: gapTime, with: literalGrade)
        let gapPlain = try await engine.captureVideoFrame(from: clip, at: gapTime, with: noTextGrade)
        #expect(Self.maxChannelDiff(gapToken.image, gapLiteral.image, in: bounds, engine: engine) <= 0.002)
        #expect(Self.maxChannelDiff(gapToken.image, gapPlain.image, in: bounds, engine: engine) > 0.1)

        // Retained gap frame also populates textTokenContext via safety net when nil.
        var unprimedGapGrade = tokenGrade
        var nameOverlay = overlay
        nameOverlay.content = "{name}"
        unprimedGapGrade.textOverlays = [nameOverlay]
        unprimedGapGrade.textTokenContext = nil

        var literalNameGapGrade = unprimedGapGrade
        var literalNameOverlay = overlay
        literalNameOverlay.content = "clip"
        literalNameGapGrade.textOverlays = [literalNameOverlay]

        let gapSafety = try await engine.captureVideoFrame(from: clip, at: gapTime, with: unprimedGapGrade)
        let gapSafetyLiteral = try await engine.captureVideoFrame(from: clip, at: gapTime, with: literalNameGapGrade)
        #expect(Self.maxChannelDiff(gapSafety.image, gapSafetyLiteral.image, in: bounds, engine: engine) <= 0.002)
    }

    // MARK: - Helpers

    /// The largest difference between two pictures in any colour of any pixel, from 0 to 1.
    private static func maxChannelDiff(_ a: CIImage, _ b: CIImage, in bounds: CGRect, engine: GradeEngine) -> Double {
        let pairs = zip(RenderedPixels(a, canvas: bounds, engine: engine).all, RenderedPixels(b, canvas: bounds, engine: engine).all)
        let largest = pairs.map { max(abs($0.r - $1.r), abs($0.g - $1.g), abs($0.b - $1.b)) }.max() ?? 255
        return Double(largest) / 255
    }
}
