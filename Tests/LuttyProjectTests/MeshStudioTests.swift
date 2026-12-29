#if os(macOS)
import CoreGraphics
import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct MeshStudioTests {
    private func triangle(uri: String) throws -> Data {
        let root: [String: Any] = [
            "asset": ["version":"2.0"], "scene": 0, "scenes": [["nodes":[0]]],
            "nodes": [["mesh":0, "translation":[2,3,4]] as [String:Any]],
            "meshes": [["primitives":[["attributes":["POSITION":0]]]]],
            "accessors": [["bufferView":0, "componentType":5126, "count":3, "type":"VEC3"] as [String:Any]],
            "buffers": [["uri":uri, "byteLength":36] as [String:Any]],
            "bufferViews": [["buffer":0, "byteLength":36]]
        ]
        return try JSONSerialization.data(withJSONObject: root)
    }

    @Test func transformedOfflineRoundTrip() throws {
        try TempDirectory.withTemporaryDirectory { folder in
            let input = folder.appending(path: "private.gltf")
            let data = try triangle(uri: "private.bin")
            try data.write(to: input)
            let points: [Float] = [0,0,0, 2,0,0, 0,1,0]
            try points.withUnsafeBytes { try Data($0).write(to: folder.appending(path: "private.bin")) }
            let glb = folder.appending(path: "out.glb")
            var options = MeshOptions()
            options.pivot = .floor
            options.widthMetres = 4
            options.rotation.x = 90
            let report = try MeshStudio.process(input, options: options, to: glb)
            #expect(report.before.low == SIMD3<Float>(2,3,4))
            #expect(report.after.low.x == -2 && report.after.low.y == 0)
            #expect(abs(report.after.high.z - 1) < 0.0001)
            let html = folder.appending(path: "out.html")
            let second = try MeshStudio.process(glb, to: html)
            #expect(second.before.high == report.after.high)
            let page = try String(contentsOf: html, encoding: .utf8)
            #expect(page.contains("atob('") && !page.contains("private.bin"))
            #expect(throws: (any Error).self) { _ = try MeshStudio.process(input, to: glb) }
            #expect(try Data(contentsOf: input) == data)
        }
    }

    @Test(arguments: ["obj","ply"])
    func plainTriangle(_ ext: String) throws {
        try TempDirectory.withTemporaryDirectory { folder in
            let file = folder.appending(path: "plain." + ext)
            let ply = """
            ply
            format ascii 1.0
            element vertex 3
            property float x
            property float y
            property float z
            element face 1
            property list uchar int vertex_indices
            end_header
            0 0 0
            1 0 0
            0 1 0
            3 0 1 2

            """
            let obj = "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
            try Data((ext == "ply" ? ply : obj).utf8).write(to: file)
            let report = try MeshStudio.process(file)
            #expect(report.before.units == "unknown")
            #expect(report.after.triangles == 1)
        }
    }

    @Test func rejectEscapingResources() throws {
        try TempDirectory.withTemporaryDirectory { folder in
            let file = folder.appending(path: "test.gltf")
            let bin = folder.appending(path: "local.bin")
            try Data(count: 36).write(to: bin)
            try FileManager.default.createSymbolicLink(at: folder.appending(path: "link.bin"), withDestinationURL: bin)
            for uri in ["https://example.org/file.bin","%2E%2E/local.bin","link.bin","/private/local.bin"] {
                try triangle(uri: uri).write(to: file)
                var reader = MeshImport(source: file)
                #expect(throws: (any Error).self) { _ = try reader.load() }
            }
            let obj = folder.appending(path: "test.obj")
            try Data("mtllib ../secret.mtl\nv 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3".utf8).write(to: obj)
            #expect(throws: (any Error).self) { _ = try MeshStudio.process(obj) }
        }
    }

    @Test func mobileTextureKeepsAspectRatio() throws {
        try TempDirectory.withTemporaryDirectory { folder in
            let context = try #require(CGContext(data: nil, width: 512, height: 64, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            let png = try SpatialMesh.encode(#require(context.makeImage()), limit: nil, quality: 1)
            var mesh = SpatialMesh()
            mesh.points = [SIMD3(0,0,0), SIMD3(1,0,0), SIMD3(0,1,0)]
            mesh.uv = [0,0,1,0,0,1]
            mesh.surfaces = [.init(indices: [0,1,2], image: png)]
            let file = folder.appending(path: "texture.glb")
            try SpatialGLB.encode([mesh], widthMetres: 1).write(to: file)
            var options = MeshOptions()
            options.preset = .mobile
            options.lod = 2
            let report = try MeshStudio.process(file, options: options)
            #expect(report.before.longestTextureEdge == 512)
            let surface = try #require(report.after.surfaces.first)
            #expect(surface.textureWidth == 256 && surface.textureHeight == 32)
        }
    }

    @Test func reducedMeshRetainsFacesAndUnknownUnits() throws {
        try TempDirectory.withTemporaryDirectory { folder in
            var mesh = SpatialMesh()
            var indices = [UInt32]()
            for y in 0..<16 {
                for x in 0..<16 {
                    mesh.points.append(SIMD3(Float(x),Float(y),0))
                    mesh.uv += [0,0]
                    if x*y > 0 {
                        let i = UInt32(y*16+x)
                        indices += [i-17,i-16,i,i-17,i,i-1]
                    }
                }
            }
            mesh.surfaces = [.init(indices: indices)]
            let source = folder.appending(path: "grid.glb")
            try SpatialGLB.encode([mesh], widthMetres: nil).write(to: source)
            var options = MeshOptions()
            options.preset = .mobile
            options.lod = 2
            let report = try MeshStudio.process(source, options: options)
            #expect(report.after.units == "unknown")
            #expect(report.after.triangles > 0 && report.after.triangles < report.before.triangles)
            #expect(report.maxVertexMovement > 0 && report.after.bytes < report.before.bytes)
        }
    }
}
#endif
