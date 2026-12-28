import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import LuttyCore
import Testing
import UniformTypeIdentifiers

/// An opaque sRGB picture whose pixels come from `pixel(column, row)`, with row 0 at the top.
public func makePicture(width: Int, height: Int, pixel: (Int, Int) -> (UInt8, UInt8, UInt8)) throws -> CGImage {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let offset = (y * width + x) * 4
            (bytes[offset], bytes[offset + 1], bytes[offset + 2]) = pixel(x, y)
        }
    }
    let provider = try #require(CGDataProvider(data: Data(bytes) as CFData))
    return try #require(CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
        space: GradeEngine.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
}

/// Writes a picture in the format its file extension names.
public func writePicture(_ image: CGImage, to url: URL, properties: [CFString: Any] = [:]) throws {
    let type = try #require(UTType(filenameExtension: url.pathExtension))
    let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, properties as CFDictionary)
    try #require(CGImageDestinationFinalize(writer))
}

/// What a camera writes into a photo: when, with which camera, and where.
public func cameraTags() -> [CFString: Any] {
    [
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2026:05:12 10:30:00"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "LuttyCam", kCGImagePropertyTIFFModel: "Lutty M1"],
        kCGImagePropertyGPSDictionary: [
            kCGImagePropertyGPSLatitude: 37.7749, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 122.4194, kCGImagePropertyGPSLongitudeRef: "W",
        ],
    ]
}

public func imageProperties(of url: URL) throws -> [String: Any] {
    let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
}

/// Copies a movie without re-encoding it, adding the place it was filmed as a phone does.
public func copyMovie(_ source: URL, to destination: URL, addingLocation location: String) async throws {
    let session = try #require(AVAssetExportSession(asset: AVURLAsset(url: source), presetName: AVAssetExportPresetPassthrough))
    let item = AVMutableMetadataItem()
    item.identifier = .quickTimeMetadataLocationISO6709
    item.value = location as NSString
    item.dataType = kCMMetadataBaseDataType_UTF8 as String
    session.metadata = [item]
    session.outputURL = destination
    session.outputFileType = .mov
    await session.export()
    guard session.status == .completed else { throw session.error ?? LuttyError.message("Could not add a location.") }
}

/// Whether a movie says where it was filmed, in any of the forms movie files use.
public func movieHasLocation(_ url: URL) async throws -> Bool {
    let items = try await AVURLAsset(url: url).load(.metadata)
    return items.contains { item in
        item.commonKey == .commonKeyLocation || [
            .commonIdentifierLocation, .quickTimeMetadataLocationISO6709, .quickTimeUserDataLocationISO6709,
            .identifier3GPUserDataLocation,
        ].contains(item.identifier)
    }
}

/// The presentation time of every decoded frame, in order.
public func frameTimes(of asset: AVAsset) async throws -> [CMTime] {
    let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
    let reader = try AVAssetReader(asset: asset)
    let frames = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
    ])
    frames.alwaysCopiesSampleData = false
    reader.add(frames)
    try #require(reader.startReading())
    let samples = VideoSampleReader(reader: reader, output: frames)
    defer { samples.stop() }
    var times: [CMTime] = []
    while let sample = try await samples.next()?.value {
        if sample.imageBuffer != nil { times.append(sample.presentationTimeStamp) }
    }
    return times
}
