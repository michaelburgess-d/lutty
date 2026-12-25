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
            ? "Search subtitles, on-screen text and pictures in “\(collection.name)”…"
            : "Search subtitles and on-screen text in “\(collection.name)”…"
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
                collections.closeSearch()
                searchFocused = false
            }
            .optionTooltip(
                "Search Collection",
                detail: "Searches subtitles and on-screen text in this collection’s files, and pictures when a search model is installed.",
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
                    collections.closeSearch()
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
            if !collections.searchQuery.isEmpty {
                Text("Press Return to search")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
            }
        case .searching(_, let status):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(status ?? "Searching…")
                    .font(LuttyTheme.captionFont.monospacedDigit())
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
                let keeps = collections.searchSoFar != nil
                Button(keeps ? "Stop" : "Cancel") {
                    collections.stopSearch()
                    searchFocused = false
                }
                .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                .optionTooltip(keeps ? "Stop Search" : "Cancel Search",
                               detail: keeps ? "Stops looking and keeps the matches found so far."
                                   : "Stops this search and returns to the collection grid.")
                .accessibilityLabel(keeps ? "Stop search" : "Cancel search")
                .accessibilityIdentifier("lutty.collections.search.cancel")
            }
        case .results(_, let result):
            let summary = CollectionSearchCoverageSummary(
                result: result,
                collection: collection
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
        let _ = collections.thumbRevision
        Group {
            switch collections.searchPhase {
            case .idle:
                EmptyView()
            case .searching(let query, let status):
                if let found = collections.searchSoFar {
                    matchesList(query: query, result: found, summary: nil)
                } else {
                    searchingState(query: query, status: status)
                }
            case .failed(_, let message):
                failedState(message: message)
            case .results(let query, let result):
                resultsContent(query: query, result: result)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LuttyTheme.canvas)
        // A new look needs new thumbnails.
        .onChange(of: collection) { _, _ in collections.scheduleVisibleSearchThumbnails() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Search results for \(collection.name)")
        .accessibilityIdentifier("lutty.collections.search.results")
    }

    // MARK: - Searching / Failed / Empty States

    private func searchingState(query: String, status: String?) -> some View {
        VStack(spacing: LuttyTheme.controlSpacing) {
            ProgressView()
                .controlSize(.regular)
            VStack(spacing: 4) {
                Text("Searching “\(collection.name)”…")
                    .font(LuttyTheme.sectionFont)
                    .foregroundStyle(LuttyTheme.primary)
                Text(
                    status ?? (
                        collections.hasPictureSearchModel
                            ? "Checking subtitles, on-screen text and pictures for “\(query)”."
                            : "Checking subtitles and on-screen text for “\(query)”."
                    )
                )
                .font(LuttyTheme.secondaryFont.monospacedDigit())
                .foregroundStyle(LuttyTheme.secondary)
                .multilineTextAlignment(.center)
            }
            Button("Cancel") {
                collections.closeSearch()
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
                    collections.closeSearch()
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
            collection: collection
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
                        : summary.gapItems.joined(separator: " "),
                    title: "Nothing Was Searched",
                    systemImage: "exclamationmark.triangle"
                ) {
                    Button("Back to Grid") {
                        collections.closeSearch()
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
                    return ([summary.searchedLine] + summary.gapItems).joined(separator: " ")
                }()
                LuttyEmptyState(
                    detailMessage,
                    title: "Nothing Found for “\(query)”",
                    systemImage: "magnifyingglass"
                ) {
                    Button("Clear Search") {
                        collections.closeSearch()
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
        summary: CollectionSearchCoverageSummary?
    ) -> some View {
        let groups = collections.searchGroups(for: result, in: collection)
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: LuttyTheme.sectionSpacing) {
                if let summary { coverageSummaryCard(summary) }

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
                    .accessibilityLabel("\(group.source.name), \(group.items.count) \(group.items.count == 1 ? "match" : "matches")")
                }
            }
            .padding(14)
        }
    }

    private func groupHeader(_ group: CollectionSearchGroup) -> some View {
        HStack(spacing: 6) {
            Image(systemName: group.source.kind == .film ? "film" : "photo")
                .font(LuttyTheme.captionFont.weight(.medium))
                .foregroundStyle(LuttyTheme.secondary)
                .accessibilityHidden(true)

            Text(group.source.name)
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
        }
        .padding(.horizontal, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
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
                        Text(summary.gapItems.joined(separator: " "))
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
                Image(systemName: item.source.kind == .film ? "film" : "photo")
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

                switch item.match.evidence {
                case .dialogue:
                    LuttyMiddleDot()
                    HStack(spacing: 3) {
                        Image(systemName: "captions.bubble")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text(item.match.track.flatMap { $0.isEmpty ? nil : $0 } ?? "Subtitles")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                case .text:
                    LuttyMiddleDot()
                    HStack(spacing: 3) {
                        Image(systemName: "text.viewfinder")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                            .accessibilityHidden(true)
                        Text("On-screen text")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                case .picture:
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

            switch item.match.evidence {
            case .dialogue, .text:
                if let text = item.match.text, !text.isEmpty {
                    Text(highlightedMatch(text, query: query))
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .picture:
                Text(item.source.kind == .film ? "Matched by picture at this moment." : "Matched by picture.")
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
                detail: "Adds the exact frame at \(timeLabel) to “\(collectionName)”."
            )
            .accessibilityLabel("Add \(item.match.source) at \(timeLabel) to \(collectionName)")
            .accessibilityIdentifier("lutty.collections.search.add")
        }
    }

    private var spokenRowSummary: String {
        var parts = [item.match.source, timeLabel]
        switch item.match.evidence {
        case .dialogue:
            if let text = item.match.text {
                parts.append(text.replacingOccurrences(of: "\n", with: " "))
            }
            if let track = item.match.track { parts.append(track) }
        case .text:
            parts.append("On-screen text")
            if let text = item.match.text {
                parts.append(text.replacingOccurrences(of: "\n", with: " "))
            }
        case .picture:
            parts.append("Picture match")
        }
        if isPlaced { parts.append("In collection") }
        return parts.joined(separator: ", ")
    }

    private func highlightedMatch(_ source: String, query: String) -> AttributedString {
        let cleaned = source.replacingOccurrences(of: "\n", with: " ")
        var attr = AttributedString(cleaned)
        let trimmed = query.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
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
