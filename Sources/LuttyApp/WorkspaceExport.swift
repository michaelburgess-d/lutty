import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Export: the preview plan, the export queue, scheduling and job progress.
@MainActor
extension Workspace {
    func refreshExportPreview() async {
        let key = exportPreviewKey
        guard let key, let selection, key.source == selection else {
            exportPreviewPlan = nil
            exportPreviewSource = nil
            return
        }
        if exportPreviewSource != key.source {
            exportPreviewPlan = nil
            exportPreviewSource = nil
        }
        let settings = exportSettings(for: selection)
        let presetID = activeExportPresetID
        do {
            let options = try ProductionExport.outputExtensions(source: selection, preset: presetID, settings: settings)
            guard let ext = options.first else {
                exportPreviewPlan = nil
                exportPreviewSource = nil
                return
            }
            let plan = try await ProductionExport.plan(source: selection, grade: grade,
                destination: URL(fileURLWithPath: "/preview").appendingPathExtension(ext),
                preset: presetID, aspect: exportAspect.rawValue, settings: settings)
            if !Task.isCancelled, exportPreviewKey == key {
                exportPreviewPlan = plan
                exportPreviewSource = key.source
            }
        } catch where !Task.isCancelled {
            exportPreviewPlan = nil
            exportPreviewSource = nil
            status = error.localizedDescription
        } catch {}
    }

    var mainExportDestination: URL? {
        exportDirectory ?? selection.map { defaultExportDirectory(for: $0, batch: false) }
    }

    func chooseExportFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.directoryURL = exportDirectory ?? currentFolder ?? selection?.deletingLastPathComponent()
        if panel.runModal() == .OK { exportDirectory = panel.url }
    }

    func defaultExportDirectory(for source: URL, batch: Bool) -> URL {
        let parent = source.deletingLastPathComponent()
        if source.path.hasPrefix((Bundle.main.resourceURL?.path ?? "\u{0}") + "/") {
            return URL.documentsDirectory.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
        }
        return parent.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
    }

    func exportUnavailableReason(
        preset: ExportTarget,
        scope: AppExportScope,
        ignoreSelectedUserPreset: Bool = false
    ) -> String? {
        guard let selection else { return "Select media to export." }
        let activeUserPreset = (!ignoreSelectedUserPreset && preset == exportTarget) ? selectedUserExportPreset : nil
        let effectiveTarget = activeUserPreset.flatMap { ExportTarget(rawValue: $0.basePreset) } ?? preset
        let effectiveID = activeUserPreset?.id ?? preset.rawValue
        let effectiveTitle = activeUserPreset?.name ?? preset.title

        if isCarouselSplitActive && preset == exportTarget && activeUserPreset == nil && scope != .current {
            return "Carousel split exports the current still photo. Choose Current Media under Media scope."
        }
        // Selected Media is the one selection, which a plain click no longer fills.
        if scope == .selected, batchSelection.isEmpty { return "Select files to export, or choose Current Media." }
        if scope == .picked, !media.contains(where: { workflow.mark(for: $0) == .pick }) {
            return "Mark files Pick to export them, or choose another scope."
        }
        let scoped: [URL] = switch scope {
        case .current: [selection]
        case .selected: media.filter { batchSelection.contains($0) }
        case .filtered: visibleMedia
        case .picked: media.filter { workflow.mark(for: $0) == .pick }
        }
        if !scoped.isEmpty, exportMediaIncompatibleCount(for: effectiveID, in: scoped) == scoped.count {
            if let activeUserPreset {
                let kindLabel = activeUserPreset.mediaKind == .video ? "video" : "photos"
                return "\"\(activeUserPreset.name)\" exports \(kindLabel) only."
            }
            if preset == .instagramReel {
                return "Instagram Reel exports video only. Choose Instagram Story or Instagram Feed for photos."
            }
            if preset == .instagramPortrait {
                return "Instagram Feed (3:4) exports photos only. Choose Instagram Feed (4:5) or Instagram Reel for video."
            }
            if preset.supports(.photo) && !preset.supports(.video) {
                return "\(effectiveTitle) exports photos only. Switch to Video for video clips."
            }
            if preset.supports(.video) && !preset.supports(.photo) {
                return "\(effectiveTitle) exports video only. Switch to Photo for still photos."
            }
        }
        if !ignoreSelectedUserPreset, preset == exportTarget, !scoped.isEmpty {
            let hasVideo = scoped.contains { GradeEngine.isVideo($0) }
            let hasStill = scoped.contains { !GradeEngine.isVideo($0) }
            if exportMediaMode == .video && !hasVideo {
                return "Switch to Photo or select a video clip to export."
            }
            if exportMediaMode == .photo && !hasStill && effectiveTarget != .posterFrame {
                return "Switch to Video or select a photo to export."
            }
        }
        guard !outputsStillInExportInspector, deliveryBudget.enabled else { return nil }
        let hasScopedVideo = scoped.contains { GradeEngine.isVideo($0) } && effectiveTarget != .posterFrame
        guard hasScopedVideo else { return nil }
        guard deliveryBudget.targetBytes != nil else { return "Set a delivery size target." }
        return nil
    }

    @discardableResult
    func export(scope requestedScope: AppExportScope? = nil) -> Bool {
        let scope = requestedScope ?? exportScope
        if let reason = exportUnavailableReason(preset: exportTarget, scope: scope) {
            status = reason
            return false
        }
        guard let selection else { return false }
        let tutorialSource: URL?
        if tutorials.expected == .export {
            guard tutorials.run?.pendingExport == nil else {
                status = "Wait for the tutorial export to finish."
                return false
            }
            guard let source = tutorials.run?.source, selection == source, scope == .current else {
                status = "Choose Current Media under Media scope to export the sample."
                tutorials.exportFailed(status)
                return false
            }
            tutorialSource = source
        } else {
            tutorialSource = nil
        }
        let sources: [URL]
        switch scope {
        case .current: sources = [selection]
        case .selected: sources = media.filter { batchSelection.contains($0) }
        case .filtered: sources = visibleMedia
        case .picked: sources = media.filter { workflow.mark(for: $0) == .pick }
        }
        if isCarouselSplitActive && scope == .current && tutorialSource == nil {
            return enqueueCarouselSplit(for: selection, preset: exportTarget, location: exportLocation,
                                        directory: exportDirectory)
        }
        return enqueueExports(sources, preset: activeExportBaseTarget, aspect: exportAspect, location: exportLocation,
                              batch: false, tutorialSource: tutorialSource, userPreset: selectedUserExportPreset)
    }

    func enqueueQuickExport(source: URL, configuration: QuickExportConfiguration) -> Bool {
        if let destination = configuration.destination,
           (try? QuickExportValidation.validateDestination(destination, allowCreatableParent: false)) == nil {
            return false
        }
        if configuration.isExportSet, let members = configuration.exportSetMembers, !members.isEmpty {
            let set = ExportSet(name: configuration.exportSetName ?? "Export Set", members: members)
            return enqueueExportSet(set, sources: [source], batch: false, quick: configuration)
        }
        guard let aspect = ExportAspect(rawValue: configuration.aspect) else { return false }
        if configuration.preset.hasPrefix(UserExportPreset.idPrefix) {
            guard let saved = UserExportPresetStore.shared.preset(id: configuration.preset) else {
                status = "The saved quick export preset is no longer available."
                return false
            }
            let baseTarget = ExportTarget(rawValue: saved.basePreset)
                ?? (saved.mediaKind == .video ? .customVideo : .customPhoto)
            return enqueueExports([source], preset: baseTarget, aspect: aspect, location: configuration.location,
                                  batch: false, quick: configuration, userPreset: saved)
        }
        guard let preset = ExportTarget(rawValue: configuration.preset) else { return false }
        return enqueueExports([source], preset: preset, aspect: aspect, location: configuration.location,
                              batch: false, quick: configuration)
    }

    /// Batch's Export N: every selected file, including files the filters hide, with its committed edits. Nothing
    /// is applied at export time; Batch's Apply section commits edits first, so the preview shows what exports.
    func exportBatch() {
        let sources = LibrarySelection.ordered(batchSelection, shown: visibleMedia, library: media)
        // The Batch tutorial's last step waits for every queued job, so it must export its samples once.
        let guided = tutorials.expected == .batchExport
        if guided {
            guard tutorials.run?.isWaiting == false else {
                status = "Wait for the tutorial export to finish."
                return
            }
            guard tutorials.includesTutorialSamples(sources) else {
                status = "Select the highlighted samples, then click Export again."
                tutorials.exportFailed(status)
                return
            }
            enqueueExports(sources, preset: batchTarget, aspect: .keep,
                           location: batchTarget.defaultIncludeLocation, batch: true,
                           tutorialBatch: true)
            return
        }
        if batchExportMode == .carousel {
            let ordered = (batchCarouselUseGridOrder && hasCustomProfileGridOrder)
                ? ProfileGridLayout.ordered(sources, customOrder: libraryGlobal.profileGridOrder?[profileGridOrderKey])
                : sources
            _ = enqueueBatchCarousel(ordered)
            return
        }
        if batchExportMode == .exportSet {
            exportBatchSet()
            return
        }
        _ = exportBatchFilesMixed(sources: sources)
    }

    var reservedExportDestinations: [URL] {
        reservedExportDestinations(excludingJobID: nil)
    }

    func reservedExportDestinations(excludingJobID: UUID?) -> [URL] {
        let activeJobOutputs = exportJobs.filter {
            [.waiting, .rendering].contains($0.status) && $0.id != excludingJobID
        }.flatMap { job -> [URL] in
            var urls = job.carouselSplitOutputs.isEmpty ? [job.destination] : job.carouselSplitOutputs
            if job.exportCover && job.preset == .instagramReel && GradeEngine.isVideo(job.source) {
                urls.append(ReelCover.coverDestination(for: job.destination))
            }
            return urls
        }
        return activeJobOutputs + Array(activeCoverExportDestinations)
    }

    @discardableResult
    /// Queues each source with its committed edits. Batch exports use Batch's preset and custom settings.
    func enqueueExports(_ sources: [URL], preset: ExportTarget, aspect: ExportAspect,
                                location: Bool, batch: Bool, quick: QuickExportConfiguration? = nil,
                                tutorialSource: URL? = nil, tutorialBatch: Bool = false,
                                userPreset: UserExportPreset? = nil) -> Bool {
        if exportPreparation != nil {
            status = "Already preparing an export."
            return false
        }
        if let tutorialSource, tutorials.run?.source == tutorialSource, tutorials.run?.pendingExport != nil {
            return false
        }
        // A clip that was never opened takes its camera's log tag as its default input, as the viewer would.
        guard whenCameraTagsKnown(sources, { [weak self] in
            self?.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: batch, quick: quick,
                                 tutorialSource: tutorialSource, tutorialBatch: tutorialBatch, userPreset: userPreset)
        }) else { return true }
        guard whenTextTokenMetadataKnown(sources, { [weak self] in
            self?.enqueueExports(sources, preset: preset, aspect: aspect, location: location, batch: batch, quick: quick,
                                 tutorialSource: tutorialSource, tutorialBatch: tutorialBatch, userPreset: userPreset)
        }) else { return true }
        let overrideDirectory = batch ? nil : (quick == nil ? exportDirectory : quick?.destination)
        let effectivePresetID = userPreset?.id ?? preset.rawValue
        let effectivePresetTitle = userPreset?.name ?? preset.title
        let filenameSlug = Self.exportPresetFilenameSlug(effectivePresetID)
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []
        for source in sources {
            do {
                let directory = overrideDirectory ?? defaultExportDirectory(for: source, batch: batch)
                var settings = batch
                    ? (preset.isCustomPreset ? batchCustomExport.settings(video: GradeEngine.isVideo(source)) : [:])
                    : (quick?.settings(for: source) ?? exportSettings(for: source, includeCarouselSplit: false))
                settings.removeValue(forKey: "carouselSlides")
                settings.removeValue(forKey: "carouselAlign")
                let formats = try ProductionExport.outputExtensions(source: source, preset: effectivePresetID, settings: settings)
                guard !formats.isEmpty else {
                    skipped.append("\(source.lastPathComponent) is incompatible with \(effectivePresetTitle).")
                    continue
                }
                if !preparedFolders.contains(directory) {
                    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                    preparedFolders.insert(directory)
                }
                var decision = resolvedGrade(for: source)
                if source != selection || loadedAutoKey != autoKey { decision.autoAdjustment = nil }
                if decision.textOverlays.contains(where: { TextTokens.containsTokens($0.content) }) {
                    decision.textTokenContext = textTokenContext(for: source)
                }
                let includeCover = !batch && preset == .instagramReel && GradeEngine.isVideo(source) && exportReelCover
                for ext in formats {
                    let stem = source.deletingPathExtension().lastPathComponent + "__" + filenameSlug
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    let batchConform = (batch && GradeEngine.isVideo(source)) ? batchConformHighFPS.frameRate : nil
                    pending.append(AppExportJob(source: source, destination: destination, grade: decision, preset: preset,
                                                aspect: aspect, location: location, settings: settings,
                                                conformHighFPS: batchConform,
                                                exportCover: includeCover, writeCaptionSidecar: exportWriteCaptionSidecar,
                                                userPresetID: userPreset?.id, userPresetTitle: userPreset?.name))
                }
            } catch {
                skipped.append("\(source.lastPathComponent) · \(error.localizedDescription)")
            }
        }
        guard let firstJob = pending.first else {
            status = skipped.first ?? "Select media to export."
            if let tutorialSource, tutorials.run?.source == tutorialSource { tutorials.exportFailed(status) }
            if tutorialBatch { tutorials.exportFailed(status) }
            return false
        }
        if !batch && quick == nil {
            workflow.lastExport = QuickExportConfiguration(preset: effectivePresetID, aspect: aspect.rawValue,
                location: location, settings: firstJob.settings, destination: overrideDirectory,
                stillSettings: exportSettings(video: false, includeCarouselSplit: false),
                videoSettings: exportSettings(video: true, includeCarouselSplit: false))
        }
        exportJobs += pending
        if let tutorialSource, let job = pending.first(where: { $0.source == tutorialSource }) {
            tutorials.exportQueued(job)
        }
        if tutorialBatch { tutorials.exportsQueued(pending) }
        trackQueuedExports(pending)
        scheduleExports()
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        } else if let quick {
            let outputFolder = quick.destination ?? defaultExportDirectory(for: firstJob.source, batch: false)
            status = "Queued \(effectivePresetTitle) · \(outputFolder.lastPathComponent)"
        }
        return true
    }

    func exportSettings(for source: URL, includeCarouselSplit: Bool = true) -> [String: String] {
        let isVideo = GradeEngine.isVideo(source)
        var settings = exportSettings(video: isVideo, includeCarouselSplit: includeCarouselSplit)
        if activeExportBaseTarget == .posterFrame && isVideo && source == selection {
            let time = playhead.isFinite ? max(0, playhead) : 0
            settings["time"] = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), time)
        }
        return settings
    }

    func exportSettings(video: Bool, includeCarouselSplit: Bool = true) -> [String: String] {
        let target = activeExportBaseTarget
        let isUserPreset = selectedUserExportPreset != nil
        let appliesVideoTargetSize = video && target != .posterFrame
        var settings = appliesVideoTargetSize ? deliveryBudget.settings(forVideo: true) : [:]
        if exportAspect == .keep && exportFill != .color {
            settings["fill"] = exportFill.rawValue
            if exportFill == .matte {
                settings["matteWidth"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), exportMatteWidth)
                settings["matteColor"] = exportMatteColor
            }
        } else if exportAspect == .keep && exportFillColor != "000000" {
            settings["fillColor"] = exportFillColor
        }
        let outputsStill = !video || target == .posterFrame
        if !exportLocation {
            settings["stripGPS"] = "true"
        } else if isUserPreset {
            settings["stripGPS"] = "false"
        }
        if outputsStill {
            if !exportIncludeMetadata {
                settings["includeMetadata"] = "false"
            } else if isUserPreset {
                settings["includeMetadata"] = "true"
            }
            if let dpi = exportDPI, target != .custom, target != .customPhoto {
                settings["dpi"] = String(dpi)
            }
        }
        switch target {
        case .highDefVideo:
            if highDefCodec != "prores" || isUserPreset { settings["codec"] = highDefCodec }
            if video && (highDefDynamicRange != .sdr || isUserPreset) {
                settings["dynamicRange"] = highDefDynamicRange.rawValue
            }
        case .highDefImage:
            if !video && (highDefColorSpace != .sRGB || isUserPreset) {
                settings["colorSpace"] = highDefColorSpace.rawValue
            }
        case .instagramReel:
            if video {
                if instagramReelDynamicRange == .hlg {
                    settings["dynamicRange"] = DynamicRange.hlg.rawValue
                    settings["codec"] = MediaFormats.VideoCodec.hevc10.rawValue
                } else if isUserPreset {
                    settings["dynamicRange"] = DynamicRange.sdr.rawValue
                    settings["codec"] = "h264"
                }
            }
        case .verticalHD:
            if video {
                if verticalHDCodec != "h264" || isUserPreset {
                    settings["codec"] = verticalHDCodec
                }
                if verticalHDCodec == MediaFormats.VideoCodec.hevc10.rawValue && verticalHDDynamicRange == .hlg {
                    settings["dynamicRange"] = DynamicRange.hlg.rawValue
                } else if isUserPreset {
                    settings["dynamicRange"] = DynamicRange.sdr.rawValue
                }
            }
        case .instagramFeed, .instagramPortrait, .instagramSquare, .instagramStory:
            if !video && instagramStillAutoFit {
                settings["targetBytes"] = String(InstagramPreflight.stillAutoFitTargetBytes)
            }
            if includeCarouselSplit && !video && isCarouselSplitActive && (target == .instagramFeed || target == .instagramPortrait) {
                settings["carouselSlides"] = String(carouselSplitSlides)
                if carouselSplitAlignment != 0 {
                    settings["carouselAlign"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), carouselSplitAlignment)
                }
            }
        case .print4x6, .print5x7, .print8x10, .printA4:
            if !video {
                let effectiveFormat = printFormatOverride ?? target.defaultPrintFormat
                if let override = printFormatOverride {
                    settings["format"] = override.rawValue
                } else if isUserPreset {
                    settings["format"] = effectiveFormat.rawValue
                }
                if effectiveFormat == .tiff && (printBitDepth != 16 || isUserPreset) {
                    settings["bitDepth"] = String(printBitDepth)
                }
                if printOrientation != "auto" || isUserPreset {
                    settings["orientation"] = printOrientation
                }
                if printColorSpace != .sRGB || isUserPreset {
                    settings["colorSpace"] = printColorSpace.rawValue
                }
            }
        case .portfolio4K:
            if !video {
                if portfolioFormat != .jpeg || isUserPreset {
                    settings["format"] = portfolioFormat.rawValue
                }
                if portfolioColorSpace != .displayP3 || isUserPreset {
                    settings["colorSpace"] = portfolioColorSpace.rawValue
                }
            }
        case .pngAlpha:
            if !video {
                if pngAlphaBitDepth != 8 || isUserPreset {
                    settings["bitDepth"] = String(pngAlphaBitDepth)
                }
                if pngAlphaColorSpace != .displayP3 || isUserPreset {
                    settings["colorSpace"] = pngAlphaColorSpace.rawValue
                }
            }
        case .archivalTIFF:
            if !video {
                if archivalTIFFCompression != "lzw" || isUserPreset {
                    settings["compression"] = archivalTIFFCompression
                }
                if archivalTIFFColorSpace != .displayP3 || isUserPreset {
                    settings["colorSpace"] = archivalTIFFColorSpace.rawValue
                }
            }
        case .hdrHEIF:
            if !video {
                let trimmed = hdrHEIFQuality.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty, trimmed != "0.9" || isUserPreset {
                    settings["quality"] = trimmed
                }
                if hdrHEIFColorSpace != .displayP3 || isUserPreset {
                    settings["colorSpace"] = hdrHEIFColorSpace.rawValue
                }
            }
        case .custom, .customPhoto, .customVideo:
            let matchesMedia = target == .custom || (target == .customPhoto && !video) || (target == .customVideo && video)
            if matchesMedia {
                settings.merge(customExport.settings(video: video, targetSize: video && deliveryBudget.enabled)) { _, custom in custom }
            }
        default:
            break
        }
        return settings
    }

    func scheduleExports() {
        let active = exportJobs.filter { exportTasks[$0.id] != nil }
        var stills = active.filter { !GradeEngine.isVideo($0.source) }.count
        var video = active.contains { GradeEngine.isVideo($0.source) }
        for index in exportJobs.indices where exportJobs[index].status == .waiting {
            if video && stills >= 2 { break }
            let job = exportJobs[index]
            guard let grade = job.grade else {
                // Only a finished row releases its grade; a waiting row without one cannot be rendered.
                exportJobs[index].status = .failed
                exportJobs[index].error = "This export can no longer be rendered. Export it again."
                if job.isExportSetGroup, let groupID = job.groupID {
                    syncExportGroupBackgroundJob(groupID, failureDetail: exportJobs[index].error)
                } else {
                    jobs.finish(job.id, state: .failed, detail: exportJobs[index].error)
                }
                continue
            }
            let storage = ExportFailure.Storage(destination: job.destination)
            let retry = exportSpaceRetries[job.id] ?? []
            if storage.isPaused(in: pausedExportVolumes, retrying: retry) {
                if job.isExportSetGroup, let groupID = job.groupID {
                    syncExportGroupBackgroundJob(groupID, activeDetail: "Waiting for storage space")
                } else {
                    jobs.update(job.id, detail: "Waiting for storage space")
                }
                continue
            }
            if activeExportStorage.contains(where: { activeID, activeStorage in
                storage.conflicts(with: activeStorage, retrying: retry, otherRetry: exportSpaceRetries[activeID] ?? [])
            }) { continue }
            if GradeEngine.isVideo(job.source) {
                if video { continue }
                video = true
            } else {
                if stills >= 2 { continue }
                stills += 1
            }
            activeExportStorage[job.id] = storage
            exportJobs[index].status = .rendering
            if job.isExportSetGroup, let groupID = job.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: "Preparing export")
            } else {
                jobs.run(job.id, detail: "Preparing export")
            }
            let profile = LuttyProfiler.active
            let trace = profile?.begin("export.start", page: page.automationName, outcome: job.effectivePresetID)
            exportTasks[job.id] = Task.detached(priority: .userInitiated) { [weak self] in
                // A published export is a success even if cancelled afterwards. Anything an interrupted export
                // may have left keeps its reason and location, and a file-system failure keeps its cause, even
                // when a cancellation was pending; only a clean cancellation is reported as cancelled.
                // Set only when this attempt returned, so a failed or cancelled attempt has none to publish.
                var warnings: [String] = []
                var coverOutput: URL?
                let outcome = await ExportJobOutcome.run(destination: job.destination, scratch: storage.scratchParent) {
                    if !job.carouselSplitOutputs.isEmpty {
                        let result = try await ProductionExport.runCarouselSplitVerified(
                            source: job.source, grade: grade, destinations: job.carouselSplitOutputs,
                            preset: job.effectivePresetID, aspect: job.aspect.rawValue,
                            includeLocation: job.location, settings: job.settings
                        ) { [weak self] progress in
                            await self?.reportExportProgress(progress, id: job.id)
                        }
                        warnings = result.warnings
                    } else {
                        var exportGrade = grade
                        if let conformTarget = job.conformHighFPS,
                           GradeEngine.isVideo(job.source),
                           !exportGrade.timeline.hasRetimeEdits {
                            let prepared = try? await MediaFormats.prepareVideoWithWarnings(job.source)
                            let asset = prepared?.makeAsset(preciseTiming: true) ?? AVURLAsset(url: job.source)
                            if let track = try? await asset.loadTracks(withMediaType: .video).first {
                                let fps = Double((try? await track.load(.nominalFrameRate)) ?? 0)
                                let minFrame = try? await track.load(.minFrameDuration)
                                let sourceLength = try? await asset.load(.duration)
                                if fps >= HighFPSConform.minimumSourceFPS,
                                   let sourceLength, sourceLength.isNumeric, sourceLength > .zero {
                                    let oldTimeline = exportGrade.timeline
                                    if exportGrade.timeline.conform(
                                        sourceFPS: fps,
                                        sourceFrameDuration: (minFrame?.isNumeric == true && minFrame! > .zero) ? minFrame : nil,
                                        to: conformTarget,
                                        sourceDuration: sourceLength
                                    ), exportGrade.textOverlays.contains(where: { $0.start != nil || $0.end != nil }) {
                                        let map = TimelineRetimingMap(from: oldTimeline, to: exportGrade.timeline,
                                                                      sourceDuration: sourceLength)
                                        exportGrade.textOverlays = map.remap(exportGrade.textOverlays)
                                    }
                                }
                            }
                        }
                        let result = try await ProductionExport.runVerified(
                            source: job.source, grade: exportGrade, destination: job.destination, preset: job.effectivePresetID,
                            aspect: job.aspect.rawValue, includeLocation: job.location, settings: job.settings,
                            onStaged: { [weak self] file in
                                if !retry.isEmpty { await self?.resumeExportScratch(job.id, at: file) }
                            }
                        ) { [weak self] progress in
                                await self?.reportExportProgress(progress, id: job.id)
                            }
                        warnings = result.warnings
                        if job.exportCover && job.preset == .instagramReel && GradeEngine.isVideo(job.source) {
                            let coverDest: URL? = await MainActor.run { [weak self] in
                                guard let self else { return nil }
                                let dest = ReelCover.coverDestination(
                                    for: job.destination,
                                    reserving: self.reservedExportDestinations(excludingJobID: job.id)
                                )
                                self.activeCoverExportDestinations.insert(dest)
                                return dest
                            }
                            if let coverDest {
                                defer {
                                    Task { @MainActor [weak self] in
                                        self?.activeCoverExportDestinations.remove(coverDest)
                                    }
                                }
                                do {
                                    let cover = try await ReelCover.exportCover(
                                        from: job.source, grade: exportGrade, to: coverDest,
                                        preset: job.effectivePresetID, aspect: job.aspect.rawValue,
                                        includeLocation: job.location, settings: job.settings
                                    )
                                    coverOutput = cover.destination
                                    warnings.append(contentsOf: cover.warnings)
                                } catch {
                                    warnings.append("Cover export failed: \(error.localizedDescription)")
                                }
                            }
                        }
                    }
                }
                profile?.record("export.end", trace: trace, since: trace, outcome: String(describing: outcome.state))
                let published = outcome.state == .done ? warnings : []
                let publishedCover = outcome.state == .done ? coverOutput : nil
                await self?.finishExport(job.id, outcome, warnings: published, coverOutput: publishedCover)
            }
        }
        exporting = !exportTasks.isEmpty
    }

    func trackQueuedExports(_ exports: [AppExportJob]) {
        jobs.queue(exports.map {
            let title = (!$0.carouselSplitOutputs.isEmpty ? $0.groupTitle : nil) ?? $0.destination.lastPathComponent
            return BackgroundJob(id: $0.id, title: title,
                                 kind: .export, state: .queued, detail: $0.effectivePresetTitle)
        }) { [weak self] id in
            self?.cancelExport(id)
        }
    }

    private func reportExportProgress(_ progress: ProductionExport.Progress, id: UUID) {
        let detail: String
        switch progress {
        case let .analysing(fraction):
            let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
            exportJobProgress[id] = clamped
            detail = "Analysing motion"
            if let job = exportJobs.first(where: { $0.id == id }), job.isExportSetGroup, let groupID = job.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: detail)
            } else {
                jobs.updateFraction(id, fraction: clamped, detail: detail)
            }
            return
        case .encoding(let fraction):
            let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
            exportJobProgress[id] = clamped
            detail = "Encoding video"
            if let job = exportJobs.first(where: { $0.id == id }), job.isExportSetGroup, let groupID = job.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: detail)
            } else {
                jobs.updateFraction(id, fraction: clamped, detail: detail)
            }
            return
        case .finalizing: detail = "Finishing video"
        case .remuxing: detail = "Packaging MKV"
        case .retrying: detail = "Adjusting export to fit target size"
        }
        if let job = exportJobs.first(where: { $0.id == id }), job.isExportSetGroup, let groupID = job.groupID {
            syncExportGroupBackgroundJob(groupID, activeDetail: detail)
        } else {
            jobs.run(id, detail: detail)
        }
    }

    func cancelExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        let exportSetGroupID = exportJobs[index].isExportSetGroup ? exportJobs[index].groupID : nil
        if exportJobs[index].status == .waiting {
            exportJobs[index].status = .cancelled
            exportJobProgress[id] = nil
            exportSpaceRetries[id] = nil
            if let exportSetGroupID {
                syncExportGroupBackgroundJob(exportSetGroupID)
            } else {
                jobs.finish(id, state: .cancelled)
            }
            trimExportHistory()
        } else if let task = exportTasks[id] {
            if exportSetGroupID == nil { jobs.markCancelRequested(id) }
            task.cancel()
        }
    }

    func retryExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(exportJobs[index].status), exportJobs[index].grade != nil else { return }
        var names = ExportNames(reserving: reservedExportDestinations)
        if !exportJobs[index].carouselSplitOutputs.isEmpty {
            let previousFolder = exportJobs[index].groupDirectory ?? exportJobs[index].destination.deletingLastPathComponent()
            let folder = names.allocateDirectory(previousFolder)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            } catch {
                status = error.localizedDescription
                return
            }
            let total = exportJobs[index].carouselSplitOutputs.count
            let slug = Self.exportPresetFilenameSlug(exportJobs[index].effectivePresetID)
            let stem = exportJobs[index].source.deletingPathExtension().lastPathComponent + "__" + slug
            let outputs = (1...total).map { slideIndex in
                names.allocateNumbered(in: folder, index: slideIndex, total: total, stem: stem, ext: "jpg")
            }
            exportJobs[index].carouselSplitOutputs = outputs
            exportJobs[index].groupDirectory = folder
            exportJobs[index].destination = outputs[0]
        } else {
            let path = names.allocate(exportJobs[index].destination)
            exportJobs[index].destination = path
        }
        let path = exportJobs[index].destination
        let storage = ExportFailure.Storage(destination: path)
        exportSpaceRetries[id] = storage.pauses(in: pausedExportVolumes)
        exportJobProgress[id] = nil
        exportJobs[index].status = .waiting
        exportJobs[index].error = nil
        exportJobs[index].remaining = nil
        if exportJobs[index].isExportSetGroup, let groupID = exportJobs[index].groupID {
            ensureExportGroupBackgroundJob(groupID)
            syncExportGroupBackgroundJob(groupID, allowFractionDecrease: true)
        } else {
            trackQueuedExports([exportJobs[index]])
        }
        scheduleExports()
    }

    var hasPendingExports: Bool {
        !exportTasks.isEmpty || exportPreparation != nil || exportJobs.contains { $0.status == .waiting }
            || (unifyLoaded && unify.hasActiveWork)
    }

    /// Wait for every pending export, including its final status update, before replying to a quit request.
    func cancelAllExports() async {
        let preparation = exportPreparation
        if let preparation {
            jobs.markCancelRequested(preparation.id)
            preparation.task.cancel()
        }
        let active = Array(exportTasks.values)
        let pending = exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.id)
        for id in pending { cancelExport(id) }
        if unifyLoaded { await unify.cancelAllWork() }
        await preparation?.task.value
        for task in active { await task.value }
    }

    private func resumeExportScratch(_ id: UUID, at staged: URL) {
        guard let scratch = activeExportStorage[id]?.crossVolumeScratch,
              scratch == ExportFailure.volume(for: staged),
              exportSpaceRetries[id]?.remove(scratch) != nil else { return }
        pausedExportVolumes.remove(scratch)
    }

    private func finishExport(_ id: UUID, _ outcome: ExportJobOutcome, warnings reported: [String] = [], coverOutput: URL? = nil) {
        exportTasks[id] = nil
        exportJobProgress[id] = nil
        let storage = activeExportStorage.removeValue(forKey: id)
        let retry = exportSpaceRetries.removeValue(forKey: id)
        // Warnings describe a published file, so only a success shows them.
        let warnings = outcome.state == .done ? reported : []
        let result: AppExportJob.Status
        let exportSetGroupID = exportJobs.first(where: { $0.id == id }).flatMap { $0.isExportSetGroup ? $0.groupID : nil }
        switch outcome.state {
        case .done:
            result = .done
            if exportSetGroupID == nil { jobs.finish(id, detail: warnings.isEmpty ? nil : warnings.joined(separator: " ")) }
        case .failed:
            result = .failed
            if exportSetGroupID == nil { jobs.finish(id, state: .failed, detail: outcome.detail, remaining: outcome.remaining) }
        case .cancelled:
            result = .cancelled
            if exportSetGroupID == nil { jobs.finish(id, state: .cancelled) }
        }
        if let index = exportJobs.firstIndex(where: { $0.id == id }) {
            exportJobs[index].status = result
            exportJobs[index].error = outcome.detail
            exportJobs[index].remaining = outcome.remaining
            exportJobs[index].warnings = warnings
            exportJobs[index].coverOutput = result == .done ? coverOutput : nil
            if result == .done {
                if !exportJobs[index].carouselSplitOutputs.isEmpty {
                    let totalBytes = exportJobs[index].carouselSplitOutputs.reduce(Int64(0)) { sum, url in
                        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                        return sum + Int64(size)
                    }
                    exportJobs[index].actualBytes = totalBytes
                } else if let bytes = try? exportJobs[index].destination.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    exportJobs[index].actualBytes = Int64(bytes)
                }
                handleCompletedExportHandoff(at: index)
            }
            // A finished export keeps a receipt: name, size, location and any leftover file, not its grade.
            if result == .done {
                exportJobs[index].grade = nil
                if let retry, let storage { pausedExportVolumes.subtract(storage.pauses(in: retry)) }
            }
            if let volume = outcome.diskFullVolume {
                pausedExportVolumes.insert(volume)
            }
            let displayName = (!exportJobs[index].carouselSplitOutputs.isEmpty ? exportJobs[index].groupTitle : nil)
                ?? exportJobs[index].destination.lastPathComponent
            status = outcome.detail
                ?? ([result.rawValue.capitalized, displayName] + warnings)
                    .joined(separator: " · ")
        }
        if let exportSetGroupID {
            if outcome.state == .failed, let remaining = outcome.remaining {
                jobs.recordRemainingFile(message: outcome.detail ?? "Export failed.", url: remaining)
            }
            syncExportGroupBackgroundJob(exportSetGroupID, remaining: outcome.remaining, failureDetail: outcome.detail)
        }
        trimExportHistory()
        scheduleExports()
    }

    private func handleCompletedExportHandoff(at index: Int) {
        let job = exportJobs[index]
        if let groupID = job.groupID, job.isExportSetGroup {
            let groupJobs = exportJobs.filter { $0.groupID == groupID }
            let finishedOutputs = groupJobs.filter { $0.status == .done }.map(\.destination)
            if !finishedOutputs.isEmpty { lastCompletedExportOutputs = finishedOutputs }
            if groupJobs.allSatisfy({ $0.status != .waiting && $0.status != .rendering }),
               LuttySettings.shared.copyCaptionAfterExport,
               let first = groupJobs.first(where: { $0.status == .done }) {
                let caption = postNotes(for: first.source).caption.trimmingCharacters(in: .whitespacesAndNewlines)
                if !caption.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(caption, forType: .string)
                }
            }
            return
        }
        if let groupID = job.groupID, job.carouselSplitOutputs.isEmpty {
            let groupJobs = exportJobs.filter { $0.groupID == groupID }
            guard !groupJobs.isEmpty, groupJobs.allSatisfy({ $0.status == .done }) else { return }
            lastCompletedExportOutputs = groupJobs.map(\.destination)
            if groupJobs.contains(where: \.writeCaptionSidecar),
               let first = groupJobs.first {
                let firstCaption = postNotes(for: first.source).caption
                let slideAlts = groupJobs.enumerated().map { (offset, item) in
                    (index: offset + 1, altText: postNotes(for: item.source).altText)
                }
                if let text = PostNotes.carouselSidecarText(caption: firstCaption, slideAltTexts: slideAlts) {
                    let dir = job.groupDirectory ?? job.destination.deletingLastPathComponent()
                    let target = dir.appending(path: "caption.txt")
                    if let written = try? PostNotes.writeSidecar(text: text, beside: target) {
                        exportJobs[index].captionSidecarOutput = written
                    }
                }
            }
            if LuttySettings.shared.copyCaptionAfterExport, let first = groupJobs.first {
                let caption = postNotes(for: first.source).caption.trimmingCharacters(in: .whitespacesAndNewlines)
                if !caption.isEmpty {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(caption, forType: .string)
                }
            }
            return
        }

        if !job.carouselSplitOutputs.isEmpty {
            lastCompletedExportOutputs = job.carouselSplitOutputs
            if job.writeCaptionSidecar {
                let dir = job.groupDirectory ?? job.destination.deletingLastPathComponent()
                let target = dir.appending(path: "caption.txt")
                if let written = try? PostNotes.writeSidecar(postNotes(for: job.source), beside: target) {
                    exportJobs[index].captionSidecarOutput = written
                }
            }
        } else {
            var outputs = [job.destination]
            if let cover = job.coverOutput { outputs.append(cover) }
            lastCompletedExportOutputs = outputs
            if job.writeCaptionSidecar {
                let sourceKey = job.source.standardizedFileURL
                let dir = job.destination.deletingLastPathComponent().standardizedFileURL
                let stem = job.destination.deletingPathExtension().lastPathComponent
                let alreadyWroteSidecar = exportJobs.contains { other in
                    other.id != job.id
                        && other.status == .done
                        && other.captionSidecarOutput != nil
                        && other.source.standardizedFileURL == sourceKey
                        && other.destination.deletingLastPathComponent().standardizedFileURL == dir
                        && other.destination.deletingPathExtension().lastPathComponent == stem
                }
                if !alreadyWroteSidecar,
                   let written = try? PostNotes.writeSidecar(postNotes(for: job.source), beside: job.destination) {
                    exportJobs[index].captionSidecarOutput = written
                }
            }
        }

        if LuttySettings.shared.copyCaptionAfterExport {
            let caption = postNotes(for: job.source).caption.trimmingCharacters(in: .whitespacesAndNewlines)
            if !caption.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(caption, forType: .string)
            }
        }
    }

    /// Keep the export queue bounded. Waiting and rendering rows always stay; so do the most recent failures that
    /// left a file somewhere, which are the only record of that location. Grouped jobs are retained or evicted
    /// atomically by `groupID` so a finished carousel or export-set group is never half-evicted. See `ExportHistoryRetention`.
    func trimExportHistory() {
        var units: [(indices: [Int], active: Bool, leftFile: Bool)] = []
        var groupUnitIndex: [UUID: Int] = [:]
        for (index, job) in exportJobs.enumerated() {
            let isActive = [.waiting, .rendering].contains(job.status) || exportTasks[job.id] != nil
            let hasLeftFile = job.status == .failed && job.remaining != nil
            if let groupID = job.groupID, let existing = groupUnitIndex[groupID] {
                units[existing].indices.append(index)
                units[existing].active = units[existing].active || isActive
                units[existing].leftFile = units[existing].leftFile || hasLeftFile
            } else {
                if let groupID = job.groupID { groupUnitIndex[groupID] = units.count }
                units.append((indices: [index], active: isActive, leftFile: hasLeftFile))
            }
        }
        let rows = units.map { ExportHistoryRetention.Row(active: $0.active, leftFile: $0.leftFile) }
        let keptUnitIndices = ExportHistoryRetention.retained(rows)
        guard keptUnitIndices.count < units.count else { return }
        let keptJobIndices = Set(keptUnitIndices.flatMap { units[$0].indices })
        exportJobs = exportJobs.indices.filter { keptJobIndices.contains($0) }.map { exportJobs[$0] }
        let keptIDs = Set(exportJobs.map(\.id))
        exportJobProgress = exportJobProgress.filter { keptIDs.contains($0.key) }
    }
}
