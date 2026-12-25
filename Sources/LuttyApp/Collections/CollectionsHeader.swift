import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI

/// Pinned above the Collections inspector scroll container by `WorkspaceInspectorHost`:
/// Export Collection CTA, blocked-pictures shortcut link, and the collection switcher menu.
@MainActor
struct CollectionsPrimaryActionHeader: View {
    @ObservedObject var collections: CollectionsController

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.rowSpacing) {
            PrimaryActionHeader(
                title: collections.primaryExportTitle,
                systemImage: "square.and.arrow.up",
                shortcut: .exportCollection,
                consequence: collections.activeCollection == nil ? "" : collections.exportConsequence,
                blockedReason: blockedReason,
                identifier: "lutty.collections.export",
                running: running
            ) {
                collections.startExport()
            }
            .banner { exportBanner }

            if collections.exportableCount > 0, !collections.blockedPlacementIDs.isEmpty {
                let count = collections.blockedPlacementIDs.count
                Button {
                    collections.selectBlockedPictures()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.captionFont)
                            .foregroundStyle(LuttyTheme.warning)
                            .accessibilityHidden(true)
                        Text(count == 1 ? "1 can’t be exported" : "\(count) can’t be exported")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.warning)
                    }
                }
                .buttonStyle(.plain)
                .optionTooltip(
                    count == 1 ? "Show the Picture" : "Show the Next One",
                    detail: "Selects a picture whose file is missing or changed, or that can’t be shown, so you can fix it."
                )
                .accessibilityIdentifier("lutty.collections.blockedLink")
            }

            collectionSwitcher
        }
    }

    private var collectionSwitcher: some View {
        let active = collections.activeCollection
        let title: String = if let active {
            "\(active.name) · \(active.placements.count)"
        } else {
            "No Collection"
        }
        return LuttyTitleMenu(
            title,
            systemImage: "square.stack",
            fillsWidth: true,
            detail: "Switch between collections in this project, or create, rename, duplicate or delete one.",
            accessibilityLabel: "Collection, \(title)"
        ) {
            if !collections.collections.isEmpty {
                ForEach(collections.collections) { item in
                    Button {
                        collections.selectCollection(item.id)
                    } label: {
                        if item.id == active?.id {
                            Label("\(item.name) (\(item.placements.count))", systemImage: "checkmark")
                        } else {
                            Text("\(item.name) (\(item.placements.count))")
                        }
                    }
                }
                Divider()
            }
            Button("New Collection…", systemImage: "plus") {
                collections.promptNewCollection()
            }
            if active != nil {
                Button("Rename…", systemImage: "pencil") {
                    collections.promptRenameActiveCollection()
                }
                Button("Duplicate", systemImage: "plus.square.on.square") {
                    collections.duplicateActiveCollection()
                }
                Divider()
                Button("Delete Collection", systemImage: "trash", role: .destructive) {
                    collections.deleteActiveCollection()
                }
            }
        }
        .accessibilityIdentifier("lutty.collections.switcher")
    }

    private var running: PrimaryActionHeader.Running? {
        guard collections.exporting else { return nil }
        let done = collections.exportedCount
        let total = collections.exportTotal
        return .init(
            title: done == 0 ? "Getting ready" : "Saving \(done) of \(total)",
            fraction: done > 0 && total > 0 ? Double(done) / Double(total) : nil,
            cancelDetail: "Stops this export. No files are kept from it.",
            cancel: collections.cancelExport
        )
    }

    private var blockedReason: PrimaryActionHeader.BlockedReason? {
        if collections.canExport { return nil }
        guard let collection = collections.activeCollection else {
            return .init(message: "Create a collection first")
        }
        if collection.placements.isEmpty {
            return .init(message: "Add pictures to export") {
                collections.goToMediaToAdd()
            }
        }
        if let blocked = collections.blockedProofPage {
            return .init(message: "Page \(blocked.page.pageNumber) can’t be made: \(blocked.reason)") {
                collections.setViewMode(.proof)
                if let firstID = blocked.page.slots.first?.placement.id {
                    collections.selectProofPage(placementID: firstID)
                }
            }
        }
        return .init(message: "Fix the pictures marked in the grid to export") {
            collections.selectBlockedPictures()
        }
    }

    @ViewBuilder
    private var exportBanner: some View {
        if let error = collections.exportError {
            LuttyBanner(
                severity: .error,
                title: "The collection wasn’t exported",
                message: error,
                actionTitle: "Choose Another Folder…",
                action: { collections.chooseDestinationDirectoryPanel() },
                dismissal: .dismiss { collections.clearExportError() }
            )
        } else if let completion = collections.lastExportCompletion {
            let noun = completion.pictureCount == 1 ? "picture" : "pictures"
            let omittedNote = completion.omittedCount > 0
                ? " · \(completion.omittedCount) skipped"
                : ""
            let lowNote = lowResolutionNote(for: completion)
            LuttyBanner(
                title: completion.proof == nil ? "Exported \(completion.pictureCount) \(noun)" : "Saved a \(completion.pictureCount)-page proof",
                message: "In “\(completion.directory.lastPathComponent)”\(omittedNote).\(lowNote)",
                systemImage: "checkmark.circle",
                actionTitle: "Show in Finder",
                action: { collections.revealLastExportInFinder() },
                dismissal: .dismiss { collections.clearLastExportCompletion() }
            )
        }
    }

    private func lowResolutionNote(for completion: CollectionsController.ExportCompletion) -> String {
        let pages = completion.lowResolutionPages
        guard !pages.isEmpty else { return "" }
        let details = completion.lowResolutionPictures
        let grouped = Dictionary(grouping: details, by: \.page)
        let showPictures = details.count > pages.count
            || details.contains { $0.picture != $0.page }
        if !showPictures {
            return pages.count == 1
                ? " Page \(pages[0]) may look soft in print."
                : " \(pages.count) pages may look soft in print: \(pages.prefix(8).map(String.init).joined(separator: ", "))\(pages.count > 8 ? "…" : "")."
        }
        let entries = pages.prefix(6).map { pageNum -> String in
            let pics = (grouped[pageNum] ?? []).map(\.picture)
            if pics.count == 1 {
                return "page \(pageNum) (picture \(pics[0]))"
            }
            let picList = pics.prefix(4).map(String.init).joined(separator: ", ") + (pics.count > 4 ? "…" : "")
            return "page \(pageNum) (pictures \(picList))"
        }
        let suffix = pages.count > 6 ? "…" : ""
        return " Low resolution: \(entries.joined(separator: ", "))\(suffix)."
    }
}
