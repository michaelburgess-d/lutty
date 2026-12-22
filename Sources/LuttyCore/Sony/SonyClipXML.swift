import Foundation

/// Sony's `NonRealTimeMeta` document, embedded in the clip or beside it as `C0001M01.XML`. The serial number and the
/// clip's UMID identify the camera, so they are never kept.
struct SonyClipXML: Equatable {
    struct Mark: Equatable {
        let frame: Int
        let text: String
    }

    static let maximumLength = 1 << 20
    private static let maximumMarks = 10_000

    private(set) var frames: Int?
    private(set) var captureRate: Double?
    private(set) var formatRate: Double?
    private(set) var manufacturer: String?
    private(set) var model: String?
    private(set) var lens: String?
    private(set) var recordingMode: String?
    private(set) var gamma: String?
    private(set) var gamut: String?
    private(set) var lookFile: String?
    /// True when the camera recorded this kind of data, keyed by Sony's name for it.
    private(set) var recorded: [String: Bool] = [:]
    private(set) var marks: [Mark] = []

    var colour: SonyColourTag? {
        guard let gamma, let gamut else { return nil }
        return SonyColourTag(gamma: gamma, gamut: gamut)
    }

    /// Nil for anything but a complete document of this kind. A document type or entity is refused outright.
    init?(_ bytes: [UInt8]) {
        guard bytes.count <= Self.maximumLength else { return nil }
        let data = Data(bytes)
        guard let end = data.range(of: Data("</NonRealTimeMeta>".utf8))?.upperBound,
              data.range(of: Data("<!DOCTYPE".utf8)) == nil, data.range(of: Data("<!ENTITY".utf8)) == nil else { return nil }
        let reader = Reader()
        let parser = XMLParser(data: data[..<end])
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        guard parser.parse(), reader.isClipDocument else { return nil }
        self = reader.result
    }

    private init() {}

    /// `59.94p` is 60000/1001 exactly. Sony writes the rounded number.
    static func rate(_ text: String) -> Double? {
        guard let value = Double(text.prefix { $0.isNumber || $0 == "." }), value > 0, value <= 1000 else { return nil }
        let whole = value.rounded(.up)
        return whole > value && abs(whole / 1.001 - value) < 0.006 ? whole / 1.001 : value
    }

    /// `lengthValue` is one length byte and then ASCII, in hexadecimal.
    private static func markText(_ hex: String) -> String? {
        guard hex.utf8.count.isMultiple(of: 2), hex.utf8.count <= 512 else { return nil }
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        guard let length = bytes.first, let text = bytes.slice(1, Int(length)) else { return nil }
        return text.nulTerminatedText
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var result = SonyClipXML()
        var isClipDocument = false
        private var depth = 0
        private var table: String?

        func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            depth += 1
            if depth == 1 { isClipDocument = element == "NonRealTimeMeta" }
            func text(_ key: String) -> String? {
                let value = attributes[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
                return value?.isEmpty == false ? value.map { String($0.prefix(256)) } : nil
            }
            switch element {
            case "Duration": result.frames = text("value").flatMap(Int.init).flatMap { $0 > 0 ? $0 : nil }
            case "VideoFrame":
                result.captureRate = text("captureFps").flatMap(SonyClipXML.rate)
                result.formatRate = text("formatFps").flatMap(SonyClipXML.rate)
            case "Device":
                result.manufacturer = text("manufacturer")
                result.model = text("modelName")
            case "Lens": result.lens = text("modelName")
            case "RecordingMode": result.recordingMode = text("type")
            case "Item":
                switch text("name") {
                case "CaptureGammaEquation": result.gamma = text("value")
                case "CaptureColorPrimaries": result.gamut = text("value")
                default: break
                }
            case "ChangeTable": table = text("name")
            case "Event":
                if let table, result.recorded[table] != true, result.recorded.count < 64 {
                    result.recorded[table] = text("status") == "start"
                }
            case "KlvPacket":
                if result.marks.count < SonyClipXML.maximumMarks, let frame = text("frameCount").flatMap(Int.init), frame >= 0,
                   let mark = text("lengthValue").flatMap(SonyClipXML.markText) {
                    result.marks.append(.init(frame: frame, text: mark))
                }
            case "RelatedTo": if text("rel") == "LUT" { result.lookFile = text("file") }
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
            depth -= 1
            if element == "ChangeTable" { table = nil }
        }
    }
}
