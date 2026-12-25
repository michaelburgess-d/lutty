import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyWorkflow

enum AudioMatchCommands {
    private enum TrackSpec {
        case automatic
        case uniform(CMPersistentTrackID)
        case perClip([String: CMPersistentTrackID])

        init(raw: String?) throws {
            guard let raw else {
                self = .automatic
                return
            }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw CLIError.usage("--track must be a positive integer track ID or a JSON object mapping clip paths/names to positive integer track IDs.")
            }
            if trimmed.hasPrefix("{") {
                let parsed: Any
                do {
                    parsed = try JSONSerialization.jsonObject(with: Data(trimmed.utf8))
                } catch {
                    throw CLIError.usage("--track JSON map is invalid: \(error.localizedDescription)")
                }
                guard let map = parsed as? [String: Any] else {
                    throw CLIError.usage("--track JSON value must be an object mapping clip paths/names to positive integer track IDs.")
                }
                var entries: [String: CMPersistentTrackID] = [:]
                entries.reserveCapacity(map.count)
                for (key, value) in map {
                    guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw CLIError.usage("--track JSON map keys must be non-empty clip paths or names.")
                    }
                    entries[key] = try Self.parseTrackID(value)
                }
                self = .perClip(entries)
                return
            }
            guard let id = CMPersistentTrackID(trimmed), id > 0 else {
                throw CLIError.usage("--track must be a positive integer track ID or a JSON object mapping clip paths/names to positive integer track IDs.")
            }
            self = .uniform(id)
        }

        func trackID(for url: URL) throws -> CMPersistentTrackID? {
            switch self {
            case .automatic:
                return nil
            case .uniform(let id):
                return id
            case .perClip(let entries):
                let standardized = url.standardizedFileURL.path
                let rawPath = url.path
                let basename = url.lastPathComponent
                var matched: Set<CMPersistentTrackID> = []
                for (key, id) in entries {
                    if key == standardized
                        || key == rawPath
                        || key == basename
                        || WorkspaceState.path(key) == standardized {
                        matched.insert(id)
                    }
                }
                if matched.count > 1 {
                    throw CLIError.usage("Conflicting --track entries for \(basename).")
                }
                return matched.first
            }
        }

        private static func parseTrackID(_ value: Any) throws -> CMPersistentTrackID {
            guard !(value is Bool),
                  let number = value as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else {
                throw CLIError.usage("Track IDs in --track must be positive integers.")
            }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite,
                  doubleValue > 0,
                  doubleValue.rounded(.towardZero) == doubleValue,
                  doubleValue <= Double(CMPersistentTrackID.max),
                  let trackID = CMPersistentTrackID(exactly: number.int64Value),
                  trackID > 0 else {
                throw CLIError.usage("Track IDs in --track must be positive integers.")
            }
            return trackID
        }
    }

    static func run(_ command: Invocation, state: WorkspaceState) async throws -> (Any, WorkspaceState?) {
        guard command["file"] == nil || command["scope"] == nil else {
            throw CLIError.usage("Choose either --file or --scope.")
        }
        let trackSpec = try TrackSpec(raw: command["track"])
        let useCache = command["no-cache"] == nil

        switch command.command.id {
        case "audio profile":
            return try await runProfile(command, state: state, trackSpec: trackSpec, useCache: useCache)
        case "audio match":
            return try await runMatch(command, state: state, trackSpec: trackSpec, useCache: useCache)
        default:
            throw CLIError.usage(command.command.usage)
        }
    }

    private static func runProfile(
        _ command: Invocation,
        state: WorkspaceState,
        trackSpec: TrackSpec,
        useCache: Bool
    ) async throws -> (Any, WorkspaceState?) {
        let targets = try resolveTargets(command, state: state)
        var items: [[String: Any]] = []
        items.reserveCapacity(targets.count)
        for target in targets {
            try Task.checkCancellation()
            let decision = state.decision(target.workspaceFile)
            let preferredTrackID = try trackSpec.trackID(for: target.url)
            let result = try await profileClip(
                url: target.url,
                timeline: decision.timeline ?? TimelineEdits(),
                voiceReplacements: decision.audio?.measuredVoiceReplacements ?? [],
                preferredTrackID: preferredTrackID,
                useCache: useCache
            )
            items.append([
                "file": result.url.path,
                "track": try result.selectedTrack.map(json) ?? NSNull(),
                "availableTracks": try json(result.availableTracks),
                "cacheHit": result.cacheHit,
                "snapshotToken": result.snapshotToken,
                "profile": try json(result.profile),
            ])
        }
        return (["items": items], nil)
    }

    private static func runMatch(
        _ command: Invocation,
        state: WorkspaceState,
        trackSpec: TrackSpec,
        useCache: Bool
    ) async throws -> (Any, WorkspaceState?) {
        let modeName = try command.choice(
            command["mode"] ?? AudioMatch.Mode.tone.rawValue,
            from: AudioMatch.Mode.allCases.map(\.rawValue),
            label: "mode"
        )
        guard let mode = AudioMatch.Mode(rawValue: modeName) else {
            throw CLIError.usage("mode must be one of off, levels, tone.")
        }
        let speechTarget = try command["speech-target"].map {
            try command.number($0, in: AudioMatch.speechTargetRange, label: "speech target")
        } ?? AudioMatch.defaultSpeechTargetLUFS
        let ambienceOffset = try command["ambience-offset"].map {
            try command.number($0, in: AudioMatch.ambienceOffsetRange, label: "ambience offset")
        } ?? AudioMatch.defaultAmbienceOffsetDB
        let maxBoost = try command["max-boost"].map {
            try command.number($0, in: AudioMatch.maxBoostRange, label: "max boost")
        } ?? AudioMatch.defaultMaxBoostDB

        let keepReferenceFlag = command["keep-reference"] != nil
        if keepReferenceFlag, command["reference"] == nil {
            throw CLIError.usage("--keep-reference requires --reference.")
        }
        let dryRun = command["dry-run"] != nil

        let targets = try resolveTargets(command, state: state)
        var orderedScope = targets.map(\.url)
        var workspaceFileByURL: [URL: String] = [:]
        workspaceFileByURL.reserveCapacity(state.files.count)
        for file in state.files {
            workspaceFileByURL[URL(fileURLWithPath: file).standardizedFileURL] = file
        }
        for target in targets {
            workspaceFileByURL[target.url] = target.workspaceFile
        }

        let referenceURL: URL?
        let keepReferenceUnchanged: Bool
        if let rawReference = command["reference"] {
            let refURL = URL(fileURLWithPath: WorkspaceState.mediaPath(rawReference)).standardizedFileURL
            let sourceFile = refURL.mediaFile
            let isRegular = (try? sourceFile.resolvingSymlinksInPath()
                .resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            guard isRegular, FileManager.default.isReadableFile(atPath: sourceFile.path) else {
                throw CLIError.failed("E_MEDIA", "Reference clip is unavailable: \(refURL.itemName).")
            }
            guard GradeEngine.isVideo(refURL) else {
                throw CLIError.usage("Audio Match reference must be a video asset.")
            }
            referenceURL = refURL
            if orderedScope.contains(refURL) {
                keepReferenceUnchanged = keepReferenceFlag
            } else {
                orderedScope.append(refURL)
                keepReferenceUnchanged = true
            }
        } else {
            referenceURL = nil
            keepReferenceUnchanged = false
        }

        var audioEdits: [URL: AudioEdits] = [:]
        var timelines: [URL: TimelineEdits] = [:]
        var profiles: [URL: AudioMatchProfile] = [:]
        var identities: [URL: BatchAudioMatch.ClipIdentity] = [:]
        var profileResults: [URL: AudioMatchProfiler.Result] = [:]
        audioEdits.reserveCapacity(orderedScope.count)
        timelines.reserveCapacity(orderedScope.count)
        profiles.reserveCapacity(orderedScope.count)
        identities.reserveCapacity(orderedScope.count)
        profileResults.reserveCapacity(orderedScope.count)

        for url in orderedScope {
            try Task.checkCancellation()
            let audio: AudioEdits
            let timeline: TimelineEdits
            if let workspaceFile = workspaceFileByURL[url] {
                let decision = state.decision(workspaceFile)
                audio = decision.audio ?? AudioEdits()
                timeline = decision.timeline ?? TimelineEdits()
            } else {
                audio = AudioEdits()
                timeline = TimelineEdits()
            }
            let preferredTrackID = try trackSpec.trackID(for: url)
            let result = try await profileClip(
                url: url,
                timeline: timeline,
                voiceReplacements: audio.measuredVoiceReplacements,
                preferredTrackID: preferredTrackID,
                useCache: useCache
            )
            audioEdits[url] = audio
            timelines[url] = timeline
            profiles[url] = result.profile
            identities[url] = result.clipIdentity(timeline: timeline)
            profileResults[url] = result
        }

        let options = BatchAudioMatch.Options(
            mode: mode,
            reference: referenceURL.map(BatchAudioMatch.Reference.clip) ?? .setMedian,
            speechTargetLUFS: speechTarget,
            ambienceOffsetDB: ambienceOffset,
            maxBoostDB: maxBoost,
            keepReferenceUnchanged: keepReferenceUnchanged
        )

        let captured = BatchAudioMatch.CapturedInput(
            orderedScope: orderedScope,
            audioEdits: audioEdits,
            profiles: profiles,
            identities: identities
        )

        let preview: BatchAudioMatch.Preview
        switch BatchAudioMatch.preview(captured, options: options) {
        case .ready(let ready):
            preview = ready
        case .unavailable(let failure):
            throw CLIError.failed("E_AUDIO_MATCH", failure.localizedDescription)
        }

        let summary = try formatMatchSummary(preview: preview, profileResults: profileResults, dryRun: dryRun)
        if dryRun {
            return (summary, nil)
        }

        var freshIdentities: [URL: BatchAudioMatch.ClipIdentity] = [:]
        freshIdentities.reserveCapacity(orderedScope.count)
        for url in orderedScope {
            freshIdentities[url] = BatchAudioMatch.ClipIdentity(
                sourceRevision: UnifyFileFingerprint.resolved(url),
                timeline: timelines[url] ?? TimelineEdits(),
                snapshotToken: profileResults[url]?.snapshotToken
            )
        }

        let current = BatchAudioMatch.CurrentState(
            orderedScope: orderedScope,
            audioEdits: audioEdits,
            identities: freshIdentities
        )

        let transaction: BatchAudioMatch.Transaction
        switch BatchAudioMatch.prepareTransaction(from: preview, current: current) {
        case .ready(let ready):
            transaction = ready
        case .unavailable(let failure):
            throw CLIError.failed("E_AUDIO_MATCH", failure.localizedDescription)
        }

        switch transaction.apply(to: audioEdits) {
        case .ready:
            break
        case .unavailable(let failure):
            throw CLIError.failed("E_AUDIO_MATCH", failure.localizedDescription)
        }

        guard transaction.hasChanges else {
            return (summary, nil)
        }

        var next = state
        for entry in transaction.entries where entry.hasAudioEditsChange {
            guard let workspaceFile = workspaceFileByURL[entry.clip] else { continue }
            var decision = next.decision(workspaceFile)
            decision.audio = entry.after
            next.decisions[workspaceFile] = decision
        }
        return (summary, next)
    }

    private struct ResolvedTarget {
        let workspaceFile: String
        let url: URL
    }

    private static func resolveTargets(_ command: Invocation, state: WorkspaceState) throws -> [ResolvedTarget] {
        let files = try command["file"].map { [try state.item($0)] } ?? state.scope(command["scope"] ?? "current")
        guard !files.isEmpty else {
            throw CLIError.failed("E_AUDIO_MATCH", BatchAudioMatch.Failure.emptyScope.localizedDescription)
        }
        var targets: [ResolvedTarget] = []
        targets.reserveCapacity(files.count)
        for file in files {
            let url = URL(fileURLWithPath: file).standardizedFileURL
            guard GradeEngine.isVideo(url) else {
                throw CLIError.usage("Audio Match requires video assets.")
            }
            targets.append(ResolvedTarget(workspaceFile: file, url: url))
        }
        return targets
    }

    private static func profileClip(
        url: URL,
        timeline: TimelineEdits,
        voiceReplacements: [VoiceReplacement],
        preferredTrackID: CMPersistentTrackID?,
        useCache: Bool
    ) async throws -> AudioMatchProfiler.Result {
        do {
            return try await AudioMatchProfiler.profile(
                url: url,
                timeline: timeline,
                voiceReplacements: voiceReplacements,
                preferredTrackID: preferredTrackID,
                useCache: useCache
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as AudioTrackSelection.SelectionError {
            switch error {
            case .ambiguous(let clipURL, let candidates):
                let detail = candidates.map { info in
                    let state = info.isEnabled ? "enabled" : "disabled"
                    return "track \(info.trackID) (\(info.channelCount)ch, \(info.formatFourCC), \(state))"
                }.joined(separator: ", ")
                throw CLIError.failed(
                    "E_AMBIGUOUS_AUDIO_TRACK",
                    "Multiple candidate audio tracks in \(clipURL.itemName): \(detail). Specify a preferred track ID with --track."
                )
            case .invalidPreferredTrack:
                throw CLIError.usage(error.localizedDescription)
            }
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.failed("E_MEDIA", "\(url.itemName): \(error.localizedDescription)")
        }
    }

    private static func formatMatchSummary(
        preview: BatchAudioMatch.Preview,
        profileResults: [URL: AudioMatchProfiler.Result],
        dryRun: Bool
    ) throws -> [String: Any] {
        let items: [[String: Any]] = try preview.rows.map { row in
            [
                "file": row.clip.path,
                "clipClass": row.clipClass.rawValue,
                "disposition": row.disposition.rawValue,
                "isReference": row.isReference,
                "changed": row.hasAudioEditsChange,
                "track": try profileResults[row.clip]?.selectedTrack.map(json) ?? NSNull(),
                "cacheHit": profileResults[row.clip]?.cacheHit ?? false,
                "adjustment": try json(row.adjustment),
                "before": try json(row.before),
                "after": try json(row.after),
            ]
        }
        return [
            "dryRun": dryRun,
            "options": [
                "mode": preview.options.mode.rawValue,
                "speechTargetLUFS": preview.options.speechTargetLUFS,
                "ambienceOffsetDB": preview.options.ambienceOffsetDB,
                "maxBoostDB": preview.options.maxBoostDB,
                "keepReferenceUnchanged": preview.options.keepReferenceUnchanged,
            ] as [String: Any],
            "reference": preview.resolvedReferenceClip?.path ?? NSNull(),
            "keepReferenceUnchanged": preview.options.keepReferenceUnchanged,
            "matchedCount": preview.matchedCount,
            "changedCount": preview.changedCount,
            "skippedSilentCount": preview.skippedSilentCount,
            "skippedOffCount": preview.skippedOffCount,
            "referenceUnchangedCount": preview.referenceUnchangedCount,
            "items": items,
        ]
    }
}
