import AppKit
import LuttyCore
import SwiftUI
import LuttyUnify

/// One file's poster. Views observe the file they show, so a loaded poster redraws one tile, not the grid.
@Observable @MainActor
private final class MediaPosterSlot {
    var image: CGImage?
}

@Observable @MainActor
final class MediaPosters {
    /// Dictionary-style access to the posters, kept per file.
    @MainActor
    struct Images {
        fileprivate let posters: MediaPosters

        subscript(url: URL) -> CGImage? {
            get {
                // A reset replaces the slots, including those that never had an image, so readers must follow it.
                _ = posters.revision
                return posters.slot(for: url).image
            }
            nonmutating set { posters.set(newValue, for: url) }
        }

        var count: Int { posters.loadedCount }
    }

    /// One slot per file shown since the last `reset()`; slots hold no image once the poster cache evicts it.
    @ObservationIgnored private var slots: [URL: MediaPosterSlot] = [:]
    private var loadedCount = 0
    private(set) var revision = 0

    var images: Images { Images(posters: self) }

    func reset() {
        for slot in slots.values where slot.image != nil { slot.image = nil }
        slots.removeAll()
        loadedCount = 0
        revision += 1
    }

    private func set(_ image: CGImage?, for url: URL) {
        guard image != nil || slots[url] != nil else { return }
        let slot = slot(for: url)
        let change = (image == nil ? 0 : 1) - (slot.image == nil ? 0 : 1)
        slot.image = image
        if change != 0 { loadedCount += change }
    }

    private func slot(for url: URL) -> MediaPosterSlot {
        if let slot = slots[url] { return slot }
        let slot = MediaPosterSlot()
        slots[url] = slot
        return slot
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
         interest = "Score", burst = "Burst", moments = "Moments", relevance = "Relevance", stars = "Stars"

    static var score: MediaSort { .interest }
}

struct MediaPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var settings = LuttySettings.shared
    /// Saved place names and lookup progress, for Group: Place's status and place search. Reads never start a lookup.
    @ObservedObject private var placeNames: PlaceNameStore
    /// Cull mode (plan 51): switches between Browse and Cull decks.
    @ObservedObject private var cull: CullController
    /// Automatic Moments (plan 54): batch folder discovery progress in Library.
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
        _moments = ObservedObject(wrappedValue: workspace.moments)
        _semantic = ObservedObject(wrappedValue: workspace.semantic)
    }

    private var isStreamProject: Bool {
        workspace.activeProject?.kind == .stream
    }

    private var showsHiddenTrayBanner: Bool {
        workspace.page == .media && workspace.showsTraySelector && !workspace.columnRegions.showsSelector
    }

    var body: some View {
        if workspace.collectionsActive {
            // section-inventory: header. Project-wide 3D work is available even without an active collection.
            Project3DButton(workspace: workspace, browsing: true)
            CollectionsInspector(collections: workspace.collections)
        } else if workspace.clipsActive {
            ClipSequenceInspector(clips: workspace.clips)
        } else if cull.isCullMode {
            // section-inventory: header. Inline recovery banner when the user explicitly hid the Media tray (Plan 115 Decision 2A).
            hiddenTrayBanner
            missingMediaSection
            cullSection
            // Cull keeps to the piles. A filter left on from Media shows here, so it can be seen and cleared.
            if workspace.libraryFiltersActive || semantic.similarAnchor != nil { searchFilterSection }
            if workspace.selection != nil {
                MediaInfoSection(workspace: workspace)
            }
        } else {
            // section-inventory: header. Primary import actions stay pinned directly below the masthead (UX-034 / UXP-2).
            browseHeader
            // section-inventory: header. Inline recovery banner when the user explicitly hid the Media tray (Plan 115 Decision 2A).
            hiddenTrayBanner
            missingMediaSection
            searchFilterSection
            if !workspace.shownMedia.isEmpty && !isStreamProject {
                selectionSection
            }
            if workspace.selection != nil {
                MediaInfoSection(workspace: workspace)
            }
            librarySection
            examplesSection
        }
    }

    private var browseHeader: some View {
        PhotosImportControl(workspace: workspace) {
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
            if tutorials.run == nil, !isStreamProject {
                LuttyTitleMenu("Guides", systemImage: "book.pages",
                               detail: "Practise a whole job on samples, such as trimming a clip and sending it. "
                                   + "Your files aren’t used.") {
                    ForEach(TutorialGuide.guides(in: .wholeJobs).filter { $0 != .teachLive }) { guide in
                        Button(guide.title) {
                            OptionTooltips.dismissAll()
                            Task { await workspace.beginIsolatedTutorial(guide) }
                        }
                    }
                }
                .fixedSize()
                .accessibilityIdentifier("lutty.media.header.guides")
            }
        }
    }

    @ViewBuilder private var hiddenTrayBanner: some View {
        if showsHiddenTrayBanner {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                        .font(LuttyTheme.captionFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.secondary)
                        .accessibilityHidden(true)
                    Text("Media Tray is hidden")
                        .font(LuttyTheme.secondaryFont.weight(.medium))
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 0)
                }
                HStack(spacing: LuttyTheme.rowSpacing) {
                    LuttyIconButton(
                        title: "Show Strip",
                        systemImage: MediaSelector.symbol(.strip),
                        detail: "Show the Media Tray as a single strip of thumbnails.",
                        showsTitle: true
                    ) {
                        workspace.setSelectorSize(.strip)
                    }
                    .accessibilityIdentifier("lutty.media.hiddenTray.showStrip")
                    LuttyIconButton(
                        title: "Show Grid",
                        systemImage: MediaSelector.symbol(.grid),
                        detail: "Show the Media Tray as a resizable grid of thumbnails.",
                        showsTitle: true
                    ) {
                        workspace.setSelectorSize(.grid)
                    }
                    .accessibilityIdentifier("lutty.media.hiddenTray.showGrid")
                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background {
                LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.controlCornerRadius)
            }
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("lutty.media.hiddenTrayBanner")
        }
    }

    private var cullSection: some View {
        LuttyDisclosure("Review", id: "media.cull", systemImage: "checkmark.rectangle.stack",
                        detail: cull.progress.running ? "\(cull.progress.completed)/\(cull.progress.total)" : nil,
                        busy: cull.progress.running) {
            CullInspectorControls(workspace: workspace, cull: cull)
        }
    }

    private var selectionSection: some View {
        LuttyDisclosure("Selection", id: "media.selection",
                        detail: "\(workspace.batchSelection.count) of \(workspace.shownMedia.count) shown",
                        revealed: tutorials.expected == .copyEdits || tutorials.expected == .pasteEdits) {
            selectionControls
        }
        .resetAction(title: "Clear Selection",
                     detail: "Deselect every file in the selection.",
                     disabled: workspace.batchSelection.isEmpty,
                     shortcut: .clearSelection) {
            workspace.clearSelection()
        }
    }

    @ViewBuilder private var missingMediaSection: some View {
        if !workspace.missingFiles.isEmpty {
            LuttyDisclosure("Missing Media", id: "media.missing", systemImage: "exclamationmark.triangle.fill",
                            detail: "\(workspace.missingFiles.count)") {
                HStack(spacing: 8) {
                    LuttyIconButton(title: "Locate Folder…", systemImage: "folder",
                                    detail: "Finds missing files in one folder and its subfolders. "
                                        + "You see what it found before anything changes.",
                                    showsTitle: true, action: workspace.locateMissingFolder)
                        .disabled(!workspace.saveEnabled)
                        .accessibilityIdentifier("lutty.media.missing.locateFolder")
                    Spacer(minLength: 0)
                    if workspace.missingFiles.count > 1 {
                        ClearMissingMediaButton(workspace: workspace)
                    }
                }
                if let search = workspace.missingFolderSearch,
                   search.isCurrent(missing: workspace.missingFiles) {
                    MissingFolderSearchSummary(workspace: workspace, search: search)
                }
                ForEach(workspace.missingFiles, id: \.self) { url in
                    MissingMediaRow(workspace: workspace, url: url)
                }
            }
        }
    }

    private var librarySection: some View {
        let momentsAvailability = workspace.findMomentsInFolderAvailability
        return LuttyDisclosure("Library", id: "media.library", detail: librarySummaryDetail,
                               revealed: workspace.matroskaOpenFailed) {
            if workspace.currentFolder == nil && !workspace.examples.isEmpty && workspace.showExamples && !isStreamProject {
                LuttyRowNote("Practising on Lutty examples — use Open Folder above for yours.")
                    .accessibilityIdentifier("lutty.media.library.examplesNotice")
            }
            if workspace.matroskaOpenFailed {
                LuttyIconButton(
                    title: "Retry Opening MKV",
                    systemImage: "arrow.clockwise",
                    detail: "Retry reading the Matroska file with FFmpeg.",
                    showsTitle: true,
                    action: workspace.retryMatroska
                )
            }
            LuttyFlowLayout(spacing: LuttyTheme.rowSpacing, rowSpacing: LuttyTheme.rowSpacing) {
                if !workspace.recentFolders.isEmpty {
                    LuttyTitleMenu("Recent Folders", systemImage: "clock.arrow.circlepath",
                                   detail: "Reopen a folder you used recently.") {
                        ForEach(workspace.recentFolders, id: \.self) { url in
                            Button(url.lastPathComponent) { workspace.openFolder(url) }
                        }
                    }
                    .fixedSize()
                }
                LuttyIconButton(
                    title: workspace.checkingMissingFiles ? "Checking…" : "Check Missing Media",
                    systemImage: "magnifyingglass",
                    detail: "Scan all tracked library entries for missing or moved files, skipping unmounted volumes.",
                    showsTitle: true,
                    action: workspace.checkAllMissingFiles
                )
                .disabled(workspace.checkingMissingFiles || !workspace.saveEnabled)
                .accessibilityIdentifier("lutty.media.missing.checkAll")

                if !workspace.removedMedia.isEmpty {
                    let removed = workspace.removedMedia.count
                    LuttyIconButton(
                        title: "Put Back \(removed) Removed \(removed == 1 ? "File" : "Files")",
                        systemImage: "arrow.uturn.backward",
                        detail: "Adds what you removed from this project again, with its edits.",
                        showsTitle: true,
                        action: workspace.putBackRemovedFiles
                    )
                    .disabled(!workspace.saveEnabled)
                    .accessibilityIdentifier("lutty.media.library.putBack")
                }

                if !isStreamProject {
                    LuttyIconButton(
                        title: "Find Moments in Videos",
                        systemImage: "sparkles",
                        detail: momentsAvailability.disabledReason ?? workspace.findMomentsInFolderDetail,
                        showsTitle: true
                    ) {
                        workspace.findMomentsInFolder()
                    }
                    .disabled(momentsAvailability.isDisabled)
                    .paletteTarget(.mediaMoments)
                    .accessibilityIdentifier("lutty.media.library.findMoments")
                }
            }
            if moments.running && !isStreamProject {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(moments.paused
                         ? (moments.pauseDetail ?? "Paused while playing or exporting")
                         : "Analysing moments \(moments.completedCount) of \(moments.totalCount)…")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Button("Cancel") { moments.cancelAnalysis() }
                        .buttonStyle(LuttyLinkButtonStyle(quiet: true))
                }
                .accessibilityElement(children: .contain)
            }
            LuttyDisclosure("When Opening a Folder", id: "media.library.settings",
                            detail: folderSettingsDetail,
                            level: .group) {
                Toggle("Include Subfolders", isOn: $workspace.includeSubfolders)
                    .onChange(of: workspace.includeSubfolders) { workspace.rescanFolder() }
                    .optionTooltip("Include Subfolders", detail: "Also shows the files in folders inside the one you open.")
                if !isStreamProject {
                    FolderEnhanceToggle(workspace: workspace)
                        .paletteTarget(.folderEnhance)
                }
                FolderAnalyzeToggle(workspace: workspace)
                    .paletteTarget(.folderAnalyze)
            }
        }
    }

    private var searchFilterSection: some View {
        LuttyDisclosure("Search & Filter", id: "media.filter", detail: filterDetail,
                        revealed: tutorials.expected == .findSimilar || tutorials.expected == .clearSimilar) {
            LuttySearchField("Search filenames or places", text: $workspace.mediaSearch, focusBinding: $searchFocused)
                .optionTooltip("Search Media",
                               detail: "Show only files whose names or saved place names contain this text. Every tab uses the same filter.",
                               action: workspace.searchTarget == .mediaInspector ? .focusSearch : nil)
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
                .tutorialTarget(.findSimilar)

                Spacer(minLength: 0)
            }
            if let anchor = semantic.similarAnchor {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.accent)
                            .accessibilityHidden(true)
                        Text("Similar to \(anchor.itemName)")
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
                        LuttyCloseButton(label: "Clear Similar",
                                         detail: "Show every file again, in the order you had.",
                                         accessibilityIdentifier: "lutty.media.filter.clearSimilar") {
                            semantic.clearSimilar()
                            tutorials.perform(.clearSimilar)
                        }
                        .tutorialTarget(.clearSimilar)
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
                    .optionTooltip("Mark", detail: "Show only files you gave this mark.")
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

    @ViewBuilder private var examplesSection: some View {
        let guidedExample = tutorialExample
        let visibleExamples = workspace.workflow.visibleMarkedMedia(workspace.visibleExamples)
        let examples = guidedExample.map { wanted in [wanted.url] + visibleExamples.filter { $0 != wanted.url } }
            ?? visibleExamples
        if !isStreamProject && (!workspace.examples.isEmpty || (workspace.currentFolder == nil && workspace.hasBundledExamples)) {
            let examplesDetail: String? = workspace.examples.isEmpty
                ? nil
                : "\(workspace.examples.count) bundled \(workspace.examples.count == 1 ? "example" : "examples")"
            // Whether the section is open is a layout choice; whether Reel and the palette offer the examples is
            // `showExamples`, the toggle inside, so Collapse All and Reset UI never change what they offer.
            LuttyDisclosure("Examples", id: "media.examples",
                            detail: examplesDetail,
                            revealed: guidedExample != nil) {
                if workspace.examples.isEmpty {
                    Text("Try Lutty with sample photos and videos. Examples stay out of your library until you load them.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LuttyIconButton(
                        title: "Load Examples",
                        systemImage: "photo.on.rectangle.angled",
                        detail: "Load Lutty's sample photos and videos to try editing without opening a folder.",
                        prominent: true,
                        showsTitle: true
                    ) {
                        Task { await workspace.loadExamples() }
                    }
                    .accessibilityIdentifier("lutty.media.load-examples")
                } else {
                    Toggle("Offer Examples in Reel and Search", isOn: $workspace.showExamples)
                        .optionTooltip("Offer Examples in Reel and Search",
                                       detail: "List these examples in Reel and in the command palette's results.")
                    // The tray lists loaded examples already. The tiles are for examples the tray leaves out, and for
                    // a tutorial step that points at one.
                    if guidedExample != nil || !Set(workspace.media).isSuperset(of: workspace.examples) {
                        MediaExampleTileGrid(workspace: workspace, urls: examples, guidedExample: guidedExample)
                    }
                }
            }
        }
    }

    /// Library header count summary (`UX-034` / `UX-132`, Plan 100 `A2-01`).
    private var librarySummaryDetail: String? {
        let exampleSet = Set(workspace.examples)
        let userFileCount = workspace.pictures.count { !exampleSet.contains($0) }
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

    /// "Photos · Five Stars · 12 of 240", so a filter is plain to see with the section closed and the tray hidden.
    private var filterDetail: String {
        guard workspace.activeFiltersIncludeCull else { return "Off" }
        let search = workspace.mediaSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind: String? = switch workspace.mediaKind {
        case .all: nil
        case .still: "Photos"
        case .video: "Videos"
        }
        return LibraryFilter.summary(
            kind: kind,
            mark: cull.isCullMode ? (cull.filter.pile == nil ? cull.filter.title : nil)
                : workspace.workflow.mediaMarkFilter?.title,
            searching: !search.isEmpty,
            others: activeMoreFiltersCount - (!cull.isCullMode && workspace.workflow.mediaMarkFilter != nil ? 1 : 0),
            shown: workspace.shownMedia.count, total: workspace.pictures.count
        )
    }

    private var folderSettingsDetail: String? {
        var active: [String] = []
        if workspace.includeSubfolders { active.append("Subfolders") }
        if !isStreamProject && workspace.folderEnhanceEnabled { active.append("Enhance") }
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
        if workspace.mediaFilter.minStars > 0 { count += 1 }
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
        let pasteProblem = workspace.pasteEditsUnavailableReason()
        let pasteTitle = workspace.pasteEditsTitle()

        // Wraps, because the paste button names its source and its files.
        LuttyFlowLayout(spacing: LuttyTheme.rowSpacing, rowSpacing: LuttyTheme.rowSpacing) {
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
            .tutorialTarget(.copyEdits)

            LuttyIconButton(
                title: pasteTitle,
                systemImage: "doc.on.clipboard",
                detail: pasteProblem ?? (pasteTargets.count > 1
                    ? "Changes the selected files, not only the one on screen. One Undo restores them."
                    : "Puts the copied style, picture, Normalise Source and match edits onto this file."),
                shortcut: .pasteEdits,
                showsTitle: true
            ) {
                workspace.pasteEdits()
            }
            .disabled(pasteProblem != nil)
            .accessibilityIdentifier("lutty.media.selection.pasteEdits")
            .tutorialTarget(.pasteEdits)

            LuttyIconButton(title: "Select Five Stars", systemImage: "star.fill",
                            detail: "Select every five-star picture, and only those.", showsTitle: true,
                            action: workspace.selectPicks)
                .disabled(cull.summary.picks == 0)
            LuttyIconButton(title: "Select Shown", systemImage: "checklist",
                            detail: "Add every file shown to the selection.",
                            shortcut: .selectVisible, showsTitle: true, action: workspace.selectShown)
                .disabled(workspace.shownMedia.isEmpty)
            if workspace.supportsCollections {
                let targets = Array(workspace.selectedTargets)
                CollectionAddTrigger(
                    collections: workspace.collections,
                    title: "Add to Collection",
                    emptyTitle: "Add to New Collection…",
                    detail: "Add the selected photos (or the current video’s shown frame) to a collection.",
                    disabledReason: targets.isEmpty ? "Select a photo or video first." : nil,
                    identifier: "lutty.media.selection.addToCollection",
                    onChooseExisting: { id in
                        workspace.collections.addFromMedia(files: targets, to: id)
                    },
                    onNewCollection: {
                        workspace.collections.promptNewCollection(pendingMedia: targets)
                    }
                )
                .fixedSize()
            }
            Project3DButton(workspace: workspace, browsing: false)
            let removable = workspace.editPasteTargets
            let removeProblem = workspace.removeFromProjectProblem(removable)
            LuttyIconButton(
                title: removable.count > 1 ? "Remove \(removable.count) Files from Project" : Workspace.removeFromProjectLabel(removable.first),
                systemImage: "minus.circle",
                detail: removeProblem ?? Workspace.removeFromProjectDetail(removable),
                showsTitle: true
            ) {
                workspace.removeFromProject(removable)
            }
            .disabled(removeProblem != nil)
            .accessibilityIdentifier("lutty.media.selection.removeFromProject")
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

    /// The example an `example` step highlights: the step's named sample, else the kind's preferred example.
    private var tutorialExample: (url: URL, kind: TutorialExample)? {
        tutorials.example(in: workspace.examples)
    }
}

/// Bundled example tiles inside `MediaPanel`'s `Examples` disclosure. User folder browsing lives solely in
/// `MediaSelector` (Plan 115 Decision 2A).
private struct MediaExampleTileGrid: View {
    @ObservedObject var workspace: Workspace
    let urls: [URL]
    var guidedExample: (url: URL, kind: TutorialExample)? = nil

    var body: some View {
        let librarySet = Set(workspace.media)
        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
            ForEach(urls, id: \.self) { file in
                let mark = workspace.workflow.mark(for: file)
                MediaExampleTile(
                    workspace: workspace,
                    url: file,
                    mark: mark,
                    selectable: librarySet.contains(file),
                    guidedKind: guidedExample?.url == file ? guidedExample?.kind : nil
                )
            }
        }
    }
}

private struct MediaExampleTile: View {
    @ObservedObject var workspace: Workspace
    let url: URL
    let mark: MediaMark
    let selectable: Bool
    var guidedKind: TutorialExample?

    var body: some View {
        let selected = selectable && workspace.batchSelection.contains(url)
        let current = workspace.selection == url
        Button {
            workspace.openExample(url)
            if let guidedKind, workspace.selection == url {
                workspace.tutorials.perform(.example(guidedKind), source: url)
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius).fill(LuttyTheme.canvas)
                    if !workspace.hidesRawThumbnail(for: url), let thumbnail = workspace.posters.images[url] {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable().scaledToFill().frame(height: 55).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    } else {
                        Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }
                .frame(height: 55)
                .overlay(alignment: .bottomTrailing) {
                    if GradeEngine.isVideo(url) {
                        MediaDurationBadge(catalog: workspace.mediaCatalog, url: url)
                    }
                }
                .overlay {
                    if current {
                        RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                            .strokeBorder(LuttyTheme.primary, lineWidth: 1.5)
                    }
                }
                HStack(spacing: 3) {
                    Text(workspace.mediaTitle(url)).lineLimit(2)
                    PictureStarsBadge(mark: mark, cameraStars: 0)
                }
                .font(LuttyTheme.secondaryFont.weight(.medium))
            }
            .padding(6)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            guard workspace.tutorials.expected == nil else { return }
            workspace.openExample(url)
            if workspace.activeTabPolicy.isVisible(.styles) {
                workspace.page = .looks
            } else if workspace.activeTabPolicy.isVisible(.picture) {
                workspace.page = .picture
            }
        })
        .luttyContextMenu {
            CanonicalMediaThumbnailMenu.nsMenu(
                workspace: workspace,
                url: url,
                inCull: false,
                selectable: selectable
            )
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, placeNames: workspace.placeNames,
                                    moments: workspace.moments,
                                    committedMoments: workspace.clipMoments(for: url),
                                    url: url, title: workspace.mediaTitle(url),
                                    detail: "\(url.itemName) · Double-click to edit.",
                                    value: ([current ? "Current" : "", selected ? "Selected" : "",
                                             workspace.isEdited(url) ? "Edited" : ""]
                                        + (mark == .unmarked ? [] : [mark.title]))
                                        .filter { !$0.isEmpty }
                                        .joined(separator: ", ")))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
        .tutorialTarget(guidedKind.map(TutorialTarget.example))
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
            let editedCount = workspace.missingFiles.count(where: { workspace.hasSavedEdits(on: $0) })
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

/// What Locate Folder… found, with the choice to relink it or not.
private struct MissingFolderSearchSummary: View {
    @ObservedObject var workspace: Workspace
    let search: MissingFolderSearch

    var body: some View {
        let choices = search.choices(missing: workspace.missingFiles)
        let count = choices.count(where: search.selection.isTicked)
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if search.plan == nil {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                }
                Text(search.summary(missing: workspace.missingFiles))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if choices.count > Self.longList {
                ScrollView(.vertical) { rows(choices) }
                    .frame(height: 260)
            } else if !choices.isEmpty {
                rows(choices)
            }
            HStack(spacing: 8) {
                if count > 0 {
                    LuttyIconButton(title: "Relink \(count) \(count == 1 ? "File" : "Files")", systemImage: "link",
                                    detail: "Moves the saved edits, moments and marks to the files found, "
                                        + "and adds them to the Media Tray.",
                                    prominent: true, showsTitle: true, action: workspace.relinkFolderMatches)
                        .accessibilityIdentifier("lutty.media.missing.relinkFound")
                }
                LuttyIconButton(title: !choices.isEmpty || search.plan == nil ? "Cancel" : "Dismiss", systemImage: "xmark",
                                detail: "Leaves the missing files as they are.", showsTitle: true,
                                action: workspace.cancelMissingFolderSearch)
            }
        }
        .padding(LuttyTheme.rowSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
    }

    /// More rows than this scroll in place, so the buttons stay near.
    private static let longList = 6

    private func rows(_ choices: [MissingFolderSearch.Selection.Choice]) -> some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(choices) { choice in row(choice) }
        }
    }

    private func row(_ choice: MissingFolderSearch.Selection.Choice) -> some View {
        let old = choice.match.missing.path, new = choice.match.replacement.path
        return Toggle(isOn: Binding(
            get: { search.selection.isTicked(choice) },
            set: { workspace.missingFolderSearch?.selection.set(choice, ticked: $0) }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: old)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                Text(verbatim: "→ \(new)")
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if !choice.isClear {
                    Text("Only the name matches")
                        .foregroundStyle(LuttyTheme.warning)
                }
            }
            .font(LuttyTheme.captionFont)
        }
        .toggleStyle(.checkbox)
        .frame(minHeight: 24)
        .optionTooltip(choice.match.missing.itemName, detail: "\(old)\n→ \(new)")
        .accessibilityLabel("Relink \(old) to \(new)")
        .accessibilityHint(choice.isClear ? "" : "Only the name matches. Check it before you tick it.")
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
            Text(url.itemName).lineLimit(1)
                .optionTooltip(url.itemName, detail: url.path)
            Spacer(minLength: 0)
            LuttyIconButton(title: "Relink \(url.itemName)", systemImage: "link",
                            detail: "Locate a replacement for this missing file.") {
                workspace.relink(url)
            }
            LuttyIconButton(title: "Remove \(url.itemName)", systemImage: "xmark",
                            detail: "Forget this missing file and its orphaned saved state.",
                            role: .destructive) {
                if workspace.hasSavedEdits(on: url) {
                    state.confirming = true
                } else {
                    workspace.dismissMissingFile(url)
                }
            }
            .popover(isPresented: $state.confirming, arrowEdge: popoverEdge) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Remove \(url.itemName) from Missing Media? Its saved edits, moments, and marks will be permanently forgotten.")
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
