import Foundation
import LuttyCore
import SwiftUI

@MainActor
final class GenerationWorkspace: ObservableObject {
    @Published var kind = GenerationKind.image
    @Published var prompt = ""
    @Published var search = ""
    @Published var selectedModelID: String?
    @Published var provider = ""
    @Published var resolution = ""
    @Published var aspectRatio = ""
    @Published var duration = 0
    @Published var quality = ""
    @Published var outputFormat = ""
    @Published var audio: Bool?
    @Published var references: [GenerationReference] = []
    @Published var stripMetadata = true
    @Published private(set) var focusRequest = 0
    @Published private(set) var models: [GenerationModel] = []
    @Published private(set) var details: GenerationModel?
    @Published private(set) var jobs: [GenerationJob] = []
    @Published private(set) var hasCredential = false
    @Published private(set) var keyUsage: GenerationKeyUsage?
    @Published private(set) var budget = GenerationBudget()
    @Published private(set) var waiting: Set<UUID> = []
    @Published private(set) var loadingModels = false
    @Published private(set) var working = false
    @Published var message: String?
    @Published var quote: GenerationQuote?

    private let jobMonitor: BackgroundJobs
    private var service: GenerationService?
    private var modelLoadID = UUID()
    private var reviewTask: Task<Void, Never>?
    private var submission: Task<Void, Never>?
    private var pending: [UUID: Task<Void, Never>] = [:]

    init(jobMonitor: BackgroundJobs) {
        self.jobMonitor = jobMonitor
    }

    var activeDetails: GenerationModel? {
        guard let details, details.id == selectedModelID, details.kind == kind else { return nil }
        return details
    }

    var canReview: Bool {
        guard let details = activeDetails else { return false }
        return hasCredential && !working &&
            (details.maximumReferences == 0 || references.count <= details.maximumReferences) &&
            !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func focusPrompt() { focusRequest += 1 }

    func open() async {
        guard service == nil else { return }
        do {
            let (newService, hasKey) = try await Task.detached {
                let key = try GenerationCredential.load()
                return (try GenerationService(apiKey: key), key != nil)
            }.value
            guard !Task.isCancelled, service == nil else { return }
            installService(newService, hasKey: hasKey)
            if hasKey { Task { await refreshKeyUsage() } }
        } catch { report(error) }
    }

    func keyFromGopass() async -> String? {
        message = nil
        do {
            return try await GopassCredential.read()
        } catch is CancellationError {
            return nil
        } catch {
            message = error.localizedDescription
            return nil
        }
    }

    func updateKey(_ key: String?) async -> Bool {
        do {
            let newService = try await Task.detached {
                let service = try GenerationService(apiKey: key)
                if let key { try GenerationCredential.save(key) }
                else { try GenerationCredential.remove() }
                return service
            }.value
            installService(newService, hasKey: key != nil)
            Task {
                async let refreshUsage: Void = refreshKeyUsage()
                async let refreshModels: Void = loadModels(refresh: true)
                _ = await (refreshUsage, refreshModels)
            }
            return service != nil
        } catch {
            report(error)
            return false
        }
    }

    private func installService(_ newService: GenerationService, hasKey: Bool) {
        reviewTask?.cancel()
        submission?.cancel()
        for id in pending.keys { stopWaiting(id) }
        pending.removeAll()
        waiting.removeAll()
        modelLoadID = UUID()
        models = []
        clearModelOptions()
        selectedModelID = nil
        service = newService
        hasCredential = hasKey
        keyUsage = nil
        message = nil
        Task {
            await refreshJobs()
            await refreshBudget()
        }
    }

    func loadModels(refresh: Bool = false) async {
        if service == nil { await open() }
        guard let service, !Task.isCancelled else { return }
        let loadID = UUID()
        modelLoadID = loadID
        let requested = kind
        loadingModels = true
        defer { if modelLoadID == loadID { loadingModels = false } }
        do {
            let catalog = try await service.models(kind: requested, refresh: refresh)
            guard !Task.isCancelled, modelLoadID == loadID, kind == requested else { return }
            models = catalog.sorted {
                let first = $0.shelfPriority, second = $1.shelfPriority
                return first == second ? $0.name.localizedStandardCompare($1.name) == .orderedAscending : first < second
            }
            if !catalog.contains(where: { $0.id == selectedModelID }) {
                selectedModelID = nil
                clearModelOptions()
            } else if activeDetails == nil {
                await loadDetails()
            }
        } catch {
            if !Task.isCancelled, modelLoadID == loadID { report(error) }
        }
    }

    func loadDetails() async {
        guard let service, let chosen = models.first(where: { $0.id == selectedModelID && $0.kind == kind }) else { return }
        if details?.id == chosen.id, details?.kind == chosen.kind { return }
        clearModelOptions()
        do {
            let resolved = try await service.details(for: chosen)
            guard !Task.isCancelled, kind == chosen.kind, selectedModelID == chosen.id else { return }
            details = resolved
            updateReferenceRoles(resolved.referenceRoles)
        } catch {
            if !Task.isCancelled, selectedModelID == chosen.id { report(error) }
        }
    }

    private func clearModelOptions() {
        details = nil
        provider = ""
        quality = ""
        resolution = ""
        outputFormat = ""
        aspectRatio = ""
        duration = 0
        audio = nil
        quote = nil
    }

    func addReferences(_ files: [URL]) {
        guard let details = activeDetails, details.maximumReferences > 0 else {
            message = "Choose a model that accepts reference files."
            return
        }
        let available = max(0, details.maximumReferences - references.count)
        let existing = Set(references.map(\.file))
        var unique = existing
        let validFiles = files.filter { $0.isFileURL && GradeEngine.isStill($0) }
        if validFiles.count != files.count { message = "Choose still images for generation references." }
        let additions = validFiles.map(\.standardizedFileURL).filter { unique.insert($0).inserted }
        if additions.count > available {
            message = "This model accepts up to \(details.maximumReferences) reference files."
        }
        references += additions.prefix(available).map { GenerationReference(file: $0) }
        updateReferenceRoles(details.referenceRoles)
    }

    func assignReferenceRole(_ role: GenerationReferenceRole?, to file: URL) {
        guard let index = references.firstIndex(where: { $0.file == file }) else { return }
        if kind == .video, let role, role != .reference, let other = references.firstIndex(where: { $0.file != file && $0.role == role }) {
            references[other].role = references[index].role
        }
        references[index].role = role
    }

    private func updateReferenceRoles(_ roles: [GenerationReferenceRole]) {
        var available = roles
        for index in references.indices {
            let current = references[index].role
            let fallback: GenerationReferenceRole? = available.contains(.reference) ? .reference : available.first
            let assigned = current.flatMap { available.contains($0) ? $0 : nil } ?? fallback
            references[index].role = assigned
            if kind == .video, let assigned, assigned != .reference { available.removeAll { $0 == assigned } }
        }
    }

    func request(folder: URL?) -> GenerationRequest? {
        guard let details = activeDetails else { return nil }
        return GenerationRequest(modelID: details.id, kind: kind, prompt: prompt,
                                 provider: option(provider), outputFormat: option(outputFormat),
                                 resolution: option(resolution), aspectRatio: option(aspectRatio),
                                 duration: duration == 0 ? nil : duration, quality: option(quality), generateAudio: audio,
                                 references: details.maximumReferences > 0 && !references.isEmpty ? references : nil,
                                 stripReferenceMetadata: stripMetadata,
                                 outputDirectory: folder?.appending(path: "generated") ?? service?.defaultOutputDirectory)
    }

    func review(folder: URL?) {
        guard let service, canReview, let candidate = request(folder: folder) else { return }
        working = true
        message = nil
        let background = jobMonitor.start("Get generation estimate", kind: .generation)
        let task = Task {
            defer {
                working = false
                reviewTask = nil
            }
            do {
                let reviewed = try await service.plan(candidate)
                try Task.checkCancellation()
                if self.service === service, candidate == request(folder: folder) { quote = reviewed }
                jobMonitor.finish(background)
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                jobMonitor.finish(background, state: cancelled ? .cancelled : .failed,
                                  detail: cancelled ? nil : error.localizedDescription)
                if !cancelled { report(error) }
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
        let task = Task {
            defer {
                working = false
                submission = nil
            }
            do {
                let job = try await service.submit(reviewed, maxCostUSD: approved)
                jobMonitor.useID(job.id, inPlaceOf: background)
                await refreshJobs()
                guard self.service === service, !Task.isCancelled else {
                    finishMonitoring(job)
                    return
                }
                switch job.state {
                case .pending, .running: startWaiting(job.id)
                case .ready: download(job.id)
                default: finishMonitoring(job)
                }
            } catch {
                let cancelled = Task.isCancelled || error is CancellationError
                jobMonitor.finish(background, state: cancelled ? .paused : .failed,
                                  detail: cancelled ? "Check AI Generation for any submitted job." : error.localizedDescription)
                if !cancelled { report(error) }
                await refreshJobs()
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
        do { budget = try await service.budget() }
        catch { report(error) }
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
        performJobAction(id, detail: "Waiting for OpenRouter", stopLabel: "Stop Monitoring") { service in
            let job = try await service.wait(id)
            if job.state == .ready {
                self.jobMonitor.run(id, detail: "Downloading result")
                self.jobMonitor.setCancellation(id, label: "Stop Download") { [weak self] in self?.stopWaiting(id) }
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
        pending[id] = Task {
            defer {
                if self.service === service {
                    waiting.remove(id)
                    pending.removeValue(forKey: id)
                }
            }
            do {
                let job = try await action(service)
                if self.service === service || pending[id] == nil { finishMonitoring(job) }
            }
            catch {
                let cancelled = Task.isCancelled || error is CancellationError
                if self.service === service || pending[id] == nil {
                    jobMonitor.finish(id, state: cancelled ? .paused : .failed,
                                      detail: cancelled ? "Resume in AI Generation." : error.localizedDescription)
                }
                if !cancelled, self.service === service { report(error) }
            }
            await refreshJobs()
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

    private func option(_ value: String) -> String? { value.isEmpty ? nil : value }

    private func report(_ error: Error) {
        if error is CancellationError { return }
        message = (error as? GenerationError)?.localizedDescription ?? "The generation operation could not complete."
    }
}
