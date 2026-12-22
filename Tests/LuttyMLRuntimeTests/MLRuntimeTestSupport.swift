import Foundation
import os
import SQLite3
import Testing
@testable import LuttyFoundation
@testable import LuttyMLRuntime

/// Stays shut until opened. Everyone who waits then goes on, also those who come later.
final class Gate: Sendable {
    private let state = OSAllocatedUnfairLock<(opened: Bool, waiters: [CheckedContinuation<Void, Never>])>(
        initialState: (false, [])
    )

    var isOpen: Bool { state.withLock { $0.opened } }

    func wait() async {
        await withCheckedContinuation { continuation in
            let isOpen = state.withLock { state -> Bool in
                if !state.opened { state.waiters.append(continuation) }
                return state.opened
            }
            if isOpen { continuation.resume() }
        }
    }

    func open() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            state.opened = true
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        for waiter in waiters { waiter.resume() }
    }
}

func waitUntil(
    timeout: Duration = .seconds(10),
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async -> Bool
) async throws {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !(await condition()) {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for a condition.", sourceLocation: sourceLocation)
        try await Task.sleep(for: .milliseconds(2))
    }
}

/// A folder with two source files and room for an analysis cache.
final class AnalysisFixture {
    let root: URL
    let source: URL
    let otherSource: URL
    let cacheDirectory: URL
    var database: URL { cacheDirectory.appending(path: "index.sqlite") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "lutty-analysis-\(UUID().uuidString)")
        source = root.appending(path: "source.mov")
        otherSource = root.appending(path: "other.mov")
        cacheDirectory = root.appending(path: "cache", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try Data("source".utf8).write(to: source)
        try Data("other".utf8).write(to: otherSource)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func fingerprint(_ url: URL? = nil) throws -> SourceFingerprint {
        try #require(SourceFingerprint(url ?? source))
    }

    func key(_ sample: Int = 1, source: SourceFingerprint? = nil, feature: String = "masks.foreground",
             model: String = "test-model", version: String = "1", parameters: [String: Int]? = nil,
             schema: Int = 1) throws -> AnalysisCacheKey {
        try AnalysisCacheKey(source: source ?? fingerprint(), featureID: feature, modelID: model, modelVersion: version,
                             parameters: parameters ?? ["sample": sample], schemaVersion: schema)
    }

    func stagedFile(_ data: Data) throws -> URL {
        let url = root.appending(path: "staged-\(UUID().uuidString)")
        try data.write(to: url)
        return url
    }

    /// Changes the cache's database behind its back.
    func runSQL(_ sql: String) throws {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        try #require(sqlite3_open_v2(database.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK)
        try #require(sqlite3_exec(connection, sql, nil, nil, nil) == SQLITE_OK)
    }
}
