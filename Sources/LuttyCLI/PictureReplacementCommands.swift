import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import LuttyProject

/// Implements `picture replace list`, `picture replace set`, and `picture replace remove`.
enum PictureReplacementCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let clipURL = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(clipURL) else {
            throw CLIError.usage("Screen replacement requires a video.")
        }

        var decision = state.decision(file)
        let dryRun = command["dry-run"] != nil

        switch command.command.id {
        case "picture replace list":
            let replacements = decision.pictureReplacements ?? []
            let missing = PictureReplacementRenderer.missingFiles(in: replacements)
            return ([
                "file": file,
                "replacements": try json(replacements),
                "missing": missing.map(\.sourcePath),
            ], nil)

        case "picture replace set":
            guard let rawStart = command["start"] else {
                throw CLIError.usage("Specify --start SECONDS for the passage to replace.")
            }
            guard let rawEnd = command["end"] else {
                throw CLIError.usage("Specify --end SECONDS for the passage to replace.")
            }
            guard let rawSource = command["source"], !rawSource.isEmpty else {
                throw CLIError.usage("Specify --source PATH for the replacement video file.")
            }
            let start = try command.number(rawStart, in: 0...86_400, label: "start")
            let end = try command.number(rawEnd, in: 0...86_400, label: "end")
            guard end - start >= PictureReplacement.minimumDurationSeconds else {
                throw CLIError.usage("The replacement range must be at least \(PictureReplacement.minimumDurationSeconds) seconds long.")
            }
            let sourceStart = try command["source-start"].map {
                try command.number($0, in: 0...86_400, label: "source-start")
            } ?? 0

            let clipInfo: PictureReplacement.SourceInfo
            do {
                clipInfo = try await PictureReplacementRenderer.probeVideo(of: clipURL)
            } catch {
                throw CLIError.failed("E_MEDIA", error.localizedDescription)
            }
            let rawClipDuration = CMTime(seconds: clipInfo.durationSeconds, preferredTimescale: TimelineEdits.timeScale)
            let clipDuration: Double
            if let timeline = decision.timeline {
                let segments = timeline.segments(sourceDuration: rawClipDuration)
                clipDuration = segments.last?.end ?? clipInfo.durationSeconds
            } else {
                clipDuration = clipInfo.durationSeconds
            }
            guard clipDuration.isFinite, clipDuration > 0 else {
                throw CLIError.failed("E_MEDIA", "Could not read this clip’s duration.")
            }
            guard start < clipDuration, end <= clipDuration + 0.05 else {
                throw CLIError.usage("The replacement range must fall inside the clip’s edited duration (\(PictureReplacement.LengthFit.formatSeconds(clipDuration))).")
            }
            let clampedEnd = min(end, clipDuration)
            guard clampedEnd - start >= PictureReplacement.minimumDurationSeconds else {
                throw CLIError.usage("The replacement range must be at least \(PictureReplacement.minimumDurationSeconds) seconds long.")
            }

            let sourceURL = resolvePath(rawSource)
            let sourceInfo: PictureReplacement.SourceInfo
            do {
                sourceInfo = try await PictureReplacementRenderer.probeVideo(of: sourceURL)
            } catch {
                throw CLIError.failed("E_MEDIA", error.localizedDescription)
            }
            guard sourceStart < sourceInfo.durationSeconds else {
                throw CLIError.usage("source-start must be shorter than the replacement video (\(PictureReplacement.LengthFit.formatSeconds(sourceInfo.durationSeconds))).")
            }

            let normalizedSource = LibraryPathKey.normalizedFilePath(sourceURL.path)
            let replacement = PictureReplacement(
                start: start,
                end: clampedEnd,
                sourcePath: normalizedSource,
                sourceStart: sourceStart
            )
            let fit = PictureReplacement.Fit.evaluate(
                sourceDuration: sourceInfo.durationSeconds,
                sourceStart: sourceStart,
                rangeDuration: replacement.duration,
                sourceSize: sourceInfo.size,
                clipSize: clipInfo.size
            )

            var probeGrade = Grade()
            probeGrade.pictureReplacements = decision.pictureReplacements ?? []
            probeGrade.setPictureReplacement(replacement)
            let updated = probeGrade.pictureReplacements

            var result: [String: Any] = [
                "file": file,
                "dryRun": dryRun,
                "replacement": try json(replacement),
                "replacements": try json(updated),
                "sourceDuration": sourceInfo.durationSeconds,
                "rangeDuration": replacement.duration,
                "differenceSeconds": fit.differenceSeconds,
                "addsBlackBars": fit.addsBlackBars,
                "sourceSize": [Int(sourceInfo.size.width.rounded()), Int(sourceInfo.size.height.rounded())],
                "clipSize": [Int(clipInfo.size.width.rounded()), Int(clipInfo.size.height.rounded())],
            ]
            if let notice = fit.notice {
                result["notice"] = notice
            }

            guard !dryRun else { return (result, nil) }
            decision.pictureReplacements = updated.isEmpty ? nil : updated
            var next = state
            next.decisions[file] = decision
            return (result, next)

        case "picture replace remove":
            var probeGrade = Grade()
            let before = decision.pictureReplacements ?? []
            probeGrade.pictureReplacements = before
            let removeAll = command["all"] != nil
            let rawStart = command["start"]
            let rawEnd = command["end"]

            if let rawID = command.arguments.first {
                guard let id = UUID(uuidString: rawID) else {
                    throw CLIError.usage("Provide a valid replacement ID.")
                }
                guard probeGrade.removePictureReplacement(id: id) else {
                    throw CLIError.failed("E_MEDIA", "No screen replacement matched ID \(rawID).")
                }
            } else if removeAll {
                probeGrade.clearPictureReplacements()
            } else if rawStart != nil || rawEnd != nil {
                let start = try rawStart.map { try command.number($0, in: 0...86_400, label: "start") } ?? 0
                let end = try rawEnd.map { try command.number($0, in: 0...86_400, label: "end") } ?? Double.greatestFiniteMagnitude
                guard end > start else {
                    throw CLIError.usage("--end must be greater than --start.")
                }
                _ = probeGrade.removePictureReplacements(overlapping: start, end: end)
            } else {
                throw CLIError.usage("Specify a replacement ID, --start/--end range, or --all.")
            }

            let after = probeGrade.pictureReplacements
            let result: [String: Any] = [
                "file": file,
                "dryRun": dryRun,
                "removed": before.count - after.count,
                "replacements": try json(after),
            ]
            guard !dryRun, after != before else { return (result, nil) }
            decision.pictureReplacements = after.isEmpty ? nil : after
            var next = state
            next.decisions[file] = decision
            return (result, next)

        default:
            throw CLIError.usage("Choose picture replace list, set, or remove.")
        }
    }

    private static func resolvePath(_ raw: String) -> URL {
        let expanded = (raw as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
            .appending(path: expanded)
            .standardizedFileURL
    }
}
