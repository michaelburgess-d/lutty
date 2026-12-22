import Foundation

/// Tells a tap of a key from a hold, for a key that acts when tapped and shows a tool while held.
/// The tool shows from the key press and a tap acts on release, so neither waits for a timer.
public struct TapOrHold: Equatable, Sendable {
    /// Held longer than this, letting go only puts the tool away.
    public static let longestTap: TimeInterval = 0.3

    private let pressedAt: TimeInterval
    private var toolUsed = false

    public init(pressedAt: TimeInterval) {
        self.pressedAt = pressedAt
    }

    /// Call when the tool did something while the key was down.
    public mutating func useTool() { toolUsed = true }

    /// Whether letting go now is a tap.
    public func isTap(releasedAt: TimeInterval) -> Bool {
        !toolUsed && releasedAt - pressedAt <= Self.longestTap
    }
}
