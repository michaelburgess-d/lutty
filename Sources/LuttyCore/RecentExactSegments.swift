import Foundation
import LuttyFoundation

/// Timeline segments already snapped to a clip's samples, for the clips opened last. Returning to one of them needs
/// no second read of the file. Only values are kept, so no asset stays open.
package struct RecentExactSegments {
    static let capacity = 8

    private var entries: [(file: UnifyFileFingerprint, timeline: TimelineEdits, segments: [TimelineSegment])] = []

    package init() {}

    /// `timeline` must be the same value the segments were stored for, and `file` the clip as it is now.
    package mutating func segments(of file: UnifyFileFingerprint, for timeline: TimelineEdits) -> [TimelineSegment]? {
        guard let index = entries.firstIndex(where: { $0.file == file && $0.timeline == timeline }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.segments
    }

    package mutating func insert(_ segments: [TimelineSegment], of file: UnifyFileFingerprint,
                                 for timeline: TimelineEdits) {
        entries.removeAll { $0.file == file && $0.timeline == timeline }
        entries.append((file, timeline, segments))
        if entries.count > Self.capacity { entries.removeFirst() }
    }
}
