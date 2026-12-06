import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Inspector sections for `Record › Composite` (Plan 80 Stage 1).
/// Every `LuttyDisclosure` ID uses the `"record.composite.*"` prefix registered in `LuttySectionRegistry`.
struct CompositePanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var record: RecordWorkspace
    @ObservedObject var composite: CompositeWorkspace

    @StateObject private var cardDraft = TitleCardDraft()

    @MainActor private final class TitleCardDraft: ObservableObject {
        @Published var title = "Title"
        @Published var subtitle = ""
        @Published var speaker = ""
        @Published var date = "{date}"
        @Published var durationSeconds = 3.0
        @Published var backgroundKind = BackgroundKind.solid
        @Published var primaryHex = "#111318"
        @Published var bottomHex = "#07090E"
        @Published var imagePath = ""
        @Published var blurredSourceID = ""
        @Published var shiftTimeline = true

        enum BackgroundKind: String, CaseIterable, Identifiable {
            case solid = "Solid"
            case gradient = "Gradient"
            case image = "Image"
            case blurredSource = "Blurred Source"

            var id: Self { self }
        }

        func makeCard(fallbackSourceID: String?) -> CompositeTitleCard {
            let background: CompositeTitleCardBackground = switch backgroundKind {
            case .solid: .solid(hex: primaryHex.isEmpty ? "#111318" : primaryHex)
            case .gradient: .gradient(
                topHex: primaryHex.isEmpty ? "#1A2233" : primaryHex,
                bottomHex: bottomHex.isEmpty ? "#07090E" : bottomHex
            )
            case .image: imagePath.isEmpty ? .solid(hex: "#111318") : .image(path: imagePath)
            case .blurredSource:
                if !blurredSourceID.isEmpty {
                    .blurredSource(sourceID: blurredSourceID)
                } else if let fallbackSourceID {
                    .blurredSource(sourceID: fallbackSourceID)
                } else {
                    .solid(hex: "#111318")
                }
            }
            return CompositeTitleCard(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Title" : title,
                subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : subtitle,
                speaker: speaker.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : speaker,
                date: date.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : date,
                background: background
            )
        }
    }

    var body: some View {
        // section-inventory: header
        compositeReadinessHeader

        LuttyDisclosure("Layouts", id: "record.composite.layouts", systemImage: "rectangle.3.group",
                        detail: composite.activeLayoutName) {
            layoutsContent
        }
        .resetAction(title: "Reset Layout",
                     detail: "Reset this scene's layout customisations to its template.",
                     disabled: composite.isPlaying || !composite.hasCustomizedActiveLayout) {
            composite.resetStudioLayoutToTemplate()
        }
        LuttyDisclosure("Regions", id: "record.composite.regions", systemImage: "viewfinder.rectangular",
                        detail: regionsSectionDetail,
                        busy: composite.isDetectingRegions,
                        revealed: composite.isEditingRegions) {
            CompositeRegionsSectionContent(composite: composite)
        }
        .paletteTarget(.compositeRegions)
        LuttyDisclosure("Layout Parts", id: "record.composite.layoutParts", systemImage: "square.3.layers.3d",
                        detail: "\(composite.activeEditableLayout.unifiedLayerOrder().count)") {
            RecordLayoutPartsContent(studio: record.compositeStudioAdapter())
        }
        .resetAction(title: "Reset Layout Parts",
                     detail: "Reset all layout parts to the active template.",
                     disabled: composite.isPlaying || !composite.hasCustomizedActiveLayout) {
            composite.resetStudioLayoutToTemplate()
        }
        let styleTargetID = composite.selectedStudioPartID
        LuttyDisclosure("Styles", id: "record.composite.styles", systemImage: "paintbrush",
                        detail: selectedStudioStyleDetail) {
            RecordStylesContent(studio: record.compositeStudioAdapter())
        }
        .resetAction(title: "Reset Part Style",
                     detail: "Reset the selected layout part to its template defaults.",
                     disabled: composite.isPlaying
                         || styleTargetID == nil
                         || !(styleTargetID.map { composite.hasCustomizedStudioPart($0) } ?? false)) {
            if let styleTargetID {
                composite.resetStudioPartToTemplate(styleTargetID)
            }
        }
        LuttyDisclosure("Scene", id: "record.composite.scene", systemImage: "film.stack",
                        detail: composite.selectedScene.map { $0.name ?? composite.project.layout(forID: $0.layoutID)?.name ?? $0.layoutID } ?? "None") {
            sceneContent
        }
        LuttyDisclosure("Sources", id: "record.composite.sources", systemImage: "tray.full",
                        detail: "\(composite.project.sources.count)") {
            sourcesContent
        }
        LuttyDisclosure("Titles", id: "record.composite.titles", systemImage: "textformat",
                        detail: titlesSectionDetail) {
            titlesContent
        }
        LuttyDisclosure("Audio", id: "record.composite.audio", systemImage: "waveform",
                        detail: audioSectionDetail) {
            audioContent
        }
        .resetAction(title: "Reset Composite Audio",
                     detail: "Restore default primary voice, levels, ducking and fades.",
                     disabled: composite.project.audio == CompositeAudioSettings()) {
            composite.resetAudioSettings()
        }
        LuttyDisclosure("Output", id: "record.composite.output", systemImage: "square.and.arrow.up",
                        detail: outputSectionDetail,
                        revealed: composite.isExporting) {
            outputContent
        }
        .resetAction(title: "Reset Composite Output",
                     detail: "Restore default canvas size, frame rate, format, dynamic range and preview settings.",
                     disabled: composite.isExporting || composite.project.output == CompositeOutputSettings()) {
            composite.resetOutputSettings()
        }
    }

    // MARK: - Pinned Export Readiness Header (UX-109)

    private var compositeReadinessHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            if composite.isExporting {
                HStack(spacing: 8) {
                    ProgressView(value: composite.exportProgress)
                    Text("\(Int((composite.exportProgress * 100).rounded()))%")
                        .font(LuttyTheme.secondaryFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                    Button("Cancel", role: .destructive, action: composite.cancelExport)
                        .font(.system(size: 11, weight: .medium))
                        .buttonStyle(LuttyButtonStyle())
                }
            } else {
                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: "Export Video…",
                        systemImage: "square.and.arrow.up",
                        detail: composite.plan == nil || composite.duration <= 0
                            ? "Add sources first to export a composed video."
                            : "Export the composed video with its layouts, scenes, titles, and audio.",
                        prominent: true,
                        showsTitle: true
                    ) {
                        composite.presentExportVideoPanel()
                    }
                    .disabled(composite.plan == nil || composite.duration <= 0)
                    .accessibilityIdentifier("lutty.composite.export")

                    if composite.lastExportURL != nil {
                        LuttyIconButton(title: "Reveal", systemImage: "folder", showsTitle: true) {
                            composite.revealLastExport()
                        }
                    }
                    Spacer(minLength: 0)
                }
            }

            Text(compositeReadinessSummary)
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .lineLimit(2)
        }
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.composite.readinessHeader")
    }

    private var compositeReadinessSummary: String {
        if composite.isExporting {
            return "Exporting \(composite.project.name)…"
        }
        if composite.project.sources.isEmpty || composite.duration <= 0 {
            return "Add sources from the tray below to export."
        }
        let scenes = composite.project.scenes.count
        let out = composite.project.output
        return "Ready · \(scenes) \(scenes == 1 ? "scene" : "scenes") · \(CompositeWorkspace.shortTime(composite.duration)) · \(out.width)×\(out.height)"
    }

    private var titlesSectionDetail: String {
        let count = composite.project.scenes.filter { $0.titleCard != nil || $0.layoutID == "title-card" }.count
        return count == 0 ? "None" : "\(count) \(count == 1 ? "card" : "cards")"
    }

    private var audioSectionDetail: String {
        let duck = Int(composite.project.audio.musicDuckDB.rounded())
        return "Duck \(duck) dB"
    }

    private var outputSectionDetail: String {
        if composite.isExporting {
            return "\(Int((composite.exportProgress * 100).rounded()))%"
        }
        let out = composite.project.output
        return "\(out.width)×\(out.height) · \(out.frameRate.title)"
    }

    // MARK: - 1. Layouts (3×3 grid of 9 built-in layouts)

    private var layoutsContent: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 3)
        return VStack(alignment: .leading, spacing: 8) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(CompositeLayout.builtIn, id: \.id) { layout in
                    layoutTile(layout)
                }
            }
            Text("Click a tile or press 1–9 while playing to switch layouts at the playhead.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func layoutTile(_ layout: CompositeLayout) -> some View {
        let isSelected = composite.activeLayoutID == layout.id
        let thumb = composite.playback.renderLayoutThumbnail(
            for: layout,
            size: CGSize(width: 128, height: 72),
            focusSourceID: composite.selectedScene?.focusSourceID,
            secondarySourceID: composite.selectedScene?.secondarySourceID,
            cameraSourceID: composite.selectedScene?.cameraSourceID,
            titleCard: composite.selectedScene?.titleCard
        )
        return Button {
            composite.switchLayout(id: layout.id)
        } label: {
            VStack(spacing: 3) {
                ZStack(alignment: .topLeading) {
                    if let thumb, !composite.project.sources.isEmpty {
                        Image(nsImage: thumb)
                            .resizable()
                            .aspectRatio(16.0 / 9.0, contentMode: .fill)
                            .frame(height: 48)
                            .clipped()
                    } else {
                        schematicPreview(for: layout)
                            .frame(height: 48)
                    }
                    Text("\(layout.number)")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 3))
                        .padding(3)
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                Text(layout.name)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? LuttyTheme.accent : LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(4)
            .background { LuttyTheme.optionSurface(selected: isSelected, cornerRadius: 6) }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(layout.number). \(layout.name)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help("\(layout.name) (Key \(layout.number))")
    }

    private var selectedStudioStyleDetail: String {
        guard let targetID = composite.selectedStudioPartID else { return "None" }
        return record.compositeStudioAdapter().partName(for: targetID)
    }

    private var regionsSectionDetail: String {
        if composite.isDetectingRegions {
            return "\(Int((composite.regionDetectionProgress * 100).rounded()))%"
        }
        if composite.regionsSectionBadgeCount > 0 {
            return "⚠ \(composite.regionsSectionBadgeCount)"
        }
        let count = composite.project.sources.filter { $0.region != nil }.count + composite.project.ignoreRegions.count
        return count > 0 ? "\(count)" : "None"
    }

    private func schematicPreview(for layout: CompositeLayout) -> some View {
        GeometryReader { geo in
            let frames = layout.resolvedFrames(
                canvasWidth: Double(geo.size.width),
                canvasHeight: Double(geo.size.height),
                origin: .topLeft,
                snapToPixels: false
            )
            ZStack(alignment: .topLeading) {
                Rectangle().fill(LuttyTheme.canvas)
                ForEach(Array(frames.enumerated()), id: \.offset) { _, entry in
                    let (slot, rect) = entry
                    let fillColor: Color = switch slot.role {
                    case .background: LuttyTheme.inspector
                    case .focus: LuttyTheme.accent.opacity(0.28)
                    case .secondary: LuttyTheme.accent.opacity(0.16)
                    case .camera: LuttyTheme.primary.opacity(0.32)
                    case .card: LuttyTheme.raised
                    }
                    RecordSlotShape(shape: slot.shape)
                        .fill(fillColor)
                        .overlay { RecordSlotShape(shape: slot.shape).stroke(LuttyTheme.divider, lineWidth: 0.75) }
                        .frame(width: max(2, rect.width), height: max(2, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                }
            }
        }
    }

    // MARK: - 2. Scene

    @ViewBuilder private var sceneContent: some View {
        if let scene = composite.selectedScene {
            let visualSources = composite.project.sources.filter { $0.role.isVisual }
            let sourceChoices: [LuttyChoice<String>] = [LuttyChoice("", "Automatic")] + visualSources.map {
                LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0))
            }
            VStack(alignment: .leading, spacing: 10) {
                LuttyFormRow("Name", field: true) {
                    TextField("Scene name", text: Binding(
                        get: { scene.name ?? "" },
                        set: { value in
                            composite.updateSelectedScene("Rename Scene") { s in
                                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                                s.name = trimmed.isEmpty ? nil : trimmed
                            }
                        }
                    ))
                }
                let customLayoutChoices: [LuttyChoice<String>] = composite.project.customLayouts
                    .filter { CompositeLayout.builtIn(id: $0.id) == nil }
                    .map { LuttyChoice($0.id, $0.name) }
                LuttyPicker("Layout", selection: Binding(
                    get: { scene.layoutID },
                    set: { composite.switchLayout(id: $0) }
                ), choices: CompositeLayout.builtIn.map { layout in
                    let key = record.cueKeyDisplay(forLayoutNumber: layout.number)
                    return LuttyChoice(layout.id, key.map { "\(layout.name)  \($0)" } ?? layout.name)
                } + customLayoutChoices)

                LuttyPicker("Focus", selection: Binding(
                    get: { scene.focusSourceID ?? "" },
                    set: { id in
                        composite.updateSelectedScene("Set Focus Source") { s in
                            s.focusSourceID = id.isEmpty ? nil : id
                        }
                    }
                ), choices: sourceChoices)

                LuttyPicker("Content", selection: Binding(
                    get: { scene.secondarySourceID ?? "" },
                    set: { id in
                        composite.updateSelectedScene("Set Content Source") { s in
                            s.secondarySourceID = id.isEmpty ? nil : id
                        }
                    }
                ), choices: sourceChoices)

                HStack(spacing: 6) {
                    LuttyPicker("Focus region", selection: Binding(
                        get: { CompositeFocusRegionPreset.matching(scene.focusRegion) },
                        set: { preset in
                            composite.updateSelectedScene("Set Focus Region") { s in
                                s.focusRegion = preset.rect
                            }
                        }
                    ), choices: CompositeFocusRegionPreset.allCases.map { LuttyChoice($0, $0.rawValue) })

                    LuttyIconButton(
                        title: "Zoom to Focus Region…",
                        systemImage: "viewfinder",
                        detail: "Draw and resize the focus region directly on the source canvas.",
                        prominent: composite.isEditingFocusRegion
                    ) {
                        if composite.isEditingFocusRegion {
                            composite.cancelFocusRegionEditing()
                        } else {
                            composite.enterFocusRegionEditing()
                        }
                    }
                    .accessibilityIdentifier("lutty.composite.scene.drawFocusRegion")
                }

                LuttyIconButton(
                    title: "Suggest Scenes",
                    systemImage: "sparkles",
                    detail: "Preview suggested scene cuts on the timeline before committing them.",
                    showsTitle: true
                ) {
                    composite.runSuggestScenes()
                }
                .disabled(composite.duration <= 0)
                .accessibilityIdentifier("lutty.composite.scene.suggestScenes")

                LuttyPicker("Transition in", selection: Binding(
                    get: {
                        if case .crossfade = scene.transitionIn { return "crossfade" }
                        return "cut"
                    },
                    set: { mode in
                        composite.updateSelectedScene("Change Scene Transition") { s in
                            s.transitionIn = mode == "crossfade" ? .crossfade(durationSeconds: 0.35) : .cut
                        }
                    }
                ), choices: [LuttyChoice("cut", "Cut"), LuttyChoice("crossfade", "Crossfade (0.35s)")])

                HStack(spacing: 8) {
                    LuttyIconButton(title: "Cut at Playhead", systemImage: "scissors", showsTitle: true) {
                        composite.cutSceneAtPlayhead()
                    }
                    .disabled(composite.duration <= 0)

                    if composite.project.scenes.count > 1 {
                        LuttyIconButton(title: "Delete", systemImage: "trash", role: .destructive, showsTitle: true) {
                            composite.deleteScene(id: scene.id)
                        }
                    }
                }
            }
        } else {
            Text("No scene selected.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    // MARK: - 3. Sources

    private var sourcesContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                LuttyIconButton(title: "Add Source…", systemImage: "plus", prominent: true, showsTitle: true) {
                    composite.presentAddSourcesPanel()
                }
                LuttyIconButton(
                    title: "One Recording…",
                    systemImage: "viewfinder.rectangular",
                    detail: "New from One Recording… (carve Screen & Camera regions from one video).",
                    showsTitle: true
                ) {
                    composite.presentNewFromSingleRecordingPanel()
                }
                Spacer(minLength: 0)
                if composite.isProbingSources || composite.isSyncingAudio {
                    ProgressView().controlSize(.small)
                }
            }

            if composite.project.sources.count >= 2 || !composite.suggestedRoleSourceIDs.isEmpty {
                HStack(spacing: 6) {
                    if !composite.suggestedRoleSourceIDs.isEmpty {
                        LuttyIconButton(
                            title: "Accept All Roles",
                            systemImage: "checkmark.circle",
                            detail: "Accept all suggested source roles in one undoable step.",
                            prominent: true,
                            showsTitle: true
                        ) {
                            composite.acceptAllSuggestedRoles()
                        }
                        .accessibilityIdentifier("lutty.composite.sources.acceptAllRoles")
                    }
                    if composite.project.sources.count >= 2 {
                        LuttyIconButton(
                            title: composite.isSyncingAudio ? "Syncing…" : "Sync by Sound",
                            systemImage: "waveform.badge.magnifyingglass",
                            detail: "Align sources by matching shared sound. Sources without shared sound stay untouched.",
                            showsTitle: true
                        ) {
                            composite.runAudioSync()
                        }
                        .disabled(composite.isSyncingAudio)
                        .accessibilityIdentifier("lutty.composite.sources.syncAudio")
                    }
                }
            }

            if !composite.project.sources.isEmpty {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(composite.project.sources) { source in
                            sourceListRow(source)
                        }
                    }
                }
                .frame(maxHeight: composite.project.sources.count > 4 ? 210 : .infinity)
            }

            if let source = composite.selectedSource {
                Divider()
                LuttyValueRow("Selected", value: CompositeWorkspace.displayLabel(for: source))

                LuttyPicker("Role", selection: Binding(
                    get: { source.role },
                    set: { composite.setSourceRole(id: source.id, role: $0) }
                ), choices: CompositeSourceRole.allCases.map { LuttyChoice($0, CompositeWorkspace.roleTitle($0)) })

                LuttyValueRow("Offset", value: CompositeWorkspace.offsetText(source.offsetSeconds))

                let frameStep = composite.project.output.frameRate.frameDuration.seconds
                HStack(spacing: 4) {
                    nudgeButton("-1s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: -1.0) }
                    nudgeButton("-0.1s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: -0.1) }
                    nudgeButton("-1f") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: -frameStep) }
                    nudgeButton("+1f") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: frameStep) }
                    nudgeButton("+0.1s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: 0.1) }
                    nudgeButton("+1s") { composite.nudgeSourceOffset(id: source.id, deltaSeconds: 1.0) }
                }

                HStack(spacing: 8) {
                    Button("Reset Offset") { composite.resetSourceOffset(id: source.id) }
                        .buttonStyle(LuttyButtonStyle())
                        .disabled(abs(source.offsetSeconds) < 0.0005)
                    Spacer(minLength: 0)
                    LuttyIconButton(title: "Remove", systemImage: "trash", role: .destructive, showsTitle: true) {
                        composite.removeSource(id: source.id)
                    }
                }

                let sourceURL = composite.resolvedURL(for: source)
                if MediaFormats.isVideo(sourceURL) || MediaFormats.isStill(sourceURL) || source.role.isAudioOnly {
                    Menu {
                        Button("Styles (Default)") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .looks)
                        }
                        Button("Picture") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .picture)
                        }
                        Button("Audio") {
                            composite.requestFixSourceInEditor(source: source, targetPage: .audio)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 11))
                            Text("Fix in Editor…")
                                .font(.system(size: 12, weight: .medium))
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                        }
                        .foregroundStyle(LuttyTheme.primary)
                        .padding(.horizontal, 9)
                        .frame(maxWidth: .infinity, minHeight: LuttyTheme.formControlHeight)
                        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
                    } primaryAction: {
                        composite.requestFixSourceInEditor(source: source, targetPage: .looks)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lutty.composite.sources.fixInEditor")
                    .help("Open this source in Styles, Picture, or Audio with a persistent Back to Composite return pill.")
                }

                if source.role.isVisual && !source.isStillImage {
                    let profileChoices: [LuttyChoice<String>] = [LuttyChoice("auto", "Auto (Display)")]
                        + InputProfile.videoProfiles.map { LuttyChoice($0.rawValue, $0.title) }
                    LuttyPicker("Colour profile", selection: Binding(
                        get: { source.inputProfile?.rawValue ?? "auto" },
                        set: { raw in
                            composite.setSourceInputProfile(
                                id: source.id,
                                profile: raw == "auto" ? nil : InputProfile(rawValue: raw)
                            )
                        }
                    ), choices: profileChoices)
                }

                if let pointerPath = source.pointerLogPath {
                    Label("Pointer log: \(URL(fileURLWithPath: pointerPath).lastPathComponent)",
                          systemImage: "cursorarrow.motionlines")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.accent)
                }
            } else {
                Text("Click or drag camera, screen, slides, background, voice, or music files from the Media Selector below.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func sourceListRow(_ source: CompositeSource) -> some View {
        let selected = composite.selectedSource?.id == source.id
        let isMuted = composite.project.audio.sourceMuted[source.id] ?? source.audioMuted
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: CompositeWorkspace.roleSymbol(source.role))
                    .font(.system(size: 11.5))
                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                Text(CompositeWorkspace.displayLabel(for: source))
                    .font(.system(size: 11.5, weight: selected ? .semibold : .medium))
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                if source.hasAudio || source.role.isAudioOnly {
                    Button {
                        composite.setSourceAudioEnabled(id: source.id, enabled: isMuted)
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(isMuted ? Color.orange : LuttyTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(isMuted ? "Unmute source audio" : "Mute source audio")
                    .accessibilityLabel(isMuted ? "Unmute \(CompositeWorkspace.displayLabel(for: source))" : "Mute \(CompositeWorkspace.displayLabel(for: source))")
                }
                Button {
                    composite.removeSource(id: source.id)
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.red)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove source")
                .accessibilityLabel("Delete \(CompositeWorkspace.displayLabel(for: source))")
            }

            HStack(spacing: 6) {
                let isSuggestedRole = composite.isRoleSuggested(for: source.id)
                let roleTitle = CompositeWorkspace.roleTitle(source.role)
                Menu {
                    ForEach(CompositeSourceRole.allCases, id: \.self) { role in
                        Button {
                            composite.setSourceRole(id: source.id, role: role)
                        } label: {
                            if source.role == role {
                                Label(CompositeWorkspace.roleTitle(role), systemImage: "checkmark")
                            } else {
                                Text(CompositeWorkspace.roleTitle(role))
                            }
                        }
                    }
                } label: {
                    Text(isSuggestedRole ? "\(roleTitle) · Suggested" : roleTitle)
                        .font(.system(size: 10.5, weight: isSuggestedRole ? .medium : .regular))
                        .foregroundStyle(isSuggestedRole ? LuttyTheme.accent : LuttyTheme.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            isSuggestedRole ? LuttyTheme.accent.opacity(0.14) : LuttyTheme.canvas,
                            in: RoundedRectangle(cornerRadius: 4)
                        )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if isSuggestedRole {
                    Button("Accept") {
                        composite.acceptSuggestedRole(for: source.id)
                    }
                    .font(.system(size: 10, weight: .semibold))
                    .buttonStyle(LuttyButtonStyle(prominent: true))
                }

                Spacer(minLength: 0)

                Text(CompositeWorkspace.offsetText(source.offsetSeconds))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)

                if source.pointerLogPath != nil {
                    Image(systemName: "cursorarrow.motionlines")
                        .font(.system(size: 10))
                        .foregroundStyle(LuttyTheme.accent)
                        .help("Pointer log attached")
                }
            }

            if let syncOutcome = composite.audioSyncOutcomes[source.id] {
                let isFailure = syncOutcome == .noSharedSound
                Text(syncOutcome.displayText)
                    .font(.system(size: 10))
                    .foregroundStyle(isFailure ? .yellow : LuttyTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if source.region != nil {
                let pxSize = composite.pixelSize(for: source)
                let warning = composite.resolutionWarning(for: source.id)
                HStack(spacing: 4) {
                    if source.region?.isPresenter == true {
                        Image(systemName: "star.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                            .help("Presenter camera region")
                    }
                    if let pxSize {
                        Text("\(pxSize.width)×\(pxSize.height) px")
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    Spacer(minLength: 0)
                    if let warning {
                        HStack(spacing: 2) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                            Text(String(format: "%.1f×", warning.scaleFactor))
                                .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 3))
                        .help(warning.message)
                    }
                }
            }
        }
        .padding(7)
        .background { LuttyTheme.optionSurface(selected: selected, cornerRadius: 6) }
        .contentShape(Rectangle())
        .onTapGesture {
            composite.selectedSourceID = source.id
        }
    }

    private func nudgeButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .buttonStyle(LuttyButtonStyle())
    }

    // MARK: - 4. Titles

    private var titlesContent: some View {
        let editingExistingCard = composite.selectedScene?.titleCard != nil
            || composite.selectedScene?.layoutID == "title-card"
        let visualSources = composite.project.sources.filter(\.role.isVisual)

        return VStack(alignment: .leading, spacing: 10) {
            if editingExistingCard, let card = composite.selectedScene?.titleCard {
                Text("Editing Selected Title Card")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)

                LuttyFormRow("Title", field: true) {
                    TextField("Title", text: Binding(
                        get: { card.title },
                        set: { value in composite.updateSelectedTitleCard { $0.title = value } }
                    ))
                }
                LuttyFormRow("Subtitle", field: true) {
                    TextField("Subtitle", text: Binding(
                        get: { card.subtitle ?? "" },
                        set: { value in composite.updateSelectedTitleCard { $0.subtitle = value.isEmpty ? nil : value } }
                    ))
                }
                LuttyFormRow("Speaker", field: true) {
                    TextField("Speaker", text: Binding(
                        get: { card.speaker ?? "" },
                        set: { value in composite.updateSelectedTitleCard { $0.speaker = value.isEmpty ? nil : value } }
                    ))
                }
                LuttyFormRow("Date", field: true) {
                    TextField("{date}", text: Binding(
                        get: { card.date ?? "" },
                        set: { value in composite.updateSelectedTitleCard { $0.date = value.isEmpty ? nil : value } }
                    ))
                }
                Divider()
            }

            Text("Insert New Title Card")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)

            LuttyFormRow("Title", field: true) {
                TextField("Title", text: $cardDraft.title)
            }
            LuttyFormRow("Subtitle", field: true) {
                TextField("Optional subtitle", text: $cardDraft.subtitle)
            }
            LuttyFormRow("Speaker", field: true) {
                TextField("Optional speaker", text: $cardDraft.speaker)
            }
            LuttyFormRow("Date", field: true) {
                TextField("{date} or text", text: $cardDraft.date)
            }

            LuttyPicker("Background", selection: $cardDraft.backgroundKind,
                        choices: TitleCardDraft.BackgroundKind.allCases.map { LuttyChoice($0, $0.rawValue) })

            switch cardDraft.backgroundKind {
            case .solid:
                LuttyFormRow("Colour hex", field: true) {
                    TextField("#111318", text: $cardDraft.primaryHex)
                }
            case .gradient:
                LuttyFormRow("Top hex", field: true) {
                    TextField("#1A2233", text: $cardDraft.primaryHex)
                }
                LuttyFormRow("Bottom hex", field: true) {
                    TextField("#07090E", text: $cardDraft.bottomHex)
                }
            case .image:
                LuttyFormRow("Image", field: true) {
                    Button(cardDraft.imagePath.isEmpty ? "Choose…" : URL(fileURLWithPath: cardDraft.imagePath).lastPathComponent) {
                        let panel = NSOpenPanel()
                        panel.allowedContentTypes = [.image]
                        panel.allowsMultipleSelection = false
                        if panel.runModal() == .OK, let url = panel.url {
                            cardDraft.imagePath = url.path
                        }
                    }
                }
            case .blurredSource:
                if let firstVisual = visualSources.first {
                    let validSelection = visualSources.contains(where: { $0.id == cardDraft.blurredSourceID })
                        ? cardDraft.blurredSourceID
                        : firstVisual.id
                    LuttyPicker("Source", selection: Binding(
                        get: { validSelection },
                        set: { cardDraft.blurredSourceID = $0 }
                    ), choices: visualSources.map { LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0)) })
                }
            }

            LuttySlider(
                title: "Duration",
                value: $cardDraft.durationSeconds,
                range: 1.0...12.0,
                step: 0.5,
                readout: String(format: "%.1f s", cardDraft.durationSeconds),
                resetTo: 3.0
            )
            Toggle("Shift timeline forward", isOn: $cardDraft.shiftTimeline)

            HStack(spacing: 8) {
                LuttyIconButton(title: "At Start", systemImage: "text.badge.plus", prominent: true, showsTitle: true) {
                    let card = cardDraft.makeCard(fallbackSourceID: visualSources.first?.id)
                    composite.insertTitleCard(
                        card,
                        atStart: true,
                        durationSeconds: cardDraft.durationSeconds,
                        shiftTimeline: cardDraft.shiftTimeline
                    )
                }
                LuttyIconButton(title: "At Playhead", systemImage: "plus.rectangle", showsTitle: true) {
                    let card = cardDraft.makeCard(fallbackSourceID: visualSources.first?.id)
                    composite.insertTitleCard(
                        card,
                        atStart: false,
                        durationSeconds: cardDraft.durationSeconds,
                        shiftTimeline: false
                    )
                }
            }
            Text("Supports tokens such as {date} and {name}.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
        }
    }

    // MARK: - 5. Audio

    private var audioContent: some View {
        let audioSources = composite.project.sources.filter {
            ($0.hasAudio || $0.role == .voice || $0.role == .music) && !$0.isStillImage
        }
        let nonDuplicateVoiceCandidates = audioSources.filter {
            $0.role != .music && $0.audioDuplicateOfSourceID == nil
        }
        let primaryChoices: [LuttyChoice<String>] = [LuttyChoice("", "Automatic")]
            + nonDuplicateVoiceCandidates.map { LuttyChoice($0.id, CompositeWorkspace.displayLabel(for: $0)) }

        return VStack(alignment: .leading, spacing: 10) {
            LuttyPicker("Primary voice", selection: Binding(
                get: { composite.project.audio.primaryVoiceSourceID ?? "" },
                set: { composite.setPrimaryVoice(sourceID: $0.isEmpty ? nil : $0) }
            ), choices: primaryChoices)

            if audioSources.isEmpty {
                Text("No audio sources in this project.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
            } else {
                ForEach(audioSources) { source in
                    audioSourceRow(source)
                }
            }

            LuttySlider(
                title: "Music ducking",
                value: Binding(
                    get: { composite.project.audio.musicDuckDB },
                    set: { composite.setMusicDuckDB($0) }
                ),
                range: -30.0...0.0,
                step: 1.0,
                readout: "\(Int(composite.project.audio.musicDuckDB.rounded())) dB",
                resetTo: -12.0
            )
            LuttySlider(
                title: "Fade in",
                value: Binding(
                    get: { composite.project.audio.fadeInSeconds },
                    set: { composite.setFadeInSeconds($0) }
                ),
                range: 0.0...5.0,
                step: 0.1,
                readout: String(format: "%.1f s", composite.project.audio.fadeInSeconds),
                resetTo: 0.0
            )
            LuttySlider(
                title: "Fade out",
                value: Binding(
                    get: { composite.project.audio.fadeOutSeconds },
                    set: { composite.setFadeOutSeconds($0) }
                ),
                range: 0.0...5.0,
                step: 0.1,
                readout: String(format: "%.1f s", composite.project.audio.fadeOutSeconds),
                resetTo: 0.0
            )
        }
    }

    private func audioSourceRow(_ source: CompositeSource) -> some View {
        let isDuplicate = source.audioDuplicateOfSourceID != nil
            && composite.project.source(forID: source.audioDuplicateOfSourceID!) != nil
        let isActiveVoice = composite.plan?.audioVoices.contains(where: { $0.sourceID == source.id }) == true
        let level = composite.project.audio.sourceLevels[source.id] ?? source.audioGain

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Toggle(CompositeWorkspace.displayLabel(for: source), isOn: Binding(
                    get: { isActiveVoice },
                    set: { composite.setSourceAudioEnabled(id: source.id, enabled: $0) }
                ))
                .disabled(isDuplicate)
                Spacer(minLength: 0)
                if isDuplicate {
                    Text("Duplicate")
                        .font(.system(size: 10))
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            if isActiveVoice && !isDuplicate {
                LuttySlider(
                    title: "Level",
                    value: Binding(
                        get: { level },
                        set: { composite.setSourceAudioLevel(id: source.id, level: $0) }
                    ),
                    range: 0.0...2.0,
                    step: 0.05,
                    readout: "\(Int((level * 100).rounded()))%",
                    resetTo: 1.0
                )
            }
        }
        .padding(6)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: 6) }
    }

    // MARK: - 6. Output

    private var outputContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            LuttyFormRow("Project", field: true) {
                TextField("Project name", text: Binding(
                    get: { composite.project.name },
                    set: { composite.setProjectName($0) }
                ))
            }
            LuttyPicker("Canvas", selection: Binding(
                get: { CompositeCanvasPreset.matching(width: composite.project.output.width, height: composite.project.output.height) },
                set: { composite.setCanvasPreset($0) }
            ), choices: CompositeCanvasPreset.allCases.map { LuttyChoice($0, $0.rawValue) })

            LuttyPicker("Frame rate", selection: Binding(
                get: { composite.project.output.frameRate },
                set: { composite.setFrameRate($0) }
            ), choices: [
                LuttyChoice(FrameRate.rate24, "24 fps"),
                LuttyChoice(FrameRate.rate30, "30 fps"),
                LuttyChoice(FrameRate.rate60, "60 fps"),
            ])

            LuttyPicker("Format", selection: Binding(
                get: { CompositeFormatPreset.matching(container: composite.project.output.container, codec: composite.project.output.codec) },
                set: { composite.setFormatPreset($0) }
            ), choices: CompositeFormatPreset.allCases.map { LuttyChoice($0, $0.rawValue) })

            LuttyPicker("Dynamic range", selection: Binding(
                get: { composite.project.output.dynamicRange },
                set: { composite.setDynamicRange($0) }
            ), choices: DynamicRange.allCases.map { LuttyChoice($0, $0.title) })

            LuttyPicker("End of source", selection: Binding(
                get: { composite.project.output.endPolicy },
                set: { composite.setEndPolicy($0) }
            ), choices: [
                LuttyChoice(SourceEndPolicy.holdLastFrame, "Hold Last Frame"),
                LuttyChoice(SourceEndPolicy.showBackground, "Show Background"),
            ])

            Toggle("Half-scale live preview", isOn: Binding(
                get: { composite.project.output.halfScalePreview },
                set: { composite.setHalfScalePreview($0) }
            ))
            .optionTooltip("Half-Scale Preview",
                           detail: "Preview at half resolution while playing to keep frame rate smooth on 8 GB Macs. Paused frames and exports remain full resolution.")

            HStack(spacing: 8) {
                LuttyIconButton(title: "Save JSON…", systemImage: "square.and.arrow.down", showsTitle: true) {
                    composite.presentSaveProjectJSON()
                }
                LuttyIconButton(title: "Load JSON…", systemImage: "folder", showsTitle: true) {
                    composite.presentLoadProjectJSON()
                }
            }

            if let error = composite.exportError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let notice = composite.notice {
                Text(notice)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
