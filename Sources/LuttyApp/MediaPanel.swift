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
         interest = "Score", burst = "Burst", moments = "Moments"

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
        if cull.isCullMode {
            LuttyDisclosure("Cull", id: "media.cull", systemImage: "checkmark.rectangle.stack",
                            detail: cull.progress.running ? "\(cull.progress.completed)/\(cull.progress.total)" : nil,
                            busy: cull.progress.running) {
                CullInspectorControls(workspace: workspace, cull: cull)
            }
        }
        LuttyDisclosure("Library", id: "media.library", detail: librarySummaryDetail,
                        revealed: workspace.matroskaOpenFailed) {
            if workspace.currentFolder == nil && !workspace.examples.isEmpty && workspace.showExamples {
                Button(action: workspace.openFolder) {
                    (Text("Practising on Lutty examples — ")
                        .foregroundStyle(LuttyTheme.secondary)
                        + Text("Open Folder")
                            .fontWeight(.medium)
                            .foregroundStyle(LuttyTheme.accent)
                        + Text(" for yours")
                            .foregroundStyle(LuttyTheme.secondary))
                    .font(LuttyTheme.secondaryFont)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .optionTooltip("Open Folder…", detail: "Open a folder of your own photos and videos.", action: .openFolder)
                .accessibilityLabel("Practising on Lutty examples — Open Folder for yours")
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
                LuttyIconButton(title: "Retry Opening MKV", systemImage: "arrow.clockwise", action: workspace.retryMatroska)
            }
            Toggle("Include Subfolders", isOn: $workspace.includeSubfolders)
                .onChange(of: workspace.includeSubfolders) { workspace.rescanFolder() }
            FolderEnhanceToggle(workspace: workspace)
                .paletteTarget(.folderEnhance)
            FolderAnalyzeToggle(workspace: workspace)
                .paletteTarget(.folderAnalyze)
            LuttyIconButton(
                title: workspace.checkingMissingFiles ? "Checking Missing Media…" : "Check Missing Media",
                systemImage: "magnifyingglass",
                detail: "Scan all tracked library entries for missing or moved files, skipping unmounted volumes.",
                showsTitle: true,
                action: workspace.checkAllMissingFiles
            )
            .disabled(workspace.checkingMissingFiles || !workspace.saveEnabled)
            .accessibilityIdentifier("lutty.media.library.checkMissing")
        }
        LuttyDisclosure("Search & Filter", id: "media.filter") {
            TextField("Search filenames or places", text: $workspace.mediaSearch)
                .focused($searchFocused)
                .onAppear {
                    // A search-focus request that opened this section is consumed once the field is mounted.
                    guard workspace.searchFocusRequest?.target == .mediaInspector else { return }
                    workspace.searchFocusRequest = nil
                    DispatchQueue.main.async { searchFocused = true }
                }
            LuttySegments(title: "Media kind", selection: $workspace.mediaKind,
                          choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, symbol: { $0.symbol })
            MediaFilterControls(workspace: workspace)
                .paletteTarget(.mediaFilter)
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
            if cull.isCullMode {
                Text("Marks are filtered by the Cull pills above.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MediaHighlightedPicker(
                    title: "Mark",
                    selection: Binding(
                        get: { workspace.workflow.mediaMarkFilter },
                        set: { workspace.workflow.mediaMarkFilter = $0 }
                    ),
                    choices: [.init(nil, "All")] + MediaMark.allCases.map { .init($0, $0.title) },
                    isActive: workspace.workflow.mediaMarkFilter != nil
                )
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
        LuttyDisclosure(folderTitle, id: "media.folder", detail: folderDetail) {
            if !hasFolderMedia {
                Text("No folder open — Open Folder… or drag files here. Examples are below.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background { LuttyTheme.optionSurface(selected: false) }
                    .accessibilityIdentifier("lutty.media.folder.empty")
            } else {
                if workspace.mediaCatalogMetadataNeeded {
                    MediaCatalogStatus(catalog: workspace.mediaCatalog,
                                       files: filtering ? allFolderMedia : folderMedia,
                                       filtering: filtering)
                }
                MediaVersionsBar(workspace: workspace, versions: versions, hideStacksToggle: workspace.cullActive)
                if showsEmptyStatus {
                    MediaFilterEmptyStatus(
                        workspace: workspace,
                        catalog: workspace.mediaCatalog,
                        cull: cull,
                        flagFilter: workspace.mediaFilter.flag
                    )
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
        let guidedExample = tutorialExample
        let visibleExamples = workspace.workflow.visibleMarkedMedia(workspace.visibleExamples)
        let examples = guidedExample.map { wanted in [wanted.url] + visibleExamples.filter { $0 != wanted.url } }
            ?? visibleExamples
        let librarySet = Set(workspace.media)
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
                    if workspace.cullActive {
                        if cullExampleTiles.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(examples.count) \(examples.count == 1 ? "example" : "examples") hidden by the Cull filter.")
                                    .font(LuttyTheme.secondaryFont)
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                LuttyIconButton(
                                    title: "Clear Filters",
                                    systemImage: "line.3.horizontal.decrease.circle",
                                    detail: "Show every file in the library. The selection does not change.",
                                    showsTitle: true,
                                    action: workspace.clearAllMediaFilters
                                )
                            }
                        } else {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                                ForEach(cullExampleTiles, id: \.url) { tile in
                                    let mark = workspace.workflow.mark(for: tile.url)
                                    let analysis = cull.analyses[tile.url]
                                    let isBest = cull.isBest(tile.url)
                                    let selectable = librarySet.contains(tile.url)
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
                                                      example: true,
                                                      guidedKind: guidedExample?.url == tile.url ? guidedExample?.kind : nil,
                                                      stackHead: true)
                                        }
                                    } else {
                                        MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                                  mark: mark, selectable: selectable, dimReject: mark == .reject,
                                                  example: true,
                                                  guidedKind: guidedExample?.url == tile.url ? guidedExample?.kind : nil)
                                    }
                                }
                            }
                        }
                    } else if examples.isEmpty {
                        Text("No example files match the current filter.")
                            .font(LuttyTheme.secondaryFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(examples, id: \.self) { file in
                                let mark = workspace.workflow.mark(for: file)
                                MediaTile(workspace: workspace, url: file, analysis: cull.analyses[file],
                                          isBest: cull.isBest(file), mark: mark, selectable: librarySet.contains(file),
                                          dimReject: false, example: true,
                                          guidedKind: guidedExample?.url == file ? guidedExample?.kind : nil)
                            }
                        }
                    }
                }
            }
        }
    }

    /// Library header count summary (`UX-034` / `UX-132`).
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
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// The one selection: its count, including files the filters hide, and the commands that change it. Batch,
    /// Copy and Paste Edits, recipes, styles and workflows use the same selection.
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

        Text(workspace.selectionSummary)
            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
            .accessibilityIdentifier("lutty.media.selection")
        HStack(spacing: 8) {
            LuttyIconButton(title: "Select Picks", systemImage: "flag.fill",
                            detail: "Select every file marked Pick, and only those.", action: workspace.selectPicks)
                .disabled(cull.summary.picks == 0)
            LuttyIconButton(title: "Select Shown", systemImage: "checklist", detail: "Add every file shown to the selection.",
                            shortcut: .selectVisible, action: workspace.selectShown)
                .disabled(workspace.shownMedia.isEmpty)
            LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                            detail: "Deselect every file, including files hidden by filters.",
                            shortcut: .clearSelection, action: workspace.clearSelection)
                .disabled(workspace.batchSelection.isEmpty)
            if workspace.activeFiltersIncludeCull {
                LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                detail: "Show every file in the library. The selection does not change.",
                                action: workspace.clearAllMediaFilters)
            }
        }
        HStack(spacing: 8) {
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
        }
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
    let shown: [URL]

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
                    if tile.isStackHead, let key = tile.groupKey {
                        MediaStackTile(count: tile.memberCount, badge: isBest ? .best : nil,
                                       expanded: tile.isExpanded,
                                       summary: CullBrowsing.stackSummary(count: tile.memberCount,
                                                                          isBest: isBest,
                                                                          mark: mark),
                                       kind: .burst,
                                       toggle: { cull.toggleExpanded(key) }) {
                            MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                      mark: mark, selectable: selectable, dimReject: mark == .reject, stackHead: true,
                                      shown: shown)
                        }
                    } else {
                        MediaTile(workspace: workspace, url: tile.url, analysis: analysis, isBest: isBest,
                                  mark: mark, selectable: selectable, dimReject: mark == .reject, shown: shown)
                    }
                }
            } else if versions.stacksEnabled {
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
                              versionMember: versions.member(for: file), shown: shown)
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
                    RoundedRectangle(cornerRadius: 5).fill(LuttyTheme.canvas)
                    if let thumbnail = workspace.posters.images[url] {
                        Image(decorative: thumbnail, scale: 1)
                            .resizable().scaledToFill().frame(height: 55).clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    } else {
                        Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                    }
                }
                .opacity(dimReject ? 0.55 : 1)
                .frame(height: 55)
                .overlay(alignment: .bottomLeading) {
                    HStack(spacing: 3) {
                        if workspace.cullActive {
                            if let analysis, !analysis.analysisFailed {
                                Text(CullBrowsing.displayScore(analysis))
                                    .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 3))
                                    .accessibilityHidden(true)
                            } else if analysis == nil && workspace.cull.progress.running {
                                Text("…")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(LuttyTheme.secondary)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 3))
                                    .accessibilityLabel("Analysing")
                            }
                        }
                        if !stackHead, let versionMember {
                            MediaVersionMemberPill(member: versionMember)
                        }
                    }
                    .padding(3)
                }
                .overlay(alignment: .bottomTrailing) {
                    if GradeEngine.isVideo(url) { MediaDurationBadge(catalog: workspace.mediaCatalog, url: url) }
                }
                .overlay(alignment: .bottom) {
                    if GradeEngine.isVideo(url),
                       let bins = workspace.moments.interest(for: url, committed: workspace.clipMoments(for: url))?.heatBins,
                       !bins.isEmpty {
                        MomentHeatStripView(bins: bins)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                    }
                }
                .overlay {
                    if current {
                        RoundedRectangle(cornerRadius: 5).strokeBorder(LuttyTheme.primary, lineWidth: 1.5)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if selectable && !example { checkBadge(selected: selected) }
                }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 3) {
                        if current {
                            HStack(spacing: 2) {
                                Image(systemName: "eye.fill")
                                Text("Current")
                            }
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(LuttyTheme.primary, in: Capsule())
                            .accessibilityHidden(true)
                        }
                        CullQualityBadges(analysis: analysis, isBest: !stackHead && isBest,
                                          compact: true)
                    }
                    .padding(3)
                }
                HStack(spacing: 3) {
                    Text(workspace.mediaTitle(url)).lineLimit(2)
                        .opacity(dimReject ? 0.7 : 1)
                    if mark != .unmarked {
                        Image(systemName: mark.icon)
                            .foregroundStyle(mark == .pick ? Color.green : Color.red)
                            .accessibilityLabel(mark.title)
                    }
                    if workspace.isEdited(url) {
                        Circle()
                            .fill(LuttyTheme.accent)
                            .frame(width: 5, height: 5)
                            .accessibilityLabel("Edited")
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
                                             workspace.isEdited(url) ? "Edited" : ""]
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
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(selected ? Color.accentColor : .white)
                .background(Color.black.opacity(0.65), in: Circle())
                .padding(3)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(selected ? "Deselect" : "Select"): \(workspace.mediaTitle(url))")
    }
}

/// A one-click opt-in for place-name lookups, shown inside a section where a place view needs names: under Group
/// when it is Place, and in Info for a clip with a location. It says what is sent before anything is.
struct PlaceNameLookupPrompt: View {
    @ObservedObject var settings: LuttySettings
    /// Info's shorter form, without the heading.
    var compact = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 6) {
            if !compact {
                Label("Place names are off", systemImage: "mappin.slash")
                    .font(LuttyTheme.secondaryFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
            }
            Text("Turning this on sends each clip location, rounded to about 100 m, to Apple to get its name.")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            // Prominent under Group: Place, where it is the section's next step; plain in Info, among the facts.
            LuttyIconButton(title: "Turn On Place Names", systemImage: "mappin.and.ellipse",
                            detail: "Look up and save names for clip locations. Turn it off in Settings › Editing › "
                                + "Place Names.",
                            prominent: !compact, showsTitle: true) {
                settings.lookUpPlaceNames = true
            }
            .accessibilityIdentifier("lutty.media.places.turnOn")
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { LuttyTheme.optionSurface(selected: false) }
        .accessibilityElement(children: .contain)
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
                .help(url.path)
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
