import AppKit
import LuttyCore
import SwiftUI

struct StyleTile: View {
    let title: String
    let look: Cube?
    @ObservedObject var workspace: Workspace
    @StateObject private var state = TileState()

    private final class TileState: ObservableObject {
        @Published var pointerInside = false
        @Published var preview: CGImage?
    }

    var body: some View {
        let layer = look.flatMap(workspace.tileStyle)
        let enabled = layer?.enabled ?? (look == nil && !workspace.applyingCreativeStyles)
        let selected = layer.map { $0.id == workspace.selectedStyleLayer } ?? false
        Button {
            activate(modifiers: NSEvent.modifierFlags)
        } label: {
            tile(layer: layer, enabled: enabled)
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(selected ? Color.accentColor : .white.opacity(enabled ? 0.45 : 0.15),
                                      lineWidth: selected ? 1.7 : 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay {
            if workspace.selection != nil {
                EditorClicks(
                    single: { activate(modifiers: $0.modifiers) },
                    double: look.map { style in
                        { _ in workspace.activateStyleTile(style, mode: .toggle) }
                    }
                )
                .accessibilityHidden(true)
            }
        }
        .disabled(workspace.selection == nil)
        .background {
            if let look, layer != nil {
                StyleTileScroll(active: state.pointerInside) { workspace.scrollStyleStrength(look, by: $0) }
            }
        }
        .optionTooltip(title, detail: tooltip)
        .onHover { inside in
            state.pointerInside = inside
            if inside { workspace.scheduleStylePreview(look) }
            else { workspace.endStylePreview(look) }
        }
        .onDisappear { workspace.endStylePreview(look) }
        .task(id: workspace.styleThumbnailGeneration, priority: .utility) {
            let generation = workspace.styleThumbnailGeneration
            let image = await workspace.styleThumbnails.image(for: look, generation: generation)
            if !Task.isCancelled, generation == workspace.styleThumbnailGeneration { state.preview = image }
        }
        .accessibilityLabel(title)
        .accessibilityValue(label(for: layer))
        .accessibilityAddTraits(enabled ? .isSelected : [])
        .accessibilityActions {
            if let look {
                Button(enabled ? "Disable Style" : "Add Style to Stack") {
                    workspace.activateStyleTile(look, mode: .toggle)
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

    private var tooltip: String {
        guard look != nil else { return "Turn off all creative style layers. Their strength and masks are kept." }
        return workspace.styleTooltip(title, look: look) + "\nFull-strength sample. Hover for live preview. Double-click to stack."
    }

    private func label(for layer: StyleLayerDecision?) -> String {
        guard let layer else { return "" }
        return (layer.enabled ? "On, " : "Off, ") + layer.strength.formatted(.percent.precision(.fractionLength(0)))
    }

    private var symbol: String {
        guard let look else { return "circle.slash" }
        return switch look.kind {
        case .stock: look.stockLook?.icon ?? "camera.filters"
        case .cube, .cube1D, .threeDL: "cube"
        default: "camera.filters"
        }
    }

    private func tile(layer: StyleLayerDecision?, enabled: Bool) -> some View {
        VStack(spacing: 0) {
            Text(title.uppercased())
                .font(.system(size: 14, weight: .semibold))
                .tracking(0.3)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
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
            .frame(height: 55)
            .overlay(alignment: .bottom) {
                HStack(spacing: 0) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 21, height: 20)
                        .background(.black.opacity(0.83), in: .rect(cornerRadius: 4))
                    Spacer(minLength: 2)
                    if layer != nil || enabled || look?.partial == true {
                        stateBadge(layer: layer, enabled: enabled)
                    }
                }
                .foregroundStyle(.white)
                .padding(4)
            }
        }
        .clipShape(.rect(cornerRadius: 8))
    }

    private func stateBadge(layer: StyleLayerDecision?, enabled: Bool) -> some View {
        HStack(spacing: 3) {
            if let layer {
                Text(layer.strength, format: .percent.precision(.fractionLength(0)))
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .opacity(enabled ? 1 : 0.7)
            }
            if enabled {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
            } else if look?.partial == true {
                Circle().fill(.orange).frame(width: 5, height: 5)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 20)
        .background(.black.opacity(0.83), in: .rect(cornerRadius: 4))
    }
}
