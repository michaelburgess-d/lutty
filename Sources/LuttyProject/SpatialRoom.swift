#if os(macOS)
import Foundation
import JavaScriptCore

/// The Study is synthetic. No project inputs or source paths enter its package.
public enum SpatialRoom {
    public struct Box: Encodable, Sendable {
        public let center, size: [Double]
        public let finish: String
        public let walkable: Bool

        init(_ x: Double, _ y: Double, _ z: Double, _ w: Double, _ h: Double, _ d: Double,
             _ finish: String = "plaster", walkable: Bool = false) {
            center = [x, y, z]
            size = [w, h, d]
            self.finish = finish
            self.walkable = walkable
        }
    }

    public struct Item: Sendable {
        public let id: String
        public let position: [Double]
        public let parts, simple, collision: [Box]

        var yaw = 0.0

        public var bounds: [[Double]] {
            let low = (0..<3).map { axis in
                parts.map { $0.center[axis] - $0.size[axis] / 2 }.min() ?? 0
            }
            let high = (0..<3).map { axis in
                parts.map { $0.center[axis] + $0.size[axis] / 2 }.max() ?? 0
            }
            return [low, high]
        }
    }

    static let floor = Box(0, -0.05, 0, 6, 0.1, 8, "oak", walkable: true)
    static let sill = Box(0, 0.015, 0, 1.4, 0.03, 0.24, "oak", walkable: true)

    public static var study: [Item] {
        let walls = [
            Box(-3.05, 1.5, 0, 0.1, 3, 8), Box(3.05, 1.5, 0, 0.1, 3, 8),
            Box(0, 1.5, -4.05, 6, 3, 0.1, "sage"), Box(0, 1.5, 4.05, 6, 3, 0.1),
            Box(0, 3.05, 0, 6, 0.1, 8)
        ]
        let planks = (0..<24).map { Box(Double($0) * 0.25 - 2.875, -0.05, 0, 0.249, 0.1, 8, "oak") }
        let frame = [
            Box(-1.85, 1.5, 0, 2.3, 3, 0.16), Box(1.85, 1.5, 0, 2.3, 3, 0.16),
            Box(0, 2.6, 0, 1.4, 0.8, 0.16)
        ]
        let trim = [
            Box(-0.75, 1.1, 0, 0.1, 2.2, 0.2, "oak"), Box(0.75, 1.1, 0, 0.1, 2.2, 0.2, "oak"),
            Box(0, 2.25, 0, 1.6, 0.1, 0.2, "oak"), sill
        ]
        var desk = [Box(0, 0.72, 0, 2, 0.08, 0.9, "oak")]
        var chair = [Box(0, 0.44, 0, 0.52, 0.08, 0.52, "sage")]
        for x in [-1.0, 1.0] {
            for z in [-1.0, 1.0] {
                desk.append(Box(x * 0.9, 0.34, z * 0.36, 0.08, 0.68, 0.08, "ink"))
                chair.append(Box(x * 0.21, 0.2, z * 0.21, 0.05, 0.4, 0.05, "oak"))
            }
        }
        let back = Box(0, 0.92, 0.23, 0.52, 0.12, 0.06, "oak")
        chair.append(back)
        for i in -2...2 { chair.append(Box(Double(i) * 0.1, 0.67, 0.23, 0.04, 0.38, 0.04, "oak")) }
        return [
            Item(id: "room", position: [0,0,0], parts: walls + planks + [Box(0,-0.105,0,6,0.01,8,"ink")],
                 simple: walls + [floor], collision: walls + [floor]),
            Item(id: "door", position: [0,0,1], parts: frame + trim, simple: frame + [sill],
                 collision: frame + trim),
            Item(id: "desk", position: [0,0,-2.9], parts: desk + [
                Box(0,0.6,-0.32,1.8,0.16,0.06,"oak"), Box(-0.55,0.79,0,0.35,0.06,0.25,"sage"),
                Box(-0.52,0.84,0,0.32,0.04,0.21,"ink")
            ], simple: desk, collision: [Box(0,0.38,0,2,0.76,0.9)]),
            Item(id: "chair", position: [0.65,0,-1.45], parts: chair,
                 simple: Array(chair.prefix(5)) + [Box(0,0.73,0.23,0.52,0.5,0.06,"oak")],
                 collision: [Box(0,0.49,0,0.52,0.98,0.52)])
        ]
    }

    public static func save(preset: SpatialPreset, to output: URL) async throws {
        try await save(preset: preset, to: output, level: nil)
    }

    static func save(preset: SpatialPreset, to output: URL, level: LevelRecipe?) async throws {
        guard [.game, .exploration, .assets].contains(preset) else { throw CocoaError(.featureUnsupported) }
        let files = FileManager.default
        let stage = output.deletingLastPathComponent().appendingPathComponent(".study-\(UUID())")
        try files.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: stage) }
        func write(_ data: Data, _ name: String) throws {
            try data.write(to: stage.appendingPathComponent(name))
        }
        func json(_ value: Any, _ name: String) throws {
            try write(JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]), name)
        }
        let items = level?.nodes.map { node in
            var item = node.model
            // Fixed exploration packages leave interactive doors open for the tour.
            if preset == .exploration, node.kind == .door, node.movable {
                item.yaw += node.rightHinge ? -.pi / 2 : .pi / 2
            }
            return item
        } ?? study
        if let level { try write(JSONEncoder().encode(level), "level.json") }
        let maps = try materialMaps()
        var objects = [[String: Any]]()
        var surfaces = [[String: Any]]()
        for item in items {
            try Task.checkCancellation()
            let bounds = item.bounds
            let node = level?.nodes.first { $0.id == item.id }
            for box in item.collision where box.walkable {
                var center = zip(box.center, item.position).map { $0.0 + $0.1 }
                let c = cos(item.yaw), s = sin(item.yaw)
                center[0] = item.position[0] + c * box.center[0] + s * box.center[2]
                center[2] = item.position[2] - s * box.center[0] + c * box.center[2]
                surfaces.append(["yaw": item.yaw, "center": center, "size": box.size])
            }
            var object: [String: Any] = [
                "id": item.id, "position": item.position, "pivot": [0,0,0], "localBounds": bounds,
                "dimensions": zip(bounds[1], bounds[0]).map { $0.0 - $0.1 },
                "name": node?.name ?? item.id, "yaw": item.yaw,
                "hinge": node?.kind == .door ? (node?.rightHinge == true ? -1 : 1) : 0,
                "movable": preset == .game && (node?.movable ?? (item.id == "chair")),
                "colliders": try JSONSerialization.jsonObject(with: JSONEncoder().encode(item.collision))
            ]
            if preset == .assets {
                let names = [item.id + ".glb", item.id + "-low.glb"]
                object["lods"] = names
                for (name, parts) in zip(names, [item.parts, item.simple]) {
                    try write(glb([(item, parts)], maps: maps, local: true), name)
                }
            }
            objects.append(object)
        }
        var manifest: [String: Any] = [
            "preset": preset.rawValue, "units": "metres", "axes": "right-handed Y up, forward -Z",
            "objects": objects, "generated": true, "splats": false, "bakedLighting": false
        ]
        if let level {
            manifest["recipe"] = "level.json"
            manifest["lamp"] = [level.lampX,level.lampY,level.lampZ]
            manifest["power"] = level.power
            manifest["entryPower"] = level.entryPower
        }
        if preset == .assets {
            manifest["baseColorMaps"] = maps.keys.sorted().map { $0 + ".png" }
            for (name, data) in maps { try write(data, name + ".png") }
            try json(manifest, "placements.json")
        } else {
            let mesh = preset == .game ? "scene.glb" : "room.glb"
            manifest["mesh"] = mesh
            manifest["collision"] = "collision.glb"
            manifest["spawn"] = [level?.spawnX ?? 0, 0, level?.spawnZ ?? 3]
            manifest["player"] = ["radius": 0.24, "height": 1.8, "eye": 1.58]
            manifest["walkable"] = surfaces
            if let level {
                let spots = level.nodes.filter { !$0.hotspot.isEmpty }.map { ($0.id, $0.hotspot) }
                try json(Dictionary(uniqueKeysWithValues: spots), "hotspots.json")
                manifest["hotspots"] = "hotspots.json"
                manifest["spawn"] = try checkedSpawn(manifest)
            } else if preset == .exploration {
                manifest["hotspots"] = "hotspots.json"
                try json(["door": "Study entrance · 1.4 m wide", "desk": "Writing desk · oak and steel",
                          "chair": "Oak chair · slatted back"], "hotspots.json")
            }
            try json(manifest, "scene.json")
            try write(glb(items.map { ($0, $0.parts) }, maps: maps), mesh)
            try write(glb(items.map { ($0, $0.collision) }, maps: [:]), "collision.glb")
            try write(Data(ThreeRuntime.script.utf8), "three.js")
            try write(Data(index.utf8), "index.html")
            try write(Data(physics.utf8), "physics.js")
            try write(Data(viewer.utf8), "viewer.js")
            try write(Data("""
            Generated Study · mesh only, no scan or splats. Preview offline with lutty-cli preview . or serve this folder with
            python3 -m http.server 8000 --bind 127.0.0.1
            Open http://127.0.0.1:8000/ in a WebGL 2 browser. Three.js is included.
            WASD walks. Drag to look. In Game click hinged doors or select movable props and use arrows.
            The upright capsule (radius 24 cm, height 1.8 m) stands on the highest walkable
            top underfoot. Subtract solid colliders with capsule clearance from these surfaces.
            Positions are floor or hinge pivots. Yaw is in radians. Bounds and collider centres are local to each pivot.
            """.utf8), "README.txt")
        }
        try Task.checkCancellation()
        try files.moveItem(at: stage, to: output)
    }
    private static func checkedSpawn(_ manifest: [String: Any]) throws -> [Double] {
        guard let context = JSContext() else { throw LevelError.spawn }
        let data = try JSONSerialization.data(withJSONObject: manifest)
        context.setObject(String(decoding: data, as: UTF8.self), forKeyedSubscript: "payload" as NSString)
        context.evaluateScript(physics)
        guard let feet = context.evaluateScript("studyPhysics(JSON.parse(payload)).start()")?.toArray() as? [Double],
              feet.count == 3 else { throw LevelError.spawn }
        return feet
    }
}
#endif
