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
        case .openingTitle: "Headline"
        case .blackCard: "On black"
        case .colorCard: "On violet"
        case .editorialTitle: "Serif headline"
        case .chapterTitle: "Section divider"
        case .endCard: "Closing credit"
        case .lowerThird: "Bottom left"
        case .centeredCaption: "Bottom centre"
        case .socialCaption: "Pill caption"
        case .subtitle: "Dialogue line"
        case .cornerNote: "Top left label"
        case .dateStamp: "{date}, top right"
        case .signature: "Name, lower right"
        case .copyright: "© lower right"
        case .stamp: "Centre mark"
        case .proofMark: "Proof overlay"
        case .studioMark: "Brand, lower left"
        }
    }
}

struct TextPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var focusBus = TextInlineEditFocusBus.shared
    @ObservedObject private var hoverHost = TextPresetHoverPreviewHost.shared
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var transcript: TranscriptController
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var presets = Presets()
    @FocusState private var focusedPreset: TextPreset?

    @MainActor private final class Presets: ObservableObject {
        @Published var adjusting: UUID?
        @Published var tokenInsertedSerial = 0
        lazy var fontFamilies = Array(Set(NSFontManager.shared.availableFontFamilies)).sorted()
    }

    private let commonFonts = TextOverlayMenu.commonFonts

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _transcript = ObservedObject(wrappedValue: workspace.transcript)
    }

    /// The Add Title tutorial expects a preset tile (VIDEO, AUDIO & TEXT tutorials).
    private var expectsAddTextTutorial: Bool {
        if case .addText = tutorials.expected { return true }
        return false
    }

    var body: some View {
        let selected = workspace.grade.textOverlays.first { $0.id == workspace.selectedTextOverlay }
        // section-inventory: header
        EditingScopeLine(workspace: workspace)
        LuttyDisclosure("Presets", id: "text.presets", systemImage: "textformat",
                        revealed: expectsAddTextTutorial) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(TextOverlay.Kind.allCases, id: \.self) { kind in
                    LargeIconMenu(rowTitle(kind), columns: 3, spacing: 5) {
                        ForEach(TextPreset.allCases.filter { $0.kind == kind }) { preset in
                            presetTile(preset)
                        }
                    }
                }
            }
            .disabled(workspace.selection == nil)
        }
        .resetAction(title: "Reset Text Style",
                     detail: "Resets the selected layer's font, alignment and position to its preset. ⌘Z restores them.",
                     disabled: !workspace.canResetSelectedTextPresetStyle) {
            workspace.resetSelectedTextPresetStyle()
        }
        .accessibilityHint("Add a title, caption or watermark.")
        .paletteTarget(.textPresets)

        LuttyDisclosure("Text Layers", id: "text.layers", systemImage: "square.3.layers.3d",
                        detail: textLayersDetail,
                        revealed: [.editText, .moveText, .textTiming].contains(tutorials.expected)) {
            if workspace.grade.textOverlays.isEmpty {
                LuttyRowNote(
                    "Choose a title, caption or watermark above. Text can fill in each file's date, place or name: use Insert Token while editing.",
                    font: LuttyTheme.secondaryFont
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

                overlayRows(names: names, issuesByID: issuesByID)
                if let selected {
                    inlineEditor(selected, tokenContext: tokenContext)
                }
                if !safeZoneOverlaps.isEmpty {
                    safeZoneOverlapCallout(overlaps: safeZoneOverlaps)
                }
                LuttyRowNote("Drag text in the preview to move it; drag a corner to resize. Double-click to type; right-click for more.",
                             font: LuttyTheme.captionFont)
            }
        }
        .resetAction(title: "Remove All Text Layers",
                     detail: "Removes every text layer from this file. ⌘Z brings them back.",
                     disabled: workspace.selection == nil || workspace.grade.textOverlays.isEmpty) {
            workspace.clearTextOverlays()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .textLayers,
            disabled: workspace.selection == nil || !workspace.grade.textOverlays.contains(where: \.enabled),
            help: "Toggle Before/After for Text Layers."
        ) {
            workspace.toggleSectionCompare(.textLayers)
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

        TranscriptInspectorSection(workspace: workspace, transcript: transcript)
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
            .tutorialTarget(.editText)

            LuttyFlowLayout(spacing: 6, rowSpacing: 6) {
                LuttyTitleMenu(
                    "Insert Token",
                    systemImage: "curlybraces",
                    detail: "Insert a token filled from capture metadata or saved place names."
                ) {
                    ForEach(TextTokens.Kind.allCases, id: \.self) { kind in
                        Button(TextTokenContentField.tokenMenuLabel(kind, context: tokenContext)) {
                            presets.tokenInsertedSerial += 1
                            TextTokenContentField.insertToken(kind, into: overlay.id, workspace: workspace)
                        }
                    }
                }
                .fixedSize()

                LuttyIconButton(
                    title: "Type on Picture",
                    systemImage: "character.cursor.ibeam",
                    detail: "Type these words where the picture shows them. Press Escape to finish.",
                    showsTitle: true
                ) {
                    workspace.typeOnPicture(overlay.id)
                }
                .disabled(workspace.multiPreviewEffective)
                .accessibilityIdentifier("lutty.text.typeOnPicture")

                LuttyIconButton(
                    title: workspace.isEditingTextOnCanvas ? "Done on Canvas" : "Move on Canvas",
                    systemImage: "hand.point.up.left",
                    detail: workspace.isEditingTextOnCanvas
                        ? "Finish direct on-canvas text dragging and resizing."
                        : "Enable direct on-canvas dragging and corner resizing for this text layer.",
                    prominent: workspace.isEditingTextOnCanvas,
                    showsTitle: true
                ) {
                    workspace.selectedTextOverlay = overlay.id
                    workspace.isEditingTextOnCanvas.toggle()
                }
                .accessibilityIdentifier("lutty.text.editOnCanvas")

                LuttyIconButton(title: "Adjust Text…", systemImage: "slider.horizontal.3",
                                detail: "Edit text colour, exact position, canvas scale, background and timing.",
                                showsTitle: true) {
                    workspace.selectedTextOverlay = overlay.id
                    presets.adjusting = overlay.id
                }
                .tutorialTarget(.moveText)
            }

            fontSection(overlay)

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

            LuttyDivider()

            backingAndStyleGroup(overlay)

            if workspace.isVideo, workspace.duration > 0 {
                LuttyDivider()
                videoTimingAndAnimationGroup(overlay)
            }
        }
        .padding(.bottom, 4)
    }

    // MARK: - Backing & Style (`Plan 112`)

    private func backingAndStyleGroup(_ overlay: TextOverlay) -> some View {
        let current = workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay
        let backingStyleBinding = Binding<TextBackingStyle>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).backingStyle },
            set: { next in
                workspace.adjustTextOverlay(overlay.id, label: "Change Text Backing") {
                    $0.backingStyle = next
                }
            }
        )
        let backingOpacityBinding = Binding<Double>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).backingOpacity },
            set: { next in
                workspace.adjustTextOverlay(overlay.id, label: "Adjust Backing Opacity") {
                    $0.backingOpacity = next
                }
            }
        )
        let backingColorBinding = Binding<Color>(
            get: {
                let live = workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay
                let resolved = live.backingColor.flatMap(OverlayColor.init(hex:))
                    ?? TextBackingRenderer.defaultBackingColor
                return Color(cgColor: resolved.cgColorForApp)
            },
            set: { color in
                let hex = Self.hexString(from: color)
                workspace.adjustTextOverlay(overlay.id, label: "Change Backing Colour") {
                    $0.backingColor = hex
                }
            }
        )
        let accentColorBinding = Binding<Color>(
            get: {
                let live = workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay
                let resolved = live.accentColor.flatMap(OverlayColor.init(hex:))
                    ?? TextBackingRenderer.defaultAccentColor
                return Color(cgColor: resolved.cgColorForApp)
            },
            set: { color in
                let hex = Self.hexString(from: color)
                workspace.adjustTextOverlay(overlay.id, label: "Change Accent Colour") {
                    $0.accentColor = hex
                }
            }
        )

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel("Backing & Style")

            LuttyPicker(
                "Backing",
                selection: backingStyleBinding,
                choices: TextBackingStyle.allCases.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Text backing style"
            )
            .accessibilityIdentifier("lutty.text.backingStyle")
            .optionTooltip(
                "Backing",
                detail: "Add a rounded pill, lower-third bar with accent stripe, or frosted glass backing behind the text."
            )

            if current.backingStyle != .none {
                LuttyInlineSliderRow(
                    title: "Backing Opacity",
                    value: backingOpacityBinding,
                    range: 0...1,
                    resetTo: 0.78,
                    unit: .percent(),
                    readout: { $0.formatted(.percent.precision(.fractionLength(0))) },
                    onEditingChanged: workspace.sliderEditing
                )
                .accessibilityIdentifier("lutty.text.backingOpacity")

                LuttyFormRow("Backing Colour") {
                    ColorPicker("Backing Colour", selection: backingColorBinding, supportsOpacity: false).labelsHidden()
                }
                .font(LuttyTheme.secondaryFont)
                .accessibilityIdentifier("lutty.text.backingColor")

                if current.backingStyle == .lowerThirdBar {
                    LuttyFormRow("Accent Colour") {
                        ColorPicker("Accent Colour", selection: accentColorBinding, supportsOpacity: false).labelsHidden()
                    }
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityIdentifier("lutty.text.accentColor")
                }
            }
        }
    }

    // MARK: - Video Timing & Animation (`Plan 112`)

    private func videoTimingAndAnimationGroup(_ overlay: TextOverlay) -> some View {
        let current = workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay
        let clipDuration = max(0.1, workspace.duration)
        let hasRange = current.start != nil || current.end != nil
        let effectiveStart = max(0, min(clipDuration, current.start ?? 0))
        let effectiveEnd = max(effectiveStart, min(clipDuration, current.end ?? clipDuration))
        let spanDuration = max(0, effectiveEnd - effectiveStart)
        let defaultSpan = LuttySettings.shared.titleDefaultDurationSeconds

        let enterAnimBinding = Binding<TextAnimationKind>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).enterAnimation },
            set: { next in
                workspace.adjustTextOverlay(overlay.id, label: "Change Enter Animation") {
                    $0.enterAnimation = next
                }
            }
        )
        let enterDurationBinding = Binding<Double>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).enterDuration },
            set: { next in
                workspace.adjustTextOverlay(overlay.id, label: "Adjust Enter Duration") {
                    $0.enterDuration = next
                }
            }
        )
        let exitAnimBinding = Binding<TextAnimationKind>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).exitAnimation },
            set: { next in
                workspace.adjustTextOverlay(overlay.id, label: "Change Exit Animation") {
                    $0.exitAnimation = next
                }
            }
        )
        let exitDurationBinding = Binding<Double>(
            get: { (workspace.grade.textOverlays.first { $0.id == overlay.id } ?? overlay).exitDuration },
            set: { next in
                workspace.adjustTextOverlay(overlay.id, label: "Adjust Exit Duration") {
                    $0.exitDuration = next
                }
            }
        )

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            LuttyGroupLabel("Video Timing & Animation", detail: hasRange ? nil : "Whole clip")

            HStack(spacing: 10) {
                timingReadoutItem("In", value: LuttyTimeFormat.tenths(effectiveStart))
                timingReadoutItem("Out", value: LuttyTimeFormat.tenths(effectiveEnd))
                timingReadoutItem(
                    "Duration",
                    value: String(format: "%.1f s", locale: Locale(identifier: "en_US_POSIX"), spanDuration)
                )
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                "In \(LuttyTimeFormat.tenths(effectiveStart)), Out \(LuttyTimeFormat.tenths(effectiveEnd)), Duration \(String(format: "%.1f", spanDuration)) seconds"
            )
            .accessibilityIdentifier("lutty.text.timingReadout")

            LuttyFlowLayout(spacing: 5, rowSpacing: 5) {
                Button("In = Playhead") {
                    let nextStart = max(0, min(clipDuration - 0.1, workspace.playhead))
                    let nextEnd: Double
                    if let existingEnd = current.end, existingEnd > nextStart + 0.05 {
                        nextEnd = min(clipDuration, existingEnd)
                    } else {
                        nextEnd = min(clipDuration, nextStart + defaultSpan)
                    }
                    workspace.adjustTextOverlay(overlay.id, label: "Set Text In Point") {
                        $0.start = nextStart
                        $0.end = max(nextStart + 0.1, nextEnd)
                    }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Set In point to playhead")
                .accessibilityIdentifier("lutty.text.inPlayhead")
                .optionTooltip("In = Playhead", detail: "Start showing this text at the current playhead time.")

                Button("Out = Playhead") {
                    let nextEnd = max(0.1, min(clipDuration, workspace.playhead))
                    let nextStart: Double
                    if let existingStart = current.start, existingStart < nextEnd - 0.05 {
                        nextStart = max(0, existingStart)
                    } else {
                        nextStart = max(0, nextEnd - defaultSpan)
                    }
                    workspace.adjustTextOverlay(overlay.id, label: "Set Text Out Point") {
                        $0.start = min(nextStart, max(0, nextEnd - 0.1))
                        $0.end = nextEnd
                    }
                }
                .buttonStyle(LuttyButtonStyle(compact: true))
                .accessibilityLabel("Set Out point to playhead")
                .accessibilityIdentifier("lutty.text.outPlayhead")
                .optionTooltip("Out = Playhead", detail: "Hide this text at the current playhead time.")

                Button("Whole Clip") {
                    workspace.adjustTextOverlay(overlay.id, label: "Show Text Whole Clip") {
                        $0.start = nil
                        $0.end = nil
                    }
                }
                .buttonStyle(LuttyButtonStyle(prominent: !hasRange, compact: true))
                .disabled(!hasRange)
                .accessibilityLabel("Show text across the whole clip")
                .accessibilityIdentifier("lutty.text.wholeClip")
                .optionTooltip("Whole Clip", detail: "Keep this text visible from the start to the end of the clip.")
            }
            .tutorialTarget(.textTiming)

            if hasRange {
                let maxIn = max(0.0, effectiveEnd - 0.1)
                let minOut = min(clipDuration, effectiveStart + 0.1)
                if maxIn > 0.01 {
                    LuttySlider(
                        title: "In",
                        value: Binding(
                            get: { min(maxIn, effectiveStart) },
                            set: { nextStart in
                                let clamped = max(0, min(maxIn, nextStart))
                                workspace.adjustTextOverlay(overlay.id, label: "Adjust Text In Point") {
                                    $0.start = clamped
                                    if $0.end == nil { $0.end = clipDuration }
                                }
                            }
                        ),
                        range: 0...maxIn,
                        step: 0.1,
                        readout: LuttyTimeFormat.tenths(effectiveStart),
                        accessibilityTitle: "Text In time"
                    )
                    .accessibilityIdentifier("lutty.text.inSlider")
                }

                if clipDuration > minOut + 0.01 {
                    LuttySlider(
                        title: "Out",
                        value: Binding(
                            get: { max(minOut, effectiveEnd) },
                            set: { nextEnd in
                                let clamped = max(minOut, min(clipDuration, nextEnd))
                                workspace.adjustTextOverlay(overlay.id, label: "Adjust Text Out Point") {
                                    if $0.start == nil { $0.start = 0 }
                                    $0.end = clamped
                                }
                            }
                        ),
                        range: minOut...clipDuration,
                        step: 0.1,
                        readout: LuttyTimeFormat.tenths(effectiveEnd),
                        accessibilityTitle: "Text Out time"
                    )
                    .accessibilityIdentifier("lutty.text.outSlider")
                }
            }

            LuttyPicker(
                "Enter Animation",
                selection: enterAnimBinding,
                choices: TextAnimationKind.allCases.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Enter animation"
            )
            .accessibilityIdentifier("lutty.text.enterAnimation")

            if current.enterAnimation != .none {
                LuttySlider(
                    title: "Enter Duration",
                    value: enterDurationBinding,
                    range: 0.1...2.0,
                    step: 0.05,
                    readout: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), current.enterDuration),
                    resetTo: 0.35,
                    accessibilityTitle: "Enter animation duration",
                    defaultLabel: "0.35 s"
                )
                .accessibilityIdentifier("lutty.text.enterDuration")
            }

            LuttyPicker(
                "Exit Animation",
                selection: exitAnimBinding,
                choices: TextAnimationKind.allCases.map { LuttyChoice($0, $0.displayName) },
                accessibilityTitle: "Exit animation"
            )
            .accessibilityIdentifier("lutty.text.exitAnimation")

            if current.exitAnimation != .none {
                LuttySlider(
                    title: "Exit Duration",
                    value: exitDurationBinding,
                    range: 0.1...2.0,
                    step: 0.05,
                    readout: String(format: "%.2f s", locale: Locale(identifier: "en_US_POSIX"), current.exitDuration),
                    resetTo: 0.30,
                    accessibilityTitle: "Exit animation duration",
                    defaultLabel: "0.30 s"
                )
                .accessibilityIdentifier("lutty.text.exitDuration")
            }
        }
    }

    private func timingReadoutItem(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(LuttyTheme.microFont)
                .foregroundStyle(LuttyTheme.secondary)
            Text(value)
                .font(LuttyTheme.captionFont.monospacedDigit().weight(.medium))
                .foregroundStyle(LuttyTheme.primary)
        }
    }

    private static func hexString(from color: Color) -> String {
        let comp = TextOverlayEditor.components(color)
        let r = Int((min(1, max(0, comp.red)) * 255).rounded())
        let g = Int((min(1, max(0, comp.green)) * 255).rounded())
        let b = Int((min(1, max(0, comp.blue)) * 255).rounded())
        return String(format: "#%02X%02X%02X", locale: Locale(identifier: "en_US_POSIX"), r, g, b)
    }

    // MARK: - Safe-Zone Overlap Callout (UX-078)

    private func safeZoneOverlapCallout(overlaps: [String]) -> some View {
        let isGuideOn = workspace.layout.safeZoneGuide != .off
        let resolvedGuide = workspace.layout.safeZoneGuide.resolved(forExportPreset: workspace.activeExportBaseTarget.rawValue)
        let countLabel = overlaps.count == 1 ? "1 layer may be covered" : "\(overlaps.count) layers may be covered"
        let header = "Guide: \(resolvedGuide.title) — \(countLabel)"
        return LuttyBanner(
            severity: .warning,
            title: header,
            message: overlaps.joined(separator: "\n"),
            actionTitle: isGuideOn ? "Hide Safe-Zone Guide" : "Show Safe-Zone Guide",
            action: {
                workspace.setSafeZoneGuide(isGuideOn ? .off : .followExportPreset)
            },
            dismissal: .whileTrue("Clears when no text is under the app’s buttons.")
        )
        .accessibilityIdentifier("lutty.text.safeZoneOverlapCallout")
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
                LuttyStatusPill("Placeholder", tint: LuttyTheme.secondary)
            }
            if !issues.isEmpty {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.warning)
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

        return HStack(spacing: 4) {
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

            LuttyIconButton(
                title: "Delete \(name)",
                systemImage: "trash",
                detail: "Removes this text layer. ⌘Z brings it back.",
                shortcut: workspace.selectedTextOverlay == overlay.id ? .deleteOverlay : nil,
                role: .destructive
            ) {
                workspace.deleteTextOverlay(overlay.id)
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

    // MARK: - Font Section (inside Text Layers inline editor, Plan 100)

    private func fontSection(_ overlay: TextOverlay) -> some View {
        let readableCurrent = TextOverlayMenu.fontDisplayName(for: overlay.fontName)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                LuttyGroupLabel("Font", detail: readableCurrent)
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
        return LargeIconButton(
            title: preset.tileTitle,
            systemImage: preset.icon,
            isSelected: isPreviewing,
            size: .compact
        ) {
            hoverHost.cancel()
            workspace.addTextOverlay(preset)
            if workspace.selectedTextOverlay != nil {
                LuttySectionRegistry.open("text.layers")
            }
        }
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
        .optionTooltip(preset.title, detail: preset.tileSubtitle + ". Hover to preview; click to add.",
                       action: preset == .centeredCaption ? .addText : preset == .signature ? .addWatermark : nil)
        .tutorialTarget(.addText(preset))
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
