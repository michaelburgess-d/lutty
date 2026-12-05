import CoreImage
import Foundation
import LuttyCore

enum RetouchCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        let isVideo = GradeEngine.isVideo(source)
        let id = command.command.id
        var decision = state.decision(file)
        let originalSpots = decision.retouch ?? []
        let originalOps = decision.retouchOperations ?? []
        var spots = originalSpots
        var operations = originalOps
        var result: [String: Any] = [:]

        switch id {
        case "picture retouch list":
            break

        case "picture retouch clear":
            spots = []
            operations = []

        case "picture retouch remove":
            let rawID = command.arguments[0]
            if let spotIndex = optionalIndex(of: rawID, in: spots) {
                spots.remove(at: spotIndex)
            } else if let opIndex = optionalIndex(of: rawID, in: operations) {
                operations.remove(at: opIndex)
            } else {
                throw CLIError.failed("E_RETOUCH", "Choose an existing retouch spot or operation ID.")
            }

        case "picture retouch add":
            guard GradeEngine.isStill(source) else { throw CLIError.usage("Choose a still image to retouch.") }
            guard spots.count < RetouchSpot.maximumCount else {
                throw CLIError.usage("This image has reached its limit of \(RetouchSpot.maximumCount) retouch spots.")
            }
            let spot = try makeSpot(command, source: source, decision: decision, previous: nil, avoiding: spots)
            spots.append(spot)
            result["spot"] = try json(spot)
            result["source"] = [spot.center.x + spot.sourceOffset.x, spot.center.y + spot.sourceOffset.y]

        case "picture retouch set":
            let rawID = command.arguments[0]
            if let spotIndex = optionalIndex(of: rawID, in: spots) {
                guard GradeEngine.isStill(source) else { throw CLIError.usage("Choose a still image to retouch.") }
                try rejectInapplicableFlags(
                    ["hardness", "flow", "visible", "strength", "start", "end"],
                    in: command,
                    target: "retouch spots"
                )
                let previous = spots[spotIndex]
                let spot = try makeSpot(
                    command,
                    source: source,
                    decision: decision,
                    previous: previous,
                    avoiding: spots.filter { $0.id != previous.id }
                )
                spots[spotIndex] = spot
                result["spot"] = try json(spot)
                result["source"] = [spot.center.x + spot.sourceOffset.x, spot.center.y + spot.sourceOffset.y]
            } else if let opIndex = optionalIndex(of: rawID, in: operations) {
                let updated = try updateOperation(operations[opIndex], command: command, isVideo: isVideo)
                operations[opIndex] = updated
                result["operation"] = try json(updated)
            } else {
                throw CLIError.failed("E_RETOUCH", "Choose an existing retouch spot or operation ID.")
            }

        case "picture retouch add-stroke":
            guard operations.count < RetouchOperation.maximumCount else {
                throw CLIError.usage("This media item has reached its limit of \(RetouchOperation.maximumCount) retouch operations.")
            }
            var stroke = try makeStroke(command, isDirectBrush: false, isVideo: isVideo)
            if stroke.tool == .spotHeal, stroke.sourceOffset == nil {
                let engine = GradeEngine()
                let image = try await openSourceImage(source: source, decision: decision, state: state, engine: engine)
                if let resolved = RetouchBrushEngine.resolveSpotHealOffset(
                    for: stroke, in: image, engine: engine, avoidingSpots: spots
                ) {
                    stroke.sourceOffset = resolved
                    if let first = stroke.points.first {
                        stroke.sourceOrigin = CGPoint(x: first.x + Double(resolved.x), y: first.y + Double(resolved.y))
                    }
                    try stroke.validate()
                }
            }
            let op = RetouchOperation.stroke(stroke)
            operations.append(op)
            result["operation"] = try json(op)

        case "picture retouch add-brush":
            guard operations.count < RetouchOperation.maximumCount else {
                throw CLIError.usage("This media item has reached its limit of \(RetouchOperation.maximumCount) retouch operations.")
            }
            let stroke = try makeStroke(command, isDirectBrush: true, isVideo: isVideo)
            let op = RetouchOperation.stroke(stroke)
            operations.append(op)
            result["operation"] = try json(op)

        case "picture retouch add-patch":
            guard operations.count < RetouchOperation.maximumCount else {
                throw CLIError.usage("This media item has reached its limit of \(RetouchOperation.maximumCount) retouch operations.")
            }
            let patch = try makePatch(command, isVideo: isVideo)
            let op = RetouchOperation.patch(patch)
            operations.append(op)
            result["operation"] = try json(op)

        case "picture retouch find-dust":
            let sensitivity = try command["sensitivity"].map {
                try command.number($0, in: 0...1, label: "sensitivity")
            } ?? 0.5
            let maxResults = try command["max"].map {
                try command.integer($0, in: 1...RetouchOperation.maximumCount, label: "max")
            } ?? 32
            let engine = GradeEngine()
            let image = try await openSourceImage(source: source, decision: decision, state: state, engine: engine)
            let candidates = try RetouchDustDetector.detect(
                in: image,
                sensitivity: sensitivity,
                maxResults: maxResults,
                avoiding: spots,
                engine: engine
            )
            result["candidates"] = try json(candidates)
            if command["accept"] != nil {
                var accepted: [RetouchOperation] = []
                for candidate in candidates {
                    if operations.count >= RetouchOperation.maximumCount { break }
                    let clampedRadius = min(RetouchStroke.radiusRange.upperBound,
                                            max(RetouchStroke.radiusRange.lowerBound, candidate.radius))
                    var offset = candidate.sourceOffset
                    var origin: CGPoint?
                    if let off = offset, off.x.isFinite, off.y.isFinite, off != .zero,
                       (-1...1).contains(off.x), (-1...1).contains(off.y) {
                        origin = CGPoint(x: candidate.center.x + off.x, y: candidate.center.y + off.y)
                    } else {
                        offset = nil
                        origin = nil
                    }
                    guard let stroke = try? RetouchStroke(
                        tool: .spotHeal,
                        points: [RetouchPoint(point: candidate.center)],
                        radius: clampedRadius,
                        hardness: 0.6,
                        sourceOrigin: origin,
                        sourceOffset: offset
                    ) else { continue }
                    let op = RetouchOperation.stroke(stroke)
                    operations.append(op)
                    accepted.append(op)
                }
                result["accepted"] = accepted.count
            } else {
                result["accepted"] = 0
            }

        default:
            throw CLIError.usage("Choose a retouch command.")
        }

        result["spots"] = try json(spots)
        result["operations"] = try json(operations)
        guard spots != originalSpots || operations != originalOps else { return (result, nil) }
        decision.retouch = spots.isEmpty ? nil : spots
        decision.retouchOperations = operations.isEmpty ? nil : operations
        var next = state
        next.decisions[file] = decision
        return (result, next)
    }

    // MARK: - Helpers

    private static func optionalIndex(of argument: String, in spots: [RetouchSpot]) -> Int? {
        guard let id = UUID(uuidString: argument) else { return nil }
        return spots.firstIndex(where: { $0.id == id })
    }

    private static func optionalIndex(of argument: String, in operations: [RetouchOperation]) -> Int? {
        guard let id = UUID(uuidString: argument) else { return nil }
        return operations.firstIndex(where: { $0.id == id })
    }

    private static func openSourceImage(
        source: URL,
        decision: Decision,
        state: WorkspaceState,
        engine: GradeEngine
    ) async throws -> CIImage {
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        if GradeEngine.isStill(source) {
            return try engine.openStill(source, lensCorrection: decision.geometry?.rawLensCorrection ?? true, input: input)
        }
        let grade = try decision.grade(library: state.styleURLs)
        let frame = try await engine.editedVideoFrameWithOwner(from: source, at: state.transport.time, with: grade)
        return frame.image
    }

    private static func rejectInapplicableFlags(_ flags: [String], in command: Invocation, target: String) throws {
        for flag in flags where command[flag] != nil {
            throw CLIError.usage("--\(flag) is not supported for \(target).")
        }
    }

    private static func makeStroke(_ command: Invocation, isDirectBrush: Bool, isVideo: Bool) throws -> RetouchStroke {
        guard let rawTool = command["tool"] else {
            throw CLIError.usage("Provide --tool.")
        }
        guard let tool = RetouchToolKind(cliName: rawTool) else {
            throw CLIError.usage("Unknown retouch tool \(rawTool).")
        }
        if isDirectBrush {
            guard tool.isDirectBrush else {
                throw CLIError.usage("add-brush expects dodge, burn, sponge, smooth, sharpen, blur, clarity, or red-eye.")
            }
        } else {
            guard tool == .spotHeal || tool == .heal || tool == .clone else {
                throw CLIError.usage("add-stroke expects spot-heal, heal, or clone.")
            }
        }
        guard let pointsRaw = command["points"] else {
            throw CLIError.usage("Provide --points as a JSON array.")
        }
        let points = try parsePoints(pointsRaw)
        guard !points.isEmpty else { throw CLIError.usage("Provide at least one point in --points.") }

        let radius = try command["radius"].map {
            try command.number($0, in: RetouchStroke.radiusRange, label: "radius")
        } ?? (isDirectBrush ? 0.03 : 0.025)
        let hardness = try command["hardness"].map {
            try command.number($0, in: 0...1, label: "hardness")
        } ?? (isDirectBrush ? 0.5 : 0.6)
        let spacing = try command["spacing"].map {
            try command.number($0, in: RetouchStroke.spacingRange, label: "spacing")
        } ?? 0.15
        let opacity = try command["opacity"].map {
            try command.number($0, in: 0...1, label: "opacity")
        } ?? 1.0
        let flow = try command["flow"].map {
            try command.number($0, in: 0...1, label: "flow")
        } ?? 1.0
        let aligned = try command["aligned"].map { try parseBool($0, label: "aligned") } ?? true
        let blendMode: RetouchBlendMode
        if let rawBlend = command["blend"] {
            guard let parsed = RetouchBlendMode(rawValue: rawBlend.lowercased()) else {
                throw CLIError.usage("Choose normal or replace for --blend.")
            }
            blendMode = parsed
        } else {
            blendMode = .normal
        }

        let sourceScale = try command["source-scale"].map {
            try command.number($0, in: RetouchSourceTransform.scaleRange, label: "source-scale")
        } ?? 1.0
        let sourceRotation = try command["source-rotation"].map {
            try command.number($0, in: RetouchSourceTransform.rotationRange, label: "source-rotation")
        } ?? 0.0
        let flipHorizontal = try command["flip-horizontal"].map { try parseBool($0, label: "flip-horizontal") } ?? false
        let flipVertical = try command["flip-vertical"].map { try parseBool($0, label: "flip-vertical") } ?? false

        guard (command["source-x"] == nil) == (command["source-y"] == nil) else {
            throw CLIError.usage("Give both --source-x and --source-y.")
        }
        if (command["source-x"] != nil || command["source-y"] != nil) && !tool.usesDonor {
            throw CLIError.usage("\(tool.title) does not use a donor source (--source-x/--source-y).")
        }
        var sourceOrigin: CGPoint?
        var sourceOffset: CGPoint?
        if let rawSX = command["source-x"], let rawSY = command["source-y"] {
            let sx = try command.number(rawSX, in: 0...1, label: "source-x")
            let sy = try command.number(rawSY, in: 0...1, label: "source-y")
            sourceOrigin = CGPoint(x: sx, y: sy)
            sourceOffset = CGPoint(x: sx - points[0].x, y: sy - points[0].y)
        }

        let toneRange: RetouchToneRange
        if let rawRange = command["range"] {
            guard let parsed = RetouchToneRange(rawValue: rawRange.lowercased()) else {
                throw CLIError.usage("Choose shadows, midtones, or highlights for --range.")
            }
            toneRange = parsed
        } else {
            toneRange = .midtones
        }
        let polarity: RetouchSpongePolarity
        if let rawPol = command["polarity"] {
            guard let parsed = RetouchSpongePolarity(rawValue: rawPol.lowercased()) else {
                throw CLIError.usage("Choose saturate or desaturate for --polarity.")
            }
            polarity = parsed
        } else {
            polarity = .saturate
        }
        let strength = try command["strength"].map {
            try command.number($0, in: 0...1, label: "strength")
        } ?? 0.5
        let protectTones = try command["protect-tones"].map { try parseBool($0, label: "protect-tones") } ?? true

        if !isVideo, command["start"] != nil || command["end"] != nil {
            throw CLIError.usage("Retouch --start and --end time ranges require a video.")
        }
        let start = try command["start"].map { try command.number($0, in: 0...86_400, label: "start") }
        let end = try command["end"].map { try command.number($0, in: 0...86_400, label: "end") }

        do {
            return try RetouchStroke(
                tool: tool,
                points: points,
                radius: radius,
                hardness: hardness,
                spacing: spacing,
                opacity: opacity,
                flow: flow,
                aligned: aligned,
                blendMode: blendMode,
                sourceOrigin: sourceOrigin,
                sourceOffset: sourceOffset,
                sourceScale: sourceScale,
                sourceRotation: sourceRotation,
                flipHorizontal: flipHorizontal,
                flipVertical: flipVertical,
                toneRange: toneRange,
                polarity: polarity,
                strength: strength,
                protectTones: protectTones,
                visible: true,
                start: start,
                end: end
            )
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private static func makePatch(_ command: Invocation, isVideo: Bool) throws -> RetouchPatch {
        guard let contourRaw = command["contour"] else {
            throw CLIError.usage("Provide --contour as a JSON array of [x, y] vertices.")
        }
        let contour = try parseContour(contourRaw)
        guard let rawSX = command["source-x"], let rawSY = command["source-y"] else {
            throw CLIError.usage("Provide both --source-x and --source-y for add-patch.")
        }
        let sx = try command.number(rawSX, in: 0...1, label: "source-x")
        let sy = try command.number(rawSY, in: 0...1, label: "source-y")

        let count = Double(max(1, contour.count))
        let cx = contour.reduce(0.0) { $0 + Double($1.x) } / count
        let cy = contour.reduce(0.0) { $0 + Double($1.y) } / count
        let offset = CGPoint(x: sx - cx, y: sy - cy)

        let mode: RetouchPatchMode
        if let rawMode = command["mode"] {
            guard let parsed = RetouchPatchMode(cliName: rawMode) else {
                throw CLIError.usage("Choose source-to-dest or dest-to-source for --mode.")
            }
            mode = parsed
        } else {
            mode = .sourceToDestination
        }
        let feather = try command["feather"].map { try command.number($0, in: 0...1, label: "feather") } ?? 0.15
        let opacity = try command["opacity"].map { try command.number($0, in: 0...1, label: "opacity") } ?? 1.0
        if !isVideo, command["start"] != nil || command["end"] != nil {
            throw CLIError.usage("Retouch --start and --end time ranges require a video.")
        }
        let start = try command["start"].map { try command.number($0, in: 0...86_400, label: "start") }
        let end = try command["end"].map { try command.number($0, in: 0...86_400, label: "end") }

        do {
            return try RetouchPatch(
                contour: contour,
                sourceOffset: offset,
                mode: mode,
                feather: feather,
                opacity: opacity,
                visible: true,
                start: start,
                end: end
            )
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
    }

    private static func updateOperation(_ operation: RetouchOperation, command: Invocation, isVideo: Bool) throws -> RetouchOperation {
        var updated = operation
        guard (command["source-x"] == nil) == (command["source-y"] == nil) else {
            throw CLIError.usage("Give both --source-x and --source-y.")
        }
        if !isVideo, command["start"] != nil || command["end"] != nil {
            throw CLIError.usage("Retouch --start and --end time ranges require a video.")
        }

        switch updated {
        case .stroke(var stroke):
            try rejectInapplicableFlags(["x", "y", "mode", "feather"], in: command, target: "retouch strokes")
            if !stroke.tool.usesDonor {
                try rejectInapplicableFlags(["source-x", "source-y"], in: command, target: "\(stroke.tool.title) strokes")
            }
            if !stroke.tool.isDirectBrush {
                try rejectInapplicableFlags(["strength"], in: command, target: "\(stroke.tool.title) strokes")
            }
            if let rawOpacity = command["opacity"] {
                stroke.opacity = try command.number(rawOpacity, in: 0...1, label: "opacity")
            }
            if let rawVisible = command["visible"] {
                stroke.visible = try parseBool(rawVisible, label: "visible")
            }
            if let rawStart = command["start"] {
                stroke.start = try command.number(rawStart, in: 0...86_400, label: "start")
            }
            if let rawEnd = command["end"] {
                stroke.end = try command.number(rawEnd, in: 0...86_400, label: "end")
            }
            if let rawRadius = command["radius"] {
                stroke.radius = try command.number(rawRadius, in: RetouchStroke.radiusRange, label: "radius")
            }
            if let rawHardness = command["hardness"] {
                stroke.hardness = try command.number(rawHardness, in: 0...1, label: "hardness")
            }
            if let rawFlow = command["flow"] {
                stroke.flow = try command.number(rawFlow, in: 0...1, label: "flow")
            }
            if let rawStrength = command["strength"] {
                stroke.strength = try command.number(rawStrength, in: 0...1, label: "strength")
            }
            if let rawSX = command["source-x"], let rawSY = command["source-y"], let first = stroke.points.first {
                let sx = try command.number(rawSX, in: 0...1, label: "source-x")
                let sy = try command.number(rawSY, in: 0...1, label: "source-y")
                stroke.sourceOrigin = CGPoint(x: sx, y: sy)
                stroke.sourceOffset = CGPoint(x: sx - first.x, y: sy - first.y)
            }
            updated = .stroke(stroke)

        case .patch(var patch):
            try rejectInapplicableFlags(
                ["x", "y", "mode", "radius", "hardness", "flow", "strength"],
                in: command,
                target: "retouch patches"
            )
            if let rawOpacity = command["opacity"] {
                patch.opacity = try command.number(rawOpacity, in: 0...1, label: "opacity")
            }
            if let rawVisible = command["visible"] {
                patch.visible = try parseBool(rawVisible, label: "visible")
            }
            if let rawStart = command["start"] {
                patch.start = try command.number(rawStart, in: 0...86_400, label: "start")
            }
            if let rawEnd = command["end"] {
                patch.end = try command.number(rawEnd, in: 0...86_400, label: "end")
            }
            if let rawFeather = command["feather"] {
                patch.feather = try command.number(rawFeather, in: 0...1, label: "feather")
            }
            if let rawSX = command["source-x"], let rawSY = command["source-y"] {
                let sx = try command.number(rawSX, in: 0...1, label: "source-x")
                let sy = try command.number(rawSY, in: 0...1, label: "source-y")
                let c = patch.centroid
                patch.sourceOffset = CGPoint(x: sx - Double(c.x), y: sy - Double(c.y))
            }
            updated = .patch(patch)

        case .spot(var spot):
            try rejectInapplicableFlags(
                ["x", "y", "mode", "hardness", "flow", "strength", "start", "end"],
                in: command,
                target: "retouch spot operations"
            )
            if let rawOpacity = command["opacity"] {
                spot.opacity = try command.number(rawOpacity, in: 0...1, label: "opacity")
            }
            if let rawVisible = command["visible"] {
                let vis = try parseBool(rawVisible, label: "visible")
                if !vis { spot.opacity = 0 } else if spot.opacity == 0 { spot.opacity = 1 }
            }
            if let rawRadius = command["radius"] {
                spot.radius = try command.number(rawRadius, in: RetouchSpot.radiusRange, label: "radius")
            }
            if let rawFeather = command["feather"] {
                spot.feather = try command.number(rawFeather, in: 0...1, label: "feather")
            }
            if let rawSX = command["source-x"], let rawSY = command["source-y"] {
                let sx = try command.number(rawSX, in: 0...1, label: "source-x")
                let sy = try command.number(rawSY, in: 0...1, label: "source-y")
                spot.sourceOffset = CGPoint(x: sx - Double(spot.center.x), y: sy - Double(spot.center.y))
            }
            updated = .spot(spot)
        }

        do {
            try updated.validate()
        } catch {
            throw CLIError.usage(error.localizedDescription)
        }
        return updated
    }

    private static func parsePoints(_ raw: String) throws -> [RetouchPoint] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CLIError.usage("Points must be a JSON array of [x, y] pairs or {x, y} objects.")
        }
        return try object.map { item in
            if let pair = item as? [Any], pair.count == 2 || pair.count == 3,
               let x = jsonDouble(pair[0]), let y = jsonDouble(pair[1]) {
                let pressure = pair.count == 3 ? (jsonDouble(pair[2]) ?? 1.0) : 1.0
                return RetouchPoint(x: x, y: y, pressure: pressure)
            }
            if let dict = item as? [String: Any],
               let x = dict["x"].flatMap(jsonDouble),
               let y = dict["y"].flatMap(jsonDouble) {
                let pressure = dict["pressure"].flatMap(jsonDouble) ?? 1.0
                return RetouchPoint(x: x, y: y, pressure: pressure)
            }
            throw CLIError.usage("Each point must be [x, y], [x, y, pressure], or {x, y, pressure?}.")
        }
    }

    private static func parseContour(_ raw: String) throws -> [CGPoint] {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [Any] else {
            throw CLIError.usage("Contour must be a JSON array of [x, y] vertices.")
        }
        return try object.map { item in
            if let pair = item as? [Any], pair.count == 2,
               let x = jsonDouble(pair[0]), let y = jsonDouble(pair[1]) {
                return CGPoint(x: x, y: y)
            }
            if let dict = item as? [String: Any],
               let x = dict["x"].flatMap(jsonDouble),
               let y = dict["y"].flatMap(jsonDouble) {
                return CGPoint(x: x, y: y)
            }
            throw CLIError.usage("Each contour vertex must be [x, y] or {x, y}.")
        }
    }

    private static func jsonDouble(_ value: Any) -> Double? {
        if value is Bool { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let d = number.doubleValue
        return d.isFinite ? d : nil
    }

    private static func parseBool(_ raw: String, label: String) throws -> Bool {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "true", "yes", "on", "1": true
        case "false", "no", "off", "0": false
        default: throw CLIError.usage("\(label) must be true or false.")
        }
    }

    private static func makeSpot(_ command: Invocation, source: URL, decision: Decision, previous: RetouchSpot?,
                                 avoiding: [RetouchSpot]) throws -> RetouchSpot {
        let x = try number(command, "x", fallback: previous.map { Double($0.center.x) }, range: 0...1)
        let y = try number(command, "y", fallback: previous.map { Double($0.center.y) }, range: 0...1)
        let center = CGPoint(x: x, y: y)
        let radius = try number(command, "radius", fallback: previous?.radius, range: RetouchSpot.radiusRange)
        let feather = try number(command, "feather", fallback: previous?.feather ?? 0.4, range: 0...1)
        let opacity = try number(command, "opacity", fallback: previous?.opacity ?? 1, range: 0...1)
        let mode = try command["mode"].map { raw in
            guard let selected = RetouchSpot.Mode(rawValue: raw) else { throw CLIError.usage("Choose heal or clone.") }
            return selected
        } ?? previous?.mode ?? .heal
        guard (command["source-x"] == nil) == (command["source-y"] == nil) else {
            throw CLIError.usage("Give both --source-x and --source-y.")
        }
        guard let revision = UnifyFileFingerprint.resolved(source) else {
            throw CLIError.failed("E_MEDIA", "Could not read the source image.")
        }
        let engine = GradeEngine()
        let input = InputProfile(rawValue: decision.input)?.supported(for: source) ?? .display
        let image = try engine.openStill(source, lensCorrection: decision.geometry?.rawLensCorrection ?? true, input: input)
        func spot(at offset: CGPoint) throws -> RetouchSpot {
            let spot = try RetouchSpot(id: previous?.id ?? UUID(), mode: mode, center: center, radius: radius,
                                       feather: feather, opacity: opacity, sourceOffset: offset)
            try engine.validateRetouchDonor(spot, in: image)
            return spot
        }
        let selected: RetouchSpot
        if let donorX = command["source-x"], let donorY = command["source-y"] {
            let sx = try command.number(donorX, in: 0...1, label: "source-x")
            let sy = try command.number(donorY, in: 0...1, label: "source-y")
            do {
                selected = try spot(at: CGPoint(x: sx - x, y: sy - y))
            } catch {
                throw CLIError.failed("E_RETOUCH_SOURCE", error.localizedDescription)
            }
        } else if let previous, let retained = try? spot(at: previous.sourceOffset) {
            selected = retained
        } else {
            let candidates = try engine.retouchSourceOffsets(in: image, center: center, radius: radius,
                                                              mode: mode, avoiding: avoiding)
            guard let best = candidates.lazy.compactMap({ try? spot(at: $0) }).first else {
                throw CLIError.failed("E_RETOUCH_SOURCE", "No nearby patch fits. Supply --source-x and --source-y.")
            }
            selected = best
        }
        try Task.checkCancellation()
        guard revision == UnifyFileFingerprint.resolved(source) else {
            throw CLIError.failed("E_MEDIA", "The source image changed during retouching.")
        }
        return selected
    }

    private static func number(_ command: Invocation, _ name: String, fallback: Double?,
                               range: ClosedRange<Double>) throws -> Double {
        if let raw = command[name] { return try command.number(raw, in: range, label: name) }
        guard let fallback else { throw CLIError.usage("Provide --\(name).") }
        return fallback
    }
}
