/// Where the next Play starts. Self-contained so its transitions can be checked outside the app.
public struct UnifyPlaybackPosition: Equatable, Sendable {
    /// The reel played to its end and nothing has been navigated since.
    public private(set) var atEnd = false
    /// The playhead was put where it is, by pausing, scrubbing or stepping, or was left there when playback failed,
    /// rather than by choosing a segment.
    public private(set) var inPlace = false

    public init() {}

    public mutating func reachEnd() {
        atEnd = true
        inPlace = false
    }

    /// A deliberate seek, segment choice, Frame/Draft switch, new plan or a start of playback.
    public mutating func navigate(inPlace: Bool = false) {
        atEnd = false
        self.inPlace = inPlace
    }

    /// After the end: the beginning. On a paused draft, or a playhead put in place: there, or the beginning within
    /// 0.05 s of the end.
    /// From the still: the selected segment's start, or the beginning when none is given.
    public func start(showingDraft: Bool, time: Double, duration: Double, selectedStart: Double?) -> Double {
        if atEnd { return 0 }
        if showingDraft || inPlace { return time >= duration - 0.05 ? 0 : time }
        return selectedStart ?? 0
    }
}
