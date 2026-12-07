import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Scrollable 3-column Instagram Profile Grid presentation mode of Multi preview (plan 86).
/// Reuses `MultiPreviewModel` cells with bounded visible-viewport decoding, clean tile chrome,
/// click-to-select, and drag-to-reorder.
@MainActor
struct ProfileGridView: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject var model: MultiPreviewModel
    /// Clean external-display mode (`UX-252`): hides header bar and selection border chrome.
    var cleanExternalOutput: Bool = false
    @Environment(\.displayScale) private var displayScale
    @StateObject private var viewport = ViewportState()

    private static let headerHeight: CGFloat = 34
    private static let maxActiveDecodedCells = 18

    init(workspace: Workspace, cleanExternalOutput: Bool = false) {
        self.workspace = workspace
        self.cleanExternalOutput = cleanExternalOutput
        _model = ObservedObject(wrappedValue: workspace.multiPreview)
    }

    @MainActor
    fileprivate final class ViewportState: ObservableObject {
        @Published var scrollOffset: CGFloat = 0
        @Published var draggingURL: URL?
    }

    private struct WindowKey: Equatable {
        let files: [URL]
        let size: CGSize
        let aspect: ProfileGridAspect
    }

    var body: some View {
        let aspect = workspace.layout.profileGridAspect
        if workspace.showsPanoramaSplitProfileGrid,
           let source = workspace.selection,
           let split = workspace.currentCarouselSplitPlan {
            PanoramaSplitProfileGridView(
                workspace: workspace,
                source: source,
                split: split,
                aspect: aspect,
                cleanExternalOutput: cleanExternalOutput
            )
        } else {
            standardProfileGridBody(aspect: aspect)
        }
    }

    private func standardProfileGridBody(aspect: ProfileGridAspect) -> some View {
        let files = workspace.profileGridFiles
        return VStack(spacing: 0) {
            if !cleanExternalOutput {
                headerBar(aspect: aspect)
            }
            GeometryReader { outer in
                let availableWidth = max(0, outer.size.width - 16)
                let layout = ProfileGridLayout(
                    in: CGSize(width: availableWidth, height: outer.size.height),
                    itemCount: files.count,
                    aspect: aspect
                )
                let visibleFiles = boundedVisibleFiles(
                    from: files,
                    layout: layout,
                    scrollOffset: viewport.scrollOffset,
                    viewportHeight: outer.size.height
                )
                let cellRenderSize = MultiPreviewCell.renderSize(
                    points: layout.cellSize,
                    scale: displayScale,
                    maxLongEdge: 960
                )
                ScrollView(.vertical) {
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .frame(width: max(1, availableWidth), height: max(1, layout.contentHeight))
                        ForEach(Array(zip(files, layout.cells)), id: \.0) { url, frame in
                            ProfileGridTile(
                                url: url,
                                cell: model.cells[url],
                                isCurrent: !cleanExternalOutput && url == workspace.selection,
                                isVideo: GradeEngine.isVideo(url),
                                hasReelCover: workspace.resolvedGrade(for: url).reelCover != nil,
                                cleanExternalOutput: cleanExternalOutput,
                                choose: { workspace.chooseMedia(url, modifiers: []) }
                            )
                            .frame(width: frame.width, height: frame.height)
                            .offset(x: frame.minX, y: frame.minY)
                            .onDrag {
                                viewport.draggingURL = url
                                return NSItemProvider(object: url.standardizedFileURL.path as NSString)
                            }
                            .onDrop(
                                of: [.plainText],
                                delegate: ProfileGridDropDelegate(
                                    targetURL: url,
                                    viewport: viewport,
                                    workspace: workspace
                                )
                            )
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 8)
                    .background(
                        GeometryReader { inner in
                            Color.clear.preference(
                                key: ProfileGridScrollOffsetKey.self,
                                value: max(0, -inner.frame(in: .named("lutty.profileGrid.scroll")).minY)
                            )
                        }
                    )
                }
                .coordinateSpace(name: "lutty.profileGrid.scroll")
                .onDrop(
                    of: [.plainText],
                    delegate: ProfileGridContainerDropDelegate(viewport: viewport)
                )
                .onPreferenceChange(ProfileGridScrollOffsetKey.self) { offset in
                    if abs(offset - viewport.scrollOffset) >= 24 {
                        viewport.scrollOffset = offset
                    }
                }
                .onAppear {
                    model.update(files: visibleFiles, cellSize: cellRenderSize)
                }
                .onDisappear {
                    viewport.draggingURL = nil
                }
                .onChange(of: files) { _, currentFiles in
                    if let dragging = viewport.draggingURL, !currentFiles.contains(dragging) {
                        viewport.draggingURL = nil
                    }
                }
                .onChange(of: WindowKey(files: visibleFiles, size: cellRenderSize, aspect: aspect)) { _, key in
                    model.update(files: key.files, cellSize: key.size)
                }
            }
        }
        .background(LuttyTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profile Grid preview")
        .accessibilityIdentifier("lutty.stage.profileGrid")
    }

    private func headerBar(aspect: ProfileGridAspect) -> some View {
        HStack(spacing: 8) {
            Text("Profile Grid · \(aspect.title)")
                .font(LuttyTheme.secondaryFont.weight(.semibold))
                .foregroundStyle(LuttyTheme.primary)
            Spacer(minLength: 4)
            HStack(spacing: 2) {
                ForEach(ProfileGridAspect.allCases) { choice in
                    let selected = choice == aspect
                    Button {
                        workspace.setProfileGridAspect(choice)
                    } label: {
                        Text(choice.title)
                            .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                        .fill(LuttyTheme.accent.opacity(0.14))
                                }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Grid aspect \(choice.title)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(2)
            .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }
            Button("Reset Order") {
                workspace.resetProfileGridOrder()
            }
            .buttonStyle(LuttyButtonStyle())
            .font(LuttyTheme.secondaryFont)
            .disabled(!workspace.hasCustomProfileGridOrder)
            .optionTooltip("Reset Order", detail: "Restore the Profile Grid to library selection order.")
        }
        .padding(.horizontal, 10)
        .frame(height: Self.headerHeight)
        .background(LuttyTheme.rail)
        .overlay(alignment: .bottom) {
            Rectangle().fill(LuttyTheme.divider).frame(height: 1)
        }
    }

    /// Keeps active cell decoding bounded to all currently visible rows first, then fills any
    /// remaining budget with top/bottom buffer rows so tall viewports never starve visible bottom rows.
    private func boundedVisibleFiles(
        from files: [URL],
        layout: ProfileGridLayout,
        scrollOffset: CGFloat,
        viewportHeight: CGFloat
    ) -> [URL] {
        guard !files.isEmpty, layout.rows > 0 else { return [] }
        let rowStride = max(1, layout.cellSize.height + layout.gutter)
        let effectiveHeight = max(rowStride, viewportHeight)
        let visibleFirstRow = max(0, min(layout.rows - 1, Int(floor(scrollOffset / rowStride))))
        let visibleLastRow = max(
            visibleFirstRow,
            min(layout.rows - 1, Int(ceil((scrollOffset + effectiveHeight) / rowStride)) - 1)
        )
        let visibleStart = min(files.count, visibleFirstRow * layout.columns)
        let visibleEnd = min(files.count, (visibleLastRow + 1) * layout.columns)
        let visibleCount = max(0, visibleEnd - visibleStart)
        let budget = max(Self.maxActiveDecodedCells, visibleCount)

        var startIndex = visibleStart
        var endIndex = visibleEnd
        var remaining = budget - visibleCount

        if remaining > 0, visibleLastRow + 1 < layout.rows {
            let bufferBottomEnd = min(files.count, (visibleLastRow + 2) * layout.columns)
            let addBottom = min(remaining, max(0, bufferBottomEnd - endIndex))
            endIndex += addBottom
            remaining -= addBottom
        }
        if remaining > 0, visibleFirstRow > 0 {
            let bufferTopStart = max(0, (visibleFirstRow - 1) * layout.columns)
            let addTop = min(remaining, max(0, startIndex - bufferTopStart))
            startIndex -= addTop
        }

        guard startIndex < endIndex else {
            return Array(files.prefix(Self.maxActiveDecodedCells))
        }
        return Array(files[startIndex..<endIndex])
    }
}

private struct ProfileGridScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

@MainActor
private struct ProfileGridTile: View {
    let url: URL
    let cell: MultiPreviewCellModel?
    let isCurrent: Bool
    let isVideo: Bool
    let hasReelCover: Bool
    let cleanExternalOutput: Bool
    let choose: () -> Void

    var body: some View {
        ZStack {
            LuttyTheme.canvas
            if let cell {
                ProfileGridCellImage(cell: cell)
            } else {
                ProgressView().controlSize(.mini)
            }
        }
        .clipped()
        .contentShape(Rectangle())
        .onTapGesture(perform: choose)
        .overlay(alignment: .topTrailing) {
            if isVideo && !cleanExternalOutput {
                Image(systemName: "play.fill")
                    .font(LuttyTheme.captionFont.weight(.semibold))
                    .foregroundStyle(LuttyTheme.primary)
                    .shadow(color: LuttyTheme.canvas.opacity(0.75), radius: 2, x: 0, y: 1)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .overlay {
            if isCurrent {
                Rectangle()
                    .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .help(url.lastPathComponent + (hasReelCover ? " · Reel Cover set" : ""))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(url.lastPathComponent)
        .accessibilityValue(isVideo ? (hasReelCover ? "Video, Reel Cover set" : "Video") : "Photo")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("lutty.stage.profileGrid.tile")
    }
}

@MainActor
private struct ProfileGridCellImage: View {
    @ObservedObject var cell: MultiPreviewCellModel

    var body: some View {
        if let image = cell.image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
        } else if let failure = cell.failure {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(LuttyTheme.secondary)
                .help(failure)
        } else {
            ProgressView().controlSize(.small)
        }
    }
}

@MainActor
private struct ProfileGridDropDelegate: DropDelegate {
    let targetURL: URL
    let viewport: ProfileGridView.ViewportState
    let workspace: Workspace

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragged = viewport.draggingURL,
              info.hasItemsConforming(to: [.plainText]),
              workspace.profileGridFiles.contains(dragged) else {
            return false
        }
        return true
    }

    func dropEntered(info: DropInfo) {
        guard validateDrop(info: info),
              let dragged = viewport.draggingURL,
              dragged != targetURL else { return }
        workspace.reorderProfileGrid(moving: dragged, before: targetURL)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func performDrop(info: DropInfo) -> Bool {
        let valid = validateDrop(info: info)
        viewport.draggingURL = nil
        return valid
    }
}

@MainActor
private struct ProfileGridContainerDropDelegate: DropDelegate {
    let viewport: ProfileGridView.ViewportState

    func validateDrop(info: DropInfo) -> Bool {
        viewport.draggingURL != nil && info.hasItemsConforming(to: [.plainText])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: validateDrop(info: info) ? .move : .forbidden)
    }

    func dropExited(info: DropInfo) {
        viewport.draggingURL = nil
    }

    func performDrop(info: DropInfo) -> Bool {
        let valid = validateDrop(info: info)
        viewport.draggingURL = nil
        return valid
    }
}

/// Virtual Panorama Split tile grid inside Profile Grid when a single photo is being split into
/// `2...5` seamless Instagram carousel slides (Plan 117 §2.3).
@MainActor
private struct PanoramaSplitProfileGridView: View {
    @ObservedObject var workspace: Workspace
    let source: URL
    let split: CarouselSplitPlan
    let aspect: ProfileGridAspect
    let cleanExternalOutput: Bool
    @StateObject private var tilesModel = TilesModel()

    @MainActor
    private final class TilesModel: ObservableObject {
        @Published var tiles: [CGImage] = []
        @Published var failed = false
    }

    var body: some View {
        let renderKey = "\(source.path)|\(split.slideCount)|\(split.slideWidth)x\(split.slideHeight)|\((split.alignment * 100).rounded())|\(workspace.grade.crop.rawValue)|\(workspace.carouselSplitPresetTarget.rawValue)"
        VStack(spacing: 0) {
            if !cleanExternalOutput {
                HStack(spacing: 8) {
                    Text("Profile Grid · Panorama Split (\(split.slideCount) slides)")
                        .font(LuttyTheme.secondaryFont.weight(.semibold))
                        .foregroundStyle(LuttyTheme.primary)
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        ForEach(ProfileGridAspect.allCases) { choice in
                            let selected = choice == aspect
                            Button {
                                workspace.setProfileGridAspect(choice)
                            } label: {
                                Text(choice.title)
                                    .font(LuttyTheme.secondaryFont.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? LuttyTheme.accent : LuttyTheme.secondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background {
                                        if selected {
                                            RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                                .fill(LuttyTheme.accent.opacity(0.14))
                                        }
                                    }
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Grid aspect \(choice.title)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .padding(2)
                    .background { LuttyTheme.optionSurface(selected: false, cornerRadius: LuttyTheme.fieldCornerRadius) }

                    Button("Single Preview") {
                        workspace.setPreviewArrangement(.single)
                    }
                    .buttonStyle(LuttyButtonStyle())
                    .font(LuttyTheme.secondaryFont)
                    .optionTooltip("Single Preview", detail: "Return to the single-canvas panorama seam preview.")
                }
                .padding(.horizontal, 10)
                .frame(height: 34)
                .background(LuttyTheme.rail)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(LuttyTheme.divider).frame(height: 1)
                }
            }

            GeometryReader { outer in
                let availableWidth = max(0, outer.size.width - 16)
                let layout = ProfileGridLayout(
                    in: CGSize(width: availableWidth, height: outer.size.height),
                    itemCount: split.slideCount,
                    aspect: aspect
                )
                ScrollView(.vertical) {
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .frame(width: max(1, availableWidth), height: max(1, layout.contentHeight))
                        ForEach(0..<split.slideCount, id: \.self) { index in
                            let frame = layout.cells[index]
                            let slideNumber = index + 1
                            let isFocused = !cleanExternalOutput && workspace.carouselSplitFocusSlide == slideNumber
                            ZStack(alignment: .topLeading) {
                                LuttyTheme.canvas
                                if tilesModel.tiles.indices.contains(index) {
                                    Image(decorative: tilesModel.tiles[index], scale: 1)
                                        .resizable()
                                        .interpolation(.high)
                                        .scaledToFill()
                                } else if tilesModel.failed {
                                    Image(systemName: "exclamationmark.triangle")
                                        .foregroundStyle(LuttyTheme.secondary)
                                } else {
                                    ProgressView().controlSize(.mini)
                                }
                                if !cleanExternalOutput {
                                    Text("\(slideNumber)/\(split.slideCount)")
                                        .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                                        .padding(5)
                                }
                            }
                            .frame(width: frame.width, height: frame.height)
                            .clipped()
                            .overlay {
                                if isFocused {
                                    Rectangle()
                                        .strokeBorder(LuttyTheme.accent, lineWidth: 2)
                                        .allowsHitTesting(false)
                                }
                            }
                            .offset(x: frame.minX, y: frame.minY)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                workspace.carouselSplitFocusSlide = (workspace.carouselSplitFocusSlide == slideNumber) ? nil : slideNumber
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Panorama slide \(slideNumber) of \(split.slideCount)")
                            .accessibilityAddTraits(isFocused ? [.isButton, .isSelected] : .isButton)
                            .accessibilityIdentifier("lutty.stage.profileGrid.panoramaTile.\(slideNumber)")
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 8)
                }
            }
        }
        .background(LuttyTheme.canvas)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profile Grid Panorama Split preview")
        .accessibilityIdentifier("lutty.stage.profileGrid.panorama")
        .task(id: renderKey) {
            await renderTiles()
        }
    }

    private func renderTiles() async {
        let grade = workspace.resolvedGrade(for: source)
        let preset = workspace.carouselSplitPresetTarget.rawValue
        let slideCount = split.slideCount
        let alignment = split.alignment
        let engine = workspace.previewEngine
        tilesModel.failed = false

        let result: [CGImage]? = await Task.detached(priority: .userInitiated) {
            guard !Task.isCancelled else { return nil }
            var settings: [String: String] = ["carouselSlides": String(slideCount)]
            if alignment != 0 {
                settings["carouselAlign"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), alignment)
            }
            guard let plan = try? await ProductionExport.plan(
                source: source,
                grade: grade,
                destination: URL(fileURLWithPath: "/preview.jpg"),
                preset: preset,
                aspect: ExportAspect.set.rawValue,
                settings: settings
            ),
                let resolvedSplit = plan.carouselSplit else {
                return nil
            }
            guard !Task.isCancelled else { return nil }
            let prepared = (try? await engine.preparedGrade(for: source, with: grade)) ?? grade
            guard let raw = try? engine.openStill(
                source,
                preview: true,
                lensCorrection: prepared.geometry.rawLensCorrection,
                input: prepared.input
            ) else { return nil }
            let previewScale = min(1.0, 1440.0 / CGFloat(max(1, plan.width)))
            let stripSize = CGSize(
                width: max(2, (CGFloat(plan.width) * previewScale).rounded()),
                height: max(2, (CGFloat(plan.height) * previewScale).rounded())
            )
            let stripImage = ProductionExport.renderPreview(
                raw,
                plan: plan,
                grade: prepared,
                engine: engine,
                size: stripSize
            )
            let extent = stripImage.extent
            guard !extent.isInfinite, extent.width > 0, extent.height > 0 else { return nil }
            let tileWidth = extent.width / CGFloat(resolvedSplit.slideCount)
            var out: [CGImage] = []
            out.reserveCapacity(resolvedSplit.slideCount)
            for idx in 0..<resolvedSplit.slideCount {
                guard !Task.isCancelled else { return nil }
                let tileRect = CGRect(
                    x: extent.minX + tileWidth * CGFloat(idx),
                    y: extent.minY,
                    width: tileWidth,
                    height: extent.height
                )
                if let cg = engine.context.createCGImage(stripImage, from: tileRect, format: .RGBA8, colorSpace: GradeEngine.sRGB) {
                    out.append(cg)
                }
            }
            return out.count == resolvedSplit.slideCount ? out : nil
        }.value

        guard !Task.isCancelled else { return }
        if let tiles = result {
            tilesModel.tiles = tiles
            tilesModel.failed = false
        } else {
            tilesModel.failed = true
        }
    }
}
