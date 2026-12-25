import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// Three-section Collections inspector: `Picture`, `Looks`, and `Save As`.
@MainActor
struct CollectionsInspector: View {
    @ObservedObject var collections: CollectionsController
    @StateObject private var noteDraft = ValueBox<String>("")
    @StateObject private var notePlacementID = ValueBox<UUID?>(nil)
    @FocusState private var noteFocused: Bool

    var body: some View {
        if let collection = collections.activeCollection {
            pictureSection(collection)
            looksSection(collection)
            saveAsSection
        } else {
            // section-inventory: header. Shown only while there is no collection for the sections to act on.
            LuttyRowNote("Create a collection or add pictures from Media or Find Frames.")
        }
    }

    // MARK: 1. Picture

    private func pictureSection(_ collection: MediaCollection) -> some View {
        let selected = collections.selectedPlacements
        let single = selected.count == 1 ? selected[0] : nil
        let detail: String? = {
            if selected.isEmpty { return "None selected" }
            if selected.count == 1, let single,
               let idx = collection.placements.firstIndex(where: { $0.id == single.id }) {
                return "Picture \(idx + 1)"
            }
            return "\(selected.count) selected"
        }()

        return LuttyDisclosure("Picture", id: "media.collections.picture", detail: detail) {
            if selected.isEmpty {
                LuttyRowNote("Select a picture in the grid to pin, rate, add a note or adjust its frame.")
            } else {
                if let single {
                    problemBanners(for: single, in: collection)
                }

                CollectionStarsRow(
                    rating: sharedRating(for: selected),
                    isMixed: hasMixedRating(selected),
                    onRate: { collections.setRating($0) }
                )

                let allPinned = selected.allSatisfy(\.isPinned)
                Toggle(isOn: Binding(
                    get: { allPinned },
                    set: { _ in collections.togglePin() }
                )) {
                    Text(selected.count > 1 ? "Pin \(selected.count) Pictures" : "Pin Picture")
                        .font(LuttyTheme.secondaryFont)
                }
                .optionTooltip(
                    "Pin Picture",
                    detail: "Holds this picture at its numbered position when you reorder others."
                )
                .accessibilityIdentifier("lutty.collections.picture.pin")

                if let single {
                    noteEditor(for: single)
                }

                if let single, let origin = collections.steppedOrigins[single.id], origin != single.frame {
                    LuttyIconButton(
                        title: "Go Back to Added Frame",
                        systemImage: "arrow.uturn.backward",
                        detail: "Returns this picture to the frame it had before you stepped it.",
                        showsTitle: true
                    ) {
                        collections.revertSteppedFrame()
                    }
                    .accessibilityIdentifier("lutty.collections.picture.revertFrame")
                }

                if let single {
                    LuttyIconButton(
                        title: "Repeat Picture",
                        systemImage: "plus.square.on.square",
                        detail: "Adds another copy of this picture right after it in the collection.",
                        showsTitle: true
                    ) {
                        collections.repeatPlacement(single.id)
                    }
                    .accessibilityIdentifier("lutty.collections.picture.repeat")
                }

                showsEditsControl(for: selected, in: collection)
            }
        }
    }

    @ViewBuilder
    private func problemBanners(for placement: CollectionPlacement, in collection: MediaCollection) -> some View {
        let source = collection.source(of: placement)
        let state = collections.state(for: placement)
        if state == .missing, let source {
            LuttyBanner(
                severity: .warning,
                title: "\(source.name) is missing",
                message: "Connect its disk or locate the file to show and export it.",
                actionTitle: "Locate…",
                action: { collections.locateMissingSource(source.id) },
                dismissal: .whileTrue("Clears once the file is found.")
            )
        } else if state == .changed, let source {
            LuttyBanner(
                severity: .warning,
                title: "\(source.name) changed on disk",
                message: "The file at this path isn’t the one you added.",
                actionTitle: "Use Changed File",
                action: { collections.acceptChangedSource(source.id) },
                dismissal: .whileTrue("Clears once the changed file is accepted.")
            )
        } else if let error = collections.renderError(for: placement), let source {
            let filmCount = collection.placements.count { $0.sourceID == source.id }
            LuttyBanner(
                severity: .warning,
                title: "This picture can’t be shown",
                message: error,
                actionTitle: !placement.showsEdits ? nil : filmCount > 1
                    ? "Use Original for This File (\(filmCount))"
                    : "Use Original",
                action: { collections.setShowsEdits(false, forSourceID: source.id) },
                dismissal: .whileTrue("Clears when the picture can be drawn.")
            )
        }
    }

    private func noteEditor(for placement: CollectionPlacement) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Private Note")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
            TextField("Add a note (never exported)…", text: $noteDraft.value, axis: .vertical)
                .lineLimit(3...3)
                .textFieldStyle(.plain)
                .font(LuttyTheme.secondaryFont)
                .padding(8)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(LuttyTheme.canvas)
                }
                .focused($noteFocused)
                .onAppear { syncNoteDraft(to: placement) }
                .onChange(of: placement.id) { _, _ in syncNoteDraft(to: placement) }
                .onChange(of: placement.note) { _, next in
                    if noteDraft.value != next { noteDraft.value = next }
                }
                .onChange(of: noteDraft.value) { _, next in
                    if noteFocused, notePlacementID.value == placement.id {
                        collections.typeNote(next, for: placement.id)
                    }
                }
                .onChange(of: noteFocused) { _, focused in
                    if !focused { collections.commitPendingGesture() }
                }
                .onSubmit { collections.commitPendingGesture() }
                .onDisappear { collections.commitPendingGesture() }
                .accessibilityLabel("Private note")
                .accessibilityIdentifier("lutty.collections.picture.note")
        }
    }

    private func syncNoteDraft(to placement: CollectionPlacement) {
        notePlacementID.value = placement.id
        noteDraft.value = placement.note
    }

    @ViewBuilder
    private func showsEditsControl(for selected: [CollectionPlacement], in collection: MediaCollection) -> some View {
        let uniqueSources = Set(selected.map(\.sourceID))
        let allWithEdits = selected.allSatisfy(\.showsEdits)
        let allOriginal = selected.allSatisfy { !$0.showsEdits }
        let selectionValue: Bool? = allWithEdits ? true : (allOriginal ? false : nil)

        VStack(alignment: .leading, spacing: 4) {
            if uniqueSources.count == 1, let sourceID = uniqueSources.first,
               let source = collection.sources.first(where: { $0.id == sourceID }),
               source.kind == .film, case let count = collection.placements.count(where: { $0.sourceID == sourceID }), count > 1 {
                Text("Changes all \(count) pictures from \(source.name)")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LuttySegments(
                title: "Show",
                selection: Binding<Bool?>(
                    get: { selectionValue },
                    set: { next in
                        guard let next else { return }
                        if uniqueSources.count == 1, let sourceID = uniqueSources.first,
                           collection.sources.first(where: { $0.id == sourceID })?.kind == .film {
                            collections.setShowsEdits(next, forSourceID: sourceID)
                        } else {
                            collections.setShowsEdits(next, forPlacementIDs: Set(selected.map(\.id)))
                        }
                    }
                ),
                choices: [
                    LuttyChoice(Optional(true), "With Edits"),
                    LuttyChoice(Optional(false), "Original"),
                ],
                showsTitle: true,
                detail: { choice in
                    choice == true
                        ? "Draw with the edits you made in Lutty."
                        : "Draw directly from the original file, without Lutty edits."
                }
            )
            .accessibilityIdentifier("lutty.collections.picture.showsEdits")
        }
    }

    // MARK: 2. Looks

    private func looksSection(_ collection: MediaCollection) -> some View {
        let selected = collections.selectedPlacements
        let total = collection.placements.count
        let summary: String? = {
            if let look = collection.look {
                return look.lut?.lastPathComponent ?? look.style.capitalized
            }
            return nil
        }()

        return LuttyDisclosure("Looks", id: "media.collections.looks", detail: summary) {
            // Level 1: Film / Source Look
            filmLookBlock(selected: selected, in: collection, total: total)

            LuttyDivider()

            // Level 2: Collection Look
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(spacing: 6) {
                    Text("COLLECTION · \(collection.name.uppercased())")
                        .font(LuttyTheme.eyebrowFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text(scopeCount(matching: collection.placements.count { $0.collectionLook == nil }, of: total))
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }

                FrameLookLayerControl(
                    title: "Collection",
                    look: collection.look,
                    detail: "Goes on after the film look, over every picture in “\(collection.name)”.",
                    identifier: "lutty.collections.looks.collection",
                    onChange: { look, live in
                        collections.updateCollectionLook(look, live: live)
                    },
                    onCommit: {
                        collections.commitPendingGesture()
                    }
                )
            }

            // Level 3: Per-Picture Override
            if !selected.isEmpty {
                LuttyDivider()
                placementOverrideBlock(selected: selected, in: collection)
            }
        }
    }

    @ViewBuilder
    private func filmLookBlock(selected: [CollectionPlacement], in collection: MediaCollection, total: Int) -> some View {
        let sourceIDs = Array(Set(selected.map(\.sourceID)))
        if sourceIDs.count == 1, let sourceID = sourceIDs.first,
           let source = collection.sources.first(where: { $0.id == sourceID }) {
            let following = collection.placements.count { $0.sourceID == sourceID && $0.look == nil }
            let kindWord = source.kind == .film ? "FILM" : "PHOTO"
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(spacing: 6) {
                    Text("\(kindWord) · \(source.name.uppercased())")
                        .font(LuttyTheme.eyebrowFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(scopeCount(matching: following, of: total))
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                }

                FrameLookLayerControl(
                    title: source.kind == .film ? "Film" : "Photo",
                    look: source.look,
                    detail: "Shared by every picture from \(source.name) in this collection.",
                    identifier: "lutty.collections.looks.source",
                    onChange: { look, live in
                        collections.updateFilmLook(look, forSourceID: sourceID, live: live)
                    },
                    onCommit: {
                        collections.commitPendingGesture()
                    }
                )
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("FILM")
                    .font(LuttyTheme.eyebrowFont)
                    .foregroundStyle(LuttyTheme.secondary)
                LuttyRowNote(
                    sourceIDs.isEmpty
                        ? "Select a picture to adjust its film’s shared look."
                        : "Selection spans \(sourceIDs.count) files. Select pictures from one file to change its shared look."
                )
            }
        }
    }

    private func placementOverrideBlock(selected: [CollectionPlacement], in collection: MediaCollection) -> some View {
        let ids = Set(selected.map(\.id))
        let hasOverride = selected.contains { $0.look != nil || $0.collectionLook != nil }
        let heading: String = if selected.count == 1, let first = selected.first,
            let index = collection.placements.firstIndex(where: { $0.id == first.id }) {
            "Only picture \(index + 1)"
        } else {
            "Only these \(selected.count) pictures"
        }

        let photosOnly = selected.allSatisfy { collection.source(of: $0)?.kind == .photo }
        let sourceWord = photosOnly ? "Photo" : "Film"
        let these = selected.count == 1 ? "this picture" : "these \(selected.count) pictures"
        let filmOverride = sharedLook(selected.map(\.look))
        let collectionOverride = sharedLook(selected.map(\.collectionLook))

        return VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(spacing: 6) {
                Text(heading)
                    .font(LuttyTheme.eyebrowFont)
                    .textCase(.uppercase)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 4)
                if hasOverride {
                    Text("Changed")
                        .font(LuttyTheme.captionFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.accent)
                    LuttyIconButton(
                        title: "Use the Shared Looks",
                        systemImage: "arrow.counterclockwise",
                        detail: "Removes the looks chosen only for \(these), so the \(sourceWord) and Collection looks apply again.",
                        showsTitle: false
                    ) {
                        collections.resetPlacementLooks(for: ids)
                    }
                    .accessibilityIdentifier("lutty.collections.looks.resetOverride")
                }
            }

            FrameLookLayerControl(
                title: sourceWord,
                look: filmOverride.mixed ? nil : filmOverride.value,
                inheritedTitle: "Same as \(sourceWord)",
                isMixed: filmOverride.mixed,
                detail: "Replaces the \(sourceWord) look for only \(these).",
                identifier: "lutty.collections.looks.overrideFilm",
                onChange: { look, live in
                    collections.updatePlacementFilmLook(look, for: ids, live: live)
                },
                onCommit: {
                    collections.commitPendingGesture()
                }
            )

            FrameLookLayerControl(
                title: "Collection",
                look: collectionOverride.mixed ? nil : collectionOverride.value,
                inheritedTitle: "Same as Collection",
                isMixed: collectionOverride.mixed,
                detail: "Replaces the Collection look for only \(these).",
                identifier: "lutty.collections.looks.overrideCollection",
                onChange: { look, live in
                    collections.updatePlacementCollectionLook(look, for: ids, live: live)
                },
                onCommit: {
                    collections.commitPendingGesture()
                }
            )
        }
    }

    // MARK: 3. Save As

    private var saveAsSection: some View {
        let folderName = collections.resolvedExportDirectory?.lastPathComponent ?? "Exports"
        return LuttyDisclosure("Save As", id: "media.collections.saveAs",
                               detail: collections.output == .proof ? "PDF" : collections.format.title) {
            LuttySegments(
                title: "Save",
                selection: $collections.output,
                choices: CollectionsController.Output.allCases.map { LuttyChoice($0, $0.rawValue) },
                showsTitle: true,
                detail: { output in
                    output == .pictures
                        ? "Saves every picture as its own full-size file."
                        : "Saves one PDF to look through or share. It isn’t meant for a printer."
                }
            )
            .accessibilityIdentifier("lutty.collections.saveAs.output")

            if collections.output == .proof { proofControls } else { pictureControls }

            LuttyFormRow("Folder") {
                HStack(spacing: 6) {
                    Text(folderName)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .optionTooltip("Export Folder", detail: collections.resolvedExportDirectory?.path ?? folderName)
                    Spacer(minLength: 4)
                    Button("Choose…") {
                        collections.chooseDestinationDirectoryPanel()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip("Choose Folder", detail: "Choose where the pictures or the proof are saved.")
                    .accessibilityIdentifier("lutty.collections.saveAs.chooseFolder")
                }
            }
        }
        .onChange(of: collections.output) { collections.saveViewState() }
        .onChange(of: collections.format) { collections.saveViewState() }
        .onChange(of: collections.includeContactSheet) { collections.saveViewState() }
        .sheet(item: $collections.pageStyleSheet) { sheet in
            CollectionPageStyleSheetHost(collections: collections, sheet: sheet)
        }
    }

    @ViewBuilder
    private var pictureControls: some View {
        LuttySegments(
            title: "Format",
            selection: $collections.format,
            choices: FrameOutputFormat.allCases.map { LuttyChoice($0, $0.title) },
            showsTitle: true,
            detail: { format in
                format == .png
                    ? "Lossless PNG files at full resolution."
                    : "Smaller JPEG files at full resolution."
            }
        )
        .accessibilityIdentifier("lutty.collections.saveAs.format")

        Toggle("Add a contact sheet", isOn: $collections.includeContactSheet)
            .optionTooltip(
                "Add a Contact Sheet",
                detail: "Also saves a numbered contact sheet beside the exported pictures."
            )
            .accessibilityIdentifier("lutty.collections.saveAs.contactSheet")
    }

    @ViewBuilder
    private var proofControls: some View {
        let style = collections.activePageStyle

        if let loadError = collections.pageStylesLoadError {
            LuttyBanner(
                severity: .warning,
                title: "Saved page styles can’t be read",
                message: FailureText.plain(loadError),
                dismissal: .whileTrue("Clears when the saved page styles file can be read.")
            )
            .accessibilityIdentifier("lutty.collections.saveAs.pageStyleError")
        }

        pageStyleRow
            .onAppear { collections.refreshSavedPageStyles() }

        LuttyPicker(
            "Page",
            selection: Binding(
                get: { style.page },
                set: { collections.setProofPage($0) }
            ),
            choices: CollectionProofOptions.Page.allCases.map { LuttyChoice($0, $0.title) }
        )
        .optionTooltip("Page", detail: "The size of each page in the PDF.")
        .accessibilityIdentifier("lutty.collections.saveAs.page")

        if style.page != .square {
            LuttySegments(
                title: "Orientation",
                selection: Binding(
                    get: { style.isPortrait },
                    set: { collections.setProofPortrait($0) }
                ),
                choices: [LuttyChoice(false, "Landscape"), LuttyChoice(true, "Portrait")],
                showsTitle: true,
                detail: { $0 ? "Pages are taller than they are wide." : "Pages are wider than they are tall." }
            )
            .accessibilityIdentifier("lutty.collections.saveAs.orientation")
        }

        LuttySegments(
            title: "Layout",
            selection: Binding(
                get: { style.layout.kind },
                set: { collections.setProofLayout($0) }
            ),
            choices: CollectionPageLayout.Kind.allCases.map { LuttyChoice($0, $0.displayTitle) },
            showsTitle: true,
            detail: { kind in
                switch kind {
                case .single: "One picture on each page."
                case .pair: "Two pictures side by side on landscape or square pages, or stacked on portrait pages."
                case .contactSheet: "A grid of pictures on each page, sized to the page’s shape."
                }
            }
        )
        .accessibilityIdentifier("lutty.collections.saveAs.layout")

        if case .contactSheet(let columns) = style.layout {
            LuttySlider(
                title: "Columns",
                value: Binding(
                    get: { Double(columns) },
                    set: { collections.setProofContactSheetColumns(Int($0.rounded()), live: true) }
                ),
                range: Double(CollectionPageLayout.contactSheetColumns.lowerBound)...Double(CollectionPageLayout.contactSheetColumns.upperBound),
                step: 1,
                readout: "\(columns)",
                resetTo: Double(CollectionPageLayout.defaultContactSheetColumns),
                accessibilityValue: "\(columns) columns",
                onEditingChanged: { editing in
                    if !editing { collections.commitPendingGesture() }
                }
            )
            .accessibilityIdentifier("lutty.collections.saveAs.columns")
        }

        LuttySegments(
            title: "Fit",
            selection: Binding(
                get: { style.fills },
                set: { collections.setProofFills($0) }
            ),
            choices: [
                LuttyChoice(false, "Fit"),
                LuttyChoice(true, "Fill"),
            ],
            showsTitle: true,
            detail: { fills in
                fills
                    ? "Fills each space and crops the edges. Drag a picture in the preview to set its focal point."
                    : "Fits the whole picture inside its space without cropping."
            }
        )
        .accessibilityIdentifier("lutty.collections.saveAs.fit")

        if style.fills, let collection = collections.activeCollection {
            focalPointControls(in: collection)
        }

        LuttySlider(
            title: "Margin",
            value: Binding(
                get: { style.margin },
                set: { collections.setProofMargin($0, live: true) }
            ),
            range: CollectionProofOptions.margins,
            step: 1,
            readout: String(format: "%.0f mm", style.margin),
            resetTo: CollectionPageStyle.defaultMargin,
            onEditingChanged: { editing in
                if !editing { collections.commitPendingGesture() }
            }
        )
        .accessibilityIdentifier("lutty.collections.saveAs.margin")

        Toggle(
            "Add captions",
            isOn: Binding(
                get: { style.captioned },
                set: { collections.setProofCaptioned($0) }
            )
        )
        .optionTooltip("Add Captions", detail: "Puts each picture’s number, file name and time beneath it.")
        .accessibilityLabel("Add captions")
        .accessibilityIdentifier("lutty.collections.saveAs.captions")

        Toggle(
            "Add credits",
            isOn: Binding(
                get: { style.credited },
                set: { collections.setProofCredited($0) }
            )
        )
        .optionTooltip(
            "Add Credits",
            detail: "Draws each film’s saved title and active subtitles on its frames. Private notes are never printed."
        )
        .accessibilityLabel("Add credits")
        .accessibilityIdentifier("lutty.collections.saveAs.credits")

        if style.credited, !collections.activeCollectionHasCredits {
            LuttyRowNote("No films in this collection have a saved title or subtitles yet.")
        }
    }

    @ViewBuilder
    private func focalPointControls(in collection: MediaCollection) -> some View {
        let selected = collections.selectedPlacements
        if selected.count == 1, let placement = selected.first,
           let index = collection.placements.firstIndex(where: { $0.id == placement.id }) {
            let focal = placement.focalPoint ?? .centre
            VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                HStack(spacing: 6) {
                    Text("Focal point · picture \(index + 1)")
                        .font(LuttyTheme.eyebrowFont)
                        .textCase(.uppercase)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Centre",
                        systemImage: "arrow.counterclockwise",
                        detail: "Resets this picture’s focal point to the centre.",
                        showsTitle: true
                    ) {
                        collections.resetFocalPoint(for: placement.id)
                    }
                    .luttyDisabled(reason: focal.isCentre ? "Already centred." : nil, title: "Centre")
                    .accessibilityIdentifier("lutty.collections.saveAs.focalCentre")
                }

                LuttyInlineSliderRow(
                    title: "Horizontal",
                    value: Binding(
                        get: { focal.x * 100 },
                        set: {
                            collections.setFocalPoint(
                                CollectionFocalPoint(x: $0 / 100, y: focal.y),
                                for: placement.id,
                                live: true
                            )
                        }
                    ),
                    range: 0...100,
                    resetTo: 50,
                    step: 1,
                    readout: { "\(Int($0.rounded()))%" },
                    accessibilityTitle: "Focal point horizontal",
                    onEditingChanged: { editing in
                        if !editing { collections.commitPendingGesture() }
                    }
                )
                .accessibilityIdentifier("lutty.collections.saveAs.focalX")

                LuttyInlineSliderRow(
                    title: "Vertical",
                    value: Binding(
                        get: { focal.y * 100 },
                        set: {
                            collections.setFocalPoint(
                                CollectionFocalPoint(x: focal.x, y: $0 / 100),
                                for: placement.id,
                                live: true
                            )
                        }
                    ),
                    range: 0...100,
                    resetTo: 50,
                    step: 1,
                    readout: { "\(Int($0.rounded()))%" },
                    accessibilityTitle: "Focal point vertical",
                    onEditingChanged: { editing in
                        if !editing { collections.commitPendingGesture() }
                    }
                )
                .accessibilityIdentifier("lutty.collections.saveAs.focalY")
            }
        } else {
            LuttyRowNote("Select one picture to adjust its focal point, or drag it in the proof preview.")
        }
    }

    private var pageStyleRow: some View {
        let savedStyles = collections.savedPageStyles
        let matching = collections.matchingSavedPageStyle
        let menuTitle: String = if let matching {
            matching.name
        } else if collections.canResetPageStyle {
            "Custom"
        } else {
            "Default"
        }

        return LuttyFormRow("Page style", field: true) {
            LuttyTitleMenu(
                menuTitle,
                isActive: matching != nil,
                fillsWidth: true,
                detail: "Apply a saved page style, save these page settings for other projects, or reset to the defaults.",
                accessibilityLabel: "Page style, \(menuTitle)"
            ) {
                if !savedStyles.isEmpty {
                    ForEach(savedStyles) { saved in
                        Button {
                            collections.requestApplyPageStyle(saved)
                        } label: {
                            let label = "\(saved.name) — \(saved.style.summary)"
                            if matching?.name == saved.name {
                                Label(label, systemImage: "checkmark")
                            } else {
                                Text(label)
                            }
                        }
                    }
                    Divider()
                }

                Button("Save as Page Style…", systemImage: "square.and.arrow.down") {
                    collections.promptSavePageStyle()
                }
                .disabled(collections.pageStylesLoadError != nil)

                if savedStyles.count == 1, let only = savedStyles.first {
                    Button("Rename…", systemImage: "pencil") {
                        collections.promptRenamePageStyle(only)
                    }
                    .disabled(collections.pageStylesLoadError != nil)

                    Button("Remove…", systemImage: "trash", role: .destructive) {
                        collections.promptRemovePageStyle(only)
                    }
                    .disabled(collections.pageStylesLoadError != nil)
                } else if savedStyles.count > 1 {
                    Menu("Rename…") {
                        ForEach(savedStyles) { saved in
                            Button(saved.name) {
                                collections.promptRenamePageStyle(saved)
                            }
                        }
                    }
                    .disabled(collections.pageStylesLoadError != nil)

                    Menu("Remove…") {
                        ForEach(savedStyles) { saved in
                            Button(saved.name, role: .destructive) {
                                collections.promptRemovePageStyle(saved)
                            }
                        }
                    }
                    .disabled(collections.pageStylesLoadError != nil)
                }

                Divider()

                Button("Reset to Defaults", systemImage: "arrow.counterclockwise") {
                    collections.resetPageStyleToDefaults()
                }
                .disabled(!collections.canResetPageStyle)
            }
            .accessibilityIdentifier("lutty.collections.saveAs.pageStyle")
        }
    }

    // MARK: Helpers

    private func sharedRating(for placements: [CollectionPlacement]) -> Int {
        let unique = Set(placements.map(\.rating))
        return unique.count == 1 ? (unique.first ?? 0) : 0
    }

    private func hasMixedRating(_ placements: [CollectionPlacement]) -> Bool {
        Set(placements.map(\.rating)).count > 1
    }

    private func sharedLook(_ values: [FrameLook?]) -> (value: FrameLook?, mixed: Bool) {
        guard let first = values.first else { return (nil, false) }
        let mixed = values.dropFirst().contains { $0 != first }
        return (first, mixed)
    }

    private func scopeCount(matching: Int, of total: Int) -> String {
        "\(matching) of \(total) \(total == 1 ? "picture" : "pictures")"
    }
}

// MARK: - Stars Control

@MainActor
private struct CollectionStarsRow: View {
    let rating: Int
    let isMixed: Bool
    let onRate: (Int) -> Void

    var body: some View {
        LuttyFormRow("Stars") {
            HStack(spacing: 2) {
                ForEach(1...5, id: \.self) { star in
                    let filled = !isMixed && star <= rating
                    Button {
                        onRate(rating == star && !isMixed ? 0 : star)
                    } label: {
                        Image(systemName: filled ? "star.fill" : "star")
                            .font(LuttyTheme.iconSmallFont)
                            .foregroundStyle(filled ? LuttyTheme.warning : LuttyTheme.secondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(
                        star == 1 ? "1 Star" : "\(star) Stars",
                        detail: "Rate \(star) \(star == 1 ? "star" : "stars"). Click the current star again to clear."
                    )
                    .accessibilityLabel(star == 1 ? "1 star" : "\(star) stars")
                    .accessibilityAddTraits(filled ? .isSelected : [])
                    .accessibilityIdentifier("lutty.collections.stars.\(star)")
                }
                if isMixed {
                    Text("Mixed")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
                Spacer(minLength: 0)
            }
        }
    }
}
