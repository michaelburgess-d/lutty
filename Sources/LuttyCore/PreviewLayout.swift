import CoreGraphics

public enum PreviewMode: String, Codable, Sendable {
    case editor, fullscreen

    public var showsEditorChrome: Bool { self == .editor }
}

public enum PreviewLayout {
    public static let filmstripHeight: CGFloat = 43
    public static let transportHeight: CGFloat = 34
    public static let videoLaneHeight: CGFloat = 40
    public static let audioLaneHeight: CGFloat = 58
    private static let laneSpacing: CGFloat = 11

    public static func canvasHeight(in bounds: CGSize, video: Bool, displaySize: CGSize,
                                    mode: PreviewMode, hasFilmstrip: Bool) -> CGFloat {
        let filmstrip = mode.showsEditorChrome && hasFilmstrip ? filmstripHeight : 0
        guard video else { return max(1, bounds.height - filmstrip) }
        let available = max(1, bounds.height - filmstrip - transportHeight - videoLaneHeight - audioLaneHeight - laneSpacing)
        guard displaySize.width > 0, displaySize.height > 0 else { return available }
        return min(available, max(1, bounds.width * displaySize.height / displaySize.width))
    }
}
