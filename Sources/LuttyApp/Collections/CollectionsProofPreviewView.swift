import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// Live preview of the PDF proof pages in `Media › Collections`, supporting single-page, pair,
/// contact-sheet and facing-page views with slot selection, focal-point dragging and status reporting.
@MainActor
struct CollectionsProofPreviewView: View {
    @ObservedObject var collections: CollectionsController
    let collection: MediaCollection

    var body: some View {
        let _ = collections.proofRevision
        let plan = collections.proofPlan(for: collection)
        let current = collections.proofCurrentSpread(in: plan)
        let issues = collections.proofIssueSummary(for: plan, in: collection)

        VStack(spacing: 0) {
            if !plan.omitted.isEmpty || !issues.failed.isEmpty || !issues.lowResolution.isEmpty {
                issueStrip(plan: plan, issues: issues)
                LuttyDivider()
            }

            if plan.pages.isEmpty {
                unavailableEmptyState(plan: plan)
            } else if let current {
                stage(plan: plan, spread: current.spread)
                LuttyDivider()
                bottomBar(plan: plan, current: current)
            }
        }
        .background(LuttyTheme.canvas)
        .onAppear { collections.refreshProofPreview() }
        .onChange(of: collection) { _, _ in collections.refreshProofPreview() }
        .onChange(of: collections.currentPlacementID) { _, _ in collections.refreshProofPreview() }
        .onChange(of: collections.sourceStates) { _, _ in collections.refreshProofPreview() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("PDF Proof Preview")
        .accessibilityIdentifier("lutty.collections.proofPreview")
    }

    // MARK: - Issue Strip

    private func issueStrip(
        plan: CollectionsProofPlan,
        issues: CollectionsProofIssueSummary
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: LuttyTheme.rowSpacing) {
                if !plan.omitted.isEmpty {
                    let count = plan.omitted.count
                    let text: String = if count == 1, let first = plan.omitted.first {
                        "1 skipped (can’t be made): Picture \(first.collectionPosition) — \(first.reason)"
                    } else {
                        "\(count) pictures skipped (can’t be made)"
                    }
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .accessibilityHidden(true)
                        Text(text)
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.primary)
                            .lineLimit(1)
                        Button("Show in Grid") {
                            collections.selectBlockedPictures()
                        }
                        .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                        .optionTooltip(
                            "Show Skipped Pictures in Grid",
                            detail: "Switches to the grid with the skipped pictures selected so you can locate or fix them."
                        )
                        .accessibilityLabel("Show skipped pictures in grid")
                        .accessibilityIdentifier("lutty.collections.proof.showSkipped")
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background {
                        RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                            .fill(LuttyTheme.surface)
                    }
                }

                if !issues.failed.isEmpty {
                    let numbers = pageNumberList(issues.failed.map(\.pageNumber))
                    let title = issues.failed.count == 1
                        ? "Page \(numbers) can’t be made"
                        : "Can’t make pages \(numbers)"
                    Button {
                        if let id = issues.failed.first.flatMap({ collections.pictureToSelect(on: $0) }) {
                            collections.selectProofPage(placementID: id)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.error)
                                .accessibilityHidden(true)
                            Text(title)
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                                .fill(LuttyTheme.surface)
                        }
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(title, detail: "Jump to the first page that can’t be made.")
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("lutty.collections.proof.failedSummary")
                }

                if !issues.lowResolution.isEmpty {
                    // A page's figures are known once it has been drawn.
                    let isComplete = plan.pages.allSatisfy {
                        collections.proofPageSlotResolutions(for: $0, in: collection) != nil
                    }
                    let title = lowResolutionSummaryTitle(issues.lowResolution, isComplete: isComplete)
                    Button {
                        if let targetID = nextLowResPlacementID(from: issues.lowResolution) {
                            collections.selectProofPage(placementID: targetID)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.warning)
                                .accessibilityHidden(true)
                            Text(title)
                                .font(LuttyTheme.captionFont.weight(.medium))
                                .foregroundStyle(LuttyTheme.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            RoundedRectangle(cornerRadius: LuttyTheme.controlCornerRadius)
                                .fill(LuttyTheme.surface)
                        }
                    }
                    .buttonStyle(.plain)
                    .optionTooltip(
                        title,
                        detail: "These pictures print below \(CollectionProofOptions.lowResolutionPPI) pixels per inch and may look soft. Click to jump to one."
                    )
                    .accessibilityLabel(title)
                    .accessibilityIdentifier("lutty.collections.proof.lowResSummary")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
        }
        .background(LuttyTheme.chrome)
    }

    // MARK: - Page Stage

    private func stage(plan: CollectionsProofPlan, spread: CollectionsProofSpread) -> some View {
        let pageSize = collections.proof.pageSize
        let aspect = max(0.2, pageSize.width / max(1, pageSize.height))
        let facing = collections.proofFacingPages
        let footerHeight: CGFloat = 26

        return GeometryReader { geometry in
            let availW = max(120, geometry.size.width - 40)
            let availH = max(100, geometry.size.height - 28 - footerHeight)

            ZStack {
                LuttyTheme.canvas
                if facing {
                    let seamWidth: CGFloat = 1
                    let halfMaxW = max(60, (availW - seamWidth) / 2)
                    let sheetW = min(halfMaxW, availH * aspect)
                    let sheetH = sheetW / aspect
                    let leftPage = spread.left.flatMap { plan.pages.indices.contains($0) ? plan.pages[$0] : nil }
                    let rightPage = spread.right.flatMap { plan.pages.indices.contains($0) ? plan.pages[$0] : nil }

                    HStack(alignment: .top, spacing: 0) {
                        if let leftPage {
                            pageSheetColumn(page: leftPage, width: sheetW, height: sheetH, selectablePage: true)
                        } else {
                            Color.clear
                                .frame(width: sheetW, height: sheetH + footerHeight)
                                .accessibilityHidden(true)
                        }

                        Rectangle()
                            .fill(LuttyTheme.divider)
                            .frame(width: seamWidth, height: sheetH)
                            .accessibilityHidden(true)

                        if let rightPage {
                            pageSheetColumn(page: rightPage, width: sheetW, height: sheetH, selectablePage: true)
                        } else {
                            Color.clear
                                .frame(width: sheetW, height: sheetH + footerHeight)
                                .accessibilityHidden(true)
                        }
                    }
                } else if let pageIndex = spread.right ?? spread.left,
                          plan.pages.indices.contains(pageIndex) {
                    let sheetW = min(availW, availH * aspect)
                    let sheetH = sheetW / aspect
                    pageSheetColumn(page: plan.pages[pageIndex], width: sheetW, height: sheetH, selectablePage: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pageSheetColumn(
        page: CollectionProofPage,
        width: CGFloat,
        height: CGFloat,
        selectablePage: Bool
    ) -> some View {
        let state = collections.proofPageDisplayState(for: page, in: collection)
        let pageHasSelection = page.slots.contains { $0.placement.id == collections.currentPlacementID }

        return VStack(spacing: 6) {
            pageSheet(page: page, state: state, width: width, height: height, selectablePage: selectablePage)
                .contentShape(Rectangle())
                .onTapGesture { location in
                    guard selectablePage || page.slots.count > 1 else { return }
                    // Pictures take their own clicks. A caption belongs to its picture, and a click beside them keeps
                    // the selection when it is on this page already.
                    let point = CGPoint(x: location.x / width * page.bounds.width,
                                        y: (1 - location.y / height) * page.bounds.height)
                    if let captioned = page.slots.first(where: { $0.captionRect?.contains(point) == true }) {
                        collections.selectProofPage(placementID: captioned.placement.id)
                    } else if !pageHasSelection, let id = collections.pictureToSelect(on: page) {
                        collections.selectProofPage(placementID: id)
                    }
                }

            pageFooter(page: page, state: state, isSelected: pageHasSelection && selectablePage)
                .frame(width: width, height: 20)
        }
    }

    private func pageSheet(
        page: CollectionProofPage,
        state: CollectionsProofPageDisplayState,
        width: CGFloat,
        height: CGFloat,
        selectablePage: Bool
    ) -> some View {
        let fills = collections.proof.fills
        return ZStack(alignment: .topLeading) {
            switch state {
            case .ready(let rendered):
                Image(decorative: rendered.image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: width, height: height)
                    .accessibilityHidden(true)

            case .loading(let last):
                Rectangle()
                    .fill(LuttyTheme.panel)
                    .overlay {
                        if let last {
                            Image(decorative: last.image, scale: 2)
                                .resizable()
                                .interpolation(.high)
                        }
                    }
                    .overlay(alignment: last == nil ? .center : .bottomTrailing) {
                        ProgressView()
                            .controlSize(.small)
                            .padding(last == nil ? 0 : 8)
                    }
                    .frame(width: width, height: height)
                    .accessibilityHidden(true)

            case .failed(let reason):
                Rectangle()
                    .fill(LuttyTheme.panel)
                    .overlay {
                        VStack(spacing: LuttyTheme.rowSpacing) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(LuttyTheme.emptyStateGlyphFont)
                                .foregroundStyle(LuttyTheme.error)
                                .accessibilityHidden(true)
                            Text("Page \(page.pageNumber) can’t be made")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                                .multilineTextAlignment(.center)
                            Text(reason)
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Try Again") {
                                collections.retryProofPage(for: page)
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip("Try Again", detail: "Checks the file and tries drawing this proof page again.")
                            .accessibilityLabel("Try drawing page \(page.pageNumber) again")
                        }
                        .padding(16)
                        .frame(maxWidth: min(width - 16, 300))
                    }
                    .frame(width: width, height: height)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Page \(page.pageNumber) can’t be made, \(reason)")
            }

            // Outside the switch, so a drag goes on while its own changes are being drawn.
            if let overlay = state.overlay {
                slotOverlays(
                    page: page,
                    width: width,
                    height: height,
                    rendered: overlay.rendered,
                    isLoading: overlay.isLoading,
                    selectablePage: selectablePage,
                    fills: fills
                )
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius)
                .strokeBorder(LuttyTheme.subtleHairline, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.collections.proof.page.\(page.pageNumber)")
    }

    private func slotOverlays(
        page: CollectionProofPage,
        width: CGFloat,
        height: CGFloat,
        rendered: CollectionProofPreviewPage?,
        isLoading: Bool,
        selectablePage: Bool,
        fills: Bool
    ) -> some View {
        let multiSlot = page.slots.count > 1
        return ZStack(alignment: .topLeading) {
            ForEach(page.slots) { slot in
                let norm = page.normalizedTopLeftRect(for: slot)
                let slotW = max(1, norm.width * width)
                let slotH = max(1, norm.height * height)
                let isSelected = collections.currentPlacementID == slot.placement.id
                let showHighlight = isSelected && (multiSlot || selectablePage)
                let slotResolution = rendered?.resolution(for: slot.placement.id)

                ProofSlotOverlay(
                    collections: collections,
                    pageNumber: page.pageNumber,
                    slot: slot,
                    slotSize: CGSize(width: slotW, height: slotH),
                    isSelected: isSelected,
                    showHighlight: showHighlight,
                    selectable: multiSlot || selectablePage || fills,
                    fills: fills,
                    resolution: slotResolution,
                    isLoading: isLoading && rendered == nil
                )
                .frame(width: slotW, height: slotH)
                .offset(x: norm.minX * width, y: norm.minY * height)
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
    }

    private func pageFooter(
        page: CollectionProofPage,
        state: CollectionsProofPageDisplayState,
        isSelected: Bool
    ) -> some View {
        let selectedSlot = page.slots.first { $0.placement.id == collections.currentPlacementID }
        let descriptor: String = if page.slots.count == 1, let only = page.slots.first {
            only.source.name
        } else if let selectedSlot {
            "Picture \(selectedSlot.position) · \(selectedSlot.source.name)"
        } else if let first = page.slots.first, let last = page.slots.last {
            "Pictures \(first.position)–\(last.position)"
        } else {
            ""
        }

        return HStack(spacing: 6) {
            Text("Page \(page.pageNumber)")
                .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)

            Text(descriptor)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.muted)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            switch state {
            case .ready(let rendered):
                let lowSlots = rendered.slotResolutions.filter(\.isLowResolution)
                if !lowSlots.isEmpty {
                    let shownPPI = selectedSlot.flatMap { rendered.resolution(for: $0.placement.id) }
                        .flatMap { $0 < CollectionProofOptions.lowResolutionPPI ? $0 : nil }
                        ?? lowSlots.map(\.resolution).min() ?? rendered.resolution
                    let badgeText: String = if page.slots.count == 1 {
                        "Low resolution · \(shownPPI) ppi"
                    } else if lowSlots.count == 1 {
                        "Low res · Pic \(lowSlots[0].position) · \(lowSlots[0].resolution) ppi"
                    } else {
                        "Low res · \(lowSlots.count) pictures"
                    }
                    let detailText: String = {
                        if page.slots.count == 1 {
                            return "At this page size and margin, this picture prints at \(shownPPI) pixels per inch (under \(CollectionProofOptions.lowResolutionPPI) ppi) and may look soft."
                        }
                        let list = lowSlots.prefix(6).map { "Picture \($0.position) (\($0.resolution) ppi)" }.joined(separator: ", ")
                        let more = lowSlots.count > 6 ? "…" : ""
                        return "Pictures under \(CollectionProofOptions.lowResolutionPPI) pixels per inch on this page: \(list)\(more)."
                    }()
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .accessibilityHidden(true)
                        Text(badgeText)
                            .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                            .foregroundStyle(LuttyTheme.warning)
                            .lineLimit(1)
                    }
                    .optionTooltip("Low Resolution", detail: detailText)
                } else {
                    let ppi = selectedSlot.flatMap { rendered.resolution(for: $0.placement.id) } ?? rendered.resolution
                    Text("\(ppi) ppi")
                        .font(LuttyTheme.captionFont.monospacedDigit())
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                }
            case .failed:
                Text("Can’t be made")
                    .font(LuttyTheme.captionFont.weight(.medium))
                    .foregroundStyle(LuttyTheme.error)
                    .lineLimit(1)
            case .loading:
                Text("Drawing…")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.muted)
                    .lineLimit(1)
            }
        }
    }

    // MARK: - Bottom Bar

    private func bottomBar(
        plan: CollectionsProofPlan,
        current: (spreadIndex: Int, spreadCount: Int, spread: CollectionsProofSpread)
    ) -> some View {
        let facing = collections.proofFacingPages
        let prevTitle = facing ? "Previous Spread" : "Previous Page"
        let nextTitle = facing ? "Next Spread" : "Next Page"
        let canStepBack = current.spreadIndex > 0
        let canStepForward = current.spreadIndex + 1 < current.spreadCount
        let activeIndices = Set(current.spread.pageIndices)
        let currentPageNumber = plan.pages.indices.contains(collections.proofCurrentPageIndex(in: plan))
            ? plan.pages[collections.proofCurrentPageIndex(in: plan)].pageNumber
            : nil

        return HStack(spacing: 12) {
            HStack(spacing: 6) {
                LuttyIconButton(
                    title: "Previous",
                    systemImage: "chevron.left",
                    detail: facing ? "Go to the previous spread." : "Go to the previous page.",
                    showsTitle: true
                ) {
                    collections.stepProofSpread(by: -1)
                }
                .accessibilityLabel(prevTitle)
                .luttyDisabled(reason: canStepBack ? nil : "Already on the first page.", title: prevTitle)
                .accessibilityIdentifier("lutty.collections.proof.previous")

                Text(current.spread.label(totalPages: plan.pages.count, facing: facing))
                    .font(LuttyTheme.secondaryFont.weight(.medium).monospacedDigit())
                    .foregroundStyle(LuttyTheme.primary)
                    .frame(minWidth: 108)
                    .accessibilityLabel(current.spread.label(totalPages: plan.pages.count, facing: facing))
                    .accessibilityIdentifier("lutty.collections.proof.pageReadout")

                LuttyIconButton(
                    title: "Next",
                    systemImage: "chevron.right",
                    detail: facing ? "Go to the next spread." : "Go to the next page.",
                    showsTitle: true
                ) {
                    collections.stepProofSpread(by: 1)
                }
                .accessibilityLabel(nextTitle)
                .luttyDisabled(reason: canStepForward ? nil : "Already on the last page.", title: nextTitle)
                .accessibilityIdentifier("lutty.collections.proof.next")
            }

            if plan.pages.count > 1 {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 4) {
                            ForEach(Array(plan.pages.enumerated()), id: \.element.id) { index, page in
                                pagePill(page: page, index: index, active: activeIndices.contains(index), in: plan)
                                    .id(page.pageNumber)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onChange(of: currentPageNumber) { _, pageNumber in
                        if let pageNumber { scroll.scrollTo(pageNumber) }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }

            LuttySegments(
                title: "Spread",
                selection: $collections.proofFacingPages,
                choices: [
                    LuttyChoice(false, "Single"),
                    LuttyChoice(true, "Facing"),
                ],
                showsTitle: true,
                symbol: { $0 ? "book.pages" : "doc.text" },
                detail: { isFacing in
                    isFacing
                        ? "View pages side by side, starting with page 1 on the right. The saved PDF still has one page each."
                        : "Show one page at a time."
                }
            )
            .frame(width: 168)
            .accessibilityIdentifier("lutty.collections.proof.layout")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(LuttyTheme.chrome)
    }

    private func pagePill(
        page: CollectionProofPage,
        index: Int,
        active: Bool,
        in plan: CollectionsProofPlan
    ) -> some View {
        let hasError = collections.proofPageError(for: page, in: collection) != nil
        let isLowRes = !hasError && (collections.proofPageSlotResolutions(for: page, in: collection)?
            .contains(where: \.isLowResolution) ?? false)
        let statusText = hasError ? ", can’t be made" : (isLowRes ? ", low resolution" : "")
        let summaryDetail: String = if page.slots.count == 1, let only = page.slots.first {
            "\(only.source.name)\(statusText)"
        } else if let first = page.slots.first, let last = page.slots.last {
            "Pictures \(first.position)–\(last.position)\(statusText)"
        } else {
            statusText
        }

        return Button {
            collections.selectProofPage(at: index, in: plan)
        } label: {
            HStack(spacing: 3) {
                Text("\(page.pageNumber)")
                    .font(LuttyTheme.captionFont.weight(active ? .semibold : .regular).monospacedDigit())
                    .foregroundStyle(active ? LuttyTheme.primary : LuttyTheme.secondary)
                if hasError || isLowRes {
                    Circle()
                        .fill(hasError ? LuttyTheme.error : LuttyTheme.warning)
                        .frame(width: 5, height: 5)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 8)
            .frame(minWidth: 26, minHeight: 24)
            .background {
                RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                    .fill(active ? LuttyTheme.elevated : LuttyTheme.surface)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .optionTooltip("Page \(page.pageNumber)", detail: summaryDetail)
        .accessibilityLabel("Page \(page.pageNumber)\(statusText)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("lutty.collections.proof.pill.\(page.pageNumber)")
    }

    // MARK: - Empty / Unavailable State

    private func unavailableEmptyState(plan: CollectionsProofPlan) -> some View {
        let count = plan.omitted.count
        let message = count == 1
            ? "The only picture in “\(collection.name)” can’t be made (\(plan.omitted[0].reason.lowercased()))."
            : "None of the \(count) pictures in “\(collection.name)” can be made right now."
        return LuttyEmptyState(message, title: "No Proof Pages Can Be Made", systemImage: "exclamationmark.triangle") {
            LuttyIconButton(
                title: "Show Blocked Pictures in Grid",
                systemImage: "square.grid.2x2",
                detail: "Switches to the grid with the unavailable pictures selected so you can locate or fix them.",
                showsTitle: true
            ) {
                collections.selectBlockedPictures()
            }
            .accessibilityIdentifier("lutty.collections.proof.empty.selectBlocked")
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Helpers

    private func pageNumberList(_ numbers: [Int]) -> String {
        let shown = numbers.prefix(8).map(String.init).joined(separator: ", ")
        return numbers.count > 8 ? "\(shown)…" : shown
    }

    private func lowResolutionSummaryTitle(_ items: [CollectionsProofLowResPage], isComplete: Bool) -> String {
        let prefix = "Low resolution\(isComplete ? "" : " so far"): "
        if collections.proof.layout == .single {
            let numbers = pageNumberList(items.map(\.page.pageNumber))
            return "\(prefix)\(items.count == 1 ? "page" : "pages") \(numbers)"
        }
        let entries = items.prefix(5).map { item -> String in
            let pics = item.slots.map(\.position)
            if pics.count == 1 {
                return "page \(item.page.pageNumber) (picture \(pics[0]))"
            }
            let picList = pics.prefix(4).map(String.init).joined(separator: ", ") + (pics.count > 4 ? "…" : "")
            return "page \(item.page.pageNumber) (pictures \(picList))"
        }
        let suffix = items.count > 5 ? "…" : ""
        return "\(prefix)\(entries.joined(separator: ", "))\(suffix)"
    }

    private func nextLowResPlacementID(from items: [CollectionsProofLowResPage]) -> UUID? {
        let allIDs = items.flatMap { $0.slots.map(\.placementID) }
        guard !allIDs.isEmpty else { return nil }
        if let currentID = collections.currentPlacementID,
           let idx = allIDs.firstIndex(of: currentID) {
            return allIDs[(idx + 1) % allIDs.count]
        }
        return allIDs.first
    }
}

// MARK: - Interactive Slot Overlay

@MainActor
private struct ProofSlotOverlay: View {
    @ObservedObject var collections: CollectionsController
    let pageNumber: Int
    let slot: CollectionProofSlot
    let slotSize: CGSize
    let isSelected: Bool
    let showHighlight: Bool
    let selectable: Bool
    let fills: Bool
    let resolution: Int?
    let isLoading: Bool

    @StateObject private var dragOrigin = ValueBox<CollectionFocalPoint?>(nil)
    @GestureState private var dragging = false

    private var isCentred: Bool {
        slot.placement.focalPoint?.isCentre ?? true
    }

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .overlay {
                if showHighlight {
                    Rectangle()
                        .strokeBorder(LuttyTheme.canvas.opacity(0.75), lineWidth: 3)
                        .overlay {
                            Rectangle()
                                .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                        }
                        .accessibilityHidden(true)
                }
            }
            .onTapGesture(count: 2) {
                if fills {
                    collections.selectProofPage(placementID: slot.placement.id)
                    collections.resetFocalPoint(for: slot.placement.id)
                } else if selectable {
                    collections.selectProofPage(placementID: slot.placement.id)
                }
            }
            .onTapGesture {
                if selectable {
                    collections.selectProofPage(placementID: slot.placement.id)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .updating($dragging) { _, active, _ in
                        active = true
                    }
                    .onChanged { value in
                        guard fills else { return }
                        if dragOrigin.value == nil {
                            if collections.currentPlacementID != slot.placement.id {
                                collections.selectProofPage(placementID: slot.placement.id)
                            }
                            dragOrigin.value = slot.placement.focalPoint ?? .centre
                        }
                        guard let origin = dragOrigin.value else { return }
                        let dx = Double(value.translation.width / max(40, slotSize.width))
                        let dy = Double(value.translation.height / max(40, slotSize.height))
                        let next = CollectionFocalPoint(x: origin.x - dx, y: origin.y - dy)
                        collections.setFocalPoint(next, for: slot.placement.id, live: true)
                    }
                    .onEnded { _ in
                        guard fills else { return }
                        dragOrigin.value = nil
                        collections.commitPendingGesture()
                    },
                including: fills ? .all : .subviews
            )
            // Also commits if the system cancels the drag mid-gesture.
            .onChange(of: dragging) { _, active in
                if !active, dragOrigin.value != nil {
                    dragOrigin.value = nil
                    collections.commitPendingGesture()
                }
            }
            .luttyContextMenu(isEnabled: fills) {
                let menu = LuttyNativeMenu.menu(title: slot.source.name)
                LuttyNativeMenu.addItem(
                    to: menu,
                    title: "Centre",
                    symbol: "arrow.counterclockwise",
                    enabled: !isCentred,
                    toolTip: isCentred ? "Already centred." : "Resets this picture’s focal point to the centre."
                ) {
                    collections.resetFocalPoint(for: slot.placement.id)
                }
                return menu
            }
            .accessibilityElement()
            .accessibilityLabel(spokenLabel)
            .accessibilityAddTraits(isSelected ? [.isImage, .isSelected] : [.isImage])
            .accessibilityActions {
                if selectable {
                    Button("Select Picture \(slot.position)") {
                        collections.selectProofPage(placementID: slot.placement.id)
                    }
                }
                if fills {
                    Button("Centre") {
                        collections.resetFocalPoint(for: slot.placement.id)
                    }
                    Button("Move Focal Point Left") {
                        collections.nudgeFocalPoint(for: slot.placement.id, dx: -0.1, dy: 0)
                    }
                    Button("Move Focal Point Right") {
                        collections.nudgeFocalPoint(for: slot.placement.id, dx: 0.1, dy: 0)
                    }
                    Button("Move Focal Point Up") {
                        collections.nudgeFocalPoint(for: slot.placement.id, dx: 0, dy: -0.1)
                    }
                    Button("Move Focal Point Down") {
                        collections.nudgeFocalPoint(for: slot.placement.id, dx: 0, dy: 0.1)
                    }
                }
            }
            .accessibilityIdentifier("lutty.collections.proof.slot.\(slot.position)")
    }

    private var spokenLabel: String {
        if isLoading {
            return "Loading page \(pageNumber), picture \(slot.position), \(slot.source.name)"
        }
        var parts = ["Page \(pageNumber)", "Picture \(slot.position)", slot.source.name]
        if let frame = slot.placement.frame {
            parts.append(FrameSearch.timecode(frame.seconds))
        }
        if let resolution {
            if resolution < CollectionProofOptions.lowResolutionPPI {
                parts.append("Low resolution, \(resolution) pixels per inch")
            } else {
                parts.append("\(resolution) pixels per inch")
            }
        }
        if fills, let focal = slot.placement.focalPoint, !focal.isCentre {
            parts.append("Focal point \(Int((focal.x * 100).rounded()))% horizontal, \(Int((focal.y * 100).rounded()))% vertical")
        }
        return parts.joined(separator: ", ")
    }
}
