#if os(macOS)
import Foundation
import LuttyCore
import LuttyFoundation
import simd

/// One static glTF mesh with a primitive per textured surface. All macOS targets are little-endian.
struct SpatialGLB {
    private typealias JSON = [String: Any]
    private var binary = Data()
    private var views = [JSON]()
    private var accessors = [JSON]()
    private var materials = [JSON]()
    private var images = [JSON]()
    private var primitives = [JSON]()

    static func encode(_ parts: [SpatialMesh], widthMetres: Double?) throws -> Data {
        var bounds = Bounds()
        for part in parts {
            for p in part.points { bounds.include(p) }
        }
        let width = bounds.high.x - bounds.low.x
        let scale = widthMetres.map { Float($0 / Double(width)) } ?? 1
        guard width.isFinite, width > 0, scale.isNormal, scale > 0 else {
            throw LuttyError.message("The model width cannot be scaled.")
        }
        var pivot = bounds.low * 0.5 + bounds.high * 0.5
        pivot.y = bounds.low.y
        var glb = Self()
        for part in parts {
            try Task.checkCancellation()
            try glb.add(part, pivot: pivot, scale: scale)
        }
        return try glb.file(widthMetres: widthMetres)
    }

    static func converted(_ parts: [SpatialMesh], metres: Bool, width: Float, pivot: String) throws -> Data {
        var glb = Self()
        for part in parts {
            try Task.checkCancellation()
            try glb.add(part, pivot: .zero, scale: 1)
        }
        return try glb.file(widthMetres: metres && width > 0 ? Double(width) : nil, pivot: pivot, metres: metres)
    }

    private struct Bounds {
        var low = SIMD3<Float>(repeating: .infinity)
        var high = SIMD3<Float>(repeating: -.infinity)

        mutating func include(_ point: SIMD3<Float>) {
            low = simd_min(low, point)
            high = simd_max(high, point)
        }
    }

    private mutating func add(_ part: SpatialMesh, pivot: SIMD3<Float>, scale: Float) throws {
        var bounds = Bounds()
        var positions = [Float]()
        positions.reserveCapacity(3 * part.points.count)
        for point in part.points {
            let p = (point - pivot) * scale
            guard p.finite else { throw LuttyError.message("Scaled coordinates exceed the GLB range.") }
            bounds.include(p)
            positions.append(p.x)
            positions.append(p.y)
            positions.append(p.z)
        }
        let position = attribute(positions, dimensions: 3)
        accessors[position]["min"] = [bounds.low.x, bounds.low.y, bounds.low.z]
        accessors[position]["max"] = [bounds.high.x, bounds.high.y, bounds.high.z]
        var attributes = ["POSITION": position, "TEXCOORD_0": attribute(part.uv, dimensions: 2)]
        if !part.normals.isEmpty { attributes["NORMAL"] = attribute(part.normals, dimensions: 3) }
        for surface in part.surfaces {
            let indices = surface.indices.withUnsafeBytes { append($0) }
            primitives.append(["attributes": attributes, "indices": accessors.count, "material": materials.count])
            accessors.append(["bufferView": indices, "componentType": 5125,
                              "type": "SCALAR", "count": surface.indices.count])
            var pbr: JSON = ["baseColorFactor": surface.colour, "metallicFactor": 0, "roughnessFactor": 1]
            if !surface.image.isEmpty {
                pbr["baseColorTexture"] = ["index": images.count]
                let image = surface.image.withUnsafeBytes { append($0) }
                images.append(["bufferView": image, "mimeType": surface.image.first == 137 ? "image/png" : "image/jpeg"])
            }
            materials.append(["pbrMetallicRoughness": pbr, "doubleSided": true])
        }
    }

    private mutating func attribute(_ values: [Float], dimensions: Int) -> Int {
        let view = values.withUnsafeBytes { append($0) }
        accessors.append(["bufferView": view, "componentType": 5126,
                          "type": "VEC\(dimensions)", "count": values.count / dimensions])
        return accessors.count - 1
    }

    private mutating func append(_ bytes: UnsafeRawBufferPointer) -> Int {
        views.append(["buffer": 0, "byteOffset": binary.count, "byteLength": bytes.count])
        binary.append(contentsOf: bytes)
        while binary.count % 4 != 0 { binary.append(0) }
        return views.count - 1
    }

    private func file(widthMetres: Double?, pivot: String = "bottom centre", metres: Bool = false) throws -> Data {
        var extras: JSON = ["units": widthMetres == nil && !metres ? "unknown" : "metres",
                            "orientation": "right-handed, Y up, Z toward viewer", "pivot": pivot]
        extras["widthMetres"] = widthMetres
        var root: JSON = [
            "asset": ["version": "2.0", "extras": extras] as JSON,
            "scene": 0, "scenes": [["nodes": [0]]], "nodes": [["mesh": 0]],
            "meshes": [["primitives": primitives]], "materials": materials,
            "textures": images.indices.map { ["source": $0] }, "images": images,
            "accessors": accessors, "bufferViews": views, "buffers": [["byteLength": binary.count]]
        ]
        if images.isEmpty {
            root.removeValue(forKey: "textures")
            root.removeValue(forKey: "images")
        }
        var json = try JSONSerialization.data(withJSONObject: root, options: .sortedKeys)
        while json.count % 4 != 0 { json.append(0x20) }
        let length = 28 + json.count + binary.count
        guard let size = UInt32(exactly: length) else { throw LuttyError.message("GLB exceeds 4 GiB.") }
        var file = Data(capacity: length)
        let header: [UInt32] = [0x46546C67, 2, size, UInt32(json.count), 0x4E4F534A]
        header.withUnsafeBytes { file.append(contentsOf: $0) }
        file.append(json)
        let chunk: [UInt32] = [UInt32(binary.count), 0x004E4942]
        chunk.withUnsafeBytes { file.append(contentsOf: $0) }
        file.append(binary)
        return file
    }
}
#endif
