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
        let blocked = blockedReason

        PrimaryActionHeader(
            title: buttonTitle,
            systemImage: "square.and.arrow.up",
            consequence: plan.consequenceLine,
            blockedReason: blocked,
            identifier: "lutty.unify.primaryAction",
            isBusy: unify.isUpdating,
            running: unify.headerRunning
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
                UnifyWorkflowControls(workspace: workspace, unify: unify, automation: automation, status: workflowNotice)
            }
        }
        .banner {
            if automation.recordingUnify || workflowNotice.text != nil || unify.headerResult != nil {
                VStack(alignment: .leading, spacing: 6) {
                    ReelExportResultBanner(workspace: workspace, unify: unify)
                    if automation.recordingUnify {
                        LuttyBanner(
                            severity: .error,
                            message: "Recording steps into “\(automation.draft.name)”",
                            systemImage: "record.circle",
                            actionTitle: "Pause",
                            action: automation.pause,
                            dismissal: .whileTrue("Clears when you pause recording."),
                            announces: false
                        )
                    }
                    if let notice = workflowNotice.text {
                        LuttyBanner(
                            severity: .info,
                            message: notice,
                            dismissal: .dismiss { workflowNotice.text = nil }
                        )
                    }
                }
            }
        }
        .tutorialTarget(.reelExport)
    }

    /// Why the reel can't be exported. The problem itself is under the preview, so this only points there.
    private var blockedReason: PrimaryActionHeader.BlockedReason? {
        if unify.canRender { return nil }
        // Working out a small change takes a moment. The button shows a spinner rather than a reason that flashes past.
        if unify.isUpdating { return .init(message: "Updating the reel", detail: "Export is ready again in a moment.") }
        if unify.statusError != nil || unify.isStale {
            return .init(message: "Fix the problem under the preview to export")
        }
        return .init(message: "Add media to export", detail: "Opens the photos and videos you can add to the reel.") {
            if workspace.media.isEmpty && workspace.examples.isEmpty {
                workspace.page = .media
            } else {
                workspace.showLayoutRegion(.selector)
            }
        }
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

extension UnifyWorkspace {
    /// What the row with Export shows while a reel is being written or its files are being read. Compose and Export
    /// both use it, so progress looks the same and stops the same way in each.
    var headerRunning: PrimaryActionHeader.Running? {
        // The newest export is first; the one running longest is what the person is waiting for.
        let active = exports.filter { $0.state.isActive }
        if let export = active.last {
            var details: [String] = []
            if export.state == .preparing { details.append("Getting ready") }
            if let left = timeLeft(for: export.id) { details.append(ExportTimeEstimate.text(left)) }
            if active.count > 1 { details.append("\(active.count - 1) more after this") }
            return .init(
                title: "Exporting \(export.output.lastPathComponent)",
                fraction: export.state == .preparing ? nil : export.fraction,
                detail: details.isEmpty ? nil : details.joined(separator: " · "),
                cancelTitle: "Cancel Export",
                cancelDetail: "Stops this export. Your reel stays as it is.",
                cancel: { [weak self] in self?.cancelExport(export.id) }
            )
        }
        // Planning alone takes a moment, so only reading files, which can take minutes, replaces the button.
        guard let progress = updateProgress, let fraction = progress.fraction else { return nil }
        return .init(title: progress.title, fraction: fraction, detail: progress.detail, cancel: nil)
    }

    /// The last export, while it still needs reporting beside Export. Cancelled exports need no report.
    var headerResult: Export? {
        guard !hasActiveExport, let latest = exports.first else { return nil }
        return latest.state == .cancelled ? nil : latest
    }
}

/// How the last export of the reel went, under the button that started it.
@MainActor
struct ReelExportResultBanner: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace

    var body: some View {
        if let export = unify.headerResult {
            switch export.state {
            case let .failed(message):
                LuttyBanner(
                    severity: .error,
                    title: "The reel wasn’t exported",
                    message: message,
                    actionTitle: export.remaining == nil ? "Try Again" : "Show in Finder",
                    action: {
                        if let remaining = export.remaining {
                            NSWorkspace.shared.activateFileViewerSelecting([remaining])
                        } else {
                            workspace.exportCurrentProject()
                        }
                    },
                    dismissal: .dismiss { unify.dismissExport(export.id) }
                )
                .accessibilityIdentifier("lutty.unify.export.failed")
                .onAppear { unify.exportFailureShown(export) }
            case .completed:
                LuttyBanner(
                    severity: export.notice == nil ? .info : .warning,
                    title: "Exported \(export.output.lastPathComponent)",
                    message: export.notice ?? "In “\(export.output.deletingLastPathComponent().lastPathComponent)”.",
                    systemImage: export.notice == nil ? "checkmark.circle" : nil,
                    actionTitle: "Show in Finder",
                    action: { NSWorkspace.shared.activateFileViewerSelecting([export.output]) },
                    dismissal: .dismiss { unify.dismissExport(export.id) }
                )
                .accessibilityIdentifier("lutty.unify.export.done")
            case .preparing, .rendering, .cancelled:
                EmptyView()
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
        LuttyDisclosure("Summary", id: "unify.reel", systemImage: "film.stack", detail: reelDetail) {
            summary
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

    private var revealsTemplate: Bool {
        if case .reelStyle = tutorials.expected { return true }
        return false
    }

    // MARK: Live section summaries (UX-046)

    /// Progress is where Export is and problems are under the preview, so neither is repeated here.
    private var reelDetail: String {
        guard let plan = unify.plan else { return unify.selection.isEmpty ? "Empty" : "" }
        return "\(UnifyFormat.count(UnifyFormat.shotCount(in: plan), "shot")) · \(UnifyFormat.duration(plan.duration))"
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
        let clip = unify.options.fullClips ? "whole videos" : "videos up to \(UnifyFormat.seconds(recipe.maxClipSeconds))"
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
        return "\(unify.options.canvas.shapeRatio) · \(codec)"
    }

    // MARK: Summary

    @ViewBuilder
    private var summary: some View {
        let editPool = workspace.unifyEditForMePool
        let editUnavailable: String? = unify.isEditingForMe
            ? "Building a first cut…"
            : (editPool.isEmpty ? "Open a folder or add photos and videos first." : nil)

        HStack(spacing: 8) {
            LuttyIconButton(
                title: unify.isEditingForMe ? "Editing for Me…" : "Edit for Me",
                systemImage: "sparkles",
                detail: unify.keptShotCount > 0
                    ? "Rebuild the rest of the reel from your files while keeping pinned shots unchanged."
                    : "Make a first cut from the files in the reel, or the selected ones, leaving out rejects, blur, shake and near duplicates.",
                showsTitle: true
            ) {
                workspace.runUnifyEditForMe()
            }
            .luttyDisabled(reason: editUnavailable, title: "Edit for Me")
            .accessibilityIdentifier("lutty.unify.inspector.editForMe")

            if unify.isEditingForMe {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Building first cut")
            }
            Spacer(minLength: 0)
        }

        if let notice = unify.editForMeNotice {
            LuttyBanner(
                severity: .info,
                message: notice,
                dismissal: .dismiss { unify.dismissEditForMeNotice() }
            )
            .accessibilityIdentifier("lutty.unify.editForMeNotice")
        }

        if let plan = unify.plan {
            VStack(alignment: .leading, spacing: 4) {
                LuttyValueRow("Shots", value: "\(UnifyFormat.shotCount(in: plan))")
                if unify.keptShotCount > 0 {
                    LuttyValueRow("Kept", value: "\(unify.keptShotCount)")
                }
                LuttyValueRow("Length", value: UnifyFormat.duration(plan.duration))
                LuttyValueRow("Shape", value: "\(unify.options.canvas.shapeName) \(unify.options.canvas.shapeRatio)")
            }
            .monospacedDigit()
        } else {
            LuttyRowNote(unify.selection.isEmpty
                ? "Add photos and videos, or press Edit for Me to build a first cut."
                : "Shots and length appear here once Lutty has read your files.")
        }

        if let shot = unify.inspectedShotDetails {
            selectedShotDetailsCard(shot)
        }

        Button("Choose format") { openExportFormat() }
            .buttonStyle(LuttyLinkButtonStyle())
            .optionTooltip("Choose Format", detail: "Opens Export, where you set framing, frame rate, codec and the folder.")
            .accessibilityIdentifier("lutty.unify.chooseFormat")
    }

    private func selectedShotDetailsCard(_ shot: UnifyWorkspace.InspectedShotDetails) -> some View {
        let title = workspace.mediaTitle(shot.url)
        let timing: String = if shot.kind == .clip, let start = shot.sourceStart {
            let end = start + (shot.sourceDuration ?? shot.duration)
            "\(UnifyFormat.seconds(shot.duration)) · \(LuttyTimeFormat.tenths(start, rounding: .down))–\(LuttyTimeFormat.tenths(end, rounding: .down))"
        } else {
            UnifyFormat.seconds(shot.duration)
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Shot \(shot.shotNumber) · \(title)")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(timing)
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Spacer(minLength: 4)
                LuttyIconButton(
                    title: shot.kept ? "Kept" : "Keep",
                    systemImage: shot.kept ? "pin.fill" : "pin",
                    detail: shot.kept
                        ? "This shot’s file, part and place among kept shots stay fixed when Edit for Me runs again. Click to unpin."
                        : "Hold this shot’s file, part and place among kept shots when Edit for Me runs again.",
                    showsTitle: true
                ) {
                    unify.toggleKeep(shot.url)
                }
                .accessibilityIdentifier("lutty.unify.shot.keep")
            }

            if let reason = shot.reason, !reason.isEmpty {
                Text(reason)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("lutty.unify.shot.reason")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.surface, in: RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.unify.shot.details")
    }

    private func openExportFormat() {
        workspace.page = .export
        LuttySectionRegistry.open("export.reel.format")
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

            LuttyPicker("Videos", selection: $unify.options.fullClips,
                        choices: [.init(false, "Shorten long ones"), .init(true, "Play in full")])
                .optionTooltip("Videos", detail: "Shorten long videos to keep the reel brisk, or play each one from start to finish.")

            if !unify.options.fullClips {
                LuttySlider(
                    title: "Longest video shot",
                    value: $unify.options.maxClipSeconds,
                    fallback: unify.options.style.recipe.maxClipSeconds,
                    in: 1...60,
                    step: 0.1,
                    readout: UnifyFormat.seconds(recipe.maxClipSeconds)
                )
                .optionTooltip("Longest Video Shot", detail: "The most Lutty keeps from each video, from 1 to 60 seconds. It picks the part with the most going on in the sound.")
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
                .optionTooltip("Order", detail: "Choose the play order of shots in the reel. To move shots yourself, choose As selected.")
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

        LuttyGroupLabel("Sound in Your Videos")
        LuttyPicker("Original sound", selection: $unify.options.audio.clipAudio, choices: [
            .init(.style, "Template default (\(style.recipe.keepsClipAudio ? "keep" : "mute"))"),
            .init(.keep, "Keep"), .init(.mute, "Mute"),
        ])
            .optionTooltip("Original Sound", detail: "Keep or mute the sound recorded in your videos, or do what the template does.")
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
            Button("Clean up this video’s sound") {
                workspace.page = .audio
                LuttySectionRegistry.open("audio.cleanup")
            }
            .buttonStyle(LuttyLinkButtonStyle())
            .accessibilityIdentifier("lutty.unify.audio.cleanUpCurrentClip")
            .optionTooltip(
                "Clean Up This Video’s Sound",
                detail: "Opens the selected video in Video › Audio, where you can remove noise, bring out the voice and set its loudness."
            )
        }

        LuttyDivider()

        LuttyGroupLabel("Music")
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
                    tooltipDetail: "Turns the music down while a video with sound is playing."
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

    /// Compose only sets the shape, because it changes the edit. Everything else about the file is in Export.
    @ViewBuilder
    private var format: some View {
        let codec = unify.options.codec == .hevc ? "HEVC" : "H.264"
        let framing: String = switch unify.options.framing {
        case .blurFill: "Blurred backdrop"
        case .fill: "Fill and crop"
        case .fit: "Black bars"
        }

        LuttyPicker("Shape", selection: Binding(get: { unify.options.canvas }, set: { unify.chooseCanvas($0) }),
                    choices: UnifyOptions.Canvas.allCases.map { .init($0, $0.destinationTitle) })
            .optionTooltip("Shape", detail: "The shape and size of the finished reel. Your photos and videos are framed to fit it.")
            .accessibilityIdentifier("lutty.unify.format.canvas")

        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(unify.options.fps) fps · \(codec) · \(framing)")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("lutty.unify.format.summary")
            Spacer(minLength: 0)
            Button("Change in Export") { openExportFormat() }
                .buttonStyle(LuttyLinkButtonStyle())
                .fixedSize()
                .optionTooltip("Change in Export", detail: "Opens Export, where you set framing, frame rate, codec and the folder.")
                .accessibilityIdentifier("lutty.unify.format.fullExportSettings")
        }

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
                    .optionTooltip("Soundtrack", detail: soundtrack?.path ?? "The reel has no music yet.")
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
                action: unify.retrySoundtrack,
                dismissal: .whileTrue("Clears when the soundtrack can be read, or when you remove it.")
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
