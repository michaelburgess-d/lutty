import Foundation
import LuttyCore

/// What the preview's Enhance control and its popover show, and the commands they invoke (UI foundation slice G).
/// The views read this value instead of reaching into `Workspace`; the state stays with its owners in
/// WorkspaceEnhance.swift, and the actions call its existing commands, so a run is still one scoped, undoable edit
/// that Automation records.
@MainActor
struct EnhancePresentation {
    /// Why Enhance cannot run now. Nil means it can.
    let unavailableReason: String?
    /// A run is analysing the selected file.
    let running: Bool
    /// The run has taken long enough to show a spinner.
    let spinner: Bool
    /// The selected file's results, one per step.
    let chips: [EnhanceChip]
    /// A failure or "nothing to do" note for the selected file.
    let notice: String?
    /// The selected file. Only its identity is read, to drop a pending "show results" when it changes.
    let selection: URL?
    /// The selected file is a video, so the video choices apply.
    let video: Bool
    /// The corrections Enhance runs on this kind of file, and the offered ones that are off.
    let chosenSteps: [EnhanceStep]
    let offSteps: [EnhanceStep]
    let actions: Actions

    /// The commands the views invoke. Each calls an existing Workspace command.
    struct Actions {
        let run: () -> Void
        let toggle: (EnhanceStep) -> Void
        let openOwner: (EnhanceStep) -> Void
        let openSettings: () -> Void
    }

    init(unavailableReason: String?, running: Bool, spinner: Bool, chips: [EnhanceChip], notice: String?,
         selection: URL?, video: Bool, stored: String?, actions: Actions) {
        self.unavailableReason = unavailableReason
        self.running = running
        self.spinner = spinner
        self.chips = chips
        self.notice = notice
        self.selection = selection
        self.video = video
        let chosen = EnhancePreferences.steps(video: video, stored: stored)
        chosenSteps = chosen
        offSteps = EnhanceStep.offered(video: video).filter { !chosen.contains($0) }
        self.actions = actions
    }

    /// The button shows the spinner in place of its icon.
    var showsSpinner: Bool { running && spinner }
    /// A correction is on, so the icon turns the accent colour.
    var engaged: Bool { chips.contains { $0.state == .applied || $0.state == .edited } }
    var canRun: Bool { unavailableReason == nil && !running }
    /// There is something to show once a run ends.
    var hasResults: Bool { !chips.isEmpty || notice != nil }
    /// The popover's note below its summary, when not running: the unavailable reason for a selected file, or the
    /// file's notice.
    var popoverNote: String? {
        if let unavailableReason, selection != nil { return unavailableReason }
        return notice
    }
}

@MainActor
extension Workspace {
    /// The Enhance control's presentation. `stillSteps` and `videoSteps` are the saved choices the view observes,
    /// passed in so it redraws when Settings changes them.
    func enhancePresentation(stillSteps: String?, videoSteps: String?) -> EnhancePresentation {
        let video = selection.map(GradeEngine.isVideo) ?? false
        return EnhancePresentation(
            unavailableReason: enhanceUnavailableReason, running: enhanceRunningHere, spinner: enhanceSpinner,
            chips: enhanceChips, notice: enhanceNoticeText, selection: selection, video: video,
            stored: video ? videoSteps : stillSteps,
            actions: .init(run: { [weak self] in self?.enhanceCurrent() },
                           toggle: { [weak self] step in self?.toggleEnhanceStep(step) },
                           openOwner: { [weak self] step in self?.openEnhanceOwner(step) },
                           openSettings: { [weak self] in self?.openEnhanceSettings() }))
    }
}
