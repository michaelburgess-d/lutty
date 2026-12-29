#if os(macOS)
import CoreGraphics
import Foundation
import ImageIO
import LuttyTestSupport
import Testing
@testable import LuttyProject

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpatialExportTests {
    @Test func previewOnlyServesTheExport() async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let page = folder.appending(path: "index.html")
            let other = folder.appending(path: "private.json")
            let bytes = Data("<html>Test site</html>".utf8)
            try bytes.write(to: page)
            try Data("private".utf8).write(to: other)
            let server = try await SitePreview.start(folder)
            defer { server.stop() }
            #expect(server.url.host == "127.0.0.1")
            try FileManager.default.removeItem(at: page)
            let (html, _) = try await URLSession.shared.data(from: server.url)
            #expect(html == bytes)
            for path in ["private.json", "../private.json", "missing.js"] {
                let url = try #require(URL(string: path, relativeTo: server.url))
                let (data, response) = try await URLSession.shared.data(from: url)
                #expect((response as? HTTPURLResponse)?.statusCode == 404 && data.isEmpty)
            }
            try bytes.write(to: page)
            try FileManager.default.createSymbolicLink(at: folder.appending(path: "model.glb"), withDestinationURL: other)
            await #expect(throws: (any Error).self) { _ = try await SitePreview.start(folder) }
        }
    }

    @Test(arguments: [SpatialPreset.glb, .website, .html])
    func texturedObject(_ preset: SpatialPreset) async throws {
        try await TempDirectory.withTemporaryDirectory { folder in
            let model = folder.appending(path: "PrivateMarker.usdz")
            try Self.fixture().write(to: model)
            let output = folder.appending(path: preset == .glb ? "shared.glb" : "site")
            let measured = preset == .glb
            try await SpatialExport.save(model: model, widthMetres: measured ? 1 : nil, preset: preset, to: output)
            let file = preset == .website ? output.appending(path: "model.glb") : output
            let bytes: Data
            if preset == .html {
                let page = try String(contentsOf: file, encoding: .utf8)
                #expect(!page.contains("<script src=") && !page.contains("cdn.jsdelivr.net"))
                #expect(page.contains("three.js authors"))
                let payload = try #require(page.components(separatedBy: "atob('").last?.split(separator: "'").first)
                bytes = try #require(Data(base64Encoded: String(payload)))
            } else {
                bytes = try Data(contentsOf: file)
            }
            #expect(bytes.range(of: Data("PrivateMarker".utf8)) == nil)
            func word(_ offset: Int) -> Int {
                bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            }
            #expect(word(0) == 0x46546C67 && word(4) == 2 && word(8) == bytes.count)
            let end = 20 + word(12)
            #expect(word(16) == 0x4E4F534A && word(end + 4) == 0x004E4942)
            #expect(end + 8 + word(end) == bytes.count)
            let object = try JSONSerialization.jsonObject(with: bytes[20..<end])
            let root = try #require(object as? [String: Any])
            let asset = try #require(root["asset"] as? [String: Any])
            let extras = try #require(asset["extras"] as? [String: Any])
            #expect(extras["units"] as? String == (measured ? "metres" : "unknown"))
            let views = try #require(root["bufferViews"] as? [[String: Int]])
            func payload(_ index: Int) throws -> Data {
                let view = views[index]
                let offset = try #require(view["byteOffset"])
                let length = try #require(view["byteLength"])
                let start = end + 8 + offset
                return bytes.subdata(in: start..<(start + length))
            }
            let accessors = try #require(root["accessors"] as? [[String: Any]])
            let positions = try payload(#require(accessors[0]["bufferView"] as? Int))
            let values = positions.withUnsafeBytes { raw in
                stride(from: 0, to: raw.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
            }
            let xs = stride(from: 0, to: values.count, by: 3).map { values[$0] }
            let ys = stride(from: 1, to: values.count, by: 3).map { values[$0] }
            let zs = stride(from: 2, to: values.count, by: 3).map { values[$0] }
            #expect(xs.min() == (measured ? -0.5 : -1))
            #expect(xs.max() == (measured ? 0.5 : 1))
            #expect(ys.min() == 0 && ys.max() == (measured ? 0.5 : 1))
            #expect(zs.allSatisfy { $0 == 0 })
            let images = try #require(root["images"] as? [[String: Any]])
            let jpeg = try payload(#require(images[0]["bufferView"] as? Int))
            let source = try #require(CGImageSourceCreateWithData(jpeg as CFData, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 16 && image.height == 16)
            let pixel = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                               space: CGColorSpaceCreateDeviceRGB(),
                                               bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            pixel.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            let rgb = try #require(pixel.data).assumingMemoryBound(to: UInt8.self)
            #expect(rgb[0] > 240 && rgb[1] < 15 && rgb[2] < 15)
            if preset == .website {
                let names = try FileManager.default.contentsOfDirectory(atPath: output.path)
                #expect(Set(names) == ["README.txt", "index.html", "model.glb", "three.js"])
            }
            let sentinel = Data("Keep existing work".utf8)
            try sentinel.write(to: file)
            await #expect(throws: (any Error).self) {
                try await SpatialExport.save(model: model, widthMetres: 1, preset: preset, to: output)
            }
            #expect(try Data(contentsOf: file) == sentinel)
        }
    }

    @Test func importPackagedTexture() throws {
        try TempDirectory.withTemporaryDirectory { folder in
            let model = folder.appending(path: "private.usdz")
            try Self.fixture().write(to: model)
            let glb = folder.appending(path: "public.glb")
            let report = try MeshStudio.process(model, to: glb)
            #expect(report.before.units == "metres")
            #expect(report.after.textures == 1 && report.after.longestTextureEdge == 16)
            #expect(try Data(contentsOf: glb).range(of: Data("PrivateMarker".utf8)) == nil)
        }
    }

    private static func fixture() throws -> Data {
        let scene = """
        #usda 1.0
        (
            defaultPrim = "PrivateMarker"
            metersPerUnit = 1
            upAxis = "Y"
        )
        def Xform "PrivateMarker" {
            def Mesh "Triangle" (
                prepend apiSchemas = ["MaterialBindingAPI"]
            ) {
                int[] faceVertexCounts = [3]
                int[] faceVertexIndices = [0, 1, 2]
                point3f[] points = [(2, 3, 4), (4, 3, 4), (2, 4, 4)]
                texCoord2f[] primvars:st = [(0, 0), (1, 0), (0, 1)] (
                    interpolation = "vertex"
                )
                uniform token subdivisionScheme = "none"
                rel material:binding = </PrivateMarker/Paint>
            }
            def Material "Paint" {
                token outputs:surface.connect = </PrivateMarker/Paint/Surface.outputs:surface>
                def Shader "Surface" {
                    uniform token info:id = "UsdPreviewSurface"
                    color3f inputs:diffuseColor.connect = </PrivateMarker/Paint/Color.outputs:rgb>
                    token outputs:surface
                }
                def Shader "Color" {
                    uniform token info:id = "UsdUVTexture"
                    asset inputs:file = @PrivateMarker.png@
                    float2 inputs:st.connect = </PrivateMarker/Paint/UV.outputs:result>
                    float3 outputs:rgb
                }
                def Shader "UV" {
                    uniform token info:id = "UsdPrimvarReader_float2"
                    token inputs:varname = "st"
                    float2 outputs:result
                }
            }
        }
        """
        let context = try #require(CGContext(data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let png = NSMutableData()
        let writer = try #require(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
        let metadata = [kCGImagePropertyPNGDictionary as String: [kCGImagePropertyPNGDescription as String: "PrivateMarker"]]
        CGImageDestinationAddImage(writer, try #require(context.makeImage()), metadata as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
        try #require((png as Data).range(of: Data("PrivateMarker".utf8)) != nil)
        return archive([("mesh.usda", Data(scene.utf8)), ("PrivateMarker.png", png as Data)])
    }

    // USDZ is an uncompressed ZIP with each payload aligned to 64 bytes.
    private static func archive(_ entries: [(String, Data)]) -> Data {
        var zip = Data(), directory = Data()
        func short(_ n: Int) -> Data { withUnsafeBytes(of: UInt16(n)) { Data($0) } }
        func long(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n)) { Data($0) } }
        for (path, bytes) in entries {
            let name = Data(path.utf8)
            var crc = UInt32.max
            for byte in bytes {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
            }
            var fields = short(20) + Data(count: 8)
            fields += long(Int(~crc)) + long(bytes.count) + long(bytes.count) + short(name.count)
            directory += long(0x02014b50) + short(20) + fields + Data(count: 12)
            directory += long(zip.count) + name
            let padding = (64 - (zip.count + 34 + name.count) % 64) % 64
            zip += long(0x04034b50) + fields + short(padding + 4) + name
            zip += short(0x1986) + short(padding) + Data(count: padding)
            zip += bytes
        }
        let offset = zip.count
        zip += directory
        zip += long(0x06054b50) + long(0) + short(entries.count) + short(entries.count)
        zip += long(directory.count) + long(offset) + short(0)
        return zip
    }
}
#endif
