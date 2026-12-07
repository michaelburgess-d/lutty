import LuttyCore
import SwiftUI

// Single-clip Moments timeline cutting (`media.moments`) is retired from `MediaPanel` (Plan 115 / `lutty-vid` boundary).
// Media keeps folder/clip-level discovery (`MomentHeatStripView`, `Sort: Score/Moments`, `Filter: Moments`, and
// `Library › Find Moments in Videos`); per-clip timeline actions remain on the Timeline (`MomentActionMenuItems`)
// and share the `Workspace` availability predicates below.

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

/// Shared menu items mounted in `TimelineEditor`'s Timeline Sections menu.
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
