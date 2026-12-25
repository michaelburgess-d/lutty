import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation

/// Whether a source can be used at full quality.
public enum CollectionSourceState: String, Codable, Sendable {
    case ready, missing, changed
}

extension CollectionSource {
    /// Reads a few megabytes of the file, so call it off the main thread.
    public func state() -> CollectionSourceState {
        guard FileManager.default.fileExists(atPath: path) else { return .missing }
        return (try? CollectionRevision.of(url)) == revision ? .ready : .changed
    }

    package func requireReady() throws {
        try requireReady(state())
    }

    func requireReady(_ state: CollectionSourceState) throws {
        switch state {
        case .ready: return
        case .missing: throw LuttyError.message("\(name) can’t be found. Connect its disk or find it in Media.")
        case .changed: throw LuttyError.message("\(name) is not the file that was chosen. Restore it, or accept the new one.")
        }
    }
}

// MARK: - Choosing pictures

/// Turns files and frame picks into pictures a collection can hold.
public enum CollectionIntake {
    public static func photo(_ file: URL, showsEdits: Bool = true) throws -> CollectionAddition {
        try requireOwnEdits(file, showsEdits: showsEdits)
        let file = file.mediaFile
        guard MediaFormats.isStill(file) else {
            throw LuttyError.message("\(file.lastPathComponent) is not a photo.")
        }
        let source = CollectionSource(path: path(file), kind: .photo, revision: try CollectionRevision.of(file))
        return CollectionAddition(source: source, placement: CollectionPlacement(sourceID: source.id, showsEdits: showsEdits))
    }

    /// The frames nearest these times in the original film.
    public static func frames(_ film: URL, at times: [Double], showsEdits: Bool = false) async throws -> [CollectionAddition] {
        try requireOwnEdits(film, showsEdits: showsEdits)
        let source = try filmSource(film)
        let timeline = try await VideoFrameTimeline.load(from: film)
        let duration = await timeline.duration
        return try await times.asyncMap { time in
            guard (0..<duration).contains(time),
                  let frame = try await timeline.nearestFrame(to: time, within: 0..<duration, excluding: []) else {
                throw LuttyError.message("\(film.lastPathComponent) has no frame at \(FrameSearch.timecode(max(0, time))).")
            }
            return CollectionAddition(source: source, placement: CollectionPlacement(
                sourceID: source.id, frame: CollectionFrame(value: frame.value, timescale: frame.timescale),
                showsEdits: showsEdits))
        }
    }

    /// Picks from Find Frames, by their exact times in the original film, with the looks and credits they were
    /// reviewed with. `picks` chooses some of them by ID.
    public static func picks(_ film: URL, grade: Grade?, plan input: FramePlan,
                             picks ids: Set<Int>? = nil) async throws -> [CollectionAddition] {
        try requireOwnEdits(film, showsEdits: input.options.edited)
        let plan = try FrameFinder.named(input, source: film)
        if let ids, ids.isEmpty || !ids.isSubset(of: plan.picks.map(\.id)) {
            throw LuttyError.message("Those frames are not in this saved selection.")
        }
        let decision = try await FrameFinder.resolveGrade(film, grade, edited: plan.options.edited)
        guard try FrameFinder.identity(film, grade: decision) == plan.identity else {
            throw LuttyError.message("The film or its edits changed since these frames were found. Find them again.")
        }
        var source = try filmSource(film)
        source.look = plan.options.filmLook
        source.credit = plan.options.credit
        let timeline = try await VideoFrameTimeline.load(from: film)
        let duration = await timeline.duration
        let retimed = plan.options.edited && decision.timeline.hasRetimeEdits
            ? try await timeline.frameMap(for: decision.timeline) : nil
        return try await plan.picks.filter { ids?.contains($0.id) ?? true }.asyncMap { pick in
            // An edited pick's own timestamp is on the edited clock, so it is found again by its place in the film.
            let chosen = CMTime(value: pick.value, timescale: pick.timescale)
            guard let frame = try await timeline.nearestFrame(to: pick.source, within: 0..<duration, excluding: []),
                  plan.options.edited || frame == chosen else {
                throw LuttyError.message("\(film.lastPathComponent) has no frame at \(FrameSearch.timecode(pick.source)).")
            }
            // A blended picture is no single frame of the film, so taking the nearest would give a different one.
            if let retimed, try await timeline.resolvedTick(at: pick.time, map: retimed)?.source != frame {
                throw LuttyError.message("A speed change blends the frame at \(FrameSearch.timecode(pick.time)) with another, so it can’t be kept in a collection.")
            }
            let cues = pick.groups.flatMap { plan.targets[$0].cueIDs }
            return CollectionAddition(source: source, placement: CollectionPlacement(
                sourceID: source.id,
                frame: CollectionFrame(value: frame.value, timescale: frame.timescale,
                                       editedTime: plan.options.edited ? pick.time : nil,
                                       cueIDs: cues.reduce(into: []) { if !$0.contains($1) { $0.append($1) } },
                                       track: cues.isEmpty ? nil : plan.track),
                showsEdits: plan.options.edited, collectionLook: plan.options.bookLook))
        }
    }

    /// The real frame `count` frames later in the film, or earlier when negative. Stops at either end.
    public static func step(_ frame: CollectionFrame, by count: Int, in source: CollectionSource) async throws -> CollectionFrame {
        try source.requireReady()
        let timeline = try await VideoFrameTimeline.load(from: source.url)
        let time = try await timeline.steppedTimestamp(from: CMTime(value: frame.value, timescale: frame.timescale), by: count)
        return CollectionFrame(value: time.value, timescale: time.timescale,
                               editedTime: frame.editedTime.map { $0 + time.seconds - frame.seconds })
    }

    /// Takes the file now at a source's path as the chosen one. For a film, every frame in use must be in it at exactly
    /// the same time, so a different cut is refused.
    public static func accept(_ source: CollectionSource, frames: [CollectionFrame]) async throws -> CollectionRevision {
        guard FileManager.default.fileExists(atPath: source.path) else {
            throw LuttyError.message("\(source.name) can’t be found.")
        }
        if source.kind == .film {
            let timeline = try await VideoFrameTimeline.load(from: source.url)
            let duration = await timeline.duration
            for frame in frames {
                let time = CMTime(value: frame.value, timescale: frame.timescale)
                guard let found = try await timeline.nearestFrame(to: time.seconds, within: 0..<duration, excluding: []),
                      found == time else {
                    throw LuttyError.message("\(source.name) has no frame at exactly \(FrameSearch.timecode(time.seconds)), so it is a different version of the film.")
                }
            }
        }
        return try CollectionRevision.of(source.url)
    }

    /// Collections hold files and draw each with the file's own edits, so a virtual copy would show the original's
    /// instead. Without edits the two are the same picture.
    private static func requireOwnEdits(_ item: URL, showsEdits: Bool) throws {
        guard showsEdits, VirtualCopyKey.isCopy(item.path) else { return }
        throw LuttyError.message("Collections can’t show a virtual copy’s edits yet, so “\(item.itemName)” was left out.")
    }

    private static func filmSource(_ film: URL) throws -> CollectionSource {
        let film = film.mediaFile
        guard MediaFormats.isVideo(film) else { throw LuttyError.message("\(film.lastPathComponent) is not a video.") }
        return CollectionSource(path: path(film), kind: .film, revision: try CollectionRevision.of(film))
    }

    private static func path(_ file: URL) -> String { CanonicalPath.standardized(file.path) }
}

private extension Array {
    func asyncMap<Result>(_ transform: (Element) async throws -> Result) async throws -> [Result] {
        var results: [Result] = []
        results.reserveCapacity(count)
        for element in self {
            try Task.checkCancellation()
            results.append(try await transform(element))
        }
        return results
    }
}

// MARK: - Drawing

/// Draws a collection's pictures the same way for the screen and for a file. It keeps films open between pictures.
public actor CollectionRenderer {
    /// The project's edits for a file, or nil when it has none.
    public typealias Edits = @Sendable (URL) async throws -> Grade?

    private struct SessionKey: Hashable {
        let source: UUID
        let path: String
        let revision: CollectionRevision
        let edited: Bool
    }

    private let edits: Edits
    private let engine = GradeEngine(context: SharedCIContexts.working)
    private var sessions: [SessionKey: (session: FrameSession, credit: FrameCredit?)] = [:]
    /// The file as it was when last checked. Checking all of it again waits until its size or dates change.
    private var verified: [SessionKey: UnifyFileFingerprint] = [:]

    public init(edits: @escaping Edits) {
        self.edits = edits
    }

    /// The picture at full size. `credited` adds the film's title and subtitles after both looks.
    public func image(_ placement: CollectionPlacement, in collection: MediaCollection,
                      credited: Bool = false) async throws -> CIImage {
        try await proofImage(placement, in: collection, credited: credited).image
    }

    /// Renders a picture for a proof slot. When `fillSize` is non-nil, crops around the placement's focal point
    /// before drawing any credits so credits are never cut off. Also returns the full-resolution size after
    /// any crop (and before any `maxLongEdge` downscaling) for effective PPI calculation.
    public func proofImage(
        _ placement: CollectionPlacement,
        in collection: MediaCollection,
        credited: Bool = false,
        fillSize: CGSize? = nil,
        maxLongEdge: Int? = nil
    ) async throws -> (image: CIImage, fullSize: CGSize) {
        guard let source = collection.source(of: placement) else {
            throw LuttyError.message("That picture’s file is not in \(collection.name).")
        }
        let key = SessionKey(source: source.id, path: source.path, revision: source.revision, edited: placement.showsEdits)
        let file = UnifyFileFingerprint.resolved(source.url)
        if file == nil || verified[key] != file {
            sessions[key] = nil
            try source.requireReady()
            verified[key] = file
        }
        if credited { try source.credit?.validate() }
        let looks = collection.looks(for: placement)
        let focal = placement.focalPoint ?? .centre
        let prepare: @Sendable (CIImage) -> (image: CIImage, fullSize: CGSize) = { image in
            let cropped: CIImage
            let fullSize: CGSize
            if let fillSize {
                let result = CollectionProofPageLayout.cropForFill(image, slotSize: fillSize, focalPoint: focal)
                cropped = result.image
                fullSize = result.fullSize
            } else {
                cropped = image
                fullSize = image.extent.size
            }
            let sized = maxLongEdge.map { CollectionProofPageLayout.downscaleIfNeeded(cropped, maxLongEdge: $0) } ?? cropped
            return (sized, fullSize)
        }
        guard source.kind == .film else {
            let still = try await photo(source, showsEdits: placement.showsEdits, looks: looks)
            return prepare(still)
        }
        guard let frame = placement.frame else { throw LuttyError.message("That picture has no frame time.") }
        let session = try await session(source, key: key, credit: credited ? source.credit : nil)
        let pick = try await pick(frame, in: session)
        // An open film may still have a credit that has since been taken away.
        return try await session.proofImage(
            pick,
            film: looks.source,
            book: looks.collection,
            credited: credited && source.credit != nil,
            prepare: prepare
        )
    }

    public func thumbnail(_ placement: CollectionPlacement, in collection: MediaCollection,
                          longEdge: Int = 480) async throws -> CGImage {
        try engine.thumbnail(await image(placement, in: collection), longEdge: longEdge)
    }

    /// Forgets open files, for when a file or its edits changed.
    public func reset() {
        sessions = [:]
        verified = [:]
    }

    private func photo(_ source: CollectionSource, showsEdits: Bool,
                       looks: (source: FrameLook?, collection: FrameLook?)) async throws -> CIImage {
        var grade: Grade
        if showsEdits, let edited = try await edits(source.url) {
            grade = edited
        } else {
            grade = Grade()
            grade.autoMode = .off
            grade.input = PreviewMedia.defaultInput(for: source.url, inherited: nil)
        }
        grade = try await engine.preparedGrade(for: source.url, with: grade)
        var options = FrameOptions()
        options.stillColour = "srgb"
        options.filmLook = looks.source
        options.bookLook = looks.collection
        let treatment = try FrameTreatment(options, matchVideo: false)
        return try autoreleasepool {
            try treatment.render(engine.render(
                try engine.openStill(source.url, lensCorrection: grade.geometry.rawLensCorrection, input: grade.input),
                with: grade))
        }
    }

    private func session(_ source: CollectionSource, key: SessionKey, credit: FrameCredit?) async throws -> FrameSession {
        if let open = sessions[key], credit == nil || open.credit == credit { return open.session }
        var grade: Grade?
        if key.edited {
            grade = try await edits(source.url)
            if grade == nil {
                await PreviewMedia.CameraLogTags.shared.inspect(source.url)
                var unedited = Grade()
                unedited.input = PreviewMedia.defaultInput(for: source.url, inherited: nil)
                grade = unedited
            }
        }
        let decision = try await FrameFinder.resolveGrade(source.url, grade, edited: key.edited)
        let options = FrameOptions(count: 1, edited: key.edited, credit: credit)
        let plan = FramePlan(identity: try FrameFinder.identity(source.url, grade: decision), options: options,
                             targets: [], picks: [])
        let session = try await FrameSession(source.url, grade: grade, plan: plan)
        // A few films stay open. A collection can use more than there is memory to decode at once.
        if sessions.count >= 4 { sessions = [:] }
        sessions[key] = (session, credit)
        return session
    }

    /// Where the frame is on the session's own clock: the film's, or the edited video's.
    private func pick(_ frame: CollectionFrame, in session: FrameSession) async throws -> FramePick {
        let source = CMTime(value: frame.value, timescale: frame.timescale)
        var time = source
        let edits = session.grade.timeline
        if session.options.edited, edits.changesPlayback {
            let map = try await session.timeline.frameMap(for: edits)
            var visible = map.editedTimes(forSourceTime: source).filter { $0 < map.editedDuration }
            // A freeze shows one frame for a while, so keep the moment that was chosen in it.
            if let chosen = frame.editedTime.map({ CMTime(seconds: $0, preferredTimescale: 1_000_000_000) }),
               map.segments.contains(where: {
                   $0.kind == .freeze && $0.sourceStartTime == source && $0.startTime <= chosen && chosen < $0.endTime
               }) {
                visible.append(chosen)
            }
            guard !visible.isEmpty else {
                throw LuttyError.message("This frame is cut from the edited video. Show the original, or choose another frame.")
            }
            visible.sort { distance($0, to: frame) < distance($1, to: frame) }
            if edits.hasRetimeEdits {
                guard let tick = try await tick(showing: source, near: visible, in: map, of: session.timeline) else {
                    throw LuttyError.message("A speed change skips this frame or blends it with another. Show the original, or choose another frame.")
                }
                time = tick
            } else {
                time = visible[0]
            }
            guard map.activeTransition(atEditedTime: time) == nil else {
                throw LuttyError.message("A transition mixes this frame with another. Show the original, or choose another frame.")
            }
        }
        return FramePick(id: 1, requested: time.seconds, time: time.seconds, source: source.seconds,
                         value: time.value, timescale: time.timescale, groups: [0])
    }

    /// The first output frame that shows exactly this source frame. The one starting before it can still show the last.
    private func tick(showing source: CMTime, near times: [CMTime], in map: TimelineTimeMap,
                      of timeline: VideoFrameTimeline) async throws -> CMTime? {
        for shown in times {
            if let tick = try await timeline.resolvedTick(at: shown.seconds, map: map), tick.source == source { return tick.time }
            if let next = await timeline.retimedTime(from: shown.seconds, by: 1, end: map.editedDuration,
                                                     frameDuration: map.conformedFrameRate?.frameDuration),
               let tick = try await timeline.resolvedTick(at: next.seconds, map: map), tick.source == source { return tick.time }
        }
        return nil
    }

    private func distance(_ time: CMTime, to frame: CollectionFrame) -> Double {
        abs(time.seconds - (frame.editedTime ?? 0))
    }
}
