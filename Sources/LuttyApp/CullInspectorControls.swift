import LuttyCore
import SwiftUI

/// Browse | Cull at the top of the Media inspector (plan 51). ⌥C does the same.
struct CullModeSwitch: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController

    var body: some View {
        Picker("Media mode", selection: Binding(get: { cull.isCullMode }, set: { workspace.setCullMode($0) })) {
            Text("Browse").tag(false)
            Text("Cull").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: .infinity)
        .accessibilityLabel("Media mode")
        .accessibilityValue(cull.isCullMode ? "Cull" : "Browse")
        .optionTooltip("Cull Mode", detail: "Review, group bursts, and pick your best shots with P and X.",
                       action: .toggleCullMode)
        .accessibilityIdentifier("lutty.media.mode")
    }
}

/// Cull mode's inspector section: progress, filter, burst grouping, the undoable bulk actions and the hand-offs to
/// Batch and Export. Laid out for the narrowest inspector (340 pt): rows wrap rather than truncate.
struct CullInspectorControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController

    var body: some View {
        header
        filterPills
        LuttyFormRow("Grouping") {
            Picker("Burst grouping sensitivity", selection: $cull.sensitivity) {
                ForEach(CullSensitivity.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("Burst grouping sensitivity")
            .optionTooltip("Burst Sensitivity", detail: "Adjust how tightly near-duplicate shots are grouped.")
        }
        Toggle("Group Bursts", isOn: $cull.stacksEnabled)
            .accessibilityLabel("Group burst stacks")
            .optionTooltip("Group Bursts", detail: "Stack near-duplicate shots and surface the best frame.",
                           action: .toggleGroupStacks)
        quickActions
        Toggle("Auto-Advance on P, X and U", isOn: $cull.autoAdvance)
            .accessibilityLabel("Auto-advance after marking")
            .optionTooltip("Auto-Advance", detail: "Step to the next item immediately after pressing P or X.")
        Toggle("Show Eye Loupe", isOn: $cull.showFaceLoupe)
            .accessibilityLabel("Face and eye loupe")
            .optionTooltip("Eye Loupe", detail: "Inspect faces at 100% to check eye focus and blinks. It also opens "
                           + "on its own when eyes look closed or a face looks soft.", action: .toggleFaceLoupe)
        Toggle("Show Quality Overlay", isOn: $cull.showOverlay)
            .accessibilityLabel("Cull quality overlay")
            .optionTooltip("Toggle Quality Overlay", detail: "Score, best-in-group rank and issues over the preview. "
                           + "It never changes what exports.", action: .toggleCullOverlay)
        footer
    }

    // MARK: Header

    private var header: some View {
        let summary = cull.summary
        let failed = summary.failedURLs
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                if cull.progress.running && !cull.progress.paused {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Text(cull.statusLine)
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                LuttyIconButton(title: cull.progress.running ? "Stop Analysis" : "Analyze Again",
                                systemImage: cull.progress.running ? "stop.circle" : "arrow.clockwise",
                                detail: cull.progress.running ? "Stop scoring. Results so far are kept."
                                    : "Score files that are new or failed. Cached results are reused.") {
                    if cull.progress.running { cull.cancelAnalysis() } else { cull.startAnalysis(retryFailed: true) }
                }
                .disabled(workspace.media.isEmpty)
            }
            if cull.progress.running, cull.progress.total > 0 {
                ProgressView(value: Double(cull.progress.completed), total: Double(cull.progress.total))
                    .controlSize(.small)
                    .accessibilityLabel("Cull analysis progress")
            }
            Text("\(summary.picks) Picks · \(summary.rejects) Rejects · \(summary.unreviewed) Unreviewed")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            if !failed.isEmpty {
                Label("\(failed.count) file\(failed.count == 1 ? "" : "s") couldn't be analyzed",
                      systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(.orange)
                    .help(failed.prefix(8).map(\.lastPathComponent).joined(separator: "\n")
                          + (failed.count > 8 ? "\n…" : ""))
            }
            if !CullScoring.isAestheticsAvailable {
                Label("Technical quality only", systemImage: "info.circle")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Technical Quality", detail: "Aesthetics and utility detection require macOS 15 or later")
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull status")
    }

    // MARK: Filter

    private var filterPills: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], alignment: .leading, spacing: 6) {
            ForEach(CullFilter.allCases, id: \.self) { choice in
                let selected = cull.filter == choice
                Button { cull.filter = choice } label: {
                    Text(choice.title)
                        .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.primary)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 26)
                        .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .optionTooltip("Filter Cull Results", detail: Self.filterDetail(choice))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Cull filter")
        .accessibilityValue(cull.filter.title)
    }

    private static func filterDetail(_ filter: CullFilter) -> String {
        switch filter {
        case .all: "Show every file."
        case .unreviewed: "Show files with no mark."
        case .picks: "Show files marked Pick."
        case .rejects: "Show files marked Reject."
        case .best: "Show the top-ranked shot of each burst."
        case .issues: "Show files with a detected issue or that couldn't be analyzed."
        }
    }

    // MARK: Quick actions

    @ViewBuilder private var quickActions: some View {
        let noGroups = cull.groups.isEmpty
        VStack(alignment: .leading, spacing: 6) {
            LuttyIconButton(title: "Auto-Pick Best in Groups", systemImage: "star",
                            detail: "Marks the top-ranked shot in each burst as Pick and others as Reject. Files you "
                                + "already marked keep their mark. Undoable.",
                            showsTitle: true, action: workspace.cullAutoPick)
                .disabled(noGroups)
                .accessibilityLabel("Auto-pick best in groups")
            if noGroups && !cull.progress.running {
                Text("No burst groups detected")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            }
            rejectMenu
        }
    }

    private var rejectMenu: some View {
        let utility = CullScoring.isAestheticsAvailable
        let primary: Set<CullIssue> = utility ? [.blurry, .utility] : [.blurry]
        let title = utility ? "Reject Blurry & Utility" : "Reject Blurry"
        let flagged = cull.flaggedCount > 0
        return Menu {
            Button(utility ? "Blurry & Utility" : "Blurry") { workspace.cullRejectFlagged(primary, label: title) }
            if utility {
                Button("Blurry Only") { workspace.cullRejectFlagged([.blurry], label: "Reject Blurry") }
                Button("Utility Only") { workspace.cullRejectFlagged([.utility], label: "Reject Utility") }
            }
            Button("Eyes Closed") { workspace.cullRejectFlagged([.eyesClosed], label: "Reject Eyes Closed") }
            Button("Exposure Problems") {
                workspace.cullRejectFlagged([.overexposed, .underexposed], label: "Reject Exposure Problems")
            }
        } label: {
            Label(title, systemImage: "xmark")
                .font(LuttyTheme.secondaryFont.weight(.medium))
        } primaryAction: {
            workspace.cullRejectFlagged(primary, label: title)
        }
        .menuStyle(.button)
        .fixedSize()
        .disabled(!flagged)
        .accessibilityLabel("Reject flagged media")
        .optionTooltip("Reject Flagged", detail: "Marks unmarked shots with detected technical issues as Reject. "
                       + "Eyes Closed and exposure are in the menu. Undoable.")
    }

    // MARK: Footer

    private var footer: some View {
        let picks = cull.summary.picks
        let countValue = "\(picks) pick\(picks == 1 ? "" : "s")"
        return VStack(alignment: .leading, spacing: 6) {
            LuttyIconButton(title: "Select \(picks) Pick\(picks == 1 ? "" : "s") for Batch", systemImage: "flag.fill",
                            detail: "Open Batch with all picked items selected.", showsTitle: true,
                            action: workspace.selectPicksForBatch)
                .disabled(picks == 0)
                .accessibilityLabel("Select picks for batch")
                .accessibilityValue(countValue)
            LuttyIconButton(title: "Export \(picks) Pick\(picks == 1 ? "" : "s")…", systemImage: "square.and.arrow.up",
                            detail: "Open Export with Picked Media as its scope.", showsTitle: true,
                            action: workspace.exportPicks)
                .disabled(picks == 0)
                .accessibilityLabel("Export picks")
                .accessibilityValue(countValue)
        }
    }
}
