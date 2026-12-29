#if os(macOS)
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct GalleryExportTests {
    private static func triangle(width: Int, remote: Bool = false) -> Data {
        let image = remote ? #","images":[{"uri":"https://example.invalid/private.png"}]"# : ""
        var json = Data("""
        {"asset":{"version":"2.0"},"buffers":[{"byteLength":36}],
         "bufferViews":[{"buffer":0,"byteLength":36}],
         "accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","min":[0,0,0],"max":[\(width),1,0]}],
         "meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],
         "nodes":[{"mesh":0}],"scenes":[{"nodes":[0]}],"scene":0\(image)}
        """.utf8)
        while !json.count.isMultiple(of: 4) { json.append(32) }
        let header: [UInt32] = [0x46546C67, 2, UInt32(json.count + 64), UInt32(json.count), 0x4E4F534A]
        let chunk: [UInt32] = [36, 0x004E4942]
        let xyz: [Float] = [0,0,0, Float(width),0,0, 0,1,0]
        var bytes = header.withUnsafeBytes { Data($0) }
        bytes.append(json)
        chunk.withUnsafeBytes { bytes.append(contentsOf: $0) }
        xyz.withUnsafeBytes { bytes.append(contentsOf: $0) }
        return bytes
    }

    @Test func exportKeepsSourcesPrivateAndBindsGuideToGeometry() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let models = [1,2].map { folder.appending(path: "PrivateMarker-\($0).glb") }
            for (i, file) in models.enumerated() { try Self.triangle(width: i+1).write(to: file) }
            let site = folder.appending(path: "site")
            try await GalleryExport.save(models: models, to: site)
            let files = try FileManager.default.contentsOfDirectory(atPath: site.path)
            #expect(Set(files) == ["gallery.json","index.html","gallery.js","three.js","README.txt","model-1.glb","model-2.glb"])
            for file in files {
                let bytes = try Data(contentsOf: site.appending(path: file))
                #expect(bytes.range(of: Data("PrivateMarker".utf8)) == nil)
            }
            let guide = site.appending(path: "gallery.json")
            let other = folder.appending(path: "other")
            await #expect(throws: (any Error).self) {
                try await GalleryExport.save(models: Array(models.reversed()), guide: guide, to: other)
            }
            #expect(!FileManager.default.fileExists(atPath: other.path))
            await #expect(throws: (any Error).self) {
                try await GalleryExport.save(models: models, to: models[0], zip: true)
            }
            #expect(try Data(contentsOf: models[0]) == Self.triangle(width: 1))
            try await GalleryExport.save(models: models, guide: guide, to: other, zip: true)
            let archive = try Data(contentsOf: other)
            #expect(archive.starts(with: [0x50,0x4b,3,4]))
            #expect(archive.range(of: Data("PrivateMarker".utf8)) == nil)
        }
    }

    @Test func externalImageAbortsWholeGallery() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let local = folder.appending(path: "good.glb")
            let remote = folder.appending(path: "remote.glb")
            let site = folder.appending(path: "site")
            try Self.triangle(width: 1).write(to: local)
            try Self.triangle(width: 2, remote: true).write(to: remote)
            await #expect(throws: (any Error).self) {
                try await GalleryExport.save(models: [local, remote], to: site)
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["good.glb","remote.glb"])
        }
    }
}
#endif
