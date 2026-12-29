import Foundation
import LuttyProject

enum SurveyCommands {
    static let commands: [Command] = [
        .init("spatial survey-inspect FILE [--crop xmin,ymin,zmin,xmax,ymax,zmax] [--voxel SIZE]",
              1...1, values: ["crop", "voxel"]),
        .init("spatial survey-measure FILE INDEX0 INDEX1 [--crop BOUNDS] [--voxel SIZE]",
              3...3, values: ["crop", "voxel"]),
        .init("spatial survey-preview FILE OUTPUT.png [--view xy|yz|zx] [--depth] [--crop BOUNDS] [--voxel SIZE]",
              2...2, values: ["crop", "voxel", "view"], flags: ["depth"]),
        .init("spatial survey-mesh FILE OUTPUT.obj [--view xy|yz|zx] [--crop BOUNDS] [--voxel SIZE]",
              2...2, values: ["crop", "voxel", "view"])
    ]

    static func run(_ command: Invocation, project: URL) async throws -> Any {
        let args = command.arguments
        func url(_ index: Int) -> URL { URL(fileURLWithPath: WorkspaceState.path(args[index])) }
        func xyz(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }
        guard let view = SurveyView(rawValue: command["view"] ?? "xy"),
              let voxel = Double(command["voxel"] ?? "0") else { throw CLIError.usage(command.command.usage) }
        let source = try SurveyCloud.load(url(0))
        var low = source.low, high = source.high
        if let bounds = command["crop"] {
            let fields = bounds.split(separator: ",", omittingEmptySubsequences: false)
            let values = fields.compactMap { Double($0) }
            guard fields.count == 6, values.count == 6 else { throw CLIError.usage("Use xmin,ymin,zmin,xmax,ymax,zmax.") }
            low = SIMD3(values[0], values[1], values[2])
            high = SIMD3(values[3], values[4], values[5])
        }
        let cloud = try source.selected(minimum: low, maximum: high, voxel: voxel)
        var result: [String: Any] = ["points": cloud.points.count, "minimum": xyz(cloud.low),
                                     "maximum": xyz(cloud.high), "units": "source coordinates"]
        switch command.command.id {
        case "spatial survey-inspect":
            result["inferredCandidates"] = cloud.candidates().map { plane -> [String: Any] in
                ["kind": plane.kind, "axis": plane.name, "coordinate": plane.coordinate, "support": plane.support]
            }
            result["indexing"] = "Zero-based after crop and filtering"
        case "spatial survey-measure":
            guard let a = Int(args[1]), let b = Int(args[2]) else { throw CLIError.usage(command.command.usage) }
            result["distance"] = try cloud.distance(a, b)
            result["from"] = xyz(cloud.points[a].position)
            result["to"] = xyz(cloud.points[b].position)
        case "spatial survey-preview":
            try SurveyPreview(cloud, view: view, depth: command["depth"] != nil).save(to: url(1))
            result["output"] = url(1).path
        case "spatial survey-mesh":
            result["provisionalTriangles"] = try cloud.exportMesh(to: url(1), view: view)
            result["output"] = url(1).path
        default: throw CLIError.usage(command.command.usage)
        }
        return result
    }
}
