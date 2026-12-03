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

enum MediaKind: String, CaseIterable { case all = "All", still = "Stills", video = "Video" }
enum MediaSort: String, CaseIterable { case name = "Name", modified = "Modified" }

struct MediaPanel: View {
    @ObservedObject var workspace: Workspace
    @FocusState private var searchFocused: Bool

    var body: some View {
        HStack {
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
            LuttyIconButton(title: "Quick Export", systemImage: "bolt", detail: workspace.workflow.lastExport.map {
                "\(ExportTarget(rawValue: $0.preset)?.title ?? $0.preset) · \($0.destination?.path ?? "Beside source")"
            } ?? "Choose an export preset first.", shortcut: .quickExport, action: workspace.quickExport)
                .disabled(workspace.selection == nil)
            LuttyIconButton(title: "Reset Edits", systemImage: "arrow.counterclockwise",
                            detail: "Restore the current media item’s original edit settings.",
                            shortcut: .resetEdits, action: workspace.resetCurrentEdits)
                .disabled(workspace.selection == nil)
        }
        PhotosImportControl(workspace: workspace)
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
                      choices: MediaKind.allCases.map { .init($0, $0.rawValue) })
        LuttyPicker("Sort", selection: $workspace.mediaSort, choices: MediaSort.allCases.map { .init($0, $0.rawValue) })
        LuttyPicker("Mark", selection: Binding(
            get: { workspace.workflow.mediaMarkFilter },
            set: { workspace.workflow.mediaMarkFilter = $0 }
        ), choices: [.init(nil, "All")] + MediaMark.allCases.map { .init($0, $0.title) })
        LuttyIconButton(title: "Select Picks for Batch", systemImage: "flag.fill", action: workspace.selectPicksForBatch)
            .disabled(!workspace.media.contains { workspace.workflow.mark(for: $0) == .pick })
        Toggle("Include Subfolders", isOn: $workspace.includeSubfolders)
            .onChange(of: workspace.includeSubfolders) { workspace.rescanFolder() }
        let examples = workspace.workflow.visibleMarkedMedia(workspace.visibleExamples)
        if !examples.isEmpty {
            DisclosureGroup("Examples", isExpanded: $workspace.showExamples) {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    ForEach(examples, id: \.self) { file in
                        MediaTile(workspace: workspace, url: file, example: true)
                    }
                }
                .padding(.top, 5)
            }
        }
        let exampleSet = Set(workspace.examples)
        let folderMedia = workspace.visibleMedia.filter { !exampleSet.contains($0) }
        if !folderMedia.isEmpty {
            Text(workspace.currentFolder?.lastPathComponent ?? "Opened media").font(.subheadline.weight(.semibold))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(folderMedia, id: \.self) { file in
                    MediaTile(workspace: workspace, url: file)
                }
            }
        }
        if !workspace.missingFiles.isEmpty {
            Divider()
            Text("Missing Media").font(.headline)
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
}

private struct MediaTile: View {
    @ObservedObject var workspace: Workspace
    let url: URL
    var example = false

    var body: some View {
        let mark = workspace.workflow.mark(for: url)
        let selected = workspace.mediaSelection.contains(url)
        Button {
            if example {
                workspace.openExample(url)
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
                HStack(spacing: 3) {
                    Text(workspace.mediaTitle(url)).lineLimit(2)
                    if mark != .unmarked {
                        Image(systemName: mark.icon).accessibilityLabel(mark.title)
                    }
                    if workspace.isEdited(url) {
                        Circle().fill(Color.accentColor).frame(width: 4, height: 4)
                    }
                }
                .font(.system(size: 12, weight: .medium))
            }
            .padding(6)
            .background { LuttyTheme.optionSurface(selected: selected) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded {
            workspace.openExample(url)
            workspace.page = .picture
        })
        .contextMenu {
            MediaMarkMenu(current: mark) { workspace.workflow.mark($0, urls: [url]) }
        }
        .accessibilityValue(mark.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .optionTooltip(workspace.mediaTitle(url), detail: url.lastPathComponent)
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }
}
