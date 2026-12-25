import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// Live preview of the PDF proof pages in `Media › Collections`, supporting single-page and
/// facing-page views with low-resolution and cannot-be-made status reporting.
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
        issues: (lowResolution: [CollectionsProofPageItem], failed: [CollectionsProofPageItem])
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
                        if let first = issues.failed.first {
                            collections.selectProofPage(placementID: first.id)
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
                    let numbers = pageNumberList(issues.lowResolution.map(\.pageNumber))
                    // A page's figure is known once it has been drawn.
                    let isComplete = plan.pages.allSatisfy { collections.proofPageResolution(for: $0, in: collection) != nil }
                    let title = "Low resolution\(isComplete ? "" : " so far"): \(issues.lowResolution.count == 1 ? "page" : "pages") \(numbers)"
                    Button {
                        if let target = nextIssuePage(from: issues.lowResolution) {
                            collections.selectProofPage(placementID: target.id)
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
                        detail: "These pages print below \(CollectionProofOptions.lowResolutionPPI) pixels per inch and may look soft. Click to jump to one."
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
                    let leftItem = spread.left.flatMap { plan.pages.indices.contains($0) ? plan.pages[$0] : nil }
                    let rightItem = spread.right.flatMap { plan.pages.indices.contains($0) ? plan.pages[$0] : nil }

                    HStack(alignment: .top, spacing: 0) {
                        if let leftItem {
                            pageSheetColumn(item: leftItem, width: sheetW, height: sheetH, selectable: true)
                        } else {
                            Color.clear
                                .frame(width: sheetW, height: sheetH + footerHeight)
                                .accessibilityHidden(true)
                        }

                        Rectangle()
                            .fill(LuttyTheme.divider)
                            .frame(width: seamWidth, height: sheetH)
                            .accessibilityHidden(true)

                        if let rightItem {
                            pageSheetColumn(item: rightItem, width: sheetW, height: sheetH, selectable: true)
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
                    pageSheetColumn(item: plan.pages[pageIndex], width: sheetW, height: sheetH, selectable: false)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func pageSheetColumn(
        item: CollectionsProofPageItem,
        width: CGFloat,
        height: CGFloat,
        selectable: Bool
    ) -> some View {
        let state = collections.proofPageDisplayState(for: item, in: collection)
        let isSelected = collections.currentPlacementID == item.id

        return VStack(spacing: 6) {
            pageSheet(item: item, state: state, width: width, height: height)
                .contentShape(Rectangle())
                .onTapGesture {
                    if selectable {
                        collections.selectProofPage(placementID: item.id)
                    }
                }
                .accessibilityActions {
                    if selectable {
                        Button("Select Page \(item.pageNumber)") { collections.selectProofPage(placementID: item.id) }
                    }
                }

            pageFooter(item: item, state: state, isSelected: isSelected && selectable)
                .frame(width: width, height: 20)
        }
    }

    private func pageSheet(
        item: CollectionsProofPageItem,
        state: CollectionsProofPageDisplayState,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        ZStack {
            switch state {
            case .ready(let rendered):
                Image(decorative: rendered.image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: width, height: height)
                    .accessibilityElement()
                    .accessibilityLabel(spokenPageLabel(item: item, state: state))
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("lutty.collections.proof.page.\(item.pageNumber)")

            case .loading(let last):
                Rectangle()
                    .fill(LuttyTheme.panel)
                    .overlay {
                        if let last {
                            Image(decorative: last.image, scale: 2).resizable().interpolation(.high)
                        }
                    }
                    .overlay(alignment: last == nil ? .center : .bottomTrailing) {
                        ProgressView()
                            .controlSize(.small)
                            .padding(last == nil ? 0 : 8)
                    }
                    .frame(width: width, height: height)
                    .accessibilityElement()
                    .accessibilityLabel("Loading page \(item.pageNumber), \(item.source.name)")
                    .accessibilityIdentifier("lutty.collections.proof.page.\(item.pageNumber)")

            case .failed(let reason):
                Rectangle()
                    .fill(LuttyTheme.panel)
                    .overlay {
                        VStack(spacing: LuttyTheme.rowSpacing) {
                            Image(systemName: "exclamationmark.triangle")
                                .font(LuttyTheme.emptyStateGlyphFont)
                                .foregroundStyle(LuttyTheme.error)
                                .accessibilityHidden(true)
                            Text("Page \(item.pageNumber) can’t be made")
                                .font(LuttyTheme.secondaryFont.weight(.semibold))
                                .foregroundStyle(LuttyTheme.primary)
                                .multilineTextAlignment(.center)
                            Text(reason)
                                .font(LuttyTheme.captionFont)
                                .foregroundStyle(LuttyTheme.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                            Button("Try Again") {
                                collections.retryProofPage(for: item)
                            }
                            .buttonStyle(LuttyButtonStyle(prominent: false, compact: true))
                            .optionTooltip("Try Again", detail: "Checks the file and tries drawing this proof page again.")
                            .accessibilityLabel("Try drawing page \(item.pageNumber) again")
                        }
                        .padding(16)
                        .frame(maxWidth: min(width - 16, 300))
                    }
                    .frame(width: width, height: height)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Page \(item.pageNumber) can’t be made, \(reason)")
                    .accessibilityIdentifier("lutty.collections.proof.page.\(item.pageNumber)")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: LuttyTheme.schematicCornerRadius)
                .strokeBorder(LuttyTheme.subtleHairline, lineWidth: 1)
        }
    }

    private func pageFooter(
        item: CollectionsProofPageItem,
        state: CollectionsProofPageDisplayState,
        isSelected: Bool
    ) -> some View {
        HStack(spacing: 6) {
            Text("Page \(item.pageNumber)")
                .font(LuttyTheme.captionFont.weight(isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(isSelected ? LuttyTheme.primary : LuttyTheme.secondary)

            Text(item.source.name)
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.muted)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            switch state {
            case .ready(let rendered):
                if rendered.isLowResolution {
                    HStack(spacing: 4) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.microFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .accessibilityHidden(true)
                        Text("Low resolution · \(rendered.resolution) ppi")
                            .font(LuttyTheme.captionFont.weight(.medium).monospacedDigit())
                            .foregroundStyle(LuttyTheme.warning)
                            .lineLimit(1)
                    }
                    .optionTooltip(
                        "Low Resolution",
                        detail: "At this page size and margin, this picture prints at \(rendered.resolution) pixels per inch (under \(CollectionProofOptions.lowResolutionPPI) ppi) and may look soft."
                    )
                } else {
                    Text("\(rendered.resolution) ppi")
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
                            ForEach(Array(plan.pages.enumerated()), id: \.element.id) { index, item in
                                pagePill(item: item, index: index, active: activeIndices.contains(index), in: plan)
                                    .id(item.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .onChange(of: collections.currentPlacementID) { _, id in
                        if let id { scroll.scrollTo(id) }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }

            LuttySegments(
                title: "Layout",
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
        item: CollectionsProofPageItem,
        index: Int,
        active: Bool,
        in plan: CollectionsProofPlan
    ) -> some View {
        let hasError = collections.proofPageError(for: item, in: collection) != nil
        let isLowRes = !hasError && (collections.proofPageResolution(for: item, in: collection)
            .map { $0 < CollectionProofOptions.lowResolutionPPI } ?? false)
        let statusText = hasError ? ", can’t be made" : (isLowRes ? ", low resolution" : "")

        return Button {
            collections.selectProofPage(at: index, in: plan)
        } label: {
            HStack(spacing: 3) {
                Text("\(item.pageNumber)")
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
        .optionTooltip(
            "Page \(item.pageNumber)",
            detail: "\(item.source.name)\(statusText)"
        )
        .accessibilityLabel("Page \(item.pageNumber)\(statusText)")
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityIdentifier("lutty.collections.proof.pill.\(item.pageNumber)")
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

    private func spokenPageLabel(item: CollectionsProofPageItem, state: CollectionsProofPageDisplayState) -> String {
        var parts = ["Page \(item.pageNumber)", item.source.name]
        if let frame = item.placement.frame {
            parts.append(FrameSearch.timecode(frame.seconds))
        }
        if case .ready(let rendered) = state {
            if rendered.isLowResolution {
                parts.append("Low resolution, \(rendered.resolution) pixels per inch")
            } else {
                parts.append("\(rendered.resolution) pixels per inch")
            }
        }
        return parts.joined(separator: ", ")
    }

    private func pageNumberList(_ numbers: [Int]) -> String {
        let shown = numbers.prefix(8).map(String.init).joined(separator: ", ")
        return numbers.count > 8 ? "\(shown)…" : shown
    }

    private func nextIssuePage(from items: [CollectionsProofPageItem]) -> CollectionsProofPageItem? {
        guard !items.isEmpty else { return nil }
        if let currentID = collections.currentPlacementID,
           let idx = items.firstIndex(where: { $0.id == currentID }) {
            return items[(idx + 1) % items.count]
        }
        return items.first
    }
}
