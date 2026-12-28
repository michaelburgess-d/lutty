import Foundation
import LuttyCamera
import LuttyCore
import LuttyFoundation
import os

/// `camera …`: control a connected camera, read its card and send looks to it.
enum CameraCommands {
    static let common = ["timeout"]
    private static let changes = "[--mode photo|movie] [--set NAME=VALUE]..."
    private static let selectors = "[--date YYYY-MM-DD | --from DATE --to DATE] [--kind photo|clip] [--min-rating N] [--protected] [--marked] [--limit N]"
    private static let selectorValues = ["date", "from", "to", "kind", "min-rating", "limit"]
    private static let selectorFlags = ["protected", "marked"]

    static let commands: [Command] = [
        .init("camera help"),
        .init("camera detect", values: common),
        .init("camera status", values: common),
        .init("camera settings [NAME] [--mode photo|movie]", 0...1, values: common + ["mode"]),
        .init("camera set NAME VALUE [--mode photo|movie]", 2...2, values: common + ["mode"]),
        .init("camera live [DIR] [--frames N | --seconds S] \(changes)", 0...1,
              values: common + ["frames", "seconds", "mode", "set"], repeatable: ["set"]),
        .init("camera capture DIR --sequence single|hdr|hdr5|clean|night|best-moment|auto", 1...1,
              values: common + ["sequence"]),
        .init("camera shoot [DIR] [--count N | --burst S | --watch S] [--originals none|raw|jpeg|all] [--save-proofs] [--no-focus] \(changes)",
              0...1, values: common + ["count", "burst", "watch", "originals", "mode", "set"],
              flags: ["save-proofs", "no-focus"], repeatable: ["set"]),
        .init("camera record [DIR] --seconds S [--log on|off] [--set NAME=VALUE]...", 0...1,
              values: common + ["seconds", "log", "set"], repeatable: ["set"]),
        .init("camera focus [X Y] [--frame FILE.jpg]", 0...2, values: common + ["frame"]),
        .init("camera card days [--card VOLUME]", values: common + ["card"], nameWords: 3),
        .init("camera card list [--card VOLUME] \(selectors)", values: common + ["card"] + selectorValues, flags: selectorFlags, nameWords: 3),
        .init("camera card pull DIR [NAME...] [--card VOLUME] \(selectors) [--files all|raw|jpeg|movie] [--dry-run]", 1...200,
              values: common + ["card"] + selectorValues + ["files"], flags: selectorFlags + ["dry-run"], nameWords: 3),
        .init("camera card mark pick|5|reject|unmarked|camera NAME... [--card VOLUME] [--date YYYY-MM-DD | --from DATE --to DATE] [--dry-run]", 2...200,
              values: common + ["card", "date", "from", "to"], flags: ["dry-run"], nameWords: 3),
        .init("camera card thumbnail NAME FILE.jpg [--card VOLUME] [--date YYYY-MM-DD] [--large]", 2...2, values: common + ["card", "date"],
              flags: ["large"], nameWords: 3),
        latestCommand,
        .init("camera looks list", values: common, nameWords: 3),
        .init("camera looks send FILE.cube [--slot 1-16] [--name NAME.cube] [--input cine|sgamut3] [--replace] [--dry-run]",
              1...1, values: common + ["slot", "name", "input"], flags: ["replace", "dry-run"], nameWords: 3),
        bakeCommand,
        .init("camera looks monitor (SLOT | s-log3 | s709 | 709) [--log on]", 1...1, values: common + ["log"], nameWords: 3),
        .init("camera looks remove SLOT", 1...1, values: common, nameWords: 3),
    ] + receiveCommands

    static func run(_ command: Invocation, workspace: String?) async throws -> Any {
        switch command.command.id {
        case "camera help": return guide
        case "camera detect": return try await detect(command)
        case "camera latest": return try await latest(command, workspace: workspace)
        case "camera receive": return try await receive(command)
        case "camera receive setup": return try await setUpReceiving(command)
        case "camera receive off": return try await stopReceiving(command)
        case "camera receive status": return try await receiveStatus(command)
        case "camera looks bake": return try await bakeLook(command, workspace: workspace)
        case "camera status": return try await withCamera(command) { session, _ in Report(statusJSON(await session.status)) }
        case "camera settings": return try await settings(command)
        case "camera set": return try await set(command)
        case "camera live": return try await live(command)
        case "camera capture": return try await capture(command)
        case "camera shoot": return try await shoot(command)
        case "camera record": return try await record(command)
        case "camera focus": return try await focus(command)
        case "camera card days": return try await days(command)
        case "camera card list": return try await list(command)
        case "camera card pull": return try await pull(command)
        case "camera card mark": return try await mark(command)
        case "camera card thumbnail": return try await thumbnail(command)
        case "camera looks list":
            return try await withCamera(command) { session, _ in Report(["slots": try await session.lookSlots().map(slotJSON)]) }
        case "camera looks send": return try await sendLook(command)
        case "camera looks monitor": return try await monitor(command)
        case "camera looks remove":
            let slot = try lookSlot(command, command.arguments[0])
            return try await withCamera(command) { session, _ in
                try await session.removeLook(slot)
                return Report(["slot": slot.number, "empty": true])
            }
        default: throw CLIError.usage("Unknown camera command. Run lutty-cli camera help.")
        }
    }

    // MARK: Settings

    private static func settings(_ c: Invocation) async throws -> Any {
        let wanted = try c.arguments.first.map { [try setting(c, $0)] } ?? CameraSetting.allCases
        let mode = try mode(c)
        return try await withCamera(c) { session, _ in
            if let mode { try await session.setMode(mode) }
            let status = await session.status
            return Report(["mode": status.mode.map(modeName) ?? "other",
                           "settings": wanted.compactMap { status[$0] }.map(settingJSON)])
        }
    }

    private static func set(_ c: Invocation) async throws -> Any {
        let setting = try setting(c, c.arguments[0]), value = c.arguments[1], mode = try mode(c)
        return try await withCamera(c) { session, _ in
            if let mode { try await session.setMode(mode) }
            let before = await session.status[setting]?.value ?? ""
            let now = try await session.set(setting, to: value)
            // The person asked for the setting itself, so it stays. Only the mode dial takes over again.
            await session.keepChanges()
            return Report(["setting": setting.rawValue, "previous": before, "value": now, "kept": true])
        }
    }

    private static func setting(_ c: Invocation, _ name: String) throws -> CameraSetting {
        guard let setting = CameraSetting(rawValue: name) else {
            throw CLIError.usage("Unknown setting \(name). Use \(CameraSetting.allCases.map(\.rawValue).joined(separator: ", ")).")
        }
        return setting
    }

    private static func mode(_ c: Invocation) throws -> ShootingMode.Kind? {
        try c["mode"].flatMap { ShootingMode.Kind(rawValue: try c.choice($0, from: ShootingMode.Kind.allCases.map(\.rawValue), label: "mode")) }
    }

    private static func pairs(_ c: Invocation) throws -> [(CameraSetting, String)] {
        try c.values("set").map { text in
            let parts = text.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { throw CLIError.usage("--set takes NAME=VALUE.") }
            return (try setting(c, parts[0]), parts[1])
        }
    }

    // MARK: Live view

    private static func live(_ c: Invocation) async throws -> Any {
        guard c["frames"] == nil || c["seconds"] == nil else { throw CLIError.usage("Use --frames or --seconds, not both.") }
        let folder = c.arguments.first.map(url)
        let limit = try c["frames"].map { try c.integer($0, in: 1...1000, label: "frames") } ?? (folder == nil || c["seconds"] != nil ? nil : 1)
        let seconds = try c.number(c["seconds"] ?? (limit == nil ? "5" : "60"), in: 0.1...600, label: "seconds")
        guard folder == nil || c["seconds"] == nil else { throw CLIError.usage("Saving frames takes --frames, not --seconds.") }
        let mode = try mode(c), pairs = try pairs(c)
        return try await withCamera(c, stopsGently: true) { session, stop in
            if let mode { try await session.setMode(mode) }
            for (setting, value) in pairs { try await session.set(setting, to: value) }
            if let folder { try makeFolder(folder) }
            var saved: [String] = [], last: LiveViewFrame?, meter = Meter()
            let deadline = ContinuousClock.now.advanced(by: .seconds(seconds))
            // Live view can stall, so the clock runs beside the frames rather than between them.
            let frames = await session.liveView()
            let reader = Task { () -> ([String], LiveViewFrame?, Meter) in
                for await frame in frames {
                    meter.tick()
                    last = frame
                    if let folder {
                        saved.append(try save(frame.jpeg, to: folder, named: String(format: "live-%04d.jpg", saved.count + 1)))
                    }
                    if let limit, meter.count >= limit { break }
                }
                return (saved, last, meter)
            }
            let timer = Task {
                while ContinuousClock.now < deadline, !stop.isRequested { try await Task.sleep(for: .milliseconds(20)) }
                reader.cancel()
            }
            let (files, frame, rate) = try await withTaskCancellationHandler { try await reader.value } onCancel: { reader.cancel() }
            timer.cancel()
            guard let frame else { throw CameraError.timedOut("live view") }
            var result: [String: Any] = ["frames": rate.count, "seconds": round(rate.seconds, 2),
                                         "framesPerSecond": round(rate.rate, 1), "longestGapMs": Int(rate.longestGap * 1000),
                                         "focusBoxes": frame.focusBoxes.map(boxJSON), "faceBoxes": frame.faceBoxes.map(boxJSON),
                                         "trackingBoxes": frame.trackingBoxes.map(boxJSON)]
            if let level = frame.level { result["level"] = ["x": level.x, "y": level.y] }
            if !files.isEmpty { result["files"] = files }
            return Report(result)
        }
    }

    private struct Meter: Sendable {
        var count = 0
        var longestGap = 0.0
        private var first: ContinuousClock.Instant?
        private var previous: ContinuousClock.Instant?

        mutating func tick() {
            let now = ContinuousClock.now
            if let previous { longestGap = max(longestGap, seconds(now - previous)) }
            first = first ?? now
            previous = now
            count += 1
        }

        var seconds: Double { first.flatMap { a in previous.map { CameraCommands.seconds($0 - a) } } ?? 0 }
        var rate: Double { seconds > 0 ? Double(count - 1) / seconds : 0 }
        private func seconds(_ duration: Duration) -> Double { CameraCommands.seconds(duration) }
    }

    // MARK: Shooting

    private static func capture(_ c: Invocation) async throws -> Any {
        guard let sequence = SonySequence(rawValue: c["sequence"] ?? "") else {
            throw CLIError.usage("Choose --sequence single, hdr, hdr5, clean, night, best-moment or auto.")
        }
        let folder = url(c.arguments[0])
        try makeFolder(folder)
        return try await withCamera(c) { session, _ in
            let group = try await session.photograph(sequence, into: folder) { message in
                FileHandle.standardError.write(Data((message + "\n").utf8))
            }
            let files = group.originals(in: folder)
            var report: [String: Any] = ["sequence": group.mode.rawValue, "files": files.map(\.path),
                "manifest": folder.appending(path: "\(group.id).capture.json").path]
            if [.hdr, .clean, .night].contains(group.mode), let raw = files.first(where: { $0.pathExtension.lowercased() == "arw" }) {
                FileHandle.standardError.write(Data("Developing RAW comparison…\n".utf8))
                do {
                    let proof = try await RawBurstProof.make(for: raw, in: files, verifiedCapture: true)
                    guard proof.frameCount == group.frames.count, proof.mode == group.mode.title else {
                        throw CameraError.card("The exposures did not match the requested group.")
                    }
                    report["comparison"] = try save(proof.png, to: folder, named: "\(group.id).png")
                } catch {
                    try Task.checkCancellation()
                    report["keptOriginals"] = error.localizedDescription
                }
            }
            return Report(report)
        }
    }

    private static func shoot(_ c: Invocation) async throws -> Any {
        guard ["count", "burst", "watch"].filter({ c[$0] != nil }).count <= 1 else {
            throw CLIError.usage("Use one of --count, --burst or --watch.")
        }
        let folder = c.arguments.first.map(url), savesProofs = c["save-proofs"] != nil, focuses = c["no-focus"] == nil
        let watch = try c["watch"].map { try c.number($0, in: 0.1...86_400, label: "watch") }
        let burst = try c["burst"].map { try c.number($0, in: 0.1...10, label: "burst") }
        let count = try c.integer(c["count"] ?? (watch == nil ? "1" : "0"), in: 0...100, label: "count")
        let originals = CaptureOptions.Originals(rawValue: try c.choice(
            c["originals"] ?? "all", from: CaptureOptions.Originals.allCases.map(\.rawValue), label: "originals")) ?? .all
        guard folder != nil || (c["originals"] == nil && !savesProofs) else {
            throw CLIError.usage("Give a folder to copy photos to: camera shoot DIR.")
        }
        guard try mode(c) != .movie else { throw CLIError.usage("camera shoot takes photos. Use camera record for movies.") }
        let mode = try mode(c), pairs = try pairs(c)
        return try await withCamera(c, stopsGently: true) { session, stop in
            if let mode { try await session.setMode(mode) }
            for (setting, value) in pairs { try await session.set(setting, to: value) }
            // In autofocus the camera refuses to fire until it has focused, whatever Lutty asks.
            if !focuses, watch == nil, !pairs.contains(where: { $0.0 == .focusMode }) { try await session.set(.focusMode, to: "mf") }
            if let folder { try makeFolder(folder) }
            let events = try await session.startCapture(CaptureOptions(folder: folder, originals: originals))
            let start = ContinuousClock.now
            let collector = Task { await collect(events, session, start: start, proofs: savesProofs ? folder : nil) }
            var focus: FocusResult?
            do {
                if let burst { focus = try await session.takePhoto(hold: .seconds(burst), focusFirst: focuses) }
                else if let watch { try await stop.sleep(.seconds(watch)) }
                else {
                    for _ in 0..<count where !stop.isRequested { focus = try await session.takePhoto(focusFirst: focuses) }
                }
            } catch {
                await session.stopCapture()
                throw error
            }
            let summary = try await session.finishCapture()
            let shots = await collector.value
            var result: [String: Any] = ["shots": shots.rows.map(\.json), "count": summary.shots.count,
                                         "originals": summary.originals, "missing": summary.missing]
            if let focus { result["focus"] = focus.rawValue }
            if !shots.failures.isEmpty { result["failures"] = shots.failures }
            return Report(result)
        }
    }

    private struct ShotRow: Sendable {
        var name: String
        var proofMs: Int?
        var proof: String?
        var listedMs: Int?
        var content: CardContent?
        var files: [(CardFile, PulledFile, Int)] = []

        var json: [String: Any] {
            var row: [String: Any] = ["name": name, "files": files.map { file, pulled, ms in
                pulledJSON(file, pulled).merging(["arrivedMs": ms]) { $1 }
            }]
            row["proofMs"] = proofMs
            row["proof"] = proof
            row["listedMs"] = listedMs
            row["taken"] = content?.created.description
            return row
        }
    }

    /// Times count from Lutty's own shutter press, or from the start when the camera's button was used.
    private static func collect(_ events: AsyncStream<CaptureEvent>, _ session: CameraSession,
                                start: ContinuousClock.Instant, proofs: URL?) async -> (rows: [ShotRow], failures: [String]) {
        var rows: [Int: ShotRow] = [:], failures: [String] = []
        func elapsed() async -> Int { Int(seconds(.now - (await session.lastRelease ?? start)) * 1000) }
        for await event in events {
            switch event {
            case .proof(let shot, let jpeg):
                rows[shot.id, default: ShotRow(name: shot.name)].proofMs = await elapsed()
                guard let proofs else { break }
                do { rows[shot.id]?.proof = try save(jpeg, to: proofs, named: "\(shot.name)-proof.jpg") } catch {
                    failures.append("\(shot.name) proof: \(error.localizedDescription)")
                }
            case .listed(let shot):
                rows[shot.id, default: ShotRow(name: shot.name)].content = shot.content
                rows[shot.id]?.listedMs = await elapsed()
            case .original(let shot, let file, let pulled):
                rows[shot.id, default: ShotRow(name: shot.name)].files.append((file, pulled, await elapsed()))
            case .failed(_, let file, let error): failures.append("\(file): \(error.localizedDescription)")
            }
        }
        return (rows.sorted { $0.key < $1.key }.map(\.value), failures)
    }

    private static func record(_ c: Invocation) async throws -> Any {
        guard let raw = c["seconds"] else { throw CLIError.usage("--seconds S is required.") }
        let length = try c.number(raw, in: 0.5...86_400, label: "seconds")
        let folder = c.arguments.first.map(url), pairs = try pairs(c)
        let log = try c["log"].map { try c.choice($0, from: ["on", "off"], label: "log") }
        return try await withCamera(c, stopsGently: true) { session, stop in
            try await session.setMode(.movie)
            if let log { try await session.set(.log, to: log) }
            for (setting, value) in pairs { try await session.set(setting, to: value) }
            if let folder { try makeFolder(folder) }
            let events = try await session.startCapture(CaptureOptions(folder: folder, includesClips: true))
            let collector = Task { await collect(events, session, start: .now, proofs: nil) }
            do {
                try await session.startRecording()
                try await stop.sleep(.seconds(length))
                try await session.stopRecording()
            } catch {
                await session.stopCapture()
                throw error
            }
            _ = try await session.finishCapture()
            let shots = await collector.value
            guard let clip = shots.rows.first(where: { $0.content?.kind == .clip }), let content = clip.content else {
                throw CameraError.recording("The clip was recorded but is not on the camera's list yet. Try camera card list.")
            }
            var result = contentJSON(content)
            if !clip.files.isEmpty { result["copied"] = clip.files.map { pulledJSON($0.0, $0.1) } }
            if !shots.failures.isEmpty { result["failures"] = shots.failures }
            result["stoppedEarly"] = stop.isRequested
            return Report(result)
        }
    }

    private static func focus(_ c: Invocation) async throws -> Any {
        guard c.arguments.count != 1 else { throw CLIError.usage("Give both X and Y, from 0 to 1, or neither.") }
        let point = try c.arguments.map { try c.number($0, in: 0...1, label: "focus point") }
        let frameFile = c["frame"].map(url)
        return try await withCamera(c) { session, _ in
            var result: [String: Any] = [:]
            if point.count == 2 {
                result["point"] = point
                try await session.touch(x: point[0], y: point[1])
            }
            result["focus"] = try await session.focus().rawValue
            for await frame in await session.liveView() {
                result["focusBoxes"] = frame.focusBoxes.map(boxJSON)
                if let frameFile {
                    result["frame"] = try save(frame.jpeg, to: frameFile.deletingLastPathComponent(), named: frameFile.lastPathComponent)
                }
                break
            }
            return Report(result)
        }
    }

    // MARK: Card

    private struct Selection: Sendable {
        var first: CameraClock?
        var last: CameraClock?
        var kind: CardContent.Kind?
        var minimumRating: Int?
        var isProtected: Bool
        var isMarked: Bool
        var limit: Int
        var names: Set<String> = []

        init(_ c: Invocation) throws {
            func day(_ name: String) throws -> CameraClock? {
                try c[name].map {
                    guard let day = CameraClock(day: $0) else { throw CLIError.usage("--\(name) takes a date such as 2026-12-22.") }
                    return day
                }
            }
            let date = try day("date"), from = try day("from"), to = try day("to")
            guard date == nil || (from == nil && to == nil), (from == nil) == (to == nil) else {
                throw CLIError.usage("Use --date, or --from with --to.")
            }
            first = date ?? from
            last = date ?? to
            if let first, let last, last < first { throw CLIError.usage("--to is before --from.") }
            kind = try c["kind"].map { try c.choice($0, from: ["photo", "clip"], label: "kind") == "clip" ? .clip : .still }
            minimumRating = try c["min-rating"].map { try c.integer($0, in: 1...5, label: "min-rating") }
            isProtected = c["protected"] != nil
            isMarked = c["marked"] != nil
            limit = try c.integer(c["limit"] ?? "10000", in: 1...100_000, label: "limit")
        }

        /// Five stars or a reject from the Camera page win over the camera's own stars.
        private func stars(_ content: CardContent, _ marks: [RollItem.ID: MediaMark]) -> Int {
            switch marks[RollItem.id(name: content.stem, taken: content.created)] {
            case .pick: 5
            case .reject, .unmarked: 0
            case nil: content.rating
            }
        }

        private func stars(_ item: RollItem, _ marks: [RollItem.ID: MediaMark]) -> Int {
            switch marks[item.id] {
            case .pick: 5
            case .reject, .unmarked: 0
            case nil: item.rating
            }
        }

        func validate(for card: MountedCard) throws {
            if minimumRating != nil, !card.hasCameraStars {
                throw CLIError.failed("E_CARD", "\(card.name) does not store star ratings, so --min-rating cannot be used here.")
            }
            if isProtected, !card.hasProtection {
                throw CLIError.failed("E_CARD", "\(card.name) does not mark protected files, so --protected cannot be used here.")
            }
            if isMarked, !card.hasShotMarks {
                throw CLIError.failed("E_CARD", "\(card.name) does not have Shot Marks, so --marked cannot be used here.")
            }
        }

        static func matches(_ token: String, file: CardFile) -> Bool {
            token == file.name || token == file.stem || token == file.path
        }

        static func matches(_ token: String, file: VolumeCardEntry.File) -> Bool {
            if !token.contains("/") {
                return token == file.name || token == file.stem
            }
            if token == file.path || token == file.url.deletingPathExtension().path(percentEncoded: false) {
                return true
            }
            let fileURL = file.url.standardizedFileURL.resolvingSymlinksInPath()
            let tokenURL = CameraCommands.url(token).standardizedFileURL.resolvingSymlinksInPath()
            let filePath = fileURL.path(percentEncoded: false)
            let tokenPath = tokenURL.path(percentEncoded: false)
            return tokenPath == filePath
                || tokenPath == fileURL.deletingPathExtension().path(percentEncoded: false)
        }

        /// Without dates, the latest day that has pictures.
        func contents(_ session: CameraSession) async throws -> [CardContent] {
            var first = first, last = last
            if first == nil {
                first = try await session.cardDays().last
                last = first
            }
            guard let first, let last else { return [] }
            let marks = await RollMarkStore.standard.all()
            return Array(try await session.cardContents(from: first, through: last).filter { content in
                (kind == nil || content.kind == kind) && stars(content, marks) >= (minimumRating ?? .min)
                    && (!isProtected || content.isProtected) && (!isMarked || content.shotMarks > 0)
                    && (names.isEmpty || content.files.contains { file in names.contains { Self.matches($0, file: file) } })
            }.prefix(limit))
        }

        func entries(_ roll: VolumeRoll, card: MountedCard) async throws -> [VolumeCardEntry] {
            try validate(for: card)
            let all = try await roll.cardEntries()
            var first = first, last = last
            if first == nil {
                first = all.map(\.item.taken.startOfDay).max()
                last = first
            }
            guard let first, let last else { return [] }
            let start = first.startOfDay, end = last.nextDay
            let marks = await RollMarkStore.standard.all()
            return Array(all.filter { entry in
                entry.item.taken >= start && entry.item.taken < end
                    && (kind == nil || (entry.item.kind == .clip ? CardContent.Kind.clip : .still) == kind)
                    && (minimumRating == nil || stars(entry.item, marks) >= (minimumRating ?? .min))
                    && (!isProtected || entry.item.isProtected)
                    && (!isMarked || entry.item.hasShotMarks)
                    && (names.isEmpty || entry.files.contains { file in names.contains { Self.matches($0, file: file) } })
            }.prefix(limit))
        }
    }

    private static func days(_ c: Invocation) async throws -> Any {
        if let card = try await cardSource(c) {
            return try await withCard {
                let entries = try await VolumeRoll(volumes: card.volumes).cardEntries()
                let days = Set(entries.map(\.item.taken.startOfDay)).sorted().map(\.dayDescription)
                return card.report(["days": days])
            }
        }
        return try await withCamera(c) { session, _ in
            Report(["source": "camera", "days": try await session.cardDays().map(\.dayDescription)])
        }
    }

    private static func list(_ c: Invocation) async throws -> Any {
        let selection = try Selection(c)
        if let card = try await cardSource(c) {
            try selection.validate(for: card)
            return try await withCard { [selection] in
                let roll = VolumeRoll(volumes: card.volumes)
                let entries = try await selection.entries(roll, card: card)
                let marks = await RollMarkStore.standard.all()
                let rows = entries.map { cardEntryJSON($0, card: card, mark: marks[$0.item.id]) }
                return card.report(["entries": rows, "count": rows.count])
            }
        }
        return try await withCamera(c) { [selection] session, _ in
            let contents = try await selection.contents(session), marks = await RollMarkStore.standard.all()
            let entries = contents.map { content in
                var row = contentJSON(content)
                // Only when it was chosen in Lutty: "rating" stays what the camera says.
                row["mark"] = marks[RollItem.id(name: content.stem, taken: content.created)]?.rawValue
                return row
            }
            return Report(["source": "camera", "entries": entries, "count": contents.count])
        }
    }

    private static func saveMarks(_ ids: [RollItem.ID], mark: MediaMark?) async throws {
        guard !ids.isEmpty else { return }
        try await withCheckedThrowingContinuation { (saved: CheckedContinuation<Void, any Error>) in
            // A failed save is tried again later and reports again, which a command does not wait for.
            let once = OSAllocatedUnfairLock(initialState: Optional(saved))
            RollMarkStore.standard.save(Dictionary(ids.map { ($0, mark) }, uniquingKeysWith: { $1 })) { error in
                once.withLock { waiting in
                    defer { waiting = nil }
                    return waiting
                }?.resume(with: error.map(Result.failure) ?? .success(()))
            }
        }
    }

    /// Marks pictures as the Camera page does: on this Mac, and never on the card. `camera` forgets the choice.
    private static func mark(_ c: Invocation) async throws -> Any {
        let name = try c.choice(c.arguments[0], from: ["pick", "5", "reject", "unmarked", "camera"], label: "mark")
        let mark = name == "5" ? .pick : MediaMark(rawValue: name)
        let label = name == "5" ? "pick" : name
        var selection = try Selection(c)
        selection.names = Set(c.arguments.dropFirst())
        let isDryRun = c["dry-run"] != nil
        if let card = try await cardSource(c) {
            return try await withCard { [selection] in
                let roll = VolumeRoll(volumes: card.volumes)
                let entries = try await selection.entries(roll, card: card)
                let missing = selection.names.filter { wanted in
                    !entries.contains { entry in entry.files.contains { Selection.matches(wanted, file: $0) } }
                }.sorted()
                guard missing.isEmpty else {
                    throw CameraError.card("Not on the card for the chosen dates: \(missing.joined(separator: ", ")).")
                }
                let ids = entries.map(\.item.id)
                if !isDryRun { try await saveMarks(ids, mark: mark) }
                return card.report(["mark": label, "names": entries.map(\.item.name), "count": ids.count, "dryRun": isDryRun])
            }
        }
        return try await withCamera(c) { [selection] session, _ in
            let contents = try await selection.contents(session)
            let missing = selection.names.filter { wanted in
                !contents.contains { content in content.files.contains { Selection.matches(wanted, file: $0) } }
            }.sorted()
            guard missing.isEmpty else {
                throw CameraError.card("Not on the card for the chosen dates: \(missing.joined(separator: ", ")).")
            }
            let ids = contents.map { RollItem.id(name: $0.stem, taken: $0.created) }
            if !isDryRun { try await saveMarks(ids, mark: mark) }
            return Report(["source": "camera", "mark": label, "names": contents.compactMap { $0.files.first?.stem }, "count": ids.count,
                           "dryRun": isDryRun])
        }
    }

    private static func pull(_ c: Invocation) async throws -> Any {
        var selection = try Selection(c)
        selection.names = Set(c.arguments.dropFirst())
        let files = try c.choice(c["files"] ?? "all", from: ["all", "raw", "jpeg", "movie"], label: "files")
        let folder = url(c.arguments[0]), isDryRun = c["dry-run"] != nil
        if let card = try await cardSource(c) {
            try selection.validate(for: card)
            return try await withCard { [selection] in
                let roll = VolumeRoll(volumes: card.volumes)
                let entries = try await selection.entries(roll, card: card)
                let jobs = entries.flatMap { entry in entry.files.map { (entry, $0) } }.filter { _, file in
                    files == "all" || file.kind.rawValue == files || (files == "jpeg" && file.kind == .heif)
                }.filter { _, file in
                    selection.names.isEmpty || selection.names.contains { Selection.matches($0, file: file) }
                }
                let missing = selection.names.filter { wanted in
                    !jobs.contains { Selection.matches(wanted, file: $0.1) }
                }.sorted()
                guard missing.isEmpty else {
                    throw CameraError.card("Not on the card for the chosen dates: \(missing.joined(separator: ", ")).")
                }
                let total = jobs.reduce(UInt64(0)) { $0 + $1.1.size }
                guard !isDryRun else {
                    return card.report(["files": jobs.map { cardFileJSON($0.1) }, "count": jobs.count, "bytes": total, "dryRun": true])
                }
                try makeFolder(folder)
                var rows: [[String: Any]] = [], seconds = 0.0, copied: UInt64 = 0
                for (_, file) in jobs {
                    try Task.checkCancellation()
                    let pulled = try await roll.pull(file, into: folder)
                    if pulled.outcome == .copied {
                        seconds += pulled.seconds
                        copied += pulled.bytes
                    }
                    rows.append(pulledCardJSON(file, pulled))
                }
                return card.report(["files": rows, "count": rows.count, "bytes": total,
                                    "megabytesPerSecond": seconds > 0 ? round(Double(copied) / 1e6 / seconds, 1) : 0])
            }
        }
        return try await withCamera(c) { [selection] session, _ in
            let contents = try await selection.contents(session)
            let jobs = contents.flatMap { content in content.files.map { (content, $0) } }.filter { _, file in
                files == "all" || file.kind.rawValue == files || (files == "jpeg" && file.kind == .heif)
            }.filter { _, file in
                // A name with an extension asks for that file, a bare name for all files of the shot.
                selection.names.isEmpty || selection.names.contains { Selection.matches($0, file: file) }
            }
            let missing = selection.names.filter { wanted in
                !jobs.contains { Selection.matches(wanted, file: $0.1) }
            }.sorted()
            guard missing.isEmpty else {
                throw CameraError.card("Not on the card for the chosen dates: \(missing.joined(separator: ", ")).")
            }
            let total = jobs.reduce(UInt64(0)) { $0 + $1.1.size }
            guard !isDryRun else {
                return Report(["source": "camera", "files": jobs.map { fileJSON($0.1) }, "count": jobs.count, "bytes": total, "dryRun": true])
            }
            try makeFolder(folder)
            var rows: [[String: Any]] = [], seconds = 0.0, copied: UInt64 = 0
            for (content, file) in jobs {
                let pulled = try await session.pull(file, of: content, into: folder)
                if pulled.outcome == .copied {
                    seconds += pulled.seconds
                    copied += pulled.bytes
                }
                rows.append(pulledJSON(file, pulled))
            }
            return Report(["source": "camera", "files": rows, "count": rows.count, "bytes": total,
                           "megabytesPerSecond": seconds > 0 ? round(Double(copied) / 1e6 / seconds, 1) : 0])
        }
    }

    private static func thumbnail(_ c: Invocation) async throws -> Any {
        var selection = try Selection(c)
        let wanted = c.arguments[0]
        selection.names = [wanted]
        let output = url(c.arguments[1]), isLarge = c["large"] != nil
        if let card = try await cardSource(c) {
            return try await withCard { [selection] in
                let roll = VolumeRoll(volumes: card.volumes)
                let matches = try await selection.entries(roll, card: card)
                guard !matches.isEmpty else {
                    throw CameraError.card("\(wanted) is not on the card for that date.")
                }
                guard matches.count == 1 else {
                    let paths = matches.compactMap { $0.files.first?.path }.joined(separator: ", ")
                    throw CameraError.card("More than one file matches \(wanted): \(paths). Name the path from camera card list, or choose a volume with --card.")
                }
                let jpeg = try await roll.preview(matches[0].item, isLarge ? .screen : .tile)
                let file = try save(jpeg, to: output.deletingLastPathComponent(), named: output.lastPathComponent)
                return card.report(["file": file, "bytes": jpeg.count])
            }
        }
        return try await withCamera(c) { [selection] session, _ in
            guard let content = try await selection.contents(session).first else {
                throw CameraError.card("\(wanted) is not on the card for that date.")
            }
            let jpeg = try await session.thumbnail(content, isLarge: isLarge)
            let file = try save(jpeg, to: output.deletingLastPathComponent(), named: output.lastPathComponent)
            return Report(["source": "camera", "file": file, "bytes": jpeg.count])
        }
    }

    // MARK: Looks

    static func lookSlot(_ c: Invocation, _ text: String) throws -> LookSlot {
        guard let slot = LookSlot(try c.integer(text, in: 1...16, label: "slot")) else { throw CLIError.usage("Slots run from 1 to 16.") }
        return slot
    }

    private static func sendLook(_ c: Invocation) async throws -> Any {
        let slot = try c["slot"].map { try lookSlot(c, $0) }, replaces = c["replace"] != nil
        let input = LookInput(rawValue: try c.choice(c["input"] ?? "cine", from: LookInput.allCases.map(\.rawValue), label: "input")) ?? .cine
        guard !replaces || slot != nil else { throw CLIError.usage("--replace needs --slot N.") }
        let cube: CameraCube
        do { cube = try CameraCube(contentsOf: url(c.arguments[0]), name: c["name"]) } catch let error as CameraError { throw failure(error) } catch {
            throw CLIError.failed("E_IO", error.localizedDescription)
        }
        var result: [String: Any] = ["name": cube.name, "points": cube.size, "bytes": cube.file.count,
                                     "limitedValues": cube.limitedValues, "input": input.rawValue]
        if c["dry-run"] != nil {
            result["dryRun"] = true
            return result
        }
        let stored = try await withCamera(c) { session, _ in
            Report(slotJSON(try await session.sendLook(cube, to: slot, input: input, replacing: replaces)))
        }
        return result.merging(stored) { $1 }
    }

    private static func monitor(_ c: Invocation) async throws -> Any {
        let look: MonitorLook = switch c.arguments[0] {
        case "s-log3": .log
        case "s709": .s709
        case "709": .rec709
        default: .user(try lookSlot(c, c.arguments[0]))
        }
        let turnsLogOn = try c["log"].map { try c.choice($0, from: ["on"], label: "log") } != nil
        return try await withCamera(c) { session, _ in
            let before = await session.status
            if turnsLogOn { try await session.set(.log, to: "on") }
            try await session.monitor(look)
            await session.keepChanges()
            let status = await session.status
            return Report(["monitorLook": status[.monitorLook]?.value ?? "", "log": status.isLogOn ? "on" : "off",
                           "previousLog": before.isLogOn ? "on" : "off", "kept": true])
        }
    }

    // MARK: Session

    /// JSON built inside a session. It is made once and handed over, never shared.
    struct Report: @unchecked Sendable {
        var json: [String: Any]
        init(_ json: [String: Any]) { self.json = json }
    }

    /// Set by the first Ctrl-C, so a wait can end early and still deliver what arrived.
    final class StopRequest: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)
        var isRequested: Bool { flag.withLock { $0 } }
        func request() { flag.withLock { $0 = true } }

        func sleep(_ duration: Duration) async throws {
            let end = ContinuousClock.now.advanced(by: duration)
            while ContinuousClock.now < end, !isRequested { try await Task.sleep(for: min(.milliseconds(50), end - .now)) }
        }
    }

    /// Calls `onSignal` on each SIGINT and SIGTERM until `stopHandling` is called.
    static func handleSignals(_ onSignal: @escaping @Sendable () -> Void) -> [any DispatchSourceSignal] {
        [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
            source.setEventHandler { onSignal() }
            source.resume()
            return source
        }
    }

    /// Lets Ctrl-C end the command again, for whatever it still does after the handled work.
    static func stopHandling(_ signals: [any DispatchSourceSignal]) {
        signals.forEach { $0.cancel() }
        for number in [SIGINT, SIGTERM] { signal(number, SIG_DFL) }
    }

    /// Runs cancellable work under SIGINT/SIGTERM so Ctrl-C reports `E_CANCELLED` cleanly.
    static func cancellable<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async throws -> T {
        let work = Task { try await body() }
        let signals = handleSignals { work.cancel() }
        let outcome = await work.result
        stopHandling(signals)
        do { return try outcome.get() } catch {
            if error is CancellationError { throw CLIError.failed("E_CANCELLED", "Stopped.") }
            throw failure(error)
        }
    }

    /// Runs mounted-card work so Ctrl-C or SIGTERM cancels the task cleanly and removes unfinished copies.
    private static func withCard(_ body: @escaping @Sendable () async throws -> Report) async throws -> [String: Any] {
        try await cancellable(body).json
    }

    /// Opens the camera, runs `body`, and always puts settings back, including after Ctrl-C.
    /// With `stopsGently` the first Ctrl-C only asks the body to finish. The next one cancels it.
    static func withCamera(_ c: Invocation, stopsGently: Bool = false,
                           _ body: @escaping @Sendable (CameraSession, StopRequest) async throws -> Report) async throws -> [String: Any] {
        let (report, notRestored) = try await withSession(c, stopsGently: stopsGently, body)
        return report.json.merging(notRestored.isEmpty ? [:] : ["notRestored": notRestored]) { $1 }
    }

    /// The same for any result, with the settings that could not be put back.
    static func withSession<T: Sendable>(_ c: Invocation, stopsGently: Bool = false,
                                         _ body: @escaping @Sendable (CameraSession, StopRequest) async throws -> T) async throws -> (T, [String]) {
        let timeout = try timeout(c)
        // LUTTY_CAMERA=simulated runs the contract suite without hardware.
        let session = CameraSession(connector: CameraHardware.current.connector, reconnects: false)
        let stop = StopRequest()
        let work = Task {
            try await session.open(timeout: .seconds(timeout))
            return try await body(session, stop)
        }
        let signals = handleSignals {
            if stopsGently, !stop.isRequested { stop.request() } else { work.cancel() }
        }
        let outcome = await work.result
        let closing = await session.close()
        stopHandling(signals)
        do { return (try outcome.get(), closing.notRestored) } catch { throw failure(error, notRestored: closing.notRestored) }
    }

    static func timeout(_ c: Invocation) throws -> Double { try c.number(c["timeout"] ?? "20", in: 0.1...600, label: "timeout") }

    static func failure(_ error: any Error, notRestored: [String] = []) -> CLIError {
        let suffix = notRestored.isEmpty ? "" : " Not put back on the camera: \(notRestored.joined(separator: ", "))."
        if error is CancellationError { return .failed("E_CANCELLED", "Stopped." + (suffix.isEmpty ? " Camera settings were put back." : suffix)) }
        if let error = error as? CLIError { return error }
        if let error = error as? PhotosError { return PhotosCommands.failure(error) }
        if let error = error as? ReceiverError { return .failed("E_IO", error.localizedDescription + suffix) }
        guard let error = error as? CameraError else { return .failed("E_IO", error.localizedDescription + suffix) }
        let code = switch error {
        case .notFound: "E_NO_CAMERA"
        case .inUse: "E_CAMERA_BUSY"
        case .disconnected, .closed: "E_DISCONNECTED"
        case .timedOut: "E_TIMEOUT"
        case .unavailable, .notAllowed: "E_CAMERA_SETTING"
        case .ignored: "E_CAMERA_IGNORED"
        case .shutterDidNotFire: "E_SHUTTER"
        case .recording: "E_RECORDING"
        case .card, .verification: "E_CARD"
        case .look: "E_LOOK"
        case .slotOccupied, .fileExists: "E_EXISTS"
        case .unsupported, .refused, .badReply: "E_CAMERA"
        }
        return .failed(code, error.localizedDescription + suffix)
    }

    // MARK: Files and JSON

    static func url(_ path: String) -> URL { URL(fileURLWithPath: WorkspaceState.path(path)) }

    static func makeFolder(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private static func save(_ data: Data, to folder: URL, named name: String) throws -> String {
        let file = folder.appendingPathComponent(name)
        do { try data.write(to: file, options: .withoutOverwriting) } catch CocoaError.fileWriteFileExists {
            throw CameraError.fileExists(name)
        }
        return file.path
    }

    static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Decimal, because JSONSerialization prints a rounded Double with all its binary digits.
    static func round(_ value: Double, _ places: Int) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value))
    }

    private static func modeName(_ mode: ShootingMode) -> String { "\(mode.kind.rawValue)-\(mode.program.rawValue)" }

    private static func statusJSON(_ status: CameraStatus) -> [String: Any] {
        var card: [String: Any] = ["present": status.hasCard, "busy": status.isCardBusy]
        card["shotsRemaining"] = status.shotsRemaining
        card["movieSecondsRemaining"] = status.movieSecondsRemaining
        var result: [String: Any] = ["model": status.model, "firmware": status.firmware, "card": card,
                                     "mode": status.mode.map(modeName) ?? "other", "recording": status.isRecording,
                                     "log": status.isLogOn ? "on" : "off", "heat": status.heat.rawValue,
                                     "settings": Dictionary(uniqueKeysWithValues: status.settings.filter { !$0.value.isEmpty }
                                         .map { ($0.setting.rawValue, $0.value) })]
        result["lens"] = status.lens
        result["batteryPercent"] = status.batteryPercent
        return result
    }

    private static func settingJSON(_ state: CameraSettingState) -> [String: Any] {
        var row: [String: Any] = ["name": state.setting.rawValue, "title": state.setting.title, "value": state.value,
                                  "writable": state.isWritable, "allowed": state.allowed]
        if let range = state.range { row["range"] = [range.lowerBound, range.upperBound] }
        return row
    }

    private static func boxJSON(_ box: LiveViewBox) -> [String: Any] {
        ["focused": box.isFocused, "x": round(box.centreX, 4), "y": round(box.centreY, 4),
         "width": round(box.width, 4), "height": round(box.height, 4)]
    }

    static func slotJSON(_ slot: CameraLookSlot) -> [String: Any] {
        var row: [String: Any] = ["slot": slot.slot.number, "empty": slot.name == nil]
        row["name"] = slot.name
        return row
    }

    private static func fileJSON(_ file: CardFile) -> [String: Any] {
        var row: [String: Any] = ["name": file.name, "path": file.path, "kind": file.kind.rawValue, "bytes": file.size]
        row["width"] = file.width
        row["height"] = file.height
        if let video = file.video {
            row["codec"] = video.codec
            row["framesPerSecond"] = video.framesPerSecond
            row["megabitsPerSecond"] = video.megabitsPerSecond
            row["sLog3"] = video.isSLog3
        }
        return row
    }

    private static func contentJSON(_ content: CardContent) -> [String: Any] {
        ["kind": content.kind == .still ? "photo" : content.kind == .clip ? "clip" : "other", "name": content.stem,
         "taken": content.created.description, "rating": max(0, content.rating), "protected": content.isProtected,
         "shotMarks": content.shotMarks, "files": content.files.map(fileJSON)]
    }

    private static func pulledJSON(_ file: CardFile, _ pulled: PulledFile) -> [String: Any] {
        var row: [String: Any] = ["name": file.name, "file": pulled.url.path, "bytes": pulled.bytes,
                                  "outcome": pulled.outcome.rawValue, "seconds": round(pulled.seconds, 2)]
        row["sha256"] = pulled.sha256
        return row
    }

    private static func cardFileJSON(_ file: VolumeCardEntry.File, isSLog3: Bool? = nil) -> [String: Any] {
        var row: [String: Any] = ["name": file.name, "path": file.path, "kind": file.kind.rawValue, "bytes": file.size]
        if let isSLog3 { row["sLog3"] = isSLog3 }
        return row
    }

    private static func cardEntryJSON(_ entry: VolumeCardEntry, card: MountedCard, mark: MediaMark?) -> [String: Any] {
        var row: [String: Any] = [
            "kind": entry.item.kind.rawValue,
            "name": entry.item.name,
            "taken": entry.item.taken.description,
            "files": entry.files.map { cardFileJSON($0, isSLog3: entry.item.kind == .clip && card.hasShotMarks ? entry.item.isSLog3 : nil) },
        ]
        if card.hasCameraStars { row["rating"] = max(0, entry.item.rating) }
        if card.hasProtection { row["protected"] = entry.item.isProtected }
        if card.hasShotMarks { row["shotMarks"] = entry.item.hasShotMarks ? 1 : 0 }
        row["mark"] = mark?.rawValue
        return row
    }

    private static func pulledCardJSON(_ file: VolumeCardEntry.File, _ pulled: PulledFile) -> [String: Any] {
        var row: [String: Any] = ["name": file.name, "path": file.path, "file": pulled.url.path, "bytes": pulled.bytes,
                                  "outcome": pulled.outcome.rawValue, "seconds": round(pulled.seconds, 2)]
        row["sha256"] = pulled.sha256
        return row
    }

    // MARK: Help

    static var guide: [String: Any] {
        ["guide": help, "settings": CameraSetting.allCases.map { ["name": $0.rawValue, "title": $0.title] },
         "commands": commands.map {
             ["usage": $0.usage, "values": $0.options.filter(\.value).keys.sorted(),
              "flags": $0.options.filter { !$0.value }.keys.sorted()] as [String: Any]
         }]
    }

    static let help = """
        Camera — control a Sony camera over USB, read recognised camera and drone cards and send looks
        Tested on the A7C II. No workspace or driver is needed. macOS may ask once whether your
        terminal app may use files on a removable volume. Allow it, or no camera is found.

        Before you start
          Connect the camera by USB, switch it on and set USB Connection Mode to
          Remote Shooting (PC Remote). Close Photos, Image Capture and other camera apps.
          One program can hold the camera at a time. Run one camera command at a time.
          macOS needs up to 10 seconds between two camera commands, so the second one waits.
          Every command except receive DIR and help takes --timeout S, how long to look for the camera (default 20).

        What Lutty changes
          live, shoot, record, focus and looks send put every setting back when they end,
          also after Ctrl-C or an error. notRestored lists any that could not be.
          set and looks monitor keep their change, and report the previous value.
          Log Shooting stays on after a session ends. The mode dial takes over again.
          Nothing here can delete, format, reset or update the camera.

        1. Look at the camera
          lutty-cli camera detect
          lutty-cli camera status
          lutty-cli camera settings iso
          lutty-cli camera settings --mode movie
          Allowed values depend on the mode. Use the names exactly as listed.
          detect says what is connected and in which USB mode, and opens nothing. It also
          finds mounted Sony and DJI cards.

        2. Change a setting for good
          lutty-cli camera set iso 400
          lutty-cli camera set shutter 1/200
          lutty-cli camera set log on
          Every change is read back. E_CAMERA_IGNORED means the camera said yes and
          kept its old value. E_CAMERA_SETTING means it is not available now.

        3. See through the lens
          lutty-cli camera live ./frames --frames 3
          lutty-cli camera live --seconds 5
          With DIR it saves JPEG frames of about 1024 by 680. Without DIR it measures the
          rate. Frames already carry the camera's own look, exposure and white balance.
          Focus boxes are fractions of the picture from its top left.

        4. Focus
          lutty-cli camera focus
          lutty-cli camera focus 0.25 0.5 --frame focus.jpg
          Reports focused, failed, tracking or none. None is normal in manual focus.
          X and Y run from 0 to 1 from the top left. The camera keeps the point off the edges.

        5. Take photos
          lutty-cli camera capture ./photos --sequence hdr
          Use Single drive, M, fixed ISO and RAW. HDR steps the shutter ±2 stops.
          HDR and Clean try a RAW comparison. hdr5, night and best-moment keep the group for review.
          Auto takes Clean at ISO 1600 or higher in manual RAW, otherwise one shot.
          lutty-cli camera shoot ./photos
          lutty-cli camera shoot ./photos --count 3 --originals raw --save-proofs
          lutty-cli camera shoot ./photos --burst 1.5 --set drive=continuous-hi
          lutty-cli camera shoot ./photos --watch 60
          lutty-cli camera shoot --set iso=200 --set file-format=raw+jpeg
          --watch copies whatever you shoot with the camera's own button. Ctrl-C ends it
          early and still finishes the copies. Without DIR photos stay on the card only.
          --originals chooses files (default all). A shot without that kind is copied in
          the kind it has. --save-proofs keeps the 2 megapixel preview as NAME-proof.jpg.
          --no-focus switches to manual focus, fires with the lens where it is, and puts the
          focus mode back. Times count from the shutter press.
          missing lists shots that sent a preview but never appeared on the card.

        6. Record a clip
          lutty-cli camera record ./clips --seconds 5 --log on
          lutty-cli camera record --seconds 10 --set movie-quality=50m-422-10
          Movie mode is chosen over the dial. The start and stop are confirmed by the
          camera. Ctrl-C stops the recording cleanly.

        7. Copy from the card
          lutty-cli camera card days
          lutty-cli camera card list --date 2026-12-22 --min-rating 3
          lutty-cli camera card pull ./selects --date 2026-12-22 --protected --dry-run
          lutty-cli camera card pull ./selects DSC00012 C0003.MP4 --date 2026-12-22
          lutty-cli camera card list --card /Volumes/Untitled
          lutty-cli camera card thumbnail DSC00012 preview.jpg --large
          Works with a Sony camera in Remote Shoot or Mass Storage mode, a DJI drone on a
          cable, and a recognised Sony or DJI card in a reader. Nothing is ever written to
          the card, and DJI .LRF preview files are never listed or copied.
          Without --card, a Sony camera in Remote Shoot is used first, else the one
          recognised card that is connected. If several are connected, Lutty names them
          and asks for --card VOLUME.
          When a drone has two storages with the same file name on both, camera card list
          shows both entries with their full path. Pass that path as NAME to pull,
          thumbnail or mark just one of them, or choose one storage with --card VOLUME.
          Without dates the latest day is used. Filters combine: --kind photo|clip,
          --min-rating 1..5, --protected, --marked (has a Shot Mark), --files, --limit.
          Filters a card cannot answer (such as --min-rating, --protected or --marked on a
          DJI card) fail with E_CARD instead of returning an empty list.
          Marks from camera card mark or the Camera page stay on this Mac and count for
          --min-rating on Sony cards: five stars are 5, a reject or cleared stars are 0.
          The list shows them as "mark".
          Every copy is checked against its size and read back from disk (sha256).
          Files are never replaced. The same file again gives alreadyThere. A different
          file with that name becomes "NAME (2)". An interrupted copy resumes when you run
          the command again. Ctrl-C removes the unfinished file.

        8. Finish the latest photo in one step
          lutty-cli camera latest ./share --look warm
          lutty-cli camera latest ./share --target instagram-feed --count 3 --new
          lutty-cli camera latest ./share --card /Volumes/Untitled --saved "My look" --raw
          lutty-cli camera latest ./share --from photos --look warm
          It takes the newest photo that is not rejected, applies the look and writes a
          finished sRGB JPEG. --starred takes the newest five-star photo instead. Five stars
          given on the Camera page of the app count too.
          It works with the camera in Remote Shoot mode, in Mass Storage mode, and with a
          card in a reader. --card names a volume or folder when there are several.
          --from photos takes the photo from Apple Photos, and --from iphone from an
          iPhone on a cable. photos list marks paired motion. photos fetch DIR --manifest
          copies the pair and records timing. photos motion MOV --seconds 1 --key still.png
          saves a frame at the requested offset and reports its actual presentation time.
          --target whatsapp (default, 1600 px), whatsapp-hd (4096), instagram-feed (4:5),
          instagram-story (9:16) or full-size. Nothing is enlarged. Instagram crops follow
          the face or subject, unless the recipe has a crop of its own.
          --look takes a built-in look, a look in the --workspace, or a look file.
          --recipe-file and --saved take the same recipes as edit recipe.
          The JPEG is used when there is one. --raw develops the RAW instead.
          --auto is off for camera JPEGs and on for RAW unless you say otherwise.
          --new leaves out photos that were already delivered from this Mac.
          The files hold no location, serial number, owner name or maker note.

        9. Put a look on the camera
          lutty-cli camera looks bake ./looks --look warm --strength 0.7
          lutty-cli camera looks bake ./looks --recipe-file warm.json --send --slot 16
          lutty-cli camera looks list
          lutty-cli camera looks send Film.cube --dry-run
          lutty-cli camera looks send Film.cube --slot 16
          lutty-cli camera looks monitor 16 --log on
          lutty-cli camera looks monitor s709
          lutty-cli camera looks remove 16
          bake turns a Lutty look or recipe into a .cube the camera accepts, and lists under
          leftOut what one colour table cannot hold, such as grain or a crop.
          Looks are .cube files with 17 or 33 points that turn S-Log3 into Rec.709.
          --input cine (default) expects S-Gamut3.Cine/S-Log3, sgamut3 expects S-Gamut3.
          Without --slot the first empty slot is used. A full slot needs --replace.
          The look changes the camera's screen and live view. The clip stays S-Log3.

        10. Let the camera send its photos over Wi-Fi
          lutty-cli camera receive setup
          lutty-cli camera receive ./incoming --seconds 600
          lutty-cli camera receive status
          lutty-cli camera receive off
          setup needs the USB cable once. It gives the camera this Mac's address and a new
          login, and switches its FTP function on. After that no cable is needed, only the
          same Wi-Fi or phone hotspot. Setup writes one server entry named Lutty, never
          another one, and previousServer is the entry that was selected before.
          The camera then sends every photo, and clips with a Shot Mark. With RAW+JPEG it
          sent only the JPEG. Photos taken while nobody receives wait in the camera.
          receive listens until the time is up or Ctrl-C. A file is listed once it is
          complete. Nothing is replaced: the same photo again appears under alreadyThere.
          While sending is on, the card cannot be read by USB. off ends that, removes the
          login from the camera and puts its earlier server and FTP choices back.
          E_NETWORK says why nothing can arrive: this Mac has a new address, so run setup
          again, or nothing reaches the port. The macOS firewall is then the likely cause:
          check System Settings, Network, Firewall, Options.
          The camera sends without encryption, so use a network you trust.

        Results
          stdout is one JSON object with version, ok and result or error.
          Exit 0 success, 2 E_USAGE for arguments, 1 for the rest:
          E_NO_CAMERA not found, E_CAMERA_BUSY in use by another Lutty,
          E_DISCONNECTED or E_TIMEOUT link lost, E_CAMERA_SETTING, E_CAMERA_IGNORED,
          E_SHUTTER no photo was taken, E_RECORDING, E_CARD, E_LOOK, E_EXISTS,
          E_CANCELLED, E_IO, E_NO_PHOTO nothing to deliver, E_NOT_SET_UP receiving was never
          set up, E_NETWORK, E_PORT the port is taken. After E_TIMEOUT, wait a few seconds
          and retry once. If it fails again, switch the camera off and on.
          Serial numbers, card IDs and passwords are never printed.
        """
}
