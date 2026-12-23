import Foundation

/// What the camera wrote in a photo that Lutty needs again and again. It is read once, when the photo is new.
public struct CameraFacts: Codable, Equatable, Sendable {
    /// Stars given on the camera, 0 to 5. Lutty shows them and never changes them.
    public var stars: Int
    /// The camera's local time in seconds, with its fraction, or nil when the photo has none.
    public var captured: Double?
    /// The person asked to see this file beside the RAW it was taken with.
    public var showsBoth: Bool

    public init(stars: Int = 0, captured: Double? = nil, showsBoth: Bool = false) {
        self.stars = min(5, max(0, stars))
        self.captured = captured
        self.showsBoth = showsBoth
    }
}

extension MediaMark {
    /// The stars to show for a photo. Five always means five stars in Lutty, so a five that the person cleared shows none.
    public func stars(camera: Int) -> Int {
        self == .pick ? 5 : camera < 5 ? camera : 0
    }
}
