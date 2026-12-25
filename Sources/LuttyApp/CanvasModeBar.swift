import LuttyCore
import SwiftUI

/// The shared on-canvas mode bar (UX-005, pattern UXP-4): one top-centre overlay pill, in the stage's existing
/// overlay-pill style (see `PreviewInfoOverlay`, `DepthFocusOverlay`, `SmartMaskOverlay`), shown whenever a tool
/// owns the pointer, plus a passive stage-label variant for non-default views such as Multi or the export frame.
///
/// **Viewer chrome only — export exclusion by construction.** This is a SwiftUI view mounted by `PreviewOverlays`
/// over the stage canvas. Export, Batch, Unify output and Save Frame never render SwiftUI: they render a `Grade`
/// through `GradeEngine` / `ProductionExport` off the view hierarchy (for example `saveCurrentFrame()` in
/// `WorkflowActions.swift` renders with a detached `GradeEngine`, and `Viewer` passes `exportPlan` frames with
/// viewer overlays suppressed). Nothing in this file is reachable from those render paths, so the bar cannot leak
/// into exported or saved pixels. Do not move this view into a render-frame type.
///
/// **No parallel mode state.** The bar is a projection of the workspace's existing mode state
/// (`Workspace.canvasModeBarModel` below reads `cropEditing` / `cropDraftChanged`, `retouchEditing` and
/// `brushEditing`). Its buttons call the existing undoable transactions the inspector already calls
/// (`finishCrop()`, `cancelCrop()`, `endRetouch(resumeCrop:)`, `styleBrush.enabled = false`); the bar mirrors
/// those actions, it never replaces or redefines them. Escape likewise stays with the single key router in
/// `WorkspaceShortcuts.swift` — the bar only displays the `(Esc)` hint and exposes `CanvasModeCoordinator.escape(_:)`
/// as the hook that router can call; it registers no keyboard shortcuts of its own, so it cannot change the
/// existing staged Escape behaviour (crop cancel, brush end, Retouch's staged leave).
///
/// Active format: `"<Mode>: <target> · <state> — [secondary] [Cancel] [Done/Apply] (Esc)"`, with a filled dot for
/// an unapplied (dirty) draft. Modes whose edits commit per stroke (brush, Retouch) have no Cancel and are never
/// dirty; only draft modes (crop today) can prompt Apply / Discard / Keep Editing via `canvasModeDraftPrompt`.

/// The pointer-owning modes the bar can name. Later waves add their mode here rather than inventing a second bar.
enum CanvasModeKind: String, CaseIterable, Sendable {
    case brush
    case maskSelect
    case depthMaskPick
    case colourPick
    case crop
    case retouch
    case typing
    case textEdit
    case pickFocus
    case layoutStudio
    case compositeReturn

    /// Tie-break when broken state reports two modes at once: the mode with the most to lose wins the one pill.
    /// Existing workspace invariants keep modes mutually exclusive, so this order should never decide in practice.
    var precedence: Int {
        switch self {
        case .crop: 0
        case .typing: 1
        case .textEdit: 2
        case .retouch: 3
        case .brush: 4
        case .maskSelect: 5
        case .depthMaskPick: 6
        case .colourPick: 7
        case .pickFocus: 8
        case .layoutStudio: 9
        case .compositeReturn: 10
        }
    }
}

/// What one mode bar (or passive stage label) shows and does. A plain value built per render from live workspace
/// state; action closures call existing workspace transactions. `kind == nil` is the passive stage-label variant:
/// title only, no buttons, never dirty.
struct CanvasModeBarModel {
    /// One button in the pill. `hint` feeds VoiceOver; keep it a plain-language outcome ("Discard this crop edit.").
    struct Action {
        let title: String
        var accessibilityTitle: String? = nil
        var systemImage: String?
        var hint: String?
        var isEnabled = true
        var isProminent = true
        /// The key that does the same.
        var key: ControlKey?
        let handler: () -> Void

        init(_ title: String, accessibilityTitle: String? = nil, systemImage: String? = nil, hint: String? = nil,
             isEnabled: Bool = true, isProminent: Bool = true, key: ControlKey? = nil, handler: @escaping () -> Void) {
            self.title = title
            self.accessibilityTitle = accessibilityTitle
            self.systemImage = systemImage
            self.hint = hint
            self.isEnabled = isEnabled
            self.isProminent = isProminent
            self.key = key
            self.handler = handler
        }
    }

    /// Compact inline brush/masking micro-controls rendered inside the single top-centre pill while painting.
    struct MicroControls {
        let isErasing: Bool
        let sizeReadout: String
        let canDecreaseSize: Bool
        let canIncreaseSize: Bool
        let overlayVisible: Bool
        let onSelectPaint: () -> Void
        let onSelectErase: () -> Void
        let onDecreaseSize: () -> Void
        let onIncreaseSize: () -> Void
        let onToggleOverlay: () -> Void
    }

    var kind: CanvasModeKind?
    /// The mode word, or the whole passive label: `"Painting"`, `"Cropping 9:16"`, `"Original"`, `"Multi · 3 files"`.
    var title: String
    /// What the mode acts on, shown after a colon: a style layer's name for Painting.
    var target: String?
    /// Live tool state, shown after a `·`: `"Paint · 5%"` for the brush, the Retouch tool and its size.
    var state: String?
    /// True when a draft differs from the committed edit and Apply would record it (`cropDraftChanged`).
    /// Draws the dirty dot and arms the Apply / Discard / Keep Editing prompt (O-4).
    var isDirty = false
    var systemImage: String?
    /// Optional compact inline controls (Paint | Erase, Size − / +, Overlay) for active brush/masking modes.
    var microControls: MicroControls? = nil
    var secondaryAction: Action?
    /// Discards the draft and leaves the mode, writing no edit or undo entry. Nil for per-stroke modes.
    var cancelAction: Action?
    /// Applies the draft (or simply leaves a per-stroke mode) through the existing transaction.
    var doneAction: Action?
    /// Optional trailing dismiss button (e.g. `×` on the persistent Composite return pill, `UX-247`).
    var dismissAction: Action? = nil
    /// Trailing key hint as the spec writes it, such as `"Esc"` or `"⏎ · Esc"`. Display only; the shortcut
    /// router owns the keys, and users can rebind them in Settings.
    var keyHint: String?
    /// Escape hook for the shortcut router. Nil means the coordinator default: Cancel when there is one,
    /// otherwise Done — matching today's router (crop cancels, brush ends).
    var onEscape: (() -> Void)?

    var isPassive: Bool { kind == nil }

    /// `"<Mode>: <target> · <state>"`, or the passive label unchanged.
    var headline: String {
        var parts = [target.map { "\(title): \($0)" } ?? title]
        if let state, !state.isEmpty { parts.append(state) }
        return parts.joined(separator: " · ")
    }

    /// Changes only when the pill appears, disappears or swaps mode, so tool-state edits do not retrigger the
    /// appear animation. (Not named `id`: the model is rebuilt per render and has no identity of its own.)
    var animationKey: String { kind?.rawValue ?? "passive" }

    /// Shown while a title's words are typed on the picture.
    @MainActor
    static func typing(style: Action? = nil) -> CanvasModeBarModel {
        CanvasModeBarModel(
            kind: .typing,
            title: "Typing",
            systemImage: "character.cursor.ibeam",
            secondaryAction: style,
            doneAction: .init("Done", systemImage: "checkmark", hint: "Finish typing and keep the words.") {
                TextCanvasTyping.shared.finish()
            },
            keyHint: "Esc"
        )
    }

    static func passive(_ label: String, systemImage: String? = nil) -> CanvasModeBarModel {
        CanvasModeBarModel(kind: nil, title: label, systemImage: systemImage)
    }
}

/// The user's answer to the dirty-draft prompt (O-4).
enum CanvasModeDraftDecision: Sendable {
    case apply
    case discard
    case keepEditing
}

/// The shared mode rules that need code rather than layout (UX-005): exactly one active mode owns the pill,
/// Escape resolution, and the dirty-navigation gate. Pure dispatch over `CanvasModeBarModel` values — this type
/// holds no state, so it cannot disagree with the workspace.
enum CanvasModeCoordinator {
    /// The one model to show: the highest-precedence active mode, else the first passive label, else nil (hidden).
    static func resolve(among candidates: [CanvasModeBarModel?]) -> CanvasModeBarModel? {
        let models = candidates.compactMap { $0 }
        if let active = models.filter({ !$0.isPassive })
            .min(by: { ($0.kind?.precedence ?? .max) < ($1.kind?.precedence ?? .max) }) {
            return active
        }
        return models.first
    }

    /// The Escape hook the shortcut router calls for the shown model. Honours the model's own `onEscape`, else
    /// Cancel when the mode has a discard path, else Done. Disabled actions never fire.
    static func escape(_ model: CanvasModeBarModel) {
        if let onEscape = model.onEscape {
            onEscape()
        } else if let cancel = model.cancelAction, cancel.isEnabled {
            cancel.handler()
        } else if let done = model.doneAction, done.isEnabled {
            done.handler()
        }
    }

    /// Whether leaving the tab or switching file must stop and ask Apply / Discard / Keep Editing instead of
    /// committing silently (O-4). Per-stroke modes are never dirty, so they never prompt; switching file simply
    /// ends them through their existing session handling.
    static func requiresDraftPrompt(for model: CanvasModeBarModel?) -> Bool {
        guard let model, !model.isPassive, model.isDirty else { return false }
        return model.doneAction != nil || model.cancelAction != nil
    }

    /// Carries out a prompt answer through the model's existing transactions. `keepEditing` does nothing:
    /// the caller abandons the navigation it was about to perform.
    static func resolveDraft(_ decision: CanvasModeDraftDecision, for model: CanvasModeBarModel) {
        switch decision {
        case .apply:
            if let done = model.doneAction, done.isEnabled { done.handler() }
        case .discard:
            if let cancel = model.cancelAction, cancel.isEnabled { cancel.handler() }
        case .keepEditing:
            break
        }
    }
}

/// The Apply / Discard / Keep Editing prompt for dirty navigation (O-4). Present it only when
/// `CanvasModeCoordinator.requiresDraftPrompt(for:)` is true; `onDecision` runs after the model's transaction,
/// so the caller performs its pending navigation for `.apply` / `.discard` and stays put for `.keepEditing`.
/// Not yet mounted: the navigation guards live in `Workspace.page` / selection changes, wired in a later wave.
struct CanvasModeDraftPrompt: ViewModifier {
    @Binding var isPresented: Bool
    let model: CanvasModeBarModel?
    var onDecision: (CanvasModeDraftDecision) -> Void = { _ in }

    func body(content: Content) -> some View {
        content.confirmationDialog("Unapplied Changes", isPresented: $isPresented, titleVisibility: .visible) {
            if model?.doneAction != nil {
                Button("Apply") { decide(.apply) }
            }
            if model?.cancelAction != nil {
                Button("Discard", role: .destructive) { decide(.discard) }
            }
            Button("Keep Editing", role: .cancel) { decide(.keepEditing) }
        } message: {
            Text("\(model?.headline ?? "This mode") has changes that have not been applied. "
                + "Apply them, discard them, or keep editing.")
        }
    }

    private func decide(_ decision: CanvasModeDraftDecision) {
        if let model { CanvasModeCoordinator.resolveDraft(decision, for: model) }
        onDecision(decision)
    }
}

extension View {
    /// Asks Apply / Discard / Keep Editing for a dirty canvas-mode draft. See `CanvasModeDraftPrompt`.
    func canvasModeDraftPrompt(isPresented: Binding<Bool>, model: CanvasModeBarModel?,
                               onDecision: @escaping (CanvasModeDraftDecision) -> Void = { _ in }) -> some View {
        modifier(CanvasModeDraftPrompt(isPresented: isPresented, model: model, onDecision: onDecision))
    }
}

/// The pill itself. `model == nil` renders nothing, so the stage mounts it unconditionally. Buttons keep at
/// least a 24 pt hit target (UX-202) even though their text is smaller; the dirty dot is a shape with the state
/// also spoken in the accessibility value, so it never relies on colour alone.
struct CanvasModeBar: View {
    let model: CanvasModeBarModel?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        Group {
            if let model {
                pill(model)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model?.animationKey)
    }

    private func pill(_ model: CanvasModeBarModel) -> some View {
        let hasActions = model.microControls != nil || model.secondaryAction != nil || model.cancelAction != nil
            || model.doneAction != nil || model.dismissAction != nil
        let content = HStack(spacing: 8) {
            if let systemImage = model.systemImage {
                Image(systemName: systemImage)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .accessibilityHidden(true)
            }
            Text(model.headline)
                .font(LuttyTheme.secondaryFont.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
                .truncationMode(.tail)
            if model.isDirty {
                Circle()
                    .fill(LuttyTheme.warning)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
            }
            if !model.isPassive {
                if hasActions {
                    Text("—")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.white.opacity(0.6))
                        .accessibilityHidden(true)
                    if let micro = model.microControls {
                        microControlsView(micro)
                    }
                    if let secondary = model.secondaryAction {
                        actionButton(secondary, prominent: false, identifier: "lutty.stage.modeBar.secondary")
                    }
                    if let cancel = model.cancelAction {
                        actionButton(cancel, prominent: false, identifier: "lutty.stage.modeBar.cancel")
                    }
                    if let done = model.doneAction {
                        actionButton(done, prominent: done.isProminent, identifier: "lutty.stage.modeBar.done")
                    }
                }
                if let keyHint = model.keyHint {
                    Text("(\(keyHint))")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.65))
                        .accessibilityHidden(true)
                }
                if let dismiss = model.dismissAction {
                    actionButton(dismiss, prominent: false, identifier: "lutty.stage.modeBar.dismiss")
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, hasActions ? 5 : 12)
        .padding(.vertical, 5)
        .frame(minHeight: 30)
        .background(.black.opacity(0.75), in: Capsule())
        .overlay {
            Capsule().strokeBorder(.white.opacity(contrast == .increased ? 0.55 : 0.22),
                                   lineWidth: contrast == .increased ? 1.5 : 1)
        }
        .accessibilityIdentifier("lutty.stage.modeBar")

        return content
            .accessibilityElement(children: model.isPassive ? .combine : .contain)
            .accessibilityLabel(model.isPassive ? "Stage" : "Canvas mode")
            .accessibilityValue(
                model.isPassive
                    ? model.headline
                    : (model.isDirty ? "\(model.headline). Modified, not applied." : model.headline)
            )
    }

    private func microControlsView(_ micro: CanvasModeBarModel.MicroControls) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                microSegmentButton(
                    title: "Paint",
                    selected: !micro.isErasing,
                    detail: "Paint strokes onto this mask.",
                    identifier: "lutty.stage.modeBar.paint",
                    action: micro.onSelectPaint
                )
                microSegmentButton(
                    title: "Erase",
                    selected: micro.isErasing,
                    detail: "Erase painted strokes from this mask.",
                    identifier: "lutty.stage.modeBar.erase",
                    action: micro.onSelectErase
                )
            }
            .padding(2)
            .background(.white.opacity(0.08), in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Brush mode")

            HStack(spacing: 3) {
                Button(action: micro.onDecreaseSize) {
                    Text("−")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(.white.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(CanvasModeBarButtonStyle())
                .disabled(!micro.canDecreaseSize)
                .optionTooltip("Smaller Brush", detail: "Decrease the brush diameter.", action: .smallerRetouchBrush)
                .accessibilityLabel("Smaller Brush")
                .accessibilityIdentifier("lutty.stage.modeBar.sizeDown")

                Text(micro.sizeReadout)
                    .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .frame(minWidth: 28)
                    .lineLimit(1)
                    .accessibilityLabel("Brush size \(micro.sizeReadout)")

                Button(action: micro.onIncreaseSize) {
                    Text("+")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(minWidth: 24, minHeight: 24)
                        .background(.white.opacity(0.08), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(CanvasModeBarButtonStyle())
                .disabled(!micro.canIncreaseSize)
                .optionTooltip("Larger Brush", detail: "Increase the brush diameter.", action: .largerRetouchBrush)
                .accessibilityLabel("Larger Brush")
                .accessibilityIdentifier("lutty.stage.modeBar.sizeUp")
            }

            Button(action: micro.onToggleOverlay) {
                HStack(spacing: 4) {
                    Image(systemName: micro.overlayVisible ? "eye" : "eye.slash")
                        .accessibilityHidden(true)
                    Text("Overlay")
                        .lineLimit(1)
                }
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(micro.overlayVisible ? LuttyTheme.accent : .white)
                .padding(.horizontal, 8)
                .frame(minWidth: 24, minHeight: 24)
                .background(.white.opacity(micro.overlayVisible ? 0.16 : 0.08), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(CanvasModeBarButtonStyle())
            .optionTooltip(
                micro.overlayVisible ? "Hide Mask Overlay" : "Show Mask Overlay",
                detail: micro.overlayVisible
                    ? "Hide the mask overlay on the picture."
                    : "Show the mask overlay on the picture.",
                action: .toggleMaskOverlay
            )
            .accessibilityLabel("Mask Overlay")
            .accessibilityValue(micro.overlayVisible ? "Shown" : "Hidden")
            .accessibilityAddTraits(micro.overlayVisible ? .isSelected : [])
            .accessibilityIdentifier("lutty.stage.modeBar.overlay")
        }
    }

    private func microSegmentButton(
        title: String,
        selected: Bool,
        detail: String,
        identifier: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(selected ? LuttyTheme.accent : .white.opacity(0.85))
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(minWidth: 24, minHeight: 24)
                .background(selected ? .white.opacity(0.18) : .clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(CanvasModeBarButtonStyle())
        .optionTooltip(title, detail: detail)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(identifier)
    }

    private func actionButton(_ action: CanvasModeBarModel.Action, prominent: Bool,
                              identifier: String) -> some View {
        Button(action: action.handler) {
            HStack(spacing: 4) {
                if let systemImage = action.systemImage {
                    Image(systemName: systemImage)
                        .accessibilityHidden(true)
                }
                Text(action.title)
                    .lineLimit(1)
            }
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .foregroundStyle(prominent ? LuttyTheme.accent : .white)
            .padding(.horizontal, 8)
            .frame(minWidth: 24, minHeight: 24)
            .background(.white.opacity(prominent ? 0.14 : 0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(CanvasModeBarButtonStyle())
        .disabled(!action.isEnabled)
        .accessibilityLabel(action.accessibilityTitle ?? action.title)
        .optionTooltip(action.accessibilityTitle ?? action.title, detail: action.hint ?? "", key: action.key)
        .accessibilityIdentifier(identifier)
    }
}

/// Pressed and disabled dimming for the pill's buttons, mirroring `LuttyButtonStyle` without its option surface.
private struct CanvasModeBarButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(enabled ? (configuration.isPressed ? 0.6 : 1) : 0.42)
    }
}

@MainActor
extension Workspace {
    /// The mode bar for the stage right now, derived from existing mode state — the only place that state is
    /// read for the bar, so every pointer-owning mode shares one top-centre pill with zero overlapping chrome.
    /// Reading `cropDraftChanged` here also reads the `@Observable` `cropRegion`, so the dirty dot updates live
    /// while the crop is dragged.
    var canvasModeBarModel: CanvasModeBarModel? {
        CanvasModeCoordinator.resolve(among: [
            cropModeBarModel,
            typingModeBarModel,
            textEditModeBarModel,
            retouchModeBarModel,
            brushModeBarModel,
            maskSelectModeBarModel,
            depthMaskPickModeBarModel,
            colourPickModeBarModel,
            pickFocusModeBarModel,
            compositeReturnModeBarModel,
            stageLabelModel,
        ])
    }

    /// Crop is the one true draft mode today: Cancel discards with no undo entry, Apply commits through
    /// `finishCrop()`, and `cropDraftChanged` is exactly "Apply would record something".
    private var cropModeBarModel: CanvasModeBarModel? {
        guard cropEditing else { return nil }
        let ratioTitle: String? = switch cropPreset {
        case .original: nil
        case .custom: activeCustomCropRatio.map(FrameCrop.formatRatio)
        default: cropPreset.rawValue
        }
        return CanvasModeBarModel(
            kind: .crop,
            title: ratioTitle.map { "Cropping \($0)" } ?? "Cropping",
            isDirty: cropDraftChanged,
            systemImage: "crop",
            cancelAction: .init("Cancel", hint: "Discard this crop edit and leave crop editing.",
                                key: .action(.cancelCrop), handler: cancelCrop),
            doneAction: .init("Apply Crop", systemImage: "checkmark",
                              hint: "Apply this crop and leave crop editing.",
                              isProminent: cropDraftChanged, key: .action(.commitCrop), handler: finishCrop),
            keyHint: "⏎ · Esc"
        )
    }

    /// Typing a title's words on the picture. Every change is already in the edit, so there is only Done.
    private var typingModeBarModel: CanvasModeBarModel? {
        guard TextCanvasTyping.shared.isActive, selection != nil else { return nil }
        return .typing(style: page == .text ? nil : .init(
            "Style in Text…",
            systemImage: Page.text.icon,
            hint: "Open the Text tab to adjust font, colour, backing, and animation.",
            isProminent: false
        ) {
            TextCanvasTyping.shared.finish()
            self.page = .text
            LuttySectionRegistry.open("text.layers")
        })
    }

    /// Direct on-canvas text drag/resize mode activated on non-Text stage tabs (`Plan 112`, `UXP-4`).
    private var textEditModeBarModel: CanvasModeBarModel? {
        guard isEditingTextOnCanvas, page != .text, selection != nil,
              let id = selectedTextOverlay,
              let overlay = grade.textOverlays.first(where: { $0.id == id }) else { return nil }
        let trimmed = overlay.content.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = trimmed.isEmpty ? overlay.kind.title : String(trimmed.prefix(24))
        let timingState: String? = if isVideo {
            if let start = overlay.start, let end = overlay.end {
                "\(MomentsLaneFormat.timecode(start))–\(MomentsLaneFormat.timecode(end))"
            } else {
                "Throughout"
            }
        } else {
            nil
        }
        return CanvasModeBarModel(
            kind: .textEdit,
            title: "Moving Text",
            target: displayTitle,
            state: timingState,
            systemImage: "textformat",
            secondaryAction: .init(
                "Style in Text…",
                systemImage: Page.text.icon,
                hint: "Open the Text tab to adjust font, colour, backing, and animation.",
                isProminent: false
            ) {
                self.isEditingTextOnCanvas = false
                self.selectedTextOverlay = id
                self.page = .text
                LuttySectionRegistry.open("text.layers")
            },
            doneAction: .init(
                "Done",
                systemImage: "checkmark",
                hint: "Finish positioning this text overlay on the canvas."
            ) {
                self.isEditingTextOnCanvas = false
                self.requestViewerRedraw()
            },
            keyHint: "Esc"
        )
    }

    /// Retouch spots and strokes commit as they are made, so there is nothing to cancel or apply: Done returns
    /// cleanly to the calm TouchUp view (O-3, UX-059, UX-066).
    private var retouchModeBarModel: CanvasModeBarModel? {
        guard retouchEditing, !cropEditing, page == .touchUp, selection != nil else { return nil }
        let sizeText = retouchBrush.displayedSize(for: sourceSize)
            .formatted(.percent.precision(.fractionLength(0...1)))
        let overlaysShown = showRetouchSpots
        return CanvasModeBarModel(
            kind: .retouch,
            title: "Retouching",
            state: "\(retouchBrush.tool.touchUpTitle) · \(sizeText)",
            secondaryAction: .init(
                overlaysShown ? "Hide Overlays" : "Show Overlays",
                systemImage: overlaysShown ? "eye.slash" : "eye",
                hint: overlaysShown
                    ? "Hide retouch spot and stroke overlays on the picture."
                    : "Show retouch spot and stroke overlays on the picture."
            ) {
                self.showRetouchSpots.toggle()
                self.retouchSession.revision &+= 1
                self.requestViewerRedraw()
            },
            doneAction: .init("Done", systemImage: "checkmark",
                              hint: "Leave Retouch and keep all edits.", key: .fixed(.retouchDone)) { self.endRetouch(resumeCrop: false) },
            keyHint: "Esc"
        )
    }

    /// Brush strokes commit per gesture (`addStroke`), so Done ends painting via `endBrushing()` (restoring the
    /// prior mask overlay, `UX-057`), while inline micro-controls keep `Paint | Erase`, size, and `Overlay` on canvas.
    private var brushModeBarModel: CanvasModeBarModel? {
        guard brushEditing,
              let layer = grade.styleLayers.first(where: { $0.id == selectedStyleLayer }) else { return nil }
        let sizeText = (styleBrush.radius * 2).formatted(.percent.precision(.fractionLength(0...1)))
        let maskVisible = (!smartMaskSession.overlayChangedDuringBrush && smartMaskSession.overlay == .off)
            || smartMaskSession.overlay != .off
        let diameterRange = StyleBrushSettings.diameterRange
        return CanvasModeBarModel(
            kind: .brush,
            title: "Painting",
            target: layer.name,
            systemImage: "paintbrush.pointed",
            microControls: .init(
                isErasing: styleBrush.erases,
                sizeReadout: sizeText,
                canDecreaseSize: styleBrush.diameter > diameterRange.lowerBound + 1e-6,
                canIncreaseSize: styleBrush.diameter < diameterRange.upperBound - 1e-6,
                overlayVisible: maskVisible,
                onSelectPaint: {
                    if self.styleBrush.erases {
                        self.styleBrush.erases = false
                        self.viewerRedraw.send()
                    }
                },
                onSelectErase: {
                    if !self.styleBrush.erases {
                        self.styleBrush.erases = true
                        self.viewerRedraw.send()
                    }
                },
                onDecreaseSize: {
                    self.stepStyleBrushSize(by: -1)
                },
                onIncreaseSize: {
                    self.stepStyleBrushSize(by: 1)
                },
                onToggleOverlay: {
                    self.toggleSmartMaskOverlay()
                    self.objectWillChange.send()
                }
            ),
            doneAction: .init("Done", hint: "Stop painting this layer. Strokes already painted stay.", key: .action(.toggleBrush)) {
                self.endBrushing()
            },
            keyHint: "Esc"
        )
    }

    /// Click / Object selection mode on `Styles › Look` (`Plan 106`).
    private var maskSelectModeBarModel: CanvasModeBarModel? {
        guard page == .looks, clickMaskEditing, let layer = activeClickMaskLayer else { return nil }
        return CanvasModeBarModel(
            kind: .maskSelect,
            title: "Select Object",
            target: layer.name,
            systemImage: "cursorarrow.click.2",
            doneAction: .init("Done", systemImage: "checkmark",
                              hint: "Finish selecting this object mask.") {
                self.setClickMaskEditing(false)
            },
            keyHint: "Esc"
        )
    }

    /// Depth-mask range picking on `Styles › Look` (`Plan 106`).
    private var depthMaskPickModeBarModel: CanvasModeBarModel? {
        guard page == .looks, depthMaskPickOverlayActive else { return nil }
        let stateText: String = if let depth = depthSession.hoverSampledDepth {
            "\(Int((depth * 100).rounded()))% — click to centre mask"
        } else if grade.depthMap == nil {
            "estimating depth…"
        } else {
            "click to centre mask"
        }
        return CanvasModeBarModel(
            kind: .depthMaskPick,
            title: "Pick Depth Range",
            state: stateText,
            systemImage: "scope",
            doneAction: .init("Done", systemImage: "checkmark",
                              hint: "Finish picking the depth mask range.") {
                self.endPickingDepthMask()
            },
            keyHint: "Esc"
        )
    }

    private var colourPickModeBarModel: CanvasModeBarModel? {
        guard colourPickOverlayActive else { return nil }
        return CanvasModeBarModel(
            kind: .colourPick,
            title: "Pick Colour",
            state: colourPick?.changeID == nil ? "click it, or drag across it" : "click again to change it",
            systemImage: "eyedropper",
            doneAction: .init("Done", systemImage: "checkmark", hint: "Finish picking the colour.") { self.endPickingColour() },
            keyHint: "Esc"
        )
    }

    /// Depth Focus picking on `Styles › TouchUp` (`Plan 106`).
    private var pickFocusModeBarModel: CanvasModeBarModel? {
        guard page == .touchUp else { return nil }
        guard depthFocusOverlayActive else { return nil }
        let stateText: String = if let depth = depthSession.hoverSampledDepth {
            "\(Int((depth * 100).rounded()))% — click the subject"
        } else if grade.depthMap == nil {
            "estimating depth…"
        } else {
            "click the subject"
        }
        return CanvasModeBarModel(
            kind: .pickFocus,
            title: "Pick Focus",
            state: stateText,
            systemImage: "scope",
            doneAction: .init("Done", systemImage: "checkmark",
                              hint: "Finish picking the focus plane.") {
                self.endPickingDepthFocus()
            },
            keyHint: "Esc"
        )
    }

    /// Persistent UXP-4 round-trip return pill while editing a Composite source on Styles/Picture/Audio (`UX-247`).
    /// Lower precedence than pointer-owning modes (Crop, Retouch, Brush) and survives tab switches until returned or dismissed.
    private var compositeReturnModeBarModel: CanvasModeBarModel? {
        guard !isCompositeActive,
              let ctx = loadedRecord?.composite.activeEditorReturnContext else { return nil }
        return CanvasModeBarModel(
            kind: .compositeReturn,
            title: ctx.modeBarHeadline,
            systemImage: "rectangle.on.rectangle",
            doneAction: .init(
                "Back to Composite",
                systemImage: "arrow.left",
                hint: "Return to Composite with updated edits.",
                isProminent: true,
                key: .action(.returnToComposite)
            ) {
                self.completeReturnToCompositeFromEditor()
            },
            dismissAction: .init(
                "×",
                accessibilityTitle: "Dismiss Back to Composite",
                hint: "Dismiss the Back to Composite reminder without switching tabs.",
                isProminent: false
            ) {
                self.dismissCompositeEditorReturnContext()
            },
            keyHint: ShortcutAction.returnToComposite.keyText,
            onEscape: {}
        )
    }

    /// Passive stage label for Multi view. Export preview stage labels are rendered exclusively through
    /// `PreviewOverlays.resolvedStagePill()` using `Workspace.exportPreviewStageLabel` (Plan 117 §2.3).
    private var stageLabelModel: CanvasModeBarModel? {
        if multiPreviewEffective {
            let count = multiPreviewFiles.count
            return .passive("Multi · \(count) file\(count == 1 ? "" : "s")", systemImage: "square.grid.2x2")
        }
        return nil
    }
}
