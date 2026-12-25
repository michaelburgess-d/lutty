import Combine
import Foundation
import LuttyCore
import SwiftUI

/// The one-time contextual timely tips defined in Plan 98 `UX-129`.
///
/// Each tip appears once at its teachable moment, is individually dismissible, never auto-expands inspector
/// sections uninvited, and is strictly suppressed while tips are off, a tutorial is running, Record/Stream is
/// active, an on-canvas mode bar is active, or during a capture session.
enum TimelyTipKind: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case rememberTweaks = "tip.rememberTweaks"
    case findMoments = "tip.findMoments"
    case batchWorkflows = "tip.batchWorkflows"
    case multiPreview = "tip.multiPreview"
    case trayToggles = "tip.trayToggles"
    case commandPalette = "tip.commandPalette"
    case shortcutGuide = "tip.shortcutGuide"

    var id: String { rawValue }
}

/// One resolved contextual timely tip ready for presentation in `InfoTray`.
struct TimelyTip: Identifiable, Equatable, Hashable, Sendable {
    let kind: TimelyTipKind
    let title: String
    let trayText: String
    let detail: String
    let actionLabel: String
    let symbol: String

    var id: String { kind.rawValue }

    /// `key` is the one that opens the shortcut guide.
    static func tip(for kind: TimelyTipKind, key: String = "?") -> TimelyTip {
        switch kind {
        case .rememberTweaks:
            return TimelyTip(
                kind: .rememberTweaks,
                title: "Remember My Tweaks",
                trayText: "Tip: Remember My Tweaks",
                detail: "You’ve used Auto Adjust several times. Save your preferred slider offsets with Remember My Tweaks so Auto Adjust includes them next time.",
                actionLabel: "Show Control",
                symbol: "wand.and.stars"
            )
        case .findMoments:
            return TimelyTip(
                kind: .findMoments,
                title: "Find Moments",
                trayText: "Tip: Find Moments",
                detail: "Working with long clips? Detect highlights and jump straight to the best parts with Find Moments.",
                actionLabel: "Open Moments",
                symbol: "sparkles"
            )
        case .batchWorkflows:
            return TimelyTip(
                kind: .batchWorkflows,
                title: "Workflows",
                trayText: "Tip: Try Workflows",
                detail: "Repeating edits across files? Record a sequence of edits once and replay it across many files in Batch › Workflows.",
                actionLabel: "Open Workflows",
                symbol: "flowchart"
            )
        case .multiPreview:
            return TimelyTip(
                kind: .multiPreview,
                title: "View Together (Multi)",
                trayText: "Tip: Multi Preview",
                detail: "With two or more files selected, switch to Multi preview to compare them side by side.",
                actionLabel: "View Together",
                symbol: "square.grid.2x2"
            )
        case .trayToggles:
            return TimelyTip(
                kind: .trayToggles,
                title: "Restore Hidden Panels",
                trayText: "Tip: Show panels bottom-left",
                detail: "Show the timeline, media or Inspector again with the buttons at the bottom of the window. View ▸ Reset UI brings everything back.",
                actionLabel: "Got It",
                symbol: "sidebar.left"
            )
        case .commandPalette:
            return TimelyTip(
                kind: .commandPalette,
                title: "Command Palette",
                trayText: "Tip: Try the Command Palette",
                detail: "Search every action, slider, setting, style and tutorial from anywhere.",
                actionLabel: "Open Palette",
                symbol: "magnifyingglass"
            )
        case .shortcutGuide:
            return TimelyTip(
                kind: .shortcutGuide,
                title: "Keyboard Shortcuts",
                trayText: "Press \(key) to see the keys on this screen",
                detail: "Every control with a key shows it, beside a list of all the keys that work here.",
                actionLabel: "Show Keys",
                symbol: "keyboard"
            )
        }
    }
}

/// Typed content for `InfoAreaModel`'s explicit `.tip` slot (`UX-129`, `UX-130`, `UXP-6`).
struct InfoTip: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: Equatable, Hashable, Sendable {
        case postUpdate(version: String)
        case firstRunTour
        case timely(TimelyTip)
    }

    let id: String
    let kind: Kind
    let text: String
    let detail: String
    let actionLabel: String
    let symbol: String
}

/// Pure, deterministic snapshot of workspace and settings state used by `TimelyTipEngine`.
struct TimelyTipContext: Equatable, Sendable {
    var showTimelyTips: Bool
    var tutorialRunning: Bool
    var recordOrStreamActive: Bool
    var canvasModeBarActive: Bool
    var isCaptureSession: Bool
    var isPackagedRelease: Bool
    var currentVersion: String
    var lastSeenWhatsNewVersion: String?
    var firstRunTourPromptDismissed: Bool
    var isFirstRunChecklistComplete: Bool
    var hasCompletedAnyTutorial: Bool
    var dismissedTipIDs: Set<String>
    var autoAdjustUseCount: Int
    var longClipOpenCount: Int
    var hasHiddenRegionOnce: Bool
    var hasCompletedInitialEdit: Bool
    var page: Page
    var batchSelectionCount: Int
    var isMultiPreviewActive: Bool
    /// The key that opens the shortcut guide. Nil: someone took it away.
    var shortcutGuideKey: String?

    /// Strict gating invariant (`UX-129`): never surface onboarding prompts or timely tips while tips are off,
    /// any tutorial is running, Record/Stream is active, an on-canvas mode bar is active, or during a capture.
    var isSuppressed: Bool {
        !showTimelyTips
            || tutorialRunning
            || recordOrStreamActive
            || canvasModeBarActive
            || isCaptureSession
    }
}

/// Deterministic, CLT-safe timely tips & info-area tip-slot prioritiser (`UX-129`, `UX-130`).
enum TimelyTipEngine {
    static let firstRunTourTipID = "onboarding.firstRunTour"
    static let longClipThresholdSeconds: Double = 60.0

    static func postUpdateDismissID(for version: String) -> String {
        "updates.whatsNew.\(version)"
    }

    /// Resolves the highest-priority tip for the Info Area `.tip` slot:
    /// 1. Post-update nudge (`UX-130`) when packaged version upgraded past `lastSeenWhatsNewVersion`
    /// 2. Highest-priority eligible one-time contextual timely tip (`UX-129`)
    /// 3. First-run tour prompt (`UX-129`) on a fresh profile until dismissed or completed
    static func activeInfoTip(for context: TimelyTipContext) -> InfoTip? {
        guard !context.isSuppressed else { return nil }

        // Priority 1: Post-update nudge (`UX-130`) — only on version upgrades, never downgrades.
        if context.isPackagedRelease,
           let lastSeen = context.lastSeenWhatsNewVersion,
           !lastSeen.isEmpty,
           ReleaseEntry.compareVersions(context.currentVersion, lastSeen) == .orderedDescending {
            let dismissID = postUpdateDismissID(for: context.currentVersion)
            if !context.dismissedTipIDs.contains(dismissID) {
                return InfoTip(
                    id: dismissID,
                    kind: .postUpdate(version: context.currentVersion),
                    text: "Updated to \(context.currentVersion) — What’s New",
                    detail: "Updated to Lutty \(context.currentVersion) — open Help › Updates to see what’s new.",
                    actionLabel: "See What’s New",
                    symbol: "sparkles"
                )
            }
        }

        // Priority 2: Triggered contextual timely tip (`UX-129`) — surfaces as soon as a teachable moment fires.
        if let timely = activeTimelyTip(for: context) {
            return InfoTip(
                id: timely.id,
                kind: .timely(timely),
                text: timely.trayText,
                detail: timely.detail,
                actionLabel: timely.actionLabel,
                symbol: timely.symbol
            )
        }

        // Priority 3: First-run tour prompt (`UX-129`)
        return offersFirstRunTour(context) ? firstRunTourTip : nil
    }

    static let firstRunTourTip = InfoTip(
        id: firstRunTourTipID,
        kind: .firstRunTour,
        text: "New here? 2-min tour",
        detail: "New here? Start the 2-minute tour in Help › Start Here for the quick checklist and starter tutorials.",
        actionLabel: "Start Tour",
        symbol: "book.pages"
    )

    /// Whether to offer the tour, on the Project Hub and in the Info Area: until it's dismissed, or the
    /// checklist or any tutorial is finished.
    static func offersFirstRunTour(_ context: TimelyTipContext) -> Bool {
        !context.isSuppressed
            && !context.firstRunTourPromptDismissed
            && !context.isFirstRunChecklistComplete
            && !context.hasCompletedAnyTutorial
    }

    /// Evaluates the one-time contextual tips in priority order, returning the first eligible non-dismissed tip.
    static func activeTimelyTip(for context: TimelyTipContext) -> TimelyTip? {
        guard !context.isSuppressed else { return nil }

        // 1. On the 1st Batch selection (≥ 1 item on Batch) -> Workflows
        if context.page == .batch,
           context.batchSelectionCount >= 1,
           !context.dismissedTipIDs.contains(TimelyTipKind.batchWorkflows.rawValue) {
            return TimelyTip.tip(for: .batchWorkflows)
        }

        // 2. ≥ 2 files selected (outside Multi) -> View Together (Multi)
        if context.batchSelectionCount >= 2,
           !context.isMultiPreviewActive,
           !context.dismissedTipIDs.contains(TimelyTipKind.multiPreview.rawValue) {
            return TimelyTip.tip(for: .multiPreview)
        }

        // 3. After the 3rd Auto Adjust -> Remember My Tweaks
        if context.autoAdjustUseCount >= 3,
           !context.dismissedTipIDs.contains(TimelyTipKind.rememberTweaks.rawValue) {
            return TimelyTip.tip(for: .rememberTweaks)
        }

        // 4. On opening a 2nd long video file (> 60 s) -> Find Moments
        if context.longClipOpenCount >= 2,
           !context.dismissedTipIDs.contains(TimelyTipKind.findMoments.rawValue) {
            return TimelyTip.tip(for: .findMoments)
        }

        // 5. After a region (Timeline, Media, or Inspector) is first hidden -> Preview-tray toggles
        if context.hasHiddenRegionOnce,
           !context.dismissedTipIDs.contains(TimelyTipKind.trayToggles.rawValue) {
            return TimelyTip.tip(for: .trayToggles)
        }

        // 6. Once, after initial editing -> ⌘K Command Palette
        if context.hasCompletedInitialEdit,
           !context.dismissedTipIDs.contains(TimelyTipKind.commandPalette.rawValue) {
            return TimelyTip.tip(for: .commandPalette)
        }

        // 7. Once, when nothing else has anything to say and the tour has been taken or turned down -> the keys
        if let key = context.shortcutGuideKey, !offersFirstRunTour(context),
           !context.dismissedTipIDs.contains(TimelyTipKind.shortcutGuide.rawValue) {
            return TimelyTip.tip(for: .shortcutGuide, key: key)
        }

        return nil
    }

    /// Builds a live `TimelyTipContext` from `Workspace` and `LuttySettings` without eagerly instantiating Record.
    @MainActor
    static func context(
        for workspace: Workspace,
        settings: LuttySettings = .shared,
        appVersion: AppVersion = .current
    ) -> TimelyTipContext {
        let recordActive = (workspace.loadedRecord?.isRecording == true)
            || (workspace.loadedRecord?.phase.kind == .countdown)
            || (workspace.loadedRecord?.stream.isOnAir == true)
        let modeBarActive = workspace.cropEditing
            || workspace.brushEditing
            || workspace.retouchEditing
            || workspace.depthFocusOverlayActive
            || workspace.depthMaskPickOverlayActive
            || workspace.colourPickOverlayActive
            || workspace.cinematicFocusOverlayActive
            || workspace.clickMaskOverlayActive
            || (workspace.loadedRecord?.isLayoutStudioOpen == true)
            || (workspace.loadedRecord?.composite.isEditingRegions == true)
            || (workspace.loadedRecord?.composite.isEditingFocusRegion == true)
            || (workspace.page == .text && workspace.selectedTextOverlay != nil)
            || workspace.isWorkflowGraphCanvasActive

        return TimelyTipContext(
            showTimelyTips: settings.showTimelyTips,
            tutorialRunning: workspace.tutorials.run != nil,
            recordOrStreamActive: recordActive,
            canvasModeBarActive: modeBarActive,
            isCaptureSession: workspace.isCaptureSession,
            isPackagedRelease: appVersion.isPackagedRelease,
            currentVersion: appVersion.rawVersion,
            lastSeenWhatsNewVersion: settings.lastSeenWhatsNewVersion,
            firstRunTourPromptDismissed: settings.firstRunTourPromptDismissed,
            isFirstRunChecklistComplete: settings.isFirstRunChecklistComplete,
            hasCompletedAnyTutorial: !settings.completedTutorials.isEmpty,
            dismissedTipIDs: settings.dismissedTipIDs,
            autoAdjustUseCount: settings.autoAdjustUseCount,
            longClipOpenCount: settings.longClipOpenCount,
            hasHiddenRegionOnce: settings.hasHiddenRegionOnce,
            hasCompletedInitialEdit: settings.hasCompletedInitialEdit,
            page: workspace.page,
            batchSelectionCount: workspace.batchSelection.count,
            isMultiPreviewActive: workspace.multiPreviewEffective,
            shortcutGuideKey: settings.shortcuts.bindings(for: .showShortcuts).first?.display
        )
    }

    /// Executes the user-initiated action for an `InfoTip` and marks it handled so it does not repeat.
    @MainActor
    static func performAction(
        for tip: InfoTip,
        in workspace: Workspace,
        settings: LuttySettings = .shared
    ) {
        OptionTooltips.dismissAll()
        switch tip.kind {
        case .postUpdate(let version):
            settings.markWhatsNewSeen(version)
            settings.dismissTip(tip.id)
            workspace.openInspectorSection("updates.whatsNew")
        case .firstRunTour:
            settings.firstRunTourPromptDismissed = true
            workspace.openInspectorSection("help.startHere")
        case .timely(let timely):
            settings.dismissTip(timely.id)
            switch timely.kind {
            case .rememberTweaks:
                workspace.beginPaletteJump(.personalAuto, page: .looks)
            case .findMoments:
                if workspace.isVideo, workspace.activeTabPolicy.isVisible(.video) {
                    workspace.openInspectorSection("media.moments")
                } else if workspace.isVideo {
                    workspace.openInspectorSection("timeline")
                } else {
                    workspace.beginPaletteJump(.mediaFilter, page: .media)
                }
            case .batchWorkflows:
                workspace.page = .automation
                workspace.showLayoutRegion(.inspector)
            case .multiPreview:
                workspace.setPreviewArrangement(.multi)
            case .trayToggles:
                break
            case .commandPalette:
                workspace.openCommandPalette()
            case .shortcutGuide:
                workspace.toggleShortcutGuide()
            }
        }
    }

    /// Persists dismissal for an `InfoTip` across relaunches.
    @MainActor
    static func dismiss(
        _ tip: InfoTip,
        settings: LuttySettings = .shared
    ) {
        switch tip.kind {
        case .postUpdate(let version):
            settings.markWhatsNewSeen(version)
            settings.dismissTip(tip.id)
        case .firstRunTour:
            settings.firstRunTourPromptDismissed = true
        case .timely(let timely):
            settings.dismissTip(timely.id)
        }
    }
}

/// File-scope tracker state for `TimelyTipObserver` (zero `@State`).
@MainActor
private final class TimelyTipObserverState: ObservableObject {
    var didSnapshotLayout = false
    var previousLanes = true
    var previousSelector = true
    var previousInspector = true
    var seenLongClipURLs: Set<URL> = []
    var seenEditEntryIDs: Set<UUID> = []
    var didSnapshotInitialEdit = false
    var lastAutoReportAsset: URL?
    var lastAutoReportEstimate: StyleAutoEstimate?
}

/// Zero-size background observer mounted by `WorkspaceView` to record first-run checklist milestones
/// (`openFolder`, `enhance`, `export`) and timely-tip trigger counters (`UX-129`) strictly outside
/// `EditHistory` and Automation. No-ops in capture sessions.
struct TimelyTipObserver: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var settings = LuttySettings.shared
    @StateObject private var tracker = TimelyTipObserverState()

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        // `workspace.enhanceStore` is `@Observable`; reading its fields here registers reactive observation.
        let enhanceStore = workspace.enhanceStore
        let enhanceReceiptCount = enhanceStore.receipts.count
        let enhanceBatchDone = enhanceStore.batch.done
        let topUndoEntry = workspace.editHistory.availability(.undo).entry
        let topUndoID = topUndoEntry?.id
        let doneExportCount = workspace.exportJobs.count { $0.status == .done }
        let layoutSnapshot = (
            lanes: workspace.layout.isShown(.lanes),
            selector: workspace.layout.isShown(.selector),
            inspector: workspace.layout.isShown(.inspector)
        )

        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear {
                guard !workspace.isCaptureSession else { return }
                if !tracker.didSnapshotLayout {
                    tracker.previousLanes = layoutSnapshot.lanes
                    tracker.previousSelector = layoutSnapshot.selector
                    tracker.previousInspector = layoutSnapshot.inspector
                    tracker.didSnapshotLayout = true
                }
                if !tracker.didSnapshotInitialEdit {
                    if let topUndoID {
                        tracker.seenEditEntryIDs.insert(topUndoID)
                    }
                    tracker.didSnapshotInitialEdit = true
                }
                checkFolderMilestone()
                checkLongClipMilestone()
                if enhanceReceiptCount > 0 || enhanceBatchDone > 0 {
                    settings.markFirstRunStepCompleted("enhance")
                }
                if doneExportCount > 0 || !workspace.lastCompletedExportOutputs.isEmpty {
                    settings.markFirstRunStepCompleted("export")
                }
            }
            .onChange(of: workspace.media.count) { _, _ in
                checkFolderMilestone()
            }
            .onChange(of: workspace.recentFolders.count) { _, _ in
                checkFolderMilestone()
            }
            .onChange(of: enhanceReceiptCount) { _, count in
                guard !workspace.isCaptureSession, count > 0 else { return }
                settings.markFirstRunStepCompleted("enhance")
            }
            .onChange(of: enhanceBatchDone) { _, done in
                guard !workspace.isCaptureSession, done > 0 else { return }
                settings.markFirstRunStepCompleted("enhance")
            }
            .onReceive(enhanceStore.activity) { _ in
                guard !workspace.isCaptureSession else { return }
                if !enhanceStore.receipts.isEmpty || enhanceStore.batch.done > 0 {
                    settings.markFirstRunStepCompleted("enhance")
                }
            }
            .onChange(of: doneExportCount) { _, count in
                guard !workspace.isCaptureSession, count > 0 else { return }
                settings.markFirstRunStepCompleted("export")
            }
            .onChange(of: workspace.lastCompletedExportOutputs.count) { _, count in
                guard !workspace.isCaptureSession, count > 0 else { return }
                settings.markFirstRunStepCompleted("export")
            }
            .onChange(of: workspace.selection) { _, _ in
                checkLongClipMilestone()
            }
            .onChange(of: workspace.sourceDuration) { _, _ in
                checkLongClipMilestone()
            }
            .onChange(of: workspace.duration) { _, _ in
                checkLongClipMilestone()
            }
            .onReceive(workspace.editHistoryChanges) { history in
                handleEditHistoryChange(history)
            }
            .onChange(of: topUndoID) { _, _ in
                handleEditHistoryChange(workspace.editHistory)
            }
            .onChange(of: workspace.styleAutoReport) { _, report in
                guard !workspace.isCaptureSession, let report else { return }
                if tracker.lastAutoReportAsset != report.asset || tracker.lastAutoReportEstimate != report.estimate {
                    tracker.lastAutoReportAsset = report.asset
                    tracker.lastAutoReportEstimate = report.estimate
                    // If `editHistory` hasn't already counted this Auto Adjust run, count it when no undo entry
                    // matched (for example, when re-applied in-place).
                    if let currentTop = workspace.editHistory.availability(.undo).entry {
                        let lower = currentTop.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        if !lower.hasPrefix("auto adjust") && !lower.hasPrefix("auto style") {
                            settings.recordAutoAdjustUse()
                        }
                    }
                }
            }
            .onChange(of: settings.layout) { _, nextLayout in
                guard !workspace.isCaptureSession else { return }
                let lanes = nextLayout.isShown(.lanes)
                let selector = nextLayout.isShown(.selector)
                let inspector = nextLayout.isShown(.inspector)
                if tracker.didSnapshotLayout {
                    if (tracker.previousLanes && !lanes)
                        || (tracker.previousSelector && !selector)
                        || (tracker.previousInspector && !inspector) {
                        settings.recordRegionHidden()
                    }
                }
                tracker.previousLanes = lanes
                tracker.previousSelector = selector
                tracker.previousInspector = inspector
                tracker.didSnapshotLayout = true
            }
    }

    private func handleEditHistoryChange(_ history: EditHistory) {
        guard !workspace.isCaptureSession,
              let entry = history.availability(.undo).entry else { return }
        guard tracker.seenEditEntryIDs.insert(entry.id).inserted else { return }
        if tutorials.run == nil {
            settings.recordInitialEditCompleted()
        }
        let lower = entry.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("auto adjust") || lower.hasPrefix("auto style") {
            settings.recordAutoAdjustUse()
        } else if lower.hasPrefix("enhance") {
            settings.markFirstRunStepCompleted("enhance")
        }
    }

    private func checkFolderMilestone() {
        guard !workspace.isCaptureSession, !workspace.media.isEmpty else { return }
        settings.markFirstRunStepCompleted("openFolder")
    }

    private func checkLongClipMilestone() {
        guard !workspace.isCaptureSession,
              let url = workspace.selection,
              GradeEngine.isVideo(url) else { return }
        let clipDuration = max(workspace.sourceDuration, workspace.duration)
        guard clipDuration > TimelyTipEngine.longClipThresholdSeconds else { return }
        let standardized = url.standardizedFileURL
        if tracker.seenLongClipURLs.insert(standardized).inserted {
            settings.recordLongClipOpened(path: standardized.path)
        }
    }
}
