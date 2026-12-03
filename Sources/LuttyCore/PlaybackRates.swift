public enum PlaybackRates {
    public static let forward = [0.1, 0.33, 1, 1.5, 2, 3]

    public static func forwardStep(from speed: Double, by steps: Int) -> Double {
        guard steps != 0 else { return speed }
        let magnitude = abs(speed)
        let index = forward.indices.min { abs(forward[$0] - magnitude) < abs(forward[$1] - magnitude) } ?? 2
        let offset = min(forward.count, max(-forward.count, steps))
        return forward[min(forward.count - 1, max(0, index + offset))]
    }
}
