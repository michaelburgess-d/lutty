import CryptoKit
import Foundation

/// A review bookmark, independent of the original and any exported still.
public struct MotionSelection: Codable, Equatable, Sendable {
    public enum Playback: String, Codable, CaseIterable, Sendable { case once, loop, bounce }
    public var playback = Playback.once
    public var seconds: Double?
    public var frame: Int?

    public init() {}

    public struct Store: Sendable {
        private let file: URL

        /// Include every member in capture order so a regrouped burst cannot
        /// silently transfer a frame index to another photograph.
        public init(ids: [String], directory: URL = CameraFolders.base("LUTTY_STATE_DIR", or: .applicationSupportDirectory)) {
            let digest = SHA256.hash(data: Data(ids.joined(separator: "\0").utf8)).map { String(format: "%02x", $0) }.joined()
            file = directory.appending(path: "motion").appending(path: (ids.count > 1 ? "burst-" : "movie-") + digest + ".json")
        }

        public func read() throws -> MotionSelection {
            do { return try JSONDecoder().decode(MotionSelection.self, from: Data(contentsOf: file)) }
            catch CocoaError.fileReadNoSuchFile { return MotionSelection() }
        }

        public func save(_ selection: MotionSelection) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(selection).write(to: file, options: .atomic)
        }
    }
}
