import LuttyCore
import SwiftUI

/// One-press Enhance among the preview's controls below the preview (`PreviewControls`), on every editing tab
/// (`UX-025`, `UX-026`, `UX-028`, plan 90). Always retains its `"Enhance"` text label across all widths (`O-9`).
/// On the first press per media kind (photo/video) with no prior Enhance history, opens `EnhancePopover` with
/// plain-language outcome lines instead of running blindly (`O-5`); subsequent presses run directly.
struct EnhanceControl: View {
    /// What the control and its popover show, built by the parent that observes the workspace and the saved steps
    /// (`PreviewControls`). The control reads only this value, never Workspace state itself.
    let model: EnhancePresentation
    /// Retained for call-site compatibility; per `UX-025` / `O-9`, Enhance always displays its text label.
    var compact = false
    /// The popover, and whether a click started the run, so the control answers when it ends. The app avoids `@State`, whose
    /// macro needs Xcode's plugins.
    @StateObject private var popover = EnhancePopoverState()
    @ObservedObject private var frontDoorNotifier = EnhanceFrontDoorNotifier.shared

    var body: some View {
        let reason = model.effectiveUnavailableReason
        let running = model.running
        let engaged = model.engaged
        HStack(spacing: 0) {
            Button {
                if model.needsFrontDoor {
                    popover.shown = true
                } else {
                    popover.showWhenDone = true
                    model.actions.run()
                }
            } label: {
                HStack(spacing: 4) {
                    if model.showsSpinner {
                        ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 14, height: 14)
                            .accessibilityHidden(true)
                    } else {
                        Image(systemName: "wand.and.rays")
                            .foregroundStyle(engaged ? LuttyTheme.accent : LuttyTheme.primary)
                            .frame(width: 14)
                            .accessibilityHidden(true)
                    }
                    Text(running ? "Enhancing…" : "Enhance")
                        .lineLimit(1)
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
                .padding(.leading, 5)
                .padding(.trailing, 2)
                .frame(height: TrayIconButton.rowSize.height)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!model.canRun)
            .opacity(reason != nil ? LuttyTheme.disabledOpacity : 1)
            .accessibilityLabel("Enhance")
            .accessibilityValue(running ? "Enhancing" : engaged ? "Corrections on" : "")
            .optionTooltip("Enhance", detail: reason ?? Self.summary, action: .enhance)
            .tutorialTarget(.enhance)

            Button {
                popover.shown.toggle()
            } label: {
                Image(systemName: "chevron.down")
                    .font(LuttyTheme.captionFont.weight(.bold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: TrayIconButton.rowSize.width, height: TrayIconButton.rowSize.height)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.modeLockReason != nil)
            .opacity(model.modeLockReason != nil ? LuttyTheme.disabledOpacity : 1)
            .accessibilityLabel("Enhance Results and Steps")
            .tutorialTarget(.enhanceResult)
            .optionTooltip(
                "Enhance Results and Steps",
                detail: model.modeLockReason ?? "See which corrections Enhance runs and what it changed on this file."
            )
            .popover(isPresented: $popover.shown, arrowEdge: .bottom) {
                // Evaluated on each render of this control, so the open popover follows the run and the saved steps.
                EnhancePopover(model: model) {
                    popover.shown = false
                } onRunFromPopover: {
                    popover.showWhenDone = true
                    model.actions.markSeen()
                    model.actions.run()
                }
            }
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.stage.enhance")
        .onChange(of: running) { was, now in
            guard was, !now else { return }
            model.actions.postRunConfirmation()
            guard popover.showWhenDone else { return }
            popover.showWhenDone = false
            // The confirmation in the status bar reports what changed, and the arrow opens the details, so a run that
            // worked leaves the picture clear. A run that changed nothing opens the popover to say why.
            if model.hasResults, !model.engaged { popover.shown = true }
        }
        .onChange(of: model.selection) { _, _ in
            popover.showWhenDone = false
            frontDoorNotifier.clearPending()
        }
        .onAppear {
            if frontDoorNotifier.consumeOpen(), model.canRun {
                popover.shown = true
            }
        }
        .onChange(of: frontDoorNotifier.detailsToken) { _, _ in popover.shown = true }
        .onChange(of: frontDoorNotifier.openToken) { _, _ in
            guard frontDoorNotifier.consumeOpen(), model.canRun else { return }
            if popover.shown {
                popover.showWhenDone = true
                model.actions.markSeen()
                model.actions.run()
            } else {
                popover.shown = true
            }
        }
    }

    // O-18 tooltip body (plan 65 UX-002): what it changes, told apart from Auto Adjust, then scope and
    // reversibility. The popover links to Settings once.
    static let summary = "Fixes light, colour and sound on this file in one step. Auto Adjust, in Styles, sets only "
        + "the light and colour sliders. ⌘Z undoes everything Enhance changed."
}

@MainActor private final class EnhancePopoverState: ObservableObject {
    @Published var shown = false
    var showWhenDone = false
}

/// What Enhance does, the plain-English outcome lines for this file, and its results (`UX-028`, `O-5`, `O-6`, Plan 115 §2.4).
private struct EnhancePopover: View {
    let model: EnhancePresentation
    let close: () -> Void
    let onRunFromPopover: () -> Void
    @ObservedObject private var settings = LuttySettings.shared

    var body: some View {
        let chips = model.chips
        let running = model.running

        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Enhance").font(LuttyTheme.bodyFont.weight(.semibold))
                note(EnhanceControl.summary)
                note("Light and colour appear in Styles › Adjustments, where you can change them.")
            }
            if running {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    note("Enhancing…")
                }
            } else if let text = model.popoverNote {
                note(text)
            }
            if !model.outcomeLines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    heading(!chips.isEmpty ? "This file" : model.video ? "For every video" : "For every photo")
                    ForEach(model.outcomeLines) { line in
                        EnhanceStepRow(line: line, chip: chips.first { $0.step == line.step },
                                       hasResults: !chips.isEmpty, video: model.video,
                                       runsStep: stepBinding(for: line.step),
                                       toggleResult: { model.actions.toggle(line.step) },
                                       openOwner: {
                                           close()
                                           model.actions.openOwner(line.step)
                                       })
                    }
                    note(chips.isEmpty
                         ? "Enhance runs the ticked steps. Your choice is kept for the next \(model.video ? "video" : "photo")."
                         : "Untick a correction to take it off this file. Its arrow opens the control that owns it.")
                }
                .luttyFormControls()
                .disabled(running)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Enhance steps")
                .accessibilityIdentifier("lutty.enhance.popover.steps")
            }

            LuttyDivider()
            HStack {
                Button("Open in Settings →") {
                    close()
                    model.actions.openSettings()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                Spacer()
                LuttyIconButton(
                    title: chips.isEmpty ? "Enhance" : "Enhance Again",
                    systemImage: "wand.and.rays",
                    detail: model.effectiveUnavailableReason ?? (
                        chips.isEmpty
                            ? "Run your chosen automatic corrections on this file in one undoable step."
                            : "Re-run your chosen automatic corrections on this file in one undoable step."
                    ),
                    shortcut: .enhance,
                    prominent: true,
                    showsTitle: true
                ) {
                    onRunFromPopover()
                }
                .disabled(!model.canRun)
            }
        }
        .padding(14)
        .frame(width: 344, alignment: .leading)
    }

    /// Whether Enhance runs `step` on this kind of file, as in Settings.
    private func stepBinding(for step: EnhanceStep) -> Binding<Bool> {
        Binding(
            get: {
                let current = model.video ? settings.enhanceVideoSteps : settings.enhanceStillSteps
                return current.contains(step)
            },
            set: { on in
                var chosen = Set(model.video ? settings.enhanceVideoSteps : settings.enhanceStillSteps)
                if on { chosen.insert(step) } else { chosen.remove(step) }
                let ordered = EnhanceStep.offered(video: model.video).filter(chosen.contains)
                if model.video {
                    if settings.enhanceVideoSteps != ordered {
                        settings.enhanceVideoSteps = ordered
                    }
                } else {
                    if settings.enhanceStillSteps != ordered {
                        settings.enhanceStillSteps = ordered
                    }
                }
            }
        )
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(LuttyTheme.captionFont)
            .foregroundStyle(LuttyTheme.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Settings › Editing › Enhance: which automatic corrections Enhance runs, separately for photos and video (`O-6`, `O-12`).
struct EnhanceSettings: View {
    @ObservedObject private var settings = LuttySettings.shared
    @EnvironmentObject private var workspace: Workspace
    @StateObject private var stillNoteState = SettingAppliesToNoteState()
    @StateObject private var videoNoteState = SettingAppliesToNoteState()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Enhance runs these automatic corrections in one step, from E or the Enhance button above "
                 + "the preview. Undo restores everything it changed.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let folder = workspace.currentFolder {
                let folderSummary = workspace.folderEnhanceEnabled
                    ? "Enhance on Open (\(folder.lastPathComponent)) — This folder: On (app default: Off)"
                    : "Enhance on Open (\(folder.lastPathComponent)) — This folder: Off (app default: Off)"
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(folderSummary)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("Show Control") {
                        workspace.beginPaletteJump(.folderEnhance, page: .media)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .font(LuttyTheme.captionFont.weight(.medium))
                }
            }
            group("Photos", key: "editing.enhance.stillSteps", video: false)
            group("Video", key: "editing.enhance.videoSteps", video: true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.settings.enhance")
    }

    private func group(_ title: String, key: String, video: Bool) -> some View {
        let descriptor = SettingsRegistry.descriptor(for: key)
        let overridden = settings.isOverridden(key)
        let noteState = video ? videoNoteState : stillNoteState
        let defaultText = descriptor.map { LuttySettings.formatSettingValue($0.defaultValue, descriptor: $0) }
            ?? (video ? "Tone & Exposure, White Balance, Vibrance, Loudness" : "Tone & Exposure, White Balance, Vibrance")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                LuttySettingOverriddenDot(isOverridden: overridden)
                Text(title).font(LuttyTheme.bodyFont.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                LuttySettingRowResetButton(title: "Enhance \(title)", isOverridden: overridden, defaultLabel: defaultText) {
                    _ = try? settings.reset(key: key)
                }
            }
            ForEach(EnhanceStep.offered(video: video), id: \.self) { step in
                VStack(alignment: .leading, spacing: 2) {
                    toggle(step, video: video)
                    Text(Self.detail(step, video: video))
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 20)
                }
            }
            LuttySettingFlagsCaption(
                descriptor: descriptor,
                showingAppliesToConfirmation: noteState.showingConfirmation,
                onShowControl: LuttySettingControlMap.canJump(for: key)
                    ? { LuttySettingControlMap.jump(for: key, workspace: workspace) }
                    : nil
            )
        }
        .paletteSettingTarget(key)
    }

    static func detail(_ step: EnhanceStep, video: Bool) -> String {
        switch step {
        case .tone:
            "Balances exposure, contrast, highlights, shadows, brilliance and black point using your Auto Adjust method. Skipped when you edit tone by hand."
        case .whiteBalance:
            "Neutralises colour casts using Warmth and Tint. Skipped when you edit white balance by hand."
        case .vibrance:
            "Lifts muted colours while keeping skin tones natural. Skipped when you edit vibrance or saturation by hand."
        case .denoise:
            "Checks smooth areas for noise and gently reduces it before sharpening. Keeps manual noise reduction."
        case .clarity:
            "Adds gentle adaptive local contrast and crispness. Off by default; skipped when you edit definition or sharpness by hand."
        case .perspective:
            "Straightens converging verticals in photos when both sides agree. May trim the edges. Off by default."
        case .level:
            "Straightens a tilted horizon with minimal inscribed edge crop (never auto-frames). Off by default."
        case .audio:
            "Normalises loudness to the export target when it is more than 1 LU away."
        case .audioClean:
            "Enables gentle background noise reduction and an 80 Hz rumble filter when the clip has audio. Off by default."
        case .stabilise:
            "Turns on smooth on-device video stabilisation. Off by default."
        }
    }

    private func toggle(_ step: EnhanceStep, video: Bool) -> some View {
        let chosen = Set(video ? settings.enhanceVideoSteps : settings.enhanceStillSteps)
        return Toggle(step.displayTitle, isOn: Binding(
            get: { chosen.contains(step) },
            set: { on in
                var next = chosen
                if on { next.insert(step) } else { next.remove(step) }
                let ordered = EnhanceStep.offered(video: video).filter(next.contains)
                if video {
                    if settings.enhanceVideoSteps != ordered {
                        settings.enhanceVideoSteps = ordered
                        videoNoteState.triggerOnce(for: SettingsRegistry.descriptor(for: "editing.enhance.videoSteps"))
                    }
                } else {
                    if settings.enhanceStillSteps != ordered {
                        settings.enhanceStillSteps = ordered
                        stillNoteState.triggerOnce(for: SettingsRegistry.descriptor(for: "editing.enhance.stillSteps"))
                    }
                }
            }
        ))
        .accessibilityHint(Self.detail(step, video: video))
    }
}

/// One Enhance step: a checkbox, what the step does or did, and an arrow to the control that owns its result.
private struct EnhanceStepRow: View {
    let line: EnhanceOutcomeLine
    /// This file's result, once Enhance has run.
    let chip: EnhanceChip?
    /// Whether this file has any results. The checkboxes then switch this file's corrections, not the steps to run.
    let hasResults: Bool
    let video: Bool
    /// Whether Enhance runs the step. Switched here until the file has results.
    @Binding var runsStep: Bool
    let toggleResult: () -> Void
    let openOwner: () -> Void

    /// A correction that is on or was switched off on this file; anything else has nothing to switch here.
    private var switchesResult: Bool { chip?.state == .applied || chip?.state == .off }

    private var isOn: Binding<Bool> {
        guard hasResults else { return $runsStep }
        return Binding(get: { chip.map { $0.state != .off && $0.state != .kept } ?? false },
                       set: { _ in toggleResult() })
    }

    /// Why a file's row can't be switched. Its caption says the same.
    private var fixedReason: String? { hasResults && !switchesResult ? caption : nil }

    private var caption: String {
        let text: String
        switch chip?.state {
        case .applied where chip?.summary.isEmpty == false: text = chip?.summary ?? ""
        case .applied: text = "Applied"
        case .ok: text = chip?.summary ?? "Nothing to fix"
        case .off: text = "Off for this file"
        case .edited: text = "Changed since Enhance"
        case .kept: text = "Your crop draft was kept. Apply or cancel it, then press Enhance again."
        case nil where hasResults:
            if line.step == .stabilise, line.summary == CameraStabilisation.alreadyStabilisedNotice {
                text = line.summary
            } else {
                text = runsStep ? "Not run on this file yet" : "Not run. Choose it in Settings."
            }
        case nil: text = line.summary
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Toggle(isOn: isOn) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(line.step.displayTitle)
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Text(caption)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityLabel(line.step.displayTitle)
            .accessibilityHint(caption)
            .optionTooltip(line.step.displayTitle, detail: switchesResult
                ? "Switches this correction off or on for this file. Enhance leaves it off until you switch it on."
                : EnhanceSettings.detail(line.step, video: video))
            .luttyDisabled(reason: fixedReason, title: line.step.displayTitle)
            if chip != nil {
                Button(action: openOwner) {
                    Image(systemName: "chevron.right")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(line.step.displayOwner)")
                .optionTooltip("Open \(line.step.displayOwner)", detail: "Go to the control that owns this setting.")
            }
        }
    }
}
