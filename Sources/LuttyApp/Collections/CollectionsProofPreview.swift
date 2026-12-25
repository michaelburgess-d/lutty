import CoreGraphics
import Foundation
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttyFoundation
import LuttySemantic

/// Hashable snapshot of `FrameCredit` for proof preview caching.
struct CollectionsProofCreditKey: Hashable, Sendable {
    let title: String
    let creditFont: String?
    let subtitleFont: String?
    let scaleBits: UInt64
    let subtitleOffsetBits: UInt64
    let sidecar: URL?
    let track: Int?
    let sidecarRevision: UnifyFileFingerprint?

    init(_ credit: FrameCredit) {
        title = credit.title
        creditFont = credit.creditFont
        subtitleFont = credit.subtitleFont
        scaleBits = credit.scale.bitPattern
        subtitleOffsetBits = credit.subtitleOffset.bitPattern
        sidecar = credit.sidecar
        track = credit.track
        sidecarRevision = credit.sidecarRevision
    }
}

/// Identifies one exact rendered proof page; any change to the picture, its order, looks, edits,
/// credits or page layout produces a different key so stale previews are never shown.
struct CollectionsProofPageKey: Hashable, Sendable {
    let collectionID: UUID
    let placementID: UUID
    let position: Int
    let path: String
    let revision: CollectionRevision
    let frame: CollectionFrame?
    let showsEdits: Bool
    let sourceLook: CollectionsController.LookKey?
    let collectionLook: CollectionsController.LookKey?
    let editsRevision: Int
    let credit: CollectionsProofCreditKey?
    let page: CollectionProofOptions.Page
    let isPortrait: Bool
    let marginBits: UInt64
    let captioned: Bool
    let credited: Bool

    /// Whether `other` is this picture on a page of the same shape.
    func showsSamePicture(as other: Self) -> Bool {
        collectionID == other.collectionID && placementID == other.placementID && path == other.path
            && revision == other.revision && frame == other.frame && page == other.page && isPortrait == other.isPortrait
    }
}

struct CollectionsProofPageItem: Identifiable, Equatable {
    /// 1-based page number in the saved PDF.
    let pageNumber: Int
    /// 1-based position in `collection.placements` (matches captions and the CLI).
    let collectionPosition: Int
    let placement: CollectionPlacement
    let source: CollectionSource

    var id: UUID { placement.id }
}

struct CollectionsProofOmittedItem: Identifiable, Equatable {
    let collectionPosition: Int
    let placementID: UUID
    let sourceName: String
    let reason: String

    var id: UUID { placementID }
}

struct CollectionsProofPlan: Equatable {
    let pages: [CollectionsProofPageItem]
    let omitted: [CollectionsProofOmittedItem]
}

/// Single page or facing-page spread indices into `CollectionsProofPlan.pages`.
/// In facing view, page 1 sits alone on the right, followed by pairs, and an even final page sits alone on the left.
struct CollectionsProofSpread: Equatable {
    let left: Int?
    let right: Int?

    var pageIndices: [Int] {
        [left, right].compactMap { $0 }
    }

    static func count(for pageCount: Int, facing: Bool) -> Int {
        guard pageCount > 0 else { return 0 }
        return facing ? 1 + (pageCount / 2) : pageCount
    }

    static func spread(at index: Int, pageCount: Int, facing: Bool) -> CollectionsProofSpread? {
        let total = count(for: pageCount, facing: facing)
        guard index >= 0, index < total else { return nil }
        if !facing {
            return CollectionsProofSpread(left: nil, right: index)
        }
        if index == 0 {
            return CollectionsProofSpread(left: nil, right: 0)
        }
        let left = 2 * index - 1
        let right = 2 * index < pageCount ? 2 * index : nil
        return CollectionsProofSpread(left: left, right: right)
    }

    static func index(containingPage pageIndex: Int, pageCount: Int, facing: Bool) -> Int {
        guard pageCount > 0 else { return 0 }
        let clamped = min(max(0, pageIndex), pageCount - 1)
        return facing ? (clamped + 1) / 2 : clamped
    }

    func label(totalPages: Int, facing: Bool) -> String {
        if !facing {
            let page = (right ?? left ?? 0) + 1
            return "Page \(page) of \(totalPages)"
        }
        if let left, let right {
            return "Pages \(left + 1)–\(right + 1) of \(totalPages)"
        }
        let single = (left ?? right ?? 0) + 1
        return "Page \(single) of \(totalPages)"
    }
}

enum CollectionsProofPageDisplayState {
    /// `last` is the same picture before a change to its look or page, to keep up meanwhile.
    case loading(last: CollectionProofPreviewPage?)
    case ready(CollectionProofPreviewPage)
    case failed(String)
}

@MainActor
extension CollectionsController {
    private static let proofCacheLimit = 8
    private static let proofResolutionLimit = 500
    private static let proofPreviewLongEdge = 2048

    var activeCollectionHasCredits: Bool {
        guard let collection = activeCollection else { return false }
        return collection.sources.contains { source in
            guard let credit = source.credit else { return false }
            return credit.hasSubtitles || !credit.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    func handleOutputChanged() {
        if output == .proof {
            if !activePlacements.isEmpty {
                setViewMode(.proof)
            }
        } else {
            cancelProofTasks()
            if viewMode == .proof {
                setViewMode(.grid)
            }
        }
    }

    func handleProofOptionsChanged() {
        guard output == .proof else { return }
        if !activePlacements.isEmpty, viewMode != .proof {
            setViewMode(.proof)
        } else if viewMode == .proof {
            refreshProofPreview()
        }
    }

    /// Mirrors `CollectionDelivery.proof` page planning: ready pictures become pages in order,
    /// while missing, changed or known unrenderable pictures are listed as omitted.
    func proofPlan(for collection: MediaCollection) -> CollectionsProofPlan {
        var pages: [CollectionsProofPageItem] = []
        var omitted: [CollectionsProofOmittedItem] = []
        for (index, placement) in collection.placements.enumerated() {
            guard let source = collection.source(of: placement) else { continue }
            let position = index + 1
            let fileState = state(for: placement)
            if fileState != .ready {
                let reason = fileState == .missing ? "Missing" : "File changed"
                omitted.append(CollectionsProofOmittedItem(
                    collectionPosition: position,
                    placementID: placement.id,
                    sourceName: source.name,
                    reason: reason
                ))
                continue
            }
            if let error = renderError(for: placement) {
                omitted.append(CollectionsProofOmittedItem(
                    collectionPosition: position,
                    placementID: placement.id,
                    sourceName: source.name,
                    reason: error
                ))
                continue
            }
            pages.append(CollectionsProofPageItem(
                pageNumber: pages.count + 1,
                collectionPosition: position,
                placement: placement,
                source: source
            ))
        }
        return CollectionsProofPlan(pages: pages, omitted: omitted)
    }

    func proofCurrentPageIndex(in plan: CollectionsProofPlan) -> Int {
        guard !plan.pages.isEmpty else { return 0 }
        guard let currentID = currentPlacementID else { return 0 }
        if let index = plan.pages.firstIndex(where: { $0.id == currentID }) { return index }
        // A picture without a page gives way to the next one that has one.
        guard let place = activePlacements.firstIndex(where: { $0.id == currentID }) else { return 0 }
        return plan.pages.firstIndex { $0.collectionPosition > place + 1 } ?? plan.pages.count - 1
    }

    func proofCurrentSpread(
        in plan: CollectionsProofPlan
    ) -> (spreadIndex: Int, spreadCount: Int, spread: CollectionsProofSpread)? {
        guard !plan.pages.isEmpty else { return nil }
        let pageIndex = proofCurrentPageIndex(in: plan)
        let spreadIndex = CollectionsProofSpread.index(
            containingPage: pageIndex,
            pageCount: plan.pages.count,
            facing: proofFacingPages
        )
        let spreadCount = CollectionsProofSpread.count(for: plan.pages.count, facing: proofFacingPages)
        guard let spread = CollectionsProofSpread.spread(
            at: spreadIndex,
            pageCount: plan.pages.count,
            facing: proofFacingPages
        ) else { return nil }
        return (spreadIndex, spreadCount, spread)
    }

    func selectProofPage(placementID: UUID) {
        guard activePlacements.contains(where: { $0.id == placementID }) else { return }
        selectedPlacementIDs = [placementID]
        currentPlacementID = placementID
        selectionAnchorID = placementID
        steppedOrigins = [:]
        refreshProofPreview()
        workspace?.scheduleProjectSidecarSave(marksChange: false)
    }

    func selectProofPage(at index: Int, in plan: CollectionsProofPlan) {
        guard plan.pages.indices.contains(index) else { return }
        let target = plan.pages[index]
        selectProofPage(placementID: target.id)
        if let spread = proofCurrentSpread(in: plan) {
            luttyAnnounce(spread.spread.label(totalPages: plan.pages.count, facing: proofFacingPages),
                          group: "collections.proofPage")
        }
    }

    func stepProofSpread(by delta: Int) {
        guard let collection = activeCollection else { return }
        let plan = proofPlan(for: collection)
        guard let current = proofCurrentSpread(in: plan) else { return }
        let targetSpread = min(max(0, current.spreadIndex + delta), current.spreadCount - 1)
        guard targetSpread != current.spreadIndex,
              let spread = CollectionsProofSpread.spread(
                  at: targetSpread,
                  pageCount: plan.pages.count,
                  facing: proofFacingPages
              ),
              let targetPage = spread.left ?? spread.right else { return }
        selectProofPage(at: targetPage, in: plan)
    }

    func proofPageKey(for item: CollectionsProofPageItem, in collection: MediaCollection) -> CollectionsProofPageKey {
        let looks = collection.looks(for: item.placement)
        return CollectionsProofPageKey(
            collectionID: collection.id,
            placementID: item.placement.id,
            position: item.collectionPosition,
            path: item.source.path,
            revision: item.source.revision,
            frame: item.placement.frame,
            showsEdits: item.placement.showsEdits,
            sourceLook: looks.source.map(LookKey.init),
            collectionLook: looks.collection.map(LookKey.init),
            editsRevision: item.placement.showsEdits ? editsRevision : 0,
            credit: proof.credited ? item.source.credit.map(CollectionsProofCreditKey.init) : nil,
            page: proof.page,
            isPortrait: proof.isPortrait,
            marginBits: proof.margin.bitPattern,
            captioned: proof.captioned,
            credited: proof.credited
        )
    }

    func proofPageDisplayState(
        for item: CollectionsProofPageItem,
        in collection: MediaCollection
    ) -> CollectionsProofPageDisplayState {
        let key = proofPageKey(for: item, in: collection)
        if let rendered = proofPageCache[key] {
            return .ready(rendered)
        }
        if let error = proofPageErrors[key] {
            return .failed(error)
        }
        return .loading(last: shownProofPages[item.id].flatMap { $0.key.showsSamePicture(as: key) ? $0.page : nil })
    }

    /// A page that can't be made with its credit. The PDF can't be saved until it can.
    var blockedProofPage: (item: CollectionsProofPageItem, reason: String)? {
        guard output == .proof, proof.credited, !proofPageErrors.isEmpty, let collection = activeCollection else { return nil }
        for item in proofPlan(for: collection).pages {
            if let reason = proofPageError(for: item, in: collection) { return (item, reason) }
        }
        return nil
    }

    /// The keys act on the page that shows, never on a picture out of sight.
    private func selectShownProofPage(in plan: CollectionsProofPlan) {
        let shown = plan.pages.isEmpty ? nil : plan.pages[proofCurrentPageIndex(in: plan)].id
        guard currentPlacementID != shown || selectedPlacementIDs != Set([shown].compactMap(\.self)) else { return }
        selectedPlacementIDs = Set([shown].compactMap(\.self))
        currentPlacementID = shown
        selectionAnchorID = shown
    }

    func proofPageResolution(for item: CollectionsProofPageItem, in collection: MediaCollection) -> Int? {
        let key = proofPageKey(for: item, in: collection)
        return proofPageCache[key]?.resolution ?? proofPageResolutions[key]
    }

    func proofPageError(for item: CollectionsProofPageItem, in collection: MediaCollection) -> String? {
        proofPageErrors[proofPageKey(for: item, in: collection)]
    }

    func proofIssueSummary(
        for plan: CollectionsProofPlan,
        in collection: MediaCollection
    ) -> (lowResolution: [CollectionsProofPageItem], failed: [CollectionsProofPageItem]) {
        var lowResolution: [CollectionsProofPageItem] = []
        var failed: [CollectionsProofPageItem] = []
        for item in plan.pages {
            if proofPageError(for: item, in: collection) != nil {
                failed.append(item)
            } else if let ppi = proofPageResolution(for: item, in: collection),
                      ppi < CollectionProofOptions.lowResolutionPPI {
                lowResolution.append(item)
            }
        }
        return (lowResolution, failed)
    }

    func retryProofPage(for item: CollectionsProofPageItem) {
        guard let collection = activeCollection else { return }
        let key = proofPageKey(for: item, in: collection)
        proofPageErrors[key] = nil
        dropRenderer()
        refreshProofPreview()
    }

    func refreshProofPreview() {
        guard workspace?.collectionsActive == true,
              viewMode == .proof,
              let collection = activeCollection else {
            cancelProofTasks()
            return
        }
        let plan = proofPlan(for: collection)
        selectShownProofPage(in: plan)
        guard let current = proofCurrentSpread(in: plan) else {
            cancelProofTasks()
            return
        }
        let visibleItems = current.spread.pageIndices.compactMap { index -> CollectionsProofPageItem? in
            plan.pages.indices.contains(index) ? plan.pages[index] : nil
        }
        var desiredKeys: Set<CollectionsProofPageKey> = []
        var visibleEntries: [(CollectionsProofPageItem, CollectionsProofPageKey)] = []
        for item in visibleItems {
            let key = proofPageKey(for: item, in: collection)
            desiredKeys.insert(key)
            visibleEntries.append((item, key))
        }
        for (key, task) in proofTasks where !desiredKeys.contains(key) {
            task.cancel()
            proofTasks.removeValue(forKey: key)
        }
        shownProofPages = shownProofPages.filter { id, _ in visibleItems.contains { $0.id == id } }
        for (item, key) in visibleEntries {
            if let page = proofPageCache[key] { shownProofPages[item.id] = (key, page) }
            if proofPageCache[key] != nil || proofPageErrors[key] != nil || proofTasks[key] != nil {
                continue
            }
            startProofPageTask(for: item, key: key, in: collection)
        }
    }

    private func startProofPageTask(
        for item: CollectionsProofPageItem,
        key: CollectionsProofPageKey,
        in collection: MediaCollection
    ) {
        let currentRenderer = renderer
        let options = proof
        let project = projectGeneration
        let collectionID = collection.id
        let placement = item.placement
        let position = item.collectionPosition
        let failureKey = thumbKey(for: placement, in: collection)
        let longEdge = Self.proofPreviewLongEdge

        // Detached so rendering runs off the main thread; cancelling the stored handle propagates directly.
        proofTasks[key] = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let rendered = try await CollectionDelivery.proofPreview(
                    placement,
                    at: position,
                    in: collection,
                    using: currentRenderer,
                    options: options,
                    longEdge: longEdge
                )
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, let self,
                          self.projectGeneration == project,
                          self.activeCollection?.id == collectionID else { return }
                    self.proofTasks[key] = nil
                    self.storeProofPage(rendered, for: key)
                    self.shownProofPages[placement.id] = (key, rendered)
                    self.proofPageErrors[key] = nil
                    self.proofRevision &+= 1
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, let self,
                          self.projectGeneration == project,
                          self.activeCollection?.id == collectionID else { return }
                    self.proofTasks[key] = nil
                    if !FailureText.isCancellation(error) {
                        let reason = FailureText.plainReason(for: error)
                        self.recheckSource(of: placement)
                        if !options.credited, let failureKey {
                            // The picture itself can't be drawn, so it is left out of the pages and the PDF alike.
                            self.renderFailures[placement.id] = RenderFailure(key: failureKey, reason: reason)
                            self.refreshProofPreview()
                        } else {
                            self.proofPageErrors[key] = reason
                        }
                    }
                    self.proofRevision &+= 1
                }
            }
        }
    }

    private func storeProofPage(_ page: CollectionProofPreviewPage, for key: CollectionsProofPageKey) {
        proofPageCache[key] = page
        proofPageOrder.removeAll { $0 == key }
        proofPageOrder.append(key)
        while proofPageOrder.count > Self.proofCacheLimit {
            let oldest = proofPageOrder.removeFirst()
            proofPageCache.removeValue(forKey: oldest)
        }
        if proofPageResolutions.count >= Self.proofResolutionLimit {
            proofPageResolutions.removeAll(keepingCapacity: true)
        }
        proofPageResolutions[key] = page.resolution
    }

    func cancelProofTasks() {
        for task in proofTasks.values { task.cancel() }
        proofTasks = [:]
    }

    func clearProofCache() {
        cancelProofTasks()
        proofPageCache = [:]
        shownProofPages = [:]
        proofPageOrder = []
        proofPageResolutions = [:]
        proofPageErrors = [:]
        proofRevision &+= 1
    }
}
