#if os(macOS)
import Darwin
import Foundation
import ImageIO
import LuttyCore
import LuttyFoundation
import simd

public struct MeshOptions: Sendable, Equatable {
    public enum Pivot: String, CaseIterable, Sendable { case original, centre, floor }
    public enum Preset: String, CaseIterable, Sendable {
        case mobile, web, desktop, archive

        public var target: String {
            switch self {
            case .mobile: "5–10 MB"
            case .web: "10–30 MB"
            case .desktop: "30–100 MB"
            case .archive: "Full resolution"
            }
        }

        var budget: Int? {
            switch self {
            case .mobile: 10_000_000
            case .web: 30_000_000
            case .desktop: 100_000_000
            case .archive: nil
            }
        }

        var resolution: Int {
            switch self {
            case .mobile: 1024
            case .web: 2048
            case .desktop: 4096
            case .archive: 8192
            }
        }
    }

    public var pivot = Pivot.original
    public var preset = Preset.archive
    public var rotation = SIMD3<Float>.zero
    public var scale: Float = 1
    public var widthMetres: Float?
    public var lod = 0
    public init() {}
}

public struct MeshStats: Encodable, Sendable {
    public var vertices = 0, triangles = 0, materials = 0, textures = 0, longestTextureEdge = 0
    public struct Material: Encodable, Sendable {
        public let triangles: Int
        public let baseColour: [Float]
        public let textureWidth, textureHeight: Int
    }
    public var surfaces: [Material] = []
    public var low = SIMD3<Float>(repeating: .infinity)
    public var high = SIMD3<Float>(repeating: -.infinity)
    public var bytes: Int
    public var units: String

    init(_ meshes: [SpatialMesh], bytes: Int, metres: Bool) throws {
        self.bytes = bytes
        units = metres ? "metres" : "unknown"
        for mesh in meshes {
            guard mesh.normals.allSatisfy(\.isFinite), mesh.uv.allSatisfy(\.isFinite) else { throw badGeometry }
            vertices += mesh.points.count
            for point in mesh.points {
                guard point.finite else { throw badGeometry }
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            for surface in mesh.surfaces {
                guard surface.colour.allSatisfy({ (0...1).contains($0) }) else { throw badGeometry }
                triangles += surface.indices.count / 3
                materials += 1
                let image = surface.image.isEmpty ? nil : try meshImage(surface.image)
                surfaces.append(Material(triangles: surface.indices.count / 3, baseColour: surface.colour,
                                         textureWidth: image?.width ?? 0, textureHeight: image?.height ?? 0))
                if let image {
                    textures += 1
                    longestTextureEdge = max(longestTextureEdge, image.width, image.height)
                }
            }
        }
        guard triangles > 0, (high-low).finite, (high-low).max() > 0 else { throw badGeometry }
    }
}

private var badGeometry: LuttyError { .message("Expected a nonempty triangle mesh with finite coordinates and valid colours.") }

private func meshImage(_ data: Data) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let type = CGImageSourceGetType(source) as String?, ["public.png","public.jpeg"].contains(type),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw LuttyError.message("A base colour texture is unreadable. Use PNG or JPEG.")
    }
    return image
}

public struct MeshReport: Encodable, Sendable {
    public let before, after: MeshStats
    public let preset: String
    public let lod: Int
    public let maxVertexMovement: Float
    public let budgetBytes: Int?
    public let overByBytes: Int
    public let warnings: [String]
}

public enum MeshStudio {
    public static func process(_ source: URL, options: MeshOptions = .init(), to output: URL? = nil) throws -> MeshReport {
        let ext = output?.pathExtension.lowercased() ?? "glb"
        if let output {
            guard output.isFileURL, ["glb","html"].contains(ext), case .missing = UnifyDestination.check(output) else {
                throw LuttyError.message("Choose a new local .glb or .html file.")
            }
        }
        guard (0...2).contains(options.lod), options.rotation.finite, options.scale.isNormal, options.scale > 0,
              options.widthMetres == nil || options.scale == 1 else {
            throw LuttyError.message("Use LOD 0–2, finite angles and either a positive scale or a measured width.")
        }
        var input = MeshImport(source: source)
        var parts = try input.load()
        let before = try MeshStats(parts, bytes: input.sizes.values.reduce(0,+), metres: input.metres)
        var rotation = simd_quatf(angle: 0, axis: SIMD3(1,0,0))
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for i in 0..<3 {
            var axis = SIMD3<Float>.zero
            axis[i] = 1
            rotation = simd_quatf(angle: options.rotation[i] * (.pi / 180), axis: axis) * rotation
        }
        for i in parts.indices {
            input.warnings.formUnion(parts[i].warnings)
            for j in parts[i].points.indices {
                let p = rotation.act(parts[i].points[j])
                parts[i].points[j] = p
                low = simd_min(low, p)
                high = simd_max(high, p)
            }
            for j in stride(from: 0, to: parts[i].normals.count, by: 3) {
                let n = rotation.act(SIMD3(parts[i].normals[j], parts[i].normals[j+1], parts[i].normals[j+2]))
                for k in 0..<3 { parts[i].normals[j+k] = n[k] }
            }
        }
        var pivot = low * 0.5 + high * 0.5
        if options.pivot == .floor { pivot.y = low.y }
        if options.pivot == .original { pivot = .zero }
        let scale = options.widthMetres.map { $0 / (high.x-low.x) } ?? options.scale
        guard scale.isNormal, scale > 0 else { throw LuttyError.message("Cannot scale this model to the requested width.") }
        let preset = options.preset
        let lossless = preset == .archive && options.lod == 0
        let edge = preset.resolution >> options.lod
        let quality = preset == .mobile ? 0.72 : preset == .web ? 0.84 : 0.94
        var movement: Float = 0
        for i in parts.indices {
            try Task.checkCancellation()
            parts[i].points = parts[i].points.map { ($0-pivot)*scale }
            guard parts[i].points.allSatisfy(\.finite) else { throw badGeometry }
            if !lossless {
                let cells = min(edge / 4, max(2, Int(sqrt(Double(parts[i].points.count))) >> (options.lod + (preset == .mobile ? 1 : 0))))
                movement = max(movement, try parts[i].cluster(cells: cells))
            }
            for j in parts[i].surfaces.indices {
                let data = parts[i].surfaces[j].image
                if data.isEmpty { continue }
                parts[i].surfaces[j].image = try SpatialMesh.encode(meshImage(data), limit: lossless ? nil : edge, quality: quality)
            }
        }
        let metres = input.metres || options.widthMetres != nil
        var after = try MeshStats(parts, bytes: 0, metres: metres)
        let glb = try SpatialGLB.converted(parts, metres: metres, width: after.high.x-after.low.x, pivot: options.pivot.rawValue)
        let data = ext == "html" ? Data(SpatialExport.viewer(embedding: glb).utf8) : glb
        after.bytes = data.count
        if movement > 0 { input.warnings.insert("Vertex clustering can change silhouettes and UV seams. Inspect thin features at this LOD.") }
        let excess = max(0, data.count - (preset.budget ?? data.count))
        if excess > 0 { input.warnings.insert("Over budget by \(excess) bytes. Try a coarser LOD.") }
        try Task.checkCancellation()
        if let output {
            let temp = output.deletingLastPathComponent().appendingPathComponent(".lutty-\(UUID()).tmp")
            try data.write(to: temp, options: .withoutOverwriting)
            defer { try? FileManager.default.removeItem(at: temp) }
            try Task.checkCancellation()
            guard renamex_np(temp.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        return MeshReport(before: before, after: after, preset: preset.rawValue, lod: options.lod,
                          maxVertexMovement: movement, budgetBytes: preset.budget, overByBytes: excess,
                          warnings: input.warnings.sorted())
    }
}

private extension SpatialMesh {
    // Collapse vertices to an existing sample per cell. Keep seams and disconnected materials apart.
    struct Cell: Hashable {
        let position: SIMD3<Int>
        let uv: SIMD2<Int>
        let normal: SIMD3<Int>
    }

    mutating func cluster(cells: Int) throws -> Float {
        guard points.count > 4 else { return 0 }
        let low = points.reduce(points[0], simd_min)
        let extent = (points.reduce(points[0], simd_max) - low).max()
        guard extent.isNormal else { return 0 }
        var compact = SpatialMesh(), movement: Float = 0
        for surface in surfaces {
            var table = [Cell: UInt32](), remap = [UInt32: UInt32]()
            var simplified = surface
            simplified.indices = []
            for old in surface.indices where remap[old] == nil {
                let i = Int(old)
                let p = (points[i] - low) / extent * Float(cells)
                let st = SIMD2(uv[2*i], uv[2*i+1]) * Float(max(2,cells/4))
                guard st.x.magnitude < 1e12, st.y.magnitude < 1e12 else { throw badGeometry }
                let n = normals.isEmpty ? SIMD3<Float>.zero : SIMD3(normals[3*i], normals[3*i+1], normals[3*i+2])
                let key = Cell(position: SIMD3<Int>(p.rounded(.toNearestOrEven)),
                               uv: SIMD2<Int>(st.rounded(.toNearestOrEven)),
                               normal: SIMD3<Int>((n*2).rounded(.toNearestOrEven)))
                if let index = table[key] {
                    remap[old] = index
                    movement = max(movement, simd_distance(points[i], compact.points[Int(index)]))
                } else {
                    let index = UInt32(compact.points.count)
                    table[key] = index
                    remap[old] = index
                    compact.points.append(points[i])
                    compact.uv += [uv[2*i],uv[2*i+1]]
                    if !normals.isEmpty { compact.normals += [n.x,n.y,n.z] }
                }
            }
            for i in stride(from: 0, to: surface.indices.count, by: 3) {
                guard let a = remap[surface.indices[i]], let b = remap[surface.indices[i+1]],
                      let c = remap[surface.indices[i+2]] else { throw badGeometry }
                if a != b && b != c && a != c { simplified.indices += [a,b,c] }
            }
            guard !simplified.indices.isEmpty else { return 0 }
            compact.surfaces.append(simplified)
        }
        guard compact.points.count < points.count else { return 0 }
        self = compact
        return movement
    }
}
#endif
