import Foundation
import Testing
@testable import LuttyFoundation

@Suite(.timeLimit(.minutes(1)))
struct ConcurrentMapTests {
    @Test func keepsOrderForEveryLength() {
        for count in [0, 1, 7, 31, 32, 33, 1_000] {
            let values = Array(0..<count)
            #expect(concurrentMap(values) { "\($0 * 3)" } == values.map { "\($0 * 3)" })
        }
    }

    @Test func standardizedPathsMatchFoundation() {
        let paths = [
            "/", "/a", "/a/", "/a//b", "/a/./b", "/a/../b", "/a/b/..", "/a/.hidden", "/a/b..c", "/a/b.jpg", "relative/x",
            "/private/tmp/x", "/private/var/x", "/private/other/x", "/privateer/x", "/tmp/x", "/var/x", "/Volumes/A b/c",
            "/a/é.jpg", "/a/e\u{301}.jpg", "/a/%20.jpg", "/a/b?c#d;e", "~/x", "",
        ]
        for path in paths {
            #expect(CanonicalPath.standardized(path) == URL(fileURLWithPath: path).standardizedFileURL.path, "\(path)")
        }
        #expect(CanonicalPath.isStandardized("/Users/a/IMG_0001.jpg"))
    }
}
