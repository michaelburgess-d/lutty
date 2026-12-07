import Foundation

/// Scoped temporary directory helper with deterministic RAII cleanup for unit and media tests.
public enum TempDirectory {
    @discardableResult
    public static func withTemporaryDirectory<T>(
        prefix: String = "lutty-test",
        _ body: (URL) throws -> T
    ) throws -> T {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try body(dir)
    }

    @discardableResult
    public static func withTemporaryDirectory<T>(
        prefix: String = "lutty-test",
        _ body: (URL) async throws -> T
    ) async throws -> T {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        return try await body(dir)
    }
}
