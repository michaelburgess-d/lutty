import Foundation
import Testing
@testable import LuttyCore

@Test func gopassLooksUpTheLuttyEntryBeforeTheFallback() async throws {
    let fixture = try GopassFixture("""
        [ "$1" = show ] && [ "$2" = --password ] && [ "$3" = --nofuzzysearch ] && [ "$4" = --nosync ] || exit 2
        case "$5" in
          lutty/openrouter-api-key) printf '%s\n' 'fixture-primary' ;;
          openrouter/api-key) printf '%s\n' 'fixture-fallback' ;;
          *) exit 2 ;;
        esac
        """)
    defer { fixture.remove() }
    let key = try await fixture.read()
    #expect(key == "fixture-primary")
}

@Test func gopassFallsBackOnlyWhenThePreferredEntryIsMissing() async throws {
    let fixture = try GopassFixture("""
        case "$5" in
          lutty/openrouter-api-key) echo 'Entry is not in the password store' >&2; exit 1 ;;
          openrouter/api-key) printf '%s\r\n' 'fixture-fallback' ;;
          *) exit 2 ;;
        esac
        """)
    defer { fixture.remove() }
    let key = try await fixture.read()
    #expect(key == "fixture-fallback")
}

@Test func gopassReportsMissingAndSanitizesUnlockErrors() async throws {
    let missing = try GopassFixture("echo 'Entry is not in the password store' >&2; exit 1")
    let failed = try GopassFixture("""
        case "$5" in
          lutty/openrouter-api-key) echo 'Unlock failed with fixture-private-log' >&2; exit 1 ;;
          openrouter/api-key) printf '%s\n' 'fixture-fallback' ;;
          *) exit 2 ;;
        esac
        """)
    defer {
        missing.remove()
        failed.remove()
    }
    await #expect(throws: GopassCredential.Failure.missing) { _ = try await missing.read() }
    do {
        _ = try await failed.read()
        Issue.record("The preferred entry failed to unlock.")
    } catch {
        #expect((error as? GopassCredential.Failure) == .unlock)
        #expect(!error.localizedDescription.contains("fixture-private-log"))
    }
}

@Test func gopassRejectsOversizedPasswordsAndStopsOnTimeoutOrCancellation() async throws {
    let oversized = try GopassFixture("""
        i=0
        while [ "$i" -lt 1100 ]; do
          printf x
          i=$((i + 1))
        done
        """)
    let slow = try GopassFixture("exec /bin/sleep 30")
    defer {
        oversized.remove()
        slow.remove()
    }
    await #expect(throws: GopassCredential.Failure.invalid) { _ = try await oversized.read() }
    await #expect(throws: GopassCredential.Failure.timeout) { _ = try await slow.read(timeout: .milliseconds(120)) }
    let lookup = Task { try await slow.read(timeout: .seconds(5)) }
    try await Task.sleep(for: .milliseconds(80))
    lookup.cancel()
    await #expect(throws: CancellationError.self) { _ = try await lookup.value }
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

    func read(timeout: Duration = .seconds(3)) async throws -> String {
        try await GopassCredential.read(executable: executable, environment: [:], timeout: timeout)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}
