import Foundation

/// One shot or clip read from mounted card volumes, with the files on disk that belong to it.
public struct VolumeCardEntry: Sendable {
    /// One media file on a mounted card. Never an `.LRF` proxy or hidden file.
    public struct File: Sendable {
        public var url: URL
        public var kind: CardFile.Kind
        public var size: UInt64

        public var name: String { url.lastPathComponent }
        public var stem: String { url.deletingPathExtension().lastPathComponent }
        public var path: String { url.path(percentEncoded: false) }

        public init(url: URL, kind: CardFile.Kind, size: UInt64) {
            self.url = url
            self.kind = kind
            self.size = size
        }
    }

    public var item: RollItem
    public var files: [File]

    public init(item: RollItem, files: [File]) {
        self.item = item
        self.files = files
    }
}

public extension VolumeRoll {
    /// Every photo and clip across all mounted volumes, oldest first, using the same metadata and IDs as `items()`.
    func cardEntries() async throws -> [VolumeCardEntry] {
        try await offThread {
            let groups = try self.groups()
            var index = RollIndex<[VolumeRoll.File]>()
            index.add(try self.read(groups))
            return index.items.compactMap { item -> VolumeCardEntry? in
                guard let files = index[item.id] else { return nil }
                return VolumeCardEntry(
                    item: item,
                    files: files.map { VolumeCardEntry.File(url: $0.url, kind: $0.kind, size: $0.size) }
                )
            }.sorted {
                ($0.item.taken, $0.item.name, $0.files.first?.path ?? "")
                    < ($1.item.taken, $1.item.name, $1.files.first?.path ?? "")
            }
        }
    }

    /// Copies one file from a mounted card into `folder` and verifies it with `VerifiedCopy`.
    func pull(_ file: VolumeCardEntry.File, into folder: URL,
              progress: (@Sendable (PullProgress) -> Void)? = nil) async throws -> PulledFile {
        guard CardFile.safeName(file.name) != nil else {
            throw CameraError.card("The card has a file name Lutty cannot use.")
        }
        let copy = try await VerifiedCopy(from: file.url)
        return try await copy.run(into: folder, progress: progress)
    }
}
