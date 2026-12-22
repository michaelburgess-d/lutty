import CoreMedia
import Foundation
import LuttyCore
import LuttyProject

extension URL {
    /// The path a library stores its rows under.
    var libraryKey: String { LibraryPathKey.normalizedFilePath(path) }
}

extension LibraryMutationBatch {
    /// One edit, to be recognised by its look.
    static func edit(_ look: String, for url: URL) -> LibraryMutationBatch {
        var batch = LibraryMutationBatch()
        batch.setEdit(LibrarySnapshot.Edit(look: look, strength: 0.5), forFilePath: url.path)
        return batch
    }
}

extension LibraryStore {
    func look(of url: URL) async throws -> String? {
        try loadFiles([url.libraryKey]).edits[url.libraryKey]?.look
    }
}

extension ClipMoments {
    /// One moment that the person kept.
    static func sample(label: String = "Peak") throws -> ClipMoments {
        var moments = ClipMoments()
        try moments.upsert(try Moment(
            sourceTime: CMTime(seconds: 1.5, preferredTimescale: 600),
            sourceStart: CMTime(seconds: 1.0, preferredTimescale: 600),
            sourceEnd: CMTime(seconds: 2.0, preferredTimescale: 600),
            origin: .user, score: 0.95, reasons: [.manual], state: .kept, label: label))
        return moments
    }
}

extension EnhanceRecord {
    static func declining(_ step: EnhanceStep) -> EnhanceRecord {
        var record = EnhanceRecord()
        record.setDeclined([step], to: true)
        return record
    }
}
