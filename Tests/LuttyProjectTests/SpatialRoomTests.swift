#if os(macOS)
import Foundation
import JavaScriptCore
import LuttyProject
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct SpatialRoomTests {
    @Test(arguments: [SpatialPreset.game, .exploration])
    func walkStudy(_ preset: SpatialPreset) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await SpatialRoom.save(preset: preset, to: folder)
        let context = try #require(JSContext())
        let physics = try String(contentsOf: folder.appendingPathComponent("physics.js"), encoding: .utf8)
        let scene = try String(contentsOf: folder.appendingPathComponent("scene.json"), encoding: .utf8)
        context.evaluateScript(physics)
        context.evaluateScript("""
        const scene = \(scene);
        const {feet,step} = studyPhysics(scene);
        function walk(n,x,z,moving=false) { for(let i=0;i<n;i++) step(x,z,moving); }
        walk(40,0,-0.05);
        const sill = feet[1];
        walk(49,0,-0.05);
        const through = feet[2];
        walk(13,0.05,0);
        const blocked = feet[0];
        walk(30,0.05,0,true);
        walk(13,0.05,0);
        const after = feet[0];
        feet[0] = 0;
        walk(100,0,-0.05);
        const desk = feet[2];
        walk(100,0.05,0);
        walk(120,0,0.05);
        const partition = feet[2];
        const wall = feet[0];
        """)
        #expect(context.exception == nil)
        func number(_ key: String) throws -> Double {
            let result = try #require(context.evaluateScript(key))
            return result.toDouble()
        }
        #expect(try number("sill") == 0.03)
        #expect(try number("through") < -1.4)
        #expect(try number("blocked") < 0.2)
        #expect(try number("after") < (preset == .game ? 1 : 0.2))
        if preset == .game { #expect(try number("after") > 0.65) }
        #expect(try number("desk") >= -2.22)
        #expect(try number("desk") < -2.15)
        #expect(try number("wall") > 2.7)
        #expect(try number("wall") < 2.77)
        #expect(try number("partition") > 0.6)
        #expect(try number("partition") < 0.7)
    }

    @Test(arguments: [false, true])
    func editedDoor(_ right: Bool) async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var history = LevelHistory()
        var scene = history.scene
        let door = try #require(scene.nodes.firstIndex { $0.kind == .door })
        scene.nodes[door].rightHinge = right
        scene.nodes[door].name = "Reading room"
        let chair = try #require(scene.nodes.firstIndex { $0.kind == .chair })
        scene.nodes[chair].yaw = 45
        scene.nodes[chair].scale = 1.2
        history.apply(scene)
        history.undo()
        #expect(history.scene == LevelRecipe())
        history.redo()
        try await history.scene.export(.game, to: folder)
        for file in ["scene.glb", "collision.glb"] {
            let bytes = try Data(contentsOf: folder.appendingPathComponent(file))
            try #require(bytes.count >= 20)
            let length = bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 12, as: UInt32.self)) }
            try #require(length <= bytes.count - 20)
            let doc = try JSONSerialization.jsonObject(with: bytes[20..<(20 + length)])
            let glb = try #require(doc as? [String: Any])
            let roots = try #require(glb["nodes"] as? [[String: Any]])
            let hinge = try #require(roots.first { $0["name"] as? String == "door" })
            #expect(hinge["translation"] as? [Double] == [right ? 0.66 : -0.66, 0, 1])
            let seat = try #require(roots.first { $0["name"] as? String == "chair" })
            let rotation = try #require(seat["rotation"] as? [Double])
            #expect(rotation == [0, sin(Double.pi/8), 0, cos(Double.pi/8)])
        }
        let context = try #require(JSContext())
        context.evaluateScript(try String(contentsOf: folder.appendingPathComponent("physics.js"), encoding: .utf8))
        let json = try String(contentsOf: folder.appendingPathComponent("scene.json"), encoding: .utf8)
        context.evaluateScript("""
        const scene = \(json);
        const {feet,step,toggle} = studyPhysics(scene);
        const door = scene.objects.find(o=>o.id==='door');
        const chair = scene.objects.find(o=>o.id==='chair');
        function walk() { for(let i=0;i<40;i++) step(0,-0.05); }
        walk();
        const blocked = feet[2];
        const opened = toggle(door);
        walk();
        const through = feet[2];
        const moved = chair.position[0];
        step(0.05,0,true);
        """)
        #expect(context.exception == nil)
        #expect(context.evaluateScript("blocked > 1.24 && opened && through < 0")?.toBool() == true)
        #expect(context.evaluateScript("chair.position[0] > moved")?.toBool() == true)
        #expect(context.evaluateScript("door.name")?.toString() == "Reading room")
        #expect(context.evaluateScript("door.position[0]")?.toDouble() == (right ? 0.66 : -0.66))
        #expect(context.evaluateScript("door.yaw")?.toDouble() == (right ? -Double.pi/2 : Double.pi/2))
    }

    @Test func blockedSpawnLeavesNoPackage() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var scene = LevelRecipe()
        scene.spawnZ = 1
        await #expect(throws: LevelError.self) { try await scene.export(.game, to: folder) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func standaloneGeometry() async throws {
        let folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await SpatialRoom.save(preset: .assets, to: folder)
        for id in ["room", "door", "chair", "desk"] {
            var counts = [Int]()
            for suffix in ["", "-low"] {
                let bytes = try Data(contentsOf: folder.appendingPathComponent(id + suffix + ".glb"))
                func word(_ offset: Int) -> Int {
                    bytes.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self))) }
                }
                try #require(bytes.count >= 28)
                #expect(word(0) == 0x46546C67)
                #expect(word(8) == bytes.count)
                let end = 20 + word(12)
                try #require(end + 8 <= bytes.count)
                #expect(word(end) == bytes.count - end - 8)
                let json = try JSONSerialization.jsonObject(with: bytes[20..<end])
                let glb = try #require(json as? [String: Any])
                let nodes = try #require(glb["nodes"] as? [[String: Any]])
                let root = try #require(nodes.first { $0["name"] as? String == id })
                #expect(root["translation"] as? [Double] == [0,0,0])
                counts.append(try #require(root["children"] as? [Int]).count)
                let images = try #require(glb["images"] as? [[String: Any]])
                let views = try #require(glb["bufferViews"] as? [[String: Any]])
                try #require(!images.isEmpty)
                for image in images {
                    let index = try #require(image["bufferView"] as? Int)
                    try #require(views.indices.contains(index))
                    let offset = try #require(views[index]["byteOffset"] as? Int)
                    try #require(end + 12 + offset <= bytes.count)
                    #expect(word(end + 8 + offset) == 0x474E5089)
                }
            }
            #expect(counts[0] > counts[1])
        }
    }
}
#endif
