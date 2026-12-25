import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyProject
import LuttyWorkflow

enum WorkflowViewMode: String, CaseIterable, Sendable {
    case list
    case graph

    var title: String {
        switch self {
        case .list: "List"
        case .graph: "Graph"
        }
    }

    var symbol: String {
        switch self {
        case .list: "list.bullet"
        case .graph: "point.3.connected.trianglepath.dotted"
        }
    }
}

enum WorkflowRunScope: String, CaseIterable, Identifiable, Sendable {
    case current
    case selected
    case picked
    case shown
    case unifyReel
    case compositeProject

    var id: Self { self }

    var runsOnFiles: Bool {
        switch self {
        case .current, .selected, .picked, .shown: true
        case .unifyReel, .compositeProject: false
        }
    }
}

struct WorkflowCanvasViewState: Equatable, Sendable {
    var viewMode: WorkflowViewMode = .list
    var panOffset: CGSize = .zero
    var zoom: CGFloat = 1.0
    var hasCustomViewport: Bool = false
}

struct WorkflowNodeMiniPreview: @unchecked Sendable {
    let workflowID: UUID
    let nodeID: UUID
    let nodeTitle: String
    let source: URL
    let image: CGImage?
    let statusLabel: String
    let detail: String?
}

enum EnhanceRecording: Sendable {
    case run([EnhanceStep], AudioEdits.LoudnessTarget)
    case toggle(EnhanceStep, enabled: Bool)
}

@MainActor
final class AutomationWorkspace: ObservableObject {
    private struct Capture: Sendable {
        let before: Grade
        var after: Grade
        let title: String
        let mergeKey: String?
        let resetCuts: Bool
        var leavesTimedItems = false
        var autoFrameMode: AutoFrameMode? = nil
        /// Set when the edit was Auto Style Controls, so the step measures each target again.
        var styleAutoMethod: StyleAutoMethod? = nil
        var styleAutoControls: Set<StyleAutoControl> = []
        var moments: (before: ClipMoments, after: ClipMoments)?
        var momentsAction: AutomationWorkflow.MomentsAction? = nil
        var enhance: EnhanceRecording?
    }

    @Published private(set) var saved: [AutomationWorkflow] = []
    @Published private(set) var draft = AutomationWorkflow(name: "Untitled Workflow")
    @Published private(set) var recordingAsset: URL?
    /// Changes on the Unify tab are being recorded as Unify steps.
    @Published private(set) var recordingUnify = false
    /// Changes on Record › Composite are being recorded as Composite steps.
    @Published private(set) var recordingComposite = false
    @Published private(set) var processingSteps = false
    @Published private(set) var unsaved = false
    @Published private(set) var message: String?
    @Published private(set) var running = false
    @Published private(set) var saving = false
    @Published private(set) var report: [AutomationRunItem] = []
    @Published private(set) var lastRunPurpose: AutomationRunPurpose?
    @Published private(set) var recordingCapturedCount: Int = 0
    @Published private(set) var loaded = false
    @Published private(set) var canWriteLibrary = true
    @Published private(set) var libraryLoadError: String?
    /// The workflow removed last, so its row in the library can put it back.
    @Published private(set) var lastRemovedWorkflow: AutomationWorkflow?
    private var lastRemovedPlace: (index: Int, offeredInBatch: Bool)?
    /// Shared run & Preview Flow scope picker (`UX-108`, `UX-242`, `UXP-5`).
    @Published var runScope: WorkflowRunScope = .current
    /// Whether saving this draft should also offer/select it in Batch › Apply (`UX-108`).
    @Published var offerDraftInBatchOnSave: Bool = false
    @Published var batchWorkflowID: UUID? {
        didSet {
            if oldValue != batchWorkflowID {
                report = []
                message = nil
                selectedBatchNodeID = nil
                if dryRunWorkflowID != batchWorkflowID {
                    dryRunState.clear()
                }
                inspectedNodePreview = nil
                syncBatchOfferFlag()
                onInvalidateDryRun?()
            }
        }
    }
    @Published var viewMode: WorkflowViewMode = .list {
        didSet {
            var state = canvasViewStates[draft.id] ?? WorkflowCanvasViewState()
            state.viewMode = viewMode
            canvasViewStates[draft.id] = state
        }
    }
    @Published var batchViewMode: WorkflowViewMode = .list
    @Published var selectedNodeID: UUID? {
        didSet {
            if selectedNodeID != nil {
                selectedEdgeID = nil
            }
        }
    }
    @Published var selectedEdgeID: UUID? {
        didSet {
            if selectedEdgeID != nil {
                selectedNodeID = nil
            }
        }
    }
    @Published var selectedBatchNodeID: UUID?
    @Published var showMiniPreview: Bool = true
    @Published private(set) var dryRunState = WorkflowDryRunState()
    @Published private(set) var graphError: String?
    @Published private(set) var graphUndo = WorkflowGraphUndoStack()
    @Published var inspectedNodePreview: WorkflowNodeMiniPreview?

    var dryRunReport: WorkflowDryRunReport? { dryRunState.report }
    var dryRunWorkflowID: UUID? { dryRunState.workflowID }
    var dryRunTargetCount: Int { dryRunState.targetCount }
    var dryRunProcessedCount: Int { dryRunState.processedCount }
    var dryRunRunning: Bool { dryRunState.isRunning }
    var dryRunStale: Bool { dryRunState.isStale }
    var dryRunPartialNotice: String? { dryRunState.partialScanNotice }

    /// Remembered per-workflow `List | Graph` choice and canvas pan/zoom (UI state only, never an edit; `UX-240`).
    private var canvasViewStates: [UUID: WorkflowCanvasViewState] = [:]
    /// Stashed user workflow draft while a guided workflow tutorial runs (`UX-287`).
    private var stashedTutorialDraft: (draft: AutomationWorkflow, unsaved: Bool)?
    /// True while a guided tutorial owns the active `"Tutorial Workflow"` draft (`UX-287`).
    private(set) var usingTutorialWorkflowDraft = false
    /// Monotonic epoch incremented whenever `draft` is stashed, swapped, or restored so stale async captures cannot mutate the wrong draft (`UX-287`).
    private var draftEpoch: UInt64 = 0

    /// Invoked whenever in-flight dry-run/preview tasks should be cancelled by `Workspace`.
    var onInvalidateDryRun: (() -> Void)?
    /// Invoked whenever a graph edit, undo, or redo occurs so `Workspace` can clear stale notices.
    var onGraphDraftMutated: (() -> Void)?
    /// Shows a failure in the status bar too, for when Last Run is out of sight.
    var onFailure: ((FailureText) -> Void)?
    /// The action with this name worked, so its earlier failure can go.
    var onSuccess: ((String) -> Void)?

    var canUndoGraph: Bool { canEdit && !running && graphUndo.canUndo }
    var canRedoGraph: Bool { canEdit && !running && graphUndo.canRedo }
    var undoGraphTitle: String? { graphUndo.undoLabel.map { "Undo \($0)" } }
    var redoGraphTitle: String? { graphUndo.redoLabel.map { "Redo \($0)" } }

    var isRecording: Bool {
        recordingAsset != nil || recordingUnify || recordingComposite
    }

    /// Stateful starting section for Workflows (`UX-108`, `O-1`, `UXP-1`, Plan 116 §2.2) for `LuttySectionRegistry`:
    /// - Empty draft: `"workflows.record"`
    /// - Draft with steps (saved or unsaved): `"workflows.workflow"` (since Run header is pinned!)
    var preferredStartingSectionID: String {
        if draft.actionableCount == 0 {
            return "workflows.record"
        }
        return "workflows.workflow"
    }

    /// Info-area Mode slot copy when Graph mode is active (`UX-240`, Batch 2 `StatusTrayModel` hook).
    var workflowGraphModeSummary: String {
        "Graph Mode · Esc to return"
    }

    /// Info-area Recording slot copy while recording steps (`UX-108`, `O-19`, Batch 2 `StatusTrayModel` hook).
    var recordingInfoSummary: String? {
        guard isRecording else { return nil }
        let count = max(recordingCapturedCount, draft.actionableCount)
        return "Recording Steps · \(count) captured"
    }

    /// Collapsed header summary for `Last Run` (`UX-108` item 8).
    var lastRunHeaderDetail: String? {
        if !report.isEmpty {
            let verb = lastRunPurpose == .apply ? "Applied" : "Preview"
            let skipped = report.count(where: { $0.filteredOut || $0.error != nil })
            let filesText = "\(report.count) \(report.count == 1 ? "file" : "files")"
            return skipped > 0 ? "\(verb) · \(filesText) · \(skipped) skipped" : "\(verb) · \(filesText)"
        }
        if message != nil {
            switch lastRunPurpose {
            case .apply: return "Applied"
            case .preview: return "Preview"
            case nil: return "Notice"
            }
        }
        return nil
    }

    /// Whether the currently open draft corresponds to a workflow saved in the library.
    var isDraftSavedInLibrary: Bool {
        saved.contains(where: { $0.id == draft.id })
    }

    /// Unified disabled reason for `Manage…` actions on unsaved drafts (`UX-108`, `UXP-9`).
    var manageUnsavedReason: String? {
        guard !isDraftSavedInLibrary else { return nil }
        return "Save the workflow to export or remove it."
    }

    var manageExportAvailability: ActionAvailability {
        .firstBlocker([
            .when(canEdit, disabledReason: "Pause recording or wait for saving to finish."),
            .when(isDraftSavedInLibrary, disabledReason: "Save the workflow to export or remove it."),
            .when(draft.actionableCount > 0, disabledReason: "Save the workflow to export or remove it."),
        ])
    }

    var manageRevertAvailability: ActionAvailability {
        .firstBlocker([
            .when(canEdit, disabledReason: "Pause recording or wait for saving to finish."),
            .when(unsaved, disabledReason: "No unsaved changes to revert."),
        ])
    }

    var manageRemoveAvailability: ActionAvailability {
        .firstBlocker([
            .when(!running, disabledReason: "Wait for the running workflow to finish."),
            .when(canEdit, disabledReason: "Pause recording or wait for saving to finish."),
            .when(isDraftSavedInLibrary, disabledReason: "Save the workflow to export or remove it."),
        ])
    }

    func savedCanvasViewport(for workflowID: UUID) -> (panOffset: CGSize, zoom: CGFloat)? {
        guard let state = canvasViewStates[workflowID], state.hasCustomViewport else { return nil }
        return (state.panOffset, state.zoom)
    }

    func saveCanvasViewport(for workflowID: UUID, panOffset: CGSize, zoom: CGFloat) {
        guard panOffset.width.isFinite, panOffset.height.isFinite, zoom.isFinite, zoom > 0 else { return }
        var state = canvasViewStates[workflowID] ?? WorkflowCanvasViewState()
        state.panOffset = panOffset
        state.zoom = zoom
        state.hasCustomViewport = true
        canvasViewStates[workflowID] = state
    }

    private func syncBatchOfferFlag() {
        let isOffered = batchWorkflowID == draft.id && draft.runsOnFiles
        if offerDraftInBatchOnSave != isOffered {
            offerDraftInBatchOnSave = isOffered
        }
    }

    /// Maps `ProjectTabPolicy.allowedWorkflowRunScopes` to `WorkflowRunScope` values in policy order (Plan 104.2, Plan 116 §2.2).
    func allowedRunScopes(for policy: ProjectTabPolicy) -> [WorkflowRunScope] {
        policy.allowedWorkflowRunScopes.compactMap { name in
            switch name {
            case "current": .current
            case "selected": .selected
            case "picked": .picked
            case "shown": .shown
            case "unifyReel": .unifyReel
            case "compositeProject": .compositeProject
            default: nil
            }
        }
    }

    /// Snaps `runScope` to the active project's first allowed scope whenever it falls outside
    /// `allowedRunScopes(for: policy)` (e.g. `.current` in `.mediaEdit`, `.unifyReel` in `.reel`,
    /// `.compositeProject` in `.composite`; Plan 104.2).
    func clampRunScope(for policy: ProjectTabPolicy) {
        let allowed = allowedRunScopes(for: policy)
        guard let fallback = allowed.first else { return }
        if !allowed.contains(runScope) {
            runScope = fallback
        }
    }

    private func normalizeRunScopeForDraft() {
        if runScope == .compositeProject && !draft.hasCompositeSteps {
            runScope = .current
        } else if runScope == .unifyReel && !draft.hasUnifySteps {
            runScope = .current
        }
    }

    private let library: URL
    private var loading = false
    private var pending: Capture?
    private var pendingTimer: Task<Void, Never>?
    private var queued: [Capture] = []
    private var worker: Task<Void, Never>?
    private var insertAt = 0
    private var amendableEnhanceID: UUID?
    private struct UnifyCapture {
        let before: UnifyCommit
        var after: UnifyCommit
        let title: String
        let mergeKey: String?
    }
    private var pendingUnify: UnifyCapture?
    private var unifyTimer: Task<Void, Never>?
    private var unifyInsertAt = 0
    private var compositeInsertAt = 0
    private var pendingRunPurpose: AutomationRunPurpose?

    init(library: URL = URL.applicationSupportDirectory.appending(path: "Lutty/Automations/workflows.json")) {
        self.library = library
    }

    var canEdit: Bool { loaded && recordingAsset == nil && !recordingUnify && !recordingComposite && !processingSteps && !saving }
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
            libraryLoadError = FailureText(doing: "read the workflow library",
                                           unaffected: "The file is unchanged.", error: error).text
            message = libraryLoadError
        }
    }

    func select(_ id: UUID?) {
        guard canEdit, !unsaved else { return }
        if let id {
            guard let workflow = saved.first(where: { $0.id == id }) else { return }
            draft = workflow
            viewMode = canvasViewStates[workflow.id]?.viewMode ?? .list
            LuttySectionRegistry.open("workflows.workflow")
        } else {
            draft = AutomationWorkflow(name: "Untitled Workflow")
            viewMode = .list
            LuttySectionRegistry.open("workflows.record")
        }
        report = []
        message = nil
        lastRunPurpose = nil
        syncBatchOfferFlag()
        normalizeRunScopeForDraft()
        resetGraphSessionState(clearDryRun: true)
    }

    /// Stops any active recording and discards pending timers, queued captures, and async worker work
    /// without flushing into the current draft (`UX-287`).
    private func stopRecordingAndDiscardPending() {
        recordingAsset = nil
        recordingUnify = false
        recordingComposite = false
        recordingCapturedCount = 0
        pendingTimer?.cancel()
        pendingTimer = nil
        unifyTimer?.cancel()
        unifyTimer = nil
        worker?.cancel()
        worker = nil
        processingSteps = false
        pending = nil
        queued.removeAll()
        pendingUnify = nil
        amendableEnhanceID = nil
    }

    /// Stashes the user's open workflow draft (if unsaved or non-empty) and prepares a clean `"Tutorial Workflow"`
    /// draft for a guided tutorial (`UX-287`). Never touches undo or Automation history.
    func beginTutorialWorkflowDraft() {
        stopRecordingAndDiscardPending()
        draftEpoch &+= 1
        if stashedTutorialDraft == nil && (unsaved || !draft.steps.isEmpty || draft.actionableCount > 0) {
            stashedTutorialDraft = (draft: draft, unsaved: unsaved)
        }
        if let existing = saved.first(where: { $0.name == "Tutorial Workflow" }) {
            draft = AutomationWorkflow(id: existing.id, name: "Tutorial Workflow")
        } else {
            draft = AutomationWorkflow(name: "Tutorial Workflow")
        }
        unsaved = false
        viewMode = .list
        report = []
        message = nil
        lastRunPurpose = nil
        usingTutorialWorkflowDraft = true
        syncBatchOfferFlag()
        normalizeRunScopeForDraft()
        resetGraphSessionState(clearDryRun: true)
    }

    /// Stops any active tutorial recording directly without flushing pending captures, and restores the user's
    /// stashed workflow draft verbatim, or resets to a clean `"Untitled Workflow"` if nothing was stashed (`UX-287`).
    /// Never touches undo or Automation history.
    func endTutorialWorkflowDraft() {
        stopRecordingAndDiscardPending()
        draftEpoch &+= 1
        guard usingTutorialWorkflowDraft || stashedTutorialDraft != nil else { return }
        usingTutorialWorkflowDraft = false
        if let stashed = stashedTutorialDraft {
            stashedTutorialDraft = nil
            draft = stashed.draft
            unsaved = stashed.unsaved
        } else {
            draft = AutomationWorkflow(name: "Untitled Workflow")
            unsaved = false
        }
        report = []
        message = nil
        lastRunPurpose = nil
        syncBatchOfferFlag()
        normalizeRunScopeForDraft()
        resetGraphSessionState(clearDryRun: true)
    }

    func rename(_ title: String) {
        guard canEdit, title != draft.name else { return }
        draft.name = title
        unsaved = true
    }

    func begin(on asset: URL, at index: Int? = nil) {
        guard canEdit, !running else { return }
        insertAt = min(draft.steps.count, max(0, index ?? draft.steps.count))
        amendableEnhanceID = nil
        recordingCapturedCount = 0
        recordingAsset = asset
        report = []
        message = nil
        LuttySectionRegistry.open("workflows.workflow")
    }

    func pause() {
        var wasRecording = false
        if recordingUnify {
            wasRecording = true
            recordingUnify = false
            flushUnify()
        }
        if recordingComposite {
            wasRecording = true
            recordingComposite = false
        }
        if recordingAsset != nil {
            wasRecording = true
            recordingAsset = nil
            flushPending()
        }
        if wasRecording {
            recordingCapturedCount = 0
            LuttySectionRegistry.open("workflows.workflow")
        }
    }

    /// Record committed Composite layout, audio, output, and title card changes as Composite steps.
    func beginComposite(at index: Int? = nil) {
        guard canEdit, !running else { return }
        compositeInsertAt = min(draft.composite.count, max(0, index ?? draft.composite.count))
        recordingCapturedCount = 0
        recordingComposite = true
        report = []
        message = nil
    }

    /// Records a committed Composite step while Composite or workflow recording is active.
    func captureComposite(_ step: AutomationCompositeStep) {
        guard recordingComposite || recordingAsset != nil else { return }
        // Typing a title is one edit, so its step takes each new version.
        if let index = draft.composite.firstIndex(where: { $0.id == step.id }), (try? step.validate()) != nil {
            draft.composite[index] = step
            invalidateDraftDryRunIfNeeded()
            unsaved = true
            return
        }
        guard totalRecordedStepCount < AutomationWorkflow.stepLimit else {
            message = "This workflow has reached its step limit."
            recordingComposite = false
            return
        }
        do {
            try step.validate()
        } catch {
            message = FailureText(doing: "record this step", error: error).text
            return
        }
        let before = makeDraftSnapshot()
        let at = recordingComposite ? min(compositeInsertAt, draft.composite.count) : draft.composite.count
        draft.composite.insert(step, at: at)
        if recordingComposite { compositeInsertAt = at + 1 }
        recordingCapturedCount += 1
        if draft.hasBranchingGraph {
            ensureSetNodeInBranchingGraph(.composite, before: before, label: "Record Step · \(step.title)")
        } else {
            syncLinearGraphIfPresent(before: before, recordingLabel: "Record Step · \(step.title)")
        }
        unsaved = true
    }

    /// Removes a recorded Composite step whose edit was undone while still recording.
    func takeBackComposite(_ id: UUID) {
        guard recordingComposite || recordingAsset != nil,
              let index = draft.composite.firstIndex(where: { $0.id == id }) else { return }
        let before = makeDraftSnapshot()
        let title = draft.composite.remove(at: index).title
        if index < compositeInsertAt { compositeInsertAt -= 1 }
        recordingCapturedCount = max(0, recordingCapturedCount - 1)
        // A graph with branches keeps its Composite node, which then has nothing to do.
        if draft.hasBranchingGraph {
            invalidateDraftDryRunIfNeeded()
        } else {
            syncLinearGraphIfPresent(before: before, recordingLabel: "Undo Step · \(title)")
        }
        unsaved = true
    }

    /// Record changes to the Unify reel's media, order, style and options as Unify steps, inserted at `index`
    /// among the Unify steps (at the end by default).
    func beginUnify(at index: Int? = nil) {
        guard canEdit, !running else { return }
        unifyInsertAt = min(draft.unify.count, max(0, index ?? draft.unify.count))
        recordingCapturedCount = 0
        recordingUnify = true
        report = []
        message = nil
        LuttySectionRegistry.open("workflows.workflow")
    }

    /// Queues a recorded Unify change. Changes with the same `mergeKey` in quick succession, such as a slider drag,
    /// become one step.
    func captureUnify(before: UnifyCommit, after: UnifyCommit, title: String, mergeKey: String?) {
        guard recordingUnify else { return }
        if let mergeKey, pendingUnify?.mergeKey == mergeKey {
            pendingUnify?.after = after
        } else {
            flushUnify()
            pendingUnify = UnifyCapture(before: before, after: after, title: title, mergeKey: mergeKey)
        }
        unifyTimer?.cancel()
        unifyTimer = nil
        if mergeKey == nil {
            flushUnify()
        } else {
            unifyTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
                self?.flushUnify()
            }
        }
    }

    private func flushUnify() {
        unifyTimer?.cancel()
        unifyTimer = nil
        guard let capture = pendingUnify else { return }
        pendingUnify = nil
        let steps = AutomationUnifyStep.capture(before: capture.before, after: capture.after, title: capture.title)
        guard !steps.isEmpty else { return }
        guard totalRecordedStepCount + steps.count <= AutomationWorkflow.stepLimit else {
            showStatus("This workflow has reached its step limit.")
            recordingUnify = false
            return
        }
        let before = makeDraftSnapshot()
        let at = min(unifyInsertAt, draft.unify.count)
        draft.unify.insert(contentsOf: steps, at: at)
        unifyInsertAt = at + steps.count
        recordingCapturedCount += steps.count
        if draft.hasBranchingGraph {
            ensureSetNodeInBranchingGraph(.unify, before: before, label: "Record Step · \(capture.title)")
        } else {
            syncLinearGraphIfPresent(before: before, recordingLabel: "Record Step · \(capture.title)")
        }
        unsaved = true
        LuttySectionRegistry.open("workflows.workflow")
    }

    /// Records an automatic Moments step (version 12) such as Find Moments or Keep Only Moments.
    func captureMomentsAction(asset: URL, action: AutomationWorkflow.MomentsAction, title: String) {
        guard recordingAsset == asset else { return }
        flushPending()
        pending = Capture(before: Grade(), after: Grade(), title: title, mergeKey: nil, resetCuts: false,
                          momentsAction: action)
        flushPending()
    }

    /// Queues a recorded edit. With `autoFrameMode`, the step reruns Auto Frame on each target instead of
    /// copying this asset's crop and geometry.
    /// With `holdsOpen`, the change belongs to a gesture still in progress: it merges with the pending step and no
    /// inactivity timer runs, so the step is written when the gesture ends (`sliderEditing(false)`).
    func capture(asset: URL, before: Grade, after: Grade, title: String, mergeKey: String?, holdsOpen: Bool = false,
                 resetCuts: Bool = false,
                 leavesTimedItems: Bool = false,
                 autoFrameMode: AutoFrameMode? = nil,
                 styleAuto: (method: StyleAutoMethod, controls: Set<StyleAutoControl>)? = nil,
                 moments: (before: ClipMoments, after: ClipMoments)? = nil,
                 enhance: EnhanceRecording? = nil) {
        guard recordingAsset == asset else { return }
        let reruns = autoFrameMode != nil || styleAuto != nil || enhance != nil
        let mergeKey = moments == nil ? mergeKey : nil
        if !reruns, let mergeKey, pending?.mergeKey == mergeKey {
            pending?.after = after
        } else {
            flushPending()
            pending = Capture(before: before, after: after, title: title, mergeKey: reruns ? nil : mergeKey,
                              resetCuts: resetCuts, leavesTimedItems: leavesTimedItems, autoFrameMode: autoFrameMode,
                              styleAutoMethod: styleAuto?.method, styleAutoControls: styleAuto?.controls ?? [],
                              moments: moments, enhance: enhance)
        }
        if mergeKey == nil {
            flushPending()
        } else if holdsOpen {
            pendingTimer?.cancel()
            pendingTimer = nil
        } else {
            pendingTimer?.cancel()
            pendingTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(650)) }
                catch { return }
                self?.flushPending()
            }
        }
    }

    func finishGesture() {
        flushPending()
        flushUnify()
    }

    func sliderEditing(_ editing: Bool) {
        if !editing { finishGesture() }
    }

    private func amendEnhance(_ step: EnhanceStep, enabled: Bool) throws -> Bool {
        // Only amend an adjacent run. Intervening edits must keep their recorded order.
        let index = insertAt - 1
        guard draft.steps.indices.contains(index), draft.steps[index].id == amendableEnhanceID,
              let run = draft.steps[index].enhance else { return false }
        var requested = Set(run.steps)
        if enabled { requested.insert(step) } else { requested.remove(step) }
        let before = makeDraftSnapshot()
        if requested.isEmpty {
            draft.steps.remove(at: index)
            insertAt -= 1
            amendableEnhanceID = nil
        } else {
            let original = draft.steps[index]
            draft.steps[index] = try AutomationStep.enhanceStep(id: original.id, title: original.title,
                                                                 steps: EnhanceStep.allCases.filter(requested.contains),
                                                                 automaticLoudnessTarget: run.automaticLoudnessTarget)
        }
        syncLinearGraphIfPresent(before: before, recordingLabel: "Edit Enhance Step")
        unsaved = true
        return true
    }

    private func flushPending() {
        pendingTimer?.cancel()
        pendingTimer = nil
        guard let item = pending else { return }
        pending = nil
        queued.append(item)
        guard worker == nil else { return }
        processingSteps = true
        let epoch = draftEpoch
        worker = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.draftEpoch == epoch {
                    self.processingSteps = false
                    self.worker = nil
                }
            }
            while !self.queued.isEmpty {
                guard !Task.isCancelled, self.draftEpoch == epoch else { return }
                let capture = self.queued.removeFirst()
                do {
                    if case .toggle(let step, let enabled) = capture.enhance,
                       try self.amendEnhance(step, enabled: enabled) { continue }
                    guard self.totalRecordedStepCount < AutomationWorkflow.stepLimit else {
                        throw LuttyError.message("This workflow has reached its step limit.")
                    }
                    let step = try await Task.detached(priority: .utility) { () throws -> AutomationStep? in
                        if let action = capture.momentsAction {
                            switch action {
                            case .findMoments(let force):
                                return try AutomationStep.findMomentsStep(title: capture.title, force: force)
                            case .keepOnlyMoments(let scope):
                                return try AutomationStep.keepOnlyMomentsStep(title: capture.title, scope: scope)
                            }
                        }
                        if case .run(let steps, let target) = capture.enhance {
                            return try AutomationStep.enhanceStep(title: capture.title, steps: steps,
                                                                   automaticLoudnessTarget: target)
                        }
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
                                                          availableStyles: capture.after.layerStyles, resetCuts: capture.resetCuts,
                                                          leavesTimedItems: capture.leavesTimedItems,
                                                          moments: capture.moments)
                    }.value
                    guard !Task.isCancelled, self.draftEpoch == epoch else { return }
                    self.onSuccess?("record this step")
                    if let step {
                        self.recordingCapturedCount += 1
                        if self.draft.hasBranchingGraph {
                            self.appendRecordedStepToBranchingGraph(step)
                        } else {
                            let before = self.makeDraftSnapshot()
                            let safeIndex = min(self.insertAt, self.draft.steps.count)
                            self.draft.steps.insert(step, at: safeIndex)
                            self.amendableEnhanceID = step.enhance == nil ? nil : step.id
                            self.insertAt = safeIndex + 1
                            self.syncLinearGraphIfPresent(before: before, recordingLabel: "Record Step · \(step.title)")
                            self.unsaved = true
                        }
                        LuttySectionRegistry.open("workflows.workflow")
                    }
                } catch {
                    guard !Task.isCancelled, self.draftEpoch == epoch else { return }
                    self.showFailure(error, doing: "record this step", unaffected: "Recording stopped. Your edit is kept.")
                    self.recordingAsset = nil
                    self.pendingTimer?.cancel()
                    self.pendingTimer = nil
                    self.pending = nil
                    self.queued.removeAll()
                }
            }
        }
    }

    /// Records an applied Batch Match Audio as one set-level step. Replaying it writes the recorded audio settings
    /// to the matching clips without measuring or solving again.
    func captureAudioMatch(transaction: BatchAudioMatch.Transaction, title: String = BatchAudioMatch.historyLabel) {
        guard recordingAsset != nil else { return }
        guard totalRecordedStepCount < AutomationWorkflow.stepLimit else {
            showStatus("This workflow has reached its step limit.")
            return
        }
        do {
            let step = try AutomationAudioMatchStep.capture(from: transaction, title: title)
            let before = makeDraftSnapshot()
            draft.audioMatch.append(step)
            recordingCapturedCount += 1
            if draft.hasBranchingGraph {
                ensureSetNodeInBranchingGraph(.audioMatch, before: before, label: "Record Step · \(title)")
            } else {
                syncLinearGraphIfPresent(before: before, recordingLabel: "Record Step · \(title)")
            }
            unsaved = true
            onSuccess?("record this step")
            LuttySectionRegistry.open("workflows.workflow")
        } catch {
            showFailure(error, doing: "record this step", unaffected: "Your edit is kept.")
        }
    }

    /// What a Match Audio step does when a recorded clip or a run's clip has no partner.
    func setAudioMatchPolicy(_ id: UUID, policy: AutomationAudioMatchStep.MissingTargetPolicy) {
        guard canEdit, let index = draft.audioMatch.firstIndex(where: { $0.id == id }),
              draft.audioMatch[index].missingTargetPolicy != policy else { return }
        draft.audioMatch[index].missingTargetPolicy = policy
        unsaved = true
    }

    /// Move a grade, Unify or Match Audio step within its own list.
    func move(_ id: UUID, by offset: Int) {
        guard canEdit else { return }
        let before = makeDraftSnapshot()
        let movedTitle: String
        if let index = draft.steps.firstIndex(where: { $0.id == id }) {
            guard draft.steps.indices.contains(index + offset) else { return }
            movedTitle = draft.steps[index].title
            draft.steps.swapAt(index, index + offset)
        } else if let index = draft.unify.firstIndex(where: { $0.id == id }) {
            guard draft.unify.indices.contains(index + offset) else { return }
            movedTitle = draft.unify[index].title
            draft.unify.swapAt(index, index + offset)
        } else if let index = draft.audioMatch.firstIndex(where: { $0.id == id }) {
            guard draft.audioMatch.indices.contains(index + offset) else { return }
            movedTitle = draft.audioMatch[index].title
            draft.audioMatch.swapAt(index, index + offset)
        } else if let index = draft.composite.firstIndex(where: { $0.id == id }) {
            guard draft.composite.indices.contains(index + offset) else { return }
            movedTitle = draft.composite[index].title
            draft.composite.swapAt(index, index + offset)
        } else {
            return
        }
        syncLinearGraphIfPresent(before: before, recordingLabel: "Reorder Step · \(movedTitle)")
        unsaved = true
    }

    func remove(_ id: UUID) {
        guard canEdit else { return }
        if draft.hasBranchingGraph,
           let node = draft.graph?.nodes.first(where: {
               if case .step(let step) = $0.kind { return step.id == id }
               return false
           }) {
            deleteGraphNode(node.id, healConnections: true)
            return
        }
        let before = makeDraftSnapshot()
        var removedSetKind: WorkflowNode.Kind? = nil
        let removedTitle: String
        if let index = draft.steps.firstIndex(where: { $0.id == id }) {
            removedTitle = draft.steps[index].title
            draft.steps.remove(at: index)
        } else if let index = draft.unify.firstIndex(where: { $0.id == id }) {
            removedTitle = draft.unify[index].title
            draft.unify.remove(at: index)
            if draft.unify.isEmpty { removedSetKind = .unify }
        } else if let index = draft.audioMatch.firstIndex(where: { $0.id == id }) {
            removedTitle = draft.audioMatch[index].title
            draft.audioMatch.remove(at: index)
            if draft.audioMatch.isEmpty { removedSetKind = .audioMatch }
        } else if let index = draft.composite.firstIndex(where: { $0.id == id }) {
            removedTitle = draft.composite[index].title
            draft.composite.remove(at: index)
            if draft.composite.isEmpty { removedSetKind = .composite }
        } else {
            return
        }
        if draft.hasBranchingGraph {
            if let removedSetKind {
                var next = draft.effectiveGraph
                let matchingIDs = next.nodes.filter { $0.kind == removedSetKind }.map(\.id)
                for nodeID in matchingIDs {
                    try? next.deleteNode(nodeID, healConnections: true)
                }
                if (try? next.validate()) != nil {
                    draft.setGraph(next)
                    if let selectedNodeID, next.node(id: selectedNodeID) == nil {
                        self.selectedNodeID = nil
                    }
                    if let selectedEdgeID, !next.edges.contains(where: { $0.id == selectedEdgeID }) {
                        self.selectedEdgeID = nil
                    }
                }
            }
            graphUndo.record(before: before, label: "Delete Step · \(removedTitle)")
            invalidateDraftDryRunIfNeeded()
        } else {
            syncLinearGraphIfPresent(before: before, recordingLabel: "Delete Step · \(removedTitle)")
        }
        unsaved = true
        normalizeRunScopeForDraft()
        onGraphDraftMutated?()
    }

    func revert() {
        guard canEdit else { return }
        draft = saved.first { $0.id == draft.id } ?? AutomationWorkflow(name: "Untitled Workflow")
        unsaved = false
        report = []
        message = nil
        lastRunPurpose = nil
        syncBatchOfferFlag()
        normalizeRunScopeForDraft()
        resetGraphSessionState(clearDryRun: true)
    }

    /// Saves the draft to the library. `onSaved` runs once the library is written.
    func save(onSaved: (() -> Void)? = nil) {
        guard canEdit else { return }
        var entry = draft
        entry.name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldOfferInBatch = offerDraftInBatchOnSave
        var next = saved
        if let index = next.firstIndex(where: { $0.id == entry.id }) { next[index] = entry }
        else { next.append(entry) }
        write(next, validating: entry) { [self] in
            draft = entry
            unsaved = false
            graphError = nil
            inspectedNodePreview = nil
            if let selectedNodeID, entry.effectiveGraph.node(id: selectedNodeID) == nil {
                self.selectedNodeID = nil
            }
            // UX-108 / UX-286: bridge Save -> Batch › Apply and automatically clear stale Unify-only batchWorkflowID.
            if !entry.runsOnFiles {
                if batchWorkflowID == entry.id { batchWorkflowID = nil }
                offerDraftInBatchOnSave = false
            } else if shouldOfferInBatch {
                batchWorkflowID = entry.id
                offerDraftInBatchOnSave = true
            } else if batchWorkflowID == entry.id {
                batchWorkflowID = nil
                offerDraftInBatchOnSave = false
            }
            showStatus("Saved “\(entry.name)”.")
            onSaved?()
        }
    }

    /// Toggles whether a saved, unmodified file-capable draft is immediately offered/selected in Batch › Apply (`UX-108`).
    func setOfferDraftInBatch(_ offered: Bool) {
        guard canEdit, !running else { return }
        if !draft.runsOnFiles && draft.actionableCount > 0 {
            offerDraftInBatchOnSave = false
            if batchWorkflowID == draft.id { batchWorkflowID = nil }
            return
        }
        offerDraftInBatchOnSave = offered
        if isDraftSavedInLibrary && !unsaved {
            if offered {
                batchWorkflowID = draft.id
            } else if batchWorkflowID == draft.id {
                batchWorkflowID = nil
            }
        }
    }

    func removeSaved(_ id: UUID) {
        guard canEdit, let index = saved.firstIndex(where: { $0.id == id }) else { return }
        let removed = saved[index]
        write(saved.filter { $0.id != id }) { [self] in
            lastRemovedWorkflow = removed
            lastRemovedPlace = (index, batchWorkflowID == id)
            if batchWorkflowID == id { batchWorkflowID = nil }
            if draft.id == id {
                unsaved = false
                select(nil)
            }
            // Undo is there.
            LuttySectionRegistry.open("workflows.library")
            luttyAnnounce("Removed \(removed.name). Undo is in Library.")
        }
    }

    /// Puts the last removed workflow back where it was in the library.
    func undoRemoveSaved() {
        guard canEdit, let removed = lastRemovedWorkflow else { return }
        guard !saved.contains(where: { $0.id == removed.id }) else {
            lastRemovedWorkflow = nil
            return
        }
        var next = saved
        next.insert(removed, at: min(lastRemovedPlace?.index ?? next.count, next.count))
        write(next) { [self] in
            if lastRemovedPlace?.offeredInBatch == true, batchWorkflowID == nil { batchWorkflowID = removed.id }
            lastRemovedWorkflow = nil
            lastRemovedPlace = nil
            luttyAnnounce("Restored \(removed.name).")
        }
    }

    func importWorkflow(from url: URL) {
        guard canEdit, !unsaved else { return }
        do {
            let imported = try AutomationWorkflow.load(from: url)
            draft = AutomationWorkflow(name: imported.name, steps: imported.steps, unify: imported.unify,
                                       audioMatch: imported.audioMatch, composite: imported.composite,
                                       graph: imported.graph)
            normalizeRunScopeForDraft()
            resetGraphSessionState(clearDryRun: true)
            unsaved = true
            save()
            onSuccess?("import the workflow")
        } catch { showFailure(error, doing: "import the workflow", unaffected: "Your workflows are unchanged.") }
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
                showStatus("Exported “\(workflow.name)”.")
                onSuccess?("export the workflow")
            } catch { showFailure(error, doing: "export the workflow", unaffected: "The workflow is still in Lutty.") }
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
            showStatus("The workflow library could not be updated.")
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
                onSuccess?("save the workflow library")
            } catch {
                showFailure(error, doing: "save the workflow library", unaffected: "The saved file is unchanged.")
                saving = false
            }
        }
    }

    func notePendingRunPurpose(_ purpose: AutomationRunPurpose) {
        pendingRunPurpose = purpose
    }

    /// Records that a workflow run started from the Workflows tab (not Batch › Apply), so Batch › Apply › Workflow
    /// shows the compact `"Last run from Workflows: <name>"` cross-reference (`UX-286`).
    func noteExternalWorkflowRunStarted() {
        let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        BatchApplySessionStore.shared.recordExternalWorkflowRun(
            workflowName: trimmed.isEmpty ? "Untitled Workflow" : trimmed
        )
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
        if let pendingRunPurpose {
            lastRunPurpose = pendingRunPurpose
            self.pendingRunPurpose = nil
        } else if message.hasPrefix("Applied ") || message.hasPrefix("Evaluated ") || message.hasPrefix("No files modified:") {
            lastRunPurpose = .apply
        } else if !items.isEmpty {
            lastRunPurpose = .preview
        }
        LuttySectionRegistry.open("workflows.lastRun")
    }

    /// Show the outcome of applying or previewing Unify steps, which run at once rather than as a background job.
    func note(_ message: String) {
        report = []
        if let pendingRunPurpose {
            lastRunPurpose = pendingRunPurpose
            self.pendingRunPurpose = nil
        }
        showStatus(message)
    }

    private func showFailure(_ error: any Error, doing: String, unaffected: String? = nil) {
        guard !FailureText.isCancellation(error) else { return }
        let failure = FailureText(doing: doing, unaffected: unaffected, error: error)
        showStatus(failure.text)
        onFailure?(failure)
    }

    private func showStatus(_ text: String) {
        message = text
        LuttySectionRegistry.open("workflows.lastRun")
    }

    // MARK: - Graph Mutations, Undo & Dry-Run State

    private var totalRecordedStepCount: Int {
        draft.allSteps.count + draft.unify.count + draft.audioMatch.count + draft.composite.count
    }

    private func makeDraftSnapshot() -> WorkflowDraftSnapshot {
        WorkflowDraftSnapshot(
            graph: draft.effectiveGraph,
            unify: draft.unify,
            audioMatch: draft.audioMatch,
            composite: draft.composite
        )
    }

    private func syncSetArraysWithGraph(_ graph: WorkflowGraph) {
        if !graph.nodes.contains(where: { if case .audioMatch = $0.kind { return true }; return false }) {
            draft.audioMatch = []
        }
        if !graph.nodes.contains(where: { if case .unify = $0.kind { return true }; return false }) {
            draft.unify = []
        }
        if !graph.nodes.contains(where: { if case .composite = $0.kind { return true }; return false }) {
            draft.composite = []
        }
    }

    private func ensureSetNodeInBranchingGraph(
        _ kind: WorkflowNode.Kind,
        before: WorkflowDraftSnapshot,
        label: String
    ) {
        var next = draft.effectiveGraph
        if !next.nodes.contains(where: { $0.kind == kind }) {
            let source = preferredAutoConnectSource(in: next)
            let position = suggestedPosition(in: next, connectingFrom: source)
            let node = WorkflowNode(kind: kind, position: position)
            do {
                try next.addNode(node)
                if let source {
                    try next.connect(from: source.nodeID, port: source.port, to: node.id, replaceExistingFromPort: false)
                }
                try next.validate()
                draft.setGraph(next)
                selectedNodeID = node.id
            } catch {
                graphError = FailureText.plainReason(for: error)
            }
        }
        graphUndo.record(before: before, label: label)
        graphError = nil
        invalidateDraftDryRunIfNeeded()
    }

    /// Clears the workflow graph undo stack and transient graph session state on project teardown (Plan 103 §5.2).
    func resetGraphUndoStack() {
        resetGraphSessionState(clearDryRun: true)
    }

    private func resetGraphSessionState(clearDryRun: Bool) {
        graphUndo.clear()
        graphError = nil
        inspectedNodePreview = nil
        selectedNodeID = nil
        selectedEdgeID = nil
        if clearDryRun {
            dryRunState.clear()
            onInvalidateDryRun?()
        }
    }

    private func invalidateDraftDryRunIfNeeded() {
        let wasRunning = dryRunState.isRunning && dryRunState.workflowID == draft.id
        dryRunState.invalidateIfGraphChanged(workflowID: draft.id, updatedGraph: draft.effectiveGraph)
        inspectedNodePreview = nil
        if wasRunning {
            onInvalidateDryRun?()
        }
    }

    private func syncLinearGraphIfPresent(before: WorkflowDraftSnapshot, recordingLabel: String) {
        guard draft.graph != nil, !draft.hasBranchingGraph else { return }
        var rebuilt = WorkflowGraph.fromLinear(
            steps: draft.steps,
            unify: draft.unify,
            audioMatch: draft.audioMatch,
            composite: draft.composite
        )
        let previousByID = Dictionary(before.graph.nodes.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
        var previousByStepID: [UUID: WorkflowPoint] = [:]
        for node in before.graph.nodes {
            if case .step(let step) = node.kind, previousByStepID[step.id] == nil {
                previousByStepID[step.id] = node.position
            }
        }
        for index in rebuilt.nodes.indices {
            let node = rebuilt.nodes[index]
            if let pos = previousByID[node.id] {
                rebuilt.nodes[index].position = pos
            } else if case .step(let step) = node.kind, let pos = previousByStepID[step.id] {
                rebuilt.nodes[index].position = pos
            }
        }
        graphUndo.record(before: before, label: recordingLabel)
        draft.setGraph(rebuilt)
        invalidateDraftDryRunIfNeeded()
    }

    private func appendRecordedStepToBranchingGraph(_ step: AutomationStep) {
        let before = makeDraftSnapshot()
        var next = before.graph
        let source = preferredAutoConnectSource(in: next)
        let position = suggestedPosition(in: next, connectingFrom: source)
        let node = WorkflowNode(kind: .step(step), position: position)
        do {
            try next.addNode(node)
            if let source {
                try next.connect(from: source.nodeID, port: source.port, to: node.id, replaceExistingFromPort: false)
            }
            try next.validate()
            graphUndo.record(before: before, label: "Record Step · \(step.title)")
            draft.setGraph(next)
            selectedNodeID = node.id
            unsaved = true
            graphError = nil
            invalidateDraftDryRunIfNeeded()
            onGraphDraftMutated?()
        } catch {
            graphError = FailureText.plainReason(for: error)
        }
    }

    @discardableResult
    func applyGraphMutation(
        label: String,
        coalesceKey: String? = nil,
        _ mutate: (inout WorkflowGraph) throws -> Void
    ) -> Bool {
        guard canEdit, !running else { return false }
        let before = makeDraftSnapshot()
        var next = before.graph
        do {
            try mutate(&next)
            try next.validate()
        } catch {
            graphError = FailureText.plainReason(for: error)
            return false
        }
        graphUndo.record(before: before, label: label, coalesceKey: coalesceKey)
        draft.setGraph(next)
        syncSetArraysWithGraph(next)
        normalizeRunScopeForDraft()
        if let selectedEdgeID, !next.edges.contains(where: { $0.id == selectedEdgeID }) {
            self.selectedEdgeID = nil
        }
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        onGraphDraftMutated?()
        return true
    }

    func undoGraph() {
        guard canEdit, !running else { return }
        guard let restored = graphUndo.undo(current: makeDraftSnapshot()) else { return }
        draft.unify = restored.unify
        draft.audioMatch = restored.audioMatch
        draft.composite = restored.composite
        draft.setGraph(restored.graph)
        normalizeRunScopeForDraft()
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        onGraphDraftMutated?()
        if let selectedNodeID, restored.graph.node(id: selectedNodeID) == nil {
            self.selectedNodeID = nil
        }
        if let selectedEdgeID, !restored.graph.edges.contains(where: { $0.id == selectedEdgeID }) {
            self.selectedEdgeID = nil
        }
    }

    func redoGraph() {
        guard canEdit, !running else { return }
        guard let restored = graphUndo.redo(current: makeDraftSnapshot()) else { return }
        draft.unify = restored.unify
        draft.audioMatch = restored.audioMatch
        draft.composite = restored.composite
        draft.setGraph(restored.graph)
        normalizeRunScopeForDraft()
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        onGraphDraftMutated?()
        if let selectedNodeID, restored.graph.node(id: selectedNodeID) == nil {
            self.selectedNodeID = nil
        }
        if let selectedEdgeID, !restored.graph.edges.contains(where: { $0.id == selectedEdgeID }) {
            self.selectedEdgeID = nil
        }
    }

    @discardableResult
    func addGraphNode(
        _ kind: WorkflowNode.Kind,
        title: String? = nil,
        at position: WorkflowPoint? = nil,
        connectingFrom source: (UUID, WorkflowPort)? = nil
    ) -> UUID? {
        guard canEdit, !running else { return nil }
        let current = draft.effectiveGraph
        let autoSource: (nodeID: UUID, port: WorkflowPort)?
        let replaceExisting: Bool
        if let source {
            autoSource = (source.0, source.1)
            replaceExisting = true
        } else {
            autoSource = preferredAutoConnectSource(in: current)
            replaceExisting = false
        }
        let resolvedPosition = position ?? suggestedPosition(in: current, connectingFrom: autoSource)
        let node = WorkflowNode(kind: kind, title: title, enabled: true, position: resolvedPosition)
        let ok = applyGraphMutation(label: "Add \(node.kindNoun) · \(node.displayTitle)") { graph in
            try graph.addNode(node)
            if let autoSource {
                try graph.connect(
                    from: autoSource.nodeID,
                    port: autoSource.port,
                    to: node.id,
                    replaceExistingFromPort: replaceExisting
                )
            }
        }
        guard ok else { return nil }
        selectedNodeID = node.id
        return node.id
    }

    func commitMoveGraphNode(_ id: UUID, to position: WorkflowPoint) {
        guard canEdit, !running, position.isFinite else { return }
        let before = makeDraftSnapshot()
        guard let existingNode = before.graph.node(id: id) else { return }
        let original = existingNode.position
        if abs(original.x - position.x) < 0.5, abs(original.y - position.y) < 0.5 {
            return
        }
        var next = before.graph
        do {
            try next.moveNode(id, to: position)
            try next.validate()
        } catch {
            graphError = FailureText.plainReason(for: error)
            return
        }
        graphUndo.record(before: before, label: "Move \(existingNode.kindNoun) · \(existingNode.displayTitle)")
        draft.setGraph(next)
        unsaved = true
        graphError = nil
        onGraphDraftMutated?()
    }

    func connectGraphPort(from: UUID, port: WorkflowPort, to: UUID) {
        let current = draft.effectiveGraph
        let fromTitle = current.node(id: from)?.displayTitle ?? "Node"
        let toTitle = current.node(id: to)?.displayTitle ?? "Node"
        applyGraphMutation(label: "Connect · \(fromTitle) → \(toTitle)") { graph in
            try graph.connect(from: from, port: port, to: to, replaceExistingFromPort: true)
        }
    }

    func disconnectGraphEdge(_ edgeID: UUID) {
        let current = draft.effectiveGraph
        let label: String
        if let edge = current.edges.first(where: { $0.id == edgeID }),
           let src = current.node(id: edge.fromNode)?.displayTitle,
           let dst = current.node(id: edge.toNode)?.displayTitle {
            label = "Disconnect Wire · \(src) → \(dst)"
        } else {
            label = "Disconnect Wire"
        }
        let ok = applyGraphMutation(label: label) { graph in
            graph.disconnect(edgeID: edgeID)
        }
        if ok, selectedEdgeID == edgeID {
            selectedEdgeID = nil
        }
    }

    @discardableResult
    func insertNewGraphNodeOntoEdge(
        _ kind: WorkflowNode.Kind,
        title: String? = nil,
        ontoEdge edgeID: UUID,
        at position: WorkflowPoint? = nil
    ) -> UUID? {
        guard canEdit, !running else { return nil }
        let current = draft.effectiveGraph
        let midpoint: WorkflowPoint
        if let position, position.isFinite {
            midpoint = position
        } else if let edge = current.edges.first(where: { $0.id == edgeID }),
                  let source = current.node(id: edge.fromNode),
                  let target = current.node(id: edge.toNode) {
            let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
            let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
            let mid = WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3)
            midpoint = WorkflowPoint(
                x: mid.x - WorkflowCanvasGeometry.nodeWidth / 2.0,
                y: mid.y - WorkflowCanvasGeometry.nodeBaseHeight / 2.0
            )
        } else {
            midpoint = suggestedPosition(in: current, connectingFrom: nil)
        }
        let node = WorkflowNode(kind: kind, title: title, enabled: true, position: midpoint)
        let ok = applyGraphMutation(label: "Insert \(node.kindNoun) · \(node.displayTitle)") { graph in
            try graph.insertNode(node, ontoEdge: edgeID)
        }
        guard ok else { return nil }
        selectedNodeID = node.id
        return node.id
    }

    func spliceExistingGraphNodeOntoEdge(
        _ nodeID: UUID,
        ontoEdge edgeID: UUID,
        position: WorkflowPoint? = nil
    ) {
        guard canEdit, !running else { return }
        let before = makeDraftSnapshot()
        let base = before.graph
        let nodeDesc = base.node(id: nodeID).map { "\($0.kindNoun) · \($0.displayTitle)" } ?? "Node"
        var next = base
        do {
            try next.spliceExistingNode(nodeID, ontoEdge: edgeID)
            if let position, position.isFinite {
                try next.moveNode(nodeID, to: position)
            } else if let edge = base.edges.first(where: { $0.id == edgeID }),
                      let source = base.node(id: edge.fromNode),
                      let target = base.node(id: edge.toNode),
                      let node = next.node(id: nodeID) {
                let p0 = WorkflowCanvasGeometry.outputPortPosition(for: source, port: edge.fromPort)
                let p3 = WorkflowCanvasGeometry.inputPortPosition(for: target)
                let mid = WorkflowCanvasGeometry.bezierMidpoint(from: p0, to: p3)
                try next.moveNode(
                    nodeID,
                    to: WorkflowPoint(
                        x: mid.x - WorkflowCanvasGeometry.nodeWidth / 2.0,
                        y: mid.y - WorkflowCanvasGeometry.nodeHeight(for: node) / 2.0
                    )
                )
            }
            try next.validate()
        } catch {
            graphError = FailureText.plainReason(for: error)
            return
        }
        graphUndo.record(before: before, label: "Insert \(nodeDesc)")
        draft.setGraph(next)
        if let selectedEdgeID, !next.edges.contains(where: { $0.id == selectedEdgeID }) {
            self.selectedEdgeID = nil
        }
        unsaved = true
        graphError = nil
        invalidateDraftDryRunIfNeeded()
        onGraphDraftMutated?()
    }

    func toggleGraphNodeEnabled(_ id: UUID) {
        guard let node = draft.effectiveGraph.node(id: id), !node.isInput else { return }
        let nextEnabled = !node.enabled
        let verb = nextEnabled ? "Include" : "Skip"
        applyGraphMutation(label: "\(verb) \(node.kindNoun) · \(node.displayTitle)") { graph in
            try graph.setEnabled(nextEnabled, forNode: id)
        }
    }

    /// Toggles Skip on the currently selected non-input node (`UX-240`, canvas-scoped `S` shortcut hook for Batch 2).
    @discardableResult
    func skipSelectedWorkflowNode() -> Bool {
        guard canEdit, !running, viewMode == .graph,
              let id = selectedNodeID,
              let node = draft.effectiveGraph.node(id: id),
              !node.isInput else {
            return false
        }
        toggleGraphNodeEnabled(id)
        return true
    }

    func duplicateGraphNode(_ id: UUID) {
        let existing = draft.effectiveGraph.node(id: id)
        let label = existing.map { "Duplicate \($0.kindNoun) · \($0.displayTitle)" } ?? "Duplicate Step"
        var duplicatedID: UUID?
        let ok = applyGraphMutation(label: label) { graph in
            let dup = try graph.duplicateNode(id)
            duplicatedID = dup.id
        }
        if ok, let duplicatedID {
            selectedNodeID = duplicatedID
        }
    }

    func deleteGraphNode(_ id: UUID, healConnections: Bool = true) {
        let existing = draft.effectiveGraph.node(id: id)
        let label = existing.map { "Delete \($0.kindNoun) · \($0.displayTitle)" } ?? "Delete Step"
        let ok = applyGraphMutation(label: label) { graph in
            try graph.deleteNode(id, healConnections: healConnections)
        }
        if ok, selectedNodeID == id {
            selectedNodeID = nil
        }
    }

    func updateGraphNodeTitle(_ id: UUID, title: String?) {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (trimmed?.isEmpty == true) ? nil : title
        guard let existing = draft.effectiveGraph.node(id: id), existing.title != normalized else { return }
        let targetName = (trimmed?.isEmpty == false ? trimmed! : existing.displayTitle)
        applyGraphMutation(label: "Rename \(existing.kindNoun) · \(targetName)", coalesceKey: "title:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id) else {
                throw LuttyError.message("The node to update does not exist.")
            }
            node.title = normalized
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeCondition(_ id: UUID, condition: WorkflowCondition) {
        let existing = draft.effectiveGraph.node(id: id)
        let label = existing.map { "Edit Condition · \($0.displayTitle)" } ?? "Edit Condition"
        applyGraphMutation(label: label, coalesceKey: nil) { graph in
            guard var node = graph.node(id: id) else {
                throw LuttyError.message("The node to update does not exist.")
            }
            switch node.kind {
            case .ifElse:
                node.kind = .ifElse(condition)
            case .filter:
                node.kind = .filter(condition)
            default:
                return
            }
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeSwitchCases(
        _ id: UUID,
        cases: [WorkflowRouteCase],
        label: String? = nil,
        coalesceKey: String? = nil
    ) {
        let nodeTitle = draft.effectiveGraph.node(id: id)?.displayTitle ?? "Switch"
        applyGraphMutation(label: label ?? "Edit Condition · \(nodeTitle)", coalesceKey: coalesceKey) { graph in
            try graph.updateSwitchCases(nodeID: id, cases: cases)
        }
    }

    func addSwitchCase(_ nodeID: UUID) {
        guard let node = draft.effectiveGraph.node(id: nodeID),
              case .switchRoute(var cases) = node.kind,
              cases.count < WorkflowGraph.maxSwitchCases else { return }
        let defaultCondition: WorkflowCondition = .predicate(.mediaKind(.equals, .photo))
        cases.append(WorkflowRouteCase(
            label: defaultCondition.sentence,
            condition: defaultCondition
        ))
        updateGraphNodeSwitchCases(nodeID, cases: cases, label: "Add Case · \(node.displayTitle)", coalesceKey: nil)
    }

    func deleteSwitchCase(_ nodeID: UUID, caseID: UUID) {
        guard let node = draft.effectiveGraph.node(id: nodeID),
              case .switchRoute(var cases) = node.kind,
              cases.count > 1,
              let index = cases.firstIndex(where: { $0.id == caseID }) else { return }
        cases.remove(at: index)
        updateGraphNodeSwitchCases(nodeID, cases: cases, label: "Delete Case · \(node.displayTitle)", coalesceKey: nil)
    }

    func moveSwitchCase(_ nodeID: UUID, caseID: UUID, by offset: Int) {
        guard let node = draft.effectiveGraph.node(id: nodeID),
              case .switchRoute(var cases) = node.kind,
              let index = cases.firstIndex(where: { $0.id == caseID }),
              cases.indices.contains(index + offset) else { return }
        cases.swapAt(index, index + offset)
        updateGraphNodeSwitchCases(nodeID, cases: cases, label: "Reorder Cases · \(node.displayTitle)", coalesceKey: nil)
    }

    func updateSwitchCaseLabel(_ nodeID: UUID, caseID: UUID, label: String) {
        guard let node = draft.effectiveGraph.node(id: nodeID),
              case .switchRoute(var cases) = node.kind,
              let index = cases.firstIndex(where: { $0.id == caseID }),
              cases[index].label != label else { return }
        cases[index].label = label
        updateGraphNodeSwitchCases(
            nodeID,
            cases: cases,
            label: "Rename Case · \(node.displayTitle)",
            coalesceKey: "caseLabel:\(caseID.uuidString)"
        )
    }

    func updateSwitchCaseCondition(_ nodeID: UUID, caseID: UUID, condition: WorkflowCondition) {
        guard let node = draft.effectiveGraph.node(id: nodeID),
              case .switchRoute(var cases) = node.kind,
              let index = cases.firstIndex(where: { $0.id == caseID }),
              cases[index].condition != condition else { return }
        let oldSentence = cases[index].condition.sentence
        let trimmedLabel = cases[index].label.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLabel == oldSentence || cases[index].hasGenericLabel {
            cases[index].label = condition.sentence
        }
        cases[index].condition = condition
        updateGraphNodeSwitchCases(nodeID, cases: cases, label: "Edit Condition · \(node.displayTitle)", coalesceKey: nil)
    }

    func updateGraphNodeExportTarget(_ id: UUID, target: WorkflowExportTarget, coalesceKey: String? = nil) {
        let nodeTitle = draft.effectiveGraph.node(id: id)?.displayTitle ?? target.presetID
        applyGraphMutation(label: "Edit Export · \(nodeTitle)", coalesceKey: coalesceKey) { graph in
            guard var node = graph.node(id: id), case .exportPreset = node.kind else {
                throw LuttyError.message("The export node to update does not exist.")
            }
            node.kind = .exportPreset(target)
            try graph.updateNode(node)
        }
    }

    func updateGraphNodeStepTitle(_ id: UUID, title: String) {
        applyGraphMutation(label: "Rename Step · \(title)", coalesceKey: "stepTitle:\(id.uuidString)") { graph in
            guard var node = graph.node(id: id), case .step(var step) = node.kind else {
                throw LuttyError.message("The step node to update does not exist.")
            }
            step.title = title
            node.kind = .step(step)
            try graph.updateNode(node)
        }
    }

    func tidyGraphLayout() {
        applyGraphMutation(label: "Tidy Layout") { graph in
            graph.tidyLayout()
        }
    }

    func createFromTemplate(_ template: AutomationWorkflow) {
        guard canEdit, !unsaved, !running else { return }
        draft = AutomationWorkflow(
            id: UUID(),
            name: template.name,
            steps: template.steps,
            unify: template.unify,
            audioMatch: template.audioMatch,
            composite: template.composite,
            graph: template.graph
        )
        report = []
        message = nil
        lastRunPurpose = nil
        offerDraftInBatchOnSave = false
        normalizeRunScopeForDraft()
        resetGraphSessionState(clearDryRun: true)
        unsaved = true
        viewMode = .graph
        let graph = draft.effectiveGraph
        selectedNodeID = graph.nodes.first(where: { node in
            switch node.kind {
            case .ifElse, .switchRoute, .filter: true
            default: false
            }
        })?.id ?? graph.nodes.first(where: { !$0.isInput })?.id
        LuttySectionRegistry.open("workflows.workflow")
    }

    func clearGraphError() {
        graphError = nil
    }

    func beginDryRun(workflowID: UUID, graph: WorkflowGraph? = nil, targetCount: Int) {
        dryRunState.begin(workflowID: workflowID, graph: graph, targetCount: targetCount)
    }

    func updateDryRunProgress(workflowID: UUID, report: WorkflowDryRunReport) {
        dryRunState.updateProgress(workflowID: workflowID, report: report)
    }

    func finishDryRun(workflowID: UUID, report: WorkflowDryRunReport?) {
        dryRunState.finish(workflowID: workflowID, report: report)
    }

    func setDryRunError(_ errorMessage: String) {
        dryRunState.clear()
        graphError = errorMessage
    }

    private func freeOutgoingPort(for node: WorkflowNode, in graph: WorkflowGraph) -> WorkflowPort? {
        let used = Set(graph.edges.filter { $0.fromNode == node.id }.map(\.fromPort))
        return node.allowedOutgoingPorts.first { !used.contains($0) }
    }

    private func preferredAutoConnectSource(in graph: WorkflowGraph) -> (nodeID: UUID, port: WorkflowPort)? {
        if let selectedNodeID,
           let selected = graph.node(id: selectedNodeID),
           let port = freeOutgoingPort(for: selected, in: graph) {
            return (selected.id, port)
        }
        let ordered = (try? graph.topologicalOrder()) ?? graph.nodes
        for node in ordered.reversed() where !node.isInput {
            if case .exportPreset = node.kind { continue }
            if let port = freeOutgoingPort(for: node, in: graph) {
                return (node.id, port)
            }
        }
        if let input = graph.inputNode, let port = freeOutgoingPort(for: input, in: graph) {
            return (input.id, port)
        }
        return nil
    }

    private func suggestedPosition(
        in graph: WorkflowGraph,
        connectingFrom source: (nodeID: UUID, port: WorkflowPort)?
    ) -> WorkflowPoint {
        var candidate: WorkflowPoint
        if let source, let sourceNode = graph.node(id: source.nodeID) {
            let yOffset: Double = switch source.port {
            case .trueBranch: -70
            case .falseBranch: 70
            case .elseBranch: 120
            case .route(let index): Double(index) * 90 - 45
            case .out, .in: 0
            }
            candidate = WorkflowPoint(x: sourceNode.position.x + 260, y: sourceNode.position.y + yOffset)
        } else {
            let maxX = graph.nodes.map(\.position.x).max() ?? 0
            candidate = WorkflowPoint(x: maxX + 260, y: 0)
        }
        while graph.nodes.contains(where: { abs($0.position.x - candidate.x) < 48 && abs($0.position.y - candidate.y) < 48 }) {
            candidate.y += 120
        }
        return candidate
    }
}

struct AutomationRunItem: Identifiable, Sendable {
    let id: URL
    let error: String?
    var filteredOut: Bool = false
    var routeSummary: String? = nil
    var scheduledExports: [String] = []
}

/// What the app-wide record command does now. The menu bar uses it, so recording can start or pause on any tab.
enum WorkflowRecordingCommand: Equatable, Sendable {
    /// A recording is in progress; the command pauses it.
    case pause
    /// Record edits on the current file.
    case recordCurrentFile
    /// Unify is open: record changes to the Unify reel.
    case recordUnify
    /// Record › Composite is open: record changes to the Composite project.
    case recordComposite

    var menuTitle: String {
        switch self {
        case .pause: "Pause Recording Steps"
        case .recordCurrentFile: "Record Steps"
        case .recordUnify: "Record Reel Steps"
        case .recordComposite: "Record Composite Steps"
        }
    }

    /// The command for a recording state and the current page.
    static func current(recording: Bool, onUnify: Bool, onComposite: Bool = false) -> Self {
        if recording { return .pause }
        if onUnify { return .recordUnify }
        if onComposite { return .recordComposite }
        return .recordCurrentFile
    }
}

extension Workspace {
    var workflowRecordingCommand: WorkflowRecordingCommand {
        let onComposite = isCompositeActive && activeTabPolicy.isVisible(.composite)
        let onUnify = page == .unify && !isCompositeActive && activeTabPolicy.isVisible(.unify)
        return .current(
            recording: automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite,
            onUnify: onUnify,
            onComposite: onComposite
        )
    }

    /// Why the record command cannot run now, or nil when it can.
    var workflowRecordingUnavailableReason: String? {
        let command = workflowRecordingCommand
        guard command != .pause else { return nil }
        if !automation.loaded { return "Workflows are still loading." }
        if automation.running { return "Wait for the running workflow to finish." }
        if !automation.canEdit { return "Wait for the workflow to finish saving or processing steps." }
        if command == .recordCurrentFile, clipsActive { return "Not available in Clip Sequence." }
        if command == .recordCurrentFile, selection == nil { return "Show a photo or video in the preview to record edits on it." }
        return nil
    }

    /// Starts recording on the current file, on the Unify reel, or on Composite, or pauses the recording.
    /// New steps go at the end of the workflow open in Workflows.
    func performWorkflowRecordingCommand() {
        guard workflowRecordingUnavailableReason == nil else { return }
        switch workflowRecordingCommand {
        case .pause: pauseWorkflowRecording()
        case .recordUnify: automation.beginUnify()
        case .recordComposite: automation.beginComposite()
        case .recordCurrentFile: if let selection { beginWorkflowRecording(on: selection) }
        }
    }

    /// Starts recording edits to `asset`, inserting new steps at `index` (at the end by default). The Workflows page
    /// and File ▸ Record Steps both start here, so recording on the tutorial's sample is its Record step.
    func beginWorkflowRecording(on asset: URL, at index: Int? = nil) {
        // The tutorial's next edit is a style click, which changes nothing, and so records no step, when the sample
        // already has that style alone (after Edit a Video, or an earlier run). Clear the style before recording.
        if tutorials.expected == .record, asset == tutorials.run?.source, asset == selection, automation.canEdit,
           !automation.running, grade.look != nil || !grade.styleLayers.isEmpty {
            activateStyleTile(nil)
        }
        automation.begin(on: asset, at: index)
        if automation.recordingAsset == asset, asset == tutorials.run?.source { tutorials.perform(.record) }
    }

    /// Pauses the recording in progress. The Workflows page and File ▸ Pause Recording Steps pause here; the recording
    /// badge, which has only the automation workspace, reports its pause to the tutorial itself.
    func pauseWorkflowRecording() {
        let recording = automation.recordingAsset != nil || automation.recordingUnify || automation.recordingComposite
        automation.pause()
        if recording { tutorials.perform(.pause) }
    }

    /// Saves the open workflow. The tutorial's Save step advances once the library is written.
    func saveWorkflow() {
        automation.save(onSaved: { [weak self] in self?.tutorials.perform(.saveWorkflow) })
    }
}
