import AppKit
import Combine
import Foundation
import LuttyCore
import SwiftUI
import LuttyGeneration

enum CloudAISection: String, CaseIterable, Hashable {
    case generate
    case edit
}

@MainActor
final class GenerationWorkspace: ObservableObject {
    @Published var section: CloudAISection = .generate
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
    @Published private(set) var periodSpendUSD: Decimal = 0
    @Published private(set) var waiting: Set<UUID> = []
    @Published private(set) var working = false
    /// What went wrong, or what to know, with the one thing to do next.
    @Published var notice: GenerationNotice?
    /// OpenRouter refused the key the last time Lutty used it, so "Connected" would be wrong.
    @Published private(set) var keyRejected = false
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
    /// `notice` as one line of text, for places that only show a message. Setting it posts a plain notice.
    var message: String? {
        get { notice?.text }
        set { notice = newValue.map { GenerationNotice(severity: .info, title: $0) } }
    }
    /// Repeats the free step the current notice is about. A paid request is never repeated from here.
    private var retry: (() -> Void)?
    /// Notifies `Workspace` whenever `activePreviewJob` changes so `WorkspaceStage` updates without observing all of
    /// `GenerationWorkspace`.
    var onPreviewJobChanged: ((GenerationJob?) -> Void)?
    /// Opens Cloud AI in the workspace when an Activity row asks to preview a job.
    var onOpenCloudAIPage: (() -> Void)?
    /// Imports generated output files into Media and switches to Media when an Activity row asks to show them.
    var onShowFilesInMedia: (([URL]) -> Void)?

    private let jobMonitor: BackgroundJobs
    private let defaults: UserDefaults
    private var service: GenerationService?
    private var serviceLoadedCredentials = false
    private var preparingGopass = false
    private var checkingGopass: GenerationService?
    private var dismissedActivityJobIDs: Set<UUID> = []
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
    private let cleanupImage: GenerationDraft
    private let cleanupVideo: GenerationDraft
    private weak var reviewingDraft: GenerationDraft?
    private var focusedRequest = 0
    private var openedCleanupRequest = 0
    private var seededCleanupPrompts: Set<GenerationKind> = []
    private var settingsObservers: [AnyCancellable] = []

    init(jobMonitor: BackgroundJobs, defaults: UserDefaults = .standard) {
        self.jobMonitor = jobMonitor
        self.defaults = defaults
        let usesSharedSettings = defaults === UserDefaults.standard
        let defaultStripMetadata = usesSharedSettings
            ? LuttySettings.shared.stripGenerationReferenceMetadata
            : true
        credentialSource = usesSharedSettings
            ? LuttySettings.shared.openRouterCredentialSource
            : (defaults.string(forKey: CredentialSource.preference)
                .flatMap(CredentialSource.init(rawValue:)) ?? .disconnected)
        shelves = GenerationShelfChoices(defaults: defaults)
        let drafts: [GenerationKind: GenerationDraft] = [
            .image: GenerationDraft(.image, stripMetadata: defaultStripMetadata),
            .video: GenerationDraft(.video, stripMetadata: defaultStripMetadata),
        ]
        cleanupImage = GenerationDraft(.image, cleanup: true, stripMetadata: defaultStripMetadata)
        cleanupVideo = GenerationDraft(.video, cleanup: true, stripMetadata: defaultStripMetadata)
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
            LuttySettings.shared.$stripGenerationReferenceMetadata.dropFirst().removeDuplicates()
                .sink { [weak self] next in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        for draft in self.allDrafts {
                            draft.stripMetadata = next
                        }
                    }
                }
                .store(in: &settingsObservers)
            LuttySettings.shared.$cloudAIEnabled.dropFirst().removeDuplicates()
                .sink { [weak self] enabled in
                    MainActor.assumeIsolated {
                        self?.handleCloudAIEnabledChanged(enabled)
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
        LuttySettings.shared.cloudAIEnabled && hasCredential && !working && draft.request(outputDirectory: nil) != nil
    }

    /// What the person chose in the key sheet, saved together with the key.
    struct ConnectionChoices {
        /// Nil leaves the spending limits as they are.
        var limit: GenerationLimitChoice?
        /// The sheet's own switch. A key never turns Cloud AI on by itself.
        var cloudAIOn: Bool?
    }

    /// The limit goes in before Cloud AI can come on, so nothing can be sent in between without it.
    private func apply(_ choices: ConnectionChoices, on service: GenerationService) async -> Bool {
        if let limit = choices.limit {
            do {
                let current = try await service.budget()
                let next = limit.applied(to: current)
                if next != current { try await service.setBudget(next) }
            } catch {
                report(error, during: .savingLimit)
                return false
            }
            await refreshBudget()
        }
        if let on = choices.cloudAIOn, defaults === UserDefaults.standard, LuttySettings.shared.cloudAIEnabled != on {
            LuttySettings.shared.cloudAIEnabled = on
            if on {
                notice = .init(severity: .info, title: "Cloud AI is on.", message: "Turn it off in Settings › Cloud AI.")
            }
        }
        return true
    }

    /// Saves the key sheet's limit and switch when the key itself stays the same.
    func updateConnection(_ choices: ConnectionChoices) async -> Bool {
        if service == nil { await open() }
        guard let service else { return false }
        return await apply(choices, on: service)
    }

    private func handleCloudAIEnabledChanged(_ enabled: Bool) {
        if !enabled {
            reviewTask?.cancel()
            submission?.cancel()
            teardownBag.cancel("keyUsage")
            for id in Array(pending.keys) { stopWaiting(id) }
            quote = nil
            reviewingDraft = nil
            return
        }
        if credentialSource == .gopass && (!serviceLoadedCredentials || !hasCredential) {
            if !serviceLoadedCredentials {
                installService(nil, hasKey: false)
            }
            teardownBag.replace("enableReconnect", task: Task { [weak self] in
                await self?.open()
            })
        } else if service == nil {
            teardownBag.replace("enableReconnect", task: Task { [weak self] in
                await self?.open()
            })
        } else if hasCredential {
            teardownBag.replace("keyUsage", task: Task { [weak self] in
                await self?.refreshKeyUsage()
            })
        }
        catalogRevision += 1
    }

    /// Switches between Cloud AI's `Generate` (`Video` / `Image`) and `Edit` (`Cloud Edit`) sub-tabs.
    func selectSection(_ next: CloudAISection) {
        if section != next { section = next }
        switch next {
        case .generate:
            let wasCleanup = activeDraft.cleanup
            activate(draft(mode))
            if wasCleanup { showingJobPreview = true }
        case .edit:
            activate(cleanupDraft)
        }
    }

    /// Makes a draft the one Review Cost and the shortcuts act on. Leaving a draft cancels a cost review still
    /// being prepared for it and drops its quote, so a sheet never opens for a request that is no longer shown.
    func activate(_ draft: GenerationDraft) {
        if draft.cleanup {
            if section != .edit { section = .edit }
            clearJobPreview()
        } else {
            if section != .generate { section = .generate }
            let kind = Self.composerKind(draft.kind)
            if mode != kind { mode = kind }
        }
        guard activeDraft !== draft else { return }
        reviewTask?.cancel()
        if reviewingDraft !== draft { quote = nil }
        activeDraft = draft
    }

    /// Opens the active composer section (`generation.video`, `generation.image`, or `generation.prompt` in Cloud Edit)
    /// as a choice made for the person, then asks the field to take focus.
    func focusPrompt() {
        if activeDraft.cleanup || section == .edit {
            LuttySectionRegistry.open("generation.prompt")
        } else {
            LuttySectionRegistry.open(mode == .video ? "generation.video" : "generation.image")
        }
        focusRequest += 1
    }

    /// Switches the active Generate composer target between Video and Image, keeping each mode's own prompt,
    /// references, model, and options intact.
    func selectMode(_ kind: GenerationKind, persist: Bool = true) {
        let wasCleanup = activeDraft.cleanup
        let kind = Self.composerKind(kind)
        let next = draft(kind)
        if section != .generate { section = .generate }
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
        section = .edit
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
        // The starting instruction is filled in once. After that the person's own words stay, whichever file follows.
        if !seededCleanupPrompts.contains(cleanupDraft.kind) {
            seededCleanupPrompts.insert(cleanupDraft.kind)
            if cleanupDraft.prompt.isEmpty {
                cleanupDraft.prompt = GenerationCleanupMode.denoise.prompt(for: cleanupDraft.kind)
            }
        }
        activate(cleanupDraft)
    }

    /// True once the instructions say something of the person's own. From then on Edit stays on its file and offers
    /// Switch to This File, instead of following the selection.
    var cleanupPromptEdited: Bool {
        let prompt = cleanupDraft.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return false }
        return ![GenerationCleanupMode.denoise, .color].contains { $0.prompt(for: cleanupDraft.kind) == prompt }
    }

    /// Whether Edit should load `selection` by itself: it shows another file, or none, and nothing would be lost.
    func shouldFollowSelection(_ selection: URL?) -> Bool {
        guard section == .edit, let selection, !working, quote == nil else { return false }
        return cleanupSource?.file != selection && !cleanupPromptEdited
    }

    func open() async {
        let enabled = LuttySettings.shared.cloudAIEnabled
        if let service {
            if enabled && credentialSource == .gopass && (!serviceLoadedCredentials || !hasCredential) {
                if !serviceLoadedCredentials {
                    installService(nil, hasKey: false)
                    _ = await openGopass()
                } else {
                    _ = await checkGopass(for: service)
                }
            }
            return
        }
        let source = credentialSource
        if source == .gopass {
            if enabled {
                _ = await openGopass()
                return
            }
            // Zero-egress local-only SQLite open so prior local outputs and local budget snapshot still display.
            if let localOnly = try? await Task.detached(operation: { try GenerationService(apiKey: nil) }).value,
               !Task.isCancelled, service == nil, credentialSource == source {
                installService(localOnly, hasKey: false, loadedCredentials: false)
            }
            return
        }
        do {
            let (newService, hasKey) = try await Task.detached {
                let key = source == .keychain ? try GenerationCredential.load() : nil
                return (try GenerationService(apiKey: key), key != nil)
            }.value
            guard !Task.isCancelled, service == nil, credentialSource == source else { return }
            installService(newService, hasKey: hasKey, loadedCredentials: true)
            if hasKey && LuttySettings.shared.cloudAIEnabled {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
        } catch {
            guard service == nil, credentialSource == source else { return }
            if let anonymous = try? await Task.detached(operation: { try GenerationService(apiKey: nil) }).value,
               service == nil, credentialSource == source {
                installService(anonymous, hasKey: false, loadedCredentials: false)
            }
            if credentialSource == source {
                report(error, during: .connectingKey) { [weak self] in
                    guard let self else { return }
                    self.installService(nil, hasKey: false)
                    Task { await self.open() }
                }
            }
        }
    }

    /// Reads the key once before switching to gopass, so a failed or cancelled attempt leaves the setup as it was.
    func connectFromGopass(_ choices: ConnectionChoices = .init()) async -> Bool {
        guard !preparingGopass else { return false }
        preparingGopass = true
        defer { preparingGopass = false }
        do {
            _ = try await GopassCredential.read()
            let newService = try await Task.detached {
                try GenerationService(apiKey: nil, loadAPIKey: { try await GopassCredential.read() })
            }.value
            try Task.checkCancellation()
            selectCredentialSource(.gopass)
            installService(newService, hasKey: true, loadedCredentials: true)
            guard await apply(choices, on: newService) else { return false }
            if LuttySettings.shared.cloudAIEnabled {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
            return true
        } catch {
            report(error, during: .connectingKey)
            return false
        }
    }

    private func reopen() { Task { await open() } }

    private func openGopass() async -> Bool {
        guard !preparingGopass else { return false }
        preparingGopass = true
        defer { preparingGopass = false }
        do {
            let newService = try await Task.detached {
                try GenerationService(apiKey: nil, loadAPIKey: { try await GopassCredential.read() })
            }.value
            guard !Task.isCancelled, credentialSource == .gopass, service == nil else { return false }
            installService(newService, hasKey: false, loadedCredentials: true)
            return await checkGopass(for: newService)
        } catch {
            if credentialSource == .gopass { report(error, during: .connectingKey) { [weak self] in self?.reopen() } }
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
            notice = nil
            if LuttySettings.shared.cloudAIEnabled {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
            return true
        } catch {
            if service === generation { report(error, during: .connectingKey) { [weak self] in self?.reopen() } }
            return false
        }
    }

    func connectFromKeychain(_ choices: ConnectionChoices = .init()) async -> Bool {
        do {
            let newService = try await Task.detached {
                guard let key = try GenerationCredential.load() else { throw GenerationError.missingCredential }
                return try GenerationService(apiKey: key)
            }.value
            selectCredentialSource(.keychain)
            installService(newService, hasKey: true, loadedCredentials: true)
            guard await apply(choices, on: newService) else { return false }
            if LuttySettings.shared.cloudAIEnabled {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
            return true
        } catch {
            report(error, during: .connectingKey)
            return false
        }
    }

    /// Saves or, with nil, forgets the key. `choices` carries the spending limit and the Cloud AI switch from the same
    /// sheet; without them neither changes.
    func updateKey(_ key: String?, _ choices: ConnectionChoices = .init()) async -> Bool {
        let removeFromKeychain = credentialSource == .keychain
        do {
            let newService = try await Task.detached {
                let service = try GenerationService(apiKey: key)
                if let key { try GenerationCredential.save(key) }
                else if removeFromKeychain { try GenerationCredential.remove() }
                return service
            }.value
            selectCredentialSource(key == nil ? .disconnected : .keychain)
            installService(newService, hasKey: key != nil, loadedCredentials: true)
            guard await apply(choices, on: newService) else { return false }
            if key != nil, LuttySettings.shared.cloudAIEnabled {
                teardownBag.replace("keyUsage", task: Task { [weak self] in await self?.refreshKeyUsage() })
            }
            return true
        } catch {
            report(error, during: .connectingKey)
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

    private func installService(_ newService: GenerationService?, hasKey: Bool, loadedCredentials: Bool = false) {
        reviewTask?.cancel()
        submission?.cancel()
        teardownBag.cancel("keyUsage")
        teardownBag.cancel("serviceRefresh")
        for id in Array(pending.keys) { stopWaiting(id) }
        pending.removeAll()
        waiting.removeAll()
        quote = nil
        reviewingDraft = nil
        service = newService
        serviceLoadedCredentials = newService != nil && loadedCredentials
        hasCredential = hasKey
        keyUsage = nil
        keyRejected = false
        clearNotice()
        guard newService != nil else { return }
        for draft in Array(drafts.values) + [cleanupImage, cleanupVideo] { draft.resetCatalog() }
        catalogRevision += 1
        teardownBag.replace("serviceRefresh", task: Task { [weak self] in
            await self?.refreshJobs()
            await self?.refreshBudget()
        })
    }

    func loadModels(for draft: GenerationDraft, refresh: Bool = false) async {
        guard LuttySettings.shared.cloudAIEnabled else { return }
        if service == nil { await open() }
        guard LuttySettings.shared.cloudAIEnabled, let service, !Task.isCancelled else { return }
        do {
            try await draft.loadModels(using: service, refresh: refresh) { catalog in
                displayedModels(for: draft, catalog: catalog)
            }
        }
        catch {
            guard self.service === service, !Task.isCancelled else { return }
            report(error, during: .loadingModels) { [weak self, weak draft] in
                guard let self, let draft else { return }
                Task { await self.loadModels(for: draft, refresh: refresh) }
            }
        }
    }

    /// Reads roughly what each shown model costs with the current settings, from published prices. Models without a
    /// price keep "Price shown before you send"; a failure changes nothing else.
    func loadPrices(for draft: GenerationDraft) async {
        guard LuttySettings.shared.cloudAIEnabled, let service, !draft.catalog.isEmpty else { return }
        await draft.loadPrices(using: service, models: displayedModels(for: draft))
    }

    /// Lists every group's catalog for Settings ▸ Cloud AI, one after another.
    func loadShelfCatalogs(refresh: Bool = false) async {
        guard LuttySettings.shared.cloudAIEnabled else { return }
        for draft in allDrafts {
            guard LuttySettings.shared.cloudAIEnabled, !Task.isCancelled else { return }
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
        guard LuttySettings.shared.cloudAIEnabled, let service else { return }
        do { try await draft.loadDetails(using: service) }
        catch {
            guard self.service === service, !Task.isCancelled else { return }
            report(error, during: .loadingModels) { [weak self, weak draft] in
                guard let self, let draft else { return }
                Task { await self.loadDetails(for: draft) }
            }
        }
    }

    /// Adds references to the composer. Cloud Edit takes its one source from Media, so references added while it is
    /// shown go to the composer's current output, which then becomes the visible task.
    func addReferences(_ files: [URL]) { addReferences(files, to: activeDraft.cleanup ? draft(mode) : activeDraft) }

    func addReferences(_ files: [URL], to draft: GenerationDraft) {
        activate(draft)
        if let notice = draft.addReferences(files) { message = notice }
    }

    func invalidateQuote(for draft: GenerationDraft) {
        if reviewingDraft === draft { quote = nil }
    }

    /// Why a file can't be sent to Cloud AI. The workspace sets it.
    var fileUnavailableReason: (URL) -> String? = { _ in nil }

    /// Says why, and returns true, when one of the request's files can't be sent.
    private func refuses(_ request: GenerationRequest) -> Bool {
        guard let reason = request.references?.lazy.compactMap({ self.fileUnavailableReason($0.file) }).first else { return false }
        message = reason
        return true
    }

    func review(folder: URL?, draft: GenerationDraft? = nil) {
        guard LuttySettings.shared.cloudAIEnabled else { return }
        let draft = draft ?? activeDraft
        let output = folder?.appending(path: "generated") ?? service?.defaultOutputDirectory
        guard let service, canReview(draft), let candidate = draft.request(outputDirectory: output) else { return }
        activate(draft)
        guard !refuses(candidate) else { return }
        working = true
        clearNotice()
        reviewingDraft = draft
        let background = jobMonitor.start("Get Cloud AI price", kind: .generation, sourceDestination: .generation)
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
                    await self.refreshBudget()
                    self.quote = reviewed
                }
                monitor.finish(background)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                let problem = cancelled ? nil : GenerationNotice.describing(error, during: .checkingPrice)
                monitor.finish(background, state: cancelled ? .cancelled : .failed, detail: problem?.text)
                if !cancelled {
                    self?.report(error, during: .checkingPrice) { [weak self, draft] in
                        self?.review(folder: folder, draft: draft)
                    }
                }
            }
        }
        reviewTask = task
        jobMonitor.setCancellation(background) { task.cancel() }
    }

    func submit(_ reviewed: GenerationQuote) {
        guard LuttySettings.shared.cloudAIEnabled, let service, let approved = reviewed.upperBoundUSD, !working,
              !refuses(reviewed.request) else { return }
        working = true
        quote = nil
        clearNotice()
        let title = "Generate \(reviewed.request.kind.rawValue)"
        let shortModel = reviewed.request.modelID.split(separator: "/").last.map(String.init) ?? reviewed.request.modelID
        let background = jobMonitor.start(title, kind: .generation, detail: "Sending to OpenRouter",
                                          scope: shortModel, sourceDestination: .generation)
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
                if cancelled {
                    if let self {
                        self.pauseMonitorJob(
                            background,
                            title: title,
                            scope: shortModel,
                            detail: "Look in Cloud AI to see whether this was sent.",
                            resumable: false,
                            attachment: nil,
                            actions: nil,
                            onResume: nil
                        )
                    } else {
                        monitor.markPaused(background, reason: .userPaused,
                                           detail: "Look in Cloud AI to see whether this was sent.", resumable: false)
                    }
                } else {
                    monitor.finish(background, state: .failed,
                                   detail: GenerationNotice.describing(error, during: .submitting)?.text)
                    self?.report(error, during: .submitting)
                }
                await self?.refreshJobs()
            }
        }
        submission = task
        jobMonitor.setCancellation(background, label: "Stop") { task.cancel() }
    }

    func refreshJobs() async {
        guard let service else { return }
        do {
            let loaded = try await service.jobs()
            if self.service === service {
                jobs = loaded
                if let selected = selectedJobID, !loaded.contains(where: { $0.id == selected }) { selectedJobID = nil }
                var recentEntries: [BackgroundJob] = []
                var actionsByID: [UUID: ActivityRowActions] = [:]
                var resumableJobs: [(id: UUID, isReady: Bool)] = []
                for job in loaded.prefix(24) {
                    let keepVisible = waiting.contains(job.id)
                        || job.state == .ready
                        || job.state == .unresolved
                        || !dismissedActivityJobIDs.contains(job.id)
                    guard keepVisible else { continue }
                    let (state, detail) = monitorState(for: job)
                    let isPaused = state == .paused
                    let attachment = activityAttachment(for: job)
                    let actions = activityActions(for: job)
                    let outputURL = job.state == .completed ? Self.preferredOutputURL(for: job) : nil
                    recentEntries.append(BackgroundJob(
                        id: job.id,
                        title: "Generate \(job.kind.rawValue)",
                        kind: .generation,
                        state: state,
                        detail: detail,
                        recentAt: job.createdAt,
                        outputURL: outputURL,
                        pauseReason: isPaused ? .userPaused : nil,
                        scope: job.shortModel,
                        resumable: isPaused,
                        sourceDestination: .generation,
                        attachment: attachment
                    ))
                    actionsByID[job.id] = actions
                    if isPaused && !waiting.contains(job.id) {
                        resumableJobs.append((job.id, job.state == .ready))
                    }
                }
                jobMonitor.keepRecent(recentEntries, actionsByID: actionsByID)
                for item in resumableJobs {
                    let jobID = item.id
                    let isReady = item.isReady
                    let resumeAction: () -> Void = { [weak self] in
                        if isReady {
                            self?.download(jobID)
                        } else {
                            self?.startWaiting(jobID)
                        }
                    }
                    jobMonitor.setPauseResumeHandlers(jobID, resume: resumeAction, runNow: resumeAction)
                }
                await refreshBudget()
            }
        } catch {
            report(error, during: .readingJobs) { [weak self] in
                guard let self else { return }
                Task { await self.refreshJobs() }
            }
        }
    }

    /// Looks up jobs that were still being made when Lutty last quit. These are free status checks: nothing is sent to
    /// be made, nothing is downloaded, and a finished one waits as "Ready to download".
    func checkUnfinishedJobs() async {
        guard LuttySettings.shared.cloudAIEnabled else { return }
        await open()
        guard LuttySettings.shared.cloudAIEnabled, hasCredential else { return }
        await refreshJobs()
        for job in jobs where job.needsStatusCheck && !waiting.contains(job.id) {
            performJobAction(job.id, detail: "Checking with OpenRouter", stopLabel: "Stop Checking") { service in
                try await service.wait(job.id)
            }
        }
    }

    /// The current limits, for a sheet that may open before Cloud AI does. Reads only this Mac's record: no key.
    /// False when they couldn't be read, so `budget` may not be what is saved.
    func readBudget() async -> Bool {
        guard service == nil else { return await refreshBudget() }
        do {
            let snapshot = try await Task.detached { try await GenerationService(apiKey: nil).budgetSnapshot() }.value
            // Cloud AI opened meanwhile, so its own answer is the one to show.
            guard service == nil else { return await refreshBudget() }
            budget = snapshot.budget
            periodSpendUSD = snapshot.periodSpendUSD
            return true
        } catch {
            guard service == nil else { return await refreshBudget() }
            report(error, during: .readingLimit)
            return false
        }
    }

    @discardableResult
    func refreshBudget() async -> Bool {
        guard let service else { return false }
        do {
            let snapshot = try await service.budgetSnapshot()
            guard self.service === service else { return await refreshBudget() }
            budget = snapshot.budget
            periodSpendUSD = snapshot.periodSpendUSD
            return true
        } catch {
            guard self.service === service else { return await refreshBudget() }
            report(error, during: .readingLimit)
            return false
        }
    }

    func updateBudget(_ budget: GenerationBudget) async -> Bool {
        if service == nil { await open() }
        guard let service else { return false }
        do {
            try await service.setBudget(budget)
            await refreshBudget()
            return true
        } catch {
            report(error, during: .savingLimit)
            return false
        }
    }

    func refreshKeyUsage() async {
        guard LuttySettings.shared.cloudAIEnabled, let service, hasCredential else { return }
        do {
            let usage = try await service.keyUsage()
            if self.service === service {
                keyUsage = usage
                keyRejected = false
            }
        } catch {
            guard self.service === service else { return }
            if case GenerationError.http(401, _) = error { keyRejected = true }
            report(error, during: .connectingKey) { [weak self] in
                guard let self else { return }
                Task { await self.refreshKeyUsage() }
            }
        }
    }

    func startWaiting(_ id: UUID) {
        guard LuttySettings.shared.cloudAIEnabled else {
            notice = .init(severity: .info, title: "Cloud AI is off.", message: "Turn it on to check this job.",
                           action: .turnOnCloudAI)
            return
        }
        let monitor = jobMonitor
        performJobAction(id, detail: "Waiting for OpenRouter", stopLabel: "Stop Checking") { [weak self] service in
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
            task.cancel()
        }
    }

    func download(_ id: UUID) {
        guard LuttySettings.shared.cloudAIEnabled else {
            notice = .init(severity: .info, title: "Cloud AI is off.", message: "Turn it on to download this result.",
                           action: .turnOnCloudAI)
            return
        }
        performJobAction(id, detail: "Downloading result", stopLabel: "Stop Download") { service in
            try await service.download(id)
        }
    }

    private func performJobAction(_ id: UUID, detail: String, stopLabel: String,
                                  action: @escaping @MainActor (GenerationService) async throws -> GenerationJob) {
        guard LuttySettings.shared.cloudAIEnabled, let service, pending[id] == nil else { return }
        dismissedActivityJobIDs.remove(id)
        let knownJob = jobs.first(where: { $0.id == id })
        let stage: GenerationNotice.Stage = knownJob?.state == .ready ? .downloading : .checkingJob
        let title = knownJob.map { "Generate \($0.kind.rawValue)" } ?? "Generated media"
        let scope = knownJob?.shortModel
        let initialAttachment = knownJob.map(activityAttachment(for:))
        let initialActions = knownJob.map(activityActions(for:))
        waiting.insert(id)
        jobMonitor.queue([BackgroundJob(id: id, title: title, kind: .generation, detail: detail,
                                        cancellationLabel: stopLabel, scope: scope, resumable: true,
                                        sourceDestination: .generation, attachment: initialAttachment)]) { [weak self] id in
            self?.stopWaiting(id)
        }
        jobMonitor.setPauseResumeHandlers(id, pause: { [weak self] in self?.stopWaiting(id) })
        if let initialActions {
            jobMonitor.setActivityActions(id, initialActions)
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
                    let currentJob = self.jobs.first(where: { $0.id == id })
                    let attachment = currentJob.map(self.activityAttachment(for:)) ?? initialAttachment
                    let actions = currentJob.map(self.activityActions(for:)) ?? initialActions
                    if self.service === service || self.pending[id] == nil {
                        if cancelled {
                            let isReady = currentJob?.state == .ready
                            self.pauseMonitorJob(
                                id,
                                title: title,
                                scope: currentJob?.shortModel ?? scope,
                                detail: isReady ? "Result ready to download." : Self.stoppedCheckingText,
                                resumable: true,
                                attachment: attachment,
                                actions: actions,
                                onResume: { [weak self] in
                                    if isReady { self?.download(id) } else { self?.startWaiting(id) }
                                }
                            )
                        } else {
                            monitor.finish(id, state: .failed, detail: GenerationNotice.describing(error, during: stage)?.text,
                                           attachment: attachment, actions: actions)
                        }
                    }
                    if !cancelled, self.service === service {
                        self.report(error, during: stage) { [weak self] in
                            if stage == .downloading { self?.download(id) } else { self?.startWaiting(id) }
                        }
                    }
                } else if cancelled {
                    monitor.markPaused(id, reason: .userPaused, detail: Self.stoppedCheckingText,
                                       resumable: true, attachment: initialAttachment)
                } else {
                    monitor.finish(id, state: .failed, detail: GenerationNotice.describing(error, during: stage)?.text,
                                   attachment: initialAttachment, actions: initialActions)
                }
            }
            await self?.refreshJobs()
            if let self, let completedJobID, self.service === service, self.jobs.contains(where: { $0.id == completedJobID }) {
                self.selectJobForPreview(completedJobID)
            }
        }
    }

    private func pauseMonitorJob(
        _ id: UUID,
        title: String,
        scope: String?,
        detail: String,
        resumable: Bool,
        attachment: ActivityAttachment?,
        actions: ActivityRowActions?,
        onResume: (() -> Void)?
    ) {
        if jobMonitor.entries.first(where: { $0.id == id })?.state == .cancelling {
            let paused = BackgroundJob(
                id: id,
                title: title,
                kind: .generation,
                state: .paused,
                detail: detail,
                recentAt: .now,
                outputURL: nil,
                pauseReason: .userPaused,
                scope: scope,
                resumable: resumable,
                sourceDestination: .generation,
                attachment: attachment
            )
            jobMonitor.queue([paused]) { _ in }
        }
        jobMonitor.markPaused(
            id,
            reason: .userPaused,
            detail: detail,
            resumable: resumable,
            attachment: attachment,
            onResume: onResume
        )
        if let actions {
            jobMonitor.setActivityActions(id, actions)
        }
    }

    private func finishMonitoring(_ job: GenerationJob) {
        let attachment = activityAttachment(for: job)
        let actions = activityActions(for: job)
        switch job.state {
        case .completed:
            jobMonitor.finish(
                job.id,
                state: .completed,
                detail: job.message,
                outputURL: Self.preferredOutputURL(for: job),
                attachment: attachment,
                actions: actions
            )
        case .cancelled:
            jobMonitor.finish(
                job.id,
                state: .cancelled,
                detail: job.message,
                attachment: attachment,
                actions: actions
            )
        case .failed, .expired, .unresolved:
            jobMonitor.finish(
                job.id,
                state: .failed,
                detail: job.problem()?.text ?? job.message,
                attachment: attachment,
                actions: actions
            )
        case .submitting, .pending, .running:
            let jobID = job.id
            pauseMonitorJob(
                job.id,
                title: "Generate \(job.kind.rawValue)",
                scope: job.shortModel,
                detail: Self.stoppedCheckingText,
                resumable: true,
                attachment: attachment,
                actions: actions,
                onResume: { [weak self] in self?.startWaiting(jobID) }
            )
        case .ready:
            let jobID = job.id
            pauseMonitorJob(
                job.id,
                title: "Generate \(job.kind.rawValue)",
                scope: job.shortModel,
                detail: "Result ready to download.",
                resumable: true,
                attachment: attachment,
                actions: actions,
                onResume: { [weak self] in self?.download(jobID) }
            )
        }
    }

    private static func preferredOutputURL(for job: GenerationJob) -> URL? {
        job.resultFiles.first { FileManager.default.fileExists(atPath: $0.path) } ?? job.resultFiles.first
    }

    func activityAttachment(for job: GenerationJob) -> ActivityAttachment {
        let costLabel: String? = if let actual = job.actualUSD {
            generationMoney(actual)
        } else if job.reservedUSD > 0 {
            "~\(generationMoney(job.reservedUSD))"
        } else {
            nil
        }
        return ActivityAttachment(
            costLabel: costLabel,
            resultCount: job.resultFiles.count,
            isReadyDownload: job.state == .ready,
            isUnresolvedCharge: job.state == .unresolved,
            secondaryURLs: Array(job.resultFiles.dropFirst())
        )
    }

    func activityActions(for job: GenerationJob) -> ActivityRowActions {
        let existing = job.resultFiles.filter { FileManager.default.fileExists(atPath: $0.path) }
        let media = existing.filter(MediaFiles.isMedia)
        let fallbackFolder: URL? = existing.isEmpty
            ? (job.resultFiles.first?.deletingLastPathComponent()).flatMap {
                FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
            }
            : nil
        let jobID = job.id
        return ActivityRowActions(
            onReveal: (!existing.isEmpty || fallbackFolder != nil) ? {
                if !existing.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(existing)
                } else if let fallbackFolder {
                    NSWorkspace.shared.activateFileViewerSelecting([fallbackFolder])
                }
            } : nil,
            onDownload: job.state == .ready ? { [weak self] in
                self?.download(jobID)
            } : nil,
            onPreview: { [weak self] in
                guard let self else { return }
                self.selectJobForPreview(jobID)
                self.onOpenCloudAIPage?()
            },
            onShowInMedia: (job.state == .completed && !media.isEmpty) ? { [weak self] in
                self?.clearJobPreview()
                self?.onShowFilesInMedia?(media)
            } : nil,
            onDismiss: { [weak self] in
                guard let self else { return }
                self.dismissedActivityJobIDs.insert(jobID)
                if self.selectedJobID == jobID { self.selectedJobID = nil }
            }
        )
    }

    private func monitorState(for job: GenerationJob) -> (BackgroundJob.State, String?) {
        switch job.state {
        case .completed: (.completed, job.message)
        case .cancelled: (.cancelled, job.message)
        case .failed, .expired, .unresolved: (.failed, job.problem()?.text ?? job.message)
        case .submitting, .pending, .running: (.paused, Self.stoppedCheckingText)
        case .ready: (.paused, "Result ready to download.")
        }
    }

    static let stoppedCheckingText = "Not finished when Lutty last checked. Resume to check again."

    /// Shows a failure in plain words. `retry` must be free: loading, checking or downloading, never sending.
    private func report(_ error: any Error, during stage: GenerationNotice.Stage, retry: (() -> Void)? = nil) {
        guard let next = GenerationNotice.describing(error, during: stage) else { return }
        notice = next
        self.retry = next.action == .tryAgain ? retry : nil
    }

    func clearNotice() {
        notice = nil
        retry = nil
    }

    /// Nil when there is nothing to repeat, so the banner leaves out Try Again.
    var canRetry: Bool { retry != nil }

    func retryNotice() {
        let again = retry
        clearNotice()
        again?()
    }
}
