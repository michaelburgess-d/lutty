import AppKit
import LuttyCore
import SwiftUI

struct BatchBrowser: View {
    @ObservedObject var workspace: Workspace
    @StateObject private var options = Options()
    @FocusState private var searchFocused: Bool

    private final class Options: ObservableObject {
        var anchor: URL?
    }

    var body: some View {
        let assets = workspace.workflow.visibleBatchMedia(workspace.media)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search batch media", text: Binding(
                    get: { workspace.workflow.batchQuery }, set: { workspace.workflow.batchQuery = $0 }
                ))
                    .focused($searchFocused)
                    .frame(maxWidth: 235)
                LuttyPicker("Media kind", selection: Binding(
                    get: { workspace.workflow.batchKind }, set: { workspace.workflow.batchKind = $0 }
                ), choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
                LuttyPicker("Mark", selection: Binding(
                    get: { workspace.workflow.batchMarkFilter }, set: { workspace.workflow.batchMarkFilter = $0 }
                ), choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) }, showsTitle: false)
                Spacer(minLength: 0)
                LuttyIconButton(title: "Select Visible", systemImage: "checklist", shortcut: .selectVisible) {
                    workspace.batchSelection.formUnion(assets)
                }
                    .disabled(assets.isEmpty)
                LuttyIconButton(title: "Clear Selection", systemImage: "xmark", shortcut: .clearSelection) {
                    workspace.batchSelection = []
                    options.anchor = nil
                }
                .disabled(workspace.batchSelection.isEmpty)
            }
            .padding(12)
            .background(LuttyTheme.rail)

            if assets.isEmpty {
                ContentUnavailableView(workspace.media.isEmpty ? "No Media" : "No Matching Media",
                                       systemImage: "photo.on.rectangle.angled")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 124, maximum: 180), spacing: 12)], spacing: 12) {
                        ForEach(assets, id: \.self) { url in
                            AssetTile(url: url, name: workspace.mediaTitle(url), posters: workspace.posters,
                                      selected: workspace.batchSelection.contains(url),
                                      mark: workspace.workflow.mark(for: url),
                                      setMark: { workspace.workflow.mark($0, urls: [url]) },
                                      load: { await workspace.loadMediaThumbnail(url) },
                                      action: {
                                changeSelection(url, visible: assets, extends: NSEvent.modifierFlags.contains(.shift))
                            })
                        }
                    }
                    .padding(12)
                }
            }
        }
        .background(LuttyTheme.canvas)
        .onChange(of: workspace.workflow.batchQuery) { options.anchor = nil }
        .onChange(of: workspace.workflow.batchKind) { options.anchor = nil }
        .onChange(of: workspace.workflow.batchMarkFilter) { options.anchor = nil }
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            if request != 0 {
                searchFocused = true
                workspace.searchFocusRequest = 0
            }
        }
        .background {
            if workspace.awaitingCapture {
                BatchCaptureProbe(workspace: workspace)
            }
        }
    }

    private func changeSelection(_ url: URL, visible: [URL], extends: Bool) {
        if extends, let anchor = options.anchor, let a = visible.firstIndex(of: anchor), let b = visible.firstIndex(of: url) {
            workspace.batchSelection.formUnion(visible[min(a, b)...max(a, b)])
        } else if workspace.batchSelection.contains(url) {
            workspace.batchSelection.remove(url)
        } else {
            workspace.batchSelection.insert(url)
        }
        options.anchor = url
    }
}

private struct AssetTile: View {
    let url: URL
    let name: String
    let posters: MediaPosters
    let selected: Bool
    let mark: MediaMark
    let setMark: (MediaMark) -> Void
    let load: () async -> Void
    let action: () -> Void

    var body: some View {
        let poster = posters.images[url]
        let isVideo = GradeEngine.isVideo(url)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { proxy in
                    Rectangle().fill(.black.opacity(0.7))
                        .overlay {
                            if let poster {
                                Image(decorative: poster, scale: 1).resizable().scaledToFit()
                            } else {
                                Image(systemName: isVideo ? "film" : "photo").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(selected ? Color.accentColor : .white)
                                .padding(4)
                                .background(Color.black.opacity(0.65), in: Circle())
                                .padding(5)
                        }
                }
                .aspectRatio(1.4, contentMode: .fit)
                HStack {
                    Label(name, systemImage: isVideo ? "film" : "photo").lineLimit(1)
                    Spacer(minLength: 0)
                    if mark != .unmarked { Image(systemName: mark.icon).accessibilityLabel(mark.title) }
                }
                .font(LuttyTheme.secondaryFont)
            }
            .padding(6)
            .background(selected ? Color.accentColor.opacity(0.19) : Color.primary.opacity(0.05),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(selected ? Color.accentColor : Color.clear, lineWidth: 1.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            MediaMarkMenu(current: mark, apply: setMark)
        }
        .accessibilityLabel(name)
        .accessibilityValue(mark.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(url.lastPathComponent)
        .task(id: posters.revision) { await load() }
    }
}

private struct BatchCaptureProbe: NSViewRepresentable {
    let workspace: Workspace

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view, weak workspace] in
            workspace?.recordCaptureWindow(view?.window, image: nil)
        }
    }
}
