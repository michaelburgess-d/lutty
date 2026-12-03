import CoreGraphics
import CoreImage
import Foundation
import Testing
@testable import LuttyCore

@Test func sonyReferencePatches() {
    #expect(abs(SonyColor.decode(95.0 / 1023)) < 0.000001)
    #expect(abs(SonyColor.decode(420.0 / 1023) - 0.18) < 0.000001)
    let gray = SonyColor.toRec709(SIMD3(repeating: 0.18))
    #expect(abs(gray.x - 0.409) < 0.002)
    #expect(abs(gray.x - gray.y) < 0.00001)
    #expect(abs(gray.x - gray.z) < 0.00001)
    let red = SonyColor.toRec709(SIMD3(0.42, 0.16, 0.10))
    #expect(red.x > red.y)
    #expect(red.y > red.z)
}

@Test func incompleteCubeIsRejected() {
    #expect(throws: LuttyError.self) {
        _ = try Cube(text: "LUT_3D_SIZE 2\n0 0 0\n", name: "Incomplete")
    }
}

@Test func cropHandlesKeepTheSelectedAspectAndAnchor() {
    let start = CGRect(x: 0.2, y: 0.2, width: 0.4, height: 0.3)
    let crop = CropGeometry.adjust(start, edges: [.top, .right],
                                  delta: CGSize(width: 0.6, height: 0.6),
                                  minimum: CGSize(width: 0.02, height: 0.02), lockAspect: true)
    #expect(CropGeometry.isValid(crop))
    #expect(abs(crop.minX - start.minX) < 0.0001)
    #expect(abs(crop.minY - start.minY) < 0.0001)
    #expect(abs(crop.width / crop.height - start.width / start.height) < 0.0001)
}

@Test func sonyHighlightsStayDistinctBeforeAuto() {
    let values = [Float(1.25), 2].flatMap { reflection -> [Float] in
        let signal = (420 + 261.5 * log10((reflection + 0.01) / 0.19)) / 1023
        return [signal, signal, signal, 1]
    }
    let source = CIImage(bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
                         bytesPerRow: 32, size: CGSize(width: 2, height: 1), format: .RGBAf,
                         colorSpace: GradeEngine.rec709)
    var grade = Grade()
    grade.input = .slog3Cine
    let engine = GradeEngine()
    let image = engine.render(source, with: grade)
    var output = [Float](repeating: 0, count: 8)
    engine.context.render(image, toBitmap: &output, rowBytes: 32, bounds: image.extent, format: .RGBAf,
                          colorSpace: GradeEngine.rec709)
    #expect(output[0] > 1)
    #expect(output[4] > output[0] + 0.1)
}

@Test func previewCacheTracksBytesAndEvictsLeastRecentlyUsedItem() throws {
    let scratch = FileManager.default.temporaryDirectory.appending(path: "LuttyCacheTest-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let source = scratch.appending(path: "source")
    try Data([1]).write(to: source)
    let cache = PreviewCache(directory: scratch.appending(path: "cache"), byteLimit: 24)
    let first = try PreviewCache.Key(source: source, variant: "first", longEdge: 10)
    let second = try PreviewCache.Key(source: source, variant: "second", longEdge: 10)
    let third = try PreviewCache.Key(source: source, variant: "third", longEdge: 10)
    let pixels = Data(repeating: 1, count: 12)
    try cache.put(pixels, for: first)
    try cache.put(pixels, for: second)
    #expect(try cache.get(first) == pixels)
    try cache.put(pixels, for: third)
    #expect(try cache.get(first) == pixels)
    #expect(try cache.get(second) == nil)
    #expect(try cache.stats().bytes == 24)
    try cache.put(Data([1]), for: first)
    #expect(try cache.stats().bytes == 13)
    #expect(try cache.clear().bytes == 0)
}
