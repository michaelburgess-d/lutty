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
}
enum MediaSort: String, CaseIterable {
    case name = "Name", modified = "Modified", captured = "Captured", duration = "Duration", size = "Size"
}

struct MediaPanel: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @FocusState private var searchFocused: Bool

    init(workspace: Workspace) {
        self.workspace = workspace
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    var body: some View {
        EnhanceBar(workspace: workspace)
        PhotosImportControl(workspace: workspace) {
            LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder,
                            action: workspace.openFolder)
            LuttyIconButton(title: "Add Media Files", systemImage: "plus", detail: "Choose photos or videos from disk.",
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
                "\(ExportTarget(rawValue: $0.preset)?.title ?? $0.preset) · \($0.destination?.path ?? "Beside source")"
            } ?? "Choose an export preset first.", shortcut: .quickExport, action: workspace.quickExport)
                .disabled(workspace.selection == nil)
            LuttyIconButton(title: "Reset Edits", systemImage: "arrow.counterclockwise",
                            detail: "Restore the current media item’s original edit settings.",
                            shortcut: .resetEdits, action: workspace.resetCurrentEdits)
                .disabled(workspace.selection == nil)
        }
        if workspace.matroskaOpenFailed {
            LuttyIconButton(title: "Retry Opening MKV", systemImage: "arrow.clockwise", action: workspace.retryMatroska)
        }
        TextField("Search filenames", text: $workspace.mediaSearch)
            .focused($searchFocused)
            .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
                if request != 0 {
                    searchFocused = true
                    workspace.searchFocusRequest = 0
                }
            }
        LuttySegments(title: "Media kind", selection: $workspace.mediaKind,
                      choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, symbol: { $0.symbol })
        MediaFilterControls(workspace: workspace)
        LuttyPicker("Sort", selection: $workspace.mediaSort, choices: MediaSort.allCases.map { .init($0, $0.rawValue) })
            .paletteTarget(.mediaSort)
        LuttyPicker("Group", selection: $workspace.mediaGroup, choices: MediaGroup.allCases.map { .init($0, $0.rawValue) })
            .paletteTarget(.mediaGroup)
        LuttyPicker("Mark", selection: Binding(
            get: { workspace.workflow.mediaMarkFilter },
            set: { workspace.workflow.mediaMarkFilter = $0 }
        ), choices: [.init(nil, "All")] + MediaMark.allCases.map { .init($0, $0.title) })
        LuttyIconButton(title: "Select Picks for Batch", systemImage: "flag.fill", action: workspace.selectPicksForBatch)
            .disabled(!workspace.media.contains { workspace.workflow.mark(for: $0) == .pick })
        Toggle("Include Subfolders", isOn: $workspace.includeSubfolders)
            .onChange(of: workspace.includeSubfolders) { workspace.rescanFolder() }
        FolderEnhanceToggle(workspace: workspace)
        if workspace.selection != nil {
            MediaInfoSection(workspace: workspace)
        }
        let guidedExample = tutorialExample
        let visibleExamples = workspace.workflow.visibleMarkedMedia(workspace.visibleExamples)
        let examples = guidedExample.map { wanted in [wanted.url] + visibleExamples.filter { $0 != wanted.url } }
            ?? visibleExamples
        if !examples.isEmpty {
            DisclosureGroup("Examples", isExpanded: Binding(
                get: { guidedExample != nil || workspace.showExamples },
                set: { workspace.showExamples = $0 }
            )) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(examples, id: \.self) { file in
                        MediaTile(workspace: workspace, url: file, example: true,
                                  guidedKind: guidedExample?.url == file ? guidedExample?.kind : nil)
                    }
                }
                .padding(.top, 5)
            }
        }
        let exampleSet = Set(workspace.examples)
        let folderMedia = workspace.visibleMedia.filter { !exampleSet.contains($0) }
        let filtering = !workspace.mediaFilter.isEmpty
        // While filtering, a folder can show nothing until its info is read, so keep the heading and status.
        let filteredOut = folderMedia.isEmpty && filtering && workspace.media.contains { !exampleSet.contains($0) }
        if !folderMedia.isEmpty || filteredOut {
            Text(workspace.currentFolder?.lastPathComponent ?? "Opened media").font(LuttyTheme.bodyFont.weight(.semibold))
            if workspace.mediaCatalogNeeded {
                MediaCatalogStatus(catalog: workspace.mediaCatalog,
                                   files: filtering ? workspace.media.filter { !exampleSet.contains($0) } : folderMedia,
                                   filtering: filtering)
            }
            if filteredOut {
                MediaFilterEmptyStatus(catalog: workspace.mediaCatalog)
            }
            if let sections = workspace.mediaSections(folderMedia) {
                ForEach(sections) { section in
                    MediaSectionHeader(workspace: workspace, collapse: workspace.mediaCatalog.collapse, section: section,
                                       unreadable: section.urls.filter { workspace.mediaCatalog.unreadable.contains($0) }.count)
                    MediaSectionGrid(workspace: workspace, collapse: workspace.mediaCatalog.collapse, section: section)
                }
            } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(folderMedia, id: \.self) { file in
                        MediaTile(workspace: workspace, url: file)
                    }
                }
            }
        }
        if !workspace.missingFiles.isEmpty {
            Divider()
            Text("Missing Media").font(LuttyTheme.sectionFont)
            ForEach(workspace.missingFiles, id: \.self) { url in
                HStack {
                    Text(url.lastPathComponent).lineLimit(1)
                    Spacer()
                    LuttyIconButton(title: "Relink \(url.lastPathComponent)", systemImage: "link",
                                    detail: "Locate a replacement for this missing file.") { workspace.relink(url) }
                }
            }
        }

    }

    private var tutorialExample: (url: URL, kind: TutorialExample)? {
        guard case .example(let kind) = tutorials.expected,
              let url = kind.preferred(in: workspace.examples) else { return nil }
        return (url, kind)
    }
}

/// One group's tiles. It observes the collapse state so a header's collapse hides the tiles at once. Collapsing
/// hides the tiles only; their selection and Batch membership are kept.
private struct MediaSectionGrid: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var collapse: MediaSectionCollapse
    let section: MediaSection

    var body: some View {
        if !collapse.contains(section.id) {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(section.urls, id: \.self) { file in
                    MediaTile(workspace: workspace, url: file)
                }
            }
        }
    }
}

private struct MediaTile: View {
    @ObservedObject var workspace: Workspace
    let url: URL
    var example = false
    var guidedKind: TutorialExample?

    var body: some View {
        let mark = workspace.workflow.mark(for: url)
        let selected = workspace.mediaSelection.contains(url)
        Button {
            if example {
                workspace.openExample(url)
                if let guidedKind, workspace.selection == url {
                    workspace.tutorials.perform(.example(guidedKind), source: url)
                }
            } else {
                workspace.chooseMedia(url, modifiers: NSEvent.modifierFlags)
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
                .frame(height: 55)
                .overlay(alignment: .bottomTrailing) {
                    if GradeEngine.isVideo(url) { MediaDurationBadge(catalog: workspace.mediaCatalog, url: url) }
                }
                HStack(spacing: 3) {
                    Text(workspace.mediaTitle(url)).lineLimit(2)
                    if mark != .unmarked {
                        Image(systemName: mark.icon).accessibilityLabel(mark.title)
                    }
                    if workspace.isEdited(url) {
                        Circle().fill(Color.accentColor).frame(width: 4, height: 4)
                    }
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
            workspace.page = .picture
        })
        .contextMenu {
            MediaMarkMenu(current: mark) { workspace.workflow.mark($0, urls: [url]) }
            Divider()
            EditClipboardMenuItems(workspace: workspace, source: url,
                                   targets: workspace.media.contains(url)
                                       ? workspace.editPasteTargets(clicked: url, batch: false) : [])
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, url: url, title: workspace.mediaTitle(url),
                                    detail: url.lastPathComponent, value: mark.title))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
        .tutorialTarget(guidedKind.map(TutorialTarget.example))
    }
}
