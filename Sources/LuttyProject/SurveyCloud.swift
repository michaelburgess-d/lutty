import Foundation
import simd

public struct SurveyPoint: Sendable {
    public let position: SIMD3<Double>
    public let color: SIMD3<UInt8>?

    init(_ x: Double, _ y: Double, _ z: Double, _ rgb: [Double]) throws {
        guard [x,y,z].allSatisfy({ abs($0) < 1e100 }), rgb.allSatisfy({ (0...255).contains($0) })
        else { throw SurveyError("Invalid coordinates or RGB outside 0–255.") }
        position = SIMD3(x,y,z)
        color = rgb.isEmpty ? nil : SIMD3<UInt8>(rgb.map { UInt8($0.rounded()) })
    }
}

public struct SurveyPlane: Sendable {
    public let axis: Int
    public let coordinate: Double
    public let support: Int
    public var kind: String { axis == 2 ? "Floor" : "Wall" }
    public var name: String { ["X","Y","Z"][axis] }
}

public struct SurveyCloud: Sendable {
    public let points: [SurveyPoint]
    public let low: SIMD3<Double>
    public let high: SIMD3<Double>

    init(_ points: [SurveyPoint]) throws {
        guard let first = points.first else { throw SurveyError("No survey points in this selection.") }
        self.points = points
        low = points.reduce(first.position) { simd_min($0, $1.position) }
        high = points.reduce(first.position) { simd_max($0, $1.position) }
    }

    public func distance(_ a: Int, _ b: Int) throws -> Double {
        guard points.indices.contains(a), points.indices.contains(b) else { throw SurveyError("Point index outside selection.") }
        return simd_distance(points[a].position, points[b].position)
    }

    /// Inclusive source-space bounds. Keep the first measured return in each occupied voxel.
    public func selected(minimum: SIMD3<Double>, maximum: SIMD3<Double>, voxel: Double) throws -> Self {
        guard voxel.isFinite, voxel >= 0, (0..<3).allSatisfy({
            minimum[$0].isFinite && maximum[$0].isFinite && minimum[$0] <= maximum[$0]
        }) else { throw SurveyError("Check crop limits and voxel size.") }
        var occupied = Set<SIMD3<Double>>()
        return try Self(points.filter { point in
            let p = point.position
            guard simd_min(p, maximum) == p, simd_max(p, minimum) == p else { return false }
            return voxel == 0 || occupied.insert(((p - low) / voxel).rounded(.down)).inserted
        })
    }

    /// Axis-aligned hypotheses only. Reject peaks supported by just a line.
    public func candidates() -> [SurveyPlane] {
        var result = [SurveyPlane]()
        for axis in [2,0,1] {
            let width = max((high[axis] - low[axis]) / 200, 1e-120)
            var bins = [Int: [Int]]()
            for (i, p) in points.enumerated() {
                let bin = Int(((p.position[axis] - low[axis]) / width).rounded())
                bins[bin, default: []].append(i)
            }
            let peaks = bins.keys.sorted {
                let a = bins[$0]!.count, b = bins[$1]!.count
                return a == b ? $0 < $1 : a > b
            }
            for bin in peaks {
                let ids = bins[bin]!
                guard ids.count >= max(3, points.count / 25) else { break }
                if axis == 2 && bin > 80 { continue }
                let origin = points[ids[0]].position
                func projected(_ i: Int) -> SIMD2<Double> {
                    let delta = points[i].position - origin
                    return SIMD2(delta[(axis + 1) % 3], delta[(axis + 2) % 3])
                }
                guard let v = ids.lazy.map(projected).first(where: { $0 != .zero }),
                      ids.contains(where: { let u = projected($0); return v.x * u.y != v.y * u.x }) else { continue }
                let mean = ids.reduce(0.0) { $0 + points[$1].position[axis] } / Double(ids.count)
                result.append(SurveyPlane(axis: axis, coordinate: mean, support: ids.count))
                break
            }
        }
        return result
    }

    /// Project onto a regular grid in the chosen view. Never bridge empty cells.
    public func exportMesh(to url: URL, view: SurveyView) throws -> Int {
        let (x,y,z) = view.axes
        let size = max(high[x] - low[x], high[y] - low[y])
        guard size > 0 else { throw SurveyError("Choose a wider projection.") }
        let resolution = min(512, max(1, Int(sqrt(Double(points.count))) - 1))
        let stride = resolution + 1
        var grid = Array<SIMD3<Double>?>(repeating: nil, count: stride * stride)
        for point in points {
            let p = point.position
            func cell(_ axis: Int) -> Int { Int(((p[axis] - low[axis]) / size * Double(resolution)).rounded()) }
            let index = cell(y) * stride + cell(x)
            if grid[index].map({ p[z] > $0[z] }) ?? true { grid[index] = p }
        }
        var obj = "# Provisional inferred surface in source coordinates\no Survey\n"
        var ids = [Int](repeating: 0, count: grid.count)
        var vertices = 0, faces = 0
        for (i, value) in grid.enumerated() {
            guard let p = value else { continue }
            vertices += 1
            ids[i] = vertices
            obj += "v \(p.x) \(p.y) \(p.z)\n"
        }
        for i in 0..<(grid.count - stride) where i % stride != resolution {
            let corners = [i,i+1,i+stride+1,i+stride].map { ids[$0] }.filter { $0 > 0 }
            guard corners.count >= 3 else { continue }
            for j in 2..<corners.count {
                obj += "f \(corners[0]) \(corners[j-1]) \(corners[j])\n"
                faces += 1
            }
        }
        guard faces > 0 else { throw SurveyError("No adjacent triangles. Change view or crop.") }
        try Data(obj.utf8).write(to: url, options: .withoutOverwriting)
        return faces
    }
}
