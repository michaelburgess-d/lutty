import CoreMedia
import Foundation

extension VideoFrameTimeline {
    /// Walk out from the presentation cursor, so VFR clips use real samples. Only
    /// search past the closest samples when two requests land on the same frame.
    package func nearestFrame(to seconds: Double, within bounds: Range<Double>,
                              excluding used: Set<Double>) throws -> CMTime? {
        var left = try steppedTimestamp(from: seconds, by: 0)
        var right = try steppedTimestamp(from: seconds, by: 1)
        var canLeft = true
        var canRight = right != left
        for _ in 0...(used.count + 2) {
            try Task.checkCancellation()
            canLeft = canLeft && left.seconds >= bounds.lowerBound
            canRight = canRight && right.seconds < bounds.upperBound
            if !canLeft && !canRight { break }
            let earlier = canLeft && (!canRight || seconds - left.seconds <= right.seconds - seconds + 1e-10)
            let candidate = earlier ? left : right
            if bounds.contains(candidate.seconds), !used.contains(candidate.seconds) { return candidate }
            if earlier {
                left = try steppedTimestamp(from: candidate, by: -1)
                canLeft = left < candidate
            } else {
                right = try steppedTimestamp(from: candidate, by: 1)
                canRight = right > candidate
            }
        }
        return nil
    }
}

extension TimelineSegment {
    package func frameSourceTime(_ seconds: Double) -> Double { sourceTime(at: seconds) }
}
