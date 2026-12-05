import AppKit
import Combine
import LuttyCore
import SwiftUI

/// The media selector at the bottom of the shared tray. It is one view for every tab: it lists the library in the
/// same place with the same size, and only the click action and badges follow the tab (`TraySelectorRole`): on
/// every tab but Unify a click shows the file and its check badge changes the one selection; on Unify a click adds
/// or removes a reel source.
///
/// Its size is a layout preference (`LayoutPreferences.selector`), the same on every tab: Hidden (it takes no room,
/// and the status line offers Show Media), Strip (one row), Rows (two compact rows) or Grid (a vertical grid whose
/// top edge drags to resize it).
///
/// One narrow column at its left edge (`edgeColumn`) holds its controls, all one width and on one axis: a vertical
/// icon toggle for the size (Strip, Rows, Grid), then the library filter. Hiding the selector is the Media toggle
/// in the status line, beside the Timeline toggle. The filter's fields are in the grid's header, or in a popover in the strip and rows. While the filter
/// hides files its icon is filled and accented, and its popover and right-click menu clear it.
struct MediaSelector: View {
    @ObservedObject var workspace: Workspace
    /// The selector's height from `PreviewLayout`, where the grid's resize drag starts.
    let height: CGFloat
    /// Height of the whole left-hand column; the grid's share of it is `LayoutPreferences.gridFraction`.
    let columnHeight: CGFloat
    /// The tallest the grid can be while the preview keeps its minimum height.
    let maximumGridHeight: CGFloat
    /// Highlights the tutorial's samples while a `select` or `reelAdd` step waits for them.
    @ObservedObject private var tutorials: GuidedTutorials
    /// Redraws the Unify badges. It tracks Unify only while that tab is open, because `Workspace.unify` loads
    /// Unify on first use.
    @StateObject private var unifyChanges = UnifyChanges()
    /// Overlay scrollers draw over the content and legacy ones take their own band; both need the same height.
    @StateObject private var scroller = ScrollerStyle()
    /// The filter popover and the grid's resize drag. The app avoids `@State`, whose macro needs Xcode's plugins.
    @StateObject private var interaction = SelectorInteraction()
    /// Cull mode's filter, stacks and quality badges (plan 51).
    @ObservedObject private var cull: CullController
    /// Clip-version stacks (plan 53).
    @ObservedObject private var versions: MediaVersionsController
    /// Automatic Moments (plan 54): heat strips and tooltips for `.choose` video tiles.
    @ObservedObject private var moments: MomentsController
    @FocusState private var gridSearchFocused: Bool

    init(workspace: Workspace, height: CGFloat = 0, columnHeight: CGFloat = 0, maximumGridHeight: CGFloat = 0) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
        _cull = ObservedObject(wrappedValue: workspace.cull)
        _versions = ObservedObject(wrappedValue: workspace.versions)
        _moments = ObservedObject(wrappedValue: workspace.moments)
        self.height = height
        self.columnHeight = columnHeight
        self.maximumGridHeight = maximumGridHeight
    }

    /// The Unify workspace while the selector edits its sources; nil on every other tab.
    private var unify: UnifyWorkspace? {
        workspace.traySelectorRole == .storyboardMembership ? workspace.unify : nil
    }

    var body: some View {
        let role = workspace.traySelectorRole
        let size = workspace.layout.selector
        // In Cull mode on Media, Grid shows burst stacks while Strip/Rows stays unstacked (with Cull filtering and
        // quality badges) so collapsed burst members don't vanish without stack UI and Next never jumps to index 0.
        let tiles: [CullTile]? = role == .choose && workspace.cullActive
            ? cull.tiles(for: workspace.trayMedia, stacksEnabled: size == .grid ? nil : false)
            : nil
        let media = tiles?.map(\.url) ?? workspace.trayMedia
        Group {
            if size == .grid {
                grid(media, role: role, tiles: tiles)
            } else {
                strip(media, role: role, size: size)
            }
        }
        .overlay(alignment: .top) {
            if size == .grid {
                resizeHandle
            } else {
                Rectangle().fill(LuttyTheme.divider).frame(height: 1).allowsHitTesting(false)
            }
        }
        // The whole tray is the `select` or `reelAdd` step's target. A background marker keeps the tray's identity,
        // and its scroll position, when the step starts and ends.
        .background { Color.clear.tutorialTarget(tutorialTarget(role)) }
        .onChange(of: role, initial: true) { unifyChanges.track(unify) }
        .onChange(of: size) { _, _ in interaction.showsFilters = false }
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in focusSearch(request) }
    }

    /// Focus Search: the grid's search field, or the strip's filter popover. Media and Styles focus the search in
    /// their own inspector instead.
    private func focusSearch(_ request: SearchFocusRequest?) {
        guard request?.target == .selector else { return }
        workspace.searchFocusRequest = nil
        // After this update, so a selector that has just appeared is in its window before the popover opens.
        DispatchQueue.main.async {
            if workspace.layout.selector == .grid { gridSearchFocused = true } else { interaction.showsFilters = true }
        }
    }

    /// The tutorial step this tray completes on the current tab: choosing files selects them; on Unify, adds them.
    private func tutorialTarget(_ role: TraySelectorRole) -> TutorialTarget? {
        switch (tutorials.expected, role) {
        case (.select(let count)?, .choose): .select(count)
        case (.reelAdd(let count)?, .storyboardMembership): .reelAdd(count)
        default: nil
        }
    }

    /// Whether a tile is one of the samples the current step asks the user to click.
    private func isGuided(_ url: URL, role: TraySelectorRole) -> Bool {
        tutorialTarget(role) != nil && tutorials.isTutorialSample(url)
    }

    /// Scrolls the first sample the step asks for into view, when the step starts or the tray changes role.
    private func revealTutorialSample(in media: [URL], role: TraySelectorRole, proxy: ScrollViewProxy,
                                      anchor: UnitPoint? = .center) {
        guard tutorialTarget(role) != nil, let first = media.first(where: { tutorials.isTutorialSample($0) }) else { return }
        proxy.scrollTo(first, anchor: anchor)
    }

    /// Space above the tiles, below the tray's divider.
    static let topPadding: CGFloat = 6
    /// Tile padding, the gap and one line of 13 pt label below a single-row thumbnail.
    static let labelBand: CGFloat = 24
    /// Narrowest single-row tile: fits about 20 characters of 13 pt label, such as "Lavender-Stereo-Demo".
    static let labelWidth: CGFloat = 144
    /// Below this width the grid's header puts its filters on their own row.
    static let compactHeaderWidth: CGFloat = 720

    /// Height of the band under the tiles that the horizontal scroller uses. An overlay scroller widens on hover
    /// to the same size a legacy scroller always takes.
    private var scrollerClearance: CGFloat {
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: scroller.style)
    }

    // MARK: - Strip and Rows

    private func strip(_ media: [URL], role: TraySelectorRole, size: SelectorSize) -> some View {
        let index = workspace.selection.flatMap { media.firstIndex(of: $0) }
        return GeometryReader { geometry in
            let compact = size == .rows
            let rowCount = compact ? 2 : 1
            let rowSpacing: CGFloat = compact ? 4 : 7
            let gaps = CGFloat(rowCount - 1) * rowSpacing
            // The scroller gets its own band under the tiles, as tall as an expanded overlay scroller, so it never
            // covers the file names. The band replaces the bottom padding.
            let clearance = scrollerClearance
            let innerHeight = max(1, geometry.size.height - Self.topPadding - clearance)
            let rowHeight = max(1, min(164, (innerHeight - gaps) / CGFloat(rowCount)))
            let baselineHeight = compact ? min(164, innerHeight) : rowHeight
            let thumbnailHeight = max(1, baselineHeight - Self.labelBand)
            let scale = compact ? SelectorSize.rows.thumbnailScale : 1
            let pictureWidth = 1.65 * thumbnailHeight
            // One row of tiles is as wide as a typical file name rather than the picture's aspect, so names such as
            // "Pacific Ocean · Stereo" read in full. The picture fills the wider tile. The rows keep their names
            // over the picture and their denser tiles.
            let thumbnail = compact
                ? CGSize(width: min(208, max(101, pictureWidth)) * scale, height: thumbnailHeight * scale)
                : CGSize(width: min(208, max(Self.labelWidth, pictureWidth)), height: thumbnailHeight)
            let rows = Array(repeating: GridItem(.fixed(rowHeight), spacing: rowSpacing), count: rowCount)
            stripGallery(media, role: role, index: index, rows: rows, height: rowHeight * CGFloat(rowCount) + gaps,
                         clearance: clearance, thumbnail: thumbnail, compact: compact)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func stripGallery(_ media: [URL], role: TraySelectorRole, index: Int?, rows: [GridItem], height: CGFloat,
                              clearance: CGFloat, thumbnail: CGSize, compact: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            edgeColumn(role, topInset: 3)
            stripContent(media, role: role, index: index, rows: rows, height: height, clearance: clearance,
                         thumbnail: thumbnail, compact: compact)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(role))
    }

    private func stripContent(_ media: [URL], role: TraySelectorRole, index: Int?, rows: [GridItem], height: CGFloat,
                              clearance: CGFloat, thumbnail: CGSize, compact: Bool) -> some View {
        let exampleSet = Set(workspace.examples)
        return HStack(spacing: 5) {
            if media.isEmpty {
                // The library has media but the filters match none. The strip keeps its place.
                Text("No matching media")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if media.count > 1 && role != .storyboardMembership {
                arrow("Previous media", detail: "Show the previous file in the preview. The selection does not change.",
                      icon: "chevron.left", enabled: (index ?? 0) > 0) {
                    if let index, index > 0 { workspace.chooseMedia(media[index - 1], modifiers: []) }
                }
                .padding(.bottom, clearance)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHGrid(rows: rows, spacing: compact ? 4 : 8) {
                        ForEach(media, id: \.self) { url in
                            stripTile(url, in: media, isExample: exampleSet.contains(url), role: role,
                                      size: thumbnail, compact: compact).id(url)
                        }
                    }
                    // An overlay scroller draws over the content, so the content reserves its band. A legacy
                    // scroller lays itself out below the content instead.
                    .padding(.bottom, scroller.style == .overlay ? clearance : 0)
                }
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: workspace.selection, initial: true) { _, selection in
                    if let selection { proxy.scrollTo(selection, anchor: .center) }
                }
                .onChange(of: tutorials.expected, initial: true) { _, _ in
                    revealTutorialSample(in: media, role: role, proxy: proxy)
                }
                .onChange(of: role) { _, role in revealTutorialSample(in: media, role: role, proxy: proxy) }
            }
            .frame(height: height + clearance)
            if media.count > 1 && role != .storyboardMembership {
                arrow("Next media", detail: "Show the next file in the preview. The selection does not change.",
                      icon: "chevron.right", enabled: (index ?? -1) + 1 < media.count) {
                    let next = (index ?? -1) + 1
                    if media.indices.contains(next) { workspace.chooseMedia(media[next], modifiers: []) }
                }
                .padding(.bottom, clearance)
            }
        }
        .padding(.leading, 3)
        .padding(.trailing, 9)
        .padding(.top, Self.topPadding)
    }

    // MARK: - Edge column

    /// The selector's controls, in one column flush with its left edge: the size toggle, then the filter. Every cell
    /// is one width (`WorkspaceTray.edgeColumnWidth`). The strip, the rows and the grid all use it.
    private func edgeColumn(_ role: TraySelectorRole, topInset: CGFloat) -> some View {
        let current = workspace.layout.selector
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach([SelectorSize.strip, .rows, .grid], id: \.self) { sizeButton($0, current: current) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Media Selector Size")
            .accessibilityValue(Self.title(current))
            .accessibilityIdentifier("lutty.tray.selectorSize")
            Rectangle().fill(LuttyTheme.divider).frame(width: 12, height: 1)
                .padding(.vertical, 2)
                .accessibilityHidden(true)
            filterButton(role)
        }
        .padding(.top, topInset)
        .frame(width: WorkspaceTray.edgeColumnWidth)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// One choice of the size toggle. The current size is accented; Hide is the tray's shared hide icon.
    private func sizeButton(_ size: SelectorSize, current: SelectorSize) -> some View {
        let selected = size == current
        return TrayIconButton(title: size == .hidden ? "Hide Media Selector" : "Media Selector: \(Self.title(size))",
                              systemImage: Self.symbol(size), detail: Self.detail(size),
                              shortcut: size == .hidden ? .toggleMediaSelector : nil, active: selected,
                              size: WorkspaceTray.edgeCellSize) {
            workspace.setSelectorSize(size)
        }
        .accessibilityLabel(size == .hidden ? "Hide Media Selector" : Self.title(size))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The library filter: search, kind and mark, which every tab shares. In the strip and rows it opens them in a
    /// popover; in the grid it puts the cursor in the header's search field. A filter is never hidden: while it
    /// hides files the icon is filled and accented, and the popover, the grid's header and a right-click clear it.
    private func filterButton(_ role: TraySelectorRole) -> some View {
        let active = workspace.activeFiltersIncludeCull
        let hidden = role == .choose ? workspace.hiddenSelectionCount : 0
        let detail = active
            ? "The filter hides part of the library on every tab. Click to change it, or right-click to clear it; the "
                + "selection does not change." + (hidden > 0 ? " \(hidden) selected file\(hidden == 1 ? " is" : "s are") hidden." : "")
            : "Search by name or place and show one kind or mark. The filter applies on every tab; the selection does "
                + "not change."
        return TrayIconButton(title: active ? "Filter Media · Filtered" : "Filter Media",
                              systemImage: active ? "line.3.horizontal.decrease.circle.fill"
                                  : "line.3.horizontal.decrease.circle",
                              detail: detail, shortcut: .focusSearch, active: active, size: WorkspaceTray.edgeCellSize) {
            if workspace.layout.selector == .grid { gridSearchFocused = true } else { interaction.showsFilters.toggle() }
        }
        .popover(isPresented: $interaction.showsFilters, arrowEdge: .top) {
            SelectorFilterPopover(workspace: workspace)
        }
        .contextMenu {
            Button("Clear Filters", action: workspace.clearAllMediaFilters).disabled(!active)
        }
        .accessibilityLabel("Filter Media")
        .accessibilityValue(!active ? "Showing all media"
                            : hidden > 0 ? "Library filtered, \(hidden) selected hidden" : "Library filtered")
        .accessibilityAction(named: "Clear Filters") { workspace.clearAllMediaFilters() }
        .accessibilityIdentifier("lutty.tray.filter")
    }

    private func arrow(_ title: String, detail: String, icon: String, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 21, height: 30).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .optionTooltip(title, detail: detail)
    }

    private func stripTile(_ url: URL, in shown: [URL], isExample: Bool, role: TraySelectorRole, size: CGSize,
                           compact: Bool) -> some View {
        let title = workspace.mediaTitle(url)
        let origin = EditorLabels.mediaOrigin(url, isExample: isExample)
        let selected = isSelected(url, role: role)
        let video = GradeEngine.isVideo(url)
        let mark = workspace.workflow.mark(for: url)
        let dimReject = role == .choose && workspace.cullActive && mark == .reject
        // The highlight shows the selection, or Unify membership; an outline marks the file in the preview.
        let current = workspace.selection == url
        // A tutorial sample the current step asks for carries an accent ring, as Media's guided example does.
        let guided = isGuided(url, role: role)
        return Button { activate(url, role: role, shown: shown) } label: {
            VStack(alignment: .leading, spacing: compact ? 3 : 2) {
                ZStack {
                    Color.black
                    thumbnail(url, video: video)
                        .opacity(dimReject ? 0.55 : 1)
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .overlay(alignment: .bottom) {
                    if compact {
                        // The rows' duration sits at the end of the name band, so it never covers the badges at
                        // the top corners; the name truncates in the middle to make room.
                        HStack(spacing: 2) {
                            if role == .choose && mark != .unmarked {
                                Image(systemName: mark.icon)
                                    .font(.system(size: 8, weight: .semibold))
                                    .foregroundStyle(mark == .pick ? Color.green : Color.red)
                                    .accessibilityHidden(true)
                            }
                            Text(title).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                                .opacity(dimReject ? 0.7 : 1)
                            Spacer(minLength: 0)
                            if video {
                                MediaDurationBadge(catalog: workspace.mediaCatalog, url: url, fontSize: 9, inset: 0)
                            }
                        }
                        .padding(.horizontal, 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.black.opacity(0.82))
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if !compact && role == .choose && mark != .unmarked {
                        cornerGlyph(mark.icon, color: mark == .pick ? .green : .red)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if !compact && video { MediaDurationBadge(catalog: workspace.mediaCatalog, url: url) }
                }
                .overlay(alignment: .bottom) {
                    if role == .choose && !compact && video,
                       let bins = moments.interest(for: url, committed: workspace.clipMoments(for: url))?.heatBins,
                       !bins.isEmpty {
                        MomentHeatStripView(bins: bins)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    badge(url, role: role, selected: selected, large: false, shown: shown)
                }
                .overlay(alignment: .topLeading) {
                    if role == .choose {
                        CullQualityBadges(analysis: cull.analyses[url], isBest: cull.isBest(url), compact: true)
                            .padding(3)
                    } else {
                        issueGlyph(url, role: role)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                if !compact {
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    Text(title).font(LuttyTheme.secondaryFont).lineLimit(1).truncationMode(.middle)
                        .opacity(dimReject ? 0.7 : 1)
                        .frame(width: size.width, alignment: .leading)
                }
            }
            .padding(compact ? EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
                     : EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
            .background { LuttyTheme.optionSurface(selected: selected) }
            .overlay {
                if current {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.7), lineWidth: 1)
                }
            }
            .overlay { guideRing(guided) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { tileMenu(url, role: role, selected: selected, current: current) }
        .accessibilityLabel(title)
        .accessibilityHint(accessibilityHint(url, role: role, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, placeNames: workspace.placeNames,
                                    moments: role == .choose ? moments : nil,
                                    committedMoments: role == .choose ? workspace.clipMoments(for: url) : ClipMoments(),
                                    url: url, title: title,
                                    detail: tooltip(url, origin: origin, role: role, selected: selected),
                                    value: accessibilityValue(url, role: role, origin: origin, guided: guided)))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }

    // MARK: - Grid

    private func grid(_ media: [URL], role: TraySelectorRole, tiles: [CullTile]?) -> some View {
        let stacks = Dictionary((tiles ?? []).filter(\.isStackHead).map { ($0.url, $0) },
                                uniquingKeysWith: { first, _ in first })
        return gridBody(media, role: role, stacks: stacks)
    }

    private func gridBody(_ media: [URL], role: TraySelectorRole, stacks: [URL: CullTile]) -> some View {
        let exampleSet = Set(workspace.examples)
        let displayedMedia = (role == .choose && workspace.versionStacksActive)
            ? workspace.versionStackedURLs(for: media)
            : media
        return GeometryReader { geometry in
            HStack(alignment: .top, spacing: 0) {
                // The same column as the strip's, below the resize handle on the grid's top edge.
                edgeColumn(role, topInset: 9)
                VStack(spacing: 0) {
                    gridHeader(displayedMedia, role: role, compact: geometry.size.width < Self.compactHeaderWidth)
                    Rectangle().fill(LuttyTheme.divider).frame(height: 1).accessibilityHidden(true)
                    if media.isEmpty {
                        noMatches
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                if role == .choose, !workspace.cullActive,
                                   let sections = workspace.mediaSections(media) {
                                    VStack(alignment: .leading, spacing: 10) {
                                        ForEach(sections) { section in
                                            MediaSectionHeader(
                                                workspace: workspace,
                                                collapse: workspace.mediaCatalog.collapse,
                                                section: section,
                                                unreadable: section.urls.filter {
                                                    workspace.mediaCatalog.unreadable.contains($0)
                                                }.count
                                            )
                                            if !workspace.mediaCatalog.collapse.contains(section.id) {
                                                versionAwareGrid(section.urls, shown: displayedMedia,
                                                                 exampleSet: exampleSet, role: role)
                                            }
                                        }
                                    }
                                    .padding(10)
                                } else if role == .choose, !workspace.cullActive {
                                    versionAwareGrid(media, shown: displayedMedia, exampleSet: exampleSet, role: role)
                                        .padding(10)
                                } else {
                                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                                              alignment: .leading, spacing: 10) {
                                        ForEach(media, id: \.self) { url in
                                            gridCell(url, shown: displayedMedia, isExample: exampleSet.contains(url),
                                                     role: role, stack: stacks[url]).id(url)
                                        }
                                    }
                                    .padding(10)
                                }
                            }
                            .scrollBounceBehavior(.basedOnSize)
                            .onChange(of: workspace.selection, initial: true) { _, selection in
                                // No anchor: the grid scrolls only when the current file is out of view.
                                if let selection, displayedMedia.contains(selection) { proxy.scrollTo(selection) }
                            }
                            .onChange(of: tutorials.expected, initial: true) { _, _ in
                                revealTutorialSample(in: media, role: role, proxy: proxy, anchor: nil)
                            }
                            .onChange(of: role) { _, role in
                                revealTutorialSample(in: media, role: role, proxy: proxy, anchor: nil)
                            }
                        }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(role))
    }

    /// The grid's header: the one library filter, what it shows and the selection commands. The size toggle is in
    /// the edge column.
    /// A narrow column puts the filters on their own row so the search field stays usable.
    private func gridHeader(_ media: [URL], role: TraySelectorRole, compact: Bool) -> some View {
        // One layout holds both groups, so the search field keeps its identity and focus when the column narrows.
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 10))
        let summary = summary(visible: media, role: role)
        return layout {
            HStack(spacing: 8) {
                SelectorFilterFields(workspace: workspace, searchFocus: $gridSearchFocused,
                                     expands: compact, showOrderControls: role == .choose)
            }
            HStack(spacing: 8) {
                Text(summary)
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                    .help(summary)
                Spacer(minLength: 0)
                if role == .choose, !workspace.cullActive, !versions.stacks.isEmpty {
                    Toggle(isOn: $versions.stacksEnabled) {
                        Label("Stacks", systemImage: "film.stack")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .optionTooltip("Version Stacks",
                                   detail: "Stack duplicates and trimmed copies under their keeper.",
                                   action: .toggleGroupStacks)
                    .accessibilityLabel("Version stacks")
                }
                if workspace.activeFiltersIncludeCull {
                    LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                    detail: "Show every file in the library. The selection does not change.",
                                    action: workspace.clearAllMediaFilters)
                        .accessibilityIdentifier("lutty.tray.filtered")
                }
                if role == .choose {
                    LuttyIconButton(title: "Select Shown", systemImage: "checklist",
                                    detail: "Add every file shown to the selection.", shortcut: .selectVisible,
                                    action: workspace.selectShown)
                        .disabled(media.isEmpty)
                    LuttyIconButton(title: "Clear Selection", systemImage: "xmark",
                                    detail: "Deselect every file, including files hidden by filters.",
                                    shortcut: .clearSelection, action: workspace.clearSelection)
                        .disabled(workspace.batchSelection.isEmpty)
                }
            }
        }
        .padding(.leading, 4)
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.selectorHeader")
    }

    /// Files shown and selected, or on Unify the files in the video. Selected files the filters hide are still
    /// applied to and exported, so the count says so.
    private func summary(visible: [URL], role: TraySelectorRole) -> String {
        switch role {
        case .choose:
            "\(visible.count) shown · " + (workspace.batchSelection.isEmpty ? "none selected" : workspace.selectionSummary)
        case .storyboardMembership:
            "\(visible.count) shown · \(unify?.selection.count ?? 0) in the video"
        }
    }

    private var noMatches: some View {
        VStack(spacing: 10) {
            Text("No files match the filters.")
                .font(LuttyTheme.bodyFont.weight(.semibold))
            LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                            detail: "Show every file in the library. The selection does not change.",
                            showsTitle: true, action: workspace.clearAllMediaFilters)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("No matching media")
    }

    /// The grid's top edge. Dragging it sets the grid's share of the column; the preview keeps its minimum height.
    private var resizeHandle: some View {
        ZStack(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
            Color.clear.frame(height: 7).contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .onHover { inside in
            guard inside != interaction.resizeCursorShown else { return }
            interaction.resizeCursorShown = inside
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if interaction.resizeCursorShown { NSCursor.pop() }
            interaction.resizeCursorShown = false
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let start = interaction.dragStartHeight ?? height
                    interaction.dragStartHeight = start
                    setGridHeight(start - value.translation.height)
                }
                .onEnded { _ in interaction.dragStartHeight = nil }
        )
        .accessibilityElement()
        .accessibilityLabel("Media grid height")
        .accessibilityValue("\(Int((displayedGridShare * 100).rounded())) percent of the column")
        .accessibilityAdjustableAction { direction in
            // The drag's rule from the displayed height, so each step moves the grid and stops at its bounds.
            let steps = switch direction {
            case .increment: 1
            case .decrement: -1
            @unknown default: 0
            }
            guard steps != 0 else { return }
            workspace.stepGridHeight(by: steps, from: height, columnHeight: columnHeight,
                                     maximumHeight: maximumGridHeight)
        }
        .optionTooltip("Resize Media Grid", detail: "Drag to give the grid more or less of the column. "
                       + "The preview keeps at least \(Int(LuttyCore.PreviewLayout.minimumCanvasHeightWithGrid)) points.")
        .accessibilityIdentifier("lutty.tray.gridResize")
    }

    /// The grid's share of the column on screen, which the canvas minimum can hold below the stored fraction, so
    /// VoiceOver speaks what the person sees. The stored fraction until the column is measured.
    private var displayedGridShare: Double {
        columnHeight > 0 ? Double(height / columnHeight) : workspace.layout.gridFraction
    }

    private func setGridHeight(_ height: CGFloat) {
        workspace.setGridHeight(height, columnHeight: columnHeight, maximumHeight: maximumGridHeight)
    }

    /// Grid cells for `.choose` outside Cull mode: wraps clip-version stack heads when enabled.
    @ViewBuilder
    private func versionAwareGrid(_ urls: [URL], shown: [URL], exampleSet: Set<URL>, role: TraySelectorRole) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                  alignment: .leading, spacing: 10) {
            if versions.stacksEnabled {
                ForEach(versions.tiles(for: urls), id: \.url) { tile in
                    versionGridCell(tile, shown: shown, isExample: exampleSet.contains(tile.url), role: role).id(tile.url)
                }
            } else {
                ForEach(urls, id: \.self) { url in
                    gridTile(url, shown: shown, isExample: exampleSet.contains(url), role: role,
                             versionMember: versions.member(for: url)).id(url)
                }
            }
        }
    }

    @ViewBuilder
    private func versionGridCell(_ tile: MediaVersionTile, shown: [URL], isExample: Bool, role: TraySelectorRole) -> some View {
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
                    mark: workspace.workflow.mark(for: tile.url),
                    confirmedTrims: confirmedTrims,
                    duplicates: duplicates
                ),
                toggle: { versions.toggleExpanded(key) }
            ) {
                gridTile(tile.url, shown: shown, isExample: isExample, role: role, stackHead: true)
            }
        } else {
            gridTile(tile.url, shown: shown, isExample: isExample, role: role, versionMember: tile.member)
        }
    }

    /// A grid tile, or in Cull mode a burst stack's head with its count and expand pill.
    @ViewBuilder
    private func gridCell(_ url: URL, shown: [URL], isExample: Bool, role: TraySelectorRole, stack: CullTile?) -> some View {
        if let stack, let key = stack.groupKey {
            let best = cull.isBest(url)
            MediaStackTile(count: stack.memberCount, badge: best ? .best : nil, expanded: stack.isExpanded,
                           summary: CullBrowsing.stackSummary(count: stack.memberCount, isBest: best,
                                                              mark: workspace.workflow.mark(for: url)),
                           toggle: { cull.toggleExpanded(key) }) {
                gridTile(url, shown: shown, isExample: isExample, role: role, stackHead: true)
            }
        } else {
            gridTile(url, shown: shown, isExample: isExample, role: role)
        }
    }

    private func gridTile(_ url: URL, shown: [URL]? = nil, isExample: Bool, role: TraySelectorRole, stackHead: Bool = false,
                          versionMember: MediaVersions.Member? = nil) -> some View {
        let title = workspace.mediaTitle(url)
        let origin = EditorLabels.mediaOrigin(url, isExample: isExample)
        let selected = isSelected(url, role: role)
        // Current marks the file in the preview, where a click shows it; on Unify a click edits the reel instead.
        let current = role == .choose && workspace.selection == url
        let mark = workspace.workflow.mark(for: url)
        let dimReject = role == .choose && workspace.cullActive && mark == .reject
        let video = GradeEngine.isVideo(url)
        let guided = isGuided(url, role: role)
        return ZStack(alignment: .topTrailing) {
            Button { activate(url, role: role, shown: shown) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Color.black
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .overlay { thumbnail(url, video: video).opacity(dimReject ? 0.55 : 1) }
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                        .overlay {
                            if current {
                                RoundedRectangle(cornerRadius: 5).strokeBorder(LuttyTheme.primary, lineWidth: 2)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            HStack(spacing: 0) {
                                if current { currentTag } else { issueGlyph(url, role: role) }
                                // Cull's cached ★ Best and issue pills, on every tab that chooses files (Batch too).
                                if role == .choose {
                                    CullQualityBadges(analysis: cull.analyses[url], isBest: !stackHead && cull.isBest(url))
                                        .padding(4)
                                }
                            }
                        }
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 3) {
                                if mark != .unmarked { cornerGlyph(mark.icon, color: mark == .pick ? .green : .red) }
                                if role == .choose, !stackHead, let versionMember {
                                    MediaVersionMemberPill(member: versionMember)
                                        .padding(.leading, mark == .unmarked ? 4 : 0)
                                        .padding(.bottom, 4)
                                }
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if video {
                                HStack(spacing: 3) {
                                    MediaDurationBadge(catalog: workspace.mediaCatalog, url: url, fontSize: 9, inset: 0)
                                    Image(systemName: "film").font(.system(size: 9, weight: .semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5).padding(.vertical, 3)
                                .background(.black.opacity(0.65), in: Capsule())
                                .padding(4)
                                .accessibilityHidden(true)
                            }
                        }
                        .overlay(alignment: .bottom) {
                            if role == .choose && video,
                               let bins = moments.interest(for: url, committed: workspace.clipMoments(for: url))?.heatBins,
                               !bins.isEmpty {
                                MomentHeatStripView(bins: bins)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                            }
                        }
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    Text(title)
                        .font(current ? LuttyTheme.secondaryFont.weight(.semibold) : LuttyTheme.secondaryFont)
                        .opacity(dimReject ? 0.7 : 1)
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        // Room for a stack's count pill.
                        .padding(.trailing, stackHead ? 44 : 0)
                }
                .padding(6)
                .background { LuttyTheme.optionSurface(selected: selected) }
                .overlay { guideRing(guided) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .contextMenu { tileMenu(url, role: role, selected: selected, current: current) }
            .accessibilityLabel(title)
            .accessibilityHint(accessibilityHint(url, role: role, selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, placeNames: workspace.placeNames,
                                        url: url, title: title,
                                        detail: tooltip(url, origin: origin, role: role, selected: selected),
                                        value: accessibilityValue(url, role: role, origin: origin, guided: guided)))
            badge(url, role: role, selected: selected, large: true, shown: shown)
                .padding(6)
        }
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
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

    private func cornerGlyph(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(4).background(.black.opacity(0.65), in: Circle()).padding(4)
            .accessibilityHidden(true)
    }

    // MARK: - Shared parts

    static func title(_ size: SelectorSize) -> String {
        switch size {
        case .hidden: "Hidden"
        case .strip: "Strip"
        case .rows: "Rows"
        case .grid: "Grid"
        }
    }

    /// What each choice of the size toggle does, for its tooltip. The same choice applies on every tab.
    static func detail(_ size: SelectorSize) -> String {
        switch size {
        case .hidden: "Hide the media selector on every tab, so the preview grows. The Media toggle in the status "
            + "line brings it back."
        case .strip: "One row of thumbnails with file names. Applies on every tab."
        case .rows: "Two compact rows of thumbnails. Applies on every tab."
        case .grid: "A grid that shows more files at once. Drag its top edge to resize it. Applies on every tab."
        }
    }

    /// Not the grid or film glyphs: those mean All and Video in the media kind filter.
    static func symbol(_ size: SelectorSize) -> String {
        switch size {
        case .hidden: "eye.slash"
        case .strip: "rectangle.split.3x1"
        case .rows: "rectangle.grid.1x2"
        case .grid: "rectangle.split.3x3"
        }
    }

    private func accessibilityLabel(_ role: TraySelectorRole) -> String {
        let size = Self.title(workspace.layout.selector).lowercased()
        return switch role {
        case .choose: "Media selector, \(size)"
        case .storyboardMembership: "Media selector, Unify sources, \(size)"
        }
    }

    @ViewBuilder
    private func thumbnail(_ url: URL, video: Bool) -> some View {
        if let image = workspace.posters.images[url] {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            Image(systemName: video ? "film" : "photo").foregroundStyle(LuttyTheme.secondary)
        }
    }

    @ViewBuilder
    private func guideRing(_ guided: Bool) -> some View {
        if guided {
            RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.accent, lineWidth: 2)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func issueGlyph(_ url: URL, role: TraySelectorRole) -> some View {
        if role == .storyboardMembership, unify?.issues[url] != nil {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                .foregroundStyle(.yellow)
                .padding(3).background(.black.opacity(0.65), in: Circle()).padding(3)
                .accessibilityHidden(true)
        }
    }

    private func isSelected(_ url: URL, role: TraySelectorRole) -> Bool {
        switch role {
        case .choose: workspace.batchSelection.contains(url)
        case .storyboardMembership: unify?.contains(url) ?? false
        }
    }

    private func activate(_ url: URL, role: TraySelectorRole, shown: [URL]? = nil) {
        switch role {
        case .choose:
            // A plain click previews the file; command toggles it and shift adds a range, as in Media's catalogue.
            // The check badge toggles without changing the preview.
            let modifiers = MediaTileClick.modifiers()
            if let shown, modifiers.contains(.shift) {
                workspace.toggleSelection(url, extends: true, shown: shown)
                workspace.select(url)
            } else {
                workspace.chooseMedia(url, modifiers: modifiers)
            }
        case .storyboardMembership:
            unify?.toggle(url)
        }
    }

    @ViewBuilder
    private func tileMenu(_ url: URL, role: TraySelectorRole, selected: Bool, current: Bool) -> some View {
        if role == .choose {
            Button(selected ? "Deselect" : "Select") { workspace.toggleSelection(url, extends: false) }
            if !current {
                Button("Show in Preview") { workspace.chooseMedia(url, modifiers: []) }
            }
            Button("Make Reel from Selection") { workspace.makeReelFromSelection() }
                .disabled(workspace.batchSelection.isEmpty)
            Divider()
            MediaMarkMenu(current: workspace.workflow.mark(for: url), enabled: workspace.libraryMarksLoaded) { workspace.markMedia($0, urls: [url]) }
            CullGroupMenu(workspace: workspace, cull: cull, url: url)
            MediaVersionsMenu(workspace: workspace, versions: versions, url: url)
            Divider()
            Button("Quick Look Original", systemImage: "eye") { workspace.toggleQuickLookOriginal(url) }
            Divider()
            EditClipboardMenuItems(workspace: workspace, source: url, targets: workspace.editPasteTargets(clicked: url))
            Divider()
            ShotMatchTileMenuItems(workspace: workspace, url: url)
        }
    }

    @ViewBuilder
    private func badge(_ url: URL, role: TraySelectorRole, selected: Bool, large: Bool,
                       shown: [URL]? = nil) -> some View {
        switch role {
        case .choose:
            Button {
                workspace.toggleSelection(url, extends: MediaTileClick.modifiers().contains(.shift), shown: shown)
            } label: {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: large ? 16 : 13, weight: .semibold))
                    .foregroundStyle(selected ? Color.accentColor : .white)
                    .background(Color.black.opacity(0.65), in: Circle())
                    .padding(large ? 4 : 3)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(selected ? "Deselect" : "Select"): \(workspace.mediaTitle(url))")
        case .storyboardMembership:
            Group {
                if let position = unify?.position(of: url) {
                    Text(position.formatted()).font(.system(size: large ? 12 : 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.black)
                        .frame(minWidth: large ? 20 : 16, minHeight: large ? 20 : 16)
                        .background(LuttyTheme.accent, in: Capsule())
                } else {
                    Image(systemName: "circle").font(.system(size: large ? 16 : 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .background(Color.black.opacity(0.65), in: Circle())
                }
            }
            .padding(3)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func accessibilityValue(_ url: URL, role: TraySelectorRole, origin: String, guided: Bool) -> String {
        let state: [String]
        switch role {
        case .choose:
            let mark = workspace.workflow.mark(for: url)
            state = [workspace.batchSelection.contains(url) ? "Selected" : "Not selected"]
                + (workspace.selection == url ? ["Current"] : [])
                + (mark == .unmarked ? [] : [mark.title])
                + (cull.analyses[url].map { [CullQualityBadges.description($0, isBest: cull.isBest(url))] } ?? [])
        case .storyboardMembership:
            let count = unify?.selection.count ?? 0
            state = [unify?.position(of: url).map { "Source \($0) of \(count) in the video" } ?? "Not in the video"]
        }
        return (state + [origin, guided ? "Tutorial sample" : ""]).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func accessibilityHint(_ url: URL, role: TraySelectorRole, selected: Bool) -> String {
        switch role {
        case .choose: "Shows it in the preview. Command-click selects or deselects it."
        case .storyboardMembership:
            unify?.issues[url] ?? (selected ? "Removes it from the video." : "Adds it to the end of the video.")
        }
    }

    private func tooltip(_ url: URL, origin: String, role: TraySelectorRole, selected: Bool) -> String {
        switch role {
        case .choose:
            return origin + "\nClick to preview. Command-click or the check selects or deselects it; shift-click adds a range."
        case .storyboardMembership:
            let count = unify?.selection.count ?? 0
            let action = unify?.position(of: url).map { "Source \($0) of \(count). Click to remove it from the video." }
                ?? "Click to add it to the end of the video."
            return [origin, action, unify?.issues[url]].compactMap { $0 }.joined(separator: "\n")
        }
    }
}

/// The one library filter's search, kind and mark. The grid's header and the strip's popover show the same fields;
/// Media's inspector edits the same values.
private struct SelectorFilterFields: View {
    @ObservedObject var workspace: Workspace
    var searchFocus: FocusState<Bool>.Binding
    /// Let the search field take the row's spare width.
    var expands = false
    /// Show shared Sort and Group pickers (enabled for `.choose` tabs such as Media and Batch, never Unify).
    var showOrderControls = false

    var body: some View {
        TextField("Search filenames or places", text: $workspace.mediaSearch)
            .focused(searchFocus)
            .frame(minWidth: 110, maxWidth: expands ? .infinity : 220)
            .help("Show only files whose names or saved place names contain this text. Every tab uses the same filter.")
            .accessibilityIdentifier("lutty.tray.search")
        LuttyPicker("Media kind", selection: $workspace.mediaKind,
                    choices: MediaKind.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
            .fixedSize()
        LuttyPicker("Mark", selection: Binding(
            get: { workspace.workflow.mediaMarkFilter }, set: { workspace.workflow.mediaMarkFilter = $0 }
        ), choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) }, showsTitle: false)
            .fixedSize()
        if showOrderControls {
            LuttyPicker("Sort", selection: $workspace.mediaSort,
                        choices: MediaSort.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
                .fixedSize()
            LuttyPicker("Group", selection: $workspace.mediaGroup,
                        choices: MediaGroup.allCases.map { .init($0, $0.rawValue) }, showsTitle: false)
                .fixedSize()
        }
    }
}

/// The strip's filter popover. Its search field takes focus when it opens, so Focus Search can type straight in.
private struct SelectorFilterPopover: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var cull: CullController
    @FocusState private var searchFocused: Bool

    init(workspace: Workspace) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _cull = ObservedObject(wrappedValue: workspace.cull)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Filter Media").font(LuttyTheme.bodyFont.weight(.semibold))
            VStack(alignment: .leading, spacing: 8) {
                SelectorFilterFields(workspace: workspace, searchFocus: $searchFocused,
                                     expands: true, showOrderControls: workspace.traySelectorRole == .choose)
            }
            let shown: Int = if workspace.traySelectorRole == .choose && workspace.cullActive {
                cull.tiles(for: workspace.trayMedia,
                           stacksEnabled: workspace.layout.selector == .grid ? nil : false).count
            } else if workspace.traySelectorRole == .choose && workspace.layout.selector == .grid
                        && workspace.versionStacksActive {
                workspace.versionStackedURLs(for: workspace.trayMedia).count
            } else {
                workspace.trayMedia.count
            }
            HStack(spacing: 8) {
                Text("\(shown) shown").font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
                if workspace.activeFiltersIncludeCull {
                    LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                    detail: "Show every file in the library. The selection does not change.",
                                    showsTitle: true, action: workspace.clearAllMediaFilters)
                }
            }
            Text("Applies on every tab. The selection does not change.")
                .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { DispatchQueue.main.async { searchFocused = true } }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.filterPopover")
    }
}

/// View ▸ Media Selector: the selector's size, the same choice as its size toggle, the shortcuts and the CLI's
/// `view selector`. A layout preference, so it is not undoable and Automation does not record it.
struct MediaSelectorCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Picker("Media Selector", selection: Binding(
            get: { workspace.layout.selector }, set: { workspace.setSelectorSize($0) }
        )) {
            ForEach(SelectorSize.allCases, id: \.self) { size in
                Text(MediaSelector.title(size)).tag(size)
            }
        }
        Button(ShortcutAction.cycleMediaSelector.title) { workspace.cycleSelectorSize() }
        Button(workspace.layout.selector == .hidden ? "Show Media Selector" : "Hide Media Selector") {
            workspace.toggleLayoutRegion(.selector)
        }
    }
}

/// The selector's own view state: whether the filter popover is open and the grid's resize drag in progress.
@MainActor
private final class SelectorInteraction: ObservableObject {
    @Published var showsFilters = false
    /// The grid's height when a drag on its top edge began.
    var dragStartHeight: CGFloat?
    var resizeCursorShown = false
}

/// The system scroller style, which follows the pointing device and the Show Scroll Bars setting.
@MainActor
private final class ScrollerStyle: ObservableObject {
    @Published private(set) var style = NSScroller.preferredScrollerStyle
    private var observer: AnyCancellable?

    init() {
        observer = NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                MainActor.assumeIsolated { self?.style = NSScroller.preferredScrollerStyle }
            }
    }
}

/// Forwards changes from the Unify workspace while the selector shows Unify sources.
@MainActor
private final class UnifyChanges: ObservableObject {
    private weak var unify: UnifyWorkspace?
    private var subscription: AnyCancellable?

    func track(_ unify: UnifyWorkspace?) {
        guard unify !== self.unify else { return }
        self.unify = unify
        subscription = unify?.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
    }
}
