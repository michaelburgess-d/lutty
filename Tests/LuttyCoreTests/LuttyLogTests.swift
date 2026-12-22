import Foundation
import LuttyCore
import OSLog
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LuttyLogTests {
    @Test func redactedPathStripsHomeDirectoryAndUsername() {
        let home = "/Users/alice"

        let homeItself = LuttyLog.redactedPath("/Users/alice", homeDirectory: home)
        #expect(homeItself.hasPrefix("~#"))
        #expect(!homeItself.contains("alice"))
        #expect(!homeItself.contains("/Users/"))

        let nested = LuttyLog.redactedPath("/Users/alice/Documents/SecretClient/clip.mov", homeDirectory: home)
        #expect(nested.hasPrefix("~/…/clip.mov#"))
        #expect(!nested.contains("alice"))
        #expect(!nested.contains("SecretClient"))
        #expect(!nested.contains("/Users/"))

        // Another user's home directory is also redacted even when it differs from active homeDirectory.
        let otherUser = LuttyLog.redactedPath("/Users/bob/Desktop/grade.cube", homeDirectory: home)
        #expect(otherUser.hasPrefix("~/…/grade.cube#"))
        #expect(!otherUser.contains("bob"))
        #expect(!otherUser.contains("/Users/"))

        // Tilde input resolves to the same deterministic hash as the full home path.
        let tilde = LuttyLog.redactedPath("~/Documents/SecretClient/clip.mov", homeDirectory: home)
        #expect(tilde == nested)
    }

    @Test func redactedPathHandlesExternalRootAndEmptyPaths() {
        let external = LuttyLog.redactedPath(URL(fileURLWithPath: "/Volumes/External/Project/shot.arw"))
        #expect(external.hasPrefix("shot.arw#"))
        #expect(!external.contains("External"))
        #expect(!external.contains("Project"))

        let root = LuttyLog.redactedPath("/")
        #expect(root.hasPrefix("/#"))

        #expect(LuttyLog.redactedPath("") == "")
    }

    @Test func redactPathsInMessageScrubsUserSegments() {
        let home = "/Users/alice"
        let message = "Failed reading '/Users/alice/Movies/a.mov' and /Users/bob/Downloads/b.cube (home: /Users/alice)"
        let redacted = LuttyLog.redactPaths(in: message, homeDirectory: home)
        #expect(!redacted.contains("alice"))
        #expect(!redacted.contains("bob"))
        #expect(!redacted.contains("/Users/"))
        #expect(redacted == "Failed reading '~/Movies/a.mov' and ~/Downloads/b.cube (home: ~)")
    }

    @Test func formatEntryIncludesTimestampCategoryLevelAndRedactedSingleLineMessage() {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let formatted = LuttyLog.formatEntry(
            date: date,
            category: "export",
            level: .error,
            message: "Write failed for /Users/alice/Desktop/out.mp4\nerrno=28",
            homeDirectory: "/Users/alice"
        )
        #expect(formatted.contains("[export]"))
        #expect(formatted.contains("[error]"))
        #expect(formatted.contains("~/Desktop/out.mp4 errno=28"))
        #expect(!formatted.contains("alice"))
        #expect(!formatted.contains("\n"))
    }
}
