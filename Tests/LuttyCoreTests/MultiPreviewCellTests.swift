import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MultiPreviewCellTests {
    @Test func cellsHoldTheirLastFrameWhenTheTransportPassesTheirEnd() {
        #expect(MultiPreviewCell.time(forTransport: 2, duration: 10) == 2)
        #expect(MultiPreviewCell.time(forTransport: -1, duration: 10) == 0)
        #expect(MultiPreviewCell.time(forTransport: 12, duration: 10) == 10 - MultiPreviewCell.holdMargin)
        #expect(MultiPreviewCell.time(forTransport: .nan, duration: 10) == 0)
        #expect(MultiPreviewCell.time(forTransport: 3, duration: 0) == 0)
        #expect(MultiPreviewCell.playsForward(fromTransport: 2, duration: 10))
        #expect(!MultiPreviewCell.playsForward(fromTransport: 10, duration: 10))
        #expect(!MultiPreviewCell.playsForward(fromTransport: 0, duration: 0))
    }

    @Test func transportPlaysNativelyForwardAndFollowsOtherwise() {
        let none = PlaybackTransport.Capabilities.none
        let all = PlaybackTransport.Capabilities(fastForward: true, reverse: true, slowReverse: true, fastReverse: true)
        #expect(MultiPreviewCell.transport(playing: false, rate: 1, capabilities: all) == .paused)
        #expect(MultiPreviewCell.transport(playing: true, rate: 0, capabilities: all) == .paused)
        #expect(MultiPreviewCell.transport(playing: true, rate: 1, capabilities: none) == .native(1))
        #expect(MultiPreviewCell.transport(playing: true, rate: 2, capabilities: none) == .native(2))
        #expect(MultiPreviewCell.transport(playing: true, rate: 8, capabilities: none) == .follow)
        #expect(MultiPreviewCell.transport(playing: true, rate: 8, capabilities: all) == .native(8))
        // Reverse always follows the transport, so clips of different lengths stay in step.
        #expect(MultiPreviewCell.transport(playing: true, rate: -1, capabilities: all) == .follow)
    }

    @Test func renderSizeSnapsToStepsAndLimitsTheLongEdge() {
        #expect(MultiPreviewCell.renderSize(points: CGSize(width: 403, height: 227), scale: 2)
            == CGSize(width: 800, height: 448))
        #expect(MultiPreviewCell.renderSize(points: CGSize(width: 3, height: 2), scale: 1) == CGSize(width: 3, height: 2))
        let large = MultiPreviewCell.renderSize(points: CGSize(width: 2000, height: 1000), scale: 2)
        #expect(large.width == 2048 && large.height == 1024)
        #expect(MultiPreviewCell.renderSize(points: CGSize(width: -5, height: CGFloat.nan), scale: 2) == .zero)
    }

    @Test func playingCellsGradeAReducedSourceOnlyWhenItIsLarge() {
        let uhd = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 3840, height: 2160))
        let reduced = MultiPreviewCell.playbackSource(uhd, renderSize: CGSize(width: 400, height: 224))
        #expect(reduced.image.extent.size == CGSize(width: 960, height: 540))
        #expect(abs(reduced.sourceScale - 0.25) < 0.0001)
        let small = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        let kept = MultiPreviewCell.playbackSource(small, renderSize: CGSize(width: 400, height: 224))
        #expect(kept.image.extent == small.extent && kept.sourceScale == 1)
    }

    @Test func audioFollowsTheCurrentFileUntilACellIsSoloedOrMixed() {
        let a = URL(fileURLWithPath: "/clips/a.mov")
        let b = URL(fileURLWithPath: "/clips/b.mov")
        let c = URL(fileURLWithPath: "/clips/c.mov")
        var audio = MultiPreviewAudio()
        #expect(audio.audible(current: a) == [a])
        #expect(audio.currentIsAudible(current: a))
        audio.solo(b)
        #expect(audio.audible(current: a) == [b])
        #expect(!audio.currentIsAudible(current: a))
        audio.mix(c, current: a)
        #expect(audio.audible(current: a) == [b, c])
        audio.mix(b, current: a)
        #expect(audio.audible(current: a) == [c])
        audio.solo(c)
        #expect(audio.followsCurrent)
        // Mixing while following adds to the current file.
        audio.mix(b, current: a)
        #expect(audio.audible(current: a) == [a, b])
        audio.keep([a, c])
        #expect(audio.audible(current: c) == [a])
        audio.keep([c])
        #expect(audio.followsCurrent)
    }

    @Test func cellAudioDefersToTheWorkspacePlayerForTheCurrentFile() {
        let a = URL(fileURLWithPath: "/clips/a.mov")
        let b = URL(fileURLWithPath: "/clips/b.mov")
        var audio = MultiPreviewAudio()
        #expect(!audio.cellIsAudible(a, current: a, transportPlaysCurrent: true, rate: 1, mutedByEdits: false))
        #expect(audio.cellIsAudible(a, current: a, transportPlaysCurrent: false, rate: 1, mutedByEdits: false))
        #expect(!audio.cellIsAudible(b, current: a, transportPlaysCurrent: false, rate: 1, mutedByEdits: false))
        audio.mix(b, current: a)
        #expect(audio.cellIsAudible(b, current: a, transportPlaysCurrent: true, rate: 1, mutedByEdits: false))
        #expect(!audio.cellIsAudible(b, current: a, transportPlaysCurrent: true, rate: 1, mutedByEdits: true))
        #expect(!audio.cellIsAudible(b, current: a, transportPlaysCurrent: true, rate: 4, mutedByEdits: false))
        #expect(!audio.cellIsAudible(b, current: a, transportPlaysCurrent: true, rate: -1, mutedByEdits: false))
    }

    @Test func frameCacheKeysAndEviction() {
        let a = URL(fileURLWithPath: "/clips/a.mov")
        let size = CGSize(width: 64, height: 36)
        let first = MultiPreviewFrameKey(file: a, fingerprint: Data([1]), time: 1.00001, size: size)
        #expect(first == MultiPreviewFrameKey(file: a, fingerprint: Data([1]), time: 1.000014, size: size))
        #expect(first != MultiPreviewFrameKey(file: a, fingerprint: Data([2]), time: 1.00001, size: size))
        #expect(first != MultiPreviewFrameKey(file: a, fingerprint: Data([1]), time: nil, size: size))
        #expect(first != MultiPreviewFrameKey(file: a, fingerprint: Data([1]), time: 1.00001,
                                              size: CGSize(width: 72, height: 36)))
        var cache = MultiPreviewFrameCache<Int>(capacity: 2)
        let keys = (0..<3).map { MultiPreviewFrameKey(file: a, fingerprint: Data(), time: Double($0), size: size) }
        cache.insert(0, for: keys[0])
        cache.insert(1, for: keys[1])
        #expect(cache.value(for: keys[0]) == 0)
        cache.insert(2, for: keys[2])
        #expect(cache.count == 2)
        #expect(cache.value(for: keys[1]) == nil)
        #expect(cache.value(for: keys[0]) == 0 && cache.value(for: keys[2]) == 2)
    }

    /// A paused cell at the export's size shows the export's pixels, letterboxed in a wider cell.
    @Test func pausedCellMatchesExportAndLetterboxes() throws {
        let engine = GradeEngine()
        let source = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.8))
            .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 36))
            .composited(over: CIImage(color: CIColor(red: 0.9, green: 0.4, blue: 0.1))
                .cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36)))
        var grade = Grade()
        grade.picture.exposure = 0.3
        grade.picture.contrast = 0.2
        let size = CGSize(width: 64, height: 36)
        let cell = try #require(MultiPreviewCell.cgImage(for: .init(source: source, grade: grade, time: nil, size: size),
                                                         using: engine))
        let plan = ViewerParityFixtures.plan(width: 64, height: 36, normalizedCrop: CropGeometry.full)
        let export = try #require(engine.context.createCGImage(
            ProductionExport.render(source, plan: plan, grade: grade, engine: engine, opaque: true),
            from: CGRect(origin: .zero, size: size), format: .RGBA8, colorSpace: GradeEngine.sRGB))
        let cellPixels = try Self.pixels(cell)
        let exportPixels = try Self.pixels(export)
        let difference = zip(cellPixels, exportPixels).map { abs(Int($0) - Int($1)) }.max() ?? 0
        #expect(difference <= 2, "cell and export differ by \(difference)/255")

        let wide = try #require(MultiPreviewCell.cgImage(
            for: .init(source: source, grade: grade, time: nil, size: CGSize(width: 128, height: 36)), using: engine))
        let widePixels = try Self.pixels(wide)
        // The left edge is letterbox black; the middle is picture.
        #expect(widePixels[0] == 0 && widePixels[1] == 0 && widePixels[2] == 0)
        let middle = (18 * 128 + 64) * 4
        #expect(widePixels[middle] > 20 || widePixels[middle + 2] > 20)
    }

    private static func pixels(_ image: CGImage) throws -> [UInt8] {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: GradeEngine.sRGB,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        try #require(drawn)
        return bytes
    }

    @Test func dominantAspectStacksLandscapeClipsAndDefaultsMixedPages() {
        let landscape = MultiPreviewLayout.dominantAspect(for: [16.0 / 9.0, 16.0 / 9.0], profileGridFallback: 3.0 / 4.0)
        #expect(abs(landscape - (16.0 / 9.0)) < 0.001)
        // With 2 landscape clips in a 16:9 area, 1 column × 2 rows yields larger picture area than 2×1 tall columns.
        let grid = MultiPreviewLayout.grid(for: 2, in: CGSize(width: 800, height: 600), contentAspect: landscape)
        #expect(grid.columns == 1 && grid.rows == 2)

        // Mixed landscape + portrait falls back to the Profile Grid ratio.
        let mixed = MultiPreviewLayout.dominantAspect(for: [16.0 / 9.0, 9.0 / 16.0], profileGridFallback: 4.0 / 5.0)
        #expect(abs(mixed - 0.8) < 0.001)

        // Empty list falls back to 1.0 (square default).
        #expect(MultiPreviewLayout.dominantAspect(for: []) == 1.0)
    }
}
