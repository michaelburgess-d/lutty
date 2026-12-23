import CoreImage
import Foundation
@testable import LuttyCore
import LuttyTestSupport
import os
import Testing

/// What the preview keeps, measures again and opens. No footage is decoded.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PreviewAppTests {
    private let videoURL = URL(fileURLWithPath: "/clips/interview.mp4")

    @Test func editHistoryPreservesAutoAcrossRenderingUndoRedoAndInvalidatesOnInputChange() throws {
        var base = Grade()
        base.input = .slog3Cine
        base.rendering = .standard
        base.autoMode = .auto
        let measured = AutoAdjustment(mode: .auto, scope: .clip, sampleCount: 1, exposureStops: 0.75)
        base.autoAdjustment = measured

        var punchy = base
        punchy.rendering = .punchy

        var history = EditHistory()
        let recordedRendering = history.record([.init(media: videoURL, before: base, after: punchy)],
                                               label: "Change Log Rendering", scope: .styles)
        #expect(recordedRendering)

        let undone = try #require(history.perform(.undo, current: { _ in punchy }) { _ in .unmarked })
        let restoredStandard = try #require(undone.grades[videoURL])
        #expect(restoredStandard.rendering == .standard)
        #expect(restoredStandard.autoAdjustment == measured)

        let redone = try #require(history.perform(.redo, current: { _ in restoredStandard }) { _ in .unmarked })
        let restoredPunchy = try #require(redone.grades[videoURL])
        #expect(restoredPunchy.rendering == .punchy)
        #expect(restoredPunchy.autoAdjustment == measured)

        var display = restoredPunchy
        display.input = .display
        let recordedInput = history.record([.init(media: videoURL, before: restoredPunchy, after: display)],
                                           label: "Change Input Profile", scope: .styles)
        #expect(recordedInput)
        let inputUndo = try #require(history.perform(.undo, current: { _ in display }) { _ in .unmarked })
        let restoredInput = try #require(inputUndo.grades[videoURL])
        #expect(restoredInput.input == .slog3Cine)
        #expect(restoredInput.autoAdjustment == nil)

        var withTech = restoredPunchy
        withTech.technicalLook = Cube(stock: .warm)
        var techHistory = EditHistory()
        let recordedLUT = techHistory.record([.init(media: videoURL, before: restoredPunchy, after: withTech)],
                                             label: "Change Technical Look", scope: .styles)
        #expect(recordedLUT)
        let techUndo = try #require(techHistory.perform(.undo, current: { _ in withTech }) { _ in .unmarked })
        let restoredTechnical = try #require(techUndo.grades[videoURL])
        #expect(restoredTechnical.technicalLook == nil)
        #expect(restoredTechnical.autoAdjustment == nil)

        var toneOnly = restoredPunchy
        toneOnly.autoMode = .tone
        var autoHistory = EditHistory()
        let recordedAuto = autoHistory.record([.init(media: videoURL, before: restoredPunchy, after: toneOnly)],
                                               label: "Change Auto", scope: .styles)
        #expect(recordedAuto)
        let autoUndo = try #require(autoHistory.perform(.undo, current: { _ in toneOnly }) { _ in .unmarked })
        #expect(autoUndo.grades[videoURL]?.autoMode == .auto)
        #expect(autoUndo.grades[videoURL]?.autoAdjustment == nil)
    }

    @Test func stillDefaultInputAlwaysDisplayEvenWithLogFolderDefault() async throws {
        let stillURLs = [
            URL(fileURLWithPath: "/folder/photo.jpg"),
            URL(fileURLWithPath: "/folder/raw.arw"),
            URL(fileURLWithPath: "/folder/graphic.png"),
            URL(fileURLWithPath: "/folder/iphone.heic"),
        ]
        for url in stillURLs {
            #expect(PreviewMedia.defaultInput(for: url, inherited: .slog3Cine) == .display)
            #expect(PreviewMedia.defaultInput(for: url, inherited: .slog3Gamut3) == .display)
            #expect(PreviewMedia.defaultInput(for: url, inherited: nil) == .display)
        }

        // Videos still honor inherited log folder defaults and MediaFiles fallback.
        #expect(PreviewMedia.defaultInput(for: videoURL, inherited: .slog3Cine) == .slog3Cine)
        #expect(PreviewMedia.defaultInput(for: videoURL, inherited: .slog3Gamut3) == .slog3Gamut3)
        #expect(PreviewMedia.defaultInput(for: videoURL, inherited: nil) == .display)
        let knownLog = URL(fileURLWithPath: "/folder/SLog3-Cine-MovingChart.mp4")
        #expect(PreviewMedia.defaultInput(for: knownLog, inherited: nil) == .slog3Cine)

        // Confirm preview default agrees with export's preparedGrade for stills.
        let engine = GradeEngine()
        var logGrade = Grade()
        logGrade.input = .slog3Cine
        logGrade.autoMode = .off
        let prepared = try await engine.preparedGrade(for: stillURLs[0], with: logGrade)
        #expect(prepared.input == .display)
        #expect(prepared.input == PreviewMedia.defaultInput(for: stillURLs[0], inherited: .slog3Cine))
    }

    @Test func reducedPreviewsAreKeptByFileAndSettingsAndTheNearestOnesLongest() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyRawPreview-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let raw = folder.appending(path: "a.arw"), small = folder.appending(path: "small.jpg")
        let large = (0..<4).map { folder.appending(path: "large\($0).jpg") }
        for file in [raw, small] + large { try Data(file.lastPathComponent.utf8).write(to: file) }

        let engine = GradeEngine()
        let developed = OSAllocatedUnfairLock(initialState: 0)
        // Room for three pictures of 10 by 10.
        let store = RawPreviewStore(byteLimit: 2_400) { url, _, _, _ in
            developed.withLock { $0 += 1 }
            let edge = url.lastPathComponent.hasPrefix("large") ? 40 : 10
            return StillPreview(image: CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10)),
                                fullSize: CGSize(width: edge, height: edge))
        }
        for _ in 0..<2 {
            _ = try store.openStill(.init(raw), using: engine)
            _ = try store.openStill(.init(raw, lensCorrection: false), using: engine)
            _ = try store.openStill(.init(raw, input: .cameraRaw), using: engine)
        }
        #expect(developed.withLock { $0 } == 3)
        // A changed file is developed again, and so is one that was dropped from memory.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                              ofItemAtPath: raw.path)
        #expect(store.ready(.init(raw)) == nil)
        _ = try store.openStill(.init(raw), using: engine)
        #expect(developed.withLock { $0 } == 4)
        store.clear()
        _ = try store.openStill(.init(raw), using: engine)
        #expect(developed.withLock { $0 } == 5)
        // A photo that opens at its own size is opened every time.
        for _ in 0..<2 { _ = try store.openStill(.init(small), using: engine) }
        #expect(developed.withLock { $0 } == 7)

        // Pictures near the one in view stay although others were used since.
        store.clear()
        _ = try store.openStill(.init(large[0]), using: engine)
        store.prepare([], keeping: .init(large[0]), using: engine)
        for file in large.dropFirst() { _ = try store.openStill(.init(file), using: engine) }
        #expect(large.map { store.ready(.init($0)) != nil } == [true, false, true, true])
    }

    /// The camera's own picture is shown first, so it must not move or change colour when the exact one replaces it.
    @MainActor @Test func theCamerasPictureMatchesTheExactPreview() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyCameraPicture-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let engine = GradeEngine()
        let sRGB = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        // Different in every corner, so a turned or mirrored picture fails.
        func scene(_ width: CGFloat, _ height: CGFloat) -> CIImage {
            let frame = CGRect(x: 0, y: 0, width: width, height: height)
            func patch(_ color: CIColor, _ x: CGFloat, _ y: CGFloat) -> CIImage {
                CIImage(color: color).cropped(to: CGRect(x: x * width, y: y * height, width: width / 2, height: height / 2))
            }
            return patch(CIColor(red: 0.8, green: 0.2, blue: 0.1), 0, 0)
                .composited(over: patch(CIColor(red: 0.1, green: 0.6, blue: 0.3), 0.5, 0))
                .composited(over: patch(CIColor(red: 0.2, green: 0.3, blue: 0.9), 0, 0.5))
                .composited(over: CIImage(color: CIColor(red: 0.9, green: 0.8, blue: 0.6))).cropped(to: frame)
        }
        func colours(_ image: CIImage) -> [Float] {
            var pixels = [Float](repeating: 0, count: 8 * 8 * 4)
            let small = image.transformed(by: CGAffineTransform(scaleX: 8 / image.extent.width, y: 8 / image.extent.height))
            engine.context.render(small, toBitmap: &pixels, rowBytes: 8 * 16, bounds: CGRect(x: 0, y: 0, width: 8, height: 8),
                                  format: .RGBAf, colorSpace: sRGB)
            return pixels
        }
        func difference(_ a: CIImage, _ b: CIImage) -> Float {
            let a = colours(a), b = colours(b)
            return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count)
        }
        /// A sideways photo with a second picture listed in a multi-picture segment, as cameras write it.
        func photo(_ name: String, preview: CIImage) throws -> URL {
            let turned = scene(3_200, 1_600).settingProperties([kCGImagePropertyOrientation: 6])
            let main = try #require(engine.context.jpegRepresentation(of: turned, colorSpace: sRGB))
            let extra = try #require(engine.context.jpegRepresentation(of: preview, colorSpace: sRGB))
            func bytes(_ value: Int, _ count: Int) -> [UInt8] {
                (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
            }
            let pictures = bytes(0x030000, 4) + bytes(main.count + 66, 4) + bytes(0, 8)
                + bytes(0x010002, 4) + bytes(extra.count, 4) + bytes(main.count + 66 - 10, 4) + bytes(0, 4)
            let list = [0x4D, 0x4D, 0, 42] + bytes(8, 4) + bytes(1, 2)
                + bytes(0xB002, 2) + bytes(7, 2) + bytes(32, 4) + bytes(26, 4) + bytes(0, 4) + pictures
            var file = Data([0xFF, 0xD8, 0xFF, 0xE2] + bytes(64, 2) + [0x4D, 0x50, 0x46, 0] + list)
            file.append(main.dropFirst(2))
            file.append(extra)
            let url = folder.appending(path: name)
            try file.write(to: url)
            return url
        }

        let store = RawPreviewStore()
        let request = try RawPreviewStore.Request(photo("a.jpg", preview: scene(1_200, 600)))
        let early = try #require(store.provisional(request)), exact = try store.openStill(request, using: engine)
        #expect(exact.fullSize == CGSize(width: 1_600, height: 3_200))
        #expect(early.fullSize == exact.fullSize && early.image.extent == exact.image.extent)
        #expect(difference(early.image, exact.image) < 0.02)
        // The viewer waits a moment for it, and gets it afterwards when the disk is slow.
        guard case .ready = store.provisional(request, within: .seconds(20), late: { _ in Issue.record("It came twice.") }) else {
            Issue.record("The camera's picture did not come.")
            return
        }
        let late = await withCheckedContinuation { (continuation: CheckedContinuation<StillPreview?, Never>) in
            let found = store.provisional(request, within: .nanoseconds(0)) { continuation.resume(returning: $0) }
            if case .reading = found { return }
            continuation.resume(returning: nil)
        }
        #expect(late?.image.extent == exact.image.extent)
        // For the pictures ahead it is read before anyone asks, so it is there at once however slow developing is.
        let slow = RawPreviewStore(byteLimit: 1) { _, _, _, _ in throw CancellationError() }
        slow.prepare([request], using: engine)
        let limit = ContinuousClock.now + .seconds(20)
        var isAhead = false
        while !isAhead, ContinuousClock.now < limit {
            if case .ready = slow.provisional(request, within: .nanoseconds(0), late: { _ in }) { isAhead = true }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(isAhead)
        // One that shows another part of the scene would jump.
        #expect(try store.provisional(.init(photo("b.jpg", preview: scene(1_200, 800)))) == nil)

        // macOS draws a RAW in other colours. They are learnt from one photo and used on the next.
        func developed(_ image: CIImage) -> CIImage {
            image.applyingFilter("CIGammaAdjust", parameters: ["inputPower": 1.4])
                .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0.8])
        }
        let first = scene(1_200, 600).clampedToExtent().applyingGaussianBlur(sigma: 150).cropped(to: CGRect(x: 0, y: 0, width: 1_200, height: 600))
        let next = first.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.4])
        let match = try #require(CameraColourMatch(camera: first, exact: developed(first), using: engine))
        let matched = try #require(match.apply(to: next))
        #expect(difference(next, developed(next)) > 0.05)
        #expect(difference(matched, developed(next)) < 0.01)
    }
}
