import CoreMedia
import Foundation

/// Cuts and trims waiting their turn. Each one reads the video's frames before it can be made, so a second click can
/// arrive before the first is finished. They are made one at a time, in order, and none is dropped.
public struct TimelineCutQueue: Sendable {
    public struct Cut: Equatable, Sendable {
        public let file: URL
        /// Where the click was, on `timeline`.
        public let time: Double
        /// The part of the shot to drop once it is cut, or nil for a plain cut.
        public let trimming: TimelineEdits.TrimSide?
        /// The timeline that was on screen at the click.
        public let timeline: TimelineEdits
        /// `Workspace.navigationRevision` at the click, to tell whether the playhead has been moved since.
        public let revision: Int

        public init(file: URL, time: Double, trimming: TimelineEdits.TrimSide? = nil, timeline: TimelineEdits,
                    revision: Int = 0) {
            self.file = file
            self.time = time
            self.trimming = trimming
            self.timeline = timeline
            self.revision = revision
        }

        /// Where the footage that was clicked is on `current`, after the edits made since. Nil when it has gone.
        public func time(on current: TimelineEdits, sourceDuration: CMTime) -> Double? {
            guard current != timeline else { return time }
            return TimelineRetimingMap(from: timeline, to: current, sourceDuration: sourceDuration).newTime(time)
        }
    }

    private var waiting: [Cut] = []
    private var isWorking = false

    public init() {}

    /// Adds a cut. True when nothing is working through the queue, so the caller must start.
    public mutating func add(_ cut: Cut) -> Bool {
        waiting.append(cut)
        defer { isWorking = true }
        return !isWorking
    }

    /// The next cut to make, or nil when there are none left and the work is over.
    public mutating func next() -> Cut? {
        guard !waiting.isEmpty else {
            isWorking = false
            return nil
        }
        return waiting.removeFirst()
    }

    /// Drops the cuts still waiting, when the video can't be read or another clip is open. Returns how many.
    @discardableResult
    public mutating func clear() -> Int {
        defer { waiting = [] }
        return waiting.count
    }
}
