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
/// and the status line offers Show Media), Strip (one row) or Grid (a vertical grid whose top edge drags to resize
/// it and double-clicks to toggle half/full height).
///
/// One narrow column at its left edge (`edgeColumn`) holds its controls, all one width and on one axis: a vertical
/// icon toggle for the size (Strip, Grid), then the library filter. Hiding the selector is the Media toggle in the
/// status line, beside the Timeline toggle. The filter's fields are in the grid's header, or in a popover in the
/// strip. While the filter hides files its icon is filled and accented, and its popover, chip and right-click menu
/// clear it.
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
    /// Redraws Record & Composite badges while on the Record tab without eagerly creating `RecordWorkspace`.
    @StateObject private var recordChanges = RecordChanges()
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

    /// The Record workspace while the selector acts in Record modes; nil on every other tab.
    private var record: RecordWorkspace? {
        let role = workspace.traySelectorRole
        guard role == .compositeSources || role == .recordAttachments else { return nil }
        return workspace.record
    }

    /// Standardized URL of the currently focused Composite source when on `Record › Composite`.
    private var compositeFocusedURL: URL? {
        workspace.traySelectorRole == .compositeSources ? record?.composite.focusedSourceURL : nil
    }

    private func selectedCompositeSlotRole() -> CompositeSlotRole? {
        guard let composite = record?.composite,
              let partID = composite.selectedStudioPartID else { return nil }
        let aspect = CompositeAspectClass.classify(
            width: Double(max(2, composite.project.output.width)),
            height: Double(max(2, composite.project.output.height))
        )
        return composite.activeEditableLayout.slot(id: partID, aspectClass: aspect)?.role
    }

    var body: some View {
        let role = workspace.traySelectorRole
        let size = workspace.layout.selector
        // In Cull mode on Media, both Strip and Grid show burst stacks via MediaStackTile so collapsed burst members
        // keep a stable count when toggling Strip ↔ Grid (`UX-037`).
        let tiles: [CullTile]? = role == .choose && workspace.cullActive
            ? cull.tiles(for: workspace.trayMedia)
            : nil
        let media = tiles?.map(\.url) ?? workspace.trayMedia
        Group {
            if size == .grid {
                grid(media, role: role, tiles: tiles)
            } else {
                strip(media, role: role, tiles: tiles)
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
        .onChange(of: role, initial: true) {
            unifyChanges.track(unify)
            recordChanges.track(record, trayState: (role == .compositeSources || role == .recordAttachments) ? workspace.recordTrayState : nil)
            interaction.compositeRolePopoverURL = nil
            interaction.attachmentPopoverURL = nil
        }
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

    // MARK: - Strip

    private func strip(_ media: [URL], role: TraySelectorRole, tiles: [CullTile]?) -> some View {
        let stacks = Dictionary((tiles ?? []).filter(\.isStackHead).map { ($0.url, $0) },
                                uniquingKeysWith: { first, _ in first })
        let displayedMedia = (role == .choose && !workspace.cullActive && workspace.versionStacksActive)
            ? workspace.versionStackedURLs(for: media)
            : media
        let index = workspace.selection.flatMap { displayedMedia.firstIndex(of: $0) }
        let total = unfilteredTotal(for: role, shown: displayedMedia.count)
        let showsFilteredChip = workspace.activeFiltersIncludeCull
        let showsLargeFolderHint = total > 40 && !interaction.dismissedLargeFolderHint
        let revealTarget = currentRevealTarget(in: displayedMedia, role: role)
        let showsSelectionChip = (role == .choose && (!workspace.batchSelection.isEmpty || revealTarget != nil))
            || (role == .compositeSources && revealTarget != nil)
        let showsStripBar = showsFilteredChip || showsLargeFolderHint || showsSelectionChip
        return GeometryReader { geometry in
            // The scroller gets its own band under the tiles, as tall as an expanded overlay scroller, so it never
            // covers the file names. The band replaces the bottom padding.
            let clearance = scrollerClearance
            let topAllowance: CGFloat = showsStripBar ? 25 : Self.topPadding
            let effectiveLabelBand: CGFloat = showsStripBar ? 19 : Self.labelBand
            let innerHeight = max(1, geometry.size.height - topAllowance - clearance)
            let rowHeight = max(1, min(164, innerHeight))
            let thumbnailHeight = max(1, rowHeight - effectiveLabelBand)
            let pictureWidth = 1.65 * thumbnailHeight
            // One row of tiles is as wide as a typical file name rather than the picture's aspect, so names such as
            // "Pacific Ocean · Stereo" read in full. The picture fills the wider tile.
            let thumbnail = CGSize(width: min(208, max(Self.labelWidth, pictureWidth)), height: thumbnailHeight)
            let rows = [GridItem(.fixed(rowHeight), spacing: 7)]
            stripGallery(media, displayedMedia: displayedMedia, role: role, stacks: stacks, index: index,
                         total: total, rows: rows, height: rowHeight, clearance: clearance, thumbnail: thumbnail,
                         showsFilteredChip: showsFilteredChip, showsLargeFolderHint: showsLargeFolderHint,
                         showsSelectionChip: showsSelectionChip, revealTarget: revealTarget)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func stripGallery(_ media: [URL], displayedMedia: [URL], role: TraySelectorRole, stacks: [URL: CullTile],
                              index: Int?, total: Int, rows: [GridItem], height: CGFloat, clearance: CGFloat,
                              thumbnail: CGSize, showsFilteredChip: Bool, showsLargeFolderHint: Bool,
                              showsSelectionChip: Bool, revealTarget: URL?) -> some View {
        HStack(alignment: .top, spacing: 0) {
            edgeColumn(role, topInset: 3)
            VStack(alignment: .leading, spacing: 2) {
                if showsFilteredChip || showsLargeFolderHint || showsSelectionChip {
                    stripStatusBar(displayedMedia: displayedMedia, role: role, index: index, total: total,
                                   showsFilteredChip: showsFilteredChip,
                                   showsLargeFolderHint: showsLargeFolderHint,
                                   showsSelectionChip: showsSelectionChip,
                                   revealTarget: revealTarget)
                }
                stripContent(media, displayedMedia: displayedMedia, role: role, stacks: stacks, index: index,
                             rows: rows, height: height, clearance: clearance, thumbnail: thumbnail,
                             revealTarget: revealTarget, hasTopBar: showsFilteredChip || showsLargeFolderHint || showsSelectionChip)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel(role))
    }

    private func stripStatusBar(displayedMedia: [URL], role: TraySelectorRole, index: Int?, total: Int,
                                showsFilteredChip: Bool, showsLargeFolderHint: Bool,
                                showsSelectionChip: Bool, revealTarget: URL?) -> some View {
        HStack(spacing: 6) {
            if showsFilteredChip {
                filteredChip(shown: displayedMedia.count, total: total)
            }
            if showsLargeFolderHint {
                HStack(spacing: 5) {
                    Text("\(total) files — Grid shows more at once")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Button("Switch to Grid") {
                        interaction.dismissedLargeFolderHint = true
                        workspace.setSelectorSize(.grid)
                    }
                    .buttonStyle(.plain)
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    Button {
                        interaction.dismissedLargeFolderHint = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss Grid suggestion")
                    .help("Dismiss this hint.")
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.tray.largeFolderHint")
            }
            Spacer(minLength: 4)
            if showsSelectionChip {
                revealCurrentChip(displayedMedia: displayedMedia, role: role, index: index, revealTarget: revealTarget)
            }
        }
        .frame(height: 20)
        .padding(.leading, 3)
        .padding(.trailing, 9)
        .padding(.top, 3)
    }

    private func revealCurrentChip(displayedMedia: [URL], role: TraySelectorRole, index: Int?,
                                   revealTarget: URL?) -> some View {
        let labelText: String = switch role {
        case .choose:
            if !workspace.batchSelection.isEmpty {
                if let index {
                    "\(workspace.batchSelection.count) selected · \(index + 1)/\(displayedMedia.count)"
                } else {
                    "\(workspace.batchSelection.count) selected"
                }
            } else if let index {
                "Current · \(index + 1) of \(displayedMedia.count)"
            } else {
                "Reveal Current"
            }
        case .compositeSources:
            "Focused · \(record?.composite.project.sources.count ?? 0) in Composite"
        case .storyboardMembership, .recordAttachments:
            "\(displayedMedia.count) shown"
        }
        return Button {
            if revealTarget != nil {
                interaction.revealCurrentToken &+= 1
            }
        } label: {
            HStack(spacing: 4) {
                if revealTarget != nil {
                    Image(systemName: "eye.fill")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(LuttyTheme.primary)
                        .accessibilityHidden(true)
                }
                Text(labelText)
                    .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(revealTarget == nil)
        .optionTooltip("Reveal Current", detail: "Scroll the current file into view in the media selector.")
        .accessibilityLabel("Reveal Current")
        .accessibilityValue(labelText)
        .accessibilityIdentifier("lutty.tray.revealCurrent")
    }

    private func stripContent(_ media: [URL], displayedMedia: [URL], role: TraySelectorRole, stacks: [URL: CullTile],
                              index: Int?, rows: [GridItem], height: CGFloat, clearance: CGFloat,
                              thumbnail: CGSize, revealTarget: URL?, hasTopBar: Bool) -> some View {
        let exampleSet = Set(workspace.examples)
        return HStack(spacing: 5) {
            if displayedMedia.isEmpty {
                // The library has media but the filters match none. The strip keeps its place.
                Text("No matching media")
                    .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if displayedMedia.count > 1 && role == .choose {
                arrow("Previous File", detail: "Show the previous file in the preview. The selection does not change.",
                      icon: "chevron.left", enabled: (index ?? 0) > 0) {
                    if let index, index > 0 { workspace.chooseMedia(displayedMedia[index - 1], modifiers: []) }
                }
                .padding(.bottom, clearance)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    LazyHGrid(rows: rows, spacing: 8) {
                        if role == .choose, !workspace.cullActive, workspace.versionStacksActive {
                            ForEach(versions.tiles(for: media), id: \.url) { tile in
                                versionStripCell(tile, in: displayedMedia, isExample: exampleSet.contains(tile.url),
                                                 role: role, size: thumbnail).id(tile.url)
                            }
                        } else if role == .choose, workspace.cullActive {
                            ForEach(media, id: \.self) { url in
                                stripCullCell(url, in: displayedMedia, isExample: exampleSet.contains(url),
                                              role: role, size: thumbnail, stack: stacks[url]).id(url)
                            }
                        } else {
                            ForEach(media, id: \.self) { url in
                                stripTile(url, in: displayedMedia, isExample: exampleSet.contains(url), role: role,
                                          size: thumbnail,
                                          versionMember: role == .choose ? versions.member(for: url) : nil).id(url)
                            }
                        }
                    }
                    .padding(.trailing, 6)
                    // An overlay scroller draws over the content, so the content reserves its band. A legacy
                    // scroller lays itself out below the content instead.
                    .padding(.bottom, scroller.style == .overlay ? clearance : 0)
                }
                .scrollIndicators(.visible, axes: .horizontal)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .overlay(alignment: .bottom) {
                    if displayedMedia.count > 1, let index {
                        stripScrollPositionCue(index: index, count: displayedMedia.count)
                            .padding(.bottom, 1)
                    }
                }
                .onChange(of: workspace.selection, initial: true) { _, selection in
                    if role == .choose, let selection { proxy.scrollTo(selection, anchor: .center) }
                }
                .onChange(of: compositeFocusedURL) { _, focused in
                    guard role == .compositeSources, let focused,
                          let match = displayedMedia.first(where: { $0.standardizedFileURL == focused }) else { return }
                    proxy.scrollTo(match, anchor: .center)
                }
                .onChange(of: interaction.revealCurrentToken) { _, _ in
                    if let target = currentRevealTarget(in: displayedMedia, role: role) {
                        withAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
                .onChange(of: tutorials.expected, initial: true) { _, _ in
                    revealTutorialSample(in: displayedMedia, role: role, proxy: proxy)
                }
                .onChange(of: role) { _, role in revealTutorialSample(in: displayedMedia, role: role, proxy: proxy) }
            }
            .frame(height: height + clearance)
            if displayedMedia.count > 1 && role == .choose {
                arrow("Next File", detail: "Show the next file in the preview. The selection does not change.",
                      icon: "chevron.right", enabled: (index ?? -1) + 1 < displayedMedia.count) {
                    let next = (index ?? -1) + 1
                    if displayedMedia.indices.contains(next) { workspace.chooseMedia(displayedMedia[next], modifiers: []) }
                }
                .padding(.bottom, clearance)
            }
        }
        .padding(.leading, 3)
        .padding(.trailing, 9)
        .padding(.top, hasTopBar ? 0 : Self.topPadding)
    }

    /// Subtle horizontal position cue showing where the current file sits in a multi-item Strip (`UX-037`).
    private func stripScrollPositionCue(index: Int, count: Int) -> some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let thumbWidth = min(width, max(20, width / CGFloat(max(1, count))))
            let maxOffset = max(0, width - thumbWidth)
            let fraction = count > 1 ? CGFloat(index) / CGFloat(count - 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(LuttyTheme.divider.opacity(0.45))
                Capsule()
                    .fill(LuttyTheme.secondary.opacity(0.75))
                    .frame(width: thumbWidth)
                    .offset(x: maxOffset * fraction)
            }
        }
        .frame(height: 2)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func stripCullCell(_ url: URL, in shown: [URL], isExample: Bool, role: TraySelectorRole,
                               size: CGSize, stack: CullTile?) -> some View {
        if let stack, let key = stack.groupKey {
            let best = cull.isBest(url)
            MediaStackTile(count: stack.memberCount, badge: best ? .best : nil, expanded: stack.isExpanded,
                           summary: CullBrowsing.stackSummary(count: stack.memberCount, isBest: best,
                                                              mark: workspace.workflow.mark(for: url)),
                           kind: .burst,
                           toggle: { cull.toggleExpanded(key) }) {
                stripTile(url, in: shown, isExample: isExample, role: role, size: size, stackHead: true)
            }
        } else {
            stripTile(url, in: shown, isExample: isExample, role: role, size: size)
        }
    }

    @ViewBuilder
    private func versionStripCell(_ tile: MediaVersionTile, in shown: [URL], isExample: Bool,
                                  role: TraySelectorRole, size: CGSize) -> some View {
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
                kind: .version,
                toggle: { versions.toggleExpanded(key) }
            ) {
                stripTile(tile.url, in: shown, isExample: isExample, role: role, size: size, stackHead: true)
            }
        } else {
            stripTile(tile.url, in: shown, isExample: isExample, role: role, size: size, versionMember: tile.member)
        }
    }

    // MARK: - Edge column

    /// The selector's controls, in one column flush with its left edge: the size toggle (Strip | Grid), then the
    /// filter. Every cell is one width (`WorkspaceTray.edgeColumnWidth`). Both Strip and Grid use it.
    private func edgeColumn(_ role: TraySelectorRole, topInset: CGFloat) -> some View {
        let current: SelectorSize = workspace.layout.selector == .rows ? .strip : workspace.layout.selector
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                ForEach([SelectorSize.strip, .grid], id: \.self) { sizeButton($0, current: current) }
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
        .luttyContextMenu {
            let menu = LuttyNativeMenu.menu(title: "Filter Media")
            LuttyNativeMenu.addItem(
                to: menu,
                title: "Clear Filters",
                symbol: "line.3.horizontal.decrease.circle",
                enabled: active,
                toolTip: active ? "Show every file in the library. The selection does not change." : "No filters are active."
            ) {
                workspace.clearAllMediaFilters()
            }
            return menu
        }
        .accessibilityLabel("Filter Media")
        .accessibilityValue(!active ? "Showing all media"
                            : hidden > 0 ? "Library filtered, \(hidden) selected hidden" : "Library filtered")
        .accessibilityAction(named: "Clear Filters") { workspace.clearAllMediaFilters() }
        .accessibilityIdentifier("lutty.tray.filter")
    }

    private func arrow(_ title: String, detail: String, icon: String, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        TrayIconButton(title: title, systemImage: icon, detail: detail,
                       size: CGSize(width: 21, height: 30), action: action)
            .disabled(!enabled)
    }

    private func stripTile(_ url: URL, in shown: [URL], isExample: Bool, role: TraySelectorRole, size: CGSize,
                           stackHead: Bool = false, versionMember: MediaVersions.Member? = nil) -> some View {
        let title = workspace.mediaTitle(url)
        let origin = EditorLabels.mediaOrigin(url, isExample: isExample)
        let selected = isSelected(url, role: role)
        let video = GradeEngine.isVideo(url)
        let mark = workspace.workflow.mark(for: url)
        let edited = role == .choose && workspace.isEdited(url)
        let dimReject = role == .choose && workspace.cullActive && mark == .reject
        // Current marks the file in the preview (`.choose`) or the focused source (`.compositeSources`).
        let current = role == .choose
            ? (workspace.selection == url)
            : (role == .compositeSources && compositeFocusedURL == url.standardizedFileURL)
        // A tutorial sample the current step asks for carries an accent ring, as Media's guided example does.
        let guided = isGuided(url, role: role)
        return ZStack(alignment: .topTrailing) {
            Button { activate(url, role: role, shown: shown) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    ZStack {
                        Color.black
                        thumbnail(url, video: video)
                            .opacity(dimReject ? 0.55 : 1)
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .overlay(alignment: .bottomLeading) {
                        HStack(spacing: 3) {
                            if role == .choose && mark != .unmarked {
                                cornerGlyph(mark.icon, color: mark == .pick ? .green : .red)
                            }
                            if role == .choose, !stackHead, let versionMember {
                                MediaVersionMemberPill(member: versionMember)
                            }
                        }
                        .padding(3)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if video { MediaDurationBadge(catalog: workspace.mediaCatalog, url: url) }
                    }
                    .overlay(alignment: .bottom) {
                        if role == .choose && video,
                           let bins = moments.interest(for: url, committed: workspace.clipMoments(for: url))?.heatBins,
                           !bins.isEmpty {
                            MomentHeatStripView(bins: bins)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 3) {
                            if role == .choose {
                                if current { currentTag(compact: true) }
                                if workspace.cullActive {
                                    stripCullBadges(url, stackHead: stackHead)
                                } else {
                                    CullQualityBadges(analysis: cull.analyses[url],
                                                      isBest: !stackHead && cull.isBest(url), compact: true)
                                }
                            } else if role == .compositeSources || role == .recordAttachments {
                                recordRoleBadges(url, role: role, compact: true)
                            } else {
                                issueGlyph(url, role: role)
                            }
                        }
                        .padding(3)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    HStack(spacing: 3) {
                        Text(title)
                            .font(current ? LuttyTheme.secondaryFont.weight(.semibold) : LuttyTheme.secondaryFont)
                            .lineLimit(1).truncationMode(.middle)
                            .opacity(dimReject ? 0.7 : 1)
                        if edited { editedDot }
                    }
                    .frame(width: size.width, alignment: .leading)
                    .padding(.trailing, stackHead ? 44 : 0)
                }
                .padding(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                .background { tileSurface(role: role, selected: selected, current: current, grid: false) }
                .overlay { guideRing(guided) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onDrag { NSItemProvider(object: url as NSURL) }
            .popover(isPresented: Binding(
                get: { role == .compositeSources && interaction.compositeRolePopoverURL == url },
                set: { if !$0, interaction.compositeRolePopoverURL == url { interaction.compositeRolePopoverURL = nil } }
            ), arrowEdge: .top) {
                compositeRolePopover(for: url)
            }
            .popover(isPresented: Binding(
                get: { role == .recordAttachments && interaction.attachmentPopoverURL == url },
                set: { if !$0, interaction.attachmentPopoverURL == url { interaction.attachmentPopoverURL = nil } }
            ), arrowEdge: .top) {
                recordAttachmentPopover(for: url)
            }
            .luttyContextMenu(isEnabled: role != .storyboardMembership) {
                tileNativeMenu(url, role: role, selected: selected, current: current)
            }
            .accessibilityLabel(title)
            .accessibilityHint(accessibilityHint(url, role: role, selected: selected))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, placeNames: workspace.placeNames,
                                        moments: role == .choose ? moments : nil,
                                        committedMoments: role == .choose ? workspace.clipMoments(for: url) : ClipMoments(),
                                        url: url, title: title,
                                        detail: tooltip(url, origin: origin, role: role, selected: selected),
                                        value: accessibilityValue(url, role: role, origin: origin, guided: guided)))
            badge(url, role: role, selected: selected, large: false, shown: shown)
                .padding(.top, 3)
                .padding(.trailing, 4)
        }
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
                                if role == .choose, let selection, displayedMedia.contains(selection) {
                                    proxy.scrollTo(selection)
                                }
                            }
                            .onChange(of: compositeFocusedURL) { _, focused in
                                guard role == .compositeSources, let focused,
                                      let match = displayedMedia.first(where: { $0.standardizedFileURL == focused }) else { return }
                                proxy.scrollTo(match)
                            }
                            .onChange(of: interaction.revealCurrentToken) { _, _ in
                                if let target = currentRevealTarget(in: displayedMedia, role: role) {
                                    withAnimation(.easeOut(duration: 0.18)) {
                                        proxy.scrollTo(target, anchor: .center)
                                    }
                                }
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
                let canReveal = currentRevealTarget(in: media, role: role) != nil
                if canReveal {
                    Button {
                        interaction.revealCurrentToken &+= 1
                    } label: {
                        Text(summary)
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .optionTooltip("Reveal Current", detail: "\(summary). Click to scroll the current file into view.")
                    .accessibilityLabel("Reveal Current")
                    .accessibilityValue(summary)
                } else {
                    Text(summary)
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .help(summary)
                }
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
                    filteredChip(shown: media.count, total: unfilteredTotal(for: role, shown: media.count))
                }
                if role == .compositeSources || role == .recordAttachments {
                    Picker("Scope", selection: Binding(
                        get: { workspace.recordTrayState.scope },
                        set: { workspace.setTrayMediaScope($0) }
                    )) {
                        ForEach(TrayMediaScope.allCases) { scope in
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("Media scope")
                    .help("Switch between your Library folder and recorded Session Takes.")
                }
                if role == .compositeSources {
                    Toggle(isOn: Binding(
                        get: { workspace.recordTrayState.filterInCompositeOnly },
                        set: { workspace.recordTrayState.filterInCompositeOnly = $0 }
                    )) {
                        Text("In Composite")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .toggleStyle(.button)
                    .controlSize(.small)
                    .help("Show only files currently participating in Composite.")

                    let selectedCount = workspace.batchSelection.count
                    Button {
                        workspace.composeSelectedInComposite()
                    } label: {
                        Label(selectedCount > 0 ? "Compose Selected (\(selectedCount))…" : "Add Selected",
                              systemImage: "plus.rectangle.on.rectangle")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .disabled(selectedCount == 0)
                    .help(selectedCount > 0
                          ? "Add \(selectedCount) selected library file\(selectedCount == 1 ? "" : "s") to Composite with suggested roles."
                          : "Select files in Media or Batch first to add them to Composite.")

                    let singleRegionVideoURL = singleVideoForRegions()
                    Button {
                        if let videoURL = singleRegionVideoURL {
                            workspace.openInComposite(videoURL)
                        }
                    } label: {
                        Label("Open Regions…", systemImage: "viewfinder.rectangular")
                            .font(LuttyTheme.secondaryFont.weight(.medium))
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .disabled(singleRegionVideoURL == nil)
                    .help("Carve Screen & Camera regions from one selected video.")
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
            return "\(visible.count) shown · " + (workspace.batchSelection.isEmpty ? "none selected" : workspace.selectionSummary)
        case .storyboardMembership:
            return "\(visible.count) shown · \(unify?.selection.count ?? 0) in the video"
        case .compositeSources:
            let compositeCount = record?.composite.project.sources.count ?? 0
            return "\(visible.count) shown · \(compositeCount) in Composite"
        case .recordAttachments:
            let attachedCount = record?.attachedURLCount ?? 0
            return "\(visible.count) shown · \(attachedCount) attached"
        }
    }

    private func singleVideoForRegions() -> URL? {
        if workspace.batchSelection.count == 1,
           let only = workspace.batchSelection.first,
           MediaFormats.isVideo(only) {
            return only
        }
        if workspace.batchSelection.isEmpty,
           let focused = compositeFocusedURL,
           MediaFormats.isVideo(focused) {
            return focused
        }
        return nil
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

    /// The grid's top edge. Dragging it sets the grid's share of the column; double-clicking toggles between
    /// half and full allowed height while keeping the preview's 120 pt minimum height (`UX-037`).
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
        .highPriorityGesture(
            TapGesture(count: 2).onEnded { toggleGridHalfFullHeight() }
        )
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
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
        .optionTooltip("Resize Media Grid", detail: "Drag to resize, or double-click to toggle between half and full height. "
                       + "The preview keeps at least \(Int(LuttyCore.PreviewLayout.minimumCanvasHeightWithGrid)) points.")
        .accessibilityIdentifier("lutty.tray.gridResize")
    }

    private func toggleGridHalfFullHeight() {
        let floor = LuttyCore.PreviewLayout.minimumGridSelectorHeight
        let fullAllowed = max(floor, maximumGridHeight)
        let halfAllowed = max(floor, fullAllowed * 0.5)
        let target = height >= fullAllowed - 12 ? halfAllowed : fullAllowed
        setGridHeight(target)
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
                kind: .version,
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
                           kind: .burst,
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
        // Current marks the file in the preview (`.choose`) or the focused source (`.compositeSources`).
        let current = role == .choose
            ? (workspace.selection == url)
            : (role == .compositeSources && compositeFocusedURL == url.standardizedFileURL)
        let mark = workspace.workflow.mark(for: url)
        let edited = role == .choose && workspace.isEdited(url)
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
                        .overlay(alignment: .topLeading) {
                            HStack(spacing: 3) {
                                if role == .choose {
                                    if current { currentTag(compact: false) }
                                    CullQualityBadges(analysis: cull.analyses[url], isBest: !stackHead && cull.isBest(url))
                                } else if role == .compositeSources || role == .recordAttachments {
                                    recordRoleBadges(url, role: role, compact: false)
                                } else {
                                    issueGlyph(url, role: role)
                                }
                            }
                            .padding(4)
                        }
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 3) {
                                if role == .choose && workspace.cullActive {
                                    gridCullScoreBadge(url)
                                }
                                if mark != .unmarked { cornerGlyph(mark.icon, color: mark == .pick ? .green : .red) }
                                if role == .choose, !stackHead, let versionMember {
                                    MediaVersionMemberPill(member: versionMember)
                                }
                            }
                            .padding(4)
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
                    HStack(spacing: 4) {
                        Text(title)
                            .font(current ? LuttyTheme.secondaryFont.weight(.semibold) : LuttyTheme.secondaryFont)
                            .opacity(dimReject ? 0.7 : 1)
                            .lineLimit(1).truncationMode(.middle)
                        if edited { editedDot }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Room for a stack's count pill.
                    .padding(.trailing, stackHead ? 44 : 0)
                }
                .padding(6)
                .background { tileSurface(role: role, selected: selected, current: current, grid: true) }
                .overlay { guideRing(guided) }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onDrag { NSItemProvider(object: url as NSURL) }
            .popover(isPresented: Binding(
                get: { role == .compositeSources && interaction.compositeRolePopoverURL == url },
                set: { if !$0, interaction.compositeRolePopoverURL == url { interaction.compositeRolePopoverURL = nil } }
            ), arrowEdge: .top) {
                compositeRolePopover(for: url)
            }
            .popover(isPresented: Binding(
                get: { role == .recordAttachments && interaction.attachmentPopoverURL == url },
                set: { if !$0, interaction.attachmentPopoverURL == url { interaction.attachmentPopoverURL = nil } }
            ), arrowEdge: .top) {
                recordAttachmentPopover(for: url)
            }
            .luttyContextMenu(isEnabled: role != .storyboardMembership) {
                tileNativeMenu(url, role: role, selected: selected, current: current)
            }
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

    private func currentTag(compact: Bool) -> some View {
        HStack(spacing: compact ? 2 : 3) {
            Image(systemName: "eye.fill")
            Text("Current")
        }
        .font(.system(size: compact ? 9 : 10, weight: .semibold))
        .foregroundStyle(.black)
        .padding(.horizontal, compact ? 5 : 6)
        .padding(.vertical, compact ? 1.5 : 2)
        .background(LuttyTheme.primary, in: Capsule())
        .accessibilityHidden(true)
    }

    private var editedDot: some View {
        Circle()
            .fill(LuttyTheme.accent)
            .frame(width: 5, height: 5)
            .accessibilityLabel("Edited")
    }

    /// Single focus ring for Current in `.choose` (dropping the competing second outline so Current, Selected,
    /// Picked/Rejected and Edited each own one visual channel, `UX-035`). Record/Unify membership modes keep
    /// `optionSurface(selected:)`'s accent ring when not focused.
    @ViewBuilder
    private func tileSurface(role: TraySelectorRole, selected: Bool, current: Bool, grid: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
        switch role {
        case .choose:
            ZStack {
                if selected {
                    shape.fill(LuttyTheme.accent.opacity(0.08))
                }
                shape.strokeBorder(
                    current ? LuttyTheme.primary : LuttyTheme.divider,
                    lineWidth: current ? (grid ? 2 : 1.5) : 1
                )
            }
        case .compositeSources, .recordAttachments, .storyboardMembership:
            if current {
                ZStack {
                    if selected {
                        shape.fill(LuttyTheme.accent.opacity(0.07))
                    }
                    shape.strokeBorder(LuttyTheme.primary, lineWidth: grid ? 2 : 1.5)
                }
            } else {
                LuttyTheme.optionSurface(selected: selected)
            }
        }
    }

    /// Compact Cull badges for Strip tiles (`UX-094`): yellow `★` for best in burst, orange issue dot, or `"…"`
    /// while analysis is running.
    @ViewBuilder
    private func stripCullBadges(_ url: URL, stackHead: Bool) -> some View {
        let analysis = cull.analyses[url]
        if let analysis {
            let showBest = !stackHead && cull.isBest(url) && !analysis.analysisFailed
            let hasIssue = !analysis.analysisFailed && !analysis.issues.isEmpty
            if showBest || analysis.analysisFailed || hasIssue {
                HStack(spacing: 3) {
                    if showBest {
                        Image(systemName: "star.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.yellow)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.72), in: Capsule())
                    }
                    if analysis.analysisFailed {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(LuttyTheme.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.72), in: Capsule())
                            .help(analysis.failureReason ?? "This file couldn't be analysed.")
                    } else if hasIssue {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 6, height: 6)
                            .padding(3)
                            .background(.black.opacity(0.72), in: Circle())
                            .help(analysis.issues.map(\.title).joined(separator: ", "))
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(CullQualityBadges.description(analysis, isBest: !stackHead && cull.isBest(url)))
            }
        } else if cull.progress.running {
            Text("…")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel("Analysing")
        }
    }

    /// Bottom-left Cull score pill on Grid tiles, or `"…"` while analysis is running (`UX-094`).
    @ViewBuilder
    private func gridCullScoreBadge(_ url: URL) -> some View {
        if let analysis = cull.analyses[url], !analysis.analysisFailed {
            Text(CullBrowsing.displayScore(analysis))
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 3))
                .accessibilityHidden(true)
        } else if cull.analyses[url] == nil && cull.progress.running {
            Text("…")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(LuttyTheme.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 1.5)
                .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel("Analysing")
        }
    }

    /// Shared compact Filtered chip shown in both Strip and Grid whenever filters hide files (`UX-036`).
    private func filteredChip(shown: Int, total: Int) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            Text("Filtered · \(shown) of \(total) shown")
                .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
            Text("·")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)
            Button("Clear Filters", action: workspace.clearAllMediaFilters)
                .buttonStyle(.plain)
                .font(LuttyTheme.captionFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.accent)
                .optionTooltip("Clear Filters",
                               detail: "Show every file in the library. The selection does not change.")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.filtered")
    }

    private func unfilteredTotal(for role: TraySelectorRole, shown: Int) -> Int {
        switch role {
        case .choose:
            return max(shown, workspace.media.count)
        case .storyboardMembership:
            let base = workspace.media.count + (workspace.showExamples ? workspace.examples.count : 0)
            return max(shown, base)
        case .compositeSources, .recordAttachments:
            if workspace.recordTrayState.scope == .takes {
                return max(shown, record?.sessionTakeMediaURLs.count ?? 0)
            }
            return max(shown, workspace.media.count)
        }
    }

    private func currentRevealTarget(in displayedMedia: [URL], role: TraySelectorRole) -> URL? {
        switch role {
        case .choose:
            guard let selection = workspace.selection, displayedMedia.contains(selection) else { return nil }
            return selection
        case .compositeSources:
            guard let focused = compositeFocusedURL else { return nil }
            return displayedMedia.first { $0.standardizedFileURL == focused }
        case .storyboardMembership, .recordAttachments:
            return nil
        }
    }

    private func cornerGlyph(_ symbol: String, color: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 10, weight: .semibold))
            .foregroundStyle(color)
            .padding(4).background(.black.opacity(0.65), in: Circle())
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
        case .compositeSources: "Media selector, Composite sources, \(size)"
        case .recordAttachments: "Media selector, Record attachments, \(size)"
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
        case .choose:
            workspace.batchSelection.contains(url)
        case .storyboardMembership:
            unify?.contains(url) ?? false
        case .compositeSources:
            !(record?.composite.sources(matching: url).isEmpty ?? true)
        case .recordAttachments:
            record?.attachmentBadge(for: url) != nil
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
                if modifiers.isEmpty && workspace.selection == url {
                    interaction.revealCurrentToken &+= 1
                }
                workspace.chooseMedia(url, modifiers: modifiers)
            }
        case .storyboardMembership:
            unify?.toggle(url)
        case .compositeSources:
            let composite = workspace.record.composite
            let modifiers = MediaTileClick.modifiers()
            if modifiers.contains(.option) {
                interaction.compositeRolePopoverURL = url
                return
            }
            let existing = composite.sources(matching: url)
            if modifiers.contains(.command) {
                if !existing.isEmpty {
                    composite.removeSources(matching: url)
                } else {
                    interaction.compositeRolePopoverURL = url
                }
            } else if let first = existing.first {
                composite.selectedSourceID = first.id
            } else {
                // UX-246: clicking a non-member opens the anchored role menu with the inferred role first
                // tagged "Suggested" rather than adding silently.
                interaction.compositeRolePopoverURL = url
            }
        case .recordAttachments:
            let rec = workspace.record
            if rec.phase == .idle, let armed = rec.armedAttachmentTarget {
                rec.setAttachment(url, for: armed)
                rec.armedAttachmentTarget = nil
            } else {
                interaction.attachmentPopoverURL = url
            }
        }
    }

    @ViewBuilder
    private func recordRoleBadges(_ url: URL, role: TraySelectorRole, compact: Bool) -> some View {
        let primaryLabel: String? = switch role {
        case .compositeSources: record?.composite.primaryRoleBadge(for: url)
        case .recordAttachments: record?.attachmentBadge(for: url)
        default: nil
        }
        let isSuggested = role == .compositeSources && (record?.composite.hasSuggestedRole(for: url) ?? false)
        let isTake = record?.isSessionTakeURL(url) ?? false
        if primaryLabel != nil || isTake {
            HStack(spacing: 3) {
                if let primaryLabel {
                    Text(isSuggested ? "\(primaryLabel) · Suggested" : primaryLabel)
                        .font(.system(size: compact ? 8.5 : 9.5, weight: .bold))
                        .foregroundStyle(.black)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 4 : 5)
                        .padding(.vertical, compact ? 1 : 2)
                        .background(LuttyTheme.accent, in: Capsule())
                }
                if isTake {
                    Text("Take")
                        .font(.system(size: compact ? 8 : 9, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .padding(.horizontal, compact ? 4 : 5)
                        .padding(.vertical, compact ? 1 : 2)
                        .background(Color.black.opacity(0.72), in: Capsule())
                }
            }
            .allowsHitTesting(false)
        }
    }

    private func compositeRolePopover(for url: URL) -> some View {
        let composite = workspace.record.composite
        let existing = composite.sources(matching: url)
        let firstSource = existing.first
        let isSuggested = firstSource.map { composite.isRoleSuggested(for: $0.id) } ?? false
        let orderedChoices = composite.orderedRolesForMenu(for: url)
        return VStack(alignment: .leading, spacing: 6) {
            Text(workspace.mediaTitle(url))
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Divider()
            if let firstSource {
                if isSuggested {
                    Button {
                        composite.acceptSuggestedRole(for: firstSource.id)
                        interaction.compositeRolePopoverURL = nil
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(LuttyTheme.accent)
                                .frame(width: 16)
                            Text("Accept Suggested Role")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                            Spacer(minLength: 0)
                        }
                    }
                    .buttonStyle(.plain)
                    Divider()
                }
                ForEach(CompositeSourceRole.allCases, id: \.self) { sourceRole in
                    Button {
                        composite.setSourceRole(id: firstSource.id, role: sourceRole)
                        interaction.compositeRolePopoverURL = nil
                    } label: {
                        HStack {
                            Image(systemName: CompositeWorkspace.roleSymbol(sourceRole))
                                .frame(width: 16)
                            Text(CompositeWorkspace.roleTitle(sourceRole))
                            Spacer(minLength: 8)
                            if firstSource.role == sourceRole {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else {
                ForEach(orderedChoices, id: \.role) { choice in
                    Button {
                        composite.addSourceURL(url, preferredRole: choice.role)
                        interaction.compositeRolePopoverURL = nil
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: CompositeWorkspace.roleSymbol(choice.role))
                                .frame(width: 16)
                            Text("Add as \(choice.title)")
                            Spacer(minLength: 8)
                            if choice.isSuggested {
                                Text("Suggested")
                                    .font(LuttyTheme.captionFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.accent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            if MediaFormats.isStill(url) {
                Button {
                    composite.addStudioImagePart(from: url)
                    interaction.compositeRolePopoverURL = nil
                } label: {
                    HStack {
                        Image(systemName: "photo.badge.plus").frame(width: 16)
                        Text("Add as Image Overlay")
                    }
                }
                .buttonStyle(.plain)
            }
            if !existing.isEmpty {
                Divider()
                Button(role: .destructive) {
                    composite.removeSources(matching: url)
                    interaction.compositeRolePopoverURL = nil
                } label: {
                    HStack {
                        Image(systemName: "trash").frame(width: 16)
                        Text("Remove from Composite")
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(width: 240)
    }

    private func recordAttachmentPopover(for url: URL) -> some View {
        let rec = workspace.record
        let canEditAttachments = rec.phase == .idle
        let isStill = MediaFormats.isStill(url)
        let takeDir = rec.takeDirectory(containing: url)
        let attached = rec.attachmentBadge(for: url) != nil
        return VStack(alignment: .leading, spacing: 6) {
            Text(workspace.mediaTitle(url))
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Divider()
            Button {
                rec.setAttachment(url, for: .background)
                interaction.attachmentPopoverURL = nil
            } label: {
                Label("Set as Background", systemImage: "photo")
            }
            .buttonStyle(.plain)
            .disabled(!canEditAttachments)

            Button {
                rec.setContentAttachment(url)
                interaction.attachmentPopoverURL = nil
            } label: {
                Label("Set as Content", systemImage: "film")
            }
            .buttonStyle(.plain)
            .disabled(!canEditAttachments)

            Button {
                rec.setAttachment(url, for: .content1)
                interaction.attachmentPopoverURL = nil
            } label: {
                Label("Set as Content 1", systemImage: "1.square")
            }
            .buttonStyle(.plain)
            .disabled(!canEditAttachments)

            Button {
                rec.setAttachment(url, for: .content2)
                interaction.attachmentPopoverURL = nil
            } label: {
                Label("Set as Content 2", systemImage: "2.square")
            }
            .buttonStyle(.plain)
            .disabled(!canEditAttachments)

            if isStill {
                Button {
                    rec.addImageOverlayAttachment(url)
                    interaction.attachmentPopoverURL = nil
                } label: {
                    Label("Add as Image Overlay", systemImage: "photo.badge.plus")
                }
                .buttonStyle(.plain)
                .disabled(!canEditAttachments)
            }

            Divider()

            if let takeDir {
                Button {
                    rec.openTakeInReview(takeDirectory: takeDir)
                    interaction.attachmentPopoverURL = nil
                } label: {
                    Label("Open Take in Review", systemImage: "play.rectangle")
                }
                .buttonStyle(.plain)
            }

            Button {
                workspace.openCompositeTab()
                rec.composite.addSourceURL(url)
                interaction.attachmentPopoverURL = nil
            } label: {
                Label("Open in Composite", systemImage: "rectangle.3.group")
            }
            .buttonStyle(.plain)

            if attached {
                Divider()
                Button(role: .destructive) {
                    rec.clearAttachment(for: url)
                    interaction.attachmentPopoverURL = nil
                } label: {
                    Label("Remove Attachment", systemImage: "trash")
                }
                .buttonStyle(.plain)
                .disabled(!canEditAttachments)
            }
        }
        .padding(10)
        .frame(width: 220)
    }

    private func tileNativeMenu(_ url: URL, role: TraySelectorRole, selected: Bool, current: Bool) -> NSMenu? {
        switch role {
        case .choose:
            return CanonicalMediaThumbnailMenu.nsMenu(
                workspace: workspace,
                url: url,
                inCull: workspace.cullActive,
                selectable: true
            )
        case .storyboardMembership:
            return nil
        case .compositeSources:
            let composite = workspace.record.composite
            let existing = composite.sources(matching: url)
            let firstSource = existing.first
            let inComposite = firstSource != nil
            let isSuggested = firstSource.map { composite.isRoleSuggested(for: $0.id) } ?? false
            let menu = LuttyNativeMenu.menu(title: workspace.mediaTitle(url))
            if let source = firstSource {
                if isSuggested {
                    LuttyNativeMenu.addItem(to: menu, title: "Accept Suggested Role", symbol: "checkmark.circle") {
                        composite.acceptSuggestedRole(for: source.id)
                    }
                }
                LuttyNativeMenu.addSubmenu(to: menu, title: "Change Role") { submenu in
                    for sourceRole in CompositeSourceRole.allCases {
                        LuttyNativeMenu.addItem(
                            to: submenu,
                            title: CompositeWorkspace.roleTitle(sourceRole),
                            symbol: CompositeWorkspace.roleSymbol(sourceRole),
                            checked: source.role == sourceRole
                        ) {
                            composite.setSourceRole(id: source.id, role: sourceRole)
                        }
                    }
                }
            } else {
                LuttyNativeMenu.addSubmenu(to: menu, title: "Add to Composite as") { submenu in
                    for choice in composite.orderedRolesForMenu(for: url) {
                        let itemTitle = choice.isSuggested ? "\(choice.title) (Suggested)" : choice.title
                        LuttyNativeMenu.addItem(
                            to: submenu,
                            title: itemTitle,
                            symbol: CompositeWorkspace.roleSymbol(choice.role)
                        ) {
                            composite.addSourceURL(url, preferredRole: choice.role)
                        }
                    }
                    if MediaFormats.isStill(url) {
                        LuttyNativeMenu.addSeparator(to: submenu)
                        LuttyNativeMenu.addItem(to: submenu, title: "Image Overlay", symbol: "photo.badge.plus") {
                            composite.addStudioImagePart(from: url)
                        }
                    }
                }
            }
            if let slotRole = selectedCompositeSlotRole() {
                LuttyNativeMenu.addItem(to: menu, title: "Assign to Selected Layout Slot") {
                    composite.addSourceURL(url, assignToSlotRole: slotRole)
                }
            }
            if MediaFormats.isVideo(url) {
                LuttyNativeMenu.addItem(to: menu, title: "Open Regions…", symbol: "viewfinder.rectangular") {
                    workspace.openInComposite(url)
                }
            }
            if inComposite {
                LuttyNativeMenu.addItem(to: menu, title: "Remove from Composite", symbol: "trash") {
                    composite.removeSources(matching: url)
                }
            }
            if let source = firstSource,
               MediaFormats.isVideo(url) || MediaFormats.isStill(url) || source.role.isAudioOnly {
                LuttyNativeMenu.addSeparator(to: menu)
                LuttyNativeMenu.addSubmenu(to: menu, title: "Fix in Editor…") { submenu in
                    LuttyNativeMenu.addItem(to: submenu, title: "Styles", symbol: Page.looks.icon) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .looks)
                    }
                    LuttyNativeMenu.addItem(to: submenu, title: "Picture", symbol: Page.picture.icon) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .picture)
                    }
                    let hasAudioTrack = MediaFormats.isVideo(url) || source.role.isAudioOnly
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: hasAudioTrack ? "Audio" : "Audio (video or audio only)",
                        symbol: Page.audio.icon,
                        enabled: hasAudioTrack,
                        toolTip: hasAudioTrack ? "Open this source in Audio." : "Audio editing applies to video or audio clips."
                    ) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .audio)
                    }
                }
            }
            return menu
        case .recordAttachments:
            let rec = workspace.record
            let canEditAttachments = rec.phase == .idle
            let recordingReason = canEditAttachments ? nil : "Stop recording before changing attachments."
            let menu = LuttyNativeMenu.menu(title: workspace.mediaTitle(url))
            LuttyNativeMenu.addItem(to: menu, title: "Set as Background", symbol: "photo",
                                    enabled: canEditAttachments, toolTip: recordingReason) {
                rec.setAttachment(url, for: .background)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Set as Content", symbol: "film",
                                    enabled: canEditAttachments, toolTip: recordingReason) {
                rec.setContentAttachment(url)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Set as Content 1", symbol: "1.square",
                                    enabled: canEditAttachments, toolTip: recordingReason) {
                rec.setAttachment(url, for: .content1)
            }
            LuttyNativeMenu.addItem(to: menu, title: "Set as Content 2", symbol: "2.square",
                                    enabled: canEditAttachments, toolTip: recordingReason) {
                rec.setAttachment(url, for: .content2)
            }
            if MediaFormats.isStill(url) {
                LuttyNativeMenu.addItem(to: menu, title: "Add as Image Overlay", symbol: "photo.badge.plus",
                                        enabled: canEditAttachments, toolTip: recordingReason) {
                    rec.addImageOverlayAttachment(url)
                }
            }
            LuttyNativeMenu.addSeparator(to: menu)
            if let takeDir = rec.takeDirectory(containing: url) {
                LuttyNativeMenu.addItem(to: menu, title: "Open Take in Review", symbol: "play.rectangle") {
                    rec.openTakeInReview(takeDirectory: takeDir)
                }
            }
            LuttyNativeMenu.addItem(to: menu, title: "Open in Composite", symbol: "rectangle.3.group") {
                workspace.openCompositeTab()
                rec.composite.addSourceURL(url)
            }
            if rec.attachmentBadge(for: url) != nil {
                LuttyNativeMenu.addSeparator(to: menu)
                LuttyNativeMenu.addItem(to: menu, title: "Remove Attachment", symbol: "trash",
                                        enabled: canEditAttachments, toolTip: recordingReason) {
                    rec.clearAttachment(for: url)
                }
            }
            return menu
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
        case .compositeSources:
            let composite = workspace.record.composite
            let existing = composite.sources(matching: url)
            let firstSource = existing.first
            let isSuggested = firstSource.map { composite.isRoleSuggested(for: $0.id) } ?? false
            Menu {
                if let source = firstSource {
                    if isSuggested {
                        Button("Accept Suggested Role") {
                            composite.acceptSuggestedRole(for: source.id)
                        }
                        Divider()
                    }
                    Section("Change Role") {
                        ForEach(CompositeSourceRole.allCases, id: \.self) { sourceRole in
                            Button {
                                composite.setSourceRole(id: source.id, role: sourceRole)
                            } label: {
                                if source.role == sourceRole {
                                    Label(CompositeWorkspace.roleTitle(sourceRole), systemImage: "checkmark")
                                } else {
                                    Text(CompositeWorkspace.roleTitle(sourceRole))
                                }
                            }
                        }
                    }
                    Divider()
                    Button("Remove from Composite", role: .destructive) {
                        composite.removeSources(matching: url)
                    }
                } else {
                    Section("Add as") {
                        ForEach(composite.orderedRolesForMenu(for: url), id: \.role) { choice in
                            Button(choice.isSuggested ? "\(choice.title) (Suggested)" : choice.title) {
                                composite.addSourceURL(url, preferredRole: choice.role)
                            }
                        }
                        if MediaFormats.isStill(url) {
                            Divider()
                            Button("Image Overlay") {
                                composite.addStudioImagePart(from: url)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: !existing.isEmpty ? "checkmark.circle.fill" : "plus.circle.fill")
                    .font(.system(size: large ? 15 : 13, weight: .semibold))
                    .foregroundStyle(!existing.isEmpty ? LuttyTheme.accent : .white)
                    .background(Color.black.opacity(0.68), in: Circle())
                    .padding(large ? 4 : 3)
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(!existing.isEmpty ? "Change Composite role or remove: \(workspace.mediaTitle(url))" : "Add to Composite: \(workspace.mediaTitle(url))")
        case .recordAttachments:
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: large ? 15 : 13, weight: .semibold))
                    .foregroundStyle(LuttyTheme.accent)
                    .background(Color.black.opacity(0.65), in: Circle())
                    .padding(3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func accessibilityValue(_ url: URL, role: TraySelectorRole, origin: String, guided: Bool) -> String {
        let state: [String]
        switch role {
        case .choose:
            let mark = workspace.workflow.mark(for: url)
            let pendingCull = workspace.cullActive && cull.analyses[url] == nil && cull.progress.running
            state = [workspace.batchSelection.contains(url) ? "Selected" : "Not selected"]
                + (workspace.selection == url ? ["Current"] : [])
                + (workspace.isEdited(url) ? ["Edited"] : [])
                + (mark == .unmarked ? [] : [mark.title])
                + (cull.analyses[url].map { [CullQualityBadges.description($0, isBest: cull.isBest(url))] }
                    ?? (pendingCull ? ["Analysing"] : []))
        case .storyboardMembership:
            let count = unify?.selection.count ?? 0
            state = [unify?.position(of: url).map { "Source \($0) of \(count) in the video" } ?? "Not in the video"]
        case .compositeSources:
            if let badge = record?.composite.primaryRoleBadge(for: url) {
                let suggested = record?.composite.hasSuggestedRole(for: url) == true
                state = [suggested ? "In Composite as \(badge) (Suggested)" : "In Composite as \(badge)"]
            } else {
                state = ["Not in Composite"]
            }
        case .recordAttachments:
            if let badge = record?.attachmentBadge(for: url) {
                state = ["Attached as \(badge)"]
            } else {
                state = ["Not attached"]
            }
        }
        return (state + [origin, guided ? "Tutorial sample" : ""]).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func accessibilityHint(_ url: URL, role: TraySelectorRole, selected: Bool) -> String {
        switch role {
        case .choose: "Shows it in the preview. Command-click selects or deselects it."
        case .storyboardMembership:
            unify?.issues[url] ?? (selected ? "Removes it from the video." : "Adds it to the end of the video.")
        case .compositeSources:
            selected ? "Selects this source in Composite. Command-click removes it; Option-click changes its role."
                : "Opens a role menu to add this file to Composite."
        case .recordAttachments:
            record?.armedAttachmentTarget != nil
                ? "Assigns this file to the armed slot."
                : "Opens slot assignment options for Capture and Stream."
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
        case .compositeSources:
            let action = selected
                ? "Click to focus in Composite. ⌘-click removes; ⌥-click changes role; drag onto a canvas slot."
                : "Click to choose a role and add to Composite, or drag directly onto a canvas slot."
            return [origin, action].joined(separator: "\n")
        case .recordAttachments:
            let action = record?.armedAttachmentTarget.map { "Click to assign to \($0.title)." }
                ?? "Click to assign as Background, Content, or Image Overlay, or drag onto a layout slot."
            return [origin, action].joined(separator: "\n")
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
        MediaHighlightedPicker(
            title: "Media kind",
            selection: $workspace.mediaKind,
            choices: MediaKind.allCases.map { .init($0, $0.rawValue) },
            isActive: workspace.mediaKind != .all,
            showsTitle: false
        )
        .fixedSize()
        if !workspace.cullActive {
            MediaHighlightedPicker(
                title: "Mark",
                selection: Binding(
                    get: { workspace.workflow.mediaMarkFilter },
                    set: { workspace.workflow.mediaMarkFilter = $0 }
                ),
                choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) },
                isActive: workspace.workflow.mediaMarkFilter != nil,
                showsTitle: false
            )
            .fixedSize()
        }
        if showOrderControls {
            MediaSortPicker(workspace: workspace, showsTitle: false)
                .fixedSize()
            MediaGroupPicker(workspace: workspace, showsTitle: false)
                .fixedSize()
        }
    }
}

/// View state for `SelectorFilterPopover` (no `@State` in `Sources/LuttyApp/`).
@MainActor
private final class SelectorFilterPopoverState: ObservableObject {
    @Published var moreFiltersExpanded: Bool

    init(moreFiltersExpanded: Bool) {
        self.moreFiltersExpanded = moreFiltersExpanded
    }
}

/// The strip's filter popover (`UX-036`). Its search field takes focus when it opens, so Focus Search can type
/// straight in, and its collapsed `More filters` disclosure holds `MediaFilterControls` (auto-expanded whenever
/// any metadata filter inside it is active).
private struct SelectorFilterPopover: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var cull: CullController
    @StateObject private var state: SelectorFilterPopoverState
    @FocusState private var searchFocused: Bool

    init(workspace: Workspace) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _cull = ObservedObject(wrappedValue: workspace.cull)
        _state = StateObject(wrappedValue: SelectorFilterPopoverState(moreFiltersExpanded: !workspace.mediaFilter.isEmpty))
    }

    var body: some View {
        let hasMetadataFilters = !workspace.mediaFilter.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Filter Media  ⌘F").font(LuttyTheme.bodyFont.weight(.semibold))
                VStack(alignment: .leading, spacing: 8) {
                    if workspace.traySelectorRole == .compositeSources || workspace.traySelectorRole == .recordAttachments {
                        Picker("Scope", selection: Binding(
                            get: { workspace.recordTrayState.scope },
                            set: { workspace.setTrayMediaScope($0) }
                        )) {
                            ForEach(TrayMediaScope.allCases) { scope in
                                Text(scope.rawValue).tag(scope)
                            }
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.small)
                    }
                    if workspace.traySelectorRole == .compositeSources {
                        Toggle("In Composite only", isOn: Binding(
                            get: { workspace.recordTrayState.filterInCompositeOnly },
                            set: { workspace.recordTrayState.filterInCompositeOnly = $0 }
                        ))
                        .controlSize(.small)
                    }
                    SelectorFilterFields(workspace: workspace, searchFocus: $searchFocused,
                                         expands: true, showOrderControls: workspace.traySelectorRole == .choose)
                    if workspace.cullActive {
                        Text("Marks are filtered by the Cull pills above.")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        state.moreFiltersExpanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: state.moreFiltersExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                                .frame(width: 10)
                            Text("More filters")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                            if hasMetadataFilters {
                                Text("Active")
                                    .font(LuttyTheme.captionFont.weight(.semibold))
                                    .foregroundStyle(LuttyTheme.accent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(LuttyTheme.accent.opacity(0.14), in: Capsule())
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More filters")
                    .accessibilityValue(state.moreFiltersExpanded ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("lutty.tray.moreFilters")

                    if state.moreFiltersExpanded {
                        MediaFilterControls(workspace: workspace)
                    }
                }
                let shown: Int = if workspace.traySelectorRole == .choose && workspace.cullActive {
                    cull.tiles(for: workspace.trayMedia).count
                } else if workspace.traySelectorRole == .choose && workspace.versionStacksActive {
                    workspace.versionStackedURLs(for: workspace.trayMedia).count
                } else {
                    workspace.trayMedia.count
                }
                let total = max(shown, workspace.media.count)
                HStack(spacing: 8) {
                    Text(workspace.activeFiltersIncludeCull ? "\(shown) of \(total) shown" : "\(shown) shown")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.secondary)
                    Spacer(minLength: 0)
                    if workspace.activeFiltersIncludeCull {
                        LuttyIconButton(title: "Clear Filters", systemImage: "line.3.horizontal.decrease.circle",
                                        detail: "Show every file in the library. The selection does not change.",
                                        showsTitle: true, action: workspace.clearAllMediaFilters)
                    }
                }
                LuttyRowNote("Applies on every tab. The selection does not change.")
            }
            .padding(14)
        }
        .frame(width: 320)
        .frame(maxHeight: 480)
        .onAppear {
            if !workspace.mediaFilter.isEmpty {
                state.moreFiltersExpanded = true
            }
            DispatchQueue.main.async { searchFocused = true }
        }
        .onChange(of: hasMetadataFilters) { _, active in
            if active {
                state.moreFiltersExpanded = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.filterPopover")
    }
}

/// View ▸ Media Selector (`UX-019`, `UX-023`, `UX-037`): checkmarked selector size choices (`Hidden`, `Strip`,
/// `Grid`), matching the preview tray toggle and the CLI's `view selector`. Pruned `Cycle Media Selector Size`
/// and `Hide Media Selector` stay available via keyboard shortcuts and the command palette. A layout preference,
/// so it is not undoable and Automation does not record it.
struct MediaSelectorCommands: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        Picker("Media Selector", selection: Binding(
            get: { workspace.layout.selector == .rows ? .strip : workspace.layout.selector },
            set: { workspace.setSelectorSize($0) }
        )) {
            ForEach([SelectorSize.hidden, .strip, .grid], id: \.self) { size in
                Text(MediaSelector.title(size)).tag(size)
            }
        }
    }
}

/// The selector's own view state: whether the filter popover is open, tile popovers, one-time large-folder hint,
/// reveal-current triggers, and the grid's resize drag.
@MainActor
private final class SelectorInteraction: ObservableObject {
    @Published var showsFilters = false
    @Published var compositeRolePopoverURL: URL? = nil
    @Published var attachmentPopoverURL: URL? = nil
    @Published var dismissedLargeFolderHint = false
    @Published var revealCurrentToken: Int = 0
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

/// Forwards changes from `RecordWorkspace`, `CompositeWorkspace`, and `RecordTrayState` only while the selector
/// is in `.compositeSources` or `.recordAttachments` mode.
@MainActor
private final class RecordChanges: ObservableObject {
    private weak var record: RecordWorkspace?
    private weak var trayState: RecordTrayState?
    private var cancellables: Set<AnyCancellable> = []

    func track(_ record: RecordWorkspace?, trayState: RecordTrayState?) {
        guard record !== self.record || trayState !== self.trayState else { return }
        self.record = record
        self.trayState = trayState
        cancellables.removeAll()
        if let record {
            record.objectWillChange
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
            record.composite.objectWillChange
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }
        if let trayState {
            trayState.objectWillChange
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &cancellables)
        }
    }
}
