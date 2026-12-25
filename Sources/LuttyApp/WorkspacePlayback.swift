import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Tracks active video playback across Workspace, Multi preview, Record Composite, and Record Review,
/// publishing aggregated playback state to `AnalysisScheduler.shared.setPlaybackActive(_:)` (`UX-208`).
@MainActor
final class AnalysisPlaybackTracker {
    static let shared = AnalysisPlaybackTracker()

    enum Source: Hashable, Sendable {
        case workspace(ObjectIdentifier)
        case multiPreview(ObjectIdentifier)
        case recordComposite(ObjectIdentifier)
        case recordReview(ObjectIdentifier)
    }

    private var activeSources: Set<Source> = []
    private var lastPublished = false
    private var workspaceSubscriptions: [ObjectIdentifier: AnyCancellable] = [:]

    func observe(workspace: Workspace) {
        let id = ObjectIdentifier(workspace)
        if workspaceSubscriptions[id] == nil {
            workspaceSubscriptions[id] = workspace.$playing
                .removeDuplicates()
                .sink(
                    receiveCompletion: { [weak self] _ in
                        if Thread.isMainThread {
                            MainActor.assumeIsolated {
                                self?.unregister(workspaceID: id)
                            }
                        } else {
                            Task { @MainActor [weak self] in
                                self?.unregister(workspaceID: id)
                            }
                        }
                    },
                    receiveValue: { [weak self] playing in
                        MainActor.assumeIsolated {
                            self?.setActive(playing, for: .workspace(id))
                        }
                    }
                )
        }
        setActive(workspace.playing, for: .workspace(id))
    }

    func unregister(workspaceID id: ObjectIdentifier) {
        workspaceSubscriptions.removeValue(forKey: id)
        setActive(false, for: .workspace(id))
    }

    func setActive(_ active: Bool, for source: Source) {
        if active {
            activeSources.insert(source)
        } else {
            activeSources.remove(source)
        }
        let anyActive = !activeSources.isEmpty
        guard anyActive != lastPublished else { return }
        lastPublished = anyActive
        Task {
            await AnalysisScheduler.shared.setPlaybackActive(anyActive)
        }
    }
}

/// Video playback: the audio preview tap, timeline sections, transport, seeking,
/// frame stepping and pulling decoded frames for the viewer.
@MainActor
extension Workspace {
    func syncPlaybackActiveWithScheduler() {
        AnalysisPlaybackTracker.shared.observe(workspace: self)
    }
    func openAudioTools() {
        guard isVideo else { return }
        openInspectorSection("audio.level")
    }

    func resetAudioPreview() {
        waveformTask?.cancel()
        audioMixTask?.cancel()
        loudnessAnalysis = nil
        measuringLoudness = false
        audioEngines = nil
        audioPlaybackSession = nil
        voiceReplacementPreview = nil
        pictureReplacementPreview = nil
        pictureReplacementPreloadTask?.cancel()
        pictureReplacementPreloadTask = nil
        previewPictureReplacements.close()
        audioPlaybackItem = nil
        audioPlaybackTransitions = []
        transitionMailbox.clear()
        retimedCarrier = nil
        audioWaveform = nil
        audioChannelCount = 0
        audioLaneStatus = "Reading audio…"
    }

    func loadAudioWaveform(for item: AVPlayerItem) {
        waveformTask?.cancel()
        let source = retimedCarrier?.playbackSource ?? AudioEditing.PlaybackSource(item.asset)
        waveformTask = Task { [weak self, weak item] in
            guard let self, let item else { return }
            do {
                let channels = try await AudioEditing.channelCount(for: source)
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioChannelCount = channels
                if channels == 0 {
                    audioLaneStatus = "No audio track"
                    return
                }
                audioLaneStatus = "Reading audio 10%…"
                // The first probe loads the RNNoise model; keep it off the main thread.
                let engines = await Task.detached(priority: .utility) {
                    AudioCleanupEngines.available(channels: channels)
                }.value
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioEngines = engines
                audioLaneStatus = "Reading audio 20%…"

                let expectedSeconds = max(0.4, duration / 60.0)
                let progressTask = Task { [weak self, weak item] in
                    let clock = ContinuousClock()
                    let started = clock.now
                    var lastPercent = 20
                    while !Task.isCancelled, lastPercent < 95 {
                        try? await Task.sleep(for: .milliseconds(120))
                        guard let self, let item, !Task.isCancelled,
                              self.player.currentItem === item, self.audioWaveform == nil else { return }
                        let elapsedDuration = started.duration(to: clock.now).components
                        let elapsed = Double(elapsedDuration.seconds) + Double(elapsedDuration.attoseconds) / 1.0e18
                        let fraction = 1.0 - exp(-elapsed / expectedSeconds)
                        let rawPercent = 20 + Int((fraction * 75.0).rounded(.down))
                        let stepped = min(95, (rawPercent / 5) * 5)
                        if stepped > lastPercent {
                            lastPercent = stepped
                            self.audioLaneStatus = "Reading audio \(stepped)%…"
                        }
                    }
                }
                defer { progressTask.cancel() }

                let waveform = try await AudioEditing.waveform(for: source, bins: 360)
                progressTask.cancel()
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioWaveform = waveform
                audioLaneStatus = waveform == nil ? "Waveform unavailable" : ""
            } catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioLaneStatus = "Waveform unavailable"
            }
        }
    }

    func updatePlayerMute() {
        let audibleSpeed = retimedCarrier == nil ? speed > 0 && speed <= 3 : speed == 1
        player.isMuted = grade.audio.muted || grade.audio.removed || !audibleSpeed || multiPreviewMutesCurrentFile
    }

    /// The target an Automatic loudness setting previews: the selected export preset's default.
    var previewLoudnessTarget: AudioEdits.LoudnessTarget {
        grade.audio.loudnessTarget ?? ProductionExport.defaultLoudnessTarget(forPreset: activeExportPresetID)
    }

    /// The open clip's transitions as its export resolves them. They shape what is heard at each cut, and so the
    /// loudness the preview measures.
    var playbackTransitions: [ResolvedTransitionSpan] {
        if sourceDurationTime.isNumeric, sourceDurationTime > .zero {
            return grade.timeline.resolvedTransitions(segments: snappedShotSegments ?? timelineSegments,
                                                      sourceDuration: sourceDurationTime)
        }
        return grade.timeline.resolvedTransitions(sourceDuration: sourceDuration)
    }

    /// The volume of each shot in the open clip. Read from the grade, because cached shots may hold earlier volumes.
    var playbackLevels: ShotLevels {
        guard grade.timeline.changesShotLevels else { return .none }
        return ShotLevels(segments: snappedShotSegments ?? timelineSegments, timeline: grade.timeline)
    }

    func refreshAudioMix() {
        updatePlayerMute()
        audioMixTask?.cancel()
        measuringLoudness = false
        guard let item = player.currentItem else { return }
        let carrier = retimedCarrier
        let source = carrier?.playbackSource ?? AudioEditing.PlaybackSource(item.asset)
        var audioEdits = grade.audio
        if let preview = voiceReplacementPreview {
            audioEdits.setVoiceReplacement(preview)
        }
        applyingAudioCompare(
            compareMode: compareMode,
            sectionCompare: activeSectionCompare,
            to: &audioEdits
        )
        let edits = audioEdits.resolvingLoudnessTarget(previewLoudnessTarget)
        let resolvedTransitions = playbackTransitions
        let levels = playbackLevels
        let cachedAnalysis = edits.normalizeLoudness
            ? loudnessAnalysis.flatMap { $0.matches(source, edits: edits, levels: levels, transitions: resolvedTransitions) ? $0 : nil }
            : nil

        // RNNoise and Apple Sound Isolation set the chain's latency, so turning one on for the
        // first time builds a new session instead of updating this one in place. Changing cut
        // transitions or J/L split offsets also rebuilds the tap's boundary crossfade plan.
        let transitionsMatch = audioPlaybackTransitions == resolvedTransitions
        let currentSession = (audioPlaybackItem === item && transitionsMatch) ? audioPlaybackSession : nil
        let existingSession = currentSession?.update(edits: edits, levels: levels, analysis: cachedAnalysis) == true ? currentSession : nil
        let needsAnalysis = edits.normalizeLoudness && !edits.silencesTrack && cachedAnalysis == nil
        guard existingSession == nil || needsAnalysis else { return }

        audioMixTask = Task { [weak self, weak item] in
            guard let self, let item else { return }
            do {
                let session: AudioEditing.PlaybackSession
                if let existingSession {
                    session = existingSession
                } else {
                    // Attach the tap and the cut fades before starting a potentially long analysis.
                    var initialEdits = edits
                    if needsAnalysis { initialEdits.normalizeLoudness = false }
                    let built = if let carrier {
                        try await carrier.replacingAudio(edits: initialEdits, levels: levels, analysis: cachedAnalysis,
                                                         startingAt: queuedSeek?.time ?? activeSeek ?? item.currentTime())
                    } else {
                        try await AudioEditing.playbackSession(
                            for: item.asset,
                            edits: initialEdits,
                            levels: levels,
                            analysis: cachedAnalysis,
                            transitions: resolvedTransitions
                        )
                    }
                    guard !Task.isCancelled, player.currentItem === item else { return }
                    if carrier == nil || built != nil { item.audioMix = built?.mix }
                    audioPlaybackItem = item
                    audioPlaybackSession = built?.session
                    audioPlaybackTransitions = resolvedTransitions
                    guard let built else { return }
                    session = built.session
                    if let voiceFailure = session.voiceReplacementFailure {
                        report(voiceFailure, doing: "play this clip’s replacement voice",
                               unaffected: "That passage plays silently until you relink or remove the file in Audio.")
                    } else if !edits.voiceReplacements.isEmpty {
                        succeeded(doing: "play this clip’s replacement voice")
                    }
                    reportAudioPreviewIssue(of: session, item: item)
                }
                guard needsAnalysis else { return }
                measuringLoudness = true
                defer { if player.currentItem === item { measuringLoudness = false } }
                try await Task.sleep(for: .milliseconds(80))
                let analysis = try await AudioEditing.measureLoudness(for: source, edits: edits, levels: levels,
                                                                      transitions: resolvedTransitions)
                guard !Task.isCancelled, player.currentItem === item else { return }
                loudnessAnalysis = analysis
                succeeded(doing: "measure this clip’s loudness")
                if analysis == nil {
                    session.updateWithoutLoudness(edits: edits, levels: levels)
                } else {
                    session.update(edits: edits, levels: levels, analysis: analysis)
                }
            } catch let error as VoiceReplacementError {
                guard !Task.isCancelled, player.currentItem === item else { return }
                report(error, doing: "play this clip’s replacement voice", unaffected: "Relink or remove the missing file in Audio.")
            } catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                if audioPlaybackItem === item { audioPlaybackSession?.updateWithoutLoudness(edits: edits, levels: levels) }
                report(error, doing: "measure this clip’s loudness", unaffected: "It still plays, without Normalise Loudness.")
            }
        }
    }

    /// The player prepares the tap shortly after the mix is attached. Report a format it cannot process.
    func reportAudioPreviewIssue(of session: AudioEditing.PlaybackSession, item: AVPlayerItem) {
        Task { [weak self, weak item] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let item, player.currentItem === item, audioPlaybackSession === session else { return }
            guard let issue = session.issue else {
                succeeded(doing: "play this clip’s sound edits")
                return
            }
            report(FailureText(doing: "play this clip’s sound edits", unaffected: "The edits are kept.",
                               reason: "This sound can’t be processed in the preview.", details: issue))
        }
    }

    func gapGrade(from grade: Grade) -> Grade {
        var result = Grade()
        result.crop = grade.crop
        result.cropRectangle = grade.cropRectangle
        result.customCropRatio = grade.customCropRatio
        result.geometry = grade.geometry
        result.stabilisation.enabled = false
        result.stabilisationSolution = nil
        result.textOverlays = grade.textOverlays
        result.textTokenContext = grade.textTokenContext
        return result
    }

    /// Whether the selected shot, freeze or gap can be deleted.
    var canDeleteTimelineSegment: Bool {
        switch timelineDeleteTarget {
        case .shot, .freeze, .gap: true
        default: false
        }
    }

    var rippleDelete: Bool {
        get { LuttySettings.shared.rippleDelete }
        set {
            LuttySettings.shared.rippleDelete = newValue
            grade.timeline.rippleDelete = newValue
        }
    }

    func selectTimelineSegment(_ segment: TimelineSegment) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        selectedTimelineSegment = segment.id
        stopTransport()
        invalidateNavigation()
        let target = max(.zero, segment.startTime)
        playhead = min(duration, max(0, segment.start))
        queueSeek(to: target, precise: true)
    }

    func splitTimeline() { splitTimeline(at: playhead) }

    /// Cuts the shot at `seconds`. With `trimming`, also drops the part before or after that cut, as one edit.
    /// Cuts are made in order, so clicking again before the last one is finished makes both.
    func splitTimeline(at seconds: Double, trimming side: TimelineEdits.TrimSide? = nil) {
        guard let selected = selection, isVideo else { return }
        guard seconds > 0, seconds < duration else {
            status = "Nothing cut. Move the playhead inside a shot first."
            return
        }
        guard timelineCuts.add(.init(file: selected, time: seconds, trimming: side, timeline: grade.timeline,
                                     revision: navigationRevision)) else { return }
        Task { [weak self] in await self?.makeWaitingCuts() }
    }

    private func makeWaitingCuts() async {
        // The playhead follows each cut, unless it was moved after the click.
        var ownRevision = 0
        while let cut = timelineCuts.next() {
            guard await make(cut, ownRevision: &ownRevision) else {
                let count = timelineCuts.clear() + 1
                status = "\(count == 1 ? "A cut was" : "\(count) cuts were") not made because you opened another clip."
                continue
            }
        }
    }

    /// False when another clip was opened first, so the cut was not made. Anything else that stops it is reported here.
    private func make(_ cut: TimelineCutQueue.Cut, ownRevision: inout Int) async -> Bool {
        while selection == cut.file {
            let cuts = grade.timeline
            guard let seconds = cut.time(on: cuts, sourceDuration: sourceDurationTime) else {
                status = "Nothing cut. That part of the shot has gone."
                return true
            }
            var updatedCuts = cuts
            let split: (id: UUID, time: CMTime)?
            let snapped: [TimelineSegment]?
            do {
                let frames = try await videoTimeline()
                split = try await updatedCuts.split(at: seconds, using: frames)
                snapped = cuts.hasRetimeEdits ? nil : try? await frames.snappedSegments(for: updatedCuts)
            } catch {
                // Another edit prepared the clip again, which stops this read. Read the frames once more.
                if error is CancellationError || grade.timeline != cuts {
                    await Task.yield()
                    continue
                }
                guard selection == cut.file else { return false }
                timelineCuts.clear()
                reportTimelineReadFailure(error)
                return true
            }
            // Another edit was made while the frames were read, so work this cut out again on the new timeline.
            guard selection == cut.file, grade.timeline == cuts else { continue }
            guard let split else {
                status = "Nothing cut. " + cutUnavailableReason(at: seconds)
                return true
            }
            let movesPlayhead = navigationRevision == max(cut.revision, ownRevision)
            commit(split, of: updatedCuts, from: cuts, snapped: snapped, trimming: cut.trimming, in: cut.file,
                   movesPlayhead: movesPlayhead)
            ownRevision = movesPlayhead ? navigationRevision : ownRevision
            return true
        }
        return false
    }

    private func cutUnavailableReason(at seconds: Double) -> String {
        guard let segment = TimelineSegment.containing(seconds, in: timelineSegments) else {
            return "Move the playhead inside a shot first."
        }
        if segment.isGap { return "A gap has no footage to cut." }
        if segment.isFreeze { return "A freeze holds one frame. Cut the shot beside it instead." }
        return "There is already a cut here."
    }

    private func commit(_ split: (id: UUID, time: CMTime), of updatedCuts: TimelineEdits, from cuts: TimelineEdits,
                        snapped: [TimelineSegment]?, trimming side: TimelineEdits.TrimSide?, in url: URL,
                        movesPlayhead: Bool) {
        var next = grade
        next.timeline = updatedCuts
        TimelineEdits.syncShotGrades(&next.shotGrades, from: cuts, to: next.timeline)
        if let side {
            next.timeline.rippleDelete = rippleDelete
            guard let kept = next.timeline.dropShotPart(side, atCut: split.id, sourceDuration: sourceDuration) else {
                status = "Nothing trimmed. Move the playhead inside a shot first."
                return
            }
            finishTrimToPlayhead(next, side: side, kept: kept, from: cuts, through: updatedCuts, in: url)
            return
        }
        if let snapped { cacheSnappedShotSegments(snapped, for: url, timeline: next.timeline) }
        edit("Split Shot", scope: .timeline, grade: next)
        if tutorials.run?.source == url { tutorials.perform(.split) }
        selectedTimelineSegment = split.id
        if cuts.hasRetimeEdits {
            reloadTimeline(url, at: movesPlayhead ? split.time : TimelineEdits.roundedTime(playhead))
        } else if movesPlayhead {
            playhead = split.time.seconds
            queueSeek(to: split.time, precise: true)
        }
    }

    private func finishTrimToPlayhead(_ trimmed: Grade, side: TimelineEdits.TrimSide, kept: UUID,
                                      from original: TimelineEdits, through split: TimelineEdits, in url: URL) {
        var next = trimmed
        TimelineEdits.syncShotGrades(&next.shotGrades, from: split, to: next.timeline)
        next.keepTimedItemsInStep(from: original, sourceDuration: sourceDurationTime)
        let removedFreeze = side == .start
            && next.timeline.segments(sourceDuration: sourceDuration).count(where: \.isFreeze)
                < original.segments(sourceDuration: sourceDuration).count(where: \.isFreeze)
        edit(side == .start ? "Trim Start to Playhead" : "Trim End to Playhead", scope: .timeline, grade: next)
        if tutorials.run?.source == url { tutorials.perform(side == .start ? .trimStart : .trimEnd) }
        selectedTimelineSegment = kept
        let shot = next.timeline.segments(sourceDuration: sourceDuration).first { $0.id == kept }
        reloadTimeline(url, at: (side == .start ? shot?.start : shot?.lastFrameTime(frameRate: effectiveTimelineFPS))
            ?? playhead)
        let notice = "Trimmed the shot's \(side == .start ? "start" : "end") to the playhead"
            + (removedFreeze ? " and removed the freeze before it" : "") + " — ⌘Z restores it."
        lastCommandNotice = notice
        status = notice
    }

    /// Returns whether anything was deleted.
    @discardableResult
    func deleteTimelineSegment(_ id: UUID) -> Bool {
        guard let url = selection, let segment = timelineSegments.first(where: { $0.id == id }) else { return false }
        let previousTimeline = grade.timeline
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.delete(segmentID: id, sourceDuration: sourceDuration) else { return false }
        TimelineEdits.syncShotGrades(&next.shotGrades, from: previousTimeline, to: next.timeline)
        next.keepTimedItemsInStep(from: previousTimeline, sourceDuration: sourceDurationTime)
        let label = segment.isFreeze ? "Remove Freeze Frame" : segment.isGap ? "Close Gap" : "Delete Shot"
        edit(label, scope: .timeline, grade: next)
        selectedTimelineSegment = nil
        let currentTime = queuedSeek?.time ?? activeSeek ?? player.currentTime()
        let resumeTime = rippleDelete ? segment.startTime :
            (currentTime.isNumeric ? currentTime : TimelineEdits.roundedTime(playhead))
        reloadTimeline(url, at: resumeTime)
        return true
    }

    func resetTimeline() {
        guard let url = selection, grade.timeline.hasEdits else { return }
        let originalTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) ?? playhead
        let previousTimeline = grade.timeline
        var next = grade
        next.timeline.reset()
        next.shotGrades.resetAll()
        next.keepTimedItemsInStep(from: previousTimeline, sourceDuration: sourceDurationTime)
        edit("Reset All Cuts", scope: .timeline, grade: next, resetCuts: true)
        selectedTimelineSegment = nil
        if previousTimeline.withoutShotVolumes.hasEdits {
            reloadTimeline(url, at: originalTime)
        }
    }

    func reloadTimeline(_ url: URL, at time: Double) {
        reloadTimeline(url, at: TimelineEdits.roundedTime(time))
    }

    private func reloadTimeline(_ url: URL, at time: CMTime) {
        loadTask?.cancel()
        stopTransport()
        invalidateNavigation()
        // The frame times belong to the file, not to its edits, so an unchanged clip keeps them.
        let file = UnifyFileFingerprint.resolved(url)
        if !timelineLoad.isFinished || file == nil || file != snappedShotSegmentsState.frameTimelineFile {
            timelineLoad.reset()
        }
        queuedSeek = nil
        activeSeek = nil
        lastMomentSkipTarget = nil
        if let endObservation {
            NotificationCenter.default.removeObserver(endObservation)
            self.endObservation = nil
        }
        itemStatusObservation = nil
        transitionMailbox.clear()
        player.replaceCurrentItem(with: nil)
        videoOutput = nil
        lastPixels = nil
        lastFrameTime = nil
        gapFrame = false
        shotPictureTimelineReloaded()
        frameRevision += 1
        duration = grade.timeline.duration(sourceDuration: sourceDuration)
        playhead = min(time.seconds, duration)
        loadVideo(url, startingAt: time)
    }

    /// `hostTime` is when the frame reaches the display (the display link's target timestamp);
    /// nil means now, for on-demand redraws.
    func frame(using engine: GradeEngine, at hostTime: CFTimeInterval? = nil) -> CIImage? {
        guard let videoOutput else { return stillImage ?? provisionalStill }
        let previousRevision = frameRevision
        let time = videoOutput.itemTime(forHostTime: hostTime ?? CACurrentMediaTime())
        let playerTime = time.isNumeric ? time : player.currentTime()
        let previousGap = gapFrame
        let playbackTime = playerTime.isNumeric ? playerTime.seconds : playhead
        // Buffered reverse play keeps its own position while the player stays paused.
        let cursor = if playing && !bufferedPlaybackActive {
            playbackTime
        } else if bufferedPlaybackActive, let reverse = snappedShotSegmentsState.reversePlayback,
                  playhead == reverse.published {
            reverse.position
        } else {
            playhead
        }
        let activeSegments = snappedShotSegments ?? timelineSegments
        let end = retimedCarrier?.duration ?? activeSegments.last?.endTime
        func nudgedTimelineTime(_ base: CMTime) -> CMTime {
            let raw = base + CMTime(value: 1, timescale: 1_000_000_000)
            if let end, Self.isShotTimelineTime(end), end > .zero {
                return min(max(.zero, raw), end)
            }
            return max(.zero, raw)
        }
        let requestedTime: CMTime
        if playing && !bufferedPlaybackActive && playerTime.isNumeric {
            requestedTime = playerTime
        } else if let pendingSeek = queuedSeek?.time ?? activeSeek {
            requestedTime = pendingSeek
        } else if !scrubbing, !bufferedPlaybackActive,
                  let target = shotPictureSeekTarget, Self.isShotTimelineTime(target) {
            requestedTime = target
        } else if !scrubbing, !bufferedPlaybackActive,
                  let shown = currentDisplayedFrameCMTime, abs(shown.seconds - cursor) < 1e-4 {
            requestedTime = shown
        } else if !scrubbing, !bufferedPlaybackActive, Self.isShotTimelineTime(playerTime) {
            requestedTime = (playerTime.hasBeenRounded || playerTime.timescale == 1_000_000_000)
                ? nudgedTimelineTime(playerTime) : playerTime
        } else {
            // Apply +1 ns floor guard when converting Double cursor to CMTime so 30/29.97 fps boundaries
            // never truncate strictly below the exact rational cut/frame timestamp.
            requestedTime = nudgedTimelineTime(TimelineEdits.roundedTime(cursor, scale: 1_000_000_000))
        }
        let retimedTick = retimedCarrier?.steppedTime(from: requestedTime, by: 0)
        let itemTime = retimedTick ?? playerTime
        if let carrier = retimedCarrier {
            gapFrame = carrier.isPictureGap(at: retimedTick ?? requestedTime)
        } else if Self.isShotTimelineTime(requestedTime) {
            gapFrame = TimelineSegment.containing(requestedTime, in: activeSegments)?.isGap == true
        } else {
            gapFrame = TimelineSegment.containing(cursor, in: activeSegments)?.isGap == true
        }
        if previousGap != gapFrame {
            lastPixels = nil
            frameRevision += 1
        }
        let seekPending = activeSeek != nil || queuedSeek != nil
        var copiedFreshFrame = false
        var displayTime = CMTime.invalid
        if gapFrame {
            displayedFrameStamp = nil
            lastFrameTime = retimedTick?.seconds ?? cursor
            shotPictureDisplayedGap()
        } else if !bufferedPlaybackActive, videoOutput.hasNewPixelBuffer(forItemTime: itemTime),
           let pixels = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) {
            lastPixels = pixels
            frameRevision += 1
            copiedFreshFrame = true
            if let retimedTick, !seekPending {
                recordDisplayedFrame(at: retimedTick)
            } else if displayTime.isNumeric {
                recordDisplayedFrame(at: displayTime)
            } else if itemTime.isNumeric, !seekPending {
                recordDisplayedFrame(at: itemTime)
            } else {
                displayedFrameStamp = nil
            }
        }
        if !gapFrame, let retimedTick, !seekPending, lastPixels != nil {
            let current = currentDisplayedFrameCMTime
            let sameFreezeSegment: Bool = {
                guard let current,
                      let currentSeg = TimelineSegment.containing(current, in: activeSegments),
                      let tickSeg = TimelineSegment.containing(retimedTick, in: activeSegments) else {
                    return false
                }
                return currentSeg.isFreeze && currentSeg.id == tickSeg.id
            }()
            if copiedFreshFrame || (playing && !bufferedPlaybackActive) || current == retimedTick || sameFreezeSegment {
                recordDisplayedFrame(at: retimedTick)
            }
        }
        if (gapFrame || frameRevision != previousRevision), let trace = profileSeekWaitingForFrame {
            profileSeekWaitingForFrame = nil
            profilePreviewRequest = max(trace, profilePreviewRequest ?? 0)
            LuttyProfiler.active?.record("seek.frame", trace: trace, since: trace, page: page.automationName)
        }
        let input: InputProfile = (compareMode == nil && activeSectionCompare == .inputProfile) ? .display : grade.input
        if let decodedFrame, decodedFrame.input == input { return decodedFrame.image }
        let image: CIImage
        if gapFrame {
            image = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: sourceSize))
        } else if let lastPixels {
            // Clean aperture and natural size, placed exactly as export places them.
            image = videoGeometry.map { $0.present(lastPixels, using: engine, input: input) }
                ?? engine.videoFrame(lastPixels, orientation: orientation, input: input)
        } else {
            return nil
        }
        decodedFrame = (input, image)
        return image
    }

    func changePreviewSpeed(by steps: Int) {
        let updated = PlaybackRates.forwardStep(from: speed, by: steps)
        if updated != speed { speed = updated }
    }

    func togglePlayback() {
        guard player.currentItem != nil else { return }
        if playing {
            stopTransport()
            invalidateNavigation()
            return
        }
        if page == .generation && showingGenerationJobPreview {
            generation.clearJobPreview()
        }
        invalidateNavigation()
        playing = true
        syncPlaybackActiveWithScheduler()
        if tutorials.run?.source == selection { tutorials.perform(.play) }
        if speed > 0 && playhead >= duration - 0.04,
           moments.playMomentsOnly,
           let firstStart = mergedVisibleMomentFragments.first?.lowerBound {
            lastMomentSkipTarget = firstStart
            playhead = firstStart
            queueSeek(to: TimelineEdits.roundedTime(firstStart), precise: true)
        } else if speed > 0 && playhead >= duration - 0.04 || speed < 0 && playhead <= 0.04 {
            let target = speed > 0 ? 0 : duration
            let revision = navigationRevision
            Task { [weak self] in
                guard let self else { return }
                let boundary = self.grade.timeline.changesPlayback ? nil :
                    try? await self.videoTimeline().steppedTimestamp(from: target, by: 0)
                guard self.playing, self.navigationRevision == revision else { return }
                let time = boundary ?? CMTime(seconds: max(0, target - 1 / self.videoFrameRate), preferredTimescale: 60_000)
                self.playhead = time.seconds
                self.queueSeek(to: time, precise: true)
            }
        } else if moments.playMomentsOnly, speed > 0, let entryTarget = initialMomentPlaybackTarget(from: playhead) {
            lastMomentSkipTarget = entryTarget
            playhead = entryTarget
            queueSeek(to: TimelineEdits.roundedTime(entryTarget), precise: true)
        } else {
            startTransport()
        }
    }

    func stopTransport() {
        let wasBuffered = bufferedPlaybackActive
        publishReversePosition()
        playing = false
        syncPlaybackActiveWithScheduler()
        lastMomentSkipTarget = nil
        steppedPlayback?.cancel()
        steppedPlayback = nil
        transportWatch?.cancel()
        transportWatch = nil
        bufferedPlaybackActive = false
        player.pause()
        if wasBuffered { parkPlayerOnShownFrame() }
        videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
        requestViewerRedraw()
        multiPreviewTransportChanged()
    }

    func startTransport() {
        syncPlaybackActiveWithScheduler()
        // While a seek is in flight or queued the player has not moved yet: Multi's cells would start from the old
        // time. `processSeek` starts the transport again when the seek lands, and the cells start with it.
        defer { if !seeking, queuedSeek == nil { multiPreviewTransportChanged() } }
        let wasBuffered = bufferedPlaybackActive
        publishReversePosition()
        steppedPlayback?.cancel()
        steppedPlayback = nil
        transportWatch?.cancel()
        transportWatch = nil
        bufferedPlaybackActive = false
        guard !scrubbing, !seeking, queuedSeek == nil, let item = player.currentItem else { return }
        shotPictureSeekTarget = nil
        if retimedCarrier != nil, speed < 0 {
            player.pause()
            startSeekLoop(rate: speed)
            return
        }
        let transport = PlaybackTransport.choose(rate: speed, capabilities: PlaybackTransport.Capabilities(item))
        switch transport {
        case .native(let rate):
            if wasBuffered {
                // Buffered reverse never moved the player. Move it to the frame on screen first;
                // processSeek restarts the transport when the seek lands.
                player.pause()
                parkPlayerOnShownFrame()
                return
            }
            player.playImmediately(atRate: rate)
            if rate < 0 { watchNativeReverse(item) }
        case .bufferedReverse(let rate):
            player.pause()
            startBufferedReverse(rate: rate, item: item)
        case .seekLoop(let rate):
            player.pause()
            startSeekLoop(rate: rate)
        }
    }

    /// Brings the playhead up to where buffered reverse play stopped, unless something else has moved it since.
    private func publishReversePosition() {
        guard let reverse = snappedShotSegmentsState.reversePlayback else { return }
        snappedShotSegmentsState.reversePlayback = nil
        if bufferedPlaybackActive, playhead == reverse.published { playhead = reverse.position }
    }

    /// Leaves the paused player on the frame buffered reverse play showed last, so stepping and
    /// forward play continue from the picture the user sees.
    private func parkPlayerOnShownFrame() {
        guard player.currentItem != nil else { return }
        let target = currentDisplayedFrameCMTime ?? TimelineEdits.roundedTime(lastFrameTime ?? playhead, scale: 1_000_000_000)
        queueSeek(to: target, precise: true)
    }

    /// AVPlayer stops at the start of the item in reverse without the end notification forward play sends.
    private func watchNativeReverse(_ item: AVPlayerItem) {
        transportWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !Task.isCancelled, self.playing, self.player.currentItem === item else { return }
                guard self.player.rate == 0, !self.seeking, !self.scrubbing else { continue }
                self.transportWatch = nil
                self.playing = false
                self.syncPlaybackActiveWithScheduler()
                self.playhead = max(0, min(self.duration, self.player.currentTime().seconds))
                self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                self.requestViewerRedraw()
                return
            }
        }
    }

    /// Reverse play for items AVPlayer cannot reverse: decode a window at a time backwards and show
    /// the newest decoded frame at or before the clock's position. The next window decodes while the
    /// current one plays, and `ReverseFrameBuffer` bounds the memory both use.
    private func startBufferedReverse(rate: Double, item: AVPlayerItem) {
        guard let pixelSettings = videoPixelSettings, let prepared = preparedVideo else {
            startSeekLoop(rate: rate)
            return
        }
        bufferedPlaybackActive = true
        let timeline = grade.timeline
        let start = playhead
        snappedShotSegmentsState.reversePlayback = (start, start)
        let end = currentDisplayedFrameCMTime ?? TimelineEdits.roundedTime(lastFrameTime ?? playhead, scale: 1_000_000_000)
        requestViewerRedraw()
        steppedPlayback = Task { [weak self] in
            var pending: Task<ReverseFrameBuffer.Window, Error>?
            defer { pending?.cancel() }
            do {
                let asset = try await timeline.asset(from: prepared.makeAsset())
                let buffer = try await ReverseFrameBuffer(asset: asset, pixelSettings: pixelSettings)
                pending = Task { try await buffer.window(endingAt: end) }
                var queue: [ReverseFrameBuffer.Frame] = []
                var shown: CMTime?
                let clock = ContinuousClock()
                let began = clock.now
                var published = began
                while let self, !Task.isCancelled, self.playing, self.bufferedPlaybackActive,
                      !self.scrubbing, self.player.currentItem === item {
                    let elapsed = began.duration(to: clock.now).components
                    let target = start + rate * (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1.0e18)
                    // Decode further back until a frame at or before the target is queued. Each
                    // window starts the next one at once, so decoding stays a window ahead.
                    while let request = pending, queue.last.map({ $0.time.seconds > target }) ?? true {
                        let window = try await request.value
                        try Task.checkCancellation()
                        queue.append(contentsOf: window.frames)
                        pending = window.nextEnd.map { next in Task { try await buffer.window(endingAt: next) } }
                    }
                    guard !Task.isCancelled, self.playing, self.bufferedPlaybackActive else { return }
                    while queue.count > 1, queue[0].time.seconds > target { queue.removeFirst() }
                    var isNewFrame = false
                    if let frame = queue.first, frame.time != shown {
                        isNewFrame = true
                        if shown == nil { self.succeeded(doing: "play smoothly in reverse") }
                        shown = frame.time
                        self.lastPixels = frame.pixels
                        self.recordDisplayedFrame(at: frame.time)
                        self.frameRevision += 1
                    }
                    if target <= 0 {
                        self.snappedShotSegmentsState.reversePlayback = nil
                        self.playhead = 0
                        self.stopTransport()
                        return
                    }
                    let position = min(self.duration, target)
                    let previous = self.snappedShotSegmentsState.reversePlayback?.published
                    let now = clock.now
                    if isNewFrame || self.playhead != previous || published.duration(to: now) >= .milliseconds(66) {
                        published = now
                        self.playhead = position
                        self.snappedShotSegmentsState.reversePlayback = (position, position)
                    } else {
                        self.snappedShotSegmentsState.reversePlayback?.position = position
                    }
                    try await Task.sleep(for: .milliseconds(8))
                }
                // Ended on its own (paused elsewhere, scrubbed or replaced item): let the output drive the viewer again.
                // A cancelled loop was superseded by code that already set the flag.
                if !Task.isCancelled {
                    self?.publishReversePosition()
                    self?.bufferedPlaybackActive = false
                }
            } catch {
                guard let self, !Task.isCancelled, !(error is CancellationError),
                      self.bufferedPlaybackActive, self.player.currentItem === item else { return }
                // Fall back to timed seeks rather than stopping.
                self.jobs.recordProblem(FailureText(doing: "play smoothly in reverse",
                                                    unaffected: "Lutty steps through the frames instead.", error: error))
                self.status = "Playing in reverse frame by frame, which can look less smooth."
                self.publishReversePosition()
                self.bufferedPlaybackActive = false
                self.player.pause()
                self.startSeekLoop(rate: rate)
            }
        }
    }

    /// Timed seeks for fast forward on items that cannot play fast natively.
    private func startSeekLoop(rate: Double) {
        steppedPlayback = Task { [weak self] in
            let clock = ContinuousClock()
            var anchorTime = self?.playhead ?? 0
            var anchorInstant = clock.now
            while let self, !Task.isCancelled, self.playing, !self.scrubbing {
                let elapsed = anchorInstant.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1.0e18
                var next = anchorTime + rate * seconds
                if rate > 0, self.moments.playMomentsOnly {
                    let fragments = self.mergedVisibleMomentFragments
                    if !fragments.isEmpty {
                        let endTolerance = 0.03
                        let inFragment = fragments.contains { next >= $0.lowerBound - 0.02 && next < $0.upperBound - endTolerance }
                        if !inFragment {
                            if let upcoming = fragments.first(where: { $0.lowerBound > next - 0.02 }) {
                                next = upcoming.lowerBound
                                anchorTime = next
                                anchorInstant = clock.now
                            } else if let last = fragments.last, next >= last.upperBound - endTolerance {
                                self.scrub(to: min(self.duration, last.upperBound), precise: true)
                                self.stopTransport()
                                break
                            }
                        }
                    }
                }
                self.scrub(to: next)
                if next <= 0 && rate < 0 || next >= self.duration && rate > 0 {
                    self.stopTransport()
                    break
                }
                try? await Task.sleep(for: .milliseconds(33))
            }
        }
    }

    func scrub(to seconds: Double, precise: Bool = false) {
        playhead = min(duration, max(0, seconds))
        seek(to: playhead, precise: precise)
        if !playing { requestViewerRedraw() }
    }

    func seek(to seconds: Double, precise: Bool = true) {
        let bounded = min(max(0, seconds), max(0, duration - 0.005))
        queueSeek(to: TimelineEdits.roundedTime(bounded), precise: precise)
    }

    func queueSeek(to time: CMTime, precise: Bool) {
        guard time.isNumeric else { return }
        shotPictureSeekStarted(to: time)
        multiPreviewTransportSeeked(to: time.seconds, precise: precise)
        queuedSeek = (time, precise)
        processSeek()
    }

    func processSeek() {
        guard !seeking, let target = queuedSeek, let item = player.currentItem else { return }
        queuedSeek = nil
        let retimedTick = retimedCarrier?.steppedTime(from: target.time, by: 0)
        let time = retimedTick ?? target.time
        activeSeek = time
        shotPictureSeekStarted(to: time)
        if retimedTick != nil, !playing, !scrubbing { playhead = time.seconds }
        requestViewerRedraw()
        let profile = LuttyProfiler.active
        var sampledTrace: UInt64?
        if let profile {
            let now = DispatchTime.now().uptimeNanoseconds
            if target.precise || now - profileLastSeek >= 250_000_000 {
                profileLastSeek = now
                sampledTrace = profile.begin("seek.start", page: page.automationName,
                                             outcome: target.precise ? "precise" : "approximate")
            }
        }
        let profileTrace = sampledTrace
        let tolerance: CMTime = retimedTick != nil || target.precise ? .zero : CMTime(value: 1, timescale: 20)
        item.seek(to: time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] landed in
            if let profileTrace {
                profile?.record("seek.callback", trace: profileTrace, since: profileTrace,
                                outcome: landed ? "landed" : "interrupted")
            }
            Task { @MainActor in
                guard let self, self.player.currentItem === item else { return }
                self.activeSeek = nil
                if landed {
                    self.profileSeekWaitingForFrame = profileTrace
                }
                self.videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
                self.requestViewerRedraw()
                if self.queuedSeek != nil {
                    self.processSeek()
                } else {
                    self.shotPictureSeekSettled()
                    if landed && self.playing && !self.scrubbing && self.steppedPlayback == nil {
                        self.startTransport()
                    }
                }
            }
        }
    }

    func beginScrubbing() {
        if page == .generation && showingGenerationJobPreview {
            generation.clearJobPreview()
        }
        profileScrub = LuttyProfiler.active?.begin("scrub.press", page: page.automationName)
        invalidateNavigation()
        scrubbing = true
        lastMomentSkipTarget = nil
        shotPictureScrubbingChanged()
        steppedPlayback?.cancel()
        steppedPlayback = nil
        transportWatch?.cancel()
        transportWatch = nil
        publishReversePosition()
        bufferedPlaybackActive = false
        player.pause()
        multiPreviewTransportChanged()
    }

    func endScrubbing(at seconds: Double) {
        if let trace = profileScrub {
            LuttyProfiler.active?.record("scrub.release", trace: trace, since: trace, page: page.automationName)
            profileScrub = nil
        }
        scrubbing = false
        shotPictureScrubbingChanged()
        scrub(to: seconds, precise: true)
        if seconds > 0, seconds < duration, tutorials.run?.source == selection { tutorials.perform(.scrub) }
    }

    func invalidateNavigation() {
        navigationRevision += 1
        stepTask?.cancel()
        stepTask = nil
        accumulatedSteps = 0
        stepPosition = nil
    }

    /// True when the viewer shows the selected still's exact preview, and that has fewer pixels than the file.
    var stillPreviewIsReduced: Bool { !isVideo && stillImage != nil && stillSourceScale < 1 }

    /// The selected still for finding and copying detail: every pixel of a JPEG or HEIF once the viewer has them, or
    /// the preview.
    var detailedStill: CIImage? {
        guard !isRawStill, let entry = fullResolutionStill, entry.url == selection, entry.input == stillInput else { return stillImage }
        return entry.image
    }

    /// The selected still at full resolution, or nil while it is still being set up.
    /// A RAW is lazy: Core Image develops only the region the viewer draws, and keeps it as a
    /// cached intermediate so grade changes do not develop it again. Other photos are decoded once.
    func fullResolutionStillImage() -> CIImage? {
        guard let url = selection, !isVideo else { return nil }
        // Match the lens setting the shown preview was developed with, which a Picture draft can override.
        let lensCorrection = stillLensCorrection ?? grade.geometry.rawLensCorrection
        // Develop like the preview: macOS's RAW rendering, or linear scene light for Lutty's scene rendering.
        let input = stillInput
        if let entry = fullResolutionStill, entry.url == url, entry.lensCorrection == lensCorrection,
           entry.input == input {
            return entry.image
        }
        guard fullResolutionStillTask == nil else { return nil }
        let engine = previewEngine
        // Someone stepping quickly never sees the whole picture at full resolution, and drawing it would hold up the
        // next one.
        let settle = zoom > 1 ? Duration.zero : .milliseconds(350)
        fullResolutionStillTask = Task { [weak self] in
            if settle > .zero { try? await Task.sleep(for: settle) }
            guard !Task.isCancelled else { return }
            let request = Task.detached(priority: .userInitiated) { () -> CIImage? in
                guard let image = try? engine.openDecodedStill(url, lensCorrection: lensCorrection, input: input) else { return nil }
                return url.pathExtension.lowercased() == "arw" ? image.insertingIntermediate(cache: true) : image
            }
            let image = await withTaskCancellationHandler(operation: { await request.value },
                                                          onCancel: { request.cancel() })
            guard let self, !Task.isCancelled else { return }
            self.fullResolutionStillTask = nil
            guard let image, self.selection == url, self.stillInput == input,
                  (self.stillLensCorrection ?? self.grade.geometry.rawLensCorrection) == lensCorrection else { return }
            self.fullResolutionStill = (url, lensCorrection, input, image)
            self.requestViewerRedraw()
        }
        return nil
    }

    private func videoTimeline() async throws -> VideoFrameTimeline {
        let selection = selection
        let timeline = try await timelineLoad.value {
            guard let selection else { throw LuttyError.message("No video is selected.") }
            return try await VideoFrameTimeline.load(from: selection)
        }
        succeeded(doing: "read this clip’s frames")
        return timeline
    }

    /// Say why a split or frame step did nothing, so the user knows to try again.
    private func reportTimelineReadFailure(_ error: Error) {
        report(error, doing: "read this clip’s frames", unaffected: "The clip is unchanged.")
    }

    func step(_ count: Int) {
        let start = stepPosition ?? currentDisplayedFrameCMTime
            ?? TimelineEdits.roundedTime(lastFrameTime ?? playhead, scale: 1_000_000_000)
        stopTransport()
        if let carrier = retimedCarrier {
            let probe = stepPosition ?? (start + CMTime(value: 1, timescale: 1_000_000_000))
            if let sample = carrier.steppedTime(from: probe, by: count) {
                stepPosition = sample
                playhead = sample.seconds
                queueSeek(to: sample, precise: true)
            }
            return
        }
        accumulatedSteps += count
        guard stepTask == nil else { return }
        let revision = navigationRevision
        stepTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.navigationRevision == revision { self.stepTask = nil }
            }
            let timeline: VideoFrameTimeline
            do {
                timeline = try await self.videoTimeline()
            } catch {
                // Steps asked for while the read failed are dropped, so the next click moves exactly its own count.
                if self.navigationRevision == revision {
                    self.accumulatedSteps = 0
                    if !Task.isCancelled { self.reportTimelineReadFailure(error) }
                }
                return
            }
            guard !Task.isCancelled else { return }
            var position = start
            while self.accumulatedSteps != 0, !Task.isCancelled {
                let count = self.accumulatedSteps
                self.accumulatedSteps = 0
                let sample: CMTime?
                if self.grade.timeline.changesPlayback {
                    sample = try? await self.grade.timeline.steppedEditedTime(
                        from: position, by: count, using: timeline
                    )
                } else {
                    sample = try? await timeline.steppedTimestamp(from: position.seconds, by: count)
                }
                guard let sample, !Task.isCancelled, self.navigationRevision == revision else { return }
                position = sample
                self.stepPosition = sample
                self.playhead = sample.seconds
                self.queueSeek(to: sample, precise: true)
            }
        }
    }

    // MARK: Multi preview hooks (plan 56)
    // While the Multi preview shows, the tray's transport also drives the video cells on its page
    // (MultiPreviewPlayback.swift): play, pause and rate, and seeks that move every cell to the same time from its
    // start. Cells are muted unless their speaker routes audio to them; routing audio away from the current file
    // mutes this player. Each hook does nothing while Single shows.

    /// Play, pause, rate or scrubbing changed.
    func multiPreviewTransportChanged() {
        multiPreview.transportChanged()
    }

    /// The transport is moving to `seconds` of the edited timeline.
    func multiPreviewTransportSeeked(to seconds: Double, precise: Bool) {
        multiPreview.transportSeeked(to: seconds, precise: precise)
    }

    // MARK: Play Moments Only (plan 54)

    private var mergedVisibleMomentFragments: [Range<Double>] {
        let raw = momentLaneEntries
            .filter(\.isVisible)
            .flatMap(\.fragments)
            .filter { $0.lowerBound.isFinite && $0.upperBound.isFinite && $0.upperBound > $0.lowerBound }
            .sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<Double>] = []
        for fragment in raw {
            if let last = merged.last, fragment.lowerBound <= last.upperBound + 0.05 {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, fragment.upperBound)
            } else {
                merged.append(fragment)
            }
        }
        return merged
    }

    private func initialMomentPlaybackTarget(from position: Double) -> Double? {
        let fragments = mergedVisibleMomentFragments
        guard !fragments.isEmpty else { return nil }
        if fragments.contains(where: { position >= $0.lowerBound - 0.05 && position < $0.upperBound - 0.05 }) {
            return nil
        }
        if let upcoming = fragments.first(where: { $0.lowerBound > position + 0.02 }) {
            return upcoming.lowerBound
        }
        return fragments[0].lowerBound
    }

    /// While Play Moments Only is enabled during forward playback, skips gaps between visible
    /// moment fragments and pauses cleanly at the end of the final fragment.
    func enforcePlayMomentsOnlyIfNeeded(at position: Double) {
        guard playing, isVideo, speed > 0, moments.playMomentsOnly,
              !scrubbing, !seeking, queuedSeek == nil else { return }
        let fragments = mergedVisibleMomentFragments
        guard !fragments.isEmpty else { return }
        let leadTolerance = max(0.06, 1.5 / max(1, videoFrameRate))
        let endTolerance = 0.03
        if fragments.contains(where: { position >= $0.lowerBound - leadTolerance && position < $0.upperBound - endTolerance }) {
            if let lastTarget = lastMomentSkipTarget, position >= lastTarget - 1e-4 {
                lastMomentSkipTarget = nil
            }
            return
        }
        if let next = fragments.first(where: { $0.lowerBound > position + 0.02 }) {
            let hopWindow = max(0.5, 4.0 / max(1, videoFrameRate))
            if let lastTarget = lastMomentSkipTarget,
               abs(lastTarget - next.lowerBound) < 1e-4,
               next.lowerBound - position <= hopWindow {
                return
            }
            lastMomentSkipTarget = next.lowerBound
            playhead = next.lowerBound
            queueSeek(to: TimelineEdits.roundedTime(next.lowerBound), precise: true)
            return
        }
        if let last = fragments.last, position >= last.upperBound - endTolerance {
            lastMomentSkipTarget = nil
            playhead = min(duration, last.upperBound)
            stopTransport()
        }
    }

    /// The Multi preview plays other cells' audio instead of the current file's.
    var multiPreviewMutesCurrentFile: Bool {
        multiPreview.mutesCurrentFile
    }
}
