import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import LuttyCore

enum MaskCommands {
    private static let objectDetectionModelID = "apple.vision.foreground-instance-mask"
    private static let seedPointBoxSize = 0.5
    private static let settableKinds = [
        "whole", "subject", "person", "click", "object", "depth", "brush",
        SmartMaskKind.cameraHair.rawValue,
        SmartMaskKind.cameraSkin.rawValue,
        SmartMaskKind.cameraSky.rawValue,
    ]

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        var decision = state.decision(file)
        let resolver = SmartMaskResolver.override ?? .live

        if command.command.id == "mask objects" {
            return try await runObjects(
                command,
                file: file,
                source: source,
                decision: decision,
                state: state,
                resolver: resolver
            )
        }

        let original = decision.styleLayers ?? []
        var layers = original

        guard let layerRaw = command["layer"] else {
            throw CLIError.usage("Specify a style layer with --layer ID|INDEX.")
        }
        let layerIndex = try resolveLayerIndex(layerRaw, in: layers)

        switch command.command.id {
        case "mask status":
            let layer = layers[layerIndex]
            let availableCameraMattes = resolver.availableCameraMattes(for: source).map(\.rawValue)
            if layer.mask == .smart, let config = layer.smartMask {
                let grade = try decision.grade(library: state.styleURLs)
                let cached = await resolver.cachedMatte(for: config, source: source, grade: grade)
                let track = cached?.track
                let depthTrack = cached?.depthMap?.track
                let coverageValue: Any
                if let track {
                    coverageValue = track.coverageRanges.map { ["start": $0.start, "end": $0.end] }
                } else if let depthTrack {
                    coverageValue = depthTrack.coverageRanges.map { ["start": $0.start, "end": $0.end] }
                } else {
                    coverageValue = cached.map { $0.coverage as Any } ?? NSNull()
                }
                var result: [String: Any] = [
                    "file": file,
                    "layerIndex": layerIndex,
                    "layerID": layer.id.uuidString,
                    "mask": layer.mask.rawValue,
                    "kind": config.kind.rawValue,
                    "smartMask": try json(config),
                    "cached": cached != nil,
                    "origin": cached.map { $0.origin.cliName as Any } ?? NSNull(),
                    "prompts": try json(config.prompts),
                    "tracked": track != nil || depthTrack != nil,
                    "trackedFrames": track?.frameCount ?? depthTrack?.frameCount ?? 0,
                    "cutsDetected": track?.cutsDetected ?? [],
                    "cacheBytes": track?.byteSize ?? depthTrack?.byteSize ?? 0,
                    "availableCameraMattes": availableCameraMattes,
                    "instanceCount": cached.map { $0.instanceCount as Any } ?? NSNull(),
                    "coverage": coverageValue,
                    "matteCoverage": cached.map { $0.coverage as Any } ?? NSNull(),
                    "empty": cached.map { $0.isEmpty as Any } ?? NSNull(),
                    "model": cached.map { $0.modelID as Any } ?? NSNull(),
                    "sourceTime": (cached?.frameTime ?? config.sourceTime).map { $0 as Any } ?? NSNull(),
                ]
                if let track, let duration = try? await GradeEngine.videoInfo(source).duration {
                    // In seconds of the edited clip: where the export has no mask to use.
                    let lost = await resolver.objectTrackSidecar(for: config, source: source, grade: grade)?.lostRanges ?? []
                    let gaps = MaskCoverage(layer: layer, track: track, lost: lost, timeline: grade.timeline, duration: duration)
                    result["missing"] = (gaps?.missing ?? []).map { ["start": $0.start, "end": $0.end] }
                }
                if let depthRange = config.depthRange {
                    result["depthRange"] = try json(depthRange)
                }
                if let objectTrack = config.objectTrack {
                    let sidecar = await resolver.objectTrackSidecar(for: config, source: source, grade: grade)
                    result["objectTrack"] = objectTrackSummary(objectTrack, sidecar: sidecar)
                }
                return (result, nil)
            }
            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "mask": layer.mask.rawValue,
                "kind": layer.maskChoice.rawValue,
                "inverted": layer.maskInverted,
                "cached": false,
                "origin": NSNull(),
                "prompts": [],
                "tracked": false,
                "cutsDetected": [],
                "availableCameraMattes": availableCameraMattes,
                "strokeCount": layer.strokes.count,
            ]
            return (result, nil)

        case "mask clear":
            SmartMaskEditing.setChoice(.whole, on: &layers[layerIndex])
            let layer = layers[layerIndex]
            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "kind": "whole",
            ]
            guard original != layers else { return (result, nil) }
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask duplicate-inverted":
            let sourceLayer = layers[layerIndex]
            guard sourceLayer.mask != .whole else {
                throw CLIError.usage("mask duplicate-inverted requires a layer with a brush or smart mask.")
            }
            var copy = sourceLayer
            copy.id = UUID()
            let baseName = copy.name.hasSuffix(" (Inverted)")
                ? String(copy.name.dropLast(" (Inverted)".count))
                : "\(copy.name) (Inverted)"
            let usedNames = Set(layers.map(\.name))
            if !usedNames.contains(baseName) {
                copy.name = baseName
            } else {
                var suffix = 2
                while usedNames.contains("\(baseName) \(suffix)") { suffix += 1 }
                copy.name = "\(baseName) \(suffix)"
            }
            SmartMaskEditing.setInverted(!copy.maskInverted, on: &copy)
            do { try SmartMaskEditing.validate(copy) }
            catch { throw CLIError.usage(error.localizedDescription) }
            layers.insert(copy, at: layerIndex + 1)
            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex + 1,
                "layerID": copy.id.uuidString,
                "duplicatedFrom": sourceLayer.id.uuidString,
                "mask": copy.mask.rawValue,
                "kind": copy.maskChoice.rawValue,
                "inverted": copy.maskInverted,
            ]
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask set":
            guard let kindRaw = command["kind"] else {
                throw CLIError.usage("Specify a mask kind with --kind whole|subject|person|click|object|depth|brush|hair|skin|sky.")
            }
            let kind = try command.choice(kindRaw, from: settableKinds, label: "kind")

            let invert = command["invert"] != nil
            let isSmart = kind != "whole" && kind != "brush"
            let hasPointArgs = !command.values("point").isEmpty || command["points"] != nil
            let hasBoxArg = command["box"] != nil
            let hasObjectArgs = command["object"] != nil || command["seed-point"] != nil || command["name"] != nil
            let hasDepthArgs = command["near"] != nil || command["far"] != nil || command["falloff"] != nil
            if command["person"] != nil && kind != "person" {
                throw CLIError.usage("--person applies only to person masks.")
            }
            if hasPointArgs && kind != "click" {
                throw CLIError.usage("--point and --points apply only to click masks.")
            }
            if hasBoxArg && kind != "click" && kind != "object" {
                throw CLIError.usage("--box applies only to click and object masks.")
            }
            if hasObjectArgs && kind != "object" {
                throw CLIError.usage("--object, --seed-point, and --name apply only to object masks.")
            }
            if hasDepthArgs && kind != "depth" {
                throw CLIError.usage("--near, --far, and --falloff apply only to depth masks.")
            }
            if !isSmart && (command["feather"] != nil || command["expand"] != nil || command["fine-edges"] != nil) {
                throw CLIError.usage("--feather, --expand, and --fine-edges apply only to smart masks.")
            }
            if kind == "whole" && invert {
                throw CLIError.usage("--invert does not apply to whole-frame masks.")
            }
            if command["time"] != nil && !GradeEngine.isVideo(source) {
                throw CLIError.usage("--time requires a video.")
            }

            let start = ContinuousClock.now

            if kind == "whole" {
                SmartMaskEditing.setChoice(.whole, on: &layers[layerIndex])
                let elapsed = elapsedMilliseconds(since: start)
                let layer = layers[layerIndex]
                let result: [String: Any] = [
                    "file": file,
                    "layerIndex": layerIndex,
                    "layerID": layer.id.uuidString,
                    "kind": "whole",
                    "model": NSNull(),
                    "origin": NSNull(),
                    "instanceCount": 0,
                    "coverage": 1.0,
                    "empty": false,
                    "cacheHit": false,
                    "sourceTime": NSNull(),
                    "elapsedMilliseconds": elapsed,
                ]
                guard original != layers else { return (result, nil) }
                decision.styleLayers = layers
                var next = state
                next.decisions[file] = decision
                next.spreadLinkedLooks(from: state, changedFiles: [file])
                return (result, next)
            }

            if kind == "brush" {
                layers[layerIndex].mask = invert ? .inverseBrush : .brush
                layers[layerIndex].smartMask = nil
                let elapsed = elapsedMilliseconds(since: start)
                let layer = layers[layerIndex]
                let result: [String: Any] = [
                    "file": file,
                    "layerIndex": layerIndex,
                    "layerID": layer.id.uuidString,
                    "kind": "brush",
                    "model": NSNull(),
                    "origin": NSNull(),
                    "instanceCount": 0,
                    "coverage": NSNull(),
                    "empty": layer.strokes.isEmpty && !invert,
                    "cacheHit": false,
                    "sourceTime": NSNull(),
                    "elapsedMilliseconds": elapsed,
                ]
                guard original != layers else { return (result, nil) }
                decision.styleLayers = layers
                var next = state
                next.decisions[file] = decision
                next.spreadLinkedLooks(from: state, changedFiles: [file])
                return (result, next)
            }

            let instances = try command["person"].map(parsePersonInstances)
            let feather = try command["feather"].map {
                try command.number($0, in: SmartMaskRefinement.featherRange, label: "feather")
            } ?? 0.0
            let expand = try command["expand"].map {
                try command.number($0, in: SmartMaskRefinement.expandRange, label: "expand")
            } ?? 0.0
            let fineEdges = try command["fine-edges"].map { try parseCLIBool($0, option: "fine-edges", command: command) } ?? false

            let smartKind = SmartMaskKind(rawValue: kind)
            if smartKind == .object {
                let seedCount = [command["object"], command["box"], command["seed-point"]].compactMap { $0 }.count
                guard seedCount == 1 else {
                    throw CLIError.usage("Object masks require exactly one seed: --object INDEX, --box X,Y,W,H, or --seed-point X,Y.")
                }
                if let rawName = command["name"] {
                    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed.utf8.count <= ObjectTrackRef.maximumTextUTF8Bytes else {
                        throw CLIError.usage("--name must be non-empty and at most \(ObjectTrackRef.maximumTextUTF8Bytes) UTF-8 bytes.")
                    }
                }
            }

            let sourceTime = try await state.resolveSourceTime(command: command, source: source, file: file,
                                                               decision: decision)
            let prompts: [SmartMaskPrompt]
            if smartKind == .click {
                prompts = try parsePrompts(command: command, sourceTime: sourceTime)
                if prompts.isEmpty {
                    throw CLIError.usage("Click masks require at least one --point X,Y,+|-, --points LIST, or --box X,Y,W,H.")
                }
            } else {
                prompts = []
            }

            let depthRange: DepthMaskRange?
            if smartKind == .depth {
                let defaults = layers[layerIndex].smartMask?.depthRange ?? DepthMaskRange()
                let near = try command["near"].map { try command.number($0, in: 0...1, label: "near") } ?? defaults.near
                let far = try command["far"].map { try command.number($0, in: 0...1, label: "far") } ?? defaults.far
                let falloff = try command["falloff"].map { try command.number($0, in: 0...1, label: "falloff") } ?? defaults.falloff
                let range = DepthMaskRange(near: near, far: far, falloff: falloff)
                guard range.isValid else {
                    throw CLIError.usage("--near must be <= --far within 0...1 and --falloff within 0...1.")
                }
                depthRange = range
            } else {
                depthRange = nil
            }

            let grade = try decision.grade(library: state.styleURLs)
            let objectTrack: ObjectTrackRef?
            if smartKind == .object {
                objectTrack = try await buildObjectTrack(
                    command: command,
                    resolver: resolver,
                    source: source,
                    grade: grade,
                    sourceTime: sourceTime
                )
            } else {
                objectTrack = nil
            }

            let config = SmartMaskConfig(
                kind: smartKind,
                instances: instances,
                sourceTime: sourceTime,
                refinement: SmartMaskRefinement(invert: invert, feather: feather, expand: expand, fineEdges: fineEdges),
                prompts: prompts,
                depthRange: depthRange,
                objectTrack: objectTrack
            )
            var probeLayer = layers[layerIndex]
            SmartMaskEditing.apply(config, to: &probeLayer)
            do { try SmartMaskEditing.validate(probeLayer) }
            catch { throw CLIError.usage(error.localizedDescription) }

            let (matte, cacheHit) = try await resolveMatte(resolver: resolver, config: config, source: source, grade: grade)
            if smartKind == .object && matte.isEmpty {
                throw CLIError.failed(
                    "E_ANALYSIS_EMPTY",
                    "Object seed segmented to an empty matte. Try Sticky Object brush, Click mask, or a different seed/frame."
                )
            }
            layers[layerIndex] = probeLayer
            let elapsed = elapsedMilliseconds(since: start)
            let layer = layers[layerIndex]
            var result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "kind": smartKind.rawValue,
                "model": matte.modelID,
                "origin": matte.origin.cliName,
                "prompts": try json(config.prompts),
                "instanceCount": matte.instanceCount,
                "coverage": matte.coverage,
                "empty": matte.isEmpty,
                "cacheHit": cacheHit,
                "sourceTime": (matte.frameTime ?? config.sourceTime).map { $0 as Any } ?? NSNull(),
                "elapsedMilliseconds": elapsed,
            ]
            if let depthRange {
                result["depthRange"] = try json(depthRange)
            }
            if let objectTrack {
                result["objectTrack"] = objectTrackSummary(objectTrack)
            }
            guard original != layers else { return (result, nil) }
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask click":
            if command["time"] != nil && !GradeEngine.isVideo(source) {
                throw CLIError.usage("--time requires a video.")
            }
            let start = ContinuousClock.now
            let existingConfig = layers[layerIndex].mask == .smart ? layers[layerIndex].smartMask : nil
            let sourceTime = try await state.resolveSourceTime(command: command, source: source, file: file,
                                                               decision: decision,
                                                               fallback: existingConfig?.sourceTime)
            let newPrompts = try parsePrompts(command: command, sourceTime: sourceTime)
            let clearPrompts = command["clear-prompts"] != nil
            var combinedPrompts: [SmartMaskPrompt] = if clearPrompts || existingConfig?.kind != .click {
                []
            } else {
                existingConfig?.prompts ?? []
            }
            combinedPrompts.append(contentsOf: newPrompts)
            guard !combinedPrompts.isEmpty else {
                throw CLIError.usage("mask click requires at least one --point X,Y,+|-, --points LIST, or --box X,Y,W,H.")
            }

            let baseRefinement = existingConfig?.refinement ?? SmartMaskRefinement(invert: layers[layerIndex].maskInverted)
            let invert = command["invert"] != nil ? true : baseRefinement.invert
            let feather = try command["feather"].map {
                try command.number($0, in: SmartMaskRefinement.featherRange, label: "feather")
            } ?? baseRefinement.feather
            let expand = try command["expand"].map {
                try command.number($0, in: SmartMaskRefinement.expandRange, label: "expand")
            } ?? baseRefinement.expand
            let fineEdges = try command["fine-edges"].map { try parseCLIBool($0, option: "fine-edges", command: command) } ?? baseRefinement.fineEdges

            let config = SmartMaskConfig(
                kind: .click,
                instances: nil,
                sourceTime: sourceTime,
                refinement: SmartMaskRefinement(invert: invert, feather: feather, expand: expand, fineEdges: fineEdges),
                prompts: combinedPrompts
            )
            SmartMaskEditing.apply(config, to: &layers[layerIndex])
            do { try SmartMaskEditing.validate(layers[layerIndex]) }
            catch { throw CLIError.usage(error.localizedDescription) }

            let grade = try decision.grade(library: state.styleURLs)
            let (matte, cacheHit) = try await resolveMatte(resolver: resolver, config: config, source: source, grade: grade)
            let elapsed = elapsedMilliseconds(since: start)
            let layer = layers[layerIndex]
            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "kind": SmartMaskKind.click.rawValue,
                "model": matte.modelID,
                "origin": matte.origin.cliName,
                "prompts": try json(config.prompts),
                "instanceCount": matte.instanceCount,
                "coverage": matte.coverage,
                "empty": matte.isEmpty,
                "cacheHit": cacheHit,
                "sourceTime": (matte.frameTime ?? config.sourceTime).map { $0 as Any } ?? NSNull(),
                "elapsedMilliseconds": elapsed,
            ]
            guard original != layers else { return (result, nil) }
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask correct":
            guard GradeEngine.isVideo(source) else {
                throw CLIError.usage("mask correct requires a video.")
            }
            guard command["time"] != nil else {
                throw CLIError.usage("mask correct requires --time SECONDS.")
            }
            let layer = layers[layerIndex]
            guard layer.mask == .smart,
                  let existingConfig = layer.smartMask,
                  existingConfig.kind == .object,
                  var objectTrack = existingConfig.objectTrack else {
                throw CLIError.usage("mask correct requires a layer with an object mask.")
            }
            let resolvedTime = try await state.resolveSourceTime(
                command: command, source: source, file: file, decision: decision
            )
            guard let correctionSourceTime = resolvedTime,
                  correctionSourceTime.isFinite, correctionSourceTime >= 0 else {
                throw CLIError.usage("mask correct requires a valid --time SECONDS.")
            }
            let grade = try decision.grade(library: state.styleURLs)
            let parsedSeed = try await parseObjectSeedKeyframe(
                command: command,
                resolver: resolver,
                source: source,
                grade: grade,
                sourceTime: correctionSourceTime,
                seed: .correction
            )
            objectTrack.keyframes = upsertObjectKeyframe(parsedSeed.keyframe, into: objectTrack.keyframes)
            var updatedConfig = existingConfig
            updatedConfig.objectTrack = objectTrack
            var probeLayer = layer
            SmartMaskEditing.apply(updatedConfig, to: &probeLayer)
            do { try SmartMaskEditing.validate(probeLayer) }
            catch { throw CLIError.usage(error.localizedDescription) }

            let priorTrack = await resolver.cachedTrack(for: existingConfig, source: source, grade: grade)
            let priorSidecar = await resolver.objectTrackSidecar(for: existingConfig, source: source, grade: grade)
            let trackResult: ObjectTrackResult
            do {
                trackResult = try await ObjectTracker.trackCorrection(
                    config: updatedConfig,
                    source: source,
                    grade: grade,
                    correctionSourceTime: correctionSourceTime,
                    scope: objectTrack.scope,
                    existingTrack: priorTrack,
                    existingSidecar: priorSidecar
                )
            } catch let error as ModelStoreError {
                throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
            }

            if !trackResult.trackedSegmentIDs.isEmpty {
                var merged = Set(updatedConfig.trackedSegments)
                merged.formUnion(trackResult.trackedSegmentIDs)
                updatedConfig.trackedSegments = Array(merged).sorted { $0.uuidString < $1.uuidString }
            }
            SmartMaskEditing.apply(updatedConfig, to: &layers[layerIndex])

            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "kind": SmartMaskKind.object.rawValue,
                "time": correctionSourceTime,
                "scope": objectTrack.scope.rawValue,
                "model": trackResult.modelID,
                "framesTracked": trackResult.framesTracked,
                "cutsDetected": trackResult.cutsDetected,
                "coverage": trackResult.coverage.map { ["start": $0.start, "end": $0.end] },
                "lost": trackResult.lostRanges.map { ["start": $0.start, "end": $0.end] },
                "cacheBytes": trackResult.cacheBytes,
                "elapsedMilliseconds": trackResult.elapsedMilliseconds,
                "objectTrack": objectTrackSummary(objectTrack, sidecar: trackResult.sidecar),
            ]
            guard original != layers else { return (result, nil) }
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask track":
            guard GradeEngine.isVideo(source) else {
                throw CLIError.usage("mask track requires a video.")
            }
            let layer = layers[layerIndex]
            guard layer.mask == .smart, var config = layer.smartMask else {
                throw CLIError.usage("mask track requires a layer with a smart mask.")
            }
            guard config.kind.isSupported, !config.kind.isCameraAuxiliary else {
                throw CLIError.failed("E_OPERATION", "Mask kind '\(config.kind.rawValue)' does not support video tracking.")
            }
            let scopeRaw = command["scope"] ?? MaskTrackScope.segment.rawValue
            let scopeName = try command.choice(scopeRaw, from: MaskTrackScope.allCases.map(\.rawValue), label: "scope")
            let scope = MaskTrackScope(rawValue: scopeName) ?? .segment
            let forceRetrack = command["force"] != nil
            let anchorSourceTime = try await state.resolveSourceTime(
                command: command, source: source, file: file,
                decision: decision, fallback: config.sourceTime
            )
            let grade = try decision.grade(library: state.styleURLs)
            if config.kind == .depth {
                let depthResolver = DepthResolver.override ?? .live
                let depthScope: DepthTrackScope = scope == .clip ? .clip : .shot
                let report: DepthAnalysisReport
                do {
                    report = try await depthResolver.analyze(
                        source: source,
                        grade: grade,
                        scope: depthScope,
                        sourceTime: anchorSourceTime,
                        force: forceRetrack
                    )
                } catch let error as ModelStoreError {
                    throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
                }
                let coverage = (report.map.track?.coverageRanges ?? []).map { ["start": $0.start, "end": $0.end] }
                let result: [String: Any] = [
                    "file": file,
                    "layerIndex": layerIndex,
                    "layerID": layer.id.uuidString,
                    "kind": config.kind.rawValue,
                    "scope": scope.rawValue,
                    "force": forceRetrack,
                    "model": report.modelID,
                    "framesTracked": report.framesAnalyzed,
                    "cutsDetected": [],
                    "coverage": coverage,
                    "cacheBytes": report.cacheBytes,
                    "elapsedMilliseconds": report.elapsedMilliseconds,
                ]
                return (result, nil)
            }
            if config.kind == .object {
                guard let existingObjectTrack = config.objectTrack, !existingObjectTrack.keyframes.isEmpty else {
                    throw CLIError.usage("Object mask requires at least one keyframe before tracking.")
                }
                let objectResult: ObjectTrackResult
                do {
                    objectResult = try await resolver.trackObject(
                        config: config,
                        source: source,
                        grade: grade,
                        scope: scope,
                        anchorSourceTime: anchorSourceTime,
                        forceRetrack: forceRetrack
                    )
                } catch let error as ModelStoreError {
                    throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
                }

                var configChanged = false
                if !objectResult.trackedSegmentIDs.isEmpty {
                    var merged = Set(config.trackedSegments)
                    merged.formUnion(objectResult.trackedSegmentIDs)
                    let sorted = Array(merged).sorted { $0.uuidString < $1.uuidString }
                    if config.trackedSegments != sorted {
                        config.trackedSegments = sorted
                        configChanged = true
                    }
                }
                if config.objectTrack?.scope != scope {
                    config.objectTrack?.scope = scope
                    configChanged = true
                }
                if let anchorSourceTime, config.sourceTime != anchorSourceTime {
                    config.sourceTime = anchorSourceTime
                    configChanged = true
                }
                if configChanged {
                    layers[layerIndex].smartMask = config
                }
                let updatedTrack = config.objectTrack ?? existingObjectTrack
                let result: [String: Any] = [
                    "file": file,
                    "layerIndex": layerIndex,
                    "layerID": layer.id.uuidString,
                    "kind": config.kind.rawValue,
                    "scope": scope.rawValue,
                    "force": forceRetrack,
                    "model": objectResult.modelID,
                    "framesTracked": objectResult.framesTracked,
                    "cutsDetected": objectResult.cutsDetected,
                    "coverage": objectResult.coverage.map { ["start": $0.start, "end": $0.end] },
                    "lost": objectResult.lostRanges.map { ["start": $0.start, "end": $0.end] },
                    "cacheBytes": objectResult.cacheBytes,
                    "elapsedMilliseconds": objectResult.elapsedMilliseconds,
                    "objectTrack": objectTrackSummary(updatedTrack, sidecar: objectResult.sidecar),
                ]
                guard original != layers else { return (result, nil) }
                decision.styleLayers = layers
                var next = state
                next.decisions[file] = decision
                next.spreadLinkedLooks(from: state, changedFiles: [file])
                return (result, next)
            }
            let trackResult: MaskTrackResult
            do {
                trackResult = try await resolver.track(
                    config: config,
                    source: source,
                    grade: grade,
                    scope: scope,
                    anchorSourceTime: anchorSourceTime,
                    forceRetrack: forceRetrack
                )
            } catch let error as ModelStoreError {
                throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
            }

            var configChanged = false
            if !trackResult.trackedSegmentIDs.isEmpty {
                var merged = Set(config.trackedSegments)
                merged.formUnion(trackResult.trackedSegmentIDs)
                let sorted = Array(merged).sorted { $0.uuidString < $1.uuidString }
                if config.trackedSegments != sorted {
                    config.trackedSegments = sorted
                    configChanged = true
                }
            }
            if let anchorSourceTime, config.sourceTime != anchorSourceTime {
                config.sourceTime = anchorSourceTime
                configChanged = true
            }
            if configChanged {
                layers[layerIndex].smartMask = config
            }

            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "kind": config.kind.rawValue,
                "scope": scope.rawValue,
                "force": forceRetrack,
                "model": trackResult.modelID,
                "framesTracked": trackResult.framesTracked,
                "cutsDetected": trackResult.cutsDetected,
                "coverage": trackResult.coverage.map { ["start": $0.start, "end": $0.end] },
                "cacheBytes": trackResult.cacheBytes,
                "elapsedMilliseconds": trackResult.elapsedMilliseconds,
            ]
            guard original != layers else { return (result, nil) }
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask track-brush":
            guard GradeEngine.isVideo(source) else {
                throw CLIError.usage("mask track-brush requires a video.")
            }
            let layer = layers[layerIndex]
            guard !layer.strokes.isEmpty else {
                throw CLIError.usage("mask track-brush requires a layer with brush strokes.")
            }
            let scopeRaw = command["scope"] ?? MaskTrackScope.segment.rawValue
            let scopeName = try command.choice(scopeRaw, from: MaskTrackScope.allCases.map(\.rawValue), label: "scope")
            let scope = MaskTrackScope(rawValue: scopeName) ?? .segment
            let anchorSourceTime = try await state.resolveSourceTime(
                command: command, source: source, file: file,
                decision: decision, fallback: layer.smartMask?.sourceTime
            ) ?? 0
            let grade = try decision.grade(library: state.styleURLs)
            let trackStart = ContinuousClock.now
            let brushTrack: BrushMotionTrack
            do {
                brushTrack = try await BrushMotionTracker.trackBrush(
                    strokes: layer.strokes,
                    anchorTime: anchorSourceTime,
                    source: source,
                    timeline: grade.timeline,
                    scope: scope,
                    onProgress: nil
                )
            } catch let error as ModelStoreError {
                throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
            }
            layers[layerIndex].brushTrack = brushTrack
            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "scope": scope.rawValue,
                "anchorTime": brushTrack.anchorTime,
                "keyframes": brushTrack.keyframes.count,
                "brushTrack": try json(brushTrack),
                "elapsedMilliseconds": elapsedMilliseconds(since: trackStart),
            ]
            guard original != layers else { return (result, nil) }
            decision.styleLayers = layers
            var next = state
            next.decisions[file] = decision
            next.spreadLinkedLooks(from: state, changedFiles: [file])
            return (result, next)

        case "mask export":
            let outputPath = WorkspaceState.path(command.arguments[0])
            let outputURL = URL(fileURLWithPath: outputPath)
            guard outputURL.pathExtension.lowercased() == "png" else {
                throw CLIError.usage("mask export requires a .png output path.")
            }
            if command["time"] != nil && !GradeEngine.isVideo(source) {
                throw CLIError.usage("--time requires a video.")
            }
            try Render.requireNewFile(outputURL)
            let layer = layers[layerIndex]
            guard layer.mask == .smart, let config = layer.smartMask else {
                throw CLIError.usage("mask export requires a layer with a smart mask.")
            }
            guard config.kind.isSupported else {
                throw CLIError.failed("E_OPERATION", "Unsupported smart mask kind: \(config.kind.rawValue).")
            }
            let grade = try decision.grade(library: state.styleURLs)
            let (matte, cacheHit) = try await resolveMatte(resolver: resolver, config: config, source: source, grade: grade)

            let requestedEditedTime: Double? = try command["time"].map {
                try command.number($0, in: 0...86_400, label: "time")
            }
            let mappedSourceTime: Double?
            if let editedTime = requestedEditedTime, GradeEngine.isVideo(source) {
                let info = try await GradeEngine.videoInfo(source)
                let timeline = decision.timeline ?? TimelineEdits()
                guard let mapped = timeline.sourceTime(at: editedTime, sourceDuration: info.duration) else {
                    throw CLIError.usage("The requested time falls outside playable video or inside a gap.")
                }
                mappedSourceTime = mapped
            } else {
                mappedSourceTime = matte.frameTime ?? config.sourceTime
            }

            let raw = command["raw"] != nil
            let baseImage: CGImage
            let cacheTag: String
            var usedTrack = false
            var isUncovered = false
            let activeIsEmpty: Bool
            if let editedTime = requestedEditedTime, matte.track != nil {
                if let tracked = matte.resolvedImage(atEditedTime: editedTime, timeline: grade.timeline) {
                    baseImage = tracked.image
                    cacheTag = tracked.cacheTag
                    usedTrack = true
                    activeIsEmpty = isEmptyMatte(tracked.image)
                } else {
                    let empty = try SmartMatteResult.empty(width: matte.image.width, height: matte.image.height)
                    baseImage = empty.image
                    cacheTag = "\(matte.key)#uncovered"
                    activeIsEmpty = true
                    isUncovered = true
                }
            } else if let editedTime = requestedEditedTime,
                      config.kind == .depth,
                      let depthMap = matte.depthMap,
                      let depthTrack = depthMap.track {
                let sourceSeconds = depthMap.mappedSourceTime(atEditedTime: editedTime, timeline: grade.timeline)?.seconds
                    ?? mappedSourceTime
                if let src = sourceSeconds,
                   let trackedDepth = depthTrack.frameWithTag(atSourceTime: CMTime(seconds: src, preferredTimescale: TimelineEdits.timeScale)),
                   let evaluated = DepthKernels.evaluateDepthRangeMask(
                       depthImage: trackedDepth.image,
                       cacheTag: trackedDepth.cacheTag,
                       range: config.depthRange ?? DepthMaskRange()
                   ) {
                    baseImage = evaluated.image
                    cacheTag = evaluated.cacheTag
                    usedTrack = true
                    activeIsEmpty = isEmptyMatte(evaluated.image)
                } else {
                    let empty = try SmartMatteResult.empty(width: matte.image.width, height: matte.image.height)
                    baseImage = empty.image
                    cacheTag = "\(matte.key)#uncovered"
                    activeIsEmpty = true
                    isUncovered = true
                }
            } else if let mapped = mappedSourceTime, requestedEditedTime != nil, GradeEngine.isVideo(source) {
                var timedConfig = config
                timedConfig.sourceTime = mapped
                let (timedMatte, _) = try await resolveMatte(resolver: resolver, config: timedConfig, source: source, grade: grade)
                baseImage = timedMatte.image
                cacheTag = timedMatte.key
                activeIsEmpty = timedMatte.isEmpty
            } else {
                baseImage = matte.image
                cacheTag = matte.key
                activeIsEmpty = matte.isEmpty
            }

            let image: CGImage
            if raw {
                image = baseImage
            } else {
                // Single source of truth with the renderer (Plan 15 C4): refinement, pre-invert
                // brush compositing, invert-last, and the uncovered-vs-empty distinction all come
                // from SmartMaskEvaluator, so `mask export` can never diverge from preview/export.
                let guide: CGImage? = if config.refinement.fineEdges && !isUncovered {
                    try? await loadGuideImage(source: source, grade: grade, sourceTime: mappedSourceTime,
                                              editedTime: requestedEditedTime,
                                              width: baseImage.width, height: baseImage.height)
                } else {
                    nil
                }
                if let evaluated = SmartMaskEvaluator.evaluateCGImage(
                    rawMatte: baseImage,
                    cacheTag: cacheTag,
                    isEmpty: activeIsEmpty,
                    isTrackedUncovered: isUncovered,
                    refinement: config.refinement,
                    strokes: layer.strokes,
                    layerID: layer.id,
                    guide: guide
                ) {
                    image = evaluated.image
                } else {
                    // Uncovered tracked time, or a covered empty matte with nothing painted: the
                    // layer applies nowhere (even inverted), so export the zero matte verbatim and
                    // never resurrect static refinement strokes onto an uncovered frame.
                    image = try SmartMatteResult.empty(width: baseImage.width, height: baseImage.height).image
                }
            }
            let pngData = try SmartMaskResolver.encodePNG(image)
            let folder = try ExportStaging(beside: outputURL)
            defer { folder.finish() }
            let staging = folder.url.appending(path: "matte.png")
            try folder.requireUnused(staging)
            try pngData.write(to: staging, options: .withoutOverwriting)
            try folder.recordWritten(staging)
            _ = try Render.withNewOutput(outputURL) { try folder.publish(staging, to: outputURL) }

            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "output": outputURL.path,
                "width": image.width,
                "height": image.height,
                "raw": raw,
                "cacheHit": cacheHit,
                "tracked": usedTrack,
                "origin": matte.origin.cliName,
                "empty": activeIsEmpty,
                "uncovered": isUncovered,
            ]
            return (result, nil)

        default:
            throw CLIError.usage("Choose a mask command.")
        }
    }

    private static func runObjects(
        _ command: Invocation,
        file: String,
        source: URL,
        decision: Decision,
        state: WorkspaceState,
        resolver: SmartMaskResolver
    ) async throws -> (Any, WorkspaceState?) {
        if command["time"] != nil && !GradeEngine.isVideo(source) {
            throw CLIError.usage("--time requires a video.")
        }
        let minConfidence = try command["min-confidence"].map {
            try command.number($0, in: 0...1, label: "min-confidence")
        } ?? 0.0
        let sourceTime = try await state.resolveSourceTime(
            command: command, source: source, file: file, decision: decision
        )
        let grade = try decision.grade(library: state.styleURLs)
        let detected = try await resolver.detectObjects(
            source: source,
            grade: grade,
            sourceTime: sourceTime,
            minConfidence: minConfidence
        )
        let objectsJSON: [[String: Any]] = detected.enumerated().map { index, object in
            [
                "index": index,
                "label": object.label,
                "confidence": object.confidence,
                "box": [
                    "x": object.bounds.x,
                    "y": object.bounds.y,
                    "width": object.bounds.width,
                    "height": object.bounds.height,
                ],
            ]
        }
        let resolvedTime: Any = (detected.first?.sourceTime ?? sourceTime).map { $0 as Any } ?? NSNull()
        let result: [String: Any] = [
            "file": file,
            "time": resolvedTime,
            "model": objectDetectionModelID,
            "objects": objectsJSON,
        ]
        return (result, nil)
    }

    private static func buildObjectTrack(
        command: Invocation,
        resolver: SmartMaskResolver,
        source: URL,
        grade: Grade,
        sourceTime: Double?
    ) async throws -> ObjectTrackRef {
        let parsed = try await parseObjectSeedKeyframe(
            command: command,
            resolver: resolver,
            source: source,
            grade: grade,
            sourceTime: sourceTime,
            seed: .detectedBox
        )
        let name = command["name"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? parsed.label
        return ObjectTrackRef(
            trackID: UUID(),
            name: name,
            label: parsed.label,
            keyframes: [parsed.keyframe],
            scope: .segment
        )
    }

    private static func parseObjectSeedKeyframe(
        command: Invocation,
        resolver: SmartMaskResolver,
        source: URL,
        grade: Grade,
        sourceTime: Double?,
        seed: ObjectSeedKind
    ) async throws -> (keyframe: ObjectKeyframe, label: String) {
        let seedCount = [command["object"], command["box"], command["seed-point"]].compactMap { $0 }.count
        guard seedCount == 1 else {
            throw CLIError.usage("Object masks require exactly one seed: --object INDEX, --box X,Y,W,H, or --seed-point X,Y.")
        }
        let keyframeTime = sourceTime ?? 0
        let label: String
        let box: ObjectBox
        let keyframePrompts: [SmartMaskPrompt]

        if let rawIndex = command["object"] {
            guard let objectIndex = Int(rawIndex), objectIndex >= 0 else {
                throw CLIError.usage("--object must be a non-negative integer index.")
            }
            let detected = try await resolver.detectObjects(
                source: source,
                grade: grade,
                sourceTime: sourceTime,
                minConfidence: 0
            )
            guard detected.indices.contains(objectIndex) else {
                if detected.isEmpty {
                    throw CLIError.failed(
                        "E_OPERATION",
                        "Object index \(objectIndex) is out of range (0 objects found). Try --box, --seed-point, or another frame."
                    )
                }
                throw CLIError.failed(
                    "E_OPERATION",
                    "Object index \(objectIndex) is out of range (\(detected.count) object\(detected.count == 1 ? "" : "s") found; valid indices: 0...\(detected.count - 1))."
                )
            }
            let chosen = detected[objectIndex]
            label = chosen.label
            box = chosen.bounds
            keyframePrompts = [
                SmartMaskPrompt(
                    kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
                    sourceTime: sourceTime
                )
            ]
        } else if let rawBox = command["box"] {
            box = try parseBox(rawBox)
            label = "Object"
            keyframePrompts = [
                SmartMaskPrompt(
                    kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
                    sourceTime: sourceTime
                )
            ]
        } else if let rawSeedPoint = command["seed-point"] {
            let point = try parseSeedPoint(rawSeedPoint)
            box = seedPointBox(aroundX: point.x, y: point.y)
            label = "Object"
            keyframePrompts = [
                SmartMaskPrompt(
                    kind: .point(x: point.x, y: point.y, positive: true),
                    sourceTime: sourceTime
                ),
                SmartMaskPrompt(
                    kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
                    sourceTime: sourceTime
                ),
            ]
        } else {
            throw CLIError.usage("Object masks require exactly one seed: --object INDEX, --box X,Y,W,H, or --seed-point X,Y.")
        }

        let keyframe = ObjectKeyframe(
            sourceTime: keyframeTime,
            seed: seed,
            prompts: keyframePrompts,
            bounds: box
        )
        return (keyframe, label)
    }

    private static func upsertObjectKeyframe(
        _ keyframe: ObjectKeyframe,
        into existing: [ObjectKeyframe]
    ) -> [ObjectKeyframe] {
        let tolerance = max(0.005, ObjectTrackRef.minimumKeyframeTimeSpacing * 2)
        var updated = existing.filter { abs($0.sourceTime - keyframe.sourceTime) > tolerance }
        updated.append(keyframe)
        updated.sort { $0.sourceTime < $1.sourceTime }
        while updated.count > ObjectTrackRef.maximumKeyframes {
            if let farthestIndex = updated.indices.max(by: {
                abs(updated[$0].sourceTime - keyframe.sourceTime) < abs(updated[$1].sourceTime - keyframe.sourceTime)
            }) {
                updated.remove(at: farthestIndex)
            } else {
                break
            }
        }
        return updated
    }

    private static func objectTrackSummary(
        _ track: ObjectTrackRef,
        sidecar: ObjectTrackSidecar? = nil
    ) -> [String: Any] {
        var summary: [String: Any] = [
            "name": track.name,
            "label": track.label,
            "trackID": track.trackID.uuidString,
            "keyframes": track.keyframes.map(\.sourceTime),
            "scope": track.scope.rawValue,
        ]
        if let sidecar {
            summary["coverage"] = sidecar.coverageRanges.map { ["start": $0.start, "end": $0.end] }
            summary["lost"] = sidecar.lostRanges.map { ["start": $0.start, "end": $0.end] }
        }
        return summary
    }

    private static func seedPointBox(aroundX x: Double, y: Double) -> ObjectBox {
        let half = seedPointBoxSize * 0.5
        let minX = max(0.0, x - half)
        let maxX = min(1.0, x + half)
        let minY = max(0.0, y - half)
        let maxY = min(1.0, y + half)
        return ObjectBox(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func parseBox(_ rawBox: String) throws -> ObjectBox {
        let parts = rawBox.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 4,
              let x = Double(parts[0]), let y = Double(parts[1]),
              let w = Double(parts[2]), let h = Double(parts[3]) else {
            throw CLIError.usage("--box takes X,Y,W,H normalized coordinates in 0...1.")
        }
        let box = ObjectBox(x: x, y: y, width: w, height: h)
        guard box.isValid else {
            throw CLIError.usage("--box coordinates must be within 0...1 with positive width and height inside frame.")
        }
        return box
    }

    private static func parseSeedPoint(_ raw: String) throws -> (x: Double, y: Double) {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2,
              let x = Double(parts[0]), let y = Double(parts[1]),
              x.isFinite, y.isFinite,
              (0.0...1.0).contains(x), (0.0...1.0).contains(y) else {
            throw CLIError.usage("--seed-point takes X,Y normalized coordinates in 0...1.")
        }
        return (x, y)
    }

    private static func resolveMatte(
        resolver: SmartMaskResolver,
        config: SmartMaskConfig,
        source: URL,
        grade: Grade
    ) async throws -> (matte: SmartMatte, cacheHit: Bool) {
        do {
            return try await resolver.matteStatus(for: config, source: source, grade: grade)
        } catch let error as ModelStoreError {
            throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
        }
    }

    private static func isEmptyMatte(_ image: CGImage) -> Bool {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return true }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { dst -> Bool in
            guard let context = CGContext(
                data: dst.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard ok else { return false }
        return SmartMatteResult.measure(gray8: pixels).isEmpty
    }

    private static func loadGuideImage(
        source: URL, grade: Grade, sourceTime: Double?, editedTime: Double?, width: Int, height: Int
    ) async throws -> CGImage? {
        let engine = GradeEngine(context: SharedCIContexts.working)
        let preparedGrade = try await engine.preparedGrade(for: source, with: grade)
        let rawCI: CIImage
        if GradeEngine.isVideo(source) {
            let scrubber = VideoScrubber(source: source, longEdge: max(width, height), input: preparedGrade.input.supported(for: source))
            rawCI = try await scrubber.frame(at: sourceTime ?? 0, precision: .exact).image
        } else {
            rawCI = try engine.openStill(source, preview: true, lensCorrection: preparedGrade.geometry.rawLensCorrection,
                                         input: preparedGrade.input.supported(for: source))
        }
        let preStyle = engine.preStyleImage(rawCI, with: preparedGrade, at: editedTime)
        return MaskEdgeRefinement.makeGuideImage(from: preStyle, width: width, height: height)
    }

    private static func parsePrompts(command: Invocation, sourceTime: Double?) throws -> [SmartMaskPrompt] {
        var prompts: [SmartMaskPrompt] = []
        for rawPoint in command.values("point") {
            prompts.append(try parseSinglePoint(rawPoint, sourceTime: sourceTime))
        }
        if let rawList = command["points"] {
            let items = rawList.split(separator: ";", omittingEmptySubsequences: true)
            guard !items.isEmpty else {
                throw CLIError.usage("--points takes semicolon-separated X,Y,+|- entries (e.g. 0.5,0.5,+;0.1,0.8,-).")
            }
            for item in items {
                prompts.append(try parseSinglePoint(String(item), sourceTime: sourceTime))
            }
        }
        if let rawBox = command["box"] {
            let box = try parseBox(rawBox)
            let prompt = SmartMaskPrompt(
                kind: .box(x: box.x, y: box.y, width: box.width, height: box.height),
                sourceTime: sourceTime
            )
            guard prompt.isValid else {
                throw CLIError.usage("--box coordinates must be within 0...1 with positive width and height inside frame.")
            }
            prompts.append(prompt)
        }
        let tokens = prompts.reduce(0) { $0 + $1.tokenCount }
        guard tokens <= SmartMaskPrompt.maximumTokens else {
            throw CLIError.usage("Smart mask prompts exceed the \(SmartMaskPrompt.maximumTokens)-token limit.")
        }
        return prompts
    }

    private static func parseSinglePoint(_ raw: String, sourceTime: Double?) throws -> SmartMaskPrompt {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2 || parts.count == 3,
              let x = Double(parts[0]), let y = Double(parts[1]) else {
            throw CLIError.usage("Point must be formatted as X,Y,+ or X,Y,- (normalized 0...1).")
        }
        let positive: Bool
        if parts.count == 2 {
            positive = true
        } else {
            switch parts[2].lowercased() {
            case "+", "pos", "positive", "1", "true": positive = true
            case "-", "neg", "negative", "0", "false": positive = false
            default:
                throw CLIError.usage("Point sign must be + or -.")
            }
        }
        let prompt = SmartMaskPrompt(kind: .point(x: x, y: y, positive: positive), sourceTime: sourceTime)
        guard prompt.isValid else {
            throw CLIError.usage("Point coordinates must be finite numbers between 0 and 1.")
        }
        return prompt
    }

    private static func resolveLayerIndex(_ raw: String, in layers: [StyleLayerDecision]) throws -> Int {
        if let id = UUID(uuidString: raw) {
            guard let index = layers.firstIndex(where: { $0.id == id }) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer ID.")
            }
            return index
        }
        if let index = Int(raw) {
            guard layers.indices.contains(index) else {
                throw CLIError.failed("E_LOOK", "Choose an existing style layer index.")
            }
            return index
        }
        throw CLIError.usage("Layer must be a style layer UUID or zero-based index.")
    }

    private static func parsePersonInstances(_ raw: String) throws -> [Int] {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= SmartMaskConfig.maximumInstances else {
            throw CLIError.usage("--person takes 1 to \(SmartMaskConfig.maximumInstances) comma-separated indices (1–\(SmartMaskConfig.maximumInstances)).")
        }
        var parsed: [Int] = []
        for part in parts {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard let value = Int(trimmed), (1...SmartMaskConfig.maximumInstances).contains(value) else {
                throw CLIError.usage("Each --person index must be an integer between 1 and \(SmartMaskConfig.maximumInstances).")
            }
            parsed.append(value)
        }
        let sorted = Array(Set(parsed)).sorted()
        guard sorted.count == parsed.count else {
            throw CLIError.usage("--person indices must be distinct.")
        }
        return sorted
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let duration = start.duration(to: .now)
        let ms = Double(duration.components.seconds) * 1000.0 + Double(duration.components.attoseconds) / 1e15
        return max(0, Int(ms.rounded()))
    }
}
