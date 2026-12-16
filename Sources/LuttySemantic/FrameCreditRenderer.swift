import CoreGraphics
import CoreImage
import CoreText
import Foundation
import LuttyCore
import LuttyFoundation

extension FrameCredit {
    package static let fontFamilies: [String] = {
        let families = CTFontManagerCopyAvailableFontFamilyNames() as? [String] ?? []
        return Set(families).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }()

    func validate() throws {
        guard hasSubtitles || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (0.75...1.5).contains(scale), abs(subtitleOffset) <= 86_400,
              sidecar == nil || track == nil, (0...2_147_483_647).contains(track ?? 0) else {
            throw LuttyError.message("Invalid frame credit settings.")
        }
        for family in [creditFont, subtitleFont].compactMap({ $0 }) where !Self.fontFamilies.contains(family) {
            throw LuttyError.message("Frame font “\(family)” is unavailable. Choose an installed family.")
        }
        if let sidecar {
            guard let sidecarRevision, UnifyFileFingerprint.resolved(sidecar) == sidecarRevision else {
                throw LuttyError.message("Credit subtitles changed or are unavailable. Select the subtitle file again.")
            }
        }
    }
}

/// A session loads the whole track once, independently of which cues matched the search.
struct FrameCreditRenderer: Sendable {
    let credit: FrameCredit
    private let cues: [FrameCue]
    private let latestEnds: [Double]

    static func load(_ credit: FrameCredit?, video: URL) async throws -> Self? {
        guard let credit else { return nil }
        try credit.validate()
        guard credit.hasSubtitles else { return Self(credit: credit, cues: []) }
        let document = try await FrameSearch.load(credit.sidecar ?? video, track: credit.track)
        try credit.validate()
        guard !document.cues.isEmpty else {
            throw LuttyError.message("No readable cues in the credit subtitles.")
        }
        return Self(credit: credit, cues: document.cues)
    }

    init(credit: FrameCredit, cues: [FrameCue]) {
        self.credit = credit
        self.cues = cues.sorted { $0.start < $1.start }
        var latest = 0.0
        latestEnds = self.cues.map {
            latest = max(latest, $0.end)
            return latest
        }
    }

    func subtitle(at sourceTime: Double) -> String {
        // Compare in the cue clock. Allow for round-off when decimal offsets
        // meet a rational frame tick exactly at a shared cue boundary.
        let time = sourceTime - credit.subtitleOffset + 2 * max(sourceTime.ulp, credit.subtitleOffset.ulp)
        // Find the first cue that could still be active, including overlapping dialogue.
        var first = 0
        var end = cues.count
        while first < end {
            let mid = (first + end) / 2
            if latestEnds[mid] <= time { first = mid + 1 }
            else { end = mid }
        }
        var text = ""
        for cue in cues[first...] {
            if cue.start > time { break }
            guard time < cue.end else { continue }
            let line = Self.plainText(String(cue.text.prefix(1024)))
            if line.isEmpty { continue }
            if !text.isEmpty { text += "  •  " }
            text += line
            if text.utf8.count >= 1024 { break }
        }
        return text
    }

    private static func plainText(_ raw: String) -> String {
        raw.replacingOccurrences(of: #"</?[A-Za-z][^>]*>|<[\d:.]+>|\{\\[^}]*\}|\{/?[biusyBIUSY]\}"#,
                                 with: "", options: .regularExpression)
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // Lay out at a 312-point reference width. Rasterise only the two occupied
    // regions at output resolution. Reserve the complete clock before fitting the title.
    func render(_ image: CIImage, pick: FramePick) throws -> CIImage {
        let title = credit.title.prefix(512).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let dialogue = subtitle(at: pick.source)
        guard !title.isEmpty || !dialogue.isEmpty else { return image }
        let extent = image.extent
        guard !extent.isEmpty, !extent.isInfinite, extent.width.isFinite, extent.height.isFinite else {
            throw LuttyError.message("Frame credits need a finite image.")
        }
        let unit = min(extent.width / 312 * CGFloat(credit.scale), extent.height / 96)
        let width = extent.width / unit
        var result = image
        if !title.isEmpty {
            let font = Self.font(credit.creditFont, size: 8)
            let attributes = Self.attributes(font)
            let stamp = FrameSearch.timecode(floor(pick.time)).dropLast(4)
            let suffix = Self.line(" · \(stamp)", attributes)
            let inset: CGFloat = 4
            let stampWidth = Self.advance(suffix)
            let heading = Self.fit(title, width: width - 2 * inset - stampWidth, attributes: attributes)
            let stampX = inset + Self.advance(heading)
            let bar = CGSize(width: min(width, stampX + stampWidth + inset), height: 10.5)
            result = try Self.overlay(on: result, size: bar, unit: unit, top: true) { canvas in
                canvas.setFillColor(red: 0.40, green: 0.40, blue: 0.40, alpha: 0.65)
                canvas.fill(CGRect(origin: .zero, size: bar))
                let baseline = (bar.height - CTFontGetAscent(font) + CTFontGetDescent(font)) / 2
                canvas.textPosition = CGPoint(x: inset, y: baseline)
                CTLineDraw(heading, canvas)
                canvas.textPosition = CGPoint(x: stampX, y: baseline)
                CTLineDraw(suffix, canvas)
            }
        }
        if !dialogue.isEmpty {
            let base = Self.font(credit.subtitleFont, size: 11)
            let traits: CTFontSymbolicTraits = [.traitBold, .traitItalic]
            let font = CTFontCreateCopyWithSymbolicTraits(base, 0, nil, traits, traits)
                ?? CTFontCreateCopyWithSymbolicTraits(base, 0, nil, .traitItalic, .traitItalic) ?? base
            let grey = CGColor(srgbRed: 0.85, green: 0.85, blue: 0.85, alpha: 0.9)
            let ink = Self.attributes(font, color: grey)
            // Paint the black outline first. A stroke on the foreground glyph
            // would consume the thin parts of italic letters at thumbnail sizes.
            let black = CGColor(gray: 0, alpha: 1)
            var outline = Self.attributes(font, color: black)
            outline[NSAttributedString.Key(kCTStrokeWidthAttributeName as String)] = -8.5
            outline[NSAttributedString.Key(kCTStrokeColorAttributeName as String)] = black
            let lines = Self.lines(dialogue, width: width - 18, attributes: ink)
            let edges = Self.lines(dialogue, width: width - 18, attributes: outline)
            let lineHeight: CGFloat = 14
            let area = CGSize(width: width, height: 10 + lineHeight * CGFloat(lines.count))
            result = try Self.overlay(on: result, size: area, unit: unit, top: false) { canvas in
                func drawLines(_ rows: [CTLine]) {
                    for (index, line) in rows.reversed().enumerated() {
                        canvas.textPosition = CGPoint(x: (width - Self.advance(line)) / 2,
                                                      y: 10 + CGFloat(index) * lineHeight)
                        CTLineDraw(line, canvas)
                    }
                }
                canvas.saveGState()
                canvas.setLineJoin(.round)
                canvas.setShadow(offset: CGSize(width: 0, height: -0.5 * unit), blur: unit, color: black)
                drawLines(edges)
                canvas.restoreGState()
                drawLines(lines)
            }
        }
        return result
    }

    private static func overlay(on image: CIImage, size: CGSize, unit: CGFloat, top: Bool,
                                draw: (CGContext) -> Void) throws -> CIImage {
        let pixels = CGSize(width: size.width * unit, height: size.height * unit)
        guard let canvas = CGContext(data: nil, width: Int(ceil(pixels.width)), height: Int(ceil(pixels.height)),
                                     bitsPerComponent: 8, bytesPerRow: 0, space: GradeEngine.sRGB,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw LuttyError.message("Cannot allocate the frame credit overlay.")
        }
        // Align the outer edges to pixels. Keep any fractional coverage on the inside.
        let extent = image.extent
        let x = top ? extent.maxX - CGFloat(canvas.width) : extent.minX
        let y = top ? extent.maxY - CGFloat(canvas.height) : extent.minY
        if top {
            canvas.translateBy(x: CGFloat(canvas.width) - pixels.width, y: CGFloat(canvas.height) - pixels.height)
        }
        canvas.scaleBy(x: unit, y: unit)
        draw(canvas)
        guard let bitmap = canvas.makeImage() else { throw LuttyError.message("Cannot render frame credits.") }
        let overlay = CIImage(cgImage: bitmap).transformed(by: CGAffineTransform(translationX: x, y: y))
        return overlay.composited(over: image).cropped(to: extent)
    }

    private static func font(_ family: String?, size: CGFloat) -> CTFont {
        let attributes = [kCTFontFamilyNameAttribute: family ?? FrameCredit.defaultFont] as CFDictionary
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes), size, nil)
    }

    private typealias Attributes = [NSAttributedString.Key: Any]

    private static func attributes(_ font: CTFont, color: CGColor = CGColor(gray: 1, alpha: 1)) -> Attributes {
        [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
        ]
    }

    private static func advance(_ line: CTLine) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private static func line(_ text: String, _ attributes: Attributes) -> CTLine {
        CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    private static func fit(_ text: String, width: CGFloat, attributes: Attributes) -> CTLine {
        let full = line(text, attributes)
        return CTLineCreateTruncatedLine(full, Double(width), .end, line("…", attributes)) ?? full
    }

    private static func lines(_ text: String, width: CGFloat, attributes: Attributes) -> [CTLine] {
        let string = NSAttributedString(string: text, attributes: attributes)
        let typesetter = CTTypesetterCreateWithAttributedString(string)
        let count = CTTypesetterSuggestLineBreak(typesetter, 0, Double(width))
        guard count > 0, count < string.length else { return [fit(text, width: width, attributes: attributes)] }
        let first = (text as NSString).substring(to: count).trimmingCharacters(in: .whitespaces)
        let rest = (text as NSString).substring(from: count).trimmingCharacters(in: .whitespaces)
        return [line(first, attributes), fit(rest, width: width, attributes: attributes)]
    }
}
