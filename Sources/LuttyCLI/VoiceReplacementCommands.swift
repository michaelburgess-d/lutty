import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import LuttyProject

/// Implements `audio replace list`, `audio replace set`, and `audio replace remove`.
/// Never accesses a microphone: CLI replacements always reference an existing audio file.
enum VoiceReplacementCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let clipURL = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(clipURL) else {
            throw CLIError.usage("Voice replacement requires a video.")
        }

        var decision = state.decision(file)
        let dryRun = command["dry-run"] != nil

        switch command.command.id {
        case "audio replace list":
            let replacements = decision.audio?.voiceReplacements ?? []
            let missing = VoiceReplacementMixer.missingFiles(in: replacements)
            return ([
                "file": file,
                "replacements": try json(replacements),
                "missing": missing.map(\.sourcePath),
            ], nil)

        case "audio replace set":
            guard let rawStart = command["start"] else {
                throw CLIError.usage("Specify --start SECONDS for the passage to replace.")
            }
            guard let rawEnd = command["end"] else {
                throw CLIError.usage("Specify --end SECONDS for the passage to replace.")
            }
            guard let rawSource = command["source"], !rawSource.isEmpty else {
                throw CLIError.usage("Specify --source PATH for the replacement audio file.")
            }
            let start = try command.number(rawStart, in: 0...86_400, label: "start")
            let end = try command.number(rawEnd, in: 0...86_400, label: "end")
            guard end - start >= VoiceReplacement.minimumDurationSeconds else {
                throw CLIError.usage("The replacement range must be at least \(VoiceReplacement.minimumDurationSeconds) seconds long.")
            }
            let sourceStart = try command["source-start"].map {
                try command.number($0, in: 0...86_400, label: "source-start")
            } ?? 0
            let gainDB = try command["gain"].map {
                try command.number($0, in: VoiceReplacement.gainRange, label: "gain")
            } ?? 0

            // Resolve virtual copy URL to the underlying media file on disk.
            let clipAsset = AVURLAsset(
                url: clipURL.mediaFile,
                options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]
            )
            let clipAudioTracks = try await clipAsset.loadTracks(withMediaType: .audio)
            guard !clipAudioTracks.isEmpty else {
                throw CLIError.failed("E_AUDIO", "This clip has no audio track to replace.")
            }
            let rawClipDuration = try await clipAsset.load(.duration)
            let clipDuration: Double
            if let timeline = decision.timeline {
                let segments = timeline.segments(sourceDuration: rawClipDuration)
                clipDuration = segments.last?.end ?? rawClipDuration.seconds
            } else {
                clipDuration = rawClipDuration.seconds
            }
            guard clipDuration.isFinite, clipDuration > 0 else {
                throw CLIError.failed("E_AUDIO", "Could not read this clip’s duration.")
            }
            guard start < clipDuration, end <= clipDuration + 0.05 else {
                throw CLIError.usage("The replacement range must fall inside the clip’s edited duration (\(VoiceReplacement.Fit.formatSeconds(clipDuration))).")
            }
            let clampedEnd = min(end, clipDuration)
            guard clampedEnd - start >= VoiceReplacement.minimumDurationSeconds else {
                throw CLIError.usage("The replacement range must be at least \(VoiceReplacement.minimumDurationSeconds) seconds long.")
            }

            let sourceURL = resolvePath(rawSource)
            let sourceDuration: Double
            do {
                sourceDuration = try await VoiceReplacementMixer.probeAudioDuration(of: sourceURL)
            } catch {
                throw CLIError.failed("E_AUDIO", error.localizedDescription)
            }
            guard sourceStart < sourceDuration else {
                throw CLIError.usage("source-start must be shorter than the replacement audio file (\(VoiceReplacement.Fit.formatSeconds(sourceDuration))).")
            }

            let normalizedSource = LibraryPathKey.normalizedFilePath(sourceURL.path)
            let replacement = VoiceReplacement(
                start: start,
                end: clampedEnd,
                sourcePath: normalizedSource,
                sourceStart: sourceStart,
                gainDB: gainDB
            )
            let fit = replacement.fit(takeDuration: sourceDuration)

            var audio = decision.audio ?? AudioEdits()
            audio.setVoiceReplacement(replacement)

            var result: [String: Any] = [
                "file": file,
                "dryRun": dryRun,
                "replacement": try json(replacement),
                "replacements": try json(audio.voiceReplacements),
                "sourceDuration": sourceDuration,
                "rangeDuration": replacement.duration,
                "differenceSeconds": fit.differenceSeconds,
            ]
            if let notice = fit.notice {
                result["notice"] = notice
            }

            guard !dryRun else { return (result, nil) }
            decision.audio = audio.isNeutral ? nil : audio
            var next = state
            next.decisions[file] = decision
            return (result, next)

        case "audio replace remove":
            var audio = decision.audio ?? AudioEdits()
            let before = audio.voiceReplacements
            let removeAll = command["all"] != nil
            let rawStart = command["start"]
            let rawEnd = command["end"]

            if let rawID = command.arguments.first {
                guard let id = UUID(uuidString: rawID) else {
                    throw CLIError.usage("Provide a valid replacement ID.")
                }
                guard audio.removeVoiceReplacement(id: id) else {
                    throw CLIError.failed("E_AUDIO", "No voice replacement matched ID \(rawID).")
                }
            } else if removeAll {
                audio.clearVoiceReplacements()
            } else if rawStart != nil || rawEnd != nil {
                let start = try rawStart.map { try command.number($0, in: 0...86_400, label: "start") } ?? 0
                let end = try rawEnd.map { try command.number($0, in: 0...86_400, label: "end") } ?? Double.greatestFiniteMagnitude
                guard end > start else {
                    throw CLIError.usage("--end must be greater than --start.")
                }
                _ = audio.removeVoiceReplacements(overlapping: start, end: end)
            } else {
                throw CLIError.usage("Specify a replacement ID, --start/--end range, or --all.")
            }

            let removedCount = before.count - audio.voiceReplacements.count
            let result: [String: Any] = [
                "file": file,
                "dryRun": dryRun,
                "removed": removedCount,
                "replacements": try json(audio.voiceReplacements),
            ]
            guard !dryRun, audio.voiceReplacements != before else { return (result, nil) }
            decision.audio = audio.isNeutral ? nil : audio
            var next = state
            next.decisions[file] = decision
            return (result, next)

        default:
            throw CLIError.usage("Choose audio replace list, set, or remove.")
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
