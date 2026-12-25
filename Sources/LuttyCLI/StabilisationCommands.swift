import CoreMedia
import Foundation
import LuttyCore

enum StabilisationCommands {
    private static let mutatingOptions = [
        "mode", "strength", "max-zoom", "framing", "rolling-shutter", "reference-time", "reanalyse", "off",
    ]

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let isStatus = command["status"] != nil
        let isOff = command["off"] != nil
        if isStatus && mutatingOptions.contains(where: { command[$0] != nil }) {
            throw CLIError.usage("--status cannot be combined with stabilisation changes.")
        }
        if isOff && ["mode", "strength", "max-zoom", "framing", "rolling-shutter", "reference-time", "reanalyse"]
            .contains(where: { command[$0] != nil }) {
            throw CLIError.usage("--off cannot be combined with stabilisation tuning options.")
        }

        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(url) else {
            throw CLIError.failed("E_MEDIA", "Stabilisation requires a video clip.")
        }

        let originalDecision = state.decision(file)
        let originalSettings = originalDecision.stabilisation ?? StabilisationSettings()
        let cameraStabilisation = await CameraStabilisation.read(url)

        if isStatus {
            let track = await StabilisationAnalyzer.shared.cachedTrack(
                for: url,
                includeRollingShutter: originalSettings.rollingShutter != .off
            )
            let solutionJSON: Any
            if let track, originalSettings.enabled {
                let grade = try originalDecision.grade(library: state.styleURLs)
                let timeMap: TimelineTimeMap? = grade.timeline.hasEdits
                    ? grade.timeline.timeMap(sourceDuration: track.sourceDuration.cmTime)
                    : nil
                let solution = StabilisationSolver.solve(
                    track: track,
                    settings: originalSettings,
                    grade: grade,
                    timeMap: timeMap
                )
                solutionJSON = formatSolution(solution)
            } else {
                solutionJSON = NSNull()
            }
            var payload: [String: Any] = [
                "file": file,
                "cached": track != nil,
                "analysisMilliseconds": 0.0,
                "settings": try json(originalSettings),
                "solution": solutionJSON,
                "motion": formatMotion(track),
            ]
            addCameraStabilisation(cameraStabilisation, to: &payload)
            return (payload, nil)
        }

        if isOff {
            var nextSettings = originalSettings
            nextSettings.enabled = false
            var nextState = state
            var nextDecision = originalDecision
            let changed = nextSettings != originalSettings
            if changed {
                nextDecision.stabilisation = nextSettings.isDefault ? nil : nextSettings
                nextState.decisions[file] = nextDecision
            }
            let track = await StabilisationAnalyzer.shared.cachedTrack(
                for: url,
                includeRollingShutter: nextSettings.rollingShutter != .off
            )
            var payload: [String: Any] = [
                "file": file,
                "cached": track != nil,
                "analysisMilliseconds": 0.0,
                "settings": try json(nextSettings),
                "solution": NSNull(),
                "motion": formatMotion(track),
            ]
            addCameraStabilisation(cameraStabilisation, to: &payload)
            return (payload, changed ? nextState : nil)
        }

        // Enable and/or update stabilisation settings.
        var settings = originalSettings
        settings.enabled = true

        if let rawMode = command["mode"] {
            let chosen = try command.choice(
                rawMode,
                from: StabilisationSettings.Mode.allCases.map(\.rawValue),
                label: "mode"
            )
            settings.mode = StabilisationSettings.Mode(rawValue: chosen) ?? .smooth
        }
        if let rawStrength = command["strength"] {
            settings.strength = try command.number(
                rawStrength,
                in: StabilisationSettings.strengthRange,
                label: "strength"
            )
        }
        if let rawMaxZoom = command["max-zoom"] {
            settings.maxZoom = try command.number(
                rawMaxZoom,
                in: StabilisationSettings.maxZoomRange,
                label: "max-zoom"
            )
        }
        if let rawFraming = command["framing"] {
            let chosen = try command.choice(
                rawFraming,
                from: StabilisationSettings.Framing.allCases.map(\.rawValue),
                label: "framing"
            )
            settings.framing = StabilisationSettings.Framing(rawValue: chosen) ?? .cropToFill
        }
        if let rawRS = command["rolling-shutter"] {
            let chosen = try command.choice(
                rawRS,
                from: StabilisationSettings.RollingShutterLevel.allCases.map(\.rawValue),
                label: "rolling-shutter"
            )
            settings.rollingShutter = StabilisationSettings.RollingShutterLevel(rawValue: chosen) ?? .off
        }

        let referenceEditedSeconds: Double? = try command["reference-time"].map {
            try command.number($0, in: 0...86_400, label: "reference-time")
        }

        let analysis: StabilisationAnalyzer.AnalysisResult
        do {
            analysis = try await StabilisationAnalyzer.shared.analyze(
                source: url,
                includeRollingShutter: settings.rollingShutter != .off,
                force: command["reanalyse"] != nil
            )
        } catch let error as StabilisationError {
            throw CLIError.failed("E_MEDIA", error.localizedDescription)
        }

        var grade = try originalDecision.grade(library: state.styleURLs)
        let sourceDuration = analysis.track.sourceDuration.cmTime
        let timeMap = grade.timeline.timeMap(sourceDuration: sourceDuration)

        if let editedSeconds = referenceEditedSeconds {
            let editedTime = TimelineEdits.roundedTime(editedSeconds)
            let clampedEdited = min(max(.zero, editedTime), timeMap.editedDuration)
            guard let sample = timeMap.primarySample(atEditedTime: clampedEdited),
                  sample.sourceTime.isNumeric else {
                throw CLIError.usage("Reference time must lie on playable video footage.")
            }
            settings.tripodReferenceSourceTime = sample.sourceTime.seconds
        }

        grade.stabilisation = settings
        let solution = StabilisationSolver.solve(
            track: analysis.track,
            settings: settings,
            grade: grade,
            timeMap: grade.timeline.hasEdits ? timeMap : nil
        )

        var nextState = state
        var nextDecision = originalDecision
        let changed = settings != originalSettings
        if changed {
            nextDecision.stabilisation = settings
            nextState.decisions[file] = nextDecision
        }

        var payload: [String: Any] = [
            "file": file,
            "cached": analysis.cached,
            "analysisMilliseconds": (analysis.elapsedMilliseconds * 10).rounded() / 10,
            "settings": try json(settings),
            "solution": formatSolution(solution),
            "motion": formatMotion(analysis.track),
        ]
        addCameraStabilisation(cameraStabilisation, to: &payload)
        return (payload, changed ? nextState : nil)
    }

    private static func addCameraStabilisation(_ stabilisation: CameraStabilisation?, to payload: inout [String: Any]) {
        guard let stabilisation else { return }
        payload["cameraStabilisation"] = stabilisation.rawValue
        payload["note"] = CameraStabilisation.alreadyStabilisedNotice
    }

    /// Where the motion came from: `camera` for data the camera recorded, `picture` for analysis of the frames. `note`
    /// says why a clip that could have had camera data uses the picture. Null before the clip is analysed.
    private static func formatMotion(_ track: StabilisationMotionTrack?) -> Any {
        guard let track else { return NSNull() }
        return ["source": track.camera != nil ? "camera" : "picture", "note": track.motionNote ?? NSNull()] as [String: Any]
    }

    static func formatSolution(_ solution: StabilisationSolution) -> [String: Any] {
        [
            "frameCount": solution.frameCount,
            "segmentCount": solution.segmentCount,
            "minimumZoom": (solution.minimumZoom * 10_000).rounded() / 10_000,
            "effectiveWidth": max(1, Int(solution.effectiveSize.width.rounded())),
            "effectiveHeight": max(1, Int(solution.effectiveSize.height.rounded())),
            "clampedFrames": solution.clampedFrameCount,
        ]
    }
}
