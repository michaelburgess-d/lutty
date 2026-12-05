import CoreGraphics
import CoreMedia
import Foundation
import LuttyCore

enum DepthCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let resolver = DepthResolver.override ?? .live

        switch command.command.id {
        case "depth status":
            let file = try state.item(command["file"])
            let source = URL(fileURLWithPath: file)
            let decision = state.decision(file)
            let grade = try decision.grade(library: state.styleURLs)
            let cached = await resolver.cachedDepthMap(for: source, grade: grade)
            let track = cached?.track
            let cameraAvailable = resolver.hasCameraAuxiliaryDepth(for: source)
            let depthRange: Any = if let stats = cached?.statistics {
                [
                    "p05": stats.p05,
                    "p95": stats.p95,
                    "autoForegroundFocus": stats.autoForegroundFocus,
                    "isFlat": stats.isFlat,
                ] as [String: Any]
            } else {
                NSNull()
            }
            let shotsValue: [[String: Any]] = (track?.shots ?? []).map { shot in
                [
                    "start": shot.start,
                    "end": shot.end,
                    "temporalJitter": shot.temporalJitter,
                ]
            }
            let coverageValue: [[String: Any]] = (track?.coverageRanges ?? []).map { range in
                ["start": range.start, "end": range.end]
            }
            let settings = decision.picture?.effectiveDepth ?? DepthAdjustments()
            let result: [String: Any] = [
                "file": file,
                "cached": cached != nil,
                "model": cached.map { $0.modelID as Any } ?? NSNull(),
                "origin": cached.map { $0.origin.cliName as Any } ?? NSNull(),
                "cameraAuxiliaryAvailable": cameraAvailable,
                "framesAnalyzed": track?.frameCount ?? (cached != nil ? 1 : 0),
                "shots": shotsValue,
                "coverage": coverageValue,
                "depthRange": depthRange,
                "cacheBytes": track?.byteSize ?? (cached.map { Int64($0.width * $0.height * 2) } ?? 0),
                "sourceTime": cached?.frameTime.map { $0 as Any } ?? NSNull(),
                "settings": try json(settings),
            ]
            return (result, nil)

        case "depth analyze":
            let file = try state.item(command["file"])
            let source = URL(fileURLWithPath: file)
            let isVideo = GradeEngine.isVideo(source)
            if command["time"] != nil && !isVideo {
                throw CLIError.usage("--time requires a video.")
            }
            let scopeRaw = command["scope"] ?? (isVideo ? DepthTrackScope.shot.rawValue : DepthTrackScope.frame.rawValue)
            let scopeName = try command.choice(scopeRaw, from: DepthTrackScope.allCases.map(\.rawValue), label: "scope")
            let scope = DepthTrackScope(rawValue: scopeName) ?? .frame
            let decision = state.decision(file)
            let grade = try decision.grade(library: state.styleURLs)
            let sourceTime = try await resolveSourceTime(command: command, source: source, file: file, decision: decision, state: state)
            let force = command["force"] != nil

            let report: DepthAnalysisReport
            do {
                report = try await resolver.analyze(
                    source: source,
                    grade: grade,
                    scope: isVideo ? scope : .frame,
                    sourceTime: sourceTime,
                    force: force
                )
            } catch let error as ModelStoreError {
                throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
            }

            let shotsJSON: [[String: Any]] = report.shots.map { shot in
                [
                    "start": shot.start,
                    "end": shot.end,
                    "temporalJitter": shot.temporalJitter,
                ]
            }
            let result: [String: Any] = [
                "file": file,
                "model": report.modelID,
                "origin": report.origin.cliName,
                "scope": (isVideo ? scope : .frame).rawValue,
                "framesAnalyzed": report.framesAnalyzed,
                "shots": shotsJSON,
                "depthRange": [
                    "p05": report.depthRange.p05,
                    "p95": report.depthRange.p95,
                    "autoForegroundFocus": report.depthRange.autoForegroundFocus,
                    "isFlat": report.depthRange.isFlat,
                ],
                "cacheBytes": report.cacheBytes,
                "cacheHit": report.cacheHit,
                "sourceTime": report.map.frameTime.map { $0 as Any } ?? NSNull(),
                "elapsedMilliseconds": report.elapsedMilliseconds,
            ]
            return (result, nil)

        case "depth blur":
            guard command["file"] == nil || command["scope"] == nil else {
                throw CLIError.usage("Choose either --file or --scope.")
            }
            let reset = command["reset"] != nil
            let amount = try command["amount"].map { try command.number($0, in: 0...1, label: "amount") }
            let focus = try command["focus"].map { try command.number($0, in: 0...1, label: "focus") }
            let focusRange = try command["range"].map { try command.number($0, in: 0...1, label: "range") }
            let highlightBoost = try command["highlight-boost"].map { try command.number($0, in: 0...1, label: "highlight-boost") }
            let edgeProtect = try command["edge-protect"].map { try command.number($0, in: 0...1, label: "edge-protect") }
            let focusPoint = try command["focus-point"].map(parseFocusPoint)
            let aperture: ApertureShape? = try command["aperture"].map { raw in
                guard let parsed = ApertureShape(cliName: raw) else {
                    throw CLIError.usage("--aperture must be circular, 7-blade, 9-blade, or oval.")
                }
                return parsed
            }
            let explicitMode: DepthFocusMode? = try command["focus-mode"].map { raw in
                guard let parsed = DepthFocusMode(cliName: raw) else {
                    throw CLIError.usage("--focus-mode must be auto-foreground, manual, or point.")
                }
                return parsed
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
                var depth = picture.effectiveDepth
                if reset {
                    depth.blur = LensBlurSettings()
                } else {
                    if let amount { depth.blur.amount = amount }
                    if let focus {
                        depth.blur.focus = focus
                        if explicitMode == nil && focusPoint == nil {
                            depth.blur.focusMode = .manual
                        }
                    }
                    if let focusRange { depth.blur.focusRange = focusRange }
                    if let highlightBoost { depth.blur.highlightBoost = highlightBoost }
                    if let edgeProtect { depth.blur.edgeProtect = edgeProtect }
                    if let aperture { depth.blur.aperture = aperture }
                    if let focusPoint {
                        depth.blur.focusPoint = focusPoint
                        if explicitMode == nil {
                            depth.blur.focusMode = .point
                        }
                    }
                    if let explicitMode {
                        depth.blur.focusMode = explicitMode
                        if explicitMode != .point && focusPoint == nil {
                            depth.blur.focusPoint = nil
                        }
                    }
                }
                picture.depth = depth.normalized()
                if picture != original {
                    decision.picture = picture == PictureAdjustments() ? nil : picture
                    next.decisions[file] = decision
                    updated = true
                }
                rows.append(["file": file, "depth": try json(picture.effectiveDepth)])
            }
            return (["files": files, "edits": rows, "dryRun": dryRun], updated && !dryRun ? next : nil)

        case "depth haze":
            guard command["file"] == nil || command["scope"] == nil else {
                throw CLIError.usage("Choose either --file or --scope.")
            }
            let reset = command["reset"] != nil
            let amount = try command["amount"].map { try command.number($0, in: 0...1, label: "amount") }
            let startDistance = try command["start"].map { try command.number($0, in: 0...1, label: "start") }
            let falloff = try command["falloff"].map { try command.number($0, in: 0...1, label: "falloff") }
            let tint = try command["tint"].map { try command.number($0, in: -1...1, label: "tint") }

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
                var depth = picture.effectiveDepth
                if reset {
                    depth.haze = AtmosphericHazeSettings()
                } else {
                    if let amount { depth.haze.amount = amount }
                    if let startDistance { depth.haze.startDistance = startDistance }
                    if let falloff { depth.haze.falloff = falloff }
                    if let tint { depth.haze.tint = tint }
                }
                picture.depth = depth.normalized()
                if picture != original {
                    decision.picture = picture == PictureAdjustments() ? nil : picture
                    next.decisions[file] = decision
                    updated = true
                }
                rows.append(["file": file, "depth": try json(picture.effectiveDepth)])
            }
            return (["files": files, "edits": rows, "dryRun": dryRun], updated && !dryRun ? next : nil)

        case "depth export":
            let outputPath = WorkspaceState.path(command.arguments[0])
            let outputURL = URL(fileURLWithPath: outputPath)
            guard outputURL.pathExtension.lowercased() == "png" else {
                throw CLIError.usage("depth export requires a .png output path.")
            }
            let file = try state.item(command["file"])
            let source = URL(fileURLWithPath: file)
            if command["time"] != nil && !GradeEngine.isVideo(source) {
                throw CLIError.usage("--time requires a video.")
            }
            try Render.requireNewFile(outputURL)
            let decision = state.decision(file)
            let grade = try decision.grade(library: state.styleURLs)
            let sourceTime = try await resolveSourceTime(command: command, source: source, file: file, decision: decision, state: state)

            let map: DepthMap
            let cacheHit: Bool
            do {
                (map, cacheHit) = try await resolver.depthMapStatus(for: source, grade: grade, frameTime: sourceTime)
            } catch let error as ModelStoreError {
                throw CLIError.failed(error.cliErrorCode, error.localizedDescription)
            }

            let imageToWrite: CGImage
            if let editedStr = command["time"], let editedTime = Double(editedStr),
               let frame = map.resolvedImage(atEditedTime: editedTime, timeline: grade.timeline) {
                imageToWrite = frame.image
            } else {
                imageToWrite = map.image
            }

            let pngData = try DepthResolver.encodeGray16PNG(imageToWrite)
            let folder = try ExportStaging(beside: outputURL)
            defer { folder.finish() }
            let staging = folder.url.appending(path: "depth.png")
            try folder.requireUnused(staging)
            try pngData.write(to: staging, options: .withoutOverwriting)
            try folder.recordWritten(staging)
            _ = try Render.withNewOutput(outputURL) { try folder.publish(staging, to: outputURL) }

            let result: [String: Any] = [
                "file": file,
                "output": outputURL.path,
                "width": imageToWrite.width,
                "height": imageToWrite.height,
                "bitDepth": 16,
                "model": map.modelID,
                "origin": map.origin.cliName,
                "cacheHit": cacheHit,
                "sourceTime": (sourceTime ?? map.frameTime).map { $0 as Any } ?? NSNull(),
            ]
            return (result, nil)

        default:
            throw CLIError.usage("Choose a depth command.")
        }
    }

    private static func parseFocusPoint(_ raw: String) throws -> CGPoint {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count == 2,
              let x = Double(parts[0]), let y = Double(parts[1]),
              x.isFinite, y.isFinite, (0.0...1.0).contains(x), (0.0...1.0).contains(y) else {
            throw CLIError.usage("--focus-point must be formatted as X,Y with normalized coordinates in 0...1.")
        }
        return CGPoint(x: x, y: y)
    }

    private static func resolveSourceTime(
        command: Invocation,
        source: URL,
        file: String,
        decision: Decision,
        state: WorkspaceState
    ) async throws -> Double? {
        guard GradeEngine.isVideo(source) else { return nil }
        let info = try await GradeEngine.videoInfo(source)
        let timeline = decision.timeline ?? TimelineEdits()
        if let rawTime = command["time"] {
            let editedTime = try command.number(rawTime, in: 0...86_400, label: "time")
            guard let mapped = timeline.sourceTime(at: editedTime, sourceDuration: info.duration) else {
                throw CLIError.usage("The requested time falls outside playable video or inside a gap.")
            }
            return mapped
        }
        let editedTime = file == state.current ? state.transport.time : 0
        return timeline.sourceTime(at: editedTime, sourceDuration: info.duration)
            ?? timeline.segments(sourceDuration: info.duration).first(where: { !$0.isGap })?.sourceStart
            ?? 0
    }
}
