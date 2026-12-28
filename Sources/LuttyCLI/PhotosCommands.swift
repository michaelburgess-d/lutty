import CoreMedia
import Darwin
import Foundation
import ImageIO
import LuttyCamera
import LuttyCore

/// `photos …`: the newest photos and clips from Apple Photos, or from an iPhone on a cable. Motion review also accepts local originals.
enum PhotosCommands {
    enum Source: String, CaseIterable, Sendable {
        case photos, iphone

        /// Subject and place, for messages.
        var words: (subject: String, place: String) { self == .photos ? ("Photos", "in Photos") : ("The iPhone", "on the iPhone") }
    }

    private static let options = "[--from photos|iphone] [--kind photo|clip|any] [--count N] [--since YYYY-MM-DD] [--new]"
    private static let values = ["from", "kind", "count", "since"]

    static let commands: [Command] = [
        .init("photos motion MOV|PHOTO... [--id ID]... [--seconds S | --frame N] [--playback once|loop|bounce] [--key FILE.png | --long-exposure FILE.png]",
              1...60, values: ["id", "seconds", "frame", "playback", "key", "long-exposure"], repeatable: ["id"]),
        .init("photos list \(options)", values: values, flags: ["new"]),
        .init("photos fetch DIR \(options) [--id ID]... [--manifest]", 1...1, values: values + ["id"], flags: ["new", "manifest"], repeatable: ["id"]),
    ]

    static func run(_ command: Invocation) async throws -> Any {
        do {
            switch command.command.id {
            case "photos motion": return try await motion(command)
            case "photos list": return try await list(command)
            case "photos fetch": return try await fetch(command)
            default: throw CLIError.usage("Unknown photos command. Use photos list or photos fetch.")
            }
        } catch { throw CameraCommands.failure(error) }
    }

    private static func motion(_ c: Invocation) async throws -> Any {
        let files = c.arguments.map { CameraCommands.url($0) }
        let burst = files.count > 1
        let ids = c.values("id")
        guard ids.isEmpty || (ids.count == files.count && Set(ids).count == ids.count) else {
            throw CLIError.usage("Supply one distinct roll --id per file, in capture order.")
        }
        let store = MotionSelection.Store(ids: ids.isEmpty ? files.map(\.standardizedFileURL.path) : ids)
        var choice = try store.read()
        let original = choice
        if let mode = c["playback"] {
            guard let playback = MotionSelection.Playback(rawValue: mode) else {
                throw CLIError.usage("Choose once, loop or bounce.")
            }
            choice.playback = playback
        }
        let output = c["long-exposure"] ?? c["key"]
        guard output?.lowercased().hasSuffix(".png") != false, c["long-exposure"] == nil || c["key"] == nil else {
            throw CLIError.usage("Choose one new PNG for --key or --long-exposure.")
        }
        var row: [String: Any] = ["playback": choice.playback.rawValue]
        let exposure: MotionExposure.Result?
        if burst {
            guard c["seconds"] == nil, c["key"] == nil else {
                throw CLIError.usage("Supply burst photos in capture order and choose --frame N (starting at 1).")
            }
            guard Set(files.map { $0.standardizedFileURL.resolvingSymlinksInPath() }).count == files.count,
                  files.allSatisfy({ CGImageSourceCreateWithURL($0 as CFURL, nil) != nil }) else {
                throw CLIError.usage("Choose distinct, readable photos in capture order.")
            }
            if let frame = c["frame"] { choice.frame = try c.integer(frame, in: 1...files.count, label: "frame") - 1 }
            let index = choice.frame ?? 0
            guard files.indices.contains(index) else { throw CLIError.usage("Choose a new --frame for this burst.") }
            row["frame"] = index + 1
            row["original"] = files[index].path
            row["audio"] = false
            row["frames"] = files.count
            exposure = c["long-exposure"] == nil ? nil : try await MotionExposure.burst(files, key: index)
        } else {
            guard c["frame"] == nil else { throw CLIError.usage("Use --seconds for a movie.") }
            let clip = try await MovingPhoto(movie: files[0])
            row["start"] = clip.start.value
            row["startScale"] = clip.start.timescale
            row["duration"] = clip.duration.value
            row["timeScale"] = clip.duration.timescale
            row["seconds"] = clip.duration.seconds
            row["audio"] = clip.hasAudio
            row["fps"] = clip.nominalRate
            if c["seconds"] != nil || c["key"] != nil {
                let seconds = try c["seconds"].map { try c.number($0, in: 0...clip.duration.seconds, label: "seconds") }
                    ?? choice.seconds ?? 0
                let key = try await clip.key(at: seconds)
                choice.seconds = (key.time - clip.start).seconds
                if let path = c["key"] {
                    let file = CameraCommands.url(path)
                    try key.png.write(to: file, options: .withoutOverwriting)
                    row["key"] = file.path
                }
                row["presentationTime"] = key.time.value
                row["presentationScale"] = key.time.timescale
            }
            row["keySeconds"] = choice.seconds ?? 0
            exposure = c["long-exposure"] == nil ? nil : try await MotionExposure.movie(
                clip.url, start: clip.start, duration: clip.duration, seconds: choice.seconds ?? 0)
        }
        if let exposure, let path = c["long-exposure"] {
            let file = CameraCommands.url(path)
            try exposure.png.write(to: file, options: .withoutOverwriting)
            row["longExposure"] = file.path
            row["samples"] = exposure.frames
        }
        if choice != original { try store.save(choice) }
        return row
    }

    static func source(_ name: String, _ c: Invocation) throws -> Source {
        Source(rawValue: try c.choice(name, from: Source.allCases.map(\.rawValue), label: "from")) ?? .photos
    }

    /// The roll to read. For Photos this asks macOS for access when run from a terminal, and fails fast otherwise.
    static func roll(_ source: Source, limit: Int = 5_000, kind: RollItem.Kind? = nil,
                     since: CameraClock? = nil) async throws -> any CameraRoll {
        let sources = CameraHardware.current.photos
        guard source == .photos else { return sources.iPhone() }
        if sources.access() == .notAsked {
            guard isatty(STDIN_FILENO) != 0 else {
                throw CLIError.failed(PhotosPermission.code,
                    "Photos has not been allowed for this app yet, and there is no terminal here to answer macOS. "
                    + "Run the command from an interactive terminal and choose Allow, or turn it on in "
                    + "System Settings › Privacy & Security › Photos. \(PhotosPermission.otherWays)")
            }
            if ProcessInfo.processInfo.environment["LUTTY_CAMERA"]?.isEmpty != false {
                try await PhotosPermission.ask()
            } else {
                _ = await sources.requestAccess()
            }
        }
        guard sources.access().canRead else { throw PhotosError.notAllowed }
        return sources.photos(.init(limit: limit, kind: kind, since: since))
    }

    /// `PhotosError` as the command line says it. macOS counts the app that started the command, not Lutty.
    static func failure(_ error: PhotosError) -> CLIError {
        switch error {
        case .notAllowed: .failed(PhotosPermission.code, "The app this command was started from may not read Photos. Turn it on in "
            + "System Settings › Privacy & Security › Photos, then open that app again. \(PhotosPermission.otherWays)")
        case .missing: .failed("E_NO_PHOTO", error.localizedDescription)
        case .offline, .unreadable: .failed("E_PHOTOS", error.localizedDescription)
        case .noPhone: .failed("E_NO_IPHONE", error.localizedDescription)
        case .phoneLocked: .failed("E_IPHONE_LOCKED", error.localizedDescription)
        case .phoneGone: .failed("E_DISCONNECTED", error.localizedDescription)
        case .phone: .failed("E_IPHONE", error.localizedDescription)
        }
    }

    // MARK: Choosing

    private struct Choice {
        var source: Source
        var kind: RollItem.Kind?
        var count: Int
        var since: CameraClock?
        var onlyNew: Bool
        var ids: [String]

        init(_ c: Invocation, count: Int) throws {
            source = try PhotosCommands.source(c["from"] ?? "photos", c)
            kind = RollItem.Kind(rawValue: try c.choice(c["kind"] ?? "any", from: ["photo", "clip", "any"], label: "kind"))
            self.count = try c.integer(c["count"] ?? "\(count)", in: 1...1_000, label: "count")
            since = try c["since"].map { text in
                guard let day = CameraClock(day: text) else { throw CLIError.usage("--since takes a date such as 2026-12-22.") }
                return day
            }
            onlyNew = c["new"] != nil
            ids = c.values("id")
            guard ids.isEmpty || ["kind", "count", "since", "new"].allSatisfy({ c[$0] == nil }) else {
                throw CLIError.usage("--id names the items itself. Leave out --kind, --count, --since and --new.")
            }
        }

        /// Stops listing as soon as the answer cannot change: lists arrive newest first.
        func items(in roll: any CameraRoll) async throws -> [RollItem] {
            let wanted = Set(ids)
            var chosen: [RollItem] = []
            for try await items in roll.items() {
                guard wanted.isEmpty else {
                    chosen = items.filter { wanted.contains($0.id) }
                    if chosen.count == wanted.count { break }
                    continue
                }
                chosen = items.filter { item in
                    if let kind, item.kind != kind { return false }
                    if let since, item.taken < since { return false }
                    return true
                }
                if onlyNew {
                    let new = await RollHistoryStore.standard.isNew(chosen)
                    chosen.removeAll { !new.contains($0.id) }
                }
                if chosen.count >= count { break }
                if let since, let oldest = items.last, oldest.taken < since { break }
            }
            if let missing = ids.first(where: { id in !chosen.contains { $0.id == id } }) {
                throw CLIError.failed("E_NO_PHOTO", "There is no item \(missing) \(source.words.place). photos list shows the IDs.")
            }
            return wanted.isEmpty ? Array(chosen.prefix(count)) : chosen
        }

        /// An older item may be anywhere, so naming one or a day looks through everything.
        var limit: Int { ids.isEmpty && since == nil ? 5_000 : .max }
    }

    private static func row(_ item: RollItem) -> [String: Any] {
        var row: [String: Any] = ["id": item.id, "name": item.name, "kind": item.kind.rawValue, "taken": item.taken.description]
        if item.hasMotion { row["livePhoto"] = true }
        if item.hasRAW { row["raw"] = true }
        // Photos does not say how large a file is.
        if item.bytes > 0 { row["bytes"] = item.bytes }
        return row
    }

    // MARK: Commands

    private static func list(_ c: Invocation) async throws -> Any {
        let choice = try Choice(c, count: 20)
        let roll = try await roll(choice.source, limit: choice.limit, kind: choice.kind, since: choice.since)
        let items = try await choice.items(in: roll)
        let new = await RollHistoryStore.standard.isNew(items), marks = await RollMarkStore.standard.all()
        let inCloud: [RollItem.ID: Bool]
        if choice.source == .photos {
            inCloud = await withTaskGroup(of: (RollItem.ID, Bool).self) { group in
                var pending = items.makeIterator()
                for _ in 0..<8 {
                    if let item = pending.next() {
                        group.addTask { (item.id, await roll.needsDownload(item)) }
                    }
                }
                var map: [RollItem.ID: Bool] = [:]
                for await (id, needs) in group {
                    map[id] = needs
                    if let item = pending.next() {
                        group.addTask { (item.id, await roll.needsDownload(item)) }
                    }
                }
                return map
            }
        } else {
            inCloud = [:]
        }
        var rows: [[String: Any]] = []
        for item in items {
            var row = row(item)
            row["new"] = new.contains(item.id)
            row["mark"] = marks[item.id]?.rawValue
            if choice.source == .photos { row["inCloud"] = inCloud[item.id] ?? false }
            rows.append(row)
        }
        var result: [String: Any] = ["from": choice.source.rawValue, "items": rows, "count": rows.count]
        if choice.source == .photos, CameraHardware.current.photos.access() == .limited {
            result["access"] = "limited"
        }
        return result
    }

    private static func fetch(_ c: Invocation) async throws -> Any {
        let choice = try Choice(c, count: 1), folder = CameraCommands.url(c.arguments[0])
        let roll = try await roll(choice.source, limit: choice.limit, kind: choice.kind, since: choice.since)
        let items = try await choice.items(in: roll)
        guard !items.isEmpty else {
            throw CLIError.failed("E_NO_PHOTO", "Nothing \(choice.source.words.place) matches\(choice.onlyNew ? " that is still new" : "").")
        }
        var rows: [[String: Any]] = []
        var views: [CaptureManifest.Viewpoint] = []
        for item in items {
            let start = ContinuousClock.now, isInCloud = await roll.needsDownload(item)
            let files: [URL]
            do { files = try await roll.copy(item, .all, into: folder) { _ in } } catch {
                // What was copied stays, and is recognised when the command runs again.
                guard !rows.isEmpty, !(error is CancellationError), case .failed(let code, let reason) = CameraCommands.failure(error) else { throw error }
                throw CLIError.failed(code, "\(rows.count) of \(items.count) copied. \(item.name) failed: \(reason)")
            }
            // Lutty's own list of what was dealt with, for --new. Nothing changes in Photos or on the iPhone.
            await RollHistoryStore.standard.markHandled([item.id])
            var row = row(item)
            if c["manifest"] != nil { views.append(try await CaptureManifest.imported(item, files: files)) }
            row["files"] = files.map(\.path)
            row["downloaded"] = isInCloud
            row["seconds"] = CameraCommands.round(CameraCommands.seconds(.now - start), 2)
            rows.append(row)
        }
        var result: [String: Any] = ["from": choice.source.rawValue, "items": rows, "count": rows.count]
        if !views.isEmpty { result["manifest"] = try CaptureManifest(viewpoints: views).save(in: folder).path }
        return result
    }
}

/// Asks macOS for access to Photos.
///
/// macOS counts the app that started the command, such as the terminal, and ends the program that asks if that app gives
/// no reason for reading Photos. So a second copy of this program asks, and only that one can be ended.
enum PhotosPermission {
    static let option = "--photos-permission"
    static let code = "E_PHOTOS_ACCESS"
    static let otherWays = "Or use --from iphone with a cable, or choose Photos on Lutty's Camera page."

    /// The second copy. It says nothing: the parent reads the answer from macOS.
    static func answer() async { _ = await PhotosAccess.request(within: .seconds(60)) }

    static func ask() async throws {
        let child = Process()
        child.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
        child.arguments = [option]
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { throw CLIError.failed(code, "Lutty could not ask macOS for access to Photos.") }
        let deadline = ContinuousClock.now + .seconds(70)
        while child.isRunning, ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(100)) } catch {
                child.terminate()
                throw error
            }
        }
        guard !child.isRunning else {
            child.terminate()
            throw unanswered
        }
        if child.terminationReason == .uncaughtSignal {
            throw CLIError.failed(code, "macOS stopped Lutty when it asked to read Photos, because the app this command was started from "
                + "gives no reason for reading them. Start it from a terminal app that does, such as Ghostty. \(otherWays)")
        }
        // The answer takes a moment to reach this process.
        for _ in 0..<20 {
            if PhotosAccess.current() != .notAsked { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        if PhotosAccess.current() == .notAsked { throw unanswered }
    }

    private static let unanswered = CLIError.failed(code, "macOS asks whether the app this command was started from may read Photos, and has no "
        + "answer yet. Run the command again where you can see the screen, and choose Allow. \(otherWays)")
}
