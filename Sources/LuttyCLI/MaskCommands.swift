import CoreGraphics
import Foundation
import LuttyCore

enum MaskCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        var decision = state.decision(file)
        let original = decision.styleLayers ?? []
        var layers = original

        guard let layerRaw = command["layer"] else {
            throw CLIError.usage("Specify a style layer with --layer ID|INDEX.")
        }
        let layerIndex = try resolveLayerIndex(layerRaw, in: layers)
        let resolver = SmartMaskResolver.override ?? .live

        switch command.command.id {
        case "mask status":
            let layer = layers[layerIndex]
            if layer.mask == .smart, let config = layer.smartMask {
                let grade = try decision.grade(library: state.styleURLs)
                let cached = await resolver.cachedMatte(for: config, source: source, grade: grade)
                let result: [String: Any] = [
                    "file": file,
                    "layerIndex": layerIndex,
                    "layerID": layer.id.uuidString,
                    "mask": layer.mask.rawValue,
                    "kind": config.kind.rawValue,
                    "smartMask": try json(config),
                    "cached": cached != nil,
                    "instanceCount": cached.map { $0.instanceCount as Any } ?? NSNull(),
                    "coverage": cached.map { $0.coverage as Any } ?? NSNull(),
                    "empty": cached.map { $0.isEmpty as Any } ?? NSNull(),
                    "model": cached.map { $0.modelID as Any } ?? NSNull(),
                    "sourceTime": (cached?.frameTime ?? config.sourceTime).map { $0 as Any } ?? NSNull(),
                ]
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
            return (result, next)

        case "mask set":
            guard let kindRaw = command["kind"] else {
                throw CLIError.usage("Specify a mask kind with --kind whole|subject|person|click|brush.")
            }
            let kind = try command.choice(kindRaw, from: StyleMaskChoice.allCases.map(\.rawValue), label: "kind")
            if kind == "click" {
                throw CLIError.pending("mask.click")
            }

            let invert = command["invert"] != nil
            let isSmart = kind == "subject" || kind == "person"
            if command["person"] != nil && kind != "person" {
                throw CLIError.usage("--person applies only to person masks.")
            }
            if !isSmart && (command["feather"] != nil || command["expand"] != nil) {
                throw CLIError.usage("--feather and --expand apply only to smart masks.")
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
                return (result, next)
            }

            let instances = try command["person"].map(parsePersonInstances)
            let feather = try command["feather"].map {
                try command.number($0, in: SmartMaskRefinement.featherRange, label: "feather")
            } ?? 0.0
            let expand = try command["expand"].map {
                try command.number($0, in: SmartMaskRefinement.expandRange, label: "expand")
            } ?? 0.0

            let sourceTime: Double?
            if GradeEngine.isVideo(source) {
                let info = try await GradeEngine.videoInfo(source)
                let timeline = decision.timeline ?? TimelineEdits()
                if let rawTime = command["time"] {
                    let editedTime = try command.number(rawTime, in: 0...86_400, label: "time")
                    guard let mapped = timeline.sourceTime(at: editedTime, sourceDuration: info.duration) else {
                        throw CLIError.usage("The requested time falls outside playable video or inside a gap.")
                    }
                    sourceTime = mapped
                } else {
                    let editedTime = file == state.current ? state.transport.time : 0
                    sourceTime = timeline.sourceTime(at: editedTime, sourceDuration: info.duration)
                        ?? timeline.segments(sourceDuration: info.duration).first(where: { !$0.isGap })?.sourceStart
                        ?? 0
                }
            } else {
                sourceTime = nil
            }

            let smartKind = SmartMaskKind(rawValue: kind)
            let config = SmartMaskConfig(
                kind: smartKind,
                instances: instances,
                sourceTime: sourceTime,
                refinement: SmartMaskRefinement(invert: invert, feather: feather, expand: expand)
            )
            SmartMaskEditing.apply(config, to: &layers[layerIndex])
            do { try SmartMaskEditing.validate(layers[layerIndex]) }
            catch { throw CLIError.usage(error.localizedDescription) }

            let grade = try decision.grade(library: state.styleURLs)
            let (matte, cacheHit) = try await resolver.matteStatus(for: config, source: source, grade: grade)
            let elapsed = elapsedMilliseconds(since: start)
            let layer = layers[layerIndex]
            let result: [String: Any] = [
                "file": file,
                "layerIndex": layerIndex,
                "layerID": layer.id.uuidString,
                "kind": smartKind.rawValue,
                "model": matte.modelID,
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
            return (result, next)

        case "mask export":
            let outputPath = WorkspaceState.path(command.arguments[0])
            let outputURL = URL(fileURLWithPath: outputPath)
            guard outputURL.pathExtension.lowercased() == "png" else {
                throw CLIError.usage("mask export requires a .png output path.")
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
            let (matte, cacheHit) = try await resolver.matteStatus(for: config, source: source, grade: grade)
            let raw = command["raw"] != nil
            let image: CGImage
            if raw || matte.isEmpty {
                image = matte.image
            } else {
                guard let refined = SmartMatteRefinement.refined(matte, config.refinement) else {
                    throw CLIError.failed("E_OPERATION", "Could not refine the smart matte for export.")
                }
                image = refined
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
                "empty": matte.isEmpty,
            ]
            return (result, nil)

        default:
            throw CLIError.usage("Choose a mask command.")
        }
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
