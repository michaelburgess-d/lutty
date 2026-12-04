import LuttyCore
import SwiftUI

/// The one-press Enhance row at the top of the Media, Styles, Picture and Audio inspectors. The same component in
/// each, so it is always in the same place. See WorkspaceEnhance.swift and Plans/90-one-press-enhance.md.
struct EnhanceBar: View {
    @ObservedObject var workspace: Workspace
    // Read here so the menu's ticks redraw; WorkspaceEnhance reads the same keys through EnhancePreferences.
    @AppStorage("LuttyEnhanceStepsStill") private var stillSteps: String?
    @AppStorage("LuttyEnhanceStepsVideo") private var videoSteps: String?

    var body: some View {
        let reason = workspace.enhanceUnavailableReason
        let chips = workspace.enhanceChips
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                LuttyIconButton(title: "Enhance", systemImage: "wand.and.rays",
                                detail: reason ?? "Run the ticked automatic corrections on this item. "
                                    + "Undo restores everything Enhance changed.",
                                shortcut: .enhance, showsTitle: true) {
                    workspace.enhanceCurrent()
                }
                .disabled(reason != nil)
                LuttyIconMenu(title: "Enhance Steps", systemImage: "chevron.down",
                              detail: "Choose which corrections Enhance runs, separately for photos and video.") {
                    Section("Photos") {
                        ForEach(EnhanceStep.offered(video: false), id: \.self) { stepToggle($0, video: false) }
                    }
                    Section("Video") {
                        ForEach(EnhanceStep.offered(video: true), id: \.self) { stepToggle($0, video: true) }
                    }
                }
                if workspace.enhanceRunningHere, workspace.enhanceSpinner {
                    ProgressView().controlSize(.small).accessibilityLabel("Enhancing")
                    Text("Enhancing…")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                }
                Spacer(minLength: 0)
            }
            // Say why the button is unavailable where it can be read without hovering a disabled control.
            if let reason, workspace.selection != nil {
                note(reason)
            } else if let notice = workspace.enhanceNoticeText, !workspace.enhanceRunningHere {
                note(notice)
            }
            if !chips.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 128), spacing: 4)], alignment: .leading, spacing: 4) {
                    ForEach(chips) { chip in
                        EnhanceChipView(chip: chip,
                                        toggle: { workspace.toggleEnhanceStep(chip.step) },
                                        open: { workspace.openEnhanceOwner(chip.step) })
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Enhance results")
            }
        }
        .padding(.bottom, 2)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func stepToggle(_ step: EnhanceStep, video: Bool) -> some View {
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
