import Foundation
import LuttyCore
import SwiftUI

enum MediaGroup: String, CaseIterable {
    case none = "None", day = "Day", event = "Event", camera = "Camera", orientation = "Orientation"

    var mode: MediaGrouping.Mode? {
        switch self {
        case .none: nil
        case .day: .day
        case .event: .event
        case .camera: .camera
        case .orientation: .orientation
        }
    }
}

enum MediaOrientationFilter: String, CaseIterable {
    case any = "Any", landscape = "Landscape", portrait = "Portrait", square = "Square"

    var value: MediaMetadata.Orientation? {
        switch self {
        case .any: nil
        case .landscape: .landscape
        case .portrait: .portrait
        case .square: .square
        }
    }
}

/// Length bands for the Media filter. The bands meet without overlapping: each lower edge is included and each
/// upper edge is excluded, so a clip of exactly 15 s is in "15 s–1 min" and one of exactly 5 min is in
/// "5 min or more". `MediaGrouping.Filter` takes inclusive bounds, so an excluded upper edge is passed as the
/// largest value below it.
enum MediaLengthFilter: String, CaseIterable {
    case any = "Any", underFifteenSeconds = "Under 15 s", fifteenSecondsToOneMinute = "15 s–1 min",
         oneToFiveMinutes = "1–5 min", overFiveMinutes = "5 min or more"

    var bounds: (min: Double?, max: Double?) {
        switch self {
        case .any: (nil, nil)
        case .underFifteenSeconds: (nil, 15.0.nextDown)
        case .fifteenSecondsToOneMinute: (15, 60.0.nextDown)
        case .oneToFiveMinutes: (60, 300.0.nextDown)
        case .overFiveMinutes: (300, nil)
        }
    }

}

/// The Media inspector's metadata filters. They live only for the session, like search, and are combined with AND.
/// An active filter needs the catalog: files whose value is unknown, not yet read or unreadable do not match.
struct MediaFilterState: Equatable {
    var orientation = MediaOrientationFilter.any
    var length = MediaLengthFilter.any
    var hasAudio = false
    var hdr = false
    var hasLocation = false

    var isEmpty: Bool { orientation == .any && length == .any && !hasAudio && !hdr && !hasLocation }

    /// The typed core filter, or nil when nothing is active. The bands always form a valid range.
    var filter: MediaGrouping.Filter? {
        guard !isEmpty else { return nil }
        let bounds = length.bounds
        return try? MediaGrouping.Filter(orientation: orientation.value, minSeconds: bounds.min,
                                         maxSeconds: bounds.max, hasAudio: hasAudio, hdr: hdr,
                                         hasLocation: hasLocation)
    }

}

extension MediaSort {
    var order: MediaGrouping.Sort {
        switch self {
        case .name: .name
        case .modified: .modified
        case .captured: .captured
        case .duration: .duration
        case .size: .size
        }
    }

    /// Name and Modified use facts the folder scan already has. The other keys need the metadata catalog.
    var needsCatalog: Bool { self != .name && self != .modified }
}

/// One heading and its items in the Media inspector grid.
struct MediaSection: Identifiable {
    let id: MediaGrouping.Group.Key
    let title: String
    let urls: [URL]
    let seconds: Double

    var countText: String { urls.count == 1 ? "1 item" : "\(urls.count) items" }

    var durationText: String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 60 { return "\(Int(seconds.rounded())) s" }
        guard let minutes = Int(exactly: (seconds / 60).rounded()) else { return nil }
        if minutes < 60 { return "\(minutes) min" }
        return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min"
    }

    var spokenDuration: String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        if seconds < 60 {
            let rounded = Int(seconds.rounded())
            return rounded == 1 ? "1 second" : "\(rounded) seconds"
        }
        guard let minutes = Int(exactly: (seconds / 60).rounded()) else { return nil }
        let hours = minutes / 60, rest = minutes % 60
        let restText = rest == 1 ? "1 minute" : "\(rest) minutes"
        guard hours > 0 else { return restText }
        return (hours == 1 ? "1 hour" : "\(hours) hours") + (rest > 0 ? " \(restText)" : "")
    }
}

/// Capture metadata for catalog-backed controls and visible video tiles, read off the main actor.
///
/// Full reads revalidate each file's fingerprint. Visible reads populate badges in the default view.
/// Results from an older refresh are dropped, and removed files drop their entries.
@MainActor
final class MediaCatalog: ObservableObject {
    enum Phase: Equatable {
        case idle
        case reading(done: Int, total: Int)
        case finished
    }

    struct SectionKey: Equatable {
        let urls: [URL]
        let revision: Int
        let group: MediaGroup
        let sort: MediaSort
        let filter: MediaFilterState
    }

    @Published private(set) var phase = Phase.idle
    /// Files whose metadata could not be read or timed out. They stay listed and sort or group as undated.
    @Published private(set) var unreadable: Set<URL> = []
    private(set) var entries: [URL: MediaMetadata] = [:]
    /// Bumped whenever `entries` changes, so cached orders and sections are rebuilt.
    private(set) var revision = 0
    var onChange: (@MainActor () -> Void)?
    var sectionCache: (key: SectionKey, sections: [MediaSection])?
    /// Bumped whenever new entries are published, so duration badges and tile tooltips redraw. Unlike `onChange`,
    /// it never re-sorts the list, so badge reads for the default Name order stay cheap.
    @Published private(set) var badgeRevision = 0
    /// Collapsed group headers. Kept here rather than in the view so a collapse survives a tab switch, and in its
    /// own object so catalog reads never redraw the grids. Collapsing only hides tiles; the selection is untouched.
    let collapse = MediaSectionCollapse()

    private var fingerprints: [URL: UnifyFileFingerprint] = [:]
    private var generation = 0
    private var task: Task<Void, Never>?
    private var publishedRevision = 0
    private var lastPublish = ContinuousClock.now
    /// Files from the last refresh. Visible-tile reads apply only to files still listed.
    private var listed: Set<URL> = []
    /// Video tiles on screen that asked for a duration badge, counted because the tray and the inspector can show
    /// the same file at once.
    private var visible: [URL: Int] = [:]
    private var visibilityChangedAt = ContinuousClock.now
    /// Badge reads that failed or timed out. They are not marked unreadable, because a background read can time
    /// out under load; the next full read for a sort, group or filter tries them again.
    private var visibleFailed: Set<URL> = []
    private var visibleTask: Task<Void, Never>?

    func metadata(for url: URL) -> MediaMetadata? { entries[url] }

    /// Prunes entries to `files`. When `needed`, revalidates what is stored and reads anything new or changed.
    /// `retryFailed` reads unreadable files again, as on a folder open or add.
    func refresh(_ files: [URL], needed: Bool, retryFailed: Bool) {
        generation += 1
        task?.cancel()
        task = nil
        visibleTask?.cancel()
        visibleTask = nil
        visibleFailed = []
        let wanted = Set(files)
        listed = wanted
        let removed = entries.keys.filter { !wanted.contains($0) || (retryFailed && !needed) }
        for url in removed {
            entries.removeValue(forKey: url)
            fingerprints.removeValue(forKey: url)
        }
        fingerprints = fingerprints.filter { wanted.contains($0.key) }
        let unread = unreadable.filter { wanted.contains($0) }
        if retryFailed { for url in unread { fingerprints.removeValue(forKey: url) } }
        if unread != unreadable { unreadable = unread }
        if !removed.isEmpty { changed(force: true) }

        guard needed, !files.isEmpty else {
            if phase != .idle { phase = .idle }
            scheduleVisibleReads()
            return
        }
        phase = .reading(done: 0, total: files.count)
        let generation = generation
        let known = fingerprints
        task = Task.detached(priority: .utility) { [weak self] in
            var stale: [(URL, UnifyFileFingerprint)] = []
            var missing: [URL] = []
            for file in files {
                guard !Task.isCancelled else { return }
                if let current = UnifyFileFingerprint.resolved(file) {
                    if known[file] != current { stale.append((file, current)) }
                } else {
                    missing.append(file)
                }
            }
            guard let catalog = self else { return }
            await catalog.begin(generation, rereading: stale.map(\.0), missing: missing)

            var start = 0
            while start < stale.count {
                guard !Task.isCancelled else { return }
                let chunk = Array(stale[start..<min(start + 8, stale.count)])
                start += chunk.count
                let urls = chunk.map(\.0)
                var results: [URL: MediaMetadata] = [:]
                var failed: [URL] = []
                do {
                    results = try await MediaMetadataReader.readCatalog(urls)
                } catch {
                    // One slow or broken file fails the whole chunk. Read the files singly so the rest still load.
                    for url in urls {
                        guard !Task.isCancelled else { return }
                        do { results[url] = try await MediaMetadataReader.read(url) } catch { failed.append(url) }
                    }
                }
                guard !Task.isCancelled else { return }
                let prints = Dictionary(chunk, uniquingKeysWith: { first, _ in first })
                await self?.apply(generation, results: results, failed: failed, fingerprints: prints)
            }
            await self?.finish(generation)
        }
    }

    private func begin(_ generation: Int, rereading stale: [URL], missing: [URL]) {
        guard generation == self.generation else { return }
        var removed = false
        for url in stale + missing {
            // Never show an old entry for a file that is being read again.
            if entries.removeValue(forKey: url) != nil { removed = true }
            fingerprints.removeValue(forKey: url)
        }
        var unread = unreadable.subtracting(stale)
        unread.formUnion(missing)
        let unreadChanged = unread != unreadable
        if unreadChanged { unreadable = unread }
        if removed || unreadChanged { changed(force: true) }
        phase = stale.isEmpty ? .finished : .reading(done: 0, total: stale.count)
    }

    private func apply(_ generation: Int, results: [URL: MediaMetadata], failed: [URL],
                       fingerprints prints: [URL: UnifyFileFingerprint]) {
        guard generation == self.generation else { return }
        for (url, metadata) in results {
            entries[url] = metadata
            fingerprints[url] = prints[url]
        }
        for url in failed { fingerprints[url] = prints[url] }
        if !failed.isEmpty { unreadable.formUnion(failed) }
        if case .reading(let done, let total) = phase {
            phase = .reading(done: min(total, done + results.count + failed.count), total: total)
        }
        if !results.isEmpty || !failed.isEmpty { changed(force: false) }
    }

    private func finish(_ generation: Int) {
        guard generation == self.generation else { return }
        task = nil
        phase = .finished
        if publishedRevision != revision { publish() }
        scheduleVisibleReads()
    }

    /// Re-sorting a large grid on every chunk is wasteful; publish at most a few times a second while reading.
    private func changed(force: Bool) {
        revision &+= 1
        sectionCache = nil
        if force || ContinuousClock.now - lastPublish > .milliseconds(400) { publish() }
    }

    private func publish() {
        publishedRevision = revision
        lastPublish = .now
        badgeRevision &+= 1
        onChange?()
    }

    // MARK: Duration badges for visible tiles

    /// Whether a tile for `url` should ask for its duration: a listed video with no entry and no failed read.
    private func wantsBadge(_ url: URL) -> Bool {
        listed.contains(url) && entries[url] == nil && !unreadable.contains(url) && !visibleFailed.contains(url)
            && MediaFormats.isVideo(url) && !MediaFormats.isMatroska(url)
    }

    /// Called from a video tile's task while it is on screen; returns when the tile goes away. With the default
    /// Name or Modified order and no group or filter, the catalog is otherwise not read at all, so this reads
    /// only the videos actually shown: in small batches, after scrolling settles, at background priority, cache
    /// first, and never while a full catalog read is already running.
    func trackBadge(_ url: URL) async {
        guard !Task.isCancelled, MediaFormats.isVideo(url), !MediaFormats.isMatroska(url) else { return }
        if visible[url] == nil { visibilityChangedAt = .now }
        visible[url, default: 0] += 1
        defer {
            if let count = visible[url], count > 1 {
                visible[url] = count - 1
            } else {
                visible.removeValue(forKey: url)
                visibilityChangedAt = .now
            }
        }
        scheduleVisibleReads()
        let (lifetime, continuation) = AsyncStream<Void>.makeStream()
        defer { continuation.finish() }
        var iterator = lifetime.makeAsyncIterator()
        _ = await iterator.next()
    }

    private func scheduleVisibleReads() {
        guard visibleTask == nil, task == nil, visible.keys.contains(where: wantsBadge) else { return }
        let generation = generation
        visibleTask = Task { [weak self] in
            while !Task.isCancelled, let catalog = self, catalog.generation == generation, catalog.task == nil {
                let settled = catalog.visibilityChangedAt.advanced(by: .milliseconds(300))
                if settled > .now {
                    try? await Task.sleep(until: settled, clock: .continuous)
                    continue
                }
                let batch = Array(catalog.visible.keys.lazy.filter { catalog.wantsBadge($0) }.prefix(8))
                guard !batch.isEmpty else { break }
                let read = Task.detached(priority: .background) { await MediaBadgeRead.read(batch) }
                let result = await withTaskCancellationHandler(operation: { await read.value },
                                                               onCancel: { read.cancel() })
                guard !Task.isCancelled else { return }
                catalog.applyVisible(generation, result)
            }
            if let catalog = self, catalog.generation == generation { catalog.visibleTask = nil }
        }
    }

    private func applyVisible(_ generation: Int, _ result: MediaBadgeRead) {
        guard generation == self.generation, task == nil else { return }
        // A vanished file, a failed read or a read cut short is not asked for again until the next refresh.
        visibleFailed.formUnion(result.requested.filter { result.results[$0] == nil })
        var added = false
        for (url, metadata) in result.results where listed.contains(url) && entries[url] == nil {
            entries[url] = metadata
            fingerprints[url] = result.fingerprints[url]
            added = true
        }
        guard added else { return }
        // The list order does not depend on the catalog here (no full read is running or needed), so only the
        // badges redraw. A later sort, group or filter revalidates these entries by fingerprint.
        revision &+= 1
        sectionCache = nil
        badgeRevision &+= 1
    }

}

/// One batch of duration-badge reads for visible tiles. Files without a result are not asked for again until the
/// catalog next refreshes.
private struct MediaBadgeRead: Sendable {
    let requested: [URL]
    var results: [URL: MediaMetadata] = [:]
    var fingerprints: [URL: UnifyFileFingerprint] = [:]

    /// Reads a small batch of visible videos for their badges: AnalysisCache first, then the file.
    static func read(_ urls: [URL]) async -> MediaBadgeRead {
        var result = MediaBadgeRead(requested: urls)
        var present: [URL] = []
        for url in urls {
            guard !Task.isCancelled else { return result }
            // Files that vanished are left for the next folder refresh to report.
            if let print = UnifyFileFingerprint.resolved(url) {
                result.fingerprints[url] = print
                present.append(url)
            }
        }
        guard !present.isEmpty, !Task.isCancelled else { return result }
        do {
            result.results = try await MediaMetadataReader.readCatalog(present)
        } catch {
            // The full catalog tries failed files separately when a user needs them for a sort or filter.
        }
        return result
    }
}

extension Workspace {
    var mediaCatalogNeeded: Bool { mediaSort.needsCatalog || mediaGroup != .none || !mediaFilter.isEmpty }

    /// Called when the media list, examples, sort, group or filter change.
    func refreshMediaCatalog(retryFailed: Bool = false) {
        if mediaCatalog.onChange == nil {
            mediaCatalog.onChange = { [weak self] in self?.mediaCatalogChanged() }
        }
        var seen = Set<URL>()
        let files = (media + examples).filter { seen.insert($0).inserted }
        mediaCatalog.refresh(files, needed: mediaCatalogNeeded, retryFailed: retryFailed)
    }

    private func mediaCatalogChanged() {
        invalidateMediaLists()
        objectWillChange.send()
    }

    func mediaGroupingItems(_ urls: [URL]) -> [MediaGrouping.Item] {
        urls.map { MediaGrouping.Item(url: $0, modificationDate: mediaDates[$0], metadata: mediaCatalog.metadata(for: $0)) }
    }

    /// The catalog order for the list. Metadata filters apply first, so groups count only matching items. With a
    /// group, the list follows the grid's section order, as the CLI's `media list --group` does, so the tray and
    /// keyboard navigation match the grid.
    func catalogOrdered(_ urls: [URL]) -> [URL] {
        var items = mediaGroupingItems(urls)
        if let active = mediaFilter.filter { items = items.filter { active.matches($0) } }
        guard let mode = mediaGroup.mode else { return MediaGrouping.sort(items, by: mediaSort.order).map(\.url) }
        return MediaGrouping.group(items, by: mode, sortedBy: mediaSort.order, fallbackTimeZone: .current)
            .flatMap { $0.items.map(\.url) }
    }

    /// Sections for the grid, or nil when Group is None.
    func mediaSections(_ urls: [URL]) -> [MediaSection]? {
        guard let mode = mediaGroup.mode else { return nil }
        let key = MediaCatalog.SectionKey(urls: urls, revision: mediaCatalog.revision, group: mediaGroup,
                                          sort: mediaSort, filter: mediaFilter)
        if let cached = mediaCatalog.sectionCache, cached.key == key { return cached.sections }
        let groups = MediaGrouping.group(mediaGroupingItems(urls), by: mode, sortedBy: mediaSort.order,
                                         fallbackTimeZone: .current)
        let sections = groups.map { group in
            MediaSection(id: group.key, title: MediaSectionTitle.title(group), urls: group.items.map(\.url),
                         seconds: group.seconds)
        }
        mediaCatalog.sectionCache = (key, sections)
        return sections
    }
}

/// Which Media group headers are collapsed.
final class MediaSectionCollapse: ObservableObject {
    @Published private(set) var keys: Set<MediaGrouping.Group.Key> = []

    func contains(_ key: MediaGrouping.Group.Key) -> Bool { keys.contains(key) }
    func toggle(_ key: MediaGrouping.Group.Key) {
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
    }
    func expand(_ key: MediaGrouping.Group.Key) {
        if keys.contains(key) { keys.remove(key) }
    }
}

/// How much of a group the media selection or Batch holds. Only the group's shown items count.
enum MediaSectionCoverage: Equatable {
    case empty, partial(Int), full

    init(_ urls: [URL], in set: Set<URL>) {
        let count = urls.reduce(0) { $0 + (set.contains($1) ? 1 : 0) }
        self = count == 0 ? .empty : count == urls.count ? .full : .partial(count)
    }
}

extension Workspace {
    /// The header checkbox. Selecting adds the group's shown items to the media selection and keeps any other
    /// selected items, like Command-click does for one item. If the current item is outside the group, the group's
    /// first item becomes current and the anchor for Shift-click, unless `movesCurrent` is false (a collapsed group,
    /// which would otherwise open to show it) and there is a current item. Deselecting removes only this group's
    /// items; if the current item was among them, the first remaining selected item in list order becomes current.
    func toggleMediaSectionSelection(_ urls: [URL], movesCurrent: Bool = true) {
        guard let first = urls.first else { return }
        if MediaSectionCoverage(urls, in: mediaSelection) == .full {
            mediaSelection.subtract(urls)
            if let selection, urls.contains(selection) {
                let next = visibleMedia.first(where: { mediaSelection.contains($0) })
                selectionAnchor = next
                select(next, keepSelection: true)
            } else if let anchor = selectionAnchor, urls.contains(anchor) {
                selectionAnchor = selection.flatMap { mediaSelection.contains($0) ? $0 : nil }
            }
        } else {
            mediaSelection.formUnion(urls)
            if let selection, urls.contains(selection) {
                selectionAnchor = selection
            } else if !movesCurrent, selection != nil {
                return
            } else {
                selectionAnchor = first
                select(first, keepSelection: true)
            }
        }
    }

    /// Adds the group's shown items to the Batch selection. Items already in Batch, and other Batch items, stay.
    func addMediaSectionToBatch(_ urls: [URL], title: String) {
        let added = urls.filter { !batchSelection.contains($0) }
        guard !added.isEmpty else { return }
        batchSelection.formUnion(added)
        status = added.count == 1 ? "Added 1 item from \(title) to Batch."
            : "Added \(added.count) items from \(title) to Batch."
    }
}

enum MediaSectionTitle {
    static func title(_ group: MediaGrouping.Group, currentZone: TimeZone = .current) -> String {
        switch group.key {
        case .all: return "All Media"
        case .undated: return "Undated"
        case .day(let day):
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? currentZone
            let components = DateComponents(era: day.era, year: day.year, month: day.month, day: day.day, hour: 12)
            guard let date = calendar.date(from: components) else {
                return String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
            }
            return date.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: calendar.timeZone))
        case .event(let first):
            return eventTitle(group.items, currentZone: currentZone) ?? "From \(first.lastPathComponent)"
        case .camera(let make, let model):
            return MediaInfoFormatting.cameraText(make: make, model: model) ?? "Unknown Camera"
        case .orientation(let value):
            return value?.rawValue.capitalized ?? "Unknown Orientation"
        }
    }

    /// The event's capture span, shown in the first clip's own time zone when it stored one.
    private static func eventTitle(_ items: [MediaGrouping.Item], currentZone: TimeZone) -> String? {
        let dated = items.compactMap { item in item.metadata?.captureDate.map { ($0, item.metadata?.utcOffsetSeconds) } }
            .sorted { $0.0 < $1.0 }
        guard let first = dated.first, let last = dated.last else { return nil }
        let zone = first.1.flatMap { TimeZone(secondsFromGMT: $0) } ?? currentZone
        if last.0.timeIntervalSince(first.0) < 60 {
            return first.0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone))
        }
        return Date.IntervalFormatStyle(date: .abbreviated, time: .shortened, timeZone: zone).format(first.0..<last.0)
    }
}

/// A group heading in the Media grid: collapse, select-all checkbox, title, item count, total duration and Add to
/// Batch. The title is a VoiceOver header carrying the counts; the controls are separate elements beside it. In a
/// narrow inspector the title truncates first and the counts and controls keep their size.
struct MediaSectionHeader: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var collapse: MediaSectionCollapse
    let section: MediaSection
    var unreadable = 0

    var body: some View {
        let collapsed = collapse.contains(section.id)
        let selected = MediaSectionCoverage(section.urls, in: workspace.mediaSelection)
        let batch = MediaSectionCoverage(section.urls, in: workspace.batchSelection)
        let details = [section.countText, section.durationText].compactMap { $0 }.joined(separator: " · ")
        HStack(spacing: 4) {
            Button { collapse.toggle(section.id) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .rotationEffect(.degrees(collapsed ? 0 : 90))
                    .frame(width: 16, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(LuttyTheme.secondary)
            .accessibilityLabel(collapsed ? "Expand \(section.title)" : "Collapse \(section.title)")
            .optionTooltip(collapsed ? "Expand Group" : "Collapse Group",
                           detail: "Shows or hides this group’s items. Selected items stay selected.")

            Button { workspace.toggleMediaSectionSelection(section.urls, movesCurrent: !collapsed) } label: {
                Image(systemName: checkboxSymbol(selected))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected == .empty ? LuttyTheme.secondary : LuttyTheme.accent)
                    .frame(width: 20, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(section.urls.isEmpty)
            .accessibilityLabel("Select \(section.title)")
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(selectionValue(selected))
            .accessibilityHint(selected == .full ? "Deselects this group’s items. Other selected items stay selected."
                               : "Selects every item shown in this group. Other selected items stay selected.")
            .optionTooltip(selected == .full ? "Deselect Group" : "Select Group",
                           detail: "Applies to the items shown in this group. Other selected items stay selected; Command-click and Shift-click on tiles work as before.")

            Text(section.title)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(section.title)
                .accessibilityValue(spokenDetails(selected: selected, collapsed: collapsed))
            Spacer(minLength: 4)
            Text(details)
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .accessibilityHidden(true)
            LuttyIconButton(title: "Add \(section.title) to Batch", systemImage: "rectangle.stack.badge.plus",
                            detail: batchDetail(batch)) {
                workspace.addMediaSectionToBatch(section.urls, title: section.title)
            }
            .disabled(batch == .full || section.urls.isEmpty)
            .accessibilityValue(batchValue(batch))
        }
        .padding(.top, 6)
        .accessibilityElement(children: .contain)
        .onChange(of: workspace.selection) { _, current in
            // Keyboard navigation can move the current item into a collapsed group; open it so the current item
            // stays visible.
            guard let current, collapse.contains(section.id), section.urls.contains(current) else { return }
            collapse.expand(section.id)
        }
        .contextMenu {
            Button(selected == .full ? "Deselect Group" : "Select Group") {
                workspace.toggleMediaSectionSelection(section.urls, movesCurrent: !collapsed)
            }
            Button("Add Group to Batch") { workspace.addMediaSectionToBatch(section.urls, title: section.title) }
                .disabled(batch == .full)
            Button(collapsed ? "Expand Group" : "Collapse Group") { collapse.toggle(section.id) }
        }
    }

    private func checkboxSymbol(_ coverage: MediaSectionCoverage) -> String {
        switch coverage {
        case .empty: "square"
        case .partial: "minus.square.fill"
        case .full: "checkmark.square.fill"
        }
    }

    private func selectionValue(_ coverage: MediaSectionCoverage) -> String {
        switch coverage {
        case .empty: "None selected"
        case .partial(let count): "\(count) of \(section.urls.count) selected"
        case .full: section.urls.count == 1 ? "Selected" : "All \(section.urls.count) selected"
        }
    }

    private func batchValue(_ coverage: MediaSectionCoverage) -> String {
        switch coverage {
        case .empty: "Not in Batch"
        case .partial(let count): "\(count) of \(section.urls.count) in Batch"
        case .full: "In Batch"
        }
    }

    private func batchDetail(_ coverage: MediaSectionCoverage) -> String {
        switch coverage {
        case .full: "Every item shown in this group is in Batch."
        case .partial(let count): "\(count) of \(section.urls.count) are in Batch. Adds the rest; other Batch items stay."
        case .empty: "Adds the items shown in this group to Batch. Other Batch items stay."
        }
    }

    private func spokenDetails(selected: MediaSectionCoverage, collapsed: Bool) -> String {
        var parts = [section.countText]
        if let duration = section.spokenDuration { parts.append(duration) }
        if case .partial(let count) = selected { parts.append("\(count) selected") }
        if selected == .full { parts.append("all selected") }
        if unreadable > 0 { parts.append("\(unreadable) without readable info") }
        if collapsed { parts.append("collapsed") }
        return parts.joined(separator: ", ")
    }
}

/// A compact duration on a video tile, for a known positive duration. Text such as `0:37`, `13:40` or
/// `1:02:03`; VoiceOver reads the tile's own value instead.
enum MediaDurationBadgeText {
    static func text(_ metadata: MediaMetadata?) -> String? {
        guard let seconds = metadata?.duration, seconds.isFinite, seconds > 0,
              let whole = Int(exactly: max(1, seconds.rounded())) else { return nil }
        let hours = whole / 3600, minutes = whole / 60 % 60, secs = whole % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    /// Spoken form for VoiceOver, such as "13 minutes 40 seconds".
    static func spoken(_ metadata: MediaMetadata?) -> String? {
        guard let seconds = metadata?.duration, seconds.isFinite, seconds > 0,
              let whole = Int(exactly: max(1, seconds.rounded())) else { return nil }
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = whole >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        return formatter.string(from: TimeInterval(whole))
    }
}

/// The duration badge drawn over a video tile's picture. It observes the catalog itself, so a badge arriving
/// redraws only the badge, and its task asks the catalog for the duration while the tile is on screen.
struct MediaDurationBadge: View {
    @ObservedObject var catalog: MediaCatalog
    let url: URL
    var fontSize: CGFloat = 10
    var inset: CGFloat = 3

    var body: some View {
        // One container keeps a single task while the badge text arrives.
        ZStack {
            if let text = MediaDurationBadgeText.text(catalog.metadata(for: url)) {
                Text(text)
                    .font(.system(size: fontSize, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 3)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 3))
                    .padding(inset)
            } else {
                Color.clear.frame(width: 1, height: 1)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: url) {
            if GradeEngine.isVideo(url) { await catalog.trackBadge(url) }
        }
    }
}

/// Facts for a media tile's tooltip: capture time, duration, size and camera, from catalog entries already read.
/// Never the file name, which the tooltip already shows, and never coordinates.
enum MediaTileFacts {
    static func line(_ metadata: MediaMetadata?, currentZone: TimeZone = .current) -> String? {
        guard let metadata else { return nil }
        var parts: [String] = []
        if let date = metadata.captureDate {
            let zone = metadata.utcOffsetSeconds.flatMap { TimeZone(secondsFromGMT: $0) } ?? currentZone
            parts.append(date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone)))
        }
        if let text = MediaDurationBadgeText.text(metadata) { parts.append(text) }
        if let size = metadata.pixelSize { parts.append("\(size.width) × \(size.height)") }
        if let bytes = metadata.fileSize, bytes > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        if let camera = MediaInfoFormatting.cameraText(make: metadata.make, model: metadata.model) { parts.append(camera) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Adds the catalog facts line to a tile's tooltip and the spoken duration to its VoiceOver value. As a modifier
/// with its own observation, new catalog entries redraw these without re-evaluating the tile. The tile sets no
/// accessibility value of its own; pass it as `value`.
struct MediaFactsTooltip: ViewModifier {
    @ObservedObject var catalog: MediaCatalog
    let url: URL
    let title: String
    let detail: String
    var value = ""

    func body(content: Content) -> some View {
        let metadata = catalog.metadata(for: url)
        let facts = MediaTileFacts.line(metadata)
        let duration = GradeEngine.isVideo(url) ? MediaDurationBadgeText.spoken(metadata) : nil
        content
            .accessibilityValue([value.isEmpty ? nil : value, duration].compactMap { $0 }.joined(separator: ", "))
            .optionTooltip(title, detail: [detail.isEmpty ? nil : detail, facts].compactMap { $0 }.joined(separator: "\n"))
    }
}

/// Reading progress and read failures for the catalog-backed sorts, groups and filters. Sorting and grouping
/// never hide items: files without readable info sort last and fall into the Undated or Unknown group. An active
/// filter does hide them, because an unknown value never matches; the wording says so.
struct MediaCatalogStatus: View {
    @ObservedObject var catalog: MediaCatalog
    /// The files the status describes. While filtering, pass the files before the metadata filter so hidden
    /// unreadable files are still counted.
    let files: [URL]
    var filtering = false

    var body: some View {
        let unreadable = files.reduce(0) { $0 + (catalog.unreadable.contains($1) ? 1 : 0) }
        if case .reading(let done, let total) = catalog.phase {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Reading capture info… \(done) of \(total)").foregroundStyle(.secondary)
            }
            .font(LuttyTheme.secondaryFont)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(filtering
                ? "Reading capture info, \(done) of \(total) files. Matching items appear as info arrives."
                : "Reading capture info, \(done) of \(total) files. The order updates as info arrives.")
        }
        if unreadable > 0 {
            Label(filtering
                  ? (unreadable == 1 ? "Couldn’t read info for 1 item. Filters hide it."
                     : "Couldn’t read info for \(unreadable) items. Filters hide them.")
                  : (unreadable == 1 ? "Couldn’t read info for 1 item. It is listed last."
                     : "Couldn’t read info for \(unreadable) items. They are listed last."),
                  systemImage: "exclamationmark.triangle")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.secondary)
                .optionTooltip("Some files have no readable capture info",
                               detail: filtering
                               ? "A filter matches only known values, so these files are hidden until the filters are cleared. Info is read again when the folder is reopened or files are added."
                               : "They stay in the list, sorted after the others and grouped as Undated or Unknown. Info is read again when the folder is reopened or files are added.")
        }
    }
}

/// The Media inspector's orientation, length and metadata filters.
struct MediaFilterControls: View {
    @ObservedObject var workspace: Workspace

    var body: some View {
        LuttyPicker("Orientation", selection: $workspace.mediaFilter.orientation,
                    choices: MediaOrientationFilter.allCases.map { .init($0, $0.rawValue) })
        LuttyPicker("Length", selection: $workspace.mediaFilter.length,
                    choices: MediaLengthFilter.allCases.map { .init($0, $0.rawValue) })
            .optionTooltip("Length", detail: "Each band includes its lower edge and stops just before its upper edge. Stills and files without a known duration don’t match.")
        HStack(spacing: 4) {
            Toggle("Has audio", isOn: $workspace.mediaFilter.hasAudio)
            Toggle("HDR", isOn: $workspace.mediaFilter.hdr)
            Toggle("Has location", isOn: $workspace.mediaFilter.hasLocation)
            if !workspace.mediaFilter.isEmpty {
                Button("Clear") { workspace.mediaFilter = MediaFilterState() }
                    .font(LuttyTheme.secondaryFont.weight(.medium))
                    .accessibilityLabel("Clear Media Filters")
                    .optionTooltip("Clear Media Filters", detail: "Search, kind and Mark filters stay active.")
            }
        }
        .toggleStyle(MediaFilterChipStyle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Media filters")
    }
}

/// Shown in place of the grid when the filters hide every folder item. While info is still being read, the
/// wording says matches may yet appear.
struct MediaFilterEmptyStatus: View {
    @ObservedObject var catalog: MediaCatalog

    var body: some View {
        let reading: Bool = {
            if case .reading = catalog.phase { return true }
            return false
        }()
        Text(reading ? "No matching items yet." : "No matching items.")
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(.secondary)
            .accessibilityLabel(reading ? "No matching items yet. Items appear as capture info is read."
                                : "No matching items.")
    }
}

/// A compact on/off chip. VoiceOver reads it as a checkbox with its state.
private struct MediaFilterChipStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            configuration.label
                .font(LuttyTheme.secondaryFont.weight(.medium))
                .lineLimit(1)
                .foregroundStyle(configuration.isOn ? LuttyTheme.accent : LuttyTheme.primary)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background { LuttyTheme.optionSurface(selected: configuration.isOn) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
                .toggleStyle(.checkbox)
        }
    }
}
