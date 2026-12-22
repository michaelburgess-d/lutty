import Foundation

/// A focus, face or tracking box drawn over live view. Positions and sizes are fractions of the picture,
/// with the origin at the top left.
public struct LiveViewBox: Equatable, Sendable {
    public var kind: UInt16
    public var isFocused: Bool
    public var centreX: Double
    public var centreY: Double
    public var width: Double
    public var height: Double

    public init(kind: UInt16 = 1, isFocused: Bool = false, centreX: Double, centreY: Double,
                width: Double, height: Double) {
        self.kind = kind
        self.isFocused = isFocused
        self.centreX = centreX
        self.centreY = centreY
        self.width = width
        self.height = height
    }
}

/// The camera's level reading, in the camera's own units, which Sony does not document.
public struct LiveViewLevel: Equatable, Sendable {
    public var x: Int
    public var y: Int
}

public struct LiveViewFrame: Equatable, Sendable {
    public var jpeg: Data
    public var focusBoxes: [LiveViewBox]
    public var faceBoxes: [LiveViewBox]
    public var trackingBoxes: [LiveViewBox]
    public var level: LiveViewLevel?
    /// Counts frames received in this session. A gap means the consumer skipped stale frames.
    public var number = 0

    public init(jpeg: Data, focusBoxes: [LiveViewBox] = [], faceBoxes: [LiveViewBox] = [],
                trackingBoxes: [LiveViewBox] = [], level: LiveViewLevel? = nil) {
        self.jpeg = jpeg
        self.focusBoxes = focusBoxes
        self.faceBoxes = faceBoxes
        self.trackingBoxes = trackingBoxes
        self.level = level
    }

    private static let groupHeader = 16
    private static let boxSize = 24
    private static let gridX: UInt32 = 655_360
    private static let gridY: UInt32 = 491_520

    /// Decodes one 0x1009 reply on the live view handle. Damaged overlay data loses the overlay, not the picture.
    public init(_ data: Data) throws {
        var reader = PTPReader(data)
        let imageOffset = Int(try reader.u32()), imageSize = Int(try reader.u32())
        let focalOffset = Int(try reader.u32()), focalSize = Int(try reader.u32())
        try reader.seek(imageOffset)
        let image = Data(try reader.take(imageSize))
        guard image.starts(with: [0xFF, 0xD8]) else {
            throw PTPDecodingError.malformed("A live view frame holds no JPEG.")
        }
        // The camera pads the JPEG to 128 bytes, which some decoders reject.
        let end = image.range(of: Data([0xFF, 0xD9]), options: .backwards)?.upperBound ?? image.endIndex
        self.init(jpeg: Data(image[image.startIndex..<end]))

        guard focalSize > 0, (try? reader.seek(focalOffset)) != nil,
              let block = try? reader.take(focalSize),
              let overlay = try? Self.overlay(Data(block)) else { return }
        (level, focusBoxes, faceBoxes, trackingBoxes) = overlay
    }

    private static func overlay(_ data: Data) throws
        -> (LiveViewLevel?, [LiveViewBox], [LiveViewBox], [LiveViewBox]) {
        var reader = PTPReader(data)
        try reader.seek(16)
        let levelIsValid = try reader.u32() == 2
        try reader.skip(4)
        let x = Int(try reader.i32()), y = Int(try reader.i32())
        try reader.seek(48)
        let reserved = Int(try reader.u16())
        try reader.seek(56 + reserved * boxSize)
        return (levelIsValid ? LiveViewLevel(x: x, y: y) : nil,
                try boxes(from: &reader), try boxes(from: &reader), try boxes(from: &reader))
    }

    private static func boxes(from reader: inout PTPReader) throws -> [LiveViewBox] {
        let gridX = Double(try reader.u32()), gridY = Double(try reader.u32())
        let count = Int(try reader.u16())
        try reader.skip(6)
        guard count > 0 else { return [] }
        guard gridX > 0, gridY > 0 else { throw PTPDecodingError.malformed("A focus grid has no size.") }
        _ = try reader.count(count, minimumSize: boxSize)
        return try (0..<count).map { _ in
            let kind = try reader.u16(), state = try reader.u16()
            try reader.skip(4)
            let x = Double(try reader.u32()), y = Double(try reader.u32())
            // Height comes before width.
            let height = Double(try reader.u32()), width = Double(try reader.u32())
            return LiveViewBox(kind: kind, isFocused: state == 2, centreX: x / gridX, centreY: y / gridY,
                               width: width / gridX, height: height / gridY)
        }
    }

    var encoded: Data {
        var focal = PTPWriter()
        focal.put(UInt16(104))
        focal.zeros(14)
        focal.put(UInt32(level == nil ? 1 : 2))
        focal.zeros(4)
        focal.put(Int32(level?.x ?? 0))
        focal.put(Int32(level?.y ?? 0))
        focal.put(Int32(32_767))
        focal.zeros(20)
        for boxes in [focusBoxes, faceBoxes, trackingBoxes] {
            focal.put(Self.gridX)
            focal.put(Self.gridY)
            focal.put(UInt16(boxes.count))
            focal.zeros(6)
            for box in boxes {
                focal.put(box.kind)
                focal.put(UInt16(box.isFocused ? 2 : 1))
                focal.zeros(4)
                focal.put(UInt32(box.centreX * Double(Self.gridX)))
                focal.put(UInt32(box.centreY * Double(Self.gridY)))
                focal.put(UInt32(box.height * Double(Self.gridY)))
                focal.put(UInt32(box.width * Double(Self.gridX)))
            }
        }
        focal.zeros(512 - focal.data.count)
        let padding = (128 - jpeg.count % 128) % 128
        var writer = PTPWriter()
        writer.put(UInt32(16 + focal.data.count))
        writer.put(UInt32(jpeg.count + padding))
        writer.put(UInt32(16))
        writer.put(UInt32(focal.data.count))
        writer.put(focal.data)
        writer.put(jpeg)
        writer.zeros(padding)
        return writer.data
    }
}
