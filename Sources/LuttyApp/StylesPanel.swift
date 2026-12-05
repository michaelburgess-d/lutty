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
        // Style Layers comes first and stays short: its rows, then the selected layer's settings only when opened
        // or while painting. The stack, its order and any brush layer stay in view at 1280x820 and in compact
        // windows while adjustments are edited or a layer is painted.
        // Painting holds it open without changing what it returns to.
        LuttyDisclosure("Style Layers", id: "styles.layers", systemImage: "square.3.layers.3d",
                        revealed: workspace.styleBrush.enabled || tutorials.expected == .adjustMatchStrength) {
            MatchLayerCard(workspace: workspace)
            // The displayed list includes a legacy or dropped look as its bottom row; see `displayedStyleLayers`.
            StyleLayerControls(layers: workspace.displayedStyleLayers, selectedID: $workspace.selectedStyleLayer,
                               brush: $workspace.styleBrush, choices: workspace.styleLayerChoices,
                               onEditingChanged: workspace.sliderEditing,
                               onBrushIn: { workspace.brushInStyle(key: $0.id, title: $0.title) },
                               onNewAdjustmentBrush: { workspace.newAdjustmentBrush() },
                               onMoveAdjustments: workspace.adjustmentBrushTransferPlan.canMoveAny
                                   ? { modals.activeSheet = .moveToBrush } : nil,
                               onSaveCustomStyle: { layer in
                                   modals.activeSheet = .saveCustomStyle(
                                       layerID: layer.id,
                                       defaultName: layer.name,
                                       adjustments: layer.adjustments ?? PictureAdjustments()
                                   )
                               },
                               onFillMask: { workspace.fillStyleLayerMask($0) },
                               rowMenu: { layer in
                                   AnyView(StyleLayerMenu(workspace: workspace, layer: layer, onSaveCustomStyle: { target in
                                       modals.activeSheet = .saveCustomStyle(
                                           layerID: target.id,
                                           defaultName: target.name,
                                           adjustments: target.adjustments ?? PictureAdjustments()
                                       )
                                   }))
                               },
                               smartMasks: workspace.smartMaskRowContext)
                .disabled(workspace.selection == nil)
        }
        .paletteTarget(.styleLayers)
        .onChange(of: workspace.selectedStyleLayer) { _, _ in
            if workspace.isEditingAdjustmentLayer {
                LuttySectionRegistry.open("styles.controls")
            }
        }

        LuttyDisclosure("Style Controls", id: "styles.controls", systemImage: "slider.horizontal.3",
                        revealed: [.openMatchPicker, .selectMatchReference].contains(tutorials.expected)) {
            if let layer = workspace.selectedAdjustmentLayer {
                HStack(spacing: 6) {
                    Label("Adjustment Layer", systemImage: layer.mask.usesBrush ? "paintbrush.pointed.fill" : "slider.horizontal.3")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Save as Custom Style…",
                        systemImage: "square.and.arrow.down.on.square",
                        detail: "Save this layer’s adjustment values and RGB ranges into Style Library.",
                        showsTitle: true
                    ) {
                        modals.activeSheet = .saveCustomStyle(
                            layerID: layer.id,
                            defaultName: layer.name,
                            adjustments: layer.adjustments ?? PictureAdjustments()
                        )
                    }
                    .disabled(workspace.selection == nil || !layer.hasEffectiveAdjustments)
                }
                PictureAdjustmentControls(adjustments: workspace.activeAdjustmentLayerBinding,
                                          onEditingChanged: workspace.sliderEditing,
                                          onAuto: nil, autoNotes: [:], paletteAnchors: true,
                                          mode: .adjustmentLayer,
                                          headerTitle: layer.name,
                                          resetTitle: "Reset \(layer.name)",
                                          showsHeaderReset: true,
                                          onResetAll: { workspace.resetAdjustmentLayer(layer.id) },
                                          onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: layer.id) },
                                          rendersScene: workspace.grade.rendersScene)
                    .disabled(workspace.selection == nil)
            } else {
                ShotPictureScopeHeader(workspace: workspace)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        // Auto measures and sets the clip's own Style Controls, so it rests while shot offsets are edited.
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
                            // My Auto's own controls are in Source & Recipes; while that is closed, its badge shows here.
                            if !settings.isSectionExpanded("styles.source", default: LuttySectionRegistry.defaultExpanded) {
                                PersonalAutoBadge(workspace: workspace)
                            }
                        }
                        HStack(spacing: 6) {
                            LuttyIconButton(
                                title: "Move to Brush…",
                                systemImage: "paintbrush.pointed",
                                detail: "Move eligible Whole Image adjustments into a brush layer below creative styles.",
                                showsTitle: true
                            ) {
                                modals.activeSheet = .moveToBrush
                            }
                            .disabled(workspace.selection == nil || !workspace.adjustmentBrushTransferPlan.canMoveAny)
                            LuttyIconButton(
                                title: "Save Style…",
                                systemImage: "square.and.arrow.down.on.square",
                                detail: "Save Whole Image adjustments and RGB ranges as a reusable Custom Style.",
                                showsTitle: true
                            ) {
                                modals.activeSheet = .saveCustomStyle(
                                    layerID: nil,
                                    defaultName: "Custom Style",
                                    adjustments: workspace.grade.picture.withoutVignette
                                )
                            }
                            .disabled(workspace.selection == nil || workspace.grade.picture.withoutVignette == PictureAdjustments())
                            Spacer(minLength: 0)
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
                                              showsHeaderReset: false,
                                              onResetControl: { workspace.resetShotPictureControl($0, title: $1) })
                        .disabled(workspace.selection == nil || !workspace.canEditActiveShotPicture)
                } else {
                    PictureAdjustmentControls(adjustments: $workspace.grade.picture,
                                              onEditingChanged: workspace.sliderEditing,
                                              onAuto: { workspace.runAutoStyleControls([$0]) },
                                              autoNotes: currentAutoNotes, paletteAnchors: true,
                                              onResetRGB: { workspace.resetTonalRGB(range: $0, channel: $1, forLayer: nil) })
                        .disabled(workspace.selection == nil)
                }
            }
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
            if workspace.styleCollection == .custom && workspace.visibleCustomStyles.isEmpty {
                Text(workspace.customStyles.isEmpty
                     ? "No saved custom styles yet. Use Save Style… in Style Controls or Save as Custom Style… on an adjustment layer."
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

    // MARK: Auto Style Controls

    private var autoRow: some View {
        let shotScope = workspace.isEditingShotPicture
        let shotReason = "Auto sets the clip's Style Controls. Switch the scope to Clip to run it."
        return HStack(spacing: 6) {
            LuttyIconButton(title: "Auto", systemImage: "wand.and.stars",
                            detail: shotScope ? shotReason : "Set exposure, color temperature, brilliance and tone from this picture using "
                                + "the \(settings.styleAutoMethod.title) method. The values stay editable and Undo restores the previous ones.",
                            showsTitle: true) {
                workspace.runAutoStyleControls(method: settings.styleAutoMethod)
            }
            LuttyIconMenu(title: "Auto Options", systemImage: "chevron.down",
                          detail: shotScope ? shotReason : "Run Auto for some controls, or choose the method Auto uses.") {
                Section("Auto") {
                    Button("All Supported Controls") { workspace.runAutoStyleControls(method: settings.styleAutoMethod) }
                    Button("Exposure") { workspace.runAutoStyleControls([.exposure], method: settings.styleAutoMethod) }
                    Button("Temperature (Warmth & Tint)") {
                        workspace.runAutoStyleControls(StyleAutoControl.temperature, method: settings.styleAutoMethod)
                    }
                    Button("Brilliance") { workspace.runAutoStyleControls([.brilliance], method: settings.styleAutoMethod) }
                    Button("Tone (Exposure, Contrast, Highlights, Shadows, Black Point, Brilliance)") {
                        workspace.runAutoStyleControls(StyleAutoControl.tone, method: settings.styleAutoMethod)
                    }
                    Button("Vibrance") { workspace.runAutoStyleControls([.vibrance], method: settings.styleAutoMethod) }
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

/// Pinned header mounted directly below the Styles inspector masthead so the active editing target,
/// Whole Image return button, New Brush action, and Library jump stay visible while scrolling.
struct StylesEditingTargetHeader: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let editingLayer = workspace.isEditingAdjustmentLayer
        let targetSymbol: String = if let layer = workspace.selectedAdjustmentLayer {
            layer.mask.usesBrush ? "paintbrush.pointed.fill" : "slider.horizontal.3"
        } else if workspace.isEditingShotPicture {
            "film"
        } else {
            "photo"
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: targetSymbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(editingLayer ? LuttyTheme.accent : LuttyTheme.secondary)
                    .accessibilityHidden(true)
                Text(workspace.editingTargetTitle)
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(editingLayer ? LuttyTheme.accent : LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(workspace.editingTargetTitle)
                if editingLayer {
                    LuttyIconButton(
                        title: "Whole Image",
                        systemImage: "arrow.uturn.backward",
                        detail: "Return Style Controls to Whole Image and exit brush paint mode.",
                        showsTitle: true
                    ) {
                        workspace.selectWholeImageTarget()
                    }
                    .accessibilityIdentifier("lutty.styles.target.wholeImage")
                }
            }
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "New Brush",
                    systemImage: "paintbrush.pointed.fill",
                    detail: "Create a neutral adjustment brush layer, select it, and start painting.",
                    showsTitle: true
                ) {
                    workspace.newAdjustmentBrush()
                }
                .disabled(workspace.selection == nil)
                .accessibilityIdentifier("lutty.styles.target.newBrush")

                LuttyIconButton(
                    title: "Library",
                    systemImage: "camera.filters",
                    detail: "Open Style Library and scroll to its header.",
                    showsTitle: true
                ) {
                    LuttySectionRegistry.open("styles.library")
                    workspace.styleLibraryScrollRequest += 1
                }
                .accessibilityIdentifier("lutty.styles.target.library")

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .background { LuttyTheme.optionSurface(selected: editingLayer, cornerRadius: 7) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing target: \(workspace.editingTargetTitle)")
        .accessibilityIdentifier("lutty.styles.targetHeader")
    }
}
