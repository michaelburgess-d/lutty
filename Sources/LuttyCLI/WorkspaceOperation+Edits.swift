import CoreGraphics
import Foundation
import LuttyCore
import os

extension WorkspaceOperation {
    func copyEdits(dryRun: Bool) async throws -> (Any, WorkspaceState?) {
        let source = try state.item(args[0])
        let files = try state.scope(command["scope"] ?? "current")
        let explicitGroups = command["groups"] != nil
        let requestedGroups = try EditRecipe.groups(command["groups"], fallback: PortableEditRecipe.defaultCopyGroups)
        let sourceDecision = state.decision(source)
        let groups = explicitGroups || sourceDecision.shotMatch != nil
            ? requestedGroups : requestedGroups.subtracting([.match])
        let sourceIsVideo = GradeEngine.isVideo(URL(fileURLWithPath: source))
        var sourceGroups = sourceIsVideo ? groups : groups.subtracting([.audio])
        if sourceDecision.shotMatch == nil { sourceGroups.remove(.match) }
        let recipe = sourceGroups.isEmpty ? nil :
            try EditRecipe(copyingEditsFrom: sourceDecision, groups: sourceGroups, state: state)
        var rows: [[String: Any]] = []
        var edits: [String: Decision] = [:]
        var skippedCount = 0
        for file in files {
            try Task.checkCancellation()
            let isVideo = GradeEngine.isVideo(URL(fileURLWithPath: file))
            let applied = file == source ? [] : recipe?.applicableGroups(isVideo: isVideo, sourceURL: URL(fileURLWithPath: file)) ?? []
            let skipped = groups.subtracting(applied)
            if applied.isEmpty { skippedCount += 1 }
            rows.append(["file": file, "applied": RecipeGroup.allCases.filter(applied.contains).map(\.rawValue),
                         "skipped": RecipeGroup.allCases.filter(skipped.contains).map(\.rawValue)])
            if !dryRun, let recipe, !applied.isEmpty {
                let original = state.decision(file)
                let edited = try await recipe.apply(to: original, state: state, file: file, isVideo: isVideo)
                if !WorkspaceHistory.decisionsEqual(original, edited) {
                    edits[file] = edited
                }
            }
        }
        let output: [String: Any] = ["source": source, "dryRun": dryRun, "skipped": skippedCount, "items": rows]
        guard !edits.isEmpty else { return (output, nil) }
        var update = state
        update.decisions.merge(edits) { _, edit in edit }
        update.spreadLinkedLooks(from: state, changedFiles: files.filter { edits[$0] != nil })
        return (output, update)
    }

    mutating func cropPicture() async throws -> (Any, WorkspaceState?) {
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

    mutating func nudgeCrop() async throws -> (Any, WorkspaceState?) {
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

    func enhance() async throws -> (Any, WorkspaceState?) {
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
            let tokens = raw.components(separatedBy: ",")
            var parsed: [EnhanceStep] = []
            for token in tokens {
                guard let expanded = EnhanceStep.expandToken(token) else {
                    throw CLIError.usage(
                        "Choose Enhance steps from tone, whiteBalance, vibrance, clarity, level, audio, audioClean and stabilise."
                    )
                }
                parsed.append(contentsOf: expanded)
            }
            return parsed
        }
        if let preference = command["off"] ?? command["on"] {
            guard !unedited else { throw CLIError.usage("--unedited applies to an Enhance run.") }
            return try setEnhancePreferences(Set(parseSteps(preference)), for: files,
                                             disabled: command["off"] != nil, dryRun: dryRun)
        }
        let steps = try command["steps"].map(parseSteps) ?? EnhanceStep.defaultSteps
        return try await runEnhance(files, steps: steps, unedited: unedited, dryRun: dryRun)
    }

    func runEnhance(_ files: [String], steps: [EnhanceStep], unedited: Bool, dryRun: Bool)
        async throws -> (Any, WorkspaceState?) {
        let analyzers = Enhance.Analyzers.live(engine: GradeEngine(context: SharedCIContexts.working))
        let styleAutoMethod = SettingsStore.shared.string(for: "editing.styleAuto.method")
            .flatMap(StyleAutoMethod.init(rawValue:)) ?? .standard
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
        struct Item: Sendable {
            var file: String, source: URL, revision: UnifyFileFingerprint, record: EnhanceRecord
            var requested: [EnhanceStep], original: Decision, grade: Grade, options: Enhance.Options
        }
        let biasEntries = (try? AutoBiasStore.shared.entries()) ?? []
        let cameras = biasEntries.isEmpty
            ? [:]
            : await AutoBiasCommands.readCameraIdentities(for: files.map { URL(fileURLWithPath: $0) })
        var items: [Item] = []
        for file in files {
            let source = URL(fileURLWithPath: file)
            guard let revision = revisions[source] else { continue }
            let record = state.enhanceRecord(for: file)
            let requested = unedited ? record.stepsNotAttempted(steps, revision: revision) : steps
            if unedited, state.decisions[file] != nil || requested.isEmpty { continue }
            let original = state.decision(file)
            let grade = try original.grade(library: state.styleURLs)
            let supportedInput = grade.input.supported(for: source)
            let autoBias = try AutoBiasCommands.resolveBias(
                for: source, input: supportedInput, entries: biasEntries, cameras: cameras
            )
            let options = Enhance.Options(
                steps: requested,
                declined: record.declined,
                styleAutoMethod: styleAutoMethod,
                autoBias: autoBias
            )
            items.append(Item(file: file, source: source, revision: revision, record: record, requested: requested,
                              original: original, grade: grade, options: options))
        }
        var next = state
        var changed = false
        // Photos are measured a few at once. Clips are read one at a time, because several at once can block each other.
        let queue = OSAllocatedUnfairLock(initialState: items[...])
        try await withOrderedAnalysis(limit: items.contains { GradeEngine.isVideo($0.source) } ? 1 : 3) {
            queue.withLock { $0.popFirst() }
        } analyse: { item in
            (item, try await Enhance.run(item.grade, source: item.source, options: item.options, analyzers: analyzers))
        } consume: { item, result in
            let (file, source, original, requested, options) = (item.file, item.source, item.original, item.requested, item.options)
            var record = item.record
            let isVideo = GradeEngine.isVideo(source)
            let known = Enhance.status(for: item.grade, source: source, options: options)
            let plan: [[String: Any]] = Enhance.planLines(
                offered: Enhance.offeredSteps(video: isVideo),
                chosen: requested,
                video: isVideo,
                loudnessTarget: options.automaticLoudnessTarget,
                known: known
            ).map {
                ["step": $0.step.rawValue, "title": $0.title, "summary": $0.summary, "enabled": $0.isEnabled]
            }
            if unedited {
                record.markAttempted(result.outcomes.map(\.step), revision: item.revision)
                next.setEnhanceRecord(record, for: file)
                changed = true
            }
            var decision = original
            for outcome in result.outcomes where outcome.state == .applied {
                switch outcome.step {
                case .tone:
                    var picture = decision.picture ?? PictureAdjustments()
                    picture.exposure = result.after.picture.exposure
                    picture.brilliance = result.after.picture.brilliance
                    picture.contrast = result.after.picture.contrast
                    picture.highlights = result.after.picture.highlights
                    picture.shadows = result.after.picture.shadows
                    picture.blackPoint = result.after.picture.blackPoint
                    decision.picture = picture.isIdentity ? nil : picture
                case .whiteBalance:
                    var picture = decision.picture ?? PictureAdjustments()
                    picture.warmth = result.after.picture.warmth
                    picture.tint = result.after.picture.tint
                    decision.picture = picture.isIdentity ? nil : picture
                case .vibrance:
                    var picture = decision.picture ?? PictureAdjustments()
                    picture.vibrance = result.after.picture.vibrance
                    decision.picture = picture.isIdentity ? nil : picture
                case .clarity:
                    var picture = decision.picture ?? PictureAdjustments()
                    picture.definition = result.after.picture.definition
                    picture.sharpness = result.after.picture.sharpness
                    decision.picture = picture.isIdentity ? nil : picture
                case .level:
                    decision.crop = result.after.crop == .original ? "free" : result.after.crop.rawValue
                    decision.rectangle = result.after.cropRectangle.map { [$0.minX, $0.minY, $0.width, $0.height] }
                    decision.geometry = result.after.geometry.isIdentity ? nil : result.after.geometry
                case .audio:
                    var audio = decision.audio ?? AudioEdits()
                    audio.normalizeLoudness = result.after.audio.normalizeLoudness
                    decision.audio = audio.isNeutral ? nil : audio
                case .audioClean:
                    var audio = decision.audio ?? AudioEdits()
                    audio.noiseReduction = result.after.audio.noiseReduction
                    audio.highPassHz = result.after.audio.highPassHz
                    decision.audio = audio.isNeutral ? nil : audio
                case .stabilise:
                    decision.stabilisation = result.after.stabilisation.enabled ? result.after.stabilisation : nil
                }
            }
            if decision.autoBias != result.after.autoBias {
                decision.autoBias = result.after.autoBias
            }
            if !WorkspaceHistory.decisionsEqual(original, decision) {
                let normaliseOn = item.grade.autoMode.resolved(
                    for: source, input: item.grade.input.supported(for: source)
                ) != .off
                if !dryRun, !result.estimatedControls.isEmpty, let raw = result.unbiasedPicture {
                    var baseline = decision.autoBiasBaseline ?? raw
                    for control in StyleAutoControl.allCases where result.estimatedControls.contains(control) {
                        baseline[keyPath: control.keyPath] = raw[keyPath: control.keyPath]
                    }
                    decision.autoBiasBaseline = baseline
                    if normaliseOn {
                        if var record = decision.autoBiasSliderRecord {
                            record.remove(controls: result.estimatedControls)
                            decision.autoBiasSliderRecord = record.isEmpty ? nil : record
                        }
                    } else {
                        var record = decision.autoBiasSliderRecord ?? AutoBiasSliderRecord()
                        record.record(
                            controls: result.estimatedControls,
                            withoutBias: raw,
                            withBias: decision.picture ?? PictureAdjustments()
                        )
                        decision.autoBiasSliderRecord = record.isEmpty ? nil : record
                    }
                }
                changed = true
                next.decisions[file] = decision
            }
            let reports: [[String: Any]] = result.outcomes.map {
                ["step": $0.step.rawValue, "state": $0.state.rawValue, "summary": $0.summary, "changed": $0.changed]
            }
            rows.append(["file": file, "steps": reports, "plan": plan, "decision": try json(decision)])
            return true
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
            if record != original {
                next.setEnhanceRecord(record, for: file)
                changed = true
            }
            let declined = record.declined
            rows.append(["file": file, "declined": EnhanceStep.allCases.filter(declined.contains).map(\.rawValue)])
        }
        return (["files": files, "dryRun": dryRun, "results": rows], changed && !dryRun ? next : nil)
    }

    mutating func editGeometry() async throws -> (Any, WorkspaceState?) {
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

    func parseStrength(_ value: String) throws -> Double {
        try command.number(value, in: 0...1, label: "strength")
    }

    mutating func editReelCover() async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else {
            throw CLIError.failed("E_MEDIA", "Reel cover requires a video.")
        }
        let clearing = command["clear"] != nil
        if clearing {
            guard command["time"] == nil && command["grid-offset"] == nil else {
                throw CLIError.usage("Use --clear without --time or --grid-offset.")
            }
            var decision = state.decision(file)
            let changed = decision.reelCover != nil
            decision.reelCover = nil
            if changed { state.decisions[file] = decision }
            return ([
                "file": file,
                "cleared": true,
                "reelCover": NSNull(),
            ] as [String: Any], changed ? state : nil)
        }
        guard command["time"] != nil || command["grid-offset"] != nil else {
            throw CLIError.usage("Provide --time, --grid-offset, or --clear.")
        }
        var decision = state.decision(file)
        let grade = try decision.grade(library: state.styleURLs)
        let info = try await GradeEngine.videoInfo(url)
        let editedDuration = max(0, grade.timeline.duration(sourceDuration: info.duration))
        let upperBound = editedDuration > 0 ? editedDuration : info.duration

        let existing = decision.reelCover
        let timeSeconds: Double
        if let rawTime = command["time"] {
            timeSeconds = try command.number(rawTime, in: 0...max(0, upperBound), label: "time")
        } else {
            // The cover's frame may have moved since it was chosen.
            let current = existing?.resolvedTime(in: grade.timeline, sourceDuration: info.duration).editedSeconds
            timeSeconds = min(max(0, current ?? state.transport.time), max(0, upperBound))
        }
        let gridOffset: Double
        if let rawOffset = command["grid-offset"] {
            gridOffset = try command.number(rawOffset, in: -1...1, label: "grid-offset")
        } else {
            gridOffset = existing?.gridOffset ?? 0
        }
        let sourceTimeSeconds = grade.timeline.sourceTime(at: timeSeconds, sourceDuration: info.duration)
        let cover = ReelCover(timeSeconds: timeSeconds, sourceTimeSeconds: sourceTimeSeconds, gridOffset: gridOffset)
        let changed = decision.reelCover != cover
        decision.reelCover = cover
        if changed { state.decisions[file] = decision }

        let probe = try? await MediaMetadataReader.readWithFormat(url).1
        let baseSize: CGSize
        if let w = probe?.width, let h = probe?.height, w > 0, h > 0 {
            baseSize = CGSize(width: w, height: h)
        } else {
            baseSize = CGSize(width: 1080, height: 1920)
        }
        let croppedSize = grade.cropBounds(in: CGRect(origin: .zero, size: baseSize)).size
        let frameSize = (croppedSize.width > 0 && croppedSize.height > 0) ? croppedSize : baseSize
        let cropRect = ReelCover.gridCropRect(in: frameSize, aspect: .threeByFour, offset: cover.gridOffset)

        var response: [String: Any] = [
            "file": file,
            "cleared": false,
            "timeSeconds": cover.timeSeconds,
            "gridOffset": cover.gridOffset,
            "gridCropRect": [Double(cropRect.minX), Double(cropRect.minY), Double(cropRect.width), Double(cropRect.height)],
            "reelCover": try json(cover),
        ]
        if let sourceTime = cover.sourceTimeSeconds {
            response["sourceTimeSeconds"] = sourceTime
        }
        return (response, changed ? state : nil)
    }

    mutating func editNotes() throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        func payload(_ notes: PostNotes) throws -> [String: Any] {
            [
                "file": file,
                "caption": notes.caption,
                "altText": notes.altText,
                "isEmpty": notes.isEmpty,
                "metrics": try json(notes.metrics),
            ]
        }
        switch id {
        case "notes get":
            return (try payload(state.postNotes(for: file)), nil)
        case "notes set":
            guard command["caption"] != nil || command["alt-text"] != nil else {
                throw CLIError.usage("Provide --caption or --alt-text.")
            }
            let before = state.postNotes(for: file)
            var next = before
            if let caption = command["caption"] { next.caption = caption }
            if let altText = command["alt-text"] { next.altText = altText }
            let changed = next != before
            if changed { state.setPostNotes(next, for: file) }
            return (try payload(state.postNotes(for: file)), changed ? state : nil)
        case "notes clear":
            let before = state.postNotes(for: file)
            let empty = PostNotes()
            let changed = before != empty
            if changed { state.setPostNotes(empty, for: file) }
            return (try payload(empty), changed ? state : nil)
        default:
            throw CLIError.usage("Unsupported notes command.")
        }
    }
}
