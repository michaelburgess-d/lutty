import Foundation
import LuttyTestSupport
import Testing
@testable import LuttyCore
@testable import LuttyGeneration

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassReportsMissingAndSanitizesUnlockErrors() async throws {
    let missing = "echo 'Entry is not in the password store' >&2; exit 1"
    let fallback = "printf '%s\\r\\n' 'fixture-fallback'"
    let locked = "echo 'Unlock failed with fixture-private-log' >&2; exit 1"
    // What gopass does for the preferred entry and for the fallback, and what comes of it.
    let cases: [(preferred: String, fallback: String, result: Result<String, GopassCredential.Failure>)] = [
        ("printf '%s\\n' 'fixture-primary'", fallback, .success("fixture-primary")),
        (missing, fallback, .success("fixture-fallback")),
        (missing, missing, .failure(.missing)),
        // Only a missing entry leads to the other one.
        (locked, fallback, .failure(.unlock)),
    ]
    let fixture = try GopassFixture("""
        [ "$1" = show ] && [ "$2" = --password ] && [ "$3" = --nofuzzysearch ] && [ "$4" = --nosync ] || exit 2
        case "$5" in
          lutty/openrouter-api-key) eval "$PREFERRED" ;;
          openrouter/api-key) eval "$FALLBACK" ;;
          *) exit 2 ;;
        esac
        """)
    defer { fixture.remove() }
    for (preferred, fallback, expected) in cases {
        let result: Result<String, GopassCredential.Failure>
        do {
            result = .success(try await fixture.read(["PREFERRED": preferred, "FALLBACK": fallback]))
        } catch let error as GopassCredential.Failure {
            result = .failure(error)
            #expect(!error.localizedDescription.contains("fixture-private-log"))
        }
        #expect(result == expected, "\(preferred), then \(fallback)")
    }
}

private struct GopassFixture {
    let directory: URL
    let executable: URL

    init(_ script: String) throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "lutty-gopass-\(UUID().uuidString)")
        executable = directory.appending(path: "gopass")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(("#!/bin/sh\n" + script + "\n").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    }

    func read(_ environment: [String: String]) async throws -> String {
        try await GopassCredential.read(executable: executable, environment: environment, timeout: .seconds(10))
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}
