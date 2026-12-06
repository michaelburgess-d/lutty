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

    /// Readable font family name for tooltips and menus (`UX-077`), replacing internal PostScript names.
    static func fontDisplayName(for fontName: String) -> String {
        switch fontName {
        case "Helvetica Neue": return "Helvetica Neue"
        case "AvenirNext-Medium": return "Avenir Next"
        case "Georgia": return "Georgia"
        case "Didot": return "Didot"
        case "Menlo-Regular": return "Menlo"
        case "SnellRoundhand": return "Snell Roundhand"
        default:
            return NSFont(name: fontName, size: 13)?.familyName ?? fontName
        }
    }

    static func alignmentDisplayName(_ alignment: TextOverlay.Alignment) -> String {
        switch alignment {
        case .left: "Left"
        case .center: "Centre"
        case .right: "Right"
        }
    }

    private struct Place {
        let title: String
        let point: CGPoint
        let alignment: TextOverlay.Alignment?
    }

    private static let positions = [
        Place(title: "Centre", point: CGPoint(x: 0.5, y: 0.5), alignment: nil),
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
            .action(Self.alignmentDisplayName(alignment), checked: overlay.alignment == alignment) {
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
        workspace.adjustTextOverlay(overlayID, label: label, modify)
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

/// Shared resolved/raw token content editor state machine (`UX-078`).
///
/// Used by both `TextPanel`'s Level 1 inline text editor and `TextOverlayEditor`'s `Adjust Text…` popover so
/// token resolution, raw editing, `Return`/`Space`, `Esc`, `Done`, focus loss, and issue badges behave identically.
struct TextTokenContentField: View {
    @ObservedObject var workspace: Workspace
    let overlayID: UUID
    var editorHeight: CGFloat = 62
    var focusRequest: TextInlineEditFocusBus.Request? = nil
    /// External signal from an Insert Token action so raw-template mode closes cleanly after insertion.
    var tokenInsertedSerial: Int = 0

    /// Raw template editing state. Uses `@StateObject` rather than `@State`, whose macro needs Xcode's plugins.
    @StateObject private var editorState = EditorState()
    @FocusState private var textFocused: Bool

    @MainActor
    private final class EditorState: ObservableObject {
        @Published var editingRawText = false
        var lastHandledFocusSerial = 0
        var pendingFocusSerial: Int?
        var pendingSelectAllSerial: Int?

        func cancelPendingFocus() {
            pendingFocusSerial = nil
            pendingSelectAllSerial = nil
        }
    }

    var body: some View {
        if let overlay = workspace.grade.textOverlays.first(where: { $0.id == overlayID }) {
            let tokenContext = workspace.currentTextTokenContext
            let resolution = TextTokens.resolve(overlay.content, in: tokenContext)
            let issues = workspace.selection.map { workspace.visibleTextTokenIssues(for: overlay, url: $0) } ?? resolution.issues
            let hasTokenEffect = resolution.text != overlay.content || !resolution.issues.isEmpty || TextTokens.containsTokens(overlay.content)
            let isLoadingMetadata = workspace.selection.map { workspace.isLoadingTextTokenMetadata(for: $0) } ?? false
            let resolvedTrimmedEmpty = resolution.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            VStack(alignment: .leading, spacing: 4) {
                if hasTokenEffect && !editorState.editingRawText {
                    ScrollView {
                        Group {
                            if isLoadingMetadata && resolvedTrimmedEmpty {
                                Text("Loading metadata…")
                                    .italic()
                                    .foregroundStyle(LuttyTheme.secondary)
                            } else if resolvedTrimmedEmpty {
                                Text("Empty on this item")
                                    .italic()
                                    .foregroundStyle(LuttyTheme.secondary)
                            } else {
                                Text(resolution.text)
                                    .foregroundStyle(LuttyTheme.primary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                    }
                    .frame(height: editorHeight)
                    .padding(4)
                    .luttyInputSurface()
                    .contentShape(Rectangle())
                    .onTapGesture { beginEditingRawText() }
                    .focusable()
                    .onKeyPress(keys: [.return, .space]) { press in
                        guard press.phase == .down else { return .ignored }
                        beginEditingRawText()
                        return .handled
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Overlay text")
                    .accessibilityValue(
                        isLoadingMetadata && resolvedTrimmedEmpty
                            ? "Loading metadata"
                            : (resolvedTrimmedEmpty ? "Empty on this item" : resolution.text)
                    )
                    .accessibilityHint("Contains tokens. Activate to edit the raw template.")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { beginEditingRawText() }

                    Text("Showing resolved text. Click to edit tokens.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                } else {
                    TextEditor(text: contentBinding(for: overlay))
                        .focused($textFocused)
                        .frame(height: editorHeight)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .luttyInputSurface()
                        .accessibilityLabel("Overlay text")
                        .onAppear {
                            if editorState.editingRawText {
                                let expectedSerial = editorState.pendingFocusSerial
                                DispatchQueue.main.async {
                                    guard editorState.editingRawText else { return }
                                    if let expectedSerial, editorState.pendingFocusSerial != expectedSerial { return }
                                    textFocused = true
                                }
                            }
                        }
                        .onChange(of: textFocused) { wasFocused, isFocused in
                            if isFocused {
                                editorState.editingRawText = true
                                editorState.pendingFocusSerial = nil
                                if let pendingSerial = editorState.pendingSelectAllSerial,
                                   pendingSerial == editorState.lastHandledFocusSerial {
                                    performPendingSelectAllIfNeeded(for: pendingSerial)
                                }
                            } else if wasFocused {
                                editorState.cancelPendingFocus()
                                editorState.editingRawText = false
                            }
                        }
                        .onKeyPress(.escape) {
                            guard editorState.editingRawText || textFocused else { return .ignored }
                            editorState.cancelPendingFocus()
                            textFocused = false
                            editorState.editingRawText = false
                            return .handled
                        }

                    if hasTokenEffect {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(
                                isLoadingMetadata && resolvedTrimmedEmpty
                                    ? "Loading metadata…"
                                    : (resolvedTrimmedEmpty ? "Resolved: empty on this item" : "Resolved: \(resolution.text)")
                            )
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(2)
                            Spacer(minLength: 4)
                            Button("Done") {
                                editorState.cancelPendingFocus()
                                textFocused = false
                                editorState.editingRawText = false
                            }
                            .buttonStyle(.borderless)
                            .font(LuttyTheme.secondaryFont)
                        }
                    }
                }

                if !issues.isEmpty {
                    ForEach(Array(issues.prefix(3).enumerated()), id: \.offset) { _, issue in
                        Label(issue.message, systemImage: "exclamationmark.triangle")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .onAppear {
                applyPendingFocusRequestIfNeeded()
            }
            .onDisappear {
                editorState.cancelPendingFocus()
            }
            .onChange(of: workspace.selection) {
                editorState.cancelPendingFocus()
                editorState.editingRawText = false
                textFocused = false
            }
            .onChange(of: overlayID) {
                editorState.cancelPendingFocus()
                editorState.editingRawText = false
                textFocused = false
                applyPendingFocusRequestIfNeeded()
            }
            .onChange(of: focusRequest) {
                applyPendingFocusRequestIfNeeded()
            }
            .onChange(of: tokenInsertedSerial) {
                editorState.cancelPendingFocus()
                textFocused = false
                editorState.editingRawText = false
            }
        }
    }

    private func beginEditingRawText() {
        editorState.cancelPendingFocus()
        editorState.editingRawText = true
    }

    private func applyPendingFocusRequestIfNeeded() {
        guard let req = focusRequest,
              req.overlayID == overlayID,
              req.serial != editorState.lastHandledFocusSerial else { return }
        editorState.lastHandledFocusSerial = req.serial
        editorState.pendingFocusSerial = req.serial
        editorState.pendingSelectAllSerial = req.selectAll ? req.serial : nil
        editorState.editingRawText = true
        TextInlineEditFocusBus.shared.consume(serial: req.serial)
        let expectedSerial = req.serial
        DispatchQueue.main.async {
            guard editorState.pendingFocusSerial == expectedSerial,
                  editorState.editingRawText else { return }
            if textFocused {
                editorState.pendingFocusSerial = nil
                performPendingSelectAllIfNeeded(for: expectedSerial)
            } else {
                textFocused = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    if editorState.pendingFocusSerial == expectedSerial, !textFocused {
                        editorState.cancelPendingFocus()
                    }
                }
            }
        }
    }

    private func performPendingSelectAllIfNeeded(for serial: Int) {
        guard editorState.pendingSelectAllSerial == serial,
              editorState.lastHandledFocusSerial == serial,
              textFocused else { return }
        editorState.pendingSelectAllSerial = nil
        DispatchQueue.main.async {
            guard textFocused,
                  editorState.lastHandledFocusSerial == serial,
                  editorState.editingRawText else { return }
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        }
    }

    private func contentBinding(for overlay: TextOverlay) -> Binding<String> {
        Binding(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).content },
            set: { value in
                guard let index = workspace.grade.textOverlays.firstIndex(where: { $0.id == overlayID }) else { return }
                workspace.grade.textOverlays[index].content = value
            }
        )
    }

    /// Shared helper to format a token menu entry with its live resolved preview (`UX-078`, `UX-079`).
    static func tokenMenuLabel(_ kind: TextTokens.Kind, context: TextTokenContext?) -> String {
        let token = "{\(kind.rawValue)}"
        let base = "\(kind.menuTitle) — \(token)"
        let resolved = TextTokens.resolve(token, in: context)
        guard !resolved.hasIssues, !resolved.text.isEmpty else { return base }
        let display = resolved.text.count > 28
            ? String(resolved.text.prefix(27)) + "…"
            : resolved.text
        return "\(base) (\(display))"
    }

    /// Shared helper to append a token as one undoable edit (`UX-078`, `UX-079`).
    @MainActor
    static func insertToken(_ kind: TextTokens.Kind, into overlayID: UUID, workspace: Workspace) {
        let token = "{\(kind.rawValue)}"
        workspace.adjustTextOverlay(overlayID, label: "Insert Text Token") { overlay in
            if let last = overlay.content.last, !last.isWhitespace && !last.isNewline {
                overlay.content.append(" ")
            }
            overlay.content.append(token)
        }
    }
}

/// The continuous text adjustments (content, size, colour, position, scale, timing) for one overlay.
/// Shown in a popover from the Text Layers row or from text in the preview.
struct TextOverlayEditor: View {
    @ObservedObject var workspace: Workspace
    let overlayID: UUID
    @StateObject private var fonts = FontFamilies()
    @StateObject private var tokenSignal = TokenSignal()

    @MainActor private final class TokenSignal: ObservableObject {
        @Published var insertedSerial = 0
    }

    @MainActor private final class FontFamilies: ObservableObject {
        lazy var all = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let overlay = workspace.grade.textOverlays.first(where: { $0.id == overlayID }) {
                let tokenContext = workspace.currentTextTokenContext
                let resolution = TextTokens.resolve(overlay.content, in: tokenContext)
                HStack(spacing: 6) {
                    Text(Self.headerTitle(overlay: overlay, resolvedText: resolution.text))
                        .font(LuttyTheme.sectionFont).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    LuttyIconMenu(title: "Insert Token", systemImage: "curlybraces",
                                  detail: "Insert a token filled from capture metadata or saved place names.") {
                        ForEach(TextTokens.Kind.allCases, id: \.self) { kind in
                            Button(TextTokenContentField.tokenMenuLabel(kind, context: tokenContext)) {
                                insertToken(kind)
                            }
                        }
                    }
                    LuttyIconMenu(title: "More Fonts", systemImage: "textformat.size",
                                  detail: "Current font: " + TextOverlayMenu.fontDisplayName(for: overlay.fontName)) {
                        ForEach(fontNames(overlay.fontName), id: \.self) { name in
                            Button(name) { update { $0.fontName = name } }
                        }
                    }
                    .accessibilityValue(TextOverlayMenu.fontDisplayName(for: overlay.fontName))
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
        .onAppear {
            if let asset = workspace.selection {
                workspace.ensureTextTokenMetadata(for: asset, force: true)
            }
        }
        .onChange(of: workspace.selection) {
            if let asset = workspace.selection {
                workspace.ensureTextTokenMetadata(for: asset, force: true)
            }
        }
    }

    private func editor(_ overlay: TextOverlay) -> some View {
        let defaults = overlay.presetID.flatMap(TextPreset.init(rawValue:))?.overlay() ?? TextOverlay(kind: overlay.kind)
        return VStack(alignment: .leading, spacing: 8) {
            TextTokenContentField(
                workspace: workspace,
                overlayID: overlayID,
                editorHeight: 62,
                tokenInsertedSerial: tokenSignal.insertedSerial
            )
            editSlider("Size", value: setting(overlay, \.fontScale), in: 0.015...0.25, defaultValue: defaults.fontScale)
            editSlider("Opacity", value: setting(overlay, \.opacity), in: 0...1, defaultValue: defaults.opacity)
            ColorPicker("Text colour", selection: colorBinding(overlay, \.color), supportsOpacity: false)
            editSlider("Horizontal", value: position(overlay, axis: \.x), in: 0...1, defaultValue: defaults.position.x)
            editSlider("Vertical", value: position(overlay, axis: \.y), in: 0...1, defaultValue: defaults.position.y)
            LuttyDisclosure("Canvas Scale", id: "text.canvasScale", level: .group, defaultExpanded: false) {
                VStack(alignment: .leading, spacing: 8) {
                    editSlider("Width", value: axisScale(overlay, key: \.scaleX), in: TextOverlay.canvasScaleRange,
                               defaultValue: 1)
                    editSlider("Height", value: axisScale(overlay, key: \.scaleY), in: TextOverlay.canvasScaleRange,
                               defaultValue: 1)
                }
            }
            .resetAction(title: "Reset Canvas Scale",
                         detail: "Reset width and height scale to 100%. ⌘Z restores it.",
                         disabled: abs((overlay.scaleX ?? 1) - 1) < 1e-6 && abs((overlay.scaleY ?? 1) - 1) < 1e-6) {
                workspace.resetTextOverlayCanvasScale(overlay.id)
            }
            if overlay.kind == .title {
                Toggle("Solid background", isOn: Binding(get: { overlay.background != nil }, set: { enabled in
                    update { $0.background = enabled ? .black : nil }
                }))
                if overlay.background != nil {
                    ColorPicker("Background colour", selection: Binding(get: {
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

    private func insertToken(_ kind: TextTokens.Kind) {
        tokenSignal.insertedSerial += 1
        TextTokenContentField.insertToken(kind, into: overlayID, workspace: workspace)
    }

    private static func headerTitle(overlay: TextOverlay, resolvedText: String) -> String {
        let resolved = firstNonEmptyLine(resolvedText)
        if !resolved.isEmpty { return resolved }
        let raw = firstNonEmptyLine(overlay.content)
        return raw.isEmpty ? overlay.kind.title : raw
    }

    private static func firstNonEmptyLine(_ text: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }
}

private extension TextTokens.Kind {
    var menuTitle: String {
        switch self {
        case .date: "Date"
        case .time: "Time"
        case .place: "Place"
        case .name: "File Name"
        case .camera: "Camera"
        case .index: "Index"
        case .title: "Title"
        }
    }
}

extension OverlayColor {
    var cgColorForApp: CGColor { CGColor(red: red, green: green, blue: blue, alpha: alpha) }
}
