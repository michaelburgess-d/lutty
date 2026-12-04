import AppKit
import LuttyCore
import SwiftUI

private extension TextPreset {
    var tileTitle: String {
        switch self {
        case .openingTitle: "Opening"
        case .stamp: "Stamp"
        default: title
        }
    }

    var tileSubtitle: String {
        switch self {
        case .openingTitle: "Transparent"
        case .blackCard: "Black frame"
        case .colorCard: "Violet frame"
        case .editorialTitle: "Serif title"
        case .chapterTitle: "Teal frame"
        case .endCard: "Black frame"
        case .lowerThird: "Bottom left"
        case .centeredCaption, .subtitle: "Bottom center"
        case .cornerNote: "Top left"
        case .dateStamp: "Top right"
        case .signature, .copyright: "Bottom right"
        case .stamp, .proofMark: "Translucent"
        case .studioMark: "Bottom left"
        }
    }
}

struct TextPanel: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var presets = Presets()
    @AppStorage("LuttyTextShowPresets") private var showPresets = true
    // The Text Layers section keeps the key of the Text Adjustments section it replaces.
    @AppStorage("LuttyTextShowAdjustments") private var showLayers = true

    @MainActor private final class Presets: ObservableObject {
        @Published var adjusting: UUID?
        lazy var fontFamilies = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    private let commonFonts = TextOverlayMenu.commonFonts

    var body: some View {
        let selected = workspace.grade.textOverlays.first { $0.id == workspace.selectedTextOverlay }
        InspectorSection(title: "Text Presets", symbol: "textformat", expanded: $showPresets) {
            fontChoices(selected)
            if let selected { placementChoices(selected) }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(TextOverlay.Kind.allCases, id: \.self) { kind in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rowTitle(kind))
                            .font(LuttyTheme.sectionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 6)], spacing: 6) {
                            ForEach(TextPreset.allCases.filter { $0.kind == kind }) { preset in
                                presetTile(preset)
                            }
                        }
                    }
                }
            }
            .disabled(workspace.selection == nil)
        }
        InspectorSection(title: "Text Layers", symbol: "square.3.layers.3d", expanded: $showLayers) {
            if workspace.grade.textOverlays.isEmpty {
                Text("Add a preset to create a text layer.")
                    .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            } else {
                overlayRows
                Text("Right-click a layer, or its text in the preview, to adjust it. Drag text to move it, double-click to delete it, or drag a corner to resize. Hold Shift to scale each axis independently.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .onChange(of: workspace.selection) { presets.adjusting = nil }
    }

    /// Topmost layer first, matching what a click in the preview reaches.
    private var overlayRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(workspace.grade.textOverlays.reversed()) { overlay in
                overlayRow(overlay)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text Layers")
    }

    private func overlayRow(_ overlay: TextOverlay) -> some View {
        let name = overlay.content.isEmpty ? overlay.kind.title : overlay.content
        let selected = workspace.selectedTextOverlay == overlay.id
        let menu = TextOverlayMenu(workspace: workspace, overlayID: overlay.id) {
            workspace.selectedTextOverlay = overlay.id
            presets.adjusting = overlay.id
        }
        return HStack(spacing: 6) {
            Button {
                workspace.selectedTextOverlay = overlay.id
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: overlay.enabled ? overlay.kind.layerSymbol : "eye.slash")
                        .foregroundStyle(LuttyTheme.secondary)
                        .frame(width: 16)
                    Text(name).lineLimit(1)
                    Spacer(minLength: 4)
                }
                .padding(.horizontal, 6)
                .frame(minHeight: 30)
                .background { LuttyTheme.optionSurface(selected: selected) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityValue(overlay.enabled ? overlay.kind.title : overlay.kind.title + ", hidden")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAction(named: "Adjust Text") { menu.adjust() }

            LuttyIconMenu(title: "Text Actions for \(name)", systemImage: "ellipsis.circle",
                          detail: "The same actions appear when you right-click this layer or its text in the preview.") {
                TextOverlayMenuContent(entries: menu.entries)
            }
        }
        .contextMenu {
            TextOverlayMenuContent(entries: menu.entries)
        }
        .popover(isPresented: Binding(get: { presets.adjusting == overlay.id }, set: { if !$0 { presets.adjusting = nil } }),
                 arrowEdge: .leading) {
            TextOverlayEditor(workspace: workspace, overlayID: overlay.id)
        }
    }

    private func fontChoices(_ overlay: TextOverlay?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Font").font(LuttyTheme.sectionFont).accessibilityAddTraits(.isHeader)
                Spacer()
                if let overlay {
                    LuttyIconMenu(title: "More Fonts", systemImage: "textformat.size",
                                  detail: "Current font: " + overlay.fontName) {
                        ForEach(fonts(overlay.fontName), id: \.self) { name in
                            Button(name) { update(overlay.id) { $0.fontName = name } }
                        }
                    }
                    .accessibilityValue(overlay.fontName)
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                ForEach(commonFonts, id: \.0) { label, font in
                    Button {
                        if let overlay { update(overlay.id) { $0.fontName = font } }
                    } label: {
                        Text(label)
                            .font(.custom(font, size: 16))
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background { LuttyTheme.optionSurface(selected: overlay?.fontName == font) }
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(label, detail: font)
                    .accessibilityAddTraits(overlay?.fontName == font ? .isSelected : [])
                }
            }
            .disabled(overlay == nil)
        }
    }

    private func rowTitle(_ kind: TextOverlay.Kind) -> String {
        switch kind {
        case .title: "Titles"
        case .text: "Text"
        case .watermark: "Watermarks"
        }
    }

    private func presetTile(_ preset: TextPreset) -> some View {
        Button {
            workspace.addTextOverlay(preset)
        } label: {
            VStack(spacing: 4) {
                Image(systemName: preset.icon).font(.system(size: 14, weight: .medium))
                    .foregroundStyle(LuttyTheme.secondary)
                LuttyOptionLabel(title: preset.tileTitle, subtitle: preset.tileSubtitle)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 78)
            .background { LuttyTheme.optionSurface(selected: false) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(preset.title)
        .optionTooltip(preset.title, detail: preset.tileSubtitle)
    }

    private func placementChoices(_ overlay: TextOverlay) -> some View {
        HStack {
            ForEach(TextOverlay.Alignment.allCases, id: \.self) { alignment in
                LuttyIconButton(title: alignmentTitle(alignment), systemImage: alignmentIcon(alignment),
                                prominent: overlay.alignment == alignment) {
                    update(overlay.id) { $0.alignment = alignment }
                }
                .accessibilityAddTraits(overlay.alignment == alignment ? .isSelected : [])
            }
            Spacer()
            positionButton("Center Overlay", at: .center) {
                update(overlay.id) { $0.position = CGPoint(x: 0.5, y: 0.5) }
            }
            positionButton("Bottom Right", at: .bottomTrailing) {
                update(overlay.id) {
                    $0.position = CGPoint(x: 0.84, y: 0.10)
                    $0.alignment = .right
                }
            }
        }
    }

    private func alignmentTitle(_ alignment: TextOverlay.Alignment) -> String {
        "Align " + alignment.rawValue.capitalized
    }

    private func alignmentIcon(_ alignment: TextOverlay.Alignment) -> String {
        switch alignment {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        }
    }

    private func positionButton(_ title: String, at position: Alignment, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            RoundedRectangle(cornerRadius: 2)
                .strokeBorder(lineWidth: 1)
                .frame(width: 18, height: 13)
                .overlay(alignment: position) {
                    Circle().frame(width: 4, height: 4).padding(2)
                }
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: "")
    }

    private func fonts(_ current: String) -> [String] {
        let fonts = presets.fontFamilies
        return fonts.contains(current) ? fonts : ([current] + fonts)
    }

    private func update(_ id: UUID, _ modify: (inout TextOverlay) -> Void) {
        guard let index = workspace.grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        modify(&workspace.grade.textOverlays[index])
    }
}

private extension TextOverlay.Kind {
    var layerSymbol: String {
        switch self {
        case .title: "rectangle.inset.filled"
        case .text: "textformat"
        case .watermark: "seal"
        }
    }
}
