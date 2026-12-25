import AVFoundation
import CoreImage
import Foundation
import LuttyCore
import LuttyWorkflow

extension WorkspaceOperation {
    func cache() -> PreviewCache {
        if let directory = ProcessInfo.processInfo.environment["LUTTY_CACHE_DIR"] {
            return PreviewCache.configured(directory: URL(fileURLWithPath: directory))
        }
        return PreviewCache.configured()
    }

    func thumbnails() async throws -> [String: Any] {
        let file = try state.item()
        let render = Render()
        var grade = try state.decision(file).grade(library: state.styleURLs)
        grade.textTokenContext = await TextCommands.tokenContext(for: file, in: state, overlays: grade.textOverlays)
        grade = try await render.prepare(grade, source: file)
        let edge = try command.integer(command["long-edge"] ?? "160", in: 1...4096, label: "long edge")
        let playbackTime = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let frame = try await render.frame(file, at: playbackTime, grade: grade, rendersRepeatedly: true)
        let directory = URL(fileURLWithPath: WorkspaceState.path(args[0]), isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let native = StockLook.allCases.map { ($0.rawValue, Cube(stock: $0)) }
        let imported = try state.looks.filter { $0.role != "input" && $0.status != "unsupported" }.map {
            ($0.path, try Cube(file: URL(fileURLWithPath: $0.path), library: state.styleURLs))
        }
        var items: [[String: Any]] = []
        for (index, item) in (native + imported).enumerated() {
            var thumbnailGrade = grade
            thumbnailGrade.look = item.1
            let image = render.graded(frame, with: thumbnailGrade)
            let scale = min(1, Double(edge) / max(image.extent.width, image.extent.height))
            let sized = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let target = sized.cropped(to: CGRect(x: 0, y: 0,
                                                      width: max(1, floor(sized.extent.width)),
                                                      height: max(1, floor(sized.extent.height))))
            let output = directory.appending(path: "style-\(index + 1).png")
            try render.write(target, to: output.path)
            items.append(["look": item.0, "title": item.1.title, "output": output.path])
        }
        return ["items": items, "time": frame.time.map { $0 as Any } ?? NSNull()]
    }

    func exportPreview() async throws -> [String: Any] {
        let file = URL(fileURLWithPath: try state.item())
        let output = WorkspaceState.path(args[0])
        let outputURL = URL(fileURLWithPath: output)
        let outputExt = outputURL.pathExtension.lowercased()
        let isVideoLoopPreview = command["duration"] != nil || outputExt == "mp4" || outputExt == "mov"
        if isVideoLoopPreview {
            guard GradeEngine.isVideo(file) else {
                throw CLIError.usage("Video preview clips require a video file.")
            }
            try Render.requireNewFile(outputURL)
            let centerSeconds = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") } ?? state.transport.time
            let previewDuration = try command["duration"].map { try command.number($0, in: 0.1...10.0, label: "duration") } ?? 2.0
            let rawSettings = try exportSettings().mapValues { String(describing: $0) }
            let preset = try Preset.named(command["preset"] ?? "custom-video")
            let aspect = try command.choice(command["aspect"] ?? preset.aspectMode ?? "keep", from: ["keep", "set"], label: "aspect")
            let render = Render()
            var grade = try state.decision(file.path).grade(library: state.styleURLs)
            grade.textTokenContext = await TextCommands.tokenContext(for: file.path, in: state, overlays: grade.textOverlays)
            grade = try await render.prepare(grade, source: file.path)

            let plan = try await ProductionExport.plan(
                source: file,
                grade: grade,
                destination: outputURL,
                preset: preset.id,
                aspect: aspect,
                settings: rawSettings
            )
            let frameProcessing = plan.frameProcessing ?? ExportFrameProcessing()
            let targetRate = plan.frameRate ?? FrameRate.matching(plan.framesPerSecond ?? 30)
            let renderer = FrameFXPreviewRenderer()
            let previewResult = try await renderer.renderLoopToVideo(
                source: file,
                grade: grade,
                plan: plan,
                center: CMTime(seconds: centerSeconds, preferredTimescale: TimelineEdits.timeScale),
                duration: previewDuration,
                frameRate: targetRate,
                frameRateMode: frameProcessing.frameRateMode,
                enhanceResolution: frameProcessing.enhanceResolution,
                quality: frameProcessing.quality,
                destination: outputURL,
                engine: render.engine
            )
            return [
                "file": outputURL.path,
                "width": previewResult.width,
                "height": previewResult.height,
                "frames": previewResult.frames,
                "duration": previewResult.duration,
                "framesPerSecond": previewResult.framesPerSecond,
                "centerTime": centerSeconds,
                "frameRateMode": frameProcessing.frameRateMode.rawValue,
                "enhanceResolution": frameProcessing.enhanceResolution,
                "quality": frameProcessing.quality.rawValue,
                "temporalDenoiseApplied": previewResult.temporalDenoiseApplied,
                "superResolutionApplied": previewResult.superResolutionApplied,
            ]
        }

        let preset = try Preset.named(command["preset"])
        let render = Render()
        var grade = try state.decision(file.path).grade(library: state.styleURLs)
        grade.textTokenContext = await TextCommands.tokenContext(for: file.path, in: state, overlays: grade.textOverlays)
        let replacementSession = GradeEngine.isVideo(file)
            ? try await PictureReplacementRenderer.openForExport(of: grade, clipURL: file) : nil
        defer { replacementSession?.close() }
        grade = try await render.prepare(grade, source: file.path)
        grade.pictureReplacementSession = replacementSession
        let previewTimeOverride = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let frame: Render.Frame
        let frameImage: CIImage
        var padding = false
        var splitSummary: Any?
        if preset.id == "prototype" {
            let rawSettings = try exportSettings().mapValues { String(describing: $0) }
            if command["dpi"] != nil || command["metadata"] != nil || command["strip-gps"] != nil {
                throw CLIError.usage("--dpi, --metadata, and --strip-gps require a production export preset.")
            }
            if command["carousel-slides"] != nil || command["carousel-align"] != nil
                || rawSettings["carouselSlides"] != nil || rawSettings["carouselAlign"] != nil {
                throw CLIError.usage("Carousel split requires preset instagram-feed or instagram-portrait.")
            }
            let time = GradeEngine.isVideo(file) ? (previewTimeOverride ?? state.transport.time) : nil
            frame = try await render.frame(file.path, at: time, grade: grade)
            frameImage = render.graded(frame, with: grade)
        } else {
            var settings = try exportSettings().mapValues { String(describing: $0) }
            var previewLocation = preset.location
            try applyPhotoExportOptions(
                to: &settings,
                location: &previewLocation,
                explicitLocation: nil,
                presetIsUserPreset: preset.isUserPreset
            )
            try applyCarouselSplitOptions(to: &settings)
            let formats = try ProductionExport.outputExtensions(source: file, preset: preset.id, settings: settings)
            guard let ext = formats.first else { throw CLIError.usage("Choose a preset that supports this media.") }
            let aspect = try command.choice(
                command["aspect"] ?? Self.defaultAspect(for: preset, isVideo: GradeEngine.isVideo(file), settings: settings),
                from: ["keep", "set"],
                label: "aspect"
            )
            let plan = try await ProductionExport.plan(source: file, grade: grade, destination: URL(fileURLWithPath: output).appendingPathExtension(ext),
                                                       preset: preset.id, aspect: aspect, settings: settings)
            if (preset.id == "poster-frame" || preset.basePreset == "poster-frame") && GradeEngine.isVideo(file) {
                let poster = try await ProductionExport.posterVideoFrameWithSourceTime(
                    source: file, grade: grade, preset: preset.id, settings: settings
                )
                let posterIsHDR = !poster.isGap && ViewerSurface.isHighDynamicRange(
                    sourceIsTaggedHDR: poster.hasHDRTransfer,
                    input: grade.input
                )
                frame = Render.Frame(image: poster.image, time: poster.time, sourceTime: poster.sourceTime,
                                     isGap: poster.isGap, pictureOwner: poster.pictureOwner, sourceIsHDR: posterIsHDR)
            } else {
                let time = GradeEngine.isVideo(file) ? (previewTimeOverride ?? state.transport.time) : nil
                frame = try await render.frame(file.path, at: time, grade: grade)
            }
            // A matte borders the picture even when the aspects match.
            padding = plan.padsPicture
            if let split = plan.carouselSplit {
                splitSummary = try json(split)
            }
            var previewGrade = frame.isGap ? Grade() : grade
            previewGrade.textOverlays = grade.textOverlays
            previewGrade.textTokenContext = grade.textTokenContext
            frameImage = ProductionExport.renderPreview(frame.image, plan: plan, grade: previewGrade,
                                                       engine: render.engine, time: frame.time,
                                                       pictureUnavailable: frame.isGap,
                                                       pictureOwner: frame.isGap ? nil : frame.pictureOwner,
                                                       sourceTime: frame.isGap ? nil : frame.sourceTime,
                                                       sourceIsHDR: frame.isGap ? false : frame.sourceIsHDR)
        }
        try replacementSession?.checkFailure()
        try render.write(frameImage, to: output)
        var result = render.stillResult(frameImage, file: output, time: frame.time)
        result["padding"] = padding
        if let splitSummary { result["carouselSplit"] = splitSummary }
        return result
    }

    private static func throwIfMissingModels(_ report: ModelPreflight.Report) throws {
        guard !report.missingModelIDs.isEmpty, let cliError = report.cliError else { return }
        let data = try JSONEncoder().encode(cliError)
        throw CLIError.structuredFailure(cliError.code, cliError.message, data)
    }

    private func preflightWorkflowModels(_ workflow: AutomationWorkflow, fileCount: Int) async throws {
        guard fileCount > 0 else { return }
        let req = ModelPreflight.requiredModels(for: workflow)
        guard !req.modelIDs.isEmpty else { return }
        let store = ModelStore()
        var statuses: [String: ModelStatus] = [:]
        statuses.reserveCapacity(req.modelIDs.count)
        for modelID in req.modelIDs {
            statuses[modelID] = await store.status(for: modelID)
        }
        let report = ModelPreflight.evaluateWorkflow(
            workflow,
            fileCount: fileCount,
            statusForModel: { statuses[$0] ?? .notInstalled },
            isOffline: ModelStore.defaultIsOffline()
        )
        try Self.throwIfMissingModels(report)
    }

    private func preflightGradeModels(_ items: [(fileID: String, grade: Grade)]) async throws {
        guard !items.isEmpty else { return }
        var neededModelIDs: Set<String> = []
        for item in items {
            let req = ModelPreflight.requiredModels(for: item.grade)
            neededModelIDs.formUnion(req.modelIDs)
        }
        guard !neededModelIDs.isEmpty else { return }
        let store = ModelStore()
        var statuses: [String: ModelStatus] = [:]
        statuses.reserveCapacity(neededModelIDs.count)
        for modelID in neededModelIDs {
            statuses[modelID] = await store.status(for: modelID)
        }
        let report = ModelPreflight.evaluateGrades(
            items,
            statusForModel: { statuses[$0] ?? .notInstalled },
            isOffline: ModelStore.defaultIsOffline()
        )
        try Self.throwIfMissingModels(report)
    }

    private static func defaultAspect(for preset: Preset, isVideo: Bool, settings: [String: String]) -> String {
        if let mode = preset.aspectMode { return mode }
        if !isVideo, !preset.isUserPreset, settings["fill"] == nil, settings["fillColor"] == nil,
           ExportPresetCatalog.defaultsToFillFrameForPhoto(preset.id) {
            return "set"
        }
        return "keep"
    }

    private func exportSettings() throws -> [String: Any] {
        guard let value = try BatchInput.jsonOption(command, name: "settings") else { return [:] }
        guard let settings = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any] else {
            throw CLIError.usage("--settings takes a JSON object.")
        }
        return settings
    }

    func exportPreflight() async throws -> [String: Any] {
        let preset = try Preset.named(command["preset"])
        let explicitAspect = try command["aspect"].map { try command.choice($0, from: ["keep", "set"], label: "aspect") }
        let explicitLocation = try command["location"].map { try command.choice($0, from: ["include", "omit"], label: "location") }
        var location = explicitLocation ?? preset.location
        if preset.id == "prototype", command["dpi"] != nil || command["metadata"] != nil || command["strip-gps"] != nil {
            throw CLIError.usage("--dpi, --metadata, and --strip-gps require a production export preset.")
        }
        let settings = try exportSettings()
        var stringSettings = settings.mapValues { String(describing: $0) }
        try applyPhotoExportOptions(
            to: &stringSettings,
            location: &location,
            explicitLocation: explicitLocation,
            presetIsUserPreset: preset.isUserPreset
        )
        let chosenDirectory = args.first.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
        let files = try await state.orderedScope(command["scope"] ?? "current")
        var names = ExportNames(jobs: state.jobs)
        let library = state.styleURLs

        var items: [[String: Any]] = []
        var skipped: [String] = []
        var warningCount = 0
        var infoCount = 0
        var blockedCount = 0

        for file in files {
            let input = URL(fileURLWithPath: file)
            let destination = chosenDirectory ?? input.deletingLastPathComponent()
                .appending(path: "export", directoryHint: .isDirectory)
            let formats: [String]
            do {
                formats = preset.id == "prototype"
                    ? (GradeEngine.isVideo(input) ? preset.video : preset.still)
                    : try ProductionExport.outputExtensions(source: input, preset: preset.id, settings: stringSettings)
            } catch {
                blockedCount += 1
                items.append([
                    "file": file,
                    "output": NSNull(),
                    "preflight": [],
                    "warnings": [],
                    "blocked": true,
                    "error": error.localizedDescription,
                ])
                continue
            }
            guard !formats.isEmpty else {
                skipped.append(file)
                blockedCount += 1
                let isVideo = GradeEngine.isVideo(input)
                let reason = ProductionExport.incompatibilityReason(preset: preset.id, isVideo: isVideo)
                    ?? "The export preset \(preset.id) does not support this media type."
                items.append([
                    "file": file,
                    "output": NSNull(),
                    "preflight": [],
                    "warnings": [],
                    "blocked": true,
                    "error": reason,
                ])
                continue
            }
            let decision = state.decision(file)
            for ext in formats {
                let stem = input.itemStem + "__" + ProductionExport.presetFilenameSlug(preset.id)
                let output = names.allocate(destination.appending(path: "\(stem).\(ext)"))
                if preset.id == "prototype" {
                    items.append([
                        "file": file,
                        "output": output.path,
                        "preflight": [],
                        "warnings": [],
                        "blocked": false,
                    ])
                    continue
                }
                do {
                    let fileAspect = explicitAspect
                        ?? Self.defaultAspect(for: preset, isVideo: GradeEngine.isVideo(input), settings: stringSettings)
                    let plan = try await ProductionExport.plan(
                        source: input,
                        grade: decision.grade(library: library),
                        destination: output,
                        preset: preset.id,
                        aspect: fileAspect,
                        settings: stringSettings
                    )
                    warningCount += plan.preflight.filter { $0.severity == .warning }.count
                    infoCount += plan.preflight.filter { $0.severity == .info }.count
                    items.append([
                        "file": file,
                        "output": output.path,
                        "preflight": try json(plan.preflight),
                        "warnings": plan.warnings,
                        "blocked": false,
                    ])
                } catch {
                    blockedCount += 1
                    items.append([
                        "file": file,
                        "output": output.path,
                        "preflight": [],
                        "warnings": [],
                        "blocked": true,
                        "error": error.localizedDescription,
                    ])
                }
            }
        }
        return [
            "preset": try json(preset),
            "items": items,
            "warningCount": warningCount,
            "infoCount": infoCount,
            "blockedCount": blockedCount,
            "skipped": skipped,
        ]
    }

    mutating func export() async throws -> (Any, WorkspaceState?) {
        if id == "export queue" { return (try json(state.jobs), nil) }
        let requestedPhotoPreset = command["photo-preset"]
        let requestedVideoPreset = command["video-preset"]
        let hasMixedBatchPresets = requestedPhotoPreset != nil || requestedVideoPreset != nil
        if id == "export batch" {
            if command["carousel"] != nil {
                guard !hasMixedBatchPresets && command["set"] == nil && command.values("preset").count <= 1 else {
                    throw CLIError.usage("--carousel cannot be combined with --set, --photo-preset, --video-preset, or multiple --preset options.")
                }
                return try await exportCarousel()
            }
            if command["carousel-frame"] != nil || command["number-prefix"] != nil {
                throw CLIError.usage("--carousel-frame and --number-prefix require --carousel.")
            }
        }
        let automationRun = id == "automation run"
        let quickExport = id == "export quick"
        let batch = id == "export batch" || automationRun
        let planning = id == "export plan" || command["dry-run"] != nil
        guard !planning || command["enqueue"] == nil else {
            throw CLIError.usage("Choose either --dry-run or --enqueue.")
        }
        if command["export-cover"] != nil && command["enqueue"] != nil {
            throw CLIError.usage("--export-cover cannot be combined with --enqueue.")
        }
        if command["write-caption"] != nil && command["enqueue"] != nil {
            throw CLIError.usage("--write-caption cannot be combined with --enqueue.")
        }
        if command["copy"] != nil && command["enqueue"] != nil {
            throw CLIError.usage("--copy cannot be combined with --enqueue.")
        }
        let requestedSet = command["set"]
        let requestedPresets = command.values("preset")
        if hasMixedBatchPresets {
            guard requestedSet == nil && requestedPresets.isEmpty else {
                throw CLIError.usage("--photo-preset and --video-preset cannot be combined with --set or --preset.")
            }
        }
        guard requestedSet == nil || requestedPresets.isEmpty else {
            throw CLIError.usage("Use either --set or --preset, not both.")
        }

        let rawScope = command["scope"] ?? (batch ? "selection" : "current")
        let effectiveScope: String
        if automationRun {
            switch rawScope {
            case "selected": effectiveScope = "selection"
            case "shown": effectiveScope = "filtered"
            default: effectiveScope = rawScope
            }
        } else {
            effectiveScope = rawScope
        }
        let explicitFile: String?
        // A workflow's --file is already in manifestFiles, and needn't be in the project.
        if manifestFiles == nil, let requestedFile = command["file"] {
            guard command["scope"] == nil else {
                throw CLIError.usage("Choose either --file or --scope.")
            }
            guard let matched = CanonicalPath.match(requestedFile, in: state.files) else {
                let container = state.isProject ? "project" : "workspace"
                throw CLIError.usage("\(requestedFile) is not in this \(container).")
            }
            explicitFile = matched
        } else {
            guard ["current", "selection", "filtered", "picked", "all"].contains(effectiveScope) else {
                throw CLIError.usage("Scope must be current, selection, filtered, picked, or all.")
            }
            explicitFile = nil
        }

        struct ResolvedMember {
            let preset: Preset
            let aspect: String
            let location: String
            let settings: [String: String]
            let member: ExportSetMember
        }
        let quickConfiguration: QuickExportConfiguration?
        let resolvedMembers: [ResolvedMember]
        var mixedPhotoMember: ResolvedMember? = nil
        var mixedVideoMember: ResolvedMember? = nil
        let isSetExport: Bool
        let groupName: String?
        let preset: Preset
        let aspect: String
        let singlePresetImplicitAspect: Bool
        let location: String
        let settings: [String: Any]
        let chosenDirectory: URL?
        var stringSettings: [String: String]
        if quickExport {
            guard let savedExport = state.lastExport else {
                throw CLIError.failed("E_EXPORT", "No previous export is saved in this workspace. Run export run first.")
            }
            if let destination = savedExport.destination {
                do { _ = try QuickExportValidation.validateDestination(destination, allowCreatableParent: planning) }
                catch { throw CLIError.failed("E_EXPORT", error.localizedDescription) }
            }
            quickConfiguration = savedExport
            chosenDirectory = savedExport.destination
            if savedExport.isExportSet, let savedMembers = savedExport.exportSetMembers, !savedMembers.isEmpty {
                var members: [ResolvedMember] = []
                members.reserveCapacity(savedMembers.count)
                for member in savedMembers {
                    let memberPreset: Preset
                    do {
                        memberPreset = try Preset.named(member.preset)
                    } catch {
                        throw CLIError.failed("E_EXPORT", "The saved quick export preset \(member.preset) is unavailable.")
                    }
                    guard ExportSet.isSupportedPresetID(memberPreset.id) else {
                        throw CLIError.failed("E_EXPORT", "The saved quick export preset \(member.preset) is unavailable.")
                    }
                    guard ["keep", "set"].contains(member.aspect) else {
                        throw CLIError.failed("E_EXPORT", "The saved quick export aspect \(member.aspect) is invalid.")
                    }
                    let memberLocation = member.resolvedLocation(defaultLocation: savedExport.location) ? "include" : "omit"
                    members.append(ResolvedMember(
                        preset: memberPreset,
                        aspect: member.aspect,
                        location: memberLocation,
                        settings: member.settings,
                        member: member
                    ))
                }
                resolvedMembers = members
                isSetExport = true
                groupName = savedExport.displayTitle
                preset = members[0].preset
                aspect = members[0].aspect
                singlePresetImplicitAspect = false
                location = members[0].location
                settings = QuickExportValidation.jsonSettings(from: savedExport.settings)
                stringSettings = savedExport.settings
            } else {
                do {
                    preset = try Preset.named(savedExport.preset)
                } catch {
                    throw CLIError.failed("E_EXPORT", "The saved quick export preset \(savedExport.preset) is unavailable.")
                }
                guard ["keep", "set"].contains(savedExport.aspect) else {
                    throw CLIError.failed("E_EXPORT", "The saved quick export aspect \(savedExport.aspect) is invalid.")
                }
                aspect = savedExport.aspect
                singlePresetImplicitAspect = false
                location = savedExport.location ? "include" : "omit"
                settings = QuickExportValidation.jsonSettings(from: savedExport.settings)
                stringSettings = savedExport.settings
                let singleMember = ExportSetMember(
                    preset: preset.id,
                    aspect: aspect,
                    location: savedExport.location,
                    settings: stringSettings,
                    stillSettings: savedExport.stillSettings,
                    videoSettings: savedExport.videoSettings
                )
                resolvedMembers = [ResolvedMember(
                    preset: preset,
                    aspect: aspect,
                    location: location,
                    settings: stringSettings,
                    member: singleMember
                )]
                isSetExport = false
                groupName = nil
            }
        } else if let requestedSet {
            guard command["carousel-slides"] == nil && command["carousel-align"] == nil else {
                throw CLIError.usage("Carousel split is not supported with export sets or multiple presets.")
            }
            guard command["export-cover"] == nil else {
                throw CLIError.usage("--export-cover is not supported with export sets or multiple presets.")
            }
            quickConfiguration = nil
            do {
                try ExportSetStore.shared.checkReadable()
            } catch {
                throw CLIError.failed("E_EXPORT", error.localizedDescription)
            }
            guard let exportSet = ExportSetStore.shared.set(named: requestedSet) else {
                throw CLIError.failed("E_EXPORT", "Unknown export set '\(requestedSet)'.")
            }
            let overrideAspect = try command["aspect"].map { try command.choice($0, from: ["keep", "set"], label: "aspect") }
            let overrideLocation = try command["location"].map { try command.choice($0, from: ["include", "omit"], label: "location") }
            settings = try exportSettings()
            var overrideSettings = settings.mapValues { String(describing: $0) }
            var probeLocation = overrideLocation ?? "omit"
            try applyPhotoExportOptions(to: &overrideSettings, location: &probeLocation, explicitLocation: overrideLocation)
            let effectiveLocationOverride = command["strip-gps"] != nil ? "omit" : overrideLocation
            stringSettings = overrideSettings
            let directoryArgument = automationRun ? args.dropFirst().first : args.first
            chosenDirectory = directoryArgument.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
            var members: [ResolvedMember] = []
            members.reserveCapacity(exportSet.members.count)
            for rawMember in exportSet.members {
                let memberPreset = try Preset.named(rawMember.preset)
                let memberAspect = overrideAspect ?? rawMember.aspect
                let memberLocation = effectiveLocationOverride
                    ?? (rawMember.resolvedLocation(
                        defaultLocation: rawMember.defaultLocation(following: ExportLocationDefault.choice)) ? "include" : "omit")
                var updatedMember = rawMember
                updatedMember.aspect = memberAspect
                updatedMember.location = memberLocation == "include"
                if !stringSettings.isEmpty {
                    updatedMember.settings = rawMember.settings.merging(stringSettings) { _, override in override }
                    if let still = rawMember.stillSettings {
                        updatedMember.stillSettings = still.merging(stringSettings) { _, override in override }
                    }
                    if let video = rawMember.videoSettings {
                        updatedMember.videoSettings = video.merging(stringSettings) { _, override in override }
                    }
                }
                if command["strip-gps"] == nil, overrideLocation == "include", memberPreset.isUserPreset,
                   updatedMember.settings["stripGPS"] == nil {
                    updatedMember.settings["stripGPS"] = "false"
                }
                members.append(ResolvedMember(
                    preset: memberPreset,
                    aspect: memberAspect,
                    location: memberLocation,
                    settings: updatedMember.settings,
                    member: updatedMember
                ))
            }
            guard let first = members.first else {
                throw CLIError.failed("E_EXPORT", "Export set '\(exportSet.name)' has no presets.")
            }
            resolvedMembers = members
            isSetExport = true
            groupName = exportSet.name
            preset = first.preset
            aspect = first.aspect
            singlePresetImplicitAspect = false
            location = first.location
        } else if hasMixedBatchPresets {
            quickConfiguration = nil
            let explicitAspect = try command["aspect"].map { try command.choice($0, from: ["keep", "set"], label: "aspect") }
            let explicitLocation = try command["location"].map { try command.choice($0, from: ["include", "omit"], label: "location") }
            settings = try exportSettings()
            let baseSettings = settings.mapValues { String(describing: $0) }
            let directoryArgument = automationRun ? args.dropFirst().first : args.first
            chosenDirectory = directoryArgument.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
            if let rawPhoto = requestedPhotoPreset {
                let resolved = try Preset.named(rawPhoto)
                guard !resolved.still.isEmpty else {
                    throw CLIError.usage("Preset '\(resolved.id)' does not support photo exports.")
                }
                if resolved.id == "prototype", command["dpi"] != nil || command["metadata"] != nil || command["strip-gps"] != nil {
                    throw CLIError.usage("--dpi, --metadata, and --strip-gps require a production export preset.")
                }
                let memberAspect = explicitAspect
                    ?? Self.defaultAspect(for: resolved, isVideo: false, settings: baseSettings)
                var memberLocation = explicitLocation ?? resolved.location
                var memberSettings = baseSettings
                try applyPhotoExportOptions(
                    to: &memberSettings,
                    location: &memberLocation,
                    explicitLocation: explicitLocation,
                    presetIsUserPreset: resolved.isUserPreset
                )
                let member = ExportSetMember(
                    preset: resolved.id,
                    aspect: memberAspect,
                    location: memberLocation == "include",
                    settings: memberSettings
                )
                mixedPhotoMember = ResolvedMember(
                    preset: resolved,
                    aspect: memberAspect,
                    location: memberLocation,
                    settings: memberSettings,
                    member: member
                )
            }
            if let rawVideo = requestedVideoPreset {
                let resolved = try Preset.named(rawVideo)
                guard !resolved.video.isEmpty else {
                    throw CLIError.usage("Preset '\(resolved.id)' does not support video exports.")
                }
                if resolved.id == "prototype", command["dpi"] != nil || command["metadata"] != nil || command["strip-gps"] != nil {
                    throw CLIError.usage("--dpi, --metadata, and --strip-gps require a production export preset.")
                }
                let memberAspect = explicitAspect ?? resolved.aspectMode ?? "keep"
                var memberLocation = explicitLocation ?? resolved.location
                var memberSettings = baseSettings
                let videoOutputsStill = resolved.id == "poster-frame" || resolved.basePreset == "poster-frame"
                try applyPhotoExportOptions(
                    to: &memberSettings,
                    location: &memberLocation,
                    explicitLocation: explicitLocation,
                    presetIsUserPreset: resolved.isUserPreset,
                    applyStillOnlyFlags: videoOutputsStill
                )
                let member = ExportSetMember(
                    preset: resolved.id,
                    aspect: memberAspect,
                    location: memberLocation == "include",
                    settings: memberSettings
                )
                mixedVideoMember = ResolvedMember(
                    preset: resolved,
                    aspect: memberAspect,
                    location: memberLocation,
                    settings: memberSettings,
                    member: member
                )
            }
            resolvedMembers = [mixedPhotoMember, mixedVideoMember].compactMap { $0 }
            let primary = resolvedMembers[0]
            isSetExport = false
            groupName = nil
            preset = primary.preset
            aspect = primary.aspect
            singlePresetImplicitAspect = false
            location = primary.location
            stringSettings = primary.settings
        } else if requestedPresets.count > 1 {
            guard command["carousel-slides"] == nil && command["carousel-align"] == nil else {
                throw CLIError.usage("Carousel split is not supported with export sets or multiple presets.")
            }
            guard command["export-cover"] == nil else {
                throw CLIError.usage("--export-cover is not supported with export sets or multiple presets.")
            }
            quickConfiguration = nil
            let explicitAspect = try command["aspect"].map { try command.choice($0, from: ["keep", "set"], label: "aspect") }
            let overrideLocation = try command["location"].map { try command.choice($0, from: ["include", "omit"], label: "location") }
            settings = try exportSettings()
            var overrideSettings = settings.mapValues { String(describing: $0) }
            var probeLocation = overrideLocation ?? "omit"
            try applyPhotoExportOptions(to: &overrideSettings, location: &probeLocation, explicitLocation: overrideLocation)
            let effectiveLocationOverride = command["strip-gps"] != nil ? "omit" : overrideLocation
            stringSettings = overrideSettings
            let directoryArgument = automationRun ? args.dropFirst().first : args.first
            chosenDirectory = directoryArgument.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
            var members: [ResolvedMember] = []
            members.reserveCapacity(requestedPresets.count)
            for presetID in requestedPresets {
                let memberPreset = try Preset.named(presetID)
                guard ExportSet.isSupportedPresetID(memberPreset.id) else {
                    throw CLIError.usage("Preset '\(memberPreset.id)' is not supported in export sets.")
                }
                let memberAspect = explicitAspect ?? memberPreset.aspectMode ?? "set"
                let memberLocation = effectiveLocationOverride ?? memberPreset.location
                var memberSettings = stringSettings
                if command["strip-gps"] == nil, overrideLocation == "include", memberPreset.isUserPreset,
                   memberSettings["stripGPS"] == nil {
                    memberSettings["stripGPS"] = "false"
                }
                let member = ExportSetMember(
                    preset: memberPreset.id,
                    aspect: memberAspect,
                    location: memberLocation == "include",
                    settings: memberSettings
                )
                members.append(ResolvedMember(
                    preset: memberPreset,
                    aspect: memberAspect,
                    location: memberLocation,
                    settings: memberSettings,
                    member: member
                ))
            }
            resolvedMembers = members
            isSetExport = true
            groupName = requestedPresets.joined(separator: " + ")
            preset = members[0].preset
            aspect = members[0].aspect
            singlePresetImplicitAspect = false
            location = members[0].location
        } else {
            quickConfiguration = nil
            preset = try Preset.named(requestedPresets.first ?? (batch ? "custom" : nil))
            let explicitAspect = try command["aspect"].map { try command.choice($0, from: ["keep", "set"], label: "aspect") }
            singlePresetImplicitAspect = explicitAspect == nil && preset.aspectMode == nil && !preset.isUserPreset
            aspect = explicitAspect ?? preset.aspectMode ?? "keep"
            let explicitLocation = try command["location"].map { try command.choice($0, from: ["include", "omit"], label: "location") }
            var resolvedLocation = explicitLocation ?? preset.location
            if preset.id == "prototype", command["dpi"] != nil || command["metadata"] != nil || command["strip-gps"] != nil {
                throw CLIError.usage("--dpi, --metadata, and --strip-gps require a production export preset.")
            }
            settings = try exportSettings()
            let directoryArgument = automationRun ? args.dropFirst().first : args.first
            chosenDirectory = directoryArgument.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
            stringSettings = settings.mapValues { String(describing: $0) }
            try applyPhotoExportOptions(
                to: &stringSettings,
                location: &resolvedLocation,
                explicitLocation: explicitLocation,
                presetIsUserPreset: preset.isUserPreset
            )
            location = resolvedLocation
            if preset.id == "prototype" && (command["carousel-slides"] != nil || command["carousel-align"] != nil
                || stringSettings["carouselSlides"] != nil || stringSettings["carouselAlign"] != nil) {
                throw CLIError.usage("Carousel split requires preset instagram-feed or instagram-portrait.")
            }
            try applyCarouselSplitOptions(to: &stringSettings)
            let singleMember = ExportSetMember(
                preset: preset.id,
                aspect: aspect,
                location: location == "include",
                settings: stringSettings
            )
            resolvedMembers = [ResolvedMember(
                preset: preset,
                aspect: aspect,
                location: location,
                settings: stringSettings,
                member: singleMember
            )]
            isSetExport = false
            groupName = nil
        }

        let files: [String]
        if let explicitFile {
            files = [explicitFile]
        } else if let manifestFiles {
            files = manifestFiles
        } else {
            files = try await state.orderedScope(effectiveScope)
        }
        if let manifestFiles {
            // `run` refreshed the workspace's own tags. A manifest can name clips outside the workspace: read their
            // camera log tags before any decision is built, so a never-opened Apple Log clip gets the same default
            // input it would get after being added. Saved decisions and inherited inputs still win.
            let registered = Set(state.files)
            let outside = manifestFiles.filter { !registered.contains($0) }
            if !outside.isEmpty { await CameraTagIngest.prepare(outside, state: state) }
        }
        let hasRecipe = command["recipe"] != nil || command["recipe-file"] != nil
        let portable = automationRun && command["saved"] == nil ? args.first : command["workflow-file"]
        let saved = automationRun && command["saved"] != nil ? args.first : command["workflow"]
        guard [portable != nil, saved != nil, hasRecipe].filter({ $0 }).count <= 1 else {
            throw CLIError.usage("Choose one recipe or workflow for the batch.")
        }
        if command["library"] != nil, saved == nil {
            throw CLIError.usage("--library needs --saved or --workflow.")
        }
        guard command["groups"] == nil || hasRecipe else {
            throw CLIError.usage("--groups requires a recipe.")
        }
        let recipeInput = try BatchInput.jsonOption(command, name: "recipe")
        let recipe = try recipeInput.map { try EditRecipe($0, groups: command["groups"], state: state) }
        let batchConformTarget: FrameRate?
        if let rawConform = command["conform-high-fps"] {
            guard let option = HighFPSConform.BatchOption(rawValue: rawConform.lowercased()) else {
                throw CLIError.usage("Choose --conform-high-fps off, 23.976, 24, 25, 29.97, or 30.")
            }
            batchConformTarget = option.frameRate
        } else {
            batchConformTarget = nil
        }
        var names = ExportNames(jobs: state.jobs)
        let library = state.styleURLs
        let automation = try (saved ?? portable).map { reference in
            let workflow = try AutomationCommands.resolve(reference, saved: saved != nil, libraryPath: command["library"])
            return try AutomationCommands.Replay(
                workflow: workflow,
                library: library,
                referenceGrade: AutomationCommands.referenceGradeLookup(for: workflow, in: state)
            )
        }
        if batch, let automation {
            try await preflightWorkflowModels(automation.workflow, fileCount: files.count)
        }
        struct PreparedOutput {
            let entry: ResolvedMember
            let formats: [String]
            let settings: [String: String]
            let planningError: String?
            var decision: Decision? = nil
        }
        struct PreparedExportItem {
            let file: String
            let input: URL
            let destination: URL
            var outputs: [PreparedOutput]
            var decision: Decision
            let ranAudioMatch: Bool
        }
        let libraryPaths = library.map(\.path)
        let isGraphAutomation = automation?.workflow.hasGraph == true
        let hasExplicitExportNodes = isGraphAutomation && (automation?.workflow.graph?.nodes.contains(where: {
            if case .exportPreset = $0.kind, $0.enabled { return true }
            return false
        }) == true)
        let useGraphExportTargets = automationRun && hasExplicitExportNodes && requestedSet == nil && requestedPresets.isEmpty && !hasMixedBatchPresets
        let graphMediaContexts: [String: WorkflowMediaContext] = if isGraphAutomation, let graph = automation?.workflow.graph {
            await AutomationCommands.mediaContexts(for: files, in: state, graph: graph)
        } else {
            [:]
        }
        var workflowFiltered: [String] = []
        var graphTraces: [[String: Any]] = []
        var preparedItems: [PreparedExportItem] = []
        var jobs: [WorkspaceState.Job] = []
        var skipped: [String] = []
        var workflowSkipped: [[String: String]] = []
        var skippedMoments = 0
        var workflowWarnings: [String] = []
        for file in files {
            let input = URL(fileURLWithPath: file)
            var info = stat()
            if batch, !MediaFiles.isMedia(input) || stat(input.mediaFile.path, &info) != 0 || (info.st_mode & S_IFMT) != S_IFREG
                || !FileManager.default.isReadableFile(atPath: input.mediaFile.path) {
                skipped.append(file)
                if automation != nil {
                    workflowSkipped.append(["file": file, "error": "The source is unavailable or its format is unsupported."])
                }
                continue
            }
            let destination = chosenDirectory ?? input.deletingLastPathComponent()
                .appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
            var compatibleOutputs: [PreparedOutput] = []
            let membersForFile: [ResolvedMember]
            if hasMixedBatchPresets {
                if let routed = GradeEngine.isVideo(input) ? mixedVideoMember : mixedPhotoMember {
                    membersForFile = [routed]
                } else {
                    membersForFile = []
                }
            } else {
                membersForFile = resolvedMembers
            }
            let original = state.decision(file)
            let decision: Decision
            var ranAudioMatch = true
            if isGraphAutomation, let automation {
                let context = graphMediaContexts[file] ?? WorkflowMediaContext(
                    url: input,
                    moments: state.moments(for: file),
                    mark: state.mark(for: file)
                )
                let applied: AutomationCommands.Replay.Result
                do {
                    applied = try await automation.applyGraph(
                        to: original,
                        file: file,
                        context: context,
                        enhanceDeclined: state.enhanceRecord(for: file).declined
                    )
                } catch is CancellationError { throw CancellationError() }
                catch {
                    skipped.append(file)
                    workflowSkipped.append(["file": file, "error": error.localizedDescription])
                    continue
                }
                if let trace = applied.trace {
                    graphTraces.append((try json(trace) as? [String: Any]) ?? ["file": file])
                }
                if applied.filteredOut {
                    skipped.append(file)
                    workflowFiltered.append(file)
                    continue
                }
                decision = applied.decision
                ranAudioMatch = applied.trace?.ranEnabledAudioMatch == true
                skippedMoments += applied.skippedMomentOperations
                workflowWarnings += applied.warnings.map { "\(input.itemName): \($0)" }
                if useGraphExportTargets {
                    let scheduled = applied.scheduledExports
                    let inputIsVideo = GradeEngine.isVideo(input)
                    var targetError: String?
                    for scheduledExport in scheduled {
                        let target = scheduledExport.target
                        guard target.applies(toIsVideo: inputIsVideo) else { continue }
                        let targetPreset: Preset
                        do {
                            targetPreset = try Preset.named(target.presetID)
                        } catch {
                            targetError = error.localizedDescription
                            compatibleOutputs = []
                            break
                        }
                        let targetAspect = target.aspect ?? aspect
                        guard targetAspect == "keep" || targetAspect == "set" else {
                            targetError = "Workflow export aspect '\(targetAspect)' must be 'keep' or 'set'."
                            compatibleOutputs = []
                            break
                        }
                        let targetLocation = target.includeLocation.map { $0 ? "include" : "omit" }
                            ?? (command["strip-gps"] != nil ? "omit" : command["location"])
                            ?? targetPreset.location
                        let targetSettings = stringSettings.merging(target.settings ?? [:]) { _, override in override }
                        let formats: [String]
                        do {
                            formats = targetPreset.id == "prototype"
                                ? (inputIsVideo ? targetPreset.video : targetPreset.still)
                                : try ProductionExport.outputExtensions(source: input, preset: targetPreset.id, settings: targetSettings)
                        } catch {
                            targetError = error.localizedDescription
                            compatibleOutputs = []
                            break
                        }
                        if !formats.isEmpty {
                            let member = ExportSetMember(
                                preset: targetPreset.id,
                                aspect: targetAspect,
                                location: targetLocation == "include",
                                settings: targetSettings
                            )
                            let entry = ResolvedMember(
                                preset: targetPreset,
                                aspect: targetAspect,
                                location: targetLocation,
                                settings: targetSettings,
                                member: member
                            )
                            compatibleOutputs.append(PreparedOutput(
                                entry: entry,
                                formats: formats,
                                settings: targetSettings,
                                planningError: nil,
                                decision: scheduledExport.decision
                            ))
                        }
                    }
                    guard targetError == nil, !compatibleOutputs.isEmpty else {
                        skipped.append(file)
                        let message = targetError
                            ?? (scheduled.isEmpty
                                ? (applied.trace?.warnings.first ?? "No export preset node was reached for this asset.")
                                : "The workflow export target does not support this asset.")
                        workflowSkipped.append(["file": file, "error": message])
                        continue
                    }
                } else {
                    for entry in membersForFile {
                        let itemSettings = isSetExport
                            ? entry.member.resolvedSettings(for: input)
                            : (quickConfiguration?.settings(for: input) ?? entry.settings)
                        if isSetExport {
                            do {
                                let formats = entry.preset.id == "prototype"
                                    ? (GradeEngine.isVideo(input) ? entry.preset.video : entry.preset.still)
                                    : try ProductionExport.outputExtensions(source: input, preset: entry.preset.id, settings: itemSettings)
                                if !formats.isEmpty {
                                    compatibleOutputs.append(PreparedOutput(entry: entry, formats: formats, settings: itemSettings, planningError: nil))
                                }
                            } catch {
                                compatibleOutputs.append(PreparedOutput(entry: entry, formats: [], settings: itemSettings, planningError: error.localizedDescription))
                            }
                        } else {
                            let formats = entry.preset.id == "prototype"
                                ? (GradeEngine.isVideo(input) ? entry.preset.video : entry.preset.still)
                                : try ProductionExport.outputExtensions(source: input, preset: entry.preset.id, settings: itemSettings)
                            if !formats.isEmpty {
                                compatibleOutputs.append(PreparedOutput(entry: entry, formats: formats, settings: itemSettings, planningError: nil))
                            }
                        }
                    }
                    guard !compatibleOutputs.isEmpty else {
                        skipped.append(file)
                        workflowSkipped.append(["file": file, "error": "The export preset does not support this asset."])
                        continue
                    }
                }
            } else {
                for entry in membersForFile {
                    let itemSettings = isSetExport
                        ? entry.member.resolvedSettings(for: input)
                        : (quickConfiguration?.settings(for: input) ?? entry.settings)
                    if isSetExport {
                        do {
                            let formats = entry.preset.id == "prototype"
                                ? (GradeEngine.isVideo(input) ? entry.preset.video : entry.preset.still)
                                : try ProductionExport.outputExtensions(source: input, preset: entry.preset.id, settings: itemSettings)
                            if !formats.isEmpty {
                                compatibleOutputs.append(PreparedOutput(entry: entry, formats: formats, settings: itemSettings, planningError: nil))
                            }
                        } catch {
                            compatibleOutputs.append(PreparedOutput(entry: entry, formats: [], settings: itemSettings, planningError: error.localizedDescription))
                        }
                    } else {
                        let formats = entry.preset.id == "prototype"
                            ? (GradeEngine.isVideo(input) ? entry.preset.video : entry.preset.still)
                            : try ProductionExport.outputExtensions(source: input, preset: entry.preset.id, settings: itemSettings)
                        if !formats.isEmpty {
                            compatibleOutputs.append(PreparedOutput(entry: entry, formats: formats, settings: itemSettings, planningError: nil))
                        }
                    }
                }
                guard !compatibleOutputs.isEmpty else {
                    skipped.append(file)
                    if automation != nil {
                        workflowSkipped.append(["file": file, "error": "The export preset does not support this asset."])
                    }
                    continue
                }
                if let automation {
                    do {
                        let applied = try await automation.apply(to: original, file: file, moments: state.moments(for: file),
                                                                 enhanceDeclined: state.enhanceRecord(for: file).declined)
                        decision = applied.decision
                        skippedMoments += applied.skippedMomentOperations
                        workflowWarnings += applied.warnings.map { "\(input.itemName): \($0)" }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        skipped.append(file)
                        workflowSkipped.append(["file": file, "error": error.localizedDescription])
                        continue
                    }
                } else {
                    decision = try await recipe?.apply(
                        to: original,
                        state: state,
                        file: file,
                        isVideo: GradeEngine.isVideo(input)
                    ) ?? original
                }
            }
            var preparedDecision = decision
            if let batchConformTarget,
               GradeEngine.isVideo(input),
               (preparedDecision.timeline?.hasRetimeEdits ?? false) == false {
                let prepared = try? await MediaFormats.prepareVideoWithWarnings(input)
                let asset = prepared?.makeAsset(preciseTiming: true) ?? AVURLAsset(url: input.mediaFile)
                if let track = try? await asset.loadTracks(withMediaType: .video).first {
                    let fps = Double((try? await track.load(.nominalFrameRate)) ?? 0)
                    let minFrame = try? await track.load(.minFrameDuration)
                    let sourceLength = try? await asset.load(.duration)
                    if fps >= HighFPSConform.minimumSourceFPS,
                       let sourceLength, sourceLength.isNumeric, sourceLength > .zero {
                        let oldTimeline = preparedDecision.timeline ?? TimelineEdits()
                        var timeline = oldTimeline
                        if timeline.conform(
                            sourceFPS: fps,
                            sourceFrameDuration: (minFrame?.isNumeric == true && minFrame! > .zero) ? minFrame : nil,
                            to: batchConformTarget,
                            sourceDuration: sourceLength
                        ) {
                            preparedDecision.timeline = timeline
                            preparedDecision.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceLength)
                        }
                    }
                }
            }
            preparedItems.append(PreparedExportItem(
                file: file,
                input: input,
                destination: destination,
                outputs: compatibleOutputs,
                decision: preparedDecision,
                ranAudioMatch: ranAudioMatch
            ))
        }
        if batch, !preparedItems.isEmpty {
            var gradeTargets: [(fileID: String, grade: Grade)] = []
            for item in preparedItems {
                let outputDecisions = item.outputs.compactMap(\.decision)
                if outputDecisions.isEmpty {
                    if let grade = try? item.decision.grade(library: library) {
                        gradeTargets.append((fileID: item.file, grade: grade))
                    }
                } else {
                    for outputDecision in outputDecisions {
                        if let grade = try? outputDecision.grade(library: library) {
                            gradeTargets.append((fileID: item.file, grade: grade))
                        }
                    }
                }
            }
            try await preflightGradeModels(gradeTargets)
        }
        if command["export-cover"] != nil {
            if preset.id == "prototype" || preset.id == "poster-frame" {
                throw CLIError.usage("--export-cover requires a production video preset (such as instagram-reel).")
            }
            guard !preparedItems.isEmpty, preparedItems.allSatisfy({ GradeEngine.isVideo($0.input) }) else {
                throw CLIError.failed("E_EXPORT", "--export-cover requires video media.")
            }
        }
        var audioMatchSummary: [String: Any]?
        let audioMatchIndices = preparedItems.indices.filter { preparedItems[$0].ranAudioMatch }
        let shouldRunAudioMatch: Bool = if isGraphAutomation {
            (automation?.workflow.hasAudioMatchSteps == true) && !audioMatchIndices.isEmpty
        } else {
            (automation?.workflow.hasAudioMatchSteps == true) && (!audioMatchIndices.isEmpty || files.isEmpty)
        }
        if let automation, shouldRunAudioMatch {
            let eligibleURLs = audioMatchIndices.map { preparedItems[$0].input.standardizedFileURL }
            var audioMap: [URL: AudioEdits] = [:]
            audioMap.reserveCapacity(audioMatchIndices.count)
            for index in audioMatchIndices {
                audioMap[preparedItems[index].input.standardizedFileURL] = preparedItems[index].decision.audio ?? AudioEdits()
            }
            let outcome: AutomationAudioMatchStep.ReplayOutcome
            do {
                outcome = try automation.workflow.applyingAudioMatch(to: audioMap, orderedTargets: eligibleURLs)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
            }
            for index in audioMatchIndices {
                let url = preparedItems[index].input.standardizedFileURL
                let beforeAudio = preparedItems[index].decision.audio ?? AudioEdits()
                if let updatedAudio = outcome.updatedAudioEdits[url], updatedAudio != beforeAudio {
                    preparedItems[index].decision.audio = updatedAudio
                    for outIndex in preparedItems[index].outputs.indices {
                        if preparedItems[index].outputs[outIndex].decision != nil {
                            preparedItems[index].outputs[outIndex].decision?.audio = updatedAudio
                        }
                    }
                }
            }
            audioMatchSummary = [
                "matchedTargets": outcome.matchedTargets.map(\.path),
                "changedTargets": outcome.changedTargets.map(\.path),
                "skippedMissingEntries": outcome.skippedMissingEntries.map(\.target.relativePath),
                "unmatchedTargets": outcome.unmatchedTargets.map(\.path),
            ]
        }
        let tokenFiles = preparedItems.compactMap { item -> String? in
            let hasItemTokens = (item.decision.textOverlays ?? []).contains(where: { TextTokens.containsTokens($0.content) })
            let hasOutputTokens = item.outputs.contains { output in
                (output.decision?.textOverlays ?? []).contains(where: { TextTokens.containsTokens($0.content) })
            }
            return (hasItemTokens || hasOutputTokens) ? item.file : nil
        }
        let tokenContexts = await TextCommands.tokenContexts(
            for: tokenFiles, in: state, fallbackOrder: manifestFiles, readOnly: planning
        )
        let groupID = isSetExport ? UUID().uuidString : nil
        for item in preparedItems {
            for outputSpec in item.outputs {
                let outputDecision = outputSpec.decision ?? item.decision
                let outputAspect = singlePresetImplicitAspect
                    ? Self.defaultAspect(for: outputSpec.entry.preset, isVideo: GradeEngine.isVideo(item.input), settings: outputSpec.settings)
                    : outputSpec.entry.aspect
                if let planningError = outputSpec.planningError {
                    let fallbackExt = (GradeEngine.isVideo(item.input)
                        ? outputSpec.entry.preset.video.first
                        : outputSpec.entry.preset.still.first) ?? "out"
                    let stem = item.input.itemStem + "__" + ProductionExport.presetFilenameSlug(outputSpec.entry.preset.id)
                    let output = names.allocate(item.destination.appending(path: "\(stem).\(fallbackExt)"))
                    jobs.append(.init(
                        file: item.file,
                        output: output.path,
                        status: "failed",
                        error: planningError,
                        recipe: ExportRecipe(
                            preset: outputSpec.entry.preset.id,
                            aspect: outputAspect,
                            location: outputSpec.entry.location,
                            settings: outputSpec.settings,
                            decision: outputDecision,
                            library: libraryPaths,
                            tokenContext: tokenContexts[item.file]
                        ),
                        groupID: groupID,
                        groupName: groupName
                    ))
                    continue
                }
                let splitCount = requestedCarouselSlides(in: outputSpec.settings)
                if let splitCount, !GradeEngine.isVideo(item.input), let ext = outputSpec.formats.first {
                    let stem = item.input.itemStem + "__" + ProductionExport.presetFilenameSlug(outputSpec.entry.preset.id)
                    let outputs = (1...splitCount).map { slideIndex in
                        names.allocateNumbered(in: item.destination, index: slideIndex, total: splitCount,
                                               stem: stem, ext: ext)
                    }
                    let outputPaths = outputs.map(\.path)
                    jobs.append(.init(
                        file: item.file,
                        output: outputPaths[0],
                        status: "waiting",
                        recipe: ExportRecipe(
                            preset: outputSpec.entry.preset.id,
                            aspect: outputAspect,
                            location: outputSpec.entry.location,
                            settings: outputSpec.settings,
                            decision: outputDecision,
                            library: libraryPaths,
                            tokenContext: tokenContexts[item.file]
                        ),
                        carouselSplitOutputs: outputPaths,
                        groupID: groupID,
                        groupName: groupName
                    ))
                    continue
                }
                for ext in outputSpec.formats {
                    let stem = item.input.itemStem + "__" + ProductionExport.presetFilenameSlug(outputSpec.entry.preset.id)
                    let output = names.allocate(item.destination.appending(path: "\(stem).\(ext)"))
                    jobs.append(.init(
                        file: item.file,
                        output: output.path,
                        status: "waiting",
                        recipe: ExportRecipe(
                            preset: outputSpec.entry.preset.id,
                            aspect: outputAspect,
                            location: outputSpec.entry.location,
                            settings: outputSpec.settings,
                            decision: outputDecision,
                            library: libraryPaths,
                            tokenContext: tokenContexts[item.file]
                        ),
                        groupID: groupID,
                        groupName: groupName
                    ))
                }
            }
        }
        let effectiveAspect = (singlePresetImplicitAspect ? jobs.first?.recipe?.aspect : nil) ?? aspect
        let allOutputs: [String] = jobs.flatMap { job in
            job.carouselSplitOutputs ?? [job.output]
        }
        let initialFailures = jobs.filter { $0.status == "failed" }.count
        let groupPayload: [String: Any]? = if let groupID, let groupName {
            [
                "id": groupID,
                "name": groupName,
                "total": jobs.count,
                "completed": 0,
                "failed": initialFailures,
                "cancelled": 0,
            ]
        } else { nil }

        if planning {
            var details: [[String: Any]] = []
            var singleCarouselSplit: [String: Any]?
            for job in jobs {
                if job.status == "failed", let error = job.error {
                    details.append(["output": job.output, "error": error])
                    continue
                }
                let jobPreset = job.recipe?.preset ?? preset.id
                guard jobPreset != "prototype" else { continue }
                let jobAspect = job.recipe?.aspect ?? aspect
                let jobSettings = job.recipe?.settings ?? stringSettings
                do {
                    let decision = job.recipe?.decision ?? state.decision(job.file)
                    let plan = try await ProductionExport.plan(
                        source: URL(fileURLWithPath: job.file),
                        grade: decision.grade(library: library),
                        destination: URL(fileURLWithPath: job.output),
                        preset: jobPreset,
                        aspect: jobAspect,
                        settings: jobSettings
                    )
                    var entry: [String: Any] = ["output": job.output, "plan": try json(plan)]
                    if let split = plan.carouselSplit {
                        let splitOutputs = job.carouselSplitOutputs ?? [job.output]
                        let splitJSON = try carouselSplitSummary(split, outputs: splitOutputs)
                        entry["outputs"] = splitOutputs
                        entry["carouselSplit"] = splitJSON
                        if jobs.count == 1 { singleCarouselSplit = splitJSON }
                    }
                    details.append(entry)
                } catch { details.append(["output": job.output, "error": error.localizedDescription]) }
            }
            var result: [String: Any] = ["preset": try json(preset), "jobs": try json(jobs), "outputs": allOutputs,
                                         "aspect": effectiveAspect, "location": location,
                                         "settings": QuickExportValidation.jsonSettings(from: stringSettings),
                                         "skipped": skipped, "details": details]
            if let mixedPhotoMember { result["photoPreset"] = try json(mixedPhotoMember.preset) }
            if let mixedVideoMember { result["videoPreset"] = try json(mixedVideoMember.preset) }
            if let singleCarouselSplit { result["carouselSplit"] = singleCarouselSplit }
            if let groupName { result["set"] = groupName }
            if let groupPayload { result["group"] = groupPayload }
            appendAutomationResult(
                to: &result,
                automation: automation,
                workflowSkipped: workflowSkipped,
                isGraphAutomation: isGraphAutomation,
                graphTraces: graphTraces,
                workflowFiltered: workflowFiltered,
                audioMatchSummary: audioMatchSummary,
                skippedMoments: skippedMoments,
                workflowWarnings: workflowWarnings
            )
            return (result, nil)
        }
        if jobs.contains(where: { $0.recipe?.preset == "prototype" && $0.recipe?.location != "omit" })
            || (!isSetExport && preset.id == "prototype" && location != "omit") {
            throw CLIError.pending("export.metadata.location")
        }
        if jobs.contains(where: { $0.recipe?.preset == "prototype" && $0.recipe?.settings.isEmpty == false })
            || (!isSetExport && preset.id == "prototype" && !settings.isEmpty) {
            throw CLIError.pending("export.settings")
        }
        var singleSplitMetadata: (split: [String: Any], warnings: [String])?
        if jobs.count == 1, let splitJob = jobs.first, splitJob.carouselSplitOutputs != nil,
           let decision = splitJob.recipe?.decision {
            let plan = try await ProductionExport.plan(
                source: URL(fileURLWithPath: splitJob.file),
                grade: decision.grade(library: library),
                destination: URL(fileURLWithPath: splitJob.output),
                preset: splitJob.recipe?.preset ?? preset.id,
                aspect: splitJob.recipe?.aspect ?? aspect,
                settings: splitJob.recipe?.settings ?? stringSettings
            )
            if let split = plan.carouselSplit {
                singleSplitMetadata = (try carouselSplitSummary(split, outputs: []), plan.warnings)
            }
        }
        let folders = Set(jobs.filter { $0.status != "failed" }.flatMap { job in
            (job.carouselSplitOutputs ?? [job.output]).map { URL(fileURLWithPath: $0).deletingLastPathComponent() }
        })
        for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        if !batch && !quickExport && jobs.contains(where: { $0.status != "failed" }) && jobs.allSatisfy({ $0.carouselSplitOutputs == nil }) {
            let pendingLastExport: QuickExportConfiguration
            if isSetExport {
                pendingLastExport = QuickExportConfiguration(
                    preset: preset.id,
                    aspect: aspect,
                    location: location == "include",
                    settings: stringSettings,
                    destination: chosenDirectory,
                    exportSetName: groupName,
                    exportSetMembers: resolvedMembers.map(\.member)
                )
            } else {
                pendingLastExport = QuickExportConfiguration(
                    preset: preset.id,
                    aspect: effectiveAspect,
                    location: location == "include",
                    settings: stringSettings,
                    destination: chosenDirectory
                )
            }
            for index in jobs.indices where jobs[index].status != "failed" {
                jobs[index].pendingLastExport = pendingLastExport
            }
        }
        state.jobs += jobs
        var result: [String: Any] = ["jobs": try json(jobs), "outputs": [String](), "failures": initialFailures, "skipped": skipped]
        if let mixedPhotoMember { result["photoPreset"] = try json(mixedPhotoMember.preset) }
        if let mixedVideoMember { result["videoPreset"] = try json(mixedVideoMember.preset) }
        if let singleSplitMetadata {
            result["carouselSplit"] = singleSplitMetadata.split
            result["warnings"] = singleSplitMetadata.warnings
        }
        if let groupName { result["set"] = groupName }
        if let groupPayload { result["group"] = groupPayload }
        appendAutomationResult(
            to: &result,
            automation: automation,
            workflowSkipped: workflowSkipped,
            isGraphAutomation: isGraphAutomation,
            graphTraces: graphTraces,
            workflowFiltered: workflowFiltered,
            audioMatchSummary: audioMatchSummary,
            skippedMoments: skippedMoments,
            workflowWarnings: workflowWarnings
        )
        return (result, state)
    }

    mutating func exportSplit() async throws -> (Any, WorkspaceState?) {
        let planning = command["dry-run"] != nil
        guard !planning || command["enqueue"] == nil else {
            throw CLIError.usage("Choose either --dry-run or --enqueue.")
        }
        if command["write-caption"] != nil && command["enqueue"] != nil {
            throw CLIError.usage("--write-caption cannot be combined with --enqueue.")
        }
        let preset = try Preset.named(command["preset"] ?? "instagram-feed")
        guard ["instagram-feed", "instagram-portrait"].contains(preset.id) else {
            throw CLIError.usage("Carousel split requires preset instagram-feed or instagram-portrait.")
        }
        let explicitLocation = try command["location"].map { try command.choice($0, from: ["include", "omit"], label: "location") }
        var location = explicitLocation ?? preset.location
        var stringSettings = try exportSettings().mapValues { String(describing: $0) }
        try applyPhotoExportOptions(
            to: &stringSettings,
            location: &location,
            explicitLocation: explicitLocation,
            presetIsUserPreset: preset.isUserPreset
        )
        if let slidesArg = command["slides"] {
            let slides = try command.integer(slidesArg, in: CarouselSplitPlan.slideRange, label: "slides")
            stringSettings["carouselSlides"] = String(slides)
        }
        if let alignArg = command["align"] {
            let align = try command.number(alignArg, in: -1...1, label: "align")
            stringSettings["carouselAlign"] = String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), align)
        }

        let file = try state.item()
        let input = URL(fileURLWithPath: file)
        guard GradeEngine.isStill(input) else {
            throw CLIError.failed("E_EXPORT", "Carousel split is available for still images only.")
        }
        let library = state.styleURLs
        let decision = state.decision(file)
        var grade = try decision.grade(library: library)
        let tokenContexts = await TextCommands.tokenContexts(
            for: (decision.textOverlays ?? []).contains(where: { TextTokens.containsTokens($0.content) }) ? [file] : [],
            in: state, fallbackOrder: nil, readOnly: planning
        )
        grade.textTokenContext = tokenContexts[file]

        let rawCarouselSlides = stringSettings["carouselSlides"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        if command["slides"] == nil && (rawCarouselSlides == nil || rawCarouselSlides!.isEmpty) {
            let image = try GradeEngine(context: SharedCIContexts.working).openStill(input, lensCorrection: grade.geometry.rawLensCorrection)
            let cropped = grade.cropBounds(in: image.extent).size
            let slideHeight = preset.id == "instagram-portrait" ? 1440 : 1350
            let recommended = CarouselSplitPlan.recommendedSlideCount(for: cropped, slideWidth: 1080, slideHeight: slideHeight)
            stringSettings["carouselSlides"] = String(recommended)
        } else if let raw = rawCarouselSlides,
                  !(Int(raw).map { CarouselSplitPlan.slideRange.contains($0) } ?? false) {
            throw CLIError.usage("carouselSlides must be between \(CarouselSplitPlan.slideRange.lowerBound) and \(CarouselSplitPlan.slideRange.upperBound).")
        }

        let stem = input.itemStem
        let defaultDir = input.deletingLastPathComponent()
            .appending(path: "export", directoryHint: .isDirectory)
            .appending(path: "\(stem)__carousel", directoryHint: .isDirectory)
        let directory = args.first.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) } ?? defaultDir

        let plan = try await ProductionExport.plan(
            source: input,
            grade: grade,
            destination: directory.appending(path: "\(stem).jpg"),
            preset: preset.id,
            aspect: "keep",
            settings: stringSettings
        )
        guard let split = plan.carouselSplit else {
            throw CLIError.failed("E_EXPORT", "Could not resolve carousel split geometry.")
        }

        var names = ExportNames(jobs: state.jobs)
        let outputs = (1...split.slideCount).map { index in
            names.allocateNumbered(in: directory, index: index, total: split.slideCount,
                                   stem: "\(stem)__\(ProductionExport.presetFilenameSlug(preset.id))", ext: "jpg")
        }
        let outputPaths = outputs.map(\.path)
        let job = WorkspaceState.Job(
            file: file,
            output: outputPaths[0],
            status: "waiting",
            recipe: ExportRecipe(
                preset: preset.id,
                aspect: "keep",
                location: location,
                settings: stringSettings,
                decision: decision,
                library: library.map(\.path),
                tokenContext: tokenContexts[file]
            ),
            carouselSplitOutputs: outputPaths
        )
        if planning {
            let splitJSON = try carouselSplitSummary(split, outputs: outputPaths)
            let result: [String: Any] = [
                "preset": try json(preset),
                "directory": directory.path,
                "outputs": outputPaths,
                "carouselSplit": splitJSON,
                "plan": try json(plan),
                "warnings": plan.warnings,
                "preflight": try json(plan.preflight),
                "jobs": try json([job]),
            ]
            return (result, nil)
        }

        let splitJSON = try carouselSplitSummary(split, outputs: [])

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        state.jobs.append(job)
        let result: [String: Any] = [
            "preset": try json(preset),
            "directory": directory.path,
            "outputs": [String](),
            "carouselSplit": splitJSON,
            "warnings": plan.warnings,
            "preflight": try json(plan.preflight),
            "jobs": try json([job]),
            "failures": 0,
        ]
        return (result, state)
    }

    mutating func exportCarousel() async throws -> (Any, WorkspaceState?) {
        let planning = command["dry-run"] != nil
        guard !planning || command["enqueue"] == nil else {
            throw CLIError.usage("Choose either --dry-run or --enqueue.")
        }
        if command["write-caption"] != nil && command["enqueue"] != nil {
            throw CLIError.usage("--write-caption cannot be combined with --enqueue.")
        }
        let frameArg = command["frame"] ?? command["carousel-frame"]
        let presetArg = command["preset"]
        let frame: CarouselFrame
        if let frameArg {
            guard let resolved = CarouselFrame(presetOrFrame: frameArg) else {
                throw CLIError.usage("Carousel frame must be 4:5, 3:4, or 1:1.")
            }
            if let presetArg {
                let matchesPreset = presetArg == resolved.presetID || CarouselFrame(presetOrFrame: presetArg) == resolved
                guard matchesPreset else {
                    throw CLIError.usage("Preset \(presetArg) does not match carousel frame \(resolved.rawValue).")
                }
            }
            frame = resolved
        } else if let presetArg {
            guard let resolved = CarouselFrame(presetOrFrame: presetArg) else {
                throw CLIError.usage("Carousel preset must be instagram-feed, instagram-portrait, or pass --frame 1:1.")
            }
            frame = resolved
        } else {
            frame = .feed4x5
        }

        let aspect = try command.choice(command["aspect"] ?? "keep", from: ["keep", "set"], label: "aspect")
        let standardLocation = command["strip-gps"] == nil ? ExportLocationDefault.choice : .omit
        let location = try command.choice(
            command["location"] ?? standardLocation.rawValue, from: ["include", "omit"], label: "location")
        let numberPrefix = try command.choice(command["number-prefix"] ?? "on", from: ["on", "off"], label: "number-prefix") == "on"
        var extraSettings = try exportSettings().mapValues { String(describing: $0) }
        if extraSettings["carouselSlides"] != nil || extraSettings["carouselAlign"] != nil {
            throw CLIError.usage("Carousel batch export does not accept carouselSlides or carouselAlign; use export split instead.")
        }

        let settingsFill = extraSettings.removeValue(forKey: "fill")
        let settingsMatteWidth = extraSettings.removeValue(forKey: "matteWidth")
        let settingsMatteColor = extraSettings.removeValue(forKey: "matteColor")
        let settingsFillColor = extraSettings.removeValue(forKey: "fillColor")
        let settingsAutoFit = extraSettings.removeValue(forKey: "autoFit8MB")

        let fill: ProductionExport.FillMode
        if let rawFill = command["fill"] ?? settingsFill {
            guard let parsed = ProductionExport.FillMode(rawValue: rawFill.lowercased()) else {
                throw CLIError.usage("fill must be color, blur, or matte.")
            }
            fill = parsed
        } else {
            fill = .matte
        }
        let matteWidth: Double
        if let rawWidth = command["matte-width"] ?? settingsMatteWidth {
            matteWidth = try command.number(rawWidth, in: 0...0.2, label: "matte-width")
        } else {
            matteWidth = ProductionExport.defaultMatteWidth
        }
        let matteColor: String
        if let rawColor = command["matte-color"] ?? settingsMatteColor {
            matteColor = try parseCLIHexColor(rawColor, option: "matte-color", command: command, withHash: false)
        } else {
            matteColor = ProductionExport.defaultMatteColor
        }
        let fillColor: String
        if let rawColor = command["fill-color"] ?? settingsFillColor {
            fillColor = try parseCLIHexColor(rawColor, option: "fill-color", command: command, withHash: false)
        } else {
            fillColor = "000000"
        }
        let autoFit8MB: Bool
        if let rawAutoFit = settingsAutoFit {
            autoFit8MB = try parseCLIBool(rawAutoFit, option: "autoFit8MB", command: command, isFlag: false)
        } else {
            autoFit8MB = false
        }
        let options = CarouselBatchOptions(
            frame: frame,
            aspect: aspect,
            fill: fill,
            matteWidth: matteWidth,
            matteColor: matteColor,
            fillColor: fillColor,
            numberPrefix: numberPrefix,
            autoFit8MB: autoFit8MB,
            includeLocation: location == "include"
        )

        let files: [String]
        if let manifestFiles {
            files = manifestFiles
        } else {
            files = try await state.orderedScope(command["scope"] ?? "selection")
        }
        if let manifestFiles {
            let registered = Set(state.files)
            let outside = manifestFiles.filter { !registered.contains($0) }
            if !outside.isEmpty { await CameraTagIngest.prepare(outside, state: state) }
        }

        let hasRecipe = command["recipe"] != nil || command["recipe-file"] != nil
        let portable = command["workflow-file"]
        let saved = command["workflow"]
        guard [portable != nil, saved != nil, hasRecipe].filter({ $0 }).count <= 1 else {
            throw CLIError.usage("Choose one recipe or workflow for the carousel.")
        }
        if command["library"] != nil, saved == nil {
            throw CLIError.usage("--library needs --workflow.")
        }
        guard command["groups"] == nil || hasRecipe else {
            throw CLIError.usage("--groups requires a recipe.")
        }
        let recipeInput = try BatchInput.jsonOption(command, name: "recipe")
        let recipe = try recipeInput.map { try EditRecipe($0, groups: command["groups"], state: state) }
        let library = state.styleURLs
        let libraryPaths = library.map(\.path)
        let automation = try (saved ?? portable).map { reference in
            let workflow = try AutomationCommands.resolve(reference, saved: saved != nil, libraryPath: command["library"])
            return try AutomationCommands.Replay(
                workflow: workflow,
                library: library,
                referenceGrade: AutomationCommands.referenceGradeLookup(for: workflow, in: state)
            )
        }
        if id == "export batch", let automation {
            try await preflightWorkflowModels(automation.workflow, fileCount: files.count)
        }

        let chosenDirectory = args.first.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
        let fallbackDirectory = files.first.map {
            URL(fileURLWithPath: $0).deletingLastPathComponent().appending(path: "export-carousel", directoryHint: .isDirectory)
        } ?? URL(fileURLWithPath: WorkspaceState.path("export-carousel"), isDirectory: true)
        let directory = chosenDirectory ?? fallbackDirectory

        struct PreparedCarouselSource {
            let file: String
            let input: URL
            var decision: Decision
            let ranAudioMatch: Bool
        }

        let isGraphAutomation = automation?.workflow.hasGraph == true
        let graphMediaContexts: [String: WorkflowMediaContext] = if isGraphAutomation, let graph = automation?.workflow.graph {
            await AutomationCommands.mediaContexts(for: files, in: state, graph: graph)
        } else {
            [:]
        }
        var workflowFiltered: [String] = []
        var graphTraces: [[String: Any]] = []
        var prepared: [PreparedCarouselSource] = []
        var skippedEntries: [[String: String]] = []
        var workflowSkipped: [[String: String]] = []
        var skippedMoments = 0
        var workflowWarnings: [String] = []

        for file in files {
            let input = URL(fileURLWithPath: file)
            var info = stat()
            if !MediaFiles.isMedia(input) || stat(input.mediaFile.path, &info) != 0 || (info.st_mode & S_IFMT) != S_IFREG
                || !FileManager.default.isReadableFile(atPath: input.mediaFile.path) {
                let reason = "The source is unavailable or its format is unsupported."
                skippedEntries.append(["file": file, "reason": reason])
                if automation != nil { workflowSkipped.append(["file": file, "error": reason]) }
                continue
            }
            let original = state.decision(file)
            let decision: Decision
            var ranAudioMatch = true
            if isGraphAutomation, let automation {
                let context = graphMediaContexts[file] ?? WorkflowMediaContext(
                    url: input,
                    moments: state.moments(for: file),
                    mark: state.mark(for: file)
                )
                let applied: AutomationCommands.Replay.Result
                do {
                    applied = try await automation.applyGraph(
                        to: original,
                        file: file,
                        context: context,
                        enhanceDeclined: state.enhanceRecord(for: file).declined
                    )
                } catch is CancellationError { throw CancellationError() }
                catch {
                    skippedEntries.append(["file": file, "reason": error.localizedDescription])
                    workflowSkipped.append(["file": file, "error": error.localizedDescription])
                    continue
                }
                if let trace = applied.trace {
                    graphTraces.append((try json(trace) as? [String: Any]) ?? ["file": file])
                }
                if applied.filteredOut {
                    workflowFiltered.append(file)
                    skippedEntries.append(["file": file, "reason": "Filtered out by workflow."])
                    continue
                }
                decision = applied.decision
                ranAudioMatch = applied.trace?.ranEnabledAudioMatch == true
                skippedMoments += applied.skippedMomentOperations
                workflowWarnings += applied.warnings.map { "\(input.itemName): \($0)" }
            } else if let automation {
                do {
                    let applied = try await automation.apply(to: original, file: file, moments: state.moments(for: file),
                                                             enhanceDeclined: state.enhanceRecord(for: file).declined)
                    decision = applied.decision
                    skippedMoments += applied.skippedMomentOperations
                    workflowWarnings += applied.warnings.map { "\(input.itemName): \($0)" }
                } catch is CancellationError { throw CancellationError() }
                catch {
                    skippedEntries.append(["file": file, "reason": error.localizedDescription])
                    workflowSkipped.append(["file": file, "error": error.localizedDescription])
                    continue
                }
            } else {
                decision = try await recipe?.apply(to: original, state: state, file: file) ?? original
            }
            prepared.append(PreparedCarouselSource(file: file, input: input, decision: decision, ranAudioMatch: ranAudioMatch))
        }
        if id == "export batch", !prepared.isEmpty {
            let gradeTargets: [(fileID: String, grade: Grade)] = prepared.compactMap { item in
                guard let grade = try? item.decision.grade(library: library) else { return nil }
                return (fileID: item.file, grade: grade)
            }
            try await preflightGradeModels(gradeTargets)
        }

        var audioMatchSummary: [String: Any]?
        let audioMatchIndices = prepared.indices.filter { prepared[$0].ranAudioMatch }
        let shouldRunAudioMatch: Bool = if isGraphAutomation {
            (automation?.workflow.hasAudioMatchSteps == true) && !audioMatchIndices.isEmpty
        } else {
            (automation?.workflow.hasAudioMatchSteps == true) && (!audioMatchIndices.isEmpty || files.isEmpty)
        }
        if let automation, shouldRunAudioMatch {
            let eligibleURLs = audioMatchIndices.map { prepared[$0].input.standardizedFileURL }
            var audioMap: [URL: AudioEdits] = [:]
            audioMap.reserveCapacity(audioMatchIndices.count)
            for index in audioMatchIndices {
                audioMap[prepared[index].input.standardizedFileURL] = prepared[index].decision.audio ?? AudioEdits()
            }
            let outcome: AutomationAudioMatchStep.ReplayOutcome
            do {
                outcome = try automation.workflow.applyingAudioMatch(to: audioMap, orderedTargets: eligibleURLs)
            } catch is CancellationError { throw CancellationError() }
            catch { throw CLIError.failed("E_AUTOMATION", error.localizedDescription) }
            for index in audioMatchIndices {
                let url = prepared[index].input.standardizedFileURL
                let beforeAudio = prepared[index].decision.audio ?? AudioEdits()
                if let updatedAudio = outcome.updatedAudioEdits[url], updatedAudio != beforeAudio {
                    prepared[index].decision.audio = updatedAudio
                }
            }
            audioMatchSummary = [
                "matchedTargets": outcome.matchedTargets.map(\.path),
                "changedTargets": outcome.changedTargets.map(\.path),
                "skippedMissingEntries": outcome.skippedMissingEntries.map(\.target.relativePath),
                "unmatchedTargets": outcome.unmatchedTargets.map(\.path),
            ]
        }

        let activeReserved = state.jobs
            .filter { ["waiting", "rendering", "cancelling", "publishing"].contains($0.status) }
            .flatMap { job -> [URL] in
                if let split = job.carouselSplitOutputs, !split.isEmpty {
                    return split.map { URL(fileURLWithPath: $0) }
                }
                return [URL(fileURLWithPath: job.output)]
            }
        let carouselPlan = CarouselBatchPlan.resolve(
            sources: prepared.map(\.input),
            directory: directory,
            options: options,
            reserving: activeReserved,
            extraSettings: extraSettings
        )
        for item in carouselPlan.skipped {
            skippedEntries.append(["file": item.source.path, "reason": item.reason])
            if automation != nil {
                workflowSkipped.append(["file": item.source.path, "error": item.reason])
            }
        }

        let decisionByPath = Dictionary(uniqueKeysWithValues: prepared.map { ($0.input.path, $0.decision) })
        let tokenFiles = carouselPlan.slides.compactMap { slide -> String? in
            let overlays = decisionByPath[slide.source.path]?.textOverlays ?? []
            return overlays.contains(where: { TextTokens.containsTokens($0.content) }) ? slide.source.path : nil
        }
        let tokenContexts = await TextCommands.tokenContexts(
            for: tokenFiles, in: state, fallbackOrder: manifestFiles, readOnly: planning
        )

        var jobs: [WorkspaceState.Job] = []
        jobs.reserveCapacity(carouselPlan.slides.count)
        for slide in carouselPlan.slides {
            let decision = decisionByPath[slide.source.path] ?? state.decision(slide.source.path)
            jobs.append(WorkspaceState.Job(
                file: slide.source.path,
                output: slide.destination.path,
                status: "waiting",
                recipe: ExportRecipe(
                    preset: slide.preset,
                    aspect: slide.aspect,
                    location: location,
                    settings: slide.settings,
                    decision: decision,
                    library: libraryPaths,
                    tokenContext: tokenContexts[slide.source.path]
                )
            ))
        }

        var result: [String: Any] = [
            "frame": frame.rawValue,
            "preset": frame.presetID,
            "directory": directory.path,
            "jobs": try json(jobs),
            "outputs": planning ? jobs.map(\.output) : [String](),
            "skipped": skippedEntries,
            "warnings": carouselPlan.warnings,
            "preflight": try json(carouselPlan.preflight),
        ]
        appendAutomationResult(
            to: &result,
            automation: automation,
            workflowSkipped: workflowSkipped,
            isGraphAutomation: isGraphAutomation,
            graphTraces: graphTraces,
            workflowFiltered: workflowFiltered,
            audioMatchSummary: audioMatchSummary,
            skippedMoments: skippedMoments,
            workflowWarnings: workflowWarnings
        )

        if planning {
            var details: [[String: Any]] = []
            for job in jobs {
                do {
                    let decision = job.recipe?.decision ?? state.decision(job.file)
                    let jobSettings = job.recipe?.settings ?? [:]
                    let plan = try await ProductionExport.plan(
                        source: URL(fileURLWithPath: job.file),
                        grade: decision.grade(library: library),
                        destination: URL(fileURLWithPath: job.output),
                        preset: job.recipe?.preset ?? frame.presetID,
                        aspect: job.recipe?.aspect ?? aspect,
                        settings: jobSettings
                    )
                    details.append(["output": job.output, "plan": try json(plan)])
                } catch {
                    details.append(["output": job.output, "error": error.localizedDescription])
                }
            }
            result["details"] = details
            return (result, nil)
        }

        if !jobs.isEmpty {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            state.jobs += jobs
        }
        result["failures"] = 0
        return (result, jobs.isEmpty ? nil : state)
    }

    private func appendAutomationResult(
        to result: inout [String: Any],
        automation: AutomationCommands.Replay?,
        workflowSkipped: [[String: String]],
        isGraphAutomation: Bool,
        graphTraces: [[String: Any]],
        workflowFiltered: [String],
        audioMatchSummary: [String: Any]?,
        skippedMoments: Int,
        workflowWarnings: [String]
    ) {
        guard let automation else { return }
        if !workflowWarnings.isEmpty { result["warnings"] = (result["warnings"] as? [String] ?? []) + workflowWarnings }
        result["workflow"] = AutomationCommands.describe(automation.workflow)
        result["workflowSkipped"] = workflowSkipped
        if isGraphAutomation {
            result["graphSummary"] = [
                "visitedItems": graphTraces.count,
                "routedItems": graphTraces.count - workflowFiltered.count,
                "filteredOutItems": workflowFiltered.count,
                "workflowFiltered": workflowFiltered,
                "itemTraces": graphTraces,
            ] as [String: Any]
        }
        if let audioMatchSummary { result["audioMatch"] = audioMatchSummary }
        if automation.workflow.hasMomentSteps {
            result["unsavedMomentSteps"] = automation.workflow.momentStepCount
            result["skippedMomentOperations"] = skippedMoments
        }
    }

    private func applyPhotoExportOptions(
        to settings: inout [String: String],
        location: inout String,
        explicitLocation: String?,
        presetIsUserPreset: Bool = false,
        applyStillOnlyFlags: Bool = true
    ) throws {
        if let rawDPI = command["dpi"] {
            let dpi = try command.integer(rawDPI, in: 1...2400, label: "dpi")
            if applyStillOnlyFlags {
                settings["dpi"] = String(dpi)
            }
        }
        if let rawMetadata = command["metadata"] {
            let choice = try command.choice(rawMetadata, from: ["include", "omit"], label: "metadata")
            if applyStillOnlyFlags {
                settings["includeMetadata"] = choice == "include" ? "true" : "false"
            }
        }
        if command["strip-gps"] != nil {
            if explicitLocation == "include" {
                throw CLIError.usage("--strip-gps cannot be combined with --location include.")
            }
            location = "omit"
            settings["stripGPS"] = "true"
        } else if explicitLocation == "include", presetIsUserPreset, settings["stripGPS"] == nil {
            settings["stripGPS"] = "false"
        }
    }

    private func applyCarouselSplitOptions(to settings: inout [String: String]) throws {
        if let slidesArg = command["carousel-slides"] {
            let trimmed = slidesArg.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed == "off" || trimmed == "0" {
                settings.removeValue(forKey: "carouselSlides")
            } else {
                let slides = try command.integer(slidesArg, in: CarouselSplitPlan.slideRange, label: "carousel-slides")
                settings["carouselSlides"] = String(slides)
            }
        }
        if let alignArg = command["carousel-align"] {
            let align = try command.number(alignArg, in: -1...1, label: "carousel-align")
            settings["carouselAlign"] = String(format: "%.6g", locale: Locale(identifier: "en_US_POSIX"), align)
        }
    }

    private func requestedCarouselSlides(in settings: [String: String]) -> Int? {
        guard let raw = settings["carouselSlides"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty, raw.lowercased() != "off", raw != "0",
              let count = Int(raw), CarouselSplitPlan.slideRange.contains(count) else { return nil }
        return count
    }

    private func carouselSplitSummary(_ split: CarouselSplitPlan, outputs: [String]) throws -> [String: Any] {
        var dict = (try json(split) as? [String: Any]) ?? [:]
        dict["stripWidth"] = split.stripWidth
        dict["stripHeight"] = split.stripHeight
        dict["outputs"] = outputs
        return dict
    }
}
