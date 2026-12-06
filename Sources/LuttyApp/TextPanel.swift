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
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var presets = Presets()
    @MainActor private final class Presets: ObservableObject {
        @Published var adjusting: UUID?
        lazy var fontFamilies = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    private let commonFonts = TextOverlayMenu.commonFonts

    var body: some View {
        let selected = workspace.grade.textOverlays.first { $0.id == workspace.selectedTextOverlay }
        LuttyDisclosure("Text Presets", id: "text.presets", systemImage: "textformat") {
            fontChoices(selected)
            if let selected { placementChoices(selected) }
            VStack(alignment: .leading, spacing: 9) {
                ForEach(TextOverlay.Kind.allCases, id: \.self) { kind in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(rowTitle(kind))
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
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
        .resetAction(title: "Reset Text Style & Position",
                     detail: "Restore the selected text layer's default font, alignment and position.",
                     disabled: !workspace.canResetSelectedTextPresetStyle) {
            workspace.resetSelectedTextPresetStyle()
        }
        .paletteTarget(.textPresets)
        LuttyDisclosure("Text Layers", id: "text.layers", systemImage: "square.3.layers.3d") {
            LuttyPicker("Safe-Zone Guide", selection: workspace.safeZoneGuideBinding(),
                        choices: SafeZoneGuide.allCases.map { .init($0, $0.title) })
            if workspace.grade.textOverlays.isEmpty {
                Text("Add a preset to create a text layer.")
                    .font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            } else {
                let tokenContext = workspace.currentTextTokenContext
                let names = Self.layerNames(workspace.grade.textOverlays, context: tokenContext)
                let issuesByID: [UUID: [TextTokens.Issue]] = workspace.selection.map { asset in
                    Dictionary(
                        workspace.grade.textOverlays.map { ($0.id, workspace.visibleTextTokenIssues(for: $0, url: asset)) },
                        uniquingKeysWith: { first, _ in first }
                    )
                } ?? [:]
                let safeZoneOverlaps = workspace.safeZoneTextOverlaps(names: names)
                overlayRows(names: names, issuesByID: issuesByID)
                tokenIssueCallout(names: names, issuesByID: issuesByID)
                if !safeZoneOverlaps.isEmpty {
                    tokenIssueLines(safeZoneOverlaps)
                }
                Text("Double-click text in the preview, or right-click it or its layer, to adjust it. Drag text to move it, or drag a corner to resize. Hold Shift to scale each axis independently. Press Delete or use the menu to remove the selected layer.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .resetAction(title: "Clear Text Layers",
                     detail: "Remove all text layers from this item.",
                     disabled: workspace.selection == nil || workspace.grade.textOverlays.isEmpty) {
            workspace.clearTextOverlays()
        }
        .paletteTarget(.textLayers)
        .onAppear {
            if let asset = workspace.selection {
                workspace.ensureTextTokenMetadata(for: asset)
            }
        }
        .onChange(of: workspace.selection) { presets.adjusting = nil }
    }

    /// Topmost layer first, matching what a click in the preview reaches.
    private func overlayRows(names: [UUID: String], issuesByID: [UUID: [TextTokens.Issue]]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(workspace.grade.textOverlays.reversed()) { overlay in
                overlayRow(overlay, name: names[overlay.id] ?? overlay.kind.title, issues: issuesByID[overlay.id] ?? [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Text Layers")
    }

    @ViewBuilder
    private func tokenIssueCallout(names: [UUID: String], issuesByID: [UUID: [TextTokens.Issue]]) -> some View {
        if workspace.selection != nil {
            let selectedIssues = workspace.selectedTextOverlay.flatMap { issuesByID[$0] } ?? []
            if !selectedIssues.isEmpty {
                tokenIssueLines(selectedIssues.map(\.message))
            } else {
                let flagged = workspace.grade.textOverlays.reversed().compactMap { overlay -> (TextOverlay, [TextTokens.Issue])? in
                    let issues = issuesByID[overlay.id] ?? []
                    return issues.isEmpty ? nil : (overlay, issues)
                }
                if !flagged.isEmpty {
                    let messages = flagged.flatMap { overlay, issues in
                        let layerName = names[overlay.id] ?? overlay.kind.title
                        return issues.map { "\(layerName): \($0.message)" }
                    }
                    tokenIssueLines(messages)
                }
            }
        }
    }

    private func tokenIssueLines(_ messages: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private static func tooltipDetail(for issues: [TextTokens.Issue]) -> String {
        if issues.count <= 3 {
            return issues.map(\.message).joined(separator: "\n")
        }
        let head = issues.prefix(2).map(\.message)
        return (head + ["+ \(issues.count - 2) more token issues"]).joined(separator: "\n")
    }

    /// Row names by overlay. Layers with the same text are numbered from the bottom of the stack, so two "Name"
    /// layers read "Name 1" and "Name 2" in the list, the menus and VoiceOver.
    static func layerNames(_ overlays: [TextOverlay], context: TextTokenContext? = nil) -> [UUID: String] {
        let base = overlays.map { overlay in
            let resolved = firstNonEmptyLine(TextTokens.resolve(overlay.content, in: context).text)
            if !resolved.isEmpty { return resolved }
            let raw = firstNonEmptyLine(overlay.content)
            return raw.isEmpty ? overlay.kind.title : raw
        }
        return Dictionary(zip(overlays.map(\.id), EditorLabels.numbered(base)), uniquingKeysWith: { first, _ in first })
    }

    private static func firstNonEmptyLine(_ text: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return ""
    }

    private func overlayRow(_ overlay: TextOverlay, name: String, issues: [TextTokens.Issue]) -> some View {
        let selected = workspace.selectedTextOverlay == overlay.id
        let menu = TextOverlayMenu(workspace: workspace, overlayID: overlay.id) {
            workspace.selectedTextOverlay = overlay.id
            presets.adjusting = overlay.id
        }
        let choose = { workspace.selectedTextOverlay = overlay.id }
        let baseValue = overlay.enabled ? overlay.kind.title : overlay.kind.title + ", hidden"
        let accessibilityValue = issues.isEmpty
            ? baseValue
            : baseValue + ", " + issues.map(\.message).joined(separator: "; ")
        let rowButton = HStack(spacing: 6) {
            Image(systemName: overlay.enabled ? overlay.kind.layerSymbol : "eye.slash")
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 16)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            if !issues.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 30)
        .background { LuttyTheme.optionSurface(selected: selected) }
        .contentShape(Rectangle())
        .overlay {
            StyleTilePointer(single: { _ in choose() }, double: nil)
                .accessibilityHidden(true)
        }
        .contextMenu {
            TextOverlayMenuContent(entries: menu.entries)
        }
        .focusable()
        .onKeyPress(keys: [.return, .space]) { press in
            guard press.phase == .down else { return .ignored }
            choose()
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { choose() }
        .accessibilityAction(named: "Adjust Text") { menu.adjust() }
        .accessibilityAction(named: "Delete Text") { workspace.deleteTextOverlay(overlay.id) }

        return HStack(spacing: 6) {
            // Not a SwiftUI Button: a plain Button under the pointer kept a secondary click from reaching the row
            // menu. The primary click goes through the style tile's AppKit surface, which passes secondary and
            // Control-clicks on to the menu attached here. Keyboard focus, Return and Space, and the VoiceOver
            // button and actions are kept.
            if !issues.isEmpty {
                rowButton.optionTooltip("Text token issue", detail: Self.tooltipDetail(for: issues))
            } else {
                rowButton
            }

            LuttyIconMenu(title: "Text Actions for \(name)", systemImage: "ellipsis.circle",
                          detail: "The same actions appear when you right-click this layer or its text in the preview.") {
                TextOverlayMenuContent(entries: menu.entries)
            }
        }
        .popover(isPresented: Binding(get: { presets.adjusting == overlay.id }, set: { if !$0 { presets.adjusting = nil } }),
                 arrowEdge: popoverEdge) {
            TextOverlayEditor(workspace: workspace, overlayID: overlay.id)
        }
    }

    private func fontChoices(_ overlay: TextOverlay?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Font").font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                    .accessibilityAddTraits(.isHeader)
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
