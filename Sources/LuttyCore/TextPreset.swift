import Foundation

public enum TextPreset: String, CaseIterable, Sendable, Identifiable {
    case openingTitle = "opening-title"
    case blackCard = "black-card"
    case colorCard = "color-card"
    case editorialTitle = "editorial-title"
    case chapterTitle = "chapter-title"
    case endCard = "end-card"
    case lowerThird = "lower-third"
    case centeredCaption = "centered-caption"
    case socialCaption = "social-caption"
    case cornerNote = "corner-note"
    case subtitle
    case dateStamp = "date-stamp"
    case signature
    case copyright
    case stamp
    case proofMark = "proof-mark"
    case studioMark = "studio-mark"

    public var id: Self { self }

    public var kind: TextOverlay.Kind {
        switch self {
        case .openingTitle, .blackCard, .colorCard, .editorialTitle, .chapterTitle, .endCard: .title
        case .lowerThird, .centeredCaption, .socialCaption, .cornerNote, .subtitle, .dateStamp: .text
        case .signature, .copyright, .stamp, .proofMark, .studioMark: .watermark
        }
    }

    public var title: String {
        switch self {
        case .openingTitle: "Opening Title"
        case .blackCard: "Black Card"
        case .colorCard: "Colour Card"
        case .editorialTitle: "Editorial"
        case .chapterTitle: "Chapter"
        case .endCard: "End Card"
        case .lowerThird: "Lower Third"
        case .centeredCaption: "Caption"
        case .socialCaption: "Social Caption"
        case .cornerNote: "Corner Note"
        case .subtitle: "Subtitle"
        case .dateStamp: "Date"
        case .signature: "Signature"
        case .copyright: "Copyright"
        case .stamp: "Centre Stamp"
        case .proofMark: "Proof"
        case .studioMark: "Studio"
        }
    }

    public var icon: String {
        switch self {
        case .openingTitle: "text.badge.star"
        case .blackCard: "rectangle.fill"
        case .colorCard: "paintpalette"
        case .editorialTitle: "character.book.closed"
        case .chapterTitle: "book.closed"
        case .endCard: "flag.checkered"
        case .lowerThird: "rectangle.bottomthird.inset.filled"
        case .centeredCaption: "captions.bubble"
        case .socialCaption: "text.bubble.fill"
        case .cornerNote: "rectangle.topthird.inset.filled"
        case .subtitle: "captions.bubble.fill"
        case .dateStamp: "calendar"
        case .signature: "signature"
        case .copyright: "c.circle"
        case .stamp: "seal"
        case .proofMark: "eye.slash"
        case .studioMark: "camera.aperture"
        }
    }

    /// True when adding this preset to a video clip should default to a timed segment at the playhead
    /// rather than spanning the full clip ("Throughout"). Watermarks and date stamps stay throughout.
    public var defaultsToTimedOnVideo: Bool {
        switch self {
        case .openingTitle, .blackCard, .colorCard, .editorialTitle, .chapterTitle, .endCard,
             .lowerThird, .subtitle, .socialCaption:
            true
        case .centeredCaption, .cornerNote, .dateStamp,
             .signature, .copyright, .stamp, .proofMark, .studioMark:
            false
        }
    }

    public func overlay() -> TextOverlay {
        var text = TextOverlay(kind: kind)
        text.presetID = rawValue
        switch self {
        case .openingTitle, .blackCard, .colorCard:
            text.content = "Title"
            text.fontName = "HelveticaNeue-Bold"
            text.fontScale = 0.11
            if self == .blackCard { text.background = .black }
            if self == .colorCard { text.background = OverlayColor(red: 0.17, green: 0.12, blue: 0.36) }
        case .editorialTitle:
            text.content = "Story Title"
            text.fontName = "Didot"
            text.fontScale = 0.13
            text.position = CGPoint(x: 0.5, y: 0.60)
        case .chapterTitle:
            text.content = "CHAPTER ONE"
            text.fontName = "AvenirNext-DemiBold"
            text.fontScale = 0.085
            text.background = OverlayColor(red: 0.07, green: 0.12, blue: 0.14)
        case .endCard:
            text.content = "THE END"
            text.fontName = "Georgia-Bold"
            text.fontScale = 0.095
            text.background = .black
        case .lowerThird:
            text.content = "Name"
            text.alignment = .left
            text.fontName = "HelveticaNeue-Medium"
            text.fontScale = 0.055
            text.position = CGPoint(x: 0.18, y: 0.15)
            text.backingStyle = .lowerThirdBar
            text.backingOpacity = 0.80
            text.enterAnimation = .slideUp
            text.exitAnimation = .fade
        case .centeredCaption:
            text.content = "Caption"
            text.fontScale = 0.045
            text.position = CGPoint(x: 0.5, y: 0.13)
        case .socialCaption:
            text.content = "Social Caption"
            text.fontName = "HelveticaNeue-Bold"
            text.fontScale = 0.056
            text.position = CGPoint(x: 0.5, y: 0.22)
            text.alignment = .center
            text.backingStyle = .pill
            text.backingColor = "#14141A"
            text.backingOpacity = 0.84
            text.enterAnimation = .pop
            text.exitAnimation = .fade
        case .cornerNote:
            text.content = "Location"
            text.alignment = .left
            text.fontScale = 0.045
            text.position = CGPoint(x: 0.16, y: 0.87)
        case .subtitle:
            text.content = "Subtitle"
            text.fontName = "HelveticaNeue-Medium"
            text.fontScale = 0.047
            text.position = CGPoint(x: 0.5, y: 0.075)
            text.backingStyle = .pill
            text.backingOpacity = 0.72
        case .dateStamp:
            text.content = "YYYY-MM-DD"
            text.fontName = "Menlo-Regular"
            text.fontScale = 0.042
            text.position = CGPoint(x: 0.85, y: 0.88)
        case .signature:
            text.content = "Your Name"
            text.fontName = "SnellRoundhand"
            text.position = CGPoint(x: 0.84, y: 0.10)
        case .copyright:
            text.content = "© Studio"
            text.fontScale = 0.035
            text.position = CGPoint(x: 0.86, y: 0.08)
        case .stamp:
            text.content = "PREVIEW"
            text.fontName = "HelveticaNeue-Bold"
            text.fontScale = 0.12
            text.alignment = .center
            text.position = CGPoint(x: 0.5, y: 0.5)
            text.opacity = 0.3
        case .proofMark:
            text.content = "PROOF"
            text.fontName = "AvenirNext-Heavy"
            text.fontScale = 0.18
            text.position = CGPoint(x: 0.5, y: 0.5)
            text.opacity = 0.24
        case .studioMark:
            text.content = "STUDIO"
            text.fontName = "AvenirNext-DemiBold"
            text.fontScale = 0.042
            text.position = CGPoint(x: 0.14, y: 0.08)
            text.alignment = .left
        }
        return text
    }
}

public extension TextOverlay {
    /// The same watermark, moved up or down until it clears the layers already there. Several watermark presets start
    /// in the same corner, where two would print over each other. Other kinds of text stay where they are.
    func placed(clearOf others: [TextOverlay]) -> TextOverlay {
        guard kind == .watermark else { return self }
        var next = self
        let direction = position.y < 0.5 ? 1.0 : -1.0
        func gap(_ other: TextOverlay) -> Double { (fontScale + other.fontScale) * 0.6 }
        func overlapped() -> TextOverlay? {
            others.first {
                $0.enabled && abs($0.position.x - next.position.x) < 0.3
                    && abs($0.position.y - next.position.y) < gap($0) - 0.001
            }
        }
        for _ in others {
            guard let other = overlapped() else { break }
            next.position.y = other.position.y + direction * gap(other)
        }
        // No room left on that side of the picture.
        return overlapped() == nil && (0.04 ... 0.96).contains(next.position.y) ? next : self
    }

    /// True when this layer came from a built-in preset and its words still equal that preset's unedited
    /// default text (`UX-078`, `UX-107`). Derived read-only check; never persisted in recipes.
    var isPlaceholderText: Bool {
        guard let presetID, let preset = TextPreset(rawValue: presetID) else { return false }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed == preset.overlay().content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
