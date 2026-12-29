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
