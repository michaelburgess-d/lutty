@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation
import os

/// Finished microphone take written to disk before Keep is offered.
public struct RecordedVoiceTake: Equatable, Sendable {
    public let url: URL
    public let durationSeconds: Double
    /// Why the take ended before the person pressed Stop. The file holds everything up to then.
    public let interruption: String?

    public init(url: URL, durationSeconds: Double, interruption: String? = nil) {
        self.url = url
        self.durationSeconds = durationSeconds
        self.interruption = interruption
    }
}

public enum VoiceTakeRecorderError: LocalizedError, Equatable, Sendable {
    case permissionDenied
    case alreadyRecording
    case notRecording
    case emptyRecording
    case interrupted(String)
    case ioFailed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            "Microphone access is turned off. Allow Lutty in System Settings › Privacy & Security › Microphone."
        case .alreadyRecording:
            "A voice take is already recording."
        case .notRecording:
            "No voice take is currently recording."
        case .emptyRecording:
            "No sound was recorded from the chosen microphone."
        case .interrupted(let detail):
            detail.isEmpty ? "Recording was interrupted before it finished." : detail
        case .ioFailed(let detail):
            detail
        }
    }
}

/// Captures a single voice replacement take from a chosen microphone directly to a 48 kHz mono WAV file
/// in the project package. Never monitors the microphone through the speakers.
public final class VoiceTakeRecorder: @unchecked Sendable {
    private enum Phase { case idle, starting, recording, stopping }

    private struct State {
        var phase: Phase = .idle
        /// Set once the microphone is running, so an interruption after it leaves a take worth keeping.
        var started = false
        var generation: UInt64 = 0
        var backend: (any RecordCaptureStreamBackend)?
        var outputURL: URL?
        var file: AVAudioFile?
        var framesWritten: Int64 = 0
        var writeFailed = false
        var faultMessage: String?
    }

    private let authorizer: any RecordCapturePermissionAuthorizer
    private let backendFactory: any RecordCaptureBackendFactory
    private let write: @Sendable (AVAudioFile, AVAudioPCMBuffer) throws -> Void
    private let writerQueue = DispatchQueue(label: "lutty.voiceTake.writer", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock(uncheckedState: State())

    private let targetSampleRate = 48_000.0
    private let targetChannels = 1

    public convenience init() {
        self.init(authorizer: SystemRecordCapturePermissionAuthorizer(), backendFactory: SystemRecordCaptureBackendFactory())
    }

    /// `write` lets a test fill the disk.
    init(
        authorizer: any RecordCapturePermissionAuthorizer,
        backendFactory: any RecordCaptureBackendFactory,
        write: @escaping @Sendable (AVAudioFile, AVAudioPCMBuffer) throws -> Void = { try $0.write(from: $1) }
    ) {
        self.authorizer = authorizer
        self.backendFactory = backendFactory
        self.write = write
    }

    public var isRecording: Bool {
        stateLock.withLockUnchecked { $0.phase == .starting || $0.phase == .recording }
    }

    /// Ensures microphone permission (requesting if `.notDetermined`) and starts recording to `destinationURL`.
    /// Never routes microphone input to any audio output device. After `onInterrupt`, `finish()` returns what was
    /// recorded until then.
    public func start(
        deviceID: String?,
        destinationURL: URL,
        onLevel: @escaping @Sendable (RecordAudioMeterReading, Double) -> Void,
        onInterrupt: @escaping @Sendable (String) -> Void
    ) async throws {
        let myGen: UInt64 = try stateLock.withLockUnchecked { s in
            guard s.phase == .idle else { throw VoiceTakeRecorderError.alreadyRecording }
            s.generation &+= 1
            s.phase = .starting
            s.started = false
            s.backend = nil
            s.outputURL = nil
            s.file = nil
            s.framesWritten = 0
            s.writeFailed = false
            s.faultMessage = nil
            return s.generation
        }

        func stillStarting() -> Bool {
            !Task.isCancelled && stateLock.withLockUnchecked { $0.generation == myGen && $0.phase == .starting }
        }

        let status = authorizer.authorizationStatus(for: .microphone)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            let granted = await authorizer.requestAccess(for: .microphone)
            guard stillStarting() else {
                await abortStart(generation: myGen, backend: nil, url: nil)
                throw CancellationError()
            }
            guard granted else {
                await abortStart(generation: myGen, backend: nil, url: nil)
                throw VoiceTakeRecorderError.permissionDenied
            }
        case .denied, .restricted:
            await abortStart(generation: myGen, backend: nil, url: nil)
            throw VoiceTakeRecorderError.permissionDenied
        }

        let parent = destinationURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
        } catch {
            await abortStart(generation: myGen, backend: nil, url: nil)
            throw VoiceTakeRecorderError.ioFailed(
                ExportFailure.isDiskFull(error) ? "The disk is full." : "Could not prepare the project takes folder."
            )
        }

        let wavSettings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatLinearPCM),
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: targetChannels,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let file: AVAudioFile
        do {
            file = try AVAudioFile(
                forWriting: destinationURL,
                settings: wavSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            await abortStart(generation: myGen, backend: nil, url: destinationURL)
            throw VoiceTakeRecorderError.ioFailed(
                ExportFailure.isDiskFull(error) ? "The disk is full." : "Could not create the voice take file."
            )
        }

        let config = RecordCaptureAudioConfig(sampleRate: targetSampleRate, channels: targetChannels)
        let micBackend: any RecordCaptureStreamBackend
        do {
            micBackend = try backendFactory.makeMicrophoneBackend(deviceID: deviceID, config: config)
        } catch {
            await abortStart(generation: myGen, backend: nil, url: destinationURL)
            throw error
        }

        let registered = stateLock.withLockUnchecked { s -> Bool in
            guard s.generation == myGen, s.phase == .starting, !Task.isCancelled else { return false }
            s.file = file
            s.outputURL = destinationURL
            s.backend = micBackend
            return true
        }
        guard registered else {
            await abortStart(generation: myGen, backend: micBackend, url: destinationURL)
            throw CancellationError()
        }

        do {
            try await micBackend.prepare { [weak self] event in
                self?.handle(event, generation: myGen, onLevel: onLevel, onInterrupt: onInterrupt)
            }
            guard stillStarting() else {
                await abortStart(generation: myGen, backend: micBackend, url: destinationURL)
                throw CancellationError()
            }
            try await micBackend.start()
            let becameRecording = stateLock.withLockUnchecked { s -> Bool in
                guard s.generation == myGen, s.phase == .starting, !Task.isCancelled else { return false }
                s.phase = .recording
                s.started = true
                return true
            }
            guard becameRecording else {
                let fault = stateLock.withLockUnchecked { $0.generation == myGen ? $0.faultMessage : nil }
                await abortStart(generation: myGen, backend: micBackend, url: destinationURL)
                throw fault.map(VoiceTakeRecorderError.interrupted) ?? CancellationError()
            }
        } catch {
            await abortStart(generation: myGen, backend: micBackend, url: destinationURL)
            throw error
        }
    }

    /// Stops recording, closes the WAV file, and returns the recorded take, including one that an unplugged microphone
    /// or a full disk cut short. Deletes the file only if it is empty, unreadable or cancelled.
    public func finish() async throws -> RecordedVoiceTake {
        let taken: (generation: UInt64, backend: (any RecordCaptureStreamBackend)?, url: URL) = try stateLock.withLockUnchecked { s in
            // An interrupted take is already stopping, and waits here to be collected.
            guard s.started, s.phase == .recording || (s.phase == .stopping && s.faultMessage != nil),
                  let url = s.outputURL else {
                throw s.faultMessage.map(VoiceTakeRecorderError.interrupted) ?? .notRecording
            }
            s.phase = .stopping
            let activeBackend = s.backend
            s.backend = nil
            s.outputURL = nil
            return (s.generation, activeBackend, url)
        }

        if let activeBackend = taken.backend {
            await activeBackend.stop()
        }
        let outcome = await drainAndClose(generation: taken.generation, resetPhaseToIdle: true)

        if Task.isCancelled || outcome.superseded {
            try? FileManager.default.removeItem(at: taken.url)
            throw CancellationError()
        }
        var frames = outcome.frames
        if outcome.fault != nil {
            // A failed write may have left the file shorter than what was counted.
            frames = min(frames, (try? AVAudioFile(forReading: taken.url))?.length ?? 0)
        }
        guard frames > 0 else {
            try? FileManager.default.removeItem(at: taken.url)
            throw outcome.fault.map(VoiceTakeRecorderError.interrupted) ?? .emptyRecording
        }
        return RecordedVoiceTake(url: taken.url, durationSeconds: Double(frames) / targetSampleRate,
                                 interruption: outcome.fault)
    }

    /// Cancels an active or starting recording and removes its partial file from disk.
    public func cancel() async {
        let taken = stateLock.withLockUnchecked { s -> (backend: (any RecordCaptureStreamBackend)?, url: URL?) in
            s.generation &+= 1
            s.phase = .idle
            let b = s.backend
            let u = s.outputURL
            s.backend = nil
            s.outputURL = nil
            return (b, u)
        }
        if let activeBackend = taken.backend {
            await activeBackend.stop()
        }
        _ = await drainAndClose(generation: nil, resetPhaseToIdle: false)
        if let url = taken.url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func abortStart(generation: UInt64, backend: (any RecordCaptureStreamBackend)?, url: URL?) async {
        let taken = stateLock.withLockUnchecked { s -> (backend: (any RecordCaptureStreamBackend)?, url: URL?) in
            if s.generation == generation {
                s.phase = .idle
                let b = s.backend ?? backend
                let u = s.outputURL ?? url
                s.backend = nil
                s.outputURL = nil
                return (b, u)
            }
            return (backend, url)
        }
        if let activeBackend = taken.backend {
            await activeBackend.stop()
        }
        _ = await drainAndClose(generation: generation, resetPhaseToIdle: false)
        if let fileURL = taken.url {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }

    private func drainAndClose(generation: UInt64?, resetPhaseToIdle: Bool) async
        -> (frames: Int64, fault: String?, superseded: Bool) {
        await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: (0, nil, true))
                    return
                }
                let result = autoreleasepool { () -> (Int64, String?, Bool) in
                    self.stateLock.withLockUnchecked { s in
                        let superseded = generation.map { s.generation != $0 } ?? false
                        let frames = s.framesWritten
                        let fault = s.faultMessage
                        if !superseded {
                            s.file = nil
                            if resetPhaseToIdle && s.phase == .stopping { s.phase = .idle }
                        }
                        return (frames, fault, superseded)
                    }
                }
                continuation.resume(returning: result)
            }
        }
    }

    private func handle(
        _ event: RecordCaptureStreamEvent,
        generation: UInt64,
        onLevel: @escaping @Sendable (RecordAudioMeterReading, Double) -> Void,
        onInterrupt: @escaping @Sendable (String) -> Void
    ) {
        switch event {
        case .audioBuffer(let buffer, let pts, _):
            let nanoseconds = pts.isNumeric ? Int64((pts.seconds * 1_000_000_000.0).rounded()) : 0
            let reading = RecordAudioLevelMeter.measure(buffer, at: nanoseconds)
            let bufferBox = UncheckedBox(buffer)
            writerQueue.async { [weak self] in
                guard let self else { return }
                let outcome = self.append(bufferBox.value, generation: generation)
                switch outcome {
                case .wrote(let elapsed):
                    onLevel(reading, elapsed)
                case .failed(let message, let activeBackend):
                    // Stop the microphone immediately on a write failure (such as a full disk) and notify the UI.
                    if let activeBackend {
                        Task { await activeBackend.stop() }
                    }
                    onInterrupt(message)
                case .ignored:
                    break
                }
            }
        case .fault(_, _, let detail):
            let message = detail ?? "Microphone recording was interrupted."
            let shouldNotify = stateLock.withLockUnchecked { s -> Bool in
                guard s.generation == generation,
                      s.phase == .starting || s.phase == .recording,
                      s.faultMessage == nil else { return false }
                s.faultMessage = message
                s.phase = .stopping
                return true
            }
            if shouldNotify {
                onInterrupt(message)
            }
        case .videoFrame:
            break
        }
    }

    private enum AppendOutcome {
        case wrote(Double)
        case failed(String, (any RecordCaptureStreamBackend)?)
        case ignored
    }

    private func append(_ buffer: AVAudioPCMBuffer, generation: UInt64) -> AppendOutcome {
        guard buffer.frameLength > 0 else { return .ignored }
        return stateLock.withLockUnchecked { s -> AppendOutcome in
            guard s.generation == generation,
                  // Sound captured before Stop or a fault can still be waiting here, and belongs to the take.
                  s.phase != .idle, !s.writeFailed,
                  let file = s.file else {
                return .ignored
            }
            do {
                guard buffer.format.sampleRate == targetSampleRate,
                      Int(buffer.format.channelCount) == targetChannels,
                      buffer.format.commonFormat == .pcmFormatFloat32 else {
                    throw VoiceTakeRecorderError.ioFailed("The microphone delivered an unsupported audio format.")
                }
                try write(file, buffer)
                s.framesWritten += Int64(buffer.frameLength)
                return .wrote(Double(s.framesWritten) / targetSampleRate)
            } catch {
                let message = ExportFailure.isDiskFull(error)
                    ? "The disk is full. Recording stopped."
                    : (FailureText.reason(for: error) ?? "Could not write the voice take. Recording stopped.")
                s.writeFailed = true
                // Stop or a fault has already ended the take, and `finish()` reports this.
                guard s.phase != .stopping else {
                    s.faultMessage = s.faultMessage ?? message
                    return .ignored
                }
                s.faultMessage = message
                s.phase = .stopping
                let activeBackend = s.backend
                s.backend = nil
                return .failed(message, activeBackend)
            }
        }
    }
}
