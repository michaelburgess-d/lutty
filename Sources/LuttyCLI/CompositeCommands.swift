import CoreGraphics
import CoreImage
import CoreMedia
import Darwin
import Foundation
import ImageIO
import LuttyCore
import UniformTypeIdentifiers

enum CompositeCommands {
    static func run(_ command: Invocation, workspace: String?) async throws -> Any {
        switch command.command.id {
        case "composite layouts":
            return try layouts(command)
        case "composite new":
            return try await newProject(command)
        case "composite source":
            return try await mutateSource(command)
        case "composite scene":
            return try mutateScene(command)
        case "composite audio":
            return try mutateAudio(command)
        case "composite output":
            return try mutateOutput(command)
        case "composite plan":
            return try await plan(command, workspace: workspace)
        case "composite frame":
            return try await frame(command, workspace: workspace)
        case "composite run":
            return try await runExport(command, workspace: workspace)
        default:
            throw CLIError.usage("Unknown composite command: \(command.command.id).")
        }
    }

    // MARK: - composite layouts

    private static func layouts(_ command: Invocation) throws -> [String: Any] {
        guard let rawProject = command["project"] else {
            return ["layouts": try json(CompositeLayout.builtIn)]
        }
        let project = try loadProject(at: rawProject).project
        var merged: [CompositeLayout] = []
        var customByID: [String: CompositeLayout] = [:]
        for custom in project.customLayouts {
            customByID[custom.id] = custom
        }
        var seen: Set<String> = []
        for builtIn in CompositeLayout.builtIn {
            if let override = customByID[builtIn.id] {
                merged.append(override)
            } else {
                merged.append(builtIn)
            }
            seen.insert(builtIn.id)
        }
        for custom in project.customLayouts where !seen.contains(custom.id) {
            merged.append(custom)
        }
        return ["layouts": try json(merged)]
    }

    // MARK: - composite new

    private static func newProject(_ command: Invocation) async throws -> [String: Any] {
        let projectURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let force = command["force"] != nil
        if !force {
            try Render.requireNewFile(projectURL)
        }

        let manualSourceFlags = ["camera", "screen", "content", "background", "voice", "music"]
        let hasManualSources = manualSourceFlags.contains { command[$0] != nil }

        var project: CompositeProject
        if let rawSession = command["session"] {
            if hasManualSources {
                throw CLIError.usage("Do not combine --session with manual source options (--camera, --screen, --content, --background, --voice, --music).")
            }
            let sessionDir = URL(fileURLWithPath: WorkspaceState.path(rawSession), isDirectory: true)
            do {
                project = try await CompositeProject.fromSession(at: sessionDir)
            } catch let error as RecordSessionError {
                switch error {
                case .ioFailed:
                    throw CLIError.failed("E_IO", error.localizedDescription)
                default:
                    throw CLIError.failed("E_INVALID", error.localizedDescription)
                }
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
            }
            if let name = command["name"] {
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CLIError.usage("--name must not be empty.") }
                project.name = trimmed
            }
            if let layoutID = command["layout"] {
                guard project.layout(forID: layoutID) != nil else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                if project.scenes.isEmpty {
                    project = project.switchingLayout(at: 0, layoutID: layoutID)
                } else {
                    project.scenes[0].layoutID = layoutID
                    project.scenes[0].customLayout = nil
                }
            }
        } else {
            let name = try resolvedName(command["name"], fallbackURL: projectURL)
            let layoutID = command["layout"] ?? "presenter"
            guard CompositeLayout.builtIn(id: layoutID) != nil else {
                let known = CompositeLayout.builtIn.map(\.id).joined(separator: ", ")
                throw CLIError.usage("Unknown layout '\(layoutID)'. Built-in layouts: \(known).")
            }

            var sources: [CompositeSource] = []
            func appendSource(id: String, rawPath: String, role: CompositeSourceRole) throws {
                let path = WorkspaceState.path(rawPath)
                try requireReadableFile(path)
                let url = URL(fileURLWithPath: path)
                sources.append(CompositeSource(
                    id: id,
                    path: path,
                    role: role,
                    label: url.deletingPathExtension().lastPathComponent,
                    offsetSeconds: 0,
                    durationSeconds: nil,
                    isStillImage: MediaFormats.isStill(url),
                    hasAudio: role == .voice || role == .music
                ))
            }

            if let cam = command["camera"] {
                try appendSource(id: "camera", rawPath: cam, role: .camera)
            }
            if let scr = command["screen"] {
                try appendSource(id: "screen", rawPath: scr, role: .screen)
            }
            if let rawContent = command["content"] {
                let paths = try parseMultiPaths(rawContent, label: "--content")
                for (index, itemPath) in paths.enumerated() {
                    try appendSource(id: "content-\(index + 1)", rawPath: itemPath, role: .content)
                }
            }
            if let bg = command["background"] {
                try appendSource(id: "background", rawPath: bg, role: .background)
            }
            if let voice = command["voice"] {
                try appendSource(id: "voice", rawPath: voice, role: .voice)
            }
            if let music = command["music"] {
                try appendSource(id: "music", rawPath: music, role: .music)
            }

            var draft = CompositeProject(
                name: name,
                sources: sources,
                customLayouts: [],
                scenes: []
            )

            if !draft.sources.isEmpty {
                let probes = try await probeMetadata(for: draft, baseDirectory: projectURL.deletingLastPathComponent())
                for idx in draft.sources.indices {
                    if let probe = probes[draft.sources[idx].id] {
                        draft.sources[idx].isStillImage = probe.isStillImage
                        draft.sources[idx].hasAudio = probe.hasAudio || draft.sources[idx].role == .voice || draft.sources[idx].role == .music
                        if let duration = probe.duration, duration.isNumeric, duration > .zero {
                            draft.sources[idx].durationSeconds = duration.seconds
                        }
                    }
                }
            }

            if let primaryVoice = defaultPrimaryVoiceID(in: draft.sources) {
                draft.audio.primaryVoiceSourceID = primaryVoice
            }

            let focusID = defaultFocusSourceID(in: draft.sources)
            let secondaryID = defaultSecondarySourceID(in: draft.sources, excluding: focusID)
            let titleCard: CompositeTitleCard? = layoutID == "title-card" ? CompositeTitleCard(title: name) : nil
            draft.scenes = [
                CompositeScene(
                    id: "scene-1",
                    startSeconds: 0,
                    layoutID: layoutID,
                    focusSourceID: focusID,
                    secondarySourceID: secondaryID,
                    titleCard: titleCard,
                    transitionIn: .cut
                ),
            ]
            project = draft
        }

        if let rawWidth = command["width"] {
            project.output.width = try parseEvenDimension(rawWidth, label: "width", command: command)
        }
        if let rawHeight = command["height"] {
            project.output.height = try parseEvenDimension(rawHeight, label: "height", command: command)
        }
        if let rawFPS = command["fps"] {
            project.output.frameRate = try parseFrameRate(rawFPS)
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "project": try json(project),
        ]
    }

    // MARK: - composite source

    private static func mutateSource(_ command: Invocation) async throws -> [String: Any] {
        guard let rawAction = command["action"] else {
            throw CLIError.usage("--action add|update|remove is required.")
        }
        let action = try command.choice(rawAction, from: ["add", "update", "remove"], label: "action")
        var (project, projectURL) = try loadProject(at: command.arguments[0])
        let baseDir = effectiveBaseDirectory(for: project, projectURL: projectURL)

        switch action {
        case "add":
            guard let rawPath = command["path"] else {
                throw CLIError.usage("--path PATH is required for --action add.")
            }
            guard let rawRole = command["role"] else {
                throw CLIError.usage("--role ROLE is required for --action add.")
            }
            let role = try parseSourceRole(rawRole)
            let resolvedPath = WorkspaceState.path(rawPath)
            try requireReadableFile(resolvedPath)
            let url = URL(fileURLWithPath: resolvedPath)

            let existingIDs = Set(project.sources.map(\.id))
            let sourceID: String
            if let requestedID = command["id"] {
                let trimmed = requestedID.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { throw CLIError.usage("--id must not be empty.") }
                guard !existingIDs.contains(trimmed) else {
                    throw CLIError.usage("A source with id '\(trimmed)' already exists.")
                }
                sourceID = trimmed
            } else {
                sourceID = nextSourceID(for: role, existing: existingIDs)
            }

            let offset = try command["offset"].map { try command.number($0, in: -86_400...86_400, label: "offset") } ?? 0
            let gain = try command["gain"].map { try command.number($0, in: 0...10, label: "gain") } ?? 1.0
            let muted = try command["mute"].map { try parseBool($0, label: "mute") } ?? false
            let inputProfile = try command["input-profile"].flatMap(parseOptionalInputProfile)
            let label = command["label"] ?? url.deletingPathExtension().lastPathComponent

            var newSource = CompositeSource(
                id: sourceID,
                path: resolvedPath,
                role: role,
                label: label,
                offsetSeconds: offset,
                durationSeconds: nil,
                isStillImage: MediaFormats.isStill(url),
                hasAudio: role == .voice || role == .music,
                audioGain: gain,
                audioMuted: muted,
                inputProfile: inputProfile
            )

            let probeProject = CompositeProject(name: "probe", sources: [newSource])
            if let probe = try await probeMetadata(for: probeProject, baseDirectory: baseDir)[sourceID] {
                newSource.isStillImage = probe.isStillImage
                newSource.hasAudio = probe.hasAudio || role == .voice || role == .music
                if let duration = probe.duration, duration.isNumeric, duration > .zero {
                    newSource.durationSeconds = duration.seconds
                }
            }

            project = project.addingSource(newSource)
            if command["gain"] != nil {
                project.audio.sourceLevels[sourceID] = gain
            }
            if command["mute"] != nil {
                project.audio.sourceMuted[sourceID] = muted
            }
            if project.audio.primaryVoiceSourceID == nil && role == .voice && !muted {
                project.audio.primaryVoiceSourceID = sourceID
            }

        case "update":
            guard let id = command["id"], let idx = project.sources.firstIndex(where: { $0.id == id }) else {
                throw CLIError.usage("Provide --id matching an existing source for --action update.")
            }
            if let rawPath = command["path"] {
                let resolvedPath = WorkspaceState.path(rawPath)
                try requireReadableFile(resolvedPath)
                project.sources[idx].path = resolvedPath
                let probeProject = CompositeProject(name: "probe", sources: [project.sources[idx]])
                if let probe = try await probeMetadata(for: probeProject, baseDirectory: baseDir)[id] {
                    project.sources[idx].isStillImage = probe.isStillImage
                    project.sources[idx].hasAudio = probe.hasAudio || project.sources[idx].role == .voice || project.sources[idx].role == .music
                    project.sources[idx].durationSeconds = (probe.duration?.isNumeric == true && (probe.duration ?? .zero) > .zero)
                        ? probe.duration?.seconds : nil
                }
            }
            if let rawRole = command["role"] {
                project.sources[idx].role = try parseSourceRole(rawRole)
            }
            if let label = command["label"] {
                project.sources[idx].label = label
            }
            if let rawOffset = command["offset"] {
                project.sources[idx].offsetSeconds = try command.number(rawOffset, in: -86_400...86_400, label: "offset")
            }
            if let rawGain = command["gain"] {
                let gain = try command.number(rawGain, in: 0...10, label: "gain")
                project.sources[idx].audioGain = gain
                project.audio.sourceLevels[id] = gain
            }
            if let rawMute = command["mute"] {
                let muted = try parseBool(rawMute, label: "mute")
                project.sources[idx].audioMuted = muted
                project.audio.sourceMuted[id] = muted
            }
            if let rawProfile = command["input-profile"] {
                project.sources[idx].inputProfile = try parseOptionalInputProfile(rawProfile)
            }

        case "remove":
            guard let id = command["id"], project.source(forID: id) != nil else {
                throw CLIError.usage("Provide --id matching an existing source for --action remove.")
            }
            project = project.removingSource(id: id)

        default:
            throw CLIError.usage("Unsupported source action '\(action)'.")
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "action": action,
            "project": try json(project),
        ]
    }

    // MARK: - composite scene

    private static func mutateScene(_ command: Invocation) throws -> [String: Any] {
        guard let rawAction = command["action"] else {
            throw CLIError.usage("--action add|update|remove|cut|focus|title-card|cut-redo is required.")
        }
        let action = try command.choice(
            rawAction,
            from: ["add", "update", "remove", "cut", "focus", "title-card", "cut-redo"],
            label: "action"
        )
        var (project, projectURL) = try loadProject(at: command.arguments[0])

        let transition = try parseTransition(command)
        let parsedTime = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") }
        let parsedDuration = try command["duration"].map { try command.number($0, in: 0.001...86_400, label: "duration") }

        switch action {
        case "add":
            let startSeconds = parsedTime ?? 0
            let layoutID = command["layout"] ?? "presenter"
            guard project.layout(forID: layoutID) != nil else {
                throw CLIError.usage("Unknown layout '\(layoutID)'.")
            }
            let focusID = try validatedOptionalSourceID(command["focus"], in: project, label: "--focus")
            let secondaryID = try validatedOptionalSourceID(command["secondary"], in: project, label: "--secondary")
            let sceneID = try resolvedNewSceneID(command["id"], in: project)

            var titleCard: CompositeTitleCard?
            if layoutID == "title-card" || command["title"] != nil {
                titleCard = CompositeTitleCard(
                    title: command["title"] ?? command["name"] ?? project.name,
                    subtitle: command["subtitle"],
                    speaker: command["speaker"],
                    date: command["date"],
                    background: .solid(hex: command["background-hex"] ?? "#111318")
                )
            }
            let scene = CompositeScene(
                id: sceneID,
                name: command["name"],
                startSeconds: startSeconds,
                durationSeconds: parsedDuration,
                layoutID: layoutID,
                focusSourceID: focusID,
                secondarySourceID: secondaryID,
                titleCard: titleCard,
                transitionIn: transition ?? .cut
            )
            project.scenes.append(scene)
            sortScenes(&project)

        case "update":
            guard let id = command["id"], let idx = project.scenes.firstIndex(where: { $0.id == id }) else {
                throw CLIError.usage("Provide --id matching an existing scene for --action update.")
            }
            if let startSeconds = parsedTime {
                project.scenes[idx].startSeconds = startSeconds
            }
            if let duration = parsedDuration {
                project.scenes[idx].durationSeconds = duration
            }
            if let layoutID = command["layout"] {
                guard project.layout(forID: layoutID) != nil else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                project.scenes[idx].layoutID = layoutID
                project.scenes[idx].customLayout = nil
                if layoutID == "title-card" && project.scenes[idx].titleCard == nil {
                    project.scenes[idx].titleCard = CompositeTitleCard(title: command["title"] ?? project.name)
                } else if layoutID != "title-card" && command["title"] == nil {
                    project.scenes[idx].titleCard = nil
                }
            }
            if let rawFocus = command["focus"] {
                project.scenes[idx].focusSourceID = rawFocus.lowercased() == "none"
                    ? nil
                    : try validatedOptionalSourceID(rawFocus, in: project, label: "--focus")
            }
            if let rawSecondary = command["secondary"] {
                project.scenes[idx].secondarySourceID = rawSecondary.lowercased() == "none"
                    ? nil
                    : try validatedOptionalSourceID(rawSecondary, in: project, label: "--secondary")
            }
            if let name = command["name"] {
                project.scenes[idx].name = name
            }
            if let transition {
                project.scenes[idx].transitionIn = transition
            }
            if command["title"] != nil || command["subtitle"] != nil || command["speaker"] != nil
                || command["date"] != nil || command["background-hex"] != nil {
                var card = project.scenes[idx].titleCard ?? CompositeTitleCard(title: command["title"] ?? project.name)
                if let title = command["title"] { card.title = title }
                if let subtitle = command["subtitle"] { card.subtitle = subtitle }
                if let speaker = command["speaker"] { card.speaker = speaker }
                if let date = command["date"] { card.date = date }
                if let hex = command["background-hex"] { card.background = .solid(hex: hex) }
                project.scenes[idx].titleCard = card
            }
            sortScenes(&project)

        case "remove":
            guard let id = command["id"], let idx = project.scenes.firstIndex(where: { $0.id == id }) else {
                throw CLIError.usage("Provide --id matching an existing scene for --action remove.")
            }
            project.scenes.remove(at: idx)

        case "cut":
            let time = parsedTime ?? 0
            let layoutID = command["layout"] ?? project.scene(at: time)?.layoutID ?? "presenter"
            guard project.layout(forID: layoutID) != nil else {
                throw CLIError.usage("Unknown layout '\(layoutID)'.")
            }
            project = project.switchingLayout(
                at: time,
                layoutID: layoutID,
                transitionIn: transition ?? .cut,
                sceneID: command["id"]
            )
            if let idx = project.scenes.firstIndex(where: { abs($0.startSeconds - time) <= 1e-6 }) {
                if let duration = parsedDuration { project.scenes[idx].durationSeconds = duration }
                if let name = command["name"] { project.scenes[idx].name = name }
                if let focus = try validatedOptionalSourceID(command["focus"], in: project, label: "--focus") {
                    project.scenes[idx].focusSourceID = focus
                }
                if let secondary = try validatedOptionalSourceID(command["secondary"], in: project, label: "--secondary") {
                    project.scenes[idx].secondarySourceID = secondary
                }
                if layoutID == "title-card" && project.scenes[idx].titleCard == nil {
                    project.scenes[idx].titleCard = CompositeTitleCard(title: command["title"] ?? project.name)
                }
            }

        case "focus":
            let time = parsedTime ?? 0
            if let requestedFocus = try validatedOptionalSourceID(command["focus"], in: project, label: "--focus") {
                let layoutID = command["layout"] ?? project.scene(at: time)?.layoutID ?? "presenter"
                guard project.layout(forID: layoutID) != nil else {
                    throw CLIError.usage("Unknown layout '\(layoutID)'.")
                }
                project = project.switchingLayout(
                    at: time,
                    layoutID: layoutID,
                    transitionIn: transition ?? .cut,
                    sceneID: command["id"]
                )
                if let idx = project.scenes.firstIndex(where: { abs($0.startSeconds - time) <= 1e-6 }) {
                    project.scenes[idx].focusSourceID = requestedFocus
                    if let secondary = try validatedOptionalSourceID(command["secondary"], in: project, label: "--secondary") {
                        project.scenes[idx].secondarySourceID = secondary
                    }
                }
            } else {
                project = project.cyclingFocus(at: time, sceneID: command["id"])
            }

        case "title-card":
            guard let title = command["title"], !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw CLIError.usage("--title TEXT is required for --action title-card.")
            }
            let time = parsedTime ?? 0
            let duration = parsedDuration ?? 3.0
            let card = CompositeTitleCard(
                title: title,
                subtitle: command["subtitle"],
                speaker: command["speaker"],
                date: command["date"],
                background: .solid(hex: command["background-hex"] ?? "#111318")
            )
            project = project.insertingTitleCard(
                card,
                at: time,
                durationSeconds: duration,
                transitionIn: transition ?? .cut,
                sceneID: command["id"],
                shiftTimeline: false
            )
            if let name = command["name"],
               let idx = project.scenes.firstIndex(where: { abs($0.startSeconds - time) <= 1e-6 }) {
                project.scenes[idx].name = name
            }

        case "cut-redo":
            guard !project.redoMarkers.isEmpty else {
                throw CLIError.usage("Project has no redo markers to cut back to.")
            }
            if let redoID = command["redo-id"], !project.redoMarkers.contains(where: { $0.id == redoID }) {
                throw CLIError.usage("Unknown redo marker id '\(redoID)'.")
            }
            project = project.cuttingBackToRedoMarker(command["redo-id"])

        default:
            throw CLIError.usage("Unsupported scene action '\(action)'.")
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "action": action,
            "project": try json(project),
        ]
    }

    // MARK: - composite audio

    private static func mutateAudio(_ command: Invocation) throws -> [String: Any] {
        var (project, projectURL) = try loadProject(at: command.arguments[0])

        if let rawPrimary = command["primary-voice"] {
            if rawPrimary.lowercased() == "none" {
                project.audio.primaryVoiceSourceID = nil
            } else {
                guard project.source(forID: rawPrimary) != nil else {
                    throw CLIError.usage("Unknown source id '\(rawPrimary)' for --primary-voice.")
                }
                project.audio.primaryVoiceSourceID = rawPrimary
                project.audio.sourceMuted[rawPrimary] = false
            }
        }
        if let rawDuck = command["music-duck-db"] {
            project.audio.musicDuckDB = try command.number(rawDuck, in: -60...0, label: "music-duck-db")
        }
        if let rawFadeIn = command["fade-in"] {
            project.audio.fadeInSeconds = try command.number(rawFadeIn, in: 0...60, label: "fade-in")
        }
        if let rawFadeOut = command["fade-out"] {
            project.audio.fadeOutSeconds = try command.number(rawFadeOut, in: 0...60, label: "fade-out")
        }
        if let rawCeiling = command["ceiling-db"] {
            project.audio.ceilingDB = try command.number(rawCeiling, in: -24...0, label: "ceiling-db")
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "audio": try json(project.audio),
            "project": try json(project),
        ]
    }

    // MARK: - composite output

    private static func mutateOutput(_ command: Invocation) throws -> [String: Any] {
        var (project, projectURL) = try loadProject(at: command.arguments[0])

        if let rawWidth = command["width"] {
            project.output.width = try parseEvenDimension(rawWidth, label: "width", command: command)
        }
        if let rawHeight = command["height"] {
            project.output.height = try parseEvenDimension(rawHeight, label: "height", command: command)
        }
        if let rawFPS = command["fps"] {
            project.output.frameRate = try parseFrameRate(rawFPS)
        }
        if let rawContainer = command["container"] {
            let value = try command.choice(rawContainer.lowercased(), from: ["mp4", "mov"], label: "container")
            project.output.container = value == "mov" ? .mov : .mp4
        }
        if let rawCodec = command["codec"] {
            project.output.codec = try parseVideoCodec(rawCodec)
        }
        if let rawRange = command["dynamic-range"] {
            let value = try command.choice(rawRange.lowercased(), from: ["sdr", "hlg"], label: "dynamic-range")
            project.output.dynamicRange = value == "hlg" ? .hlg : .sdr
        }
        if let rawBitrate = command["bitrate"] {
            project.output.videoBitrate = try command.integer(rawBitrate, in: 100_000...500_000_000, label: "bitrate")
        }
        if let rawAudioCodec = command["audio-codec"] {
            let value = try command.choice(rawAudioCodec.lowercased(), from: ["aac", "pcm24"], label: "audio-codec")
            project.output.audioCodec = value == "pcm24" ? .pcm24 : .aac
        }
        if let rawEndPolicy = command["end-policy"] {
            project.output.endPolicy = try parseEndPolicy(rawEndPolicy)
        }
        if let rawHalfScale = command["half-scale-preview"] {
            project.output.halfScalePreview = try parseBool(rawHalfScale, label: "half-scale-preview")
        }

        try saveProject(project, to: projectURL)
        return [
            "path": projectURL.path,
            "output": try json(project.output),
            "project": try json(project),
        ]
    }

    // MARK: - composite plan

    private static func plan(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let prepared = try await prepareExecution(
            projectArgument: command.arguments[0],
            command: command,
            workspace: workspace,
            requireFilesOnDisk: false
        )
        let plan = prepared.plan

        let scenesPayload: [[String: Any]] = try plan.scenes.map { scene in
            let slotsPayload: [[String: Any]] = try scene.slots.map { plannedSlot in
                var slotRow: [String: Any] = [
                    "role": plannedSlot.slot.role.rawValue,
                    "sourceID": plannedSlot.sourceID ?? NSNull(),
                    "frameTopLeft": rectJSON(plannedSlot.frameTopLeft),
                    "frameBottomLeft": rectJSON(plannedSlot.frameBottomLeft),
                ]
                if let sourceID = plannedSlot.sourceID {
                    slotRow["sourceTimeRange"] = sourceTimeRangeJSON(
                        for: sourceID,
                        sceneStart: scene.startTime,
                        sceneEnd: scene.endTime,
                        clock: plan.clock
                    )
                } else {
                    slotRow["sourceTimeRange"] = NSNull()
                }
                if let region = plannedSlot.focusRegion {
                    slotRow["focusRegion"] = try json(region)
                }
                return slotRow
            }

            var sceneRow: [String: Any] = [
                "sceneID": scene.sceneID,
                "startSeconds": scene.startTime.seconds,
                "endSeconds": scene.endTime.seconds,
                "durationSeconds": scene.duration.seconds,
                "layoutID": scene.layout.id,
                "layoutName": scene.layout.name,
                "transitionIn": transitionJSON(scene.transitionIn),
                "slots": slotsPayload,
            ]
            if let name = scene.name { sceneRow["name"] = name }
            if let focusID = scene.focusSourceID { sceneRow["focusSourceID"] = focusID }
            if let secondaryID = scene.secondarySourceID { sceneRow["secondarySourceID"] = secondaryID }
            if let card = scene.titleCard { sceneRow["titleCard"] = try json(card) }
            return sceneRow
        }

        let audioVoicesPayload: [[String: Any]] = plan.audioVoices.map { voice in
            [
                "sourceID": voice.sourceID,
                "role": voice.role.rawValue,
                "masterOffsetSeconds": voice.masterOffset.seconds,
                "editedDurationSeconds": voice.editedDuration.seconds,
                "baseGain": voice.baseGain,
                "fadeInSeconds": voice.fadeInDuration,
                "fadeOutSeconds": voice.fadeOutDuration,
                "isPrimaryVoice": voice.isPrimaryVoice,
                "isDucked": voice.isDucked,
            ]
        }

        var response: [String: Any] = [
            "projectPath": prepared.projectURL.path,
            "projectID": plan.project.id,
            "name": plan.project.name,
            "durationSeconds": plan.duration.seconds,
            "frameCount": plan.frameCount,
            "canvasSize": [
                "width": Int(plan.canvasSize.width),
                "height": Int(plan.canvasSize.height),
            ],
            "frameRate": [
                "numerator": plan.frameRate.numerator,
                "denominator": plan.frameRate.denominator,
                "value": plan.frameRate.value,
            ],
            "ceilingDB": plan.ceilingDB,
            "workspaceApplied": workspace != nil,
            "appliedSourceEdits": prepared.sourceEdits.keys.sorted(),
            "scenes": scenesPayload,
            "audioVoices": audioVoicesPayload,
        ]
        if let workflow = prepared.workflow {
            response["workflow"] = AutomationCommands.describe(workflow)
        }
        return response
    }

    // MARK: - composite frame

    private static func frame(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let outputURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        guard outputURL.pathExtension.lowercased() == "png" else {
            throw CLIError.usage("Composite frame output must be a .png file.")
        }
        let force = command["force"] != nil
        if !force {
            try Render.requireNewFile(outputURL)
        } else {
            try requireNotDirectory(outputURL)
        }
        let timeSeconds = try command["time"].map { try command.number($0, in: 0...86_400, label: "time") } ?? 0

        let prepared = try await prepareExecution(
            projectArgument: command.arguments[1],
            command: command,
            workspace: workspace,
            requireFilesOnDisk: true
        )
        let plan = prepared.plan
        let masterTime = CMTime(seconds: timeSeconds, preferredTimescale: 600)
        let engine = GradeEngine()

        let image: CIImage
        do {
            image = try await CompositeRender.renderFrame(
                plan: plan,
                at: masterTime,
                baseDirectory: prepared.baseDirectory,
                sourceEdits: prepared.sourceEdits,
                tokenContext: TextTokenContext(fileName: plan.project.name, captureDate: Date()),
                engine: engine
            )
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite frame rendering was cancelled.")
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        let canvasRect = CGRect(origin: .zero, size: plan.canvasSize)
        guard let cgImage = engine.context.createCGImage(
            image.cropped(to: canvasRect),
            from: canvasRect,
            format: .RGBA8,
            colorSpace: GradeEngine.sRGB
        ) else {
            throw CLIError.failed("E_COMPOSITE", "Could not rasterize composited frame to CGImage.")
        }

        try writePNGAtomically(cgImage, to: outputURL, force: force)

        var response: [String: Any] = [
            "path": outputURL.path,
            "output": outputURL.path,
            "width": Int(plan.canvasSize.width),
            "height": Int(plan.canvasSize.height),
            "timeSeconds": timeSeconds,
        ]
        if let workflow = prepared.workflow {
            response["workflow"] = AutomationCommands.describe(workflow)
        }
        return response
    }

    // MARK: - composite run

    private static func runExport(_ command: Invocation, workspace: String?) async throws -> [String: Any] {
        let outputURL = URL(fileURLWithPath: WorkspaceState.path(command.arguments[0]))
        let ext = outputURL.pathExtension.lowercased()
        guard ext == "mp4" || ext == "mov" else {
            throw CLIError.usage("Composite export output must use .mp4 or .mov.")
        }
        let force = command["force"] != nil
        if !force {
            try Render.requireNewFile(outputURL)
        } else {
            try requireNotDirectory(outputURL)
        }

        var isFolder: ObjCBool = false
        let parentDir = outputURL.deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: parentDir.path, isDirectory: &isFolder), isFolder.boolValue else {
            throw CLIError.usage("The output folder does not exist: \(parentDir.path).")
        }

        let prepared = try await prepareExecution(
            projectArgument: command.arguments[1],
            command: command,
            workspace: workspace,
            requireFilesOnDisk: true
        )
        let plan = prepared.plan
        guard plan.duration > .zero else {
            throw CLIError.failed("E_COMPOSITE", "Composite project has zero duration; add media or a timed scene before exporting.")
        }
        guard ext == plan.project.output.container.rawValue else {
            throw CLIError.usage(
                "Output extension .\(ext) does not match project container .\(plan.project.output.container.rawValue). " +
                "Update the container with `composite output` or use .\(plan.project.output.container.rawValue)."
            )
        }

        let targetURL: URL
        let stageForReplace = force
        if stageForReplace {
            targetURL = parentDir.appendingPathComponent(
                ".\(outputURL.deletingPathExtension().lastPathComponent).tmp-\(UUID().uuidString).\(ext)"
            )
        } else {
            targetURL = outputURL
        }

        let exportResult: CompositionExportResult
        do {
            exportResult = try await CompositeRender.export(
                plan: plan,
                to: targetURL,
                baseDirectory: prepared.baseDirectory,
                sourceEdits: prepared.sourceEdits,
                tokenContext: TextTokenContext(fileName: plan.project.name, captureDate: Date())
            )
            if stageForReplace {
                try requireNotDirectory(outputURL)
                if Darwin.rename(targetURL.path, outputURL.path) != 0 {
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                        NSLocalizedDescriptionKey: String(cString: strerror(code)),
                    ])
                }
            }
        } catch is CancellationError {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_CANCELLED", "Composite export was cancelled.")
        } catch let failure as UnifyPublicationFailure where failure.errnoCode == EEXIST {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
        } catch let cliError as CLIError {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw cliError
        } catch {
            if stageForReplace { try? FileManager.default.removeItem(at: targetURL) }
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        var response: [String: Any] = [
            "destination": outputURL.path,
            "output": outputURL.path,
            "durationSeconds": exportResult.duration.seconds,
            "videoFramesWritten": exportResult.videoFramesWritten,
            "audioFramesWritten": exportResult.audioFramesWritten,
            "fileSizeBytes": exportResult.fileSizeBytes,
            "receipt": exportResult.receipt,
            "canvasSize": [
                "width": Int(exportResult.canvasSize.width),
                "height": Int(exportResult.canvasSize.height),
            ],
            "frameRate": [
                "numerator": exportResult.frameRate.numerator,
                "denominator": exportResult.frameRate.denominator,
                "value": exportResult.frameRate.value,
            ],
        ]
        if let workflow = prepared.workflow {
            response["workflow"] = AutomationCommands.describe(workflow)
        }
        return response
    }

    // MARK: - Shared Preparation & Workspace Edits

    private struct PreparedExecution {
        let projectURL: URL
        let baseDirectory: URL
        let plan: CompositePlan
        let sourceEdits: [String: CompositeSourceEditOverrides]
        let workflow: AutomationWorkflow?
    }

    private static func prepareExecution(
        projectArgument: String,
        command: Invocation,
        workspace: String?,
        requireFilesOnDisk: Bool
    ) async throws -> PreparedExecution {
        var (project, projectURL) = try loadProject(at: projectArgument)
        let baseDirectory = effectiveBaseDirectory(for: project, projectURL: projectURL)

        let workflow = try resolveOptionalWorkflow(command)
        if let workflow {
            do {
                project = try workflow.applyingComposite(to: project)
            } catch let error as CompositeProjectError {
                throw mapProjectError(error)
            } catch {
                throw CLIError.failed("E_AUTOMATION", error.localizedDescription)
            }
        }

        // Probe sources that exist on disk; fail early if rendering/exporting and files are missing.
        var existingSources: [CompositeSource] = []
        for source in project.sources {
            let resolvedURL = source.resolvedURL(relativeTo: baseDirectory)
            if FileManager.default.fileExists(atPath: resolvedURL.path) {
                existingSources.append(source)
            } else if requireFilesOnDisk {
                throw CLIError.failed("E_MEDIA", "Composite source '\(source.id)' is missing: \(resolvedURL.path).")
            }
        }

        var sourceDurations: [String: CMTime] = [:]
        if !existingSources.isEmpty {
            let probeProject = CompositeProject(
                name: project.name,
                sources: existingSources,
                sourceSessionDirectory: project.sourceSessionDirectory
            )
            let probes = try await probeMetadata(for: probeProject, baseDirectory: baseDirectory)
            for idx in project.sources.indices {
                let id = project.sources[idx].id
                guard let probe = probes[id] else { continue }
                project.sources[idx].isStillImage = probe.isStillImage
                project.sources[idx].hasAudio = probe.hasAudio || project.sources[idx].role == .voice || project.sources[idx].role == .music
                if let duration = probe.duration, duration.isNumeric, duration > .zero {
                    sourceDurations[id] = duration
                    if project.sources[idx].durationSeconds == nil {
                        project.sources[idx].durationSeconds = duration.seconds
                    }
                }
            }
        }

        // Resolve saved per-file edits when `--workspace FILE` is supplied.
        let sourceEdits: [String: CompositeSourceEditOverrides]
        if let workspace {
            let state = try await WorkspaceLock.acquire(WorkspaceState.path(workspace)).load()
            sourceEdits = try resolveWorkspaceSourceEdits(
                for: project.sources,
                baseDirectory: baseDirectory,
                sourceDurations: sourceDurations,
                state: state
            )
        } else {
            sourceEdits = [:]
        }

        let plan: CompositePlan
        do {
            plan = try CompositePlanner.plan(
                project,
                sourceDurations: sourceDurations,
                sourceEdits: sourceEdits
            )
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }

        return PreparedExecution(
            projectURL: projectURL,
            baseDirectory: baseDirectory,
            plan: plan,
            sourceEdits: sourceEdits,
            workflow: workflow
        )
    }

    private static func resolveWorkspaceSourceEdits(
        for sources: [CompositeSource],
        baseDirectory: URL,
        sourceDurations: [String: CMTime],
        state: WorkspaceState
    ) throws -> [String: CompositeSourceEditOverrides] {
        var overrides: [String: CompositeSourceEditOverrides] = [:]
        let styleURLs = state.styleURLs

        for source in sources {
            let url = source.resolvedURL(relativeTo: baseDirectory)
            let path = url.standardizedFileURL.path
            let hasSaved = state.decisions[path] != nil || state.files.contains(path)
            guard hasSaved else { continue }

            let grade: Grade
            do {
                grade = try state.decision(path).grade(library: styleURLs)
            } catch {
                throw CLIError.failed("E_LOOK", "Could not load saved edits for '\(source.id)' (\(path)): \(error.localizedDescription)")
            }

            let dur = sourceDurations[source.id]
                ?? source.durationSeconds.map { TimelineEdits.roundedTime($0) }
            let sourceOverrides = CompositeSourceEditOverrides.from(
                grade: grade,
                sourceDuration: dur
            )
            if !sourceOverrides.isEmpty {
                overrides[source.id] = sourceOverrides
            }
        }
        return overrides
    }

    // MARK: - Helpers

    private static func loadProject(at rawPath: String) throws -> (project: CompositeProject, url: URL) {
        let url = URL(fileURLWithPath: WorkspaceState.path(rawPath))
        do {
            return (try CompositeProject.load(from: url), url)
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_COMPOSITE", error.localizedDescription)
        }
    }

    private static func saveProject(_ project: CompositeProject, to url: URL) throws {
        do {
            try project.save(to: url)
        } catch let error as CompositeProjectError {
            throw mapProjectError(error)
        } catch {
            throw CLIError.failed("E_IO", error.localizedDescription)
        }
    }

    private static func probeMetadata(
        for project: CompositeProject,
        baseDirectory: URL
    ) async throws -> [String: CompositeSourceProbe] {
        do {
            return try await CompositeRender.probeSourceMetadata(for: project, baseDirectory: baseDirectory)
        } catch is CancellationError {
            throw CLIError.failed("E_CANCELLED", "Composite source probing was cancelled.")
        } catch {
            throw CLIError.failed("E_MEDIA", "Could not inspect Composite source media: \(error.localizedDescription)")
        }
    }

    private static func resolveOptionalWorkflow(_ command: Invocation) throws -> AutomationWorkflow? {
        guard let reference = command["workflow"] else {
            if command["saved"] != nil || command["library"] != nil {
                throw CLIError.usage("--saved and --library require --workflow.")
            }
            return nil
        }
        return try AutomationCommands.resolve(
            reference,
            saved: command["saved"] != nil,
            libraryPath: command["library"]
        )
    }

    private static func effectiveBaseDirectory(for project: CompositeProject, projectURL: URL) -> URL {
        if let sessionDir = project.sourceSessionDirectory,
           !sessionDir.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: sessionDir, isDirectory: true).standardizedFileURL
        }
        return projectURL.deletingLastPathComponent().standardizedFileURL
    }

    private static func requireNotDirectory(_ url: URL) throws {
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
            throw CLIError.failed("E_IO", "Cannot overwrite directory at '\(url.path)'.")
        }
    }

    private static func writePNGAtomically(_ cgImage: CGImage, to destination: URL, force: Bool) throws {
        try requireNotDirectory(destination)
        let parent = destination.deletingLastPathComponent()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir), isDir.boolValue else {
            throw CLIError.usage("The output folder does not exist: \(parent.path).")
        }

        if force {
            let tempURL = parent.appendingPathComponent(".\(destination.lastPathComponent).tmp-\(UUID().uuidString)")
            do {
                try writePNG(cgImage, to: tempURL)
                try requireNotDirectory(destination)
                if Darwin.rename(tempURL.path, destination.path) != 0 {
                    let code = errno
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
                        NSLocalizedDescriptionKey: String(cString: strerror(code)),
                    ])
                }
            } catch let cliError as CLIError {
                try? FileManager.default.removeItem(at: tempURL)
                throw cliError
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                throw CLIError.failed("E_IO", "Could not write PNG to '\(destination.path)': \(error.localizedDescription)")
            }
            return
        }

        let staging = try ExportStaging(beside: destination)
        defer { staging.finish() }
        let stagedFile = staging.url.appending(path: "frame.png")
        try staging.requireUnused(stagedFile)
        try writePNG(cgImage, to: stagedFile)
        try staging.recordWritten(stagedFile)
        try Render.withNewOutput(destination) {
            try staging.publish(stagedFile, to: destination)
        }
    }

    private static func writePNG(_ cgImage: CGImage, to url: URL) throws {
        guard let dest = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CLIError.failed("E_IO", "Could not create PNG destination at '\(url.path)'.")
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw CLIError.failed("E_IO", "Could not finalize PNG at '\(url.path)'.")
        }
    }

    private static func requireReadableFile(_ path: String) throws {
        var info = stat()
        guard stat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, FileManager.default.isReadableFile(atPath: path) else {
            throw CLIError.failed("E_MEDIA", "Source file is missing or unreadable: \(path).")
        }
    }

    private static func parseMultiPaths(_ raw: String, label: String) throws -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw CLIError.usage("\(label) requires at least one path.")
        }
        if trimmed.hasPrefix("[") {
            guard let data = trimmed.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String].self, from: data),
                  !decoded.isEmpty else {
                throw CLIError.usage("\(label) JSON must be a non-empty array of file paths.")
            }
            return decoded.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        }
        let items = trimmed
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !items.isEmpty else {
            throw CLIError.usage("\(label) requires at least one path.")
        }
        return items
    }

    private static func parseSourceRole(_ raw: String) throws -> CompositeSourceRole {
        guard let role = CompositeSourceRole(rawValue: raw.lowercased()) else {
            let valid = CompositeSourceRole.allCases.map(\.rawValue).joined(separator: ", ")
            throw CLIError.usage("--role must be one of \(valid).")
        }
        return role
    }

    private static func parseBool(_ raw: String, label: String) throws -> Bool {
        switch raw.lowercased() {
        case "true", "yes", "1", "on": return true
        case "false", "no", "0", "off": return false
        default: throw CLIError.usage("--\(label) must be true or false.")
        }
    }

    private static func parseOptionalInputProfile(_ raw: String) throws -> InputProfile? {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower == "none" || lower == "auto" {
            return nil
        }
        if let profile = InputProfile(cliName: lower) ?? InputProfile(rawValue: raw) {
            return profile
        }
        let choices = InputProfile.allCases.map(\.cliName).joined(separator: ", ")
        throw CLIError.usage("--input-profile must be none, auto, or one of \(choices).")
    }

    private static func parseEvenDimension(_ raw: String, label: String, command: Invocation) throws -> Int {
        let value = try command.integer(raw, in: 2...16_384, label: label)
        guard value.isMultiple(of: 2) else {
            throw CLIError.usage("--\(label) must be an even integer.")
        }
        return value
    }

    private static func parseFrameRate(_ raw: String) throws -> FrameRate {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch trimmed {
        case "23.976", "23.98": return .ntsc23_976
        case "24": return .rate24
        case "25": return .rate25
        case "29.97": return .ntsc29_97
        case "30": return .rate30
        case "47.952": return .ntsc47_952
        case "48": return .rate48
        case "50": return .rate50
        case "59.94": return .ntsc59_94
        case "60": return .rate60
        case "100": return .rate100
        case "119.88": return .ntsc119_88
        default:
            if let whole = Int(trimmed), (1...240).contains(whole) {
                return FrameRate(numerator: whole)
            }
            throw CLIError.usage("--fps must be a valid frame rate (e.g. 23.976, 24, 25, 29.97, 30, 50, 59.94, 60).")
        }
    }

    private static func parseVideoCodec(_ raw: String) throws -> MediaFormats.VideoCodec {
        switch raw.lowercased() {
        case "h264": return .h264
        case "hevc", "h265": return .hevc
        case "hevc10", "hevc-10bit": return .hevc10
        case "prores", "prores-422", "prores422": return .proRes
        case "prores-hq", "prores-422-hq", "prores422hq": return .proResHQ
        default:
            throw CLIError.usage("--codec must be one of h264, hevc, hevc10, prores, prores-hq.")
        }
    }

    private static func parseEndPolicy(_ raw: String) throws -> SourceEndPolicy {
        switch raw.lowercased() {
        case "hold", "holdlastframe", "hold-last-frame": return .holdLastFrame
        case "background", "showbackground", "show-background": return .showBackground
        default:
            throw CLIError.usage("--end-policy must be hold or background.")
        }
    }

    private static func parseTransition(_ command: Invocation) throws -> CompositeTransition? {
        let rawKind = command["transition"]
        let rawSeconds = command["transition-seconds"]
        if rawKind == nil && rawSeconds == nil {
            return nil
        }
        let kind = try command.choice((rawKind ?? "crossfade").lowercased(), from: ["cut", "crossfade"], label: "transition")
        if kind == "cut" {
            if rawSeconds != nil {
                throw CLIError.usage("--transition-seconds requires --transition crossfade.")
            }
            return .cut
        }
        let seconds = try rawSeconds.map { try command.number($0, in: 0...30, label: "transition-seconds") } ?? 0.5
        return .crossfade(durationSeconds: seconds)
    }

    private static func resolvedName(_ requested: String?, fallbackURL: URL) throws -> String {
        if let requested {
            let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CLIError.usage("--name must not be empty.") }
            return trimmed
        }
        let stem = fallbackURL.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? "Untitled Composite" : stem
    }

    private static func nextSourceID(for role: CompositeSourceRole, existing: Set<String>) -> String {
        let base = role.rawValue
        if !existing.contains(base) { return base }
        var counter = 2
        while existing.contains("\(base)-\(counter)") {
            counter += 1
        }
        return "\(base)-\(counter)"
    }

    private static func resolvedNewSceneID(_ requested: String?, in project: CompositeProject) throws -> String {
        let existing = Set(project.scenes.map(\.id))
        if let requested {
            let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw CLIError.usage("--id must not be empty.") }
            guard !existing.contains(trimmed) else {
                throw CLIError.usage("A scene with id '\(trimmed)' already exists.")
            }
            return trimmed
        }
        var counter = existing.count + 1
        while existing.contains("scene-\(counter)") {
            counter += 1
        }
        return "scene-\(counter)"
    }

    private static func validatedOptionalSourceID(
        _ raw: String?,
        in project: CompositeProject,
        label: String
    ) throws -> String? {
        guard let raw else { return nil }
        guard project.source(forID: raw) != nil else {
            throw CLIError.usage("Unknown source id '\(raw)' for \(label).")
        }
        return raw
    }

    private static func sortScenes(_ project: inout CompositeProject) {
        project.scenes = project.scenes.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.startSeconds != rhs.element.startSeconds {
                    return lhs.element.startSeconds < rhs.element.startSeconds
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func defaultFocusSourceID(in sources: [CompositeSource]) -> String? {
        if let screen = sources.first(where: { $0.role == .screen }) { return screen.id }
        if let content = sources.first(where: { $0.role == .content }) { return content.id }
        return sources.first(where: { $0.role == .camera })?.id
    }

    private static func defaultSecondarySourceID(in sources: [CompositeSource], excluding focusID: String?) -> String? {
        sources.first { ($0.role == .content || $0.role == .screen) && $0.id != focusID }?.id
    }

    private static func defaultPrimaryVoiceID(in sources: [CompositeSource]) -> String? {
        if let voice = sources.first(where: { $0.role == .voice && !$0.audioMuted }) { return voice.id }
        if let camera = sources.first(where: { $0.role == .camera && $0.hasAudio && !$0.audioMuted }) { return camera.id }
        return sources.first(where: { $0.hasAudio && $0.role != .music && !$0.audioMuted })?.id
    }

    private static func rectJSON(_ rect: CGRect) -> [String: Double] {
        [
            "x": Double(rect.origin.x),
            "y": Double(rect.origin.y),
            "width": Double(rect.size.width),
            "height": Double(rect.size.height),
        ]
    }

    private static func transitionJSON(_ transition: CompositeTransition) -> [String: Any] {
        switch transition {
        case .cut:
            return ["kind": "cut", "durationSeconds": 0.0]
        case let .crossfade(duration):
            return ["kind": "crossfade", "durationSeconds": duration]
        }
    }

    private static func sourceTimeRangeJSON(
        for sourceID: String,
        sceneStart: CMTime,
        sceneEnd: CMTime,
        clock: MultiSourceTimelineClock
    ) -> [String: Any] {
        let slotID = SourceSlotID(sourceID)
        let startSample = clock.sampleTime(for: slotID, at: sceneStart)
        let endSample = clock.sampleTime(for: slotID, at: sceneEnd)
        let timeline = clock.source(for: slotID)
        let startSeconds: Double
        if let sample = startSample {
            startSeconds = sample.sourceTime.seconds
        } else if let timeline {
            startSeconds = max(0, sceneStart.seconds - timeline.masterOffset.seconds)
        } else {
            startSeconds = 0
        }
        let endSeconds: Double
        if let sample = endSample {
            endSeconds = sample.sourceTime.seconds
        } else if let timeline {
            let localEnd = max(0, sceneEnd.seconds - timeline.masterOffset.seconds)
            endSeconds = min(localEnd, timeline.timeMap.sourceDuration.seconds)
        } else {
            endSeconds = startSeconds
        }
        return [
            "startSeconds": startSeconds,
            "endSeconds": max(startSeconds, endSeconds),
            "isHeldAtEnd": endSample?.isHeld ?? false,
            "isFrozen": startSample?.isFrozen ?? false,
        ]
    }

    private static func mapProjectError(_ error: CompositeProjectError) -> CLIError {
        switch error {
        case .ioFailed:
            return .failed("E_IO", error.localizedDescription)
        case .unsupportedVersion, .validationFailed:
            return .failed("E_INVALID", error.localizedDescription)
        }
    }
}
