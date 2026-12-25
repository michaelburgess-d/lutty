@preconcurrency import AVFoundation
import Foundation
import LuttyComposite
import LuttyCore

/// Plays the sound of Composite sources that have edits.
///
/// The picture players read the original files and jump at each cut, so they play no adjustments, shot volumes, Silent
/// shots or transitions. Here each edited source has a sound-only player on its edited clock, with the processing its
/// export uses, and its picture player stays silent.
@MainActor
final class CompositeEditedSoundPlayer {
    /// What the sound is made from. Any change, including to a transition, makes it again.
    private struct Request: Equatable {
        let url: URL
        let timeMap: TimelineTimeMap?
        var audioEdits: AudioEdits

        /// Whether only the manual gain differs, which a playing sound can change in place.
        func differsOnlyInGain(from other: Self) -> Bool {
            var same = self
            same.audioEdits.gainDB = other.audioEdits.gainDB
            return same == other
        }
    }

    @MainActor
    private final class Voice {
        var request: Request
        var loading: Task<Void, Never>?
        var isPreparing = true
        /// Whether this is the sound to hear, even when its shots are all Silent and there is nothing to play.
        var isReady = false
        var failure: String?
        var sound: CompositeEditedSound?
        var player: AVPlayer?
        /// Counts seeks, so only the newest one ends the wait.
        var seeks = 0
        var isSeeking = false
        /// How long the last seek took, so the next one can aim that far ahead of the moving clock.
        var seekSeconds = 0.0
        /// Corrections wait until then: a player settles for a moment after a seek, and correcting it again at once
        /// would never let it catch up.
        var settlesAt = ContinuousClock.now

        init(_ request: Request) { self.request = request }

        deinit { loading?.cancel() }

        func tearDown() {
            loading?.cancel()
            loading = nil
            player?.pause()
            player?.replaceCurrentItem(with: nil)
            player = nil
            sound = nil
        }
    }

    /// Called when a source's sound is ready.
    var onReady: (() -> Void)?
    /// Called when `failure` may have changed.
    var onFailureChange: (() -> Void)?
    /// Called when `isPreparing` may have changed.
    var onPreparingChange: (() -> Void)?
    /// Whether a source still plays its original sound because its edited sound isn't ready.
    var isPreparing: Bool { voices.values.contains(where: \.isPreparing) }
    /// The words to show when the sound of a source playing now can't be made.
    var failure: String? { voices.sorted { $0.key < $1.key }.lazy.compactMap(\.value.failure).first }
    private var voices: [String: Voice] = [:]

    func update(voices planned: [CompositePlannedAudioVoice], urls: [String: URL]) {
        var requests: [String: Request] = [:]
        for voice in planned {
            guard CompositeEditedSound.isNeeded(timeMap: voice.timeMap, audioEdits: voice.audioEdits, baseGain: voice.baseGain),
                  let url = urls[voice.sourceID] else { continue }
            requests[voice.sourceID] = Request(
                url: url, timeMap: voice.timeMap,
                audioEdits: CompositeEditedSound.previewEdits(voice.audioEdits, baseGain: voice.baseGain))
        }
        for (id, voice) in voices where requests[id] != voice.request {
            if let request = requests[id], request.differsOnlyInGain(from: voice.request), let sound = voice.sound,
               sound.updateGain(edits: request.audioEdits, timeMap: request.timeMap) {
                voice.request = request
                continue
            }
            voice.tearDown()
            voices[id] = nil
        }
        for (id, request) in requests where voices[id] == nil {
            let voice = Voice(request)
            voices[id] = voice
            voice.loading = Task { [weak self, weak voice] in
                defer {
                    if !Task.isCancelled {
                        voice?.isPreparing = false
                        self?.onPreparingChange?()
                    }
                }
                do {
                    let sound = try await CompositeEditedSound.load(
                        url: request.url, timeMap: request.timeMap, audioEdits: request.audioEdits)
                    guard !Task.isCancelled, let self, let voice else { return }
                    voice.isReady = true
                    guard let sound else {
                        self.onReady?()
                        return
                    }
                    let item = AVPlayerItem(asset: sound.composition)
                    item.audioTimePitchAlgorithm = .spectral
                    item.audioMix = sound.mix
                    let player = AVPlayer(playerItem: item)
                    player.actionAtItemEnd = .pause
                    player.automaticallyWaitsToMinimizeStalling = false
                    voice.sound = sound
                    voice.player = player
                    self.onReady?()
                } catch {
                    guard !Task.isCancelled, let self, let voice else { return }
                    self.report(error, for: voice)
                }
            }
        }
        onPreparingChange?()
        onFailureChange?()
    }

    private func report(_ error: Error, for voice: Voice) {
        voice.failure = FailureText(doing: "play the edited sound of \(voice.request.url.lastPathComponent)", error: error).text
        onFailureChange?()
    }

    /// Whether this source is heard here, so its picture player must be silent.
    func carries(_ sourceID: String) -> Bool { voices[sourceID]?.isReady == true }

    func play(_ planned: [CompositePlannedAudioVoice], at masterSeconds: Double, rate: Double, forceSeek: Bool) {
        guard !voices.isEmpty else { return }
        for plan in planned {
            guard let voice = voices[plan.sourceID], let player = voice.player, let sound = voice.sound else { continue }
            let target = masterSeconds - plan.masterOffset.seconds
            guard target >= 0, target < min(sound.end, plan.editedDuration).seconds else {
                if player.rate != 0 { player.pause() }
                continue
            }
            if voice.failure == nil, let issue = sound.session.issue { report(LuttyError.message(issue), for: voice) }
            // A level over 100% is in the sound already.
            player.volume = plan.previewVolume(atMasterTime: masterSeconds, baseGain: min(1, plan.baseGain))
            let playerRate = Float(rate.isFinite && rate > 0 ? rate : 1)
            let position = player.currentTime().seconds
            let began = ContinuousClock.now
            if forceSeek || !voice.isSeeking && began >= voice.settlesAt && !(abs(position - target) <= 0.14) {
                voice.isSeeking = true
                voice.seeks += 1
                let seek = voice.seeks
                let ahead = min(target + voice.seekSeconds * Double(playerRate), sound.end.seconds)
                player.seek(to: TimelineEdits.roundedTime(ahead), toleranceBefore: .zero, toleranceAfter: .zero) { [weak voice] _ in
                    let ended = ContinuousClock.now
                    Task { @MainActor [weak voice] in
                        guard let voice, voice.seeks == seek else { return }
                        voice.isSeeking = false
                        voice.seekSeconds = min(0.5, (ended - began) / Duration.seconds(1))
                        voice.settlesAt = ended + .milliseconds(500)
                    }
                }
            }
            if player.rate != playerRate { player.rate = playerRate }
        }
    }

    func pause() {
        for voice in voices.values where voice.player?.rate != 0 { voice.player?.pause() }
    }

    func tearDown() {
        for voice in voices.values { voice.tearDown() }
        voices = [:]
        onPreparingChange?()
        onFailureChange?()
    }
}

extension CompositePlannedAudioVoice {
    /// The composition's level for this voice. A player can't go above the file's own level.
    func previewVolume(atMasterTime masterSeconds: Double, baseGain: Double? = nil) -> Float {
        Float(min(1, max(0, CompositionAudioVoice.evaluateEffectiveGain(
            atMasterTime: masterSeconds,
            voiceStartSeconds: masterOffset.seconds,
            editedDurationSeconds: editedDuration.seconds,
            baseGain: baseGain ?? self.baseGain,
            gainEnvelope: gainEnvelope,
            fadeInDuration: fadeInDuration,
            fadeOutDuration: fadeOutDuration
        ))))
    }
}
