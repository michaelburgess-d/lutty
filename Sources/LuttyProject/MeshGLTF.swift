#if os(macOS)
import Foundation
import LuttyCore
import LuttyFoundation
import simd

private typealias Object = [String: Any]
private var badModel: LuttyError { .message("Invalid glTF scene, buffer range or attribute. Use uncompressed glTF 2 triangles.") }

private extension Array {
    func at(_ index: Int?) throws -> Element {
        guard let index, indices.contains(index) else { throw badModel }
        return self[index]
    }
}

struct MeshGLTF {
    private let root: Object
    private var buffers = [Data]()
    private var images = [Data]()

    init(_ data: Data, input: inout MeshImport) throws {
        var json = data, binary = Data()
        if data.starts(with: "glTF".utf8) {
            func word(_ offset: Int) -> Int {
                data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
            }
            guard data.count >= 20, word(4) == 2, word(8) == data.count, word(16) == 0x4e4f534a else { throw badModel }
            let end = 20 + word(12)
            guard end <= data.count else { throw badModel }
            json = data.subdata(in: 20..<end)
            if end < data.count {
                guard end <= data.count-8, word(end+4) == 0x004e4942, end+8+word(end) == data.count else { throw badModel }
                binary = data.subdata(in: end+8..<data.count)
            }
        }
        guard let object = try JSONSerialization.jsonObject(with: json) as? Object,
              let asset = object["asset"] as? Object, asset["version"] as? String == "2.0" else { throw badModel }
        root = object
        input.metres = (asset["extras"] as? Object)?["units"] as? String != "unknown"
        guard object["skins"] == nil, object["animations"] == nil, object["extensionsRequired"] == nil else {
            throw LuttyError.message("Bake animation, skinning and required extensions into a static triangle mesh first.")
        }
        input.warnings.insert("Only opaque base colour and UV set 0 are converted. Other maps, vertex colours and optional extensions are ignored.")
        func payload(_ uri: String, image: Bool) throws -> Data {
            if uri.hasPrefix("data:") {
                guard let separator = uri.firstIndex(of: ","), uri[..<separator].hasSuffix(";base64"),
                      let value = Data(base64Encoded: String(uri[uri.index(after: separator)...])) else { throw badModel }
                return value
            }
            guard var path = uri.removingPercentEncoding else { throw badModel }
            if path.hasPrefix("./") { path.removeFirst(2) }
            return try input.resource(path, extensions: image ? ["png","jpg","jpeg"] : ["bin"], optional: image)
        }
        for buffer in object["buffers"] as? [Object] ?? [] {
            let bytes = try (buffer["uri"] as? String).map { try payload($0, image: false) } ?? binary
            guard let length = buffer["byteLength"] as? Int, length > 0, length <= bytes.count else { throw badModel }
            buffers.append(bytes.prefix(length))
        }
        for image in object["images"] as? [Object] ?? [] {
            if let uri = image["uri"] as? String {
                images.append(try payload(uri, image: true))
            } else {
                let (bytes, _) = try view(image["bufferView"] as? Int)
                images.append(Data(bytes))
            }
        }
    }

    private func objects(_ key: String) -> [Object] { root[key] as? [Object] ?? [] }

    private func view(_ index: Int?) throws -> (Data, Int?) {
        let spec = try objects("bufferViews").at(index)
        let buffer = try buffers.at(spec["buffer"] as? Int)
        let offset = spec["byteOffset"] as? Int ?? 0
        guard let length = spec["byteLength"] as? Int, length > 0, offset >= 0,
              offset <= buffer.count - length else { throw badModel }
        return (buffer[offset..<offset+length], spec["byteStride"] as? Int)
    }

    private func values(_ index: Int?, dimensions: Int) throws -> [UInt32] {
        let spec = try objects("accessors").at(index)
        let (bytes, spacing) = try view(spec["bufferView"] as? Int)
        let offset = spec["byteOffset"] as? Int ?? 0
        guard spec["sparse"] == nil, spec["type"] as? String == (dimensions == 1 ? "SCALAR" : "VEC\(dimensions)"),
              let count = spec["count"] as? Int, count > 0, let component = spec["componentType"] as? Int,
              let size = [5121:1, 5123:2, 5125:4, 5126:4][component], (dimensions == 1) == (component != 5126)
        else { throw badModel }
        let width = dimensions * size, step = spacing ?? width
        guard step >= width, step <= 252, offset >= 0, offset <= bytes.count-width,
              count-1 <= (bytes.count-width-offset)/step else { throw badModel }
        return try bytes.withUnsafeBytes { raw in
            var result = [UInt32]()
            result.reserveCapacity(count * dimensions)
            for i in 0..<count {
                if i.isMultiple(of: 16384) { try Task.checkCancellation() }
                for c in 0..<dimensions {
                    let pos = offset + i * step + c * size
                    switch size {
                    case 1: result.append(UInt32(raw[pos]))
                    case 2: result.append(UInt32(raw.loadUnaligned(fromByteOffset: pos, as: UInt16.self)))
                    default: result.append(raw.loadUnaligned(fromByteOffset: pos, as: UInt32.self))
                    }
                }
            }
            return result
        }
    }

    private func primitive(_ spec: Object, world: simd_float4x4) throws -> SpatialMesh {
        guard spec["mode"] as? Int ?? 4 == 4, spec["targets"] == nil,
              let attrs = spec["attributes"] as? [String: Int] else { throw badModel }
        let p = try values(attrs["POSITION"], dimensions: 3).map(Float.init(bitPattern:))
        let count = p.count / 3
        var mesh = SpatialMesh()
        let linear = simd_float3x3(columns: (world[0].xyzMesh, world[1].xyzMesh, world[2].xyzMesh))
        guard linear.determinant.isNormal else { throw badModel }
        let normal = linear.inverse.transpose
        let normals = try attrs["NORMAL"].map { try values($0, dimensions: 3).map(Float.init(bitPattern:)) }
        guard normals == nil || normals?.count == p.count else { throw badModel }
        for i in stride(from: 0, to: p.count, by: 3) {
            mesh.points.append((world * SIMD4(p[i],p[i+1],p[i+2],1)).xyzMesh)
            if let n = normals {
                let direction = simd_normalize(normal * SIMD3(n[i],n[i+1],n[i+2]))
                mesh.normals += [direction.x, direction.y, direction.z]
            }
        }
        mesh.uv = try attrs["TEXCOORD_0"].map { try values($0, dimensions: 2).map(Float.init(bitPattern:)) }
            ?? Array(repeating: 0, count: 2 * count)
        var indices = try (spec["indices"] as? Int).map { try values($0, dimensions: 1) } ?? (0..<count).map { UInt32($0) }
        guard mesh.uv.count == 2 * count, indices.count.isMultiple(of: 3), indices.allSatisfy({ $0 < count }) else { throw badModel }
        if linear.determinant < 0 {
            for i in stride(from: 0, to: indices.count, by: 3) { indices.swapAt(i, i+1) }
        }
        var surface = SpatialMesh.Surface(indices: indices)
        if let id = spec["material"] as? Int {
            let material = try objects("materials").at(id)
            let pbr = material["pbrMetallicRoughness"] as? Object ?? [:]
            if let colour = pbr["baseColorFactor"] as? [NSNumber] {
                guard colour.count == 4 else { throw badModel }
                surface.colour = colour.map(\.floatValue)
                surface.colour[3] = 1
            }
            if let map = pbr["baseColorTexture"] as? Object {
                guard attrs["TEXCOORD_0"] != nil, map["texCoord"] as? Int ?? 0 == 0 else {
                    throw LuttyError.message("A texture requires UV set 0.")
                }
                let texture = try objects("textures").at(map["index"] as? Int)
                surface.image = try images.at(texture["source"] as? Int)
            }
        }
        mesh.surfaces.append(surface)
        return mesh
    }

    func parts() throws -> [SpatialMesh] {
        let nodes = objects("nodes"), scenes = objects("scenes"), meshes = objects("meshes")
        var visited = Set<Int>(), result = [SpatialMesh]()
        func visit(_ id: Int, _ parent: simd_float4x4, depth: Int) throws {
            guard depth < 256, visited.insert(id).inserted else { throw badModel }
            let node = try nodes.at(id)
            func vector(_ name: String, _ fallback: [Float]) throws -> [Float] {
                guard let value = node[name] else { return fallback }
                guard let numbers = value as? [NSNumber], numbers.count == fallback.count else { throw badModel }
                return numbers.map(\.floatValue)
            }
            var local = matrix_identity_float4x4
            if node["matrix"] != nil {
                let m = try vector("matrix", Array(repeating: 0, count: 16))
                for i in 0..<4 { local[i] = SIMD4(m[4*i], m[4*i+1], m[4*i+2], m[4*i+3]) }
            } else {
                let t = try vector("translation", [0,0,0]), s = try vector("scale", [1,1,1])
                let r = try vector("rotation", [0,0,0,1])
                local = simd_float4x4(simd_quatf(ix: r[0], iy: r[1], iz: r[2], r: r[3]).normalized)
                for i in 0..<3 { local[i] *= s[i] }
                local[3] = SIMD4(t[0], t[1], t[2], 1)
            }
            let world = parent * local
            if let index = node["mesh"] as? Int {
                let mesh = try meshes.at(index)
                guard let specs = mesh["primitives"] as? [Object] else { throw badModel }
                for spec in specs { result.append(try primitive(spec, world: world)) }
            }
            for child in node["children"] as? [Int] ?? [] { try visit(child, world, depth: depth+1) }
        }
        let scene = try scenes.at(root["scene"] as? Int ?? 0)
        for id in scene["nodes"] as? [Int] ?? [] { try visit(id, matrix_identity_float4x4, depth: 0) }
        return result
    }
}

private extension SIMD4 where Scalar == Float {
    var xyzMesh: SIMD3<Float> { SIMD3(x,y,z) }
}
#endif
