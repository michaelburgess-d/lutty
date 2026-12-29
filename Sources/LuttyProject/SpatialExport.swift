#if os(macOS)
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import ModelIO
import simd

public enum SpatialExport {
    /// Static, opaque Apple Object Capture models. Width is the world X extent after axis conversion.
    public static func save(model: URL, widthMetres: Double?, preset: SpatialPreset, to output: URL) async throws {
        guard [.glb, .html, .website].contains(preset) else {
            throw LuttyError.message("Choose GLB or Website for an object.")
        }
        guard model.isFileURL, model.pathExtension.lowercased() == "usdz", output.isFileURL else {
            throw LuttyError.message("Choose a local Object Capture USDZ and a local export destination.")
        }
        if let widthMetres, !widthMetres.isFinite || widthMetres <= 0 {
            throw LuttyError.message("Enter a positive, finite width in metres.")
        }
        guard case .missing = UnifyDestination.check(output) else {
            throw LuttyError.message("Choose an unused export name.")
        }
        try Task.checkCancellation()
        let glb = try autoreleasepool {
            let asset = MDLAsset(url: model)
            asset.loadTextures()
            let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
            guard !meshes.isEmpty else { throw LuttyError.message("No mesh was found in the USDZ.") }
            let rotation = simd_quatf(from: asset.upAxis, to: SIMD3<Float>(0, 1, 0))
            let parts = try meshes.map { try SpatialMesh($0, rotation: rotation) }
            return try SpatialGLB.encode(parts, widthMetres: widthMetres)
        }
        try Task.checkCancellation()
        let folder = output.deletingLastPathComponent().appendingPathComponent(".lutty-\(UUID())")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var publishedFolder = false
        defer { if !publishedFolder { try? files.removeItem(at: folder) } }
        let file = folder.appendingPathComponent(preset == .html ? "index.html" : "model.glb")
        if preset == .html {
            let page = viewer(embedding: glb)
            try Data(page.utf8).write(to: file, options: .withoutOverwriting)
        } else {
            try glb.write(to: file, options: .withoutOverwriting)
        }
        if preset == .website {
            try Data(ThreeRuntime.script.utf8).write(to: folder.appendingPathComponent("three.js"), options: .withoutOverwriting)
            try Data(viewer().utf8).write(to: folder.appendingPathComponent("index.html"), options: .withoutOverwriting)
            let instructions = """
            Preview offline with Lutty or run lutty-cli preview . in this folder. Alternatively run
            python3 -m http.server 8000 --bind 127.0.0.1
            here and open http://127.0.0.1:8000/ with WebGL 2 enabled.
            Three.js is included locally. Keep the files together.
            model.glb (\(glb.count) bytes) embeds its textures and can also be used offline.
            Right-handed, +Y up, +Z toward the initial view, origin at bottom centre.
            \(widthMetres.map { "Width in metres: \($0)" } ?? "Physical scale unknown. Source dimensions retained.")
            """
            try Data(instructions.utf8).write(to: folder.appendingPathComponent("README.txt"), options: .withoutOverwriting)
        }
        try Task.checkCancellation()
        let staged = preset == .website ? folder : file
        guard renamex_np(staged.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        publishedFolder = preset == .website
    }
}

struct SpatialMesh {
    var points: [SIMD3<Float>] = []
    var normals: [Float] = []
    var uv: [Float] = []
    struct Surface {
        var indices: [UInt32]
        var image = Data()
        var colour: [Float] = [1, 1, 1, 1]
    }
    var surfaces: [Surface] = []
    var warnings = Set<String>()

    init() {}

    init(_ mesh: MDLMesh, rotation: simd_quatf, importing: Bool = false) throws {
        let count = mesh.vertexCount
        let coordinates = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeTextureCoordinate, as: .float2)
        guard count >= 3, count < Int(UInt32.max),
              let positions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributePosition, as: .float3),
              importing || coordinates != nil,
              let groups = mesh.submeshes as? [MDLSubmesh], !groups.isEmpty else {
            throw LuttyError.message("A mesh is missing positions, texture coordinates or faces.")
        }
        let directions = mesh.vertexAttributeData(forAttributeNamed: MDLVertexAttributeNormal, as: .float3)
        var world = matrix_identity_float4x4
        var ancestor: MDLObject? = mesh
        while let node = ancestor {
            if let transform = node.transform {
                world = transform.matrix * world
                if transform.resetsTransform { break }
            }
            ancestor = node.parent
        }
        let linear = simd_float3x3(columns: (world.columns.0.xyz, world.columns.1.xyz, world.columns.2.xyz))
        guard linear.determinant.isFinite, linear.determinant != 0 else {
            throw LuttyError.message("A mesh has a singular transform.")
        }
        let normalMatrix = linear.inverse.transpose
        points.reserveCapacity(count)
        uv.reserveCapacity(2 * count)
        if directions != nil { normals.reserveCapacity(3 * count) }
        for i in 0..<count {
            if i.isMultiple(of: 16384) { try Task.checkCancellation() }
            let p = try positions.vector(i)
            let point = rotation.act((world * SIMD4<Float>(p, 1)).xyz)
            let st = try coordinates?.vector(i, pair: true) ?? .zero
            guard point.finite, st.finite else { throw LuttyError.message("Invalid mesh coordinates.") }
            points.append(point)
            // USD's texture origin is bottom left, glTF's is top left.
            uv.append(st.x)
            uv.append(1 - st.y)
            if let directions {
                let n = simd_normalize(rotation.act(normalMatrix * (try directions.vector(i))))
                guard n.finite else { throw LuttyError.message("Invalid surface normal.") }
                normals.append(n.x)
                normals.append(n.y)
                normals.append(n.z)
            }
        }
        for group in groups {
            try Task.checkCancellation()
            let stride = Int(group.indexType.rawValue) / 8
            guard group.geometryType == .triangles, group.indexCount > 0, group.indexCount % 3 == 0,
                  [1, 2, 4].contains(stride), group.indexCount <= group.indexBuffer.length / stride else {
                throw LuttyError.message("Expected a complete triangle mesh.")
            }
            let map = group.indexBuffer.map()
            var indices = [UInt32]()
            indices.reserveCapacity(group.indexCount)
            try withExtendedLifetime(map) {
                for i in 0..<group.indexCount {
                    let ptr = map.bytes.advanced(by: i * stride)
                    let index: UInt32
                    switch stride {
                    case 1: index = UInt32(ptr.load(as: UInt8.self))
                    case 2: index = UInt32(ptr.loadUnaligned(as: UInt16.self))
                    default: index = ptr.loadUnaligned(as: UInt32.self)
                    }
                    guard index < count else { throw LuttyError.message("Triangle index outside mesh.") }
                    indices.append(index)
                }
            }
            if linear.determinant < 0 {
                for i in Swift.stride(from: 0, to: indices.count, by: 3) { indices.swapAt(i, i + 1) }
            }
            let properties = group.material?.properties(with: .baseColor) ?? []
            var surface = Surface(indices: indices)
            if let texture = properties.compactMap({ $0.textureSamplerValue?.texture }).first,
               let image = texture.imageFromTexture()?.takeUnretainedValue(), coordinates != nil {
                surface.image = try Self.encode(image, limit: importing ? nil : 4096, quality: 0.92)
            } else if importing {
                if let diffuse = properties.first(where: { $0.type == .float3 }) {
                    let rgb = diffuse.float3Value
                    surface.colour = [rgb.x, rgb.y, rgb.z, 1]
                } else {
                    warnings.insert("Missing or unreadable base colour or UVs. Using white where unavailable.")
                }
            } else {
                throw LuttyError.message("The USDZ is missing a base colour texture.")
            }
            surfaces.append(surface)
        }
    }

    // Redraw pixels to remove source metadata. Use lossless PNG for the archive.
    static func encode(_ image: CGImage, limit: Int?, quality: Double) throws -> Data {
        let failure = LuttyError.message("Could not read or encode the base colour texture.")
        guard image.width > 0, image.height > 0, image.width <= 100_000_000 / image.height, let space = CGColorSpace(name: CGColorSpace.sRGB) else { throw failure }
        let scale = min(1, Double(limit ?? max(image.width, image.height)) / Double(max(image.width, image.height)))
        let w = max(1, Int(Double(image.width) * scale)), h = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw failure }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let data = NSMutableData()
        guard let bitmap = context.makeImage(),
              let writer = CGImageDestinationCreateWithData(data, (limit == nil ? "public.png" : "public.jpeg") as CFString, 1, nil) else { throw failure }
        CGImageDestinationAddImage(writer, bitmap, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw failure }
        return data as Data
    }
}

private extension MDLVertexAttributeData {
    func vector(_ i: Int, pair: Bool = false) throws -> SIMD3<Float> {
        let size = pair ? 8 : 12
        guard stride >= size, bufferSize >= size, i <= (bufferSize - size) / stride else {
            throw LuttyError.message("Incomplete vertex buffer.")
        }
        let ptr = dataStart.advanced(by: i * stride)
        return SIMD3(ptr.loadUnaligned(as: Float.self), ptr.loadUnaligned(fromByteOffset: 4, as: Float.self),
                     pair ? 0 : ptr.loadUnaligned(fromByteOffset: 8, as: Float.self))
    }
}

private extension SIMD4 where Scalar == Float {
    var xyz: SIMD3<Float> { SIMD3(x, y, z) }
}

extension SIMD3 where Scalar == Float {
    var finite: Bool { x.isFinite && y.isFinite && z.isFinite }
}
#endif
