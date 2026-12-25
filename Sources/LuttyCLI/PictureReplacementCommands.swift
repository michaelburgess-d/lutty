import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import LuttyProject

/// Shared CLI parsing for `audio replace` and `picture replace`.
enum PassageReplacementCLI {
    struct SetArgs { let start, end, sourceStart: Double; let sourceURL: URL }
    enum RemoveTarget { case id(UUID), all, range(start: Double, end: Double) }

    static func parseSetArgs(_ command: Invocation, minDuration: Double, sourceNoun: String) throws -> SetArgs {
        guard let rawStart = command["start"] else { throw CLIError.usage("Specify --start SECONDS for the passage to replace.") }
        guard let rawEnd = command["end"] else { throw CLIError.usage("Specify --end SECONDS for the passage to replace.") }
        guard let rawSource = command["source"], !rawSource.isEmpty else {
            throw CLIError.usage("Specify --source PATH for the replacement \(sourceNoun).")
        }
        let start = try command.number(rawStart, in: 0...86_400, label: "start")
        let end = try command.number(rawEnd, in: 0...86_400, label: "end")
        guard end - start >= minDuration else {
            throw CLIError.usage("The replacement range must be at least \(minDuration) seconds long.")
        }
        let sourceStart = try command["source-start"].map { try command.number($0, in: 0...86_400, label: "source-start") } ?? 0
        let expanded = (rawSource as NSString).expandingTildeInPath
        let url = expanded.hasPrefix("/")
            ? URL(fileURLWithPath: expanded).standardizedFileURL
            : URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true).appending(path: expanded).standardizedFileURL
        return SetArgs(start: start, end: end, sourceStart: sourceStart, sourceURL: url)
    }

    static func parseRemoveTarget(_ command: Invocation) throws -> RemoveTarget {
        if let rawID = command.arguments.first {
            guard let id = UUID(uuidString: rawID) else { throw CLIError.usage("Provide a valid replacement ID.") }
            return .id(id)
        }
        if command["all"] != nil { return .all }
        if command["start"] != nil || command["end"] != nil {
            let start = try command["start"].map { try command.number($0, in: 0...86_400, label: "start") } ?? 0
            let end = try command["end"].map { try command.number($0, in: 0...86_400, label: "end") } ?? Double.greatestFiniteMagnitude
            guard end > start else { throw CLIError.usage("--end must be greater than --start.") }
            return .range(start: start, end: end)
        }
        throw CLIError.usage("Specify a replacement ID, --start/--end range, or --all.")
    }

    static func validateRange(start: Double, end: Double, clipDuration: Double, minDuration: Double, format: (Double) -> String) throws {
        guard start < clipDuration, end <= clipDuration + 0.05 else {
            throw CLIError.usage("The replacement range must fall inside the clip’s edited duration (\(format(clipDuration))).")
        }
        guard min(end, clipDuration) - start >= minDuration else {
            throw CLIError.usage("The replacement range must be at least \(minDuration) seconds long.")
        }
    }

    static func removeResult<T: Encodable>(
        _ command: Invocation, file: String, dryRun: Bool, before: [T], errorCode: String, noun: String,
        removeID: (UUID) -> Bool, clearAll: () -> Void, removeOverlap: (Double, Double) -> Void, current: () -> [T]
    ) throws -> (result: [String: Any], changed: Bool) {
        switch try parseRemoveTarget(command) {
        case .id(let id):
            guard removeID(id) else { throw CLIError.failed(errorCode, "No \(noun) replacement matched ID \(id.uuidString).") }
        case .all: clearAll()
        case .range(let start, let end): removeOverlap(start, end)
        }
        let after = current()
        let result: [String: Any] = ["file": file, "dryRun": dryRun, "removed": before.count - after.count, "replacements": try json(after)]
        return (result, !dryRun && after.count != before.count)
    }
}

/// Implements `picture replace list`, `picture replace set`, and `picture replace remove`.
enum PictureReplacementCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"]), clipURL = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(clipURL) else { throw CLIError.usage("Screen replacement requires a video.") }
        var decision = state.decision(file)
        let dryRun = command["dry-run"] != nil

        switch command.command.id {
        case "picture replace list":
            let reps = decision.pictureReplacements ?? []
            return (["file": file, "replacements": try json(reps), "missing": PictureReplacementRenderer.missingFiles(in: reps).map(\.sourcePath)], nil)

        case "picture replace set":
            let parsed = try PassageReplacementCLI.parseSetArgs(command, minDuration: PictureReplacement.minimumDurationSeconds, sourceNoun: "video file")
            let timeline = decision.timeline ?? TimelineEdits(), input = InputProfile(rawValue: decision.input ?? "") ?? .display
            let snapped: (start: Double, end: Double, clipDuration: Double, clipSize: CGSize)
            do { snapped = try await PictureReplacementRenderer.snapRange(start: parsed.start, end: parsed.end, forClip: clipURL, timeline: timeline) }
            catch { throw CLIError.failed("E_MEDIA", error.localizedDescription) }
            try PassageReplacementCLI.validateRange(start: parsed.start, end: parsed.end, clipDuration: snapped.clipDuration,
                                                    minDuration: PictureReplacement.minimumDurationSeconds, format: PictureReplacement.Fit.formatSeconds)
            guard snapped.end - snapped.start >= PictureReplacement.minimumDurationSeconds else {
                throw CLIError.usage("The replacement range must be at least \(PictureReplacement.minimumDurationSeconds) seconds long.")
            }
            let rep = PictureReplacement(start: snapped.start, end: snapped.end,
                                         sourcePath: LibraryPathKey.normalizedFilePath(parsed.sourceURL.path), sourceStart: parsed.sourceStart)
            let info: PictureReplacement.SourceInfo
            do {
                let v = try await PictureReplacementRenderer.validate([rep], forClip: clipURL, timeline: timeline, input: input, startsInSource: true)
                v.session.close()
                guard let found = v.sources[rep.id] else {
                    throw PictureReplacementError.unreadableSource(path: rep.sourcePath, fileName: rep.sourceFileName, detail: "Video metadata was unavailable.")
                }
                info = found
            } catch { throw CLIError.failed("E_MEDIA", error.localizedDescription) }
            let fit = PictureReplacement.Fit.evaluate(sourceDuration: info.durationSeconds, sourceStart: parsed.sourceStart,
                                                      rangeDuration: rep.duration, sourceSize: info.size, clipSize: snapped.clipSize,
                                                      isStabilised: decision.stabilisation?.enabled == true)
            var probe = Grade(); probe.pictureReplacements = decision.pictureReplacements ?? []; probe.setPictureReplacement(rep)
            var result: [String: Any] = [
                "file": file, "dryRun": dryRun, "replacement": try json(rep), "replacements": try json(probe.pictureReplacements),
                "sourceDuration": info.durationSeconds, "rangeDuration": rep.duration,
                "differenceSeconds": fit.differenceSeconds, "addsBlackBars": fit.addsBlackBars,
                "sourceSize": [Int(info.size.width.rounded()), Int(info.size.height.rounded())],
                "clipSize": [Int(snapped.clipSize.width.rounded()), Int(snapped.clipSize.height.rounded())],
            ]
            if let notice = fit.notice { result["notice"] = notice }
            guard !dryRun else { return (result, nil) }
            decision.pictureReplacements = probe.pictureReplacements.isEmpty ? nil : probe.pictureReplacements
            var next = state; next.decisions[file] = decision
            return (result, next)

        case "picture replace remove":
            var probe = Grade(); let before = decision.pictureReplacements ?? []; probe.pictureReplacements = before
            let (result, changed) = try PassageReplacementCLI.removeResult(
                command, file: file, dryRun: dryRun, before: before, errorCode: "E_MEDIA", noun: "screen",
                removeID: { probe.removePictureReplacement(id: $0) }, clearAll: { probe.clearPictureReplacements() },
                removeOverlap: { _ = probe.removePictureReplacements(overlapping: $0, end: $1) }, current: { probe.pictureReplacements }
            )
            guard changed else { return (result, nil) }
            decision.pictureReplacements = probe.pictureReplacements.isEmpty ? nil : probe.pictureReplacements
            var next = state; next.decisions[file] = decision
            return (result, next)

        default: throw CLIError.usage("Choose picture replace list, set, or remove.")
        }
    }
}
