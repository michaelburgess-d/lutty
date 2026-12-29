import CoreMedia
import Foundation
import LuttyCore

struct WorkspaceOperation {
    let command: Invocation
    var state: WorkspaceState
    var manifestFiles: [String]?
    var shotMatchWarm: ShotMatchCacheWarmResult? = nil
    /// What the project recorded about its files, by path. A workspace file records nothing.
    var mediaFingerprints: [String: UnifyFileFingerprint] = [:]
    /// The project package URL when invoked through `--project`; nil for plain `--workspace`.
    var projectPackageURL: URL? = nil

    var id: String { command.command.id }
    var args: [String] { command.arguments }

    func run() async throws -> (Any, WorkspaceState?) {
        if id.hasPrefix("spatial "), let projectPackageURL {
            return try await SpatialCommands.run(command, state: state, project: projectPackageURL)
        }
        if id.hasPrefix("history ") { return try await WorkspaceHistory.run(command, state: state) }
        if id == "picture show" || id == "picture colour list"
            || (["picture set", "picture reset", "picture curve"].contains(id) && command["dry-run"] != nil)
            || (id == "picture colour add" && command["dry-run"] != nil && command["at"] == nil) {
            return try await PictureCommands.run(command, state: state)
        }
        if id == "picture stabilize", command["status"] != nil {
            return try await StabilisationCommands.run(command, state: state)
        }
        if id.hasPrefix("picture retouch ") {
            return try await RetouchCommands.run(command, state: state)
        }
        if id == "text list" {
            return try await TextCommands.run(command, state: state)
        }
        if id == "look links" {
            return (listLookLinks(), nil)
        }
        if id == "style layers list" || id == "style custom list" {
            return try StyleLayerCommands.run(command, state: state)
        }
        if id == "style suggest" {
            return try await styleSuggest()
        }
        if id == "mask status" {
            return try await MaskCommands.run(command, state: state)
        }
        if id == "depth status" || (["depth blur", "depth haze"].contains(id) && command["dry-run"] != nil) {
            return try await DepthCommands.run(command, state: state)
        }
        if id.hasPrefix("media moments ") {
            return try await MomentCommands.run(command, state: state)
        }
        if id.hasPrefix("media cull ") {
            return try await CullCommands.run(command, state: state)
        }
        if id == "shots split" {
            return try await ShotCommands.split(command, state: state)
        }
        if id == "shots grade list" || id == "shots grade show" {
            return try await ShotGradingCommands.run(command, state: state)
        }
        if id == "media versions" {
            return try await MediaVersionsCommands.run(command, state: state)
        }
        if id == "media places" {
            return try await MediaPlacesCommands.run(command, state: state)
        }
        if id.hasPrefix("media clock ") {
            return try await MediaClockCommands.run(command, state: state)
        }
        if id == "edit enhance" {
            state.seedCameraLogTags()
            return try await enhance()
        }
        if id == "auto bias save-from", command["apply-here"] == nil {
            return (try await AutoBiasCommands.saveFromWithMetadata(command, state: state), nil)
        }
        if id == "edit copy-from", command["dry-run"] != nil {
            return try await copyEdits(dryRun: true)
        }
        if id == "audio profile" || (id == "audio match" && command["dry-run"] != nil) {
            return try await AudioMatchCommands.run(command, state: state)
        }
        if id == "audio replace list" || (["audio replace set", "audio replace remove"].contains(id) && command["dry-run"] != nil) {
            return try await VoiceReplacementCommands.run(command, state: state, projectPackageURL: projectPackageURL)
        }
        if id == "picture replace list" || (["picture replace set", "picture replace remove"].contains(id) && command["dry-run"] != nil) {
            return try await PictureReplacementCommands.run(command, state: state)
        }
        if id == "grade match show" || (id.hasPrefix("grade match ") && command["dry-run"] != nil) {
            return try await shotMatch()
        }
        if id == "edit snapshot list" {
            var operation = self
            return try operation.editSnapshots()
        }
        if id == "media copy list" {
            var operation = self
            return try operation.virtualCopies()
        }
        if id == "notes get" {
            var operation = self
            return try operation.editNotes()
        }
        if id == "timeline inspect" {
            return try await inspectTimeline()
        }
        if id == "transcript analyze" || id == "transcript show" || id == "transcript review"
            || id == "transcript export" {
            return try await TranscriptCommands.run(command, state: state)
        }
        if id == "timeline level-dialogue", command["dry-run"] != nil {
            var operation = self
            return try await operation.editTimeline()
        }
        if id == "motion show" {
            return try await MotionCommands.run(command, state: state)
        }
        if id == "fx list" {
            return try VideoFXCommands.run(command, state: state)
        }
        var operation = self
        // Unedited videos default to their camera log tag, so read new or changed tags before anything resolves
        // a decision, and again for media the command added. A read-only command saves only the tags.
        let dryRun = command["dry-run"] != nil
        let tagsChanged = await operation.state.refreshCameraLogTags(dryRun: dryRun)
        let refreshed = operation.state
        let (output, update) = try await operation.execute()
        guard var update else { return (output, !dryRun && tagsChanged && id != "edit copy-from" ? refreshed : nil) }
        // Apply already validated the source revisions immediately before returning its changes.
        // It neither adds media nor needs another camera tag read before the workspace save. Commands that add
        // media have read its tags already.
        if !["automation apply", "media open", "media add", "media drop"].contains(id),
           !update.hasCameraLogTags(of: refreshed) {
            await update.refreshCameraLogTags(dryRun: dryRun)
        }
        return (output, update)
    }

    private mutating func execute() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "picture check", "picture set", "picture reset",
             "picture colour add", "picture colour set", "picture colour remove",
             "picture curve":
            return try await PictureCommands.run(command, state: state)
        case "picture stabilize":
            return try await StabilisationCommands.run(command, state: state)
        case "shots grade set", "shots grade reset":
            return try await ShotGradingCommands.run(command, state: state)
        case "text add", "text set", "text remove":
            return try await TextCommands.run(command, state: state)
        case "transcript apply":
            return try await TranscriptCommands.run(command, state: state)
        case "style layers add", "style layers add-adjustment", "style layers move-adjustments",
             "style layers set", "style layers move", "style layers remove",
             "style custom save", "style custom apply", "style custom rename", "style custom delete":
            return try StyleLayerCommands.run(command, state: state)
        case "mask objects", "mask set", "mask click", "mask correct", "mask track", "mask clear", "mask export":
            return try await MaskCommands.run(command, state: state)
        case "depth analyze", "depth blur", "depth haze", "depth export":
            return try await DepthCommands.run(command, state: state)
        case "workspace defaults", "workspace recent", "workspace relink", "debug info":
            return try AdditionalCommands.workspace(command, state: &state)
        case "media missing list", "media missing relink", "media missing relink-folder", "media missing dismiss":
            return try AdditionalCommands.mediaMissing(command, state: &state, fingerprints: mediaFingerprints)
        case "workspace status":
            return (try json(state), nil)
        case "media open", "media add", "media drop", "media filter", "media select", "media move":
            return try await changeMedia()
        case "media list":
            return (try await mediaList(), nil)
        case "media search":
            return try await mediaSearch()
        case "media similar":
            return try await mediaSimilar()
        case "media index":
            return try await mediaIndex()
        case "media mark":
            // Five stars and a pick are the same mark.
            let name = try command.choice(args[0] == "5" ? "pick" : args[0], from: MediaMark.allCases.map(\.rawValue), label: "mark")
            let files = try state.scope(command["scope"] ?? "current")
            guard let mark = MediaMark(rawValue: name) else { throw CLIError.usage("Enter a supported mark.") }
            state.setMark(mark, files: files)
            return (["mark": name, "files": files], state)
        case "media pair":
            let choice = try command.choice(args[0], from: ["both", "one"], label: "pair")
            let result = try state.setShowsBothFiles(choice == "both", of: state.item(command["file"]))
            return (result, state)
        case "media poster":
            let file = try state.item(command["file"])
            let edge = try command.integer(command["long-edge"] ?? "320", in: 1...4096, label: "long edge")
            let image = try await PreviewMedia.poster(from: URL(fileURLWithPath: file), longEdge: edge)
            let output = WorkspaceState.path(args[0])
            let render = Render()
            try render.write(image.image, to: output)
            return (render.stillResult(image.image, file: output, time: image.time), nil)
        case "media info":
            let file = try state.item(args.first)
            var info = try mediaInfo(file)
            let url = URL(fileURLWithPath: file)
            if info["missing"] as? Bool != true {
                let (metadata, probe) = try await MediaMetadataReader.readWithFormat(url)
                info["format"] = try json(probe)
                if let duration = probe.duration { info["duration"] = duration }
                if let fps = probe.fps { info["fps"] = fps }
                info["width"] = probe.width
                info["height"] = probe.height
                let dateFormat = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
                let clocks = state.resolvedCameraClocks
                let clockOffset = clocks.offset(make: metadata.make, model: metadata.model)
                info["captured"] = clocks.correctedCaptureDate(for: metadata).map(dateFormat.format)
                if let originalDate = metadata.captureDate, abs(clockOffset) >= 1e-6 {
                    info["cameraClockOffsetSeconds"] = clockOffset
                    info["originalCaptured"] = dateFormat.format(originalDate)
                }
                info["utcOffset"] = metadata.utcOffsetSeconds
                info["captureTimeAssumesLocalZone"] = metadata.captureTimeAssumesLocalZone
                info["fileCreated"] = metadata.fileCreationDate.map(dateFormat.format)
                info["latitude"] = metadata.latitude
                info["longitude"] = metadata.longitude
                if let coordinate = MediaPlaces.Coordinate(metadata),
                   let place = state.savedPlaceNames.nearestName(for: coordinate) {
                    info["place"] = place
                }
                info["orientation"] = metadata.orientation?.rawValue
                info["transfer"] = metadata.transfer?.rawValue
                info["audioTracks"] = try metadata.audioTracks.map(json)
                info["make"] = metadata.make
                info["model"] = metadata.model
                info["lens"] = metadata.lens
                info["iso"] = metadata.iso
                info["shutterSeconds"] = metadata.shutterSeconds
                info["aperture"] = metadata.aperture
                info["focalLength"] = metadata.focalLength
                info["pictureProfile"] = metadata.pictureProfile
                info["cameraStabilisation"] = metadata.cameraStabilisation?.rawValue
                info["bytes"] = metadata.fileSize
                info["flags"] = metadata.flags.map(\.rawValue)
            }
            return (info, nil)
        case "look list":
            let builtIn = StockLook.allCases.map { Look(path: $0.rawValue, title: $0.title, status: "ready",
                                                        reason: nil, role: "creative") }
            let looks = (state.looks + builtIn).filter { look in
                guard let search = command["search"], !search.isEmpty else { return true }
                return look.title.localizedCaseInsensitiveContains(search) ||
                    URL(fileURLWithPath: look.path).lastPathComponent.localizedCaseInsensitiveContains(search)
            }
            return (try json(looks), nil)
        case "look inspect":
            if let stock = StockLook(rawValue: args[0]) {
                return (try json(Look(path: stock.rawValue, title: stock.title, status: "ready", reason: nil,
                                      role: "creative")), nil)
            }
            return (try json(state.look(args[0])), nil)
        case "look import", "look remove", "look select", "look apply", "look link", "look unlink",
             "grade show", "grade input", "grade auto":
            return try await changeGrade()
        case "grade match apply", "grade match set", "grade match remove":
            return try await shotMatch()
        case "picture crop":
            return try await cropPicture()
        case "edit recipe":
            let sourceCount = [!args.isEmpty, command["recipe-file"] != nil, command["saved"] != nil].filter { $0 }.count
            guard sourceCount <= 1 else {
                throw CLIError.usage("Use only one of an inline recipe, --recipe-file, or --saved.")
            }
            let recipe: EditRecipe
            if let savedRef = command["saved"] {
                guard let entry = RecipeLibraryStore.shared.find(nameOrID: savedRef) else {
                    throw CLIError.failed("E_OPERATION", "No saved recipe matches “\(savedRef)”.")
                }
                recipe = try EditRecipe(portable: entry.recipe, groups: command["groups"], state: state)
            } else if let encoded = try args.first ?? BatchInput.jsonOption(command, name: "recipe") {
                recipe = try EditRecipe(encoded, groups: command["groups"], state: state)
            } else {
                throw CLIError.usage("Provide a JSON recipe, --recipe-file, or --saved.")
            }
            let files = try state.scope(command["scope"] ?? "current")
            let subjects = recipe.subjects(in: files, state: state)
            let beforeRecipe = state
            var edits: [Decision] = []
            var warnings: [String] = []
            var changedFiles: [String] = []
            var changed = false
            for file in files {
                let original = state.decision(file)
                let isVideo = GradeEngine.isVideo(URL(fileURLWithPath: file))
                if let warning = recipe.videoOnlyFrameFXWarning(isVideo: isVideo), !warnings.contains(warning) {
                    warnings.append(warning)
                }
                let edit = try await recipe.apply(
                    to: original,
                    state: state,
                    file: file,
                    isVideo: isVideo,
                    subjects: subjects[file]
                )
                if !WorkspaceHistory.decisionsEqual(original, edit) {
                    state.decisions[file] = edit
                    changed = true
                    changedFiles.append(file)
                    edits.append(edit)
                } else {
                    edits.append(original)
                }
            }
            if !changedFiles.isEmpty {
                state.spreadLinkedLooks(from: beforeRecipe, changedFiles: changedFiles)
                edits = files.map { state.decision($0) }
            }
            var response: [String: Any] = ["files": files, "edits": try json(edits)]
            if !warnings.isEmpty { response["warnings"] = warnings }
            return (response, changed ? state : nil)
        case "edit copy-from":
            return try await copyEdits(dryRun: false)
        case "automation dry-run":
            return try await AutomationCommands.dryRun(command, state: state, selectedFiles: manifestFiles)
        case "automation preview", "automation apply":
            return try await AutomationCommands.run(command, state: state, selectedFiles: manifestFiles,
                                                     preview: id == "automation preview")
        case "edit reset":
            let file = try state.item(command["file"])
            // As the app's Reset Edits: the inherited input, otherwise the camera tag or the file's default.
            let original = state.decision(file)
            var reset = AdditionalCommands.defaultDecision(file, state: state)
            reset.auto = AutoMode.off.rawValue
            let decisionChanged = !WorkspaceHistory.decisionsEqual(original, reset)
            var transportChanged = false
            if decisionChanged {
                state.decisions[file] = reset
            }
            if file == state.current, state.transport.time != 0 || state.transport.playing {
                state.transport.time = 0
                state.transport.playing = false
                transportChanged = true
            }
            return (try json(decisionChanged ? reset : original), decisionChanged || transportChanged ? state : nil)
        case "edit reel-cover":
            return try await editReelCover()
        case "edit snapshot create", "edit snapshot restore", "edit snapshot delete":
            return try editSnapshots()
        case "media copy create", "media copy rename", "media copy delete":
            return try virtualCopies()
        case "notes get", "notes set", "notes clear":
            return try editNotes()
        case "recipe save":
            let file = try state.item(command["file"])
            let groups = try EditRecipe.groups(command["groups"], fallback: [.styles, .picture])
            var original = state.decision(file)
            if !groups.contains(.source) {
                original.inputLut = nil
            }
            if !groups.contains(.styles) {
                original.look = nil
                original.styleLayers = nil
            }
            var grade = try original.grade(library: state.styleURLs)
            if let key = original.look, let style = grade.look, style.kind != .stock { grade.layerStyles[key] = style }
            let recipe = try PortableEditRecipe(name: args[0], grade: grade, groups: groups, autoFrame: command["auto-frame"] != nil)
            if args.count == 2 {
                let output = URL(fileURLWithPath: WorkspaceState.path(args[1]))
                try Render.requireNewFile(output)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(recipe).write(to: output, options: .withoutOverwriting)
                return (["output": output.path, "recipe": try json(recipe)], nil)
            }
            let now = Date()
            let saved: SavedEditRecipe
            do {
                let existing = RecipeLibraryStore.shared.find(nameOrID: args[0])
                let entry = SavedEditRecipe(
                    id: existing?.id ?? recipe.id,
                    name: args[0],
                    recipe: recipe,
                    createdAt: existing?.createdAt ?? now,
                    updatedAt: now
                )
                saved = try RecipeLibraryStore.shared.save(entry)
            } catch let error as LuttyError {
                throw CLIError.failed("E_OPERATION", error.localizedDescription)
            }
            return (["saved": RecipeLibraryCommands.describe(saved), "recipe": try json(saved.recipe)], nil)
        case "timeline covers", "timeline list", "timeline split", "timeline speed", "timeline volume", "timeline level-dialogue", "timeline ramp", "timeline conform", "timeline freeze",
             "timeline trim", "timeline remove-cut", "timeline close-gap", "timeline delete", "timeline reset",
             "timeline transition set", "timeline transition clear", "timeline audio-split set":
            return try await editTimeline()
        case "motion preset", "motion keyframe set", "motion keyframe clear", "motion edge-clamp", "motion clear":
            return try await MotionCommands.run(command, state: state)
        case "fx add", "fx set", "fx remove", "fx clear":
            return try VideoFXCommands.run(command, state: state)
        case "audio show", "audio set", "audio preset", "audio waveform":
            return try await editAudio()
        case "audio profile", "audio match":
            return try await AudioMatchCommands.run(command, state: state)
        case "audio replace list", "audio replace set", "audio replace remove":
            return try await VoiceReplacementCommands.run(command, state: state, projectPackageURL: projectPackageURL)
        case "picture replace list", "picture replace set", "picture replace remove":
            return try await PictureReplacementCommands.run(command, state: state)
        case "picture auto-frame":
            let file = try state.item(command["file"])
            var decision = state.decision(file)
            if let aspect = command["aspect"] {
                if aspect == "original" || aspect == "free" {
                    decision.crop = aspect
                    decision.customCropRatio = nil
                } else if let preset = FrameCrop(rawValue: aspect), preset.ratio != nil {
                    decision.crop = preset.rawValue
                    decision.customCropRatio = nil
                } else if let ratio = FrameCrop.parseRatio(aspect) {
                    decision.crop = FrameCrop.custom.rawValue
                    decision.customCropRatio = ratio
                } else {
                    throw CLIError.usage("Enter a supported aspect or a width:height ratio.")
                }
                decision.rectangle = nil
            }
            let grade = try decision.grade(library: state.styleURLs)
            guard let mode = AutoFrameMode(rawValue: command["mode"] ?? "auto") else {
                throw CLIError.usage("Choose auto, level, frame, compose, or shape.")
            }
            let advice = try await GradeEngine(context: SharedCIContexts.working).frameAdvice(for: URL(fileURLWithPath: file), grade: grade, mode: mode)
            guard let proposal = advice.suggestion else {
                // Say why nothing was suggested: a face the crop would cut, frames that disagree, or nothing to fix.
                let summary = advice.summary.isEmpty ? "Framing already looks good." : advice.summary
                return (["summary": summary, "decision": try json(state.decision(file))], nil)
            }
            decision.geometry = proposal.geometry.isIdentity ? nil : proposal.geometry
            let rect = proposal.rectangle
            decision.rectangle = [rect.minX, rect.minY, rect.width, rect.height]
            if grade.crop == .original { decision.crop = "free" }
            state.decisions[file] = decision
            return (["summary": proposal.reason, "decision": try json(decision)], command["dry-run"] == nil ? state : nil)
        case "picture nudge":
            return try await nudgeCrop()
        case "picture rotate", "picture flip", "picture straighten", "picture perspective",
             "picture stretch", "picture distortion", "picture lens", "picture swap-orientation",
             "picture variant", "picture geometry":
            return try await editGeometry()
        case "style auto":
            return try await autoStyleControls()
        case "auto bias save-from":
            return try await AutoBiasCommands.saveFromApplyingWithMetadata(command, state: state)
        case "auto bias clear":
            return try AutoBiasCommands.clear(command, state: state)
        case "auto bias update":
            return try await AutoBiasCommands.updateWithMetadata(command, state: state)
        case "grade analyze":
            let file = URL(fileURLWithPath: try state.item(command["file"]))
            return (try json(await GradeEngine(context: SharedCIContexts.working).analyze(source: file, with: state.decision(file.path).grade(library: state.styleURLs))), nil)
        case "look thumbnails":
            return (try await thumbnails(), nil)
        case "cache stats":
            return (try json(cache().stats()), nil)
        case "cache clear":
            return (try json(cache().clear()), nil)
        case "cache benchmark":
            let file = URL(fileURLWithPath: try state.item(command["file"]))
            let runs = try command.integer(command["runs"] ?? "10", in: 1...100, label: "runs")
            let result = try await PreviewCache.benchmark(source: file, runs: runs)
            return (["sampleCount": result.runs, "residentSwitchP95Milliseconds": result.residentSwitchP95Milliseconds,
                     "details": try json(result)], nil)
        case "export course":
            return (try await CourseClipExport.run(command, state: state), nil)
        case "export frame":
            let source = try state.video()
            let cursor = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") } ?? state.transport.time
            let output = URL(fileURLWithPath: WorkspaceState.path(args[0]))
            try Render.requireNewFile(output)
            let render = Render()
            var grade = try state.decision(source.path).grade(library: state.styleURLs)
            grade.textTokenContext = await TextCommands.tokenContext(for: source.path, in: state, overlays: grade.textOverlays)
            if command["include-frame-fx"] != nil {
                let replacementSession = try await PictureReplacementRenderer.openForExport(of: grade, clipURL: source)
                defer { replacementSession?.close() }
                grade = try await render.prepare(grade, source: source.path)
                grade.pictureReplacementSession = replacementSession
                let renderer = FrameFXPreviewRenderer()
                let cmTime = CMTime(seconds: cursor, preferredTimescale: TimelineEdits.timeScale)
                let fxFrame = try await renderer.renderPausedFrame(
                    source: source,
                    grade: grade,
                    atEditedTime: cmTime,
                    quality: .balanced,
                    engine: render.engine
                )
                let renderGrade = fxFrame.isGap ? Grade() : grade
                let rendered = render.engine.render(
                    fxFrame.image,
                    with: renderGrade,
                    at: fxFrame.editedTime.seconds,
                    pictureOwner: fxFrame.isGap ? nil : fxFrame.pictureOwner,
                    sourceTime: fxFrame.isGap ? nil : fxFrame.sourceTime,
                    skipSpatialNoiseReduction: fxFrame.temporalApplied
                )
                try replacementSession?.checkFailure()
                try Render.withNewOutput(output) { try render.engine.writeCapturedFrame(rendered, to: output) }
                var result = render.stillResult(rendered, file: output.path, time: fxFrame.editedTime.seconds)
                result["includeFrameFx"] = true
                result["temporalDenoiseApplied"] = fxFrame.temporalApplied
                return (result, nil)
            }
            let captured = try await render.engine.captureVideoFrame(from: source, at: cursor, with: grade)
            try Render.withNewOutput(output) { try render.engine.writeCapturedFrame(captured.image, to: output) }
            return (render.stillResult(captured.image, file: output.path, time: captured.time), nil)
        case "export preview":
            return (try await exportPreview(), nil)
        case "look preview", "look compare", "view render":
            return (try await renderFrame(), nil)
        case "view page", "view zoom", "view pan", "view status", "view fullscreen", "view gallery",
             "view selector", "view lanes", "view inspector", "view preview", "view overlay", "view safe-zone",
             "view layout-reset":
            return try changeView()
        case "view layout":
            return try await previewLayout()
        case "transport status", "transport seek", "transport scrub", "transport step",
             "transport speed", "transport play", "transport pause":
            return try await transport()
        case "export preflight":
            return (try await exportPreflight(), nil)
        case "export split":
            return try await exportSplit()
        case "export carousel":
            return try await exportCarousel()
        case "export plan", "export run", "export quick", "export batch", "export queue", "automation run":
            return try await export()
        case "export cancel":
            return (try json(ExportQueue.cancel(args[0], state: &state)), state)
        case "export retry":
            return (try json(ExportQueue.retry(args[0], state: &state)), state)
        default:
            throw CLIError.pending(id.replacingOccurrences(of: " ", with: "."))
        }
    }
}
