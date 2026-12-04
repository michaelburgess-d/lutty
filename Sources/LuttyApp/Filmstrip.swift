import AppKit
import Combine
import LuttyCore
import SwiftUI

/// The media selector at the bottom of the shared tray. It is one view for every tab: it lists the library in the
/// same place with the same size, and only the click action and badges follow the tab (`TraySelectorRole`): on
/// every tab but Unify a click shows the file and its check badge changes the one selection; on Unify a click adds
/// or removes a reel source. While the library filter hides files, a "Filtered · Clear" chip says so.
struct Filmstrip: View {
    @ObservedObject var workspace: Workspace
    /// Highlights the tutorial's samples while a `select` or `reelAdd` step waits for them.
    @ObservedObject private var tutorials: GuidedTutorials
    /// Redraws the Unify badges. It tracks Unify only while that tab is open, because `Workspace.unify` loads
    /// Unify on first use.
    @StateObject private var unifyChanges = UnifyChanges()
    /// Overlay scrollers draw over the content and legacy ones take their own band; both need the same height.
    @StateObject private var scroller = ScrollerStyle()

    init(workspace: Workspace) {
        _workspace = ObservedObject(wrappedValue: workspace)
        _tutorials = ObservedObject(wrappedValue: workspace.tutorials)
    }

    /// The Unify workspace while the selector edits its sources; nil on every other tab.
    private var unify: UnifyWorkspace? {
        workspace.traySelectorRole == .storyboardMembership ? workspace.unify : nil
    }

    var body: some View {
        let role = workspace.traySelectorRole
        let media = workspace.trayMedia
        let index = workspace.selection.flatMap { media.firstIndex(of: $0) }
        // The gallery choice applies on every tab so the selector looks the same wherever it appears.
        let mode: PreviewGallery? = workspace.previewGallery
        GeometryReader { geometry in
            let compact = mode == .grid
            let rowCount = mode?.rowCount ?? (geometry.size.height >= 220 && media.count >= 4 ? 2 : 1)
            let rowSpacing: CGFloat = compact ? 4 : 7
            let gaps = CGFloat(rowCount - 1) * rowSpacing
            // The scroller gets its own band under the tiles, as tall as an expanded overlay scroller, so it never
            // covers the file names. The band replaces the bottom padding.
            let clearance = scrollerClearance
            let innerHeight = max(1, geometry.size.height - Self.topPadding - clearance)
            let rowHeight = max(1, min(164, (innerHeight - gaps) / CGFloat(rowCount)))
            let baselineHeight = compact ? min(164, innerHeight) : rowHeight
            let thumbnailHeight = max(1, baselineHeight - Self.labelBand)
            let scale = mode?.thumbnailScale ?? 1
            let pictureWidth = 1.65 * thumbnailHeight
            // One row of tiles is as wide as a typical file name rather than the picture's aspect, so names such as
            // "Pacific Ocean · Stereo" read in full. The picture fills the wider tile. The grid keeps its names
            // over the picture and its denser tiles.
            let thumbnail = compact
                ? CGSize(width: min(208, max(101, pictureWidth)) * scale, height: thumbnailHeight * scale)
                : CGSize(width: min(208, max(Self.labelWidth, pictureWidth)), height: thumbnailHeight)
            let rows = Array(repeating: GridItem(.fixed(rowHeight), spacing: rowSpacing), count: rowCount)
            gallery(media, role: role, index: index, rows: rows, height: rowHeight * CGFloat(rowCount) + gaps,
                    clearance: clearance, thumbnail: thumbnail, compact: compact)
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .overlay(alignment: .top) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1).allowsHitTesting(false)
        }
        // The whole tray is the `select` or `reelAdd` step's target. A background marker keeps the tray's identity,
        // and its scroll position, when the step starts and ends.
        .background { Color.clear.tutorialTarget(tutorialTarget(role)) }
        .onChange(of: role, initial: true) { unifyChanges.track(unify) }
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
    private func revealTutorialSample(in media: [URL], role: TraySelectorRole, proxy: ScrollViewProxy) {
        guard tutorialTarget(role) != nil, let first = media.first(where: { tutorials.isTutorialSample($0) }) else { return }
        proxy.scrollTo(first, anchor: .center)
    }

    /// Space above the tiles, below the tray's divider.
    static let topPadding: CGFloat = 6
    /// Tile padding, the gap and one line of 13 pt label below a single-row thumbnail.
    static let labelBand: CGFloat = 24
    /// Narrowest single-row tile: fits about 20 characters of 13 pt label, such as "Lavender-Stereo-Demo".
    static let labelWidth: CGFloat = 144

    /// Height of the band under the tiles that the horizontal scroller uses. An overlay scroller widens on hover
    /// to the same size a legacy scroller always takes.
    private var scrollerClearance: CGFloat {
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: scroller.style)
    }

    private func gallery(_ media: [URL], role: TraySelectorRole, index: Int?, rows: [GridItem], height: CGFloat,
                         clearance: CGFloat, thumbnail: CGSize, compact: Bool) -> some View {
        HStack(spacing: 5) {
            // The toggle and arrows centre on the tiles, not on the tiles plus the scroller band.
            VStack(spacing: 4) {
                galleryToggle
                if role == .choose && workspace.libraryFiltersActive { filterChip }
            }
            .padding(.bottom, clearance)
            if media.isEmpty {
                // The library has media but this tab's filters match none. The strip keeps its place.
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
                            tile(url, role: role, size: thumbnail, compact: compact).id(url)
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
        .padding(.horizontal, 9)
        .padding(.top, Self.topPadding)
        .accessibilityLabel(accessibilityLabel(role, compact: compact))
    }

    /// A filter is never hidden on a tab that has no filter controls: the chip shows it and clears it.
    private var filterChip: some View {
        let hidden = workspace.hiddenSelectionCount
        let detail = "Filters hide part of the library on every tab. Click to show every file; the selection does not change."
            + (hidden > 0 ? " \(hidden) selected file\(hidden == 1 ? " is" : "s are") hidden." : "")
        return Button(action: workspace.clearLibraryFilters) {
            VStack(spacing: 0) {
                Text("Filtered")
                Text("Clear").foregroundStyle(LuttyTheme.accent)
            }
            .font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(LuttyTheme.optionSurface(selected: true))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear Filters")
        .accessibilityValue(hidden > 0 ? "Library filtered, \(hidden) selected hidden" : "Library filtered")
        .accessibilityHint("Shows every file. The selection does not change.")
        .optionTooltip("Filtered · Clear", detail: detail)
        .accessibilityIdentifier("lutty.tray.filtered")
    }

    private var galleryToggle: some View {
        let grid = workspace.previewGallery == .grid
        let title = grid ? "Show One Row" : "Show Two Rows"
        // Not the grid or film glyphs: those mean All and Video in the media kind filter.
        return LuttyIconButton(title: title, systemImage: grid ? "rectangle.split.3x1" : "rectangle.grid.1x2",
                               detail: "Choose one row of thumbnails or a compact two-row grid. Applies on every tab.") {
            workspace.previewGallery = grid ? .filmstrip : .grid
        }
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

    private func accessibilityLabel(_ role: TraySelectorRole, compact: Bool) -> String {
        let rows = compact ? ", two rows" : ""
        return switch role {
        case .choose: "Media filmstrip\(rows)"
        case .storyboardMembership: "Media filmstrip, Unify sources\(rows)"
        }
    }

    private func isSelected(_ url: URL, role: TraySelectorRole) -> Bool {
        switch role {
        case .choose: workspace.batchSelection.contains(url)
        case .storyboardMembership: unify?.contains(url) ?? false
        }
    }

    private func activate(_ url: URL, role: TraySelectorRole) {
        switch role {
        case .choose:
            // A plain click previews the file; command toggles it and shift adds a range, as in Batch's grid and
            // Media's catalogue. The check badge toggles without changing the preview.
            workspace.chooseMedia(url, modifiers: MediaTileClick.modifiers())
        case .storyboardMembership:
            unify?.toggle(url)
        }
    }

    private func tile(_ url: URL, role: TraySelectorRole, size: CGSize, compact: Bool) -> some View {
        let title = workspace.mediaTitle(url)
        let origin = EditorLabels.mediaOrigin(url, isExample: workspace.examples.contains(url))
        let selected = isSelected(url, role: role)
        let video = GradeEngine.isVideo(url)
        // The highlight shows the selection, or Unify membership; an outline marks the file in the preview.
        let current = workspace.selection == url
        // A tutorial sample the current step asks for carries an accent ring, as Media's guided example does.
        let guided = isGuided(url, role: role)
        return Button { activate(url, role: role) } label: {
            VStack(alignment: .leading, spacing: compact ? 3 : 2) {
                ZStack {
                    Color.black
                    if let thumbnail = workspace.posters.images[url] {
                        Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                    } else {
                        Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                    }
                }
                .frame(width: size.width, height: size.height)
                .clipped()
                .overlay(alignment: .bottom) {
                    if compact {
                        // The grid's duration sits at the end of the name band, so it never covers the badges at
                        // the top corners; the name truncates in the middle to make room.
                        HStack(spacing: 2) {
                            Text(title).font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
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
                .overlay(alignment: .bottomTrailing) {
                    if !compact && video { MediaDurationBadge(catalog: workspace.mediaCatalog, url: url) }
                }
                .overlay(alignment: .topTrailing) { badge(url, role: role, selected: selected) }
                .overlay(alignment: .topLeading) {
                    if role == .storyboardMembership, unify?.issues[url] != nil {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10))
                            .foregroundStyle(.yellow)
                            .padding(3).background(.black.opacity(0.65), in: Circle()).padding(3)
                            .accessibilityHidden(true)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                if !compact {
                    // Middle truncation keeps the end of similar names, such as "-Demo" or "-2", visible.
                    Text(title).font(LuttyTheme.secondaryFont).lineLimit(1).truncationMode(.middle)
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
            .overlay {
                if guided {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(LuttyTheme.accent, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            if role != .storyboardMembership {
                Button(selected ? "Deselect" : "Select") { workspace.toggleSelection(url, extends: false) }
                Divider()
                MediaMarkMenu(current: workspace.workflow.mark(for: url)) { workspace.workflow.mark($0, urls: [url]) }
                Divider()
                EditClipboardMenuItems(workspace: workspace, source: url, targets: workspace.editPasteTargets(clicked: url))
            }
        }
        .accessibilityLabel(title)
        .accessibilityHint(accessibilityHint(url, role: role, selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .modifier(MediaFactsTooltip(catalog: workspace.mediaCatalog, url: url, title: title,
                                    detail: tooltip(url, origin: origin, role: role, selected: selected),
                                    value: [accessibilityValue(url, role: role), origin,
                                            guided ? "Tutorial sample" : ""].filter { !$0.isEmpty }
                                        .joined(separator: ", ")))
        .task(id: workspace.posters.revision) { await workspace.loadMediaThumbnail(url) }
    }

    @ViewBuilder
    private func badge(_ url: URL, role: TraySelectorRole, selected: Bool) -> some View {
        switch role {
        case .choose:
            Button {
                workspace.toggleSelection(url, extends: MediaTileClick.modifiers().contains(.shift))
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
        case .storyboardMembership:
            Group {
                if let position = unify?.position(of: url) {
                    Text(position.formatted()).font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.black)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(LuttyTheme.accent, in: Capsule())
                } else {
                    Image(systemName: "circle").font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .background(Color.black.opacity(0.65), in: Circle())
                }
            }
            .padding(3)
            .accessibilityHidden(true)
        }
    }

    private func accessibilityValue(_ url: URL, role: TraySelectorRole) -> String {
        switch role {
        case .choose:
            let mark = workspace.workflow.mark(for: url)
            return ([workspace.batchSelection.contains(url) ? "Selected" : "Not selected"]
                + (workspace.selection == url ? ["Current"] : [])
                + (mark == .unmarked ? [] : [mark.title])).joined(separator: ", ")
        case .storyboardMembership:
            let count = unify?.selection.count ?? 0
            return unify?.position(of: url).map { "Source \($0) of \(count) in the video" } ?? "Not in the video"
        }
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
