import CoreImage
import Foundation
import LuttyAudio
import LuttyCore
import LuttyFoundation
import os

/// One version of a reel for live playback: the export's plan, sources and options at half size.
public struct UnifyLiveReel: Sendable {
    public let id = UUID()
    let configuration: UnifyCompositor.Configuration
    /// One value per source that changes with its file or its grade.
    let revisions: [Data]

    public var plan: UnifyPlan { configuration.plan }

    /// `plan` is the export's own plan. A reel's size affects nothing else in it.
    public init(sources: [UnifySource], plan: UnifyPlan, options: UnifyOptions, revisions: [Data],
                engine: GradeEngine) throws {
        var options = options
        options.draft = true
        var plan = plan
        let size = options.outputSize
        plan.width = Int(size.width)
        plan.height = Int(size.height)
        configuration = try .init(sources: sources, plan: plan, options: options, engine: engine)
        self.revisions = revisions
    }

    func revision(of item: Int) -> Data? {
        revisions.indices.contains(item) ? revisions[item] : nil
    }
}

extension UnifyPlan {
    /// Where this plan shows what `earlier` showed at `seconds`, so an edit doesn't move someone who is watching.
    /// A clip keeps its moment, and a photo or card how long it has been up. When that shot has gone, the time stays.
    public func time(following seconds: Double, in earlier: UnifyPlan) -> Double {
        let frame = 1 / Double(max(1, fps))
        func clamped(_ time: Double) -> Double { min(max(0, time), max(0, duration - frame)) }
        guard let shown = earlier.activeSegments(at: seconds).last else { return clamped(seconds) }
        func isSameShot(_ segment: Segment) -> Bool { segment.kind == shown.kind && segment.source == shown.source }
        let earlierCopies = earlier.segments.prefix { $0.index != shown.index }.count(where: isSameShot)
        let copies = segments.filter(isSameShot)
        let moved = copies.first { $0.shotID != nil && $0.shotID == shown.shotID }
        guard let match = moved ?? copies.dropFirst(earlierCopies).first ?? copies.last else { return clamped(seconds) }
        var local = seconds - shown.start
        if match.kind == .clip, let then = shown.sourceStart, let now = match.sourceStart { local += then - now }
        return clamped(match.start + min(max(0, local), max(0, match.duration - frame)))
    }
}

/// Photos graded and sized for live playback, so starting again or crossing a cut doesn't grade them again.
final class UnifyPhotoCache: Sendable {
    /// Everything a prepared photo depends on.
    struct Key: Equatable, Sendable {
        let revision: Data
        let grading: UnifyPlan.Grading?
        let look: UnifyLook?
        let isCompared: Bool
        let framing: UnifyOptions.Framing
        let width: Int
        let height: Int
    }

    /// Bitmap-backed images, which never change once made.
    struct Picture: @unchecked Sendable {
        let after: CIImage
        let afterFill: CIImage?
        let before: CIImage?
        let beforeFill: CIImage?

        var bytes: Int {
            [after, afterFill, before, beforeFill].compactMap { $0?.extent }
                .reduce(0) { $0 + Int($1.width) * Int($1.height) * 4 }
        }
    }

    private let revisions: [Data]
    private let store: Store

    /// The pictures themselves, shared by every version of the reel.
    final class Store: Sendable {
        let limit: Int
        /// Least recently used first.
        fileprivate let entries = OSAllocatedUnfairLock(initialState: [(key: Key, picture: Picture)]())

        init(limit: Int = 400 << 20) { self.limit = limit }

        func removeAll() { entries.withLock { $0.removeAll() } }
    }

    init(_ store: Store, for reel: UnifyLiveReel) {
        self.store = store
        revisions = reel.revisions
    }

    /// How many photos of this size fit, leaving room for those of the version before.
    static func capacity(of store: Store, for plan: UnifyPlan) -> Int {
        let compared = plan.segments.contains { $0.comparison != nil }
        let bytes = Double(plan.width * plan.height * 4) * pow(UnifyCompositor.maximumZoom, 2) * (compared ? 2 : 1)
        return max(4, Int(Double(store.limit) * 0.7 / max(1, bytes)))
    }

    func key(for segment: UnifyPlan.Segment, item: Int, in compositor: UnifyCompositor) -> Key? {
        guard revisions.indices.contains(item) else { return nil }
        return Key(revision: revisions[item], grading: segment.grading, look: segment.look,
                   isCompared: segment.comparison != nil, framing: compositor.options.framing,
                   width: compositor.plan.width, height: compositor.plan.height)
    }

    func picture(for key: Key) -> Picture? {
        store.entries.withLock { entries in
            guard let index = entries.firstIndex(where: { $0.key == key }) else { return nil }
            let entry = entries.remove(at: index)
            entries.append(entry)
            return entry.picture
        }
    }

    func insert(_ picture: Picture, for key: Key) {
        let limit = store.limit
        store.entries.withLock { entries in
            entries.removeAll { $0.key == key }
            entries.append((key, picture))
            var bytes = entries.reduce(0) { $0 + $1.picture.bytes }
            while bytes > limit, entries.count > 1 { bytes -= entries.removeFirst().picture.bytes }
        }
    }
}

/// The normalised level of each clip in a live reel, measured once with the export's own measurement.
actor UnifyLiveLevels {
    /// Everything a level depends on.
    private struct Key: Equatable {
        let revision: Data
        let sourceStart: Double?
        let sourceDuration: Double?
        let duration: Double
        let edits: AudioEdits
    }

    private static let limit = 256
    /// One clip at a time. Playing waits for at most the clip being measured.
    private let queue = MediaReaderQueue("unify.live.levels")
    private var entries: [(key: Key, task: Task<Double, any Error>)] = []

    func gain(of segment: UnifyPlan.Segment, in reel: UnifyLiveReel) async throws -> Double {
        guard let item = segment.item, let revision = reel.revision(of: item) else { return 1 }
        let configuration = reel.configuration
        guard segment.audio?.normalizeLoudness ?? configuration.options.audio.normalize else { return 1 }
        let source = configuration.sources[item]
        let edits = UnifyAudioMixer.combined(source.grade.audio, segment.audio ?? AudioEdits())
        let key = Key(revision: revision, sourceStart: segment.sourceStart, sourceDuration: segment.sourceDuration,
                      duration: segment.duration, edits: edits.loudnessSource)
        if let known = entries.first(where: { $0.key == key }) { return try await known.task.value }
        let task = Task { [queue] in try await Self.measure(source, segment: segment, edits: edits, on: queue) }
        entries.append((key, task))
        if entries.count > Self.limit { entries.removeFirst() }
        do {
            return try await task.value
        } catch {
            entries.removeAll { $0.key == key }
            throw error
        }
    }

    private static func measure(_ source: UnifySource, segment: UnifyPlan.Segment, edits: AudioEdits,
                                on queue: isolated MediaReaderQueue) async throws -> Double {
        let clip = try await UnifyClip(source.url, timeline: source.grade.timeline)
        guard !clip.audio.isEmpty else { return 1 }
        return try UnifyAudioMixer.loudnessGain(clip: clip, segment: segment, edits: edits)
    }
}
