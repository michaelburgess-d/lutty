import AppKit
import LuttyCore
import SwiftUI

struct StylesPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    // Sections open as saved in `LuttySettings` (plan 57); palette jumps open theirs in `PaletteJumpModel.begin`.
    @ObservedObject private var settings = LuttySettings.shared
    @FocusState private var searchFocused: Bool
    @FocusState private var inputProfileFocused: Bool
    @StateObject private var modals = ModalState()
    @AppStorage(StyleTilePreviewMode.defaultsKey) private var tilePreviewModeRaw = StyleTilePreviewMode.thisPicture.rawValue
    @AppStorage("LuttyAdjustmentsStarterTipDismissed") private var starterTipDismissed = false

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

    private var tilePreviewMode: Binding<StyleTilePreviewMode> {
        Binding(
            get: { StyleTilePreviewMode(rawValue: tilePreviewModeRaw) ?? .thisPicture },
            set: { tilePreviewModeRaw = $0.rawValue }
        )
    }

    var body: some View {
        Group {
            // section-inventory: header
            if let problem = workspace.sourceInputProblem {
                sourceProblemBanner(problem)
            }

            librarySection
            adjustmentsSection
            layersSection
            if let layer = workspace.selectedStyleLayerDecision {
                selectedLayerSections(layer)
            }
            sourceSection
            recipesSection
        }
        .undoNoticeBanner(StylesUndoNotices.shared)
        .onChange(of: workspace.selection) { _, _ in
            workspace.endBrushing()
            StyleTileHoverController.shared.cancel(in: workspace)
        }
        .onChange(of: workspace.page) { _, newPage in
            if newPage != .looks {
                workspace.endBrushing()
                StyleTileHoverController.shared.cancel(in: workspace)
            }
        }
        .onChange(of: workspace.styleBrush.enabled) { _, enabled in
            if !enabled {
                StylesBrushConflictNotice.shared.clear()
                workspace.endBrushOverlayDefault()
            }
        }
        .onChange(of: workspace.styleAutoRunning) { _, running in
            if running && !starterTipDismissed {
                starterTipDismissed = true
            }
        }
        .onChange(of: workspace.grade.picture) { _, next in
            if !starterTipDismissed && !workspace.styleAutoRunning && next.withoutDepth != PictureAdjustments() {
                starterTipDismissed = true
            }
        }
        .onChange(of: tutorials.expected, initial: true) { _, expected in
            handleTutorialExpected(expected)
        }
        .sheet(item: $modals.activeSheet) { sheet in
            modalSheetContent(sheet)
        }
    }

    private func sourceProblemBanner(_ problem: SourceInputProblem) -> some View {
        LuttyErrorBanner(problem.bannerMessage) {
            Button("Fix in Source") {
                LuttySectionRegistry.open("styles.source")
                DispatchQueue.main.async { inputProfileFocused = true }
            }
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .optionTooltip("Fix in Source", detail: "Opens Source and focuses Input Profile so you can pick the matching log or HDR profile.")
        }
        .accessibilityIdentifier("lutty.styles.sourceProblemBanner")
    }

    // 1. Style Library — starting section on first visit and after Reset UI (`UX-047`, `O-1`, `O-22`).
    private var librarySection: some View {
        LuttyDisclosure("Style Library", id: "styles.library", systemImage: "camera.filters",
                        detail: libraryDetail,
                        revealed: tutorialStyle != nil) {
            HStack(spacing: 6) {
                LuttySearchField("Search styles", text: $workspace.styleSearch, focusBinding: $searchFocused)
                    .frame(minWidth: 72)
                    .optionTooltip("Search Styles", detail: "Filters styles by name.")
                    .onAppear {
                        guard workspace.searchFocusRequest?.target == .stylesInspector else { return }
                        workspace.searchFocusRequest = nil
                        DispatchQueue.main.async { searchFocused = true }
                    }
                LuttyIconButton(
                    title: workspace.clickMaskEditing ? "Done" : "Select Object",
                    systemImage: "viewfinder",
                    detail: "Click any object in the preview (e.g. a moving bee) to isolate and auto-track it across video, then click any style tile to style just that object.",
                    prominent: workspace.clickMaskEditing || workspace.styleTileMaskedTargetLayer != nil,
                    showsTitle: true,
                    action: workspace.beginSelectObjectForStyle
                )
                .disabled(workspace.selection == nil)
                LuttyIconButton(
                    title: "Import…",
                    systemImage: "square.and.arrow.down",
                    detail: "Adds LUT files (.cube, .3dl) or Lightroom and darktable presets to the library.",
                    shortcut: .importStyles,
                    showsTitle: true,
                    action: workspace.importLooks
                )
                applyToOtherFilesMenu
            }

            LuttyPicker("Collection", selection: $workspace.styleCollection,
                        choices: [.init(nil, "All Styles")] + StyleCollection.allCases.map { .init($0, $0.rawValue) },
                        isActive: workspace.styleCollection != nil)
                .optionTooltip("Collection", detail: collectionTooltip(workspace.styleCollection))

            if let firstWarning = workspace.grade.lutWarnings.first {
                let extra = workspace.grade.lutWarnings.count - 1
                Label(extra > 0 ? "\(firstWarning) (+\(extra) more)" : firstWarning,
                      systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .optionTooltip("Style Warnings", detail: workspace.grade.lutWarnings.joined(separator: "\n"))
            } else if let notice = workspace.styleNotice {
                LuttyRowNote(notice)
            }

            if workspace.styleCollection == .custom && workspace.visibleCustomStyles.isEmpty {
                LuttyRowNote(workspace.customStyles.isEmpty
                             ? "No saved custom styles yet. Move any slider in Adjustments, then click Save as Custom Style…."
                             : "No custom styles match “\(workspace.styleSearch)”.")
            }

            if workspace.selection != nil && workspace.styleSearch.isEmpty {
                SuggestedStylesRow(workspace: workspace)
            }

            let tilePhoto = tilePreviewMode.wrappedValue == .thisPicture ? workspace.styleLibraryThumbnailPhoto : nil
            LazyVGrid(columns: [GridItem(.adaptive(minimum: StyleTile.libraryWidth, maximum: StyleTile.libraryWidth),
                                        spacing: 7)], alignment: .leading, spacing: 7) {
                if workspace.styleCollection != .custom {
                    StyleTile(title: "Original", look: nil, workspace: workspace, photo: tilePhoto)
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
                        StyleTile(title: look.title, look: look, workspace: workspace, photo: tilePhoto,
                                  qualifier: workspace.styleKindQualifier(look, repeated: repeated))
                    }
                    ForEach(workspace.unsupportedStyles.keys.sorted { $0.path < $1.path }, id: \.self) { url in
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(LuttyTheme.warning)
                            .frame(maxWidth: .infinity, minHeight: 43)
                            .optionTooltip(url.lastPathComponent, detail: workspace.unsupportedStyles[url] ?? "Unsupported style.")
                            .accessibilityLabel("Unsupported style \(url.lastPathComponent)")
                    }
                }
            }

            LuttyDisclosure("Display", id: "styles.library.display",
                            detail: libraryDisplayDetail,
                            level: .group) {
                LuttyPicker("Tile Preview", selection: tilePreviewMode,
                            choices: StyleTilePreviewMode.allCases.map { .init($0, $0.title) })
                    .optionTooltip("Tile Preview",
                                   detail: "Shows styles on this picture by default, or switches to the shared sample scene as a cross-file reference.")
                if workspace.canResetStyleLibraryFilters {
                    Button("Clear Search & Collection") {
                        workspace.resetStyleLibraryFilters()
                    }
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .buttonStyle(LuttyButtonStyle(compact: true))
                    .fixedSize(horizontal: true, vertical: false)
                    .optionTooltip("Clear Search & Collection", detail: "Clears the search box and returns Collection to All Styles.")
                }
            }
        }
        .id("lutty.styles.library.header")
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .stylesInspector else { return }
            if settings.isSectionExpanded("styles.library", default: LuttySectionRegistry.defaultExpanded)
                || tutorialStyle != nil {
                workspace.searchFocusRequest = nil
                DispatchQueue.main.async { searchFocused = true }
            } else {
                LuttySectionRegistry.open("styles.library")
            }
        }
    }

    // 2. Adjustments (`UX-047`, `UX-049`, `UX-052`, `UX-053`, `UX-054`, `UX-055`, `UX-058`).
    private var adjustmentsSection: some View {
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
                                          rendersScene: workspace.grade.rendersScene,
                                          isVideo: workspace.isVideo)
                    .disabled(workspace.selection == nil)

                if layer.hasEffectiveAdjustments {
                    saveCustomStyleFooterButton(
                        layerID: layer.id,
                        defaultName: layer.name,
                        adjustments: layer.adjustments ?? PictureAdjustments()
                    )
                }
            } else {
                // Whole-image group separated from the target sliders by a divider (`UX-058`, Plan 100 `A2-19`).
                VStack(alignment: .leading, spacing: 6) {
                    ShotPictureScopeHeader(workspace: workspace)
                    HStack(spacing: 6) {
                        autoRow
                            .disabled(workspace.isEditingShotPicture)
                        Spacer(minLength: 4)
                        MatchToReferenceButton(workspace: workspace)
                            .paletteTarget(.shotMatch)
                    }
                    adjustmentsStatusSlot
                    if !workspace.isEditingShotPicture { autoNotes }
                }

                LuttyDivider()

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
                                              onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .shotDelta) },
                                              isVideo: workspace.isVideo)
                        .disabled(workspace.selection == nil || !workspace.canEditActiveShotPicture)
                } else {
                    PictureAdjustmentControls(adjustments: $workspace.grade.picture,
                                              onEditingChanged: workspace.sliderEditing,
                                              onAuto: { workspace.runAutoStyleControls([$0]) },
                                              autoNotes: currentAutoNotes, paletteAnchors: true,
                                              showsHeader: false,
                                              onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: nil) },
                                              onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .clip) },
                                              isVideo: workspace.isVideo)
                        .disabled(workspace.selection == nil)

                    if workspace.isVideo && FrameFXSupport.capabilities.motionBlur.available {
                        MotionFrameFXControls(
                            workspace: workspace,
                            adjustments: $workspace.grade.picture,
                            onEditingChanged: workspace.sliderEditing
                        )
                        .disabled(workspace.selection == nil)
                    }

                    if workspace.grade.picture.withoutVignette != PictureAdjustments() {
                        saveCustomStyleFooterButton(
                            layerID: nil,
                            defaultName: "Custom Style",
                            adjustments: workspace.grade.picture.withoutVignette
                        )
                    }
                }
            }
        }
        .accessory { adjustmentsActionsMenu }
        .resetAction(title: adjustmentsResetTitle,
                     detail: "Resets the active adjustment sliders to neutral. ⌘Z restores them.",
                     target: "neutral",
                     disabled: !workspace.canResetActiveAdjustments) {
            workspace.resetActiveAdjustments()
        }
    }

    // 3. Style Layers (with conditional Layer and Mask sections directly underneath, `UX-047`).
    private var layersSection: some View {
        LuttyDisclosure("Style Layers", id: "styles.layers", systemImage: "square.3.layers.3d",
                        detail: layersDetail,
                        revealed: [.adjustMatchStrength, .addStyleLayer, .maskSubject, .maskOverlay, .maskObjects, .maskObjectSelect, .maskSticky, .duplicateInvertedMask].contains(tutorials.expected)) {
            MatchLayerCard(workspace: workspace)
            StyleLayerControls(layers: workspace.displayedStyleLayers, selectedID: $workspace.selectedStyleLayer,
                               brush: $workspace.styleBrush,
                               smartMasks: workspace.smartMaskRowContext,
                               rowMenu: { layer in
                                   StyleLayerMenu(workspace: workspace, layer: layer, onSaveCustomStyle: { target in
                                       modals.activeSheet = .saveCustomStyle(
                                           layerID: target.id,
                                           defaultName: target.name,
                                           adjustments: target.adjustments ?? PictureAdjustments()
                                       )
                                   })
                               },
                               onRowFocusChanged: { workspace.styleLayerRowFocused = $0 },
                               rowNativeMenu: { layer in
                                   StyleLayerMenu.nsMenu(workspace: workspace, layer: layer, onSaveCustomStyle: { target in
                                       modals.activeSheet = .saveCustomStyle(
                                           layerID: target.id,
                                           defaultName: target.name,
                                           adjustments: target.adjustments ?? PictureAdjustments()
                                       )
                                   })
                               },
                               onDeleteLayer: { layer in
                                   workspace.removeStyleLayer(layer.id)
                               })
                .disabled(workspace.selection == nil)
        }
        .accessory { addLayerMenu }
        .resetAction(title: "Remove All Layers",
                     detail: "Removes every style layer and the base style. ⌘Z restores them.",
                     disabled: !workspace.canResetStyleLayers) {
            workspace.resetStyleLayers()
        }
        .paletteTarget(.styleLayers)
        .onChange(of: workspace.selectedStyleLayer) { _, _ in
            if workspace.isEditingAdjustmentLayer {
                LuttySectionRegistry.open("styles.controls")
            }
        }
    }

    @ViewBuilder
    private func selectedLayerSections(_ layer: StyleLayerDecision) -> some View {
        StyleLayerSettingsSection(
            layer: layer,
            layers: workspace.displayedStyleLayers,
            brush: $workspace.styleBrush,
            choices: workspace.qualifiedStyleLayerChoices,
            wholeImageAdjustmentsTarget: workspace.isEditingShotPicture
                ? (workspace.activeShotPictureShot.map { "Shot \($0.index) offsets" } ?? "the active shot")
                : "the whole image",
            onEditingChanged: workspace.sliderEditing,
            canResetSettings: workspace.canResetStyleLayerSettings(layer),
            onResetSettings: { workspace.resetStyleLayerSettings(layer.id) },
            onResetTexture: { workspace.resetStyleLayerTexture(layer.id) }
        )
        .disabled(workspace.selection == nil)

        let fallbackMaskTarget = activeMaskTutorialTarget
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
        .tutorialTarget(activeMaskSectionTutorialTarget)
        .transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            if let fallbackMaskTarget, markers[.target(fallbackMaskTarget)] == nil {
                markers[.target(fallbackMaskTarget)] = anchor
            }
        }
    }

    // 4. Source — configuration section; always shows collapsed decoding summary (`UX-050`).
    private var sourceSection: some View {
        LuttyDisclosure("Source", id: "styles.source", systemImage: "gearshape.2",
                        detail: sourceDetail) {
            if workspace.isRawStill {
                LuttyPicker("RAW Rendering", selection: $workspace.grade.input,
                            choices: [.init(.display, "Camera"), .init(.cameraRaw, "Lutty (scene light)")])
                    .optionTooltip("RAW Rendering",
                                   detail: "Camera keeps macOS's RAW rendering. Lutty (scene light) develops linear light and renders it with Lutty's scene curve, so Light adjustments act on scene light.")
                if workspace.grade.input == .cameraRaw {
                    LuttyPicker("Base Contrast", selection: $workspace.grade.rendering,
                                choices: LogRendering.allCases.map { .init($0, $0.title) })
                        .optionTooltip("Base Contrast", detail: workspace.grade.rendering.detail)
                }
            }
            if workspace.isVideo {
                LuttyPicker("Input Profile", selection: $workspace.grade.input,
                            choices: InputProfile.videoProfiles.map { .init($0, $0.title) })
                    .focused($inputProfileFocused)
                    .id("lutty.styles.source.inputProfile")
                    .optionTooltip("Input Profile",
                                   detail: "Tells Lutty how the file was recorded. Display means it needs no conversion.")
                if workspace.grade.input.isLog {
                    LuttyPicker("Conversion", selection: Binding(
                        get: { workspace.grade.technicalLook?.id },
                        set: { id in workspace.grade.technicalLook = workspace.looks.first { $0.id == id } }
                    ), choices: [.init(nil, "Built-in")] +
                        workspace.looks.filter(\.canBeTechnical).map { .init($0.id, $0.title) })
                        .optionTooltip("Conversion",
                                       detail: "Chooses the LUT that converts camera log for display. Built-in uses Lutty's scene rendering.")
                    if workspace.grade.rendersScene {
                        LuttyPicker("Base Contrast", selection: $workspace.grade.rendering,
                                    choices: LogRendering.allCases.map { .init($0, $0.title) })
                            .optionTooltip("Base Contrast", detail: workspace.grade.rendering.detail)
                    }
                }
            }
            LuttyPicker("Normalise Source", selection: Binding(get: { workspace.grade.autoMode },
                                                               set: { workspace.setSourceAutoMode($0) }),
                        choices: AutoMode.allCases.map { .init($0, Self.normaliseSourceTitle($0)) })
                .optionTooltip("Normalise Source",
                               detail: "Normalises source exposure and white balance before Adjustments without moving any slider. Auto Adjust sets editable sliders instead.")
                .paletteTarget(.sourceAuto)
            if workspace.currentFolder != nil {
                LuttyIconButton(title: "Use Settings for New Files", systemImage: "folder.badge.gearshape",
                                detail: "Uses these source settings as the default for new files added to this folder.",
                                showsTitle: true, action: workspace.saveFolderDefaults)
            }
            PersonalAutoControls(workspace: workspace)
                .paletteTarget(.personalAuto)
            if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off {
                let exposure = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
                let wbDetail = "White balance gains: " + adjustment.whiteBalanceGains.map {
                    $0.formatted(.number.precision(.fractionLength(2)))
                }.joined(separator: " / ")
                Text("Source normalised (\(exposure) EV)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .optionTooltip("Source Normalised", detail: wbDetail)
            }
        }
        .resetAction(title: "Reset Source Settings",
                     detail: "Restores the default Input Profile, Base Contrast and Normalise Source. Does not touch Recipes. ⌘Z restores them.",
                     target: "defaults",
                     disabled: !workspace.canResetSourceSettings) {
            workspace.resetSourceSettings()
        }
    }

    // 5. Recipes — split out from Source (`UX-050`); UXP-7 exception with no ↺ reset button.
    private var recipesSection: some View {
        LuttyDisclosure("Recipes", id: "styles.recipes", systemImage: "doc.text",
                        detail: recipesDetail) {
            RecipeControls(workspace: workspace, batch: false)
        }
    }

    private func handleTutorialExpected(_ expected: TutorialTarget?) {
        switch expected {
        case .maskSubject, .maskOverlay, .maskObjects:
            if workspace.selectedStyleLayer == nil,
               let lastID = workspace.displayedStyleLayers.wrappedValue.last?.id {
                workspace.selectStyleLayer(lastID)
            }
            LuttySectionRegistry.open("styles.mask")
        case .maskObjectSelect:
            if workspace.selectedStyleLayer == nil,
               let lastID = workspace.displayedStyleLayers.wrappedValue.last?.id {
                workspace.selectStyleLayer(lastID)
            }
            LuttySectionRegistry.open("styles.mask")
            LuttySectionRegistry.open("styles.mask.controls")
        case .maskSticky:
            if workspace.selectedStyleLayer == nil,
               let lastID = workspace.displayedStyleLayers.wrappedValue.last?.id {
                workspace.selectStyleLayer(lastID)
            }
            LuttySectionRegistry.open("styles.mask")
            LuttySectionRegistry.open("styles.layer.maskRefine")
        case .duplicateInvertedMask:
            if workspace.selectedStyleLayer == nil,
               let lastID = workspace.displayedStyleLayers.wrappedValue.last?.id {
                workspace.selectStyleLayer(lastID)
            }
            LuttySectionRegistry.open("styles.layers")
        default:
            break
        }
    }

    @ViewBuilder
    private func modalSheetContent(_ sheet: ModalState.Sheet) -> some View {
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

    // MARK: Collapsed Header Summaries (`UX-048`, `UX-049`, `UX-050`, `UX-132`)

    private var libraryDisplayDetail: String {
        let mode = tilePreviewMode.wrappedValue.title
        return workspace.canResetStyleLibraryFilters ? "\(mode) · Filtered" : mode
    }

    private var libraryDetail: String? {
        var parts: [String] = []
        if let activeStyle = workspace.headerSummary(for: .styleLibrary), !activeStyle.isEmpty {
            parts.append(activeStyle)
        }
        let importedCount = workspace.looks.count
        if importedCount > 0 {
            parts.append(importedCount == 1 ? "1 imported" : "\(importedCount) imported")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Never repeats `"Whole Image"` (`UX-049`): blank (`nil`) at neutral, adjusted count when dirty,
    /// or `"Shot N offsets"` in shot scope.
    private var adjustmentsDetail: String? {
        if let layer = workspace.selectedAdjustmentLayer {
            let items = layer.adjustments.map { AdjustmentSummaryFormatter.summaryItems(for: $0, includeVignette: false) } ?? []
            guard !items.isEmpty else { return nil }
            return items.count == 1 ? "1 adjusted" : "\(items.count) adjusted"
        }
        if workspace.isEditingShotPicture {
            let shotLabel = workspace.activeShotPictureShot.map { "Shot \($0.index) offsets" } ?? "Shot offsets"
            let items = AdjustmentSummaryFormatter.summaryItems(for: workspace.shotPictureAdjustmentsBinding.wrappedValue, includeVignette: true)
            return items.isEmpty ? shotLabel : "\(shotLabel) · \(items.count) adjusted"
        }
        return workspace.headerSummary(for: .adjustments)
    }

    private var adjustmentsResetTitle: String {
        if let layer = workspace.selectedAdjustmentLayer {
            return "Reset \(layer.name)"
        }
        if workspace.isEditingShotPicture {
            return workspace.activeShotPictureShot.map { "Reset Shot \($0.index) Offsets" } ?? "Reset Shot Offsets"
        }
        return "Reset Adjustments (Whole Image)"
    }

    private var layersDetail: String? {
        let layers = workspace.displayedStyleLayers.wrappedValue
        guard !layers.isEmpty else { return nil }
        if layers.count == 1, let only = layers.first {
            let state = only.enabled ? StyleStackEditing.percent(only.strength) : "Hidden"
            return "1 layer · \(only.name) \(state)"
        }
        return "\(layers.count) layers"
    }

    private var sourceDetail: String {
        var parts: [String] = []
        if workspace.isRawStill {
            parts.append(workspace.grade.input == .cameraRaw ? "Lutty RAW" : "Camera RAW")
        } else if workspace.isVideo {
            parts.append(workspace.grade.input.title)
        } else {
            parts.append("Display")
        }
        if let problem = workspace.sourceInputProblem {
            parts.append("Looks like \(problem.shortName)")
        } else if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off {
            let ev = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
            parts.append("\(ev) EV")
        } else {
            parts.append("Normalise: \(Self.normaliseSourceTitle(workspace.grade.autoMode))")
        }
        return EditSummaryGenerator.configurationSummary(for: .custom(values: parts, fallback: "Display"))
    }

    private var recipesDetail: String? {
        let count = workspace.workflow.recipes.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 saved" : "\(count) saved"
    }

    // MARK: Style Library Controls (`UX-051`, `UX-056`)

    private var applyToOtherFilesMenu: some View {
        let counts = workspace.fileScopeCounts
        let hasOtherSelected = workspace.selectedTargets.contains { $0 != workspace.selection }
        let selectedAvailability = ActionAvailability.when(
            hasOtherSelected,
            item: FileScopeLabel.selectedFiles(counts.selected),
            requirement: "select another file; this one is the source"
        )
        let shownAvailability = ActionAvailability.when(
            counts.shown > 1 || (counts.shown == 1 && !workspace.visibleMedia.contains { $0 == workspace.selection }),
            item: FileScopeLabel.shownFiles(counts.shown, of: counts.total),
            requirement: counts.total <= 1 ? "add more files to the folder first" : "clear filters to show other files"
        )
        let folderLabel = "\(FileScopeLabel.wholeFolder) (\(counts.total))"
        let folderAvailability = ActionAvailability.when(
            counts.total > 1,
            item: folderLabel,
            requirement: "add more files to the folder first"
        )
        return LuttyTitleMenu(
            "Apply to…",
            systemImage: "square.stack",
            detail: "Copies this file's styles to other files in your selection, filter or folder. ⌘Z restores them.",
            accessibilityLabel: "Apply to…"
        ) {
            Button(selectedAvailability.inlineLabel(FileScopeLabel.selectedFiles(counts.selected))) {
                workspace.applyStyle(to: workspace.selectedTargets)
            }
            .disabled(selectedAvailability.isDisabled)
            .help(selectedAvailability.menuHelpTag ?? "Copy this file's styles to the selected files.")

            Button(shownAvailability.inlineLabel(FileScopeLabel.shownFiles(counts.shown, of: counts.total))) {
                workspace.applyStyle(to: Set(workspace.visibleMedia))
            }
            .disabled(shownAvailability.isDisabled)
            .help(shownAvailability.menuHelpTag ?? "Copy this file's styles to every shown file.")

            if counts.picked > 0 {
                Button(FileScopeLabel.pickedFiles(counts.picked)) {
                    let picked = Set(workspace.media.filter { workspace.workflow.mark(for: $0) == .pick })
                    workspace.applyStyle(to: picked)
                }
                .help("Copy this file's styles to every file marked Pick.")
            }

            Button(folderAvailability.inlineLabel(folderLabel)) {
                workspace.applyLookToFolder()
            }
            .disabled(folderAvailability.isDisabled)
            .help(folderAvailability.menuHelpTag ?? "Copy this file's styles to every file in the folder.")

            Divider()

            Toggle("Also Copy Input Profile", isOn: $workspace.copyStyleInput)
                .help("Also copies this file's Input Profile and log Conversion alongside its styles.")
        }
        .fixedSize()
        .disabled(workspace.selection == nil)
    }

    private func collectionTooltip(_ collection: StyleCollection?) -> String {
        switch collection {
        case nil: "Shows one group of styles. Currently showing All Styles."
        case .photo: "Shows one group of styles. Photo styles mimic still photography and film stocks."
        case .artistic: "Shows one group of styles. Artistic styles apply bold colour and monochrome looks."
        case .cinematic: "Shows one group of styles. Cinematic styles give footage film-like contrast and toning."
        case .custom: "Shows one group of styles. Custom lists styles you saved from Adjustments."
        }
    }

    // MARK: Section Accessories & Auto Adjust (`UX-052`, `UX-053`, `UX-054`, `UX-055`)

    private static func normaliseSourceTitle(_ mode: AutoMode) -> String {
        switch mode {
        case .folderDefault: "Folder Default"
        case .auto: "Exposure & White Balance"
        case .color: "Colour Only"
        case .tone: "Tone Only"
        case .off: "Off"
        }
    }

    private var sourceNormalisedPrefix: String? {
        guard let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off else { return nil }
        let exposure = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
        return "Source normalised (\(exposure) EV) —"
    }

    private var addLayerMenu: some View {
        LuttyTitleMenu(
            "Add",
            systemImage: "plus",
            detail: "Creates a new adjustment brush or style layer, or jumps to Style Library.",
            accessibilityLabel: "Add layer"
        ) {
            Button("New Adjustment Brush") {
                // A fresh brush needs Mask + Adjustments co-visible first; Layer settings stay collapsed.
                UserDefaults.standard.set(false, forKey: StyleLayerMenu.settingsExpandedKey)
                workspace.newAdjustmentBrush()
            }
                .disabled(workspace.selection == nil)
                .accessibilityIdentifier("lutty.styles.target.newBrush")
            Menu("Brush In a Style") {
                ForEach(workspace.qualifiedStyleLayerChoices) { choice in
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
        }
        .fixedSize()
        .tutorialTarget(.addStyleLayer)
    }

    private var activeMaskSectionTutorialTarget: TutorialTarget? {
        switch tutorials.expected {
        case .maskSubject: .maskSubject
        case .maskOverlay: .maskOverlay
        case .maskObjects, .maskObjectSelect, .maskSticky:
            settings.isSectionExpanded("styles.mask", default: LuttySectionRegistry.defaultExpanded) ? nil : tutorials.expected
        default: nil
        }
    }

    private var activeMaskTutorialTarget: TutorialTarget? {
        switch tutorials.expected {
        case .maskSubject: .maskSubject
        case .maskOverlay: .maskOverlay
        case .maskObjects: .maskObjects
        case .maskObjectSelect: .maskObjectSelect
        case .maskSticky: .maskSticky
        default: nil
        }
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

    /// Secondary overflow actions for Adjustments (`UX-053`, `UX-054`): Save as Custom Style… is promoted to
    /// the section foot and Reset lives solely on the header `↺`, leaving `⋯` for Move Adjustments to Brush….
    @ViewBuilder
    private var adjustmentsActionsMenu: some View {
        if !workspace.isEditingAdjustmentLayer && !workspace.isEditingShotPicture {
            let moveAvailability = ActionAvailability.when(
                workspace.selection != nil && workspace.adjustmentBrushTransferPlan.canMoveAny,
                item: "Move Adjustments to Brush…",
                requirement: workspace.selection == nil
                    ? "open or select a file first"
                    : "move an eligible adjustment slider first"
            )
            LuttyIconMenu(
                title: "Adjustment Actions",
                systemImage: "ellipsis",
                detail: moveAvailability.tooltip(whenEnabled: "Moves Whole Image adjustments onto a brush layer.")
            ) {
                Button(moveAvailability.inlineLabel("Move Adjustments to Brush…")) {
                    modals.activeSheet = .moveToBrush
                }
                .disabled(moveAvailability.isDisabled)
                .help(moveAvailability.menuHelpTag ?? "Transfer Whole Image adjustments into a new adjustment brush layer.")
            }
        }
    }

    private func saveCustomStyleFooterButton(
        layerID: UUID?,
        defaultName: String,
        adjustments: PictureAdjustments
    ) -> some View {
        LuttyIconButton(
            title: "Save as Custom Style…",
            systemImage: "square.and.arrow.down.on.square",
            detail: "Saves these slider values to Style Library › Custom so you can reuse them on other files.",
            showsTitle: true
        ) {
            modals.activeSheet = .saveCustomStyle(
                layerID: layerID,
                defaultName: defaultName,
                adjustments: adjustments
            )
        }
        .disabled(workspace.selection == nil)
    }

    /// Single priority status line under Auto + Match (`Plan 100 A2-19`):
    /// running/error match status > active match link > source normalised link > starter tip.
    @ViewBuilder
    private var adjustmentsStatusSlot: some View {
        let matchState = workspace.shotMatchState
        let layersExpanded = settings.isSectionExpanded("styles.layers", default: LuttySectionRegistry.defaultExpanded)
            || workspace.styleBrush.enabled
            || tutorials.expected == .adjustMatchStrength
        let cardVisible = workspace.activeShotMatch != nil && layersExpanded
        let hasActiveMatchNote = (!cardVisible && matchState.phase == .matchingSingle && matchState.showSpinner)
            || (!cardVisible && matchState.singleErrorMessage != nil)
            || (matchState.phase == .idle && (matchState.singleLastSummary?.contains("cancelled") ?? false))

        if hasActiveMatchNote {
            ShotMatchStatusNotes(workspace: workspace)
        } else if !workspace.isEditingShotPicture {
            if let match = workspace.activeShotMatch {
                let name = ShotMatchFormat.referenceName(match.reference)
                HStack(spacing: 4) {
                    Text("Matched to \(name) —")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Adjust") {
                        LuttySectionRegistry.open("styles.layers")
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Adjust Shot Match", detail: "Opens Style Layers to adjust this file's Shot Match card.")
                }
            } else if let sourceNormalisedPrefix {
                HStack(spacing: 4) {
                    Text(sourceNormalisedPrefix)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Button("change in Source") {
                        LuttySectionRegistry.open("styles.source")
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Normalise Source", detail: "Opens Source to change or turn off Normalise Source.")
                }
            } else if !starterTipDismissed && workspace.grade.picture.withoutDepth == PictureAdjustments() && currentReport == nil {
                adjustmentsStarterTip
            }
        }
    }

    private var adjustmentsStarterTip: some View {
        HStack(spacing: 6) {
            Text("New to this? Try Auto Adjust, then Exposure and Warmth.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                starterTipDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss tip")
            .optionTooltip("Dismiss Tip", detail: "Hides this starter tip.")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
    }

    private static func methodSubtitle(_ method: StyleAutoMethod) -> String {
        switch method {
        case .balanced: "full correction"
        case .subtle: "half of Balanced"
        case .levels: "stretches blacks and whites"
        }
    }

    private var autoRow: some View {
        let shotScope = workspace.isEditingShotPicture
        let shotReason = "Auto Adjust sets the clip's Adjustments. Switch the scope to Clip to run it."
        return HStack(spacing: 6) {
            LuttyIconButton(title: "Auto Adjust", systemImage: "wand.and.stars",
                            detail: shotScope ? shotReason : "Sets Exposure, Warmth & Tint, Brilliance and tone from this picture using "
                                + "the \(settings.styleAutoMethod.title) method, leaving the values editable. ⌘Z restores them.",
                            showsTitle: true) {
                workspace.runAutoStyleControls(method: settings.styleAutoMethod)
            }
            LuttyIconMenu(title: "Auto Adjust Options", systemImage: "chevron.down",
                          detail: shotScope ? shotReason : "Choose Auto Adjust method (\(settings.styleAutoMethod.title)) or run on a single control.") {
                Section("Method") {
                    ForEach(StyleAutoMethod.allCases) { method in
                        Button {
                            settings.styleAutoMethod = method
                        } label: {
                            let itemTitle = "\(method.title) — \(Self.methodSubtitle(method))"
                            if settings.styleAutoMethod == method {
                                Label(itemTitle, systemImage: "checkmark")
                            } else {
                                Text(itemTitle)
                            }
                        }
                    }
                }
                Section("Run Auto Adjust On") {
                    Button("Everything Auto Adjust Can Set") { workspace.runAutoStyleControls(method: settings.styleAutoMethod) }
                    Button("Exposure") { workspace.runAutoStyleControls([.exposure], method: settings.styleAutoMethod) }
                    Button("Warmth & Tint") {
                        workspace.runAutoStyleControls(StyleAutoControl.temperature, method: settings.styleAutoMethod)
                    }
                    Button("Brilliance") { workspace.runAutoStyleControls([.brilliance], method: settings.styleAutoMethod) }
                    Button("Tone") {
                        workspace.runAutoStyleControls(StyleAutoControl.tone, method: settings.styleAutoMethod)
                    }
                    Button("Vibrance") { workspace.runAutoStyleControls([.vibrance], method: settings.styleAutoMethod) }
                }
            }
            .opacity(shotScope ? LuttyTheme.disabledOpacity : 1)
            if workspace.styleAutoRunning {
                ProgressView().controlSize(.small).accessibilityLabel("Measuring")
            }
        }
        .disabled(workspace.selection == nil || workspace.styleAutoRunning)
    }

    /// Visible one-line Auto Adjust summary with expandable Details (`UX-052`), keeping `styles.autoNotes` registered.
    @ViewBuilder
    private var autoNotes: some View {
        if let report = currentReport, !report.notes.isEmpty {
            let summaryLine = report.notes.prefix(3)
                .map { "\($0.control.title) \(Self.format($0))" }
                .joined(separator: " · ")
            LuttyDisclosure(summaryLine, id: "styles.autoNotes",
                            detail: "Details", level: .group, defaultExpanded: false) {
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
    let style: CustomAdjustmentStyle
    @ObservedObject var workspace: Workspace
    let onRename: () -> Void

    var body: some View {
        let summary = AdjustmentSummaryFormatter.summaryItems(for: style.adjustments, includeVignette: false)
        let summaryText = summary.isEmpty ? "Neutral" : summary.prefix(2).joined(separator: " · ")

        VStack(spacing: 0) {
            VStack(spacing: 1) {
                Text(style.name)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .lineLimit(2)
                    .minimumScaleFactor(0.85)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(LuttyTheme.primary)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .frame(height: 32)
            .background(LuttyTheme.canvas)

            ZStack(alignment: .bottomLeading) {
                LuttyTheme.raised
                VStack(alignment: .leading, spacing: 3) {
                    Text(summaryText)
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Spacer(minLength: 0)
                    HStack(spacing: 0) {
                        Image(systemName: "slider.horizontal.3")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .frame(width: 17, height: 16)
                            .background(.black.opacity(0.83), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                        Spacer(minLength: 2)
                        Text("Custom")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .padding(.horizontal, 4)
                            .frame(height: 16)
                            .background(.black.opacity(0.83), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                    }
                    .foregroundStyle(.white)
                }
                .padding(3)
            }
            .frame(height: 44)
        }
        .clipShape(.rect(cornerRadius: LuttyTheme.badgeCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        }
        .opacity(workspace.selection == nil ? LuttyTheme.disabledOpacity : 1)
        .contentShape(Rectangle())
        .overlay {
            if workspace.selection != nil {
                StyleTilePointer(
                    single: { _ in useOnly() },
                    double: { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                )
                .accessibilityHidden(true)
            }
        }
        .contextMenu {
            Button("Use Only \(style.name)") { workspace.applyCustomAdjustmentStyle(style, mode: .only) }
                .disabled(workspace.selection == nil)
            Button("Add \(style.name) as Layer") { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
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
                + (workspace.brushEditing
                    ? "\nFinish painting (Done or Esc) to use it alone. Double-click adds it as a layer and stops painting."
                    : "\nClick to use it alone; double-click to add it as a layer. Right-click to brush it in, rename or delete. ⌘Z undoes a replace.")
        )
        .focusable(workspace.selection != nil)
        .onKeyPress(keys: [.return, .space]) { event in
            guard workspace.selection != nil, event.phase == .down else { return .ignored }
            useOnly()
            return .handled
        }
        .accessibilityRepresentation {
            Button(style.name) {
                useOnly()
            }
            .accessibilityValue("Custom style")
            .accessibilityActions {
                if workspace.selection != nil {
                    Button("Add as Layer") { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                    Button("Brush In") { workspace.applyCustomAdjustmentStyle(style, mode: .brush) }
                    Button("Apply, Then Brush Out") { workspace.applyCustomAdjustmentStyle(style, mode: .brushOut) }
                }
                Button("Rename…", action: onRename)
                Button("Delete") { workspace.deleteCustomAdjustmentStyle(style.id) }
            }
        }
    }

    /// Single-click "use alone" commit, blocked with a target-bar pulse while brush painting.
    private func useOnly() {
        guard workspace.selection != nil else { return }
        if workspace.brushEditing {
            workspace.notifyBrushTileBlocked()
            return
        }
        workspace.applyCustomAdjustmentStyle(style, mode: .only)
    }
}

/// Conditional pinned header directly below the Styles inspector masthead (`UX-049`, `UX-057`):
/// shown ONLY when there is a target choice (an adjustment layer or multiple shots exist) or while brush painting.
/// Turns the target pill into a real target-switching menu while keeping `Done` separate during painting.
struct StylesEditingTargetHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var conflict = StylesBrushConflictNotice.shared

    /// Target-bar title with an explicit slider scope while painting: Adjustments edit this layer
    /// only for Adjustment Brushes; a plain Style Layer's sliders still edit the Whole Image.
    private var targetScopeTitle: String {
        guard workspace.isStyleBrushTargetActive,
              let layer = workspace.selectedStyleLayerDecision else {
            return workspace.editingTargetTitle
        }
        return layer.isAdjustmentLayer
            ? "Painting \(layer.name) · Sliders: This Layer"
            : "Painting \(layer.name) · Sliders: Whole Image"
    }

    var body: some View {
        if workspace.showsStylesTargetHeader {
            let maskedLayer = workspace.styleTileMaskedTargetLayer
            let active = workspace.isStyleBrushTargetActive || maskedLayer != nil || workspace.isEditingAdjustmentLayer || workspace.isEditingShotPicture
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if workspace.isStyleBrushTargetActive {
                        Image(systemName: workspace.editingTargetSymbol)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                            .accessibilityHidden(true)
                        Text(targetScopeTitle)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .optionTooltip("Editing Target", detail: targetScopeTitle)
                        Button("Done") {
                            workspace.endBrushing()
                        }
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .buttonStyle(LuttyButtonStyle(prominent: true))
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityLabel("Done painting")
                        .optionTooltip("Done Painting", detail: "Exits brush paint mode and keeps this layer selected. Painted strokes stay.", action: .toggleBrush)
                    } else if let masked = maskedLayer {
                        Image(systemName: workspace.editingTargetSymbol)
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                            .accessibilityHidden(true)
                        Text(masked.styleKey == nil
                             ? "\(masked.name) · Pick a style below"
                             : "\(masked.name) · Styles target mask")
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.accent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .optionTooltip("Masked Style Target", detail: "Clicking any tile in Style Library applies that look directly to \(masked.name) without replacing other layers.")
                        if workspace.clickMaskEditing {
                            Button("Done") {
                                workspace.setClickMaskEditing(false)
                            }
                            .font(LuttyTheme.secondaryFont.weight(.semibold))
                            .buttonStyle(LuttyButtonStyle(prominent: true))
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        Button("Whole Image") {
                            workspace.setClickMaskEditing(false)
                            workspace.selectWholeImageTarget()
                        }
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .buttonStyle(LuttyButtonStyle())
                        .fixedSize(horizontal: true, vertical: false)
                        .accessibilityIdentifier("lutty.styles.target.wholeImage")
                        .optionTooltip("Whole Image", detail: "Deselects this mask so Style Library tiles style the whole picture.")
                    } else {
                        targetMenu(active: active)
                        if workspace.isEditingAdjustmentLayer {
                            Button("Whole Image") {
                                workspace.selectWholeImageTarget()
                            }
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .buttonStyle(LuttyButtonStyle())
                            .fixedSize(horizontal: true, vertical: false)
                            .accessibilityIdentifier("lutty.styles.target.wholeImage")
                            .optionTooltip("Whole Image", detail: "Returns Adjustments sliders to Whole Image.")
                        }
                    }
                }
                .padding(.horizontal, (workspace.isStyleBrushTargetActive || maskedLayer != nil) ? 8 : 0)
                .padding(.vertical, (workspace.isStyleBrushTargetActive || maskedLayer != nil) ? 4 : 0)
                .frame(minHeight: LuttyTheme.formControlHeight)
                .background {
                    if workspace.isStyleBrushTargetActive || maskedLayer != nil {
                        LuttyTheme.optionSurface(selected: active, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Editing target")
                .accessibilityValue(targetScopeTitle)
                .accessibilityIdentifier("lutty.styles.targetHeader")

                if let guardNotice = workspace.brushTileGuardNotice {
                    Label(guardNotice, systemImage: "exclamationmark.circle")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                        .accessibilityLabel(guardNotice)
                }

                if let conflictMessage = conflict.message, workspace.isStyleBrushTargetActive,
                   conflictMessage != workspace.brushTileGuardNotice {
                    Label(conflictMessage, systemImage: "exclamationmark.circle")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.warning)
                        .lineLimit(1)
                }
            }
        }
    }

    private func targetMenu(active: Bool) -> some View {
        let isWholeImage = !workspace.isEditingAdjustmentLayer && !workspace.isEditingShotPicture
        let hasShots = workspace.shotPictureShots.count > 1 || workspace.isEditingShotPicture

        return LuttyTitleMenu(
            workspace.editingTargetTitle,
            systemImage: workspace.editingTargetSymbol,
            isActive: active,
            fillsWidth: true,
            detail: "Chooses whether Adjustments sliders change Whole Image, an adjustment layer, or the shot under the playhead.",
            accessibilityLabel: "Editing target"
        ) {
            Button {
                workspace.selectWholeImageTarget()
            } label: {
                if isWholeImage {
                    Label("Whole Image", systemImage: "checkmark")
                } else {
                    Text("Whole Image")
                }
            }
            .accessibilityIdentifier("lutty.styles.target.wholeImage")

            let layers = workspace.adjustmentLayersTopFirst
            if !layers.isEmpty {
                Divider()
                Section("Adjustment Layers") {
                    ForEach(layers) { layer in
                        Button {
                            workspace.selectAdjustmentTarget(layer.id)
                        } label: {
                            if workspace.selectedAdjustmentLayer?.id == layer.id {
                                Label(layer.name, systemImage: "checkmark")
                            } else {
                                Text(layer.name)
                            }
                        }
                    }
                }
            }

            if hasShots {
                let shotTitle = workspace.activeShotPictureShot.map { "Shot \($0.index) offsets" } ?? "Current shot offsets"
                Divider()
                Button {
                    workspace.selectShotOffsetsTarget()
                } label: {
                    if workspace.isEditingShotPicture {
                        Label(shotTitle, systemImage: "checkmark")
                    } else {
                        Text(shotTitle)
                    }
                }
                .disabled(workspace.showingTimelineGap)
            }
        }
        .accessibilityValue(workspace.editingTargetTitle)
    }
}
