import AppKit
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Unified deliverable controls for `Export › Carousel` (`export.carousel`, Plan 117 §2.2),
/// combining `Split Panorama` (1 photo → 2–5 seamless slides) and `Multi-Slide` (ordered slide folder).
struct CarouselDeliverableControls: View {
    @ObservedObject var workspace: Workspace

    private var modeBinding: Binding<CarouselDeliveryMode> {
        Binding(
            get: { workspace.effectiveCarouselDeliveryMode },
            set: { next in
                workspace.carouselDeliveryModeOverride = next
                if next == .splitPanorama {
                    workspace.ensureValidCarouselSplitSlideCount()
                }
                workspace.persistExportConfigurationChange()
            }
        )
    }

    private var splitFrameBinding: Binding<CarouselFrame> {
        Binding(
            get: {
                workspace.batchCarouselOptions.frame == .portrait3x4 ? .portrait3x4 : .feed4x5
            },
            set: { next in
                workspace.batchCarouselOptions.frame = next
                workspace.persistExportConfigurationChange()
            }
        )
    }

    var body: some View {
        let mode = workspace.effectiveCarouselDeliveryMode
        VStack(alignment: .leading, spacing: 8) {
            LuttySegments(
                title: "Carousel type",
                selection: modeBinding,
                choices: [
                    .init(.splitPanorama, "Split Panorama"),
                    .init(.multiSlide, "Multi-Slide"),
                ],
                showsTitle: true,
                detail: { choice in
                    switch choice {
                    case .splitPanorama:
                        "Slice one wide still photo into 2–5 seamless Instagram carousel slides."
                    case .multiSlide:
                        "Export multiple files as an ordered carousel folder with unified framing."
                    }
                }
            )
            .accessibilityIdentifier("lutty.export.carousel.mode")

            if mode == .splitPanorama {
                if let reason = workspace.carouselSplitUnavailableReason {
                    LuttyBanner(
                        severity: .warning,
                        message: reason,
                        actionTitle: "Switch to Multi-Slide",
                        action: {
                            workspace.carouselDeliveryModeOverride = .multiSlide
                        }
                    )
                    .accessibilityIdentifier("lutty.export.carousel.splitUnavailable")
                } else {
                    LuttyPicker(
                        "Slide frame",
                        selection: splitFrameBinding,
                        choices: [
                            .init(.feed4x5, CarouselFrame.feed4x5.title),
                            .init(.portrait3x4, CarouselFrame.portrait3x4.title),
                        ]
                    )
                    .optionTooltip(
                        "Slide Frame",
                        detail: "Target dimensions for each seamless panorama slide (4:5 Feed or 3:4 Portrait)."
                    )
                    .accessibilityIdentifier("lutty.export.carousel.splitFrame")

                    CarouselSplitControls(workspace: workspace)
                }
            } else {
                let scoped = workspace.exportScopedURLs(for: workspace.exportScope)
                let carouselTargets = workspace.orderedBatchCarouselTargets(from: scoped)
                let previewPlan = CarouselBatchPlan.resolve(
                    sources: carouselTargets,
                    directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                    options: workspace.batchCarouselOptions
                )
                BatchCarouselExportControls(workspace: workspace, targets: carouselTargets, plan: previewPlan)
            }
        }
    }
}

/// Panoramic split controls mounted inside `Export › Carousel` when `Split Panorama` is active.
struct CarouselSplitControls: View {
    @ObservedObject var workspace: Workspace

    private var slideCountBinding: Binding<Int> {
        Binding(
            get: {
                CarouselSplitPlan.slideRange.contains(workspace.carouselSplitSlides)
                    ? workspace.carouselSplitSlides
                    : workspace.recommendedCarouselSplitSlides
            },
            set: { workspace.carouselSplitSlides = $0 }
        )
    }

    var body: some View {
        if workspace.isCarouselSplitSupported {
            VStack(alignment: .leading, spacing: 6) {
                LuttyPicker(
                    "Slides",
                    selection: slideCountBinding,
                    choices: [
                        .init(2, "2 Slides"),
                        .init(3, "3 Slides"),
                        .init(4, "4 Slides"),
                        .init(5, "5 Slides"),
                    ]
                )
                .optionTooltip("Slides", detail: "Number of seamless horizontal tiles to cut from this photo.")
                .accessibilityIdentifier("lutty.export.carousel.splitSlides")

                if let split = workspace.currentCarouselSplitPlan {
                    Text("\(split.slideCount) slides · \(split.slideWidth) × \(split.slideHeight) each · \(split.stripWidth) × \(split.stripHeight) strip")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    if split.overflowAxis != .none {
                        let axisTitle = split.overflowAxis == .horizontal ? "Horizontal framing" : "Vertical framing"
                        VStack(alignment: .leading, spacing: 2) {
                            LuttySliderHeader(
                                title: axisTitle,
                                value: workspace.carouselSplitAlignment.formatted(.percent.precision(.fractionLength(0)))
                            )
                            Slider(value: alignmentBinding, in: -1...1) { Text(axisTitle) }
                                .labelsHidden()
                                .accessibilityValue(workspace.carouselSplitAlignment.formatted(.percent.precision(.fractionLength(0))))
                                .sliderReset(axisTitle, value: $workspace.carouselSplitAlignment, to: 0.0)
                        }
                    }
                    HStack(spacing: 6) {
                        LuttyIconButton(
                            title: "All Slides",
                            systemImage: "rectangle.split.3x1",
                            detail: "Show all carousel slides equally in the seam preview.",
                            prominent: workspace.carouselSplitFocusSlide == nil,
                            showsTitle: true
                        ) {
                            workspace.carouselSplitFocusSlide = nil
                        }
                        LuttyIconButton(
                            title: "Previous Slide",
                            systemImage: "chevron.left",
                            detail: "Highlight the previous carousel slide."
                        ) {
                            workspace.stepCarouselSplitFocus(delta: -1)
                        }
                        Text(workspace.carouselSplitFocusSlide.map { "Slide \($0)/\(split.slideCount)" } ?? "All \(split.slideCount)")
                            .font(LuttyTheme.secondaryFont.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(minWidth: 52, alignment: .center)
                        LuttyIconButton(
                            title: "Next Slide",
                            systemImage: "chevron.right",
                            detail: "Highlight the next carousel slide."
                        ) {
                            workspace.stepCarouselSplitFocus(delta: 1)
                        }
                    }
                    Button("Preview in Profile Grid →") {
                        workspace.openProfileGridPreview()
                    }
                    .buttonStyle(LuttyLinkButtonStyle())
                    .optionTooltip(
                        "Preview in Profile Grid",
                        detail: "Open Profile Grid on the stage to preview how these panorama split slides look in a 3-column feed."
                    )
                    .accessibilityIdentifier("lutty.export.carousel.split.openProfileGrid")
                }
            }
            .onAppear {
                workspace.ensureValidCarouselSplitSlideCount()
            }
        }
    }

    private var alignmentBinding: Binding<Double> {
        Binding {
            workspace.carouselSplitAlignment
        } set: { proposed in
            let snapped = min(1.0, max(-1.0, (proposed * 100).rounded() / 100))
            if snapped != workspace.carouselSplitAlignment {
                workspace.carouselSplitAlignment = snapped
            }
        }
    }
}

/// Multi-item Carousel delivery controls placed inside Batch › Export (`batch.export`) when Mode is Carousel (`UX-251`).
struct BatchCarouselExportControls: View {
    @ObservedObject var workspace: Workspace
    @ObservedObject private var session = BatchApplySessionStore.shared
    let targets: [URL]
    let plan: CarouselBatchPlan
    @StateObject private var stripState = SlideStripState()

    @MainActor
    private final class SlideStripState: ObservableObject {
        @Published var draggedURL: URL?
        @Published var focusedSlideURL: URL?
    }

    var body: some View {
        let options = workspace.batchCarouselOptions
        let orderMode = workspace.effectiveBatchCarouselOrderMode
        let framingBinding = Binding<ExportFramingChoice>(
            get: {
                let aspect = ExportAspect(rawValue: workspace.batchCarouselOptions.aspect) ?? .keep
                return ExportFramingChoice.from(aspect: aspect, fill: workspace.batchCarouselOptions.fill)
            },
            set: { next in
                switch next {
                case .fillFrame:
                    workspace.batchCarouselOptions.aspect = ExportAspect.set.rawValue
                case .fitWholePicture:
                    workspace.batchCarouselOptions.aspect = ExportAspect.keep.rawValue
                    workspace.batchCarouselOptions.fill = .color
                case .blurredBackdrop:
                    workspace.batchCarouselOptions.aspect = ExportAspect.keep.rawValue
                    workspace.batchCarouselOptions.fill = .blur
                case .matteColour:
                    workspace.batchCarouselOptions.aspect = ExportAspect.keep.rawValue
                    workspace.batchCarouselOptions.fill = .matte
                }
            }
        )
        VStack(alignment: .leading, spacing: 8) {
            LuttyPicker(
                "Carousel Frame",
                selection: $workspace.batchCarouselOptions.frame,
                choices: CarouselFrame.allCases.map { .init($0, $0.title) }
            )
            LuttyPicker(
                "When shapes differ",
                selection: framingBinding,
                choices: ExportFramingChoice.allCases.map { .init($0, $0.title) }
            )
            if options.aspect == ExportAspect.keep.rawValue {
                if options.fill == .color {
                    LuttyFormRow("Fill colour") {
                        ColorPicker("Fill colour", selection: fillColorBinding, supportsOpacity: false).labelsHidden()
                    }
                    .optionTooltip("Fill Colour", detail: "The colour around a slide when its shape differs from the carousel frame.")
                }
                if options.fill == .matte {
                    VStack(alignment: .leading, spacing: 2) {
                        LuttySliderHeader(
                            title: "Matte border",
                            value: options.matteWidth.formatted(.percent.precision(.fractionLength(0)))
                        )
                        Slider(value: matteWidthBinding, in: 0...0.2) { Text("Matte border") }
                            .labelsHidden()
                            .accessibilityValue(options.matteWidth.formatted(.percent.precision(.fractionLength(0))))
                            .sliderReset("Matte border", value: $workspace.batchCarouselOptions.matteWidth,
                                         to: ProductionExport.defaultMatteWidth)
                    }
                    LuttyFormRow("Matte colour") {
                        ColorPicker("Matte colour", selection: matteColorBinding, supportsOpacity: false).labelsHidden()
                    }
                    .optionTooltip("Matte Colour", detail: "The colour of the matte border around each slide.")
                }
            }

            // Order source picker + Profile Grid launcher + Reset to Library Order (`UX-251`, Plan 117 §2.3).
            LuttyPicker(
                "Slide order",
                selection: Binding(
                    get: { orderMode },
                    set: { workspace.setBatchCarouselOrderMode($0) }
                ),
                choices: BatchCarouselOrderMode.allCases.map { .init($0, $0.rawValue) }
            )
            .optionTooltip(
                "Slide Order",
                detail: "Choose slide order for export. Reordering here shares the per-folder order with Profile Grid."
            )

            LuttyFlowLayout(spacing: 8, rowSpacing: 6) {
                Button("Open Profile Grid →") {
                    workspace.openProfileGridPreview()
                }
                .buttonStyle(LuttyLinkButtonStyle())
                .optionTooltip(
                    "Open Profile Grid",
                    detail: "Preview and reorder these slides in a 3-column Instagram Profile Grid on the stage."
                )
                .accessibilityIdentifier("lutty.export.carousel.openProfileGrid")

                if orderMode != .library || workspace.hasCustomProfileGridOrder {
                    LuttyIconButton(
                        title: "Reset to Library Order",
                        systemImage: "arrow.counterclockwise",
                        detail: "Restore library order for both Carousel export and Profile Grid.",
                        showsTitle: true
                    ) {
                        workspace.resetBatchCarouselOrderToLibrary()
                    }
                    .accessibilityIdentifier("lutty.batch.carousel.resetOrder")
                }
            }

            // Inline numbered aspect-cropped slide strip (`UX-251`, `UXP-12`).
            if !targets.isEmpty {
                slideStrip(options: options)
            }

            Toggle("Number prefix (01_, 02_, …)", isOn: $workspace.batchCarouselOptions.numberPrefix)

            if !plan.skipped.isEmpty {
                LuttyBanner(
                    severity: .warning,
                    message: plan.slides.isEmpty
                        ? "All \(targets.count) selected \(targets.count == 1 ? "item is" : "items are") incompatible with \(options.frame.title)."
                        : "\(plan.skipped.count) of \(targets.count) selected \(plan.skipped.count == 1 ? "item is" : "items are") incompatible with \(options.frame.title) and will be skipped."
                )
            }
            ForEach(plan.preflight) { notice in
                Label(notice.message, systemImage: notice.severity == .warning ? "exclamationmark.triangle" : "info.circle")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(notice.severity == .warning ? LuttyTheme.warning : LuttyTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("Exports an ordered subfolder with unified \(options.frame.rawValue) framing. Library crops are never modified.")
                .font(LuttyTheme.captionFont)
                .foregroundStyle(LuttyTheme.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func slideStrip(options: CarouselBatchOptions) -> some View {
        let aspectRatio = CGFloat(options.frame.width) / CGFloat(max(1, options.frame.height))
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text("Slides (\(targets.count)) — drag or press ⌥← / ⌥→ to reorder")
                    .font(LuttyTheme.captionFont)
                    .foregroundStyle(LuttyTheme.secondary)
                Spacer(minLength: 0)
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 6)], spacing: 6) {
                ForEach(Array(targets.enumerated()), id: \.element) { index, url in
                    let focused = stripState.focusedSlideURL == url
                    let badge = String(format: "%02d", index + 1)
                    ZStack(alignment: .topLeading) {
                        Color.clear
                            .aspectRatio(aspectRatio, contentMode: .fit)
                            .overlay {
                                if let image = workspace.posters.images[url] {
                                    Image(decorative: image, scale: 1)
                                        .resizable()
                                        .scaledToFill()
                                } else {
                                    Rectangle()
                                        .fill(LuttyTheme.raised)
                                        .overlay {
                                            Image(systemName: GradeEngine.isVideo(url) ? "film" : "photo")
                                                .foregroundStyle(LuttyTheme.secondary)
                                        }
                                }
                            }
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                            .overlay {
                                RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius)
                                    .strokeBorder(focused ? LuttyTheme.accent : LuttyTheme.divider, lineWidth: focused ? 2 : 1)
                            }

                        Text(badge)
                            .font(LuttyTheme.microFont.weight(.bold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: LuttyTheme.badgeCornerRadius))
                            .padding(3)
                    }
                    .contentShape(Rectangle())
                    .focusable()
                    .onTapGesture {
                        stripState.focusedSlideURL = url
                        workspace.chooseMedia(url, modifiers: [])
                    }
                    .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
                        guard press.modifiers.contains(.option) else { return .ignored }
                        let delta = press.key == .leftArrow ? -1 : 1
                        let targetIndex = index + delta
                        guard targets.indices.contains(targetIndex) else { return .handled }
                        workspace.reorderBatchCarouselSlides(from: targets, moving: url, toIndex: targetIndex)
                        stripState.focusedSlideURL = url
                        return .handled
                    }
                    .onDrag {
                        stripState.draggedURL = url
                        return NSItemProvider(object: url.path as NSString)
                    }
                    .onDrop(of: [UTType.text], delegate: CarouselSlideDropDelegate(
                        destinationURL: url,
                        targets: targets,
                        draggedURL: Binding(
                            get: { stripState.draggedURL },
                            set: { stripState.draggedURL = $0 }
                        ),
                        onMove: { source, destIndex in
                            workspace.reorderBatchCarouselSlides(from: targets, moving: source, toIndex: destIndex)
                        }
                    ))
                    .task(id: workspace.posters.revision) {
                        await workspace.loadMediaThumbnail(url)
                    }
                    .accessibilityLabel("Slide \(badge), \(workspace.mediaTitle(url))")
                    .accessibilityHint("Drag or press Option-Left and Option-Right to reorder. Shared with Profile Grid order.")
                    .optionTooltip(
                        "Slide \(badge) · \(workspace.mediaTitle(url))",
                        detail: "Drag or press ⌥← / ⌥→ to reorder. Changes stay in sync with Profile Grid order."
                    )
                }
            }
            .padding(.vertical, 2)
            .accessibilityIdentifier("lutty.batch.carousel.slideStrip")

            if let focusedURL = stripState.focusedSlideURL,
               let focusedIndex = targets.firstIndex(of: focusedURL) {
                HStack(spacing: 6) {
                    Text("Slide \(String(format: "%02d", focusedIndex + 1)): \(workspace.mediaTitle(focusedURL))")
                        .font(LuttyTheme.captionFont)
                        .foregroundStyle(LuttyTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    LuttyIconButton(
                        title: "Move Earlier",
                        systemImage: "chevron.left",
                        detail: "Move slide earlier (⌥←)."
                    ) {
                        workspace.reorderBatchCarouselSlides(from: targets, moving: focusedURL, toIndex: focusedIndex - 1)
                    }
                    .disabled(focusedIndex == 0)
                    LuttyIconButton(
                        title: "Move Later",
                        systemImage: "chevron.right",
                        detail: "Move slide later (⌥→)."
                    ) {
                        workspace.reorderBatchCarouselSlides(from: targets, moving: focusedURL, toIndex: focusedIndex + 1)
                    }
                    .disabled(focusedIndex + 1 >= targets.count)
                }
            }
        }
    }

    private var matteWidthBinding: Binding<Double> {
        Binding {
            workspace.batchCarouselOptions.matteWidth
        } set: { proposed in
            let next = min(0.2, max(0, (proposed * 100).rounded() / 100))
            if next != workspace.batchCarouselOptions.matteWidth {
                workspace.batchCarouselOptions.matteWidth = next
            }
        }
    }

    private var fillColorBinding: Binding<Color> {
        hexBinding(
            get: { workspace.batchCarouselOptions.fillColor },
            set: { workspace.batchCarouselOptions.fillColor = $0 },
            fallback: 0x000000
        )
    }

    private var matteColorBinding: Binding<Color> {
        hexBinding(
            get: { workspace.batchCarouselOptions.matteColor },
            set: { workspace.batchCarouselOptions.matteColor = $0 },
            fallback: 0xffffff
        )
    }

    private func hexBinding(get: @escaping () -> String, set: @escaping (String) -> Void, fallback: UInt32) -> Binding<Color> {
        Binding {
            let rgb = UInt32(get(), radix: 16) ?? fallback
            return Color(
                red: Double((rgb >> 16) & 255) / 255,
                green: Double((rgb >> 8) & 255) / 255,
                blue: Double(rgb & 255) / 255
            )
        } set: { color in
            guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            let channels = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map {
                Int((min(1, max(0, $0)) * 255).rounded())
            }
            let hex = String(format: "%02x%02x%02x", channels[0], channels[1], channels[2])
            if hex != get() { set(hex) }
        }
    }
}

private struct CarouselSlideDropDelegate: DropDelegate {
    let destinationURL: URL
    let targets: [URL]
    @Binding var draggedURL: URL?
    let onMove: (URL, Int) -> Void

    func dropEntered(info: DropInfo) {
        guard let dragged = draggedURL,
              dragged != destinationURL,
              let destinationIndex = targets.firstIndex(of: destinationURL) else { return }
        onMove(dragged, destinationIndex)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggedURL = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

/// Grouped queue row for multi-slide Carousel and Split Panorama export jobs inside `export.queue`.
struct CarouselQueueGroupRow: View {
    @ObservedObject var workspace: Workspace
    let groupID: UUID
    let title: String
    let directory: URL?
    let jobs: [AppExportJob]

    var body: some View {
        let totalSlides = jobs.reduce(0) { $0 + max(1, $1.carouselSplitOutputs.count) }
        let completedSlides = jobs.reduce(0) { total, job in
            total + (job.status == .done ? max(1, job.carouselSplitOutputs.count) : 0)
        }
        let active = jobs.contains { [.waiting, .rendering].contains($0.status) }
        let failedOrCancelled = jobs.contains { [.failed, .cancelled].contains($0.status) && $0.grade != nil }
        let allDone = !jobs.isEmpty && jobs.allSatisfy { $0.status == .done }
        let allOutputs: [URL] = jobs.flatMap { job in
            job.carouselSplitOutputs.isEmpty ? [job.destination] : job.carouselSplitOutputs
        }
        let shareable = ShareButton.shareableOutputs(finished: allDone, outputs: allOutputs)
        let totalBytes = jobs.compactMap(\.actualBytes).reduce(Int64(0), +)
        let warnings = Array(Set(jobs.flatMap(\.warnings))).sorted()
        let captionSidecar = jobs.compactMap(\.captionSidecarOutput).first
        let firstError = jobs.compactMap(\.error).first

        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .lineLimit(1)
                .font(LuttyTheme.bodyFont.weight(.semibold))
            Text(summaryText(
                active: active,
                allDone: allDone,
                completedSlides: completedSlides,
                totalSlides: totalSlides,
                totalBytes: totalBytes,
                firstError: firstError
            ))
            .font(LuttyTheme.secondaryFont)
            .foregroundStyle(LuttyTheme.secondary)
            if allDone, let captionSidecar {
                Text("Caption: \(captionSidecar.lastPathComponent)")
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(LuttyTheme.secondary)
                    .lineLimit(1)
            }
            if active, totalSlides > 1 {
                ProgressView(value: Double(completedSlides), total: Double(totalSlides))
            }
            if allDone {
                ForEach(warnings, id: \.self) { warning in
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(LuttyTheme.secondaryFont)
                        .foregroundStyle(LuttyTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 8) {
                if active {
                    LuttyIconButton(title: "Cancel All", systemImage: "xmark",
                                    detail: "Stop all remaining slide exports in this carousel.",
                                    showsTitle: true) {
                        workspace.cancelExportGroup(groupID)
                    }
                }
                if failedOrCancelled {
                    LuttyIconButton(title: "Retry", systemImage: "arrow.clockwise",
                                    detail: "Re-run failed or cancelled slide exports in this carousel.",
                                    showsTitle: true) {
                        workspace.retryExportGroup(groupID)
                    }
                }
                if let directory {
                    LuttyIconButton(title: "Reveal Folder in Finder", systemImage: "folder",
                                    detail: "Show the exported carousel folder in Finder.",
                                    showsTitle: true) {
                        workspace.revealExportFolder(directory)
                    }
                }
                if !shareable.isEmpty {
                    ShareButton(urls: shareable)
                    if shareable.contains(where: PhotosWorkspace.canSave) {
                        photosBatchButton(shareable)
                    }
                }
            }
            if case let .failed(message) = workspace.photos.saves[groupID] {
                Text(message)
                    .font(LuttyTheme.secondaryFont)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .help(directory?.path ?? allOutputs.first?.path ?? "")
        .contextMenu {
            if let directory {
                Button("Reveal Folder in Finder", systemImage: "folder") {
                    workspace.revealExportFolder(directory)
                }
            }
            if !shareable.isEmpty {
                Button("Share All…", systemImage: "square.and.arrow.up") {
                    ShareButton.present(urls: shareable)
                }
            }
            if let firstSource = jobs.first?.source,
               !workspace.postNotes(for: firstSource).caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("Copy Caption", systemImage: "text.quote") {
                    _ = workspace.copyCaptionToPasteboard(for: firstSource)
                }
            }
        }
    }

    @ViewBuilder
    private func photosBatchButton(_ urls: [URL]) -> some View {
        switch workspace.photos.saves[groupID] {
        case .saving:
            Label("Saving to Photos…", systemImage: "photo.badge.arrow.down")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.secondary)
        case .saved:
            Label("Added to Photos", systemImage: "checkmark")
                .font(LuttyTheme.secondaryFont)
                .foregroundStyle(.secondary)
        case .failed, nil:
            LuttyIconButton(title: "Save All to Photos", systemImage: "photo.badge.arrow.down",
                            detail: "Add all exported carousel slides to your Photos library.",
                            showsTitle: true) {
                workspace.photos.saveBatch(
                    urls,
                    groupID: groupID,
                    albumName: LuttySettings.shared.photosDestinationAlbum,
                    jobs: workspace.jobs
                )
            }
        }
    }

    private func summaryText(
        active: Bool,
        allDone: Bool,
        completedSlides: Int,
        totalSlides: Int,
        totalBytes: Int64,
        firstError: String?
    ) -> String {
        if allDone {
            let sizeText = totalBytes > 0 ? " · \(totalBytes.formatted(.byteCount(style: .file)))" : ""
            return "Done · \(totalSlides) \(totalSlides == 1 ? "slide" : "slides")\(sizeText)"
        }
        if active {
            return "Exporting \(completedSlides) of \(totalSlides) slides…"
        }
        if let firstError {
            return firstError
        }
        return "\(completedSlides) of \(totalSlides) slides done"
    }
}
