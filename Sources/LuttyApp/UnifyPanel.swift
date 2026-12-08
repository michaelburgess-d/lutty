import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify

/// Pinned UXP-2 primary action header for `UnifyPanel`, mounted above the inspector scroll container by
/// `WorkspaceInspectorHost` so the Export Reel action and consequence line survive every expanded state (`HCI-B7`).
@MainActor
struct UnifyPrimaryActionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var automation: AutomationWorkspace
    @StateObject private var workflowNotice = UnifyWorkflowNotice()

    init(workspace: Workspace, unify: UnifyWorkspace) {
        self.workspace = workspace
        self.unify = unify
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _automation = ObservedObject(wrappedValue: workspace.automation)
    }

    var body: some View {
        let plan = workspace.reelExportPlan()
        let askEachTime = workspace.activeProject?.exportConfiguration.reel.askDestinationEachTime ?? false
        let buttonTitle = askEachTime ? "\(plan.actionTitle)…" : plan.actionTitle
        let blocked: PrimaryActionHeader.BlockedReason? = unify.canRender ? nil : PrimaryActionHeader.BlockedReason(
            message: exportBlockedReason,
            detail: failed
                ? "Open Reel status to review or retry the error."
                : "Open Media to add photos and videos to the reel."
        ) {
            if failed {
                workspace.openInspectorSection("unify.reel")
            } else if workspace.media.isEmpty && workspace.examples.isEmpty {
                workspace.page = .media
            } else {
                workspace.showLayoutRegion(.selector)
            }
        }

        PrimaryActionHeader(
            title: buttonTitle,
            systemImage: "square.and.arrow.up",
            consequence: plan.consequenceLine,
            blockedReason: blocked,
            identifier: "lutty.unify.primaryAction",
            isBusy: unify.hasActiveExport || unify.isUpdating
        ) {
            if tutorials.expected == .reelExport {
                unify.chooseExportDestination(defaultFolder: workspace.projectExportDestinationURL()) { [weak tutorials = workspace.tutorials] export in
                    if let tutorials { Self.report(export, to: tutorials) }
                }
            } else {
                workspace.exportCurrentProject()
            }
        }
        .trailingActions {
            HStack(spacing: 4) {
                LuttyIconButton(
                    title: "Configure…",
                    systemImage: "slider.horizontal.3",
                    detail: "Open Export to configure Reel codec, frame rate, destination, and post notes.",
                    showsTitle: true
                ) {
                    workspace.page = .export
                    LuttySectionRegistry.open("export.reel.format")
                }
                .accessibilityIdentifier("lutty.unify.configureExport")

                UnifyWorkflowControls(workspace: workspace, unify: unify, automation: automation, status: workflowNotice)
            }
        }
        .banner {
            if automation.recordingUnify || workflowNotice.text != nil {
                VStack(alignment: .leading, spacing: 6) {
                    if automation.recordingUnify {
                        LuttyBanner(
                            severity: .error,
                            message: "Recording steps into “\(automation.draft.name)”",
                            systemImage: "record.circle",
                            actionTitle: "Pause",
                            action: automation.pause
                        )
                    }
                    if let notice = workflowNotice.text {
                        LuttyBanner(
                            severity: .info,
                            message: notice,
                            dismissAction: { workflowNotice.text = nil }
                        )
                    }
                }
            }
        }
        .tutorialTarget(.reelExport)
    }

    private var exportBlockedReason: String {
        if unify.isUpdating {
            if case let .analyzing(done, total) = unify.status {
                return "Analysing \(min(done + 1, total)) of \(total)…"
            }
            return "Updating storyboard…"
        }
        switch unify.status {
        case .empty: return "Add media to export"
        case let .analyzing(done, total): return "Analysing \(min(done + 1, total)) of \(total)…"
        case .planning: return "Updating storyboard…"
        case .failed: return "Fix the error below to export"
        case .ready: return unify.isStale ? "Waiting for storyboard update" : "Add media to export"
        }
    }

    private var failed: Bool {
        if case .failed = unify.status { return true }
        return false
    }

    /// Reports an export started from Export Reel… to the guided tutorial. Only the export the tutorial waits for
    /// can finish it; a refused export shows its reason in the tutorial's callout.
    private static func report(_ export: UnifyWorkspace.Export, to tutorials: GuidedTutorials) {
        let waitingForThis = tutorials.run?.pendingReel == export.destination
        switch export.state {
        case .preparing, .rendering:
            tutorials.reelExportStarted(destination: export.destination)
        case .completed:
            if waitingForThis { tutorials.reelExportFinished(success: true, message: nil, savedTo: export.savedTo) }
        case .cancelled:
            if waitingForThis {
                tutorials.reelExportFinished(success: false,
                                             message: "The export was cancelled. Click Export Reel… to try again.")
            }
        case let .failed(message):
            if waitingForThis {
                tutorials.reelExportFinished(success: false, message: message)
            } else if tutorials.expected == .reelExport, tutorials.run?.isWaiting == false {
                // Refused before it was queued, such as a file that cannot be replaced.
                tutorials.exportFailed(message)
            }
        }
    }
}

struct UnifyPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject private var tutorials: GuidedTutorials

    private static let starterTemplates: [UnifyStyle] = UnifyStyle.starterTemplates
    private static let gridTemplates: [UnifyStyle] = UnifyStyle.gridTemplates

    init(workspace: Workspace, unify: UnifyWorkspace) {
        self.workspace = workspace
        self.unify = unify
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    private var recipe: UnifyRecipe { unify.options.recipe }

    var body: some View {
        // Active/recent exports and status details.
        LuttyDisclosure("Reel", id: "unify.reel", systemImage: "film.stack", detail: reelDetail, revealed: revealsReel) {
            actions
        }
        templateSection
        LuttyDisclosure("Pacing", id: "unify.pacing", detail: pacingDetail) { pacing }
        LuttyDisclosure("Transitions and Motion", id: "unify.transitions", detail: transitionsDetail) { transitions }
        LuttyDisclosure("Grading", id: "unify.look", detail: gradingDetail) { grading }
        LuttyDisclosure("Titles and Captions", id: "unify.cards", detail: cardsDetail) { cards }
        LuttyDisclosure("Audio", id: "unify.audio", detail: audioDetail) { audio }
        LuttyDisclosure("Format", id: "unify.format", detail: formatDetail) { format }
            .paletteSettingTarget("unify.format")
    }

    private var revealsReel: Bool {
        tutorials.expected == .reelExport || unify.hasActiveExport
    }

    private var revealsTemplate: Bool {
        if case .reelStyle = tutorials.expected { return true }
        return false
    }

    // MARK: Live section summaries (UX-046)

    private var reelDetail: String {
        if unify.hasActiveExport { return "Exporting…" }
        if unify.isUpdating {
            if case let .analyzing(done, total) = unify.status {
                return "Analysing \(min(done + 1, total))/\(total)…"
            }
            return "Updating…"
        }
        switch unify.status {
        case .empty:
            return "Empty · Add media"
        case let .analyzing(done, total):
            return "Analysing \(min(done + 1, total))/\(total)…"
        case .planning:
            return "Updating…"
        case .failed:
            return "Needs attention"
        case .ready:
            guard let plan = unify.plan else { return "Ready" }
            let shots = UnifyFormat.count(UnifyFormat.shotCount(in: plan), "shot")
            return "\(shots) · \(UnifyFormat.duration(plan.duration)) · Ready"
        }
    }

    private var templateDetail: String {
        unify.usesStyleDefaults
            ? unify.options.style.title
            : "\(unify.options.style.title) · Customised"
    }

    private var pacingDetail: String {
        if let target = recipe.targetSeconds {
            return "Fit to \(UnifyFormat.duration(target))"
        }
        let photo = "\(UnifyFormat.seconds(recipe.photoSeconds)) photos"
        let clip = unify.options.fullClips ? "Full files" : "≤\(UnifyFormat.seconds(recipe.maxClipSeconds)) files"
        return "\(photo) · \(clip)"
    }

    private var transitionsDetail: String {
        let trans = recipe.transition == .cut
            ? "Cut"
            : "\(recipe.transition.title) \(UnifyFormat.seconds(recipe.transitionSeconds))"
        let motion = recipe.motion == .none ? "No motion" : recipe.motion.title
        return "\(trans) · \(motion)"
    }

    private var gradingDetail: String {
        if unify.options.styling == .vibe {
            let pct = unify.options.vibeStrength.formatted(.percent.precision(.fractionLength(0)))
            return "Template grading · \(pct)"
        }
        return "Keep each file’s edits"
    }

    private var cardsDetail: String {
        var parts: [String] = []
        switch (unify.options.title != nil, unify.options.endCard != nil) {
        case (true, true): parts.append("Title + End")
        case (true, false): parts.append("Title")
        case (false, true): parts.append("End")
        case (false, false): break
        }
        switch unify.options.captions {
        case .none: break
        case .date: parts.append("Date captions")
        case .name: parts.append("Name captions")
        }
        return parts.isEmpty ? "None" : parts.joined(separator: " · ")
    }

    private var audioDetail: String {
        let keepsAudio: Bool = switch unify.options.audio.clipAudio {
        case .style: unify.options.style.recipe.keepsClipAudio
        case .keep: true
        case .mute: false
        }
        let clipPart: String
        if !keepsAudio {
            clipPart = "Mute"
        } else if unify.options.audio.soundtrack != nil, unify.options.audio.duck {
            clipPart = "Duck"
        } else {
            clipPart = "Keep"
        }
        let trackPart = unify.options.audio.soundtrack?.lastPathComponent ?? "No soundtrack"
        return "\(clipPart) · \(trackPart)"
    }

    private var formatDetail: String {
        let codec = unify.options.codec == .hevc ? "HEVC" : "H.264"
        return "\(unify.options.canvas.shortDestinationTitle) · \(codec)"
    }

    // MARK: Reel Status (Plan 100 / UX-045)

    @ViewBuilder
    private var actions: some View {
        if failed, let message = unify.statusError {
            LuttyBanner(
                severity: .warning,
                message: message,
                actionTitle: "Retry",
                action: { unify.retry() }
            )
        }

        if case let .failed(message) = unify.draft {
            LuttyBanner(severity: .warning, message: message)
        }

        // Active exports stay visible with live progress and Cancel.
        ForEach(unify.exports.filter { $0.state.isActive }) { export in
            activeExportRow(export)
        }

        // Compact single-line summary for the most recent finished export; earlier runs live in Jobs (UX-045).
        if let latest = unify.exports.first(where: { !$0.state.isActive }) {
            lastExportSummary(latest)
        } else if !unify.hasActiveExport && !failed {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("No exports yet —")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Button("Format") {
                    workspace.page = .export
                    LuttySectionRegistry.open("export.reel.format")
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip("Format", detail: "Open Export › Reel Format to change resolution, aspect ratio, framing, frame rate or codec.")
            }
        }
    }

    private var failed: Bool {
        if case .failed = unify.status { return true }
        return false
    }

    private func activeExportRow(_ export: UnifyWorkspace.Export) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "film.stack").foregroundStyle(LuttyTheme.secondary).accessibilityHidden(true)
                Text(export.output.lastPathComponent).lineLimit(1).truncationMode(.middle)
                    .help(export.output.path)
                Spacer(minLength: 0)
                LuttyIconButton(title: "Cancel Export", systemImage: "xmark", detail: export.destination.lastPathComponent) {
                    unify.cancelExport(export.id)
                }
            }
            if export.state == .preparing {
                ProgressView().controlSize(.small).accessibilityLabel("Preparing")
            } else {
                ProgressView(value: export.fraction).accessibilityLabel("Export progress")
            }
        }
        .padding(8)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 7) }
    }

    @ViewBuilder
    private func lastExportSummary(_ export: UnifyWorkspace.Export) -> some View {
        switch export.state {
        case .completed:
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(export.notice == nil ? LuttyTheme.success : LuttyTheme.warning)
                        .accessibilityHidden(true)
                    Text("Last: \(export.output.lastPathComponent) —")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(export.output.path)
                    Button("Reveal") {
                        NSWorkspace.shared.activateFileViewerSelecting([export.output])
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .fixedSize()
                    .optionTooltip("Reveal in Finder", detail: "Show \(export.output.lastPathComponent) in Finder.")
                    Spacer(minLength: 0)
                }
                if let notice = export.notice {
                    LuttyBanner(severity: .warning, message: notice, systemImage: "arrow.turn.down.right")
                }
            }
        case .cancelled:
            HStack(spacing: 6) {
                Text("Last export was cancelled.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                Button("Dismiss") { unify.dismissExport(export.id) }
                    .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                    .optionTooltip("Dismiss", detail: "Hide this status line.")
            }
        case let .failed(message):
            VStack(alignment: .leading, spacing: 6) {
                LuttyBanner(
                    severity: .warning,
                    message: message,
                    actionTitle: export.remaining != nil ? "Show in Finder" : nil,
                    action: export.remaining.map { remaining in
                        { NSWorkspace.shared.activateFileViewerSelecting([remaining]) }
                    },
                    dismissAction: { unify.dismissExport(export.id) }
                )
            }
        case .preparing, .rendering:
            EmptyView()
        }
    }

    // MARK: Templates (UX-042)

    private var extraTemplates: [UnifyStyle] {
        var extra = Self.gridTemplates.filter { !Self.starterTemplates.contains($0) }
        if !Self.gridTemplates.contains(unify.options.style), !Self.starterTemplates.contains(unify.options.style) {
            extra.append(unify.options.style)
        }
        return extra
    }

    private var tutorialExpectsExtraTemplate: Bool {
        if case let .reelStyle(target) = tutorials.expected {
            return !Self.starterTemplates.contains(target)
        }
        return false
    }

    private var extraTemplateActive: Bool {
        !Self.starterTemplates.contains(unify.options.style) || tutorialExpectsExtraTemplate
    }

    /// Cached Shot 1 poster (when available) used as a subtle backdrop in template tiles (B-M9).
    private var firstShotThumbnail: CGImage? {
        if let firstShot = unify.plan?.segments.first(where: { $0.item != nil }),
           let thumb = unify.thumbnails[firstShot.index] {
            return thumb
        }
        if let firstURL = unify.selection.first {
            return workspace.posters.images[firstURL]
        }
        return nil
    }

    private func templateGrid(_ styles: [UnifyStyle], backdropThumb: CGImage?) -> some View {
        LargeIconMenu(columns: 2, spacing: 8) {
            ForEach(styles) { style in
                let selected = unify.options.style == style
                LargeIconButton(
                    title: style.title,
                    subtitle: style.detail,
                    isSelected: selected,
                    size: .compact
                ) {
                    unify.choose(style)
                    workspace.tutorials.perform(.reelStyle(style))
                } icon: {
                    UnifyTemplateArtwork(
                        style: style,
                        backdrop: backdropThumb,
                        isSelected: selected
                    )
                    .frame(height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
                .onHover { hovering in
                    if hovering {
                        unify.previewHoveredTemplate(style)
                    } else if unify.hoveredTemplate == style {
                        unify.previewHoveredTemplate(nil)
                    }
                }
                .optionTooltip(style.title, detail: style.detail)
                .tutorialTarget(.reelStyle(style))
            }
        }
    }

    /// The starter 4 template tiles in a crisp 2×2 grid, a nested "More Templates" group,
    /// an override summary, and a reset button (Plan 100 / A4-04).
    private var templateSection: some View {
        let backdropThumb = firstShotThumbnail
        return LuttyDisclosure("Template", id: "unify.style", detail: templateDetail, revealed: revealsTemplate) {
            templateGrid(Self.starterTemplates, backdropThumb: backdropThumb)
                .onDisappear { unify.clearHoverPreview() }

            if !extraTemplates.isEmpty {
                LuttyDisclosure(
                    "More Templates",
                    id: "unify.style.more",
                    detail: "\(extraTemplates.count)",
                    level: .group,
                    revealed: extraTemplateActive
                ) {
                    templateGrid(extraTemplates, backdropThumb: backdropThumb)
                }
            }

            if let overrideSummary = unify.templateOverrideSummary {
                LuttyRowNote("Customised: \(overrideSummary)")
            }

            if !unify.usesStyleDefaults {
                LuttyIconButton(
                    title: "Use \(unify.options.style.title) Defaults",
                    systemImage: "arrow.counterclockwise",
                    detail: "Return pacing, transitions, motion, grading, Before / After, Beat Sync and file audio to \(unify.options.style.title)’s defaults.",
                    showsTitle: true,
                    action: unify.useStyleDefaults
                )
            }
        }
        .onDisappear { unify.clearHoverPreview() }
    }

    /// A choice that overrides the template. It is kept when the template changes, so offer to follow the template again.
    private func overridable<Content: View>(_ content: Content, name: String, isOverridden: Bool, styleValue: Bool,
                                            reset: @escaping () -> Void) -> some View {
        HStack(spacing: 6) {
            content
            if isOverridden {
                Spacer(minLength: 0)
                LuttyIconButton(title: "Follow Template for \(name)", systemImage: "arrow.uturn.backward",
                                detail: "Your choice is kept when you change template. \(unify.options.style.title) has \(name) "
                                    + (styleValue ? "on." : "off."),
                                action: reset)
            }
        }
    }

    // MARK: Option sections

    private var trimDetail: String {
        switch unify.options.trim.mode {
        case .none: "None"
        case .fixed: "Fixed"
        case .audio: "Trim silence"
        }
    }

    private var orderDetail: String {
        switch unify.options.order {
        case .given: "As selected"
        case .date: "Capture date"
        case .shuffle: "Shuffle"
        }
    }

    @ViewBuilder
    private var pacing: some View {
        LuttyDisclosure("Length", id: "unify.pacing.length", level: .group) {
            LuttySlider(
                title: "Photo duration",
                value: $unify.options.photoSeconds,
                fallback: unify.options.style.recipe.photoSeconds,
                in: 0.5...20,
                step: 0.1,
                readout: UnifyFormat.seconds(recipe.photoSeconds)
            )
            .optionTooltip("Photo Duration", detail: "How long each photo stays on screen (0.5–20 s). Scaled automatically when Fit to a target length is on.")

            LuttyPicker("Files", selection: $unify.options.fullClips,
                        choices: [.init(false, "Capped length"), .init(true, "Full length")])
                .optionTooltip("Files", detail: "Cap long video files to keep the reel brisk, or play each video file from start to finish.")

            if !unify.options.fullClips {
                LuttySlider(
                    title: "Longest file",
                    value: $unify.options.maxClipSeconds,
                    fallback: unify.options.style.recipe.maxClipSeconds,
                    in: 1...60,
                    step: 0.1,
                    readout: UnifyFormat.seconds(recipe.maxClipSeconds)
                )
                .optionTooltip("Longest File", detail: "Maximum duration kept from each video file (1–60 s). Picks the most active audio window when available.")
            }

            let styleTarget = unify.options.style.recipe.targetSeconds
            Toggle("Fit to a target length", isOn: Binding(
                get: { recipe.targetSeconds != nil },
                set: { unify.options.targetSeconds = $0 ? (unify.plan?.duration).map { max(2, $0.rounded()) } ?? 60 : nil }
            ))
                .disabled(styleTarget != nil)
                .optionTooltip(
                    "Fit to a Target Length",
                    detail: styleTarget != nil
                        ? "\(unify.options.style.title) always fits the reel to a target length."
                        : "Scale photo and video durations so the finished reel lands close to your chosen total length."
                )

            if let target = recipe.targetSeconds {
                LuttySlider(
                    title: "Target length",
                    value: Binding<Double?>(
                        get: {
                            unify.options.targetSeconds == styleTarget ? nil : unify.options.targetSeconds
                        },
                        set: { unify.options.targetSeconds = $0 ?? styleTarget }
                    ),
                    fallback: target,
                    in: 5...600,
                    step: 1,
                    readout: UnifyFormat.duration(target)
                )
                .optionTooltip("Target Length", detail: "Desired total length of the finished reel (5 s–10 min). Overrides individual photo and video pacing.")
            }
        }

        LuttyDisclosure("Trim", id: "unify.pacing.trim", detail: trimDetail, level: .group) {
            LuttyPicker("Trim each file", selection: $unify.options.trim.mode, choices: [
                .init(.none, "None"), .init(.fixed, "Fixed seconds"), .init(.audio, "Trim silence"),
            ])
                .optionTooltip("Trim Each File", detail: "Remove fixed seconds or leading and trailing silence from each video file before adding it to the reel.")
            if unify.options.trim.mode == .fixed {
                LuttySlider(
                    title: "Trim start",
                    value: $unify.options.trim.startSeconds,
                    range: 0...10,
                    step: 0.1,
                    readout: UnifyFormat.seconds(unify.options.trim.startSeconds),
                    resetTo: 0
                )
                .optionTooltip("Trim Start", detail: "Seconds trimmed off the beginning of every video file (0–10 s).")

                LuttySlider(
                    title: "Trim end",
                    value: $unify.options.trim.endSeconds,
                    range: 0...10,
                    step: 0.1,
                    readout: UnifyFormat.seconds(unify.options.trim.endSeconds),
                    resetTo: 0
                )
                .optionTooltip("Trim End", detail: "Seconds trimmed off the end of every video file (0–10 s).")
            }
        }

        LuttyDisclosure("Order", id: "unify.pacing.order", detail: orderDetail, level: .group) {
            LuttyPicker("Order", selection: $unify.options.order, choices: [
                .init(.given, "As selected"), .init(.date, "Capture date"), .init(.shuffle, "Shuffle"),
            ])
                .optionTooltip("Order", detail: "Choose the play order of shots in the reel. Dragging storyboard tiles is enabled when set to As selected.")
            if unify.options.order == .shuffle {
                LuttyIconButton(title: "Shuffle Again", systemImage: "shuffle",
                                detail: "Pick a new random play order for the shots in the reel.", showsTitle: true) {
                    unify.options.seed &+= 1
                }
            }
        }
    }

    @ViewBuilder
    private var transitions: some View {
        let style = unify.options.style
        LuttyPicker("Transition", selection: Binding(get: { recipe.transition }, set: { unify.options.transition = $0 }),
                    choices: UnifyTransition.allCases.map { .init($0, $0.title) })
            .optionTooltip("Transition", detail: "How each shot hands over to the next. Dissolves and slides overlap neighbouring shots; cuts switch cleanly.")
        if recipe.transition != .cut {
            LuttySlider(
                title: "Transition length",
                value: $unify.options.transitionSeconds,
                fallback: style.recipe.transitionSeconds,
                in: 0.05...3,
                step: 0.05,
                readout: UnifyFormat.seconds(recipe.transitionSeconds)
            )
            .optionTooltip("Transition Length", detail: "Duration of each transition between shots (0.05–3 s). Clamped automatically on short shots.")
        }
        LuttyPicker("Photo motion", selection: Binding(get: { recipe.motion }, set: { unify.options.motion = $0 }),
                    choices: UnifyMotion.allCases.map { .init($0, $0.title) })
            .optionTooltip("Photo Motion", detail: "Subtle camera zoom and pan applied across still photos. Video files keep their own motion.")
        overridable(
            Toggle("Before / After wipe", isOn: Binding(get: { recipe.beforeAfter }, set: { unify.options.beforeAfter = $0 }))
                .optionTooltip(
                    "Before / After Wipe",
                    detail: "Show each shot as the original file, then wipe across to reveal the finished grade. Works with any template."
                ),
            name: "Before / After",
            isOverridden: unify.options.beforeAfter != nil,
            styleValue: style.recipe.beforeAfter
        ) {
            unify.options.beforeAfter = nil
        }
        if recipe.beforeAfter, recipe.motion != .none {
            LuttyRowNote("Motion is off during Before / After wipes so both sides stay aligned.")
        }
    }

    @ViewBuilder
    private var grading: some View {
        let usesTemplateGrading = unify.options.styling == .vibe
        LuttyPicker("Grading mode", selection: $unify.options.styling, choices: [
            .init(.vibe, "Use the template’s grading"), .init(.keepEdits, "Keep each file’s edits"),
        ])
            .optionTooltip("Grading Mode", detail: "Apply the active template’s colour grade across every shot (keeping crops and cuts), or preserve each file’s saved look unchanged.")
        LuttySlider(title: "Strength", value: $unify.options.vibeStrength, range: 0...1,
                    readout: unify.options.vibeStrength.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: 1, accessibilityTitle: "Grading Strength")
            .disabled(!usesTemplateGrading)
            .opacity(usesTemplateGrading ? 1 : LuttyTheme.disabledOpacity)
            .optionTooltip(
                "Grading Strength",
                detail: usesTemplateGrading
                    ? "Scales the template’s colour grade and picture adjustments from 0% (none) to 100% (full template strength)."
                    : "Strength applies only when using the template’s grading. Each file currently keeps its own saved edits."
            )
    }

    @ViewBuilder
    private var cards: some View {
        cardEditor("Title card", card: $unify.options.title, placeholder: "My Reel",
                   toggleHelp: "Insert an opening title card before Shot 1 of the reel.")
        cardEditor("End card", card: $unify.options.endCard, placeholder: "The End",
                   toggleHelp: "Append a closing end card after the final shot of the reel.")
        LuttyPicker("Captions", selection: $unify.options.captions, choices: [
            .init(.none, "None"), .init(.date, "Capture date"), .init(.name, "File name"),
        ])
            .optionTooltip("Captions", detail: "Overlay each shot’s capture date or file name on the reel.")
    }

    @ViewBuilder
    private func cardEditor(_ title: String, card: Binding<UnifyCard?>, placeholder: String, toggleHelp: String) -> some View {
        Toggle(title, isOn: Binding(get: { card.wrappedValue != nil },
                                    set: { card.wrappedValue = $0 ? UnifyCard(title: placeholder) : nil }))
            .optionTooltip(title, detail: toggleHelp)
        if let current = card.wrappedValue {
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                UnifyCardTitleField(name: title, title: Binding(
                    get: { current.title },
                    set: { card.wrappedValue?.title = $0 }
                ))
                TextField("Subtitle (optional)", text: Binding(
                    get: { current.subtitle ?? "" },
                    // Spaces alone are no subtitle, so the card does not reserve an empty line for one.
                    set: { card.wrappedValue?.subtitle = $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
                ))
                .accessibilityLabel("\(title) subtitle")
                .optionTooltip("\(title) Subtitle", detail: "Optional smaller line displayed beneath the \(title.lowercased()) heading.")
                LuttySlider(
                    title: "\(title) duration",
                    value: Binding(
                        get: { current.seconds },
                        set: { card.wrappedValue?.seconds = $0 }
                    ),
                    range: UnifyCard.secondsRange,
                    step: 0.1,
                    readout: UnifyFormat.seconds(current.seconds),
                    resetTo: 3
                )
                .optionTooltip("\(title) Duration", detail: "How long the \(title.lowercased()) stays on screen (1–15 s).")
                LuttyPicker("Background", selection: Binding(get: { current.background },
                                                             set: { card.wrappedValue?.background = $0 }),
                            choices: [.init(.black, "Black"), .init(.picture, "Blurred picture")])
                    .optionTooltip("Card Background", detail: "Show the \(title.lowercased()) over solid black or a blurred, dimmed frame from the reel.")
            }
        }
    }

    @ViewBuilder
    private var audio: some View {
        let style = unify.options.style

        LuttyGroupLabel("Voice & Clip Audio")
        LuttyPicker("Clip audio", selection: $unify.options.audio.clipAudio, choices: [
            .init(.style, "Template default (\(style.recipe.keepsClipAudio ? "keep" : "mute"))"),
            .init(.keep, "Keep"), .init(.mute, "Mute"),
        ])
            .optionTooltip("Clip Audio", detail: "Keep or mute original audio from video files, or follow the active template’s default.")
        Toggle("Normalise loudness", isOn: $unify.options.audio.normalize)
            .optionTooltip("Normalise Loudness", detail: "Even out volume differences between video files so quiet and loud shots play at a consistent level.")
        LuttySlider(
            title: "Noise reduction",
            value: $unify.options.audio.noiseReduction,
            fallback: style.recipe.noiseReduction,
            in: 0...1,
            readout: recipe.noiseReduction.formatted(.percent.precision(.fractionLength(0)))
        )
        .optionTooltip("Noise Reduction", detail: "Reduce steady background noise in video file audio from 0% (off) to 100% (strong).")

        if workspace.selection.map(GradeEngine.isVideo) == true {
            Button("Clean Up Current Clip in Video › Audio →") {
                workspace.page = .audio
                LuttySectionRegistry.open("audio.cleanup")
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .accessibilityLabel("Clean up current clip in Video Audio")
            .accessibilityIdentifier("lutty.unify.audio.cleanUpCurrentClip")
            .optionTooltip(
                "Clean Up Current Clip in Video › Audio",
                detail: "Open the currently selected video clip in Video › Audio for denoise, voice isolation, equaliser, and per-clip loudness."
            )
        }

        LuttyDivider()

        LuttyGroupLabel("Music & Ducking")
        soundtrackRow(showsIssue: true)

        overridable(
            Toggle("Beat Sync", isOn: Binding(get: { recipe.beatSync }, set: { unify.options.beatSync = $0 }))
                .optionTooltip("Beat Sync", detail: "Snap cuts to detected beats in the soundtrack. Works with any template."),
            name: "Beat Sync",
            isOverridden: unify.options.beatSync != nil,
            styleValue: style.recipe.beatSync
        ) {
            unify.options.beatSync = nil
        }
        if recipe.beatSync {
            if unify.options.audio.soundtrack == nil {
                LuttyRowNote("Choose a soundtrack for cuts to follow. Until then, cuts use regular pacing.")
            } else if let plan = unify.plan, unify.soundtrackIssue == nil, !unify.isStale {
                LuttyRowNote(plan.beatSynced
                     ? "Cuts land on beats at \(plan.tempo.map { String(format: "%.0f BPM", $0) } ?? "the detected tempo")."
                     : "No steady beat was found in the soundtrack, so cuts use regular pacing.")
            }
        }

        if unify.options.audio.soundtrack != nil {
            LuttySlider(title: "Music volume", value: $unify.options.audio.soundtrackVolume, range: 0...1,
                        readout: unify.options.audio.soundtrackVolume.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 0.8)
                .optionTooltip("Music Volume", detail: "Set the soundtrack playback level from 0% (silent) to 100% (full volume).")

            AudioDuckingAndFadesGroup(
                title: nil,
                ducking: .toggle(
                    isOn: $unify.options.audio.duck,
                    tooltipDetail: "Automatically duck the soundtrack while video clips with audible sound are playing."
                ),
                fadeOut: .init(
                    value: $unify.options.audio.fadeOutSeconds,
                    range: 0...10,
                    resetTo: 2,
                    tooltipDetail: "Fade the soundtrack smoothly out over the final seconds of the reel (0–10 s)."
                )
            )
        }
    }

    @ViewBuilder
    private var format: some View {
        let plan = workspace.reelExportPlan()
        let codec = unify.options.codec == .hevc ? "HEVC" : "H.264"
        let framing: String = switch unify.options.framing {
        case .blurFill: "Blurred backdrop"
        case .fill: "Fill and crop"
        case .fit: "Black bars"
        }

        LuttyPicker("Canvas", selection: $unify.options.canvas,
                    choices: UnifyOptions.Canvas.allCases.map { .init($0, $0.destinationTitle) })
            .optionTooltip("Canvas", detail: "Switch the output aspect ratio and resolution while composing the Reel.")
            .accessibilityIdentifier("lutty.unify.format.canvas")

        VStack(alignment: .leading, spacing: 4) {
            LuttyValueRow("Output", value: "\(unify.options.fps) fps · \(codec) · \(framing)")
            LuttyValueRow("Destination", value: plan.destinationLabel)
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.format.summary")

        LuttyIconButton(
            title: "Full Export Settings →",
            systemImage: "square.and.arrow.up",
            detail: "Open the Export tab to configure Reel framing, frame rate, codec, destination, and preflight.",
            showsTitle: true
        ) {
            workspace.page = .export
            LuttySectionRegistry.open("export.reel.format")
        }
        .accessibilityIdentifier("lutty.unify.format.fullExportSettings")

        if recipe.letterbox { LuttyRowNote("Cinematic adds 2.39:1 widescreen bars on landscape canvases.") }
    }

    // MARK: Helpers

    /// The soundtrack and its Choose and Remove buttons, with Retry when it could not be used.
    @ViewBuilder
    private func soundtrackRow(showsIssue: Bool) -> some View {
        let soundtrack = unify.options.audio.soundtrack
        LuttyFormRow("Soundtrack") {
            HStack(spacing: 6) {
                Text(soundtrack?.lastPathComponent ?? "None").lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(unify.soundtrackIssue == nil ? LuttyTheme.secondary : LuttyTheme.warning)
                    .help(soundtrack?.path ?? "No soundtrack selected.")
                LuttyIconButton(title: soundtrack == nil ? "Choose Soundtrack" : "Change Soundtrack", systemImage: "music.note",
                                detail: "Choose an audio or movie file to play beneath the reel.", action: chooseSoundtrack)
                if soundtrack != nil {
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark",
                                    detail: "Remove the soundtrack from the reel.") {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
        if showsIssue, let issue = unify.soundtrackIssue {
            LuttyBanner(
                severity: .warning,
                message: issue,
                actionTitle: "Retry Soundtrack",
                action: unify.retrySoundtrack
            )
        }
    }

    private func chooseSoundtrack() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Soundtrack"
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // Choosing the same file again reads it again, as after replacing it on disk.
        if unify.options.audio.soundtrack == url { unify.retrySoundtrack() } else { unify.options.audio.soundtrack = url }
    }
}

/// Card text edited locally: blank text is never handed to the options, so the storyboard and draft keep the
/// last valid text while the field explains what is needed. Text is handed over without surrounding spaces.
/// A change made elsewhere, such as Undo or turning the card off and on, replaces the field, even while it is blank.
private struct UnifyCardTitleField: View {
    let name: String
    @Binding var title: String
    @StateObject private var field: Field

    @MainActor
    private final class Field: ObservableObject {
        @Published var text: String
        init(_ text: String) { self.text = text }
    }

    init(name: String, title: Binding<String>) {
        self.name = name
        _title = title
        _field = StateObject(wrappedValue: Field(title.wrappedValue))
    }

    private var text: String { field.text }
    private var isBlank: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("\(name) text", text: $field.text)
                .accessibilityLabel("\(name) text")
                .optionTooltip("\(name) Text", detail: "Main heading text shown on the \(name.lowercased()).")
                .overlay {
                    if isBlank {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius).strokeBorder(LuttyTheme.warning, lineWidth: 1).allowsHitTesting(false)
                    }
                }
                .onChange(of: text) { _, value in
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty, trimmed != title { title = trimmed }
                }
                .onChange(of: title) { _, value in
                    // Edits from this field arrive trimmed and leave it alone; anything else replaces it.
                    if value != text.trimmingCharacters(in: .whitespacesAndNewlines) { field.text = value }
                }
            if isBlank {
                Label("\(name) text cannot be empty. The reel keeps “\(title)” until you type new text.",
                      systemImage: "exclamationmark.triangle")
                    .accessibilityLabel("\(name) text cannot be empty. The reel keeps \(title) until you type new text.")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
