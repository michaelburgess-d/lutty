import AppKit
import AVFoundation
import Combine
import Darwin
import ImageIO
import LuttyCore
import SwiftUI
import UniformTypeIdentifiers

/// Video playback: the audio preview tap, timeline sections, transport, seeking,
/// frame stepping and pulling decoded frames for the viewer.
@MainActor
extension Workspace {
    func openAudioTools() {
        guard isVideo else { return }
        page = .audio
    }

    func resetAudioPreview() {
        waveformTask?.cancel()
        audioMixTask?.cancel()
        loudnessAnalysis = nil
        audioPlaybackSession = nil
        audioPlaybackItem = nil
        audioWaveform = nil
        audioChannelCount = 0
        audioLaneStatus = "Reading audio…"
    }

    func loadAudioWaveform(for item: AVPlayerItem) {
        waveformTask?.cancel()
        waveformTask = Task { [weak self, weak item] in
            guard let self, let item else { return }
            do {
                let channels = try await AudioEditing.channelCount(for: item.asset)
                guard !Task.isCancelled, player.currentItem === item else { return }
                audioChannelCount = channels
                if channels == 0 {
                    audioLaneStatus = "No audio track"
                    return
                }
                let waveform = try await AudioEditing.waveform(for: item.asset, bins: 360)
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
        player.isMuted = grade.audio.muted || grade.audio.removed || !(speed > 0 && speed <= 3)
    }

    func refreshAudioMix() {
        updatePlayerMute()
        audioMixTask?.cancel()
        guard let item = player.currentItem else { return }
        let asset = item.asset
        let source = AudioEditing.PlaybackSource(asset)
        let edits = grade.audio
        let cachedAnalysis = edits.normalizeLoudness
            ? loudnessAnalysis.flatMap { $0.matches(asset, edits: edits) ? $0 : nil }
            : nil

        // RNNoise and Apple Sound Isolation set the chain's latency, so turning one on for the
        // first time builds a new session instead of updating this one in place.
        let currentSession = audioPlaybackItem === item ? audioPlaybackSession : nil
        let existingSession = currentSession?.update(edits: edits, analysis: cachedAnalysis) == true ? currentSession : nil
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
                    let built = try await AudioEditing.playbackSession(
                        for: source, edits: initialEdits, analysis: cachedAnalysis
                    )
                    guard !Task.isCancelled, player.currentItem === item else { return }
                    item.audioMix = built?.mix
                    audioPlaybackItem = item
                    audioPlaybackSession = built?.session
                    guard let built else { return }
                    session = built.session
                }
                guard needsAnalysis else { return }
                try await Task.sleep(for: .milliseconds(80))
                let analysis = try await AudioEditing.measureLoudness(for: source, edits: edits)
                guard !Task.isCancelled, player.currentItem === item else { return }
                loudnessAnalysis = analysis
                session.update(edits: edits, analysis: analysis)
            } catch {
                guard !Task.isCancelled, player.currentItem === item else { return }
                status = "Audio preview: \(error.localizedDescription)"
            }
        }
    }

    func gapGrade(from grade: Grade) -> Grade {
        var result = Grade()
        result.crop = grade.crop
        result.cropRectangle = grade.cropRectangle
        result.customCropRatio = grade.customCropRatio
        result.geometry = grade.geometry
        result.textOverlays = grade.textOverlays
        return result
    }

    var canDeleteTimelineSegment: Bool {
        let segments = timelineSegments
        guard let selected = segments.first(where: { $0.id == selectedTimelineSegment }) else { return false }
        return selected.isGap ? rippleDelete : segments.filter { !$0.isGap }.count > 1
    }

    var rippleDelete: Bool {
        get { UserDefaults.standard.object(forKey: "rippleDelete") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "rippleDelete")
            grade.timeline.rippleDelete = newValue
        }
    }

    func selectTimelineSegment(_ segment: TimelineSegment) {
        NSApp.keyWindow?.makeFirstResponder(nil)
        selectedTimelineSegment = segment.id
        scrub(to: segment.start, precise: true)
    }

    func splitTimeline() { splitTimeline(at: playhead) }

    func splitTimeline(at seconds: Double) {
        guard let selected = selection, isVideo, seconds > 0, seconds < duration else { return }
        let cuts = grade.timeline
        let revision = navigationRevision
        Task { [weak self] in
            guard let self else { return }
            var updatedCuts = cuts
            guard let frames = try? await videoTimeline(),
                  let split = try? await updatedCuts.split(at: seconds, using: frames),
                  selection == selected, grade.timeline == cuts, navigationRevision == revision else { return }
            var next = grade
            next.timeline = updatedCuts
            edit("Split Section", scope: .timeline, grade: next)
            if tutorials.run?.source == selected { tutorials.perform(.split) }
            selectedTimelineSegment = split.id
            playhead = split.time.seconds
            queueSeek(to: split.time, precise: true)
        }
    }

    func deleteTimelineSegment() {
        if let selectedTimelineSegment { deleteTimelineSegment(selectedTimelineSegment) }
    }

    func deleteTimelineSegment(_ id: UUID) {
        guard let url = selection, let segment = timelineSegments.first(where: { $0.id == id }) else { return }
        var next = grade
        next.timeline.rippleDelete = rippleDelete
        guard next.timeline.delete(segmentID: id, sourceDuration: sourceDuration) else { return }
        edit(segment.isGap ? "Close Gap" : "Delete Section", scope: .timeline, grade: next)
        selectedTimelineSegment = nil
        let currentTime = queuedSeek?.time ?? activeSeek ?? player.currentTime()
        let resumeTime = rippleDelete ? segment.startTime :
            (currentTime.isNumeric ? currentTime : TimelineEdits.roundedTime(playhead))
        reloadTimeline(url, at: resumeTime)
    }

    func resetTimeline() {
        guard let url = selection, grade.timeline.hasEdits else { return }
        let originalTime = grade.timeline.sourceTime(at: playhead, sourceDuration: sourceDuration) ?? playhead
        var next = grade
        next.timeline.reset()
        edit("Reset All Cuts", scope: .timeline, grade: next, resetCuts: true)
        selectedTimelineSegment = nil
        reloadTimeline(url, at: originalTime)
    }

    func reloadTimeline(_ url: URL, at time: Double) {
        reloadTimeline(url, at: TimelineEdits.roundedTime(time))
    }

    private func reloadTimeline(_ url: URL, at time: CMTime) {
        loadTask?.cancel()
        stopTransport()
        invalidateNavigation()
        timelineTask?.cancel()
        timelineTask = nil
        queuedSeek = nil
        activeSeek = nil
        if let endObservation {
            NotificationCenter.default.removeObserver(endObservation)
            self.endObservation = nil
        }
        itemStatusObservation = nil
        player.replaceCurrentItem(with: nil)
        videoOutput = nil
        lastPixels = nil
        lastFrameTime = nil
        gapFrame = false
        frameRevision += 1
        duration = grade.timeline.duration(sourceDuration: sourceDuration)
        playhead = min(time.seconds, duration)
        loadVideo(url, startingAt: time)
    }

    func frame(using engine: GradeEngine) -> CIImage? {
        guard let videoOutput else { return stillImage }
        let previousRevision = frameRevision
        let time = videoOutput.itemTime(forHostTime: CACurrentMediaTime())
        let itemTime = time.isNumeric ? time : player.currentTime()
        let previousGap = gapFrame
        let playbackTime = itemTime.isNumeric ? itemTime.seconds : playhead
        let cursor = playing ? playbackTime : playhead
        gapFrame = TimelineSegment.containing(cursor, in: timelineSegments)?.isGap == true
        if previousGap != gapFrame {
            lastPixels = nil
            frameRevision += 1
        }
        var displayTime = CMTime.invalid
        if gapFrame {
            lastFrameTime = cursor
        } else if videoOutput.hasNewPixelBuffer(forItemTime: itemTime),
           let pixels = videoOutput.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: &displayTime) {
            lastPixels = pixels
            frameRevision += 1
            if displayTime.isNumeric { lastFrameTime = displayTime.seconds }
        }
        if (gapFrame || frameRevision != previousRevision), let trace = profileSeekWaitingForFrame {
            profileSeekWaitingForFrame = nil
            profilePreviewRequest = max(trace, profilePreviewRequest ?? 0)
            LuttyProfiler.active?.record("seek.frame", trace: trace, since: trace, page: page.automationName)
        }
        let input = grade.input
        if let decodedFrame, decodedFrame.input == input { return decodedFrame.image }
        let image: CIImage
        if gapFrame {
            image = CIImage(color: .black).cropped(to: CGRect(origin: .zero, size: sourceSize))
        } else if let lastPixels {
            image = engine.videoFrame(lastPixels, orientation: orientation, input: input)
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
        invalidateNavigation()
        playing = true
        if tutorials.run?.source == selection { tutorials.perform(.play) }
        if speed > 0 && playhead >= duration - 0.04 || speed < 0 && playhead <= 0.04 {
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
        } else {
            startTransport()
        }
    }

    func stopTransport() {
        playing = false
        steppedPlayback?.cancel()
        steppedPlayback = nil
        player.pause()
        videoOutput?.requestNotificationOfMediaDataChange(withAdvanceInterval: 0)
        requestViewerRedraw()
    }

    func startTransport() {
        steppedPlayback?.cancel()
        steppedPlayback = nil
        guard !scrubbing, !seeking, queuedSeek == nil else { return }
        if speed > 0 && speed <= 3 {
            player.playImmediately(atRate: Float(speed))
            return
        }
        player.pause()
        let start = playhead
        let rate = speed
        steppedPlayback = Task { [weak self] in
            let clock = ContinuousClock()
            let began = clock.now
            while let self, !Task.isCancelled, self.playing, !self.scrubbing {
                let elapsed = began.duration(to: clock.now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1.0e18
                let next = start + rate * seconds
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
        queuedSeek = (time, precise)
        processSeek()
    }

    func processSeek() {
        guard !seeking, let target = queuedSeek, let item = player.currentItem else { return }
        queuedSeek = nil
        activeSeek = target.time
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
        let tolerance: CMTime = target.precise ? .zero : CMTime(value: 1, timescale: 20)
        item.seek(to: target.time, toleranceBefore: tolerance, toleranceAfter: tolerance) { [weak self] landed in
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
                } else if landed && self.playing && !self.scrubbing && self.steppedPlayback == nil {
                    self.startTransport()
                }
            }
        }
    }

    func beginScrubbing() {
        profileScrub = LuttyProfiler.active?.begin("scrub.press", page: page.automationName)
        invalidateNavigation()
        scrubbing = true
        steppedPlayback?.cancel()
        steppedPlayback = nil
        player.pause()
    }

    func endScrubbing(at seconds: Double) {
        if let trace = profileScrub {
            LuttyProfiler.active?.record("scrub.release", trace: trace, since: trace, page: page.automationName)
            profileScrub = nil
        }
        scrubbing = false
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

    private func videoTimeline() async throws -> VideoFrameTimeline {
        if let timelineTask { return try await timelineTask.value }
        guard let selection else { throw LuttyError.message("No video is selected.") }
        let request = Task { try await VideoFrameTimeline.load(from: selection) }
        timelineTask = request
        return try await request.value
    }

    func step(_ count: Int) {
        let start = stepPosition ?? TimelineEdits.roundedTime(lastFrameTime ?? playhead, scale: 1_000_000_000)
        stopTransport()
        accumulatedSteps += count
        guard stepTask == nil else { return }
        let revision = navigationRevision
        stepTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.navigationRevision == revision { self.stepTask = nil }
            }
            guard let timeline = try? await self.videoTimeline(), !Task.isCancelled else { return }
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
}
