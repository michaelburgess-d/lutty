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
        Command("clips titles FILE [--dry-run]", 1...1, flags: ["dry-run"]),
        Command("clips options FILE [--name PATTERN] [--shape original|9x16|1x1|4x5] [--captions on|off] [--title-card on|off] [--title-style ID]",
                1...1, values: ["name", "shape", "captions", "title-card", "title-style"]),
        Command("clips export FILE FOLDER [--preset ID] [--name PATTERN] [--shape original|9x16|1x1|4x5] [--captions on|off] [--title-card on|off] [--title-style ID] [--dry-run]",
                2...2, values: ["preset", "name", "shape", "captions", "title-card", "title-style"], flags: ["dry-run"]),
        Command("clips chapters FILE [OUTPUT.txt]", 1...2),
        Command("clips contents FILE [OUTPUT.csv] [--preset ID]", 1...2, values: ["preset"]),
    ]

    /// The project as it was read. Slow media work runs after the lock is released.
    private struct Snapshot {
        var projectID: UUID
        var projectPath: String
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
            case "clips titles":
                return try await titles(c, project)
            case "clips options":
                return try await options(c, project)
            case "clips export":
                return try await export(c, project)
            case "clips chapters":
                return try await chapters(c, project)
            case "clips contents":
                return try await contents(c, project)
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
            try ProjectWorkspaceBridge.validateCommandKind(c.command.id, in: opened)
            let state = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened).state
            return Snapshot(
                projectID: opened.manifest.id,
                projectPath: opened.packageURL.path,
                state: state,
                sequences: opened.clips ?? ProjectClipSequences(),
                media: projectMediaPaths(in: opened)
            )
        }
    }

    /// Saves one change. `body` returns the film path to report, or nil for none.
    private static func change(
        _ project: String,
        _ c: Invocation,
        _ body: (inout ProjectClipSequences, Set<String>) throws -> String?
    ) async throws -> [String: Any] {
        try await ProjectWorkspaceBridge.withLockedProject(at: project, exclusive: true) { opened in
            try ProjectWorkspaceBridge.validateCommandKind(c.command.id, in: opened)
            var sequences = opened.clips ?? ProjectClipSequences()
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
                opened.clips = sequences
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

    private static func parseShapes(_ raw: String) throws -> [ClipShape] {
        let parts = raw.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else {
            throw CLIError.usage("Invalid --shape '\(raw)'. Choose from original, 9x16, 1x1, 4x5 (comma-separated).")
        }
        var shapes: [ClipShape] = []
        shapes.reserveCapacity(parts.count)
        for part in parts {
            guard let shape = ClipShape(rawValue: part) else {
                throw CLIError.usage("Invalid --shape '\(part)'. Choose from original, 9x16, 1x1, 4x5 (comma-separated).")
            }
            if !shapes.contains(shape) {
                shapes.append(shape)
            }
        }
        return shapes
    }

    private static func parseCaptions(_ raw: String, invocation c: Invocation) throws -> Bool {
        try c.choice(raw, from: ["on", "off"], label: "captions") == "on"
    }

    private static func parseTitleCard(_ c: Invocation) throws -> (isOn: Bool?, style: TextPreset?) {
        let isOn = try c["title-card"].map { try c.choice($0, from: ["on", "off"], label: "title-card") == "on" }
        let style = try c["title-style"].map { raw in
            try c.choice(raw, from: ClipTitleCard.styles.map(\.rawValue), label: "title-style")
        }
        return (isOn, style.flatMap(ClipTitleCard.style(id:)))
    }

    private static func savedSequence(for film: URL, in snapshot: Snapshot) throws -> ClipSequence {
        guard let sequence = snapshot.sequences[film.path] else {
            throw CLIError.failed(
                "E_CLIPS",
                "This project has no clip sequence for \(film.lastPathComponent). Run clips find or clips add first."
            )
        }
        return sequence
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

        return try await change(project, c) { sequences, media in
            let lockedFilm = try resolveFilm(c.arguments[0], media: media)
            var sequence = ClipSequence(path: lockedFilm.path, split: split, rules: rules, clips: clips)
            if let existing = sequences[lockedFilm.path] {
                sequence.namePattern = existing.namePattern
                sequence.shapes = existing.shapes
                sequence.captions = existing.captions
                sequence.captionTrack = existing.captionTrack
                sequence.titleCard = existing.titleCard
                sequence.titleStyle = existing.titleStyle
            }
            sequences.set(sequence, "Find Clips")
            return lockedFilm.path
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

        return try await change(project, c) { sequences, media in
            let lockedFilm = try resolveFilm(c.arguments[0], media: media)
            if sequences[lockedFilm.path] != nil {
                try sequences.edit(lockedFilm.path, "Add Clip") { try $0.add(clip, duration: duration) }
            } else {
                var created = ClipSequence(path: lockedFilm.path, split: .manual)
                try created.add(clip, duration: duration)
                sequences.set(created, "Add Clip")
            }
            return lockedFilm.path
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
                if let title {
                    clip.title = title
                    clip.suggestedTitle = nil
                }
                if let include { clip.isIncluded = include }
            }
        }
    }

    /// Slow reading happens before the lock. The titles go only to clips that still have no typed title.
    private static func titles(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let sequence = try savedSequence(for: film, in: snapshot)
        let found = try await ClipTitles.suggest(for: sequence, grade: grade(film, in: snapshot.state))
        guard let source = found.source else {
            throw CLIError.failed(
                "E_NO_SPEECH",
                "\(ClipTitles.noWordsReason) Run transcript analyze on the video first, or put an .srt file beside it."
            )
        }
        let dryRun = c["dry-run"] != nil
        var result: [String: Any]
        if dryRun {
            var preview = sequence
            preview.applySuggestedTitles(found.titles)
            result = summary(snapshot.sequences)
            result["changed"] = false
            result.merge(sequenceDetail(preview)) { _, new in new }
        } else {
            result = try await edit(project, c, "Suggest Titles") { $0.applySuggestedTitles(found.titles) }
        }
        result["dryRun"] = dryRun
        result["source"] = source.rawValue
        result["suggested"] = sequence.clips.enumerated().compactMap { index, clip in
            found.titles[clip.id].map { ["position": index + 1, "id": clip.id.uuidString, "title": $0] as [String: Any] }
        }
        result["noSpeech"] = sequence.clips.enumerated().compactMap { index, clip in
            found.silentClips.contains(clip.id) ? index + 1 : nil
        }
        return result
    }

    private static func options(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let namePattern = c["name"]
        let shapes = try c["shape"].map(parseShapes)
        let captions = try c["captions"].map { try parseCaptions($0, invocation: c) }
        let card = try parseTitleCard(c)
        let hasUpdates = namePattern != nil || shapes != nil || captions != nil || card.isOn != nil || card.style != nil

        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let subtitleSource = await ClipCaptions.inspect(film: film)

        if !hasUpdates {
            let sequence = snapshot.sequences[film.path] ?? ClipSequence(path: film.path)
            var result = summary(snapshot.sequences)
            result["exists"] = snapshot.sequences[film.path] != nil
            result["file"] = film.path
            result["namePattern"] = sequence.namePattern
            result["shapes"] = sequence.shapes.map(\.rawValue)
            result["captions"] = sequence.captions
            result["titleCard"] = sequence.titleCard
            result["titleStyle"] = sequence.titleStyle.rawValue
            result["captionsAvailable"] = subtitleSource.isAvailable
            if let reason = subtitleSource.unavailableReason {
                result["captionsUnavailableReason"] = reason
            }
            return result
        }

        if captions == true, !subtitleSource.isAvailable {
            throw CLIError.failed("E_CLIPS", subtitleSource.unavailableReason ?? "This video has no subtitles.")
        }

        var result = try await change(project, c) { sequences, media in
            let lockedFilm = try resolveFilm(c.arguments[0], media: media)
            if sequences[lockedFilm.path] != nil {
                try sequences.edit(lockedFilm.path, "Change Clip Options") { sequence in
                    if let namePattern { sequence.namePattern = namePattern }
                    if let shapes { sequence.shapes = shapes }
                    if let captions { sequence.captions = captions }
                    if let isOn = card.isOn { sequence.titleCard = isOn }
                    if let style = card.style { sequence.titleStyle = style }
                }
            } else {
                var created = ClipSequence(path: lockedFilm.path, split: .manual)
                if let namePattern { created.namePattern = namePattern }
                if let shapes { created.shapes = shapes }
                if let captions { created.captions = captions }
                if let isOn = card.isOn { created.titleCard = isOn }
                if let style = card.style { created.titleStyle = style }
                sequences.set(created, "Change Clip Options")
            }
            return lockedFilm.path
        }
        result["captionsAvailable"] = subtitleSource.isAvailable
        if let reason = subtitleSource.unavailableReason {
            result["captionsUnavailableReason"] = reason
        }
        return result
    }

    private static func export(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let overrideShapes = try c["shape"].map(parseShapes)
        let overrideCaptions = try c["captions"].map { try parseCaptions($0, invocation: c) }
        let card = try parseTitleCard(c)

        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        var sequence = try savedSequence(for: film, in: snapshot)
        if let pattern = c["name"] {
            sequence.namePattern = pattern
        }
        if let overrideShapes {
            sequence.shapes = overrideShapes
        }
        if let overrideCaptions {
            sequence.captions = overrideCaptions
        }
        if let isOn = card.isOn { sequence.titleCard = isOn }
        if let style = card.style { sequence.titleStyle = style }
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
                "shapes": sequence.shapes.map(\.rawValue),
                "captions": sequence.captions,
                "titleCard": sequence.titleCard,
                "titleStyle": sequence.titleStyle.rawValue,
                "dryRun": true,
                "count": planned.count,
                "clips": planned.map(plannedRow),
            ]
        }

        let decision = snapshot.state.decision(film.path)
        let projectID = snapshot.projectID, projectPath = snapshot.projectPath
        let result = try await ClipExport.run(
            sequence, grade: filmGrade, to: folder, options: options,
            onSaved: { [sequence] outputs in
                await SharedCommands.recordProjectExport(
                    source: film, outputs: outputs, decision: decision, presetID: preset,
                    projectID: projectID, projectPath: projectPath, clipSequence: sequence
                )
            }
        )
        return [
            "file": film.path,
            "folder": folder.path,
            "preset": preset,
            "namePattern": sequence.namePattern,
            "shapes": sequence.shapes.map(\.rawValue),
            "captions": sequence.captions,
            "titleCard": sequence.titleCard,
            "titleStyle": sequence.titleStyle.rawValue,
            "dryRun": false,
            "count": result.saved.count,
            "saved": result.saved.map(plannedRow),
            "failed": result.failed.map { [
                "id": $0.id.uuidString,
                "title": $0.title,
                "shape": $0.shape.rawValue,
                "reason": $0.reason,
            ] },
        ]
    }

    private static func chapters(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let sequence = try savedSequence(for: film, in: snapshot)
        let filmGrade = try await grade(film, in: snapshot.state)
        let list = try await ClipChapters.build(sequence, grade: filmGrade)

        let outputPath = try writeOutput(c) { try ClipChapters.write(list, to: $0) }

        var response: [String: Any] = [
            "file": film.path,
            "count": list.chapters.count,
            "text": list.text,
            "warnings": list.warnings,
            "chapters": list.chapters.map { chapter in
                var entry: [String: Any] = [
                    "seconds": chapter.seconds,
                    "timestamp": chapter.timestamp,
                    "title": chapter.title,
                ]
                if let clipID = chapter.clipID {
                    entry["clipID"] = clipID.uuidString
                }
                return entry
            },
        ]
        if let outputPath {
            response["output"] = outputPath
        }
        return response
    }

    private static func contents(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let snapshot = try await read(project, c)
        let film = try resolveFilm(c.arguments[0], media: snapshot.media)
        let sequence = try savedSequence(for: film, in: snapshot)
        let filmGrade = try await grade(film, in: snapshot.state)
        let options = ClipExportOptions(preset: c["preset"] ?? ExportPresetCatalog.originalID)
        let rows = try await ClipContents.build(sequence, grade: filmGrade, options: options)
        let outputPath = try writeOutput(c) { try ClipContents.write(rows, to: $0) }
        var response: [String: Any] = [
            "file": film.path,
            "count": rows.count,
            "text": ClipContents.csv(rows),
            "clips": rows.map { row in
                [
                    "number": row.number, "title": row.title, "start": row.start, "end": row.end,
                    "length": row.length, "files": row.files,
                ] as [String: Any]
            },
        ]
        if let outputPath { response["output"] = outputPath }
        return response
    }

    /// Writes the optional second argument with `write`, never over an existing file, and returns its path.
    private static func writeOutput(_ c: Invocation, _ write: (URL) throws -> Void) throws -> String? {
        guard c.arguments.count == 2 else { return nil }
        let outputURL = URL(fileURLWithPath: WorkspaceState.path(c.arguments[1])).standardizedFileURL
        if FileManager.default.fileExists(atPath: outputURL.path) {
            throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
        }
        do {
            try write(outputURL)
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            throw CLIError.failed("E_EXISTS", "Output already exists at \(outputURL.path).")
        }
        return outputURL.path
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
            "shapes": sequence.shapes.map(\.rawValue),
            "captions": sequence.captions,
            "titleCard": sequence.titleCard,
            "titleStyle": sequence.titleStyle.rawValue,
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
                    "titleSuggested": clip.hasTitle && clip.hasAutomaticTitle,
                    "displayTitle": sequence.displayTitle(clip, number: index + 1),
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
            "shape": item.shape.rawValue,
            "start": item.start,
            "end": item.end,
            "duration": item.duration,
            "file": item.file.path,
            "filename": item.file.lastPathComponent,
        ]
        if let captionsFile = item.captionsFile {
            row["captionsFile"] = captionsFile.path
            row["captionsFilename"] = captionsFile.lastPathComponent
        }
        if let captionsNote = item.captionsNote { row["captionsNote"] = captionsNote }
        if item.titleCard { row["titleCard"] = true }
        if let titleCardNote = item.titleCardNote { row["titleCardNote"] = titleCardNote }
        if let note = item.note { row["note"] = note }
        if let problem = item.problem { row["problem"] = problem }
        return row
    }
}
