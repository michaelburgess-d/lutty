import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct TimeFormattingTests {
    @Test(arguments: [(3.0, "0:03.0"), (0, "0:00.0"), (9.96, "0:10.0"), (59.96, "1:00.0"), (75.25, "1:15.3"),
                      (-1, "0:00.0"), (.nan, "0:00.0")])
    func tenthsKeepTwoDigitSeconds(_ seconds: Double, _ expected: String) {
        // Never "0: 3.0".
        #expect(LuttyTimeFormat.tenths(seconds) == expected)
    }

    @Test func secondsNeverReachSixty() {
        #expect(LuttyTimeFormat.clock(59.9) == "0:59")
        #expect(LuttyTimeFormat.clock(59.6, rounding: .toNearestOrAwayFromZero) == "1:00")
        #expect(LuttyTimeFormat.centiseconds(59.999) == "01:00.00")
    }
}
