#if os(macOS)
import CryptoKit
import Darwin
import Foundation
import LuttyCore
import LuttyFoundation

public enum GalleryExport {
    struct Guide: Codable {
        var fingerprints: [String]
        var stops: [Stop]
    }

    struct Stop: Codable {
        let model: Int
        let label: String
        let eye: [Double]
        let target: [Double]
        let points: [[Double]]

        func valid(count: Int) -> Bool {
            (0..<count).contains(model) && label.count <= 500 && points.count <= 2 &&
            eye != target && ([eye, target] + points).allSatisfy {
                $0.count == 3 && $0.allSatisfy { $0.isFinite && abs($0) < 1e30 }
            }
        }
    }

    static func stage(to output: URL, write: (URL) async throws -> URL) async throws {
        guard output.isFileURL, case .missing = UnifyDestination.check(output) else {
            throw LuttyError.message("Choose an unused local export name.")
        }
        let staging = output.deletingLastPathComponent().appending(path: ".gallery-\(UUID())")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        let ready = try await write(staging)
        try Task.checkCancellation()
        guard renamex_np(ready.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    public static func save(models: [URL], guide: URL? = nil, to output: URL, zip: Bool = false) async throws {
        guard (1...100).contains(models.count) else { throw LuttyError.message("Choose 1 to 100 GLB models.") }
        try await stage(to: output) { temp in
            let site = temp.appending(path: "site")
            try FileManager.default.createDirectory(at: site, withIntermediateDirectories: false)
            var fingerprints = [String]()
            for (i, model) in models.enumerated() {
                try Task.checkCancellation()
                guard model.isFileURL, model.pathExtension.lowercased() == "glb" else {
                    throw LuttyError.message("Choose local GLB files.")
                }
                let bytes = try Data(contentsOf: model)
                try validate(bytes)
                fingerprints.append(Data(SHA256.hash(data: bytes)).base64EncodedString())
                try bytes.write(to: site.appending(path: "model-\(i + 1).glb"), options: .withoutOverwriting)
            }
            var manifest = Guide(fingerprints: fingerprints, stops: [])
            if let guide {
                guard guide.isFileURL else { throw LuttyError.message("Choose a local guide.") }
                manifest = try JSONDecoder().decode(Guide.self, from: Data(contentsOf: guide))
                guard manifest.fingerprints == fingerprints,
                      manifest.stops.allSatisfy({ $0.valid(count: models.count) }) else {
                    throw LuttyError.message("Check the guide and choose the same models in the original order.")
                }
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(manifest).write(to: site.appending(path: "gallery.json"))
            for (name, text) in [("index.html", page), ("three.js", ThreeRuntime.script), ("gallery.js", script),
                                 ("README.txt", "Run lutty-cli preview . here, or preview in Lutty. Save a guide and include it when exporting the same models in order.")] {
                try Data(text.utf8).write(to: site.appending(path: name))
            }
            guard zip else { return site }
            let archive = temp.appending(path: "gallery.zip")
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            process.currentDirectoryURL = site
            process.environment = [:]
            process.arguments = ["-q", "-X", archive.path] + (try FileManager.default.contentsOfDirectory(atPath: site.path)).sorted()
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw LuttyError.message("Could not create the gallery ZIP.") }
            return archive
        }
    }

    // A GLB container can still refer to textures or buffers on another server.
    static func validate(_ bytes: Data) throws {
        let invalid = LuttyError.message("Choose a GLB 2 model with embedded geometry and textures.")
        func word(_ offset: Int) -> Int {
            bytes.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
        }
        guard bytes.count >= 28, word(0) == 0x46546C67, word(4) == 2, word(8) == bytes.count,
              word(16) == 0x4E4F534A else { throw invalid }
        let end = 20 + word(12)
        guard end + 8 <= bytes.count, word(end + 4) == 0x004E4942, end + 8 + word(end) == bytes.count,
              let root = try JSONSerialization.jsonObject(with: bytes[20..<end]) as? [String: Any],
              let buffers = root["buffers"] as? [[String: Any]], buffers.count == 1,
              let length = buffers[0]["byteLength"] as? Int, length > 0, length <= word(end),
              let meshes = root["meshes"] as? [[String: Any]], !meshes.isEmpty else { throw invalid }
        for key in ["buffers", "images"] where root[key] != nil {
            guard let items = root[key] as? [[String: Any]],
                  items.allSatisfy({ $0["uri"] == nil }) else { throw invalid }
        }
    }
}
#endif
