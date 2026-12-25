import AppKit
import LuttyCollection
import LuttyCore
import LuttyDesignSystem
import LuttySemantic
import SwiftUI
import UniformTypeIdentifiers

/// Primary canvas for `Media › Collections`: top strip, empty states, reorderable picture grid, and Large view.
@MainActor
struct CollectionsPageView: View {
    @ObservedObject var collections: CollectionsController

    var body: some View {
        VStack(spacing: 0) {
            topStrip
            LuttyDivider()
            if let collection = collections.activeCollection,
               !collection.sources.isEmpty,
               collections.viewMode == .grid {
                CollectionsSearchBar(collections: collections, collection: collection)
                LuttyDivider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LuttyTheme.canvas)
        }
        .onAppear { collections.pageAppeared() }
        .onDisappear { collections.pageDisappeared() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            collections.refreshSourceStates()
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Collections")
        .accessibilityIdentifier("lutty.collections.page")
    }

    // MARK: - Top Strip

    private var topStrip: some View {
        let canStep: Bool = {
            guard !collections.isSearchActive,
                  collections.selectedPlacementIDs.count == 1,
                  let placement = collections.currentPlacement,
                  let source = collections.activeCollection?.source(of: placement) else { return false }
            return source.kind == .film && collections.state(for: placement) == .ready
        }()
        let hasSelection = !collections.isSearchActive && !collections.selectedPlacementIDs.isEmpty
        return PreviewTopStripBar {
            HStack(spacing: PreviewTopStripMetrics.itemSpacing) {
                PreviewTopStripButton(
                    "Add From Media",
                    systemImage: "photo.badge.plus",
                    accessibilityLabel: "Add From Media"
                ) {
                    collections.goToMediaToAdd()
                }
                .disabled(collections.activeCollection == nil)
                .optionTooltip(
                    "Add From Media",
                    detail: "Go to Media to pick photos or films to add to this collection."
                )
                .accessibilityIdentifier("lutty.collections.topStrip.addFromMedia")

                if canStep {
                    PreviewTopStripDivider()
                    PreviewTopStripButton(
                        "−1 Frame",
                        systemImage: "backward.frame",
                        accessibilityLabel: "Previous Frame"
                    ) {
                        collections.stepSelectedFrame(by: -1)
                    }
                    .optionTooltip("Previous Frame", detail: "Step one frame earlier in this film.",
                                   key: .fixed(.collectionPreviousFrame))
                    .accessibilityIdentifier("lutty.collections.topStrip.prevFrame")

                    PreviewTopStripButton(
                        "+1 Frame",
                        systemImage: "forward.frame",
                        accessibilityLabel: "Next Frame"
                    ) {
                        collections.stepSelectedFrame(by: 1)
                    }
                    .optionTooltip("Next Frame", detail: "Step one frame later in this film.",
                                   key: .fixed(.collectionNextFrame))
                    .accessibilityIdentifier("lutty.collections.topStrip.nextFrame")
                }

                if hasSelection {
                    PreviewTopStripDivider()
                    PreviewTopStripButton(
                        "Remove",
                        systemImage: "trash",
                        isDestructive: true,
                        accessibilityLabel: "Remove Selected Pictures"
                    ) {
                        collections.removeSelected()
                    }
                    .optionTooltip(
                        "Remove",
                        detail: "Take the selected pictures out of this collection. Your files and edits are untouched.",
                        key: .fixed(.collectionRemove)
                    )
                    .accessibilityIdentifier("lutty.collections.topStrip.remove")
                }
            }
        } trailing: {
            if !collections.activePlacements.isEmpty, !collections.isSearchActive {
                let modes = collections.availableViewModes
                LuttySegments(
                    title: "View",
                    selection: Binding(
                        get: { collections.viewMode },
                        set: { collections.setViewMode($0) }
                    ),
                    choices: modes.map { LuttyChoice($0, $0.title) },
                    showsTitle: true,
                    symbol: { $0.symbol },
                    detail: { $0.detail }
                )
                .frame(width: modes.count > 2 ? 226 : 150)
                .accessibilityIdentifier("lutty.collections.topStrip.viewMode")
            }
        }
    }

    // MARK: - Main Area

    @ViewBuilder
    private var content: some View {
        if let collection = collections.activeCollection {
            if collection.placements.isEmpty {
                emptyCollectionState(collection)
            } else if collections.viewMode == .proof {
                CollectionsProofPreviewView(collections: collections, collection: collection)
            } else if collections.viewMode == .large {
                CollectionsLargeView(collections: collections, collection: collection)
            } else if collections.isSearchActive {
                CollectionsSearchResultsView(collections: collections, collection: collection)
            } else {
                CollectionsGridView(collections: collections, collection: collection)
            }
        } else {
            noCollectionsState
        }
    }

    private var noCollectionsState: some View {
        LuttyEmptyState(
            "Keep an ordered set of photos and film frames in this project, with shared film and collection looks.",
            title: "No Collections Yet",
            systemImage: "square.stack"
        ) {
            LuttyIconButton(
                title: "New Collection…",
                systemImage: "plus",
                detail: "Create a named collection in this project.",
                prominent: true,
                showsTitle: true
            ) {
                collections.promptNewCollection()
            }
            .accessibilityIdentifier("lutty.collections.empty.new")
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyCollectionState(_ collection: MediaCollection) -> some View {
        LuttyEmptyState(
            "Add photos from Media, or choose frames from a video in Find Frames.",
            title: "“\(collection.name)” Is Empty",
            systemImage: "photo.on.rectangle.angled"
        ) {
            LuttyIconButton(
                title: "Add From Media",
                systemImage: "photo.badge.plus",
                detail: "Open Media to choose photos to add to “\(collection.name)”.",
                prominent: true,
                showsTitle: true
            ) {
                collections.goToMediaToAdd()
            }
            .accessibilityIdentifier("lutty.collections.empty.addFromMedia")
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Grid

@MainActor
private struct CollectionsGridView: View {
    @ObservedObject var collections: CollectionsController
    let collection: MediaCollection

    @FocusState private var gridFocused: Bool
    @StateObject private var draggedID = ValueBox<UUID?>(nil)
    @StateObject private var dropTargetIndex = ValueBox<Int?>(nil)

    var body: some View {
        let _ = collections.thumbRevision
        GeometryReader { geometry in
            let innerWidth = max(180, geometry.size.width - 28)
            let columnCount = max(1, Int((innerWidth + 8) / (180 + 8)))
            let columns = Array(repeating: GridItem(.flexible(minimum: 180), spacing: 8), count: columnCount)

            ScrollViewReader { scroll in
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 8) {
                        ForEach(Array(collection.placements.enumerated()), id: \.element.id) { index, placement in
                            let thumb = collections.thumbnail(for: placement)
                            let id = placement.id
                            CollectionTileView(
                                placement: placement,
                                source: collection.source(of: placement),
                                position: index + 1,
                                totalCount: collection.placements.count,
                                isSelected: collections.selectedPlacementIDs.contains(id),
                                isCurrent: collections.currentPlacementID == id,
                                isGridFocused: gridFocused,
                                dropEdge: dropTargetIndex.value == index
                                    ? draggedID.value.flatMap { collections.dropEdge(dragging: $0, onto: index) } : nil,
                                thumbnail: thumb.image,
                                isUpdating: thumb.isUpdating,
                                problemBadge: collections.placementProblemBadge(placement),
                                onClick: { modifiers in
                                    gridFocused = true
                                    collections.click(id, modifiers: modifiers)
                                },
                                onDoubleClick: {
                                    gridFocused = true
                                    collections.toggleLarge(placementID: id)
                                },
                                onTogglePin: { collections.togglePin(ids: [id]) },
                                onToggleLarge: { collections.toggleLarge(placementID: id) },
                                onRepeat: { collections.repeatPlacement(id) },
                                onRemove: { collections.remove(ids: [id]) },
                                onMoveEarlier: {
                                    collections.click(id, modifiers: [])
                                    collections.reorderByKeys(.left)
                                },
                                onMoveLater: {
                                    collections.click(id, modifiers: [])
                                    collections.reorderByKeys(.right)
                                },
                                onRate: { stars in collections.setRating(stars, ids: [id]) },
                                onResetLooks: { collections.resetPlacementLooks(for: [id]) }
                            )
                            .id(id)
                            .onAppear { collections.tileAppeared(id) }
                            .onDisappear { collections.tileDisappeared(id) }
                            .onDrag {
                                draggedID.value = id
                                if !collections.selectedPlacementIDs.contains(id) {
                                    collections.click(id, modifiers: [])
                                }
                                return NSItemProvider(object: id.uuidString as NSString)
                            }
                            .onDrop(
                                of: [UTType.plainText],
                                delegate: CollectionTileDropDelegate(
                                    targetIndex: index,
                                    draggedID: draggedID,
                                    dropTargetIndex: dropTargetIndex,
                                    collections: collections
                                )
                            )
                        }
                    }
                    .padding(14)
                    .background {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { collections.clearSelection() }
                            .accessibilityHidden(true)
                    }
                }
                .focusable(true)
                .focused($gridFocused)
                .focusEffectDisabled(true)
                // With Full Keyboard Access on, Space comes here instead of to the shortcuts.
                .onKeyPress(.space) {
                    collections.toggleLarge()
                    return .handled
                }
                .onAppear {
                    collections.gridColumns = columnCount
                    if let current = collections.currentPlacementID {
                        scroll.scrollTo(current)
                    }
                }
                .onChange(of: columnCount) { _, next in
                    collections.gridColumns = next
                }
                .onChange(of: collections.currentPlacementID) { _, id in
                    if let id { scroll.scrollTo(id) }
                }
            }
        }
        .luttyHint("collections") { HoverHints.line("Drag or ⌥-arrow to reorder", "Space shows it large") }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pictures in \(collection.name)")
        .accessibilityIdentifier("lutty.collections.grid")
    }
}

@MainActor
private struct CollectionTileDropDelegate: DropDelegate {
    let targetIndex: Int
    let draggedID: ValueBox<UUID?>
    let dropTargetIndex: ValueBox<Int?>
    let collections: CollectionsController

    func dropEntered(info: DropInfo) {
        if draggedID.value != nil {
            dropTargetIndex.value = targetIndex
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard draggedID.value != nil else { return DropProposal(operation: .forbidden) }
        dropTargetIndex.value = targetIndex
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if dropTargetIndex.value == targetIndex {
            dropTargetIndex.value = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            draggedID.value = nil
            dropTargetIndex.value = nil
        }
        guard let dragged = draggedID.value,
              let provider = info.itemProviders(for: [UTType.plainText]).first else { return false }
        let ids = collections.draggedPictures(dragged)
        let index = targetIndex
        // An earlier drag that was let go elsewhere is still remembered, so check that this is the same picture.
        _ = provider.loadObject(ofClass: String.self) { [collections] text, _ in
            guard text == dragged.uuidString else { return }
            Task { @MainActor in collections.dragReorder(ids: ids, onto: index) }
        }
        return true
    }
}

// MARK: - Large View

@MainActor
private struct CollectionsLargeView: View {
    @ObservedObject var collections: CollectionsController
    let collection: MediaCollection

    var body: some View {
        let placement = collections.currentPlacement ?? collection.placements.first
        let source = placement.flatMap { collection.source(of: $0) }
        let position = placement.flatMap { p in collection.placements.firstIndex(where: { $0.id == p.id }) }.map { $0 + 1 }
        let problem = placement.flatMap { collections.placementProblemBadge($0) }

        ZStack {
            LuttyTheme.canvas
            if let image = collections.largeImage, collections.largePlacementID == placement?.id {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.microCornerRadius))
                    .accessibilityElement()
                    .accessibilityLabel(spokenLabel(source: source, position: position, placement: placement, problem: problem))
                    .accessibilityAddTraits(.isImage)
                    .accessibilityIdentifier("lutty.collections.large.image")
            } else if let error = collections.largeError {
                LuttyEmptyState(error, title: "Can’t Show This Picture", systemImage: "exclamationmark.triangle") {
                    EmptyView()
                }
                .frame(maxWidth: 420)
            } else {
                Image(systemName: "photo")
                    .font(LuttyTheme.emptyStateGlyphFont)
                    .foregroundStyle(LuttyTheme.muted)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { collections.setViewMode(.grid) }
        .accessibilityAction(named: "Back to Grid") { collections.setViewMode(.grid) }
        .overlay(alignment: .bottomLeading) {
            if let placement {
                HStack(spacing: 8) {
                    Text(source?.name ?? "Picture")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                    if let position {
                        Text("\(position) of \(collection.placements.count)")
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    if let frame = placement.frame {
                        Text(FrameSearch.timecode(frame.seconds))
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(LuttyTheme.secondary)
                    }
                    if let problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill")
                            .font(LuttyTheme.captionFont.weight(.medium))
                            .foregroundStyle(LuttyTheme.warning)
                    }
                }
                .foregroundStyle(LuttyTheme.primary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background {
                    Capsule().fill(LuttyTheme.panel.opacity(0.88))
                }
                .padding(14)
                .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .topTrailing) {
            if collections.largeLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(8)
                    .background { Circle().fill(LuttyTheme.panel.opacity(0.85)) }
                    .padding(14)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Large Picture")
        .accessibilityIdentifier("lutty.collections.large")
    }

    private func spokenLabel(
        source: CollectionSource?,
        position: Int?,
        placement: CollectionPlacement?,
        problem: String?
    ) -> String {
        var parts: [String] = []
        if let name = source?.name { parts.append(name) }
        if let position { parts.append("\(position) of \(collection.placements.count)") }
        if let frame = placement?.frame { parts.append(FrameSearch.timecode(frame.seconds)) }
        if let problem { parts.append(problem) }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Return Pill in Media Top Strip

/// Shown in Media's top strip after clicking **Add From Media** in Collections, matching `FinishReturnButton`.
@MainActor
struct CollectionReturnButton: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var collections: CollectionsController

    var body: some View {
        if workspace.supportsCollections, !workspace.collectionsActive, let target = collections.returnCollection {
            HStack(spacing: 0) {
                PreviewTopStripButton(
                    "Back to \(target.name)",
                    systemImage: "arrow.left",
                    isSelected: true,
                    action: collections.returnFromMedia
                )
                .fixedSize()
                .optionTooltip(
                    "Back to \(target.name)",
                    detail: "Returns to “\(target.name)” in Collections."
                )
                .accessibilityIdentifier("lutty.collections.return")

                LuttyCloseButton(
                    label: "Stay Here",
                    detail: "Hides this button. Media › Collections opens it again.",
                    accessibilityIdentifier: "lutty.collections.return.dismiss",
                    action: collections.dismissReturnButton
                )
            }
        }
    }
}

// MARK: - Name Sheet (Create / Rename)

@MainActor
struct CollectionNameSheet: View {
    @ObservedObject var collections: CollectionsController
    let sheet: CollectionsController.NameSheet

    @StateObject private var nameText: ValueBox<String>
    @StateObject private var errorText = ValueBox<String?>(nil)
    @FocusState private var fieldFocused: Bool

    init(collections: CollectionsController, sheet: CollectionsController.NameSheet) {
        self.collections = collections
        self.sheet = sheet
        let initial: String = switch sheet {
        case .create: collections.suggestedNewName()
        case .rename(_, let current): current
        }
        _nameText = StateObject(wrappedValue: ValueBox(initial))
    }

    private var heading: String {
        switch sheet {
        case .create: "New Collection"
        case .rename: "Rename Collection"
        }
    }

    private var confirmTitle: String {
        switch sheet {
        case .create(let pendingMedia, let pendingFindFrames):
            if let count = pendingMedia?.count, count > 0 {
                return "Create and Add \(count)"
            }
            return pendingFindFrames ? "Create and Add" : "Create"
        case .rename:
            return "Rename"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: LuttyTheme.controlSpacing) {
            Text(heading)
                .font(LuttyTheme.sectionFont)
                .foregroundStyle(LuttyTheme.primary)
                .accessibilityAddTraits(.isHeader)

            TextField("Collection name", text: $nameText.value)
                .textFieldStyle(.plain)
                .font(LuttyTheme.bodyFont)
                .padding(.horizontal, 10)
                .frame(height: LuttyTheme.formControlHeight)
                .background {
                    RoundedRectangle(cornerRadius: LuttyTheme.fieldCornerRadius)
                        .fill(LuttyTheme.canvas)
                }
                .focused($fieldFocused)
                .onSubmit { submit() }
                .accessibilityLabel("Collection name")
                .accessibilityIdentifier("lutty.collections.nameSheet.field")

            if let error = errorText.value {
                Text(error)
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.error)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel") {
                    collections.nameSheet = nil
                }
                .keyboardShortcut(.cancelAction)
                .buttonStyle(LuttyButtonStyle(prominent: false))
                .optionTooltip("Cancel", detail: "Closes without making changes.")

                Button(confirmTitle) {
                    submit()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(LuttyButtonStyle(prominent: true))
                .disabled(nameText.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .optionTooltip(confirmTitle, detail: heading)
                .accessibilityIdentifier("lutty.collections.nameSheet.confirm")
            }
        }
        .padding(LuttyTheme.paneInset)
        .frame(width: 340)
        .background(LuttyTheme.panel)
        .onAppear {
            fieldFocused = true
            DispatchQueue.main.async {
                NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lutty.collections.nameSheet")
    }

    private func submit() {
        errorText.value = collections.submitNameSheet(nameText.value)
    }
}
