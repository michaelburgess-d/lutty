import AppKit
@preconcurrency import AVFoundation
import CoreImage
import LuttyCore
import SwiftUI

/// The Unify tab: an ordered selection of photos and videos, the options that shape the reel,
/// the storyboard planned from them, preview stills, a draft movie and background exports.
@MainActor
final class UnifyWorkspace: ObservableObject {
    enum Status: Equatable {
        case empty
        case analyzing(done: Int, total: Int)
        case planning
        case ready
        case failed(String)
    }

    enum Draft: Equatable {
        case none
        case rendering(Double)
        case ready
        case failed(String)
    }

    struct Export: Identifiable, Equatable {
        enum State: Equatable {
            case preparing, rendering, completed, cancelled
            case failed(String)

            var isActive: Bool { self == .preparing || self == .rendering }
        }

        let id: UUID
        let job: UUID
        let destination: URL
        var state = State.preparing
        var fraction = 0.0
        var summary: String?
        /// Where the finished movie was saved when that differs from `destination`, and why.
        var savedTo: URL?
        var notice: String?

        /// The file the finished movie is in.
        var output: URL { savedTo ?? destination }
    }

    /// One source as it was when a plan was made: its grade and a fingerprint of that grade.
    struct Source: Hashable {
        let url: URL
        let fingerprint: Data
    }

    /// Everything a plan was made from. Item indices in the plan refer to `sources`.
    struct Prepared {
        let sources: [UnifySource]
        let keys: [Source]
        let options: UnifyOptions
        let items: [UnifyItem]
        let soundtrack: UnifySoundtrack?
        let plan: UnifyPlan
    }

    private struct Snapshot {
        let sources: [UnifySource]
        let keys: [Source]
        let options: UnifyOptions
    }

    @Published private(set) var selection: [URL] = []
    @Published var options = UnifyOptions() {
        didSet { if options != oldValue { scheduleRefresh() } }
    }
    @Published var browserKind = MediaKind.all
    @Published var browserQuery = ""
    @Published private(set) var status = Status.empty
    @Published private(set) var prepared: Prepared?
    @Published private(set) var thumbnails: [Int: CGImage] = [:]
    @Published private(set) var inspectedSegment: Int?
    @Published private(set) var inspectTime = 0.0
    /// The last frame rendered for the storyboard. It stays on screen, marked out of date, while a new storyboard is
    /// prepared or when planning fails, rather than giving way to a spinner.
    @Published private(set) var still: CGImage?
    /// Why the storyboard frame could not be rendered, when it could not.
    @Published private(set) var stillError: String?
    @Published private(set) var draft = Draft.none
    /// Showing the frame instead of the draft also stops the draft's sound. Switching between them keeps the time.
    @Published var showsDraft = false {
        didSet {
            guard showsDraft != oldValue else { return }
            if showsDraft {
                seekPlayer(to: inspectTime)
            } else {
                player.pause()
                playing = false
                renderStill()
            }
        }
    }
    /// Whether the draft is playing, as the player reports it.
    @Published private(set) var playing = false
    @Published private(set) var exports: [Export] = []
    /// Selected files that could not be read or rendered, with the reason. Each can be retried or removed.
    @Published private(set) var issues: [URL: String] = [:]
    /// Why the soundtrack could not be used, when planning failed because of it.
    @Published private(set) var soundtrackIssue: String?
    /// Planning failed after a good storyboard: the storyboard shown is out of date and cannot be played or exported.
    @Published private(set) var isStale = false

    var plan: UnifyPlan? { prepared?.plan }
    let player = AVPlayer()

    /// Supplies each file's current grade and a fingerprint that changes with its saved edits.
    var grades: (([URL]) -> [(grade: Grade, fingerprint: Data)])?

    private let jobs: BackgroundJobs
    private let engine = GradeEngine()
    private var items: [Source: UnifyItem] = [:]
    private var soundtracks: [URL: UnifySoundtrack] = [:]
    private var thumbnailCache: [Data: CGImage] = [:]
    private var refreshTask: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var stillTask: Task<Void, Never>?
    private var draftTask: Task<Void, Never>?
    private var draftJob: UUID?
    private var draftURL: URL?
    private var draftKeys: (keys: [Source], options: UnifyOptions)?
    private var exportTasks: [UUID: Task<Void, Never>] = [:]
    /// Draft renders by job until they finish, including discarded ones still removing their files.
    private var draftTasks: [UUID: Task<Void, Never>] = [:]
    /// A still render is under way, so the frame on screen may be for an earlier time or storyboard.
    private var stillPending = false
    /// Every storyboard poster has been rendered or has failed.
    private var thumbnailsSettled = false
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    private static let draftRoot = FileManager.default.temporaryDirectory
        .appending(path: "Lutty Unify Drafts", directoryHint: .isDirectory)
    /// This app instance's drafts. Other running instances keep their own folders.
    private let draftFolder: URL
    /// The Unify tab's model once it has been created, so quitting can describe its work without creating it.
    private(set) static weak var loaded: UnifyWorkspace?

    init(jobs: BackgroundJobs) {
        self.jobs = jobs
        draftFolder = Self.draftRoot.appending(path: "\(getpid())-\(UUID().uuidString)", directoryHint: .isDirectory)
        Self.removeAbandonedDrafts()
        Self.loaded = self
        // The player reports time jumps and every start and stop through this observer as well as playback progress.
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 15), queue: .main) {
            [weak self] time in
            MainActor.assumeIsolated { self?.playerDidTick(time) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: nil, queue: .main) { [weak self] note in
            // Other players post this too; only the draft's item counts.
            let sender = (note.object as? AVPlayerItem).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let self, let sender, let item = self.player.currentItem, ObjectIdentifier(item) == sender else { return }
                self.draftDidPlayToEnd()
            }
        }
    }

    /// Remove draft folders left by instances that are no longer running, and loose drafts from earlier versions
    /// that have not been touched for an hour. Folders of running instances are left alone.
    private static func removeAbandonedDrafts() {
        let manager = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .contentModificationDateKey]
        guard let entries = try? manager.contentsOfDirectory(at: draftRoot, includingPropertiesForKeys: keys) else { return }
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: Set(keys))
            if values?.isDirectory == true,
               let owner = entry.lastPathComponent.split(separator: "-").first.flatMap({ pid_t($0) }), owner > 0 {
                if kill(owner, 0) == 0 || errno == EPERM { continue }
            } else if (values?.contentModificationDate ?? .distantPast) > Date().addingTimeInterval(-3600) {
                continue
            }
            try? manager.removeItem(at: entry)
        }
    }

    // MARK: Selection

    func contains(_ url: URL) -> Bool { selection.contains(url) }

    func position(of url: URL) -> Int? { selection.firstIndex(of: url).map { $0 + 1 } }

    func toggle(_ url: URL) {
        if let index = selection.firstIndex(of: url) { selection.remove(at: index) } else { selection.append(url) }
        scheduleRefresh()
    }

    func add(_ urls: [URL]) {
        let new = urls.filter { !selection.contains($0) }
        guard !new.isEmpty else { return }
        selection += new
        scheduleRefresh()
    }

    func remove(_ url: URL) {
        selection.removeAll { $0 == url }
        issues[url] = nil
        scheduleRefresh()
    }

    /// Remove several files at once, such as every selected file outside the current folder.
    func remove(_ urls: [URL]) {
        let removed = Set(urls)
        guard selection.contains(where: removed.contains) else { return }
        selection.removeAll { removed.contains($0) }
        for url in removed { issues[url] = nil }
        scheduleRefresh()
    }

    func clear() {
        guard !selection.isEmpty else { return }
        selection = []
        issues = [:]
        scheduleRefresh()
    }

    /// Move `url` into `target`'s place, as a drop onto `target` does: dragged later it lands just after `target`,
    /// dragged earlier just before it, so a drop on the next or last source always moves it.
    func move(_ url: URL, onto target: URL) {
        guard url != target, let from = selection.firstIndex(of: url), let to = selection.firstIndex(of: target) else { return }
        var reordered = selection
        reordered.remove(at: from)
        reordered.insert(url, at: to)
        selection = reordered
        scheduleRefresh()
    }

    /// Move `url` to sit just before `target`, or to the end when `target` is nil.
    func move(_ url: URL, before target: URL?) {
        guard url != target, let from = selection.firstIndex(of: url) else { return }
        var reordered = selection
        reordered.remove(at: from)
        let to = target.flatMap { reordered.firstIndex(of: $0) } ?? reordered.endIndex
        reordered.insert(url, at: to)
        guard reordered != selection else { return }
        selection = reordered
        scheduleRefresh()
    }

    func move(_ url: URL, by offset: Int) {
        guard let from = selection.firstIndex(of: url) else { return }
        let to = min(max(0, from + offset), selection.count - 1)
        guard to != from else { return }
        selection.remove(at: from)
        selection.insert(url, at: to)
        scheduleRefresh()
    }

    var stillCount: Int { selection.count(where: GradeEngine.isStill) }
    var videoCount: Int { selection.count(where: GradeEngine.isVideo) }

    // MARK: Options

    /// Choose a style and return its pacing, transitions, motion, target length and clip audio to the style's recipe.
    /// A Before / After or Beat Sync choice the user made explicitly is kept until they reset it, unless the chosen
    /// style is that feature, since choosing the Before / After or Beat Sync style asks for it.
    func choose(_ style: UnifyStyle) {
        var next = options
        next.style = style
        let beforeAfter = style == .beforeAfter ? nil : next.beforeAfter
        let beatSync = style == .beatSync ? nil : next.beatSync
        Self.clearStyleOverrides(&next)
        next.beforeAfter = beforeAfter
        next.beatSync = beatSync
        options = next
    }

    /// Return every style-driven option, including Before / After and Beat Sync, to the current style's recipe.
    func useStyleDefaults() {
        var next = options
        Self.clearStyleOverrides(&next)
        options = next
    }

    var usesStyleDefaults: Bool {
        var defaults = options
        Self.clearStyleOverrides(&defaults)
        return defaults == options
    }

    private static func clearStyleOverrides(_ options: inout UnifyOptions) {
        options.photoSeconds = nil
        options.maxClipSeconds = nil
        options.transition = nil
        options.transitionSeconds = nil
        options.motion = nil
        options.targetSeconds = nil
        options.beforeAfter = nil
        options.beatSync = nil
        options.audio.clipAudio = .style
        options.audio.noiseReduction = nil
    }

    // MARK: Planning

    /// Re-read grades and plan again. Call when the tab appears, since edits happen on other tabs.
    func refresh() { scheduleRefresh(after: .zero) }

    private func scheduleRefresh(after delay: Duration = .milliseconds(160), force: Bool = false) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.rebuild(force: force)
        }
    }

    /// Read a failed file again, or every file with a problem when `url` is nil, and plan again.
    func retry(_ url: URL? = nil) {
        let targets = Set(url.map { [$0] } ?? Array(issues.keys))
        items = items.filter { !targets.contains($0.key.url) }
        for target in targets { issues[target] = nil }
        if url == nil, soundtrackIssue != nil { retrySoundtrack() }
        thumbnailCache.removeAll()
        stillError = nil
        scheduleRefresh(after: .zero, force: true)
    }

    /// Check and analyze the soundtrack again, for example after replacing the file.
    func retrySoundtrack() {
        if let url = options.audio.soundtrack { soundtracks[url] = nil }
        soundtrackIssue = nil
        scheduleRefresh(after: .zero, force: true)
    }

    /// A file could not be read during analysis or rendering.
    private struct ItemFailure: LocalizedError {
        let names: [String]
        var errorDescription: String? {
            let subject = names.count == 1 ? names[0] : "\(names.count) files"
            return "Could not read \(subject). Retry, or remove \(names.count == 1 ? "it" : "them") from the video."
        }
    }

    /// The soundtrack could not be checked or analyzed.
    private struct SoundtrackFailure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func snapshot(draft: Bool = false) -> Snapshot {
        let resolved = grades?(selection) ?? selection.map { _ in (Grade(), Data()) }
        var options = options
        options.draft = draft
        return Snapshot(sources: zip(selection, resolved).map { UnifySource(url: $0, grade: $1.grade) },
                        keys: zip(selection, resolved).map { Source(url: $0, fingerprint: $1.fingerprint) },
                        options: options)
    }

    private func rebuild(force: Bool = false) async {
        let snapshot = snapshot()
        let selected = Set(selection)
        if issues.keys.contains(where: { !selected.contains($0) }) { issues = issues.filter { selected.contains($0.key) } }
        guard !snapshot.sources.isEmpty else {
            publish(nil)
            still = nil
            stillError = nil
            isStale = false
            soundtrackIssue = nil
            status = .empty
            return
        }
        if !force, let prepared, prepared.keys == snapshot.keys, prepared.options == snapshot.options {
            isStale = false
            if status != .ready { status = .ready }
            return
        }
        // A different order, selection or grade makes the storyboard stale; options only re-plan. The last frame
        // stays on screen, marked out of date, until the new storyboard has one.
        if prepared != nil, prepared?.keys != snapshot.keys { publish(nil) }
        do {
            let next = try await prepare(snapshot, reporting: true)
            guard !Task.isCancelled else { return }
            soundtrackIssue = nil
            isStale = false
            publish(next)
            status = .ready
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            soundtrackIssue = (error as? SoundtrackFailure)?.message
            // Keep the last good storyboard visible but out of date. Its draft no longer matches what would be
            // exported, so it goes, and playing or exporting waits for a plan that succeeds.
            if prepared != nil {
                isStale = true
                discardDraft()
            }
            status = .failed(error.localizedDescription)
        }
    }

    /// Analyze the sources not yet measured with their current grade, then plan. Analysis is cached per file and grade.
    private func prepare(_ snapshot: Snapshot, reporting: Bool) async throws -> Prepared {
        try snapshot.options.validate()
        let missing = snapshot.keys.indices.filter { items[snapshot.keys[$0]] == nil }
        // Every file is tried, so one unreadable file is reported alongside any others rather than hiding them.
        var failed: [URL: String] = [:]
        for (done, index) in missing.enumerated() {
            if reporting { status = .analyzing(done: done, total: missing.count) }
            try Task.checkCancellation()
            let key = snapshot.keys[index]
            if items[key] != nil { continue }
            do {
                guard let item = try await Unify.analyze([snapshot.sources[index]]).first else {
                    throw LuttyError.message("\(key.url.lastPathComponent) could not be read.")
                }
                items[key] = item
                if reporting { issues[key.url] = nil }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                failed[key.url] = Self.describe(error, for: key.url)
            }
        }
        if !failed.isEmpty {
            if reporting { issues.merge(failed) { $1 } }
            throw ItemFailure(names: snapshot.keys.map(\.url).filter { failed[$0] != nil }.map(\.lastPathComponent))
        }
        if reporting { status = .planning }
        var soundtrack: UnifySoundtrack?
        if let url = snapshot.options.audio.soundtrack {
            do {
                // Match the CLI: a soundtrack the render cannot mix fails planning, with or without Beat Sync.
                try await Unify.validateSoundtrack(url)
                if snapshot.options.recipe.beatSync {
                    if let cached = soundtracks[url] {
                        soundtrack = cached
                    } else {
                        let analyzed = try await Unify.analyzeSoundtrack(url)
                        soundtracks[url] = analyzed
                        soundtrack = analyzed
                    }
                }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                throw SoundtrackFailure(message: error.localizedDescription)
            }
        }
        try Task.checkCancellation()
        let analyzed = try snapshot.keys.map { key in
            guard let item = items[key] else { throw LuttyError.message("Could not read \(key.url.lastPathComponent).") }
            return item
        }
        let plan = try Unify.plan(items: analyzed, options: snapshot.options, soundtrack: soundtrack)
        return Prepared(sources: snapshot.sources, keys: snapshot.keys, options: snapshot.options, items: analyzed,
                        soundtrack: soundtrack, plan: plan)
    }

    private func publish(_ next: Prepared?) {
        prepared = next
        thumbnails = [:]
        thumbnailTask?.cancel()
        if let draftKeys, draftKeys.keys != next?.keys || draftKeys.options != next?.options { discardDraft() }
        if case .failed = draft { draft = .none }
        guard let next else {
            inspectedSegment = nil
            stillTask?.cancel()
            stillPending = false
            return
        }
        // Frame problems are found again by rendering the new storyboard; analysis problems were cleared by success.
        issues = [:]
        stillError = nil
        if let inspectedSegment, !next.plan.segments.indices.contains(inspectedSegment) { self.inspectedSegment = nil }
        // A new storyboard opens on its first photo or clip rather than a title card or fade-in, which are often black.
        if inspectedSegment == nil, let first = next.plan.segments.first(where: { $0.item != nil }) {
            inspectedSegment = first.index
        }
        inspectTime = min(inspectTime, max(0, next.plan.duration - 1 / Double(next.plan.fps)))
        if let inspectedSegment { inspectTime = Self.posterTime(next.plan.segments[inspectedSegment]) }
        renderStill()
        renderThumbnails(next)
    }

    /// A plain reason for a file that cannot be read, naming a file that is no longer where it was.
    private nonisolated static func describe(_ error: Error, for url: URL) -> String {
        if !FileManager.default.isReadableFile(atPath: url.path) {
            return "\(url.lastPathComponent) can no longer be found. It may have been moved, renamed or deleted."
        }
        return error.localizedDescription
    }

    /// Attribute a frame that could not be rendered to the files it uses: those that are missing, or all of them.
    private func noteFrameFailure(_ error: Error, items indices: [Int], in prepared: Prepared) {
        let urls = Array(Set(indices.filter(prepared.keys.indices.contains).map { prepared.keys[$0].url }))
        let missing = urls.filter { !FileManager.default.isReadableFile(atPath: $0.path) }
        for url in missing.isEmpty ? urls : missing where selection.contains(url) {
            issues[url] = Self.describe(error, for: url)
        }
    }

    private static func itemIndices(_ segments: [UnifyPlan.Segment]) -> [Int] {
        segments.flatMap { [$0.item, $0.backdropItem] }.compactMap { $0 }
    }

    // MARK: Stills

    /// A representative time inside a segment, after any Before / After wipe and clear of its transitions.
    static func posterTime(_ segment: UnifyPlan.Segment) -> Double {
        if let comparison = segment.comparison {
            return segment.start + min(segment.duration * 0.92, comparison.wipeEnd + 0.25)
        }
        return segment.start + segment.duration * 0.55
    }

    /// Show a storyboard segment. While the draft is on screen it jumps there and keeps playing or paused;
    /// otherwise the preview shows the segment's poster frame.
    func inspect(segment index: Int) {
        guard let plan, plan.segments.indices.contains(index) else { return }
        inspectedSegment = index
        if showsDraft, draftIsCurrent {
            seekDraft(to: plan.segments[index].start)
            return
        }
        showsDraft = false
        inspect(time: Self.posterTime(plan.segments[index]))
    }

    /// Move the storyboard time from the slider: the draft when it is on screen, the still otherwise.
    func scrub(to seconds: Double) {
        if showsDraft, draftIsCurrent { seekDraft(to: seconds) } else { inspect(time: seconds) }
    }

    func inspect(time seconds: Double) {
        guard let plan else { return }
        inspectTime = min(max(0, seconds), max(0, plan.duration - 1 / Double(plan.fps)))
        if let index = inspectedSegment, plan.segments.indices.contains(index),
           !(plan.segments[index].start...plan.segments[index].end).contains(inspectTime) {
            inspectedSegment = plan.activeSegments(at: inspectTime).last?.index
        } else if inspectedSegment == nil {
            inspectedSegment = plan.activeSegments(at: inspectTime).last?.index
        }
        renderStill()
    }

    private func renderStill() {
        stillTask?.cancel()
        guard let prepared else {
            stillPending = false
            return
        }
        stillPending = true
        let time = inspectTime
        let engine = engine
        stillTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let result: Result<CGImage?, Error>
            do {
                result = .success(try await Self.frame(prepared.sources, prepared.plan, prepared.options, at: time,
                                                       longEdge: 1600, engine: engine))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.prepared?.plan == prepared.plan else { return }
            self.stillPending = false
            switch result {
            case let .success(image):
                // An empty frame keeps the previous still rather than blanking the preview.
                if let image { self.still = image }
                self.stillError = nil
            case let .failure(error):
                if error is CancellationError { return }
                let active = prepared.plan.activeSegments(at: time)
                self.stillError = active.compactMap(\.item).first.flatMap { item in
                    prepared.keys.indices.contains(item) ? Self.describe(error, for: prepared.keys[item].url) : nil
                } ?? error.localizedDescription
                self.noteFrameFailure(error, items: Self.itemIndices(active), in: prepared)
            }
        }
    }

    private func renderThumbnails(_ prepared: Prepared) {
        thumbnailTask?.cancel()
        let engine = engine
        var options = prepared.options
        options.title = nil
        options.endCard = nil
        options.audio = .init()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let shared = (try? encoder.encode(options)) ?? Data()
        let keys = prepared.plan.segments.map { segment -> Data in
            var normalized = segment
            normalized.index = 0
            normalized.start = 0
            normalized.item = nil
            normalized.backdropItem = nil
            normalized.audio = nil
            var key = (try? encoder.encode(normalized)) ?? Data()
            key += shared
            for item in [segment.item, segment.backdropItem].compactMap({ $0 }) where prepared.keys.indices.contains(item) {
                key += prepared.keys[item].fingerprint
            }
            return key
        }
        var cached: [Int: CGImage] = [:]
        for (index, key) in keys.enumerated() { cached[index] = thumbnailCache[key] }
        thumbnails = cached
        thumbnailsSettled = false
        thumbnailTask = Task { [weak self] in
            for segment in prepared.plan.segments where cached[segment.index] == nil {
                guard !Task.isCancelled else { return }
                let image: CGImage?
                do {
                    image = try await Self.frame(prepared.sources, prepared.plan, prepared.options,
                                                 at: Self.posterTime(segment), longEdge: 320, engine: engine)
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError), let self,
                          self.prepared?.plan == prepared.plan else { continue }
                    self.noteFrameFailure(error, items: Self.itemIndices([segment]), in: prepared)
                    continue
                }
                guard !Task.isCancelled, let self, self.prepared?.plan == prepared.plan, let image else { continue }
                if self.thumbnailCache.count > 400 { self.thumbnailCache.removeAll() }
                self.thumbnailCache[keys[segment.index]] = image
                self.thumbnails[segment.index] = image
            }
            guard !Task.isCancelled, let self else { return }
            self.thumbnailsSettled = true
            self.objectWillChange.send()
        }
    }

    /// Whether a UI capture would show a settled Unify tab: nothing analysing or planning, and the preview frame
    /// and the first storyboard posters have arrived or failed.
    var isSettledForCapture: Bool {
        if case .rendering = draft { return false }
        switch status {
        case .analyzing, .planning: return false
        case .empty: return selection.isEmpty
        case .failed: return true
        case .ready:
            guard let prepared, !stillPending, still != nil || stillError != nil else { return false }
            return thumbnailsSettled || prepared.plan.segments.prefix(6).allSatisfy { segment in
                thumbnails[segment.index] != nil || Self.itemIndices([segment]).contains { item in
                    prepared.keys.indices.contains(item) && issues[prepared.keys[item].url] != nil
                }
            }
        }
    }

    private nonisolated static func frame(_ sources: [UnifySource], _ plan: UnifyPlan, _ options: UnifyOptions,
                                          at seconds: Double, longEdge: CGFloat, engine: GradeEngine) async throws -> CGImage? {
        let image = try await Unify.frame(sources: sources, plan: plan, options: options, at: seconds, engine: engine)
        try Task.checkCancellation()
        let extent = image.extent
        guard extent.width > 0, extent.height > 0 else { return nil }
        let scale = min(1, longEdge / max(extent.width, extent.height))
        let scaled = image.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale)))
        let bounds = CGRect(x: 0, y: 0, width: (extent.width * scale).rounded(), height: (extent.height * scale).rounded())
        return engine.context.createCGImage(scaled, from: bounds, format: .RGBA8, colorSpace: GradeEngine.sRGB)
    }

    // MARK: Draft playback

    var draftIsCurrent: Bool {
        !isStale && draft == .ready && draftKeys?.keys == prepared?.keys && draftKeys?.options == prepared?.options
    }

    /// Whether the storyboard can be played or exported: a plan exists and is not out of date.
    var canRender: Bool { plan != nil && !isStale }

    var canTogglePlayback: Bool {
        guard canRender else { return false }
        if case .rendering = draft { return false }
        return true
    }

    /// Play or pause, as Space and the preview's play button do. Paused, playback resumes where the draft stopped;
    /// from the still, it starts at the selected segment. Without a current draft, one is rendered first.
    func togglePlayback() {
        guard canTogglePlayback, let plan else { return }
        if showsDraft, draftIsCurrent, playing {
            player.pause()
            playing = false
            return
        }
        let start: Double
        if showsDraft, draftIsCurrent {
            start = inspectTime >= plan.duration - 0.05 ? 0 : inspectTime
        } else if let index = inspectedSegment, plan.segments.indices.contains(index),
                  plan.segments.first(where: { $0.item != nil })?.index != index {
            start = plan.segments[index].start
        } else {
            start = 0
        }
        playDraft(from: start)
    }

    /// Render a half-size draft of the current storyboard to a private preview file and play it from `start`.
    func playDraft(from start: Double = 0) {
        guard canRender else { return }
        if draftIsCurrent {
            showsDraft = true
            seekDraft(to: start)
            player.play()
            playing = true
            return
        }
        discardDraft()
        let full = snapshot()
        let snapshot = snapshot(draft: true)
        let title = "Unify Draft · \(options.style.title)"
        let job = jobs.start(title, kind: .unify, detail: "Preparing") { [weak self] in self?.draftTask?.cancel() }
        draftJob = job
        draftKeys = (full.keys, full.options)
        draft = .rendering(0)
        draftTask = Task { [weak self] in
            guard let self else { return }
            let folder = self.draftFolder
            let output = folder.appending(path: UUID().uuidString + ".mp4")
            defer {
                if self.draftJob == job { self.draftJob = nil }
                self.draftTasks[job] = nil
            }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let prepared = try await self.prepare(snapshot, reporting: false)
                self.jobs.run(job, detail: "Rendering draft")
                _ = try await Unify.render(sources: prepared.sources, plan: prepared.plan, options: prepared.options,
                                           to: output) { [weak self] fraction in
                    await self?.reportDraft(fraction, job: job)
                }
                try Task.checkCancellation()
                guard self.draftJob == job else { throw CancellationError() }
                self.draftURL = output
                self.draft = .ready
                self.jobs.finish(job, detail: "Ready to play")
                self.player.replaceCurrentItem(with: AVPlayerItem(url: output))
                self.showsDraft = true
                self.seekDraft(to: start)
                self.player.play()
                self.playing = true
            } catch {
                try? FileManager.default.removeItem(at: output)
                let cancelled = error is CancellationError || Task.isCancelled
                self.jobs.finish(job, state: cancelled ? .cancelled : .failed,
                                 detail: cancelled ? nil : error.localizedDescription)
                if self.draftJob == job {
                    self.draftKeys = nil
                    self.draft = cancelled ? .none : .failed(error.localizedDescription)
                }
            }
        }
        draftTasks[job] = draftTask
    }

    func cancelDraft() {
        if let draftJob { jobs.cancel(draftJob) }
        draftTask?.cancel()
    }

    private func reportDraft(_ fraction: Double, job: UUID) {
        guard draftJob == job else { return }
        draft = .rendering(fraction)
        jobs.updateFraction(job, fraction: fraction, detail: "Rendering draft")
    }

    /// Stop and delete the draft; it no longer matches the storyboard.
    private func discardDraft() {
        if let draftJob {
            jobs.cancel(draftJob)
            self.draftJob = nil
        }
        draftTask?.cancel()
        draftTask = nil
        player.pause()
        player.replaceCurrentItem(with: nil)
        if let draftURL { try? FileManager.default.removeItem(at: draftURL) }
        draftURL = nil
        draftKeys = nil
        showsDraft = false
        playing = false
        draft = .none
    }

    func pausePlayback() {
        player.pause()
        playing = false
    }

    private func seekPlayer(to seconds: Double) {
        guard player.currentItem != nil else { return }
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero,
                    toleranceAfter: .zero)
    }

    /// Move the draft to `seconds` and keep the readout and selected segment with it.
    private func seekDraft(to seconds: Double) {
        guard let plan else { return }
        let time = min(max(0, seconds), plan.duration)
        inspectTime = time
        inspectedSegment = plan.activeSegments(at: time).last?.index
        seekPlayer(to: time)
    }

    /// Follow the draft: the time readout, slider and selected segment track the player while it is on screen.
    private func playerDidTick(_ time: CMTime) {
        let isPlaying = player.timeControlStatus != .paused
        if playing != isPlaying { playing = isPlaying }
        guard showsDraft, draftIsCurrent, let plan, time.seconds.isFinite else { return }
        let seconds = min(max(0, time.seconds), plan.duration)
        if abs(seconds - inspectTime) > 0.001 { inspectTime = seconds }
        let segment = plan.activeSegments(at: seconds).last?.index
        if inspectedSegment != segment { inspectedSegment = segment }
    }

    /// At the end the preview returns to the last photo or clip's poster rather than the end card or a black frame,
    /// and the next play starts from the beginning.
    private func draftDidPlayToEnd() {
        playing = false
        guard let plan else { return }
        showsDraft = false
        seekPlayer(to: 0)
        if let last = plan.segments.last(where: { $0.item != nil }) ?? plan.segments.last {
            inspect(segment: last.index)
        }
    }

    // MARK: Export

    var hasActiveExport: Bool { exports.contains { $0.state.isActive } }

    func chooseExportDestination(defaultFolder: URL?) {
        let panel = NSSavePanel()
        panel.title = "Export Unify Video"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(options.style.title.replacingOccurrences(of: " / ", with: "-")) Unify.mp4"
        panel.directoryURL = defaultFolder ?? URL.moviesDirectory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let destination = url.pathExtension.lowercased() == "mp4" ? url : url.appendingPathExtension("mp4")
        // The save panel's replace confirmation authorizes replacing this exact file, not whatever later takes its name.
        export(to: destination, authorizing: Self.existingFile(destination))
    }

    /// The identity of an existing destination, `.none` when there is nothing there, or nil when it cannot be replaced.
    private static func existingFile(_ url: URL) -> UnifyFileIdentity?? {
        var info = stat()
        guard lstat(url.standardizedFileURL.path, &info) == 0 else { return .some(nil) }
        return UnifyFileIdentity.regularFile(at: url.standardizedFileURL).map { .some($0) }
    }

    /// Render the current storyboard at full size to `destination` as a background job. A new destination is
    /// written exclusively. An existing file is replaced only when it is still the file present when the
    /// user chose it, and it stays in place until the new movie is finished.
    func export(to destination: URL) {
        export(to: destination, authorizing: Self.existingFile(destination))
    }

    private func export(to destination: URL, authorizing existing: UnifyFileIdentity??) {
        let target = destination.standardizedFileURL
        func refuse(_ message: String) {
            exports.insert(Export(id: UUID(), job: UUID(), destination: target, state: .failed(message)), at: 0)
            if exports.count > 12 { exports.removeLast(exports.count - 12) }
        }
        if exports.contains(where: { $0.state.isActive && $0.destination == target }) {
            return refuse("Another Unify export is already writing this file.")
        }
        guard let authorized = existing else {
            return refuse("\(target.lastPathComponent) is not a regular file and cannot be replaced.")
        }
        guard !isStale else {
            return refuse("The storyboard is out of date. Fix the problem shown above, then export again.")
        }
        let snapshot = snapshot()
        guard !snapshot.sources.isEmpty else { return }
        let protected = snapshot.sources.map(\.url) + [snapshot.options.audio.soundtrack].compactMap { $0 }
        if let authorized, protected.contains(where: {
            $0.standardizedFileURL == target || UnifyFileIdentity.resolved($0) == authorized
        }) {
            return refuse("\(target.lastPathComponent) is used by this video and cannot be replaced.")
        }
        let id = UUID()
        let job = jobs.start("Unify · \(target.lastPathComponent)", kind: .unify, detail: "Preparing") { [weak self] in
            self?.exportTasks[id]?.cancel()
        }
        exports.insert(Export(id: id, job: job, destination: target), at: 0)
        if exports.count > 12 { exports.removeLast(exports.count - 12) }
        exportTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { self.exportTasks[id] = nil }
            let outcome: UnifyExportOutcome
            do {
                let prepared: Prepared
                if let current = self.prepared, current.keys == snapshot.keys, current.options == snapshot.options {
                    prepared = current
                } else {
                    prepared = try await self.prepare(snapshot, reporting: false)
                }
                self.updateExport(id) { $0.state = .rendering }
                self.jobs.run(job, detail: "Rendering")
                outcome = try await Unify.export(sources: prepared.sources, plan: prepared.plan, options: prepared.options,
                                                 to: target, authorized: authorized) { [weak self] fraction in
                    await self?.reportExport(id, job: job, fraction: fraction)
                }
            } catch {
                // Nothing was published: the core removed its private staging and never touched the destination.
                let cancelled = error is CancellationError || Task.isCancelled
                self.updateExport(id) { $0.state = cancelled ? .cancelled : .failed(error.localizedDescription) }
                self.jobs.finish(job, state: cancelled ? .cancelled : .failed,
                                 detail: cancelled ? nil : error.localizedDescription)
                return
            }
            // Published. A cancellation arriving after this point is too late to undo, so report success.
            // A movie saved under another name is still a finished export: say where it went and why.
            let summary = Self.summary(outcome.result)
            let saved = outcome.result.url.standardizedFileURL
            self.updateExport(id) {
                $0.state = .completed
                $0.fraction = 1
                $0.summary = summary
                if saved != target {
                    $0.savedTo = saved
                    $0.notice = outcome.redirected ?? "Saved as \(saved.lastPathComponent)."
                }
            }
            if saved != target {
                self.jobs.finish(job, detail: "Saved as \(saved.lastPathComponent) · \(summary)")
            } else {
                self.jobs.finish(job, detail: summary)
            }
        }
    }

    /// True while an export or draft render is running or still cleaning up.
    var hasActiveWork: Bool { !exportTasks.isEmpty || !draftTasks.isEmpty }
    var hasActiveExportWork: Bool { !exportTasks.isEmpty }
    var hasActiveDraftWork: Bool { !draftTasks.isEmpty }

    /// Cancel every export and draft render and wait until each has removed its partial files.
    func cancelAllWork() async {
        for export in exports where export.state.isActive { cancelExport(export.id) }
        if let draftJob { jobs.cancel(draftJob) }
        let running = Array(exportTasks.values) + Array(draftTasks.values)
        for task in running { task.cancel() }
        for task in running { await task.value }
        player.replaceCurrentItem(with: nil)
        playing = false
        if let draftURL { try? FileManager.default.removeItem(at: draftURL) }
        try? FileManager.default.removeItem(at: draftFolder)
    }

    func cancelExport(_ id: UUID) {
        guard let export = exports.first(where: { $0.id == id }), export.state.isActive else { return }
        jobs.cancel(export.job)
        exportTasks[id]?.cancel()
    }

    func dismissExport(_ id: UUID) {
        exports.removeAll { $0.id == id && !$0.state.isActive }
    }

    private func reportExport(_ id: UUID, job: UUID, fraction: Double) {
        updateExport(id) { $0.fraction = fraction }
        jobs.updateFraction(job, fraction: fraction, detail: "Rendering")
    }

    private func updateExport(_ id: UUID, _ change: (inout Export) -> Void) {
        guard let index = exports.firstIndex(where: { $0.id == id }) else { return }
        change(&exports[index])
    }

    private static func summary(_ result: UnifyResult) -> String {
        let size = ByteCountFormatter.string(fromByteCount: result.fileSize, countStyle: .file)
        return "\(result.width)×\(result.height) · \(UnifyFormat.duration(result.duration)) · " +
            (result.hasAudio ? "with audio" : "silent") + " · \(size)"
    }
}

enum UnifyFormat {
    static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "–" }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let whole = Int(seconds.rounded())
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func seconds(_ value: Double) -> String { String(format: "%.1f s", value) }

    /// "1 photo", "3 photos".
    static func count(_ value: Int, _ noun: String) -> String { "\(value) \(noun)\(value == 1 ? "" : "s")" }
}
