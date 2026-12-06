import AppKit
import CoreGraphics
import Foundation
import LuttyCore
import SwiftUI

enum BatchExportMode: String, CaseIterable, Identifiable {
    case files = "Files"
    case exportSet = "Export Set"
    case carousel = "Carousel"

    var id: Self { self }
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
    /// True when the current Export preset and selected still support panoramic Carousel Split.
    var isCarouselSplitSupported: Bool {
        exportMediaMode == .photo
            && !isVideo
            && selectedUserExportPresetID == nil
            && (exportTarget == .instagramFeed || exportTarget == .instagramPortrait)
    }

    /// True when Carousel Split is both supported and enabled (`2...5` slides).
    var isCarouselSplitActive: Bool {
        isCarouselSplitSupported && CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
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
        let slideHeight = exportTarget == .instagramPortrait ? 1440 : 1350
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
        let slideHeight = exportTarget == .instagramPortrait ? 1440 : 1350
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

    /// Default root folder for Batch Carousel subfolders (`export-carousel` beside source, or in Documents for samples).
    func defaultCarouselExportRoot(for source: URL) -> URL {
        let parent = source.deletingLastPathComponent()
        if source.path.hasPrefix((Bundle.main.resourceURL?.path ?? "\u{0}") + "/") {
            return URL.documentsDirectory.appending(path: "export-carousel", directoryHint: .isDirectory)
        }
        return parent.appending(path: "export-carousel", directoryHint: .isDirectory)
    }

    /// Enqueues a single-pass panoramic split export into a dedicated numbered subfolder.
    @discardableResult
    func enqueueCarouselSplit(for source: URL, preset: ExportTarget, location: Bool, directory: URL?) -> Bool {
        if exportPreparation != nil {
            status = "Already preparing an export."
            return false
        }
        guard !GradeEngine.isVideo(source),
              preset == .instagramFeed || preset == .instagramPortrait,
              CarouselSplitPlan.slideRange.contains(carouselSplitSlides) else {
            status = "Carousel split requires a still photo with Instagram Feed (4:5) or (3:4)."
            return false
        }
        guard whenCameraTagsKnown([source], { [weak self] in
            self?.enqueueCarouselSplit(for: source, preset: preset, location: location, directory: directory)
        }) else { return true }
        guard whenTextTokenMetadataKnown([source], { [weak self] in
            self?.enqueueCarouselSplit(for: source, preset: preset, location: location, directory: directory)
        }) else { return true }

        let baseDirectory = directory ?? defaultExportDirectory(for: source, batch: false)
        let stem = source.deletingPathExtension().lastPathComponent
        var names = ExportNames(reserving: reservedExportDestinations)
        let folder = names.allocateDirectory(baseDirectory.appending(path: "\(stem)__carousel", directoryHint: .isDirectory))
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            status = error.localizedDescription
            return false
        }

        let slideCount = carouselSplitSlides
        var slideNames = ExportNames(reserving: reservedExportDestinations)
        let outputs: [URL] = (1...slideCount).map { index in
            slideNames.allocateNumbered(in: folder, index: index, total: slideCount,
                                        stem: "\(stem)__\(preset.rawValue)", ext: "jpg")
        }
        guard let primaryDestination = outputs.first else { return false }

        var decision = resolvedGrade(for: source)
        if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
        if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
            decision.textTokenContext = textTokenContext(for: source)
        }

        let settings = exportSettings(for: source)
        let groupID = UUID()
        let job = AppExportJob(
            source: source,
            destination: primaryDestination,
            grade: decision,
            preset: preset,
            aspect: exportAspect,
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
        status = "Queued \(slideCount)-slide carousel split · \(folder.lastPathComponent)"
        return true
    }

    /// Enqueues an ordered multi-item Batch Carousel export into a unique subfolder.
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

        let root = defaultCarouselExportRoot(for: firstSource)
        let baseName = (currentFolder?.lastPathComponent).flatMap { $0.isEmpty ? nil : $0 }
            ?? firstSource.deletingPathExtension().lastPathComponent
        var directoryNames = ExportNames(reserving: reservedExportDestinations)
        let folder = directoryNames.allocateDirectory(root.appending(path: "\(baseName)-carousel", directoryHint: .isDirectory))

        let plan = CarouselBatchPlan.resolve(
            sources: sources,
            directory: folder,
            options: batchCarouselOptions,
            reserving: reservedExportDestinations
        )
        guard !plan.slides.isEmpty else {
            status = plan.skipped.first?.reason ?? "None of the selected files are compatible with \(batchCarouselOptions.frame.title)."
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
        let groupTitle = "Carousel · \(slideCount) \(slideCount == 1 ? "slide" : "slides") (\(batchCarouselOptions.frame.rawValue))"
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
                location: batchCarouselOptions.includeLocation,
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
