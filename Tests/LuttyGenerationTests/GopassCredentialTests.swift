import Foundation
import Testing
@testable import LuttyCore
@testable import LuttyGeneration

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassLooksUpTheLuttyEntryBeforeTheFallback() async throws {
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

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassFallsBackOnlyWhenThePreferredEntryIsMissing() async throws {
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

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassReportsMissingAndSanitizesUnlockErrors() async throws {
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

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassRejectsOversizedPasswordsAndStopsOnTimeoutOrCancellation() async throws {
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

@Test(.fastTest, .timeLimit(.minutes(1))) func gopassLoadsRotatedCredentialsForEveryAuthenticatedRequest() async throws {
    let fixture = try GopassFixture("""
        if [ -s "$LUTTY_TEST_KEY_FILE" ]; then
          /bin/cat "$LUTTY_TEST_KEY_FILE"
        else
          echo 'Fixture password store is locked' >&2
          exit 1
        fi
        """)
    defer { fixture.remove() }
    let stored = fixture.directory.appending(path: "fixture-key")
    try Data("testing-first\n".utf8).write(to: stored)
    let transport = KeyUsageFixture()
    let service = try GenerationService(apiKey: nil, directory: fixture.directory, transport: transport,
                                        loadAPIKey: {
        try await GopassCredential.read(executable: fixture.executable,
                                       environment: ["LUTTY_TEST_KEY_FILE": stored.path], timeout: .seconds(2))
    })
    #expect(try await service.keyUsage().limitUSD == 1)
    try Data("testing-rotated\n".utf8).write(to: stored)
    #expect(try await service.keyUsage().limitUSD == 2)
    try FileManager.default.removeItem(at: stored)
    await #expect(throws: GopassCredential.Failure.unlock) { _ = try await service.keyUsage() }
    #expect(await transport.requests == 2)
}

private actor KeyUsageFixture: GenerationTransport {
    private(set) var requests = 0

    func send(_ request: URLRequest, maximumBytes: Int, allowRedirects: Bool) async throws -> GenerationHTTPResponse {
        requests += 1
        #expect(request.url?.path == "/api/v1/key")
        #expect(!allowRedirects)
        let limit = switch request.value(forHTTPHeaderField: "Authorization") {
        case "Bearer testing-first": 1
        case "Bearer testing-rotated": 2
        default: 0
        }
        return .init(status: 200, body: Data("{\"data\":{\"limit\":\(limit)}}".utf8))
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

    func read(timeout: Duration = .seconds(3)) async throws -> String {
        try await GopassCredential.read(executable: executable, environment: [:], timeout: timeout)
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}
