import AppKit
import LuttyCore
import SwiftUI

struct StylesPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    // Sections open as saved in `LuttySettings` (plan 57); palette jumps open theirs in `PaletteJumpModel.begin`.
    @ObservedObject private var settings = LuttySettings.shared
    @FocusState private var searchFocused: Bool
    @StateObject private var modals = ModalState()

    @MainActor
    private final class ModalState: ObservableObject {
        enum Sheet: Identifiable {
            case moveToBrush
            case saveCustomStyle(layerID: UUID?, defaultName: String, adjustments: PictureAdjustments)
            case renameCustomStyle(CustomAdjustmentStyle)

            var id: String {
                switch self {
                case .moveToBrush: "moveToBrush"
                case .saveCustomStyle(let layerID, _, _): "saveCustomStyle.\(layerID?.uuidString ?? "whole")"
                case .renameCustomStyle(let style): "renameCustomStyle.\(style.id.uuidString)"
                }
            }
        }

        @Published var activeSheet: Sheet?
    }

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        // Style Layers comes first and stays short: the stack list and one Add menu. Layer and Mask sit
        // directly underneath as their own top-level sections when a layer is selected.
        LuttyDisclosure("Style Layers", id: "styles.layers", systemImage: "square.3.layers.3d",
                        detail: layersDetail,
                        revealed: tutorials.expected == .adjustMatchStrength) {
            MatchLayerCard(workspace: workspace)
            // The displayed list includes a legacy or dropped look as its bottom row; see `displayedStyleLayers`.
            StyleLayerControls(layers: workspace.displayedStyleLayers, selectedID: $workspace.selectedStyleLayer,
                               brush: $workspace.styleBrush,
                               rowMenu: { layer in
                                   AnyView(StyleLayerMenu(workspace: workspace, layer: layer, onSaveCustomStyle: { target in
                                       modals.activeSheet = .saveCustomStyle(
                                           layerID: target.id,
                                           defaultName: target.name,
                                           adjustments: target.adjustments ?? PictureAdjustments()
                                       )
                                   }))
                               },
                               onRowFocusChanged: { workspace.styleLayerRowFocused = $0 })
                .disabled(workspace.selection == nil)
        }
        .accessory { addLayerMenu }
        .resetAction(title: "Reset Style Layers",
                     detail: "Remove all style layers.",
                     disabled: !workspace.canResetStyleLayers) {
            workspace.resetStyleLayers()
        }
        .paletteTarget(.styleLayers)
        .onChange(of: workspace.selectedStyleLayer) { _, _ in
            if workspace.isEditingAdjustmentLayer {
                LuttySectionRegistry.open("styles.controls")
            }
        }

        if let layer = workspace.selectedStyleLayerDecision {
            StyleLayerSettingsSection(
                layer: layer,
                layers: workspace.displayedStyleLayers,
                brush: $workspace.styleBrush,
                choices: workspace.styleLayerChoices,
                onEditingChanged: workspace.sliderEditing,
                canResetSettings: workspace.canResetStyleLayerSettings(layer),
                onResetSettings: { workspace.resetStyleLayerSettings(layer.id) },
                onResetTexture: { workspace.resetStyleLayerTexture(layer.id) }
            )
            .disabled(workspace.selection == nil)

            StyleMaskSection(
                layer: layer,
                layers: workspace.displayedStyleLayers,
                brush: $workspace.styleBrush,
                smartMasks: workspace.smartMaskRowContext,
                onEditingChanged: workspace.sliderEditing,
                onFillMask: { workspace.fillStyleLayerMask($0) },
                onClearMask: { workspace.clearStyleLayerMask($0) },
                onDuplicateInverted: { workspace.duplicateStyleLayerWithInvertedMask($0) },
                onOpenBrushSettings: { workspace.openBrushDefaultSettings() },
                canResetMask: workspace.canResetStyleLayerMask(layer),
                onResetMask: { workspace.resetStyleLayerMask(layer.id) }
            )
            .disabled(workspace.selection == nil)
        }

        LuttyDisclosure("Adjustments", id: "styles.controls", systemImage: "slider.horizontal.3",
                        detail: adjustmentsDetail,
                        revealed: [.openMatchPicker, .selectMatchReference].contains(tutorials.expected)) {
            if let layer = workspace.selectedAdjustmentLayer {
                PictureAdjustmentControls(adjustments: workspace.activeAdjustmentLayerBinding,
                                          onEditingChanged: workspace.sliderEditing,
                                          onAuto: nil, autoNotes: [:], paletteAnchors: true,
                                          mode: .adjustmentLayer,
                                          headerTitle: layer.name,
                                          resetTitle: "Reset \(layer.name)",
                                          showsHeader: false,
                                          showsHeaderReset: false,
                                          onResetAll: { workspace.resetAdjustmentLayer(layer.id) },
                                          onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: layer.id) },
                                          onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .adjustmentLayer, layerID: layer.id) },
                                          rendersScene: workspace.grade.rendersScene)
                    .disabled(workspace.selection == nil)
            } else {
                if workspace.selectedStyleLayerDecision != nil && !workspace.isEditingAdjustmentLayer {
                    LuttyRowNote(workspace.isEditingShotPicture
                        ? "Style layers have no sliders of their own. These change \(adjustmentsDetail)."
                        : "Style layers have no sliders of their own. These change the whole image.")
                }
                ShotPictureScopeHeader(workspace: workspace)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        // Auto Adjust measures and sets the clip's own Adjustments, so it rests while shot offsets are edited.
                        autoRow
                            .disabled(workspace.isEditingShotPicture)
                        Spacer(minLength: 4)
                        // Match works in both scopes: in Shot scope it matches only the shot under the playhead.
                        MatchToReferenceButton(workspace: workspace)
                            .paletteTarget(.shotMatch)
                    }
                    if !workspace.isEditingShotPicture {
                        HStack(spacing: 6) {
                            Text(settings.styleAutoMethod.title)
                                .lineLimit(1)
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .optionTooltip("\(settings.styleAutoMethod.title) Method", detail: settings.styleAutoMethod.summary)
                            Spacer(minLength: 4)
                            // Remembered Tweaks' own controls are in Source & Recipes; while that is closed, its badge shows here.
                            if !settings.isSectionExpanded("styles.source", default: LuttySectionRegistry.defaultExpanded) {
                                PersonalAutoBadge(workspace: workspace)
                            }
                        }
                        if let sourceNormalisedText {
                            Text(sourceNormalisedText)
                                .font(LuttyTheme.secondaryFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                ShotMatchStatusNotes(workspace: workspace)
                if !workspace.isEditingShotPicture { autoNotes }
                if workspace.isEditingShotPicture {
                    PictureAdjustmentControls(adjustments: workspace.shotPictureAdjustmentsBinding,
                                              onEditingChanged: workspace.shotPictureSliderEditing,
                                              onAuto: nil, autoNotes: [:], paletteAnchors: true,
                                              mode: .shotDelta,
                                              headerTitle: workspace.activeShotPictureShot.map { "Shot \($0.index) Offsets" }
                                                  ?? "Shot Offsets",
                                              showsHeader: false,
                                              showsHeaderReset: false,
                                              onResetControl: { workspace.resetShotPictureControl($0, title: $1) },
                                              onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .shotDelta) })
                        .disabled(workspace.selection == nil || !workspace.canEditActiveShotPicture)
                } else {
                    PictureAdjustmentControls(adjustments: $workspace.grade.picture,
                                              onEditingChanged: workspace.sliderEditing,
                                              onAuto: { workspace.runAutoStyleControls([$0]) },
                                              autoNotes: currentAutoNotes, paletteAnchors: true,
                                              showsHeader: false,
                                              onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: nil) },
                                              onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .clip) })
                        .disabled(workspace.selection == nil)
                }
            }
        }
        .accessory { adjustmentsActionsMenu }
        .resetAction(title: "Reset Adjustments",
                     detail: "Reset the active adjustment sliders to neutral.",
                     disabled: !workspace.canResetActiveAdjustments) {
            workspace.resetActiveAdjustments()
        }

        LuttyDisclosure("Style Library", id: "styles.library", systemImage: "camera.filters",
                        revealed: tutorialStyle != nil) {
            HStack {
                TextField("Search styles", text: $workspace.styleSearch)
                    .focused($searchFocused)
                    .onAppear {
                        // A search-focus request that opened this section is consumed once the field is mounted.
                        guard workspace.searchFocusRequest?.target == .stylesInspector else { return }
                        workspace.searchFocusRequest = nil
                        DispatchQueue.main.async { searchFocused = true }
                    }
                LuttyIconButton(title: "Import Styles", systemImage: "square.and.arrow.down", shortcut: .importStyles,
                                action: workspace.importLooks)
                LuttyIconMenu(title: "Apply to Other Files", systemImage: "square.stack",
                              detail: "Copy the current file’s styles to the selected files, the files shown or the "
                                + "whole folder. One Undo restores them.") {
                    // The current file is the source, so the command needs another selected file.
                    Button("Selected Files") { workspace.applyStyle(to: workspace.selectedTargets) }
                        .disabled(!workspace.selectedTargets.contains { $0 != workspace.selection })
                    Button("Shown Files") { workspace.applyStyle(to: Set(workspace.visibleMedia)) }
                    Button("Whole Folder") { workspace.applyLookToFolder() }
                    Toggle("Include Input Profile", isOn: $workspace.copyStyleInput)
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
            if workspace.styleCollection == .custom && workspace.visibleCustomStyles.isEmpty {
                Text(workspace.customStyles.isEmpty
                     ? "No saved custom styles yet. Use Save as Custom Style… in Adjustments or on an adjustment layer."
                     : "No custom styles match “\(workspace.styleSearch)”.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: StyleTile.libraryWidth, maximum: StyleTile.libraryWidth),
                                        spacing: 7)], alignment: .leading, spacing: 7) {
                if workspace.styleCollection != .custom {
                    StyleTile(title: "Original", look: nil, workspace: workspace)
                }
                ForEach(workspace.visibleCustomStyles) { customStyle in
                    CustomStyleTile(
                        style: customStyle,
                        workspace: workspace,
                        onRename: { modals.activeSheet = .renameCustomStyle(customStyle) }
                    )
                }
                if workspace.styleCollection != .custom {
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
        }
        .resetAction(title: "Reset Style Library Filters",
                     detail: "Clear the style search and collection filter.",
                     disabled: !workspace.canResetStyleLibraryFilters) {
            workspace.resetStyleLibraryFilters()
        }
        .id("lutty.styles.library.header")
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .stylesInspector else { return }
            if settings.isSectionExpanded("styles.library", default: LuttySectionRegistry.defaultExpanded)
                || tutorialStyle != nil {
                workspace.searchFocusRequest = nil
                // After this update, so a field whose inspector has just appeared is in its window.
                DispatchQueue.main.async { searchFocused = true }
            } else {
                // Asking for the search field opens its section, as a choice the person made. The field consumes
                // the request when it appears.
                LuttySectionRegistry.open("styles.library")
            }
        }
        .sheet(item: $modals.activeSheet) { sheet in
            switch sheet {
            case .moveToBrush:
                MoveAdjustmentsToBrushSheet(workspace: workspace) {
                    modals.activeSheet = nil
                }
            case .saveCustomStyle(let layerID, let defaultName, let adjustments):
                SaveCustomStyleSheet(
                    workspace: workspace,
                    layerID: layerID,
                    defaultName: defaultName,
                    adjustments: adjustments
                ) {
                    modals.activeSheet = nil
                }
            case .renameCustomStyle(let style):
                RenameCustomStyleSheet(workspace: workspace, style: style) {
                    modals.activeSheet = nil
                }
            }
        }

        LuttyDisclosure("Source & Recipes", id: "styles.source", systemImage: "gearshape.2") {
            if workspace.isRawStill {
                LuttyPicker("RAW Rendering", selection: $workspace.grade.input,
                            choices: [.init(.display, "Camera"), .init(.cameraRaw, "Lutty Scene")])
                    .help("Camera keeps macOS's RAW rendering. Lutty Scene develops linear light and renders it "
                        + "with Lutty's scene curve, so Exposure, Contrast, Highlights and Shadows act on scene light.")
                if workspace.grade.input == .cameraRaw {
                    LuttyPicker("Base Contrast", selection: $workspace.grade.rendering,
                                choices: LogRendering.allCases.map { .init($0, $0.title) })
                        .help(workspace.grade.rendering.detail)
                }
            }
            if workspace.isVideo {
                LuttyPicker("Input Profile", selection: $workspace.grade.input,
                            choices: InputProfile.videoProfiles.map { .init($0, $0.title) })
                    .optionTooltip("Input Profile", detail: "Chooses how Lutty interprets the source colour, such as Display, "
                        + "HDR or camera log. Change it when colours look washed out or wrong; Normalise Source and "
                        + "Auto Adjust then measure from it.")
                if workspace.grade.input.isLog {
                    LuttyPicker("Conversion", selection: Binding(
                        get: { workspace.grade.technicalLook?.id },
                        set: { id in workspace.grade.technicalLook = workspace.looks.first { $0.id == id } }
                    ), choices: [.init(nil, "Built-in")] +
                        workspace.looks.filter(\.canBeTechnical).map { .init($0.id, $0.title) })
                        .help("Chooses the LUT that converts camera log for display. Built-in uses Lutty's rendering.")
                    if workspace.grade.rendersScene {
                        LuttyPicker("Base Contrast", selection: $workspace.grade.rendering,
                                    choices: LogRendering.allCases.map { .init($0, $0.title) })
                            .help(workspace.grade.rendering.detail)
                    }
                }
            }
            // On its own row, so its value lines up with the pickers above it.
            LuttyPicker("Normalise Source", selection: Binding(get: { workspace.grade.autoMode },
                                                               set: { workspace.setSourceAutoMode($0) }),
                        choices: AutoMode.allCases.map { .init($0, Self.normaliseSourceTitle($0)) })
                .optionTooltip("Normalise Source", detail: "Normalises the source exposure and white balance before "
                    + "Adjustments, without moving any slider. Auto Adjust sets editable slider values instead, and "
                    + "Enhance can run this on the whole file.")
                .paletteTarget(.sourceAuto)
            if workspace.currentFolder != nil {
                LuttyIconButton(title: "Use Settings for New Files", systemImage: "folder.badge.gearshape",
                                detail: "Use these source settings for files added to this folder later.",
                                showsTitle: true, action: workspace.saveFolderDefaults)
            }
            PersonalAutoControls(workspace: workspace)
                .paletteTarget(.personalAuto)
            if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off,
               let sourceNormalisedText {
                Text(sourceNormalisedText).font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .help("White balance gains: " + adjustment.whiteBalanceGains.map {
                        $0.formatted(.number.precision(.fractionLength(2)))
                    }.joined(separator: " / "))
            }
            RecipeControls(workspace: workspace, batch: false)
        }
        .resetAction(title: "Reset Source Settings",
                     detail: "Restore the default Input Profile, Base Contrast and Normalise Source.",
                     disabled: !workspace.canResetSourceSettings) {
            workspace.resetSourceSettings()
        }
    }

    // MARK: Section Accessories & Auto Adjustments

    private var layersDetail: String {
        let count = workspace.displayedStyleLayers.wrappedValue.count
        if count == 0 { return "None" }
        return count == 1 ? "1 layer" : "\(count) layers"
    }

    /// Display titles for `AutoMode` (Normalise Source). The enum's raw values stay stable for stored grades
    /// and the CLI; only these picker labels use the glossary names (UX-002).
    private static func normaliseSourceTitle(_ mode: AutoMode) -> String {
        switch mode {
        case .folderDefault: "Folder Default"
        case .auto: "Exposure & White Balance"
        case .color: "Colour Only"
        case .tone: "Tone Only"
        case .off: "Off"
        }
    }

    /// "Source normalised (+0.2 EV) — change in Source & Recipes" while Normalise Source is active, so a
    /// picture shift without slider motion is explained under Auto Adjust and in Source & Recipes (UX-002).
    private var sourceNormalisedText: String? {
        guard let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off else { return nil }
        let exposure = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
        return "Source normalised (\(exposure) EV) — change in Source & Recipes"
    }

    private var adjustmentsDetail: String {
        if let layer = workspace.selectedAdjustmentLayer {
            return layer.name
        }
        if workspace.isEditingShotPicture {
            return workspace.activeShotPictureShot.map { "Shot \($0.index)" } ?? "Shot"
        }
        return "Whole Image"
    }

    private var addLayerMenu: some View {
        Menu {
            Button("New Adjustment Brush") { workspace.newAdjustmentBrush() }
                .disabled(workspace.selection == nil)
                .accessibilityIdentifier("lutty.styles.target.newBrush")
            Button("Move Adjustments to Brush…") { modals.activeSheet = .moveToBrush }
                .disabled(workspace.selection == nil || !workspace.adjustmentBrushTransferPlan.canMoveAny)
            Menu("Brush In a Style") {
                ForEach(workspace.styleLayerChoices) { choice in
                    Button(choice.title) { workspace.brushInStyle(key: choice.id, title: choice.title) }
                }
            }
            .disabled(workspace.selection == nil)
            Button("Add Style Layer") { addPlainStyleLayer() }
                .disabled(workspace.selection == nil)
            Divider()
            Button("Browse Style Library") {
                LuttySectionRegistry.open("styles.library")
                workspace.styleLibraryScrollRequest += 1
            }
            .accessibilityIdentifier("lutty.styles.target.library")
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                Text("Add")
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 7)
            .frame(minHeight: LuttyTheme.actionMinSize)
            .background { LuttyTheme.optionSurface(selected: false) }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Add layer")
        .optionTooltip("Add Layer", detail: "Add an adjustment brush, style layer, or browse Style Library.")
    }

    private func addPlainStyleLayer() {
        var layers = workspace.displayedStyleLayers.wrappedValue
        let usedNames = Set(layers.map(\.name))
        var number = layers.count + 1
        while usedNames.contains("Layer \(number)") { number += 1 }
        let new = StyleLayerDecision(name: "Layer \(number)")
        layers.append(new)
        workspace.displayedStyleLayers.wrappedValue = layers
        workspace.selectStyleLayer(new.id)
        UserDefaults.standard.set(true, forKey: StyleLayerMenu.settingsExpandedKey)
        LuttySectionRegistry.open("styles.layers")
    }

    private var adjustmentsActionsMenu: some View {
        LuttyIconMenu(
            title: "Adjustment Actions",
            systemImage: "ellipsis",
            detail: "Save custom style, move adjustments to a brush, or reset."
        ) {
            if let layer = workspace.selectedAdjustmentLayer {
                Button("Save as Custom Style…") {
                    modals.activeSheet = .saveCustomStyle(
                        layerID: layer.id,
                        defaultName: layer.name,
                        adjustments: layer.adjustments ?? PictureAdjustments()
                    )
                }
                .disabled(workspace.selection == nil || !layer.hasEffectiveAdjustments)
                Divider()
                Button("Reset \(layer.name)") {
                    workspace.resetAdjustmentLayer(layer.id)
                }
                .disabled(workspace.selection == nil || !layer.hasEffectiveAdjustments)
            } else if workspace.isEditingShotPicture {
                Button("Reset Shot Offsets") {
                    workspace.resetActiveShotPicture()
                }
                .disabled(
                    workspace.selection == nil
                        || !workspace.canEditActiveShotPicture
                        || workspace.shotPictureAdjustmentsBinding.wrappedValue == PictureAdjustments()
                )
            } else {
                Button("Move Adjustments to Brush…") {
                    modals.activeSheet = .moveToBrush
                }
                .disabled(workspace.selection == nil || !workspace.adjustmentBrushTransferPlan.canMoveAny)
                Button("Save as Custom Style…") {
                    modals.activeSheet = .saveCustomStyle(
                        layerID: nil,
                        defaultName: "Custom Style",
                        adjustments: workspace.grade.picture.withoutVignette
                    )
                }
                .disabled(workspace.selection == nil || workspace.grade.picture.withoutVignette == PictureAdjustments())
                Divider()
                Button("Reset Adjustments") {
                    workspace.resetWholeImageAdjustments()
                }
                .disabled(workspace.selection == nil || workspace.grade.picture.withoutDepth == PictureAdjustments())
            }
        }
    }

    private var autoRow: some View {
        let shotScope = workspace.isEditingShotPicture
        let shotReason = "Auto Adjust sets the clip's Adjustments. Switch the scope to Clip to run it."
        return HStack(spacing: 6) {
            LuttyIconButton(title: "Auto Adjust", systemImage: "wand.and.stars",
                            detail: shotScope ? shotReason : "Sets Exposure, Warmth & Tint, Brilliance and tone from this picture using "
                                + "the \(settings.styleAutoMethod.title) method, leaving the values editable. Enhance runs Normalise Source "
                                + "and loudness on the whole file; Auto Adjust only sets the sliders you see.",
                            showsTitle: true) {
                workspace.runAutoStyleControls(method: settings.styleAutoMethod)
            }
            LuttyIconMenu(title: "Auto Adjust Options", systemImage: "chevron.down",
                          detail: shotScope ? shotReason : "Run Auto Adjust for some controls, or choose the method Auto Adjust uses.") {
                Section("Auto Adjust") {
                    Button("Everything Auto Adjust Can Set") { workspace.runAutoStyleControls(method: settings.styleAutoMethod) }
                    Button("Auto Exposure") { workspace.runAutoStyleControls([.exposure], method: settings.styleAutoMethod) }
                    Button("Auto Warmth & Tint") {
                        workspace.runAutoStyleControls(StyleAutoControl.temperature, method: settings.styleAutoMethod)
                    }
                    Button("Auto Brilliance") { workspace.runAutoStyleControls([.brilliance], method: settings.styleAutoMethod) }
                    Button("Auto Adjust Tone (Exposure, Contrast, Highlights, Shadows, Black Point, Brilliance)") {
                        workspace.runAutoStyleControls(StyleAutoControl.tone, method: settings.styleAutoMethod)
                    }
                    Button("Auto Vibrance") { workspace.runAutoStyleControls([.vibrance], method: settings.styleAutoMethod) }
                }
                Section("Method") {
                    ForEach(StyleAutoMethod.allCases) { method in
                        Button {
                            settings.styleAutoMethod = method
                        } label: {
                            if settings.styleAutoMethod == method { Label(method.title, systemImage: "checkmark") }
                            else { Text(method.title) }
                        }
                        .help(method.summary)
                    }
                }
            }
            .opacity(shotScope ? 0.42 : 1)
            if workspace.styleAutoRunning {
                ProgressView().controlSize(.small).accessibilityLabel("Measuring")
            }
        }
        .disabled(workspace.selection == nil || workspace.styleAutoRunning)
    }

    @ViewBuilder
    private var autoNotes: some View {
        if let report = currentReport, !report.notes.isEmpty {
            LuttyDisclosure("Why Auto Adjust Chose These Values", id: "styles.autoNotes",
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

/// Library tile for a saved `CustomAdjustmentStyle`: single-click replaces the stack, double-click adds
/// to stack, and right-click offers Use Only, Add to Stack, Brush In, Apply Then Brush Out, Rename… and Delete.
private struct CustomStyleTile: View {
    private static let scale: CGFloat = 0.8

    let style: CustomAdjustmentStyle
    @ObservedObject var workspace: Workspace
    let onRename: () -> Void

    var body: some View {
        let summary = AdjustmentSummaryFormatter.summaryItems(for: style.adjustments, includeVignette: false)
        let summaryText = summary.isEmpty ? "Neutral" : summary.prefix(2).joined(separator: " · ")

        VStack(spacing: 0) {
            VStack(spacing: 1 * Self.scale) {
                Text(style.name.uppercased())
                    .font(.system(size: 14 * Self.scale, weight: .semibold))
                    .tracking(0.3 * Self.scale)
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)
            .padding(.horizontal, 5 * Self.scale)
            .frame(maxWidth: .infinity)
            .frame(height: 40 * Self.scale)
            .background(Color(white: 0.065))

            ZStack(alignment: .bottomLeading) {
                Color(white: 0.13)
                VStack(alignment: .leading, spacing: 3) {
                    Text(summaryText)
                        .font(.system(size: 9.5 * Self.scale, weight: .medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 11 * Self.scale, weight: .semibold))
                            .frame(width: 21 * Self.scale, height: 20 * Self.scale)
                            .background(.black.opacity(0.83), in: .rect(cornerRadius: 4 * Self.scale))
                        Spacer(minLength: 2 * Self.scale)
                        Text("Custom")
                            .font(.system(size: 10 * Self.scale, weight: .semibold))
                            .padding(.horizontal, 4 * Self.scale)
                            .frame(height: 20 * Self.scale)
                            .background(.black.opacity(0.83), in: .rect(cornerRadius: 4 * Self.scale))
                    }
                    .foregroundStyle(.white)
                }
                .padding(4 * Self.scale)
            }
            .frame(height: 55 * Self.scale)
        }
        .clipShape(.rect(cornerRadius: 8 * Self.scale))
        .overlay {
            RoundedRectangle(cornerRadius: 8 * Self.scale)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1 * Self.scale)
        }
        .opacity(workspace.selection == nil ? 0.65 : 1)
        .contentShape(Rectangle())
        .overlay {
            if workspace.selection != nil {
                StyleTilePointer(
                    single: { _ in workspace.applyCustomAdjustmentStyle(style, mode: .only) },
                    double: { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                )
                .accessibilityHidden(true)
            }
        }
        .contextMenu {
            Button("Use Only \(style.name)") { workspace.applyCustomAdjustmentStyle(style, mode: .only) }
                .disabled(workspace.selection == nil)
            Button("Add \(style.name) to Stack") { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                .disabled(workspace.selection == nil)
            Button("Brush In \(style.name)") { workspace.applyCustomAdjustmentStyle(style, mode: .brush) }
                .disabled(workspace.selection == nil)
            Button("Apply \(style.name), Then Brush Out") { workspace.applyCustomAdjustmentStyle(style, mode: .brushOut) }
                .disabled(workspace.selection == nil)
            Divider()
            Button("Rename…", action: onRename)
            Button("Delete", role: .destructive) { workspace.deleteCustomAdjustmentStyle(style.id) }
        }
        .optionTooltip(
            style.name,
            detail: (summary.isEmpty ? "Custom adjustment style." : summary.joined(separator: ", ") + ".")
                + "\nClick to use it alone. Double-click to add it to the stack. Right-click to brush it in, rename or delete."
        )
        .focusable(workspace.selection != nil)
        .onKeyPress(keys: [.return, .space]) { event in
            guard workspace.selection != nil, event.phase == .down else { return .ignored }
            workspace.applyCustomAdjustmentStyle(style, mode: .only)
            return .handled
        }
        .accessibilityRepresentation {
            Button(style.name) {
                if workspace.selection != nil {
                    workspace.applyCustomAdjustmentStyle(style, mode: .only)
                }
            }
            .accessibilityValue("Custom style")
            .accessibilityActions {
                if workspace.selection != nil {
                    Button("Add to Stack") { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                    Button("Brush In") { workspace.applyCustomAdjustmentStyle(style, mode: .brush) }
                    Button("Apply, Then Brush Out") { workspace.applyCustomAdjustmentStyle(style, mode: .brushOut) }
                }
                Button("Rename…", action: onRename)
                Button("Delete") { workspace.deleteCustomAdjustmentStyle(style.id) }
            }
        }
    }
}

/// Single-row pinned header directly below the Styles inspector masthead showing what sliders and painting affect,
/// with one exit action (`Done` while painting, or `Whole Image` when editing an adjustment layer).
struct StylesEditingTargetHeader: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let active = workspace.isStyleBrushTargetActive || workspace.isEditingAdjustmentLayer

        return HStack(spacing: 6) {
            Image(systemName: workspace.editingTargetSymbol)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.secondary)
                .accessibilityHidden(true)
            Text(workspace.editingTargetTitle)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(active ? LuttyTheme.accent : LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .help(workspace.editingTargetTitle)
            if workspace.isStyleBrushTargetActive {
                Button("Done") {
                    workspace.styleBrush.enabled = false
                    workspace.viewerRedraw.send()
                }
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityLabel("Done painting")
                .optionTooltip("Done Painting", detail: "Exit brush paint mode and keep this layer selected.", action: .toggleBrush)
            } else if workspace.isEditingAdjustmentLayer {
                Button("Whole Image") {
                    workspace.selectWholeImageTarget()
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .buttonStyle(LuttyButtonStyle())
                .fixedSize(horizontal: true, vertical: false)
                .accessibilityIdentifier("lutty.styles.target.wholeImage")
                .optionTooltip("Whole Image", detail: "Return Adjustments to Whole Image.")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(minHeight: 30)
        .background { LuttyTheme.optionSurface(selected: active, cornerRadius: 7) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing target: \(workspace.editingTargetTitle)")
        .accessibilityIdentifier("lutty.styles.targetHeader")
    }
}
