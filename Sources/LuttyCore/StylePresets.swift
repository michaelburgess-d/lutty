import Compression
import CoreImage
import Foundation

struct StyleSliders: Sendable {
    var exposure: Float = 0
    var contrast: Float = 0
    var saturation: Float = 0
    var vibrance: Float = 0
    var highlights: Float = 0
    var shadows: Float = 0
    var whites: Float = 0
    var blacks: Float = 0
    var brightness: Float = 0
    var blackPoint: Float = 0
    var hueShift: Float = 0
    var gains: SIMD3<Float> = .one

    func apply(to image: CIImage) -> CIImage {
        let primary = CIVector(x: CGFloat(exp2(exposure)), y: CGFloat(1 + contrast * 0.8),
                               z: CGFloat(1 + saturation), w: CGFloat(brightness))
        let ranges = CIVector(x: CGFloat(shadows), y: CGFloat(highlights), z: CGFloat(blacks), w: CGFloat(whites))
        let color = CIVector(x: CGFloat(gains.x), y: CGFloat(gains.y), z: CGFloat(gains.z), w: CGFloat(vibrance))
        return StyleKernels.apply(StyleKernels.sliders, to: image,
                                  arguments: [primary, ranges, color, NSNumber(value: blackPoint),
                                              NSNumber(value: hueShift)])
    }
}

enum StylePresets {
    fileprivate static let cameraRaw = "http://ns.adobe.com/camera-raw-settings/1.0/"
    private static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    static func xmp(_ data: Data, name: String) throws -> Cube {
        let root = try StyleXML.parse(data, format: "XMP")
        let descriptions: [StyleXML.Node]
        if root.namespace == rdf && root.name == "Description" {
            descriptions = [root]
        } else {
            let rdfNode = root.namespace == rdf && root.name == "RDF" ? root : root.child("RDF", namespace: rdf)
            descriptions = rdfNode?.children.filter { $0.namespace == rdf && $0.name == "Description" } ?? []
        }
        var fields: [String: String] = [:]
        var curves: [String: StyleXML.Node] = [:]
        for description in descriptions {
            for (key, value) in description.attributes where key.hasPrefix("crs:") {
                fields[String(key.dropFirst(4))] = value
            }
            for node in description.children where node.namespace == cameraRaw {
                if node.children.isEmpty {
                    fields[node.name] = node.value
                } else {
                    curves[node.name] = node
                }
            }
        }
        var sliders = StyleSliders()
        var applied: [String] = []
        var skipped = Set(fields.keys).union(curves.keys)
        func read(_ keys: String...) -> Float? {
            for key in keys {
                if let raw = fields[key], let number = Float(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
                   number.isFinite {
                    applied.append(key)
                    skipped.remove(key)
                    return number
                }
            }
            return nil
        }
        sliders.exposure = bounded(read("Exposure2012", "Exposure") ?? 0, -10, 10)
        sliders.contrast = percentage(read("Contrast2012", "Contrast"))
        sliders.highlights = percentage(read("Highlights2012", "Highlights"))
        sliders.shadows = percentage(read("Shadows2012", "Shadows"))
        sliders.whites = percentage(read("Whites2012", "Whites"))
        sliders.blacks = percentage(read("Blacks2012", "Blacks"))
        sliders.saturation = percentage(read("Saturation"))
        sliders.vibrance = percentage(read("Vibrance"))
        let temperature = read("IncrementalTemperature", "Temperature") ?? 0
        let warmth = bounded(temperature >= 1000 ? (temperature - 6500) / 3000 : temperature / 100, -1, 1)
        let tint = percentage(read("IncrementalTint", "Tint"))
        sliders.gains = SIMD3(1 + 0.24 * warmth + 0.1 * tint, 1 - 0.2 * tint, 1 - 0.28 * warmth + 0.1 * tint)

        var operations: [Cube.Operation] = applied.isEmpty ? [] : [.sliders(sliders)]
        for key in ["ToneCurvePV2012", "ToneCurve"] {
            guard let entries = curves[key]?.child("Seq", namespace: rdf)?.children else { continue }
            let points: [SIMD2<Float>] = entries.compactMap { node in
                let parts = node.value.split(separator: ",", omittingEmptySubsequences: false)
                guard node.namespace == rdf, node.name == "li", parts.count == 2,
                      let x = Float(parts[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                      let y = Float(parts[1].trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
                return SIMD2(x, y) / 255
            }
            guard points.count == entries.count, let curve = StyleTable.toneCurve(points) else { continue }
            applied.append(key)
            skipped.remove(key)
            operations.append(.table(curve))
            break
        }
        guard !applied.isEmpty else {
            throw LuttyError.message("XMP contains no supported global Camera Raw fields.")
        }
        return Cube(title: name, kind: .xmpPartial, operations: operations, applied: applied, skipped: Array(skipped))
    }

    static func pp3(_ text: String, name: String) throws -> Cube {
        var section = ""
        var fields: [String: String] = [:]
        var skipped: Set<String> = []
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast())
                continue
            }
            guard !section.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";"),
                  let equals = line.firstIndex(of: "=") else { continue }
            let field = line[..<equals].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if section == "Exposure" {
                fields[field] = value
            } else if section != "Version" {
                skipped.insert(section + "." + field)
            }
        }
        var applied: [String] = []
        var sliders = StyleSliders()
        func read(_ names: String...) -> Float? {
            for key in names {
                if let value = fields[key], let number = Float(value), number.isFinite {
                    applied.append(key)
                    return number
                }
            }
            return nil
        }
        sliders.exposure = bounded(read("Compensation", "ExpComp") ?? 0, -10, 10)
        sliders.contrast = percentage(read("Contrast"))
        sliders.saturation = percentage(read("Saturation"))
        var operations: [Cube.Operation] = applied.isEmpty ? [] : [.sliders(sliders)]
        for key in ["Curve", "Curve2"] {
            guard let value = fields[key], let points = pp3Points(value),
                  let table = StyleTable.toneCurve(points) else { continue }
            operations.append(.table(table))
            applied.append(key)
        }
        guard !applied.isEmpty else { throw LuttyError.message("PP3 contains no supported Exposure fields.") }
        skipped.formUnion(Set(fields.keys).subtracting(applied).map { "Exposure." + $0 })
        return Cube(title: name, kind: .pp3Partial, operations: operations,
                    applied: applied.map { "Exposure." + $0 }, skipped: Array(skipped))
    }

    private static func pp3Points(_ value: String) -> [SIMD2<Float>]? {
        let tokens = value.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        let numbers = tokens.compactMap { Float($0) }
        guard tokens.count == numbers.count, let type = numbers.first else { return nil }
        if type == 0 && numbers.count == 1 { return [SIMD2(0, 0), SIMD2(1, 1)] }
        guard [1, 3, 4].contains(type), numbers.count >= 5, numbers.count % 2 == 1 else { return nil }
        return stride(from: 1, to: numbers.count, by: 2).map { SIMD2(numbers[$0], numbers[$0 + 1]) }
    }

    static func darktable(_ data: Data, name: String, library: [URL]) throws -> Cube {
        let root = try StyleXML.parse(data, format: "darktable style")
        guard root.name == "darktable_style", let style = root.child("style") else {
            throw LuttyError.message("Invalid darktable style XML.")
        }
        let plugins = style.children.filter { $0.name == "plugin" }
        let supported: Set<String> = ["exposure", "colorbalancergb", "lut3d"]
        let names = plugins.map { $0.child("operation")?.value ?? "(missing operation)" }
        let unsupported = Set(names).subtracting(supported).sorted()
        guard unsupported.isEmpty else {
            throw LuttyError.message("Unsupported darktable modules: \(unsupported.joined(separator: ", ")).")
        }
        var operations: [Cube.Operation] = []
        var applied: [String] = []
        var skipped: [String] = []
        for (plugin, module) in zip(plugins, names) {
            guard plugin.child("enabled")?.value != "0" else {
                skipped.append(module + " (disabled)")
                continue
            }
            let version = Int(plugin.child("module")?.value ?? plugin.child("modversion")?.value ?? "")
            let params = darktableParams(plugin.child("op_params")?.value ?? "")
            switch module {
            case "exposure":
                if let version, let params, let values = darktableExposure(params, version: version) {
                    operations.append(.sliders(values))
                    applied.append("exposure")
                } else {
                    skipped.append("exposure (unsupported parameters or auto exposure)")
                }
            case "colorbalancergb":
                if let version, let params, let values = darktableColor(params, version: version) {
                    operations.append(.sliders(values))
                    applied.append("colorbalancergb (global sliders)")
                    skipped.append("colorbalancergb (tonal ranges and reference points)")
                } else {
                    skipped.append("colorbalancergb (unsupported parameters)")
                }
            default:
                let bytes = params?.prefix(512).prefix { $0 != 0 }
                let path = bytes.flatMap { String(bytes: $0, encoding: .utf8) }
                if let path, let url = libraryCube(path, in: library),
                   let look = try? Cube(file: url), look.canBeTechnical {
                    operations.append(contentsOf: look.tableOperations)
                    applied.append("lut3d")
                    skipped.append("lut3d (darktable color space and interpolation settings)")
                } else {
                    skipped.append("lut3d (referenced cube unavailable)")
                }
            }
            if let blend = plugin.child("blendop_params")?.value, !blend.isEmpty {
                skipped.append(module + " (blending and masks)")
            }
        }
        guard !applied.isEmpty else {
            let details = skipped.isEmpty ? "" : " \(skipped.joined(separator: ", "))."
            throw LuttyError.message("darktable style contains no usable modules." + details)
        }
        let title = root.child("info")?.child("name")?.value
        return Cube(title: title.flatMap { $0.isEmpty ? nil : $0 } ?? name, kind: .dtstylePartial,
                    operations: operations, applied: applied, skipped: skipped)
    }

    private static func libraryCube(_ path: String, in library: [URL]) -> URL? {
        let clean = path.replacingOccurrences(of: "\\", with: "/")
        let candidates = Set(library.filter { $0.pathExtension.lowercased() == "cube" }.map(\.standardizedFileURL))
        if let exact = candidates.first(where: { $0.path == clean }) { return exact }
        let tail = (clean as NSString).lastPathComponent
        let matching = candidates.filter { $0.lastPathComponent == tail }
        return matching.count == 1 ? matching.first : nil
    }

    private static func darktableExposure(_ params: Data, version: Int) -> StyleSliders? {
        guard (2...7).contains(version), version == 2 || word(params, 0) == 0 else { return nil }
        let index = version == 2 ? 0 : 1
        guard let black = float(params, index), let exposure = float(params, index + 1) else { return nil }
        var values = StyleSliders()
        values.blackPoint = bounded(black, -1, 1)
        values.exposure = bounded(exposure, -18, 18)
        return values
    }

    private static func darktableColor(_ params: Data, version: Int) -> StyleSliders? {
        guard (1...5).contains(version), let luminance = float(params, 9),
              let chroma = float(params, 10), let hue = float(params, 11),
              let globalChroma = float(params, 17), let saturation = float(params, 19),
              let hueShift = float(params, 23) else { return nil }
        var values = StyleSliders()
        values.brightness = bounded(luminance, -1, 1) * 0.2
        values.saturation = bounded(globalChroma + saturation, -1, 1)
        values.hueShift = bounded(hueShift, -180, 180) * .pi / 180
        if version >= 2 { values.brightness += bounded(float(params, 24) ?? 0, -1, 1) * 0.2 }
        if version >= 4 {
            values.vibrance = bounded(float(params, 29) ?? 0, -1, 1)
            values.contrast = bounded(float(params, 31) ?? 0, -1, 1)
        }
        let strength = bounded(chroma, 0, 1) * 0.35
        let radians = bounded(hue, 0, 360) * .pi / 180
        values.gains = SIMD3(1 + strength * cos(radians), 1 + strength * cos(radians - 2 * .pi / 3),
                             1 + strength * cos(radians + 2 * .pi / 3))
        return values
    }

    private static func word(_ data: Data, _ index: Int) -> UInt32? {
        let offset = index * 4
        guard offset + 4 <= data.count else { return nil }
        return data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) }
    }

    private static func float(_ data: Data, _ index: Int) -> Float? {
        guard let word = word(data, index) else { return nil }
        let value = Float(bitPattern: word)
        return value.isFinite ? value : nil
    }

    private static func darktableParams(_ encoded: String) -> Data? {
        // darktable prefixes zlib/base64 blobs with gz and a two-digit ratio.
        // Use a fixed bound for the known modules instead of trusting that ratio.
        let bound = 32 * 1024
        if encoded.hasPrefix("gz") {
            guard encoded.utf8.count <= bound * 2,
                  let zlib = Data(base64Encoded: String(encoded.dropFirst(4))), zlib.count > 6 else { return nil }
            var output = Data(count: bound)
            let count = output.withUnsafeMutableBytes { dst in
                zlib.withUnsafeBytes { src in
                    compression_decode_buffer(dst.bindMemory(to: UInt8.self).baseAddress!, bound,
                                              src.bindMemory(to: UInt8.self).baseAddress! + 2, zlib.count - 6,
                                              nil, COMPRESSION_ZLIB)
                }
            }
            return count > 0 && count < bound ? Data(output.prefix(count)) : nil
        }
        let bytes = Array(encoded.utf8)
        guard !bytes.isEmpty, bytes.count <= bound * 2, bytes.count % 2 == 0 else { return nil }
        func hex(_ byte: UInt8) -> UInt8? {
            switch byte {
            case 48...57: byte - 48
            case 65...70: byte - 55
            case 97...102: byte - 87
            default: nil
            }
        }
        var result = Data()
        for index in stride(from: 0, to: bytes.count, by: 2) {
            guard let high = hex(bytes[index]), let low = hex(bytes[index + 1]) else { return nil }
            result.append((high << 4) | low)
        }
        return result
    }

    private static func bounded(_ value: Float, _ minimum: Float, _ maximum: Float) -> Float {
        min(maximum, max(minimum, value))
    }

    private static func percentage(_ value: Float?) -> Float { bounded((value ?? 0) / 100, -1, 1) }
}

private final class StyleXML: NSObject, XMLParserDelegate {
    struct Node {
        let name: String
        let namespace: String?
        let attributes: [String: String]
        var text = ""
        var children: [Node] = []
        var value: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

        func child(_ name: String, namespace: String? = nil) -> Node? {
            children.first { $0.name == name && $0.namespace == namespace }
        }
    }

    private var root: Node?
    private var stack: [Node] = []
    private var prefixes: [String: [String]] = [:]
    private var nodeCount = 0
    private var textBytes = 0

    static func parse(_ data: Data, format: String) throws -> Node {
        let reader = StyleXML()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = true
        parser.externalEntityResolvingPolicy = .never
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), let root = reader.root else {
            throw LuttyError.message("Invalid or oversized \(format) XML.")
        }
        return root
    }

    func parser(_ parser: XMLParser, didStartMappingPrefix prefix: String, toURI namespaceURI: String) {
        prefixes[prefix, default: []].append(namespaceURI)
    }

    func parser(_ parser: XMLParser, didEndMappingPrefix prefix: String) {
        _ = prefixes[prefix]?.popLast()
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName: String?, attributes attributeDict: [String: String]) {
        nodeCount += 1
        guard nodeCount <= 50_000, stack.count < 64 else {
            parser.abortParsing()
            return
        }
        var attributes: [String: String] = [:]
        for (key, value) in attributeDict.sorted(by: { $0.key < $1.key }) {
            let parts = key.split(separator: ":", maxSplits: 1)
            if parts.count == 2, prefixes[String(parts[0])]?.last == StylePresets.cameraRaw {
                attributes["crs:" + parts[1]] = value
            }
        }
        stack.append(Node(name: elementName, namespace: namespaceURI.flatMap { $0.isEmpty ? nil : $0 },
                          attributes: attributes))
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBytes += string.utf8.count
        guard textBytes <= 32 * 1024 * 1024 else {
            parser.abortParsing()
            return
        }
        if !stack.isEmpty { stack[stack.count - 1].text.append(string) }
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            self.parser(parser, foundCharacters: text)
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName: String?) {
        guard let node = stack.popLast() else { return }
        if stack.isEmpty {
            root = node
        } else {
            stack[stack.count - 1].children.append(node)
        }
    }
}
