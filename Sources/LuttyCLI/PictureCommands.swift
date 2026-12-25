import CoreGraphics
import CoreImage
import Foundation
import LuttyCore

enum PictureCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let id = command.command.id
        if id == "picture show" {
            let file = try state.item(command["file"])
            return (["file": file, "picture": try json(state.decision(file).picture ?? PictureAdjustments())], nil)
        }
        if id == "picture check" { return (try await check(command, state: state), nil) }
        if id.hasPrefix("picture colour ") {
            return try await runColour(command, state: state)
        }
        if id == "picture curve" {
            return try runCurve(command, state: state)
        }

        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let changes: [String: Any]
        if id == "picture set" {
            let data = Data(command.arguments[0].utf8)
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CLIError.usage("Picture settings must be a JSON object.")
            }
            // Validate even when the selected scope currently has no items.
            _ = try EditRecipe.updatingPicture(PictureAdjustments(), with: object)
            changes = object
        } else {
            changes = [:]
        }

        let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
        let dryRun = command["dry-run"] != nil
        var next = state
        var updated = false
        var rows: [[String: Any]] = []
        rows.reserveCapacity(files.count)
        for file in files {
            var decision = state.decision(file)
            let original = decision.picture ?? PictureAdjustments()
            let picture = id == "picture reset" ? PictureAdjustments() : try EditRecipe.updatingPicture(original, with: changes)
            if picture != original {
                decision.picture = picture == PictureAdjustments() ? nil : picture
                if id == "picture reset", decision.autoBiasBaseline != nil {
                    // What Auto set is gone, so its values must not be remembered as the person's own.
                    decision.autoBiasBaseline = decision.normalisesSource(file) ? picture : nil
                }
                next.decisions[file] = decision
                updated = true
            }
            rows.append(["file": file, "picture": try json(picture)])
        }
        return (["files": files, "edits": rows, "dryRun": dryRun], updated && !dryRun ? next : nil)
    }

    // MARK: - Check Exposure

    /// What Check Exposure in Styles measures and says, for one file. A clip is checked at the playhead unless `--time` says otherwise.
    private static func check(_ command: Invocation, state: WorkspaceState) async throws -> [String: Any] {
        let file = try state.item(command.arguments.first), source = URL(fileURLWithPath: file)
        let time = try command["time"].map { try command.number($0, in: 0...1_000_000, label: "time") }
        let isVideo = GradeEngine.isVideo(source)
        guard isVideo || time == nil else { throw CLIError.usage("A frame time requires a video.") }
        let result = try await GradeEngine(context: SharedCIContexts.working).checkExposure(
            source: source,
            grade: state.decision(file).grade(library: state.styleURLs),
            editedTime: time ?? (isVideo && file == state.current ? state.transport.time : nil)
        )
        return ["file": file, "check": try json(result), "summary": result.summary]
    }

    // MARK: - Selective Colour

    private static func runColour(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let id = command.command.id
        switch id {
        case "picture colour list":
            let file = try state.item(command["file"])
            let colours = (state.decision(file).picture ?? PictureAdjustments()).colours
            return (["file": file, "colours": try colours.map(colourPayload)], nil)

        case "picture colour add":
            guard command["file"] == nil || command["scope"] == nil else {
                throw CLIError.usage("Choose either --file or --scope.")
            }
            let atRaw = command["at"]
            let hexRaw = command["colour"]
            guard (atRaw != nil) != (hexRaw != nil) else {
                throw CLIError.usage("Choose either --at X,Y or --colour HEX.")
            }
            if hexRaw != nil && command["time"] != nil {
                throw CLIError.usage("--time applies only with --at.")
            }
            let hue = try command["hue"].map { try command.number($0, in: ColourChange.amountBounds, label: "hue") } ?? 0
            let saturation = try command["saturation"].map { try command.number($0, in: ColourChange.amountBounds, label: "saturation") } ?? 0
            let brightness = try command["brightness"].map { try command.number($0, in: ColourChange.amountBounds, label: "brightness") } ?? 0
            let range = try command["range"].map { try command.number($0, in: ColourChange.rangeBounds, label: "range") } ?? ColourChange.defaultRange
            let feather = try command["feather"].map { try command.number($0, in: ColourChange.featherBounds, label: "feather") } ?? ColourChange.defaultFeather

            let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
            let dryRun = command["dry-run"] != nil

            // Resolve the colour sample once so applying across several files reuses the stored colour, never the coordinate.
            let sample: ColourSample
            if let hexRaw {
                sample = try parseHexSample(hexRaw)
            } else {
                let sampleFile = try command["file"].map { try state.item($0) }
                    ?? (state.current ?? files.first).map { try state.item($0) }
                    ?? (try state.item(nil))
                let time = try command["time"].map { try command.number($0, in: 0...1_000_000, label: "time") }
                sample = try await sampleFromFile(sampleFile, atRaw: atRaw!, time: time, state: state)
            }

            let change = ColourChange(
                sample: sample,
                range: range,
                feather: feather,
                hue: hue,
                saturation: saturation,
                brightness: brightness
            ).normalized()

            var next = state
            var updated = false
            var rows: [[String: Any]] = []
            rows.reserveCapacity(files.count)
            for file in files {
                var decision = state.decision(file)
                var picture = decision.picture ?? PictureAdjustments()
                guard picture.colours.count < ColourChange.maxCount else {
                    throw CLIError.usage("This item has reached the limit of \(ColourChange.maxCount) selective colours.")
                }
                picture.colours.append(change)
                decision.picture = picture
                next.decisions[file] = decision
                updated = true
                rows.append(["file": file, "colours": try picture.colours.map(colourPayload)])
            }
            return ([
                "colour": try colourPayload(change),
                "files": files,
                "edits": rows,
                "dryRun": dryRun,
            ], updated && !dryRun ? next : nil)

        case "picture colour set":
            let file = try state.item(command["file"])
            var decision = state.decision(file)
            var picture = decision.picture ?? PictureAdjustments()
            let index = try colourIndex(for: command.arguments[0], in: picture.colours)
            var change = picture.colours[index]

            if let atRaw = command["at"], command["colour"] != nil {
                _ = atRaw
                throw CLIError.usage("Choose either --at X,Y or --colour HEX.")
            }
            if let hexRaw = command["colour"] {
                if command["time"] != nil { throw CLIError.usage("--time applies only with --at.") }
                change.sample = try parseHexSample(hexRaw)
            } else if let atRaw = command["at"] {
                let time = try command["time"].map { try command.number($0, in: 0...1_000_000, label: "time") }
                change.sample = try await sampleFromFile(file, atRaw: atRaw, time: time, state: state)
            } else if command["time"] != nil {
                throw CLIError.usage("--time applies only with --at.")
            }

            if let raw = command["hue"] {
                change.hue = try command.number(raw, in: ColourChange.amountBounds, label: "hue")
            }
            if let raw = command["saturation"] {
                change.saturation = try command.number(raw, in: ColourChange.amountBounds, label: "saturation")
            }
            if let raw = command["brightness"] {
                change.brightness = try command.number(raw, in: ColourChange.amountBounds, label: "brightness")
            }
            if let raw = command["range"] {
                change.range = try command.number(raw, in: ColourChange.rangeBounds, label: "range")
            }
            if let raw = command["feather"] {
                change.feather = try command.number(raw, in: ColourChange.featherBounds, label: "feather")
            }
            change = change.normalized()

            var next = state
            let changed = picture.colours[index] != change
            if changed {
                picture.colours[index] = change
                decision.picture = picture
                next.decisions[file] = decision
            }
            return ([
                "file": file,
                "colour": try colourPayload(change),
                "colours": try picture.colours.map(colourPayload),
            ], changed ? next : nil)

        case "picture colour remove":
            let file = try state.item(command["file"])
            var decision = state.decision(file)
            var picture = decision.picture ?? PictureAdjustments()
            let index = try colourIndex(for: command.arguments[0], in: picture.colours)
            let removed = picture.colours.remove(at: index)
            decision.picture = picture == PictureAdjustments() ? nil : picture
            var next = state
            next.decisions[file] = decision
            return ([
                "file": file,
                "removed": removed.id.uuidString,
                "colours": try picture.colours.map(colourPayload),
            ], next)

        default:
            throw CLIError.usage("Unknown picture colour command.")
        }
    }

    // MARK: - Brightness Curve

    private static func runCurve(_ command: Invocation, state: WorkspaceState) throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let raw = command.arguments.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let targetCurve: BrightnessCurve?
        if raw.lowercased() == "reset" {
            targetCurve = nil
        } else {
            guard let parsed = BrightnessCurve.parse(raw) else {
                throw CLIError.usage("Curve needs 2 to 8 ordered X,Y points in 0...1 (for example: 0,0 0.5,0.6 1,1), or reset.")
            }
            targetCurve = parsed.normalized()
        }

        let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
        let dryRun = command["dry-run"] != nil
        var next = state
        var updated = false
        var rows: [[String: Any]] = []
        rows.reserveCapacity(files.count)
        for file in files {
            var decision = state.decision(file)
            let original = decision.picture ?? PictureAdjustments()
            var picture = original
            picture.curve = targetCurve
            if picture != original {
                decision.picture = picture == PictureAdjustments() ? nil : picture
                next.decisions[file] = decision
                updated = true
            }
            rows.append(["file": file, "picture": try json(picture)])
        }
        let curveValue: Any = try targetCurve.map { try json($0) } ?? NSNull()
        return ([
            "curve": curveValue,
            "files": files,
            "edits": rows,
            "dryRun": dryRun,
        ], updated && !dryRun ? next : nil)
    }

    // MARK: - Helpers

    private static func parseHexSample(_ raw: String) throws -> ColourSample {
        guard let sample = ColourSample(hex: raw) else {
            throw CLIError.usage("--colour must be a 6-digit hex colour such as #3366CC.")
        }
        guard sample.saturation >= 0.08 && sample.brightness >= 0.02 else {
            throw CLIError.failed("E_COLOUR", ColourSampleError.nearlyGrey.message)
        }
        return sample
    }

    private static func parsePoint(_ raw: String) throws -> CGPoint {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2,
              let x = Double(parts[0]), let y = Double(parts[1]),
              x.isFinite, y.isFinite else {
            throw CLIError.usage("--at must be formatted as X,Y with normalized coordinates in 0...1.")
        }
        return CGPoint(x: x, y: y)
    }

    private static func sampleFromFile(_ file: String, atRaw: String, time: Double?, state: WorkspaceState) async throws -> ColourSample {
        let point = try parsePoint(atRaw)
        guard (0.0...1.0).contains(point.x), (0.0...1.0).contains(point.y) else {
            throw CLIError.failed("E_COLOUR", ColourSampleError.outsidePicture.message)
        }
        let render = Render()
        let baseGrade = try state.decision(file).grade(library: state.styleURLs)
        let prepared = try await render.prepare(baseGrade, source: file)
        let frame = try await render.frame(file, at: time, grade: prepared)
        guard !frame.isGap else {
            throw CLIError.failed("E_COLOUR", ColourSampleError.outsidePicture.message)
        }
        var sampleGrade = prepared
        if let stillInput = frame.stillInput { sampleGrade.input = stillInput }
        let entry = render.engine.selectiveColourEntryImage(
            frame.image,
            with: sampleGrade,
            at: frame.time,
            pictureOwner: frame.pictureOwner,
            sourceTime: frame.sourceTime,
            sourceIsHDR: frame.sourceIsHDR
        )
        switch render.engine.sampleColour(in: entry, at: point) {
        case .success(let sample):
            return sample
        case .failure(let error):
            throw CLIError.failed("E_COLOUR", error.message)
        }
    }

    private static func colourIndex(for rawID: String, in colours: [ColourChange]) throws -> Int {
        let trimmed = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        if let uuid = UUID(uuidString: trimmed),
           let exact = colours.firstIndex(where: { $0.id == uuid }) {
            return exact
        }
        let lower = trimmed.lowercased()
        let matches = colours.indices.filter { colours[$0].id.uuidString.lowercased().hasPrefix(lower) }
        if matches.count == 1 {
            return matches[0]
        }
        throw CLIError.failed("E_COLOUR", "Choose an existing selective colour ID.")
    }

    private static func colourPayload(_ change: ColourChange) throws -> [String: Any] {
        var object = (try json(change) as? [String: Any]) ?? [:]
        object["hex"] = change.sample.hexString
        return object
    }
}
