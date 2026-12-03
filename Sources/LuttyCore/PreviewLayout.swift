import CoreGraphics

public enum PreviewMode: String, Codable, Sendable {
    case editor, fullscreen

    public var showsEditorChrome: Bool { self == .editor }
}

public enum PreviewGallery: String, Codable, CaseIterable, Sendable {
    case filmstrip, grid
}

public struct PreviewLayout {
    public static let minimumFilmstripHeight: CGFloat = 88
    public static let transportHeight: CGFloat = 34
    public static let videoLaneHeight: CGFloat = 40
    public static let audioLaneHeight: CGFloat = 58
    public static let videoShelfHeight = transportHeight + videoLaneHeight + audioLaneHeight
    private static let mediaFilmstripHeight: CGFloat = 112
    private static let mediaGridHeight: CGFloat = 186

    public let canvasHeight: CGFloat
    public let filmstripHeight: CGFloat
    public let styleCarouselHeight: CGFloat

    public init(in bounds: CGSize, video: Bool, displaySize: CGSize, mode: PreviewMode,
                hasFilmstrip: Bool, hasPhotoStyles: Bool = false, mediaGallery: PreviewGallery? = nil) {
        let videoControls = video ? Self.videoShelfHeight : 0
        let usable = max(1, bounds.height - videoControls)
        let showsFilmstrip = mode.showsEditorChrome && hasFilmstrip
        let fixedGallery = mode.showsEditorChrome ? mediaGallery : nil
        let stripHeight = switch fixedGallery {
        case .filmstrip: Self.mediaFilmstripHeight
        case .grid: Self.mediaGridHeight
        case nil: Self.minimumFilmstripHeight
        }
        let minimumStrip = showsFilmstrip ? min(stripHeight, max(0, usable - (hasPhotoStyles ? Self.videoShelfHeight : 0) - 1)) : 0
        styleCarouselHeight = mode.showsEditorChrome && hasPhotoStyles && !video ?
            min(Self.videoShelfHeight, usable - minimumStrip - 1) : 0
        let available = usable - minimumStrip - styleCarouselHeight
        let fitsImage = fixedGallery == nil && (video || styleCarouselHeight > 0) && displaySize.width > 0 && displaySize.height > 0
        canvasHeight = fitsImage ? min(available, max(1, bounds.width * displaySize.height / displaySize.width)) : available
        filmstripHeight = showsFilmstrip ? max(minimumStrip, usable - canvasHeight - styleCarouselHeight) : 0
    }
}
