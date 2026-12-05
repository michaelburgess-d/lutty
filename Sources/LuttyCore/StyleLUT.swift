import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers
import simd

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
        case clf
        case xmpPartial
        case pp3Partial
        case dtstylePartial

        public var partial: Bool {
            self == .xmpPartial || self == .pp3Partial || self == .dtstylePartial
        }
    }

    /// A signal encoding a LUT declares in its title, comments or CLF descriptors, or that its
    /// neutral ramp shows. `unknown` means neither says; Lutty does not guess beyond that.
    public enum Encoding: String, Codable, Sendable, CaseIterable {
        case unknown
        case displayRec709 = "display-rec709"
        case sLog3 = "s-log3"
        case log
        case linear

        public var title: String {
            switch self {
            case .unknown: "Unknown"
            case .displayRec709: "Display Rec.709"
            case .sLog3: "S-Log3"
            case .log: "Camera log"
            case .linear: "Scene linear"
            }
        }
    }

    /// What a table does with input beyond its domain's upper edge. Input below the lower
    /// edge is clamped per channel in both cases, as Resolve, OCIO and darktable do.
    public enum OutsideDomain: String, Codable, Sendable {
        /// Clamp per channel to the domain (CLF/CTF, whose Range operators define clamping).
        case clamp
        /// Pull the colour back along its ray to the domain edge, so channel ratios and hue are
        /// kept, then continue the edge slope (never decreasing, at most 15 domain spans).
        case extrapolate
    }

    public struct Metadata: Sendable, Equatable, Codable {
        public let comments: [String]
        /// Input domain of the first stage (the shaper when there is one).
        public let domainMin: SIMD3<Float>
        public let domainMax: SIMD3<Float>
        public let inVideoRange: Bool
        public let outVideoRange: Bool
        public let shaperSize: Int?
        public let cubeSize: Int?
        /// Input domain of the 3D stage when a shaper precedes it.
        public internal(set) var cubeDomainMin: SIMD3<Float>?
        public internal(set) var cubeDomainMax: SIMD3<Float>?
        /// Output code depth of a `.3dl` table, declared by `Mesh` or inferred from its largest code.
        public internal(set) var outputBitDepth: Int?
        public internal(set) var inputEncoding: Encoding
        public internal(set) var outputEncoding: Encoding
        public internal(set) var outsideDomain: OutsideDomain
        public internal(set) var analysis: LUTAnalysis?

        public init(comments: [String] = [], domainMin: SIMD3<Float> = .zero, domainMax: SIMD3<Float> = .one,
                    inVideoRange: Bool = false, outVideoRange: Bool = false,
                    shaperSize: Int? = nil, cubeSize: Int? = nil,
                    cubeDomainMin: SIMD3<Float>? = nil, cubeDomainMax: SIMD3<Float>? = nil,
                    outputBitDepth: Int? = nil, inputEncoding: Encoding = .unknown,
                    outputEncoding: Encoding = .unknown, outsideDomain: OutsideDomain = .clamp,
                    analysis: LUTAnalysis? = nil) {
            self.comments = comments
            self.domainMin = domainMin
            self.domainMax = domainMax
            self.inVideoRange = inVideoRange
            self.outVideoRange = outVideoRange
            self.shaperSize = shaperSize
            self.cubeSize = cubeSize
            self.cubeDomainMin = cubeDomainMin
            self.cubeDomainMax = cubeDomainMax
            self.outputBitDepth = outputBitDepth
            self.inputEncoding = inputEncoding
            self.outputEncoding = outputEncoding
            self.outsideDomain = outsideDomain
            self.analysis = analysis
        }
    }

    enum Operation: Sendable {
        case stock(StockLook)
        case table(StyleTable)
        case sliders(StyleSliders)
        case darktableExposure(black: Float, scale: Float)
        /// Runs the steps and mixes the result with their input in display values.
        case blend([Operation], strength: Float)
    }

    public static let supportedExtensions: Set<String> = ["cube", "3dl", "png", "clf", "ctf", "xmp", "pp3", "dtstyle"]
    static let tableExtensions: Set<String> = ["cube", "3dl", "png", "clf", "ctf"]

    /// Stable across an in-place reload of the same file (`reloaded(from:library:)`), so grades, undo history and
    /// saved tokens keep referring to the look.
    public internal(set) var id = UUID()
    public let title: String
    public let kind: Kind
    public let applied: [String]
    public let skipped: [String]
    /// Settings that are applied, but with a documented approximation of the original application.
    public let approximated: [String]
    public let metadata: Metadata?
    /// For a darktable or RawTherapee preset, each LUT it references, keyed by the reference as the preset writes
    /// it, with the `sha256:` fingerprint of the bytes baked into this look, or `Cube.unavailableLUT` when the library
    /// held no usable match and the preset skipped that step. Empty for every other look.
    public internal(set) var lutDependencies: [String: String] = [:]
    /// Content-based fingerprint of the bytes or stock recipe this look was loaded from, updated on reload.
    package internal(set) var contentFingerprint: String?
    /// The `lutDependencies` value of a referenced LUT the library could not supply.
    public static let unavailableLUT = "unavailable"
    public var partial: Bool { kind.partial }
    public var status: String { partial ? "partial" : "ready" }
    /// Table LUTs that can replace the built-in log rendering under Input Style.
    public var canBeTechnical: Bool { isTableLUT }
    var isTableLUT: Bool { kind == .cube || kind == .cube1D || kind == .threeDL || kind == .hald || kind == .clf }

    public var stockLook: StockLook? {
        guard case .stock(let stock) = operations.first else { return nil }
        return stock
    }

    private let operations: [Operation]

    public init(stock: StockLook) {
        self.init(title: stock.title, kind: .stock, operations: [.stock(stock)])
        self.contentFingerprint = "stock:\(stock.rawValue)"
    }

    /// Loads and parses a look or preset file off the caller's actor.
    public static func load(file: URL, library: [URL] = []) async throws -> Cube {
        try await Task.detached(priority: .userInitiated) {
            try Cube(file: file, library: library)
        }.value
    }

    /// A darktable or RawTherapee LUT reference can resolve to one of the provided library URLs.
    /// Other paths recorded in a preset are treated as data and never opened.
    public init(file: URL, library: [URL] = []) throws {
        try self.init(file: file, library: library, cache: .shared)
    }

    init(file: URL, library: [URL] = [], cache: LUTParseCache?) throws {
        let ext = file.pathExtension.lowercased()
        guard Self.supportedExtensions.contains(ext) else {
            throw LuttyError.message("Unsupported look extension: \(ext.isEmpty ? "(none)" : ext).")
        }
        let name = file.deletingPathExtension().lastPathComponent
        let data = try Self.readLookFile(file)
        let fingerprint = PortableEditRecipe.fingerprint(of: data)
        if Self.tableExtensions.contains(ext) {
            let content = try cache?.content(data, ext: ext) ?? Self.parseContent(data, ext: ext)
            self.init(parsed: content.resolved(name: name))
            self.contentFingerprint = fingerprint
            return
        }
        switch ext {
        case "xmp":
            self = try StylePresets.xmp(data, name: name)
        case "dtstyle":
            self = try StylePresets.darktable(data, name: name, library: library)
        default:
            let text = try StyleTable.decodeLenientText(data, format: ext)
            self = try StylePresets.pp3(text, name: name, library: library)
        }
        self.contentFingerprint = fingerprint
    }

    /// A table LUT a preset references, with the fingerprint of the exact bytes it was parsed from.
    static func referencedTable(_ file: URL) throws -> (cube: Cube, fingerprint: String) {
        let ext = file.pathExtension.lowercased()
        guard tableExtensions.contains(ext) else { throw LuttyError.message("Unsupported LUT extension: \(ext).") }
        let data = try readLookFile(file)
        let content = try LUTParseCache.shared?.content(data, ext: ext) ?? parseContent(data, ext: ext)
        var cube = Cube(parsed: content.resolved(name: file.deletingPathExtension().lastPathComponent))
        let fingerprint = PortableEditRecipe.fingerprint(of: data)
        cube.contentFingerprint = fingerprint
        return (cube, fingerprint)
    }

    init(text: String, name: String) throws {
        let data = Data(text.utf8)
        self.init(parsed: try Self.parseLUT(data, ext: "cube", name: name))
        self.contentFingerprint = PortableEditRecipe.fingerprint(of: data)
    }

    init(parsed: ParsedLUT) {
        self.init(title: parsed.title, kind: parsed.kind, operations: parsed.tables.map { .table($0) },
                  metadata: parsed.metadata)
    }

    init(title: String, kind: Kind, operations: [Operation], applied: [String] = [], skipped: [String] = [],
         approximated: [String] = [], metadata: Metadata? = nil) {
        self.title = title
        self.kind = kind
        self.operations = operations
        self.applied = Array(Set(applied)).sorted()
        self.skipped = Array(Set(skipped)).sorted()
        self.approximated = Array(Set(approximated)).sorted()
        self.metadata = metadata
    }

    static func parseLUT(_ data: Data, ext: String, name: String) throws -> ParsedLUT {
        try parseContent(data, ext: ext).resolved(name: name)
    }

    /// Parses a table LUT and analyses its neutral ramp. The result depends only on the bytes, which
    /// is what lets the parse cache key it by their digest; the file name is applied afterwards.
    static func parseContent(_ data: Data, ext: String) throws -> LUTContent {
        let title: String?
        let kind: Kind
        var tables: [StyleTable]
        var metadata: Metadata
        switch ext {
        case "png":
            let table = try StyleTable.hald(data)
            title = nil
            kind = .hald
            tables = [table]
            metadata = Metadata(cubeSize: table.dimension)
        case "cube":
            let parsed = try StyleTable.cube(data: data, name: "")
            title = parsed.title.isEmpty ? nil : parsed.title
            kind = parsed.metadata.cubeSize != nil ? .cube : .cube1D
            tables = parsed.tables
            metadata = parsed.metadata
        case "3dl":
            let text = try StyleTable.decodeLenientText(data, format: ext)
            let parsed = try StyleTable.threeDLTables(text)
            title = nil
            kind = .threeDL
            tables = parsed.tables
            metadata = Metadata(shaperSize: parsed.tables.count > 1 ? parsed.tables.first?.dimension : nil,
                                cubeSize: parsed.tables.last?.dimension, outputBitDepth: parsed.bitDepth)
        case "clf", "ctf":
            let clf = try StyleCLF.cube(data, name: "")
            title = clf.title.isEmpty ? nil : clf.title
            kind = .clf
            tables = clf.operations.compactMap { operation -> StyleTable? in
                if case .table(let table) = operation { return table }
                return nil
            }
            metadata = clf.metadata ?? Metadata()
        default:
            throw LuttyError.message("Unsupported LUT extension: \(ext).")
        }
        // CLF/CTF tables keep their Range clamping; other formats extend their upper edge.
        let outside: OutsideDomain = kind == .clf ? .clamp : .extrapolate
        tables = tables.map { table -> StyleTable in
            var copy = table
            copy.extrapolates = outside == .extrapolate
            return copy
        }
        metadata.outsideDomain = outside
        let finalTables = tables
        metadata.analysis = LUTAnalysis(ramp: { rgb in StyleTable.evaluate(finalTables, rgb) })
        return LUTContent(fileTitle: title, kind: kind, tables: finalTables, metadata: metadata)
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

    /// Deterministic, content-based identity suitable for persistent caches and stale detection.
    /// Stable across relaunches and fresh `Cube` instances for the same stock look or file bytes,
    /// and changes whenever a file's bytes or preset LUT dependencies change.
    package var canonicalIdentity: String {
        if let stock = stockLook {
            return "stock:\(stock.rawValue)"
        }
        var parts: [String] = [kind.rawValue]
        if let contentFingerprint {
            parts.append(contentFingerprint)
        } else {
            parts.append("title:\(title)")
            parts.append("ops:\(operations.count)")
            parts.append("id:\(id.uuidString)")
        }
        if !lutDependencies.isEmpty {
            for key in lutDependencies.keys.sorted() {
                parts.append("dep:\(key)=\(lutDependencies[key] ?? "")")
            }
        }
        return parts.joined(separator: "|")
    }

    var tableOperations: [Operation] { canBeTechnical ? operations : [] }
    var lutOperations: [Operation] { isTableLUT ? operations : [] }

    /// The neutral-ramp analysis of a table LUT.
    public var analysis: LUTAnalysis? { metadata?.analysis }

    /// "input" when the neutral ramp looks like a log-to-display transform, otherwise "creative".
    public var suggestedRole: String { analysis?.suggestsInputTransform == true ? "input" : "creative" }

    /// A one-line import notice: the Input Style suggestion and any ramp warnings.
    public var importNotice: String? {
        guard let analysis else { return nil }
        if analysis.suggestsInputTransform {
            let profile = analysis.consistentWithSLog3 ? " (consistent with S-Log3)" : ""
            return "\(title) looks like a log-to-display transform\(profile). To use it as an input transform, "
                + "set Input to the camera log profile and choose it under Input Style."
        }
        return analysis.warnings.first.map { "\(title): \($0)" }
    }

    /// Evaluates a table LUT on the CPU, mirroring the GPU kernels. Nil for presets and stock looks.
    func evaluate(_ rgb: SIMD3<Float>) -> SIMD3<Float>? {
        guard isTableLUT else { return nil }
        var tables: [StyleTable] = []
        for operation in operations {
            guard case .table(let table) = operation else { return nil }
            tables.append(table)
        }
        return StyleTable.evaluate(tables, rgb)
    }

    /// The linear gain of a leading darktable exposure with no black offset. darktable runs exposure on
    /// scene light, so when Lutty develops a log source the engine applies this gain ahead of its rendering.
    public var sceneExposureGain: Float? {
        guard kind == .dtstylePartial, case .darktableExposure(let black, let scale) = operations.first,
              black == 0, scale.isFinite, scale > 0, scale != 1 else { return nil }
        return scale
    }

    func apply(to image: CIImage, strength: Double = 1, sceneExposureApplied: Bool = false) -> CIImage {
        if case .stock(let stock) = operations.first { return stock.apply(to: image, strength: strength) }
        let steps = sceneExposureApplied && sceneExposureGain != nil ? Array(operations.dropFirst()) : operations
        let graded = Self.run(steps, on: image)
        guard strength < 1 else { return graded }
        return StyleKernels.apply(StyleKernels.blend, to: image, arguments: [graded, NSNumber(value: strength)])
    }

    private static func run(_ steps: [Operation], on image: CIImage) -> CIImage {
        steps.reduce(image) { image, step in
            switch step {
            case .stock(let stock): stock.apply(to: image, strength: 1)
            case .table(let table): table.apply(to: image)
            case .sliders(let sliders): sliders.apply(to: image)
            case .darktableExposure(let black, let scale):
                StylePresets.applyDarktableExposure(to: image, black: black, scale: scale)
            case .blend(let inner, let strength):
                strength >= 1 ? run(inner, on: image)
                    : StyleKernels.apply(StyleKernels.blend, to: image,
                                         arguments: [run(inner, on: image), NSNumber(value: strength)])
            }
        }
    }
}

extension Cube.Encoding {
    /// Encodings named in a title, comments or CLF descriptors. Names are hints, not proof:
    /// they set the declared encoding only, never the ramp classification.
    static func declared(in texts: [String]) -> (input: Self?, output: Self?) {
        let text = texts.joined(separator: " ").lowercased()
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: ".", with: "")
        func has(_ needles: [String]) -> Bool { needles.contains { text.contains($0) } }
        var input: Self?
        if has(["s-log3", "slog3", "s log3", "slog-3", "s-log 3"]) {
            input = .sLog3
        } else if has(["logc", "log-c", "log c", "v-log", "vlog", "c-log", "clog", "f-log", "flog", "n-log", "nlog",
                       "log3g10", "apple log", "bmdfilm", "bmd film"]) {
            input = .log
        } else if has(["acescg", "scene linear", "scene-linear", "lin to ", "linear to "]) {
            input = .linear
        }
        let output: Self? = has(["709", "srgb", "to display", "gamma 24", "gamma24"]) ? .displayRec709 : nil
        return (input, output)
    }

    static func descriptor(_ text: String?) -> Self? {
        guard let text else { return nil }
        let hints = declared(in: [text])
        switch text.lowercased() {
        case "linear": return .linear
        case "log": return .log
        default: return hints.input ?? hints.output
        }
    }
}

struct ParsedLUT: Sendable {
    let title: String
    let kind: Cube.Kind
    let tables: [StyleTable]
    let metadata: Cube.Metadata
}

/// A parse result that depends only on a file's bytes, which the parse cache stores.
struct LUTContent: Sendable {
    /// The title the file declares, or nil to use the file name.
    let fileTitle: String?
    let kind: Cube.Kind
    let tables: [StyleTable]
    let metadata: Cube.Metadata

    /// Applies the file name: the fallback title and any encoding the names declare.
    func resolved(name: String) -> ParsedLUT {
        let title = fileTitle ?? name
        var metadata = self.metadata
        let comments = kind == .clf ? metadata.comments.filter {
            !$0.hasPrefix("InputDescriptor: ") && !$0.hasPrefix("OutputDescriptor: ")
        } : metadata.comments
        let declared = Cube.Encoding.declared(in: [title, name] + comments)
        let log = metadata.analysis?.character == .logToDisplay
        if metadata.inputEncoding == .unknown {
            metadata.inputEncoding = declared.input ?? (log ? .log : .unknown)
        }
        if metadata.outputEncoding == .unknown {
            metadata.outputEncoding = declared.output ?? (log ? .displayRec709 : .unknown)
        }
        return ParsedLUT(title: title, kind: kind, tables: tables, metadata: metadata)
    }
}

struct StyleTable: Sendable {
    let dimension: Int
    let isCurve: Bool
    let low: SIMD3<Float>
    let high: SIMD3<Float>
    /// Extend beyond the upper domain edge instead of clamping; see `Cube.OutsideDomain`.
    var extrapolates: Bool
    /// The RGBA Float32 entries, zero-padded to whole bitmap rows and shared with the bitmap below.
    let storage: Data
    private let bitmap: CIImage
    private let rowWidth: Int

    static func valueCount(dimension: Int, isCurve: Bool) -> Int {
        isCurve ? dimension * 4 : dimension * dimension * dimension * 4
    }

    init(dimension: Int, isCurve: Bool, values: [Float],
         low: SIMD3<Float> = .zero, high: SIMD3<Float> = .one, extrapolates: Bool = false) {
        self.init(dimension: dimension, isCurve: isCurve,
                  storage: values.withUnsafeBufferPointer { Data(buffer: $0) },
                  low: low, high: high, extrapolates: extrapolates)
    }

    init(dimension: Int, isCurve: Bool, storage: Data, low: SIMD3<Float>, high: SIMD3<Float>, extrapolates: Bool) {
        self.dimension = dimension
        self.isCurve = isCurve
        self.low = low
        self.high = high
        self.extrapolates = extrapolates
        let width = isCurve ? min(dimension, 2048) : dimension * Int(ceil(sqrt(Double(dimension))))
        rowWidth = width
        let floats = Self.valueCount(dimension: dimension, isCurve: isCurve)
        let height = (floats / 4 + width - 1) / width
        let paddedBytes = width * height * 4 * MemoryLayout<Float>.size
        var padded = storage
        if padded.count < paddedBytes { padded.append(Data(count: paddedBytes - padded.count)) }
        self.storage = padded
        bitmap = CIImage(bitmapData: padded, bytesPerRow: width * 4 * MemoryLayout<Float>.size,
                         size: CGSize(width: width, height: height), format: .RGBAf, colorSpace: nil)
            .oriented(.downMirrored)
    }

    func apply(to image: CIImage) -> CIImage {
        let table = bitmap
        let kernel = isCurve ? Self.curveKernel : Self.cubeKernel
        return kernel.apply(extent: image.extent, roiCallback: { index, rect in index == 0 ? rect : table.extent },
                            arguments: [image, table, NSNumber(value: dimension), NSNumber(value: rowWidth),
                                        StyleKernels.vector(low), StyleKernels.vector(high),
                                        NSNumber(value: extrapolates ? 1 : 0)]) ?? image
    }

    // MARK: CPU reference (mirrors the kernels below)

    static func evaluate(_ tables: [StyleTable], _ rgb: SIMD3<Float>) -> SIMD3<Float> {
        tables.reduce(rgb) { $1.evaluate($0) }
    }

    func entry(_ index: Int) -> SIMD3<Float> {
        storage.withUnsafeBytes { raw in
            let offset = index * 4 * MemoryLayout<Float>.size
            return SIMD3(raw.loadUnaligned(fromByteOffset: offset, as: Float.self),
                         raw.loadUnaligned(fromByteOffset: offset + 4, as: Float.self),
                         raw.loadUnaligned(fromByteOffset: offset + 8, as: Float.self))
        }
    }

    func evaluate(_ rgb: SIMD3<Float>) -> SIMD3<Float> {
        let normalized = (rgb - low) / (high - low)
        let last = Float(dimension - 1)
        if isCurve {
            let x = simd_clamp(normalized, .zero, .one) * last
            var out = SIMD3<Float>()
            for channel in 0..<3 {
                let lo = min(x[channel].rounded(.down), last)
                let hi = min(lo + 1, last)
                let a = entry(Int(lo))[channel]
                let b = entry(Int(hi))[channel]
                out[channel] = a + (b - a) * (x[channel] - lo)
            }
            let over = simd_max(normalized - .one, .zero)
            if extrapolates, over.max() > 0 {
                let slope = simd_max(.zero, (entry(dimension - 1) - entry(dimension - 2)) * last)
                out += slope * simd_min(over, SIMD3(repeating: 15))
            }
            return out
        }
        let over = normalized.max()
        if extrapolates, over > 1 {
            let edge = simd_clamp(simd_max(normalized, .zero) / over, .zero, .one)
            let a = tetrahedral(edge * last)
            let b = tetrahedral(edge * (last - 1))
            return a + simd_max(.zero, (a - b) * last) * min(over - 1, 15)
        }
        return tetrahedral(simd_clamp(normalized, .zero, .one) * last)
    }

    /// A tetrahedral table that agrees with trilinear interpolation of this 3D table at every original
    /// knot and at evenly spaced points inside each cell, for sources that select trilinear interpolation
    /// (darktable `lut3d`). Each cell is subdivided as `StyleCLF` subdivides a trilinear CLF LUT3D, keeping
    /// the result at most 65 points unless the source is larger; between those points it is tetrahedral.
    func trilinearResampled() -> StyleTable {
        guard !isCurve, dimension >= 2 else { return self }
        let intervals = dimension - 1
        let subdivisions = max(1, min(127 / intervals, 63 / intervals + 1))
        guard subdivisions > 1 else { return self }
        let size = intervals * subdivisions + 1
        func split(_ n: Int) -> (Int, Float) {
            let index = min(n / subdivisions, intervals - 1)
            return (index, Float(n - index * subdivisions) / Float(subdivisions))
        }
        func at(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> { entry(r + dimension * (g + dimension * b)) }
        var values: [Float] = []
        values.reserveCapacity(size * size * size * 4)
        for blue in 0..<size {
            let (b0, db) = split(blue)
            for green in 0..<size {
                let (g0, dg) = split(green)
                for red in 0..<size {
                    let (r0, dr) = split(red)
                    func lerp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a * (1 - t) + b * t }
                    let c00 = lerp(at(r0, g0, b0), at(r0 + 1, g0, b0), dr)
                    let c10 = lerp(at(r0, g0 + 1, b0), at(r0 + 1, g0 + 1, b0), dr)
                    let c01 = lerp(at(r0, g0, b0 + 1), at(r0 + 1, g0, b0 + 1), dr)
                    let c11 = lerp(at(r0, g0 + 1, b0 + 1), at(r0 + 1, g0 + 1, b0 + 1), dr)
                    let value = lerp(lerp(c00, c10, dg), lerp(c01, c11, dg), db)
                    values.append(contentsOf: [value.x, value.y, value.z, 1])
                }
            }
        }
        return StyleTable(dimension: size, isCurve: false, values: values, low: low, high: high,
                          extrapolates: extrapolates)
    }

    private func tetrahedral(_ x: SIMD3<Float>) -> SIMD3<Float> {
        let size = Float(dimension)
        let lo = simd_min(SIMD3(x.x.rounded(.down), x.y.rounded(.down), x.z.rounded(.down)),
                          SIMD3(repeating: size - 2))
        let d = x - lo
        let first: SIMD3<Float>, second: SIMD3<Float>, weights: SIMD3<Float>
        if d.x >= d.y && d.y >= d.z {
            first = SIMD3(1, 0, 0); second = SIMD3(1, 1, 0); weights = SIMD3(d.x, d.y, d.z)
        } else if d.x >= d.z && d.z >= d.y {
            first = SIMD3(1, 0, 0); second = SIMD3(1, 0, 1); weights = SIMD3(d.x, d.z, d.y)
        } else if d.y >= d.x && d.x >= d.z {
            first = SIMD3(0, 1, 0); second = SIMD3(1, 1, 0); weights = SIMD3(d.y, d.x, d.z)
        } else if d.y >= d.z && d.z >= d.x {
            first = SIMD3(0, 1, 0); second = SIMD3(0, 1, 1); weights = SIMD3(d.y, d.z, d.x)
        } else if d.z >= d.x && d.x >= d.y {
            first = SIMD3(0, 0, 1); second = SIMD3(1, 0, 1); weights = SIMD3(d.z, d.x, d.y)
        } else {
            first = SIMD3(0, 0, 1); second = SIMD3(0, 1, 1); weights = SIMD3(d.z, d.y, d.x)
        }
        func at(_ point: SIMD3<Float>) -> SIMD3<Float> {
            entry(Int(point.x) + dimension * (Int(point.y) + dimension * Int(point.z)))
        }
        let a = at(lo)
        let b = at(lo + first)
        let c = at(lo + second)
        let d111 = at(lo + .one)
        return a + weights.x * (b - a) + weights.y * (c - b) + weights.z * (d111 - c)
    }

    // MARK: Kernels

    private static let sampling = """
        vec3 entry(sampler table, float i, float width) {
            vec2 texel = vec2(mod(i, width), floor(i / width)) + vec2(0.5);
            return sample(table, samplerTransform(table, texel)).rgb;
        }
        """

    private static let curveKernel = CIKernel(source: sampling + """
        kernel vec4 curve(sampler sourceImage, sampler table, float size, float width, vec3 low, vec3 high,
                          float extrapolate) {
            vec4 p = unpremultiply(sample(sourceImage, samplerCoord(sourceImage)));
            vec3 n = (p.rgb - low) / (high - low);
            vec3 x = clamp(n, 0.0, 1.0) * (size - 1.0);
            vec3 lo = floor(x);
            vec3 hi = min(lo + 1.0, size - 1.0);
            vec3 a = vec3(entry(table, lo.r, width).r, entry(table, lo.g, width).g, entry(table, lo.b, width).b);
            vec3 b = vec3(entry(table, hi.r, width).r, entry(table, hi.g, width).g, entry(table, hi.b, width).b);
            vec3 rgb = mix(a, b, x - lo);
            vec3 over = max(n - vec3(1.0), vec3(0.0));
            if (extrapolate > 0.5 && max(over.r, max(over.g, over.b)) > 0.0) {
                vec3 slope = max(vec3(0.0), (entry(table, size - 1.0, width) - entry(table, size - 2.0, width))
                                 * (size - 1.0));
                rgb += slope * min(over, vec3(15.0));
            }
            return premultiply(vec4(rgb, p.a));
        }
        """)!

    private static let cubeKernel = CIKernel(source: sampling + """
        float index3D(vec3 point, float size) {
            return point.r + size * (point.g + size * point.b);
        }
        vec3 tetrahedral(sampler table, vec3 x, float size, float width) {
            vec3 lo = min(floor(x), vec3(size - 2.0));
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
            vec3 d111 = entry(table, index3D(lo + vec3(1.0), size), width);
            return a + weights.x * (b - a) + weights.y * (c - b) + weights.z * (d111 - c);
        }
        kernel vec4 cube(sampler sourceImage, sampler table, float size, float width, vec3 low, vec3 high,
                         float extrapolate) {
            vec4 p = unpremultiply(sample(sourceImage, samplerCoord(sourceImage)));
            vec3 n = (p.rgb - low) / (high - low);
            float over = max(n.r, max(n.g, n.b));
            vec3 rgb;
            if (extrapolate > 0.5 && over > 1.0) {
                // Keep channel ratios: step back along the colour's ray to the domain edge,
                // then continue the slope of the last cell along that ray.
                vec3 edge = clamp(max(n, vec3(0.0)) / over, 0.0, 1.0);
                vec3 a = tetrahedral(table, edge * (size - 1.0), size, width);
                vec3 b = tetrahedral(table, edge * (size - 2.0), size, width);
                rgb = a + max(vec3(0.0), (a - b) * (size - 1.0)) * min(over - 1.0, 15.0);
            } else {
                rgb = tetrahedral(table, clamp(n, 0.0, 1.0) * (size - 1.0), size, width);
            }
            return premultiply(vec4(rgb, p.a));
        }
        """)!
}

extension StyleTable {
    private static let maximumCubeDimension = 128
    private static let maximumCurveDimension = 65_536
    private static let videoOffset: Float = 64.0 / 1023.0
    private static let videoScale: Float = (940.0 - 64.0) / 1023.0

    // Exact IEEE-754 Double powers of 10 from 10^0 through 10^22 (5^22 < 2^53).
    private static let pow10Table: [Double] = [
        1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11,
        1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
    ]

    /// Decodes UTF-8, UTF-16/UTF-32 (with BOM), or ISO Latin-1 text leniently.
    static func decodeLenientText(_ data: Data, format: String) throws -> String {
        guard !data.isEmpty else { return "" }
        if data.count >= 4 {
            let b0 = data[data.startIndex], b1 = data[data.startIndex + 1]
            let b2 = data[data.startIndex + 2], b3 = data[data.startIndex + 3]
            if (b0 == 0xFF && b1 == 0xFE && b2 == 0x00 && b3 == 0x00) ||
                (b0 == 0x00 && b1 == 0x00 && b2 == 0xFE && b3 == 0xFF) {
                guard let text = String(data: data, encoding: .utf32) else {
                    throw LuttyError.message("The .\(format) file is not readable text.")
                }
                return text
            }
        }
        if data.count >= 2 {
            let b0 = data[data.startIndex], b1 = data[data.startIndex + 1]
            if (b0 == 0xFF && b1 == 0xFE) || (b0 == 0xFE && b1 == 0xFF) {
                guard let text = String(data: data, encoding: .utf16) else {
                    throw LuttyError.message("The .\(format) file is not readable text.")
                }
                return text
            }
        }
        let body: Data
        if data.count >= 3,
           data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
            body = data.dropFirst(3)
        } else {
            body = data
        }
        if let utf8 = String(data: body, encoding: .utf8) { return utf8 }
        if let latin1 = String(data: body, encoding: .isoLatin1) { return latin1 }
        throw LuttyError.message("The .\(format) file is not readable text.")
    }

    static func cube(_ text: String, name: String) throws -> (title: String, tables: [StyleTable], metadata: Cube.Metadata) {
        try cube(data: Data(text.utf8), name: name)
    }

    static func cube(data: Data, name: String) throws -> (title: String, tables: [StyleTable], metadata: Cube.Metadata) {
        // Convert UTF-16/UTF-32 BOM files to UTF-8 once; scan UTF-8/Latin-1 bytes directly in-place.
        let sourceData: Data
        var startOffset = 0
        if data.count >= 4,
           ((data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE &&
             data[data.startIndex + 2] == 0x00 && data[data.startIndex + 3] == 0x00) ||
            (data[data.startIndex] == 0x00 && data[data.startIndex + 1] == 0x00 &&
             data[data.startIndex + 2] == 0xFE && data[data.startIndex + 3] == 0xFF)) {
            guard let decoded = String(data: data, encoding: .utf32) else {
                throw LuttyError.message("The .cube file is not readable text.")
            }
            sourceData = Data(decoded.utf8)
        } else if data.count >= 2,
                  ((data[data.startIndex] == 0xFF && data[data.startIndex + 1] == 0xFE) ||
                   (data[data.startIndex] == 0xFE && data[data.startIndex + 1] == 0xFF)) {
            guard let decoded = String(data: data, encoding: .utf16) else {
                throw LuttyError.message("The .cube file is not readable text.")
            }
            sourceData = Data(decoded.utf8)
        } else {
            sourceData = data
            if data.count >= 3,
               data[data.startIndex] == 0xEF, data[data.startIndex + 1] == 0xBB, data[data.startIndex + 2] == 0xBF {
                startOffset = 3
            }
        }

        var title = name
        var size1D = 0
        var size3D = 0
        var domainMin: SIMD3<Float>?
        var domainMax: SIMD3<Float>?
        var range1D: (SIMD3<Float>, SIMD3<Float>)?
        var range3D: (SIMD3<Float>, SIMD3<Float>)?
        var inVideoRange = false
        var outVideoRange = false
        var comments: [String] = []
        var expectedRows = 0
        var values: [Float] = []

        func decodeBytes(_ ptr: UnsafePointer<UInt8>, _ start: Int, _ end: Int) -> String {
            guard end > start else { return "" }
            let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr + start),
                             count: end - start, deallocator: .none)
            return String(data: slice, encoding: .utf8) ?? String(data: slice, encoding: .isoLatin1) ?? ""
        }

        try sourceData.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            let total = rawBuffer.count
            var i = startOffset
            var lineNumber = 0

            while i < total {
                lineNumber += 1
                let lineStart = i
                while i < total && base[i] != 0x0A && base[i] != 0x0D { i += 1 }
                let lineEnd = i
                if i < total {
                    if base[i] == 0x0D && i + 1 < total && base[i + 1] == 0x0A {
                        i += 2
                    } else {
                        i += 1
                    }
                }

                var p = lineStart
                while p < lineEnd && (base[p] == 0x20 || base[p] == 0x09) { p += 1 }
                if p == lineEnd { continue }

                let b0 = base[p]
                if b0 == 0x23 { // '#'
                    if comments.count < 64 {
                        var cs = p + 1
                        while cs < lineEnd && (base[cs] == 0x20 || base[cs] == 0x09) { cs += 1 }
                        var ce = lineEnd
                        while ce > cs && (base[ce - 1] == 0x20 || base[ce - 1] == 0x09) { ce -= 1 }
                        if ce > cs {
                            let text = decodeBytes(base, cs, min(ce, cs + 256))
                            if !text.isEmpty { comments.append(text) }
                        }
                    }
                    continue
                }

                // Data row: starts with ASCII digit, '+', '-', or '.'.
                if (b0 >= 0x30 && b0 <= 0x39) || b0 == 0x2D || b0 == 0x2B || b0 == 0x2E {
                    if values.isEmpty && expectedRows > 0 {
                        values.reserveCapacity(expectedRows * 4)
                    }
                    guard values.count < expectedRows * 4,
                          let r = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let g = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let b = scanFloat(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd) else {
                        throw LuttyError.message("Invalid .cube entry on line \(lineNumber).")
                    }
                    values.append(r)
                    values.append(g)
                    values.append(b)
                    values.append(1)
                    continue
                }

                // Keyword: starts with ASCII letter.
                guard (b0 >= 0x41 && b0 <= 0x5A) || (b0 >= 0x61 && b0 <= 0x7A) else {
                    throw LuttyError.message("Invalid .cube entry on line \(lineNumber).")
                }

                let keyStart = p
                while p < lineEnd && base[p] != 0x20 && base[p] != 0x09 && base[p] != 0x23 { p += 1 }
                let keyLen = p - keyStart
                let invalid = LuttyError.message("Invalid .cube entry on line \(lineNumber).")

                if matchesKeyword(base, keyStart, keyLen, "TITLE") {
                    while p < lineEnd && (base[p] == 0x20 || base[p] == 0x09) { p += 1 }
                    if p < lineEnd && base[p] == 0x22 { // '"'
                        var closingQuote = p + 1
                        while closingQuote < lineEnd && base[closingQuote] != 0x22 { closingQuote += 1 }
                        if closingQuote < lineEnd {
                            let parsed = decodeBytes(base, p + 1, closingQuote)
                            if !parsed.isEmpty { title = parsed }
                            continue
                        }
                    }
                    var endOfTitle = p
                    while endOfTitle < lineEnd && base[endOfTitle] != 0x23 { endOfTitle += 1 }
                    while endOfTitle > p && (base[endOfTitle - 1] == 0x20 || base[endOfTitle - 1] == 0x09) {
                        endOfTitle -= 1
                    }
                    let parsed = decodeBytes(base, p, endOfTitle)
                    if !parsed.isEmpty { title = parsed }
                } else if matchesKeyword(base, keyStart, keyLen, "LUT_1D_SIZE") {
                    guard size1D == 0 else { throw LuttyError.message("Duplicate LUT_1D_SIZE in .cube file.") }
                    guard skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let dim = scanInt(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd),
                          (2...maximumCurveDimension).contains(dim) else {
                        throw LuttyError.message("Use a .cube dimension from 2 through \(maximumCurveDimension).")
                    }
                    size1D = dim
                    expectedRows = size1D + (size3D > 0 ? size3D * size3D * size3D : 0)
                } else if matchesKeyword(base, keyStart, keyLen, "LUT_3D_SIZE") {
                    guard size3D == 0 else { throw LuttyError.message("Duplicate LUT_3D_SIZE in .cube file.") }
                    guard skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let dim = scanInt(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd),
                          (2...maximumCubeDimension).contains(dim) else {
                        throw LuttyError.message("Use a .cube dimension from 2 through \(maximumCubeDimension).")
                    }
                    size3D = dim
                    expectedRows = size1D + size3D * size3D * size3D
                } else if matchesKeyword(base, keyStart, keyLen, "DOMAIN_MIN") {
                    guard skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let r = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let g = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let b = scanFloat(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd) else { throw invalid }
                    domainMin = SIMD3(r, g, b)
                } else if matchesKeyword(base, keyStart, keyLen, "DOMAIN_MAX") {
                    guard skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let r = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let g = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let b = scanFloat(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd) else { throw invalid }
                    domainMax = SIMD3(r, g, b)
                } else if matchesKeyword(base, keyStart, keyLen, "LUT_1D_INPUT_RANGE") {
                    guard skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let lo = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let hi = scanFloat(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd) else { throw invalid }
                    range1D = (SIMD3(repeating: lo), SIMD3(repeating: hi))
                } else if matchesKeyword(base, keyStart, keyLen, "LUT_3D_INPUT_RANGE") {
                    guard skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let lo = scanFloat(base, &p, lineEnd),
                          skipRequiredHorizontalSpace(base, &p, lineEnd),
                          let hi = scanFloat(base, &p, lineEnd),
                          atEndOrComment(base, p, lineEnd) else { throw invalid }
                    range3D = (SIMD3(repeating: lo), SIMD3(repeating: hi))
                } else if matchesKeyword(base, keyStart, keyLen, "LUT_IN_VIDEO_RANGE") {
                    inVideoRange = parseFlagArgument(base, p, lineEnd)
                } else if matchesKeyword(base, keyStart, keyLen, "LUT_OUT_VIDEO_RANGE") {
                    outVideoRange = parseFlagArgument(base, p, lineEnd)
                } else {
                    // Ignore unknown keywords that start with a letter.
                    continue
                }
            }
        }

        guard expectedRows > 0, values.count == expectedRows * 4 else {
            throw LuttyError.message("The .cube has an invalid domain or missing RGB entries.")
        }

        func validSpan(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Bool {
            let span = high - low
            return span.x > 0 && span.y > 0 && span.z > 0 && span.x.isFinite && span.y.isFinite && span.z.isFinite
        }

        func applyInputVideoRange(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> (SIMD3<Float>, SIMD3<Float>) {
            guard inVideoRange else { return (low, high) }
            let offset = SIMD3<Float>(repeating: videoOffset)
            return ((low - offset) / videoScale, (high - offset) / videoScale)
        }

        if outVideoRange {
            let outputStart = size3D > 0 ? size1D * 4 : 0
            let invScale = 1.0 / videoScale
            for idx in Swift.stride(from: outputStart, to: values.count, by: 4) {
                for channel in idx..<(idx + 3) {
                    let expanded = (values[channel] - videoOffset) * invScale
                    guard expanded.isFinite else {
                        throw LuttyError.message("The .cube output exceeds the supported range.")
                    }
                    values[channel] = expanded
                }
            }
        }

        // Bound both CPU and kernel arithmetic before ramp analysis or rendering. A table's
        // edge slope may scale a difference by (dimension - 1) and extend it up to 15 spans.
        func valuesFitRenderer(_ entries: ArraySlice<Float>, dimension: Int) -> Bool {
            let limit = Float.greatestFiniteMagnitude / (64 * Float(dimension - 1))
            return entries.allSatisfy { abs($0) <= limit }
        }

        let split = size1D * 4
        guard (size1D == 0 || valuesFitRenderer(values[..<split], dimension: size1D)),
              (size3D == 0 || valuesFitRenderer(values[split...], dimension: size3D)) else {
            throw LuttyError.message("The .cube RGB values exceed the LUT renderer's supported numeric range.")
        }

        let firstRange = size1D > 0 ? range1D : range3D
        let reportedLow = firstRange?.0 ?? domainMin ?? .zero
        let reportedHigh = firstRange?.1 ?? domainMax ?? .one
        let (inputLow, inputHigh) = applyInputVideoRange(reportedLow, reportedHigh)
        guard validSpan(inputLow, inputHigh) else {
            throw LuttyError.message("The .cube has an invalid input domain.")
        }

        var tables: [StyleTable] = []
        if size1D > 0 && size3D > 0 {
            let cubeLow = range3D?.0 ?? .zero
            let cubeHigh = range3D?.1 ?? .one
            guard validSpan(cubeLow, cubeHigh) else {
                throw LuttyError.message("The .cube has an invalid 3D input range.")
            }
            tables.append(StyleTable(dimension: size1D, isCurve: true, values: Array(values[..<split]),
                                     low: inputLow, high: inputHigh))
            tables.append(StyleTable(dimension: size3D, isCurve: false, values: Array(values[split...]),
                                     low: cubeLow, high: cubeHigh))
        } else {
            let isCurve = size1D > 0
            tables.append(StyleTable(dimension: isCurve ? size1D : size3D, isCurve: isCurve, values: values,
                                     low: inputLow, high: inputHigh))
        }

        let hasShaper = size1D > 0 && size3D > 0
        let metadata = Cube.Metadata(comments: comments, domainMin: reportedLow, domainMax: reportedHigh,
                                     inVideoRange: inVideoRange, outVideoRange: outVideoRange,
                                     shaperSize: size1D > 0 ? size1D : nil, cubeSize: size3D > 0 ? size3D : nil,
                                     cubeDomainMin: hasShaper ? (range3D?.0 ?? .zero) : nil,
                                     cubeDomainMax: hasShaper ? (range3D?.1 ?? .one) : nil)
        return (title, tables, metadata)
    }

    @inline(__always)
    private static func matchesKeyword(_ ptr: UnsafePointer<UInt8>, _ start: Int, _ length: Int,
                                       _ keyword: StaticString) -> Bool {
        guard length == keyword.utf8CodeUnitCount else { return false }
        return keyword.withUTF8Buffer { kw in
            for idx in 0..<length where ptr[start + idx] != kw[idx] { return false }
            return true
        }
    }

    @inline(__always)
    private static func skipRequiredHorizontalSpace(_ ptr: UnsafePointer<UInt8>, _ cursor: inout Int,
                                                    _ end: Int) -> Bool {
        let start = cursor
        while cursor < end && (ptr[cursor] == 0x20 || ptr[cursor] == 0x09) { cursor += 1 }
        return cursor > start && cursor < end
    }

    @inline(__always)
    private static func atEndOrComment(_ ptr: UnsafePointer<UInt8>, _ cursor: Int, _ end: Int) -> Bool {
        var i = cursor
        while i < end && (ptr[i] == 0x20 || ptr[i] == 0x09) { i += 1 }
        return i == end || ptr[i] == 0x23
    }

    private static func parseFlagArgument(_ ptr: UnsafePointer<UInt8>, _ cursor: Int, _ end: Int) -> Bool {
        var i = cursor
        while i < end && (ptr[i] == 0x20 || ptr[i] == 0x09) { i += 1 }
        if i == end || ptr[i] == 0x23 { return true }
        let start = i
        while i < end && ptr[i] != 0x20 && ptr[i] != 0x09 && ptr[i] != 0x23 { i += 1 }
        let len = i - start
        if len == 1 && ptr[start] == 0x30 { return false } // "0"
        if len == 5 {
            let lower: [UInt8] = (0..<5).map { ptr[start + $0] | 0x20 }
            if lower == [0x66, 0x61, 0x6C, 0x73, 0x65] { return false } // "false"
        }
        return true
    }

    @inline(__always)
    private static func scanInt(_ ptr: UnsafePointer<UInt8>, _ cursor: inout Int, _ end: Int) -> Int? {
        var i = cursor
        if i < end && ptr[i] == 0x2B { i += 1 }
        var value = 0
        var digits = 0
        while i < end {
            let c = ptr[i]
            if c >= 0x30 && c <= 0x39 {
                digits += 1
                if value > 1_000_000 { return nil }
                value = value * 10 + Int(c - 0x30)
                i += 1
            } else {
                break
            }
        }
        guard digits > 0, i == end || ptr[i] == 0x20 || ptr[i] == 0x09 || ptr[i] == 0x23 else { return nil }
        cursor = i
        return value
    }

    @inline(__always)
    private static func scanFloat(_ ptr: UnsafePointer<UInt8>, _ cursor: inout Int, _ end: Int) -> Float? {
        let start = cursor
        var i = start
        guard i < end else { return nil }
        var negative = false
        let first = ptr[i]
        if first == 0x2D {
            negative = true
            i += 1
        } else if first == 0x2B {
            i += 1
        }
        // Accumulate the ordinary decimal form in one word. Long significands
        // use Float's full parser below, so wrapping here cannot affect their value.
        var mantissa: UInt64 = 0
        let integerStart = i
        while i < end {
            let digit = ptr[i] &- 0x30
            guard digit <= 9 else { break }
            mantissa = mantissa &* 10 &+ UInt64(digit)
            i &+= 1
        }
        let integerDigits = i - integerStart
        var fractionDigits = 0
        if i < end && ptr[i] == 0x2E {
            i &+= 1
            let fractionStart = i
            while i < end {
                let digit = ptr[i] &- 0x30
                guard digit <= 9 else { break }
                mantissa = mantissa &* 10 &+ UInt64(digit)
                i &+= 1
            }
            fractionDigits = i - fractionStart
        }
        let digits = integerDigits + fractionDigits
        guard digits > 0 else { return nil }

        var expValue = 0
        var expNegative = false
        if i < end && (ptr[i] == 0x65 || ptr[i] == 0x45) { // 'e' / 'E'
            i += 1
            if i < end && ptr[i] == 0x2D {
                expNegative = true
                i += 1
            } else if i < end && ptr[i] == 0x2B {
                i += 1
            }
            var expDigits = 0
            while i < end {
                let c = ptr[i]
                if c >= 0x30 && c <= 0x39 {
                    expDigits += 1
                    if expValue < 10_000 { expValue = expValue * 10 + Int(c - 0x30) }
                    i += 1
                } else {
                    break
                }
            }
            guard expDigits > 0 else { return nil }
        }

        if i < end && ptr[i] != 0x20 && ptr[i] != 0x09 && ptr[i] != 0x23 {
            return nil
        }

        let totalExp = (expNegative ? -expValue : expValue) - fractionDigits
        if digits <= 15 && totalExp >= -22 && totalExp <= 22 {
            let scaled: Double = totalExp >= 0
                ? Double(mantissa) * pow10Table[totalExp]
                : Double(mantissa) / pow10Table[-totalExp]
            let result = Float(negative ? -scaled : scaled)
            guard result.isFinite else { return nil }
            cursor = i
            return result
        }

        let slice = UnsafeBufferPointer(start: ptr + start, count: i - start)
        guard let result = Float(String(decoding: slice, as: UTF8.self)), result.isFinite else { return nil }
        cursor = i
        return result
    }

    static func threeDL(_ text: String) throws -> [StyleTable] {
        try threeDLTables(text).tables
    }

    /// Parses a `.3dl` and reports its output code depth, declared by `Mesh` or inferred.
    static func threeDLTables(_ text: String) throws -> (tables: [StyleTable], bitDepth: Int) {
        var expectedSize: Int?
        var explicitMaximum: Int?
        var mesh: [Int] = []
        var rawRows: [(Int, Int, Int)] = []
        var maxCode = 0
        for raw in text.split(whereSeparator: \.isNewline) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("<") { continue }
            let parts = trimmed.prefix(while: { $0 != "#" }).split(whereSeparator: \.isWhitespace)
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
                explicitMaximum = (1 << depth) - 1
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
                    rawRows.reserveCapacity(codes.count * codes.count * codes.count)
                } else {
                    let upperBound = explicitMaximum ?? 65_535
                    guard codes.count == 3, codes.allSatisfy({ (0...upperBound).contains($0) }),
                          rawRows.count < mesh.count * mesh.count * mesh.count else {
                        throw LuttyError.message("Invalid .3dl RGB entries.")
                    }
                    let r = codes[0], g = codes[1], b = codes[2]
                    if r > maxCode { maxCode = r }
                    if g > maxCode { maxCode = g }
                    if b > maxCode { maxCode = b }
                    rawRows.append((r, g, b))
                }
            }
        }
        let size = mesh.count
        guard size >= 2, rawRows.count == size * size * size else {
            throw LuttyError.message("The .3dl is missing its input mesh or RGB entries.")
        }
        let maximum: Int
        if let explicitMaximum {
            maximum = explicitMaximum
        } else if maxCode < 256 {
            maximum = 255
        } else if maxCode < 1024 {
            maximum = 1023
        } else if maxCode < 4096 {
            maximum = 4095
        } else {
            maximum = 65_535
        }
        let invMaximum = 1.0 / Float(maximum)
        var result: [StyleTable] = []
        let last = Float(mesh[size - 1])
        // The 3D lattice alone assumes evenly spaced knots. A mesh rounded to integer codes (0 64 ... 960 1023,
        // or the nearest-code lattice) stays uniform when no knot is more than 1/32 of a cell from its even
        // position: that moves a sample by at most 1/32 of one lattice step per axis, so the output differs
        // by at most 3/32 of the largest adjacent-entry difference. Any larger deviation means the declared
        // knots are nonuniform, and a shaper maps each input code onto them exactly.
        let spacing = last / Float(size - 1)
        let deviation = mesh.enumerated().map { abs(Float($0.element) - spacing * Float($0.offset)) }.max() ?? 0
        if deviation > spacing / 32 {
            // Resample nonuniform input knots into a per-channel shaper.
            let shaperSize = Int(last) + 1
            var values: [Float] = []
            values.reserveCapacity(shaperSize * 4)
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
        values.reserveCapacity(rawRows.count * 4)
        for blue in 0..<size {
            for green in 0..<size {
                for red in 0..<size {
                    let row = rawRows[(red * size + green) * size + blue]
                    values.append(Float(row.0) * invMaximum)
                    values.append(Float(row.1) * invMaximum)
                    values.append(Float(row.2) * invMaximum)
                    values.append(1)
                }
            }
        }
        result.append(StyleTable(dimension: size, isCurve: false, values: values))
        return (result, Int(log2(Double(maximum + 1)).rounded()))
    }

    static func hald(_ data: Data) throws -> StyleTable {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, width == height,
              let level = (2...12).first(where: { $0 * $0 * $0 == width }),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw LuttyError.message("Use a square Hald PNG with side length N³ for a level from 2 through 12.")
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

    /// Adobe and RawTherapee point curves are natural cubic splines (spec 1.4.B, TV-2).
    static func sampleCurve(_ points: [SIMD2<Float>], count: Int = 4096) -> [Float]? {
        PresetMath.naturalSpline(points, count: count)
    }

    static func isIdentityCurve(_ samples: [Float]) -> Bool {
        let denom = Float(max(1, samples.count - 1))
        for (idx, value) in samples.enumerated() {
            if abs(value - Float(idx) / denom) > 1e-4 { return false }
        }
        return true
    }

    /// Composes an optional master curve with optional per-channel R, G, B curves into a single 1D RGB LUT.
    static func rgbToneCurve(master: [Float]?, red: [Float]?, green: [Float]?, blue: [Float]?,
                             count: Int = 4096) -> StyleTable? {
        guard master != nil || red != nil || green != nil || blue != nil else { return nil }
        func lookup(_ table: [Float], at x: Float) -> Float {
            let scaled = min(1, max(0, x)) * Float(table.count - 1)
            let lo = Int(floor(scaled))
            let hi = min(lo + 1, table.count - 1)
            let t = scaled - Float(lo)
            return table[lo] + t * (table[hi] - table[lo])
        }
        var values: [Float] = []
        values.reserveCapacity(count * 4)
        var identity = true
        let denom = Float(count - 1)
        for index in 0..<count {
            let x = Float(index) / denom
            let m = master?[index] ?? x
            let r = red.map { lookup($0, at: m) } ?? m
            let g = green.map { lookup($0, at: m) } ?? m
            let b = blue.map { lookup($0, at: m) } ?? m
            if abs(r - x) > 1e-4 || abs(g - x) > 1e-4 || abs(b - x) > 1e-4 { identity = false }
            values.append(r)
            values.append(g)
            values.append(b)
            values.append(1)
        }
        guard !identity else { return nil }
        return StyleTable(dimension: count, isCurve: true, values: values)
    }
}
