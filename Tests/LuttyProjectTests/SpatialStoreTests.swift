#if os(macOS)
import Foundation
import ImageIO
import LuttyProject
import LuttyTestSupport
import Testing
import UniformTypeIdentifiers

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpatialStoreTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    @Test func bracketPicksSurviveRelinkAndUndo() async throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        let urls = (0..<5).map { project.appendingPathComponent("\($0).tiff") }
        for (i, url) in urls.enumerated() {
            try picture(url, shift: i / 2 * 6, dim: !i.isMultiple(of: 2), flat: i == 4)
        }
        let duplicate = project.appendingPathComponent("copy.tiff")
        try FileManager.default.copyItem(at: urls[2], to: duplicate)
        var session = try await SpatialAnalysis.prepare(urls + [duplicate], name: "Orbit")
        #expect(session.views[0].group == session.views[1].group)
        #expect(session.views[2].group == session.views[3].group)
        #expect(session.views[0].group != session.views[2].group)
        #expect(session.views[1].reason == "Alternate exposure")
        #expect(session.views[2].metadata["overlap"].flatMap(Double.init) == 0.8125)
        #expect(session.views[5].group == session.views[2].group)
        #expect(session.views[5].reason == "Near duplicate")
        #expect(session.views[4].sharpness == 0)
        #expect(session.views[4].metadata["registration"] == "Uncertain")
        #expect(!session.views.description.contains("private-serial"))
        session.views[0].included = false
        session.views[1].included = true
        let model = UUID()
        session.artifactID = model
        let artifact = try SpatialStore.artifact(model, in: project)
        try Data([42]).write(to: artifact)
        try SpatialStore.save(session, in: project)
        let target = project.appendingPathComponent("renamed.tiff")
        try FileManager.default.moveItem(at: urls[0], to: target)
        try SpatialStore.relink(ProjectPathRemap(files: [urls[0].libraryKey: target.path]), in: project)
        let restored = try #require(try SpatialStore.load(in: project).first)
        #expect(restored.views[0].url.path == target.path)
        #expect(restored.views.map(\.group) == session.views.map(\.group))
        #expect(restored.inputs == [urls[1], urls[2], urls[4]])
        try SpatialStore.remove(restored.id, in: project)
        #expect(try SpatialStore.load(in: project).isEmpty)
        try SpatialStore.save(restored, in: project)
        #expect(try Data(contentsOf: SpatialStore.artifact(model, in: project)) == Data([42]))
    }

    @Test func concurrentSavesKeepEverySession() async throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        let sessions = (0..<8).map { SpatialSession(name: String($0), views: []) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for session in sessions {
                group.addTask { try SpatialStore.save(session, in: project) }
            }
            try await group.waitForAll()
        }
        let loaded = try SpatialStore.load(in: project)
        #expect(Set(loaded.map(\.id)) == Set(sessions.map(\.id)))
    }

    @Test(arguments: ["Spatial", "Spatial/Models", "file"])
    func modelCannotEscapePackage(component: String) throws {
        let project = try directory()
        defer { try? FileManager.default.removeItem(at: project) }
        let outside = try directory()
        defer { try? FileManager.default.removeItem(at: outside) }
        let id = UUID()
        let link = component == "file" ? try SpatialStore.artifact(id, in: project) : project.appendingPathComponent(component)
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        #expect(throws: (any Error).self) { try SpatialStore.artifact(id, in: project) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    }

    private func picture(_ url: URL, shift: Int, dim: Bool, flat: Bool) throws {
        let context = try #require(CGContext(data: nil, width: 128, height: 128, bitsPerComponent: 8,
                                             bytesPerRow: 128, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        for y in 0..<128 {
            for x in 0..<128 {
                let n = (x / 4 + shift) + (y / 4) * 53
                let value = flat ? 80 : 20 + (n * n * 37 + n * 11) % 997 % 211
                bytes[y * 128 + x] = UInt8(dim ? value / 2 : value)
            }
        }
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil))
        let exif: [CFString: Any] = [
            kCGImagePropertyExifExposureTime: dim ? 0.01 : 0.02,
            kCGImagePropertyExifBodySerialNumber: "private-serial"
        ]
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
#endif
