import LuttyCore
import SwiftUI

struct StylesPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @AppStorage("LuttyStylesShowPresets") private var showPresets = true
    @AppStorage("LuttyStylesShowAdjustments") private var showAdjustments = false
    @FocusState private var searchFocused: Bool

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        InspectorSection(title: "Style Library", symbol: "camera.filters", expanded: Binding(
            get: { tutorialStyle != nil || showPresets },
            set: { showPresets = $0 }
        )) {
            HStack {
                TextField("Search styles", text: $workspace.styleSearch)
                    .focused($searchFocused)
                LuttyIconButton(title: "Import Styles", systemImage: "square.and.arrow.down", shortcut: .importStyles,
                                action: workspace.importLooks)
                LuttyIconMenu(title: "Apply to Other Media", systemImage: "square.stack",
                              detail: "Apply these styles to selected media, filtered media, or the folder.") {
                    Button("Selected Media") { workspace.applyStyle(to: workspace.mediaSelection) }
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
            LazyVGrid(columns: [GridItem(.adaptive(minimum: StyleTile.libraryWidth, maximum: StyleTile.libraryWidth),
                                        spacing: 7)], alignment: .leading, spacing: 7) {
                StyleTile(title: "Original", look: nil, workspace: workspace)
                ForEach(styles) { StyleTile(title: $0.title, look: $0, workspace: workspace) }
                ForEach(workspace.unsupportedStyles.keys.sorted { $0.path < $1.path }, id: \.self) { url in
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .frame(maxWidth: .infinity, minHeight: 43)
                        .optionTooltip(url.lastPathComponent, detail: workspace.unsupportedStyles[url] ?? "Unsupported style.")
                        .accessibilityLabel("Unsupported style \(url.lastPathComponent)")
                }
            }
        }
        .onChange(of: workspace.searchFocusRequest) { _, request in
            guard workspace.page == .looks, request != 0 else { return }
            showPresets = true
            searchFocused = true
        }
        InspectorSection(title: "Style Adjustments", symbol: "slider.horizontal.3", expanded: $showAdjustments) {
            if workspace.isVideo {
                LuttyPicker("Input", selection: $workspace.grade.input,
                            choices: InputProfile.allCases.map { .init($0, $0.title) })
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
            HStack {
                LuttyPicker("Auto", selection: $workspace.grade.autoMode,
                            choices: AutoMode.allCases.map { .init($0, $0.title) })
                if workspace.currentFolder != nil {
                    LuttyIconButton(title: "Use Settings for New Media", systemImage: "folder.badge.gearshape",
                                    action: workspace.saveFolderDefaults)
                }
            }
            if let adjustment = workspace.grade.autoAdjustment, adjustment.mode != .off {
                let exposure = adjustment.exposureStops.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
                Text("Auto exposure \(exposure) EV").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .help("White balance gains: " + adjustment.whiteBalanceGains.map {
                        $0.formatted(.number.precision(.fractionLength(2)))
                    }.joined(separator: " / "))
            }
            StyleLayerControls(layers: $workspace.grade.styleLayers, selectedID: $workspace.selectedStyleLayer,
                               brush: $workspace.styleBrush, choices: workspace.styleLayerChoices,
                               onEditingChanged: workspace.automation.sliderEditing)
                .disabled(workspace.selection == nil)
            RecipeControls(workspace: workspace, batch: false)
        }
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
