import Foundation

public struct SurveyError: LocalizedError, Sendable {
    public let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

extension SurveyCloud {
    public static func load(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw SurveyError("Choose a local survey file.") }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        switch url.pathExtension.lowercased() {
        case "las", "laz":
            guard data.count >= 227, data.prefix(4) == Data("LASF".utf8) else {
                throw SurveyError("Expected a LAS or LAZ header.")
            }
            if data[104] & 0xc0 != 0 { return try decompress(url) }
            return try las(data)
        case "ply": return try ply(data)
        case "xyz":
            var points = [SurveyPoint]()
            for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
                let fields = line.prefix { $0 != "#" }.split { $0.isWhitespace || $0 == "," }
                if fields.isEmpty { continue }
                guard fields.count >= 3 else { throw SurveyError("Expected X Y Z and optional RGB.") }
                let values = try fields.prefix(6).map(number)
                points.append(try SurveyPoint(values[0], values[1], values[2],
                                              values.count == 6 ? Array(values.suffix(3)) : []))
            }
            return try Self(points)
        default: throw SurveyError("Choose a LAS, LAZ, PLY or XYZ file.")
        }
    }

    private static func number(_ field: Substring) throws -> Double {
        guard let value = Double(field), value.isFinite else { throw SurveyError("Invalid point value.") }
        return value
    }

    public static var decoder: URL? {
        (["/opt/homebrew/bin/pdal", "/usr/local/bin/pdal", "/opt/homebrew/bin/laszip", "/usr/local/bin/laszip"] + SurveyLASzip.paths)
            .first { FileManager.default.isReadableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    private static func decompress(_ url: URL) throws -> Self {
        #if os(macOS)
        guard let decoder else {
            throw SurveyError("LAZ requires local PDAL (brew install pdal) or LASzip in /opt/homebrew/bin or /usr/local/bin.")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let output = folder.appendingPathComponent("points.las")
        if decoder.pathExtension == "dylib" {
            try SurveyLASzip.expand(url, to: output, library: decoder)
            return try las(Data(contentsOf: output, options: .mappedIfSafe))
        }
        let process = Process()
        process.executableURL = decoder
        process.arguments = decoder.lastPathComponent == "pdal"
            ? ["translate", url.path, output.path, "--writers.las.forward=all"]
            : ["-i", url.path, "-o", output.path]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SurveyError("Could not decompress LAZ with \(decoder.lastPathComponent).") }
        return try las(Data(contentsOf: output, options: .mappedIfSafe))
        #else
        throw SurveyError("Decompress LAZ to LAS on a Mac first.")
        #endif
    }

    private static func las(_ data: Data) throws -> Self {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            func read<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T {
                T(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: T.self))
            }
            let header = Int(read(94, UInt16.self))
            let start = Int(read(96, UInt32.self))
            let format = Int(bytes[104])
            let length = Int(read(105, UInt16.self))
            let sizes = [20,28,26,34,57,63,30,36,38,59,67]
            guard bytes.count >= header, header >= 227, start >= header, start <= bytes.count,
                  sizes.indices.contains(format), length >= sizes[format] else { throw SurveyError("Invalid LAS layout.") }
            let extended = header >= 375 ? read(247, UInt64.self) : 0
            let count = extended > 0 ? extended : UInt64(read(107, UInt32.self))
            guard count <= UInt64((bytes.count - start) / length) else { throw SurveyError("Truncated LAS records.") }
            let scale = (0..<3).map { Double(bitPattern: read(131 + 8 * $0, UInt64.self)) }
            let offset = (0..<3).map { Double(bitPattern: read(155 + 8 * $0, UInt64.self)) }
            guard scale.allSatisfy({ $0.isFinite && $0 != 0 }) else { throw SurveyError("Invalid LAS scale.") }
            let rgb = [2:20, 3:28, 5:28, 7:30, 8:30, 10:30][format]
            var points = [SurveyPoint]()
            for i in 0..<Int(count) {
                let base = start + i * length
                func coordinate(_ axis: Int) -> Double {
                    Double(read(base + 4 * axis, Int32.self)) * scale[axis] + offset[axis]
                }
                var color = [Double]()
                if let rgb {
                    for channel in 0..<3 {
                        color.append(Double(read(base + rgb + 2 * channel, UInt16.self)) / 257)
                    }
                }
                points.append(try SurveyPoint(coordinate(0), coordinate(1), coordinate(2), color))
            }
            return try Self(points)
        }
    }
}

extension SurveyCloud {
    private static func ply(_ data: Data) throws -> Self {
        var cursor = 0
        func line() throws -> String {
            guard cursor < data.count else { throw SurveyError("Incomplete PLY file.") }
            let end = data[cursor...].firstIndex(of: 10) ?? data.count
            defer { cursor = end + 1 }
            return String(decoding: data[cursor..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard try line() == "ply" else { throw SurveyError("Missing PLY signature.") }
        var format = "", count: Int?, vertex = false
        var names = [String](), types = [String]()
        while true {
            let fields = try line().split(whereSeparator: \.isWhitespace).map(String.init)
            if fields == ["end_header"] { break }
            switch fields.first {
            case "format" where fields.count == 3: format = fields[1]
            case "element" where fields.count == 3:
                vertex = fields[1] == "vertex"
                if vertex { count = Int(fields[2]) }
                else if count == nil { throw SurveyError("PLY must start with vertices.") }
            case "property" where vertex:
                guard fields.count == 3 else { throw SurveyError("PLY vertex lists are unsupported.") }
                names.append(fields[2])
                types.append(fields[1])
            default: break
            }
        }
        guard let count, count > 0, let x = names.firstIndex(of: "x"), let y = names.firstIndex(of: "y"),
              let z = names.firstIndex(of: "z"), ["ascii","binary_little_endian","binary_big_endian"].contains(format)
        else { throw SurveyError("Expected PLY vertices with X, Y and Z.") }
        let rgb = ["red","green","blue"].compactMap { names.firstIndex(of: $0) }
        let little = format == "binary_little_endian"
        func scalar(_ type: String) throws -> Double {
            func read<T: FixedWidthInteger>(_ t: T.Type) throws -> T {
                let size = MemoryLayout<T>.size
                guard cursor <= data.count - size else { throw SurveyError("Truncated binary PLY.") }
                defer { cursor += size }
                let raw = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: cursor, as: t) }
                return little ? T(littleEndian: raw) : T(bigEndian: raw)
            }
            switch type {
            case "float", "float32": return Double(Float(bitPattern: try read(UInt32.self)))
            case "double", "float64": return Double(bitPattern: try read(UInt64.self))
            case "char", "int8": return Double(try read(Int8.self))
            case "uchar", "uint8": return Double(try read(UInt8.self))
            case "short", "int16": return Double(try read(Int16.self))
            case "ushort", "uint16": return Double(try read(UInt16.self))
            case "int", "int32": return Double(try read(Int32.self))
            case "uint", "uint32": return Double(try read(UInt32.self))
            default: throw SurveyError("Unsupported PLY scalar \(type).")
            }
        }
        var points = [SurveyPoint]()
        for _ in 0..<count {
            let values = try format == "ascii" ? line().split(whereSeparator: \.isWhitespace).map(number) : types.map(scalar)
            guard values.count == names.count else { throw SurveyError("Incomplete PLY vertex.") }
            let color = rgb.count == 3 ? rgb.map { i -> Double in
                switch types[i] {
                case "ushort","uint16": return values[i] / 257
                case "float","float32","double","float64": return values[i] * 255
                default: return values[i]
                }
            } : []
            points.append(try SurveyPoint(values[x], values[y], values[z], color))
        }
        return try Self(points)
    }
}
