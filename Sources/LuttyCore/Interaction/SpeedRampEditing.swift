import Foundation

/// Changing one point of a speed curve, for the pointer, the arrow keys and VoiceOver alike.
extension SpeedRamp {
    /// Points stay this far apart, so each can still be picked up.
    public static let editingSpacing = 0.02

    /// Moves a point. The first and last points keep their place at the ends of the shot and only change speed.
    public static func movingPoint(_ index: Int, in points: [SpeedRampPoint], toFraction fraction: Double,
                                   rate: Double) -> [SpeedRampPoint] {
        guard points.indices.contains(index), fraction.isFinite, rate.isFinite else { return points }
        let place: Double
        if index == 0 {
            place = 0
        } else if index == points.count - 1 {
            place = 1
        } else {
            place = min(points[index + 1].sourceFraction - editingSpacing,
                        max(points[index - 1].sourceFraction + editingSpacing, fraction))
        }
        var moved = points
        moved[index] = SpeedRampPoint(sourceFraction: place, rate: min(maxRate, max(minRate, (rate * 100).rounded() / 100)))
        return moved
    }

    /// The speed some steps faster or slower: 5% each, and never less than 0.01×.
    public static func steppedRate(_ rate: Double, by steps: Int) -> Double {
        rate + Double(steps) * max(0.01, rate * 0.05)
    }

    /// Adds a point on the curve in the middle of its widest gap. Nil when the curve is full or has no room.
    public static func addingPoint(to points: [SpeedRampPoint]) -> [SpeedRampPoint]? {
        guard points.count < maxPoints, let ramp = SpeedRamp(points: points),
              let gap = points.indices.dropFirst().max(by: {
                  points[$0].sourceFraction - points[$0 - 1].sourceFraction
                      < points[$1].sourceFraction - points[$1 - 1].sourceFraction
              }), points[gap].sourceFraction - points[gap - 1].sourceFraction >= 2 * editingSpacing else { return nil }
        let place = (points[gap].sourceFraction + points[gap - 1].sourceFraction) / 2
        let rate = min(maxRate, max(minRate, (ramp.rate(atSourceFraction: place) * 100).rounded() / 100))
        var added = points
        added.insert(SpeedRampPoint(sourceFraction: place, rate: rate), at: gap)
        return added
    }
}
