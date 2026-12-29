#if os(macOS)
import Darwin
import Foundation
import LuttyFoundation

/// A standalone export. Neither the original GLB nor any project session is edited.
public enum SplatExperiment {
    public struct Costs: Sendable, Encodable {
        public let count, meshBytes, splatBytes, websiteBytes: Int
        public let exportMilliseconds: Double
        // Source, sorted copy, float depths, indices and one GPU instance buffer.
        public var estimatedBufferBytes: Int { count * (32 + 32 + 4 + 4 + 32) }
    }

    static func validate(_ data: Data) throws {
        guard !data.isEmpty, data.count.isMultiple(of: 32), data.count <= 32_000_000 else {
            throw LuttyError.message("Choose a binary .splat with 1 to 1,000,000 records of 32 bytes each.")
        }
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for start in stride(from: 0, to: bytes.count, by: 32) {
                if start.isMultiple(of: 524288) { try Task.checkCancellation() }
                for field in 0..<6 {
                    let value = bytes.loadUnaligned(fromByteOffset: start + field * 4, as: Float.self)
                    guard value.isFinite, field < 3 || value > 0 else {
                        throw LuttyError.message("Invalid position or scale at splat \(start / 32 + 1).")
                    }
                }
                guard bytes[(start+28)..<(start+32)].contains(where: { $0 != 128 }) else {
                    throw LuttyError.message("Missing rotation at splat \(start / 32 + 1).")
                }
            }
        }
    }

    static func checkMesh(_ data: Data) throws {
        func word(_ i: Int) -> Int {
            data.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: i, as: UInt32.self)) }
        }
        let invalid = LuttyError.message("Choose a GLB 2 mesh with embedded buffers and textures.")
        guard data.count >= 28, word(0) == 0x46546C67, word(4) == 2, word(8) == data.count,
              word(16) == 0x4E4F534A else { throw invalid }
        let end = 20 + word(12)
        guard end + 8 <= data.count, word(end+4) == 0x004E4942, end + 8 + word(end) == data.count,
              let root = try JSONSerialization.jsonObject(with: data[20..<end]) as? [String: Any],
              let meshes = root["meshes"] as? [[String: Any]], !meshes.isEmpty else { throw invalid }
        for key in ["buffers", "images"] {
            guard root[key] != nil else { continue }
            guard let items = root[key] as? [[String: Any]], items.allSatisfy({ $0["uri"] == nil }) else { throw invalid }
        }
    }

    public static func export(mesh: URL, splats: URL, to output: URL) throws -> Costs {
        let start = ProcessInfo.processInfo.systemUptime
        guard mesh.isFileURL, splats.isFileURL, output.isFileURL,
              splats.pathExtension.lowercased() == "splat",
              let size = try splats.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 32_000_000 else {
            throw LuttyError.message("Choose a local .splat up to 32 MB and a local mesh and destination.")
        }
        let cloud = try Data(contentsOf: splats)
        try validate(cloud)
        let model = try Data(contentsOf: mesh)
        try checkMesh(model)
        let folder = output.deletingLastPathComponent().appendingPathComponent(".splat-\(UUID())")
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var published = false
        defer { if !published { try? files.removeItem(at: folder) } }
        let page = Data(viewer(cloud).utf8)
        let runtime = Data(ThreeRuntime.script.utf8)
        for (name, data) in [("model.glb", model), ("three.js", runtime), ("index.html", page)] {
            try Task.checkCancellation()
            try data.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
        }
        guard renamex_np(folder.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        published = true
        return Costs(count: cloud.count / 32, meshBytes: model.count, splatBytes: cloud.count,
                     websiteBytes: model.count + runtime.count + page.count,
                     exportMilliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
}
#endif
