import Foundation
import simd

/// The monitoring look a camera stored in a log clip (Embed LUT File). The picture is not baked: this is how the
/// photographer saw it. Offer it as a technical LUT and never apply it unasked. The table can be Sony's own, so it stays
/// in the user's files.
public struct SonyEmbeddedLook: Sendable {
    static let itemName = "Look Control data"
    private static let maximumDimension = 65
    private static let maximumItem = 65 * 65 * 65 * 12 + (1 << 16)

    /// The look's name on the camera, without `.cube`.
    public let name: String
    public let dimension: Int
    /// The look as a `.cube` file, to save in the user's style library.
    public let fileData: Data
    /// The same look, ready for `Grade.technicalLook`. Its fingerprint is that of `fileData`.
    public let cube: Cube

    public var suggestedFileName: String { name + ".cube" }

    /// Reads the look from the clip at `url`, or returns nil when it holds none. Reads only that item (434 KB for a
    /// 33-point table), on a reader queue rather than the caller's actor.
    public static func read(_ url: URL) async throws -> SonyEmbeddedLook? {
        try await read(url, on: MediaReaderQueue("sony.look"))
    }

    private static func read(_ url: URL, on queue: isolated MediaReaderQueue) throws -> SonyEmbeddedLook? {
        guard let source = try SonyByteSource.open(url, limit: maximumItem + (1 << 18)),
              let item = try SonyMP4(source)?.item(named: itemName, limit: maximumItem) else { return nil }
        return SonyEmbeddedLook(item: item)
    }

    /// The item is a KLV group: a length, `ELUT`, four zero bytes, a 16-byte key and a BER length, then tagged values.
    /// Tag FE01 holds the look block.
    init?(item: [UInt8]) {
        guard item.asciiText(4, 4) == "ELUT", var (offset, _) = Self.berLength(in: item, at: 28) else { return nil }
        while let tag = item.u16(offset), let (start, length) = Self.berLength(in: item, at: offset + 2),
              let value = item.slice(start, length) {
            if tag == 0xFE01 {
                self.init(block: value)
                return
            }
            offset = start + length
        }
        return nil
    }

    private init?(block: [UInt8]) {
        guard block.asciiText(0, 8) == "SONYBCUB", let size = block.u32(0x80), (2...Self.maximumDimension).contains(size),
              let table = block.u32(0x88), let length = block.u32(0x8C), length == size * size * size * 12,
              let entries = block.slice(table, length) else { return nil }
        func vector(_ offset: Int, in bytes: [UInt8]) -> SIMD3<Float>? {
            guard let x = bytes.f32(offset), let y = bytes.f32(offset + 4), let z = bytes.f32(offset + 8),
                  abs(x) <= 1000, abs(y) <= 1000, abs(z) <= 1000 else { return nil }
            return SIMD3(x, y, z)
        }
        var values: [SIMD3<Float>] = []
        values.reserveCapacity(size * size * size)
        for offset in stride(from: 0, to: length, by: 12) {
            // Red changes fastest, as in a `.cube` file.
            guard let value = vector(offset, in: entries) else { return nil }
            values.append(value)
        }
        guard let low = vector(0x90, in: block), let high = vector(0x9C, in: block) else { return nil }
        let stored = block.slice(0x100, min(256, table - 0x100)).flatMap(\.nulTerminatedText)
        name = stored.flatMap(Self.fileName).map(Self.withoutExtension) ?? "Camera Look"
        dimension = size
        fileData = CubeFile.data(title: name, dimension: size, values: values, low: low, high: high)
        guard let cube = try? Cube(text: String(decoding: fileData, as: UTF8.self), name: name) else { return nil }
        self.cube = cube
    }

    /// The offset after a BER length and its value.
    private static func berLength(in bytes: [UInt8], at offset: Int) -> (start: Int, length: Int)? {
        guard offset >= 0, offset < bytes.count else { return nil }
        let first = Int(bytes[offset])
        if first < 0x80 { return (offset + 1, first) }
        let count = first & 0x7F
        guard (1...4).contains(count), let length = bytes.sonyInteger(at: offset + 1, bytes: count) else { return nil }
        return (offset + 1 + count, Int(length))
    }

    /// The last path component of an untrusted name, without control characters, or nil when nothing is left.
    static func fileName(_ raw: String) -> String? {
        let last = raw.split(whereSeparator: { "/\\:".contains($0) }).last.map(String.init) ?? ""
        let clean = String(String.UnicodeScalarView(last.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }))
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return clean.isEmpty ? nil : String(clean.prefix(120))
    }

    private static func withoutExtension(_ name: String) -> String {
        name.lowercased().hasSuffix(".cube") && name.count > 5 ? String(name.dropLast(5)) : name
    }
}
