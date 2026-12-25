import Foundation
import LuttyCore
import LuttyFoundation
import LuttyProject

/// Numbered sequences of short clips cut from one film, saved in the project as `clips.json`.
enum ClipCommands {
    static let commands: [Command] = [
        Command("clips find FILE --split moments|silence [--lead-in S] [--lead-out S] [--min-length S] [--short merge|drop]",
                1...1, values: ["split", "lead-in", "lead-out", "min-length", "short"]),
        Command("clips show FILE", 1...1),
        Command("clips add FILE --start S --end S [--title T]", 1...1, values: ["start", "end", "title"]),
        Command("clips set FILE N [--start S] [--end S] [--title T] [--include on|off]",
                2...2, values: ["start", "end", "title", "include"]),
        Command("clips move FILE N --to M", 2...2, values: ["to"]),
        Command("clips split FILE N --at S", 2...2, values: ["at"]),
        Command("clips merge FILE N", 2...2),
        Command("clips remove FILE N", 2...2),
        Command("clips undo"),
        Command("clips redo"),
        Command("clips export FILE FOLDER [--preset ID] [--name PATTERN] [--dry-run]",
                2...2, values: ["preset", "name"], flags: ["dry-run"]),
    ]

    /// The project as it was read. Slow media work runs after the lock is released.
    private struct Snapshot {
        var state: WorkspaceState
        var sequences: ProjectClipSequences
        var media: Set<String>
    }

    static func run(_ c: Invocation, project: String?) async throws -> Any {
        guard let project else { throw CLIError.usage("Provide --project PATH.luttyproj before \(c.command.id).") }
        do {
            switch c.command.id {
            case "clips find":
                return try await find(c, project)
            case "clips show":
                let snapshot = try await read(project, c)
                let film = try resolveFilm(c.arguments[0], media: snapshot.media)
                var result = summary(snapshot.sequences)
                if let sequence = snapshot.sequences[film.path] {
                    result["exists"] = true
                    result.merge(sequenceDetail(sequence)) { _, new in new }
                } else {
                    result["exists"] = false
                    result.merge(sequenceDetail(ClipSequence(path: film.path))) { _, new in new }
                }
                return result
            case "clips add":
                return try await add(c, project)
            case "clips set":
                return try await set(c, project)
            case "clips move":
                guard let rawTo = c["to"] else { throw CLIError.usage("Give the new position with --to M.") }
                let target = try c.integer(rawTo, in: 1...Int(Int32.max), label: "to")
                return try await edit(project, c, "Move Clip") { sequence in
                    let id = try clipID(c.arguments[1], in: sequence)
                    try sequence.move([id], to: target - 1)
                }
            case "clips split":
                guard let rawAt = c["at"] else { throw CLIError.usage("Give the split time with --at S.") }
                let at = try parseSeconds(rawAt, label: "at")
                return try await edit(project, c, "Split Clip") { sequence in
                    let id = try clipID(c.arguments[1], in: sequence)
                    try sequence.split(id, at: at)
                }
            case "clips merge":
                return try await edit(project, c, "Merge Clips") { sequence in
                    let id = try clipID(c.arguments[1], in: sequence)
                    try sequence.mergeWithNext(id)
                }
            case "clips remove":
                return try await edit(project, c, "Remove Clip") { sequence in
                    let id = try clipID(c.arguments[1], in: sequence)
                    try sequence.remove([id])
                }
            case "clips undo", "clips redo":
                let undoes = c.command.id == "clips undo"
                var label: String?
                var result = try await change(project, c) { sequences, _ in
                    label = undoes ? sequences.undo() : sequences.redo()
                    guard label != nil else {
                        throw CLIError.failed(
                            "E_NO_HISTORY",
                            "There is nothing to \(undoes ? "undo" : "redo") in this project’s clip sequences."
                        )
                    }
                    return nil
                }
                result[undoes ? "undone" : "redone"] = label
                return result
            case "clips export":
                return try await export(c, project)
            default:
                throw CLIError.pending(c.command.id)
            }
        } catch let error as LuttyError {
            throw CLIError.failed("E_CLIPS", error.localizedDescription)
        }
    }

    // MARK: - Reading and saving

    private static func read(_ project: String, _ c: Invocation) async throws -> Snapshot {
        try await ProjectWorkspaceBridge.withLockedProject(at: project, exclusive: false) { opened in
            try ProjectWorkspaceBridge.validateCommandKind(c.command.id, for: opened.manifest)
            let state = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened).state
            return Snapshot(state: state, sequences: opened.clipSequences ?? ProjectClipSequences(),
                            media: projectMediaPaths(in: opened))
        }
    }

    /// Saves one change. `body` returns the film path to report, or nil for none.
    private static func change(
        _ project: String,
        _ c: Invocation,
        _ body: (inout ProjectClipSequences, Set<String>) throws -> String?
    ) async throws -> [String: Any] {
        try await ProjectWorkspaceBridge.withLockedProject(at: project, exclusive: true) { opened in
            try ProjectWorkspaceBridge.validateCommandKind(c.command.id, for: opened.manifest)
            var sequences = opened.clipSequences ?? ProjectClipSequences()
            let before = sequences
            let media = projectMediaPaths(in: opened)
            let reportedPath: String?
            do {
                reportedPath = try body(&sequences, media)
            } catch let error as LuttyError {
                throw CLIError.failed("E_CLIPS", error.localizedDescription)
            }
            if sequences != before {
                try ProjectPackageStore.saveClipSequences(sequences, in: opened.packageURL)
                opened.clipSequences = sequences
            }
            var result = summary(sequences)
            result["changed"] = sequences != before
            if let reportedPath, let sequence = sequences[reportedPath] {
                result.merge(sequenceDetail(sequence)) { _, new in new }
            }
            return result
        }
    }

    private static func edit(
        _ project: String,
        _ c: Invocation,
        _ label: String,
        _ body: (inout ClipSequence) throws -> Void
    ) async throws -> [String: Any] {
        try await change(project, c) { sequences, media in
            let film = try resolveFilm(c.arguments[0], media: media)
            try sequences.edit(film.path, label, body)
            return film.path
        }
    }

    private static func projectMediaPaths(in opened: OpenedProjectPackage) -> Set<String> {
        Set(opened.resolvedMedia.map {
            LibraryPathKey.normalizedFilePath($0.resolvedURL?.path ?? $0.updatedRef.absolutePath)
        })
    }

    private static func resolveFilm(_ raw: String, media: Set<String>) throws -> URL {
        let normalised = LibraryPathKey.normalizedFilePath(WorkspaceState.path(raw))
        let resolved: String
        if media.contains(normalised) {
            resolved = normalised
        } else {
            let mediaNormalised = WorkspaceState.mediaPath(raw)
            if media.contains(mediaNormalised) {
                resolved = mediaNormalised
            } else {
                let byName = media.filter { URL(fileURLWithPath: $0).lastPathComponent == raw }
                if byName.count == 1, let only = byName.first {
                    resolved = only
                } else {
                    let candidate = URL(fileURLWithPath: normalised)
                    throw CLIError.failed(
                        "E_MEDIA",
                        "\(candidate.lastPathComponent) is not in this project. Add it with project media add first."
                    )
                }
            }
        }
        let url = URL(fileURLWithPath: resolved)
        guard GradeEngine.isVideo(url) else {
            throw CLIError.usage("\(url.lastPathComponent) is not a video.")
        }
        return url
    }

    private static func clipID(_ raw: String, in sequence: ClipSequence) throws -> UUID {
        if let id = UUID(uuidString: raw) {
            guard sequence.clips.contains(where: { $0.id == id }) else {
                throw CLIError.failed("E_CLIPS", "This sequence has no clip \(raw).")
            }
            return id
        }
        guard let position = Int(raw), sequence.clips.indices.contains(position - 1) else {
            throw CLIError.failed("E_CLIPS", "This sequence has no clip \(raw). It holds \(sequence.clips.count).")
        }
        return sequence.clips[position - 1].id
    }

    private static func parseSeconds(_ raw: String, label: String) throws -> Double {
        do {
            return try FrameSearch.seconds(raw)
        } catch {
            throw CLIError.usage("Invalid --\(label): \(error.localizedDescription)")
        }
    }

    // MARK: - Commands that read media

    private static func find(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        guard let rawSplit = c["split"] else {
            throw CLIError.usage("Choose how to split with --split moments or --split silence.")
        }
        let splitName = try c.choice(rawSplit, from: ["moments", "silence"], label: "split")
        let split: ClipSplit = splitName == "moments" ? .moments : .silence

        var rules = ClipRules()
        if let rawLeadIn = c["lead-in"] {
            rules.leadIn = try c.number(rawLeadIn, in: 0...60, label: "lead-in")
        }
        if let rawLeadOut = c["lead-out"] {
            rules.leadOut = try c.number(rawLeadOut, in: 0...60, label: "lead-out")
        }
        if let rawMin = c["min-length"] {
            rules.minimumLength = try c.number(rawMin, in: 0...3_600, label: "min-length")
        }
        if let rawShort = c["short"] {
            let shortName = try c.choice(rawShort, from: ["merge", "drop"], label: "short")
            rules.shortClips = shortName == "drop" ? .drop : .merge
        }

        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let moments = snapshot.state.moments(for: film.path)
        let clips = try await ClipFinder.find(in: film, split: split, moments: moments, rules: rules)

        return try await change(project, c) { sequences, _ in
            var sequence = ClipSequence(path: film.path, split: split, rules: rules, clips: clips)
            if let existing = sequences[film.path] {
                sequence.namePattern = existing.namePattern
            }
            sequences.set(sequence, "Find Clips")
            return film.path
        }
    }

    private static func add(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        guard let rawStart = c["start"], let rawEnd = c["end"] else {
            throw CLIError.usage("Give the clip range with --start S and --end S.")
        }
        let start = try parseSeconds(rawStart, label: "start")
        let end = try parseSeconds(rawEnd, label: "end")
        let title = c["title"] ?? ""

        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let duration = try await GradeEngine.videoInfo(film).duration
        let clip = SequenceClip(start: start, end: end, title: title, isIncluded: true)

        return try await change(project, c) { sequences, _ in
            if sequences[film.path] != nil {
                try sequences.edit(film.path, "Add Clip") { try $0.add(clip, duration: duration) }
            } else {
                var created = ClipSequence(path: film.path, split: .manual)
                try created.add(clip, duration: duration)
                sequences.set(created, "Add Clip")
            }
            return film.path
        }
    }

    private static func set(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        guard ["start", "end", "title", "include"].contains(where: { c[$0] != nil }) else {
            throw CLIError.usage("Provide at least one of --start, --end, --title, or --include.")
        }
        let start = try c["start"].map { try parseSeconds($0, label: "start") }
        let end = try c["end"].map { try parseSeconds($0, label: "end") }
        let include = try c["include"].map { try c.choice($0, from: ["on", "off"], label: "include") == "on" }
        let title = c["title"]

        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let duration = try await GradeEngine.videoInfo(film).duration

        return try await edit(project, c, "Edit Clip") { sequence in
            let id = try clipID(c.arguments[1], in: sequence)
            try sequence.update(id, duration: duration) { clip in
                if let start { clip.start = start }
                if let end { clip.end = end }
                if let title { clip.title = title }
                if let include { clip.isIncluded = include }
            }
        }
    }

    private static func export(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        guard var sequence = snapshot.sequences[film.path] else {
            throw CLIError.failed(
                "E_CLIPS",
                "This project has no clip sequence for \(film.lastPathComponent). Run clips find or clips add first."
            )
        }
        if let pattern = c["name"] {
            sequence.namePattern = pattern
        }
        let preset = c["preset"] ?? ExportPresetCatalog.originalID
        let folder = URL(fileURLWithPath: WorkspaceState.path(c.arguments[1]))
        let options = ClipExportOptions(preset: preset)
        let filmGrade = try await grade(film, in: snapshot.state)
        let dryRun = c["dry-run"] != nil

        if dryRun {
            let planned = try await ClipExport.plan(sequence, grade: filmGrade, to: folder, options: options)
            return [
                "file": film.path,
                "folder": folder.path,
                "preset": preset,
                "namePattern": sequence.namePattern,
                "dryRun": true,
                "count": planned.count,
                "clips": planned.map(plannedRow),
            ]
        }

        let result = try await ClipExport.run(sequence, grade: filmGrade, to: folder, options: options, progress: nil)
        return [
            "file": film.path,
            "folder": folder.path,
            "preset": preset,
            "namePattern": sequence.namePattern,
            "dryRun": false,
            "count": result.saved.count,
            "saved": result.saved.map(plannedRow),
            "failed": result.failed.map { ["id": $0.id.uuidString, "title": $0.title, "reason": $0.reason] },
        ]
    }

    private static func grade(_ file: URL, in state: WorkspaceState) async throws -> Grade {
        await PreviewMedia.CameraLogTags.shared.inspect(file)
        var grade = try state.decision(file.path).grade(library: state.styleURLs)
        grade.textTokenContext = await TextCommands.tokenContext(for: file.path, in: state, overlays: grade.textOverlays)
        return grade
    }

    // MARK: - Formatting

    private static func summary(_ sequences: ProjectClipSequences) -> [String: Any] {
        ["undo": sequences.undoLabel ?? NSNull(), "redo": sequences.redoLabel ?? NSNull()]
    }

    private static func sequenceDetail(_ sequence: ClipSequence) -> [String: Any] {
        [
            "file": sequence.path,
            "split": sequence.split.rawValue,
            "namePattern": sequence.namePattern,
            "rules": [
                "leadIn": sequence.rules.leadIn,
                "leadOut": sequence.rules.leadOut,
                "minimumLength": sequence.rules.minimumLength,
                "shortClips": sequence.rules.shortClips.rawValue,
            ] as [String: Any],
            "count": sequence.clips.count,
            "clips": sequence.clips.enumerated().map { index, clip in
                [
                    "position": index + 1,
                    "id": clip.id.uuidString,
                    "start": clip.start,
                    "end": clip.end,
                    "duration": max(0, clip.end - clip.start),
                    "title": clip.title,
                    "displayTitle": sequence.displayTitle(clip),
                    "included": clip.isIncluded,
                ] as [String: Any]
            },
        ]
    }

    private static func plannedRow(_ item: PlannedClip) -> [String: Any] {
        var row: [String: Any] = [
            "id": item.id.uuidString,
            "index": item.index,
            "title": item.title,
            "start": item.start,
            "end": item.end,
            "duration": item.duration,
            "file": item.file.path,
            "filename": item.file.lastPathComponent,
        ]
        if let problem = item.problem { row["problem"] = problem }
        return row
    }
}
