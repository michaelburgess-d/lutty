import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import LuttyProject

/// Implements `audio replace list`, `audio replace set`, and `audio replace remove`.
/// Never accesses a microphone: CLI replacements always reference an existing audio file.
enum VoiceReplacementCommands {
    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"]), clipURL = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(clipURL) else { throw CLIError.usage("Voice replacement requires a video.") }
        var decision = state.decision(file)
        let dryRun = command["dry-run"] != nil

        switch command.command.id {
        case "audio replace list":
            let reps = decision.audio?.voiceReplacements ?? []
            return (["file": file, "replacements": try json(reps), "missing": VoiceReplacementMixer.missingFiles(in: reps).map(\.sourcePath)], nil)

        case "audio replace set":
            let parsed = try PassageReplacementCLI.parseSetArgs(command, minDuration: VoiceReplacement.minimumDurationSeconds, sourceNoun: "audio file")
            let gainDB = try command["gain"].map { try command.number($0, in: VoiceReplacement.gainRange, label: "gain") } ?? 0
            let clipAsset = AVURLAsset(url: clipURL.mediaFile, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard !(try await clipAsset.loadTracks(withMediaType: .audio)).isEmpty else {
                throw CLIError.failed("E_AUDIO", "This clip has no audio track to replace.")
            }
            let rawClipDuration = try await clipAsset.load(.duration)
            let clipDuration = decision.timeline.flatMap { $0.segments(sourceDuration: rawClipDuration).last?.end } ?? rawClipDuration.seconds
            guard clipDuration.isFinite, clipDuration > 0 else {
                throw CLIError.failed("E_AUDIO", "Could not read this clip’s duration.")
            }
            try PassageReplacementCLI.validateRange(start: parsed.start, end: parsed.end, clipDuration: clipDuration,
                                                    minDuration: VoiceReplacement.minimumDurationSeconds, format: VoiceReplacement.Fit.formatSeconds)
            let sourceDuration: Double
            do { sourceDuration = try await VoiceReplacementMixer.probeAudioDuration(of: parsed.sourceURL) }
            catch { throw CLIError.failed("E_AUDIO", error.localizedDescription) }
            guard parsed.sourceStart < sourceDuration else {
                throw CLIError.usage("source-start must be shorter than the replacement audio file (\(VoiceReplacement.Fit.formatSeconds(sourceDuration))).")
            }
            let rep = VoiceReplacement(start: parsed.start, end: min(parsed.end, clipDuration),
                                       sourcePath: LibraryPathKey.normalizedFilePath(parsed.sourceURL.path),
                                       sourceStart: parsed.sourceStart, gainDB: gainDB)
            let fit = rep.fit(takeDuration: sourceDuration)
            var audio = decision.audio ?? AudioEdits(); audio.setVoiceReplacement(rep)
            var result: [String: Any] = [
                "file": file, "dryRun": dryRun, "replacement": try json(rep), "replacements": try json(audio.voiceReplacements),
                "sourceDuration": sourceDuration, "rangeDuration": rep.duration, "differenceSeconds": fit.differenceSeconds,
            ]
            if let notice = fit.notice { result["notice"] = notice }
            guard !dryRun else { return (result, nil) }
            decision.audio = audio.isNeutral ? nil : audio
            var next = state; next.decisions[file] = decision
            return (result, next)

        case "audio replace remove":
            var audio = decision.audio ?? AudioEdits()
            let (result, changed) = try PassageReplacementCLI.removeResult(
                command, file: file, dryRun: dryRun, before: audio.voiceReplacements, errorCode: "E_AUDIO", noun: "voice",
                removeID: { audio.removeVoiceReplacement(id: $0) }, clearAll: { audio.clearVoiceReplacements() },
                removeOverlap: { _ = audio.removeVoiceReplacements(overlapping: $0, end: $1) }, current: { audio.voiceReplacements }
            )
            guard changed else { return (result, nil) }
            decision.audio = audio.isNeutral ? nil : audio
            var next = state; next.decisions[file] = decision
            return (result, next)

        default: throw CLIError.usage("Choose audio replace list, set, or remove.")
        }
    }
}
