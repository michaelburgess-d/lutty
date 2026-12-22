import CoreImage
import CoreMedia
import CryptoKit
import Foundation
import os
import LuttyTestSupport
import Testing
@testable import LuttyCore

/// Shared RAW previews, poster turns, remembered segments and the full preview folder. No media is decoded.
@Suite(.fastTest, .timeLimit(.minutes(1)))
struct PreviewPipelineTests {
    private final class Developer: Sendable {
        private let calls = OSAllocatedUnfairLock(initialState: [String]())

        var names: [String] { calls.withLock { $0 } }

        /// Records the call and returns how many there have been.
        func record(_ url: URL) -> Int {
            calls.withLock {
                $0.append(url.lastPathComponent)
                return $0.count
            }
        }

        /// A picture that weighs 800 bytes in the store.
        static let picture = CIImage(color: .gray).cropped(to: CGRect(x: 0, y: 0, width: 10, height: 10))
    }

    private func withFolder<T>(_ body: (URL) throws -> T) throws -> T {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LuttyPreviewPipeline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        return try body(folder)
    }

    private func file(_ name: String, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try Data(name.utf8).write(to: url)
        return url
    }

    // MARK: RAW previews

    @Test func rawPreviewsAreKeyedByFileAndDevelopSettings() throws {
        try withFolder { folder in
            let raw = try file("a.arw", in: folder)
            let still = try file("a.jpg", in: folder)
            let engine = GradeEngine()
            let developer = Developer()
            let store = RawPreviewStore(byteLimit: 1 << 20) { url, _, _, _ in
                _ = developer.record(url)
                return Developer.picture
            }
            for _ in 0..<2 {
                _ = try store.openStill(raw, using: engine)
                _ = try store.openStill(raw, using: engine, lensCorrection: false)
                _ = try store.openStill(raw, using: engine, input: .cameraRaw)
            }
            #expect(developer.names.count == 3)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_000)],
                                                  ofItemAtPath: raw.path)
            _ = try store.openStill(raw, using: engine)
            #expect(developer.names.count == 4)
            store.clear()
            _ = try store.openStill(raw, using: engine)
            #expect(developer.names.count == 5)
            // Other stills are opened every time, as before.
            for _ in 0..<2 { _ = try store.openStill(still, using: engine) }
            #expect(developer.names.count == 7)
        }
    }
}
