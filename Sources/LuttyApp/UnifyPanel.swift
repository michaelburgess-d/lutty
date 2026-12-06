import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Local UI state for `UnifyPanel` (CLT lacks SwiftUIMacros, so no `@State`).
@MainActor
private final class UnifyPanelState: ObservableObject {
    @Published var moreTemplatesExpanded = false
    @Published var dismissedReelGloss = false
}

struct UnifyPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var unify: UnifyWorkspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var automation: AutomationWorkspace
    @StateObject private var panelState = UnifyPanelState()
    @StateObject private var workflowNotice = UnifyWorkflowNotice()

    private static let starterTemplates: [UnifyStyle] = UnifyStyle.starterTemplates
    private static let gridTemplates: [UnifyStyle] = UnifyStyle.gridTemplates

    init(workspace: Workspace, unify: UnifyWorkspace) {
        self.workspace = workspace
        self.unify = unify
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _automation = ObservedObject(wrappedValue: workspace.automation)
    }

    private var recipe: UnifyRecipe { unify.options.recipe }

    var body: some View {
        // The reel's finish-line header and export controls. Auto-reveals once on first added file and during export tutorial.
        LuttyDisclosure("Reel", id: "unify.reel", systemImage: "film.stack", detail: reelDetail, revealed: revealsReel) {
            actions
        }
        .accessory {
            UnifyWorkflowControls(workspace: workspace, unify: unify, automation: automation, status: workflowNotice)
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
        tutorials.expected == .reelExport || unify.didAutoRevealAfterFirstAdd
    }

    private var revealsTemplate: Bool {
        let choosing: Bool = if case .reelStyle = tutorials.expected { true } else { false }
        return choosing || unify.didAutoRevealAfterFirstAdd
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

    // MARK: Reel Finish Line (UX-045)

    @ViewBuilder
    private var actions: some View {
        if automation.recordingUnify {
            HStack(spacing: 8) {
                Label("Recording steps into “\(automation.draft.name)”", systemImage: "record.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                Spacer(minLength: 0)
                LuttyIconButton(
                    title: "Pause",
                    systemImage: "pause.circle.fill",
                    detail: "Stop recording Unify steps into “\(automation.draft.name)”.",
                    prominent: true,
                    showsTitle: true,
                    action: automation.pause
                )
            }
        }
        if let notice = workflowNotice.text {
            HStack(alignment: .top, spacing: 6) {
                Text(notice)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Button {
                    workflowNotice.text = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .buttonStyle(.plain)
                .optionTooltip("Dismiss Notice", detail: "Dismiss this notice.")
                .accessibilityLabel("Dismiss notice")
            }
        }
        if !panelState.dismissedReelGloss, unify.exports.isEmpty {
            HStack(spacing: 6) {
                Text("Reel — your finished video")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                Button {
                    panelState.dismissedReelGloss = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                }
                .buttonStyle(.plain)
                .optionTooltip("Dismiss Tip", detail: "Dismiss this tip.")
                .accessibilityLabel("Dismiss reel tip")
            }
        }

        // Primary finish-line action: Export Reel…
        HStack(spacing: 8) {
            LuttyIconButton(
                title: "Export Reel…",
                systemImage: "square.and.arrow.up",
                detail: exportButtonTooltip,
                prominent: true,
                showsTitle: true
            ) {
                unify.chooseExportDestination(defaultFolder: workspace.currentFolder) { [weak tutorials = workspace.tutorials] export in
                    if let tutorials { Self.report(export, to: tutorials) }
                }
            }
            .disabled(!unify.canRender)
            .tutorialTarget(.reelExport)

            if !unify.canRender {
                Text(exportBlockedReason)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(failed ? Color.yellow : LuttyTheme.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if failed, let message = unify.statusError {
            HStack(alignment: .top, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                Button("Retry") { unify.retry() }
                    .buttonStyle(.link)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .optionTooltip("Retry", detail: "Retry analysing files and rebuilding the storyboard.")
            }
        }

        // Single consequence line derived from options/plan with clickable Format link
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(consequenceSummary + " —")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("Format") {
                workspace.openInspectorSection("unify.format")
                workspace.paletteJump.beginSetting(key: "unify.format", title: "Format")
            }
            .buttonStyle(.link)
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .fixedSize()
            .optionTooltip("Format", detail: "Open Format to change resolution, aspect ratio, framing, frame rate or codec.")
        }

        if case let .failed(message) = unify.draft {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.yellow)
                .fixedSize(horizontal: false, vertical: true)
        }

        // Active exports stay visible with live progress and Cancel.
        ForEach(unify.exports.filter { $0.state.isActive }) { export in
            activeExportRow(export)
        }

        // Compact single-line summary for the most recent finished export; earlier runs live in Jobs (UX-045).
        if let latest = unify.exports.first(where: { !$0.state.isActive }) {
            lastExportSummary(latest)
        }
    }

    private var exportButtonTooltip: String {
        if unify.canRender {
            return "Render the full-size MP4 reel in the background."
        }
        return exportBlockedReason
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

    private var consequenceSummary: String {
        let codec = unify.options.codec == .hevc ? "HEVC" : "H.264"
        let framing: String = switch unify.options.framing {
        case .blurFill: "Blurred backdrop"
        case .fill: "Fill and crop"
        case .fit: "Black bars"
        }
        return "Saves as MP4 (\(codec)) · \(unify.options.canvas.shortDestinationTitle) · \(framing)"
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
                        .font(.system(size: 11))
                        .foregroundStyle(export.notice == nil ? .green : .yellow)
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
                    .buttonStyle(.link)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .fixedSize()
                    .optionTooltip("Reveal in Finder", detail: "Show \(export.output.lastPathComponent) in Finder.")
                    Spacer(minLength: 0)
                }
                if let notice = export.notice {
                    Label(notice, systemImage: "arrow.turn.down.right")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        case .cancelled:
            HStack(spacing: 6) {
                Text("Last export was cancelled.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                Button("Dismiss") { unify.dismissExport(export.id) }
                    .buttonStyle(.link)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip("Dismiss", detail: "Hide this status line.")
            }
        case let .failed(message):
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 6) {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.yellow)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("Dismiss") { unify.dismissExport(export.id) }
                        .buttonStyle(.link)
                        .font(LuttyTheme.secondaryFont)
                        .optionTooltip("Dismiss", detail: "Dismiss this export error.")
                }
                if let remaining = export.remaining {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([remaining])
                    }
                    .buttonStyle(.link)
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip("Show in Finder", detail: "Show what was left at \(remaining.lastPathComponent).")
                }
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

    private var showsAllTemplates: Bool {
        panelState.moreTemplatesExpanded
            || !Self.starterTemplates.contains(unify.options.style)
            || tutorialExpectsExtraTemplate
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

    /// The starter 4 template tiles in a crisp 2×2 grid, an in-place More Templates… disclosure, the two
    /// cross-template toggles, a plain-English override summary, and an always-present reset button (UX-042, O-7, O-21).
    private var templateSection: some View {
        let displayedTemplates = showsAllTemplates ? (Self.starterTemplates + extraTemplates) : Self.starterTemplates
        let captionStyle = unify.hoveredTemplate ?? unify.options.style
        let isHoveringOther = unify.hoveredTemplate != nil && unify.hoveredTemplate != unify.options.style
        let backdropThumb = firstShotThumbnail
        return LuttyDisclosure("Template", id: "unify.style", detail: templateDetail, revealed: revealsTemplate) {
            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)],
                spacing: 8
            ) {
                ForEach(displayedTemplates) { style in
                    let selected = unify.options.style == style
                    Button {
                        unify.choose(style)
                        workspace.tutorials.perform(.reelStyle(style))
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Group {
                                if let backdropThumb {
                                    Color.black.opacity(0.25)
                                        .frame(height: 40)
                                        .overlay {
                                            Image(decorative: backdropThumb, scale: 1)
                                                .resizable()
                                                .scaledToFill()
                                        }
                                        .clipped()
                                        .overlay {
                                            LinearGradient(
                                                colors: [.black.opacity(0.15), .black.opacity(0.55)],
                                                startPoint: .top,
                                                endPoint: .bottom
                                            )
                                        }
                                        .overlay(alignment: .topTrailing) {
                                            Image(systemName: style.icon)
                                                .font(.system(size: 13, weight: .medium))
                                                .foregroundStyle(selected ? LuttyTheme.accent : .white.opacity(0.9))
                                                .padding(5)
                                        }
                                } else {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(selected ? LuttyTheme.accent.opacity(0.14) : LuttyTheme.primary.opacity(0.06))
                                        .frame(height: 40)
                                        .overlay {
                                            Image(systemName: style.icon)
                                                .font(.system(size: 18, weight: .medium))
                                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                                        }
                                }
                            }
                            .clipShape(RoundedRectangle(cornerRadius: 4))

                            Text(style.title)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            Text(style.detail)
                                .font(.system(size: 10))
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(2, reservesSpace: true)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { LuttyTheme.optionSurface(selected: selected) }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        if hovering {
                            unify.previewHoveredTemplate(style)
                        } else if unify.hoveredTemplate == style {
                            unify.previewHoveredTemplate(nil)
                        }
                    }
                    .accessibilityLabel(style.title)
                    .accessibilityHint(style.detail)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .optionTooltip(style.title, detail: style.detail)
                    .tutorialTarget(.reelStyle(style))
                }
            }
            .onDisappear { unify.clearHoverPreview() }

            if !extraTemplates.isEmpty {
                let lockedOpen = !Self.starterTemplates.contains(unify.options.style) || tutorialExpectsExtraTemplate
                Button {
                    panelState.moreTemplatesExpanded.toggle()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showsAllTemplates ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                        Text(showsAllTemplates ? "Fewer Templates" : "More Templates…")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .foregroundStyle(LuttyTheme.secondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(lockedOpen)
                .optionTooltip(
                    showsAllTemplates ? "Fewer Templates" : "More Templates",
                    detail: lockedOpen
                        ? "Showing all templates because \(unify.options.style.title) is selected."
                        : "Show or hide additional templates (Screensaver, Day Vibe, Night Vibe, Party Vibe and Noir)."
                )
            }

            Text(isHoveringOther ? "\(captionStyle.title): \(captionStyle.detail)" : captionStyle.detail)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(isHoveringOther ? LuttyTheme.accent : LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)

            comparisonAndBeats

            if let overrideSummary = unify.templateOverrideSummary {
                Text("Customised: \(overrideSummary)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Always present and dimmed when unmodified (O-21).
            LuttyIconButton(
                title: "Use \(unify.options.style.title) Defaults",
                systemImage: "arrow.counterclockwise",
                detail: unify.usesStyleDefaults
                    ? "Already using \(unify.options.style.title) defaults."
                    : "Return pacing, transitions, motion, grading, Before / After, Beat Sync and file audio to \(unify.options.style.title)’s defaults.",
                showsTitle: true,
                action: unify.useStyleDefaults
            )
            .disabled(unify.usesStyleDefaults)
        }
        .onDisappear { unify.clearHoverPreview() }
    }

    @ViewBuilder
    private var comparisonAndBeats: some View {
        let style = unify.options.style
        overridable(Toggle("Before / After wipe", isOn: Binding(get: { recipe.beforeAfter },
                                                               set: { unify.options.beforeAfter = $0 }))
                        .optionTooltip("Before / After Wipe", detail: "Show each shot as the original file, then wipe across to reveal the finished grade. Works with any template."),
                    name: "Before / After", isOverridden: unify.options.beforeAfter != nil,
                    styleValue: style.recipe.beforeAfter) { unify.options.beforeAfter = nil }
        if recipe.beforeAfter {
            note(unify.options.styling == .vibe
                 ? "Files without edits show an automatic enhancement as their After."
                 : "Files without edits show no change, because Keep Each File’s Edits is on.")
        }
        overridable(Toggle("Beat Sync", isOn: Binding(get: { recipe.beatSync }, set: { unify.options.beatSync = $0 }))
                        .optionTooltip("Beat Sync", detail: "Snap cuts to detected beats in the soundtrack. Works with any template."),
                    name: "Beat Sync", isOverridden: unify.options.beatSync != nil,
                    styleValue: style.recipe.beatSync) { unify.options.beatSync = nil }
        if recipe.beatSync {
            // The soundtrack is chosen here too, so Beat Sync can be set up in one place.
            soundtrackRow(showsIssue: true).padding(.leading, 12)
            if unify.options.audio.soundtrack == nil {
                note("Choose a soundtrack for the cuts to follow. Until then, cuts use regular pacing.")
            } else if let plan = unify.plan, unify.soundtrackIssue == nil, !unify.isStale {
                note(plan.beatSynced
                     ? "Cuts land on beats at \(plan.tempo.map { String(format: "%.0f BPM", $0) } ?? "the detected tempo")."
                     : "No steady beat was found in the soundtrack, so cuts use regular pacing.")
            }
        }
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

    @ViewBuilder
    private var pacing: some View {
        secondsSlider("Photo duration", value: recipe.photoSeconds, range: 0.5...20,
                      help: "How long each photo stays on screen (0.5–20 s). Scaled automatically when Fit to a target length is on.",
                      set: { unify.options.photoSeconds = $0 }, reset: unify.options.photoSeconds == nil) {
            unify.options.photoSeconds = nil
        }
        LuttyPicker("Files", selection: $unify.options.fullClips,
                    choices: [.init(false, "Capped length"), .init(true, "Full length")])
            .optionTooltip("Files", detail: "Cap long video files to keep the reel brisk, or play each video file from start to finish.")
        if !unify.options.fullClips {
            secondsSlider("Longest file", value: recipe.maxClipSeconds, range: 1...60,
                          help: "Maximum duration kept from each video file (1–60 s). Picks the most active audio window when available.",
                          set: { unify.options.maxClipSeconds = $0 }, reset: unify.options.maxClipSeconds == nil) {
                unify.options.maxClipSeconds = nil
            }
        }
        LuttyPicker("Trim each file", selection: $unify.options.trim.mode, choices: [
            .init(.none, "None"), .init(.fixed, "Fixed seconds"), .init(.audio, "Trim silence"),
        ])
            .optionTooltip("Trim Each File", detail: "Remove fixed seconds or leading and trailing silence from each video file before adding it to the reel.")
        if unify.options.trim.mode == .fixed {
            secondsSlider("Trim start", value: unify.options.trim.startSeconds, range: 0...10,
                          help: "Seconds trimmed off the beginning of every video file (0–10 s).",
                          set: { unify.options.trim.startSeconds = $0 }, reset: unify.options.trim.startSeconds == 0) {
                unify.options.trim.startSeconds = 0
            }
            secondsSlider("Trim end", value: unify.options.trim.endSeconds, range: 0...10,
                          help: "Seconds trimmed off the end of every video file (0–10 s).",
                          set: { unify.options.trim.endSeconds = $0 }, reset: unify.options.trim.endSeconds == 0) {
                unify.options.trim.endSeconds = 0
            }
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
            secondsSlider("Target length", value: target, range: 5...600, step: 1,
                          help: "Desired total length of the finished reel (5 s–10 min). Overrides individual photo and video pacing.",
                          set: { unify.options.targetSeconds = $0 }, reset: unify.options.targetSeconds == nil
                            || unify.options.targetSeconds == styleTarget) {
                unify.options.targetSeconds = styleTarget
            }
        }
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

    @ViewBuilder
    private var transitions: some View {
        LuttyPicker("Transition", selection: Binding(get: { recipe.transition }, set: { unify.options.transition = $0 }),
                    choices: UnifyTransition.allCases.map { .init($0, $0.title) })
            .optionTooltip("Transition", detail: "How each shot hands over to the next. Dissolves and slides overlap neighbouring shots; cuts switch cleanly.")
        if recipe.transition != .cut {
            secondsSlider("Transition length", value: recipe.transitionSeconds, range: 0.05...3,
                          help: "Duration of each transition between shots (0.05–3 s). Clamped automatically on short shots.",
                          set: { unify.options.transitionSeconds = $0 },
                          reset: unify.options.transitionSeconds == nil) {
                unify.options.transitionSeconds = nil
            }
        }
        LuttyPicker("Photo motion", selection: Binding(get: { recipe.motion }, set: { unify.options.motion = $0 }),
                    choices: UnifyMotion.allCases.map { .init($0, $0.title) })
            .optionTooltip("Photo Motion", detail: "Subtle camera zoom and pan applied across still photos. Video files keep their own motion.")
        if recipe.beforeAfter, recipe.motion != .none {
            note("Motion is off during Before / After wipes so both sides stay aligned.")
        }
    }

    @ViewBuilder
    private var grading: some View {
        let usesTemplateGrading = unify.options.styling == .vibe
        LuttyPicker("Grading mode", selection: $unify.options.styling, choices: [
            .init(.vibe, "Use the template’s grading"), .init(.keepEdits, "Keep each file’s edits"),
        ])
            .optionTooltip("Grading Mode", detail: "Apply the active template’s colour grade across every shot, or preserve each file’s own saved edits unchanged.")
        LuttySlider(title: "Strength", value: $unify.options.vibeStrength, range: 0...1,
                    readout: unify.options.vibeStrength.formatted(.percent.precision(.fractionLength(0))),
                    resetTo: 1, accessibilityTitle: "Grading Strength")
            .padding(.leading, 12)
            .disabled(!usesTemplateGrading)
            .opacity(usesTemplateGrading ? 1 : 0.5)
            .optionTooltip(
                "Grading Strength",
                detail: usesTemplateGrading
                    ? "Scales the template’s colour grade and picture adjustments from 0% (none) to 100% (full template strength)."
                    : "Strength applies only when using the template’s grading. Each file currently keeps its own saved edits."
            )
        if usesTemplateGrading {
            note("Crops, timeline cuts and other saved edits are kept; the template’s colour grade replaces each file’s look.")
        } else {
            note("Each file keeps its saved look and adjustments. The template only sets pacing, transitions and audio.")
        }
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
            VStack(alignment: .leading, spacing: 8) {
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
                secondsSlider("\(title) duration", value: current.seconds, range: UnifyCard.secondsRange,
                              help: "How long the \(title.lowercased()) stays on screen (1–15 s).",
                              set: { card.wrappedValue?.seconds = $0 }, reset: current.seconds == 3) {
                    card.wrappedValue?.seconds = 3
                }
                LuttyPicker("Background", selection: Binding(get: { current.background },
                                                             set: { card.wrappedValue?.background = $0 }),
                            choices: [.init(.black, "Black"), .init(.picture, "Blurred picture")])
                    .optionTooltip("Card Background", detail: "Show the \(title.lowercased()) over solid black or a blurred, dimmed frame from the reel.")
            }
            .padding(.leading, 12)
        }
    }

    @ViewBuilder
    private var audio: some View {
        LuttyPicker("File audio", selection: $unify.options.audio.clipAudio, choices: [
            .init(.style, "Template default (\(unify.options.style.recipe.keepsClipAudio ? "keep" : "mute"))"),
            .init(.keep, "Keep"), .init(.mute, "Mute"),
        ])
            .optionTooltip("File Audio", detail: "Keep or mute original audio from video files, or follow the active template’s default.")
        Toggle("Normalise loudness", isOn: $unify.options.audio.normalize)
            .optionTooltip("Normalise Loudness", detail: "Even out volume differences between video files so quiet and loud shots play at a consistent level.")
        VStack(alignment: .leading, spacing: 2) {
            let reading = recipe.noiseReduction.formatted(.percent.precision(.fractionLength(0)))
            LuttySliderHeader(title: "Noise reduction", value: reading)
            Slider(value: Binding(get: { recipe.noiseReduction }, set: { unify.options.audio.noiseReduction = $0 }),
                   in: 0...1) {
                Text("Noise reduction")
            }
            .labelsHidden()
            .accessibilityValue(reading)
            .sliderReset("Noise Reduction", value: $unify.options.audio.noiseReduction, to: nil)
            .optionTooltip("Noise Reduction", detail: "Reduce steady background noise in video file audio from 0% (off) to 100% (strong).")
        }
        soundtrackRow(showsIssue: !recipe.beatSync)
        if unify.options.audio.soundtrack != nil {
            LuttySlider(title: "Music volume", value: $unify.options.audio.soundtrackVolume, range: 0...1,
                        readout: unify.options.audio.soundtrackVolume.formatted(.percent.precision(.fractionLength(0))),
                        resetTo: 0.8)
                .optionTooltip("Music Volume", detail: "Set the soundtrack playback level from 0% (silent) to 100% (full volume).")
            Toggle("Lower music under file sound", isOn: $unify.options.audio.duck)
                .optionTooltip("Lower Music Under File Sound", detail: "Automatically duck the soundtrack while video files with audible sound are playing.")
            secondsSlider("Music fade-out", value: unify.options.audio.fadeOutSeconds, range: 0...10,
                          help: "Fade the soundtrack smoothly out over the final seconds of the reel (0–10 s).",
                          set: { unify.options.audio.fadeOutSeconds = $0 }, reset: unify.options.audio.fadeOutSeconds == 2) {
                unify.options.audio.fadeOutSeconds = 2
            }
        }
    }

    @ViewBuilder
    private var format: some View {
        LuttyPicker("Canvas", selection: $unify.options.canvas,
                    choices: UnifyOptions.Canvas.allCases.map { .init($0, $0.destinationTitle) })
            .optionTooltip("Canvas", detail: "Choose the output aspect ratio and resolution for the exported reel.")
        LuttyPicker("Framing", selection: $unify.options.framing, choices: [
            .init(.blurFill, "Blurred backdrop"), .init(.fill, "Fill and crop"), .init(.fit, "Black bars"),
        ])
            .optionTooltip("Framing", detail: "How photos and videos with a different aspect ratio fit the canvas: over a blurred backdrop, cropped to fill, or letterboxed.")
        LuttyPicker("Frame rate", selection: $unify.options.fps,
                    choices: UnifyOptions.frameRates.map { .init($0, "\($0) fps") })
            .optionTooltip("Frame Rate", detail: "Frames per second for motion, transitions and export (24, 25, 30 or 60 fps).")
        LuttyPicker("Codec", selection: $unify.options.codec, choices: [.init(.h264, "H.264"), .init(.hevc, "HEVC")])
            .optionTooltip("Codec", detail: "H.264 plays on virtually every device; HEVC produces smaller files with comparable quality.")
        if recipe.letterbox { note("Cinematic adds 2.39:1 widescreen bars on landscape canvases.") }
    }

    // MARK: Helpers

    /// The soundtrack and its Choose and Remove buttons, with Retry when it could not be used.
    @ViewBuilder
    private func soundtrackRow(showsIssue: Bool) -> some View {
        let soundtrack = unify.options.audio.soundtrack
        LuttyFormRow("Soundtrack") {
            HStack(spacing: 6) {
                Text(soundtrack?.lastPathComponent ?? "None").lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(unify.soundtrackIssue == nil ? LuttyTheme.secondary : Color.yellow)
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
            VStack(alignment: .leading, spacing: 6) {
                Label(issue, systemImage: "exclamationmark.triangle").font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 8) {
                    LuttyIconButton(title: "Retry Soundtrack", systemImage: "arrow.clockwise",
                                    detail: "Check the soundtrack again, for example after replacing the file.",
                                    showsTitle: true, action: unify.retrySoundtrack)
                    LuttyIconButton(title: "Remove Soundtrack", systemImage: "xmark",
                                    detail: "Remove the unavailable soundtrack from the reel.", showsTitle: true) {
                        unify.options.audio.soundtrack = nil
                    }
                }
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func secondsSlider(_ title: String, value: Double, range: ClosedRange<Double>, step: Double = 0.1,
                               help: String,
                               set: @escaping (Double) -> Void, reset isDefault: Bool,
                               onReset: @escaping () -> Void) -> some View {
        let bounded = min(max(value, range.lowerBound), range.upperBound)
        return VStack(alignment: .leading, spacing: 2) {
            let reading = step >= 1 ? UnifyFormat.duration(value) : UnifyFormat.seconds(value)
            LuttySliderHeader(title: title, value: reading)
            Slider(value: Binding(get: { bounded }, set: { set(($0 / step).rounded() * step) }), in: range) {
                Text(title)
            }
            .labelsHidden()
            .accessibilityValue(reading)
            .sliderReset(title, value: .constant(0), to: 0, isAtDefault: isDefault, onReset: onReset)
            .optionTooltip(title, detail: help)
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
                        RoundedRectangle(cornerRadius: 5).strokeBorder(Color.yellow, lineWidth: 1).allowsHitTesting(false)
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
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.yellow)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
