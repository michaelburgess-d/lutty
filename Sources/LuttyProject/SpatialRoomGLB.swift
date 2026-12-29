#if os(macOS)
import Foundation
import CoreGraphics
import ImageIO

extension SpatialRoom {
    package static func materialMaps() throws -> [String: Data] {
        let palette = ["oak": [188,132,81], "sage": [81,128,115], "ink": [45,52,59], "plaster": [236,226,208]]
        return try palette.mapValues { color in
            var pixels = Data()
            for y in 0..<64 {
                for x in 0..<64 {
                    let grain = sin(Double(x) * 1.6 + sin(Double(y) / 10))
                    let shade = Int(grain * (color == palette["oak"] ? 14 : 2))
                    for channel in color { pixels.append(UInt8(channel + shade)) }
                    pixels.append(255)
                }
            }
            let png = NSMutableData()
            guard let provider = CGDataProvider(data: pixels as CFData),
                  let image = CGImage(width: 64, height: 64, bitsPerComponent: 8, bitsPerPixel: 32,
                                      bytesPerRow: 256, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                      provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
                  let destination = CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil)
            else { throw CocoaError(.fileWriteUnknown) }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
            return png as Data
        }
    }

    /// Share one flat-shaded cube across all parts. Each face has its own normals and UVs.
    private static var cube: Data {
        var data = Data()
        for axis in 0..<3 {
            for sign: Float in [-1, 1] {
                for corner in [0, 1, 3, 0, 3, 2] {
                    let u = Float(corner & 1), v = Float(corner >> 1)
                    var point = [Float](repeating: 0, count: 3)
                    var normal = point
                    normal[axis] = sign
                    point[axis] = sign * 0.5
                    point[(axis + 1) % 3] = (u - 0.5) * sign
                    point[(axis + 2) % 3] = v - 0.5
                    for value in point + normal + [u, v] { data.appendWord(value.bitPattern) }
                }
            }
        }
        return data
    }

    static func glb(_ models: [(Item, [Box])], maps: [String: Data], local: Bool = false) throws -> Data {
        typealias JSON = [String: Any]
        var binary = cube
        var views: [JSON] = [["buffer": 0, "byteLength": binary.count, "byteStride": 32, "target": 34962]]
        let accessors: [JSON] = [
            ["bufferView": 0, "componentType": 5126, "count": 36, "type": "VEC3",
             "min": [-0.5,-0.5,-0.5], "max": [0.5,0.5,0.5]],
            ["bufferView": 0, "byteOffset": 12, "componentType": 5126, "count": 36, "type": "VEC3"],
            ["bufferView": 0, "byteOffset": 24, "componentType": 5126, "count": 36, "type": "VEC2"]
        ]
        var nodes = [JSON](), meshes = [JSON](), images = [JSON](), materials = [JSON]()
        var roots = [Int](), indices = [String: Int]()
        for (item, parts) in models {
            var children = [Int]()
            for box in parts {
                let name = maps.isEmpty ? "collision" : box.finish
                if indices[name] == nil {
                    indices[name] = meshes.count
                    var primitive: JSON = ["attributes": ["POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2]]
                    if let png = maps[name] {
                        images.append(["bufferView": views.count, "mimeType": "image/png"])
                        views.append(["buffer": 0, "byteOffset": binary.count, "byteLength": png.count])
                        binary.append(png)
                        binary.align(0)
                        let pbr: JSON = ["baseColorTexture": ["index": materials.count],
                                         "metallicFactor": 0, "roughnessFactor": 0.8]
                        primitive["material"] = materials.count
                        materials.append(["name": name, "pbrMetallicRoughness": pbr])
                    }
                    meshes.append(["primitives": [primitive]])
                }
                children.append(nodes.count)
                nodes.append(["mesh": indices[name]!, "translation": box.center, "scale": box.size])
            }
            if children.isEmpty { continue }
            let angle = local ? 0 : item.yaw / 2
            roots.append(nodes.count)
            nodes.append(["name": item.id, "extras": ["id": item.id], "children": children,
                          "rotation": [0, sin(angle), 0, cos(angle)], "translation": local ? [0,0,0] : item.position])
        }
        var document: JSON = [
            "asset": ["version": "2.0", "generator": "Lutty Study"], "scene": 0,
            "scenes": [["nodes": roots]], "nodes": nodes, "meshes": meshes, "accessors": accessors,
            "bufferViews": views, "buffers": [["byteLength": binary.count]]
        ]
        if !images.isEmpty {
            document["images"] = images
            document["textures"] = images.indices.map { ["source": $0] }
            document["materials"] = materials
        }
        var json = try JSONSerialization.data(withJSONObject: document, options: [.sortedKeys])
        json.align(32)
        var result = Data()
        for word: UInt32 in [0x46546C67, 2, UInt32(28 + json.count + binary.count),
                             UInt32(json.count), 0x4E4F534A] { result.appendWord(word) }
        result.append(json)
        result.appendWord(UInt32(binary.count))
        result.appendWord(0x004E4942)
        result.append(binary)
        return result
    }
}

private extension Data {
    mutating func appendWord(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    mutating func align(_ padding: UInt8) {
        while count % 4 != 0 { append(padding) }
    }
}
#endif
