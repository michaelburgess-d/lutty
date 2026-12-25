import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import LuttyCollection
import LuttyCore
import LuttyFoundation
import UniformTypeIdentifiers

public extension CollectionPageSize {
    /// Short side, then long side, in points.
    var size: CGSize {
        switch self {
        case .a4: CGSize(width: 595.28, height: 841.89)
        case .a5: CGSize(width: 419.53, height: 595.28)
        case .letter: CGSize(width: 612, height: 792)
        case .square: CGSize(width: 595.28, height: 595.28)
        }
    }
}

public struct CollectionProofOptions: Equatable, Sendable {
    public typealias Page = CollectionPageSize

    public var page = Page.a4
    public var isPortrait = false
    /// Millimetres on every side.
    public var margin = CollectionPageStyle.defaultMargin
    /// Each page's number, file name and time, in the bottom margin.
    public var captioned = false
    public var credited = false
    public var skipsUnavailable = false
    /// Pictures to leave out, each with the reason it can’t be drawn.
    public var excluded: [UUID: String] = [:]

    public init() {}

    public init(pageStyle: CollectionPageStyle) {
        self.page = pageStyle.page
        self.isPortrait = pageStyle.isPortrait
        self.margin = pageStyle.margin
        self.captioned = pageStyle.captioned
        self.credited = pageStyle.credited
    }

    public static let margins = CollectionPageStyle.margins
    public static let lowResolutionPPI = 150

    public var pageSize: CGSize {
        isPortrait ? page.size : CGSize(width: page.size.height, height: page.size.width)
    }
}

/// One rendered preview page of a proof, drawn with the same geometry and drawing code as the PDF.
public struct CollectionProofPreviewPage: Sendable {
    public let image: CGImage
    /// Effective resolution in pixels per inch at the printed size.
    public let resolution: Int

    public var isLowResolution: Bool { resolution < CollectionProofOptions.lowResolutionPPI }
}

/// Shared page geometry and drawing for both the saved PDF and the on-screen page preview.
public struct CollectionProofPageLayout: Equatable, Sendable {
    public let page: CGRect
    public let picture: CGRect
    public let margin: CGFloat
    public let captioned: Bool

    public init(_ options: CollectionProofOptions) {
        let clampedMargin = min(CollectionProofOptions.margins.upperBound,
                                max(CollectionProofOptions.margins.lowerBound, options.margin))
        page = CGRect(origin: .zero, size: options.pageSize)
        margin = CGFloat(clampedMargin) * 72 / 25.4
        var area = page.insetBy(dx: margin, dy: margin)
        // A caption needs a line of its own when the margin is too narrow for one.
        if options.captioned, margin < 24 {
            area.origin.y += 24 - margin
            area.size.height -= 24 - margin
        }
        picture = area
        captioned = options.captioned
    }

    /// Where the whole picture sits on the page in points, and its effective pixels per inch.
    public func placement(for imageSize: CGSize) -> (rect: CGRect, resolution: Int) {
        guard imageSize.width > 0, imageSize.height > 0,
              picture.width > 0, picture.height > 0 else {
            return (CGRect(origin: picture.origin, size: .zero), 0)
        }
        let scale = min(picture.width / imageSize.width, picture.height / imageSize.height)
        let fitted = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let rect = CGRect(
            x: picture.midX - fitted.width / 2,
            y: picture.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height
        )
        return (rect, Int((72 / scale).rounded()))
    }

    /// Draws one proof page into a context whose coordinate space is page points.
    func draw(picture image: CGImage, in rect: CGRect, caption: String?, into context: CGContext) {
        context.saveGState()
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(page)
        context.interpolationQuality = .high
        if !rect.isEmpty {
            context.draw(image, in: rect)
        }
        if captioned, let caption {
            drawCaption(caption, into: context)
        }
        context.restoreGState()
    }

    /// Renders a reduced-resolution bitmap preview using the same layout and drawing code as the PDF.
    func renderPreview(_ image: CIImage, caption: String?, using engine: GradeEngine,
                       longEdge: Int) throws -> CollectionProofPreviewPage {
        let fitted = placement(for: image.extent.size)
        let pageLongEdge = max(page.width, page.height)
        guard pageLongEdge > 0 else {
            throw LuttyError.message("The proof page preview can’t be made.")
        }
        let scale = CGFloat(max(64, longEdge)) / pageLongEdge
        let pixelWidth = max(1, Int((page.width * scale).rounded()))
        let pixelHeight = max(1, Int((page.height * scale).rounded()))
        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: GradeEngine.sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw LuttyError.message("The proof page preview can’t be made.")
        }
        let picturePixels = max(fitted.rect.width, fitted.rect.height) * scale
        let bitmap = try engine.thumbnail(image, longEdge: max(1, Int(picturePixels.rounded(.up))))
        context.scaleBy(x: CGFloat(pixelWidth) / page.width, y: CGFloat(pixelHeight) / page.height)
        draw(picture: bitmap, in: fitted.rect, caption: caption, into: context)
        guard let rendered = context.makeImage() else {
            throw LuttyError.message("The proof page preview can’t be made.")
        }
        return CollectionProofPreviewPage(image: rendered, resolution: fitted.resolution)
    }

    private func drawCaption(_ caption: String, into context: CGContext) {
        let attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 8, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.35, alpha: 1),
        ] as [NSAttributedString.Key: Any]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attributes))
        let more = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let width = max(0, page.width - 2 * max(margin, 12))
        let shown = CTLineCreateTruncatedLine(line, width, .middle, more) ?? line
        context.textMatrix = .identity
        context.textPosition = CGPoint(
            x: page.midX - CTLineGetTypographicBounds(shown, nil, nil, nil) / 2,
            y: max(10, margin / 2 - 3)
        )
        CTLineDraw(shown, context)
    }
}

/// The pages a proof has, or would have.
public struct CollectionProofResult: Codable, Equatable, Sendable {
    public struct Page: Codable, Equatable, Sendable {
        /// Its place in the collection, from 1.
        public var position: Int
        public var source: String
        public var seconds: Double?
        /// Pixels per inch at the printed size. Nil until it is drawn.
        public var resolution: Int?
    }

    public var pages: [Page]
    public var omitted: [CollectionExport.Omission]
    /// Positions of pictures printed at fewer than 150 pixels per inch.
    public var lowResolution: [Int]
}

extension CollectionDelivery {
    /// Writes one PDF with a whole picture on each page, in order. It never replaces a file.
    public static func proof(_ collection: MediaCollection, using renderer: CollectionRenderer, to file: URL,
                             options: CollectionProofOptions = .init(), dryRun: Bool = false,
                             progress: (@Sendable (_ done: Int, _ total: Int) async -> Void)? = nil) async throws -> CollectionProofResult {
        guard file.pathExtension.lowercased() == "pdf" else { throw LuttyError.message("Give the proof a name ending in .pdf.") }
        guard CollectionProofOptions.margins.contains(options.margin) else {
            throw LuttyError.message("Choose a margin from 0 to 50 mm.")
        }
        var export = CollectionExportOptions()
        export.skipsUnavailable = options.skipsUnavailable
        export.excluded = options.excluded
        let planned = try plan(collection, options: export)
        guard !planned.pictures.isEmpty else { throw LuttyError.message("\(collection.name) has no pictures to print.") }
        guard !exists(file) else { throw LuttyError.message("\(file.lastPathComponent) is already there. Choose another name.") }
        var result = CollectionProofResult(
            pages: planned.pictures.map { .init(position: $0.position, source: $0.source, seconds: $0.seconds) },
            omitted: planned.omitted, lowResolution: [])
        if dryRun { return result }

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = try ExportStaging(beside: file)
        defer { staging.finish() }
        let staged = staging.url.appendingPathComponent("proof.pdf")
        try staging.requireUnused(staged)
        let pages = try ProofPages(options, at: staged)
        let placements = Dictionary(uniqueKeysWithValues: collection.placements.map { ($0.id, $0) })
        for (index, picture) in planned.pictures.enumerated() {
            try Task.checkCancellation()
            guard let placement = placements[picture.id] else { continue }
            let image = try await draw(placement, at: picture.position, in: collection, using: renderer, credited: options.credited)
            let resolution = try autoreleasepool { try pages.add(image, caption: options.captioned ? label(picture) : nil) }
            result.pages[index].resolution = resolution
            if resolution < CollectionProofOptions.lowResolutionPPI { result.lowResolution.append(picture.position) }
            await progress?(index + 1, planned.pictures.count)
        }
        pages.finish()
        // A full disk stops the PDF writer without an error, so read it back.
        guard CGPDFDocument(staged as CFURL)?.numberOfPages == planned.pictures.count else {
            throw LuttyError.message("The PDF can’t be saved. Check that the disk has space.")
        }
        try staging.recordWritten(staged)
        try requireUnchanged(collection, pictures: planned.pictures, credited: options.credited)
        try Task.checkCancellation()
        let verified = try staging.verifiedFile(staged)
        _ = try ExportPublication.publish(staged, expected: verified.identity, to: file)
        return result
    }

    /// Renders one proof page at reduced resolution using the same geometry, picture rendering and
    /// caption drawing as `proof(_:using:to:options:dryRun:progress:)`.
    public static func proofPreview(
        _ placement: CollectionPlacement,
        at position: Int,
        in collection: MediaCollection,
        using renderer: CollectionRenderer,
        options: CollectionProofOptions,
        longEdge: Int = 1100
    ) async throws -> CollectionProofPreviewPage {
        guard CollectionProofOptions.margins.contains(options.margin) else {
            throw LuttyError.message("Choose a margin from 0 to 50 mm.")
        }
        guard let source = collection.source(of: placement) else {
            throw LuttyError.message("That picture’s file is not in \(collection.name).")
        }
        let image = try await draw(placement, at: position, in: collection, using: renderer, credited: options.credited)
        try Task.checkCancellation()
        let captionText = options.captioned
            ? caption(position: position, source: source.name, seconds: placement.frame?.seconds)
            : nil
        let layout = CollectionProofPageLayout(options)
        let engine = GradeEngine(context: SharedCIContexts.working)
        return try autoreleasepool {
            try layout.renderPreview(image, caption: captionText, using: engine, longEdge: longEdge)
        }
    }
}

private final class ProofPages {
    private static let resolution: CGFloat = 300

    private let context: CGContext
    private let engine = GradeEngine(context: SharedCIContexts.working)
    private let layout: CollectionProofPageLayout

    init(_ options: CollectionProofOptions, at file: URL) throws {
        layout = CollectionProofPageLayout(options)
        var box = layout.page
        guard let context = CGContext(file as CFURL, mediaBox: &box, nil) else {
            throw LuttyError.message("The PDF can’t be made.")
        }
        self.context = context
    }

    /// Draws the whole picture as large as the margins allow, and returns its pixels per inch.
    func add(_ image: CIImage, caption: String?) throws -> Int {
        let fitted = layout.placement(for: image.extent.size)
        let pixels = max(fitted.rect.width, fitted.rect.height) / 72 * Self.resolution
        let jpeg = try jpeg(engine.thumbnail(image, longEdge: max(1, Int(pixels.rounded(.up)))))
        context.beginPDFPage(nil)
        layout.draw(picture: jpeg, in: fitted.rect, caption: caption, into: context)
        context.endPDFPage()
        return fitted.resolution
    }

    func finish() {
        context.closePDF()
    }

    /// The PDF keeps a JPEG as it is. Any other image is stored uncompressed, which makes a book gigabytes.
    private func jpeg(_ image: CGImage) throws -> CGImage {
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw LuttyError.message("A picture can’t be added to the PDF.")
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: encoded),
              let result = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw LuttyError.message("A picture can’t be added to the PDF.")
        }
        return result
    }
}
