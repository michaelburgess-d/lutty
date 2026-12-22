import Foundation

/// One `rtmd` sample: what the camera recorded with one video frame. Values are looked up by tag number, never by
/// position, because the order changes between modes and firmware.
///
/// The camera's serial number is tag 8114. It is dropped here so nothing downstream can store or show it.
package struct SonyFrameMetadata: Sendable {
    package let tags: [UInt16: [UInt8]]

    private static let serialNumber: UInt16 = 0x8114

    /// `bytes` may be the start of a sample. An item that runs past the end is left out.
    init(_ bytes: [UInt8]) {
        var tags: [UInt16: [UInt8]] = [:]
        var offset = bytes.u16(0) == 0x1C ? 0x1C : bytes.count
        while let tag = bytes.u16(offset), tag != 0, tag != 0xFFFF {
            if tag == 0x060E {
                // A set: a 16-byte key, then a BER length in the long form 83 xx xx xx. Its items follow directly.
                guard bytes.count > offset + 16, bytes[offset + 16] & 0x80 != 0 else { break }
                offset += 17 + Int(bytes[offset + 16] & 0x7F)
                continue
            }
            guard let length = bytes.u16(offset + 2), let value = bytes.slice(offset + 4, length) else { break }
            // Every private set starts with its own e000 identifier, so the first occurrence wins.
            if tags[UInt16(tag)] == nil, tag != Int(Self.serialNumber) { tags[UInt16(tag)] = value }
            offset += 4 + length
        }
        self.tags = tags
    }

    package subscript(_ tag: UInt16) -> [UInt8]? { tags[tag] }

    private func u16(_ tag: UInt16) -> Int? { tags[tag]?.u16(0) }

    private func ratio(_ tag: UInt16) -> Double? {
        guard let value = tags[tag], let top = value.u32(0), let bottom = value.u32(4), top > 0, bottom > 0 else { return nil }
        return Double(top) / Double(bottom)
    }

    /// Lengths in metres: a signed decimal exponent in the top four bits and a 12-bit mantissa.
    private func metres(_ tag: UInt16) -> Double? {
        guard let raw = u16(tag), raw != 0, raw != 0xFFFF else { return nil }
        let exponent = raw >> 12 > 7 ? (raw >> 12) - 16 : raw >> 12
        return Double(raw & 0xFFF) * pow(10, Double(exponent))
    }

    package var aperture: Double? {
        guard let raw = u16(0x8000), raw > 0, raw < 0xFFFF else { return nil }
        return exp2(8 * (1 - Double(raw) / 65536))
    }

    package var focusDistanceMetres: Double? { metres(0x8001) }
    package var focalLengthMillimetres: Double? { metres(0x8005).map { $0 * 1000 } }
    package var equivalentFocalLengthMillimetres: Double? { metres(0x8004).map { $0 * 1000 } }
    package var shutterSeconds: Double? { ratio(0x8109) }
    package var captureRate: Double? { ratio(0x8106) }

    package var iso: Int? {
        // The 16-bit sensitivity saturates, so prefer the 32-bit copy.
        let value = tags[0x811E]?.u32(0) ?? u16(0x810B)
        return value.flatMap { $0 > 0 && $0 < 10_000_000 ? $0 : nil }
    }

    package var whiteBalanceKelvin: Int? { u16(0x810E).flatMap { (1000...50_000).contains($0) ? $0 : nil } }

    /// The frame carries gyro samples that can be scaled to an angular rate.
    package var hasGyro: Bool {
        guard let rate = tags[0xE435]?.u32(0), rate > 0, let scale = tags[0xE439]?.f32(0), scale.isFinite, scale > 0,
              let samples = tags[0xE43B]?.u32(0) else { return false }
        return samples > 0
    }

    /// The name of the monitoring look, without the `EMB1:` that marks one embedded in the clip.
    var lookFile: String? {
        guard let name = (tags[0xE113] ?? tags[0xE109])?.nulTerminatedText else { return nil }
        guard name.hasPrefix("EMB"), let colon = name.firstIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    /// The recorded curve and primaries, in the spelling of Sony's XML. An unknown label is given as its hex digits.
    var colour: SonyColourTag? {
        guard let gamma = Self.label(tags[0x3210], Self.gammas), let gamut = Self.label(tags[0x3219], Self.gamuts)
        else { return nil }
        return SonyColourTag(gamma: gamma, gamut: gamut)
    }

    private static let gammas = [
        "0E06040101010604": "s-log3", "0E06040101010605": "s-log3-cine", "0E06040101010508": "s-log2",
        "0401010101020000": "rec709",
    ]
    private static let gamuts = [
        "0E06040101030104": "s-gamut3", "0E06040101030105": "s-gamut3-cine", "0401010103030000": "rec709",
    ]

    /// Universal labels are compared after their eighth byte, which is a registry version.
    private static func label(_ value: [UInt8]?, _ names: [String: String]) -> String? {
        guard let value, value.count == 16, value.starts(with: [0x06, 0x0E, 0x2B, 0x34]) else { return nil }
        let digits = value[8...].map { String(format: "%02X", $0) }.joined()
        return names[digits] ?? digits
    }
}

package enum SonyFrameMetadataReader {
    /// Every tag the sample carries sits in its first few kilobytes, apart from the focus maps.
    package static let headerLength = 4096

    /// Calls `body` with each frame's metadata in order, holding one sample at a time, until it returns false. Frame
    /// `n` belongs to the `n`th video frame. Reads at most `prefix` bytes of each sample; pass `Int.max` for the
    /// focus maps. Returns false when the clip has no `rtmd` track. Runs on a reader queue, not the caller's actor.
    @discardableResult
    package static func forEachFrame(of clip: URL, prefix: Int = headerLength,
                                     _ body: @escaping @Sendable (Int, SonyFrameMetadata) throws -> Bool) async throws -> Bool {
        try await read(clip, prefix: prefix, body, on: MediaReaderQueue("sony.frames"))
    }

    private static func read(_ clip: URL, prefix: Int, _ body: (Int, SonyFrameMetadata) throws -> Bool,
                             on queue: isolated MediaReaderQueue) throws -> Bool {
        guard let source = try SonyByteSource.open(clip, limit: .max),
              let track = try SonyMP4(source)?.frameMetadataTrack() else { return false }
        try track.forEachRange { index, range in
            try Task.checkCancellation()
            guard let bytes = try source.prefix(of: range, count: min(prefix, maximumSample)) else { return false }
            return try body(index, SonyFrameMetadata(bytes))
        }
        return true
    }

    private static let maximumSample = 1 << 20
}

/// Capture curve and primaries as Sony names them.
struct SonyColourTag: Equatable {
    let gamma: String
    let gamut: String

    /// The log profile both names agree on. S-Log2, HLG, S-Cinetone and mixed pairs have none: a wrong gamut is a
    /// visible colour error, so only exact pairs count.
    var logProfile: InputProfile? {
        switch (gamma.lowercased(), gamut.lowercased()) {
        case ("s-log3-cine", "s-gamut3-cine"): .slog3Cine
        case ("s-log3", "s-gamut3"): .slog3Gamut3
        default: nil
        }
    }

    var title: String {
        if let logProfile { return logProfile.title }
        if gamma.lowercased() == "rec709", gamut.lowercased() == "rec709" { return "Rec.709" }
        return "\(gamma) / \(gamut)"
    }
}
