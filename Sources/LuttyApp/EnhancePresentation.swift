import Combine
import Foundation
import LuttyCore

/// One plain-English planned outcome line displayed inside `EnhancePopover` (`UX-028`, `O-5`, `O-6`).
/// Generated from the same `Enhance.status(...)` rules as `lutty-cli edit enhance --dry-run`.
struct EnhanceOutcomeLine: Identifiable, Equatable, Sendable {
    let step: EnhanceStep
    let title: String
    let summary: String
    let isEnabled: Bool
    var id: EnhanceStep { step }
}

extension EnhanceStep {
    /// Unified en-GB step title across Enhance popover, chips, Settings, Batch, and History (`O-6`, `O-12`).
    var displayTitle: String { title }

    /// Plain-language owner name opened by the chip's trailing arrow (`O-6`, `O-12`).
    var displayOwner: String { barOwner }
}

/// Persists whether the user has already seen Enhance's first-press explanation for each media kind (`O-5`, `UX-028`).
/// Pure view/onboarding state — never part of edit history or Automation.
enum EnhanceFrontDoorStore {
    static let seenStillKey = "LuttyEnhanceSeenStill"
    static let seenVideoKey = "LuttyEnhanceSeenVideo"

    static func key(video: Bool) -> String { video ? seenVideoKey : seenStillKey }

    static func hasSeen(video: Bool, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key(video: video))
    }

    static func markSeen(video: Bool, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key(video: video))
    }

    static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: seenStillKey)
        defaults.removeObject(forKey: seenVideoKey)
    }
}

/// Signals `EnhanceControl` to open the first-press front-door popover when keyboard `E` (or Media › Enhance)
/// is invoked before Enhance has been seen for this media kind (`O-5`, `UX-028`).
@MainActor
final class EnhanceFrontDoorNotifier: ObservableObject {
    static let shared = EnhanceFrontDoorNotifier()
    @Published private(set) var openToken: Int = 0
    private var pendingOpen = false

    func requestOpen() {
        pendingOpen = true
        openToken &+= 1
    }

    func consumeOpen() -> Bool {
        guard pendingOpen else { return false }
        pendingOpen = false
        return true
    }

    func clearPending() {
        pendingOpen = false
    }
}

/// What the preview's Enhance control and its popover show, and the commands they invoke (`UX-028`, plan 90).
/// The views read this value instead of reaching into `Workspace`; the state stays with its owners in
/// WorkspaceEnhance.swift, and the actions call its existing commands, so a run is still one scoped, undoable edit
/// that Automation records.
@MainActor
struct EnhancePresentation {
    /// Why Enhance cannot run now. Nil means it can.
    let unavailableReason: String?
    /// Active canvas mode lock reason (`UXP-4`, `UX-025`), overriding normal availability while a tool owns the canvas.
    let modeLockReason: String?
    /// A run is analysing the selected file.
    let running: Bool
    /// The run has taken long enough to show a spinner.
    let spinner: Bool
    /// The selected file's results, one per step.
    let chips: [EnhanceChip]
    /// Plain-language outcome lines for the front-door popover (`UX-028`).
    let outcomeLines: [EnhanceOutcomeLine]
    /// True on the first Enhance press for this media kind when there is no prior Enhance history (`O-5`).
    let needsFrontDoor: Bool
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
        let markSeen: () -> Void
        let postRunConfirmation: () -> Void
        let toggle: (EnhanceStep) -> Void
        let openOwner: (EnhanceStep) -> Void
        let openSettings: () -> Void
    }

    init(
        unavailableReason: String?,
        modeLockReason: String? = nil,
        running: Bool,
        spinner: Bool,
        chips: [EnhanceChip],
        outcomeLines: [EnhanceOutcomeLine] = [],
        needsFrontDoor: Bool = false,
        notice: String?,
        selection: URL?,
        video: Bool,
        stored: String?,
        actions: Actions
    ) {
        self.unavailableReason = unavailableReason
        self.modeLockReason = modeLockReason
        self.running = running
        self.spinner = spinner
        self.chips = chips
        self.outcomeLines = outcomeLines
        self.needsFrontDoor = needsFrontDoor
        self.notice = notice
        self.selection = selection
        self.video = video
        let chosen = EnhancePreferences.steps(video: video, stored: stored)
        chosenSteps = chosen
        offSteps = EnhanceStep.offered(video: video).filter { !chosen.contains($0) }
        self.actions = actions
    }

    /// Effective blocker combining active canvas mode lock (`UXP-4`) with standard unavailability.
    var effectiveUnavailableReason: String? { modeLockReason ?? unavailableReason }
    /// The button shows the spinner in place of its icon.
    var showsSpinner: Bool { running && spinner }
    /// A correction is on, so the icon turns the accent colour.
    var engaged: Bool { chips.contains { $0.state == .applied || $0.state == .edited } }
    var canRun: Bool { effectiveUnavailableReason == nil && !running }
    /// There is something to show once a run ends.
    var hasResults: Bool { !chips.isEmpty || notice != nil }
    /// The popover's note below its summary, when not running: the unavailable reason for a selected file, or the
    /// file's notice.
    var popoverNote: String? {
        if let reason = effectiveUnavailableReason, selection != nil { return reason }
        return notice
    }

    /// Builds plain-English planned outcome lines matching `edit enhance --dry-run` (`UX-028`, `O-6`).
    static func buildOutcomeLines(
        video: Bool,
        chosenSteps: [EnhanceStep],
        grade: Grade,
        source: URL?,
        declined: Set<EnhanceStep>,
        loudnessTarget: AudioEdits.LoudnessTarget
    ) -> [EnhanceOutcomeLine] {
        let offered = EnhanceStep.offered(video: video)
        let chosenSet = Set(chosenSteps)
        let knownByStep: [EnhanceStep: EnhanceOutcome]
        if let source {
            let options = Enhance.Options(
                steps: chosenSteps,
                declined: declined,
                automaticLoudnessTarget: loudnessTarget
            )
            let outcomes = Enhance.status(for: grade, source: source, options: options)
            knownByStep = Dictionary(uniqueKeysWithValues: outcomes.map { ($0.step, $0) })
        } else {
            knownByStep = [:]
        }

        let orderedSteps = offered

        return orderedSteps.map { step in
            let isOn = chosenSet.contains(step)
            if !isOn {
                let offCopy: String = switch step {
                case .tone: "off: balances exposure, contrast, highlights and shadows. Turn on in Settings ›"
                case .whiteBalance: "off: neutralises colour casts. Turn on in Settings ›"
                case .vibrance: "off: lifts muted colours gently. Turn on in Settings ›"
                case .clarity: "off: adds subtle local contrast and crispness. Turn on in Settings ›"
                case .level: "off: straightens tilted horizons without auto-framing. Turn on in Settings ›"
                case .audio: "off: normalises loudness to the export target. Turn on in Settings ›"
                case .audioClean: "off: reduces background noise and low rumble. Turn on in Settings ›"
                case .stabilise: "off: smooths camera shake. Turn on in Settings ›"
                }
                return EnhanceOutcomeLine(step: step, title: step.displayTitle, summary: offCopy, isEnabled: false)
            }
            if let known = knownByStep[step] {
                let cleaned = known.summary
                    .replacingOccurrences(of: "normalization", with: "normalisation")
                    .replacingOccurrences(of: "Normalization", with: "Normalisation")
                return EnhanceOutcomeLine(step: step, title: step.displayTitle, summary: cleaned, isEnabled: true)
            }
            let plannedCopy: String = switch step {
            case .tone:
                "balances exposure, contrast, highlights and shadows"
            case .whiteBalance:
                "neutralises colour casts with Warmth and Tint"
            case .vibrance:
                "lifts muted colours without oversaturating skin tones"
            case .clarity:
                "adds gentle adaptive clarity and detail"
            case .level:
                "straightens tilted horizons with minimal edge crop"
            case .audio:
                "normalise to \(loudnessTarget.title) \(Int(loudnessTarget.lufs)) LUFS (follows the export preset)"
            case .audioClean:
                "reduces background noise and filters rumble below 80 Hz"
            case .stabilise:
                "turns on smooth video stabilisation"
            }
            return EnhanceOutcomeLine(step: step, title: step.displayTitle, summary: plannedCopy, isEnabled: true)
        }
    }

    /// Formats the post-run preview tray confirmation (`UX-028`, `OA-2`):
    /// `"Enhanced: Tone & Exposure · White Balance · Loudness — hold Compare to see the original, ⌘Z undoes all"`.
    static func formatPostRunNotice(chips: [EnhanceChip]) -> String? {
        let applied = chips.filter { $0.state == .applied }
        guard !applied.isEmpty else { return nil }
        let parts = applied.map { chip -> String in
            switch chip.step {
            case .tone: "Tone & Exposure"
            case .whiteBalance: "White Balance"
            case .vibrance: "Vibrance"
            case .clarity: "Clarity & Detail"
            case .level: "Horizon levelled"
            case .audio: "Loudness normalised"
            case .audioClean: "Audio cleaned"
            case .stabilise: "Video stabilised"
            }
        }
        return "Enhanced: \(parts.joined(separator: " · ")) — hold Compare to see the original, ⌘Z undoes all"
    }
}

@MainActor
extension Workspace {
    /// Whether this workspace already has session receipts or saved Enhance records for the given media kind (`O-5`).
    func hasPriorEnhanceHistory(video: Bool) -> Bool {
        if enhanceReceipts.keys.contains(where: { GradeEngine.isVideo($0) == video }) {
            return true
        }
        if let selection, GradeEngine.isVideo(selection) == video {
            if !enhanceChips.isEmpty || enhanceRecord(for: selection) != nil {
                return true
            }
        }
        return librarySlice.enhanceByFile.contains { path, record in
            !record.isEmpty && GradeEngine.isVideo(URL(fileURLWithPath: path)) == video
        }
    }

    /// True on the first Enhance press for the selected file's media kind when no prior history exists (`O-5`).
    var needsEnhanceFrontDoor: Bool {
        guard let selection else { return false }
        let video = GradeEngine.isVideo(selection)
        if EnhanceFrontDoorStore.hasSeen(video: video) { return false }
        return !hasPriorEnhanceHistory(video: video)
    }

    /// Routes keyboard `E` and Media › Enhance through the O-5 front-door popover on first press per media kind,
    /// or runs Enhance directly once already seen.
    func triggerEnhanceShortcut() {
        if let reason = activeCanvasModeLockReason ?? enhanceUnavailableReason {
            reportEnhance(reason, notice: false)
            return
        }
        if needsEnhanceFrontDoor {
            if previewFullscreen { leavePreviewFullscreen() }
            EnhanceFrontDoorNotifier.shared.requestOpen()
        } else {
            enhanceCurrent()
        }
    }

    /// The Enhance control's presentation. `stillSteps` and `videoSteps` are the saved choices the view observes,
    /// passed in so it redraws when Settings changes them.
    func enhancePresentation(stillSteps: String?, videoSteps: String?, modeLockReason: String? = nil) -> EnhancePresentation {
        let video = selection.map(GradeEngine.isVideo) ?? false
        let chosen = EnhancePreferences.steps(video: video, stored: video ? videoSteps : stillSteps)
        let declined = selection.map { enhanceDeclined(for: $0) } ?? []
        let chips = enhanceChips
        let hasPriorHistory = hasPriorEnhanceHistory(video: video)
        let seen = EnhanceFrontDoorStore.hasSeen(video: video) || hasPriorHistory
        if hasPriorHistory && !EnhanceFrontDoorStore.hasSeen(video: video) {
            EnhanceFrontDoorStore.markSeen(video: video)
        }
        let outcomeLines = EnhancePresentation.buildOutcomeLines(
            video: video,
            chosenSteps: chosen,
            grade: grade,
            source: selection,
            declined: declined,
            loudnessTarget: previewLoudnessTarget
        )
        return EnhancePresentation(
            unavailableReason: enhanceUnavailableReason,
            modeLockReason: modeLockReason,
            running: enhanceRunningHere,
            spinner: enhanceSpinner,
            chips: chips,
            outcomeLines: outcomeLines,
            needsFrontDoor: !seen,
            notice: enhanceNoticeText,
            selection: selection,
            video: video,
            stored: video ? videoSteps : stillSteps,
            actions: .init(
                run: { [weak self] in self?.enhanceCurrent() },
                markSeen: { EnhanceFrontDoorStore.markSeen(video: video) },
                postRunConfirmation: { [weak self] in
                    guard let self else { return }
                    if let message = EnhancePresentation.formatPostRunNotice(chips: self.enhanceChips) {
                        self.lastCommandNotice = message
                        ComparePulseNotifier.shared.pulse()
                    }
                },
                toggle: { [weak self] step in self?.toggleEnhanceStep(step) },
                openOwner: { [weak self] step in self?.openEnhanceOwner(step) },
                openSettings: { [weak self] in self?.openEnhanceSettings() }
            )
        )
    }
}
