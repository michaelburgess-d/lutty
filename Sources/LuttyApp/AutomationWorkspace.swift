import Foundation
import LuttyCore
import SwiftUI

@MainActor
final class AutomationWorkspace: ObservableObject {
    private struct Capture: Sendable {
        let before: Grade
        var after: Grade
        let title: String
        let mergeKey: String?
        let resetCuts: Bool
        var autoFrameMode: AutoFrameMode? = nil
        /// Set when the edit was Auto Style Controls, so the step measures each target again.
        var styleAutoMethod: StyleAutoMethod? = nil
        var styleAutoControls: Set<StyleAutoControl> = []
    }

    @Published private(set) var saved: [AutomationWorkflow] = []
    @Published private(set) var draft = AutomationWorkflow(name: "Untitled Workflow")
    @Published private(set) var recordingAsset: URL?
    @Published private(set) var processingSteps = false
    @Published private(set) var unsaved = false
    @Published private(set) var message: String?
    @Published private(set) var running = false
    @Published private(set) var saving = false
    @Published private(set) var report: [AutomationRunItem] = []
    @Published private(set) var loaded = false
    @Published var batchWorkflowID: UUID? {
        didSet {
            if oldValue != batchWorkflowID {
                report = []
                message = nil
            }
        }
    }

    private let library: URL
    private var loading = false
    private var canWriteLibrary = true
    private var pending: Capture?
    private var pendingTimer: Task<Void, Never>?
    private var queued: [Capture] = []
    private var worker: Task<Void, Never>?
    private var insertAt = 0

    init(library: URL = URL.applicationSupportDirectory.appending(path: "Lutty/Automations/workflows.json")) {
        self.library = library
    }

    var canEdit: Bool { loaded && recordingAsset == nil && !processingSteps && !saving }
    var batchWorkflow: AutomationWorkflow? { saved.first { $0.id == batchWorkflowID } }

    func load() async {
        guard !loaded, !loading else { return }
        loading = true
        defer {
            loading = false
            loaded = true
        }
        let url = library
        do {
            saved = try await Task.detached(priority: .utility) {
                guard FileManager.default.fileExists(atPath: url.path) else { return [] }
                let handle = try FileHandle(forReadingFrom: url)
                defer { try? handle.close() }
                let limit = 32 * 1024 * 1024
                let data = try handle.read(upToCount: limit + 1) ?? Data()
                guard data.count <= limit else { throw LuttyError.message("The workflow library is too large.") }
                let workflows = try JSONDecoder().decode([AutomationWorkflow].self, from: data)
                try workflows.forEach { try $0.validate() }
                guard Set(workflows.map(\.id)).count == workflows.count else {
                    throw LuttyError.message("The workflow library has duplicate identifiers.")
                }
                return workflows
            }.value
        } catch {
            canWriteLibrary = false
            message = "Could not read the workflow library. " + error.localizedDescription
        }
    }

    func select(_ id: UUID?) {
        guard canEdit, !unsaved else { return }
        if let id {
            guard let workflow = saved.first(where: { $0.id == id }) else { return }
            draft = workflow
        } else {
            draft = AutomationWorkflow(name: "Untitled Workflow")
        }
        report = []
        message = nil
    }

    func rename(_ title: String) {
        guard canEdit, title != draft.name else { return }
        draft.name = title
        unsaved = true
    }

    func begin(on asset: URL, at index: Int? = nil) {
        guard canEdit, !running else { return }
        insertAt = min(draft.steps.count, max(0, index ?? draft.steps.count))
        recordingAsset = asset
        report = []
        message = nil
    }

    func pause() {
        guard recordingAsset != nil else { return }
        recordingAsset = nil
        flushPending()
    }

    /// Queues a recorded edit. With `autoFrameMode`, the step reruns Auto Frame on each target instead of
    /// copying this asset's crop and geometry.
    func capture(asset: URL, before: Grade, after: Grade, title: String, mergeKey: String?, resetCuts: Bool = false,
                 autoFrameMode: AutoFrameMode? = nil,
                 styleAuto: (method: StyleAutoMethod, controls: Set<StyleAutoControl>)? = nil) {
        guard recordingAsset == asset else { return }
        let reruns = autoFrameMode != nil || styleAuto != nil
        if !reruns, let mergeKey, pending?.mergeKey == mergeKey {
            pending?.after = after
        } else {
            flushPending()
            pending = Capture(before: before, after: after, title: title, mergeKey: reruns ? nil : mergeKey,
                              resetCuts: resetCuts, autoFrameMode: autoFrameMode,
                              styleAutoMethod: styleAuto?.method, styleAutoControls: styleAuto?.controls ?? [])
        }
        if mergeKey == nil {
            flushPending()
        } else {
            pendingTimer?.cancel()
            pendingTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
                self?.flushPending()
            }
        }
    }

    func finishGesture() { flushPending() }

    func sliderEditing(_ editing: Bool) {
        if !editing { finishGesture() }
    }

    private func flushPending() {
        pendingTimer?.cancel()
        pendingTimer = nil
        guard let item = pending else { return }
        pending = nil
        queued.append(item)
        guard worker == nil else { return }
        processingSteps = true
        worker = Task { [weak self] in
            guard let self else { return }
            defer {
                self.processingSteps = false
                self.worker = nil
            }
            while !self.queued.isEmpty {
                let capture = self.queued.removeFirst()
                do {
                    guard self.draft.steps.count < AutomationWorkflow.stepLimit else {
                        throw LuttyError.message("This workflow has reached its step limit.")
                    }
                    let step = try await Task.detached(priority: .utility) { () throws -> AutomationStep? in
                        if let method = capture.styleAutoMethod {
                            return try AutomationStep.autoStyleControlsStep(title: capture.title, method: method,
                                                                            controls: capture.styleAutoControls)
                        }
                        if let mode = capture.autoFrameMode {
                            let aspect = capture.after.crop
                            return try AutomationStep.autoFrameStep(
                                title: capture.title, aspect: aspect,
                                customRatio: aspect == .custom ? capture.after.effectiveCropRatio : nil, mode: mode.rawValue)
                        }
                        return try AutomationStep.capture(before: capture.before, after: capture.after, title: capture.title,
                                                          availableStyles: capture.after.layerStyles, resetCuts: capture.resetCuts)
                    }.value
                    if let step {
                        self.draft.steps.insert(step, at: self.insertAt)
                        self.insertAt += 1
                        self.unsaved = true
                    }
                } catch {
                    self.message = error.localizedDescription
                    self.recordingAsset = nil
                    self.pendingTimer?.cancel()
                    self.pendingTimer = nil
                    self.pending = nil
                    self.queued.removeAll()
                }
            }
        }
    }

    func move(_ id: UUID, by offset: Int) {
        guard canEdit, let index = draft.steps.firstIndex(where: { $0.id == id }),
              draft.steps.indices.contains(index + offset) else { return }
        draft.steps.swapAt(index, index + offset)
        unsaved = true
    }

    func remove(_ id: UUID) {
        guard canEdit, let index = draft.steps.firstIndex(where: { $0.id == id }) else { return }
        draft.steps.remove(at: index)
        unsaved = true
    }

    func revert() {
        guard canEdit else { return }
        draft = saved.first { $0.id == draft.id } ?? AutomationWorkflow(name: "Untitled Workflow")
        unsaved = false
        report = []
        message = nil
    }

    func save() {
        guard canEdit else { return }
        var entry = draft
        entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        var next = saved
        if let index = next.firstIndex(where: { $0.id == entry.id }) { next[index] = entry }
        else { next.append(entry) }
        write(next, validating: entry) { [self] in
            draft = entry
            unsaved = false
            message = "Saved “\(entry.name)”."
        }
    }

    func removeSaved(_ id: UUID) {
        guard canEdit else { return }
        write(saved.filter { $0.id != id }) { [self] in
            if batchWorkflowID == id { batchWorkflowID = nil }
            if draft.id == id {
                unsaved = false
                select(nil)
            }
        }
    }

    func importWorkflow(from url: URL) {
        guard canEdit, !unsaved else { return }
        do {
            let imported = try AutomationWorkflow.load(from: url)
            draft = AutomationWorkflow(name: imported.name, steps: imported.steps)
            unsaved = true
            save()
        } catch { message = error.localizedDescription }
    }

    func exportWorkflow(to url: URL) {
        guard canEdit else { return }
        let workflow = draft
        saving = true
        Task {
            defer { saving = false }
            do {
                try await Task.detached(priority: .utility) {
                    try Self.workflowData(workflow).write(to: url, options: .atomic)
                }.value
                message = "Exported “\(workflow.name)”."
            } catch { message = error.localizedDescription }
        }
    }

    private nonisolated static func workflowData(_ workflow: AutomationWorkflow) throws -> Data {
        try workflow.validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(workflow)
        guard data.count <= AutomationWorkflow.fileSizeLimit else {
            throw LuttyError.message("This workflow exceeds the portable file size limit. Remove steps and try again.")
        }
        return data
    }

    private func write(_ workflows: [AutomationWorkflow], validating entry: AutomationWorkflow? = nil,
                       completion: @escaping () -> Void) {
        guard loaded, canWriteLibrary else {
            message = "The workflow library could not be updated."
            return
        }
        saving = true
        let url = library
        Task {
            do {
                try await Task.detached(priority: .utility) {
                    if let entry { _ = try Self.workflowData(entry) }
                    let data = try JSONEncoder().encode(workflows)
                    guard data.count <= 32 * 1024 * 1024 else {
                        throw LuttyError.message("The workflow library is too large.")
                    }
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                            withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                }.value
                saved = workflows
                saving = false
                completion()
            } catch {
                message = error.localizedDescription
                saving = false
            }
        }
    }

    func startRun() {
        running = true
        message = nil
        report = []
    }

    func endRun(_ items: [AutomationRunItem], message: String) {
        running = false
        report = items
        self.message = message
    }
}

struct AutomationRunItem: Identifiable, Sendable {
    let id: URL
    let error: String?
}
