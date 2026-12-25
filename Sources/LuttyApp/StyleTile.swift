import AppKit
import LuttyCore
import SwiftUI

/// One style in the library, the suggestions and the photo carousel: a built-in or imported look, a saved custom
/// style, or Original. Every kind has the same gestures, so what works on one tile works on all of them.
struct StyleTile: View {
    static let carouselWidth: CGFloat = 92
    /// The library's columns: three across the inspector's default width, sharing what is left over.
    static let libraryColumns = [GridItem(.adaptive(minimum: 92), spacing: 8, alignment: .top)]

    let title: String
    let look: Cube?
    @ObservedObject var workspace: Workspace
    var photo: StyleThumbnailRenderer.Photo?
    /// Readable qualifier when another tile shares the same title (`"Built-in"`, `"LUT file"`, `"Preset"`) (`UX-051`).
    var qualifier: String?
    var pictureHeight: CGFloat = 72
    private let custom: CustomAdjustmentStyle?
    private let onRename: @MainActor () -> Void

    init(title: String, look: Cube?, workspace: Workspace, photo: StyleThumbnailRenderer.Photo? = nil,
         qualifier: String? = nil, pictureHeight: CGFloat = 72) {
        self.title = title
        self.look = look
        self.workspace = workspace
        self.photo = photo
        self.qualifier = qualifier
        self.pictureHeight = pictureHeight
        custom = nil
        onRename = {}
    }

    /// A saved custom style.
    init(custom: CustomAdjustmentStyle, workspace: Workspace, photo: StyleThumbnailRenderer.Photo? = nil,
         onRename: @escaping @MainActor () -> Void) {
        title = custom.name
        look = nil
        self.workspace = workspace
        self.photo = photo
        qualifier = Self.contents(of: custom)
        self.custom = custom
        self.onRename = onRename
    }

    /// What a saved custom style holds, for its badge and tooltip.
    private static func contents(of style: CustomAdjustmentStyle) -> String {
        let hasSliders = style.adjustments.withoutVignette != PictureAdjustments()
            || style.baseLayers?.contains { $0.hasEffectiveAdjustments } == true
        return switch (style.hasStyleOrTexture, hasSliders) {
        case (true, true): "Style + sliders"
        case (true, false): "Style"
        case (false, _): "Sliders"
        }
    }

    /// The Original tile, which clears the style.
    private var isOriginal: Bool { look == nil && custom == nil }

    /// The name read by VoiceOver and shown in the tooltip, which tells same-named tiles apart.
    private var fullTitle: String {
        guard let qualifier, look != nil else { return title }
        return "\(title) — \(qualifier)"
    }

    @FocusState private var focused: Bool
    @StateObject private var state = TileState()

    private final class TileState: ObservableObject {
        @Published var pointerInside = false
        @Published var preview: CGImage?
        @Published var fallbackPreview: CGImage?
        /// Identifies this tile while a content capture waits for its preview.
        let id = UUID()
    }

    private struct ClickTarget: Hashable {
        let selection: URL?
        let media: Set<URL>
    }

    private struct ThumbnailKey: Equatable {
        let generation: Int
        let revision: Int?
        let input: InputProfile?
        let rendering: LogRendering?
        let technicalLookID: UUID?
        let pausedForPlayback: Bool
        let custom: UUID?
        let customRevision: TimeInterval?
    }

    var body: some View {
        let customLayers = custom.map(workspace.appliedLayers) ?? []
        let layer = custom == nil ? look.flatMap(workspace.tileStyle) : (customLayers.count == 1 ? customLayers.first : nil)
        let maskedTarget = workspace.styleTileMaskedTargetLayer
        let matchesMaskedTarget: Bool = {
            guard let maskedTarget else { return false }
            if let custom { return Self.matches(custom, on: maskedTarget) }
            if let look {
                return workspace.styleToken(look) == maskedTarget.styleKey
            }
            return maskedTarget.styleKey == nil
        }()
        let membership = maskedTarget == nil && custom == nil ? workspace.tileMembership(look, whole: layer) : nil
        let customOn = custom.map { $0.isAdjustmentsOnly && holdsSliders(of: $0) || customLayers.contains(where: \.enabled) }
            ?? false
        let inUsePill: String? = if maskedTarget != nil {
            matchesMaskedTarget && !isOriginal ? "On mask" : nil
        } else if custom != nil {
            if let layer { layer.enabled ? StyleStackEditing.percent(layer.strength) : "Hidden" }
            else { customOn ? "On" : customLayers.isEmpty ? nil : "Hidden" }
        } else {
            workspace.tileInUsePill(for: look, whole: layer)
        }
        let enabled: Bool = if maskedTarget != nil {
            matchesMaskedTarget
        } else if custom != nil {
            customOn
        } else {
            layer?.enabled ?? (isOriginal && workspace.baseLookLayers.isEmpty)
        }
        let selected: Bool = if maskedTarget != nil {
            matchesMaskedTarget
        } else {
            layer.map { $0.id == workspace.selectedStyleLayer } ?? false
        }
        let hidden = maskedTarget == nil
            && (membership?.whole == .hidden || (custom != nil && !customOn && !customLayers.isEmpty))
        let verbsShown = showsVerbs

        // Pause tile re-renders during playback (`UX-051`, DESIGN.md pause-during-playback rule).
        let thumbnailKey = ThumbnailKey(
            generation: workspace.styleThumbnailGeneration,
            revision: workspace.playing ? nil : photo?.revision,
            input: workspace.playing ? nil : photo?.input,
            rendering: workspace.playing ? nil : photo?.rendering,
            technicalLookID: workspace.playing ? nil : photo?.technicalLook?.id,
            pausedForPlayback: workspace.playing,
            custom: custom?.id,
            customRevision: custom?.updatedAt.timeIntervalSinceReferenceDate
        )

        card(inUsePill: verbsShown ? nil : inUsePill, enabled: enabled, selected: selected, hidden: hidden)
        .contentShape(Rectangle())
        .overlay {
            if workspace.selection != nil {
                StyleTilePointer(
                    single: { activate(modifiers: $0) },
                    double: isOriginal ? nil : { stack() },
                    // The click edits the selected asset, and Option-click the media selection too.
                    target: ClickTarget(selection: workspace.selection, media: workspace.selectedTargets)
                )
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .top) {
            if verbsShown {
                tileActionBar(layer: layer, inUse: inUsePill)
                    .frame(height: pictureHeight, alignment: .bottom)
            }
        }
        .disabled(workspace.selection == nil)
        .background {
            if workspace.drilledLocalMaskLayer == nil, let layer {
                StyleTileScroll(active: state.pointerInside) { amount in
                    if let look {
                        workspace.scrollStyleStrength(look, by: amount)
                    } else {
                        workspace.scrollStyleStrength(layerID: layer.id, by: amount)
                    }
                }
            }
        }
        .optionTooltip(fullTitle, detail: tooltip(membership))
        .onHover { inside in
            state.pointerInside = inside
            preview(inside)
        }
        .onDisappear {
            preview(false)
            workspace.styleTileDisappeared(state.id)
        }
        // Only the tiles on screen have a task. Reading a folder runs several `.utility` tasks at once, and at that
        // priority these would wait for them, blank.
        .task(id: thumbnailKey, priority: .userInitiated) {
            guard !workspace.playing else { return }
            if let custom {
                await renderCustom(custom)
                return
            }
            let generation = workspace.styleThumbnailGeneration
            if state.preview == nil && photo != nil {
                state.fallbackPreview = await workspace.styleThumbnails.cachedSampleImage(for: look)
            }
            workspace.styleTileRendering(state.id)
            let image = await workspace.styleThumbnails.image(for: look, generation: generation, photo: photo)
            // A cancelled or superseded render is followed by a new task for the same tile, which reports instead.
            guard !Task.isCancelled, generation == workspace.styleThumbnailGeneration else { return }
            state.preview = image
            workspace.styleTileRendered(state.id, title: fullTitle, succeeded: image != nil)
        }
        .focusable(workspace.selection != nil)
        .focused($focused)
        // The keyboard previews a style as the pointer does.
        .onChange(of: focused) { _, isFocused in preview(isFocused) }
        .onKeyPress(keys: [.return, .space]) { event in
            guard workspace.selection != nil, event.phase == .down,
                  !event.modifiers.contains(.control) else { return .ignored }
            if event.modifiers.contains(.shift), !isOriginal {
                stack()
            } else {
                activate(modifiers: [])
            }
            return .handled
        }
        .accessibilityRepresentation {
            Button(fullTitle) { activate(modifiers: []) }
                .disabled(workspace.selection == nil)
                .accessibilityValue(spokenValue(membership, pill: inUsePill, enabled: enabled))
                // The representation replaces the tile, so the tooltip's own hint never reaches VoiceOver.
                .accessibilityHint(tooltip(membership))
                .accessibilityAddTraits(enabled ? .isSelected : [])
                .accessibilityActions { spokenActions(layer: layer, enabled: enabled) }
        }
        // Outside the focus and the spoken representation, so ⌃Return and VoiceOver's Show Menu reach it.
        .luttyContextMenu(
            isEnabled: workspace.selection != nil,
            onOpen: {
                StyleTileHoverController.shared.cancel(in: workspace)
            },
            makeMenu: {
                if let custom {
                    return StyleTileMenu.nsMenu(workspace: workspace, custom: custom, onRename: onRename)
                }
                return StyleTileMenu.nsMenu(workspace: workspace, look: look)
            }
        )
        .tutorialTarget(look?.stockLook.map(TutorialTarget.style), enabled: workspace.selection != nil)
        // The Stack Two Looks tutorial highlights the same tile for + Stack (STYLES & TOUCHUP tutorials).
        .transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            if let stock = look?.stockLook, workspace.selection != nil {
                markers[.target(.stackLook(stock))] = anchor
            }
        }
    }

    /// The verbs and strength appear under the pointer and on the focused tile, never while they can't be used.
    private var showsVerbs: Bool {
        (state.pointerInside || focused) && !isOriginal && workspace.selection != nil
            && !workspace.brushEditing && workspace.drilledLocalMaskLayer == nil
    }

    private func preview(_ shows: Bool) {
        let hover = StyleTileHoverController.shared
        switch (custom, shows) {
        case (let custom?, true): hover.schedule(custom, in: workspace)
        case (let custom?, false): hover.end(custom, in: workspace)
        case (nil, true): hover.schedule(look, in: workspace)
        case (nil, false): hover.end(look, in: workspace)
        }
    }

    /// Adds the style on top of the current ones. Inside a mask, which holds one style, it replaces that one.
    private func stack() {
        if workspace.brushEditing {
            workspace.notifyBrushTileBlocked()
            return
        }
        let inMask = workspace.drilledLocalMaskLayer != nil
        if let custom {
            workspace.applyCustomAdjustmentStyle(custom, mode: inMask ? .only : .stack)
        } else if let look {
            if inMask {
                workspace.activateStyleTileFromLibrary(look, mode: .only)
            } else {
                workspace.stackBaseLook(look)
            }
        }
    }

    /// Whether the whole picture's sliders are exactly the ones this style saved.
    private func holdsSliders(of style: CustomAdjustmentStyle) -> Bool {
        let saved = style.adjustments.withoutVignette.withoutDepth
        return saved != PictureAdjustments() && workspace.grade.picture.withoutVignette.withoutDepth == saved
    }

    private static func matches(_ style: CustomAdjustmentStyle, on layer: StyleLayerDecision) -> Bool {
        let key = style.styleKey ?? style.baseLayers?.last?.styleKey
        let sliders = style.adjustments.withoutVignette
        if key == nil, sliders == PictureAdjustments() { return false }
        return (key == nil || layer.styleKey == key)
            && (sliders == PictureAdjustments() || layer.adjustments == sliders)
    }

    private func renderCustom(_ style: CustomAdjustmentStyle) async {
        let generation = workspace.styleThumbnailGeneration
        let fallback = await workspace.styleThumbnails.image(for: nil, generation: generation, photo: nil)
        if state.preview == nil { state.fallbackPreview = fallback }
        let rendered = await CustomStyleThumbnailRenderer.shared.image(
            for: style,
            generation: generation,
            photo: photo,
            fallbackBase: fallback,
            availableStyles: workspace.importedLayerStyles
        )
        guard !Task.isCancelled, generation == workspace.styleThumbnailGeneration else { return }
        state.preview = rendered
    }

    private func spokenValue(_ membership: StyleTileMembership?, pill: String?, enabled: Bool) -> String {
        if let custom {
            return ["Custom style, \(Self.contents(of: custom))", pill].compactMap { $0 }.joined(separator: ", ")
        }
        return membership?.spokenValue ?? (enabled ? "On" : "")
    }

    @ViewBuilder
    private func spokenActions(layer: StyleLayerDecision?, enabled: Bool) -> some View {
        if let custom {
            if workspace.selection != nil, workspace.drilledLocalMaskLayer == nil {
                Button("Stack on Base Look") { stack() }
                Button("Brush In") { workspace.applyCustomAdjustmentStyle(custom, mode: .brush) }
                Button("Apply, Then Brush Out") { workspace.applyCustomAdjustmentStyle(custom, mode: .brushOut) }
            }
            Button("Rename…", action: onRename)
            Button("Delete") { workspace.deleteCustomAdjustmentStyle(custom.id) }
        } else if let look, workspace.drilledLocalMaskLayer == nil {
            Button(layer == nil ? "Stack on Base Look" : enabled ? "Hide Look" : "Show Look") {
                if workspace.brushEditing {
                    workspace.notifyBrushTileBlocked()
                } else if layer == nil {
                    workspace.stackBaseLook(look)
                } else {
                    workspace.activateStyleTileFromLibrary(look, mode: .toggle)
                }
            }
            Button("Brush In") { workspace.brushInStyle(look) }
        }
    }

    private func activate(modifiers: NSEvent.ModifierFlags) {
        // Single-click tile commits never touch the stack mid-paint (including the `Original` tile):
        // pulse the target bar instead so painting the current layer is never silently discarded.
        if workspace.brushEditing {
            workspace.notifyBrushTileBlocked()
            return
        }
        if let custom {
            workspace.applyCustomAdjustmentStyle(custom, mode: .only)
            if modifiers.contains(.option), workspace.drilledLocalMaskLayer == nil {
                workspace.applyCustomStyle(custom, to: workspace.selectedTargets)
            }
            return
        }
        workspace.activateStyleTileFromLibrary(look)
        if let stock = look?.stockLook, workspace.tutorials.expected == .style(stock) {
            let source = workspace.tutorials.run?.source
            if let current = workspace.selection, source == nil || current == source {
                workspace.tutorials.perform(.style(stock))
            }
        } else if modifiers.contains(.option) {
            workspace.applySingleLook(look, to: workspace.selectedTargets)
        }
    }

    /// O-18 style tile tooltip (`UX-048`, `UX-051`, `Plan 107`): intent statement first, then gesture summary and undoability.
    private func tooltip(_ membership: StyleTileMembership?) -> String {
        let gestures = "\nClick to use as base look (keeps Local Masks). Double-click, ⇧Return or + Stack adds it on top. "
            + "Scroll adjusts strength." + workspace.styleOptionClickHint
        if let custom {
            let sliders = AdjustmentSummaryFormatter.summaryItems(for: custom.adjustments, includeVignette: false)
            let intent = "\(Self.contents(of: custom)) you saved."
                + (sliders.isEmpty ? "" : " " + sliders.joined(separator: ", ") + ".")
            if workspace.brushEditing { return intent + "\nFinish painting (Done or Esc) to apply styles." }
            if let drilled = workspace.drilledLocalMaskLayer {
                return intent + "\nClick to apply it to \(drilled.name), keeping the mask."
            }
            if custom.isAdjustmentsOnly {
                return intent + "\nClick to set these sliders in Adjustments. Double-click, ⇧Return or + Stack adds them on top."
                    + workspace.styleOptionClickHint
            }
            return intent + gestures
        }
        guard let look else {
            if let maskedTarget = workspace.styleTileMaskedTargetLayer {
                return "Removes the style from \(maskedTarget.name) while keeping its mask and adjustments. ⌘Z restores it."
            }
            if workspace.brushEditing {
                return "Shows the picture with no creative style.\nFinish painting (Done or Esc) to change styles. Hover still previews."
            }
            return "Clears whole-frame looks while keeping Local Masks intact. ⌘Z restores previous looks."
        }
        let intent = Self.intentDescription(for: look, fallbackFile: workspace.styleFiles[look.id]?.lastPathComponent,
                                            workspace: workspace, title: title)
        let state = membership.map(\.spokenValue).flatMap { $0.isEmpty ? nil : "\nIn the stack: \($0)." } ?? ""
        if workspace.brushEditing {
            return intent + state + "\nFinish painting (Done or Esc) to change styles. Hover still previews."
        }
        if let maskedTarget = workspace.styleTileMaskedTargetLayer {
            return intent + "\nClick to apply \(title) to \(maskedTarget.name) (keeps mask, tracking and adjustments). Hover previews inside the mask."
        }
        return intent + state + gestures
    }

    private static func intentDescription(
        for look: Cube,
        fallbackFile: String?,
        workspace: Workspace,
        title: String
    ) -> String {
        if let stock = look.stockLook {
            if let detail = stock.detail, !detail.isEmpty {
                return detail
            }
            switch stock {
            case .warm: return "Warms the overall colour balance with golden highlights."
            case .cool: return "Cools the overall colour balance toward crisp blues."
            case .mono: return "Renders the picture in balanced black and white."
            case .richContrast: return "Deepens shadows and strengthens midtone contrast."
            case .vibrant: return "Boosts muted colour intensity without clipping highlights."
            default: return "Built-in creative style."
            }
        }
        let source = fallbackFile ?? title
        if look.partial {
            return [source, "Applied " + look.applied.joined(separator: ", "),
                    look.approximated.isEmpty ? "" : "Approximated " + look.approximated.joined(separator: ", "),
                    look.skipped.isEmpty ? "" : "Skipped " + look.skipped.joined(separator: ", ")]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        guard let analysis = look.analysis else { return "Imported style · " + source + "." }
        return (["Imported style · " + source, analysis.summary] + analysis.warnings).joined(separator: "\n")
    }

    private func card(inUsePill: String?, enabled: Bool, selected: Bool, hidden: Bool) -> some View {
        let outlined = selected || focused
        let outline = outlined ? LuttyTheme.accent : LuttyTheme.primary.opacity(enabled ? 0.45 : hidden ? 0.4 : 0.15)
        return VStack(spacing: 4) {
            picture(inUsePill: inUsePill, showsCheck: enabled && isOriginal)
                // Original always shows a tick of its own.
                .luttySelectedTick(enabled && !isOriginal)
                .overlay {
                    // A hidden whole-frame layer keeps a dashed outline, so it reads as part of the stack but off.
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                        .strokeBorder(outline, style: StrokeStyle(lineWidth: outlined ? 1.5 : 1, dash: hidden ? [3, 2] : []))
                }
            Text(title)
                .font(LuttyTheme.captionFont.weight(enabled ? .semibold : .medium))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
    }

    /// The picture, with its badges: which of two same-named styles this is (or what a custom style holds) at the
    /// top, and how it is used at the bottom.
    private func picture(inUsePill: String?, showsCheck: Bool) -> some View {
        GeometryReader { bounds in
            if let preview = state.preview ?? state.fallbackPreview {
                Image(decorative: preview, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: bounds.size.width, height: bounds.size.height)
                    .clipped()
            } else {
                LuttyTheme.raised
            }
        }
        .frame(height: pictureHeight)
        .overlay(alignment: .topLeading) {
            if let qualifier, !isOriginal {
                badge { Text(qualifier).lineLimit(1) }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let inUsePill {
                badge {
                    if look?.partial == true {
                        Circle().fill(LuttyTheme.warning).frame(width: 4, height: 4)
                    }
                    Text(inUsePill).monospacedDigit().lineLimit(1)
                }
            } else if showsCheck {
                badge { Image(systemName: "checkmark") }
            }
        }
        .clipShape(.rect(cornerRadius: LuttyTheme.badgeCornerRadius))
    }

    /// White on near-black, because it sits on the person's picture whatever the theme.
    private func badge(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 3, content: content)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(height: 18)
            .background(.black.opacity(0.84), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
            .padding(3)
    }

    /// Level 1 action bar layered above `StyleTilePointer` (`Plan 107`): `+ Stack`, or the live strength once the
    /// style is on the picture.
    private func tileActionBar(layer: StyleLayerDecision?, inUse: String?) -> some View {
        HStack(spacing: 2) {
            if layer != nil || inUse == "On" {
                Text(layer.map { StyleStackEditing.percent($0.strength) } ?? "On")
                    .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 4)
                    .frame(maxWidth: .infinity, minHeight: 24)
                    .optionTooltip("Look Strength", detail: "Scroll on the tile to adjust strength, or use Strength above the tiles.")
            } else {
                Button("+ Stack") { stack() }
                    .buttonStyle(TileVerbButtonStyle())
                    .accessibilityLabel("Stack \(title) on base look")
                    .optionTooltip("Stack on Base Look", detail: "Adds \(title) on top of the current looks. Local Masks stay as they are.")
            }
        }
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.86), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
        .padding(2)
    }
}

private struct TileVerbButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 3)
            .frame(maxWidth: .infinity, minHeight: 24)
            .background(.white.opacity(configuration.isPressed ? 0.22 : 0.12),
                        in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
            .contentShape(Rectangle())
    }
}

@MainActor
extension Workspace {
    /// Readable qualifier for a style tile whose title another tile shares (`UX-051`): `"Built-in"`,
    /// `"LUT file"` or `"Preset"`. The full filename stays in the tile's tooltip.
    func styleQualifier(_ look: Cube, repeated: Set<String>) -> String? {
        styleKindQualifier(look, repeated: repeated)
    }
}
