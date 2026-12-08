import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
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
    }

    @Test(.fastTest) func missingOffsetUsesInjectedFallbackTimeZone() throws {
        // 2026-07-13 22:30:00 UTC -> in -05:00 it's 2026-07-13 17:30, in +04:00 it's 2026-07-14 02:30
        let date = try #require(ISO8601DateFormatter().date(from: "2026-07-13T22:30:00Z"))
        var metadata = MediaMetadata()
        metadata.captureDate = date
        metadata.utcOffsetSeconds = nil

        let minusFive = try #require(TimeZone(secondsFromGMT: -5 * 3600))
        let plusFour = try #require(TimeZone(secondsFromGMT: 4 * 3600))
        let source = URL(fileURLWithPath: "/tmp/clip.mov")

        let west = TextTokenContext(source: source, metadata: metadata, fallbackTimeZone: minusFive)
        let east = TextTokenContext(source: source, metadata: metadata, fallbackTimeZone: plusFour)

        #expect(TextTokens.resolve("{date} {time}", in: west).text == "2026-07-13 17:30")
        #expect(TextTokens.resolve("{date} {time}", in: east).text == "2026-07-14 02:30")

        // Round-trip through Codable freezes the fallback offset.
        let encoded = try JSONEncoder().encode(east)
        let decoded = try JSONDecoder().decode(TextTokenContext.self, from: encoded)
        #expect(decoded == east)
        #expect(TextTokens.resolve("{date} {time}", in: decoded).text == "2026-07-14 02:30")
    }

    @Test(.fastTest) func escapesUnclosedBracesAndInvalidTokens() throws {
        let date = try #require(ISO8601DateFormatter().date(from: "2026-01-23T12:00:00Z"))
        let context = TextTokenContext(
            fileName: "IMG_001",
            captureDate: date,
            captureUTCOffsetSeconds: 0,
            fallbackTimeZoneSeconds: 0,
            savedPlaceName: "Lisbon",
            camera: "Leica Q3",
            index: 2
        )

        // Escapes
        let escaped = TextTokens.resolve("{{date}} and }} and {{{date}}}", in: context)
        #expect(!escaped.hasIssues)
        #expect(escaped.text == "{date} and } and {2026-01-23}")

        // Unclosed `{` and newline inside braces stay literal; later tokens still resolve
        let unclosed = TextTokens.resolve("Note {draft", in: context)
        #expect(!unclosed.hasIssues)
        #expect(unclosed.text == "Note {draft")

        let nestedUnclosed = TextTokens.resolve("Prefix {open {name}", in: context)
        #expect(!nestedUnclosed.hasIssues)
        #expect(nestedUnclosed.text == "Prefix {open IMG_001")

        let multiline = TextTokens.resolve("Line {date\nstill} {name}", in: context)
        #expect(!multiline.hasIssues)
        #expect(multiline.text == "Line {date\nstill} IMG_001")

        // Empty braces and unknown names
        let unknown = TextTokens.resolve("A {} B {foo} C {DATE} D {name:upper}", in: context)
        #expect(unknown.text == "A  B  C  D ")
        #expect(unknown.issues == [
            .unknown("{}"),
            .unknown("{foo}"),
            .unknown("{DATE}"),
            .unknown("{name:upper}"),
        ])

        // Invalid date/time format patterns: empty, > 64 chars, control character
        let tooLong = String(repeating: "y", count: 65)
        let maxOk = String(repeating: "y", count: 64)
        let invalidPatterns = TextTokens.resolve("{date:} {date:\(tooLong)} {time:HH\u{0007}mm} {date:\(maxOk)}", in: context)
        #expect(invalidPatterns.issues == [
            .unknown("{date:}"),
            .unknown("{date:\(tooLong)}"),
            .unknown("{time:HH\u{0007}mm}"),
        ])
        #expect(!invalidPatterns.text.trimmingCharacters(in: .whitespaces).isEmpty)

        // containsTokens detection
        #expect(!TextTokens.containsTokens("Plain text"))
        #expect(!TextTokens.containsTokens("{{date}}"))
        #expect(!TextTokens.containsTokens("unclosed {date"))
        #expect(!TextTokens.containsTokens("line {date\n}"))
        #expect(TextTokens.containsTokens("{date}"))
        #expect(TextTokens.containsTokens("{{{date}}}"))
        #expect(TextTokens.containsTokens("{}"))
        #expect(TextTokens.containsTokens("{unknown}"))
    }

    @Test(.fastTest) func emptyValuesUndatedAndMKVLikeNilMetadataFlagIssues() throws {
        // Undated metadata with a fileCreationDate must NOT use fileCreationDate for {date}/{time},
        // and coordinates without a saved place name must NOT fall back to coordinates.
        var undated = MediaMetadata()
        undated.fileCreationDate = Date(timeIntervalSince1970: 1_700_000_000)
        undated.latitude = 32.715
        undated.longitude = -117.161
        let undatedContext = TextTokenContext(
            source: URL(fileURLWithPath: "/tmp/undated.jpg"),
            metadata: undated,
            savedPlaces: MediaPlaces.SavedNames(),
            index: 1
        )
        let undatedRes = TextTokens.resolve("{date}|{time}|{place}|{camera}|{name}|{index}", in: undatedContext)
        #expect(undatedRes.text == "||||undated|1")
        #expect(undatedRes.issues == [
            .empty(.date, raw: "{date}"),
            .empty(.time, raw: "{time}"),
            .empty(.place, raw: "{place}"),
            .empty(.camera, raw: "{camera}"),
        ])

        // MKV-like nil metadata: date, time, camera, place empty + flagged; name and index still work.
        let mkvContext = TextTokenContext(
            source: URL(fileURLWithPath: "/tmp/holiday.mkv"),
            metadata: nil,
            savedPlaces: MediaPlaces.SavedNames(["32.715,-117.161": "San Diego"]),
            index: 3
        )
        let mkvRes = TextTokens.resolve("{name} #{index} {date} {time} {camera} {place}", in: mkvContext)
        #expect(mkvRes.text == "holiday #3    ")
        #expect(mkvRes.issues == [
            .empty(.date, raw: "{date}"),
            .empty(.time, raw: "{time}"),
            .empty(.camera, raw: "{camera}"),
            .empty(.place, raw: "{place}"),
        ])

        // Issue Codable round-trip
        let data = try JSONEncoder().encode(mkvRes.issues)
        let decoded = try JSONDecoder().decode([TextTokens.Issue].self, from: data)
        #expect(decoded == mkvRes.issues)

        // Existing presets remain unchanged.
        #expect(TextPreset.dateStamp.overlay().content == "YYYY-MM-DD")
        #expect(TextPreset.cornerNote.overlay().content == "Location")
    }

    @Test(.fastTest) func hitBoundsUseResolvedTextAndEmptyResolvedOverlayHasNoHitTarget() throws {
        let canvas = CGRect(x: 0, y: 0, width: 640, height: 360)
        var shortAndLong = TextOverlay(kind: .text)
        shortAndLong.content = "{camera}"

        let shortContext = TextTokenContext(camera: "X")
        let longContext = TextTokenContext(camera: "Hasselblad X2D 100C Medium Format")
        let emptyContext = TextTokenContext(camera: nil)

        let shortTargets = TextOverlayHitTest.targets(for: [shortAndLong], canvas: canvas, transform: .identity,
                                                      context: shortContext)
        let longTargets = TextOverlayHitTest.targets(for: [shortAndLong], canvas: canvas, transform: .identity,
                                                     context: longContext)
        #expect(shortTargets.count == 1)
        #expect(longTargets.count == 1)
        #expect(longTargets[0].bounds.width > shortTargets[0].bounds.width * 2)
        // Raw tokens stay untouched on the hit target so dragging preserves them.
        #expect(shortTargets[0].overlay.content == "{camera}")
        #expect(longTargets[0].overlay.content == "{camera}")

        // Empty-resolved and whitespace-only overlays produce no hit target while keeping raw content.
        let emptyTargets = TextOverlayHitTest.targets(for: [shortAndLong], canvas: canvas, transform: .identity,
                                                      context: emptyContext)
        #expect(emptyTargets.isEmpty)
        #expect(shortAndLong.content == "{camera}")

        var spaced = TextOverlay(kind: .text)
        spaced.content = "   {place}   "
        #expect(TextOverlayHitTest.targets(for: [spaced], canvas: canvas, transform: .identity,
                                           context: emptyContext).isEmpty)

        // Title card with empty-resolved text still renders its background, with no glyphs and no hit target.
        var titleCard = TextOverlay(kind: .title)
        titleCard.content = "{place}"
        titleCard.background = OverlayColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1)
        #expect(TextOverlayHitTest.targets(for: [titleCard], canvas: canvas, transform: .identity,
                                           context: emptyContext).isEmpty)
        let engine = GradeEngine()
        let black = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 32, height: 18))
        let rendered = engine.compositeText(over: black, overlays: [titleCard], context: emptyContext)
        let pixel = Self.rgbaPixels(rendered, in: black.extent, engine: engine)
        #expect(pixel[2] > 180) // blue channel from the title card background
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
        try Self.writeJPEG(
            to: input,
            width: 64,
            height: 36,
            exifDateTimeOriginal: "2026:07:14 01:15:00",
            exifOffsetTimeOriginal: "+09:00"
        )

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

        // Safety net: preparedGrade populates textTokenContext when nil.
        var unprimed = Grade()
        unprimed.textOverlays = [overlay]
        let prepared = try await engine.preparedGrade(for: input, with: unprimed)
        #expect(prepared.textTokenContext?.captureUTCOffsetSeconds == 9 * 3600)
        let safetyRender = ProductionExport.render(source, plan: plan, grade: prepared, engine: engine, opaque: true)
        #expect(Self.maxChannelDiff(exported, safetyRender, in: bounds, engine: engine) <= 0.002)
    }

    @Test(.fastTest) func oneDateOverlayProducesThreeDistinctRendersAcrossThreeStills() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lutty-tokens-three-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dates = [
            ("day1.jpg", "2025:01:11 10:00:00"),
            ("day2.jpg", "2025:06:22 10:00:00"),
            ("day3.jpg", "2026:12:30 10:00:00"),
        ]
        let engine = GradeEngine()
        let bounds = CGRect(x: 0, y: 0, width: 64, height: 36)
        var overlay = TextOverlay(kind: .watermark)
        overlay.content = "{date}"
        overlay.fontName = "Menlo-Regular"
        overlay.fontScale = 0.25
        overlay.position = CGPoint(x: 0.5, y: 0.5)
        overlay.opacity = 1

        var baseGrade = Grade()
        baseGrade.textOverlays = [overlay]

        var renders: [[UInt8]] = []
        for (name, exifDate) in dates {
            let file = dir.appendingPathComponent(name)
            try Self.writeJPEG(to: file, width: 64, height: 36,
                               exifDateTimeOriginal: exifDate, exifOffsetTimeOriginal: "+00:00")
            let prepared = try await engine.preparedGrade(for: file, with: baseGrade)
            let source = try engine.openStill(file)
            let rendered = engine.render(source, with: prepared)
            renders.append(Self.rgbaPixels(rendered, in: bounds, engine: engine))
        }

        #expect(renders[0] != renders[1])
        #expect(renders[1] != renders[2])
        #expect(renders[0] != renders[2])
    }

    @Test(.fastTest) func validatesUTS35DatePatternsAndQuotedLiterals() throws {
        // 2026-07-14 01:15:00 +09:00
        let date = try #require(ISO8601DateFormatter().date(from: "2026-07-13T16:15:00Z"))
        let context = TextTokenContext(
            captureDate: date,
            captureUTCOffsetSeconds: 9 * 3600,
            fallbackTimeZoneSeconds: 0
        )

        let invalid = [
            "{date:yyyy'}",
            "{date:foo}",
            "{date:invalid}",
            "{date:   }",
            "{date:---}",
            "{date:'hello'}",
            "{time:foo}",
            "{time:''}",
        ]
        for token in invalid {
            let res = TextTokens.resolve(token, in: context)
            #expect(res.text.isEmpty, "Expected empty output for \(token), got \(res.text)")
            #expect(res.issues == [.unknown(token)], "Expected .unknown for \(token), got \(res.issues)")
        }

        // Valid quoted literals with field symbols and escaped apostrophes.
        let quoted = TextTokens.resolve("{date:yyyy 'at' HH:mm}", in: context)
        #expect(!quoted.hasIssues)
        #expect(quoted.text == "2026 at 01:15")

        let escapedQuote = TextTokens.resolve("{date:yyyy''MM}", in: context)
        #expect(!escapedQuote.hasIssues)
        #expect(escapedQuote.text == "2026'07")

        let innerEscapedQuote = TextTokens.resolve("{time:HH 'o''clock'}", in: context)
        #expect(!innerEscapedQuote.hasIssues)
        #expect(innerEscapedQuote.text == "01 o'clock")
    }

    @Test(.fastTest) func initializerFallbackTimeZoneAndWhitespaceStemNormalization() throws {
        let winter = try #require(ISO8601DateFormatter().date(from: "2026-01-15T12:00:00Z"))
        let summer = try #require(ISO8601DateFormatter().date(from: "2026-07-15T12:00:00Z"))

        let winterContext = TextTokenContext(captureDate: winter)
        let summerContext = TextTokenContext(captureDate: summer)
        let undatedContext = TextTokenContext()

        #expect(winterContext.fallbackTimeZoneSeconds == TimeZone.current.secondsFromGMT(for: winter))
        #expect(summerContext.fallbackTimeZoneSeconds == TimeZone.current.secondsFromGMT(for: summer))
        #expect(undatedContext.fallbackTimeZoneSeconds == TimeZone.current.secondsFromGMT())

        let explicitOffset = TextTokenContext(captureDate: summer, fallbackTimeZoneSeconds: -7 * 3600)
        #expect(explicitOffset.fallbackTimeZoneSeconds == -7 * 3600)

        let whitespaceStem = TextTokenContext(source: URL(fileURLWithPath: "/tmp/   .jpg"), metadata: nil)
        #expect(whitespaceStem.fileName == nil)
        let paddedStem = TextTokenContext(source: URL(fileURLWithPath: "/tmp/  frame_01  .jpg"), metadata: nil)
        #expect(paddedStem.fileName == "frame_01")
    }

    @Test(.fastTest) func titleTokenResolvesReportsEmptyAndRoundTripsCodable() throws {
        let withTitle = TextTokenContext(fileName: "take-1", camera: "FaceTime HD", title: "Demo Launch")
        let resolved = TextTokens.resolve("{title} — {camera}", in: withTitle)
        #expect(!resolved.hasIssues)
        #expect(resolved.text == "Demo Launch — FaceTime HD")

        // Codable round-trip preserves `title`
        let encoded = try JSONEncoder().encode(withTitle)
        let decoded = try JSONDecoder().decode(TextTokenContext.self, from: encoded)
        #expect(decoded == withTitle)
        #expect(decoded.title == "Demo Launch")

        // Missing or whitespace-only title produces `.empty(.title, raw: "{title}")`
        let emptyCtx = TextTokenContext(fileName: "take-1", title: "   ")
        #expect(emptyCtx.title == nil)
        let missingRes = TextTokens.resolve("Header: {title}", in: emptyCtx)
        #expect(missingRes.text == "Header: ")
        #expect(missingRes.issues == [.empty(.title, raw: "{title}")])

        // Legacy JSON without `title` decodes cleanly with `title == nil`
        let legacyJSON = #"{"fileName":"clip","fallbackTimeZoneSeconds":0}"#
        let legacyDecoded = try JSONDecoder().decode(TextTokenContext.self, from: Data(legacyJSON.utf8))
        #expect(legacyDecoded.fileName == "clip")
        #expect(legacyDecoded.title == nil)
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

    private static func writeJPEG(
        to url: URL,
        width: Int,
        height: Int,
        exifDateTimeOriginal: String,
        exifOffsetTimeOriginal: String?
    ) throws {
        let colorSpace = GradeEngine.sRGB
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw LuttyError.message("Could not allocate bitmap context.")
        }
        ctx.setFillColor(CGColor(colorSpace: colorSpace, components: [0.1, 0.12, 0.16, 1])!)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LuttyError.message("Could not create JPEG destination.")
        }
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: exifDateTimeOriginal]
        if let exifOffsetTimeOriginal {
            exif[kCGImagePropertyExifOffsetTimeOriginal] = exifOffsetTimeOriginal
        }
        let props: [CFString: Any] = [kCGImagePropertyExifDictionary: exif]
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            throw LuttyError.message("Could not finalize JPEG.")
        }
    }

    private static func rgbaPixels(_ image: CIImage, in bounds: CGRect, engine: GradeEngine) -> [UInt8] {
        let width = Int(bounds.width)
        let height = Int(bounds.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            engine.context.render(image, toBitmap: bytes.baseAddress!, rowBytes: width * 4,
                                  bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
        }
        return pixels
    }

    private static func maxChannelDiff(_ a: CIImage, _ b: CIImage, in bounds: CGRect, engine: GradeEngine) -> Double {
        let pa = rgbaPixels(a, in: bounds, engine: engine)
        let pb = rgbaPixels(b, in: bounds, engine: engine)
        var maxDiff = 0
        for (x, y) in zip(pa, pb) {
            maxDiff = max(maxDiff, abs(Int(x) - Int(y)))
        }
        return Double(maxDiff) / 255.0
    }
}
