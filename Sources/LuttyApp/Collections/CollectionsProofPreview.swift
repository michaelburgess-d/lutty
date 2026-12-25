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

/// Hashable snapshot of one picture slot on a proof page.
struct CollectionsProofSlotKey: Hashable, Sendable {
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
    let focalXBits: UInt64?
    let focalYBits: UInt64?

    func showsSamePicture(as other: Self) -> Bool {
        placementID == other.placementID
            && path == other.path
            && revision == other.revision
            && frame == other.frame
    }
}

/// Identifies one exact rendered proof page; any change to a picture, its order, looks, edits,
/// credits, focal point or page layout produces a different key so stale previews are never shown.
struct CollectionsProofPageKey: Hashable, Sendable {
    let collectionID: UUID
    let pageNumber: Int
    let slots: [CollectionsProofSlotKey]
    let page: CollectionProofOptions.Page
    let isPortrait: Bool
    let layout: CollectionPageLayout
    let fills: Bool
    let marginBits: UInt64
    let captioned: Bool
    let credited: Bool

    /// Whether `other` shows the same pictures on a page of the same shape, so the last render can
    /// stay visible while the next one draws (for example while dragging Margin or a focal point).
    func showsSamePage(as other: Self) -> Bool {
        collectionID == other.collectionID
            && page == other.page
            && isPortrait == other.isPortrait
            && layout == other.layout
            && slots.count == other.slots.count
            && zip(slots, other.slots).allSatisfy { $0.showsSamePicture(as: $1) }
    }
}

struct CollectionsProofOmittedItem: Identifiable, Equatable {
    let collectionPosition: Int
    let placementID: UUID
    let sourceName: String
    let reason: String

    var id: UUID { placementID }
}

struct CollectionsProofPlan: Equatable {
    let layout: CollectionProofPageLayout
    let pages: [CollectionProofPage]
    let omitted: [CollectionsProofOmittedItem]
}

struct CollectionsProofLowResPage: Identifiable, Equatable {
    let page: CollectionProofPage
    let slots: [CollectionProofPreviewPage.SlotResolution]

    var id: Int { page.pageNumber }
}

struct CollectionsProofIssueSummary: Equatable {
    let lowResolution: [CollectionsProofLowResPage]
    let failed: [CollectionProofPage]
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
    /// `last` is the same page before a change to its look, margin or focal point, kept up meanwhile.
    case loading(last: CollectionProofPreviewPage?)
    case ready(CollectionProofPreviewPage)
    case failed(String)

    /// What the outlines and clicks over the pictures need. A page that can’t be made has none.
    var overlay: (rendered: CollectionProofPreviewPage?, isLoading: Bool)? {
        switch self {
        case .ready(let page): (page, false)
        case .loading(let last): (last, true)
        case .failed: nil
        }
    }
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

    /// Uses the same `CollectionProofPageLayout` as `CollectionDelivery.proof`: ready pictures
    /// flow into pages and slots without gaps, while missing, changed or failed pictures are omitted.
    func proofPlan(for collection: MediaCollection) -> CollectionsProofPlan {
        var readyPictures: [CollectionProofPicture] = []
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
            readyPictures.append(CollectionProofPicture(
                position: position,
                placement: placement,
                source: source
            ))
        }
        let layout = CollectionProofPageLayout(proof)
        let pages = layout.pages(for: readyPictures)
        return CollectionsProofPlan(layout: layout, pages: pages, omitted: omitted)
    }

    func proofCurrentPageIndex(in plan: CollectionsProofPlan) -> Int {
        guard !plan.pages.isEmpty else { return 0 }
        guard let currentID = currentPlacementID else { return 0 }
        if let index = plan.pages.firstIndex(where: { page in
            page.slots.contains { $0.placement.id == currentID }
        }) {
            return index
        }
        // A picture without a page gives way to the next one that has one.
        guard let place = activePlacements.firstIndex(where: { $0.id == currentID }) else { return 0 }
        return plan.pages.firstIndex { page in
            page.slots.contains { $0.position > place + 1 }
        } ?? (plan.pages.count - 1)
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

    /// The picture that stopped the page from being made, or its first one.
    func pictureToSelect(on page: CollectionProofPage) -> UUID? {
        let failed = activeCollection.flatMap { proofPageFailedPictures[proofPageKey(for: page, in: $0)] }
        return failed ?? page.slots.first?.placement.id
    }

    func selectProofPage(at index: Int, in plan: CollectionsProofPlan) {
        guard plan.pages.indices.contains(index), let id = pictureToSelect(on: plan.pages[index]) else { return }
        selectProofPage(placementID: id)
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

    /// Moves picture-by-picture through pair and contact-sheet layouts, turning pages when needed.
    func stepProofPicture(_ direction: Direction) {
        guard let collection = activeCollection else { return }
        let plan = proofPlan(for: collection)
        let entries: [(page: CollectionProofPage, slot: CollectionProofSlot)] = plan.pages.flatMap { page in
            page.slots.map { (page: page, slot: $0) }
        }
        guard !entries.isEmpty else { return }
        let currentIndex = currentPlacementID.flatMap { id in
            entries.firstIndex { $0.slot.placement.id == id }
        } ?? 0
        let cols = max(1, plan.layout.columns)
        let delta: Int = switch direction {
        case .left: -1
        case .right: 1
        case .up: -cols
        case .down: cols
        }
        let targetIndex = min(entries.count - 1, max(0, currentIndex + delta))
        guard targetIndex != currentIndex else { return }
        let previousPage = entries[currentIndex].page.pageNumber
        let target = entries[targetIndex]
        selectProofPage(placementID: target.slot.placement.id)
        if target.page.pageNumber != previousPage {
            luttyAnnounce(
                "Picture \(target.slot.position), Page \(target.page.pageNumber) of \(plan.pages.count)",
                group: "collections.proofPage"
            )
        } else {
            luttyAnnounce(
                "Picture \(target.slot.position), \(target.slot.source.name)",
                group: "collections.proofPage"
            )
        }
    }

    func proofPageKey(for page: CollectionProofPage, in collection: MediaCollection) -> CollectionsProofPageKey {
        let slotKeys = page.slots.map { slot -> CollectionsProofSlotKey in
            let looks = collection.looks(for: slot.placement)
            let focal = proof.fills ? slot.placement.focalPoint : nil
            return CollectionsProofSlotKey(
                placementID: slot.placement.id,
                position: slot.position,
                path: slot.source.path,
                revision: slot.source.revision,
                frame: slot.placement.frame,
                showsEdits: slot.placement.showsEdits,
                sourceLook: looks.source.map(LookKey.init),
                collectionLook: looks.collection.map(LookKey.init),
                editsRevision: slot.placement.showsEdits ? editsRevision : 0,
                credit: proof.credited ? slot.source.credit.map(CollectionsProofCreditKey.init) : nil,
                focalXBits: focal?.x.bitPattern,
                focalYBits: focal?.y.bitPattern
            )
        }
        return CollectionsProofPageKey(
            collectionID: collection.id,
            pageNumber: page.pageNumber,
            slots: slotKeys,
            page: proof.page,
            isPortrait: proof.isPortrait,
            layout: proof.layout,
            fills: proof.fills,
            marginBits: proof.margin.bitPattern,
            captioned: proof.captioned,
            credited: proof.credited
        )
    }

    func proofPageDisplayState(
        for page: CollectionProofPage,
        in collection: MediaCollection
    ) -> CollectionsProofPageDisplayState {
        let key = proofPageKey(for: page, in: collection)
        if let rendered = proofPageCache[key] {
            return .ready(rendered)
        }
        if let error = proofPageErrors[key] {
            return .failed(error)
        }
        let slotIDs = page.slots.map(\.placement.id)
        return .loading(last: shownProofPages[slotIDs].flatMap { $0.key.showsSamePage(as: key) ? $0.page : nil })
    }

    /// A page that can't be made with its credit. The PDF can't be saved until it can.
    var blockedProofPage: (page: CollectionProofPage, reason: String)? {
        guard output == .proof, proof.credited, !proofPageErrors.isEmpty, let collection = activeCollection else { return nil }
        for page in proofPlan(for: collection).pages {
            if let reason = proofPageError(for: page, in: collection) { return (page, reason) }
        }
        return nil
    }

    /// Keeps selection on a picture that actually appears in the proof, never on one out of sight.
    private func selectShownProofPage(in plan: CollectionsProofPlan) {
        let shown: UUID?
        if let currentID = currentPlacementID,
           plan.pages.contains(where: { page in page.slots.contains { $0.placement.id == currentID } }) {
            shown = currentID
        } else if !plan.pages.isEmpty {
            shown = plan.pages[proofCurrentPageIndex(in: plan)].slots.first?.placement.id
        } else {
            shown = nil
        }
        let desiredSelection = Set([shown].compactMap(\.self))
        guard currentPlacementID != shown || selectedPlacementIDs != desiredSelection else { return }
        selectedPlacementIDs = desiredSelection
        currentPlacementID = shown
        selectionAnchorID = shown
    }

    func proofPageSlotResolutions(
        for page: CollectionProofPage,
        in collection: MediaCollection
    ) -> [CollectionProofPreviewPage.SlotResolution]? {
        let key = proofPageKey(for: page, in: collection)
        return proofPageCache[key]?.slotResolutions ?? proofPageResolutions[key]
    }

    func proofPageError(for page: CollectionProofPage, in collection: MediaCollection) -> String? {
        proofPageErrors[proofPageKey(for: page, in: collection)]
    }

    func proofIssueSummary(
        for plan: CollectionsProofPlan,
        in collection: MediaCollection
    ) -> CollectionsProofIssueSummary {
        var lowResolution: [CollectionsProofLowResPage] = []
        var failed: [CollectionProofPage] = []
        for page in plan.pages {
            if proofPageError(for: page, in: collection) != nil {
                failed.append(page)
            } else if let resolutions = proofPageSlotResolutions(for: page, in: collection) {
                let lowSlots = resolutions.filter(\.isLowResolution)
                if !lowSlots.isEmpty {
                    lowResolution.append(CollectionsProofLowResPage(page: page, slots: lowSlots))
                }
            }
        }
        return CollectionsProofIssueSummary(lowResolution: lowResolution, failed: failed)
    }

    func retryProofPage(for page: CollectionProofPage) {
        guard let collection = activeCollection else { return }
        let key = proofPageKey(for: page, in: collection)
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
        let visiblePages = current.spread.pageIndices.compactMap { index -> CollectionProofPage? in
            plan.pages.indices.contains(index) ? plan.pages[index] : nil
        }
        var desiredKeys: Set<CollectionsProofPageKey> = []
        var visibleEntries: [(CollectionProofPage, CollectionsProofPageKey)] = []
        for page in visiblePages {
            let key = proofPageKey(for: page, in: collection)
            desiredKeys.insert(key)
            visibleEntries.append((page, key))
        }
        // Cancel renders for pages no longer on screen, but let an in-flight render of the same page
        // finish so dragging Margin or a focal point updates smoothly instead of cancelling every frame.
        for (key, task) in proofTasks where !desiredKeys.contains(key) {
            let keepsUpdatingVisiblePage = desiredKeys.contains { key.showsSamePage(as: $0) }
            if !keepsUpdatingVisiblePage {
                task.cancel()
                proofTasks.removeValue(forKey: key)
            }
        }
        let visibleSlotSets = Set(visiblePages.map { $0.slots.map(\.placement.id) })
        shownProofPages = shownProofPages.filter { visibleSlotSets.contains($0.key) }
        for (page, key) in visibleEntries {
            let slotIDs = page.slots.map(\.placement.id)
            if let cached = proofPageCache[key] { shownProofPages[slotIDs] = (key, cached) }
            if proofPageCache[key] != nil || proofPageErrors[key] != nil || proofTasks[key] != nil {
                continue
            }
            if proofTasks.keys.contains(where: { $0.showsSamePage(as: key) }) {
                continue
            }
            startProofPageTask(for: page, key: key, in: collection)
        }
    }

    private func startProofPageTask(
        for page: CollectionProofPage,
        key: CollectionsProofPageKey,
        in collection: MediaCollection
    ) {
        let currentRenderer = renderer
        let options = proof
        let project = projectGeneration
        let collectionID = collection.id
        let slotIDs = page.slots.map(\.placement.id)
        let failureKeys: [UUID: ThumbKey] = Dictionary(uniqueKeysWithValues: page.slots.compactMap { slot in
            thumbKey(for: slot.placement, in: collection).map { (slot.placement.id, $0) }
        })
        let longEdge = Self.proofPreviewLongEdge

        // Detached so rendering runs off the main thread; cancelling the stored handle propagates directly.
        proofTasks[key] = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let rendered = try await CollectionDelivery.proofPreview(
                    page,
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
                    self.shownProofPages[slotIDs] = (key, rendered)
                    self.proofPageErrors[key] = nil
                    self.proofRevision &+= 1
                    // Pick up any newer margin or focal-point value that arrived while this frame drew.
                    self.refreshProofPreview()
                }
            } catch {
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard !Task.isCancelled, let self,
                          self.projectGeneration == project,
                          self.activeCollection?.id == collectionID else { return }
                    self.proofTasks[key] = nil
                    if !FailureText.isCancellation(error) {
                        if let slotError = error as? CollectionProofSlotError {
                            let reason = FailureText.plainReason(for: slotError.underlying)
                            if let failedSlot = page.slots.first(where: { $0.placement.id == slotError.placementID }) {
                                self.recheckSource(of: failedSlot.placement)
                            }
                            if !options.credited, let failureKey = failureKeys[slotError.placementID] {
                                // The picture itself can't be drawn, so it is left out of the pages and the PDF alike.
                                self.renderFailures[slotError.placementID] = RenderFailure(key: failureKey, reason: reason)
                            } else {
                                self.proofPageErrors[key] = reason
                                self.proofPageFailedPictures[key] = slotError.placementID
                            }
                        } else {
                            let reason = FailureText.plainReason(for: error)
                            self.proofPageErrors[key] = reason
                        }
                        // The page may have been waiting to be drawn with newer options.
                        self.refreshProofPreview()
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
        proofPageResolutions[key] = page.slotResolutions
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
        proofPageFailedPictures = [:]
        proofRevision &+= 1
    }
}
