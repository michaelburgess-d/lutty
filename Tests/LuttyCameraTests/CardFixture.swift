import CoreGraphics
import Foundation
import ImageIO
@testable import LuttyCamera
import UniformTypeIdentifiers

/// A small card in a temporary folder, with files laid out as the A7C II writes them.
struct CardFixture {
    let root: URL
    var dcim: URL { root.appending(path: "DCIM/100MSDCF") }
    var clips: URL { root.appending(path: "PRIVATE/M4ROOT/CLIP") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "lutty-card-\(UUID().uuidString)", directoryHint: .isDirectory)
        for folder in [dcim, clips, root.appending(path: "PRIVATE/M4ROOT/SUB"), root.appending(path: "PRIVATE/M4ROOT/THMBNL")] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    /// Every file on the card with its bytes.
    func contents() throws -> [String: Data] {
        var files: [String: Data] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            var isFolder: ObjCBool = false
            let url = root.appending(path: path)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            files[path] = try Data(contentsOf: url)
        }
        return files
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    enum Stars { case element(Int), attribute(Int) }

    /// `time` is Exif text, such as `2026:12:22 10:43:37`. The file's date follows it unless `modified` is given.
    @discardableResult
    func jpeg(_ name: String, _ time: String?, fraction: String = "250", stars: Stars? = nil,
              in folder: URL? = nil, modified: Date? = nil) throws -> URL {
        var data = Self.picture(width: 96, height: 64)
        var blocks = Data()
        if let time { blocks += Self.block(0xE1, Data("Exif\0\0".utf8) + Self.tiff(time: time, fraction: fraction)) }
        if let stars { blocks += Self.block(0xE1, Data("http://ns.adobe.com/xap/1.0/\0".utf8) + Self.xmp(stars)) }
        let preview = Self.picture(width: 48, height: 32)
        // The list's offsets count from its TIFF start, 8 bytes into the block.
        let length = 4 + 4 + 8 + 2 + 12 + 4 + 32
        let base = 2 + blocks.count + 8, end = 2 + blocks.count + length + (data.count - 2)
        var list = Self.little(0x2A4949, 4) + Self.little(8, 4) + Self.little(1, 2)
        list += Self.little(0xB002, 2) + Self.little(7, 2) + Self.little(32, 4) + Self.little(26, 4) + Self.little(0, 4)
        list += Self.little(0, 4) + Self.little(end, 4) + Self.little(0, 8)
        list += Self.little(0, 4) + Self.little(preview.count, 4) + Self.little(end - base, 4) + Self.little(0, 4)
        blocks += Self.block(0xE2, Data("MPF\0".utf8) + list)
        data += preview
        data = data.prefix(2) + blocks + data.dropFirst(2)
        return try write(data, name, folder ?? dcim, modified ?? time.flatMap(Self.date))
    }

    /// A RAW as far as Lutty reads one by itself: the first directory, its Exif part, a rating and a preview.
    @discardableResult
    func raw(_ name: String, _ time: String, stars: Stars? = nil) throws -> URL {
        let data = Self.tiff(time: time, fraction: "250", xmp: stars.map(Self.xmp), preview: Self.picture(width: 48, height: 32))
        return try write(data + Data(count: 5_000), name, dcim, Self.date(time))
    }

    @discardableResult
    func clip(_ name: String, _ time: String, isSLog3: Bool = false, isMarked: Bool = false, hasSidecar: Bool = true) throws -> URL {
        let xml = Self.clipXML(time, isSLog3: isSLog3, isMarked: isMarked)
        if hasSidecar { try write(Data(xml.utf8), "\((name as NSString).deletingPathExtension)M01.XML", clips, nil) }
        return try write(Data(count: 90_000) + Data(xml.utf8) + Data(count: 300), name, clips, Self.date(time.replacingOccurrences(of: "-", with: ":").replacingOccurrences(of: "T", with: " ")))
    }

    static func clipXML(_ time: String, isSLog3: Bool, isMarked: Bool) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?><NonRealTimeMeta><CreationDate value="\(time)+00:00"/>
        <Group name="CameraUnitMetadataSet"><Item name="CaptureGammaEquation" value="\(isSLog3 ? "s-log3-cine" : "rec709-xvycc")"/></Group>
        <KlvPacket key="060E2B34" frameCount="0" lengthValue="\(isMarked ? "0B5F53686F744D61726B31" : "095F5265635374617274")" status="spot"/></NonRealTimeMeta>
        """
    }

    @discardableResult
    func write(_ data: Data, _ name: String, _ folder: URL, _ modified: Date?) throws -> URL {
        let url = folder.appending(path: name)
        try data.write(to: url)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    static func date(_ time: String) -> Date? {
        CameraClock(wallTime: time).map { Date(timeIntervalSince1970: Double($0.milliseconds) / 1000) }
    }

    static func picture(width: Int, height: Int) -> Data {
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for x in 0..<width {
            for y in stride(from: 0, to: height, by: 4) {
                context.setFillColor(red: Double(x) / Double(width), green: Double((x * 7 + y * 13) % 32) / 32, blue: 0.4, alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 1, height: 4))
            }
        }
        let data = NSMutableData()
        let writer = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        CGImageDestinationFinalize(writer)
        return data as Data
    }

    private static func xmp(_ stars: Stars) -> Data {
        let rating = switch stars {
        case .element(let count): "><xmp:Rating>\(count)</xmp:Rating></rdf:Description>"
        case .attribute(let count): " xmp:Rating=\"\(count)\"/>"
        }
        return Data(("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
            + "<rdf:Description rdf:about=\"\" xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\"\(rating)</rdf:RDF></x:xmpmeta>").utf8)
    }

    private static func block(_ marker: UInt8, _ body: Data) -> Data {
        Data([0xFF, marker, UInt8((body.count + 2) >> 8), UInt8((body.count + 2) & 0xFF)]) + body
    }

    static func little(_ value: Int, _ bytes: Int) -> Data { Data((0..<bytes).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) }) }

    static func big(_ value: UInt64, _ bytes: Int) -> Data {
        Data((0..<bytes).reversed().map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
    }

    /// Tiny valid ISO BMFF box container with `ftyp`, `mdat`, `moov`/`mvhd` (UTC creation time + duration) and optional `covr` JPEG.
    static func mp4(createdUTC: Date?, durationSeconds: UInt32 = 10, cover: Data? = nil, quickTimeMeta: Bool = false,
                    version: UInt8 = 0, timescale: UInt32 = 1_000, rawDuration: UInt64? = nil,
                    extendedMoov: Bool = false) -> Data {
        func box(_ type: String, _ payload: Data, extended: Bool = false) -> Data {
            if extended {
                return big(1, 4) + Data(type.utf8) + big(UInt64(16 + payload.count), 8) + payload
            }
            return big(UInt64(8 + payload.count), 4) + Data(type.utf8) + payload
        }
        let ftyp = box("ftyp", Data("isom".utf8) + big(0, 4) + Data("isommp41".utf8))
        let mdat = box("mdat", Data(repeating: 0, count: 64))
        var moovPayload = Data()
        if let createdUTC {
            let mp4Time = UInt64(max(0, Int64(createdUTC.timeIntervalSince1970))) + MP4Header.macEpochOffset
            let duration = rawDuration ?? (UInt64(durationSeconds) * UInt64(timescale))
            var mvhd = Data([version, 0, 0, 0])
            if version == 1 {
                mvhd += big(mp4Time, 8) // creation_time (UTC)
                mvhd += big(mp4Time, 8) // modification_time
                mvhd += big(UInt64(timescale), 4) // timescale
                mvhd += big(duration, 8) // duration
            } else {
                mvhd += big(mp4Time, 4) // creation_time (UTC)
                mvhd += big(mp4Time, 4) // modification_time
                mvhd += big(UInt64(timescale), 4) // timescale
                mvhd += big(duration, 4) // duration
            }
            mvhd += Data(count: 80) // rest of mvhd
            moovPayload += box("mvhd", mvhd)
        }
        if let cover {
            let dataBox = box("data", big(13, 4) + big(0, 4) + cover)
            let covrBox = box("covr", dataBox)
            let ilstBox = box("ilst", covrBox)
            let metaPayload = (quickTimeMeta ? Data() : Data([0, 0, 0, 0])) + ilstBox
            let metaBox = box("meta", metaPayload)
            moovPayload += box("udta", metaBox)
        }
        return ftyp + mdat + box("moov", moovPayload, extended: extendedMoov)
    }

    private static func tiff(time: String, fraction: String, xmp: Data? = nil, preview: Data? = nil) -> Data {
        let count = 2 + (xmp == nil ? 0 : 1) + (preview == nil ? 0 : 2)
        let exif = 8 + 2 + count * 12 + 4, texts = exif + 2 + 2 * 12 + 4
        let packet = texts + 20 + 4, picture = packet + (xmp?.count ?? 0)
        func entry(_ tag: Int, _ type: Int, _ count: Int, _ value: Int) -> Data { little(tag, 2) + little(type, 2) + little(count, 4) + little(value, 4) }
        var data = little(0x2A4949, 4) + little(8, 4) + little(count, 2) + entry(0x112, 3, 1, 1)
        if let preview { data += entry(0x201, 4, 1, picture) + entry(0x202, 4, 1, preview.count) }
        if let xmp { data += entry(700, 1, xmp.count, packet) }
        data += entry(0x8769, 4, 1, exif) + little(0, 4)
        data += little(2, 2) + entry(0x9003, 2, 20, texts) + entry(0x9291, 2, 4, 0).dropLast(4) + Data((fraction + "\0").utf8.prefix(4)) + little(0, 4)
        data += Data((time + "\0").utf8) + Data(count: 4) + (xmp ?? Data()) + (preview ?? Data())
        return data
    }
}

/// The last list a roll reports.
func all(_ roll: any CameraRoll) async throws -> [RollItem] {
    var last: [RollItem]?
    for try await items in roll.items() { last = items }
    return last ?? []
}
