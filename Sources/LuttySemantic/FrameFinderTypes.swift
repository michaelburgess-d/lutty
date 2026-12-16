import Foundation
import LuttyCore

public enum FrameFinder {}

public enum FrameRanking {}

public struct RankedTime: Sendable {
    public let time: Double
    public let score: Double
    public let reasons: [String]

    public init(
        time: Double,
        score: Double,
        reasons: [String]
    ) {
        self.time = time
        self.score = score
        self.reasons = reasons
    }
}
