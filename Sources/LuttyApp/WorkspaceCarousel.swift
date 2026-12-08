import AppKit
import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI
import LuttyProject

enum BatchExportMode: String, CaseIterable, Identifiable {
    case files = "Files"
    case exportSet = "Export Set"
    case carousel = "Carousel"

    var id: Self { self }

    var mastheadTitle: String {
        switch self {
        case .files: "Files"
        case .carousel: "Carousel"
        case .exportSet: "Sets"
        }
    }
}

/// Slide ordering source for Batch › Export Carousel mode (`UX-251`).
enum BatchCarouselOrderMode: String, CaseIterable, Identifiable, Sendable {
    case library = "Library Order"
    case profileGrid = "Profile Grid Order"
    case custom = "Custom"

    var id: Self { self }
}

/// Carousel split-panorama and Batch Carousel export helpers on `Workspace`.
@MainActor
extension Workspace {
    /// Effective Carousel sub-mode under `Export › Carousel` (Plan 117 §2.2).
    /// Auto-defaults to `Split Panorama` for a single still photo and `Multi-Slide` for 2+ files or videos.
    var effectiveCarouselDeliveryMode: CarouselDeliveryMode {
        if let override = carouselDeliveryModeOverride {
            return override
        }
        let scoped = exportScopedURLs(for: exportScope)
        if scoped.count == 1, let only = scoped.first, GradeEngine.isStill(only) {
            return .splitPanorama
        }
        return .multiSlide
    }

    /// Preset target used for Split Panorama (`4:5` -> `instagram-feed`, `3:4` -> `instagram-portrait`).
    var carouselSplitPresetTarget: ExportTarget {
        batchCarouselOptions.frame == .portrait3x4 ? .instagramPortrait : .instagramFeed
    }

    /// Plain-language reason when Split Panorama cannot run on the current scope.
    var carouselSplitUnavailableReason: String? {
        let scoped = exportScopedURLs(for: exportScope)
        guard !scoped.isEmpty else {
            return "Select a still photo to split into seamless panorama slides."
        }
        if scoped.count > 1 {
            return "Split Panorama splits a single photo. Choose Current file or switch to Multi-Slide."
        }
        if let only = scoped.first, GradeEngine.isVideo(only) {
            return "Split Panorama is available for still photos only. Select a photo or switch to Multi-Slide."
        }
        return nil
    }

    /// Ensures `carouselSplitSlides` holds a valid `2...5` count when Split Panorama is entered.
    func ensureValidCarouselSplitSlideCount() {
        if !CarouselSplitPlan.slideRange.contains(carouselSplitSlides) {
            carouselSplitSlides = recommendedCarouselSplitSlides
        }
    }

    /// True when the current scope supports panoramic Carousel Split inside `Export › Carousel`.
    var isCarouselSplitSupported: Bool {
        carouselSplitUnavailableReason == nil
    }

    /// True when Carousel Split is active in `Export › Carousel` (`2...5` slides on a single still photo).
    var isCarouselSplitActive: Bool {
        batchExportMode == .carousel
            && effectiveCarouselDeliveryMode == .splitPanorama
            && isCarouselSplitSupported
            && CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
    }

    /// Cropped and geometry-oriented source bounds matching `ProductionExport.Configuration.resolve`.
    var carouselSplitCroppedSize: CGSize? {
        guard sourceSize.width > 0, sourceSize.height > 0 else { return nil }
        let cropped = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
        guard cropped.width.isFinite, cropped.height.isFinite,
              cropped.width > 0, cropped.height > 0 else { return nil }
        return cropped
    }

    /// Synchronous split plan resolved directly from the loaded still's cropped bounds, keeping controls mounted
    /// across async `exportPreviewPlan` refreshes.
    var currentCarouselSplitPlan: CarouselSplitPlan? {
        guard isCarouselSplitActive, let cropped = carouselSplitCroppedSize else { return nil }
        let slideHeight = carouselSplitPresetTarget == .instagramPortrait ? 1440 : 1350
        return try? CarouselSplitPlan.resolve(
            croppedSize: cropped,
            slideCount: carouselSplitSlides,
            slideWidth: 1080,
            slideHeight: slideHeight,
            alignment: carouselSplitAlignment
        )
    }

    /// Suggested slide count (`2...5`) derived from the current cropped still aspect and preset frame.
    var recommendedCarouselSplitSlides: Int {
        guard let cropped = carouselSplitCroppedSize else { return CarouselSplitPlan.slideRange.lowerBound }
        let slideHeight = carouselSplitPresetTarget == .instagramPortrait ? 1440 : 1350
        return CarouselSplitPlan.recommendedSlideCount(for: cropped, slideWidth: 1080, slideHeight: slideHeight)
    }

    /// Steps the seam preview slide focus (`All` ↔ `1...N`).
    func stepCarouselSplitFocus(delta: Int) {
        guard isCarouselSplitActive else {
            carouselSplitFocusSlide = nil
            return
        }
        let count = carouselSplitSlides
        guard delta != 0 else { return }
        if delta > 0 {
            if let current = carouselSplitFocusSlide {
                carouselSplitFocusSlide = current < count ? current + 1 : nil
            } else {
                carouselSplitFocusSlide = 1
            }
        } else {
            if let current = carouselSplitFocusSlide {
                carouselSplitFocusSlide = current > 1 ? current - 1 : nil
            } else {
                carouselSplitFocusSlide = count
            }
        }
    }

    /// Projects the active Carousel Split strip frame into SwiftUI top-left point coordinates, matching
    /// `ViewerRenderFrame.exportFrame` on 1× and Retina displays.
    func carouselSplitOverlayFrame(in pointSize: CGSize, displayScale: CGFloat)
        -> (frame: CGRect, split: CarouselSplitPlan, focusSlide: Int?)? {
        guard page == .export,
              isCarouselSplitActive,
              let plan = exportPreviewPlan,
              let split = plan.carouselSplit,
              pointSize.width > 0, pointSize.height > 0 else { return nil }
        let drawable = viewerMetrics.resolvedDrawableSize(for: pointSize, displayScale: displayScale)
        guard let fit = PictureFit(
            extent: CGRect(x: 0, y: 0, width: plan.width, height: plan.height),
            in: drawable,
            zoom: 1,
            pan: .zero,
            anchor: pictureAnchor
        ),
            let projected = fit.projected(to: pointSize) else { return nil }
        let focus = carouselSplitFocusSlide.flatMap { (1...split.slideCount).contains($0) ? $0 : nil }
        return (projected.flippedFrame, split, focus)
    }

    /// Resolves the output folder for Carousel exports (both Multi-Slide and Split Panorama) honouring
    /// `ProjectExportDestination` (`Exports/<Project>/<name>-carousel/` for saved projects, `export-carousel/`
    /// beside source for scratch/besideSource, or a subfolder inside a chosen custom folder) (Plan 117 §2.2).
    func resolvedCarouselOutputFolder(for firstSource: URL, preferredSubfolderName: String) -> URL {
        let config = liveProjectExportConfiguration()
        let projectName = activeProject?.displayName ?? ProjectKind.mediaEdit.untitledName
        let packageURL = activeProject?.packageURL
        let isScratch = activeProject?.isScratch ?? true
        let resolved = CarouselBatchPlan.destinationDirectory(
            configuration: config,
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            firstSourceURL: firstSource,
            isBundledExample: isBundledExampleMedia(firstSource)
        )
        var directoryNames = ExportNames(reserving: reservedExportDestinations)
        if !isScratch, config.destination == .projectExportsFolder {
            // Saved project default already resolves to `Exports/<Project>/<Project>-carousel/`.
            return directoryNames.allocateDirectory(resolved)
        }
        return directoryNames.allocateDirectory(
            resolved.appending(path: preferredSubfolderName, directoryHint: .isDirectory)
        )
    }

    /// Enqueues a single-pass panoramic split export into a dedicated numbered subfolder honouring
    /// `ProjectExportDestination` and `Include Location (GPS)`.
    @discardableResult
    func enqueueCarouselSplit(for source: URL, preset: ExportTarget, location: Bool, directory: URL?) -> Bool {
        if exportPreparation != nil {
            status = "Already preparing an export."
            return false
        }
        let splitPreset: ExportTarget = (preset == .instagramPortrait) ? .instagramPortrait : .instagramFeed
        let slideCount = CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
            ? carouselSplitSlides
            : recommendedCarouselSplitSlides
        guard !GradeEngine.isVideo(source),
              CarouselSplitPlan.slideRange.contains(slideCount) else {
            status = "Split Panorama requires a still photo."
            return false
        }
        guard whenCameraTagsKnown([source], { [weak self] in
            self?.enqueueCarouselSplit(for: source, preset: splitPreset, location: location, directory: directory)
        }) else { return true }
        guard whenTextTokenMetadataKnown([source], { [weak self] in
            self?.enqueueCarouselSplit(for: source, preset: splitPreset, location: location, directory: directory)
        }) else { return true }

        let stem = source.deletingPathExtension().lastPathComponent
        let folder: URL
        if let directory {
            var names = ExportNames(reserving: reservedExportDestinations)
            folder = names.allocateDirectory(directory.appending(path: "\(stem)-carousel", directoryHint: .isDirectory))
        } else {
            folder = resolvedCarouselOutputFolder(for: source, preferredSubfolderName: "\(stem)-carousel")
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            status = error.localizedDescription
            return false
        }

        var slideNames = ExportNames(reserving: reservedExportDestinations)
        let outputs: [URL] = (1...slideCount).map { index in
            slideNames.allocateNumbered(in: folder, index: index, total: slideCount,
                                        stem: "\(stem)__\(splitPreset.rawValue)", ext: "jpg")
        }
        guard let primaryDestination = outputs.first else { return false }

        var decision = resolvedGrade(for: source)
        if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
        if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            decision.textTokenContext = textTokenContext(for: source)
        }

        var settings: [String: String] = [
            "carouselSlides": String(slideCount),
            "stripGPS": location ? "false" : "true",
        ]
        if carouselSplitAlignment != 0 {
            settings["carouselAlign"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), carouselSplitAlignment)
        }
        if !exportIncludeMetadata {
            settings["includeMetadata"] = "false"
        }
        if batchCarouselOptions.autoFit8MB {
            settings["autoFit8MB"] = "on"
        }

        let groupID = UUID()
        let job = AppExportJob(
            source: source,
            destination: primaryDestination,
            grade: decision,
            preset: splitPreset,
            aspect: .set,
            location: location,
            settings: settings,
            groupID: groupID,
            groupKind: .carousel,
            groupTitle: "\(stem) · \(slideCount)-Slide Split",
            groupDirectory: folder,
            carouselSplitOutputs: outputs,
            writeCaptionSidecar: exportWriteCaptionSidecar
        )
        exportJobs.append(job)
        trackQueuedExports([job])
        scheduleExports()
        status = "Queued \(slideCount)-slide panorama split · \(folder.lastPathComponent)"
        return true
    }

    /// Enqueues an ordered multi-item Carousel export into a unique subfolder honouring `ProjectExportDestination`
    /// and `Include Location (GPS)` (Plan 117 §2.2).
    @discardableResult
    func enqueueBatchCarousel(_ sources: [URL]) -> Bool {
        if exportPreparation != nil {
            status = "Already preparing an export."
            return false
        }
        guard let firstSource = sources.first else {
            status = "Select files to export."
            return false
        }
        guard whenCameraTagsKnown(sources, { [weak self] in
            self?.enqueueBatchCarousel(sources)
        }) else { return true }
        guard whenTextTokenMetadataKnown(sources, { [weak self] in
            self?.enqueueBatchCarousel(sources)
        }) else { return true }

        let baseName = (currentFolder?.lastPathComponent).flatMap { $0.isEmpty ? nil : $0 }
            ?? firstSource.deletingPathExtension().lastPathComponent
        let folder = resolvedCarouselOutputFolder(for: firstSource, preferredSubfolderName: "\(baseName)-carousel")

        var options = batchCarouselOptions
        options.includeLocation = exportLocation
        var extraSettings: [String: String] = [
            "stripGPS": exportLocation ? "false" : "true",
        ]
        if !exportIncludeMetadata {
            extraSettings["includeMetadata"] = "false"
        }
        let plan = CarouselBatchPlan.resolve(
            sources: sources,
            directory: folder,
            options: options,
            reserving: reservedExportDestinations,
            extraSettings: extraSettings
        )
        guard !plan.slides.isEmpty else {
            status = plan.skipped.first?.reason ?? "None of the selected files are compatible with \(options.frame.title)."
            return false
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            status = error.localizedDescription
            return false
        }

        let groupID = UUID()
        let slideCount = plan.slides.count
        let groupTitle = "Carousel · \(slideCount) \(slideCount == 1 ? "slide" : "slides") (\(options.frame.rawValue))"
        var pending: [AppExportJob] = []
        pending.reserveCapacity(slideCount)
        for slide in plan.slides {
            var decision = resolvedGrade(for: slide.source)
            if slide.source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
            if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                decision.textTokenContext = textTokenContext(for: slide.source)
            }
            let target = ExportTarget(rawValue: slide.preset) ?? .custom
            let aspect = ExportAspect(rawValue: slide.aspect) ?? .keep
            pending.append(AppExportJob(
                source: slide.source,
                destination: slide.destination,
                grade: decision,
                preset: target,
                aspect: aspect,
                location: options.includeLocation,
                settings: slide.settings,
                groupID: groupID,
                groupKind: .carousel,
                groupTitle: groupTitle,
                groupDirectory: folder,
                writeCaptionSidecar: exportWriteCaptionSidecar
            ))
        }

        exportJobs += pending
        trackQueuedExports(pending)
        scheduleExports()

        var notes: [String] = ["Queued \(pending.count)-slide carousel · \(folder.lastPathComponent)"]
        if !plan.skipped.isEmpty {
            notes.append("Skipped \(plan.skipped.count).")
        }
        if let warning = plan.warnings.first {
            notes.append(warning)
        }
        status = notes.joined(separator: " ")
        return true
    }

    /// Retries all failed or cancelled jobs belonging to an export group.
    func retryExportGroup(_ groupID: UUID) {
        let ids = exportJobs
            .filter { $0.groupID == groupID && [.failed, .cancelled].contains($0.status) && $0.grade != nil }
            .map(\.id)
        for id in ids {
            retryExport(id)
        }
    }

    /// Opens the exported carousel folder in Finder.
    func revealExportFolder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Inline Batch Carousel Ordering (`UX-251`)

    /// Active carousel slide order mode synced with Profile Grid's per-folder order store.
    var effectiveBatchCarouselOrderMode: BatchCarouselOrderMode {
        let stored = BatchApplySessionStore.shared.batchCarouselOrderMode
        if stored == .custom && hasCustomProfileGridOrder { return .custom }
        if stored == .profileGrid && hasCustomProfileGridOrder { return .profileGrid }
        if batchCarouselUseGridOrder && hasCustomProfileGridOrder { return .profileGrid }
        return .library
    }

    /// Updates the carousel order source picker (`Library Order | Profile Grid Order | Custom`).
    func setBatchCarouselOrderMode(_ mode: BatchCarouselOrderMode) {
        BatchApplySessionStore.shared.batchCarouselOrderMode = mode
        switch mode {
        case .library:
            batchCarouselUseGridOrder = false
        case .profileGrid, .custom:
            batchCarouselUseGridOrder = true
        }
    }

    /// Resolves ordered URLs for Batch Carousel export and the inline slide strip (`UX-251`).
    func orderedBatchCarouselTargets(from targets: [URL]) -> [URL] {
        _ = profileGridOrderRevision
        switch effectiveBatchCarouselOrderMode {
        case .library:
            return targets
        case .profileGrid, .custom:
            return ProfileGridLayout.ordered(targets, customOrder: libraryGlobal.profileGridOrder?[profileGridOrderKey])
        }
    }

    /// Moves `source` to `destinationIndex` inside `currentOrder`, persisting to the shared per-folder
    /// Profile Grid order store so Carousel and Profile Grid always stay in sync (`UX-251`).
    func reorderBatchCarouselSlides(from currentOrder: [URL], moving source: URL, toIndex destinationIndex: Int) {
        guard let oldIndex = currentOrder.firstIndex(of: source) else { return }
        let clampedIndex = min(max(0, destinationIndex), max(0, currentOrder.count - 1))
        guard oldIndex != clampedIndex else { return }
        var reordered = currentOrder
        let moved = reordered.remove(at: oldIndex)
        reordered.insert(moved, at: clampedIndex)

        // Merge reordered slides ahead of any remaining folder custom entries so Profile Grid stays consistent.
        let existingKeys = libraryGlobal.profileGridOrder?[profileGridOrderKey] ?? []
        let movedKeySet = Set(reordered.map { LibraryPathKey.normalizedFilePath($0.path) })
        let tail = existingKeys.filter { !movedKeySet.contains(LibraryPathKey.normalizedFilePath($0)) }
        var orders = libraryGlobal.profileGridOrder ?? [:]
        orders[profileGridOrderKey] = reordered.map { LibraryPathKey.normalizedFilePath($0.path) } + tail
        libraryGlobal.profileGridOrder = orders
        pendingLibraryMutations.profileGridOrder = .some(libraryGlobal.profileGridOrder)
        profileGridOrderRevision += 1
        batchCarouselUseGridOrder = true
        BatchApplySessionStore.shared.batchCarouselOrderMode = .custom
        scheduleLibraryWrite()
    }

    /// Restores library order for both Batch Carousel and Profile Grid (`UX-251`).
    func resetBatchCarouselOrderToLibrary() {
        resetProfileGridOrder()
        batchCarouselUseGridOrder = false
        BatchApplySessionStore.shared.batchCarouselOrderMode = .library
    }
}
