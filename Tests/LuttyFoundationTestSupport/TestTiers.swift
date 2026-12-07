import Foundation
import Testing

extension Tag {
    @Tag public static var media: Self
}

// SwiftPM's name filters can be combined with either tier on supported toolchains.
extension Trait where Self == ConditionTrait {
    public static var fastTest: Self {
        .enabled(if: ProcessInfo.processInfo.environment["LUTTY_TEST_TIER"] != "media")
    }

    public static var mediaTest: Self {
        .enabled(if: ["media", "all"].contains(ProcessInfo.processInfo.environment["LUTTY_TEST_TIER"] ?? "fast"))
    }
}
