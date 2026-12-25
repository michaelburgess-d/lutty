import CoreGraphics
import Foundation

/// The card that opens an exported clip with its title. It is a text overlay added to the copy of the grade used for
/// that one export, so the clip's length, sound and captions don't move and the film's own edits never change.
public enum ClipTitleCard {
    /// How long a card shows. A clip shorter than twice this shows it for its first half.
    public static let seconds = 2.5
    /// The title presets that suit an opening. The first two sit over the picture; the others cover it.
    public static let styles: [TextPreset] = [.openingTitle, .editorialTitle, .chapterTitle, .blackCard, .colorCard]
    public static let defaultStyle = TextPreset.openingTitle
    public static let missingTitleNote = "No title card: this clip has no title."

    public static func style(id: String) -> TextPreset? {
        styles.first { $0.rawValue == id }
    }

    /// Seconds the card shows in an exported clip `duration` seconds long.
    static func length(inClipOf duration: Double) -> Double {
        min(seconds, duration / 2)
    }

    /// The card for one exported clip, sized to fit `frame`. Nil when there is no title to show.
    static func overlay(title: String, style: TextPreset, clipDuration: Double, frame: CGSize) -> TextOverlay? {
        let words = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty, clipDuration > 0, frame.width > 0, frame.height > 0 else { return nil }
        var card = style.overlay()
        // Braces are doubled so that a title is drawn as typed, never read as a token.
        card.content = TextTokens.escaped(words)
        card.start = 0
        card.end = length(inClipOf: clipDuration)

        let bounds = CGRect(origin: .zero, size: frame)
        let area = safeArea(in: bounds)
        // Shrink a long title until every word fits on a line and the block fits the height.
        for _ in 0..<40 {
            if let set = OverlayGlyphs.wrapped(card, text: words, width: area.width * 0.98, bounds: bounds),
               set.height <= min(area.height, bounds.height * 0.6) {
                card.content = TextTokens.escaped(set.text)
                let centre = min(max(card.position.y * bounds.height, area.minY + set.height / 2),
                                 area.maxY - set.height / 2)
                card.position.y = centre / bounds.height
                break
            }
            card.fontScale *= 0.92
        }
        return card
    }

    /// Where a title may go: inside a 5% margin, and in a tall frame also clear of the buttons and captions that
    /// Instagram draws over a Reel. Centred across the frame, as the title presets are.
    static func safeArea(in bounds: CGRect) -> CGRect {
        var area = bounds.insetBy(dx: bounds.width * 0.05, dy: bounds.height * 0.05)
        if bounds.width / bounds.height < 0.6,
           let safe = SafeZoneLayout.regions(for: .instagramReel, in: bounds)?.safeRect {
            area = area.intersection(safe)
        }
        let halfWidth = min(bounds.midX - area.minX, area.maxX - bounds.midX)
        return CGRect(x: bounds.midX - halfWidth, y: area.minY, width: halfWidth * 2, height: area.height)
    }
}
