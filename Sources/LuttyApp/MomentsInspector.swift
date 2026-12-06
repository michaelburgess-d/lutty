import LuttyCore
import SwiftUI

/// Media inspector disclosure (`media.moments`) for running Automatic Moments and reviewing,
/// keeping, dismissing, or cutting to the current video's resolved moments.
struct MomentsInspectorSection: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var moments: MomentsController

    private var currentVideo: URL? {
        guard let url = workspace.selection, GradeEngine.isVideo(url) else { return nil }
        return url
    }

    private var entries: [MomentsLaneEntry] {
        workspace.momentLaneEntries
    }

    private var detailText: String? {
        if moments.running {
            return "\(moments.completedCount)/\(moments.totalCount)"
        }
        guard currentVideo != nil else { return nil }
        // The generator's committed summary (`"2 moments"`) once moments are kept; until then the
        // visible suggestion count, so an analysed-but-unkept clip still reads as non-empty.
        if let summary = workspace.headerSummary(for: .moments) { return summary }
        let count = entries.filter(\.isVisible).count
        return count > 0 ? "\(count)" : nil
    }

    var body: some View {
        LuttyDisclosure("Moments", id: "media.moments", systemImage: "sparkles",
                        detail: detailText, busy: moments.running) {
            if workspace.selection != nil && currentVideo == nil {
                Text("Moments apply to video clips")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    findMomentsControl

                    if moments.running {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(moments.paused
                                 ? "Paused while playing or exporting"
                                 : "Analysing \(moments.completedCount) of \(moments.totalCount)…")
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Button("Cancel") { moments.cancelAnalysis() }
                                .font(LuttyTheme.secondaryFont.weight(.medium))
                        }
                    }

                    if let currentVideo {
                        let visibleEntries = entries.filter(\.isVisible)
                        if visibleEntries.isEmpty {
                            Text(moments.analyzed.contains(currentVideo)
                                 ? "No moments found in this clip. Press M during playback to mark one by hand."
                                 : "Run Find Moments to scan this clip, or press M during playback to add one by hand.")
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(visibleEntries) { entry in
                                    MomentInspectorRow(
                                        entry: entry,
                                        selected: workspace.selectedMomentID == entry.id,
                                        onSelect: {
                                            workspace.selectMoment(entry.id)
                                            if let time = entry.navigationTime {
                                                workspace.scrub(to: time, precise: true)
                                            }
                                        },
                                        onKeep: entry.state == .suggested ? { workspace.keepMoment(entry.id) } : nil,
                                        onDismiss: { workspace.dismissMoment(entry.id) }
                                    )
                                }
                            }

                            HStack(spacing: 6) {
                                let keepOnlyAvailability = workspace.keepOnlyMomentsAvailability
                                LuttyIconButton(
                                    title: "Keep Only Moments",
                                    systemImage: "scissors",
                                    detail: keepOnlyAvailability.disabledReason
                                        ?? "Cut this clip down to its kept moments, or all suggestions when none are kept.",
                                    shortcut: .keepOnlyMoments,
                                    showsTitle: true
                                ) {
                                    workspace.keepOnlyMoments()
                                }
                                .disabled(keepOnlyAvailability.isDisabled)

                                if moments.hasSuggestions(for: currentVideo) {
                                    Button("Clear Suggested Moments") {
                                        workspace.clearMomentSuggestionsForCurrent()
                                    }
                                    .font(LuttyTheme.secondaryFont.weight(.medium))
                                }
                            }
                        }
                    } else {
                        Text("Select a video clip to inspect its moments, or choose a scope from the Find Moments menu.")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .paletteTarget(.mediaMoments)
    }

    private var findMomentsControl: some View {
        let findAvailability = workspace.findMomentsAvailability
        let selectedVideos = workspace.visibleMedia.filter { workspace.batchSelection.contains($0) && GradeEngine.isVideo($0) }
        let shownVideos = workspace.visibleMedia.filter(GradeEngine.isVideo)
        let selectedTitle = selectedVideos.isEmpty
            ? "Find Moments in Selected Videos (no videos selected)"
            : "Find Moments in \(selectedVideos.count) Selected \(selectedVideos.count == 1 ? "Video" : "Videos")"
        let shownTitle = shownVideos.isEmpty
            ? "Find Moments in Shown Videos (no videos shown)"
            : "Find Moments in \(shownVideos.count) Shown \(shownVideos.count == 1 ? "Video" : "Videos")"

        return Menu {
            Button(findAvailability.inlineLabel("Find Moments in This Clip")) {
                workspace.findMomentsForCurrent()
            }
            .disabled(findAvailability.isDisabled)
            Divider()
            Button(selectedTitle) {
                workspace.moments.findMoments(for: selectedVideos)
            }
            .disabled(selectedVideos.isEmpty || moments.running)
            Button(shownTitle) {
                workspace.moments.findMoments(for: shownVideos)
            }
            .disabled(shownVideos.isEmpty || moments.running)
        } label: {
            Label("Find Moments", systemImage: "sparkles")
                .font(LuttyTheme.secondaryFont.weight(.medium))
        } primaryAction: {
            if !findAvailability.isDisabled {
                workspace.findMomentsForCurrent()
            }
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(moments.running || (findAvailability.isDisabled && selectedVideos.isEmpty && shownVideos.isEmpty))
        .accessibilityLabel("Find Moments")
        .optionTooltip(
            "Find Moments",
            detail: findAvailability.disabledReason
                ?? "Analyse sound and motion to suggest moments for the current video, or open the menu to scan selected or shown videos.",
            action: .findMoments
        )
    }
}

private struct MomentInspectorRow: View {
    let entry: MomentsLaneEntry
    let selected: Bool
    let onSelect: () -> Void
    let onKeep: (() -> Void)?
    let onDismiss: () -> Void

    private var durationText: String? {
        guard let span = entry.span else { return nil }
        let seconds = max(0, span.upperBound - span.lowerBound)
        return String(format: "%.1fs", seconds)
    }

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            Button(action: onSelect) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Image(systemName: entry.origin == .user
                              ? "flag.fill"
                              : (entry.state == .kept ? "diamond.fill" : "diamond"))
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(entry.state == .kept ? LuttyTheme.accent : LuttyTheme.secondary)
                        Text(entry.rangeText)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                        if let durationText {
                            Text(durationText)
                                .font(.system(size: 10))
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        Spacer(minLength: 0)
                        if let score = entry.score {
                            Text(score.formatted(.number.precision(.fractionLength(2))))
                                .font(.system(size: 10, weight: .medium))
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                    }
                    if !entry.reasons.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(entry.reasons.prefix(4), id: \.self) { reason in
                                Text(reason.rawValue)
                                    .font(.system(size: 9, weight: .medium))
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.white.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let onKeep {
                Button(action: onKeep) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .background { LuttyTheme.optionSurface(selected: false) }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep Moment")
                .optionTooltip("Keep Moment", detail: "Commit this suggested moment to the clip.")
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .background { LuttyTheme.optionSurface(selected: false) }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss Moment")
            .optionTooltip("Dismiss Moment", detail: "Hide this moment so future analysis does not suggest it again.")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background { LuttyTheme.optionSurface(selected: selected) }
    }
}

/// Compact 3 pt horizontal heat strip drawn at the bottom of analyzed video thumbnails.
struct MomentHeatStripView: View {
    let bins: [Float]

    var body: some View {
        if !bins.isEmpty {
            Canvas { context, size in
                let count = bins.count
                guard count > 0, size.width > 0, size.height > 0 else { return }
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black.opacity(0.45)))
                let step = size.width / CGFloat(count)
                for index in 0..<count {
                    let raw = bins[index]
                    let score = raw.isFinite ? Double(min(1, max(0, raw))) : 0
                    guard score > 0.05 else { continue }
                    let rect = CGRect(
                        x: CGFloat(index) * step,
                        y: 0,
                        width: max(1, step + 0.25),
                        height: size.height
                    )
                    let opacity = 0.18 + 0.82 * score
                    context.fill(Path(rect), with: .color(LuttyTheme.accent.opacity(opacity)))
                }
            }
            .frame(height: 3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Transport Moments menu button (`TransportView` / `WorkspaceTray`).
struct TransportMomentsMenu: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var moments: MomentsController

    init(workspace: Workspace) {
        self.workspace = workspace
        _moments = ObservedObject(wrappedValue: workspace.moments)
    }

    var body: some View {
        LuttyIconMenu(
            title: moments.playMomentsOnly ? "Moments · Playing Moments Only" : "Moments",
            systemImage: moments.playMomentsOnly ? "sparkles.rectangle.stack.fill" : "sparkles"
        ) {
            MomentActionMenuItems(workspace: workspace, moments: moments)
        }
        .accessibilityLabel("Moments")
        .optionTooltip("Moments",
                       detail: "Find moments, play only moment ranges, or cut the clip down to moments.",
                       action: .findMoments)
    }
}

/// Shared menu items mounted in `TransportMomentsMenu` and `TimelineEditor`'s Timeline Sections menu.
/// Every item's enabled state and its reason come from the one `ActionAvailability` per action
/// (`UX-010`): the reason rides in the item's help tag and, for Keep Only, inline in parentheses.
/// When one cause — no moments yet — blocks the playback group, a single unselectable header
/// line says so once instead of leaving three unexplained disabled items.
struct MomentActionMenuItems: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var moments: MomentsController

    var body: some View {
        let findAvailability = workspace.findMomentsAvailability
        Button("Find Moments") { workspace.findMomentsForCurrent() }
            .disabled(findAvailability.isDisabled)
            .help(findAvailability.menuHelpTag ?? "")
        let addAvailability = workspace.addMomentAvailability
        Button("Add Moment at Playhead") { workspace.addMoment(at: workspace.playhead) }
            .disabled(addAvailability.isDisabled)
            .help(addAvailability.menuHelpTag ?? "")
        Divider()
        if workspace.isVideo, !workspace.hasVisibleMoments {
            Text(ActionAvailability.groupHeader(
                state: "No moments yet",
                guidance: "Find Moments analyses sound and motion"
            ))
        }
        let playAvailability = workspace.playMomentsOnlyAvailability
        Button {
            workspace.togglePlayMomentsOnly()
        } label: {
            if moments.playMomentsOnly {
                Label("Play Moments Only", systemImage: "checkmark")
            } else {
                Text("Play Moments Only")
            }
        }
        .disabled(playAvailability.isDisabled)
        .help(playAvailability.menuHelpTag ?? "")
        let keepOnlyAvailability = workspace.keepOnlyMomentsAvailability
        Button(keepOnlyAvailability.inlineLabel(
            "Keep Only Moments",
            shortReason: workspace.isVideo ? "no moments yet" : nil
        )) {
            workspace.keepOnlyMoments()
        }
        .disabled(keepOnlyAvailability.isDisabled)
        .help(keepOnlyAvailability.menuHelpTag ?? "")
        Divider()
        let clearAvailability = workspace.clearMomentSuggestionsAvailability
        Button("Clear Suggested Moments") { workspace.clearMomentSuggestionsForCurrent() }
            .disabled(clearAvailability.isDisabled)
            .help(clearAvailability.menuHelpTag ?? "")
    }
}

/// The Moments actions' one availability predicate each (`UX-010`, `UXP-9`), shared by the
/// inspector buttons above and `MomentActionMenuItems` so enabled state, tooltip, inline
/// parenthetical and menu help tag can never disagree.
@MainActor
extension Workspace {
    var findMomentsAvailability: ActionAvailability {
        .firstBlocker([
            .when(isVideo, item: "Find Moments", requirement: "select a video first"),
            .when(!moments.running, item: "Find Moments", requirement: "wait for analysis to finish"),
        ])
    }

    var findMomentsInFolderAvailability: ActionAvailability {
        .firstBlocker([
            .when(!momentFolderTargets.isEmpty, item: "Find in Folder", requirement: "open a folder with videos first"),
            .when(!moments.running, item: "Find in Folder", requirement: "wait for analysis to finish"),
        ])
    }

    /// Point-of-action target line for Find in Folder (`UX-007`), matching `momentFolderTargets`'
    /// own preference for the selected videos.
    var findMomentsInFolderDetail: String {
        let targets = momentFolderTargets
        let selected = !batchSelection.isEmpty && targets.allSatisfy { batchSelection.contains($0) }
        return FileScopeLabel.actionTargetLabel(
            verb: "Find moments across",
            count: targets.count,
            singular: "video",
            plural: "videos",
            qualifier: selected ? "selected" : nil
        ) + "."
    }

    var addMomentAvailability: ActionAvailability {
        .when(canAddMoment, item: "Add Moment at Playhead",
              requirement: "play a video with the playhead inside a shot first")
    }

    var playMomentsOnlyAvailability: ActionAvailability {
        .when(hasMomentLane || moments.playMomentsOnly,
              item: "Play Moments Only", requirement: "find or add moments first")
    }

    var keepOnlyMomentsAvailability: ActionAvailability {
        .firstBlocker([
            .when(isVideo, item: "Keep Only Moments", requirement: "select a video first"),
            .when(canKeepOnlyMoments, item: "Keep Only Moments",
                  requirement: "no moments yet — run Find Moments first"),
        ])
    }

    var clearMomentSuggestionsAvailability: ActionAvailability {
        let hasSuggestions = selection.map { moments.hasSuggestions(for: $0) } ?? false
        return .when(hasSuggestions, item: "Clear Suggested Moments",
                     requirement: "no suggested moments to clear")
    }
}
