#if os(macOS)
import Foundation
import LuttyFoundation
import LuttyCore
import ModelIO
import simd

struct MeshImport {
    let source: URL
    var metres = false
    var warnings = Set<String>()
    var sizes = [URL: Int]()

    mutating func read(_ url: URL) throws -> Data {
        guard url.isFileURL, url.host?.isEmpty != false,
              try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw LuttyError.message("Choose a regular local model or resource.")
        }
        let data = try Data(contentsOf: url)
        sizes[url] = data.count
        return data
    }

    // No network, parent traversal, absolute paths, links or ambiguous URI syntax.
    static func validate(_ path: String, extensions: [String]) throws {
        guard !path.isEmpty, !path.contains(where: { ":\\?#%@[]".contains($0) || $0.isNewline || $0 == "\0" }),
              path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({ !$0.isEmpty && $0 != ".." && $0 != "." }),
              extensions.contains((path as NSString).pathExtension.lowercased()) else {
            throw LuttyError.message("Unsafe or unsupported model reference. Keep resources inside the model folder.")
        }
    }

    mutating func resource(_ name: String, extensions: [String], optional: Bool = false) throws -> Data {
        let name = name.hasPrefix("./") ? String(name.dropFirst(2)) : name
        try Self.validate(name, extensions: extensions)
        let root = source.deletingLastPathComponent().resolvingSymlinksInPath()
        var file = root
        for component in name.split(separator: "/") {
            file.appendPathComponent(String(component))
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) == nil,
                  file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
                throw LuttyError.message("Model resources cannot use symbolic links.")
            }
        }
        if optional && !FileManager.default.fileExists(atPath: file.path) {
            warnings.insert("Missing texture or material library. Check the source folder.")
            return Data()
        }
        return try read(file)
    }

    mutating func load() throws -> [SpatialMesh] {
        let data = try read(source)
        let ext = source.pathExtension.lowercased()
        if ext == "glb" || ext == "gltf" {
            let scene = try MeshGLTF(data, input: &self)
            return try scene.parts()
        }
        // Only pass a private snapshot with audited references to Model I/O.
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        var file = folder.appendingPathComponent("mesh." + ext)
        switch ext {
        case "obj":
            try stageOBJ(data, file: file)
        case "ply":
            guard let end = data.range(of: Data("end_header".utf8)),
                  let header = String(data: data[..<end.lowerBound], encoding: .ascii),
                  header.contains("element face "), !header.lowercased().contains("texturefile") else {
                throw LuttyError.message("Choose a PLY with faces and no external textures. Use Survey for points.")
            }
            try data.write(to: file)
        case "usdz":
            file = try stageUSD(data, folder: folder)
        default: throw LuttyError.message("Choose GLB, glTF, OBJ, USDZ or PLY.")
        }
        let asset = MDLAsset(url: file)
        if ext != "ply" { asset.loadTextures() }
        let meshes = asset.childObjects(of: MDLMesh.self).compactMap { $0 as? MDLMesh }
        guard !meshes.isEmpty else { throw LuttyError.message("No triangle mesh found.") }
        warnings.insert("Static triangles and opaque base colour only. Vertex colours, animation and other maps are omitted.")
        let rotation = simd_quatf(from: simd_length(asset.upAxis) > 0 ? asset.upAxis : SIMD3(0,1,0), to: SIMD3(0,1,0))
        return try meshes.map { try SpatialMesh($0, rotation: rotation, importing: true) }
    }

    mutating func stageOBJ(_ data: Data, file: URL) throws {
        var obj = "", library = "", textures = 0
        func lines(_ bytes: Data) -> [[Substring]] {
            String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).map {
                $0.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace)
            }
        }
        for fields in lines(data) {
            guard let op = fields.first else { continue }
            switch op {
            case "v", "vt", "vn", "f", "s", "usemtl", "g", "o":
                obj += fields.joined(separator: " ") + "\n"
            case "mtllib":
                let mtl = fields.dropFirst().joined(separator: " ")
                let bytes = try resource(mtl, extensions: ["mtl"], optional: true)
                for row in lines(bytes) {
                    guard let key = row.first else { continue }
                    if key == "newmtl" || key == "Kd" {
                        library += row.joined(separator: " ") + "\n"
                    } else if key == "map_Kd" {
                        let name = row.dropFirst().joined(separator: " ")
                        let path = ((mtl as NSString).deletingLastPathComponent as NSString).appendingPathComponent(name)
                        let image = try resource(path, extensions: ["png","jpg","jpeg"], optional: true)
                        if image.isEmpty { continue }
                        textures += 1
                        let local = "paint\(textures)." + (name as NSString).pathExtension
                        try image.write(to: file.deletingLastPathComponent().appendingPathComponent(local))
                        library += "map_Kd \(local)\n"
                    } else if key.lowercased().hasPrefix("map_") || ["bump","disp","refl","decal"].contains(key) {
                        try Self.validate(row.dropFirst().joined(separator: " "), extensions: ["png","jpg","jpeg"])
                    }
                }
            default: throw LuttyError.message("Unsupported OBJ directive. Use polygon faces and plain material references.")
            }
        }
        if !library.isEmpty {
            try Data(library.utf8).write(to: file.deletingPathExtension().appendingPathExtension("mtl"))
            obj = "mtllib mesh.mtl\n" + obj
        }
        try Data(obj.utf8).write(to: file)
    }

    // Read stored ZIP entries directly. Never extract links or let a ZIP directory override validated names.
    mutating func stageUSD(_ bytes: Data, folder: URL) throws -> URL {
        let invalid = LuttyError.message("Use a USDZ with one USD layer and embedded PNG or JPEG textures.")
        var offset = 0
        var layer: URL?
        var names = Set<String>()
        func number(_ i: Int, _ length: Int) -> Int {
            (0..<length).reversed().reduce(0) { $0 * 256 + Int(bytes[i + $1]) }
        }
        while offset <= bytes.count - 30, number(offset,4) == 0x04034b50 {
            guard number(offset+8,2) == 0, number(offset+6,2) & 9 == 0 else { throw invalid }
            let end = offset + 30 + number(offset+26,2)
            let start = end + number(offset+28,2)
            let next = start + number(offset+18,4)
            guard next <= bytes.count, let path = String(data: bytes[offset+30..<end], encoding: .utf8) else { throw invalid }
            try Self.validate(path, extensions: ["usd","usda","usdc","png","jpeg","jpg"])
            let file = folder.appendingPathComponent(path)
            if file.pathExtension.lowercased().hasPrefix("usd") {
                guard offset == 0, !path.contains("/") else { throw invalid }
                layer = file
            }
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes[start..<next].write(to: file, options: .withoutOverwriting)
            names.insert(path)
            offset = next
        }
        guard var file = layer else { throw invalid }
        // usdcat reads a single layer without composing sublayers or resolving references.
        if try Data(contentsOf: file).starts(with: "PXR-USDC".utf8) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/usdcat")
            let output = folder.appendingPathComponent(UUID().uuidString + ".usda")
            process.arguments = [file.path, "-o", output.path]
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { throw invalid }
            file = output
        }
        let text = try String(contentsOf: file, encoding: .utf8)
        // Accept references only as complete asset assignments. An @ in a comment
        // or string must never shift the delimiter pairs used for path validation.
        for line in text.split(whereSeparator: \.isNewline) where line.contains("@") {
            guard line.range(of: #"^\s*(?:uniform\s+)?asset\s+[\w:]+\s*=\s*@[^@]+@\s*$"#,
                             options: .regularExpression) != nil else { throw invalid }
        }
        let tokens = text.components(separatedBy: "@")
        guard text.hasPrefix("#usda"), tokens.count % 2 == 1, !text.contains("@@@"),
              !text.contains("$"), !text.contains("\\") else { throw invalid }
        for index in stride(from: 1, to: tokens.count, by: 2) {
            var path = tokens[index]
            if path.hasPrefix("./") { path.removeFirst(2) }
            try Self.validate(path, extensions: ["png","jpg","jpeg"])
            guard names.contains(path) else { throw LuttyError.message("A texture is missing from the USDZ.") }
        }
        metres = text.range(of: #"(?m)^\s*metersPerUnit\s*=\s*1(?:\.0+)?\s*$"#, options: .regularExpression) != nil
        return file
    }
}
#endif
