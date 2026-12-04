import AppKit
import LuttyCore
import SwiftUI

/// Batch membership and the current asset, shared by Batch's thumbnail browser and the tray's media selector so both
/// change the same `Workspace` state the same way.
extension Workspace {
    /// Library media that match Batch's search, kind and mark filters, in library order.
    var batchVisibleMedia: [URL] { workflow.visibleBatchMedia(media) }

    /// Whether any Batch filter hides part of the library.
    var batchFiltersActive: Bool {
        !workflow.batchQuery.isEmpty || workflow.batchKind != .all || workflow.batchMarkFilter != nil
    }

    func clearBatchFilters() {
        workflow.batchQuery = ""
        workflow.batchKind = .all
        workflow.batchMarkFilter = nil
        batchSelectionAnchor = nil
    }

    /// A click on a Batch item: a plain click makes it the current asset in the preview; command toggles its Batch
    /// membership and shift adds the range from the last toggled item, within the items shown.
    func activateBatchItem(_ url: URL, visible: [URL], modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.shift) || modifiers.contains(.command) {
            toggleBatchMembership(url, visible: visible, extends: modifiers.contains(.shift))
        } else {
            chooseMedia(url, modifiers: [])
        }
    }

    /// Adds or removes one item, or with `extends` adds every shown item between the anchor and this one. The
    /// current asset does not change.
    func toggleBatchMembership(_ url: URL, visible: [URL], extends: Bool) {
        if extends, let anchor = batchSelectionAnchor,
           let a = visible.firstIndex(of: anchor), let b = visible.firstIndex(of: url) {
            batchSelection.formUnion(visible[min(a, b)...max(a, b)])
        } else if batchSelection.contains(url) {
            batchSelection.remove(url)
        } else {
            batchSelection.insert(url)
        }
        batchSelectionAnchor = url
    }
}

/// The modifiers of the click that activated a media tile.
@MainActor
enum MediaTileClick {
    /// The mouse event being handled carries the keys held when it was made, while the global state is read at the
    /// moment the action runs and can miss a posted or quick click. Keyboard and accessibility activation fall back
    /// to the keys held now.
    static func modifiers() -> NSEvent.ModifierFlags {
        let mouse: Set<NSEvent.EventType> = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
                                             .otherMouseDown, .otherMouseUp]
        let flags = if let event = NSApp.currentEvent, mouse.contains(event.type) {
            event.modifierFlags
        } else {
            NSEvent.modifierFlags
        }
        return flags.intersection(.deviceIndependentFlagsMask)
    }
}

/// Batch's filters and selection commands, above the current asset's preview and the thumbnail browser. In a narrow
/// column the filters take their own row, so the search field, kind and mark pickers stay usable.
struct BatchToolbar: View {
    static let compactWidth: CGFloat = 720

    @ObservedObject var workspace: Workspace
    var compact = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let assets = workspace.batchVisibleMedia
        // One layout holds both groups, so the search field keeps its identity and focus when the column narrows.
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            HStack(spacing: 8) {
                TextField("Search batch media", text: Binding(
                    get: { workspace.workflow.batchQuery }, set: { workspace.workflow.batchQuery = $0 }
                ))
                    .focused($searchFocused)
                    .frame(minWidth: 110, maxWidth: compact ? .infinity : 235)
                    .help("Show only files whose names contain this text. Focus Search moves here from anywhere on the tab.")
                LuttyPicker("Media kind", selection: Binding(
                    get: { workspace.workflow.batchKind }, set: { workspace.workflow.batchKind = $0 }
                ), choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
                    .fixedSize()
                LuttyPicker("Mark", selection: Binding(
                    get: { workspace.workflow.batchMarkFilter }, set: { workspace.workflow.batchMarkFilter = $0 }
                ), choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) }, showsTitle: false)
                    .fixedSize()
            }
            HStack(spacing: 10) {
                Text(summary(visible: assets))
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .help(summary(visible: assets))
                Spacer(minLength: 0)
                if workspace.batchFiltersActive {
                    LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                    detail: "Show every file in the library. The Batch selection does not change.",
                                    action: workspace.clearBatchFilters)
                }
                LuttyIconMenu(title: "Copy and Paste Edits", systemImage: "doc.on.clipboard",
                              detail: "Copy the previewed item's edits, or paste them onto every file in the Batch.") {
                    EditClipboardMenuItems(workspace: workspace, targets: workspace.batchSelection)
                }
                LuttyIconButton(title: "Select Visible", systemImage: "checklist",
                                detail: "Add every file shown to the Batch.", shortcut: .selectVisible) {
                    workspace.batchSelection.formUnion(assets)
                }
                    .disabled(assets.isEmpty)
                LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                                detail: "Remove every file from the Batch, including files hidden by the filters.",
                                shortcut: .clearSelection) {
                    workspace.batchSelection = []
                    workspace.batchSelectionAnchor = nil
                }
                .disabled(workspace.batchSelection.isEmpty)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.rail)
        .onChange(of: workspace.workflow.batchQuery) { workspace.batchSelectionAnchor = nil }
        .onChange(of: workspace.workflow.batchKind) { workspace.batchSelectionAnchor = nil }
        .onChange(of: workspace.workflow.batchMarkFilter) { workspace.batchSelectionAnchor = nil }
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
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.batch.toolbar")
    }

    /// Files shown and in the Batch. Batch members the filters hide are still exported, so the count says so.
    private func summary(visible: [URL]) -> String {
        let selected = workspace.batchSelection.count
        let shown = "\(visible.count) shown"
        guard selected > 0 else { return shown + ", none in Batch" }
        let hidden = workspace.batchFiltersActive ? selected - visible.filter(workspace.batchSelection.contains).count : 0
        return shown + ", \(selected) in Batch" + (hidden > 0 ? " (\(hidden) hidden by filters)" : "")
    }
}

/// Batch's work surface: the files that match Batch's filters as a thumbnail grid. The highlight and check mark
/// show Batch membership; a bright outline and the Current tag mark the asset in the preview. Clicks follow the
/// tray's media selector on Batch: a click previews, command-click or the check toggles membership, shift-click
/// adds a range.
struct BatchBrowser: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        let visible = workspace.batchVisibleMedia
        Group {
            if workspace.media.isEmpty {
                emptyLibrary
            } else if visible.isEmpty {
                noMatches
            } else {
                grid(visible)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Batch media")
        .accessibilityIdentifier("lutty.batch.browser")
    }

    private func grid(_ visible: [URL]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Click to preview. Command-click or the circle adds or removes a file; shift-click adds a range.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                              alignment: .leading, spacing: 10) {
                        ForEach(visible, id: \.self) { url in
                            tile(url, visible: visible).id(url)
                        }
                    }
                }
                .padding(12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: workspace.selection, initial: true) { _, selection in
                // No anchor: the grid scrolls only when the current asset is out of view.
                if let selection, visible.contains(selection) { proxy.scrollTo(selection) }
            }
        }
    }

    private func tile(_ url: URL, visible: [URL]) -> some View {
        let title = workspace.mediaTitle(url)
        let origin = EditorLabels.mediaOrigin(url, isExample: workspace.examples.contains(url))
        let member = workspace.batchSelection.contains(url)
        let current = workspace.selection == url
        let mark = workspace.workflow.mark(for: url)
        let state: [String] = [member ? "In Batch" : "Not in Batch", current ? "Current" : "",
                               mark == .unmarked ? "" : mark.title, origin]
        let value = state.filter { !$0.isEmpty }.joined(separator: ", ")
        let detail = origin + "\nClick to preview. Command-click or the circle adds or removes it from Batch; shift-click adds a range."
        return ZStack(alignment: .topTrailing) {
            Button {
                workspace.activateBatchItem(url, visible: visible, modifiers: MediaTileClick.modifiers())
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    picture(url, current: current, mark: mark)
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    Text(title)
                        .font(current ? LuttyTheme.secondaryFont.weight(.semibold) : LuttyTheme.secondaryFont)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(6)
                .background { LuttyTheme.optionSurface(selected: member) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { tileMenu(url, visible: visible, member: member, current: current, mark: mark) }
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityHint("Shows it in the preview. Command-click adds or removes it from Batch.")
            .accessibilityAddTraits(member ? .isSelected : [])
            .optionTooltip(title, detail: detail)
            membershipBadge(url, visible: visible, member: member)
                .padding(6)
        }
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }

    /// The thumbnail with its badges: Current and an outline for the asset in the preview, the Batch check, the
    /// mark and a video glyph.
    private func picture(_ url: URL, current: Bool, mark: MediaMark) -> some View {
        let video = GradeEngine.isVideo(url)
        return Color.black
            .aspectRatio(3 / 2, contentMode: .fit)
            .overlay { thumbnail(url, video: video) }
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay {
                if current {
                    RoundedRectangle(cornerRadius: 5).strokeBorder(LuttyTheme.primary, lineWidth: 2)
                }
            }
            .overlay(alignment: .topLeading) {
                if current { currentTag }
            }
            .overlay(alignment: .bottomLeading) {
                if mark != .unmarked { cornerGlyph(mark.icon, color: mark == .pick ? .green : .red) }
            }
            .overlay(alignment: .bottomTrailing) {
                if video { cornerGlyph("film", color: .white) }
            }
    }

    private func cornerGlyph(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(4).background(.black.opacity(0.65), in: Circle()).padding(4)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private func tileMenu(_ url: URL, visible: [URL], member: Bool, current: Bool, mark: MediaMark) -> some View {
        Button(member ? "Remove from Batch" : "Add to Batch") {
            workspace.toggleBatchMembership(url, visible: visible, extends: false)
        }
        if !current {
            Button("Show in Preview") { workspace.chooseMedia(url, modifiers: []) }
        }
        Divider()
        MediaMarkMenu(current: mark) { workspace.workflow.mark($0, urls: [url]) }
        Divider()
        EditClipboardMenuItems(workspace: workspace, source: url,
                               targets: workspace.editPasteTargets(clicked: url, batch: true))
    }

    @ViewBuilder
    private func thumbnail(_ url: URL, video: Bool) -> some View {
        if let image = workspace.posters.images[url] {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            Image(systemName: video ? "film" : "photo").foregroundStyle(LuttyTheme.secondary)
        }
    }

    private var currentTag: some View {
        HStack(spacing: 3) {
            Image(systemName: "eye.fill")
            Text("Current")
        }
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.black)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(LuttyTheme.primary, in: Capsule())
        .padding(4)
        .accessibilityHidden(true)
    }

    private func membershipBadge(_ url: URL, visible: [URL], member: Bool) -> some View {
        Button {
            workspace.toggleBatchMembership(url, visible: visible, extends: MediaTileClick.modifiers().contains(.shift))
        } label: {
            Image(systemName: member ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(member ? Color.accentColor : .white)
                .background(Color.black.opacity(0.65), in: Circle())
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(member ? "Remove from Batch" : "Add to Batch"): \(workspace.mediaTitle(url))")
    }

    private var emptyLibrary: some View {
        VStack(spacing: 14) {
            Image(systemName: Page.batch.icon).font(.system(size: 34)).accessibilityHidden(true)
            Text("Open a folder or add photos and videos, then choose the files to export or run a workflow on.")
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            HStack(spacing: 8) {
                LuttyIconButton(title: "Open Folder", systemImage: "folder", shortcut: .openFolder, showsTitle: true,
                                action: workspace.openFolder)
                LuttyIconButton(title: "Add Media Files", systemImage: "plus", detail: "Choose photos or videos from disk.",
                                shortcut: .importMedia, showsTitle: true, action: workspace.importMedia)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No media open")
        .accessibilityIdentifier("lutty.batch.empty")
    }

    private var noMatches: some View {
        let hidden = workspace.batchSelection.count
        return VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 30)).accessibilityHidden(true)
            Text("No files match the Batch filters.")
                .font(LuttyTheme.bodyFont.weight(.semibold))
            Text(hidden == 0 ? "\(workspace.media.count) files in the library are hidden."
                 : "\(workspace.media.count) files in the library are hidden. \(hidden) in the Batch still export.")
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                            detail: "Show every file in the library. The Batch selection does not change.",
                            showsTitle: true, action: workspace.clearBatchFilters)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No matching media")
        .accessibilityIdentifier("lutty.batch.noMatches")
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
