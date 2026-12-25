import AppKit
import LuttyCore
import SwiftUI

/// The media selector as one slim row, used while a video is open (`PreviewLayout.Regions.usesMediaRow`): a line of
/// small thumbnails without names, so the picture and the timeline get the height. A photo, Reel, Cull and Find Frames
/// keep the full strip or grid.
///
/// The row does what the strip does with a click, a modifier key, a double-click, a right-click and a drag. Names are
/// in the tooltip and are always spoken. "Full Strip" in its menu brings the names back and is remembered
/// (`LayoutPreferences.fullStripForVideo`).
struct MediaRow: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var tutorials: GuidedTutorials
    @ObservedObject private var versions: MediaVersionsController
    @StateObject private var showsFilters = BoolBox(false)

    init(workspace: Workspace) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _versions = ObservedObject(wrappedValue: workspace.versions)
    }

    private static let thumbnail = CGSize(width: 60, height: 36)

    var body: some View {
        let media = workspace.trayMedia
        let shown = workspace.versionStacksActive ? workspace.versionStackedURLs(for: media) : media
        let index = workspace.selection.flatMap { workspace.positions(in: shown)[$0] }
        HStack(spacing: WorkspaceTray.sharedLeadingSpacing) {
            HStack(spacing: 2) {
                sizeMenu
                filterButton
            }
            .frame(width: WorkspaceTray.sharedLeadingColumnWidth)
            .padding(.leading, WorkspaceTray.sharedLeadingInset)
            HStack(spacing: 6) {
                if shown.isEmpty {
                    Text("No files match the filter.")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                } else {
                    tiles(shown)
                }
                if workspace.activeFiltersIncludeCull { filteredNote(shown: shown.count) }
                if workspace.batchSelection.count > 1 {
                    SelectionActionBar(workspace: workspace, reveal: nil).fixedSize()
                } else if let index, shown.count > 1 {
                    steps(index: index, shown: shown)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 9)
        }
        .frame(maxHeight: .infinity)
        .overlay(alignment: .top) { LuttyDivider().allowsHitTesting(false) }
        .background { Color.clear.tutorialTarget(trayStep) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Media Tray, row")
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in
            guard request?.target == .selector else { return }
            workspace.searchFocusRequest = nil
            // After this update, so a row that has just appeared is in its window before the popover opens.
            DispatchQueue.main.async { showsFilters.value = true }
        }
    }

    // MARK: - Files

    private func tiles(_ shown: [URL]) -> some View {
        let examples = workspace.exampleFiles
        return ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 5) {
                    ForEach(Array(shown.enumerated()), id: \.element) { position, url in
                        MediaRowTile(workspace: workspace, posters: workspace.posters, url: url,
                                     isExample: examples.contains(url), shown: shown, position: position,
                                     member: versions.member(for: url), size: Self.thumbnail,
                                     guided: trayStep != nil && tutorials.isTutorialSample(url))
                            .equatable()
                            .id(url)
                    }
                }
                .padding(.horizontal, 2)
                .frame(maxHeight: .infinity)
            }
            // A band for a scroller would take a quarter of the row; the arrows, the wheel and the keys all move it.
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: workspace.selection, initial: true) { _, selection in
                if let selection { proxy.scrollTo(selection, anchor: .center) }
            }
            // Once the row has a width, and again when it changes: before then there is nothing to scroll.
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                if let selection = workspace.selection { proxy.scrollTo(selection, anchor: .center) }
            }
            .onChange(of: tutorials.expected, initial: true) { _, _ in
                guard trayStep != nil, let first = shown.first(where: { tutorials.isTutorialSample($0) }) else { return }
                proxy.scrollTo(first, anchor: .center)
            }
        }
    }

    private var trayStep: TutorialTarget? {
        switch tutorials.expected {
        case .select(let count)?: .select(count)
        case .copyForWhatsApp?: .copyForWhatsApp
        default: nil
        }
    }

    private func steps(index: Int, shown: [URL]) -> some View {
        HStack(spacing: 2) {
            step("Previous File", icon: "chevron.left", to: index - 1, in: shown, key: .previousMedia,
                 detail: "Show the previous file in the preview. The selection does not change.")
            Text("\(index + 1) of \(shown.count)")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize()
                .accessibilityLabel("File \(index + 1) of \(shown.count)")
            step("Next File", icon: "chevron.right", to: index + 1, in: shown, key: .nextMedia,
                 detail: "Show the next file in the preview. The selection does not change.")
        }
    }

    private func step(_ title: String, icon: String, to index: Int, in shown: [URL], key: ShortcutAction,
                      detail: String) -> some View {
        // The arrow keys step through photos only on the Media tab.
        TrayIconButton(title: title, systemImage: icon, detail: detail, shortcut: workspace.page == .media ? key : nil,
                       size: CGSize(width: 24, height: 30)) {
            if shown.indices.contains(index) { workspace.chooseMedia(shown[index], modifiers: []) }
        }
        .disabled(!shown.indices.contains(index))
    }

    // MARK: - Controls

    private var sizeMenu: some View {
        LuttyIconMenu(title: "Media Tray Size", systemImage: "rectangle.split.3x1",
                      detail: "A video gets one slim row so its picture can be larger. Choose the full strip or the grid "
                          + "to see file names; Lutty remembers it.", shortcut: .cycleMediaSelector) {
            Toggle("Row", isOn: .constant(true))
            Button("Full Strip") { workspace.setVideoStrip(full: true) }
            Button("Grid") { workspace.setSelectorSize(.grid) }
            Divider()
            Button("Hide") { workspace.setSelectorSize(.hidden) }
        }
        .accessibilityValue("Row")
        .accessibilityIdentifier("lutty.tray.selectorSize")
    }

    private var filterButton: some View {
        let active = workspace.activeFiltersIncludeCull
        return TrayIconButton(
            title: active ? "Filter Media · Filtered" : "Filter Media",
            systemImage: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
            detail: active
                ? "The filter hides part of the library on every tab. Click to change it."
                : "Search by name or place and show one kind or mark. The filter applies on every tab.",
            shortcut: .focusSearch, active: active, size: WorkspaceTray.edgeCellSize
        ) {
            showsFilters.value.toggle()
        }
        .popover(isPresented: $showsFilters.value, arrowEdge: .top) {
            SelectorFilterPopover(workspace: workspace)
        }
        .accessibilityLabel("Filter Media")
        .accessibilityValue(active ? "Library filtered" : "Showing all media")
        .accessibilityIdentifier("lutty.tray.filter")
    }

    private func filteredNote(shown: Int) -> some View {
        HStack(spacing: 5) {
            Text("\(shown) of \(max(shown, workspace.pictures.count)) shown")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
            Button(action: workspace.clearAllMediaFilters) {
                Text("Clear Filters")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .frame(minHeight: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .optionTooltip("Clear Filters", detail: "Show every file in the library. The selection does not change.")
        }
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.filtered")
    }
}

/// One file in the row. A selected file has a check, the file on screen has a heavier outline, and an edited file has
/// a sliders symbol, as in the strip and the grid, so no state is told by colour alone.
///
/// Like the strip's tiles, it reads its file's state once, when the row redraws, and skips its body when nothing it
/// shows has changed. Every live value the body reads must be a property compared in `==`.
private struct MediaRowTile: View, Equatable {
    let workspace: Workspace
    let posters: MediaPosters
    let url: URL
    let isExample: Bool
    let shown: [URL]
    let position: Int
    let member: MediaVersions.Member?
    let size: CGSize
    let guided: Bool
    private let title: String
    private let selected: Bool
    private let current: Bool
    private let edited: Bool
    private let mark: MediaMark
    private let cameraStars: Int
    private let isPair: Bool
    private let hideRawFrame: Bool
    /// `LuttyTheme` colours read it.
    private let appearance: LuttyAppearance

    init(workspace: Workspace, posters: MediaPosters, url: URL, isExample: Bool, shown: [URL], position: Int,
         member: MediaVersions.Member?, size: CGSize, guided: Bool) {
        self.workspace = workspace
        self.posters = posters
        self.url = url
        self.isExample = isExample
        self.shown = shown
        self.position = position
        self.member = member
        self.size = size
        self.guided = guided
        title = workspace.mediaTitle(url)
        selected = workspace.batchSelection.contains(url)
        current = workspace.selection == url
        edited = workspace.isEdited(url)
        mark = workspace.workflow.mark(for: url)
        cameraStars = workspace.cameraStars(of: url)
        isPair = workspace.picturePairs.mate(of: url) != nil
        hideRawFrame = workspace.hidesRawThumbnail(for: url)
        appearance = LuttyDesignPreferences.shared.appearance
    }

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.url == right.url && left.isExample == right.isExample && left.position == right.position
            && left.member == right.member && left.size == right.size && left.guided == right.guided
            && left.title == right.title && left.selected == right.selected && left.current == right.current
            && left.edited == right.edited && left.mark == right.mark && left.cameraStars == right.cameraStars
            && left.isPair == right.isPair && left.hideRawFrame == right.hideRawFrame && left.appearance == right.appearance
            && left.shown == right.shown
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
        Button(action: choose) {
            ZStack {
                Color.black
                MediaSelectorThumbnailImage(posters: posters, url: url, video: GradeEngine.isVideo(url), hideRawFrame: hideRawFrame)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(shape)
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(LuttyTheme.captionFont)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(LuttyTheme.accentInk, LuttyTheme.accent)
                        .padding(2)
                }
            }
            .overlay(alignment: .topLeading) {
                PictureStarsBadge(mark: mark, cameraStars: cameraStars).padding(1)
            }
            .overlay(alignment: .bottomTrailing) {
                if edited {
                    Image(systemName: "slider.horizontal.3")
                        .font(LuttyTheme.microFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.accent)
                        .padding(2)
                        .background(Color.black.opacity(0.65), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        .padding(2)
                }
            }
            .overlay {
                shape.strokeBorder(guided ? LuttyTheme.accent : current ? LuttyTheme.primary : LuttyTheme.divider,
                                   lineWidth: guided || current ? 2 : 1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { openForEditing() })
        .onDrag { workspace.dragOriginalFromMedia(url) }
        .luttyContextMenu {
            CanonicalMediaThumbnailMenu.nsMenu(workspace: workspace, url: url, inCull: false, selectable: true)
        }
        .accessibilityLabel(title)
        .accessibilityHint("Shows it in the preview. Command-click selects or deselects it.")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: selected ? "Deselect" : "Select") {
            workspace.toggleSelection(url, extends: false, shown: shown)
        }
        .modifier(MediaFactsTooltip(
            catalog: workspace.mediaCatalog, placeNames: workspace.placeNames, url: url, title: title,
            detail: EditorLabels.mediaOrigin(url, isExample: isExample)
                + "\nClick to preview. Command-click selects or deselects it; shift-click adds a range.",
            value: spoken(selected: selected, current: current, edited: edited, mark: mark)
        ))
        // Nothing else loads these: the Media tab may never have been open.
        .task(id: hideRawFrame ? nil : posters.revision) { await workspace.loadMediaThumbnail(url) }
    }

    private func spoken(selected: Bool, current: Bool, edited: Bool, mark: MediaMark) -> String {
        ["\(position + 1) of \(shown.count)", selected ? "Selected" : "Not selected", current ? "Current" : nil,
         edited ? "Edited" : nil, member.map { MediaVersions.memberBadgeText($0) }, PictureStarsBadge.spoken(mark: mark, cameraStars: cameraStars),
         isPair ? "RAW and JPEG" : nil,
         guided ? "Tutorial sample" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    private func choose() {
        let modifiers = MediaTileClick.modifiers()
        if modifiers.contains(.shift) {
            workspace.toggleSelection(url, extends: true, shown: shown)
            workspace.select(url)
        } else {
            workspace.chooseMedia(url, modifiers: modifiers)
        }
    }

    /// Double-clicking on Media goes straight to editing, as the strip's tiles do.
    private func openForEditing() {
        guard workspace.page == .media, tutorialsIdle, MediaTileClick.modifiers().isEmpty else { return }
        let policy = workspace.activeTabPolicy
        guard let page: Page = policy.isVisible(.styles) ? .looks : policy.isVisible(.picture) ? .picture : nil else { return }
        if workspace.selection != url { workspace.chooseMedia(url, modifiers: []) }
        workspace.page = page
    }

    private var tutorialsIdle: Bool { workspace.tutorials.expected == nil }
}
