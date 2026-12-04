import AppKit
import LuttyCore
import SwiftUI

/// The one selection and the current file, shared by Batch's grid, Media's catalogue and the tray's media selector
/// so each changes the same `Workspace` state the same way.
extension Workspace {
    /// Adds or removes one file, as command-click and the check badges do, or with `extends` (shift) adds every
    /// shown file between the anchor and this one. The current file does not change.
    func toggleSelection(_ url: URL, extends: Bool) {
        batchSelection = LibrarySelection.toggling(url, in: batchSelection, shown: visibleMedia,
                                                   anchor: selectionAnchor ?? selection, extends: extends)
        selectionAnchor = url
    }

    /// Adds every file shown to the selection. Selected files the filters hide stay selected.
    func selectShown() {
        batchSelection.formUnion(visibleMedia)
    }

    func clearSelection() {
        batchSelection = []
        selectionAnchor = nil
    }

    /// Appends the selection to the Unify reel in library order and opens Unify. Files already in the reel keep
    /// their place.
    func makeReelFromSelection() {
        let ordered = LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        guard !ordered.isEmpty else {
            status = "Select files to make a reel."
            return
        }
        let before = unify.selection.count
        unify.add(ordered)
        let added = unify.selection.count - before
        page = .unify
        let skipped = ordered.count - added
        let files = "\(added) selected file\(added == 1 ? "" : "s")"
        status = if added == 0 {
            ordered.count == 1 ? "The selected file is already in the reel." : "All \(ordered.count) selected files are already in the reel."
        } else if skipped == 0 {
            "Added \(files) to the end of the reel."
        } else {
            "Added \(files) to the end of the reel. \(skipped) \(skipped == 1 ? "was" : "were") already in it."
        }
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

/// The library filter and selection commands, above the current file's preview and the thumbnail grid. The filter is
/// the one Media's inspector edits too. In a narrow column the filters take their own row, so the search field,
/// kind and mark pickers stay usable.
struct BatchToolbar: View {
    static let compactWidth: CGFloat = 720

    @ObservedObject var workspace: Workspace
    var compact = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        let assets = workspace.visibleMedia
        // One layout holds both groups, so the search field keeps its identity and focus when the column narrows.
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            HStack(spacing: 8) {
                TextField("Search filenames", text: $workspace.mediaSearch)
                    .focused($searchFocused)
                    .frame(minWidth: 110, maxWidth: compact ? .infinity : 235)
                    .help("Show only files whose names contain this text. Media and the tray use the same filter.")
                LuttyPicker("Media kind", selection: $workspace.mediaKind,
                            choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
                    .fixedSize()
                LuttyPicker("Mark", selection: Binding(
                    get: { workspace.workflow.mediaMarkFilter }, set: { workspace.workflow.mediaMarkFilter = $0 }
                ), choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) }, showsTitle: false)
                    .fixedSize()
            }
            HStack(spacing: 10) {
                Text(summary(visible: assets))
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .help(summary(visible: assets))
                Spacer(minLength: 0)
                if workspace.libraryFiltersActive {
                    LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                    detail: "Show every file in the library. The selection does not change.",
                                    action: workspace.clearLibraryFilters)
                }
                LuttyIconButton(title: "Select Shown", systemImage: "checklist",
                                detail: "Add every file shown to the selection.", shortcut: .selectVisible,
                                action: workspace.selectShown)
                    .disabled(assets.isEmpty)
                LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                                detail: "Deselect every file, including files hidden by filters.",
                                shortcut: .clearSelection, action: workspace.clearSelection)
                .disabled(workspace.batchSelection.isEmpty)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LuttyTheme.rail)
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

    /// Files shown and selected. Selected files the filters hide are still applied to and exported, so the count
    /// says so.
    private func summary(visible: [URL]) -> String {
        "\(visible.count) shown · " + (workspace.batchSelection.isEmpty ? "none selected" : workspace.selectionSummary)
    }
}

/// Batch's work surface: the files that match the library filter as a thumbnail grid. The highlight and check mark
/// show the selection; a bright outline and the Current tag mark the file in the preview. Clicks follow the tray:
/// a click previews, command-click or the check toggles the file's place in the selection, shift-click adds a range.
struct BatchBrowser: View {
    @ObservedObject var workspace: Workspace
    /// Highlights the tutorial's samples while a `select` step waits for them. The tray is the step's target.
    @ObservedObject private var tutorials: GuidedTutorials

    init(workspace: Workspace) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    /// Whether a tile is one of the samples the current `select` step asks the user to select.
    private func isGuided(_ url: URL) -> Bool {
        guard case .select = tutorials.expected else { return false }
        return tutorials.isTutorialSample(url)
    }

    var body: some View {
        let visible = workspace.visibleMedia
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
                    Text("Click to preview. Command-click or the check selects or deselects a file; shift-click adds a range.")
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                              alignment: .leading, spacing: 10) {
                        ForEach(visible, id: \.self) { url in
                            tile(url).id(url)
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
            .onChange(of: tutorials.expected, initial: true) { _, _ in
                // A `select` step brings its first sample into view, as the tray does.
                if let first = visible.first(where: { isGuided($0) }) { proxy.scrollTo(first) }
            }
        }
    }

    private func tile(_ url: URL) -> some View {
        let title = workspace.mediaTitle(url)
        let origin = EditorLabels.mediaOrigin(url, isExample: workspace.examples.contains(url))
        let member = workspace.batchSelection.contains(url)
        let current = workspace.selection == url
        let mark = workspace.workflow.mark(for: url)
        // A tutorial sample the current step asks for carries an accent ring, as Media's guided example does.
        let guided = isGuided(url)
        let state: [String] = [member ? "Selected" : "Not selected", current ? "Current" : "",
                               mark == .unmarked ? "" : mark.title, origin, guided ? "Tutorial sample" : ""]
        let value = state.filter { !$0.isEmpty }.joined(separator: ", ")
        let detail = origin + "\nClick to preview. Command-click or the check selects or deselects it; shift-click adds a range."
        return ZStack(alignment: .topTrailing) {
            Button {
                workspace.chooseMedia(url, modifiers: MediaTileClick.modifiers())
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
                .overlay {
                    if guided {
                        RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.accent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { tileMenu(url, member: member, current: current, mark: mark) }
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityHint("Shows it in the preview. Command-click selects or deselects it.")
            .accessibilityAddTraits(member ? .isSelected : [])
            .optionTooltip(title, detail: detail)
            membershipBadge(url, member: member)
                .padding(6)
        }
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }

    /// The thumbnail with its badges: Current and an outline for the file in the preview, the mark and a video glyph.
    /// The selection check sits over it.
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
    private func tileMenu(_ url: URL, member: Bool, current: Bool, mark: MediaMark) -> some View {
        Button(member ? "Deselect" : "Select") { workspace.toggleSelection(url, extends: false) }
        if !current {
            Button("Show in Preview") { workspace.chooseMedia(url, modifiers: []) }
        }
        Button("Make Reel from Selection") { workspace.makeReelFromSelection() }
            .disabled(workspace.batchSelection.isEmpty)
        Divider()
        MediaMarkMenu(current: mark) { workspace.workflow.mark($0, urls: [url]) }
        Divider()
        EditClipboardMenuItems(workspace: workspace, source: url, targets: workspace.editPasteTargets(clicked: url))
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

    private func membershipBadge(_ url: URL, member: Bool) -> some View {
        Button {
            workspace.toggleSelection(url, extends: MediaTileClick.modifiers().contains(.shift))
        } label: {
            Image(systemName: member ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(member ? Color.accentColor : .white)
                .background(Color.black.opacity(0.65), in: Circle())
                .padding(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(member ? "Deselect" : "Select"): \(workspace.mediaTitle(url))")
    }

    private var emptyLibrary: some View {
        VStack(spacing: 14) {
            Image(systemName: Page.batch.icon).font(.system(size: 34)).accessibilityHidden(true)
            Text("Open a folder or add photos and videos, then select the files to apply edits to and export.")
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
        let total = workspace.media.count
        let hidden = workspace.batchSelection.count
        let library = "The filters hide \(total == 1 ? "the only file" : "all \(total) files") in the library."
        return VStack(spacing: 12) {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.system(size: 30)).accessibilityHidden(true)
            Text("No files match the filters.")
                .font(LuttyTheme.bodyFont.weight(.semibold))
            Text(hidden == 0 ? library : library + " \(hidden) selected \(hidden == 1 ? "file is" : "files are") among "
                 + "them; Apply and Export still include \(hidden == 1 ? "it" : "them").")
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                            detail: "Show every file in the library. The selection does not change.",
                            showsTitle: true, action: workspace.clearLibraryFilters)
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
