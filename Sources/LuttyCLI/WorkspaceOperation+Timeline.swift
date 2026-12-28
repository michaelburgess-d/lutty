import AVFoundation
import CoreMedia
import Foundation
import ImageIO
import LuttyCore
import LuttyTimeline
import LuttyWorkflow
import LuttyComposite

extension WorkspaceOperation {
    mutating func editAudio() async throws -> (Any, WorkspaceState?) {
        if id == "audio set" || id == "audio preset" {
            let files = try state.scope(command["scope"] ?? "current")
            guard files.allSatisfy({ GradeEngine.isVideo(URL(fileURLWithPath: $0)) }) else {
                throw CLIError.usage("Audio settings require video assets.")
            }
            let update: (AudioEdits) throws -> AudioEdits
            if id == "audio preset", ["clearer-speech", "clearerspeech"].contains(args[0].lowercased()) {
                guard command["channel"] == nil else {
                    throw CLIError.usage("clearer-speech sets the whole clip, so it takes no --channel.")
                }
                update = { audio in
                    var edited = audio
                    edited.applyClearerSpeech()
                    return edited
                }
            } else if id == "audio preset" {
                guard let preset = AudioEQPreset.parse(args[0]) else {
                    throw CLIError.usage("Choose an EQ preset from audio presets.")
                }
                guard let channel = AudioEdits.EQChannel(rawValue: command["channel"] ?? "both") else {
                    throw CLIError.usage("Use both, left, or right for audio channels.")
                }
                update = { audio in
                    var edited = audio
                    preset.apply(to: &edited, channel: channel)
                    return edited
                }
            } else {
                guard let updates = try? JSONSerialization.jsonObject(with: Data(args[0].utf8), options: [.fragmentsAllowed]) else {
                    throw CLIError.usage("Provide an audio settings JSON object or null to reset.")
                }
                update = { try EditRecipe.updatingAudio($0, with: updates) }
            }
            var applied: [String: AudioEdits] = [:]
            for file in files {
                var decision = state.decision(file)
                let edits = try update(decision.audio ?? AudioEdits())
                decision.audio = edits
                state.decisions[file] = decision
                applied[file] = edits
            }
            return (["files": files, "audio": try json(applied)], state)
        }
        let file = try state.item(command["file"])
        let source = URL(fileURLWithPath: file)
        guard GradeEngine.isVideo(source) else { throw CLIError.usage("Choose a video.") }
        let decision = state.decision(file)
        if id == "audio show" { return (try json(decision.audio ?? AudioEdits()), nil) }
        let bins = try command.integer(command["bins"] ?? "256", in: 1...2_048, label: "waveform bins")
        let waveform = try await AudioEditing.waveform(from: source, timeline: decision.timeline ?? TimelineEdits(), bins: bins)
        return (["channelCount": waveform?.channelCount ?? 0, "left": waveform?.left ?? [],
                 "right": waveform?.right ?? []], nil)
    }

    func inspectTimeline() async throws -> (Any, WorkspaceState?) {
        let file = try state.item(command["file"])
        let url = URL(fileURLWithPath: file)
        let isVideo = GradeEngine.isVideo(url)
        let decision = state.decision(file)
        let grade = try decision.grade(library: state.styleURLs)
        let playheadTime = (file == state.current) ? state.transport.time : 0

        let snapshot: NLETimelineSnapshot
        if isVideo {
            guard FileManager.default.fileExists(atPath: VirtualCopyKey.sourcePath(of: file)) else {
                throw CLIError.failed("E_MEDIA", "The media file could not be read.")
            }
            let frames: VideoFrameTimeline
            do {
                frames = try await VideoFrameTimeline.load(from: url)
            } catch {
                throw CLIError.failed("E_MEDIA", "The media file could not be read.")
            }
            let sourceTime = await frames.durationTime
            let sourceDuration = sourceTime.seconds
            let rawFPS = await frames.fps
            let fps = grade.timeline.conformedFrameRate?.value ?? rawFPS
            let resolvedSegments: [TimelineSegment]
            if grade.timeline.hasRetimeEdits {
                resolvedSegments = try await frames.retimedSegments(for: grade.timeline)
            } else if let snapped = try? await frames.snappedSegments(for: grade.timeline), !snapped.isEmpty {
                resolvedSegments = snapped
            } else {
                resolvedSegments = grade.timeline.segments(sourceDuration: sourceTime)
            }
            let totalEditedDuration = resolvedSegments.last?.end ?? sourceDuration
            let moments = state.moments(for: file).moments
            let waveform = try? await AudioEditing.waveform(from: url, timeline: grade.timeline, bins: 64)
            let channelCount = waveform?.channelCount ?? 0
            let timeMap = grade.timeline.timeMap(sourceDuration: sourceTime)
            let focusKeyframes: [NLEFocusKeyframeInput] = (grade.picture.depth?.blur.keyframes ?? [])
                .sorted(by: { $0.sourceTime < $1.sourceTime })
                .flatMap { keyframe -> [NLEFocusKeyframeInput] in
                    guard keyframe.sourceTime.isFinite else { return [] }
                    let cm = CMTime(seconds: max(0, keyframe.sourceTime), preferredTimescale: 600_000)
                    return timeMap.editedTimes(forSourceTime: cm).compactMap { ed in
                        guard ed.isNumeric else { return nil }
                        let s = ed.seconds
                        guard s.isFinite, s >= 0, s <= totalEditedDuration + 1e-6 else { return nil }
                        return NLEFocusKeyframeInput(
                            sourceTime: keyframe.sourceTime,
                            editedTime: min(totalEditedDuration, s),
                            focusDepth: keyframe.focusDepth
                        )
                    }
                }
            snapshot = SingleClipNLEAdapter.project(
                SingleClipNLEInput(
                    sourceURL: url,
                    isVideo: true,
                    grade: grade,
                    sourceDuration: sourceDuration,
                    frameRate: fps,
                    playheadTime: playheadTime,
                    segments: resolvedSegments,
                    moments: moments,
                    audioWaveform: waveform,
                    audioChannelCount: channelCount,
                    depthFocusKeyframes: focusKeyframes
                )
            )
        } else {
            guard FileManager.default.fileExists(atPath: VirtualCopyKey.sourcePath(of: file)),
                  let imageSource = CGImageSourceCreateWithURL(url.mediaFile as CFURL, nil),
                  CGImageSourceGetCount(imageSource) > 0 else {
                throw CLIError.failed("E_MEDIA", "The media file could not be read.")
            }
            snapshot = SingleClipNLEAdapter.project(
                SingleClipNLEInput(
                    sourceURL: url,
                    isVideo: false,
                    grade: grade,
                    sourceDuration: 0,
                    frameRate: 30,
                    playheadTime: 0
                )
            )
        }

        let payload = TimelineInspectPayload(snapshot: snapshot)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(payload)
        let object = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return (object, nil)
    }

    mutating func editTimeline() async throws -> (Any, WorkspaceState?) {
        let video = try state.video()
        var decision = state.decision(video.path)
        var timeline = decision.timeline ?? TimelineEdits()
        let previous = timeline
        if id == "timeline covers" {
            if let raw = args.first {
                do {
                    timeline.covers = try JSONDecoder().decode([VideoCover].self, from: Data(raw.utf8))
                    try VideoCover.validate(timeline.covers)
                } catch {
                    throw CLIError.usage("Expected an array of covers with id, start, end, style (solid or blur), enabled and points (seconds, x, y, width, height in original top-left fractions).")
                }
            }
            var response: [String: Any] = ["file": video.path]
            if let target = command["track"] {
                guard let index = timeline.covers.firstIndex(where: { $0.id == target }) else {
                    throw CLIError.usage("Unknown cover ID.")
                }
                let cover = timeline.covers[index].editable
                let start = try command["from"].map { try command.number($0, in: cover.start...cover.end, label: "from") }
                let source = URL(fileURLWithPath: VirtualCopyKey.sourcePath(of: video.path))
                let result = try await cover.tracked(url: source, from: start ?? cover.start)
                timeline.covers[index] = VideoCover(result.cover)
                try VideoCover.validate(timeline.covers)
                response["reviewFrom"] = result.reviewFrom
            } else if command["from"] != nil {
                throw CLIError.usage("--from requires --track ID.")
            }
            response["covers"] = try json(timeline.covers)
            guard timeline != previous else { return (response, nil) }
            decision.timeline = timeline
            state.decisions[video.path] = decision
            return (response, state)
        }
        let frames = try await VideoFrameTimeline.load(from: video)
        let sourceTime = await frames.durationTime
        let sourceDuration = sourceTime.seconds
        let sourceFPS = await frames.fps
        let before = if timeline.hasRetimeEdits {
            try await frames.retimedSegments(for: timeline)
        } else {
            timeline.segments(sourceDuration: sourceTime)
        }
        let previousDuration = before.last?.end ?? 0
        var newSection: UUID?
        var freeze: UUID?
        var trimOutcome: SingleClipTimelineOperations.TrimOutcome?
        var survivingID: UUID?
        var keptGainDB: Double?
        var keptVolumeMessage: String?
        var closedGapID: UUID?
        var transitionSectionID: UUID?
        var dialogueLevelResult: DialogueLevelling.Result?
        var dialogueLevelDryRun = false
        switch id {
        case "timeline split":
            let time = try command.number(args[0], in: 0...previousDuration, label: "time")
            guard let split = try await timeline.split(at: time, using: frames) else {
                throw CLIError.usage("Split inside a playable shot.")
            }
            newSection = split.id
        case "timeline speed":
            let section = UUID(uuidString: args[0])
                ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
            let audioMode = try Self.parsePitchMode(command["pitch"])
            let slowMotion = try Self.parseSlowMotionMethod(command["method"])
            guard let section, let rate = Self.timelineRate(args[1]),
                  timeline.setSpeed(
                    segmentID: section,
                    rate: rate,
                    audioMode: audioMode,
                    slowMotionMethod: slowMotion,
                    sourceDuration: sourceTime
                  ) else {
                throw CLIError.usage("Choose a clip ID or index and a decimal or fraction rate from 0.1× to 16×.")
            }
        case "timeline volume":
            let gainDB = try command.number(args[1], in: TimelineEdits.shotVolumeRange, label: "volume")
            if args[0].lowercased() == "all" {
                guard timeline.setAllShotVolumes(gainDB: gainDB, sourceDuration: sourceTime) else {
                    throw CLIError.usage("No audible shots to change. Choose Keep Pitch or Change Pitch on a shot to change its volume.")
                }
            } else {
                let targetSegment: TimelineSegment?
                if let uuid = UUID(uuidString: args[0]) {
                    targetSegment = before.first(where: { $0.id == uuid })
                } else if let idx = Int(args[0]), before.indices.contains(idx) {
                    targetSegment = before[idx]
                } else {
                    targetSegment = nil
                }
                guard let targetSegment else {
                    throw CLIError.usage("Choose a clip ID, index, or all from timeline list.")
                }
                guard targetSegment.kind == .clip else {
                    throw CLIError.usage("Volume can only be set on clip shots, not freeze frames or gaps.")
                }
                guard targetSegment.audioMode != .mute else {
                    throw CLIError.usage("This shot is Silent. Choose Keep Pitch or Change Pitch to change its volume.")
                }
                guard timeline.setShotVolume(segmentID: targetSegment.id, gainDB: gainDB, sourceDuration: sourceTime) else {
                    throw CLIError.usage("Choose a clip ID, index, or all and a volume from -24 to 12 dB.")
                }
            }
        case "timeline level-dialogue":
            let dryRun = command["dry-run"] != nil
            dialogueLevelDryRun = dryRun
            let levelling: DialogueLevelling.Result
            do {
                levelling = try await DialogueLevelling.analyze(
                    url: video, timeline: timeline, voiceReplacements: decision.audio?.measuredVoiceReplacements ?? [])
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
                        "Multiple candidate audio tracks in \(clipURL.itemName): \(detail)."
                    )
                case .invalidPreferredTrack:
                    throw CLIError.usage(error.localizedDescription)
                }
            } catch let error as CLIError {
                throw error
            } catch {
                throw CLIError.failed("E_MEDIA", "\(video.itemName): \(error.localizedDescription)")
            }
            dialogueLevelResult = levelling
            if !dryRun, levelling.hasChanges {
                levelling.apply(to: &timeline, sourceDuration: sourceTime)
            }
        case "timeline ramp":
            let section = UUID(uuidString: args[0])
                ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
            guard let section else {
                throw CLIError.usage("Choose a clip ID or index from timeline list.")
            }
            let audioMode = try Self.parsePitchMode(command["pitch"])
            let slowMotion = try Self.parseSlowMotionMethod(command["method"])
            let hasPoints = command["points"] != nil
            let hasPreset = command["preset"] != nil
            guard hasPoints != hasPreset else {
                throw CLIError.usage("Specify either --points JSON or --preset ease-in|ease-out|dip|off.")
            }
            let ramp: SpeedRamp?
            if let rawPreset = command["preset"] {
                switch rawPreset.lowercased() {
                case "ease-in": ramp = .easeIn()
                case "ease-out": ramp = .easeOut()
                case "dip": ramp = .pulseSlowMo()
                case "off": ramp = nil
                default: throw CLIError.usage("Choose --preset ease-in, ease-out, dip, or off.")
                }
            } else if let rawPoints = command["points"] {
                let points = try Self.parseRampPoints(rawPoints)
                guard let parsed = SpeedRamp(points: points) else {
                    throw CLIError.usage("Provide 2 to 6 ramp points starting at 0, ending at 1, with rates from 0.1 to 16.")
                }
                ramp = parsed
            } else {
                ramp = nil
            }
            guard timeline.setSpeedRamp(
                segmentID: section,
                ramp: ramp,
                audioMode: audioMode,
                slowMotionMethod: slowMotion,
                sourceDuration: sourceTime
            ) else {
                throw CLIError.usage("Could not apply a speed ramp to this shot.")
            }
        case "timeline conform":
            guard let rawFPS = command["fps"] else {
                throw CLIError.usage("Specify --fps off|23.976|24|25|29.97|30.")
            }
            guard let option = HighFPSConform.BatchOption(rawValue: rawFPS.lowercased()) else {
                throw CLIError.usage("Choose --fps off, 23.976, 24, 25, 29.97, or 30.")
            }
            let frameDuration = await frames.sourceFrameDuration
            if let target = option.frameRate,
               HighFPSConform.rate(from: sourceFPS, sourceFrameDuration: frameDuration, to: target) == nil {
                let supported = HighFPSConform.targets(forSourceFPS: sourceFPS, sourceFrameDuration: frameDuration)
                    .map(\.title)
                    .joined(separator: ", ")
                let hint = supported.isEmpty ? "" : " Supported targets for this clip: \(supported)."
                throw CLIError.usage("Cannot conform \(sourceFPS) fps clip to \(rawFPS) fps: the 1:1 speed ratio is outside the supported 0.1×–16× range.\(hint)")
            }
            guard timeline.conform(
                sourceFPS: sourceFPS,
                sourceFrameDuration: frameDuration,
                to: option.frameRate,
                sourceDuration: sourceTime
            ) else {
                throw CLIError.usage("Could not conform \(sourceFPS) fps clip to \(rawFPS) fps.")
            }
        case "timeline freeze":
            let time = try command.number(args[0], in: 0...previousDuration, label: "time")
            let seconds: Double
            if let rawDuration = command["duration"] {
                seconds = try command.number(rawDuration, in: 0.001...86_400, label: "hold duration")
            } else {
                seconds = SettingsStore.shared.double(for: "timeline.freezeFrame.defaultSeconds")
            }
            freeze = try await timeline.insertFreezeFrame(
                atEditedTime: TimelineEdits.roundedTime(time, scale: 1_000_000_000),
                duration: TimelineEdits.roundedTime(seconds), sourceDuration: sourceTime, using: frames
            )
            guard freeze != nil else { throw CLIError.usage("Choose a playable frame without an existing hold.") }
        case "timeline trim":
            let section = UUID(uuidString: args[0])
                ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
            guard let section else {
                throw CLIError.usage("Choose a clip or freeze ID or index from timeline list.")
            }
            guard let rawEdge = command["edge"] else {
                throw CLIError.usage("Specify --edge leading|trailing.")
            }
            let edgeName = try command.choice(
                rawEdge.lowercased(),
                from: NLETrimEdge.allCases.map(\.rawValue),
                label: "edge"
            )
            guard let edge = NLETrimEdge(rawValue: edgeName) else {
                throw CLIError.usage("Specify --edge leading|trailing.")
            }
            guard let rawDelta = command["delta"] else {
                throw CLIError.usage("Specify --delta SECONDS.")
            }
            let delta = try command.number(rawDelta, in: -86_400...86_400, label: "delta")
            let rippleDelete = command["keep-gap"] == nil
            guard let outcome = SingleClipTimelineOperations.trimEdge(
                in: timeline,
                segmentID: section,
                edge: edge,
                deltaSeconds: delta,
                sourceDuration: sourceTime,
                frameRate: sourceFPS,
                rippleDelete: rippleDelete
            ) else {
                throw CLIError.usage("Could not trim this shot with the requested edge and delta.")
            }
            timeline = outcome.timeline
            trimOutcome = outcome
        case "timeline remove-cut":
            let afterID: UUID
            let beforeID: UUID
            if args.count == 1 {
                if let parsed = SingleClipTimelineOperations.parseJoinID(args[0]) {
                    afterID = parsed.afterID
                    beforeID = parsed.beforeID
                } else {
                    let leftIndex: Int?
                    if let uuid = UUID(uuidString: args[0]) {
                        leftIndex = before.firstIndex(where: { $0.id == uuid })
                    } else if let idx = Int(args[0]), before.indices.contains(idx) {
                        leftIndex = idx
                    } else {
                        leftIndex = nil
                    }
                    guard let leftIndex, before.indices.contains(leftIndex + 1) else {
                        throw CLIError.usage("Provide a join ID (join:<left>:<right>) or a shot ID or index followed by a cut.")
                    }
                    afterID = before[leftIndex].id
                    beforeID = before[leftIndex + 1].id
                }
            } else {
                let left = UUID(uuidString: args[0])
                    ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
                let right = UUID(uuidString: args[1])
                    ?? Int(args[1]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
                guard let left, let right else {
                    throw CLIError.usage("Choose valid left and right shot IDs or indices from timeline list.")
                }
                afterID = left
                beforeID = right
            }
            let leftGain = timeline.shotVolume(segmentID: afterID)
                ?? before.first(where: { $0.id == afterID })?.gainDB ?? 0
            let rightGain = timeline.shotVolume(segmentID: beforeID)
                ?? before.first(where: { $0.id == beforeID })?.gainDB ?? 0
            guard let healed = SingleClipTimelineOperations.removeCut(
                in: timeline,
                afterSegmentID: afterID,
                beforeSegmentID: beforeID,
                sourceDuration: sourceTime
            ) else {
                throw CLIError.usage("This cut cannot be removed. Choose a contiguous cut between two clips without deleted footage.")
            }
            timeline = healed.timeline
            survivingID = healed.survivingSegmentID
            if leftGain != rightGain {
                keptGainDB = leftGain
                let leftTitle = before.first(where: { $0.id == afterID })
                    .map { SingleClipShotNaming.shortTitle(for: $0, in: before) } ?? "Shot"
                keptVolumeMessage = "Removed the cut. The shot uses \(leftTitle)'s volume, \(SingleClipShotNaming.formatVolume(leftGain))."
            }
        case "timeline close-gap":
            let section = UUID(uuidString: args[0])
                ?? Int(args[0]).flatMap { before.indices.contains($0) ? before[$0].id : nil }
            guard let section,
                  let closed = SingleClipTimelineOperations.closeGap(
                    in: timeline,
                    segmentID: section,
                    sourceDuration: sourceDuration
                  ) else {
                throw CLIError.usage("Choose a gap ID or index from timeline list.")
            }
            timeline = closed
            closedGapID = section
        case "timeline delete":
            guard let segment = UUID(uuidString: args[0]) else { throw CLIError.usage("Use the shot ID from timeline list.") }
            if !timeline.removeFreezeFrame(segmentID: segment) {
                timeline.rippleDelete = command["keep-gap"] == nil
                guard timeline.delete(segmentID: segment, sourceDuration: sourceDuration) else {
                    throw CLIError.usage("The shot cannot be deleted. Keep at least one playable shot.")
                }
            }
        case "timeline transition set":
            guard let incomingID = Self.resolveTransitionIncomingSectionID(
                args[0],
                timeline: timeline,
                segments: before
            ) else {
                throw CLIError.usage("Choose a valid cut join ID, incoming shot ID, or 0-based cut index from timeline list.")
            }
            guard let rawKind = command["kind"] else {
                throw CLIError.usage("Specify --kind dissolve|dip-black|dip-white|slide|wipe|whip-blur|zoom-cut|flash|film-burn.")
            }
            let kind = try Self.parseTransitionKind(rawKind)
            let existing = timeline.transition(forIncomingSectionID: incomingID)
            let duration: Double
            if let rawDuration = command["duration"] {
                duration = try command.number(rawDuration, in: TimelineTransition.durationRange, label: "duration")
            } else if let existing, existing.duration > 0 {
                duration = existing.duration
            } else {
                duration = TimelineTransition.defaultDuration
            }
            let direction: TransitionDirection
            if let rawDirection = command["direction"] {
                direction = try Self.parseTransitionDirection(rawDirection)
            } else {
                direction = existing?.direction ?? .left
            }
            let feather: Double
            if let rawFeather = command["feather"] {
                feather = try command.number(rawFeather, in: TimelineTransition.featherRange, label: "feather")
            } else {
                feather = existing?.feather ?? TimelineTransition.defaultFeather
            }
            let audioCrossfade: Double?
            if let rawAudioXfade = command["audio-crossfade"] {
                let lowered = rawAudioXfade.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if lowered == "auto" || lowered == "link" || lowered == "null" || lowered == "none" {
                    audioCrossfade = nil
                } else {
                    audioCrossfade = try command.number(rawAudioXfade, in: TimelineTransition.audioCrossfadeRange, label: "audio-crossfade")
                }
            } else {
                audioCrossfade = existing?.audioCrossfadeDuration
            }
            let audioSplit: Double
            if let rawAudioSplit = command["audio-split"] {
                audioSplit = try command.number(rawAudioSplit, in: TimelineTransition.audioSplitOffsetRange, label: "audio-split")
            } else {
                audioSplit = existing?.audioSplitOffset ?? 0.0
            }
            let transition = TimelineTransition(
                incomingSectionID: incomingID,
                kind: kind,
                duration: duration,
                direction: direction,
                feather: feather,
                audioCrossfadeDuration: audioCrossfade,
                audioSplitOffset: audioSplit
            )
            timeline.setTransition(transition)
            transitionSectionID = incomingID
        case "timeline transition clear":
            guard let incomingID = Self.resolveTransitionIncomingSectionID(
                args[0],
                timeline: timeline,
                segments: before,
                allowExistingOnly: true
            ) else {
                throw CLIError.usage("Choose a valid cut join ID, incoming shot ID, or 0-based cut index from timeline list.")
            }
            timeline.clearTransition(forIncomingSectionID: incomingID)
            transitionSectionID = incomingID
        case "timeline audio-split set":
            guard let incomingID = Self.resolveTransitionIncomingSectionID(
                args[0],
                timeline: timeline,
                segments: before
            ) else {
                throw CLIError.usage("Choose a valid cut join ID, incoming shot ID, or 0-based cut index from timeline list.")
            }
            let offset = try command.number(args[1], in: TimelineTransition.audioSplitOffsetRange, label: "audio split offset")
            timeline.setAudioSplitOffset(offset, forIncomingSectionID: incomingID)
            transitionSectionID = incomingID
        case "timeline reset": timeline.reset()
        default: break
        }
        let resolved = if timeline == previous {
            before
        } else if timeline.hasRetimeEdits {
            try await frames.retimedSegments(for: timeline)
        } else {
            timeline.segments(sourceDuration: sourceTime)
        }
        if let freeze, !resolved.contains(where: { $0.id == freeze }) {
            throw CLIError.usage("The hold could not be placed on an original video sample.")
        }
        let duration = resolved.last?.end ?? 0
        let segments: [[String: Any]] = resolved.map { segment in
            let kind = segment.isGap ? "gap" : segment.isFreeze ? "freeze" : "clip"
            let rate = segment.isGap || segment.isFreeze ? 0 : (segment.ramp?.averageRate ?? segment.rationalRate?.value ?? 1)
            let rampPayload: Any = segment.ramp.map { ramp in
                ramp.points.map { ["sourceFraction": $0.sourceFraction, "rate": $0.rate] }
            } ?? NSNull()
            return [
                "id": segment.id.uuidString,
                "kind": kind,
                "rate": rate,
                "start": segment.start,
                "end": segment.end,
                "sourceStart": segment.sourceStart,
                "sourceEnd": segment.sourceEnd,
                "isGap": segment.isGap,
                "audioMode": segment.audioMode.rawValue,
                "slowMotionMethod": segment.slowMotionMethod.rawValue,
                "isConformed": segment.isConformed,
                "gainDB": segment.gainDB,
                "ramp": rampPayload,
            ]
        }
        let resolvedTransitions = Dictionary(
            uniqueKeysWithValues: timeline.resolvedTransitions(segments: resolved, sourceDuration: sourceTime)
                .map { ($0.incomingSectionID, $0) }
        )
        let transitionsPayload: [[String: Any]] = timeline.transitions.map { transition in
            let span = resolvedTransitions[transition.incomingSectionID]
            return [
                "incomingSectionID": transition.incomingSectionID.uuidString,
                "kind": transition.kind.rawValue,
                "duration": transition.duration,
                "effectiveDuration": span?.effectiveDuration ?? transition.duration,
                "direction": transition.direction.rawValue,
                "feather": transition.feather,
                "audioCrossfadeDuration": transition.audioCrossfadeDuration ?? NSNull(),
                "effectiveAudioCrossfade": span?.effectiveAudioCrossfade ?? (transition.audioCrossfadeDuration ?? transition.duration),
                "audioSplitOffset": transition.audioSplitOffset,
                "effectiveAudioSplitOffset": span?.effectiveAudioSplitOffset ?? transition.audioSplitOffset,
                "wasClampedByHandles": span?.wasClampedByHandles ?? false,
            ]
        }
        var result: [String: Any] = [
            "duration": duration,
            "sourceDuration": sourceDuration,
            "sourceFps": sourceFPS,
            "conformedFps": timeline.conformedFrameRate?.value ?? NSNull(),
            "segments": segments,
            "transitions": transitionsPayload,
        ]
        if let newSection { result["splitID"] = newSection.uuidString }
        if let freeze { result["freezeID"] = freeze.uuidString }
        if let trimOutcome {
            result["trimKind"] = trimOutcome.kind.rawValue
            result["resumeTime"] = trimOutcome.resumeTime
            result["trimmedSegmentDuration"] = trimOutcome.newDuration
        }
        if let survivingID { result["survivingID"] = survivingID.uuidString }
        if let keptGainDB { result["keptGainDB"] = keptGainDB }
        if let keptVolumeMessage { result["message"] = keptVolumeMessage }
        if let closedGapID { result["closedGapID"] = closedGapID.uuidString }
        if let transitionSectionID { result["transitionSectionID"] = transitionSectionID.uuidString }
        if let levelling = dialogueLevelResult {
            result["dryRun"] = dialogueLevelDryRun
            result["applied"] = !dialogueLevelDryRun && timeline != previous
            result["changed"] = levelling.hasChanges
            result["changedCount"] = levelling.changedCount
            result["speechShotCount"] = levelling.speechShotCount
            result["clipShotCount"] = levelling.clipShotCount
            result["targetSpeechLUFS"] = levelling.targetSpeechLUFS ?? NSNull()
            result["truePeakCeilingDB"] = levelling.truePeakCeilingDB
            result["maxBoostDB"] = levelling.maxBoostDB
            result["maxCutDB"] = levelling.maxCutDB
            result["deadbandDB"] = levelling.deadbandDB
            result["message"] = levelling.summaryMessage
            result["shots"] = levelling.shots.map { shot -> [String: Any] in
                [
                    "id": shot.id.uuidString,
                    "index": shot.index,
                    "kind": shot.kind.rawValue,
                    "start": shot.editedRange.start,
                    "end": shot.editedRange.end,
                    "hasClearSpeech": shot.hasClearSpeech,
                    "speechFraction": shot.speechFraction,
                    "speechLUFSBefore": shot.speechLUFSBefore ?? NSNull(),
                    "speechLUFSAfter": shot.speechLUFSAfter ?? NSNull(),
                    "truePeakBeforeDBTP": shot.truePeakBeforeDBTP ?? NSNull(),
                    "truePeakAfterDBTP": shot.truePeakAfterDBTP ?? NSNull(),
                    "currentGainDB": shot.currentGainDB,
                    "suggestedGainDB": shot.suggestedGainDB,
                    "changed": shot.changed,
                    "reason": shot.leaveAloneReason?.rawValue ?? NSNull(),
                    "reasonMessage": shot.reasonMessage ?? NSNull(),
                    "flags": shot.flags.map(\.rawValue),
                ]
            }
        }
        guard id != "timeline list", timeline != previous else { return (result, nil) }
        decision.timeline = timeline
        if var shotGrades = decision.shotGrades, !shotGrades.isEmpty {
            TimelineEdits.syncShotGrades(&shotGrades, from: previous, to: timeline)
            decision.shotGrades = shotGrades.isEmpty ? nil : shotGrades
        }
        // Delete and Reset move overlays unconditionally; the others ask with --retime-overlays.
        // Picture and voice replacements always move with their content.
        let retimeOverlays = command["retime-overlays"] != nil || id == "timeline delete" || id == "timeline reset"
        let hadTimedTitles = retimeOverlays && (decision.textOverlays ?? []).contains { $0.start != nil || $0.end != nil }
        decision.keepTimedItemsInStep(from: previous, sourceDuration: sourceTime, includeOverlays: retimeOverlays)
        if hadTimedTitles { result["retimedOverlays"] = decision.textOverlays?.count ?? 0 }
        state.decisions[video.path] = decision
        state.transport.time = min(state.transport.time, duration)
        return (result, state)
    }

    private static func resolveTransitionIncomingSectionID(
        _ raw: String,
        timeline: TimelineEdits,
        segments: [TimelineSegment],
        allowExistingOnly: Bool = false
    ) -> UUID? {
        var cutIncomingIDs: [UUID] = []
        var seenIncoming: Set<UUID> = []
        if segments.count >= 2 {
            for idx in 1..<segments.count {
                let outgoing = segments[idx - 1]
                let incoming = segments[idx]
                guard outgoing.kind != .gap,
                      incoming.kind != .gap,
                      outgoing.sectionID != incoming.sectionID,
                      abs(incoming.start - outgoing.end) < 1e-6 else { continue }
                if seenIncoming.insert(incoming.sectionID).inserted {
                    cutIncomingIDs.append(incoming.sectionID)
                }
            }
        }
        let validSet = seenIncoming
        let existingSet = Set(timeline.transitions.map(\.incomingSectionID))

        func matchUUID(_ candidate: UUID) -> UUID? {
            if validSet.contains(candidate) { return candidate }
            if let segment = segments.first(where: { $0.id == candidate }),
               validSet.contains(segment.sectionID) {
                return segment.sectionID
            }
            if allowExistingOnly && existingSet.contains(candidate) {
                return candidate
            }
            return nil
        }

        if let parsed = SingleClipTimelineOperations.parseJoinID(raw) {
            return matchUUID(parsed.beforeID)
        }
        if let uuid = UUID(uuidString: raw) {
            return matchUUID(uuid)
        }
        if let idx = Int(raw), cutIncomingIDs.indices.contains(idx) {
            return cutIncomingIDs[idx]
        }
        return nil
    }

    private static func parseTransitionKind(_ raw: String) throws -> TimelineTransitionKind {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch normalized {
        case "dissolve": return .dissolve
        case "dip-black", "dipblack": return .dipBlack
        case "dip-white", "dipwhite": return .dipWhite
        case "slide": return .slide
        case "wipe": return .wipe
        case "whip-blur", "whipblur": return .whipBlur
        case "zoom-cut", "zoomcut": return .zoomCut
        case "flash": return .flash
        case "film-burn", "filmburn": return .filmBurn
        default:
            throw CLIError.usage("Transition kind must be one of dissolve, dip-black, dip-white, slide, wipe, whip-blur, zoom-cut, flash, film-burn.")
        }
    }

    private static func parseTransitionDirection(_ raw: String) throws -> TransitionDirection {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let direction = TransitionDirection(rawValue: normalized) else {
            throw CLIError.usage("Direction must be one of left, right, up, down.")
        }
        return direction
    }

    private static func parsePitchMode(_ raw: String?) throws -> SegmentAudioSpeedMode? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "keep", "keeppitch", "keep-pitch": return .keepPitch
        case "varispeed": return .varispeed
        case "mute": return .mute
        default: throw CLIError.usage("Choose --pitch keep, varispeed, or mute.")
        }
    }

    private static func parseSlowMotionMethod(_ raw: String?) throws -> SlowMotionMethod? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "auto", "automatic": return .automatic
        case "nearest": return .nearest
        case "blend": return .blend
        case "optical-flow", "opticalflow": return .opticalFlow
        default: throw CLIError.usage("Choose --method auto, nearest, blend, or optical-flow.")
        }
    }

    private static func parseRampPoints(_ raw: String) throws -> [SpeedRampPoint] {
        guard let decoded = try? JSONDecoder().decode([SpeedRampPoint].self, from: Data(raw.utf8)) else {
            throw CLIError.usage("--points takes a JSON array of {\"sourceFraction\": ..., \"rate\": ...} objects.")
        }
        return decoded
    }

    static func timelineRate(_ text: String) -> RationalRate? {
        let fraction = text.split(separator: "/", omittingEmptySubsequences: false)
        if fraction.count == 2, let numerator = Int32(fraction[0]), let denominator = Int32(fraction[1]) {
            return RationalRate(numerator: numerator, denominator: denominator)
        }
        let decimal = text.split(separator: ".", omittingEmptySubsequences: false)
        guard decimal.count == 1 || decimal.count == 2 else { return nil }
        var digits = decimal.count == 2 ? String(decimal[1]) : ""
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        while digits.last == "0" { digits.removeLast() }
        guard digits.count <= 9,
              let numerator = Int64(decimal[0] + digits) else { return nil }
        let denominator = (0..<digits.count).reduce(Int64(1)) { value, _ in value * 10 }
        guard numerator > 0 else { return nil }
        var a = numerator
        var b = denominator
        while b != 0 { (a, b) = (b, a % b) }
        guard let reducedNumerator = Int32(exactly: numerator / a),
              let reducedDenominator = Int32(exactly: denominator / a) else { return nil }
        return RationalRate(numerator: reducedNumerator, denominator: reducedDenominator)
    }
}

private struct TimelineInspectPayload: Encodable {
    let version: Int
    let schemaVersion: Int
    let totalDuration: Double
    let playheadTime: Double
    let frameRate: Double
    let capabilities: NLETimelineCapabilities
    let lanes: [NLELane]
    let segments: [NLEVideoItem]
    let transitions: [NLETransitionItem]
    let effects: [NLEEffectBadge]
    let suggestedCutTimes: [Double]

    init(snapshot: NLETimelineSnapshot) {
        self.version = snapshot.version
        self.schemaVersion = snapshot.schemaVersion
        self.totalDuration = snapshot.totalDuration
        self.playheadTime = snapshot.playheadTime
        self.frameRate = snapshot.frameRate
        self.capabilities = snapshot.capabilities
        self.lanes = snapshot.lanes.map { lane in
            guard lane.kind == .audio || lane.kind == .music else { return lane }
            let quantizedItems: [NLETimelineItem] = lane.items.map { item in
                guard case .audio(let audio) = item else { return item }
                return .audio(
                    NLEAudioItem(
                        id: audio.id,
                        title: audio.title,
                        timeRange: audio.timeRange,
                        waveformSamples: audio.waveformSamples.map { ($0 * 256).rounded() / 256 },
                        secondaryWaveformSamples: audio.secondaryWaveformSamples.map { ($0 * 256).rounded() / 256 },
                        channelCount: audio.channelCount,
                        gainEnvelope: audio.gainEnvelope,
                        shotVolumes: audio.shotVolumes,
                        fadeIn: audio.fadeIn,
                        fadeOut: audio.fadeOut,
                        ducked: audio.ducked,
                        isMuted: audio.isMuted,
                        isLeftMuted: audio.isLeftMuted,
                        isRightMuted: audio.isRightMuted,
                        isRemoved: audio.isRemoved,
                        statusMessage: audio.statusMessage,
                        effects: audio.effects
                    )
                )
            }
            return NLELane(
                id: lane.id,
                kind: lane.kind,
                title: lane.title,
                heightClass: lane.heightClass,
                items: quantizedItems,
                joins: lane.joins,
                isVisible: lane.isVisible
            )
        }
        self.segments = snapshot.videoItems
        self.transitions = snapshot.transitions
        self.effects = snapshot.activeEffectSummary
        self.suggestedCutTimes = snapshot.suggestedCutTimes
    }
}

extension Decision {
    /// Moves everything timed with its footage after `timeline` has changed, as the app does.
    mutating func keepTimedItemsInStep(from oldTimeline: TimelineEdits, sourceDuration: CMTime, includeOverlays: Bool = true) {
        var grade = Grade()
        grade.timeline = timeline ?? TimelineEdits()
        grade.textOverlays = textOverlays ?? []
        grade.videoFX = videoFX ?? []
        grade.clipMotion = clipMotion ?? ClipMotion()
        grade.styleLayers = styleLayers ?? []
        grade.retouch = retouch ?? []
        grade.retouchOperations = retouchOperations ?? []
        grade.audio = audio ?? AudioEdits()
        grade.pictureReplacements = pictureReplacements ?? []
        grade.reelCover = reelCover
        grade.keepTimedItemsInStep(from: oldTimeline, sourceDuration: sourceDuration, includeOverlays: includeOverlays)
        if includeOverlays {
            if textOverlays != nil { textOverlays = grade.textOverlays.isEmpty ? nil : grade.textOverlays }
            if videoFX != nil { videoFX = grade.videoFX.isEmpty ? nil : grade.videoFX }
            if clipMotion != nil { clipMotion = grade.clipMotion }
            if styleLayers != nil { styleLayers = grade.styleLayers.isEmpty ? nil : grade.styleLayers }
            if retouch != nil { retouch = grade.retouch.isEmpty ? nil : grade.retouch }
            if retouchOperations != nil { retouchOperations = grade.retouchOperations.isEmpty ? nil : grade.retouchOperations }
            reelCover = grade.reelCover
        }
        if audio != nil { audio = grade.audio.isNeutral ? nil : grade.audio }
        if pictureReplacements != nil { pictureReplacements = grade.pictureReplacements.isEmpty ? nil : grade.pictureReplacements }
    }
}
