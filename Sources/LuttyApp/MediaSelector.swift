import AppKit
import Combine
import LuttyCore
import SwiftUI
import LuttyUnify
import LuttyComposite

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
    @ObservedObject private var settings = LuttySettings.shared
    @FocusState private var gridSearchFocused: Bool

    /// Kept with the other dismissed tips, so Settings brings it back with them.
    private static let gridHintTipID = "media.gridForLargeFolders"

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

    /// The Record workspace while the selector acts in Composite mode; nil on every other tab.
    private var record: RecordWorkspace? {
        MediaSelectorHelpers.record(workspace: workspace, role: workspace.traySelectorRole)
    }

    /// Standardized URL of the currently focused Composite source when on `Record › Composite`.
    private var compositeFocusedURL: URL? {
        MediaSelectorHelpers.compositeFocusedURL(workspace: workspace, role: workspace.traySelectorRole)
    }

    var body: some View {
        let _ = BodyCounts.note("MediaSelector")
        let role = workspace.traySelectorRole
        let size = workspace.columnRegions.selector
        let rawMedia = workspace.trayMedia
        // In Cull mode on Media, both Strip and Grid show burst stacks via MediaStackTile so collapsed burst members
        // keep a stable count when toggling Strip ↔ Grid (`UX-037`).
        let tiles: [CullTile]? = role == .choose && workspace.cullActive
            ? cull.tiles(for: rawMedia)
            : nil
        let media = tiles.map { interaction.urls(of: $0) } ?? rawMedia
        Group {
            if size == .grid {
                MediaSelectorGridBody(
                    workspace: workspace,
                    tutorials: tutorials,
                    cull: cull,
                    versions: versions,
                    moments: moments,
                    interaction: interaction,
                    unifyChanges: unifyChanges,
                    recordChanges: recordChanges,
                    rawMedia: rawMedia,
                    role: role,
                    tiles: tiles,
                    gridSearchFocused: $gridSearchFocused
                )
            } else {
                strip(media, role: role, tiles: tiles)
            }
        }
        .overlay(alignment: .top) {
            if size == .grid {
                resizeHandle
            } else {
                LuttyDivider().allowsHitTesting(false)
            }
        }
        // The whole tray is the target of the `select`, `reelAdd` and `copyForWhatsApp` steps. A background marker keeps
        // the tray's identity, and its scroll position, when the step starts and ends.
        .background { Color.clear.tutorialTarget(MediaSelectorHelpers.tutorialTarget(role, tutorials: tutorials)) }
        .onChange(of: role, initial: true) {
            unifyChanges.track(MediaSelectorHelpers.unify(workspace: workspace, role: role))
            recordChanges.track(
                MediaSelectorHelpers.record(workspace: workspace, role: role),
                trayState: role == .compositeSources ? workspace.recordTrayState : nil
            )
            interaction.compositeRolePopoverURL = nil
        }
        .onChange(of: size) { _, _ in
            interaction.showsFilters = false
            interaction.showsGridFilters = false
        }
        .onChange(of: workspace.searchFocusRequest, initial: true) { _, request in focusSearch(request) }
    }

    /// Focus Search: the grid's search field, or the strip's filter popover. Media (when not in Grid) and Styles
    /// focus the search in their own inspector instead.
    private func focusSearch(_ request: SearchFocusRequest?) {
        guard request?.target == .selector else { return }
        workspace.searchFocusRequest = nil
        // After this update, so a selector that has just appeared is in its window before the popover opens.
        DispatchQueue.main.async {
            if workspace.columnRegions.selector == .grid { gridSearchFocused = true } else { interaction.showsFilters = true }
        }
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
        let index = workspace.selection.flatMap { workspace.positions(in: displayedMedia)[$0] }
        let total = MediaSelectorHelpers.unfilteredTotal(for: role, shown: displayedMedia.count, workspace: workspace)
        let showsFilteredChip = workspace.activeFiltersIncludeCull
        let showsCatalogProgress = role == .choose
            && (versions.confirming || (workspace.mediaCatalogMetadataNeeded && workspace.mediaCatalog.isReading))
        let showsLargeFolderHint = total > 40 && !settings.isTipDismissed(Self.gridHintTipID)
        let revealTarget = MediaSelectorHelpers.currentRevealTarget(in: displayedMedia, role: role, workspace: workspace)
        let showsSelectionChip = (role == .choose && (!workspace.batchSelection.isEmpty || revealTarget != nil))
            || (role == .compositeSources && revealTarget != nil)
        let showsStripBar = showsFilteredChip || showsCatalogProgress || showsLargeFolderHint || showsSelectionChip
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
                         showsFilteredChip: showsFilteredChip, showsCatalogProgress: showsCatalogProgress,
                         showsLargeFolderHint: showsLargeFolderHint,
                         showsSelectionChip: showsSelectionChip, revealTarget: revealTarget)
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func stripGallery(_ media: [URL], displayedMedia: [URL], role: TraySelectorRole, stacks: [URL: CullTile],
                              index: Int?, total: Int, rows: [GridItem], height: CGFloat, clearance: CGFloat,
                              thumbnail: CGSize, showsFilteredChip: Bool, showsCatalogProgress: Bool,
                              showsLargeFolderHint: Bool,
                              showsSelectionChip: Bool, revealTarget: URL?) -> some View {
        let hasTopBar = showsFilteredChip || showsCatalogProgress || showsLargeFolderHint || showsSelectionChip
        return HStack(alignment: .top, spacing: WorkspaceTray.sharedLeadingSpacing) {
            MediaSelectorEdgeColumn(
                workspace: workspace,
                interaction: interaction,
                role: role,
                topInset: 3,
                gridSearchFocused: $gridSearchFocused
            )
            VStack(alignment: .leading, spacing: 2) {
                if hasTopBar {
                    stripStatusBar(displayedMedia: displayedMedia, role: role, index: index, total: total,
                                   showsFilteredChip: showsFilteredChip,
                                   showsCatalogProgress: showsCatalogProgress,
                                   showsLargeFolderHint: showsLargeFolderHint,
                                   showsSelectionChip: showsSelectionChip,
                                   revealTarget: revealTarget)
                }
                stripContent(media, displayedMedia: displayedMedia, role: role, stacks: stacks, index: index,
                             rows: rows, height: height, clearance: clearance, thumbnail: thumbnail,
                             revealTarget: revealTarget, hasTopBar: hasTopBar)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MediaSelectorHelpers.accessibilityLabel(role, workspace: workspace))
    }

    private func stripStatusBar(displayedMedia: [URL], role: TraySelectorRole, index: Int?, total: Int,
                                showsFilteredChip: Bool, showsCatalogProgress: Bool,
                                showsLargeFolderHint: Bool,
                                showsSelectionChip: Bool, revealTarget: URL?) -> some View {
        HStack(spacing: 6) {
            if showsFilteredChip {
                MediaSelectorFilteredChip(workspace: workspace, shown: displayedMedia.count, total: total)
            }
            if showsCatalogProgress {
                SelectorStripProgressChip(catalog: workspace.mediaCatalog, versions: versions)
            }
            if showsLargeFolderHint {
                HStack(spacing: 5) {
                    Text("\(total) files — Grid shows more at once")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Button("Switch to Grid") {
                        settings.dismissTip(Self.gridHintTipID)
                        workspace.setSelectorSize(.grid)
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .padding(.vertical, -5)
                    LuttyCloseButton(label: "Dismiss Grid suggestion", detail: "Hides this hint for good. You can still choose Grid yourself.") {
                        settings.dismissTip(Self.gridHintTipID)
                    }
                    // The target reaches past the chip, so the strip's bar keeps its height.
                    .padding(.vertical, -5)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("lutty.tray.largeFolderHint")
            }
            Spacer(minLength: 4)
            if role == .choose, workspace.batchSelection.count > 1 {
                SelectionActionBar(workspace: workspace, reveal: revealTarget == nil ? nil : {
                    interaction.revealCurrentToken &+= 1
                })
            } else if showsSelectionChip {
                revealCurrentChip(displayedMedia: displayedMedia, role: role, index: index, revealTarget: revealTarget)
            }
        }
        .frame(height: 20)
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
                        .font(LuttyTheme.miniGlyphFont)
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
            .frame(minHeight: 24)
            .contentShape(Rectangle())
            // The target reaches 3 pt past the chip on each side, so the strip's bar keeps its height.
            .padding(.vertical, -3)
        }
        .buttonStyle(.plain)
        .disabled(revealTarget == nil)
        .optionTooltip("Reveal Current", detail: "Scroll the current file into view in the Media Tray.")
        .accessibilityLabel("Reveal Current")
        .accessibilityValue(labelText)
        .accessibilityIdentifier("lutty.tray.revealCurrent")
    }

    private func stripContent(_ media: [URL], displayedMedia: [URL], role: TraySelectorRole, stacks: [URL: CullTile],
                              index: Int?, rows: [GridItem], height: CGFloat, clearance: CGFloat,
                              thumbnail: CGSize, revealTarget: URL?, hasTopBar: Bool) -> some View {
        let exampleSet = workspace.exampleFiles
        return HStack(spacing: 5) {
            if displayedMedia.isEmpty {
                // The library has media but the filters match none. The strip keeps its place.
                Group {
                    if role == .choose {
                        MediaFilterEmptyStatus(
                            workspace: workspace,
                            catalog: workspace.mediaCatalog,
                            cull: cull,
                            flagFilter: workspace.mediaFilter.flag
                        )
                    } else {
                        LuttyEmptyState(MediaSelectorHelpers.emptyText(role, filtered: workspace.activeFiltersIncludeCull),
                                        systemImage: workspace.activeFiltersIncludeCull
                                            ? "line.3.horizontal.decrease.circle" : "tray") {
                            if workspace.activeFiltersIncludeCull {
                                Button("Clear Filters", action: workspace.clearAllMediaFilters)
                                    .buttonStyle(LuttyLinkButtonStyle())
                            }
                        }
                    }
                }
                .padding(.horizontal, LuttyTheme.controlSpacing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if displayedMedia.count > 1 && role == .choose {
                arrow("Previous File", detail: "Show the previous file in the preview. The selection does not change.",
                      icon: "chevron.left", key: .previousMedia, enabled: (index ?? 0) > 0) {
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
                                MediaSelectorStripTile(
                                    workspace: workspace,
                                    tutorials: tutorials,
                                    cull: cull,
                                    moments: moments,
                                    interaction: interaction,
                                    unifyChanges: unifyChanges,
                                    recordChanges: recordChanges,
                                    url: url,
                                    shown: displayedMedia,
                                    isExample: exampleSet.contains(url),
                                    role: role,
                                    size: thumbnail,
                                    versionMember: role == .choose ? versions.member(for: url) : nil
                                )
                                .id(url)
                            }
                        }
                    }
                    .padding(.trailing, 6)
                    // The lazy grid reports its full width only after its first layout. A scroll made before then
                    // stops short and leaves the last files half out of view.
                    .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { _ in
                        if role == .choose, let selection = workspace.selection { proxy.scrollTo(selection, anchor: .center) }
                    }
                    // An overlay scroller draws over the content, so the content reserves its band. A legacy
                    // scroller lays itself out below the content instead.
                    .padding(.bottom, scroller.style == .overlay ? clearance : 0)
                }
                .scrollIndicators(.visible, axes: .horizontal)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .onChange(of: workspace.selection) { _, selection in
                    if role == .choose, let selection { proxy.scrollTo(selection, anchor: .center) }
                }
                // Once the strip has a width, and again when it changes: before then there is nothing to scroll.
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { _ in
                    if role == .choose, let selection = workspace.selection { proxy.scrollTo(selection, anchor: .center) }
                }
                .onChange(of: compositeFocusedURL) { _, focused in
                    guard role == .compositeSources, let focused,
                          let match = displayedMedia.first(where: { $0.standardizedFileURL == focused }) else { return }
                    proxy.scrollTo(match, anchor: .center)
                }
                .onChange(of: interaction.revealCurrentToken) { _, _ in
                    if let target = MediaSelectorHelpers.currentRevealTarget(in: displayedMedia, role: role, workspace: workspace) {
                        luttyWithAnimation(.easeOut(duration: 0.18)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
                .onChange(of: tutorials.expected, initial: true) { _, _ in
                    MediaSelectorHelpers.revealTutorialSample(in: displayedMedia, role: role, tutorials: tutorials, proxy: proxy)
                }
                .onChange(of: role) { _, role in
                    MediaSelectorHelpers.revealTutorialSample(in: displayedMedia, role: role, tutorials: tutorials, proxy: proxy)
                }
            }
            .frame(height: height + clearance)
            if displayedMedia.count > 1 && role == .choose {
                arrow("Next File", detail: "Show the next file in the preview. The selection does not change.",
                      icon: "chevron.right", key: .nextMedia, enabled: (index ?? -1) + 1 < displayedMedia.count) {
                    let next = (index ?? -1) + 1
                    if displayedMedia.indices.contains(next) { workspace.chooseMedia(displayedMedia[next], modifiers: []) }
                }
                .padding(.bottom, clearance)
            }
        }
        .padding(.trailing, 9)
        .padding(.top, hasTopBar ? 0 : Self.topPadding)
    }

    @ViewBuilder
    private func stripCullCell(_ url: URL, in shown: [URL], isExample: Bool, role: TraySelectorRole,
                               size: CGSize, stack: CullTile?) -> some View {
        if let stack, let key = stack.groupKey {
            let best = cull.isBest(url)
            MediaStackTile(count: stack.memberCount, badge: nil, expanded: stack.isExpanded,
                           summary: CullBrowsing.stackSummary(count: stack.memberCount, isBest: best,
                                                              mark: workspace.workflow.mark(for: url)),
                           kind: .burst,
                           pill: .strip,
                           toggle: { cull.toggleExpanded(key) }) {
                MediaSelectorStripTile(
                    workspace: workspace,
                    tutorials: tutorials,
                    cull: cull,
                    moments: moments,
                    interaction: interaction,
                    unifyChanges: unifyChanges,
                    recordChanges: recordChanges,
                    url: url,
                    shown: shown,
                    isExample: isExample,
                    role: role,
                    size: size,
                    stackHead: true
                )
            }
        } else {
            MediaSelectorStripTile(
                workspace: workspace,
                tutorials: tutorials,
                cull: cull,
                moments: moments,
                interaction: interaction,
                unifyChanges: unifyChanges,
                recordChanges: recordChanges,
                url: url,
                shown: shown,
                isExample: isExample,
                role: role,
                size: size
            )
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
                ? MediaStackBadge(title: "Keeper", systemImage: "film.stack")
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
                pill: .strip,
                toggle: { versions.toggleExpanded(key) }
            ) {
                MediaSelectorStripTile(
                    workspace: workspace,
                    tutorials: tutorials,
                    cull: cull,
                    moments: moments,
                    interaction: interaction,
                    unifyChanges: unifyChanges,
                    recordChanges: recordChanges,
                    url: tile.url,
                    shown: shown,
                    isExample: isExample,
                    role: role,
                    size: size,
                    stackHead: true
                )
            }
        } else {
            MediaSelectorStripTile(
                workspace: workspace,
                tutorials: tutorials,
                cull: cull,
                moments: moments,
                interaction: interaction,
                unifyChanges: unifyChanges,
                recordChanges: recordChanges,
                url: tile.url,
                shown: shown,
                isExample: isExample,
                role: role,
                size: size,
                versionMember: tile.member
            )
        }
    }

    private func arrow(_ title: String, detail: String, icon: String, key: ShortcutAction, enabled: Bool,
                       action: @escaping () -> Void) -> some View {
        // The arrow keys step through photos only on the Media tab.
        TrayIconButton(title: title, systemImage: icon, detail: detail, shortcut: workspace.page == .media ? key : nil,
                       size: CGSize(width: 24, height: 30), action: action)
            .disabled(!enabled)
    }

    // MARK: - Grid Resize Handle

    /// The grid's top edge. Dragging it sets the grid's share of the column; double-clicking toggles between
    /// half and full allowed height while keeping the preview's 120 pt minimum height (`UX-037`).
    private var resizeHandle: some View {
        ZStack(alignment: .top) {
            LuttyDivider()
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
            // A gesture cancelled with its view never reports an end.
            interaction.dragStartHeight = nil
            workspace.layoutStore.saveDrag()
        }
        .highPriorityGesture(
            TapGesture(count: 2).onEnded { toggleGridHalfFullHeight() }
        )
        .gesture(
            DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { value in
                    let start = interaction.dragStartHeight ?? height
                    interaction.dragStartHeight = start
                    setGridHeight(start - value.translation.height, dragging: true)
                }
                .onEnded { _ in
                    interaction.dragStartHeight = nil
                    workspace.layoutStore.saveDrag()
                }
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

    private func setGridHeight(_ height: CGFloat, dragging: Bool = false) {
        workspace.setGridHeight(height, columnHeight: columnHeight, maximumHeight: maximumGridHeight, dragging: dragging)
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
        case .hidden: "Hide the Media Tray on every tab, so the preview grows. The Media toggle in the status "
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
}

// MARK: - Extracted Selector Subviews

/// The selector's controls, aligned to `WorkspaceTray`'s shared leading rail (`x = 8...66`, center `37 pt`):
/// the size toggle (Row for a video, Strip, Grid), then the filter. Both Strip and Grid use it.
private struct MediaSelectorEdgeColumn: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var interaction: SelectorInteraction
    let role: TraySelectorRole
    let topInset: CGFloat
    let gridSearchFocused: FocusState<Bool>.Binding

    var body: some View {
        let effective = workspace.columnRegions.selector
        let current: SelectorSize = effective == .rows ? .strip : effective
        VStack(alignment: .center, spacing: 4) {
            VStack(spacing: 2) {
                // A video can also have the slim row, whose own menu leads back here.
                if workspace.columnRegions.offersMediaRow { rowButton }
                ForEach([SelectorSize.strip, .grid], id: \.self) { sizeButton($0, current: current) }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Media Tray Size")
            .accessibilityValue(MediaSelector.title(current))
            .accessibilityIdentifier("lutty.tray.selectorSize")
            filterButton
        }
        .padding(.top, topInset)
        .frame(width: WorkspaceTray.sharedLeadingColumnWidth, alignment: .center)
        .frame(maxHeight: .infinity, alignment: .top)
        .padding(.leading, WorkspaceTray.sharedLeadingInset)
    }

    private var rowButton: some View {
        TrayIconButton(title: "Media Tray: Row", systemImage: "rectangle.compress.vertical",
                       detail: "One slim row without file names while a video is open, so its picture can be larger.",
                       size: WorkspaceTray.edgeCellSize) {
            workspace.setVideoStrip(full: false)
        }
        .accessibilityLabel("Row")
    }

    private func sizeButton(_ size: SelectorSize, current: SelectorSize) -> some View {
        let selected = size == current
        return TrayIconButton(title: size == .hidden ? "Hide Media Tray" : "Media Tray: \(MediaSelector.title(size))",
                              systemImage: MediaSelector.symbol(size), detail: MediaSelector.detail(size),
                              shortcut: size == .hidden ? .toggleMediaSelector : nil, active: selected,
                              size: WorkspaceTray.edgeCellSize) {
            // For a video, "strip" alone means the slim row unless the full strip is asked for.
            if size == .strip, workspace.columnRegions.offersMediaRow {
                workspace.setVideoStrip(full: true)
            } else {
                workspace.setSelectorSize(size)
            }
        }
        .accessibilityLabel(size == .hidden ? "Hide Media Tray" : MediaSelector.title(size))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var filterButton: some View {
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
            if workspace.columnRegions.selector == .grid { gridSearchFocused.wrappedValue = true } else { interaction.showsFilters.toggle() }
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
}

/// Shared compact Filtered chip shown in both Strip and Grid whenever filters hide files (`UX-036`).
private struct MediaSelectorFilteredChip: View {
    @ObservedObject var workspace: Workspace
    let shown: Int
    let total: Int

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal.decrease.circle.fill")
                .font(LuttyTheme.microFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.accent)
                .accessibilityHidden(true)
            Text("Filtered · \(shown) of \(total) shown")
                .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
            LuttyMiddleDot(font: LuttyTheme.captionFont)
            Button("Clear Filters", action: workspace.clearAllMediaFilters)
                .buttonStyle(LuttyLinkButtonStyle())
                // The target reaches past the chip, so the bar keeps its height.
                .padding(.vertical, -5)
                .optionTooltip("Clear Filters",
                               detail: "Show every file in the library. The selection does not change.")
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background { LuttyTheme.optionSurface(selected: true, cornerRadius: LuttyTheme.fieldCornerRadius) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.filtered")
    }
}

/// Shared four-corner overlays for Strip and Grid media thumbnails.
private struct MediaSelectorTileThumbnailOverlays: View {
    let url: URL
    let role: TraySelectorRole
    let isGrid: Bool
    let video: Bool
    let mark: MediaMark
    let cameraStars: Int
    let isPair: Bool
    let cullActive: Bool
    let analysis: CullAnalysis?
    let stackHead: Bool
    let hasStoryboardIssue: Bool
    let versionMember: MediaVersions.Member?
    let matchedTimestamp: String?
    let heatBins: [Float]?
    let catalog: MediaCatalog

    var body: some View {
        let inset: CGFloat = isGrid ? 4 : 3
        Color.clear
            .overlay(alignment: .topLeading) {
                if role == .storyboardMembership {
                    if hasStoryboardIssue {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .padding(3)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(3)
                            .accessibilityHidden(true)
                            .padding(inset)
                    }
                } else if cullActive {
                    HStack(spacing: 3) {
                        // A stack's count takes the lower left corner.
                        if stackHead { starsBadge }
                        PictureProblemBadge(analysis: analysis, compact: !isGrid)
                    }
                    .padding(inset)
                } else if stackHead {
                    starsBadge.padding(inset)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if !stackHead { starsBadge }
                    if role == .choose && !stackHead, let versionMember {
                        MediaVersionMemberPill(member: versionMember)
                    }
                }
                .padding(inset)
            }
            .overlay(alignment: .bottomTrailing) {
                if video {
                    if role == .choose, let formatted = matchedTimestamp {
                        Text(formatted)
                            .font(LuttyTheme.microFont.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(LuttyTheme.accent.opacity(0.88),
                                        in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                            .allowsHitTesting(false)
                            .accessibilityLabel("Matched frame at \(formatted)")
                            .padding(inset)
                    } else if isGrid {
                        HStack(spacing: 3) {
                            MediaDurationBadge(catalog: catalog, url: url, fontSize: 10, inset: 0)
                            Image(systemName: "film").font(LuttyTheme.microFont.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 3)
                        .background(.black.opacity(0.65), in: Capsule())
                        .padding(4)
                        .accessibilityHidden(true)
                    } else {
                        MediaDurationBadge(catalog: catalog, url: url)
                    }
                } else if isPair {
                    PicturePairBadge().padding(inset)
                }
            }
            .overlay(alignment: .bottom) {
                if role == .choose && video, let bins = heatBins, !bins.isEmpty {
                    if isGrid {
                        MomentHeatStripView(bins: bins)
                            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    } else {
                        MomentHeatStripView(bins: bins)
                    }
                }
            }
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private var starsBadge: some View {
        if isGrid || role == .choose { PictureStarsBadge(mark: mark, cameraStars: cameraStars) }
    }
}

/// A file's thumbnail, or its kind's symbol until one is ready (or when Hide Participants suppresses raw frames).
struct MediaSelectorThumbnailImage: View {
    let posters: MediaPosters
    let url: URL
    let video: Bool
    var hideRawFrame: Bool = false

    var body: some View {
        if !hideRawFrame, let image = posters.images[url] {
            Image(decorative: image, scale: 1).resizable().scaledToFill()
        } else {
            Image(systemName: hideRawFrame ? "eye.slash" : (video ? "film" : "photo"))
                .foregroundStyle(LuttyTheme.secondary)
        }
    }
}

private struct MediaSelectorTileSurface: View {
    let role: TraySelectorRole
    let selected: Bool
    let current: Bool
    let grid: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
        switch role {
        case .choose:
            ZStack {
                // The file on screen is filled as well as outlined, so it stands out in a row of outlined tiles.
                if current {
                    shape.fill(LuttyTheme.elevated)
                } else if selected {
                    shape.fill(LuttyTheme.accent.opacity(0.08))
                }
                shape.strokeBorder(current ? LuttyTheme.primary : LuttyTheme.divider, lineWidth: current ? 2 : 1)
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
}

/// The `.choose` badge. It shows only its inputs, so it does not observe the workspace.
private struct MediaSelectorSelectBadge: View {
    let workspace: Workspace
    let url: URL
    let title: String
    let selected: Bool
    let large: Bool
    let shown: () -> [URL]?

    var body: some View {
        Button {
            workspace.toggleSelection(url, extends: MediaTileClick.modifiers().contains(.shift), shown: shown())
        } label: {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font((large ? LuttyTheme.bodyFont : LuttyTheme.secondaryFont).weight(.semibold))
                .foregroundStyle(selected ? LuttyTheme.accent : .white)
                .background(Color.black.opacity(0.65), in: Circle())
                .padding(large ? 4 : 3)
                .frame(minWidth: 24, minHeight: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(selected ? "Deselect" : "Select"): \(title)")
        .optionTooltip(
            selected ? "Deselect Item" : "Select Item",
            detail: "Toggle this file in the selection without changing the preview. Shift-click selects a range."
        )
    }
}

private struct MediaSelectorTileBadge: View {
    @ObservedObject var workspace: Workspace
    let unify: UnifyWorkspace?
    let url: URL
    let role: TraySelectorRole
    let selected: Bool
    let large: Bool
    let shown: () -> [URL]?

    var body: some View {
        switch role {
        case .choose:
            MediaSelectorSelectBadge(workspace: workspace, url: url, title: workspace.mediaTitle(url),
                                     selected: selected, large: large, shown: shown)
        case .storyboardMembership:
            Group {
                if let position = unify?.position(of: url) {
                    Text(position.formatted()).font((large ? LuttyTheme.captionFont : LuttyTheme.microFont).weight(.bold))
                        .foregroundStyle(LuttyTheme.accentInk)
                        .frame(minWidth: large ? 20 : 16, minHeight: large ? 20 : 16)
                        .background(LuttyTheme.accent, in: Capsule())
                } else {
                    Image(systemName: "circle").font((large ? LuttyTheme.bodyFont : LuttyTheme.secondaryFont).weight(.semibold))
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
                    .font((large ? LuttyTheme.bodyFont : LuttyTheme.secondaryFont).weight(.semibold))
                    .foregroundStyle(!existing.isEmpty ? LuttyTheme.accent : .white)
                    .background(Color.black.opacity(0.68), in: Circle())
                    .padding(large ? 4 : 3)
                    .frame(minWidth: 24, minHeight: 24)
                    .contentShape(Rectangle())
            }
            .menuIndicator(.hidden)
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(!existing.isEmpty ? "Change Composite role or remove: \(workspace.mediaTitle(url))" : "Add to Composite: \(workspace.mediaTitle(url))")
            .optionTooltip(
                !existing.isEmpty ? "Composite Role" : "Add to Composite",
                detail: !existing.isEmpty
                    ? "Change this source’s Composite role or remove it from the project."
                    : "Add this file to the Composite project as a source or overlay."
            )
        case .recordAttachments:
            EmptyView()
        }
    }
}

/// What a tile shows, read once per render so a tile whose file did not change skips the rest of its body. Every
/// live value the tile content or its tooltip reads for `.choose` must be here.
private struct SelectorTileState: Equatable, Sendable {
    let url: URL
    let isExample: Bool
    let role: TraySelectorRole
    let stackHead: Bool
    let versionMember: MediaVersions.Member?
    let title: String
    let selected: Bool
    let current: Bool
    let mark: MediaMark
    let cameraStars: Int
    let isPair: Bool
    let edited: Bool
    let cullActive: Bool
    let analysis: CullAnalysis?
    let isBest: Bool
    let guided: Bool
    let opensInEditor: Bool
    let matchedTimestamp: String?
    let committedMoments: ClipMoments
    let interest: ClipInterest?
    let hideRawFrame: Bool
    /// `LuttyTheme` colours read it, and nothing else redraws the tiles when it changes.
    let appearance: LuttyAppearance

    @MainActor
    init(url: URL, isExample: Bool, role: TraySelectorRole, stackHead: Bool, versionMember: MediaVersions.Member?,
         workspace: Workspace, tutorials: GuidedTutorials, cull: CullController, moments: MomentsController) {
        let choose = role == .choose
        let video = GradeEngine.isVideo(url)
        self.url = url
        self.isExample = isExample
        self.role = role
        self.stackHead = stackHead
        self.versionMember = versionMember
        title = workspace.mediaTitle(url)
        selected = MediaSelectorHelpers.isSelected(url, role: role, workspace: workspace)
        current = choose
            ? (workspace.selection == url)
            : (role == .compositeSources
                && MediaSelectorHelpers.compositeFocusedURL(workspace: workspace, role: role) == url.standardizedFileURL)
        mark = workspace.workflow.mark(for: url)
        cameraStars = workspace.cameraStars(of: url)
        isPair = workspace.picturePairs.mate(of: url) != nil
        edited = choose && workspace.isEdited(url)
        cullActive = choose && workspace.cullActive
        analysis = choose ? cull.analyses[url] : nil
        isBest = choose && cull.isBest(url)
        guided = MediaSelectorHelpers.isGuided(url, role: role, tutorials: tutorials)
        opensInEditor = MediaSelectorHelpers.opensInEditor(workspace: workspace)
        matchedTimestamp = (video && choose)
            ? MediaSelectorHelpers.matchedVideoTimestamp(for: url, workspace: workspace)
            : nil
        let committed = choose ? workspace.clipMoments(for: url) : ClipMoments()
        committedMoments = committed
        interest = (choose && video) ? moments.interest(for: url, committed: committed) : nil
        hideRawFrame = workspace.hidesRawThumbnail(for: url)
        appearance = LuttyDesignPreferences.shared.appearance
    }

    /// The other roles also show Reel or Composite state that is not captured here, so they always redraw.
    func shows(_ other: Self) -> Bool { role == .choose && self == other }
}

private struct MediaSelectorStripTile: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject var cull: CullController
    @ObservedObject var moments: MomentsController
    @ObservedObject var interaction: SelectorInteraction
    @ObservedObject var unifyChanges: UnifyChanges
    @ObservedObject var recordChanges: RecordChanges
    let url: URL
    let shown: [URL]
    let isExample: Bool
    let role: TraySelectorRole
    let size: CGSize
    var stackHead: Bool = false
    var versionMember: MediaVersions.Member? = nil

    var body: some View {
        MediaSelectorStripTileContent(
            workspace: workspace,
            cull: cull,
            moments: moments,
            interaction: interaction,
            state: SelectorTileState(url: url, isExample: isExample, role: role, stackHead: stackHead,
                                     versionMember: versionMember, workspace: workspace, tutorials: tutorials,
                                     cull: cull, moments: moments),
            shown: shown,
            size: size
        )
        .equatable()
    }
}

private struct MediaSelectorStripTileContent: View, Equatable {
    let workspace: Workspace
    let cull: CullController
    let moments: MomentsController
    let interaction: SelectorInteraction
    let state: SelectorTileState
    let shown: [URL]
    let size: CGSize

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.state.shows(right.state) && left.size == right.size && (left.state.cullActive || left.shown == right.shown)
    }

    /// The files a Shift-click takes its range from. Every mark in Cull changes them, so there they are read on the click
    /// instead of redrawing each tile.
    private var shownNow: [URL] { state.cullActive ? interaction.cullFiles : shown }

    var body: some View {
        let _ = BodyCounts.note("MediaSelectorStripTile")
        let url = state.url
        let role = state.role
        let title = state.title
        let origin = EditorLabels.mediaOrigin(url, isExample: state.isExample)
        let video = GradeEngine.isVideo(url)
        let dimReject = state.cullActive && state.mark == .reject
        let unify = MediaSelectorHelpers.unify(workspace: workspace, role: role)
        let hasStoryboardIssue = role == .storyboardMembership && unify?.issues[url] != nil

        ZStack(alignment: .topTrailing) {
            Button { MediaSelectorHelpers.activate(url, role: role, shown: shownNow, workspace: workspace, interaction: interaction) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    ZStack {
                        Color.black
                        MediaSelectorThumbnailImage(posters: workspace.posters, url: url, video: video, hideRawFrame: state.hideRawFrame)
                            .opacity(dimReject ? 0.55 : 1)
                    }
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .overlay {
                        MediaSelectorTileThumbnailOverlays(
                            url: url,
                            role: role,
                            isGrid: false,
                            video: video,
                            mark: state.mark,
                            cameraStars: state.cameraStars,
                            isPair: state.isPair,
                            cullActive: state.cullActive,
                            analysis: state.analysis,
                            stackHead: state.stackHead,
                            hasStoryboardIssue: hasStoryboardIssue,
                            versionMember: state.versionMember,
                            matchedTimestamp: state.matchedTimestamp,
                            heatBins: state.interest?.heatBins,
                            catalog: workspace.mediaCatalog
                        )
                    }
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    HStack(spacing: 3) {
                        Text(title)
                            .font(state.current ? LuttyTheme.secondaryFont.weight(.semibold) : LuttyTheme.secondaryFont)
                            .lineLimit(1).truncationMode(.middle)
                            .opacity(dimReject ? 0.7 : 1)
                        if state.edited {
                            Image(systemName: "slider.horizontal.3")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.accent)
                                .accessibilityLabel("Edited")
                        }
                    }
                    .frame(width: size.width, alignment: .leading)
                }
                .padding(EdgeInsets(top: 3, leading: 4, bottom: 3, trailing: 4))
                .background { MediaSelectorTileSurface(role: role, selected: state.selected, current: state.current, grid: false) }
                .overlay {
                    if state.guided {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                guard role == .choose else { return }
                MediaSelectorHelpers.openTileForEditing(url, isExample: state.isExample, workspace: workspace)
            })
            .onDrag { workspace.dragOriginalFromMedia(url) }
            .popover(isPresented: Binding(
                get: { role == .compositeSources && interaction.compositeRolePopoverURL == url },
                set: { if !$0, interaction.compositeRolePopoverURL == url { interaction.compositeRolePopoverURL = nil } }
            ), arrowEdge: .top) {
                CompositeRolePopoverContent(workspace: workspace, url: url) {
                    interaction.compositeRolePopoverURL = nil
                }
            }
            .luttyContextMenu(isEnabled: role != .storyboardMembership) {
                MediaSelectorHelpers.tileNativeMenu(url, role: role, workspace: workspace)
            }
            .accessibilityLabel(title)
            .accessibilityHint(MediaSelectorHelpers.accessibilityHint(url, role: role, selected: state.selected, workspace: workspace))
            .accessibilityAddTraits(state.selected ? .isSelected : [])
            .modifier(MediaFactsTooltip(
                catalog: workspace.mediaCatalog,
                placeNames: workspace.placeNames,
                moments: role == .choose ? moments : nil,
                committedMoments: state.committedMoments,
                url: url,
                title: title,
                detail: MediaSelectorHelpers.tooltip(
                    url, origin: origin, role: role, selected: state.selected,
                    stackHead: state.stackHead, versionMember: state.versionMember,
                    workspace: workspace, cull: cull
                ),
                value: MediaSelectorHelpers.accessibilityValue(
                    url, role: role, origin: origin, guided: state.guided,
                    versionMember: state.versionMember, workspace: workspace, cull: cull
                )
            ))
            MediaSelectorTileBadge(
                workspace: workspace,
                unify: unify,
                url: url,
                role: role,
                selected: state.selected,
                large: false,
                shown: { shownNow }
            )
            .padding(.top, 3)
            .padding(.trailing, 4)
        }
        .task(id: state.hideRawFrame ? nil : workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }
}

private struct MediaSelectorGridTile: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject var cull: CullController
    @ObservedObject var moments: MomentsController
    @ObservedObject var interaction: SelectorInteraction
    @ObservedObject var unifyChanges: UnifyChanges
    @ObservedObject var recordChanges: RecordChanges
    let url: URL
    var shown: [URL]? = nil
    let isExample: Bool
    let role: TraySelectorRole
    var stackHead: Bool = false
    var versionMember: MediaVersions.Member? = nil

    var body: some View {
        MediaSelectorGridTileContent(
            workspace: workspace,
            cull: cull,
            moments: moments,
            interaction: interaction,
            state: SelectorTileState(url: url, isExample: isExample, role: role, stackHead: stackHead,
                                     versionMember: versionMember, workspace: workspace, tutorials: tutorials,
                                     cull: cull, moments: moments),
            shown: shown
        )
        .equatable()
    }
}

private struct MediaSelectorGridTileContent: View, Equatable {
    let workspace: Workspace
    let cull: CullController
    let moments: MomentsController
    let interaction: SelectorInteraction
    let state: SelectorTileState
    let shown: [URL]?

    nonisolated static func == (left: Self, right: Self) -> Bool {
        left.state.shows(right.state) && left.shown == right.shown
    }

    var body: some View {
        let _ = BodyCounts.note("MediaSelectorGridTile")
        let url = state.url
        let role = state.role
        let title = state.title
        let origin = EditorLabels.mediaOrigin(url, isExample: state.isExample)
        let video = GradeEngine.isVideo(url)
        let dimReject = state.cullActive && state.mark == .reject
        let unify = MediaSelectorHelpers.unify(workspace: workspace, role: role)
        let hasStoryboardIssue = role == .storyboardMembership && unify?.issues[url] != nil

        ZStack(alignment: .topTrailing) {
            Button { MediaSelectorHelpers.activate(url, role: role, shown: shown, workspace: workspace, interaction: interaction) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Color.black
                        .aspectRatio(3 / 2, contentMode: .fit)
                        .overlay {
                            MediaSelectorThumbnailImage(posters: workspace.posters, url: url, video: video, hideRawFrame: state.hideRawFrame)
                                .opacity(dimReject ? 0.55 : 1)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                        .overlay {
                            MediaSelectorTileThumbnailOverlays(
                                url: url,
                                role: role,
                                isGrid: true,
                                video: video,
                                mark: state.mark,
                                cameraStars: state.cameraStars,
                                isPair: state.isPair,
                                cullActive: state.cullActive,
                                analysis: state.analysis,
                                stackHead: state.stackHead,
                                hasStoryboardIssue: hasStoryboardIssue,
                                versionMember: state.versionMember,
                                matchedTimestamp: state.matchedTimestamp,
                                heatBins: state.interest?.heatBins,
                                catalog: workspace.mediaCatalog
                            )
                        }
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    HStack(spacing: 4) {
                        Text(title)
                            .font(state.current ? LuttyTheme.secondaryFont.weight(.semibold) : LuttyTheme.secondaryFont)
                            .opacity(dimReject ? 0.7 : 1)
                            .lineLimit(1).truncationMode(.middle)
                        if state.edited {
                            Image(systemName: "slider.horizontal.3")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.accent)
                                .accessibilityLabel("Edited")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(6)
                .background { MediaSelectorTileSurface(role: role, selected: state.selected, current: state.current, grid: true) }
                .overlay {
                    if state.guided {
                        RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                            .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture(count: 2).onEnded {
                guard role == .choose else { return }
                MediaSelectorHelpers.openTileForEditing(url, isExample: state.isExample, workspace: workspace)
            })
            .onDrag { workspace.dragOriginalFromMedia(url) }
            .popover(isPresented: Binding(
                get: { role == .compositeSources && interaction.compositeRolePopoverURL == url },
                set: { if !$0, interaction.compositeRolePopoverURL == url { interaction.compositeRolePopoverURL = nil } }
            ), arrowEdge: .top) {
                CompositeRolePopoverContent(workspace: workspace, url: url) {
                    interaction.compositeRolePopoverURL = nil
                }
            }
            .luttyContextMenu(isEnabled: role != .storyboardMembership) {
                MediaSelectorHelpers.tileNativeMenu(url, role: role, workspace: workspace)
            }
            .accessibilityLabel(title)
            .accessibilityHint(MediaSelectorHelpers.accessibilityHint(url, role: role, selected: state.selected, workspace: workspace))
            .accessibilityAddTraits(state.selected ? .isSelected : [])
            .modifier(MediaFactsTooltip(
                catalog: workspace.mediaCatalog,
                placeNames: workspace.placeNames,
                moments: role == .choose ? moments : nil,
                committedMoments: state.committedMoments,
                url: url,
                title: title,
                detail: MediaSelectorHelpers.tooltip(
                    url, origin: origin, role: role, selected: state.selected,
                    stackHead: state.stackHead, versionMember: state.versionMember,
                    workspace: workspace, cull: cull
                ),
                value: MediaSelectorHelpers.accessibilityValue(
                    url, role: role, origin: origin, guided: state.guided,
                    versionMember: state.versionMember, workspace: workspace, cull: cull
                )
            ))
            MediaSelectorTileBadge(
                workspace: workspace,
                unify: unify,
                url: url,
                role: role,
                selected: state.selected,
                large: true,
                shown: { shown }
            )
            .padding(6)
        }
        .task(id: state.hideRawFrame ? nil : workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }
}

private struct MediaSelectorGridBody: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var tutorials: GuidedTutorials
    @ObservedObject var cull: CullController
    @ObservedObject var versions: MediaVersionsController
    @ObservedObject var moments: MomentsController
    @ObservedObject var interaction: SelectorInteraction
    @ObservedObject var unifyChanges: UnifyChanges
    @ObservedObject var recordChanges: RecordChanges
    let rawMedia: [URL]
    let role: TraySelectorRole
    let tiles: [CullTile]?
    let gridSearchFocused: FocusState<Bool>.Binding

    private var compositeFocusedURL: URL? {
        MediaSelectorHelpers.compositeFocusedURL(workspace: workspace, role: role)
    }

    var body: some View {
        let exampleSet = workspace.exampleFiles
        let displayedMedia: [URL] = if role == .choose && workspace.cullActive {
            interaction.urls(of: tiles ?? [])
        } else if role == .choose && workspace.versionStacksActive {
            workspace.versionStackedURLs(for: rawMedia)
        } else {
            rawMedia
        }
        let chooseVisible: [URL] = if role == .choose && workspace.cullActive {
            cull.tiles(for: rawMedia, stacksEnabled: false).map(\.url)
        } else {
            rawMedia
        }
        let filtering = !workspace.mediaFilter.isEmpty
        GeometryReader { geometry in
            HStack(alignment: .top, spacing: WorkspaceTray.sharedLeadingSpacing) {
                // The same column as the strip's, below the resize handle on the grid's top edge.
                MediaSelectorEdgeColumn(
                    workspace: workspace,
                    interaction: interaction,
                    role: role,
                    topInset: 9,
                    gridSearchFocused: gridSearchFocused
                )
                VStack(spacing: 0) {
                    gridHeader(displayedMedia, compact: geometry.size.width < MediaSelector.compactHeaderWidth)
                    LuttyDivider()
                    if displayedMedia.isEmpty {
                        noMatches
                    } else {
                        ScrollViewReader { proxy in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 0) {
                                    if role == .choose {
                                        SelectorGridStatusBanner(
                                            catalog: workspace.mediaCatalog,
                                            versions: versions,
                                            metadataNeeded: workspace.mediaCatalogMetadataNeeded,
                                            files: filtering ? workspace.media : rawMedia,
                                            filtering: filtering
                                        )
                                    }
                                    if role == .choose, workspace.isHybridTextSearchActive {
                                        let search = workspace.mediaSearch
                                        let filenameMatches = chooseVisible.filter { url in
                                            let source = workspace.semantic.hybridMatchSource(
                                                for: url,
                                                matchesFilename: workspace.filenameOrPlaceMatches(url, search: search)
                                            )
                                            return source == .filename || source == .both
                                        }
                                        let visualMatches = chooseVisible.filter { url in
                                            let source = workspace.semantic.hybridMatchSource(
                                                for: url,
                                                matchesFilename: workspace.filenameOrPlaceMatches(url, search: search)
                                            )
                                            return source == .semantic
                                        }
                                        VStack(alignment: .leading, spacing: 10) {
                                            if !filenameMatches.isEmpty {
                                                hybridMatchSubheading("Filename matches (\(filenameMatches.count))")
                                                chooseGrid(filenameMatches, shown: displayedMedia, exampleSet: exampleSet)
                                            }
                                            if !visualMatches.isEmpty {
                                                hybridMatchSubheading("Visual matches (\(visualMatches.count))")
                                                chooseGrid(visualMatches, shown: displayedMedia, exampleSet: exampleSet)
                                            }
                                        }
                                    } else if role == .choose,
                                              let sections = workspace.mediaSections(chooseVisible) {
                                        VStack(alignment: .leading, spacing: 10) {
                                            ForEach(sections) { section in
                                                MediaSectionHeader(
                                                    workspace: workspace,
                                                    collapse: workspace.mediaCatalog.collapse,
                                                    section: section,
                                                    unreadable: workspace.mediaCatalog.unreadable.isEmpty ? 0
                                                        : section.urls.count(where: {
                                                            workspace.mediaCatalog.unreadable.contains($0)
                                                        })
                                                )
                                                SelectorSectionContent(
                                                    collapse: workspace.mediaCatalog.collapse,
                                                    sectionID: section.id
                                                ) {
                                                    chooseGrid(section.urls, shown: displayedMedia, exampleSet: exampleSet)
                                                }
                                            }
                                        }
                                    } else if role == .choose {
                                        chooseGrid(chooseVisible, shown: displayedMedia, exampleSet: exampleSet)
                                    } else {
                                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                                                  alignment: .leading, spacing: 10) {
                                            ForEach(displayedMedia, id: \.self) { url in
                                                MediaSelectorGridTile(
                                                    workspace: workspace,
                                                    tutorials: tutorials,
                                                    cull: cull,
                                                    moments: moments,
                                                    interaction: interaction,
                                                    unifyChanges: unifyChanges,
                                                    recordChanges: recordChanges,
                                                    url: url,
                                                    shown: displayedMedia,
                                                    isExample: exampleSet.contains(url),
                                                    role: role
                                                )
                                                .id(url)
                                            }
                                        }
                                    }
                                }
                                .padding(EdgeInsets(top: 10, leading: 0, bottom: 10, trailing: 10))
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
                                if let target = MediaSelectorHelpers.currentRevealTarget(in: displayedMedia, role: role, workspace: workspace) {
                                    luttyWithAnimation(.easeOut(duration: 0.18)) {
                                        proxy.scrollTo(target, anchor: .center)
                                    }
                                }
                            }
                            .onChange(of: tutorials.expected, initial: true) { _, _ in
                                MediaSelectorHelpers.revealTutorialSample(in: displayedMedia, role: role, tutorials: tutorials, proxy: proxy, anchor: nil)
                            }
                            .onChange(of: role) { _, role in
                                MediaSelectorHelpers.revealTutorialSample(in: displayedMedia, role: role, tutorials: tutorials, proxy: proxy, anchor: nil)
                            }
                        }
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MediaSelectorHelpers.accessibilityLabel(role, workspace: workspace))
    }

    private func gridHeader(_ media: [URL], compact: Bool) -> some View {
        let layout = compact ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: LuttyTheme.rowSpacing))
        let summaryText = summary(visible: media)
        let activeFilters = workspace.activeFiltersIncludeCull
        return layout {
            HStack(spacing: LuttyTheme.rowSpacing) {
                LuttySearchField(
                    "Search filenames or places",
                    text: $workspace.mediaSearch,
                    accessibilityIdentifier: "lutty.tray.search",
                    focusBinding: gridSearchFocused
                )
                .frame(minWidth: 120, maxWidth: compact ? .infinity : 220)
                .optionTooltip(
                    "Search Media",
                    detail: "Show only files whose names or saved place names contain this text. Every tab uses the same filter.",
                    action: .focusSearch
                )

                LuttyChip(
                    "Filters",
                    icon: activeFilters ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle",
                    detail: "Filter by kind, mark, sort, group, or metadata. Applies on every tab.",
                    isSelected: activeFilters || interaction.showsGridFilters
                ) {
                    interaction.showsGridFilters.toggle()
                }
                .popover(isPresented: $interaction.showsGridFilters, arrowEdge: .bottom) {
                    SelectorFilterPopover(workspace: workspace, includeSearch: false)
                }
                .accessibilityIdentifier("lutty.tray.gridFilters")
            }
            HStack(spacing: LuttyTheme.rowSpacing) {
                if activeFilters {
                    MediaSelectorFilteredChip(
                        workspace: workspace,
                        shown: media.count,
                        total: MediaSelectorHelpers.unfilteredTotal(for: role, shown: media.count, workspace: workspace)
                    )
                }
                let canReveal = MediaSelectorHelpers.currentRevealTarget(in: media, role: role, workspace: workspace) != nil
                if role == .choose, workspace.batchSelection.count > 1 {
                    SelectionActionBar(workspace: workspace, reveal: canReveal ? {
                        interaction.revealCurrentToken &+= 1
                    } : nil)
                } else if canReveal {
                    Button {
                        interaction.revealCurrentToken &+= 1
                    } label: {
                        Text(summaryText)
                            .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .frame(minHeight: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .optionTooltip("Reveal Current", detail: "\(summaryText). Click to scroll the current file into view.")
                    .accessibilityLabel("Reveal Current")
                    .accessibilityValue(summaryText)
                } else {
                    Text(summaryText)
                        .font(LuttyTheme.secondaryFont).foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .optionTooltip("Files Shown", detail: summaryText)
                }
                Spacer(minLength: 0)
                if role == .choose && !workspace.media.isEmpty {
                    MediaVersionsAccessory(workspace: workspace, versions: versions, hideStacksToggle: workspace.cullActive)
                }
                if role == .choose || role == .compositeSources {
                    gridHeaderActionsMenu(media: media)
                }
            }
        }
        .padding(.trailing, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.selectorHeader")
    }

    @ViewBuilder
    private func gridHeaderActionsMenu(media: [URL]) -> some View {
        let selectedCount = workspace.batchSelection.count
        let singleRegionVideoURL = role == .compositeSources ? singleVideoForRegions() : nil
        LuttyIconMenu(
            title: "Media Actions",
            systemImage: "ellipsis.circle",
            detail: role == .compositeSources
                ? "Add selected files to Composite or carve Screen & Camera regions."
                : "Select shown files, clear selection, or toggle version stacks."
        ) {
            if role == .choose {
                Button("Select Shown", systemImage: "checklist", action: workspace.selectShown)
                    .disabled(media.isEmpty)
                Button("Clear Selection", systemImage: "xmark", action: workspace.clearSelection)
                    .disabled(selectedCount == 0)
                if !workspace.cullActive, !versions.stacks.isEmpty {
                    Divider()
                    Button {
                        versions.stacksEnabled.toggle()
                    } label: {
                        if versions.stacksEnabled {
                            Label("Version Stacks", systemImage: "checkmark")
                        } else {
                            Text("Version Stacks")
                        }
                    }
                }
            } else if role == .compositeSources {
                Button(
                    selectedCount > 0 ? "Compose Selected (\(selectedCount))…" : "Add Selected to Composite",
                    systemImage: "plus.rectangle.on.rectangle"
                ) {
                    workspace.composeSelectedInComposite()
                }
                .disabled(selectedCount == 0)

                Button("Open Regions…", systemImage: "viewfinder.rectangular") {
                    if let videoURL = singleRegionVideoURL {
                        workspace.openInComposite(videoURL)
                    }
                }
                .disabled(singleRegionVideoURL == nil)
            }
        }
    }

    private func summary(visible: [URL]) -> String {
        switch role {
        case .choose:
            return "\(visible.count) shown · " + (workspace.batchSelection.isEmpty ? "none selected" : workspace.selectionSummary)
        case .storyboardMembership:
            let unify = MediaSelectorHelpers.unify(workspace: workspace, role: role)
            return "\(visible.count) shown · \(unify?.selection.count ?? 0) in the reel"
        case .compositeSources:
            let record = MediaSelectorHelpers.record(workspace: workspace, role: role)
            let compositeCount = record?.composite.project.sources.count ?? 0
            return "\(visible.count) shown · \(compositeCount) in Composite"
        case .recordAttachments:
            return "\(visible.count) shown"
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
        VStack {
            if role == .choose {
                MediaFilterEmptyStatus(
                    workspace: workspace,
                    catalog: workspace.mediaCatalog,
                    cull: cull,
                    flagFilter: workspace.mediaFilter.flag
                )
            } else if !workspace.activeFiltersIncludeCull {
                LuttyEmptyState(MediaSelectorHelpers.emptyText(role, filtered: false), systemImage: "tray")
                    .fixedSize()
            } else {
                LuttyEmptyState(
                    "No files match the active filters.",
                    title: "No Matching Media",
                    systemImage: "line.3.horizontal.decrease.circle"
                ) {
                    LuttyIconButton(
                        title: "Clear Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        detail: "Show every file in the library. The selection does not change.",
                        showsTitle: true,
                        action: workspace.clearAllMediaFilters
                    )
                }
                .fixedSize()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(MediaSelectorHelpers.emptyText(role, filtered: workspace.activeFiltersIncludeCull))
    }

    @ViewBuilder
    private func chooseGrid(_ urls: [URL], shown: [URL], exampleSet: Set<URL>) -> some View {
        if workspace.cullActive {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                      alignment: .leading, spacing: 10) {
                ForEach(cull.tiles(for: urls), id: \.url) { tile in
                    gridCell(tile.url, shown: shown, isExample: exampleSet.contains(tile.url),
                             stack: tile.isStackHead ? tile : nil).id(tile.url)
                }
            }
        } else {
            versionAwareGrid(urls, shown: shown, exampleSet: exampleSet)
        }
    }

    private func hybridMatchSubheading(_ title: String) -> some View {
        Text(title)
            .font(LuttyTheme.captionFont.weight(.semibold))
            .foregroundStyle(LuttyTheme.secondary)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func versionAwareGrid(_ urls: [URL], shown: [URL], exampleSet: Set<URL>) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148, maximum: 236), spacing: 10)],
                  alignment: .leading, spacing: 10) {
            if versions.stacksEnabled {
                ForEach(versions.tiles(for: urls), id: \.url) { tile in
                    versionGridCell(tile, shown: shown, isExample: exampleSet.contains(tile.url)).id(tile.url)
                }
            } else {
                ForEach(urls, id: \.self) { url in
                    MediaSelectorGridTile(
                        workspace: workspace,
                        tutorials: tutorials,
                        cull: cull,
                        moments: moments,
                        interaction: interaction,
                        unifyChanges: unifyChanges,
                        recordChanges: recordChanges,
                        url: url,
                        shown: shown,
                        isExample: exampleSet.contains(url),
                        role: role,
                        versionMember: versions.member(for: url)
                    )
                    .id(url)
                }
            }
        }
    }

    @ViewBuilder
    private func versionGridCell(_ tile: MediaVersionTile, shown: [URL], isExample: Bool) -> some View {
        if tile.isStackHead, let key = tile.stackKey {
            let stack = versions.stack(for: tile.url)
            let confirmedTrims = stack?.members.filter(\.isConfirmedTrim).count ?? 0
            let duplicates = stack.map { s in
                s.members.filter { MediaVersions.isFlaggedDuplicate($0, in: s) }.count
            } ?? 0
            let badge: MediaStackBadge? = tile.isKeeper
                ? MediaStackBadge(title: "Keeper", systemImage: "film.stack")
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
                pill: .grid,
                toggle: { versions.toggleExpanded(key) }
            ) {
                MediaSelectorGridTile(
                    workspace: workspace,
                    tutorials: tutorials,
                    cull: cull,
                    moments: moments,
                    interaction: interaction,
                    unifyChanges: unifyChanges,
                    recordChanges: recordChanges,
                    url: tile.url,
                    shown: shown,
                    isExample: isExample,
                    role: role,
                    stackHead: true
                )
            }
        } else {
            MediaSelectorGridTile(
                workspace: workspace,
                tutorials: tutorials,
                cull: cull,
                moments: moments,
                interaction: interaction,
                unifyChanges: unifyChanges,
                recordChanges: recordChanges,
                url: tile.url,
                shown: shown,
                isExample: isExample,
                role: role,
                versionMember: tile.member
            )
        }
    }

    @ViewBuilder
    private func gridCell(_ url: URL, shown: [URL], isExample: Bool, stack: CullTile?) -> some View {
        if let stack, let key = stack.groupKey {
            let best = cull.isBest(url)
            MediaStackTile(count: stack.memberCount, badge: nil, expanded: stack.isExpanded,
                           summary: CullBrowsing.stackSummary(count: stack.memberCount, isBest: best,
                                                              mark: workspace.workflow.mark(for: url)),
                           kind: .burst,
                           pill: .grid,
                           toggle: { cull.toggleExpanded(key) }) {
                MediaSelectorGridTile(
                    workspace: workspace,
                    tutorials: tutorials,
                    cull: cull,
                    moments: moments,
                    interaction: interaction,
                    unifyChanges: unifyChanges,
                    recordChanges: recordChanges,
                    url: url,
                    shown: shown,
                    isExample: isExample,
                    role: role,
                    stackHead: true
                )
            }
        } else {
            MediaSelectorGridTile(
                workspace: workspace,
                tutorials: tutorials,
                cull: cull,
                moments: moments,
                interaction: interaction,
                unifyChanges: unifyChanges,
                recordChanges: recordChanges,
                url: url,
                shown: shown,
                isExample: isExample,
                role: role
            )
        }
    }
}

private struct CompositeRolePopoverContent: View {
    @ObservedObject var workspace: Workspace
    let url: URL
    let onDismiss: () -> Void

    var body: some View {
        let composite = workspace.record.composite
        let existing = composite.sources(matching: url)
        let firstSource = existing.first
        let isSuggested = firstSource.map { composite.isRoleSuggested(for: $0.id) } ?? false
        let orderedChoices = composite.orderedRolesForMenu(for: url)
        VStack(alignment: .leading, spacing: 6) {
            Text(workspace.mediaTitle(url))
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Divider()
            if let firstSource {
                if isSuggested {
                    Button {
                        composite.acceptSuggestedRole(for: firstSource.id)
                        onDismiss()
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
                        onDismiss()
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
                        onDismiss()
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
                    onDismiss()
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
                    onDismiss()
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
}

@MainActor
private enum MediaSelectorHelpers {
    static func unify(workspace: Workspace, role: TraySelectorRole) -> UnifyWorkspace? {
        role == .storyboardMembership ? workspace.unify : nil
    }

    static func record(workspace: Workspace, role: TraySelectorRole) -> RecordWorkspace? {
        role == .compositeSources ? workspace.record : nil
    }

    static func compositeFocusedURL(workspace: Workspace, role: TraySelectorRole) -> URL? {
        role == .compositeSources ? record(workspace: workspace, role: role)?.composite.focusedSourceURL : nil
    }

    static func selectedCompositeSlotRole(workspace: Workspace, role: TraySelectorRole) -> CompositeSlotRole? {
        guard let composite = record(workspace: workspace, role: role)?.composite,
              let partID = composite.selectedStudioPartID else { return nil }
        let aspect = CompositeAspectClass.classify(
            width: Double(max(2, composite.project.output.width)),
            height: Double(max(2, composite.project.output.height))
        )
        return composite.activeEditableLayout.slot(id: partID, aspectClass: aspect)?.role
    }

    static func tutorialTarget(_ role: TraySelectorRole, tutorials: GuidedTutorials) -> TutorialTarget? {
        switch (tutorials.expected, role) {
        case (.select(let count)?, .choose): .select(count)
        case (.reelAdd(let count)?, .storyboardMembership): .reelAdd(count)
        case (.reelSwap?, .storyboardMembership): .reelSwap
        case (.copyForWhatsApp?, .choose): .copyForWhatsApp
        default: nil
        }
    }

    static func isGuided(_ url: URL, role: TraySelectorRole, tutorials: GuidedTutorials) -> Bool {
        tutorialTarget(role, tutorials: tutorials) != nil && tutorials.isTutorialSample(url)
    }

    static func revealTutorialSample(in media: [URL], role: TraySelectorRole, tutorials: GuidedTutorials,
                                     proxy: ScrollViewProxy, anchor: UnitPoint? = .center) {
        guard tutorialTarget(role, tutorials: tutorials) != nil,
              let first = media.first(where: { tutorials.isTutorialSample($0) }) else { return }
        proxy.scrollTo(first, anchor: anchor)
    }

    static func matchedVideoTimestamp(for url: URL, workspace: Workspace) -> String? {
        guard workspace.semanticLoaded,
              let bestTime = workspace.semantic.bestTime(for: url) else { return nil }
        return SemanticSearchController.formatTimestamp(bestTime)
    }

    static func unfilteredTotal(for role: TraySelectorRole, shown: Int, workspace: Workspace) -> Int {
        switch role {
        case .choose:
            return max(shown, workspace.pictures.count)
        case .storyboardMembership:
            let base = workspace.pictures.count + (workspace.showExamples ? workspace.examples.count : 0)
            return max(shown, base)
        case .compositeSources:
            if workspace.recordTrayState.scope == .takes {
                return max(shown, record(workspace: workspace, role: role)?.sessionTakeMediaURLs.count ?? 0)
            }
            return max(shown, workspace.pictures.count)
        case .recordAttachments:
            return max(shown, workspace.pictures.count)
        }
    }

    static func currentRevealTarget(in displayedMedia: [URL], role: TraySelectorRole, workspace: Workspace) -> URL? {
        switch role {
        case .choose:
            guard let selection = workspace.selection,
                  workspace.positions(in: displayedMedia)[selection] != nil else { return nil }
            return selection
        case .compositeSources:
            guard let focused = compositeFocusedURL(workspace: workspace, role: role) else { return nil }
            return displayedMedia.first { $0.standardizedFileURL == focused }
        case .storyboardMembership, .recordAttachments:
            return nil
        }
    }

    static func accessibilityLabel(_ role: TraySelectorRole, workspace: Workspace) -> String {
        let size = MediaSelector.title(workspace.columnRegions.selector).lowercased()
        return switch role {
        case .choose, .recordAttachments: "Media Tray, \(size)"
        case .storyboardMembership: "Media Tray, Reel sources, \(size)"
        case .compositeSources: "Media Tray, Composite sources, \(size)"
        }
    }

    /// What an empty tray says: what a filter did, or what will appear here.
    static func emptyText(_ role: TraySelectorRole, filtered: Bool) -> String {
        if filtered { return "No files match the filter." }
        return switch role {
        case .compositeSources: "Recordings you add appear here."
        case .storyboardMembership: "Photos and videos you add appear here."
        case .choose, .recordAttachments: "Files you add appear here."
        }
    }

    static func isSelected(_ url: URL, role: TraySelectorRole, workspace: Workspace) -> Bool {
        switch role {
        case .choose:
            workspace.batchSelection.contains(url)
        case .storyboardMembership:
            unify(workspace: workspace, role: role)?.contains(url) ?? false
        case .compositeSources:
            !(record(workspace: workspace, role: role)?.composite.sources(matching: url).isEmpty ?? true)
        case .recordAttachments:
            false
        }
    }

    static func activate(_ url: URL, role: TraySelectorRole, shown: [URL]?, workspace: Workspace, interaction: SelectorInteraction) {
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
            unify(workspace: workspace, role: role)?.toggle(url)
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
            break
        }
    }

    /// Double-clicking a `.choose` tile while on Media jumps straight into editing (`Styles › Look` or `Frame`)
    /// without altering batch selection or violating the active project's tab policy.
    static func openTileForEditing(_ url: URL, isExample: Bool, workspace: Workspace) {
        guard workspace.page == .media,
              workspace.tutorials.expected == nil,
              MediaTileClick.modifiers().isEmpty else { return }
        let policy = workspace.activeTabPolicy
        let destination: Page? = if policy.isVisible(.styles) {
            .looks
        } else if policy.isVisible(.picture) {
            .picture
        } else {
            nil
        }
        guard let destination else { return }
        if isExample {
            workspace.openExample(url)
        } else if workspace.selection != url {
            workspace.chooseMedia(url, modifiers: [])
        }
        workspace.page = destination
    }

    /// Whether `openTileForEditing` can act on the current tab.
    static func opensInEditor(workspace: Workspace) -> Bool {
        workspace.page == .media
            && (workspace.activeTabPolicy.isVisible(.styles) || workspace.activeTabPolicy.isVisible(.picture))
    }

    static func tileNativeMenu(_ url: URL, role: TraySelectorRole, workspace: Workspace) -> NSMenu? {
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
            if let slotRole = selectedCompositeSlotRole(workspace: workspace, role: role) {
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
                    LuttyNativeMenu.addItem(to: submenu, title: "Styles › Look", symbol: Page.looks.icon) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .looks)
                    }
                    LuttyNativeMenu.addItem(to: submenu, title: "Styles › TouchUp", symbol: Page.touchUp.icon) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .touchUp)
                    }
                    LuttyNativeMenu.addItem(to: submenu, title: "Styles › Frame", symbol: Page.picture.icon) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .picture)
                    }
                    let isVideoSource = MediaFormats.isVideo(url)
                    let hasAudioTrack = isVideoSource || source.role.isAudioOnly
                    LuttyNativeMenu.addSeparator(to: submenu)
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: isVideoSource ? "Video › Edit" : "Video › Edit (video only)",
                        symbol: Page.video.icon,
                        enabled: isVideoSource,
                        toolTip: isVideoSource ? "Open this clip in Video › Edit." : "Video editing applies to video clips."
                    ) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .video)
                    }
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: isVideoSource ? "Video › Effects" : "Video › Effects (video only)",
                        symbol: Page.videoEffects.icon,
                        enabled: isVideoSource,
                        toolTip: isVideoSource ? "Open this clip in Video › Effects." : "Video effects apply to video clips."
                    ) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .videoEffects)
                    }
                    LuttyNativeMenu.addItem(
                        to: submenu,
                        title: hasAudioTrack ? "Video › Audio" : "Video › Audio (video or audio only)",
                        symbol: Page.audio.icon,
                        enabled: hasAudioTrack,
                        toolTip: hasAudioTrack ? "Open this source in Video › Audio." : "Audio editing applies to video or audio clips."
                    ) {
                        composite.requestFixSourceInEditor(source: source, targetPage: .audio)
                    }
                }
            }
            return menu
        case .recordAttachments:
            return nil
        }
    }

    static func accessibilityValue(_ url: URL, role: TraySelectorRole, origin: String, guided: Bool,
                                   versionMember: MediaVersions.Member? = nil,
                                   workspace: Workspace, cull: CullController) -> String {
        let state: [String]
        switch role {
        case .choose:
            let mark = workspace.workflow.mark(for: url)
            let versionText = versionMember.map { MediaVersions.memberBadgeText($0) }
            state = [workspace.batchSelection.contains(url) ? "Selected" : "Not selected"]
                + (workspace.selection == url ? ["Current"] : [])
                + (workspace.isEdited(url) ? ["Edited"] : [])
                + (versionText.map { [$0] } ?? [])
                + [PictureStarsBadge.spoken(mark: mark, cameraStars: workspace.cameraStars(of: url)),
                   workspace.picturePairs.mate(of: url) == nil ? nil : "RAW and JPEG",
                   workspace.cullActive ? Self.quality(of: url, cull: cull) : nil].compactMap { $0 }
        case .storyboardMembership:
            let unify = Self.unify(workspace: workspace, role: role)
            let count = unify?.selection.count ?? 0
            state = [unify?.position(of: url).map { "Source \($0) of \(count) in the video" } ?? "Not in the video"]
        case .compositeSources:
            let record = Self.record(workspace: workspace, role: role)
            if let badge = record?.composite.primaryRoleBadge(for: url) {
                let suggested = record?.composite.hasSuggestedRole(for: url) == true
                state = [suggested ? "In Composite as \(badge) (Suggested)" : "In Composite as \(badge)"]
            } else {
                state = ["Not in Composite"]
            }
        case .recordAttachments:
            state = []
        }
        return (state + [origin, guided ? "Tutorial sample" : ""]).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// What Cull found, in words: the best of its burst, and what is wrong.
    private static func quality(of url: URL, cull: CullController) -> String? {
        let parts = [cull.isBest(url) ? "Best of its burst" : nil, CullBrowsing.problem(cull.analyses[url])].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    static func accessibilityHint(_ url: URL, role: TraySelectorRole, selected: Bool, workspace: Workspace) -> String {
        switch role {
        case .choose: "Shows it in the preview. Command-click selects or deselects it."
        case .storyboardMembership:
            unify(workspace: workspace, role: role)?.issues[url] ?? (selected ? "Removes it from the video." : "Adds it to the end of the video.")
        case .compositeSources:
            selected ? "Selects this source in Composite. Command-click removes it; Option-click changes its role."
                : "Opens a role menu to add this file to Composite."
        case .recordAttachments:
            ""
        }
    }

    static func tooltip(_ url: URL, origin: String, role: TraySelectorRole, selected: Bool,
                        stackHead: Bool = false, versionMember: MediaVersions.Member? = nil,
                        workspace: Workspace, cull: CullController) -> String {
        switch role {
        case .choose:
            var lines: [String] = [origin]
            if let mate = workspace.picturePairs.mate(of: url) { lines.append("One picture with \(mate.lastPathComponent)") }
            if workspace.cullActive, let quality = quality(of: url, cull: cull) { lines.append(quality) }
            if !stackHead, let versionMember {
                let versionLabel: String = switch versionMember.relation {
                case .duplicate: "Duplicate"
                case .duplicateCandidate: "Possible duplicate"
                case .trim, .trimCandidate: MediaVersions.memberBadgeText(versionMember)
                }
                lines.append("Version: \(versionLabel)")
            }
            lines.append(opensInEditor(workspace: workspace)
                ? "Click to preview; double-click to edit. Command-click or the check selects or deselects it; shift-click adds a range."
                : "Click to preview. Command-click or the check selects or deselects it; shift-click adds a range.")
            return lines.joined(separator: "\n")
        case .storyboardMembership:
            let unify = Self.unify(workspace: workspace, role: role)
            let count = unify?.selection.count ?? 0
            let action = unify?.position(of: url).map { "Source \($0) of \(count). Click to remove it from the video." }
                ?? "Click to add it to the end of the video."
            return [origin, action, unify?.issues[url]].compactMap { $0 }.joined(separator: "\n")
        case .compositeSources:
            let record = Self.record(workspace: workspace, role: role)
            var lines: [String] = [origin]
            if let roleBadge = record?.composite.primaryRoleBadge(for: url) {
                let suggested = record?.composite.hasSuggestedRole(for: url) == true
                lines.append(suggested ? "Role: \(roleBadge) (Suggested)" : "Role: \(roleBadge)")
            }
            if record?.isSessionTakeURL(url) == true { lines.append("Session Take") }
            lines.append(selected
                ? "Click to focus in Composite. ⌘-click removes; ⌥-click changes role; drag onto a canvas slot."
                : "Click to choose a role and add to Composite, or drag directly onto a canvas slot.")
            return lines.joined(separator: "\n")
        case .recordAttachments:
            return origin
        }
    }
}

/// Observes `MediaSectionCollapse` per section so collapsing a MediaSelector Grid group redraws immediately.
private struct SelectorSectionContent<Content: View>: View {
    @ObservedObject var collapse: MediaSectionCollapse
    let sectionID: MediaSectionKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        if !collapse.contains(sectionID) {
            content()
        }
    }
}

/// Inline status banner at the top of `MediaSelector` Grid for clip-version confirmation and capture-info reads.
private struct SelectorGridStatusBanner: View {
    @ObservedObject var catalog: MediaCatalog
    @ObservedObject var versions: MediaVersionsController
    let metadataNeeded: Bool
    let files: [URL]
    let filtering: Bool

    var body: some View {
        if versions.confirming {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Confirming versions… \(versions.confirmedCount) of \(versions.totalToConfirm)")
                    .foregroundStyle(LuttyTheme.secondary)
            }
            .font(LuttyTheme.secondaryFont)
            .accessibilityElement(children: .combine)
            .padding(.bottom, 10)
        } else if metadataNeeded,
                  catalog.isReading
                    || (!catalog.unreadable.isEmpty && files.contains(where: { catalog.unreadable.contains($0) })) {
            MediaCatalogStatus(catalog: catalog, files: files, filtering: filtering)
                .padding(.bottom, 10)
        }
    }
}

/// Compact progress chip in the Strip status bar while confirming versions or reading capture metadata.
private struct SelectorStripProgressChip: View {
    @ObservedObject var catalog: MediaCatalog
    @ObservedObject var versions: MediaVersionsController

    var body: some View {
        if versions.confirming {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Confirming versions… \(versions.confirmedCount)/\(versions.totalToConfirm)")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        } else if case .reading(let done, let total) = catalog.phase {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("Reading capture info… \(done)/\(total)")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The one library filter's search, kind and mark. The filter popover shares these fields across strip and grid;
/// Media's inspector edits the same values.
private struct SelectorFilterFields: View {
    @ObservedObject var workspace: Workspace
    var searchFocus: FocusState<Bool>.Binding
    /// Let the search field take the row's spare width.
    var expands = false
    /// Show shared Sort and Group pickers (enabled for `.choose` tabs such as Media and Batch, never Unify).
    var showOrderControls = false
    /// Name each menu. Without a name "All" and "All Marks" say little on their own.
    var showsTitles = false
    /// Omit the inline search box when invoked from the grid header, which already shows `LuttySearchField`.
    var includeSearch = true

    var body: some View {
        if includeSearch {
            LuttySearchField(
                "Search filenames or places",
                text: $workspace.mediaSearch,
                accessibilityIdentifier: "lutty.tray.search",
                focusBinding: searchFocus
            )
            .frame(minWidth: 110, maxWidth: expands ? .infinity : 220)
            .optionTooltip("Search Media",
                           detail: "Show only files whose names or saved place names contain this text. Every tab uses the same filter.")
        }
        MediaHighlightedPicker(
            title: "Media kind",
            selection: $workspace.mediaKind,
            choices: MediaKind.allCases.map { .init($0, $0.rawValue) },
            isActive: workspace.mediaKind != .all,
            showsTitle: showsTitles
        )
        .fixedSize(horizontal: !showsTitles, vertical: false)
        if !workspace.cullActive {
            MediaHighlightedPicker(
                title: "Mark",
                selection: Binding(
                    get: { workspace.workflow.mediaMarkFilter },
                    set: { workspace.workflow.mediaMarkFilter = $0 }
                ),
                choices: [.init(nil, "All Marks")] + MediaMark.allCases.map { .init($0, $0.title) },
                isActive: workspace.workflow.mediaMarkFilter != nil,
                showsTitle: showsTitles
            )
            .fixedSize(horizontal: !showsTitles, vertical: false)
        }
        if showOrderControls {
            MediaSortPicker(workspace: workspace, showsTitle: showsTitles)
                .fixedSize(horizontal: !showsTitles, vertical: false)
            MediaGroupPicker(workspace: workspace, showsTitle: showsTitles)
                .fixedSize(horizontal: !showsTitles, vertical: false)
        }
    }
}

/// The shared filter popover (`UX-036`, `A1-15`) for both Strip and Grid. Its search field takes focus when it
/// opens from Strip, and its collapsed `More filters` disclosure holds `MediaFilterControls` (auto-expanded whenever
/// any metadata filter inside it is active).
struct SelectorFilterPopover: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var cull: CullController
    @ObservedObject private var settings = LuttySettings.shared
    @ObservedObject private var placeNames: PlaceNameStore
    @StateObject private var moreFiltersExpanded: BoolBox
    @FocusState private var searchFocused: Bool
    let includeSearch: Bool

    init(workspace: Workspace, includeSearch: Bool = true) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _cull = ObservedObject(wrappedValue: workspace.cull)
        _placeNames = ObservedObject(wrappedValue: workspace.placeNames)
        _moreFiltersExpanded = StateObject(wrappedValue: BoolBox(!workspace.mediaFilter.isEmpty))
        self.includeSearch = includeSearch
    }

    var body: some View {
        let hasMetadataFilters = !workspace.mediaFilter.isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                Text(ShortcutAction.focusSearch.named("Filter Media")).font(LuttyTheme.bodyFont.weight(.semibold))
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    if workspace.traySelectorRole == .compositeSources {
                        LuttySegments(
                            title: "Scope",
                            selection: Binding(
                                get: { workspace.recordTrayState.scope },
                                set: { workspace.setTrayMediaScope($0) }
                            ),
                            choices: TrayMediaScope.allCases.map { LuttyChoice($0, $0.rawValue) },
                            showsTitle: true,
                            detail: { "Show \($0.rawValue.lowercased()) media in the Media Tray." }
                        )
                        Toggle("In Composite only", isOn: Binding(
                            get: { workspace.recordTrayState.filterInCompositeOnly },
                            set: { workspace.recordTrayState.filterInCompositeOnly = $0 }
                        ))
                        .controlSize(.small)
                    }
                    SelectorFilterFields(workspace: workspace, searchFocus: $searchFocused,
                                         expands: true, showOrderControls: workspace.traySelectorRole == .choose,
                                         showsTitles: true, includeSearch: includeSearch)
                    if workspace.traySelectorRole == .choose,
                       workspace.mediaGroup == .place || workspace.mediaFilter.hasLocation {
                        if !settings.lookUpPlaceNames {
                            PlaceNameLookupPrompt(settings: settings)
                        } else if placeNames.isResolving {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.small)
                                Text("Looking up place names…").foregroundStyle(LuttyTheme.secondary)
                            }
                            .font(LuttyTheme.secondaryFont)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    if workspace.cullActive {
                        Text("The piles in Cull’s inspector sort by mark.")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                LuttyDivider()
                VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                    Button {
                        moreFiltersExpanded.value.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: moreFiltersExpanded.value ? "chevron.down" : "chevron.right")
                                .font(LuttyTheme.microFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.secondary)
                                .frame(width: 10)
                            Text("More filters")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                            if hasMetadataFilters {
                                LuttyStatusPill("Active", tint: LuttyTheme.accent, style: .capsule)
                            }
                            Spacer(minLength: 0)
                        }
                        .frame(minHeight: 24)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("More filters")
                    .accessibilityValue(moreFiltersExpanded.value ? "Expanded" : "Collapsed")
                    .accessibilityIdentifier("lutty.tray.moreFilters")

                    if moreFiltersExpanded.value {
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
                let total = max(shown, workspace.pictures.count)
                HStack(spacing: LuttyTheme.rowSpacing) {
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
                moreFiltersExpanded.value = true
            }
            if includeSearch {
                DispatchQueue.main.async { searchFocused = true }
            }
        }
        .onChange(of: hasMetadataFilters) { _, active in
            if active {
                moreFiltersExpanded.value = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.tray.filterPopover")
    }
}

/// The selector's own view state: whether the filter popover is open, tile popovers,
/// reveal-current triggers, and the grid's resize drag.
@MainActor
private final class SelectorInteraction: ObservableObject {
    @Published var showsFilters = false
    @Published var showsGridFilters = false
    @Published var compositeRolePopoverURL: URL? = nil
    @Published var revealCurrentToken: Int = 0
    private var cullURLs: (tiles: [CullTile], urls: [URL]) = ([], [])
    /// The grid's height when a drag on its top edge began.
    var dragStartHeight: CGFloat?
    var resizeCursorShown = false

    /// The files of the last Cull tiles asked about. One stable list lets each tile compare its `shown` at no cost.
    func urls(of tiles: [CullTile]) -> [URL] {
        if cullURLs.tiles != tiles { cullURLs = (tiles, tiles.map(\.url)) }
        return cullURLs.urls
    }

    /// The files of those tiles, for a click.
    var cullFiles: [URL] { cullURLs.urls }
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
/// is in `.compositeSources` mode.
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
