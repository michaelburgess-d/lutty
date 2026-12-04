import CoreImage
import Foundation
import Testing
@testable import LuttyCore

// Measurement harness for RAW time to first image. Runs only with LUTTY_RAW_FIRST_OPEN_PROBE set;
// use Scripts/measure-raw-first-open.sh. It prints numbers and asserts only that images rendered.
//
// Phases, each from a fresh GradeEngine so Core Image's caches start empty:
// - direct:     develop at preview scale and render one viewer frame (the path before the cache).
// - cache-fill: RawPreviewCache develops and materialises the preview, then one viewer frame.
// - cache-hit:  the same cache again, as when returning to the file.
// - full-region: develop at full resolution and render one viewer-sized region at 100%.

@Suite(.timeLimit(.minutes(10)))
struct RawFirstOpenProbeTests {
    private static let environment = ProcessInfo.processInfo.environment

    @Test(.tags(.media), .mediaTest,
          .enabled(if: ProcessInfo.processInfo.environment["LUTTY_RAW_FIRST_OPEN_PROBE"] != nil))
    func measureRawTimeToFirstImage() throws {
        let file = Self.environment["LUTTY_RAW_FIRST_OPEN_FILE"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appending(path: "Samples/Media/Sony-a7IV.ARW")
        try #require(FileManager.default.fileExists(atPath: file.path), "missing \(file.path)")
        let runs = max(1, Int(Self.environment["LUTTY_RAW_FIRST_OPEN_RUNS"] ?? "") ?? 3)
        let viewport = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        var results: [String: [Double]] = [:]

        for run in 1...runs {
            let direct = GradeEngine()
            results["direct", default: []].append(try Self.time {
                let image = try direct.openStill(file, preview: true)
                try Self.renderViewer(image, bounds: viewport, engine: direct)
            })

            let filling = GradeEngine()
            let cache = PreviewMedia.RawPreviewCache()
            results["cache-fill", default: []].append(try Self.time {
                let image = try cache.openStill(file, using: filling)
                try Self.renderViewer(image, bounds: viewport, engine: filling)
            })
            let hit = GradeEngine()
            results["cache-hit", default: []].append(try Self.time {
                let image = try cache.openStill(file, using: hit)
                try Self.renderViewer(image, bounds: viewport, engine: hit)
            })

            let full = GradeEngine()
            results["full-region", default: []].append(try Self.time {
                let image = try full.openStill(file, preview: false).insertingIntermediate(cache: true)
                let centre = CGRect(x: image.extent.midX - viewport.width / 2, y: image.extent.midY - viewport.height / 2,
                                    width: viewport.width, height: viewport.height)
                let rendered = full.render(image, with: Grade())
                    .cropped(to: centre)
                    .transformed(by: CGAffineTransform(translationX: -centre.minX, y: -centre.minY))
                try #require(full.context.createCGImage(rendered, from: viewport) != nil)
            })
            for phase in ["direct", "cache-fill", "cache-hit", "full-region"] {
                print(String(format: "raw-first-open phase=%@ run=%d ms=%.1f", phase, run, results[phase]!.last! * 1000))
            }
        }
        for phase in ["direct", "cache-fill", "cache-hit", "full-region"] {
            let sorted = results[phase]!.sorted()
            print(String(format: "raw-first-open phase=%@ median-ms=%.1f min-ms=%.1f runs=%d file=%@",
                         phase, sorted[sorted.count / 2] * 1000, sorted[0] * 1000, sorted.count, file.lastPathComponent))
        }
        let regression = results["cache-fill"]!.sorted()[runs / 2] - results["direct"]!.sorted()[runs / 2]
        print(String(format: "raw-first-open cache-fill-minus-direct-ms=%.1f", regression * 1000))
    }

    private static func time(_ work: () throws -> Void) throws -> Double {
        let start = DispatchTime.now().uptimeNanoseconds
        try work()
        return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
    }

    private static func renderViewer(_ image: CIImage, bounds: CGRect, engine: GradeEngine) throws {
        let frame = ViewerRenderFrame(source: image, grade: Grade(), time: nil, bounds: bounds, zoom: 1, pan: .zero,
                                      usesLanczos: true, exportPlan: nil)
        try #require(engine.context.createCGImage(frame.image(using: engine), from: bounds) != nil)
    }
}
