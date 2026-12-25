import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import LuttyCollection
import LuttyCore
import LuttyFoundation
import UniformTypeIdentifiers

public struct CollectionProofOptions: Equatable, Sendable {
    public enum Page: String, CaseIterable, Sendable {
        case a4, a5, letter, square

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

    public var page = Page.a4
    public var isPortrait = false
    /// Millimetres on every side.
    public var margin = 15.0
    /// Each page's number, file name and time, in the bottom margin.
    public var captioned = false
    public var credited = false
    public var skipsUnavailable = false
    /// Pictures to leave out, each with the reason it can’t be drawn.
    public var excluded: [UUID: String] = [:]

    public init() {}

    public static let margins = 0.0...50.0

    var pageSize: CGSize {
        isPortrait ? page.size : CGSize(width: page.size.height, height: page.size.width)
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
            if resolution < 150 { result.lowResolution.append(picture.position) }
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
}

private final class ProofPages {
    private static let resolution: CGFloat = 300

    private let context: CGContext
    private let engine = GradeEngine(context: SharedCIContexts.working)
    private let page: CGRect
    private let picture: CGRect
    private let margin: CGFloat

    init(_ options: CollectionProofOptions, at file: URL) throws {
        page = CGRect(origin: .zero, size: options.pageSize)
        margin = CGFloat(options.margin) * 72 / 25.4
        var area = page.insetBy(dx: margin, dy: margin)
        // A caption needs a line of its own when the margin is too narrow for one.
        if options.captioned, margin < 24 {
            area.origin.y += 24 - margin
            area.size.height -= 24 - margin
        }
        picture = area
        var box = page
        guard let context = CGContext(file as CFURL, mediaBox: &box, nil) else {
            throw LuttyError.message("The PDF can’t be made.")
        }
        self.context = context
    }

    /// Draws the whole picture as large as the margins allow, and returns its pixels per inch.
    func add(_ image: CIImage, caption: String?) throws -> Int {
        let size = image.extent.size
        let scale = min(picture.width / size.width, picture.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        let pixels = max(fitted.width, fitted.height) / 72 * Self.resolution
        let jpeg = try jpeg(engine.thumbnail(image, longEdge: Int(pixels.rounded(.up))))
        context.beginPDFPage(nil)
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(page)
        context.interpolationQuality = .high
        context.draw(jpeg, in: CGRect(x: picture.midX - fitted.width / 2, y: picture.midY - fitted.height / 2,
                                      width: fitted.width, height: fitted.height))
        if let caption { draw(caption) }
        context.endPDFPage()
        return Int((72 / scale).rounded())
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

    private func draw(_ caption: String) {
        let attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, 8, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.35, alpha: 1),
        ] as [NSAttributedString.Key: Any]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attributes))
        let more = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let width = page.width - 2 * max(margin, 12)
        let shown = CTLineCreateTruncatedLine(line, width, .middle, more) ?? line
        context.textPosition = CGPoint(x: page.midX - CTLineGetTypographicBounds(shown, nil, nil, nil) / 2, y: max(10, margin / 2 - 3))
        CTLineDraw(shown, context)
    }
}
