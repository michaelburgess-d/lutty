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
        @Published var addMaskInitialTab: AddMaskChooserTab = .list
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
            if workspace.drilledLocalMaskLayer == nil {
                EditingScopeLine(workspace: workspace, hasStyles: true)
            }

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
                    onRenameCustomStyle: { modals.activeSheet = .renameCustomStyle($0) }
                )
                StylesWholeImageAdjustmentsSectionView(
                    workspace: workspace,
                    tutorials: tutorials,
                    settings: settings,
                    starterTipDismissed: $starterTipDismissed,
                    showApplyEditsTo: $modals.showApplyEditsTo,
                    onMoveToBrush: { modals.activeSheet = .moveToBrush },
                    onSaveCustomStyle: { layerID, defaultName, adjustments in
                        modals.activeSheet = .saveCustomStyle(
                            layerID: layerID,
                            defaultName: defaultName,
                            adjustments: adjustments
                        )
                    }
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
        // The edit comes first: people make a mask to change what is inside it.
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
            onRenameCustomStyle: { modals.activeSheet = .renameCustomStyle($0) }
        )
    }

    private func sourceProblemBanner(_ problem: SourceInputProblem) -> some View {
        LuttyBanner(
            severity: .error,
            message: problem.bannerMessage,
            systemImage: "exclamationmark.triangle.fill",
            actionTitle: "Fix in Input Profile",
            action: {
                LuttySectionRegistry.open("styles.source")
                DispatchQueue.main.async { inputProfileFocused = true }
            },
            dismissal: .whileTrue("Clears when the input profile matches the file.")
        )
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
            // Add Mask › Subject already chose the subject, so this step is done.
            if expected == .maskSubject,
               workspace.localMaskLayers.contains(where: { $0.mask == .smart && $0.smartMask?.kind == .subject }) {
                workspace.tutorials.perform(.maskSubject)
                return
            }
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
                LuttySectionRegistry.open("styles.mask.controls")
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
        case .adjustMatchStrength:
            LuttySectionRegistry.open("styles.controls")
        case .style, .stackLook:
            if workspace.styleCollection != nil {
                workspace.styleCollection = nil
            }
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
    let onRenameCustomStyle: (CustomAdjustmentStyle) -> Void
    @AppStorage("LuttyStyleLibraryShowsAll") private var showsAll = false

    /// Tiles on show before Show All: two rows of three, so Adjustments stays in view below.
    private static let collapsedCount = 6

    private var sectionID: String { maskLayer == nil ? "styles.library" : "styles.mask.style" }

    private enum LibraryTile: Identifiable {
        case original
        case custom(CustomAdjustmentStyle)
        case look(Cube)
        case unsupported(URL)

        var id: String {
            switch self {
            case .original: "original"
            case .custom(let style): "custom." + style.id.uuidString
            case .look(let look): "look." + look.id.uuidString
            case .unsupported(let url): "unsupported." + url.path
            }
        }
    }

    private func tiles(_ list: [Cube]) -> [LibraryTile] {
        let customs = workspace.visibleCustomStyles.map(LibraryTile.custom)
        guard workspace.styleCollection != .custom else { return customs }
        var tiles: [LibraryTile] = [.original]
        tiles += customs
        tiles += list.map(LibraryTile.look)
        tiles += workspace.unsupportedStyles.keys.sorted { $0.path < $1.path }.map(LibraryTile.unsupported)
        return tiles
    }

    /// A search shows every match, and a tutorial shows the tile it points at.
    private var needsEveryTile: Bool {
        !workspace.styleSearch.isEmpty || tutorialStyle != nil || tutorials.expected == .applyCustomStyle
    }

    var body: some View {
        Group {
            if let maskLayer {
                LuttyDisclosure(
                    "Style",
                    id: "styles.mask.style",
                    systemImage: "camera.filters",
                    detail: maskStyleDetail(for: maskLayer),
                    revealed: tutorialStyle != nil
                ) {
                    libraryContent
                }
            } else {
                LuttyDisclosure(
                    "Style Library",
                    id: "styles.library",
                    systemImage: "camera.filters",
                    detail: libraryDetail,
                    revealed: tutorialStyle != nil || tutorials.expected == .lookStrength
                        || tutorials.expected == .applyCustomStyle // PICTURE tutorials (round 2)
                ) {
                    libraryContent
                }
                .compareAction(
                    active: workspace.activeSectionCompare == .stylesLibrary,
                    disabled: !hasBaseLooks,
                    help: "Toggle Before/After for Style Library looks."
                ) {
                    workspace.toggleSectionCompare(.stylesLibrary)
                }
            }
        }
        .id("lutty.styles.library.header")
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .stylesInspector else { return }
            if settings.isSectionExpanded(sectionID, default: LuttySectionRegistry.defaultExpanded)
                || tutorialStyle != nil {
                workspace.searchFocusRequest = nil
                DispatchQueue.main.async { searchFocused.wrappedValue = true }
            } else {
                LuttySectionRegistry.open(sectionID)
            }
        }
    }

    private var hasBaseLooks: Bool {
        workspace.selection != nil
            && (workspace.ignoringSliderTicks { workspace.grade.look != nil }
                || workspace.baseLookLayers.contains { $0.enabled && $0.hasActiveContent })
    }

    @ViewBuilder
    private var libraryContent: some View {
        // First, so "nice, but too strong" has its answer in view.
        if maskLayer == nil {
            LookBaseStackView(workspace: workspace)
        }

        HStack(spacing: 6) {
            LuttySearchField("Search styles", text: $workspace.styleSearch, focusBinding: searchFocused)
                .frame(minWidth: 72)
                .optionTooltip("Search Styles", detail: "Filters styles by name.", action: .focusSearch)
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
                .accessibilityIdentifier("lutty.styles.import")
            }
        }

        LuttyFlowLayout(spacing: 4, rowSpacing: 4) {
            collectionChip(nil, title: "All")
            ForEach(StyleCollection.allCases, id: \.self) { collectionChip($0, title: $0.rawValue) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Collection")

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
        let list = styleList
        let allTiles = tiles(list.styles)
        let everyTile = showsAll || needsEveryTile
        // PICTURE tutorials (round 2): the newest custom style carries the `apply-custom-style` marker.
        let newestCustomStyleID = maskLayer == nil
            ? workspace.visibleCustomStyles.max { $0.updatedAt < $1.updatedAt }?.id
            : nil
        LazyVGrid(columns: StyleTile.libraryColumns, alignment: .leading, spacing: 8) {
            ForEach(everyTile ? allTiles : Array(allTiles.prefix(Self.collapsedCount))) { tile in
                libraryTile(tile, photo: tilePhoto, repeated: list.repeated, newestCustomStyleID: newestCustomStyleID)
            }
        }

        if allTiles.count > Self.collapsedCount && !needsEveryTile {
            Button(showsAll ? "Show Fewer" : "Show All \(allTiles.count)") {
                luttyWithAnimation(.easeOut(duration: 0.18)) { showsAll.toggle() }
            }
            .font(LuttyTheme.secondaryFont.weight(.medium))
            .buttonStyle(LuttyButtonStyle(compact: true))
            .accessibilityIdentifier("lutty.styles.library.showAll")
            .optionTooltip(showsAll ? "Show Fewer Styles" : "Show All Styles",
                           detail: showsAll ? "Goes back to the first two rows." : "Shows every style in this collection.")
        }

        if let maskLayer, maskLayer.styleKey != nil || maskLayer.texture != nil {
            // Level 2: Texture (Glow / Halation / Film Grain) for this mask, supporting hybrid masks too.
            StyleLayerTextureDisclosure(
                layer: maskLayer,
                layers: workspace.displayedStyleLayers,
                onEditingChanged: workspace.sliderEditing,
                onResetTexture: { workspace.resetStyleLayerTexture(maskLayer.id) }
            )
            .disabled(workspace.selection == nil)
        }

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
            .optionTooltip("Clear Search & Collection", detail: "Clears the search box and shows every collection.")
        }
    }

    private func collectionChip(_ collection: StyleCollection?, title: String) -> some View {
        LuttyChip(title, detail: collectionTooltip(collection), isSelected: workspace.styleCollection == collection) {
            workspace.styleCollection = collection
        }
        .accessibilityAddTraits(workspace.styleCollection == collection ? .isSelected : [])
    }

    @ViewBuilder
    private func libraryTile(_ tile: LibraryTile, photo: StyleThumbnailRenderer.Photo?, repeated: Set<String>,
                             newestCustomStyleID: UUID?) -> some View {
        switch tile {
        case .original:
            StyleTile(title: maskLayer == nil ? "Original" : "None", look: nil, workspace: workspace, photo: photo)
        case .custom(let style):
            StyleTile(custom: style, workspace: workspace, photo: photo) { onRenameCustomStyle(style) }
                .tutorialTarget(style.id == newestCustomStyleID ? .applyCustomStyle : nil)
        case .look(let look):
            StyleTile(title: look.title, look: look, workspace: workspace, photo: photo,
                      qualifier: workspace.styleKindQualifier(look, repeated: repeated))
        case .unsupported(let url):
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(LuttyTheme.warning)
                .frame(maxWidth: .infinity, minHeight: 72)
                .optionTooltip(url.lastPathComponent, detail: workspace.unsupportedStyles[url] ?? "Unsupported style.")
                .accessibilityLabel("Unsupported style \(url.lastPathComponent)")
        }
    }

    private func maskStyleDetail(for layer: StyleLayerDecision) -> String? {
        guard let key = layer.styleKey else { return "None" }
        return workspace.titleForStyleKey(key) ?? URL(fileURLWithPath: key).deletingPathExtension().lastPathComponent
    }

    /// One fact, so the header has room for it: the style in use, or how many you imported.
    private var libraryDetail: String? {
        let baseLooks = workspace.baseLookLayers
        if baseLooks.count >= 2 { return "\(baseLooks.count) looks stacked" }
        if let only = baseLooks.first {
            return "\(only.name) \(only.enabled ? StyleStackEditing.percent(only.strength) : "Hidden")"
        }
        let imported = workspace.looks.count
        return imported > 0 ? "\(imported) imported" : nil
    }

    private func collectionTooltip(_ collection: StyleCollection?) -> String {
        switch collection {
        case nil: "Shows every style: built-in, imported and saved."
        case .photo: "Styles based on still photography and film stocks."
        case .artistic: "Bold colour and monochrome styles."
        case .cinematic: "Styles with film-like contrast and toning."
        case .custom: "Styles you saved from Adjustments."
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
    @Binding var showApplyEditsTo: Bool
    let onMoveToBrush: () -> Void
    let onSaveCustomStyle: (UUID?, String, PictureAdjustments) -> Void
    @Environment(\.inspectorPopoverEdge) private var popoverEdge

    var body: some View {
        LuttyDisclosure(
            "Adjustments",
            id: "styles.controls",
            systemImage: "slider.horizontal.3",
            detail: wholeImageAdjustmentsDetail,
            revealed: [.openMatchPicker, .selectMatchReference, .adjustMatchStrength].contains(tutorials.expected)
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
                .paletteTarget(.personalAuto)
                if !workspace.isEditingShotPicture {
                    AdjustmentsPersonalAutoBar(workspace: workspace)
                }
                adjustmentsStatusSlot
                MatchLayerCard(workspace: workspace)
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
                    marksTutorialGroups: true, // PICTURE tutorials (round 2)
                    colourTarget: (workspace, nil)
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
            disabled: workspace.selection == nil || !EditState.hasAdjustmentsEdits(workspace.grade),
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
        return workspace.headerSummary(for: .adjustments, maxLength: 20)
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

    private var adjustmentsActionsMenu: some View {
        let moveAvailability = ActionAvailability.when(
            workspace.selection != nil && workspace.adjustmentBrushTransferPlan.canMoveAny,
            item: "Move Adjustments to Brush…",
            requirement: workspace.selection == nil
                ? "open or select a file first"
                : "move an eligible adjustment slider first"
        )
        return LuttyIconMenu(
            title: "More",
            systemImage: "ellipsis",
            detail: "Apply this file's edits to other files, or move these sliders onto a brush mask.",
            disabledReason: workspace.selection == nil ? "Open a photo or video first." : nil
        ) {
            Button("Apply Edits to…") {
                // After the menu closes, so the popover isn't dismissed with it.
                DispatchQueue.main.async { showApplyEditsTo = true }
            }
            if !workspace.isEditingShotPicture {
                Button(moveAvailability.inlineLabel("Move Adjustments to Brush…")) {
                    onMoveToBrush()
                }
                .disabled(moveAvailability.isDisabled)
            }
        }
        .accessibilityIdentifier("lutty.styles.applyEditsTo")
        .popover(isPresented: $showApplyEditsTo, arrowEdge: popoverEdge) {
            ApplyEditsToPopover(workspace: workspace) {
                showApplyEditsTo = false
            }
        }
    }

    @ViewBuilder
    private var adjustmentsStatusSlot: some View {
        let matchState = workspace.shotMatchState
        let cardVisible = workspace.activeShotMatch != nil
            && (settings.isSectionExpanded("styles.layers.match", default: LuttySectionRegistry.defaultExpanded)
                || tutorials.expected == .adjustMatchStrength)
        let hasActiveMatchNote = (!cardVisible && matchState.phase == .matchingSingle && matchState.showSpinner)
            || (!cardVisible && matchState.singleErrorMessage != nil)
            || (matchState.phase == .idle && (matchState.singleLastSummary?.contains("cancelled") ?? false))

        if hasActiveMatchNote {
            ShotMatchStatusNotes(workspace: workspace)
        } else if !workspace.isEditingShotPicture {
            if let sourceNormalisedPrefix {
                HStack(spacing: 4) {
                    Text(sourceNormalisedPrefix)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Button("change in Input Profile") {
                        LuttySectionRegistry.open("styles.source")
                        LuttySectionRegistry.open("styles.source.advanced")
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
            Text("Try Auto Adjust, then Exposure.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            LuttyCloseButton(label: "Dismiss Tip", detail: "Hides this tip.") {
                starterTipDismissed = true
            }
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
                systemImage: "slider.horizontal.below.sun.max",
                tint: LuttyTheme.railAccent(for: .looks),
                detail: shotScope ? shotReason : "Sets the light and colour sliders below from this picture, using the "
                    + "\(settings.styleAutoMethod.title) method. Change any of them afterwards. Enhance does this along with its "
                    + "other fixes, so you only need one of them. ⌘Z restores the sliders.",
                menuTitle: "Auto Adjust Options",
                menuDetail: shotScope ? shotReason : "Choose how strong Auto Adjust is, run it on one control, or have it remember your tweaks.",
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
                    PersonalAutoMenuItems(workspace: workspace)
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
            "Adjustments",
            id: "styles.mask.controls",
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
                isVideo: workspace.isVideo,
                colourTarget: (workspace, layer.id)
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
                    choices: [.init(.display, "Camera"), .init(.cameraRaw, "Lutty")]
                )
                .optionTooltip(
                    "RAW Rendering",
                    detail: "Camera looks like the picture in other Mac apps. Lutty keeps more detail in bright and dark areas."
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
                        detail: "Chooses how flat camera footage becomes a normal picture: Lutty's own conversion, or a LUT you imported."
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
            LuttyDisclosure(
                "Advanced",
                id: "styles.source.advanced",
                detail: "Normalise: \(Self.normaliseSourceTitle(workspace.grade.autoMode))",
                level: .group
            ) {
                advancedControls
            }
            .paletteTarget(.sourceAuto)
        }
        .detailTooltip(sourceDetailInFull)
        .resetAction(
            title: "Reset Input Profile",
            detail: "Goes back to how this folder opens its files: Input Profile, Base Contrast and Normalise Source. ⌘Z restores them.",
            target: "the defaults",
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

    @ViewBuilder
    private var advancedControls: some View {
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
            detail: "Evens out exposure and white balance before Adjustments, without moving a slider. Use it for clips that should start alike. Auto Adjust moves the sliders instead."
        )
        if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off {
            let wbDetail = "White balance gains: " + adjustment.whiteBalanceGains.map {
                $0.formatted(.number.precision(.fractionLength(2)))
            }.joined(separator: " / ")
            Text("Source normalised (\(Self.stops(adjustment)))")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .optionTooltip("Source Normalised", detail: wbDetail)
        }
        if workspace.personalAutoIsOn, let bias = workspace.grade.autoBias, !bias.isEmpty {
            LuttyChip(
                "+ my tweaks",
                icon: "person.crop.circle.badge.checkmark",
                detail: "\(PersonalAutoText.summary(bias))\nClick to turn off remembered tweaks on this file. ⌘Z brings them back.",
                isSelected: true,
                action: workspace.clearItemPersonalAuto
            )
            .accessibilityLabel("Normalise Source plus remembered tweaks")
            .accessibilityValue(PersonalAutoText.summary(bias))
        }
        if workspace.currentFolder != nil {
            LuttyIconButton(
                title: "Use Settings for New Files",
                systemImage: "folder.badge.gearshape",
                detail: "Uses these Input Profile settings for new files added to this folder.",
                showsTitle: true,
                action: workspace.saveFolderDefaults
            )
        }
    }

    private static func stops(_ adjustment: AutoAdjustment) -> String {
        adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1))) + " EV"
    }

    /// One fact, so it fits beside the title in the narrowest inspector: a likely wrong input, else that the source is
    /// normalised, else the input in use. The section's own controls show the rest.
    private var sourceDetail: String {
        if let problem = workspace.sourceInputProblem { return "Looks like \(problem.shortName)" }
        if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off { return "Normalised" }
        if workspace.isRawStill { return workspace.grade.input == .cameraRaw ? "Lutty RAW" : "Camera RAW" }
        guard workspace.isVideo else { return "Display" }
        // "S-Log3 / S-Gamut3.Cine" names the colour space too; the part before it is enough here.
        let title = workspace.grade.input.title
        return title.components(separatedBy: " / ").first ?? title
    }

    /// The same fact in full, for the tooltip of the shortened one.
    private var sourceDetailInFull: String {
        if let problem = workspace.sourceInputProblem { return problem.bannerMessage }
        if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off {
            return "Exposure and white balance are evened out before Adjustments."
        }
        return workspace.isVideo && !workspace.isRawStill ? workspace.grade.input.title : sourceDetail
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
