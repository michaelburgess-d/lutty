import AppKit
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

// MARK: - Candidate Review Tray (Replaces MediaSelector While Find Frames Is Open)

@MainActor
struct FrameFinderCandidateTray: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var controller: FrameFinderController
    let height: CGFloat
    let columnHeight: CGFloat
    let maximumGridHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            trayHeaderBar
            if let prompt = controller.regeneratePrompt {
                regenerateConfirmationBar(prompt)
            }
            if controller.reviewItems.isEmpty {
                emptyTrayBody
            } else if controller.trayMode == .contactSheet {
                contactSheetBody
            } else {
                stripBody
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(LuttyTheme.rail)
        .overlay(alignment: .top) {
            LuttyDivider().allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Candidate frames")
        .accessibilityIdentifier("lutty.frameFinder.candidateTray")
    }

    // MARK: - Header Controls

    private var trayHeaderBar: some View {
        let total = controller.reviewItems.count
        let included = controller.uniqueIncludedCount
        let hasInspected = controller.inspectedItem != nil

        return HStack(spacing: 6) {
            HStack(spacing: 6) {
                if controller.planning {
                    ProgressView().controlSize(.small)
                }
                Text(
                    controller.planning
                        ? "Planning frames…"
                        : "\(included) of \(total) \(total == 1 ? "frame" : "frames") included"
                )
                .font(LuttyTheme.captionFont.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
            }

            if total > 0 {
                Button("All") {
                    controller.selectAllCandidates()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Include All", detail: "Check all candidate frames for export.")

                Button("None") {
                    controller.selectNoCandidates()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Include None", detail: "Uncheck all candidate frames.")

                if total > 1 {
                    Button("Keep 1/Row") {
                        controller.keepOnePerRow()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .accessibilityIdentifier("lutty.frameFinder.keepOnePerRow")
                    .optionTooltip("Keep One per Row", detail: "Keep one pinned, inspected, highest-scored, or centre frame per cue or target.")
                }
            }

            Spacer(minLength: 4)

            if hasInspected {
                HStack(spacing: 4) {
                    Button("−1f") {
                        controller.stepInspectedFrame(by: -1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Previous Frame", detail: "Step backward by one real video frame to fine-tune the playhead.")

                    Button("+1f") {
                        controller.stepInspectedFrame(by: 1)
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Next Frame", detail: "Step forward by one real video frame to fine-tune the playhead.")

                    Button("Replace with Playhead") {
                        controller.replaceInspectedWithPlayhead()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .accessibilityIdentifier("lutty.frameFinder.replaceWithPlayhead")
                    .optionTooltip("Replace with Playhead", detail: "Replace the inspected tile with the exact frame currently shown at the playhead and pin it.")
                }
            }

            Button("+ Moment") {
                controller.addMomentAtPlayhead()
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .disabled(!workspace.canAddMoment)
            .optionTooltip("Add Moment", detail: "Persist an undoable Moment at the current playhead (M).")

            Button("Regenerate") {
                controller.requestRegeneratePlan()
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .disabled(controller.planning)
            .optionTooltip("Regenerate Candidates", detail: "Recompute candidates for the current target and window; asks before replacing reviewed picks.")

            LuttySegments(
                title: "Candidate view mode",
                selection: $controller.trayMode,
                choices: FrameCandidateTrayMode.allCases.map { LuttyChoice($0, $0.title) },
                showsTitle: true,
                detail: { mode in
                    switch mode {
                    case .strip: "Show candidate frames in a single compact filmstrip."
                    case .contactSheet: "Expand into a multi-row contact sheet grouped by cue or target."
                    }
                }
            )
            .frame(width: 176)
        }
        .padding(.horizontal, WorkspaceTray.sharedLeadingInset)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.chrome)
    }

    private func regenerateConfirmationBar(_ prompt: FrameRegeneratePrompt) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.warning)
                .accessibilityHidden(true)
            Text("This row has \(prompt.reviewedCount) reviewed \(prompt.reviewedCount == 1 ? "pick" : "picks"). Keep pinned picks or replace all?")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if prompt.pinnedCount > 0 {
                Button("Keep Pinned (\(prompt.pinnedCount))") {
                    controller.confirmRegenerate(keepPinned: true)
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Keep Pinned Picks", detail: "Regenerate unpinned candidates while keeping pinned frames.")
            }
            Button("Replace All") {
                controller.confirmRegenerate(keepPinned: false)
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .optionTooltip("Replace All", detail: "Discard reviewed changes and regenerate all candidates.")
            Button("Cancel") {
                controller.cancelRegeneratePrompt()
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .optionTooltip("Cancel", detail: "Keep the current reviewed candidates.")
        }
        .padding(.horizontal, WorkspaceTray.sharedLeadingInset)
        .padding(.vertical, 5)
        .background(LuttyTheme.surface)
    }

    // MARK: - Empty State

    private var emptyTrayBody: some View {
        let message: String = if controller.planning {
            "Planning candidate frames…"
        } else if let error = controller.planError {
            error
        } else {
            switch controller.locateMode {
            case .subtitles:
                "Choose a subtitle track or drop an SRT/VTT file, then select one or more cues."
            case .time:
                "Enter a timestamp or time range in the inspector to preview candidate frames."
            case .moments:
                "Add or select a Moment in the inspector to preview candidate frames."
            }
        }
        return HStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(LuttyTheme.iconMediumFont)
                .foregroundStyle(LuttyTheme.muted)
                .accessibilityHidden(true)
            Text(message)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 16)
    }

    // MARK: - Strip View

    private var stripBody: some View {
        let tileHeight = max(76, min(140, height - 46))
        let thumbHeight = max(44, tileHeight - 38)
        let thumbWidth = min(196, max(124, thumbHeight * 1.65))

        return ScrollView(.horizontal, showsIndicators: true) {
            LazyHStack(alignment: .top, spacing: 8) {
                ForEach(controller.reviewItems) { item in
                    FrameFinderCandidateTile(
                        item: item,
                        targetLabel: targetLabel(for: item),
                        thumbnail: controller.previewImages[item.id],
                        isLoading: controller.loadingPreviewIDs.contains(item.id),
                        isInspected: controller.inspectedPickID == item.id,
                        showDualClock: controller.renderMode == .edited && controller.hasTimelineEdits,
                        thumbnailSize: CGSize(width: thumbWidth, height: thumbHeight),
                        onInspect: { controller.inspectCandidate(item.id) },
                        onToggleInclude: { controller.toggleInclude(item.id) },
                        onTogglePin: { controller.togglePin(item.id) }
                    )
                }
            }
            .padding(.horizontal, WorkspaceTray.sharedLeadingInset)
            .padding(.vertical, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: - Expanded Contact Sheet View (One Row per Cue / Target)

    private var contactSheetBody: some View {
        let groups = controller.candidateRowGroups
        let thumbSize = CGSize(width: 152, height: 86)

        return ScrollView(.vertical, showsIndicators: true) {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(group.title)
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(group.timeSummary)
                                .font(LuttyTheme.microFont.monospaced())
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.secondary)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            let rowIncluded = group.items.count(where: \.included)
                            Text("\(rowIncluded)/\(group.items.count) kept")
                                .font(LuttyTheme.microFont.monospaced())
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.muted)
                        }

                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 8) {
                                ForEach(group.items) { item in
                                    FrameFinderCandidateTile(
                                        item: item,
                                        targetLabel: group.title,
                                        thumbnail: controller.previewImages[item.id],
                                        isLoading: controller.loadingPreviewIDs.contains(item.id),
                                        isInspected: controller.inspectedPickID == item.id,
                                        showDualClock: controller.renderMode == .edited && controller.hasTimelineEdits,
                                        thumbnailSize: thumbSize,
                                        onInspect: { controller.inspectCandidate(item.id) },
                                        onToggleInclude: { controller.toggleInclude(item.id) },
                                        onTogglePin: { controller.togglePin(item.id) }
                                    )
                                }
                            }
                        }
                    }
                    .padding(8)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.panel)
                    }
                }
            }
            .padding(.horizontal, WorkspaceTray.sharedLeadingInset)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func targetLabel(for item: FrameReviewItem) -> String {
        guard let targets = controller.currentPlan?.targets,
              let groupIndex = item.pick.groups.first,
              targets.indices.contains(groupIndex) else {
            return "Frame #\(item.id)"
        }
        return targets[groupIndex].label?.isEmpty == false ? targets[groupIndex].label! : "Target \(groupIndex + 1)"
    }
}

// MARK: - Candidate Frame Tile

@MainActor
private struct FrameFinderCandidateTile: View {
    let item: FrameReviewItem
    let targetLabel: String
    let thumbnail: NSImage?
    let isLoading: Bool
    let isInspected: Bool
    let showDualClock: Bool
    let thumbnailSize: CGSize
    let onInspect: () -> Void
    let onToggleInclude: () -> Void
    let onTogglePin: () -> Void

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let primaryTime = FrameSearch.timecode(item.pick.time)
        let sourceTime = FrameSearch.timecode(item.pick.source)
        let emphasise = differentiateWithoutColor || contrast == .increased
        let voiceOverDescription: String = {
            var parts = [targetLabel, "at \(primaryTime)"]
            if showDualClock && abs(item.pick.time - item.pick.source) > 0.005 {
                parts.append("source \(sourceTime)")
            }
            if let score = item.pick.score {
                parts.append(String(format: "score %.0f percent", score * 100))
            }
            if !item.pick.reasons.isEmpty {
                parts.append(item.pick.reasons.joined(separator: ", "))
            }
            parts.append(item.included ? "Included" : "Excluded")
            if item.pinned { parts.append("Pinned") }
            if item.manuallyReplaced { parts.append("Replaced from playhead") }
            return parts.joined(separator: ", ")
        }()

        VStack(alignment: .leading, spacing: 4) {
            // Thumbnail area — click inspects in Viewer
            Button(action: onInspect) {
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(LuttyTheme.canvas)
                        .frame(width: thumbnailSize.width, height: thumbnailSize.height)

                    if let thumbnail {
                        Image(nsImage: thumbnail)
                            .resizable()
                            .scaledToFit()
                            .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius))
                    } else if isLoading {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                    } else {
                        Image(systemName: "film")
                            .font(LuttyTheme.iconMediumFont)
                            .foregroundStyle(LuttyTheme.muted)
                            .frame(width: thumbnailSize.width, height: thumbnailSize.height)
                    }

                    // Top badges: score + manual/pinned indicator
                    HStack(spacing: 4) {
                        if let score = item.pick.score {
                            Text(String(format: "%.0f%%", min(1, max(0, score)) * 100))
                                .font(LuttyTheme.microFont.monospaced().weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(LuttyTheme.primary)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background {
                                    RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                        .fill(LuttyTheme.canvas.opacity(0.82))
                                }
                        }
                        if item.manuallyReplaced {
                            Text("Edited")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.warning)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background {
                                    RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                        .fill(LuttyTheme.canvas.opacity(0.82))
                                }
                        }
                        Spacer(minLength: 0)
                        if isInspected {
                            Text("Viewing")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.accentInk)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background {
                                    RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                        .fill(LuttyTheme.accent)
                                }
                        }
                    }
                    .padding(4)
                }
                .opacity(item.included ? 1.0 : 0.48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
            .accessibilityLabel(voiceOverDescription)
            .accessibilityAddTraits(isInspected ? .isSelected : [])
            .accessibilityAction(named: item.included ? "Exclude frame" : "Include frame") {
                onToggleInclude()
            }
            .accessibilityAction(named: item.pinned ? "Unpin frame" : "Pin frame") {
                onTogglePin()
            }
            .optionTooltip(
                primaryTime,
                detail: item.pick.reasons.isEmpty
                    ? "Click to inspect in preview."
                    : "Click to inspect · \(item.pick.reasons.joined(separator: ", "))"
            )

            // Footer row: include checkbox, timecode, pin toggle
            HStack(spacing: 4) {
                Button(action: onToggleInclude) {
                    HStack(spacing: 3) {
                        Image(systemName: item.included ? "checkmark.square.fill" : "square")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .foregroundStyle(item.included ? LuttyTheme.accent : LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text(primaryTime)
                            .font(LuttyTheme.microFont.monospaced().weight(isInspected ? .semibold : .regular))
                            .monospacedDigit()
                            .foregroundStyle(item.included ? LuttyTheme.primary : LuttyTheme.muted)
                            .lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .accessibilityLabel(item.included ? "Exclude frame \(primaryTime)" : "Include frame \(primaryTime)")
                .optionTooltip("Include in Export", detail: item.included ? "Uncheck to exclude this frame from export." : "Check to include this frame in export.")

                Spacer(minLength: 2)

                Button(action: onTogglePin) {
                    HStack(spacing: 2) {
                        Image(systemName: item.pinned ? "pin.fill" : "pin")
                            .font(LuttyTheme.microFont)
                            .accessibilityHidden(true)
                        Text(item.pinned ? "Pinned" : "Pin")
                            .font(LuttyTheme.microFont)
                    }
                    .foregroundStyle(item.pinned ? LuttyTheme.accent : LuttyTheme.secondary)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background {
                        if item.pinned {
                            RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius)
                                .fill(LuttyTheme.accent.opacity(0.14))
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled(!NSApp.isFullKeyboardAccessEnabled)
                .accessibilityLabel(item.pinned ? "Unpin frame \(primaryTime)" : "Pin frame \(primaryTime)")
                .optionTooltip("Pin Pick", detail: "Keep this pick when regenerating the row.")
            }
            .frame(width: thumbnailSize.width)

            if showDualClock && abs(item.pick.time - item.pick.source) > 0.005 {
                Text("Src \(sourceTime)")
                    .font(LuttyTheme.microFont.monospaced())
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.muted)
                    .lineLimit(1)
                    .frame(width: thumbnailSize.width, alignment: .leading)
            }
        }
        .padding(5)
        .background {
            let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
            ZStack {
                shape.fill(isInspected ? LuttyTheme.elevated : (hover.isHovered ? LuttyTheme.elevated.opacity(0.75) : LuttyTheme.surface))
                if isInspected {
                    shape.strokeBorder(emphasise ? LuttyTheme.primary : LuttyTheme.accent, lineWidth: emphasise ? 2 : 1.5)
                } else if emphasise {
                    shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
                }
            }
        }
        .onHover { hover.isHovered = $0 }
    }
}
