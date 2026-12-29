#if os(macOS)
import Foundation

public struct LevelRecipe: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case shell, floor, frame, door, desk, chair, block
    }
    public enum Finish: String, Codable, Sendable, CaseIterable {
        case original, oak, sage, plaster, ink
    }
    public struct Node: Codable, Equatable, Sendable, Identifiable {
        public let id: String
        public let kind: Kind
        public var name: String
        public var x, y, z, yaw, scale: Double
        public var finish = Finish.original
        public var hotspot = ""
        public var collider = true
        public var movable, walkable: Bool
        public var rightHinge = false {
            didSet {
                guard kind == .door, rightHinge != oldValue else { return }
                let offset = (rightHinge ? 1.32 : -1.32) * scale
                x += offset * cos(yaw * .pi / 180)
                z -= offset * sin(yaw * .pi / 180)
            }
        }

        public init(_ kind: Kind, id: String = "prop-" + UUID().uuidString.lowercased(),
                    x: Double = 0, z: Double = 0, hotspot: String = "") {
            self.kind = kind
            self.id = id
            name = kind.rawValue.capitalized
            self.x = x
            self.z = z
            y = 0
            yaw = 0
            scale = 1
            self.hotspot = hotspot
            movable = kind == .chair || kind == .door
            walkable = kind == .floor
        }

        public var model: SpatialRoom.Item {
            typealias Box = SpatialRoom.Box
            let study = SpatialRoom.study
            let parts, simple, collision: [Box]
            switch kind {
            case .shell:
                parts = Array(study[0].parts.prefix(5))
                simple = parts
                collision = parts
            case .floor:
                parts = Array(study[0].parts.dropFirst(5))
                simple = [SpatialRoom.floor]
                collision = simple
            case .frame, .desk, .chair:
                let source = study[kind == .frame ? 1 : kind == .desk ? 2 : 3]
                parts = source.parts
                simple = source.simple
                collision = source.collision
            case .block:
                parts = [Box(0,0.5,0,1,1,1)]
                simple = parts
                collision = parts
            case .door:
                // Leave 4 cm at each jamb for the 3 cm half-depth to swing clear.
                let sign = rightHinge ? -1.0 : 1.0
                simple = [Box(sign * 0.66,1.11,0,1.32,2.12,0.06,"oak")]
                parts = simple + [Box(sign * 1.23,1,0,0.08,0.08,0.18,"ink")]
                collision = simple
            }
            func transform(_ box: Box) -> Box {
                let c = box.center.map { $0 * scale }, s = box.size.map { $0 * scale }
                return Box(c[0], c[1], c[2], s[0], s[1], s[2],
                           finish == .original ? box.finish : finish.rawValue,
                           walkable: kind == .frame ? box.walkable : walkable)
            }
            return SpatialRoom.Item(id: id, position: [x,y,z], parts: parts.map(transform),
                                    simple: simple.map(transform), collision: collider ? collision.map(transform) : [],
                                    yaw: yaw * .pi / 180)
        }
    }

    public var nodes: [Node] = [
        Node(.shell, id: "room"), Node(.floor, id: "floor"),
        Node(.frame, id: "frame", z: 1), Node(.door, id: "door", x: -0.66, z: 1, hotspot: "Study entrance"),
        Node(.desk, id: "desk", z: -2.9, hotspot: "Writing desk"),
        Node(.chair, id: "chair", x: 0.65, z: -1.45, hotspot: "Slatted chair")
    ]
    public var spawnX = 0.0, spawnZ = 3.0
    public var lampX = -1.0, lampY = 2.65, lampZ = -1.0, power = 14.0, entryPower = 6.0

    public init() {}

    public func validate() throws {
        let ids = nodes.map(\.id)
        guard (1...128).contains(nodes.count), Set(ids).count == ids.count,
              [spawnX,spawnZ,lampX,lampY,lampZ].allSatisfy({ abs($0) <= 100 }),
              (0...30).contains(power), (0...30).contains(entryPower) else { throw LevelError.invalid }
        for node in nodes {
            guard node.id.range(of: "^[a-z][a-z0-9-]{0,63}\\z", options: .regularExpression) != nil,
                  !node.id.hasSuffix("-low"), !node.name.isEmpty, node.name.count <= 128,
                  node.hotspot.count <= 1024, (0.1...10).contains(node.scale),
                  [node.x,node.y,node.z].allSatisfy({ abs($0) <= 100 }), abs(node.yaw) <= 360,
                  !node.walkable || (node.collider && !node.movable && [.floor,.block].contains(node.kind)),
                  !node.movable || [.chair,.desk,.door,.block].contains(node.kind)
            else { throw LevelError.invalid }
        }
    }

    public func export(_ preset: SpatialPreset, to url: URL) async throws {
        try validate()
        try await SpatialRoom.save(preset: preset, to: url, level: self)
    }
}

public enum LevelError: LocalizedError {
    case invalid, spawn
    public var errorDescription: String? {
        switch self {
        case .invalid: "Check unique lowercase IDs, names, transforms and lights. Walkable floors and blocks need static colliders."
        case .spawn: "Place the spawn on a walkable surface with enough clearance."
        }
    }
}

public struct LevelHistory: Codable, Sendable, Equatable {
    public private(set) var scene = LevelRecipe()
    private var past = [LevelRecipe]()
    private var future = [LevelRecipe]()
    public init() {}
    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public mutating func apply(_ next: LevelRecipe) {
        guard scene != next else { return }
        past.append(scene)
        if past.count > 100 { past.removeFirst() }
        scene = next
        future.removeAll()
    }
    public mutating func undo() {
        if let previous = past.popLast() { future.append(scene); scene = previous }
    }
    public mutating func redo() {
        if let next = future.popLast() { past.append(scene); scene = next }
    }
}
#endif
