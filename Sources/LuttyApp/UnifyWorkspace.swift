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
    @Published private(set) var still: CGImage?
    @Published private(set) var draft = Draft.none
    /// Showing the frame instead of the draft also stops the draft's sound.
    @Published var showsDraft = false {
        didSet { if !showsDraft { player.pause() } }
    }
    @Published private(set) var exports: [Export] = []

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

    private static let draftFolder = FileManager.default.temporaryDirectory
        .appending(path: "Lutty Unify Drafts", directoryHint: .isDirectory)

    init(jobs: BackgroundJobs) {
        self.jobs = jobs
        try? FileManager.default.removeItem(at: Self.draftFolder)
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
        scheduleRefresh()
    }

    func clear() {
        guard !selection.isEmpty else { return }
        selection = []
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

    /// Choose a style and return every style-driven option to that style's recipe.
    func choose(_ style: UnifyStyle) {
        var next = options
        next.style = style
        next.photoSeconds = nil
        next.maxClipSeconds = nil
        next.transition = nil
        next.transitionSeconds = nil
        next.motion = nil
        next.targetSeconds = nil
        next.beforeAfter = nil
        next.beatSync = nil
        next.audio.clipAudio = .style
        next.audio.noiseReduction = nil
        options = next
    }

    var usesStyleDefaults: Bool {
        var defaults = options
        defaults.photoSeconds = nil
        defaults.maxClipSeconds = nil
        defaults.transition = nil
        defaults.transitionSeconds = nil
        defaults.motion = nil
        defaults.targetSeconds = nil
        defaults.beforeAfter = nil
        defaults.beatSync = nil
        defaults.audio.clipAudio = .style
        defaults.audio.noiseReduction = nil
        return defaults == options
    }

    // MARK: Planning

    /// Re-read grades and plan again. Call when the tab appears, since edits happen on other tabs.
    func refresh() { scheduleRefresh(after: .zero) }

    private func scheduleRefresh(after delay: Duration = .milliseconds(160)) {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            await self.rebuild()
        }
    }

    private func snapshot(draft: Bool = false) -> Snapshot {
        let resolved = grades?(selection) ?? selection.map { _ in (Grade(), Data()) }
        var options = options
        options.draft = draft
        return Snapshot(sources: zip(selection, resolved).map { UnifySource(url: $0, grade: $1.grade) },
                        keys: zip(selection, resolved).map { Source(url: $0, fingerprint: $1.fingerprint) },
                        options: options)
    }

    private func rebuild() async {
        let snapshot = snapshot()
        guard !snapshot.sources.isEmpty else {
            publish(nil)
            status = .empty
            return
        }
        if let prepared, prepared.keys == snapshot.keys, prepared.options == snapshot.options {
            if status != .ready { status = .ready }
            return
        }
        // A different order, selection or grade makes the storyboard and its frames stale; options only re-plan.
        if prepared != nil, prepared?.keys != snapshot.keys { publish(nil) }
        do {
            let prepared = try await prepare(snapshot, reporting: true)
            guard !Task.isCancelled else { return }
            publish(prepared)
            status = .ready
        } catch is CancellationError {
        } catch {
            guard !Task.isCancelled else { return }
            publish(nil)
            status = .failed(error.localizedDescription)
        }
    }

    /// Analyze the sources not yet measured with their current grade, then plan. Analysis is cached per file and grade.
    private func prepare(_ snapshot: Snapshot, reporting: Bool) async throws -> Prepared {
        try snapshot.options.validate()
        let missing = snapshot.keys.indices.filter { items[snapshot.keys[$0]] == nil }
        for (done, index) in missing.enumerated() {
            if reporting { status = .analyzing(done: done, total: missing.count) }
            try Task.checkCancellation()
            let key = snapshot.keys[index]
            if items[key] != nil { continue }
            guard let item = try await Unify.analyze([snapshot.sources[index]]).first else {
                throw LuttyError.message("Could not read \(key.url.lastPathComponent).")
            }
            items[key] = item
        }
        if reporting { status = .planning }
        var soundtrack: UnifySoundtrack?
        // Match the CLI: a soundtrack the render cannot mix fails planning, with or without Beat Sync.
        if let url = snapshot.options.audio.soundtrack { try await Unify.validateSoundtrack(url) }
        if snapshot.options.recipe.beatSync, let url = snapshot.options.audio.soundtrack {
            if let cached = soundtracks[url] {
                soundtrack = cached
            } else {
                let analyzed = try await Unify.analyzeSoundtrack(url)
                soundtracks[url] = analyzed
                soundtrack = analyzed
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
            still = nil
            stillTask?.cancel()
            return
        }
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

    // MARK: Stills

    /// A representative time inside a segment, after any Before / After wipe and clear of its transitions.
    static func posterTime(_ segment: UnifyPlan.Segment) -> Double {
        if let comparison = segment.comparison {
            return segment.start + min(segment.duration * 0.92, comparison.wipeEnd + 0.25)
        }
        return segment.start + segment.duration * 0.55
    }

    func inspect(segment index: Int) {
        guard let plan, plan.segments.indices.contains(index) else { return }
        inspectedSegment = index
        showsDraft = false
        inspect(time: Self.posterTime(plan.segments[index]))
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
        guard let prepared else { return }
        let time = inspectTime
        let engine = engine
        stillTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled else { return }
            let image = try? await Self.frame(prepared.sources, prepared.plan, prepared.options, at: time,
                                              longEdge: 1600, engine: engine)
            guard !Task.isCancelled, let self, self.prepared?.plan == prepared.plan else { return }
            self.still = image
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
        thumbnailTask = Task { [weak self] in
            for segment in prepared.plan.segments where cached[segment.index] == nil {
                guard !Task.isCancelled else { return }
                let image = try? await Self.frame(prepared.sources, prepared.plan, prepared.options,
                                                  at: Self.posterTime(segment), longEdge: 320, engine: engine)
                guard !Task.isCancelled, let self, self.prepared?.plan == prepared.plan, let image else { continue }
                if self.thumbnailCache.count > 400 { self.thumbnailCache.removeAll() }
                self.thumbnailCache[keys[segment.index]] = image
                self.thumbnails[segment.index] = image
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

    var draftIsCurrent: Bool { draft == .ready && draftKeys?.keys == prepared?.keys && draftKeys?.options == prepared?.options }

    /// Render a half-size draft of the current storyboard to a private preview file and play it.
    func playDraft() {
        if draftIsCurrent {
            showsDraft = true
            player.seek(to: .zero)
            player.play()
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
            let output = Self.draftFolder.appending(path: UUID().uuidString + ".mp4")
            defer {
                if self.draftJob == job { self.draftJob = nil }
                self.draftTasks[job] = nil
            }
            do {
                try FileManager.default.createDirectory(at: Self.draftFolder, withIntermediateDirectories: true)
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
                self.player.play()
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
        draft = .none
    }

    func pausePlayback() { player.pause() }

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
            if let redirected = outcome.redirected {
                self.updateExport(id) { $0.state = .failed(redirected) }
                self.jobs.finish(job, state: .failed, detail: redirected)
                return
            }
            let summary = Self.summary(outcome.result)
            self.updateExport(id) {
                $0.state = .completed
                $0.fraction = 1
                $0.summary = summary
            }
            self.jobs.finish(job, detail: summary)
        }
    }

    /// True while an export or draft render is running or still cleaning up.
    var hasActiveWork: Bool { !exportTasks.isEmpty || !draftTasks.isEmpty }

    /// Cancel every export and draft render and wait until each has removed its partial files.
    func cancelAllWork() async {
        for export in exports where export.state.isActive { cancelExport(export.id) }
        if let draftJob { jobs.cancel(draftJob) }
        let running = Array(exportTasks.values) + Array(draftTasks.values)
        for task in running { task.cancel() }
        for task in running { await task.value }
        player.replaceCurrentItem(with: nil)
        if let draftURL { try? FileManager.default.removeItem(at: draftURL) }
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
}
