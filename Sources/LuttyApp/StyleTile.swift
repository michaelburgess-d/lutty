import AppKit
import LuttyCore
import SwiftUI

struct StyleTile: View {
    private static let scale: CGFloat = 0.8
    static let libraryWidth = 96 * scale
    static let carouselWidth = 116 * scale

    let title: String
    let look: Cube?
    @ObservedObject var workspace: Workspace
    var photo: StyleThumbnailRenderer.Photo?
    /// Readable qualifier when another tile shares the same title (`"Built-in"`, `"LUT file"`, `"Preset"`),
    /// or `"No style"` on `Original` (`UX-051`).
    var qualifier: String?

    private var effectiveQualifier: String? {
        look == nil ? "No style" : qualifier
    }

    /// The name read by VoiceOver and shown in the tooltip, which tells same-named tiles apart.
    private var fullTitle: String {
        guard let qualifier, look != nil else { return title }
        return "\(title) — \(qualifier)"
    }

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
    }

    var body: some View {
        let layer = look.flatMap(workspace.tileStyle)
        let membership = workspace.tileMembership(look, whole: layer)
        let inUsePill = workspace.tileInUsePill(for: look, whole: layer)
        let enabled = layer?.enabled ?? (look == nil && !workspace.applyingCreativeStyles)
        let selected = layer.map { $0.id == workspace.selectedStyleLayer } ?? false
        let hidden = membership?.whole == .hidden
        let isInUse = enabled || membership?.isEmpty == false

        // Pause tile re-renders during playback (`UX-051`, DESIGN.md pause-during-playback rule).
        let thumbnailKey = ThumbnailKey(
            generation: workspace.styleThumbnailGeneration,
            revision: workspace.playing ? nil : photo?.revision,
            input: workspace.playing ? nil : photo?.input,
            rendering: workspace.playing ? nil : photo?.rendering,
            technicalLookID: workspace.playing ? nil : photo?.technicalLook?.id,
            pausedForPlayback: workspace.playing
        )

        tile(
            enabled: enabled,
            layer: layer,
            membership: membership,
            inUsePill: inUsePill,
            isInUse: isInUse
        )
        .overlay {
            // A hidden whole-frame layer keeps a dashed outline, so it reads as part of the stack but switched off.
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(
                    selected ? LuttyTheme.accent : .white.opacity(enabled ? 0.45 : hidden ? 0.4 : 0.15),
                    style: StrokeStyle(
                        lineWidth: selected ? 1.5 : 1,
                        dash: hidden ? [3, 2] : []
                    )
                )
        }
        .contentShape(Rectangle())
        .overlay {
            if workspace.selection != nil {
                StyleTilePointer(
                    single: { activate(modifiers: $0) },
                    double: look.map { style in
                        { workspace.activateStyleTileFromLibrary(style, mode: .toggle) }
                    },
                    // The click edits the selected asset, and Option-click the media selection too.
                    target: ClickTarget(selection: workspace.selection, media: workspace.selectedTargets)
                )
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if let look, workspace.selection != nil, !workspace.brushEditing,
               state.pointerInside && (selected || isInUse) {
                selectedTileActionBar(look: look, hasWholeLayer: layer != nil)
            }
        }
        .luttyContextMenu(
            isEnabled: workspace.selection != nil,
            onOpen: {
                StyleTileHoverController.shared.cancel(in: workspace)
            },
            makeMenu: {
                StyleTileMenu.nsMenu(workspace: workspace, look: look)
            }
        )
        .disabled(workspace.selection == nil)
        .background {
            if let look, layer != nil {
                StyleTileScroll(active: state.pointerInside) { workspace.scrollStyleStrength(look, by: $0) }
            }
        }
        .optionTooltip(fullTitle, detail: tooltip(membership))
        .onHover { inside in
            state.pointerInside = inside
            if inside {
                StyleTileHoverController.shared.schedule(look, in: workspace)
            } else {
                StyleTileHoverController.shared.end(look, in: workspace)
            }
        }
        .onDisappear {
            StyleTileHoverController.shared.end(look, in: workspace)
            workspace.styleTileDisappeared(state.id)
        }
        .task(id: thumbnailKey, priority: .utility) {
            guard !workspace.playing else { return }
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
        .onKeyPress(keys: [.return, .space]) { event in
            guard workspace.selection != nil, event.phase == .down else { return .ignored }
            activate(modifiers: [])
            return .handled
        }
        .accessibilityRepresentation {
            Button(fullTitle) { activate(modifiers: []) }
                .disabled(workspace.selection == nil)
                .accessibilityValue(membership?.spokenValue ?? (enabled ? "On" : ""))
                .accessibilityAddTraits(enabled ? .isSelected : [])
                .accessibilityActions {
                    if let look {
                        // The same toggle as a double-click: the whole-frame layer is added, hidden or shown.
                        Button(layer == nil ? "Add as Layer" : enabled ? "Hide Layer" : "Show Layer") {
                            workspace.activateStyleTileFromLibrary(look, mode: .toggle)
                        }
                        Button("Brush In") { workspace.brushInStyle(look) }
                    }
                }
        }
        .tutorialTarget(look?.stockLook.map(TutorialTarget.style), enabled: workspace.selection != nil)
    }

    private func activate(modifiers: NSEvent.ModifierFlags) {
        workspace.activateStyleTileFromLibrary(look)
        if !workspace.brushEditing {
            if let stock = look?.stockLook, workspace.tutorials.expected == .style(stock) {
                if let source = workspace.tutorials.run?.source, workspace.selection == source {
                    workspace.tutorials.perform(.style(stock))
                }
            } else if modifiers.contains(.option) {
                workspace.applyStyle(to: workspace.selectedTargets)
            }
        }
    }

    /// O-18 style tile tooltip (`UX-048`, `UX-051`): intent statement first, then gesture summary and undoability.
    private func tooltip(_ membership: StyleTileMembership?) -> String {
        guard let look else {
            return "Shows the picture with no creative style. ⌘Z restores previous layers."
        }
        let intent = Self.intentDescription(for: look, fallbackFile: workspace.styleFiles[look.id]?.lastPathComponent,
                                            workspace: workspace, title: title)
        let state = membership.map(\.spokenValue).flatMap { $0.isEmpty ? nil : "\nIn the stack: \($0)." } ?? ""
        if workspace.brushEditing {
            return intent + state + "\nFinish painting (Done or Esc) to change styles. Hover still previews."
        }
        return intent + state
            + "\nClick to use it alone; double-click to add it as a layer. ⌥-click applies to selected files. ⌘Z undoes a replace."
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

    private var symbol: String {
        guard let look else { return "circle.slash" }
        return switch look.kind {
        case .stock: look.stockLook?.icon ?? "camera.filters"
        case .cube, .cube1D, .threeDL: "cube"
        default: "camera.filters"
        }
    }

    private func tile(
        enabled: Bool,
        layer: StyleLayerDecision?,
        membership: StyleTileMembership?,
        inUsePill: String?,
        isInUse: Bool
    ) -> some View {
        let showHoverBar = state.pointerInside && workspace.selection != nil && look != nil
        let showSelectedButtons = showHoverBar && !workspace.brushEditing && isInUse
        return VStack(spacing: 0) {
            VStack(spacing: 1) {
                Text(title.uppercased())
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .tracking(0.25)
                    .lineLimit(effectiveQualifier == nil ? 2 : 1)
                    .minimumScaleFactor(0.82)
                if let effectiveQualifier {
                    Text(effectiveQualifier)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)
                        .truncationMode(.tail)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(LuttyTheme.canvas)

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
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                if showSelectedButtons {
                    // Space reserved for `selectedTileActionBar` overlay above `StyleTilePointer`.
                    EmptyView()
                } else if showHoverBar {
                    hoverVerbBar(layer: layer)
                } else {
                    HStack(spacing: 0) {
                        Image(systemName: symbol)
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .frame(width: 17, height: 16)
                            .background(.black.opacity(0.82), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                        Spacer(minLength: 2)
                        if let inUsePill {
                            unifiedInUseBadge(text: inUsePill, partial: look?.partial == true)
                        } else if enabled {
                            Image(systemName: "checkmark")
                                .font(LuttyTheme.captionFont.weight(.bold))
                                .padding(.horizontal, 4)
                                .frame(height: 16)
                                .background(.black.opacity(0.82), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                        } else if look?.partial == true {
                            Circle().fill(.orange).frame(width: 5, height: 5)
                                .padding(.horizontal, 4)
                                .frame(height: 16)
                                .background(.black.opacity(0.82), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                        }
                    }
                    .foregroundStyle(.white)
                    .padding(3)
                }
            }
        }
        .clipShape(.rect(cornerRadius: LuttyTheme.badgeCornerRadius))
    }

    /// Compact bottom verb bar shown on pointer hover (`UX-048`): names the gestures visibly.
    private func hoverVerbBar(layer: StyleLayerDecision?) -> some View {
        let caption: String = if let layer {
            "Scroll: strength \(StyleStackEditing.percent(layer.strength))"
        } else {
            "Click: use alone · Double-click: add as layer"
        }
        return Text(caption)
            .font(LuttyTheme.captionFont.weight(.medium))
            .foregroundStyle(.white)
            .lineLimit(2)
            .minimumScaleFactor(0.72)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity)
            .background(.black.opacity(0.86), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
            .padding(2)
            .accessibilityHidden(true)
    }

    /// Titled **Add as Layer** and **Brush In** buttons on a hovered selected/in-use tile (`UX-048`),
    /// layered above `StyleTilePointer` so clicks reach them directly.
    private func selectedTileActionBar(look: Cube, hasWholeLayer: Bool) -> some View {
        HStack(spacing: 2) {
            if !hasWholeLayer {
                Button("Add as Layer") {
                    workspace.activateStyleTileFromLibrary(look, mode: .toggle)
                }
                .buttonStyle(TileVerbButtonStyle())
                .optionTooltip("Add as Layer", detail: "Stacks \(look.title) above the existing style layers.")
            }
            Button("Brush In") {
                workspace.brushInStyle(look)
            }
            .buttonStyle(TileVerbButtonStyle())
            .optionTooltip("Brush In", detail: "Adds \(look.title) on a brush mask and starts painting.")
        }
        .padding(2)
        .frame(maxWidth: .infinity)
        .background(.black.opacity(0.86), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
        .padding(2)
    }

    /// Unified in-use pill across all active Style Library tiles (`UX-058`): `"100% · Layer 2"`, `"Brush · Layer 1"`.
    private func unifiedInUseBadge(text: String, partial: Bool) -> some View {
        HStack(spacing: 2) {
            if partial {
                Circle().fill(.orange).frame(width: 4, height: 4)
            }
            Text(text)
                .font(LuttyTheme.captionFont.weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .padding(.horizontal, 4)
        .frame(height: 16)
        .background(.black.opacity(0.84), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
    }
}

private struct TileVerbButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.accent)
            .lineLimit(1)
            .minimumScaleFactor(0.72)
            .padding(.horizontal, 3)
            .padding(.vertical, 2)
            .frame(maxWidth: .infinity)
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
