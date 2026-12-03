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
    @AppStorage("LuttyTextShowAdjustments") private var showAdjustments = true

    @MainActor private final class Presets: ObservableObject {
        lazy var fontFamilies = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    private let commonFonts = [
        ("Helvetica", "Helvetica Neue"), ("Avenir", "AvenirNext-Medium"), ("Georgia", "Georgia"),
        ("Didot", "Didot"), ("Menlo", "Menlo-Regular"), ("Snell", "SnellRoundhand"),
    ]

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
        InspectorSection(title: "Text Adjustments", symbol: "slider.horizontal.3", expanded: $showAdjustments) {
            overlayRows
            if let selected {
                editor(selected)
            } else {
                Text("Select an overlay or add a preset.").font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            }
        }
    }

    private var overlayRows: some View {
        ForEach(workspace.grade.textOverlays) { overlay in
            let name = overlay.content.isEmpty ? overlay.kind.title : overlay.content
            HStack(spacing: 8) {
                Button {
                    workspace.selectedTextOverlay = overlay.id
                } label: {
                    HStack {
                        Text(name).lineLimit(1)
                        Spacer()
                        if workspace.selectedTextOverlay == overlay.id {
                            Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(workspace.selectedTextOverlay == overlay.id ? .isSelected : [])

                LuttyIconButton(title: "Delete \(name)", systemImage: "trash",
                                detail: "Remove this overlay. You can restore it with Undo.", role: .destructive) {
                    workspace.deleteTextOverlay(overlay.id)
                }
            }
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

    private func editor(_ overlay: TextOverlay) -> some View {
        let defaults = overlay.presetID.flatMap(TextPreset.init(rawValue:))?.overlay() ?? TextOverlay(kind: overlay.kind)
        return VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: setting(overlay, \.content))
                .frame(height: 62)
                .scrollContentBackground(.hidden)
                .padding(4)
                .luttyInputSurface()
                .accessibilityLabel("Overlay text")
            editSlider("Size", value: setting(overlay, \.fontScale), in: 0.015...0.25, defaultValue: defaults.fontScale)
            editSlider("Opacity", value: setting(overlay, \.opacity), in: 0...1, defaultValue: defaults.opacity)
            ColorPicker("Text color", selection: colorBinding(overlay, \.color), supportsOpacity: false)
            editSlider("Horizontal", value: position(overlay, axis: \.x), in: 0...1, defaultValue: defaults.position.x)
            editSlider("Vertical", value: position(overlay, axis: \.y), in: 0...1, defaultValue: defaults.position.y)
            Text("Drag text to move it, double-click to delete it, or drag a corner to resize. Hold Shift to scale each axis independently.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.secondary)
            DisclosureGroup("Canvas Scale") {
                editSlider("Width", value: axisScale(overlay, key: \.scaleX), in: TextOverlay.canvasScaleRange,
                           defaultValue: 1)
                editSlider("Height", value: axisScale(overlay, key: \.scaleY), in: TextOverlay.canvasScaleRange,
                           defaultValue: 1)
            }
            if overlay.kind == .title {
                Toggle("Solid background", isOn: Binding(get: { overlay.background != nil }, set: { enabled in
                    update(overlay.id) { $0.background = enabled ? .black : nil }
                }))
                if overlay.background != nil {
                    ColorPicker("Background color", selection: Binding(get: {
                        Color(cgColor: (overlay.background ?? .black).cgColorForApp)
                    }, set: { color in update(overlay.id) { $0.background = Self.components(color) } }))
                }
            }
            if workspace.isVideo, workspace.duration > 0 {
                videoTiming(overlay)
            }
            Toggle("Visible", isOn: setting(overlay, \.enabled))
        }
    }

    private func videoTiming(_ overlay: TextOverlay) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Limit to a time range", isOn: Binding(get: { overlay.start != nil }, set: { enabled in
                let start = min(workspace.playhead, max(0, workspace.duration - 0.05))
                update(overlay.id) {
                    $0.start = enabled ? start : nil
                    $0.end = enabled ? min(workspace.duration, start + 3) : nil
                }
            }))
            if let start = overlay.start {
                let duration = workspace.duration
                let end = min(duration, max(start, overlay.end ?? duration))
                editSlider("Start \(min(start, end).formatted(.number.precision(.fractionLength(2)))) s",
                           value: Binding(get: { min(start, end) }, set: { value in
                    update(overlay.id) { $0.start = min(value, max(0, end - 0.01)) }
                }), in: 0...max(0.01, end), defaultValue: 0, resetTitle: "Start")
                editSlider("End \(end.formatted(.number.precision(.fractionLength(2)))) s",
                           value: Binding(get: { end }, set: { value in
                    update(overlay.id) { $0.end = min(duration, max(start + 0.01, value)) }
                }), in: min(start, duration - 0.001)...duration, defaultValue: duration, resetTitle: "End")
            }
        }
    }

    private func editSlider<Value: BinaryFloatingPoint>(_ title: String, value: Binding<Value>,
                                                        in range: ClosedRange<Value>, defaultValue: Value,
                                                        resetTitle: String? = nil) -> some View
        where Value.Stride: BinaryFloatingPoint {
        Slider(value: value, in: range, label: { Text(title) }, onEditingChanged: workspace.automation.sliderEditing)
            .sliderReset(resetTitle ?? title, value: value, to: defaultValue, onReset: workspace.automation.finishGesture)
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

    private func axisScale(_ overlay: TextOverlay, key: WritableKeyPath<TextOverlay, Double?>) -> Binding<Double> {
        let scale = setting(overlay, key)
        return Binding(get: { scale.wrappedValue ?? 1 }, set: {
            scale.wrappedValue = $0 == 1 ? nil : $0
        })
    }

    private func fonts(_ current: String) -> [String] {
        let fonts = presets.fontFamilies
        return fonts.contains(current) ? fonts : ([current] + fonts)
    }

    private func setting<Value>(_ overlay: TextOverlay, _ key: WritableKeyPath<TextOverlay, Value>) -> Binding<Value> {
        Binding(get: {
            (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay)[keyPath: key]
        }, set: { value in
            update(overlay.id) { $0[keyPath: key] = value }
        })
    }

    private func position(_ overlay: TextOverlay, axis: WritableKeyPath<CGPoint, CGFloat>) -> Binding<CGFloat> {
        let point = setting(overlay, \.position)
        return Binding(get: { point.wrappedValue[keyPath: axis] }, set: { value in
            point.wrappedValue[keyPath: axis] = value
        })
    }

    private func colorBinding(_ overlay: TextOverlay, _ key: WritableKeyPath<TextOverlay, OverlayColor>) -> Binding<Color> {
        let color = setting(overlay, key)
        return Binding(get: { Color(cgColor: color.wrappedValue.cgColorForApp) }, set: { color.wrappedValue = Self.components($0) })
    }

    private static func components(_ color: Color) -> OverlayColor {
        guard let value = NSColor(color).usingColorSpace(.sRGB) else { return .white }
        return OverlayColor(red: value.redComponent, green: value.greenComponent, blue: value.blueComponent, alpha: value.alphaComponent)
    }

    private func update(_ id: UUID, _ modify: (inout TextOverlay) -> Void) {
        guard let index = workspace.grade.textOverlays.firstIndex(where: { $0.id == id }) else { return }
        modify(&workspace.grade.textOverlays[index])
    }
}

private extension OverlayColor {
    var cgColorForApp: CGColor { CGColor(red: red, green: green, blue: blue, alpha: alpha) }
}
