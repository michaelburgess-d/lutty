import Foundation
import LuttyCamera
import LuttyCore

/// The camera commands that go from a connected camera or card, or from Photos or an iPhone, to a finished file: detect, latest and looks bake.
extension CameraCommands {
    private static let lookOptions = "[--look LOOK] [--strength NUMBER] [--recipe-file PATH | --saved NAME_OR_ID]"
    private static let lookValues = ["look", "strength", "recipe-file", "saved"]

    static let latestCommand = Command(
        "camera latest DIR [--card VOLUME | --from photos|iphone] \(lookOptions) [--auto default|auto|color|tone|off] [--target whatsapp|whatsapp-hd|instagram-feed|instagram-story|full-size] [--count N] [--new] [--starred] [--raw]",
        1...1, values: common + lookValues + ["card", "from", "auto", "target", "count"], flags: ["new", "starred", "newest", "raw"])

    static let bakeCommand = Command(
        "camera looks bake DIR \(lookOptions) [--name NAME] [--points 17|33] [--input cine|sgamut3] [--send [--slot 1-16] [--replace]] [--dry-run]",
        1...1, values: common + lookValues + ["name", "points", "input", "slot"], flags: ["send", "replace", "dry-run"], nameWords: 3)

    // MARK: Detect

    static func detect(_ c: Invocation) async throws -> Any {
        let seconds = try timeout(c)
        let found = try await cancellable {
            let watcher = CameraHardware.current.watcher
            let list = await watcher.found(within: .seconds(seconds), keepWaiting: { _ in watcher.isCheckingVolumes })
            try Task.checkCancellation()
            return list
        }
        var result: [String: Any] = ["count": found.count, "connections": found.map(presenceJSON)]
        if found.isEmpty {
            if let name = CameraHardware.current.cameraOnUSB() {
                result["next"] = "\(name) is on USB, but macOS does not let this program use it. If macOS asks about files on a "
                    + "removable volume, allow it. Otherwise turn on Removable Volumes for your terminal app in System Settings › "
                    + "Privacy & Security › Files & Folders, and open that app again."
            } else {
                result["next"] = "Connect the camera by USB and switch it on, or put its card in a reader. "
                    + "On the camera, USB Connection Mode decides what Lutty can do."
            }
        }
        return result
    }

    private static func volumePath(_ volume: URL) -> String {
        var path = volume.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    private static func presenceJSON(_ presence: CameraPresence) -> [String: Any] {
        var row: [String: Any] = ["name": presence.name]
        switch presence.link {
        case .remote:
            row["mode"] = "remote"
            row["next"] = "Every camera command works."
        case .storage(let volumes):
            row["mode"] = "storage"
            if let first = volumes.first { row["volume"] = volumePath(first) }
            if volumes.count > 1 { row["volumes"] = volumes.map(volumePath) }
            row["next"] = presence.capabilities.hasConnectionHelp
                ? "camera card and camera latest read this card. To control the camera, choose Remote Shoot (PC Remote) on it."
                : "camera card and camera latest read this card, or open the Camera page in Lutty."
        case .streaming:
            row["mode"] = "streaming"
            row["next"] = "The camera is a webcam now, so record commands can use it. \(chooseRemote)"
        case .transferOnly:
            row["mode"] = "transfer"
            row["next"] = "Lutty cannot use this mode. \(chooseRemote)"
        }
        return row
    }

    private static let chooseRemote = "For its photos, set USB Connection Mode on the camera to Remote Shoot (PC Remote) or Mass Storage."

    // MARK: Latest

    /// A photo on this Mac, ready to be finished.
    private struct Fetched: Sendable {
        var item: RollItem
        var mark: MediaMark
        var file: URL
        var seconds: Double
    }

    private struct Choice: Sendable {
        var count: Int
        var onlyNew: Bool
        var onlyStarred: Bool
        var which: RollFile

        /// Stops listing as soon as the answer cannot change: lists arrive newest first.
        func fetch(from roll: some CameraRoll, called words: (subject: String, place: String) = ("The card", "on the card"),
                   hasCameraStars: Bool = true)
            async throws -> (photos: [Fetched], reason: String, listing: Double) {
            let start = ContinuousClock.now
            var photos: [RollItem] = []
            // Stars given and pictures rejected in Lutty count as they do on the Camera page.
            let marks = await RollMarkStore.standard.all()
            func mark(_ item: RollItem) -> MediaMark { MediaMark(chosen: marks[item.id], cameraStars: item.rating) }
            for try await items in roll.items() {
                // Photos and iPhones carry no stars of their own.
                if onlyStarred, !hasCameraStars, !marks.values.contains(.pick) { break }
                photos = items.filter { $0.kind == .photo && (onlyStarred ? mark($0) == .pick : mark($0) != .reject) }
                if onlyNew {
                    let new = await RollHistoryStore.standard.isNew(photos)
                    photos.removeAll { !new.contains($0.id) }
                }
                if photos.count >= count { break }
            }
            let chosen = photos.prefix(count)
            guard !chosen.isEmpty else {
                if onlyStarred {
                    throw CLIError.failed("E_NO_PHOTO", "No \(onlyNew ? "new " : "")photo \(words.place) has five stars. Leave out --starred to take the newest.")
                }
                throw CLIError.failed("E_NO_PHOTO", onlyNew ? "Every photo \(words.place) was already delivered or rejected."
                    : "\(words.subject) has no photos, or all of them were rejected.")
            }
            let listing = CameraCommands.seconds(.now - start)
            var fetched: [Fetched] = []
            for item in chosen {
                guard item.canOpen else {
                    throw CLIError.failed("E_OPERATION", "\(item.name) is in a RAW format Lutty cannot open. Use photos fetch to copy the file instead.")
                }
                let start = ContinuousClock.now
                var file = try await roll.files(item, which, progress: { _ in }).first
                if let candidate = file, which == .best, !GradeEngine.isStill(candidate) {
                    file = try await roll.files(item, .quick, progress: { _ in }).first
                }
                guard let file else {
                    throw CameraError.card("\(item.name) has no file Lutty can use.")
                }
                fetched.append(Fetched(item: item, mark: mark(item), file: file, seconds: CameraCommands.seconds(.now - start)))
            }
            return (fetched, onlyStarred ? "five-stars" : "newest", listing)
        }
    }

    static func latest(_ c: Invocation, workspace: String?) async throws -> Any {
        // --newest is what it does by itself now, and stays for older scripts.
        guard c["starred"] == nil || c["newest"] == nil else { throw CLIError.usage("Use --starred or --newest, not both.") }
        let names = QuickDelivery.Target.allCases.map(\.rawValue)
        let target = QuickDelivery.Target(rawValue: try c.choice(c["target"] ?? "whatsapp", from: names, label: "target")) ?? .whatsApp
        let auto = try c["auto"].map { try c.choice($0, from: AutoMode.allCases.map(\.rawValue), label: "auto") }
        let choice = Choice(count: try c.integer(c["count"] ?? "1", in: 1...100, label: "count"), onlyNew: c["new"] != nil,
                            onlyStarred: c["starred"] != nil, which: c["raw"] != nil ? .best : .quick)
        // A mistake in the look must show before the camera is opened.
        let look = try LookChoice(c, workspace: workspace)
        let folder = url(c.arguments[0])

        let source: String, notRestored: [String]
        let found: (photos: [Fetched], reason: String, listing: Double)
        if let name = c["from"] {
            guard c["card"] == nil else { throw CLIError.usage("Use --card or --from, not both.") }
            let from = try PhotosCommands.source(name, c)
            source = from.rawValue
            notRestored = []
            do {
                found = try await choice.fetch(from: try await PhotosCommands.roll(from, kind: .photo),
                                               called: from.words, hasCameraStars: false)
            } catch { throw failure(error) }
        } else if let card = try await cardSource(c) {
            source = "card"
            notRestored = []
            found = try await cancellable {
                try await choice.fetch(from: VolumeRoll(volumes: card.volumes), hasCameraStars: card.hasCameraStars)
            }
        } else {
            source = "camera"
            (found, notRestored) = try await withSession(c) { session, _ in try await choice.fetch(from: RemoteRoll(session: session)) }
        }

        let engine = GradeEngine()
        var rows: [[String: Any]] = []
        for photo in found.photos {
            let start = ContinuousClock.now
            var decision = Decision(file: photo.file.path)
            decision.auto = auto ?? (photo.item.startsWithAuto || c["raw"] != nil && photo.item.hasRAW ? "auto" : "off")
            var (appliedDecision, grade) = try await look.applyWithDecision(to: decision, file: photo.file, keepsAuto: auto != nil)
            let isCropped = grade.crop != .original
                || grade.cropRectangle.map { CropGeometry.isValid($0) && $0 != CropGeometry.full } == true
            if !isCropped, target == .instagramFeed || target == .instagramStory, GradeEngine.isStill(photo.file) {
                let rect = try await QuickDelivery.crop(for: photo.file, grade: grade, target: target, engine: engine)
                let frameCrop: FrameCrop = target == .instagramFeed ? .portrait : .vertical
                grade.crop = frameCrop
                grade.cropRectangle = rect
                appliedDecision.crop = frameCrop.rawValue
                appliedDecision.rectangle = [
                    Double(rect.origin.x), Double(rect.origin.y), Double(rect.size.width), Double(rect.size.height),
                ]
            }
            let file = try await QuickDelivery.write(photo.file, grade: grade, target: target, into: folder, engine: engine)
            await RollHistoryStore.standard.markHandled([photo.item.id])
            await SharedCommands.recordCameraLatest(source: photo.file, output: file, decision: appliedDecision, target: target)
            rows.append(["file": file.path, "name": photo.item.name, "from": photo.file.lastPathComponent,
                         "taken": photo.item.taken.description, "rating": photo.item.rating, "mark": photo.mark.rawValue,
                         "fetchSeconds": round(photo.seconds, 2), "finishSeconds": round(seconds(.now - start), 2)])
        }
        var result: [String: Any] = ["files": rows, "count": rows.count, "source": source, "chosen": found.reason,
                                     "target": target.rawValue, "listSeconds": round(found.listing, 2)]
        if !notRestored.isEmpty { result["notRestored"] = notRestored }
        return result
    }

    /// A mounted card (one or more volumes) chosen with `--card` or detected automatically.
    struct MountedCard: Sendable {
        var name: String
        var volumes: [URL]
        var hasCameraStars: Bool
        var hasProtection: Bool
        var hasShotMarks: Bool

        var volumePaths: [String] { volumes.map(CameraCommands.volumePath) }

        func report(_ fields: [String: Any]) -> Report {
            var result: [String: Any] = ["source": "card", "card": name, "volumes": volumePaths]
            for (key, value) in fields { result[key] = value }
            return Report(result)
        }
    }

    /// The mounted card to read, or nil for a camera in Remote Shoot mode.
    static func cardSource(_ c: Invocation) async throws -> MountedCard? {
        if let path = c["card"] {
            let volume = url(path)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: volume.path, isDirectory: &isFolder), isFolder.boolValue else {
                throw CLIError.failed("E_CARD", "\(path) is not a mounted card.")
            }
            let maker = CardMaker.recognise(volume)
            let isDJI = maker == .dji
            return MountedCard(
                name: maker?.readerName ?? volume.lastPathComponent,
                volumes: [volume],
                hasCameraStars: maker?.capabilities.hasCameraStars ?? true,
                hasProtection: !isDJI,
                hasShotMarks: !isDJI
            )
        }
        let seconds = try timeout(c)
        let found = try await cancellable {
            let watcher = CameraHardware.current.watcher
            let sonyOnUSB = CameraHardware.current.sonyOnUSB()
            // Handing over a camera takes macOS up to ten seconds. One that is still missing then, such as a camera
            // left in Mass Storage with its card in a reader, must not hold up the card.
            let sonyDeadline = ContinuousClock.now.advanced(by: .seconds(12))
            let list = await watcher.found(
                within: .seconds(seconds),
                grace: .milliseconds(600),
                stopEarly: { $0.contains { $0.link == .remote } },
                keepWaiting: { list in
                    if watcher.isCheckingVolumes { return true }
                    if let sonyName = sonyOnUSB, ContinuousClock.now < sonyDeadline, !Self.containsSony(list, named: sonyName) { return true }
                    return false
                }
            )
            try Task.checkCancellation()
            return list
        }
        guard let best = DeskArrivals.best(found) else { throw failure(CameraError.notFound) }
        switch best.link {
        case .remote: return nil
        case .storage(let volumes):
            let cards = found.filter { if case .storage = $0.link { true } else { false } }
            guard cards.count == 1 else {
                let names = cards.map { presence -> String in
                    guard case .storage(let urls) = presence.link else { return presence.name }
                    let paths = urls.map(volumePath).joined(separator: ", ")
                    return "\(presence.name) (\(paths))"
                }.joined(separator: "; ")
                throw CLIError.usage("Several cards are connected: \(names). Choose one with --card VOLUME.")
            }
            let maker = CardMaker.recognise(volumes)
            let isDJI = maker == .dji || !best.capabilities.hasCameraStars
            return MountedCard(
                name: best.name,
                volumes: volumes,
                hasCameraStars: best.capabilities.hasCameraStars,
                hasProtection: !isDJI,
                hasShotMarks: !isDJI
            )
        case .streaming, .transferOnly: throw failure(CameraError.unsupported("The camera is in another USB mode. \(chooseRemote)"))
        }
    }

    private static func containsSony(_ list: [CameraPresence], named sonyName: String) -> Bool {
        list.contains { presence in
            switch presence.link {
            case .remote, .streaming, .transferOnly: true
            case .storage: presence.name == sonyName
            }
        }
    }

    // MARK: Looks

    /// The look and recipe options, read the way the workspace commands read them, with no workspace needed.
    private struct LookChoice {
        private var state = WorkspaceState()
        private var recipe: EditRecipe?
        private var look: String??
        private var strength: Double?
        /// A name for the look, for a file named after it.
        var title: String

        init(_ c: Invocation, workspace: String?) throws {
            if let workspace { state = try WorkspaceLock.loadSnapshot(at: CameraCommands.url(workspace)) }
            title = "Lutty"
            if let name = c["saved"] {
                guard c["recipe-file"] == nil else { throw CLIError.usage("Use --recipe-file or --saved, not both.") }
                guard let entry = RecipeLibraryStore.shared.find(nameOrID: name) else {
                    throw CLIError.failed("E_OPERATION", "No saved recipe matches “\(name)”.")
                }
                recipe = try EditRecipe(portable: entry.recipe, groups: nil, state: state)
                title = name
            } else if let path = c["recipe-file"], let encoded = try BatchInput.jsonOption(c, name: "recipe") {
                recipe = try EditRecipe(encoded, groups: nil, state: state)
                title = CameraCommands.url(path).deletingPathExtension().lastPathComponent
            }
            if let name = c["look"] {
                let path = WorkspaceState.path(name)
                // Built-in names first, so a file in the current folder never hides one.
                if StockLook(rawValue: name) == nil, FileManager.default.fileExists(atPath: path) {
                    for entry in try state.importLooks([path]) where entry.status == "unsupported" {
                        throw CLIError.failed("E_LOOK", entry.reason ?? "This look file cannot be used.")
                    }
                    look = .some(try state.creative(path))
                } else {
                    look = .some(try state.creative(name))
                }
                title = CameraCommands.url(name).deletingPathExtension().lastPathComponent
            }
            strength = try c["strength"].map { try c.number($0, in: 0...1, label: "strength") }
            guard strength == nil || look != nil || recipe != nil else { throw CLIError.usage("--strength needs --look or a recipe.") }
        }

        var isEmpty: Bool { recipe == nil && look == nil }

        /// Defaults first, then the recipe, then the options that name one thing.
        func applyWithDecision(to base: Decision, file: URL, keepsAuto: Bool = false) async throws -> (Decision, Grade) {
            var decision = base
            if let recipe {
                decision = try await recipe.apply(to: base, state: state, file: file.path, isVideo: GradeEngine.isVideo(file))
                // The photo decides what it is. A recipe made on a log clip must not change that.
                decision.input = base.input
                if keepsAuto { decision.auto = base.auto }
            }
            if let look { decision.look = look }
            if let strength { decision.strength = strength }
            return (decision, try decision.grade(library: state.styleURLs))
        }

        func apply(to base: Decision, file: URL, keepsAuto: Bool = false) async throws -> Grade {
            try await applyWithDecision(to: base, file: file, keepsAuto: keepsAuto).1
        }
    }

    static func bakeLook(_ c: Invocation, workspace: String?) async throws -> Any {
        let look = try LookChoice(c, workspace: workspace)
        guard !look.isEmpty else { throw CLIError.usage("Name a look with --look, --recipe-file or --saved.") }
        let input = LookInput(rawValue: try c.choice(c["input"] ?? "cine", from: LookInput.allCases.map(\.rawValue), label: "input")) ?? .cine
        let size = LookBake.Size(rawValue: try c.integer(c["points"] ?? "33", in: 17...33, label: "points"))
        guard let size else { throw CLIError.usage("--points takes 17 or 33.") }
        let sends = c["send"] != nil, replaces = c["replace"] != nil, slot = try c["slot"].map { try lookSlot(c, $0) }
        guard sends || (slot == nil && !replaces) else { throw CLIError.usage("--slot and --replace need --send.") }
        guard !replaces || slot != nil else { throw CLIError.usage("--replace needs --slot N.") }

        let profile: InputProfile = input == .cine ? .slog3Cine : .slog3Gamut3
        let clip = URL(filePath: "/S-Log3.mp4")
        var decision = Decision(file: clip.path)
        decision.input = profile.rawValue
        decision.auto = "off"
        let baked = try LookBake.bake(try await look.apply(to: decision, file: clip), name: c["name"] ?? look.title,
                                      options: .init(input: profile, size: size))
        var result: [String: Any] = ["name": baked.fileName, "points": size.rawValue, "input": input.rawValue, "bytes": baked.fileData.count,
                                     "leftOut": baked.omissions.map { ["id": $0.rawValue, "title": $0.title] }]
        guard c["dry-run"] == nil else {
            result["dryRun"] = true
            return result
        }
        let folder = url(c.arguments[0]), file = folder.appending(path: baked.fileName)
        guard !FileManager.default.fileExists(atPath: file.path) else { throw failure(CameraError.fileExists(baked.fileName)) }
        try makeFolder(folder)
        result["file"] = try baked.write(to: folder).path
        guard sends else { return result }
        do {
            let cube = try CameraCube(contentsOf: file, name: nil)
            let sent = try await withCamera(c) { session, _ in
                Report(slotJSON(try await session.sendLook(cube, to: slot, input: input, replacing: replaces)))
            }
            return result.merging(sent) { $1 }
        } catch { throw failure(error) }
    }
}
