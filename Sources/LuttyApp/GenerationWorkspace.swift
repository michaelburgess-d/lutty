import Combine
import Foundation
import LuttyCore
import SwiftUI
import LuttyGeneration

@MainActor
final class GenerationWorkspace: ObservableObject {
    @Published private(set) var focusRequest = 0
    @Published private(set) var cleanupRequest = 0
    @Published private(set) var cleanupSource: CleanupSource?
    @Published private(set) var catalogRevision = 0
    @Published private(set) var cleanupTarget: CleanupTarget = .image
    @Published private(set) var activeDraft: GenerationDraft
    /// The output mode shown by the composer. Clean Up drafts do not change it.
    @Published private(set) var mode: GenerationKind
    @Published private(set) var jobs: [GenerationJob] = [] {
        didSet { syncPreviewJob() }
    }
    @Published private(set) var hasCredential = false
    @Published private(set) var credentialSource: CredentialSource
    @Published private(set) var keyUsage: GenerationKeyUsage?
    @Published private(set) var budget = GenerationBudget()
    @Published private(set) var waiting: Set<UUID> = []
    @Published private(set) var working = false
    @Published var message: String?
    @Published var quote: GenerationQuote?
    /// The models chosen in Settings ▸ AI for each group.
    @Published private(set) var shelves: GenerationShelfChoices
    /// The job selected in the Jobs section. Nil resolves to the newest job when previewing jobs.
    @Published var selectedJobID: UUID? {
        didSet { if oldValue != selectedJobID { syncPreviewJob() } }
    }
    /// Whether the shared preview stage shows the selected generation job rather than the selected library media.
    @Published var showingJobPreview = true {
        didSet { if oldValue != showingJobPreview { syncPreviewJob() } }
    }
    /// The file index within `selectedJob.resultFiles` shown on the stage and in the Jobs summary.
    @Published var selectedJobFileIndex = 0
    /// Notifies `Workspace` whenever `activePreviewJob` changes so `WorkspaceStage` updates without observing all of
    /// `GenerationWorkspace`.
    var onPreviewJobChanged: ((GenerationJob?) -> Void)?

    private let jobMonitor: BackgroundJobs
    private let defaults: UserDefaults
    private var service: GenerationService?
    private var preparingGopass = false
    private var checkingGopass: GenerationService?
    private let teardownBag = KeyedTaskBag()
    private var reviewTask: Task<Void, Never>? {
        didSet { teardownBag.track("review", task: reviewTask) }
    }
    private var submission: Task<Void, Never>? {
        didSet { teardownBag.track("submission", task: submission) }
    }
    private var pending: [UUID: Task<Void, Never>] = [:] {
        didSet {
            let handles = Array(pending.values)
            if handles.isEmpty {
                teardownBag.removeCleanup("pending")
            } else {
                teardownBag.storeCleanup("pending") {
                    for task in handles { task.cancel() }
                }
            }
        }
    }
    private var lastSelectedJobID: UUID?
    private var lastSelectedJobFileCount = 0

    /// Composer output order. The app no longer creates SVG; the CLI and core still do, and saved SVG jobs stay
    /// listed with their files.
    static let modes: [GenerationKind] = [.video, .image]
    static let modePreference = "LuttyGenerationMode"

    /// The composer output for a kind. A saved preference or capture argument of SVG opens Image.
    static func composerKind(_ kind: GenerationKind) -> GenerationKind { kind == .svg ? .image : kind }

    enum CredentialSource: String {
        case disconnected, keychain, gopass

        static let preference = "LuttyOpenRouterCredentialSource"
    }

    enum CleanupTarget: String, Identifiable {
        case image, frame, clip
        var id: Self { self }

        var title: String {
            switch self {
            case .image: "Photo"
            case .frame: "Current Frame"
            case .clip: "Full Clip"
            }
        }
    }

    struct CleanupSource {
        let file: URL
        let frame: GenerationReference.VideoFrame?

        var isVideo: Bool { GradeEngine.isVideo(file) }
        var isMP4: Bool { file.pathExtension.lowercased() == "mp4" }
    }

    private let drafts: [GenerationKind: GenerationDraft]
    private let cleanupImage = GenerationDraft(.image, cleanup: true)
    private let cleanupVideo = GenerationDraft(.video, cleanup: true)
    private weak var reviewingDraft: GenerationDraft?
    private var focusedRequest = 0
    private var openedCleanupRequest = 0
    private var settingsObservers: [AnyCancellable] = []

    init(jobMonitor: BackgroundJobs, defaults: UserDefaults = .standard) {
        self.jobMonitor = jobMonitor
        self.defaults = defaults
        let usesSharedSettings = defaults === UserDefaults.standard
        credentialSource = usesSharedSettings
            ? LuttySettings.shared.openRouterCredentialSource
            : (defaults.string(forKey: CredentialSource.preference)
                .flatMap(CredentialSource.init(rawValue:)) ?? .disconnected)
        shelves = GenerationShelfChoices(defaults: defaults)
        let drafts: [GenerationKind: GenerationDraft] = [.image: GenerationDraft(.image), .video: GenerationDraft(.video)]
        // An earlier version saved SVG here. It opens Image and is overwritten the next time the output changes.
        let mode = usesSharedSettings
            ? LuttySettings.shared.generationDefaultMode
            : Self.composerKind(defaults.string(forKey: Self.modePreference)
                .flatMap(GenerationKind.init(rawValue:)) ?? .image)
        self.drafts = drafts
        self.mode = mode
        activeDraft = drafts[mode]!
        if usesSharedSettings {
            LuttySettings.shared.$openRouterCredentialSource.dropFirst().removeDuplicates()
                .sink { [weak self] next in
                    MainActor.assumeIsolated {
                        guard let self, self.credentialSource != next else { return }
                        self.credentialSource = next
                    }
                }
                .store(in: &settingsObservers)
            LuttySettings.shared.$generationDefaultMode.dropFirst().removeDuplicates()
                .sink { [weak self] next in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        let normalized = Self.composerKind(next)
                        guard self.mode != normalized else { return }
                        self.selectMode(normalized, persist: false)
                    }
                }
                .store(in: &settingsObservers)
        }
    }

    deinit {
        teardownBag.cancelAll()
    }

    func draft(_ kind: GenerationKind) -> GenerationDraft { drafts[Self.composerKind(kind)]! }

    var cleanupDraft: GenerationDraft { cleanupDraft(for: cleanupTarget) }

    func cleanupDraft(for target: CleanupTarget) -> GenerationDraft { target == .clip ? cleanupVideo : cleanupImage }

    /// Every draft the page can show: the composer's outputs, then the Clean Up image and clip editors.
    var allDrafts: [GenerationDraft] { Self.modes.map(draft) + [cleanupImage, cleanupVideo] }

    /// The job selected in Jobs: the chosen one, or the newest.
    var selectedJob: GenerationJob? {
        selectedJobID.flatMap { id in jobs.first { $0.id == id } } ?? jobs.first
    }

    /// The job currently shown on the shared preview stage, or nil when showing library media / Clean Up's source.
    var activePreviewJob: GenerationJob? { showingJobPreview ? selectedJob : nil }

    /// SVG, WebP and GIF results are published with a sanitised `result-preview.png`; show it first.
    static func preferredFileIndex(for job: GenerationJob) -> Int {
        guard let first = job.resultFiles.first, ["svg", "webp", "gif"].contains(first.pathExtension.lowercased())
        else { return 0 }
        return job.resultFiles.firstIndex { $0.lastPathComponent == "result-preview.png" } ?? 0
    }

    func selectJobForPreview(_ id: UUID) {
        let sameJob = selectedJob?.id == id
        selectedJobID = id
        showingJobPreview = true
        if let job = jobs.first(where: { $0.id == id }) {
            if !sameJob || !job.resultFiles.indices.contains(selectedJobFileIndex) {
                selectedJobFileIndex = Self.preferredFileIndex(for: job)
            }
        } else {
            selectedJobFileIndex = 0
        }
        syncPreviewJob()
    }

    func clearJobPreview() {
        showingJobPreview = false
    }

    private func syncPreviewJob() {
        let selected = selectedJob
        let selectedID = selected?.id
        let fileCount = selected?.resultFiles.count ?? 0
        if let selected {
            if selectedID != lastSelectedJobID
                || (lastSelectedJobFileCount == 0 && fileCount > 0)
                || !selected.resultFiles.indices.contains(selectedJobFileIndex) {
                selectedJobFileIndex = Self.preferredFileIndex(for: selected)
            }
        }
        lastSelectedJobID = selectedID
        lastSelectedJobFileCount = fileCount
        onPreviewJobChanged?(activePreviewJob)
    }

    var canReview: Bool { canReview(activeDraft) }

    func canReview(_ draft: GenerationDraft) -> Bool {
        hasCredential && !working && draft.request(outputDirectory: nil) != nil
    }

    /// Makes a draft the one Review Cost and the shortcuts act on. Leaving a draft cancels a cost review still
    /// being prepared for it and drops its quote, so a sheet never opens for a request that is no longer shown.
    func activate(_ draft: GenerationDraft) {
        if draft.cleanup { clearJobPreview() }
        guard activeDraft !== draft else { return }
        reviewTask?.cancel()
        if reviewingDraft !== draft { quote = nil }
        activeDraft = draft
    }

    /// Opens the prompt's section, which Video, Image and Clean Up share, as a choice made for the person, then asks
    /// the field to take focus. Saved state, so it is open even when the request comes while the panel is unmounted.
    func focusPrompt() {
        LuttySectionRegistry.open("generation.prompt")
        focusRequest += 1
    }

    /// Switches the composer to another output. The prompt text moves with the switch so the single prompt box
    /// keeps showing what was typed; model, options and references stay with each mode.
    func selectMode(_ kind: GenerationKind, persist: Bool = true) {
        let wasCleanup = activeDraft.cleanup
        let kind = Self.composerKind(kind)
        let previous = draft(mode)
        let next = draft(kind)
        if next !== previous, next.prompt != previous.prompt { next.prompt = previous.prompt }
        if mode != kind { mode = kind }
        if persist {
            if defaults === UserDefaults.standard {
                LuttySettings.shared.generationDefaultMode = kind
            } else {
                defaults.set(kind.rawValue, forKey: Self.modePreference)
            }
        }
        activate(next)
        if wasCleanup { showingJobPreview = true }
    }

    func consumePromptFocus(for draft: GenerationDraft) -> Bool {
        guard activeDraft === draft, focusedRequest != focusRequest else { return false }
        focusedRequest = focusRequest
        return true
    }

    func consumeCleanupOpen() -> Bool {
        guard openedCleanupRequest != cleanupRequest else { return false }
        openedCleanupRequest = cleanupRequest
        return true
    }

    func openCleanup(source: URL, playhead: Double?, input: InputProfile = .display,
                     rendering: LogRendering = .standard, technicalLUT: URL? = nil,
                     exposure: Double = 0, warmth: Double = 0, tint: Double = 0) {
        let frame = playhead.map {
            GenerationReference.VideoFrame(seconds: $0, input: input, rendering: rendering,
                                           technicalLUT: technicalLUT, exposure: exposure, warmth: warmth,
                                           tint: tint)
        }
        let selected = CleanupSource(file: source, frame: frame)
        cleanupSource = selected
        clearJobPreview()
        if selected.isVideo {
            selectCleanupTarget(frame == nil && selected.isMP4 ? .clip : .frame)
        } else {
            selectCleanupTarget(.image)
        }
        cleanupRequest += 1
    }

    func selectCleanupTarget(_ target: CleanupTarget) {
        guard let source = cleanupSource else { return }
        cleanupTarget = target
        cleanupImage.references = []
        cleanupVideo.references = []
        switch target {
        case .image:
            cleanupImage.references = [.init(file: source.file, role: .reference)]
        case .frame:
            if let frame = source.frame {
                cleanupImage.references = [.init(file: source.file, role: .reference, videoFrame: frame)]
            }
        case .clip:
            if source.isMP4 { cleanupVideo.references = [.init(file: source.file, role: .sourceVideo)] }
        }
        cleanupDraft.prompt = GenerationCleanupMode.denoise.prompt(for: cleanupDraft.kind)
        activate(cleanupDraft)
    }

    func open() async {
        if let service {
            if credentialSource == .gopass, !hasCredential {
                _ = await checkGopass(for: service)
            }
            return
        }
        let source = credentialSource
        if source == .gopass {
            _ = await openGopass()
            return
        }
        do {
            let (newService, hasKey) = try await Task.detached {
                let key = source == .keychain ? try GenerationCredential.load() : nil
                return (try GenerationService(apiKey: key), key != nil)
            }.value
            guard !Task.isCancelled, service == nil, credentialSource == source else { return }
            installService(newService, hasKey: hasKey)
            if hasKey {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
        } catch {
            guard service == nil, credentialSource == source else { return }
            if let anonymous = try? await Task.detached(operation: { try GenerationService(apiKey: nil) }).value,
               service == nil, credentialSource == source {
                installService(anonymous, hasKey: false)
            }
            if credentialSource == source { report(error) }
        }
    }

    func connectFromGopass() async -> Bool {
        guard !preparingGopass else { return false }
        selectCredentialSource(.gopass)
        if service != nil { installService(nil, hasKey: false) }
        return await openGopass()
    }

    private func openGopass() async -> Bool {
        guard !preparingGopass else { return false }
        preparingGopass = true
        defer { preparingGopass = false }
        do {
            let newService = try await Task.detached {
                try GenerationService(apiKey: nil, loadAPIKey: { try await GopassCredential.read() })
            }.value
            guard !Task.isCancelled, credentialSource == .gopass, service == nil else { return false }
            installService(newService, hasKey: false)
            return await checkGopass(for: newService)
        } catch {
            if credentialSource == .gopass { report(error) }
            return false
        }
    }

    private func checkGopass(for generation: GenerationService) async -> Bool {
        guard checkingGopass !== generation else { return false }
        checkingGopass = generation
        defer {
            if checkingGopass === generation { checkingGopass = nil }
        }
        do {
            _ = try await GopassCredential.read()
            guard !Task.isCancelled, service === generation else { return false }
            hasCredential = true
            message = nil
            teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            return true
        } catch {
            if service === generation { report(error) }
            return false
        }
    }

    func connectFromKeychain() async -> Bool {
        do {
            let newService = try await Task.detached {
                guard let key = try GenerationCredential.load() else { throw GenerationError.missingCredential }
                return try GenerationService(apiKey: key)
            }.value
            selectCredentialSource(.keychain)
            installService(newService, hasKey: true)
            teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            return true
        } catch {
            report(error)
            return false
        }
    }

    func updateKey(_ key: String?) async -> Bool {
        let removeFromKeychain = credentialSource == .keychain
        do {
            let newService = try await Task.detached {
                let service = try GenerationService(apiKey: key)
                if let key { try GenerationCredential.save(key) }
                else if removeFromKeychain { try GenerationCredential.remove() }
                return service
            }.value
            selectCredentialSource(key == nil ? .disconnected : .keychain)
            installService(newService, hasKey: key != nil)
            if key != nil {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func selectCredentialSource(_ source: CredentialSource) {
        credentialSource = source
        if defaults === UserDefaults.standard {
            if LuttySettings.shared.openRouterCredentialSource != source {
                LuttySettings.shared.openRouterCredentialSource = source
            }
        } else {
            defaults.set(source.rawValue, forKey: CredentialSource.preference)
        }
    }

    private func installService(_ newService: GenerationService?, hasKey: Bool) {
        reviewTask?.cancel()
        submission?.cancel()
        teardownBag.cancel("keyUsage")
        teardownBag.cancel("serviceRefresh")
        for id in pending.keys { stopWaiting(id) }
        pending.removeAll()
        waiting.removeAll()
        quote = nil
        reviewingDraft = nil
        service = newService
        hasCredential = hasKey
        keyUsage = nil
        message = nil
        guard newService != nil else { return }
        for draft in Array(drafts.values) + [cleanupImage, cleanupVideo] { draft.resetCatalog() }
        catalogRevision += 1
        teardownBag.replace("serviceRefresh", task: Task { [weak self] in
            await self?.refreshJobs()
            await self?.refreshBudget()
        })
    }

    func loadModels(for draft: GenerationDraft, refresh: Bool = false) async {
        if service == nil { await open() }
        guard let service, !Task.isCancelled else { return }
        do {
            try await draft.loadModels(using: service, refresh: refresh) { catalog in
                displayedModels(for: draft, catalog: catalog)
            }
        }
        catch { if self.service === service, !Task.isCancelled { report(error) } }
    }

    /// Lists every group's catalog for Settings ▸ AI, one after another.
    func loadShelfCatalogs(refresh: Bool = false) async {
        for draft in allDrafts {
            guard !Task.isCancelled else { return }
            await loadModels(for: draft, refresh: refresh)
        }
    }

    // MARK: Model shelves

    func shelf(for draft: GenerationDraft) -> GenerationShelf { GenerationShelf.forDraft(draft) }

    /// The models a draft offers, at most six: the group's chosen models this draft can use, or its defaults.
    func displayedModels(for draft: GenerationDraft) -> [GenerationModel] {
        displayedModels(for: draft, catalog: draft.catalog)
    }

    private func displayedModels(for draft: GenerationDraft, catalog: [GenerationModel]) -> [GenerationModel] {
        GenerationShelfLayout.displayed(chosen: shelves.chosen(shelf(for: draft)), catalog: catalog,
                                        defaultCount: defaultCount(for: draft))
    }

    private func defaultCount(for draft: GenerationDraft) -> Int {
        guard draft.cleanup else { return GenerationShelf.limit }
        return draft.kind == .video ? GenerationShelfLayout.cleanupClipDefault : GenerationShelfLayout.cleanupImageDefault
    }

    /// Every model listed for a group. Clean Up lists the image editors, then the clip editors.
    func shelfCatalog(_ shelf: GenerationShelf) -> [GenerationModel] {
        switch shelf {
        case .video: draft(.video).catalog
        case .image: draft(.image).catalog
        case .cleanup: cleanupImage.catalog + cleanupVideo.catalog.filter { clip in
            !cleanupImage.catalog.contains { $0.id == clip.id }
        }
        }
    }

    /// The IDs an Automatic group shows.
    func defaultModelIDs(for shelf: GenerationShelf) -> [String] {
        switch shelf {
        case .video, .image:
            return draft(shelf == .video ? .video : .image).catalog.prefix(GenerationShelf.limit).map(\.id)
        case .cleanup:
            let images = cleanupImage.catalog.prefix(GenerationShelfLayout.cleanupImageDefault).map(\.id)
            let clips = cleanupVideo.catalog.prefix(GenerationShelfLayout.cleanupClipDefault).map(\.id)
            return GenerationShelfChoices.sanitize(images + clips)
        }
    }

    /// Saves a group's models, or returns it to Automatic with nil, and moves each affected draft off a model it
    /// no longer shows.
    func setShelf(_ shelf: GenerationShelf, models: [String]?) {
        var updated = shelves
        updated.set(shelf, models)
        guard updated != shelves else { return }
        shelves = updated
        updated.save(to: defaults)
        for draft in allDrafts where self.shelf(for: draft) == shelf {
            let previous = draft.selectedModelID
            draft.reconcileSelection(shown: displayedModels(for: draft))
            if previous != draft.selectedModelID { invalidateQuote(for: draft) }
        }
    }

    func loadDetails(for draft: GenerationDraft) async {
        guard let service else { return }
        do { try await draft.loadDetails(using: service) }
        catch { if self.service === service, !Task.isCancelled { report(error) } }
    }

    /// Adds references to the composer. Clean Up takes its one source from Media, so references added while it is
    /// shown go to the composer's current output, which then becomes the visible task.
    func addReferences(_ files: [URL]) { addReferences(files, to: activeDraft.cleanup ? draft(mode) : activeDraft) }

    func addReferences(_ files: [URL], to draft: GenerationDraft) {
        activate(draft)
        if let notice = draft.addReferences(files) { message = notice }
    }

    func invalidateQuote(for draft: GenerationDraft) {
        if reviewingDraft === draft { quote = nil }
    }

    func review(folder: URL?, draft: GenerationDraft? = nil) {
        let draft = draft ?? activeDraft
        let output = folder?.appending(path: "generated") ?? service?.defaultOutputDirectory
        guard let service, canReview(draft), let candidate = draft.request(outputDirectory: output) else { return }
        activate(draft)
        working = true
        message = nil
        reviewingDraft = draft
        let background = jobMonitor.start("Get generation estimate", kind: .generation)
        let monitor = jobMonitor
        let task = Task { [weak self] in
            defer {
                if let self {
                    self.working = false
                    self.reviewTask = nil
                }
            }
            do {
                let reviewed = try await service.plan(candidate)
                try Task.checkCancellation()
                if let self, self.service === service, candidate == draft.request(outputDirectory: output) {
                    self.quote = reviewed
                }
                monitor.finish(background)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                monitor.finish(background, state: cancelled ? .cancelled : .failed,
                               detail: cancelled ? nil : error.localizedDescription)
                if !cancelled { self?.report(error) }
            }
        }
        reviewTask = task
        jobMonitor.setCancellation(background) { task.cancel() }
    }

    func submit(_ reviewed: GenerationQuote) {
        guard let service, let approved = reviewed.upperBoundUSD, !working else { return }
        working = true
        quote = nil
        message = nil
        let background = jobMonitor.start("Generate \(reviewed.request.kind.rawValue)", kind: .generation,
                                          detail: "Submitting to OpenRouter")
        let monitor = jobMonitor
        let task = Task { [weak self] in
            defer {
                if let self {
                    self.working = false
                    self.submission = nil
                }
            }
            do {
                let job = try await service.submit(reviewed, maxCostUSD: approved)
                monitor.useID(job.id, inPlaceOf: background)
                await self?.refreshJobs()
                guard let self else { return }
                // The preview follows the new job, so its progress and then its output are shown immediately.
                if self.jobs.contains(where: { $0.id == job.id }) {
                    self.selectJobForPreview(job.id)
                    LuttySectionRegistry.open("generation.jobs")
                }
                guard self.service === service, !Task.isCancelled else {
                    self.finishMonitoring(job)
                    return
                }
                switch job.state {
                case .pending, .running: self.startWaiting(job.id)
                case .ready: self.download(job.id)
                default: self.finishMonitoring(job)
                }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                monitor.finish(background, state: cancelled ? .paused : .failed,
                               detail: cancelled ? "Check AI Generation for any submitted job." : error.localizedDescription)
                if !cancelled { self?.report(error) }
                await self?.refreshJobs()
            }
        }
        submission = task
        jobMonitor.setCancellation(background, label: "Stop Local Task") { task.cancel() }
    }

    func refreshJobs() async {
        guard let service else { return }
        do {
            let loaded = try await service.jobs()
            if self.service === service {
                jobs = loaded
                if let selected = selectedJobID, !loaded.contains(where: { $0.id == selected }) { selectedJobID = nil }
                jobMonitor.keepRecent(loaded.prefix(24).map { job in
                    let (state, detail) = monitorState(for: job)
                    return BackgroundJob(id: job.id, title: "Generate \(job.kind.rawValue)", kind: .generation,
                                         state: state, detail: detail, recentAt: job.createdAt)
                })
            }
        } catch { report(error) }
    }

    func refreshBudget() async {
        guard let service else { return }
        do {
            let loaded = try await service.budget()
            if self.service === service { budget = loaded }
        } catch {
            if self.service === service { report(error) }
        }
    }

    func updateBudget(_ budget: GenerationBudget) async -> Bool {
        guard let service else { return false }
        do {
            try await service.setBudget(budget)
            await refreshBudget()
            return true
        } catch {
            report(error)
            return false
        }
    }

    func refreshKeyUsage() async {
        guard let service, hasCredential else { return }
        do {
            let usage = try await service.keyUsage()
            if self.service === service { keyUsage = usage }
        } catch { report(error) }
    }

    func startWaiting(_ id: UUID) {
        let monitor = jobMonitor
        performJobAction(id, detail: "Waiting for OpenRouter", stopLabel: "Stop Monitoring") { [weak self] service in
            let job = try await service.wait(id)
            if job.state == .ready {
                monitor.run(id, detail: "Downloading result")
                // The monitor keeps this handler, so it holds the workspace weakly.
                monitor.setCancellation(id, label: "Stop Download") { [weak self] in
                    self?.stopWaiting(id)
                }
                return try await service.download(id)
            }
            return job
        }
    }

    func stopWaiting(_ id: UUID) {
        if let task = pending[id] {
            jobMonitor.markCancelRequested(id)
            task.cancel()
        }
    }

    func download(_ id: UUID) {
        performJobAction(id, detail: "Downloading result", stopLabel: "Stop Download") { service in
            try await service.download(id)
        }
    }

    private func performJobAction(_ id: UUID, detail: String, stopLabel: String,
                                  action: @escaping @MainActor (GenerationService) async throws -> GenerationJob) {
        guard let service, pending[id] == nil else { return }
        let title = jobs.first(where: { $0.id == id }).map { "Generate \($0.kind.rawValue)" } ?? "Generated media"
        waiting.insert(id)
        jobMonitor.queue([BackgroundJob(id: id, title: title, kind: .generation, detail: detail,
                                        cancellationLabel: stopLabel)]) { [weak self] id in
            self?.stopWaiting(id)
        }
        let monitor = jobMonitor
        pending[id] = Task { [weak self] in
            defer {
                if let self, self.service === service {
                    self.waiting.remove(id)
                    self.pending.removeValue(forKey: id)
                }
            }
            var completedJobID: UUID?
            do {
                let job = try await action(service)
                if let self, self.service === service || self.pending[id] == nil {
                    self.finishMonitoring(job)
                }
                if job.state == .completed { completedJobID = job.id }
            }
            catch {
                let cancelled = Task.isCancelled || error is CancellationError
                if let self {
                    if self.service === service || self.pending[id] == nil {
                        monitor.finish(id, state: cancelled ? .paused : .failed,
                                       detail: cancelled ? "Resume in AI Generation." : error.localizedDescription)
                    }
                    if !cancelled, self.service === service { self.report(error) }
                } else {
                    monitor.finish(id, state: cancelled ? .paused : .failed,
                                   detail: cancelled ? "Resume in AI Generation." : error.localizedDescription)
                }
            }
            await self?.refreshJobs()
            if let self, let completedJobID, self.service === service, self.jobs.contains(where: { $0.id == completedJobID }) {
                self.selectJobForPreview(completedJobID)
            }
        }
    }

    private func finishMonitoring(_ job: GenerationJob) {
        let (state, detail) = monitorState(for: job)
        jobMonitor.finish(job.id, state: state, detail: detail)
    }

    private func monitorState(for job: GenerationJob) -> (BackgroundJob.State, String?) {
        switch job.state {
        case .completed: (.completed, job.message)
        case .cancelled: (.cancelled, job.message)
        case .failed, .expired, .unresolved: (.failed, job.message)
        case .submitting, .pending, .running: (.paused, "Resume monitoring in AI Generation.")
        case .ready: (.paused, "Result ready to download.")
        }
    }

    private func report(_ error: Error) {
        if error is CancellationError { return }
        message = (error as? GopassCredential.Failure)?.localizedDescription ??
            (error as? GenerationError)?.localizedDescription ?? "The generation operation could not complete."
    }
}
