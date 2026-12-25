import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// Slim search strip below the Collections top strip. Uses `LuttySearchField` and keeps
/// Escape handling local while typing so Escape clears search before leaving Collections.
@MainActor
struct CollectionsSearchBar: View {
    @ObservedObject var collections: CollectionsController
    let collection: MediaCollection

    @FocusState private var searchFocused: Bool

    private var placeholder: String {
        collections.hasPictureSearchModel
            ? "Search subtitles and pictures in “\(collection.name)”…"
            : "Search subtitles in “\(collection.name)”…"
    }

    var body: some View {
        HStack(spacing: LuttyTheme.rowSpacing) {
            LuttySearchField(
                placeholder,
                text: Binding(
                    get: { collections.searchQuery },
                    set: { collections.updateSearchQuery($0) }
                ),
                accessibilityIdentifier: "lutty.collections.search.field",
                focusBinding: $searchFocused,
                onSubmit: { collections.submitSearch() }
            )
            .frame(minWidth: 220, maxWidth: 420)
            .onExitCommand {
                if collections.isSearchActive {
                    collections.clearSearch()
                }
                searchFocused = false
            }
            .optionTooltip(
                "Search Collection",
                detail: "Searches subtitles in this collection’s films, and pictures when a search model is installed.",
                action: .focusSearch
            )

            statusTrailing

            Spacer(minLength: 0)

            if collections.isSearchActive {
                LuttyCloseButton(
                    label: "Close search",
                    detail: "Clears the search and returns to the collection grid.",
                    accessibilityIdentifier: "lutty.collections.search.close",
                    key: .fixed(.escape)
                ) {
                    collections.clearSearch()
                    searchFocused = false
                }
            }
        }
        .padding(.horizontal, PreviewTopStripMetrics.horizontalPadding)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background(LuttyTheme.chrome)
        // Also when the bar has just appeared, as when ⌘F leaves Large view.
        .onChange(of: collections.wantsSearchFocus, initial: true) { _, wanted in
            guard wanted else { return }
            Task { @MainActor in
                collections.wantsSearchFocus = false
                searchFocused = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.collections.search.bar")
    }

    @ViewBuilder
    private var statusTrailing: some View {
        switch collections.searchPhase {
        case .idle:
            EmptyView()
        case .searching:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text("Searching…")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Button("Cancel") {
                    collections.clearSearch()
                    searchFocused = false
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip("Cancel Search", detail: "Stops this search and returns to the collection grid.")
                .accessibilityLabel("Cancel search")
                .accessibilityIdentifier("lutty.collections.search.cancel")
            }
        case .results(_, let result):
            let summary = CollectionSearchCoverageSummary(
                result: result,
                collection: collection,
                sourceStates: collections.sourceStates
            )
            let text: String = if !summary.searchedAnything {
                "Not searched"
            } else if result.matches.isEmpty {
                "Nothing found"
            } else {
                result.matches.count == 1 ? "1 match" : "\(result.matches.count) matches"
            }
            Text(text)
                .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
        case .failed:
            Text("Search failed")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.error)
        }
    }
}

/// Main canvas view while a collection search is running or showing results.
/// Keeps "still searching", "not searched" and "nothing found" distinct, groups matches by film,
/// and lets the person add an exact frame or jump to one already in the collection.
@MainActor
struct CollectionsSearchResultsView: View {
    @ObservedObject var collections: CollectionsController
    let collection: MediaCollection

    @StateObject private var showCoverageDetails = ValueBox(false)

    var body: some View {
        let _ = collections.searchThumbRevision
        let _ = collections.thumbRevision
        Group {
            switch collections.searchPhase {
            case .idle:
                EmptyView()
            case .searching(let query):
                searchingState(query: query)
            case .failed(_, let message):
                failedState(message: message)
            case .results(let query, let result):
                resultsContent(query: query, result: result)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search results for \(collection.name)")
        .accessibilityIdentifier("lutty.collections.search.results")
    }

    // MARK: - Searching / Failed / Empty States

    private func searchingState(query: String) -> some View {
        VStack(spacing: LuttyTheme.controlSpacing) {
            ProgressView()
                .controlSize(.regular)
            VStack(spacing: 4) {
                Text("Searching “\(collection.name)”…")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                Text(
                    collections.hasPictureSearchModel
                        ? "Checking subtitles and pictures for “\(query)”."
                        : "Checking subtitles for “\(query)”."
                )
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
            }
            Button("Cancel") {
                collections.clearSearch()
            }
            .buttonStyle(LuttyButtonStyle(prominent: false))
            .optionTooltip("Cancel Search", detail: "Stops this search and returns to the collection grid.")
            .accessibilityLabel("Cancel search")
            .accessibilityIdentifier("lutty.collections.search.searchingCancel")
        }
        .padding(LuttyTheme.paneInset)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func failedState(message: String) -> some View {
        LuttyEmptyState(
            message,
            title: "Couldn’t Search “\(collection.name)”",
            systemImage: "exclamationmark.triangle"
        ) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                Button("Try Again") {
                    collections.submitSearch()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false))
                .optionTooltip("Try Again", detail: "Runs this search again.")
                .accessibilityLabel("Try search again")
                .accessibilityIdentifier("lutty.collections.search.retry")

                Button("Back to Grid") {
                    collections.clearSearch()
                }
                .buttonStyle(LuttyButtonStyle(prominent: false))
                .optionTooltip("Back to Grid", detail: "Closes search and shows the collection grid.")
                .accessibilityLabel("Back to collection grid")
                .accessibilityIdentifier("lutty.collections.search.backToGrid")
            }
            .padding(.top, 4)
        }
        .padding(LuttyTheme.paneInset)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func resultsContent(query: String, result: CollectionSearchResult) -> some View {
        let summary = CollectionSearchCoverageSummary(
            result: result,
            collection: collection,
            sourceStates: collections.sourceStates
        )
        if !summary.searchedAnything {
            notSearchedState(summary: summary)
        } else if result.matches.isEmpty {
            nothingFoundState(query: query, summary: summary)
        } else {
            matchesList(query: query, result: result, summary: summary)
        }
    }

    private func notSearchedState(summary: CollectionSearchCoverageSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                LuttyEmptyState(
                    summary.gapItems.isEmpty
                        ? summary.searchedLine
                        : summary.gapItems.joined(separator: " · ") + ".",
                    title: "Nothing Was Searched",
                    systemImage: "exclamationmark.triangle"
                ) {
                    Button("Back to Grid") {
                        collections.clearSearch()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false))
                    .optionTooltip("Back to Grid", detail: "Closes search and returns to the collection grid.")
                    .accessibilityLabel("Back to collection grid")
                    .accessibilityIdentifier("lutty.collections.search.notSearchedBack")
                    .padding(.top, 4)
                }

                if !summary.fileDetails.isEmpty {
                    coverageFileList(summary.fileDetails)
                }
            }
            .padding(LuttyTheme.paneInset)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .accessibilityIdentifier("lutty.collections.search.notSearched")
    }

    private func nothingFoundState(query: String, summary: CollectionSearchCoverageSummary) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
                let detailMessage: String = {
                    if summary.gapItems.isEmpty {
                        return summary.searchedLine
                    }
                    return "\(summary.searchedLine) \(summary.gapItems.joined(separator: " · "))."
                }()
                LuttyEmptyState(
                    detailMessage,
                    title: "Nothing Found for “\(query)”",
                    systemImage: "magnifyingglass"
                ) {
                    Button("Clear Search") {
                        collections.clearSearch()
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false))
                    .optionTooltip("Clear Search", detail: "Clears the search and returns to the collection grid.")
                    .accessibilityLabel("Clear search")
                    .accessibilityIdentifier("lutty.collections.search.nothingFoundClear")
                    .padding(.top, 4)
                }

                if !summary.fileDetails.isEmpty {
                    coverageFileList(summary.fileDetails)
                }
            }
            .padding(LuttyTheme.paneInset)
            .frame(maxWidth: 560, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .accessibilityIdentifier("lutty.collections.search.nothingFound")
    }

    // MARK: - Grouped Matches List

    private func matchesList(
        query: String,
        result: CollectionSearchResult,
        summary: CollectionSearchCoverageSummary
    ) -> some View {
        let groups = collections.searchGroups(for: result, in: collection)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
                coverageSummaryCard(summary)

                ForEach(groups) { group in
                    VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
                        groupHeader(group)

                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(group.items) { item in
                                let existing = collections.existingPlacement(for: item, in: collection)
                                let thumb = collections.searchThumbnail(for: item, in: collection)
                                CollectionSearchResultRow(
                                    item: item,
                                    query: query,
                                    collectionName: collection.name,
                                    existingPlacementID: existing?.id,
                                    thumbnail: thumb.image,
                                    isLoadingThumbnail: thumb.isLoading,
                                    isAdding: collections.addingSearchMatchIDs.contains(item.id),
                                    onAdd: { collections.addSearchMatch(item) },
                                    onShowInGrid: { id in collections.showPlacementFromSearch(id) }
                                )
                                .onAppear { collections.searchItemAppeared(item) }
                                .onDisappear { collections.searchItemDisappeared(item.id) }
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("\(group.sourceName), \(group.items.count) \(group.items.count == 1 ? "match" : "matches")")
                }
            }
            .padding(14)
        }
    }

    private func groupHeader(_ group: CollectionSearchGroup) -> some View {
        HStack(spacing: 6) {
            Image(systemName: group.kind == .film ? "film" : "photo")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)

            Text(group.sourceName)
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            if let disambiguator = group.disambiguator, !disambiguator.isEmpty {
                Text(disambiguator)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            LuttyMiddleDot()

            Text(group.items.count == 1 ? "1 match" : "\(group.items.count) matches")
                .font(LuttyTheme.captionFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)

            Spacer(minLength: 8)

            if let coverage = group.coverage {
                let note = groupCoverageNote(coverage: coverage, kind: group.kind)
                if !note.isEmpty {
                    Text(note)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func groupCoverageNote(coverage: CollectionSearchResult.Coverage, kind: CollectionSource.Kind) -> String {
        var parts: [String] = []
        if !coverage.tracks.isEmpty {
            parts.append(coverage.tracks.count == 1 ? coverage.tracks[0] : "\(coverage.tracks.count) subtitle tracks")
        }
        if let interval = coverage.pictureInterval, interval > 0 {
            let rounded = (interval * 10).rounded() / 10
            let formatted = abs(rounded.rounded() - rounded) < 0.05
                ? "\(Int(rounded.rounded())) s"
                : String(format: "%.1f s", rounded)
            parts.append("Pictures every \(formatted)")
        } else if kind == .photo && coverage.problems.isEmpty {
            parts.append("Picture searched")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Coverage Strip & Per-File Details

    private func coverageSummaryCard(_ summary: CollectionSearchCoverageSummary) -> some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: summary.gapItems.isEmpty ? "checkmark.circle" : "info.circle")
                    .font(LuttyTheme.iconSmallFont)
                    .foregroundStyle(summary.gapItems.isEmpty ? LuttyTheme.success : LuttyTheme.secondary)
                    .padding(.top, 1)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.searchedLine)
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    if !summary.gapItems.isEmpty {
                        Text(summary.gapItems.joined(separator: " · "))
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: 8)

                if !summary.fileDetails.isEmpty {
                    Button {
                        showCoverageDetails.value.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(showCoverageDetails.value ? "Hide Details" : "Details")
                                .font(LuttyTheme.captionFont.weight(.medium))
                            Image(systemName: showCoverageDetails.value ? "chevron.up" : "chevron.down")
                                .font(LuttyTheme.captionFont)
                                .accessibilityHidden(true)
                        }
                    }
                    .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                    .optionTooltip(
                        showCoverageDetails.value ? "Hide Search Details" : "Show Search Details",
                        detail: "Shows what was searched and what was skipped in each file of this collection."
                    )
                    .accessibilityLabel(showCoverageDetails.value ? "Hide search coverage details" : "Show search coverage details")
                    .accessibilityIdentifier("lutty.collections.search.coverageToggle")
                }
            }

            if showCoverageDetails.value {
                coverageFileList(summary.fileDetails)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
                .fill(LuttyTheme.surface)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.collections.search.coverage")
    }

    private func coverageFileList(_ details: [CollectionSearchCoverageSummary.FileDetail]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(details) { file in
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: file.kind == .film ? "film" : "photo")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(file.hasGap ? LuttyTheme.warning : LuttyTheme.secondary)
                        .padding(.top, 2)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            Text(file.name)
                                .font(LuttyTheme.captionFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if let disambiguator = file.disambiguator, !disambiguator.isEmpty {
                                Text(disambiguator)
                                    .font(LuttyTheme.captionFont)
                                    .foregroundStyle(LuttyTheme.muted)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                        Text(file.statusText)
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
            }
        }
        .padding(10)
        .background {
            RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                .fill(LuttyTheme.panel)
        }
    }
}

// MARK: - Result Row

@MainActor
private struct CollectionSearchResultRow: View {
    let item: CollectionSearchMatchItem
    let query: String
    let collectionName: String
    let existingPlacementID: UUID?
    let thumbnail: CGImage?
    let isLoadingThumbnail: Bool
    let isAdding: Bool
    let onAdd: () -> Void
    let onShowInGrid: (UUID) -> Void

    @StateObject private var hover = LuttyHoverBox()
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor
    @Environment(\.colorSchemeContrast) private var contrast

    private var isPlaced: Bool { existingPlacementID != nil }

    private var timeLabel: String {
        if let seconds = item.match.seconds {
            return FrameSearch.timecode(seconds)
        }
        return "Photo"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: LuttyTheme.cardCornerRadius)
        let emphasise = differentiateWithoutColor || contrast == .increased
        HStack(alignment: .center, spacing: LuttyTheme.controlSpacing) {
            thumbnailBox
            detailsColumn
            Spacer(minLength: LuttyTheme.rowSpacing)
            actionButton
        }
        .padding(8)
        .background {
            shape.fill(hover.isHovered ? LuttyTheme.elevated : LuttyTheme.surface)
        }
        .overlay {
            if emphasise {
                shape.strokeBorder(LuttyTheme.divider, lineWidth: 1)
            }
        }
        .onHover { hover.isHovered = $0 }
        .accessibilityElement(children: .contain)
    }

    private var thumbnailBox: some View {
        let frameShape = RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
        return ZStack {
            frameShape.fill(LuttyTheme.canvas)
            if let thumbnail {
                Image(decorative: thumbnail, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    .padding(2)
            } else {
                Image(systemName: item.sourceKind == .film ? "film" : "photo")
                    .font(LuttyTheme.iconMediumFont)
                    .foregroundStyle(LuttyTheme.muted)
            }
        }
        .frame(width: 96, height: 60)
        .overlay(alignment: .bottomTrailing) {
            if isLoadingThumbnail && thumbnail == nil {
                ProgressView()
                    .controlSize(.mini)
                    .padding(4)
            }
        }
        .accessibilityHidden(true)
    }

    private var detailsColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(timeLabel)
                    .font(LuttyTheme.captionFont.monospaced().weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(LuttyTheme.primary)

                if item.match.evidence == .dialogue, let track = item.match.track, !track.isEmpty {
                    LuttyMiddleDot()
                    Text(track)
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else if item.match.evidence == .picture {
                    LuttyMiddleDot()
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.accent)
                            .accessibilityHidden(true)
                        Text("Picture match")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                }

                if isPlaced {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.success)
                            .accessibilityHidden(true)
                        Text("In collection")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.primary)
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background {
                        Capsule().fill(LuttyTheme.success.opacity(0.16))
                    }
                }
            }

            if item.match.evidence == .dialogue, let text = item.match.text, !text.isEmpty {
                Text(highlightedDialogue(text, query: query))
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(item.sourceKind == .film ? "Matched by picture at this moment." : "Matched by picture.")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spokenRowSummary)
    }

    @ViewBuilder
    private var actionButton: some View {
        if let existingPlacementID {
            Button {
                onShowInGrid(existingPlacementID)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2")
                        .font(LuttyTheme.captionFont)
                        .accessibilityHidden(true)
                    Text("Show in Grid")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .optionTooltip(
                "Show in Grid",
                detail: "Selects this picture in “\(collectionName)”."
            )
            .accessibilityLabel("Show \(item.match.source) at \(timeLabel) in grid")
            .accessibilityIdentifier("lutty.collections.search.showInGrid")
        } else {
            Button(action: onAdd) {
                HStack(spacing: 4) {
                    if isAdding {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "plus")
                            .font(LuttyTheme.captionFont.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                    Text(isAdding ? "Adding…" : "Add")
                        .font(LuttyTheme.captionFont.weight(.medium))
                }
            }
            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
            .disabled(isAdding)
            .optionTooltip(
                "Add to Collection",
                detail: item.sourceKind == .film
                    ? "Adds the exact frame at \(timeLabel) to “\(collectionName)”."
                    : "Adds this photo to “\(collectionName)”."
            )
            .accessibilityLabel(
                item.sourceKind == .film
                    ? "Add \(item.match.source) at \(timeLabel) to \(collectionName)"
                    : "Add \(item.match.source) to \(collectionName)"
            )
            .accessibilityIdentifier("lutty.collections.search.add")
        }
    }

    private var spokenRowSummary: String {
        var parts = [item.match.source, timeLabel]
        if item.match.evidence == .dialogue, let text = item.match.text {
            parts.append(text.replacingOccurrences(of: "\n", with: " "))
            if let track = item.match.track { parts.append(track) }
        } else {
            parts.append("Picture match")
        }
        if isPlaced { parts.append("In collection") }
        return parts.joined(separator: ", ")
    }

    private func highlightedDialogue(_ source: String, query: String) -> AttributedString {
        let cleaned = source.replacingOccurrences(of: "\n", with: " ")
        var attr = AttributedString(cleaned)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return attr }

        let nsText = cleaned as NSString
        var searchRange = NSRange(location: 0, length: nsText.length)
        while searchRange.location < nsText.length {
            let found = nsText.range(
                of: trimmed,
                options: [.caseInsensitive, .diacriticInsensitive],
                range: searchRange
            )
            if found.location == NSNotFound { break }
            if let swiftRange = Range(found, in: cleaned),
               let attrRange = Range(swiftRange, in: attr) {
                attr[attrRange][AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] = LuttyTheme.accent
                attr[attrRange].inlinePresentationIntent = .stronglyEmphasized
            }
            let nextLoc = found.location + max(1, found.length)
            searchRange = NSRange(location: nextLoc, length: nsText.length - nextLoc)
        }
        return attr
    }
}
