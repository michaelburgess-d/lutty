@preconcurrency import AVFoundation
import CoreMedia
import Foundation
import LuttyCore
import LuttyFoundation
import LuttyAudio
import LuttyMLRuntime

public extension CompositeProject {
    /// Pure conversion from a validated `RecordSession` manifest and its take directory into a ready-to-edit
    /// `CompositeProject`, carrying exact stream offsets, duplicate-audio suppression, attachments,
    /// pointer log linkage, and live cues converted into scenes, content start offsets, marks, and redo markers.
    init(
        session: RecordSession,
        takeDirectory: URL,
        durations: [RecordStreamKind: Double] = [:],
        streamAudioFlags: [RecordStreamKind: Bool] = [:],
        attachmentDurations: [String: Double] = [:],
        attachmentStillFlags: [String: Bool] = [:],
        attachmentAudioFlags: [String: Bool] = [:],
        preservingMarksFrom existing: CompositeProject? = nil
    ) throws {
        try session.validate()
        let standardizedTakeDir = takeDirectory.standardizedFileURL

        var sources: [CompositeSource] = []
        var audioSettings = CompositeAudioSettings()

        let pointerLogAbsolutePath: String? = session.pointerLogFileName.map {
            standardizedTakeDir.appendingPathComponent($0).standardizedFileURL.path
        }

        // 1. Standalone microphone stream (`voice.wav`) — evaluated first so duplicate camera audio can link to it.
        var voiceSourceID: String?
        if let micStream = session.streams.microphone,
           micStream.writerOutcome != .absent,
           let fileName = micStream.fileName {
            let id = "voice"
            let offsetSeconds = try Self.streamOffsetSeconds(for: micStream, originNanoseconds: session.clock.originNanoseconds)
            let durationSeconds = Self.resolvedStreamDurationSeconds(for: micStream, override: durations[.microphone])
            let fileURL = standardizedTakeDir.appendingPathComponent(fileName).standardizedFileURL
            sources.append(CompositeSource(
                id: id,
                path: fileURL.path,
                role: .voice,
                label: micStream.sourceDevice?.displayName ?? "Voice",
                offsetSeconds: offsetSeconds,
                durationSeconds: durationSeconds,
                isStillImage: false,
                hasAudio: true,
                audioDuplicateOfSourceID: nil,
                audioGain: 1.0,
                audioMuted: false,
                inputProfile: nil,
                pointerLogPath: nil
            ))
            voiceSourceID = id
            audioSettings.primaryVoiceSourceID = id
        }

        // 2. Camera stream (`camera.mov`)
        var cameraSourceID: String?
        if let cameraStream = session.streams.camera,
           cameraStream.writerOutcome != .absent,
           let fileName = cameraStream.fileName {
            let id = "camera"
            let offsetSeconds = try Self.streamOffsetSeconds(for: cameraStream, originNanoseconds: session.clock.originNanoseconds)
            let durationSeconds = Self.resolvedStreamDurationSeconds(for: cameraStream, override: durations[.camera])
            let fileURL = standardizedTakeDir.appendingPathComponent(fileName).standardizedFileURL
            let hasEmbeddedAudio = streamAudioFlags[.camera] ?? (cameraStream.audio != nil)
            let isDuplicateOfVoice = voiceSourceID != nil
                && (cameraStream.audio?.duplicateOf == .microphone || hasEmbeddedAudio)
            let duplicateTarget = isDuplicateOfVoice ? voiceSourceID : nil

            sources.append(CompositeSource(
                id: id,
                path: fileURL.path,
                role: .camera,
                label: cameraStream.sourceDevice?.displayName ?? "Camera",
                offsetSeconds: offsetSeconds,
                durationSeconds: durationSeconds,
                isStillImage: false,
                hasAudio: hasEmbeddedAudio,
                audioDuplicateOfSourceID: duplicateTarget,
                audioGain: 1.0,
                audioMuted: isDuplicateOfVoice,
                inputProfile: Self.inferredInputProfile(for: cameraStream.video),
                pointerLogPath: nil
            ))
            cameraSourceID = id
            if isDuplicateOfVoice {
                audioSettings.sourceMuted[id] = true
            } else if audioSettings.primaryVoiceSourceID == nil && hasEmbeddedAudio {
                audioSettings.primaryVoiceSourceID = id
            }
        }

        // 3. Screen stream (`screen.mov`)
        var screenSourceID: String?
        if let screenStream = session.streams.screen,
           screenStream.writerOutcome != .absent,
           let fileName = screenStream.fileName {
            let id = "screen"
            let offsetSeconds = try Self.streamOffsetSeconds(for: screenStream, originNanoseconds: session.clock.originNanoseconds)
            let durationSeconds = Self.resolvedStreamDurationSeconds(for: screenStream, override: durations[.screen])
            let fileURL = standardizedTakeDir.appendingPathComponent(fileName).standardizedFileURL
            let hasEmbeddedAudio = streamAudioFlags[.screen] ?? (screenStream.audio != nil)

            sources.append(CompositeSource(
                id: id,
                path: fileURL.path,
                role: .screen,
                label: screenStream.sourceDevice?.displayName ?? "Screen",
                offsetSeconds: offsetSeconds,
                durationSeconds: durationSeconds,
                isStillImage: false,
                hasAudio: hasEmbeddedAudio,
                audioDuplicateOfSourceID: nil,
                audioGain: 1.0,
                audioMuted: false,
                inputProfile: Self.inferredInputProfile(for: screenStream.video),
                pointerLogPath: pointerLogAbsolutePath
            ))
            screenSourceID = id
            if audioSettings.primaryVoiceSourceID == nil && hasEmbeddedAudio {
                audioSettings.primaryVoiceSourceID = id
            }
        }

        // 4. Attachments (background & content), resolving copied take-local files when present on disk.
        let orderedAttachments = session.attachments.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.role != rhs.element.role {
                    return lhs.element.role == .background
                }
                if lhs.element.index != rhs.element.index {
                    return lhs.element.index < rhs.element.index
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)

        var backgroundCount = 0
        var contentSourceIDByAttachmentIndex: [Int: String] = [:]
        var contentSourceIDsInOrder: [String] = []

        for attachment in orderedAttachments {
            let resolvedPath = Self.resolveAttachmentPath(attachment, in: standardizedTakeDir)
            let resolvedURL = URL(fileURLWithPath: resolvedPath).standardizedFileURL
            let isStill = attachmentStillFlags[resolvedPath]
                ?? attachmentStillFlags[attachment.originalPath]
                ?? MediaFormats.isStill(resolvedURL)
            let duration = attachmentDurations[resolvedPath]
                ?? attachmentDurations[attachment.originalPath]
            let hasAudio = attachmentAudioFlags[resolvedPath]
                ?? attachmentAudioFlags[attachment.originalPath]
                ?? false

            let sourceID: String
            let role: CompositeSourceRole
            switch attachment.role {
            case .background:
                backgroundCount += 1
                sourceID = backgroundCount == 1 ? "background" : "background-\(backgroundCount)"
                role = .background
            case .content:
                let ordinal = contentSourceIDsInOrder.count + 1
                sourceID = "content-\(ordinal)"
                role = .content
                contentSourceIDByAttachmentIndex[attachment.index] = sourceID
                contentSourceIDsInOrder.append(sourceID)
            }

            sources.append(CompositeSource(
                id: sourceID,
                path: resolvedPath,
                role: role,
                label: resolvedURL.deletingPathExtension().lastPathComponent,
                offsetSeconds: 0,
                durationSeconds: duration,
                isStillImage: isStill,
                hasAudio: hasAudio,
                audioDuplicateOfSourceID: nil,
                audioGain: 1.0,
                audioMuted: false,
                inputProfile: nil,
                pointerLogPath: nil
            ))
        }

        // Keep canonical source order: camera, screen, content..., background..., voice.
        sources = Self.canonicalSourceOrder(sources)

        // 5. Initial scene at t = 0 and conversion of monotonic live cues.
        var focusCandidates: [String] = []
        if let screenSourceID {
            focusCandidates.append(screenSourceID)
        }
        focusCandidates.append(contentsOf: contentSourceIDsInOrder)
        if focusCandidates.isEmpty, let cameraSourceID {
            focusCandidates.append(cameraSourceID)
        }

        let initialLayoutID: String
        if let requestedLayout = session.layoutID, CompositeLayout.builtIn(id: requestedLayout) != nil {
            initialLayoutID = requestedLayout
        } else {
            initialLayoutID = "presenter"
        }

        var currentLayoutID = initialLayoutID
        var currentFocus = focusCandidates.first
        var currentSecondary: String? = focusCandidates.count > 1 ? focusCandidates[1] : nil

        var scenes: [CompositeScene] = [
            CompositeScene(
                id: "scene-1",
                startSeconds: 0,
                layoutID: currentLayoutID,
                focusSourceID: currentFocus,
                secondarySourceID: currentSecondary,
                transitionIn: .cut
            ),
        ]
        var marks: [CompositeMark] = []
        var redoMarkers: [CompositeRedoMarker] = []
        let epsilon = 1e-9

        for cue in session.cues {
            let offsetNS = try RecordClock.offsetNanoseconds(
                from: session.clock.originNanoseconds,
                to: cue.clockNanoseconds
            )
            let cueSeconds = Double(offsetNS) / Double(RecordClock.nanosecondsPerSecond)

            switch cue.kind {
            case let .layout(number):
                guard let matchedLayout = CompositeLayout.builtIn.first(where: { $0.number == number }) else {
                    continue
                }
                currentLayoutID = matchedLayout.id
                if let lastIdx = scenes.indices.last, abs(scenes[lastIdx].startSeconds - cueSeconds) <= epsilon {
                    scenes[lastIdx].layoutID = currentLayoutID
                } else {
                    scenes.append(CompositeScene(
                        id: "scene-\(scenes.count + 1)",
                        startSeconds: cueSeconds,
                        layoutID: currentLayoutID,
                        focusSourceID: currentFocus,
                        secondarySourceID: currentSecondary,
                        transitionIn: .cut
                    ))
                }

            case .focusNext:
                guard !focusCandidates.isEmpty else { continue }
                if let active = currentFocus, let idx = focusCandidates.firstIndex(of: active) {
                    let nextIdx = (idx + 1) % focusCandidates.count
                    currentFocus = focusCandidates[nextIdx]
                    currentSecondary = focusCandidates.count > 1
                        ? focusCandidates[(nextIdx + 1) % focusCandidates.count]
                        : nil
                } else {
                    currentFocus = focusCandidates[0]
                    currentSecondary = focusCandidates.count > 1 ? focusCandidates[1] : nil
                }
                if let lastIdx = scenes.indices.last, abs(scenes[lastIdx].startSeconds - cueSeconds) <= epsilon {
                    scenes[lastIdx].focusSourceID = currentFocus
                    scenes[lastIdx].secondarySourceID = currentSecondary
                } else {
                    scenes.append(CompositeScene(
                        id: "scene-\(scenes.count + 1)",
                        startSeconds: cueSeconds,
                        layoutID: currentLayoutID,
                        focusSourceID: currentFocus,
                        secondarySourceID: currentSecondary,
                        transitionIn: .cut
                    ))
                }

            case let .contentStart(index):
                let targetID = contentSourceIDByAttachmentIndex[index]
                    ?? (contentSourceIDsInOrder.indices.contains(index) ? contentSourceIDsInOrder[index] : nil)
                if let targetID, let sourceIdx = sources.firstIndex(where: { $0.id == targetID }) {
                    sources[sourceIdx].offsetSeconds = cueSeconds
                }

            case .mark:
                marks.append(CompositeMark(
                    id: "mark-\(marks.count + 1)",
                    timeSeconds: cueSeconds,
                    label: nil
                ))

            case .redoFromHere:
                redoMarkers.append(CompositeRedoMarker(
                    id: "redo-\(redoMarkers.count + 1)",
                    timeSeconds: cueSeconds
                ))
            }
        }

        // Preserve the 1920×1080 default output canvas while deriving frameRate from screen or camera metadata.
        let outputSettings = Self.defaultOutputSettings(for: session)

        self.init(
            version: CompositeProject.currentVersion,
            id: session.id.uuidString,
            name: "\(session.name) — Take \(session.takeNumber)",
            sources: sources,
            customLayouts: [],
            scenes: scenes,
            audio: audioSettings,
            output: outputSettings,
            marks: marks,
            redoMarkers: redoMarkers,
            sourceSessionDirectory: standardizedTakeDir.path
        )
        if let existing {
            self = self.preservingMarks(from: existing)
        }
        try validate()
    }

    /// Loads `session.json` from `takeDirectory`, probes actual media durations, stillness, and audio tracks
    /// on disk, and constructs a ready-to-edit `CompositeProject`.
    static func fromSession(
        at takeDirectory: URL,
        preservingMarksFrom existing: CompositeProject? = nil
    ) async throws -> CompositeProject {
        let session = try RecordSession.load(fromTakeDirectory: takeDirectory)
        let standardizedTakeDir = takeDirectory.standardizedFileURL

        var streamDurations: [RecordStreamKind: Double] = [:]
        var streamAudioFlags: [RecordStreamKind: Bool] = [:]
        for stream in session.streams.all {
            guard stream.writerOutcome != .absent, let fileName = stream.fileName else { continue }
            let url = standardizedTakeDir.appendingPathComponent(fileName).standardizedFileURL
            if let probed = await probeAssetDurationAndAudio(at: url) {
                if let duration = probed.duration {
                    streamDurations[stream.kind] = duration
                }
                if stream.kind == .camera || stream.kind == .screen {
                    streamAudioFlags[stream.kind] = probed.hasAudio
                }
            }
        }

        var attachmentDurations: [String: Double] = [:]
        var attachmentStillFlags: [String: Bool] = [:]
        var attachmentAudioFlags: [String: Bool] = [:]

        for attachment in session.attachments {
            let path = Self.resolveAttachmentPath(attachment, in: standardizedTakeDir)
            let url = URL(fileURLWithPath: path).standardizedFileURL
            let isStill = MediaFormats.isStill(url)
            attachmentStillFlags[path] = isStill
            if isStill {
                attachmentAudioFlags[path] = false
            } else if let probed = await probeAssetDurationAndAudio(at: url) {
                if let duration = probed.duration {
                    attachmentDurations[path] = duration
                }
                attachmentAudioFlags[path] = probed.hasAudio
            }
        }

        return try CompositeProject(
            session: session,
            takeDirectory: standardizedTakeDir,
            durations: streamDurations,
            streamAudioFlags: streamAudioFlags,
            attachmentDurations: attachmentDurations,
            attachmentStillFlags: attachmentStillFlags,
            attachmentAudioFlags: attachmentAudioFlags,
            preservingMarksFrom: existing
        )
    }

    // MARK: - Private Session Conversion Helpers

    private static func streamOffsetSeconds(
        for stream: RecordStream,
        originNanoseconds: Int64
    ) throws -> Double {
        let offsetNS: Int64
        if let firstSampleNS = stream.timing.firstSampleNanoseconds {
            offsetNS = try RecordClock.offsetNanoseconds(from: originNanoseconds, to: firstSampleNS)
        } else if let recordedOffsetNS = stream.timing.startOffsetNanoseconds {
            offsetNS = recordedOffsetNS
        } else {
            offsetNS = 0
        }
        return Double(offsetNS) / Double(RecordClock.nanosecondsPerSecond)
    }

    private static func resolvedStreamDurationSeconds(
        for stream: RecordStream,
        override: Double?
    ) -> Double? {
        if let override, override.isFinite, override > 0 {
            return override
        }
        if let durationNS = stream.timing.durationNanoseconds, durationNS >= 0 {
            return Double(durationNS) / Double(RecordClock.nanosecondsPerSecond)
        }
        if let first = stream.timing.firstSampleNanoseconds,
           let last = stream.timing.lastSampleNanoseconds,
           last >= first,
           let span = try? RecordClock.offsetNanoseconds(from: first, to: last) {
            return Double(span) / Double(RecordClock.nanosecondsPerSecond)
        }
        return nil
    }

    private static func resolveAttachmentPath(
        _ attachment: RecordSessionAttachment,
        in takeDirectory: URL
    ) -> String {
        if let copied = attachment.copiedFileName {
            let copiedURL = takeDirectory.appendingPathComponent(copied).standardizedFileURL
            if FileManager.default.fileExists(atPath: copiedURL.path) {
                return copiedURL.path
            }
        }
        return attachment.originalPath
    }

    private static func inferredInputProfile(for video: RecordVideoMetadata?) -> InputProfile? {
        guard let transfer = video?.transferFunction?.lowercased() else { return nil }
        if transfer.contains("hlg") {
            return .hlg
        }
        if transfer.contains("2084") || transfer.contains("pq") {
            return .pq
        }
        return nil
    }

    private static func canonicalSourceOrder(_ sources: [CompositeSource]) -> [CompositeSource] {
        func rank(_ role: CompositeSourceRole) -> Int {
            switch role {
            case .camera: 0
            case .screen: 1
            case .content: 2
            case .background: 3
            case .voice: 4
            case .music: 5
            }
        }
        return sources.enumerated()
            .sorted { lhs, rhs in
                let r1 = rank(lhs.element.role)
                let r2 = rank(rhs.element.role)
                if r1 != r2 { return r1 < r2 }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    private static func defaultOutputSettings(for session: RecordSession) -> CompositeOutputSettings {
        var settings = CompositeOutputSettings()
        if let fps = session.streams.screen?.video?.nominalFrameRate ?? session.streams.camera?.video?.nominalFrameRate,
           fps.isFinite, fps > 0 {
            if abs(fps - 60.0) < 0.5 {
                settings.frameRate = .rate60
            } else if abs(fps - 24.0) < 0.5 {
                settings.frameRate = .rate24
            } else if abs(fps - 25.0) < 0.5 {
                settings.frameRate = .rate25
            } else {
                settings.frameRate = .rate30
            }
        }
        return settings
    }

    private static func probeAssetDurationAndAudio(at url: URL) async -> (duration: Double?, hasAudio: Bool)? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            let asset: AVURLAsset
            if MediaFormats.isVideo(url) {
                let prepared = try await MediaFormats.prepareVideoWithWarnings(url)
                asset = prepared.makeAsset(preciseTiming: true)
            } else {
                asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            }
            let durationTime = try await asset.load(.duration)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            let durationSeconds: Double? = (durationTime.isNumeric && durationTime > .zero)
                ? durationTime.seconds
                : nil
            return (durationSeconds, !audioTracks.isEmpty)
        } catch {
            return nil
        }
    }
}
