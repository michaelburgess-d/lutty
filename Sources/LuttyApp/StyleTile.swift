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
    /// Set when another tile has the same title, such as an imported "Cool" LUT beside the built-in Cool.
    var qualifier: String?

    /// The name read by VoiceOver and shown in the tooltip, which tells same-named tiles apart.
    private var fullTitle: String { qualifier.map { "\(title) (\($0))" } ?? title }
    @StateObject private var state = TileState()

    private final class TileState: ObservableObject {
        @Published var pointerInside = false
        @Published var preview: CGImage?
        /// Identifies this tile while a content capture waits for its preview.
        let id = UUID()
    }

    private struct ThumbnailKey: Equatable {
        let generation: Int
        let revision: Int?
    }

    var body: some View {
        let layer = look.flatMap(workspace.tileStyle)
        let membership = stackMembership(whole: layer)
        let enabled = layer?.enabled ?? (look == nil && !workspace.applyingCreativeStyles)
        let selected = layer.map { $0.id == workspace.selectedStyleLayer } ?? false
        let hidden = membership?.whole == .hidden
        tile(enabled: enabled, strength: enabled ? layer?.strength : nil, membership: membership)
        .overlay {
            // A hidden whole-frame layer keeps a dashed outline, so it reads as part of the stack but switched off.
            RoundedRectangle(cornerRadius: 8 * Self.scale)
                .strokeBorder(selected ? Color.accentColor : .white.opacity(enabled ? 0.45 : hidden ? 0.4 : 0.15),
                              style: StrokeStyle(lineWidth: (selected ? 1.7 : 1) * Self.scale,
                                                 dash: hidden ? [3 * Self.scale, 2 * Self.scale] : []))
        }
        .contentShape(Rectangle())
        .overlay {
            if workspace.selection != nil {
                StyleTilePointer(
                    single: { activate(modifiers: $0) },
                    double: look.map { style in
                        { workspace.activateStyleTile(style, mode: .toggle) }
                    }
                )
                .accessibilityHidden(true)
            }
        }
        .contextMenu {
            if workspace.selection != nil { StyleTileMenu(workspace: workspace, look: look) }
        }
        .disabled(workspace.selection == nil)
        .background {
            if let look, layer != nil {
                StyleTileScroll(active: state.pointerInside) { workspace.scrollStyleStrength(look, by: $0) }
            }
        }
        .optionTooltip(fullTitle, detail: tooltip(membership))
        .onHover { inside in
            state.pointerInside = inside
            if inside { workspace.scheduleStylePreview(look) }
            else { workspace.endStylePreview(look) }
        }
        .onDisappear {
            workspace.endStylePreview(look)
            workspace.styleTileDisappeared(state.id)
        }
        .task(id: ThumbnailKey(generation: workspace.styleThumbnailGeneration, revision: photo?.revision), priority: .utility) {
            let generation = workspace.styleThumbnailGeneration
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
                        Button(layer == nil ? "Add to Stack" : enabled ? "Hide Layer" : "Show Layer") {
                            workspace.activateStyleTile(look, mode: .toggle)
                        }
                        Button("Brush In Style") { workspace.brushInStyle(look) }
                    }
                }
        }
        .tutorialTarget(look?.stockLook.map(TutorialTarget.style), enabled: workspace.selection != nil)
    }

    private func activate(modifiers: NSEvent.ModifierFlags) {
        workspace.activateStyleTile(look)
        if let stock = look?.stockLook, workspace.tutorials.expected == .style(stock) {
            if let source = workspace.tutorials.run?.source, workspace.selection == source {
                workspace.tutorials.perform(.style(stock))
            }
        } else if modifiers.contains(.option) {
            workspace.applyStyle(to: workspace.mediaSelection)
        }
    }

    /// How the stack uses this tile's style. Nil for the Original tile and for styles without a stack key.
    private func stackMembership(whole: StyleLayerDecision?) -> StyleTileMembership? {
        guard let key = workspace.styleToken(look) else { return nil }
        return StyleTileMembership(key: key, layers: workspace.grade.styleLayers, whole: whole)
    }

    /// Double-click is a non-destructive toggle of the style's whole-frame layer: it adds the layer, then hides
    /// and shows it, keeping its strength, texture and place. Delete Layer in the tile or row menu removes it.
    private func tooltip(_ membership: StyleTileMembership?) -> String {
        guard look != nil else { return "Clear the style stack. Undo restores the previous layers." }
        let use = workspace.brushEditing ? "Click to paint with this style instead."
            : "Click to use it alone. Double-click to add it to the stack, or to hide or show its layer."
        let state = membership.map(\.spokenValue).flatMap { $0.isEmpty ? nil : "\nIn the stack: \($0)." } ?? ""
        return workspace.styleTooltip(title, look: look) + state
            + "\nHover to preview it over the current stack. \(use) Right-click to brush it in or adjust it."
    }

    private var symbol: String {
        guard let look else { return "circle.slash" }
        return switch look.kind {
        case .stock: look.stockLook?.icon ?? "camera.filters"
        case .cube, .cube1D, .threeDL: "cube"
        default: "camera.filters"
        }
    }

    private func tile(enabled: Bool, strength: Double?, membership: StyleTileMembership?) -> some View {
        VStack(spacing: 0) {
            VStack(spacing: 1 * Self.scale) {
                Text(title.uppercased())
                    .font(.system(size: 14 * Self.scale, weight: .semibold))
                    .tracking(0.3 * Self.scale)
                    .lineLimit(qualifier == nil ? 2 : 1)
                    .minimumScaleFactor(0.85)
                if let qualifier {
                    Text(qualifier)
                        .font(.system(size: 10.5 * Self.scale, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 5 * Self.scale)
            .frame(maxWidth: .infinity)
            .frame(height: 40 * Self.scale)
            .background(Color(white: 0.065))

            GeometryReader { bounds in
                if let preview = state.preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .clipped()
                } else {
                    Color(white: 0.13)
                }
            }
            .frame(height: 55 * Self.scale)
            .overlay(alignment: .bottom) {
                HStack(spacing: 0) {
                    Image(systemName: symbol)
                        .font(.system(size: 11 * Self.scale, weight: .semibold))
                        .frame(width: 21 * Self.scale, height: 20 * Self.scale)
                        .background(.black.opacity(0.83), in: .rect(cornerRadius: 4 * Self.scale))
                    Spacer(minLength: 2 * Self.scale)
                    if enabled || look?.partial == true || membership?.isEmpty == false {
                        stateBadge(enabled: enabled, strength: strength, membership: membership)
                    }
                }
                .foregroundStyle(.white)
                .padding(4 * Self.scale)
            }
        }
        .clipShape(.rect(cornerRadius: 8 * Self.scale))
    }

    /// Strength and a tick for a shown whole-frame layer, a crossed eye for a hidden one, and a brush for brush
    /// layers: filled once they change the picture, faded when hidden.
    private func stateBadge(enabled: Bool, strength: Double?, membership: StyleTileMembership?) -> some View {
        HStack(spacing: 3 * Self.scale) {
            if let brush = membership?.brush, brush != .absent {
                Image(systemName: brush == .painted ? "paintbrush.pointed.fill" : "paintbrush.pointed")
                    .font(.system(size: 10 * Self.scale, weight: .semibold))
                    .opacity(brush == .hidden ? 0.45 : 1)
            }
            if membership?.whole == .hidden {
                Image(systemName: "eye.slash")
                    .font(.system(size: 10 * Self.scale, weight: .semibold))
                    .opacity(0.8)
            } else if enabled {
                if let strength {
                    Text(strength, format: .percent.precision(.fractionLength(0)))
                        .font(.system(size: 12 * Self.scale, weight: .semibold, design: .monospaced))
                }
                // Beside a brush mark the strength alone says "on", which keeps the badge inside a library tile.
                if (membership?.brush).map({ $0 == .absent }) ?? true {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10 * Self.scale, weight: .bold))
                }
            } else if look?.partial == true {
                Circle().fill(.orange).frame(width: 5 * Self.scale, height: 5 * Self.scale)
            }
        }
        .padding(.horizontal, 4 * Self.scale)
        .frame(height: 20 * Self.scale)
        .background(.black.opacity(0.83), in: .rect(cornerRadius: 4 * Self.scale))
    }
}

@MainActor
extension Workspace {
    /// A second line for a style tile whose title another tile shares: "Built-in" for Lutty's own styles and the
    /// file name for imported ones. Nil when the title is unique.
    func styleQualifier(_ look: Cube, repeated: Set<String>) -> String? {
        guard repeated.contains(look.title.lowercased()) else { return nil }
        if look.stockLook != nil { return "Built-in" }
        return styleFiles[look.id]?.lastPathComponent ?? "Imported"
    }
}
