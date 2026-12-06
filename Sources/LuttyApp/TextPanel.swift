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

    /// Purpose-first subtitles in British English (`UX-077`, `UX-079`, `O-12`).
    var tileSubtitle: String {
        switch self {
        case .openingTitle: "Headline over picture"
        case .blackCard: "Title on black"
        case .colorCard: "Title on violet"
        case .editorialTitle: "Serif magazine headline"
        case .chapterTitle: "Section divider on teal"
        case .endCard: "Closing credit on black"
        case .lowerThird: "Name and role, bottom left"
        case .centeredCaption: "One line, bottom centre"
        case .subtitle: "Dialogue, bottom centre"
        case .cornerNote: "Place or label, top left"
        case .dateStamp: "Capture date · {date}, top right"
        case .signature: "Your name, bottom right"
        case .copyright: "© line, bottom right"
        case .stamp: "Translucent centre mark"
        case .proofMark: "Large translucent marker"
        case .studioMark: "Brand label, bottom left"
        }
    }
}

struct TextPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var focusBus = TextInlineEditFocusBus.shared
    @ObservedObject private var hoverHost = TextPresetHoverPreviewHost.shared
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var presets = Presets()
    @FocusState private var focusedPreset: TextPreset?

    @MainActor private final class Presets: ObservableObject {
        @Published var adjusting: UUID?
        @Published var tokenInsertedSerial = 0
        lazy var fontFamilies = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    private let commonFonts = TextOverlayMenu.commonFonts

    var body: some View {
        let selected = workspace.grade.textOverlays.first { $0.id == workspace.selectedTextOverlay }
        LuttyDisclosure("Add Text", id: "text.presets", systemImage: "textformat") {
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

            fontSection(selected)
        }
        .resetAction(title: "Reset Text Style",
                     detail: "Resets the selected layer's font, alignment and position to its preset. ⌘Z restores them.",
                     disabled: !workspace.canResetSelectedTextPresetStyle) {
            workspace.resetSelectedTextPresetStyle()
        }
        .accessibilityHint("Add a title, caption or watermark, or choose the font for the selected text layer.")
        .paletteTarget(.textPresets)

        LuttyDisclosure("Text Layers", id: "text.layers", systemImage: "square.3.layers.3d",
                        detail: textLayersDetail) {
            if workspace.grade.textOverlays.isEmpty {
                LuttyRowNote(
                    "Add a title, caption or watermark above. Text can fill in each file's date, place or name: use Insert Token while editing.",
                    font: LuttyTheme.bodyFont
                )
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

                if let selected {
                    inlineEditor(selected, tokenContext: tokenContext)
                }

                overlayRows(names: names, issuesByID: issuesByID)
                tokenIssueCallout(names: names, issuesByID: issuesByID)
                if !safeZoneOverlaps.isEmpty {
                    safeZoneOverlapCallout(overlaps: safeZoneOverlaps)
                }
                LuttyRowNote("Drag text in the preview to move it; drag a corner to resize. Right-click for more.",
                             font: LuttyTheme.captionFont)
            }
        }
        .resetAction(title: "Remove All Text Layers",
                     detail: "Removes every text layer from this file. ⌘Z brings them back.",
                     disabled: workspace.selection == nil || workspace.grade.textOverlays.isEmpty) {
            workspace.clearTextOverlays()
        }
        .accessibilityHint("Edit the selected text layer's words, size, opacity and alignment, or manage all layers.")
        .paletteTarget(.textLayers)
        .onAppear {
            hoverHost.bind(workspace: workspace)
            if let asset = workspace.selection {
                workspace.ensureTextTokenMetadata(for: asset)
            }
        }
        .onChange(of: workspace.selection) {
            presets.adjusting = nil
            hoverHost.cancel()
            focusBus.clear()
        }
        .onChange(of: focusedPreset) { previous, current in
            if let previous, previous != current {
                hoverHost.end(previous)
            }
            if let current, workspace.selection != nil {
                hoverHost.schedule(current, workspace: workspace)
            }
        }
        .onDisappear {
            hoverHost.cancel()
            focusBus.clear()
        }
    }

    private var textLayersDetail: String? {
        let count = workspace.grade.textOverlays.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 layer" : "\(count) layers"
    }

    // MARK: - Inline Level 1 Text Editor (UX-078, UX-079)

    private func inlineEditor(_ overlay: TextOverlay, tokenContext: TextTokenContext?) -> some View {
        let defaults = overlay.presetID.flatMap(TextPreset.init(rawValue:))?.overlay() ?? TextOverlay(kind: overlay.kind)
        let alignmentBinding = Binding<TextOverlay.Alignment>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).alignment },
            set: { alignment in
                workspace.adjustTextOverlay(overlay.id, label: "Align Text") { $0.alignment = alignment }
            }
        )
        let sizeBinding = Binding<Double>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).fontScale },
            set: { value in update(overlay.id) { $0.fontScale = value } }
        )
        let opacityBinding = Binding<Double>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).opacity },
            set: { value in update(overlay.id) { $0.opacity = value } }
        )
        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            TextTokenContentField(
                workspace: workspace,
                overlayID: overlay.id,
                editorHeight: 56,
                focusRequest: focusBus.request,
                tokenInsertedSerial: presets.tokenInsertedSerial
            )

            HStack(spacing: 6) {
                Menu {
                    ForEach(TextTokens.Kind.allCases, id: \.self) { kind in
                        Button(TextTokenContentField.tokenMenuLabel(kind, context: tokenContext)) {
                            presets.tokenInsertedSerial += 1
                            TextTokenContentField.insertToken(kind, into: overlay.id, workspace: workspace)
                        }
                    }
                } label: {
                    Label("Insert Token", systemImage: "curlybraces")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 8)
                        .frame(minHeight: LuttyTheme.formControlHeight)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                        .contentShape(Rectangle())
                }
                .menuIndicator(.hidden)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .fixedSize()
                .accessibilityLabel("Insert Token")
                .optionTooltip("Insert Token",
                               detail: "Insert a token filled from capture metadata or saved place names.")

                Spacer(minLength: 4)

                LuttyIconButton(title: "Adjust Text…", systemImage: "slider.horizontal.3",
                                detail: "Edit text colour, exact position, canvas scale, background and timing.",
                                showsTitle: true) {
                    workspace.selectedTextOverlay = overlay.id
                    presets.adjusting = overlay.id
                }
            }

            LuttyInlineSliderRow(
                title: "Size",
                value: sizeBinding,
                range: 0.015...0.25,
                resetTo: defaults.fontScale,
                unit: .percent(),
                readout: { $0.formatted(.percent.precision(.fractionLength(1))) },
                onEditingChanged: workspace.sliderEditing
            )

            LuttyInlineSliderRow(
                title: "Opacity",
                value: opacityBinding,
                range: 0...1,
                resetTo: defaults.opacity,
                unit: .percent(),
                readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                onEditingChanged: workspace.sliderEditing
            )

            LuttySegments(
                title: "Alignment",
                selection: alignmentBinding,
                choices: TextOverlay.Alignment.allCases.map { LuttyChoice($0, TextOverlayMenu.alignmentDisplayName($0)) },
                showsTitle: true,
                symbol: alignmentIcon,
                detail: { alignment in
                    switch alignment {
                    case .left: "Align text to the left edge."
                    case .center: "Centre text horizontally."
                    case .right: "Align text to the right edge."
                    }
                }
            )

            if workspace.isVideo, workspace.duration > 0 {
                compactTimingRow(overlay)
            }
        }
        .padding(.bottom, 4)
    }

    private func compactTimingRow(_ overlay: TextOverlay) -> some View {
        let duration = workspace.duration
        let hasRange = overlay.start != nil || overlay.end != nil
        let start = max(0, min(duration, overlay.start ?? 0))
        let end = max(start, min(duration, overlay.end ?? duration))
        let summary = hasRange
            ? "Shows \(Self.formatCompactTime(start))–\(Self.formatCompactTime(end))"
            : "Shows throughout"
        return HStack(spacing: 6) {
            Text(summary)
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
            Spacer(minLength: 4)
            if hasRange {
                Button("Show throughout") {
                    workspace.adjustTextOverlay(overlay.id, label: "Text Timing") {
                        $0.start = nil
                        $0.end = nil
                    }
                }
                .buttonStyle(.borderless)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.accent)
                .optionTooltip("Show Throughout", detail: "Keep this text visible across the whole clip. ⌘Z restores its range.")
            } else {
                Button("At playhead") {
                    let playheadStart = min(workspace.playhead, max(0, duration - 0.05))
                    let defaultSpan = LuttySettings.shared.titleDefaultDurationSeconds
                    workspace.adjustTextOverlay(overlay.id, label: "Text Timing") {
                        $0.start = playheadStart
                        $0.end = min(duration, playheadStart + defaultSpan)
                    }
                }
                .buttonStyle(.borderless)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.accent)
                .optionTooltip("Show at Playhead", detail: "Limit this text to a short window starting at the current playhead. ⌘Z restores it.")
            }
        }
    }

    private static func formatCompactTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let total = Int(clamped.rounded())
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    // MARK: - Safe-Zone Overlap Callout (UX-078)

    private func safeZoneOverlapCallout(overlaps: [String]) -> some View {
        let resolvedGuide = workspace.layout.safeZoneGuide.resolved(forExportPreset: workspace.activeExportBaseTarget.rawValue)
        let countLabel = overlaps.count == 1 ? "1 layer may be covered" : "\(overlaps.count) layers may be covered"
        let header = "Guide: \(resolvedGuide.title) — \(countLabel)"
        return VStack(alignment: .leading, spacing: 4) {
            Label(header, systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            tokenIssueLines(overlaps)
        }
    }

    // MARK: - Layer Rows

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
        let isPlaceholder = overlay.isPlaceholderText
        let menu = TextOverlayMenu(workspace: workspace, overlayID: overlay.id) {
            workspace.selectedTextOverlay = overlay.id
            presets.adjusting = overlay.id
        }
        let choose = { workspace.selectedTextOverlay = overlay.id }
        var valueParts = [overlay.enabled ? overlay.kind.title : overlay.kind.title + ", hidden"]
        if isPlaceholder { valueParts.append("placeholder") }
        if !issues.isEmpty { valueParts.append(issues.map(\.message).joined(separator: "; ")) }
        let accessibilityValue = valueParts.joined(separator: ", ")

        let rowButton = HStack(spacing: 6) {
            Image(systemName: overlay.enabled ? overlay.kind.layerSymbol : "eye.slash")
                .foregroundStyle(LuttyTheme.secondary)
                .frame(width: 16)
            Text(name).lineLimit(1)
            Spacer(minLength: 4)
            if isPlaceholder {
                Text("Placeholder")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .strokeBorder(LuttyTheme.divider)
                    }
            }
            if !issues.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(LuttyTheme.captionFont)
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
        .luttyContextMenu {
            menu.nsMenu()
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
            } else if isPlaceholder {
                rowButton.optionTooltip(name, detail: "Still uses default placeholder text. Edit the words above before exporting.")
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

    // MARK: - Font Section (UX-077: below groups, dimmed single line when no layer selected)

    @ViewBuilder
    private func fontSection(_ overlay: TextOverlay?) -> some View {
        if let overlay {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Font").font(LuttyTheme.secondaryFont.weight(.semibold)).foregroundStyle(LuttyTheme.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    let readableCurrent = TextOverlayMenu.fontDisplayName(for: overlay.fontName)
                    LuttyIconMenu(title: "More Fonts", systemImage: "textformat.size",
                                  detail: "Current font: " + readableCurrent) {
                        ForEach(fonts(overlay.fontName), id: \.self) { name in
                            Button(name) { update(overlay.id) { $0.fontName = name } }
                        }
                    }
                    .accessibilityValue(readableCurrent)
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 3), spacing: 4) {
                    ForEach(commonFonts, id: \.0) { label, font in
                        let familyName = TextOverlayMenu.fontDisplayName(for: font)
                        Button {
                            update(overlay.id) { $0.fontName = font }
                        } label: {
                            Text(label)
                                .font(.custom(font, size: 16))
                                .lineLimit(1)
                                .minimumScaleFactor(0.7)
                                .frame(maxWidth: .infinity)
                                .frame(height: 30)
                                .background { LuttyTheme.optionSurface(selected: overlay.fontName == font) }
                        }
                        .buttonStyle(.plain)
                        .optionTooltip(label, detail: familyName)
                        .accessibilityLabel(familyName)
                        .accessibilityAddTraits(overlay.fontName == font ? .isSelected : [])
                    }
                }
            }
        } else {
            Text("Font — add or select text first")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .opacity(0.72)
                .accessibilityLabel("Font. Add or select text first.")
        }
    }

    // MARK: - Add Text Groups & Tiles (UX-077)

    private func rowTitle(_ kind: TextOverlay.Kind) -> String {
        switch kind {
        case .title: "Titles"
        case .text: "Captions & Labels"
        case .watermark: "Watermarks"
        }
    }

    private func presetTile(_ preset: TextPreset) -> some View {
        let isPreviewing = hoverHost.activePreset == preset
        return Button {
            hoverHost.cancel()
            workspace.addTextOverlay(preset)
            if workspace.selectedTextOverlay != nil {
                LuttySectionRegistry.open("text.layers")
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: preset.icon)
                    .font(LuttyTheme.bodyFont.weight(.medium))
                    .foregroundStyle(isPreviewing ? LuttyTheme.accent : LuttyTheme.secondary)
                LuttyOptionLabel(title: preset.tileTitle, subtitle: preset.tileSubtitle)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 78)
            .background { LuttyTheme.optionSurface(selected: isPreviewing) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focusedPreset, equals: preset)
        .hoverPreview(hoverHost.scheduler, item: preset) {
            workspace.page == .text && workspace.selection != nil
        }
        .onKeyPress(.escape) {
            guard hoverHost.hasActivePreview || hoverHost.scheduler.pending != nil else { return .ignored }
            hoverHost.cancel()
            return .handled
        }
        .accessibilityLabel(preset.title)
        .optionTooltip(preset.title, detail: preset.tileSubtitle + ". Hover to preview; click to add.")
    }

    private func alignmentIcon(_ alignment: TextOverlay.Alignment) -> String {
        switch alignment {
        case .left: "text.alignleft"
        case .center: "text.aligncenter"
        case .right: "text.alignright"
        }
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
