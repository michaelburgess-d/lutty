import AppKit
import AVFoundation
import Combine
import CoreMedia
import Darwin
import LuttyCore
import os
import SwiftUI
import UniformTypeIdentifiers
import LuttyRecord
import LuttyComposite
import LuttyProject

/// UI titles, shortcuts, and descriptions for `LuttyCore.RecordSection` (plan 82).
extension RecordSection {
    var title: String {
        switch self {
        case .capture: "Capture"
        case .composite: "Composite"
        case .stream: "Stream"
        }
    }

    var detail: String {
        switch self {
        case .capture: "Choose a camera, microphone and screen, then record them as separate, synced files."
        case .composite: "Arrange your recordings with layouts, switch between them, add title cards and export one video."
        case .stream: "Show your composition live on a virtual display or monitor you can share into any video call."
        }
    }
}

/// Attachment slot targets for Capture & Stream media assignment (`MediaSelector` `.recordAttachments`).
enum RecordAttachmentSlot: String, CaseIterable, Equatable, Sendable {
    case background
    case content1
    case content2
    case overlay

    var title: String {
        switch self {
        case .background: "Background"
        case .content1: "Content 1"
        case .content2: "Content 2"
        case .overlay: "Image Overlay"
        }
    }
}

/// Where a recording is. Recording is not an edit, so none of this is undoable.
enum RecordPhase: Equatable {
    /// Setting up. The camera preview and microphone meter run while the Capture stage is on screen.
    case idle
    /// Asking for camera, microphone or screen permission before the countdown.
    case preparing
    /// The 3-second countdown, cancelable.
    case countdown(Int)
    /// The streams are starting together.
    case starting
    case recording
    /// The streams have stopped and the files are being finished.
    case finalising
    /// The take's summary and player.
    case review

    /// Pure lifecycle phase kind shared with `PreviewLayout` and `ShortcutContext`.
    var kind: RecordPhaseKind {
        switch self {
        case .idle: .idle
        case .preparing, .countdown, .starting: .countdown
        case .recording: .recording
        case .finalising: .finalising
        case .review: .review
        }
    }
}

/// Isolated playback controller for `Record › Capture › Review` so 30 Hz playhead updates only
/// invalidate the Review transport bar and cue strip without re-rendering `RecordWorkspace`.
@MainActor
final class RecordReviewPlaybackController: ObservableObject {
    @Published private(set) var isPlaying = false {
        didSet {
            if oldValue != isPlaying {
                AnalysisPlaybackTracker.shared.setActive(isPlaying, for: .recordReview(ObjectIdentifier(self)))
            }
        }
    }
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var playbackRate: Double = 1.0
    @Published private(set) var isLoaded = false

    static let speedSteps: [Double] = [0.5, 1.0, 1.25, 1.5, 2.0]

    private final class TeardownBox: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private weak var player: AVPlayer?
        private var timeObserver: Any?
        private var endObserver: NSObjectProtocol?
        private var durationTask: Task<Void, Never>?
        private var reverseShuttleTask: Task<Void, Never>?

        func store(player: AVPlayer?, timeObserver: Any?, endObserver: NSObjectProtocol?) {
            lock.lock()
            self.player = player
            self.timeObserver = timeObserver
            self.endObserver = endObserver
            lock.unlock()
        }

        func setDurationTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = durationTask
            durationTask = task
            lock.unlock()
            previous?.cancel()
        }

        func setReverseShuttleTask(_ task: Task<Void, Never>?) {
            lock.lock()
            let previous = reverseShuttleTask
            reverseShuttleTask = task
            lock.unlock()
            previous?.cancel()
        }

        func tearDown() {
            lock.lock()
            let existingPlayer = player
            let existingTimeObserver = timeObserver
            let existingEndObserver = endObserver
            let existingTask = durationTask
            let existingReverseTask = reverseShuttleTask
            player = nil
            timeObserver = nil
            endObserver = nil
            durationTask = nil
            reverseShuttleTask = nil
            lock.unlock()

            existingTask?.cancel()
            existingReverseTask?.cancel()
            if let existingEndObserver {
                NotificationCenter.default.removeObserver(existingEndObserver)
            }
            if let existingPlayer, let existingTimeObserver {
                if Thread.isMainThread {
                    existingPlayer.removeTimeObserver(existingTimeObserver)
                } else {
                    DispatchQueue.main.async {
                        existingPlayer.removeTimeObserver(existingTimeObserver)
                    }
                }
            }
        }
    }

    private weak var player: AVPlayer?
    private let teardownBox = TeardownBox()
    private var attachGeneration: UInt64 = 0
    private var frameDuration: Double = 1.0 / 30.0
    private var isReverseShuttling = false

    deinit {
        let id = ObjectIdentifier(self)
        Task { @MainActor in
            AnalysisPlaybackTracker.shared.setActive(false, for: .recordReview(id))
        }
        teardownBox.tearDown()
    }

    func attach(_ newPlayer: AVPlayer?) {
        attachGeneration &+= 1
        let generation = attachGeneration
        isReverseShuttling = false
        teardownBox.tearDown()
        player = newPlayer
        isPlaying = false
        currentTime = 0
        duration = 0
        playbackRate = 1.0
        frameDuration = 1.0 / 30.0
        isLoaded = newPlayer != nil

        guard let newPlayer else { return }

        if let itemDuration = newPlayer.currentItem?.duration,
           itemDuration.isNumeric, itemDuration.seconds.isFinite, itemDuration.seconds > 0 {
            duration = itemDuration.seconds
        }

        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        let timeToken = newPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.player === newPlayer else { return }
                let secs = time.seconds
                if secs.isFinite, secs >= 0, abs(self.currentTime - secs) > 0.0005 {
                    self.currentTime = secs
                }
                if let itemDur = newPlayer.currentItem?.duration,
                   itemDur.isNumeric, itemDur.seconds.isFinite, itemDur.seconds > 0,
                   abs(self.duration - itemDur.seconds) > 0.01 {
                    self.duration = itemDur.seconds
                }
                let playingNow = abs(newPlayer.rate) > 0.001 || self.isReverseShuttling
                if self.isPlaying != playingNow {
                    self.isPlaying = playingNow
                }
            }
        }

        let endToken = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: newPlayer.currentItem,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.player === newPlayer else { return }
                self.stopReverseShuttle()
                self.isPlaying = false
                if self.duration > 0 {
                    self.currentTime = self.duration
                }
            }
        }

        teardownBox.store(player: newPlayer, timeObserver: timeToken, endObserver: endToken)

        if let asset = newPlayer.currentItem?.asset {
            let task = Task { [weak self] in
                let loaded = try? await asset.load(.duration)
                var nominalFPS: Float? = nil
                if let tracks = try? await asset.loadTracks(withMediaType: .video),
                   let firstTrack = tracks.first {
                    nominalFPS = try? await firstTrack.load(.nominalFrameRate)
                }
                guard !Task.isCancelled, let self, self.attachGeneration == generation else { return }
                if let loaded, loaded.isNumeric, loaded.seconds.isFinite, loaded.seconds > 0 {
                    self.duration = loaded.seconds
                }
                if let fps = nominalFPS, fps.isFinite, fps > 0 {
                    self.frameDuration = 1.0 / Double(fps)
                }
            }
            teardownBox.setDurationTask(task)
        }
    }

    func togglePlayback() {
        if isPlaying { pause() } else { play() }
    }

    func play() {
        let targetRate = playbackRate == 0 ? 1.0 : playbackRate
        applyPlaybackRate(targetRate, startPlayback: true)
    }

    func pause() {
        stopReverseShuttle()
        guard let player else {
            isPlaying = false
            return
        }
        player.pause()
        isPlaying = false
    }

    func stop() {
        pause()
        playbackRate = 1.0
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let upper = duration > 0 ? duration : max(0, seconds)
        let clamped = seconds.isFinite ? min(max(0, seconds), upper) : 0
        currentTime = clamped
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stepFrames(_ delta: Int) {
        guard let player, delta != 0 else { return }
        pause()
        if let item = player.currentItem, (delta > 0 ? item.canStepForward : item.canStepBackward) {
            item.step(byCount: delta)
            let secs = player.currentTime().seconds
            if secs.isFinite, secs >= 0 {
                currentTime = secs
            }
        } else {
            seek(to: currentTime + Double(delta) * frameDuration)
        }
    }

    func setSpeed(_ rate: Double) {
        guard rate.isFinite, rate != 0 else { return }
        applyPlaybackRate(rate, startPlayback: isPlaying)
    }

    func changeSpeed(by steps: Int) {
        let currentAbs = abs(playbackRate)
        let closestIndex = Self.speedSteps.enumerated().min {
            abs($0.element - currentAbs) < abs($1.element - currentAbs)
        }?.offset ?? 1
        let nextIndex = min(Self.speedSteps.count - 1, max(0, closestIndex + steps))
        let sign = playbackRate < 0 ? -1.0 : 1.0
        setSpeed(sign * Self.speedSteps[nextIndex])
    }

    func shuttle(direction: Double, fast: Bool) {
        guard player != nil else { return }
        let rates = fast ? [4.0, 8.0] : [1.0, 1.5, 2.0, 3.0]
        let current = isPlaying ? (playbackRate * direction) : 0
        let nextMagnitude = rates.first { $0 > current + 0.01 } ?? rates[0]
        let signedRate = direction * nextMagnitude
        applyPlaybackRate(signedRate, startPlayback: true)
    }

    private func canPlayNatively(item: AVPlayerItem?, rate: Double) -> Bool {
        guard let item else { return false }
        if rate < 0 {
            if rate < -1.0 { return item.canPlayFastReverse }
            if rate > -1.0 { return item.canPlaySlowReverse }
            return item.canPlayReverse
        } else {
            if rate > 1.0 { return item.canPlayFastForward }
            if rate < 1.0 { return item.canPlaySlowForward }
            return true
        }
    }

    private func applyPlaybackRate(_ rate: Double, startPlayback: Bool) {
        guard let player else {
            stopReverseShuttle()
            isPlaying = false
            return
        }
        stopReverseShuttle()
        if startPlayback {
            if rate < 0 && currentTime <= 0.02 && duration > 0 {
                seek(to: duration)
            } else if rate > 0 && duration > 0 && currentTime >= duration - 0.02 {
                seek(to: 0)
            }
        }
        if rate < 0 {
            playbackRate = rate
            guard startPlayback else { return }
            if canPlayNatively(item: player.currentItem, rate: rate) {
                player.rate = Float(rate)
                let nativeActive = abs(player.rate) > 0.001
                if nativeActive {
                    isPlaying = true
                } else {
                    startReverseShuttle(rate: rate)
                }
            } else {
                startReverseShuttle(rate: rate)
            }
        } else {
            let effectiveRate = canPlayNatively(item: player.currentItem, rate: rate) ? rate : 1.0
            playbackRate = effectiveRate
            guard startPlayback else { return }
            player.rate = Float(effectiveRate)
            isPlaying = abs(player.rate) > 0.001
        }
    }

    private func stopReverseShuttle() {
        teardownBox.setReverseShuttleTask(nil)
        isReverseShuttling = false
    }

    private func startReverseShuttle(rate: Double) {
        guard let player else {
            isPlaying = false
            return
        }
        player.pause()
        isReverseShuttling = true
        isPlaying = true
        let generation = attachGeneration
        let tolerance = CMTime(seconds: 0.04, preferredTimescale: 600)
        let task = Task { @MainActor [weak self] in
            var lastTick = CFAbsoluteTimeGetCurrent()
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled,
                      let self,
                      self.attachGeneration == generation,
                      self.isReverseShuttling,
                      let activePlayer = self.player else {
                    return
                }
                let now = CFAbsoluteTimeGetCurrent()
                let dt = min(0.1, max(0.0, now - lastTick))
                lastTick = now
                let nextTime = self.currentTime + rate * dt
                if nextTime <= 0 {
                    self.seek(to: 0)
                    self.stopReverseShuttle()
                    self.isPlaying = false
                    return
                }
                self.currentTime = nextTime
                let cmTime = CMTime(seconds: nextTime, preferredTimescale: 600)
                activePlayer.seek(to: cmTime, toleranceBefore: tolerance, toleranceAfter: tolerance) { _ in }
            }
        }
        teardownBox.setReverseShuttleTask(task)
    }
}

/// An unfinished (`.inProgress`) take found in the sessions folder that can be recovered.
struct RecordUnfinishedTake: Identifiable, Equatable, Sendable {
    var id: String { takeDirectory.path }
    let takeDirectory: URL
    let name: String
    let takeNumber: Int
    let sessionFolderName: String
    var startedAt: Date?

    /// For example "Talk, take 3".
    var title: String { "\(name), take \(takeNumber)" }
}

/// Blocking reason shown as a tappable link in the Capture readiness header (UX-109).
struct RecordBlockingReason: Equatable, Sendable {
    let message: String
    let targetSectionID: String
    let targetSectionName: String

    var linkLabel: String { "\(message) — \(targetSectionName)" }
}

extension RecordRecentScreenTarget {
    var selection: RecordScreenSelection { RecordScreenSelection(saved: savedValue) }
}

/// Per-device Capture preferences (`Channels` per mic, `HDR (HLG)` per camera, recent screen targets,
/// and first-take completion state) stored in `UserDefaults` so they persist without touching shared Settings files.
@MainActor
enum RecordDevicePreferenceStore {
    private static let micChannelKey = "LuttyRecordMicChannelModes.v1"
    private static let cameraHDRKey = "LuttyRecordCameraHDRByDevice.v1"
    private static let completedTakeKey = "LuttyRecordHasCompletedTake.v1"

    /// Names of the devices seen before, so a missing one can be named. Only Lutty writes them, so they are read once.
    private(set) static var deviceNames =
        (UserDefaults.standard.dictionary(forKey: CaptureChoices.deviceNamesKey) as? [String: String]) ?? [:]

    static func rememberDeviceNames(_ devices: [RecordCaptureDeviceDescriptor]) {
        let known = deviceNames
        var names = known
        for device in devices { names[device.id] = device.name }
        guard names != known else { return }
        deviceNames = names
        UserDefaults.standard.set(names, forKey: CaptureChoices.deviceNamesKey)
    }

    static func microphoneChannelMode(for deviceID: String?) -> RecordMicrophoneChannelMode {
        guard let deviceID,
              let dict = UserDefaults.standard.dictionary(forKey: micChannelKey) as? [String: String],
              let raw = dict[deviceID],
              let mode = RecordMicrophoneChannelMode(rawValue: raw) else {
            return .monoMix
        }
        return mode
    }

    static func setMicrophoneChannelMode(_ mode: RecordMicrophoneChannelMode, for deviceID: String?) {
        guard let deviceID else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: micChannelKey) as? [String: String]) ?? [:]
        dict[deviceID] = mode.rawValue
        UserDefaults.standard.set(dict, forKey: micChannelKey)
    }

    static func cameraHDR(for deviceID: String?) -> Bool {
        guard let deviceID,
              let dict = UserDefaults.standard.dictionary(forKey: cameraHDRKey) as? [String: Bool],
              let value = dict[deviceID] else {
            return false
        }
        return value
    }

    static func setCameraHDR(_ enabled: Bool, for deviceID: String?) {
        guard let deviceID else { return }
        var dict = (UserDefaults.standard.dictionary(forKey: cameraHDRKey) as? [String: Bool]) ?? [:]
        dict[deviceID] = enabled
        UserDefaults.standard.set(dict, forKey: cameraHDRKey)
    }

    private(set) static var recentScreens: [RecordRecentScreenTarget] = {
        guard let data = UserDefaults.standard.data(forKey: CaptureChoices.recentScreensKey),
              let decoded = try? JSONDecoder().decode([RecordRecentScreenTarget].self, from: data) else {
            return []
        }
        return Array(decoded.prefix(3))
    }()

    static func recordRecentScreen(_ target: RecordRecentScreenTarget) -> [RecordRecentScreenTarget] {
        var list = recentScreens.filter { $0.savedValue != target.savedValue }
        list.insert(target, at: 0)
        if list.count > 3 { list = Array(list.prefix(3)) }
        if let encoded = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(encoded, forKey: CaptureChoices.recentScreensKey)
        }
        recentScreens = list
        return list
    }

    static var hasCompletedTake: Bool {
        get { UserDefaults.standard.bool(forKey: completedTakeKey) }
        set { UserDefaults.standard.set(newValue, forKey: completedTakeKey) }
    }
}

/// Producer-side audio meter throttle (20 Hz / 50 ms) that coalesces readings synchronously on the
/// capture callback thread before hopping to `@MainActor`. Preserves peak levels across coalesced
/// callbacks and forwards clipping transitions immediately.
final class RecordAudioMeterThrottle: Sendable {
    private struct State: Sendable {
        var lastDeliveredHostNS: Int64 = .min
        var lastWasClipping = false
        var pendingPeakLinear: Float = 0
        var pendingPeakDBFS: Float = RecordAudioMeterReading.silenceFloorDBFS
        var pendingRMSLinear: Float = 0
        var pendingRMSDBFS: Float = RecordAudioMeterReading.silenceFloorDBFS
        var pendingLeftPeakDBFS: Float?
        var pendingLeftRMSDBFS: Float?
        var pendingRightPeakDBFS: Float?
        var pendingRightRMSDBFS: Float?
        var pendingChannelCount: Int = 1
        var hasPending = false
    }

    private let intervalNS: Int64
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(intervalMilliseconds: Int64 = 50) {
        self.intervalNS = max(1, intervalMilliseconds) * 1_000_000
    }

    func filter(_ reading: RecordAudioMeterReading) -> RecordAudioMeterReading? {
        state.withLock { state in
            let mergedPeakLinear = state.hasPending ? max(state.pendingPeakLinear, reading.peakLinear) : reading.peakLinear
            let mergedPeakDBFS = state.hasPending ? max(state.pendingPeakDBFS, reading.peakDBFS) : reading.peakDBFS
            let mergedRMSLinear = state.hasPending ? max(state.pendingRMSLinear, reading.rmsLinear) : reading.rmsLinear
            let mergedRMSDBFS = state.hasPending ? max(state.pendingRMSDBFS, reading.rmsDBFS) : reading.rmsDBFS
            let mergedLeftPeak: Float? = Self.mergeOptional(state.hasPending ? state.pendingLeftPeakDBFS : nil, reading.leftPeakDBFS)
            let mergedLeftRMS: Float? = Self.mergeOptional(state.hasPending ? state.pendingLeftRMSDBFS : nil, reading.leftRMSDBFS)
            let mergedRightPeak: Float? = Self.mergeOptional(state.hasPending ? state.pendingRightPeakDBFS : nil, reading.rightPeakDBFS)
            let mergedRightRMS: Float? = Self.mergeOptional(state.hasPending ? state.pendingRightRMSDBFS : nil, reading.rightRMSDBFS)
            let mergedChannels = state.hasPending ? max(state.pendingChannelCount, reading.channelCount) : reading.channelCount

            let clippingTransition = reading.isClipping && !state.lastWasClipping
            let elapsedEnough = state.lastDeliveredHostNS == .min
                || (reading.hostNanoseconds - state.lastDeliveredHostNS) >= intervalNS
                || reading.hostNanoseconds < state.lastDeliveredHostNS

            if clippingTransition || elapsedEnough {
                state.lastDeliveredHostNS = reading.hostNanoseconds
                state.lastWasClipping = reading.isClipping
                state.hasPending = false
                state.pendingPeakLinear = 0
                state.pendingPeakDBFS = RecordAudioMeterReading.silenceFloorDBFS
                state.pendingRMSLinear = 0
                state.pendingRMSDBFS = RecordAudioMeterReading.silenceFloorDBFS
                state.pendingLeftPeakDBFS = nil
                state.pendingLeftRMSDBFS = nil
                state.pendingRightPeakDBFS = nil
                state.pendingRightRMSDBFS = nil
                state.pendingChannelCount = 1
                return RecordAudioMeterReading(
                    peakLinear: mergedPeakLinear,
                    rmsLinear: mergedRMSLinear,
                    peakDBFS: mergedPeakDBFS,
                    rmsDBFS: mergedRMSDBFS,
                    hostNanoseconds: reading.hostNanoseconds,
                    leftPeakDBFS: mergedLeftPeak,
                    leftRMSDBFS: mergedLeftRMS,
                    rightPeakDBFS: mergedRightPeak,
                    rightRMSDBFS: mergedRightRMS,
                    channelCount: mergedChannels
                )
            } else {
                state.pendingPeakLinear = mergedPeakLinear
                state.pendingPeakDBFS = mergedPeakDBFS
                state.pendingRMSLinear = mergedRMSLinear
                state.pendingRMSDBFS = mergedRMSDBFS
                state.pendingLeftPeakDBFS = mergedLeftPeak
                state.pendingLeftRMSDBFS = mergedLeftRMS
                state.pendingRightPeakDBFS = mergedRightPeak
                state.pendingRightRMSDBFS = mergedRightRMS
                state.pendingChannelCount = mergedChannels
                state.hasPending = true
                return nil
            }
        }
    }

    private static func mergeOptional(_ lhs: Float?, _ rhs: Float?) -> Float? {
        switch (lhs, rhs) {
        case let (.some(a), .some(b)): max(a, b)
        case let (.some(a), .none): a
        case let (.none, .some(b)): b
        case (.none, .none): nil
        }
    }
}

/// A stream problem during a take, such as an unplugged camera. The streams still live keep recording; when none
/// remain, the take stops by itself.
struct RecordFault: Identifiable, Equatable {
    let id = UUID()
    let stream: RecordStreamKind?
    var message: String
    let elapsed: TimeInterval
    /// Why a lost source stopped. Nil for other problems, such as a mark that couldn't be saved.
    var reason: RecordInterruptionReason?
}

/// The last thing asked to start, so Try Again repeats it.
private enum RecordStartRequest {
    case setup
    case quickCapture(QuickCaptureMode, CGWindowID?)
}

/// Lets views and background work outside the Record tab observe live state without loading `RecordWorkspace`.
@MainActor
final class LiveRecordLink: ObservableObject {
    static let shared = LiveRecordLink()
    private(set) weak var record: RecordWorkspace?
    /// Non-nil while Lutty is on air or recording. Reading this never instantiates `RecordWorkspace`.
    @Published private(set) var pauseReason: LiveActivityPause?
    private init() {}

    fileprivate func attach(_ record: RecordWorkspace) {
        self.record = record
        update(from: record)
        // A view can be what creates the workspace, so tell the others after that update has finished.
        Task { @MainActor in self.objectWillChange.send() }
    }

    func update(from record: RecordWorkspace) {
        let next = LiveActivityPause.current(isOnAir: record.stream.isOnAir, recording: record.liveState.recording)
        if pauseReason != next { pauseReason = next }
    }
}

/// A Mark in a take, in seconds from its start. Saved in the manifest as a `.mark` cue; this is only for display.
struct RecordMark: Identifiable, Equatable {
    let id = UUID()
    let elapsed: TimeInterval
}

/// A background or content file saved with a take, for the review.
struct RecordTakeAttachment: Identifiable, Equatable {
    let id: String
    let title: String
    let fileName: String
    /// True when the file was copied into the session folder.
    let copied: Bool
    /// Why the copy failed, when it did. The take then refers to the file where it is.
    let copyError: String?
}

/// One file of a finished take, for the review.
struct RecordTakeFile: Identifiable, Equatable {
    var id: String { fileName }
    let kind: RecordStreamKind
    let fileName: String
    let url: URL
    let duration: TimeInterval?
    let bytes: Int64?
    let status: String
    let problem: String?
    let hasVideo: Bool
}

/// A finished (or failed) take.
struct RecordTakeSummary: Equatable {
    let name: String
    let takeNumber: Int?
    let takeDirectory: URL?
    let sessionFolder: URL
    let files: [RecordTakeFile]
    let duration: TimeInterval
    let marks: [RecordMark]
    let totalCueCount: Int
    let layoutCueCount: Int
    let redoCueCount: Int
    let hasPointerLog: Bool
    /// The layout saved with the take, by name.
    let layoutName: String?
    let attachments: [RecordTakeAttachment]
    let faults: [RecordFault]
    let status: String
    /// Why the take did not finish cleanly, when it did not.
    let problem: String?

    var title: String { takeNumber.map { "Take \($0)" } ?? "Take" }
}

/// One built-in layout, for the Layout picker.
struct RecordLayoutOption: Identifiable, Hashable {
    let id: String
    let name: String
    let number: Int
}

/// One slot of the chosen layout placed on the preview, labelled with the source it shows.
struct RecordLayoutSlot: Identifiable {
    let id: String
    let role: CompositeSlotRole
    let title: String
    let symbol: String
    let rect: CGRect
    let shape: CompositeSlotShape
    let fit: CompositeSlotFit
    let isCamera: Bool
    let isScreen: Bool
    let isMirrored: Bool
    let opacity: Double
    let border: CompositeSlotBorder?
    let shadow: CompositeSlotShadow?
    let hasShadow: Bool
    let visualBorder: VisualBorderSpec?
    let backdropStyle: CompositeBackdropStyle
    let isLocked: Bool
    let isHidden: Bool
    let zOrder: Int
    /// False when no source is chosen for the slot yet.
    let filled: Bool
    /// Optional local file URL backing a Background or Content slot.
    let mediaURL: URL?
}

/// Unified Z-ordered layer item rendered on the Capture Layout Studio preview stage.
enum RecordStageLayerItem: Identifiable {
    case slot(RecordLayoutSlot)
    case part(CompositeOverlayPart, CGRect)

    var id: String {
        switch self {
        case let .slot(slot): slot.id
        case let .part(part, _): part.id
        }
    }

    var zOrder: Int {
        switch self {
        case let .slot(slot): slot.zOrder
        case let .part(part, _): part.zOrder
        }
    }
}

/// The Record tab's state (plan 82): the subtab, the Capture setup, permissions, the live meter and preview, the
/// recording itself and the last take's review. A recording keeps running across subtab and tab switches; the Jobs
/// tray, the floating control strip and the menu-bar item show it.
@MainActor
final class RecordWorkspace: ObservableObject {
    /// The Record tab's model once it exists, so quitting can ask about a recording without creating it.
    private(set) static weak var loaded: RecordWorkspace?

    /// Shared Composite project and Route A playback/export engine (plan 80).
    let composite: CompositeWorkspace
    /// Live Stream virtual display / compositor controller (plan 83).
    let stream: StreamWorkspace
    /// Isolated playback controller for `Record › Capture › Review` (plan 64).
    let reviewPlayback = RecordReviewPlaybackController()
    /// High-frequency audio meters, elapsed timer, and disk telemetry isolated from `RecordWorkspace.objectWillChange`.
    let meters: RecordMeterStore
    /// Called whenever Capture transitions into preparing, countdown, starting, or recording so the workspace
    /// can silence any background library clip playback immediately.
    var onCaptureStarting: (() -> Void)?
    /// Called when a quick capture triggered from the Menu Bar Companion finishes and enters Review or Composite.
    var onQuickCaptureFinished: ((MenuBarAfterCaptureAction) -> Void)?
    private var streamCancellables: Set<AnyCancellable> = []

    @Published var section = RecordSection.capture {
        didSet {
            if section != oldValue {
                armedAttachmentTarget = nil
            }
            if oldValue == .composite && section != .composite {
                composite.pause()
            }
            if oldValue == .capture && section != .capture {
                pauseReviewPlayback()
            }
            if !loadingSetup {
                stream.syncFromRecordState()
            }
            refreshMonitors()
            MenuBarCompanion.shared.refreshFromRecord()
        }
    }
    @Published private(set) var phase = RecordPhase.idle {
        didSet {
            if phase != .idle {
                armedAttachmentTarget = nil
            }
            if phase == .idle || phase == .review { restoreChosenSetup() }
            if oldValue == .review && phase != .review {
                pauseReviewPlayback()
            }
            let wasActiveCapture = Self.isCaptureActivePhase(oldValue)
            let isActiveCapture = Self.isCaptureActivePhase(phase)
            if isActiveCapture && !wasActiveCapture {
                composite.pause()
                pauseReviewPlayback()
                armedAttachmentTarget = nil
                onCaptureStarting?()
            }
            if !loadingSetup {
                stream.syncFromRecordState()
            }
            LiveRecordLink.shared.update(from: self)
            refreshMonitors()
            MenuBarCompanion.shared.refreshFromRecord()
        }
    }

    private static func isCaptureActivePhase(_ phase: RecordPhase) -> Bool {
        switch phase {
        case .preparing, .countdown, .starting, .recording: true
        case .idle, .finalising, .review: false
        }
    }

    func pauseReviewPlayback() {
        reviewPlayback.pause()
    }

    // MARK: Setup

    @Published private(set) var cameras: [RecordCaptureDeviceDescriptor] = []
    @Published private(set) var microphones: [RecordCaptureDeviceDescriptor] = []
    @Published private(set) var screenTargets: RecordScreenShareableTargets?
    @Published private(set) var loadingScreenTargets = false
    /// Ephemeral filter delivered by `SCContentSharingPicker` for the current session.
    @Published private(set) var pickerScreenFilter: RecordPrebuiltScreenFilter?
    @Published private(set) var pickerScreenError: String?

    /// Nil is None.
    @Published var cameraID: String? {
        didSet {
            if cameraID != oldValue {
                let savedHDR = RecordDevicePreferenceStore.cameraHDR(for: cameraID)
                if cameraHDR != savedHDR { cameraHDR = savedHDR }
                if !loadingSetup { autoMatchLayoutIfNeeded() }
                forgetMissingIfChosen(.camera)
            }
            setupChanged(cameraID != oldValue)
        }
    }
    @Published var microphoneID: String? {
        didSet {
            if microphoneID != oldValue {
                let savedMode = RecordDevicePreferenceStore.microphoneChannelMode(for: microphoneID)
                if microphoneChannelMode != savedMode { microphoneChannelMode = savedMode }
                micMeterBallistics.reset()
                forgetMissingIfChosen(.microphone)
            }
            setupChanged(microphoneID != oldValue)
        }
    }
    /// The chosen camera or microphone that isn't connected. Its ID is None meanwhile, and nothing records until it
    /// returns or someone chooses again. The choice itself is kept in Settings.
    @Published private(set) var missingDevices: [RecordStreamKind: MissingDevice] = [:]
    private var resolvingDevices = false
    @Published var microphoneChannelMode: RecordMicrophoneChannelMode = .monoMix {
        didSet {
            guard microphoneChannelMode != oldValue else { return }
            RecordDevicePreferenceStore.setMicrophoneChannelMode(microphoneChannelMode, for: microphoneID)
            micMeterBallistics.reset()
            if !loadingSetup {
                stopMicMonitor()
                setupChanged(true)
            }
        }
    }
    @Published var cameraHDR: Bool = false {
        didSet {
            guard cameraHDR != oldValue else { return }
            RecordDevicePreferenceStore.setCameraHDR(cameraHDR, for: cameraID)
            if !loadingSetup { setupChanged(true) }
        }
    }
    @Published private(set) var recentScreenTargets: [RecordRecentScreenTarget] = []
    /// The screen, window or app someone chose that isn't there now, as it is saved. `screen` is None meanwhile, and
    /// nothing records until it returns or they choose again.
    @Published private(set) var missingScreen: String?
    private var resolvingScreen = false
    @Published var screen = RecordScreenSelection.none {
        didSet {
            let choseAgain = missingScreen != nil && !resolvingScreen
            if choseAgain { missingScreen = nil }
            if screen != .picker {
                if pickerScreenFilter != nil { pickerScreenFilter = nil }
                if pickerScreenError != nil { pickerScreenError = nil }
            }
            if screen != oldValue, !loadingSetup {
                recordRecentScreenIfPersistent(screen)
                autoMatchLayoutIfNeeded()
            }
            setupChanged(screen != oldValue || choseAgain)
        }
    }
    @Published var systemAudio = false { didSet { setupChanged(systemAudio != oldValue) } }
    @Published var separateVoiceFile = false { didSet { setupChanged(separateVoiceFile != oldValue) } }
    @Published var cameraCodec = RecordVideoCodecChoice.hevc { didSet { setupChanged(cameraCodec != oldValue) } }
    @Published var screenCodec = RecordVideoCodecChoice.hevc { didSet { setupChanged(screenCodec != oldValue) } }
    @Published var screenFrameRate = 30 { didSet { setupChanged(screenFrameRate != oldValue) } }
    @Published var screenFullRetina = false { didSet { setupChanged(screenFullRetina != oldValue) } }
    @Published var showsCursor = true { didSet { setupChanged(showsCursor != oldValue) } }
    @Published var recordPointerLog = false { didSet { setupChanged(recordPointerLog != oldValue) } }
    @Published var background: URL? { didSet { setupChanged(background != oldValue) } }
    @Published var content1: URL? { didSet { setupChanged(content1 != oldValue) } }
    @Published var content2: URL? { didSet { setupChanged(content2 != oldValue) } }
    @Published var copyAttachments = false { didSet { setupChanged(copyAttachments != oldValue) } }
    @Published var layoutID = "presenter" {
        didSet {
            if layoutID != oldValue {
                composite.syncLayoutFromCapture(layoutID)
                if !loadingSetup {
                    isUsingStreamDefaultLayout = false
                    if let builtIn = CompositeLayout.builtIn(id: layoutID) {
                        hasUserChosenLayout = true
                        applyTemplateLayoutSelection(builtIn, previousLayoutID: oldValue)
                    }
                }
            }
            setupChanged(layoutID != oldValue)
        }
    }
    @Published var sessionsFolder: URL {
        didSet {
            let changed = sessionsFolder != oldValue
            setupChanged(changed)
            if changed, !loadingSetup {
                recoveryNotice = nil
                scanUnfinishedTakes()
                refreshSessionTakes()
            }
        }
    }
    @Published var name: String { didSet { nameChanged(name != oldValue) } }

    @Published private(set) var permissions: [RecordStreamKind: RecordCaptureAuthorizationStatus] = [:]
    /// Set after a screen permission request, which needs Lutty to be reopened before it takes effect.
    @Published private(set) var screenPermissionRequested = false

    /// What the current setup would record, or nil when nothing is chosen or the setup is invalid.
    @Published private(set) var plan: RecordPlan?
    @Published private(set) var planError: String?
    private(set) var freeBytes: Int64? {
        get { meters.freeBytes }
        set {
            if meters.freeBytes != newValue {
                meters.freeBytes = newValue
            }
        }
    }
    /// The Save To folder is on a volume that is not mounted, such as an unplugged drive.
    @Published private(set) var saveVolumeMissing = false
    /// Rolling observed write rate in bytes/min during active recording, guarding against bitrates exceeding plan.
    private(set) var observedBytesPerMinute: Double? {
        get { meters.observedBytesPerMinute }
        set {
            if meters.observedBytesPerMinute != newValue {
                meters.observedBytesPerMinute = newValue
            }
        }
    }

    // MARK: Recovery

    @Published private(set) var unfinishedTakes: [RecordUnfinishedTake] = []
    @Published private(set) var recoveringTakePath: String?
    @Published private(set) var recoveryNotice: TakeRecoveryNotice?
    /// "Not Now" for this launch. The takes stay listed in Record.
    @Published private(set) var postponedUnfinishedTakes = false

    // MARK: Live meter and preview

    private(set) var micLevel: RecordAudioMeterReading? {
        get { meters.micLevel }
        set {
            if meters.micLevel != newValue {
                meters.micLevel = newValue
            }
        }
    }
    private(set) var micMeterBallistics: RecordAudioMeterBallistics {
        get { meters.micMeterBallistics }
        set {
            if meters.micMeterBallistics != newValue {
                meters.micMeterBallistics = newValue
            }
        }
    }
    private(set) var systemAudioLevel: RecordAudioMeterReading? {
        get { meters.systemAudioLevel }
        set {
            if meters.systemAudioLevel != newValue {
                meters.systemAudioLevel = newValue
            }
        }
    }
    private(set) var systemAudioMeterBallistics: RecordAudioMeterBallistics {
        get { meters.systemAudioMeterBallistics }
        set {
            if meters.systemAudioMeterBallistics != newValue {
                meters.systemAudioMeterBallistics = newValue
            }
        }
    }
    @Published private(set) var frozenCameraFrame: NSImage?
    @Published private(set) var frozenScreenFrame: NSImage?
    @Published private(set) var monitorError: String?
    /// Explicit user Pause Live Preview toggle (keeps sources intact while pausing monitors).
    @Published var previewPaused = false { didSet { if previewPaused != oldValue { refreshMonitors() } } }
    @Published private(set) var previewSuspensionReason: RecordPreviewSuspensionReason?
    let cameraPreview = RecordCameraPreview()
    let screenPreview = RecordScreenPreview()
    private var stageVisible = false
    /// Lutty is the active app. Deliberately does NOT pause live preview while `windowVisible == true` (⌘Tab continuity).
    private var appActive = NSApp?.isActive ?? true
    /// Some main Lutty window is visible (not miniaturized or fully occluded).
    private var windowVisible = true
    private var monitor: RecordAVCaptureController?
    /// Meter starts and stops still under way, so the recording can wait for the microphone to be closed.
    private var micTasks: [UUID: Task<Void, Never>] = [:]
    private var cameraStopTask: Task<Void, Never>?
    private var screenStopTask: Task<Void, Never>?
    private var cameraMonitorEpoch: UInt64 = 0
    private var screenMonitorEpoch: UInt64 = 0

    // MARK: Simple vs Studio & Readiness UX (Plan 64 Overhaul)

    /// Simple mode is the Capture default; entering Studio reveals canvas editing, Layout Parts, and Styles
    /// without pushing an undo entry (UX-111).
    @Published var isLayoutStudioOpen = false
    @Published var highlightedSectionID: String?
    @Published var readinessFocusTrigger: Int = 0
    @Published private(set) var hasCompletedTake: Bool = RecordDevicePreferenceStore.hasCompletedTake
    /// Optional status-notice hook wired by Batch 2 so discard/readiness notices appear in the info area.
    var onStatusNotice: ((String) -> Void)?
    /// Shows a failure in the status bar until it is dismissed or `onSuccess` names the same action.
    var onFailure: ((FailureText) -> Void)?
    var onSuccess: ((String) -> Void)?
    private var hasUserChosenLayout = false
    /// True while a freshly created Stream project is using its default Screen layout,
    /// so Capture's saved layout preference is left untouched.
    private var isUsingStreamDefaultLayout = false
    private var sectionHighlightGeneration: UInt64 = 0

    // MARK: Layout Studio (Plan 89)

    private struct LayoutUndoSnapshot {
        let label: String
        let layout: CompositeLayout
        let layoutID: String
        let selectedPartID: String?
        let background: URL?
        let content1: URL?
        let content2: URL?
    }

    @Published private(set) var activeLayout: CompositeLayout {
        didSet {
            if !loadingSetup {
                stream.syncFromRecordState()
            }
        }
    }
    @Published var selectedStudioPartID: String?
    @Published var armedAttachmentTarget: RecordAttachmentSlot? = nil
    @Published var highlightedDropSlotRole: CompositeSlotRole? = nil
    @Published private(set) var sessionTakeMediaURLs: [URL] = []
    @Published var studioSnapEnabled = true
    @Published var studioShowSafeMargins = false
    @Published private(set) var userStyles: [RecordPartStyle] = []
    @Published private(set) var userLayouts: [CompositeLayout] = []
    @Published private(set) var copiedPartStyle: RecordPartStyle?
    @Published private(set) var canUndoLayout = false
    @Published private(set) var canRedoLayout = false
    @Published private(set) var undoLayoutTitle: String?
    @Published private(set) var redoLayoutTitle: String?
    private var layoutUndoStack: [LayoutUndoSnapshot] = []
    private var layoutRedoStack: [LayoutUndoSnapshot] = []
    private var dragBaselineLayout: CompositeLayout?
    private var overlaySourcePathsByImportedPath: [String: String] = [:]
    private var slotHighlightGeneration: UInt64 = 0
    private var sessionTakeDirectoryByFilePath: [String: URL] = [:]
    private var sessionTakesScanTask: Task<Void, Never>?
    private var sessionTakesScanGeneration: UInt64 = 0
    private let maxLayoutUndoDepth = 100

    // MARK: Recording

    var elapsed: TimeInterval {
        get { meters.elapsed }
        set {
            if meters.elapsed != newValue {
                meters.elapsed = newValue
            }
        }
    }
    @Published private(set) var faults: [RecordFault] = []
    /// Faults answered with Keep Recording.
    @Published private(set) var acknowledgedFaultIDs: Set<UUID> = []
    /// What the take under way records without, or instead of, what was chosen.
    @Published private(set) var changedSourcesNotice: String?
    /// Five seconds of speech were heard while the recording leaves the voice out.
    @Published private(set) var isSpeakingWhileMuted = false
    private var mutedSpeech = MutedSpeechDetector()
    @Published private(set) var marks: [RecordMark] = []
    @Published private(set) var microphoneMuted = false
    @Published private(set) var cueCount = 0
    @Published private(set) var lastCueFeedback: String?
    @Published private(set) var globalHotKeyWarning: String?
    /// Why the last start failed, until it is dismissed or something records.
    @Published private(set) var startFailure: CaptureStartFailure?
    /// Lutty couldn't relaunch itself after a permission change.
    @Published private(set) var relaunchError: String?
    private var lastStartRequest = RecordStartRequest.setup
    /// Notices the person closed, by `RecordNotice.id`.
    @Published private(set) var dismissedNoticeIDs: Set<String> = []
    @Published private(set) var diskWarning: String?
    @Published private(set) var review: RecordTakeSummary?
    @Published private(set) var reviewFile: RecordTakeFile?
    @Published private(set) var reviewPlayer: AVPlayer?
    @Published private(set) var reviewAudioWaveform: StereoWaveform?
    @Published private(set) var reviewError: String?
    private var reviewLoadTask: Task<Void, Never>?
    private var reviewLoadGeneration: UInt64 = 0
    private var reviewWaveformTask: Task<Void, Never>?
    private var reviewWaveformGeneration: UInt64 = 0
    /// Discard Take's confirmation is showing. (The app avoids `@State`: Command Line Tools lack SwiftUI's macros.)
    @Published var confirmingDiscard = false

    private final class SavedWindowSharing: @unchecked Sendable {
        weak var window: NSWindow?
        let sharingType: NSWindow.SharingType

        init(window: NSWindow, sharingType: NSWindow.SharingType) {
            self.window = window
            self.sharingType = sharingType
        }
    }

    /// Thread-safe teardown storage so `nonisolated deinit` can cleanly remove observers, end sleep assertions,
    /// cancel background tasks, and restore temporarily excluded windows under Swift 6 strict concurrency.
    private final class CleanupStorage: @unchecked Sendable {
        private let lock = OSAllocatedUnfairLock()
        private var observers: [NSObjectProtocol] = []
        private var workspaceObservers: [NSObjectProtocol] = []
        private var sleepActivity: NSObjectProtocol?
        private var excludedWindows: [SavedWindowSharing] = []
        private var tasks: [String: Task<Void, Never>] = [:]

        func addObserver(_ token: NSObjectProtocol) {
            lock.lock()
            observers.append(token)
            lock.unlock()
        }

        func addWorkspaceObserver(_ token: NSObjectProtocol) {
            lock.lock()
            workspaceObservers.append(token)
            lock.unlock()
        }

        func setSleepActivity(_ activity: NSObjectProtocol?) {
            lock.lock()
            sleepActivity = activity
            lock.unlock()
        }

        func hasSleepActivity() -> Bool {
            lock.lock()
            let present = sleepActivity != nil
            lock.unlock()
            return present
        }

        func takeSleepActivity() -> NSObjectProtocol? {
            lock.lock()
            let existing = sleepActivity
            sleepActivity = nil
            lock.unlock()
            return existing
        }

        func appendExcludedWindowIfNeeded(_ window: NSWindow, originalSharingType: NSWindow.SharingType) -> Bool {
            lock.lock()
            excludedWindows.removeAll { $0.window == nil }
            if excludedWindows.contains(where: { $0.window === window }) {
                lock.unlock()
                return false
            }
            excludedWindows.append(SavedWindowSharing(window: window, sharingType: originalSharingType))
            lock.unlock()
            return true
        }

        func takeExcludedWindows() -> [SavedWindowSharing] {
            lock.lock()
            let existing = excludedWindows
            excludedWindows = []
            lock.unlock()
            return existing
        }

        func setTask(_ task: Task<Void, Never>?, forKey key: String) {
            lock.lock()
            tasks[key] = task
            lock.unlock()
        }

        func tearDown() {
            lock.lock()
            let defaultTokens = observers
            let workspaceTokens = workspaceObservers
            let activity = sleepActivity
            let windows = excludedWindows
            let runningTasks = Array(tasks.values)
            observers = []
            workspaceObservers = []
            sleepActivity = nil
            excludedWindows = []
            tasks = [:]
            lock.unlock()

            for task in runningTasks { task.cancel() }
            for token in defaultTokens { NotificationCenter.default.removeObserver(token) }
            for token in workspaceTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
            if let activity { ProcessInfo.processInfo.endActivity(activity) }
            if !windows.isEmpty {
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        for entry in windows { entry.window?.sharingType = entry.sharingType }
                    }
                } else {
                    Task { @MainActor in
                        for entry in windows { entry.window?.sharingType = entry.sharingType }
                    }
                }
            }
        }
    }

    private let jobs: BackgroundJobs
    private let authorizer = SystemRecordCapturePermissionAuthorizer()
    private let discovery = SystemRecordCaptureDeviceDiscovery()
    private let screenSharingPicker = RecordScreenSharingPickerController()
    private let globalHotKeys = RecordGlobalHotKeys()
    private let cleanupStorage = CleanupStorage()
    private var sleepHandler: DeskSleep?
    private var holdsRecordingSleepGuard = false
    private var coordinator: RecordLiveCaptureCoordinator?
    private var activePlan: RecordPlan?
    /// The take number the coordinator gave the recording, once it started.
    private var activeTakeNumber: Int?
    private var takeDirectory: URL?
    private var recordingStartHostNS: Int64?
    private var recordingOriginHostNS: Int64?
    private var flowTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var ticker: Task<Void, Never>?
    private var setupPlanTask: Task<Void, Never>?
    private var setupPlanGeneration: UInt64 = 0
    private var diskTask: Task<Void, Never>?
    private var diskGeneration: UInt64 = 0
    private var recoveryScanTask: Task<Void, Never>?
    private var recoveryScanGeneration: UInt64 = 0
    private var nameDebounceTask: Task<Void, Never>?
    private var diskWriteSamples: [(elapsedSeconds: Double, bytes: Int64)] = []
    private var discardingTake = false
    private var pickerWindowExclusionActive = false
    private var pickerExclusionForPreview = false
    private var pickerExclusionForRecording = false
    private var jobID: UUID?
    private var lastDiskCheckHostNS: Int64 = 0
    private var loadingSetup = true
    private var devicesLoaded = false
    private var lastCaptureWasQuickCapture = false
    /// In-package takes directory (`<Project>.luttyproj/takes/`) while a saved project is mounted
    /// (Plan 101.2, Decision D-4); `nil` uses the app-global sessions folder.
    private var projectTakesDirectoryOverride: URL?
    /// App-global sessions folder captured when the project override engages, restored on close.
    private var globalSessionsFolderBeforeProject: URL?
    private lazy var controls = RecordControlStrip(record: self)

    init(jobs: BackgroundJobs) {
        self.jobs = jobs
        self.meters = RecordMeterStore()
        let saved = LuttySettings.shared.record
        let initialLayout = saved.layoutID.flatMap { id in Self.layoutOptions.contains { $0.id == id } ? id : nil } ?? "presenter"
        self.composite = CompositeWorkspace(jobs: jobs, initialLayoutID: initialLayout)
        self.stream = StreamWorkspace(record: nil)
        self.userStyles = (try? RecordLayoutAssetStore.loadUserStyles()) ?? []
        let loadedUserLayouts = (try? RecordLayoutAssetStore.loadUserLayouts()) ?? []
        self.userLayouts = loadedUserLayouts
        if let persistedCapture = try? RecordLayoutAssetStore.loadCaptureActiveLayout() {
            self.activeLayout = persistedCapture
            self.layoutID = Self.layoutOptions.contains { $0.id == persistedCapture.id } ? persistedCapture.id : initialLayout
        } else {
            self.activeLayout = CompositeLayout.builtIn(id: initialLayout) ?? CompositeLayout.builtIn[0]
            self.layoutID = initialLayout
        }
        sessionsFolder = saved.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? Self.defaultSessionsFolder
        name = saved.name ?? "Talk"
        systemAudio = saved.systemAudio ?? false
        separateVoiceFile = saved.separateVoiceFile ?? false
        cameraCodec = saved.cameraCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc
        screenCodec = saved.screenCodec.flatMap(RecordVideoCodecChoice.init(rawValue:)) ?? .hevc
        screenFrameRate = saved.screenFrameRate == 60 ? 60 : 30
        screenFullRetina = saved.screenFullRetina ?? false
        showsCursor = saved.showsCursor ?? true
        recordPointerLog = saved.recordPointerLog ?? false
        copyAttachments = saved.copyAttachments ?? false
        screen = RecordScreenSelection(saved: saved.screen)
        Self.loaded = self
        LiveRecordLink.shared.attach(self)
        stream.record = self
        stream.$isOnAir.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                self?.objectWillChange.send()
                MenuBarCompanion.shared.refreshFromRecord()
            }
            .store(in: &streamCancellables)
        cameraPreview.$failure.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] failure in
                MainActor.assumeIsolated {
                    self?.stream.handleCameraPreviewFailure(failure)
                }
            }
            .store(in: &streamCancellables)
        composite.onOutputChanged = { [weak self] output in
            self?.stream.syncFromCompositeOutput(output)
        }
        stream.syncInitialOutputWithComposite()
        if hasCustomizedActiveLayout {
            composite.syncStudioLayoutFromCapture(activeLayout)
        }
        composite.onLayoutSynced = { [weak self] syncedLayoutID in
            guard let self, self.phase == .idle,
                  Self.layoutOptions.contains(where: { $0.id == syncedLayoutID }),
                  self.layoutID != syncedLayoutID else { return }
            self.layoutID = syncedLayoutID
        }
        refreshPermissions()
        refreshDevices(saved: saved)
        recentScreenTargets = RecordDevicePreferenceStore.recentScreens
        cameraHDR = RecordDevicePreferenceStore.cameraHDR(for: cameraID)
        microphoneChannelMode = RecordDevicePreferenceStore.microphoneChannelMode(for: microphoneID)
        hasUserChosenLayout = saved.layoutID != nil || hasCustomizedActiveLayout
        if !hasUserChosenLayout {
            autoMatchLayoutIfNeeded()
        }
        loadingSetup = false
        stream.syncFromRecordState()
        refreshPlan()
        observeSystem()
        MenuBarCompanion.shared.attach(record: self)
        if SystemFeedbackEnvironment.isInteractiveApp, LuttySettings.shared.hasUsedRecord { scanUnfinishedTakes() }
    }

    deinit {
        screenSharingPicker.deactivate()
        cleanupStorage.tearDown()
    }

    static var defaultSessionsFolder: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Movies", directoryHint: .isDirectory)
        return movies.appending(path: "Lutty Sessions", directoryHint: .isDirectory)
    }

    // MARK: Derived state

    var isRecording: Bool { phase == .recording }

    /// Everything Lutty says about being live, in one value. See `LiveState`.
    var liveState: LiveState {
        let recording: LiveState.Recording = switch phase {
        case .idle, .review: .idle
        case .preparing, .starting: .starting
        case .countdown(let count): .countdown(count)
        case .recording: .recording
        case .finalising: .saving
        }
        return LiveState(
            recording: recording,
            recordingElapsed: elapsedText,
            isOnAir: stream.isOnAir,
            onAirElapsed: stream.onAirElapsedText,
            recordsMicrophone: microphoneID != nil,
            recordingMicrophoneMuted: microphoneMuted,
            hasRecordingProblem: phase == .recording && (!faults.isEmpty || diskStatus != .ok),
            hasStartFailure: startFailure != nil,
            hasOnAirProblem: stream.offAirNotice != nil || stream.goOnAirError != nil)
    }

    /// The newest problem with the take that hasn't been answered with Keep Recording.
    var openFault: RecordFault? {
        guard phase == .recording else { return nil }
        return faults.last { !acknowledgedFaultIDs.contains($0.id) }
    }

    /// A recording is starting, running or being finished, so quitting must ask first.
    var blocksQuit: Bool { [.starting, .recording, .finalising].contains(phase) }

    private var hasSelectedScreen: Bool {
        screen == .picker ? pickerScreenFilter != nil : screen != .none
    }

    /// What kind of screen target is currently chosen (display, window, or application), or `nil` when none is.
    var selectedScreenTargetKind: RecordDeviceMetadata.ScreenTargetKind? {
        switch screen {
        case .none: nil
        case .picker: pickerScreenFilter?.targetKind
        case .display: .display
        case .window: .window
        case .application: .application
        }
    }

    var hasAnySource: Bool { cameraID != nil || microphoneID != nil || hasSelectedScreen }

    var previewSuspendedByOcclusion: Bool { previewSuspensionReason == .windowOccluded }

    var hasCustomizedActiveLayout: Bool {
        guard let template = CompositeLayout.builtIn(id: layoutID) else { return true }
        return activeLayout != template
    }

    func hasCustomizedPart(partID: String) -> Bool {
        guard let template = CompositeLayout.builtIn(id: layoutID),
              let originalSlot = template.slot(id: partID),
              let currentSlot = activeLayout.slot(id: partID) else {
            return false
        }
        return currentSlot != originalSlot
    }

    var areAttachmentsDefault: Bool {
        background == nil && content1 == nil && content2 == nil && !copyAttachments
    }

    func resetAttachments() {
        guard phase == .idle else { return }
        if background != nil || content1 != nil || content2 != nil {
            pushLayoutUndoSnapshot(label: "Reset Background and Content", layout: activeLayout)
        }
        background = nil
        content1 = nil
        content2 = nil
        copyAttachments = false
        armedAttachmentTarget = nil
    }

    /// Assigns `url` (or clears when `nil`) to a Capture/Stream attachment slot as one undoable step
    /// in `HistoryDocument.recordCapture`.
    func setAttachment(_ url: URL?, for slot: RecordAttachmentSlot, flashSlot: CompositeSlotRole? = nil) {
        guard canChangeSetup else { return }
        let standardized = url?.standardizedFileURL
        switch slot {
        case .background:
            guard background?.standardizedFileURL != standardized else { return }
            pushLayoutUndoSnapshot(label: standardized == nil ? "Clear Background" : "Set Background", layout: activeLayout)
            background = standardized
            if standardized != nil { flashSlotHighlight(flashSlot ?? .background) }
        case .content1:
            guard content1?.standardizedFileURL != standardized else { return }
            pushLayoutUndoSnapshot(label: standardized == nil ? "Clear Content 1" : "Set Content 1", layout: activeLayout)
            content1 = standardized
            if standardized != nil { flashSlotHighlight(flashSlot ?? (hasSelectedScreen ? .secondary : .focus)) }
        case .content2:
            guard content2?.standardizedFileURL != standardized else { return }
            pushLayoutUndoSnapshot(label: standardized == nil ? "Clear Content 2" : "Set Content 2", layout: activeLayout)
            content2 = standardized
            if standardized != nil { flashSlotHighlight(flashSlot ?? .secondary) }
        case .overlay:
            if let standardized {
                addImageOverlayAttachment(standardized)
            }
        }
    }

    /// Assigns `url` to Content 1 (or Content 2 if Content 1 is already filled and Content 2 is empty).
    func setContentAttachment(_ url: URL) {
        guard canChangeSetup else { return }
        let standardized = url.standardizedFileURL
        if content1 == nil || content1?.standardizedFileURL == standardized {
            setAttachment(standardized, for: .content1)
        } else if content2 == nil {
            setAttachment(standardized, for: .content2)
        } else {
            setAttachment(standardized, for: .content1)
        }
    }

    /// Adds `url` as an image overlay custom part on the Capture Layout Studio canvas (undoable).
    func addImageOverlayAttachment(_ url: URL, at normalizedCenter: CGPoint? = nil) {
        guard phase == .idle else { return }
        addImagePart(from: url, at: normalizedCenter)
    }

    /// Clears any attachment binding (Background, Content 1/2, or matching image overlay) for `url` (undoable).
    func clearAttachment(for url: URL) {
        guard phase == .idle else { return }
        let targetPath = url.standardizedFileURL.path
        var nextLayout = activeLayout
        var removedOverlay = false
        if let parts = nextLayout.customParts {
            for part in parts {
                if case let .image(path, _) = part.content,
                   overlayPathMatches(path, sourcePath: targetPath) {
                    nextLayout = nextLayout.removingCustomPart(id: part.id)
                    removedOverlay = true
                }
            }
        }
        let clearsBG = background?.standardizedFileURL.path == targetPath
        let clearsC1 = content1?.standardizedFileURL.path == targetPath
        let clearsC2 = content2?.standardizedFileURL.path == targetPath
        guard clearsBG || clearsC1 || clearsC2 || removedOverlay else { return }

        pushLayoutUndoSnapshot(label: "Remove Attachment", layout: activeLayout)
        if clearsBG { background = nil }
        if clearsC1 { content1 = nil }
        if clearsC2 { content2 = nil }
        if removedOverlay {
            activeLayout = nextLayout
            composite.syncStudioLayoutFromCapture(nextLayout)
            persistCaptureActiveLayout()
        }
    }

    /// Compact badge for `MediaSelector` tiles when `role == .recordAttachments` (UX-115).
    func attachmentBadge(for url: URL) -> String? {
        let targetPath = url.standardizedFileURL.path
        if background?.standardizedFileURL.path == targetPath { return "Background" }
        if content1?.standardizedFileURL.path == targetPath || content2?.standardizedFileURL.path == targetPath {
            return "Content"
        }
        if let parts = activeLayout.customParts {
            for part in parts {
                if case let .image(path, _) = part.content,
                   overlayPathMatches(path, sourcePath: targetPath) {
                    return "Overlay"
                }
            }
        }
        return nil
    }

    /// Count of distinct attached URLs across Background, Content 1/2, and image overlay parts.
    var attachedURLCount: Int {
        var paths: Set<String> = []
        if let bg = background { paths.insert(bg.standardizedFileURL.path) }
        if let c1 = content1 { paths.insert(c1.standardizedFileURL.path) }
        if let c2 = content2 { paths.insert(c2.standardizedFileURL.path) }
        if let parts = activeLayout.customParts {
            for part in parts {
                if case let .image(path, _) = part.content {
                    paths.insert(overlaySourcePathsByImportedPath[path] ?? path)
                }
            }
        }
        return paths.count
    }

    private func overlayPathMatches(_ importedPath: String, sourcePath: String) -> Bool {
        if importedPath == sourcePath { return true }
        if overlaySourcePathsByImportedPath[importedPath] == sourcePath { return true }
        let resolved = RecordLayoutAssetStore.resolveAssetURL(importedPath, relativeTo: nil).standardizedFileURL.path
        return resolved == sourcePath
    }

    /// Points Record's background, content and overlay attachments, and its layout undo history, at relinked files.
    func relink(_ moves: ProjectPathRemap) {
        guard !moves.isEmpty else { return }
        func movedURL(_ url: URL?) -> URL? { url.map { moves.newURL(for: $0) } }
        func movedLayout(_ layout: CompositeLayout) -> CompositeLayout {
            (try? moves.updated(layout)) ?? layout
        }
        func movedSnapshot(_ snapshot: LayoutUndoSnapshot) -> LayoutUndoSnapshot {
            LayoutUndoSnapshot(
                label: snapshot.label,
                layout: movedLayout(snapshot.layout),
                layoutID: snapshot.layoutID,
                selectedPartID: snapshot.selectedPartID,
                background: movedURL(snapshot.background),
                content1: movedURL(snapshot.content1),
                content2: movedURL(snapshot.content2)
            )
        }
        layoutUndoStack = layoutUndoStack.map(movedSnapshot)
        layoutRedoStack = layoutRedoStack.map(movedSnapshot)
        dragBaselineLayout = dragBaselineLayout.map(movedLayout)
        for (imported, source) in overlaySourcePathsByImportedPath {
            if let moved = moves.newPath(for: source) {
                overlaySourcePathsByImportedPath[imported] = moved
            }
        }
        let nextBackground = movedURL(background)
        let nextContent1 = movedURL(content1)
        let nextContent2 = movedURL(content2)
        let nextLayout = movedLayout(activeLayout)
        let layoutChanged = nextLayout != activeLayout
        let slotsChanged = nextBackground != background || nextContent1 != content1 || nextContent2 != content2
        guard slotsChanged || layoutChanged else { return }
        let previousLoading = loadingSetup
        loadingSetup = true
        background = nextBackground
        content1 = nextContent1
        content2 = nextContent2
        activeLayout = nextLayout
        loadingSetup = previousLoading
        if layoutChanged {
            composite.syncStudioLayoutFromCapture(activeLayout)
            persistCaptureActiveLayout()
        }
        setupChanged(true)
    }

    /// Lightweight attachment and custom-layout snapshot for relink conflict checks (no bookmark creation or disk scans).
    var recordStateForRelinkCheck: ProjectRecordState? {
        var attachments: [String: ProjectMediaRef] = [:]
        if let background { attachments["background"] = ProjectMediaRef(absolutePath: background.standardizedFileURL.path) }
        if let content1 { attachments["content1"] = ProjectMediaRef(absolutePath: content1.standardizedFileURL.path) }
        if let content2 { attachments["content2"] = ProjectMediaRef(absolutePath: content2.standardizedFileURL.path) }
        let overlays = (activeLayout.customParts ?? []).compactMap { part -> String? in
            guard case let .image(path, _) = part.content else { return nil }
            return overlaySourcePathsByImportedPath[path]
        }
        for (index, path) in overlays.enumerated() {
            attachments["overlay-\(index)"] = ProjectMediaRef(absolutePath: path)
        }
        let customLayoutJSON: String? = if hasCustomizedActiveLayout {
            (try? JSONEncoder().encode(activeLayout)).flatMap { String(data: $0, encoding: .utf8) }
        } else {
            nil
        }
        guard !attachments.isEmpty || customLayoutJSON != nil else { return nil }
        return ProjectRecordState(layoutID: layoutID, customLayoutJSON: customLayoutJSON, attachments: attachments)
    }

    func flashSlotHighlight(_ role: CompositeSlotRole) {
        slotHighlightGeneration &+= 1
        let generation = slotHighlightGeneration
        highlightedDropSlotRole = role
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard let self, self.slotHighlightGeneration == generation else { return }
            self.highlightedDropSlotRole = nil
        }
    }

    var areFormatsDefault: Bool {
        cameraCodec == .hevc
            && screenCodec == .hevc
            && screenFrameRate == 30
            && !screenFullRetina
            && !recordPointerLog
            && showsCursor
    }

    func resetFormats() {
        guard phase == .idle else { return }
        cameraCodec = .hevc
        screenCodec = .hevc
        screenFrameRate = 30
        screenFullRetina = false
        recordPointerLog = false
        showsCursor = true
    }

    var canRelaunchAppBundle: Bool {
        Bundle.main.bundleURL.pathExtension.lowercased() == "app" && !blocksQuit
    }

    func togglePreviewPaused() {
        previewPaused.toggle()
    }

    func setPreviewPaused(_ paused: Bool) {
        previewPaused = paused
    }

    /// Relaunches the running `.app` bundle after macOS Screen Recording TCC changes require a restart.
    func relaunchAppForPermissions() {
        guard canRelaunchAppBundle else { return }
        let appURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: config) { [weak self] _, error in
            Task { @MainActor in
                if let error {
                    self?.relaunchError = "Lutty couldn’t reopen itself. Quit and open it again. \(FailureText.plainReason(for: error))"
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    var selectedCamera: RecordCaptureDeviceDescriptor? { cameras.first { $0.id == cameraID } }
    var selectedMicrophone: RecordCaptureDeviceDescriptor? { microphones.first { $0.id == microphoneID } }
    var selectedMicrophoneSupportsMultiChannel: Bool { selectedMicrophone?.supportsMultiChannelRouting == true }
    var selectedCameraSupportsHDR: Bool { selectedCamera?.supportsHDR == true }
    var microphoneUsesStereoMeter: Bool {
        selectedMicrophoneSupportsMultiChannel && microphoneChannelMode == .stereo
    }

    /// Plain Simple-mode layout choices mapped onto built-in presets (UX-111).
    static let simpleLayoutOptions: [(id: String, title: String)] = [
        ("camera", "Camera only"),
        ("presenter", "Presenter"),
        ("screen", "Screen only"),
    ]

    func enterLayoutStudio() {
        guard phase == .idle else { return }
        if !isLayoutStudioOpen {
            isLayoutStudioOpen = true
        }
    }

    func exitLayoutStudio() {
        if isLayoutStudioOpen {
            isLayoutStudioOpen = false
        }
        selectedStudioPartID = nil
    }

    func selectSimpleLayout(_ id: String) {
        hasUserChosenLayout = true
        isUsingStreamDefaultLayout = false
        if layoutID != id {
            layoutID = id
        } else if hasCustomizedActiveLayout, let builtIn = CompositeLayout.builtIn(id: id) {
            applyTemplateLayoutSelection(builtIn, previousLayoutID: id)
        }
    }

    /// Keeps the layout people saw, for the next new stream project to start with.
    func rememberTeachingLayout() {
        guard LuttySettings.shared.record.teachingLayout != activeLayout else { return }
        LuttySettings.shared.record.teachingLayout = activeLayout
    }

    /// Starts a new Live Stream project on the layout last taught with, or Screen, where shared text stays legible,
    /// without overwriting Capture's saved layout choice.
    func beginNewStream() {
        guard phase == .idle || phase == .review else { return }
        let wasLoading = loadingSetup
        loadingSetup = true
        hasUserChosenLayout = true
        isUsingStreamDefaultLayout = true
        if let taught = LuttySettings.shared.record.teachingLayout, taught.missingImagePaths().isEmpty,
           Self.layoutOptions.contains(where: { $0.id == taught.id }) || userLayouts.contains(where: { $0.id == taught.id }) {
            // Recording plans with a built-in layout. A person's own layout is only ever the active one.
            layoutID = Self.layoutOptions.contains { $0.id == taught.id } ? taught.id : "screen"
            activeLayout = taught
            composite.syncStudioLayoutFromCapture(taught)
        } else if let screenLayout = CompositeLayout.builtIn(id: "screen") {
            layoutID = screenLayout.id
            activeLayout = screenLayout
            composite.syncLayoutFromCapture(screenLayout.id)
        }
        loadingSetup = wasLoading
        stream.syncFromRecordState()
        if phase == .idle { refreshPlan() }
    }

    /// Told when Lutty, not a person, changes the layout to suit the chosen sources.
    var onLayoutMatchedToSources: ((CompositeLayout) -> Void)?

    /// On a fresh setup with no user override yet, matches layout to chosen sources (UX-111).
    private func autoMatchLayoutIfNeeded() {
        guard !hasUserChosenLayout, !hasCustomizedActiveLayout, !stream.isOnAir, phase == .idle else { return }
        let target: String
        if cameraID != nil && !hasSelectedScreen {
            target = "camera"
        } else if cameraID == nil && hasSelectedScreen {
            target = "screen"
        } else if cameraID != nil && hasSelectedScreen {
            target = section == .stream ? "screen" : "presenter"
        } else {
            return
        }
        if layoutID != target {
            let previousLoading = loadingSetup
            loadingSetup = true
            layoutID = target
            if let builtIn = CompositeLayout.builtIn(id: target) {
                activeLayout = builtIn
                composite.syncLayoutFromCapture(target)
            }
            loadingSetup = previousLoading
            onLayoutMatchedToSources?(activeLayout)
        }
    }

    /// Live cue profile read from Settings (never hard-coded; UX-116).
    var liveGlobalCueProfile: RecordGlobalCueProfile {
        LuttySettings.shared.record.globalCues ?? RecordGlobalCueProfile()
    }

    /// Trailing cue key label (`⌃⌥1` … `⌃⌥9`) for a built-in layout number (UX-111).
    func cueKeyDisplay(forLayoutNumber number: Int) -> String? {
        let action: RecordCueAction? = switch number {
        case 1: .layout1
        case 2: .layout2
        case 3: .layout3
        case 4: .layout4
        case 5: .layout5
        case 6: .layout6
        case 7: .layout7
        case 8: .layout8
        case 9: .layout9
        default: nil
        }
        guard let action else { return nil }
        return liveGlobalCueProfile.binding(for: action)?.display
    }

    var stopCueKeyDisplay: String {
        liveGlobalCueProfile.binding(for: .stop)?.display ?? "⌃⌥."
    }

    /// Expands and briefly highlights an inspector section when clicked from the readiness header or Studio toolbar.
    func revealAndHighlightSection(_ sectionID: String) {
        LuttySettings.shared.setSections([sectionID], expanded: true)
        sectionHighlightGeneration &+= 1
        let generation = sectionHighlightGeneration
        highlightedSectionID = sectionID
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self, self.sectionHighlightGeneration == generation else { return }
            self.highlightedSectionID = nil
        }
    }

    /// Records a persistent screen target in the Recent list (max 3; UX-290).
    private func recordRecentScreenIfPersistent(_ selection: RecordScreenSelection) {
        guard selection != .none, selection != .picker else { return }
        let saved = selection.saved
        guard saved != RecordPreferences.none else { return }
        var target = RecordRecentScreenTarget(savedValue: saved, title: screenDisplayLabel)
        if case .window(let id) = selection {
            if let window = screenTargets?.window(withID: id) {
                target.windowOwner = window.ownerBundleIdentifier
                target.windowTitle = window.title
            } else if let known = recentScreenTargets.first(where: { $0.savedValue == saved }) {
                // A window that isn't listed now keeps the app and title it is found again by.
                target = known
            }
        }
        recentScreenTargets = RecordDevicePreferenceStore.recordRecentScreen(target)
    }

    /// Idle identity string for the info area under UXP-6 (Batch 2 hook for `StatusTrayModel`).
    var statusTrayIdleIdentity: String {
        switch section {
        case .capture:
            return "Record · Capture · \(takeText ?? "Take 1")"
        case .composite:
            return "Record · Composite · \(composite.project.name)"
        case .stream:
            return "Record · Stream · \(stream.isOnAir ? "On Air" : "Off Air")"
        }
    }

    /// Top-precedence status line while recording under UXP-6 (Batch 2 hook for `StatusTrayModel`).
    var statusTrayActiveRecordingStatus: String? {
        guard phase == .recording else { return nil }
        let onAir = stream.isOnAir ? " · On Air" : ""
        let stopKey = LuttySettings.shared.shortcuts.bindings(for: .startRecording).first?.display
        let recording = "Recording · \(activeTakeTitle) · \(elapsedText)\(onAir) — "
        if stream.isOnAir, LuttySettings.shared.choice(StopCueChoice.self) == .recordingAndBroadcast {
            return recording + (stopKey.map { "\($0) stops the recording, " } ?? "") + "\(stopCueKeyDisplay) \(stopKey == nil ? "stops the recording and" : "also") goes off air"
        }
        return recording + (stopKey.map { "\($0) or " } ?? "") + "\(stopCueKeyDisplay) stops the recording"
    }

    /// Name of the most recent committed Capture layout action (UXP-7).
    var lastCommittedActionLabel: String? {
        layoutUndoStack.last?.label
    }

    /// Tappable blocking reason for the pinned readiness header (UX-109).
    var blockingReason: RecordBlockingReason? {
        guard phase == .idle else { return nil }
        if recoveringTakePath != nil {
            return RecordBlockingReason(
                message: "Finishing take recovery…",
                targetSectionID: "record.recording",
                targetSectionName: "Record"
            )
        }
        if let missingSourcesMessage {
            return RecordBlockingReason(
                message: "\(missingSourcesMessage) Choose another or None",
                targetSectionID: "record.sources",
                targetSectionName: "Sources"
            )
        }
        if !hasAnySource {
            return RecordBlockingReason(
                message: "Choose a camera, microphone or screen",
                targetSectionID: "record.sources",
                targetSectionName: "Sources"
            )
        }
        if let blocked = requiredStreams.first(where: { [.denied, .restricted].contains(permission($0)) }) {
            return RecordBlockingReason(
                message: "Allow \(Self.streamName(blocked).lowercased()) access",
                targetSectionID: "record.permissions",
                targetSectionName: "Permissions"
            )
        }
        if saveVolumeMissing {
            return RecordBlockingReason(
                message: "Save To disk isn’t connected",
                targetSectionID: "record.save",
                targetSectionName: "Save To"
            )
        }
        if diskStatus == .stop {
            return RecordBlockingReason(
                message: "Not enough free disk space",
                targetSectionID: "record.save",
                targetSectionName: "Save To"
            )
        }
        if plan == nil {
            return RecordBlockingReason(
                message: planError ?? "Check the setup",
                targetSectionID: "record.sources",
                targetSectionName: "Sources"
            )
        }
        return nil
    }

    /// Live readiness consequence line (`"Ready · Take 1 · About 55 MB/min · Over 10 hours left"`; UX-109).
    var readinessConsequenceLine: String? {
        guard phase == .idle, canRecord, let plan else { return nil }
        return RecordReadinessSummary.consequenceLine(
            takeNumber: plan.nextTakeNumber,
            estimatedBytesPerMinute: plan.estimatedBytesPerMinute,
            minutesRemaining: minutesLeft
        )
    }

    func clearMicClipLatch() {
        micMeterBallistics.clearClip()
    }

    func clearSystemAudioClipLatch() {
        systemAudioMeterBallistics.clearClip()
    }

    /// The streams the setup needs permission for. Picker-selected screens use per-session Control Center consent
    /// and do not require persistent Screen Recording permission.
    var requiredStreams: [RecordStreamKind] {
        var streams: [RecordStreamKind] = []
        if cameraID != nil { streams.append(.camera) }
        if microphoneID != nil { streams.append(.microphone) }
        if screen != .none, screen != .picker {
            streams.append(.screen)
        }
        return streams
    }

    func permission(_ stream: RecordStreamKind) -> RecordCaptureAuthorizationStatus {
        permissions[stream] ?? .notDetermined
    }

    /// A chosen source still needs permission.
    var needsPermission: Bool { requiredStreams.contains { permission($0) != .authorized } }

    /// Minutes of recording the free disk space allows, accounting for both planned and rolling observed bitrates.
    var minutesLeft: Double? {
        guard let freeBytes, let plan = activePlan ?? plan else { return nil }
        guard freeBytes > 0 else { return 0.0 }
        let plannedRate = Double(plan.estimatedBytesPerMinute)
        let effectiveRate = (phase == .recording || phase == .finalising)
            ? max(plannedRate, observedBytesPerMinute ?? 0)
            : plannedRate
        guard effectiveRate > 0 else { return .infinity }
        return Double(freeBytes) / effectiveRate
    }

    var diskStatus: RecordDiskSafety.Status {
        minutesLeft.map { RecordDiskSafety.status(minutesRemaining: $0) } ?? .ok
    }

    var canRecord: Bool { recordUnavailableReason == nil }

    /// Why Record is unavailable now, or nil when it can start.
    var recordUnavailableReason: String? {
        switch phase {
        case .idle: break
        case .review: return "Choose Record Another Take first"
        default: return "A recording is already in progress"
        }
        if recoveringTakePath != nil { return "Finishing take recovery…" }
        if let missingSourcesMessage { return missingSourcesMessage }
        if !hasAnySource { return "Choose a camera, microphone or screen" }
        if let blocked = requiredStreams.first(where: { [.denied, .restricted].contains(permission($0)) }) {
            return "Allow \(Self.streamName(blocked).lowercased()) access in Permissions"
        }
        if plan == nil { return planError ?? "Check the setup" }
        if saveVolumeMissing { return "The Save To folder’s disk isn’t connected" }
        if diskStatus == .stop { return "Not enough free disk space" }
        return nil
    }

    /// The camera's native size and frame rate, which it records at: from the plan, or from the device before
    /// there is a plan.
    var cameraFormatText: String? {
        let file = plan?.files.first { $0.kind == .camera }
        let width = file?.width ?? selectedCamera?.activeWidth
        let height = file?.height ?? selectedCamera?.activeHeight
        let rate = file?.frameRate ?? selectedCamera?.activeFrameRate
        guard cameraID != nil else { return nil }
        var parts: [String] = []
        if let width, let height { parts.append("\(width) × \(height)") }
        if let rate, rate > 0 {
            parts.append(rate.rounded() == rate ? "\(Int(rate)) fps" : String(format: "%.2f fps", rate))
        }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// ⌘Return starts from setup, cancels a countdown and stops a recording.
    var canToggleRecording: Bool {
        switch phase {
        case .idle: canRecord
        case .countdown, .recording: true
        default: false
        }
    }

    var elapsedText: String { Self.timeText(elapsed) }

    var minutesLeftText: String? {
        guard let minutesLeft else { return nil }
        if !minutesLeft.isFinite { return "No size limit" }
        if minutesLeft >= 600 { return "Over 10 hours left" }
        if minutesLeft >= 120 { return "\(Int(minutesLeft / 60)) hours left" }
        return "\(max(0, Int(minutesLeft))) min left"
    }

    var sizePerMinuteText: String? {
        plan.map { "About \(Self.bytesText($0.estimatedBytesPerMinute)) per minute" }
    }

    var takeText: String? { plan.map { "Take \($0.nextTakeNumber)" } }

    // MARK: Layouts (CompositeLayout, plan 80)

    static let layoutOptions: [RecordLayoutOption] = CompositeLayout.builtIn.map {
        RecordLayoutOption(id: $0.id, name: $0.name, number: $0.number)
    }

    var layoutName: String { activeLayout.name }

    /// The chosen layout's slots placed in `size`, back to front, each labelled with the source it shows.
    func layoutSlots(in size: CGSize) -> [RecordLayoutSlot] {
        let frames = activeLayout.resolvedFrames(canvasWidth: Double(size.width), canvasHeight: Double(size.height))
        return frames.map { entry in
            let (slot, rect) = entry
            let title: String
            let symbol: String
            let filled: Bool
            let isScreen: Bool
            let mediaURL: URL?
            switch slot.role {
            case .background:
                title = background?.lastPathComponent ?? "Background"
                symbol = "photo"
                filled = background != nil
                isScreen = false
                mediaURL = background
            case .focus:
                if hasSelectedScreen {
                    title = screenDisplayLabel
                    symbol = "display"
                    filled = true
                    isScreen = true
                    mediaURL = nil
                } else {
                    title = content1?.lastPathComponent ?? "Screen"
                    symbol = content1 == nil ? "display" : "film"
                    filled = content1 != nil
                    isScreen = false
                    mediaURL = content1
                }
            case .secondary:
                let content = hasSelectedScreen ? content1 : content2
                title = content?.lastPathComponent ?? "Content"
                symbol = "film"
                filled = content != nil
                isScreen = false
                mediaURL = content
            case .camera:
                title = "Camera"
                symbol = "video"
                filled = cameraID != nil
                isScreen = false
                mediaURL = nil
            case .card:
                title = "Title Card"
                symbol = "textformat"
                filled = true
                isScreen = false
                mediaURL = nil
            }
            return RecordLayoutSlot(
                id: slot.id,
                role: slot.role,
                title: title,
                symbol: symbol,
                rect: rect,
                shape: slot.shape,
                fit: slot.fit,
                isCamera: slot.role == .camera,
                isScreen: isScreen,
                isMirrored: slot.isMirrored,
                opacity: slot.effectiveOpacity,
                border: slot.border,
                shadow: slot.shadow,
                hasShadow: slot.hasShadow,
                visualBorder: slot.visualBorder,
                backdropStyle: slot.backdropStyle ?? .none,
                isLocked: slot.isLocked,
                isHidden: slot.isHidden,
                zOrder: slot.zOrder,
                filled: filled,
                mediaURL: mediaURL
            )
        }
    }

    /// Unified Z-ordered list of visible slots and custom overlay parts matching `CompositeRenderer.compose(...)`.
    func stageLayers(in size: CGSize) -> [RecordStageLayerItem] {
        let visibleSlots = layoutSlots(in: size).filter { !$0.isHidden }
        let visibleParts = activeLayout.resolvedOverlayFrames(
            canvasWidth: Double(size.width),
            canvasHeight: Double(size.height),
            origin: .topLeft,
            snapToPixels: false
        ).filter { !$0.0.isHidden }

        var entries: [(item: RecordStageLayerItem, kindRank: Int, arrayIndex: Int)] = []
        entries.reserveCapacity(visibleSlots.count + visibleParts.count)
        for (idx, slot) in visibleSlots.enumerated() {
            entries.append((.slot(slot), 0, idx))
        }
        for (idx, pair) in visibleParts.enumerated() {
            entries.append((.part(pair.0, pair.1), 1, idx))
        }
        entries.sort { lhs, rhs in
            if lhs.item.zOrder != rhs.item.zOrder {
                return lhs.item.zOrder < rhs.item.zOrder
            }
            if lhs.kindRank != rhs.kindRank {
                return lhs.kindRank < rhs.kindRank
            }
            return lhs.arrayIndex < rhs.arrayIndex
        }
        return entries.map(\.item)
    }

    var screenDisplayLabel: String {
        switch screen {
        case .none: return "Screen"
        case .picker: return pickerScreenFilter?.displayName ?? screenPreview.activeDisplayName ?? "Selected Screen"
        case .display(let id): return screenTargets?.display(withID: id)?.name ?? "Display \(id)"
        case .window(let id): return screenTargets?.window(withID: id)?.displayName ?? "Window \(id)"
        case .application(let bundle, _):
            return screenTargets?.application(bundleIdentifier: bundle)?.name ?? screenPreview.activeDisplayName ?? "App"
        }
    }

    // MARK: Layout Studio Actions & History

    private func applyTemplateLayoutSelection(_ template: CompositeLayout, previousLayoutID: String) {
        guard activeLayout != template else { return }
        pushLayoutUndoSnapshot(
            label: "Switch Layout to \(template.name)",
            layout: activeLayout,
            layoutID: previousLayoutID
        )
        activeLayout = template
        dragBaselineLayout = nil
        selectedStudioPartID = nil
        composite.syncStudioLayoutFromCapture(template)
        persistCaptureActiveLayout()
    }

    private func pushLayoutUndoSnapshot(label: String, layout: CompositeLayout, layoutID snapshotLayoutID: String? = nil) {
        layoutUndoStack.append(LayoutUndoSnapshot(
            label: label,
            layout: layout,
            layoutID: snapshotLayoutID ?? layoutID,
            selectedPartID: selectedStudioPartID,
            background: background,
            content1: content1,
            content2: content2
        ))
        if layoutUndoStack.count > maxLayoutUndoDepth {
            layoutUndoStack.removeFirst(layoutUndoStack.count - maxLayoutUndoDepth)
        }
        layoutRedoStack.removeAll()
        syncLayoutHistoryFlags()
    }

    private func syncLayoutHistoryFlags() {
        canUndoLayout = !layoutUndoStack.isEmpty
        canRedoLayout = !layoutRedoStack.isEmpty
        undoLayoutTitle = layoutUndoStack.last.map { "Undo \($0.label)" }
        redoLayoutTitle = layoutRedoStack.last.map { "Redo \($0.label)" }
    }

    private func persistCaptureActiveLayout() {
        guard !isUsingStreamDefaultLayout else { return }
        let toSave: CompositeLayout? = hasCustomizedActiveLayout ? activeLayout : nil
        try? RecordLayoutAssetStore.saveCaptureActiveLayout(toSave)
    }

    /// Updates `activeLayout` live during a drag or slider adjustment without creating an Undo entry per tick.
    func previewLayoutChange(_ updated: CompositeLayout) {
        if dragBaselineLayout == nil {
            dragBaselineLayout = activeLayout
        }
        activeLayout = updated
    }

    /// Commits the live previewed `activeLayout` once after a drag, resize, slider, or text field edit finishes.
    func commitPreviewedLayoutChange(label: String) {
        commitLayoutChange(activeLayout, label: label)
    }

    /// Commits a Layout Studio edit to Undo/Redo history, syncs to Composite, persists Capture layout, and records Automation.
    func commitLayoutChange(_ updated: CompositeLayout, label: String) {
        let baseline = dragBaselineLayout ?? activeLayout
        dragBaselineLayout = nil
        guard updated != baseline else { return }
        pushLayoutUndoSnapshot(label: label, layout: baseline)
        activeLayout = updated
        composite.syncStudioLayoutFromCapture(updated)
        composite.recordStudioAutomationStep(label, change: .layoutStudio(updated))
        persistCaptureActiveLayout()
    }

    func undoLayout() {
        guard let snapshot = layoutUndoStack.popLast() else { return }
        layoutRedoStack.append(LayoutUndoSnapshot(
            label: snapshot.label,
            layout: activeLayout,
            layoutID: layoutID,
            selectedPartID: selectedStudioPartID,
            background: background,
            content1: content1,
            content2: content2
        ))
        dragBaselineLayout = nil
        let previousLoading = loadingSetup
        loadingSetup = true
        layoutID = snapshot.layoutID
        background = snapshot.background
        content1 = snapshot.content1
        content2 = snapshot.content2
        loadingSetup = previousLoading
        activeLayout = snapshot.layout
        selectedStudioPartID = snapshot.selectedPartID
        syncLayoutHistoryFlags()
        composite.syncStudioLayoutFromCapture(activeLayout)
        persistCaptureActiveLayout()
        setupChanged(true)
    }

    func redoLayout() {
        guard let snapshot = layoutRedoStack.popLast() else { return }
        layoutUndoStack.append(LayoutUndoSnapshot(
            label: snapshot.label,
            layout: activeLayout,
            layoutID: layoutID,
            selectedPartID: selectedStudioPartID,
            background: background,
            content1: content1,
            content2: content2
        ))
        dragBaselineLayout = nil
        let previousLoading = loadingSetup
        loadingSetup = true
        layoutID = snapshot.layoutID
        background = snapshot.background
        content1 = snapshot.content1
        content2 = snapshot.content2
        loadingSetup = previousLoading
        activeLayout = snapshot.layout
        selectedStudioPartID = snapshot.selectedPartID
        syncLayoutHistoryFlags()
        composite.syncStudioLayoutFromCapture(activeLayout)
        persistCaptureActiveLayout()
        setupChanged(true)
    }

    private func studioPartName(for id: String, in layout: CompositeLayout? = nil) -> String {
        let target = layout ?? activeLayout
        if let part = target.customPart(id: id) {
            return part.name
        }
        if let slot = target.slot(id: id, aspectClass: .landscape) {
            switch slot.role {
            case .background: return "Background"
            case .focus: return "Screen"
            case .secondary: return "Content"
            case .camera: return "Camera"
            case .card: return "Title Card"
            }
        }
        return id
    }

    func bringToFront(partID: String? = nil) {
        guard let id = partID ?? selectedStudioPartID else { return }
        let updated = activeLayout.bringingToFront(id: id)
        commitLayoutChange(updated, label: "Bring Part to Front · \(studioPartName(for: id))")
    }

    func bringForward(partID: String? = nil) {
        guard let id = partID ?? selectedStudioPartID else { return }
        let updated = activeLayout.bringingForward(id: id)
        commitLayoutChange(updated, label: "Bring Part Forward · \(studioPartName(for: id))")
    }

    func sendBackward(partID: String? = nil) {
        guard let id = partID ?? selectedStudioPartID else { return }
        let updated = activeLayout.sendingBackward(id: id)
        commitLayoutChange(updated, label: "Send Part Backward · \(studioPartName(for: id))")
    }

    func sendToBack(partID: String? = nil) {
        guard let id = partID ?? selectedStudioPartID else { return }
        let updated = activeLayout.sendingToBack(id: id)
        commitLayoutChange(updated, label: "Send Part to Back · \(studioPartName(for: id))")
    }

    func applyStyle(_ style: RecordPartStyle, to partID: String) {
        let updated = activeLayout.applyingStyle(style, to: partID)
        let baseline = dragBaselineLayout ?? activeLayout
        dragBaselineLayout = nil
        guard updated != baseline else { return }
        let partName = studioPartName(for: partID)
        let actionLabel = "Apply Style · \(partName)"
        pushLayoutUndoSnapshot(label: actionLabel, layout: baseline)
        activeLayout = updated
        composite.syncStudioLayoutFromCapture(updated)
        composite.recordStudioAutomationStep(actionLabel, change: .partStyle(targetID: partID, style: style))
        persistCaptureActiveLayout()
    }

    func copyStyle(from partID: String, in layout: CompositeLayout? = nil, aspectClass: CompositeAspectClass? = nil) {
        let targetLayout = layout ?? activeLayout
        if let slot = targetLayout.slot(id: partID, aspectClass: aspectClass) {
            copiedPartStyle = RecordPartStyle.capturing(from: slot, id: "clipboard-style", name: "Copied Style")
        } else if let part = targetLayout.customPart(id: partID) {
            copiedPartStyle = RecordPartStyle.capturing(from: part, id: "clipboard-style", name: "Copied Style")
        }
    }

    func pasteStyle(to partID: String) {
        guard let copiedPartStyle else { return }
        applyStyle(copiedPartStyle, to: partID)
    }

    func saveCustomStyle(
        from partID: String,
        name: String,
        in layout: CompositeLayout? = nil,
        aspectClass: CompositeAspectClass? = nil
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let targetLayout = layout ?? activeLayout
        let styleID = "user-\(UUID().uuidString.prefix(8).lowercased())"
        let captured: RecordPartStyle
        if let slot = targetLayout.slot(id: partID, aspectClass: aspectClass) {
            captured = RecordPartStyle.capturing(from: slot, id: styleID, name: trimmed)
        } else if let part = targetLayout.customPart(id: partID) {
            captured = RecordPartStyle.capturing(from: part, id: styleID, name: trimmed)
        } else {
            return
        }
        userStyles.append(captured)
        saveUserStyles()
    }

    func renameCustomStyle(id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = userStyles.firstIndex(where: { $0.id == id }) else { return }
        userStyles[idx].name = trimmed
        saveUserStyles()
    }

    func deleteCustomStyle(id: String) {
        userStyles.removeAll { $0.id == id }
        saveUserStyles()
    }

    private func saveUserStyles() {
        do {
            try RecordLayoutAssetStore.saveUserStyles(userStyles)
            onSuccess?("save your styles")
        } catch {
            onFailure?(Self.failure("save your styles", unaffected: "The change lasts until you quit Lutty.", error))
        }
    }

    private func saveUserLayouts() {
        do {
            try RecordLayoutAssetStore.saveUserLayouts(userLayouts)
            onSuccess?("save your layouts")
        } catch {
            onFailure?(Self.failure("save your layouts", unaffected: "The change lasts until you quit Lutty.", error))
        }
    }

    func saveNamedLayout(name: String, from sourceLayout: CompositeLayout? = nil) -> CompositeLayout? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var saved = sourceLayout ?? activeLayout
        saved.id = "user-layout-\(UUID().uuidString.prefix(8).lowercased())"
        saved.name = trimmed
        let nextNumber = max(10, (userLayouts.map(\.number).max() ?? 9) + 1)
        saved.number = nextNumber
        guard (try? saved.validate()) != nil else { return nil }
        userLayouts.append(saved)
        saveUserLayouts()
        return saved
    }

    func selectNamedLayout(_ saved: CompositeLayout) {
        commitLayoutChange(saved, label: "Use Layout \(saved.name)")
        selectedStudioPartID = nil
    }

    func deleteNamedLayout(id: String) {
        userLayouts.removeAll { $0.id == id }
        saveUserLayouts()
    }

    private func captureSourceSize(for partID: String) -> CGSize? {
        if let part = activeLayout.customPart(id: partID) {
            if case let .image(path, _) = part.content,
               let img = RecordStudioAssetCache.overlayImage(path: path),
               img.size.width > 0, img.size.height > 0 {
                return img.size
            }
            return nil
        }
        guard let slot = activeLayout.slot(id: partID) else { return nil }
        switch slot.role {
        case .camera:
            if let cam = selectedCamera, let w = cam.activeWidth, let h = cam.activeHeight, w > 0, h > 0 {
                return CGSize(width: w, height: h)
            }
            if let file = plan?.files.first(where: { $0.kind == .camera }),
               let w = file.width, let h = file.height, w > 0, h > 0 {
                return CGSize(width: w, height: h)
            }
            return nil
        case .focus:
            if hasSelectedScreen {
                if let liveSize = screenPreview.contentPixelSize, liveSize.width > 0, liveSize.height > 0 {
                    return liveSize
                }
                if let native = screenPixelSize, native.width > 0, native.height > 0 {
                    return CGSize(width: native.width, height: native.height)
                }
            }
            if let url = content1, MediaFormats.isStill(url),
               let img = RecordStudioAssetCache.overlayImage(path: url.path),
               img.size.width > 0, img.size.height > 0 {
                return img.size
            }
            return nil
        case .secondary:
            let url = hasSelectedScreen ? content1 : content2
            if let url, MediaFormats.isStill(url),
               let img = RecordStudioAssetCache.overlayImage(path: url.path),
               img.size.width > 0, img.size.height > 0 {
                return img.size
            }
            return nil
        case .background:
            if let url = background, MediaFormats.isStill(url),
               let img = RecordStudioAssetCache.overlayImage(path: url.path),
               img.size.width > 0, img.size.height > 0 {
                return img.size
            }
            return nil
        case .card:
            return CGSize(width: 1920, height: 1080)
        }
    }

    func addTextPart(text: String = "Speaker Name") {
        let existingIDs = Set(activeLayout.slots.map(\.id) + (activeLayout.customParts ?? []).map(\.id))
        let newID = Self.uniqueOverlayPartID(prefix: "text", existing: existingIDs)
        let maxZ = activeLayout.slots.map(\.zOrder).max() ?? 0
        let maxPartZ = activeLayout.customParts?.map(\.zOrder).max() ?? maxZ
        let part = CompositeOverlayPart(
            id: newID,
            name: "Text Label",
            content: .text(CompositeOverlayTextSpec(
                text: text,
                fontName: "HelveticaNeue-Bold",
                fontScale: 0.34,
                textColorHex: "#FFFFFF",
                alignment: .center,
                backgroundHex: "#111318CC",
                backgroundCornerFraction: 0.24,
                paddingFraction: 0.14
            )),
            frame: CompositeRect(x: 0.30, y: 0.80, width: 0.40, height: 0.11),
            shape: .pill,
            zOrder: max(maxZ, maxPartZ) + 1,
            opacity: 1.0,
            border: CompositeSlotBorder(widthFraction: 0.004, colorHex: "#FFFFFF2E"),
            shadow: CompositeSlotShadow(opacity: 0.32, blurFraction: 0.016, offsetYFraction: 0.008),
            backdropStyle: .darkCard
        )
        let updated = activeLayout.addingCustomPart(part)
        commitLayoutChange(updated, label: "Add Text Overlay")
        selectedStudioPartID = newID
    }

    func addImagePart(from url: URL, at normalizedCenter: CGPoint? = nil) {
        let standardized = url.standardizedFileURL
        let importedPath: String
        do {
            importedPath = try RecordLayoutAssetStore.importBorderImage(from: standardized)
        } catch {
            onFailure?(Self.failure("add the picture", unaffected: "The layout is unchanged.", error))
            return
        }
        onSuccess?("add the picture")
        overlaySourcePathsByImportedPath[importedPath] = standardized.path
        let existingIDs = Set(activeLayout.slots.map(\.id) + (activeLayout.customParts ?? []).map(\.id))
        let newID = Self.uniqueOverlayPartID(prefix: "image", existing: existingIDs)
        let maxZ = activeLayout.slots.map(\.zOrder).max() ?? 0
        let maxPartZ = activeLayout.customParts?.map(\.zOrder).max() ?? maxZ
        let width = 0.24
        let height = 0.24
        let centerX = normalizedCenter.map { Double($0.x) } ?? 0.82
        let centerY = normalizedCenter.map { Double($0.y) } ?? 0.18
        let frame = CompositeLayoutGeometry.clamped(CompositeRect(
            x: centerX - width * 0.5,
            y: centerY - height * 0.5,
            width: width,
            height: height
        ))
        let label = url.deletingPathExtension().lastPathComponent
        let part = CompositeOverlayPart(
            id: newID,
            name: label.isEmpty ? "Image Overlay" : label,
            content: .image(path: importedPath, fit: .fit),
            frame: frame,
            shape: .rectangle,
            zOrder: max(maxZ, maxPartZ) + 1
        )
        let updated = activeLayout.addingCustomPart(part)
        commitLayoutChange(updated, label: "Add Image Overlay")
        selectedStudioPartID = newID
    }

    func importVisualBorderImage(from url: URL, for partID: String) {
        let importedPath: String
        do {
            importedPath = try RecordLayoutAssetStore.importBorderImage(from: url)
        } catch {
            onFailure?(Self.failure("add the border picture", unaffected: "The layout is unchanged.", error))
            return
        }
        onSuccess?("add the border picture")
        let updated: CompositeLayout
        if activeLayout.slot(id: partID) != nil {
            updated = activeLayout.updatingSlot(id: partID) { slot in
                var spec = slot.visualBorder ?? VisualBorderSpec()
                spec.assetID = nil
                spec.relativePath = importedPath
                slot.visualBorder = spec
                slot.styleID = nil
            }
        } else if activeLayout.customPart(id: partID) != nil {
            updated = activeLayout.updatingCustomPart(id: partID) { part in
                var spec = part.visualBorder ?? VisualBorderSpec()
                spec.assetID = nil
                spec.relativePath = importedPath
                part.visualBorder = spec
                part.styleID = nil
            }
        } else {
            return
        }
        commitLayoutChange(updated, label: "Import Visual Border")
    }

    func importCustomFont(from url: URL, for partID: String) {
        let imported: (relativePath: String, postScriptName: String?)
        do {
            imported = try RecordLayoutAssetStore.importFont(from: url)
        } catch {
            onFailure?(Self.failure("add the font", unaffected: "The layout is unchanged.", error))
            return
        }
        onSuccess?("add the font")
        let updated = activeLayout.updatingCustomPart(id: partID) { part in
            guard case var .text(spec) = part.content else { return }
            spec.fontAssetPath = imported.relativePath
            if let psName = imported.postScriptName, !psName.isEmpty {
                spec.fontName = psName
            }
            part.content = .text(spec)
        }
        commitLayoutChange(updated, label: "Import Custom Font")
    }

    func resetPartToTemplate(partID: String) {
        guard let template = CompositeLayout.builtIn(id: layoutID),
              let originalSlot = template.slot(id: partID) else { return }
        let updated = activeLayout.updatingSlot(id: partID) { slot in
            slot = originalSlot
        }
        commitLayoutChange(updated, label: "Reset Part to Template")
    }

    func resetLayoutToTemplate() {
        guard let template = CompositeLayout.builtIn(id: layoutID) else { return }
        commitLayoutChange(template, label: "Reset Layout to Template")
        selectedStudioPartID = nil
    }

    func captureStudioAdapter() -> RecordLayoutStudioAdapter {
        RecordLayoutStudioAdapter(
            layout: activeLayout,
            logicalCanvasSize: CGSize(width: 1920, height: 1080),
            selectedPartID: selectedStudioPartID,
            baseDirectory: nil,
            userStyles: userStyles,
            userLayouts: userLayouts,
            copiedStyle: copiedPartStyle,
            isEditable: phase == .idle,
            canUndo: canUndoLayout,
            canRedo: canRedoLayout,
            undoTitle: undoLayoutTitle,
            redoTitle: redoLayoutTitle,
            snapEnabled: studioSnapEnabled,
            showSafeMargins: studioShowSafeMargins,
            assignableSources: [],
            onSelectPart: { [weak self] id in self?.selectedStudioPartID = id },
            onPreviewLayout: { [weak self] updated in self?.previewLayoutChange(updated) },
            onCommitLayout: { [weak self] updated, label in self?.commitLayoutChange(updated, label: label) },
            onCommitPreviewedLayout: { [weak self] label in self?.commitPreviewedLayoutChange(label: label) },
            onApplyStyle: { [weak self] style, id in self?.applyStyle(style, to: id) },
            onCopyStyle: { [weak self] id in self?.copyStyle(from: id) },
            onPasteStyle: { [weak self] id in self?.pasteStyle(to: id) },
            onSaveStyle: { [weak self] id, name in self?.saveCustomStyle(from: id, name: name) },
            onRenameStyle: { [weak self] id, name in self?.renameCustomStyle(id: id, name: name) },
            onDeleteStyle: { [weak self] id in self?.deleteCustomStyle(id: id) },
            onSaveNamedLayout: { [weak self] name in
                guard let self, let saved = self.saveNamedLayout(name: name) else { return }
                self.selectNamedLayout(saved)
            },
            onSelectNamedLayout: { [weak self] saved in self?.selectNamedLayout(saved) },
            onDeleteNamedLayout: { [weak self] id in self?.deleteNamedLayout(id: id) },
            onApplyLayoutToAllScenes: nil,
            onAddTextPart: { [weak self] in self?.addTextPart() },
            onAddImagePart: { [weak self] url, pt in self?.addImagePart(from: url, at: pt) },
            onImportVisualBorder: { [weak self] url, id in self?.importVisualBorderImage(from: url, for: id) },
            onImportFont: { [weak self] url, id in self?.importCustomFont(from: url, for: id) },
            onResetPart: { [weak self] id in self?.resetPartToTemplate(partID: id) },
            onResetLayout: { [weak self] in self?.resetLayoutToTemplate() },
            onSwitchPresetLayout: { [weak self] presetID in self?.layoutID = presetID },
            onUndo: { [weak self] in self?.undoLayout() },
            onRedo: { [weak self] in self?.redoLayout() },
            onSetSnapEnabled: { [weak self] enabled in self?.studioSnapEnabled = enabled },
            onSetShowSafeMargins: { [weak self] shown in self?.studioShowSafeMargins = shown },
            onAssignSource: nil,
            onSetFocusRegion: nil,
            sourceSizeForPart: { [weak self] id in self?.captureSourceSize(for: id) },
            onDropMediaOnSlot: { [weak self] urls, slot, normPoint in
                self?.dropCaptureMedia(urls, on: slot, at: normPoint)
            },
            onRevealLayoutSection: { [weak self] in
                self?.revealAndHighlightSection("record.layout")
            },
            onExitStudio: isLayoutStudioOpen ? { [weak self] in
                self?.exitLayoutStudio()
            } : nil
        )
    }

    func compositeStudioAdapter() -> RecordLayoutStudioAdapter {
        let comp = composite
        let canvasSize = CGSize(
            width: max(2, comp.project.output.width),
            height: max(2, comp.project.output.height)
        )
        let aspectClass = CompositeAspectClass.classify(
            width: Double(canvasSize.width),
            height: Double(canvasSize.height)
        )
        let visualSources = comp.project.sources
            .filter(\.role.isVisual)
            .map { (id: $0.id, label: CompositeWorkspace.displayLabel(for: $0)) }

        return RecordLayoutStudioAdapter(
            layout: comp.activeEditableLayout,
            logicalCanvasSize: canvasSize,
            selectedPartID: comp.selectedStudioPartID,
            baseDirectory: comp.baseDirectory,
            userStyles: userStyles,
            userLayouts: userLayouts,
            copiedStyle: copiedPartStyle,
            isEditable: !comp.isPlaying,
            canUndo: comp.canUndo,
            canRedo: comp.canRedo,
            undoTitle: comp.undoTitle,
            redoTitle: comp.redoTitle,
            snapEnabled: comp.studioSnapEnabled,
            showSafeMargins: comp.studioShowSafeMargins,
            assignableSources: visualSources,
            onSelectPart: { [weak comp] id in comp?.selectedStudioPartID = id },
            onPreviewLayout: { [weak comp] updated in comp?.previewStudioLayout(updated) },
            onCommitLayout: { [weak comp] updated, label in comp?.commitStudioLayout(updated, label: label) },
            onCommitPreviewedLayout: { [weak comp] label in comp?.commitPreviewedStudioLayout(label: label) },
            onApplyStyle: { [weak comp] style, id in comp?.applyStudioStyle(style, to: id) },
            onCopyStyle: { [weak self, weak comp] id in
                guard let self, let comp else { return }
                self.copyStyle(from: id, in: comp.activeEditableLayout, aspectClass: aspectClass)
            },
            onPasteStyle: { [weak self, weak comp] id in
                guard let style = self?.copiedPartStyle else { return }
                comp?.applyStudioStyle(style, to: id)
            },
            onSaveStyle: { [weak self, weak comp] id, name in
                guard let self, let comp else { return }
                self.saveCustomStyle(from: id, name: name, in: comp.activeEditableLayout, aspectClass: aspectClass)
            },
            onRenameStyle: { [weak self] id, name in self?.renameCustomStyle(id: id, name: name) },
            onDeleteStyle: { [weak self] id in self?.deleteCustomStyle(id: id) },
            onSaveNamedLayout: { [weak self, weak comp] name in
                guard let self, let comp,
                      let saved = self.saveNamedLayout(name: name, from: comp.activeEditableLayout) else { return }
                comp.selectNamedUserLayout(saved)
            },
            onSelectNamedLayout: { [weak comp] saved in comp?.selectNamedUserLayout(saved) },
            onDeleteNamedLayout: { [weak self] id in self?.deleteNamedLayout(id: id) },
            onApplyLayoutToAllScenes: { [weak comp] in comp?.applyActiveLayoutToAllScenes() },
            onAddTextPart: { [weak comp] in comp?.addStudioTextPart() },
            onAddImagePart: { [weak comp] url, pt in comp?.addStudioImagePart(from: url, at: pt) },
            onImportVisualBorder: { [weak comp] url, id in comp?.importStudioVisualBorder(from: url, for: id) },
            onImportFont: { [weak comp] url, id in comp?.importStudioFont(from: url, for: id) },
            onResetPart: { [weak comp] id in comp?.resetStudioPartToTemplate(id) },
            onResetLayout: { [weak comp] in comp?.resetStudioLayoutToTemplate() },
            onSwitchPresetLayout: { [weak comp] presetID in comp?.switchLayout(id: presetID) },
            onUndo: { [weak comp] in comp?.undo() },
            onRedo: { [weak comp] in comp?.redo() },
            onSetSnapEnabled: { [weak comp] enabled in comp?.studioSnapEnabled = enabled },
            onSetShowSafeMargins: { [weak comp] shown in comp?.studioShowSafeMargins = shown },
            onAssignSource: { [weak comp] role, sourceID in
                comp?.updateSelectedScene("Assign Slot Source") { scene in
                    if role == .focus {
                        scene.focusSourceID = sourceID
                    } else if role == .secondary {
                        scene.secondarySourceID = sourceID
                    }
                }
            },
            onSetFocusRegion: { [weak comp] region in
                comp?.updateSelectedScene("Set Focus Region") { scene in
                    scene.focusRegion = region
                }
            },
            sourceSizeForPart: { [weak comp] id in comp?.sourceSize(for: id) },
            onDropMediaOnSlot: { [weak comp] urls, slot, normPoint in
                guard let comp, !urls.isEmpty else { return }
                if let slot {
                    comp.addSourceURLs(urls, assignFirstToSlotRole: slot.role)
                } else if urls.count == 1, let only = urls.first, MediaFormats.isStill(only) {
                    comp.addStudioImagePart(from: only, at: normPoint)
                } else {
                    comp.addSourceFilesWithSmartRoles(urls, fitStarterLayout: comp.project.sources.isEmpty)
                }
            },
            onRevealLayoutSection: { [weak self] in
                self?.revealAndHighlightSection("record.composite.scene")
            },
            onEnterFocusRegionMode: { [weak comp] in
                comp?.enterFocusRegionEditing()
            },
            onFixSourceInEditor: { [weak comp] slotRole, targetPage in
                comp?.requestFixSlotSourceInEditor(slotRole: slotRole, targetPage: targetPage)
            }
        )
    }

    /// Applies one or more dropped media files onto Capture's Layout Studio canvas as a single undoable commit.
    private func dropCaptureMedia(_ urls: [URL], on slot: CompositeSlot?, at normPoint: CGPoint) {
        guard phase == .idle else { return }
        let validURLs: [URL] = urls.compactMap { raw in
            let standardized = raw.standardizedFileURL
            var isDir: ObjCBool = false
            guard standardized.isFileURL,
                  FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDir),
                  !isDir.boolValue,
                  MediaFormats.isStill(standardized) || MediaFormats.isVideo(standardized) else {
                return nil
            }
            return standardized
        }
        guard !validURLs.isEmpty else { return }

        if validURLs.count == 1, let only = validURLs.first {
            if let slot {
                switch slot.role {
                case .background:
                    setAttachment(only, for: .background, flashSlot: .background)
                case .focus:
                    setAttachment(only, for: .content1, flashSlot: .focus)
                case .secondary:
                    setAttachment(only, for: hasSelectedScreen ? .content1 : .content2, flashSlot: .secondary)
                case .camera, .card:
                    if MediaFormats.isStill(only) {
                        addImageOverlayAttachment(only, at: normPoint)
                    } else {
                        setContentAttachment(only)
                    }
                }
            } else if MediaFormats.isStill(only) {
                addImageOverlayAttachment(only, at: normPoint)
            } else {
                setContentAttachment(only)
            }
            return
        }

        // Batch multi-file drop into ONE undoable snapshot.
        var nextBackground = background
        var nextContent1 = content1
        var nextContent2 = content2
        var nextLayout = activeLayout
        var addedOverlayID: String?
        var flashRole: CompositeSlotRole?

        func appendOverlay(_ url: URL, offsetIndex: Int) {
            guard MediaFormats.isStill(url),
                  let importedPath = try? RecordLayoutAssetStore.importBorderImage(from: url) else { return }
            overlaySourcePathsByImportedPath[importedPath] = url.path
            let existingIDs = Set(nextLayout.slots.map(\.id) + (nextLayout.customParts ?? []).map(\.id))
            let newID = Self.uniqueOverlayPartID(prefix: "image", existing: existingIDs)
            let maxZ = nextLayout.slots.map(\.zOrder).max() ?? 0
            let maxPartZ = nextLayout.customParts?.map(\.zOrder).max() ?? maxZ
            let width = 0.24
            let height = 0.24
            let shift = Double(offsetIndex) * 0.03
            let centerX = Double(normPoint.x) + shift
            let centerY = Double(normPoint.y) + shift
            let frame = CompositeLayoutGeometry.clamped(CompositeRect(
                x: centerX - width * 0.5,
                y: centerY - height * 0.5,
                width: width,
                height: height
            ))
            let label = url.deletingPathExtension().lastPathComponent
            let part = CompositeOverlayPart(
                id: newID,
                name: label.isEmpty ? "Image Overlay" : label,
                content: .image(path: importedPath, fit: .fit),
                frame: frame,
                shape: .rectangle,
                zOrder: max(maxZ, maxPartZ) + 1
            )
            nextLayout = nextLayout.addingCustomPart(part)
            addedOverlayID = newID
        }

        func assignContent(_ url: URL) {
            if nextContent1 == nil || nextContent1?.standardizedFileURL == url {
                nextContent1 = url
                flashRole = flashRole ?? (hasSelectedScreen ? .secondary : .focus)
            } else if nextContent2 == nil {
                nextContent2 = url
                flashRole = flashRole ?? .secondary
            } else {
                nextContent1 = url
                flashRole = flashRole ?? (hasSelectedScreen ? .secondary : .focus)
            }
        }

        var overlayOffset = 0
        for (index, url) in validURLs.enumerated() {
            if index == 0, let slot {
                switch slot.role {
                case .background:
                    nextBackground = url
                    flashRole = .background
                case .focus:
                    nextContent1 = url
                    flashRole = .focus
                case .secondary:
                    if hasSelectedScreen {
                        nextContent1 = url
                    } else {
                        nextContent2 = url
                    }
                    flashRole = .secondary
                case .camera, .card:
                    if MediaFormats.isStill(url) {
                        appendOverlay(url, offsetIndex: overlayOffset)
                        overlayOffset += 1
                    } else {
                        assignContent(url)
                    }
                }
            } else if MediaFormats.isStill(url) {
                appendOverlay(url, offsetIndex: overlayOffset)
                overlayOffset += 1
            } else {
                assignContent(url)
            }
        }

        let changed = nextBackground != background
            || nextContent1 != content1
            || nextContent2 != content2
            || nextLayout != activeLayout
        guard changed else { return }

        pushLayoutUndoSnapshot(label: "Attach Dropped Media", layout: activeLayout)
        background = nextBackground
        content1 = nextContent1
        content2 = nextContent2
        if nextLayout != activeLayout {
            activeLayout = nextLayout
            composite.syncStudioLayoutFromCapture(nextLayout)
            persistCaptureActiveLayout()
        }
        if let addedOverlayID {
            selectedStudioPartID = addedOverlayID
        }
        if let flashRole {
            flashSlotHighlight(flashRole)
        }
    }

    private static func uniqueOverlayPartID(prefix: String, existing: Set<String>) -> String {
        var n = 1
        while existing.contains("\(prefix)-\(n)") { n += 1 }
        return "\(prefix)-\(n)"
    }

    // MARK: Setup changes

    /// The devices Lutty picked by itself become the person's choice once a take uses them, so a missing one is noticed.
    private func rememberDevicesUsed() {
        guard chosenSetup == nil else { return }
        var preferences = LuttySettings.shared.record
        if preferences.camera == nil, missingDevices[.camera] == nil { preferences.camera = cameraID }
        if preferences.microphone == nil, missingDevices[.microphone] == nil { preferences.microphone = microphoneID }
        if preferences != LuttySettings.shared.record { LuttySettings.shared.record = preferences }
    }

    private func persistSettings() {
        var prefs = LuttySettings.shared.record
        // Quick Capture's own sources last for its recording, so the chosen ones stay in Settings.
        if chosenSetup == nil {
            // With no device to choose from, None wasn't a choice.
            func saved(_ stream: RecordStreamKind, _ id: String?, before: String?,
                       in devices: [RecordCaptureDeviceDescriptor]) -> String? {
                missingDevices[stream]?.id ?? id ?? (before == nil && devices.isEmpty ? nil : RecordPreferences.none)
            }
            prefs.camera = saved(.camera, cameraID, before: prefs.camera, in: cameras)
            prefs.microphone = saved(.microphone, microphoneID, before: prefs.microphone, in: microphones)
            prefs.screen = SavedScreenChoice.valueToSave(
                selectionSaved: screen.saved,
                isEphemeralPicker: screen == .picker,
                missingScreen: missingScreen,
                previousSaved: prefs.screen
            )
        }
        prefs.systemAudio = systemAudio
        prefs.separateVoiceFile = separateVoiceFile
        prefs.cameraCodec = cameraCodec.rawValue
        prefs.screenCodec = screenCodec.rawValue
        prefs.screenFrameRate = screenFrameRate
        prefs.screenFullRetina = screenFullRetina
        prefs.showsCursor = showsCursor
        prefs.recordPointerLog = recordPointerLog
        prefs.copyAttachments = copyAttachments
        if !isUsingStreamDefaultLayout {
            prefs.layoutID = layoutID
        }
        // While a saved project owns the takes directory, keep the app-global preference untouched.
        prefs.sessionsFolder = (projectTakesDirectoryOverride != nil
            ? (globalSessionsFolderBeforeProject ?? sessionsFolder)
            : sessionsFolder).path
        prefs.name = name
        LuttySettings.shared.record = prefs
    }

    private func setupChanged(_ changed: Bool) {
        guard changed, !loadingSetup else { return }
        persistSettings()
        stream.syncFromRecordState()
        // The plan describes setup; a take in progress keeps the plan it started with.
        if phase == .idle { refreshPlan() }
        refreshMonitors()
    }

    /// Debounces session name edits so typing does not run synchronous settings writes or disk scans per keystroke.
    private func nameChanged(_ changed: Bool) {
        guard changed, !loadingSetup else { return }
        nameDebounceTask?.cancel()
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled, let self else { return }
            self.nameDebounceTask = nil
            self.cleanupStorage.setTask(nil, forKey: "nameDebounce")
            self.persistSettings()
            self.stream.syncFromRecordState()
            if self.phase == .idle { self.refreshPlan() }
        }
        nameDebounceTask = task
        cleanupStorage.setTask(task, forKey: "nameDebounce")
    }

    private func flushPendingNameEdit() {
        guard let pending = nameDebounceTask else { return }
        pending.cancel()
        nameDebounceTask = nil
        cleanupStorage.setTask(nil, forKey: "nameDebounce")
        persistSettings()
        if phase == .idle {
            if hasAnySource {
                do {
                    plan = try RecordPlanner.plan(
                        planSettings(),
                        camera: selectedCamera,
                        screenPixelSize: screenPixelSize
                    )
                    planError = nil
                } catch {
                    plan = nil
                    planError = Self.describe(error)
                }
            } else {
                plan = nil
                planError = nil
            }
            refreshPlan()
        }
    }

    private static func placeholderScreenChoice(for targetKind: RecordDeviceMetadata.ScreenTargetKind) -> RecordScreenChoice {
        switch targetKind {
        case .display: .display(id: CGMainDisplayID())
        case .window: .window(id: 0)
        case .application: .application(bundleIdentifier: "picker.application")
        }
    }

    /// The setup as `RecordPlanner` takes it.
    func planSettings() -> RecordPlanSettings {
        let screenChoice: RecordScreenChoice?
        if screen == .picker, let filter = pickerScreenFilter {
            screenChoice = Self.placeholderScreenChoice(for: filter.targetKind)
        } else {
            screenChoice = screen.choice
        }
        let hasScreen = screenChoice != nil
        return RecordPlanSettings(
            cameraDeviceID: cameraID,
            microphoneDeviceID: microphoneID,
            screen: screenChoice,
            systemAudio: hasScreen && systemAudio,
            separateVoiceFile: microphoneID != nil && separateVoiceFile,
            cameraCodec: cameraCodec,
            screenCodec: screenCodec,
            screenFrameRate: screenFrameRate,
            screenFullRetina: screenFullRetina,
            showsCursor: showsCursor,
            recordPointerLog: recordPointerLog,
            backgroundPath: background?.path,
            contentPaths: [content1, content2].compactMap { $0?.path },
            copyAttachments: copyAttachments,
            layoutID: layoutID,
            sessionsFolder: sessionsFolder,
            name: name,
            microphoneChannelMode: selectedMicrophoneSupportsMultiChannel ? microphoneChannelMode : .monoMix,
            cameraHDR: selectedCameraSupportsHDR && cameraHDR)
    }

    /// Plans the next take off `@MainActor`, numbering it after the takes already in the session folder.
    private func makePlanAsync() async throws -> RecordPlan {
        let settings = planSettings()
        let camera = selectedCamera
        let pixels = screenPixelSize
        return try await Task.detached(priority: .userInitiated) {
            let first = try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels)
            let existing = Self.takeNumbers(in: first.sessionFolder)
            guard !existing.isEmpty else { return first }
            return try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels,
                                          existingTakeNumbers: existing)
        }.value
    }

    func refreshPlan() {
        setupPlanGeneration &+= 1
        let generation = setupPlanGeneration
        setupPlanTask?.cancel()
        let folder = sessionsFolder
        let shouldPlan = hasAnySource
        if !shouldPlan {
            plan = nil
            planError = nil
        }
        let settings = shouldPlan ? planSettings() : nil
        let camera = shouldPlan ? selectedCamera : nil
        let pixels = shouldPlan ? screenPixelSize : nil
        let task = Task { [weak self] in
            let outcome: (planResult: Result<RecordPlan, Error>?, volumeMissing: Bool, freeBytes: Int64?) =
                await Task.detached(priority: .userInitiated) {
                    let planResult: Result<RecordPlan, Error>?
                    if let settings {
                        planResult = Result {
                            let first = try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels)
                            let existing = Self.takeNumbers(in: first.sessionFolder)
                            guard !existing.isEmpty else { return first }
                            return try RecordPlanner.plan(settings, camera: camera, screenPixelSize: pixels,
                                                          existingTakeNumbers: existing)
                        }
                    } else {
                        planResult = nil
                    }
                    let missing = RecordDiskSpace.isVolumeMissing(for: folder)
                    let free = missing ? nil : RecordDiskSpace.availableBytes(near: folder)
                    return (planResult, missing, free)
                }.value
            guard !Task.isCancelled, let self, self.setupPlanGeneration == generation else { return }
            self.setupPlanTask = nil
            self.cleanupStorage.setTask(nil, forKey: "setupPlan")
            if let planResult = outcome.planResult {
                switch planResult {
                case .success(let resolved):
                    self.plan = resolved
                    self.planError = nil
                case .failure(let error):
                    self.plan = nil
                    self.planError = Self.describe(error)
                }
            }
            if outcome.volumeMissing != self.saveVolumeMissing {
                self.saveVolumeMissing = outcome.volumeMissing
            }
            self.freeBytes = outcome.freeBytes
            self.lastDiskCheckHostNS = Self.currentHostNanoseconds()
        }
        setupPlanTask = task
        cleanupStorage.setTask(task, forKey: "setupPlan")
    }

    /// The chosen screen target's native pixel size, before the 4K cap the planner applies.
    private var screenPixelSize: RecordScreenPixelSize? {
        switch screen {
        case .none:
            return nil
        case .picker:
            guard let filter = pickerScreenFilter else { return nil }
            return try? RecordScreenCaptureSizing.resolvedPixelSize(
                fromContentRect: filter.contentRect,
                pointPixelScale: filter.pointPixelScale,
                maxLongEdge: nil)
        case .display, .window, .application:
            guard let choice = screen.choice, let targets = screenTargets else { return nil }
            let defaultScale = Double(NSScreen.main?.backingScaleFactor ?? 2)
            return RecordScreenCaptureSizing.nativePixelSize(
                for: choice.captureTarget,
                in: targets,
                defaultScale: defaultScale)
        }
    }

    // MARK: System screen picker & temporary window exclusion

    /// Presents macOS's `SCContentSharingPicker` for per-session screen consent without persistent TCC permission.
    func presentScreenPicker() {
        guard screenSetupLockedReason == nil else { return }
        pickerScreenError = nil
        screenSharingPicker.present(
            onSelect: { [weak self] filter in
                guard let self, self.screenSetupLockedReason == nil else { return }
                self.pickerScreenFilter = filter
                self.pickerScreenError = nil
                if self.screen == .picker {
                    self.setupChanged(true)
                } else {
                    self.screen = .picker
                }
            },
            onCancel: {},
            onFailure: { [weak self] error in
                self?.pickerScreenError = Self.describe(error)
            }
        )
    }

    /// Temporarily hides one Lutty window from screen capture while a picker-selected capture is active,
    /// leaving `RecordControlPanel` (already `.none`) untouched and deduplicating already-saved windows.
    private func excludeLuttyWindowIfNeeded(_ window: NSWindow) {
        if window is RecordControlPanel || window is StreamOutputWindow { return }
        let original = window.sharingType
        guard original != .none else { return }
        if cleanupStorage.appendExcludedWindowIfNeeded(window, originalSharingType: original) {
            window.sharingType = .none
        }
    }

    /// Synchronizes Lutty window exclusion across live picker preview and active picker recording
    /// without double-hiding or prematurely restoring during preview-to-recording handoff.
    private func updatePickerWindowExclusion() {
        let shouldExclude = pickerExclusionForPreview || pickerExclusionForRecording
        if shouldExclude {
            if !pickerWindowExclusionActive {
                excludeLuttyWindowsForPickerCapture()
            }
        } else if pickerWindowExclusionActive {
            restoreExcludedWindows()
        }
    }

    /// Temporarily hides Lutty's windows from screen capture while a picker-selected capture is active,
    /// leaving `RecordControlPanel` (already `.none`) untouched and preserving each window's original sharing type.
    private func excludeLuttyWindowsForPickerCapture() {
        pickerWindowExclusionActive = true
        for window in NSApp.windows {
            excludeLuttyWindowIfNeeded(window)
        }
    }

    /// Restores every Lutty window's original `sharingType` once picker capture stops, cancels, or fails.
    private func restoreExcludedWindows() {
        pickerWindowExclusionActive = false
        let saved = cleanupStorage.takeExcludedWindows()
        for entry in saved {
            entry.window?.sharingType = entry.sharingType
        }
    }

    // MARK: Unfinished take recovery

    /// Scans up to depth 2 under `sessionsFolder` (`<SessionFolder>/<Take N>/session.json`) off `@MainActor`
    /// for `.inProgress` takes that can be recovered, skipping the active recording's take directory.
    func scanUnfinishedTakes() {
        recoveryScanGeneration &+= 1
        let generation = recoveryScanGeneration
        recoveryScanTask?.cancel()
        let folder = sessionsFolder
        let activePath = takeDirectory?.standardizedFileURL.path
        let task = Task { [weak self] in
            let found: [RecordUnfinishedTake] = await Task.detached(priority: .utility) {
                Self.findUnfinishedTakes(in: folder, skippingTakePath: activePath)
            }.value
            guard !Task.isCancelled, let self, self.recoveryScanGeneration == generation else { return }
            self.recoveryScanTask = nil
            self.cleanupStorage.setTask(nil, forKey: "recoveryScan")
            let currentActive = self.takeDirectory?.standardizedFileURL.path
            let filtered = currentActive == nil
                ? found
                : found.filter { $0.takeDirectory.standardizedFileURL.path != currentActive }
            if filtered != self.unfinishedTakes {
                self.unfinishedTakes = filtered
            }
        }
        recoveryScanTask = task
        cleanupStorage.setTask(task, forKey: "recoveryScan")
    }

    /// Recovers one unfinished take off `@MainActor`, updating `unfinishedTakes`, `recoveryNotice`, and the plan.
    func recoverUnfinishedTake(_ take: RecordUnfinishedTake) {
        guard phase == .idle, recoveringTakePath == nil else { return }
        recoveringTakePath = take.takeDirectory.path
        recoveryNotice = nil
        let directory = take.takeDirectory
        Task { [weak self] in
            let outcome: Result<RecordTakeInspection, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    let inspection = try await RecordCaptureWriter.recoverUnfinishedTake(at: directory)
                    return .success(inspection)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.recoveringTakePath = nil
            switch outcome {
            case .success(let inspection):
                self.unfinishedTakes.removeAll { $0.id == take.id }
                self.showRecovery(
                    take, outcome: inspection.session.status == .partiallyRecovered ? .recovered : .nothingToPlay)
                if self.phase == .idle {
                    self.refreshPlan()
                    self.scanUnfinishedTakes()
                }
            case .failure(let error):
                self.showRecovery(take, outcome: .failed(Self.describe(error)))
                if self.phase == .idle {
                    self.scanUnfinishedTakes()
                }
            }
        }
    }

    private func showRecovery(_ take: RecordUnfinishedTake, outcome: TakeRecoveryNotice.Outcome) {
        let notice = TakeRecoveryNotice(takeTitle: take.title, outcome: outcome, takeDirectory: take.takeDirectory)
        recoveryNotice = notice
        luttyAnnounce(RecordNotice.spoken(notice.severity, title: notice.title, message: notice.message),
                      urgent: notice.severity == .error)
        MenuBarCompanion.shared.refreshFromRecord()
    }

    func dismissRecoveryNotice() { recoveryNotice = nil }

    /// Opens the take that was just recovered in Review.
    func openRecoveredTake() {
        guard let notice = recoveryNotice, notice.canOpen else { return }
        recoveryNotice = nil
        openTakeInReview(takeDirectory: notice.takeDirectory)
    }

    func postponeUnfinishedTakes() { postponedUnfinishedTakes = true }

    /// Takes interrupted in the saved Save To folder, for showing at launch. It needs no Record workspace, touches
    /// no camera or microphone, and returns nothing until Record has been used.
    static func unfinishedTakesInSavedFolder() async -> [RecordUnfinishedTake] {
        guard LuttySettings.shared.hasUsedRecord else { return [] }
        let folder = loaded?.sessionsFolder
            ?? LuttySettings.shared.record.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? defaultSessionsFolder
        let active = loaded?.takeDirectory?.standardizedFileURL.path
        return await Task.detached(priority: .utility) {
            findUnfinishedTakes(in: folder, skippingTakePath: active)
        }.value
    }

    private nonisolated static func findUnfinishedTakes(
        in sessionsFolder: URL,
        skippingTakePath activeTakePath: String?
    ) -> [RecordUnfinishedTake] {
        guard !RecordDiskSpace.isVolumeMissing(for: sessionsFolder) else { return [] }
        let fm = FileManager.default
        guard let sessionDirs = try? fm.contentsOfDirectory(
            at: sessionsFolder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [RecordUnfinishedTake] = []
        for sessionDir in sessionDirs {
            guard let sessionValues = try? sessionDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  sessionValues.isDirectory == true,
                  sessionValues.isSymbolicLink != true else {
                continue
            }
            guard let takeDirs = try? fm.contentsOfDirectory(
                at: sessionDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for takeDir in takeDirs {
                guard let takeValues = try? takeDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      takeValues.isDirectory == true,
                      takeValues.isSymbolicLink != true else {
                    continue
                }
                if let activeTakePath, takeDir.standardizedFileURL.path == activeTakePath {
                    continue
                }
                let manifestURL = takeDir.appendingPathComponent(RecordSession.manifestFileName, isDirectory: false)
                guard fm.fileExists(atPath: manifestURL.path) else { continue }
                guard let session = try? RecordSession.load(fromTakeDirectory: takeDir),
                      session.status == .inProgress else {
                    continue
                }
                if isTakeDirectoryActivelyOwned(takeDir) {
                    continue
                }
                results.append(RecordUnfinishedTake(
                    takeDirectory: takeDir,
                    name: session.name,
                    takeNumber: session.takeNumber,
                    sessionFolderName: sessionDir.lastPathComponent,
                    startedAt: session.createdAt
                ))
            }
        }
        return results.sorted { lhs, rhs in
            if lhs.sessionFolderName != rhs.sessionFolderName {
                return lhs.sessionFolderName.localizedStandardCompare(rhs.sessionFolderName) == .orderedDescending
            }
            return lhs.takeNumber > rhs.takeNumber
        }
    }

    /// Probes the take directory's `RecordTakeOwner` `flock` non-blockingly so active takes owned by
    /// another process (such as `lutty-cli record run`) are never flagged for unfinished-take recovery.
    private nonisolated static func isTakeDirectoryActivelyOwned(_ takeDir: URL) -> Bool {
        let fd = takeDir.path.withCString { cPath in
            Darwin.open(cPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        }
        guard fd >= 0 else { return false }
        defer { _ = Darwin.close(fd) }
        while flock(fd, LOCK_SH | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            return code == EWOULDBLOCK
        }
        return false
    }

    // MARK: Devices and permissions

    func refreshPermissions() {
        var statuses: [RecordStreamKind: RecordCaptureAuthorizationStatus] = [:]
        for stream in RecordStreamKind.allCases {
            statuses[stream] = authorizer.authorizationStatus(for: stream)
        }
        guard statuses != permissions else { return }
        permissions = statuses
        // People on air must not keep seeing the last picture from a source that is no longer allowed.
        if !loadingSetup { stream.syncFromRecordState() }
    }

    /// Lists cameras and microphones again, keeping each choice. A chosen device that has gone is never replaced:
    /// `missingDevices` says so until it returns. A recording in progress keeps its devices unless on air after
    /// its recorded camera ended, in which case the returning camera can feed the live broadcast again.
    func refreshDevices(saved: RecordPreferences? = nil) {
        devicesLoaded = true
        cameras = discovery.devices(for: .camera).filter(\.isConnected)
        microphones = discovery.devices(for: .microphone).filter(\.isConnected)
        RecordDevicePreferenceStore.rememberDeviceNames(cameras + microphones)
        let canResolveAll = phase == .idle || phase == .review || saved != nil
        let canResolveLiveCamera = !canResolveAll && stream.isOnAir && recordedCameraEnded
        guard canResolveAll || canResolveLiveCamera else { return }
        let names = RecordDevicePreferenceStore.deviceNames
        let camera = resolveDevice(.camera, saved: saved.map(\.camera), current: cameraID, in: cameras, names: names)
        let before = missingDevices
        var missing = before
        missing[.camera] = camera.missing
        let microphone: CaptureDeviceResolver.Resolution?
        if canResolveAll {
            let resolvedMic = resolveDevice(.microphone, saved: saved.map(\.microphone), current: microphoneID,
                                            in: microphones, names: names)
            missing[.microphone] = resolvedMic.missing
            microphone = resolvedMic
        } else {
            microphone = nil
        }
        if before[.camera] != nil, missing[.camera] == nil {
            dismissedNoticeIDs.remove(RecordNotice.missingID(.camera))
        }
        if missing != before { missingDevices = missing }
        // Tell Stream before clearing `cameraID` so readiness and notices update together without double announcements.
        if saved == nil, stream.isOnAir, let lostCamera = missing[.camera], lostCamera != before[.camera] {
            dismissedNoticeIDs.remove(RecordNotice.missingID(.camera))
            stream.cameraLostWhileOnAir(lostCamera)
        }
        resolvingDevices = true
        if cameraID != camera.deviceID { cameraID = camera.deviceID }
        if let microphone, microphoneID != microphone.deviceID { microphoneID = microphone.deviceID }
        resolvingDevices = false
        // At launch the notice in Record is enough. A device that goes while Lutty is open is said at once.
        guard saved == nil else { return }
        let streamsToReport: [RecordStreamKind] = canResolveAll ? [.camera, .microphone] : [.camera]
        for kind in streamsToReport {
            guard let device = missing[kind], device != before[kind] else { continue }
            if kind == .camera, stream.isOnAir { continue }
            announceMissing(kind, device.message)
        }
    }

    private func announceMissing(_ stream: RecordStreamKind, _ message: String) {
        dismissedNoticeIDs.remove(RecordNotice.missingID(stream))
        onStatusNotice?(message)
        luttyAnnounce(RecordNotice.spoken(.warning, message: message))
    }

    /// `saved` is the choice in Settings when loading it: `.some(nil)` means none was ever made.
    private func resolveDevice(_ stream: RecordStreamKind, saved: String??, current: String?,
                               in devices: [RecordCaptureDeviceDescriptor],
                               names: [String: String]) -> CaptureDeviceResolver.Resolution {
        if let saved {
            let wantsNone = saved == RecordPreferences.none
            return CaptureDeviceResolver.resolve(stream, wantedID: wantsNone ? nil : saved, wantsNone: wantsNone,
                                                 connected: devices, knownNames: names)
        }
        let preferences = LuttySettings.shared.record
        let neverChosen = (stream == .camera ? preferences.camera : preferences.microphone) == nil
        return CaptureDeviceResolver.resolveRefresh(
            stream,
            currentID: current,
            missingID: missingDevices[stream]?.id,
            neverChosen: neverChosen,
            isOnAir: self.stream.isOnAir,
            connected: devices,
            knownNames: names
        )
    }

    /// Picking a device replaces the missing one as the person's choice.
    private func forgetMissingIfChosen(_ stream: RecordStreamKind) {
        guard !resolvingDevices, missingDevices[stream] != nil else { return }
        missingDevices[stream] = nil
    }

    /// A choice made in a picker. None may be chosen while the ID is already None, because the chosen device is missing.
    func chooseDevice(_ id: String?, for stream: RecordStreamKind) {
        // The missing device is still listed. Picking it again can't bring it back until it is connected.
        let connected = stream == .camera ? cameras : microphones
        if let id, id == missingDevices[stream]?.id, !connected.contains(where: { $0.id == id }) { return }
        let wasMissing = missingDevices[stream] != nil
        missingDevices[stream] = nil
        switch stream {
        case .camera: cameraID = id
        case .microphone: microphoneID = id
        case .screen: return
        }
        if wasMissing { setupChanged(true) }
    }

    /// A screen chosen from a list. A recent window may have a new number, or be gone.
    func chooseScreen(_ selection: RecordScreenSelection) {
        screen = present(selection) ?? selection
        if screenTargets != nil, present(selection) == nil { refreshScreenTargets() }
    }

    /// Looks again for the chosen window, display or app that wasn't there.
    func lookForMissingScreen() {
        if missingScreen != nil { refreshScreenTargets() }
    }

    /// Lists displays, windows and apps to record. Needs screen recording permission. Lutty's own windows are left out.
    func refreshScreenTargets() {
        refreshPermissions()
        guard permission(.screen) == .authorized, !loadingScreenTargets else { return }
        loadingScreenTargets = true
        let task = Task { [weak self] in
            defer { self?.cleanupStorage.setTask(nil, forKey: "screenTargets") }
            do {
                let found = try await SystemRecordScreenTargetDiscovery().discoverTargets()
                guard !Task.isCancelled else { return }
                self?.receiveScreenTargets(found)
                self?.onSuccess?("list your displays and windows")
            } catch {
                guard !Task.isCancelled else { return }
                self?.loadingScreenTargets = false
                self?.onFailure?(Self.failure("list your displays and windows", error))
            }
        }
        cleanupStorage.setTask(task, forKey: "screenTargets")
    }

    /// Lists the screen targets again before a take, so it is sized from the window or display as it is now.
    /// Returns a message when the chosen target has gone, or the list could not be read.
    private func rediscoverChosenScreenTarget() async -> String? {
        if screen == .picker {
            return pickerScreenFilter != nil ? nil : "Choose a screen to record in Sources."
        }
        guard screen != .none else { return nil }
        do {
            let found = try await SystemRecordScreenTargetDiscovery().discoverTargets()
            receiveScreenTargets(found, resetMissing: false)
            guard present(screen) != nil else {
                return MissingSourceText.message(.screen, requestedID: screen.saved,
                                                 name: captureChoices.names[screen.saved])
            }
            return nil
        } catch {
            return "Lutty couldn’t check the screen to record: \(Self.describe(error))"
        }
    }

    private static func contains(_ selection: RecordScreenSelection, in targets: RecordScreenShareableTargets?) -> Bool {
        switch selection {
        case .none, .picker: true
        case .display(let id): targets?.display(withID: id) != nil
        case .window(let id): targets?.window(withID: id) != nil
        case .application(let bundle, _): targets?.application(bundleIdentifier: bundle) != nil
        }
    }

    func preferredDisplayID(forApplication bundleIdentifier: String) -> UInt32? {
        screenTargets?.preferredDisplayID(forApplication: bundleIdentifier)
    }

    private func receiveScreenTargets(_ found: RecordScreenShareableTargets, resetMissing: Bool = true) {
        let pid = ProcessInfo.processInfo.processIdentifier
        let bundle = Bundle.main.bundleIdentifier
        let windows = found.windows.filter { window in
            window.ownerProcessID != pid && window.isOnScreen
                && !(window.title?.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
        }
        let apps = found.applications.filter { $0.processID != pid && $0.bundleIdentifier != bundle }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let isFirstList = screenTargets == nil
        screenTargets = RecordScreenShareableTargets(displays: found.displays, windows: windows, applications: apps)
        loadingScreenTargets = false
        // A window that closed, a display that is not connected or an app that is not running reads as None until it
        // is back. It stays the person's choice, and Record says that it is missing.
        let wanted = missingScreen.map { RecordScreenSelection(saved: $0) } ?? screen
        let found = present(wanted)
        if found == nil, resetMissing, phase == .idle || phase == .review {
            let wasMissing = missingScreen != nil
            resolvingScreen = true
            missingScreen = wanted.saved
            screen = .none
            resolvingScreen = false
            if !wasMissing, !isFirstList, let missingScreenMessage { announceMissing(.screen, missingScreenMessage) }
        } else {
            if let found, found != screen || missingScreen != nil {
                resolvingScreen = true
                missingScreen = nil
                screen = found
                resolvingScreen = false
            }
            if case .application(let bundle, displayID: let id) = screen,
               let id, screenTargets?.display(withID: id) == nil {
                screen = .application(bundle, displayID: preferredDisplayID(forApplication: bundle))
            }
            if phase == .idle {
                refreshPlan()
            }
        }
    }

    /// The selection as it is now: a window may have a new number. Nil when it isn't there.
    private func present(_ selection: RecordScreenSelection) -> RecordScreenSelection? {
        guard case .window(let id) = selection else {
            return Self.contains(selection, in: screenTargets) ? selection : nil
        }
        let known = recentScreenTargets.first { $0.savedValue == selection.saved }
        return ChosenWindow.find(id, ownerBundleIdentifier: known?.windowOwner, title: known?.windowTitle,
                                 in: screenTargets?.windows ?? []).map(RecordScreenSelection.window)
    }

    /// For example "“Keynote — Lesson” isn’t open."
    var missingScreenMessage: String? {
        guard let missingScreen else { return nil }
        return MissingSourceText.message(.screen, requestedID: missingScreen, name: missingScreenName)
    }

    var missingScreenName: String? { missingScreen.flatMap { captureChoices.names[$0] } }

    /// Every chosen source that isn't there, for example "Shure MV7 isn’t connected." Nothing records meanwhile.
    var missingSourcesMessage: String? {
        let messages = [missingDevices[.camera]?.message, missingDevices[.microphone]?.message, missingScreenMessage]
            .compactMap { $0 }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }

    /// The names and other facts about the chosen sources that Quick Capture needs.
    private var captureChoices: CaptureChoices {
        let saved = LuttySettings.shared.record
        return CaptureChoices(camera: saved.camera, microphone: saved.microphone, screen: missingScreen ?? screen.saved,
                              deviceNames: RecordDevicePreferenceStore.deviceNames, recentScreens: recentScreenTargets)
    }

    /// Asks for one stream's permission, or opens System Settings when it was refused before.
    func requestPermission(_ stream: RecordStreamKind) {
        switch permission(stream) {
        case .notDetermined:
            Task { [weak self] in
                guard let self else { return }
                _ = await authorizer.requestAccess(for: stream)
                if stream == .screen { screenPermissionRequested = true }
                refreshPermissions()
                if stream == .screen { refreshScreenTargets() }
                refreshDevices()
                refreshMonitors()
            }
        case .denied, .restricted, .authorized:
            openPrivacySettings(stream)
        }
    }

    func openPrivacySettings(_ stream: RecordStreamKind) {
        let anchor = switch stream {
        case .camera: "Privacy_Camera"
        case .microphone: "Privacy_Microphone"
        case .screen: "Privacy_ScreenCapture"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    private func observeSystem() {
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            cleanupStorage.addObserver(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.refreshDevices()
                    self?.refreshMonitors()
                }
            })
        }
        // Returning from System Settings may have changed a permission.
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.appActive = true
                let before = self.permissions
                self.refreshPermissions()
                if before != self.permissions {
                    self.refreshDevices()
                    self.refreshScreenTargets()
                } else {
                    self.lookForMissingScreen()
                }
                self.refreshMonitors()
            }
        })
        // A display was connected or disconnected.
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                      object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.screenTargets != nil else { return }
                self.refreshScreenTargets()
            }
        })
        // Switching away (⌘Tab) keeps live preview & meter running while Lutty's window remains visible (Plan 89).
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.appActive = false
                self?.refreshMonitors()
            }
        })
        for windowNote in [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ] {
            cleanupStorage.addObserver(center.addObserver(forName: windowNote, object: nil,
                                                          queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let visible = self.recomputeWindowVisible()
                    guard visible != self.windowVisible else { return }
                    self.windowVisible = visible
                    self.refreshMonitors()
                }
            })
        }
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didHideNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.windowVisible else { return }
                self.windowVisible = false
                self.refreshMonitors()
            }
        })
        cleanupStorage.addObserver(center.addObserver(forName: NSApplication.didUnhideNotification, object: nil,
                                                      queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let visible = self.recomputeWindowVisible()
                guard visible != self.windowVisible else { return }
                self.windowVisible = visible
                self.refreshMonitors()
            }
        })
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didExposeNotification] {
            cleanupStorage.addObserver(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.pickerWindowExclusionActive else { return }
                    for window in NSApp.windows {
                        self.excludeLuttyWindowIfNeeded(window)
                    }
                }
            })
        }
        // Forced sleep (lid close or Apple Menu › Sleep) interrupts hardware; hold sleep back until files finish.
        sleepHandler = DeskSleep { [weak self] in
            await self?.finishRecordingForSleep()
        }
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        cleanupStorage.addWorkspaceObserver(workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.finishedForSleep = false
                self.stream.allowScreenRestart()
                self.refreshMonitors()
                self.stream.verifyOutputAfterWake()
            }
        })
    }

    /// Stops and finishes an active recording before macOS completes a forced sleep.
    /// Invoked via `DeskSleep`, which holds sleep back until this returns (up to macOS's 30-second limit).
    private func finishRecordingForSleep() async {
        // The saved take leads back to setup, which would open the camera and screen just as the Mac sleeps.
        // The Mac can say twice that it is going to sleep, so a second time doesn't undo this.
        if phase != .idle && phase != .review { finishedForSleep = true }
        switch phase {
        case .recording:
            await stopRecording(
                interruption: RecordInterruption(
                    reason: .systemSleep,
                    detail: "The Mac went to sleep."))
        case .starting:
            let startupTask = flowTask
            await startupTask?.value
            if phase == .recording {
                await stopRecording(
                    interruption: RecordInterruption(
                        reason: .systemSleep,
                        detail: "The Mac went to sleep."))
            }
        case .finalising:
            await stopTask?.value
        case .preparing, .countdown:
            cancelCountdown()
            await releaseMonitors()
        case .idle, .review:
            break
        }
    }

    // MARK: Live meter and camera preview

    /// The Capture stage tells the model when it is on screen, so the camera and microphone are only open then.
    func setStageVisible(_ visible: Bool) {
        guard stageVisible != visible else { return }
        stageVisible = visible
        if visible {
            windowVisible = recomputeWindowVisible()
            refreshPermissions()
            refreshDevices()
            if screenTargets == nil { refreshScreenTargets() }
            if phase == .idle { refreshPlan() }
            scanUnfinishedTakes()
            refreshSessionTakes()
        }
        refreshMonitors()
    }

    private func recomputeWindowVisible() -> Bool {
        let mainWindows = NSApp.windows.filter { $0.canBecomeMain }
        guard !mainWindows.isEmpty else { return true }
        return mainWindows.contains { window in
            !window.isMiniaturized && window.isVisible && window.occlusionState.contains(.visible)
        }
    }

    private var monitorSection: RecordMonitorSection {
        switch section {
        case .capture: .capture
        case .composite: .composite
        case .stream: .stream
        }
    }

    private var monitorPhase: RecordMonitorPhase {
        switch phase {
        case .idle: .idle
        case .preparing: .preparing
        case .countdown: .countdown
        case .starting: .starting
        case .recording: .recording
        case .finalising: .finalising
        case .review: .review
        }
    }

    /// Evaluates `RecordMonitorPolicy` to drive live camera preview, microphone meter, and screen preview.
    /// Keeps all monitors running across `⌘Tab` whenever Lutty's window stays visible; pauses on occlusion,
    /// miniaturization, explicit Pause Preview, leaving Capture, or recording transitions.
    func refreshMonitors() {
        guard !finishedForSleep else { return }
        let screenAuthorizedOrPicker: Bool = switch screen {
        case .none: false
        case .picker: pickerScreenFilter != nil
        case .display, .window, .application: permission(.screen) == .authorized
        }

        let input = RecordMonitorInput(
            stageVisible: stageVisible,
            section: monitorSection,
            phase: monitorPhase,
            appActive: appActive,
            windowVisible: windowVisible,
            previewPaused: previewPaused,
            hasCamera: cameraID != nil,
            cameraAuthorized: permission(.camera) == .authorized,
            hasMicrophone: microphoneID != nil,
            microphoneAuthorized: permission(.microphone) == .authorized,
            hasScreen: hasSelectedScreen,
            screenAuthorizedOrPicker: screenAuthorizedOrPicker,
            streamPreviewActive: section == .stream,
            streamOnAir: stream.isOnAir,
            recordedCameraEnded: recordedCameraEnded,
            recordedScreenEnded: recordedScreenEnded
        )
        let decision = RecordMonitorPolicy.evaluate(input)
        if previewSuspensionReason != decision.suspensionReason {
            previewSuspensionReason = decision.suspensionReason
        }

        switch decision.camera {
        case .run:
            cameraMonitorEpoch &+= 1
            cameraStopTask?.cancel()
            cameraStopTask = nil
            if let cameraID {
                cameraPreview.start(deviceID: cameraID)
            }
        case .stop:
            stopCameraPreview()
        case .holdForRelease, .holdForRecording:
            break
        }

        switch decision.microphone {
        case .run:
            if let microphoneID {
                startMicMonitor(deviceID: microphoneID)
            }
        case .stop:
            stopMicMonitor()
        case .holdForRelease, .holdForRecording:
            break
        }

        switch decision.screen {
        case .run:
            if stream.isHoldingFailedScreenFeed { break }
            screenMonitorEpoch &+= 1
            screenStopTask?.cancel()
            screenStopTask = nil
            pickerExclusionForPreview = (screen == .picker)
            updatePickerWindowExclusion()
            let useStreamTarget = stream.isOnAir || section == .stream
            screenPreview.start(
                selection: screen,
                prebuiltFilter: screen == .picker ? pickerScreenFilter : nil,
                showsCursor: showsCursor,
                maxSize: useStreamTarget
                    ? stream.activeOutputDisplaySize.cgSize
                    : CGSize(
                        width: RecordScreenPreviewSupport.maxPreviewWidth,
                        height: RecordScreenPreviewSupport.maxPreviewHeight
                    ),
                frameRate: useStreamTarget
                    ? Double(stream.frameRate.rawValue)
                    : RecordScreenPreviewSupport.defaultPreviewFrameRate
            )
        case .stop:
            let stopState: RecordScreenPreview.State
            if !hasSelectedScreen {
                stopState = .idle
            } else if decision.suspensionReason == .pausedByUser {
                stopState = .paused
            } else if decision.suspensionReason == .windowOccluded {
                stopState = .occluded
            } else {
                stopState = .stopped
            }
            stopScreenPreview(leaving: stopState)
        case .holdForRelease, .holdForRecording:
            break
        }

        if (decision.camera == .run || decision.screen == .run) && (stream.isOnAir || section == .stream) {
            stream.attachPreviewTaps()
        }
    }

    /// A take was finished because the Mac is going to sleep. Previews stay closed until it wakes.
    private var finishedForSleep = false

    /// Whether the take being recorded has lost its camera. The take's own capture feeds Stream until then.
    private(set) var recordedCameraEnded = false

    /// Whether Stream gets the camera from the live preview, rather than from the take being recorded.
    var previewOwnsCameraFeed: Bool {
        switch phase {
        case .idle, .review: true
        case .recording, .finalising: recordedCameraEnded
        case .preparing, .countdown, .starting: false
        }
    }

    /// Why the camera can't be changed now. While on air, a lost recorded camera can be replaced for the broadcast.
    var cameraSetupLockedReason: String? {
        if stream.isOnAir, recordedCameraEnded, phase == .recording || phase == .finalising {
            return nil
        }
        return setupLockedReason
    }

    /// Whether the take being recorded has lost its screen. The take's own capture feeds Stream until then.
    private(set) var recordedScreenEnded = false

    /// Why the screen can't be changed now. While on air, a lost recorded screen can be replaced for the broadcast.
    var screenSetupLockedReason: String? {
        if stream.isOnAir, recordedScreenEnded, phase == .recording || phase == .finalising {
            return nil
        }
        return setupLockedReason
    }

    /// Whether Stream gets the screen from the live preview, rather than from the take being recorded.
    var previewOwnsScreenFeed: Bool {
        switch phase {
        case .idle, .review: true
        case .recording, .finalising: recordedScreenEnded
        case .preparing, .countdown, .starting: false
        }
    }

    /// Restarts the live screen preview for Stream's single automatic retry or manual Restart Screen action.
    /// Returns `false` when no screen feed can be started right now.
    func restartScreenPreviewForStream() -> Bool {
        guard previewOwnsScreenFeed else { return false }
        let canRun: Bool = switch screen {
        case .none: false
        case .picker: pickerScreenFilter != nil
        case .display, .window, .application: permission(.screen) == .authorized
        }
        guard canRun else { return false }
        screenMonitorEpoch &+= 1
        screenStopTask?.cancel()
        screenStopTask = nil
        pickerExclusionForPreview = (screen == .picker)
        updatePickerWindowExclusion()
        let useStreamTarget = stream.isOnAir || section == .stream
        screenPreview.start(
            selection: screen,
            prebuiltFilter: screen == .picker ? pickerScreenFilter : nil,
            showsCursor: showsCursor,
            maxSize: useStreamTarget
                ? stream.activeOutputDisplaySize.cgSize
                : CGSize(
                    width: RecordScreenPreviewSupport.maxPreviewWidth,
                    height: RecordScreenPreviewSupport.maxPreviewHeight
                ),
            frameRate: useStreamTarget
                ? Double(stream.frameRate.rawValue)
                : RecordScreenPreviewSupport.defaultPreviewFrameRate
        )
        if stream.isOnAir || section == .stream {
            stream.attachPreviewTaps()
        }
        return true
    }

    private var monitoredMicrophone: String?

    /// Runs meter work on the main actor and keeps it until it ends, so `releaseMonitors()` can wait for it.
    private func trackMicTask(_ work: @escaping @MainActor @Sendable () async -> Void) {
        let id = UUID()
        // The task runs on the main actor, so it cannot finish before it is stored.
        micTasks[id] = Task { @MainActor [weak self] in
            await work()
            self?.micTasks[id] = nil
        }
    }

    private func startMicMonitor(deviceID: String) {
        if monitor != nil, monitoredMicrophone == deviceID { return }
        stopMicMonitor()
        let controller = RecordAVCaptureController()
        monitor = controller
        monitoredMicrophone = deviceID
        monitorError = nil
        let effectiveMode = selectedMicrophoneSupportsMultiChannel ? microphoneChannelMode : .monoMix
        let audioConfig = RecordCaptureAudioConfig(
            sampleRate: RecordPlanner.audioSampleRate,
            channels: effectiveMode.outputChannelCount,
            selectedInputChannel: effectiveMode.selectedInputChannelIndex
        )
        let configuration = RecordAVMonitorConfiguration(microphone: audioConfig,
                                                         microphoneDeviceID: deviceID)
        let meterThrottle = RecordAudioMeterThrottle()
        trackMicTask { [weak self] in
            do {
                try await controller.startMonitoring(configuration: configuration, onAudioLevel: { [weak self] reading in
                    guard let delivered = meterThrottle.filter(reading) else { return }
                    Task { @MainActor [weak self] in self?.receiveLevel(delivered) }
                })
                // Stopped while starting: close the microphone again.
                if self?.monitor !== controller { await controller.cancel() }
            } catch {
                guard let self, monitor === controller else { return }
                monitor = nil
                monitoredMicrophone = nil
                micLevel = nil
                monitorError = Self.describe(error)
            }
        }
    }

    private func stopMicMonitor() {
        guard let controller = monitor else { return }
        monitor = nil
        monitoredMicrophone = nil
        micLevel = nil
        trackMicTask { await controller.cancel() }
    }

    /// Stops the camera preview unless something starts it again first.
    private func stopCameraPreview() {
        cameraMonitorEpoch &+= 1
        let epoch = cameraMonitorEpoch
        cameraStopTask?.cancel()
        cameraStopTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, self.cameraMonitorEpoch == epoch else { return }
            await self.cameraPreview.stop()
            if self.cameraMonitorEpoch == epoch {
                self.cameraStopTask = nil
            }
        }
    }

    /// Stops the screen preview unless something starts it again first.
    private func stopScreenPreview(leaving stopState: RecordScreenPreview.State) {
        screenMonitorEpoch &+= 1
        let epoch = screenMonitorEpoch
        screenStopTask?.cancel()
        pickerExclusionForPreview = false
        updatePickerWindowExclusion()
        screenStopTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, self.screenMonitorEpoch == epoch else { return }
            await self.screenPreview.stop(reason: stopState)
            if self.screenMonitorEpoch == epoch {
                self.screenStopTask = nil
            }
        }
    }

    /// Closes the preview camera, live screen preview, and the meter's microphone before the recording opens them,
    /// awaiting full teardown without clearing `pickerScreenFilter`.
    private func releaseMonitors() async {
        cameraMonitorEpoch &+= 1
        cameraStopTask?.cancel()
        cameraStopTask = nil
        screenMonitorEpoch &+= 1
        screenStopTask?.cancel()
        screenStopTask = nil
        pickerExclusionForPreview = false
        updatePickerWindowExclusion()
        stopMicMonitor()
        while let pending = micTasks.first {
            await pending.value.value
            micTasks[pending.key] = nil
        }
        await cameraPreview.stop()
        await screenPreview.stop(reason: .stopped)
    }

    private func receiveLevel(_ reading: RecordAudioMeterReading) {
        meters.ingestMicLevel(reading, elapsedSeconds: phase == .recording ? currentElapsedSeconds() : nil)
    }

    private func receiveSystemAudioLevel(_ reading: RecordAudioMeterReading) {
        meters.ingestSystemAudioLevel(reading, elapsedSeconds: phase == .recording ? currentElapsedSeconds() : nil)
    }

    // MARK: Recording

    /// ⌘Return and the Record button: start from setup, cancel a countdown, or stop a recording.
    func toggleRecording() {
        switch phase {
        case .idle: startRecording()
        case .countdown: cancelCountdown()
        case .recording: Task { await stopRecording() }
        default: break
        }
    }

    /// Asks for any missing permission, counts down from 3 and starts every chosen stream together.
    func startRecording() {
        lastStartRequest = .setup
        changedSourcesNotice = nil
        startRecordingFlow(skipCountdown: false)
    }

    /// Starts "Record while on air" immediately, without a 3-second countdown.
    func startRecordingForStream() {
        lastStartRequest = .setup
        changedSourcesNotice = nil
        startRecordingFlow(skipCountdown: true)
    }

    // MARK: Microphone Mute & Quick Capture (Plan 118)

    /// Mutes Lutty's own recording. On air without a recording there is nothing to mute, so it says where to do it.
    func toggleMicrophoneMute() {
        let control = liveState.recordingMicrophone
        if let reason = control.disabledReason {
            onStatusNotice?(reason)
            luttyAnnounce(reason)
            return
        }
        setMicrophoneMuted(!microphoneMuted)
    }

    func setMicrophoneMuted(_ muted: Bool) {
        guard microphoneMuted != muted else { return }
        microphoneMuted = muted
        coordinator?.setMicrophoneMuted(muted)
        resetMutedSpeech()
        controls.refresh()
        MenuBarCompanion.shared.refreshFromRecord()
        let notice = muted ? (liveState.mutedRecordingNotice ?? "Recording mic muted.") : "Recording mic on."
        onStatusNotice?(notice)
        luttyAnnounce(muted ? RecordNotice.spoken(.warning, message: notice) : notice)
    }

    private func resetMutedSpeech() {
        mutedSpeech = MutedSpeechDetector()
        if isSpeakingWhileMuted { isSpeakingWhileMuted = false }
    }

    private func receiveMutedLevel(_ reading: RecordAudioMeterReading) {
        guard microphoneMuted, phase == .recording else { return }
        guard mutedSpeech.hear(levelDBFS: reading.rmsDBFS, at: reading.hostNanoseconds) else { return }
        isSpeakingWhileMuted = true
        controls.refresh()
        luttyAnnounce("You’re muted in the recording.", urgent: true)
    }

    // MARK: A start that failed

    /// Says that nothing is being recorded, in the window, in the menu bar and out loud.
    private func reportStartFailure(_ failure: CaptureStartFailure) {
        startFailure = failure
        lastCaptureWasQuickCapture = false
        onStatusNotice?("\(CaptureStartFailure.title). \(failure.fullMessage)")
        luttyAnnounce(RecordNotice.spoken(.error, title: CaptureStartFailure.title, message: failure.fullMessage),
                      urgent: true)
        MenuBarCompanion.shared.captureDidFailToStart(failure)
    }

    func dismissStartFailure() {
        guard startFailure != nil else { return }
        startFailure = nil
        MenuBarCompanion.shared.refreshFromRecord()
    }

    func retryStart() {
        startFailure = nil
        switch lastStartRequest {
        case .setup: startRecording()
        case .quickCapture(let mode, let window):
            Task { await startQuickCapture(mode: mode, frontmostWindowID: window) }
        }
    }

    /// Does the one thing the failure asks for. The caller brings Record into view first when it isn't.
    func perform(_ step: CaptureStartFailure.NextStep) {
        switch step {
        case .openSystemSettings(let stream): openPrivacySettings(stream)
        case .chooseSources: revealSources()
        case .chooseSaveFolder:
            if section == .stream {
                revealAndHighlightSection("record.stream")
            } else {
                section = .capture
                revealAndHighlightSection("record.save")
            }
        case .tryAgain: retryStart()
        }
    }

    /// Opens the pickers for the camera, microphone and screen in whichever section is showing.
    func revealSources() {
        if section == .stream {
            revealAndHighlightSection("record.stream.sources")
        } else {
            section = .capture
            revealAndHighlightSection("record.sources")
        }
    }

    /// Why a start isn't possible now, with where to fix it.
    private func unavailableFailure(_ reason: String) -> CaptureStartFailure {
        if let blocked = requiredStreams.first(where: { [.denied, .restricted].contains(permission($0)) }) {
            return .permission(blocked)
        }
        if recoveringTakePath != nil {
            return CaptureStartFailure(message: "Lutty is still recovering a take.", nextStep: .tryAgain)
        }
        return CaptureStartFailure(
            message: reason,
            nextStep: saveVolumeMissing || diskStatus == .stop ? .chooseSaveFolder : .chooseSources)
    }

    func dismissNotice(_ id: String) { dismissedNoticeIDs.insert(id) }

    func dismissRelaunchError() { relaunchError = nil }

    func dismissPickerScreenError() { pickerScreenError = nil }

    func dismissChangedSources() { changedSourcesNotice = nil }

    func dismissMonitorError() { monitorError = nil }

    func dismissReviewError() { reviewError = nil }

    /// Snapshot of current Capture settings for Quick Capture resolution and availability checks.
    func currentPlanSettingsSnapshot() -> RecordPlanSettings {
        planSettings()
    }

    /// Snapshot of current devices, screen targets, permissions, and take numbers for Quick Capture.
    func quickCaptureEnvironment(frontmostWindowID: CGWindowID? = nil) -> QuickCaptureEnvironment {
        let existingTakes = plan.map { Self.takeNumbers(in: $0.sessionFolder) } ?? []
        let perms = QuickCapturePermissions(
            camera: permission(.camera),
            microphone: permission(.microphone),
            screen: permission(.screen)
        )
        return QuickCaptureEnvironment(
            cameras: cameras,
            microphones: microphones,
            screenTargets: screenTargets ?? RecordScreenShareableTargets(),
            permissions: perms,
            frontmostWindowID: frontmostWindowID,
            existingTakeNumbers: existingTakes,
            date: Date(),
            timeZone: .current
        )
    }

    /// The sources someone chose, including any that aren't there now.
    private func quickCaptureSettings() -> RecordPlanSettings {
        var settings = currentPlanSettingsSnapshot()
        settings.cameraDeviceID = missingDevices[.camera]?.id ?? settings.cameraDeviceID
        settings.microphoneDeviceID = missingDevices[.microphone]?.id ?? settings.microphoneDeviceID
        if let missingScreen { settings.screen = RecordScreenSelection(saved: missingScreen).choice }
        return settings
    }

    private func ensureQuickCaptureEnvironmentLoaded() async {
        refreshPermissions()
        if !devicesLoaded || (cameras.isEmpty && microphones.isEmpty) {
            refreshDevices()
        }
        // Listed again each time: a window may have opened or closed since.
        if permission(.screen) == .authorized,
           let found = try? await SystemRecordScreenTargetDiscovery().discoverTargets() {
            receiveScreenTargets(found)
        }
    }

    /// The sources before Quick Capture recorded others for one take.
    private struct ChosenSetup {
        let cameraID: String?
        let microphoneID: String?
        let missingDevices: [RecordStreamKind: MissingDevice]
        let screen: RecordScreenSelection
        let missingScreen: String?
        let pickerFilter: RecordPrebuiltScreenFilter?
    }
    private var chosenSetup: ChosenSetup?

    /// Puts the chosen sources back after a Quick Capture that recorded others.
    private func restoreChosenSetup() {
        guard let chosen = chosenSetup else { return }
        let wasLoading = loadingSetup
        loadingSetup = true
        resolvingDevices = true
        resolvingScreen = true
        cameraID = chosen.cameraID
        microphoneID = chosen.microphoneID
        missingDevices = chosen.missingDevices
        screen = chosen.screen
        missingScreen = chosen.missingScreen
        pickerScreenFilter = chosen.pickerFilter
        resolvingDevices = false
        resolvingScreen = false
        loadingSetup = wasLoading
        chosenSetup = nil
        refreshDevices()
        if phase == .idle { refreshPlan() }
    }

    /// Resolves and starts a Quick Capture take from the Menu Bar Companion, shortcuts, or Command Palette.
    func startQuickCapture(mode: QuickCaptureMode, frontmostWindowID: CGWindowID? = nil) async {
        if phase == .review {
            recordAnotherTake()
        }
        guard phase == .idle else {
            onStatusNotice?("Lutty is already recording.")
            return
        }
        flushPendingNameEdit()
        lastStartRequest = .quickCapture(mode, frontmostWindowID)
        changedSourcesNotice = nil
        await ensureQuickCaptureEnvironmentLoaded()
        guard phase == .idle else { return }
        var mode = mode
        var settings = quickCaptureSettings()
        // A screen shared through Choose Screen… belongs to this session, so only the setup knows it.
        if mode == .last || mode == .all, screen == .picker, pickerScreenFilter != nil {
            if missingDevices.isEmpty {
                lastCaptureWasQuickCapture = true
                startRecordingFlow(skipCountdown: !LuttySettings.shared.menuBarCountdown)
                return
            }
            // Only the missing devices are left to report.
            mode = .last
            settings.screen = nil
        }
        let result = QuickCaptureResolver.resolve(
            mode: mode,
            savedSettings: settings,
            choices: captureChoices,
            environment: quickCaptureEnvironment(frontmostWindowID: frontmostWindowID)
        )
        switch result {
        case .failure(let failure):
            reportStartFailure(.quickCapture(failure, mode: mode))
        case .success(let resolution):
            let resolved = resolution.settings
            // These sources are for this take. The chosen ones come back when it ends.
            if mode != .last {
                chosenSetup = ChosenSetup(cameraID: cameraID, microphoneID: microphoneID, missingDevices: missingDevices,
                                          screen: screen, missingScreen: missingScreen, pickerFilter: pickerScreenFilter)
            }
            let prevLoading = loadingSetup
            loadingSetup = true
            missingDevices = [:]
            cameraID = resolved.cameraDeviceID
            microphoneID = resolved.microphoneDeviceID
            switch resolved.screen {
            case .none:
                screen = .none
            case .display(let id):
                screen = .display(id)
            case .window(let id):
                screen = .window(id)
            case .application(let bundle, let displayID):
                screen = .application(bundle, displayID: displayID)
            }
            loadingSetup = prevLoading
            stream.syncFromRecordState()
            // The person isn't looking at Lutty, so a source left out is said out loud and in the menu bar.
            changedSourcesNotice = ChangedSourcesText.message(resolution.gaps)
            plan = resolution.plan
            planError = nil
            lastCaptureWasQuickCapture = true
            startRecordingFlow(skipCountdown: !LuttySettings.shared.menuBarCountdown)
            if let changedSourcesNotice, phase != .idle {
                MenuBarCompanion.shared.captureStartedWithOtherSources(changedSourcesNotice)
            }
            if phase == .idle {
                restoreChosenSetup()
                refreshPlan()
            }
        }
    }

    private func startRecordingFlow(skipCountdown: Bool) {
        flushPendingNameEdit()
        if let reason = recordUnavailableReason {
            // Pressing Record twice isn't a failure; anything else must not pass in silence.
            if phase == .idle { reportStartFailure(unavailableFailure(reason)) }
            return
        }
        reviewLoadGeneration &+= 1
        reviewLoadTask?.cancel()
        reviewLoadTask = nil
        cleanupStorage.setTask(nil, forKey: "reviewLoad")
        LuttySettings.shared.markRecordUsed()
        rememberDevicesUsed()
        startFailure = nil
        relaunchError = nil
        diskWarning = nil
        // What was closed during the last take may matter again in this one.
        dismissedNoticeIDs.subtract(["disk", "hotKey"])
        phase = .preparing
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.flowTask = nil
                self.cleanupStorage.setTask(nil, forKey: "flow")
            }
            let allowed = await ensurePermissions()
            // Cancelled during a permission prompt: cancelCountdown() has already returned to setup and restarted
            // the preview and meter, so leave them running.
            guard !Task.isCancelled else { return }
            guard allowed else {
                let refused = requiredStreams.first { permission($0) != .authorized }
                phase = .idle
                if let refused { reportStartFailure(.permission(refused)) }
                return
            }
            // Size the screen from the window or display as it is now, and fail clearly if it has gone.
            if let problem = await rediscoverChosenScreenTarget() {
                guard !Task.isCancelled else { return }
                phase = .idle
                if let screenTargets { receiveScreenTargets(screenTargets) }
                refreshPlan()
                reportStartFailure(CaptureStartFailure(message: problem, nextStep: .chooseSources))
                return
            }
            guard !Task.isCancelled else { return }
            // Freeze the last live preview frames before tearing down monitors so 3-2-1 never flashes black (UX-291).
            frozenScreenFrame = screenPreview.surfaceHub.snapshotImage()
            frozenCameraFrame = await cameraPreview.captureLastFrameSnapshot()
            guard !Task.isCancelled else {
                frozenCameraFrame = nil
                frozenScreenFrame = nil
                return
            }
            await releaseMonitors()
            // Cancelled while the monitors were closing: they may have closed the ones setup just restarted.
            guard !Task.isCancelled else {
                frozenCameraFrame = nil
                frozenScreenFrame = nil
                refreshMonitors()
                return
            }
            if !skipCountdown {
                for count in [3, 2, 1] {
                    guard !Task.isCancelled else { return }
                    phase = .countdown(count)
                    luttyAnnounce("\(count)")
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            guard !Task.isCancelled else { return }
            await beginCapture()
        }
        flowTask = task
        cleanupStorage.setTask(task, forKey: "flow")
    }

    /// Stops or cancels a "Record while on air" recording cleanly across `.preparing`,
    /// `.countdown`, `.starting`, and `.recording` phases.
    func stopOrCancelRecordingForStream() async {
        switch phase {
        case .preparing, .countdown:
            cancelCountdown()
        case .starting:
            await flowTask?.value
            if phase == .recording {
                await stopRecording()
            }
        case .recording:
            await stopRecording()
        default:
            break
        }
    }

    func cancelCountdown() {
        switch phase {
        case .preparing, .countdown: break
        default: return
        }
        flowTask?.cancel()
        flowTask = nil
        cleanupStorage.setTask(nil, forKey: "flow")
        pickerExclusionForRecording = false
        updatePickerWindowExclusion()
        globalHotKeys.stop()
        globalHotKeyWarning = nil
        frozenCameraFrame = nil
        frozenScreenFrame = nil
        lastCaptureWasQuickCapture = false
        phase = .idle
        refreshMonitors()
        MenuBarCompanion.shared.refreshFromRecord()
    }

    private func ensurePermissions() async -> Bool {
        for stream in requiredStreams where permission(stream) == .notDetermined {
            _ = await authorizer.requestAccess(for: stream)
            if stream == .screen { screenPermissionRequested = true }
            refreshPermissions()
        }
        return !needsPermission
    }

    private static func isScreenStartFailure(_ error: Error) -> Bool {
        if case .invalidScreenTarget = error as? RecordPlanError {
            return true
        }
        guard let adapterError = error as? RecordCaptureAdapterError else { return false }
        switch adapterError {
        case .permissionDenied(stream: .screen, _),
             .deviceNotFound(stream: .screen, _),
             .deviceSetupFailed(stream: .screen, _),
             .sessionStartFailed(stream: .screen, _),
             .backendTimedOut(_, stream: .screen),
             .clockConversionFailed(stream: .screen, _):
            return true
        default:
            return false
        }
    }

    private func beginCapture() async {
        phase = .starting
        faults = []
        recordedCameraEnded = false
        recordedScreenEnded = false
        acknowledgedFaultIDs = []
        resetMutedSpeech()
        marks = []
        cueCount = 0
        lastCueFeedback = nil
        globalHotKeyWarning = nil
        diskWriteSamples = []
        observedBytesPerMinute = nil
        let usedPickerScreen = screen == .picker
        do {
            if screen == .picker, pickerScreenFilter == nil {
                throw RecordPlanError.invalidScreenTarget("Choose a screen to record in Sources.")
            }
            let plan = try await makePlanAsync()
            let prebuiltFilter = screen == .picker ? pickerScreenFilter : nil
            let screenMetadata = prebuiltFilter?.deviceMetadata
                ?? screen.choice.flatMap { screenTargets?.deviceMetadata(for: $0.captureTarget) }
            let baseConfiguration = try plan.liveCaptureConfiguration(
                cameraSourceDevice: selectedCamera?.deviceMetadata,
                microphoneSourceDevice: selectedMicrophone?.deviceMetadata,
                screenSourceDevice: screenMetadata)
            let configuration: RecordLiveCaptureConfiguration
            if let prebuiltFilter, let baseOptions = baseConfiguration.screenOptions {
                let pickerOptions = RecordScreenCaptureOptions(
                    target: baseOptions.target,
                    maxLongEdgePixels: baseOptions.maxLongEdgePixels,
                    frameRate: baseOptions.frameRate,
                    showsCursor: baseOptions.showsCursor,
                    capturesSystemAudio: baseOptions.capturesSystemAudio,
                    excludesCurrentProcessAudio: baseOptions.excludesCurrentProcessAudio,
                    audioSampleRate: baseOptions.audioSampleRate,
                    audioChannels: baseOptions.audioChannels,
                    colorSpace: baseOptions.colorSpace,
                    queueDepth: baseOptions.queueDepth,
                    operationTimeout: baseOptions.operationTimeout,
                    preferYCbCrPixelFormat: baseOptions.preferYCbCrPixelFormat,
                    prebuiltFilter: prebuiltFilter
                )
                configuration = RecordLiveCaptureConfiguration(
                    sessionDirectory: baseConfiguration.sessionDirectory,
                    name: baseConfiguration.name,
                    id: baseConfiguration.id,
                    createdAt: baseConfiguration.createdAt,
                    clockKind: baseConfiguration.clockKind,
                    createSessionDirectory: baseConfiguration.createSessionDirectory,
                    camera: baseConfiguration.camera,
                    cameraDeviceID: baseConfiguration.cameraDeviceID,
                    microphone: baseConfiguration.microphone,
                    microphoneDeviceID: baseConfiguration.microphoneDeviceID,
                    screen: baseConfiguration.screen,
                    screenOptions: pickerOptions,
                    permissionPolicy: baseConfiguration.permissionPolicy,
                    operationTimeout: baseConfiguration.operationTimeout,
                    maxAudioGapDuration: baseConfiguration.maxAudioGapDuration,
                    videoBufferCapacity: baseConfiguration.videoBufferCapacity,
                    audioBufferCapacity: baseConfiguration.audioBufferCapacity,
                    dropOldestVideoFramesWhenFull: baseConfiguration.dropOldestVideoFramesWhenFull,
                    staticScreenHeartbeatInterval: baseConfiguration.staticScreenHeartbeatInterval,
                    layoutID: baseConfiguration.layoutID,
                    attachments: baseConfiguration.attachments,
                    copyAttachments: baseConfiguration.copyAttachments,
                    pointerLogConfiguration: baseConfiguration.pointerLogConfiguration
                )
            } else {
                configuration = baseConfiguration
            }

            if prebuiltFilter != nil {
                pickerExclusionForRecording = true
                updatePickerWindowExclusion()
            }

            let coordinator = RecordLiveCaptureCoordinator(
                pointerSampler: configuration.pointerLogConfiguration != nil ? SystemRecordPointerSampler() : nil
            )
            self.coordinator = coordinator
            coordinator.setMicrophoneMuted(microphoneMuted)
            micMeterBallistics.reset()
            systemAudioMeterBallistics.reset()
            systemAudioLevel = nil
            let micMeterThrottle = RecordAudioMeterThrottle()
            let systemMeterThrottle = RecordAudioMeterThrottle()
            let mutedMeterThrottle = RecordAudioMeterThrottle()
            let streamRef = self.stream
            try await coordinator.start(
                configuration: configuration,
                onAudioLevel: { [weak self] source, reading in
                    switch source {
                    case .microphone:
                        guard let delivered = micMeterThrottle.filter(reading) else { return }
                        Task { @MainActor [weak self] in self?.receiveLevel(delivered) }
                    case .systemAudio:
                        guard let delivered = systemMeterThrottle.filter(reading) else { return }
                        Task { @MainActor [weak self] in self?.receiveSystemAudioLevel(delivered) }
                    case .mutedMicrophone:
                        guard let delivered = mutedMeterThrottle.filter(reading) else { return }
                        Task { @MainActor [weak self] in self?.receiveMutedLevel(delivered) }
                    }
                },
                onStreamFault: { [weak self] stream, interruption in
                    Task { @MainActor [weak self] in self?.receiveFault(stream, interruption) }
                },
                onVideoFrame: { kind, box in
                    streamRef.ingestRecordedVideoFrame(kind: kind, box: box)
                })
            let session = await coordinator.currentSession()
            coordinator.setMicrophoneMuted(microphoneMuted)
            takeDirectory = await coordinator.activeTakeDirectory()
            activeTakeNumber = session?.takeNumber ?? plan.nextTakeNumber
            activePlan = plan
            let nowHostNS = Self.currentHostNanoseconds()
            recordingOriginHostNS = session?.clock.originNanoseconds
            recordingStartHostNS = session?.clock.originNanoseconds ?? nowHostNS
            lastDiskCheckHostNS = nowHostNS
            elapsed = 0
            marks = []
            cueCount = 0
            lastCueFeedback = nil
            frozenCameraFrame = nil
            frozenScreenFrame = nil
            phase = .recording
            holdsRecordingSleepGuard = true
            syncSleepGuard()
            let cueProfile = LuttySettings.shared.record.globalCues ?? RecordGlobalCueProfile()
            globalHotKeys.start(profile: cueProfile) { [weak self] action in
                self?.handleGlobalCue(action)
            }
            if !globalHotKeys.failedActions.isEmpty {
                let names = globalHotKeys.failedActions.map(\.shortLabel).joined(separator: ", ")
                globalHotKeyWarning = "Some global cue keys couldn’t be registered (already in use by another app): \(names)."
            } else {
                globalHotKeyWarning = nil
            }
            let job = jobs.start("Recording \(plan.name)", kind: .recording, detail: "\(activeTakeTitle) · 0:00")
            jobs.setCancellation(job, label: "Stop") { [weak self] in
                Task { @MainActor [weak self] in await self?.stopRecording() }
            }
            jobID = job
            controls.show()
            runTicker()
            // A stream that failed while the take was starting may have left nothing recording.
            if !faults.isEmpty { await checkLiveStreams() }
        } catch {
            globalHotKeys.stop()
            globalHotKeyWarning = nil
            pickerExclusionForRecording = false
            updatePickerWindowExclusion()
            coordinator = nil
            activePlan = nil
            activeTakeNumber = nil
            takeDirectory = nil
            recordingStartHostNS = nil
            recordingOriginHostNS = nil
            observedBytesPerMinute = nil
            diskWriteSamples = []
            faults = []
            frozenCameraFrame = nil
            frozenScreenFrame = nil
            lastCaptureWasQuickCapture = false
            changedSourcesNotice = nil
            // A mute stays on after a failed start: turning it off unasked would record someone who chose silence.
            phase = .idle
            if usedPickerScreen && Self.isScreenStartFailure(error) {
                let message = "The chosen screen is no longer available or its sharing session expired. Choose a screen again in Sources."
                pickerScreenFilter = nil
                screen = .none
                pickerScreenError = message
                reportStartFailure(CaptureStartFailure(message: message, nextStep: .chooseSources))
            } else {
                refreshPlan()
                if case let RecordCaptureAdapterError.permissionDenied(stream, _) = error {
                    reportStartFailure(.permission(stream))
                } else {
                    reportStartFailure(CaptureStartFailure(message: Self.describe(error), nextStep: .tryAgain))
                }
            }
        }
    }

    /// Stops every stream, finishes the files and shows the take's review. `interruption` records why, when the
    /// recording did not stop at the person's request, such as low disk space. `message` is what the review says
    /// about it, when Lutty stopped the take by itself.
    func stopRecording(interruption: RecordInterruption? = nil, message: String? = nil) async {
        if let activeStop = stopTask {
            await activeStop.value
            return
        }
        guard phase == .recording, let coordinator else { return }
        globalHotKeys.stop()
        globalHotKeyWarning = nil
        phase = .finalising
        ticker?.cancel()
        ticker = nil
        cleanupStorage.setTask(nil, forKey: "ticker")
        diskTask?.cancel()
        diskTask = nil
        cleanupStorage.setTask(nil, forKey: "disk")
        if let jobID { jobs.run(jobID, detail: "Finishing files…") }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.stopTask = nil
                self.cleanupStorage.setTask(nil, forKey: "stop")
            }
            var session: RecordSession?
            var problem: String?
            do {
                session = try await coordinator.stop(interruption: interruption)
            } catch {
                problem = Self.describe(error)
                session = await coordinator.currentSession()
            }
            if session == nil, let directory = self.takeDirectory {
                session = await Task.detached(priority: .userInitiated) {
                    try? RecordSession.load(fromTakeDirectory: directory)
                }.value
            }
            self.coordinator = nil
            self.holdsRecordingSleepGuard = false
            self.syncSleepGuard()
            self.pickerExclusionForRecording = false
            self.updatePickerWindowExclusion()
            self.controls.hide()
            let reason = [message, problem].compactMap { $0 }.joined(separator: " ")
            let summary = await self.makeSummary(
                session: session,
                problem: reason.isEmpty ? interruption.map(Self.interruptionText) : reason)
            self.review = summary
            if let jobID = self.jobID {
                let failed = session == nil
                self.jobs.finish(
                    jobID,
                    state: failed ? .failed : .completed,
                    detail: failed ? (problem ?? "The take could not be saved.") : "\(summary.title) · \(Self.timeText(summary.duration))",
                    remaining: failed ? self.takeDirectory : nil)
            }
            self.jobID = nil
            self.activePlan = nil
            self.activeTakeNumber = nil
            self.recordingStartHostNS = nil
            self.recordingOriginHostNS = nil
            self.observedBytesPerMinute = nil
            self.diskWriteSamples = []
            self.lastFaultInterruption = nil
            self.systemAudioLevel = nil
            self.systemAudioMeterBallistics.reset()
            // The mute belongs to the take. It never touched a meeting, so being on air doesn't keep it.
            self.microphoneMuted = false
            self.resetMutedSpeech()
            self.changedSourcesNotice = nil
            if !summary.files.isEmpty && !self.hasCompletedTake {
                self.hasCompletedTake = true
                RecordDevicePreferenceStore.hasCompletedTake = true
            }
            self.selectReviewFile(
                summary.files.first { $0.kind == .camera && $0.hasVideo }
                    ?? summary.files.first(where: \.hasVideo)
                    ?? summary.files.first
            )
            let wasQuickCapture = self.lastCaptureWasQuickCapture
            self.lastCaptureWasQuickCapture = false
            self.phase = .review
            // A device that came or went during the take was left alone until now.
            self.refreshDevices()
            self.refreshSessionTakes()
            if wasQuickCapture {
                let afterAction = MenuBarAfterCaptureAction(rawValue: LuttySettings.shared.menuBarAfterCapture) ?? .review
                switch afterAction {
                case .review:
                    self.section = .capture
                    self.onQuickCaptureFinished?(.review)
                case .composite:
                    // The menu bar may have to make a project first, so it opens the take once there is one.
                    if let finished = self.onQuickCaptureFinished {
                        finished(.composite)
                    } else {
                        self.continueInComposite()
                    }
                case .stayHidden:
                    self.onQuickCaptureFinished?(.stayHidden)
                }
            }
            MenuBarCompanion.shared.refreshFromRecord()
        }
        stopTask = task
        cleanupStorage.setTask(task, forKey: "stop")
        await task.value
    }

    /// Quitting: cancels a countdown, or stops a recording and waits for its files without polling loops.
    func finishForQuit() async {
        switch phase {
        case .preparing, .countdown:
            cancelCountdown()
        case .starting:
            await flowTask?.value
        default:
            break
        }
        if phase == .recording {
            await stopRecording(interruption: RecordInterruption(reason: .processTerminated,
                                                                 detail: "Lutty quit."))
        } else if let activeStop = stopTask {
            await activeStop.value
        }
        stream.goOffAirSynchronously()
        holdsRecordingSleepGuard = false
        syncSleepGuard()
        reviewPlayback.pause()
        reviewPlayer?.pause()
        composite.pause()
        globalHotKeys.stop()
        pickerExclusionForPreview = false
        pickerExclusionForRecording = false
        updatePickerWindowExclusion()
        await cameraPreview.stop()
        await screenPreview.stop(reason: .stopped)
    }

    private func currentElapsedSeconds() -> TimeInterval {
        guard let startNS = recordingStartHostNS else { return elapsed }
        let nowNS = Self.currentHostNanoseconds()
        return Double(max(0, nowNS - startNS)) / Double(RecordClock.nanosecondsPerSecond)
    }

    /// The take's title while it records: the take number the coordinator gave it.
    private var activeTakeTitle: String {
        (activeTakeNumber ?? activePlan?.nextTakeNumber).map { "Take \($0)" } ?? "Take"
    }

    /// Saves a Mark cue in the take's manifest. The count shown comes from the cues the coordinator saved.
    func addMark() {
        guard isRecording, let coordinator else { return }
        Task { [weak self] in
            do {
                let cue = try await coordinator.addCue(.mark)
                guard let self, self.coordinator === coordinator else { return }
                let markElapsed: TimeInterval
                if let originNS = self.recordingOriginHostNS {
                    markElapsed = Double(max(0, cue.clockNanoseconds - originNS)) / Double(RecordClock.nanosecondsPerSecond)
                } else {
                    markElapsed = self.currentElapsedSeconds()
                }
                self.marks.append(RecordMark(elapsed: markElapsed))
                self.cueCount += 1
                self.lastCueFeedback = "Mark"
                luttyAnnounce("Mark \(self.marks.count)")
                self.controls.refresh()
            } catch {
                // A Mark pressed as the take stops has nothing to be saved in.
                guard let self, self.coordinator === coordinator, self.phase == .recording else { return }
                self.faults.append(RecordFault(stream: nil, message: "Lutty couldn’t save the mark: \(Self.describe(error))",
                                               elapsed: self.currentElapsedSeconds()))
                self.controls.refresh()
            }
        }
    }

    /// Records a cue initiated from `StreamWorkspace` while simultaneous recording is active.
    func recordCueFromStream(_ cueKind: RecordCueKind, label: String) {
        guard phase == .recording, let coordinator else { return }
        Task { [weak self] in
            do {
                _ = try await coordinator.addCue(cueKind)
                guard let self, self.coordinator === coordinator else { return }
                self.cueCount += 1
                self.lastCueFeedback = label
                self.controls.refresh()
            } catch {
                guard let self, self.coordinator === coordinator, self.phase == .recording else { return }
                self.faults.append(RecordFault(stream: nil,
                                               message: "Lutty couldn’t save the cue: \(Self.describe(error))",
                                               elapsed: self.currentElapsedSeconds()))
                self.controls.refresh()
            }
        }
    }

    /// Handles a Stage 4 global recording cue triggered via Carbon `RegisterEventHotKey` while recording.
    func handleGlobalCue(_ action: RecordCueAction) {
        guard phase == .recording else {
            if stream.isOnAir {
                stream.applyCue(action)
            }
            return
        }
        if action == .stop {
            // One rule decides whether this also goes off air.
            stream.applyCue(.stop)
            return
        }
        if stream.isOnAir {
            stream.applyVisualCueFromRecording(action)
        }
        guard let cueKind = action.cueKind else { return }
        if case .mark = cueKind {
            addMark()
            return
        }
        guard let coordinator else { return }
        Task { [weak self] in
            do {
                _ = try await coordinator.addCue(cueKind)
                guard let self, self.coordinator === coordinator else { return }
                self.cueCount += 1
                self.lastCueFeedback = action.shortLabel
                if case let .layout(number) = cueKind,
                   let layout = CompositeLayout.builtIn.first(where: { $0.number == number }) {
                    self.lastCueFeedback = "\(number). \(layout.name)"
                }
                luttyAnnounce("Cue: \(action.shortLabel)")
                self.controls.refresh()
            } catch {
                guard let self, self.coordinator === coordinator, self.phase == .recording else { return }
                self.faults.append(RecordFault(stream: nil,
                                               message: "Lutty couldn’t save the cue: \(Self.describe(error))",
                                               elapsed: self.currentElapsedSeconds()))
                self.controls.refresh()
            }
        }
    }

    /// Why the latest stream stopped, for the take's interruption when none remain.
    private var lastFaultInterruption: RecordInterruption?

    private func receiveFault(_ stream: RecordStreamKind, _ interruption: RecordInterruption) {
        guard [.starting, .recording, .finalising].contains(phase) else { return }
        let elapsed = currentElapsedSeconds()
        // Which streams remain is added once the coordinator says (checkLiveStreams).
        let message = LostSourceText.message(lost: stream, reason: interruption.reason,
                                             elapsed: Self.timeText(elapsed), stillRecording: nil)
        faults.append(RecordFault(stream: stream, message: message, elapsed: elapsed, reason: interruption.reason))
        lastFaultInterruption = interruption
        controls.refresh()
        // While starting, beginCapture checks once the take is recording; while finishing, nothing is left to stop.
        if phase == .recording { Task { await checkLiveStreams() } }
    }

    /// Asks the coordinator which streams are still recording and says so on the latest fault. When none remain,
    /// stops the take, so nothing is left looking as if it records.
    private func checkLiveStreams() async {
        guard phase == .recording, let coordinator, let faultID = faults.last?.id else { return }
        let remaining = await coordinator.liveStreams()
        guard phase == .recording, self.coordinator === coordinator else { return }
        let live = RecordStreamKind.allCases.filter { remaining.contains($0) }
        // Every fault that says what still records is brought up to date, not only the newest.
        for index in faults.indices {
            guard let lost = faults[index].stream else { continue }
            faults[index].message = LostSourceText.message(
                lost: lost, reason: faults[index].reason, elapsed: Self.timeText(faults[index].elapsed),
                stillRecording: live)
        }
        if let fault = faults.first(where: { $0.id == faultID }) {
            luttyAnnounce(RecordNotice.spoken(.error, message: fault.message), urgent: true)
            // The sound would end up in a recording of the Mac's own audio.
            if !(systemAudio && hasSelectedScreen), SystemFeedbackEnvironment.isInteractiveApp { NSSound.beep() }
        }
        MenuBarCompanion.shared.refreshFromRecord()
        controls.refresh()
        if !recordedCameraEnded, !live.contains(.camera),
           let cameraFault = faults.last(where: { $0.stream == .camera }) {
            recordedCameraEnded = true
            handleRecordedCameraEnded(reason: cameraFault.reason)
        }
        if !recordedScreenEnded, !live.contains(.screen), faults.contains(where: { $0.stream == .screen }) {
            recordedScreenEnded = true
            refreshPermissions()
            stream.recordedScreenEnded()
        }
        guard live.isEmpty else { return }
        let cause = lastFaultInterruption
        await stopRecording(
            interruption: RecordInterruption(reason: cause?.reason ?? .unknown,
                                             detail: "Every source stopped."),
            message: "Every source stopped recording, so Lutty ended the take"
                + (cause.map { ": \(Self.interruptionText($0))." } ?? "."))
    }

    /// Removes a camera lost mid-recording from what people see on air and remembers it in `missingDevices`.
    private func handleRecordedCameraEnded(reason: RecordInterruptionReason?) {
        stream.clearCameraPicture()
        guard stream.isOnAir else { return }
        let lostID = cameraID
        let lostName = selectedCamera?.name ?? lostID.flatMap { RecordDevicePreferenceStore.deviceNames[$0] }
        refreshPermissions()
        cameras = discovery.devices(for: .camera).filter(\.isConnected)
        if let lostID, cameras.contains(where: { $0.id == lostID }) {
            // Still connected, so nothing would say it returned. The live preview takes over, and says so if it can't.
            if permission(.camera) == .authorized {
                refreshMonitors()
            } else {
                stream.recordedCameraEnded(
                    missing: MissingDevice(stream: .camera, id: lostID, name: lostName), reason: .permissionRevoked)
            }
        } else if let lostID {
            let missing = MissingDevice(stream: .camera, id: lostID, name: lostName)
            missingDevices[.camera] = missing
            dismissedNoticeIDs.remove(RecordNotice.missingID(.camera))
            stream.recordedCameraEnded(missing: missing, reason: reason)
            resolvingDevices = true
            cameraID = nil
            resolvingDevices = false
        } else {
            stream.recordedCameraEnded(missing: missingDevices[.camera], reason: reason)
        }
    }

    /// Keep Recording: the person has seen the problem. The take still counts as having one.
    func keepRecordingDespiteFaults() {
        acknowledgedFaultIDs.formUnion(faults.map(\.id))
        controls.refresh()
    }

    private func runTicker() {
        ticker?.cancel()
        let task = Task { [weak self] in
            var lastSecond = -1
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, self.phase == .recording, self.recordingStartHostNS != nil else { return }
                let nowSeconds = self.currentElapsedSeconds()
                let second = Int(nowSeconds)
                if second != lastSecond {
                    lastSecond = second
                    self.elapsed = TimeInterval(second)
                    self.controls.refresh()
                    MenuBarCompanion.shared.refreshStatusItem()
                    if let jobID = self.jobID {
                        self.jobs.run(jobID, detail: "\(self.activeTakeTitle) · \(self.elapsedText)")
                    }
                }
                let nowHostNS = Self.currentHostNanoseconds()
                if nowHostNS - self.lastDiskCheckHostNS >= 2 * RecordClock.nanosecondsPerSecond {
                    self.lastDiskCheckHostNS = nowHostNS
                    self.checkDiskAsync()
                }
            }
        }
        ticker = task
        cleanupStorage.setTask(task, forKey: "ticker")
    }

    /// Checks free disk space and observed take write rate off `@MainActor`. Warns at 10 minutes left and stops cleanly
    /// at 1 minute.
    private func checkDiskAsync() {
        guard phase == .recording, diskTask == nil else { return }
        diskGeneration &+= 1
        let generation = diskGeneration
        let folder = sessionsFolder
        let takeDir = takeDirectory
        let task = Task { [weak self] in
            let sample: (volumeMissing: Bool, freeBytes: Int64?, takeBytes: Int64?) =
                await Task.detached(priority: .utility) {
                    let missing = RecordDiskSpace.isVolumeMissing(for: folder)
                    let free = missing ? nil : RecordDiskSpace.availableBytes(near: folder)
                    let bytes = takeDir.map { Self.takeDirectoryByteCount(at: $0) }
                    return (missing, free, bytes)
                }.value
            guard !Task.isCancelled, let self, self.diskGeneration == generation else { return }
            self.diskTask = nil
            self.cleanupStorage.setTask(nil, forKey: "disk")
            guard self.phase == .recording else { return }

            if sample.volumeMissing != self.saveVolumeMissing {
                self.saveVolumeMissing = sample.volumeMissing
            }
            self.freeBytes = sample.freeBytes
            if let takeBytes = sample.takeBytes {
                self.recordObservedDiskWrite(bytes: takeBytes, elapsedSeconds: self.currentElapsedSeconds())
            }
            switch self.diskStatus {
            case .ok:
                self.diskWarning = nil
            case .warn:
                self.diskWarning = "Disk space is low: \(self.minutesLeftText ?? "a few minutes") at this quality. "
                    + "Recording stops by itself when about 1 minute is left."
            case .stop:
                self.diskWarning = "The disk was nearly full, so Lutty stopped the recording."
                Task { @MainActor [weak self] in
                    await self?.stopRecording(interruption: RecordInterruption(
                        reason: .diskSpaceLow,
                        detail: "Less than a minute of space left."))
                }
            }
            self.controls.refresh()
        }
        diskTask = task
        cleanupStorage.setTask(task, forKey: "disk")
    }

    private func recordObservedDiskWrite(bytes: Int64, elapsedSeconds: Double) {
        diskWriteSamples.append((elapsedSeconds: elapsedSeconds, bytes: bytes))
        let cutoff = elapsedSeconds - 30.0
        while diskWriteSamples.count > 2, let second = diskWriteSamples.dropFirst().first, second.elapsedSeconds < cutoff {
            diskWriteSamples.removeFirst()
        }
        guard elapsedSeconds >= 5.0 else {
            observedBytesPerMinute = nil
            return
        }
        var bestRate: Double = 0
        if bytes > 0 {
            bestRate = (Double(bytes) / elapsedSeconds) * 60.0
        }
        if let oldest = diskWriteSamples.first {
            let dt = elapsedSeconds - oldest.elapsedSeconds
            let db = bytes - oldest.bytes
            if dt >= 5.0, db > 0 {
                bestRate = max(bestRate, (Double(db) / dt) * 60.0)
            }
        }
        observedBytesPerMinute = bestRate.isFinite && bestRate > 0 ? bestRate : nil
    }

    func syncSleepGuard() {
        LiveRecordLink.shared.update(from: self)
        if let reason = SleepGuardPolicy.reason(isRecording: holdsRecordingSleepGuard, isOnAir: stream.isOnAir) {
            beginSleepGuard(reason: reason)
        } else {
            endSleepGuard()
        }
    }

    private func beginSleepGuard(reason: String) {
        guard !cleanupStorage.hasSleepActivity() else { return }
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled, .idleDisplaySleepDisabled],
            reason: reason)
        cleanupStorage.setSleepActivity(activity)
    }

    private func endSleepGuard() {
        if let activity = cleanupStorage.takeSleepActivity() {
            ProcessInfo.processInfo.endActivity(activity)
        }
    }

    // MARK: Review

    private func makeSummary(
        session: RecordSession?,
        in explicitDirectory: URL? = nil,
        problem: String?
    ) async -> RecordTakeSummary {
        let folder = explicitDirectory?.deletingLastPathComponent()
            ?? activePlan?.sessionFolder
            ?? plan?.sessionFolder
            ?? sessionsFolder
        var directory = explicitDirectory ?? takeDirectory
        if directory == nil, let number = session?.takeNumber,
           let folderName = try? RecordTakeNaming.takeFolderName(for: number) {
            directory = folder.appending(path: folderName, directoryHint: .isDirectory)
        }
        let baseFolder = directory ?? folder
        let streamEntries: [(stream: RecordStream, fileName: String, url: URL)] = (session?.streams.all ?? []).compactMap { stream in
            guard let fileName = stream.fileName else { return nil }
            return (stream, fileName, baseFolder.appending(path: fileName))
        }
        let urls = streamEntries.map(\.url)
        let byteSizes: [Int64?] = await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            return urls.map { url in
                (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
            }
        }.value

        let files: [RecordTakeFile] = zip(streamEntries, byteSizes).map { entry, bytes in
            let stream = entry.stream
            return RecordTakeFile(
                kind: stream.kind, fileName: entry.fileName, url: entry.url,
                duration: stream.timing.durationNanoseconds.map { Double($0) / 1_000_000_000 },
                bytes: bytes, status: Self.statusText(stream.status),
                problem: Self.streamProblemText(stream),
                hasVideo: stream.video != nil)
        }
        let embeddedAudioProblem: String? = {
            let descriptions = (session?.streams.all ?? []).compactMap { stream -> String? in
                guard let embedded = stream.embeddedAudioInterruption else { return nil }
                let audioName = stream.audio?.content == .systemAudio
                    ? "System audio"
                    : "\(Self.streamName(stream.kind)) audio"
                return "\(audioName) stopped: \(Self.interruptionText(embedded))."
            }
            return descriptions.isEmpty ? nil : descriptions.joined(separator: " ")
        }()
        let status = session.map { Self.takeStatusText($0.status) } ?? "Not saved"
        // The saved cues are the record of the take's marks; the live list is only used when nothing was saved.
        let savedMarks: [RecordMark]? = session.map { session in
            session.cues.compactMap { cue in
                guard case .mark = cue.kind else { return nil }
                return RecordMark(elapsed: Self.takeSeconds(cue.clockNanoseconds, clock: session.clock))
            }
        }
        let allCues = session?.cues ?? []
        let totalCues = max(allCues.count, cueCount)
        let layoutCues = allCues.count(where: {
            if case .layout = $0.kind { return true }
            if case .focusNext = $0.kind { return true }
            return false
        })
        let redoCues = allCues.count(where: {
            if case .redoFromHere = $0.kind { return true }
            return false
        })
        let hasPointerLog = session?.pointerLogFileName != nil
        let layoutName = session?.layoutID.map { id in Self.layoutOptions.first { $0.id == id }?.name ?? id }
        let attachments = (session?.attachments ?? []).map { attachment in
            let original = URL(fileURLWithPath: attachment.originalPath)
            return RecordTakeAttachment(
                id: "\(attachment.role.rawValue)-\(attachment.index)",
                title: attachment.role == .background ? "Background" : "Content",
                fileName: attachment.copiedFileName ?? original.lastPathComponent,
                copied: attachment.copiedFileName != nil,
                copyError: attachment.copyError)
        }
        let duration: TimeInterval
        if let durationNS = session?.clock.durationNanoseconds {
            duration = Double(max(0, durationNS)) / Double(RecordClock.nanosecondsPerSecond)
        } else {
            duration = currentElapsedSeconds()
        }
        return RecordTakeSummary(
            name: session?.name ?? activePlan?.name ?? name, takeNumber: session?.takeNumber ?? activeTakeNumber,
            takeDirectory: directory, sessionFolder: folder, files: files, duration: duration,
            marks: savedMarks ?? marks, totalCueCount: totalCues, layoutCueCount: layoutCues,
            redoCueCount: redoCues, hasPointerLog: hasPointerLog, layoutName: layoutName,
            attachments: attachments, faults: faults, status: status,
            problem: problem ?? session?.interruption.map(Self.interruptionText) ?? embeddedAudioProblem)
    }

    private static func streamProblemText(_ stream: RecordStream) -> String? {
        var parts: [String] = []
        if let interruption = stream.interruption {
            parts.append(interruptionText(interruption))
        }
        if let embedded = stream.embeddedAudioInterruption {
            parts.append("Audio stopped: \(interruptionText(embedded)).")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    /// Seconds from the take's start for a cue, which is stamped on the take's host clock.
    private static func takeSeconds(_ nanoseconds: Int64, clock: RecordClock) -> TimeInterval {
        Double(max(0, nanoseconds - clock.originNanoseconds)) / Double(RecordClock.nanosecondsPerSecond)
    }

    func selectReviewFile(_ file: RecordTakeFile?) {
        reviewPlayback.attach(nil)
        reviewPlayer?.pause()
        reviewWaveformTask?.cancel()
        reviewWaveformTask = nil
        cleanupStorage.setTask(nil, forKey: "reviewWaveform")
        reviewWaveformGeneration &+= 1
        reviewAudioWaveform = nil
        reviewFile = file
        let nextPlayer = file.map { AVPlayer(url: $0.url) }
        reviewPlayer = nextPlayer
        if let nextPlayer {
            reviewPlayback.attach(nextPlayer)
        }
        if let file, !file.hasVideo {
            let generation = reviewWaveformGeneration
            let url = file.url
            let task = Task { @MainActor [weak self] in
                defer {
                    if let self, self.reviewWaveformGeneration == generation {
                        self.reviewWaveformTask = nil
                        self.cleanupStorage.setTask(nil, forKey: "reviewWaveform")
                    }
                }
                let asset = AVURLAsset(url: url)
                let waveform = try? await AudioEditing.waveform(for: asset, bins: 320)
                guard !Task.isCancelled, let self, self.reviewWaveformGeneration == generation else { return }
                self.reviewAudioWaveform = waveform
            }
            reviewWaveformTask = task
            cleanupStorage.setTask(task, forKey: "reviewWaveform")
        }
    }

    // MARK: Session Takes Discovery (Plan 64)

    /// Scans `sessionsFolder` off `@MainActor` for finished take media files (`camera.mov`, `screen.mov`, `voice.wav`, etc.)
    /// ordered newest-first so `MediaSelector`'s `Takes` scope can browse, drag, or reopen recorded takes.
    func refreshSessionTakes() {
        sessionTakesScanGeneration &+= 1
        let generation = sessionTakesScanGeneration
        sessionTakesScanTask?.cancel()
        let folder = sessionsFolder
        let activePath = takeDirectory?.standardizedFileURL.path
        let task = Task { [weak self] in
            let discovered: (urls: [URL], takeDirs: [String: URL]) = await Task.detached(priority: .utility) {
                Self.discoverSessionTakeMedia(in: folder, skippingTakePath: activePath)
            }.value
            guard !Task.isCancelled, let self, self.sessionTakesScanGeneration == generation else { return }
            self.sessionTakesScanTask = nil
            self.cleanupStorage.setTask(nil, forKey: "sessionTakesScan")
            if self.sessionTakeMediaURLs != discovered.urls {
                self.sessionTakeMediaURLs = discovered.urls
            }
            self.sessionTakeDirectoryByFilePath = discovered.takeDirs
        }
        sessionTakesScanTask = task
        cleanupStorage.setTask(task, forKey: "sessionTakesScan")
    }

    func isSessionTakeURL(_ url: URL) -> Bool {
        sessionTakeDirectoryByFilePath[url.standardizedFileURL.path] != nil
    }

    func takeDirectory(containing url: URL) -> URL? {
        sessionTakeDirectoryByFilePath[url.standardizedFileURL.path]
    }

    /// Reopens a recorded take directory in `Record › Capture › Review`, loading its manifest and stream files.
    func openTakeInReview(takeDirectory directory: URL) {
        guard phase == .idle || phase == .review else { return }
        let standardizedDir = directory.standardizedFileURL
        reviewLoadGeneration &+= 1
        let generation = reviewLoadGeneration
        reviewLoadTask?.cancel()
        let task = Task { @MainActor [weak self] in
            defer {
                if let self, self.reviewLoadGeneration == generation {
                    self.reviewLoadTask = nil
                    self.cleanupStorage.setTask(nil, forKey: "reviewLoad")
                }
            }
            let loaded: (session: RecordSession?, fallbackFiles: [(url: URL, bytes: Int64?)], hasPointerLog: Bool) = await Task.detached(priority: .userInitiated) {
                let session = try? RecordSession.load(fromTakeDirectory: standardizedDir)
                let fm = FileManager.default
                if session != nil {
                    return (session, [], false)
                }
                let items = (try? fm.contentsOfDirectory(
                    at: standardizedDir,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )) ?? []
                let media: [(url: URL, bytes: Int64?)] = items.compactMap { url in
                    let isFile = (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                    guard isFile, MediaFormats.isVideo(url) || Self.isAudioTakeFile(url) else { return nil }
                    let bytes = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
                    return (url, bytes)
                }
                let hasPointerLog = fm.fileExists(atPath: standardizedDir.appendingPathComponent("pointer.ndjson").path)
                return (nil, media, hasPointerLog)
            }.value

            guard !Task.isCancelled,
                  let self,
                  self.reviewLoadGeneration == generation,
                  self.phase == .idle || self.phase == .review else { return }
            let summary: RecordTakeSummary
            if let session = loaded.session {
                summary = await self.makeSummary(session: session, in: standardizedDir, problem: nil)
                guard !Task.isCancelled,
                      self.reviewLoadGeneration == generation,
                      self.phase == .idle || self.phase == .review else { return }
            } else {
                let files: [RecordTakeFile] = loaded.fallbackFiles.map { entry in
                    let url = entry.url
                    let lower = url.lastPathComponent.lowercased()
                    let kind: RecordStreamKind = lower.contains("screen") ? .screen
                        : (lower.contains("voice") || Self.isAudioTakeFile(url) ? .microphone : .camera)
                    return RecordTakeFile(
                        kind: kind,
                        fileName: url.lastPathComponent,
                        url: url,
                        duration: nil,
                        bytes: entry.bytes,
                        status: "Saved",
                        problem: nil,
                        hasVideo: MediaFormats.isVideo(url)
                    )
                }
                summary = RecordTakeSummary(
                    name: standardizedDir.deletingLastPathComponent().lastPathComponent,
                    takeNumber: RecordTakeNaming.takeNumber(from: standardizedDir.lastPathComponent),
                    takeDirectory: standardizedDir,
                    sessionFolder: standardizedDir.deletingLastPathComponent(),
                    files: files,
                    duration: 0,
                    marks: [],
                    totalCueCount: 0,
                    layoutCueCount: 0,
                    redoCueCount: 0,
                    hasPointerLog: loaded.hasPointerLog,
                    layoutName: nil,
                    attachments: [],
                    faults: [],
                    status: "Saved",
                    problem: nil
                )
            }
            self.reviewError = nil
            self.review = summary
            self.section = .capture
            self.selectReviewFile(summary.files.first { $0.kind == .camera && $0.hasVideo } ?? summary.files.first(where: \.hasVideo) ?? summary.files.first)
            self.phase = .review
        }
        reviewLoadTask = task
        cleanupStorage.setTask(task, forKey: "reviewLoad")
    }

    private nonisolated static func isAudioTakeFile(_ url: URL) -> Bool {
        ["wav", "m4a", "aac", "aif", "aiff", "caf", "mp3", "flac"].contains(url.pathExtension.lowercased())
    }

    private nonisolated static func discoverSessionTakeMedia(
        in sessionsFolder: URL,
        skippingTakePath activeTakePath: String?
    ) -> (urls: [URL], takeDirs: [String: URL]) {
        guard !RecordDiskSpace.isVolumeMissing(for: sessionsFolder) else { return ([], [:]) }
        let fm = FileManager.default
        guard let sessionDirs = try? fm.contentsOfDirectory(
            at: sessionsFolder,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([], [:])
        }

        struct DiscoveredTake {
            let takeDir: URL
            let modified: Date
            let mediaURLs: [URL]
        }

        var takes: [DiscoveredTake] = []
        for sessionDir in sessionDirs {
            guard let sVals = try? sessionDir.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                  sVals.isDirectory == true, sVals.isSymbolicLink != true else { continue }
            guard let takeDirs = try? fm.contentsOfDirectory(
                at: sessionDir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }

            for takeDir in takeDirs {
                let standardizedTake = takeDir.standardizedFileURL
                if let activeTakePath, standardizedTake.path == activeTakePath { continue }
                guard let tVals = try? standardizedTake.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                      tVals.isDirectory == true, tVals.isSymbolicLink != true else { continue }

                let manifestURL = standardizedTake.appendingPathComponent(RecordSession.manifestFileName, isDirectory: false)
                var candidateURLs: [URL] = []
                if fm.fileExists(atPath: manifestURL.path),
                   let session = try? RecordSession.load(fromTakeDirectory: standardizedTake) {
                    if session.status == .inProgress { continue }
                    for stream in session.streams.all {
                        guard let fileName = stream.fileName else { continue }
                        let fileURL = standardizedTake.appendingPathComponent(fileName, isDirectory: false).standardizedFileURL
                        if fm.fileExists(atPath: fileURL.path),
                           (MediaFormats.isVideo(fileURL) || Self.isAudioTakeFile(fileURL)) {
                            candidateURLs.append(fileURL)
                        }
                    }
                } else if let contents = try? fm.contentsOfDirectory(
                    at: standardizedTake,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) {
                    for fileURL in contents {
                        let std = fileURL.standardizedFileURL
                        let isRegular = (try? std.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                        if isRegular, (MediaFormats.isVideo(std) || Self.isAudioTakeFile(std)) {
                            candidateURLs.append(std)
                        }
                    }
                }

                guard !candidateURLs.isEmpty else { continue }
                // Order camera, then screen, then voice/other inside each take.
                candidateURLs.sort { lhs, rhs in
                    func rank(_ u: URL) -> Int {
                        let n = u.lastPathComponent.lowercased()
                        if n.contains("camera") { return 0 }
                        if n.contains("screen") { return 1 }
                        if n.contains("voice") { return 2 }
                        return 3
                    }
                    let lr = rank(lhs), rr = rank(rhs)
                    if lr != rr { return lr < rr }
                    return lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
                }
                takes.append(DiscoveredTake(
                    takeDir: standardizedTake,
                    modified: tVals.contentModificationDate ?? .distantPast,
                    mediaURLs: candidateURLs
                ))
            }
        }

        takes.sort { lhs, rhs in
            if lhs.modified != rhs.modified { return lhs.modified > rhs.modified }
            return lhs.takeDir.path.localizedStandardCompare(rhs.takeDir.path) == .orderedDescending
        }

        var orderedURLs: [URL] = []
        var dirByPath: [String: URL] = [:]
        for take in takes {
            for url in take.mediaURLs {
                if dirByPath[url.path] == nil {
                    dirByPath[url.path] = take.takeDir
                    orderedURLs.append(url)
                }
            }
        }
        return (orderedURLs, dirByPath)
    }

    /// Keeps the setup and returns to it for the next take, whose number goes up.
    func recordAnotherTake() {
        guard phase == .review, !discardingTake else { return }
        closeReview()
        readinessFocusTrigger &+= 1
    }

    /// Hands the finished take directly into Record › Composite via `CompositeProject.fromSession(at:)`,
    /// preserving any Capture Layout Studio customizations.
    func continueInComposite() {
        guard phase == .review, !discardingTake, let directory = review?.takeDirectory else { return }
        openInComposite(directory)
    }

    /// Opens a finished take in Composite and improves it in the background. One that is open already is only shown,
    /// with the edits made to it.
    func openInComposite(_ directory: URL) {
        reviewPlayer?.pause()
        section = .composite
        guard composite.project.sources.isEmpty
            || composite.project.sourceSessionDirectory != directory.standardizedFileURL.path else { return }
        let customized = hasCustomizedActiveLayout ? activeLayout : nil
        Task { @MainActor [weak self] in
            await self?.composite.openFromSession(
                at: directory,
                preferredLayout: customized,
                autoPlayAndImproveDraft: true
            )
        }
    }

    /// Most recent finished take directory, preferring the active Review take or the newest discovered session take.
    var latestSessionTakeDirectory: URL? {
        if let dir = review?.takeDirectory, FileManager.default.fileExists(atPath: dir.path) {
            return dir
        }
        if let first = sessionTakeMediaURLs.first,
           let dir = sessionTakeDirectoryByFilePath[first.standardizedFileURL.path],
           FileManager.default.fileExists(atPath: dir.path) {
            return dir
        }
        return nil
    }

    /// Opens the most recent recorded session take directly in Composite.
    func openLastSessionInComposite() {
        guard let directory = latestSessionTakeDirectory else { return }
        openInComposite(directory)
    }

    /// Opens the most recent recorded session take directly in Capture › Review.
    func openLastSessionInReview() {
        guard let directory = latestSessionTakeDirectory else { return }
        if phase == .review, review?.takeDirectory?.standardizedFileURL == directory.standardizedFileURL {
            section = .capture
            return
        }
        openTakeInReview(takeDirectory: directory)
    }

    /// Exports the finished take directly as a composed video via `CompositeRender.export` and `BackgroundJobs`.
    func quickExportReviewTake() {
        guard phase == .review, !discardingTake, !composite.isExporting,
              let review, let directory = review.takeDirectory else { return }
        let takeFolder = directory.standardizedFileURL.path + "/"
        if composite.project.hideIgnoredRegions, composite.project.sources.contains(where: {
            $0.resolvedURL(relativeTo: composite.baseDirectory).standardizedFileURL.path.hasPrefix(takeFolder)
        }) {
            reviewError = "Quick Export would show the people Hide Participants covers in this take. Export it from Composite instead."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.directoryURL = review.sessionFolder
        panel.nameFieldStringValue = "\(RecordTakeNaming.sanitizedSessionName(review.name)) - \(review.title).mp4"
        panel.message = "Quick export the composed take with its layout and cues."
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        reviewError = nil
        let title = "Quick Export \(review.name) · \(review.title)"
        let customizedLayout = hasCustomizedActiveLayout ? activeLayout : nil
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                var project = try await CompositeProject.fromSession(
                    at: directory, preservingMarksFrom: self.composite.project)
                if let customizedLayout, !project.scenes.isEmpty {
                    let isBuiltIn = CompositeLayout.builtIn(id: customizedLayout.id) != nil
                    var matchedAny = false
                    for idx in project.scenes.indices where project.scenes[idx].layoutID == customizedLayout.id {
                        project.scenes[idx].customLayout = customizedLayout
                        matchedAny = true
                    }
                    if !matchedAny {
                        project.scenes[0].layoutID = customizedLayout.id
                        project.scenes[0].customLayout = customizedLayout
                    }
                    if let existingIdx = project.customLayouts.firstIndex(where: { $0.id == customizedLayout.id }) {
                        project.customLayouts[existingIdx] = customizedLayout
                    } else if !isBuiltIn {
                        project.customLayouts.append(customizedLayout)
                    }
                }
                let probes = try await CompositeRender.probeSourceMetadata(for: project, baseDirectory: directory)
                var durations: [String: CMTime] = [:]
                for (id, probe) in probes {
                    if let d = probe.duration { durations[id] = d }
                }
                let edits = self.composite.sourceEditsProvider?(project.sources) ?? [:]
                let plan = try CompositePlanner.plan(project, sourceDurations: durations, sourceEdits: edits)
                self.composite.exportVideo(
                    to: destination,
                    planOverride: plan,
                    titleOverride: title,
                    baseDirectoryOverride: directory
                )
            } catch {
                self.reviewError = Self.failure("start Quick Export", unaffected: "The take is saved.", error).text
            }
        }
    }

    func revealTake() {
        guard let review else { return }
        if let directory = review.takeDirectory, FileManager.default.fileExists(atPath: directory.path) {
            NSWorkspace.shared.activateFileViewerSelecting([directory])
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([review.sessionFolder])
        }
    }

    /// Moves the take's folder to the Bin off `@MainActor`. The view asks first.
    func discardTake() {
        guard phase == .review, !discardingTake, let review, let directory = review.takeDirectory else { return }
        let discardedTitle = review.title
        discardingTake = true
        // Let go of the open file before moving its folder.
        let file = reviewFile
        reviewPlayback.attach(nil)
        reviewPlayer?.pause()
        reviewPlayer = nil
        Task { [weak self] in
            let outcome: Result<Void, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try FileManager.default.trashItem(at: directory, resultingItemURL: nil)
                }
            }.value
            guard let self else { return }
            self.discardingTake = false
            switch outcome {
            case .success:
                if self.phase == .review {
                    self.closeReview()
                    self.readinessFocusTrigger &+= 1
                    let notice = "\(discardedTitle) moved to the Bin"
                    self.onStatusNotice?(notice)
                }
            case .failure(let error):
                // The take is still there, so it plays again.
                if self.phase == .review {
                    self.selectReviewFile(file)
                    self.reviewError = Self.failure("move the take to the Bin", unaffected: "The take is still here.", error).text
                }
            }
        }
    }

    private func closeReview() {
        reviewLoadGeneration &+= 1
        reviewLoadTask?.cancel()
        reviewLoadTask = nil
        cleanupStorage.setTask(nil, forKey: "reviewLoad")
        reviewPlayback.attach(nil)
        reviewPlayer?.pause()
        reviewPlayer = nil
        reviewWaveformTask?.cancel()
        reviewWaveformTask = nil
        cleanupStorage.setTask(nil, forKey: "reviewWaveform")
        reviewAudioWaveform = nil
        reviewFile = nil
        reviewError = nil
        review = nil
        takeDirectory = nil
        elapsed = 0
        phase = .idle
        refreshPlan()
        scanUnfinishedTakes()
        refreshSessionTakes()
    }

    // MARK: Text

    static func timeText(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, secs) : String(format: "%d:%02d", minutes, secs)
    }

    static func bytesText(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func streamName(_ stream: RecordStreamKind) -> String {
        switch stream {
        case .camera: "Camera"
        case .microphone: "Microphone"
        case .screen: "Screen"
        }
    }

    static func codecTitle(_ codec: RecordVideoCodecChoice) -> String {
        switch codec {
        case .hevc: "HEVC"
        case .h264: "H.264"
        case .proRes: "ProRes"
        }
    }

    static func permissionMessage(_ stream: RecordStreamKind) -> String {
        switch stream {
        case .camera: "Lutty needs camera access. Allow it in Permissions, or set Camera to None."
        case .microphone: "Lutty needs microphone access. Allow it in Permissions, or set Microphone to None."
        case .screen: "Lutty needs screen recording access. Allow Lutty in System Settings › Privacy & Security › "
            + "Screen & System Audio Recording, then quit and reopen Lutty. Or set Screen to None."
        }
    }

    static func interruptionText(_ interruption: RecordInterruption) -> String {
        switch interruption.reason {
        case .deviceDisconnected: "the device was disconnected"
        case .permissionRevoked: "permission was turned off"
        case .diskSpaceLow: "the disk was nearly full"
        case .writerFailed: "the file couldn’t be written"
        case .captureError: "a capture error occurred"
        case .targetClosed: "the window or app closed"
        case .systemSleep: "the Mac went to sleep"
        case .processTerminated: "Lutty quit"
        case .userCancelled: "it was cancelled"
        case .unknown: interruption.detail ?? "it stopped unexpectedly"
        }
    }

    static func statusText(_ status: RecordStreamStatus) -> String {
        switch status {
        case .completed: "Saved"
        case .interrupted: "Stopped early"
        case .partiallyRecovered: "Partly recovered"
        case .failed: "Failed"
        case .missingFirstSample: "Nothing received"
        case .pending, .recording: "Incomplete"
        }
    }

    static func takeStatusText(_ status: RecordTakeStatus) -> String {
        switch status {
        case .completed: "Saved"
        case .interrupted: "Saved, stopped early"
        case .partiallyRecovered: "Partly recovered"
        case .failed: "Failed"
        case .inProgress: "Incomplete"
        }
    }

    static func describe(_ error: Error) -> String {
        if case let RecordCaptureAdapterError.permissionDenied(stream, _) = error { return permissionMessage(stream) }
        return FailureText.plainReason(for: error)
    }

    /// `describe` keeps the way to allow a permission, which `FailureText` can't know.
    private static func failure(_ doing: String, unaffected: String? = nil, _ error: any Error) -> FailureText {
        let general = FailureText(doing: doing, error: error)
        return FailureText(doing: doing, unaffected: unaffected, reason: describe(error), details: general.details)
    }

    // MARK: Files & Host Clock

    private nonisolated static func currentHostNanoseconds() -> Int64 {
        let hostTime = CMClockGetTime(CMClockGetHostTimeClock())
        return (try? RecordClock.normalizeHostTimestamp(hostTime)) ?? 0
    }

    private nonisolated static func takeNumbers(in folder: URL) -> [Int] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.compactMap(RecordTakeNaming.takeNumber(from:))
    }

    private nonisolated static func takeDirectoryByteCount(at directory: URL) -> Int64 {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for item in items {
            guard let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize else {
                continue
            }
            total += Int64(size)
        }
        return total
    }

    /// "Camera", "Camera and Screen", "Camera, Microphone and Screen".
    static func listText(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        default: items.dropLast().joined(separator: ", ") + " and " + items[items.count - 1]
        }
    }
}


/// Project takes directory, `record.json` snapshot/apply, and project-switch reset (Plan 101.2).
/// In this file so the hooks can reuse `RecordWorkspace`'s private setup state without widening access.
extension RecordWorkspace {
    /// Whether takes go into the open project rather than the shared folder.
    var keepsTakesInProject: Bool { projectTakesDirectoryOverride != nil }

    /// Points Capture/Stream takes at `url` (a saved project's `takes/` folder), or restores the
    /// app-global sessions folder when `url` is `nil` (scratch project, Project Hub, or close).
    /// Applied under `loadingSetup` so the project path never leaks into global Record preferences.
    func setProjectTakesDirectory(_ url: URL?) {
        if let standardized = url?.standardizedFileURL {
            if projectTakesDirectoryOverride == nil, globalSessionsFolderBeforeProject == nil {
                globalSessionsFolderBeforeProject = sessionsFolder
            }
            projectTakesDirectoryOverride = standardized
            try? FileManager.default.createDirectory(at: standardized, withIntermediateDirectories: true)
            applyProjectSessionsFolder(standardized)
        } else {
            projectTakesDirectoryOverride = nil
            let restore = (globalSessionsFolderBeforeProject
                ?? LuttySettings.shared.record.sessionsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? Self.defaultSessionsFolder).standardizedFileURL
            globalSessionsFolderBeforeProject = nil
            applyProjectSessionsFolder(restore)
        }
    }

    private func applyProjectSessionsFolder(_ folder: URL) {
        guard sessionsFolder != folder else {
            scanUnfinishedTakes()
            refreshSessionTakes()
            return
        }
        let wasLoading = loadingSetup
        loadingSetup = true
        sessionsFolder = folder
        loadingSetup = wasLoading
        recoveryNotice = nil
        scanUnfinishedTakes()
        refreshSessionTakes()
        if phase == .idle { refreshPlan() }
    }

    /// What of this setup belongs to the open project.
    var projectSetup: ProjectRecordSetup {
        ProjectRecordSetup(layout: activeLayout, background: background, content1: content1, content2: content2,
                           displayPreset: stream.settledPreset.rawValue, recordsStream: stream.recordToo)
    }

    /// Current Capture layout, slot attachments, discovered takes, and Stream preferences as `record.json`.
    func snapshotProjectRecordState() -> ProjectRecordState {
        let packageURL = projectTakesDirectoryOverride?.deletingLastPathComponent()
        func mediaRef(_ url: URL?, role: String) -> ProjectMediaRef? {
            guard let url else { return nil }
            return ProjectPathResolver.makeMediaRef(for: url, packageURL: packageURL, roleHint: role)
        }
        var attachments: [String: ProjectMediaRef] = [:]
        if let ref = mediaRef(background, role: "background") { attachments["background"] = ref }
        if let ref = mediaRef(content1, role: "content1") { attachments["content1"] = ref }
        if let ref = mediaRef(content2, role: "content2") { attachments["content2"] = ref }

        var seenDirectories: Set<String> = []
        var takes: [ProjectTakeRef] = []
        for directory in sessionTakeDirectoryByFilePath.values {
            let standardized = directory.standardizedFileURL
            guard seenDirectories.insert(standardized.path).inserted else { continue }
            let relative = packageURL
                .flatMap { ProjectPathResolver.relativePath(from: $0, to: standardized) }
                .flatMap { ProjectPathResolver.isSafePackageRelativePath($0) ? $0 : nil }
            let created = (try? standardized.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? (try? standardized.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date()
            let sessionName = standardized.deletingLastPathComponent().lastPathComponent
            takes.append(ProjectTakeRef(
                id: standardized.path,
                name: sessionName.isEmpty
                    ? standardized.lastPathComponent
                    : "\(sessionName) \(standardized.lastPathComponent)",
                packageRelativeDirectory: relative,
                absoluteDirectory: standardized.path,
                createdAt: created))
        }
        takes.sort { $0.createdAt > $1.createdAt }

        let customLayoutJSON: String? = if hasCustomizedActiveLayout {
            (try? JSONEncoder().encode(activeLayout)).flatMap { String(data: $0, encoding: .utf8) }
        } else {
            nil
        }

        return ProjectRecordState(
            layoutID: layoutID,
            customLayoutJSON: customLayoutJSON,
            attachments: attachments,
            takes: takes,
            externalTakesDirectory: projectTakesDirectoryOverride == nil
                ? ProjectPathResolver.makeFolderRef(for: sessionsFolder, packageURL: packageURL)
                : nil,
            streamDisplayPreset: stream.settledPreset.rawValue,
            streamRecordToo: stream.recordToo)
    }

    /// Applies a project's `record.json` (layout, attachments, takes folder, Stream preferences) without
    /// disturbing an active recording. Discovered takes are re-scanned from the resulting sessions folder.
    func applyProjectRecordState(_ state: ProjectRecordState) {
        guard phase == .idle || phase == .review else { return }
        if phase == .review { recordAnotherTake() }
        let packageURL = projectTakesDirectoryOverride?.deletingLastPathComponent()
        func resolvedAttachment(_ key: String) -> URL? {
            guard let ref = state.attachments[key] else { return nil }
            if let packageURL,
               let url = ProjectPathResolver.resolve(mediaRef: ref, packageURL: packageURL).resolvedURL {
                return url
            }
            return URL(fileURLWithPath: ref.absolutePath).standardizedFileURL
        }
        let wasLoading = loadingSetup
        loadingSetup = true
        defer {
            loadingSetup = wasLoading
            stream.syncFromRecordState()
            if phase == .idle { refreshPlan() }
            refreshMonitors()
        }
        if let external = state.externalTakesDirectory {
            let resolvedExternal = packageURL
                .flatMap { ProjectPathResolver.resolve(folderRef: external, packageURL: $0).url }
                ?? URL(fileURLWithPath: external.absolutePath, isDirectory: true).standardizedFileURL
            projectTakesDirectoryOverride = nil
            if sessionsFolder != resolvedExternal { sessionsFolder = resolvedExternal }
        }
        isUsingStreamDefaultLayout = false
        if CompositeLayout.builtIn(id: state.layoutID) != nil {
            layoutID = state.layoutID
        } else if CompositeLayout.builtIn(id: layoutID) == nil {
            layoutID = "screen"
        }
        if let json = state.customLayoutJSON, let data = json.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(CompositeLayout.self, from: data) {
            activeLayout = decoded
            composite.syncStudioLayoutFromCapture(decoded)
        } else if let template = CompositeLayout.builtIn(id: layoutID) {
            activeLayout = template
        }
        background = resolvedAttachment("background")
        content1 = resolvedAttachment("content1")
        content2 = resolvedAttachment("content2")
        if let presetRaw = state.streamDisplayPreset,
           let preset = StreamDisplayPreset(rawValue: presetRaw) ?? StreamDisplayPreset.parse(presetRaw) {
            stream.selectedPreset = preset
        }
        stream.recordToo = state.streamRecordToo
        recoveryNotice = nil
        scanUnfinishedTakes()
        refreshSessionTakes()
    }

    /// Project-switch teardown: goes Off Air (destroying the virtual display), stops Stream content and
    /// Composite/review playback, cancels review, takes-scan, plan, and recovery work, clears Capture
    /// Layout Studio history and the Composite project, restores the global takes folder, and stops live
    /// previews. Never stops an active recording — project close blocks on that first.
    func resetForProjectSwitch() {
        stream.goOffAirSynchronously()
        syncSleepGuard()
        // They belong to the closing project, so the next one mustn't show or record them.
        let wasLoadingAttachments = loadingSetup
        loadingSetup = true
        background = nil
        content1 = nil
        content2 = nil
        loadingSetup = wasLoadingAttachments
        stream.stopContentPlayback()
        stream.detachPreviewTaps()
        composite.pause()
        pauseReviewPlayback()
        reviewPlayback.attach(nil)
        reviewPlayer?.pause()
        reviewPlayer = nil
        globalHotKeys.stop()
        reviewLoadGeneration &+= 1
        reviewLoadTask?.cancel()
        reviewLoadTask = nil
        cleanupStorage.setTask(nil, forKey: "reviewLoad")
        reviewWaveformGeneration &+= 1
        reviewWaveformTask?.cancel()
        reviewWaveformTask = nil
        cleanupStorage.setTask(nil, forKey: "reviewWaveform")
        sessionTakesScanGeneration &+= 1
        sessionTakesScanTask?.cancel()
        sessionTakesScanTask = nil
        cleanupStorage.setTask(nil, forKey: "sessionTakesScan")
        setupPlanGeneration &+= 1
        setupPlanTask?.cancel()
        setupPlanTask = nil
        recoveryScanGeneration &+= 1
        recoveryScanTask?.cancel()
        recoveryScanTask = nil
        nameDebounceTask?.cancel()
        nameDebounceTask = nil
        cleanupStorage.setTask(nil, forKey: "nameDebounce")
        review = nil
        reviewFile = nil
        reviewError = nil
        reviewAudioWaveform = nil
        takeDirectory = nil
        if phase == .review { phase = .idle }
        elapsed = 0
        layoutUndoStack = []
        layoutRedoStack = []
        dragBaselineLayout = nil
        canUndoLayout = false
        canRedoLayout = false
        undoLayoutTitle = nil
        redoLayoutTitle = nil
        selectedStudioPartID = nil
        armedAttachmentTarget = nil
        highlightedDropSlotRole = nil
        frozenCameraFrame = nil
        frozenScreenFrame = nil
        composite.resetForProjectSwitch()
        if isUsingStreamDefaultLayout {
            isUsingStreamDefaultLayout = false
            let restored = LuttySettings.shared.record.layoutID
                .flatMap { id in Self.layoutOptions.contains { $0.id == id } ? id : nil } ?? "presenter"
            let wasLoading = loadingSetup
            loadingSetup = true
            layoutID = restored
            if let saved = try? RecordLayoutAssetStore.loadCaptureActiveLayout() {
                activeLayout = saved
            } else if let builtIn = CompositeLayout.builtIn(id: restored) {
                activeLayout = builtIn
            }
            loadingSetup = wasLoading
        }
        let initialScene = CompositeScene(
            id: "scene-1",
            startSeconds: 0,
            layoutID: CompositeLayout.builtIn(id: layoutID) != nil ? layoutID : "presenter",
            transitionIn: .cut)
        composite.loadSavedProject(CompositeProject(
            name: "Untitled Composite",
            sources: [],
            customLayouts: [],
            scenes: [initialScene]))
        setProjectTakesDirectory(nil)
        stopMicMonitor()
        stopCameraPreview()
        stopScreenPreview(leaving: .stopped)
    }
}
