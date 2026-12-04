import AppKit
import LuttyCore
import SwiftUI

/// The text adjustment menu. One definition feeds the right-click menu on a Text Layers row, the row's
/// adjustment button and the right-click menu on text in the preview, so all three always offer the same
/// actions for the same overlay. Each action is one named, undoable edit that Automation records.
@MainActor
struct TextOverlayMenu {
    indirect enum Entry {
        case command(String, symbol: String?, checked: Bool?, destructive: Bool, enabled: Bool, perform: () -> Void)
        case submenu(String, symbol: String?, [Entry])
        case divider

        static func action(_ title: String, symbol: String? = nil, checked: Bool? = nil, destructive: Bool = false,
                           enabled: Bool = true, perform: @escaping () -> Void) -> Entry {
            .command(title, symbol: symbol, checked: checked, destructive: destructive, enabled: enabled, perform: perform)
        }

        static func menu(_ title: String, symbol: String? = nil, _ children: [Entry]) -> Entry {
            .submenu(title, symbol: symbol, children)
        }

        /// The visible titles, flattened with " > " for submenus. Used by accessibility checks and reports.
        var titles: [String] {
            switch self {
            case let .command(title, _, _, _, _, _): [title]
            case let .submenu(title, _, children): children.flatMap(\.titles).map { title + " > " + $0 }
            case .divider: []
            }
        }
    }

    static let commonFonts = [
        ("Helvetica", "Helvetica Neue"), ("Avenir", "AvenirNext-Medium"), ("Georgia", "Georgia"),
        ("Didot", "Didot"), ("Menlo", "Menlo-Regular"), ("Snell", "SnellRoundhand"),
    ]

    private struct Place {
        let title: String
        let point: CGPoint
        let alignment: TextOverlay.Alignment?
    }

    private static let positions = [
        Place(title: "Center", point: CGPoint(x: 0.5, y: 0.5), alignment: nil),
        Place(title: "Top Left", point: CGPoint(x: 0.16, y: 0.9), alignment: .left),
        Place(title: "Top Right", point: CGPoint(x: 0.84, y: 0.9), alignment: .right),
        Place(title: "Bottom Left", point: CGPoint(x: 0.16, y: 0.1), alignment: .left),
        Place(title: "Bottom Right", point: CGPoint(x: 0.84, y: 0.1), alignment: .right),
    ]

    let workspace: Workspace
    let overlayID: UUID
    /// Opens the full adjustment popover anchored to the place the menu came from.
    let adjust: () -> Void

    var entries: [Entry] {
        guard let overlay = workspace.grade.textOverlays.first(where: { $0.id == overlayID }) else { return [] }
        var entries: [Entry] = []
        entries.append(.action("Adjust Text…", symbol: "slider.horizontal.3", perform: adjust))
        entries.append(.divider)
        entries.append(.menu("Font", symbol: "textformat", fontEntries(overlay)))
        entries.append(.menu("Alignment", symbol: "text.aligncenter", alignmentEntries(overlay)))
        entries.append(.menu("Position", symbol: "arrow.up.and.down.and.arrow.left.and.right", positionEntries(overlay)))
        entries.append(.menu("Size", symbol: "textformat.size", sizeEntries(overlay)))
        entries.append(.menu("Opacity", symbol: "circle.lefthalf.filled", opacityEntries(overlay)))
        if overlay.kind == .title {
            entries.append(.action("Solid Background", checked: overlay.background != nil) {
                apply("Text Background") { $0.background = $0.background == nil ? .black : nil }
            })
        }
        let visibleLabel = overlay.enabled ? "Hide Text Overlay" : "Show Text Overlay"
        entries.append(.action("Visible", checked: overlay.enabled) {
            apply(visibleLabel) { $0.enabled.toggle() }
        })
        if workspace.isVideo, workspace.duration > 0 {
            entries.append(.menu("Timing", symbol: "clock", timingEntries(overlay)))
        }
        entries.append(.divider)
        let id = overlayID
        let target = self.workspace
        entries.append(.action("Delete Text", symbol: "trash", destructive: true) { target.deleteTextOverlay(id) })
        return entries
    }

    private func fontEntries(_ overlay: TextOverlay) -> [Entry] {
        var entries: [Entry] = []
        if !Self.commonFonts.contains(where: { $0.1 == overlay.fontName }) {
            entries.append(.action(overlay.fontName, checked: true, enabled: false) {})
        }
        for (label, font) in Self.commonFonts {
            entries.append(.action(label, checked: overlay.fontName == font) { apply("Text Font") { $0.fontName = font } })
        }
        entries.append(.divider)
        entries.append(.action("More Fonts…", perform: adjust))
        return entries
    }

    private func alignmentEntries(_ overlay: TextOverlay) -> [Entry] {
        TextOverlay.Alignment.allCases.map { (alignment: TextOverlay.Alignment) -> Entry in
            .action(alignment.rawValue.capitalized, checked: overlay.alignment == alignment) {
                apply("Align Text") { $0.alignment = alignment }
            }
        }
    }

    private func positionEntries(_ overlay: TextOverlay) -> [Entry] {
        Self.positions.map { (place: Place) -> Entry in
            .action(place.title, checked: overlay.position == place.point) {
                apply("Move Text Overlay") {
                    $0.position = place.point
                    if let alignment = place.alignment { $0.alignment = alignment }
                }
            }
        }
    }

    private func sizeEntries(_ overlay: TextOverlay) -> [Entry] {
        let defaults = overlay.presetID.flatMap(TextPreset.init(rawValue:))?.overlay() ?? TextOverlay(kind: overlay.kind)
        let customized = overlay.fontScale != defaults.fontScale || overlay.scaleX != nil || overlay.scaleY != nil
        return [
            .action("Larger", enabled: overlay.fontScale < 0.25) {
                apply("Resize Text Overlay") { $0.fontScale = min(0.25, $0.fontScale * 1.25) }
            },
            .action("Smaller", enabled: overlay.fontScale > 0.015) {
                apply("Resize Text Overlay") { $0.fontScale = max(0.015, $0.fontScale / 1.25) }
            },
            .action("Reset Size", enabled: customized) {
                apply("Resize Text Overlay") {
                    $0.fontScale = defaults.fontScale
                    $0.scaleX = nil
                    $0.scaleY = nil
                }
            },
        ]
    }

    private func opacityEntries(_ overlay: TextOverlay) -> [Entry] {
        [1.0, 0.75, 0.5, 0.25].map { (value: Double) -> Entry in
            .action("\(Int(value * 100))%", checked: abs(overlay.opacity - value) < 0.005) {
                apply("Text Opacity") { $0.opacity = value }
            }
        }
    }

    private func timingEntries(_ overlay: TextOverlay) -> [Entry] {
        let duration = workspace.duration
        let playhead = min(max(0, workspace.playhead), duration)
        return [
            .action("Start at Playhead", enabled: playhead < duration - 0.01) {
                apply("Text Timing") {
                    let start = min(playhead, max(0, duration - 0.05))
                    $0.start = start
                    $0.end = min(duration, max(start + 0.01, $0.end ?? duration))
                }
            },
            .action("End at Playhead", enabled: playhead > (overlay.start ?? 0) + 0.01) {
                apply("Text Timing") {
                    $0.start = $0.start ?? 0
                    $0.end = playhead
                }
            },
            .action("Show Throughout", checked: overlay.start == nil && overlay.end == nil) {
                apply("Text Timing") {
                    $0.start = nil
                    $0.end = nil
                }
            },
        ]
    }

    private func apply(_ label: String, _ modify: (inout TextOverlay) -> Void) {
        guard let index = workspace.grade.textOverlays.firstIndex(where: { $0.id == overlayID }) else { return }
        var next = workspace.grade
        modify(&next.textOverlays[index])
        guard next.textOverlays != workspace.grade.textOverlays else { return }
        workspace.selectedTextOverlay = overlayID
        workspace.edit(label, scope: .text, grade: next)
    }

    // MARK: AppKit rendering for the preview canvas

    func nsMenu() -> NSMenu {
        let menu = NSMenu(title: "Text")
        menu.autoenablesItems = false
        Self.fill(menu, with: entries)
        return menu
    }

    private static func fill(_ menu: NSMenu, with entries: [Entry]) {
        for entry in entries {
            switch entry {
            case .divider:
                menu.addItem(.separator())
            case let .submenu(title, symbol, children):
                let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
                item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                let submenu = NSMenu(title: title)
                submenu.autoenablesItems = false
                fill(submenu, with: children)
                item.submenu = submenu
                menu.addItem(item)
            case let .command(title, symbol, checked, _, enabled, perform):
                let handler = MenuHandler(perform)
                let item = NSMenuItem(title: title, action: #selector(MenuHandler.run), keyEquivalent: "")
                item.target = handler
                item.representedObject = handler
                item.isEnabled = enabled
                item.state = checked == true ? .on : .off
                item.image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
                menu.addItem(item)
            }
        }
    }

    @MainActor private final class MenuHandler: NSObject {
        let perform: () -> Void
        init(_ perform: @escaping () -> Void) { self.perform = perform }
        @objc func run() { perform() }
    }
}

/// SwiftUI rendering of `TextOverlayMenu`, for context menus and menu buttons.
struct TextOverlayMenuContent: View {
    let entries: [TextOverlayMenu.Entry]

    var body: some View {
        ForEach(Array(entries.enumerated()), id: \.offset) { _, entry in
            switch entry {
            case .divider:
                Divider()
            case let .submenu(title, symbol, children):
                Menu {
                    AnyView(TextOverlayMenuContent(entries: children))
                } label: {
                    if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
                }
            case let .command(title, symbol, checked, destructive, enabled, perform):
                if let checked {
                    Toggle(title, isOn: Binding(get: { checked }, set: { _ in perform() }))
                        .disabled(!enabled)
                } else {
                    Button(role: destructive ? .destructive : nil, action: perform) {
                        if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
                    }
                    .disabled(!enabled)
                }
            }
        }
    }
}

/// The continuous text adjustments (content, size, colour, position, scale, timing) for one overlay.
/// Shown in a popover from the Text Layers row or from text in the preview.
struct TextOverlayEditor: View {
    @ObservedObject var workspace: Workspace
    let overlayID: UUID
    @StateObject private var fonts = FontFamilies()

    @MainActor private final class FontFamilies: ObservableObject {
        lazy var all = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let overlay = workspace.grade.textOverlays.first(where: { $0.id == overlayID }) {
                HStack {
                    Text(overlay.content.isEmpty ? overlay.kind.title : overlay.content)
                        .font(LuttyTheme.sectionFont).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    LuttyIconMenu(title: "More Fonts", systemImage: "textformat.size",
                                  detail: "Current font: " + overlay.fontName) {
                        ForEach(fontNames(overlay.fontName), id: \.self) { name in
                            Button(name) { update { $0.fontName = name } }
                        }
                    }
                    .accessibilityValue(overlay.fontName)
                }
                editor(overlay)
            } else {
                Text("This text layer was removed.")
                    .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            }
        }
        .padding(14)
        .frame(width: 300)
        .tint(LuttyTheme.accent)
        .foregroundStyle(LuttyTheme.primary)
        .font(LuttyTheme.bodyFont)
        .luttyFormControls()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text adjustments")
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
            DisclosureGroup("Canvas Scale") {
                editSlider("Width", value: axisScale(overlay, key: \.scaleX), in: TextOverlay.canvasScaleRange,
                           defaultValue: 1)
                editSlider("Height", value: axisScale(overlay, key: \.scaleY), in: TextOverlay.canvasScaleRange,
                           defaultValue: 1)
            }
            if overlay.kind == .title {
                Toggle("Solid background", isOn: Binding(get: { overlay.background != nil }, set: { enabled in
                    update { $0.background = enabled ? .black : nil }
                }))
                if overlay.background != nil {
                    ColorPicker("Background color", selection: Binding(get: {
                        Color(cgColor: (overlay.background ?? .black).cgColorForApp)
                    }, set: { color in update { $0.background = Self.components(color) } }))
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
                update {
                    $0.start = enabled ? start : nil
                    $0.end = enabled ? min(workspace.duration, start + 3) : nil
                }
            }))
            if let start = overlay.start {
                let duration = workspace.duration
                let end = min(duration, max(start, overlay.end ?? duration))
                editSlider("Start \(min(start, end).formatted(.number.precision(.fractionLength(2)))) s",
                           value: Binding(get: { min(start, end) }, set: { value in
                    update { $0.start = min(value, max(0, end - 0.01)) }
                }), in: 0...max(0.01, end), defaultValue: 0, resetTitle: "Start")
                editSlider("End \(end.formatted(.number.precision(.fractionLength(2)))) s",
                           value: Binding(get: { end }, set: { value in
                    update { $0.end = min(duration, max(start + 0.01, value)) }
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

    private func fontNames(_ current: String) -> [String] {
        let names = fonts.all
        return names.contains(current) ? names : ([current] + names)
    }

    private func axisScale(_ overlay: TextOverlay, key: WritableKeyPath<TextOverlay, Double?>) -> Binding<Double> {
        let scale = setting(overlay, key)
        return Binding(get: { scale.wrappedValue ?? 1 }, set: {
            scale.wrappedValue = $0 == 1 ? nil : $0
        })
    }

    private func setting<Value>(_ overlay: TextOverlay, _ key: WritableKeyPath<TextOverlay, Value>) -> Binding<Value> {
        Binding(get: {
            (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay)[keyPath: key]
        }, set: { value in
            update { $0[keyPath: key] = value }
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

    static func components(_ color: Color) -> OverlayColor {
        guard let value = NSColor(color).usingColorSpace(.sRGB) else { return .white }
        return OverlayColor(red: value.redComponent, green: value.greenComponent, blue: value.blueComponent, alpha: value.alphaComponent)
    }

    /// Continuous edits go through the grade directly, as before, so slider drags coalesce into one history entry.
    private func update(_ modify: (inout TextOverlay) -> Void) {
        guard let index = workspace.grade.textOverlays.firstIndex(where: { $0.id == overlayID }) else { return }
        modify(&workspace.grade.textOverlays[index])
    }
}

extension OverlayColor {
    var cgColorForApp: CGColor { CGColor(red: red, green: green, blue: blue, alpha: alpha) }
}
