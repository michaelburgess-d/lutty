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
    public var layout: CollectionPageLayout = .single
    /// False fits the whole picture; true fills its space and crops around the focal point.
    public var fills = false
    /// Millimetres on every side.
    public var margin = CollectionPageStyle.defaultMargin
    /// Each picture's number, file name and time beneath it.
    public var captioned = false
    public var credited = false
    public var skipsUnavailable = false
    /// Pictures to leave out, each with the reason it can’t be drawn.
    public var excluded: [UUID: String] = [:]

    public init() {}

    public init(pageStyle: CollectionPageStyle) {
        self.page = pageStyle.page
        self.isPortrait = pageStyle.isPortrait
        self.layout = pageStyle.layout
        self.fills = pageStyle.fills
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

/// One ready picture entering proof pagination, keeping its 1-based position in the collection.
public struct CollectionProofPicture: Identifiable, Equatable, Sendable {
    /// 1-based position in `collection.placements` (matches captions and the CLI).
    public let position: Int
    public let placement: CollectionPlacement
    public let source: CollectionSource

    public var id: UUID { placement.id }

    public init(position: Int, placement: CollectionPlacement, source: CollectionSource) {
        self.position = position
        self.placement = placement
        self.source = source
    }
}

/// One picture's slot on a proof page, in Core Graphics page-point coordinates (bottom-left origin).
public struct CollectionProofSlot: Identifiable, Equatable, Sendable {
    /// 0-based slot index on its page.
    public let slotIndex: Int
    /// 1-based position in `collection.placements`.
    public let position: Int
    public let placement: CollectionPlacement
    public let source: CollectionSource
    /// Area where the picture is placed (excluding any caption band below it).
    public let rect: CGRect
    /// Caption band directly beneath `rect`, or nil when captions are off.
    public let captionRect: CGRect?

    public var id: UUID { placement.id }
}

/// One planned page of a proof, holding one or more slots in reading order.
public struct CollectionProofPage: Identifiable, Equatable, Sendable {
    /// 1-based page number in the PDF.
    public let pageNumber: Int
    public let bounds: CGRect
    /// Ordered slots on this page (never empty).
    public let slots: [CollectionProofSlot]

    public var id: Int { pageNumber }

    /// Normalized top-left coordinates (`0...1`) for placing interactive overlays in SwiftUI.
    public func normalizedTopLeftRect(for slot: CollectionProofSlot) -> CGRect {
        guard bounds.width > 0, bounds.height > 0 else { return .zero }
        return CGRect(
            x: slot.rect.minX / bounds.width,
            y: (bounds.height - slot.rect.maxY) / bounds.height,
            width: slot.rect.width / bounds.width,
            height: slot.rect.height / bounds.height
        )
    }
}

/// Carries which picture on a multi-slot page failed to render during preview generation.
public struct CollectionProofSlotError: LocalizedError, Sendable {
    public let placementID: UUID
    public let position: Int
    public let underlying: any Error

    public var errorDescription: String? {
        (underlying as? LocalizedError)?.errorDescription
    }
}

/// One rendered preview page of a proof, drawn with the same geometry and drawing code as the PDF.
public struct CollectionProofPreviewPage: Sendable {
    public struct SlotResolution: Equatable, Sendable {
        public let placementID: UUID
        /// 1-based position in `collection.placements`.
        public let position: Int
        /// Effective pixels per inch at the printed size, after any crop.
        public let resolution: Int

        public var isLowResolution: Bool { resolution < CollectionProofOptions.lowResolutionPPI }

        public init(placementID: UUID, position: Int, resolution: Int) {
            self.placementID = placementID
            self.position = position
            self.resolution = resolution
        }
    }

    public let image: CGImage
    /// Effective resolution in pixels per inch for each slot on this page, in slot order.
    public let slotResolutions: [SlotResolution]

    /// Lowest effective resolution among slots on this page.
    public var resolution: Int { slotResolutions.map(\.resolution).min() ?? 0 }
    public var isLowResolution: Bool { slotResolutions.contains(where: \.isLowResolution) }

    public func resolution(for placementID: UUID) -> Int? {
        slotResolutions.first { $0.placementID == placementID }?.resolution
    }
}

/// Single source of truth for proof page pagination, slot geometry, cropping and drawing.
/// Both the saved PDF, the on-screen page preview and low-resolution checks use this layout.
public struct CollectionProofPageLayout: Equatable, Sendable {
    private struct SlotTemplate: Equatable, Sendable {
        let rect: CGRect
        let captionRect: CGRect?
    }

    public let page: CGRect
    public let picture: CGRect
    public let margin: CGFloat
    public let layout: CollectionPageLayout
    public let fills: Bool
    public let captioned: Bool
    public let columns: Int
    public let rows: Int

    private let slotTemplates: [SlotTemplate]

    public var slotsPerPage: Int { slotTemplates.count }

    public init(_ options: CollectionProofOptions) {
        let clampedMargin = min(CollectionProofOptions.margins.upperBound,
                                max(CollectionProofOptions.margins.lowerBound, options.margin))
        let pageRect = CGRect(origin: .zero, size: options.pageSize)
        let marginPt = CGFloat(clampedMargin) * 72 / 25.4
        page = pageRect
        margin = marginPt
        layout = options.layout
        fills = options.fills
        captioned = options.captioned

        switch options.layout {
        case .single:
            columns = 1
            rows = 1
            var area = pageRect.insetBy(dx: marginPt, dy: marginPt)
            area.size.width = max(0, area.size.width)
            area.size.height = max(0, area.size.height)
            // A caption needs a line of its own when the margin is too narrow for one.
            if options.captioned, marginPt < 24 {
                let extra = 24 - marginPt
                area.origin.y += extra
                area.size.height = max(0, area.size.height - extra)
            }
            let capInset = max(marginPt, 12)
            let capRect: CGRect? = options.captioned
                ? CGRect(x: capInset, y: 0, width: max(0, pageRect.width - 2 * capInset), height: max(24, marginPt))
                : nil
            slotTemplates = [SlotTemplate(rect: area, captionRect: capRect)]
            picture = area

        case .pair:
            let sideBySide = pageRect.width >= pageRect.height
            columns = sideBySide ? 2 : 1
            rows = sideBySide ? 1 : 2
            let templates = Self.gridTemplates(
                page: pageRect,
                margin: marginPt,
                columns: columns,
                rows: rows,
                gutter: 12,
                captionBandHeight: options.captioned ? 16 : 0
            )
            slotTemplates = templates
            picture = templates.first?.rect ?? .zero

        case .contactSheet(let requestedColumns):
            let grid = Self.contactSheetGrid(columns: requestedColumns, pageSize: pageRect.size)
            columns = grid.columns
            rows = grid.rows
            let templates = Self.gridTemplates(
                page: pageRect,
                margin: marginPt,
                columns: columns,
                rows: rows,
                gutter: 8,
                captionBandHeight: options.captioned ? 13 : 0
            )
            slotTemplates = templates
            picture = templates.first?.rect ?? .zero
        }
    }

    public init(pageStyle: CollectionPageStyle) {
        self.init(CollectionProofOptions(pageStyle: pageStyle))
    }

    /// Columns and rows for a contact sheet, with rows worked out from the page's shape.
    public static func contactSheetGrid(columns: Int, pageSize: CGSize) -> (columns: Int, rows: Int) {
        let clamped = min(
            CollectionPageLayout.contactSheetColumns.upperBound,
            max(CollectionPageLayout.contactSheetColumns.lowerBound, columns)
        )
        guard pageSize.width > 0, pageSize.height > 0 else { return (clamped, clamped) }
        let rows = max(2, Int((CGFloat(clamped) * (pageSize.height / pageSize.width)).rounded()))
        return (clamped, rows)
    }

    /// Assigns ordered pictures to pages and slots without gaps; an odd last picture sits in the first slot.
    public func pages(for pictures: [CollectionProofPicture]) -> [CollectionProofPage] {
        guard !pictures.isEmpty, !slotTemplates.isEmpty else { return [] }
        let perPage = slotTemplates.count
        var result: [CollectionProofPage] = []
        result.reserveCapacity((pictures.count + perPage - 1) / perPage)
        var start = 0
        while start < pictures.count {
            let end = min(start + perPage, pictures.count)
            var slots: [CollectionProofSlot] = []
            slots.reserveCapacity(end - start)
            for offset in 0..<(end - start) {
                let pic = pictures[start + offset]
                let template = slotTemplates[offset]
                slots.append(CollectionProofSlot(
                    slotIndex: offset,
                    position: pic.position,
                    placement: pic.placement,
                    source: pic.source,
                    rect: template.rect,
                    captionRect: template.captionRect
                ))
            }
            result.append(CollectionProofPage(
                pageNumber: result.count + 1,
                bounds: page,
                slots: slots
            ))
            start = end
        }
        return result
    }

    /// Where a single picture sits in the first slot in points, and its effective pixels per inch.
    public func placement(for imageSize: CGSize) -> (rect: CGRect, resolution: Int) {
        slotPlacement(forCroppedSize: imageSize, in: picture)
    }

    /// Where a picture sits inside `slot.rect` in page points, and its effective pixels per inch.
    /// `imageSize` is the full-resolution pixel size after any Fill crop (and before any downscaling).
    public func slotPlacement(forCroppedSize imageSize: CGSize, in slot: CollectionProofSlot) -> (rect: CGRect, resolution: Int) {
        slotPlacement(forCroppedSize: imageSize, in: slot.rect)
    }

    private func slotPlacement(forCroppedSize imageSize: CGSize, in box: CGRect) -> (rect: CGRect, resolution: Int) {
        guard imageSize.width > 0, imageSize.height > 0,
              box.width > 0, box.height > 0 else {
            return (CGRect(origin: box.origin, size: .zero), 0)
        }
        if fills {
            let scale = max(box.width / imageSize.width, box.height / imageSize.height)
            return (box, Int((72 / scale).rounded()))
        }
        let scale = min(box.width / imageSize.width, box.height / imageSize.height)
        let fitted = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        let rect = CGRect(
            x: box.midX - fitted.width / 2,
            y: box.midY - fitted.height / 2,
            width: fitted.width,
            height: fitted.height
        )
        return (rect, Int((72 / scale).rounded()))
    }

    /// Crops `image` to `slotSize`'s aspect ratio around `focalPoint`, translated to origin `(0, 0)`.
    /// Returns both the cropped image and its exact unrounded pixel size for PPI calculation.
    public static func cropForFill(
        _ image: CIImage,
        slotSize: CGSize,
        focalPoint: CollectionFocalPoint
    ) -> (image: CIImage, fullSize: CGSize) {
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite,
              extent.width > 0, extent.height > 0,
              slotSize.width > 0, slotSize.height > 0 else {
            return (image, extent.size)
        }
        let scale = max(slotSize.width / extent.width, slotSize.height / extent.height)
        let cropWidth = min(extent.width, slotSize.width / scale)
        let cropHeight = min(extent.height, slotSize.height / scale)
        let fx = CGFloat(CollectionFocalPoint.clamp(focalPoint.x))
        let fy = CGFloat(CollectionFocalPoint.clamp(focalPoint.y))
        // Focal point uses top-left (0, 0) to bottom-right (1, 1); Core Image uses bottom-left origin.
        let cropX = extent.minX + fx * max(0, extent.width - cropWidth)
        let cropY = extent.minY + (1 - fy) * max(0, extent.height - cropHeight)
        let cropRect = CGRect(x: cropX, y: cropY, width: cropWidth, height: cropHeight).intersection(extent)
        guard !cropRect.isEmpty else { return (image, extent.size) }
        let shifted = image
            .cropped(to: cropRect)
            .transformed(by: CGAffineTransform(translationX: -cropRect.minX, y: -cropRect.minY))
        // Clamp edge pixels so rounding fractional bounds to integral pixels never introduces a transparent seam.
        let integralBox = CGRect(
            origin: .zero,
            size: CGSize(width: max(1, ceil(cropRect.width)), height: max(1, ceil(cropRect.height)))
        )
        let clean = shifted.clampedToExtent().cropped(to: integralBox)
        return (clean, cropRect.size)
    }

    /// Lazily scales `image` down so its longest edge does not exceed `maxLongEdge`. Never upscales.
    static func downscaleIfNeeded(_ image: CIImage, maxLongEdge: Int) -> CIImage {
        let extent = image.extent
        let longEdge = max(extent.width, extent.height)
        let limit = CGFloat(max(1, maxLongEdge))
        guard longEdge > limit, longEdge > 0 else { return image }
        let scale = limit / longEdge
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let box = CGRect(
            origin: .zero,
            size: CGSize(width: max(1, ceil(scaled.extent.width)), height: max(1, ceil(scaled.extent.height)))
        )
        return scaled
            .transformed(by: CGAffineTransform(translationX: -scaled.extent.minX, y: -scaled.extent.minY))
            .clampedToExtent()
            .cropped(to: box)
    }

    /// Fills the white page background.
    func drawPageBackground(into context: CGContext) {
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(page)
    }

    /// Draws one picture and optional slot caption into a context whose coordinate space is page points.
    func draw(picture image: CGImage, in rect: CGRect, slot: CollectionProofSlot, caption: String?, into context: CGContext) {
        context.saveGState()
        context.interpolationQuality = .high
        if !rect.isEmpty {
            context.draw(image, in: rect)
        }
        if captioned, let caption, let captionRect = slot.captionRect, captionRect.width > 1 {
            drawCaption(caption, in: captionRect, into: context)
        }
        context.restoreGState()
    }

    private func drawCaption(_ caption: String, in rect: CGRect, into context: CGContext) {
        let fontSize: CGFloat = switch layout {
        case .single, .pair: 8
        case .contactSheet(let cols): cols >= 5 ? 6.5 : 7
        }
        let attributes = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, fontSize, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.35, alpha: 1),
        ] as [NSAttributedString.Key: Any]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: caption, attributes: attributes))
        let more = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        let inset: CGFloat = layout == .single ? 0 : 2
        let width = max(0, rect.width - 2 * inset)
        let shown = CTLineCreateTruncatedLine(line, width, .middle, more) ?? line
        let lineWidth = CTLineGetTypographicBounds(shown, nil, nil, nil)
        let baselineY: CGFloat = switch layout {
        case .single:
            max(10, margin / 2 - 3)
        case .pair, .contactSheet:
            rect.minY + max(2, (rect.height - fontSize) / 2)
        }
        context.textMatrix = .identity
        context.textPosition = CGPoint(
            x: rect.midX - lineWidth / 2,
            y: baselineY
        )
        CTLineDraw(shown, context)
    }

    private static func gridTemplates(
        page: CGRect,
        margin: CGFloat,
        columns: Int,
        rows: Int,
        gutter: CGFloat,
        captionBandHeight: CGFloat
    ) -> [SlotTemplate] {
        let content = CGRect(
            x: margin,
            y: margin,
            width: max(0, page.width - 2 * margin),
            height: max(0, page.height - 2 * margin)
        )
        let totalGutterX = gutter * CGFloat(max(0, columns - 1))
        let totalGutterY = gutter * CGFloat(max(0, rows - 1))
        let cellWidth = max(0, (content.width - totalGutterX) / CGFloat(columns))
        let cellHeight = max(0, (content.height - totalGutterY) / CGFloat(rows))
        let captionHeight = captionBandHeight > 0 ? min(captionBandHeight, cellHeight * 0.35) : 0

        var templates: [SlotTemplate] = []
        templates.reserveCapacity(columns * rows)
        for row in 0..<rows {
            // Row 0 sits at the top of the page (largest Y in Core Graphics coordinates).
            let cellY = content.maxY - CGFloat(row + 1) * cellHeight - CGFloat(row) * gutter
            for col in 0..<columns {
                let cellX = content.minX + CGFloat(col) * (cellWidth + gutter)
                let pictureRect = CGRect(
                    x: cellX,
                    y: cellY + captionHeight,
                    width: cellWidth,
                    height: max(0, cellHeight - captionHeight)
                )
                let captionRect: CGRect? = captionHeight > 0
                    ? CGRect(x: cellX, y: cellY, width: cellWidth, height: captionHeight)
                    : nil
                templates.append(SlotTemplate(rect: pictureRect, captionRect: captionRect))
            }
        }
        return templates
    }
}

/// The pages a proof has, or would have.
public struct CollectionProofResult: Codable, Equatable, Sendable {
    public struct Picture: Codable, Equatable, Sendable {
        /// Its place in the collection, from 1.
        public var position: Int
        public var source: String
        public var seconds: Double?
        /// Pixels per inch at the printed size, after any crop. Nil until it is drawn.
        public var resolution: Int?

        public init(position: Int, source: String, seconds: Double? = nil, resolution: Int? = nil) {
            self.position = position
            self.source = source
            self.seconds = seconds
            self.resolution = resolution
        }
    }

    public struct Page: Codable, Equatable, Sendable {
        /// 1-based page number in the PDF.
        public var page: Int
        /// Ordered pictures on this page.
        public var pictures: [Picture]
        /// First picture's place in the collection, from 1 (kept for existing single-picture readers).
        public var position: Int
        /// First picture's file name (kept for existing single-picture readers).
        public var source: String
        /// First picture's frame time, if any (kept for existing single-picture readers).
        public var seconds: Double?
        /// Lowest pixels per inch among pictures on this page. Nil until drawn.
        public var resolution: Int?

        public init(page: Int, pictures: [Picture]) {
            self.page = page
            self.pictures = pictures
            self.position = pictures.first?.position ?? 0
            self.source = pictures.first?.source ?? ""
            self.seconds = pictures.first?.seconds
            self.resolution = pictures.compactMap(\.resolution).min()
        }
    }

    public struct LowResolutionDetail: Codable, Equatable, Sendable {
        /// 1-based page number in the PDF.
        public var page: Int
        /// 1-based position of the picture in the collection.
        public var picture: Int
        public var source: String
        public var resolution: Int

        public init(page: Int, picture: Int, source: String, resolution: Int) {
            self.page = page
            self.picture = picture
            self.source = source
            self.resolution = resolution
        }
    }

    public var pages: [Page]
    public var omitted: [CollectionExport.Omission]
    /// 1-based page numbers containing at least one picture printed at fewer than 150 pixels per inch.
    public var lowResolution: [Int]
    /// Per-picture breakdown of pictures printed at fewer than 150 pixels per inch.
    public var lowResolutionPictures: [LowResolutionDetail]

    public init(
        pages: [Page],
        omitted: [CollectionExport.Omission],
        lowResolution: [Int] = [],
        lowResolutionPictures: [LowResolutionDetail] = []
    ) {
        self.pages = pages
        self.omitted = omitted
        self.lowResolution = lowResolution
        self.lowResolutionPictures = lowResolutionPictures
    }
}

extension CollectionDelivery {
    /// Writes a PDF proof using the chosen page layout, in collection order. It never replaces a file.
    public static func proof(_ collection: MediaCollection, using renderer: CollectionRenderer, to file: URL,
                             options: CollectionProofOptions = .init(), dryRun: Bool = false,
                             progress: (@Sendable (_ done: Int, _ total: Int) async -> Void)? = nil) async throws -> CollectionProofResult {
        guard file.pathExtension.lowercased() == "pdf" else { throw LuttyError.message("Give the proof a name ending in .pdf.") }
        guard CollectionProofOptions.margins.contains(options.margin) else {
            throw LuttyError.message("Choose a margin from 0 to 50 mm.")
        }
        _ = try options.layout.validated()
        var export = CollectionExportOptions()
        export.skipsUnavailable = options.skipsUnavailable
        export.excluded = options.excluded
        let planned = try plan(collection, options: export)
        guard !planned.pictures.isEmpty else { throw LuttyError.message("\(collection.name) has no pictures to print.") }
        guard !exists(file) else { throw LuttyError.message("\(file.lastPathComponent) is already there. Choose another name.") }

        let placements = Dictionary(uniqueKeysWithValues: collection.placements.map { ($0.id, $0) })
        let orderedPictures: [CollectionProofPicture] = planned.pictures.compactMap { pic in
            guard let placement = placements[pic.id], let source = collection.source(of: placement) else { return nil }
            return CollectionProofPicture(position: pic.position, placement: placement, source: source)
        }
        let pageLayout = CollectionProofPageLayout(options)
        let plannedPages = pageLayout.pages(for: orderedPictures)

        var result = CollectionProofResult(
            pages: plannedPages.map { page in
                CollectionProofResult.Page(
                    page: page.pageNumber,
                    pictures: page.slots.map {
                        CollectionProofResult.Picture(
                            position: $0.position,
                            source: $0.source.name,
                            seconds: $0.placement.frame?.seconds
                        )
                    }
                )
            },
            omitted: planned.omitted,
            lowResolution: [],
            lowResolutionPictures: []
        )
        if dryRun { return result }

        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = try ExportStaging(beside: file)
        defer { staging.finish() }
        let staged = staging.url.appendingPathComponent("proof.pdf")
        try staging.requireUnused(staged)
        let writer = try ProofPages(layout: pageLayout, at: staged)
        var finished = false
        // Only a recorded file is cleared away, so a stopped or failed PDF is recorded too.
        defer {
            if !finished { writer.finish() }
            try? staging.recordWritten(staged)
        }

        var donePictures = 0
        for (pageIndex, page) in plannedPages.enumerated() {
            writer.beginPage()
            var pageLowRes = false
            for (slotIndex, slot) in page.slots.enumerated() {
                try Task.checkCancellation()
                let slotLongEdge = writer.pixelLongEdge(for: slot)
                let rendered = try await drawProofSlot(
                    slot,
                    in: collection,
                    using: renderer,
                    credited: options.credited,
                    fills: options.fills,
                    maxLongEdge: options.layout.kind == .contactSheet ? slotLongEdge : nil
                )
                let captionText = options.captioned
                    ? caption(position: slot.position, source: slot.source.name, seconds: slot.placement.frame?.seconds)
                    : nil
                let resolution = try autoreleasepool {
                    try writer.drawSlot(rendered.image, fullSize: rendered.fullSize, in: slot, caption: captionText)
                }
                result.pages[pageIndex].pictures[slotIndex].resolution = resolution
                result.pages[pageIndex].resolution = result.pages[pageIndex].pictures.compactMap(\.resolution).min()
                if resolution < CollectionProofOptions.lowResolutionPPI {
                    pageLowRes = true
                    result.lowResolutionPictures.append(CollectionProofResult.LowResolutionDetail(
                        page: page.pageNumber,
                        picture: slot.position,
                        source: slot.source.name,
                        resolution: resolution
                    ))
                }
                donePictures += 1
                await progress?(donePictures, orderedPictures.count)
            }
            writer.endPage()
            if pageLowRes {
                result.lowResolution.append(page.pageNumber)
            }
        }
        writer.finish()
        finished = true
        // A full disk stops the PDF writer without an error, so read it back.
        guard CGPDFDocument(staged as CFURL)?.numberOfPages == plannedPages.count else {
            throw LuttyError.message("The PDF can’t be saved. Check that the disk has space.")
        }
        try staging.recordWritten(staged)
        try requireUnchanged(collection, pictures: planned.pictures, credited: options.credited)
        try Task.checkCancellation()
        let verified = try staging.verifiedFile(staged)
        _ = try ExportPublication.publish(staged, expected: verified.identity, to: file)
        return result
    }

    /// Renders one planned proof page at reduced resolution using the same geometry, cropping,
    /// credit rendering and caption drawing as `proof(_:using:to:options:dryRun:progress:)`.
    public static func proofPreview(
        _ page: CollectionProofPage,
        in collection: MediaCollection,
        using renderer: CollectionRenderer,
        options: CollectionProofOptions,
        longEdge: Int = 1100
    ) async throws -> CollectionProofPreviewPage {
        guard CollectionProofOptions.margins.contains(options.margin) else {
            throw LuttyError.message("Choose a margin from 0 to 50 mm.")
        }
        _ = try options.layout.validated()
        let layout = CollectionProofPageLayout(options)
        let pageLongEdge = max(layout.page.width, layout.page.height)
        guard pageLongEdge > 0 else {
            throw LuttyError.message("The proof page preview can’t be made.")
        }
        let scale = CGFloat(max(64, longEdge)) / pageLongEdge
        let pixelWidth = max(1, Int((layout.page.width * scale).rounded()))
        let pixelHeight = max(1, Int((layout.page.height * scale).rounded()))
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
        context.scaleBy(x: CGFloat(pixelWidth) / layout.page.width, y: CGFloat(pixelHeight) / layout.page.height)
        layout.drawPageBackground(into: context)

        let engine = GradeEngine(context: SharedCIContexts.working)
        var slotResolutions: [CollectionProofPreviewPage.SlotResolution] = []
        slotResolutions.reserveCapacity(page.slots.count)

        for slot in page.slots {
            try Task.checkCancellation()
            let slotPixels = max(1, Int((max(slot.rect.width, slot.rect.height) * scale).rounded(.up)))
            let rendered: (image: CIImage, fullSize: CGSize)
            do {
                rendered = try await drawProofSlot(
                    slot,
                    in: collection,
                    using: renderer,
                    credited: options.credited,
                    fills: options.fills,
                    maxLongEdge: options.layout.kind == .contactSheet ? slotPixels : nil
                )
            } catch {
                if error is CancellationError || Task.isCancelled { throw error }
                throw CollectionProofSlotError(placementID: slot.placement.id, position: slot.position, underlying: error)
            }
            try Task.checkCancellation()
            let captionText = options.captioned
                ? caption(position: slot.position, source: slot.source.name, seconds: slot.placement.frame?.seconds)
                : nil
            let resolution = try autoreleasepool { () -> Int in
                let placed = layout.slotPlacement(forCroppedSize: rendered.fullSize, in: slot)
                let picturePixels = max(placed.rect.width, placed.rect.height) * scale
                let bitmap = try engine.thumbnail(rendered.image, longEdge: max(1, Int(picturePixels.rounded(.up))))
                layout.draw(picture: bitmap, in: placed.rect, slot: slot, caption: captionText, into: context)
                return placed.resolution
            }
            slotResolutions.append(CollectionProofPreviewPage.SlotResolution(
                placementID: slot.placement.id,
                position: slot.position,
                resolution: resolution
            ))
        }
        guard let image = context.makeImage() else {
            throw LuttyError.message("The proof page preview can’t be made.")
        }
        return CollectionProofPreviewPage(image: image, slotResolutions: slotResolutions)
    }

    /// Convenience single-picture preview overload that builds a 1-picture page through the shared layout.
    public static func proofPreview(
        _ placement: CollectionPlacement,
        at position: Int,
        in collection: MediaCollection,
        using renderer: CollectionRenderer,
        options: CollectionProofOptions,
        longEdge: Int = 1100
    ) async throws -> CollectionProofPreviewPage {
        guard let source = collection.source(of: placement) else {
            throw LuttyError.message("That picture’s file is not in \(collection.name).")
        }
        let layout = CollectionProofPageLayout(options)
        let picture = CollectionProofPicture(position: position, placement: placement, source: source)
        guard let page = layout.pages(for: [picture]).first else {
            throw LuttyError.message("The proof page preview can’t be made.")
        }
        return try await proofPreview(page, in: collection, using: renderer, options: options, longEdge: longEdge)
    }

    private static func drawProofSlot(
        _ slot: CollectionProofSlot,
        in collection: MediaCollection,
        using renderer: CollectionRenderer,
        credited: Bool,
        fills: Bool,
        maxLongEdge: Int?
    ) async throws -> (image: CIImage, fullSize: CGSize) {
        do {
            return try await renderer.proofImage(
                slot.placement,
                in: collection,
                credited: credited,
                fillSize: fills ? slot.rect.size : nil,
                maxLongEdge: maxLongEdge
            )
        } catch let error as LuttyError {
            throw LuttyError.message("Picture \(slot.position): \(error.localizedDescription)")
        }
    }
}

private final class ProofPages {
    private static let resolution: CGFloat = 300

    private let context: CGContext
    private let engine = GradeEngine(context: SharedCIContexts.working)
    private let layout: CollectionProofPageLayout

    init(layout: CollectionProofPageLayout, at file: URL) throws {
        self.layout = layout
        var box = layout.page
        guard let context = CGContext(file as CFURL, mediaBox: &box, nil) else {
            throw LuttyError.message("The PDF can’t be made.")
        }
        self.context = context
    }

    func pixelLongEdge(for slot: CollectionProofSlot) -> Int {
        let pixels = max(slot.rect.width, slot.rect.height) / 72 * Self.resolution
        return max(1, Int(pixels.rounded(.up)))
    }

    func beginPage() {
        context.beginPDFPage(nil)
        layout.drawPageBackground(into: context)
    }

    /// Draws one picture into its slot and returns its effective pixels per inch after any crop.
    func drawSlot(_ image: CIImage, fullSize: CGSize, in slot: CollectionProofSlot, caption: String?) throws -> Int {
        let placed = layout.slotPlacement(forCroppedSize: fullSize, in: slot)
        let pixels = max(placed.rect.width, placed.rect.height) / 72 * Self.resolution
        let jpeg = try jpeg(engine.thumbnail(image, longEdge: max(1, Int(pixels.rounded(.up)))))
        layout.draw(picture: jpeg, in: placed.rect, slot: slot, caption: caption, into: context)
        return placed.resolution
    }

    func endPage() {
        context.endPDFPage()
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
