import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import LuttyFoundation
import SwiftUI
import UniformTypeIdentifiers
import LuttyUnify
import LuttyComposite
import LuttyProject
import LuttyWorkflow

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
        let presetID: String
        let aspectRaw: String
        let settings: [String: String]
        if batchExportMode == .carousel {
            if isCarouselSplitActive {
                let splitPreset = carouselSplitPresetTarget
                let slideCount = CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
                    ? carouselSplitSlides
                    : recommendedCarouselSplitSlides
                var splitSettings: [String: String] = [
                    "carouselSlides": String(slideCount),
                    "stripGPS": exportLocation ? "false" : "true",
                ]
                if carouselSplitAlignment != 0 {
                    splitSettings["carouselAlign"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), carouselSplitAlignment)
                }
                if !exportIncludeMetadata { splitSettings["includeMetadata"] = "false" }
                if batchCarouselOptions.autoFit8MB { splitSettings["autoFit8MB"] = "on" }
                presetID = splitPreset.rawValue
                aspectRaw = ExportAspect.set.rawValue
                settings = splitSettings
            } else {
                var options = batchCarouselOptions
                options.includeLocation = exportLocation
                let extra: [String: String] = ["stripGPS": exportLocation ? "false" : "true"]
                let resolved = options.presetAndSettings(for: selection, extraSettings: extra)
                presetID = resolved.preset
                aspectRaw = options.aspect == "set" ? "set" : "keep"
                settings = resolved.settings
            }
        } else if batchExportMode == .exportSet, let member = exportSetPreviewMember {
            presetID = member.preset
            aspectRaw = member.aspect
            var memberSettings = member.resolvedSettings(for: selection)
            memberSettings["stripGPS"] = member.resolvedLocation(defaultLocation: exportLocation) ? "false" : "true"
            settings = memberSettings
        } else {
            presetID = activeExportPresetID
            aspectRaw = exportAspect.rawValue
            settings = exportSettings(for: selection, includeCarouselSplit: false)
        }
        do {
            let options = try ProductionExport.outputExtensions(source: selection, preset: presetID, settings: settings)
            guard let ext = options.first else {
                exportPreviewPlan = nil
                exportPreviewSource = nil
                return
            }
            let plan = try await ProductionExport.plan(source: selection, grade: grade,
                destination: URL(fileURLWithPath: "/preview").appendingPathExtension(ext),
                preset: presetID, aspect: aspectRaw, settings: settings)
            if !Task.isCancelled, self.selection == selection, self.page == .export {
                exportPreviewPlan = plan
                exportPreviewSource = key.source
                succeeded(doing: "preview this export")
            }
        } catch where !Task.isCancelled {
            exportPreviewPlan = nil
            exportPreviewSource = nil
            report(error, doing: "preview this export", unaffected: "Your edits are unchanged.")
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
        if panel.runModal() == .OK, let url = panel.url {
            exportDirectory = url
            if let project = activeProject {
                let ref = ProjectPathResolver.makeFolderRef(for: url, packageURL: project.packageURL)
                updateActiveProjectExportConfiguration { $0.destination = .customFolder(ref) }
            } else {
                persistExportConfigurationChange()
            }
        }
    }

    var chooseExportFolderRemedy: LuttyRemedy {
        LuttyRemedy("Choose Folder…", detail: "Pick another folder for exports, then export again.") { [weak self] in
            self?.chooseExportFolder()
        }
    }

    func defaultExportDirectory(for source: URL, batch: Bool) -> URL {
        if !batch, let project = activeProject, !project.isScratch,
           project.exportConfiguration.destination == .projectExportsFolder {
            return ProjectExportPlan.resolveDestinationURL(
                configuration: project.exportConfiguration,
                projectName: project.displayName,
                packageURL: project.packageURL,
                isScratch: false,
                firstSourceURL: source,
                isBundledExample: isBundledExampleMedia(source)
            )
        }
        let parent = source.deletingLastPathComponent()
        if source.path.hasPrefix((Bundle.main.resourceURL?.path ?? "\u{0}") + "/") {
            return URL.documentsDirectory.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
        }
        return parent.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
    }

    // MARK: - Unified Per-Project Export (Plan 103.1–103.3)

    /// Persists live workspace export choices into the active project's `export.json` sidecar.
    func persistExportConfigurationChange() {
        guard !isApplyingSavedExportPreset else { return }
        syncProjectExportConfigurationFromWorkspace()
        scheduleProjectSidecarSave()
    }

    /// Mutates the active project's persisted `ProjectExportConfiguration` in place and schedules a sidecar save.
    func updateActiveProjectExportConfiguration(_ mutate: (inout ProjectExportConfiguration) -> Void) {
        guard var project = projectSession.activeProject else { return }
        var configuration = project.exportConfiguration
        mutate(&configuration)
        guard configuration != project.exportConfiguration else { return }
        project.exportConfiguration = configuration
        projectSession.activeProject = project
        scheduleProjectSidecarSave()
    }

    /// Updates the project-wide export destination (`Project Exports Folder`, `Beside each source`, or custom folder).
    func setProjectExportDestination(_ destination: ProjectExportDestination) {
        switch destination {
        case .projectExportsFolder, .besideSource:
            exportDirectory = nil
        case .customFolder(let folderRef):
            if let packageURL = activeProject?.packageURL,
               let resolved = ProjectPathResolver.resolve(folderRef: folderRef, packageURL: packageURL).url {
                exportDirectory = resolved
            } else {
                exportDirectory = URL(fileURLWithPath: folderRef.absolutePath, isDirectory: true)
            }
        }
        updateActiveProjectExportConfiguration { $0.destination = destination }
    }

    /// Current live `ProjectExportConfiguration`, combining persisted project settings with live workspace controls.
    func liveProjectExportConfiguration(scopeOverride: AppExportScope? = nil) -> ProjectExportConfiguration {
        let kind = activeProject?.kind ?? .mediaEdit
        var configuration = activeProject?.exportConfiguration ?? ProjectExportConfiguration.defaultConfiguration(for: kind)
        let effectiveScope = scopeOverride ?? exportScope
        configuration.mediaEdit.scope = switch effectiveScope {
        case .current: .current
        case .selected: .selected
        case .filtered: .shown
        case .picked: .picked
        }
        configuration.mediaEdit.mode = switch batchExportMode {
        case .files: .presets
        case .carousel: .carousel
        case .exportSet: .exportSet
        }
        configuration.mediaEdit.photoPresetID = effectiveBatchPhotoPresetID
        configuration.mediaEdit.videoPresetID = effectiveBatchVideoPresetID
        configuration.mediaEdit.activePresetID = activeExportPresetID
        configuration.mediaEdit.selectedExportSetID = selectedExportSetID ?? batchExportSetID
        configuration.mediaEdit.aspect = exportAspect.rawValue
        configuration.mediaEdit.fillMode = exportFill.rawValue
        configuration.mediaEdit.includeMetadata = exportIncludeMetadata
        configuration.mediaEdit.stripGPS = !exportLocation
        configuration.mediaEdit.dpi = exportDPI
        configuration.mediaEdit.carouselFrame = batchCarouselOptions.frame.rawValue
        configuration.mediaEdit.carouselUseGridOrder = batchCarouselUseGridOrder
        configuration.mediaEdit.carouselSplitEnabled = isCarouselSplitActive
        configuration.mediaEdit.writeCaptionSidecar = exportWriteCaptionSidecar
        configuration.mediaEdit.exportReelCover = exportReelCover
        if let directory = exportDirectory {
            configuration.destination = .customFolder(
                ProjectPathResolver.makeFolderRef(for: directory, packageURL: activeProject?.packageURL, createBookmark: false)
            )
        } else if case .customFolder = configuration.destination {
            configuration.destination = .projectExportsFolder
        }
        return configuration
    }

    /// Resolves the output destination folder (or full file URL when `defaultFilename` is supplied) for the active project.
    func projectExportDestinationURL(defaultFilename: String? = nil) -> URL {
        let kind = activeProject?.kind ?? .mediaEdit
        let configuration = liveProjectExportConfiguration()
        let projectName = activeProject?.displayName ?? kind.untitledName
        let packageURL = activeProject?.packageURL
        let isScratch = activeProject?.isScratch ?? true
        let firstSource: URL? = switch kind {
        case .reel:
            (unifyLoaded ? unify.selection.first : nil) ?? selection ?? media.first
        case .composite:
            loadedRecord?.composite.project.sources.first.map { loadedRecord!.composite.resolvedURL(for: $0) }
                ?? selection ?? media.first
        case .mediaEdit, .stream:
            selection ?? media.first
        }
        let folder = ProjectExportPlan.resolveDestinationURL(
            configuration: configuration,
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            firstSourceURL: firstSource,
            isBundledExample: isBundledExampleMedia(firstSource)
        )
        if let defaultFilename, !defaultFilename.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return folder.appending(path: defaultFilename)
        }
        return folder
    }

    /// Unified export plan projection for the active project, shared across Export headers, Compose panels, and Batch.
    func currentProjectExportPlan() -> ProjectExportPlan {
        switch activeProject?.kind ?? .mediaEdit {
        case .mediaEdit:
            return mediaEditExportPlan()
        case .reel:
            return reelExportPlan()
        case .composite:
            return compositeExportPlan()
        case .stream:
            let projectName = activeProject?.displayName ?? ProjectKind.stream.untitledName
            let takeCount = loadedRecord?.review != nil ? 1 : 0
            return ProjectExportPlan.resolveStream(projectName: projectName, recordedTakeCount: takeCount)
        }
    }

    /// Export plan projection for `.mediaEdit` delivery (Presets, Carousel, or Export Set).
    func mediaEditExportPlan(scopeOverride: AppExportScope? = nil) -> ProjectExportPlan {
        let scope = scopeOverride ?? exportScope
        let config = liveProjectExportConfiguration(scopeOverride: scope)
        let projectName = activeProject?.displayName ?? ProjectKind.mediaEdit.untitledName
        let packageURL = activeProject?.packageURL
        let isScratch = activeProject?.isScratch ?? true
        let scoped = exportScopedURLs(for: scope)
        let scopedFiles = scoped.map { ProjectExportScopedFile(name: $0.itemName, isVideo: GradeEngine.isVideo($0)) }
        let set = selectedExportSet
        let setOutputs = set.map { exportSetCompatibleOutputCount($0, in: scoped) } ?? 0
        let targetURL = scope == .current ? (selection ?? media.first) : (scoped.first ?? selection ?? media.first)
        var plan = ProjectExportPlan.resolveMediaEdit(
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            config: config,
            scopedFiles: scopedFiles,
            currentFileName: scope == .current ? selection?.itemName : scoped.first?.itemName,
            exportSetName: set?.name,
            exportSetOutputCount: setOutputs,
            photoPresetTitle: exportPresetTitle(for: effectiveBatchPhotoPresetID),
            videoPresetTitle: exportPresetTitle(for: effectiveBatchVideoPresetID),
            activePresetTitle: activeExportPresetTitle,
            isBundledExample: isBundledExampleMedia(targetURL),
            exportSetIncludesLocation: set.map { set in
                set.members.contains { $0.resolvedLocation(defaultLocation: exportLocation) }
            },
            carouselOrderTitle: effectiveBatchCarouselOrderMode.cardTitle
        )
        if batchExportMode == .carousel && effectiveCarouselDeliveryMode == .splitPanorama {
            let slideCount = CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
                ? carouselSplitSlides
                : recommendedCarouselSplitSlides
            let frameTitle = carouselSplitPresetTarget == .instagramPortrait ? "3:4 Portrait" : "4:5 Feed"
            plan.actionTitle = "Export \(slideCount)-Slide Split"
            // One photo makes every slide, so the two-file rule doesn't apply.
            plan.blockedReason = nil
            plan.blockedFixSectionID = nil
            let locationNote = plan.includesLocation ? "\(ProjectExportPlan.includesLocationNote) · " : ""
            if let fileName = selection?.itemName, carouselSplitUnavailableReason == nil {
                plan.consequenceLine = "\(fileName) · \(frameTitle) · \(slideCount) slides · \(locationNote)→ \(plan.destinationLabel)"
            } else if let reason = carouselSplitUnavailableReason {
                plan.consequenceLine = "\(reason) · → \(plan.destinationLabel)"
            }
        }
        return plan
    }

    /// Export plan projection for a `.reel` (Unify) project.
    func reelExportPlan() -> ProjectExportPlan {
        let config = liveProjectExportConfiguration()
        let projectName = activeProject?.displayName ?? ProjectKind.reel.untitledName
        let packageURL = activeProject?.packageURL
        let isScratch = activeProject?.isScratch ?? true
        let shotCount = unifyLoaded ? (unify.plan.map(UnifyFormat.shotCount(in:)) ?? unify.selection.count) : 0
        let durationSeconds = unifyLoaded ? (unify.plan?.duration ?? 0) : 0
        let options = unifyLoaded ? unify.options : UnifyOptions()
        let canvasSize = options.canvas.size
        let resolutionLabel = "\(Int(canvasSize.width))×\(Int(canvasSize.height))"
        let fpsLabel = "\(options.fps) fps"
        let codecLabel = options.codec == .hevc ? "HEVC" : "H.264"
        let hasFailedItems = unifyLoaded && (!unify.issues.isEmpty || unify.soundtrackIssue != nil || unify.statusError != nil)
        let firstReelURL = (unifyLoaded ? unify.selection.first : nil) ?? selection ?? media.first
        return ProjectExportPlan.resolveReel(
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            config: config,
            shotCount: shotCount,
            durationSeconds: durationSeconds,
            resolutionLabel: resolutionLabel,
            fpsLabel: fpsLabel,
            codecLabel: codecLabel,
            dynamicRangeLabel: "SDR",
            hasFailedItems: hasFailedItems,
            isBundledExample: isBundledExampleMedia(firstReelURL)
        )
    }

    /// Export plan projection for a `.composite` (Talk & Composite) project.
    func compositeExportPlan() -> ProjectExportPlan {
        let config = liveProjectExportConfiguration()
        let projectName = activeProject?.displayName ?? loadedRecord?.composite.project.name ?? ProjectKind.composite.untitledName
        let packageURL = activeProject?.packageURL
        let isScratch = activeProject?.isScratch ?? true
        let comp = loadedRecord?.composite
        let out = comp?.project.output ?? CompositeOutputSettings()
        let sceneCount = comp?.project.scenes.count ?? 0
        let sourceCount = comp?.project.sources.count ?? 0
        let durationSeconds = comp?.duration ?? 0
        let resolutionLabel = "\(out.width)×\(out.height)"
        let fpsLabel = "\(out.frameRate.title) fps"
        let codecLabel: String = switch out.codec {
        case .h264: "H.264"
        case .hevc: "HEVC"
        case .hevc10: "HEVC 10-bit"
        case .proRes: "ProRes 422"
        case .proResHQ: "ProRes 422 HQ"
        }
        let containerExtension = out.container == .mov ? "mov" : "mp4"
        let dynamicRangeLabel = out.dynamicRange == .hlg ? "HLG" : "SDR"
        let missingSourceCount: Int = comp.map { composite in
            composite.project.sources.count { source in
                !FileManager.default.fileExists(atPath: composite.resolvedURL(for: source).path)
            }
        } ?? 0
        let firstCompositeURL = comp.flatMap { composite in
            composite.project.sources.first.map { composite.resolvedURL(for: $0) }
        } ?? selection ?? media.first
        return ProjectExportPlan.resolveComposite(
            projectName: projectName,
            packageURL: packageURL,
            isScratch: isScratch,
            config: config,
            sceneCount: sceneCount,
            sourceCount: sourceCount,
            durationSeconds: durationSeconds,
            resolutionLabel: resolutionLabel,
            fpsLabel: fpsLabel,
            codecLabel: codecLabel,
            containerExtension: containerExtension,
            dynamicRangeLabel: dynamicRangeLabel,
            missingSourceCount: missingSourceCount,
            isBundledExample: isBundledExampleMedia(firstCompositeURL),
            privacyBlockedReason: comp?.exportPrivacyBlocker?.message
        )
    }

    /// Dispatches primary export unambiguously by `activeProject?.kind ?? .mediaEdit` (Plan 103).
    func exportCurrentProject() {
        finishPendingRetouchCommits()
        persistExportConfigurationChange()
        switch activeProject?.kind ?? .mediaEdit {
        case .mediaEdit:
            exportMediaEditProject()
        case .reel:
            exportReelProject()
        case .composite:
            exportCompositeProject()
        case .stream:
            status = "Live Stream projects go on air instead of exporting. Turn on Record while on air to capture a take."
        }
    }

    /// Runs unified export for the Batch selection using the active project's shared export configuration (D-9)
    /// without mutating `workspace.exportScope`.
    func exportSelectedFromBatch() {
        if tutorials.expected == .batchExport {
            exportBatch()
            return
        }
        persistExportConfigurationChange()
        exportMediaEditProject(scope: .selected)
    }

    /// Exports the active project's primary deliverable on Quick Export (`⇧⌘E`, Plan 117 §2.4).
    /// Consistently runs the active project's live saved `ProjectExportConfiguration` across
    /// `.mediaEdit`, `.reel`, and `.composite`.
    func quickExportActiveProject() {
        switch activeProject?.kind ?? .mediaEdit {
        case .mediaEdit:
            if batchExportMode == .files {
                syncExportMediaModeToScope()
            }
            if let blocked = exportHeaderBlockedReason {
                page = .export
                status = blocked.detail
                return
            }
            persistExportConfigurationChange()
            exportMediaEditProject()
        case .reel, .composite:
            exportCurrentProject()
        case .stream:
            status = "Live Stream projects go on air instead of exporting. Turn on Record while on air to capture a take."
        }
    }

    private func exportMediaEditProject(scope overrideScope: AppExportScope? = nil) {
        let scope = overrideScope ?? exportScope
        switch batchExportMode {
        case .files:
            syncExportMediaModeToScope(scope: scope)
            let scoped = exportScopedURLs(for: scope)
            let hasPhotos = scoped.contains(where: GradeEngine.isStill)
            let hasVideos = scoped.contains(where: GradeEngine.isVideo)
            if scope != .current && hasPhotos && hasVideos {
                _ = exportMixedMediaEdit(sources: scoped)
            } else {
                _ = export(scope: scope)
            }
        case .carousel:
            if effectiveCarouselDeliveryMode == .splitPanorama {
                if let reason = carouselSplitUnavailableReason {
                    status = reason
                    return
                }
                guard let selection else {
                    status = "Select a photo to export."
                    return
                }
                ensureValidCarouselSplitSlideCount()
                _ = enqueueCarouselSplit(
                    for: selection,
                    preset: carouselSplitPresetTarget,
                    location: exportLocation,
                    directory: exportDirectory
                )
            } else {
                let scoped = exportScopedURLs(for: scope)
                guard !scoped.isEmpty else {
                    status = "Select files to export."
                    return
                }
                let ordered = orderedBatchCarouselTargets(from: scoped)
                _ = enqueueBatchCarousel(ordered)
            }
        case .exportSet:
            _ = exportSelectedSet(scope: scope)
        }
    }

    /// Exports a mixed Photo + Video scope from the unified Export tab using the synced Photo & Video presets
    /// and the project's configured destination folder.
    @discardableResult
    private func exportMixedMediaEdit(sources: [URL]) -> Bool {
        finishPendingRetouchCommits()
        guard !sources.isEmpty else {
            status = "Select files to export."
            return false
        }
        let preflightReport = modelPreflightReport(for: sources)
        if preflightReport.isFullyBlocked {
            status = preflightReport.headerSummary ?? "Missing required ML model."
            return false
        }
        let eligibleSources = preflightReport.isPartiallyBlocked
            ? sources.filter { !preflightReport.blockedFileIDs.contains($0.standardizedFileURL.path) }
            : sources
        guard !eligibleSources.isEmpty else {
            status = preflightReport.headerSummary ?? "Missing required ML model."
            return false
        }

        let photoPresetID = effectiveBatchPhotoPresetID
        let videoPresetID = effectiveBatchVideoPresetID
        var pending: [AppExportJob] = []
        var skipped: [String] = []
        var names = ExportNames(reserving: reservedExportDestinations)
        var preparedFolders: Set<URL> = []

        for source in eligibleSources {
            do {
                let isVideo = GradeEngine.isVideo(source)
                let presetID = isVideo ? videoPresetID : photoPresetID
                let userPreset = presetID.hasPrefix(UserExportPreset.idPrefix)
                    ? userExportPresets.first(where: { $0.id == presetID })
                    : nil
                let target = userPreset.flatMap { ExportTarget(rawValue: $0.basePreset) }
                    ?? ExportTarget(rawValue: presetID)
                    ?? (isVideo ? .customVideo : .customPhoto)
                let aspect = resolvedExportAspect(for: presetID, isVideo: isVideo, userPreset: userPreset)
                let directory = exportDirectory ?? defaultExportDirectory(for: source, batch: false)

                var settings = exportSettings(for: source, includeCarouselSplit: false, aspectOverride: aspect)
                settings.removeValue(forKey: "carouselSlides")
                settings.removeValue(forKey: "carouselAlign")
                let formats = try ProductionExport.outputExtensions(source: source, preset: presetID, settings: settings)
                guard !formats.isEmpty else {
                    skipped.append("\(source.itemName) is incompatible with \(exportPresetTitle(for: presetID)).")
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
                let slug = ProductionExport.presetFilenameSlug(presetID)
                let includeCover = target == .instagramReel && isVideo && exportReelCover
                let conformRate = isVideo ? batchConformHighFPS.frameRate : nil
                for ext in formats {
                    let stem = source.itemStem + "__" + slug
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    pending.append(AppExportJob(
                        source: source,
                        destination: destination,
                        grade: decision,
                        preset: target,
                        aspect: aspect,
                        location: exportLocation,
                        settings: settings,
                        conformHighFPS: conformRate,
                        exportCover: includeCover,
                        writeCaptionSidecar: exportWriteCaptionSidecar,
                        userPresetID: userPreset?.id,
                        userPresetTitle: userPreset?.name
                    ))
                }
            } catch {
                skipped.append("\(source.itemName) · \(FailureText.plainReason(for: error))")
            }
        }

        guard !pending.isEmpty else {
            status = skipped.first ?? "Select files to export."
            return false
        }
        guard queueExportRun(pending, name: exportRunName(pending)) else { return false }
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        } else {
            let summary = batchMixedSummary(for: eligibleSources)
            let photoWord = summary.photoCount == 1 ? "photo" : "photos"
            let videoWord = summary.videoCount == 1 ? "video" : "videos"
            status = "Queued \(pending.count) exports (\(summary.photoCount) \(photoWord) → \(summary.photoPresetTitle), \(summary.videoCount) \(videoWord) → \(summary.videoPresetTitle))."
        }
        return true
    }

    private func exportReelProject() {
        let plan = reelExportPlan()
        guard unify.canRender else {
            status = plan.blockedReason ?? "Reel is not ready to export."
            return
        }
        let reelSettings = activeProject?.exportConfiguration.reel ?? ReelExportSettings()
        let folder = projectExportDestinationURL()
        var observer: UnifyWorkspace.ExportObserver?
        if tutorials.expected == .reelExport {
            observer = { [weak tutorials = self.tutorials] export in
                if let tutorials { UnifyPrimaryActionHeader.report(export, to: tutorials) }
            }
        }
        if reelSettings.askDestinationEachTime {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            unify.chooseExportDestination(defaultFolder: folder, observer: observer)
            return
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            succeeded(doing: "create the export folder")
        } catch {
            report(error, doing: "create the export folder", unaffected: "Nothing was exported.",
                   next: chooseExportFolderRemedy)
            return
        }
        let filename = plan.exampleFilename ?? "\(Self.sanitisedExportStem(reelSettings.filenameStem, fallback: activeProject?.displayName ?? "Reel")).mp4"
        let activeUnifyTargets = unify.exports.filter { $0.state.isActive }.map(\.destination)
        var names = ExportNames(reserving: reservedExportDestinations + activeUnifyTargets)
        let destination = names.allocate(folder.appending(path: filename))
        unify.export(to: destination, observer: observer)
        status = "Exporting reel to \(destination.lastPathComponent)…"
    }

    private func exportCompositeProject() {
        let comp = record.composite
        guard !comp.isExporting else {
            status = "A Composite export is already running."
            return
        }
        let plan = compositeExportPlan()
        guard comp.plan != nil, comp.duration > 0 else {
            status = plan.blockedReason ?? "Add sources before exporting."
            return
        }
        if let blocker = comp.exportPrivacyBlocker {
            status = blocker.message
            showPrivacyIssue(blocker.firstIssue)
            return
        }
        let compSettings = activeProject?.exportConfiguration.composite ?? CompositeExportSettings()
        let folder = projectExportDestinationURL()
        let ext = comp.project.output.container == .mov ? "mov" : "mp4"
        let defaultFilename = plan.exampleFilename ?? "\(Self.sanitisedExportStem(compSettings.filenameStem, fallback: activeProject?.displayName ?? comp.project.name)).\(ext)"
        let destination: URL
        if compSettings.askDestinationEachTime {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            guard let chosen = FileDialogService.chooseSaveURL(
                title: "Export Composite",
                message: "Export composed video using Lutty’s exact Composite renderer.",
                prompt: "Export",
                defaultFileName: defaultFilename,
                allowedContentTypes: comp.project.output.container == .mov ? [.quickTimeMovie] : [.mpeg4Movie],
                directoryURL: folder
            ) else { return }
            destination = chosen
        } else {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                succeeded(doing: "create the export folder")
            } catch {
                report(error, doing: "create the export folder", unaffected: "Nothing was exported.",
                       next: chooseExportFolderRemedy)
                return
            }
            var names = ExportNames(reserving: reservedExportDestinations)
            destination = names.allocate(folder.appending(path: defaultFilename))
        }
        comp.exportVideo(to: destination, includeChapters: compSettings.includeChapterMarkers)
        status = "Exporting composite to \(destination.lastPathComponent)…"
    }

    static func sanitisedExportStem(_ customStem: String?, fallback: String) -> String {
        let candidate = customStem?.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = (candidate?.isEmpty == false) ? candidate! : fallback.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = raw.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    /// Formats chapter timestamps (`0:00 Opening`) from the project's marks in exported time,
    /// falling back to scene names when the project has no marks.
    func compositeChapterTimestampsText(for project: CompositeProject, plan: CompositePlan? = nil) -> String {
        if !project.marks.isEmpty {
            let resolvedPlan = plan ?? (loadedRecord?.composite.project == project ? loadedRecord?.composite.plan : nil)
            let chapters = project.exportChapters(for: resolvedPlan)
            return ExportChapter.formattedList(chapters)
        }
        let ordered = project.scenes.sorted { $0.startSeconds < $1.startSeconds }
        guard !ordered.isEmpty else { return "" }
        return ordered.enumerated().map { index, scene in
            let time = CompositeWorkspace.shortTime(max(0, scene.startSeconds))
            let rawTitle = scene.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            let layoutName = project.layout(forID: scene.layoutID)?.name ?? "Scene \(index + 1)"
            let title = (rawTitle?.isEmpty == false) ? rawTitle! : layoutName
            return "\(time) \(title)"
        }.joined(separator: "\n")
    }

    /// Combined description and optional chapter markers for a Composite project's Post Notes.
    func compositePostNotesExportText(for project: CompositeProject, settings: CompositeExportSettings) -> String {
        let description = settings.postDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let chapters = settings.includeChapterMarkers ? compositeChapterTimestampsText(for: project) : ""
        switch (description.isEmpty, chapters.isEmpty) {
        case (false, false): return "\(description)\n\nChapters:\n\(chapters)"
        case (false, true): return description
        case (true, false): return "Chapters:\n\(chapters)"
        case (true, true): return ""
        }
    }

    /// Copies the active project's Reel or Composite Post Notes text to the clipboard.
    @discardableResult
    func copyProjectPostNotesToPasteboard(for kind: ProjectKind? = nil) -> Bool {
        let resolvedKind = kind ?? activeProject?.kind ?? .mediaEdit
        let text: String
        switch resolvedKind {
        case .reel:
            text = (activeProject?.exportConfiguration.reel.postCaption ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        case .composite:
            let settings = activeProject?.exportConfiguration.composite ?? CompositeExportSettings()
            if let project = loadedRecord?.composite.project {
                text = compositePostNotesExportText(for: project, settings: settings)
            } else {
                text = settings.postDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case .mediaEdit:
            return copyCaptionToPasteboard()
        case .stream:
            text = ""
        }
        guard !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        status = resolvedKind == .composite ? "Description copied to clipboard." : "Caption copied to clipboard."
        return true
    }

    /// Total count of active and finished items scoped to the active project kind (plus any single-clip `exportJobs`).
    var unifiedExportQueueCount: Int {
        switch activeProject?.kind ?? .mediaEdit {
        case .mediaEdit:
            return exportJobs.count
        case .reel:
            let unifyCount = unifyLoaded ? unify.exports.count : 0
            return unifyCount + exportJobs.count
        case .composite:
            let compositeCount: Int = {
                guard let comp = loadedRecord?.composite else { return 0 }
                return (comp.isExporting || comp.lastExportURL != nil || comp.exportError != nil) ? 1 : 0
            }()
            return compositeCount + exportJobs.count
        case .stream:
            return exportJobs.count
        }
    }

    var hasUnifiedExportQueueItems: Bool {
        unifiedExportQueueCount > 0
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

        if isCarouselSplitActive && preset == exportTarget && activeUserPreset == nil && scope != .current {
            return "Split Panorama uses one photo. Choose Current file under Files."
        }
        // Selected files is the one selection, which a plain click no longer fills.
        if scope == .selected, batchSelection.isEmpty { return "Select files to export, or choose Current file." }
        if scope == .picked, pickedMedia.isEmpty {
            return "Give files five stars to export them, or choose another scope."
        }
        let scoped: [URL] = switch scope {
        case .current: [selection]
        case .selected: pictures.filter { batchSelection.contains($0) }
        case .filtered: visibleMedia
        case .picked: finishPicks
        }
        if !scoped.isEmpty, exportMediaIncompatibleCount(for: effectiveID, in: scoped) == scoped.count {
            if let activeUserPreset {
                let kindLabel = activeUserPreset.mediaKind == .video ? "video" : "photos"
                return "\"\(activeUserPreset.name)\" exports \(kindLabel) only."
            }
            if let reason = ProductionExport.incompatibilityReason(
                preset: preset.rawValue,
                isVideo: GradeEngine.isVideo(scoped[0])
            ) {
                return reason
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
        if let srBlocker = exportSuperResolutionBlocker {
            status = srBlocker.detail
            return false
        }
        if let voiceBlocker = exportVoiceReplacementBlocker {
            status = voiceBlocker.detail
            return false
        }
        if let screenBlocker = exportPictureReplacementBlocker {
            status = screenBlocker.detail
            return false
        }
        guard let selection else { return false }
        let tutorialSource: URL?
        let tutorialBatch = tutorials.exportsSelectedSamples
        if tutorialBatch {
            guard tutorials.run?.isWaiting == false else {
                status = "Wait for the tutorial export to finish."
                return false
            }
            guard scope == .selected, tutorials.includesTutorialSamples(batchSelection) else {
                status = "Choose Selected files under Files to export both samples."
                tutorials.exportFailed(status)
                return false
            }
            tutorialSource = nil
        } else if tutorials.expected == .export {
            guard tutorials.run?.pendingExport == nil else {
                status = "Wait for the tutorial export to finish."
                return false
            }
            guard let source = tutorials.run?.source, selection == source, scope == .current else {
                status = "Choose Current file under Files to export the sample."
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
        case .selected: sources = pictures.filter { batchSelection.contains($0) }
        case .filtered: sources = visibleMedia
        case .picked: sources = finishPicks
        }
        let preflightReport = modelPreflightReport(for: sources)
        if preflightReport.isFullyBlocked {
            status = preflightReport.headerSummary ?? "Missing required ML model."
            if let tutorialSource, tutorials.run?.source == tutorialSource { tutorials.exportFailed(status) }
            if tutorialBatch { tutorials.exportFailed(status) }
            return false
        }
        let eligibleSources: [URL]
        if preflightReport.isPartiallyBlocked {
            eligibleSources = sources.filter { !preflightReport.blockedFileIDs.contains($0.standardizedFileURL.path) }
            guard !eligibleSources.isEmpty else {
                status = preflightReport.headerSummary ?? "Missing required ML model."
                return false
            }
        } else {
            eligibleSources = sources
        }
        if isCarouselSplitActive && scope == .current && tutorialSource == nil {
            return enqueueCarouselSplit(for: selection, preset: exportTarget, location: exportLocation,
                                        directory: exportDirectory)
        }
        let enqueued = enqueueExports(eligibleSources, preset: activeExportBaseTarget, aspect: exportAspect, location: exportLocation,
                                      batch: false, tutorialSource: tutorialSource, tutorialBatch: tutorialBatch,
                                      userPreset: selectedUserExportPreset)
        if enqueued && preflightReport.isPartiallyBlocked {
            let skippedCount = sources.count - eligibleSources.count
            status = "Exporting \(eligibleSources.count) of \(sources.count) — \(skippedCount) skipped (need model)"
        }
        return enqueued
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
        let preflightReport = modelPreflightReport(for: sources)
        // The Batch tutorial's last step waits for every queued job, so it must export its samples once.
        let guided = tutorials.expected == .batchExport
        if preflightReport.isFullyBlocked {
            status = preflightReport.headerSummary ?? "Missing required ML model."
            if guided { tutorials.exportFailed(status) }
            return
        }
        let readySources: [URL]
        if preflightReport.isPartiallyBlocked {
            readySources = sources.filter { !preflightReport.blockedFileIDs.contains($0.standardizedFileURL.path) }
            guard !readySources.isEmpty else {
                status = preflightReport.headerSummary ?? "Missing required ML model."
                if guided { tutorials.exportFailed(status) }
                return
            }
        } else {
            readySources = sources
        }
        if guided {
            guard tutorials.run?.isWaiting == false else {
                status = "Wait for the tutorial export to finish."
                return
            }
            guard tutorials.includesTutorialSamples(readySources) else {
                status = "Select the highlighted samples, then click Export again."
                tutorials.exportFailed(status)
                return
            }
            enqueueExports(readySources, preset: batchTarget, aspect: .keep,
                           location: exportLocation && batchTarget.defaultIncludeLocation, batch: true,
                           tutorialBatch: true)
            return
        }
        if batchExportMode == .carousel {
            let ordered = orderedBatchCarouselTargets(from: readySources)
            let enqueued = enqueueBatchCarousel(ordered)
            if enqueued && preflightReport.isPartiallyBlocked {
                let skippedCount = sources.count - readySources.count
                status = "Exporting \(readySources.count) of \(sources.count) — \(skippedCount) skipped (need model)"
            }
            return
        }
        if batchExportMode == .exportSet {
            if preflightReport.isPartiallyBlocked {
                guard let set = selectedBatchExportSet else {
                    status = "Choose an export set."
                    return
                }
                if enqueueExportSet(set, sources: readySources, batch: true) {
                    let skippedCount = sources.count - readySources.count
                    status = "Exporting \(readySources.count) of \(sources.count) — \(skippedCount) skipped (need model)"
                }
            } else {
                exportBatchSet()
            }
            return
        }
        let enqueued = exportBatchFilesMixed(sources: readySources)
        if enqueued && preflightReport.isPartiallyBlocked {
            let skippedCount = sources.count - readySources.count
            status = "Exporting \(readySources.count) of \(sources.count) — \(skippedCount) skipped (need model)"
        }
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
        // Two reels can be made at once, and their names are chosen before either file is there.
        let reels = [unifyLoaded ? unify : nil, FinishScreen.loaded?.reelIfLoaded].compactMap { $0 }
            .flatMap(\.exports).filter(\.state.isActive).map(\.destination)
        return activeJobOutputs + Array(activeCoverExportDestinations) + reels
    }

    @discardableResult
    /// Queues each source with its committed edits. Batch exports use Batch's preset and custom settings.
    func enqueueExports(_ sources: [URL], preset: ExportTarget, aspect: ExportAspect,
                                location: Bool, batch: Bool, quick: QuickExportConfiguration? = nil,
                                tutorialSource: URL? = nil, tutorialBatch: Bool = false,
                                userPreset: UserExportPreset? = nil) -> Bool {
        // A Spot Heal stroke just painted may still be looking for its source.
        finishPendingRetouchCommits()
        if let tutorialSource, tutorials.run?.source == tutorialSource, tutorials.run?.pendingExport != nil {
            return false
        }
        let overrideDirectory = batch ? nil : (quick == nil ? exportDirectory : quick?.destination)
        let effectivePresetID = userPreset?.id ?? preset.rawValue
        let effectivePresetTitle = userPreset?.name ?? preset.title
        let filenameSlug = ProductionExport.presetFilenameSlug(effectivePresetID)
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
                if batch && GradeEngine.isVideo(source) && preset != .posterFrame {
                    settings.merge(batchFrameProcessing.exportSettingsDictionary(includeTargetFps: false)) { current, incoming in
                        current.isEmpty ? incoming : current
                    }
                    settings["autoTrackMasks"] = exportAutoTrackMasks ? "true" : "false"
                }
                settings.removeValue(forKey: "carouselSlides")
                settings.removeValue(forKey: "carouselAlign")
                let formats = try ProductionExport.outputExtensions(source: source, preset: effectivePresetID, settings: settings)
                guard !formats.isEmpty else {
                    skipped.append("\(source.itemName) is incompatible with \(effectivePresetTitle).")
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
                let applyHighFPSConform = GradeEngine.isVideo(source) && (batch || sources.count > 1)
                for ext in formats {
                    let stem = source.itemStem + "__" + filenameSlug
                    let destination = names.allocate(directory.appending(path: "\(stem).\(ext)"))
                    let batchConform = applyHighFPSConform ? batchConformHighFPS.frameRate : nil
                    pending.append(AppExportJob(source: source, destination: destination, grade: decision, preset: preset,
                                                aspect: aspect, location: location, settings: settings,
                                                conformHighFPS: batchConform,
                                                exportCover: includeCover, writeCaptionSidecar: exportWriteCaptionSidecar,
                                                userPresetID: userPreset?.id, userPresetTitle: userPreset?.name))
                }
            } catch {
                skipped.append("\(source.itemName) · \(FailureText.plainReason(for: error))")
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
                videoSettings: exportSettings(video: true, includeCarouselSplit: false),
                requestedAt: Date().timeIntervalSinceReferenceDate)
        }
        if let tutorialSource, let job = pending.first(where: { $0.source == tutorialSource }) {
            tutorials.exportQueued(job)
        }
        if tutorialBatch { tutorials.exportsQueued(pending) }
        guard queueExportRun(pending, name: exportRunName(pending)) else { return false }
        if let first = skipped.first {
            status = "Queued \(pending.count) exports. Skipped \(skipped.count). \(first)"
        } else if let quick {
            let outputFolder = quick.destination ?? defaultExportDirectory(for: firstJob.source, batch: false)
            status = "Queued \(effectivePresetTitle) · \(outputFolder.lastPathComponent)"
        }
        return true
    }

    func exportSettings(
        for source: URL,
        includeCarouselSplit: Bool = true,
        aspectOverride: ExportAspect? = nil
    ) -> [String: String] {
        let isVideo = GradeEngine.isVideo(source)
        var settings = exportSettings(video: isVideo, includeCarouselSplit: includeCarouselSplit, aspectOverride: aspectOverride)
        if activeExportBaseTarget == .posterFrame && isVideo && source == selection {
            let time: Double
            if posterFrameSource == .reelCover, grade.reelCover != nil,
               let coverSeconds = currentReelCoverResolved?.editedSeconds {
                time = coverSeconds
            } else {
                time = playhead.isFinite ? max(0, playhead) : 0
            }
            settings["time"] = String(format: "%.6f", locale: Locale(identifier: "en_US_POSIX"), time)
        }
        return settings
    }

    func exportSettings(
        video: Bool,
        includeCarouselSplit: Bool = true,
        aspectOverride: ExportAspect? = nil
    ) -> [String: String] {
        let target = activeExportBaseTarget
        let isUserPreset = selectedUserExportPreset != nil
        let effectiveAspect = aspectOverride ?? exportAspect
        let appliesVideoTargetSize = video && target != .posterFrame
        var settings = appliesVideoTargetSize ? deliveryBudget.settings(forVideo: true) : [:]
        if effectiveAspect == .keep && exportFill != .color {
            settings["fill"] = exportFill.rawValue
            if exportFill == .matte {
                settings["matteWidth"] = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), exportMatteWidth)
                settings["matteColor"] = exportMatteColor
            }
        } else if effectiveAspect == .keep && exportFillColor != "000000" {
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
        } else if !exportAutoTrackMasks {
            settings["autoTrackMasks"] = "false"
        } else if isUserPreset {
            settings["autoTrackMasks"] = "true"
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
        if video && target != .posterFrame {
            let fxSettings = exportFrameProcessing.exportSettingsDictionary(includeTargetFps: !target.isCustomPreset)
            for (key, value) in fxSettings where settings[key] == nil {
                settings[key] = value
            }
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
            // `fillExportFacts` schedules again once the file has been read.
            if job.missingFacts != nil { continue }
            // Hide Participants may have been turned on while it waited.
            let hidden = rawPictureUnavailableReason(for: job.source)
            guard let grade = job.grade, hidden == nil else {
                // Only a finished row releases its grade; a waiting row without one cannot be rendered.
                exportJobs[index].status = .failed
                exportJobs[index].error = hidden ?? "This export can no longer be rendered. Export it again."
                if job.isCombinedGroup, let groupID = job.groupID {
                    syncExportGroupBackgroundJob(groupID, failureDetail: exportJobs[index].error)
                } else {
                    let failedJob = exportJobs[index]
                    jobs.finish(
                        job.id,
                        state: .failed,
                        detail: failedJob.error,
                        attachment: exportActivityAttachment(for: failedJob),
                        actions: exportActivityActions(for: failedJob)
                    )
                }
                reportExportRunIfSettled(job.id)
                continue
            }
            let storage = ExportFailure.Storage(destination: job.destination)
            let retry = exportSpaceRetries[job.id] ?? []
            if storage.isPaused(in: pausedExportVolumes, retrying: retry) {
                if job.isCombinedGroup, let groupID = job.groupID {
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
            if job.isCombinedGroup, let groupID = job.groupID {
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
                var deliveries: [DeliveredFile] = []
                // The Shared list keeps the edit the file was made with, slowed down or not.
                var renderedGrade = grade
                let outcome = await ExportJobOutcome.run(destination: job.destination, scratch: storage.scratchParent) {
                    if !job.carouselSplitOutputs.isEmpty {
                        let result = try await ProductionExport.runCarouselSplitVerified(
                            source: job.source, grade: grade, destinations: job.carouselSplitOutputs,
                            preset: job.preset.rawValue, aspect: job.aspect.rawValue,
                            includeLocation: job.location, settings: job.settings
                        ) { [weak self] progress in
                            await self?.reportExportProgress(progress, id: job.id)
                        }
                        warnings = result.warnings
                        deliveries = result.slides.map { DeliveredFile(url: $0.destination, record: $0.delivery) }
                    } else {
                        var exportGrade = grade
                        if let conformTarget = job.conformHighFPS,
                           GradeEngine.isVideo(job.source),
                           !exportGrade.timeline.hasRetimeEdits {
                            let prepared = try? await MediaFormats.prepareVideoWithWarnings(job.source)
                            let asset = prepared?.makeAsset(preciseTiming: true) ?? AVURLAsset(url: job.source.mediaFile)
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
                                    ) {
                                        exportGrade.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceLength)
                                    }
                                }
                            }
                        }
                        renderedGrade = exportGrade
                        let result = try await ProductionExport.runVerified(
                            source: job.source, grade: exportGrade, destination: job.destination, preset: job.preset.rawValue,
                            aspect: job.aspect.rawValue, includeLocation: job.location, settings: job.settings,
                            onStaged: { [weak self] file in
                                if !retry.isEmpty { await self?.resumeExportScratch(job.id, at: file) }
                            }
                        ) { [weak self] progress in
                                await self?.reportExportProgress(progress, id: job.id)
                            }
                        warnings = result.warnings
                        deliveries = [DeliveredFile(url: job.destination, record: result.delivery)]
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
                                        preset: job.preset.rawValue, aspect: job.aspect.rawValue,
                                        includeLocation: job.location, settings: job.settings
                                    )
                                    coverOutput = cover.destination
                                    if let coverDelivery = cover.delivery {
                                        deliveries.append(DeliveredFile(url: cover.destination, record: coverDelivery))
                                    }
                                    warnings.append(contentsOf: cover.warnings)
                                } catch {
                                    warnings.append(FailureText(doing: "export the cover", unaffected: "The video was exported.", error: error).text)
                                }
                            }
                        }
                    }
                }
                profile?.record("export.end", trace: trace, since: trace, outcome: String(describing: outcome.state))
                let published = outcome.state == .done ? warnings : []
                let publishedCover = outcome.state == .done ? coverOutput : nil
                let publishedDeliveries = outcome.state == .done ? deliveries : []
                await self?.finishExport(job.id, outcome, warnings: published, coverOutput: publishedCover,
                                         deliveries: publishedDeliveries, grade: renderedGrade)
            }
        }
        exporting = !exportTasks.isEmpty
    }

    /// Lists `exports` in Activity: one row for a group, however many files it has.
    func trackQueuedExports(_ exports: [AppExportJob]) {
        for groupID in Set(exports.filter(\.isCombinedGroup).compactMap(\.groupID)) {
            ensureExportGroupBackgroundJob(groupID)
            syncExportGroupBackgroundJob(groupID)
        }
        let exports = exports.filter { !$0.isCombinedGroup }
        guard !exports.isEmpty else { return }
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
            noteExportRunProgress()
            detail = "Analysing motion"
            if let job = exportJobs.first(where: { $0.id == id }), job.isCombinedGroup, let groupID = job.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: detail)
            } else {
                jobs.updateFraction(id, fraction: clamped, detail: detail)
            }
            return
        case .encoding(let fraction):
            let clamped = fraction.isFinite ? min(1, max(0, fraction)) : 0
            exportJobProgress[id] = clamped
            noteExportRunProgress()
            let job = exportJobs.first(where: { $0.id == id })
            let hasFrameFX: Bool = if let job {
                job.settings["frameRateMode"] == FrameRateConversionMode.opticalFlow.rawValue
                    || job.settings["enhanceResolution"] == "true"
                    || (job.grade?.picture.motionBlur ?? 0) > 0
                    || (job.grade?.picture.temporalNoiseReduction == true && (job.grade?.picture.noiseReduction ?? 0) > 0)
            } else {
                false
            }
            detail = hasFrameFX ? "Encoding \(Int((clamped * 100).rounded()))% · Frame FX" : "Encoding video"
            if let job, job.isCombinedGroup, let groupID = job.groupID {
                syncExportGroupBackgroundJob(groupID, activeDetail: detail)
            } else {
                jobs.updateFraction(id, fraction: clamped, detail: detail)
            }
            return
        case .finalizing: detail = "Finishing video"
        case .remuxing: detail = "Packaging MKV"
        case .retrying: detail = "Adjusting export to fit target size"
        }
        if let job = exportJobs.first(where: { $0.id == id }), job.isCombinedGroup, let groupID = job.groupID {
            syncExportGroupBackgroundJob(groupID, activeDetail: detail)
        } else {
            jobs.run(id, detail: detail)
        }
    }

    func cancelExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }) else { return }
        let exportSetGroupID = exportJobs[index].isCombinedGroup ? exportJobs[index].groupID : nil
        if exportJobs[index].status == .waiting {
            exportJobs[index].status = .cancelled
            exportJobProgress[id] = nil
            exportSpaceRetries[id] = nil
            if let exportSetGroupID {
                syncExportGroupBackgroundJob(exportSetGroupID)
            } else {
                let cancelledJob = exportJobs[index]
                jobs.finish(
                    id,
                    state: .cancelled,
                    attachment: exportActivityAttachment(for: cancelledJob),
                    actions: exportActivityActions(for: cancelledJob)
                )
            }
            reportExportRunIfSettled(id)
            trimExportHistory()
        } else if let task = exportTasks[id] {
            if exportSetGroupID == nil { jobs.markCancelRequested(id) }
            task.cancel()
        }
    }

    func retryExport(_ id: UUID) {
        guard let index = exportJobs.firstIndex(where: { $0.id == id }),
              [.failed, .cancelled].contains(exportJobs[index].status), exportJobs[index].grade != nil,
              !refusesRawPicture(of: exportJobs[index].source) else { return }
        exportJobs[index].requestedAt = Date().timeIntervalSinceReferenceDate
        var names = ExportNames(reserving: reservedExportDestinations)
        if !exportJobs[index].carouselSplitOutputs.isEmpty {
            let previousFolder = exportJobs[index].groupDirectory ?? exportJobs[index].destination.deletingLastPathComponent()
            let folder = names.allocateDirectory(previousFolder)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                succeeded(doing: "create the export folder")
            } catch {
                report(error, doing: "create the export folder", unaffected: "Nothing was exported.")
                return
            }
            let total = exportJobs[index].carouselSplitOutputs.count
            let slug = ProductionExport.presetFilenameSlug(exportJobs[index].effectivePresetID)
            let stem = exportJobs[index].source.itemStem + "__" + slug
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
        if exportJobs[index].isCombinedGroup, let groupID = exportJobs[index].groupID {
            jobs.cancelFullDeliveryScan(for: groupID)
        } else {
            jobs.cancelFullDeliveryScan(for: id)
        }
        lastExportRun = nil
        exportJobs[index].status = .waiting
        exportJobs[index].error = nil
        exportJobs[index].remaining = nil
        exportJobs[index].deliveries = []
        if exportJobs[index].copyToClipboardAtChangeCount != nil {
            exportJobs[index].copyToClipboardAtChangeCount = ExportSuccessCenter.shared.pasteboard.changeCount
        }
        if exportJobs[index].isCombinedGroup, let groupID = exportJobs[index].groupID {
            ensureExportGroupBackgroundJob(groupID)
            syncExportGroupBackgroundJob(groupID, allowFractionDecrease: true)
        } else {
            trackQueuedExports([exportJobs[index]])
        }
        scheduleExports()
    }

    var hasPendingExports: Bool {
        !exportTasks.isEmpty || exportJobs.contains { $0.status == .waiting }
            || (unifyLoaded && unify.hasActiveWork)
            || FinishScreen.loaded?.hasPendingReel == true
            || (loadedRecord?.composite.isExporting == true)
            || (collectionsLoaded && collections.exporting)
            || (clipsLoaded && clips.exporting)
    }

    /// Wait for every pending export, including its final status update, before replying to a quit request.
    func cancelAllExports() async {
        let active = Array(exportTasks.values)
        let pending = exportJobs.filter { [.waiting, .rendering].contains($0.status) }.map(\.id)
        for id in pending { cancelExport(id) }
        if unifyLoaded { await unify.cancelAllWork() }
        await FinishScreen.loaded?.cancelReel()
        loadedRecord?.composite.cancelExport()
        for task in active { await task.value }
    }

    private func resumeExportScratch(_ id: UUID, at staged: URL) {
        guard let scratch = activeExportStorage[id]?.crossVolumeScratch,
              scratch == ExportFailure.volume(for: staged),
              exportSpaceRetries[id]?.remove(scratch) != nil else { return }
        pausedExportVolumes.remove(scratch)
    }

    private func finishExport(
        _ id: UUID,
        _ outcome: ExportJobOutcome,
        warnings reported: [String] = [],
        coverOutput: URL? = nil,
        deliveries reportedDeliveries: [DeliveredFile] = [],
        grade exportedGrade: Grade
    ) {
        exportTasks[id] = nil
        exportJobProgress[id] = nil
        let storage = activeExportStorage.removeValue(forKey: id)
        let retry = exportSpaceRetries.removeValue(forKey: id)
        // Warnings describe a published file, so only a success shows them.
        let warnings = outcome.state == .done ? reported : []
        let deliveries = outcome.state == .done ? reportedDeliveries : []
        let result: AppExportJob.Status = switch outcome.state {
        case .done: .done
        case .failed: .failed
        case .cancelled: .cancelled
        }
        let exportSetGroupID = exportJobs.first(where: { $0.id == id }).flatMap { $0.isCombinedGroup ? $0.groupID : nil }
        var finishedJob: AppExportJob?
        if let index = exportJobs.firstIndex(where: { $0.id == id }) {
            exportJobs[index].status = result
            exportJobs[index].error = outcome.detail
            exportJobs[index].remaining = outcome.remaining
            exportJobs[index].warnings = warnings
            exportJobs[index].deliveries = deliveries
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
                writeCaptionFile(at: index)
                let completedJob = exportJobs[index]
                ExportRecentPresetsStore.shared.recordCompletedExport(
                    presetID: completedJob.effectivePresetID,
                    isExportSet: completedJob.isExportSetGroup
                )
                // Sets and carousels pick their own presets, so only a plain export says what the person used last.
                if completedJob.groupID == nil || completedJob.groupKind == .files,
                   completedJob.carouselSplitOutputs.isEmpty, !isCaptureSession {
                    LastExportPresets.record(
                        completedJob.effectivePresetID,
                        kind: GradeEngine.isVideo(completedJob.source) ? .video : .photo,
                        requestedAt: completedJob.requestedAt)
                }
                if !isCaptureSession {
                    let outputs = completedJob.carouselSplitOutputs.isEmpty
                        ? [completedJob.destination]
                        : completedJob.carouselSplitOutputs
                    recordSharedExport(
                        source: completedJob.source,
                        outputs: outputs,
                        edit: libraryEdit(exportedGrade, bookmark: nil),
                        destinationID: completedJob.effectivePresetID,
                        destinationName: completedJob.effectivePresetTitle,
                        projectID: activeProject?.id,
                        projectPath: activeProject?.packageURL.path
                    )
                }
            }
            // A finished export keeps a receipt: name, size, location and any leftover file, not its grade.
            if result == .done {
                exportJobs[index].grade = nil
                if let retry, let storage { pausedExportVolumes.subtract(storage.pauses(in: retry)) }
            }
            if let volume = outcome.diskFullVolume {
                pausedExportVolumes.insert(volume)
            }
            finishedJob = exportJobs[index]
            let displayName = (!exportJobs[index].carouselSplitOutputs.isEmpty ? exportJobs[index].groupTitle : nil)
                ?? exportJobs[index].destination.lastPathComponent
            status = outcome.detail
                ?? ([result.rawValue.capitalized, displayName] + warnings)
                    .joined(separator: " · ")
        }
        if exportSetGroupID == nil {
            let attachment = finishedJob.map { exportActivityAttachment(for: $0) }
            let actions = finishedJob.map { exportActivityActions(for: $0) }
            switch outcome.state {
            case .done:
                let outputURL = finishedJob.map { exportActivityPrimaryURL(for: $0) }
                jobs.finish(
                    id,
                    detail: warnings.isEmpty ? nil : warnings.joined(separator: " "),
                    outputURL: outputURL,
                    attachment: attachment,
                    actions: actions,
                    deliveries: deliveries,
                    exportWarnings: warnings
                )
            case .failed:
                jobs.finish(
                    id,
                    state: .failed,
                    detail: outcome.detail,
                    remaining: outcome.remaining,
                    attachment: attachment,
                    actions: actions,
                    technicalDetail: outcome.technicalDetail
                )
            case .cancelled:
                jobs.finish(
                    id,
                    state: .cancelled,
                    attachment: attachment,
                    actions: actions
                )
            }
        }
        if let exportSetGroupID {
            if outcome.state == .failed, let remaining = outcome.remaining {
                jobs.recordRemainingFile(message: outcome.detail ?? "Export failed.", url: remaining)
            }
            syncExportGroupBackgroundJob(exportSetGroupID, remaining: outcome.remaining, failureDetail: outcome.detail)
        }
        noteExportRunProgress()
        reportExportRunIfSettled(id)
        trimExportHistory()
        scheduleExports()
    }

    func exportActivityPrimaryURL(for job: AppExportJob) -> URL {
        if !job.carouselSplitOutputs.isEmpty {
            return job.groupDirectory ?? job.carouselSplitOutputs[0]
        }
        return job.destination
    }

    func exportActivityShareableOutputs(for job: AppExportJob) -> [URL] {
        if !job.carouselSplitOutputs.isEmpty {
            return job.carouselSplitOutputs
        }
        return [job.destination] + (job.coverOutput.map { [$0] } ?? [])
    }

    func exportActivityAttachment(for job: AppExportJob) -> ActivityAttachment {
        let outputs = exportActivityShareableOutputs(for: job)
        let primaryURL = exportActivityPrimaryURL(for: job)
        let secondaryURLs = outputs.filter { $0 != primaryURL }
        let canSave = job.status == .done && outputs.contains { PhotosWorkspace.canSave($0) }
        let hasCaption = !postNotes(for: job.source).caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return ActivityAttachment(
            byteSize: job.actualBytes,
            warningCount: job.warnings.count,
            resultCount: job.status == .done ? outputs.count : 0,
            canRetry: (job.status == .failed || job.status == .cancelled) && job.grade != nil,
            canSaveToPhotos: canSave,
            hasCaption: hasCaption,
            secondaryURLs: secondaryURLs,
            remainingFileURL: job.remaining
        )
    }

    func exportActivityActions(for job: AppExportJob) -> ActivityRowActions {
        let jobID = job.id
        let source = job.source
        let outputs = exportActivityShareableOutputs(for: job)
        let primaryURL = exportActivityPrimaryURL(for: job)
        let isDone = job.status == .done
        let canRetry = (job.status == .failed || job.status == .cancelled) && job.grade != nil
        let remaining = job.remaining
        let hasCaption = !postNotes(for: source).caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isSplit = !job.carouselSplitOutputs.isEmpty
        let splitOutputs = job.carouselSplitOutputs
        let groupID = job.groupID
        let destination = job.destination
        let canSave = isDone && outputs.contains { PhotosWorkspace.canSave($0) }

        return ActivityRowActions(
            onReveal: isDone ? {
                if isSplit {
                    let existing = splitOutputs.filter { FileManager.default.fileExists(atPath: $0.path) }
                    if !existing.isEmpty {
                        NSWorkspace.shared.activateFileViewerSelecting(existing)
                    } else if FileManager.default.fileExists(atPath: primaryURL.path) {
                        NSWorkspace.shared.activateFileViewerSelecting([primaryURL])
                    }
                } else if FileManager.default.fileExists(atPath: destination.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                }
            } : nil,
            onShare: isDone ? {
                let shareable = ShareButton.shareableOutputs(finished: true, outputs: outputs)
                guard !shareable.isEmpty else { return }
                ShareButton.present(urls: shareable)
            } : nil,
            onSaveToPhotos: canSave ? { [weak self] in
                guard let self else { return }
                let album = LuttySettings.shared.photosDestinationAlbum
                if isSplit {
                    self.photos.saveBatch(splitOutputs, groupID: groupID ?? jobID, albumName: album, jobs: self.jobs)
                } else {
                    self.photos.save(destination, exportID: jobID, albumName: album, jobs: self.jobs)
                }
            } : nil,
            onCopyPath: isDone ? { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(primaryURL.path, forType: .string)
                self?.status = "Copied path to clipboard."
            } : nil,
            onCopyCaption: (isDone && hasCaption) ? { [weak self] in
                _ = self?.copyCaptionToPasteboard(for: source)
            } : nil,
            onRetry: canRetry ? { [weak self] in
                self?.retryExport(jobID)
            } : nil,
            onShowRemaining: remaining.map { url in
                { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            },
            onDismiss: { [weak self] in
                self?.exportJobs.removeAll { $0.id == jobID && $0.status != .waiting && $0.status != .rendering }
                if self?.lastExportRun?.activityJobID == jobID {
                    self?.lastExportRun = nil
                }
            }
        )
    }

    /// True when automatic Finder reveal after export should fire (disabled in tests, UI capture, and headless runs).
    private static var shouldAutoRevealExportsInFinder: Bool {
        let env = ProcessInfo.processInfo.environment
        return env["XCTestConfigurationFilePath"] == nil
            && env["LUTTY_UI_CAPTURE"] == nil
            && env["LUTTY_HEADLESS"] == nil
            && env["LUTTY_NO_FINDER_REVEAL"] == nil
    }

    /// Unified post-export handoff helper shared by `.mediaEdit`, `.carousel`, `.exportSet`,
    /// `.reel`, `.composite`, `.reelCover`, and `.frameCapture` (Plan 117 §2.5, Plan 131).
    @discardableResult
    func didCompleteExportHandoff(
        outputs: [URL],
        captionText: String? = nil,
        sidecarText: String? = nil,
        sidecarDestination: URL? = nil,
        copyCaption: Bool = true,
        announceCompletion: Bool = true,
        findingsCount: Int = 0,
        checkState: ExportSuccessNotice.CheckState = .checked,
        seeReportJobID: UUID? = nil
    ) -> URL? {
        if !outputs.isEmpty {
            lastCompletedExportOutputs = outputs
        }
        var writtenSidecar: URL? = nil
        if let sidecarText, let sidecarDestination,
           !sidecarText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            writtenSidecar = try? PostNotes.writeSidecar(text: sidecarText, beside: sidecarDestination)
        }
        if copyCaption, LuttySettings.shared.copyCaptionAfterExport, let captionText {
            let trimmed = captionText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(trimmed, forType: .string)
            }
        }
        if announceCompletion && !outputs.isEmpty {
            let existingOutputs = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
            let checkSuffix: String = if findingsCount > 0 {
                " · \(DeliveredFile.thingsToCheckPhrase(findingsCount))"
            } else if checkState == .notChecked {
                " · Not checked"
            } else if checkState == .partlyChecked {
                " · Partly checked"
            } else {
                ""
            }
            if outputs.count == 1, let first = outputs.first {
                lastCommandNotice = "Exported \(first.lastPathComponent)\(checkSuffix)"
            } else {
                lastCommandNotice = "Exported \(outputs.count) files\(checkSuffix)"
            }
            let needsReport = findingsCount > 0 || checkState != .checked
            let seeReport: (() -> Void)? = (needsReport && seeReportJobID != nil) ? { [weak self] in
                if let jobID = seeReportJobID {
                    self?.jobs.requestShowDeliveryReport(for: jobID)
                }
            } : nil
            ExportSuccessCenter.shared.show(
                outputs: existingOutputs.isEmpty ? outputs : existingOutputs,
                findingsCount: findingsCount,
                checkState: checkState,
                seeReport: seeReport
            )
            // Finder stays back when there are findings or the check could not finish so it doesn't cover the report notice.
            if findingsCount == 0 && checkState == .checked {
                revealAfterExport(outputs)
            }
        }
        return writtenSidecar
    }

    /// Shows finished files in Finder, when the person asked for that in Settings.
    func revealAfterExport(_ outputs: [URL]) {
        let existing = outputs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty, !isCaptureSession, LuttySettings.shared.revealInFinderAfterExport,
              Self.shouldAutoRevealExportsInFinder else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing)
    }

    /// Unified post-export handoff triggered when a `.reel` (Unify) export completes.
    func handleCompletedReelExport(output: URL, delivery: DeliveredFile? = nil, jobID: UUID? = nil) {
        let reelSettings = activeProject?.exportConfiguration.reel ?? ReelExportSettings()
        let notes = PostNotes(caption: reelSettings.postCaption, altText: reelSettings.postAltText)
        let sidecarText = reelSettings.writeCaptionSidecar ? notes.sidecarText() : nil
        let deliveries = delivery.map { [$0] } ?? []
        _ = didCompleteExportHandoff(
            outputs: [output],
            captionText: reelSettings.postCaption,
            sidecarText: sidecarText,
            sidecarDestination: output,
            findingsCount: delivery?.findingAlertCount ?? 0,
            checkState: ExportSuccessNotice.checkState(for: deliveries, outputs: [output]),
            seeReportJobID: delivery == nil ? nil : jobID
        )
        if reelSettings.exportReelCover, unifyLoaded, let prepared = unify.prepared {
            exportUnifyReelCover(
                beside: output,
                prepared: prepared,
                reelSettings: reelSettings,
                logStandaloneDelivery: false
            )
        }
    }

    /// Unified post-export handoff triggered when a `.composite` video export completes.
    func handleCompletedCompositeExport(output: URL, delivery: DeliveredFile? = nil, jobID: UUID? = nil) {
        let compSettings = activeProject?.exportConfiguration.composite ?? CompositeExportSettings()
        let text: String
        if let project = loadedRecord?.composite.project {
            text = compositePostNotesExportText(for: project, settings: compSettings)
        } else {
            text = compSettings.postDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let deliveries = delivery.map { [$0] } ?? []
        _ = didCompleteExportHandoff(
            outputs: [output],
            captionText: text,
            sidecarText: compSettings.writeCaptionSidecar ? text : nil,
            sidecarDestination: output,
            findingsCount: delivery?.findingAlertCount ?? 0,
            checkState: ExportSuccessNotice.checkState(for: deliveries, outputs: [output]),
            seeReportJobID: delivery == nil ? nil : jobID
        )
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

    // MARK: - Plan 74 Export & Batch UI Helpers (`UX-096`–`UX-107`, `UX-215`)

    /// Verified collision rule matching `ExportNames.allocate(_:)` (`UX-102`).
    static let exportCollisionRuleDescription = "Existing files are kept; new files get a suffix (-1, -2, …)."

    /// True when `url` is a bundled example file inside the app bundle.
    func isBundledExampleMedia(_ url: URL?) -> Bool {
        guard let url, let resourcePath = Bundle.main.resourceURL?.path else { return false }
        return url.path.hasPrefix(resourcePath + "/")
    }

    /// Standardised destination wording shared across Export, Batch, Quick Export and pinned headers (`UX-102`).
    func exportDestinationPhrase(
        directory: URL?,
        scope: AppExportScope = .current,
        batch: Bool = false,
        sampleURL: URL? = nil
    ) -> (label: String, tooltip: String) {
        let probeURL = sampleURL ?? selection
        if !batch, let directory {
            let folderName = directory.lastPathComponent.isEmpty ? directory.path : directory.lastPathComponent
            let parentName = directory.deletingLastPathComponent().lastPathComponent
            let label = (!parentName.isEmpty && parentName != "/")
                ? "Folder: \(folderName) (…/\(parentName))"
                : "Folder: \(folderName)"
            return (label, directory.path)
        }
        if !batch, let project = activeProject, !project.isScratch,
           project.exportConfiguration.destination == .projectExportsFolder {
            let label = ProjectExportPlan.resolveDestinationLabel(
                configuration: project.exportConfiguration,
                projectName: project.displayName,
                packageURL: project.packageURL,
                isScratch: false,
                isBundledExample: isBundledExampleMedia(probeURL)
            )
            let resolved = ProjectExportPlan.resolveDestinationURL(
                configuration: project.exportConfiguration,
                projectName: project.displayName,
                packageURL: project.packageURL,
                isScratch: false,
                firstSourceURL: probeURL,
                isBundledExample: isBundledExampleMedia(probeURL)
            ).path
            return ("Project Exports folder (\(label))", resolved)
        }
        if isBundledExampleMedia(probeURL) {
            let folder = batch ? "Documents/export-batch/" : "Documents/export/"
            let resolved = probeURL.map { defaultExportDirectory(for: $0, batch: batch).path }
                ?? URL.documentsDirectory.appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory).path
            return ("\(folder) (examples live inside the app)", resolved)
        }
        if batch {
            let resolved = probeURL.map { defaultExportDirectory(for: $0, batch: true).path }
                ?? "export-batch/ beside each source"
            return ("Beside each source, in export-batch/", resolved)
        }
        let label = scope == .current ? "Beside source, in export/" : "Beside each source, in export/"
        let resolved = probeURL.map { defaultExportDirectory(for: $0, batch: false).path }
            ?? "export/ beside each source"
        return (label, resolved)
    }

    /// Live example output filename derived from the first compatible target and `export plan` rules (`UX-102`).
    var exportExampleFilenameLine: String? {
        let scoped = exportScopedURLs(for: exportScope)
        guard !scoped.isEmpty else { return nil }
        if batchExportMode == .exportSet { return selectedExportSet.flatMap { exampleFilenameLine($0, for: scoped) } }
        let presetID = activeExportPresetID
        let slug = ProductionExport.presetFilenameSlug(presetID)
        if isCarouselSplitActive, exportScope == .current, let source = selection {
            let stem = source.itemStem
            let firstSlide = ExportNames.numberedPrefix(index: 1, total: carouselSplitSlides) + "\(stem)__\(slug).jpg"
            return "\(carouselSplitSlides) files, e.g. \(firstSlide)"
        }
        var compatibleCount = 0
        var firstExample: String?
        for source in scoped {
            let settings = exportSettings(for: source, includeCarouselSplit: false)
            guard let formats = try? ProductionExport.outputExtensions(source: source, preset: presetID, settings: settings),
                  !formats.isEmpty else { continue }
            compatibleCount += formats.count
            if firstExample == nil, let ext = formats.first {
                let stem = source.itemStem
                firstExample = "\(stem)__\(slug).\(ext)"
            }
        }
        guard let firstExample else { return nil }
        if compatibleCount > 1 {
            return "\(compatibleCount) files, e.g. \(firstExample)"
        }
        return "e.g. \(firstExample)"
    }

    /// Live example output filename for Batch › Export (`UX-102`).
    func batchExampleFilenameLine(for targets: [URL]) -> String? {
        guard !targets.isEmpty else { return nil }
        switch batchExportMode {
        case .carousel:
            let ordered = orderedBatchCarouselTargets(from: targets)
            let plan = CarouselBatchPlan.resolve(
                sources: ordered,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: batchCarouselOptions
            )
            guard let first = plan.slides.first else { return nil }
            let name = first.destination.lastPathComponent
            return plan.slides.count > 1 ? "\(plan.slides.count) slides, e.g. \(name)" : "e.g. \(name)"
        case .exportSet:
            return selectedBatchExportSet.flatMap { exampleFilenameLine($0, for: targets) }
        case .files:
            let photoPresetID = effectiveBatchPhotoPresetID
            let videoPresetID = effectiveBatchVideoPresetID
            var totalOutputs = 0
            var firstExample: String?
            for source in targets {
                let isVideo = GradeEngine.isVideo(source)
                let presetID = isVideo ? videoPresetID : photoPresetID
                let settings: [String: String] = if presetID == ExportTarget.customVideo.rawValue || presetID == ExportTarget.customPhoto.rawValue || presetID == ExportTarget.custom.rawValue {
                    batchCustomExport.settings(video: isVideo)
                } else {
                    [:]
                }
                guard let formats = try? ProductionExport.outputExtensions(source: source, preset: presetID, settings: settings),
                      !formats.isEmpty else { continue }
                totalOutputs += formats.count
                if firstExample == nil, let ext = formats.first {
                    let stem = source.itemStem
                    let slug = ProductionExport.presetFilenameSlug(presetID)
                    firstExample = "\(stem)__\(slug).\(ext)"
                }
            }
            guard let firstExample else { return nil }
            return totalOutputs > 1 ? "\(totalOutputs) files, e.g. \(firstExample)" : "e.g. \(firstExample)"
        }
    }

    private func exampleFilenameLine(_ set: ExportSet, for targets: [URL]) -> String? {
        var total = 0
        var example: String?
        for source in targets {
            for member in set.members {
                let settings = member.resolvedSettings(for: source)
                guard let formats = try? ProductionExport.outputExtensions(source: source, preset: member.preset, settings: settings),
                      let ext = formats.first else { continue }
                total += formats.count
                if example == nil {
                    let stem = source.itemStem
                    example = "\(stem)__\(ProductionExport.presetFilenameSlug(member.preset)).\(ext)"
                }
            }
        }
        guard let example else { return nil }
        return total > 1 ? "\(total) files, e.g. \(example)" : "e.g. \(example)"
    }

    /// Why Export can't run, in words that name the action, and the section that fixes it. An empty section ID means
    /// the fix is in the Files menu, which is always on screen, so there is nothing to open.
    var exportHeaderBlockedReason: (message: String, detail: String, sectionID: String)? {
        if batchExportMode == .exportSet {
            if let reason = exportSetUnavailableReason(selectedExportSet, scope: exportScope) {
                let fixesInFiles = selection != nil && exportScopedURLs(for: exportScope).isEmpty
                return (reason, reason, selection == nil ? "media.library" : fixesInFiles ? "" : "export.sets")
            }
            let modelReport = exportModelPreflightReport
            if modelReport.isFullyBlocked, let summary = modelReport.headerSummary {
                return (summary, "Download the required on-device model in Settings › On-Device Models before exporting.", "settings.models.available")
            }
            return nil
        }
        if batchExportMode == .carousel {
            if effectiveCarouselDeliveryMode == .splitPanorama {
                if let reason = carouselSplitUnavailableReason {
                    let section = selection == nil ? "media.library" : "export.carousel"
                    return (selection == nil ? "Open a photo to split" : reason, reason, section)
                }
                let modelReport = exportModelPreflightReport
                if modelReport.isFullyBlocked, let summary = modelReport.headerSummary {
                    return (summary, "Download the required on-device model in Settings › On-Device Models before exporting.", "settings.models.available")
                }
                return nil
            }
            let scoped = exportScopedURLs(for: exportScope)
            if scoped.isEmpty {
                return selection == nil
                    ? ("Open files for the carousel", "A carousel is made from the files in the Media Tray.", "media.library")
                    : (emptyExportScopeReason, "A carousel is made from two or more files.", "")
            }
            if scoped.count < 2 {
                return (ProjectExportPlan.carouselNeedsMoreFiles, "Choose another group under Files, or split one photo with Split Panorama.", "")
            }
            let ordered = orderedBatchCarouselTargets(from: scoped)
            let plan = CarouselBatchPlan.resolve(
                sources: ordered,
                directory: URL(fileURLWithPath: "/carousel-preview", isDirectory: true),
                options: batchCarouselOptions
            )
            if plan.slides.isEmpty {
                return ("None of these files can be \(batchCarouselOptions.frame.title) slides", "Choose another carousel frame.", "export.carousel")
            }
            let modelReport = exportModelPreflightReport
            if modelReport.isFullyBlocked, let summary = modelReport.headerSummary {
                return (summary, "Download the required on-device model in Settings › On-Device Models before exporting.", "settings.models.available")
            }
            return nil
        }
        let scoped = exportScopedURLs(for: exportScope)
        let isMixedScope = exportScope != .current
            && scoped.contains(where: GradeEngine.isStill)
            && scoped.contains(where: GradeEngine.isVideo)
        if !isMixedScope, let unavailable = exportUnavailableReason(preset: exportTarget, scope: exportScope) {
            if selection == nil {
                return ("Open a photo or video to export", unavailable, "media.library")
            }
            if scoped.isEmpty {
                return (emptyExportScopeReason, unavailable, "")
            }
            if isCarouselSplitActive && exportScope != .current {
                return ("Choose Current file under Files to split a panorama", unavailable, "")
            }
            if !outputsStillInExportInspector && deliveryBudget.enabled && deliveryBudget.targetBytes == nil {
                return ("Set a target size", unavailable, "export.settings")
            }
            return (unavailable, "Choose a preset that fits these files.", "export.presets")
        }
        let modelReport = exportModelPreflightReport
        if modelReport.isFullyBlocked, let summary = modelReport.headerSummary {
            return (summary, "Download the required on-device model in Settings › On-Device Models before exporting.", "settings.models.available")
        }
        if let srBlocker = exportSuperResolutionBlocker {
            return srBlocker
        }
        if let voiceBlocker = exportVoiceReplacementBlocker {
            return voiceBlocker
        }
        if let screenBlocker = exportPictureReplacementBlocker {
            return screenBlocker
        }
        return nil
    }

    /// What to do when the chosen group of files is empty.
    private var emptyExportScopeReason: String {
        switch exportScope {
        case .current: "Open a photo or video to export"
        case .selected: "Select files in the Media Tray, or choose another group under Files"
        case .filtered: "No files are shown. Clear the filters, or choose another group under Files"
        case .picked: "Give files five stars with P, or choose another group under Files"
        }
    }

    /// Payload-labelled Quick Export title (`UX-105`, Plan 117 §2.4), always reflecting the active project's
    /// live saved `ProjectExportConfiguration` across `.mediaEdit`, `.reel`, and `.composite`.
    var quickExportPayloadTitle: String? {
        quickExportPayloadTitle(mediaEditPlan: mediaEditExportPlan())
    }

    /// `quickExportPayloadTitle` and `quickExportDestinationLabel` from one plan, which reads the whole scope.
    var quickExportLabels: (title: String?, destination: String) {
        guard activeProject?.kind != .stream else { return (nil, quickExportDestinationLabel) }
        let plan = currentProjectExportPlan()
        return (quickExportPayloadTitle(mediaEditPlan: plan), plan.destinationLabel)
    }

    private func quickExportPayloadTitle(mediaEditPlan: @autoclosure () -> ProjectExportPlan) -> String? {
        switch activeProject?.kind ?? .mediaEdit {
        case .mediaEdit:
            switch batchExportMode {
            case .files:
                let plan = mediaEditPlan()
                if plan.targetCount > 1 {
                    return "Quick Export: \(plan.actionTitle)"
                }
                return "Quick Export: \(activeExportPresetTitle)"
            case .carousel:
                if effectiveCarouselDeliveryMode == .splitPanorama {
                    let count = CarouselSplitPlan.slideRange.contains(carouselSplitSlides)
                        ? carouselSplitSlides
                        : recommendedCarouselSplitSlides
                    return "Quick Export: \(count)-Slide Split"
                }
                let count = exportScopedURLs(for: exportScope).count
                return count > 0 ? "Quick Export: Carousel (\(count) Slides)" : "Quick Export: Carousel"
            case .exportSet:
                return "Quick Export: \(selectedExportSet?.name ?? "Export Set")"
            }
        case .reel:
            let name = activeProject?.displayName ?? "Reel"
            let size = unifyLoaded ? unify.options.canvas.size : UnifyOptions.Canvas.landscape1080.size
            return "Quick Export: Reel (\(name) · \(Int(size.width))×\(Int(size.height)))"
        case .composite:
            let name = activeProject?.displayName ?? "Composite"
            let out = loadedRecord?.composite.project.output ?? CompositeOutputSettings()
            return "Quick Export: Composite (\(name) · \(out.width)×\(out.height))"
        case .stream:
            return nil
        }
    }

    /// Standardised destination caption for Quick Export (`UX-102`, Plan 117 §2.4).
    var quickExportDestinationLabel: String {
        switch activeProject?.kind ?? .mediaEdit {
        case .mediaEdit, .reel, .composite:
            return currentProjectExportPlan().destinationLabel
        case .stream:
            return "Virtual display (On Air)"
        }
    }

    /// Quick Export always executes the live saved `ProjectExportConfiguration` (Plan 117 §2.4),
    /// so it never diverges from the visible Export inspector.
    var quickExportDivergenceWarning: String? { nil }

    // MARK: - Recent Deliveries Projection (Sibling B Boundary, Plan 117 §2.5)

    /// Clean read-only projection of media export deliveries consumed by `UnifiedExportQueueView`,
    /// isolating Export handoff UI from the underlying job ledger.
    enum ExportDeliveryEntry: Identifiable {
        case single(AppExportJob)
        /// Everything one press of Export made: several files, a carousel or an export set.
        case group(id: UUID, jobs: [AppExportJob])

        var id: UUID {
            switch self {
            case .single(let job): job.id
            case .group(let id, _): id
            }
        }

        var jobs: [AppExportJob] {
            switch self {
            case .single(let job): [job]
            case .group(_, let jobs): jobs
            }
        }

        var isActive: Bool { jobs.contains { $0.status == .waiting || $0.status == .rendering } }
    }

    var recentExportDeliveries: [ExportDeliveryEntry] {
        var entries: [ExportDeliveryEntry] = []
        var groupedIndices: [UUID: Int] = [:]
        for job in exportJobs {
            guard job.isCombinedGroup, let groupID = job.groupID else {
                entries.append(.single(job))
                continue
            }
            if let existing = groupedIndices[groupID] {
                entries[existing] = .group(id: groupID, jobs: entries[existing].jobs + [job])
            } else {
                groupedIndices[groupID] = entries.count
                entries.append(.group(id: groupID, jobs: [job]))
            }
        }
        return entries
    }

    // MARK: - Single Authoritative Stage Label (`Plan 117 §2.3`)

    /// Single authoritative passive stage label for Export preview, rendered exclusively via
    /// `PreviewOverlays.resolvedStagePill()` (Plan 117 §2.3).
    var exportPreviewStageLabel: String? {
        guard page == .export,
              (activeProject?.kind ?? .mediaEdit) == .mediaEdit,
              selection != nil else { return nil }
        if batchExportMode == .carousel {
            if isCarouselSplitActive, let split = currentCarouselSplitPlan {
                return "Export preview · Split Panorama · \(split.slideCount) slides (\(split.slideWidth) × \(split.slideHeight))"
            }
            let frameTitle = batchCarouselOptions.frame.rawValue
            if exportPreviewSource == selection, let plan = exportPreviewPlan {
                let framingWord = exportPreviewFramingWord(for: plan, aspect: ExportAspect(rawValue: batchCarouselOptions.aspect) ?? .keep)
                return "Export preview · Carousel \(frameTitle) · \(plan.width) × \(plan.height) · \(framingWord)"
            }
            return "Export preview · Carousel \(frameTitle)"
        }
        if batchExportMode == .exportSet {
            let setName = exportSetPreviewMember.map { exportPresetTitle(for: $0.preset) }
                ?? selectedExportSet?.name ?? "Export Set"
            if exportPreviewSource == selection, let plan = exportPreviewPlan {
                return "Export preview · \(setName) · \(plan.width) × \(plan.height)"
            }
            return "Export preview · \(setName)"
        }
        if exportPreviewSource == selection, let plan = exportPreviewPlan {
            let framingWord = exportPreviewFramingWord(for: plan, aspect: exportAspect)
            return "Export preview · \(activeExportPresetTitle) · \(plan.width) × \(plan.height) · \(framingWord)"
        }
        return "Export preview · \(activeExportPresetTitle)"
    }

    private func exportPreviewFramingWord(for plan: ProductionExport.Plan, aspect: ExportAspect) -> String {
        if aspect == .set {
            if plan.croppedAroundPeople { return "cropped around people" }
            if sourceSize.width > 0, sourceSize.height > 0, plan.width > 0, plan.height > 0 {
                let picture = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
                if picture.width > 0, picture.height > 0 {
                    let pictureRatio = Double(picture.width / picture.height)
                    let outputRatio = Double(plan.width) / Double(plan.height)
                    if abs(pictureRatio - outputRatio) / outputRatio <= 0.015 { return "fit" }
                }
            }
            return "cropped"
        }
        if let contentRect = exportPreviewContentRect,
           contentRect.minX > 1 || contentRect.minY > 1
            || (CGFloat(plan.width) - contentRect.maxX) > 1
            || (CGFloat(plan.height) - contentRect.maxY) > 1 {
            return "padded"
        }
        return "fit"
    }

    // MARK: - Crop vs Preset Reconciliation & Text-in-Matte (`UX-107`)

    /// True when the current file has a committed non-original crop.
    var hasCommittedCrop: Bool {
        grade.crop != .original || grade.cropRectangle != nil
    }

    /// Numeric aspect ratio (`width / height`) of the current file's committed crop, or `nil` when uncropped.
    var currentCommittedCropAspectRatio: Double? {
        guard hasCommittedCrop else { return nil }
        if sourceSize.width > 0, sourceSize.height > 0 {
            let bounds = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize))
            if bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite {
                return Double(bounds.width / bounds.height)
            }
        }
        if let ratio = grade.crop.ratio { return ratio }
        if grade.crop == .custom, let custom = grade.customCropRatio, custom > 0 { return custom }
        return nil
    }

    /// Readable ratio label for the current file's committed crop (e.g. `"9:16"`, `"4:5"`, `"1:1"`).
    var currentCommittedCropLabel: String? {
        guard let ratio = currentCommittedCropAspectRatio else { return nil }
        if grade.crop != .original && grade.crop != .custom {
            return grade.crop.rawValue
        }
        let standard: [(String, Double)] = [
            ("9:16", 9.0 / 16.0),
            ("2:3", 2.0 / 3.0),
            ("3:4", 3.0 / 4.0),
            ("4:5", 4.0 / 5.0),
            ("1:1", 1.0),
            ("5:4", 5.0 / 4.0),
            ("4:3", 4.0 / 3.0),
            ("3:2", 3.0 / 2.0),
            ("16:9", 16.0 / 9.0),
        ]
        if let match = standard.first(where: { abs($0.1 - ratio) / max($0.1, 0.001) <= 0.03 }) {
            return match.0
        }
        return String(format: "%.2f:1", locale: Locale(identifier: "en_GB"), ratio)
    }

    /// True when `target` has a fixed aspect ratio matching the current file's committed crop (`UX-107`).
    func exportTargetMatchesCurrentCrop(_ target: ExportTarget) -> Bool {
        guard let cropRatio = currentCommittedCropAspectRatio,
              let presetRatio = target.definition?.targetAspectRatio else { return false }
        return abs(cropRatio - presetRatio) / max(presetRatio, 0.001) <= 0.025
    }

    /// Non-nil when the current file's committed crop conflicts with the active preset's fixed aspect ratio (`UX-107`).
    var exportCropReconciliation: (cropLabel: String, presetTitle: String, matchingPreset: ExportTarget?)? {
        guard !isCarouselSplitActive,
              let cropRatio = currentCommittedCropAspectRatio,
              let cropLabel = currentCommittedCropLabel,
              let presetRatio = activeExportBaseTarget.definition?.targetAspectRatio else { return nil }
        guard abs(cropRatio - presetRatio) / max(presetRatio, 0.001) > 0.025 else { return nil }
        let candidates = ExportTarget.presets(for: exportMediaMode)
        let bestMatch = candidates.first { candidate in
            guard let r = candidate.definition?.targetAspectRatio else { return false }
            return abs(r - cropRatio) / max(r, 0.001) <= 0.025
        }
        return (cropLabel: cropLabel, presetTitle: activeExportBaseTarget.tileTitle, matchingPreset: bestMatch)
    }

    /// Pixel rectangle occupied by the cropped picture inside `exportPreviewPlan` (`UX-107`, Batch 2 `Viewer.swift` hook).
    var exportPreviewContentRect: CGRect? {
        guard let plan = exportPreviewPlan else { return nil }
        let cropSize: CGSize
        if sourceSize.width > 0, sourceSize.height > 0 {
            cropSize = grade.cropBounds(in: CGRect(origin: .zero, size: sourceSize)).size
        } else {
            cropSize = plan.crop.size
        }
        return InstagramPreflight.contentRect(
            sourceCropSize: cropSize,
            outputSize: CGSize(width: plan.width, height: plan.height),
            aspect: exportPreviewAspect.rawValue,
            fill: exportPreviewAspect == .keep ? plan.fill ?? exportFill : nil,
            matteWidth: plan.matteWidth ?? exportMatteWidth
        )
    }

    /// Enabled text overlays / watermarks sitting inside the padded matte of the active export preview (`UX-107`).
    var exportTextOverlaysInMatte: [TextOverlay] {
        guard let plan = exportPreviewPlan,
              let contentRect = exportPreviewContentRect,
              !grade.textOverlays.isEmpty else { return [] }
        return InstagramPreflight.textOverlaysIntersectingMatte(
            overlays: grade.textOverlays,
            outputSize: CGSize(width: plan.width, height: plan.height),
            contentRect: contentRect,
            context: currentTextTokenContext
        )
    }

    /// Moves every text overlay intersecting the padded matte back inside the cropped picture as one undoable Text edit (`UX-107`).
    func reanchorTextOverlaysToCrop() {
        guard selection != nil,
              let plan = exportPreviewPlan,
              let contentRect = exportPreviewContentRect else { return }
        let updated = InstagramPreflight.reanchorTextOverlaysToCrop(
            grade.textOverlays,
            outputSize: CGSize(width: plan.width, height: plan.height),
            contentRect: contentRect,
            context: currentTextTokenContext
        )
        guard updated != grade.textOverlays else { return }
        var next = grade
        next.textOverlays = updated
        edit("Re-anchor Text to Crop", scope: .text, grade: next)
        lastCommandNotice = "Re-anchored text inside crop — ⌘Z restores"
        status = "Re-anchored text overlays inside the cropped picture."
    }

    /// Jumps to Picture › Crop & Framing and enters the explicit crop tool (`UX-101`, `UX-107`).
    func openCropInPicture() {
        openInspectorSection("picture.crop")
        if selection != nil {
            beginCrop()
        }
    }

    // MARK: - Model Preflight Helpers (`UX-215`)

    /// Returns the live `ModelStatus` for `modelID`, avoiding false-positive `.notInstalled` blockers
    /// before `ModelStoreController` finishes its initial disk refresh (`A-B4`).
    func modelPreflightStatus(for modelID: String) -> ModelStatus {
        guard !models.rows.isEmpty else {
            return .installed(version: "pending-refresh")
        }
        return models.rows[modelID]?.status ?? .notInstalled
    }

    /// Evaluates required ML models across `urls` using live `ModelStoreController` state.
    func modelPreflightReport(for urls: [URL]) -> ModelPreflight.Report {
        guard !urls.isEmpty else { return .ready }
        let items = urls.map { (fileID: $0.standardizedFileURL.path, grade: resolvedGrade(for: $0)) }
        return ModelPreflight.evaluateGrades(
            items,
            statusForModel: { [weak self] id in self?.modelPreflightStatus(for: id) ?? .notInstalled },
            isOffline: models.isOffline
        )
    }

    /// Evaluates required ML models for the active Export tab scope (`UX-215`).
    var exportModelPreflightReport: ModelPreflight.Report {
        modelPreflightReport(for: exportScopedURLs(for: exportScope))
    }

    /// Evaluates required ML models for Batch Apply (`UX-215`).
    func batchApplyModelPreflightReport(targets: [URL]) -> ModelPreflight.Report {
        guard !targets.isEmpty else { return .ready }
        let statusLookup: (String) -> ModelStatus = { [weak self] id in
            self?.modelPreflightStatus(for: id) ?? .notInstalled
        }
        switch batchApplyKind {
        case .enhance:
            return .ready
        case .copiedEdits:
            guard case let .success(copy) = EditClipboard.shared.load() else { return .ready }
            let groups = PortableEditRecipe.defaultCopyGroups.intersection(copy.recipe.groups)
            let eligibleCount = targets.filter { $0 != copy.sourceURL }.count
            return ModelPreflight.evaluateRecipe(
                copy.recipe,
                groups: groups,
                fileCount: eligibleCount,
                statusForModel: statusLookup,
                isOffline: models.isOffline
            )
        case .recipe:
            guard let recipe = workflow.batchRecipe else { return .ready }
            return ModelPreflight.evaluateRecipe(
                recipe,
                groups: workflow.batchRecipeGroups,
                fileCount: targets.count,
                statusForModel: statusLookup,
                isOffline: models.isOffline
            )
        case .match:
            return .ready
        }
    }

    /// Queues downloads for every missing model reported by `ModelPreflight` (`UX-215`).
    func downloadRequiredModels(from report: ModelPreflight.Report) {
        guard !report.missingModelIDs.isEmpty else { return }
        for modelID in report.missingModelIDs {
            _ = models.download(modelID)
        }
    }
}

/// Persists recently exported preset IDs (last 2 per media kind) and whether an Export Set has been exported
/// (`UX-097` Level 2, `UX-099` Level 1 `Recent` row). Pure UI preference outside edit history.
@MainActor
final class ExportRecentPresetsStore: ObservableObject {
    static let shared = ExportRecentPresetsStore()

    private static let photoKey = "lutty.export.recentPhotoPresets.v1"
    private static let videoKey = "lutty.export.recentVideoPresets.v1"
    private static let exportedSetKey = "lutty.export.hasExportedSet.v1"
    private static let lastPrintSizeKey = "lutty.export.lastPrintSize.v1"

    @Published private(set) var recentPhotoPresetIDs: [String]
    @Published private(set) var recentVideoPresetIDs: [String]
    @Published private(set) var hasExportedSet: Bool
    @Published var lastPrintSize: ExportPrintSize {
        didSet { defaults.set(lastPrintSize.rawValue, forKey: Self.lastPrintSizeKey) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.recentPhotoPresetIDs = defaults.stringArray(forKey: Self.photoKey) ?? []
        self.recentVideoPresetIDs = defaults.stringArray(forKey: Self.videoKey) ?? []
        self.hasExportedSet = defaults.bool(forKey: Self.exportedSetKey)
        self.lastPrintSize = defaults.string(forKey: Self.lastPrintSizeKey).flatMap(ExportPrintSize.init(rawValue:)) ?? .size4x6
    }

    func recentPresetIDs(for kind: ExportMediaKind) -> [String] {
        kind == .photo ? recentPhotoPresetIDs : recentVideoPresetIDs
    }

    func recordCompletedExport(presetID: String, isExportSet: Bool) {
        if isExportSet && !hasExportedSet {
            hasExportedSet = true
            defaults.set(true, forKey: Self.exportedSetKey)
        }
        let supportsPhoto = ExportPresetCatalog.supports(presetID: presetID, isVideo: false)
        let supportsVideo = ExportPresetCatalog.supports(presetID: presetID, isVideo: true)
        if supportsPhoto {
            recentPhotoPresetIDs = Self.push(presetID, into: recentPhotoPresetIDs, limit: 2)
            defaults.set(recentPhotoPresetIDs, forKey: Self.photoKey)
        }
        if supportsVideo {
            recentVideoPresetIDs = Self.push(presetID, into: recentVideoPresetIDs, limit: 2)
            defaults.set(recentVideoPresetIDs, forKey: Self.videoKey)
        }
    }

    private static func push(_ id: String, into existing: [String], limit: Int) -> [String] {
        var next = existing.filter { $0 != id }
        next.insert(id, at: 0)
        if next.count > limit { next = Array(next.prefix(limit)) }
        return next
    }
}
