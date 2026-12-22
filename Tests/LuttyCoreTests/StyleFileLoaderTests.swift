import Foundation
import Testing
@testable import LuttyCore

@Suite(.fastTest, .timeLimit(.minutes(1)))
struct StyleFileLoaderTests {
    private func withFolder(_ body: (URL) async throws -> Void) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyStyleFileLoader-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await body(folder)
    }

    /// A size-2 cube with its own title, or a file that does not parse.
    private func style(_ name: String, valid: Bool = true, in folder: URL) throws -> URL {
        let url = folder.appending(path: name).standardizedFileURL
        let rows = (0..<8).map { "\($0 & 1) \($0 >> 1 & 1) \($0 >> 2)" }.joined(separator: "\n")
        try Data((valid ? "TITLE \"\(name)\"\nLUT_3D_SIZE 2\n\(rows)\n" : "not a table").utf8).write(to: url)
        return url
    }

    private func summary(_ outcomes: [StyleFileLoader.Outcome]) -> [String] {
        outcomes.map { outcome in
            let name = outcome.file.lastPathComponent
            switch outcome.result {
            case .success(let cube): return "\(name) loaded \(cube.title)"
            case .failure(let error): return "\(name) failed \(error.localizedDescription)"
            }
        }
    }

    /// The one-at-a-time loop this replaced.
    private func serial(_ files: [URL], known: Set<URL>, library: [URL]) async -> [String] {
        var known = known
        var outcomes: [StyleFileLoader.Outcome] = []
        for file in files where !known.contains(file) {
            let revision = UnifyFileFingerprint.resolved(file)
            do {
                let cube = try await Cube.load(file: file, library: library)
                known.insert(file)
                outcomes.append(.init(file: file, revision: revision, result: .success(cube)))
            } catch {
                outcomes.append(.init(file: file, revision: revision, result: .failure(error)))
            }
        }
        return summary(outcomes)
    }

    @Test func outcomesMatchTheSerialLoop() async throws {
        try await withFolder { folder in
            let good = try (0..<9).map { try style("Look \($0).cube", in: folder) }
            let bad = try style("Broken.cube", valid: false, in: folder)
            let missing = folder.appending(path: "Missing.cube").standardizedFileURL
            // Repeats: a loaded file is skipped, a failed one is tried again in its place in the list.
            let files = [good[3], bad, good[0], good[3], missing, bad] + good + [missing]
            let known: Set<URL> = [good[5]]
            let expected = await serial(files, known: known, library: files)
            for width in [1, 2, 4, 20] {
                let outcomes = await StyleFileLoader.load(files, known: known, library: files, width: width) { true }
                #expect(summary(outcomes) == expected)
                #expect(outcomes.allSatisfy { ($0.revision == nil) == ($0.file == missing) })
            }
            let none = await StyleFileLoader.load([], known: [], library: []) { true }
            #expect(none.isEmpty)
        }
    }

    @Test func stoppingKeepsTheOutcomesBeforeIt() async throws {
        try await withFolder { folder in
            let files = try (0..<8).map { try style("Look \($0).cube", in: folder) }
            var asked = 0
            let outcomes = await StyleFileLoader.load(files, known: [], library: files) {
                asked += 1
                return asked <= 3
            }
            #expect(outcomes.map(\.file) == Array(files.prefix(3)))
        }
    }
}
