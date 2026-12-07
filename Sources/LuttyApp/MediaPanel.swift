import AppKit
import LuttyCore
import SwiftUI

@Observable @MainActor
final class MediaPosters {
    var images: [URL: CGImage] = [:]
    private(set) var revision = 0

    func reset() {
        images.removeAll()
        revision += 1
    }
}

enum MediaKind: String, CaseIterable {
    case all = "All", still = "Stills", video = "Video"

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .still: "photo"
        case .video: "film"
        }
    }

    var filterKind: LibraryFilter.Kind {
        switch self {
        case .all: .all
        case .still: .still
        case .video: .video
        }
    }
}
enum MediaSort: String, CaseIterable {
    case name = "Name", modified = "Modified", captured = "Captured", duration = "Duration", size = "Size",
         interest = "Score", burst = "Burst", moments = "Moments", relevance = "Relevance"

    static var score: MediaSort { .interest }
}

struct MediaPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var settings = LuttySettings.shared
    /// Saved place names and lookup progress, for Group: Place's status and place search. Reads never start a lookup.
    @ObservedObject private var placeNames: PlaceNameStore
    /// Cull mode (plan 51): the mode switch, its section and the folder grid's stacks.
    @ObservedObject private var cull: CullController
    /// Clip-version stacks (plan 53): duplicate & trim stacks, confirmation status, and Reject Flagged.
    @ObservedObject private var versions: MediaVersionsController
    /// Automatic Moments (plan 54): cached signal lookup, analysis progress, and heat strips.
    @ObservedObject private var moments: MomentsController
    /// Visual similarity search (plan 50 Stage 1): Find Similar via Apple Vision.
    @ObservedObject private var semantic: SemanticSearchController
    /// Observed so Selection's Copy / Paste Edits buttons reflect pasteboard availability live (`UX-039`).
    @ObservedObject private var clipboard = EditClipboard.shared
    @FocusState private var searchFocused: Bool

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _placeNames = ObservedObject(wrappedValue: workspace.placeNames)
        _cull = ObservedObject(wrappedValue: workspace.cull)
        _versions = ObservedObject(wrappedValue: workspace.versions)
        _moments = ObservedObject(wrappedValue: workspace.moments)
        _semantic = ObservedObject(wrappedValue: workspace.semantic)
    }

    var body: some View {
        // section-inventory: header. Primary import actions stay pinned directly below the masthead (UX-034 / UXP-2).
        HStack(spacing: 8) {
            LuttyIconButton(
                title: "Open Folder…",
                systemImage: "folder",
                detail: "Open a folder of photos and videos to browse, cull and edit.",
                shortcut: .openFolder,
                showsTitle: true,
                action: workspace.openFolder
            )
            .accessibilityIdentifier("lutty.media.header.openFolder")
            LuttyIconButton(
                title: "Add Files…",
                systemImage: "plus",
                detail: "Choose individual photos or videos from disk to add to the library.",
                shortcut: .importMedia,
                showsTitle: true,
                action: workspace.importMedia
            )
            .accessibilityIdentifier("lutty.media.header.addFiles")
            Spacer(minLength: 0)
        }
        missingMediaSection
        if cull.isCullMode {
            LuttyDisclosure("Cull", id: "media.cull", systemImage: "checkmark.rectangle.stack",
                            detail: cull.progress.running ? "\(cull.progress.completed)/\(cull.progress.total)" : nil,
                            busy: cull.progress.running) {
                CullInspectorControls(workspace: workspace, cull: cull)
            }
        }
        librarySection
        searchFilterSection
        folderSection
        LuttyDisclosure("Selection", id: "media.selection",
                        detail: "\(workspace.batchSelection.count) of \(workspace.shownMedia.count) shown") {
            selectionControls
        }
        .resetAction(title: "Clear Selection",
                     detail: "Deselect every file in the selection.",
                     disabled: workspace.batchSelection.isEmpty,
                     shortcut: .clearSelection) {
            workspace.clearSelection()
        }
        if workspace.selection != nil {
            MediaInfoSection(workspace: workspace)
        }
        MomentsInspectorSection(workspace: workspace, moments: moments)
        examplesSection
    }

    @ViewBuilder private var missingMediaSection: some View {
        if !workspace.missingFiles.isEmpty {
            LuttyDisclosure("Missing Media", id: "media.missing", systemImage: "exclamationmark.triangle.fill",
                            detail: "\(workspace.missingFiles.count)") {
                HStack(spacing: 8) {
                    LuttyIconButton(
                        title: workspace.checkingMissingFiles ? "Checking…" : "Check Missing Media",
                        systemImage: "magnifyingglass",
                        detail: "Scan all tracked library entries for missing or moved files, skipping unmounted volumes.",
                        showsTitle: true,
                        action: workspace.checkAllMissingFiles
                    )
                    .disabled(workspace.checkingMissingFiles || !workspace.saveEnabled)
                    .accessibilityIdentifier("lutty.media.missing.checkAll")
                    Spacer(minLength: 0)
                    if workspace.missingFiles.count > 1 {
                        ClearMissingMediaButton(workspace: workspace)
                    }
                }
                ForEach(workspace.missingFiles, id: \.self) { url in
                    MissingMediaRow(workspace: workspace, url: url)
                }
            }
        }
    }

    private var librarySection: some View {
        LuttyDisclosure("Library", id: "media.library", detail: librarySummaryDetail,
                        revealed: workspace.matroskaOpenFailed) {
            if workspace.currentFolder == nil && !workspace.examples.isEmpty && workspace.showExamples {
                LuttyRowNote("Practising on Lutty examples — use Open Folder above for yours.")
                    .accessibilityIdentifier("lutty.media.library.examplesNotice")
            }
            PhotosImportControl(workspace: workspace) {
                if !workspace.recentFolders.isEmpty {
                    LuttyIconMenu(title: "Recent Folders", systemImage: "clock.arrow.circlepath",
                                  detail: "Reopen a recently used folder.") {
                        ForEach(workspace.recentFolders, id: \.self) { url in
                            Button(url.lastPathComponent) { workspace.openFolder(url) }
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            if workspace.matroskaOpenFailed {
                LuttyIconButton(
                    title: "Retry Opening MKV",
                    systemImage: "arrow.clockwise",
                    detail: "Retry reading the Matroska file with FFmpeg.",
                    action: workspace.retryMatroska
                )
            }
            LuttyDisclosure("Folder Settings", id: "media.library.settings",
                            detail: folderSettingsDetail,
                            level: .group) {
                Toggle("Include Subfolders", isOn: $workspace.includeSubfolders)
                    .onChange(of: workspace.includeSubfolders) { workspace.rescanFolder() }
                FolderEnhanceToggle(workspace: workspace)
                    .paletteTarget(.folderEnhance)
                FolderAnalyzeToggle(workspace: workspace)
                    .paletteTarget(.folderAnalyze)
            }
        }
    }

    private var searchFilterSection: some View {
        LuttyDisclosure("Search & Filter", id: "media.filter") {
            LuttySearchField("Search filenames or places", text: $workspace.mediaSearch, focusBinding: $searchFocused)
                .onAppear {
                    // A search-focus request that opened this section is consumed once the field is mounted.
                    guard workspace.searchFocusRequest?.target == .mediaInspector else { return }
                    workspace.searchFocusRequest = nil
                    DispatchQueue.main.async { searchFocused = true }
                }
            if semantic.isTextSearchAvailable,
               semantic.isIndexing || !workspace.mediaSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                semanticIndexStatusCaption
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                Button {
                    if let selected = workspace.selection {
                        semantic.findSimilar(to: selected)
                    }
                } label: {
                    Label("Find Similar", systemImage: "sparkles")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(LuttyButtonStyle(prominent: semantic.similarAnchor != nil))
                .disabled(workspace.selection == nil)
                .optionTooltip(
                    "Find Similar",
                    detail: workspace.selection == nil
                        ? "Select a photo or video first."
                        : "Show photos and clips visually similar to the selected item.",
                    action: .findSimilar
                )
                .accessibilityLabel("Find similar media")
                .accessibilityIdentifier("lutty.media.filter.findSimilar")

                Spacer(minLength: 0)
            }
            if let anchor = semantic.similarAnchor {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                            .accessibilityHidden(true)
                        Text("Similar to \(anchor.lastPathComponent)")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if semantic.isFinding {
                            ProgressView()
                                .controlSize(.small)
                                .accessibilityLabel("Finding similar media")
                        }
                        Button {
                            semantic.clearSimilar()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear similarity filter")
                        .optionTooltip("Clear Similar", detail: "Clear visual similarity ranking and restore the previous sort order.")
                        .accessibilityIdentifier("lutty.media.filter.clearSimilar")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background {
                        LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("lutty.media.filter.similarChip")

                    Text("Visual similarity via Apple Vision")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                }
            }
            LuttySegments(
                title: "Media kind",
                selection: $workspace.mediaKind,
                choices: MediaKind.allCases.map { .init($0, $0.rawValue) },
                showsTitle: true,
                symbol: { $0.symbol },
                detail: { kind in
                    switch kind {
                    case .all: "Show all photos and videos in the folder."
                    case .still: "Show only photos and still images."
                    case .video: "Show only video clips."
                    }
                }
            )
            MediaSortPicker(workspace: workspace)
                .paletteTarget(.mediaSort)
            MediaGroupPicker(workspace: workspace)
                .paletteTarget(.mediaGroup)
            if workspace.mediaGroup == .place && !settings.lookUpPlaceNames {
                PlaceNameLookupPrompt(settings: settings)
            } else if workspace.mediaGroup == .place && placeNames.isResolving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up place names…").foregroundStyle(LuttyTheme.secondary)
                }
                .font(LuttyTheme.secondaryFont)
                .accessibilityElement(children: .combine)
            }
            LuttyDisclosure("More Filters", id: "media.search.moreFilters",
                            detail: moreFiltersDetail,
                            level: .group,
                            revealed: hasActiveMetadataFilters) {
                if !cull.isCullMode {
                    LuttyPicker(
                        "Mark",
                        selection: Binding(
                            get: { workspace.workflow.mediaMarkFilter },
                            set: { workspace.workflow.mediaMarkFilter = $0 }
                        ),
                        choices: [.init(nil, "All")] + MediaMark.allCases.map { .init($0, $0.title) },
                        isActive: workspace.workflow.mediaMarkFilter != nil
                    )
                }
                MediaFilterControls(workspace: workspace)
                    .paletteTarget(.mediaFilter)
            }
        }
        .resetAction(title: "Clear Filters",
                     detail: "Clear search text, kind, mark, metadata filters and Cull filter.",
                     disabled: !workspace.activeFiltersIncludeCull) {
            workspace.clearAllMediaFilters()
        }
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .mediaInspector else { return }
            if LuttySettings.shared.isSectionExpanded("media.filter", default: LuttySectionRegistry.defaultExpanded) {
                workspace.searchFocusRequest = nil
                // After this update, so a field whose inspector has just appeared is in its window.
                DispatchQueue.main.async { searchFocused = true }
            } else {
                // Asking for the search field opens its section, as a choice the person made. The field consumes
                // the request when it appears.
                LuttySectionRegistry.open("media.filter")
            }
        }
    }

    private var folderSection: some View {
        let exampleSet = Set(workspace.examples)
        let allFolderMedia = workspace.media.filter { !exampleSet.contains($0) }
        let folderMedia = workspace.visibleMedia.filter { !exampleSet.contains($0) }
        let filtering = !workspace.mediaFilter.isEmpty
        let hasFolderMedia = !allFolderMedia.isEmpty
        let folderShown = workspace.cullActive
            ? cull.tiles(for: folderMedia).map(\.url)
            : workspace.versionStackedURLs(for: folderMedia)
        let folderMatchedCount = workspace.cullActive
            ? cull.tiles(for: folderMedia, stacksEnabled: false).count
            : folderMedia.count
        let folderTitle = hasFolderMedia
            ? (workspace.currentFolder?.lastPathComponent ?? "Opened Media")
            : "Folder Catalogue"
        let folderDetail: String? = if !hasFolderMedia {
            nil
        } else if folderMatchedCount != allFolderMedia.count {
            "\(folderMatchedCount) of \(allFolderMedia.count)"
        } else {
            "\(allFolderMedia.count)"
        }
        let showsEmptyStatus = hasFolderMedia && (folderMedia.isEmpty || (workspace.cullActive && folderShown.isEmpty))
        return LuttyDisclosure(folderTitle, id: "media.folder", detail: folderDetail) {
            if !hasFolderMedia {
                LuttyEmptyState("Open Folder… or drag files here. Examples are below.",
                                title: "No folder open",
                                systemImage: "folder")
                    .accessibilityIdentifier("lutty.media.folder.empty")
            } else {
                if versions.confirming {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Confirming versions… \(versions.confirmedCount) of \(versions.totalToConfirm)")
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .font(LuttyTheme.secondaryFont)
                    .accessibilityElement(children: .combine)
                } else if workspace.mediaCatalogMetadataNeeded && !showsEmptyStatus {
                    MediaCatalogStatus(catalog: workspace.mediaCatalog,
                                       files: filtering ? allFolderMedia : folderMedia,
                                       filtering: filtering)
                }
                if showsEmptyStatus {
                    MediaFilterEmptyStatus(
                        workspace: workspace,
                        catalog: workspace.mediaCatalog,
                        cull: cull,
                        flagFilter: workspace.mediaFilter.flag
                    )
                } else if workspace.isHybridTextSearchActive {
                    let search = workspace.mediaSearch
                    let filenameMatches = folderMedia.filter { url in
                        let source = semantic.hybridMatchSource(
                            for: url,
                            matchesFilename: workspace.filenameOrPlaceMatches(url, search: search)
                        )
                        return source == .filename || source == .both
                    }
                    let visualMatches = folderMedia.filter { url in
                        let source = semantic.hybridMatchSource(
                            for: url,
                            matchesFilename: workspace.filenameOrPlaceMatches(url, search: search)
                        )
                        return source == .semantic
                    }
                    if !filenameMatches.isEmpty {
                        hybridMatchSubheading("Filename matches (\(filenameMatches.count))")
                        MediaTileGrid(workspace: workspace, cull: cull, versions: versions, urls: filenameMatches, shown: folderShown)
                    }
                    if !visualMatches.isEmpty {
                        hybridMatchSubheading("Visual matches (\(visualMatches.count))")
                        MediaTileGrid(workspace: workspace, cull: cull, versions: versions, urls: visualMatches, shown: folderShown)
                    }
                } else if let sections = workspace.mediaSections(folderMedia) {
                    ForEach(sections) { section in
                        MediaSectionHeader(workspace: workspace, collapse: workspace.mediaCatalog.collapse, section: section,
                                           unreadable: section.urls.filter { workspace.mediaCatalog.unreadable.contains($0) }.count)
                        MediaSectionGrid(workspace: workspace, collapse: workspace.mediaCatalog.collapse, section: section,
                                         shown: folderShown)
                    }
                } else {
                    MediaTileGrid(workspace: workspace, cull: cull, versions: versions, urls: folderMedia, shown: folderShown)
                }
            }
        }
        .accessory {
            if hasFolderMedia {
                MediaVersionsAccessory(workspace: workspace, versions: versions, hideStacksToggle: workspace.cullActive)
            }
        }
    }

    @ViewBuilder private var examplesSection: some View {
        let guidedExample = tutorialExample
        let visibleExamples = workspace.workflow.visibleMarkedMedia(workspace.visibleExamples)
        let examples = guidedExample.map { wanted in [wanted.url] + visibleExamples.filter { $0 != wanted.url } }
            ?? visibleExamples
        if !workspace.examples.isEmpty || workspace.hasBundledExamples {
            let cullExampleTiles = workspace.cullActive ? cull.tiles(for: examples) : []
            let matchedExampleCount = workspace.cullActive
                ? examples.count { cull.includes($0) }
                : examples.count
            let hiddenExamplesByCull = workspace.cullActive ? max(0, examples.count - matchedExampleCount) : 0
            let examplesDetail: String? = if workspace.examples.isEmpty {
                nil
            } else if workspace.cullActive && hiddenExamplesByCull > 0 {
                "\(hiddenExamplesByCull) hidden by the Cull filter"
            } else {
                "\(workspace.examples.count) bundled \(workspace.examples.count == 1 ? "example" : "examples")"
            }
            // Whether the section is open is a layout choice; whether Unify and the palette offer the examples is
            // `showExamples`, the toggle inside, so Collapse All and Reset UI never change what they offer.
            LuttyDisclosure("Examples", id: "media.examples",
                            detail: examplesDetail,
                            revealed: guidedExample != nil) {
                if workspace.examples.isEmpty {
                    Text("Try Lutty with bundled sample photos and videos. Examples stay out of your library until you load them.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LuttyIconButton(
                        title: "Load Examples",
                        systemImage: "photo.on.rectangle.angled",
                        detail: "Load Lutty's bundled sample photos and videos to try editing without opening a folder.",
                        prominent: true,
                        showsTitle: true
                    ) {
                        Task { await workspace.loadExamples() }
                    }
                    .accessibilityIdentifier("lutty.media.load-examples")
                } else {
                    Toggle("Offer Examples in Unify and Search", isOn: $workspace.showExamples)
                        .optionTooltip("Offer Examples in Unify and Search",
                                       detail: "List these examples in Unify and in the command palette's results.")
                    if workspace.cullActive && cullExampleTiles.isEmpty {
                        LuttyEmptyState("\(examples.count) \(examples.count == 1 ? "example" : "examples") hidden by the Cull filter.",
                                        systemImage: "line.3.horizontal.decrease.circle") {
                            LuttyIconButton(
                                title: "Clear Filters",
                                systemImage: "line.3.horizontal.decrease.circle",
                                detail: "Show every file in the library. The selection does not change.",
                                showsTitle: true,
                                action: workspace.clearAllMediaFilters
                            )
                        }
                    } else if !workspace.cullActive && examples.isEmpty {
                        LuttyRowNote("No example files match the current filter.")
                    } else {
                        MediaTileGrid(workspace: workspace, cull: cull, versions: versions,
                                      urls: examples, shown: nil, example: true, guidedExample: guidedExample)
                    }
                }
            }
        }
    }

    /// Library header count summary (`UX-034` / `UX-132`, Plan 100 `A2-01`).
    private var librarySummaryDetail: String? {
        let exampleSet = Set(workspace.examples)
        let userFileCount = workspace.media.count { !exampleSet.contains($0) }
        let styleCount = workspace.looks.count
        var parts: [String] = []
        if userFileCount > 0 {
            parts.append(userFileCount == 1 ? "1 file" : "\(userFileCount) files")
        } else if !workspace.examples.isEmpty {
            parts.append("\(workspace.examples.count) \(workspace.examples.count == 1 ? "example" : "examples")")
        }
        if styleCount > 0 {
            parts.append(styleCount == 1 ? "1 imported style" : "\(styleCount) imported styles")
        }
        if !workspace.missingFiles.isEmpty {
            parts.append("\(workspace.missingFiles.count) missing")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var folderSettingsDetail: String? {
        var active: [String] = []
        if workspace.includeSubfolders { active.append("Subfolders") }
        if workspace.folderEnhanceEnabled { active.append("Enhance") }
        if workspace.folderAnalyzeEnabled { active.append("Analyse") }
        return active.isEmpty ? nil : active.joined(separator: " · ")
    }

    private var activeMoreFiltersCount: Int {
        var count = 0
        if workspace.mediaFilter.orientation != .any { count += 1 }
        if workspace.mediaFilter.length != .any { count += 1 }
        if workspace.mediaFilter.flag != .any { count += 1 }
        if workspace.mediaFilter.moments != .any { count += 1 }
        if workspace.mediaFilter.hasAudio { count += 1 }
        if workspace.mediaFilter.hdr { count += 1 }
        if workspace.mediaFilter.hasLocation { count += 1 }
        if !cull.isCullMode && workspace.workflow.mediaMarkFilter != nil { count += 1 }
        return count
    }

    private var hasActiveMetadataFilters: Bool { activeMoreFiltersCount > 0 }

    private var moreFiltersDetail: String? {
        let count = activeMoreFiltersCount
        return count > 0 ? "\(count) on" : nil
    }

    /// The one selection: Copy/Paste Edits and quick selection commands. Header reset owns Clear Selection.
    @ViewBuilder private var selectionControls: some View {
        let _ = clipboard.pasteboardChangeCount
        let pasteTargets = workspace.editPasteTargets
        let canPaste = workspace.canPasteEdits && !pasteTargets.isEmpty
        let pasteDetail: String = if !workspace.canPasteEdits {
            "Copy edits from a photo or video first."
        } else if pasteTargets.isEmpty {
            "Select a file to paste edits onto."
        } else if !workspace.batchSelection.isEmpty,
                  let current = workspace.selection,
                  !workspace.batchSelection.contains(current) {
            "Paste copied edits to current file only (not in selection)."
        } else if pasteTargets.count == 1 {
            "Paste copied edits to the current file."
        } else {
            "Paste copied edits to \(pasteTargets.count) selected files."
        }

        HStack(spacing: LuttyTheme.rowSpacing) {
            LuttyIconButton(
                title: "Copy Edits",
                systemImage: "doc.on.doc",
                detail: workspace.selection == nil
                    ? "Select a file first."
                    : "Copy the current file's edits to paste onto other files.",
                shortcut: .copyEdits,
                showsTitle: true
            ) {
                workspace.copyEdits()
            }
            .disabled(workspace.selection == nil)
            .accessibilityIdentifier("lutty.media.selection.copyEdits")

            LuttyIconButton(
                title: "Paste Edits",
                systemImage: "doc.on.clipboard",
                detail: pasteDetail,
                shortcut: .pasteEdits,
                showsTitle: true
            ) {
                workspace.pasteEdits()
            }
            .disabled(!canPaste)
            .accessibilityIdentifier("lutty.media.selection.pasteEdits")

            Spacer(minLength: 0)

            LuttyIconButton(title: "Select Picks", systemImage: "flag.fill",
                            detail: "Select every file marked Pick, and only those.", action: workspace.selectPicks)
                .disabled(cull.summary.picks == 0)
            LuttyIconButton(title: "Select Shown", systemImage: "checklist",
                            detail: "Add every file shown to the selection.",
                            shortcut: .selectVisible, action: workspace.selectShown)
                .disabled(workspace.shownMedia.isEmpty)
        }
        .accessibilityIdentifier("lutty.media.selection")
        .accessibilityValue(workspace.selectionSummary)
    }

    /// Env-gated semantic index status caption shown only when `LUTTY_SEMANTIC_MODEL_DIR` is active
    /// and either indexing is running or a search query is active.
    private var semanticIndexStatusCaption: some View {
        HStack(spacing: 5) {
            switch semantic.indexState {
            case .indexing(let done, let total):
                ProgressView()
                    .controlSize(.mini)
                Text("Indexing \(done)/\(total)…")
            case .ready:
                Text("On-device index · \(semantic.indexedItemCount) \(semantic.indexedItemCount == 1 ? "item" : "items")")
            case .failed(let message):
                Text("Index unavailable · \(message)")
                    .lineLimit(1)
                    .truncationMode(.tail)
            case .idle:
                if semantic.isSearchingText {
                    ProgressView()
                        .controlSize(.mini)
                    Text("On-device index · \(semantic.indexedItemCount) \(semantic.indexedItemCount == 1 ? "item" : "items")")
                } else {
                    Text("On-device index · \(semantic.indexedItemCount) \(semantic.indexedItemCount == 1 ? "item" : "items")")
                }
            }
            Spacer(minLength: 0)
        }
        .font(LuttyTheme.captionFont)
        .foregroundStyle(LuttyTheme.secondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Semantic index status")
        .optionTooltip(
            "On-Device Search Index",
            detail: "Embeddings stay on this Mac. Manage in Settings › Models."
        )
        .accessibilityIdentifier("lutty.media.filter.semanticIndexStatus")
    }

    private func hybridMatchSubheading(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    /// The example an `example` step highlights: the step's named sample, else the kind's preferred example.
    private var tutorialExample: (url: URL, kind: TutorialExample)? {
        tutorials.example(in: workspace.examples)
    }
}

/// One group's tiles. It observes the collapse state so a header's collapse hides the tiles at once. Collapsing
/// hides the tiles only; their selection is kept.
private struct MediaSectionGrid: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var collapse: MediaSectionCollapse
    let section: MediaSection
    let shown: [URL]

    var body: some View {
        if !collapse.contains(section.id) {
            MediaTileGrid(workspace: workspace, cull: workspace.cull, versions: workspace.versions,
                          urls: section.urls, shown: shown)
        }
    }
}

/// The folder grid's tiles: every file, or in Cull mode on Media the cull filter's files with burst stacks,
/// or outside Cull mode with clip-version stacks when enabled.
private struct MediaTileGrid: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var cull: CullController
    @ObservedObject var versions: MediaVersionsController
    let urls: [URL]
    let shown: [URL]?
    var example = false
    var guidedExample: (url: URL, kind: TutorialExample)? = nil

    var body: some View {
        let librarySet = Set(workspace.media)
        let cullActive = workspace.cullActive
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            if cullActive {
                ForEach(cull.tiles(for: urls), id: \.url) { tile in
                    let mark = workspace.workflow.mark(for: tile.url)
                    let analysis = cull.analyses[tile.url]
                    let isBest = cull.isBest(tile.url)
                    let selectable = librarySet.contains(tile.url)
                    let guidedKind = guidedExample?.url == tile.url ? guidedExample?.kind : nil
                    if tile.isStackHead, let key = tile.groupKey {
                        MediaStackTile(count: tile.memberCount, badge: isBest ? .best : nil,
                                       expanded: tile.isExpanded,
                                       summary: CullBrowsing.stackSummary(count: tile.memberCount,
                                                                          isBest: isBest,
                                                                          mark: mark),
                                       kind: .burst,
                                       toggle: { cull.toggleExpanded(key) }) {
                            MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                      mark: mark, selectable: selectable, dimReject: mark == .reject,
                                      example: example, guidedKind: guidedKind, stackHead: true,
                                      shown: shown)
                        }
                    } else {
                        MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                  mark: mark, selectable: selectable, dimReject: mark == .reject,
                                  example: example, guidedKind: guidedKind, shown: shown)
                    }
                }
            } else if !example && versions.stacksEnabled {
                ForEach(versions.tiles(for: urls), id: \.url) { tile in
                    let mark = workspace.workflow.mark(for: tile.url)
                    let analysis = cull.analyses[tile.url]
                    let isBest = cull.isBest(tile.url)
                    let selectable = librarySet.contains(tile.url)
                    if tile.isStackHead, let key = tile.stackKey {
                        let stack = versions.stack(for: tile.url)
                        let confirmedTrims = stack?.members.filter(\.isConfirmedTrim).count ?? 0
                        let duplicates = stack.map { s in
                            s.members.filter { MediaVersions.isFlaggedDuplicate($0, in: s) }.count
                        } ?? 0
                        let badge: MediaStackBadge? = tile.isKeeper
                            ? .custom(title: "Keeper", systemImage: "film.stack", color: LuttyTheme.accent)
                            : nil
                        MediaStackTile(
                            count: tile.memberCount,
                            badge: badge,
                            expanded: tile.isExpanded,
                            summary: MediaVersions.stackSummary(
                                count: tile.memberCount,
                                keeperTitle: workspace.mediaTitle(stack?.keeperURL ?? tile.url),
                                mark: mark,
                                confirmedTrims: confirmedTrims,
                                duplicates: duplicates
                            ),
                            kind: .version,
                            toggle: { versions.toggleExpanded(key) }
                        ) {
                            MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                      mark: mark, selectable: selectable, stackHead: true, shown: shown)
                        }
                    } else {
                        MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                  mark: mark, selectable: selectable, versionMember: tile.member, shown: shown)
                    }
                }
            } else {
                ForEach(urls, id: \.self) { file in
                    let mark = workspace.workflow.mark(for: file)
                    MediaTile(workspace: workspace, url: file, analysis: cull.analyses[file],
                              isBest: cull.isBest(file), mark: mark, selectable: librarySet.contains(file),
                              dimReject: false, example: example,
                              guidedKind: guidedExample?.url == file ? guidedExample?.kind : nil,
                              versionMember: example ? nil : versions.member(for: file), shown: shown)
                }
            }
        }
    }
}

private struct MediaTile: View {
    @ObservedObject var workspace: Workspace
    let url: URL
    let analysis: CullAnalysis?
    let isBest: Bool
    let mark: MediaMark
    let selectable: Bool
    var dimReject = false
    var example = false
    var guidedKind: TutorialExample?
    /// The head of a collapsed or expanded burst or version stack, whose badge sits in the stack's pill.
    var stackHead = false
    /// Non-keeper version relation pill shown when a version stack is expanded or unstacked.
    var versionMember: MediaVersions.Member? = nil
    /// Displayed order for Shift-click range selection (excludes hidden collapsed stack members).
    var shown: [URL]? = nil

    var body: some View {
        let selected = selectable && workspace.batchSelection.contains(url)
        let current = workspace.selection == url
        let cullActive = workspace.cullActive
        let versionTooltipText = versionMember.map { MediaVersions.memberBadgeText($0) }
        Button {
            if example {
                workspace.openExample(url)
                if let guidedKind, workspace.selection == url {
                    workspace.tutorials.perform(.example(guidedKind), source: url)
                }
            } else {
                // A plain click shows the file; command toggles its selection and shift adds a range.
                let modifiers = MediaTileClick.modifiers()
                if let shown, modifiers.contains(.shift) {
                    workspace.toggleSelection(url, extends: true, shown: shown)
                    workspace.select(url)
                } else {
                    workspace.chooseMedia(url, modifiers: modifiers)
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.canvas)
                    if let thumbnail = workspace.posters.images[url] {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable().scaledToFill().frame(height: 55).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    } else {
                        Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .opacity(dimReject ? 0.55 : 1)
                .frame(height: 55)
                .overlay(alignment: .bottomLeading) {
                    if cullActive {
                        HStack(spacing: 3) {
                            if let analysis, !analysis.analysisFailed {
                                Text(CullBrowsing.displayScore(analysis))
                                    .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.black.opacity(0.72),
                                                in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                                    .accessibilityHidden(true)
                            } else if analysis == nil && workspace.cull.progress.running {
                                Text("…")
                                    .font(LuttyTheme.microFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.black.opacity(0.72),
                                                in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                                    .accessibilityLabel("Analysing")
                            }
                            if !stackHead, let versionMember {
                                MediaVersionMemberPill(member: versionMember)
                            }
                        }
                        .padding(3)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if GradeEngine.isVideo(url) {
                        if workspace.semanticLoaded,
                           let bestTime = workspace.semantic.bestTime(for: url),
                           let formatted = SemanticSearchController.formatTimestamp(bestTime) {
                            Text(formatted)
                                .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.white)
                                .lineLimit(1)
                                .fixedSize()
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(LuttyTheme.accent.opacity(0.88),
                                            in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                                .padding(3)
                                .allowsHitTesting(false)
                                .accessibilityLabel("Matched frame at \(formatted)")
                        } else {
                            MediaDurationBadge(catalog: workspace.mediaCatalog, url: url)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    if cullActive, GradeEngine.isVideo(url),
                       let bins = workspace.moments.interest(for: url, committed: workspace.clipMoments(for: url))?.heatBins,
                       !bins.isEmpty {
                        MomentHeatStripView(bins: bins)
                            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    }
                }
                .overlay {
                    if current {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .strokeBorder(LuttyTheme.primary, lineWidth: 1.5)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if selectable && !example { checkBadge(selected: selected) }
                }
                .overlay(alignment: .topLeading) {
                    if cullActive {
                        CullQualityBadges(analysis: analysis, isBest: !stackHead && isBest, compact: true)
                            .padding(3)
                    } else if !stackHead && isBest && mark == .unmarked {
                        Image(systemName: "star.fill")
                            .font(LuttyTheme.microFont.weight(.semibold))
                            .foregroundStyle(LuttyTheme.warning)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.7), in: Capsule())
                            .padding(3)
                            .accessibilityHidden(true)
                    }
                }
                HStack(spacing: 3) {
                    Text(workspace.mediaTitle(url)).lineLimit(2)
                        .opacity(dimReject ? 0.7 : 1)
                    if mark != .unmarked {
                        Image(systemName: mark.icon)
                            .foregroundStyle(mark == .pick ? LuttyTheme.success : LuttyTheme.error)
                            .accessibilityLabel(mark.title)
                    }
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
                // Room for the stack's count pill at the tile's bottom right.
                .padding(.trailing, stackHead ? 44 : 0)
            }
            .padding(6)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard workspace.tutorials.expected == nil else { return }
            workspace.openExample(url)
            workspace.page = .picture
        })
        .luttyContextMenu {
            CanonicalMediaThumbnailMenu.nsMenu(
                workspace: workspace,
                url: url,
                inCull: workspace.cullActive,
                selectable: selectable
            )
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, placeNames: workspace.placeNames,
                                    moments: workspace.moments,
                                    committedMoments: workspace.clipMoments(for: url),
                                    url: url, title: workspace.mediaTitle(url),
                                    detail: "\(url.lastPathComponent) · Double-click to open in Picture.",
                                    value: ([current ? "Current" : "", selected ? "Selected" : "",
                                             workspace.isEdited(url) ? "Edited" : "",
                                             versionTooltipText ?? ""]
                                        + (mark == .unmarked ? [] : [mark.title])
                                        + (analysis.map {
                                            [CullQualityBadges.description($0, isBest: isBest)]
                                        } ?? [])).filter { !$0.isEmpty }
                                        .joined(separator: ", ")))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
        .tutorialTarget(guidedKind.map(TutorialTarget.example))
    }

    /// Selects or deselects the file without changing the preview; shift adds a range, as in the tray.
    private func checkBadge(selected: Bool) -> some View {
        Button {
            workspace.toggleSelection(url, extends: MediaTileClick.modifiers().contains(.shift), shown: shown)
        } label: {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(selected ? Color.accentColor : .white)
                .background(Color.black.opacity(0.65), in: Circle())
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(selected ? "Deselect" : "Select"): \(workspace.mediaTitle(url))")
        .optionTooltip(
            selected ? "Deselect Item" : "Select Item",
            detail: "Toggle this file in the selection without changing the preview. Shift-click selects a range."
        )
    }
}

/// A one-click opt-in for place-name lookups, shown inside a section where a place view needs names: under Group
/// when it is Place, and in Info for a clip with a location. It says what is sent before anything is.
struct PlaceNameLookupPrompt: View {
    @ObservedObject var settings: LuttySettings
    /// Info's shorter form, without the heading.
    var compact = false

    var body: some View {
        let content = LuttyEmptyState(
            "Turning this on sends each clip location, rounded to about 100 m, to Apple to get its name.",
            title: compact ? nil : "Place names are off",
            systemImage: "mappin.slash"
        ) {
            // Prominent under Group: Place, where it is the section's next step; plain in Info, among the facts.
            LuttyIconButton(title: "Turn On Place Names", systemImage: "mappin.and.ellipse",
                            detail: "Look up and save names for clip locations. Turn it off in Settings › Editing › "
                                + "Place Names.",
                            prominent: !compact, showsTitle: true) {
                settings.lookUpPlaceNames = true
            }
            .accessibilityIdentifier("lutty.media.places.turnOn")
        }
        // The full form's visible heading already names the group; only the compact form, without one, needs a label.
        if compact {
            content.accessibilityLabel("Place names are off")
        } else {
            content
        }
    }
}

/// Destructive `Clear Missing` action with a confirmation popover (plan 58).
private struct ClearMissingMediaButton: View {
    @ObservedObject var workspace: Workspace
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var state = ConfirmationState()

    @MainActor private final class ConfirmationState: ObservableObject {
        @Published var confirming = false
    }

    var body: some View {
        LuttyIconButton(title: "Clear Missing", systemImage: "trash",
                        detail: "Forget all missing media entries and their orphaned saved state.",
                        role: .destructive, showsTitle: true) {
            state.confirming = true
        }
        .accessibilityIdentifier("lutty.media.missing.clear")
        .popover(isPresented: $state.confirming, arrowEdge: popoverEdge) {
            let total = workspace.missingFiles.count
            let editedCount = workspace.missingFiles.count(where: { workspace.hasSavedEdits(forMissing: $0) })
            let editNote = editedCount > 0
                ? " Saved edits, moments, and marks for \(editedCount == total ? "them" : "\(editedCount) edited \(editedCount == 1 ? "item" : "items")") will be permanently forgotten."
                : " Any orphaned saved state will be permanently forgotten."
            VStack(alignment: .leading, spacing: 10) {
                Text("Remove all \(total) missing media \(total == 1 ? "item" : "items")?\(editNote)")
                    .font(LuttyTheme.secondaryFont)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { state.confirming = false }
                        .keyboardShortcut(.cancelAction)
                    Button("Clear Missing", role: .destructive) {
                        state.confirming = false
                        workspace.clearMissingFiles()
                    }
                }
            }
            .padding(12)
            .frame(width: 280)
        }
    }
}

/// One missing media row with Relink and Remove; Remove confirms when saved edits, moments, or marks exist.
private struct MissingMediaRow: View {
    @ObservedObject var workspace: Workspace
    let url: URL
    @Environment(\.inspectorPopoverEdge) private var popoverEdge
    @StateObject private var state = ConfirmationState()

    @MainActor private final class ConfirmationState: ObservableObject {
        @Published var confirming = false
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(url.lastPathComponent).lineLimit(1)
                .optionTooltip(url.lastPathComponent, detail: url.path)
            Spacer(minLength: 0)
            LuttyIconButton(title: "Relink \(url.lastPathComponent)", systemImage: "link",
                            detail: "Locate a replacement for this missing file.") {
                workspace.relink(url)
            }
            LuttyIconButton(title: "Remove \(url.lastPathComponent)", systemImage: "xmark",
                            detail: "Forget this missing file and its orphaned saved state.",
                            role: .destructive) {
                if workspace.hasSavedEdits(forMissing: url) {
                    state.confirming = true
                } else {
                    workspace.dismissMissingFile(url)
                }
            }
            .popover(isPresented: $state.confirming, arrowEdge: popoverEdge) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Remove \(url.lastPathComponent) from Missing Media? Its saved edits, moments, and marks will be permanently forgotten.")
                        .font(LuttyTheme.secondaryFont)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button("Cancel") { state.confirming = false }
                            .keyboardShortcut(.cancelAction)
                        Button("Remove", role: .destructive) {
                            state.confirming = false
                            workspace.dismissMissingFile(url)
                        }
                    }
                }
                .padding(12)
                .frame(width: 280)
            }
        }
    }
}
