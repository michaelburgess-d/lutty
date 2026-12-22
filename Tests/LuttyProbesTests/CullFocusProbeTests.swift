import CoreImage
import Foundation
import Testing
@testable import LuttyCore

// Scores real ARW files with and without their focus point, and times the close comparison on the embedded JPEG and on
// the raw data. Runs only with LUTTY_CULL_PROBE set to files separated by colons.

@Suite(.serialized, .timeLimit(.minutes(5)))
struct CullFocusProbeTests {
    @Test(.tags(.media), .mediaTest, .enabled(if: ProcessInfo.processInfo.environment["LUTTY_CULL_PROBE"] != nil))
    func realFiles() async throws {
        let clock = ContinuousClock()
        let context = CIContext(options: [.workingColorSpace: GradeEngine.sRGB, .cacheIntermediates: false])
        for path in (ProcessInfo.processInfo.environment["LUTTY_CULL_PROBE"] ?? "").split(separator: ":") {
            let file = URL(fileURLWithPath: String(path)), region = await CullFocus.region(in: file)
            print("CULL \(file.lastPathComponent), focus \(region.map { "\($0)" } ?? "none")")

            // The close comparison as it was, on the developed raw data.
            func developed(_ roi: CGRect?) -> (CGRect, Float?) {
                autoreleasepool {
                    guard let filter = CIRAWFilter(imageURL: file) else { return (.null, nil) }
                    filter.scaleFactor = 1
                    guard let image = filter.outputImage else { return (.null, nil) }
                    let extent = image.extent.integral, side = CGFloat(CullAnalyzer.maxNativeROISide)
                    let middle = roi.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: 0.5, y: 0.5)
                    let width = min(side, max(64, (roi?.width ?? 1) * extent.width)), height = min(side, max(64, (roi?.height ?? 1) * extent.height))
                    let crop = CGRect(x: floor(extent.minX + middle.x * extent.width - width / 2), y: floor(extent.minY + middle.y * extent.height - height / 2),
                                      width: floor(width), height: floor(height)).intersection(extent)
                    let pixels = context.createCGImage(image.cropped(to: crop), from: crop, format: .RGBA8, colorSpace: GradeEngine.sRGB)
                    return (extent, pixels.flatMap { try? CullAnalyzer.computeNoiseCompensatedSharpnessOnly(cgImage: $0, useTopDecile: true) })
                }
            }
            print("  JPEG \(CullFocus.fullSizeImage(in: file)?.extent ?? .null), raw \(developed(nil).0)")
            for (label, roi) in [("focus", region), ("centre", nil)] where label == "centre" || roi != nil {
                for (kind, score) in [("jpeg", { CullAnalyzer.nativeROISharpness(for: file, roiNormalized: roi) }), ("raw", { developed(roi).1 })] {
                    var value: Float?, times: [Duration] = []
                    for _ in 0..<5 { times.append(clock.measure { value = score() }) }
                    print("  \(label) \(kind): sharpness \(value ?? -1), first \(times[0]), median \(times.sorted()[2])")
                }
            }
            var found: CullAnalysis?
            let elapsed = try await clock.measure { found = try await CullAnalyzer(cache: nil).analyze(file) }
            let poster = try await PreviewMedia.poster(from: file, longEdge: CullAnalyzer.analysisLongEdge).image
            let image = try #require(context.createCGImage(poster, from: poster.extent.integral, format: .RGBA8, colorSpace: GradeEngine.sRGB))
            print("  took \(elapsed), of which the focus point \(await clock.measure { _ = await CullFocus.region(in: file) })")
            for (kind, analysis) in [("without focus", try CullAnalyzer.analyzeImage(image)), ("with focus", try #require(found))] {
                print("  \(kind): sharpness \(analysis.sharpnessScore), at focus \(analysis.focusSharpnessScore ?? -1), blurry \(analysis.isBlurry),",
                      "score \(analysis.compositeScore), faces \(analysis.faces.count)")
            }
        }
    }
}
