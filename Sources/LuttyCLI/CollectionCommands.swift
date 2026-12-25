import CoreMedia
import Foundation
import LuttyCollection
import LuttyCore
import LuttyFoundation
import LuttyProject
import LuttySemantic

/// Named collections of photos and film frames, saved in the project.
enum CollectionCommands {
    static let commands: [Command] = [
        Command("collection list"),
        Command("collection show NAME", 1...1),
        Command("collection create NAME", 1...1),
        Command("collection rename NAME NEW", 2...2),
        Command("collection duplicate NAME [NEW]", 1...2),
        Command("collection delete NAME", 1...1),
        Command("collection add NAME PHOTO... | NAME FILM (--at TIME,... | --plan FILE [--picks N,...]) [--position N] [--edits on|off] [--repeat] [--dry-run]",
                2...5_001, values: ["at", "plan", "picks", "position", "edits"], flags: ["repeat", "dry-run"]),
        Command("collection move NAME PICTURE... --to N", 2...5_001, values: ["to"]),
        Command("collection remove NAME PICTURE...", 2...5_001),
        Command("collection set NAME PICTURE... [--rating 0-5] [--note TEXT] [--pin on|off] [--step N | --at TIME] [--focus X,Y|centre]",
                2...5_001, values: ["rating", "note", "pin", "step", "at", "focus"]),
        Command("collection look NAME [--source FILE | --picture N,...] [--layer film|collection] (--style STYLE | --lut FILE | --strength N | --clear) [--strength N]",
                1...1, values: ["source", "picture", "layer", "style", "lut", "strength"], flags: ["clear"]),
        Command("collection source NAME FILE [--edits on|off] [--title TEXT] [--accept]",
                2...2, values: ["edits", "title"], flags: ["accept"]),
        Command("collection search NAME TEXT [--source FILE] [--limit N] [--no-text]", 2...2,
                values: ["source", "limit"], flags: ["no-text"]),
        Command("collection undo"),
        Command("collection redo"),
        Command("collection export NAME DIR [--format png|jpeg] [--contact-sheet] [--credits] [--skip-missing] [--dry-run]",
                2...2, values: ["format"], flags: ["contact-sheet", "credits", "skip-missing", "dry-run"]),
        Command("collection proof NAME FILE.pdf [--page a4|a5|letter|square] [--orientation landscape|portrait] [--layout single|pair|contact-sheet] [--columns 2-6] [--fit whole|fill] [--margin MM] [--captions] [--credits] [--skip-missing] [--dry-run]",
                2...2, values: ["page", "orientation", "layout", "columns", "fit", "margin"], flags: ["captions", "credits", "skip-missing", "dry-run"]),
    ] + CollectionStyleCommands.commands

    /// The project as it was read. Slow work on it runs after the lock is let go.
    struct Snapshot {
        var state: WorkspaceState
        var collections: ProjectCollections
        var media: Set<String>
    }

    static func run(_ c: Invocation, project: String?) async throws -> Any {
        do {
            switch c.command.id {
            case "collection style list":
                return try CollectionStyleCommands.list()
            case "collection style show":
                return try CollectionStyleCommands.show(c)
            case "collection style rename":
                return try CollectionStyleCommands.rename(c)
            case "collection style remove":
                return try CollectionStyleCommands.remove(c)
            default:
                break
            }
        } catch let error as CollectionPageStyleExistsError {
            throw CLIError.failed("E_EXISTS", "\(error.errorDescription ?? "That page style already exists.") Pass --replace to overwrite it.")
        } catch let error as LuttyError {
            throw CLIError.failed("E_COLLECTION", error.localizedDescription)
        }
        guard let project else { throw CLIError.usage("Provide --project PATH.luttyproj before \(c.command.id).") }
        do {
            switch c.command.id {
            case "collection list":
                let collections = try await read(project, c).collections
                return summary(collections).merging(["collections": collections.items.map(row)]) { $1 }
            case "collection show":
                let collections = try await read(project, c).collections
                return summary(collections).merging(try detail(find(c.arguments[0], in: collections))) { $1 }
            case "collection create":
                return try await change(project, c) { try $0.create(c.arguments[0]) }
            case "collection rename":
                return try await change(project, c) {
                    let id = try find(c.arguments[0], in: $0).id
                    try $0.rename(id, to: c.arguments[1])
                    return id
                }
            case "collection duplicate":
                return try await change(project, c) {
                    let original = try find(c.arguments[0], in: $0)
                    return try $0.duplicate(original.id, as: c.arguments.count > 1 ? c.arguments[1] : $0.freeName(original.name))
                }
            case "collection delete":
                return try await change(project, c) {
                    try $0.delete(find(c.arguments[0], in: $0).id)
                    return nil
                }
            case "collection undo", "collection redo":
                let undoes = c.command.id == "collection undo"
                var label: String?
                var result = try await change(project, c) {
                    label = undoes ? $0.undo() : $0.redo()
                    guard label != nil else {
                        throw CLIError.failed("E_NO_HISTORY", "There is nothing to \(undoes ? "undo" : "redo") in this project’s collections.")
                    }
                    return nil
                }
                result[undoes ? "undone" : "redone"] = label
                return result
            case "collection add":
                return try await add(c, project)
            case "collection move":
                guard let raw = c["to"] else { throw CLIError.usage("Give the new position with --to N.") }
                let position = try c.integer(raw, in: 1...Int(Int32.max), label: "to")
                return try await edit(project, c, "Move Pictures") {
                    try $0.move(pictures(c.arguments.dropFirst(), in: $0), to: position - 1)
                }
            case "collection remove":
                return try await edit(project, c, "Remove Pictures") {
                    try $0.remove(pictures(c.arguments.dropFirst(), in: $0))
                }
            case "collection set":
                return try await set(c, project)
            case "collection look":
                return try await look(c, project)
            case "collection source":
                return try await source(c, project)
            case "collection export":
                return try await export(c, project)
            case "collection search":
                return try await search(c, project)
            case "collection proof":
                return try await proof(c, project)
            case "collection page":
                return try await CollectionStyleCommands.page(c, project)
            case "collection style save":
                return try await CollectionStyleCommands.save(c, project)
            case "collection style apply":
                return try await CollectionStyleCommands.apply(c, project)
            default:
                throw CLIError.pending(c.command.id)
            }
        } catch let error as CollectionPageStyleExistsError {
            throw CLIError.failed("E_EXISTS", "\(error.errorDescription ?? "That page style already exists.") Pass --replace to overwrite it.")
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            throw CLIError.failed("E_EXISTS", "Output exists. Choose a fresh folder. \(error.localizedDescription)")
        } catch let error as LuttyError {
            throw CLIError.failed("E_COLLECTION", error.localizedDescription)
        }
    }

    // MARK: - Reading and saving

    static func read(_ project: String, _ c: Invocation) async throws -> Snapshot {
        try await ProjectWorkspaceBridge.withLockedProject(at: project, exclusive: false) { opened in
            try ProjectWorkspaceBridge.validateCommandKind(c.command.id, for: opened.manifest)
            let state = try await ProjectWorkspaceBridge.hydrateWorkspaceState(from: opened).state
            return Snapshot(state: state, collections: opened.collections ?? ProjectCollections(),
                            media: Set(opened.resolvedMedia.map {
                                LibraryPathKey.normalizedFilePath($0.resolvedURL?.path ?? $0.updatedRef.absolutePath)
                            }))
        }
    }

    /// Saves one change. `body` returns the collection to report, or nil for none.
    static func change(_ project: String, _ c: Invocation,
                       _ body: (inout ProjectCollections) throws -> UUID?) async throws -> [String: Any] {
        try await ProjectWorkspaceBridge.withLockedProject(at: project, exclusive: true) { opened in
            try ProjectWorkspaceBridge.validateCommandKind(c.command.id, for: opened.manifest)
            var collections = opened.collections ?? ProjectCollections()
            let before = collections
            let id: UUID?
            // Reported as they are, before the project's own error mapping.
            do { id = try body(&collections) }
            catch let error as LuttyError { throw CLIError.failed("E_COLLECTION", error.localizedDescription) }
            if collections != before {
                try ProjectPackageStore.saveCollections(collections, in: opened.packageURL)
                opened.collections = collections
            }
            var result = summary(collections)
            result["changed"] = collections != before
            if let collection = id.flatMap({ collections[$0] }) {
                result["collection"] = row(collection)
                result["pictures"] = try collection.placements.enumerated().map { try picture($1, at: $0, in: collection) }
            }
            return result
        }
    }

    static func edit(_ project: String, _ c: Invocation, _ label: String,
                     _ body: (inout MediaCollection) throws -> Void) async throws -> [String: Any] {
        try await change(project, c) {
            let id = try find(c.arguments[0], in: $0).id
            try $0.edit(id, label, body)
            return id
        }
    }

    static func find(_ name: String, in collections: ProjectCollections) throws -> MediaCollection {
        guard let collection = collections.named(name) else {
            throw CLIError.failed("E_COLLECTION", "This project has no collection named \(name).")
        }
        return collection
    }

    /// Pictures given by position, from 1, or by ID.
    private static func pictures(_ names: some Sequence<String>, in collection: MediaCollection) throws -> Set<UUID> {
        Set(try names.map { name in
            if let id = UUID(uuidString: name) {
                guard collection.placements.contains(where: { $0.id == id }) else {
                    throw CLIError.failed("E_COLLECTION", "\(collection.name) has no picture \(name).")
                }
                return id
            }
            guard let position = Int(name), collection.placements.indices.contains(position - 1) else {
                throw CLIError.failed("E_COLLECTION", "\(collection.name) has no picture \(name). It holds \(collection.placements.count).")
            }
            return collection.placements[position - 1].id
        })
    }

    private static func source(_ path: String, in collection: MediaCollection) throws -> CollectionSource {
        let file = WorkspaceState.mediaPath(path)
        let named = collection.sources.filter { $0.name == path }
        guard let source = collection.sources.first(where: { $0.path == file }) ?? (named.count == 1 ? named[0] : nil) else {
            throw CLIError.failed("E_COLLECTION", "\(path) is not in \(collection.name).")
        }
        return source
    }

    static func toggle(_ c: Invocation, _ name: String) throws -> Bool? {
        try c[name].map { try c.choice($0, from: ["on", "off"], label: name) == "on" }
    }

    // MARK: - Results

    static func summary(_ collections: ProjectCollections) -> [String: Any] {
        ["undo": collections.undoLabel ?? NSNull(), "redo": collections.redoLabel ?? NSNull()]
    }

    static func row(_ collection: MediaCollection) -> [String: Any] {
        ["id": collection.id.uuidString, "name": collection.name, "count": collection.placements.count,
         "sources": collection.sources.count]
    }

    private static func detail(_ collection: MediaCollection) throws -> [String: Any] {
        var result = row(collection)
        result["look"] = try collection.look.map(json)
        result["pageStyle"] = CollectionStyleCommands.stylePayload(collection.effectivePageStyle())
        result["sources"] = try collection.sources.map { source in
            var row: [String: Any] = ["id": source.id.uuidString, "file": source.path, "kind": source.kind.rawValue,
                                      "state": source.state().rawValue]
            row["look"] = try source.look.map(json)
            row["title"] = source.credit?.title
            if let credit = source.credit {
                row["creditFont"] = credit.creditFont ?? NSNull()
                row["subtitleFont"] = credit.subtitleFont ?? NSNull()
                row["creditScale"] = credit.scale
            }
            return row
        }
        result["pictures"] = try collection.placements.enumerated().map { try picture($1, at: $0, in: collection) }
        return result
    }

    private static func picture(_ placement: CollectionPlacement, at index: Int,
                                in collection: MediaCollection) throws -> [String: Any] {
        var row: [String: Any] = ["position": index + 1, "id": placement.id.uuidString,
                                  "file": collection.source(of: placement)?.path ?? "", "edits": placement.showsEdits,
                                  "pinned": placement.isPinned, "rating": placement.rating, "note": placement.note]
        if let frame = placement.frame {
            row["seconds"] = frame.seconds
            row["timecode"] = FrameSearch.timecode(frame.seconds)
            row["value"] = frame.value
            row["timescale"] = frame.timescale
            if !frame.cueIDs.isEmpty { row["cueIDs"] = frame.cueIDs }
        }
        // What it is drawn with. `ownLook` lists the layers that differ from the shared ones.
        let looks = collection.looks(for: placement)
        row["look"] = try looks.source.map(json)
        row["collectionLook"] = try looks.collection.map(json)
        row["ownLook"] = [placement.look == nil ? nil : "film", placement.collectionLook == nil ? nil : "collection"].compactMap { $0 }
        if let focal = placement.focalPoint {
            row["focus"] = ["x": focal.x, "y": focal.y]
        }
        return row
    }

    // MARK: - Changes that read media

    private static func add(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let files = c.arguments.dropFirst().map { URL(fileURLWithPath: LibraryPathKey.normalizedFilePath(WorkspaceState.path($0))) }
        let frames = c["at"] != nil || c["plan"] != nil
        let films = files.filter(MediaFormats.isVideo)
        guard c["at"] == nil || c["plan"] == nil, c["picks"] == nil || c["plan"] != nil,
              c["plan"] == nil || c["edits"] == nil else {
            throw CLIError.usage("Use --at, or --plan with optional --picks. A plan already says whether it shows edits.")
        }
        guard frames ? files.count == 1 && films.count == 1 : films.isEmpty else {
            throw CLIError.usage(frames ? "Give one film with --at or --plan."
                : "Choose frames of \(films[0].lastPathComponent) with --at TIME or --plan FILE, one film at a time.")
        }
        let position = try c["position"].map { try c.integer($0, in: 1...Int(Int32.max), label: "position") }
        let edits = try toggle(c, "edits")
        let snapshot = try await read(project, c)
        let collection = try find(c.arguments[0], in: snapshot.collections)
        if let file = files.first(where: { !snapshot.media.contains($0.mediaFile.path) }) {
            throw CLIError.failed("E_MEDIA", "\(file.lastPathComponent) is not in this project. Add it with project media add first.")
        }
        let additions: [CollectionAddition]
        if let raw = c["at"] {
            let times: [Double]
            do { times = try raw.components(separatedBy: ",").map(FrameSearch.seconds) }
            catch { throw CLIError.usage(error.localizedDescription) }
            additions = try await CollectionIntake.frames(files[0], at: times, showsEdits: edits ?? false)
        } else if let path = c["plan"] {
            let plan: FramePlan
            do { plan = try JSONDecoder().decode(FramePlan.self, from: Data(contentsOf: URL(fileURLWithPath: WorkspaceState.path(path)))) }
            catch { throw CLIError.failed("E_MEDIA", "That saved selection can’t be read. \(error.localizedDescription)") }
            let picks = try c["picks"].map { Set(try $0.components(separatedBy: ",").map { try c.integer($0, in: 1...Int.max, label: "picks") }) }
            let grade = plan.options.edited ? try await grade(files[0], in: snapshot.state) : nil
            additions = try await CollectionIntake.picks(files[0], grade: grade, plan: plan, picks: picks)
        } else {
            additions = try files.map { try CollectionIntake.photo($0, showsEdits: edits ?? true) }
        }
        var added: [UUID] = []
        func apply(_ collection: inout MediaCollection) throws {
            added = try collection.add(additions, at: position.map { $0 - 1 }, repeats: c["repeat"] != nil)
        }
        var result: [String: Any]
        if c["dry-run"] != nil {
            var copy = collection
            try apply(&copy)
            result = summary(snapshot.collections)
            result["collection"] = row(copy)
            result["pictures"] = try copy.placements.enumerated().map { try picture($1, at: $0, in: copy) }
        } else {
            result = try await edit(project, c, "Add Pictures", apply)
        }
        result["dryRun"] = c["dry-run"] != nil
        result["added"] = added.map(\.uuidString)
        result["alreadyThere"] = additions.count - added.count
        return result
    }

    private static func set(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        guard ["rating", "note", "pin", "step", "at", "focus"].contains(where: { c[$0] != nil }), c["step"] == nil || c["at"] == nil else {
            throw CLIError.usage("Give --rating, --note, --pin, --focus, and one of --step or --at.")
        }
        let rating = try c["rating"].map { try c.integer($0, in: 0...5, label: "rating") }
        let pin = try toggle(c, "pin")
        let step = try c["step"].map { try c.integer($0, in: -10_000...10_000, label: "step") }
        let focusOverride: (hasFocus: Bool, point: CollectionFocalPoint?) = try {
            guard let raw = c["focus"] else { return (false, nil) }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed == "centre" || trimmed == "center" {
                return (true, nil)
            }
            let parts = trimmed.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2 else {
                throw CLIError.usage("Give --focus as X,Y (each from 0 to 1) or centre.")
            }
            let x = try c.number(parts[0].trimmingCharacters(in: .whitespaces), in: CollectionFocalPoint.range, label: "focus")
            let y = try c.number(parts[1].trimmingCharacters(in: .whitespaces), in: CollectionFocalPoint.range, label: "focus")
            return (true, CollectionFocalPoint(x: x, y: y).normalized)
        }()
        var moved: [UUID: (from: CollectionFrame, to: CollectionFrame)] = [:]
        if step != nil || c["at"] != nil {
            let collection = try find(c.arguments[0], in: await read(project, c).collections)
            let chosen = try pictures(c.arguments.dropFirst(), in: collection)
            for placement in collection.placements where chosen.contains(placement.id) {
                guard let frame = placement.frame, let source = collection.source(of: placement) else {
                    throw CLIError.failed("E_COLLECTION", "A photo has no other frames.")
                }
                var next: CollectionFrame
                if let step {
                    next = try await CollectionIntake.step(frame, by: step, in: source)
                } else {
                    let time: Double
                    do { time = try FrameSearch.seconds(c["at"] ?? "") } catch { throw CLIError.usage(error.localizedDescription) }
                    try source.requireReady()
                    guard let found = try await CollectionIntake.frames(source.url, at: [time]).first?.placement.frame else { continue }
                    next = found
                    next.editedTime = frame.editedTime.map { $0 + next.seconds - frame.seconds }
                }
                moved[placement.id] = (frame, next)
            }
        }
        let undoLabel: String = if step != nil || c["at"] != nil {
            "Change Frame"
        } else if focusOverride.hasFocus, rating == nil, c["note"] == nil, pin == nil {
            focusOverride.point == nil ? "Centre Focal Point" : "Move Focal Point"
        } else {
            "Change Pictures"
        }
        return try await edit(project, c, undoLabel) { collection in
            let name = collection.name
            try collection.update(pictures(c.arguments.dropFirst(), in: collection)) { placement in
                if let rating { placement.rating = rating }
                if let note = c["note"] { placement.note = note }
                if let pin { placement.isPinned = pin }
                if focusOverride.hasFocus { placement.focalPoint = focusOverride.point }
                guard step != nil || c["at"] != nil else { return }
                guard let change = moved[placement.id], placement.frame == change.from else {
                    throw LuttyError.message("\(name) changed. Try again.")
                }
                placement.frame = change.to
            }
        }
    }

    private static func look(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        guard c["source"] == nil || c["picture"] == nil else { throw CLIError.usage("Use either --source or --picture.") }
        let clears = c["clear"] != nil
        let chooses = c["style"] != nil || c["lut"] != nil
        guard clears ? !chooses && c["strength"] == nil : chooses || c["strength"] != nil else {
            throw CLIError.usage("Choose --style, --lut, --strength or --clear.")
        }
        let target = c["source"] != nil ? "film" : c["picture"] != nil ? nil : "collection"
        let layer = try c.choice(c["layer"] ?? target ?? "film", from: ["film", "collection"], label: "layer")
        guard target == nil || layer == target else {
            throw CLIError.usage("Name the film with --source, or the pictures with --picture, for that layer.")
        }
        let chosen = chooses ? try FrameCommands.layer(c, "") : nil
        if chosen?.style == "lut", chosen?.fingerprint == nil { throw CLIError.failed("E_MEDIA", "That LUT can’t be read.") }
        if let lut = chosen?.lut { _ = try Cube(file: lut) }
        let strength = try c["strength"].map { try c.number($0, in: 0...1, label: "strength") }
        func next(_ current: FrameLook?) throws -> FrameLook? {
            if clears || chooses { return chosen }
            guard var look = current, look.style != "original", let strength else {
                throw LuttyError.message("There is no look here to change the strength of. Add --style or --lut.")
            }
            look.strength = strength
            return look
        }
        return try await edit(project, c, "Change Look") { collection in
            if let file = c["source"] {
                try collection.updateSource(source(file, in: collection).id) { $0.look = try next($0.look) }
            } else if let names = c["picture"] {
                let shown = collection
                try collection.update(pictures(names.split(separator: ",").map(String.init), in: collection)) {
                    let looks = shown.looks(for: $0)
                    // Clearing follows the shared look again. Choosing "original" here means no look for this picture.
                    let none = clears ? nil : FrameLook(style: "original")
                    if layer == "film" { $0.look = try next(looks.source) ?? none }
                    else { $0.collectionLook = try next(looks.collection) ?? none }
                }
            } else {
                collection.look = try next(collection.look)
            }
        }
    }

    private static func source(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let edits = try toggle(c, "edits")
        guard edits != nil || c["title"] != nil || c["accept"] != nil else {
            throw CLIError.usage("Choose --edits on|off, --title TEXT or --accept.")
        }
        var accepted: CollectionRevision?
        var checked: [CollectionFrame] = []
        if c["accept"] != nil {
            let collection = try find(c.arguments[0], in: await read(project, c).collections)
            let source = try source(c.arguments[1], in: collection)
            checked = collection.placements.filter { $0.sourceID == source.id }.compactMap(\.frame)
            accepted = try await CollectionIntake.accept(source, frames: checked)
        }
        return try await edit(project, c, accepted == nil ? "Change File" : "Use Changed File") { collection in
            let source = try source(c.arguments[1], in: collection)
            let used = collection.placements.filter { $0.sourceID == source.id }
            if let accepted {
                guard used.compactMap(\.frame) == checked else { throw LuttyError.message("\(collection.name) changed. Try again.") }
                try collection.updateSource(source.id) { $0.revision = accepted }
            }
            if let title = c["title"]?.trimmingCharacters(in: .whitespacesAndNewlines) {
                // A page style applied before the title keeps its credit type.
                let type = collection.pageStyle?.creditTypography ?? .init()
                try collection.updateSource(source.id) {
                    guard $0.kind == .film else { throw LuttyError.message("Only films have a title.") }
                    var fresh = FrameCredit(title: title, scale: type.scale)
                    fresh.creditFont = type.creditFont
                    fresh.subtitleFont = type.subtitleFont
                    var credit = $0.credit ?? fresh
                    credit.title = title
                    $0.credit = title.isEmpty && !credit.hasSubtitles ? nil : credit
                }
            }
            if let edits { try collection.update(Set(used.map(\.id))) { $0.showsEdits = edits } }
        }
    }

    private static func export(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        var options = CollectionExportOptions()
        options.format = try c.choice(c["format"] ?? "png", from: ["png", "jpg", "jpeg"], label: "format")
        options.contactSheet = c["contact-sheet"] != nil
        options.credited = c["credits"] != nil
        options.skipsUnavailable = c["skip-missing"] != nil
        let snapshot = try await read(project, c)
        let collection = try find(c.arguments[0], in: snapshot.collections)
        let directory = URL(fileURLWithPath: WorkspaceState.path(c.arguments[1]))
        let grades = c["dry-run"] == nil ? try await grades(collection, in: snapshot.state) : [:]
        let renderer = CollectionRenderer { grades[$0.path] }
        let written = try await CollectionDelivery.export(collection, using: renderer, to: directory, options: options,
                                                           dryRun: c["dry-run"] != nil)
        var result = try json(written) as? [String: Any] ?? [:]
        result["count"] = written.pictures.count
        result["directory"] = directory.path
        result["dryRun"] = c["dry-run"] != nil
        return result
    }

    private static func search(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let limit = try c.integer(c["limit"] ?? "50", in: 1...10_000, label: "limit")
        let collection = try find(c.arguments[0], in: await read(project, c).collections)
        let only = try c["source"].map { Set([try source($0, in: collection).id]) }
        let found = try await CollectionSearch.find(c.arguments[1], in: collection, sources: only,
                                                    includeText: c["no-text"] == nil)
        var result = try json(found) as? [String: Any] ?? [:]
        result["matches"] = try found.matches.prefix(limit).map(json)
        result["count"] = found.matches.count
        return result
    }

    private static func proof(_ c: Invocation, _ project: String) async throws -> [String: Any] {
        let pageOverride = try c["page"].map { raw -> CollectionProofOptions.Page in
            let name = try c.choice(raw, from: CollectionProofOptions.Page.allCases.map(\.rawValue), label: "page")
            return CollectionProofOptions.Page(rawValue: name) ?? .a4
        }
        let portraitOverride = try c["orientation"].map {
            try c.choice($0, from: ["landscape", "portrait"], label: "orientation") == "portrait"
        }
        let layoutOptions = try CollectionStyleCommands.parseLayoutOptions(c)
        let marginOverride = try c["margin"].map {
            try c.number($0, in: CollectionProofOptions.margins, label: "margin")
        }
        let snapshot = try await read(project, c)
        let collection = try find(c.arguments[0], in: snapshot.collections)
        var options = CollectionProofOptions(pageStyle: collection.pageStyle ?? CollectionPageStyle())
        if let pageOverride { options.page = pageOverride }
        if let portraitOverride { options.isPortrait = portraitOverride }
        options.layout = try CollectionStyleCommands.resolveLayout(
            current: options.layout,
            layoutKind: layoutOptions.layoutKind,
            columns: layoutOptions.columns
        )
        if let fills = layoutOptions.fills { options.fills = fills }
        if let marginOverride { options.margin = marginOverride }
        if c["captions"] != nil { options.captioned = true }
        if c["credits"] != nil { options.credited = true }
        options.skipsUnavailable = c["skip-missing"] != nil
        let file = URL(fileURLWithPath: WorkspaceState.path(c.arguments[1]))
        let grades = c["dry-run"] == nil ? try await grades(collection, in: snapshot.state) : [:]
        let renderer = CollectionRenderer { grades[$0.path] }
        let proof = try await CollectionDelivery.proof(collection, using: renderer, to: file, options: options,
                                                       dryRun: c["dry-run"] != nil)
        var result = try json(proof) as? [String: Any] ?? [:]
        result["output"] = file.path
        result["count"] = proof.pages.count
        result["dryRun"] = c["dry-run"] != nil
        result["page"] = options.page.rawValue
        result["orientation"] = options.isPortrait ? "portrait" : "landscape"
        result["layout"] = options.layout.kind.rawValue
        if case .contactSheet(let columns) = options.layout {
            result["columns"] = columns
        }
        result["fit"] = options.fills ? "fill" : "whole"
        result["fills"] = options.fills
        result["margin"] = options.margin
        result["captions"] = options.captioned
        result["credits"] = options.credited
        return result
    }

    /// The project's edits for every file shown with them.
    private static func grades(_ collection: MediaCollection, in state: WorkspaceState) async throws -> [String: Grade] {
        let edited = Set(collection.placements.filter(\.showsEdits).map(\.sourceID))
        var grades: [String: Grade] = [:]
        for source in collection.sources where edited.contains(source.id) && source.state() == .ready {
            grades[source.path] = try await grade(source.url, in: state)
        }
        return grades
    }

    /// The project's edits for a file, as `frames extract --render edited` reads them.
    private static func grade(_ file: URL, in state: WorkspaceState) async throws -> Grade {
        await PreviewMedia.CameraLogTags.shared.inspect(file)
        var grade = try state.decision(file.path).grade(library: state.styleURLs)
        grade.textTokenContext = await TextCommands.tokenContext(for: file.path, in: state, overlays: grade.textOverlays)
        return grade
    }
}
