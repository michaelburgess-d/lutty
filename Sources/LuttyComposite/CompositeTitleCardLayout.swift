import CoreGraphics
import Foundation
import LuttyCore

/// The words of a title card that can be edited.
public enum CompositeTitleCardField: String, CaseIterable, Hashable, Sendable {
    case title, subtitle, speaker, date
}

extension CompositeTitleCard {
    /// A field's words as they are stored, with any tokens. A field left out is empty.
    public subscript(field: CompositeTitleCardField) -> String {
        get {
            switch field {
            case .title: title
            case .subtitle: subtitle ?? ""
            case .speaker: speaker ?? ""
            case .date: date ?? ""
            }
        }
        set {
            let optional = newValue.isEmpty ? nil : newValue
            switch field {
            case .title: title = newValue
            case .subtitle: subtitle = optional
            case .speaker: speaker = optional
            case .date: date = optional
            }
        }
    }
}

/// Where a title card's words go. The renderer draws from this, and typing on the card places its caret with it.
public struct CompositeTitleCardLayout {
    public struct Line {
        /// The line as it is drawn. Its content is empty when none of its fields has words.
        public let overlay: TextOverlay
        /// The fields on the line, in order, with their words as drawn.
        public let fields: [(field: CompositeTitleCardField, words: String)]
    }

    /// Between the speaker and the date.
    static let separator = "  ·  "

    public let card: CompositeTitleCard
    public let size: CGSize
    public let tokenContext: TextTokenContext?
    /// The title, the subtitle, and the speaker with the date.
    public let lines: [Line]

    private var canvas: CGRect { CGRect(origin: .zero, size: size) }

    public init(_ card: CompositeTitleCard, size: CGSize, tokenContext: TextTokenContext?) {
        self.card = card
        self.size = size
        self.tokenContext = tokenContext
        let canvas = CGRect(origin: .zero, size: size)
        let preset = card.resolvedPreset()?.overlay()
        let customFont = card.fontName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let titleFont = customFont.isEmpty ? preset?.fontName ?? "HelveticaNeue-Bold" : customFont
        let secondaryFont = "HelveticaNeue-Medium"
        let primary = card.textColorHex.flatMap(CompositeRenderer.parseOverlayColor) ?? .white
        func faded(_ alpha: Double) -> OverlayColor {
            OverlayColor(red: primary.red, green: primary.green, blue: primary.blue, alpha: alpha)
        }
        let accent = card.accentColorHex.flatMap(CompositeRenderer.parseOverlayColor) ?? faded(0.82)

        func words(_ field: CompositeTitleCardField) -> String {
            TextTokens.resolve(card[field], in: tokenContext).text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let title = words(.title), subtitle = words(.subtitle), speaker = words(.speaker), date = words(.date)
        let hasFooter = !speaker.isEmpty || !date.isEmpty

        func overlay(_ text: String, font: String, scale: Double, color: OverlayColor, y: Double) -> TextOverlay {
            var overlay = TextOverlay(kind: .text)
            // The words are filled in already, so a brace in them is only a brace.
            overlay.content = TextTokens.escaped(text)
            overlay.fontName = font
            overlay.fontScale = scale
            overlay.color = color
            overlay.alignment = card.alignment
            overlay.position = CGPoint(x: 0.5, y: y)
            let margin = size.width * 0.08
            switch card.alignment {
            case .center:
                break
            case .left:
                if let layout = overlay.layout(in: canvas, context: tokenContext), size.width > 0 {
                    let half = layout.rect.width * 0.5
                    overlay.position.x = min(size.width - half, margin + half) / size.width
                } else {
                    overlay.position.x = 0.08
                }
            case .right:
                if let layout = overlay.layout(in: canvas, context: tokenContext), size.width > 0 {
                    let half = layout.rect.width * 0.5
                    overlay.position.x = max(half, size.width - margin - half) / size.width
                } else {
                    overlay.position.x = 0.92
                }
            }
            return overlay
        }

        lines = [
            Line(overlay: overlay(title, font: titleFont, scale: preset?.fontScale ?? 0.095, color: primary,
                                  y: !subtitle.isEmpty ? 0.59 : (hasFooter ? 0.55 : 0.50)),
                 fields: [(.title, title)]),
            Line(overlay: overlay(subtitle, font: secondaryFont, scale: 0.048, color: accent,
                                  y: hasFooter ? 0.43 : 0.39),
                 fields: [(.subtitle, subtitle)]),
            Line(overlay: overlay([speaker, date].filter { !$0.isEmpty }.joined(separator: Self.separator),
                                  font: secondaryFont, scale: 0.036, color: faded(0.68), y: 0.24),
                 fields: [(.speaker, speaker), (.date, date)]),
        ]
    }

    /// The field whose words are drawn at `point`, in the card's bottom-left coordinates.
    public func field(at point: CGPoint) -> CompositeTitleCardField? {
        guard let line = lines.last(where: {
            $0.overlay.layout(in: canvas, context: tokenContext)?.rect.contains(point) == true
        }) else { return nil }
        let shown = line.fields.filter { !$0.words.isEmpty }
        guard shown.count > 1, let first = shown.first, let last = shown.last,
              let geometry = TextOverlayGeometry(
                  overlay: line.overlay, words: first.words + Self.separator + last.words, canvas: canvas) else {
            return shown.first?.field
        }
        let middle = (first.words as NSString).length + (Self.separator as NSString).length / 2
        return geometry.position(at: point).index <= middle ? first.field : last.field
    }

    /// The drawn geometry of `field` once it reads `words`, for typing on the card. The rest of the card moves with it.
    public func geometry(of field: CompositeTitleCardField, words: String) -> TextOverlayGeometry? {
        var card = self.card
        card[field] = TextTokens.escaped(words)
        let layout = Self(card, size: size, tokenContext: tokenContext)
        guard let line = layout.lines.first(where: { $0.fields.contains { $0.field == field } }),
              let index = line.fields.firstIndex(where: { $0.field == field }) else { return nil }
        let isEmpty = line.fields[index].words.isEmpty
        func joined(_ fields: ArraySlice<(field: CompositeTitleCardField, words: String)>) -> String {
            fields.map { $0.words }.filter { !$0.isEmpty }.joined(separator: Self.separator)
        }
        let before = joined(line.fields[..<index]), after = joined(line.fields[(index + 1)...])
        return TextOverlayGeometry(
            overlay: line.overlay, trimming: words,
            prefix: before.isEmpty || isEmpty ? before : before + Self.separator,
            suffix: after.isEmpty || isEmpty ? after : Self.separator + after, canvas: canvas)
    }
}
