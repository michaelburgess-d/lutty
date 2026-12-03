import CoreImage
import Darwin
import Foundation
import Testing
@testable import LuttyCore

@Test func rec709ExportMatchesGradedFrame() async throws {
    let samples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Samples")
    let chart = samples.appending(path: "Media/SLog3-Cine-MovingChart.mp4")
    let scratch = FileManager.default.temporaryDirectory.appending(path: "Lutty-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let output = scratch.appending(path: "graded.mp4")

    let engine = GradeEngine()
    var grade = Grade()
    grade.input = .slog3Cine
    grade.look = try Cube(file: samples.appending(path: "Looks/Cool.cube"))
    grade.crop = .square
    let source = try await engine.firstVideoFrame(from: chart, input: grade.input)
    let preview = engine.render(source, with: grade)
    #expect(preview.extent.size == CGSize(width: 360, height: 360))

    try await engine.exportVideo(from: chart, with: grade, to: output, maximumDuration: 0.25)
    let exported = try await engine.firstVideoFrame(from: output, input: .display)
    #expect(exported.extent.size == preview.extent.size)

    // The shadow and gray patches catch accidental extra transfer conversions.
    for x in [20.0, 120.0, 230.0, 320.0] {
        let patch = CGRect(x: x, y: 300, width: 1, height: 1)
        let expected = pixel(in: preview, at: patch, engine: engine)
        let actual = pixel(in: exported, at: patch, engine: engine)
        for (reference, measured) in zip(expected.prefix(3), actual.prefix(3)) {
            #expect(abs(Int(reference) - Int(measured)) <= 6)
        }
    }
}

@Test func exportVideoRefusesToOverwriteExistingDestination() async throws {
    let samples = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Samples")
    let chart = samples.appending(path: "Media/SLog3-Cine-MovingChart.mp4")
    let scratch = FileManager.default.temporaryDirectory.appending(path: "Lutty-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: scratch) }
    let output = scratch.appending(path: "existing.mp4")
    let original = Data("existing-export".utf8)
    try original.write(to: output)

    let engine = GradeEngine()
    var caught: NSError?
    do {
        try await engine.exportVideo(from: chart, with: Grade(), to: output, maximumDuration: 0.25)
    } catch {
        caught = error as NSError
    }
    let error = try #require(caught)
    #expect(error.domain == NSPOSIXErrorDomain)
    #expect(error.code == Int(EEXIST))
    #expect(try Data(contentsOf: output) == original)
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: scratch.path)
    #expect(!leftovers.contains(where: { $0.hasPrefix(".lutty-") }))
}

private func pixel(in image: CIImage, at bounds: CGRect, engine: GradeEngine) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 4)
    bytes.withUnsafeMutableBytes { buffer in
        engine.context.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4,
                              bounds: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }
    return bytes
}
