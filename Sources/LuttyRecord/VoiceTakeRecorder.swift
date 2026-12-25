@preconcurrency import AVFoundation
import Foundation
import LuttyCore
import LuttyFoundation
import os

/// Finished microphone take written to disk before Keep is offered.
public struct RecordedVoiceTake: Equatable, Sendable {
    public let url: URL
    public let durationSeconds: Double

    public init(url: URL, durationSeconds: Double) {
        self.url = url
        self.durationSeconds = durationSeconds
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
            return "Microphone access is turned off. Allow Lutty in System Settings › Privacy & Security › Microphone."
        case .alreadyRecording:
            return "A voice take is already recording."
        case .notRecording:
            return "No voice take is currently recording."
        case .emptyRecording:
            return "No sound was recorded from the chosen microphone."
        case .interrupted(let detail):
            return detail.isEmpty ? "Recording was interrupted before it finished." : detail
        case .ioFailed(let detail):
            return detail
        }
    }
}

/// Captures a single voice replacement take from a chosen microphone directly to a WAV file in the project folder.
///
/// Reuses Record's `RecordCapturePermissionAuthorizer`, `RecordCaptureBackendFactory`, and `RecordAudioLevelMeter`.
/// Never monitors the microphone through the speakers.
public final class VoiceTakeRecorder: @unchecked Sendable {
    private struct WriterState {
        var file: AVAudioFile?
        var converter: AVAudioConverter?
        var converterInputFormat: AVAudioFormat?
        var targetFormat: AVAudioFormat?
        var framesWritten: Int64 = 0
        var writeError: Error?
        var faultMessage: String?
        var active = false
    }

    private let authorizer: any RecordCapturePermissionAuthorizer
    private let backendFactory: any RecordCaptureBackendFactory
    private let writerQueue = DispatchQueue(label: "lutty.voiceTake.writer", qos: .userInitiated)
    private let stateLock = OSAllocatedUnfairLock(uncheckedState: WriterState())

    private var backend: (any RecordCaptureStreamBackend)?
    private var outputURL: URL?
    private let targetSampleRate = 48_000.0
    private let targetChannels = 1

    public init(
        authorizer: any RecordCapturePermissionAuthorizer = SystemRecordCapturePermissionAuthorizer(),
        backendFactory: any RecordCaptureBackendFactory = SystemRecordCaptureBackendFactory()
    ) {
        self.authorizer = authorizer
        self.backendFactory = backendFactory
    }

    public var isRecording: Bool {
        stateLock.withLockUnchecked { $0.active }
    }

    /// Ensures microphone permission (requesting if `.notDetermined`) and starts recording to `destinationURL`.
    /// Never routes microphone input to any audio output device.
    public func start(
        deviceID: String?,
        destinationURL: URL,
        onLevel: @escaping @Sendable (RecordAudioMeterReading, Double) -> Void,
        onInterrupt: @escaping @Sendable (String) -> Void
    ) async throws {
        guard !isRecording else { throw VoiceTakeRecorderError.alreadyRecording }

        let status = authorizer.authorizationStatus(for: .microphone)
        switch status {
        case .authorized:
            break
        case .notDetermined:
            let granted = await authorizer.requestAccess(for: .microphone)
            guard granted else { throw VoiceTakeRecorderError.permissionDenied }
        case .denied, .restricted:
            throw VoiceTakeRecorderError.permissionDenied
        }

        let parent = destinationURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                try FileManager.default.removeItem(at: destinationURL)
            }
        } catch {
            throw VoiceTakeRecorderError.ioFailed("Could not prepare the project takes folder.")
        }

        guard let targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: AVAudioChannelCount(targetChannels),
            interleaved: false
        ) else {
            throw VoiceTakeRecorderError.ioFailed("Could not configure the voice recording format.")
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
            throw VoiceTakeRecorderError.ioFailed("Could not create the voice take file.")
        }

        stateLock.withLockUnchecked { state in
            state = WriterState(
                file: file,
                converter: nil,
                converterInputFormat: nil,
                targetFormat: targetFormat,
                framesWritten: 0,
                writeError: nil,
                faultMessage: nil,
                active: true
            )
        }
        outputURL = destinationURL

        let config = RecordCaptureAudioConfig(sampleRate: targetSampleRate, channels: targetChannels)
        let micBackend: any RecordCaptureStreamBackend
        do {
            micBackend = try backendFactory.makeMicrophoneBackend(deviceID: deviceID, config: config)
            backend = micBackend
            try await micBackend.prepare { [weak self] event in
                self?.handle(event, onLevel: onLevel, onInterrupt: onInterrupt)
            }
            try await micBackend.start()
        } catch {
            await cleanup(deleteFile: true)
            throw error
        }
    }

    /// Stops recording, closes the WAV file, and returns the recorded take. Deletes the file if empty or faulted.
    public func finish() async throws -> RecordedVoiceTake {
        guard isRecording, let url = outputURL else { throw VoiceTakeRecorderError.notRecording }
        let activeBackend = backend
        backend = nil
        stateLock.withLockUnchecked { $0.active = false }
        if let activeBackend {
            await activeBackend.stop()
        }
        let outcome: (frames: Int64, writeError: Error?, fault: String?) = await withCheckedContinuation { continuation in
            writerQueue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: (0, nil, nil))
                    return
                }
                let result = autoreleasepool { () -> (Int64, Error?, String?) in
                    self.stateLock.withLockUnchecked { state in
                        let frames = state.framesWritten
                        let writeError = state.writeError
                        let fault = state.faultMessage
                        state.file = nil
                        state.converter = nil
                        state.converterInputFormat = nil
                        state.targetFormat = nil
                        return (frames, writeError, fault)
                    }
                }
                continuation.resume(returning: result)
            }
        }
        outputURL = nil

        if let fault = outcome.fault {
            try? FileManager.default.removeItem(at: url)
            throw VoiceTakeRecorderError.interrupted(fault)
        }
        if let writeError = outcome.writeError {
            try? FileManager.default.removeItem(at: url)
            throw VoiceTakeRecorderError.ioFailed(writeError.localizedDescription)
        }
        guard outcome.frames > 0 else {
            try? FileManager.default.removeItem(at: url)
            throw VoiceTakeRecorderError.emptyRecording
        }
        let duration = Double(outcome.frames) / targetSampleRate
        return RecordedVoiceTake(url: url, durationSeconds: duration)
    }

    /// Cancels an active recording and removes its partial file from disk.
    public func cancel() async {
        await cleanup(deleteFile: true)
    }

    private func cleanup(deleteFile: Bool) async {
        let activeBackend = backend
        backend = nil
        let url = outputURL
        outputURL = nil
        stateLock.withLockUnchecked { $0.active = false }
        if let activeBackend {
            await activeBackend.stop()
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writerQueue.async { [weak self] in
                autoreleasepool {
                    self?.stateLock.withLockUnchecked { state in
                        state.file = nil
                        state.converter = nil
                        state.converterInputFormat = nil
                        state.targetFormat = nil
                    }
                }
                continuation.resume(returning: ())
            }
        }
        if deleteFile, let url {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func handle(
        _ event: RecordCaptureStreamEvent,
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
                let elapsed = self.append(bufferBox.value)
                if let elapsed {
                    onLevel(reading, elapsed)
                }
            }
        case .fault(_, _, let detail):
            let message = detail ?? "Microphone recording was interrupted."
            let shouldNotify = stateLock.withLockUnchecked { state -> Bool in
                guard state.active, state.faultMessage == nil else { return false }
                state.faultMessage = message
                state.active = false
                return true
            }
            if shouldNotify {
                onInterrupt(message)
            }
        case .videoFrame:
            break
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) -> Double? {
        guard buffer.frameLength > 0 else { return nil }
        return stateLock.withLockUnchecked { state -> Double? in
            guard state.active, state.writeError == nil, state.faultMessage == nil,
                  let file = state.file, let targetFormat = state.targetFormat else {
                return nil
            }
            do {
                let toWrite: AVAudioPCMBuffer
                if buffer.format == targetFormat {
                    toWrite = buffer
                } else {
                    if state.converter == nil || state.converterInputFormat != buffer.format {
                        guard let created = AVAudioConverter(from: buffer.format, to: targetFormat) else {
                            throw VoiceTakeRecorderError.ioFailed("Could not convert microphone audio to the recording format.")
                        }
                        state.converter = created
                        state.converterInputFormat = buffer.format
                    }
                    guard let converter = state.converter else { return nil }
                    let ratio = targetFormat.sampleRate / max(1, buffer.format.sampleRate)
                    let capacity = max(AVAudioFrameCount(16), AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16)
                    guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
                        throw VoiceTakeRecorderError.ioFailed("Could not allocate an audio buffer.")
                    }
                    var consumed = false
                    var conversionError: NSError?
                    let status = converter.convert(to: converted, error: &conversionError) { _, outStatus in
                        if consumed {
                            outStatus.pointee = .noDataNow
                            return nil
                        }
                        consumed = true
                        outStatus.pointee = .haveData
                        return buffer
                    }
                    if let conversionError { throw conversionError }
                    guard status != .error, converted.frameLength > 0 else {
                        return Double(state.framesWritten) / targetSampleRate
                    }
                    toWrite = converted
                }
                try file.write(from: toWrite)
                state.framesWritten += Int64(toWrite.frameLength)
                return Double(state.framesWritten) / targetSampleRate
            } catch {
                state.writeError = error
                return nil
            }
        }
    }
}
