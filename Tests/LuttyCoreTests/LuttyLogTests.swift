import Foundation
import LuttyCore
import OSLog
import LuttyTestSupport
import Testing

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct LuttyLogTests {
    /// A path keeps its file name and a hash that tells two files apart, and loses every folder and user name.
    @Test func redactPathsInMessageScrubsUserSegments() {
        let home = "/Users/alice"
        let paths = [
            ("/Users/alice", "~#"),
            ("/Users/alice/Documents/SecretClient/clip.mov", "~/…/clip.mov#"),
            ("~/Documents/SecretClient/clip.mov", "~/…/clip.mov#"),
            // Another person's home too.
            ("/Users/bob/Desktop/grade.cube", "~/…/grade.cube#"),
            ("/Volumes/External/SecretClient/shot.arw", "shot.arw#"),
            ("/", "/#"),
        ]
        for (path, prefix) in paths {
            let redacted = LuttyLog.redactedPath(path, homeDirectory: home)
            #expect(redacted.hasPrefix(prefix) && redacted.count > prefix.count, "\(path) gave \(redacted)")
            for secret in ["alice", "bob", "/Users/", "SecretClient", "External", "Desktop"] {
                #expect(!redacted.contains(secret), "\(path) gave \(redacted)")
            }
        }
        #expect(LuttyLog.redactedPath("", homeDirectory: home) == "")
        // Both spellings of one path get one hash.
        #expect(LuttyLog.redactedPath(paths[1].0, homeDirectory: home) == LuttyLog.redactedPath(paths[2].0, homeDirectory: home))

        let message = "Failed reading '/Users/alice/Movies/a.mov' and /Users/bob/Downloads/b.cube (home: /Users/alice)"
        #expect(LuttyLog.redactPaths(in: message, homeDirectory: home)
            == "Failed reading '~/Movies/a.mov' and ~/Downloads/b.cube (home: ~)")

        let line = LuttyLog.formatEntry(date: Date(timeIntervalSince1970: 1_700_000_000), category: "export", level: .error,
                                        message: "Write failed for /Users/alice/Desktop/out.mp4\nerrno=28", homeDirectory: home)
        #expect(line.contains("[export]") && line.contains("[error]"))
        #expect(line.contains("~/Desktop/out.mp4 errno=28"))
        #expect(!line.contains("alice") && !line.contains("\n"))
    }
}
