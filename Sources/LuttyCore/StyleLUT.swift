import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum StockLook: String, CaseIterable, Identifiable, Sendable {
    case natural
    case richContrast = "rich-contrast"
    case vibrant
    case warm
    case cool
    case mono
    case dramatic
    case ethereal
    case luminous
    case quiet
    case roseGold = "rose-gold"
    case amber
    case mutedMono = "muted-mono"
    case starkMono = "stark-mono"
    case cyanotype
    case silverGelatin = "silver-gelatin"
    case painterlyEarth = "painterly-earth"
    case orangeBlue = "orange-blue"
    case tealAmber = "teal-amber"
    case violetGold = "violet-gold"
    case neonDusk = "neon-dusk"
    case bleachBypass = "bleach-bypass"

    public var id: Self { self }
    public var title: String {
        switch self {
        case .natural: "Natural"
        case .richContrast: "Rich Contrast"
        case .vibrant: "Vibrant"
        case .warm: "Warm"
        case .cool: "Cool"
        case .mono: "Mono"
        case .dramatic: "Dramatic"
        case .ethereal: "Ethereal"
        case .luminous: "Luminous"
        case .quiet: "Quiet"
        case .roseGold: "Rose Gold"
        case .amber: "Amber"
        case .mutedMono: "Muted Mono"
        case .starkMono: "Stark Mono"
        case .cyanotype: "Cyanotype"
        case .silverGelatin: "Silver Gelatin"
        case .painterlyEarth: "Painterly Earth"
        case .orangeBlue: "Orange & Blue"
        case .tealAmber: "Teal & Amber"
        case .violetGold: "Violet & Gold"
        case .neonDusk: "Neon Dusk"
        case .bleachBypass: "Bleach Bypass"
        }
    }

    public init?(name: String) {
        let slug = name.lowercased().replacingOccurrences(of: " & ", with: "-")
            .replacingOccurrences(of: " ", with: "-")
        self.init(rawValue: slug)
    }

    func apply(to image: CIImage, strength: Double) -> CIImage {
        guard self != .natural, strength > 0 else { return image }
        if let preset = creativePreset { return preset.apply(to: image, strength: strength) }
        let legacy: [Self] = [.natural, .richContrast, .vibrant, .warm, .cool, .mono]
        guard let index = legacy.firstIndex(of: self) else { return image }
        return StyleKernels.apply(StyleKernels.stock, to: image, arguments: [index, strength])
    }
}

public struct Cube: Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case stock
        case cube
        case cube1D
        case threeDL
        case hald
        case xmpPartial
        case pp3Partial
        case dtstylePartial

        public var partial: Bool {
            self == .xmpPartial || self == .pp3Partial || self == .dtstylePartial
        }
    }

    enum Operation: Sendable {
        case stock(StockLook)
        case table(StyleTable)
        case sliders(StyleSliders)
    }

    public static let supportedExtensions: Set<String> = ["cube", "3dl", "png", "xmp", "pp3", "dtstyle"]

    public let id = UUID()
    public let title: String
    public let kind: Kind
    public let applied: [String]
    public let skipped: [String]
    public var partial: Bool { kind.partial }
    public var status: String { partial ? "partial" : "ready" }
    public var canBeTechnical: Bool { kind == .cube || kind == .cube1D }

    public var stockLook: StockLook? {
        guard case .stock(let stock) = operations.first else { return nil }
        return stock
    }

    private let operations: [Operation]

    public init(stock: StockLook) {
        self.init(title: stock.title, kind: .stock, operations: [.stock(stock)])
    }

    /// A darktable LUT reference can resolve to one of the provided library URLs.
    /// Other paths recorded in a preset are treated as data and never opened.
    public init(file: URL, library: [URL] = []) throws {
        let ext = file.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw LuttyError.message("Unsupported look extension: \(ext.isEmpty ? "(none)" : ext).")
        }
        let name = file.deletingPathExtension().lastPathComponent
        let data = try Self.readLookFile(file)
        if ext == "png" {
            self.init(title: name, kind: .hald, operations: [.table(try StyleTable.hald(data))])
            return
        }
        if ext == "xmp" || ext == "dtstyle" {
            self = try ext == "xmp" ? StylePresets.xmp(data, name: name)
                : StylePresets.darktable(data, name: name, library: library)
            return
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw LuttyError.message("The .\(ext) file is not UTF-8 text.")
        }
        switch ext {
        case "cube": try self.init(text: text, name: name)
        case "3dl": self.init(title: name, kind: .threeDL, operations: try StyleTable.threeDL(text).map { .table($0) })
        default: self = try StylePresets.pp3(text, name: name)
        }
    }

    init(text: String, name: String) throws {
        let parsed = try StyleTable.cube(text, name: name)
        self.init(title: parsed.title, kind: parsed.table.isCurve ? .cube1D : .cube,
                  operations: [.table(parsed.table)])
    }

    init(title: String, kind: Kind, operations: [Operation], applied: [String] = [], skipped: [String] = []) {
        self.title = title
        self.kind = kind
        self.operations = operations
        self.applied = Array(Set(applied)).sorted()
        self.skipped = Array(Set(skipped)).sorted()
    }

    private static func readLookFile(_ file: URL) throws -> Data {
        let capacity = 32 * 1024 * 1024
        let target = file.resolvingSymlinksInPath()
        let values = try target.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw LuttyError.message("A look must be a regular file.") }
        guard (values.fileSize ?? 0) <= capacity else { throw LuttyError.message("Look exceeds 32 MB.") }
        let handle = try FileHandle(forReadingFrom: target)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: capacity + 1) ?? Data()
        guard data.count <= capacity else { throw LuttyError.message("Look exceeds 32 MB.") }
        return data
    }

    // Restoring a stock decision constructs a fresh Cube with the same immutable recipe.
    func matchesHistoryValue(_ other: Cube) -> Bool {
        if id == other.id { return true }
        if case .stock(let left) = operations.first, case .stock(let right) = other.operations.first {
            return kind == .stock && other.kind == .stock && left == right
        }
        return false
    }

    var tableOperations: [Operation] { canBeTechnical ? operations : [] }

    func apply(to image: CIImage, strength: Double = 1) -> CIImage {
        if case .stock(let stock) = operations.first { return stock.apply(to: image, strength: strength) }
        let graded = operations.reduce(image) { image, step in
            switch step {
            case .stock(let stock): stock.apply(to: image, strength: 1)
            case .table(let table): table.apply(to: image)
            case .sliders(let sliders): sliders.apply(to: image)
            }
        }
        guard strength < 1 else { return graded }
        return StyleKernels.apply(StyleKernels.blend, to: image, arguments: [graded, NSNumber(value: strength)])
    }
}

struct StyleTable: Sendable {
    let dimension: Int
    let isCurve: Bool
    private let bitmap: CIImage
    private let rowWidth: Int
    private let low: SIMD3<Float>
    private let high: SIMD3<Float>

    init(dimension: Int, isCurve: Bool, values: [Float],
         low: SIMD3<Float> = .zero, high: SIMD3<Float> = .one) {
        self.dimension = dimension
        self.isCurve = isCurve
        self.low = low
        self.high = high
        let width = isCurve ? min(dimension, 2048) : dimension * Int(ceil(sqrt(Double(dimension))))
        rowWidth = width
        let height = (values.count / 4 + width - 1) / width
        var padded = values
        padded.append(contentsOf: repeatElement(0, count: width * height * 4 - values.count))
        let data = padded.withUnsafeBufferPointer { Data(buffer: $0) }
        bitmap = CIImage(bitmapData: data, bytesPerRow: width * 4 * MemoryLayout<Float>.size,
                         size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
            .oriented(.downMirrored)
    }

    func apply(to image: CIImage) -> CIImage {
        let table = bitmap
        let kernel = isCurve ? Self.curveKernel : Self.cubeKernel
        return kernel.apply(extent: image.extent, roiCallback: { index, rect in index == 0 ? rect : table.extent },
                            arguments: [image, table, NSNumber(value: dimension), NSNumber(value: rowWidth),
                                        StyleKernels.vector(low), StyleKernels.vector(high)]) ?? image
    }

    private static let sampling = """
        vec3 entry(sampler table, float i, float width) {
            vec2 texel = vec2(mod(i, width), floor(i / width)) + vec2(0.5);
            return sample(table, samplerTransform(table, texel)).rgb;
        }
        """

    private static let curveKernel = CIKernel(source: sampling + """
        kernel vec4 curve(sampler sourceImage, sampler table, float size, float width, vec3 low, vec3 high) {
            vec4 p = unpremultiply(sample(sourceImage, samplerCoord(sourceImage)));
            vec3 x = clamp((p.rgb - low) / (high - low), 0.0, 1.0) * (size - 1.0);
            vec3 lo = floor(x);
            vec3 hi = min(lo + 1.0, size - 1.0);
            vec3 a = vec3(entry(table, lo.r, width).r, entry(table, lo.g, width).g, entry(table, lo.b, width).b);
            vec3 b = vec3(entry(table, hi.r, width).r, entry(table, hi.g, width).g, entry(table, hi.b, width).b);
            return premultiply(vec4(mix(a, b, x - lo), p.a));
        }
        """)!

    private static let cubeKernel = CIKernel(source: sampling + """
        float index3D(vec3 point, float size) {
            return point.r + size * (point.g + size * point.b);
        }
        kernel vec4 tetrahedral(sampler sourceImage, sampler table, float size, float width, vec3 low, vec3 high) {
            vec4 p = unpremultiply(sample(sourceImage, samplerCoord(sourceImage)));
            vec3 x = clamp((p.rgb - low) / (high - low), 0.0, 1.0) * (size - 1.0);
            vec3 lo = min(floor(x), size - 2.0);
            vec3 d = x - lo;
            vec3 first;
            vec3 second;
            vec3 weights;
            if (d.r >= d.g && d.g >= d.b) {
                first = vec3(1.0, 0.0, 0.0); second = vec3(1.0, 1.0, 0.0); weights = d.rgb;
            } else if (d.r >= d.b && d.b >= d.g) {
                first = vec3(1.0, 0.0, 0.0); second = vec3(1.0, 0.0, 1.0); weights = d.rbg;
            } else if (d.g >= d.r && d.r >= d.b) {
                first = vec3(0.0, 1.0, 0.0); second = vec3(1.0, 1.0, 0.0); weights = d.grb;
            } else if (d.g >= d.b && d.b >= d.r) {
                first = vec3(0.0, 1.0, 0.0); second = vec3(0.0, 1.0, 1.0); weights = d.gbr;
            } else if (d.b >= d.r && d.r >= d.g) {
                first = vec3(0.0, 0.0, 1.0); second = vec3(1.0, 0.0, 1.0); weights = d.brg;
            } else {
                first = vec3(0.0, 0.0, 1.0); second = vec3(0.0, 1.0, 1.0); weights = d.bgr;
            }
            vec3 a = entry(table, index3D(lo, size), width);
            vec3 b = entry(table, index3D(lo + first, size), width);
            vec3 c = entry(table, index3D(lo + second, size), width);
            vec3 d111 = entry(table, index3D(lo + 1.0, size), width);
            vec3 rgb = a + weights.x * (b - a) + weights.y * (c - b) + weights.z * (d111 - c);
            return premultiply(vec4(rgb, p.a));
        }
        """)!
}

extension StyleTable {
    private static let maximumCubeDimension = 128
    private static let maximumCurveDimension = 65_536

    static func cube(_ text: String, name: String) throws -> (title: String, table: StyleTable) {
        var title = name
        var size = 0
        var curve = false
        var low = SIMD3<Float>.zero
        var high = SIMD3<Float>.one
        var values: [Float] = []
        var rowCount = 0
        for (index, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("TITLE "), let first = line.firstIndex(of: "\""), let last = line.lastIndex(of: "\""),
               first != last {
                let parsedTitle = String(line[line.index(after: first)..<last])
                if !parsedTitle.isEmpty { title = parsedTitle }
                continue
            }
            let parts = line.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace)
            guard let key = parts.first else { continue }
            let invalid = LuttyError.message("Invalid .cube entry on line \(index + 1).")
            switch key {
            case "TITLE":
                let parsedTitle = parts.dropFirst().joined(separator: " ")
                if !parsedTitle.isEmpty { title = parsedTitle }
            case "LUT_1D_SIZE", "LUT_3D_SIZE":
                guard size == 0 else { throw LuttyError.message("Use one 1D or 3D table per .cube file.") }
                curve = key == "LUT_1D_SIZE"
                let limit = curve ? maximumCurveDimension : maximumCubeDimension
                guard parts.count == 2, let dimension = Int(parts[1]), (2...limit).contains(dimension) else {
                    throw LuttyError.message("Use a .cube dimension from 2 through \(limit).")
                }
                size = dimension
                rowCount = curve ? size : size * size * size
            case "DOMAIN_MIN", "DOMAIN_MAX":
                let triplet = parts.dropFirst().compactMap { Float($0) }
                guard parts.count == 4, triplet.count == 3, triplet.allSatisfy(\.isFinite) else { throw invalid }
                let bound = SIMD3(triplet[0], triplet[1], triplet[2])
                if key == "DOMAIN_MIN" { low = bound } else { high = bound }
            case "LUT_1D_INPUT_RANGE", "LUT_3D_INPUT_RANGE":
                let limits = parts.dropFirst().compactMap { Float($0) }
                guard parts.count == 3, limits.count == 2, limits.allSatisfy(\.isFinite) else { throw invalid }
                low = SIMD3(repeating: limits[0])
                high = SIMD3(repeating: limits[1])
            default:
                let triplet = parts.compactMap { Float($0) }
                guard parts.count == 3, triplet.count == 3, triplet.allSatisfy(\.isFinite),
                      values.count < rowCount * 4 else { throw invalid }
                values.append(contentsOf: triplet)
                values.append(1)
            }
        }
        let span = high - low
        guard rowCount > 0, values.count == rowCount * 4,
              span.x > 0, span.y > 0, span.z > 0, span.x.isFinite, span.y.isFinite, span.z.isFinite else {
            throw LuttyError.message("The .cube has an invalid domain or missing RGB entries.")
        }
        return (title, StyleTable(dimension: size, isCurve: curve, values: values, low: low, high: high))
    }

    static func threeDL(_ text: String) throws -> [StyleTable] {
        var expectedSize: Int?
        var maximum = 4095
        var mesh: [Int] = []
        var rows: [SIMD3<Float>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace)
            guard let key = parts.first else { continue }
            switch key.lowercased() {
            case "3dmesh", "lut8", "gamma": continue
            case "mesh":
                guard mesh.isEmpty, expectedSize == nil, parts.count == 3,
                      let exponent = Int(parts[1]), (0...6).contains(exponent),
                      let depth = Int(parts[2]), (8...16).contains(depth) else {
                    throw LuttyError.message("Invalid .3dl Mesh header.")
                }
                expectedSize = (1 << exponent) + 1
                maximum = (1 << depth) - 1
            default:
                let codes = parts.compactMap { Int($0) }
                guard codes.count == parts.count else { throw LuttyError.message("Invalid .3dl mesh or RGB entries.") }
                if mesh.isEmpty {
                    guard (2...maximumCubeDimension).contains(codes.count), codes.first == 0,
                          zip(codes, codes.dropFirst()).allSatisfy({ $0 < $1 }), (codes.last ?? 0) <= 65_535,
                          expectedSize == nil || expectedSize == codes.count else {
                        throw LuttyError.message("Invalid .3dl input mesh.")
                    }
                    mesh = codes
                } else {
                    guard codes.count == 3, codes.allSatisfy({ (0...maximum).contains($0) }),
                          rows.count < mesh.count * mesh.count * mesh.count else {
                        throw LuttyError.message("Invalid .3dl RGB entries.")
                    }
                    rows.append(SIMD3(Float(codes[0]), Float(codes[1]), Float(codes[2])) / Float(maximum))
                }
            }
        }
        let size = mesh.count
        guard size >= 2, rows.count == size * size * size else {
            throw LuttyError.message("The .3dl is missing its input mesh or RGB entries.")
        }
        var result: [StyleTable] = []
        let last = Float(mesh[size - 1])
        if mesh.enumerated().contains(where: { abs(Float($0.element) - last * Float($0.offset) / Float(size - 1)) > 1 }) {
            // Resample nonuniform input knots into a per-channel shaper.
            let shaperSize = Int(last) + 1
            var values: [Float] = []
            var segment = 0
            for code in 0..<shaperSize {
                while segment < size - 2, code > mesh[segment + 1] { segment += 1 }
                let amount = Float(code - mesh[segment]) / Float(mesh[segment + 1] - mesh[segment])
                let index = (Float(segment) + amount) / Float(size - 1)
                values.append(contentsOf: [index, index, index, 1])
            }
            result.append(StyleTable(dimension: shaperSize, isCurve: true, values: values))
        }
        var values: [Float] = []
        values.reserveCapacity(rows.count * 4)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    let rgb = rows[(red * size + green) * size + blue]
                    values.append(contentsOf: [rgb.x, rgb.y, rgb.z, 1])
                }
            }
        }
        result.append(StyleTable(dimension: size, isCurve: false, values: values))
        return result
    }

    static func hald(_ data: Data) throws -> StyleTable {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width == height,
              let level = (2...11).first(where: { $0 * $0 * $0 == width }),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LuttyError.message("Use a square Hald PNG with side length N³ for a level from 2 through 11.")
        }
        let raw = CIImage(cgImage: image, options: [.colorSpace: NSNull()])
        let context = CIContext(options: [.workingColorSpace: NSNull(), .workingFormat: CIFormat.RGBAf.rawValue])
        let stride = width * 4 * MemoryLayout<Float>.size
        var values = [Float](repeating: 0, count: width * width * 4)
        values.withUnsafeMutableBytes { buffer in
            context.render(raw, toBitmap: buffer.baseAddress!, rowBytes: stride, bounds: raw.extent,
                           format: .RGBAf, colorSpace: nil)
        }
        guard Swift.stride(from: 3, to: values.count, by: 4).allSatisfy({ values[$0] == 1 }) else {
            throw LuttyError.message("A Hald PNG must contain opaque RGB samples.")
        }
        return StyleTable(dimension: level * level, isCurve: false, values: values)
    }

    static func toneCurve(_ points: [SIMD2<Float>]) -> StyleTable? {
        guard (2...1024).contains(points.count),
              points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && (0...1).contains($0.x) && (0...1).contains($0.y) }),
              zip(points, points.dropFirst()).allSatisfy({ $0.x < $1.x }) else { return nil }
        let count = 4096
        var values: [Float] = []
        values.reserveCapacity(count * 4)
        var segment = 0
        for index in 0..<count {
            let x = Float(index) / Float(count - 1)
            while segment < points.count - 2, x > points[segment + 1].x { segment += 1 }
            let a = points[segment]
            let b = points[segment + 1]
            let progress = min(1, max(0, (x - a.x) / (b.x - a.x)))
            let y = a.y + progress * (b.y - a.y)
            values.append(contentsOf: [y, y, y, 1])
        }
        return StyleTable(dimension: count, isCurve: true, values: values)
    }
}
