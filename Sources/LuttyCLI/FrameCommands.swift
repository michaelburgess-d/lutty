import CoreMedia
import Foundation
import LuttyCore
import LuttySemantic

extension FrameCommands {
    private static func url(_ path: String) -> URL {
        URL(fileURLWithPath: WorkspaceState.path(path))
    }

    static func run(_ c: Invocation, workspace: String?, project: String?) async throws -> Any {
        do {
            switch c.command.id {
            case "frames tracks":
                return ["tracks": try json(await FrameSearch.tracks(url(c.arguments[0])))]
            case "frames find":
                return try await find(c)
            case "frames treat":
                guard workspace == nil, project == nil else {
                    throw CLIError.usage("frames treat takes an image path without --workspace or --project.")
                }
                return try treat(c)
            default:
                let state: WorkspaceState?
                if let project {
                    state = try await ProjectWorkspaceBridge.withLockedProject(at: project, exclusive: false, lastSavedIfOpen: true) { opened in
                        try ProjectWorkspaceBridge.validateCommandKind(c.command.id, for: opened.manifest)
                        return try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened).state
                    }
                } else {
                    state = try workspace.map { try WorkspaceLock.loadSnapshot(at: url($0)) }
                }
                return try await extract(c, state: state)
            }
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            throw CLIError.failed("E_EXISTS", "Output exists. Choose fresh paths. \(error.localizedDescription)")
        } catch let error as LuttyError {
            throw CLIError.failed("E_MEDIA", error.localizedDescription)
        }
    }

    private static func validateSearch(_ c: Invocation) throws {
        guard (c["srt"] != nil) != (c["track"] != nil),
              ["cue", "cue-id", "text"].filter({ c[$0] != nil }).count <= 1,
              (c["regex"] == nil && c["adjacent"] == nil) || c["text"] != nil,
              c["text"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
              c["all-matches"] == nil || c["match"] == nil else {
            throw CLIError.usage("Use one of --srt or --track, one search filter, and either --match or --all-matches.")
        }
    }

    private static func hits(_ c: Invocation, subtitles: FrameSubtitles) throws -> [FrameTarget] {
        let cues = subtitles.cues
        let matches: [FrameTarget]
        if let raw = c["cue"] ?? c["cue-id"] {
            let n = try c.integer(raw, in: 0...Int.max, label: "cue")
            let selected = cues.filter { c["cue"] != nil ? $0.number == n : $0.id == n }
            guard selected.count <= 1 else { throw CLIError.usage("Duplicate cue number. Choose --cue-id from frames find.") }
            matches = selected.map { FrameTarget(time: ($0.start + $0.end) / 2, start: $0.start, end: $0.end,
                                                 cueIDs: [$0.id], label: $0.text, sourceTime: true) }
        } else {
            do {
                matches = try FrameSearch.matches(cues, text: c["text"] ?? "", regex: c["regex"] != nil,
                                                  adjacent: c["adjacent"] != nil)
            } catch { throw CLIError.usage(error.localizedDescription) }
        }
        let sorted = matches.sorted { ($0.start ?? $0.time) < ($1.start ?? $1.time) }
        if let raw = c["match"] {
            let n = try c.integer(raw, in: 1...Int.max, label: "match")
            return n <= sorted.count ? [sorted[n - 1]] : []
        }
        return sorted
    }

    private static func find(_ c: Invocation) async throws -> [String: Any] {
        try validateSearch(c)
        guard (c["track"] != nil) == (c.arguments.count == 1) else {
            throw CLIError.usage("Use frames find --srt FILE or frames find VIDEO --track INDEX.")
        }
        let context = try c.integer(c["context"] ?? "0", in: 0...20, label: "context")
        let shift = try offset(c, "subtitle-offset")
        let track = try c["track"].map { try c.integer($0, in: 0...2_147_483_647, label: "track") }
        let input = url(c["srt"] ?? c.arguments.first ?? "")
        let files: [URL]
        if track == nil, input.hasDirectoryPath {
            files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: nil,
                                                                 options: .skipsHiddenFiles)
                .filter { ["srt", "vtt"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.path < $1.path }
        } else { files = [input] }
        var rows = [[String: Any]]()
        var warnings = [String]()
        for file in files {
            let document: FrameSubtitles
            do { document = try await FrameSearch.load(file, track: track) }
            catch where input.hasDirectoryPath && !Task.isCancelled {
                warnings.append("\(file.lastPathComponent): \(error.localizedDescription)")
                continue
            }
            warnings += document.warnings.map { "\(file.lastPathComponent): \($0)" }
            let ordered = document.cues.sorted { $0.start < $1.start }
            let byID = Dictionary(uniqueKeysWithValues: ordered.enumerated().map { ($1.id, $0) })
            for hit in try hits(c, subtitles: document) {
                guard let id = hit.cueIDs.first, let index = byID[id], let start = hit.start, let end = hit.end else { continue }
                var row: [String: Any] = ["file": file.path, "id": id, "cueIDs": hit.cueIDs,
                                          "text": hit.label ?? "", "start": start, "end": end,
                                          "adjustedStart": start + shift, "adjustedEnd": end + shift,
                                          "time": hit.time + shift]
                row["number"] = ordered[index].number
                row["track"] = track
                if context > 0 {
                    let last = hit.cueIDs.compactMap { byID[$0] }.max() ?? index
                    row["before"] = try json(Array(ordered[max(0, index - context)..<index]))
                    row["after"] = try json(Array(ordered[(last + 1)..<min(ordered.count, last + 1 + context)]))
                }
                rows.append(row)
            }
        }
        return ["matches": rows, "count": rows.count, "warnings": warnings]
    }

    private static func offset(_ c: Invocation, _ name: String) throws -> Double {
        try c.number(c[name] ?? "0", in: -86_400...86_400, label: name)
    }

    private static func seconds(_ raw: String) throws -> Double {
        do { return try FrameSearch.seconds(raw) }
        catch { throw CLIError.usage(error.localizedDescription) }
    }

    private static func targets(_ c: Invocation, video: URL, state: WorkspaceState?,
                                options: FrameOptions) async throws -> ([FrameTarget], [String], String?) {
        let subtitle = c["srt"] != nil || c["track"] != nil
        let creditSubtitles = options.credit?.hasSubtitles == true
        let range = c["from"] != nil || c["to"] != nil
        let moments = c["moments"] != nil
        let window = c["around"] != nil || c["before"] != nil || c["after"] != nil
        let during = c["during-cue"] != nil
        let spans = c["moment-ranges"] != nil
        let selectors = [subtitle, range, moments, c["at"] != nil].filter { $0 }.count
        guard selectors == 1 || (selectors == 0 && options.pick != "sample" && !window && c["offset"] == nil),
              !during || subtitle, !spans || moments, subtitle || c["anchor"] == nil,
              !window || !(range || during || spans),
              c["around"] == nil || (c["before"] == nil && c["after"] == nil),
              subtitle || (searchValues + searchFlags + ["all-matches"]).allSatisfy({
                  c[$0] == nil || ($0 == "subtitle-offset" && creditSubtitles)
              }) else {
            throw CLIError.usage("Select one of --at, --from/--to, subtitles or Moments. Use only one window style. See lutty-cli help frames.")
        }
        var targets = [FrameTarget]()
        var warnings = [String]()
        var trackLabel: String?
        if subtitle {
            try validateSearch(c)
            let track = try c["track"].map { try c.integer($0, in: 0...2_147_483_647, label: "track") }
            let file = c["srt"].map(url) ?? video
            let document = try await FrameSearch.load(file, track: track)
            trackLabel = track.map { "stream \($0)" } ?? file.path
            warnings = document.warnings
            targets = try hits(c, subtitles: document)
            guard targets.count <= 1 || c["all-matches"] != nil else {
                throw CLIError.usage("\(targets.count) matches. Choose --match N or --all-matches.")
            }
        } else if range {
            guard let a = c["from"], let b = c["to"] else { throw CLIError.usage("Supply both --from and --to.") }
            let start = try seconds(a)
            let end = try seconds(b)
            guard end > start else { throw CLIError.usage("--to must be later than --from.") }
            targets = [FrameTarget(time: (start + end) / 2, start: start, end: end)]
        } else if let raw = c["at"] {
            targets = try raw.components(separatedBy: ",").map { FrameTarget(time: try seconds($0)) }
        } else if moments {
            guard let state, c["moments"] == "kept" else { throw CLIError.usage("--moments kept requires --project or --workspace.") }
            targets = state.moments(for: video.path).moments.filter { $0.state == .kept }.map {
                FrameTarget(time: $0.sourceTime.seconds, start: $0.sourceStart.seconds, end: $0.sourceEnd.seconds,
                            label: $0.label, sourceTime: true)
            }
        } else { return ([], [], nil) }
        guard !targets.isEmpty else { throw CLIError.failed("E_MEDIA", "No targets matched. Try frames find or media moments list.") }
        let anchor = try c.choice(c["anchor"] ?? "middle", from: ["start", "middle", "end"], label: "anchor")
        let shift = try offset(c, "offset") + (subtitle ? offset(c, "subtitle-offset") : 0)
        let before = try c.number(c["around"] ?? c["before"] ?? "0", in: 0...86_400, label: "before")
        let after = try c.number(c["around"] ?? c["after"] ?? "0", in: 0...86_400, label: "after")
        guard !window || before + after > 0 else { throw CLIError.usage("Window must be positive.") }
        if options.stepFrames == nil && !window && !range && !during && !spans && (options.count != 1 || options.pick != "sample") {
            throw CLIError.usage("Give a window such as --around 2.5 for multiple frames or smart selection.")
        }
        for i in targets.indices {
            var t = targets[i]
            if anchor == "start" { t.time = t.start ?? t.time }
            if anchor == "end" { t.time = t.end ?? t.time }
            t.time += shift
            if range || during || spans {
                t.start = t.start.map { $0 + shift }
                t.end = t.end.map { $0 + shift }
            } else {
                t.start = window ? t.time - before : nil
                t.end = window ? t.time + after : nil
            }
            targets[i] = t
        }
        return (targets, warnings, trackLabel)
    }
}

extension FrameCommands {
    private static func fontFamily(_ c: Invocation, _ option: String) throws -> String? {
        guard let raw = c[option] else { return nil }
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let family = FrameCredit.fontFamilies.first(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else {
            throw CLIError.usage("Supply an installed font family for --\(option).")
        }
        return family
    }

    private static func credit(_ c: Invocation) throws -> FrameCredit? {
        let title = c["credit-title"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard title?.isEmpty != true else { throw CLIError.usage("Supply a non-empty --credit-title.") }
        let independent = c["credit-srt"] != nil || c["credit-track"] != nil
        guard c["credit-srt"] == nil || c["credit-track"] == nil else {
            throw CLIError.usage("Choose either --credit-srt or --credit-track.")
        }
        let subtitle = independent || c["credit-subtitle"] != nil
        guard title != nil || c["credit-font"] == nil else { throw CLIError.usage("--credit-font needs --credit-title.") }
        guard subtitle || c["subtitle-font"] == nil else { throw CLIError.usage("--subtitle-font needs credit subtitles.") }
        guard subtitle || title != nil else {
            guard c["credit-scale"] == nil else { throw CLIError.usage("--credit-scale needs a title or subtitles.") }
            return nil
        }
        let scale = try c.number(c["credit-scale"] ?? "1", in: 0.75...1.5, label: "credit-scale")
        let creditFont = try fontFamily(c, "credit-font")
        guard subtitle else { return FrameCredit(title: title ?? "", scale: scale, creditFont: creditFont) }
        let file = c[independent ? "credit-srt" : "srt"].map(url)
        let track = try c[independent ? "credit-track" : "track"].map {
            try c.integer($0, in: 0...2_147_483_647, label: "credit track")
        }
        guard file != nil || track != nil else {
            throw CLIError.usage("--credit-subtitle needs --srt or --track. With --at use --credit-srt FILE or --credit-track INDEX.")
        }
        return FrameCredit(title: title ?? "", scale: scale, subtitleOffset: try offset(c, "subtitle-offset"),
                           sidecar: file, track: track, creditFont: creditFont,
                           subtitleFont: try fontFamily(c, "subtitle-font"))
    }

    /// The look chosen with `--style` or `--lut`, and `--strength`.
    static func layer(_ c: Invocation, _ prefix: String) throws -> FrameLook? {
        let style = prefix + "style"
        let lut = prefix + "lut"
        let strength = prefix + "strength"
        guard c[style] == nil || c[lut] == nil else {
            throw CLIError.usage("Choose either --\(style) or --\(lut).")
        }
        let amount = try c.number(c[strength] ?? "1", in: 0...1, label: strength)
        if let path = c[lut] {
            let file = url(path)
            guard file.pathExtension.lowercased() == "cube" else {
                throw CLIError.usage("Supply a .cube file for --\(lut).")
            }
            return FrameLook(style: "lut", strength: amount, lut: file)
        }
        guard let name = c[style] else {
            guard c[strength] == nil else {
                throw CLIError.usage("--\(strength) needs --\(style) or --\(lut).")
            }
            return nil
        }
        let selected = try c.choice(name, from: styles, label: style)
        return selected == "original" ? nil : FrameLook(style: selected, strength: amount)
    }

    private static func treatment(_ c: Invocation, defaultColour: String) throws -> FrameOptions {
        var options = FrameOptions()
        options.stillColour = try c.choice(c["still-colour"] ?? defaultColour, from: stillColours, label: "still-colour")
        options.filmLook = try layer(c, "")
        options.bookLook = try layer(c, "book-")
        return options
    }

    private static func treat(_ c: Invocation) throws -> [String: Any] {
        let input = url(c.arguments[0])
        let output = url(c.arguments[1])
        let formats = ["png", "jpg", "jpeg"]
        guard formats.contains(input.pathExtension.lowercased()), formats.contains(output.pathExtension.lowercased()) else {
            throw CLIError.usage("frames treat requires JPEG or PNG input and output paths.")
        }
        let options = try treatment(c, defaultColour: "srgb")
        try FrameFinder.treat(input: input, output: output, options: options)
        var result: [String: Any] = ["input": input.path, "output": output.path]
        result["stillColour"] = options.stillColour
        result["filmLook"] = try options.filmLook.map(json)
        result["bookLook"] = try options.bookLook.map(json)
        return result
    }

    private static func settings(_ c: Invocation) throws -> FrameOptions {
        var options = try treatment(c, defaultColour: "auto")
        options.credit = try credit(c)
        let visual = c["visual"] != nil || c["reference"] != nil
        let mode = c["pick"] ?? (visual ? "visual" : c["favourites"] != nil ? "personal" : "sample")
        options.pick = try c.choice(mode, from: FrameFinder.modes, label: "pick")
        let interval = ["around", "before", "after", "from", "during-cue", "moment-ranges"].contains { c[$0] != nil }
        let defaultCount = mode == "per-shot" ? 0 : mode == "best" || (!interval && mode == "sample") ? 1 : 5
        options.count = try c["count"].map { try c.integer($0, in: 1...10_000, label: "count") } ?? defaultCount
        options.limit = try c.integer(c["limit"] ?? "600", in: 1...1_200, label: "limit")
        options.distribution = try c.choice(c["distribution"] ?? "uniform", from: ["uniform", "normal"], label: "distribution")
        options.sigma = try c["sigma"].map { try c.number($0, in: 0.000_001...86_400, label: "sigma") }
        options.edited = try c.choice(c["render"] ?? "source", from: ["source", "edited"], label: "render") == "edited"
        options.includeFrameFX = c["include-frame-fx"] != nil
        options.includeText = c["include-text"] != nil
        if let raw = c["step-frames"] {
            let incompatible = ["distribution", "sigma", "seed", "random", "visual", "reference", "favourites",
                                "limit", "quality", "diversity", "proximity", "relevance"]
            guard !interval, c["to"] == nil, mode == "sample", !options.edited,
                  incompatible.allSatisfy({ c[$0] == nil }), c["count"] != nil, options.count <= 200 else {
                throw CLIError.usage("--step-frames needs --count 1…200 and a source point. Omit time windows, distributions and ranking.")
            }
            options.stepFrames = try c.integer(raw, in: 1...Int(Int32.max), label: "step-frames")
        }
        guard !options.includeFrameFX || options.edited else { throw CLIError.usage("--include-frame-fx requires --render edited.") }
        guard options.sigma == nil || options.distribution == "normal" else { throw CLIError.usage("Use --sigma with --distribution normal.") }
        guard mode == "sample" || (c["distribution"] == nil && c["random"] == nil && c["seed"] == nil) else {
            throw CLIError.usage("Smart ranking replaces time sampling. Omit --distribution, --random and --seed.")
        }
        if c["random"] != nil || c["seed"] != nil {
            guard let raw = c["seed"], let seed = UInt64(raw), c["random"] != nil else {
                throw CLIError.usage("Use --random --seed N with a nonnegative integer seed.")
            }
            options.seed = seed
        }
        guard mode != "visual" || visual, !visual || mode != "sample",
              mode != "personal" || c["favourites"] != nil else {
            throw CLIError.usage("Visual ranking needs --visual TEXT or --reference IMAGE. Personal ranking needs --favourites DIR.")
        }
        if let query = c["visual"] {
            guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw CLIError.usage("Supply visual search text.") }
            options.visual = query
        }
        options.reference = c["reference"].map(url)
        if let path = c["favourites"] {
            options.favourites = try FileManager.default.contentsOfDirectory(at: url(path), includingPropertiesForKeys: nil,
                                                                             options: .skipsHiddenFiles)
                .filter(MediaFormats.isStill).sorted { $0.path < $1.path }
            guard !options.favourites.isEmpty else { throw CLIError.usage("No favourite stills found.") }
        }
        for name in ["quality", "diversity", "proximity", "relevance"] {
            if let raw = c[name] { options.weights[name] = try c.number(raw, in: 0...1, label: name) }
        }
        return options
    }

    private static func extract(_ c: Invocation, state: WorkspaceState?) async throws -> [String: Any] {
        var args = c.arguments[...]
        let video: URL
        if let state { video = try state.video() }
        else if let path = args.popFirst() { video = url(path) }
        else { throw CLIError.usage("Provide VIDEO or a workspace/project before frames extract.") }
        guard args.count <= 1 else { throw CLIError.usage("When using --project or --workspace, supply only the destination.") }
        let sheetOnly = c["sheet-only"] != nil
        let directory = sheetOnly ? nil : args.first.map(url)
        let dryRun = c["dry-run"] != nil
        let save = c["save-plan"].map(url)
        guard ["contact-sheet", "sheet", "sheet-only"].filter({ c[$0] != nil }).count <= 1,
              c["contact-sheet"] == nil || directory != nil else {
            throw CLIError.usage("Use --contact-sheet with a directory, --sheet PATH or --sheet-only PATH.")
        }
        let sheet = (c["sheet-only"] ?? c["sheet"]).map(url)
            ?? (c["contact-sheet"] == nil ? nil : directory?.appendingPathComponent("contact-sheet.jpg"))
        guard directory != nil || dryRun || sheetOnly || save != nil else {
            throw CLIError.usage("Specify DIR, --dry-run, --sheet-only FILE or --save-plan FILE.")
        }
        var replay: FramePlan?
        if let path = c["plan"] {
            guard (selectionValues + selectionFlags + searchValues + searchFlags + ["include-text"]).allSatisfy({ c[$0] == nil }) else {
                throw CLIError.usage("--plan already specifies the selected frames and render settings.")
            }
            replay = try JSONDecoder().decode(FramePlan.self, from: Data(contentsOf: url(path)))
        }
        var options = try replay?.options ?? settings(c)
        if let format = c["format"] {
            options.format = try c.choice(format, from: ["png", "jpg", "jpeg"], label: "format")
        }
        var grade: Grade?
        if options.edited {
            guard let state else { throw CLIError.usage("--render edited requires --project or --workspace.") }
            var loaded = try state.decision(video.path).grade(library: state.styleURLs)
            loaded.textTokenContext = await TextCommands.tokenContext(for: video.path, in: state, overlays: loaded.textOverlays)
            grade = loaded
        }
        var plan: FramePlan
        if var replay {
            replay.options = options
            plan = replay
        } else {
            let (requests, warnings, track) = try await targets(c, video: video, state: state, options: options)
            plan = try await FrameFinder.plan(source: video, grade: grade, targets: requests, options: options)
            plan.warnings += warnings
            plan.track = track
        }
        let delivered = try await FrameFinder.export(source: video, grade: grade, plan: plan, directory: directory,
                                                      sheet: sheet, numbersSheet: c["contact-sheet"] != nil,
                                                      savePlan: save, dryRun: dryRun)
        var result = try json(delivered) as? [String: Any] ?? [:]
        result["count"] = delivered.picks.count
        result["dryRun"] = dryRun
        result["video"] = video.path
        result["directory"] = directory?.path
        result["manifest"] = directory.map {
            FrameFinder.numbered($0.appendingPathComponent("frames.json"), delivered.setNumber).path
        }
        result["sheet"] = sheet.map {
            c["contact-sheet"] == nil ? $0.path : FrameFinder.numbered($0, delivered.setNumber).path
        }
        result["savedPlan"] = save?.path
        return result
    }
}
