#if os(macOS)
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SplatExperimentTests {
    private var record: Data {
        var data = [Float(0), 0, 1, 0.3, 0.1, 0.2].withUnsafeBytes { Data($0) }
        data.append(contentsOf: [250, 123, 55, 196, 255, 128, 128, 128])
        return data
    }

    @Test func rejectsBrokenGeometry() throws {
        var bad = record
        bad.replaceSubrange(12..<16, with: [0, 0, 0, 0])
        #expect(throws: (any Error).self) { try SplatExperiment.validate(record + bad) }
        #expect(throws: (any Error).self) { try SplatExperiment.validate(record.dropLast()) }
        bad = record
        bad.replaceSubrange(0..<4, with: [0, 0, 128, 127])
        #expect(throws: (any Error).self) { try SplatExperiment.validate(bad) }
    }

    @Test func independentMeshAndOptionalLayer() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let mesh = folder.appending(path: "Private.glb")
            let cloud = folder.appending(path: "Private.splat")
            let site = folder.appending(path: "site")
            let item = try #require(SpatialRoom.study.first)
            let model = try SpatialRoom.glb([(item, item.parts)], maps: [:])
            try model.write(to: mesh)
            try record.write(to: cloud)
            _ = try SplatExperiment.export(mesh: mesh, splats: cloud, to: site)
            try (record + record).write(to: cloud)
            #expect(throws: (any Error).self) { try SplatExperiment.export(mesh: mesh, splats: cloud, to: site) }
            let page = try String(contentsOf: site.appending(path: "index.html"), encoding: .utf8)
            #expect(!page.contains("Private"))
            #expect(page.contains(">\(record.base64EncodedString())</script>"))
            #expect(try Data(contentsOf: site.appending(path: "model.glb")) == model)
        }
    }

    @Test func photographicFitReducesError() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let photo = root.appending(path: "Samples/Fixtures/Portrait-PD-Gardner-1863.jpg")
        try #require(FileManager.default.fileExists(atPath: photo.path))
        let fit = try SplatExperiment.trial(photo: photo)
        #expect(fit.finalRMSE < fit.initialRMSE)
    }
}
#endif
