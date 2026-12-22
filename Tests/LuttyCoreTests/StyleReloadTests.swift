import CoreImage
import Foundation
import LuttyTestSupport
import Testing
import simd
@testable import LuttyCore

// Imported creative, technical and layer style files replaced on disk at the same path. The app reloads them under
// the same identity (`Cube.reloaded`) and refreshes every grade that links them (`Grade.refreshingStyles`).

private func reloadFolder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "LuttyStyleReloadTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A size-2 `.cube` of a per-channel gain and offset. Every value prints as `d.dddddd`, so two tables of the same
/// size have the same byte count and an in-place rewrite keeps the file's length.
private func gainCube(_ gain: SIMD3<Float>, _ offset: SIMD3<Float> = .zero) -> Data {
    var lines = ["LUT_3D_SIZE 2"]
    for b in 0...1 { for g in 0...1 { for r in 0...1 {
        let out = simd_clamp(SIMD3(Float(r), Float(g), Float(b)) * gain + offset, .zero, SIMD3(repeating: 0.999999))
        lines.append(String(format: "%.6f %.6f %.6f", out.x, out.y, out.z))
    } } }
    return Data((lines.joined(separator: "\n") + "\n").utf8)
}

/// Rewrites the file through its existing inode, as an editor that saves in place does.
private func overwriteInPlace(_ url: URL, with data: Data) throws {
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 0)
    try handle.write(contentsOf: data)
}

private func stillRow(_ pixels: [SIMD3<Float>]) -> CIImage {
    let values: [Float] = pixels.flatMap { [$0.x, $0.y, $0.z, 1] }
    return CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                   bytesPerRow: values.count * 4, size: CGSize(width: pixels.count, height: 1),
                   format: .RGBAf, colorSpace: GradeEngine.rec709)
}

private func readStill(_ image: CIImage, engine: GradeEngine) -> [SIMD3<Float>] {
    let count = Int(image.extent.width)
    var output = [Float](repeating: 0, count: count * 4)
    engine.context.render(image, toBitmap: &output, rowBytes: count * 16, bounds: image.extent,
                          format: .RGBAf, colorSpace: GradeEngine.rec709)
    return (0..<count).map { SIMD3(output[$0 * 4], output[$0 * 4 + 1], output[$0 * 4 + 2]) }
}

private func largestDifference(_ a: [SIMD3<Float>], _ b: [SIMD3<Float>]) -> Float {
    zip(a, b).map { pair -> Float in
        let d = pair.0 - pair.1
        return max(abs(d.x), abs(d.y), abs(d.z))
    }.max() ?? .infinity
}

private func levels(_ a: SIMD3<Int>, _ b: SIMD3<Int>) -> Int {
    max(abs(a.x - b.x), abs(a.y - b.y), abs(a.z - b.z))
}

private let stillPixels: [SIMD3<Float>] = [SIMD3(0.2, 0.3, 0.4), SIMD3(0.5, 0.5, 0.5), SIMD3(0.8, 0.4, 0.1),
                                           SIMD3(0.1, 0.7, 0.3)]

@Suite(.fastTest, .timeLimit(.minutes(1))) struct StyleReloadTests {
    @Test func replacingCreativeAndLayerStylesInPlaceRegradesStillsUnderTheSameIdentity() throws {
        let folder = try reloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let cache = LUTParseCache(directory: folder.appending(path: "cache", directoryHint: .isDirectory))
        let lookURL = folder.appending(path: "look.cube")
        let layerURL = folder.appending(path: "layer.cube")
        try gainCube(SIMD3(0.9, 0.6, 0.3)).write(to: lookURL)
        try gainCube(SIMD3(1, 1, 1), SIMD3(0, 0, 0)).write(to: layerURL)

        var revisions = StyleFileRevisions()
        revisions.record(lookURL, revision: UnifyFileFingerprint.resolved(lookURL))
        revisions.record(layerURL, revision: UnifyFileFingerprint.resolved(layerURL))
        let look = try Cube(file: lookURL, library: [], cache: cache)
        let layer = try Cube(file: layerURL, library: [], cache: cache)
        #expect(cache.parses == 2)
        #expect(revisions.changes(in: [lookURL, layerURL]).isEmpty)

        var grade = Grade()
        grade.autoMode = .off
        grade.look = look
        grade.styleLayers = [StyleLayerDecision(name: "Layer", styleKey: layerURL.path, strength: 1)]
        grade.layerStyles = [layerURL.path: layer]
        let engine = GradeEngine()
        let source = stillRow(stillPixels)
        let before = readStill(engine.render(source, with: grade), engine: engine)

        // Undo history recorded before the reload must still apply afterwards: it matches looks by identity.
        let asset = folder.appending(path: "still.png")
        var unstyled = grade
        unstyled.look = nil
        var history = EditHistory()
        let recorded = history.record([.init(media: asset, before: unstyled, after: grade)], label: "Apply Look",
                                      scope: .styles)
        #expect(recorded)

        // Same path, same inode, same length: only the contents and timestamps change.
        let replacement = gainCube(SIMD3(0.3, 0.6, 0.9))
        let originalLength = try Data(contentsOf: lookURL).count
        #expect(replacement.count == originalLength)
        try overwriteInPlace(lookURL, with: replacement)
        let changes = revisions.changes(in: [lookURL, layerURL])
        #expect(changes.map { $0.url } == [lookURL])
        guard case .modified(let revision) = changes.first?.change else {
            Issue.record("the rewritten look was not reported as modified")
            return
        }
        // Reported again until the new revision is recorded, so a reload that never finishes is retried.
        #expect(revisions.changes(in: [lookURL]).count == 1)

        let reloaded = try look.reloaded(from: lookURL, library: [], cache: cache)
        revisions.record(lookURL, revision: revision)
        #expect(reloaded.id == look.id)
        #expect(revisions.changes(in: [lookURL, layerURL]).isEmpty)
        #expect(cache.parses == 3)

        let refreshed = grade.refreshingStyles([look.id: reloaded, layer.id: layer])
        #expect(refreshed.look?.id == look.id)
        #expect(refreshed.layerStyles[layerURL.path]?.id == layer.id)
        let after = readStill(engine.render(source, with: refreshed), engine: engine)
        var fresh = grade
        fresh.look = try Cube(file: lookURL, library: [], cache: nil)
        let expected = readStill(engine.render(source, with: fresh), engine: engine)
        #expect(largestDifference(after, expected) < 1e-5)
        #expect(largestDifference(after, before) > 0.2)

        // The parse cache returns the same table for the same bytes and never the earlier one for the path.
        let again = try look.reloaded(from: lookURL, library: [], cache: cache)
        #expect(cache.parses == 3)
        var cached = grade
        cached.look = again
        #expect(largestDifference(readStill(engine.render(source, with: cached), engine: engine), expected) < 1e-5)

        let undo = try #require(history.perform(.undo, current: { _ in refreshed }) { _ in .unmarked })
        #expect(undo.grades[asset]?.look == nil)
        let redo = try #require(history.perform(.redo, current: { _ in undo.grades[asset] }) { _ in .unmarked })
        let redone = try #require(redo.grades[asset]).refreshingStyles([look.id: reloaded, layer.id: layer])
        #expect(largestDifference(readStill(engine.render(source, with: redone), engine: engine), expected) < 1e-5)

        // A layer style replaced by an atomic save (a new inode at the same path) reloads the same way.
        try gainCube(SIMD3(1, 1, 1), SIMD3(0.2, 0, 0)).write(to: layerURL, options: .atomic)
        let layerChanges = revisions.changes(in: [lookURL, layerURL])
        #expect(layerChanges.map { $0.url } == [layerURL])
        let reloadedLayer = try layer.reloaded(from: layerURL, library: [], cache: cache)
        let relayered = refreshed.refreshingStyles([look.id: reloaded, layer.id: reloadedLayer])
        #expect(relayered.layerStyles[layerURL.path]?.id == layer.id)
        let layered = readStill(engine.render(source, with: relayered), engine: engine)
        #expect(zip(layered, after).allSatisfy { $0.x > $1.x + 0.05 })
    }

    @Test func missingOrUnreadableStyleFilesKeepTheLoadedRevision() throws {
        let folder = try reloadFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "technical.cube")
        let original = gainCube(SIMD3(0.8, 0.8, 0.8))
        try original.write(to: url)
        var revisions = StyleFileRevisions()
        revisions.record(url, revision: UnifyFileFingerprint.resolved(url))
        let technical = try Cube(file: url, library: [], cache: nil)

        var grade = Grade()
        grade.input = .slog3Cine
        grade.technicalLook = technical
        grade.autoAdjustment = AutoAdjustment(mode: .tone, scope: .clip, sampleCount: 1, exposureStops: 0,
                                              gains: .one, blackPoint: 0, whitePoint: 1, highlightPeak: 1)

        // Removal is reported once and changes nothing in memory.
        try FileManager.default.removeItem(at: url)
        #expect(revisions.changes(in: [url]).map { $0.change } == [.missing])
        #expect(revisions.changes(in: [url]).isEmpty)
        #expect(revisions.missing == [url])
        #expect(revisions.stamp(url) != nil)
        let untouched = grade.refreshingStyles([technical.id: technical])
        #expect(untouched.autoAdjustment != nil)

        // A file that cannot be parsed is reported once; recording its revision stops further attempts.
        try Data("LUT_3D_SIZE 2\nnot a table\n".utf8).write(to: url)
        let broken = revisions.changes(in: [url])
        #expect(revisions.missing.isEmpty)
        guard case .modified(let brokenRevision) = broken.first?.change else {
            Issue.record("the unreadable replacement was not reported")
            return
        }
        #expect(throws: (any Error).self) { try technical.reloaded(from: url, library: [], cache: nil) }
        revisions.record(url, revision: brokenRevision)
        #expect(revisions.changes(in: [url]).isEmpty)

        // A readable file at the path loads again, and drops the Auto result measured through the old table.
        try overwriteInPlace(url, with: gainCube(SIMD3(0.5, 0.5, 0.5)))
        #expect(revisions.changes(in: [url]).count == 1)
        let reloaded = try technical.reloaded(from: url, library: [], cache: nil)
        let refreshed = grade.refreshingStyles([technical.id: reloaded], reloaded: [technical.id])
        #expect(refreshed.technicalLook?.id == technical.id)
        #expect(refreshed.autoAdjustment == nil)
        // Stock styles and looks that are not imported files are left as they are.
        var stock = Grade()
        stock.look = Cube(stock: StockLook.allCases[0])
        #expect(stock.refreshingStyles([technical.id: reloaded]).look?.id == stock.look?.id)
    }
}

@Test(.tags(.media), .mediaTest, .timeLimit(.minutes(1)))
func replacingTechnicalAndCreativeLUTsInPlaceRegradesExportedClips() async throws {
    let folder = try reloadFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let clip = folder.appending(path: "clip.mov")
    try await writeTestVideo(to: clip, frameCount: 8) { _ in (150, 120, 100) }
    let technicalURL = folder.appending(path: "technical.cube")
    let lookURL = folder.appending(path: "look.cube")
    try gainCube(SIMD3(0.9, 0.9, 0.9)).write(to: technicalURL)
    try gainCube(SIMD3(1, 0.8, 0.6)).write(to: lookURL)
    let technical = try Cube(file: technicalURL, library: [], cache: nil)
    let look = try Cube(file: lookURL, library: [], cache: nil)

    var grade = Grade()
    grade.input = .slog3Cine
    grade.autoMode = .off
    grade.technicalLook = technical
    grade.look = look
    let engine = GradeEngine()
    let frame = try await engine.firstVideoFrame(from: clip, input: grade.input)
    let centre = CGRect(x: 32, y: 18, width: 1, height: 1)
    func pixel(_ image: CIImage) -> SIMD3<Int> {
        var bytes = [UInt8](repeating: 0, count: 4)
        engine.context.render(image, toBitmap: &bytes, rowBytes: 4, bounds: centre, format: .RGBA8,
                              colorSpace: GradeEngine.sRGB)
        return SIMD3(Int(bytes[0]), Int(bytes[1]), Int(bytes[2]))
    }
    let before = pixel(engine.render(frame, with: grade))

    try overwriteInPlace(technicalURL, with: gainCube(SIMD3(0.6, 0.6, 0.6), SIMD3(0.1, 0.1, 0.1)))
    try overwriteInPlace(lookURL, with: gainCube(SIMD3(0.6, 0.8, 1)))
    let reloadedTechnical = try technical.reloaded(from: technicalURL, library: [], cache: nil)
    let reloadedLook = try look.reloaded(from: lookURL, library: [], cache: nil)
    let refreshed = grade.refreshingStyles([technical.id: reloadedTechnical, look.id: reloadedLook])
    let preview = pixel(engine.render(frame, with: refreshed))
    #expect(levels(preview, before) > 20, "preview \(preview) did not change from \(before)")

    // Editor and export render the same reloaded tables, and keep doing so once the files are removed.
    let exported = folder.appending(path: "replaced.mp4")
    try await engine.exportVideo(from: clip, with: refreshed, to: exported, maximumDuration: 0.25)
    let replacedFrame = try await pixel(engine.firstVideoFrame(from: exported, input: .display))
    #expect(levels(replacedFrame, preview) <= 6, "export \(replacedFrame) vs preview \(preview)")

    try FileManager.default.removeItem(at: technicalURL)
    try FileManager.default.removeItem(at: lookURL)
    let afterRemoval = folder.appending(path: "removed.mp4")
    try await engine.exportVideo(from: clip, with: refreshed, to: afterRemoval, maximumDuration: 0.25)
    let removedFrame = try await pixel(engine.firstVideoFrame(from: afterRemoval, input: .display))
    #expect(levels(removedFrame, preview) <= 6, "export after removal \(removedFrame) vs preview \(preview)")
}
