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
         interest = "Interest", moments = "Moments"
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
        // section-inventory: header. Browse | Cull is the Media inspector's mode, not a section.
        CullModeSwitch(workspace: workspace, cull: cull)
        if cull.isCullMode {
            LuttyDisclosure("Cull", id: "media.cull", systemImage: "checkmark.rectangle.stack",
                            detail: cull.progress.running ? "\(cull.progress.completed)/\(cull.progress.total)" : nil,
                            busy: cull.progress.running) {
                CullInspectorControls(workspace: workspace, cull: cull)
            }
        }
        LuttyDisclosure("Library", id: "media.library", revealed: workspace.matroskaOpenFailed) {
            PhotosImportControl(workspace: workspace) {
                LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder,
                                action: workspace.openFolder)
                LuttyIconButton(title: "Add Media Files", systemImage: "plus",
                                detail: "Choose photos or videos from disk.",
                                shortcut: .importMedia, action: workspace.importMedia)
                if !workspace.recentFolders.isEmpty {
                    LuttyIconMenu(title: "Recent Folders", systemImage: "clock.arrow.circlepath") {
                        ForEach(workspace.recentFolders, id: \.self) { url in
                            Button(url.lastPathComponent) { workspace.openFolder(url) }
                        }
                    }
                }
                Spacer(minLength: 0)
                PreviewFullscreenButton(workspace: workspace)
                LuttyIconButton(title: "Quick Export", systemImage: "bolt", detail: workspace.workflow.lastExport.map {
                    "\($0.displayTitle) · \($0.destination?.path ?? "Beside source")"
                } ?? "Choose an export preset first.", shortcut: .quickExport, action: workspace.quickExport)
                    .disabled(workspace.selection == nil)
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
            LuttyPicker("Sort", selection: $workspace.mediaSort,
                        choices: MediaSort.allCases.map { .init($0, $0.rawValue) })
                .paletteTarget(.mediaSort)
            LuttyPicker("Group", selection: $workspace.mediaGroup,
                        choices: MediaGroup.allCases.map { .init($0, $0.rawValue) })
                .paletteTarget(.mediaGroup)
            if workspace.mediaGroup == .place && !settings.lookUpPlaceNames {
                PlaceNameLookupPrompt(settings: settings)
            } else if workspace.mediaGroup == .place && placeNames.isResolving {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Looking up place names…").foregroundStyle(.secondary)
                }
                .font(LuttyTheme.secondaryFont)
                .accessibilityElement(children: .combine)
            }
            LuttyPicker("Mark", selection: Binding(
                get: { workspace.workflow.mediaMarkFilter },
                set: { workspace.workflow.mediaMarkFilter = $0 }
            ), choices: [.init(nil, "All")] + MediaMark.allCases.map { .init($0, $0.title) })
        }
        .resetAction(title: "Reset Search & Filter",
                     detail: "Clear search text, filters, sort, grouping and mark filter.",
                     disabled: !workspace.canResetMediaSearchAndFilter) {
            workspace.resetMediaSearchAndFilter()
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
        LuttyDisclosure("Selection", id: "media.selection") {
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
            // Whether the section is open is a layout choice; whether Unify and the palette offer the examples is
            // `showExamples`, the toggle inside, so Collapse All and Reset UI never change what they offer.
            LuttyDisclosure("Examples", id: "media.examples",
                            detail: examples.isEmpty ? nil : "\(examples.count)",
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
                    if examples.isEmpty {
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
                                          dimReject: workspace.cullActive && mark == .reject, example: true,
                                          guidedKind: guidedExample?.url == file ? guidedExample?.kind : nil)
                            }
                        }
                    }
                }
            }
        }
        let exampleSet = Set(workspace.examples)
        let folderMedia = workspace.visibleMedia.filter { !exampleSet.contains($0) }
        let filtering = !workspace.mediaFilter.isEmpty
        let hasFolderMedia = workspace.media.contains { !exampleSet.contains($0) }
        // While filtering, a folder can show nothing until its info is read, so keep the heading and status.
        let filteredOut = folderMedia.isEmpty && filtering && hasFolderMedia
        // A search matches saved place names through each file's location, so it can likewise match nothing until
        // the folder's info is read.
        let searchingPlaces = folderMedia.isEmpty && !workspace.mediaSearch.isEmpty && placeNames.savedCount > 0
            && workspace.mediaCatalog.phase != .finished && hasFolderMedia
        let showsEmptyStatus = filteredOut || searchingPlaces
        if !folderMedia.isEmpty || showsEmptyStatus {
            let folderShown = workspace.cullActive
                ? cull.tiles(for: folderMedia).map(\.url)
                : workspace.versionStackedURLs(for: folderMedia)
            LuttyDisclosure(workspace.currentFolder?.lastPathComponent ?? "Opened media", id: "media.folder",
                            detail: "\(folderMedia.count)") {
                if workspace.mediaCatalogNeeded {
                    MediaCatalogStatus(catalog: workspace.mediaCatalog,
                                       files: filtering ? workspace.media.filter { !exampleSet.contains($0) } : folderMedia,
                                       filtering: filtering)
                }
                MediaVersionsBar(workspace: workspace, versions: versions, hideStacksToggle: workspace.cullActive)
                if showsEmptyStatus {
                    MediaFilterEmptyStatus(
                        catalog: workspace.mediaCatalog,
                        cull: cull,
                        flagFilter: workspace.mediaFilter.flag
                    )
                }
                if let sections = workspace.mediaSections(folderMedia) {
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
        if !workspace.missingFiles.isEmpty {
            LuttyDisclosure("Missing Media", id: "media.missing", detail: "\(workspace.missingFiles.count)") {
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

    /// The one selection: its count, including files the filters hide, and the commands that change it. Batch,
    /// Copy and Paste Edits, recipes, styles and workflows use the same selection.
    @ViewBuilder private var selectionControls: some View {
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
                    if !stackHead, let versionMember {
                        MediaVersionMemberPill(member: versionMember)
                            .padding(3)
                    }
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
                    CullQualityBadges(analysis: analysis, isBest: !stackHead && isBest,
                                      compact: true)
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
                        Circle().fill(Color.accentColor).frame(width: 4, height: 4)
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
            MediaTileNativeMenu.chooseMenu(
                workspace: workspace,
                cull: workspace.cull,
                versions: workspace.versions,
                url: url,
                selectable: selectable,
                selected: selected,
                current: current,
                includeTrayActions: false
            )
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, placeNames: workspace.placeNames,
                                    moments: workspace.moments,
                                    committedMoments: workspace.clipMoments(for: url),
                                    url: url, title: workspace.mediaTitle(url),
                                    detail: url.lastPathComponent, value: ([selected ? "Selected" : ""]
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
