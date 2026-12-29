#if os(macOS)
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension SceneReview {
    public func save(to output: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Self.publish(encoder.encode(self), to: output)
    }

    /// Only newly rendered pixels, in selection order. No source paths, IDs, EXIF or review notes.
    public static func handoff(_ session: SpatialSession, selected: [UUID], consent: Bool,
                               displayedPreview: CGImage? = nil, to output: URL) async throws {
        guard consent, displayedPreview == nil || selected.count == 1,
              (1...16).contains(selected.count), Set(selected).count == selected.count else {
            throw ProjectError.ioFailed("Choose 1–16 distinct views and confirm consent to export visible content.")
        }
        var previews = [Data]()
        for id in selected {
            try Task.checkCancellation()
            let matches = session.views.filter { $0.id == id }
            guard matches.count == 1, let view = matches.first, view.included else {
                throw ProjectError.ioFailed("Choose only included views from this session.")
            }
            previews.append(try autoreleasepool {
                guard let source = displayedPreview ?? image(view),
                      let context = CGContext(data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
                    throw ProjectError.ioFailed("Relink the selected originals before exporting.")
                }
                context.draw(source, in: CGRect(x: 0, y: 0, width: source.width, height: source.height))
                let data = NSMutableData()
                guard let image = context.makeImage(),
                      let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                CGImageDestinationAddImage(destination, image, nil)
                guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
                return data as Data
            })
        }
        try publish(JSONEncoder().encode(["jpegBase64": previews]), to: output)
    }

    private static func publish(_ data: Data, to output: URL) throws {
        guard output.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        let temporary = output.deletingLastPathComponent().appendingPathComponent(".review-\(UUID())")
        try Task.checkCancellation()
        try data.write(to: temporary, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard renamex_np(temporary.path, output.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
#endif
