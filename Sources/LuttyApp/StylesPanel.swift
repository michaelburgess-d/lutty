import LuttyCore
import SwiftUI

struct StylesPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var paletteJump: PaletteJumpModel
    @AppStorage("LuttyStylesShowPresets") private var showPresets = true
    @AppStorage("LuttyStylesShowControls") private var showControls = true
    @AppStorage("LuttyStylesShowLayers") private var showLayers = true
    @AppStorage("LuttyStylesShowAdjustments") private var showSource = false
    @AppStorage("LuttyStyleAutoMethod") private var autoMethod = StyleAutoMethod.standard
    @FocusState private var searchFocused: Bool

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _paletteJump = ObservedObject(wrappedValue: workspace.paletteJump)
    }

    var body: some View {
        // Style Layers comes first and stays short: its rows, then the selected layer's settings only when opened
        // or while painting. The stack, its order and any brush layer stay in view at 1280x820 and in compact
        // windows while the library below is browsed or a layer is painted.
        LuttyDisclosure("Style Layers", id: "styles.layers", systemImage: "square.3.layers.3d", expanded: Binding(
            get: { showLayers || workspace.styleBrush.enabled },
            set: { showLayers = $0 }
        )) {
            // The displayed list includes a legacy or dropped look as its bottom row; see `displayedStyleLayers`.
            StyleLayerControls(layers: workspace.displayedStyleLayers, selectedID: $workspace.selectedStyleLayer,
                               brush: $workspace.styleBrush, choices: workspace.styleLayerChoices,
                               onEditingChanged: workspace.sliderEditing,
                               onBrushIn: { workspace.brushInStyle(key: $0.id, title: $0.title) },
                               rowMenu: { AnyView(StyleLayerMenu(workspace: workspace, layer: $0)) })
                .disabled(workspace.selection == nil)
        }

        LuttyDisclosure("Style Library", id: "styles.library", systemImage: "camera.filters", expanded: Binding(
            get: { tutorialStyle != nil || showPresets },
            set: { showPresets = $0 }
        )) {
            HStack {
                TextField("Search styles", text: $workspace.styleSearch)
                    .focused($searchFocused)
                LuttyIconButton(title: "Import Styles", systemImage: "square.and.arrow.down", shortcut: .importStyles,
                                action: workspace.importLooks)
                LuttyIconMenu(title: "Apply to Other Media", systemImage: "square.stack",
                              detail: "Copy the current file’s styles to the selected files, the files shown or the "
                                + "whole folder. One Undo restores them.") {
                    // The current file is the source, so the command needs another selected file.
                    Button("Selected Media") { workspace.applyStyle(to: workspace.selectedTargets) }
                        .disabled(!workspace.selectedTargets.contains { $0 != workspace.selection })
                    Button("Filtered Media") { workspace.applyStyle(to: Set(workspace.visibleMedia)) }
                    Button("Entire Folder") { workspace.applyLookToFolder() }
                    Toggle("Include Video Input Settings", isOn: $workspace.copyStyleInput)
                }
                .disabled(workspace.selection == nil)
            }
            LuttyPicker("Collection", selection: $workspace.styleCollection,
                        choices: [.init(nil, "All Styles")] + StyleCollection.allCases.map { .init($0, $0.rawValue) })
            if let notice = workspace.styleNotice {
                Text(notice).font(LuttyTheme.bodyFont).foregroundStyle(LuttyTheme.secondary)
            }
            ForEach(workspace.grade.lutWarnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.bodyFont)
                    .foregroundStyle(.orange)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: StyleTile.libraryWidth, maximum: StyleTile.libraryWidth),
                                        spacing: 7)], alignment: .leading, spacing: 7) {
                StyleTile(title: "Original", look: nil, workspace: workspace)
                let repeated = EditorLabels.repeatedTitles(styles.map(\.title))
                ForEach(styles) { look in
                    StyleTile(title: look.title, look: look, workspace: workspace,
                              qualifier: workspace.styleQualifier(look, repeated: repeated))
                }
                ForEach(workspace.unsupportedStyles.keys.sorted { $0.path < $1.path }, id: \.self) { url in
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, minHeight: 43)
                        .optionTooltip(url.lastPathComponent, detail: workspace.unsupportedStyles[url] ?? "Unsupported style.")
                        .accessibilityLabel("Unsupported style \(url.lastPathComponent)")
                }
            }
        }
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .stylesInspector else { return }
            workspace.searchFocusRequest = nil
            showPresets = true
            // After this update, so a field whose inspector or section has just appeared is in its window.
            DispatchQueue.main.async { searchFocused = true }
        }

        LuttyDisclosure("Style Controls", id: "styles.controls", systemImage: "slider.horizontal.3",
                        expanded: $showControls) {
            HStack(spacing: 8) {
                autoRow
                if !showSource { PersonalAutoBadge(workspace: workspace) }
            }
            autoNotes
            PictureAdjustmentControls(adjustments: $workspace.grade.picture,
                                      onEditingChanged: workspace.sliderEditing,
                                      onAuto: { workspace.runAutoStyleControls([$0]) },
                                      autoNotes: currentAutoNotes, paletteAnchors: true)
                .disabled(workspace.selection == nil)
        }
        // A palette jump opens the section its control sits in before the inspector scrolls to it.
        .onChange(of: paletteJump.request?.id, initial: true) { _, _ in openForPaletteJump() }

        LuttyDisclosure("Source & Recipes", id: "styles.source", systemImage: "gearshape.2", expanded: $showSource) {
            if workspace.isRawStill {
                LuttyPicker("RAW Rendering", selection: $workspace.grade.input,
                            choices: [.init(.display, "Camera"), .init(.cameraRaw, "Lutty Scene")])
                    .help("Camera keeps macOS's RAW rendering. Lutty Scene develops linear light and renders it "
                        + "with Lutty's scene curve, so Exposure, Contrast, Highlights and Shadows act on scene light.")
                if workspace.grade.input == .cameraRaw {
                    LuttyPicker("Rendering", selection: $workspace.grade.rendering,
                                choices: LogRendering.allCases.map { .init($0, $0.title) })
                        .help(workspace.grade.rendering.detail)
                }
            }
            if workspace.isVideo {
                LuttyPicker("Input", selection: $workspace.grade.input,
                            choices: InputProfile.videoProfiles.map { .init($0, $0.title) })
                if workspace.grade.input.isLog {
                    LuttyPicker("Input Style", selection: Binding(
                        get: { workspace.grade.technicalLook?.id },
                        set: { id in workspace.grade.technicalLook = workspace.looks.first { $0.id == id } }
                    ), choices: [.init(nil, "Built-in")] +
                        workspace.looks.filter(\.canBeTechnical).map { .init($0.id, $0.title) })
                    if workspace.grade.rendersScene {
                        LuttyPicker("Rendering", selection: $workspace.grade.rendering,
                                    choices: LogRendering.allCases.map { .init($0, $0.title) })
                            .help(workspace.grade.rendering.detail)
                    }
                }
            }
            // On its own row, so its value lines up with the pickers above it.
            LuttyPicker("Source Auto", selection: Binding(get: { workspace.grade.autoMode },
                                                          set: { workspace.setSourceAutoMode($0) }),
                        choices: AutoMode.allCases.map { .init($0, $0.title) })
                .optionTooltip("Source Auto", detail: "Normalize the source's exposure and white balance before "
                    + "the Style Controls. Style Controls Auto sets editable slider values instead.")
                .paletteTarget(.sourceAuto)
            if workspace.currentFolder != nil {
                LuttyIconButton(title: "Use Settings for New Media", systemImage: "folder.badge.gearshape",
                                detail: "Use these source settings for media added to this folder later.",
                                showsTitle: true, action: workspace.saveFolderDefaults)
            }
            PersonalAutoControls(workspace: workspace)
                .paletteTarget(.personalAuto)
            if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off {
                let exposure = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
                Text("Source exposure \(exposure) EV").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .help("White balance gains: " + adjustment.whiteBalanceGains.map {
                        $0.formatted(.number.precision(.fractionLength(2)))
                    }.joined(separator: " / "))
            }
            RecipeControls(workspace: workspace, batch: false)
        }
    }

    private func openForPaletteJump() {
        guard let disclosure = paletteJump.request?.destination.disclosure else { return }
        switch disclosure {
        case .styleControls: if !showControls { showControls = true }
        case .styleSource: if !showSource { showSource = true }
        case .pictureCrop: break
        }
    }

    // MARK: Auto Style Controls

    private var autoRow: some View {
        HStack(spacing: 6) {
            LuttyIconButton(title: "Auto", systemImage: "wand.and.stars",
                            detail: "Set exposure, color temperature, brilliance and tone from this picture using "
                                + "the \(autoMethod.title) method. The values stay editable and Undo restores the previous ones.",
                            showsTitle: true) {
                workspace.runAutoStyleControls(method: autoMethod)
            }
            LuttyIconMenu(title: "Auto Options", systemImage: "chevron.down",
                          detail: "Run Auto for some controls, or choose the method Auto uses.") {
                Section("Auto") {
                    Button("All Supported Controls") { workspace.runAutoStyleControls(method: autoMethod) }
                    Button("Exposure") { workspace.runAutoStyleControls([.exposure], method: autoMethod) }
                    Button("Temperature (Warmth & Tint)") {
                        workspace.runAutoStyleControls(StyleAutoControl.temperature, method: autoMethod)
                    }
                    Button("Brilliance") { workspace.runAutoStyleControls([.brilliance], method: autoMethod) }
                    Button("Tone (Exposure, Contrast, Highlights, Shadows, Black Point, Brilliance)") {
                        workspace.runAutoStyleControls(StyleAutoControl.tone, method: autoMethod)
                    }
                    Button("Vibrance") { workspace.runAutoStyleControls([.vibrance], method: autoMethod) }
                }
                Section("Method") {
                    ForEach(StyleAutoMethod.allCases) { method in
                        Button {
                            autoMethod = method
                        } label: {
                            if autoMethod == method { Label(method.title, systemImage: "checkmark") }
                            else { Text(method.title) }
                        }
                        .help(method.summary)
                    }
                }
            }
            if workspace.styleAutoRunning {
                ProgressView().controlSize(.small).accessibilityLabel("Measuring")
            }
            Spacer(minLength: 0)
            Text(autoMethod.title)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .optionTooltip("\(autoMethod.title) Method", detail: autoMethod.summary)
        }
        .disabled(workspace.selection == nil || workspace.styleAutoRunning)
    }

    @ViewBuilder
    private var autoNotes: some View {
        if let report = currentReport, !report.notes.isEmpty {
            LuttyDisclosure("Why Auto Chose These Values", id: "styles.autoNotes",
                            detail: report.estimate.method.title, level: .group, defaultExpanded: false) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(report.notes, id: \.control) { note in
                        Text("\(note.control.title) \(Self.format(note)): \(note.reason)")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private var currentReport: StyleAutoReport? {
        guard let report = workspace.styleAutoReport, report.asset == workspace.selection else { return nil }
        return report
    }

    private var currentAutoNotes: [StyleAutoControl: String] {
        guard let report = currentReport else { return [:] }
        return Dictionary(report.notes.map { ($0.control, $0.reason) }, uniquingKeysWith: { first, _ in first })
    }

    private static func format(_ note: StyleAutoEstimate.Note) -> String {
        if note.control == .exposure {
            return note.value.formatted(.number.sign(strategy: .always(includingZero: false))
                .precision(.fractionLength(1...2))) + " EV"
        }
        return note.value.formatted(.percent.precision(.fractionLength(0)))
    }

    private var tutorialStyle: Cube? {
        guard case .style(let stock) = tutorials.expected else { return nil }
        return workspace.stockStyles.first { $0.stockLook == stock }
    }

    private var styles: [Cube] {
        let visible = workspace.visibleStyles
        guard let tutorialStyle else { return visible }
        return [tutorialStyle] + visible.filter { $0.id != tutorialStyle.id }
    }
}
