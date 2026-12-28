import AppKit
import Combine
import Foundation
import LuttyCamera
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttyProject
import LuttyUnify
import SwiftUI

// What one press makes on the finishing screen: files, a carousel, a short Reel, or several of them.

extension FinishScreen {
    /// What an export was made from. One that still matches needs no other export.
    struct SentSet: Equatable {
        struct Item: Equatable {
            var photo: URL
            var revision: Int
        }

        var destinations: Set<FinishDestination>
        var folder: URL?
        var photos: [Item]
        var makes: [FinishMake]
        var slideFrame: CarouselFrame
        var reelStyle: UnifyStyle
        var reelShape: UnifyCanvas
    }

    /// One press of Export: the jobs in the ordinary queue, and the Reel beside them.
    struct Sent {
        enum Reel {
            /// Its shots are still being measured.
            case waiting
            case started(UUID)
            /// Kept here, because its row in Activity can be dismissed.
            case made(URL)
            case failed(String)
        }

        var files: Set<UUID> = []
        var slides: Set<UUID> = []
        var carouselFolder: URL?
        var reel: Reel?
        var makes: [FinishMake]
        /// How many places the files go to.
        var destinations = 1
        /// The edits when Export was pressed, by path. The Reel starts later than the files, and gets the same ones.
        var grades: [String: (grade: Grade, fingerprint: Data)] = [:]
        /// What was asked for, in its order.
        var list: [URL]
        /// Nil when only some were sent, or the screen was opened again since.
        var set: SentSet?
        /// Kept here, because their row in Activity can be dismissed before the Reel is made.
        var finished: [AppExportJob] = []
        /// Something was started that the person has not been told the end of.
        var needsNotice = true

        var jobs: Set<UUID> { files.union(slides) }
    }

    /// What decides how the Reel is planned.
    struct ReelKey: Equatable {
        var items: [SentSet.Item]
        var options: UnifyOptions
        var isWaiting: Bool
    }

    /// What the last press came to.
    struct SentOutcome {
        var kind: ExportRunReport.Outcome
        var title: String
        var detail = ""
        var files: [URL] = []
        var carousel: URL?
        var slides: [URL] = []
        var reel: URL?
        var canRetry = false

        var shown: [URL] { files + [carousel, reel].compactMap { $0 } }
        /// Every finished file in its order, never a folder or an original.
        var copyable: [URL] { files + slides + (reel.map { [$0] } ?? []) }
    }

    private static let makesKey = "LuttyFinishMakes.v1", slideKey = "LuttyFinishSlideFrame.v1"
    private static let reelStyleKey = "LuttyFinishReelStyle.v1", reelShapeKey = "LuttyFinishReelShape.v1"
    static let slideFrames = CarouselFrame.allCases.filter(\.supportsVideo)
    static let reelShapes: [UnifyCanvas] = [.portrait1080, .portrait4x5, .square1080, .landscape1080]

    // MARK: Choosing

    /// A set of one is always a file, so there is nothing to choose.
    var showsMakes: Bool { photos.count > 1 }
    var made: [FinishMake] { makes.made(from: sendable.count) }
    /// The grid is the order of the slides and of the Reel's shots.
    var isOrdered: Bool { made.contains { $0 != .files } }
    var exportTitle: String { FinishWords.export(made, count: sendable.count, destinations: destinations.count, hasSelection: showsMakes && !selection.selected.isEmpty) }
    /// Slides that show their file whole, with a white border.
    var borderedSlides: Int {
        sendable.prefix(CarouselBatchPlan.maximumSlideCount).count { photo in
            !CarouselBatchOptions.finishSlide(photo, grade(of: photo), frame: slideFrame).fills
        }
    }

    /// The place of each file in the carousel and the Reel, from 1. Empty when only separate files are made.
    var places: [URL: Int] {
        guard isOrdered else { return [:] }
        return Dictionary(sendable.enumerated().map { ($1, $0 + 1) }) { first, _ in first }
    }

    func readMakes() {
        let draft = workspace.activeProjectRepresentedURL.flatMap { try? ProjectDraftStore.readMetadata(in: $0) }
        makes = FinishMakes(saved: draft?.finishMakes ?? defaults?.stringArray(forKey: Self.makesKey))
        slideFrame = defaults?.string(forKey: Self.slideKey).flatMap(CarouselFrame.init(rawValue:)) ?? .feed4x5
        reelStyle = defaults?.string(forKey: Self.reelStyleKey).flatMap(UnifyStyle.init(rawValue:)) ?? .slideshow
        reelShape = defaults?.string(forKey: Self.reelShapeKey).flatMap(UnifyCanvas.init(rawValue:)) ?? .portrait1080
    }

    /// Why there are too few files for it.
    func needs(_ make: FinishMake) -> String {
        sendable.isEmpty ? "None of these files can be read." : "Needs at least \(make.minimum) photos or videos."
    }

    func toggle(_ make: FinishMake) {
        guard showsMakes else { return }
        if sendable.count < make.minimum { return say(needs(make)) }
        guard makes.toggle(make, count: sendable.count) else { return say("Keep at least one.") }
        defaults?.set(makes.saved, forKey: Self.makesKey)
        luttyAnnounce("\(make.title) \(makes.chosen.contains(make) ? "on" : "off")")
        if made.contains(.reel) {
            if make == .reel, hasVirtualCopies(in: sendable) {
                say("The Reel uses the original files, not a copy’s own edit.")
            }
            followReel()
        } else {
            restReel()
        }
    }

    func choose(_ frame: CarouselFrame) {
        slideFrame = frame
        defaults?.set(frame.rawValue, forKey: Self.slideKey)
    }

    func choose(_ style: UnifyStyle) {
        reelStyle = style
        defaults?.set(style.rawValue, forKey: Self.reelStyleKey)
        followReel()
    }

    func choose(_ shape: UnifyCanvas) {
        reelShape = shape
        defaults?.set(shape.rawValue, forKey: Self.reelShapeKey)
        followReel()
    }

    // MARK: The Reel

    var hasPendingReel: Bool { isReelWaiting || reelIfLoaded?.hasActiveWork == true }
    private var isReelWaiting: Bool { if case .waiting = sent?.reel { true } else { false } }

    /// The files a waiting Reel was asked for.
    private var waitingReel: [URL]? { isReelWaiting ? sent?.list : nil }

    private var reelFile: URL? {
        if case .made(let file) = sent?.reel { return file }
        return reelExport.flatMap { $0.state == .completed ? $0.output : nil }
    }

    private var reelExport: UnifyWorkspace.Export? {
        guard case .started(let id) = sent?.reel else { return nil }
        return reelIfLoaded?.exports.first { $0.id == id }
    }

    /// How long the Reel will be, once its shots are measured.
    var reelSeconds: Double? {
        guard let reel = reelIfLoaded, reel.canRender, !isReelWaiting else { return nil }
        return reel.plan?.duration
    }
    var isReelUnreadable: Bool { if case .failed = reelIfLoaded?.status { true } else { false } }

    private var reel: UnifyWorkspace {
        if let reelIfLoaded { return reelIfLoaded }
        let reel = UnifyWorkspace(jobs: workspace.jobs, isProjectReel: false)
        reel.grades = { [weak self] files in
            guard let self else { return files.map { _ in (Grade(), Data()) } }
            if isReelWaiting, let grades = sent?.grades { return files.map { grades[$0.standardizedFileURL.path] ?? (Grade(), Data()) } }
            return workspace.unifyGrades(for: files)
        }
        reel.clipMoments = { [weak self] url in self?.workspace.clipMoments(for: url) ?? ClipMoments() }
        reel.cameraClocks = { [weak self] in self?.workspace.cameraClocks ?? CameraClocks() }
        // The notice for the whole export says why it failed, and Activity keeps it.
        reel.showsExportResult = { true }
        reel.onFailure = { [weak workspace] in workspace?.report($0, isRecorded: true) }
        reel.onSuccess = { [weak workspace] in workspace?.succeeded(doing: $0) }
        // Published values arrive before they are set, so it is looked at afterwards.
        reel.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in
            MainActor.assumeIsolated { self?.reelChanged() }
        }.store(in: &reelObservers)
        reelIfLoaded = reel
        return reel
    }

    private var reelOptions: UnifyOptions { .shortReel(reelStyle, canvas: reelShape) }

    /// A Reel uses each real file once, without virtual copy edits.
    private func reelFiles(from list: [URL]) -> [URL] { VirtualCopyKey.mediaFiles(of: list) }
    private func hasVirtualCopies(in list: [URL]) -> Bool { list.contains { VirtualCopyKey.isCopy($0.path) } }

    /// Gives the Reel the set as it is now. One that waits to be exported keeps the files and edits it was asked for.
    func followReel() {
        guard waitingReel != nil || isOpen && showsMakes && made.contains(.reel) else { return }
        let files = reelFiles(from: waitingReel ?? sendable)
        let key = ReelKey(items: items(files), options: reelOptions, isWaiting: isReelWaiting)
        guard key != reelKey else { return }
        reelKey = key
        reel.replay(UnifyCommit(files: files, options: reelOptions))
        reel.gradesChanged()
    }

    /// Stops measuring shots that nobody waits for.
    func restReel() {
        guard !isReelWaiting else { return }
        reelKey = nil
        reelIfLoaded?.cancelRefresh()
    }

    /// Before the project closes or Lutty quits.
    func cancelReel() async {
        if isReelWaiting { sent?.reel = nil }
        restReel()
        await reelIfLoaded?.cancelAllWork()
        showNotice()
    }

    /// The plan, when it is for `files` and the style and shape chosen now.
    private func preparedReel(for files: [URL]) -> UnifyWorkspace.Prepared? {
        guard let reel = reelIfLoaded, reel.canRender, let prepared = reel.prepared, prepared.signature.options == reelOptions,
              prepared.snapshotKeys.map(\.url.standardizedFileURL.path) == files.map(\.standardizedFileURL.path) else { return nil }
        return prepared
    }

    private func reelChanged() {
        defer { showNotice() }
        objectWillChange.send()
        largeReelChanged()
        if let reelExport, reelExport.state == .completed {
            sent?.reel = .made(reelExport.output)
            workspace.succeeded(doing: "export the Reel")
        }
        guard let reel = reelIfLoaded, let files = waitingReel else { return }
        let reelList = reelFiles(from: files)
        if case .failed(let reason) = reel.status, !reel.pendingRefresh { return failReel(reason) }
        guard let prepared = preparedReel(for: reelList) else { return }
        let left = prepared.failedIssues.count
        if left > 0 { say("\(left) left out of the Reel, because \(left == 1 ? "it" : "they") can’t be read.") }
        startReel(reelList, with: reel)
    }

    private func failReel(_ reason: String) {
        sent?.reel = .failed(reason)
        // It has no row in Activity yet, which has to keep it once the notice has gone.
        workspace.jobs.recordProblem(FailureText(doing: "export the Reel", unaffected: "Your edits are unchanged.", reason: reason,
                                                 details: reason))
    }

    /// Why these files can't be sent: Hide Participants covers people in one of them.
    private func hiddenReason(in files: [URL]) -> String? {
        files.lazy.compactMap { self.workspace.rawPictureUnavailableReason(for: $0) }.first
    }

    private func startReel(_ files: [URL], with reel: UnifyWorkspace) {
        guard let first = files.first else { return }
        if let reason = hiddenReason(in: files) { return failReel(reason) }
        let name = workspace.activeProject.map(\.displayName) ?? first.itemStem
        let folder = workspace.finishFolder(for: first)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            return failReel(FailureText.plainReason(for: error))
        }
        var names = ExportNames(reserving: workspace.reservedExportDestinations)
        reel.export(to: names.allocate(folder.appending(path: "\(Workspace.sanitisedExportStem(name, fallback: "Shoot")) Reel.mp4")))
        if let started = reel.exports.first { sent?.reel = .started(started.id) }
        // After sending only some, it goes back to the whole set.
        followReel()
    }

    /// The project's own Reel becomes this one, as one step that can be undone there.
    func openReelInCompose() {
        guard canRun(.openReel) else { return }
        let files = reelFiles(from: sendable)
        let hadCopies = hasVirtualCopies(in: sendable)
        guard let options = preparedReel(for: files)?.options else {
            return say(isReelUnreadable ? "The shots can’t be read." : "Still measuring the shots. Try again in a moment.")
        }
        let had = !workspace.unify.selection.isEmpty
        goAway()
        // Its shape was chosen here, so Compose doesn't ask about it.
        workspace.unify.settledCanvas = options.canvas
        workspace.unify.replay(UnifyCommit(files: files, options: options), label: "Reel from Style & Send")
        workspace.openUnifyTab()
        let copyNote = hadCopies ? " Virtual copies use their original file’s edit." : ""
        if had {
            workspace.reportWorkflowStatus("Replaced the Reel that was here. Press ⌘Z to bring it back." + copyNote)
        } else if hadCopies {
            workspace.reportWorkflowStatus("The Reel uses the original files, not a copy’s own edit.")
        }
    }

    // MARK: Sending

    /// `set` is nil when `list` is only a part of it.
    func send(_ list: [URL], set: SentSet?, auto: (URL, Grade) -> AutoAdjustment?) {
        if let reason = hiddenReason(in: list) { return say(reason) }
        let makes = makes.made(from: list.count)
        var next = Sent(makes: makes, list: list, set: set)
        next.destinations = destinations.count
        if makes.contains(.files) || makes.contains(.carousel),
           let queued = workspace.exportFinished(list, to: makes.contains(.files) ? destinations : [],
                                                 slides: makes.contains(.carousel) ? slideFrame : nil, auto: auto) {
            next.files = queued.files
            next.slides = queued.slides
            next.carouselFolder = queued.folder
        }
        // Files that need a model first can leave too few for a carousel. The screen has said so.
        if next.files.isEmpty { next.makes.removeAll { $0 == .files } }
        if next.slides.isEmpty { next.makes.removeAll { $0 == .carousel } }
        guard !next.makes.isEmpty else { return }
        if makes.contains(.reel) {
            let reelList = reelFiles(from: list)
            next.reel = .waiting
            next.grades = Dictionary(zip(reelList.map(\.standardizedFileURL.path), workspace.unifyGrades(for: reelList))) { first, _ in first }
        }
        sent = next
        followReel()
    }

    private var sentJobs: [AppExportJob] {
        guard let ids = sent?.jobs, !ids.isEmpty else { return [] }
        let live = workspace.exportJobs.filter { ids.contains($0.id) }, here = Set(live.map(\.id))
        return live + (sent?.finished.filter { !here.contains($0.id) } ?? [])
    }

    /// Exports of this screen are on their way.
    var isSending: Bool { report?.isRunning == true }

    func stopSending() {
        // Waiting files first, so none of them starts when a running one stops.
        for status in [AppExportJob.Status.waiting, .rendering] {
            for job in sentJobs where job.status == status { workspace.cancelExport(job.id) }
        }
        if let reelExport { reelIfLoaded?.cancelExport(reelExport.id) }
        if isReelWaiting {
            sent?.reel = nil
            restReel()
            followReel()
        }
        showNotice()
    }

    /// Makes only what is missing, as it was asked for.
    func retry() {
        guard let sent, !isSending else { return }
        // It tells about the try before.
        ExportSuccessCenter.shared.dismiss()
        if let job = sentJobs.first(where: { [.failed, .cancelled].contains($0.status) }) {
            if let group = job.groupID { workspace.retryFailedInExportGroup(group) } else { workspace.retryExport(job.id) }
        }
        if sent.makes.contains(.reel), reelFile == nil {
            self.sent?.reel = .waiting
            self.sent?.needsNotice = true
            followReel()
            // Last, because it also reads files again that failed before.
            reelIfLoaded?.retry()
        }
    }

    /// Whether the Reel is being made, was made, or why not. Nil when none was asked for.
    private var reelState: FinishReport.Reel? {
        guard let sent, sent.makes.contains(.reel) else { return nil }
        switch sent.reel {
        case .waiting: return .running
        case .made: return .made
        case .failed(let reason): return .failed(reason)
        case nil: return .stopped
        case .started:
            switch reelExport?.state {
            case .preparing, .rendering: return .running
            case .completed: return .made
            case .failed(let reason): return .failed(reason)
            case .cancelled, nil: return .stopped
            }
        }
    }

    private var report: FinishReport? {
        guard let sent else { return nil }
        let jobs = sentJobs
        func count(_ ids: Set<UUID>) -> FinishReport.Count {
            let own = jobs.filter { ids.contains($0.id) }
            return .init(asked: ids.count, done: own.count { $0.status == .done }, running: own.count { [.waiting, .rendering].contains($0.status) })
        }
        return FinishReport(files: count(sent.files), slides: count(sent.slides),
                            failures: jobs.filter { $0.status == .failed }.map { .init(file: $0.destination.lastPathComponent, reason: $0.error ?? "") },
                            reel: reelState)
    }

    /// Nil while it runs, and when all of it was stopped.
    var outcome: SentOutcome? {
        guard let sent, let report, let kind = report.outcome, kind != .cancelled else { return nil }
        let jobs = sentJobs, done = jobs.filter { $0.status == .done }
        var outcome = SentOutcome(kind: kind, title: "")
        outcome.files = done.filter { sent.files.contains($0.id) }.map(\.destination)
        outcome.slides = done.filter { sent.slides.contains($0.id) }.map(\.destination)
        outcome.carousel = outcome.slides.isEmpty ? nil : sent.carouselFolder
        outcome.reel = reelFile
        outcome.canRetry = done.count < jobs.count || sent.makes.contains(.reel) && reelFile == nil
        if sent.makes == [.files] {
            let run = ExportRunReport(outputs: outcome.files, done: done.count, failures: report.failures,
                                      cancelled: sent.files.count - done.count - report.failures.count,
                                      warnings: done.flatMap(\.warnings))
            outcome.title = run.title
            outcome.detail = ([run.detail] + run.warnings).filter { !$0.isEmpty }.joined(separator: " ")
        } else {
            outcome.title = report.title(Self.noun(of: sent.list))
            outcome.detail = report.detail
        }
        return outcome
    }

    // MARK: The notice

    /// True when `jobs` were sent together with a Reel. Then one notice tells about all of it, and none about the files alone.
    /// Called each time they have all ended, also after a Retry in Activity.
    func takesNotice(for jobs: [UUID]) -> Bool {
        guard let sent, sent.makes.contains(.reel), !sent.jobs.isDisjoint(with: jobs) else { return false }
        let finished = sentJobs.filter { $0.status == .done }
        self.sent?.finished = finished
        self.sent?.needsNotice = true
        showNotice()
        return true
    }

    /// Tells once, when the files, the slides and the Reel have all ended. Nothing is said when all of it was stopped.
    private func showNotice() {
        guard let sent, sent.needsNotice, sent.makes.contains(.reel), !isSending else { return }
        self.sent?.needsNotice = false
        guard let outcome else { return }
        let done = sentJobs.filter { $0.status == .done }
        let findings = done.flatMap(\.deliveries).reduce(0) { $0 + $1.findingAlertCount }
        let row = done.first.flatMap { $0.isCombinedGroup ? $0.groupID : $0.id }
        let detail = [outcome.detail, findings > 0 ? "\(DeliveredFile.thingsToCheckPhrase(findings))." : ""]
            .filter { !$0.isEmpty }.joined(separator: " ")
        let seeReport: (() -> Void)? = findings > 0 ? { [weak self] in
            if let row { self?.workspace.jobs.requestShowDeliveryReport(for: row) }
        } : nil
        workspace.lastCommandNotice = detail.isEmpty ? outcome.title : "\(outcome.title). \(detail)"
        ExportSuccessCenter.shared.present(ExportSuccessNotice(
            title: outcome.title, detail: detail, outputs: outcome.copyable, outcome: outcome.kind,
            retry: outcome.canRetry ? { [weak self] in self?.retry() } : nil,
            findingsCount: findings, warnings: Array(Set(done.flatMap(\.warnings))).sorted(),
            seeReport: seeReport
        ))
        if outcome.kind == .done, findings == 0 { workspace.revealAfterExport(outcome.copyable) }
    }

    func showInFinder() {
        if let outcome { ExportSuccessCenter.shared.revealOutputs(outcome.shown) }
    }

    /// When sending files to WhatsApp, Copy is the main button once everything is finished.
    var isCopyMainWhenDone: Bool {
        made.contains(.files) && destinations == [.whatsApp] && outcome?.copyable.isEmpty == false
    }

    func copyFinished(to pasteboard: NSPasteboard? = nil) {
        guard let files = outcome?.copyable, !files.isEmpty else { return }
        let board = pasteboard ?? (workspace.isCaptureSession
            ? NSPasteboard(name: .init("LuttyCaptureSession"))
            : .general)
        Task { [weak self] in
            guard let result = await ExportClipboard.copy(files, to: board) else { return }
            self?.say(result.message)
        }
    }

    // MARK: Progress

    struct Progress {
        var title: String
        var fraction: Double
    }

    /// Each thing that is being made, with its own state.
    var progress: Progress {
        guard let sent else { return Progress(title: "", fraction: 0) }
        let jobs = sentJobs
        var parts: [String] = [], fractions: [Double] = []
        for (name, ids) in [("Files", sent.files), ("Carousel", sent.slides)] where !ids.isEmpty {
            let own = jobs.filter { ids.contains($0.id) }
            let done = own.count { $0.status == .done }, left = own.count { [.waiting, .rendering].contains($0.status) }
            let sum = own.reduce(0.0) { $0 + ($1.status == .rendering ? workspace.exportJobProgress[$1.id] ?? 0 : $1.status == .waiting ? 0 : 1) }
            fractions.append(sum / Double(max(1, own.count)))
            parts.append(done == own.count ? "\(name) ✓" : left == 0 ? "\(name): \(own.count - done) not made" : "\(name) \(done) of \(own.count)")
        }
        switch (sent.reel, reelExport?.state) {
        case (.waiting, _):
            parts.append("Reel preparing")
            fractions.append(0)
        case (.made, _), (.started, .completed):
            parts.append("Reel ✓")
            fractions.append(1)
        case (.started, .preparing), (.started, .rendering):
            let fraction = reelExport?.fraction ?? 0
            parts.append("Reel \(Int(fraction * 100))%")
            fractions.append(fraction)
        case (nil, _): break
        default:
            parts.append("Reel not made")
            fractions.append(1)
        }
        return Progress(title: parts.joined(separator: "   "), fraction: fractions.reduce(0, +) / Double(max(1, fractions.count)))
    }
}
