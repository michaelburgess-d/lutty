import CoreImage
import CoreMedia
import Foundation
import LuttyCore

struct WorkspaceOperation {
    let command: Invocation
    var state: WorkspaceState
    var manifestFiles: [String]?

    private var id: String { command.command.id }
    private var args: [String] { command.arguments }

    func run() async throws -> (Any, WorkspaceState?) {
        if id.hasPrefix("history ") { return try await WorkspaceHistory.run(command, state: state) }
        if id == "picture show" || (["picture set", "picture reset"].contains(id) && command["dry-run"] != nil) {
            return try PictureCommands.run(command, state: state)
        }
        if id.hasPrefix("picture retouch ") {
            return try RetouchCommands.run(command, state: state)
        }
        if id == "text list" {
            return try await TextCommands.run(command, state: state)
        }
        if id == "style layers list" {
            return try StyleLayerCommands.run(command, state: state)
        }
        if id.hasPrefix("media moments ") {
            return try await MomentCommands.run(command, state: state)
        }
        if id == "shots split" {
            return try await ShotCommands.split(command, state: state)
        }
        if id == "media versions" {
            let files = state.files.map { URL(fileURLWithPath: $0) }
                .filter { MediaFormats.isVideo($0) && !MediaFormats.isMatroska($0) }
            // Even cache hits update access order. Keep this inspection free of writes.
            let catalog = try await MediaMetadataReader.readCatalog(files, cache: nil)
            return (["stacks": try json(MediaVersions.candidates(catalog))], nil)
        }
        if id == "media places" {
            return try await MediaPlacesCommands.run(command, state: state)
        }
        if id == "edit enhance" {
            return try await enhance()
        }
        if id == "auto bias save-from" {
            return (try await AutoBiasCommands.saveFromWithMetadata(command, state: state), nil)
        }
        if id == "edit copy-from", command["dry-run"] != nil {
            return try await copyEdits(dryRun: true)
        }
        if id == "audio profile" || (id == "audio match" && command["dry-run"] != nil) {
            return try await AudioMatchCommands.run(command, state: state)
        }
        var operation = self
        // Unedited videos default to their camera log tag, so read new or changed tags before anything resolves
        // a decision, and again for media the command added. A read-only command saves only the tags.
        let tagsChanged = await operation.state.refreshCameraLogTags()
        let refreshed = operation.state
        let (output, update) = try await operation.execute()
        guard var update else { return (output, tagsChanged && id != "edit copy-from" ? refreshed : nil) }
        // Apply already validated the source revisions immediately before returning its changes.
        // It neither adds media nor needs another camera tag read before the workspace save.
        if id != "automation apply" { await update.refreshCameraLogTags() }
        return (output, update)
    }

    private mutating func execute() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "picture set", "picture reset":
            return try PictureCommands.run(command, state: state)
        case "text add", "text set", "text remove":
            return try await TextCommands.run(command, state: state)
        case "style layers add", "style layers set", "style layers move", "style layers remove":
            return try StyleLayerCommands.run(command, state: state)
        case "workspace defaults", "workspace recent", "workspace relink", "debug info":
            return try AdditionalCommands.workspace(command, state: &state)
        case "workspace status":
            return (try json(state), nil)
        case "media open", "media add", "media drop", "media filter", "media select", "media move":
            return try await changeMedia()
        case "media list":
            return (try await mediaList(), nil)
        case "media mark":
            let name = try command.choice(args[0], from: MediaMark.allCases.map(\.rawValue), label: "mark")
            let files = try state.scope(command["scope"] ?? "current")
            guard let mark = MediaMark(rawValue: name) else { throw CLIError.usage("Enter a supported mark.") }
            state.setMark(mark, files: files)
            return (["mark": name, "files": files], state)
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
                info["captured"] = metadata.captureDate.map(dateFormat.format)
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
        case "look import", "look remove", "look select", "look apply", "grade show",
             "grade input", "grade auto":
            return try await changeGrade()
        case "picture crop":
            return try await cropPicture()
        case "edit recipe":
            guard args.isEmpty || command["recipe-file"] == nil else {
                throw CLIError.usage("Use either an inline recipe or --recipe-file.")
            }
            guard let encoded = try args.first ?? BatchInput.jsonOption(command, name: "recipe") else {
                throw CLIError.usage("Provide a JSON recipe or --recipe-file.")
            }
            let recipe = try EditRecipe(encoded, groups: command["groups"], state: state)
            let files = try state.scope(command["scope"] ?? "current")
            var edits: [Decision] = []
            for file in files {
                let edit = try await recipe.apply(to: state.decision(file), state: state, file: file)
                state.decisions[file] = edit
                edits.append(edit)
            }
            return (["files": files, "edits": try json(edits)], state)
        case "edit copy-from":
            return try await copyEdits(dryRun: false)
        case "automation preview", "automation apply":
            return try await AutomationCommands.run(command, state: state, selectedFiles: manifestFiles,
                                                     preview: id == "automation preview")
        case "edit reset":
            let file = try state.item(command["file"])
            // As the app's Reset Edits: the inherited input, otherwise the camera tag or the file's default.
            var reset = AdditionalCommands.defaultDecision(file, state: state)
            reset.auto = AutoMode.off.rawValue
            state.decisions[file] = reset
            if file == state.current {
                state.transport.time = 0
                state.transport.playing = false
            }
            return (try json(reset), state)
        case "recipe save":
            let file = try state.item()
            let groups = try EditRecipe.groups(command["groups"], fallback: [.styles, .picture])
            var original = state.decision(file)
            original.inputLut = nil
            if !groups.contains(.styles) {
                original.look = nil
                original.styleLayers = nil
            }
            var grade = try original.grade(library: state.styleURLs)
            if let key = original.look, let style = grade.look, style.kind != .stock { grade.layerStyles[key] = style }
            let recipe = try PortableEditRecipe(name: args[0], grade: grade, groups: groups, autoFrame: command["auto-frame"] != nil)
            let output = URL(fileURLWithPath: WorkspaceState.path(args[1]))
            try Render.requireNewFile(output)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(recipe).write(to: output, options: .withoutOverwriting)
            return (["output": output.path, "recipe": try json(recipe)], nil)
        case "timeline list", "timeline split", "timeline speed", "timeline freeze", "timeline delete", "timeline reset":
            return try await editTimeline()
        case "audio show", "audio set", "audio preset", "audio waveform":
            return try await editAudio()
        case "audio profile", "audio match":
            return try await AudioMatchCommands.run(command, state: state)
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
                throw CLIError.usage("Choose auto, level, frame, or compose.")
            }
            let advice = try await GradeEngine().frameAdvice(for: URL(fileURLWithPath: file), grade: grade, mode: mode)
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
        case "auto bias update":
            return try await AutoBiasCommands.updateWithMetadata(command, state: state)
        case "grade analyze":
            let file = URL(fileURLWithPath: try state.item(command["file"]))
            return (try json(await GradeEngine().analyze(source: file, with: state.decision(file.path).grade(library: state.styleURLs))), nil)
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
        case "export frame":
            let source = try state.video()
            let cursor = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") } ?? state.transport.time
            let output = URL(fileURLWithPath: WorkspaceState.path(args[0]))
            try Render.requireNewFile(output)
            let render = Render()
            let grade = try state.decision(source.path).grade(library: state.styleURLs)
            let captured = try await render.engine.captureVideoFrame(from: source, at: cursor, with: grade)
            try Render.withNewOutput(output) { try render.engine.writeCapturedFrame(captured.image, to: output) }
            return (render.stillResult(captured.image, file: output.path, time: captured.time), nil)
        case "export preview":
            return (try await exportPreview(), nil)
        case "look preview", "look compare", "view render":
            return (try await renderFrame(), nil)
        case "view page", "view zoom", "view pan", "view status", "view fullscreen", "view gallery",
             "view selector", "view lanes", "view inspector", "view preview", "view overlay", "view layout-reset":
            return try changeView()
        case "view layout":
            return (try await previewLayout(), nil)
        case "transport status", "transport seek", "transport scrub", "transport step",
             "transport speed", "transport play", "transport pause":
            return try await transport()
        case "export plan", "export run", "export batch", "export queue", "automation run":
            return try await export()
        case "export cancel":
            return (try json(ExportQueue.cancel(args[0], state: &state)), state)
        case "export retry":
            return (try json(ExportQueue.retry(args[0], state: &state)), state)
        default:
            throw CLIError.pending(id.replacingOccurrences(of: " ", with: "."))
        }
    }

    private func copyEdits(dryRun: Bool) async throws -> (Any, WorkspaceState?) {
        let source = try state.item(args[0])
        let files = try state.scope(command["scope"] ?? "current")
        let groups = try EditRecipe.groups(command["groups"], fallback: PortableEditRecipe.defaultCopyGroups)
        let sourceIsVideo = GradeEngine.isVideo(URL(fileURLWithPath: source))
        let sourceGroups = sourceIsVideo ? groups : groups.subtracting([.audio])
        let recipe = sourceGroups.isEmpty ? nil :
            try EditRecipe(copyingEditsFrom: state.decision(source), groups: sourceGroups, state: state)
        var rows: [[String: Any]] = []
        var edits: [String: Decision] = [:]
        for file in files {
            try Task.checkCancellation()
            let isVideo = GradeEngine.isVideo(URL(fileURLWithPath: file))
            let applied = file == source ? [] : recipe?.applicableGroups(isVideo: isVideo) ?? []
            let skipped = groups.subtracting(applied)
            rows.append(["file": file, "applied": RecipeGroup.allCases.filter(applied.contains).map(\.rawValue),
                         "skipped": RecipeGroup.allCases.filter(skipped.contains).map(\.rawValue)])
            if !dryRun, let recipe, !applied.isEmpty {
                edits[file] = try await recipe.apply(to: state.decision(file), state: state, file: file, isVideo: isVideo)
            }
        }
        let output: [String: Any] = ["source": source, "dryRun": dryRun, "items": rows]
        guard !edits.isEmpty else { return (output, nil) }
        var update = state
        update.decisions.merge(edits) { _, edit in edit }
        return (output, update)
    }

    private func mediaInfo(_ file: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: file)
        return ["path": file, "name": url.lastPathComponent, "kind": GradeEngine.isVideo(url) ? "video" : "still",
                "selected": state.selected.contains(file), "dropped": state.dropped.contains(file),
                "missing": !FileManager.default.fileExists(atPath: file),
                "input": state.decision(file).input, "edited": state.decisions[file] != nil, "mark": state.mark(for: file).rawValue]
    }

    private func listing(_ filter: WorkspaceState.Filter? = nil) throws -> [String: Any] {
        try listing(files: state.filtered(using: filter))
    }

    private func listing(files: [String]) throws -> [String: Any] {
        ["folder": state.folder.map { $0 as Any } ?? NSNull(), "count": files.count,
         "current": state.current.map { $0 as Any } ?? NSNull(), "items": try files.map(mediaInfo)]
    }

    private func mediaList() async throws -> [String: Any] {
        let order: MediaGrouping.Sort
        if let value = command["sort"] {
            let name = try command.choice(value, from: MediaGrouping.Sort.allCases.map(\.rawValue), label: "sort")
            order = MediaGrouping.Sort(rawValue: name) ?? .name
        } else {
            order = MediaGrouping.Sort(rawValue: state.filter.sort) ?? .name
        }
        let groupChoice = try command["group"].map { value in
            try command.choice(value, from: ["day", "event", "place", "camera", "orientation"], label: "group")
        }
        let groupByPlace = groupChoice == "place"
        let grouping = groupChoice.flatMap(MediaGrouping.Mode.init(rawValue:))
        var filter = state.filter
        try filter.update(command, includeSort: false)
        let metadataFilter = try mediaListMetadataFilter()
        let savedNames = state.savedPlaceNames
        let searchByPlace = !filter.search.isEmpty && !savedNames.isEmpty
        if metadataFilter.isEmpty, grouping == nil, !groupByPlace, !searchByPlace, order == .name || order == .modified {
            filter.sort = order.rawValue
            return try listing(filter)
        }

        let searchQuery = filter.search
        if searchByPlace {
            filter.search = ""
        }
        filter.sort = "name"
        let files = state.filtered(using: filter).map { URL(fileURLWithPath: $0) }
        let metadata = try await MediaMetadataReader.readCatalog(files)
        let items = files.map { file in
            let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            return MediaGrouping.Item(url: file, modificationDate: modified, metadata: metadata[file])
        }.filter { item in
            guard metadataFilter.matches(item) else { return false }
            guard searchByPlace else { return true }
            if item.url.lastPathComponent.localizedCaseInsensitiveContains(searchQuery) { return true }
            return MediaPlaces.Coordinate(item.metadata)
                .flatMap { savedNames.nearestName(for: $0) }?
                .localizedCaseInsensitiveContains(searchQuery) == true
        }
        if groupByPlace {
            let placeGroups = MediaGrouping.placeGroups(items, sortedBy: order)
            var listing = try listing(files: placeGroups.flatMap { $0.items.map(\.url.path) })
            listing["groups"] = try placeGroups.map { group -> [String: Any] in
                let title = group.center.map {
                    savedNames.nearestName(for: $0) ?? MediaPlaces.coordinateFallback($0)
                } ?? MediaPlaces.noLocationTitle
                var entry: [String: Any] = [
                    "title": title,
                    "count": group.count,
                    "seconds": group.seconds,
                    "items": try group.items.map { try mediaInfo($0.url.path) },
                ]
                if let center = group.center {
                    entry["key"] = center.storageKey
                    entry["latitude"] = center.latitude
                    entry["longitude"] = center.longitude
                }
                return entry
            }
            return listing
        }
        if let grouping {
            let groups = MediaGrouping.group(items, by: grouping, sortedBy: order, fallbackTimeZone: .current)
            var listing = try listing(files: groups.flatMap { $0.items.map(\.url.path) })
            listing["groups"] = try groups.map { group -> [String: Any] in
                ["title": groupTitle(group.key), "count": group.count, "seconds": group.seconds,
                 "items": try group.items.map { try mediaInfo($0.url.path) }]
            }
            return listing
        }
        return try listing(files: MediaGrouping.sort(items, by: order).map(\.url.path))
    }

    private func mediaListMetadataFilter() throws -> MediaGrouping.Filter {
        let orientation = try command["orientation"].map { value in
            guard let orientation = MediaMetadata.Orientation(rawValue: value) else {
                throw CLIError.usage("orientation must be one of landscape, portrait, square.")
            }
            return orientation
        }
        let flag = try command["flag"].map { value in
            guard let flag = MediaMetadata.Flag(rawValue: value) else {
                throw CLIError.usage("Use too-short with --flag.")
            }
            return flag
        }
        func durationBound(_ option: String) throws -> Double? {
            guard let value = command[option] else { return nil }
            guard let seconds = Double(value) else {
                throw CLIError.usage("--\(option) must be a number of seconds.")
            }
            return seconds
        }

        let minimum = try durationBound("min-seconds")
        let maximum = try durationBound("max-seconds")
        do {
            return try MediaGrouping.Filter(orientation: orientation, minSeconds: minimum, maxSeconds: maximum,
                                            hasAudio: command["has-audio"] != nil, hdr: command["hdr"] != nil,
                                            hasLocation: command["has-location"] != nil, flag: flag)
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private func groupTitle(_ key: MediaGrouping.Group.Key) -> String {
        switch key {
        case .all: "All"
        case .undated: "Undated"
        case .day(let day): String(format: "%04d-%02d-%02d", day.year, day.month, day.day)
        case .event(let first): "From \(first.lastPathComponent)"
        case .camera(let make, let model):
            make == nil && model == nil ? "Unknown camera" : [make, model].compactMap { $0 }.joined(separator: " ")
        case .orientation(let value): value?.rawValue.capitalized ?? "Unknown orientation"
        }
    }

    private mutating func changeMedia() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "media open": try state.open(args[0], recursive: command["recursive"] != nil)
        case "media add", "media drop": try state.add(args, drop: id == "media drop")
        case "media filter": try state.filter.update(command)
        case "media select": try state.select(args.map { try state.item($0) }, extend: command["extend"] != nil)
        case "media move":
            let direction = try command.choice(args[0], from: ["previous", "next"], label: "direction")
            let files = state.filtered()
            guard !files.isEmpty else { throw CLIError.failed("E_MEDIA", "The filter contains no media.") }
            let current = state.current.flatMap { files.firstIndex(of: $0) }
            let index = current.map { min(files.count - 1, max(0, $0 + (direction == "next" ? 1 : -1))) } ?? 0
            state.select([files[index]], extend: command["extend"] != nil)
        default: break
        }
        // New media lists the input the app would open it with.
        if ["media open", "media add", "media drop"].contains(id) { await state.refreshCameraLogTags() }
        if id == "media open", let folder = state.folder, state.folderDefaults?[folder]?.enhance == true {
            let (_, updated) = try await runEnhance(state.files, steps: EnhanceStep.defaultSteps, unedited: true, dryRun: false)
            if let updated { state = updated }
        }
        return (try listing(), state)
    }

    private mutating func changeGrade() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "look import":
            let role = try command.choice(command["role"] ?? "creative", from: ["creative", "input"], label: "role")
            let gamut = try command["gamut"].map {
                try command.choice($0, from: InputProfile.allCases.filter(\.isLog).map(\.cliName), label: "gamut")
            }
            if role == "input", gamut == nil { throw CLIError.usage("Confirm the input gamut with --gamut.") }
            return (try json(state.importLooks(args, role: role, gamut: gamut)), state)
        case "look remove":
            let look = try state.look(args[0])
            state.looks.removeAll { $0.path == look.path }
            for file in state.decisions.keys {
                if state.decisions[file]?.look == look.path { state.decisions[file]?.look = nil }
                if state.decisions[file]?.inputLut == look.path { state.decisions[file]?.inputLut = nil }
                if var layers = state.decisions[file]?.styleLayers {
                    for index in layers.indices where layers[index].styleKey == look.path { layers[index].styleKey = nil }
                    state.decisions[file]?.styleLayers = layers
                }
            }
            return (["removed": look.path], state)
        case "look apply":
            let source = state.decision(try state.item())
            let targets = try state.scope(command["scope"] ?? "current")
            let include = command["include-input"] != nil
            let changes = targets.filter {
                let target = state.decision($0)
                return include && GradeEngine.isVideo(URL(fileURLWithPath: $0)) &&
                    (target.input != source.input || target.inputLut != source.inputLut ||
                        (target.rendering ?? "standard") != (source.rendering ?? "standard"))
            }
            let changedInputs = Set(changes)
            if command["dry-run"] != nil {
                return (["targets": targets, "inputChanges": changes], nil)
            }
            for file in targets {
                var target = state.decision(file)
                target.look = source.look
                target.strength = source.strength
                target.styleLayers = source.styleLayers
                target.auto = source.auto
                target.autoBias = source.autoBias
                if changedInputs.contains(file) {
                    target.input = source.input
                    target.inputLut = source.inputLut
                    target.rendering = source.rendering
                }
                state.decisions[file] = target
            }
            return (["targets": targets, "inputChanges": changes], state)
        default: break
        }
        let file = try state.item(command["file"])
        var grade = state.decision(file)
        switch id {
        case "grade show": return (try json(grade), nil)
        case "look select":
            grade.look = try state.creative(args[0])
            if let strength = command["strength"] { grade.strength = try parseStrength(strength) }
        case "grade input":
            let name = try command.choice(args[0], from: InputProfile.allCases.map(\.cliName), label: "input")
            let profile = InputProfile(cliName: name) ?? .display
            let source = URL(fileURLWithPath: file)
            guard profile.supported(for: source) == profile else {
                switch profile {
                case .cameraRaw: throw CLIError.usage("Camera RAW scene input requires a Sony RAW (.arw) still.")
                case .hlg, .pq: throw CLIError.usage("\(profile.cliName.uppercased()) input requires a video.")
                default: throw CLIError.usage("Log input requires a video.")
                }
            }
            if let lut = command["lut"] {
                if profile.hdrTransferOverride != nil || profile == .cameraRaw {
                    throw CLIError.usage("An input style applies to log input.")
                }
                let selected = try state.look(lut)
                guard selected.status != "unsupported", selected.role == "input", selected.gamut == name else {
                    throw CLIError.failed("E_LOOK", "Import the input style with the matching gamut first.")
                }
                grade.inputLut = selected.path
            } else { grade.inputLut = nil }
            if let rendering = command["rendering"] {
                guard profile.isSceneReferred else {
                    throw CLIError.usage("Rendering applies to log and camera RAW scene input.")
                }
                grade.rendering = try command.choice(rendering, from: LogRendering.allCases.map(\.rawValue), label: "rendering")
            }
            grade.input = profile.rawValue
        case "grade auto":
            let mode = try command.choice(args[0], from: ["off", "default", "auto", "color", "tone"], label: "Auto mode")
            try await AutoBiasCommands.changeModeWithMetadata(mode, file: file, decision: &grade)
        default: break
        }
        state.decisions[file] = grade
        return (try json(grade), state)
    }

    private mutating func cropPicture() async throws -> (Any, WorkspaceState?) {
        let file = try state.item()
        var decision = state.decision(file)
        if command["aspect"] == nil && command["rect"] == nil { return (try json(decision), nil) }
        let rawAspect = command["aspect"] ?? "free"
        let namedChoices = ["original", "free"] + FrameCrop.allCases.compactMap { $0.ratio == nil ? nil : $0.rawValue }
        let parsedCustom: Double?
        if namedChoices.contains(rawAspect) {
            parsedCustom = nil
        } else if let ratio = FrameCrop.parseRatio(rawAspect) {
            parsedCustom = ratio
        } else {
            _ = try command.choice(rawAspect, from: namedChoices, label: "aspect")
            parsedCustom = nil
        }
        if let rectString = command["rect"] {
            let values = rectString.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            let rect = values.count == 4 ? CGRect(x: values[0], y: values[1], width: values[2], height: values[3]) : .null
            guard rectString.split(separator: ",", omittingEmptySubsequences: false).count == 4, values.count == 4,
                  CropGeometry.isValid(rect) else {
                throw CLIError.usage("Crop rectangle needs X,Y,W,H within 0...1 and positive dimensions.")
            }
            if let geometry = decision.geometry, !geometry.isSpatialIdentity {
                let grade = try decision.grade(library: state.styleURLs)
                let size = try await Render().frame(file, at: nil, grade: grade).image.extent.size
                let framing = PictureFraming(source: CGRect(origin: .zero, size: size), geometry: geometry)
                if !framing.contains(rect), let side = framing.limitingSide(for: rect) {
                    throw CLIError.usage("Crop rectangle extends past the picture's \(side) edge.")
                }
            }
            decision.rectangle = values
        } else {
            decision.rectangle = nil
        }
        if let parsedCustom {
            decision.crop = FrameCrop.custom.rawValue
            decision.customCropRatio = parsedCustom
        } else {
            decision.crop = rawAspect
            decision.customCropRatio = nil
        }
        state.decisions[file] = decision
        return (try json(decision), state)
    }

    private mutating func nudgeCrop() async throws -> (Any, WorkspaceState?) {
        let file = try state.item()
        var decision = state.decision(file)
        let grade = try decision.grade(library: state.styleURLs)
        let image = try await Render().frame(file, at: nil, grade: grade).image
        let framing = grade.framing(in: image.extent)
        let canvasSize = framing.canvas.size
        let edge = try command.choice(args[0], from: ["whole", "left", "right", "top", "bottom"], label: "edge")
        let edges: [String: CropGeometry.Edges] = ["left": .left, "right": .right, "top": .top, "bottom": .bottom]
        let dx = try command.integer(command["dx"] ?? "0", in: -100_000...100_000, label: "dx")
        let dy = try command.integer(command["dy"] ?? "0", in: -100_000...100_000, label: "dy")
        let start = grade.normalizedCrop(in: framing)
        let proposed = CropGeometry.adjust(start, edges: edges[edge] ?? [],
            delta: CGSize(width: Double(dx) / canvasSize.width, height: Double(dy) / canvasSize.height),
            minimum: CGSize(width: 1 / canvasSize.width, height: 1 / canvasSize.height))
        let updated = framing.constrain(from: start, to: proposed)
        decision.rectangle = [updated.minX, updated.minY, updated.width, updated.height]
        state.decisions[file] = decision
        return (try json(decision), state)
    }

    private func enhance() async throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
        let dryRun = command["dry-run"] != nil
        let unedited = command["unedited"] != nil
        guard ["steps", "off", "on"].count(where: { command[$0] != nil }) <= 1 else {
            throw CLIError.usage("Choose one of --steps, --off or --on.")
        }
        func parseSteps(_ raw: String) throws -> [EnhanceStep] {
            try raw.components(separatedBy: ",").map { token in
                guard let step = EnhanceStep(rawValue: token.trimmingCharacters(in: .whitespaces)) else {
                    throw CLIError.usage("Choose Enhance steps from colour, frame and audio.")
                }
                return step
            }
        }
        if let preference = command["off"] ?? command["on"] {
            guard !unedited else { throw CLIError.usage("--unedited applies to an Enhance run.") }
            return try setEnhancePreferences(Set(parseSteps(preference)), for: files,
                                             disabled: command["off"] != nil, dryRun: dryRun)
        }
        let steps = try command["steps"].map(parseSteps) ?? EnhanceStep.defaultSteps
        return try await runEnhance(files, steps: steps, unedited: unedited, dryRun: dryRun)
    }

    private func runEnhance(_ files: [String], steps: [EnhanceStep], unedited: Bool, dryRun: Bool)
        async throws -> (Any, WorkspaceState?) {
        let analyzers = Enhance.Analyzers.live(engine: GradeEngine())
        var rows: [[String: Any]] = []
        var revisions: [URL: UnifyFileFingerprint] = [:]
        for file in files {
            let source = URL(fileURLWithPath: file)
            guard (GradeEngine.isVideo(source) || GradeEngine.isStill(source)),
                  let revision = UnifyFileFingerprint.resolved(source) else {
                throw CLIError.failed("E_MEDIA", "Could not read \(source.lastPathComponent) as media.")
            }
            revisions[source] = revision
        }
        await CameraTagIngest.prepare(files, state: state)
        var next = state
        var changed = false
        for file in files {
            let source = URL(fileURLWithPath: file)
            guard let revision = revisions[source] else { continue }
            var record = state.enhanceRecord(for: file)
            let requested = unedited ? record.stepsNotAttempted(steps, revision: revision) : steps
            if unedited, state.decisions[file] != nil || requested.isEmpty { continue }
            let original = state.decision(file)
            let grade = try original.grade(library: state.styleURLs)
            let options = Enhance.Options(steps: requested, declined: record.declined)
            let result = try await Enhance.run(grade, source: source, options: options, analyzers: analyzers)
            if unedited {
                record.markAttempted(result.outcomes.map(\.step), revision: revision)
                next.setEnhanceRecord(record, for: file)
                changed = true
            }
            var decision = original
            for outcome in result.outcomes where outcome.state == .applied {
                switch outcome.step {
                case .colour:
                    decision.auto = result.after.autoMode.rawValue
                case .frame:
                    decision.crop = result.after.crop == .original ? "free" : result.after.crop.rawValue
                    decision.rectangle = result.after.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
                    decision.geometry = result.after.geometry.isIdentity ? nil : result.after.geometry
                case .audio:
                    decision.audio = result.after.audio
                }
                changed = true
                next.decisions[file] = decision
            }
            let reports: [[String: Any]] = result.outcomes.map {
                ["step": $0.step.rawValue, "state": $0.state.rawValue, "summary": $0.summary, "changed": $0.changed]
            }
            rows.append(["file": file, "steps": reports, "decision": try json(decision)])
        }
        try Task.checkCancellation()
        for (source, revision) in revisions where UnifyFileFingerprint.resolved(source) != revision {
            throw CLIError.failed("E_MEDIA", "\(source.lastPathComponent) changed during Enhance.")
        }
        var output: [String: Any] = ["files": files, "dryRun": dryRun, "results": rows]
        if unedited { output["skipped"] = files.count - rows.count }
        return (output, changed && !dryRun ? next : nil)
    }

    private func setEnhancePreferences(_ steps: Set<EnhanceStep>, for files: [String], disabled: Bool,
                                       dryRun: Bool) throws -> (Any, WorkspaceState?) {
        var next = state
        var rows: [[String: Any]] = []
        var changed = false
        for file in files {
            let original = state.enhanceRecord(for: file)
            var record = original
            record.setDeclined(steps, to: disabled)
            var decision = state.decision(file)
            if record != original {
                next.setEnhanceRecord(record, for: file)
                changed = true
            }
            if steps.contains(.colour) {
                let mode = disabled ? AutoMode.off : .auto
                if decision.auto != mode.rawValue {
                    decision.auto = mode.rawValue
                    next.decisions[file] = decision
                    changed = true
                }
            }
            var declined = record.declined
            if decision.auto == AutoMode.off.rawValue { declined.insert(.colour) }
            rows.append(["file": file, "declined": EnhanceStep.allCases.filter(declined.contains).map(\.rawValue)])
        }
        return (["files": files, "dryRun": dryRun, "results": rows], changed && !dryRun ? next : nil)
    }

    /// Sets Style Controls from each file's own pixels, as the Auto button in Styles does. Controls outside
    /// `--controls`, and controls the method does not estimate, keep their values.
    private mutating func autoStyleControls() async throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let method: StyleAutoMethod
        if let name = command["method"] {
            guard let chosen = StyleAutoMethod(rawValue: name) else {
                throw CLIError.usage("Method must be " + StyleAutoMethod.allCases.map(\.rawValue).joined(separator: ", ") + ".")
            }
            method = chosen
        } else {
            method = .standard
        }
        let controls: Set<StyleAutoControl>
        do { controls = try command["controls"].map(StyleAutoControl.parse) ?? StyleAutoControl.all }
        catch { throw CLIError.usage(error.localizedDescription) }
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let files: [String]
        if let file = command["file"] { files = [try state.item(file)] }
        else { files = try state.scope(command["scope"] ?? "current") }
        var results: [[String: Any]] = []
        for file in files {
            var decision = state.decision(file)
            let grade = try decision.grade(library: state.styleURLs)
            let source = URL(fileURLWithPath: file)
            let editedTime = GradeEngine.isVideo(source) ? (time ?? (file == state.current ? state.transport.time : nil)) : nil
            let estimate = try await GradeEngine().estimateStyleControls(source: source, grade: grade, method: method,
                                                                         editedTime: editedTime)
            let picture = estimate.applying(to: grade.picture, controls: controls)
            decision.picture = picture == PictureAdjustments() && decision.picture == nil ? nil : picture
            state.decisions[file] = decision
            results.append(["file": file, "picture": try json(picture), "estimate": try json(estimate),
                            "applied": StyleAutoControl.allCases.filter {
                                controls.contains($0) && estimate.controls.contains($0)
                            }.map(\.rawValue)])
        }
        return (["method": method.rawValue, "files": files, "results": results],
                command["dry-run"] == nil ? state : nil)
    }

    private mutating func editGeometry() async throws -> (Any, WorkspaceState?) {
        if id == "picture geometry" {
            let mode = try command.choice(args.first ?? "show", from: ["show", "reset"], label: "geometry action")
            if mode == "show" {
                let file = try state.item(command["file"])
                let decision = state.decision(file)
                return (try json(decision.geometry ?? PictureGeometry()), nil)
            }
            let files = try state.scope(command["scope"] ?? "current")
            var results: [String: PictureGeometry] = [:]
            for file in files {
                var decision = state.decision(file)
                decision.geometry = nil
                decision.rectangle = nil
                state.decisions[file] = decision
                results[file] = PictureGeometry()
            }
            return (["files": files, "geometry": try json(results)], state)
        }
        if id == "picture variant" {
            let action = try command.choice(args[0], from: ["save", "select", "delete", "list"], label: "variant action")
            let file = try state.item()
            var decision = state.decision(file)
            if action == "list" {
                return (["variants": decision.cropVariants ?? [:]], nil)
            }
            let key: String
            if let specified = args.dropFirst().first {
                key = specified
            } else if decision.crop == FrameCrop.custom.rawValue, let ratio = decision.customCropRatio {
                key = FrameCrop.formatRatio(ratio)
            } else {
                key = decision.crop
            }
            switch action {
            case "save":
                guard key != "original", key != "Original", key != "free" else {
                    throw CLIError.usage("Choose a specific aspect ratio before saving a crop variant.")
                }
                let grade = try decision.grade(library: state.styleURLs)
                let size = try await Render().frame(file, at: nil, grade: grade).image.extent.size
                let rect = grade.normalizedCrop(for: size)
                var variants = decision.cropVariants ?? [:]
                variants[key] = [rect.minX, rect.minY, rect.width, rect.height]
                decision.cropVariants = variants
            case "select":
                guard let rect = decision.cropVariants?[key], rect.count == 4 else {
                    throw CLIError.usage("No saved crop variant for \(key).")
                }
                if let preset = FrameCrop(rawValue: key) {
                    decision.crop = preset.rawValue
                    decision.customCropRatio = nil
                } else if let ratio = FrameCrop.parseRatio(key) {
                    decision.crop = FrameCrop.custom.rawValue
                    decision.customCropRatio = ratio
                }
                decision.rectangle = rect
            case "delete":
                decision.cropVariants?.removeValue(forKey: key)
                if decision.cropVariants?.isEmpty == true { decision.cropVariants = nil }
            default: break
            }
            state.decisions[file] = decision
            return (try json(decision), state)
        }

        let files = try state.scope(command["scope"] ?? "current")
        var updated: [String: Decision] = [:]
        for file in files {
            var decision = state.decision(file)
            var grade = try decision.grade(library: state.styleURLs)
            let size = try await Render().frame(file, at: nil, grade: grade).image.extent.size
            let previous = grade.framing(in: CGRect(origin: .zero, size: size))
            switch id {
            case "picture rotate":
                let direction = try command.choice(args[0], from: ["left", "right", "90", "180", "270"], label: "rotation")
                switch direction {
                case "left", "270": grade.turnPicture(clockwise: false, sourceSize: size)
                case "right", "90": grade.turnPicture(clockwise: true, sourceSize: size)
                case "180":
                    grade.turnPicture(clockwise: true, sourceSize: size)
                    grade.turnPicture(clockwise: true, sourceSize: size)
                default: break
                }
            case "picture flip":
                let axis = try command.choice(args[0], from: ["horizontal", "vertical"], label: "flip axis")
                grade.flipPicture(horizontal: axis == "horizontal")
            case "picture straighten":
                let degrees = try command.number(args[0], in: PictureGeometry.straightenRange, label: "straighten degrees")
                grade.geometry.straighten = degrees
                refitCrop(&grade, size: size, from: previous)
            case "picture perspective":
                guard command["vertical"] != nil || command["horizontal"] != nil || command["focal"] != nil else {
                    throw CLIError.usage("Provide --vertical, --horizontal, or --focal.")
                }
                if let v = command["vertical"] {
                    grade.geometry.vertical = try command.number(v, in: PictureGeometry.perspectiveRange, label: "vertical perspective")
                }
                if let h = command["horizontal"] {
                    grade.geometry.horizontal = try command.number(h, in: PictureGeometry.perspectiveRange, label: "horizontal perspective")
                }
                if let f = command["focal"] {
                    grade.geometry.focalLength35 = try command.number(f, in: PictureGeometry.focalLengthRange, label: "focal length")
                } else if grade.geometry.hasPerspective, grade.geometry.focalLength35 == nil {
                    // The app takes the lens from the photo's metadata the first time perspective is used.
                    grade.geometry.focalLength35 = PictureMetadata.focalLength35(for: URL(fileURLWithPath: file))
                }
                refitCrop(&grade, size: size, from: previous)
            case "picture stretch":
                let factor = try command.number(args[0], in: PictureGeometry.stretchRange, label: "stretch factor")
                grade.geometry.stretch = factor
                refitCrop(&grade, size: size, from: previous)
            case "picture distortion":
                let amount = try command.number(args[0], in: PictureGeometry.distortionRange, label: "distortion")
                grade.geometry.distortion = amount
                refitCrop(&grade, size: size, from: previous)
            case "picture lens":
                guard command["vignetting"] != nil || command["fringing"] != nil || command["raw"] != nil else {
                    throw CLIError.usage("Provide --vignetting, --fringing, or --raw.")
                }
                if let v = command["vignetting"] {
                    grade.geometry.removeVignetting = try command.choice(v, from: ["on", "off"], label: "vignetting") == "on"
                }
                if let f = command["fringing"] {
                    grade.geometry.removeFringing = try command.choice(f, from: ["on", "off"], label: "fringing") == "on"
                }
                if let r = command["raw"] {
                    grade.geometry.rawLensCorrection = try command.choice(r, from: ["on", "off"], label: "raw") == "on"
                }
            case "picture swap-orientation":
                grade.swapCropOrientation(sourceSize: size)
            default: break
            }
            grade.geometry = grade.geometry.normalized
            decision.geometry = grade.geometry.isIdentity ? nil : grade.geometry
            decision.crop = grade.crop == .original
                ? (grade.cropRectangle == nil ? "original" : "free") : grade.crop.rawValue
            decision.customCropRatio = grade.customCropRatio
            decision.rectangle = grade.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
            // Turns and flips carry the saved crops with the picture.
            decision.cropVariants = grade.cropVariants.isEmpty ? nil
                : grade.cropVariants.mapValues { [$0.minX, $0.minY, $0.width, $0.height] }
            state.decisions[file] = decision
            updated[file] = decision
        }
        if files.count == 1, let only = files.first, let item = updated[only] {
            return (try json(item), state)
        }
        return (["files": files, "edits": try json(updated)], state)
    }

    /// Keeps the crop on the same part of the picture when the geometry under it changes.
    private func refitCrop(_ grade: inout Grade, size: CGSize, from previous: PictureFraming) {
        let framing = grade.framing(in: CGRect(origin: .zero, size: size))
        if let existing = grade.cropRectangle {
            grade.cropRectangle = framing.carry(existing, from: previous, keepingAspect: grade.effectiveCropRatio != nil)
        } else if !framing.isRectilinear {
            grade.cropRectangle = framing.largest(aspect: grade.effectiveCropRatio ?? framing.baseAspect)
        }
    }

    private func parseStrength(_ value: String) throws -> Double {
        try command.number(value, in: 0...1, label: "strength")
    }

    private func renderFrame() async throws -> [String: Any] {
        let file = try state.item()
        let render = Render()
        var grade = try state.decision(file).grade(library: state.styleURLs)
        let output: String
        if id == "look preview" {
            var decision = state.decision(file)
            decision.look = try state.creative(args[0])
            grade = try decision.grade(library: state.styleURLs)
            if let strength = command["strength"] { grade.strength = try parseStrength(strength) }
            output = WorkspaceState.path(args[1])
        } else if id == "look compare" {
            _ = try command.choice(args[0], from: ["creative", "normalized"], label: "compare mode")
            grade.look = nil
            grade.styleLayers = []
            if args[0] == "normalized" { grade.autoMode = .off; grade.autoAdjustment = nil }
            output = WorkspaceState.path(args[1])
        } else {
            output = WorkspaceState.path(args[0])
        }
        let time = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
            ?? (GradeEngine.isVideo(URL(fileURLWithPath: file)) ? state.transport.time : nil)
        grade = try await render.prepare(grade, source: file)
        let frame = try await render.frame(file, at: time, grade: grade)
        var image = render.graded(frame, with: grade)
        if id == "view render" {
            let w = try command.integer(command["width"] ?? "960", in: 1...4096, label: "width")
            let h = try command.integer(command["height"] ?? "540", in: 1...4096, label: "height")
            let zoom = state.view.zoomMode == "actual" ? min(8, max(image.extent.width / Double(w), image.extent.height / Double(h))) : state.view.zoom
            // `--width` and `--height` are the canvas. The picture sits where the app's viewer would put it for this
            // layout (`pictureAnchor` in `view layout`).
            image = render.engine.viewport(image, size: CGSize(width: w, height: h), zoom: zoom,
                                           pan: CGSize(width: state.view.pan[0], height: state.view.pan[1]),
                                           anchor: columnFacts.pictureAnchor)
        } else if let value = command["long-edge"] {
            let edge = try command.integer(value, in: 1...4096, label: "long edge")
            let scale = min(1, Double(edge) / max(image.extent.width, image.extent.height))
            image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .cropped(to: CGRect(x: 0, y: 0, width: floor(image.extent.width * scale),
                                    height: floor(image.extent.height * scale)))
        }
        try render.write(image, to: output)
        return render.stillResult(image, file: output, time: frame.time)
    }

    private mutating func changeView() throws -> (Any, WorkspaceState?) {
        switch id {
        case "view status": return (try json(state.view), nil)
        case "view page":
            let page = WorkspaceState.ViewState.page(named: args[0])
            state.view.navigate(to: try command.choice(page, from: WorkspaceState.ViewState.pages, label: "page"))
        case "view fullscreen":
            let choice = try command.choice(args[0], from: ["on", "off", "toggle"], label: "full screen")
            let show = choice == "on" || (choice == "toggle" && state.view.previewMode != .fullscreen)
            if show, state.current == nil { throw CLIError.usage("Select media before opening full-screen preview.") }
            state.view.setFullscreen(show)
            return (["previewMode": (state.view.previewMode ?? .editor).rawValue, "page": state.view.page], state)
        case "view gallery":
            // An alias for `view selector strip|rows`.
            let mode = try command.choice(args[0], from: PreviewGallery.allCases.map(\.rawValue), label: "media gallery")
            let gallery = PreviewGallery(rawValue: mode) ?? .filmstrip
            state.view.updateLayout { $0.selector = SelectorSize(gallery: gallery) }
        case "view selector":
            let size = try command.choice(args[0], from: SelectorSize.allCases.map(\.rawValue), label: "selector size")
            let range = LayoutPreferences.gridFractionRange
            let fraction = try command["fraction"].map { try command.number($0, in: range, label: "grid fraction") }
            state.view.updateLayout { preferences in
                preferences.selector = SelectorSize(rawValue: size) ?? .strip
                if let fraction { preferences.gridFraction = fraction }
            }
        case "view lanes", "view inspector":
            let lanes = id == "view lanes"
            let choice = try command.choice(args[0], from: ["on", "off", "toggle"], label: lanes ? "lanes" : "inspector")
            state.view.updateLayout { preferences in
                let current = lanes ? preferences.lanes : preferences.inspector
                let show = choice == "on" || (choice == "toggle" && !current)
                if lanes { preferences.lanes = show } else { preferences.inspector = show }
            }
        case "view preview":
            let mode = try command.choice(args[0], from: PreviewArrangement.allCases.map(\.rawValue), label: "preview arrangement")
            let choices = LayoutPreferences.multiPerPageChoices.map(String.init)
            let perPage = try command["per-page"].map { Int(try command.choice($0, from: choices, label: "cells per page"))! }
            let page = try command["page"].map { try command.integer($0, in: 1...10_000, label: "page") }
            let previous = state.view.layoutPreferences.multiPerPage
            state.view.updateLayout { preferences in
                preferences.arrangement = PreviewArrangement(rawValue: mode) ?? .single
                if let perPage { preferences.multiPerPage = perPage }
            }
            if let page {
                state.view.multiPage = page
            } else if let perPage, perPage != previous {
                state.view.multiPage = nil
            }
        case "view overlay":
            // Only Info is an overlay. The preview's controls sit in a row below the preview and do not move, so the
            // retired `controls` name is a usage error like any other unknown overlay.
            let name = try command.choice(args[0], from: PreviewOverlay.allCases.map(\.rawValue), label: "overlay")
            let overlay = PreviewOverlay(rawValue: name) ?? .info
            let anchor = try command["anchor"].map {
                OverlayAnchor(rawValue: try command.choice($0, from: OverlayAnchor.allCases.map(\.rawValue), label: "anchor"))!
            }
            let hidden = try command["hidden"].map { try command.choice($0, from: ["on", "off"], label: "hidden") == "on" }
            state.view.updateLayout { preferences in
                var placement = preferences.placement(for: overlay)
                if let anchor { placement.anchor = anchor }
                if let hidden { placement.hidden = hidden }
                preferences.setPlacement(placement, for: overlay)
            }
        case "view layout-reset":
            state.view.resetLayout()
        case "view zoom":
            switch args[0] {
            case "fit", "actual", "toggle":
                state.view.zoomMode = args[0] == "toggle" ? (state.view.zoomMode == "actual" ? "fit" : "actual") : args[0]
                state.view.zoom = 1
                state.view.pan = [0, 0]
            default:
                state.view.zoom = try command.number(args[0], in: 1...8, label: "zoom")
                state.view.zoomMode = "factor"
            }
        case "view pan":
            state.view.pan = try args.map { try command.number($0, in: -20_000...20_000, label: "pan") }
        default: break
        }
        return (try json(state.view), state)
    }

    /// What the app's left-hand column is laid out from, read from the workspace state. `view layout` measures the
    /// column from these, and `view render` places the picture by the same rule (`PreviewLayout.pictureAnchor`).
    private struct ColumnFacts {
        let mode: PreviewMode
        let surface: WorkspaceSurface
        let source: URL?
        let transport: TrayTransport
        let preferences: LayoutPreferences
        /// The selector depends on the library, not the tab's filters, so it keeps its place on every tab.
        let hasFilmstrip: Bool

        var pictureAnchor: PictureAnchor {
            PreviewLayout.pictureAnchor(preferences: preferences, transport: transport, mode: mode,
                                        hasFilmstrip: hasFilmstrip)
        }
    }

    private var columnFacts: ColumnFacts {
        let surface = WorkspaceSurface(page: state.view.page) ?? .page
        let source = state.current.map { URL(fileURLWithPath: $0) }
        return ColumnFacts(mode: state.view.previewMode ?? .editor, surface: surface, source: source,
                           transport: surface.transport(video: source.map(GradeEngine.isVideo) ?? false),
                           preferences: state.view.layoutPreferences, hasFilmstrip: !state.files.isEmpty)
    }

    private func previewLayout() async throws -> [String: Any] {
        let width = try command.number(command["width"] ?? "800", in: 1...32_768, label: "width")
        let height = try command.number(command["height"] ?? "600", in: 1...32_768, label: "height")
        let facts = columnFacts
        let mode = facts.mode
        let surface = facts.surface
        let source = facts.source
        let transport = facts.transport
        let photoStyles = state.view.page == "media" && (source.map(GradeEngine.isStill) ?? false)
        // Every tab shares one left-hand column: its content above one tray. The selector depends on the library,
        // not the tab's filters, so it keeps its place on every tab. Only the Media tab adds the still style shelf.
        let filmstrip = facts.hasFilmstrip
        let preferences = facts.preferences
        let gallery = state.view.gallery
        let hasMoments = state.current.map { state.moments(for: $0).moments.contains { $0.state != .dismissed } } ?? false
        let preview = PreviewLayout(in: CGSize(width: width, height: height), preferences: preferences,
                                    transport: transport, mode: mode, hasFilmstrip: filmstrip,
                                    hasPhotoStyles: photoStyles, hasMoments: hasMoments,
                                    previewControls: surface.showsStage)
        var layout: [String: Any] = [
            "page": state.view.page, "surface": surface.rawValue, "previewMode": mode.rawValue,
            "showsInspector": mode.showsEditorChrome && preferences.inspector,
            "showsRail": mode.showsEditorChrome, "showsFilmstrip": preview.showsSelector,
            "showsTransport": transport != .none, "trayTransport": transport.rawValue,
            "traySelector": TraySelectorRole(page: state.view.page).rawValue,
            "showsStyleCarousel": preview.styleCarouselHeight > 0,
            "previewGallery": gallery.rawValue,
            // `canvasHeight` is the primary content above the tray: the preview canvas on editing tabs, Batch (its
            // filter bar sits inside it), Settings and Help, the Unify preview and storyboard, or the tab's page
            // (AI Generation, Workflows).
            "canvasHeight": preview.canvasHeight, "filmstripHeight": preview.filmstripHeight,
            "styleCarouselHeight": preview.styleCarouselHeight,
            "trayTop": preview.trayTop, "trayHeight": preview.trayHeight,
            // The preview's controls (Single | Multi, Enhance, Clean Up, Expand Preview and Full Screen) sit below
            // the canvas on the tabs that show it: in a clip's transport row, or in a row of their own for a still
            // or no media. `previewControlsHeight` is that own row's height, and 0 when the transport row holds them.
            "showsPreviewControls": preview.showsPreviewControls, "previewControlsHeight": preview.controlsRowHeight,
            // Where a fitted picture shorter than the canvas sits: `bottom` (on the transport or controls row) while
            // the tray shows the lanes or the selector, `center` otherwise and in full screen. `view render` uses it.
            "pictureAnchor": preview.pictureAnchor.rawValue,
        ]
        if let top = preview.previewControlsTop { layout["previewControlsTop"] = top }
        layout["selector"] = preferences.selector.rawValue
        if preferences.selector == .grid { layout["gridFraction"] = preferences.gridFraction }
        layout["lanes"] = preferences.lanes
        layout["previewArrangement"] = preferences.arrangement.rawValue
        layout["multiPerPage"] = preferences.multiPerPage
        layout["overlays"] = Dictionary(uniqueKeysWithValues: PreviewOverlay.allCases.map { overlay in
            let placement = preferences.placement(for: overlay)
            return (overlay.rawValue, ["anchor": placement.anchor.rawValue, "hidden": placement.hidden] as [String: Any])
        })
        if preview.filmstripHeight > 0 { layout["mediaSelectorTop"] = preview.mediaSelectorTop }
        // Hidden regions take no room and come back from the status line (Show Media, Show Timeline), which stays
        // on screen while either is hidden.
        layout["selectorCollapsed"] = preview.selectorCollapsed
        layout["lanesCollapsed"] = preview.lanesCollapsed
        if preview.showsSelector {
            if let rows = preferences.selector.rowCount {
                layout["galleryRows"] = rows
            }
            layout["galleryThumbnailScale"] = preferences.selector.thumbnailScale
        }
        if let shown = state.multiPreview(in: CGSize(width: width, height: preview.canvasHeight)) {
            let (multi, files) = shown
            layout["multiColumns"] = multi.columns
            layout["multiRows"] = multi.rows
            layout["multiCells"] = multi.cells.map { [$0.minX, $0.minY, $0.width, $0.height] }
            layout["multiPage"] = multi.page + 1
            layout["multiPages"] = multi.pageCount
            layout["multiFiles"] = files
        }
        if preview.styleCarouselHeight > 0 { layout["styleCarouselTop"] = preview.styleCarouselTop }
        if transport != .none { layout["transportTop"] = preview.transportTop }
        if transport == .clip, let lanesTop = preview.lanesTop {
            if preview.momentsLaneHeight > 0 {
                layout["momentsLaneTop"] = lanesTop
                layout["momentsLaneHeight"] = preview.momentsLaneHeight
            }
            layout["timelineTop"] = lanesTop + preview.momentsLaneHeight
            layout["audioLaneTop"] = lanesTop + preview.momentsLaneHeight + PreviewLayout.videoLaneHeight
        }
        return layout
    }

    private mutating func editAudio() async throws -> (Any, WorkspaceState?) {
        if id == "audio set" || id == "audio preset" {
            let files = try state.scope(command["scope"] ?? "current")
            guard files.allSatisfy({ GradeEngine.isVideo(URL(fileURLWithPath: $0)) }) else {
                throw CLIError.usage("Audio settings require video assets.")
            }
            let update: (AudioEdits) throws -> AudioEdits
            if id == "audio preset" {
                guard let preset = AudioEQPreset(rawValue: args[0].lowercased()) else {
                    throw CLIError.usage("Choose an EQ preset from audio presets.")
                }
                guard let channel = AudioEdits.EQChannel(rawValue: command["channel"] ?? "both") else {
                    throw CLIError.usage("Use both, left, or right for audio channels.")
                }
                update = { audio in
                    var edited = audio
                    preset.apply(to: &edited, channel: channel)
                    return edited
                }
            } else {
                guard let updates = try? JSONSerialization.jsonObject(with: Data(args[0].utf8), options: [.fragmentsAllowed]) else {
                    throw CLIError.usage("Provide an audio settings JSON object or null to reset.")
                }
                update = { try EditRecipe.updatingAudio($0, with: updates) }
            }
            var applied: [String: AudioEdits] = [:]
            for file in files {
                var decision = state.decision(file)
                let edits = try update(decision.audio ?? AudioEdits())
                decision.audio = edits
                state.decisions[file] = decision
                applied[file] = edits
            }
            return (["files": files, "audio": try json(applied)], state)
        }
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(source) else { throw CLIError.usage("Choose a video.") }
        let decision = state.decision(file)
        if id == "audio show" { return (try json(decision.audio ?? AudioEdits()), nil) }
        let bins = try command.integer(command["bins"] ?? "256", in: 1...2_048, label: "waveform bins")
        let waveform = try await AudioEditing.waveform(from: source, timeline: decision.timeline ?? TimelineEdits(), bins: bins)
        return (["channelCount": waveform?.channelCount ?? 0, "left": waveform?.left ?? [],
                 "right": waveform?.right ?? []], nil)
    }

    private mutating func editTimeline() async throws -> (Any, WorkspaceState?) {
        let video = try state.video()
        if ["timeline speed", "timeline freeze"].contains(id), MediaFormats.isMatroska(video) {
            throw CLIError.usage("Timeline speed and freeze edits do not support MKV input.")
        }
        let frames = try await VideoFrameTimeline.load(from: video)
        let sourceTime = await frames.durationTime
        let sourceDuration = sourceTime.seconds
        var decision = state.decision(video.path)
        var timeline = decision.timeline ?? TimelineEdits()
        let previous = timeline
        let before = if timeline.hasRetimeEdits {
            try await frames.retimedSegments(for: timeline)
        } else {
            timeline.segments(sourceDuration: sourceTime)
        }
        let previousDuration = before.last?.end ?? 0
        var newSection: UUID?
        var freeze: UUID?
        switch id {
        case "timeline split":
            let time = try command.number(args[0], in: 0...previousDuration, label: "time")
            guard let split = try await timeline.split(at: time, using: frames) else {
                throw CLIError.usage("Split inside a playable section.")
            }
            newSection = split.id
        case "timeline speed":
            let section = UUID(uuidString: args[0])
                ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
            guard let section, let rate = Self.timelineRate(args[1]),
                  timeline.setSpeed(segmentID: section, rate: rate, sourceDuration: sourceTime) else {
                throw CLIError.usage("Choose a clip ID or index and a decimal or fraction rate from 0.1× to 16×.")
            }
        case "timeline freeze":
            let time = try command.number(args[0], in: 0...previousDuration, label: "time")
            let seconds = try command.number(command["duration"] ?? "2", in: 0.001...86_400, label: "hold duration")
            freeze = try await timeline.insertFreezeFrame(
                atEditedTime: TimelineEdits.roundedTime(time, scale: 1_000_000_000),
                duration: TimelineEdits.roundedTime(seconds), sourceDuration: sourceTime, using: frames
            )
            guard freeze != nil else { throw CLIError.usage("Choose a playable frame without an existing hold.") }
        case "timeline delete":
            guard let segment = UUID(uuidString: args[0]) else { throw CLIError.usage("Use the section ID from timeline list.") }
            if !timeline.removeFreezeFrame(segmentID: segment) {
                timeline.rippleDelete = command["keep-gap"] == nil
                guard timeline.delete(segmentID: segment, sourceDuration: sourceDuration) else {
                    throw CLIError.usage("The section cannot be deleted. Keep at least one playable section.")
                }
            }
        case "timeline reset": timeline.reset()
        default: break
        }
        let resolved = if timeline == previous {
            before
        } else if timeline.hasRetimeEdits {
            try await frames.retimedSegments(for: timeline)
        } else {
            timeline.segments(sourceDuration: sourceTime)
        }
        if let freeze, !resolved.contains(where: { $0.id == freeze }) {
            throw CLIError.usage("The hold could not be placed on an original video sample.")
        }
        let duration = resolved.last?.end ?? 0
        let segments: [[String: Any]] = resolved.map { segment in
            let kind = segment.isGap ? "gap" : segment.isFreeze ? "freeze" : "clip"
            let rate = segment.isGap || segment.isFreeze ? 0 : segment.rationalRate?.value ?? 1
            return ["id": segment.id.uuidString, "kind": kind, "rate": rate,
                    "start": segment.start, "end": segment.end,
                    "sourceStart": segment.sourceStart, "sourceEnd": segment.sourceEnd, "isGap": segment.isGap]
        }
        var result: [String: Any] = ["duration": duration, "sourceDuration": sourceDuration,
                                     "sourceFps": await frames.fps, "segments": segments]
        if let newSection { result["splitID"] = newSection.uuidString }
        if let freeze { result["freezeID"] = freeze.uuidString }
        guard id != "timeline list", timeline != previous else { return (result, nil) }
        decision.timeline = timeline
        state.decisions[video.path] = decision
        state.transport.time = min(state.transport.time, duration)
        return (result, state)
    }

    private static func timelineRate(_ text: String) -> RationalRate? {
        let fraction = text.split(separator: "/", omittingEmptySubsequences: false)
        if fraction.count == 2, let numerator = Int32(fraction[0]), let denominator = Int32(fraction[1]) {
            return RationalRate(numerator: numerator, denominator: denominator)
        }
        let decimal = text.split(separator: ".", omittingEmptySubsequences: false)
        guard decimal.count == 1 || decimal.count == 2 else { return nil }
        var digits = decimal.count == 2 ? String(decimal[1]) : ""
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        while digits.last == "0" { digits.removeLast() }
        guard digits.count <= 9,
              let numerator = Int64(decimal[0] + digits) else { return nil }
        let denominator = (0..<digits.count).reduce(Int64(1)) { value, _ in value * 10 }
        guard numerator > 0 else { return nil }
        var a = numerator
        var b = denominator
        while b != 0 { (a, b) = (b, a % b) }
        guard let reducedNumerator = Int32(exactly: numerator / a),
              let reducedDenominator = Int32(exactly: denominator / a) else { return nil }
        return RationalRate(numerator: reducedNumerator, denominator: reducedDenominator)
    }

    private mutating func transport() async throws -> (Any, WorkspaceState?) {
        switch id {
        case "transport status":
            var result = try json(state.transport) as! [String: Any]
            if let selected = state.current, GradeEngine.isVideo(URL(fileURLWithPath: selected)) {
                let url = URL(fileURLWithPath: selected)
                let edits = state.decision(selected).timeline ?? TimelineEdits()
                if edits.hasRetimeEdits {
                    let frames = try await VideoFrameTimeline.load(from: url)
                    result["duration"] = try await frames.retimedSegments(for: edits).last?.end
                    result["fps"] = await frames.fps
                } else {
                    let info = try await GradeEngine.videoInfo(url)
                    result["duration"] = edits.duration(sourceDuration: info.duration)
                    result["fps"] = info.fps
                }
            }
            return (result, nil)
        case "transport speed":
            _ = try state.video()
            let speed = try command.number(args[0], in: -8...8, label: "speed")
            guard (PlaybackRates.forward + [4, 8]).contains(abs(speed)) else {
                throw CLIError.usage("Use 0.1, 0.33, 1, 1.5, 2, or 3 for forward playback. Reverse and 4×/8× are planned.")
            }
            state.transport.speed = speed
        case "transport pause":
            state.transport.playing = false
        case "transport play":
            let video = try state.video()
            let seconds = try command.number(command["seconds"] ?? "0.35", in: 0.15...30, label: "seconds")
            let result = try await Playback.play(video, from: state.transport.time,
                                                 rate: state.transport.speed, seconds: seconds,
                                                 timeline: state.decision(video.path).timeline ?? TimelineEdits())
            state.transport.time = result.position
            state.transport.playing = false
            return (try json(result), state)
        default:
            let file = try state.video()
            let info = try await GradeEngine.videoInfo(file)
            let render = Render()
            let grade = try state.decision(file.path).grade(library: state.styleURLs)
            let frames = grade.timeline.hasRetimeEdits ? try await VideoFrameTimeline.load(from: file) : nil
            let retimedEnd = try await frames?.retimedSegments(for: grade.timeline).last?.endTime
            let duration = retimedEnd?.seconds ?? grade.timeline.duration(sourceDuration: info.duration)
            let time: Double
            if id == "transport step" {
                let steps = try command.integer(args[0], in: -10_000...10_000, label: "frames")
                if let frames, let retimedEnd {
                    guard let sample = await frames.retimedTime(from: state.transport.time, by: steps, end: retimedEnd) else {
                        throw CLIError.failed("E_PLAYBACK", "Could not step on the retimed frame grid.")
                    }
                    time = sample.seconds
                } else if grade.timeline.changesPlayback {
                    time = min(duration, max(0, state.transport.time + Double(steps) / info.fps))
                } else {
                    let timeline = try await VideoFrameTimeline.load(from: file)
                    time = try await timeline.steppedTime(from: state.transport.time, by: steps)
                }
            } else {
                time = try command.number(args[0], in: 0...duration, label: "time")
            }
            let frame = try await render.frame(file.path, at: time, grade: grade, scrub: true)
            state.transport.time = frame.time ?? time
            state.transport.playing = false
            var status: [String: Any] = ["time": state.transport.time, "duration": duration, "speed": state.transport.speed]
            if id == "transport scrub", args.count == 2 {
                let output = WorkspaceState.path(args[1])
                let readyGrade = try await render.prepare(grade, source: file.path)
                let graded = render.graded(frame, with: readyGrade)
                try render.write(graded, to: output)
                status["output"] = output
            }
            return (status, state)
        }
        return (try json(state.transport), state)
    }

    private func cache() -> PreviewCache {
        if let directory = ProcessInfo.processInfo.environment["LUTTY_CACHE_DIR"] {
            return PreviewCache(directory: URL(fileURLWithPath: directory))
        }
        return PreviewCache()
    }

    private func thumbnails() async throws -> [String: Any] {
        let file = try state.item()
        let render = Render()
        let grade = try await render.prepare(state.decision(file).grade(library: state.styleURLs), source: file)
        let edge = try command.integer(command["long-edge"] ?? "160", in: 1...4096, label: "long edge")
        let playbackTime = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let frame = try await render.frame(file, at: playbackTime, grade: grade)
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

    private func exportPreview() async throws -> [String: Any] {
        let file = URL(fileURLWithPath: try state.item())
        let preset = try Preset.named(command["preset"])
        let render = Render()
        let grade = try await render.prepare(state.decision(file.path).grade(library: state.styleURLs), source: file.path)
        let time = GradeEngine.isVideo(file) ? state.transport.time : nil
        let frame = try await render.frame(file.path, at: time, grade: grade)
        let output = WorkspaceState.path(args[0])
        let frameImage: CIImage
        var padding = false
        if preset.id == "prototype" {
            frameImage = render.graded(frame, with: grade)
        } else {
            let settings = try exportSettings().mapValues { String(describing: $0) }
            let formats = try ProductionExport.outputExtensions(source: file, preset: preset.id, settings: settings)
            guard let ext = formats.first else { throw CLIError.usage("Choose a preset that supports this media.") }
            let aspect = try command.choice(command["aspect"] ?? "keep", from: ["keep", "set"], label: "aspect")
            let plan = try await ProductionExport.plan(source: file, grade: grade, destination: URL(fileURLWithPath: output).appendingPathExtension(ext),
                                                       preset: preset.id, aspect: aspect, settings: settings)
            // A matte borders the picture even when the aspects match.
            padding = plan.padsPicture
            var previewGrade = frame.isGap ? Grade() : grade
            previewGrade.textOverlays = grade.textOverlays
            frameImage = ProductionExport.renderPreview(frame.image, plan: plan, grade: previewGrade,
                                                       engine: render.engine, time: frame.time)
        }
        try render.write(frameImage, to: output)
        var result = render.stillResult(frameImage, file: output, time: frame.time)
        result["padding"] = padding
        return result
    }

    private func exportSettings() throws -> [String: Any] {
        guard let value = try BatchInput.jsonOption(command, name: "settings") else { return [:] }
        guard let settings = (try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [String: Any] else {
            throw CLIError.usage("--settings takes a JSON object.")
        }
        return settings
    }

    private mutating func export() async throws -> (Any, WorkspaceState?) {
        if id == "export queue" { return (try json(state.jobs), nil) }
        let automationRun = id == "automation run"
        let batch = id == "export batch" || automationRun
        let preset = try Preset.named(command["preset"] ?? (batch ? "custom" : nil))
        let planning = id == "export plan" || command["dry-run"] != nil
        guard !planning || command["enqueue"] == nil else {
            throw CLIError.usage("Choose either --dry-run or --enqueue.")
        }
        let files = try manifestFiles ??
            state.scope(command["scope"] ?? (batch ? "selection" : "current"))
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
        let aspect = try command.choice(command["aspect"] ?? "keep", from: ["keep", "set"], label: "aspect")
        let location = try command.choice(command["location"] ?? preset.location, from: ["include", "omit"], label: "location")
        let settings = try exportSettings()
        let directoryArgument = automationRun ? args.dropFirst().first : args.first
        let chosenDirectory = directoryArgument.map { URL(fileURLWithPath: WorkspaceState.path($0), isDirectory: true) }
        let stringSettings = settings.mapValues { String(describing: $0) }
        var names = ExportNames(jobs: state.jobs)
        let library = state.styleURLs
        let automation = try (saved ?? portable).map { reference in
            let workflow = try AutomationCommands.resolve(reference, saved: saved != nil, libraryPath: command["library"])
            return try AutomationCommands.Replay(workflow: workflow, library: library)
        }
        struct PreparedExportItem {
            let file: String
            let input: URL
            let destination: URL
            let formats: [String]
            var decision: Decision
        }
        let libraryPaths = library.map(\.path)
        var preparedItems: [PreparedExportItem] = []
        var jobs: [WorkspaceState.Job] = []
        var skipped: [String] = []
        var workflowSkipped: [[String: String]] = []
        var skippedMoments = 0
        for file in files {
            let input = URL(fileURLWithPath: file)
            var info = stat()
            if batch, !MediaFiles.isMedia(input) || stat(file, &info) != 0 || (info.st_mode & S_IFMT) != S_IFREG
                || !FileManager.default.isReadableFile(atPath: file) {
                skipped.append(file)
                if automation != nil {
                    workflowSkipped.append(["file": file, "error": "The source is unavailable or its format is unsupported."])
                }
                continue
            }
            let destination = chosenDirectory ?? input.deletingLastPathComponent()
                .appending(path: batch ? "export-batch" : "export", directoryHint: .isDirectory)
            let original = state.decision(file)
            let formats = preset.id == "prototype" ? (GradeEngine.isVideo(input) ? preset.video : preset.still)
                : try ProductionExport.outputExtensions(source: input, preset: preset.id, settings: stringSettings)
            guard !formats.isEmpty else {
                skipped.append(file)
                if automation != nil {
                    workflowSkipped.append(["file": file, "error": "The export preset does not support this asset."])
                }
                continue
            }
            let decision: Decision
            if let automation {
                do {
                    let applied = try await automation.apply(to: original, file: file, moments: state.moments(for: file),
                                                             enhanceDeclined: state.enhanceRecord(for: file).declined)
                    decision = applied.decision
                    skippedMoments += applied.skippedMomentOperations
                } catch is CancellationError { throw CancellationError() }
                catch {
                    skipped.append(file)
                    workflowSkipped.append(["file": file, "error": error.localizedDescription])
                    continue
                }
            } else {
                decision = try await recipe?.apply(to: original, state: state, file: file) ?? original
            }
            preparedItems.append(PreparedExportItem(
                file: file,
                input: input,
                destination: destination,
                formats: formats,
                decision: decision
            ))
        }
        var audioMatchSummary: [String: Any]?
        if let automation, automation.workflow.hasAudioMatchSteps, !preparedItems.isEmpty || files.isEmpty {
            let eligibleURLs = preparedItems.map { $0.input.standardizedFileURL }
            var audioMap: [URL: AudioEdits] = [:]
            audioMap.reserveCapacity(preparedItems.count)
            for item in preparedItems {
                audioMap[item.input.standardizedFileURL] = item.decision.audio ?? AudioEdits()
            }
            let outcome: AutomationAudioMatchStep.ReplayOutcome
            do {
                outcome = try automation.workflow.applyingAudioMatch(to: audioMap, orderedTargets: eligibleURLs)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
            }
            for index in preparedItems.indices {
                let url = preparedItems[index].input.standardizedFileURL
                let beforeAudio = preparedItems[index].decision.audio ?? AudioEdits()
                if let updatedAudio = outcome.updatedAudioEdits[url], updatedAudio != beforeAudio {
                    preparedItems[index].decision.audio = updatedAudio
                }
            }
            audioMatchSummary = [
                "matchedTargets": outcome.matchedTargets.map(\.path),
                "changedTargets": outcome.changedTargets.map(\.path),
                "skippedMissingEntries": outcome.skippedMissingEntries.map(\.target.relativePath),
                "unmatchedTargets": outcome.unmatchedTargets.map(\.path),
            ]
        }
        for item in preparedItems {
            for ext in item.formats {
                let stem = item.input.deletingPathExtension().lastPathComponent + "__" + preset.id
                let output = names.allocate(item.destination.appending(path: "\(stem).\(ext)"))
                jobs.append(.init(file: item.file, output: output.path, status: "waiting",
                                  recipe: ExportRecipe(preset: preset.id, aspect: aspect, location: location,
                                                       settings: stringSettings, decision: item.decision, library: libraryPaths)))
            }
        }
        if planning {
            var details: [[String: Any]] = []
            if preset.id != "prototype" {
                for job in jobs {
                    do {
                        let decision = job.recipe?.decision ?? state.decision(job.file)
                        let plan = try await ProductionExport.plan(source: URL(fileURLWithPath: job.file),
                            grade: decision.grade(library: library), destination: URL(fileURLWithPath: job.output),
                            preset: preset.id, aspect: aspect, settings: stringSettings)
                        details.append(["output": job.output, "plan": try json(plan)])
                    } catch { details.append(["output": job.output, "error": error.localizedDescription]) }
                }
            }
            var result: [String: Any] = ["preset": try json(preset), "jobs": try json(jobs), "aspect": aspect,
                                         "location": location, "settings": settings, "skipped": skipped, "details": details]
            if let automation {
                result["workflow"] = AutomationCommands.describe(automation.workflow)
                result["workflowSkipped"] = workflowSkipped
                if let audioMatchSummary { result["audioMatch"] = audioMatchSummary }
                if automation.workflow.hasMomentSteps {
                    result["unsavedMomentSteps"] = automation.workflow.momentStepCount
                    result["skippedMomentOperations"] = skippedMoments
                }
            }
            return (result, nil)
        }
        if preset.id == "prototype" && location != "omit" { throw CLIError.pending("export.metadata.location") }
        if preset.id == "prototype" && !settings.isEmpty { throw CLIError.pending("export.settings") }
        let folders = Set(jobs.map { URL(fileURLWithPath: $0.output).deletingLastPathComponent() })
        for folder in folders { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        state.jobs += jobs
        var result: [String: Any] = ["jobs": try json(jobs), "failures": 0, "skipped": skipped]
        if let automation {
            result["workflow"] = AutomationCommands.describe(automation.workflow)
            result["workflowSkipped"] = workflowSkipped
            if let audioMatchSummary { result["audioMatch"] = audioMatchSummary }
            if automation.workflow.hasMomentSteps {
                result["unsavedMomentSteps"] = automation.workflow.momentStepCount
                result["skippedMomentOperations"] = skippedMoments
            }
        }
        return (result, state)
    }
}
