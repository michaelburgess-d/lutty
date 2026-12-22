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
        @Published var showAddMaskPopover = false
        @Published var addMaskInitialTab: AddMaskChooserTab = .subject
        @Published var showApplyEditsTo = false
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
        let _ = BodyCounts.note("StylesPanel")
        Group {
            // section-inventory: header
            if workspace.drilledLocalMaskLayer == nil, let problem = workspace.sourceInputProblem {
                sourceProblemBanner(problem)
            }

            if let drilledMask = workspace.drilledLocalMaskLayer {
                level2DrilledMaskSections(drilledMask)
            } else {
                StylesLibrarySectionView(
                    workspace: workspace,
                    tutorials: tutorials,
                    settings: settings,
                    maskLayer: nil,
                    searchFocused: $searchFocused,
                    tilePreviewMode: tilePreviewMode,
                    showApplyEditsTo: $modals.showApplyEditsTo,
                    onRenameCustomStyle: { modals.activeSheet = .renameCustomStyle($0) }
                )
                LookLocalMasksSection(
                    workspace: workspace,
                    showAddMaskPopover: $modals.showAddMaskPopover,
                    addMaskInitialTab: $modals.addMaskInitialTab,
                    onSaveCustomStyle: { target in
                        modals.activeSheet = .saveCustomStyle(
                            layerID: target.id,
                            defaultName: target.name,
                            adjustments: target.adjustments ?? PictureAdjustments()
                        )
                    }
                )
                StylesWholeImageAdjustmentsSectionView(
                    workspace: workspace,
                    tutorials: tutorials,
                    settings: settings,
                    starterTipDismissed: $starterTipDismissed,
                    onMoveToBrush: { modals.activeSheet = .moveToBrush },
                    onSaveCustomStyle: { layerID, defaultName, adjustments in
                        modals.activeSheet = .saveCustomStyle(
                            layerID: layerID,
                            defaultName: defaultName,
                            adjustments: adjustments
                        )
                    }
                )
                StylesSourceSectionView(
                    workspace: workspace,
                    inputProfileFocused: $inputProfileFocused
                )
                recipesSection
            }
        }
        .undoNoticeBanner(StylesUndoNotices.shared)
        .onChange(of: workspace.pendingOpenBrushPresets, initial: true) { _, pending in
            guard pending else { return }
            workspace.pendingOpenBrushPresets = false
            LuttySectionRegistry.open("styles.layers")
            modals.addMaskInitialTab = .brush
            DispatchQueue.main.async {
                modals.showAddMaskPopover = true
            }
        }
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
        .modifier(StarterTipDismissal(workspace: workspace, dismissed: $starterTipDismissed))
        .onChange(of: tutorials.expected, initial: true) { _, expected in
            handleTutorialExpected(expected)
        }
        .onAppear {
            workspace.syncCustomStylesFromStore()
        }
        .sheet(item: $modals.activeSheet) { sheet in
            modalSheetContent(sheet)
        }
        .sheet(item: $workspace.personalAutoReview) { review in
            PersonalAutoReviewSheet(workspace: workspace, review: review)
        }
    }

    // MARK: - Level 2 (Drilled Into One Local Mask)

    @ViewBuilder
    private func level2DrilledMaskSections(_ layer: StyleLayerDecision) -> some View {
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
            canResetMask: workspace.canResetSmartMaskRefinement(layer) || !layer.strokes.isEmpty,
            onResetMask: {
                if layer.mask == .smart {
                    workspace.resetSmartMaskRefinement(layer.id)
                } else {
                    workspace.clearStyleLayerMask(layer.id)
                }
            }
        )
        .disabled(workspace.selection == nil)
        .tutorialTarget(activeMaskSectionTutorialTarget)
        .transformAnchorPreference(key: TutorialTargetPreference.self, value: .bounds) { markers, anchor in
            if let fallbackMaskTarget, markers[.target(fallbackMaskTarget)] == nil {
                markers[.target(fallbackMaskTarget)] = anchor
            }
        }

        StylesLibrarySectionView(
            workspace: workspace,
            tutorials: tutorials,
            settings: settings,
            maskLayer: layer,
            searchFocused: $searchFocused,
            tilePreviewMode: tilePreviewMode,
            showApplyEditsTo: $modals.showApplyEditsTo,
            onRenameCustomStyle: { modals.activeSheet = .renameCustomStyle($0) }
        )

        StylesMaskAdjustmentsSectionView(
            workspace: workspace,
            layer: layer,
            onSaveCustomStyle: { layerID, defaultName, adjustments in
                modals.activeSheet = .saveCustomStyle(
                    layerID: layerID,
                    defaultName: defaultName,
                    adjustments: adjustments
                )
            }
        )
        .tutorialTarget(.localAdjust)
    }

    private func sourceProblemBanner(_ problem: SourceInputProblem) -> some View {
        LuttyErrorBanner(problem.bannerMessage) {
            Button("Fix in Input Profile") {
                LuttySectionRegistry.open("styles.source")
                DispatchQueue.main.async { inputProfileFocused = true }
            }
            .font(LuttyTheme.secondaryFont.weight(.semibold))
            .buttonStyle(LuttyButtonStyle(prominent: true))
            .optionTooltip("Fix in Input Profile", detail: "Opens Input Profile so you can pick the matching log or HDR profile.")
        }
        .accessibilityIdentifier("lutty.styles.sourceProblemBanner")
    }

    // MARK: - 5. Recipes

    private var recipesSection: some View {
        LuttyDisclosure(
            "Recipes",
            id: "styles.recipes",
            systemImage: "doc.text",
            detail: recipesDetail
        ) {
            RecipeControls(workspace: workspace, batch: false)
        }
    }

    // MARK: - Tutorials & Modals

    private func handleTutorialExpected(_ expected: TutorialTarget?) {
        switch expected {
        case .maskSubject, .maskOverlay, .maskObjects, .maskObjectSelect, .maskSticky:
            if workspace.drilledLocalMaskLayer == nil,
               let localID = workspace.localMaskLayers.last?.id {
                workspace.drillIntoLocalMask(localID)
            }
            LuttySectionRegistry.open("styles.mask")
        case .duplicateInvertedMask:
            LuttySectionRegistry.open("styles.layers")
        // STYLES & TOUCHUP tutorials: paint and adjust inside the Brush mask the tutorial added.
        case .brushStroke, .localAdjust:
            if workspace.drilledLocalMaskLayer == nil,
               let brushID = workspace.localMaskLayers.last(where: { $0.mask.usesBrush })?.id {
                workspace.drillIntoLocalMask(brushID)
            }
            if expected == .brushStroke {
                LuttySectionRegistry.open("styles.mask")
            } else {
                LuttySectionRegistry.open("styles.controls")
                LuttySectionRegistry.open("styles.controls.light")
            }
        // PICTURE tutorials (round 2): open the Adjustments group the step works in, and show custom styles.
        case .autoAdjust, .adjustLight, .sectionCompare, .saveCustomStyle:
            guard workspace.drilledLocalMaskLayer == nil else { break }
            LuttySectionRegistry.open("styles.controls")
            if expected == .adjustLight { LuttySectionRegistry.open("styles.controls.light") }
        case .adjustColour:
            guard workspace.drilledLocalMaskLayer == nil else { break }
            LuttySectionRegistry.open("styles.controls")
            LuttySectionRegistry.open("styles.controls.color")
        case .applyCustomStyle:
            if let collection = workspace.styleCollection, collection != .custom {
                workspace.styleCollection = nil
            }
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

    private var recipesDetail: String? {
        let count = workspace.workflow.recipes.count
        guard count > 0 else { return nil }
        return count == 1 ? "1 saved" : "\(count) saved"
    }

    private var activeMaskSectionTutorialTarget: TutorialTarget? {
        switch tutorials.expected {
        case .maskSubject: .maskSubject
        case .maskOverlay: .maskOverlay
        case .maskObjects, .maskObjectSelect, .maskSticky:
            settings.isSectionExpanded("styles.mask", default: LuttySectionRegistry.defaultExpanded) ? nil : tutorials.expected
        case .brushStroke: .brushStroke // STYLES & TOUCHUP tutorials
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
}

/// Dismisses the Adjustments starter tip on the first adjustment. A modifier of its own, so a slider drag does not
/// redraw every section of the panel.
@MainActor
private struct StarterTipDismissal: ViewModifier {
    @ObservedObject var workspace: Workspace
    @Binding var dismissed: Bool

    func body(content: Content) -> some View {
        content.onChange(of: workspace.grade.picture) { _, next in
            if !dismissed && !workspace.styleAutoRunning && next.withoutDepth != PictureAdjustments() {
                dismissed = true
            }
        }
    }
}

// MARK: - 1. Style Library (Level 1) / Style on Mask (Level 2)

private struct StylesLibrarySectionView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject var settings: LuttySettings
    let maskLayer: StyleLayerDecision?
    let searchFocused: FocusState<Bool>.Binding
    let tilePreviewMode: Binding<StyleTilePreviewMode>
    @Binding var showApplyEditsTo: Bool
    let onRenameCustomStyle: (CustomAdjustmentStyle) -> Void
    @Environment(\.inspectorPopoverEdge) private var popoverEdge

    var body: some View {
        let title = maskLayer == nil ? "Style Library" : "Style on Mask"
        let detail = maskLayer.map(maskStyleDetail(for:)) ?? libraryDetail
        let hasBaseLooks = maskLayer == nil
            && workspace.selection != nil
            && (workspace.ignoringSliderTicks { workspace.grade.look != nil }
                || workspace.baseLookLayers.contains { $0.enabled && $0.hasActiveContent })
        LuttyDisclosure(
            title,
            id: "styles.library",
            systemImage: "camera.filters",
            detail: detail,
            revealed: tutorialStyle != nil || (maskLayer == nil && tutorials.expected == .lookStrength)
                || (maskLayer == nil && tutorials.expected == .applyCustomStyle) // PICTURE tutorials (round 2)
        ) {
            HStack(spacing: 6) {
                LuttySearchField("Search styles", text: $workspace.styleSearch, focusBinding: searchFocused)
                    .frame(minWidth: 72)
                    .optionTooltip("Search Styles", detail: "Filters styles by name.")
                    .onAppear {
                        guard workspace.searchFocusRequest?.target == .stylesInspector else { return }
                        workspace.searchFocusRequest = nil
                        DispatchQueue.main.async { searchFocused.wrappedValue = true }
                    }
                if maskLayer == nil {
                    LuttyIconButton(
                        title: "Import…",
                        systemImage: "square.and.arrow.down",
                        detail: "Adds LUT files (.cube, .3dl) or Lightroom and darktable presets to the library.",
                        shortcut: .importStyles,
                        showsTitle: true,
                        action: workspace.importLooks
                    )
                    applyEditsToButton
                }
            }

            LuttyPicker(
                "Collection",
                selection: $workspace.styleCollection,
                choices: [.init(nil, "All Styles")] + StyleCollection.allCases.map { .init($0, $0.rawValue) },
                isActive: workspace.styleCollection != nil
            )
            .optionTooltip("Collection", detail: collectionTooltip(workspace.styleCollection))

            let lutWarnings = workspace.ignoringSliderTicks { workspace.grade.lutWarnings }
            if let firstWarning = lutWarnings.first {
                let extra = lutWarnings.count - 1
                Label(
                    extra > 0 ? "\(firstWarning) (+\(extra) more)" : firstWarning,
                    systemImage: "exclamationmark.triangle"
                )
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.warning)
                .fixedSize(horizontal: false, vertical: true)
                .optionTooltip("Style Warnings", detail: lutWarnings.joined(separator: "\n"))
            } else if let notice = workspace.styleNotice {
                LuttyRowNote(notice)
            }

            if workspace.styleCollection == .custom && workspace.visibleCustomStyles.isEmpty {
                LuttyRowNote(
                    workspace.customStyles.isEmpty
                        ? "No saved custom styles yet. Move any slider in Adjustments, then click Save as Custom Style…."
                        : "No custom styles match “\(workspace.styleSearch)”."
                )
            }

            if maskLayer == nil && workspace.selection != nil && workspace.styleSearch.isEmpty {
                SuggestedStylesRow(workspace: workspace)
            }

            let tilePhoto = tilePreviewMode.wrappedValue == .thisPicture ? workspace.styleLibraryThumbnailPhoto : nil
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: StyleTile.libraryWidth, maximum: StyleTile.libraryWidth), spacing: 7)],
                alignment: .leading,
                spacing: 7
            ) {
                if workspace.styleCollection != .custom {
                    StyleTile(
                        title: maskLayer == nil ? "Original" : "None",
                        look: nil,
                        workspace: workspace,
                        photo: tilePhoto
                    )
                }
                // PICTURE tutorials (round 2): the newest custom style carries the `apply-custom-style` marker.
                let newestCustomStyleID = maskLayer == nil
                    ? workspace.visibleCustomStyles.max { $0.updatedAt < $1.updatedAt }?.id
                    : nil
                ForEach(workspace.visibleCustomStyles) { customStyle in
                    CustomStyleTile(
                        style: customStyle,
                        workspace: workspace,
                        photo: tilePhoto,
                        onRename: { onRenameCustomStyle(customStyle) }
                    )
                    .tutorialTarget(customStyle.id == newestCustomStyleID ? .applyCustomStyle : nil)
                }
                if workspace.styleCollection != .custom {
                    let list = styleList
                    ForEach(list.styles) { look in
                        StyleTile(
                            title: look.title,
                            look: look,
                            workspace: workspace,
                            photo: tilePhoto,
                            qualifier: workspace.styleKindQualifier(look, repeated: list.repeated)
                        )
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

            // Level 1: Multi-LUT Active Looks Stack directly beneath the Styles Palette (`Plan 107`).
            if maskLayer == nil {
                LookBaseStackView(workspace: workspace)
            } else if let maskLayer, maskLayer.styleKey != nil || maskLayer.texture != nil {
                // Level 2: Texture (Glow / Halation / Film Grain) for this mask, supporting hybrid masks too.
                StyleLayerTextureDisclosure(
                    layer: maskLayer,
                    layers: workspace.displayedStyleLayers,
                    onEditingChanged: workspace.sliderEditing,
                    onResetTexture: { workspace.resetStyleLayerTexture(maskLayer.id) }
                )
                .disabled(workspace.selection == nil)
            }

            LuttyDisclosure(
                "Thumbnail View",
                id: "styles.library.display",
                detail: libraryDisplayDetail,
                level: .group
            ) {
                LuttyPicker(
                    "Tile Preview",
                    selection: tilePreviewMode,
                    choices: StyleTilePreviewMode.allCases.map { .init($0, $0.title) }
                )
                .optionTooltip(
                    "Tile Preview",
                    detail: "Shows styles on this picture by default, or switches to the shared sample scene as a cross-file reference."
                )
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
        .compareAction(
            active: maskLayer == nil && workspace.activeSectionCompare == .stylesLibrary,
            disabled: !hasBaseLooks,
            help: "Toggle Before/After for Style Library looks."
        ) {
            workspace.toggleSectionCompare(.stylesLibrary)
        }
        .id("lutty.styles.library.header")
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .stylesInspector else { return }
            if settings.isSectionExpanded("styles.library", default: LuttySectionRegistry.defaultExpanded)
                || tutorialStyle != nil {
                workspace.searchFocusRequest = nil
                DispatchQueue.main.async { searchFocused.wrappedValue = true }
            } else {
                LuttySectionRegistry.open("styles.library")
            }
        }
    }

    private var applyEditsToButton: some View {
        LuttyIconButton(
            title: "Apply Edits to…",
            systemImage: "square.stack",
            detail: "Choose edit groups (Styles, Adjustments, Source Profile, and more) and apply them to Selected, Shown, Picked, or Whole folder in one undoable step.",
            showsTitle: true
        ) {
            showApplyEditsTo.toggle()
        }
        .fixedSize()
        .disabled(workspace.selection == nil)
        .accessibilityIdentifier("lutty.styles.applyEditsTo")
        .popover(isPresented: $showApplyEditsTo, arrowEdge: popoverEdge) {
            ApplyEditsToPopover(workspace: workspace) {
                showApplyEditsTo = false
            }
        }
    }

    private var libraryDisplayDetail: String {
        let mode = tilePreviewMode.wrappedValue.title
        return workspace.canResetStyleLibraryFilters ? "\(mode) · Filtered" : mode
    }

    private func maskStyleDetail(for layer: StyleLayerDecision) -> String? {
        guard let key = layer.styleKey else { return "None" }
        return workspace.titleForStyleKey(key) ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
    }

    private var libraryDetail: String? {
        var parts: [String] = []
        let baseLooks = workspace.baseLookLayers
        if baseLooks.count == 1, let only = baseLooks.first {
            let pct = only.enabled ? StyleStackEditing.percent(only.strength) : "Hidden"
            parts.append("\(only.name) \(pct)")
        } else if baseLooks.count >= 2 {
            parts.append("\(baseLooks.count) looks stacked")
        }
        let importedCount = workspace.looks.count
        if importedCount > 0 {
            parts.append(importedCount == 1 ? "1 imported" : "\(importedCount) imported")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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

    private var tutorialStyle: Cube? {
        let stock: StockLook
        switch tutorials.expected {
        case .style(let wanted): stock = wanted
        case .stackLook(let wanted) where maskLayer == nil: stock = wanted
        default: return nil
        }
        return workspace.stockStyles.first { $0.stockLook == stock }
    }

    private var styleList: (styles: [Cube], repeated: Set<String>) {
        let visible = workspace.visibleStyleList
        guard let tutorialStyle else { return visible }
        let styles = [tutorialStyle] + visible.styles.filter { $0.id != tutorialStyle.id }
        return (styles, EditorLabels.repeatedTitles(styles.map(\.title)))
    }
}

// MARK: - 2. Adjustments (Level 1 — Whole Picture)

private struct StylesWholeImageAdjustmentsSectionView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject var settings: LuttySettings
    @Binding var starterTipDismissed: Bool
    let onMoveToBrush: () -> Void
    let onSaveCustomStyle: (UUID?, String, PictureAdjustments) -> Void

    var body: some View {
        LuttyDisclosure(
            "Adjustments",
            id: "styles.controls",
            systemImage: "slider.horizontal.3",
            detail: wholeImageAdjustmentsDetail,
            revealed: [.openMatchPicker, .selectMatchReference].contains(tutorials.expected)
                || Self.pictureTutorialTargets.contains(tutorials.expected) // PICTURE tutorials (round 2)
        ) {
            VStack(alignment: .leading, spacing: 6) {
                ShotPictureScopeHeader(workspace: workspace)
                HStack(spacing: 6) {
                    autoRow
                        .disabled(workspace.isEditingShotPicture)
                        .tutorialTarget(.autoAdjust) // PICTURE tutorials (round 2)
                    Spacer(minLength: 4)
                    MatchToReferenceButton(workspace: workspace)
                        .paletteTarget(.shotMatch)
                }
                if !workspace.isEditingShotPicture {
                    AdjustmentsPersonalAutoBar(workspace: workspace)
                }
                adjustmentsStatusSlot
                if !workspace.isEditingShotPicture { autoNotes }
            }

            if workspace.isEditingShotPicture {
                PictureAdjustmentControls(
                    adjustments: workspace.shotPictureAdjustmentsBinding,
                    onEditingChanged: workspace.shotPictureSliderEditing,
                    onAuto: nil,
                    autoNotes: [:],
                    paletteAnchors: true,
                    mode: .shotDelta,
                    headerTitle: workspace.activeShotPictureShot.map { "Shot \($0.index) Offsets" } ?? "Shot Offsets",
                    showsHeader: false,
                    showsHeaderReset: false,
                    onResetControl: { workspace.resetShotPictureControl($0, title: $1) },
                    onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .shotDelta) },
                    isVideo: workspace.isVideo
                )
                .disabled(workspace.selection == nil || !workspace.canEditActiveShotPicture)
            } else {
                PictureAdjustmentControls(
                    adjustments: $workspace.grade.picture,
                    onEditingChanged: workspace.sliderEditing,
                    onAuto: { workspace.runAutoStyleControls([$0]) },
                    autoNotes: currentAutoNotes,
                    paletteAnchors: true,
                    showsHeader: false,
                    onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: nil) },
                    onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .clip) },
                    isVideo: workspace.isVideo,
                    marksTutorialGroups: true // PICTURE tutorials (round 2)
                )
                .disabled(workspace.selection == nil)

                if workspace.canSaveWholePictureCustomStyle {
                    SaveCustomStyleFooterButton(
                        disabled: workspace.selection == nil,
                        action: {
                            onSaveCustomStyle(
                                nil,
                                workspace.baseLookLayers.last?.name ?? "Custom Style",
                                workspace.grade.picture.withoutVignette
                            )
                        }
                    )
                    .tutorialTarget(.saveCustomStyle) // PICTURE tutorials (round 2)
                }
            }
        }
        .accessory { adjustmentsActionsMenu }
        .resetAction(
            title: wholeImageAdjustmentsResetTitle,
            detail: "Resets Whole Picture adjustment sliders to neutral. ⌘Z restores them.",
            target: "neutral",
            disabled: !workspace.canResetActiveAdjustments
        ) {
            workspace.resetActiveAdjustments()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .adjustments,
            disabled: workspace.selection == nil || !hasAdjustmentsSectionEdits(workspace.grade),
            help: "Toggle Before/After for Adjustments.",
            tutorialTarget: .sectionCompare // PICTURE tutorials (round 2)
        ) {
            workspace.toggleSectionCompare(.adjustments)
            if workspace.activeSectionCompare == .adjustments {
                workspace.performStylesTutorialStep(.sectionCompare)
            }
        }
    }

    // PICTURE tutorials (round 2): steps whose controls sit in Adjustments, which opens for them.
    private static let pictureTutorialTargets: [TutorialTarget?] = [
        .autoAdjust, .adjustLight, .adjustColour, .sectionCompare, .saveCustomStyle,
    ]

    private var wholeImageAdjustmentsDetail: String? {
        if workspace.isEditingShotPicture {
            let shotLabel = workspace.activeShotPictureShot.map { "Shot \($0.index) offsets" } ?? "Shot offsets"
            let items = AdjustmentSummaryFormatter.summaryItems(for: workspace.shotPictureAdjustmentsBinding.wrappedValue, includeVignette: true)
            return items.isEmpty ? shotLabel : "\(shotLabel) · \(items.count) adjusted"
        }
        return workspace.headerSummary(for: .adjustments)
    }

    private var wholeImageAdjustmentsResetTitle: String {
        if workspace.isEditingShotPicture {
            return workspace.activeShotPictureShot.map { "Reset Shot \($0.index) Offsets" } ?? "Reset Shot Offsets"
        }
        return "Reset Adjustments (Whole Picture)"
    }

    private var sourceNormalisedPrefix: String? {
        guard let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off else { return nil }
        let exposure = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
        return "Source normalised (\(exposure) EV) —"
    }

    @ViewBuilder
    private var adjustmentsActionsMenu: some View {
        if !workspace.isEditingShotPicture {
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
                detail: moveAvailability.tooltip(whenEnabled: "Moves Whole Picture adjustments onto a brush mask.")
            ) {
                Button(moveAvailability.inlineLabel("Move Adjustments to Brush…")) {
                    onMoveToBrush()
                }
                .disabled(moveAvailability.isDisabled)
                .help(moveAvailability.menuHelpTag ?? "Transfer Whole Picture adjustments into a new local brush mask.")
            }
        }
    }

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
                    .optionTooltip("Adjust Shot Match", detail: "Opens Local Masks to adjust this file's Shot Match card.")
                }
            } else if let sourceNormalisedPrefix {
                HStack(spacing: 4) {
                    Text(sourceNormalisedPrefix)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Button("change in Input Profile") {
                        LuttySectionRegistry.open("styles.source")
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip("Normalise Source", detail: "Opens Input Profile to change or turn off Normalise Source.")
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
            LuttySplitButton(
                title: "Auto Adjust",
                systemImage: "wand.and.stars",
                tint: LuttyTheme.railAccent(for: .looks),
                detail: shotScope ? shotReason : "Sets Exposure, Warmth & Tint, Brilliance and tone from this picture using "
                    + "the \(settings.styleAutoMethod.title) method, leaving the values editable. ⌘Z restores them.",
                menuTitle: "Auto Adjust Options",
                menuDetail: shotScope ? shotReason : "Choose Auto Adjust method (\(settings.styleAutoMethod.title)) or run on a single control.",
                action: {
                    workspace.runAutoStyleControls(method: settings.styleAutoMethod)
                },
                menuContent: {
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
            )
            if workspace.styleAutoRunning {
                ProgressView().controlSize(.small).accessibilityLabel("Measuring")
            }
        }
        .disabled(workspace.selection == nil || workspace.styleAutoRunning)
    }

    @ViewBuilder
    private var autoNotes: some View {
        if let report = currentReport, !report.notes.isEmpty {
            let summaryLine = report.notes.prefix(3)
                .map { "\($0.control.title) \(Self.format($0))" }
                .joined(separator: " · ")
            LuttyDisclosure(
                summaryLine,
                id: "styles.autoNotes",
                detail: "Details",
                level: .group,
                defaultExpanded: false
            ) {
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
}

// MARK: - Level 2 Adjustments on Mask (Hybrid Style + Adjustments)

private struct StylesMaskAdjustmentsSectionView: View {
    @ObservedObject var workspace: Workspace
    let layer: StyleLayerDecision
    let onSaveCustomStyle: (UUID?, String, PictureAdjustments) -> Void

    var body: some View {
        let items = layer.adjustments.map { AdjustmentSummaryFormatter.summaryItems(for: $0, includeVignette: false) } ?? []
        let detail: String? = items.isEmpty ? nil : (items.count == 1 ? "1 adjusted" : "\(items.count) adjusted")

        LuttyDisclosure(
            "Adjustments on Mask",
            id: "styles.controls",
            systemImage: "slider.horizontal.3",
            detail: detail
        ) {
            PictureAdjustmentControls(
                adjustments: workspace.activeAdjustmentLayerBinding,
                onEditingChanged: workspace.sliderEditing,
                onAuto: nil,
                autoNotes: [:],
                paletteAnchors: true,
                mode: .adjustmentLayer,
                headerTitle: layer.name,
                resetTitle: "Reset \(layer.name)",
                showsHeader: false,
                showsHeaderReset: false,
                onResetAll: { workspace.resetAdjustmentLayer(layer.id) },
                onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: layer.id) },
                onResetGroup: { workspace.resetPictureAdjustmentGroup($0, mode: .adjustmentLayer, layerID: layer.id) },
                rendersScene: workspace.grade.rendersScene,
                isVideo: workspace.isVideo
            )
            .disabled(workspace.selection == nil)

            if layer.hasActiveContent {
                SaveCustomStyleFooterButton(
                    disabled: workspace.selection == nil,
                    action: {
                        onSaveCustomStyle(layer.id, layer.name, layer.adjustments ?? PictureAdjustments())
                    }
                )
            }
        }
        .resetAction(
            title: "Reset \(layer.name) Adjustments",
            detail: "Resets this mask's adjustment sliders to neutral while keeping its style and mask. ⌘Z restores them.",
            target: "neutral",
            disabled: !layer.hasEffectiveAdjustments
        ) {
            workspace.resetAdjustmentLayer(layer.id)
        }
    }
}

private struct SaveCustomStyleFooterButton: View {
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        LuttyIconButton(
            title: "Save as Custom Style…",
            systemImage: "square.and.arrow.down.on.square",
            detail: "Saves these slider values to Style Library › Custom so you can reuse them on other files.",
            showsTitle: true,
            action: action
        )
        .disabled(disabled)
    }
}

// MARK: - 4. Input Profile

private struct StylesSourceSectionView: View {
    @ObservedObject var workspace: Workspace
    let inputProfileFocused: FocusState<Bool>.Binding

    var body: some View { workspace.ignoringSliderTicks { section } }

    private var section: some View {
        LuttyDisclosure(
            "Input Profile",
            id: "styles.source",
            systemImage: "gearshape.2",
            detail: sourceDetail
        ) {
            if workspace.isRawStill {
                LuttyPicker(
                    "RAW Rendering",
                    selection: $workspace.grade.input,
                    choices: [.init(.display, "Camera"), .init(.cameraRaw, "Lutty (scene light)")]
                )
                .optionTooltip(
                    "RAW Rendering",
                    detail: "Camera keeps macOS's RAW rendering. Lutty (scene light) develops linear light and renders it with Lutty's scene curve, so Light adjustments act on scene light."
                )
                if workspace.grade.input == .cameraRaw {
                    LuttyPicker(
                        "Base Contrast",
                        selection: $workspace.grade.rendering,
                        choices: LogRendering.allCases.map { .init($0, $0.title) }
                    )
                    .optionTooltip("Base Contrast", detail: workspace.grade.rendering.detail)
                }
            }
            if workspace.isVideo {
                LuttyPicker(
                    "Input Profile",
                    selection: $workspace.grade.input,
                    choices: InputProfile.videoProfiles.map { .init($0, $0.title) }
                )
                .focused(inputProfileFocused)
                .id("lutty.styles.source.inputProfile")
                .optionTooltip(
                    "Input Profile",
                    detail: "Tells Lutty how the file was recorded. Display means it needs no conversion."
                )
                if workspace.grade.input.isLog {
                    LuttyPicker(
                        "Conversion",
                        selection: Binding(
                            get: { workspace.grade.technicalLook?.id },
                            set: { id in workspace.grade.technicalLook = workspace.looks.first { $0.id == id } }
                        ),
                        choices: [.init(nil, "Built-in")] +
                            workspace.looks.filter(\.canBeTechnical).map { .init($0.id, $0.title) }
                    )
                    .optionTooltip(
                        "Conversion",
                        detail: "Chooses the LUT that converts camera log for display. Built-in uses Lutty's scene rendering."
                    )
                    if workspace.grade.rendersScene {
                        LuttyPicker(
                            "Base Contrast",
                            selection: $workspace.grade.rendering,
                            choices: LogRendering.allCases.map { .init($0, $0.title) }
                        )
                        .optionTooltip("Base Contrast", detail: workspace.grade.rendering.detail)
                    }
                }
            }
            LuttyPicker(
                "Normalise Source",
                selection: Binding(
                    get: { workspace.grade.autoMode },
                    set: { workspace.setSourceAutoMode($0) }
                ),
                choices: AutoMode.allCases.map { .init($0, Self.normaliseSourceTitle($0)) }
            )
            .optionTooltip(
                "Normalise Source",
                detail: "Normalises source exposure and white balance before Adjustments without moving any slider. Auto Adjust sets editable sliders instead."
            )
            .paletteTarget(.sourceAuto)
            if workspace.currentFolder != nil {
                LuttyIconButton(
                    title: "Use Settings for New Files",
                    systemImage: "folder.badge.gearshape",
                    detail: "Uses these source settings as the default for new files added to this folder.",
                    showsTitle: true,
                    action: workspace.saveFolderDefaults
                )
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
        .resetAction(
            title: "Reset Input Profile Settings",
            detail: "Restores the default Input Profile, Base Contrast and Normalise Source. Does not touch Recipes. ⌘Z restores them.",
            target: "defaults",
            disabled: !workspace.canResetSourceSettings
        ) {
            workspace.resetSourceSettings()
        }
        .compareAction(
            active: workspace.activeSectionCompare == .inputProfile,
            disabled: !workspace.canResetSourceSettings,
            help: "Toggle Before/After for Input Profile and source normalisation."
        ) {
            workspace.toggleSectionCompare(.inputProfile)
        }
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

    private static func normaliseSourceTitle(_ mode: AutoMode) -> String {
        switch mode {
        case .folderDefault: "Folder Default"
        case .auto: "Exposure & White Balance"
        case .color: "Colour Only"
        case .tone: "Tone Only"
        case .off: "Off"
        }
    }
}

/// Library tile for a saved `CustomAdjustmentStyle`: renders live current-frame preview thumbnail + compact badge
/// (`LUT + Adj`, `LUT`, or `Adj`), supports `⌥`-click & `Apply to Selected files (n)`, single-click apply, and double-click stack (Plan 115 §2.1).
private struct CustomStyleTile: View {
    let style: CustomAdjustmentStyle
    @ObservedObject var workspace: Workspace
    var photo: StyleThumbnailRenderer.Photo?
    let onRename: () -> Void
    @StateObject private var state = TileState()

    @MainActor
    private final class TileState: ObservableObject {
        @Published var preview: CGImage?
        @Published var fallbackPreview: CGImage?
    }

    private struct ThumbnailKey: Equatable {
        let styleID: UUID
        let updatedAt: TimeInterval
        let generation: Int
        let revision: Int?
        let input: InputProfile?
        let rendering: LogRendering?
        let technicalLookID: UUID?
        let pausedForPlayback: Bool
    }

    private var hasAdjustments: Bool {
        if style.adjustments.withoutVignette != PictureAdjustments() { return true }
        return style.baseLayers?.contains(where: { $0.hasEffectiveAdjustments }) == true
    }

    private var compactBadge: String {
        switch (style.hasStyleOrTexture, hasAdjustments) {
        case (true, true): "LUT + Adj"
        case (true, false): "LUT"
        case (false, _): "Adj"
        }
    }

    private var badgeSymbol: String {
        style.hasStyleOrTexture ? "camera.filters" : "slider.horizontal.3"
    }

    var body: some View {
        let summary = AdjustmentSummaryFormatter.summaryItems(for: style.adjustments, includeVignette: false)
        let counts = workspace.fileScopeCounts
        let hasOtherSelected = workspace.selectedTargets.contains { $0 != workspace.selection }
        let applySelectedTitle = "Apply to \(FileScopeLabel.selectedFiles(counts.selected))"
        let applySelectedAvailability = ActionAvailability.when(
            hasOtherSelected,
            item: applySelectedTitle,
            requirement: "select another file; this one is the source"
        )
        let thumbnailKey = ThumbnailKey(
            styleID: style.id,
            updatedAt: style.updatedAt.timeIntervalSinceReferenceDate,
            generation: workspace.styleThumbnailGeneration,
            revision: workspace.playing ? nil : photo?.revision,
            input: workspace.playing ? nil : photo?.input,
            rendering: workspace.playing ? nil : photo?.rendering,
            technicalLookID: workspace.playing ? nil : photo?.technicalLook?.id,
            pausedForPlayback: workspace.playing
        )

        CustomStyleTileCard(
            name: style.name,
            preview: state.preview ?? state.fallbackPreview,
            badgeSymbol: badgeSymbol,
            compactBadge: compactBadge,
            isDisabled: workspace.selection == nil
        )
        .contentShape(Rectangle())
        .overlay {
            if workspace.selection != nil {
                StyleTilePointer(
                    single: { modifiers in useOnly(modifiers: modifiers) },
                    double: {
                        if workspace.drilledLocalMaskLayer != nil {
                            workspace.applyCustomAdjustmentStyle(style, mode: .only)
                        } else {
                            workspace.applyCustomAdjustmentStyle(style, mode: .stack)
                        }
                    }
                )
                .accessibilityHidden(true)
            }
        }
        .contextMenu {
            CustomStyleTileContextMenu(
                workspace: workspace,
                style: style,
                applySelectedTitle: applySelectedTitle,
                applySelectedAvailability: applySelectedAvailability,
                onRename: onRename
            )
        }
        .task(id: thumbnailKey, priority: .utility) {
            guard !workspace.playing else { return }
            let generation = workspace.styleThumbnailGeneration
            let fallback = await workspace.styleThumbnails.image(for: nil, generation: generation, photo: nil)
            if state.preview == nil {
                state.fallbackPreview = fallback
            }
            let styles = workspace.importedLayerStyles
            let rendered = await CustomStyleThumbnailRenderer.shared.image(
                for: style,
                generation: generation,
                photo: photo,
                fallbackBase: fallback,
                availableStyles: styles
            )
            guard !Task.isCancelled, generation == workspace.styleThumbnailGeneration else { return }
            state.preview = rendered
        }
        .optionTooltip(
            style.name,
            detail: "\(compactBadge) custom style."
                + (summary.isEmpty ? "" : " " + summary.joined(separator: ", ") + ".")
                + (workspace.brushEditing
                    ? "\nFinish painting (Done or Esc) to apply styles."
                    : "\nClick to apply; double-click to stack on the base look; ⌥-click applies to selected files.")
        )
        .focusable(workspace.selection != nil)
        .onKeyPress(keys: [.return, .space]) { event in
            guard workspace.selection != nil, event.phase == .down else { return .ignored }
            useOnly(modifiers: [])
            return .handled
        }
        .accessibilityRepresentation {
            Button(style.name) {
                useOnly(modifiers: [])
            }
            .accessibilityValue("Custom style, \(compactBadge)")
            .accessibilityActions {
                if workspace.selection != nil {
                    Button("Stack on Base Look") { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                    Button("Brush In") { workspace.applyCustomAdjustmentStyle(style, mode: .brush) }
                    Button("Apply, Then Brush Out") { workspace.applyCustomAdjustmentStyle(style, mode: .brushOut) }
                }
                Button("Rename…", action: onRename)
                Button("Delete") { workspace.deleteCustomAdjustmentStyle(style.id) }
            }
        }
    }

    private func useOnly(modifiers: NSEvent.ModifierFlags) {
        guard workspace.selection != nil else { return }
        if workspace.brushEditing {
            workspace.notifyBrushTileBlocked()
            return
        }
        workspace.applyCustomAdjustmentStyle(style, mode: .only)
        if modifiers.contains(.option), workspace.drilledLocalMaskLayer == nil {
            workspace.applyCustomStyle(style, to: workspace.selectedTargets)
        }
    }
}

private struct CustomStyleTileCard: View {
    let name: String
    let preview: CGImage?
    let badgeSymbol: String
    let compactBadge: String
    let isDisabled: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 1) {
                Text(name)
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

            GeometryReader { bounds in
                if let preview {
                    Image(decorative: preview, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: bounds.size.width, height: bounds.size.height)
                        .clipped()
                } else {
                    LuttyTheme.raised
                }
            }
            .frame(height: 44)
            .overlay(alignment: .bottom) {
                HStack(spacing: 0) {
                    Image(systemName: badgeSymbol)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .frame(width: 17, height: 16)
                        .background(.black.opacity(0.82), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                    Spacer(minLength: 2)
                    Text(compactBadge)
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 4)
                        .frame(height: 16)
                        .background(.black.opacity(0.84), in: .rect(cornerRadius: LuttyTheme.badgeCornerRadius))
                }
                .foregroundStyle(.white)
                .padding(3)
            }
        }
        .clipShape(.rect(cornerRadius: LuttyTheme.badgeCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                .strokeBorder(.white.opacity(0.22), lineWidth: 1)
        }
        .opacity(isDisabled ? LuttyTheme.disabledOpacity : 1)
    }
}

private struct CustomStyleTileContextMenu: View {
    @ObservedObject var workspace: Workspace
    let style: CustomAdjustmentStyle
    let applySelectedTitle: String
    let applySelectedAvailability: ActionAvailability
    let onRename: () -> Void

    var body: some View {
        if let drilled = workspace.drilledLocalMaskLayer {
            Button("Apply \(style.name) to \(drilled.name)") {
                workspace.applyCustomAdjustmentStyle(style, mode: .only)
            }
            .disabled(workspace.selection == nil)
        } else {
            Button("Use Only \(style.name)") { workspace.applyCustomAdjustmentStyle(style, mode: .only) }
                .disabled(workspace.selection == nil)
            Button("Stack on Base Look") { workspace.applyCustomAdjustmentStyle(style, mode: .stack) }
                .disabled(workspace.selection == nil)
            Button("Brush In \(style.name)") { workspace.applyCustomAdjustmentStyle(style, mode: .brush) }
                .disabled(workspace.selection == nil)
            Button("Apply \(style.name), Then Brush Out") { workspace.applyCustomAdjustmentStyle(style, mode: .brushOut) }
                .disabled(workspace.selection == nil)
            Divider()
            Button(applySelectedAvailability.inlineLabel(applySelectedTitle)) {
                workspace.endBrushing()
                workspace.applyCustomAdjustmentStyle(style, mode: .only)
                workspace.applyCustomStyle(style, to: workspace.selectedTargets)
            }
            .disabled(applySelectedAvailability.isDisabled)
            .help(applySelectedAvailability.menuHelpTag ?? "Apply “\(style.name)” to this file and the selected files, keeping their Local Masks and Normalise Source settings.")
        }
        Divider()
        Button("Rename…", action: onRename)
        Button("Delete", role: .destructive) { workspace.deleteCustomAdjustmentStyle(style.id) }
    }
}
