import LuttyCore
import SwiftUI

/// One-press Enhance among the preview's controls below the preview (`PreviewControls`), on every editing tab
/// (plan 90). The button runs the automatic corrections chosen in Settings › Editing › Enhance on the current file;
/// its arrow opens a popover that says what Enhance does and which corrections it runs, and shows each step's result
/// as a chip. A click on the button opens the results when the run ends; `E` runs it without opening anything, and
/// the button's icon turns the accent colour once a correction is on. It is a plain labelled button with no surface,
/// like the other controls in its row. See WorkspaceEnhance.swift and Plans/90-one-press-enhance.md.
struct EnhanceControl: View {
    @ObservedObject var workspace: Workspace
    /// Show the icon without the "Enhance" label, for a narrow column.
    var compact = false
    // Read here so the button and popover redraw when Settings changes the steps; WorkspaceEnhance reads the same
    // keys through EnhancePreferences.
    @AppStorage("LuttyEnhanceStepsStill") private var stillSteps: String?
    @AppStorage("LuttyEnhanceStepsVideo") private var videoSteps: String?
    /// The popover, and whether a click asked to see the results when the run ends. The app avoids `@State`, whose
    /// macro needs Xcode's plugins.
    @StateObject private var popover = EnhancePopoverState()

    var body: some View {
        let reason = workspace.enhanceUnavailableReason
        let running = workspace.enhanceRunningHere
        let engaged = workspace.enhanceChips.contains { $0.state == .applied || $0.state == .edited }
        HStack(spacing: 0) {
            Button {
                popover.showWhenDone = true
                workspace.enhanceCurrent()
            } label: {
                HStack(spacing: 4) {
                    if running && workspace.enhanceSpinner {
                        ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "wand.and.rays")
                            .foregroundStyle(engaged ? LuttyTheme.accent : LuttyTheme.primary)
                            .frame(width: 14)
                    }
                    if !compact { Text(running ? "Enhancing…" : "Enhance") }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LuttyTheme.primary)
                .padding(.leading, 5)
                .padding(.trailing, 1)
                .frame(height: TrayIconButton.rowSize.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(reason != nil || running)
            .opacity(reason != nil ? 0.45 : 1)
            .accessibilityLabel("Enhance")
            .accessibilityValue(running ? "Enhancing" : engaged ? "Corrections on" : "")
            .optionTooltip("Enhance", detail: reason ?? Self.summary, action: .enhance)
            Button {
                popover.shown.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 14, height: TrayIconButton.rowSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Enhance Results and Steps")
            .optionTooltip("Enhance Results and Steps",
                           detail: "See which corrections Enhance runs and what it changed on this file.")
            .popover(isPresented: $popover.shown, arrowEdge: .bottom) {
                EnhancePopover(workspace: workspace, stillSteps: stillSteps, videoSteps: videoSteps) {
                    popover.shown = false
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stage.enhance")
        .onChange(of: running) { was, now in
            guard was, !now, popover.showWhenDone else { return }
            popover.showWhenDone = false
            if !workspace.enhanceChips.isEmpty || workspace.enhanceNoticeText != nil { popover.shown = true }
        }
        .onChange(of: workspace.selection) { _, _ in popover.showWhenDone = false }
    }

    static let summary = "Runs automatic corrections on this file in one step. Choose them in Settings › Editing › "
        + "Enhance. Undo restores everything Enhance changed."
}

@MainActor private final class EnhancePopoverState: ObservableObject {
    @Published var shown = false
    var showWhenDone = false
}

/// What Enhance does, the corrections it runs on this kind of file, and its results for the current file.
private struct EnhancePopover: View {
    @ObservedObject var workspace: Workspace
    /// The saved choices, passed in so the popover redraws when Settings changes them.
    let stillSteps: String?
    let videoSteps: String?
    let close: () -> Void

    var body: some View {
        let reason = workspace.enhanceUnavailableReason
        let chips = workspace.enhanceChips
        let running = workspace.enhanceRunningHere
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enhance").font(LuttyTheme.bodyFont.weight(.semibold))
                note(EnhanceControl.summary)
            }
            if running {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    note("Enhancing…")
                }
            } else if let reason, workspace.selection != nil {
                note(reason)
            } else if let notice = workspace.enhanceNoticeText {
                note(notice)
            }
            if !chips.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    heading("This file")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 4)], alignment: .leading,
                              spacing: 4) {
                        ForEach(chips) { chip in
                            EnhanceChipView(chip: chip,
                                            toggle: { workspace.toggleEnhanceStep(chip.step) },
                                            open: {
                                                close()
                                                workspace.openEnhanceOwner(chip.step)
                                            })
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Enhance results")
                    note("Click a result to switch it off or on. Its arrow opens the control that owns it.")
                }
            }
            Divider()
            runs
            HStack {
                Button("Enhance Settings…") {
                    close()
                    workspace.openEnhanceSettings()
                }
                .buttonStyle(.link)
                Spacer()
                LuttyIconButton(title: chips.isEmpty ? "Enhance" : "Enhance Again", systemImage: "wand.and.rays",
                                shortcut: .enhance, prominent: true, showsTitle: true) {
                    workspace.enhanceCurrent()
                }
                .disabled(reason != nil || running)
            }
        }
        .padding(14)
        .frame(width: 330, alignment: .leading)
    }

    /// Which corrections run on the current kind of file, and which are off.
    private var runs: some View {
        let video = workspace.selection.map(GradeEngine.isVideo) ?? false
        let chosen = EnhancePreferences.steps(video: video, stored: video ? videoSteps : stillSteps)
        let off = EnhanceStep.offered(video: video).filter { !chosen.contains($0) }
        let kind = video ? "video" : "photos"
        return VStack(alignment: .leading, spacing: 4) {
            heading("Runs on \(kind)")
            note(chosen.isEmpty ? "Nothing. Choose corrections in Settings."
                 : chosen.map(\.barTitle).joined(separator: ", "))
            if !off.isEmpty { note("Off: " + off.map(\.barTitle).joined(separator: ", ")) }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings › Editing › Enhance: which automatic corrections Enhance runs, separately for photos and video. The
/// `E` key, the preview's Enhance button, Batch's Apply › Enhance and Enhance on Open all use these choices.
struct EnhanceSettings: View {
    @AppStorage("LuttyEnhanceStepsStill") private var stillSteps: String?
    @AppStorage("LuttyEnhanceStepsVideo") private var videoSteps: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enhance runs these automatic corrections in one step, from E or the Enhance button at the top right "
                 + "of the preview. Undo restores everything it changed.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            group("Photos", video: false)
            group("Video", video: true)
            LuttyIconButton(title: "Restore Defaults", systemImage: "arrow.counterclockwise",
                            detail: "Color for photos, and Color and Audio for video. Level & Frame is off.",
                            showsTitle: true) {
                stillSteps = nil
                videoSteps = nil
                EnhancePreferences.reset()
            }
            .disabled(stillSteps == nil && videoSteps == nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.enhance")
    }

    private func group(_ title: String, video: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(LuttyTheme.bodyFont.weight(.semibold)).accessibilityAddTraits(.isHeader)
            ForEach(EnhanceStep.offered(video: video), id: \.self) { step in
                VStack(alignment: .leading, spacing: 2) {
                    toggle(step, video: video)
                    Text(Self.detail(step, video: video))
                        .font(.system(size: 11))
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }
        }
    }

    static func detail(_ step: EnhanceStep, video: Bool) -> String {
        switch step {
        case .colour:
            "Turns on Source Auto for exposure, contrast and white balance. Skipped when you set tone or white "
                + "balance by hand."
        case .frame:
            video ? "Straightens a tilted horizon, cropping the edges the rotation leaves. Off by default."
                : "Straightens a tilted horizon and crops to improve the composition. Off by default."
        case .audio:
            "Normalizes loudness to the export target when it is more than 1 LU away."
        }
    }

    private func toggle(_ step: EnhanceStep, video: Bool) -> some View {
        let stored = video ? videoSteps : stillSteps
        let chosen = Set(EnhancePreferences.steps(video: video, stored: stored))
        return Toggle(step.barTitle, isOn: Binding(
            get: { chosen.contains(step) },
            set: { on in
                var next = chosen
                if on { next.insert(step) } else { next.remove(step) }
                let encoded = EnhancePreferences.encode(next)
                if video { videoSteps = encoded } else { stillSteps = encoded }
            }
        ))
        .toggleStyle(.checkbox)
        .accessibilityHint(Self.detail(step, video: video))
    }
}

/// One step's result: the body switches the step off or on, the arrow opens the control that owns it.
private struct EnhanceChipView: View {
    let chip: EnhanceChip
    let toggle: () -> Void
    let open: () -> Void

    private var title: String {
        switch chip.state {
        case .ok: "\(chip.step.barTitle) OK"
        case .off, .applied, .edited, .kept: chip.step.barTitle
        }
    }

    private var stateText: String {
        switch chip.state {
        case .applied: "Applied"
        case .ok: "Nothing to fix"
        case .off: "Off"
        case .edited: "Changed since Enhance"
        case .kept: "Not applied"
        }
    }

    private var toggleDetail: String {
        switch chip.state {
        case .applied:
            chip.step == .colour ? "Click to switch Auto off for this item. Enhance leaves it off from then on."
                : "Click to switch this correction off for this item. Enhance leaves it off until you switch it on."
        case .off: chip.step == .colour ? "Click to switch this correction on."
            : "Click to switch this correction on again for this item."
        case .ok: "The item already looked fine, so nothing changed. Click to open \(chip.step.barOwner)."
        case .edited: "You changed this setting since Enhance. Click to open \(chip.step.barOwner)."
        case .kept: "Your crop draft was kept. Apply or cancel it, then press Enhance again."
        }
    }

    var body: some View {
        let active = chip.state == .applied || chip.state == .edited
        HStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 5) {
                    Image(systemName: chip.step.barSymbol)
                        .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.secondary)
                    Text(title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if chip.state == .edited {
                        Image(systemName: "pencil").font(.system(size: 10)).foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .font(LuttyTheme.secondaryFont.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? LuttyTheme.primary : LuttyTheme.secondary)
                .padding(.leading, 8)
                .frame(maxWidth: .infinity, minHeight: 29, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(chip.step.barTitle), \(title)")
            .accessibilityValue(stateText)
            .accessibilityHint(toggleDetail)
            .accessibilityAddTraits(chip.state == .applied ? .isSelected : [])
            .optionTooltip("\(chip.step.barTitle) · \(stateText)", detail: tooltipDetail)
            Button(action: open) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 24, height: 29)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(chip.step.barOwner)")
            .optionTooltip("Open \(chip.step.barOwner)", detail: "Go to the control that owns this setting.")
        }
        .background { surface }
        .opacity(chip.state == .ok || chip.state == .kept ? 0.62 : 1)
    }

    private var tooltipDetail: String {
        chip.summary.isEmpty ? toggleDetail : chip.summary + "\n" + toggleDetail
    }

    /// Applied is filled, Off is an outline, OK and kept are dim.
    @ViewBuilder private var surface: some View {
        let shape = RoundedRectangle(cornerRadius: 8)
        switch chip.state {
        case .applied, .edited: LuttyTheme.optionSurface(selected: true)
        case .off: shape.strokeBorder(LuttyTheme.divider)
        case .ok, .kept: shape.fill(LuttyTheme.raised)
        }
    }
}
